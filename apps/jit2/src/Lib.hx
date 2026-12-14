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
		syms.set("jit2_number_toExponential", Mem.sym("jit2_number_toExponential"));
		syms.set("jit2_number_toPrecision", Mem.sym("jit2_number_toPrecision"));
		syms.set("jit2_array_push", Mem.sym("jit2_array_push"));
		syms.set("jit2_binary", Mem.sym("jit2_binary"));
		syms.set("jit2_cell", Mem.sym("jit2_cell"));
		syms.set("jit2_console_log", Mem.sym("jit2_console_log"));
		syms.set("jit2_console_error", Mem.sym("jit2_console_error"));
		syms.set("jit2_function_call", Mem.sym("jit2_function_call"));
		syms.set("jit2_function_apply", Mem.sym("jit2_function_apply"));
		syms.set("jit2_number", Mem.sym("jit2_number"));
		syms.set("jit2_number_toString", Mem.sym("jit2_number_toString"));
		syms.set("jit2_number_toFixed", Mem.sym("jit2_number_toFixed"));
		syms.set("jit2_math_tan", Mem.sym("jit2_math_tan"));
		syms.set("jit2_object_create", Mem.sym("jit2_object_create"));
		syms.set("jit2_object_keys", Mem.sym("jit2_object_keys"));
		syms.set("jit2_object_hasOwnProperty", Mem.sym("jit2_object_hasOwnProperty"));
		syms.set("jit2_object_isPrototypeOf", Mem.sym("jit2_object_isPrototypeOf"));
		syms.set("jit2_object_propertyIsEnumerable", Mem.sym("jit2_object_propertyIsEnumerable"));
		syms.set("jit2_object_toLocaleString", Mem.sym("jit2_object_toLocaleString"));
		syms.set("jit2_object_toString", Mem.sym("jit2_object_toString"));
		syms.set("jit2_object_valueOf", Mem.sym("jit2_object_valueOf"));
		syms.set("jit2_array_toString", Mem.sym("jit2_array_toString"));
		syms.set("jit2_array_toLocaleString", Mem.sym("jit2_array_toLocaleString"));
		syms.set("jit2_function_toString", Mem.sym("jit2_function_toString"));
		syms.set("jit2_string_toString", Mem.sym("jit2_string_toString"));
		syms.set("jit2_string_valueOf", Mem.sym("jit2_string_valueOf"));
		syms.set("jit2_number_valueOf", Mem.sym("jit2_number_valueOf"));
		syms.set("jit2_number_toLocaleString", Mem.sym("jit2_number_toLocaleString"));
		syms.set("jit2_error_toString", Mem.sym("jit2_error_toString"));
		syms.set("jit2_string_replace", Mem.sym("jit2_string_replace"));
		syms.set("jit2_string_replaceAll", Mem.sym("jit2_string_replaceAll"));
		syms.set("jit2_string_toLowerCase", Mem.sym("jit2_string_toLowerCase"));
		syms.set("jit2_string_toUpperCase", Mem.sym("jit2_string_toUpperCase"));
		syms.set("jit2_parse_float", Mem.sym("jit2_parse_float"));
		syms.set("jit2_is_finite", Mem.sym("jit2_is_finite"));
		syms.set("jit2_json_parse", Mem.sym("jit2_json_parse"));
		syms.set("jit2_json_stringify", Mem.sym("jit2_json_stringify"));
		syms.set("jit2_is_nan", Mem.sym("jit2_is_nan"));
		syms.set("jit2_parse_int", Mem.sym("jit2_parse_int"));
		syms.set("jit2_array_isArray", Mem.sym("jit2_array_isArray"));
		syms.set("jit2_array_slice", Mem.sym("jit2_array_slice"));
		syms.set("jit2_array_concat", Mem.sym("jit2_array_concat"));
		syms.set("jit2_array_indexOf", Mem.sym("jit2_array_indexOf"));
		syms.set("jit2_array_lastIndexOf", Mem.sym("jit2_array_lastIndexOf"));
		syms.set("jit2_array_includes", Mem.sym("jit2_array_includes"));
		syms.set("jit2_array_forEach", Mem.sym("jit2_array_forEach"));
		syms.set("jit2_array_map", Mem.sym("jit2_array_map"));
		syms.set("jit2_array_filter", Mem.sym("jit2_array_filter"));
		syms.set("jit2_array_some", Mem.sym("jit2_array_some"));
		syms.set("jit2_array_every", Mem.sym("jit2_array_every"));
		syms.set("jit2_array_find", Mem.sym("jit2_array_find"));
		syms.set("jit2_array_findIndex", Mem.sym("jit2_array_findIndex"));
		syms.set("jit2_array_reduce", Mem.sym("jit2_array_reduce"));
		syms.set("jit2_array_reduceRight", Mem.sym("jit2_array_reduceRight"));
		syms.set("jit2_array_reverse", Mem.sym("jit2_array_reverse"));
		syms.set("jit2_array_shift", Mem.sym("jit2_array_shift"));
		syms.set("jit2_array_unshift", Mem.sym("jit2_array_unshift"));
		syms.set("jit2_array_splice", Mem.sym("jit2_array_splice"));
		syms.set("jit2_array_fill", Mem.sym("jit2_array_fill"));
		syms.set("jit2_array_sort", Mem.sym("jit2_array_sort"));
		syms.set("jit2_string_split", Mem.sym("jit2_string_split"));
		syms.set("jit2_string_substr", Mem.sym("jit2_string_substr"));
		syms.set("jit2_string_trim", Mem.sym("jit2_string_trim"));
		syms.set("jit2_string_trimStart", Mem.sym("jit2_string_trimStart"));
		syms.set("jit2_string_trimEnd", Mem.sym("jit2_string_trimEnd"));
		syms.set("jit2_string_lastIndexOf", Mem.sym("jit2_string_lastIndexOf"));
		syms.set("jit2_string_includes", Mem.sym("jit2_string_includes"));
		syms.set("jit2_string_startsWith", Mem.sym("jit2_string_startsWith"));
		syms.set("jit2_string_endsWith", Mem.sym("jit2_string_endsWith"));
		syms.set("jit2_string_repeat", Mem.sym("jit2_string_repeat"));
		syms.set("jit2_string_padStart", Mem.sym("jit2_string_padStart"));
		syms.set("jit2_string_padEnd", Mem.sym("jit2_string_padEnd"));
		syms.set("jit2_string_concat", Mem.sym("jit2_string_concat"));
		syms.set("jit2_math_imul", Mem.sym("jit2_math_imul"));
		syms.set("jit2_math_sign", Mem.sym("jit2_math_sign"));
		syms.set("jit2_fmod", Mem.sym("jit2_fmod"));
		syms.set("jit2_get_elem", Mem.sym("jit2_get_elem"));
		syms.set("jit2_get_field", Mem.sym("jit2_get_field"));
		syms.set("jit2_get_ic", Mem.sym("jit2_get_ic"));
		syms.set("jit2_ic_read", Mem.sym("jit2_ic_read"));
		syms.set("jit2_ic_write", Mem.sym("jit2_ic_write"));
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
		syms.set("jit2_raw_add", Mem.sym("jit2_raw_add"));
		syms.set("jit2_redirect", Mem.sym("jit2_redirect"));
		syms.set("jit2_hot", Mem.sym("jit2_hot"));
		syms.set("jit2_ic_probe", Mem.sym("jit2_ic_probe"));
		syms.set("jit2_not_ctor", Mem.sym("jit2_not_ctor"));
		syms.set("jit2_rest", Mem.sym("jit2_rest"));
		syms.set("jit2_error", Mem.sym("jit2_error"));
		syms.set("jit2_to_string", Mem.sym("jit2_to_string"));
		syms.set("jit2_in", Mem.sym("jit2_in"));
		syms.set("jit2_forin_start", Mem.sym("jit2_forin_start"));
		syms.set("jit2_forin_next", Mem.sym("jit2_forin_next"));
		syms.set("jit2_instanceof", Mem.sym("jit2_instanceof"));
		syms.set("jit2_put_elem", Mem.sym("jit2_put_elem"));
		syms.set("jit2_put_ic", Mem.sym("jit2_put_ic"));
		syms.set("jit2_sp_now", Mem.sym("jit2_sp_now"));
		syms.set("jit2_young_ptr_now", Mem.sym("jit2_young_ptr_now"));
		syms.set("jit2_young_limit_now", Mem.sym("jit2_young_limit_now"));
		syms.set("jit2_sp_hw_now", Mem.sym("jit2_sp_hw_now"));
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
		for (f in ["sqrt", "floor", "abs", "sin", "cos", "ceil", "round", "random", "min", "max", "pow", "log", "exp", "atan2", "trunc", "imul", "sign", "tan"])
			Obj.setProp(math, f, native("jit2_math_" + f));
		Obj.setProp(math, "PI", ofNum(Math.PI));
		// The other value properties of the Math object (ECMA-262 §21.3.1), as the
		// shortest decimals that round-trip to the spec's Number values.
		Obj.setProp(math, "E", ofNum(2.718281828459045));
		Obj.setProp(math, "LN10", ofNum(2.302585092994046));
		Obj.setProp(math, "LN2", ofNum(0.6931471805599453));
		Obj.setProp(math, "LOG10E", ofNum(0.4342944819032518));
		Obj.setProp(math, "LOG2E", ofNum(1.4426950408889634));
		Obj.setProp(math, "SQRT1_2", ofNum(0.7071067811865476));
		Obj.setProp(math, "SQRT2", ofNum(1.4142135623730951));
		Mem.setI64(rootAddr(Jit.global("Math")), 0, math.bits());
		var json = Obj.newPlain();
		Obj.setProp(json, "parse", native("jit2_json_parse"));
		Obj.setProp(json, "stringify", native("jit2_json_stringify"));
		Mem.setI64(rootAddr(Jit.global("JSON")), 0, json.bits());
		var perf = Obj.newPlain();
		Obj.setProp(perf, "now", native("jit2_perf_now"));
		Mem.setI64(rootAddr(Jit.global("performance")), 0, perf.bits());
		var array = native("jit2_array");
		Obj.setProp(array, "prototype", Obj.arrayProto);
		Obj.setProp(Obj.arrayProto, "constructor", array);
		for (f in ["push", "pop", "join", "slice", "concat", "indexOf", "lastIndexOf", "includes", "forEach", "map", "filter", "some", "every", "find", "findIndex", "reduce", "reduceRight", "reverse", "shift", "unshift", "splice", "fill", "sort"]) Obj.setProp(Obj.arrayProto, f, native("jit2_array_" + f));
		Obj.setProp(array, "isArray", native("jit2_array_isArray"));
		Mem.setI64(rootAddr(Jit.global("Array")), 0, array.bits());
		stringProto = Obj.newPlain();
		Obj.makeProto(stringProto);
		for (f in ["charCodeAt", "charAt", "indexOf", "slice", "substring", "split", "substr", "trim", "trimStart", "trimEnd", "lastIndexOf", "includes", "startsWith", "endsWith", "repeat", "padStart", "padEnd", "concat", "replace", "replaceAll", "toLowerCase", "toUpperCase"])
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
		Obj.setProp(Obj.functionProto, "call", native("jit2_function_call"));
		Obj.setProp(Obj.functionProto, "apply", native("jit2_function_apply"));
		Obj.setProp(object, "create", native("jit2_object_create"));
		Obj.setProp(object, "keys", native("jit2_object_keys"));
		Obj.setProp(Obj.objectProto, "hasOwnProperty", native("jit2_object_hasOwnProperty"));
		// (Object.prototype's other properties, 20.1.3, not enumerable (hideAll);
		// with a toString on Object.prototype, the prototypes whose objects
		// stringify otherwise have their own: arrays, functions, strings, errors)
		Obj.setProp(Obj.objectProto, "constructor", object);
		for (f in ["isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "toString", "valueOf"])
			Obj.setProp(Obj.objectProto, f, native("jit2_object_" + f));
		Obj.setProp(Obj.arrayProto, "toString", native("jit2_array_toString"));
		Obj.setProp(Obj.arrayProto, "toLocaleString", native("jit2_array_toLocaleString"));
		Obj.setProp(Obj.functionProto, "toString", native("jit2_function_toString"));
		Obj.setProp(stringProto, "toString", native("jit2_string_toString"));
		Obj.setProp(stringProto, "valueOf", native("jit2_string_valueOf"));
		// (@@toStringTag: jit2 has no symbols, so only the built-ins that have
		// one: Math (21.3.1.1), JSON (25.5.3), and the web's console (a WebIDL
		// namespace: "console") and performance (Performance.prototype's))
		for (g in ["Math", "JSON", "console", "performance"]) {
			tagRoots.push(root(W.of(Mem.getI64(rootAddr(Jit.global(g)), 0))));
			tagNames.push(g == "performance" ? "Performance" : g);
		}
		numberProto = Obj.newPlain();
		Obj.makeProto(numberProto);
		Obj.setProp(numberProto, "toString", native("jit2_number_toString"));
		Obj.setProp(numberProto, "toFixed", native("jit2_number_toFixed"));
		Obj.setProp(numberProto, "toExponential", native("jit2_number_toExponential"));
		Obj.setProp(numberProto, "toPrecision", native("jit2_number_toPrecision"));
		Obj.setProp(numberProto, "valueOf", native("jit2_number_valueOf"));
		Obj.setProp(numberProto, "toLocaleString", native("jit2_number_toLocaleString"));
		var number = native("jit2_number");
		Obj.setProp(number, "prototype", numberProto);
		Obj.setProp(numberProto, "constructor", number);
		Mem.setI64(rootAddr(Jit.global("Number")), 0, number.bits());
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
			if (name == "Error") Obj.setProp(p, "toString", native("jit2_error_toString"));
			if (name == "Error") errorProto = p;
			Mem.setI64(rootAddr(Jit.global(name)), 0, f.bits());
		}
		Mem.setI64(rootAddr(Jit.global("undefined")), 0, UNDEF);
		Mem.setI64(rootAddr(Jit.global("NaN")), 0, NAN_WORD);
		Mem.setI64(rootAddr(Jit.global("parseFloat")), 0, native("jit2_parse_float").bits());
		Mem.setI64(rootAddr(Jit.global("isFinite")), 0, native("jit2_is_finite").bits());
		Mem.setI64(rootAddr(Jit.global("isNaN")), 0, native("jit2_is_nan").bits());
		Mem.setI64(rootAddr(Jit.global("parseInt")), 0, native("jit2_parse_int").bits());
		Mem.setI64(rootAddr(Jit.global("Infinity")), 0, ofNum(Math.POSITIVE_INFINITY).bits());
	}

	// (a native's W_FN: -2 - its index here, so that a call site's feedback
	// tells which native it called, for Jit.builtinCall)
	public static var nativeNames:Array<String> = [];

	static function native(name:String):W {
		nativeNames.push(name);
		return Obj.newFn(sym(name), -1 - nativeNames.length, special(NULL));
	}

	// (the native of a W_FN word's int, or null)
	public static function nativeOf(fi:Int):Null<String> {
		var k = -2 - fi;
		return k >= 0 && k < nativeNames.length ? nativeNames[k] : null;
	}

	// ---- helpers
	@:keep @:hxmc.export("jit2_stack_overflow")
	static function stackOverflow():I64 return error("RangeError", "Maximum call stack size exceeded");

	@:keep @:hxmc.export("jit2_not_callable")
	static function notCallable(f:I64):I64 return error("TypeError", toStr(W.of(f)) + " is not a function");

	@:keep @:hxmc.export("jit2_not_defined")
	static function notDefined(name:I64):I64 return error("ReferenceError", toStr(W.of(name)) + " is not defined");

	@:keep @:hxmc.export("jit2_uninit")
	static function uninit():I64 return error("ReferenceError", "Cannot access a variable before initialization");

	// whether this processor has AVX and the OS saves its registers (CPUID.1
	// ECX bits 27 OSXSAVE and 28 AVX, then XGETBV(0) bits 1 and 2: XMM and YMM
	// state): x86-64 code run once (rbx, which cpuid writes, saved)
	public static function hasAvx():Bool {
		if (hxmc.Platform.arm() || hxmc.Platform.os() == hxmc.Platform.WASI) return false;
		var code = [
			0x53, // push rbx
			0xb8, 1, 0, 0, 0, // mov eax, 1
			0x31, 0xc9, // xor ecx, ecx
			0x0f, 0xa2, // cpuid
			0x89, 0xc8, // mov eax, ecx
			0x25, 0, 0, 0, 0x18, // and eax, 0x18000000
			0x3d, 0, 0, 0, 0x18, // cmp eax, 0x18000000
			0x75, 0x14, // jne no
			0x31, 0xc9, // xor ecx, ecx
			0x0f, 0x01, 0xd0, // xgetbv
			0x83, 0xe0, 0x06, // and eax, 6
			0x83, 0xf8, 0x06, // cmp eax, 6
			0x75, 0x07, // jne no
			0xb8, 1, 0, 0, 0, // mov eax, 1
			0x5b, // pop rbx
			0xc3, // ret
			0x31, 0xc0, // no: xor eax, eax
			0x5b, // pop rbx
			0xc3 // ret
		];
		var b = haxe.io.Bytes.alloc(code.length);
		for (i in 0...code.length) b.set(i, code[i]);
		var entry = helder.js.eval.jit.JitMem.emitRawBytes(b, code.length);
		if (entry.isNull()) return false;
		return CCall.c0(entry).toInt() & 1 == 1;
	}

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
	// valueOf then toString (toString first for the hint string), the first
	// callable one's result that is no object; else a TypeError. HOLE where it
	// threw
	public static function toPrimitive(w:W, hint:String):W {
		if (!Obj.isObj(w)) return w;
		var names = hint == "string" ? ["toString", "valueOf"] : ["valueOf", "toString"];
		for (name in names) {
			var f = Obj.getProp(w, name);
			if (!Obj.isFn(f)) continue;
			var r = W.of(callFn(f, w, []));
			if (is(r, HOLE) || !Obj.isObj(r)) return r;
		}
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
		return Obj.literal(e, Obj.length(e)).bits();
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
		if (r == (HOLE : I64) || r == (UNDEF : I64) || f != nt) return r;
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
		Obj.setProp(proto, "constructor", ctor, true);
		Obj.setProp(ctor, "prototype", proto, true);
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
		// (a class's methods are not enumerable, an object literal's are: flag 4)
		Obj.setProp(ow, k, fw, flags & 4 == 0);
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
		if (isNum(o)) return Obj.getProp(numberProto, k);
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
						else if (s.isProto) fillEntry(ic, kid, Obj.strShape.word(), (j - s.cap) * 8, Mem.getI64(h.ptr(), 8));
						return Obj.getOwn(h, s, j).bits();
					}
					h = s.proto;
				}
			}
			return primitiveGet(ow, k).bits();
		}
		if (k == "length" && Obj.clsOf(ow) == Obj.ARRAY) return ofInt(Obj.arrayLength(ow)).bits();
		if (k == "prototype") Obj.ensurePrototype(ow);
		// (an object of a deprecated shape migrated here: a miss)
		var s0 = Obj.current(ow), h = ow;
		while (true) {
			var s = Obj.shapeOf(h);
			var i = s.index.get(k);
			if (i != null) {
				if (i < s.cap) fillEntry(ic, kid, s0.word(), (s.base + i) * 8, h.bits() != ow.bits() ? h.bits() : s.rawAt(i) ? Obj.RAW_OWN : (0 : I64));
				// (past the inline words, in the overflow array: a prototype's is
				// the holder (only adding a key replaces it, and that changes the
				// epoch prototype hits test); the object's own, OVF_OWN, read
				// through its word 1)
				else if (h.bits() != ow.bits()) {
					if (s.isProto) fillEntry(ic, kid, s0.word(), (i - s.cap) * 8, Mem.getI64(h.ptr(), 8));
				} else if (!s.dict) fillEntry(ic, kid, s0.word(), (i - s.cap) * 8, Obj.OVF_OWN);
				return Obj.getOwn(h, s, i).bits();
			}
			h = s.proto;
			// (an array as a prototype: its length is no slot, and not cached)
			if (k == "length" && Obj.isObj(h) && Obj.clsOf(h) == Obj.ARRAY) return ofInt(Obj.arrayLength(h)).bits();
			if (!Obj.isObj(h)) {
				// (absent: a prototype hit on a word holding undefined, which a
				// property added to a prototype invalidates by the epoch, and
				// one added to the object by its shape)
				if (!s0.dict) fillEntry(ic, kid, s0.word(), 0, Mem.getI64(rootAddr(Obj.absentRoot), 0));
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
		// (an own property in the overflow array, OVF_OWN: an epoch never
		// current, so generic reads take it to the runtime, and only reads
		// specialized to it, by compiling, read it in place)
		Mem.setI64(at, 24, holder == Obj.OVF_OWN || holder == Obj.RAW_OWN ? (0 : I64) : Mem.getI64(Obj.epochAddr, 0));
	}

	// a specialized read's miss (Jit.missCall): the cache's entries and the
	// megamorphic table's probed here, as generic code would inline, else the
	// lookup (getIc), which fills them
	@:keep @:hxmc.export("jit2_ic_read")
	static function icRead(o:I64, key:I64, ic:Int, kid:Int):I64 {
		var ow = W.of(o);
		// (a string's reads are String.prototype's, cached under strShape's word)
		var str = !Obj.isObj(ow) && isStr(ow);
		// (an object of a deprecated shape: to getIc, which migrates it)
		if (Obj.isObj(ow) && !Obj.shapeOf(ow).deprecated || str) {
			var sw = str ? Obj.strShape.word() : Mem.getI64(ow.ptr(), 0);
			var k = 0, ways = Jit.ways;
			var at = rootAddr(ic);
			while (k < ways) {
				at = rootAddr(ic + 4 * k);
				if (Mem.getI64(at, 0) == sw) break;
				k++;
			}
			if (k == ways && kid != 0) {
				at = rootAddr(Obj.megaRoot + 4 * Obj.megaIndex(sw.toInt(), kid));
				if (Mem.getI64(at, 0) == sw && Mem.getI32(at, 12) == (Obj.KEY_TAG | kid)) k = 0;
			}
			if (k < ways) {
				var holder = Mem.getI64(at, 16), off = Mem.getI32(at, 8);
				if (holder == (0 : I64)) return Mem.getI64(ow.ptr(), off);
				// (an own raw field's box: its double, NaN canonical)
				if (holder == Obj.RAW_OWN && !str) return ofNum(Mem.getF64(Ptr.ofI64(Mem.getI64(ow.ptr(), off)), 0)).bits();
				if (Mem.getI64(at, 24) == Mem.getI64(Obj.epochAddr, 0)) return Mem.getI64(Ptr.ofI64(holder), off);
			}
		}
		return getIc(o, key, ic, kid);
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

	// a specialized write's miss (Jit.missCall): what generic code does inline
	// with the cache's entry (a store, a transition and a store, or a store in
	// the overflow array), else the lookup (putIc), which fills it
	@:keep @:hxmc.export("jit2_ic_write")
	static function icWrite(o:I64, key:I64, v:I64, ic:Int, define:Int):I64 {
		var ow = W.of(o);
		var at = rootAddr(ic);
		// (an object of a deprecated shape: to putIc, which migrates it)
		if (Obj.isObj(ow) && Mem.getI64(ow.ptr(), 0) == Mem.getI64(at, 0) && !Obj.shapeOf(ow).deprecated) {
			var ns = Mem.getI64(at, 16), off = Mem.getI32(at, 8);
			var vw = W.of(v), ovf = ns == Obj.OVF_OWN;
			if (Mem.getI64(at, 24) != (0 : I64)) {
				// (a field of a representation: the value as it holds it, if it fits)
				var t = Obj.Shape.all[((ns != (0 : I64) && !ovf ? ns : Mem.getI64(at, 0)) & 0xFFFFFF).toInt()];
				var r = t.rep(ovf ? (off >> 3) + t.cap : (off >> 3) - t.base);
				if (!Obj.Shape.fits(r, vw)) return putIc(o, key, v, ic, define);
				if (r == Obj.Shape.RAW) {
					// (a raw field's box: the double stored in it, NaN normalized;
					// a transition adding one: its box made, then the header)
					var f = toNum(vw);
					var bits = f != f ? NAN_WORD - DBL_OFF : Mem.f64Bits(f);
					if (ns != (0 : I64)) Obj.addRaw(ow, ns, off, bits);
					else Mem.setI64(Ptr.ofI64(Mem.getI64(ow.ptr(), off)), 0, bits);
					return TRUE;
				}
				vw = Obj.Shape.encode(r, vw);
			}
			if (ovf) setWord(W.of(Mem.getI64(ow.ptr(), 8)), off, vw) else {
				if (ns != (0 : I64)) Mem.setI64(ow.ptr(), 0, ns);
				setWord(ow, off, vw);
			}
			return TRUE;
		}
		return putIc(o, key, v, ic, define);
	}

	// (compiled code's transition adding a raw field: Obj.addRaw; no throw)
	@:keep @:hxmc.export("jit2_raw_add")
	static function rawAdd(o:I64, ns:I64, off:Int, bits:I64):I64 {
		Obj.addRaw(W.of(o), ns, off, bits);
		return TRUE;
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
		var s = Obj.current(ow);
		var i = s.index.get(k);
		var at = rootAddr(ic);
		Obj.setProp(ow, k, vw);
		// (the entry filled for the shape after the write: where the write
		// widened a field's representation, the object's new one, in place)
		var t = Obj.shapeOf(ow);
		if (i != null) {
			// (not a prototype's: its writes go by setProp, which keeps the epoch,
			// on which compiled calls of its methods rely)
			if (i < t.cap && !t.isProto) {
				Mem.setI64(at, 0, t.word());
				Mem.setI64(at, 8, (t.base + i) * 8);
				Mem.setI64(at, 16, 0);
				Mem.setI64(at, 24, t.rep(i) != Obj.Shape.TAGGED ? 1 : 0);
			} else if (!t.isProto && !t.dict) {
				// (in the overflow array, there already: OVF_OWN)
				Mem.setI64(at, 0, t.word());
				Mem.setI64(at, 8, (i - t.cap) * 8);
				Mem.setI64(at, 16, Obj.OVF_OWN);
				Mem.setI64(at, 24, t.rep(i) != Obj.Shape.TAGGED ? 1 : 0);
			}
		} else if (!s.isProto && s.keys.length < s.cap && t.parent == s && t.keys.length == s.keys.length + 1) {
			Mem.setI64(at, 0, s.word());
			Mem.setI64(at, 8, (s.base + s.keys.length) * 8);
			Mem.setI64(at, 16, t.word());
			Mem.setI64(at, 24, t.rep(s.keys.length) != Obj.Shape.TAGGED ? 1 : 0);
		}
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
			// (canonical: "0", or a nonzero digit then digits, below 2^31 - 1;
			// read without making strings)
			var s:String = w.dyn();
			var n = s.length;
			if (n == 0 || n > 10) return -1;
			var c = StringTools.fastCodeAt(s, 0);
			if (c < 48 || c > 57 || c == 48 && n > 1) return -1;
			var v = 0.0;
			for (i in 0...n) {
				var d = StringTools.fastCodeAt(s, i) - 48;
				if (d < 0 || d > 9) return -1;
				v = v * 10 + d;
			}
			return v < 2147483647 ? Std.int(v) : -1;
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
	@:keep @:hxmc.export("jit2_math_round") static function mRound(fp:Ptr, n:Int):I64 return ofNumB(helder.js.Numbers.round(n0(fp, n)));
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
	static function stringCtor(fp:Ptr, n:Int):I64 return passOn(W.str(n == 0 ? "" : toStr(arg(fp, n, 0))).bits());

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
	// ---- for-in (14.7.5.6 ForIn/OfHeadEvaluation, 14.7.5.9
	// EnumerateObjectProperties): the keys taken when the loop starts, each
	// object's own in OrdinaryOwnPropertyKeys order (array indices ascending,
	// then strings in the order added), then its prototype's; a key seen on an
	// object nearer the start, enumerable or not, is not visited again. A key
	// is visited only where the object still has it (an array shortened).
	// The enumeration: words [position, count, the object, the keys...]

	@:keep @:hxmc.export("jit2_forin_start")
	static function forInStart(o:I64):I64 {
		var ow = W.of(o), keys:Array<String> = [];
		if (Obj.isObj(ow) && Obj.clsOf(ow) != Obj.ARRAY && !enumerableChain(Obj.shapeOf(ow).proto)) {
			// (no enumerable key on the prototypes: the own keys, which are
			// distinct, with no set of those seen)
			ownKeys(ow, null, keys);
		} else if (!is(ow, UNDEF) && !is(ow, NULL)) {
			var seen = new Map<String, Bool>();
			var h = ow;
			if (isStr(ow)) {
				var s:String = ow.dyn();
				for (i in 0...s.length) {
					seen.set(Std.string(i), true);
					keys.push(Std.string(i));
				}
				seen.set("length", true);
				h = stringProto;
			} else if (!Obj.isObj(ow)) h = isNum(ow) ? numberProto : special(NULL);
			while (Obj.isObj(h)) {
				ownKeys(h, seen, keys);
				h = Obj.shapeOf(h).proto;
			}
		}
		var e = Obj.words(3 + keys.length);
		Mem.setI64(e.ptr(), 0, ofInt(0).bits());
		Mem.setI64(e.ptr(), 8, ofInt(keys.length).bits());
		setWord(e, 16, Obj.isObj(ow) ? ow : special(UNDEF));
		for (i in 0...keys.length) setWord(e, (3 + i) * 8, W.str(keys[i]));
		return e.bits();
	}

	// (a prototype chain with an enumerable key, or one that is no plain one)
	static function enumerableChain(h:W):Bool {
		while (Obj.isObj(h)) {
			if (Obj.clsOf(h) == Obj.ARRAY) return true;
			var s = Obj.shapeOf(h);
			for (i in 0...s.keys.length) if (s.enumerable(i)) return true;
			h = s.proto;
		}
		return false;
	}

	static function ownKeys(o:W, seen:Null<Map<String, Bool>>, keys:Array<String>) {
		var ints:Array<Int> = [], strs:Array<Int> = [];
		if (Obj.clsOf(o) == Obj.ARRAY) {
			var n = Obj.arrayLength(o), el = Obj.elems(o);
			for (i in 0...n) {
				var k = Std.string(i);
				if (is(W.of(Mem.getI64(el.ptr(), i * 8)), HOLE) || seen.exists(k)) continue;
				seen.set(k, true);
				keys.push(k);
			}
			seen.set("length", true);
		}
		var s = Obj.shapeOf(o);
		for (i in 0...s.keys.length) (arrayIndex(s.keys[i]) >= 0 ? ints : strs).push(i);
		ints.sort((a, b) -> arrayIndex(s.keys[a]) < arrayIndex(s.keys[b]) ? -1 : 1);
		if (seen == null) {
			for (list in [ints, strs]) for (i in list) if (s.enumerable(i)) keys.push(s.keys[i]);
			return;
		}
		for (list in [ints, strs]) for (i in list) {
			var k = s.keys[i];
			if (seen.exists(k)) continue;
			seen.set(k, true);
			if (s.enumerable(i)) keys.push(k);
		}
	}

	// (k as an array index, 0 to 2^32 - 2, where its canonical string; else -1)
	static function arrayIndex(k:String):Float {
		if (k.length == 0 || k.length > 10 || k.length > 1 && k.charCodeAt(0) == 48) return -1;
		var v = 0.0;
		for (i in 0...k.length) {
			var c = k.charCodeAt(i);
			if (c < 48 || c > 57) return -1;
			v = v * 10 + (c - 48);
		}
		return v <= 4294967294.0 ? v : -1;
	}

	// the next key, or null where the enumeration is over
	@:keep @:hxmc.export("jit2_forin_next")
	static function forInNext(e:I64):I64 return Obj.forInNext(e);

	public static function keyIndex(k:String):Float return arrayIndex(k);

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
		var o = Obj.alloc(Obj.errorRootFor(p == null ? Obj.objectProto : p));
		if (p == null) Obj.setProp(o, "name", W.str(kind), true);
		Obj.setProp(o, "message", W.str(msg), true);
		return o;
	}

	// Error(message) and the others, with or without new (20.5.1.1): the
	// callee's prototype for the new object's
	@:keep @:hxmc.export("jit2_error")
	static function errorCtor(fp:Ptr, n:Int):I64 {
		var f = W.of(Mem.getI64(fp, 0));
		var p = Obj.getProp(f, "prototype");
		var o = Obj.alloc(Obj.errorRootFor(Obj.isObj(p) ? p : Obj.objectProto));
		var m = arg(fp, n, 0);
		if (!is(m, UNDEF)) Obj.setProp(o, "message", W.str(toStr(m)), true);
		return o.bits();
	}

	// ---- Array.prototype and String.prototype methods (ECMA-262 23.1.3, 22.1.3),
	// on arrays only: another receiver (an array-like) is rejected, not approximated

	// (this, an array; null where not, the TypeError then pending)
	static function thisArray(fp:Ptr, what:String):W {
		var a = thisW(fp);
		if (isArray(a)) return a;
		error("TypeError", "jit2: Array.prototype." + what + " on a non-array is not supported");
		return null;
	}

	// HasProperty(a, k): an element, else a property of that name on the prototype chain
	static function hasIdx(a:W, k:Int):Bool {
		if (k < Obj.arrayLength(a) && Mem.getI64(Obj.elems(a).ptr(), k * 8) != (HOLE : I64)) return true;
		var key = Std.string(k), o = Obj.shapeOf(a).proto;
		while (Obj.isObj(o)) {
			if (Obj.shapeOf(o).index.exists(key)) return true;
			o = Obj.shapeOf(o).proto;
		}
		return false;
	}

	// Get(a, k)
	static function getIdx(a:W, k:Int):W {
		if (k < Obj.arrayLength(a)) {
			var e = Mem.getI64(Obj.elems(a).ptr(), k * 8);
			if (e != (HOLE : I64)) return W.of(e);
		}
		return Obj.getProp(a, Std.string(k));
	}

	static function newArr(cap:Int):W return Obj.newEmpty(cap);

	public static function newArrayOf(cap:Int):W return newArr(cap);

	// (a callback argument, callable; null where not, the TypeError then pending)
	static function callbackArg(fp:Ptr, n:Int):W {
		var f = arg(fp, n, 0);
		if (Obj.isFn(f)) return f;
		error("TypeError", toStr(f) + " is not a function");
		return null;
	}

	// relative index (ToIntegerOrInfinity, then from the end where negative), clamped to [0, len]
	static function relIdx(fp:Ptr, n:Int, i:Int, len:Int, d:Int):Int {
		var r = intArg(fp, n, i, d);
		return r < 0 ? (r + len < 0 ? 0 : r + len) : r > len ? len : r;
	}

	@:keep @:hxmc.export("jit2_array_isArray")
	static function arrayIsArray(fp:Ptr, n:Int):I64 return ofBool(isArray(arg(fp, n, 0))).bits();

	// 23.1.3.28
	@:keep @:hxmc.export("jit2_array_slice")
	static function arraySlice(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "slice");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		var k = relIdx(fp, n, 0, len, 0), fin = relIdx(fp, n, 1, len, len);
		var r = newArr(fin - k), i = 0;
		while (k < fin) {
			if (hasIdx(a, k)) Obj.setElem(r, i, getIdx(a, k));
			k++;
			i++;
		}
		Obj.setLength(r, i);
		return r.bits();
	}

	// 23.1.3.1 (spreadable: arrays)
	@:keep @:hxmc.export("jit2_array_concat")
	static function arrayConcat(fp:Ptr, n:Int):I64 {
		var a = thisArray(fp, "concat");
		if (a == null) return HOLE;
		var r = newArr(Obj.arrayLength(a)), i = 0;
		for (j in -1...n) {
			var e = j < 0 ? a : arg(fp, n, j);
			if (isArray(e)) {
				var len = Obj.arrayLength(e);
				for (k in 0...len) {
					if (hasIdx(e, k)) Obj.setElem(r, i, getIdx(e, k));
					i++;
				}
			} else {
				Obj.setElem(r, i, e);
				i++;
			}
		}
		Obj.setLength(r, i);
		return r.bits();
	}

	// 23.1.3.17
	@:keep @:hxmc.export("jit2_array_indexOf")
	static function arrayIndexOf(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "indexOf");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		if (len == 0) return ofInt(-1).bits();
		var x = arg(fp, n, 0);
		for (k in relIdx(fp, n, 1, len, 0)...len) if (hasIdx(a, k) && strictEq(getIdx(a, k), x)) return ofInt(k).bits();
		return ofInt(-1).bits();
	}

	// 23.1.3.20
	@:keep @:hxmc.export("jit2_array_lastIndexOf")
	static function arrayLastIndexOf(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "lastIndexOf");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		if (len == 0) return ofInt(-1).bits();
		var k = n > 1 ? intArg(fp, n, 1, 0) : len - 1;
		k = k >= 0 ? (k < len - 1 ? k : len - 1) : k + len;
		var x = arg(fp, n, 0);
		while (k >= 0) {
			if (hasIdx(a, k) && strictEq(getIdx(a, k), x)) return ofInt(k).bits();
			k--;
		}
		return ofInt(-1).bits();
	}

	// 23.1.3.16 (SameValueZero; holes read as undefined)
	@:keep @:hxmc.export("jit2_array_includes")
	static function arrayIncludes(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "includes");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a), x = arg(fp, n, 0);
		for (k in relIdx(fp, n, 1, len, 0)...len) {
			var e = getIdx(a, k);
			if (strictEq(e, x) || isNum(e) && isNum(x) && Math.isNaN(toNum(e)) && Math.isNaN(toNum(x))) return TRUE;
		}
		return FALSE;
	}

	// the iteration methods: forEach 23.1.3.15, map 23.1.3.21, filter 23.1.3.8,
	// some 23.1.3.29, every 23.1.3.6, find 23.1.3.9, findIndex 23.1.3.10 (find
	// and findIndex visit holes, as undefined)
	static function iterate(fp:Ptr, n:Int, what:String, kind:Int):I64 {
		var a = thisArray(fp, what);
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		var f = callbackArg(fp, n);
		if (f == null) return HOLE;
		var self = arg(fp, n, 1);
		var r = kind == 1 ? newArr(len) : kind == 2 ? newArr(0) : null, to = 0;
		for (k in 0...len) {
			var all = kind == 5 || kind == 6;
			if (!all && !hasIdx(a, k)) continue;
			var v = getIdx(a, k);
			var out = W.of(callFn(f, self, [v, ofInt(k), a]));
			if (is(out, HOLE)) return HOLE;
			switch kind {
				case 1: Obj.setElem(r, k, out);
				case 2: if (truthy(out)) Obj.setElem(r, to++, v);
				case 3: if (truthy(out)) return TRUE;
				case 4: if (!truthy(out)) return FALSE;
				case 5: if (truthy(out)) return v.bits();
				case 6: if (truthy(out)) return ofInt(k).bits();
				case _:
			}
		}
		return switch kind {
			case 1:
				Obj.setLength(r, len);
				r.bits();
			case 2: r.bits();
			case 3: FALSE;
			case 4: TRUE;
			case 6: ofInt(-1).bits();
			case _: UNDEF;
		}
	}

	@:keep @:hxmc.export("jit2_array_forEach")
	static function arrayForEach(fp:Ptr, n:Int):I64 return iterate(fp, n, "forEach", 0);

	@:keep @:hxmc.export("jit2_array_map")
	static function arrayMap(fp:Ptr, n:Int):I64 return iterate(fp, n, "map", 1);

	@:keep @:hxmc.export("jit2_array_filter")
	static function arrayFilter(fp:Ptr, n:Int):I64 return iterate(fp, n, "filter", 2);

	@:keep @:hxmc.export("jit2_array_some")
	static function arraySome(fp:Ptr, n:Int):I64 return iterate(fp, n, "some", 3);

	@:keep @:hxmc.export("jit2_array_every")
	static function arrayEvery(fp:Ptr, n:Int):I64 return iterate(fp, n, "every", 4);

	@:keep @:hxmc.export("jit2_array_find")
	static function arrayFind(fp:Ptr, n:Int):I64 return iterate(fp, n, "find", 5);

	@:keep @:hxmc.export("jit2_array_findIndex")
	static function arrayFindIndex(fp:Ptr, n:Int):I64 return iterate(fp, n, "findIndex", 6);

	// reduce 23.1.3.24, reduceRight 23.1.3.25
	static function reduceW(fp:Ptr, n:Int, what:String, right:Bool):I64 {
		var a = thisArray(fp, what);
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		var f = callbackArg(fp, n);
		if (f == null) return HOLE;
		var k = right ? len - 1 : 0, step = right ? -1 : 1;
		var acc:W = null;
		if (n >= 2) acc = arg(fp, n, 1) else {
			while (k >= 0 && k < len && !hasIdx(a, k)) k += step;
			if (k < 0 || k >= len) return error("TypeError", "Reduce of empty array with no initial value");
			acc = getIdx(a, k);
			k += step;
		}
		while (k >= 0 && k < len) {
			if (hasIdx(a, k)) {
				var r = callFn(f, special(UNDEF), [acc, getIdx(a, k), ofInt(k), a]);
				if (r == (HOLE : I64)) return HOLE;
				acc = W.of(r);
			}
			k += step;
		}
		return acc.bits();
	}

	@:keep @:hxmc.export("jit2_array_reduce")
	static function arrayReduce(fp:Ptr, n:Int):I64 return reduceW(fp, n, "reduce", false);

	@:keep @:hxmc.export("jit2_array_reduceRight")
	static function arrayReduceRight(fp:Ptr, n:Int):I64 return reduceW(fp, n, "reduceRight", true);

	// 23.1.3.26 (holes stay holes, swapped)
	@:keep @:hxmc.export("jit2_array_reverse")
	static function arrayReverse(fp:Ptr, n:Int):I64 {
		var a = thisArray(fp, "reverse");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a), lo = 0;
		while (lo < len >> 1) {
			var hi = len - 1 - lo;
			var lh = hasIdx(a, lo), hh = hasIdx(a, hi);
			var lv = lh ? getIdx(a, lo) : null, hv = hh ? getIdx(a, hi) : null;
			setOrDelete(a, lo, hv);
			setOrDelete(a, hi, lv);
			lo++;
		}
		return a.bits();
	}

	// (Set, or DeletePropertyOrThrow where v is null: a hole)
	static function setOrDelete(a:W, k:Int, v:W) {
		if (v != null) Obj.setElem(a, k, v) else if (k < Obj.arrayLength(a)) Mem.setI64(Obj.elems(a).ptr(), k * 8, HOLE);
	}

	// 23.1.3.27
	@:keep @:hxmc.export("jit2_array_shift")
	static function arrayShift(fp:Ptr, n:Int):I64 {
		var a = thisArray(fp, "shift");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		if (len == 0) return UNDEF;
		var first = getIdx(a, 0);
		for (k in 1...len) setOrDelete(a, k - 1, hasIdx(a, k) ? getIdx(a, k) : null);
		Obj.setLength(a, len - 1);
		return first.bits();
	}

	// 23.1.3.35
	@:keep @:hxmc.export("jit2_array_unshift")
	static function arrayUnshift(fp:Ptr, n:Int):I64 {
		var a = thisArray(fp, "unshift");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		if (n > 0) {
			var k = len;
			while (k > 0) {
				setOrDelete(a, k + n - 1, hasIdx(a, k - 1) ? getIdx(a, k - 1) : null);
				k--;
			}
			for (j in 0...n) Obj.setElem(a, j, arg(fp, n, j));
		}
		Obj.setLength(a, len + n);
		return ofInt(len + n).bits();
	}

	// 23.1.3.31
	@:keep @:hxmc.export("jit2_array_splice")
	static function arraySplice(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "splice");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		var start = relIdx(fp, n, 0, len, 0);
		var del = n == 0 ? 0 : n == 1 ? len - start : intArg(fp, n, 1, 0);
		if (del < 0) del = 0;
		if (del > len - start) del = len - start;
		var items = n > 2 ? n - 2 : 0;
		var r = newArr(del);
		for (k in 0...del) if (hasIdx(a, start + k)) Obj.setElem(r, k, getIdx(a, start + k));
		Obj.setLength(r, del);
		if (items < del) {
			for (k in start...len - del) setOrDelete(a, k + items, hasIdx(a, k + del) ? getIdx(a, k + del) : null);
			Obj.setLength(a, len - del + items);
		} else if (items > del) {
			var k = len - del;
			while (k > start) {
				setOrDelete(a, k + items - 1, hasIdx(a, k + del - 1) ? getIdx(a, k + del - 1) : null);
				k--;
			}
		}
		for (j in 0...items) Obj.setElem(a, start + j, arg(fp, n, j + 2));
		Obj.setLength(a, len - del + items);
		return r.bits();
	}

	// 23.1.3.7
	@:keep @:hxmc.export("jit2_array_fill")
	static function arrayFill(fp:Ptr, n:Int):I64 {
		threw = false;
		var a = thisArray(fp, "fill");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a), v = arg(fp, n, 0);
		for (k in relIdx(fp, n, 1, len, 0)...relIdx(fp, n, 2, len, len)) Obj.setElem(a, k, v);
		return a.bits();
	}

	// 23.1.3.30 sort: the present values sorted by SortCompare (stably: a merge
	// sort), written back, the holes after them; a comparator's throw propagates
	@:keep @:hxmc.export("jit2_array_sort")
	static function arraySort(fp:Ptr, n:Int):I64 {
		var cmp = arg(fp, n, 0);
		if (!is(cmp, UNDEF) && !Obj.isFn(cmp)) return error("TypeError", "The comparison function must be either a function or undefined");
		var a = thisArray(fp, "sort");
		if (a == null) return HOLE;
		var len = Obj.arrayLength(a);
		var items:Array<W> = [];
		for (k in 0...len) if (hasIdx(a, k)) items.push(getIdx(a, k));
		var tmp = items.copy();
		if (!mergeSort(items, tmp, 0, items.length, cmp)) return HOLE;
		for (k in 0...items.length) Obj.setElem(a, k, items[k]);
		for (k in items.length...len) setOrDelete(a, k, null);
		return a.bits();
	}

	// SortCompare (23.1.3.30.2): -1, 0, 1, or 2 where the comparator threw
	static function sortCompare(x:W, y:W, cmp:W):Int {
		var xu = is(x, UNDEF), yu = is(y, UNDEF);
		if (xu && yu) return 0;
		if (xu) return 1;
		if (yu) return -1;
		if (!is(cmp, UNDEF)) {
			var r = W.of(callFn(cmp, special(UNDEF), [x, y]));
			if (is(r, HOLE)) return 2;
			var v = toNumber(r);
			if (threw) {
			threw = false;
			return 2;
		}
			return v < 0 ? -1 : v > 0 ? 1 : 0;
		}
		var xs = toStr(x);
		if (threw) {
			threw = false;
			return 2;
		}
		var ys = toStr(y);
		if (threw) {
			threw = false;
			return 2;
		}
		return codeUnitCompare(xs, ys);
	}

	// (IsLessThan of two strings: by code units, 7.2.13)
	static function codeUnitCompare(a:String, b:String):Int {
		var n = a.length < b.length ? a.length : b.length;
		for (i in 0...n) {
			var c = StringTools.fastCodeAt(a, i), d = StringTools.fastCodeAt(b, i);
			if (c != d) return c < d ? -1 : 1;
		}
		return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
	}

	// (false where the comparator threw)
	static function mergeSort(xs:Array<W>, tmp:Array<W>, lo:Int, hi:Int, cmp:W):Bool {
		if (hi - lo < 2) return true;
		var mid = (lo + hi) >> 1;
		if (!mergeSort(xs, tmp, lo, mid, cmp) || !mergeSort(xs, tmp, mid, hi, cmp)) return false;
		var i = lo, j = mid, k = lo;
		while (i < mid && j < hi) {
			var c = sortCompare(xs[j], xs[i], cmp);
			if (c == 2) return false;
			// (the right one first only where strictly less: stable)
			if (c < 0) tmp[k++] = xs[j++] else tmp[k++] = xs[i++];
		}
		while (i < mid) tmp[k++] = xs[i++];
		while (j < hi) tmp[k++] = xs[j++];
		for (m in lo...hi) xs[m] = tmp[m];
		return true;
	}

	// 22.1.3.23 split (a string separator; no RegExp, no Symbol.split)
	@:keep @:hxmc.export("jit2_string_split")
	static function stringSplit(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp);
		if (threw) return passOn(HOLE);
		var sepW = arg(fp, n, 0), limW = arg(fp, n, 1);
		var lim = is(limW, UNDEF) ? 4294967295.0 : (toUint32(toNumber(limW)) : Float);
		var sep = is(sepW, UNDEF) ? null : toStr(sepW);
		if (threw) return passOn(HOLE);
		var r = newArr(0), i = 0;
		if (lim == 0) return r.bits();
		if (sep == null) {
			Obj.setElem(r, 0, W.str(s));
			return r.bits();
		}
		if (s.length == 0) {
			if (sep.length != 0) Obj.setElem(r, 0, W.str(s));
			return r.bits();
		}
		if (sep.length == 0) {
			for (k in 0...s.length) {
				if (i >= lim) break;
				Obj.setElem(r, i++, W.str(s.charAt(k)));
			}
			return r.bits();
		}
		var p = 0, q = s.indexOf(sep, 0);
		while (q >= 0) {
			Obj.setElem(r, i++, W.str(s.substring(p, q)));
			if (i >= lim) return r.bits();
			p = q + sep.length;
			q = s.indexOf(sep, p);
		}
		Obj.setElem(r, i, W.str(s.substring(p)));
		return r.bits();
	}

	static function toUint32(f:Float):Int return toInt32(f);

	// B.2.2.1 substr
	@:keep @:hxmc.export("jit2_string_substr")
	static function stringSubstr(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), len = s.length;
		var start = relIdx(fp, n, 0, len, 0);
		var l = is(arg(fp, n, 1), UNDEF) ? len : intArg(fp, n, 1, 0);
		var end = l < 0 ? start : (l > len - start ? len : start + l);
		return passOn(W.str(start < end ? s.substring(start, end) : "").bits());
	}

	// trim 22.1.3.32, trimStart, trimEnd (WhiteSpace and LineTerminator)
	static function trimW(fp:Ptr, start:Bool, end:Bool):I64 {
		var s = thisStr(fp), a = 0, b = s.length;
		if (start) while (a < b && strSpace(StringTools.fastCodeAt(s, a))) a++;
		if (end) while (b > a && strSpace(StringTools.fastCodeAt(s, b - 1))) b--;
		return passOn(W.str(s.substring(a, b)).bits());
	}

	@:keep @:hxmc.export("jit2_string_trim")
	static function stringTrim(fp:Ptr, n:Int):I64 return trimW(fp, true, true);

	@:keep @:hxmc.export("jit2_string_trimStart")
	static function stringTrimStart(fp:Ptr, n:Int):I64 return trimW(fp, true, false);

	@:keep @:hxmc.export("jit2_string_trimEnd")
	static function stringTrimEnd(fp:Ptr, n:Int):I64 return trimW(fp, false, true);

	// 22.1.3.11
	@:keep @:hxmc.export("jit2_string_lastIndexOf")
	static function stringLastIndexOf(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), t = toStr(arg(fp, n, 0));
		var p = toNumber(arg(fp, n, 1));
		var pos = p != p ? s.length : p < 0 ? 0 : p > s.length ? s.length : Std.int(p);
		var k = pos < s.length - t.length ? pos : s.length - t.length;
		while (k >= 0) {
			if (s.substr(k, t.length) == t) return passOn(ofInt(k).bits());
			k--;
		}
		return passOn(ofInt(-1).bits());
	}

	// includes 22.1.3.8, startsWith 22.1.3.24, endsWith 22.1.3.7 (no RegExp)
	@:keep @:hxmc.export("jit2_string_includes")
	static function stringIncludes(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp);
		return passOn(ofBool(s.indexOf(toStr(arg(fp, n, 0)), relIdx(fp, n, 1, s.length, 0) < 0 ? 0 : clampPos(fp, n, 1, s.length, 0)) >= 0).bits());
	}

	// (a position: ToIntegerOrInfinity clamped to [0, len])
	static function clampPos(fp:Ptr, n:Int, i:Int, len:Int, d:Int):Int {
		var r = intArg(fp, n, i, d);
		return r < 0 ? 0 : r > len ? len : r;
	}

	@:keep @:hxmc.export("jit2_string_startsWith")
	static function stringStartsWith(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), t = toStr(arg(fp, n, 0)), p = clampPos(fp, n, 1, s.length, 0);
		return passOn(ofBool(p + t.length <= s.length && s.substr(p, t.length) == t).bits());
	}

	@:keep @:hxmc.export("jit2_string_endsWith")
	static function stringEndsWith(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), t = toStr(arg(fp, n, 0)), e = clampPos(fp, n, 1, s.length, s.length);
		return passOn(ofBool(e - t.length >= 0 && s.substr(e - t.length, t.length) == t).bits());
	}

	// 22.1.3.18
	@:keep @:hxmc.export("jit2_string_repeat")
	static function stringRepeat(fp:Ptr, n:Int):I64 {
		var s = thisStr(fp), c = toNumber(arg(fp, n, 0));
		if (c != c) c = 0;
		if (c < 0 || c == Math.POSITIVE_INFINITY) return error("RangeError", "Invalid count value: " + toStr(arg(fp, n, 0)));
		var k = Std.int(c);
		if (s.length * (k : Float) >= 536870888) return error("RangeError", "Invalid string length");
		var b = new StringBuf();
		for (_ in 0...k) b.add(s);
		return passOn(W.str(b.toString()).bits());
	}

	// padStart 22.1.3.17, padEnd 22.1.3.16 (StringPad)
	static function padW(fp:Ptr, n:Int, start:Bool):I64 {
		var s = thisStr(fp), max = intArg(fp, n, 0, 0);
		if (max <= s.length) return passOn(W.str(s).bits());
		var fill = is(arg(fp, n, 1), UNDEF) ? " " : toStr(arg(fp, n, 1));
		if (fill.length == 0) return passOn(W.str(s).bits());
		var b = new StringBuf(), need = max - s.length;
		while (need >= fill.length) {
			b.add(fill);
			need -= fill.length;
		}
		b.add(fill.substring(0, need));
		return passOn(W.str(start ? b.toString() + s : s + b.toString()).bits());
	}

	@:keep @:hxmc.export("jit2_string_padStart")
	static function stringPadStart(fp:Ptr, n:Int):I64 return padW(fp, n, true);

	@:keep @:hxmc.export("jit2_string_padEnd")
	static function stringPadEnd(fp:Ptr, n:Int):I64 return padW(fp, n, false);

	// 22.1.3.5
	@:keep @:hxmc.export("jit2_string_concat")
	static function stringConcat(fp:Ptr, n:Int):I64 {
		var b = new StringBuf();
		b.add(thisStr(fp));
		for (i in 0...n) b.add(toStr(arg(fp, n, i)));
		return passOn(W.str(b.toString()).bits());
	}

	// 21.3.2.19 imul, 21.3.2.29 sign
	@:keep @:hxmc.export("jit2_math_imul")
	static function mathImul(fp:Ptr, n:Int):I64 {
		var a = toInt32(toNumber(arg(fp, n, 0))), b = toInt32(toNumber(arg(fp, n, 1)));
		return passOn(ofInt(((a : I64) * (b : I64)).toInt()).bits());
	}

	@:keep @:hxmc.export("jit2_math_sign")
	static function mathSign(fp:Ptr, n:Int):I64 {
		var x = toNumber(arg(fp, n, 0));
		return passOn((x != x || x == 0 ? ofNum(x) : ofInt(x > 0 ? 1 : -1)).bits());
	}

	// ---- JSON (25.5)

	// EnumerableOwnProperties(o, key): Object.keys's order
	static function enumerableOwnKeys(o:W):Array<String> {
		var r:Array<String> = [];
		if (isArray(o)) for (k in 0...Obj.arrayLength(o)) if (Mem.getI64(Obj.elems(o).ptr(), k * 8) != (HOLE : I64)) r.push(Std.string(k));
		if (Obj.isFn(o)) Obj.ensurePrototype(o);
		var s = Obj.shapeOf(o), ints:Array<Int> = [], strs:Array<Int> = [];
		for (j in 0...s.keys.length) if (s.enumerable(j)) (arrayIndex(s.keys[j]) >= 0 ? ints : strs).push(j);
		ints.sort((a, b) -> arrayIndex(s.keys[a]) < arrayIndex(s.keys[b]) ? -1 : 1);
		for (j in ints) r.push(s.keys[j]);
		for (j in strs) r.push(s.keys[j]);
		return r;
	}

	// Get(o, key) of a string key, an array's elements by index
	static function getKey(o:W, key:String):W {
		if (isArray(o)) {
			var i = arrayIndex(key);
			if (i >= 0 && i < 2147483647) return getIdx(o, Std.int(i));
		}
		return Obj.getProp(o, key);
	}

	// 25.5.1 JSON.parse(text [, reviver])
	@:keep @:hxmc.export("jit2_json_parse")
	static function jsonParse(fp:Ptr, n:Int):I64 {
		var text = toStr(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		var reviver = arg(fp, n, 1);
		var p = new JsonParser(text);
		var v = p.value();
		if (v == null) return HOLE;
		p.space();
		if (p.at < text.length) return p.fail();
		if (!Obj.isFn(reviver)) return v.bits();
		var root = Obj.newPlain();
		Obj.setProp(root, "", v);
		return internalize(root, "", reviver);
	}

	// 25.5.1.1 InternalizeJSONProperty(holder, name, reviver): HOLE where it threw
	static function internalize(holder:W, name:String, reviver:W):I64 {
		var v = getKey(holder, name);
		if (Obj.isObj(v)) {
			if (isArray(v)) {
				for (i in 0...Obj.arrayLength(v)) {
					var e = W.of(internalize(v, Std.string(i), reviver));
					if (is(e, HOLE)) return HOLE;
					// (undefined: the element deleted, a hole)
					Obj.setElem(v, i, is(e, UNDEF) ? special(HOLE) : e);
				}
			} else for (k in enumerableOwnKeys(v)) {
				var e = W.of(internalize(v, k, reviver));
				if (is(e, HOLE)) return HOLE;
				if (is(e, UNDEF)) return error("TypeError", "jit2: a JSON.parse reviver deleting a property is not supported");
				Obj.setProp(v, k, e);
			}
		}
		return callFn(reviver, holder, [W.str(name), v]);
	}

	// 25.5.2 JSON.stringify(value [, replacer [, space]])
	@:keep @:hxmc.export("jit2_json_stringify")
	static function jsonStringify(fp:Ptr, n:Int):I64 {
		var value = arg(fp, n, 0), replacer = arg(fp, n, 1), space = arg(fp, n, 2);
		var st = new JsonState();
		if (Obj.isFn(replacer)) st.replacer = replacer;
		else if (isArray(replacer)) {
			var list:Array<String> = [], seen = new Map<String, Bool>();
			for (i in 0...Obj.arrayLength(replacer)) {
				var v = getIdx(replacer, i);
				var item:String = isStr(v) ? v.dyn() : isNum(v) ? toStr(v) : null;
				if (item != null && !seen.exists(item)) {
					seen.set(item, true);
					list.push(item);
				}
			}
			st.props = list;
		}
		if (isNum(space)) {
			var k = Math.min(10, Math.ffloor(toNum(space)));
			st.gap = "";
			for (_ in 0...(k >= 1 ? Std.int(k) : 0)) st.gap += " ";
		} else if (isStr(space)) {
			var g:String = space.dyn();
			st.gap = g.length > 10 ? g.substr(0, 10) : g;
		}
		var wrapper = Obj.newPlain();
		Obj.setProp(wrapper, "", value);
		var r = serializeProperty(st, "", wrapper);
		if (st.threw) return HOLE;
		return r == null ? UNDEF : W.str(r).bits();
	}

	// 25.5.2.2 SerializeJSONProperty: null for undefined; st.threw where it threw
	static function serializeProperty(st:JsonState, key:String, holder:W):Null<String> {
		var v = getKey(holder, key);
		if (Obj.isObj(v)) {
			var tj = Obj.getProp(v, "toJSON");
			if (Obj.isFn(tj)) {
				v = W.of(callFn(tj, v, [W.str(key)]));
				if (is(v, HOLE)) return st.fail();
			}
		}
		if (st.replacer != null) {
			v = W.of(callFn(st.replacer, holder, [W.str(key), v]));
			if (is(v, HOLE)) return st.fail();
		}
		if (is(v, NULL)) return "null";
		if (is(v, TRUE)) return "true";
		if (is(v, FALSE)) return "false";
		if (isStr(v)) return quoteJson(v.dyn());
		if (isNum(v)) return Math.isFinite(toNum(v)) ? toStr(v) : "null";
		if (Obj.isObj(v) && !Obj.isFn(v)) return isArray(v) ? serializeArray(st, v) : serializeObject(st, v);
		return null;
	}

	// 25.5.2.3 QuoteJSONString
	static function quoteJson(s:String):String {
		var b = new StringBuf();
		b.addChar(34);
		var i = 0, n = s.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(s, i);
			switch c {
				case 8: b.add("\\b");
				case 9: b.add("\\t");
				case 10: b.add("\\n");
				case 12: b.add("\\f");
				case 13: b.add("\\r");
				case 34: b.add("\\\"");
				case 92: b.add("\\\\");
				default:
					var lead = c >= 0xD800 && c <= 0xDBFF, trail = c >= 0xDC00 && c <= 0xDFFF;
					if (lead && i + 1 < n) {
						var d = StringTools.fastCodeAt(s, i + 1);
						if (d >= 0xDC00 && d <= 0xDFFF) {
							b.add(s.substr(i, 2));
							i += 2;
							continue;
						}
					}
					if (c < 0x20 || lead || trail) b.add("\\u" + StringTools.hex(c, 4).toLowerCase());
					else b.add(s.charAt(i));
			}
			i++;
		}
		b.addChar(34);
		return b.toString();
	}

	// 25.5.2.5 SerializeJSONObject
	static function serializeObject(st:JsonState, v:W):Null<String> {
		if (!st.enter(v)) return null;
		var stepback = st.indent;
		st.indent += st.gap;
		var keys = st.props != null ? st.props : enumerableOwnKeys(v);
		var parts:Array<String> = [];
		for (k in keys) {
			var sp = serializeProperty(st, k, v);
			if (st.threw) return null;
			if (sp != null) parts.push(quoteJson(k) + ":" + (st.gap != "" ? " " : "") + sp);
		}
		var r = parts.length == 0 ? "{}" : st.gap == "" ? "{" + parts.join(",") + "}"
			: "{\n" + st.indent + parts.join(",\n" + st.indent) + "\n" + stepback + "}";
		st.leave(stepback);
		return r;
	}

	// 25.5.2.6 SerializeJSONArray
	static function serializeArray(st:JsonState, v:W):Null<String> {
		if (!st.enter(v)) return null;
		var stepback = st.indent;
		st.indent += st.gap;
		var parts:Array<String> = [];
		for (i in 0...Obj.arrayLength(v)) {
			var sp = serializeProperty(st, Std.string(i), v);
			if (st.threw) return null;
			parts.push(sp == null ? "null" : sp);
		}
		var r = parts.length == 0 ? "[]" : st.gap == "" ? "[" + parts.join(",") + "]"
			: "[\n" + st.indent + parts.join(",\n" + st.indent) + "\n" + stepback + "]";
		st.leave(stepback);
		return r;
	}

	// 19.2.2 isFinite(number), 19.2.3 isNaN(number): of ToNumber(number)
	@:keep @:hxmc.export("jit2_is_finite")
	static function isFiniteW(fp:Ptr, n:Int):I64 {
		var v = toNumber(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		return Math.isFinite(v) ? TRUE : FALSE;
	}

	@:keep @:hxmc.export("jit2_is_nan")
	static function isNaNW(fp:Ptr, n:Int):I64 {
		var v = toNumber(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		return Math.isNaN(v) ? TRUE : FALSE;
	}

	// 19.2.4 parseFloat: the longest prefix that is a StrDecimalLiteral, as StringToNumber has it
	@:keep @:hxmc.export("jit2_parse_float")
	static function parseFloatW(fp:Ptr, n:Int):I64 {
		var s = toStr(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		var i = 0, len = s.length;
		while (i < len && strSpace(StringTools.fastCodeAt(s, i))) i++;
		var j = i;
		if (j < len && (StringTools.fastCodeAt(s, j) == 43 || StringTools.fastCodeAt(s, j) == 45)) j++;
		if (s.substr(j, 8) == "Infinity") return ofNum(stringToNumber(s.substring(i, j + 8))).bits();
		var digits = 0, k = j;
		while (k < len && isDigitC(StringTools.fastCodeAt(s, k))) { k++; digits++; }
		if (k < len && StringTools.fastCodeAt(s, k) == 46) {
			var m = k + 1, frac = 0;
			while (m < len && isDigitC(StringTools.fastCodeAt(s, m))) { m++; frac++; }
			// (a point alone after digits belongs to the literal; without digits on either side it does not)
			if (digits > 0 || frac > 0) { k = m; digits += frac; }
		}
		if (digits == 0) return NAN_WORD;
		if (k < len && (StringTools.fastCodeAt(s, k) | 32) == 101) {
			var m = k + 1;
			if (m < len && (StringTools.fastCodeAt(s, m) == 43 || StringTools.fastCodeAt(s, m) == 45)) m++;
			var e = m;
			while (m < len && isDigitC(StringTools.fastCodeAt(s, m))) m++;
			if (m > e) k = m;
		}
		return ofNum(stringToNumber(s.substring(i, k))).bits();
	}

	static inline function isDigitC(c:Int):Bool return c >= 48 && c <= 57;

	// (a digit's value in radixes to 36, else 99)
	static function digitValue(c:Int):Int
		return c >= 48 && c <= 57 ? c - 48 : (c | 32) >= 97 && (c | 32) <= 122 ? (c | 32) - 87 : 99;

	// 19.2.5 parseInt (radix 10 and powers of two exact; others, which the spec
	// lets an implementation approximate, by doubles)
	@:keep @:hxmc.export("jit2_parse_int")
	static function parseIntW(fp:Ptr, n:Int):I64 {
		var s = toStr(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		var r = toInt32(toNumber(arg(fp, n, 1)));
		if (threw) return passOn(HOLE);
		var i = 0, len = s.length;
		while (i < len && strSpace(StringTools.fastCodeAt(s, i))) i++;
		var neg = false;
		if (i < len && (StringTools.fastCodeAt(s, i) == 43 || StringTools.fastCodeAt(s, i) == 45)) {
			neg = StringTools.fastCodeAt(s, i) == 45;
			i++;
		}
		var strip = true;
		if (r != 0) {
			if (r < 2 || r > 36) return NAN_WORD;
			if (r != 16) strip = false;
		} else r = 10;
		if (strip && i + 1 < len && StringTools.fastCodeAt(s, i) == 48 && (StringTools.fastCodeAt(s, i + 1) | 32) == 120) {
			i += 2;
			r = 16;
		}
		var j = i;
		while (j < len && digitValue(StringTools.fastCodeAt(s, j)) < r) j++;
		if (j == i) return NAN_WORD;
		var v:Float;
		if (r == 10) v = stringToNumber(s.substring(i, j));
		else if (r == 2 || r == 4 || r == 8 || r == 16 || r == 32) v = radixValue(s, i, j, r == 2 ? 1 : r == 4 ? 2 : r == 8 ? 3 : r == 16 ? 4 : 5);
		else {
			v = 0;
			for (k in i...j) v = v * r + digitValue(StringTools.fastCodeAt(s, k));
		}
		return ofNum(neg ? -v : v).bits();
	}

	// ---- Number.prototype (21.1.3), Object.create and Object.keys (20.1.2), String
	// replace, replaceAll and case mapping (22.1.3), Math.tan

	public static var numberProto:W;

	// thisNumberValue (21.1.3): a number, else a TypeError (NaN returned with threw set)
	static function thisNumber(fp:Ptr, what:String):Float {
		var t = thisW(fp);
		if (isNum(t)) return toNum(t);
		error("TypeError", "Number.prototype." + what + " requires that 'this' be a Number");
		threw = true;
		return 0;
	}

	@:keep @:hxmc.export("jit2_number")
	static function numberCtor(fp:Ptr, n:Int):I64 return n == 0 ? ofInt(0).bits() : ofNumB(toNumber(arg(fp, n, 0)));

	// 21.1.3.6 (a radix other than 10: helder's digits, shared: helder.js.Numbers)
	@:keep @:hxmc.export("jit2_number_toString")
	static function numberToString(fp:Ptr, n:Int):I64 {
		var x = thisNumber(fp, "toString");
		if (threw) return passOn(HOLE);
		var rw = arg(fp, n, 0);
		var r = is(rw, UNDEF) ? 10 : intArg(fp, n, 0, 10);
		if (threw) return passOn(HOLE);
		if (r < 2 || r > 36) return error("RangeError", "toString() radix must be between 2 and 36");
		if (r == 10 || x != x || x == Math.POSITIVE_INFINITY || x == Math.NEGATIVE_INFINITY) return W.str(toStr(ofNum(x))).bits();
		return W.str(helder.js.Numbers.radixText(x, r)).bits();
	}

	// 21.1.3.3 toFixed: n with n / 10^f - x closest to zero, the larger of two
	@:keep @:hxmc.export("jit2_number_toFixed")
	static function numberToFixed(fp:Ptr, n:Int):I64 {
		var x = thisNumber(fp, "toFixed");
		if (threw) return passOn(HOLE);
		var fw = toNumber(arg(fp, n, 0));
		if (threw) return passOn(HOLE);
		if (fw != fw) fw = 0;
		if (fw == Math.POSITIVE_INFINITY || fw == Math.NEGATIVE_INFINITY || fw < 0 || fw >= 101) return error("RangeError", "toFixed() digits argument must be between 0 and 100");
		return W.str(helder.js.Numbers.fixedText(x, Std.int(fw))).bits();
	}

	// (ToIntegerOrInfinity of argument i)
	static function intOrInf(fp:Ptr, n:Int, i:Int):Float {
		var v = toNumber(arg(fp, n, i));
		return v != v ? 0 : v < 0 ? Math.fceil(v) : Math.ffloor(v);
	}

	// 21.1.3.2 toExponential (the text: helder.js.Numbers, shared)
	@:keep @:hxmc.export("jit2_number_toExponential")
	static function numberToExponential(fp:Ptr, n:Int):I64 {
		var x = thisNumber(fp, "toExponential");
		if (threw) return passOn(HOLE);
		var f = intOrInf(fp, n, 0);
		if (threw) return passOn(HOLE);
		if (x != x || x == Math.POSITIVE_INFINITY || x == Math.NEGATIVE_INFINITY) return W.str(toStr(ofNum(x))).bits();
		if (f < 0 || f > 100) return error("RangeError", "toExponential() argument must be between 0 and 100");
		return W.str(helder.js.Numbers.exponentialText(x, is(arg(fp, n, 0), UNDEF) ? -1 : Std.int(f))).bits();
	}

	// 21.1.3.5 toPrecision
	@:keep @:hxmc.export("jit2_number_toPrecision")
	static function numberToPrecision(fp:Ptr, n:Int):I64 {
		var x = thisNumber(fp, "toPrecision");
		if (threw) return passOn(HOLE);
		if (is(arg(fp, n, 0), UNDEF)) return W.str(toStr(ofNum(x))).bits();
		var p = intOrInf(fp, n, 0);
		if (threw) return passOn(HOLE);
		if (x != x || x == Math.POSITIVE_INFINITY || x == Math.NEGATIVE_INFINITY) return W.str(toStr(ofNum(x))).bits();
		if (p < 1 || p > 100) return error("RangeError", "toPrecision() argument must be between 1 and 100");
		return W.str(helder.js.Numbers.precisionText(x, Std.int(p))).bits();
	}

	@:keep @:hxmc.export("jit2_math_tan") static function mTan(fp:Ptr, n:Int):I64 return ofNumB(Math.tan(n0(fp, n)));

	// 20.1.2.2 (no property descriptors yet: a second argument is rejected)
	@:keep @:hxmc.export("jit2_object_create")
	static function objectCreate(fp:Ptr, n:Int):I64 {
		var p = arg(fp, n, 0);
		if (!Obj.isObj(p) && !is(p, NULL)) return error("TypeError", "Object prototype may only be an Object or null: " + toStr(p));
		if (!is(arg(fp, n, 1), UNDEF)) return error("TypeError", "jit2: Object.create with property descriptors is not supported");
		return Obj.newWithProto(p).bits();
	}

	// 20.1.2.18 Object.keys: own enumerable string keys, array indices ascending
	// first, then the others in creation order. jit2 keeps no attributes, so the
	// objects that may hold a non-enumerable own property (functions, prototypes,
	// one with an own constructor, errors) are rejected, not guessed at
	// 20.1.3.2 Object.prototype.hasOwnProperty(V)
	@:keep @:hxmc.export("jit2_object_hasOwnProperty")
	static function hasOwnProperty(fp:Ptr, n:Int):I64 {
		var o = thisW(fp), k = toStr(arg(fp, n, 0));
		if (threw) {
			threw = false;
			return HOLE;
		}
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		if (isStr(o)) {
			var str:String = o.dyn();
			var i = keyIndex(k);
			return k == "length" || i >= 0 && i < str.length ? TRUE : FALSE;
		}
		if (!Obj.isObj(o)) return FALSE;
		if (Obj.isFn(o)) {
			// (a function's name and length are no slots here)
			if (k == "name" || k == "length") return error("TypeError", "jit2: hasOwnProperty of a function's name or length is not supported");
			if (k == "prototype") Obj.ensurePrototype(o);
		}
		if (isArray(o)) {
			if (k == "length") return TRUE;
			var i = keyIndex(k);
			if (i >= 0) return i < Obj.arrayLength(o) && Mem.getI64(Obj.elems(o).ptr(), Std.int(i) * 8) != (HOLE : I64) ? TRUE : FALSE;
		}
		return Obj.shapeOf(o).index.exists(k) ? TRUE : FALSE;
	}

	// GetV (7.3.3): a primitive's property from its prototype (no wrapper object)
	static function getV(v:W, k:String):W return Obj.isObj(v) ? Obj.getProp(v, k) : primitiveGet(v, k);

	// (@@toStringTag of the built-ins that have one: Lib.init's)
	static var tagRoots:Array<Int> = [];
	static var tagNames:Array<String> = [];

	// 20.1.3.6 Object.prototype.toString. ToObject of a primitive is a wrapper
	// with [[StringData]], [[NumberData]] or [[BooleanData]], which jit2 does
	// not make: its builtinTag from the primitive. Arguments objects are
	// arrays in jit2, so they are "Array", not "Arguments"; jit2 has no Date
	// or RegExp objects
	@:keep @:hxmc.export("jit2_object_toString")
	static function objectToString(fp:Ptr, n:Int):I64 {
		var o = thisW(fp);
		if (is(o, UNDEF)) return W.str("[object Undefined]").bits();
		if (is(o, NULL)) return W.str("[object Null]").bits();
		var builtinTag = isStr(o) ? "String" : isNum(o) ? "Number" : is(o, TRUE) || is(o, FALSE) ? "Boolean"
			: isArray(o) ? "Array" : Obj.isFn(o) ? "Function" : Obj.isObj(o) && Obj.shapeOf(o).errorData ? "Error" : "Object";
		// (Get(O, @@toStringTag): along the prototype chain; a primitive's
		// prototypes have none)
		var tag = builtinTag, h = o;
		while (Obj.isObj(h) && tag == builtinTag) {
			for (i in 0...tagRoots.length) if (Mem.getI64(rootAddr(tagRoots[i]), 0) == h.bits()) {
				tag = tagNames[i];
				break;
			}
			h = Obj.shapeOf(h).proto;
		}
		return W.str("[object " + tag + "]").bits();
	}

	// 20.1.3.7 Object.prototype.valueOf: ToObject(this value). A primitive's
	// is a wrapper object, which jit2 does not make: rejected
	@:keep @:hxmc.export("jit2_object_valueOf")
	static function objectValueOf(fp:Ptr, n:Int):I64 {
		var o = thisW(fp);
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		if (!Obj.isObj(o)) return error("TypeError", "jit2: Object.prototype.valueOf of a primitive (a wrapper object) is not supported");
		return o.bits();
	}

	// 20.1.3.3 Object.prototype.isPrototypeOf(V)
	@:keep @:hxmc.export("jit2_object_isPrototypeOf")
	static function isPrototypeOf(fp:Ptr, n:Int):I64 {
		var v = arg(fp, n, 0), o = thisW(fp);
		if (!Obj.isObj(v)) return FALSE;
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		// (a primitive's ToObject is a new object, no object's prototype)
		if (!Obj.isObj(o)) return FALSE;
		var p = Obj.shapeOf(v).proto;
		while (Obj.isObj(p)) {
			if (p.bits() == o.bits()) return TRUE;
			p = Obj.shapeOf(p).proto;
		}
		return FALSE;
	}

	// 20.1.3.4 Object.prototype.propertyIsEnumerable(V): the own property's
	// [[Enumerable]]
	@:keep @:hxmc.export("jit2_object_propertyIsEnumerable")
	static function propertyIsEnumerable(fp:Ptr, n:Int):I64 {
		var k = toStr(arg(fp, n, 0));
		if (threw) {
			threw = false;
			return HOLE;
		}
		var o = thisW(fp);
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		if (isStr(o)) {
			// (a String object's: its indices enumerable, its length not, 10.4.3)
			var str:String = o.dyn();
			var i = keyIndex(k);
			return i >= 0 && i < str.length ? TRUE : FALSE;
		}
		if (!Obj.isObj(o)) return FALSE;
		if (Obj.isFn(o) && (k == "name" || k == "length"))
			return error("TypeError", "jit2: propertyIsEnumerable of a function's name or length is not supported");
		if (isArray(o)) {
			if (k == "length") return FALSE;
			var i = keyIndex(k);
			if (i >= 0) return i < Obj.arrayLength(o) && Mem.getI64(Obj.elems(o).ptr(), Std.int(i) * 8) != (HOLE : I64) ? TRUE : FALSE;
		}
		var s = Obj.shapeOf(o), j = s.index.get(k);
		return j != null && s.enumerable(j) ? TRUE : FALSE;
	}

	// 20.1.3.5 Object.prototype.toLocaleString: Invoke(this value, "toString")
	@:keep @:hxmc.export("jit2_object_toLocaleString")
	static function objectToLocaleString(fp:Ptr, n:Int):I64 {
		var o = thisW(fp);
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		var f = getV(o, "toString");
		if (!Obj.isFn(f)) return error("TypeError", "toString is not a function");
		return callFn(f, o, []);
	}

	// 23.1.3.36 Array.prototype.toString: this.join(), else
	// Object.prototype.toString's
	@:keep @:hxmc.export("jit2_array_toString")
	static function arrayToString(fp:Ptr, n:Int):I64 {
		var a = thisW(fp);
		if (is(a, UNDEF) || is(a, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		var f = getV(a, "join");
		if (!Obj.isFn(f)) return objectToString(fp, n);
		return callFn(f, a, []);
	}

	// (23.1.3.32 Array.prototype.toLocaleString needs each element's
	// toLocaleString, Number.prototype's (ECMA-402) among them: not supported)
	@:keep @:hxmc.export("jit2_array_toLocaleString")
	static function arrayToLocaleString(fp:Ptr, n:Int):I64
		return error("TypeError", "jit2: Array.prototype.toLocaleString is not supported");

	// (21.1.3.4 Number.prototype.toLocaleString: locale-dependent (ECMA-402),
	// not supported)
	@:keep @:hxmc.export("jit2_number_toLocaleString")
	static function numberToLocaleString(fp:Ptr, n:Int):I64
		return error("TypeError", "jit2: Number.prototype.toLocaleString is not supported");

	// 21.1.3.7 Number.prototype.valueOf: thisNumberValue
	@:keep @:hxmc.export("jit2_number_valueOf")
	static function numberValueOf(fp:Ptr, n:Int):I64 {
		var t = thisW(fp);
		if (isNum(t)) return t.bits();
		return error("TypeError", "Number.prototype.valueOf requires that 'this' be a Number");
	}

	// 22.1.3.32 String.prototype.toString and 22.1.3.35 valueOf: thisStringValue
	@:keep @:hxmc.export("jit2_string_toString")
	static function stringToString(fp:Ptr, n:Int):I64 {
		var t = thisW(fp);
		if (isStr(t)) return t.bits();
		return error("TypeError", "String.prototype.toString requires that 'this' be a String");
	}

	@:keep @:hxmc.export("jit2_string_valueOf")
	static function stringValueOf(fp:Ptr, n:Int):I64 {
		var t = thisW(fp);
		if (isStr(t)) return t.bits();
		return error("TypeError", "String.prototype.valueOf requires that 'this' be a String");
	}

	// 20.2.3.5 Function.prototype.toString: an ECMAScript function's source
	// text; a built-in's, or one whose text is not at hand, the NativeFunction
	// form
	@:keep @:hxmc.export("jit2_function_toString")
	static function functionToString(fp:Ptr, n:Int):I64 {
		var f = thisW(fp);
		if (!Obj.isFn(f)) return error("TypeError", "Function.prototype.toString requires that 'this' be a Function");
		var fi = Mem.getI32(f.ptr(), Obj.W_FN * 8);
		var text = fi >= 0 && fi < Jit.Fn.all.length ? Jit.Fn.all[fi].code.sourceText() : null;
		return W.str(text != null ? text : "function () { [native code] }").bits();
	}

	// 20.5.3.4 Error.prototype.toString
	@:keep @:hxmc.export("jit2_error_toString")
	static function errorToString(fp:Ptr, n:Int):I64 {
		var o = thisW(fp);
		if (!Obj.isObj(o)) return error("TypeError", "Error.prototype.toString requires that 'this' be an Object");
		var nm = Obj.getProp(o, "name");
		var name = is(nm, UNDEF) ? "Error" : toStr(nm);
		if (threw) {
			threw = false;
			return HOLE;
		}
		var m = Obj.getProp(o, "message");
		var msg = is(m, UNDEF) ? "" : toStr(m);
		if (threw) {
			threw = false;
			return HOLE;
		}
		return W.str(name == "" ? msg : msg == "" ? name : name + ": " + msg).bits();
	}

	@:keep @:hxmc.export("jit2_object_keys")
	static function objectKeys(fp:Ptr, n:Int):I64 {
		var o = arg(fp, n, 0);
		if (is(o, UNDEF) || is(o, NULL)) return error("TypeError", "Cannot convert undefined or null to object");
		var r = newArr(0), i = 0;
		if (isStr(o)) {
			var str:String = o.dyn();
			for (k in 0...str.length) Obj.setElem(r, k, W.str(Std.string(k)));
			return r.bits();
		}
		if (!Obj.isObj(o)) return r.bits();
		if (Obj.isFn(o)) Obj.ensurePrototype(o);
		var s = Obj.shapeOf(o);
		if (isArray(o)) for (k in 0...Obj.arrayLength(o)) if (Mem.getI64(Obj.elems(o).ptr(), k * 8) != (HOLE : I64)) Obj.setElem(r, i++, W.str(Std.string(k)));
		var idx:Array<Float> = [], names:Array<String> = [];
		for (j in 0...s.keys.length) {
			var k = s.keys[j];
			if (!s.enumerable(j)) continue;
			var v = Std.parseFloat(k);
			if (k.length > 0 && v == Math.ffloor(v) && v >= 0 && v < 4294967295.0 && toStr(ofNum(v)) == k) idx.push(v) else names.push(k);
		}
		idx.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		for (v in idx) Obj.setElem(r, i++, W.str(toStr(ofNum(v))));
		for (k in names) Obj.setElem(r, i++, W.str(k));
		return r.bits();
	}

	static function isError(o:W):Bool {
		var e = errorProtos.get("Error"), p = Obj.shapeOf(o).proto;
		while (Obj.isObj(p)) {
			if (p.bits() == e.bits()) return true;
			p = Obj.shapeOf(p).proto;
		}
		return false;
	}

	// GetSubstitution (22.1.3.19.1) for a string pattern: no captures, so $n and $< stay as written
	static function substitution(matched:String, str:String, pos:Int, rep:String):String {
		var b = new StringBuf(), k = 0;
		while (k < rep.length) {
			var c = StringTools.fastCodeAt(rep, k);
			if (c == 36 && k + 1 < rep.length) {
				var d = StringTools.fastCodeAt(rep, k + 1);
				if (d == 36) { b.add("$"); k += 2; continue; }
				if (d == 38) { b.add(matched); k += 2; continue; }
				if (d == 96) { b.add(str.substring(0, pos)); k += 2; continue; }
				if (d == 39) { b.add(str.substring(pos + matched.length)); k += 2; continue; }
			}
			b.addChar(c);
			k++;
		}
		return b.toString();
	}

	// replace 22.1.3.19, replaceAll 22.1.3.20 (a string pattern; no RegExp)
	static function replaceW(fp:Ptr, n:Int, all:Bool):I64 {
		var str = thisStr(fp);
		if (threw) return passOn(HOLE);
		var sv = arg(fp, n, 0);
		if (Obj.isObj(sv)) return error("TypeError", "jit2: String.prototype.replace with an object pattern is not supported");
		var search = toStr(sv);
		if (threw) return passOn(HOLE);
		var rv = arg(fp, n, 1), fn = Obj.isFn(rv);
		var rep = fn ? "" : toStr(rv);
		if (threw) return passOn(HOLE);
		// (an empty pattern matches at every position, the end too)
		var positions = [];
		if (search.length == 0) positions = all ? [for (k in 0...str.length + 1) k] : [0] else {
			var p = str.indexOf(search, 0);
			while (p >= 0) {
				positions.push(p);
				if (!all) break;
				p = str.indexOf(search, p + search.length);
			}
		}
		var b = new StringBuf(), end = 0;
		for (q in positions) {
			b.add(str.substring(end, q));
			if (fn) {
				var r = W.of(callFn(rv, special(UNDEF), [W.str(search), ofInt(q), W.str(str)]));
				if (is(r, HOLE)) return HOLE;
				b.add(toStr(r));
				if (threw) return passOn(HOLE);
			} else b.add(substitution(search, str, q, rep));
			end = q + search.length;
		}
		b.add(str.substring(end));
		return W.str(b.toString()).bits();
	}

	@:keep @:hxmc.export("jit2_string_replace")
	static function stringReplace(fp:Ptr, n:Int):I64 return replaceW(fp, n, false);

	@:keep @:hxmc.export("jit2_string_replaceAll")
	static function stringReplaceAll(fp:Ptr, n:Int):I64 return replaceW(fp, n, true);

	// toLowerCase 22.1.3.28, toUpperCase 22.1.3.30: Unicode's mappings, which jit2
	// does not carry: ASCII strings mapped (exactly), others rejected
	static function caseW(fp:Ptr, upper:Bool):I64 {
		var str = thisStr(fp);
		if (threw) return passOn(HOLE);
		var b = new StringBuf();
		for (k in 0...str.length) {
			var c = StringTools.fastCodeAt(str, k);
			if (c >= 128) return error("TypeError", "jit2: case mapping of non-ASCII text is not supported");
			b.addChar(upper ? (c >= 97 && c <= 122 ? c - 32 : c) : (c >= 65 && c <= 90 ? c + 32 : c));
		}
		return W.str(b.toString()).bits();
	}

	@:keep @:hxmc.export("jit2_string_toLowerCase")
	static function stringToLowerCase(fp:Ptr, n:Int):I64 return caseW(fp, false);

	@:keep @:hxmc.export("jit2_string_toUpperCase")
	static function stringToUpperCase(fp:Ptr, n:Int):I64 return caseW(fp, true);

	// Function.prototype.call 20.2.3.3, apply 20.2.3.1 (an array or undefined/null
	// for the arguments; another array-like rejected)
	@:keep @:hxmc.export("jit2_function_call")
	static function functionCall(fp:Ptr, n:Int):I64 {
		var f = thisW(fp);
		if (!Obj.isFn(f)) return error("TypeError", "Function.prototype.call called on a non-function");
		return callFn(f, arg(fp, n, 0), [for (i in 1...n) arg(fp, n, i)]);
	}

	@:keep @:hxmc.export("jit2_function_apply")
	static function functionApply(fp:Ptr, n:Int):I64 {
		var f = thisW(fp);
		if (!Obj.isFn(f)) return error("TypeError", "Function.prototype.apply was called on a non-function");
		var a = arg(fp, n, 1);
		if (is(a, UNDEF) || is(a, NULL)) return callFn(f, arg(fp, n, 0), []);
		if (!Obj.isObj(a)) return error("TypeError", "CreateListFromArrayLike called on non-object");
		if (!isArray(a)) return error("TypeError", "jit2: Function.prototype.apply with an array-like that is no array is not supported");
		return callFn(f, arg(fp, n, 0), [for (k in 0...Obj.arrayLength(a)) getIdx(a, k)]);
	}
}

// JSON.stringify's state (25.5.2: the stack, indent, gap, property list, replacer)
@:hxmc.unsafe(gc)
class JsonState {
	public var stack:Array<W> = [];
	public var indent = "";
	public var gap = "";
	public var props:Array<String> = null;
	public var replacer:W = null;
	public var threw = false;

	public function new() {}

	public function fail():Null<String> {
		threw = true;
		return null;
	}

	// (v pushed on the stack; false, a TypeError pending, where already on it)
	public function enter(v:W):Bool {
		for (o in stack) if (o.bits() == v.bits()) {
			Rt.error("TypeError", "Converting circular structure to JSON");
			threw = true;
			return false;
		}
		stack.push(v);
		return true;
	}

	public function leave(stepback:String) {
		stack.pop();
		indent = stepback;
	}
}

// JSON.parse's text (25.5.1: ECMA-404's grammar, whitespace tab, LF, CR, space)
@:hxmc.unsafe(gc)
class JsonParser {
	var s:String;
	public var at = 0;

	public function new(s:String) this.s = s;

	inline function code():Int return at < s.length ? StringTools.fastCodeAt(s, at) : -1;

	public function space() {
		while (true) {
			var c = code();
			if (c == 9 || c == 10 || c == 13 || c == 32) at++ else break;
		}
	}

	// (a SyntaxError pending; HOLE)
	public function fail():I64 {
		var c = code();
		return Rt.error("SyntaxError", c < 0 ? "Unexpected end of JSON input" : "Unexpected token '" + s.charAt(at) + "' in JSON at position " + at);
	}

	// a value; null where it failed, the SyntaxError pending
	public function value():Null<W> {
		space();
		var c = code();
		if (c == 123) return object();
		if (c == 91) return array();
		if (c == 34) {
			var t = string();
			return t == null ? null : W.str(t);
		}
		if (c == 45 || c >= 48 && c <= 57) return number();
		if (word("true")) return special(TRUE);
		if (word("false")) return special(FALSE);
		if (word("null")) return special(NULL);
		fail();
		return null;
	}

	function word(w:String):Bool {
		if (s.substr(at, w.length) != w) return false;
		at += w.length;
		return true;
	}

	function digits():Int {
		var n = 0;
		while (code() >= 48 && code() <= 57) {
			at++;
			n++;
		}
		return n;
	}

	function number():Null<W> {
		var start = at;
		if (code() == 45) at++;
		if (code() == 48) at++;
		else if (digits() == 0) {
			fail();
			return null;
		}
		if (code() == 46) {
			at++;
			if (digits() == 0) {
				fail();
				return null;
			}
		}
		if (code() == 101 || code() == 69) {
			at++;
			if (code() == 43 || code() == 45) at++;
			if (digits() == 0) {
				fail();
				return null;
			}
		}
		return ofNum(stringToNumber(s.substring(start, at)));
	}

	function string():Null<String> {
		at++;
		var b = new StringBuf();
		while (true) {
			var c = code();
			if (c < 0 || c < 0x20) {
				fail();
				return null;
			}
			at++;
			if (c == 34) return b.toString();
			if (c != 92) {
				b.addChar(c);
				continue;
			}
			var e = code();
			at++;
			switch e {
				case 34: b.addChar(34);
				case 92: b.addChar(92);
				case 47: b.addChar(47);
				case 98: b.addChar(8);
				case 102: b.addChar(12);
				case 110: b.addChar(10);
				case 114: b.addChar(13);
				case 116: b.addChar(9);
				case 117:
					var v = 0;
					for (_ in 0...4) {
						var h = code(), d = h >= 48 && h <= 57 ? h - 48 : h >= 97 && h <= 102 ? h - 87 : h >= 65 && h <= 70 ? h - 55 : -1;
						if (d < 0) {
							fail();
							return null;
						}
						v = v * 16 + d;
						at++;
					}
					b.addChar(v);
				default:
					at--;
					fail();
					return null;
			}
		}
	}

	function object():Null<W> {
		at++;
		var o = Obj.newPlain();
		space();
		if (code() == 125) {
			at++;
			return o;
		}
		while (true) {
			space();
			if (code() != 34) {
				fail();
				return null;
			}
			var k = string();
			if (k == null) return null;
			space();
			if (code() != 58) {
				fail();
				return null;
			}
			at++;
			var v = value();
			if (v == null) return null;
			Obj.setProp(o, k, v);
			space();
			var c = code();
			at++;
			if (c == 125) return o;
			if (c != 44) {
				at--;
				fail();
				return null;
			}
		}
	}

	function array():Null<W> {
		at++;
		var a = Lib.newArrayOf(0);
		space();
		if (code() == 93) {
			at++;
			return a;
		}
		var i = 0;
		while (true) {
			var v = value();
			if (v == null) return null;
			Obj.setElem(a, i++, v);
			space();
			var c = code();
			at++;
			if (c == 93) return a;
			if (c != 44) {
				at--;
				fail();
				return null;
			}
		}
	}
}
