package helder.web.image.png;

import helder.web.image.ByteReader;
import helder.web.image.DecodeBudget;
import helder.web.image.Image;
import helder.web.image.ImageError;
import helder.web.image.ImageLimits;
import helder.web.image.ImageMemory;
import haxe.io.Bytes;
import hxmc.ReadOnlySpan;
import hxmc.Span;

// PNG files decoded to RGBA8 (Image.decode): every colour type (grey, RGB,
// palette, grey with alpha, RGBA), bit depths 1 to 16 (16 kept to their
// high byte), tRNS transparency (a palette's alphas, a grey or RGB colour
// key), the five scanline filters, Adam7 interlacing (PngCore's, the one
// decoder, which ImageJobs runs as a GC-free job); animated PNGs' frames
// (frames: APNG's regions, blends and disposals, as Chromium composes
// them). A still's gAMA is applied where no sRGB or iCCP says otherwise;
// colour profiles are not. Errors are thrown as strings ("PngDecoder: ...").
class PngDecoder {
	// the pixels: width * height * 4 bytes, rows top to bottom, straight alpha
	// (an animated PNG's: its default image)
	// (mem: where its pixels are; ImageMemory)
	public static function decode(png:Bytes, ?mem:ImageMemory):{width:Int, height:Int, rgba:Bytes} {
		var out = ImageLimits.guard("PngDecoder", () -> still(png, mem ?? ImageMemory.gc));
		gamma(png, out.rgba);
		return out;
	}

	// whether a PNG file's header has no alpha channel and no tRNS chunk (every decoded pixel has alpha 255)
	public static function isOpaque(png:Bytes):Bool {
		var info = Bytes.alloc(PngCore.INFO);
		if (PngCore.info(ReadOnlySpan.ofBytes(png), Span.ofBytes(info)) != 0) return false;
		var t = info.getInt32(PngCore.TYPE);
		return (t == 0 || t == 2 || t == 3) && info.getInt32(PngCore.TRNS_LEN) == 0;
	}

	// (a gAMA chunk without sRGB or iCCP: the samples' light, sample ^ (1 / gamma), on an sRGB display, as
	// Chromium shows it; a gamma of sRGB's about 1 / 2.2 left alone)
	static function gamma(png:Bytes, out:Bytes) {
		var r = new ByteReader(png), g = 0.0, at = 8;
		while (r.has(at, 8)) {
			var len = r.be32(at), name = r.string(at + 4, 4);
			if (name == "sRGB" || name == "iCCP" || name == "IDAT" || len < 0) break;
			if (name == "gAMA" && len == 4 && r.has(at + 8, 4)) g = r.be32(at + 8) / 100000;
			at += 12 + len;
		}
		if (g <= 0 || Math.abs(g - 0.45455) < 0.01) return;
		var lut = [for (k in 0...256) {
			var light = Math.pow(k / 255, 1 / g);
			var e = light <= 0.0031308 ? 12.92 * light : 1.055 * Math.pow(light, 1 / 2.4) - 0.055;
			Math.round(Math.max(0, Math.min(1, e)) * 255);
		}];
		var i = 0;
		while (i < out.length) {
			for (c in i...i + 3) out.set(c, lut[out.get(c)]);
			i += 4;
		}
	}

	static function still(png:Bytes, mem:ImageMemory):{width:Int, height:Int, rgba:Bytes} {
		var info = header(png);
		var w = info.getInt32(PngCore.WIDTH), h = info.getInt32(PngCore.HEIGHT);
		var px = w * h * 4, out = mem.bytes(px);
		// (decoded in the result when it is the room needed, else beside it, the pixels copied in)
		if (PngCore.bufferLength(ReadOnlySpan.ofBytes(info), w, h) == px)
			check(PngCore.decode(ReadOnlySpan.ofBytes(png), Span.ofBytes(info), Span.ofBytes(out)), info);
		else
			beside(png, info, null, w, h, out);
		return {width: w, height: h, rgba: out};
	}

