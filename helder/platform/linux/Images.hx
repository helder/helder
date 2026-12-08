package helder.platform.linux;

import haxe.io.Bytes;
import helder.web.image.ImageError;
import helder.web.image.ImageLimits;
import helder.web.image.jpeg.JpegDecoder;
import hxmc.unsafe.*;
import helder.core.async.Errors;

private typedef LinuxImage = {
	width:Int,
	height:Int,
	rgba:Bytes,
	// The primary image's upright size when the pixels are from a preview.
	?sourceWidth:Int,
	?sourceHeight:Int
}

// Linux's image libraries behind SystemImages, each loaded at run time when
// first needed (helder.app.os.Dl; one absent: the formats it reads are not
// supported, nothing else changes): libtiff (TIFFReadRGBAImageOriented as
// stored, then its orientation tag applied), libheif (HEIC and HEIF, and
// AVIF where it has an AV1 decoder: its primary image as interleaved RGBA,
// its transformations applied), libavif (AVIF: YUV to RGBA), libraw
// (cameras' RAW files: dcraw's processing, 8-bit sRGB, its flip applied).
// ImageLimits is checked on the size each reports before it decodes a
// pixel (HEIF's and AVIF's from the file's ispe boxes, before libavif
// reads it). Pixels: RGBA8, straight alpha, upright.
@:hxmc.unsafe(gc)
class Images {
	static final state = new Map<String, Int>(); // (1: loaded, -1: absent)

	static final loading = new sys.thread.Mutex();

	static function loaded(lib:String):Bool {
		loading.acquire();
		try {
			var ok = loadOnce(lib);
			loading.release();
			return ok;
		} catch (e:haxe.Exception) {
			loading.release();
			throw Errors.kept(e);
		}
	}

	static function loadOnce(lib:String):Bool {
		if (!state.exists(lib)) {
			var ok = switch lib {
				case "tiff": Tiff.load("libtiff.so.6") == null || Tiff.load("libtiff.so.5") == null;
				case "heif": Heif.load("libheif.so.1") == null;
				case "avif": Avif.load("libavif.so.16") == null || Avif.load("libavif.so.15") == null || Avif.load("libavif.so.13") == null || Avif.load("libavif.so") == null;
				case "raw": Raw.load("libraw_r.so.23") == null || Raw.load("libraw.so.23") == null || Raw.load("libraw_r.so.20") == null || Raw.load("libraw.so.20") == null;
				case _: false;
			}
			if (ok && lib == "tiff") {
				// (no messages of its own on stderr: its errors are ours)
				Tiff.TIFFSetErrorHandler(Ptr.nil());
				Tiff.TIFFSetWarningHandler(Ptr.nil());
			}
			if (ok && lib == "heif") Heif.heif_init(Ptr.nil());
			state.set(lib, ok ? 1 : -1);
		}
		return state.get(lib) > 0;
	}

	// (the library for an extension: AVIF's libavif, else libheif's when it decodes AV1)
	static function libFor(ext:String):Null<String>
		return switch ext {
			case "tif" | "tiff": loaded("tiff") ? "tiff" : null;
			case "heic" | "heif": loaded("heif") ? "heif" : null;
			case "avif": loaded("avif") ? "avif" : loaded("heif") && Heif.heif_have_decoder_for_format(4) != 0 ? "heif" : null; // (heif_compression_AV1)
			case "dng" | "cr2" | "cr3" | "nef" | "arw" | "raf" | "orf" | "rw2": loaded("raw") ? "raw" : null;
			case _: null;
		}

	public static function any():Bool
		return loaded("tiff") || loaded("heif") || loaded("avif") || loaded("raw");

	public static function supports(ext:String):Bool
		return libFor(ext) != null;

	public static function decodeAvif(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		var lib = libFor("avif");
		if (lib == "avif") return avifBytes(bytes);
		if (lib == "heif") return heifBytes(bytes);
		throw ImageError.unsupported("Images: no libavif or libheif AV1 decoder on this system");
	}

