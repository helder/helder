package helder.core.css;

#if (target.name == "hxmc")
import hxmc.rt.StrView;
import hxmc.simd.U16x8;
import hxmc.simd.U8x16;
#end

// SIMD / fast-path string scanner for the CSS tokenizer: scans plain runs
// inside CSS string literals up to quote, backslash, LF, FF, CR, NUL, or
// (in 2-byte strings) surrogates, 16 bytes (or 8 UTF-16 units) at a time on hxmc.
@:noCompletion class CssScan {
	public static inline function stopString(s:String, from:Int, to:Int, quote:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == quote || c == 92 || c == 10 || c == 13 || c == 12 || c == 0 || (c >= 0xD800 && c < 0xE000)) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : findString(s, i, to, quote) #end;
	}

	#if (target.name == "hxmc")
	@:hxmc.kernel static function findString(s:String, from:Int, to:Int, quote:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var vq = U8x16.splat(quote);
			var vbs = U8x16.splat(92);
			var vlf = U8x16.splat(10);
			var vcr = U8x16.splat(13);
			var vff = U8x16.splat(12);
			var vz = U8x16.zero();
			while (i + 16 <= to) {
				var v = U8x16.loadSpan(u, i);
				var m = (v.eq(vq) | v.eq(vbs) | v.eq(vlf) | v.eq(vcr) | v.eq(vff) | v.eq(vz)).bitmask();
				if (m != 0) return i + ctz16(m);
				i += 16;
			}
			while (i < to) {
				var c:Int = u[i];
				if (c == quote || c == 92 || c == 10 || c == 13 || c == 12 || c == 0) return i;
				i++;
			}
			return to;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var vq = U16x8.splat(quote);
		var vbs = U16x8.splat(92);
		var vlf = U16x8.splat(10);
		var vcr = U16x8.splat(13);
		var vff = U16x8.splat(12);
		var vz = U16x8.zero();
		var vsurMask = U16x8.splat(0xF800);
		var vsurVal = U16x8.splat(0xD800);
		while (i + 8 <= to) {
			var v = U16x8.loadSpan(bytes, 2 * i);
			var m = (v.eq(vq) | v.eq(vbs) | v.eq(vlf) | v.eq(vcr) | v.eq(vff) | v.eq(vz) | (v & vsurMask).eq(vsurVal)).asI8x16().bitmask();
			if (m != 0) return i + (ctz16(m) >> 1);
			i += 8;
		}
		while (i < to) {
			var c:Int = w[i];
			if (c == quote || c == 92 || c == 10 || c == 13 || c == 12 || c == 0 || (c >= 0xD800 && c < 0xE000)) return i;
			i++;
		}
		return to;
	}

	static inline function ctz16(m:Int):Int {
		var k = 0;
		if ((m & 0xFF) == 0) {
			m >>>= 8;
			k += 8;
		}
		if ((m & 0x0F) == 0) {
			m >>>= 4;
			k += 4;
		}
		if ((m & 0x03) == 0) {
			m >>>= 2;
			k += 2;
		}
		if ((m & 0x01) == 0) k += 1;
		return k;
	}
	#end
}