	// (the header read: its info; an error thrown)
	static function header(png:Bytes):Bytes {
		var info = Bytes.alloc(PngCore.INFO);
		check(PngCore.info(ReadOnlySpan.ofBytes(png), Span.ofBytes(info)), info);
		// (the pixels, and the rows decoded beside them when they are more)
		var w = info.getInt32(PngCore.WIDTH), h = info.getInt32(PngCore.HEIGHT);
		ImageLimits.check("PngDecoder", w, h, 4);
		var len = PngCore.bufferLength(ReadOnlySpan.ofBytes(info), w, h);
		ImageLimits.memory("PngDecoder", (w : Float) * h * 4 + (len == w * h * 4 ? 0 : len));
		return info;
	}

	static function check(e:Int, info:Bytes)
		if (e != 0) throw PngCore.error(e, info);

	// (decoded into a buffer of its own, the pixels copied to out: the file's
	// image data, or a frame's zlib stream; on hxmc off the GC heap, an owned
	// Buffer closed on every path)
	static function beside(png:Bytes, info:Bytes, data:Null<Bytes>, w:Int, h:Int, out:Bytes) {
		var len = PngCore.bufferLength(ReadOnlySpan.ofBytes(info), w, h);
		#if (target.name == "hxmc")
		var e = hxmc.Buffer.scoped(len, b -> {
			var e = data == null ? PngCore.decode(ReadOnlySpan.ofBytes(png), Span.ofBytes(info), Span.ofBuffer(b))
				: PngCore.decodeStream(ReadOnlySpan.ofBytes(png), Span.ofBytes(info), ReadOnlySpan.ofBytes(data), w, h, Span.ofBuffer(b));
			if (e == 0) b.blitToBytes(0, out, 0, out.length);
			e;
		});
		#else
		var b = Bytes.alloc(len);
		var e = data == null ? PngCore.decode(ReadOnlySpan.ofBytes(png), Span.ofBytes(info), Span.ofBytes(b))
			: PngCore.decodeStream(ReadOnlySpan.ofBytes(png), Span.ofBytes(info), ReadOnlySpan.ofBytes(data), w, h, Span.ofBytes(b));
		if (e == 0) out.blit(0, b, 0, out.length);
		#end
		check(e, info);
	}

	// a frame's region: its zlib stream, w x h pixels of the header's format
	static function region(png:Bytes, info:Bytes, data:Bytes, w:Int, h:Int):Bytes {
		var out = Bytes.alloc(w * h * 4);
		beside(png, info, data, w, h, out);
		return out;
	}

	// an animated PNG's frames (APNG: acTL, fcTL, fdAT), each composed over
	// the ones before as browsers compose them (its region drawn as it
	// says: replacing what was there or over it; then left, cleared or put
	// back as it was), with its delay (seconds) and the repetitions after
	// the first play (-1: forever); a PNG without animation, its image as
	// the one frame. A frame drawn over another blends with straight alpha.
	public static function frames(png:Bytes):{width:Int, height:Int, repetitions:Int, frames:Array<{rgba:Bytes, delay:Float}>}
		return ImageLimits.guard("PngDecoder", () -> animated(png));