	static function ispeLimitsBytes(head:Bytes) {
		var lim = head.length < 65536 ? head.length : 65536;
		var w = 0, h = 0, i = 4;
		while (i + 16 <= lim) {
			if (head.get(i) == "i".code && head.getString(i, 4) == "ispe") {
				inline function be(p:Int):Int
					return (head.get(p) << 24) | (head.get(p + 1) << 16) | (head.get(p + 2) << 8) | head.get(p + 3);
				var bw = be(i + 8), bh = be(i + 12);
				if ((bw : Float) * bh > (w : Float) * h) {
					w = bw;
					h = bh;
				}
			}
			i++;
		}
		if (w != 0) ImageLimits.check("Images", w, h, 4);
	}

	static function avifBytes(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		ispeLimitsBytes(bytes);
		var copy = IoBuffer.alloc(bytes.length);
		copy.view().blit(0, bytes, 0, bytes.length);
		var dec = Avif.avifDecoderCreate(), img = Avif.avifImageCreateEmpty();
		var r = Avif.avifDecoderReadMemory(dec, img, copy.ptr, (bytes.length : hxmc.I64));
		Avif.avifDecoderDestroy(dec);
		copy.free();
		if (r != 0) {
			Avif.avifImageDestroy(img);
			throw ImageError.corrupt("Images: libavif cannot decode it (" + r + ")");
		}
		return avifImageToRgba(img);
	}

	static function heifBytes(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		ispeLimitsBytes(bytes);
		var copy = IoBuffer.alloc(bytes.length);
		copy.view().blit(0, bytes, 0, bytes.length);
		var ctx = Heif.heif_context_alloc();
		var out:Ptr<Ptr> = LibC.malloc(16);
		out.value = Ptr.nil();
		function fail(e:ImageError):Dynamic {
			LibC.free(cast out);
			Heif.heif_context_free(ctx);
			copy.free();
			throw e;
		}
		if (Heif.heif_context_read_from_memory_without_copy(ctx, copy.ptr, (bytes.length : hxmc.I64), Ptr.nil()).toInt() != 0)
			fail(ImageError.corrupt("Images: libheif cannot read it"));
		if (Heif.heif_context_get_primary_image_handle(ctx, out).toInt() != 0 || out.value.isNull())
			fail(ImageError.corrupt("Images: no primary image"));
		var handle = out.value;
		var result:LinuxImage = null;
		try {
			result = heifPixels(handle, out);
		} catch (e:haxe.Exception) {
			Heif.heif_image_handle_release(handle);
			LibC.free(cast out);
			Heif.heif_context_free(ctx);
			copy.free();
			throw Errors.kept(e);
		}
		Heif.heif_image_handle_release(handle);
		LibC.free(cast out);
		Heif.heif_context_free(ctx);
		copy.free();
		return {width: result.width, height: result.height, rgba: result.rgba};
	}

	static function avifImageToRgba(img:Ptr):{width:Int, height:Int, rgba:Bytes} {
		// (avifImage: width, height first, in every version)
		var dims:Ptr<Int32> = cast img, w = dims[0], h = dims[1];
		try ImageLimits.check("SystemImages", w, h, 4) catch (e:ImageError) {
			Avif.avifImageDestroy(img);
			throw Errors.kept(e);
		}
		var rgb:Ptr<Int32> = LibC.malloc(256);
		LibC.memset(cast rgb, 0, 256);
		Avif.avifRGBImageSetDefaults(cast rgb, img);
		rgb[2] = 8;
		rgb[3] = 1; // (AVIF_RGB_FORMAT_RGBA)
		Avif.avifRGBImageAllocatePixels(cast rgb);
		var pixels:Ptr<UInt8> = Ptr.nil(), row = 0, k = 16, base:Ptr<UInt8> = cast rgb;
		while (k + 12 <= 256 && pixels.isNull()) {
			var p:Ptr<Ptr> = cast base.add(k), next:Ptr<Int32> = cast base.add(k + 8);
			if (!p.value.isNull() && next.value == w * 4) {
				pixels = cast p.value;
				row = w * 4;
			}
			k += 8;
		}
		var ok = !pixels.isNull() && Avif.avifImageYUVToRGB(img, cast rgb) == 0;
		var rgba = Bytes.alloc(w * h * 4);
		if (ok) for (y in 0...h)
			BytesPtr.copyIn(rgba, y * w * 4, pixels.add(y * row), w * 4);
		Avif.avifRGBImageFreePixels(cast rgb);
		LibC.free(cast rgb);
		Avif.avifImageDestroy(img);
		if (!ok) throw ImageError.corrupt("SystemImages: libavif's colours");
		return {width: w, height: h, rgba: rgba};
	}

