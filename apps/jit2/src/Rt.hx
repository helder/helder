import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// jit2's runtime: values, the roots area, the pending exception and the
// helpers compiled code calls (C ABI, exported). See DESIGN.md.
//
// A value is a 64-bit word in hxmc's encoding (docs/hxmc.md, "Values of type
// parameters"): a reference below 2^48, a double as its bits plus 2^49, an
// int32 under the prefix 0xFFFF. jit2 adds small words in the reference range
// that are never addresses: undefined 0x0A, null 0x02, false 0x06, true 0x07,
// and 0, the hole, which is no value (an exception is pending, a slot is empty).
@:hxmc.unsafe(gc)
class Rt {
	public static inline var HOLE = 0;
	public static inline var NULL = 2;
	public static inline var FALSE = 6;
	public static inline var TRUE = 7;
	public static inline var UNDEF = 10;

	public static var INT_TAG(get, never):I64;
	static inline function get_INT_TAG():I64 return (0xFFFF : I64) << 48;
	public static var DBL_OFF(get, never):I64;
	static inline function get_DBL_OFF():I64 return (1 : I64) << 49;
	// (the canonical NaN's word)
	public static var NAN_WORD(get, never):I64;
	static inline function get_NAN_WORD():I64 return (0x7FFA : I64) << 48;

	public static inline function isInt(w:W):Bool return !Mem.ult(w.bits(), INT_TAG);
	public static inline function isNum(w:W):Bool return !Mem.ult(w.bits(), DBL_OFF);
	public static inline function isRef(w:W):Bool return Mem.ult(w.bits(), (1 : I64) << 48) && w.bits() > (UNDEF : I64);
	public static inline function is(w:W, k:Int):Bool return w.bits() == (k : I64);
	public static inline function ofInt(i:Int):W return W.of(INT_TAG | ((i : I64) & 0xFFFFFFFF));
	public static inline function special(k:Int):W return W.of(k);

	public static inline function ofNum(f:Float):W {
		var i = Std.int(f);
		if (i == f && (i != 0 || 1 / f > 0)) return ofInt(i);
		if (f != f) return W.of(NAN_WORD);
		return W.of(Mem.f64Bits(f) + DBL_OFF);
	}

	public static inline function toNum(w:W):Float return isInt(w) ? (w.bits().toInt() : Float) : Mem.bitsF64(w.bits() - DBL_OFF);
	public static inline function ofBool(b:Bool):W return W.of(b ? TRUE : FALSE);
	// (a reference's type index: hxmc.rt.Types)
	public static inline function typeOf(w:W):Int return Mem.getU16(w.ptr(), -8);
	public static inline function isStr(w:W):Bool return isRef(w) && (typeOf(w) == 16 || typeOf(w) == 17);

	// ---- the roots area: words at the bottom of the shadow stack, reserved by
	// main, scanned and updated by every collection, at fixed addresses (compiled
	// code reads constants, global variables and the pending exception there)
	public static inline var ROOT_WORDS = 1 << 16;
	public static var roots:Ptr;
	static var rootsUsed = 1; // (word 0: the pending exception)

	public static function root(w:W):Int {
		if (rootsUsed == ROOT_WORDS) throw "jit2: out of root words";
		Mem.setI64(roots, rootsUsed * 8, w.bits());
		return rootsUsed++;
	}

	public static inline function rootAddr(i:Int):Ptr return roots.add(i * 8);

	// the address of the thread-local rt_sp, which compiled code sets to its
	// frame's top before it calls a helper (whose own frame goes there). Found by
	// looking below the thread pointer for marker values set through tlsSet.
	public static var spAddr:Ptr;
	public static var stackLimit:Ptr;

	static function threadPointer():Ptr {
		// mov rax, fs:[0]; ret
		var stub = helder.js.eval.jit.JitMem.emitBytes([0x64, 0x48, 0x8B, 0x04, 0x25, 0, 0, 0, 0, 0xC3]);
		return Ptr.ofI64(CCall.c0(stub));
	}

	// (its code reads rt_sp as fs:[offset], the offset the linker put there)
	@:keep @:hxmc.export("jit2_sp_now")
	static function spNow():Ptr return Mem.tlsGet("rt_sp");

	// the offset from the thread pointer of the thread-local read by the code at f
	// (x86-64, local-exec: mov r64, fs:[disp32] is 64 REX.W 8B modrm(00 r 100) 25 disp32)
	static function tlsOffset(f:Ptr):Int {
		for (i in 0...64) {
			if (Mem.getU8(f, i) == 0x64 && Mem.getU8(f, i + 1) & 0xF8 == 0x48 && Mem.getU8(f, i + 2) == 0x8B
				&& Mem.getU8(f, i + 3) & 0xC7 == 0x04 && Mem.getU8(f, i + 4) == 0x25)
				return Mem.getI32(f, i + 5);
		}
		throw "jit2: no thread-local read found";
	}