	static function animated(png:Bytes):{width:Int, height:Int, repetitions:Int, frames:Array<{rgba:Bytes, delay:Float}>} {
		var info = header(png);
		var w = info.getInt32(PngCore.WIDTH), height = info.getInt32(PngCore.HEIGHT);
		var f = animation(png);
		if (f.frames.length == 0)
			return {width: w, height: height, repetitions: 0, frames: [{rgba: still(png, ImageMemory.gc).rgba, delay: 0.0}]};
		// (the canvas, the one put back, then each frame's copy and its region)
		var budget = new DecodeBudget("PngDecoder", (w : Float) * height * 8);
		var canvas = Bytes.alloc(w * height * 4), out = [];
		for (k in 0...f.frames.length) {
			var a = f.frames[k];
			// (no sum that could overflow: each side within what is left of the image)
			if (a.x < 0 || a.y < 0 || a.width <= 0 || a.height <= 0 || a.x > w || a.y > height || a.width > w - a.x || a.height > height - a.y)
				throw ImageError.corrupt("PngDecoder: a frame outside the image");
			budget.add((w : Float) * height * 4 + (a.width : Float) * a.height * 4 + PngCore.bufferLength(ReadOnlySpan.ofBytes(info), a.width, a.height));
			var sub = region(png, info, a.inIdat ? f.idat : a.parts.getBytes(), a.width, a.height);
			// (put back after it: the canvas before it; the first frame's "previous" is a clear)
			var before = a.dispose == 2 && k > 0 ? canvas.sub(0, canvas.length) : null;
			for (y in 0...a.height) {
				var o = 4 * ((a.y + y) * w + a.x), s = 4 * y * a.width;
				if (a.blend == 0) canvas.blit(o, sub, s, 4 * a.width) else
					for (i in 0...a.width)
						Image.over(canvas, o + 4 * i, sub, s + 4 * i);
			}
			out.push({rgba: canvas.sub(0, canvas.length), delay: a.delay});
			if (a.dispose == 1 || (a.dispose == 2 && before == null))
				for (y in 0...a.height)
					canvas.fill(4 * ((a.y + y) * w + a.x), 4 * a.width, 0);
			else if (before != null) canvas = before;
		}
		return {width: w, height: height, repetitions: f.plays == 0 ? -1 : f.plays - 1, frames: out};
	}

	// (APNG's chunks: acTL's plays, each fcTL's frame and its fdAT data,
	// the default image's IDAT data when a frame is it; the file's other
	// chunks are PngCore's)
	static function animation(file:Bytes):{plays:Int, frames:Array<ApngFrame>, idat:Bytes} {
		var png = new ByteReader(file);
		var frames = [], plays = 0, idat = new haxe.io.BytesBuffer(), frame:Null<ApngFrame> = null, seenIdat = false;
		var p = 8;
		while (p + 8 <= png.length) {
			var n = png.be32(p), name = png.string(p + 4, 4), at = p + 8;
			if (n < 0 || n > png.length - at - 4) break;
			switch name {
				case "acTL" if (n >= 8):
					plays = png.be32(at + 4);
				case "fcTL" if (n >= 26):
					frame = new ApngFrame();
					frame.width = png.be32(at + 4);
					frame.height = png.be32(at + 8);
					frame.x = png.be32(at + 12);
					frame.y = png.be32(at + 16);
					var num = (png.u8(at + 20) << 8) | png.u8(at + 21), den = (png.u8(at + 22) << 8) | png.u8(at + 23);
					frame.delay = num / (den == 0 ? 100 : den);
					frame.dispose = png.u8(at + 24);
					frame.blend = png.u8(at + 25);
					// (before the image data: the default image is the first frame)
					frame.inIdat = !seenIdat;
					frames.push(frame);
				case "IDAT":
					seenIdat = true;
					png.addTo(idat, at, n);
				case "fdAT" if (frame != null && n >= 4):
					png.addTo(frame.parts, at + 4, n - 4);
				case "IEND":
					break;
				case _:
			}
			p += 12 + n;
		}
		return {plays: plays, frames: frames, idat: idat.getBytes()};
	}


}

// (an fcTL's frame: its region, delay, how it is drawn (blend: 0 source,
// 1 over) and left (dispose: 0 none, 1 background, 2 previous), its data)
private class ApngFrame {
	public var width = 0;
	public var height = 0;
	public var x = 0;
	public var y = 0;
	public var delay = 0.0;
	public var dispose = 0;
	public var blend = 0;
	public var inIdat = false;
	public final parts = new haxe.io.BytesBuffer();

	public function new() {}
}