	public static function decode(path:String, ext:String, side:Int, thumbnail:Bool):LinuxImage {
		var lib = libFor(ext), reduced = thumbnail && side > 0 ? side : 0;
		if (lib == "avif" && reduced > 0 && loaded("heif") && Heif.heif_have_decoder_for_format(4) != 0) {
			var preview = try heif(path, reduced, true) catch (_:ImageError) null;
			if (preview != null) return preview;
		}
		return switch lib {
			case "tiff": tiff(path);
			case "heif": heif(path, reduced, false);
			case "avif": avif(path);
			case "raw": raw(path, reduced);
			case _: throw ImageError.unsupported("SystemImages: no library on this system for " + path);
		}
	}

	// --- libtiff

	static function tiff(path:String):LinuxImage {
		var t = Arena.scopedValue(a -> Tiff.TIFFOpen(a.cstring(path), a.cstring("r")));
		if (t.isNull()) throw ImageError.corrupt("SystemImages: libtiff cannot open it");
		var v:Ptr<Int32> = LibC.malloc(16);
		v[0] = v[1] = v[2] = 0;
		Tiff.TIFFGetField(t, 256, cast v); // (TIFFTAG_IMAGEWIDTH, TIFFTAG_IMAGELENGTH: uint32)
		Tiff.TIFFGetField(t, 257, cast v.add(4));
		Tiff.TIFFGetFieldDefaulted(t, 274, cast v.add(8)); // (TIFFTAG_ORIENTATION: uint16)
		var w = v[0], h = v[1], o = v[2] & 0xFFFF;
		LibC.free(cast v);
		if (o < 1 || o > 8) o = 1;
		try ImageLimits.check("SystemImages", w, h, 4) catch (e:ImageError) {
			Tiff.TIFFClose(t);
			throw Errors.kept(e);
		}
		var n = w * h * 4, buf = LibC.malloc((n : hxmc.I64));
		// (as stored: the orientation asked its own, so libtiff flips nothing; then all of it applied)
		var ok = Tiff.TIFFReadRGBAImageOriented(t, w, h, buf, o, 0) != 0;
		Tiff.TIFFClose(t);
		var rgba = Bytes.alloc(n);
		if (ok) BytesPtr.copyIn(rgba, 0, buf, n);
		LibC.free(buf);
		if (!ok) throw ImageError.corrupt("SystemImages: libtiff cannot decode it");
		// (TIFFRGBAImage's pixels are premultiplied where the file's alpha is associated: straight here)
		var d = helder.web.image.Exif.apply(rgba, w, h, o);
		return {width: d.width, height: d.height, rgba: d.rgba};
	}

	// --- libheif

