package helder.platform.windows;

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
import haxe.io.Bytes;
import helder.core.async.Errors;
import helder.web.image.Exif;
import helder.web.image.ImageError;
import helder.web.image.ImageLimits;
import hxmc.unsafe.*;

// Windows native image decoding from memory via WIC (IWICImagingFactory):
// decodes AVIF (when the AV1 Video Extension is installed) and other WIC-backed
// formats directly from Bytes into straight RGBA8 with EXIF orientation applied.
@:hxmc.unsafe(gc)
class Images {
	static final CLSID_WICImagingFactory = Com.guid(0xCACAF262, 0x9370, 0x4615, [0xA1, 0x3B, 0x9F, 0x55, 0x39, 0xDA, 0x4C, 0x0A]);
	static final IID_IWICImagingFactory = Com.guid(0xEC5EC8A9, 0xC395, 0x4314, [0x9C, 0x77, 0x54, 0xD7, 0xA9, 0x35, 0xFF, 0x70]);
	// GUID_WICPixelFormat32bppRGBA
	static final RGBA = Com.guid(0xF5C7AD2D, 0x6A8D, 0x43DD, [0xA7, 0xA8, 0xA2, 0x99, 0x35, 0x26, 0x1A, 0xE9]);

	public static inline function available():Bool
		return true;

	public static function decode(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		var com = Ole32.CoInitializeEx(Ptr.nil(), 0);
		if (com < 0 && com != 0x80010106) throw ImageError.unsupported("Images: COM could not start");
		try {
			var d = decodeMemory(bytes);
			if (com >= 0) Ole32.CoUninitialize();
			return d;
		} catch (e:haxe.Exception) {
			if (com >= 0) Ole32.CoUninitialize();
			throw Errors.kept(e);
		}
	}

	static function decodeMemory(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		var held:Array<Ptr> = [];
		var out:Ptr<Ptr> = LibC.malloc(8);
		out.value = Ptr.nil();
		var copy = IoBuffer.alloc(bytes.length);
		copy.view().blit(0, bytes, 0, bytes.length);
		function done() {
			for (i in 0...held.length)
				Com.release(held[held.length - 1 - i]);
			copy.free();
			LibC.free(cast out);
		}
		Ole32.CoCreateInstance(CLSID_WICImagingFactory, Ptr.nil(), 1, IID_IWICImagingFactory, out);
		var factory = out.value;
		if (factory.isNull()) {
			done();
			throw ImageError.unsupported("Images: no WIC");
		}
		held.push(factory);
		out.value = Ptr.nil();
		if (IWICImagingFactory.CreateStream(factory, out) < 0 || out.value.isNull()) {
			done();
			throw ImageError.unsupported("Images: no WIC stream");
		}
		var stream = out.value;
		held.push(stream);
		if (IWICStream.InitializeFromMemory(stream, copy.ptr, bytes.length) < 0) {
			done();
			throw ImageError.corrupt("Images: WIC stream init failed");
		}
		out.value = Ptr.nil();
		// WICDecodeMetadataCacheOnDemand = 0
		var hr = IWICImagingFactory.CreateDecoderFromStream(factory, stream, Ptr.nil(), 0, out);
		if (hr < 0 || out.value.isNull()) {
			done();
			// WINCODEC_ERR_COMPONENTNOTFOUND = 0x88982F50
			throw hr == 0x88982F50 ? ImageError.unsupported("Images: no WIC codec for this format") : ImageError.corrupt("Images: WIC cannot read it (0x"
				+ StringTools.hex(hr, 8) + ")");
		}
		var decoder = out.value;
		held.push(decoder);
		out.value = Ptr.nil();
		if (IWICBitmapDecoder.GetFrame(decoder, 0, out) < 0 || out.value.isNull()) {
			done();
			throw ImageError.corrupt("Images: no frame");
		}
		var frame = out.value;
		held.push(frame);
		var size:Ptr<Int32> = LibC.malloc(8);
		size[0] = size[1] = 0;
		IWICBitmapSource.GetSize(frame, cast size, cast size.add(4));
		var w = size[0], h = size[1];
		LibC.free(cast size);
		try ImageLimits.check("Images", w, h, 4) catch (e:ImageError) {
			done();
			throw Errors.kept(e);
		}
		out.value = Ptr.nil();
		IWICImagingFactory.CreateFormatConverter(factory, out);
		var conv = out.value;
		if (conv.isNull()) {
			done();
			throw ImageError.unsupported("Images: no converter");
		}
		held.push(conv);
		if (IWICFormatConverter.Initialize(conv, frame, RGBA, 0, Ptr.nil(), 0, 0) < 0) {
			done();
			throw ImageError.unsupported("Images: not convertible to RGBA");
		}
		var o = orientation(frame);
		var n = w * h * 4, buf = LibC.malloc((n : hxmc.I64));
		var r = IWICBitmapSource.CopyPixels(conv, Ptr.nil(), w * 4, n, buf);
		var rgba = Bytes.alloc(n);
		if (r >= 0) BytesPtr.copyIn(rgba, 0, buf, n);
		LibC.free(buf);
		done();
		if (r < 0) throw ImageError.corrupt("Images: WIC CopyPixels failed (0x" + StringTools.hex(r, 8) + ")");
		var up = Exif.apply(rgba, w, h, o);
		return {width: up.width, height: up.height, rgba: up.rgba};
	}

