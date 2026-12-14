import Ir;
import Val;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// JS runtime, builtins, polymorphic inline caches, and exceptions.
@:hxmc.unsafe(gc)
class Rt {
	// Well-known prototype objects
	public static var objProto:I64 = (0 : I64);
	public static var arrProto:I64 = (0 : I64);
	public static var fnProto:I64  = (0 : I64);
	public static var strProto:I64 = (0 : I64);
	public static var numProto:I64 = (0 : I64);
	public static var errProto:I64 = (0 : I64);
	public static var typedProto:I64 = (0 : I64);
	public static var mapProto:I64 = (0 : I64);
	public static var setProto:I64 = (0 : I64);

	// Frequently used interned strings
	public static var sLength:Ptr = Ptr.nil();
	public static var sPrototype:Ptr = Ptr.nil();
	public static var sConstructor:Ptr = Ptr.nil();
	public static var sMessage:Ptr = Ptr.nil();
	public static var sName:Ptr = Ptr.nil();
	public static var sValue:Ptr = Ptr.nil();
	public static var sDone:Ptr = Ptr.nil();
	public static var sToString:Ptr = Ptr.nil();
	public static var sValueOf:Ptr = Ptr.nil();
	public static var sUndefined:Ptr = Ptr.nil();
	public static var sNull:Ptr = Ptr.nil();
	public static var sTrue:Ptr = Ptr.nil();
	public static var sFalse:Ptr = Ptr.nil();
	public static var sNaN:Ptr = Ptr.nil();
	public static var sInf:Ptr = Ptr.nil();
	public static var sNegInf:Ptr = Ptr.nil();
	public static var sZero:Ptr = Ptr.nil();
	public static var sNumber:Ptr = Ptr.nil();
	public static var sString:Ptr = Ptr.nil();
	public static var sBoolean:Ptr = Ptr.nil();
	public static var sObject:Ptr = Ptr.nil();
	public static var sFunction:Ptr = Ptr.nil();
	public static var sPush:Ptr = Ptr.nil();
	public static var sPop:Ptr = Ptr.nil();
	public static var sCharCodeAt:Ptr = Ptr.nil();
	public static var sCharAt:Ptr = Ptr.nil();
	public static var sImul:Ptr = Ptr.nil();

	// Pending exception state (checked when any helper returns Val.EXC())
	public static var hasExc:Bool = false;
	public static var excVal:I64 = (0 : I64);

	// Small integer string cache (-128..1023)
	static var smallIntStrs:Ptr = Ptr.nil();

	// Hook to call JS functions from builtins (wired by Vm.init)
	public static var callJsFn:(I64, I64, Ptr, Int) -> I64 = null;

	// ---- Builtin IDs (stored in Fn.protoId as -(id + 1)) ----
	public static inline var B_CONSOLE_LOG    = 1;
	public static inline var B_MATH_ABS       = 2;
	public static inline var B_MATH_FLOOR     = 3;
	public static inline var B_MATH_CEIL      = 4;
	public static inline var B_MATH_ROUND     = 5;
	public static inline var B_MATH_TRUNC     = 6;
	public static inline var B_MATH_SQRT      = 7;
	public static inline var B_MATH_SIN       = 8;
	public static inline var B_MATH_COS       = 9;
	public static inline var B_MATH_TAN       = 10;
	public static inline var B_MATH_ATAN2     = 11;
	public static inline var B_MATH_EXP       = 12;
	public static inline var B_MATH_LOG       = 13;
	public static inline var B_MATH_POW       = 14;
	public static inline var B_MATH_MIN       = 15;
	public static inline var B_MATH_MAX       = 16;
	public static inline var B_MATH_IMUL      = 17;
	public static inline var B_MATH_CLZ32     = 18;
	public static inline var B_MATH_FROUND    = 19;
	public static inline var B_MATH_SIGN      = 20;
	public static inline var B_MATH_RANDOM    = 21;

	public static inline var B_ARR_PUSH       = 22;
	public static inline var B_ARR_POP        = 23;
	public static inline var B_ARR_SHIFT      = 24;
	public static inline var B_ARR_UNSHIFT    = 25;
	public static inline var B_ARR_SLICE      = 26;
	public static inline var B_ARR_SPLICE     = 27;
	public static inline var B_ARR_CONCAT     = 28;
	public static inline var B_ARR_JOIN       = 29;
	public static inline var B_ARR_INDEXOF    = 30;
	public static inline var B_ARR_LASTIDX    = 31;
	public static inline var B_ARR_INCLUDES   = 32;
	public static inline var B_ARR_REVERSE    = 33;
	public static inline var B_ARR_FILL       = 34;
	public static inline var B_ARR_MAP        = 35;
	public static inline var B_ARR_FILTER     = 36;
	public static inline var B_ARR_REDUCE     = 37;
	public static inline var B_ARR_FOREACH    = 38;
	public static inline var B_ARR_SOME       = 39;
	public static inline var B_ARR_EVERY      = 40;
	public static inline var B_ARR_FIND       = 41;
	public static inline var B_ARR_FINDIDX    = 42;
	public static inline var B_ARR_SORT       = 43;
	public static inline var B_ARR_ISARRAY    = 44;
	public static inline var B_ARR_FROM       = 45;
	public static inline var B_ARR_CTOR       = 46;

	public static inline var B_STR_CHARCODEAT = 47;
	public static inline var B_STR_CHARAT     = 48;
	public static inline var B_STR_SLICE      = 49;
	public static inline var B_STR_SUBSTRING  = 50;
	public static inline var B_STR_SUBSTR     = 51;
	public static inline var B_STR_INDEXOF    = 52;
	public static inline var B_STR_LASTIDX    = 53;
	public static inline var B_STR_INCLUDES   = 54;
	public static inline var B_STR_STARTSWITH = 55;
	public static inline var B_STR_ENDSWITH   = 56;
	public static inline var B_STR_SPLIT      = 57;
	public static inline var B_STR_TRIM       = 58;
	public static inline var B_STR_TOLOWER    = 59;
	public static inline var B_STR_TOUPPER    = 60;
	public static inline var B_STR_REPLACE    = 61;
	public static inline var B_STR_REPEAT     = 62;
	public static inline var B_STR_FROMCC     = 63;
	public static inline var B_STR_CTOR       = 64;
	public static inline var B_STR_PADSTART   = 65;
	public static inline var B_STR_PADEND     = 66;

	public static inline var B_OBJ_KEYS       = 67;
	public static inline var B_OBJ_VALUES     = 68;
	public static inline var B_OBJ_ENTRIES    = 69;
	public static inline var B_OBJ_ASSIGN     = 70;
	public static inline var B_OBJ_CREATE     = 71;
	public static inline var B_OBJ_HASOWN     = 72;
	public static inline var B_OBJ_HASOWNP    = 73;
	public static inline var B_OBJ_TOSTRING   = 74;
	public static inline var B_OBJ_CTOR       = 75;
	public static inline var B_OBJ_GETPROTO   = 76;
	public static inline var B_OBJ_DEFPROP    = 77;
	public static inline var B_OBJ_FREEZE     = 78;

	public static inline var B_NUM_ISNAN      = 79;
	public static inline var B_NUM_ISFINITE   = 80;
	public static inline var B_NUM_ISINT      = 81;
	public static inline var B_NUM_TOFIXED    = 82;
	public static inline var B_NUM_TOSTRING   = 83;
	public static inline var B_NUM_CTOR       = 84;
	public static inline var B_PARSE_INT      = 85;
	public static inline var B_PARSE_FLOAT    = 86;
	public static inline var B_BOOL_CTOR      = 87;

	public static inline var B_JSON_STRINGIFY = 88;
	public static inline var B_JSON_PARSE     = 89;

	public static inline var B_ERR_CTOR       = 90;
	public static inline var B_TYPEERR_CTOR   = 91;
	public static inline var B_RANGEERR_CTOR  = 92;
	public static inline var B_REFERR_CTOR    = 93;
	public static inline var B_SYNERR_CTOR    = 94;

	public static inline var B_FN_CALL        = 95;
	public static inline var B_FN_APPLY       = 96;
	public static inline var B_FN_BIND        = 97;

	public static inline var B_TA_I32         = 98;
	public static inline var B_TA_F64         = 99;
	public static inline var B_TA_U8          = 100;
	public static inline var B_TA_U32         = 101;
	public static inline var B_TA_I8          = 102;
	public static inline var B_TA_I16         = 103;
	public static inline var B_TA_U16         = 104;
	public static inline var B_TA_F32         = 105;
	public static inline var B_TA_FILL        = 106;
	public static inline var B_TA_SUBARRAY    = 107;
	public static inline var B_TA_SET         = 108;

	public static inline var B_MAP_CTOR       = 109;
	public static inline var B_MAP_GET        = 110;
	public static inline var B_MAP_SET        = 111;
	public static inline var B_MAP_HAS        = 112;
	public static inline var B_MAP_DEL        = 113;
	public static inline var B_SET_CTOR       = 114;
	public static inline var B_SET_ADD        = 115;
	public static inline var B_SET_HAS        = 116;
	public static inline var B_SET_DEL        = 117;
	public static inline var B_DATE_NOW       = 118;
	public static inline var B_PERF_NOW       = 119;
	public static inline var B_STR_REPLACEALL = 120;
	public static inline var B_ARR_FLAT       = 121;

	public static inline function throwExc(v:I64):I64 {
		hasExc = true;
		excVal = v;
		return Val.EXC();
	}

	public static function throwError(name:String, msg:String):I64 {
		var o = Heap.newObj(errProto);
		objSetOwn(o, sName, Val.ofStr(Heap.internHx(name)));
		objSetOwn(o, sMessage, Val.ofStr(Heap.fromHx(msg)));
		return throwExc(Val.ofObj(o));
	}

	public static function makeNativeFn(builtinId:Int, arity:Int):I64 {
		return Val.ofFn(Heap.newFn(-(builtinId + 1), arity, Ptr.nil(), Ptr.nil(), Val.NULL()));
	}

