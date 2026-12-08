package helder.engine.dom;

#if (target.name == "hxmc")
import hxmc.rt.StrView;
import hxmc.simd.U16x8;
import hxmc.simd.U8x16;
#end

// The tokenizer's text runs: the next unit that ends one (a, b, NUL or CR),
// 16 units at a time (8 in a string of two bytes a unit). A kernel
// (@:hxmc.kernel): it reads the string through StrView's spans, each access
// checked, and touches no GC object; Eval and JavaScript scan a unit at a time.
@:noCompletion class Scan {
	// the first index in s[from, to) holding a, b, 0 or 13 (to: none): a
	// short run's end found where it is called, a long one's by the kernel
	public static inline function stop(s:String, from:Int, to:Int, a:Int, b:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == a || c == b || c == 0 || c == 13) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : find(s, i, to, a, b) #end;
	}

	#if (target.name == "hxmc")
	@:hxmc.kernel static function find(s:String, from:Int, to:Int, a:Int, b:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var va = U8x16.splat(a), vb = U8x16.splat(b), vz = U8x16.zero(), vr = U8x16.splat(13);
			while (i + 16 <= to) {
				var v = U8x16.loadSpan(u, i);
				var m = (v.eq(va) | v.eq(vb) | v.eq(vz) | v.eq(vr)).bitmask();
				if (m != 0) return i + low(m);
				i += 16;
			}
			while (i < to) {
				var c:Int = u[i];
				if (c == a || c == b || c == 0 || c == 13) return i;
				i++;
			}
			return to;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var va = U16x8.splat(a), vb = U16x8.splat(b), vz = U16x8.zero(), vr = U16x8.splat(13);
		while (i + 8 <= to) {
			var v = U16x8.loadSpan(bytes, 2 * i);
			var m = (v.eq(va) | v.eq(vb) | v.eq(vz) | v.eq(vr)).asI8x16().bitmask();
			if (m != 0) return i + (low(m) >> 1);
			i += 8;
		}
		while (i < to) {
			var c:Int = w[i];
			if (c == a || c == b || c == 0 || c == 13) return i;
			i++;
		}
		return to;
	}

	// the lowest set bit's index in a non-zero 16-bit mask
	static inline function low(m:Int):Int {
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
