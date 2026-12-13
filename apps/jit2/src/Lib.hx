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
		syms.set("hxmc_barrier_slow", Mem.sym("hxmc_barrier_slow"));
		syms.set("jit2_array", Mem.sym("jit2_array"));
		syms.set("jit2_array_join", Mem.sym("jit2_array_join"));
		syms.set("jit2_array_of", Mem.sym("jit2_array_of"));
		syms.set("jit2_array_pop", Mem.sym("jit2_array_pop"));
		syms.set("jit2_array_push", Mem.sym("jit2_array_push"));
		syms.set("jit2_binary", Mem.sym("jit2_binary"));
		syms.set("jit2_cell", Mem.sym("jit2_cell"));
		syms.set("jit2_console_log", Mem.sym("jit2_console_log"));
		syms.set("jit2_console_error", Mem.sym("jit2_console_error"));
		syms.set("jit2_fmod", Mem.sym("jit2_fmod"));
		syms.set("jit2_get_elem", Mem.sym("jit2_get_elem"));
		syms.set("jit2_get_field", Mem.sym("jit2_get_field"));
		syms.set("jit2_get_ic", Mem.sym("jit2_get_ic"));
		syms.set("jit2_is_object", Mem.sym("jit2_is_object"));
		syms.set("jit2_lazy", Mem.sym("jit2_lazy"));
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
		syms.set("jit2_new_array", Mem.sym("jit2_new_array"));
		syms.set("jit2_new_fn", Mem.sym("jit2_new_fn"));
		syms.set("jit2_new_object", Mem.sym("jit2_new_object"));
		syms.set("jit2_new_this", Mem.sym("jit2_new_this"));
		syms.set("jit2_new_this_ic", Mem.sym("jit2_new_this_ic"));
		syms.set("jit2_not_callable", Mem.sym("jit2_not_callable"));
		syms.set("jit2_not_defined", Mem.sym("jit2_not_defined"));
		syms.set("jit2_object", Mem.sym("jit2_object"));
		syms.set("jit2_perf_now", Mem.sym("jit2_perf_now"));
		syms.set("jit2_pow", Mem.sym("jit2_pow"));
		syms.set("jit2_get_super", Mem.sym("jit2_get_super"));
		syms.set("jit2_define_method", Mem.sym("jit2_define_method"));
		syms.set("jit2_define_class", Mem.sym("jit2_define_class"));
		syms.set("jit2_init_ctor", Mem.sym("jit2_init_ctor"));
		syms.set("jit2_args", Mem.sym("jit2_args"));
		syms.set("jit2_exit", Mem.sym("jit2_exit"));
		syms.set("jit2_get_first", Mem.sym("jit2_get_first"));
		syms.set("jit2_put_first", Mem.sym("jit2_put_first"));
		syms.set("jit2_redirect", Mem.sym("jit2_redirect"));
		syms.set("jit2_ic_probe", Mem.sym("jit2_ic_probe"));
		syms.set("jit2_not_ctor", Mem.sym("jit2_not_ctor"));
		syms.set("jit2_rest", Mem.sym("jit2_rest"));
		syms.set("jit2_error", Mem.sym("jit2_error"));
		syms.set("jit2_to_string", Mem.sym("jit2_to_string"));
		syms.set("jit2_in", Mem.sym("jit2_in"));
		syms.set("jit2_instanceof", Mem.sym("jit2_instanceof"));
		syms.set("jit2_put_elem", Mem.sym("jit2_put_elem"));
		syms.set("jit2_put_ic", Mem.sym("jit2_put_ic"));
		syms.set("jit2_sp_now", Mem.sym("jit2_sp_now"));
		syms.set("jit2_young_ptr_now", Mem.sym("jit2_young_ptr_now"));
		syms.set("jit2_young_limit_now", Mem.sym("jit2_young_limit_now"));
		syms.set("jit2_stack_overflow", Mem.sym("jit2_stack_overflow"));
		syms.set("jit2_strict_eq", Mem.sym("jit2_strict_eq"));
		syms.set("jit2_string", Mem.sym("jit2_string"));
		syms.set("jit2_string_charAt", Mem.sym("jit2_string_charAt"));
		syms.set("jit2_string_charCodeAt", Mem.sym("jit2_string_charCodeAt"));
		syms.set("jit2_string_fromCharCode", Mem.sym("jit2_string_fromCharCode"));
		syms.set("jit2_string_indexOf", Mem.sym("jit2_string_indexOf"));
		syms.set("jit2_string_slice", Mem.sym("jit2_string_slice"));
		syms.set("jit2_string_substring", Mem.sym("jit2_string_substring"));
		syms.set("jit2_throw", Mem.sym("jit2_throw"));
		syms.set("jit2_to_int32", Mem.sym("jit2_to_int32"));
		syms.set("jit2_to_number", Mem.sym("jit2_to_number"));
		syms.set("jit2_to_number_w", Mem.sym("jit2_to_number_w"));
		syms.set("jit2_truthy", Mem.sym("jit2_truthy"));
		syms.set("jit2_typeof", Mem.sym("jit2_typeof"));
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
		Obj.setProp(console, "error", native("jit2_console_error"));
		Mem.setI64(rootAddr(Jit.global("console")), 0, console.bits());
		var math = Obj.newPlain();
		for (f in ["sqrt", "floor", "abs", "sin", "cos", "ceil", "round", "random", "min", "max", "pow", "log", "exp", "atan2", "trunc"])
			Obj.setProp(math, f, native("jit2_math_" + f));
		Obj.setProp(math, "PI", ofNum(Math.PI));
		Mem.setI64(rootAddr(Jit.global("Math")), 0, math.bits());
		var perf = Obj.newPlain();
		Obj.setProp(perf, "now", native("jit2_perf_now"));
		Mem.setI64(rootAddr(Jit.global("performance")), 0, perf.bits());
		var array = native("jit2_array");
		Obj.setProp(array, "prototype", Obj.arrayProto);
		Obj.setProp(Obj.arrayProto, "constructor", array);
		for (f in ["push", "pop", "join"]) Obj.setProp(Obj.arrayProto, f, native("jit2_array_" + f));
		Mem.setI64(rootAddr(Jit.global("Array")), 0, array.bits());
		stringProto = Obj.newPlain();
		Obj.makeProto(stringProto);
		for (f in ["charCodeAt", "charAt", "indexOf", "slice", "substring"])
			Obj.setProp(stringProto, f, native("jit2_string_" + f));
		charCodeAtRoot = root(Obj.getProp(stringProto, "charCodeAt"));
		charCodeAtFn = Mem.getI64(Obj.getProp(stringProto, "charCodeAt").ptr(), Obj.W_FN * 8);
		var string = native("jit2_string");
		Obj.setProp(string, "prototype", stringProto);
		Obj.setProp(string, "fromCharCode", native("jit2_string_fromCharCode"));
		Mem.setI64(rootAddr(Jit.global("String")), 0, string.bits());
		var object = native("jit2_object");
		Obj.setProp(object, "prototype", Obj.objectProto);
		Mem.setI64(rootAddr(Jit.global("Object")), 0, object.bits());
		// (the error constructors: 20.5; each prototype with its name and an empty message)
		var errorProto = W.of(HOLE);
		for (name in ["Error", "TypeError", "RangeError", "ReferenceError", "SyntaxError"]) {
			var p = Obj.newPlain();
			if (name != "Error") Obj.makeProto(errorProto);
			if (name != "Error") {
				var sw = Obj.rootFor(errorProto).word();
				Mem.setI64(p.ptr(), 0, sw);
			}
			Obj.setProp(p, "name", W.str(name));
			Obj.setProp(p, "message", W.str(""));
			var f = native("jit2_error");
			Obj.setProp(f, "prototype", p);
			Obj.setProp(p, "constructor", f);
			errorProtos.set(name, p);
			if (name == "Error") errorProto = p;
			Mem.setI64(rootAddr(Jit.global(name)), 0, f.bits());
		}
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

	// (ToNumber as a double's word, HOLE where it threw)
	@:keep @:hxmc.export("jit2_to_number_w")
	static function toNumberWord(w:I64):I64 {
		var f = toNumber(W.of(w));
		return passOn(Mem.f64Bits(f) + DBL_OFF);
	}

	// OrdinaryToPrimitive (7.1.1.1; there are no symbols, so no @@toPrimitive):
	// valueOf then toString (toString first for the hint string). A built-in
	// toString jit2 has no property for is Obj.toStr's. HOLE where it threw
	public static function toPrimitive(w:W, hint:String):W {
		if (!Obj.isObj(w)) return w;
		var builtin = true;
		var names = hint == "string" ? ["toString", "valueOf"] : ["valueOf", "toString"];
		for (name in names) {
			var f = Obj.getProp(w, name);
			if (!Obj.isFn(f)) {
				if (!is(f, UNDEF)) builtin = false;
				continue;
			}
			builtin = false;
			var r = W.of(callFn(f, w, []));
			if (is(r, HOLE) || !Obj.isObj(r)) return r;
		}
		if (builtin) return W.str(Obj.toStr(w));
		return W.of(error("TypeError", "Cannot convert object to primitive value"));
	}

	@:keep @:hxmc.export("jit2_to_int32")
	static function toInt32W(f:Float):Int return toInt32(f);

	@:keep @:hxmc.export("jit2_fmod")
	static function fmod(a:Float, b:Float):Float return a % b;

	@:keep @:hxmc.export("jit2_new_fn")
	static function newFn(fn:Int, env:I64):I64 return Obj.newFn(sym("jit2_lazy"), fn, W.of(env)).bits();

	// an array of words: n words from p (frame slots). (Stores into a fresh array
	// take the barrier too: one larger than the nursery is allocated old.)
	@:keep @:hxmc.export("jit2_array_of")
	static function arrayOf(p:I64, n:Int):I64 {
		var a = Obj.words(n);
		var src = Ptr.ofI64(p);
		for (i in 0...n) setWord(a, i * 8, W.of(Mem.getI64(src, i * 8)));
		return a.bits();
	}

	// a call's arguments as an array (at entry, before its locals' homes)
	@:keep @:hxmc.export("jit2_args")
	static function args(fp:I64, argc:Int):I64 {
		var el = Obj.words(argc);
		for (i in 0...argc) setWord(el, i * 8, W.of(Mem.getI64(Ptr.ofI64(fp), (2 + i) * 8)));
		return Obj.newArray(el, argc).bits();
	}

	// a rest parameter: the arguments from the index from
	@:keep @:hxmc.export("jit2_rest")
	static function rest(argv:I64, from:Int):I64 {
		var av = W.of(argv);
		var n = Obj.arrayLength(av);
		var m = n > from ? n - from : 0;
		var el = Obj.words(m);
		for (i in 0...m) setWord(el, i * 8, Obj.elem(av, from + i));
		return Obj.newArray(el, m).bits();
	}

	@:keep @:hxmc.export("jit2_cell")
	static function cell(v:I64):I64 {
		var w = W.of(v);
		var c = Obj.words(1);
		setWord(c, 0, w);
		return c.bits();
	}

	@:keep @:hxmc.export("jit2_new_object")
	static function newObject():I64 return Obj.newPlain().bits();

	@:keep @:hxmc.export("jit2_new_array")
	static function newArray(elems:I64):I64 {
		var e = W.of(elems);
		return Obj.newArray(e, Obj.length(e)).bits();
	}

	@:keep @:hxmc.export("jit2_is_object")
	static function isObject(w:I64):Int return Obj.isObj(W.of(w)) ? 1 : 0;

	// the this a constructor call passes (10.1.13 OrdinaryCreateFromConstructor):
	// an object of newTarget's prototype; for a derived class's constructor,
	// whose this is unbound until super(), newTarget itself (it reads it there
	// as new.target)
	@:keep @:hxmc.export("jit2_new_this")
	static function newThis(f:I64, nt:I64):I64 return newThisW(W.of(f), W.of(nt));

	static function newThisW(fw:W, ntw:W):I64 {
		if (!Obj.isFn(fw)) return error("TypeError", toStr(fw) + " is not a constructor");
		var fi = Mem.getI32(fw.ptr(), Obj.W_FN * 8);
		// (a derived constructor's this: none until super() returns)
		if (fi >= 0 && Jit.Fn.all[fi].code.isDerivedClassConstructor) return UNDEF;
		if (!Obj.isObj(ntw)) return error("TypeError", toStr(ntw) + " is not a constructor");
		var s = Obj.shapeOf(ntw);
		if (s.ctorIdx < 0) {
			Obj.ensurePrototype(ntw);
			s = Obj.shapeOf(ntw);
			var i = s.index.get("prototype");
			if (i == null) return Obj.alloc(Obj.rootFor(Obj.objectProto)).bits();
			s.ctorIdx = i;
		}
		var p = Obj.getOwn(ntw, s, s.ctorIdx);
		if (!Obj.isObj(p)) p = Obj.objectProto;
		var ps = Obj.shapeOf(p);
		return Obj.alloc(ps.isProto && ps.instRoot != null ? ps.instRoot : Obj.rootFor(p)).bits();
	}

	// [[Construct]]'s this by a call site's cache (idx: the instance shape its
	// inline test found, else -1): words [the function's shape word, its
	// prototype, its W_FN, INT_TAG | the instance shape id, INT_TAG | the
	// prototype slot's offset], filled here for a plain function's new F
	@:keep @:hxmc.export("jit2_new_this_ic")
	static function newThisIc(f:I64, nt:I64, at:Int, idx:Int):I64 {
		if (idx >= 0) return Obj.alloc(Obj.Shape.all[idx]).bits();
		var r = newThisW(W.of(f), W.of(nt));
		if (r == HOLE || r == UNDEF || f != nt) return r;
		var fw = W.of(f), s = Obj.shapeOf(fw);
		var fi = Mem.getI32(fw.ptr(), Obj.W_FN * 8);
		if (fi < 0 || s.ctorIdx < 0 || s.ctorIdx >= s.cap) return r;
		var p = Obj.getOwn(fw, s, s.ctorIdx);
		if (!Obj.isObj(p)) return r;
		var a = rootAddr(at);
		Mem.setI64(a, 0, Mem.getI64(fw.ptr(), 0));
		Mem.setI64(a, 8, p.bits());
		Mem.setI64(a, 16, Mem.getI64(fw.ptr(), Obj.W_FN * 8));
		Mem.setI64(a, 24, INT_TAG | (Obj.shapeOf(W.of(r)).id : I64));
		Mem.setI64(a, 32, INT_TAG | ((s.base + s.ctorIdx) * 8 : I64));
		return r;
	}

	// ---- calls into compiled code from the runtime: a frame at the shadow
	// stack's top (the callee publishes its own top before anything collects)

	public static function callFn(f:W, self:W, args:Array<W>, ?nt:W):I64 {
		if (!Obj.isFn(f)) return error("TypeError", toStr(f) + " is not a function");
		var fp = Mem.tlsGet("rt_sp");
		Mem.setI64(fp, 0, f.bits());
		Mem.setI64(fp, 8, self.bits());
		for (i in 0...args.length) Mem.setI64(fp, (2 + i) * 8, args[i].bits());
		// (new.target after the arguments: undefined but for [[Construct]])
		Mem.setI64(fp, (2 + args.length) * 8, nt == null ? UNDEF : nt.bits());
		// (the frame below the top, where collections find and update it)
		Mem.tlsSet("rt_sp", fp.add((3 + args.length) * 8));
		var r = CCall.c2(Ptr.ofI64(Mem.getI64(f.ptr(), Obj.W_ENTRY * 8)), fp, args.length);
		Mem.tlsSet("rt_sp", fp);
		return r;
	}

	// [[Construct]] of f with newTarget nt (7.3.15): HOLE where it threw
	public static function construct(f:W, args:Array<W>, nt:W):I64 {
		var t = W.of(newThisW(f, nt));
		if (is(t, HOLE)) return HOLE;
		var r = W.of(callFn(f, t, args, nt));
		if (is(r, HOLE)) return HOLE;
		return (Obj.isObj(r) ? r : t).bits();
	}

	// a derived class's implicit constructor (init_ctor): its parent constructed
	// with the call's arguments and new.target
	@:keep @:hxmc.export("jit2_init_ctor")
	static function initCtor(fp:I64, argv:I64, newTarget:I64):I64 {
		var p = Ptr.ofI64(fp);
		var callee = W.of(Mem.getI64(p, 0));
		var av = W.of(argv);
		var parent = Obj.shapeOf(callee).proto;
		if (!Obj.isFn(parent)) return error("TypeError", "Super constructor " + toStr(parent) + " of anonymous class is not a constructor");
		var nt = W.of(newTarget);
		var args = [for (i in 0...Obj.arrayLength(av)) Obj.elem(av, i)];
		return construct(parent, args, nt);
	}

	// a class's constructor and prototype (15.7.14 ClassDefinitionEvaluation's
	// start): the prototype's prototype the parent's prototype, the
	// constructor's the parent (heritage); returns the constructor
	@:keep @:hxmc.export("jit2_define_class")
	static function defineClass(parent:I64, fn:Int, heritage:Int, env:I64):I64 {
		var pw = W.of(parent), ew = W.of(env);
		var protoParent = Obj.objectProto, ctorParent = Obj.functionProto;
		if (heritage != 0) {
			if (is(pw, NULL)) protoParent = special(NULL);
			else {
				if (!Obj.isFn(pw)) return error("TypeError", "Class extends value " + toStr(pw) + " is not a constructor or null");
				var pp = Obj.getProp(pw, "prototype");
				if (!Obj.isObj(pp) && !is(pp, NULL)) return error("TypeError", "Class extends value does not have valid prototype property " + toStr(pp));
				protoParent = pp;
				ctorParent = pw;
			}
		}
		var lazy = sym("jit2_lazy").toI64();
		var root = ctorParent.bits() == Obj.functionProto.bits() ? Obj.fnRoot : Obj.fnRootFor(ctorParent);
		var ctor = Obj.alloc(root);
		Mem.setI64(ctor.ptr(), Obj.W_ENTRY * 8, lazy);
		Mem.setI64(ctor.ptr(), Obj.W_FN * 8, ofInt(fn).bits());
		setWord(ctor, Obj.W_ENV * 8, ew);
		var proto = Obj.newWithProto(protoParent);
		Obj.setProp(proto, "constructor", ctor);
		Obj.setProp(ctor, "prototype", proto);
		setWord(ctor, Obj.W_HOME * 8, proto);
		return ctor.bits();
	}

	// a method obj[key] = f (define_method: flags 0, no getters or setters
	// yet), f's home obj
	@:keep @:hxmc.export("jit2_define_method")
	static function defineMethod(o:I64, key:I64, f:I64, flags:Int):I64 {
		var ow = W.of(o), fw = W.of(f);
		var k:String = W.of(key).dyn();
		if (flags & 3 != 0) return error("SyntaxError", "jit2: unsupported: getters and setters");
		if (Obj.isFn(fw)) setWord(fw, Obj.W_HOME * 8, ow);
		Obj.setProp(ow, k, fw);
		return TRUE;
	}

	@:keep @:hxmc.export("jit2_not_ctor")
	static function notCtor(f:I64):I64 return error("TypeError", "Class constructor cannot be invoked without 'new'");

	@:keep @:hxmc.export("jit2_get_super")
	static function getSuper(o:I64):I64 {
		var ow = W.of(o);
		return Obj.isObj(ow) ? Obj.shapeOf(ow).proto.bits() : NULL;
	}

	@:keep @:hxmc.export("jit2_typeof")
	static function typeofW(w:I64):I64 {
		var v = W.of(w);
		return W.str(isNum(v) ? "number" : is(v, UNDEF) ? "undefined" : is(v, TRUE) || is(v, FALSE) ? "boolean" : isStr(v) ? "string" : Obj.isFn(v) ? "function" : "object").bits();
	}

	@:keep @:hxmc.export("jit2_throw")
	static function throwW(w:I64):I64 return throwWord(W.of(w));

	// ---- property access: the runtime's, filling the inline cache (roots words
	// ic..ic+3) where the property is in an object's own words

	static function readError(o:W, k:String):I64
		return error("TypeError", "Cannot read properties of " + toStr(o) + " (reading '" + k + "')");

	// a primitive's property (strings: length, indices, String.prototype)
	static function primitiveGet(o:W, k:String):W {
		if (isStr(o)) {
			var s:String = o.dyn();
			if (k == "length") return ofInt(s.length);
			var i = Std.parseInt(k);
			if (i != null && Std.string(i) == k) return i >= 0 && i < s.length ? W.str(s.charAt(i)) : special(UNDEF);
			return Obj.getProp(stringProto, k);
		}
		return special(UNDEF);
	}

	public static var stringProto:W;
	// (the built-in String.prototype.charCodeAt: calls of it compiled inline)
	public static var charCodeAtRoot = -1;
	public static var charCodeAtFn:I64 = 0; // (its W_FN word)

	@:keep @:hxmc.export("jit2_get_ic")
	static function getIc(o:I64, key:I64, ic:Int, kid:Int):I64 {
		var ow = W.of(o), k:String = W.of(key).dyn();
		if (!Obj.isObj(ow)) {
			if (is(ow, UNDEF) || is(ow, NULL)) return readError(ow, k);
			var i = Std.parseInt(k);
			if (isStr(ow) && k != "length" && (i == null || Std.string(i) != k)) {
				// (String.prototype's, cached as a prototype hit for every string)
				var h = stringProto;
				while (Obj.isObj(h)) {
					var s = Obj.shapeOf(h);
					var j = s.index.get(k);
					if (j != null) {
						if (j < s.cap) fillEntry(ic, kid, Obj.strShape.word(), (s.base + j) * 8, h.bits());
						return Obj.getOwn(h, s, j).bits();
					}
					h = s.proto;
				}
			}
			return primitiveGet(ow, k).bits();
		}
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) return ofInt(Obj.arrayLength(ow)).bits();
		if (k == "prototype") Obj.ensurePrototype(ow);
		var s0 = Obj.shapeOf(ow), h = ow;
		while (true) {
			var s = Obj.shapeOf(h);
			var i = s.index.get(k);
			if (i != null) {
				if (i < s.cap) fillEntry(ic, kid, s0.word(), (s.base + i) * 8, h.bits() == ow.bits() ? (0 : I64) : h.bits());
				return Obj.getOwn(h, s, i).bits();
			}
			h = s.proto;
			// (an array as a prototype: its length is no slot, and not cached)
			if (k == "length" && Obj.isObj(h) && Obj.clsOf(h) == Obj.ARRAY) return ofInt(Obj.arrayLength(h)).bits();
			if (!Obj.isObj(h)) {
				// (absent: a prototype hit on a word holding undefined, which a
				// property added to a prototype invalidates by the epoch, and
				// one added to the object by its shape)
				fillEntry(ic, kid, s0.word(), 0, Mem.getI64(rootAddr(Obj.absentRoot), 0));
				return UNDEF;
			}
		}
	}

	// a read cache's entry for shape word sw: the shape's own, else the first
	// free one, else (all full) the megamorphic table's where the key has one,
	// else the last. Entries keep the order shapes came in.
	static function fillEntry(ic:Int, kid:Int, sw:I64, off:Int, holder:I64) {
		var k = 0, ways = Jit.ways;
		while (k < ways) {
			var w = Mem.getI64(rootAddr(ic + 4 * k), 0);
			if (w == sw || w == 0) break;
			k++;
		}
		var at = k < ways ? rootAddr(ic + 4 * k) : kid == 0 ? rootAddr(ic + 4 * (ways - 1)) : rootAddr(Obj.megaRoot + 4 * Obj.megaIndex(sw.toInt(), kid));
		Mem.setI64(at, 0, sw);
		Mem.setI32(at, 8, off);
		Mem.setI32(at, 12, Obj.KEY_TAG | kid);
		Mem.setI64(at, 16, holder);
		Mem.setI64(at, 24, Mem.getI64(Obj.epochAddr, 0));
	}

	// a read cache's entry for shape word sw past its first, else the
	// megamorphic cache's for sw and the key, else 0 (no allocation, no throw)
	@:keep @:hxmc.export("jit2_ic_probe")
	static function icProbe(ic:Int, sw:I64, kid:Int, from:Int):I64 {
		for (k in from...Jit.ways) {
			var at = rootAddr(ic + 4 * k);
			if (Mem.getI64(at, 0) == sw) return at.toI64();
		}
		if (kid == 0) return 0;
		var at = rootAddr(Obj.megaRoot + 4 * Obj.megaIndex(sw.toInt(), kid));
		if (Mem.getI64(at, 0) == sw && Mem.getI32(at, 12) == (Obj.KEY_TAG | kid)) return at.toI64();
		return 0;
	}

	@:keep @:hxmc.export("jit2_put_ic")
	static function putIc(o:I64, key:I64, v:I64, ic:Int, define:Int):I64 {
		var ow = W.of(o), k:String = W.of(key).dyn(), vw = W.of(v);
		if (!Obj.isObj(ow)) {
			if (is(ow, UNDEF) || is(ow, NULL))
				return error("TypeError", "Cannot set properties of " + toStr(ow) + " (setting '" + k + "')");
			return TRUE;
		}
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) {
			Obj.setLength(ow, Std.int(toNumber(vw)));
			return passOn(TRUE);
		}
		// (an array's element by a name: an array literal's after a hole)
		if (Obj.clsOf(ow) == Obj.ARRAY) {
			var e = index(W.str(k));
			if (e >= 0) {
				Obj.setElem(ow, e, vw);
				return TRUE;
			}
		}
		var s = Obj.shapeOf(ow);
		var i = s.index.get(k);
		var at = rootAddr(ic);
		if (i != null) {
			// (not a prototype's: its writes go by setProp, which keeps the epoch,
			// on which compiled calls of its methods rely)
			if (i < s.cap && !s.isProto) {
				Mem.setI64(at, 0, s.word());
				Mem.setI64(at, 8, (s.base + i) * 8);
				Mem.setI64(at, 16, 0);
			}
		} else if (!s.isProto && s.keys.length < s.cap) {
			var ns = s.add(k);
			Mem.setI64(at, 0, s.word());
			Mem.setI64(at, 8, (s.base + s.keys.length) * 8);
			Mem.setI64(at, 16, ns.word());
		}
		Obj.setProp(ow, k, vw);
		return TRUE;
	}

	// an array index: i where w is an int32 at least 0 or its canonical string, else -1
	static function index(w:W):Int {
		if (isInt(w)) return w.bits().toInt() >= 0 ? w.bits().toInt() : -1;
		if (isNum(w)) {
			var f = toNum(w);
			return f >= 0 && f < 2147483647 && f == Math.ffloor(f) ? Std.int(f) : -1;
		}
		if (isStr(w)) {
			var s:String = w.dyn();
			var i = Std.parseInt(s);
			return i != null && i >= 0 && Std.string(i) == s ? i : -1;
		}
		return -1;
	}

	@:keep @:hxmc.export("jit2_get_elem")
	static function getElem(o:I64, key:I64):I64 {
		var ow = W.of(o), kw = W.of(key);
		var i = index(kw);
		if (i >= 0 && Obj.isObj(ow) && Obj.clsOf(ow) == Obj.ARRAY)
			return (i < Obj.arrayLength(ow) ? Obj.elem(ow, i) : special(UNDEF)).bits();
		if (i >= 0 && isStr(ow)) {
			var s:String = ow.dyn();
			return (i < s.length ? W.str(s.charAt(i)) : special(UNDEF)).bits();
		}
		var k = toStr(kw);
		if (!Obj.isObj(ow)) {
			if (is(ow, UNDEF) || is(ow, NULL)) return readError(ow, k);
			return primitiveGet(ow, k).bits();
		}
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) return ofInt(Obj.arrayLength(ow)).bits();
		return Obj.getProp(ow, k).bits();
	}

	@:keep @:hxmc.export("jit2_put_elem")
	static function putElem(o:I64, key:I64, v:I64):I64 {
		var ow = W.of(o), kw = W.of(key), vw = W.of(v);
		var i = index(kw);
		if (i >= 0 && Obj.isObj(ow) && Obj.clsOf(ow) == Obj.ARRAY) {
			Obj.setElem(ow, i, vw);
			return TRUE;
		}
		var k = toStr(kw);
		if (!Obj.isObj(ow)) {
			if (is(ow, UNDEF) || is(ow, NULL))
				return error("TypeError", "Cannot set properties of " + toStr(ow) + " (setting '" + k + "')");
			return TRUE;
		}
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) {
			Obj.setLength(ow, Std.int(toNumber(vw)));
			return passOn(TRUE);
		}
		Obj.setProp(ow, k, vw);
		return TRUE;
	}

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
		// (objects their primitives first, left then right: 13.15.3 for +, else
		// ToNumeric (7.1.3); relational comparison 7.2.13; == in looseEq)
		if (op != 17 && op != 18) {
			if (Obj.isObj(a)) {
				a = toPrimitive(a, op == 0 ? "default" : "number");
				if (is(a, HOLE)) return a;
			}
			if (Obj.isObj(b)) {
				b = toPrimitive(b, op == 0 ? "default" : "number");
				if (is(b, HOLE)) return b;
			}
		}
		if (op == 0 && (isStr(a) || isStr(b))) return W.of(passOn(W.str(toStr(a) + toStr(b)).bits()));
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
			if (threw) return W.of(passOn(TRUE));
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
		// (7.2.14 step 11-12: an object against a primitive, by its primitive)
		if (Obj.isObj(a) || Obj.isObj(b)) {
			var p = toPrimitive(Obj.isObj(a) ? a : b, "default");
			if (is(p, HOLE)) {
				threw = true;
				return false;
			}
			return Obj.isObj(a) ? looseEq(p, b) : looseEq(a, p);
		}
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

	// (to stderr)
	@:keep @:hxmc.export("jit2_console_error")
	static function consoleError(fp:Ptr, n:Int):I64 {
		var parts = [for (i in 0...n) show(arg(fp, n, i), true)];
		Sys.stderr().writeString(parts.join(" ") + "\n");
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

	static inline function ofNumB(f:Float):I64 return passOn(ofNum(f).bits());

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
	@:keep @:hxmc.export("jit2_math_pow") static function mPow(fp:Ptr, n:Int):I64 return ofNumB(pow(n0(fp, n), toNumber(arg(fp, n, 1))));

	// Number::exponentiate (6.1.6.1.3): C's pow but for a base of +-1 to an
	// infinite exponent (NaN, not 1) and a NaN exponent (NaN, also for base 1)
	@:keep @:hxmc.export("jit2_pow")
	static function pow(b:Float, e:Float):Float {
		if (e != e) return Math.NaN;
		if ((b == 1 || b == -1) && (e == Math.POSITIVE_INFINITY || e == Math.NEGATIVE_INFINITY)) return Math.NaN;
		return Math.pow(b, e);
	}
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

	// ---- built-ins: (fp, argc) -> word; this at fp[1]
	static inline function thisW(fp:Ptr):W return W.of(Mem.getI64(fp, 8));

	@:keep @:hxmc.export("jit2_perf_now")
	static function perfNow(fp:Ptr, n:Int):I64 return ofNum(haxe.Timer.stamp() * 1000).bits();

	// Array(n) or Array(a, b, ...) (23.1.1.1)
	@:keep @:hxmc.export("jit2_array")
	static function arrayCtor(fp:Ptr, n:Int):I64 {
		if (n == 1 && isNum(arg(fp, n, 0))) {
			var len = toNum(arg(fp, n, 0));
			if (len < 0 || len != Math.ffloor(len) || len > 4294967295.0) return error("RangeError", "Invalid array length");
			var a = Obj.newArray(Obj.words(len < 4 ? 4 : Std.int(len)), 0);
			Mem.setI64(a.ptr(), Obj.W_LEN * 8, Std.int(len));
			return a.bits();
		}
		var e = Obj.words(n < 4 ? 4 : n);
		for (i in 0...n) setWord(e, i * 8, W.of(Mem.getI64(fp, (2 + i) * 8)));
		return Obj.newArray(e, n).bits();
	}

	static function isArray(w:W):Bool return Obj.isObj(w) && Obj.clsOf(w) == Obj.ARRAY;

	@:keep @:hxmc.export("jit2_array_push")
	static function arrayPush(fp:Ptr, n:Int):I64 {
		var a = thisW(fp);
		if (!isArray(a)) return error("TypeError", "push of a non-array");
		for (i in 0...n) Obj.setElem(a, Obj.arrayLength(a), arg(fp, n, i));
		return ofInt(Obj.arrayLength(a)).bits();
	}

	@:keep @:hxmc.export("jit2_array_pop")
	static function arrayPop(fp:Ptr, n:Int):I64 {
		var a = thisW(fp);
		if (!isArray(a)) return error("TypeError", "pop of a non-array");
		var len = Obj.arrayLength(a);
		if (len == 0) return UNDEF;
		var v = Obj.elem(a, len - 1);
		Obj.setLength(a, len - 1);
		return v.bits();
	}

	@:keep @:hxmc.export("jit2_array_join")
	static function arrayJoin(fp:Ptr, n:Int):I64 {
		var a = thisW(fp);
		if (!isArray(a)) return error("TypeError", "join of a non-array");
		var sepW = arg(fp, n, 0);
		var sep = is(sepW, UNDEF) ? "," : toStr(sepW);
		var b = new StringBuf();
		for (i in 0...Obj.arrayLength(a)) {
			if (i > 0) b.add(sep);
			var e = Obj.elem(a, i);
			if (!is(e, UNDEF) && !is(e, NULL)) b.add(toStr(e));
		}
		return W.str(b.toString()).bits();
	}

	@:keep @:hxmc.export("jit2_string")
	static function stringCtor(fp:Ptr, n:Int):I64 return W.str(n == 0 ? "" : toStr(arg(fp, n, 0))).bits();

	@:keep @:hxmc.export("jit2_object")
	static function objectCtor(fp:Ptr, n:Int):I64 {
		var v = arg(fp, n, 0);
		return (Obj.isObj(v) ? v : Obj.newPlain()).bits();
	}

	static inline function thisStr(fp:Ptr):String return toStr(thisW(fp));

	static function intArg(fp:Ptr, n:Int, i:Int, d:Int):Int {
		var w = arg(fp, n, i);
		if (is(w, UNDEF)) return d;
		var f = toNumber(w);
		return f != f ? 0 : f > 2147483647 ? 2147483647 : f < -2147483648 ? -2147483648 : Std.int(f);
	}

	@:keep @:hxmc.export("jit2_string_charCodeAt")
	static function charCodeAt(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), i = intArg(fp, n, 0, 0);
		return (i < 0 || i >= s.length ? W.of(NAN_WORD) : ofInt(StringTools.fastCodeAt(s, i))).bits();
	}

	@:keep @:hxmc.export("jit2_string_charAt")
	static function charAt(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), i = intArg(fp, n, 0, 0);
		return W.str(i < 0 || i >= s.length ? "" : s.charAt(i)).bits();
	}

	@:keep @:hxmc.export("jit2_string_indexOf")
	static function indexOf(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp);
		return ofInt(s.indexOf(toStr(arg(fp, n, 0)), intArg(fp, n, 1, 0))).bits();
	}

	// (22.1.3.22: negative positions from the end)
	@:keep @:hxmc.export("jit2_string_slice")
	static function slice(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), len = s.length;
		var a = intArg(fp, n, 0, 0), b = intArg(fp, n, 1, len);
		if (a < 0) a = a + len < 0 ? 0 : a + len else if (a > len) a = len;
		if (b < 0) b = b + len < 0 ? 0 : b + len else if (b > len) b = len;
		return W.str(a < b ? s.substring(a, b) : "").bits();
	}

	// (22.1.3.25: clamped, swapped)
	@:keep @:hxmc.export("jit2_string_substring")
	static function substring(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), len = s.length;
		var a = intArg(fp, n, 0, 0), b = intArg(fp, n, 1, len);
		a = a < 0 ? 0 : a > len ? len : a;
		b = b < 0 ? 0 : b > len ? len : b;
		return W.str(a < b ? s.substring(a, b) : s.substring(b, a)).bits();
	}

	@:keep @:hxmc.export("jit2_string_fromCharCode")
	static function fromCharCode(fp:Ptr, n:Int):I64 {
		var b = new StringBuf();
		for (i in 0...n) b.addChar(toInt32(toNumber(arg(fp, n, i))) & 0xFFFF);
		return passOn(W.str(b.toString()).bits());
	}

	// ---- operators

	// v instanceof f (13.10.2 InstanceofOperator: no Symbol.hasInstance, no bound functions yet)
	@:keep @:hxmc.export("jit2_instanceof")
	static function instanceofW(v:I64, f:I64):I64 {
		var vw = W.of(v), fw = W.of(f);
		if (!Obj.isFn(fw)) return error("TypeError", "Right-hand side of 'instanceof' is not callable");
		if (!Obj.isObj(vw)) return FALSE;
		var p = Obj.getProp(fw, "prototype");
		if (!Obj.isObj(p)) return error("TypeError", "Function has non-object prototype in instanceof check");
		var o = Obj.shapeOf(vw).proto;
		while (Obj.isObj(o)) {
			if (o.bits() == p.bits()) return TRUE;
			o = Obj.shapeOf(o).proto;
		}
		return FALSE;
	}

	// key in o (13.10.1: HasProperty)
	@:keep @:hxmc.export("jit2_in")
	static function inW(key:I64, o:I64):I64 {
		var kw = W.of(key), ow = W.of(o);
		if (!Obj.isObj(ow)) return error("TypeError", "Cannot use 'in' operator to search for '" + toStr(kw) + "' in " + toStr(ow));
		var i = index(kw);
		if (i >= 0 && Obj.clsOf(ow) == Obj.ARRAY && i < Obj.arrayLength(ow) && !is(W.of(Mem.getI64(Obj.elems(ow).ptr(), i * 8)), HOLE)) return TRUE;
		var k = toStr(kw);
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) return TRUE;
		if (k == "prototype") Obj.ensurePrototype(ow);
		var h = ow;
		while (Obj.isObj(h)) {
			if (Obj.shapeOf(h).index.exists(k) || k == "length" && Obj.clsOf(h) == Obj.ARRAY) return TRUE;
			h = Obj.shapeOf(h).proto;
		}
		return FALSE;
	}

	// ToString for template literals (7.1.17; there are no symbols)
	@:keep @:hxmc.export("jit2_to_string")
	static function toStringW(v:I64):I64 {
		var w = W.of(v);
		return isStr(w) ? v : passOn(W.str(toStr(w)).bits());
	}

	// ---- errors
	public static var errorProtos:Map<String, W> = new Map();

	// a new error of the constructor's kind (name) with message msg
	public static function makeError(kind:String, msg:String):W {
		var p = errorProtos.get(kind);
		var o = p == null ? Obj.newPlain() : Obj.alloc(Obj.rootFor(p));
		if (p == null) Obj.setProp(o, "name", W.str(kind));
		Obj.setProp(o, "message", W.str(msg));
		return o;
	}

	// Error(message) and the others, with or without new (20.5.1.1): the
	// callee's prototype for the new object's
	@:keep @:hxmc.export("jit2_error")
	static function errorCtor(fp:Ptr, n:Int):I64 {
		var f = W.of(Mem.getI64(fp, 0));
		var p = Obj.getProp(f, "prototype");
		var o = Obj.alloc(Obj.rootFor(Obj.isObj(p) ? p : Obj.objectProto));
		var m = arg(fp, n, 0);
		if (!is(m, UNDEF)) Obj.setProp(o, "message", W.str(toStr(m)));
		return o.bits();
	}
}