	static function heif(path:String, side:Int, previewOnly:Bool):Null<LinuxImage> {
		ispeLimits(path);
		var ctx = Heif.heif_context_alloc();
		var out:Ptr<Ptr> = LibC.malloc(16);
		out.value = Ptr.nil();
		function fail(e:ImageError):Dynamic {
			LibC.free(cast out);
			Heif.heif_context_free(ctx);
			throw e;
		}
		// (heif_error by value: its code the first word's low half)
		if (Arena.scopedValue(a -> Heif.heif_context_read_from_file(ctx, a.cstring(path), Ptr.nil())).toInt() != 0) fail(ImageError.corrupt("SystemImages: libheif cannot read it"));
		if (Heif.heif_context_get_primary_image_handle(ctx, out).toInt() != 0 || out.value.isNull()) fail(ImageError.corrupt("SystemImages: no primary image"));
		var handle = out.value;
		var w = Heif.heif_image_handle_get_width(handle), h = Heif.heif_image_handle_get_height(handle);
		try ImageLimits.check("SystemImages", w, h, 4) catch (e:ImageError) {
			Heif.heif_image_handle_release(handle);
			fail(e);
		}
		var result:Null<LinuxImage> = null, thumb = Ptr.nil();
		try {
			if (side > 0) thumb = heifPreview(handle, out, side);
			if (!thumb.isNull()) {
				var d = try heifPixels(thumb, out) catch (_:ImageError) null;
				if (d != null) result = {width: d.width, height: d.height, rgba: d.rgba, sourceWidth: w, sourceHeight: h};
			}
			if (result == null && !previewOnly) result = heifPixels(handle, out);
		} catch (e:haxe.Exception) {
			if (!thumb.isNull()) Heif.heif_image_handle_release(thumb);
			Heif.heif_image_handle_release(handle);
			LibC.free(cast out);
			Heif.heif_context_free(ctx);
			throw Errors.kept(e);
		}
		if (!thumb.isNull()) Heif.heif_image_handle_release(thumb);
		Heif.heif_image_handle_release(handle);
		LibC.free(cast out);
		Heif.heif_context_free(ctx);
		return result;
	}

	static function heifPreview(primary:Ptr, out:Ptr<Ptr>, side:Int):Ptr {
		var n = Heif.heif_image_handle_get_number_of_thumbnails(primary);
		if (n <= 0 || n > 65536) return Ptr.nil();
		var ids:Ptr<Int32> = LibC.malloc(n * 4), best = Ptr.nil(), bestLong = 0.0;
		if (ids.isNull()) return best;
		var count = Heif.heif_image_handle_get_list_of_thumbnail_IDs(primary, cast ids, n);
		for (i in 0...Std.int(Math.min(n, count))) {
			out.value = Ptr.nil();
			if (Heif.heif_image_handle_get_thumbnail(primary, ids[i], cast out).toInt() != 0 || out.value.isNull()) continue;
			var thumb = out.value, w = Heif.heif_image_handle_get_width(thumb), h = Heif.heif_image_handle_get_height(thumb);
			var long = Math.max(w, h);
			// (prefer the smallest that covers side; otherwise the largest
			// that's at least half the requested size)
			var nearer = bestLong < side ? long > bestLong : long >= side && long < bestLong;
			if (w > 0 && h > 0 && long >= side / 2 && nearer) {
				if (!best.isNull()) Heif.heif_image_handle_release(best);
				best = thumb;
				bestLong = long;
			} else Heif.heif_image_handle_release(thumb);
		}
		LibC.free(cast ids);
		return best;
	}

	static function heifPixels(handle:Ptr, out:Ptr<Ptr>):LinuxImage {
		ImageLimits.check("SystemImages", Heif.heif_image_handle_get_width(handle), Heif.heif_image_handle_get_height(handle), 4);
		out.value = Ptr.nil();
		// (heif_colorspace_RGB, heif_chroma_interleaved_RGBA; its transformations applied)
		var hr = Heif.heif_decode_image(handle, out, 1, 11, Ptr.nil()).toInt();
		if (hr != 0 || out.value.isNull()) throw ImageError.unsupported("SystemImages: libheif cannot decode it (no decoder for its codec?)");
		var img = out.value, stride:Ptr<Int32> = cast out.add(8);
		stride[0] = 0;
		var pw = Heif.heif_image_get_width(img, 10), ph = Heif.heif_image_get_height(img, 10); // (heif_channel_interleaved)
		try {
			ImageLimits.check("SystemImages", pw, ph, 4);
			var plane = Heif.heif_image_get_plane_readonly(img, 10, cast stride), s = stride[0];
			if (plane.isNull() || s < pw * 4) throw ImageError.corrupt("SystemImages: libheif gave no pixels");
			var rgba = Bytes.alloc(pw * ph * 4);
			for (y in 0...ph)
				BytesPtr.copyIn(rgba, y * pw * 4, plane.add(y * s), pw * 4);
			Heif.heif_image_release(img);
			return {width: pw, height: ph, rgba: rgba};
		} catch (e:haxe.Exception) {
			Heif.heif_image_release(img);
			throw Errors.kept(e);
		}
	}

