import Rt.*;
import Rt.CCall;
import Rt.W;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// The helpers compiled code calls (exported, C ABI) and the built-ins, which
// are functions of the compiled code's own convention: (fp, argc) -> word, the
// callee at fp[0], this at fp[1], the arguments from fp[2].
@:hxmc.unsafe(gc)
class Lib {
	static inline function arg(fp:Ptr, n:Int, i:Int):W return W.of(i < n ? Mem.getI64(fp, (2 + i) * 8) : (UNDEF : I64));

	// the helpers' and built-ins' addresses, by name (Mem.sym takes literals)
	public static var syms:Map<String, Ptr> = new Map();

	public static function symbols() {
		syms.set("jit2_binary", Mem.sym("jit2_binary"));
		syms.set("jit2_console_log", Mem.sym("jit2_console_log"));
		syms.set("jit2_fmod", Mem.sym("jit2_fmod"));
		syms.set("jit2_get_field", Mem.sym("jit2_get_field"));
		syms.set("jit2_lazy", Mem.sym("jit2_lazy"));
		syms.set("jit2_sp_now", Mem.sym("jit2_sp_now"));
		syms.set("jit2_math_abs", Mem.sym("jit2_math_abs"));
		syms.set("jit2_math_atan2", Mem.sym("jit2_math_atan2"));
		syms.set("jit2_math_ceil", Mem.sym("jit2_math_ceil"));
		syms.set("jit2_math_cos", Mem.sym("jit2_math_cos"));
		syms.set("jit2_math_exp", Mem.sym("jit2_math_exp"));
		syms.set("jit2_math_floor", Mem.sym("jit2_math_floor"));
		syms.set("jit2_math_log", Mem.sym("jit2_math_log"));
		syms.set("jit2_math_max", Mem.sym("jit2_math_max"));
		syms.set("jit2_math_min", Mem.sym("jit2_math_min"));
		syms.set("jit2_math_pow", Mem.sym("jit2_math_pow"));
		syms.set("jit2_math_random", Mem.sym("jit2_math_random"));
		syms.set("jit2_math_round", Mem.sym("jit2_math_round"));
		syms.set("jit2_math_sin", Mem.sym("jit2_math_sin"));
		syms.set("jit2_math_sqrt", Mem.sym("jit2_math_sqrt"));
		syms.set("jit2_math_trunc", Mem.sym("jit2_math_trunc"));
		syms.set("jit2_new_fn", Mem.sym("jit2_new_fn"));
		syms.set("jit2_not_callable", Mem.sym("jit2_not_callable"));
		syms.set("jit2_not_defined", Mem.sym("jit2_not_defined"));
		syms.set("jit2_stack_overflow", Mem.sym("jit2_stack_overflow"));
		syms.set("jit2_strict_eq", Mem.sym("jit2_strict_eq"));
		syms.set("jit2_to_int32", Mem.sym("jit2_to_int32"));
		syms.set("jit2_to_number", Mem.sym("jit2_to_number"));
		syms.set("jit2_truthy", Mem.sym("jit2_truthy"));
		syms.set("jit2_uninit", Mem.sym("jit2_uninit"));
	}

	public static inline function sym(name:String):Ptr {
		var p = syms.get(name);
		if (p == null) throw "no helper " + name;
		return p;
	}

	public static function init() {
		var console = Obj.newPlain();
		Obj.setProp(console, "log", native("jit2_console_log"));
		Mem.setI64(rootAddr(Jit.global("console")), 0, console.bits());
		var math = Obj.newPlain();
		for (f in ["sqrt", "floor", "abs", "sin", "cos", "ceil", "round", "random", "min", "max", "pow", "log", "exp", "atan2", "trunc"])
			Obj.setProp(math, f, native("jit2_math_" + f));
		Obj.setProp(math, "PI", ofNum(Math.PI));
		Mem.setI64(rootAddr(Jit.global("Math")), 0, math.bits());
		Mem.setI64(rootAddr(Jit.global("undefined")), 0, UNDEF);
		Mem.setI64(rootAddr(Jit.global("NaN")), 0, NAN_WORD);
		Mem.setI64(rootAddr(Jit.global("Infinity")), 0, ofNum(Math.POSITIVE_INFINITY).bits());
	}

