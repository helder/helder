package helder.js.eval;

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.I64;
import hxmc.rt.Str;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
#end

// Lazy immutable cons-string (rope) kept solely within helder.js.eval Slots and Ref cells.
// Flattened transparently before escaping to DOM, built-ins, object properties, or Haxe callers,
// turning O(N^2) `s += part` loops into O(N) single-pass exact-size allocations.
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
@:hxmc.unsafe(gc)
#end
class StrRope {
	// Minimum combined length to build a rope when joining two flat Strings.
	public static inline var MIN_LEN = 24;
	public static inline var MAX_LEN = helder.js.Strings.MAX_LENGTH;

	public var left:Dynamic;
	public var right:Dynamic;
	public final len:Int;
	public final wide:Bool;
	public var flat:Null<String> = null;

	static var work:Array<Dynamic> = [];
	static var leaves:Array<String> = [];

	public inline function new(left:Dynamic, right:Dynamic, len:Int, wide:Bool) {
		this.left = left;
		this.right = right;
		this.len = len;
		this.wide = wide;
	}

	public static inline function isWide(s:String):Bool {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		return !Str.isOne(s);
		#else
		return false;
		#end
	}

	public static inline function flattenIf(v:Dynamic):Dynamic
		return Std.isOfType(v, StrRope) ? (cast v : StrRope).flatten() : v;

	// Concatenate two values where each is either String or StrRope.
	public static function concat(a:Dynamic, b:Dynamic):Dynamic {
		var aRope = Std.isOfType(a, StrRope);
		var bRope = Std.isOfType(b, StrRope);
		if (!aRope && !bRope) {
			var sa:String = cast a, sb:String = cast b;
			var la = sa.length;
			if (la == 0) return sb;
			var lb = sb.length;
			if (lb == 0) return sa;
			var tot = la + lb;
			if (tot < 0 || tot > MAX_LEN) Lib.error("RangeError", "Invalid string length");
			if (tot < MIN_LEN) return sa + sb;
			return new StrRope(sa, sb, tot, isWide(sa) || isWide(sb));
		}
		var la = aRope ? (cast a : StrRope).len : (cast a : String).length;
		if (la == 0) return b;
		var lb = bRope ? (cast b : StrRope).len : (cast b : String).length;
		if (lb == 0) return a;
		var tot = la + lb;
		if (tot < 0 || tot > MAX_LEN) Lib.error("RangeError", "Invalid string length");
		var wa = aRope ? (cast a : StrRope).wide : isWide(cast a);
		var wb = bRope ? (cast b : StrRope).wide : isWide(cast b);
		return new StrRope(a, b, tot, wa || wb);
	}

	// Fast string-or-rope addition for Slots operands. Returns null if neither operand is String/StrRope.
	public static function addSlots(a:Dynamic, aIsNum:Bool, aNum:Float, b:Dynamic, bIsNum:Bool, bNum:Float):Dynamic {
		if (!aIsNum && (Kind.string(a) || Std.isOfType(a, StrRope))) {
			if (bIsNum) return concat(a, Seed.numberText(bNum));
			if (Kind.string(b) || Std.isOfType(b, StrRope)) return concat(a, b);
			return concat(a, Seed.plusText(b));
		}
		if (!bIsNum && (Kind.string(b) || Std.isOfType(b, StrRope))) {
			if (aIsNum) return concat(Seed.numberText(aNum), b);
			return concat(Seed.plusText(a), b);
		}
		return null;
	}

	public function flatten():String {
		if (flat != null) return flat;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		var w = work, lv = leaves;
		var wBase = w.length, lvBase = lv.length;
		var cur:Dynamic = this;
		while (true) {
			if (Std.isOfType(cur, StrRope)) {
				var r:StrRope = cast cur;
				if (r.flat != null) {
					if (r.flat.length > 0) lv.push(r.flat);
				} else {
					w.push(r.right);
					cur = r.left;
					continue;
				}
			} else {
				var s:String = cast cur;
				if (s.length > 0) lv.push(s);
			}
			if (w.length == wBase) break;
			cur = w.pop();
		}
		var out:String;
		var end = lv.length;
		var count = end - lvBase;
		if (count == 0) {
			out = "";
		} else if (count == 1) {
			out = lv[lvBase];
		} else if (!wide) {
			out = Str.make1(len);
			// No allocations below: raw payload addresses stay valid across the copy loop.
			var dst = Str.unitsAddr(out);
			var off = 0;
			var i = lvBase;
			while (i < end) {
				var s = lv[i++];
				var n = s.length;
				LibC.memcpy(dst.add(off), Str.unitsAddr(s), (n : I64));
				off += n;
			}
		} else {
			out = Str.make2(len);
			// No allocations below: raw payload addresses stay valid across the copy loop.
			var dst = Str.unitsAddr(out);
			var off = 0;
			var i = lvBase;
			while (i < end) {
				var s = lv[i++];
				var n = s.length;
				if (Str.isOne(s)) {
					var src = Str.unitsAddr(s);
					var d = dst.add(off << 1);
					var j = 0;
					while (j < n) {
						Mem.setU16At(d, 0, j, Mem.getU8At(src, 0, j));
						j++;
					}
				} else {
					LibC.memcpy(dst.add(off << 1), Str.unitsAddr(s), ((n << 1) : I64));
				}
				off += n;
			}
		}
		for (i in lvBase...end) lv[i] = null;
		if (lvBase == 0 && end > 4096) leaves = [] else lv.resize(lvBase);
		if (wBase == 0 && w.length == 0 && count > 4096) work = [];
		flat = out;
		left = null;
		right = null;
		return out;
		#else
		var buf = new StringBuf();
		var w:Array<Dynamic> = [this];
		while (w.length > 0) {
			var cur:Dynamic = w.pop();
			if (Std.isOfType(cur, StrRope)) {
				var r:StrRope = cast cur;
				if (r.flat != null) buf.add(r.flat);
				else {
					w.push(r.right);
					w.push(r.left);
				}
			} else {
				buf.add((cast cur : String));
			}
		}
		var out = buf.toString();
		flat = out;
		left = null;
		right = null;
		return out;
		#end
	}
}