	// (HEIF's and AVIF's sizes from their ispe boxes, the largest, before any library reads the file)
	static function ispeLimits(path:String) {
		var f = try sys.io.File.read(path, true) catch (e:Dynamic) throw ImageError.corrupt("SystemImages: unreadable");
		var size = try sys.FileSystem.stat(path).size catch (e:Dynamic) 0;
		var head = try f.read(size < 65536 ? size : 65536) catch (e:Dynamic) Bytes.alloc(0);
		f.close();
		var w = 0, h = 0, i = 4;
		while (i + 16 <= head.length) {
			if (head.get(i) == "i".code && head.getString(i, 4) == "ispe") {
				inline function be(p:Int):Int
					return (head.get(p) << 24) | (head.get(p + 1) << 16) | (head.get(p + 2) << 8) | head.get(p + 3);
				var bw = be(i + 8), bh = be(i + 12);
				if ((bw : Float) * bh > (w : Float) * h) {
					w = bw;
					h = bh;
				}
			}
			i++;
		}
		if (w != 0) ImageLimits.check("SystemImages", w, h, 4);
	}

	// --- libavif

	static function avif(path:String):LinuxImage {
		ispeLimits(path);
		var dec = Avif.avifDecoderCreate(), img = Avif.avifImageCreateEmpty();
		var r = Arena.scopedValue(a -> Avif.avifDecoderReadFile(dec, img, a.cstring(path)));
		Avif.avifDecoderDestroy(dec);
		if (r != 0) {
			Avif.avifImageDestroy(img);
			throw ImageError.corrupt("SystemImages: libavif cannot decode it (" + r + ")");
		}
		// (avifImage: width, height first, in every version)
		var dims:Ptr<Int32> = cast img, w = dims[0], h = dims[1];
		try ImageLimits.check("SystemImages", w, h, 4) catch (e:ImageError) {
			Avif.avifImageDestroy(img);
			throw Errors.kept(e);
		}
		// (avifRGBImage: width, height, depth, format first; its pixels and rowBytes last, where
		// their offset differs by version: found as the pointer before a word of width * 4)
		var rgb:Ptr<Int32> = LibC.malloc(256);
		LibC.memset(cast rgb, 0, 256);
		Avif.avifRGBImageSetDefaults(cast rgb, img);
		rgb[2] = 8;
		rgb[3] = 1; // (AVIF_RGB_FORMAT_RGBA)
		Avif.avifRGBImageAllocatePixels(cast rgb);
		var pixels:Ptr<UInt8> = Ptr.nil(), row = 0, k = 16, base:Ptr<UInt8> = cast rgb;
		while (k + 12 <= 256 && pixels.isNull()) {
			var p:Ptr<Ptr> = cast base.add(k), next:Ptr<Int32> = cast base.add(k + 8);
			if (!p.value.isNull() && next.value == w * 4) {
				pixels = cast p.value;
				row = w * 4;
			}
			k += 8;
		}
		var ok = !pixels.isNull() && Avif.avifImageYUVToRGB(img, cast rgb) == 0;
		var rgba = Bytes.alloc(w * h * 4);
		if (ok) for (y in 0...h)
			BytesPtr.copyIn(rgba, y * w * 4, pixels.add(y * row), w * 4);
		Avif.avifRGBImageFreePixels(cast rgb);
		LibC.free(cast rgb);
		Avif.avifImageDestroy(img);
		if (!ok) throw ImageError.corrupt("SystemImages: libavif's colours");
		return {width: w, height: h, rgba: rgba};
	}

	// --- libraw