	public static function init(base:Ptr) {
		roots = base;
		Mem.zero(base, ROOT_WORDS * 8);
		var tp = threadPointer();
		spAddr = tp.add(tlsOffset(Lib.sym("jit2_sp_now")));
		if (Mem.getI64(spAddr, 0) != Mem.tlsGet("rt_sp").toI64()) throw "jit2: rt_sp not where its code reads it";
		// (frames beyond 64 MB of shadow stack: RangeError)
		stackLimit = Mem.tlsGet("rt_sp").add(64 << 20);
		youngStart = Mem.sym("rt_young_start");
		youngEnd = Mem.sym("rt_young_end");
		barrierSlow = Mem.sym("hxmc_barrier_slow");
	}

	public static var youngStart:Ptr;
	public static var youngEnd:Ptr;
	static var barrierSlow:Ptr;

	// a word stored into a heap object at byte offset off, with the write barrier
	public static inline function setWord(o:W, off:Int, w:W) {
		var slot = o.ptr().add(off);
		var prev = Mem.getI64(slot, 0), v = w.bits();
		Mem.setI64(slot, 0, v);
		var ys = Mem.getI64(youngStart, 0), size = Mem.getI64(youngEnd, 0) - ys;
		if (Mem.ult(v - ys, size) && !Mem.ult(o.bits() - ys, size) && !Mem.ult(prev - ys, size))
			CCall.c4(barrierSlow, o.bits(), slot.toI64(), v, prev);
	}

	// ---- exceptions: the pending one in roots word 0, a helper's result HOLE
	public static inline function pending():W return W.of(Mem.getI64(roots, 0));

	public static function throwWord(w:W):I64 {
		Mem.setI64(roots, 0, w.bits());
		return HOLE;
	}

	public static function error(kind:String, msg:String):I64 {
		var o = Obj.newPlain();
		Obj.setProp(o, "name", W.str(kind));
		Obj.setProp(o, "message", W.str(msg));
		return throwWord(o);
	}

	// ---- conversions (ECMAScript 7.1)
	public static function toStr(w:W):String {
		if (isInt(w)) return Std.string(w.bits().toInt());
		if (isNum(w)) return helder.js.Numbers.text(toNum(w));
		if (is(w, UNDEF)) return "undefined";
		if (is(w, NULL)) return "null";
		if (is(w, TRUE)) return "true";
		if (is(w, FALSE)) return "false";
		if (isStr(w)) return w.dyn();
		return Obj.toStr(w);
	}

	public static function toNumber(w:W):Float {
		if (isNum(w)) return toNum(w);
		if (is(w, UNDEF)) return Math.NaN;
		if (is(w, NULL) || is(w, FALSE)) return 0;
		if (is(w, TRUE)) return 1;
		if (isStr(w)) {
			var s = StringTools.trim(w.dyn());
			if (s == "") return 0;
			return Std.parseFloat(s);
		}
		return Math.NaN;
	}

	public static function truthy(w:W):Bool {
		if (isInt(w)) return w.bits().toInt() != 0;
		if (isNum(w)) {
			var f = toNum(w);
			return f == f && f != 0;
		}
		if (is(w, UNDEF) || is(w, NULL) || is(w, FALSE)) return false;
		if (is(w, TRUE)) return true;
		if (isStr(w)) return (w.dyn() : String).length > 0;
		return true;
	}

	public static function toInt32(f:Float):Int {
		if (f != f || f == Math.POSITIVE_INFINITY || f == Math.NEGATIVE_INFINITY) return 0;
		var t = f < 0 ? Math.fceil(f) : Math.ffloor(f);
		var m = t % 4294967296.0;
		if (m < 0) m += 4294967296.0;
		if (m >= 2147483648.0) m -= 4294967296.0;
		return Std.int(m);
	}

	// strict equality (ECMAScript 7.2.15)
	public static function strictEq(a:W, b:W):Bool {
		if (isNum(a) && isNum(b)) return toNum(a) == toNum(b);
		if (isStr(a) && isStr(b)) return (a.dyn() : String) == (b.dyn() : String);
		return a.bits() == b.bits();
	}
}

// A value held by Haxe code: typed Dynamic so that a collection updates it
// wherever it is held (a number's or a special's word it leaves alone). Its
// bits are read where used, never held across a call.
abstract W(Dynamic) {
	public static inline function of(w:I64):W return cast Mem.obj(Ptr.ofI64(w));
	public static inline function str(s:String):W return cast s;
	public static inline function obj(d:Dynamic):W return cast d;
	public inline function bits():I64 return Mem.addr(this).toI64();
	public inline function ptr():Ptr return Mem.addr(this);
	public inline function dyn():Dynamic return this;
}

// calls through C function pointers (the compiled code's and the helpers')
@:hxmc.c @:hxmc.fast extern class CCall {
	@:hxmc.indirect static function c0(fn:Ptr):I64;
	@:hxmc.indirect static function c2(fn:Ptr, a:Ptr, b:Int):I64;
	@:hxmc.indirect static function c4(fn:Ptr, a:I64, b:I64, c:I64, d:I64):Void;
}
