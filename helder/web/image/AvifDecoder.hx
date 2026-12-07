package helder.web.image;

import haxe.io.Bytes;

// AVIF (ISOBMFF) detection, header size parsing, and zero-bloat native OS
// decoding: Apple ImageIO (macOS 13+ / iOS 16+), Windows WIC (AV1 extension),
// and Linux runtime-loaded libavif / libheif.
class AvifDecoder {
	// True when the bytes start with an ISOBMFF `ftyp` box whose major or
	// compatible brand is `avif` or `avis`.
	public static function is(b:Bytes, offset = 0, length = -1):Bool {
		var n = length < 0 ? b.length - offset : length;
		if (offset < 0 || n < 12 || offset > b.length - n) return false;
		if (b.get(offset + 4) != "f".code || b.get(offset + 5) != "t".code || b.get(offset + 6) != "y".code || b.get(offset + 7) != "p".code)
			return false;
		var boxSize = be32(b, offset);
		var header = 8;
		var boxEnd = n;
		if (boxSize == 1) {
			if (n < 24) return false;
			header = 16;
			var hi = be32(b, offset + 8), lo = be32(b, offset + 12);
			if (hi == 0 && lo > 0 && lo < n) boxEnd = lo;
		} else if (boxSize != 0) {
			if (boxSize < 12) return false;
			if (boxSize < n) boxEnd = boxSize;
		}
		if (header + 4 > boxEnd) return false;
		if (isAvifBrand(b, offset + header)) return true;
		// Compatible brands follow the 4-byte major brand and 4-byte minor_version.
		var p = header + 8;
		while (p + 4 <= boxEnd) {
			if (isAvifBrand(b, offset + p)) return true;
			p += 4;
		}
		return false;
	}

	// Primary image dimensions from the ISOBMFF `ispe` box (accounting for
	// `irot` 90/270-degree rotation when present), or null if absent/truncated.
	public static function size(b:Bytes, offset = 0, length = -1):Null<{width:Int, height:Int}> {
		var n = length < 0 ? b.length - offset : length;
		if (!is(b, offset, n)) return null;
		var lim = n < 65536 ? n : 65536;
		var w = 0, h = 0, swap = false;
		var i = 4;
		while (i + 4 <= lim) {
			var c0 = b.get(offset + i);
			if (c0 == "i".code && i + 16 <= lim && b.get(offset + i + 1) == "s".code && b.get(offset + i + 2) == "p".code
				&& b.get(offset + i + 3) == "e".code) {
				var boxSize = be32(b, offset + i - 4);
				if (boxSize == 20) {
					var bw = be32(b, offset + i + 8);
					var bh = be32(b, offset + i + 12);
					if (bw > 0 && bh > 0 && (bw : Float) * bh > (w : Float) * h) {
						w = bw;
						h = bh;
					}
				}
			} else if (c0 == "i".code && i + 5 <= lim && b.get(offset + i + 1) == "r".code && b.get(offset + i + 2) == "o".code
				&& b.get(offset + i + 3) == "t".code) {
				var boxSize = be32(b, offset + i - 4);
				if (boxSize == 9) {
					var angle = b.get(offset + i + 4) & 3;
					if (angle == 1 || angle == 3) swap = true;
				}
			}
			i++;
		}
		if (w <= 0 || h <= 0) return null;
		return swap ? {width: h, height: w} : {width: w, height: h};
	}

	// Decodes an AVIF image through the platform's native OS image decoder.
	// Returns RGBA8 pixels (`premultiplied == true` when already premultiplied
	// by Apple ImageIO, avoiding redundant unpremultiply/premultiply passes).
	public static function decode(bytes:Bytes):{width:Int, height:Int, rgba:Bytes, premultiplied:Bool} {
		#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64" || (!hxmc.target && helder.os == "macos"))
		var d = helder.platform.apple.Images.decodePremultiplied(bytes);
		return {width: d.width, height: d.height, rgba: d.rgba, premultiplied: true};
		#elseif (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		var d = helder.platform.windows.Images.decode(bytes);
		return {width: d.width, height: d.height, rgba: d.rgba, premultiplied: false};
		#elseif ((hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux")) && hxmc.libc == "glibc")
		var d = helder.platform.linux.Images.decodeAvif(bytes);
		return {width: d.width, height: d.height, rgba: d.rgba, premultiplied: false};
		#else
		throw ImageError.unsupported("AvifDecoder: AVIF decoding is not available on this platform");
		#end
	}

	static inline function isAvifBrand(b:Bytes, p:Int):Bool {
		return b.get(p) == "a".code
			&& b.get(p + 1) == "v".code
			&& b.get(p + 2) == "i".code
			&& (b.get(p + 3) == "f".code || b.get(p + 3) == "s".code);
	}

	static inline function be32(b:Bytes, p:Int):Int
		return (b.get(p) << 24) | (b.get(p + 1) << 16) | (b.get(p + 2) << 8) | b.get(p + 3);
}