	static function orientation(frame:Ptr):Int {
		var out:Ptr<Ptr> = LibC.malloc(8);
		out.value = Ptr.nil();
		var o = 1;
		if (IWICBitmapFrameDecode.GetMetadataQueryReader(frame, out) >= 0 && !out.value.isNull()) {
			var reader = out.value;
			var pv:Ptr<UInt16> = LibC.malloc(24);
			for (q in ["System.Photo.Orientation", "/app1/ifd/{ushort=274}", "/ifd/{ushort=274}"]) {
				LibC.memset(cast pv, 0, 24);
				var hr = Arena.scopedValue(a -> IWICMetadataQueryReader.GetMetadataByName(reader, a.wstring(q), cast pv));
				if (hr >= 0 && pv[0] == 18 && pv[4] >= 1 && pv[4] <= 8) {
					o = pv[4];
					break;
				}
				if (hr >= 0) Ole32.PropVariantClear(cast pv);
			}
			LibC.free(cast pv);
			Com.release(reader);
		}
		LibC.free(cast out);
		return o;
	}
}

@:hxmc.c @:hxmc.lib("ole32")
private extern class Ole32 {
	static function CoInitializeEx(reserved:Ptr, coInit:Int):Int;
	static function CoUninitialize():Void;
	static function CoCreateInstance(clsid:Ptr, outer:Ptr, clsContext:Int, riid:Ptr, out:Ptr<Ptr>):Int;
	static function PropVariantClear(pvar:Ptr):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICImagingFactory {
	@:slot(4) static function CreateDecoderFromStream(self:Ptr, stream:Ptr, vendor:Ptr, options:Int, out:Ptr<Ptr>):Int;
	@:slot(10) static function CreateFormatConverter(self:Ptr, out:Ptr<Ptr>):Int;
	@:slot(14) static function CreateStream(self:Ptr, out:Ptr<Ptr>):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICStream {
	@:slot(16) static function InitializeFromMemory(self:Ptr, buffer:Ptr, size:Int):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICBitmapDecoder {
	@:slot(13) static function GetFrame(self:Ptr, index:Int, out:Ptr<Ptr>):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICBitmapFrameDecode {
	@:slot(8) static function GetMetadataQueryReader(self:Ptr, out:Ptr<Ptr>):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICMetadataQueryReader {
	@:slot(5) static function GetMetadataByName(self:Ptr, name:Ptr, value:Ptr):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICBitmapSource {
	@:slot(3) static function GetSize(self:Ptr, w:Ptr, h:Ptr):Int;
	@:slot(7) static function CopyPixels(self:Ptr, rect:Ptr, stride:Int, size:Int, buffer:Ptr):Int;
}

@:build(helder.platform.windows.Com.build())
@:hxmc.unsafe(gc)
private class IWICFormatConverter {
	@:slot(8) static function Initialize(self:Ptr, source:Ptr, format:Ptr, dither:Int, palette:Ptr, alpha:Float, paletteType:Int):Int;
}
#end