	static function raw(path:String, side:Int):LinuxImage {
		var lr = Raw.libraw_init(0);
		if (lr.isNull()) throw ImageError.unsupported("SystemImages: libraw");
		function fail(e:ImageError):Dynamic {
			Raw.libraw_close(lr);
			throw e;
		}
		if (Arena.scopedValue(a -> Raw.libraw_open_file(lr, a.cstring(path))) != 0) fail(ImageError.unsupported("SystemImages: libraw cannot read it"));
		var w = Raw.libraw_get_iwidth(lr), h = Raw.libraw_get_iheight(lr);
		try ImageLimits.check("SystemImages", w, h, 4) catch (e:ImageError) fail(e);
		if (side > 0) {
			var preview = try rawPreview(path, lr, side, w, h) catch (_:ImageError) null catch (e:haxe.Exception) {
				Raw.libraw_close(lr);
				throw Errors.kept(e);
			};
			if (preview != null) {
				Raw.libraw_close(lr);
				return preview;
			}
		}
		if (Raw.libraw_unpack(lr) != 0 || Raw.libraw_dcraw_process(lr) != 0) fail(ImageError.corrupt("SystemImages: libraw cannot decode it"));
		var err:Ptr<Int32> = LibC.malloc(8);
		var im:Ptr<UInt8> = cast Raw.libraw_dcraw_make_mem_image(lr, cast err);
		LibC.free(cast err);
		if (im.isNull()) fail(ImageError.corrupt("SystemImages: libraw made no image"));
		// (libraw_processed_image_t: type, height, width, colors, bits, data_size, data: 8-bit RGB, its flip applied)
		var u:Ptr<UInt16> = cast im;
		var ph:Int = u[2], pw:Int = u[3], colors:Int = u[4], bits:Int = u[5];
		var ok = colors == 3 && bits == 8;
		var rgba = Bytes.alloc(ok ? pw * ph * 4 : 0);
		if (ok) {
			var d = im.add(16);
			for (i in 0...pw * ph) {
				rgba.set(4 * i, d[3 * i]);
				rgba.set(4 * i + 1, d[3 * i + 1]);
				rgba.set(4 * i + 2, d[3 * i + 2]);
				rgba.set(4 * i + 3, 255);
			}
		}
		Raw.libraw_dcraw_clear_mem(cast im);
		Raw.libraw_close(lr);
		if (!ok) throw ImageError.unsupported("SystemImages: libraw's image is not 8-bit RGB");
		return {width: pw, height: ph, rgba: rgba};
	}

	static function rawPreview(path:String, lr:Ptr, side:Int, w:Int, h:Int):Null<LinuxImage> {
		if (Raw.libraw_unpack_thumb(lr) != 0) return null;
		var img = Raw.libraw_dcraw_make_mem_thumb(lr, Ptr.nil());
		if (img.isNull()) return null;
		var fields:Ptr<Int32> = cast img;
		var n = fields[3], bytes = null;
		try {
			// (LIBRAW_IMAGE_JPEG; JPEG data after the fixed header, with EXIF)
			if (fields[0] == 1 && n > 0) {
				ImageLimits.memory("SystemImages", n);
				bytes = Bytes.alloc(n);
				BytesPtr.copyIn(bytes, 0, img.add(16), n);
			}
		} catch (e:haxe.Exception) {
			Raw.libraw_dcraw_clear_mem(img);
			throw Errors.kept(e);
		}
		Raw.libraw_dcraw_clear_mem(img);
		if (bytes == null) return null;
		var size = JpegDecoder.size(bytes);
		if (size == null) return null;
		var long = Std.int(Math.max(size.width, size.height));
		if (long < side / 2) return null;
		var d = JpegDecoder.decode(bytes, null, JpegDecoder.scaleFor(long, long, side, side));
		// (a preview without EXIF of its own: the RAW's IFD0 orientation, as
		// libraw's whole decode applies it)
		var o = helder.web.image.Exif.orientation(bytes), up = {width: d.width, height: d.height, rgba: d.rgba};
		if (o == 1) up = helder.web.image.Exif.apply(d.rgba, d.width, d.height, o = helder.web.image.Exif.orientation(head(path, 64 << 10)));
		var turn = helder.web.image.Exif.swaps(o);
		return {width: up.width, height: up.height, rgba: up.rgba, sourceWidth: turn ? h : w, sourceHeight: turn ? w : h};
	}

	// (the file's first max bytes, fewer when it is shorter)
	static function head(path:String, max:Int):Bytes {
		var f = sys.io.File.read(path, true), b = Bytes.alloc(max), n = 0;
		try while (n < max) n += f.readBytes(b, n, max - n) catch (_:haxe.io.Eof) {} catch (e:haxe.Exception) {
			f.close();
			throw Errors.kept(e);
		}
		f.close();
		return b.sub(0, n);
	}
}