	static function native(name:String):W return Obj.newFn(sym(name), -1, special(NULL));

	// ---- helpers
	@:keep @:hxmc.export("jit2_stack_overflow")
	static function stackOverflow():I64 return error("RangeError", "Maximum call stack size exceeded");

	@:keep @:hxmc.export("jit2_not_callable")
	static function notCallable(f:I64):I64 return error("TypeError", toStr(W.of(f)) + " is not a function");

	@:keep @:hxmc.export("jit2_not_defined")
	static function notDefined(name:I64):I64 return error("ReferenceError", toStr(W.of(name)) + " is not defined");

	@:keep @:hxmc.export("jit2_uninit")
	static function uninit():I64 return error("ReferenceError", "Cannot access a variable before initialization");

	@:keep @:hxmc.export("jit2_strict_eq")
	static function strictEqW(a:I64, b:I64):Int return a == b && a != NAN_WORD || strictEq(W.of(a), W.of(b)) ? 1 : 0;

	@:keep @:hxmc.export("jit2_truthy")
	static function truthyW(w:I64):Int return truthy(W.of(w)) ? 1 : 0;

	@:keep @:hxmc.export("jit2_to_number")
	static function toNumberW(w:I64):Float return toNumber(W.of(w));

	@:keep @:hxmc.export("jit2_to_int32")
	static function toInt32W(f:Float):Int return toInt32(f);

	@:keep @:hxmc.export("jit2_fmod")
	static function fmod(a:Float, b:Float):Float return a % b;

	@:keep @:hxmc.export("jit2_new_fn")
	static function newFn(fn:Int):I64 return Obj.newFn(sym("jit2_lazy"), fn, special(NULL)).bits();

	@:keep @:hxmc.export("jit2_get_field")
	static function getField(o:I64, key:I64):I64 {
		var ow = W.of(o), k:String = W.of(key).dyn();
		if (is(ow, UNDEF) || is(ow, NULL)) return error("TypeError", "Cannot read properties of " + toStr(ow) + " (reading '" + k + "')");
		return Obj.getProp(ow, k).bits();
	}

	// the operators on values that are not both numbers (ECMAScript 13.15.3, 7.2.13-15)
	@:keep @:hxmc.export("jit2_binary")
	static function binaryW(op:Int, a:I64, b:I64):I64 return binary(op, W.of(a), W.of(b)).bits();

	static function binary(op:Int, a:W, b:W):W {
		if (op == 0 && (isStr(a) || isStr(b) || Obj.isObj(a) || Obj.isObj(b))) return W.str(toStr(a) + toStr(b));
		if (op >= 11 && op <= 14 && isStr(a) && isStr(b)) {
			var x:String = a.dyn(), y:String = b.dyn();
			return ofBool(switch op {
				case 11: x < y;
				case 12: x <= y;
				case 13: x > y;
				case _: x >= y;
			});
		}
		if (op == 17 || op == 18) {
			var eq = looseEq(a, b);
			return ofBool(op == 17 ? eq : !eq);
		}
		var x = toNumber(a), y = toNumber(b);
		return switch op {
			case 0: ofNum(x + y);
			case 1: ofNum(x - y);
			case 2: ofNum(x * y);
			case 3: ofNum(x / y);
			case 4: ofNum(x % y);
			case 5: ofInt(toInt32(x) & toInt32(y));
			case 6: ofInt(toInt32(x) | toInt32(y));
			case 7: ofInt(toInt32(x) ^ toInt32(y));
			case 8: ofInt(toInt32(x) << (toInt32(y) & 31));
			case 9: ofInt(toInt32(x) >> (toInt32(y) & 31));
			case 10:
				var r = toInt32(x) >>> (toInt32(y) & 31);
				ofNum(r < 0 ? r + 4294967296.0 : r);
			case 11: ofBool(x < y);
			case 12: ofBool(x <= y);
			case 13: ofBool(x > y);
			case _: ofBool(x >= y);
		}
	}