	public static function init() {
		Heap.init();
		Ir.initGlobals();
		hasExc = false;
		excVal = Val.UNDEF();

		sLength      = Heap.internHx("length");
		sPrototype   = Heap.internHx("prototype");
		sConstructor = Heap.internHx("constructor");
		sMessage     = Heap.internHx("message");
		sName        = Heap.internHx("name");
		sValue       = Heap.internHx("value");
		sDone        = Heap.internHx("done");
		sToString    = Heap.internHx("toString");
		sValueOf     = Heap.internHx("valueOf");
		sUndefined   = Heap.internHx("undefined");
		sNull        = Heap.internHx("null");
		sTrue        = Heap.internHx("true");
		sFalse       = Heap.internHx("false");
		sNaN         = Heap.internHx("NaN");
		sInf         = Heap.internHx("Infinity");
		sNegInf      = Heap.internHx("-Infinity");
		sZero        = Heap.internHx("0");
		sNumber      = Heap.internHx("number");
		sString      = Heap.internHx("string");
		sBoolean     = Heap.internHx("boolean");
		sObject      = Heap.internHx("object");
		sFunction    = Heap.internHx("function");
		sPush        = Heap.internHx("push");
		sPop         = Heap.internHx("pop");
		sCharCodeAt  = Heap.internHx("charCodeAt");
		sCharAt      = Heap.internHx("charAt");
		sImul        = Heap.internHx("imul");

		smallIntStrs = Heap.rawCalloc(1152 * 8); // -128..1023
		for (i in 0...1152) {
			Mem.setPtr(smallIntStrs, i * 8, Heap.internHx(Std.string(i - 128)));
		}

		// Prototypes
		objProto   = Val.ofObj(Heap.newObj(Val.NULL()));
		arrProto   = Val.ofObj(Heap.newObj(objProto));
		fnProto    = Val.ofObj(Heap.newObj(objProto));
		strProto   = Val.ofObj(Heap.newObj(objProto));
		numProto   = Val.ofObj(Heap.newObj(objProto));
		errProto   = Val.ofObj(Heap.newObj(objProto));
		typedProto = Val.ofObj(Heap.newObj(objProto));
		mapProto   = Val.ofObj(Heap.newObj(objProto));
		setProto   = Val.ofObj(Heap.newObj(objProto));

		inline function defM(proto:I64, name:String, bid:Int, arity:Int) {
			objSetOwn(Val.asPtr(proto), Heap.internHx(name), makeNativeFn(bid, arity));
		}

		// Object.prototype
		defM(objProto, "hasOwnProperty", B_OBJ_HASOWNP, 1);
		defM(objProto, "toString", B_OBJ_TOSTRING, 0);

		// Array.prototype
		defM(arrProto, "push", B_ARR_PUSH, 1);
		defM(arrProto, "pop", B_ARR_POP, 0);
		defM(arrProto, "shift", B_ARR_SHIFT, 0);
		defM(arrProto, "unshift", B_ARR_UNSHIFT, 1);
		defM(arrProto, "slice", B_ARR_SLICE, 2);
		defM(arrProto, "splice", B_ARR_SPLICE, 2);
		defM(arrProto, "concat", B_ARR_CONCAT, 1);
		defM(arrProto, "join", B_ARR_JOIN, 1);
		defM(arrProto, "indexOf", B_ARR_INDEXOF, 1);
		defM(arrProto, "lastIndexOf", B_ARR_LASTIDX, 1);
		defM(arrProto, "includes", B_ARR_INCLUDES, 1);
		defM(arrProto, "reverse", B_ARR_REVERSE, 0);
		defM(arrProto, "fill", B_ARR_FILL, 1);
		defM(arrProto, "map", B_ARR_MAP, 1);
		defM(arrProto, "filter", B_ARR_FILTER, 1);
		defM(arrProto, "reduce", B_ARR_REDUCE, 1);
		defM(arrProto, "forEach", B_ARR_FOREACH, 1);
		defM(arrProto, "some", B_ARR_SOME, 1);
		defM(arrProto, "every", B_ARR_EVERY, 1);
		defM(arrProto, "find", B_ARR_FIND, 1);
		defM(arrProto, "findIndex", B_ARR_FINDIDX, 1);
		defM(arrProto, "sort", B_ARR_SORT, 1);
		defM(arrProto, "flat", B_ARR_FLAT, 1);
		defM(arrProto, "toString", B_ARR_JOIN, 0);

		// String.prototype
		defM(strProto, "charCodeAt", B_STR_CHARCODEAT, 1);
		defM(strProto, "charAt", B_STR_CHARAT, 1);
		defM(strProto, "slice", B_STR_SLICE, 2);
		defM(strProto, "substring", B_STR_SUBSTRING, 2);
		defM(strProto, "substr", B_STR_SUBSTR, 2);
		defM(strProto, "indexOf", B_STR_INDEXOF, 1);
		defM(strProto, "lastIndexOf", B_STR_LASTIDX, 1);
		defM(strProto, "includes", B_STR_INCLUDES, 1);
		defM(strProto, "startsWith", B_STR_STARTSWITH, 1);
		defM(strProto, "endsWith", B_STR_ENDSWITH, 1);
		defM(strProto, "split", B_STR_SPLIT, 2);
		defM(strProto, "trim", B_STR_TRIM, 0);
		defM(strProto, "toLowerCase", B_STR_TOLOWER, 0);
		defM(strProto, "toUpperCase", B_STR_TOUPPER, 0);
		defM(strProto, "replace", B_STR_REPLACE, 2);
		defM(strProto, "replaceAll", B_STR_REPLACEALL, 2);
		defM(strProto, "repeat", B_STR_REPEAT, 1);
		defM(strProto, "padStart", B_STR_PADSTART, 2);
		defM(strProto, "padEnd", B_STR_PADEND, 2);
		defM(strProto, "toString", B_OBJ_TOSTRING, 0);

		// Number.prototype
		defM(numProto, "toFixed", B_NUM_TOFIXED, 1);
		defM(numProto, "toString", B_NUM_TOSTRING, 1);

		// Function.prototype
		defM(fnProto, "call", B_FN_CALL, 1);
		defM(fnProto, "apply", B_FN_APPLY, 2);
		defM(fnProto, "bind", B_FN_BIND, 1);

		// TypedArray.prototype
		defM(typedProto, "fill", B_TA_FILL, 1);
		defM(typedProto, "subarray", B_TA_SUBARRAY, 2);
		defM(typedProto, "set", B_TA_SET, 2);
		defM(typedProto, "slice", B_ARR_SLICE, 2);

		// Map / Set prototypes
		defM(mapProto, "get", B_MAP_GET, 1);
		defM(mapProto, "set", B_MAP_SET, 2);
		defM(mapProto, "has", B_MAP_HAS, 1);
		defM(mapProto, "delete", B_MAP_DEL, 1);
		defM(setProto, "add", B_SET_ADD, 1);
		defM(setProto, "has", B_SET_HAS, 1);
		defM(setProto, "delete", B_SET_DEL, 1);

		// Global console
		var cons = Heap.newObj(objProto);
		objSetOwn(cons, Heap.internHx("log"), makeNativeFn(B_CONSOLE_LOG, 1));
		Ir.setGlobal("console", Val.ofObj(cons));

		// Global Math
		var math = Heap.newObj(objProto);
		objSetOwn(math, Heap.internHx("abs"), makeNativeFn(B_MATH_ABS, 1));
		objSetOwn(math, Heap.internHx("floor"), makeNativeFn(B_MATH_FLOOR, 1));
		objSetOwn(math, Heap.internHx("ceil"), makeNativeFn(B_MATH_CEIL, 1));
		objSetOwn(math, Heap.internHx("round"), makeNativeFn(B_MATH_ROUND, 1));
		objSetOwn(math, Heap.internHx("trunc"), makeNativeFn(B_MATH_TRUNC, 1));
		objSetOwn(math, Heap.internHx("sqrt"), makeNativeFn(B_MATH_SQRT, 1));
		objSetOwn(math, Heap.internHx("sin"), makeNativeFn(B_MATH_SIN, 1));
		objSetOwn(math, Heap.internHx("cos"), makeNativeFn(B_MATH_COS, 1));
		objSetOwn(math, Heap.internHx("tan"), makeNativeFn(B_MATH_TAN, 1));
		objSetOwn(math, Heap.internHx("atan2"), makeNativeFn(B_MATH_ATAN2, 2));
		objSetOwn(math, Heap.internHx("exp"), makeNativeFn(B_MATH_EXP, 1));
		objSetOwn(math, Heap.internHx("log"), makeNativeFn(B_MATH_LOG, 1));
		objSetOwn(math, Heap.internHx("pow"), makeNativeFn(B_MATH_POW, 2));
		objSetOwn(math, Heap.internHx("min"), makeNativeFn(B_MATH_MIN, 2));
		objSetOwn(math, Heap.internHx("max"), makeNativeFn(B_MATH_MAX, 2));
		objSetOwn(math, Heap.internHx("imul"), makeNativeFn(B_MATH_IMUL, 2));
		objSetOwn(math, Heap.internHx("clz32"), makeNativeFn(B_MATH_CLZ32, 1));
		objSetOwn(math, Heap.internHx("fround"), makeNativeFn(B_MATH_FROUND, 1));
		objSetOwn(math, Heap.internHx("sign"), makeNativeFn(B_MATH_SIGN, 1));
		objSetOwn(math, Heap.internHx("random"), makeNativeFn(B_MATH_RANDOM, 0));
		objSetOwn(math, Heap.internHx("PI"), Val.ofDbl(Math.PI));
		objSetOwn(math, Heap.internHx("E"), Val.ofDbl(2.718281828459045));
		objSetOwn(math, Heap.internHx("LN2"), Val.ofDbl(0.6931471805599453));
		objSetOwn(math, Heap.internHx("LN10"), Val.ofDbl(2.302585092994046));
		objSetOwn(math, Heap.internHx("SQRT2"), Val.ofDbl(1.4142135623730951));
		objSetOwn(math, Heap.internHx("SQRT1_2"), Val.ofDbl(0.7071067811865476));
		Ir.setGlobal("Math", Val.ofObj(math));

		// Global Object
		var objCtor = makeNativeFn(B_OBJ_CTOR, 1);
		fnSetProp(Val.asPtr(objCtor), sPrototype, objProto);
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("keys"), makeNativeFn(B_OBJ_KEYS, 1));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("values"), makeNativeFn(B_OBJ_VALUES, 1));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("entries"), makeNativeFn(B_OBJ_ENTRIES, 1));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("assign"), makeNativeFn(B_OBJ_ASSIGN, 2));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("create"), makeNativeFn(B_OBJ_CREATE, 1));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("hasOwn"), makeNativeFn(B_OBJ_HASOWN, 2));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("getPrototypeOf"), makeNativeFn(B_OBJ_GETPROTO, 1));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("defineProperty"), makeNativeFn(B_OBJ_DEFPROP, 3));
		fnSetProp(Val.asPtr(objCtor), Heap.internHx("freeze"), makeNativeFn(B_OBJ_FREEZE, 1));
		Ir.setGlobal("Object", objCtor);

		// Global Array
		var arrCtor = makeNativeFn(B_ARR_CTOR, 1);
		fnSetProp(Val.asPtr(arrCtor), sPrototype, arrProto);
		fnSetProp(Val.asPtr(arrCtor), Heap.internHx("isArray"), makeNativeFn(B_ARR_ISARRAY, 1));
		fnSetProp(Val.asPtr(arrCtor), Heap.internHx("from"), makeNativeFn(B_ARR_FROM, 1));
		Ir.setGlobal("Array", arrCtor);

		// Global String
		var strCtor = makeNativeFn(B_STR_CTOR, 1);
		fnSetProp(Val.asPtr(strCtor), sPrototype, strProto);
		fnSetProp(Val.asPtr(strCtor), Heap.internHx("fromCharCode"), makeNativeFn(B_STR_FROMCC, 1));
		Ir.setGlobal("String", strCtor);

		// Global Number
		var numCtor = makeNativeFn(B_NUM_CTOR, 1);
		fnSetProp(Val.asPtr(numCtor), sPrototype, numProto);
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("isNaN"), makeNativeFn(B_NUM_ISNAN, 1));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("isFinite"), makeNativeFn(B_NUM_ISFINITE, 1));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("isInteger"), makeNativeFn(B_NUM_ISINT, 1));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("parseInt"), makeNativeFn(B_PARSE_INT, 2));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("parseFloat"), makeNativeFn(B_PARSE_FLOAT, 1));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("MAX_SAFE_INTEGER"), Val.ofDbl(9007199254740991.0));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("MIN_SAFE_INTEGER"), Val.ofDbl(-9007199254740991.0));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("EPSILON"), Val.ofDbl(2.220446049250313e-16));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("POSITIVE_INFINITY"), Val.ofDbl(Math.POSITIVE_INFINITY));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("NEGATIVE_INFINITY"), Val.ofDbl(Math.NEGATIVE_INFINITY));
		fnSetProp(Val.asPtr(numCtor), Heap.internHx("NaN"), Val.CANON_NAN());
		Ir.setGlobal("Number", numCtor);

		Ir.setGlobal("Boolean", makeNativeFn(B_BOOL_CTOR, 1));
		Ir.setGlobal("parseInt", makeNativeFn(B_PARSE_INT, 2));
		Ir.setGlobal("parseFloat", makeNativeFn(B_PARSE_FLOAT, 1));
		Ir.setGlobal("isNaN", makeNativeFn(B_NUM_ISNAN, 1));
		Ir.setGlobal("isFinite", makeNativeFn(B_NUM_ISFINITE, 1));
		Ir.setGlobal("Infinity", Val.ofDbl(Math.POSITIVE_INFINITY));
		Ir.setGlobal("NaN", Val.CANON_NAN());
		Ir.setGlobal("undefined", Val.UNDEF());

		// Global JSON
		var jsonObj = Heap.newObj(objProto);
		objSetOwn(jsonObj, Heap.internHx("stringify"), makeNativeFn(B_JSON_STRINGIFY, 3));
		objSetOwn(jsonObj, Heap.internHx("parse"), makeNativeFn(B_JSON_PARSE, 1));
		Ir.setGlobal("JSON", Val.ofObj(jsonObj));

		// Errors
		var errCtor = makeNativeFn(B_ERR_CTOR, 1);
		fnSetProp(Val.asPtr(errCtor), sPrototype, errProto);
		Ir.setGlobal("Error", errCtor);
		Ir.setGlobal("TypeError", makeNativeFn(B_TYPEERR_CTOR, 1));
		Ir.setGlobal("RangeError", makeNativeFn(B_RANGEERR_CTOR, 1));
		Ir.setGlobal("ReferenceError", makeNativeFn(B_REFERR_CTOR, 1));
		Ir.setGlobal("SyntaxError", makeNativeFn(B_SYNERR_CTOR, 1));

		// TypedArrays
		Ir.setGlobal("Int32Array", makeNativeFn(B_TA_I32, 1));
		Ir.setGlobal("Float64Array", makeNativeFn(B_TA_F64, 1));
		Ir.setGlobal("Uint8Array", makeNativeFn(B_TA_U8, 1));
		Ir.setGlobal("Uint32Array", makeNativeFn(B_TA_U32, 1));
		Ir.setGlobal("Int8Array", makeNativeFn(B_TA_I8, 1));
		Ir.setGlobal("Int16Array", makeNativeFn(B_TA_I16, 1));
		Ir.setGlobal("Uint16Array", makeNativeFn(B_TA_U16, 1));
		Ir.setGlobal("Float32Array", makeNativeFn(B_TA_F32, 1));

		// Map / Set / Date / performance
		var mapCtor = makeNativeFn(B_MAP_CTOR, 0);
		fnSetProp(Val.asPtr(mapCtor), sPrototype, mapProto);
		Ir.setGlobal("Map", mapCtor);
		var setCtor = makeNativeFn(B_SET_CTOR, 0);
		fnSetProp(Val.asPtr(setCtor), sPrototype, setProto);
		Ir.setGlobal("Set", setCtor);

		var dateObj = Heap.newObj(objProto);
		objSetOwn(dateObj, Heap.internHx("now"), makeNativeFn(B_DATE_NOW, 0));
		Ir.setGlobal("Date", Val.ofObj(dateObj));
		var perfObj = Heap.newObj(objProto);
		objSetOwn(perfObj, Heap.internHx("now"), makeNativeFn(B_PERF_NOW, 0));
		Ir.setGlobal("performance", Val.ofObj(perfObj));
	}

	// ---- Property Operations & Polymorphic Inline Caches ----

	public static function objGetOwn(o:Ptr, key:Ptr):I64 {
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid == 0) return Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), key);
		var slot = Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), key);
		if (slot < 0) return Val.HOLE();
		return Heap.objGetSlot(o, slot);
	}

	public static function objSetOwn(o:Ptr, key:Ptr, val:I64):Int {
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid == 0) {
			Heap.dictSet(Mem.getPtr(o, Val.OBJ_SHAPE), key, val);
			return -1;
		}
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		var slot = Heap.shapeFind(sh, key);
		if (slot >= 0) {
			Heap.objSetSlot(o, slot, val);
			return slot;
		}
		var cnt = Mem.getI32(sh, Val.SH_COUNT);
		if (cnt >= 64) {
			Heap.objToDict(o);
			Heap.dictSet(Mem.getPtr(o, Val.OBJ_SHAPE), key, val);
			return -1;
		}
		var nsh = Heap.shapeAdd(sh, key);
		Heap.objEnsureCap(o, cnt + 1);
		Mem.setPtr(o, Val.OBJ_SHAPE, nsh);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(nsh, Val.SH_ID));
		Heap.objSetSlot(o, cnt, val);
		return cnt;
	}

	public static function fnEnsureProps(f:Ptr):Ptr {
		var props = Mem.getPtr(f, Val.FN_PROPS);
		if (props.isNull()) {
			props = Heap.newObj(fnProto);
			Mem.setPtr(f, Val.FN_PROPS, props);
		}
		return props;
	}

	public static function fnGetCtorProto(f:Ptr):I64 {
		var cp = Mem.getI64(f, Val.FN_CTOR_PROTO);
		if (cp == Val.NULL() || cp == (0 : I64)) {
			var po = Heap.newObj(objProto);
			objSetOwn(po, sConstructor, Val.ofFn(f));
			cp = Val.ofObj(po);
			Mem.setI64(f, Val.FN_CTOR_PROTO, cp);
		}
		return cp;
	}

	public static function fnSetProp(f:Ptr, key:Ptr, val:I64) {
		if (key == sPrototype) {
			Mem.setI64(f, Val.FN_CTOR_PROTO, val);
			Heap.bumpEpoch();
			return;
		}
		var props = fnEnsureProps(f);
		objSetOwn(props, key, val);
		Heap.bumpEpoch();
	}

	public static function getProp(v:I64, key:Ptr):I64 {
		var t = Val.tagOf(v);
		if (t == Val.T_OBJ) {
			var cur = Val.asPtr(v);
			while (true) {
				var r = objGetOwn(cur, key);
				if (r != Val.HOLE()) return r;
				var pv = Mem.getI64(cur, Val.OBJ_PROTO);
				if (!Val.isObj(pv)) return Val.UNDEF();
				cur = Val.asPtr(pv);
			}
		}
		if (t == Val.T_ARR) {
			var a = Val.asPtr(v);
			if (key == sLength) return Val.ofInt(Mem.getI32(a, Val.ARR_LEN));
			var idx = parseArrayIdx(key);
			if (idx >= 0) return Heap.arrGet(a, idx);
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			if (!pr.isNull()) {
				var r = objGetOwn(pr, key);
				if (r != Val.HOLE()) return r;
			}
			var pv = Mem.getI64(a, Val.ARR_PROTO);
			return Val.isObj(pv) ? getProp(pv, key) : Val.UNDEF();
		}
		if (t == Val.T_STR) {
			if (key == sLength) return Val.ofInt(Heap.strLen(Val.asPtr(v)));
			return getProp(strProto, key);
		}
		if (t == Val.T_FN) {
			var f = Val.asPtr(v);
			if (key == sPrototype) return fnGetCtorProto(f);
			if (key == sLength) return Val.ofInt(Mem.getI32(f, Val.FN_ARITY));
			var pr = Mem.getPtr(f, Val.FN_PROPS);
			if (!pr.isNull()) {
				var r = objGetOwn(pr, key);
				if (r != Val.HOLE()) return r;
			}
			return getProp(fnProto, key);
		}
		if (Val.isNum(v)) return getProp(numProto, key);
		if (v == Val.UNDEF() || v == Val.NULL()) {
			return throwError("TypeError", "Cannot read property '" + Heap.toHx(key) + "' of " + (v == Val.NULL() ? "null" : "undefined"));
		}
		return getProp(objProto, key);
	}

	public static function setProp(v:I64, key:Ptr, val:I64):I64 {
		var t = Val.tagOf(v);
		if (t == Val.T_OBJ) {
			var o = Val.asPtr(v);
			objSetOwn(o, key, val);
			// Bump protoEpoch if writing to a prototype object (conservative: bump only if key is method/fn or proto object)
			if (Val.isFn(val)) Heap.bumpEpoch();
			return val;
		}
		if (t == Val.T_ARR) {
			var a = Val.asPtr(v);
			if (key == sLength) {
				var nl = toInt32(val);
				if (nl >= 0 && Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8) {
					var cur = Mem.getI32(a, Val.ARR_LEN);
					if (nl < cur) Mem.setI32(a, Val.ARR_LEN, nl);
					else if (nl > cur) {
						Heap.arrTransition(a, Val.ELEM_HOLEY);
						Heap.arrGrow(a, nl);
						var d = Mem.getPtr(a, Val.ARR_DATA);
						for (k in cur...nl) Mem.setI64(d, k * 8, Val.HOLE());
						Mem.setI32(a, Val.ARR_LEN, nl);
					}
				}
				return val;
			}
			var idx = parseArrayIdx(key);
			if (idx >= 0) {
				Heap.arrSet(a, idx, val);
				return val;
			}
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			if (pr.isNull()) {
				pr = Heap.newObj(Val.NULL());
				Mem.setPtr(a, Val.ARR_PROPS, pr);
				Mem.setI32(a, Val.ARR_FLAGS, 1);
			}
			objSetOwn(pr, key, val);
			return val;
		}
		if (t == Val.T_FN) {
			fnSetProp(Val.asPtr(v), key, val);
			return val;
		}
		if (v == Val.UNDEF() || v == Val.NULL()) {
			return throwError("TypeError", "Cannot set property '" + Heap.toHx(key) + "' of " + (v == Val.NULL() ? "null" : "undefined"));
		}
		return val;
	}

	// Fast 4-way polymorphic GET_PROP IC
	public static function getPropIC(v:I64, ic:Ptr):I64 {
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
					// Way 0 inline
					if (Mem.getI32(ic, Val.PIC_WAYS) == sid) {
						var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
						if (sl >= 0) return Heap.objGetSlot(o, sl);
						if (Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch) return Mem.getI64(ic, Val.PIC_WAYS + 8);
					}
					if (cnt > 1) {
						for (k in 1...cnt) {
							var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
							if (Mem.getI32(ic, off) == sid) {
								var sl = Mem.getI32(ic, off + 4);
								if (sl >= 0) return Heap.objGetSlot(o, sl);
								if (Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch) return Mem.getI64(ic, off + 8);
							}
						}
					}
				}
			}
		}
		return getPropICSlow(v, ic);
	}

	@:noInline
	public static function getPropICSlow(v:I64, ic:Ptr):I64 {
		var key = Mem.getPtr(ic, Val.PIC_NAME);
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0) {
				var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
				var sl = Heap.shapeFind(sh, key);
				var res:I64;
				if (sl >= 0) {
					res = Heap.objGetSlot(o, sl);
				} else {
					var pv = Mem.getI64(o, Val.OBJ_PROTO);
					res = Val.isObj(pv) ? getProp(pv, key) : Val.UNDEF();
					if (res == Val.EXC()) return res;
				}
				// Populate IC way if room
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch && sl < 0) {
					// Reset stale proto ways
					cnt = 0;
					Mem.setI32(ic, Val.PIC_COUNT, 0);
				}
				var dup = false;
				var lim = cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS;
				for (k in 0...lim) {
					if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == sid) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off + 4, sl);
						Mem.setI64(ic, off + 8, sl < 0 ? res : (0 : I64));
						if (sl < 0) Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						dup = true;
						break;
					}
				}
				if (!dup) {
					if (cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, sid);
						Mem.setI32(ic, off + 4, sl);
						Mem.setI64(ic, off + 8, sl < 0 ? res : (0 : I64));
						if (sl < 0) Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					} else {
						Mem.setI32(ic, Val.PIC_COUNT, Val.PIC_MAX_WAYS + 1); // megamorphic
					}
				}
				return res;
			}
		} else if (Val.isArr(v) && key != sLength && parseArrayIdx(key) < 0) {
			var a = Val.asPtr(v);
			if (Mem.getPtr(a, Val.ARR_PROPS).isNull() && Mem.getI64(a, Val.ARR_PROTO) == arrProto) {
				var res = getProp(arrProto, key);
				if (res != Val.EXC()) {
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
					var dup = false;
					for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
						if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == -5) { dup = true; break; }
					}
					if (!dup && cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, -5); // sentinel: Array.prototype hit
						Mem.setI32(ic, off + 4, -1);
						Mem.setI64(ic, off + 8, res);
						Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					}
				}
				return res;
			}
		} else if (Val.isStr(v) && key != sLength) {
			var res = getProp(strProto, key);
			if (res != Val.EXC()) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
				var dup = false;
				for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
					if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == -3) { dup = true; break; }
				}
				if (!dup && cnt < Val.PIC_MAX_WAYS) {
					var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
					Mem.setI32(ic, off, -3); // sentinel: String.prototype hit
					Mem.setI32(ic, off + 4, -1);
					Mem.setI64(ic, off + 8, res);
					Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
					Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
				}
			}
			return res;
		} else if (Val.isNum(v)) {
			var res = getProp(numProto, key);
			if (res != Val.EXC()) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
				var dup = false;
				for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
					if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == -1) { dup = true; break; }
				}
				if (!dup && cnt < Val.PIC_MAX_WAYS) {
					var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
					Mem.setI32(ic, off, -1); // sentinel: Number.prototype hit
					Mem.setI32(ic, off + 4, -1);
					Mem.setI64(ic, off + 8, res);
					Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
					Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
				}
			}
			return res;
		}
		return getProp(v, key);
	}

	// Fast 4-way polymorphic SET_PROP IC
	public static function setPropIC(v:I64, ic:Ptr, val:I64):I64 {
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						if (Mem.getI32(ic, off) == sid) {
							var sl = Mem.getI32(ic, off + 4);
							var dstSh = Ptr.ofI64(Mem.getI64(ic, off + 8));
							if (dstSh.isNull()) {
								Heap.objSetSlot(o, sl, val);
								if (Val.isFn(val)) Heap.bumpEpoch();
								return val;
							} else {
								Heap.objEnsureCap(o, sl + 1);
								Mem.setPtr(o, Val.OBJ_SHAPE, dstSh);
								Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(dstSh, Val.SH_ID));
								Heap.objSetSlot(o, sl, val);
								if (Val.isFn(val)) Heap.bumpEpoch();
								return val;
							}
						}
					}
				}
			}
		}
		return setPropICSlow(v, ic, val);
	}

	@:noInline
	public static function setPropICSlow(v:I64, ic:Ptr, val:I64):I64 {
		var key = Mem.getPtr(ic, Val.PIC_NAME);
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var oldSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (oldSid != 0) {
				var sl = objSetOwn(o, key, val);
				var newSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
				if (sl >= 0 && newSid != 0) {
					var dstSh = newSid != oldSid ? Mem.getPtr(o, Val.OBJ_SHAPE) : Ptr.nil();
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, oldSid);
						Mem.setI32(ic, off + 4, sl);
						Mem.setI64(ic, off + 8, dstSh.toI64());
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					} else {
						Mem.setI32(ic, Val.PIC_COUNT, Val.PIC_MAX_WAYS + 1);
					}
				}
				if (Val.isFn(val)) Heap.bumpEpoch();
				return val;
			}
		}
		return setProp(v, key, val);
	}

	// ---- Element Operations ----

	public static inline function getElemIC(obj:I64, key:I64, eic:Ptr):I64 {
		if (Val.isArr(obj) && Val.isInt(key)) {
			var a = Val.asPtr(obj);
			var idx = Val.asInt(key);
			var kind = Mem.getI32(a, Val.ARR_KIND);
			if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << kind));
			return Heap.arrGet(a, idx);
		}
		return getElemSlow(obj, key, eic);
	}

	@:noInline
	public static function getElemSlow(obj:I64, key:I64, eic:Ptr):I64 {
		if (Val.isArr(obj)) {
			var a = Val.asPtr(obj);
			if (Val.isDbl(key)) {
				var f = Val.asDbl(key);
				var idx = Std.int(f);
				if ((idx : Float) == f && idx >= 0) {
					if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << Mem.getI32(a, Val.ARR_KIND)));
					return Heap.arrGet(a, idx);
				}
			}
			var ks = toStrPtr(key);
			if (hasExc) return Val.EXC();
			var idx = parseArrayIdx(ks);
			if (idx >= 0) return Heap.arrGet(a, idx);
			return getProp(obj, Heap.internStr(ks));
		}
		if (Val.isStr(obj) && Val.isNum(key)) {
			if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << 13));
			var s = Val.asPtr(obj);
			var idx = Val.isInt(key) ? Val.asInt(key) : Std.int(Val.asDbl(key));
			if (idx >= 0 && idx < Heap.strLen(s)) {
				var ch = Mem.getU8(s, Val.STR_DATA + idx);
				if (ch < 128) return Val.ofStr(Mem.getPtr(Heap.ascii1, ch * 8));
				return Val.ofStr(Heap.makeStrBytes(s.add(Val.STR_DATA + idx), 1));
			}
			return Val.UNDEF();
		}
		if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << 12));
		// Fast path for Dict-mode objects (e.g. Object.create(null) word counters): skip global interning!
		if (Val.isObj(obj)) {
			var o = Val.asPtr(obj);
			if (Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0) {
				var ks = Val.isStr(key) ? Val.asPtr(key) : toStrPtr(key);
				if (hasExc) return Val.EXC();
				var r = Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), ks);
				if (r != Val.HOLE()) return r;
				var pv = Mem.getI64(o, Val.OBJ_PROTO);
				return Val.isObj(pv) ? getProp(pv, Heap.internStr(ks)) : Val.UNDEF();
			}
		}
		var ks = toStrPtr(key);
		if (hasExc) return Val.EXC();
		return getProp(obj, Heap.internStr(ks));
	}

	public static inline function setElemIC(obj:I64, key:I64, val:I64, eic:Ptr):I64 {
		if (Val.isArr(obj) && Val.isInt(key)) {
			var a = Val.asPtr(obj);
			var idx = Val.asInt(key);
			if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << Mem.getI32(a, Val.ARR_KIND)));
			Heap.arrSet(a, idx, val);
			return val;
		}
		return setElemSlow(obj, key, val, eic);
	}

	@:noInline
	public static function setElemSlow(obj:I64, key:I64, val:I64, eic:Ptr):I64 {
		if (Val.isArr(obj)) {
			var a = Val.asPtr(obj);
			if (Val.isDbl(key)) {
				var f = Val.asDbl(key);
				var idx = Std.int(f);
				if ((idx : Float) == f && idx >= 0) {
					Heap.arrSet(a, idx, val);
					return val;
				}
			}
			var ks = toStrPtr(key);
			if (hasExc) return Val.EXC();
			var idx = parseArrayIdx(ks);
			if (idx >= 0) {
				Heap.arrSet(a, idx, val);
				return val;
			}
			return setProp(obj, Heap.internStr(ks), val);
		}
		if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << 12));
		if (Val.isObj(obj)) {
			var o = Val.asPtr(obj);
			if (Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0) {
				var ks = Val.isStr(key) ? Val.asPtr(key) : toStrPtr(key);
				if (hasExc) return Val.EXC();
				Heap.dictSet(Mem.getPtr(o, Val.OBJ_SHAPE), ks, val);
				return val;
			}
		}
		var ks = toStrPtr(key);
		if (hasExc) return Val.EXC();
		return setProp(obj, Heap.internStr(ks), val);
	}

	public static function delElem(obj:I64, key:I64):I64 {
		if (Val.isObj(obj)) {
			var o = Val.asPtr(obj);
			var ks = toStrPtr(key);
			if (hasExc) return Val.EXC();
			var ik = Heap.internStr(ks);
			if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) {
				if (Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), ik) < 0) return Val.TRUE();
				Heap.objToDict(o);
			}
			Heap.dictDel(Mem.getPtr(o, Val.OBJ_SHAPE), ik);
			return Val.TRUE();
		}
		if (Val.isArr(obj) && Val.isInt(key)) {
			var a = Val.asPtr(obj);
			var idx = Val.asInt(key);
			if (idx >= 0 && idx < Mem.getI32(a, Val.ARR_LEN)) {
				Heap.arrTransition(a, Val.ELEM_HOLEY);
				Mem.setI64(Mem.getPtr(a, Val.ARR_DATA), idx * 8, Val.HOLE());
			}
			return Val.TRUE();
		}
		return Val.TRUE();
	}

	static function parseArrayIdx(s:Ptr):Int {
		var len = Heap.strLen(s);
		if (len <= 0 || len > 9) return -1;
		var d = s.add(Val.STR_DATA);
		var c0 = Mem.getU8(d, 0);
		if (c0 == 48) return len == 1 ? 0 : -1;
		if (c0 < 49 || c0 > 57) return -1;
		var n = c0 - 48;
		for (i in 1...len) {
			var c = Mem.getU8(d, i);
			if (c < 48 || c > 57) return -1;
			n = n * 10 + (c - 48);
		}
		return n;
	}

	// ---- Conversions & Operators ----

	public static inline function truthy(v:I64):Bool {
		if (Val.isInt(v)) return Val.asInt(v) != 0;
		if (Val.isDbl(v)) {
			var f = Val.asDbl(v);
			return f == f && f != 0.0;
		}
		if (v == Val.FALSE() || v == Val.NULL() || v == Val.UNDEF() || v == Val.HOLE()) return false;
		if (v == Val.TRUE()) return true;
		if (Val.isStr(v)) return Heap.strLen(Val.asPtr(v)) > 0;
		return true;
	}

	public static function toNum(v:I64):Float {
		if (Val.isInt(v)) return (Val.asInt(v) : Float);
		if (Val.isDbl(v)) return Val.asDbl(v);
		if (v == Val.UNDEF()) return Math.NaN;
		if (v == Val.NULL() || v == Val.FALSE()) return 0.0;
		if (v == Val.TRUE()) return 1.0;
		if (Val.isStr(v)) return strToNum(Val.asPtr(v));
		if (Val.isObj(v) || Val.isArr(v)) {
			var s = toStrPtr(v);
			if (hasExc) return Math.NaN;
			return strToNum(s);
		}
		return Math.NaN;
	}

	public static function toInt32(v:I64):Int {
		if (Val.isInt(v)) return Val.asInt(v);
		var f = toNum(v);
		if (f != f || f == 0.0 || f == Math.POSITIVE_INFINITY || f == Math.NEGATIVE_INFINITY) return 0;
		var t = f < 0 ? Math.fceil(f) : Math.ffloor(f);
		var m = t % 4294967296.0;
		if (m < 0) m += 4294967296.0;
		if (m >= 2147483648.0) m -= 4294967296.0;
		return Std.int(m);
	}

	public static function strToNum(s:Ptr):Float {
		var hs = StringTools.trim(Heap.toHx(s));
		if (hs.length == 0) return 0.0;
		if (hs == "Infinity" || hs == "+Infinity") return Math.POSITIVE_INFINITY;
		if (hs == "-Infinity") return Math.NEGATIVE_INFINITY;
		if (StringTools.startsWith(hs, "0x") || StringTools.startsWith(hs, "0X")) {
			var r = Std.parseInt(hs);
			return r == null ? Math.NaN : (r : Float);
		}
		// Validate characters so "12abc" -> NaN
		var i = 0, n = hs.length;
		if (hs.charCodeAt(i) == 43 || hs.charCodeAt(i) == 45) i++;
		var digs = 0;
		while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; digs++; }
		if (i < n && hs.charCodeAt(i) == 46) {
			i++;
			while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; digs++; }
		}
		if (digs == 0) return Math.NaN;
		if (i < n && (hs.charCodeAt(i) == 101 || hs.charCodeAt(i) == 69)) {
			i++;
			if (i < n && (hs.charCodeAt(i) == 43 || hs.charCodeAt(i) == 45)) i++;
			var ed = 0;
			while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; ed++; }
			if (ed == 0) return Math.NaN;
		}
		if (i != n) return Math.NaN;
		return Std.parseFloat(hs);
	}

	public static function intToStrPtr(n:Int):Ptr {
		if (n >= -128 && n < 1024) return Mem.getPtr(smallIntStrs, (n + 128) * 8);
		var buf = Mem.stack(16);
		var neg = n < 0;
		var u:I64 = neg ? -(n : I64) : (n : I64);
		var pos = 15;
		while (u > (0 : I64)) {
			var d = (u % (10 : I64)).toInt();
			Mem.setI8(buf, pos--, 48 + d);
			u = u / (10 : I64);
		}
		if (neg) Mem.setI8(buf, pos--, 45);
		var start = pos + 1;
		return Heap.makeStrBytes(buf.add(start), 16 - start);
	}

	public static function toStrPtr(v:I64):Ptr {
		if (Val.isStr(v)) return Val.asPtr(v);
		if (Val.isInt(v)) return intToStrPtr(Val.asInt(v));
		if (Val.isDbl(v)) {
			var f = Val.asDbl(v);
			if (f != f) return sNaN;
			if (f == 0.0) return sZero;
			if (f == Math.POSITIVE_INFINITY) return sInf;
			if (f == Math.NEGATIVE_INFINITY) return sNegInf;
			if (f >= -2147483648.0 && f <= 2147483647.0) {
				var iv = Std.int(f);
				if ((iv : Float) == f) return intToStrPtr(iv);
			}
			return Heap.fromHx(helder.js.Numbers.text(f));
		}
		if (v == Val.UNDEF()) return sUndefined;
		if (v == Val.NULL()) return sNull;
		if (v == Val.TRUE()) return sTrue;
		if (v == Val.FALSE()) return sFalse;
		if (Val.isArr(v)) return arrJoinStr(Val.asPtr(v), Heap.internHx(","));
		if (Val.isObj(v)) {
			var ts = getProp(v, sToString);
			if (Val.isFn(ts) && Mem.getI32(Val.asPtr(ts), Val.FN_PROTO_ID) != -(B_OBJ_TOSTRING + 1)) {
				var r = callJsFn(ts, v, Ptr.nil(), 0);
				if (r == Val.EXC()) return Heap.emptyStr;
				if (Val.isStr(r)) return Val.asPtr(r);
				return toStrPtr(r);
			}
			return Heap.internHx("[object Object]");
		}
		if (Val.isFn(v)) return Heap.internHx("function () { [native code] }");
		return sUndefined;
	}

	public static inline function addVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var sum:I64 = (Val.asInt(a) : I64) + (Val.asInt(b) : I64);
			var s32 = sum.toInt();
			if ((s32 : I64) == sum) return Val.ofInt(s32);
			return Val.ofDbl((Val.asInt(a) : Float) + (Val.asInt(b) : Float));
		}
		if (Val.isNum(a) && Val.isNum(b)) {
			return Val.ofNum(Val.toNumFast(a) + Val.toNumFast(b));
		}
		return addSlow(a, b);
	}

	@:noInline
	public static function addSlow(a:I64, b:I64):I64 {
		if (Val.isStr(a) || Val.isStr(b)) {
			var sa = toStrPtr(a); if (hasExc) return Val.EXC();
			var sb = toStrPtr(b); if (hasExc) return Val.EXC();
			return Val.ofStr(Heap.concatStr(sa, sb));
		}
		if (Val.isObj(a) || Val.isArr(a) || Val.isObj(b) || Val.isArr(b)) {
			var sa = toStrPtr(a); if (hasExc) return Val.EXC();
			var sb = toStrPtr(b); if (hasExc) return Val.EXC();
			return Val.ofStr(Heap.concatStr(sa, sb));
		}
		return Val.ofNum(toNum(a) + toNum(b));
	}

	public static inline function subVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var d:I64 = (Val.asInt(a) : I64) - (Val.asInt(b) : I64);
			var d32 = d.toInt();
			if ((d32 : I64) == d) return Val.ofInt(d32);
			return Val.ofDbl((Val.asInt(a) : Float) - (Val.asInt(b) : Float));
		}
		if (Val.isNum(a) && Val.isNum(b)) return Val.ofNum(Val.toNumFast(a) - Val.toNumFast(b));
		return Val.ofNum(toNum(a) - toNum(b));
	}

	public static inline function mulVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var ia = Val.asInt(a), ib = Val.asInt(b);
			var p:I64 = (ia : I64) * (ib : I64);
			var p32 = p.toInt();
			if ((p32 : I64) == p && (p32 != 0 || (ia >= 0 && ib >= 0))) return Val.ofInt(p32);
			return Val.ofDbl((ia : Float) * (ib : Float));
		}
		if (Val.isNum(a) && Val.isNum(b)) return Val.ofNum(Val.toNumFast(a) * Val.toNumFast(b));
		return Val.ofNum(toNum(a) * toNum(b));
	}

	public static inline function divVals(a:I64, b:I64):I64 {
		var fa = Val.isNum(a) ? Val.toNumFast(a) : toNum(a);
		var fb = Val.isNum(b) ? Val.toNumFast(b) : toNum(b);
		return Val.ofNum(fa / fb);
	}

	public static function modVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var ia = Val.asInt(a), ib = Val.asInt(b);
			if (ib != 0 && !(ia == -2147483647 - 1 && ib == -1)) {
				var r = ia % ib;
				if (r != 0 || ia >= 0) return Val.ofInt(r);
			}
		}
		var fa = Val.isNum(a) ? Val.toNumFast(a) : toNum(a);
		var fb = Val.isNum(b) ? Val.toNumFast(b) : toNum(b);
		return Val.ofNum(fa % fb);
	}

	public static inline function strictEq(a:I64, b:I64):Bool {
		if (a == b) {
			if (Val.isDbl(a)) {
				var f = Val.asDbl(a);
				return f == f;
			}
			return true;
		}
		if (Val.isNum(a) && Val.isNum(b)) return Val.toNumFast(a) == Val.toNumFast(b);
		if (Val.isStr(a) && Val.isStr(b)) return Heap.strEq(Val.asPtr(a), Val.asPtr(b));
		return false;
	}

	public static function looseEq(a:I64, b:I64):Bool {
		if (strictEq(a, b)) return true;
		if (Val.isNullish(a) && Val.isNullish(b)) return true;
		if (Val.isNullish(a) || Val.isNullish(b)) return false;
		if (Val.isNum(a) && Val.isStr(b)) return Val.toNumFast(a) == strToNum(Val.asPtr(b));
		if (Val.isStr(a) && Val.isNum(b)) return strToNum(Val.asPtr(a)) == Val.toNumFast(b);
		if (Val.isBool(a)) return looseEq(Val.ofInt(a == Val.TRUE() ? 1 : 0), b);
		if (Val.isBool(b)) return looseEq(a, Val.ofInt(b == Val.TRUE() ? 1 : 0));
		return false;
	}

	// op: 0=lt, 1=lte, 2=gt, 3=gte
	public static inline function relCmp(a:I64, b:I64, op:Int):Bool {
		if (Val.isInt(a) && Val.isInt(b)) {
			var ia = Val.asInt(a), ib = Val.asInt(b);
			return switch op { case 0: ia < ib; case 1: ia <= ib; case 2: ia > ib; case _: ia >= ib; };
		}
		if (Val.isNum(a) && Val.isNum(b)) {
			var fa = Val.toNumFast(a), fb = Val.toNumFast(b);
			return switch op { case 0: fa < fb; case 1: fa <= fb; case 2: fa > fb; case _: fa >= fb; };
		}
		return relCmpSlow(a, b, op);
	}

	@:noInline
	static function relCmpSlow(a:I64, b:I64, op:Int):Bool {
		if (Val.isStr(a) && Val.isStr(b)) {
			var c = Heap.strCmp(Val.asPtr(a), Val.asPtr(b));
			return switch op { case 0: c < 0; case 1: c <= 0; case 2: c > 0; case _: c >= 0; };
		}
		var fa = toNum(a), fb = toNum(b);
		return switch op { case 0: fa < fb; case 1: fa <= fb; case 2: fa > fb; case _: fa >= fb; };
	}

	public static function typeofVal(v:I64):I64 {
		if (Val.isNum(v)) return Val.ofStr(sNumber);
		if (Val.isStr(v)) return Val.ofStr(sString);
		if (v == Val.UNDEF()) return Val.ofStr(sUndefined);
		if (v == Val.TRUE() || v == Val.FALSE()) return Val.ofStr(sBoolean);
		if (Val.isFn(v)) return Val.ofStr(sFunction);
		return Val.ofStr(sObject);
	}

	public static function inOp(key:I64, obj:I64):Bool {
		if (Val.isArr(obj)) {
			var a = Val.asPtr(obj);
			if (Val.isInt(key)) {
				var i = Val.asInt(key);
				if (i >= 0 && i < Mem.getI32(a, Val.ARR_LEN)) {
					if (Mem.getI32(a, Val.ARR_KIND) == Val.ELEM_HOLEY)
						return Mem.getI64(Mem.getPtr(a, Val.ARR_DATA), i * 8) != Val.HOLE();
					return true;
				}
			}
			var ks = Heap.internStr(toStrPtr(key));
			if (ks == sLength) return true;
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			if (!pr.isNull() && objGetOwn(pr, ks) != Val.HOLE()) return true;
			return inOp(Val.ofStr(ks), Mem.getI64(a, Val.ARR_PROTO));
		}
		if (Val.isObj(obj)) {
			var ks = Heap.internStr(toStrPtr(key));
			var cur = Val.asPtr(obj);
			while (true) {
				if (objGetOwn(cur, ks) != Val.HOLE()) return true;
				var pv = Mem.getI64(cur, Val.OBJ_PROTO);
				if (!Val.isObj(pv)) return false;
				cur = Val.asPtr(pv);
			}
		}
		return false;
	}

	public static function instanceofOp(v:I64, ctor:I64):Bool {
		if (!Val.isFn(ctor)) return false;
		var targetProto = fnGetCtorProto(Val.asPtr(ctor));
		if (!Val.isObj(targetProto)) return false;
		var cur:I64;
		if (Val.isObj(v)) cur = Mem.getI64(Val.asPtr(v), Val.OBJ_PROTO);
		else if (Val.isArr(v)) cur = Mem.getI64(Val.asPtr(v), Val.ARR_PROTO);
		else if (Val.isFn(v)) cur = fnProto;
		else return false;
		while (Val.isObj(cur)) {
			if (cur == targetProto) return true;
			cur = Mem.getI64(Val.asPtr(cur), Val.OBJ_PROTO);
		}
		return false;
	}

	// ---- for..in with Shape.enumCache ----

	public static function getOwnKeysArr(v:I64):Ptr {
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0) {
				var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
				var ec = Mem.getPtr(sh, Val.SH_ENUM);
				if (!ec.isNull()) return ec;
				var cnt = Mem.getI32(sh, Val.SH_COUNT);
				var arr = Heap.newArr(cnt, cnt, Val.ELEM_VAL, arrProto);
				var data = Mem.getPtr(arr, Val.ARR_DATA);
				var cur = sh;
				var pos = cnt - 1;
				while (!cur.isNull() && pos >= 0) {
					var k = Mem.getPtr(cur, Val.SH_KEY);
					if (!k.isNull()) Mem.setI64(data, (pos--) * 8, Val.ofStr(k));
					cur = Mem.getPtr(cur, Val.SH_PARENT);
				}
				Mem.setPtr(sh, Val.SH_ENUM, arr);
				return arr;
			}
			// Dict mode
			var d = Mem.getPtr(o, Val.OBJ_SHAPE);
			var oc = Mem.getI32(d, Val.DICT_OCOUNT);
			var ord = Mem.getPtr(d, Val.DICT_ORDER);
			var arr = Heap.newArr(0, Mem.getI32(d, Val.DICT_COUNT), Val.ELEM_VAL, arrProto);
			for (i in 0...oc) {
				var k = Mem.getPtr(ord, i * 8);
				if (Heap.dictGet(d, k) != Val.HOLE()) Heap.arrPush(arr, Val.ofStr(k));
			}
			return arr;
		}
		if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			var n = Mem.getI32(a, Val.ARR_LEN);
			var arr = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
			var data = Mem.getPtr(arr, Val.ARR_DATA);
			for (i in 0...n) Mem.setI64(data, i * 8, Val.ofStr(intToStrPtr(i)));
			return arr;
		}
		return Heap.newArr(0, 0, Val.ELEM_VAL, arrProto);
	}

	// ForIn iterator object: small 16-byte struct stored as TAG_OBJ? Even simpler: 16-byte Arr/Obj?
	// Store as raw Ptr tagged TAG_CELL: [0]=keysArr(Ptr), [8]=idx(i32), [12]=len(i32)
	public static function forInStart(v:I64):I64 {
		var keys = getOwnKeysArr(v);
		var it = Heap.alloc(16);
		Mem.setPtr(it, 0, keys);
		Mem.setI32(it, 8, 0);
		Mem.setI32(it, 12, Mem.getI32(keys, Val.ARR_LEN));
		return Val.ofCell(it);
	}

	public static inline function forInNext(iterVal:I64):I64 {
		var it = Val.asPtr(iterVal);
		var idx = Mem.getI32(it, 8);
		var len = Mem.getI32(it, 12);
		if (idx >= len) return Val.HOLE();
		Mem.setI32(it, 8, idx + 1);
		var keys = Mem.getPtr(it, 0);
		return Mem.getI64(Mem.getPtr(keys, Val.ARR_DATA), idx * 8);
	}

	// ---- Array.prototype.join (fast byte buffer) ----

	static var joinBuf:Ptr = Ptr.nil();
	static var joinCap:Int = 0;

	static function arrJoinStr(a:Ptr, sep:Ptr):Ptr {
		var n = Mem.getI32(a, Val.ARR_LEN);
		if (n == 0) return Heap.emptyStr;
		var sepLen = Heap.strLen(sep);
		var sepData = sep.add(Val.STR_DATA);
		if (joinCap < 1024) {
			joinCap = 4096;
			joinBuf = LibC.malloc((joinCap : I64));
		}
		var pos = 0;
		for (i in 0...n) {
			if (i > 0 && sepLen > 0) {
				if (pos + sepLen > joinCap) {
					joinCap = (pos + sepLen) * 2;
					var nb = LibC.malloc((joinCap : I64));
					for (k in 0...pos) Mem.setI8(nb, k, Mem.getU8(joinBuf, k));
					LibC.free(joinBuf);
					joinBuf = nb;
				}
				for (k in 0...sepLen) Mem.setI8(joinBuf, pos++, Mem.getU8(sepData, k));
			}
			var el = Heap.arrGet(a, i);
			if (el != Val.UNDEF() && el != Val.NULL()) {
				var s = toStrPtr(el);
				if (hasExc) return Heap.emptyStr;
				var sl = Heap.strLen(s);
				if (pos + sl > joinCap) {
					joinCap = (pos + sl) * 2 + 64;
					var nb = LibC.malloc((joinCap : I64));
					for (k in 0...pos) Mem.setI8(nb, k, Mem.getU8(joinBuf, k));
					LibC.free(joinBuf);
					joinBuf = nb;
				}
				var sd = s.add(Val.STR_DATA);
				for (k in 0...sl) Mem.setI8(joinBuf, pos++, Mem.getU8(sd, k));
			}
		}
		return Heap.makeStrBytes(joinBuf, pos);
	}

	// ---- Fast Zero-Alloc MergeSort for Array.prototype.sort ----

	static function mergeSort(vals:Ptr, tmp:Ptr, lo:Int, hi:Int, cmpFn:I64):Bool {
		var n = hi - lo;
		if (n <= 1) return true;
		var cmpArgs = Mem.stack(16);
		if (n <= 16) {
			// Insertion sort for small slices
			for (i in (lo + 1)...hi) {
				var key = Mem.getI64(vals, i * 8);
				var j = i - 1;
				while (j >= lo) {
					var cur = Mem.getI64(vals, j * 8);
					var cmp:Float;
					if (cmpFn != Val.UNDEF()) {
						Mem.setI64(cmpArgs, 0, cur);
						Mem.setI64(cmpArgs, 8, key);
						var rv = callJsFn(cmpFn, Val.UNDEF(), cmpArgs, 2);
						if (rv == Val.EXC()) return false;
						cmp = toNum(rv);
					} else {
						cmp = (Heap.strCmp(toStrPtr(cur), toStrPtr(key)) : Float);
					}
					if (cmp > 0.0) {
						Mem.setI64(vals, (j + 1) * 8, cur);
						j--;
					} else break;
				}
				Mem.setI64(vals, (j + 1) * 8, key);
			}
			return true;
		}
		var mid = (lo + hi) >> 1;
		if (!mergeSort(vals, tmp, lo, mid, cmpFn)) return false;
		if (!mergeSort(vals, tmp, mid, hi, cmpFn)) return false;
		var i = lo, j = mid, k = lo;
		while (i < mid && j < hi) {
			var vi = Mem.getI64(vals, i * 8);
			var vj = Mem.getI64(vals, j * 8);
			var cmp:Float;
			if (cmpFn != Val.UNDEF()) {
				Mem.setI64(cmpArgs, 0, vi);
				Mem.setI64(cmpArgs, 8, vj);
				var rv = callJsFn(cmpFn, Val.UNDEF(), cmpArgs, 2);
				if (rv == Val.EXC()) return false;
				cmp = toNum(rv);
			} else {
				cmp = (Heap.strCmp(toStrPtr(vi), toStrPtr(vj)) : Float);
			}
			if (cmp <= 0.0) {
				Mem.setI64(tmp, (k++) * 8, vi);
				i++;
			} else {
				Mem.setI64(tmp, (k++) * 8, vj);
				j++;
			}
		}
		while (i < mid) { Mem.setI64(tmp, (k++) * 8, Mem.getI64(vals, (i++) * 8)); }
		while (j < hi)  { Mem.setI64(tmp, (k++) * 8, Mem.getI64(vals, (j++) * 8)); }
		for (p in lo...hi) Mem.setI64(vals, p * 8, Mem.getI64(tmp, p * 8));
		return true;
	}

	// ---- Fast JSON.stringify ----

	static var jbuf:Ptr = Ptr.nil();
	static var jpos:Int = 0;
	static var jcap:Int = 0;

	static inline function jEnsure(need:Int) {
		if (jpos + need > jcap) {
			var ncap = jcap == 0 ? 1024 : jcap * 2;
			while (ncap < jpos + need) ncap <<= 1;
			var nb = LibC.malloc((ncap : I64));
			if (!jbuf.isNull()) {
				for (i in 0...jpos) Mem.setI8(nb, i, Mem.getU8(jbuf, i));
				LibC.free(jbuf);
			}
			jbuf = nb;
			jcap = ncap;
		}
	}

	static inline function jChar(c:Int) { jEnsure(1); Mem.setI8(jbuf, jpos++, c); }
	static function jBytes(p:Ptr, len:Int) {
		jEnsure(len);
		for (i in 0...len) Mem.setI8(jbuf, jpos++, Mem.getU8(p, i));
	}
	static function jStr(s:Ptr) { jBytes(s.add(Val.STR_DATA), Heap.strLen(s)); }

	static function jQuoteStr(s:Ptr) {
		var len = Heap.strLen(s);
		var d = s.add(Val.STR_DATA);
		jEnsure(len + 2);
		Mem.setI8(jbuf, jpos++, 34); // "
		for (i in 0...len) {
			var c = Mem.getU8(d, i);
			if (c == 34 || c == 92) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, c);
			} else if (c == 10) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 110);
			} else if (c == 13) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 114);
			} else if (c == 9) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 116);
			} else if (c == 8) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 98);
			} else if (c == 12) {
				jEnsure(2); Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 102);
			} else if (c < 32) {
				jEnsure(6);
				Mem.setI8(jbuf, jpos++, 92); Mem.setI8(jbuf, jpos++, 117);
				Mem.setI8(jbuf, jpos++, 48); Mem.setI8(jbuf, jpos++, 48);
				var hi = (c >> 4) & 15, lo = c & 15;
				Mem.setI8(jbuf, jpos++, hi < 10 ? 48 + hi : 87 + hi);
				Mem.setI8(jbuf, jpos++, lo < 10 ? 48 + lo : 87 + lo);
			} else {
				jEnsure(1); Mem.setI8(jbuf, jpos++, c);
			}
		}
		jEnsure(1);
		Mem.setI8(jbuf, jpos++, 34);
	}

	static function jsonStringifyVal(v:I64) {
		if (Val.isInt(v)) { jStr(intToStrPtr(Val.asInt(v))); return; }
		if (Val.isDbl(v)) {
			var f = Val.asDbl(v);
			if (f != f || f == Math.POSITIVE_INFINITY || f == Math.NEGATIVE_INFINITY) jStr(sNull);
			else jStr(toStrPtr(v));
			return;
		}
		if (v == Val.NULL()) { jStr(sNull); return; }
		if (v == Val.TRUE()) { jStr(sTrue); return; }
		if (v == Val.FALSE()) { jStr(sFalse); return; }
		if (Val.isStr(v)) { jQuoteStr(Val.asPtr(v)); return; }
		if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			var n = Mem.getI32(a, Val.ARR_LEN);
			jChar(91); // [
			for (i in 0...n) {
				if (i > 0) jChar(44);
				var el = Heap.arrGet(a, i);
				if (el == Val.UNDEF() || Val.isFn(el)) jStr(sNull);
				else jsonStringifyVal(el);
			}
			jChar(93); // ]
			return;
		}
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			jChar(123); // {
			var first = true;
			var keys = getOwnKeysArr(v);
			var n = Mem.getI32(keys, Val.ARR_LEN);
			var kd = Mem.getPtr(keys, Val.ARR_DATA);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			for (i in 0...n) {
				var k = Val.asPtr(Mem.getI64(kd, i * 8));
				var val = sid != 0 ? Heap.objGetSlot(o, i) : Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), k);
				if (val == Val.UNDEF() || val == Val.HOLE() || Val.isFn(val)) continue;
				if (!first) jChar(44);
				first = false;
				jQuoteStr(k);
				jChar(58);
				jsonStringifyVal(val);
			}
			jChar(125); // }
			return;
		}
		jStr(sNull);
	}

	// ---- Fast JSON.parse directly on raw UTF-8 Str* ----

	static var jpData:Ptr = Ptr.nil();
	static var jpPos:Int = 0;
	static var jpLen:Int = 0;

	static inline function jpSkipWs() {
		while (jpPos < jpLen) {
			var c = Mem.getU8(jpData, jpPos);
			if (c == 32 || c == 9 || c == 10 || c == 13) jpPos++;
			else break;
		}
	}

	static function jpParseStr():Ptr {
		jpPos++; // skip "
		var start = jpPos;
		var hasEsc = false;
		while (jpPos < jpLen) {
			var c = Mem.getU8(jpData, jpPos);
			if (c == 34) {
				var end = jpPos++;
				if (!hasEsc) return Heap.makeStrBytes(jpData.add(start), end - start);
				// Slow path with escapes
				var buf = LibC.malloc((end - start + 4 : I64));
				var out = 0, p = start;
				while (p < end) {
					var ch = Mem.getU8(jpData, p++);
					if (ch == 92 && p < end) {
						var e = Mem.getU8(jpData, p++);
						switch e {
							case 34 | 92 | 47: Mem.setI8(buf, out++, e);
							case 110: Mem.setI8(buf, out++, 10);
							case 114: Mem.setI8(buf, out++, 13);
							case 116: Mem.setI8(buf, out++, 9);
							case 98:  Mem.setI8(buf, out++, 8);
							case 102: Mem.setI8(buf, out++, 12);
							case 117:
								var code = 0;
								for (_ in 0...4) {
									if (p >= end) break;
									var h = Mem.getU8(jpData, p++);
									var d = h >= 48 && h <= 57 ? h - 48 : (h | 32) >= 97 && (h | 32) <= 102 ? (h | 32) - 87 : 0;
									code = (code << 4) | d;
								}
								if (code < 0x80) Mem.setI8(buf, out++, code);
								else if (code < 0x800) {
									Mem.setI8(buf, out++, 0xC0 | (code >> 6));
									Mem.setI8(buf, out++, 0x80 | (code & 0x3F));
								} else {
									Mem.setI8(buf, out++, 0xE0 | (code >> 12));
									Mem.setI8(buf, out++, 0x80 | ((code >> 6) & 0x3F));
									Mem.setI8(buf, out++, 0x80 | (code & 0x3F));
								}
							case _: Mem.setI8(buf, out++, e);
						}
					} else {
						Mem.setI8(buf, out++, ch);
					}
				}
				var r = Heap.makeStrBytes(buf, out);
				LibC.free(buf);
				return r;
			}
			if (c == 92) { hasEsc = true; jpPos += 2; }
			else jpPos++;
		}
		throwError("SyntaxError", "Unterminated string in JSON");
		return Heap.emptyStr;
	}

	static function jpParseVal():I64 {
		jpSkipWs();
		if (jpPos >= jpLen) return throwError("SyntaxError", "Unexpected end of JSON");
		var c = Mem.getU8(jpData, jpPos);
		if (c == 34) {
			var s = jpParseStr();
			return hasExc ? Val.EXC() : Val.ofStr(s);
		}
		if (c == 123) { // {
			jpPos++;
			var o = Heap.newObj(objProto);
			jpSkipWs();
			if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 125) { jpPos++; return Val.ofObj(o); }
			while (true) {
				jpSkipWs();
				if (jpPos >= jpLen || Mem.getU8(jpData, jpPos) != 34) return throwError("SyntaxError", "Expected property name in JSON");
				var ks = jpParseStr();
				if (hasExc) return Val.EXC();
				jpSkipWs();
				if (jpPos >= jpLen || Mem.getU8(jpData, jpPos) != 58) return throwError("SyntaxError", "Expected ':' in JSON");
				jpPos++;
				var val = jpParseVal();
				if (val == Val.EXC()) return val;
				objSetOwn(o, Heap.internStr(ks), val);
				jpSkipWs();
				if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 44) { jpPos++; continue; }
				if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 125) { jpPos++; return Val.ofObj(o); }
				return throwError("SyntaxError", "Expected ',' or '}' in JSON");
			}
		}
		if (c == 91) { // [
			jpPos++;
			var a = Heap.newArr(0, 4, Val.ELEM_INT, arrProto);
			jpSkipWs();
			if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 93) { jpPos++; return Val.ofArr(a); }
			while (true) {
				var val = jpParseVal();
				if (val == Val.EXC()) return val;
				Heap.arrPush(a, val);
				jpSkipWs();
				if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 44) { jpPos++; continue; }
				if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 93) { jpPos++; return Val.ofArr(a); }
				return throwError("SyntaxError", "Expected ',' or ']' in JSON");
			}
		}
		if (c == 116 && jpPos + 4 <= jpLen && Mem.getU8(jpData, jpPos + 1) == 114 && Mem.getU8(jpData, jpPos + 2) == 117 && Mem.getU8(jpData, jpPos + 3) == 101) {
			jpPos += 4; return Val.TRUE();
		}
		if (c == 102 && jpPos + 5 <= jpLen && Mem.getU8(jpData, jpPos + 1) == 97 && Mem.getU8(jpData, jpPos + 2) == 108 && Mem.getU8(jpData, jpPos + 3) == 115 && Mem.getU8(jpData, jpPos + 4) == 101) {
			jpPos += 5; return Val.FALSE();
		}
		if (c == 110 && jpPos + 4 <= jpLen && Mem.getU8(jpData, jpPos + 1) == 117 && Mem.getU8(jpData, jpPos + 2) == 108 && Mem.getU8(jpData, jpPos + 3) == 108) {
			jpPos += 4; return Val.NULL();
		}
		if (c == 45 || (c >= 48 && c <= 57)) {
			var start = jpPos;
			var neg = c == 45;
			if (neg) jpPos++;
			var isFloat = false;
			var iv:I64 = (0 : I64);
			var digs = 0;
			while (jpPos < jpLen) {
				var ch = Mem.getU8(jpData, jpPos);
				if (ch >= 48 && ch <= 57) {
					iv = iv * (10 : I64) + ((ch - 48) : I64);
					digs++;
					jpPos++;
				} else break;
			}
			if (digs == 0) return throwError("SyntaxError", "Invalid number in JSON");
			if (jpPos < jpLen && Mem.getU8(jpData, jpPos) == 46) {
				isFloat = true;
				jpPos++;
				while (jpPos < jpLen && Mem.getU8(jpData, jpPos) >= 48 && Mem.getU8(jpData, jpPos) <= 57) jpPos++;
			}
			if (jpPos < jpLen && (Mem.getU8(jpData, jpPos) == 101 || Mem.getU8(jpData, jpPos) == 69)) {
				isFloat = true;
				jpPos++;
				if (jpPos < jpLen && (Mem.getU8(jpData, jpPos) == 43 || Mem.getU8(jpData, jpPos) == 45)) jpPos++;
				while (jpPos < jpLen && Mem.getU8(jpData, jpPos) >= 48 && Mem.getU8(jpData, jpPos) <= 57) jpPos++;
			}
			if (!isFloat && digs <= 9) {
				var n = neg ? -iv.toInt() : iv.toInt();
				if (neg && n == 0) return Val.ofDbl(-0.0);
				return Val.ofInt(n);
			}
			var tmp = Heap.makeStrBytes(jpData.add(start), jpPos - start);
			return Val.ofNum(Std.parseFloat(Heap.toHx(tmp)));
		}
		return throwError("SyntaxError", "Unexpected token in JSON");
	}

	// ---- Native Builtin Dispatcher ----

	static inline function argAt(args:Ptr, argc:Int, idx:Int):I64 {
		return idx < argc ? Mem.getI64(args, idx * 8) : Val.UNDEF();
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		switch bid {
			case B_CONSOLE_LOG:
				var out = new StringBuf();
				for (i in 0...argc) {
					if (i > 0) out.addChar(32);
					var s = toStrPtr(Mem.getI64(args, i * 8));
					if (hasExc) return Val.EXC();
					out.add(Heap.toHx(s));
				}
				Sys.println(out.toString());
				return Val.UNDEF();

			// ---- Math ----
			case B_MATH_ABS:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) {
					var x = Val.asInt(a);
					if (x == -2147483647 - 1) return Val.ofDbl(2147483648.0);
					return Val.ofInt(x < 0 ? -x : x);
				}
				return Val.ofNum(Math.abs(toNum(a)));
			case B_MATH_FLOOR:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return a;
				return Val.ofNum(Math.ffloor(toNum(a)));
			case B_MATH_CEIL:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return a;
				return Val.ofNum(Math.fceil(toNum(a)));
			case B_MATH_ROUND:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return a;
				var f = toNum(a);
				if (f != f || f == 0.0 || f == Math.POSITIVE_INFINITY || f == Math.NEGATIVE_INFINITY) return Val.ofDbl(f);
				return Val.ofNum(Math.ffloor(f + 0.5));
			case B_MATH_TRUNC:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return a;
				var f = toNum(a);
				return Val.ofNum(f < 0 ? Math.fceil(f) : Math.ffloor(f));
			case B_MATH_SQRT:
				return Val.ofNum(Math.sqrt(toNum(argAt(args, argc, 0))));
			case B_MATH_SIN:
				return Val.ofNum(Math.sin(toNum(argAt(args, argc, 0))));
			case B_MATH_COS:
				return Val.ofNum(Math.cos(toNum(argAt(args, argc, 0))));
			case B_MATH_TAN:
				return Val.ofNum(Math.tan(toNum(argAt(args, argc, 0))));
			case B_MATH_ATAN2:
				return Val.ofNum(Math.atan2(toNum(argAt(args, argc, 0)), toNum(argAt(args, argc, 1))));
			case B_MATH_EXP:
				return Val.ofNum(Math.exp(toNum(argAt(args, argc, 0))));
			case B_MATH_LOG:
				return Val.ofNum(Math.log(toNum(argAt(args, argc, 0))));
			case B_MATH_POW:
				return Val.ofNum(Math.pow(toNum(argAt(args, argc, 0)), toNum(argAt(args, argc, 1))));
			case B_MATH_MIN:
				if (argc == 0) return Val.ofDbl(Math.POSITIVE_INFINITY);
				if (argc == 2) {
					var a = Mem.getI64(args, 0), b = Mem.getI64(args, 8);
					if (Val.isInt(a) && Val.isInt(b)) return Val.asInt(a) < Val.asInt(b) ? a : b;
					var fa = toNum(a), fb = toNum(b);
					if (fa != fa || fb != fb) return Val.CANON_NAN();
					return Val.ofNum(fa < fb ? fa : fb);
				}
				var best = toNum(Mem.getI64(args, 0));
				for (i in 1...argc) {
					var f = toNum(Mem.getI64(args, i * 8));
					if (f != f) return Val.CANON_NAN();
					if (f < best) best = f;
				}
				return Val.ofNum(best);
			case B_MATH_MAX:
				if (argc == 0) return Val.ofDbl(Math.NEGATIVE_INFINITY);
				if (argc == 2) {
					var a = Mem.getI64(args, 0), b = Mem.getI64(args, 8);
					if (Val.isInt(a) && Val.isInt(b)) return Val.asInt(a) > Val.asInt(b) ? a : b;
					var fa = toNum(a), fb = toNum(b);
					if (fa != fa || fb != fb) return Val.CANON_NAN();
					return Val.ofNum(fa > fb ? fa : fb);
				}
				var best = toNum(Mem.getI64(args, 0));
				for (i in 1...argc) {
					var f = toNum(Mem.getI64(args, i * 8));
					if (f != f) return Val.CANON_NAN();
					if (f > best) best = f;
				}
				return Val.ofNum(best);
			case B_MATH_IMUL:
				return Val.ofInt(toInt32(argAt(args, argc, 0)) * toInt32(argAt(args, argc, 1)));
			case B_MATH_CLZ32:
				var u = toInt32(argAt(args, argc, 0));
				if (u == 0) return Val.ofInt(32);
				var n = 0;
				while ((u & 0x80000000) == 0) { n++; u <<= 1; }
				return Val.ofInt(n);
			case B_MATH_FROUND:
				return Val.ofDbl(Mem.bitsF32(Mem.f32Bits(toNum(argAt(args, argc, 0)))));
			case B_MATH_SIGN:
				var f = toNum(argAt(args, argc, 0));
				return f != f ? Val.CANON_NAN() : f > 0 ? Val.ofInt(1) : f < 0 ? Val.ofInt(-1) : Val.ofDbl(f);
			case B_MATH_RANDOM:
				return Val.ofDbl(Math.random());

			// ---- Array ----
			case B_ARR_PUSH:
				if (!Val.isArr(self)) return Val.ofInt(0);
				var a = Val.asPtr(self);
				if (argc == 1) return Val.ofInt(Heap.arrPush(a, Mem.getI64(args, 0)));
				var nl = Mem.getI32(a, Val.ARR_LEN);
				for (i in 0...argc) nl = Heap.arrPush(a, Mem.getI64(args, i * 8));
				return Val.ofInt(nl);
			case B_ARR_POP:
				if (!Val.isArr(self)) return Val.UNDEF();
				return Heap.arrPop(Val.asPtr(self));
			case B_ARR_SHIFT:
				if (!Val.isArr(self)) return Val.UNDEF();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				if (n == 0) return Val.UNDEF();
				var first = Heap.arrGet(a, 0);
				for (i in 1...n) Heap.arrSet(a, i - 1, Heap.arrGet(a, i));
				Mem.setI32(a, Val.ARR_LEN, n - 1);
				return first;
			case B_ARR_UNSHIFT:
				if (!Val.isArr(self)) return Val.ofInt(0);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var nl = n + argc;
				if (argc > 0) {
					Heap.arrTransition(a, Val.ELEM_VAL);
					Heap.arrGrow(a, nl);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					var i = n - 1;
					while (i >= 0) { Mem.setI64(d, (i + argc) * 8, Mem.getI64(d, i * 8)); i--; }
					for (k in 0...argc) Mem.setI64(d, k * 8, Mem.getI64(args, k * 8));
					Mem.setI32(a, Val.ARR_LEN, nl);
				}
				return Val.ofInt(nl);
			case B_ARR_SLICE:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, arrProto));
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var s = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n;
				if (e > n) e = n;
				var len = e > s ? e - s : 0;
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var resKind = kind < Val.ELEM_U8 ? kind : Val.ELEM_VAL;
				var out = Heap.newArr(len, len, resKind, arrProto);
				for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(a, s + i));
				return Val.ofArr(out);
			case B_ARR_SPLICE:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_VAL, arrProto));
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var s = argc > 0 ? toInt32(argAt(args, argc, 0)) : 0;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (s > n) s = n;
				var del = argc > 1 ? toInt32(argAt(args, argc, 1)) : (n - s);
				if (del < 0) del = 0;
				if (del > n - s) del = n - s;
				var ins = argc > 2 ? argc - 2 : 0;
				var rem = Heap.newArr(del, del, Val.ELEM_VAL, arrProto);
				for (i in 0...del) Heap.arrSet(rem, i, Heap.arrGet(a, s + i));
				Heap.arrTransition(a, Val.ELEM_VAL);
				var nl = n - del + ins;
				Heap.arrGrow(a, nl);
				var d = Mem.getPtr(a, Val.ARR_DATA);
				if (ins < del) {
					for (i in (s + del)...n) Mem.setI64(d, (i - del + ins) * 8, Mem.getI64(d, i * 8));
				} else if (ins > del) {
					var i = n - 1;
					while (i >= s + del) { Mem.setI64(d, (i - del + ins) * 8, Mem.getI64(d, i * 8)); i--; }
				}
				for (i in 0...ins) Mem.setI64(d, (s + i) * 8, Mem.getI64(args, (i + 2) * 8));
				Mem.setI32(a, Val.ARR_LEN, nl);
				return Val.ofArr(rem);
			case B_ARR_CONCAT:
				var out = Heap.newArr(0, 8, Val.ELEM_INT, arrProto);
				if (Val.isArr(self)) {
					var a = Val.asPtr(self);
					var n = Mem.getI32(a, Val.ARR_LEN);
					for (i in 0...n) Heap.arrPush(out, Heap.arrGet(a, i));
				} else Heap.arrPush(out, self);
				for (k in 0...argc) {
					var v = Mem.getI64(args, k * 8);
					if (Val.isArr(v)) {
						var b = Val.asPtr(v);
						var m = Mem.getI32(b, Val.ARR_LEN);
						for (i in 0...m) Heap.arrPush(out, Heap.arrGet(b, i));
					} else Heap.arrPush(out, v);
				}
				return Val.ofArr(out);
			case B_ARR_JOIN:
				if (!Val.isArr(self)) return Val.ofStr(Heap.emptyStr);
				var sep = (argc > 0 && argAt(args, argc, 0) != Val.UNDEF()) ? toStrPtr(argAt(args, argc, 0)) : Heap.internHx(",");
				if (hasExc) return Val.EXC();
				return Val.ofStr(arrJoinStr(Val.asPtr(self), sep));
			case B_ARR_INDEXOF:
				if (!Val.isArr(self)) return Val.ofInt(-1);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var needle = argAt(args, argc, 0);
				var from = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (from < 0) from = n + from < 0 ? 0 : n + from;
				for (i in from...n) if (strictEq(Heap.arrGet(a, i), needle)) return Val.ofInt(i);
				return Val.ofInt(-1);
			case B_ARR_LASTIDX:
				if (!Val.isArr(self)) return Val.ofInt(-1);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var needle = argAt(args, argc, 0);
				var from = argc > 1 ? toInt32(argAt(args, argc, 1)) : n - 1;
				if (from < 0) from = n + from;
				if (from >= n) from = n - 1;
				var i = from;
				while (i >= 0) { if (strictEq(Heap.arrGet(a, i), needle)) return Val.ofInt(i); i--; }
				return Val.ofInt(-1);
			case B_ARR_INCLUDES:
				if (!Val.isArr(self)) return Val.FALSE();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var needle = argAt(args, argc, 0);
				var from = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (from < 0) from = n + from < 0 ? 0 : n + from;
				for (i in from...n) {
					var el = Heap.arrGet(a, i);
					if (strictEq(el, needle) || (Val.isDbl(el) && Val.isDbl(needle) && Val.asDbl(el) != Val.asDbl(el) && Val.asDbl(needle) != Val.asDbl(needle)))
						return Val.TRUE();
				}
				return Val.FALSE();
			case B_ARR_REVERSE:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var i = 0, j = n - 1;
				while (i < j) {
					var t = Heap.arrGet(a, i);
					Heap.arrSet(a, i, Heap.arrGet(a, j));
					Heap.arrSet(a, j, t);
					i++; j--;
				}
				return self;
			case B_ARR_FILL | B_TA_FILL:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var v = argAt(args, argc, 0);
				var s = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0;
				var e = argc > 2 && argAt(args, argc, 2) != Val.UNDEF() ? toInt32(argAt(args, argc, 2)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n;
				if (e > n) e = n;
				var kind = Mem.getI32(a, Val.ARR_KIND);
				// Whole-array fill of a holey array restores packed INT or DBL!
				if (kind == Val.ELEM_HOLEY && s == 0 && e == n && n > 0) {
					if (Val.isInt(v)) {
						var old = Mem.getPtr(a, Val.ARR_DATA);
						var neu = Heap.rawAlloc(n * 4);
						var iv = Val.asInt(v);
						for (i in 0...n) Mem.setI32(neu, i * 4, iv);
						Heap.rawFree(old);
						Mem.setPtr(a, Val.ARR_DATA, neu);
						Mem.setI32(a, Val.ARR_CAP, n);
						Mem.setI32(a, Val.ARR_KIND, Val.ELEM_INT);
						return self;
					} else if (Val.isDbl(v)) {
						var fv = Val.asDbl(v);
						var d = Mem.getPtr(a, Val.ARR_DATA);
						for (i in 0...n) Mem.setF64(d, i * 8, fv);
						Mem.setI32(a, Val.ARR_KIND, Val.ELEM_DBL);
						return self;
					}
				}
				if (kind == Val.ELEM_INT && Val.isInt(v)) {
					var iv = Val.asInt(v);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					for (i in s...e) Mem.setI32(d, i * 4, iv);
				} else if ((kind == Val.ELEM_DBL || kind == Val.ELEM_F64) && Val.isNum(v)) {
					var fv = Val.toNumFast(v);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					for (i in s...e) Mem.setF64(d, i * 8, fv);
				} else {
					for (i in s...e) Heap.arrSet(a, i, v);
				}
				return self;
			case B_ARR_MAP:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, arrProto));
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var out = Heap.newArr(0, n, Val.ELEM_INT, arrProto);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					Mem.setI64(ca, 0, Heap.arrGet(a, i));
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					Heap.arrPush(out, r);
				}
				return Val.ofArr(out);
			case B_ARR_FILTER:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, arrProto));
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var out = Heap.newArr(0, n < 8 ? n : 8, Val.ELEM_INT, arrProto);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					var el = Heap.arrGet(a, i);
					Mem.setI64(ca, 0, el);
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					if (truthy(r)) Heap.arrPush(out, el);
				}
				return Val.ofArr(out);
			case B_ARR_REDUCE:
				if (!Val.isArr(self)) return Val.UNDEF();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var start = 0;
				var acc:I64;
				if (argc >= 2) acc = Mem.getI64(args, 8);
				else {
					if (n == 0) return throwError("TypeError", "Reduce of empty array with no initial value");
					acc = Heap.arrGet(a, 0);
					start = 1;
				}
				var ca = Mem.stack(32);
				for (i in start...n) {
					Mem.setI64(ca, 0, acc);
					Mem.setI64(ca, 8, Heap.arrGet(a, i));
					Mem.setI64(ca, 16, Val.ofInt(i));
					Mem.setI64(ca, 24, self);
					acc = callJsFn(cb, Val.UNDEF(), ca, 4);
					if (acc == Val.EXC()) return acc;
				}
				return acc;
			case B_ARR_FOREACH:
				if (!Val.isArr(self)) return Val.UNDEF();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					Mem.setI64(ca, 0, Heap.arrGet(a, i));
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
				}
				return Val.UNDEF();
			case B_ARR_SOME:
				if (!Val.isArr(self)) return Val.FALSE();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					Mem.setI64(ca, 0, Heap.arrGet(a, i));
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					if (truthy(r)) return Val.TRUE();
				}
				return Val.FALSE();
			case B_ARR_EVERY:
				if (!Val.isArr(self)) return Val.TRUE();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					Mem.setI64(ca, 0, Heap.arrGet(a, i));
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					if (!truthy(r)) return Val.FALSE();
				}
				return Val.TRUE();
			case B_ARR_FIND:
				if (!Val.isArr(self)) return Val.UNDEF();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					var el = Heap.arrGet(a, i);
					Mem.setI64(ca, 0, el);
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					if (truthy(r)) return el;
				}
				return Val.UNDEF();
			case B_ARR_FINDIDX:
				if (!Val.isArr(self)) return Val.ofInt(-1);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var cb = argAt(args, argc, 0);
				var ca = Mem.stack(24);
				for (i in 0...n) {
					Mem.setI64(ca, 0, Heap.arrGet(a, i));
					Mem.setI64(ca, 8, Val.ofInt(i));
					Mem.setI64(ca, 16, self);
					var r = callJsFn(cb, Val.UNDEF(), ca, 3);
					if (r == Val.EXC()) return r;
					if (truthy(r)) return Val.ofInt(i);
				}
				return Val.ofInt(-1);
			case B_ARR_SORT:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				if (n <= 1) return self;
				var cmpFn = argAt(args, argc, 0);
				// Copy into Val buffer (or sort in-place if ELEM_VAL)
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var vals = kind == Val.ELEM_VAL ? Mem.getPtr(a, Val.ARR_DATA) : LibC.malloc((n * 8 : I64));
				if (kind != Val.ELEM_VAL) {
					for (i in 0...n) Mem.setI64(vals, i * 8, Heap.arrGet(a, i));
				}
				var tmp = LibC.malloc((n * 8 : I64));
				var ok = mergeSort(vals, tmp, 0, n, cmpFn);
				LibC.free(tmp);
				if (kind != Val.ELEM_VAL) {
					if (ok) {
						for (i in 0...n) Heap.arrSet(a, i, Mem.getI64(vals, i * 8));
					}
					LibC.free(vals);
				}
				return ok ? self : Val.EXC();
			case B_ARR_FLAT:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_VAL, arrProto));
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var out = Heap.newArr(0, n, Val.ELEM_INT, arrProto);
				for (i in 0...n) {
					var el = Heap.arrGet(a, i);
					if (Val.isArr(el)) {
						var b = Val.asPtr(el);
						var m = Mem.getI32(b, Val.ARR_LEN);
						for (j in 0...m) Heap.arrPush(out, Heap.arrGet(b, j));
					} else Heap.arrPush(out, el);
				}
				return Val.ofArr(out);
			case B_ARR_ISARRAY:
				var a = argAt(args, argc, 0);
				return Val.ofBool(Val.isArr(a) && Mem.getI32(Val.asPtr(a), Val.ARR_KIND) < Val.ELEM_U8);
			case B_ARR_FROM:
				var src = argAt(args, argc, 0);
				if (Val.isArr(src)) {
					var a = Val.asPtr(src);
					var n = Mem.getI32(a, Val.ARR_LEN);
					var out = Heap.newArr(0, n, Val.ELEM_INT, arrProto);
					for (i in 0...n) Heap.arrPush(out, Heap.arrGet(a, i));
					return Val.ofArr(out);
				}
				if (Val.isStr(src)) {
					var s = Val.asPtr(src);
					var n = Heap.strLen(s);
					var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
					var d = Mem.getPtr(out, Val.ARR_DATA);
					for (i in 0...n) {
						var ch = Mem.getU8(s, Val.STR_DATA + i);
						Mem.setI64(d, i * 8, Val.ofStr(ch < 128 ? Mem.getPtr(Heap.ascii1, ch * 8) : Heap.makeStrBytes(s.add(Val.STR_DATA + i), 1)));
					}
					return Val.ofArr(out);
				}
				return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, arrProto));
			case B_ARR_CTOR:
				if (argc == 1 && Val.isNum(Mem.getI64(args, 0))) {
					var len = toInt32(Mem.getI64(args, 0));
					if (len < 0) return throwError("RangeError", "Invalid array length");
					var a = Heap.newArr(len, len, Val.ELEM_INT, arrProto);
					// Note: new Array(n).fill(0) is super common; wait: if someone reads before fill, JS returns undefined!
					// If we start ELEM_HOLEY with HOLEs, `new Array(n).fill(0)` will transition or stay holey.
					// Actually: if `new Array(n)` is initialized as ELEM_HOLEY, filling it with int in B_ARR_FILL can switch it straight to ELEM_INT!
					if (len > 0) {
						Heap.arrTransition(a, Val.ELEM_HOLEY);
						var d = Mem.getPtr(a, Val.ARR_DATA);
						for (i in 0...len) Mem.setI64(d, i * 8, Val.HOLE());
					}
					return Val.ofArr(a);
				}
				var a = Heap.newArr(0, argc, Val.ELEM_INT, arrProto);
				for (i in 0...argc) Heap.arrPush(a, Mem.getI64(args, i * 8));
				return Val.ofArr(a);

			// ---- String ----
			case B_STR_CHARCODEAT:
				var s = toStrPtr(self);
				var i = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (i < 0 || i >= Heap.strLen(s)) return Val.CANON_NAN();
				return Val.ofInt(Mem.getU8(s, Val.STR_DATA + i));
			case B_STR_CHARAT:
				var s = toStrPtr(self);
				var i = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (i < 0 || i >= Heap.strLen(s)) return Val.ofStr(Heap.emptyStr);
				var ch = Mem.getU8(s, Val.STR_DATA + i);
				if (ch < 128) return Val.ofStr(Mem.getPtr(Heap.ascii1, ch * 8));
				return Val.ofStr(Heap.makeStrBytes(s.add(Val.STR_DATA + i), 1));
			case B_STR_SLICE:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var b = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (a < 0) a = n + a < 0 ? 0 : n + a;
				if (b < 0) b = n + b < 0 ? 0 : n + b;
				if (a > n) a = n;
				if (b > n) b = n;
				if (b <= a) return Val.ofStr(Heap.emptyStr);
				return Val.ofStr(Heap.makeStrBytes(s.add(Val.STR_DATA + a), b - a));
			case B_STR_SUBSTRING:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var b = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (a < 0) a = 0; if (a > n) a = n;
				if (b < 0) b = 0; if (b > n) b = n;
				if (a > b) { var t = a; a = b; b = t; }
				return Val.ofStr(Heap.makeStrBytes(s.add(Val.STR_DATA + a), b - a));
			case B_STR_SUBSTR:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = argc > 0 ? toInt32(argAt(args, argc, 0)) : 0;
				if (a < 0) a = n + a < 0 ? 0 : n + a;
				if (a >= n) return Val.ofStr(Heap.emptyStr);
				var len = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : (n - a);
				if (len <= 0) return Val.ofStr(Heap.emptyStr);
				if (a + len > n) len = n - a;
				return Val.ofStr(Heap.makeStrBytes(s.add(Val.STR_DATA + a), len));
			case B_STR_INDEXOF:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var from = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (from < 0) from = 0;
				if (m == 0) return Val.ofInt(from <= n ? from : n);
				if (m > n) return Val.ofInt(-1);
				var sd = s.add(Val.STR_DATA), nd = sub.add(Val.STR_DATA);
				var c0 = Mem.getU8(nd, 0);
				var lim = n - m;
				for (i in from...(lim + 1)) {
					if (Mem.getU8(sd, i) == c0) {
						var ok = true;
						for (j in 1...m) if (Mem.getU8(sd, i + j) != Mem.getU8(nd, j)) { ok = false; break; }
						if (ok) return Val.ofInt(i);
					}
				}
				return Val.ofInt(-1);
			case B_STR_LASTIDX:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var from = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (from < 0) from = 0;
				if (from > n - m) from = n - m;
				if (m == 0) return Val.ofInt(from < 0 ? 0 : from);
				if (from < 0) return Val.ofInt(-1);
				var sd = s.add(Val.STR_DATA), nd = sub.add(Val.STR_DATA);
				var c0 = Mem.getU8(nd, 0);
				var i = from;
				while (i >= 0) {
					if (Mem.getU8(sd, i) == c0) {
						var ok = true;
						for (j in 1...m) if (Mem.getU8(sd, i + j) != Mem.getU8(nd, j)) { ok = false; break; }
						if (ok) return Val.ofInt(i);
					}
					i--;
				}
				return Val.ofInt(-1);
			case B_STR_INCLUDES:
				return Val.ofBool(Val.asInt(callBuiltin(B_STR_INDEXOF, self, args, argc)) >= 0);
			case B_STR_STARTSWITH:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var pos = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (pos < 0) pos = 0;
				if (pos + m > n) return Val.FALSE();
				var sd = s.add(Val.STR_DATA + pos), nd = sub.add(Val.STR_DATA);
				for (i in 0...m) if (Mem.getU8(sd, i) != Mem.getU8(nd, i)) return Val.FALSE();
				return Val.TRUE();
			case B_STR_ENDSWITH:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var end = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (end > n) end = n;
				var pos = end - m;
				if (pos < 0) return Val.FALSE();
				var sd = s.add(Val.STR_DATA + pos), nd = sub.add(Val.STR_DATA);
				for (i in 0...m) if (Mem.getU8(sd, i) != Mem.getU8(nd, i)) return Val.FALSE();
				return Val.TRUE();
			case B_STR_SPLIT:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var out = Heap.newArr(0, 8, Val.ELEM_VAL, arrProto);
				if (argc == 0 || argAt(args, argc, 0) == Val.UNDEF()) {
					Heap.arrPush(out, Val.ofStr(s));
					return Val.ofArr(out);
				}
				var sep = toStrPtr(argAt(args, argc, 0));
				var sl = Heap.strLen(sep);
				var sd = s.add(Val.STR_DATA);
				if (sl == 0) {
					for (i in 0...n) {
						var ch = Mem.getU8(sd, i);
						Heap.arrPush(out, Val.ofStr(ch < 128 ? Mem.getPtr(Heap.ascii1, ch * 8) : Heap.makeStrBytes(sd.add(i), 1)));
					}
					return Val.ofArr(out);
				}
				var nd = sep.add(Val.STR_DATA);
				var c0 = Mem.getU8(nd, 0);
				var start = 0;
				var i = 0;
				while (i <= n - sl) {
					if (Mem.getU8(sd, i) == c0) {
						var ok = true;
						for (j in 1...sl) if (Mem.getU8(sd, i + j) != Mem.getU8(nd, j)) { ok = false; break; }
						if (ok) {
							Heap.arrPush(out, Val.ofStr(Heap.makeStrBytes(sd.add(start), i - start)));
							i += sl;
							start = i;
							continue;
						}
					}
					i++;
				}
				Heap.arrPush(out, Val.ofStr(Heap.makeStrBytes(sd.add(start), n - start)));
				return Val.ofArr(out);
			case B_STR_TRIM:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var d = s.add(Val.STR_DATA);
				var a = 0, b = n;
				while (a < b) {
					var c = Mem.getU8(d, a);
					if (c == 32 || c == 9 || c == 10 || c == 13) a++; else break;
				}
				while (b > a) {
					var c = Mem.getU8(d, b - 1);
					if (c == 32 || c == 9 || c == 10 || c == 13) b--; else break;
				}
				return Val.ofStr(Heap.makeStrBytes(d.add(a), b - a));
			case B_STR_TOLOWER:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var sd = s.add(Val.STR_DATA);
				var hasUpper = false;
				for (i in 0...n) {
					var c = Mem.getU8(sd, i);
					if (c >= 65 && c <= 90) { hasUpper = true; break; }
				}
				if (!hasUpper) return Val.ofStr(s);
				var out = Heap.allocStr(n);
				var dd = out.add(Val.STR_DATA);
				for (i in 0...n) {
					var c = Mem.getU8(sd, i);
					Mem.setI8(dd, i, (c >= 65 && c <= 90) ? c + 32 : c);
				}
				return Val.ofStr(out);
			case B_STR_TOUPPER:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var sd = s.add(Val.STR_DATA);
				var hasLower = false;
				for (i in 0...n) {
					var c = Mem.getU8(sd, i);
					if (c >= 97 && c <= 122) { hasLower = true; break; }
				}
				if (!hasLower) return Val.ofStr(s);
				var out = Heap.allocStr(n);
				var dd = out.add(Val.STR_DATA);
				for (i in 0...n) {
					var c = Mem.getU8(sd, i);
					Mem.setI8(dd, i, (c >= 97 && c <= 122) ? c - 32 : c);
				}
				return Val.ofStr(out);
			case B_STR_REPLACE:
				var hs = Heap.toHx(toStrPtr(self));
				var find = Heap.toHx(toStrPtr(argAt(args, argc, 0)));
				var rep = Heap.toHx(toStrPtr(argAt(args, argc, 1)));
				var idx = hs.indexOf(find);
				if (idx < 0) return Val.ofStr(toStrPtr(self));
				return Val.ofStr(Heap.fromHx(hs.substring(0, idx) + rep + hs.substring(idx + find.length)));
			case B_STR_REPLACEALL:
				var hs = Heap.toHx(toStrPtr(self));
				var find = Heap.toHx(toStrPtr(argAt(args, argc, 0)));
				var rep = Heap.toHx(toStrPtr(argAt(args, argc, 1)));
				return Val.ofStr(Heap.fromHx(StringTools.replace(hs, find, rep)));
			case B_STR_REPEAT:
				var s = toStrPtr(self);
				var cnt = toInt32(argAt(args, argc, 0));
				if (cnt <= 0) return Val.ofStr(Heap.emptyStr);
				var sl = Heap.strLen(s);
				var total = sl * cnt;
				var out = Heap.allocStr(total);
				var sd = s.add(Val.STR_DATA), dd = out.add(Val.STR_DATA);
				for (k in 0...cnt) {
					for (i in 0...sl) Mem.setI8(dd, k * sl + i, Mem.getU8(sd, i));
				}
				return Val.ofStr(out);
			case B_STR_FROMCC:
				if (argc == 1) {
					var c = toInt32(Mem.getI64(args, 0)) & 0xFFFF;
					if (c < 128) return Val.ofStr(Mem.getPtr(Heap.ascii1, c * 8));
					if (c < 256) {
						var b = Mem.stack(4);
						Mem.setI8(b, 0, c);
						return Val.ofStr(Heap.makeStrBytes(b, 1));
					}
				}
				var buf = LibC.malloc((argc + 4 : I64));
				for (i in 0...argc) Mem.setI8(buf, i, toInt32(Mem.getI64(args, i * 8)) & 0xFF);
				var s = Heap.makeStrBytes(buf, argc);
				LibC.free(buf);
				return Val.ofStr(s);
			case B_STR_CTOR:
				return argc == 0 ? Val.ofStr(Heap.emptyStr) : Val.ofStr(toStrPtr(Mem.getI64(args, 0)));
			case B_STR_PADSTART:
				var hs = Heap.toHx(toStrPtr(self));
				var target = toInt32(argAt(args, argc, 0));
				var pad = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? Heap.toHx(toStrPtr(argAt(args, argc, 1))) : " ";
				if (hs.length >= target || pad.length == 0) return Val.ofStr(Heap.fromHx(hs));
				var need = target - hs.length;
				var sb = new StringBuf();
				while (sb.length < need) sb.add(pad);
				return Val.ofStr(Heap.fromHx(sb.toString().substring(0, need) + hs));
			case B_STR_PADEND:
				var hs = Heap.toHx(toStrPtr(self));
				var target = toInt32(argAt(args, argc, 0));
				var pad = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? Heap.toHx(toStrPtr(argAt(args, argc, 1))) : " ";
				if (hs.length >= target || pad.length == 0) return Val.ofStr(Heap.fromHx(hs));
				var need = target - hs.length;
				var sb = new StringBuf();
				while (sb.length < need) sb.add(pad);
				return Val.ofStr(Heap.fromHx(hs + sb.toString().substring(0, need)));

			// ---- Object ----
			case B_OBJ_KEYS:
				var src = argAt(args, argc, 0);
				var ec = getOwnKeysArr(src);
				// Clone so user mutations don't corrupt Shape.enumCache!
				var n = Mem.getI32(ec, Val.ARR_LEN);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var sd = Mem.getPtr(ec, Val.ARR_DATA), dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) Mem.setI64(dd, i * 8, Mem.getI64(sd, i * 8));
				return Val.ofArr(out);
			case B_OBJ_VALUES:
				var src = argAt(args, argc, 0);
				var ks = getOwnKeysArr(src);
				var n = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) Mem.setI64(dd, i * 8, getProp(src, Val.asPtr(Mem.getI64(kd, i * 8))));
				return Val.ofArr(out);
			case B_OBJ_ENTRIES:
				var src = argAt(args, argc, 0);
				var ks = getOwnKeysArr(src);
				var n = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) {
					var kv = Mem.getI64(kd, i * 8);
					var pair = Heap.newArr(2, 2, Val.ELEM_VAL, arrProto);
					var pd = Mem.getPtr(pair, Val.ARR_DATA);
					Mem.setI64(pd, 0, kv);
					Mem.setI64(pd, 8, getProp(src, Val.asPtr(kv)));
					Mem.setI64(dd, i * 8, Val.ofArr(pair));
				}
				return Val.ofArr(out);
			case B_OBJ_ASSIGN:
				var target = argAt(args, argc, 0);
				if (!Val.isObj(target)) return target;
				var to = Val.asPtr(target);
				for (k in 1...argc) {
					var src = Mem.getI64(args, k * 8);
					if (Val.isObj(src)) {
						var ks = getOwnKeysArr(src);
						var n = Mem.getI32(ks, Val.ARR_LEN);
						var kd = Mem.getPtr(ks, Val.ARR_DATA);
						for (i in 0...n) {
							var kp = Val.asPtr(Mem.getI64(kd, i * 8));
							objSetOwn(to, kp, objGetOwn(Val.asPtr(src), kp));
						}
					}
				}
				return target;
			case B_OBJ_CREATE:
				var proto = argAt(args, argc, 0);
				var o = Heap.newObj(Val.isObj(proto) ? proto : Val.NULL());
				// Object.create(null) is almost always a dictionary/hash-map!
				if (proto == Val.NULL()) Heap.objToDict(o);
				return Val.ofObj(o);
			case B_OBJ_HASOWN:
				var o = argAt(args, argc, 0);
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 1)));
				if (Val.isObj(o)) return Val.ofBool(objGetOwn(Val.asPtr(o), k) != Val.HOLE());
				return Val.FALSE();
			case B_OBJ_HASOWNP:
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				if (Val.isObj(self)) return Val.ofBool(objGetOwn(Val.asPtr(self), k) != Val.HOLE());
				return Val.FALSE();
			case B_OBJ_TOSTRING:
				if (self == Val.UNDEF()) return Val.ofStr(Heap.internHx("[object Undefined]"));
				if (self == Val.NULL()) return Val.ofStr(Heap.internHx("[object Null]"));
				if (Val.isArr(self)) return Val.ofStr(Heap.internHx("[object Array]"));
				if (Val.isStr(self)) return Val.ofStr(Heap.internHx("[object String]"));
				if (Val.isNum(self)) return Val.ofStr(Heap.internHx("[object Number]"));
				if (Val.isBool(self)) return Val.ofStr(Heap.internHx("[object Boolean]"));
				if (Val.isFn(self)) return Val.ofStr(Heap.internHx("[object Function]"));
				return Val.ofStr(Heap.internHx("[object Object]"));
			case B_OBJ_CTOR:
				var a = argAt(args, argc, 0);
				if (Val.isObj(a) || Val.isArr(a) || Val.isFn(a)) return a;
				return Val.ofObj(Heap.newObj(objProto));
			case B_OBJ_GETPROTO:
				var a = argAt(args, argc, 0);
				if (Val.isObj(a)) return Mem.getI64(Val.asPtr(a), Val.OBJ_PROTO);
				if (Val.isArr(a)) return Mem.getI64(Val.asPtr(a), Val.ARR_PROTO);
				return Val.NULL();
			case B_OBJ_DEFPROP:
				var o = argAt(args, argc, 0);
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 1)));
				var desc = argAt(args, argc, 2);
				if (Val.isObj(o) && Val.isObj(desc)) {
					var v = getProp(desc, sValue);
					objSetOwn(Val.asPtr(o), k, v);
				}
				return o;
			case B_OBJ_FREEZE:
				return argAt(args, argc, 0);

			// ---- Number / Parse ----
			case B_NUM_ISNAN:
				var f = toNum(argAt(args, argc, 0));
				return Val.ofBool(f != f);
			case B_NUM_ISFINITE:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return Val.TRUE();
				var f = toNum(a);
				return Val.ofBool(f == f && f != Math.POSITIVE_INFINITY && f != Math.NEGATIVE_INFINITY);
			case B_NUM_ISINT:
				var a = argAt(args, argc, 0);
				if (Val.isInt(a)) return Val.TRUE();
				if (!Val.isDbl(a)) return Val.FALSE();
				var f = Val.asDbl(a);
				return Val.ofBool(f == f && f != Math.POSITIVE_INFINITY && f != Math.NEGATIVE_INFINITY && Math.ffloor(f) == f);
			case B_NUM_TOFIXED:
				var f = toNum(self);
				var d = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (d < 0) d = 0; if (d > 20) d = 20;
				if (f != f) return Val.ofStr(sNaN);
				if (f == Math.POSITIVE_INFINITY) return Val.ofStr(sInf);
				if (f == Math.NEGATIVE_INFINITY) return Val.ofStr(sNegInf);
				var neg = f < 0;
				var af = neg ? -f : f;
				var scale = Math.pow(10, d);
				var rounded = Math.ffloor(af * scale + 0.5);
				var s = helder.js.Numbers.text(rounded);
				// Strip scientific or format integer digits
				var dot = s.indexOf(".");
				if (dot >= 0) s = s.substring(0, dot);
				if (d == 0) return Val.ofStr(Heap.fromHx((neg && rounded > 0 ? "-" : "") + s));
				while (s.length <= d) s = "0" + s;
				var res = (neg && rounded > 0 ? "-" : "") + s.substring(0, s.length - d) + "." + s.substring(s.length - d);
				return Val.ofStr(Heap.fromHx(res));
			case B_NUM_TOSTRING:
				var f = toNum(self);
				var rad = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 10;
				if (rad == 10) return Val.ofStr(toStrPtr(Val.ofNum(f)));
				if (f != f) return Val.ofStr(sNaN);
				if (f == 0.0) return Val.ofStr(sZero);
				var neg = f < 0;
				var af = Math.ffloor(neg ? -f : f);
				var digits = "0123456789abcdefghijklmnopqrstuvwxyz";
				var out = "";
				while (af >= 1.0) {
					var rem = Std.int(af % rad);
					out = digits.charAt(rem) + out;
					af = Math.ffloor(af / rad);
				}
				if (out.length == 0) out = "0";
				return Val.ofStr(Heap.fromHx((neg ? "-" : "") + out));
			case B_NUM_CTOR:
				return argc == 0 ? Val.ofInt(0) : Val.ofNum(toNum(Mem.getI64(args, 0)));
			case B_BOOL_CTOR:
				return Val.ofBool(truthy(argAt(args, argc, 0)));
			case B_PARSE_INT:
				var hs = StringTools.trim(Heap.toHx(toStrPtr(argAt(args, argc, 0))));
				if (hs.length == 0) return Val.CANON_NAN();
				var i = 0, neg = false;
				if (hs.charCodeAt(i) == 45) { neg = true; i++; }
				else if (hs.charCodeAt(i) == 43) i++;
				var rad = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0;
				if (rad == 0) {
					if (i + 1 < hs.length && hs.charCodeAt(i) == 48 && (hs.charCodeAt(i + 1) == 120 || hs.charCodeAt(i + 1) == 88)) {
						rad = 16; i += 2;
					} else rad = 10;
				} else if (rad == 16 && i + 1 < hs.length && hs.charCodeAt(i) == 48 && (hs.charCodeAt(i + 1) == 120 || hs.charCodeAt(i + 1) == 88)) {
					i += 2;
				}
				if (rad < 2 || rad > 36) return Val.CANON_NAN();
				var acc = 0.0;
				var got = false;
				while (i < hs.length) {
					var c = hs.charCodeAt(i);
					var d = c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 122 ? c - 87 : c >= 65 && c <= 90 ? c - 55 : 99;
					if (d >= rad) break;
					acc = acc * rad + d;
					got = true;
					i++;
				}
				if (!got) return Val.CANON_NAN();
				return Val.ofNum(neg ? -acc : acc);
			case B_PARSE_FLOAT:
				var hs = StringTools.trim(Heap.toHx(toStrPtr(argAt(args, argc, 0))));
				if (hs.length == 0) return Val.CANON_NAN();
				if (StringTools.startsWith(hs, "Infinity") || StringTools.startsWith(hs, "+Infinity")) return Val.ofDbl(Math.POSITIVE_INFINITY);
				if (StringTools.startsWith(hs, "-Infinity")) return Val.ofDbl(Math.NEGATIVE_INFINITY);
				var i = 0, n = hs.length;
				if (hs.charCodeAt(i) == 43 || hs.charCodeAt(i) == 45) i++;
				var digs = 0;
				while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; digs++; }
				if (i < n && hs.charCodeAt(i) == 46) {
					i++;
					while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; digs++; }
				}
				if (digs == 0) return Val.CANON_NAN();
				if (i < n && (hs.charCodeAt(i) == 101 || hs.charCodeAt(i) == 69)) {
					var save = i;
					i++;
					if (i < n && (hs.charCodeAt(i) == 43 || hs.charCodeAt(i) == 45)) i++;
					var ed = 0;
					while (i < n && hs.charCodeAt(i) >= 48 && hs.charCodeAt(i) <= 57) { i++; ed++; }
					if (ed == 0) i = save;
				}
				return Val.ofNum(Std.parseFloat(hs.substring(0, i)));

			// ---- JSON ----
			case B_JSON_STRINGIFY:
				var v = argAt(args, argc, 0);
				if (v == Val.UNDEF() || Val.isFn(v)) return Val.UNDEF();
				jpos = 0;
				jsonStringifyVal(v);
				return Val.ofStr(Heap.makeStrBytes(jbuf, jpos));
			case B_JSON_PARSE:
				var s = toStrPtr(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				jpData = s.add(Val.STR_DATA);
				jpPos = 0;
				jpLen = Heap.strLen(s);
				var res = jpParseVal();
				if (res == Val.EXC()) return res;
				jpSkipWs();
				if (jpPos != jpLen) return throwError("SyntaxError", "Unexpected trailing characters in JSON");
				return res;

			// ---- Errors ----
			case B_ERR_CTOR | B_TYPEERR_CTOR | B_RANGEERR_CTOR | B_REFERR_CTOR | B_SYNERR_CTOR:
				var ename = switch bid {
					case B_TYPEERR_CTOR: "TypeError";
					case B_RANGEERR_CTOR: "RangeError";
					case B_REFERR_CTOR: "ReferenceError";
					case B_SYNERR_CTOR: "SyntaxError";
					case _: "Error";
				};
				var o = Heap.newObj(errProto);
				objSetOwn(o, sName, Val.ofStr(Heap.internHx(ename)));
				var msg = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toStrPtr(argAt(args, argc, 0)) : Heap.emptyStr;
				objSetOwn(o, sMessage, Val.ofStr(msg));
				return Val.ofObj(o);

			// ---- Function.prototype ----
			case B_FN_CALL:
				var recv = argAt(args, argc, 0);
				var n = argc > 1 ? argc - 1 : 0;
				return callJsFn(self, recv, n > 0 ? args.add(8) : Ptr.nil(), n);
			case B_FN_APPLY:
				var recv = argAt(args, argc, 0);
				var arrArg = argAt(args, argc, 1);
				if (!Val.isArr(arrArg)) return callJsFn(self, recv, Ptr.nil(), 0);
				var a = Val.asPtr(arrArg);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var buf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
				for (i in 0...n) Mem.setI64(buf, i * 8, Heap.arrGet(a, i));
				var r = callJsFn(self, recv, buf, n);
				if (n > 16) LibC.free(buf);
				return r;

			// ---- TypedArrays ----
			case B_TA_I32 | B_TA_F64 | B_TA_U8 | B_TA_U32 | B_TA_I8 | B_TA_I16 | B_TA_U16 | B_TA_F32:
				var kind = switch bid {
					case B_TA_I32: Val.ELEM_I32;
					case B_TA_F64: Val.ELEM_F64;
					case B_TA_U8:  Val.ELEM_U8;
					case B_TA_U32: Val.ELEM_U32;
					case B_TA_I8:  Val.ELEM_I8;
					case B_TA_I16: Val.ELEM_I16;
					case B_TA_U16: Val.ELEM_U16;
					case _:        Val.ELEM_F32;
				};
				var a0 = argAt(args, argc, 0);
				if (Val.isArr(a0)) {
					var src = Val.asPtr(a0);
					var len = Mem.getI32(src, Val.ARR_LEN);
					var out = Heap.newArr(len, len, kind, typedProto);
					for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(src, i));
					return Val.ofArr(out);
				}
				var len = toInt32(a0);
				if (len < 0) len = 0;
				return Val.ofArr(Heap.newArr(len, len, kind, typedProto));
			case B_TA_SUBARRAY:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var s = argc > 0 ? toInt32(argAt(args, argc, 0)) : 0;
				var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n; if (e > n) e = n;
				var len = e > s ? e - s : 0;
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var out = Heap.newArr(len, len, kind, typedProto);
				for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(a, s + i));
				return Val.ofArr(out);
			case B_TA_SET:
				if (!Val.isArr(self)) return Val.UNDEF();
				var dst = Val.asPtr(self);
				var src = argAt(args, argc, 0);
				var off = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (Val.isArr(src)) {
					var sa = Val.asPtr(src);
					var n = Mem.getI32(sa, Val.ARR_LEN);
					for (i in 0...n) Heap.arrSet(dst, off + i, Heap.arrGet(sa, i));
				}
				return Val.UNDEF();

			// ---- Map & Set ----
			case B_MAP_CTOR:
				var o = Heap.newObj(mapProto);
				Heap.objToDict(o);
				return Val.ofObj(o);
			case B_MAP_GET:
				if (!Val.isObj(self)) return Val.UNDEF();
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				var r = Heap.dictGet(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k);
				return r == Val.HOLE() ? Val.UNDEF() : r;
			case B_MAP_SET:
				if (!Val.isObj(self)) return self;
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				Heap.dictSet(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k, argAt(args, argc, 1));
				return self;
			case B_MAP_HAS:
				if (!Val.isObj(self)) return Val.FALSE();
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				return Val.ofBool(Heap.dictGet(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k) != Val.HOLE());
			case B_MAP_DEL:
				if (!Val.isObj(self)) return Val.FALSE();
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				return Val.ofBool(Heap.dictDel(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k));
			case B_SET_CTOR:
				var o = Heap.newObj(setProto);
				Heap.objToDict(o);
				return Val.ofObj(o);
			case B_SET_ADD:
				if (!Val.isObj(self)) return self;
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				Heap.dictSet(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k, Val.TRUE());
				return self;
			case B_SET_HAS:
				if (!Val.isObj(self)) return Val.FALSE();
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				return Val.ofBool(Heap.dictGet(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k) != Val.HOLE());
			case B_SET_DEL:
				if (!Val.isObj(self)) return Val.FALSE();
				var k = Heap.internStr(toStrPtr(argAt(args, argc, 0)));
				return Val.ofBool(Heap.dictDel(Mem.getPtr(Val.asPtr(self), Val.OBJ_SHAPE), k));

			case B_DATE_NOW | B_PERF_NOW:
				return Val.ofDbl(haxe.Timer.stamp() * 1000.0);

			case _:
				return Val.UNDEF();
		}
	}
}