@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
class Tiff {
	static function TIFFOpen(path:Ptr, mode:Ptr):Ptr;
	static function TIFFClose(t:Ptr):Void;
	static function TIFFGetField(t:Ptr, tag:Int, out:Ptr):Int;
	static function TIFFGetFieldDefaulted(t:Ptr, tag:Int, out:Ptr):Int;
	static function TIFFReadRGBAImageOriented(t:Ptr, w:Int, h:Int, raster:Ptr, orientation:Int, stop:Int):Int;
	static function TIFFSetErrorHandler(h:Ptr):Ptr;
	static function TIFFSetWarningHandler(h:Ptr):Ptr;
}

// (struct heif_error returns as two words: its code and subcode the first)
@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
class Heif {
	static function heif_init(params:Ptr):hxmc.I64;
	static function heif_have_decoder_for_format(format:Int):Int;
	static function heif_context_alloc():Ptr;
	static function heif_context_free(ctx:Ptr):Void;
	static function heif_context_read_from_file(ctx:Ptr, path:Ptr, options:Ptr):hxmc.I64;
	static function heif_context_read_from_memory_without_copy(ctx:Ptr, data:Ptr, size:hxmc.I64, options:Ptr):hxmc.I64;
	static function heif_context_get_primary_image_handle(ctx:Ptr, out:Ptr):hxmc.I64;
	static function heif_image_handle_get_width(h:Ptr):Int;
	static function heif_image_handle_get_height(h:Ptr):Int;
	static function heif_image_handle_get_number_of_thumbnails(h:Ptr):Int;
	static function heif_image_handle_get_list_of_thumbnail_IDs(h:Ptr, ids:Ptr, n:Int):Int;
	static function heif_image_handle_get_thumbnail(h:Ptr, id:Int, out:Ptr):hxmc.I64;
	static function heif_image_handle_release(h:Ptr):Void;
	static function heif_decode_image(h:Ptr, out:Ptr, colorspace:Int, chroma:Int, options:Ptr):hxmc.I64;
	static function heif_image_get_width(img:Ptr, channel:Int):Int;
	static function heif_image_get_height(img:Ptr, channel:Int):Int;
	static function heif_image_get_plane_readonly(img:Ptr, channel:Int, stride:Ptr):Ptr;
	static function heif_image_release(img:Ptr):Void;
}

@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
class Avif {
	static function avifDecoderCreate():Ptr;
	static function avifDecoderDestroy(d:Ptr):Void;
	static function avifImageCreateEmpty():Ptr;
	static function avifImageDestroy(i:Ptr):Void;
	static function avifDecoderReadFile(d:Ptr, img:Ptr, path:Ptr):Int;
	static function avifDecoderReadMemory(d:Ptr, img:Ptr, data:Ptr, size:hxmc.I64):Int;
	static function avifRGBImageSetDefaults(rgb:Ptr, img:Ptr):Void;
	static function avifRGBImageAllocatePixels(rgb:Ptr):Int;
	static function avifImageYUVToRGB(img:Ptr, rgb:Ptr):Int;
	static function avifRGBImageFreePixels(rgb:Ptr):Void;
}

@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
class Raw {
	static function libraw_init(flags:Int):Ptr;
	static function libraw_open_file(lr:Ptr, path:Ptr):Int;
	static function libraw_get_iwidth(lr:Ptr):Int;
	static function libraw_get_iheight(lr:Ptr):Int;
	static function libraw_unpack(lr:Ptr):Int;
	static function libraw_unpack_thumb(lr:Ptr):Int;
	static function libraw_dcraw_make_mem_thumb(lr:Ptr, err:Ptr):Ptr;
	static function libraw_dcraw_process(lr:Ptr):Int;
	static function libraw_dcraw_make_mem_image(lr:Ptr, err:Ptr):Ptr;
	static function libraw_dcraw_clear_mem(img:Ptr):Void;
	static function libraw_close(lr:Ptr):Void;
}