	static function looseEq(a:W, b:W):Bool {
		if (a.bits() == b.bits() && a.bits() != NAN_WORD) return true;
		var na = is(a, UNDEF) || is(a, NULL), nb = is(b, UNDEF) || is(b, NULL);
		if (na || nb) return na && nb;
		if (Obj.isObj(a) && Obj.isObj(b)) return false;
		if (isStr(a) && isStr(b)) return (a.dyn() : String) == (b.dyn() : String);
		return toNumber(a) == toNumber(b);
	}

	// ---- built-ins
	@:keep @:hxmc.export("jit2_console_log")
	static function consoleLog(fp:Ptr, n:Int):I64 {
		var parts = [for (i in 0...n) show(arg(fp, n, i), true)];
		Sys.println(parts.join(" "));
		return (UNDEF : I64);
	}

	public static function show(w:W, top:Bool):String {
		if (isStr(w)) return top ? w.dyn() : "'" + w.dyn() + "'";
		if (Obj.isObj(w) && Obj.clsOf(w) == Obj.OBJECT) {
			var s = Obj.shapeOf(w);
			if (s.keys.length == 0) return "{}";
			return "{ " + [for (i in 0...s.keys.length) s.keys[i] + ": " + show(Obj.getOwn(w, s, i), false)].join(", ") + " }";
		}
		if (Obj.isFn(w)) return "[Function]";
		if (isNum(w) && toNum(w) == 0 && 1 / toNum(w) < 0) return "-0";
		return toStr(w);
	}

	static inline function ofNumB(f:Float):I64 return ofNum(f).bits();

	static inline function n0(fp:Ptr, n:Int):Float return toNumber(arg(fp, n, 0));

	@:keep @:hxmc.export("jit2_math_sqrt") static function mSqrt(fp:Ptr, n:Int):I64 return ofNumB(Math.sqrt(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_floor") static function mFloor(fp:Ptr, n:Int):I64 return ofNumB(Math.ffloor(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_ceil") static function mCeil(fp:Ptr, n:Int):I64 return ofNumB(Math.fceil(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_trunc") static function mTrunc(fp:Ptr, n:Int):I64 {
		var x = n0(fp, n);
		return ofNumB(x < 0 ? Math.fceil(x) : Math.ffloor(x));
	}
	@:keep @:hxmc.export("jit2_math_round") static function mRound(fp:Ptr, n:Int):I64 return ofNumB(Math.ffloor(n0(fp, n) + 0.5));
	@:keep @:hxmc.export("jit2_math_abs") static function mAbs(fp:Ptr, n:Int):I64 return ofNumB(Math.abs(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_sin") static function mSin(fp:Ptr, n:Int):I64 return ofNumB(Math.sin(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_cos") static function mCos(fp:Ptr, n:Int):I64 return ofNumB(Math.cos(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_log") static function mLog(fp:Ptr, n:Int):I64 return ofNumB(Math.log(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_exp") static function mExp(fp:Ptr, n:Int):I64 return ofNumB(Math.exp(n0(fp, n)));
	@:keep @:hxmc.export("jit2_math_random") static function mRandom(fp:Ptr, n:Int):I64 return ofNumB(Math.random());
	@:keep @:hxmc.export("jit2_math_pow") static function mPow(fp:Ptr, n:Int):I64 return ofNumB(Math.pow(n0(fp, n), toNumber(arg(fp, n, 1))));
	@:keep @:hxmc.export("jit2_math_atan2") static function mAtan2(fp:Ptr, n:Int):I64 return ofNumB(Math.atan2(n0(fp, n), toNumber(arg(fp, n, 1))));
	@:keep @:hxmc.export("jit2_math_min") static function mMin(fp:Ptr, n:Int):I64 {
		var r = Math.POSITIVE_INFINITY;
		for (i in 0...n) r = Math.min(r, toNumber(arg(fp, n, i)));
		return ofNumB(r);
	}
	@:keep @:hxmc.export("jit2_math_max") static function mMax(fp:Ptr, n:Int):I64 {
		var r = Math.NEGATIVE_INFINITY;
		for (i in 0...n) r = Math.max(r, toNumber(arg(fp, n, i)));
		return ofNumB(r);
	}
}
