package helder.js;

import helder.js.Ir;
import helder.js.Val;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// a property descriptor as ToPropertyDescriptor gives it: which fields are present, and their values
class FullDesc {
	public var hasE = false;
	public var e = false;
	public var hasC = false;
	public var c = false;
	public var hasV = false;
	public var v:I64 = Val.UNDEF();
	public var hasW = false;
	public var w = false;
	public var hasG = false;
	public var g:I64 = Val.UNDEF();
	public var hasS = false;
	public var s:I64 = Val.UNDEF();

	public function new() {}
}

// JS runtime, builtins, polymorphic inline caches, and exceptions.
class PropDesc {
	public var isAcc:Bool;
	public var get:I64;
	public var set:I64;
	public var writable:Bool;
	public var enumerable:Bool;
	public var configurable:Bool;
	public function new(isAcc:Bool, get:I64, set:I64, w:Bool, e:Bool, c:Bool) {
		this.isAcc = isAcc;
		this.get = get;
		this.set = set;
		this.writable = w;
		this.enumerable = e;
		this.configurable = c;
	}
}

@:hxmc.unsafe(gc)
class Rt {
	// Well-known prototype objects
	public static var objProto:I64 = (0 : I64);
	public static var arrProto:I64 = (0 : I64);
	public static var arrCtorVal:I64 = (0 : I64); // the Array constructor (for Array.isArray)
	public static var fnProto:I64  = (0 : I64);
	public static var strProto:I64 = (0 : I64);
	public static var numProto:I64 = (0 : I64);
	public static var boolProto:I64 = (0 : I64);
	public static var errProto:I64 = (0 : I64);
	public static var typeErrProto:I64 = (0 : I64);
	public static var rangeErrProto:I64 = (0 : I64);
	public static var refErrProto:I64 = (0 : I64);
	public static var syntaxErrProto:I64 = (0 : I64);
	public static var evalErrProto:I64 = (0 : I64);
	public static var uriErrProto:I64 = (0 : I64);
	public static var aggErrProto:I64 = (0 : I64);
	public static var typedProto:I64 = (0 : I64); // %TypedArray%.prototype
	public static var typedCtor:I64 = (0 : I64); // %TypedArray%
	// each kind's prototype (Uint8Array.prototype, ...), by element kind; and its constructor's name
	public static var typedKindProtos:Array<I64> = [];
	public static var typedKindCtors:Array<I64> = [];
	static final typedKindNames = ["", "", "", "", "", "", "Uint8Array", "Int32Array", "Float64Array", "Uint32Array", "Int8Array",
		"Int16Array", "Uint16Array", "Float32Array", "Uint8ClampedArray", "BigInt64Array", "BigUint64Array"];

	// the prototype a typed array of this element kind is made with
	public static inline function typedProtoFor(kind:Int):I64 return kind < typedKindProtos.length ? typedKindProtos[kind] : typedProto;
	public static var mapProto:I64 = (0 : I64);
	public static var setProto:I64 = (0 : I64);
	public static var dateProto:I64 = (0 : I64);
	public static var symProto:I64 = (0 : I64);
	public static var iterProto:I64 = (0 : I64);
	public static var abProto:I64 = (0 : I64);
	public static var dvProto:I64 = (0 : I64);
	public static var isCtorCall:Bool = false;
	public static var curBuiltinFn:Ptr = Ptr.nil();

	// Well-known symbols (Ptr Sym*)
	public static var symIterator:Ptr = Ptr.nil();
	public static var symAsyncIterator:Ptr = Ptr.nil();
	public static var symToStringTag:Ptr = Ptr.nil();
	public static var symToPrimitive:Ptr = Ptr.nil();
	public static var symHasInstance:Ptr = Ptr.nil();
	public static var symSpecies:Ptr = Ptr.nil();
	public static var symIsConcatSpreadable:Ptr = Ptr.nil();
	public static var symMatch:Ptr = Ptr.nil();
	public static var symReplace:Ptr = Ptr.nil();
	public static var symSearch:Ptr = Ptr.nil();
	public static var symSplit:Ptr = Ptr.nil();
	public static var symUnscopables:Ptr = Ptr.nil();
	static var symIterState:Ptr = Ptr.nil();
	static var symReg:Map<String, Ptr> = new Map();

	// Frequently used interned strings
	public static var sLength:Ptr = Ptr.nil();
	public static var sPrototype:Ptr = Ptr.nil();
	public static var sConstructor:Ptr = Ptr.nil();
	public static var sMessage:Ptr = Ptr.nil();
	public static var sName:Ptr = Ptr.nil();
	public static var sValue:Ptr = Ptr.nil();
	public static var sDone:Ptr = Ptr.nil();
	public static var sNext:Ptr = Ptr.nil();
	public static var sReturn:Ptr = Ptr.nil();
	public static var sSize:Ptr = Ptr.nil();
	public static var sBuffer:Ptr = Ptr.nil();
	public static var sByteOffset:Ptr = Ptr.nil();
	public static var sByteLength:Ptr = Ptr.nil();
	public static var sBpe:Ptr = Ptr.nil();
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
	public static var sSymbol:Ptr = Ptr.nil();
	public static var sDescription:Ptr = Ptr.nil();
	public static var sProto:Ptr = Ptr.nil();
	public static var sPush:Ptr = Ptr.nil();
	public static var sPop:Ptr = Ptr.nil();
	public static var sCharCodeAt:Ptr = Ptr.nil();
	public static var sCharAt:Ptr = Ptr.nil();
	public static var sIsArray:Ptr = Ptr.nil();
	public static var sSubstring:Ptr = Ptr.nil();
	public static var sImul:Ptr = Ptr.nil();
	public static var sToJSON:Ptr = Ptr.nil();

	// Pending exception state (checked when any helper returns Val.EXC())
	public static var hasExc:Bool = false;
	public static var excVal:I64 = (0 : I64);

	// Small integer string cache (-128..1023)
	static var smallIntStrs:Ptr = Ptr.nil();

	// Hook to call JS functions from builtins (wired by Vm.init)
	public static var callJsFn:(I64, I64, Ptr, Int) -> I64 = null;
	public static var evalJsCode:(I64) -> I64 = null;
	public static var evalFnVal:I64 = (0 : I64);

	// ---- Builtin IDs (stored in Fn.protoId as -(id + 1)) ----
	public static inline var B_CONSOLE_LOG    = 1;
	public static inline var B_CONSOLE_ERR    = 134;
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
	public static inline var B_NUM_TOEXP      = 122;
	public static inline var B_NUM_TOPREC     = 123;
	public static inline var B_ARR_REDUCER    = 124;
	public static inline var B_STR_TRIMSTART  = 125;
	public static inline var B_STR_TRIMEND    = 126;
	public static inline var B_STR_CONCAT     = 127;
	public static inline var B_OBJ_VALUEOF    = 128;
	public static inline var B_DATE_CTOR      = 129;
	public static inline var B_DATE_GETTIME   = 130;
	public static inline var B_DATE_TOSTRING  = 131;
	public static inline var B_RX_CTOR        = 132;
	public static inline var B_RX_EXEC        = 133;
	public static inline var B_RX_TEST        = 135;
	public static inline var B_RX_TOSTRING    = 136;
	public static inline var B_RX_COMPILE     = 137;
	public static inline var B_STR_MATCH      = 138;
	public static inline var B_STR_SEARCH     = 139;
	public static inline var B_EVAL           = 140;
	public static inline var B_SYM_CTOR       = 141;
	public static inline var B_SYM_FOR        = 142;
	public static inline var B_SYM_KEYFOR     = 143;
	public static inline var B_SYM_TOSTRING   = 144;
	public static inline var B_SYM_VALUEOF    = 145;
	public static inline var B_OBJ_GETOWNSYMS = 146;
	public static inline var B_OBJ_GETDESC    = 147;
	public static inline var B_OBJ_GETDESCS   = 148;
	public static inline var B_OBJ_GETNAMES   = 149;
	public static inline var B_OBJ_DEFPROPS   = 150;
	public static inline var B_OBJ_SEAL       = 151;
	public static inline var B_OBJ_PREVENTEXT = 152;
	public static inline var B_OBJ_ISFROZEN   = 153;
	public static inline var B_OBJ_ISSEALED   = 154;
	public static inline var B_OBJ_ISEXT      = 155;
	public static inline var B_OBJ_SETPROTO   = 156;
	public static inline var B_ITER_NEXT      = 157;
	public static inline var B_ITER_SELF      = 158;
	public static inline var B_ARR_VALUES     = 159;
	public static inline var B_ARR_KEYS       = 160;
	public static inline var B_ARR_ENTRIES    = 161;
	public static inline var B_STR_ITER       = 162;
	public static inline var B_MAP_CLEAR      = 163;
	public static inline var B_MAP_FOREACH    = 164;
	public static inline var B_MAP_ENTRIES    = 165;
	public static inline var B_MAP_KEYS       = 166;
	public static inline var B_MAP_VALUES     = 167;
	public static inline var B_SET_CLEAR      = 168;
	public static inline var B_SET_FOREACH    = 169;
	public static inline var B_SET_VALUES     = 170;
	public static inline var B_SET_ENTRIES    = 171;
	public static inline var B_AB_CTOR        = 172;
	public static inline var B_AB_ISVIEW      = 173;
	public static inline var B_AB_SLICE       = 174;
	public static inline var B_DV_CTOR        = 175;
	public static inline var B_DV_GET_I8      = 176;
	public static inline var B_DV_GET_U8      = 177;
	public static inline var B_DV_GET_I16     = 178;
	public static inline var B_DV_GET_U16     = 179;
	public static inline var B_DV_GET_I32     = 180;
	public static inline var B_DV_GET_U32     = 181;
	public static inline var B_DV_GET_F32     = 182;
	public static inline var B_DV_GET_F64     = 183;
	public static inline var B_DV_SET_I8      = 184;
	public static inline var B_DV_SET_U8      = 185;
	public static inline var B_DV_SET_I16     = 186;
	public static inline var B_DV_SET_U16     = 187;
	public static inline var B_DV_SET_I32     = 188;
	public static inline var B_DV_SET_U32     = 189;
	public static inline var B_DV_SET_F32     = 190;
	public static inline var B_DV_SET_F64     = 191;
	public static inline var B_TA_U8C         = 192;
	public static inline var B_TA_SLICE       = 193;
	public static inline var B_FN_CTOR        = 194;
	public static inline var B_ARR_FLATMAP    = 195;
	public static inline var B_ARR_AT         = 196;
	public static inline var B_STR_AT         = 197;
	public static inline var B_OBJ_FROMENTRIES = 198;
	public static inline var B_ARR_FINDLAST   = 199;
	public static inline var B_ARR_FINDLASTIDX = 263;
	public static inline var B_BOUND_CALL     = 264;
	public static inline var B_OBJ_PROP_ENUM  = 265;
	public static inline var B_OBJ_IS_PROTO_OF = 266;
	public static inline var B_FN_TOSTR       = 267;
	public static inline var B_OBJ_IS         = 268;
	public static inline var B_DATE_PART      = 269;
	public static inline var B_DATE_ISO       = 270;
	public static inline var B_DATE_PARSE     = 271;
	public static inline var B_DATE_UTC       = 272;
	public static inline var B_MATH_LOG1P     = 273;
	public static inline var B_MATH_EXPM1     = 274;
	public static inline var B_MATH_CBRT      = 275;
	public static inline var B_MATH_HYPOT     = 276;
	public static inline var B_MATH_UNARY     = 277;
	public static inline var B_DATE_SET       = 278;
	// %TypedArray% (ECMA-262 23.2): the abstract constructor, and its prototype's accessors
	public static inline var B_TA_ABSTRACT    = 279;
	public static inline var B_TA_GET_BUFFER  = 280;
	public static inline var B_TA_GET_BYTELEN = 281;
	public static inline var B_TA_GET_BYTEOFF = 282;
	public static inline var B_TA_GET_LENGTH  = 283;
	public static inline var B_TA_GET_TAG     = 284;
	public static inline var B_EVALERR_CTOR   = 285;
	public static inline var B_URIERR_CTOR    = 286;
	public static inline var B_AGGERR_CTOR    = 287;
	public static inline var B_ERR_TOSTR      = 288;
	public static inline var B_BOOL_TOSTR     = 289;
	public static inline var B_BOOL_VALUEOF   = 290;
	public static inline var B_SPECIES_GET    = 300;
	public static inline var B_THROW_ERROR    = 329; // (the front end's throw_error: its kind, the name)
	public static inline var B_TA_I64         = 330;
	public static inline var B_TA_U64         = 331;
	public static inline var B_DV_GET_BI64    = 332;
	public static inline var B_DV_GET_BU64    = 333;
	public static inline var B_DV_SET_BI64    = 334;
	public static inline var B_DV_SET_BU64    = 335;
	// %TypedArray%.prototype's iteration methods (ArrayRt, with ValidateTypedArray and TypedArraySpeciesCreate)
	public static inline var B_TA_IT_FOREACH = 301;
	public static inline var B_TA_IT_MAP = 302;
	public static inline var B_TA_IT_FILTER = 303;
	public static inline var B_TA_IT_SOME = 304;
	public static inline var B_TA_IT_EVERY = 305;
	public static inline var B_TA_IT_FIND = 306;
	public static inline var B_TA_IT_FINDIDX = 307;
	public static inline var B_TA_IT_FINDLAST = 308;
	public static inline var B_TA_IT_FINDLASTIDX = 309;
	public static inline var B_TA_IT_REDUCE = 310;
	public static inline var B_TA_IT_REDUCER = 311;
	public static inline var B_TA_IT_INDEXOF = 312;
	public static inline var B_TA_IT_LASTIDX = 313;
	public static inline var B_TA_IT_INCLUDES = 314;
	public static inline var B_TA_IT_AT = 315;

	static inline function errProtoFor(name:String):I64 {
		return switch name {
			case "TypeError": typeErrProto;
			case "RangeError": rangeErrProto;
			case "ReferenceError": refErrProto;
			case "SyntaxError": syntaxErrProto;
			case "EvalError": evalErrProto;
			case "URIError": uriErrProto;
			case "AggregateError": aggErrProto;
			case _: errProto;
		};
	}

	public static inline function throwExc(v:I64):I64 {
		hasExc = true;
		excVal = v;
		return Val.EXC();
	}

	// ---- Attributes ----
	// A property's attributes are its object's own (Val.A_*): the SH_ATTRS byte of the shape that added it
	// (A_HIDDEN, A_PERMANENT), a dictionary entry's byte (any), a global slot's Ir.globalSpecial (the same
	// bits). An accessor's value is a cell holding its [getter, setter] pair: no property's value is a cell
	// otherwise, so reading knows an accessor by its tag. An accessor or a read-only property makes its object
	// a dictionary with its header bit 0 set, which sends inline caches and the JIT's fast paths here.
	// a class's brand: a private symbol kept on its home object (the
	// prototype, or the constructor for static methods) under symBrand, so
	// it lives and dies with the class
	static var symBrand:Ptr = Ptr.nil();

	public static function brandSymFor(homeVal:I64, create:Bool):Ptr {
		var home = create ? objBackingPtr(homeVal) : privHolder(homeVal);
		if (home.isNull()) return Ptr.nil();
		var existing = objGetOwnRaw(home, symBrand);
		if (existing != Val.HOLE()) return Val.asPtr(existing);
		if (!create) return Ptr.nil();
		var sym = Heap.newSym(Heap.internHx("#brand"), Ptr.nil(), true);
		objSetOwnRaw(home, symBrand, Val.ofSym(sym));
		return sym;
	}

	// where a value's private names live (null when it has none yet)
	public static function privHolder(v:I64):Ptr {
		if (Val.isObj(v)) return Val.asPtr(v);
		if (Val.isFn(v)) return Mem.getPtr(Val.asPtr(v), Val.FN_PROPS);
		if (Val.isArr(v)) return Mem.getPtr(Val.asPtr(v), Val.ARR_PROPS);
		return Ptr.nil();
	}

	public static function objBackingPtr(objVal:I64):Ptr {
		if (Val.isObj(objVal)) return Val.asPtr(objVal);
		if (Val.isFn(objVal)) return fnEnsureProps(Val.asPtr(objVal));
		if (Val.isArr(objVal)) {
			var a = Val.asPtr(objVal);
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			if (pr.isNull()) {
				pr = Heap.newObj(Val.NULL());
				Mem.setPtr(a, Val.ARR_PROPS, pr);
				Heap.writeBarrier(a);
				Mem.setI32(a, Val.ARR_FLAGS, 1);
			}
			return pr;
		}
		return Ptr.nil();
	}

	// a present own property's attributes (0 where it has none, or where the object does not have the key)
	public static function ownAttrs(o:Ptr, key:Ptr):Int {
		if (o == globalPtr) {
			var g = globalSlotOf(key);
			if (g >= 0) return Ir.globalSpecial[g];
		}
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) {
			var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
			// (no shape of the chain has attributes: none, whether the key is there or not)
			if ((Mem.getU8(sh, Val.SH_ATTRS) & Val.A_CHAIN) == 0) return 0;
			var a = Heap.shapeAttrs(sh, key);
			return a < 0 ? 0 : a;
		}
		return Heap.dictAttrs(Mem.getPtr(o, Val.OBJ_SHAPE), key);
	}

	// a present own property given these attributes (its value unchanged; an accessor's is set by defineOwnRaw)
	static function setOwnAttrs(o:Ptr, key:Ptr, attrs:Int) {
		if (o == globalPtr) {
			var g = globalSlotFor(key);
			if (g >= 0) {
				Ir.globalSpecial[g] = attrs;
				return;
			}
		}
		var slow = (attrs & (Val.A_READONLY | Val.A_ACCESSOR)) != 0;
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) {
			if (!slow && Heap.objReattrLast(o, key, attrs)) return;
			Heap.objToDict(o);
		}
		var d = Mem.getPtr(o, Val.OBJ_SHAPE);
		if (Heap.parseSmallIdx(key) >= 0 && attrs != 0) {
			// (an index key with attributes is an entry; the object takes the slow paths for its elements)
			Heap.objKeysToDict(o);
			if (Heap.dictFind(d, key) < 0) Heap.dictSet(d, key, objGetOwnRaw(o, key));
			slow = true;
		}
		Heap.dictSetAttrs(d, key, attrs);
		if (slow) {
			Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
			Heap.markSlabHasExt(o);
		}
		if (Heap.isProtoObj(o)) Heap.bumpEpoch();
	}

	// an own property set to a value and attributes at once (an accessor's value its pair, accessorPair)
	public static function defineOwnRaw(o:Ptr, key:Ptr, val:I64, attrs:Int) {
		if (o == globalPtr) {
			var g = globalSlotFor(key);
			if (g >= 0) {
				// (a global accessor's pair is its dictionary's entry; its slot HOLE, so a binding takes the slow path)
				var gd = Mem.getPtr(o, Val.OBJ_SHAPE);
				if ((attrs & Val.A_ACCESSOR) != 0) {
					Heap.dictSet(gd, key, val);
					Ir.setGlobalSlot(g, Val.HOLE());
				} else {
					Heap.dictDel(gd, key);
					Ir.setGlobalSlot(g, val);
				}
				Ir.globalSpecial[g] = attrs;
				return;
			}
		}
		// (a new data property keeps its object shaped; a read-only one flags it, so writes take the slow path)
		if ((attrs & Val.A_ACCESSOR) == 0 && attrs != 0 && objGetOwnRaw(o, key) == Val.HOLE() && Heap.objAddAttrs(o, key, val, attrs)) {
			if ((attrs & Val.A_READONLY) != 0) {
				// (a flagged object is listed with its slab, as every one is: a minor sweep finalizes it)
				Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
				Heap.markSlabHasExt(o);
			}
			return;
		}
		if ((attrs & (Val.A_READONLY | Val.A_ACCESSOR)) != 0 && Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) Heap.objToDict(o);
		objSetOwnRaw(o, key, val);
		var prev = ownAttrs(o, key);
		if (prev != attrs) setOwnAttrs(o, key, attrs);
		if (Heap.isProtoObj(o)) Heap.bumpEpoch();
	}

	// a descriptor's attributes as bits
	public static inline function attrsOf(isAcc:Bool, writable:Bool, enumerable:Bool, configurable:Bool):Int {
		return (enumerable ? 0 : Val.A_HIDDEN) | (configurable ? 0 : Val.A_PERMANENT) | (isAcc ? Val.A_ACCESSOR : writable ? 0 : Val.A_READONLY);
	}

	// an accessor's value: a cell holding [getter, setter]
	public static function accessorPair(getter:I64, setter:I64):I64 {
		var pair = Heap.newArr(2, 2, Val.ELEM_VAL, Val.NULL());
		Heap.arrSet(pair, 0, getter);
		Heap.arrSet(pair, 1, setter);
		return Val.ofCell(Heap.newCell(Val.ofArr(pair)));
	}
	public static inline function pairGetter(cell:I64):I64 return Heap.arrGet(Val.asPtr(Mem.getI64(Val.asPtr(cell), 0)), 0);
	public static inline function pairSetter(cell:I64):I64 return Heap.arrGet(Val.asPtr(Mem.getI64(Val.asPtr(cell), 0)), 1);

	// an accessor's [[Get]]: its getter called on the receiver, undefined without one
	public static function callGetter(cell:I64, recv:I64):I64 {
		var g = pairGetter(cell);
		return Val.isFn(g) ? callJsFn(g, recv, Ptr.nil(), 0) : Val.UNDEF();
	}

	// an accessor's [[Set]]: its setter called on the receiver; without one, nothing (the value, as an ignored
	// assignment gives it)
	public static function callSetter(cell:I64, recv:I64, val:I64):I64 {
		var st = pairSetter(cell);
		if (!Val.isFn(st)) return refusedWrite(recv, Ptr.nil(), val);
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, val);
		var prev = writeOwner;
		writeOwner = -1;
		var r = callJsFn(st, recv, a1, 1);
		writeOwner = prev;
		return r == Val.EXC() ? Val.EXC() : val;
	}

	// SetIntegrityLevel (ECMA-262 7.3.15): not extensible, every own property not configurable and, frozen, every
	// data property read-only. DF_SEALED/DF_FROZEN record it, so TestIntegrityLevel answers at once.
	static function setIntegrityLevel(o:Ptr, frozen:Bool) {
		setObjFlags(o, getObjFlags(o) | Val.DF_NOT_EXTENSIBLE | Val.DF_SEALED | (frozen ? Val.DF_FROZEN : 0));
		var keys = getOwnKeysArr(Val.ofObj(o), true);
		var syms = getOwnSymsArr(Val.ofObj(o));
		for (list in [keys, syms]) {
			var d = Mem.getPtr(list, Val.ARR_DATA);
			for (i in 0...Mem.getI32(list, Val.ARR_LEN)) {
				var k = Val.asPtr(Mem.getI64(d, i * 8));
				var at = ownAttrs(o, k);
				var na = at | Val.A_PERMANENT | (frozen && (at & Val.A_ACCESSOR) == 0 ? Val.A_READONLY : 0);
				if (na != at) setOwnAttrs(o, k, na);
			}
		}
	}

	// ---- An array's elements, where they are not all plain (Val.ARR_FLAG_SLOW_ELEMS) ----
	// The array's own state (not extensible, sealed, frozen: Val.DF_*) is its properties object's. An element
	// in the data has the attributes that state gives it (writable unless frozen, configurable unless sealed,
	// enumerable); an element with others lives in the properties object, a hole in the data.

	// an own property removed, whatever its attributes
	static function objDelRaw(o:Ptr, key:Ptr) {
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) Heap.objToDict(o);
		if (Heap.objHasElems(o) && (Mem.getI32(Mem.getPtr(o, Val.OBJ_SHAPE), Val.DICT_FLAGS) & Val.DF_KEYS_IN_DICT) == 0) {
			var si = Heap.parseSmallIdx(key);
			if (si >= 0) {
				if (si < Mem.getI32(o, Val.OBJ_CAP)) Mem.setI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), si * 8, Val.HOLE());
				return;
			}
		}
		Heap.dictDel(Mem.getPtr(o, Val.OBJ_SHAPE), key);
	}

	static inline function arrElemKey(idx:Int):Ptr return Heap.internStr(intToStrPtr(idx));

	static inline function arrStateOf(a:Ptr):Int {
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		return pr.isNull() ? 0 : getObjFlags(pr);
	}

	// the array has slow elements from now on (its properties object made, which holds their state)
	static function arrMarkSlow(a:Ptr):Ptr {
		var pr = objBackingPtr(Val.ofArr(a));
		// (always ELEM_HOLEY: only a store to that kind tests the flag)
		Heap.arrTransition(a, Val.ELEM_HOLEY);
		Mem.setI32(a, Val.ARR_FLAGS, Mem.getI32(a, Val.ARR_FLAGS) | 1 | Val.ARR_FLAG_SLOW_ELEMS);
		return pr;
	}

	// an element held in the properties object: its value (a getter's result), HOLE where there is none
	public static function arrayOwnSlowGet(a:Ptr, idx:Int):I64 {
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		if (pr.isNull()) return Val.HOLE();
		var key = arrElemKey(idx);
		var own = objGetOwnRaw(pr, key);
		if (own == Val.HOLE()) return own;
		return (ownAttrs(pr, key) & Val.A_ACCESSOR) != 0 ? callGetter(own, Val.ofArr(a)) : own;
	}

	public static function arrayHasSlowOwn(a:Ptr, idx:Int):Bool {
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		return !pr.isNull() && objGetOwnRaw(pr, arrElemKey(idx)) != Val.HOLE();
	}

	// OrdinarySet of an index (ECMA-262 10.1.9.2) on an array with slow elements: false where nothing could be
	// set (a read-only element, an accessor without a setter, a new index on an array not extensible or whose
	// length is read-only); EXC hasExc from a setter
	public static function arraySetIndex(a:Ptr, idx:Int, val:I64):Bool {
		var state = arrStateOf(a);
		if (Heap.arrHasOwn(a, idx)) {
			if ((state & Val.DF_FROZEN) != 0) return false;
			Heap.arrSetRaw(a, idx, val);
			return true;
		}
		var key = arrElemKey(idx);
		var arrV = Val.ofArr(a);
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		if (!pr.isNull()) {
			var own = objGetOwnRaw(pr, key);
			if (own != Val.HOLE()) {
				var at = ownAttrs(pr, key);
				if ((at & Val.A_ACCESSOR) != 0) {
					if (!Val.isFn(pairSetter(own))) return false;
					return callSetter(own, arrV, val) != Val.EXC();
				}
				if ((at & Val.A_READONLY) != 0) return false;
				defineOwnRaw(pr, key, val, at);
				return true;
			}
		}
		var inherited = inheritedSet(Mem.getI64(a, Val.ARR_PROTO), key, arrV, val);
		if (inherited != Val.HOLE()) return inherited != Val.EXC();
		if ((state & Val.DF_NOT_EXTENSIBLE) != 0) return false;
		if (idx >= Mem.getI32(a, Val.ARR_LEN) && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) != 0) return false;
		Heap.arrSetRaw(a, idx, val);
		return true;
	}

	// push of one value on an array with slow elements: Set(a, len, v, true), then its length; the new length,
	// or EXC with the TypeError
	public static function arrayPush(a:Ptr, val:I64):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (!arraySetIndex(a, len, val)) return hasExc ? Val.EXC() : throwError("TypeError", "Cannot add property " + len + ", object is not extensible");
		if (hasExc) return Val.EXC();
		if (!arraySetLength(a, len + 1)) return throwError("TypeError", "Cannot assign to read only property 'length' of object '[object Array]'");
		return Val.ofInt(len + 1);
	}

	// [[Delete]] of an index: false where the element is not configurable
	public static function arrayDeleteIndex(a:Ptr, idx:Int):Bool {
		if (idx < 0 || idx >= Mem.getI32(a, Val.ARR_LEN)) return true;
		if (Heap.arrHasOwn(a, idx)) {
			if ((arrStateOf(a) & Val.DF_SEALED) != 0) return false;
			Heap.arrMakeHole(a, idx);
			return true;
		}
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		if (pr.isNull()) return true;
		var key = arrElemKey(idx);
		if (objGetOwnRaw(pr, key) == Val.HOLE()) return true;
		if ((ownAttrs(pr, key) & Val.A_PERMANENT) != 0) return false;
		return delElem(Val.ofObj(pr), Val.ofStr(key)) != Val.FALSE();
	}

	// ArraySetLength's work (10.4.2.4): a shorter length deletes from the end and stops above an element that
	// cannot be deleted (false then, the length just above it); a read-only length changes nothing
	public static function arraySetLength(a:Ptr, newLen:Int):Bool {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (newLen == len) return true;
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) != 0) return false;
		if (newLen > len) {
			Heap.arrExtendHoley(a, newLen);
			return true;
		}
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0) {
			var i = len - 1;
			while (i >= newLen) {
				if (!arrayDeleteIndex(a, i)) {
					Mem.setI32(a, Val.ARR_LEN, i + 1);
					return false;
				}
				i--;
			}
		}
		Mem.setI32(a, Val.ARR_LEN, newLen);
		return true;
	}

	// ToUint32(v), with a RangeError where it is not ToNumber(v) (ArraySetLength's check); -1 with the error
	// thrown, and for a length this engine cannot hold (past 2^31 - 1)
	public static function arrayLengthOf(v:I64):Int {
		if (Val.isInt(v) && Val.asInt(v) >= 0) return Val.asInt(v);
		var num = toNum(v);
		if (hasExc) return -1;
		if (!(num >= 0 && num < 4294967296.0) || Math.ffloor(num) != num) {
			throwError("RangeError", "Invalid array length");
			return -1;
		}
		return num > 2147483647.0 ? -1 : Std.int(num);
	}

	// [[DefineOwnProperty]] of "length" (ArraySetLength, 10.4.2.4)
	static function arrayDefineLength(a:Ptr, d:FullDesc):I64 {
		var arrV = Val.ofArr(a);
		var newLen = -1;
		if (d.hasV) {
			newLen = arrayLengthOf(d.v);
			if (hasExc) return Val.EXC();
			if (newLen < 0) return arrV;
		}
		if (d.hasG || d.hasS || (d.hasC && d.c) || (d.hasE && d.e))
			return throwError("TypeError", "Cannot redefine property: length");
		var ro = (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) != 0;
		if (ro) {
			if ((d.hasW && d.w) || (newLen >= 0 && newLen != Mem.getI32(a, Val.ARR_LEN)))
				return throwError("TypeError", "Cannot redefine property: length");
			return arrV;
		}
		var ok = newLen < 0 || newLen == Mem.getI32(a, Val.ARR_LEN);
		if (!ok) {
			if (newLen < Mem.getI32(a, Val.ARR_LEN)) arrMarkSlow(a);
			ok = arraySetLength(a, newLen);
		}
		if (d.hasW && !d.w) {
			arrMarkSlow(a);
			Mem.setI32(a, Val.ARR_FLAGS, Mem.getI32(a, Val.ARR_FLAGS) | Val.ARR_FLAG_LEN_RO);
		}
		return ok ? arrV : throwError("TypeError", "Cannot delete a non-configurable element to shorten the array");
	}

	// An index defined (10.4.2.1): a new index past a read-only length refused; the element taken into the
	// properties object with the attributes it has, defined there by the ordinary rules, and put back in the
	// data where it ends up a plain one
	static function arrayDefineIndex(a:Ptr, idx:Int, key:Ptr, d:FullDesc):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (idx >= len && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) != 0)
			return throwError("TypeError", "Cannot define an element past a read-only length");
		var plainData = d.hasV && !d.hasG && !d.hasS && (!d.hasW || d.w) && (!d.hasE || d.e) && (!d.hasC || d.c);
		var slow = (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0;
		if (!slow && plainData && d.hasW && d.hasE && d.hasC) {
			// (a plain array, a plain element: CreateDataProperty's case)
			Heap.arrSetRaw(a, idx, d.v);
			return Val.ofArr(a);
		}
		var pr = arrMarkSlow(a);
		if (Heap.arrHasOwn(a, idx)) {
			var state = getObjFlags(pr);
			var v = Heap.arrGet(a, idx);
			Heap.arrMakeHole(a, idx);
			defineOwnRaw(pr, key, v, attrsOf(false, (state & Val.DF_FROZEN) == 0, true, (state & Val.DF_SEALED) == 0));
		}
		var r = defineOwnPropDesc(Val.ofObj(pr), key, d);
		var own = objGetOwnRaw(pr, key);
		if (own != Val.HOLE()) {
			if (idx >= Mem.getI32(a, Val.ARR_LEN)) Heap.arrExtendHoley(a, idx + 1);
			// (a plain data element again: back in the data, which the array's own state covers)
			var state = getObjFlags(pr);
			var at = ownAttrs(pr, key);
			var implied = attrsOf(false, (state & Val.DF_FROZEN) == 0, true, (state & Val.DF_SEALED) == 0);
			if ((at & Val.A_ACCESSOR) == 0 && at == implied) {
				objDelRaw(pr, key);
				Heap.arrSetRaw(a, idx, own);
			}
		}
		return r == Val.EXC() ? r : Val.ofArr(a);
	}

	// SetIntegrityLevel of an array: its state, its properties object's properties; a typed array with
	// elements cannot be sealed or frozen (its elements stay writable and configurable)
	static function arraySetIntegrity(a:Ptr, frozen:Bool):I64 {
		if (Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8) {
			if (Mem.getI32(a, Val.ARR_LEN) > 0) return throwError("TypeError", "Cannot " + (frozen ? "freeze" : "seal") + " array buffer views with elements");
			var pr = objBackingPtr(Val.ofArr(a));
			setIntegrityLevel(pr, frozen);
			return Val.ofArr(a);
		}
		var pr = arrMarkSlow(a);
		setIntegrityLevel(pr, frozen);
		if (frozen) Mem.setI32(a, Val.ARR_FLAGS, Mem.getI32(a, Val.ARR_FLAGS) | Val.ARR_FLAG_LEN_RO);
		return Val.ofArr(a);
	}

	// SetIntegrityLevel of a function: its virtual name and length made own properties (to be made not
	// configurable), its prototype property (not configurable already) read-only when frozen, then its
	// properties object's
	static function fnSetIntegrity(f:Ptr, frozen:Bool) {
		fnMaterialize(f, sName);
		fnMaterialize(f, sLength);
		if (frozen && fnHasProtoProp(f)) {
			fnGetCtorProto(f);
			setFnProtoReadOnly(f);
		}
		setIntegrityLevel(fnEnsureProps(f), frozen);
	}

	static function fnTestIntegrity(f:Ptr, frozen:Bool):Bool {
		if (fnVirtual(f, sName) || fnVirtual(f, sLength)) return false;
		if (frozen && fnHasProtoProp(f) && !fnProtoReadOnly(f)) return false;
		var pr = Mem.getPtr(f, Val.FN_PROPS);
		return !pr.isNull() && testIntegrityLevel(pr, frozen);
	}

	static function arrayTestIntegrity(a:Ptr, frozen:Bool):Bool {
		var pr = Mem.getPtr(a, Val.ARR_PROPS);
		if (pr.isNull()) return false;
		var state = getObjFlags(pr);
		if ((state & Val.DF_NOT_EXTENSIBLE) == 0) return false;
		if (Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8) return Mem.getI32(a, Val.ARR_LEN) == 0 && testIntegrityLevel(pr, frozen);
		if (frozen && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) == 0) return false;
		if ((state & (frozen ? Val.DF_FROZEN : Val.DF_SEALED)) == 0) {
			// (an element in the data is configurable and writable)
			for (i in 0...Mem.getI32(a, Val.ARR_LEN)) if (Heap.arrHasOwn(a, i)) return false;
		}
		return testIntegrityLevel(pr, frozen);
	}

	// [[PreventExtensions]] and [[IsExtensible]] of an array
	public static function arrayPreventExtensions(a:Ptr) {
		var pr = Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8 ? objBackingPtr(Val.ofArr(a)) : arrMarkSlow(a);
		setObjFlags(pr, getObjFlags(pr) | Val.DF_NOT_EXTENSIBLE);
	}
	public static inline function arrayIsExtensible(a:Ptr):Bool return (arrStateOf(a) & Val.DF_NOT_EXTENSIBLE) == 0;

	// TestIntegrityLevel (7.3.16)
	static function testIntegrityLevel(o:Ptr, frozen:Bool):Bool {
		var flags = getObjFlags(o);
		if ((flags & Val.DF_NOT_EXTENSIBLE) == 0) return false;
		if ((flags & (frozen ? Val.DF_FROZEN : Val.DF_SEALED)) != 0) return true;
		var keys = getOwnKeysArr(Val.ofObj(o), true);
		var syms = getOwnSymsArr(Val.ofObj(o));
		for (list in [keys, syms]) {
			var d = Mem.getPtr(list, Val.ARR_DATA);
			for (i in 0...Mem.getI32(list, Val.ARR_LEN)) {
				var at = ownAttrs(o, Val.asPtr(Mem.getI64(d, i * 8)));
				if ((at & Val.A_PERMANENT) == 0) return false;
				if (frozen && (at & Val.A_ACCESSOR) == 0 && (at & Val.A_READONLY) == 0) return false;
			}
		}
		return true;
	}

	// ---- A write refused ([[Set]] false): a TypeError in strict code (PutValue, ECMA-262 6.2.5.6) ----
	// Whether the code doing the write is strict comes from the write's inline cache: setPropICSlow and
	// setElemSlow keep its function's id in writeOwner, looked at only where a write is refused (an inline
	// cache hit never covers one). A setter's or a proxy trap's own code starts from -1 (not strict) and the
	// owner is restored after it; `with`'s writes and Reflect.set's are not strict. A builtin's own write
	// refused sees the last owner: the spec's Set for them throws anyway.
	public static var writeOwner = -1;
	// set by every refused write (Reflect.set's result)
	public static var writeRefused = false;

	static inline function icOwner(ic:Ptr, ownerOff:Int):Int return ic.isNull() ? -1 : Mem.getI32(ic, ownerOff);

	public static function refusedWrite(v:I64, key:Ptr, val:I64):I64 {
		writeRefused = true;
		if (writeOwner < 0 || writeOwner >= Ir.protos.length || !Ir.protos[writeOwner].strict) return val;
		var name = key.isNull() ? "" : Heap.isSymPtr(key) ? Heap.toHx(symToStr(key)) : Heap.toHx(key);
		var what = Val.isStr(v) ? "string '" + Heap.toHx(Val.asPtr(v)) + "'"
			: Val.isArr(v) ? "object '[object Array]'" : Val.isFn(v) ? "function" : Val.isObj(v) ? "object '#<Object>'" : Heap.toHx(toStrPtr(v));
		return throwError("TypeError", "Cannot assign to read only property '" + name + "' of " + what);
	}

	// whether a prototype chain has a flagged object (header bit 0: an accessor, a read-only property, a host
	// or exotic object): only then can an inherited property change what a [[Set]] does
	public static inline function chainFlagged(pv:I64):Bool {
		return pv == chainFlaggedProto && Heap.protoEpoch == chainFlaggedEpoch ? chainFlaggedResult : chainFlaggedWalk(pv);
	}
	// (the last chain asked about: a prototype's attributes, flags and links change only with protoEpoch)
	static var chainFlaggedProto:I64 = (0 : I64);
	static var chainFlaggedEpoch = -1;
	static var chainFlaggedResult = false;

	static function chainFlaggedWalk(pv:I64):Bool {
		var c = pv;
		var found = false;
		while (Val.isObj(c)) {
			var p = Val.asPtr(c);
			if ((Mem.getU16(p, -2) & 1) != 0) {
				found = true;
				break;
			}
			c = Mem.getI64(p, Val.OBJ_PROTO);
		}
		chainFlaggedProto = pv;
		chainFlaggedEpoch = Heap.protoEpoch;
		chainFlaggedResult = found;
		return found;
	}

	// OrdinarySet where the receiver lacks the key: the first prototype that has it decides. Its setter (the
	// value or EXC), a read-only property (the value, nothing set), else HOLE: the receiver gets an own property.
	static function inheritedSet(pv:I64, key:Ptr, recv:I64, val:I64):I64 {
		if (!chainFlagged(pv)) return Val.HOLE();
		var curVal = pv;
		while (Val.isObj(curVal)) {
			var cur = Val.asPtr(curVal);
			var r = objGetOwnRaw(cur, key);
			if (r != Val.HOLE()) {
				if ((Mem.getU16(cur, -2) & 1) == 0) return Val.HOLE();
				if (Val.isCell(r)) return callSetter(r, recv, val);
				return (ownAttrs(cur, key) & Val.A_READONLY) != 0 ? refusedWrite(recv, key, val) : Val.HOLE();
			}
			curVal = Mem.getI64(cur, Val.OBJ_PROTO);
		}
		return Val.HOLE();
	}

	public static function markNonEnum(objVal:I64, key:Ptr) {
		var p:Ptr;
		if (Val.isObj(objVal)) p = Val.asPtr(objVal);
		else if (Val.isFn(objVal)) {
			p = Mem.getPtr(Val.asPtr(objVal), Val.FN_PROPS);
			if (p.isNull()) return;
		} else if (Val.isArr(objVal)) {
			p = Mem.getPtr(Val.asPtr(objVal), Val.ARR_PROPS);
			if (p.isNull()) return;
		} else return;
		if (objGetOwnRaw(p, key) == Val.HOLE()) return;
		var a = ownAttrs(p, key);
		if ((a & Val.A_HIDDEN) == 0) setOwnAttrs(p, key, a | Val.A_HIDDEN);
	}

	static function unmarkNonEnum(p:Ptr, key:Ptr) {
		var a = ownAttrs(p, key);
		if ((a & Val.A_HIDDEN) != 0) setOwnAttrs(p, key, a & ~Val.A_HIDDEN);
	}

	// a property's descriptor, from its attributes (null: a plain data property, all true)
	static function getPropDesc(o:Ptr, key:Ptr):PropDesc {
		var a = ownAttrs(o, key);
		if (a == 0) return null;
		if ((a & Val.A_ACCESSOR) != 0) {
			var cell = objGetOwnRaw(o, key);
			var g = Val.isCell(cell) ? pairGetter(cell) : Val.UNDEF();
			var st = Val.isCell(cell) ? pairSetter(cell) : Val.UNDEF();
			return new PropDesc(true, g, st, false, (a & Val.A_HIDDEN) == 0, (a & Val.A_PERMANENT) == 0);
		}
		return new PropDesc(false, Val.UNDEF(), Val.UNDEF(), (a & Val.A_READONLY) == 0, (a & Val.A_HIDDEN) == 0, (a & Val.A_PERMANENT) == 0);
	}

	// a property's attributes as a descriptor gives them, on a present key (the value, or the accessor's pair,
	// set by the caller where it changes)
	static function setPropDesc(o:Ptr, key:Ptr, d:PropDesc) {
		var attrs = (d.enumerable ? 0 : Val.A_HIDDEN) | (d.configurable ? 0 : Val.A_PERMANENT)
			| (d.isAcc ? Val.A_ACCESSOR : d.writable ? 0 : Val.A_READONLY);
		if (d.isAcc) defineOwnRaw(o, key, accessorPair(d.get, d.set), attrs);
		else setOwnAttrs(o, key, attrs);
	}

	// Object.preventExtensions/seal/freeze's state (Val.DF_*): a dictionary's, 0 for a shaped object
	public static inline function getObjFlags(o:Ptr):Int {
		return Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0 ? 0 : Mem.getI32(Mem.getPtr(o, Val.OBJ_SHAPE), Val.DICT_FLAGS) & 7;
	}

	public static function setObjFlags(o:Ptr, flags:Int) {
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) Heap.objToDict(o);
		var d = Mem.getPtr(o, Val.OBJ_SHAPE);
		Mem.setI32(d, Val.DICT_FLAGS, (Mem.getI32(d, Val.DICT_FLAGS) & ~7) | (flags & 7));
		// (not extensible: the slow paths decide adds)
		Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
		Heap.markSlabHasExt(o);
		if (Heap.isProtoObj(o)) Heap.bumpEpoch();
	}

	// whether a prototype chain has an accessor (or, for a write, a read-only property) where key is first found
	static function protoHasAccessor(pv:I64, key:Ptr):Bool {
		if (!chainFlagged(pv)) return false;
		var curVal = pv;
		while (Val.isObj(curVal)) {
			var cur = Val.asPtr(curVal);
			var r = objGetOwnRaw(cur, key);
			if (r != Val.HOLE()) return Val.isCell(r);
			curVal = Mem.getI64(cur, Val.OBJ_PROTO);
		}
		return false;
	}

	static function protoHasAccessorOrRO(pv:I64, key:Ptr):Bool {
		if (!chainFlagged(pv)) return false;
		var curVal = pv;
		while (Val.isObj(curVal)) {
			var cur = Val.asPtr(curVal);
			var r = objGetOwnRaw(cur, key);
			if (r != Val.HOLE()) return Val.isCell(r) || (Mem.getU16(cur, -2) & 1) != 0 && (ownAttrs(cur, key) & Val.A_READONLY) != 0;
			curVal = Mem.getI64(cur, Val.OBJ_PROTO);
		}
		return false;
	}

	public static function defineMethod(objVal:I64, key:Ptr, fnVal:I64, flags:Int):Void {
		if (Val.isFn(fnVal)) {
			var fp = Val.asPtr(fnVal);
			Mem.setI64(fp, Val.FN_HOME, objVal);
			Heap.writeBarrierVal(fp, objVal);
		}
		var kind = flags & 3;
		var en = (flags & 4) != 0;
		// (a method or accessor is defined, not assigned: a function's virtual name or length is replaced)
		if (Val.isFn(objVal)) fnMaterialize(Val.asPtr(objVal), key);
		if (kind == 0) {
			// (no setter run)
			var mo = objBackingPtr(objVal);
			if (mo.isNull()) return;
			defineOwnRaw(mo, key, fnVal, en ? 0 : Val.A_HIDDEN);
			if (Heap.isProtoObj(mo)) Heap.bumpEpoch();
			return;
		}
		var o = objBackingPtr(objVal);
		if (o.isNull()) return;
		var prev = getPropDesc(o, key);
		var g = (prev != null && prev.isAcc) ? prev.get : Val.UNDEF();
		var s = (prev != null && prev.isAcc) ? prev.set : Val.UNDEF();
		if (kind == 1) g = fnVal else s = fnVal;
		defineOwnRaw(o, key, accessorPair(g, s), Val.A_ACCESSOR | (en ? 0 : Val.A_HIDDEN));
	}

	public static function defineMethodComp(objVal:I64, keyVal:I64, fnVal:I64, flags:Int):I64 {
		var kp = toPropKey(keyVal);
		if (hasExc) return Val.EXC();
		// (SetFunctionName with the key computed: "[description]" for a symbol, "get "/"set " for an accessor)
		if (Val.isFn(fnVal) && Mem.getI32(Val.asPtr(fnVal), Val.FN_PROTO_ID) >= 0 && fnVirtual(Val.asPtr(fnVal), sName)
			&& Heap.strLen(Val.asPtr(fnVirtualValue(Val.asPtr(fnVal), sName))) == 0) {
			var base = if (Heap.isSymPtr(kp)) {
				var d = Mem.getPtr(kp, Val.SYM_DESC);
				d.isNull() ? "" : "[" + Heap.toHx(d) + "]";
			} else Heap.toHx(kp);
			var kind = flags & 3;
			fnDefineOwn(Val.asPtr(fnVal), sName, Val.ofStr(Heap.fromHx((kind == 1 ? "get " : kind == 2 ? "set " : "") + base)));
		}
		defineMethod(objVal, kp, fnVal, flags);
		return Val.UNDEF();
	}

	public static function defineAccessorFast(objVal:I64, key:Ptr, getVal:I64, setVal:I64, en:Bool, cf:Bool):Void {
		if (Val.isFn(objVal)) fnMaterialize(Val.asPtr(objVal), key);
		var o = objBackingPtr(objVal);
		if (o.isNull()) return;
		defineOwnRaw(o, key, accessorPair(getVal, setVal), Val.A_ACCESSOR | (en ? 0 : Val.A_HIDDEN) | (cf ? 0 : Val.A_PERMANENT));
	}

	// ToPropertyDescriptor (ECMA-262 6.2.6.5): each field's presence (HasProperty), then its value (Get), in the
	// spec's order (enumerable, configurable, value, writable, get, set); null where that threw
	public static function toPropDesc(descObj:I64):FullDesc {
		if (!Val.isObj(descObj) && !Val.isArr(descObj) && !Val.isFn(descObj)) {
			throwError("TypeError", "Property description must be an object");
			return null;
		}
		var d = new FullDesc();
		inline function field(name:String):Bool {
			var present = inOp(Val.ofStr(Heap.internHx(name)), descObj);
			return !hasExc && present;
		}
		inline function read(name:String):I64 return getProp(descObj, Heap.internHx(name));
		d.hasE = field("enumerable");
		if (hasExc) return null;
		if (d.hasE) { d.e = truthy(read("enumerable")); if (hasExc) return null; }
		d.hasC = field("configurable");
		if (hasExc) return null;
		if (d.hasC) { d.c = truthy(read("configurable")); if (hasExc) return null; }
		d.hasV = field("value");
		if (hasExc) return null;
		if (d.hasV) { d.v = read("value"); if (hasExc) return null; }
		d.hasW = field("writable");
		if (hasExc) return null;
		if (d.hasW) { d.w = truthy(read("writable")); if (hasExc) return null; }
		d.hasG = field("get");
		if (hasExc) return null;
		if (d.hasG) {
			d.g = read("get");
			if (hasExc) return null;
			if (d.g != Val.UNDEF() && !Val.isFn(d.g)) { throwError("TypeError", "Getter must be a function"); return null; }
		}
		d.hasS = field("set");
		if (hasExc) return null;
		if (d.hasS) {
			d.s = read("set");
			if (hasExc) return null;
			if (d.s != Val.UNDEF() && !Val.isFn(d.s)) { throwError("TypeError", "Setter must be a function"); return null; }
		}
		if ((d.hasG || d.hasS) && (d.hasV || d.hasW)) {
			throwError("TypeError", "Invalid property descriptor. Cannot both specify accessors and a value or writable attribute");
			return null;
		}
		return d;
	}

	public static function defineOwnProp(objVal:I64, key:Ptr, descObj:I64):I64 {
		var d = toPropDesc(descObj);
		if (d == null) return Val.EXC();
		return defineOwnPropDesc(objVal, key, d);
	}

	// ObjectDefineProperties (ECMA-262 20.1.2.3.1): every enumerable own property's descriptor read first, in
	// [[OwnPropertyKeys]] order, then each defined
	public static function defineProperties(objVal:I64, props:I64):I64 {
		if (props == Val.UNDEF() || props == Val.NULL()) return throwError("TypeError", "Cannot convert undefined or null to object");
		// (ToObject: a string's indices are its enumerable own properties, a character no descriptor; other primitives have none)
		if (Val.isStr(props)) return Heap.strLen(Val.asPtr(props)) > 0 ? throwError("TypeError", "Property description must be an object") : objVal;
		if (!Val.isObj(props) && !Val.isArr(props) && !Val.isFn(props)) return objVal;
		var keys:Array<Ptr> = [];
		var ks = getOwnKeysArr(props);
		var kd = Mem.getPtr(ks, Val.ARR_DATA);
		for (i in 0...Mem.getI32(ks, Val.ARR_LEN)) keys.push(Val.asPtr(Mem.getI64(kd, i * 8)));
		var syms = getOwnSymsArr(props);
		var sd = Mem.getPtr(syms, Val.ARR_DATA);
		var symOwner = Val.isObj(props) ? Val.asPtr(props) : Mem.getPtr(Val.asPtr(props), Val.isArr(props) ? Val.ARR_PROPS : Val.FN_PROPS);
		for (i in 0...Mem.getI32(syms, Val.ARR_LEN)) {
			var kp = Val.asPtr(Mem.getI64(sd, i * 8));
			if (!isNonEnum(symOwner, kp)) keys.push(kp);
		}
		var descs:Array<FullDesc> = [];
		for (k in keys) {
			var dv = getProp(props, k);
			if (hasExc) return Val.EXC();
			var d = toPropDesc(dv);
			if (d == null) return Val.EXC();
			descs.push(d);
		}
		for (i in 0...keys.length) {
			defineOwnPropDesc(objVal, keys[i], descs[i]);
			if (hasExc) return Val.EXC();
		}
		return objVal;
	}

	public static function defineOwnPropDesc(objVal:I64, key:Ptr, d:FullDesc):I64 {
		if (Val.isArr(objVal) && Mem.getI32(Val.asPtr(objVal), Val.ARR_KIND) < Val.ELEM_U8) {
			// (ArrayDefineOwnProperty, 10.4.2.1)
			var a = Val.asPtr(objVal);
			if (key == sLength) return arrayDefineLength(a, d);
			var idx = parseArrayIdx(key);
			if (idx >= 0) return arrayDefineIndex(a, idx, key, d);
		}
		if (Val.isFn(objVal)) {
			var f = Val.asPtr(objVal);
			if (key == sPrototype && fnHasProtoProp(f)) return fnDefinePrototype(objVal, f, d);
			fnMaterialize(f, key);
		}
		var o = objBackingPtr(objVal);
		if (o.isNull()) return throwError("TypeError", "Object.defineProperty called on non-object");
		var hasGet = d.hasG, hasSet = d.hasS, hasVal = d.hasV, hasW = d.hasW, hasE = d.hasE, hasC = d.hasC;
		var isAccDesc = hasGet || hasSet;
		var isDataDesc = hasVal || hasW;
		var gVal = d.g, sVal = d.s, vVal = d.v, wVal = d.w, eVal = d.e, cVal = d.c;

		var curVal = objGetOwn(o, key);
		var exists = curVal != Val.HOLE();
		var flags = getObjFlags(o);
		if (!exists) {
			if ((flags & 1) != 0) return throwError("TypeError", "Cannot define property on non-extensible object");
			if (isAccDesc) defineOwnRaw(o, key, accessorPair(gVal, sVal), attrsOf(true, false, eVal, cVal));
			else defineOwnRaw(o, key, vVal, attrsOf(false, wVal, eVal, cVal));
			return objVal;
		}
		var prev = getPropDesc(o, key);
		var prevIsAcc = prev != null && prev.isAcc;
		var prevW = prev != null ? prev.writable : ((flags & 4) == 0);
		var prevE = prev != null ? prev.enumerable : !isNonEnum(o, key);
		var prevC = prev != null ? prev.configurable : ((flags & 2) == 0);
		var prevG = prevIsAcc ? prev.get : Val.UNDEF();
		var prevS = prevIsAcc ? prev.set : Val.UNDEF();
		if (!prevC) {
			if (hasC && cVal) return throwError("TypeError", "Cannot redefine non-configurable property");
			if (hasE && eVal != prevE) return throwError("TypeError", "Cannot redefine non-configurable property");
			if ((isAccDesc && !prevIsAcc) || (isDataDesc && prevIsAcc)) return throwError("TypeError", "Cannot redefine non-configurable property");
			if (prevIsAcc) {
				if (hasGet && gVal != prevG) return throwError("TypeError", "Cannot redefine non-configurable property");
				if (hasSet && sVal != prevS) return throwError("TypeError", "Cannot redefine non-configurable property");
			} else if (!prevW) {
				if (hasW && wVal) return throwError("TypeError", "Cannot redefine non-configurable property");
				if (hasVal && !strictEq(vVal, curVal) && !(Val.isDbl(vVal) && Val.isDbl(curVal) && Val.asDbl(vVal) != Val.asDbl(vVal) && Val.asDbl(curVal) != Val.asDbl(curVal))) {
					return throwError("TypeError", "Cannot redefine non-configurable property");
				}
			}
		}
		var newE = hasE ? eVal : prevE;
		var newC = hasC ? cVal : prevC;
		if (isAccDesc) {
			var newG = hasGet ? gVal : (prevIsAcc ? prevG : Val.UNDEF());
			var newS = hasSet ? sVal : (prevIsAcc ? prevS : Val.UNDEF());
			defineOwnRaw(o, key, accessorPair(newG, newS), attrsOf(true, false, newE, newC));
		} else if (isDataDesc || !prevIsAcc) {
			var newW = hasW ? wVal : (prevIsAcc ? false : prevW);
			var newV = hasVal ? vVal : (prevIsAcc ? Val.UNDEF() : curVal);
			defineOwnRaw(o, key, newV, attrsOf(false, newW, newE, newC));
		} else {
			defineOwnRaw(o, key, accessorPair(prevG, prevS), attrsOf(true, false, newE, newC));
		}
		return objVal;
	}

	public static function getOwnDescObj(objVal:I64, key:Ptr):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(objVal)) return ProxyRt.trapGetOwnPropDesc(objVal, key);
		if (Val.isArr(objVal)) {
			var a = Val.asPtr(objVal);
			if (key == sLength) {
				var out = Heap.newObj(objProto);
				objSetOwn(out, sValue, Val.ofInt(Mem.getI32(a, Val.ARR_LEN)));
				objSetOwn(out, Heap.internHx("writable"), Val.ofBool((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) == 0));
				objSetOwn(out, Heap.internHx("enumerable"), Val.FALSE());
				objSetOwn(out, Heap.internHx("configurable"), Val.FALSE());
				return Val.ofObj(out);
			}
			var idx = parseArrayIdx(key);
			// (an element in the data: the attributes the array's state gives it; else one in the properties object)
			if (idx >= 0 && Heap.arrHasOwn(a, idx)) {
				var state = Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8 ? arrStateOf(a) : 0;
				var out = Heap.newObj(objProto);
				objSetOwn(out, sValue, Heap.arrGet(a, idx));
				objSetOwn(out, Heap.internHx("writable"), Val.ofBool((state & Val.DF_FROZEN) == 0));
				objSetOwn(out, Heap.internHx("enumerable"), Val.TRUE());
				objSetOwn(out, Heap.internHx("configurable"), Val.ofBool((state & Val.DF_SEALED) == 0));
				return Val.ofObj(out);
			}
			if (idx >= 0 && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0) return Val.UNDEF();
		}
		if (Val.isFn(objVal)) {
			var fp = Val.asPtr(objVal);
			var pr = Mem.getPtr(fp, Val.FN_PROPS);
			var hasInProps = !pr.isNull() && objGetOwn(pr, key) != Val.HOLE();
			if (!hasInProps) {
				if (fnVirtual(fp, key)) {
					var out = Heap.newObj(objProto);
					objSetOwn(out, sValue, fnVirtualValue(fp, key));
					objSetOwn(out, Heap.internHx("writable"), Val.FALSE());
					objSetOwn(out, Heap.internHx("enumerable"), Val.FALSE());
					objSetOwn(out, Heap.internHx("configurable"), Val.TRUE());
					return Val.ofObj(out);
				}
				if (key == sPrototype && fnHasProtoProp(fp)) {
					var out = Heap.newObj(objProto);
					objSetOwn(out, sValue, fnGetCtorProto(fp));
					objSetOwn(out, Heap.internHx("writable"), Val.ofBool(!fnProtoReadOnly(fp)));
					objSetOwn(out, Heap.internHx("enumerable"), Val.FALSE());
					objSetOwn(out, Heap.internHx("configurable"), Val.FALSE());
					return Val.ofObj(out);
				}
			}
		}
		var o = Ptr.nil();
		if (Val.isObj(objVal)) o = Val.asPtr(objVal);
		else if (Val.isArr(objVal)) o = Mem.getPtr(Val.asPtr(objVal), Val.ARR_PROPS);
		else if (Val.isFn(objVal)) o = Mem.getPtr(Val.asPtr(objVal), Val.FN_PROPS);
		if (o.isNull()) return Val.UNDEF();
		var curVal = objGetOwn(o, key);
		if (curVal == Val.HOLE()) {
			if (Host.onNamedGet != null && Val.isObj(objVal) && (Mem.getU16(o, -2) & 1) != 0) {
				var h = Host.getHostObj(objVal);
				if (h != null) {
					var nv = Host.onNamedGet(h, Heap.toHx(key));
					if (nv != Val.HOLE()) {
						var out = Heap.newObj(objProto);
						objSetOwn(out, sValue, nv);
						objSetOwn(out, Heap.internHx("writable"), Val.TRUE());
						objSetOwn(out, Heap.internHx("enumerable"), Val.TRUE());
						objSetOwn(out, Heap.internHx("configurable"), Val.TRUE());
						return Val.ofObj(out);
					}
				}
			}
			return Val.UNDEF();
		}
		var d = getPropDesc(o, key);
		var flags = getObjFlags(o);
		var out = Heap.newObj(objProto);
		if (d != null && d.isAcc) {
			objSetOwn(out, Heap.internHx("get"), d.get);
			objSetOwn(out, Heap.internHx("set"), d.set);
			objSetOwn(out, Heap.internHx("enumerable"), Val.ofBool(d.enumerable));
			objSetOwn(out, Heap.internHx("configurable"), Val.ofBool(d.configurable));
		} else {
			objSetOwn(out, sValue, curVal);
			objSetOwn(out, Heap.internHx("writable"), Val.ofBool(d != null ? d.writable : (flags & 4) == 0));
			objSetOwn(out, Heap.internHx("enumerable"), Val.ofBool(d != null ? d.enumerable : !isNonEnum(o, key)));
			objSetOwn(out, Heap.internHx("configurable"), Val.ofBool(d != null ? d.configurable : (flags & 2) == 0));
		}
		return Val.ofObj(out);
	}

	static var dateSlots:Array<Float> = [];
	static var dateFree:Array<Int> = [];
	static var dateOverflow:Map<String, Float> = new Map();

	static function makeDateObj(ms:Float):I64 {
		var o = Heap.newObj(dateProto);
		var slot:Int;
		if (dateFree.length > 0) {
			slot = dateFree.pop();
			dateSlots[slot] = ms;
		} else if (dateSlots.length < RegExpRt.RX_ID_OVERFLOW) {
			slot = dateSlots.length;
			dateSlots.push(ms);
		} else {
			slot = RegExpRt.RX_ID_OVERFLOW;
			dateOverflow.set(Std.string(o.toI64()), ms);
		}
		Mem.setI16(o, -2, RegExpRt.OBJ_FLAG_DATE | (slot << 3));
		Heap.markSlabHasExt(o);
		return Val.ofObj(o);
	}

	static function setDateMs(v:I64, ms:Float):Float {
		var o = Val.asPtr(v);
		var fl = Mem.getU16(o, -2);
		var slot = fl >>> 3;
		if (slot < RegExpRt.RX_ID_OVERFLOW) dateSlots[slot] = ms;
		else dateOverflow.set(Std.string(o.toI64()), ms);
		return ms;
	}

	static function getDateMs(v:I64):Float {
		if (!Val.isObj(v)) return Math.NaN;
		var o = Val.asPtr(v);
		var fl = Mem.getU16(o, -2);
		if ((fl & RegExpRt.OBJ_FLAG_DATE) == 0) return Math.NaN;
		var slot = fl >>> 3;
		if (slot < RegExpRt.RX_ID_OVERFLOW) return dateSlots[slot];
		var ov = dateOverflow.get(Std.string(o.toI64()));
		return ov == null ? Math.NaN : ov;
	}

	public static function isNonEnum(objPtr:Ptr, key:Ptr):Bool {
		if ((Mem.getU16(objPtr, -2) & RegExpRt.OBJ_FLAG_REGEXP) != 0 && key == RegExpRt.sLastIndex) return true;
		return (ownAttrs(objPtr, key) & Val.A_HIDDEN) != 0;
	}

	// an object the collector found dead, flagged (header bit 0, a date): what refers to it from outside
	public static function sweptObject(objPtr:Ptr) {
		var fl = Mem.getU16(objPtr, -2);
		if ((fl & 1) != 0) {
			if (ProxyRt.hasWeak) ProxyRt.onSweepDeadKey(objPtr);
			Host.onSweepDeadObj(objPtr);
			RegExpRt.onSweepDeadObj(objPtr);
		}
		if ((fl & RegExpRt.OBJ_FLAG_DATE) != 0) {
			var slot = fl >>> 3;
			if (slot < RegExpRt.RX_ID_OVERFLOW) dateFree.push(slot);
			else dateOverflow.remove(Std.string(objPtr.toI64()));
		}
	}

	static var shapeForInKeys:Map<Int, Ptr> = new Map();
	static var shapeOwnSlots:Map<Int, Array<Int>> = new Map();
	static var objProtoEnumEpoch:Int = -1;
	static var objProtoHasEnum:Bool = false;

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		// (a collection can free the prototype the chain cache names, and reuse its address)
		chainFlaggedEpoch = -1;
		if (globalObj != (0 : I64)) markVal(globalObj);
		if (globalThisVal != (0 : I64)) markVal(globalThisVal);
		for (s in Ir.globalStrs) markPtr(s);
		markVal(objProto);
		markVal(arrProto);
		markVal(arrCtorVal);
		markVal(fnProto);
		markVal(strProto);
		markVal(numProto); markVal(boolProto);
		BigIntRt.traceRoots(markVal);
		ModuleRt.traceRoots(markVal);
		markVal(errProto);
		markVal(typeErrProto);
		markVal(rangeErrProto);
		markVal(refErrProto);
		markVal(syntaxErrProto);
		markVal(evalErrProto);
		markVal(uriErrProto);
		markVal(aggErrProto);
		markVal(typedProto);
		markVal(typedCtor);
		for (p in typedKindProtos) markVal(p);
		for (c in typedKindCtors) markVal(c);
		markVal(arrSpeciesPair);
		markVal(mapProto);
		markVal(setProto);
		markVal(dateProto);
		markVal(symProto);
		markVal(iterProto);
		markVal(abProto);
		markVal(dvProto);
		markVal(evalFnVal);
		markPtr(symIterator); markPtr(symAsyncIterator); markPtr(symToStringTag);
		markPtr(symToPrimitive); markPtr(symHasInstance); markPtr(symSpecies);
		markPtr(symIsConcatSpreadable); markPtr(symMatch); markPtr(symReplace);
		markPtr(symSearch); markPtr(symSplit); markPtr(symUnscopables);
		markPtr(symIterState); markPtr(symBrand);
		for (sp in symReg) markPtr(sp);
		RegExpRt.traceRoots(markVal, markPtr);
		PromiseRt.traceRoots(markVal, markPtr);
		ProxyRt.traceRoots(markVal, markPtr);
		Host.traceRoots(markVal, markPtr);
		if (hasExc) markVal(excVal);
		markPtr(sLength); markPtr(sPrototype); markPtr(sConstructor);
		markPtr(sMessage); markPtr(sName); markPtr(sValue); markPtr(sDone);
		markPtr(sNext); markPtr(sReturn); markPtr(sSize);
		markPtr(sBuffer); markPtr(sByteOffset); markPtr(sByteLength); markPtr(sBpe);
		markPtr(sToString); markPtr(sValueOf); markPtr(sUndefined); markPtr(sNull);
		markPtr(sTrue); markPtr(sFalse); markPtr(sNaN); markPtr(sInf); markPtr(sNegInf);
		markPtr(sZero); markPtr(sNumber); markPtr(sString); markPtr(sBoolean);
		markPtr(sObject); markPtr(sFunction); markPtr(sSymbol); markPtr(sDescription); markPtr(sProto);
		markPtr(sPush); markPtr(sPop);
		markPtr(sCharCodeAt); markPtr(sCharAt); markPtr(sIsArray); markPtr(sSubstring); markPtr(sImul); markPtr(sToJSON);
		if (!smallIntStrs.isNull()) {
			for (i in 0...4224) {
				var sp = Mem.getPtr(smallIntStrs, i * 8);
				if (!sp.isNull()) markPtr(sp);
			}
		}
		for (kp in shapeForInKeys) markPtr(kp);
		for (p in joinActive) markPtr(p);
		for (p in jsonActive) markPtr(p);
		markPtr(jGap);
		if (jReplFn != (0 : I64)) markVal(jReplFn);
		if (jReplList != null) for (p in jReplList) markPtr(p);
		markPtr(jpStr);
	}

	public static function throwError(name:String, msg:String):I64 {
		var o = Heap.newObj(errProtoFor(name));
		// (its name its prototype's, as the error's constructor would make it; an error type without one: own)
		if (errProtoFor(name) == errProto && name != "Error") defineOwnRaw(o, sName, Val.ofStr(Heap.internHx(name)), Val.A_HIDDEN);
		defineOwnRaw(o, sMessage, Val.ofStr(Heap.fromHx(msg)), Val.A_HIDDEN);
		return throwExc(Val.ofObj(o));
	}

	// Whether `key` on the object Tier 1 fuses calls of builtin `bid` through (Array.prototype, String.prototype
	// or Array) still holds that builtin: the fused code assumes it and checks only the prototype epoch after.
	public static function fusedBuiltinIntact(bid:Int, key:Ptr):Bool {
		var holder = bid == B_ARR_PUSH || bid == B_ARR_POP ? arrProto
			: bid == B_STR_CHARCODEAT || bid == B_STR_CHARAT || bid == B_STR_SUBSTRING ? strProto
			: bid == B_ARR_ISARRAY ? arrCtorVal : (0 : I64);
		if (holder == (0 : I64) || ProxyRt.hasAnyProxy) return false;
		// (the holder's own data property: an accessor there would run code, so it is not the builtin)
		var hp = Val.isObj(holder) ? Val.asPtr(holder) : Val.isFn(holder) ? Mem.getPtr(Val.asPtr(holder), Val.FN_PROPS) : Ptr.nil();
		if (hp.isNull()) return false;
		var v = objGetOwnRaw(hp, key);
		return Val.isFn(v) && Mem.getI32(Val.asPtr(v), Val.FN_PROTO_ID) == -(bid + 1);
	}

	// ---- A function's name and length ----
	// Own properties, not writable, enumerable or configurable... configurable: ECMA-262 10.2.9-10. Until a
	// program redefines or deletes one they are virtual, made from the function: a JS function's code's name
	// (Ir.nameClosure for inferred names) and arity, a native's registered name (builtinNames, by builtin id;
	// a host function's in Host) and arity. FN_OWN_NAME/FN_OWN_LENGTH (header bits) say the property is its
	// properties object's from then on (or gone). No function needs a properties object for them.
	public static inline var FN_OWN_NAME = 0x10;
	public static inline var FN_OWN_LENGTH = 0x20;

	// ---- [[Construct]] and the prototype property ----
	// A JS function's are its code's (Proto.isCtor, Proto.protoKind); a native's: FN_CTOR on the built-in
	// constructors, set with their prototype (fnSetProp) or by markCtor; bound functions and callable
	// proxies are what their target is. The prototype property is not enumerable or configurable, writable
	// until FN_PROTO_RO (a class's, a built-in's); its value is FN_CTOR_PROTO, made when first used, and
	// FN_PROTO_MADE says FN_CTOR_PROTO holds it even where it is null (the JIT reads null as not made).
	public static inline var FN_CTOR = 0x40;
	public static inline var FN_PROTO_RO = 0x80;
	public static inline var FN_PROTO_MADE = 0x100;

	public static function isConstructor(v:I64):Bool {
		if (!Val.isFn(v)) return false;
		var f = Val.asPtr(v);
		var pid = Mem.getI32(f, Val.FN_PROTO_ID);
		if (pid >= 0) return pid < Ir.protos.length && Ir.protos[pid].isCtor;
		var bid = -pid - 1;
		if (bid == B_BOUND_CALL || bid == ProxyRt.B_PROXY_CALL) {
			var st = Mem.getI64(f, Val.FN_HOME);
			return Val.isArr(st) && isConstructor(Heap.arrGet(Val.asPtr(st), 0));
		}
		// (host functions as they were: all constructible; WebIDL's operations are not, with the DOM's move)
		if (bid == Host.B_HOST_CALL) return true;
		return (Mem.getU16(f, -2) & FN_CTOR) != 0;
	}

	// a function as an error message names it: its name, else "Value"
	public static function describeFn(v:I64):String {
		if (!Val.isFn(v)) return "Value";
		// (its own name as data, no getter run for a message)
		var f = Val.asPtr(v);
		var pr = Mem.getPtr(f, Val.FN_PROPS);
		var n = fnVirtual(f, sName) ? fnVirtualValue(f, sName) : pr.isNull() ? Val.UNDEF() : objGetOwnRaw(pr, sName);
		return Val.isStr(n) && Heap.strLen(Val.asPtr(n)) > 0 ? Heap.toHx(Val.asPtr(n)) : "Value";
	}

	// a built-in's property: not enumerable, writable and configurable (ECMA-262 18, "unless otherwise specified")
	public static function defBuiltin(holder:I64, key:Ptr, v:I64) {
		defineOwnRaw(objBackingPtr(holder), key, v, Val.A_HIDDEN);
		Heap.bumpEpoch();
	}

	// a built-in's value property (Math's and Number's constants, the well-known symbols): not writable,
	// enumerable or configurable
	public static function defBuiltinConst(holder:I64, key:Ptr, v:I64) {
		defineOwnRaw(objBackingPtr(holder), key, v, Val.A_HIDDEN | Val.A_READONLY | Val.A_PERMANENT);
		Heap.bumpEpoch();
	}

	// a built-in's @@toStringTag: not writable or enumerable, configurable
	public static function defToStringTag(holder:I64, tag:String)
		defineOwnRaw(objBackingPtr(holder), symToStringTag, Val.ofStr(Heap.internHx(tag)), Val.A_HIDDEN | Val.A_READONLY);

	// a built-in constructor's prototype: not writable (ECMA-262's "prototype" of each constructor)
	public static function defineCtorProto(ctor:I64, proto:I64) {
		fnSetProp(Val.asPtr(ctor), sPrototype, proto);
		setFnProtoReadOnly(Val.asPtr(ctor));
		// (and the prototype's constructor: writable, configurable, not enumerable)
		var po = objBackingPtr(proto);
		if (!po.isNull() && objGetOwnRaw(po, sConstructor) == Val.HOLE()) {
			defineOwnRaw(po, sConstructor, ctor, Val.A_HIDDEN);
			Heap.bumpEpoch();
		}
	}

	// a built-in constructor's get [Symbol.species]() { return this } (not enumerable, configurable)
	public static function defineSpecies(ctor:I64):I64 {
		var g = makeNativeFn(B_SPECIES_GET, 0);
		setNativeName(g, "get [Symbol.species]");
		var pair = accessorPair(g, Val.UNDEF());
		var props = objBackingPtr(ctor);
		defineOwnRaw(props, symSpecies, pair, Val.A_HIDDEN | Val.A_ACCESSOR);
		// (its properties a dictionary now: marked as a prototype's, so that every change bumps the epoch and
		// reads of its data properties are cached by value, as a constructor's without properties are)
		Heap.markProto(Val.ofObj(props), true);
		Heap.bumpEpoch();
		return pair;
	}

	// Array and its @@species as made (ArrayRt.speciesCreate's shortcut: a plain array's species is Array while
	// Array.prototype.constructor is Array and Array[@@species] is this accessor)
	public static var arrSpeciesPair:I64 = (0 : I64);

	// GetPrototypeFromConstructor(newTarget, fallback): a native constructor's instance's prototype
	public static function protoFromNewTarget(fallback:I64):I64 {
		var nt = Vm.getNewTarget();
		if (!Val.isFn(nt)) return fallback;
		var np = getProp(nt, sPrototype);
		if (hasExc) return Val.EXC();
		return Val.isObj(np) || Val.isArr(np) || Val.isFn(np) ? np : fallback;
	}

	public static inline function markCtor(fnVal:I64) {
		var f = Val.asPtr(fnVal);
		Mem.setI16(f, -2, Mem.getU16(f, -2) | FN_CTOR);
	}

	public static function fnHasProtoProp(f:Ptr):Bool {
		if ((Mem.getU16(f, -2) & FN_PROTO_MADE) != 0) return true;
		var cp = Mem.getI64(f, Val.FN_CTOR_PROTO);
		if (cp != (0 : I64) && cp != Val.NULL()) return true;
		var pid = Mem.getI32(f, Val.FN_PROTO_ID);
		return pid >= 0 && pid < Ir.protos.length && Ir.protos[pid].protoKind != Ir.PROTO_NONE;
	}

	static inline function fnProtoReadOnly(f:Ptr):Bool
		return (Mem.getU16(f, -2) & FN_PROTO_RO) != 0;

	public static inline function setFnProtoReadOnly(f:Ptr)
		Mem.setI16(f, -2, Mem.getU16(f, -2) | FN_PROTO_RO | FN_PROTO_MADE);

	// [[DefineOwnProperty]] of a function's prototype (ValidateAndApplyPropertyDescriptor on a property that
	// is not configurable)
	static function fnDefinePrototype(objVal:I64, f:Ptr, d:FullDesc):I64 {
		if (d.hasC && d.c || d.hasE && d.e || d.hasG || d.hasS) return throwError("TypeError", "Cannot redefine property: prototype");
		if (fnProtoReadOnly(f)) {
			if (d.hasW && d.w || d.hasV && !sameValue(d.v, fnGetCtorProto(f))) return throwError("TypeError", "Cannot redefine property: prototype");
			return objVal;
		}
		if (d.hasV) fnSetProp(f, sPrototype, d.v);
		if (d.hasW && !d.w) setFnProtoReadOnly(f);
		return objVal;
	}
	static var builtinNames:Array<String> = [];

	public static inline function fnVirtual(f:Ptr, key:Ptr):Bool {
		return key == sName ? (Mem.getU16(f, -2) & FN_OWN_NAME) == 0 : key == sLength && (Mem.getU16(f, -2) & FN_OWN_LENGTH) == 0;
	}

	public static function fnVirtualValue(f:Ptr, key:Ptr):I64 {
		if (key == sLength) return Val.ofInt(Mem.getI32(f, Val.FN_ARITY));
		var pid = Mem.getI32(f, Val.FN_PROTO_ID);
		var n:String = null;
		if (pid >= 0) {
			n = pid < Ir.protos.length ? Ir.protos[pid].name : "";
			if (n == "<anon>" || n == "<script>") n = "";
		} else {
			var bid = -pid - 1;
			n = bid == Host.B_HOST_CALL ? Host.nativeName(f) : bid < builtinNames.length ? builtinNames[bid] : null;
		}
		return n == null || n == "" ? Val.ofStr(Heap.emptyStr) : Val.ofStr(Heap.internHx(n));
	}

	// the virtual name or length made a real property (before a program redefines or deletes it)
	public static function fnMaterialize(f:Ptr, key:Ptr) {
		if (fnVirtual(f, key)) fnDefineOwn(f, key, fnVirtualValue(f, key));
	}

	static function fnDefineOwn(f:Ptr, key:Ptr, val:I64) {
		Mem.setI16(f, -2, Mem.getU16(f, -2) | (key == sName ? FN_OWN_NAME : FN_OWN_LENGTH));
		defineOwnRaw(fnEnsureProps(f), key, val, Val.A_HIDDEN | Val.A_READONLY);
	}

	// a native function made with its name
	public static function nativeFn(name:String, bid:Int, arity:Int):I64 {
		var f = makeNativeFn(bid, arity);
		setNativeName(f, name);
		return f;
	}

	// a native's name: by its builtin id where that is its own, else (an id shared by functions of other names,
	// a bound function) its own property
	public static function setNativeName(fnVal:I64, name:String) {
		var f = Val.asPtr(fnVal);
		var pid = Mem.getI32(f, Val.FN_PROTO_ID);
		var bid = -pid - 1;
		if (pid < 0 && bid == Host.B_HOST_CALL && Host.setNativeName(f, name)) return;
		if (pid < 0 && bid != Host.B_HOST_CALL && bid != B_BOUND_CALL) {
			while (builtinNames.length <= bid) builtinNames.push(null);
			if (builtinNames[bid] == null) {
				builtinNames[bid] = name;
				return;
			}
			if (builtinNames[bid] == name) return;
		}
		fnDefineOwn(f, sName, Val.ofStr(Heap.internHx(name)));
	}

	// the builtins left unnamed when installed: a global's value is named after the global
	static function nameGlobalNatives() {
		for (g in 0...Ir.globalNames.length) {
			var v = Mem.getI64(Ir.globals, g * 8);
			if (!Val.isFn(v)) continue;
			var pid = Mem.getI32(Val.asPtr(v), Val.FN_PROTO_ID);
			var bid = -pid - 1;
			if (pid < 0 && bid != Host.B_HOST_CALL && (bid >= builtinNames.length || builtinNames[bid] == null)) setNativeName(v, Ir.globalNames[g]);
		}
	}

	public static function makeNativeFn(builtinId:Int, arity:Int):I64 {
		return Val.ofFn(Heap.newFn(-(builtinId + 1), arity, Ptr.nil(), Ptr.nil(), Val.NULL()));
	}

	public static function makeBoundNative(builtinId:Int, arity:Int, stateVal:I64):I64 {
		var f = Heap.newFn(-(builtinId + 1), arity, Ptr.nil(), Ptr.nil(), Val.NULL());
		Mem.setI64(f, Val.FN_HOME, stateVal);
		Heap.writeBarrierVal(f, stateVal);
		return Val.ofFn(f);
	}

	public static function init() {
		Heap.init();
		Heap.onSweepDeadObj = sweptObject;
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
		sNext        = Heap.internHx("next");
		sReturn      = Heap.internHx("return");
		sSize        = Heap.internHx("size");
		sBuffer      = Heap.internHx("buffer");
		sByteOffset  = Heap.internHx("byteOffset");
		sByteLength  = Heap.internHx("byteLength");
		sBpe         = Heap.internHx("BYTES_PER_ELEMENT");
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
		sSymbol      = Heap.internHx("symbol");
		sDescription = Heap.internHx("description");
		sProto       = Heap.internHx("__proto__");
		sPush        = Heap.internHx("push");
		sPop         = Heap.internHx("pop");
		sCharCodeAt  = Heap.internHx("charCodeAt");
		sCharAt      = Heap.internHx("charAt");
		sIsArray     = Heap.internHx("isArray");
		sSubstring   = Heap.internHx("substring");
		sImul        = Heap.internHx("imul");
		sToJSON      = Heap.internHx("toJSON");

		smallIntStrs = Heap.rawCalloc(4224 * 8); // -128..4095 (lazy above 255)
		for (i in 0...384) {
			Mem.setPtr(smallIntStrs, i * 8, Heap.internHx(Std.string(i - 128)));
		}

		// Prototypes
		objProto       = Val.ofObj(Heap.newObj(Val.NULL()));
		Heap.markProto(objProto, true); // Object.prototype uses rootShape (id=1)!
		arrProto       = Val.ofObj(Heap.newObj(objProto));
		fnProto    = Val.ofObj(Heap.newObj(objProto));
		strProto   = Val.ofObj(Heap.newObj(objProto));
		numProto   = Val.ofObj(Heap.newObj(objProto));
		errProto       = Val.ofObj(Heap.newObj(objProto));
		typeErrProto   = Val.ofObj(Heap.newObj(errProto));
		rangeErrProto  = Val.ofObj(Heap.newObj(errProto));
		refErrProto    = Val.ofObj(Heap.newObj(errProto));
		syntaxErrProto = Val.ofObj(Heap.newObj(errProto));
		evalErrProto   = Val.ofObj(Heap.newObj(errProto));
		uriErrProto    = Val.ofObj(Heap.newObj(errProto));
		aggErrProto    = Val.ofObj(Heap.newObj(errProto));
		typedProto     = Val.ofObj(Heap.newObj(objProto));
		mapProto   = Val.ofObj(Heap.newObj(objProto));
		setProto   = Val.ofObj(Heap.newObj(objProto));
		dateProto  = Val.ofObj(Heap.newObj(objProto));
		symProto   = Val.ofObj(Heap.newObj(objProto));
		iterProto  = Val.ofObj(Heap.newObj(objProto));
		abProto    = Val.ofObj(Heap.newObj(objProto));
		dvProto    = Val.ofObj(Heap.newObj(objProto));
		// Prototypes from the start, so that writes to them (Array.prototype.pop = f) bump the prototype epoch
		// that inline caches and compiled code check (no instance is made with newObj from most of them)
		for (pv in [arrProto, fnProto, strProto, numProto, errProto, typeErrProto, rangeErrProto, refErrProto, syntaxErrProto, evalErrProto, uriErrProto, aggErrProto,
			typedProto, mapProto, setProto, dateProto]) Heap.markProto(pv);
		symReg     = new Map();
		dateSlots  = [];
		dateFree   = [];
		dateOverflow = new Map();

		inline function defM(proto:I64, name:String, bid:Int, arity:Int) {
			var ks = Heap.internHx(name);
			objSetOwn(Val.asPtr(proto), ks, nativeFn(name, bid, arity));
			markNonEnum(proto, ks);
		}

		// Object.prototype
		defM(objProto, "hasOwnProperty", B_OBJ_HASOWNP, 1);
		defM(objProto, "propertyIsEnumerable", B_OBJ_PROP_ENUM, 1);
		defM(objProto, "isPrototypeOf", B_OBJ_IS_PROTO_OF, 1);
		defM(objProto, "toString", B_OBJ_TOSTRING, 0);
		defM(objProto, "valueOf", B_OBJ_VALUEOF, 0);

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
		defM(arrProto, "reduceRight", B_ARR_REDUCER, 1);
		defM(arrProto, "forEach", B_ARR_FOREACH, 1);
		defM(arrProto, "some", B_ARR_SOME, 1);
		defM(arrProto, "every", B_ARR_EVERY, 1);
		defM(arrProto, "find", B_ARR_FIND, 1);
		defM(arrProto, "findIndex", B_ARR_FINDIDX, 1);
		defM(arrProto, "findLast", B_ARR_FINDLAST, 1);
		defM(arrProto, "findLastIndex", B_ARR_FINDLASTIDX, 1);
		defM(arrProto, "sort", B_ARR_SORT, 1);
		defM(arrProto, "flat", B_ARR_FLAT, 1);
		defM(arrProto, "flatMap", B_ARR_FLATMAP, 1);
		defM(arrProto, "at", B_ARR_AT, 1);
		defM(arrProto, "toString", B_ARR_JOIN, 0);

		// String.prototype
		defM(strProto, "charCodeAt", B_STR_CHARCODEAT, 1);
		defM(strProto, "charAt", B_STR_CHARAT, 1);
		defM(strProto, "at", B_STR_AT, 1);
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
		defM(strProto, "trimStart", B_STR_TRIMSTART, 0);
		defM(strProto, "trimEnd", B_STR_TRIMEND, 0);
		defM(strProto, "concat", B_STR_CONCAT, 1);
		defM(strProto, "toLowerCase", B_STR_TOLOWER, 0);
		defM(strProto, "toUpperCase", B_STR_TOUPPER, 0);
		defM(strProto, "replace", B_STR_REPLACE, 2);
		defM(strProto, "replaceAll", B_STR_REPLACEALL, 2);
		defM(strProto, "match", B_STR_MATCH, 1);
		defM(strProto, "search", B_STR_SEARCH, 1);
		defM(strProto, "repeat", B_STR_REPEAT, 1);
		defM(strProto, "padStart", B_STR_PADSTART, 2);
		defM(strProto, "padEnd", B_STR_PADEND, 2);
		defM(strProto, "toString", B_OBJ_TOSTRING, 0);

		// Number.prototype
		defM(numProto, "toFixed", B_NUM_TOFIXED, 1);
		defM(numProto, "toExponential", B_NUM_TOEXP, 1);
		defM(numProto, "toPrecision", B_NUM_TOPREC, 1);
		defM(numProto, "toString", B_NUM_TOSTRING, 1);

		// Function.prototype
		defM(fnProto, "call", B_FN_CALL, 1);
		defM(fnProto, "apply", B_FN_APPLY, 2);
		defM(fnProto, "bind", B_FN_BIND, 1);
		defM(fnProto, "toString", B_FN_TOSTR, 0);

		// TypedArray.prototype
		defM(typedProto, "fill", B_TA_FILL, 1);
		defM(typedProto, "subarray", B_TA_SUBARRAY, 2);
		defM(typedProto, "set", B_TA_SET, 2);
		defM(typedProto, "slice", B_TA_SLICE, 2);
		defM(typedProto, "indexOf", B_TA_IT_INDEXOF, 1);
		defM(typedProto, "lastIndexOf", B_TA_IT_LASTIDX, 1);
		defM(typedProto, "includes", B_TA_IT_INCLUDES, 1);
		defM(typedProto, "join", B_ARR_JOIN, 1);
		defM(typedProto, "reverse", B_ARR_REVERSE, 0);
		defM(typedProto, "forEach", B_TA_IT_FOREACH, 1);
		defM(typedProto, "map", B_TA_IT_MAP, 1);
		defM(typedProto, "filter", B_TA_IT_FILTER, 1);
		defM(typedProto, "reduce", B_TA_IT_REDUCE, 1);
		defM(typedProto, "reduceRight", B_TA_IT_REDUCER, 1);
		defM(typedProto, "some", B_TA_IT_SOME, 1);
		defM(typedProto, "every", B_TA_IT_EVERY, 1);
		defM(typedProto, "find", B_TA_IT_FIND, 1);
		defM(typedProto, "findIndex", B_TA_IT_FINDIDX, 1);
		defM(typedProto, "findLast", B_TA_IT_FINDLAST, 1);
		defM(typedProto, "findLastIndex", B_TA_IT_FINDLASTIDX, 1);
		defM(typedProto, "at", B_TA_IT_AT, 1);

		// ArrayBuffer.prototype & DataView.prototype
		defM(abProto, "slice", B_AB_SLICE, 2);
		defM(dvProto, "getInt8", B_DV_GET_I8, 1);
		defM(dvProto, "getUint8", B_DV_GET_U8, 1);
		defM(dvProto, "getInt16", B_DV_GET_I16, 1);
		defM(dvProto, "getUint16", B_DV_GET_U16, 1);
		defM(dvProto, "getInt32", B_DV_GET_I32, 1);
		defM(dvProto, "getUint32", B_DV_GET_U32, 1);
		defM(dvProto, "getFloat32", B_DV_GET_F32, 1);
		defM(dvProto, "getFloat64", B_DV_GET_F64, 1);
		defM(dvProto, "setInt8", B_DV_SET_I8, 2);
		defM(dvProto, "setUint8", B_DV_SET_U8, 2);
		defM(dvProto, "setInt16", B_DV_SET_I16, 2);
		defM(dvProto, "setUint16", B_DV_SET_U16, 2);
		defM(dvProto, "setInt32", B_DV_SET_I32, 2);
		defM(dvProto, "setUint32", B_DV_SET_U32, 2);
		defM(dvProto, "setFloat32", B_DV_SET_F32, 2);
		defM(dvProto, "setFloat64", B_DV_SET_F64, 2);
		defM(dvProto, "getBigInt64", B_DV_GET_BI64, 1);
		defM(dvProto, "getBigUint64", B_DV_GET_BU64, 1);
		defM(dvProto, "setBigInt64", B_DV_SET_BI64, 2);
		defM(dvProto, "setBigUint64", B_DV_SET_BU64, 2);

		// Map / Set prototypes
		defM(mapProto, "get", B_MAP_GET, 1);
		defM(mapProto, "set", B_MAP_SET, 2);
		defM(mapProto, "has", B_MAP_HAS, 1);
		defM(mapProto, "delete", B_MAP_DEL, 1);
		defM(mapProto, "clear", B_MAP_CLEAR, 0);
		defM(mapProto, "forEach", B_MAP_FOREACH, 1);
		defM(mapProto, "entries", B_MAP_ENTRIES, 0);
		defM(mapProto, "keys", B_MAP_KEYS, 0);
		defM(mapProto, "values", B_MAP_VALUES, 0);
		defM(setProto, "add", B_SET_ADD, 1);
		defM(setProto, "has", B_SET_HAS, 1);
		defM(setProto, "delete", B_SET_DEL, 1);
		defM(setProto, "clear", B_SET_CLEAR, 0);
		defM(setProto, "forEach", B_SET_FOREACH, 1);
		defM(setProto, "values", B_SET_VALUES, 0);
		defM(setProto, "keys", B_SET_VALUES, 0);
		defM(setProto, "entries", B_SET_ENTRIES, 0);

		// Array.prototype iterator helpers
		defM(arrProto, "values", B_ARR_VALUES, 0);
		defM(arrProto, "keys", B_ARR_KEYS, 0);
		defM(arrProto, "entries", B_ARR_ENTRIES, 0);
		defM(typedProto, "values", B_ARR_VALUES, 0);
		defM(typedProto, "keys", B_ARR_KEYS, 0);
		defM(typedProto, "entries", B_ARR_ENTRIES, 0);

		// Global console
		var cons = Heap.newObj(objProto);
		objSetOwn(cons, Heap.internHx("log"), nativeFn("log", B_CONSOLE_LOG, 1));
		objSetOwn(cons, Heap.internHx("error"), nativeFn("error", B_CONSOLE_ERR, 1));
		Ir.setGlobal("console", Val.ofObj(cons));

		// Global Math
		var math = Heap.newObj(objProto);
		defBuiltin(Val.ofObj(math), Heap.internHx("abs"), nativeFn("abs", B_MATH_ABS, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("floor"), nativeFn("floor", B_MATH_FLOOR, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("ceil"), nativeFn("ceil", B_MATH_CEIL, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("round"), nativeFn("round", B_MATH_ROUND, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("trunc"), nativeFn("trunc", B_MATH_TRUNC, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("sqrt"), nativeFn("sqrt", B_MATH_SQRT, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("sin"), nativeFn("sin", B_MATH_SIN, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("cos"), nativeFn("cos", B_MATH_COS, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("tan"), nativeFn("tan", B_MATH_TAN, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("atan2"), nativeFn("atan2", B_MATH_ATAN2, 2));
		defBuiltin(Val.ofObj(math), Heap.internHx("log1p"), nativeFn("log1p", B_MATH_LOG1P, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("expm1"), nativeFn("expm1", B_MATH_EXPM1, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("cbrt"), nativeFn("cbrt", B_MATH_CBRT, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("hypot"), nativeFn("hypot", B_MATH_HYPOT, 2));
		var mUnaries = ["asin", "acos", "atan", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh", "log2", "log10"];
		for (mi in 0...mUnaries.length) {
			var mf = makeBoundNative(B_MATH_UNARY, 1, Val.ofInt(mi));
			setNativeName(mf, mUnaries[mi]);
			defBuiltin(Val.ofObj(math), Heap.internHx(mUnaries[mi]), mf);
		}
		defBuiltin(Val.ofObj(math), Heap.internHx("exp"), nativeFn("exp", B_MATH_EXP, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("log"), nativeFn("log", B_MATH_LOG, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("pow"), nativeFn("pow", B_MATH_POW, 2));
		defBuiltin(Val.ofObj(math), Heap.internHx("min"), nativeFn("min", B_MATH_MIN, 2));
		defBuiltin(Val.ofObj(math), Heap.internHx("max"), nativeFn("max", B_MATH_MAX, 2));
		defBuiltin(Val.ofObj(math), Heap.internHx("imul"), nativeFn("imul", B_MATH_IMUL, 2));
		defBuiltin(Val.ofObj(math), Heap.internHx("clz32"), nativeFn("clz32", B_MATH_CLZ32, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("fround"), nativeFn("fround", B_MATH_FROUND, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("sign"), nativeFn("sign", B_MATH_SIGN, 1));
		defBuiltin(Val.ofObj(math), Heap.internHx("random"), nativeFn("random", B_MATH_RANDOM, 0));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("PI"), Val.ofDbl(Math.PI));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("E"), Val.ofDbl(2.718281828459045));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("LN2"), Val.ofDbl(0.6931471805599453));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("LN10"), Val.ofDbl(2.302585092994046));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("SQRT2"), Val.ofDbl(1.4142135623730951));
		defBuiltinConst(Val.ofObj(math), Heap.internHx("SQRT1_2"), Val.ofDbl(0.7071067811865476));
		Ir.setGlobal("Math", Val.ofObj(math));

		// Global Object
		var objCtor = makeNativeFn(B_OBJ_CTOR, 1);
		defineCtorProto(objCtor, objProto);
		defBuiltin(objCtor, Heap.internHx("keys"), nativeFn("keys", B_OBJ_KEYS, 1));
		defBuiltin(objCtor, Heap.internHx("values"), nativeFn("values", B_OBJ_VALUES, 1));
		defBuiltin(objCtor, Heap.internHx("entries"), nativeFn("entries", B_OBJ_ENTRIES, 1));
		defBuiltin(objCtor, Heap.internHx("assign"), nativeFn("assign", B_OBJ_ASSIGN, 2));
		defBuiltin(objCtor, Heap.internHx("create"), nativeFn("create", B_OBJ_CREATE, 1));
		defBuiltin(objCtor, Heap.internHx("hasOwn"), nativeFn("hasOwn", B_OBJ_HASOWN, 2));
		defBuiltin(objCtor, Heap.internHx("is"), nativeFn("is", B_OBJ_IS, 2));
		defBuiltin(objCtor, Heap.internHx("fromEntries"), nativeFn("fromEntries", B_OBJ_FROMENTRIES, 1));
		defBuiltin(objCtor, Heap.internHx("getPrototypeOf"), nativeFn("getPrototypeOf", B_OBJ_GETPROTO, 1));
		defBuiltin(objCtor, Heap.internHx("setPrototypeOf"), nativeFn("setPrototypeOf", B_OBJ_SETPROTO, 2));
		defBuiltin(objCtor, Heap.internHx("defineProperty"), nativeFn("defineProperty", B_OBJ_DEFPROP, 3));
		defBuiltin(objCtor, Heap.internHx("defineProperties"), nativeFn("defineProperties", B_OBJ_DEFPROPS, 2));
		defBuiltin(objCtor, Heap.internHx("getOwnPropertyDescriptor"), nativeFn("getOwnPropertyDescriptor", B_OBJ_GETDESC, 2));
		defBuiltin(objCtor, Heap.internHx("getOwnPropertyDescriptors"), nativeFn("getOwnPropertyDescriptors", B_OBJ_GETDESCS, 1));
		defBuiltin(objCtor, Heap.internHx("getOwnPropertyNames"), nativeFn("getOwnPropertyNames", B_OBJ_GETNAMES, 1));
		defBuiltin(objCtor, Heap.internHx("freeze"), nativeFn("freeze", B_OBJ_FREEZE, 1));
		defBuiltin(objCtor, Heap.internHx("seal"), nativeFn("seal", B_OBJ_SEAL, 1));
		defBuiltin(objCtor, Heap.internHx("preventExtensions"), nativeFn("preventExtensions", B_OBJ_PREVENTEXT, 1));
		defBuiltin(objCtor, Heap.internHx("isFrozen"), nativeFn("isFrozen", B_OBJ_ISFROZEN, 1));
		defBuiltin(objCtor, Heap.internHx("isSealed"), nativeFn("isSealed", B_OBJ_ISSEALED, 1));
		defBuiltin(objCtor, Heap.internHx("isExtensible"), nativeFn("isExtensible", B_OBJ_ISEXT, 1));
		defBuiltin(objCtor, Heap.internHx("getOwnPropertySymbols"), nativeFn("getOwnPropertySymbols", B_OBJ_GETOWNSYMS, 1));
		Ir.setGlobal("Object", objCtor);

		// Global Function
		var fnCtor = makeNativeFn(B_FN_CTOR, 1);
		defineCtorProto(fnCtor, fnProto);
		objSetOwn(Val.asPtr(fnProto), sConstructor, fnCtor);
		markNonEnum(fnProto, sConstructor);
		Ir.setGlobal("Function", fnCtor);

		// Global Symbol & well-known symbols
		defM(symProto, "toString", B_SYM_TOSTRING, 0);
		defM(symProto, "valueOf", B_SYM_VALUEOF, 0);
		Heap.markProto(symProto);
		symIterator           = Heap.newSym(Heap.internHx("Symbol.iterator"), Ptr.nil());
		symAsyncIterator      = Heap.newSym(Heap.internHx("Symbol.asyncIterator"), Ptr.nil());
		symToStringTag        = Heap.newSym(Heap.internHx("Symbol.toStringTag"), Ptr.nil());
		symToPrimitive        = Heap.newSym(Heap.internHx("Symbol.toPrimitive"), Ptr.nil());
		symHasInstance        = Heap.newSym(Heap.internHx("Symbol.hasInstance"), Ptr.nil());
		Heap.hasInstanceKey = symHasInstance;
		symSpecies            = Heap.newSym(Heap.internHx("Symbol.species"), Ptr.nil());
		symIsConcatSpreadable = Heap.newSym(Heap.internHx("Symbol.isConcatSpreadable"), Ptr.nil());
		symMatch              = Heap.newSym(Heap.internHx("Symbol.match"), Ptr.nil());
		symReplace            = Heap.newSym(Heap.internHx("Symbol.replace"), Ptr.nil());
		symSearch             = Heap.newSym(Heap.internHx("Symbol.search"), Ptr.nil());
		symSplit              = Heap.newSym(Heap.internHx("Symbol.split"), Ptr.nil());
		symUnscopables        = Heap.newSym(Heap.internHx("Symbol.unscopables"), Ptr.nil());
		symIterState          = Heap.newSym(Heap.internHx("#iter"), Ptr.nil());
		symBrand              = Heap.newSym(Heap.internHx("#brand"), Ptr.nil(), true);
		objSetOwn(Val.asPtr(symProto), symToStringTag, Val.ofStr(Heap.internHx("Symbol")));
		// Wire [Symbol.iterator] on built-in prototypes & shared IteratorPrototype
		defM(iterProto, "next", B_ITER_NEXT, 0);
		objSetOwn(Val.asPtr(iterProto), symIterator, makeNativeFn(B_ITER_SELF, 0));
		Heap.markProto(iterProto);
		var arrIterFn = makeNativeFn(B_ARR_VALUES, 0);
		objSetOwn(Val.asPtr(arrProto), symIterator, arrIterFn);
		objSetOwn(Val.asPtr(typedProto), symIterator, arrIterFn);
		objSetOwn(Val.asPtr(strProto), symIterator, makeNativeFn(B_STR_ITER, 0));
		objSetOwn(Val.asPtr(mapProto), symIterator, makeNativeFn(B_MAP_ENTRIES, 0));
		objSetOwn(Val.asPtr(setProto), symIterator, makeNativeFn(B_SET_VALUES, 0));
		objSetOwn(Val.asPtr(mapProto), symToStringTag, Val.ofStr(Heap.internHx("Map")));
		objSetOwn(Val.asPtr(setProto), symToStringTag, Val.ofStr(Heap.internHx("Set")));
		var symCtor = makeNativeFn(B_SYM_CTOR, 0);
		defineCtorProto(symCtor, symProto);
		defBuiltin(symCtor, Heap.internHx("for"), nativeFn("for", B_SYM_FOR, 1));
		defBuiltin(symCtor, Heap.internHx("keyFor"), nativeFn("keyFor", B_SYM_KEYFOR, 1));
		defBuiltinConst(symCtor, Heap.internHx("iterator"), Val.ofSym(symIterator));
		defBuiltinConst(symCtor, Heap.internHx("asyncIterator"), Val.ofSym(symAsyncIterator));
		defBuiltinConst(symCtor, Heap.internHx("toStringTag"), Val.ofSym(symToStringTag));
		defBuiltinConst(symCtor, Heap.internHx("toPrimitive"), Val.ofSym(symToPrimitive));
		defBuiltinConst(symCtor, Heap.internHx("hasInstance"), Val.ofSym(symHasInstance));
		defBuiltinConst(symCtor, Heap.internHx("species"), Val.ofSym(symSpecies));
		defBuiltinConst(symCtor, Heap.internHx("isConcatSpreadable"), Val.ofSym(symIsConcatSpreadable));
		defBuiltinConst(symCtor, Heap.internHx("match"), Val.ofSym(symMatch));
		defBuiltinConst(symCtor, Heap.internHx("replace"), Val.ofSym(symReplace));
		defBuiltinConst(symCtor, Heap.internHx("search"), Val.ofSym(symSearch));
		defBuiltinConst(symCtor, Heap.internHx("split"), Val.ofSym(symSplit));
		defBuiltinConst(symCtor, Heap.internHx("unscopables"), Val.ofSym(symUnscopables));
		Ir.setGlobal("Symbol", symCtor);

		// Global Array
		var arrCtor = makeNativeFn(B_ARR_CTOR, 1);
		arrCtorVal = arrCtor;
		defineCtorProto(arrCtor, arrProto);
		arrSpeciesPair = defineSpecies(arrCtor);
		defBuiltin(arrCtor, Heap.internHx("isArray"), nativeFn("isArray", B_ARR_ISARRAY, 1));
		defBuiltin(arrCtor, Heap.internHx("from"), nativeFn("from", B_ARR_FROM, 1));
		Ir.setGlobal("Array", arrCtor);

		// Global String
		var strCtor = makeNativeFn(B_STR_CTOR, 1);
		defineCtorProto(strCtor, strProto);
		defBuiltin(strCtor, Heap.internHx("fromCharCode"), nativeFn("fromCharCode", B_STR_FROMCC, 1));
		Ir.setGlobal("String", strCtor);

		// Global Number
		var numCtor = makeNativeFn(B_NUM_CTOR, 1);
		defineCtorProto(numCtor, numProto);
		defBuiltin(numCtor, Heap.internHx("isNaN"), nativeFn("isNaN", B_NUM_ISNAN, 1));
		defBuiltin(numCtor, Heap.internHx("isFinite"), nativeFn("isFinite", B_NUM_ISFINITE, 1));
		defBuiltin(numCtor, Heap.internHx("isInteger"), nativeFn("isInteger", B_NUM_ISINT, 1));
		defBuiltin(numCtor, Heap.internHx("parseInt"), nativeFn("parseInt", B_PARSE_INT, 2));
		defBuiltin(numCtor, Heap.internHx("parseFloat"), nativeFn("parseFloat", B_PARSE_FLOAT, 1));
		defBuiltinConst(numCtor, Heap.internHx("MAX_SAFE_INTEGER"), Val.ofDbl(9007199254740991.0));
		defBuiltinConst(numCtor, Heap.internHx("MIN_SAFE_INTEGER"), Val.ofDbl(-9007199254740991.0));
		defBuiltinConst(numCtor, Heap.internHx("EPSILON"), Val.ofDbl(2.220446049250313e-16));
		defBuiltinConst(numCtor, Heap.internHx("POSITIVE_INFINITY"), Val.ofDbl(Math.POSITIVE_INFINITY));
		defBuiltinConst(numCtor, Heap.internHx("NEGATIVE_INFINITY"), Val.ofDbl(Math.NEGATIVE_INFINITY));
		defBuiltinConst(numCtor, Heap.internHx("NaN"), Val.CANON_NAN());
		Ir.setGlobal("Number", numCtor);

		// Boolean, and Boolean.prototype (a Boolean object whose value is false: wrapper objects are to come, so
		// for now an object that thisBooleanValue knows)
		var boolCtor = nativeFn("Boolean", B_BOOL_CTOR, 1);
		boolProto = Val.ofObj(Heap.newObj(objProto));
		defineCtorProto(boolCtor, boolProto);
		objSetOwn(Val.asPtr(boolProto), sConstructor, boolCtor);
		markNonEnum(boolProto, sConstructor);
		defM(boolProto, "toString", B_BOOL_TOSTR, 0);
		defM(boolProto, "valueOf", B_BOOL_VALUEOF, 0);
		Heap.markProto(boolProto);
		Ir.setGlobal("Boolean", boolCtor);
		Ir.setGlobal("parseInt", nativeFn("parseInt", B_PARSE_INT, 2));
		Ir.setGlobal("parseFloat", nativeFn("parseFloat", B_PARSE_FLOAT, 1));
		Ir.setGlobal("isNaN", nativeFn("isNaN", B_NUM_ISNAN, 1));
		Ir.setGlobal("isFinite", nativeFn("isFinite", B_NUM_ISFINITE, 1));
		Ir.setGlobal("Infinity", Val.ofDbl(Math.POSITIVE_INFINITY));
		Ir.setGlobal("NaN", Val.CANON_NAN());
		Ir.setGlobal("undefined", Val.UNDEF());

		// Global JSON
		var jsonObj = Heap.newObj(objProto);
		defBuiltin(Val.ofObj(jsonObj), Heap.internHx("stringify"), nativeFn("stringify", B_JSON_STRINGIFY, 3));
		defBuiltin(Val.ofObj(jsonObj), Heap.internHx("parse"), nativeFn("parse", B_JSON_PARSE, 1));
		defToStringTag(Val.ofObj(jsonObj), "JSON");
		defToStringTag(Val.ofObj(math), "Math"); // (made before the well-known symbols)
		Ir.setGlobal("JSON", Val.ofObj(jsonObj));

		// Errors (ECMA-262 20.5): Error and the native errors, each prototype with its name, an empty message and
		// its constructor; Error.prototype.toString; the native errors' constructors inherit Error
		var errCtor:I64 = (0 : I64);
		inline function regErr(name:String, bid:Int, arity:Int, proto:I64) {
			var c = makeNativeFn(bid, arity);
			defineCtorProto(c, proto);
			setNativeName(c, name);
			var pp = Val.asPtr(proto);
			defineOwnRaw(pp, sConstructor, c, Val.A_HIDDEN);
			defineOwnRaw(pp, sName, Val.ofStr(Heap.internHx(name)), Val.A_HIDDEN);
			defineOwnRaw(pp, sMessage, Val.ofStr(Heap.emptyStr), Val.A_HIDDEN);
			if (errCtor == (0 : I64)) errCtor = c else Mem.setI64(Val.asPtr(c), Val.FN_PROTO, errCtor);
			Ir.setGlobal(name, c);
		}
		regErr("Error", B_ERR_CTOR, 1, errProto);
		regErr("TypeError", B_TYPEERR_CTOR, 1, typeErrProto);
		regErr("RangeError", B_RANGEERR_CTOR, 1, rangeErrProto);
		regErr("ReferenceError", B_REFERR_CTOR, 1, refErrProto);
		regErr("SyntaxError", B_SYNERR_CTOR, 1, syntaxErrProto);
		regErr("EvalError", B_EVALERR_CTOR, 1, evalErrProto);
		regErr("URIError", B_URIERR_CTOR, 1, uriErrProto);
		regErr("AggregateError", B_AGGERR_CTOR, 2, aggErrProto);
		defM(errProto, "toString", B_ERR_TOSTR, 0);

		// TypedArrays
		// Global ArrayBuffer & DataView & TypedArrays
		objSetOwn(Val.asPtr(abProto), symToStringTag, Val.ofStr(Heap.internHx("ArrayBuffer")));
		objSetOwn(Val.asPtr(dvProto), symToStringTag, Val.ofStr(Heap.internHx("DataView")));
		Heap.markProto(abProto);
		Heap.markProto(dvProto);
		var abCtor = makeNativeFn(B_AB_CTOR, 1);
		defineCtorProto(abCtor, abProto);
		defineSpecies(abCtor);
		defBuiltin(abCtor, Heap.internHx("isView"), nativeFn("isView", B_AB_ISVIEW, 1));
		Ir.setGlobal("ArrayBuffer", abCtor);
		var dvCtor = makeNativeFn(B_DV_CTOR, 1);
		defineCtorProto(dvCtor, dvProto);
		Ir.setGlobal("DataView", dvCtor);

		// %TypedArray%: not constructible itself; its prototype has the kinds' shared methods and the accessors
		typedCtor = makeNativeFn(B_TA_ABSTRACT, 0);
		setNativeName(typedCtor, "TypedArray");
		defineCtorProto(typedCtor, typedProto);
		defineSpecies(typedCtor);
		objSetOwn(Val.asPtr(typedProto), sConstructor, typedCtor);
		markNonEnum(typedProto, sConstructor);
		inline function taGetter(name:String, bid:Int, key:Ptr) {
			var g = makeNativeFn(bid, 0);
			setNativeName(g, "get " + name);
			defineAccessorFast(typedProto, key, g, Val.UNDEF(), false, true);
		}
		taGetter("buffer", B_TA_GET_BUFFER, sBuffer);
		taGetter("byteLength", B_TA_GET_BYTELEN, sByteLength);
		taGetter("byteOffset", B_TA_GET_BYTEOFF, sByteOffset);
		taGetter("length", B_TA_GET_LENGTH, sLength);
		taGetter("[Symbol.toStringTag]", B_TA_GET_TAG, symToStringTag);
		typedKindProtos = [for (_ in 0...Val.ELEM_U64 + 1) typedProto];
		typedKindCtors = [for (_ in 0...Val.ELEM_U64 + 1) typedCtor];
		// each kind: its constructor (whose [[Prototype]] is %TypedArray%) and its prototype (whose is
		// %TypedArray%.prototype), BYTES_PER_ELEMENT on both
		inline function regTa(name:String, bid:Int, bpe:Int, kind:Int) {
			var c = makeNativeFn(bid, 3);
			var pr = Heap.newObj(typedProto);
			var prv = Val.ofObj(pr);
			objSetOwn(pr, sConstructor, c);
			markNonEnum(prv, sConstructor);
			defineOwnRaw(pr, sBpe, Val.ofInt(bpe), Val.A_HIDDEN | Val.A_PERMANENT | Val.A_READONLY);
			Heap.markProto(prv);
			defineCtorProto(c, prv);
			setNativeName(c, name);
			defineOwnRaw(fnEnsureProps(Val.asPtr(c)), sBpe, Val.ofInt(bpe), Val.A_HIDDEN | Val.A_PERMANENT | Val.A_READONLY);
			Mem.setI64(Val.asPtr(c), Val.FN_PROTO, typedCtor);
			typedKindProtos[kind] = prv;
			typedKindCtors[kind] = c;
			Ir.setGlobal(name, c);
		}
		regTa("Int32Array", B_TA_I32, 4, Val.ELEM_I32);
		regTa("Float64Array", B_TA_F64, 8, Val.ELEM_F64);
		regTa("Uint8Array", B_TA_U8, 1, Val.ELEM_U8);
		regTa("Uint8ClampedArray", B_TA_U8C, 1, Val.ELEM_U8C);
		regTa("Uint32Array", B_TA_U32, 4, Val.ELEM_U32);
		regTa("Int8Array", B_TA_I8, 1, Val.ELEM_I8);
		regTa("Int16Array", B_TA_I16, 2, Val.ELEM_I16);
		regTa("Uint16Array", B_TA_U16, 2, Val.ELEM_U16);
		regTa("Float32Array", B_TA_F32, 4, Val.ELEM_F32);
		regTa("BigInt64Array", B_TA_I64, 8, Val.ELEM_I64);
		regTa("BigUint64Array", B_TA_U64, 8, Val.ELEM_U64);

		// Map / Set / Date / performance
		var mapCtor = makeNativeFn(B_MAP_CTOR, 0);
		defineCtorProto(mapCtor, mapProto);
		defineSpecies(mapCtor);
		Ir.setGlobal("Map", mapCtor);
		var setCtor = makeNativeFn(B_SET_CTOR, 0);
		defineCtorProto(setCtor, setProto);
		defineSpecies(setCtor);
		Ir.setGlobal("Set", setCtor);

		// Date constructor & Date.prototype
		defM(dateProto, "getTime", B_DATE_GETTIME, 0);
		defM(dateProto, "valueOf", B_DATE_GETTIME, 0);
		defM(dateProto, "toString", B_DATE_TOSTRING, 0);
		defM(dateProto, "toISOString", B_DATE_ISO, 0);
		defM(dateProto, "toJSON", B_DATE_ISO, 0);
		var dParts = ["getFullYear", "getMonth", "getDate", "getDay", "getHours", "getMinutes", "getSeconds", "getMilliseconds",
			"getUTCFullYear", "getUTCMonth", "getUTCDate", "getUTCDay", "getUTCHours", "getUTCMinutes", "getUTCSeconds", "getUTCMilliseconds", "getTimezoneOffset"];
		for (di in 0...dParts.length) {
			var dk = Heap.internHx(dParts[di]);
			objSetOwn(Val.asPtr(dateProto), dk, makeBoundNative(B_DATE_PART, 0, Val.ofInt(di)));
			markNonEnum(dateProto, dk);
		}
		var dSets = ["setTime", "setMilliseconds", "setUTCMilliseconds", "setSeconds", "setUTCSeconds",
			"setMinutes", "setUTCMinutes", "setHours", "setUTCHours", "setDate", "setUTCDate",
			"setMonth", "setUTCMonth", "setFullYear", "setUTCFullYear"];
		for (di in 0...dSets.length) {
			var dk = Heap.internHx(dSets[di]);
			objSetOwn(Val.asPtr(dateProto), dk, makeBoundNative(B_DATE_SET, 1, Val.ofInt(di)));
			markNonEnum(dateProto, dk);
		}
		var dateCtor = makeNativeFn(B_DATE_CTOR, 7);
		defineCtorProto(dateCtor, dateProto);
		defBuiltin(dateCtor, Heap.internHx("now"), nativeFn("now", B_DATE_NOW, 0));
		defBuiltin(dateCtor, Heap.internHx("parse"), nativeFn("parse", B_DATE_PARSE, 1));
		defBuiltin(dateCtor, Heap.internHx("UTC"), nativeFn("UTC", B_DATE_UTC, 7));
		objSetOwn(Val.asPtr(dateProto), sConstructor, dateCtor);
		markNonEnum(dateProto, sConstructor);
		Ir.setGlobal("Date", dateCtor);

		var perfObj = Heap.newObj(objProto);
		objSetOwn(perfObj, Heap.internHx("now"), nativeFn("now", B_PERF_NOW, 0));
		Ir.setGlobal("performance", Val.ofObj(perfObj));

		RegExpRt.init();
		PromiseRt.init();
		ProxyRt.init();
		BigIntRt.init();
		evalFnVal = makeNativeFn(B_EVAL, 1);
		Ir.setGlobal("eval", evalFnVal);
		initGlobalObject();
		nameGlobalNatives();
	}

	// ---- The global object ----

	// The global object (ECMA-262 9.1.1.4, the object record of the global environment). Its own string-keyed
	// properties are Ir.globals' slots, the cells the interpreter and the JIT read a global binding from: one
	// store, no copies. Only a name a global lexical declaration holds (let, const, class: not a property)
	// keeps its property, if any, in the object's own dictionary. The object is in dictionary mode and flagged
	// in its header (bit 0), so inline caches and the JIT's fast paths leave it to these slow paths.
	// Attributes are every object's (side tables); Ir.globalSpecial mirrors what a binding's read or write needs.
	public static var globalObj:I64 = (0 : I64);
	public static var globalPtr:Ptr = Ptr.nil();
	// `this` at the top of a script and of indirect eval, and in a sloppy function called without one: the
	// global object, or the host's window proxy (Bridge sets it)
	public static var globalThisVal:I64 = (0 : I64);

	// the slot a key's property is in, -1 where it has none (a symbol, a name no code or property made, a
	// global lexical declaration's)
	public static inline function globalSlotOf(key:Ptr):Int {
		if (Heap.isSymPtr(key)) return -1;
		var g = Mem.getI32(key, Val.STR_GLOBAL) - 1;
		if (g < 0 && (Mem.getI32(key, Val.STR_FLAGS) & Val.STR_FLAG_INTERN) == 0) g = Mem.getI32(Heap.internStr(key), Val.STR_GLOBAL) - 1;
		if (g < 0) return -1;
		var k = Ir.globalDeclared[g];
		return k == 2 || k == 3 ? -1 : g;
	}

	// the same, a slot made for a name that has none
	static function globalSlotFor(key:Ptr):Int {
		var g = globalSlotOf(key);
		if (g >= 0 || Heap.isSymPtr(key)) return g;
		var name = Heap.toHx(key);
		var known = Ir.globalNameMap.get(name);
		if (known != null) return -1;
		return Ir.internGlobal(name);
	}

	static function initGlobalObject() {
		var o = Heap.newObj(objProto);
		Heap.objToDict(o);
		Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
		Heap.markSlabHasExt(o);
		globalPtr = o;
		globalObj = Val.ofObj(o);
		globalThisVal = globalObj;
		Ir.setGlobal("globalThis", globalObj);
		// (the built-ins: writable, configurable, not enumerable; undefined, NaN and Infinity none of these)
		for (g in 0...Ir.globalNames.length) {
			if (Mem.getI64(Ir.globals, g * 8) != Val.HOLE()) markNonEnum(globalObj, Ir.globalStrs[g]);
		}
		for (name in ["undefined", "NaN", "Infinity"]) {
			setPropDesc(globalPtr, Heap.internHx(name), new PropDesc(false, Val.UNDEF(), Val.UNDEF(), false, false, false));
		}
	}

	// a global slot's property gone (deleted, or a host's new document): its value and its attributes
	public static function clearGlobalProperty(g:Int) {
		Ir.setGlobalSlot(g, Val.HOLE());
		Ir.globalSpecial[g] = 0;
		var key = Ir.globalStrs[g];
		Heap.dictDel(Mem.getPtr(globalPtr, Val.OBJ_SHAPE), key);
	}

	// GlobalDeclarationInstantiation (ECMA-262 16.1.7) steps 3-8, before any binding is made: a lexical name
	// a var, a function or a non-configurable global property has (SyntaxError); a function the global
	// object cannot define (CanDeclareGlobalFunction: TypeError). Null where the script may run.
	public static function checkGlobalDecls(slots:Array<Int>, kinds:Array<Int>, isEval:Bool):Null<I64> {
		for (i in 0...slots.length) {
			var g = slots[i], kind = kinds[i];
			var name = Ir.globalNames[g];
			var key = Ir.globalStrs[g];
			var exists = Mem.getI64(Ir.globals, g * 8) != Val.HOLE() || (Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0;
			var d = exists ? getPropDesc(globalPtr, key) : null;
			if (isEval && (kind == 0 || kind == 1) && (Ir.globalDeclared[g] == 2 || Ir.globalDeclared[g] == 3))
				return throwError("SyntaxError", "Identifier '" + name + "' has already been declared");
			if (kind == 2 || kind == 3) {
				var prev = Ir.globalDeclared[g];
				if (prev == 0 || prev == 1 || exists && d != null && !d.configurable && prev < 0)
					return throwError("SyntaxError", "Identifier '" + name + "' has already been declared");
			} else if (kind == 1 && exists && d != null && !d.configurable && (d.isAcc || !(d.writable && d.enumerable))) {
				return throwError("TypeError", "Cannot redefine property: " + name);
			}
		}
		return null;
	}

	// CreateDataPropertyOrThrow for a computed key of an object literal: a define, never a [[Set]] (no setter
	// or read-only property of a prototype involved, `__proto__` an own property)
	public static function defineElem(obj:I64, key:I64, val:I64):I64 {
		if (Val.isObj(obj) && !(ProxyRt.hasAnyProxy && ProxyRt.isProxy(obj))) {
			var k = toPropKey(key);
			if (hasExc) return Val.EXC();
			if (Heap.isSymPtr(k) || parseArrayIdx(k) < 0) {
				var o = Val.asPtr(obj);
				// (an object without attributes of its own: a plain own data property)
				if ((Mem.getU16(o, -2) & 1) == 0) {
					objSetOwn(o, k, val);
					return val;
				}
				var d = new FullDesc();
				d.hasV = true;
				d.v = val;
				d.hasW = d.w = d.hasE = d.e = d.hasC = d.c = true;
				return defineOwnPropDesc(obj, k, d) == Val.EXC() ? Val.EXC() : val;
			}
		}
		return setElemIC(obj, key, val, Ptr.nil());
	}

	// GlobalDeclarationInstantiation's CreateGlobalVarBinding / CreateGlobalFunctionBinding: a var keeps a
	// property's attributes where it has one; a function makes it writable, enumerable, not configurable
	public static function declareGlobalVar(g:Int, isFunction:Bool, configurable:Bool) {
		var key = Ir.globalStrs[g];
		var d = getPropDesc(globalPtr, key);
		var existed = Mem.getI64(Ir.globals, g * 8) != Val.HOLE() || (Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0;
		if (existed && !isFunction) return;
		if (existed && d != null && !d.configurable) return;
		setPropDesc(globalPtr, key, new PropDesc(false, Val.UNDEF(), Val.UNDEF(), true, true, configurable));
	}

	// a global binding's read where its slot is HOLE: the property's getter, else a ReferenceError (unless
	// `typeof`, which gives undefined)
	public static function globalGetSlow(g:Int, forTypeof:Bool):I64 {
		if ((Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0) {
			var d = getPropDesc(globalPtr, Ir.globalStrs[g]);
			return d != null && Val.isFn(d.get) ? callJsFn(d.get, globalThisVal, Ptr.nil(), 0) : Val.UNDEF();
		}
		return forTypeof ? Val.UNDEF() : throwError("ReferenceError", Ir.globalNames[g] + " is not defined");
	}

	// a global binding's write where the property is an accessor or read-only: the setter, else ignored (or a
	// TypeError in strict code)
	public static function globalSetSlow(g:Int, val:I64, strict:Bool):I64 {
		if ((Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0) {
			var d = getPropDesc(globalPtr, Ir.globalStrs[g]);
			if (d != null && Val.isFn(d.set)) {
				var buf = Mem.stack(8);
				Mem.setI64(buf, 0, val);
				var r = callJsFn(d.set, globalThisVal, buf, 1);
				return r == Val.EXC() ? r : Val.UNDEF();
			}
		}
		return strict ? throwError("TypeError", "Cannot assign to read only property '" + Ir.globalNames[g] + "' of object") : Val.UNDEF();
	}

	// ---- Property Operations & Polymorphic Inline Caches ----

	// an own property's value (undefined for an accessor; HOLE where the object does not have it)
	public static function objGetOwn(o:Ptr, key:Ptr):I64 {
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid == 0) {
			if (Heap.objHasElems(o)) {
				var idx = Heap.parseSmallIdx(key);
				if (idx >= 0) {
					var er = Heap.objGetElemFast(o, idx);
					if (er != Val.HOLE()) return er;
				}
			}
			var r = o == globalPtr ? objGetOwnRaw(o, key) : Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), key);
			return Val.isCell(r) ? Val.UNDEF() : r;
		}
		var slot = Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), key);
		return slot >= 0 ? Heap.objGetSlot(o, slot) : Val.HOLE();
	}

	// an own property's value as stored: an accessor's is its pair (a cell)
	public static function objGetOwnRaw(o:Ptr, key:Ptr):I64 {
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid == 0) {
			if (Heap.objHasElems(o)) {
				var idx = Heap.parseSmallIdx(key);
				if (idx >= 0) {
					var er = Heap.objGetElemFast(o, idx);
					if (er != Val.HOLE()) return er;
				}
			}
			if (o == globalPtr) {
				var g = globalSlotOf(key);
				if (g >= 0) {
					var v = Mem.getI64(Ir.globals, g * 8);
					// (an accessor's pair is the global object's dictionary entry; its slot HOLE)
					return v == Val.HOLE() && (Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0 ? Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), key) : v;
				}
			}
			return Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), key);
		}
		var slot = Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), key);
		if (slot < 0) return Val.HOLE();
		return Heap.objGetSlot(o, slot);
	}

	public static inline function objSetOwnRaw(o:Ptr, key:Ptr, val:I64):Int return objSetOwn(o, key, val);

	public static function objSetOwn(o:Ptr, key:Ptr, val:I64):Int {
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid == 0) {
			if (!Heap.isProtoObj(o) && (Mem.getI32(Mem.getPtr(o, Val.OBJ_SHAPE), Val.DICT_FLAGS) & Val.DF_KEYS_IN_DICT) == 0) {
				var idx = Heap.parseSmallIdx(key);
				if (idx >= 0) {
					Heap.objSetElemFast(o, idx, val);
					return -1;
				}
			}
			if (o == globalPtr) {
				var g = globalSlotFor(key);
				if (g >= 0) {
					// (an accessor's slot stays HOLE: reading the binding takes the slow path to its getter)
					var nv = (Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) != 0 ? Val.HOLE() : val;
					Ir.setGlobalSlot(g, nv);
					return -1;
				}
			}
			Heap.dictSet(Mem.getPtr(o, Val.OBJ_SHAPE), key, val);
			if (Heap.isProtoObj(o)) {
				if (!Val.isFn(val)) {
					var rsh = Mem.getPtr(o, Val.OBJ_OVERFLOW);
					if (!rsh.isNull() && rsh != Heap.rootShape && Mem.getU8(rsh, Val.SH_INLINE_N) < 4 && Mem.getPtr(rsh, Val.SH_TKEY).isNull()) {
						Mem.setPtr(o, Val.OBJ_OVERFLOW, Heap.newRootShape(4));
					}
				}
				Heap.bumpEpoch();
			}
			return -1;
		}
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		var slot = Heap.shapeFind(sh, key);
		if (slot >= 0) {
			var owner = Heap.fieldOwner(sh, slot);
			val = Heap.fieldValue(owner, val);
			Heap.objSetSlot(o, slot, val);
			Heap.fieldStore(owner, val);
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
		var eslot = Val.encodeSlot(cnt, Mem.getU8(nsh, Val.SH_INLINE_N));
		val = Heap.fieldValue(Mem.getI32(nsh, Val.SH_ID), val);
		Heap.objSetSlot(o, eslot, val);
		Heap.fieldStore(Mem.getI32(nsh, Val.SH_ID), val); // nsh adds the field
		return eslot;
	}

	public static function fnEnsureProps(f:Ptr):Ptr {
		var props = Mem.getPtr(f, Val.FN_PROPS);
		if (props.isNull()) {
			props = Heap.newObj(fnProto);
			Mem.setPtr(f, Val.FN_PROPS, props);
			Heap.writeBarrier(f);
		}
		return props;
	}

	// a function's prototype property's value, made if it is not yet (undefined where it has none: fnHasProtoProp)
	public static function fnGetCtorProto(f:Ptr):I64 {
		var cp = Mem.getI64(f, Val.FN_CTOR_PROTO);
		if (cp != Val.NULL() && cp != (0 : I64) || (Mem.getU16(f, -2) & FN_PROTO_MADE) != 0) return cp;
		var pid = Mem.getI32(f, Val.FN_PROTO_ID);
		var kind = pid >= 0 && pid < Ir.protos.length ? Ir.protos[pid].protoKind : Ir.PROTO_NONE;
		if (kind == Ir.PROTO_NONE) return Val.UNDEF();
		if (kind == Ir.PROTO_GENERATOR || kind == Ir.PROTO_ASYNC_GENERATOR) {
			// (no constructor property)
			cp = Val.ofObj(Heap.newObj(kind == Ir.PROTO_GENERATOR ? PromiseRt.genProto : PromiseRt.asyncGenProto));
		} else {
			var po = Heap.newObj(objProto);
			objSetOwn(po, sConstructor, Val.ofFn(f));
			cp = Val.ofObj(po);
			markNonEnum(cp, sConstructor);
			Heap.markProto(cp, false, Ir.protos[pid].ctorInlineN);
		}
		Mem.setI64(f, Val.FN_CTOR_PROTO, cp);
		Heap.writeBarrier(f);
		return cp;
	}

	public static function fnSetProp(f:Ptr, key:Ptr, val:I64) {
		if (key == sPrototype) {
			var pid = Mem.getI32(f, Val.FN_PROTO_ID);
			var inlN = (pid >= 0 && pid < Ir.protos.length) ? Ir.protos[pid].ctorInlineN : 4;
			Heap.markProto(val, false, inlN);
			if (Val.isObj(val)) {
				var po = Val.asPtr(val);
				var rsh = Mem.getPtr(po, Val.OBJ_OVERFLOW);
				if (!rsh.isNull() && rsh != Heap.rootShape && Mem.getU8(rsh, Val.SH_INLINE_N) < inlN) {
					rsh = Heap.newRootShape(inlN);
					Mem.setPtr(po, Val.OBJ_OVERFLOW, rsh);
				}
				if (rsh != Heap.rootShape) Heap.noteCtorRoot(rsh, pid);
			}
			Mem.setI64(f, Val.FN_CTOR_PROTO, val);
			Mem.setI16(f, -2, Mem.getU16(f, -2) | FN_PROTO_MADE | (pid < 0 ? FN_CTOR : 0));
			Heap.writeBarrierVal(f, val);
			Heap.bumpEpoch();
			return;
		}
		var props = fnEnsureProps(f);
		objSetOwn(props, key, val);
		Heap.bumpEpoch();
	}

	public static function getPrototypeOf(a:I64):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(a)) return ProxyRt.trapGetProto(a);
		if (Val.isObj(a)) return Mem.getI64(Val.asPtr(a), Val.OBJ_PROTO);
		if (Val.isArr(a)) return Mem.getI64(Val.asPtr(a), Val.ARR_PROTO);
		if (Val.isFn(a)) {
			return fnProtoOf(Val.asPtr(a));
		}
		if (Val.isStr(a)) return strProto;
		if (Val.isNum(a)) return numProto;
		if (Val.isSym(a)) return symProto;
		if (Val.isBigInt(a)) return BigIntRt.bigIntProto;
		if (Val.isBool(a)) return boolProto;
		return Val.NULL();
	}

	static function inheritsObjProto(v:I64):Bool {
		var cur = v;
		var lim = 0;
		while (lim++ < 256) {
			if (cur == objProto) return true;
			if (Val.isObj(cur)) cur = Mem.getI64(Val.asPtr(cur), Val.OBJ_PROTO);
			else if (Val.isArr(cur)) cur = Mem.getI64(Val.asPtr(cur), Val.ARR_PROTO);
			else if (Val.isFn(cur)) {
				cur = fnProtoOf(Val.asPtr(cur));
			} else return cur != Val.NULL() && cur != Val.UNDEF();
		}
		return false;
	}

	// a function's [[Prototype]]: its FN_PROTO slot, where NULL is Function.prototype (none set) and HOLE is null
	public static inline function fnProtoOf(f:Ptr):I64 {
		var fp = Mem.getI64(f, Val.FN_PROTO);
		return (Val.isObj(fp) || Val.isFn(fp)) ? fp : fp == Val.HOLE() ? Val.NULL() : fnProto;
	}

	public static function setPrototypeOf(objVal:I64, protoVal:I64, throwOnInvalid:Bool):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(objVal)) return ProxyRt.trapSetProto(objVal, protoVal);
		if (objVal == Val.UNDEF() || objVal == Val.NULL()) {
			return throwError("TypeError", "Object.setPrototypeOf called on null or undefined");
		}
		if (protoVal != Val.NULL() && !Val.isObj(protoVal) && !Val.isArr(protoVal) && !Val.isFn(protoVal)) {
			if (throwOnInvalid) return throwError("TypeError", "Object prototype may only be an Object or null");
			return objVal;
		}
		if (!Val.isObj(objVal) && !Val.isArr(objVal) && !Val.isFn(objVal)) return objVal;
		var curProto = getPrototypeOf(objVal);
		if (curProto == protoVal) return objVal;
		// Cycle check
		var walk = protoVal;
		var lim = 0;
		while (walk != Val.NULL() && walk != Val.UNDEF() && lim++ < 512) {
			if (walk == objVal) return throwError("TypeError", "Cyclic __proto__ value");
			if (Val.isObj(walk)) walk = Mem.getI64(Val.asPtr(walk), Val.OBJ_PROTO);
			else if (Val.isArr(walk)) walk = Mem.getI64(Val.asPtr(walk), Val.ARR_PROTO);
			else if (Val.isFn(walk)) {
				walk = fnProtoOf(Val.asPtr(walk));
			} else break;
		}
		if (Val.isObj(objVal)) {
			var o = Val.asPtr(objVal);
			if ((getObjFlags(o) & 1) != 0) {
				if (throwOnInvalid) return throwError("TypeError", "Cannot set prototype of non-extensible object");
				return objVal;
			}
			if (Val.isObj(protoVal)) Heap.markProto(protoVal);
			if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) Heap.objToDict(o);
			Mem.setI64(o, Val.OBJ_PROTO, protoVal);
			Heap.writeBarrierVal(o, protoVal);
			Heap.bumpEpoch();
		} else if (Val.isArr(objVal)) {
			var a = Val.asPtr(objVal);
			if (Val.isObj(protoVal)) Heap.markProto(protoVal);
			Mem.setI64(a, Val.ARR_PROTO, protoVal);
			Heap.writeBarrierVal(a, protoVal);
			Mem.setI32(a, Val.ARR_FLAGS, 1);
			Heap.bumpEpoch();
		} else if (Val.isFn(objVal)) {
			var f = Val.asPtr(objVal);
			if (Val.isObj(protoVal)) Heap.markProto(protoVal);
			// (NULL in the slot is the default, Function.prototype, as the JIT's guards read it: an explicit null is HOLE)
			if (protoVal == Val.NULL()) protoVal = Val.HOLE();
			Mem.setI64(f, Val.FN_PROTO, protoVal);
			Heap.writeBarrierVal(f, protoVal);
			Heap.bumpEpoch();
		}
		return objVal;
	}

	public static function getProp(v:I64, key:Ptr):I64 {
		return getPropWithRecv(v, v, key);
	}

	// super[key] (MakeSuperPropertyReference, then GetValue): the home object's prototype, ToObject'd (null or
	// undefined a TypeError), read with `this` as the receiver
	public static function getSuperVal(proto:I64, key:I64, recv:I64):I64 {
		if (proto == Val.NULL() || proto == Val.UNDEF())
			return throwError("TypeError", "Cannot read properties of " + (proto == Val.NULL() ? "null" : "undefined"));
		var kp = toPropKey(key);
		if (hasExc) return Val.EXC();
		return getPropWithRecv(proto, recv, kp);
	}

	public static function getPropWithRecv(v:I64, recv:I64, key:Ptr):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(v)) return ProxyRt.trapGet(v, key, recv);
		var t = Val.tagOf(v);
		if (t == Val.T_OBJ) {
			var cur = Val.asPtr(v);
			if (key == sSize) {
				var p0 = Mem.getI64(cur, Val.OBJ_PROTO);
				if (p0 == mapProto || p0 == setProto) {
					var st = objGetOwn(cur, symIterState);
					if (Val.isArr(st)) {
						var sa = Val.asPtr(st);
						return Heap.arrGet(sa, 0);
					}
				}
			}
			while (true) {
				var r = objGetOwnRaw(cur, key);
				if (r != Val.HOLE()) return Val.isCell(r) ? callGetter(r, recv) : r;
				if (key == sProto && Val.ofObj(cur) == objProto) return getPrototypeOf(recv);
				if ((Mem.getU16(cur, -2) & RegExpRt.OBJ_FLAG_REGEXP) != 0) {
					var rr = RegExpRt.getBuiltinProp(cur, key);
					if (rr != Val.HOLE()) return rr;
				}
				var pv = Mem.getI64(cur, Val.OBJ_PROTO);
				if (Val.isObj(pv)) { cur = Val.asPtr(pv); continue; }
				if (Val.isArr(pv) || Val.isFn(pv)) return getPropWithRecv(pv, recv, key);
				if (Host.onNamedGet != null) {
					var h = Host.getHostObj(v);
					if (h != null) {
						var nv = Host.onNamedGet(h, Heap.toHx(key));
						if (nv != Val.HOLE()) return nv;
					}
				}
				return Val.UNDEF();
			}
		}
		if (t == Val.T_ARR) {
			var a = Val.asPtr(v);
			if (key == sLength) return Val.ofInt(Mem.getI32(a, Val.ARR_LEN));
			var kind = Mem.getI32(a, Val.ARR_KIND);
			if (kind >= Val.ELEM_U8) {
				if (key == sBuffer) return ensureArrBuffer(a);
				if (key == sByteOffset) return Val.ofInt((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0 ? Mem.getI32(a, Val.ARR_BYTE_OFF) : 0);
				if (key == sByteLength) return Val.ofInt(Mem.getI32(a, Val.ARR_LEN) * Heap.elemSize(kind));
				if (key == sBpe) return Val.ofInt(Heap.elemSize(kind));
			}
			var idx = parseArrayIdx(key);
			if (idx >= 0) return Heap.arrGet(a, idx);
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			if (!pr.isNull()) {
				var r = objGetOwnRaw(pr, key);
				if (r != Val.HOLE()) return Val.isCell(r) ? callGetter(r, recv) : r;
			}
			var pv = Mem.getI64(a, Val.ARR_PROTO);
			return (Val.isObj(pv) || Val.isArr(pv) || Val.isFn(pv)) ? getPropWithRecv(pv, recv, key) : Val.UNDEF();
		}
		if (t == Val.T_STR) {
			if (key == sLength) return Val.ofInt(Heap.strLen(Val.asPtr(v)));
			return getPropWithRecv(strProto, recv, key);
		}
		if (t == Val.T_FN) {
			var f = Val.asPtr(v);
			if (key == sPrototype && fnHasProtoProp(f)) return fnGetCtorProto(f);
			if ((key == sLength || key == sName) && fnVirtual(f, key)) return fnVirtualValue(f, key);
			var pr = Mem.getPtr(f, Val.FN_PROPS);
			if (!pr.isNull()) {
				var r = objGetOwnRaw(pr, key);
				if (r != Val.HOLE()) return Val.isCell(r) ? callGetter(r, recv) : r;
			}
			var fp = fnProtoOf(f);
			return fp == Val.NULL() ? Val.UNDEF() : getPropWithRecv(fp, recv, key);
		}
		if (Val.isSym(v)) {
			if (key == sDescription) {
				var d = Mem.getPtr(Val.asPtr(v), Val.SYM_DESC);
				return d.isNull() ? Val.UNDEF() : Val.ofStr(d);
			}
			return getPropWithRecv(symProto, recv, key);
		}
		if (Val.isNum(v)) return getPropWithRecv(numProto, recv, key);
		if (Val.isBool(v)) return getPropWithRecv(boolProto, recv, key);
		if (Val.isBigInt(v)) return getPropWithRecv(BigIntRt.bigIntProto, recv, key);
		if (v == Val.UNDEF() || v == Val.NULL()) {
			return throwError("TypeError", "Cannot read properties of " + (v == Val.NULL() ? "null" : "undefined") + " (reading '" + Heap.toHx(key) + "')");
		}
		return getPropWithRecv(objProto, recv, key);
	}

	public static function setProp(v:I64, key:Ptr, val:I64):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(v)) return ProxyRt.trapSet(v, key, val, v);
		if (key == sProto && (Val.isObj(v) || Val.isArr(v) || Val.isFn(v))) {
			var hasOwnP = Val.isObj(v) && objGetOwn(Val.asPtr(v), key) != Val.HOLE();
			if (!hasOwnP && inheritsObjProto(v)) {
				var r = setPrototypeOf(v, val, false);
				return r == Val.EXC() ? Val.EXC() : val;
			}
		}
		var t = Val.tagOf(v);
		if (t == Val.T_OBJ) {
			var o = Val.asPtr(v);
			var flagged = (Mem.getU16(o, -2) & 1) != 0;
			// (neither the object nor its chain flagged: a plain own write or add)
			var own = flagged || chainFlagged(Mem.getI64(o, Val.OBJ_PROTO)) ? objGetOwnRaw(o, key) : (0 : I64);
			if (own == (0 : I64)) {
			} else if (own != Val.HOLE()) {
				// (an accessor or a read-only property: only on a flagged object)
				if (flagged) {
					if (Val.isCell(own)) return callSetter(own, v, val);
					if ((ownAttrs(o, key) & Val.A_READONLY) != 0) return refusedWrite(v, key, val);
				}
			} else {
				// (the first prototype with the key decides: its setter, a read-only property, else a new own one)
				var inherited = inheritedSet(Mem.getI64(o, Val.OBJ_PROTO), key, v, val);
				if (inherited != Val.HOLE()) return inherited;
				if (flagged && (getObjFlags(o) & Val.DF_NOT_EXTENSIBLE) != 0) return refusedWrite(v, key, val);
			}
			objSetOwn(o, key, val);
			if (Heap.isProtoObj(o)) Heap.bumpEpoch();
			return val;
		}
		if (t == Val.T_ARR) {
			var a = Val.asPtr(v);
			if (key == sLength) {
				if (Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8) {
					var nl = Val.isInt(val) && Val.asInt(val) >= 0 ? Val.asInt(val) : arrayLengthOf(val);
					if (nl < 0) return hasExc ? Val.EXC() : val;
					var cur = Mem.getI32(a, Val.ARR_LEN);
					if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0) {
						if (!arraySetLength(a, nl)) return refusedWrite(v, key, val);
					} else if (nl < cur) Mem.setI32(a, Val.ARR_LEN, nl);
					else if (nl > cur) Heap.arrExtendHoley(a, nl);
					return val;
				}
				// (a typed array's length: an accessor of %TypedArray%.prototype without a setter)
				return refusedWrite(v, key, val);
			}
			var idx = parseArrayIdx(key);
			if (idx >= 0) {
				Heap.arrSet(a, idx, val);
				return hasExc ? Val.EXC() : val;
			}
			var r = backingSet(v, Mem.getPtr(a, Val.ARR_PROPS), Mem.getI64(a, Val.ARR_PROTO), key, val);
			if (r != Val.HOLE()) return r;
			objSetOwn(objBackingPtr(v), key, val);
			return val;
		}
		if (t == Val.T_FN) {
			var f = Val.asPtr(v);
			// (a virtual name or length: not writable)
			if (fnVirtual(f, key)) return refusedWrite(v, key, val);
			if (key == sPrototype && fnHasProtoProp(f)) {
				if (fnProtoReadOnly(f)) return refusedWrite(v, key, val);
				fnSetProp(f, key, val);
				return val;
			}
			var r = backingSet(v, Mem.getPtr(f, Val.FN_PROPS), fnProtoOf(f), key, val);
			if (r != Val.HOLE()) return r;
			fnSetProp(f, key, val);
			return val;
		}
		if (v == Val.UNDEF() || v == Val.NULL()) {
			return throwError("TypeError", "Cannot set property '" + Heap.toHx(key) + "' of " + (v == Val.NULL() ? "null" : "undefined"));
		}
		// (a primitive: a setter its prototypes have, else nothing can be set on it)
		var pv = getPrototypeOf(v);
		if (hasExc) return Val.EXC();
		var inherited = inheritedSet(pv, key, v, val);
		return inherited != Val.HOLE() ? inherited : refusedWrite(v, key, val);
	}

	// [[Set]] on an array's or a function's properties object (pr, null while it has none) for a key that is not
	// an element: its own accessor or read-only property, else the first prototype with the key, else a new one
	// where it is extensible. HOLE: the caller adds or writes it as a plain property.
	static function backingSet(v:I64, pr:Ptr, protoVal:I64, key:Ptr, val:I64):I64 {
		var own = pr.isNull() ? Val.HOLE() : objGetOwnRaw(pr, key);
		if (own != Val.HOLE()) {
			if ((Mem.getU16(pr, -2) & 1) == 0) return Val.HOLE();
			var at = ownAttrs(pr, key);
			if ((at & Val.A_ACCESSOR) != 0) return callSetter(own, v, val);
			if ((at & Val.A_READONLY) != 0) return refusedWrite(v, key, val);
			defineOwnRaw(pr, key, val, at);
			return val;
		}
		var inherited = inheritedSet(protoVal, key, v, val);
		if (inherited != Val.HOLE()) return inherited;
		if (!pr.isNull() && (getObjFlags(pr) & Val.DF_NOT_EXTENSIBLE) != 0) return refusedWrite(v, key, val);
		return Val.HOLE();
	}

	// Fast 6-way polymorphic GET_PROP IC (Obj, Arr, Str, Fn)
	// Megamorphic caches: a site whose PropIC has gone megamorphic (more shapes than PIC_MAX_WAYS, e.g.
	// constructors recreated per call, which give every call fresh shapes) looks (shape id, key) up here
	// rather than searching the shape. Entries hold what a PIC way would: an own data slot (get), a slot
	// and the shape a store moves to (set, untracked field types only). Shape ids are never reused and
	// shapes and their keys are permanent, so a slot entry never goes stale and holds nothing to trace.
	// A get entry can also hold a value found on the prototype chain (slot -1), valid while protoEpoch
	// is the one it was found under, as a PIC way's is (a shape implies its prototype). Those hold a
	// value: megaGcClear drops them at every collection, so the table never keeps or refers to garbage.
	static inline var MEGA_BITS = 12;
	static var megaGet:Ptr = Ptr.nil(); // (1 << MEGA_BITS) x 32: key, sid, slot (-1: proto value), value, epoch
	static var megaSet:Ptr = Ptr.nil(); // (1 << MEGA_BITS) x 24: key, sid, slot, dst shape (nil: no transition)
	static var megaProtoVals = false;

	static inline function megaIdx(sid:Int, key:Ptr):Int {
		return ((sid * -1640531535) ^ (key.toI64().toInt() >>> 4) * 40503) >>> (32 - MEGA_BITS);
	}

	static function megaGetFill(sid:Int, key:Ptr, sl:Int, val:I64) {
		if (megaGet.isNull()) megaGet = Heap.permAllocZero(32 << MEGA_BITS);
		var e = megaGet.add(megaIdx(sid, key) * 32);
		Mem.setPtr(e, 0, key);
		Mem.setI32(e, 8, sid);
		Mem.setI32(e, 12, sl);
		Mem.setI64(e, 16, val);
		Mem.setI32(e, 24, Heap.protoEpoch);
		if (sl < 0) megaProtoVals = true;
	}

	// (Gc, as a collection starts)
	public static function megaGcClear() {
		if (!megaProtoVals) return;
		megaProtoVals = false;
		for (i in 0...(1 << MEGA_BITS)) {
			var e = megaGet.add(i * 32);
			if (Mem.getI32(e, 12) < 0) { Mem.setI32(e, 8, 0); Mem.setI64(e, 16, (0 : I64)); }
		}
	}

	static function megaSetFill(sid:Int, key:Ptr, sl:Int, dstSh:Ptr) {
		if (megaSet.isNull()) megaSet = Heap.permAllocZero(24 << MEGA_BITS);
		var e = megaSet.add(megaIdx(sid, key) * 24);
		Mem.setPtr(e, 0, key);
		Mem.setI32(e, 8, sid);
		Mem.setI32(e, 12, sl);
		Mem.setPtr(e, 16, dstSh);
	}

	public static function getPropIC(v:I64, ic:Ptr):I64 {
		var key = Mem.getPtr(ic, Val.PIC_NAME);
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
				} else if (cnt > Val.PIC_MAX_WAYS && !megaGet.isNull()) {
					var key = Mem.getPtr(ic, Val.PIC_NAME);
					var e = megaGet.add(megaIdx(sid, key) * 32);
					if (Mem.getI32(e, 8) == sid && Mem.getPtr(e, 0) == key) {
						var sl = Mem.getI32(e, 12);
						if (sl >= 0) return Heap.objGetSlot(o, sl);
						if (Mem.getI32(e, 24) == Heap.protoEpoch) return Mem.getI64(e, 16);
					}
				}
			} else if (Heap.isProtoObj(o)) {
				var rsh = Mem.getPtr(o, Val.OBJ_OVERFLOW);
				if (!rsh.isNull() && Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch) {
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
						var pws = -100000000 - Mem.getI32(rsh, Val.SH_ID);
						for (k in 0...cnt) {
							var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
							if (Mem.getI32(ic, off) == pws) return Mem.getI64(ic, off + 8);
						}
					}
				}
			}
		} else if (Val.isFn(v)) {
			var f = Val.asPtr(v);
			if (key == sPrototype) {
				var cp = Mem.getI64(f, Val.FN_CTOR_PROTO);
				if (cp != (0 : I64) && cp != Val.NULL()) return cp;
			} else {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
					var pr = Mem.getPtr(f, Val.FN_PROPS);
					var psid = pr.isNull() ? 0 : Mem.getI32(pr, Val.OBJ_SHAPE_ID);
					var fp = Mem.getI64(f, Val.FN_PROTO);
					var pid = Mem.getI32(f, Val.FN_PROTO_ID);
					var epOk = Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch;
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						var ws = Mem.getI32(ic, off);
						var sl = Mem.getI32(ic, off + 4);
						if (ws == -6) {
							if (sl >= 0) {
								if (psid != 0 && psid == Mem.getI64(ic, off + 8).toInt()) return Heap.objGetSlot(pr, sl);
							} else if (sl == -1 && pr.isNull() && fp == Val.NULL() && epOk) {
								return Mem.getI64(ic, off + 8);
							}
						} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
							if (psid != 0 && psid == (-10000 - ws) && fp == Val.NULL() && epOk) {
								return Mem.getI64(ic, off + 8);
							}
						} else if (ws < -1000 && ws > -10000 && sl == -1 && pid < 0 && pr.isNull() && ws == (-1000 + pid) && epOk) {
							return Mem.getI64(ic, off + 8);
						}
					}
				}
			}
		} else if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			if (Mem.getI32(a, Val.ARR_FLAGS) == 0 && Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						if (Mem.getI32(ic, off) == -5) return Mem.getI64(ic, off + 8);
					}
				}
			}
		} else if (Val.isStr(v)) {
			if (Mem.getI32(ic, Val.PIC_EPOCH) == Heap.protoEpoch) {
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						if (Mem.getI32(ic, off) == -3) return Mem.getI64(ic, off + 8);
					}
				}
			}
		}
		return getPropICSlow(v, ic);
	}

	@:noInline
	public static function getPropICSlow(v:I64, ic:Ptr):I64 {
		var key = Mem.getPtr(ic, Val.PIC_NAME);
		if (key == sProto || (key == sSize && Val.isObj(v) && (Mem.getI64(Val.asPtr(v), Val.OBJ_PROTO) == mapProto || Mem.getI64(Val.asPtr(v), Val.OBJ_PROTO) == setProto))) return getProp(v, key);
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
					if ((Mem.getU16(o, -2) & RegExpRt.OBJ_FLAG_REGEXP) != 0) {
						var rr = RegExpRt.getBuiltinProp(o, key);
						if (rr != Val.HOLE()) return rr;
					}
					var pv = Mem.getI64(o, Val.OBJ_PROTO);
					if (Val.isObj(pv) && protoHasAccessor(pv, key)) {
						return getPropWithRecv(pv, v, key);
					}
					res = Val.isObj(pv) ? getPropWithRecv(pv, v, key) : Val.UNDEF();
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
						Mem.setI64(ic, off + 8, sl < 0 ? res : (0 : I64)); if (sl < 0) Heap.recordIcVal(res);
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
						Mem.setI64(ic, off + 8, sl < 0 ? res : (0 : I64)); if (sl < 0) Heap.recordIcVal(res);
						if (sl < 0) Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					} else {
						Mem.setI32(ic, Val.PIC_COUNT, Val.PIC_MAX_WAYS + 1); // megamorphic
					}
				}
				if (Mem.getI32(ic, Val.PIC_COUNT) > Val.PIC_MAX_WAYS) megaGetFill(sid, key, sl, sl < 0 ? res : (0 : I64));
				return res;
			} else if (Heap.isProtoObj(o)) {
				var rsh = Mem.getPtr(o, Val.OBJ_OVERFLOW);
				var res = getProp(v, key);
				if (protoHasAccessor(v, key)) return res;
				if (res != Val.EXC() && !rsh.isNull()) {
					var pws = -100000000 - Mem.getI32(rsh, Val.SH_ID);
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
					var dup = false;
					var lim = cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS;
					for (k in 0...lim) {
						if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == pws) {
							Mem.setI64(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE + 8, res); Heap.recordIcVal(res);
							Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
							dup = true;
							break;
						}
					}
					if (!dup && cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, pws);
						Mem.setI32(ic, off + 4, -1);
						Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
						Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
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
						Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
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
					Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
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
					Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
					Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
					Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
				}
			}
			return res;
		} else if (Val.isFn(v) && key != sLength && key != sName && key != sPrototype) {
			var f = Val.asPtr(v);
			var pid = Mem.getI32(f, Val.FN_PROTO_ID);
			var fpr = Mem.getPtr(f, Val.FN_PROPS);
			// (a native whose properties are none, or a prototype-marked dictionary: the value, by epoch; not an
			// own accessor's result)
			if (pid < 0 && pid != -(B_BOUND_CALL + 1) && (fpr.isNull() || Mem.getI32(fpr, Val.OBJ_SHAPE_ID) == 0 && Heap.isProtoObj(fpr))) {
				var res = getProp(v, key);
				if (res != Val.EXC() && !hasExc && (fpr.isNull() || !Val.isCell(objGetOwnRaw(fpr, key)))) {
					var sentinel = -1000 + pid; // unique < -1000 per singleton builtin Fn*
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
					var dup = false;
					for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
						if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == sentinel) { dup = true; break; }
					}
					if (!dup && cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, sentinel);
						Mem.setI32(ic, off + 4, -1);
						Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
						Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					}
				}
				return res;
			} else {
				var pr = Mem.getPtr(f, Val.FN_PROPS);
				var fp = Mem.getI64(f, Val.FN_PROTO);
				if (!pr.isNull()) {
					var psid = Mem.getI32(pr, Val.OBJ_SHAPE_ID);
					if (psid != 0) {
						var sh = Mem.getPtr(pr, Val.OBJ_SHAPE);
						var sl = Heap.shapeFind(sh, key);
						if (sl >= 0) {
							var res = Heap.objGetSlot(pr, sl);
							var cnt = Mem.getI32(ic, Val.PIC_COUNT);
							var dup = false;
							var lim = cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS;
							for (k in 0...lim) {
								var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
								if (Mem.getI32(ic, off) == -6 && Mem.getI32(ic, off + 4) >= 0 && Mem.getI64(ic, off + 8).toInt() == psid) {
									Mem.setI32(ic, off + 4, sl);
									dup = true;
									break;
								}
							}
							if (!dup && cnt < Val.PIC_MAX_WAYS) {
								var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
								Mem.setI32(ic, off, -6);
								Mem.setI32(ic, off + 4, sl);
								Mem.setI64(ic, off + 8, (psid : I64));
								Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
							}
							return res;
						} else if (fp == Val.NULL()) {
							var res = getProp(fnProto, key);
							if (res != Val.EXC()) {
								var sentinel = -10000 - psid;
								var cnt = Mem.getI32(ic, Val.PIC_COUNT);
								if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
								var dup = false;
								for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
									if (Mem.getI32(ic, Val.PIC_WAYS + k * Val.PIC_WAY_SIZE) == sentinel) { dup = true; break; }
								}
								if (!dup && cnt < Val.PIC_MAX_WAYS) {
									var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
									Mem.setI32(ic, off, sentinel);
									Mem.setI32(ic, off + 4, -1);
									Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
									Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
									Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
								}
							}
							return res;
						}
					}
				} else if (fp == Val.NULL()) {
					var res = getProp(fnProto, key);
					if (res != Val.EXC()) {
						var cnt = Mem.getI32(ic, Val.PIC_COUNT);
						if (Mem.getI32(ic, Val.PIC_EPOCH) != Heap.protoEpoch) { cnt = 0; Mem.setI32(ic, Val.PIC_COUNT, 0); }
						var dup = false;
						for (k in 0...(cnt < Val.PIC_MAX_WAYS ? cnt : Val.PIC_MAX_WAYS)) {
							var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
							if (Mem.getI32(ic, off) == -6 && Mem.getI32(ic, off + 4) == -1) { dup = true; break; }
						}
						if (!dup && cnt < Val.PIC_MAX_WAYS) {
							var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
							Mem.setI32(ic, off, -6);
							Mem.setI32(ic, off + 4, -1);
							Mem.setI64(ic, off + 8, res); Heap.recordIcVal(res);
							Mem.setI32(ic, Val.PIC_EPOCH, Heap.protoEpoch);
							Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
						}
					}
					return res;
				}
			}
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
					var tsid = sid | Heap.FT_WAY_BIT;
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						var wsid = Mem.getI32(ic, off);
						if (wsid == sid || wsid == tsid) {
							var sl = Mem.getI32(ic, off + 4);
							var dstSh = Ptr.ofI64(Mem.getI64(ic, off + 8));
							if (wsid == tsid) val = Heap.fieldValue(Heap.fieldOwner(dstSh.isNull() ? Mem.getPtr(o, Val.OBJ_SHAPE) : dstSh, sl), val);
							if (dstSh.isNull()) {
								Heap.objSetSlot(o, sl, val);
							} else {
								Heap.objEnsureCap(o, sl + 1);
								Mem.setPtr(o, Val.OBJ_SHAPE, dstSh);
								Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(dstSh, Val.SH_ID));
								Heap.objSetSlot(o, sl, val);
							}
							// a tracked field (see Heap.fieldTypes): widen its type; once generic, the way is a plain one
							if (wsid == tsid && Heap.fieldStoreAt(o, sl, val) == Heap.FT_GENERIC) Mem.setI32(ic, off, sid);
							return val;
						}
					}
				} else if (cnt > Val.PIC_MAX_WAYS && !megaSet.isNull()) {
					var key = Mem.getPtr(ic, Val.PIC_NAME);
					var e = megaSet.add(megaIdx(sid, key) * 24);
					if (Mem.getI32(e, 8) == sid && Mem.getPtr(e, 0) == key) {
						var sl = Mem.getI32(e, 12);
						var dstSh = Mem.getPtr(e, 16);
						if (!dstSh.isNull()) {
							Heap.objEnsureCap(o, sl + 1);
							Mem.setPtr(o, Val.OBJ_SHAPE, dstSh);
							Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(dstSh, Val.SH_ID));
						}
						Heap.objSetSlot(o, sl, val);
						return val;
					}
				}
			}
		}
		return setPropICSlow(v, ic, val);
	}

	@:noInline
	public static function setPropICSlow(v:I64, ic:Ptr, val:I64):I64 {
		writeOwner = icOwner(ic, Val.PIC_OWNER);
		var key = Mem.getPtr(ic, Val.PIC_NAME);
		if (key == sProto) return setProp(v, key, val);
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var oldSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			// (a flagged object's writes are not cached: its shape may hold a read-only property)
			if ((Mem.getU16(o, -2) & 1) != 0) return setProp(v, key, val);
			if (oldSid != 0) {
				if (Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), key) < 0 && protoHasAccessorOrRO(Mem.getI64(o, Val.OBJ_PROTO), key)) {
					return setProp(v, key, val);
				}
				var sl = objSetOwn(o, key, val);
				var newSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
				if (sl >= 0 && newSid != 0) {
					var dstSh = newSid != oldSid ? Mem.getPtr(o, Val.OBJ_SHAPE) : Ptr.nil();
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					// A way to a field whose type is tracked (not generic) is tagged: only setPropIC takes it
					var wsid = Heap.slotTypeOf(Mem.getPtr(o, Val.OBJ_SHAPE), sl) != Heap.FT_GENERIC ? oldSid | Heap.FT_WAY_BIT : oldSid;
					var dup = false;
					if (cnt <= Val.PIC_MAX_WAYS) for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						if ((Mem.getI32(ic, off) & ~Heap.FT_WAY_BIT) == oldSid && Mem.getI32(ic, off + 4) == sl && Mem.getI64(ic, off + 8) == dstSh.toI64()) {
							Mem.setI32(ic, off, wsid);
							dup = true;
							break;
						}
					}
					if (dup) {
					} else if (cnt < Val.PIC_MAX_WAYS) {
						var off = Val.PIC_WAYS + cnt * Val.PIC_WAY_SIZE;
						Mem.setI32(ic, off, wsid);
						Mem.setI32(ic, off + 4, sl);
						Mem.setI64(ic, off + 8, dstSh.toI64());
						Mem.setI32(ic, Val.PIC_COUNT, cnt + 1);
					} else {
						Mem.setI32(ic, Val.PIC_COUNT, Val.PIC_MAX_WAYS + 1);
					}
					if (wsid == oldSid && Mem.getI32(ic, Val.PIC_COUNT) > Val.PIC_MAX_WAYS) megaSetFill(oldSid, key, sl, dstSh);
				}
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
			return Heap.arrGetElem(a, idx);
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
			var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
			if (hasExc) return Val.EXC();
			var idx = parseArrayIdx(ks);
			if (idx >= 0) return Heap.arrGet(a, idx);
			return getProp(obj, Heap.internStr(ks));
		}
		if (Val.isStr(obj) && Val.isNum(key)) {
			if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | Val.EIC_BIT_STR);
			var s = Val.asPtr(obj);
			var idx = Val.isInt(key) ? Val.asInt(key) : Std.int(Val.asDbl(key));
			if (idx >= 0 && idx < Heap.strLen(s)) return Val.ofStr(Heap.strCharStr(s, idx));
			return Val.UNDEF();
		}
		if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | Val.EIC_BIT_OBJ);
		// Fast path for objects (dict mode + shaped keyed-object ElemIC!)
		if (Val.isObj(obj)) {
			if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(obj)) {
				var kp = toPropKey(key);
				return hasExc ? Val.EXC() : ProxyRt.trapGet(obj, kp, obj);
			}
			var o = Val.asPtr(obj);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid == 0) {
				if (Host.onIndexedGet != null && Val.isInt(key) && (Mem.getU16(o, -2) & 1) != 0) {
					var h = Host.getHostObj(obj);
					if (h != null) {
						var hr = Host.onIndexedGet(h, Val.asInt(key));
						if (hr != Val.HOLE()) return hr;
					}
				}
				if ((Mem.getU16(o, -2) & 1) != 0) {
					var ks = (Val.isStr(key) || Val.isSym(key)) ? Val.asPtr(key) : toStrPtr(key);
					if (hasExc) return Val.EXC();
					return getProp(obj, Heap.internStr(ks));
				}
				if (Val.isInt(key) && !Heap.isProtoObj(o)) {
					var idx = Val.asInt(key);
					if (idx >= 0 && idx < 4096) {
						if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | Val.EIC_BIT_OBJ_INT);
						var r = Heap.objGetElemFast(o, idx);
						if (r != Val.HOLE()) return r;
					}
				}
				var ks = (Val.isStr(key) || Val.isSym(key)) ? Val.asPtr(key) : toStrPtr(key);
				if (hasExc) return Val.EXC();
				var r = Val.HOLE();
				if (Heap.objHasElems(o)) {
					var si = Heap.parseSmallIdx(ks);
					if (si >= 0) r = Heap.objGetElemFast(o, si);
				}
				if (r == Val.HOLE()) r = Heap.dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), ks);
				if (r != Val.HOLE()) return r;
				var pv = Mem.getI64(o, Val.OBJ_PROTO);
				if (pv == objProto) {
					var pr = Heap.dictGet(Mem.getPtr(Val.asPtr(objProto), Val.OBJ_SHAPE), ks);
					return pr == Val.HOLE() ? Val.UNDEF() : Val.isCell(pr) ? callGetter(pr, obj) : pr;
				}
				return Val.isObj(pv) ? getPropWithRecv(pv, obj, Heap.internStr(ks)) : Val.UNDEF();
			} else if (Val.isStr(key) || Val.isSym(key)) {
				var ks = Val.asPtr(key);
				var ik = (Mem.getI32(ks, Val.STR_FLAGS) & Val.STR_FLAG_INTERN) != 0 ? ks : Heap.internStr(ks);
				var sl = Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), ik);
				if (sl >= 0) {
					if (!eic.isNull()) {
						var oc = Mem.getI32(eic, Val.EIC_OCOUNT);
						if (oc < Val.EIC_MAX_WAYS) {
							var dup = false;
							for (k in 0...oc) {
								var off = Val.EIC_WAYS + k * Val.EIC_WAY_SIZE;
								if (Mem.getI32(eic, off) == sid && Mem.getPtr(eic, off + 8) == ik) { dup = true; break; }
							}
							if (!dup) {
								var off = Val.EIC_WAYS + oc * Val.EIC_WAY_SIZE;
								Mem.setI32(eic, off, sid);
								Mem.setI32(eic, off + 4, sl);
								Mem.setPtr(eic, off + 8, ik); Heap.recordIcPtr(ik);
								Mem.setPtr(eic, off + 16, Ptr.nil());
								Mem.setI32(eic, Val.EIC_OCOUNT, oc + 1);
							}
						}
					}
					return Heap.objGetSlot(o, sl);
				}
				var pv = Mem.getI64(o, Val.OBJ_PROTO);
				return Val.isObj(pv) ? getPropWithRecv(pv, obj, ik) : Val.UNDEF();
			}
		}
		var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
		if (hasExc) return Val.EXC();
		return getProp(obj, Heap.internStr(ks));
	}

	public static inline function setElemIC(obj:I64, key:I64, val:I64, eic:Ptr):I64 {
		// (an array's element stored in place; everything else, appends included, by setElemSlow, which knows
		// whether the write is strict)
		var done = false;
		if (Val.isArr(obj) && Val.isInt(key)) {
			var a = Val.asPtr(obj);
			var idx = Val.asInt(key);
			if (!eic.isNull()) {
				Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | (1 << Mem.getI32(a, Val.ARR_KIND)));
				if (idx == Mem.getI32(a, Val.ARR_LEN)) Mem.setI32(eic, Val.EIC_FLAGS, Mem.getI32(eic, Val.EIC_FLAGS) | Val.EIC_F_APPEND);
			}
			// (an array without slow elements cannot refuse an index: an append or a kind change here; a slow
			// array's, a negative index, a typed array's element (its value's conversion can throw) by setElemSlow)
			if (Heap.arrSetFast(a, idx, val)) done = true;
			else if (idx >= 0 && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0 && Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8) {
				Heap.arrSetSlow(a, idx, val);
				done = true;
			}
		}
		return done ? val : setElemSlow(obj, key, val, eic);
	}

	@:noInline
	public static function setElemSlow(obj:I64, key:I64, val:I64, eic:Ptr):I64 {
		// (writeOwner set where the write can be refused: an array's element, setProp, a proxy's trap)
		if (Val.isArr(obj)) {
			writeOwner = icOwner(eic, Val.EIC_OWNER);
			var a = Val.asPtr(obj);
			if (Val.isInt(key)) {
				Heap.arrSet(a, Val.asInt(key), val);
				return hasExc ? Val.EXC() : val;
			}
			if (Val.isDbl(key)) {
				var f = Val.asDbl(key);
				var idx = Std.int(f);
				if ((idx : Float) == f && idx >= 0) {
					Heap.arrSet(a, idx, val);
					return val;
				}
			}
			var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
			if (hasExc) return Val.EXC();
			var idx = parseArrayIdx(ks);
			if (idx >= 0) {
				Heap.arrSet(a, idx, val);
				return val;
			}
			writeOwner = icOwner(eic, Val.EIC_OWNER);
			return setProp(obj, Heap.internStr(ks), val);
		}
		if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | Val.EIC_BIT_OBJ);
		if (Val.isObj(obj)) {
			if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(obj)) {
				var kp = toPropKey(key);
				writeOwner = icOwner(eic, Val.EIC_OWNER);
				return hasExc ? Val.EXC() : ProxyRt.trapSet(obj, kp, val, obj);
			}
			var o = Val.asPtr(obj);
			var oldSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (Val.isInt(key) && !Heap.isProtoObj(o)) {
				var idx = Val.asInt(key);
				if (idx >= 0 && idx < 4096) {
					if (oldSid != 0) Heap.objToDict(o);
					if (!eic.isNull()) Mem.setI32(eic, Val.EIC_KINDS, Mem.getI32(eic, Val.EIC_KINDS) | Val.EIC_BIT_OBJ_INT);
					Heap.objSetElemFast(o, idx, val);
					return val;
				}
			}
			if (oldSid == 0) {
				if (Host.onIndexedSet != null && Val.isInt(key) && (Mem.getU16(o, -2) & 1) != 0) {
					var h = Host.getHostObj(obj);
					if (h != null && Host.onIndexedSet(h, Val.asInt(key), val)) return val;
				}
				var ks = (Val.isStr(key) || Val.isSym(key)) ? Val.asPtr(key) : toStrPtr(key);
				if (hasExc) return Val.EXC();
				// (an own accessor or read-only property, an inherited one for a new key: [[Set]]'s slow path)
				if ((Mem.getU16(o, -2) & 1) != 0 || chainFlagged(Mem.getI64(o, Val.OBJ_PROTO))) {
					writeOwner = icOwner(eic, Val.EIC_OWNER);
					return setProp(obj, Heap.internStr(ks), val);
				}
				if (!Heap.isProtoObj(o)) {
					var si = Heap.parseSmallIdx(ks);
					if (si >= 0) { Heap.objSetElemFast(o, si, val); return val; }
				}
				Heap.dictSet(Mem.getPtr(o, Val.OBJ_SHAPE), ks, val);
				if (Heap.isProtoObj(o)) Heap.bumpEpoch();
				return val;
			} else if (Val.isStr(key) || Val.isSym(key)) {
				var ks = Val.asPtr(key);
				var ik = (Mem.getI32(ks, Val.STR_FLAGS) & Val.STR_FLAG_INTERN) != 0 ? ks : Heap.internStr(ks);
				if ((Mem.getU16(o, -2) & 1) != 0 || chainFlagged(Mem.getI64(o, Val.OBJ_PROTO)) && Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), ik) < 0) {
					writeOwner = icOwner(eic, Val.EIC_OWNER);
					return setProp(obj, ik, val);
				}
				var sl = objSetOwn(o, ik, val);
				var newSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
				// (no way to a field whose type is tracked, see Heap.fieldTypes: its stores stay here)
				if (sl >= 0 && newSid != 0 && !eic.isNull() && Heap.slotTypeOf(Mem.getPtr(o, Val.OBJ_SHAPE), sl) == Heap.FT_GENERIC) {
					var dstSh = newSid != oldSid ? Mem.getPtr(o, Val.OBJ_SHAPE) : Ptr.nil();
					var oc = Mem.getI32(eic, Val.EIC_OCOUNT);
					if (oc < Val.EIC_MAX_WAYS) {
						var dup = false;
						for (k in 0...oc) {
							var off = Val.EIC_WAYS + k * Val.EIC_WAY_SIZE;
							if (Mem.getI32(eic, off) == oldSid && Mem.getPtr(eic, off + 8) == ik) { dup = true; break; }
						}
						if (!dup) {
							var off = Val.EIC_WAYS + oc * Val.EIC_WAY_SIZE;
							Mem.setI32(eic, off, oldSid);
							Mem.setI32(eic, off + 4, sl);
							Mem.setPtr(eic, off + 8, ik); Heap.recordIcPtr(ik);
							Mem.setPtr(eic, off + 16, dstSh);
							Mem.setI32(eic, Val.EIC_OCOUNT, oc + 1);
						}
					}
				}
				return val;
			}
		}
		var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
		if (hasExc) return Val.EXC();
		// (the key's conversion can have run code that did writes of its own)
		writeOwner = icOwner(eic, Val.EIC_OWNER);
		return setProp(obj, Heap.internStr(ks), val);
	}

	public static function delElem(obj:I64, key:I64):I64 {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(obj)) return ProxyRt.trapDelete(obj, key);
		if (Val.isObj(obj)) {
			var o = Val.asPtr(obj);
			var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
			if (hasExc) return Val.EXC();
			var ik = Heap.internStr(ks);
			if ((ownAttrs(o, ik) & Val.A_PERMANENT) != 0) return Val.FALSE();
			if ((getObjFlags(o) & Val.DF_SEALED) != 0 && objGetOwnRaw(o, ik) != Val.HOLE()) return Val.FALSE();
			if (Mem.getI32(o, Val.OBJ_SHAPE_ID) != 0) {
				if (Heap.shapeFind(Mem.getPtr(o, Val.OBJ_SHAPE), ik) < 0) return Val.TRUE();
				Heap.objToDict(o);
			}
			if (Heap.objHasElems(o) && (Mem.getI32(Mem.getPtr(o, Val.OBJ_SHAPE), Val.DICT_FLAGS) & Val.DF_KEYS_IN_DICT) == 0) {
				var si = Heap.parseSmallIdx(ik);
				if (si >= 0) {
					if (si < Mem.getI32(o, Val.OBJ_CAP)) Mem.setI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), si * 8, Val.HOLE());
					return Val.TRUE();
				}
			}
			if (o == globalPtr) {
				var g = globalSlotOf(ik);
				if (g >= 0) {
					clearGlobalProperty(g);
					return Val.TRUE();
				}
			}
			Heap.dictDel(Mem.getPtr(o, Val.OBJ_SHAPE), ik);
			if (Heap.isProtoObj(o)) Heap.bumpEpoch();
			return Val.TRUE();
		}
		if (Val.isFn(obj)) {
			var f = Val.asPtr(obj);
			var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
			if (hasExc) return Val.EXC();
			var ik = Heap.internStr(ks);
			// (a virtual name or length: configurable, so deleted, and gone from then on)
			if (fnVirtual(f, ik)) {
				Mem.setI16(f, -2, Mem.getU16(f, -2) | (ik == sName ? FN_OWN_NAME : FN_OWN_LENGTH));
				return Val.TRUE();
			}
			if (ik == sPrototype && fnHasProtoProp(f)) return Val.FALSE(); // (not configurable)
			var pr = Mem.getPtr(f, Val.FN_PROPS);
			return pr.isNull() ? Val.TRUE() : delElem(Val.ofObj(pr), Val.isSym(key) ? key : Val.ofStr(ik));
		}
		if (Val.isArr(obj)) {
			var a = Val.asPtr(obj);
			var idx = -1;
			var ik = Ptr.nil();
			if (Val.isInt(key) && Val.asInt(key) >= 0) idx = Val.asInt(key);
			else {
				var ks = Val.isSym(key) ? Val.asPtr(key) : toStrPtr(key);
				if (hasExc) return Val.EXC();
				ik = Heap.internStr(ks);
				idx = parseArrayIdx(ik);
			}
			if (Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8) {
				// (a typed array's element is not configurable while it is there)
				if (idx >= 0) return Val.ofBool(idx >= Mem.getI32(a, Val.ARR_LEN));
			} else if (idx >= 0) {
				if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0) return Val.ofBool(arrayDeleteIndex(a, idx));
				if (idx < Mem.getI32(a, Val.ARR_LEN)) Heap.arrMakeHole(a, idx);
				return Val.TRUE();
			}
			if (ik == sLength) return Val.FALSE();
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			return pr.isNull() ? Val.TRUE() : delElem(Val.ofObj(pr), Val.isSym(key) ? key : Val.ofStr(ik));
		}
		return Val.TRUE();
	}

	public static function parseArrayIdx(s:Ptr):Int {
		if (Heap.isSymPtr(s) || Heap.strIsU16(s)) return -1;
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
		if (Val.isBigInt(v)) return !BigIntRt.isZero(v);
		return true;
	}

	public static function symToStr(p:Ptr):Ptr {
		var d = Mem.getPtr(p, Val.SYM_DESC);
		return Heap.fromHx("Symbol(" + (d.isNull() ? "" : Heap.toHx(d)) + ")");
	}

	public static inline function toPropKey(key:I64):Ptr {
		if (Val.isSym(key)) return Val.asPtr(key);
		var ks = toStrPtr(key);
		return hasExc ? Ptr.nil() : Heap.internStr(ks);
	}

	public static function toPrimitive(v:I64, preferStr:Bool):I64 {
		if (!Val.isObj(v) && !Val.isArr(v) && !Val.isFn(v)) return v;
		if (!symToPrimitive.isNull()) {
			var exot = getProp(v, symToPrimitive);
			if (hasExc) return Val.EXC();
			if (exot != Val.UNDEF() && exot != Val.NULL()) {
				if (!Val.isFn(exot)) return throwError("TypeError", "@@toPrimitive is not a function");
				var hint = Mem.stack(8);
				Mem.setI64(hint, 0, Val.ofStr(preferStr ? sString : sNumber));
				var r = callJsFn(exot, v, hint, 1);
				if (r == Val.EXC()) return Val.EXC();
				if (!Val.isObj(r) && !Val.isArr(r) && !Val.isFn(r)) return r;
				return throwError("TypeError", "Cannot convert object to primitive value");
			}
		}
		var m0 = preferStr ? sToString : sValueOf;
		var m1 = preferStr ? sValueOf : sToString;
		var f0 = getProp(v, m0);
		if (hasExc) return Val.EXC();
		if (Val.isFn(f0)) {
			var r0 = callJsFn(f0, v, Ptr.nil(), 0);
			if (r0 == Val.EXC()) return Val.EXC();
			if (!Val.isObj(r0) && !Val.isArr(r0) && !Val.isFn(r0)) return r0;
		}
		var f1 = getProp(v, m1);
		if (hasExc) return Val.EXC();
		if (Val.isFn(f1)) {
			var r1 = callJsFn(f1, v, Ptr.nil(), 0);
			if (r1 == Val.EXC()) return Val.EXC();
			if (!Val.isObj(r1) && !Val.isArr(r1) && !Val.isFn(r1)) return r1;
		}
		return throwError("TypeError", "Cannot convert object to primitive value");
	}

	public static function toNum(v:I64):Float {
		if (Val.isInt(v)) return (Val.asInt(v) : Float);
		if (Val.isDbl(v)) return Val.asDbl(v);
		if (v == Val.UNDEF()) return Math.NaN;
		if (v == Val.NULL() || v == Val.FALSE()) return 0.0;
		if (v == Val.TRUE()) return 1.0;
		if (Val.isStr(v)) return strToNum(Val.asPtr(v));
		if (Val.isSym(v)) { throwError("TypeError", "Cannot convert a Symbol value to a number"); return Math.NaN; }
		if (Val.isBigInt(v)) { throwError("TypeError", "Cannot convert a BigInt value to a number"); return Math.NaN; }
		if (Val.isObj(v) || Val.isArr(v) || Val.isFn(v)) {
			var prim = toPrimitive(v, false);
			if (hasExc || prim == Val.EXC()) return Math.NaN;
			return toNum(prim);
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

	public static inline function isJsWhitespace(c:Int):Bool {
		return (c >= 9 && c <= 13) || c == 32 || c == 160 || c == 5760 || (c >= 8192 && c <= 8202) || c == 8232 || c == 8233 || c == 8239 || c == 8287 || c == 12288 || c == 65279;
	}

	public static function strToNum(s:Ptr):Float {
		var raw = Heap.toHx(s);
		var lo = 0, hi = raw.length;
		while (lo < hi && isJsWhitespace(raw.charCodeAt(lo))) lo++;
		while (hi > lo && isJsWhitespace(raw.charCodeAt(hi - 1))) hi--;
		var hs = raw.substring(lo, hi);
		if (hs.length == 0) return 0.0;
		if (hs == "Infinity" || hs == "+Infinity") return Math.POSITIVE_INFINITY;
		if (hs == "-Infinity") return Math.NEGATIVE_INFINITY;
		if (hs.length >= 2 && hs.charCodeAt(0) == 48) {
			var c1 = hs.charCodeAt(1) | 32;
			var rad = c1 == 120 ? 16 : (c1 == 111 ? 8 : (c1 == 98 ? 2 : 0));
			if (rad > 0) {
				if (hs.length == 2) return Math.NaN;
				var acc = 0.0;
				for (k in 2...hs.length) {
					var c = hs.charCodeAt(k);
					var d = c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 122 ? c - 87 : c >= 65 && c <= 90 ? c - 55 : 99;
					if (d >= rad) return Math.NaN;
					acc = acc * rad + d;
				}
				return acc;
			}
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
		if (n >= -128 && n < 4096) {
			var idx = n + 128;
			var cached = Mem.getPtr(smallIntStrs, idx * 8);
			if (!cached.isNull()) return cached;
			var s = Heap.internHx(Std.string(n));
			Mem.setPtr(smallIntStrs, idx * 8, s);
			return s;
		}
		var numLen = Heap.i32DigitLen(n);
		var s = Heap.allocStr(numLen);
		Heap.writeI32Ascii(s.add(Val.STR_DATA), 0, numLen, n);
		return s;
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
		if (Val.isSym(v)) { throwError("TypeError", "Cannot convert a Symbol value to a string"); return Heap.emptyStr; }
		if (Val.isBigInt(v)) return BigIntRt.toStrPtr(v);
		if (Val.isObj(v) || Val.isArr(v) || Val.isFn(v)) {
			var prim = toPrimitive(v, true);
			if (hasExc || prim == Val.EXC()) return Heap.emptyStr;
			return toStrPtr(prim);
		}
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
		// Fast paths for common string concatenations (str+str, str+int, int+str)
		if (Val.isStr(a)) {
			if (Val.isStr(b)) return Val.ofStr(Heap.concatStr(Val.asPtr(a), Val.asPtr(b)));
			if (Val.isInt(b)) {
				var r = Heap.concatStrInt(Val.asPtr(a), Val.asInt(b));
				return Val.ofStr(!r.isNull() ? r : Heap.concatStr(Val.asPtr(a), intToStrPtr(Val.asInt(b))));
			}
		} else if (Val.isStr(b) && Val.isInt(a)) {
			var r = Heap.concatIntStr(Val.asInt(a), Val.asPtr(b));
			return Val.ofStr(!r.isNull() ? r : Heap.concatStr(intToStrPtr(Val.asInt(a)), Val.asPtr(b)));
		}
		var pa = (Val.isObj(a) || Val.isArr(a) || Val.isFn(a)) ? toPrimitive(a, false) : a;
		if (hasExc || pa == Val.EXC()) return Val.EXC();
		var pb = (Val.isObj(b) || Val.isArr(b) || Val.isFn(b)) ? toPrimitive(b, false) : b;
		if (hasExc || pb == Val.EXC()) return Val.EXC();
		if (Val.isStr(pa) || Val.isStr(pb)) {
			var sa = toStrPtr(pa); if (hasExc) return Val.EXC();
			var sb = toStrPtr(pb); if (hasExc) return Val.EXC();
			return Val.ofStr(Heap.concatStr(sa, sb));
		}
		if (Val.isBigInt(pa) || Val.isBigInt(pb)) return numericBinary(IrOp.ADD_K, pa, pb);
		var fa = toNum(pa); if (hasExc) return Val.EXC();
		var fb = toNum(pb); if (hasExc) return Val.EXC();
		return Val.ofNum(fa + fb);
	}

	public static inline function subVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var d:I64 = (Val.asInt(a) : I64) - (Val.asInt(b) : I64);
			var d32 = d.toInt();
			if ((d32 : I64) == d) return Val.ofInt(d32);
			return Val.ofDbl((Val.asInt(a) : Float) - (Val.asInt(b) : Float));
		}
		if (Val.isNum(a) && Val.isNum(b)) return Val.ofNum(Val.toNumFast(a) - Val.toNumFast(b));
		return numericBinary(IrOp.SUB, a, b);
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
		return numericBinary(IrOp.MUL, a, b);
	}

	public static inline function divVals(a:I64, b:I64):I64 {
		if (Val.isNum(a) && Val.isNum(b)) return Val.ofNum(Val.toNumFast(a) / Val.toNumFast(b));
		return numericBinary(IrOp.DIV, a, b);
	}

	public static function modVals(a:I64, b:I64):I64 {
		if (Val.isInt(a) && Val.isInt(b)) {
			var ia = Val.asInt(a), ib = Val.asInt(b);
			if (ib != 0 && !(ia == -2147483647 - 1 && ib == -1)) {
				var r = ia % ib;
				if (r != 0 || ia >= 0) return Val.ofInt(r);
			}
		}
		if (!Val.isNum(a) || !Val.isNum(b)) return numericBinary(IrOp.MOD, a, b);
		return Val.ofNum(numMod(Val.toNumFast(a), Val.toNumFast(b)));
	}

	// Number::remainder (a % b). fmod's result is exact, so for integral operands below 2^53 it is the
	// integer remainder (truncating, the sign of the dividend), which a 64-bit divide gives without
	// fmod's bit-by-bit loop; a zero remainder takes the dividend's sign (0 * a, as fmod gives).
	public static inline function numMod(a:Float, b:Float):Float {
		var r = 0.0, exact = false;
		if (a > -9007199254740992.0 && a < 9007199254740992.0) {
			var x:I64 = cast a;
			var fx:Float = cast x;
			var d = b < 0 ? -b : b;
			if (fx == a && d >= 1.0 && d < 9007199254740992.0) {
				var y:I64 = cast d;
				var fy:Float = cast y;
				if (fy == d) {
					var q:Float = cast (x % y);
					r = q == 0 ? 0 * a : q;
					exact = true;
				}
			}
		}
		return exact ? r : a % b;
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
		// (two BigInts are equal by value: their cells are not shared)
		if (Val.isBigInt(a) && Val.isBigInt(b)) return BigIntRt.equals(a, b);
		return false;
	}

	public static function looseEq(a:I64, b:I64):Bool {
		if (strictEq(a, b)) return true;
		if (Val.isNullish(a) && Val.isNullish(b)) return true;
		if (Val.isNullish(a) || Val.isNullish(b)) return false;
		if (Val.isNum(a) && Val.isStr(b)) return Val.toNumFast(a) == strToNum(Val.asPtr(b));
		if (Val.isStr(a) && Val.isNum(b)) return strToNum(Val.asPtr(a)) == Val.toNumFast(b);
		// (a BigInt and a number or a string: compared as mathematical values)
		if (Val.isBigInt(a) && (Val.isNum(b) || Val.isStr(b))) return BigIntRt.compare(a, b) == 0;
		if (Val.isBigInt(b) && (Val.isNum(a) || Val.isStr(a))) return BigIntRt.compare(b, a) == 0;
		if (Val.isBool(a)) return looseEq(Val.ofInt(a == Val.TRUE() ? 1 : 0), b);
		if (Val.isBool(b)) return looseEq(a, Val.ofInt(b == Val.TRUE() ? 1 : 0));
		var aObj = Val.isObj(a) || Val.isArr(a) || Val.isFn(a);
		var bObj = Val.isObj(b) || Val.isArr(b) || Val.isFn(b);
		if (aObj && !bObj) {
			var pa = toPrimitive(a, false);
			if (hasExc || pa == Val.EXC()) return false;
			return looseEq(pa, b);
		}
		if (!aObj && bObj) {
			var pb = toPrimitive(b, false);
			if (hasExc || pb == Val.EXC()) return false;
			return looseEq(a, pb);
		}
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
		if (Val.isStr(a) && Val.isStr(b)) return strRel(a, b, op);
		var pa = (Val.isObj(a) || Val.isArr(a) || Val.isFn(a)) ? toPrimitive(a, false) : a;
		if (hasExc || pa == Val.EXC()) return false;
		var pb = (Val.isObj(b) || Val.isArr(b) || Val.isFn(b)) ? toPrimitive(b, false) : b;
		if (hasExc || pb == Val.EXC()) return false;
		if (Val.isStr(pa) && Val.isStr(pb)) return strRel(pa, pb, op);
		if (Val.isBigInt(pa) || Val.isBigInt(pb)) {
			// (IsLessThan with a BigInt: a string side as StringToBigInt, else ToNumeric; unordered is false)
			var c:Int;
			if (Val.isBigInt(pa)) {
				var other = Val.isStr(pb) ? pb : toNumericVal(pb);
				if (other == Val.EXC()) return false;
				c = BigIntRt.compare(pa, other);
			} else {
				var other = Val.isStr(pa) ? pa : toNumericVal(pa);
				if (other == Val.EXC()) return false;
				c = BigIntRt.compare(pb, other);
				if (c != BigNum.UNORDERED) c = -c;
			}
			if (c == BigNum.UNORDERED) return false;
			return switch op { case 0: c < 0; case 1: c <= 0; case 2: c > 0; case _: c >= 0; };
		}
		var fa = toNum(pa); if (hasExc) return false;
		var fb = toNum(pb); if (hasExc) return false;
		return switch op { case 0: fa < fb; case 1: fa <= fb; case 2: fa > fb; case _: fa >= fb; };
	}

	// a op b for two strings (op: 0 <, 1 <=, 2 >, 3 >=), by code units
	public static inline function strRel(a:I64, b:I64, op:Int):Bool {
		var c = Heap.strCmp(Val.asPtr(a), Val.asPtr(b));
		return switch op { case 0: c < 0; case 1: c <= 0; case 2: c > 0; case _: c >= 0; };
	}

	// ToNumeric (7.1.3): a number, or a BigInt (EXC on a throw)
	public static function toNumericVal(v:I64):I64 {
		if (Val.isNum(v) || Val.isBigInt(v)) return v;
		var p = Val.isObj(v) || Val.isArr(v) || Val.isFn(v) ? toPrimitive(v, false) : v;
		if (p == Val.EXC() || hasExc) return Val.EXC();
		if (Val.isBigInt(p)) return p;
		var f = toNum(p);
		return hasExc ? Val.EXC() : Val.ofNum(f);
	}

	static inline function floatToInt32(f:Float):Int {
		if (f != f || f == Math.POSITIVE_INFINITY || f == Math.NEGATIVE_INFINITY) return 0;
		var t = f < 0 ? Math.fceil(f) : Math.ffloor(f);
		var m = t % 4294967296.0;
		if (m < 0) m += 4294967296.0;
		if (m >= 2147483648.0) m -= 4294967296.0;
		return Std.int(m);
	}

	// a op b for any operands (op an IrOp: SUB, MUL, DIV, MOD, POW, BAND, BOR, BXOR, SHL, SAR, SHR; ADD as +;
	// ADD_K standing for the numeric + of two primitives that are not strings): ToNumeric on each, then the
	// Number or BigInt operation, a BigInt with a Number a TypeError. The interpreter's and the JIT's slow
	// paths for an operand that is not a number. EXC on a throw.
	public static function numericBinary(op:Int, a:I64, b:I64):I64 {
		if (op == IrOp.ADD) return addVals(a, b);
		var na = toNumericVal(a);
		if (na == Val.EXC()) return na;
		var nb = toNumericVal(b);
		if (nb == Val.EXC()) return nb;
		var ba = Val.isBigInt(na), bb = Val.isBigInt(nb);
		if (ba || bb) {
			if (!ba || !bb) return throwError("TypeError", "Cannot mix BigInt and other types, use explicit conversions");
			return BigIntRt.binary(op == IrOp.ADD_K ? IrOp.ADD : op, na, nb);
		}
		var fa = Val.toNumFast(na), fb = Val.toNumFast(nb);
		return switch op {
			case IrOp.ADD_K: Val.ofNum(fa + fb);
			case IrOp.SUB: Val.ofNum(fa - fb);
			case IrOp.MUL: Val.ofNum(fa * fb);
			case IrOp.DIV: Val.ofNum(fa / fb);
			case IrOp.MOD: Val.ofNum(numMod(fa, fb));
			case IrOp.POW: Val.ofNum(numberPow(fa, fb));
			case IrOp.BAND: Val.ofInt(floatToInt32(fa) & floatToInt32(fb));
			case IrOp.BOR: Val.ofInt(floatToInt32(fa) | floatToInt32(fb));
			case IrOp.BXOR: Val.ofInt(floatToInt32(fa) ^ floatToInt32(fb));
			case IrOp.SHL: Val.ofInt(floatToInt32(fa) << (floatToInt32(fb) & 31));
			case IrOp.SAR: Val.ofInt(floatToInt32(fa) >> (floatToInt32(fb) & 31));
			case IrOp.SHR:
				var u = ((floatToInt32(fa) : I64) & Val.LOW32()) >>> (floatToInt32(fb) & 31);
				u <= (0x7FFFFFFF : I64) ? Val.ofInt(u.toInt()) : Val.ofDbl((u.toInt() : Float) + 4294967296.0);
			case _: throwError("TypeError", "not a numeric operator");
		}
	}

	// op v for any operand (op an IrOp: NEG, BNOT, INC, DEC; TO_NUM as ToNumeric; POS as ToNumber, a BigInt a
	// TypeError). EXC on a throw.
	public static function numericUnary(op:Int, v:I64):I64 {
		if (op == IrOp.POS) {
			var f = toNum(v);
			return hasExc ? Val.EXC() : Val.ofNum(f);
		}
		var n = toNumericVal(v);
		if (n == Val.EXC()) return n;
		if (Val.isBigInt(n)) return op == IrOp.TO_NUM ? n : BigIntRt.unary(op, n);
		var f = Val.toNumFast(n);
		return switch op {
			case IrOp.NEG: Val.ofDbl(-f);
			case IrOp.BNOT: Val.ofInt(~floatToInt32(f));
			case IrOp.INC: Val.ofNum(f + 1.0);
			case IrOp.DEC: Val.ofNum(f - 1.0);
			case _: n;
		}
	}

	public static function typeofVal(v:I64):I64 {
		if (Val.isNum(v)) return Val.ofStr(sNumber);
		if (Val.isStr(v)) return Val.ofStr(sString);
		if (v == Val.UNDEF()) return Val.ofStr(sUndefined);
		if (v == Val.TRUE() || v == Val.FALSE()) return Val.ofStr(sBoolean);
		if (Val.isFn(v)) return Val.ofStr(sFunction);
		if (Val.isSym(v)) return Val.ofStr(sSymbol);
		if (Val.isBigInt(v)) return Val.ofStr(Heap.internHx("bigint"));
		return Val.ofStr(sObject);
	}

	// HasProperty (ECMA-262 7.3.12): own or inherited, through proxies' has traps; then, as inOp had it, a host
	// object's own items and named properties (asked last, and only of the object itself: a prototype's
	// accessors are not run for it)
	public static function hasProperty(obj:I64, key:I64):Bool {
		var cur = obj;
		var ks = Ptr.nil();
		while (true) {
			if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(cur)) return ProxyRt.trapHas(cur, key);
			if (Val.isArr(cur) && Val.isInt(key) && Heap.arrHasOwn(Val.asPtr(cur), Val.asInt(key))) return true;
			if (ks.isNull()) { ks = toPropKey(key); if (hasExc) return false; }
			if (Val.isObj(cur)) {
				// (an ordinary object, as inOp walked them)
				if (objGetOwn(Val.asPtr(cur), ks) != Val.HOLE()) return true;
				cur = Mem.getI64(Val.asPtr(cur), Val.OBJ_PROTO);
				if (!Val.isObj(cur) && !Val.isArr(cur) && !Val.isFn(cur)) break;
				continue;
			}
			if (hasOwnProp(cur, ks)) return true;
			if (hasExc) return false;
			cur = getPrototypeOf(cur);
			if (hasExc) return false;
			if (!Val.isObj(cur) && !Val.isArr(cur) && !Val.isFn(cur)) break;
		}
		if (Val.isObj(obj) && (Mem.getU16(Val.asPtr(obj), -2) & 1) != 0) {
			var h = Host.getHostObj(obj);
			if (h != null) {
				// (an item is there where the host gives one: its hook answers undefined past the end)
				if (Val.isInt(key) && Host.onIndexedGet != null) {
					var item = Host.onIndexedGet(h, Val.asInt(key));
					if (item != Val.HOLE() && item != Val.UNDEF()) return true;
				}
				if (hasExc) return false;
				if (Host.onNamedGet != null && !Heap.isSymPtr(ks) && Host.onNamedGet(h, Heap.toHx(ks)) != Val.HOLE()) return true;
			}
		}
		return false;
	}

	// the in operator (ECMA-262 13.10.1): HasProperty on an object; a primitive is a TypeError
	public static function inOp(key:I64, obj:I64):Bool {
		if (!Val.isObj(obj) && !Val.isArr(obj) && !Val.isFn(obj)) {
			// (before ToPropertyKey: nothing of the key's is run for the message)
			inline function show(v:I64):String
				return Val.isStr(v) ? Heap.toHx(Val.asPtr(v)) : Val.isNum(v) || Val.isBool(v) || v == Val.UNDEF() || v == Val.NULL() ? Heap.toHx(toStrPtr(v)) : "a value";
			throwError("TypeError", "Cannot use 'in' operator to search for '" + show(key) + "' in " + show(obj));
			return false;
		}
		return hasProperty(obj, key);
	}

	// InstanceofOperator (ECMA-262 13.10.2) and OrdinaryHasInstance (7.3.21). Throws (hasExc) on a TypeError.
	// Bound functions do not exist in this runtime yet, so OrdinaryHasInstance has no bound-target step.
	public static function instanceofOp(v:I64, ctor:I64):Bool {
		if (!Val.isObj(ctor) && !Val.isArr(ctor) && !Val.isFn(ctor)) {
			throwError("TypeError", "Right-hand side of 'instanceof' is not an object");
			return false;
		}
		// GetMethod(target, @@hasInstance): Function.prototype's is the ordinary one and cannot change, so only a
		// key some object was given, or a proxy, can make a difference
		if (Heap.hasInstanceSeen || ProxyRt.hasAnyProxy) {
			var h = getProp(ctor, symHasInstance);
			if (hasExc) return false;
			if (h != Val.UNDEF() && h != Val.NULL()) {
				if (!Val.isFn(h)) {
					throwError("TypeError", "Symbol.hasInstance is not a function");
					return false;
				}
				var arg = Mem.stack(8);
				Mem.setI64(arg, 0, v);
				var r = callJsFn(h, ctor, arg, 1);
				if (r == Val.EXC() || hasExc) return false;
				return truthy(r);
			}
		}
		if (!Val.isFn(ctor)) {
			throwError("TypeError", "Right-hand side of 'instanceof' is not callable");
			return false;
		}
		if (!Val.isObj(v) && !Val.isArr(v) && !Val.isFn(v)) return false;
		var targetProto = fnGetCtorProto(Val.asPtr(ctor));
		if (!Val.isObj(targetProto) && !Val.isArr(targetProto) && !Val.isFn(targetProto)) {
			throwError("TypeError", "Function has non-object prototype in instanceof check");
			return false;
		}
		var plain = !ProxyRt.hasAnyProxy; // without proxies, an object's prototype is its OBJ_PROTO
		var cur = plain && Val.isObj(v) ? Mem.getI64(Val.asPtr(v), Val.OBJ_PROTO) : getPrototypeOf(v);
		while (true) {
			if (cur == targetProto) return true;
			if (plain && Val.isObj(cur)) {
				cur = Mem.getI64(Val.asPtr(cur), Val.OBJ_PROTO);
				continue;
			}
			if (cur == Val.NULL() || hasExc) return false;
			cur = getPrototypeOf(cur);
		}
	}

	// ---- ArrayBuffer & DataView Helpers ----

	public static function makeArrayBuffer(byteLen:Int):I64 {
		var o = Heap.newObj(abProto);
		var backing = Heap.newArr(byteLen, byteLen, Val.ELEM_U8, arrProto);
		objSetOwn(o, symIterState, Val.ofArr(backing));
		objSetOwn(o, sByteLength, Val.ofInt(byteLen));
		return Val.ofObj(o);
	}

	static function abBackingArr(abVal:I64):Ptr {
		if (!Val.isObj(abVal)) return Ptr.nil();
		var o = Val.asPtr(abVal);
		if (Mem.getI64(o, Val.OBJ_PROTO) != abProto) return Ptr.nil();
		var b = objGetOwn(o, symIterState);
		return Val.isArr(b) ? Val.asPtr(b) : Ptr.nil();
	}

	static function ensureArrBuffer(a:Ptr):I64 {
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0) {
			return Mem.getI64(a, Val.ARR_BUF);
		}
		var byteLen = Mem.getI32(a, Val.ARR_LEN) * Heap.elemSize(Mem.getI32(a, Val.ARR_KIND));
		var o = Heap.newObj(abProto);
		// Transfer ownership of a's ARR_DATA buffer to a backing U8 Arr inside ArrayBuffer!
		var backing = Heap.allocGc(Val.ARR_SIZE, Val.GC_ARR);
		Mem.setI32(backing, Val.ARR_LEN, byteLen);
		Mem.setI32(backing, Val.ARR_CAP, byteLen);
		Mem.setI32(backing, Val.ARR_KIND, Val.ELEM_U8);
		Mem.setI32(backing, Val.ARR_FLAGS, 1);
		Mem.setPtr(backing, Val.ARR_DATA, Mem.getPtr(a, Val.ARR_DATA));
		Mem.setI64(backing, Val.ARR_PROTO, arrProto);
		Mem.setPtr(backing, Val.ARR_PROPS, Ptr.nil());
		if (byteLen > 0) Heap.markSlabHasExt(backing);
		objSetOwn(o, symIterState, Val.ofArr(backing));
		objSetOwn(o, sByteLength, Val.ofInt(byteLen));
		var abVal = Val.ofObj(o);
		Mem.setI32(a, Val.ARR_FLAGS, Mem.getI32(a, Val.ARR_FLAGS) | Val.ARR_FLAG_SHARED);
		Mem.setI64(a, Val.ARR_BUF, abVal);
		Mem.setI32(a, Val.ARR_BYTE_OFF, 0);
		Mem.setI32(a, Val.ARR_BYTE_LEN, byteLen);
		Heap.writeBarrierVal(a, abVal);
		return abVal;
	}

	static function dvDataPtr(dvVal:I64, byteOff:Int, size:Int):Ptr {
		if (!Val.isObj(dvVal)) { throwError("TypeError", "Method DataView.prototype called on incompatible receiver"); return Ptr.nil(); }
		var o = Val.asPtr(dvVal);
		if (Mem.getI64(o, Val.OBJ_PROTO) != dvProto) { throwError("TypeError", "Method DataView.prototype called on incompatible receiver"); return Ptr.nil(); }
		var abVal = objGetOwn(o, sBuffer);
		var ba = abBackingArr(abVal);
		if (ba.isNull()) { throwError("TypeError", "Invalid DataView buffer"); return Ptr.nil(); }
		var vOff = Val.asInt(objGetOwn(o, sByteOffset));
		var vLen = Val.asInt(objGetOwn(o, sByteLength));
		if (byteOff < 0 || byteOff + size > vLen) { throwError("RangeError", "Offset is outside the bounds of the DataView"); return Ptr.nil(); }
		return Mem.getPtr(ba, Val.ARR_DATA).add(vOff + byteOff);
	}

	// ---- SameValueZero, Map/Set Storage, & ES6 Iterator Protocol ----

	// Number::exponentiate (ECMA-262 6.1.6.1.3): C's pow, but for where the two differ: a NaN exponent is NaN, and
	// so is ±1 to ±Infinity (pow gives 1 for both)
	public static function numberPow(base:Float, exponent:Float):Float {
		if (exponent != exponent) return Math.NaN;
		if ((base == 1 || base == -1) && (exponent == Math.POSITIVE_INFINITY || exponent == Math.NEGATIVE_INFINITY)) return Math.NaN;
		return Math.pow(base, exponent);
	}

	// SameValue (ECMA-262 7.2.10): NaN is NaN, +0 is not -0
	public static function sameValue(a:I64, b:I64):Bool {
		if (Val.isNum(a) && Val.isNum(b)) {
			var fa:Float = Val.isInt(a) ? Val.asInt(a) : Val.asDbl(a);
			var fb:Float = Val.isInt(b) ? Val.asInt(b) : Val.asDbl(b);
			if (fa != fa && fb != fb) return true;
			if (fa == 0.0 && fb == 0.0) {
				var ba = Val.isDbl(a) ? Mem.f64Bits(fa) : (0 : I64);
				var bb = Val.isDbl(b) ? Mem.f64Bits(fb) : (0 : I64);
				return (ba < (0 : I64)) == (bb < (0 : I64));
			}
			return fa == fb;
		}
		return strictEq(a, b);
	}

	public static inline function sameValueZero(a:I64, b:I64):Bool {
		if (strictEq(a, b)) return true;
		return Val.isDbl(a) && Val.isDbl(b) && Val.asDbl(a) != Val.asDbl(a) && Val.asDbl(b) != Val.asDbl(b);
	}

	static function mapFindIdx(ka:Ptr, key:I64):Int {
		var n = Mem.getI32(ka, Val.ARR_LEN);
		var d = Mem.getPtr(ka, Val.ARR_DATA);
		var hole = Val.HOLE();
		for (i in 0...n) {
			var k = Mem.getI64(d, i * 8);
			if (k != hole && sameValueZero(k, key)) return i;
		}
		return -1;
	}

	static function makeMapState():Ptr {
		// [0]=size(int), [1]=keysArr(ELEM_VAL), [2]=valsArr(ELEM_VAL)
		// The arrays first: an allocation can collect, and a state promoted by it would not remember
		// a young array stored into it afterwards without a barrier.
		var ka = Val.ofArr(Heap.newArr(0, 8, Val.ELEM_VAL, arrProto));
		var va = Val.ofArr(Heap.newArr(0, 8, Val.ELEM_VAL, arrProto));
		var st = Heap.newArr(3, 3, Val.ELEM_VAL, arrProto);
		var sd = Mem.getPtr(st, Val.ARR_DATA);
		Mem.setI64(sd, 0, Val.ofInt(0));
		Mem.setI64(sd, 8, ka);
		Heap.writeBarrierVal(st, ka);
		Mem.setI64(sd, 16, va);
		Heap.writeBarrierVal(st, va);
		return st;
	}

	static function makeIterObj(src:I64, mode:Int):I64 {
		var o = Heap.newObj(iterProto);
		var it = Heap.newIter(src, Val.UNDEF(), mode);
		objSetOwn(o, symIterState, Val.ofCell(it));
		return Val.ofObj(o);
	}

	static function strNextCodePoint(s:Ptr, idx:Int, it:Ptr):I64 {
		var n = Heap.strLen(s);
		if (idx >= n) return Val.HOLE();
		var c0 = Heap.strCodeAt(s, idx);
		if (c0 >= 0xD800 && c0 <= 0xDBFF && idx + 1 < n) {
			var c1 = Heap.strCodeAt(s, idx + 1);
			if (c1 >= 0xDC00 && c1 <= 0xDFFF) {
				Mem.setI32(it, 16, idx + 2);
				var ns = Heap.allocStrU16(2);
				Mem.setI16(ns, Val.STR_DATA, c0);
				Mem.setI16(ns, Val.STR_DATA + 2, c1);
				return Val.ofStr(ns);
			}
		}
		Mem.setI32(it, 16, idx + 1);
		return Val.ofStr(Heap.strCharStr(s, idx));
	}

	public static function builtinIterNext(it:Ptr):I64 {
		var src = Mem.getI64(it, 0);
		var idx = Mem.getI32(it, 16);
		var mode = Mem.getI32(it, 20);
		if (mode <= 2) {
			if (!Val.isArr(src)) return Val.HOLE();
			var arr = Val.asPtr(src);
			if (idx >= Mem.getI32(arr, Val.ARR_LEN)) return Val.HOLE();
			Mem.setI32(it, 16, idx + 1);
			if (mode == 0) return Heap.arrGet(arr, idx);
			if (mode == 1) return Val.ofInt(idx);
			var pair = Heap.newArr(2, 2, Val.ELEM_VAL, arrProto);
			var pd = Mem.getPtr(pair, Val.ARR_DATA);
			Mem.setI64(pd, 0, Val.ofInt(idx));
			Mem.setI64(pd, 8, Heap.arrGet(arr, idx));
			return Val.ofArr(pair);
		}
		if (mode == 3) {
			return Val.isStr(src) ? strNextCodePoint(Val.asPtr(src), idx, it) : Val.HOLE();
		}
		// Map (4=entries, 5=keys, 6=values) & Set (7=values, 8=entries)
		if (Val.isObj(src)) {
			var st = objGetOwn(Val.asPtr(src), symIterState);
			if (!Val.isArr(st)) return Val.HOLE();
			var sa = Val.asPtr(st);
			var ka = Val.asPtr(Heap.arrGet(sa, 1));
			var len = Mem.getI32(ka, Val.ARR_LEN);
			var kd = Mem.getPtr(ka, Val.ARR_DATA);
			var hole = Val.HOLE();
			while (idx < len && Mem.getI64(kd, idx * 8) == hole) idx++;
			if (idx >= len) { Mem.setI32(it, 16, len); return Val.HOLE(); }
			Mem.setI32(it, 16, idx + 1);
			var k = Mem.getI64(kd, idx * 8);
			if (mode == 5 || mode == 7) return k;
			var va = Val.asPtr(Heap.arrGet(sa, 2));
			var v = mode == 8 ? k : Mem.getI64(Mem.getPtr(va, Val.ARR_DATA), idx * 8);
			if (mode == 6) return v;
			var pair = Heap.newArr(2, 2, Val.ELEM_VAL, arrProto);
			var pd = Mem.getPtr(pair, Val.ARR_DATA);
			Mem.setI64(pd, 0, k);
			Mem.setI64(pd, 8, v);
			return Val.ofArr(pair);
		}
		return Val.HOLE();
	}

	public static function forOfStart(src:I64):I64 {
		if (Val.isArr(src) && Mem.getI32(Val.asPtr(src), Val.ARR_FLAGS) == 0) {
			return Val.ofCell(Heap.newIter(src, Val.UNDEF(), 0));
		}
		if (Val.isStr(src)) {
			return Val.ofCell(Heap.newIter(src, Val.UNDEF(), 3));
		}
		if (src == Val.UNDEF() || src == Val.NULL()) {
			return throwError("TypeError", (src == Val.NULL() ? "null" : "undefined") + " is not iterable");
		}
		var symFn = getProp(src, symIterator);
		if (hasExc) return Val.EXC();
		if (!Val.isFn(symFn)) return throwError("TypeError", "object is not iterable");
		var iterObj = callJsFn(symFn, src, Ptr.nil(), 0);
		if (iterObj == Val.EXC() || hasExc) return Val.EXC();
		if (!Val.isObj(iterObj) && !Val.isArr(iterObj) && !Val.isFn(iterObj)) {
			return throwError("TypeError", "Iterator result is not an object");
		}
		var nextFn = getProp(iterObj, sNext);
		if (hasExc) return Val.EXC();
		if (!Val.isFn(nextFn)) return throwError("TypeError", "Iterator .next is not a function");
		return Val.ofCell(Heap.newIter(iterObj, nextFn, 9));
	}

	public static function forOfNext(itVal:I64):I64 {
		var it = Val.asPtr(itVal);
		var nextFn = Mem.getI64(it, 8);
		if (Val.isFn(nextFn)) {
			var iterObj = Mem.getI64(it, 0);
			var res = callJsFn(nextFn, iterObj, Ptr.nil(), 0);
			if (res == Val.EXC() || hasExc) return Val.EXC();
			if (!Val.isObj(res) && !Val.isArr(res) && !Val.isFn(res)) {
				return throwError("TypeError", "Iterator result is not an object");
			}
			var doneVal = getProp(res, sDone);
			if (hasExc) return Val.EXC();
			if (truthy(doneVal)) {
				Mem.setI32(it, 24, 1); // mark exhausted so iteratorClose is a no-op
				return Val.HOLE();
			}
			var v = getProp(res, sValue);
			return hasExc ? Val.EXC() : v;
		}
		return builtinIterNext(it);
	}

	// IteratorClose with a normal completion, on an iterator object: its return method's result must be an object
	public static function iteratorCloseObj(iterObj:I64):Void {
		var retFn = getProp(iterObj, sReturn);
		if (hasExc || retFn == Val.UNDEF() || retFn == Val.NULL()) return;
		if (!Val.isFn(retFn)) { throwError("TypeError", "Iterator .return is not a function"); return; }
		var r = callJsFn(retFn, iterObj, Ptr.nil(), 0);
		if (r == Val.EXC() || hasExc) return;
		if (!Val.isObj(r) && !Val.isArr(r) && !Val.isFn(r)) throwError("TypeError", "Iterator result is not an object");
	}

	public static function iteratorClose(itVal:I64):I64 {
		if (!Val.isCell(itVal)) return Val.UNDEF();
		var it = Val.asPtr(itVal);
		if (Mem.getI32(it, 24) != 0) return Val.UNDEF(); // already exhausted
		var nextFn = Mem.getI64(it, 8);
		if (!Val.isFn(nextFn)) return Val.UNDEF();
		Mem.setI32(it, 24, 1);
		var iterObj = Mem.getI64(it, 0);
		var retFn = getProp(iterObj, sReturn);
		if (hasExc) return Val.EXC();
		if (retFn == Val.UNDEF() || retFn == Val.NULL()) return Val.UNDEF();
		if (!Val.isFn(retFn)) return throwError("TypeError", "Iterator .return is not a function");
		var r = callJsFn(retFn, iterObj, Ptr.nil(), 0);
		return (r == Val.EXC() || hasExc) ? Val.EXC() : Val.UNDEF();
	}

	public static function appendArr(dst:I64, src:I64):I64 {
		if (!Val.isArr(dst)) return Val.ofInt(0);
		var da = Val.asPtr(dst);
		if (Val.isArr(src) && Mem.getI32(Val.asPtr(src), Val.ARR_FLAGS) == 0) {
			var sa = Val.asPtr(src);
			var n = Mem.getI32(sa, Val.ARR_LEN);
			for (i in 0...n) Heap.arrPush(da, Heap.arrGet(sa, i));
			return Val.ofInt(Mem.getI32(da, Val.ARR_LEN));
		}
		var itVal = forOfStart(src);
		if (itVal == Val.EXC() || hasExc) return Val.EXC();
		while (true) {
			var v = forOfNext(itVal);
			if (v == Val.EXC() || hasExc) return Val.EXC();
			if (v == Val.HOLE()) break;
			Heap.arrPush(da, v);
		}
		return Val.ofInt(Mem.getI32(da, Val.ARR_LEN));
	}

	// ---- for..in with Shape.enumCache ----

	// ECMA-262 OrdinaryOwnPropertyKeys order: ascending array indices first, then string keys in insertion order
	static function orderKeys(raw:Array<Ptr>, objPtr:Ptr, skipNonEnum:Bool):Ptr {
		var idxs:Array<{n:Int, k:Ptr}> = [];
		var strs:Array<Ptr> = [];
		for (k in raw) {
			if (Heap.isSymPtr(k)) continue;
			if (skipNonEnum && isNonEnum(objPtr, k)) continue;
			var idx = parseArrayIdx(k);
			if (idx >= 0) idxs.push({n: idx, k: k});
			else strs.push(k);
		}
		if (idxs.length > 1) idxs.sort((a, b) -> a.n - b.n);
		var total = idxs.length + strs.length;
		var arr = Heap.newArr(total, total, Val.ELEM_VAL, arrProto);
		var data = Mem.getPtr(arr, Val.ARR_DATA);
		var pos = 0;
		for (it in idxs) Mem.setI64(data, (pos++) * 8, Val.ofStr(it.k));
		for (k in strs) Mem.setI64(data, (pos++) * 8, Val.ofStr(k));
		return arr;
	}

	static function getShapeEnumCache(o:Ptr, sid:Int):Ptr {
		var cached = shapeForInKeys.get(sid);
		if (cached != null) return cached;
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		var cnt = Mem.getI32(sh, Val.SH_COUNT);
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		var raw = new Array<Ptr>();
		raw.resize(cnt);
		var cur = sh;
		var pos = cnt - 1;
		while (pos >= 0 && !cur.isNull()) {
			// (a key the shape added not enumerable: not listed)
			raw[pos] = (Mem.getU8(cur, Val.SH_ATTRS) & Val.A_HIDDEN) != 0 ? Ptr.nil() : Mem.getPtr(cur, Val.SH_KEY);
			cur = Mem.getPtr(cur, Val.SH_PARENT);
			pos--;
		}
		var idxs:Array<{n:Int, k:Ptr, sl:Int}> = [];
		var strs:Array<{k:Ptr, sl:Int}> = [];
		for (sl in 0...cnt) {
			var k = raw[sl];
			if (k.isNull() || Heap.isSymPtr(k)) continue;
			var esl = Val.encodeSlot(sl, inlN);
			var idx = parseArrayIdx(k);
			if (idx >= 0) idxs.push({n: idx, k: k, sl: esl});
			else strs.push({k: k, sl: esl});
		}
		if (idxs.length > 1) idxs.sort((a, b) -> a.n - b.n);
		var total = idxs.length + strs.length;
		var arr = Heap.newArr(total, total, Val.ELEM_VAL, arrProto);
		var data = Mem.getPtr(arr, Val.ARR_DATA);
		var slots = new Array<Int>();
		slots.resize(total);
		var p = 0;
		for (it in idxs) { Mem.setI64(data, p * 8, Val.ofStr(it.k)); slots[p++] = it.sl; }
		for (it in strs) { Mem.setI64(data, p * 8, Val.ofStr(it.k)); slots[p++] = it.sl; }
		shapeForInKeys.set(sid, arr);
		shapeOwnSlots.set(sid, slots);
		return arr;
	}

	// a proxy's ownKeys, its strings or its symbols (GetOwnPropertyKeys)
	static function proxyKeysOf(proxy:I64, symbols:Bool):Ptr {
		var all = ProxyRt.trapOwnKeys(proxy);
		var out = Heap.newArr(0, 4, Val.ELEM_VAL, arrProto);
		if (hasExc || all.isNull()) return out;
		for (i in 0...Mem.getI32(all, Val.ARR_LEN)) {
			var k = Heap.arrGet(all, i);
			if (Val.isSym(k) == symbols) Heap.arrPush(out, k);
		}
		return out;
	}

	public static function getOwnSymsArr(v:I64):Ptr {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(v)) return proxyKeysOf(v, true);
		var syms:Array<Ptr> = [];
		var o = Ptr.nil();
		if (Val.isObj(v)) o = Val.asPtr(v);
		else if (Val.isArr(v)) o = Mem.getPtr(Val.asPtr(v), Val.ARR_PROPS);
		else if (Val.isFn(v)) o = Mem.getPtr(Val.asPtr(v), Val.FN_PROPS);
		if (!o.isNull()) {
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0) {
				var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
				var cnt = Mem.getI32(sh, Val.SH_COUNT);
				var raw = new Array<Ptr>();
				raw.resize(cnt);
				var cur = sh;
				var pos = cnt - 1;
				while (!cur.isNull() && pos >= 0) {
					var k = Mem.getPtr(cur, Val.SH_KEY);
					if (!k.isNull()) raw[pos--] = k;
					cur = Mem.getPtr(cur, Val.SH_PARENT);
				}
				for (k in raw) if (!k.isNull() && Heap.isSymPtr(k) && (Mem.getI32(k, Val.STR_FLAGS) & Val.STR_FLAG_PRIVATE) == 0) syms.push(k);
			} else {
				var d = Mem.getPtr(o, Val.OBJ_SHAPE);
				var oc = Mem.getI32(d, Val.DICT_OCOUNT);
				var ord = Mem.getPtr(d, Val.DICT_ORDER);
				for (i in 0...oc) {
					var k = Mem.getPtr(ord, i * 8);
					if (Heap.isSymPtr(k) && (Mem.getI32(k, Val.STR_FLAGS) & Val.STR_FLAG_PRIVATE) == 0 && Heap.dictGet(d, k) != Val.HOLE()) syms.push(k);
				}
			}
		}
		var n = syms.length;
		var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
		var dd = Mem.getPtr(out, Val.ARR_DATA);
		for (i in 0...n) Mem.setI64(dd, i * 8, Val.ofSym(syms[i]));
		return out;
	}

	// a proxy's EnumerableOwnProperties keys (7.3.23): its ownKeys' strings whose getOwnPropertyDescriptor is
	// enumerable, each asked in turn
	static function enumerableOwnKeys(proxy:I64):Ptr {
		var all = ProxyRt.trapOwnKeys(proxy);
		var out = Heap.newArr(0, 4, Val.ELEM_VAL, arrProto);
		if (hasExc || all.isNull()) return out;
		for (i in 0...Mem.getI32(all, Val.ARR_LEN)) {
			var k = Heap.arrGet(all, i);
			if (!Val.isStr(k)) continue;
			var d = ProxyRt.trapGetOwnPropDesc(proxy, Val.asPtr(k));
			if (hasExc) return out;
			if (d == Val.UNDEF()) continue;
			var e = getProp(d, Heap.internHx("enumerable"));
			if (hasExc) return out;
			if (truthy(e)) Heap.arrPush(out, k);
		}
		return out;
	}

	public static function getOwnKeysArr(v:I64, includeNonEnum:Bool = false):Ptr {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(v)) return ProxyRt.trapOwnKeys(v);
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0 && !includeNonEnum && (Mem.getU16(o, -2) & (1 | RegExpRt.OBJ_FLAG_REGEXP)) == 0) {
				return getShapeEnumCache(o, sid);
			}
			var raw:Array<Ptr> = [];
			if (sid != 0) {
				var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
				var cnt = Mem.getI32(sh, Val.SH_COUNT);
				raw.resize(cnt);
				var cur = sh;
				var pos = cnt - 1;
				while (!cur.isNull() && pos >= 0) {
					var k = Mem.getPtr(cur, Val.SH_KEY);
					if (!k.isNull()) raw[pos--] = k;
					cur = Mem.getPtr(cur, Val.SH_PARENT);
				}
			} else {
				if (Heap.objHasElems(o)) {
					var ecap = Mem.getI32(o, Val.OBJ_CAP);
					var el = Mem.getPtr(o, Val.OBJ_OVERFLOW);
					var hole = Val.HOLE();
					for (i in 0...ecap) {
						if (Mem.getI64(el, i * 8) != hole) raw.push(Heap.internHx(Std.string(i)));
					}
				}
				if (o == globalPtr) {
					// (the slots' names in slot order: the order names were first seen, not always that of creation)
					for (g in 0...Ir.globalNames.length) {
						if (Mem.getI64(Ir.globals, g * 8) == Val.HOLE() && (Ir.globalSpecial[g] & Ir.GLOB_ACCESSOR) == 0) continue;
						var k = Ir.globalStrs[g];
						if (globalSlotOf(k) == g) raw.push(k);
					}
				}
				var d = Mem.getPtr(o, Val.OBJ_SHAPE);
				var oc = Mem.getI32(d, Val.DICT_OCOUNT);
				var ord = Mem.getPtr(d, Val.DICT_ORDER);
				for (i in 0...oc) {
					var k = Mem.getPtr(ord, i * 8);
					if (Heap.dictGet(d, k) != Val.HOLE()) raw.push(k);
				}
			}
			return orderKeys(raw, o, !includeNonEnum);
		}
		if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			var n = Mem.getI32(a, Val.ARR_LEN);
			var out = Heap.newArr(0, n, Val.ELEM_VAL, arrProto);
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			// (with slow elements, an element with attributes of its own is in the properties object, in index order)
			var slow = !pr.isNull() && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0 && Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8;
			for (i in 0...n) {
				if (Heap.arrHasOwn(a, i)) Heap.arrPush(out, Val.ofStr(intToStrPtr(i)));
				else if (slow) {
					var k = arrElemKey(i);
					if (objGetOwnRaw(pr, k) != Val.HOLE() && (includeNonEnum || (ownAttrs(pr, k) & Val.A_HIDDEN) == 0)) Heap.arrPush(out, Val.ofStr(k));
				}
			}
			if (includeNonEnum && Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8) Heap.arrPush(out, Val.ofStr(sLength));
			if (!pr.isNull()) {
				var pk = getOwnKeysArr(Val.ofObj(pr), includeNonEnum);
				var pn = Mem.getI32(pk, Val.ARR_LEN);
				var pd = Mem.getPtr(pk, Val.ARR_DATA);
				for (i in 0...pn) {
					var kv = Mem.getI64(pd, i * 8);
					if (!slow || parseArrayIdx(Val.asPtr(kv)) < 0) Heap.arrPush(out, kv);
				}
			}
			return out;
		}
		if (Val.isStr(v)) {
			var s = Val.asPtr(v);
			var n = Heap.strLen(s);
			var arr = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
			var data = Mem.getPtr(arr, Val.ARR_DATA);
			for (i in 0...n) { var sv = Val.ofStr(intToStrPtr(i)); Mem.setI64(data, i * 8, sv); Heap.writeBarrierVal(arr, sv); }
			return arr;
		}
		if (Val.isFn(v)) {
			var f = Val.asPtr(v);
			var pr = Mem.getPtr(f, Val.FN_PROPS);
			var own = !pr.isNull() ? getOwnKeysArr(Val.ofObj(pr), includeNonEnum) : Heap.newArr(0, 0, Val.ELEM_VAL, arrProto);
			// (the virtual length and name first, as a function is made with them, then its prototype; not enumerable)
			var hasProto = fnHasProtoProp(f);
			if (!includeNonEnum || !fnVirtual(f, sLength) && !fnVirtual(f, sName) && !hasProto) return own;
			var out = Heap.newArr(0, 3 + Mem.getI32(own, Val.ARR_LEN), Val.ELEM_VAL, arrProto);
			if (fnVirtual(f, sLength)) Heap.arrPush(out, Val.ofStr(sLength));
			if (fnVirtual(f, sName)) Heap.arrPush(out, Val.ofStr(sName));
			if (hasProto) Heap.arrPush(out, Val.ofStr(sPrototype));
			for (i in 0...Mem.getI32(own, Val.ARR_LEN)) Heap.arrPush(out, Heap.arrGet(own, i));
			return out;
		}
		return Heap.newArr(0, 0, Val.ELEM_VAL, arrProto);
	}

	public static function hasOwnProp(o:I64, k:Ptr):Bool {
		if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(o)) {
			var d = ProxyRt.trapGetOwnPropDesc(o, k);
			return d != Val.UNDEF() && d != Val.EXC();
		}
		if (Val.isObj(o)) return objGetOwn(Val.asPtr(o), k) != Val.HOLE();
		if (Val.isArr(o)) {
			var a = Val.asPtr(o);
			if (k == sLength) return true;
			var idx = parseArrayIdx(k);
			if (idx >= 0 && Heap.arrHasOwn(a, idx)) return true;
			// (an element with attributes of its own is in the properties object)
			var pr = Mem.getPtr(a, Val.ARR_PROPS);
			return !pr.isNull() && objGetOwn(pr, k) != Val.HOLE();
		}
		if (Val.isStr(o)) {
			if (k == sLength) return true;
			var idx = parseArrayIdx(k);
			return idx >= 0 && idx < Heap.strLen(Val.asPtr(o));
		}
		if (Val.isFn(o)) {
			var f = Val.asPtr(o);
			if (k == sPrototype && fnHasProtoProp(f)) return true;
			if (fnVirtual(f, k)) return true;
			var pr = Mem.getPtr(f, Val.FN_PROPS);
			return !pr.isNull() && objGetOwn(pr, k) != Val.HOLE();
		}
		return false;
	}

	// ForIn iterator: walks own + prototype chain enumerable keys (deduplicated)
	public static function forInStart(v:I64):I64 {
		// O(1) shape-cached fast path for plain shaped objects whose prototype is Object.prototype!
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (sid != 0 && Mem.getI64(o, Val.OBJ_PROTO) == objProto && (Mem.getU16(o, -2) & 1) == 0) {
				if (objProtoEnumEpoch != Heap.protoEpoch) {
					objProtoEnumEpoch = Heap.protoEpoch;
					var pk = getOwnKeysArr(objProto, false);
					objProtoHasEnum = Mem.getI32(pk, Val.ARR_LEN) > 0;
				}
				if (!objProtoHasEnum) {
					var cached = getShapeEnumCache(o, sid);
					return Val.ofCell(Heap.newIter(Val.ofArr(cached), v, Mem.getI32(cached, Val.ARR_LEN), sid));
				}
			}
		}
		var out = Heap.newArr(0, 8, Val.ELEM_VAL, arrProto);
		if (v != Val.NULL() && v != Val.UNDEF()) {
			var seen = new Map<String, Bool>();
			var cur = v;
			var depth = 0;
			while (depth < 64 && (Val.isObj(cur) || Val.isArr(cur) || Val.isStr(cur) || Val.isFn(cur))) {
				var ks = getOwnKeysArr(cur, false);
				var kn = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				for (i in 0...kn) {
					var kv = Mem.getI64(kd, i * 8);
					var hs = Heap.toHx(Val.asPtr(kv));
					if (!seen.exists(hs)) {
						seen.set(hs, true);
						Heap.arrPush(out, kv);
					}
				}
				if (Val.isObj(cur)) cur = Mem.getI64(Val.asPtr(cur), Val.OBJ_PROTO);
				else if (Val.isArr(cur)) cur = Mem.getI64(Val.asPtr(cur), Val.ARR_PROTO);
				else if (Val.isFn(cur)) cur = fnProtoOf(Val.asPtr(cur));
				else break;
				depth++;
			}
		}
		var it = Heap.newIter(Val.ofArr(out), v, Mem.getI32(out, Val.ARR_LEN));
		return Val.ofCell(it);
	}

	static function forInKeyStillExists(target:I64, keyPtr:Ptr):Bool {
		if (Val.isArr(target)) {
			var a = Val.asPtr(target);
			var idx = parseArrayIdx(keyPtr);
			if (idx >= 0) return idx < Mem.getI32(a, Val.ARR_LEN) && Heap.arrHas(a, idx);
			return inOp(Val.ofStr(keyPtr), target);
		}
		if (Val.isObj(target)) return inOp(Val.ofStr(keyPtr), target);
		return true;
	}

	public static function forInNext(iterVal:I64):I64 {
		var it = Val.asPtr(iterVal);
		var idx = Mem.getI32(it, 16);
		var len = Mem.getI32(it, 20);
		if (idx >= len) return Val.HOLE();
		var keys = Val.asPtr(Mem.getI64(it, 0));
		var target = Mem.getI64(it, 8);
		var kd = Mem.getPtr(keys, Val.ARR_DATA);
		var origSid = Mem.getI32(it, 24);
		if (origSid != 0 && Val.isObj(target) && Mem.getI32(Val.asPtr(target), Val.OBJ_SHAPE_ID) == origSid) {
			Mem.setI32(it, 16, idx + 1);
			return Mem.getI64(kd, idx * 8);
		}
		while (idx < len) {
			var kv = Mem.getI64(kd, idx * 8);
			idx++;
			if (forInKeyStillExists(target, Val.asPtr(kv))) {
				Mem.setI32(it, 16, idx);
				return kv;
			}
		}
		Mem.setI32(it, 16, idx);
		return Val.HOLE();
	}

	// ---- Array.prototype.join (fast byte buffer) ----

	static var joinActive:Array<Ptr> = [];

	static function arrJoinStr(a:Ptr, sep:Ptr):Ptr {
		var n = Mem.getI32(a, Val.ARR_LEN);
		if (n == 0) return Heap.emptyStr;
		for (p in joinActive) if (p == a) return Heap.emptyStr;
		joinActive.push(a);
		sep = Heap.flat(sep);
		var wide = Heap.strIsU16(sep);
		var sepLen = Heap.strLen(sep);
		var sepData = sep.add(Val.STR_DATA);
		var cap = n * 8 + 64;
		if (cap < 256) cap = 256;
		var buf = LibC.malloc(((wide ? cap * 2 : cap) : I64));
		var pos = 0;
		inline function widenBuf() {
			var nb = LibC.malloc((cap * 2 : I64));
			for (k in 0...pos) Mem.setI16(nb, k * 2, Mem.getU8(buf, k));
			LibC.free(buf);
			buf = nb;
			wide = true;
		}
		inline function growBuf(need:Int) {
			if (pos + need > cap) {
				cap = (pos + need) * 2 + 64;
				var nb = LibC.malloc(((wide ? cap * 2 : cap) : I64));
				if (wide) {
					for (k in 0...pos) Mem.setI16(nb, k * 2, Mem.getU16(buf, k * 2));
				} else {
					for (k in 0...pos) Mem.setI8(nb, k, Mem.getU8(buf, k));
				}
				LibC.free(buf);
				buf = nb;
			}
		}
		for (i in 0...n) {
			if (i > 0 && sepLen > 0) {
				growBuf(sepLen);
				if (wide) {
					for (k in 0...sepLen) Mem.setI16(buf, (pos++) * 2, Heap.strCodeAt(sep, k));
				} else {
					for (k in 0...sepLen) Mem.setI8(buf, pos++, Mem.getU8(sepData, k));
				}
			}
			var el = Heap.arrGet(a, i);
			if (el != Val.UNDEF() && el != Val.NULL() && el != Val.HOLE()) {
				var s = Heap.flat(toStrPtr(el));
				if (hasExc) {
					LibC.free(buf);
					joinActive.pop();
					return Heap.emptyStr;
				}
				if (!wide && Heap.strIsU16(s)) widenBuf();
				var sl = Heap.strLen(s);
				growBuf(sl);
				if (wide) {
					for (k in 0...sl) Mem.setI16(buf, (pos++) * 2, Heap.strCodeAt(s, k));
				} else {
					var sd = s.add(Val.STR_DATA);
					for (k in 0...sl) Mem.setI8(buf, pos++, Mem.getU8(sd, k));
				}
			}
		}
		joinActive.pop();
		var out = wide ? Heap.makeStrU16(buf, pos) : Heap.makeStrBytes(buf, pos);
		LibC.free(buf);
		return out;
	}

	// ---- Fast Zero-Alloc MergeSort for Array.prototype.sort ----

	public static function mergeSort(vals:Ptr, tmp:Ptr, lo:Int, hi:Int, cmpFn:I64):Bool {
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

	// ---- ECMA-262 JSON.stringify (with fast path + replacer/space/toJSON/UTF-16) ----

	static var jbuf:Ptr = Ptr.nil();
	static var jpos:Int = 0;
	static var jcap:Int = 0;
	static var jWide:Bool = false;
	static var jGap:Ptr = Ptr.nil();
	static var jReplFn:I64 = (0 : I64);
	static var jReplList:Array<Ptr> = null;

	static inline function jWiden() {
		if (jWide) return;
		var ncap = jcap < 512 ? 512 : jcap;
		var nb = LibC.malloc((ncap * 2 : I64));
		if (!jbuf.isNull()) {
			for (i in 0...jpos) Mem.setI16(nb, i * 2, Mem.getU8(jbuf, i));
			LibC.free(jbuf);
		}
		jbuf = nb;
		jcap = ncap;
		jWide = true;
	}

	static inline function jEnsure(need:Int) {
		if (jpos + need > jcap) {
			var ncap = jcap == 0 ? 1024 : jcap * 2;
			while (ncap < jpos + need) ncap <<= 1;
			var nb = LibC.malloc(((jWide ? ncap * 2 : ncap) : I64));
			if (!jbuf.isNull()) {
				if (jWide) for (i in 0...jpos) Mem.setI16(nb, i * 2, Mem.getU16(jbuf, i * 2))
				else for (i in 0...jpos) Mem.setI8(nb, i, Mem.getU8(jbuf, i));
				LibC.free(jbuf);
			}
			jbuf = nb;
			jcap = ncap;
		}
	}

	static inline function jChar(c:Int) {
		if (c > 0xFF && !jWide) jWiden();
		jEnsure(1);
		if (jWide) Mem.setI16(jbuf, (jpos++) * 2, c);
		else Mem.setI8(jbuf, jpos++, c);
	}

	static function jStr(s:Ptr) {
		var len = Heap.strLen(s);
		if (len == 0) return;
		s = Heap.flat(s);
		if (!jWide && Heap.strIsU16(s)) jWiden();
		jEnsure(len);
		if (jWide) {
			for (i in 0...len) Mem.setI16(jbuf, (jpos++) * 2, Heap.strCodeAt(s, i));
		} else {
			var p = s.add(Val.STR_DATA);
			for (i in 0...len) Mem.setI8(jbuf, jpos++, Mem.getU8(p, i));
		}
	}

	static function jWriteU4(c:Int) {
		jEnsure(6);
		jChar(92); jChar(117);
		var sh = 12;
		while (sh >= 0) {
			var d = (c >>> sh) & 15;
			jChar(d < 10 ? 48 + d : 87 + d);
			sh -= 4;
		}
	}

	static function jQuoteStr(s:Ptr) {
		s = Heap.flat(s);
		var len = Heap.strLen(s);
		var isU16 = Heap.strIsU16(s);
		if (!isU16 && !jWide) {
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
					jWriteU4(c);
				} else {
					jEnsure(1); Mem.setI8(jbuf, jpos++, c);
				}
			}
			jEnsure(1);
			Mem.setI8(jbuf, jpos++, 34);
			return;
		}
		jChar(34);
		var i = 0;
		while (i < len) {
			var c = Heap.strCodeAt(s, i);
			if (c == 34 || c == 92) { jChar(92); jChar(c); }
			else if (c == 10) { jChar(92); jChar(110); }
			else if (c == 13) { jChar(92); jChar(114); }
			else if (c == 9) { jChar(92); jChar(116); }
			else if (c == 8) { jChar(92); jChar(98); }
			else if (c == 12) { jChar(92); jChar(102); }
			else if (c < 32) { jWriteU4(c); }
			else if (c >= 0xD800 && c <= 0xDBFF) {
				if (i + 1 < len) {
					var lo = Heap.strCodeAt(s, i + 1);
					if (lo >= 0xDC00 && lo <= 0xDFFF) {
						jChar(c); jChar(lo);
						i += 2;
						continue;
					}
				}
				jWriteU4(c);
			} else if (c >= 0xDC00 && c <= 0xDFFF) {
				jWriteU4(c);
			} else {
				jChar(c);
			}
			i++;
		}
		jChar(34);
	}

	static var jsonActive:Array<Ptr> = [];

	static function jIndent(depth:Int) {
		jChar(10);
		for (_ in 0...depth) jStr(jGap);
	}

	static function jsonTransform(holder:I64, keyStr:Ptr, v:I64):I64 {
		if (Val.isObj(v) || Val.isArr(v) || Val.isBigInt(v)) {
			var tj = getProp(v, sToJSON);
			if (hasExc) return Val.EXC();
			if (Val.isFn(tj)) {
				var a1 = Mem.stack(8);
				Mem.setI64(a1, 0, Val.ofStr(keyStr));
				v = callJsFn(tj, v, a1, 1);
				if (v == Val.EXC() || hasExc) return Val.EXC();
			}
		}
		if (jReplFn != (0 : I64)) {
			var a2 = Mem.stack(16);
			Mem.setI64(a2, 0, Val.ofStr(keyStr));
			Mem.setI64(a2, 8, v);
			v = callJsFn(jReplFn, holder, a2, 2);
			if (v == Val.EXC() || hasExc) return Val.EXC();
		}
		return v;
	}

	static inline function jsonIsOmitted(v:I64):Bool {
		return v == Val.UNDEF() || v == Val.HOLE() || Val.isFn(v) || Val.isSym(v);
	}

	static function jsonStringifyVal(v:I64, depth:Int) {
		if (hasExc) return;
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
		if (Val.isBigInt(v)) { throwError("TypeError", "Do not know how to serialize a BigInt"); return; }
		if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			for (p in jsonActive) if (p == a) { throwError("TypeError", "Converting circular structure to JSON"); return; }
			jsonActive.push(a);
			var n = Mem.getI32(a, Val.ARR_LEN);
			jChar(91); // [
			if (n > 0) {
				var hasGap = !jGap.isNull() && Heap.strLen(jGap) > 0;
				for (i in 0...n) {
					if (i > 0) jChar(44);
					if (hasGap) jIndent(depth + 1);
					var rawEl = Heap.arrGet(a, i);
					if (rawEl == Val.HOLE()) rawEl = Val.UNDEF();
					var el = jsonTransform(v, intToStrPtr(i), rawEl);
					if (hasExc) { jsonActive.pop(); return; }
					if (jsonIsOmitted(el)) jStr(sNull);
					else jsonStringifyVal(el, depth + 1);
					if (hasExc) { jsonActive.pop(); return; }
				}
				if (hasGap) jIndent(depth);
			}
			jChar(93); // ]
			jsonActive.pop();
			return;
		}
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			for (p in jsonActive) if (p == o) { throwError("TypeError", "Converting circular structure to JSON"); return; }
			jsonActive.push(o);
			var hasGap = !jGap.isNull() && Heap.strLen(jGap) > 0;
			jChar(123); // {
			var first = true;
			var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
			if (jReplList != null) {
				for (k in jReplList) {
					var rawVal = getProp(v, k);
					if (hasExc) { jsonActive.pop(); return; }
					var val = jsonTransform(v, k, rawVal);
					if (hasExc) { jsonActive.pop(); return; }
					if (jsonIsOmitted(val)) continue;
					if (!first) jChar(44);
					if (hasGap) jIndent(depth + 1);
					first = false;
					jQuoteStr(k);
					jChar(58);
					if (hasGap) jChar(32);
					jsonStringifyVal(val, depth + 1);
					if (hasExc) { jsonActive.pop(); return; }
				}
			} else if (sid != 0 && (Mem.getU16(o, -2) & 1) == 0) {
				var keys = getShapeEnumCache(o, sid);
				var slots = shapeOwnSlots.get(sid);
				var n = Mem.getI32(keys, Val.ARR_LEN);
				var kd = Mem.getPtr(keys, Val.ARR_DATA);
				for (i in 0...n) {
					var k = Val.asPtr(Mem.getI64(kd, i * 8));
					var rawVal = Heap.objGetSlot(o, slots[i]);
					var val = jsonTransform(v, k, rawVal);
					if (hasExc) { jsonActive.pop(); return; }
					if (jsonIsOmitted(val)) continue;
					if (!first) jChar(44);
					if (hasGap) jIndent(depth + 1);
					first = false;
					jQuoteStr(k);
					jChar(58);
					if (hasGap) jChar(32);
					jsonStringifyVal(val, depth + 1);
					if (hasExc) { jsonActive.pop(); return; }
				}
			} else {
				var keys = getOwnKeysArr(v);
				var n = Mem.getI32(keys, Val.ARR_LEN);
				var kd = Mem.getPtr(keys, Val.ARR_DATA);
				for (i in 0...n) {
					var k = Val.asPtr(Mem.getI64(kd, i * 8));
					// (a dictionary's index keys can be its elements: objGetOwnRaw reads both)
					var rawVal = sid != 0 ? objGetOwn(o, k) : objGetOwnRaw(o, k);
					if (rawVal == Val.HOLE()) continue;
					// (an accessor: its getter's value, as Get gives it)
					if (Val.isCell(rawVal)) {
						rawVal = callGetter(rawVal, v);
						if (hasExc) { jsonActive.pop(); return; }
					}
					var val = jsonTransform(v, k, rawVal);
					if (hasExc) { jsonActive.pop(); return; }
					if (jsonIsOmitted(val)) continue;
					if (!first) jChar(44);
					if (hasGap) jIndent(depth + 1);
					first = false;
					jQuoteStr(k);
					jChar(58);
					if (hasGap) jChar(32);
					jsonStringifyVal(val, depth + 1);
					if (hasExc) { jsonActive.pop(); return; }
				}
			}
			if (!first && hasGap) jIndent(depth);
			jChar(125); // }
			jsonActive.pop();
			return;
		}
		jStr(sNull);
	}

	// ---- Strict ECMA-262 JSON.parse directly on Latin-1 / UTF-16 Str* ----

	static var jpStr:Ptr = Ptr.nil();
	static var jpData:Ptr = Ptr.nil();
	static var jpU16:Bool = false;
	static var jpPos:Int = 0;
	static var jpLen:Int = 0;

	static inline function jpAt(i:Int):Int {
		return jpU16 ? Mem.getU16(jpData, i * 2) : Mem.getU8(jpData, i);
	}

	static inline function jpSkipWs() {
		while (jpPos < jpLen) {
			var c = jpAt(jpPos);
			if (c == 32 || c == 9 || c == 10 || c == 13) jpPos++;
			else break;
		}
	}

	static inline function hexDigit(h:Int):Int {
		if (h >= 48 && h <= 57) return h - 48;
		if (h >= 97 && h <= 102) return h - 87;
		if (h >= 65 && h <= 70) return h - 55;
		return -1;
	}

	static function jpParseStr():Ptr {
		jpPos++; // skip "
		var start = jpPos;
		var hasEsc = false;
		while (jpPos < jpLen) {
			var c = jpAt(jpPos);
			if (c == 34) {
				var end = jpPos++;
				if (!hasEsc) return Heap.strSlice(jpStr, start, end - start);
				// Slow path with escapes (stores exact UTF-16 code units, canonicalized to Latin-1 if <= 0xFF)
				var buf = LibC.malloc(((end - start + 4) * 2 : I64));
				var out = 0, p = start;
				while (p < end) {
					var ch = jpAt(p++);
					if (ch == 92) {
						if (p >= end) { LibC.free(buf); throwError("SyntaxError", "Unterminated escape in JSON"); return Heap.emptyStr; }
						var e = jpAt(p++);
						switch e {
							case 34 | 92 | 47: Mem.setI16(buf, (out++) * 2, e);
							case 110: Mem.setI16(buf, (out++) * 2, 10);
							case 114: Mem.setI16(buf, (out++) * 2, 13);
							case 116: Mem.setI16(buf, (out++) * 2, 9);
							case 98:  Mem.setI16(buf, (out++) * 2, 8);
							case 102: Mem.setI16(buf, (out++) * 2, 12);
							case 117:
								if (p + 4 > end) { LibC.free(buf); throwError("SyntaxError", "Invalid \\u escape in JSON"); return Heap.emptyStr; }
								var code = 0;
								for (_ in 0...4) {
									var d = hexDigit(jpAt(p++));
									if (d < 0) { LibC.free(buf); throwError("SyntaxError", "Invalid \\u hex digit in JSON"); return Heap.emptyStr; }
									code = (code << 4) | d;
								}
								Mem.setI16(buf, (out++) * 2, code);
							case _:
								LibC.free(buf);
								throwError("SyntaxError", "Invalid escape character in JSON");
								return Heap.emptyStr;
						}
					} else {
						Mem.setI16(buf, (out++) * 2, ch);
					}
				}
				var r = Heap.makeStrU16(buf, out);
				LibC.free(buf);
				return r;
			}
			if (c < 0x20) {
				throwError("SyntaxError", "Unescaped control character in JSON string");
				return Heap.emptyStr;
			}
			if (c == 92) {
				hasEsc = true;
				if (jpPos + 1 >= jpLen) { throwError("SyntaxError", "Unterminated string in JSON"); return Heap.emptyStr; }
				jpPos += 2;
			} else jpPos++;
		}
		throwError("SyntaxError", "Unterminated string in JSON");
		return Heap.emptyStr;
	}

	static function jpParseVal():I64 {
		jpSkipWs();
		if (jpPos >= jpLen) return throwError("SyntaxError", "Unexpected end of JSON");
		var c = jpAt(jpPos);
		if (c == 34) {
			var s = jpParseStr();
			return hasExc ? Val.EXC() : Val.ofStr(s);
		}
		if (c == 123) { // {
			jpPos++;
			var o = Heap.newObj(objProto);
			jpSkipWs();
			if (jpPos < jpLen && jpAt(jpPos) == 125) { jpPos++; return Val.ofObj(o); }
			while (true) {
				jpSkipWs();
				if (jpPos >= jpLen || jpAt(jpPos) != 34) return throwError("SyntaxError", "Expected property name in JSON");
				var ks = jpParseStr();
				if (hasExc) return Val.EXC();
				jpSkipWs();
				if (jpPos >= jpLen || jpAt(jpPos) != 58) return throwError("SyntaxError", "Expected ':' in JSON");
				jpPos++;
				var val = jpParseVal();
				if (val == Val.EXC()) return val;
				objSetOwn(o, Heap.internStr(ks), val);
				jpSkipWs();
				if (jpPos < jpLen && jpAt(jpPos) == 44) { jpPos++; continue; }
				if (jpPos < jpLen && jpAt(jpPos) == 125) { jpPos++; return Val.ofObj(o); }
				return throwError("SyntaxError", "Expected ',' or '}' in JSON");
			}
		}
		if (c == 91) { // [
			jpPos++;
			var a = Heap.newArr(0, 4, Val.ELEM_INT, arrProto);
			jpSkipWs();
			if (jpPos < jpLen && jpAt(jpPos) == 93) { jpPos++; return Val.ofArr(a); }
			while (true) {
				var val = jpParseVal();
				if (val == Val.EXC()) return val;
				Heap.arrPush(a, val);
				jpSkipWs();
				if (jpPos < jpLen && jpAt(jpPos) == 44) { jpPos++; continue; }
				if (jpPos < jpLen && jpAt(jpPos) == 93) { jpPos++; return Val.ofArr(a); }
				return throwError("SyntaxError", "Expected ',' or ']' in JSON");
			}
		}
		if (c == 116 && jpPos + 4 <= jpLen && jpAt(jpPos + 1) == 114 && jpAt(jpPos + 2) == 117 && jpAt(jpPos + 3) == 101) {
			jpPos += 4; return Val.TRUE();
		}
		if (c == 102 && jpPos + 5 <= jpLen && jpAt(jpPos + 1) == 97 && jpAt(jpPos + 2) == 108 && jpAt(jpPos + 3) == 115 && jpAt(jpPos + 4) == 101) {
			jpPos += 5; return Val.FALSE();
		}
		if (c == 110 && jpPos + 4 <= jpLen && jpAt(jpPos + 1) == 117 && jpAt(jpPos + 2) == 108 && jpAt(jpPos + 3) == 108) {
			jpPos += 4; return Val.NULL();
		}
		if (c == 45 || (c >= 48 && c <= 57)) {
			var start = jpPos;
			var neg = c == 45;
			if (neg) jpPos++;
			if (jpPos >= jpLen) return throwError("SyntaxError", "Invalid number in JSON");
			var firstDig = jpAt(jpPos);
			if (firstDig < 48 || firstDig > 57) return throwError("SyntaxError", "Invalid number in JSON");
			var isFloat = false;
			var iv:I64 = (0 : I64);
			var digs = 0;
			if (firstDig == 48) {
				jpPos++; digs = 1;
				if (jpPos < jpLen && jpAt(jpPos) >= 48 && jpAt(jpPos) <= 57)
					return throwError("SyntaxError", "Leading zero in JSON number");
			} else {
				while (jpPos < jpLen) {
					var ch = jpAt(jpPos);
					if (ch >= 48 && ch <= 57) {
						iv = iv * (10 : I64) + ((ch - 48) : I64);
						digs++;
						jpPos++;
					} else break;
				}
			}
			if (jpPos < jpLen && jpAt(jpPos) == 46) {
				isFloat = true;
				jpPos++;
				var fdigs = 0;
				while (jpPos < jpLen && jpAt(jpPos) >= 48 && jpAt(jpPos) <= 57) { jpPos++; fdigs++; }
				if (fdigs == 0) return throwError("SyntaxError", "Unterminated fractional number in JSON");
			}
			if (jpPos < jpLen && (jpAt(jpPos) == 101 || jpAt(jpPos) == 69)) {
				isFloat = true;
				jpPos++;
				if (jpPos < jpLen && (jpAt(jpPos) == 43 || jpAt(jpPos) == 45)) jpPos++;
				var edigs = 0;
				while (jpPos < jpLen && jpAt(jpPos) >= 48 && jpAt(jpPos) <= 57) { jpPos++; edigs++; }
				if (edigs == 0) return throwError("SyntaxError", "Invalid exponent in JSON number");
			}
			if (!isFloat && digs <= 9) {
				var n = neg ? -iv.toInt() : iv.toInt();
				if (neg && n == 0) return Val.ofDbl(-0.0);
				return Val.ofInt(n);
			}
			var tmp = Heap.strSlice(jpStr, start, jpPos - start);
			return Val.ofNum(Std.parseFloat(Heap.toHx(tmp)));
		}
		return throwError("SyntaxError", "Unexpected token in JSON");
	}

	static function jpInternalize(holder:I64, name:Ptr, reviver:I64):I64 {
		var val = getProp(holder, name);
		if (hasExc) return Val.EXC();
		if (Val.isArr(val)) {
			var a = Val.asPtr(val);
			var n = Mem.getI32(a, Val.ARR_LEN);
			for (i in 0...n) {
				var ks = intToStrPtr(i);
				var nv = jpInternalize(val, ks, reviver);
				if (nv == Val.EXC() || hasExc) return Val.EXC();
				if (nv == Val.UNDEF()) delElem(val, Val.ofInt(i));
				else Heap.arrSet(a, i, nv);
			}
		} else if (Val.isObj(val)) {
			var ks = getOwnKeysArr(val);
			var n = Mem.getI32(ks, Val.ARR_LEN);
			var kd = Mem.getPtr(ks, Val.ARR_DATA);
			for (i in 0...n) {
				var kp = Val.asPtr(Mem.getI64(kd, i * 8));
				var nv = jpInternalize(val, kp, reviver);
				if (nv == Val.EXC() || hasExc) return Val.EXC();
				if (nv == Val.UNDEF()) delElem(val, Val.ofStr(kp));
				else objSetOwn(Val.asPtr(val), kp, nv);
			}
		}
		var a2 = Mem.stack(16);
		Mem.setI64(a2, 0, Val.ofStr(name));
		Mem.setI64(a2, 8, val);
		return callJsFn(reviver, holder, a2, 2);
	}

	// ---- Native Builtin Dispatcher ----

	static inline function argAt(args:Ptr, argc:Int, idx:Int):I64 {
		return idx < argc ? Mem.getI64(args, idx * 8) : Val.UNDEF();
	}

	public static function strSplit1(self:I64, sepArg:I64):I64 {
		var s = Val.isStr(self) ? Val.asPtr(self) : toStrPtr(self);
		if (hasExc) return Val.EXC();
		if (sepArg == Val.UNDEF()) {
			var out = Heap.newArr(0, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, arrProto);
			Heap.arrPush(out, Val.ofStr(s));
			return Val.ofArr(out);
		}
		if (RegExpRt.isRegExp(sepArg)) {
			return RegExpRt.strSplit(s, sepArg, 0x7FFFFFFF);
		}
		var sep = Val.isStr(sepArg) ? Val.asPtr(sepArg) : toStrPtr(sepArg);
		if (hasExc) return Val.EXC();
		var n = Heap.strLen(s);
		var out = Heap.newArr(0, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, arrProto);
		var sl = Heap.strLen(sep);
		if (sl == 0) {
			for (i in 0...n) Heap.arrPush(out, Val.ofStr(Heap.strCharStr(s, i)));
			return Val.ofArr(out);
		}
		var start = 0;
		var i = 0;
		s = Heap.flat(s);
		sep = Heap.flat(sep);
		if ((Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0 && (Mem.getI32(sep, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0) {
			var sBase = s.add(Val.STR_DATA);
			var sepBase = sep.add(Val.STR_DATA);
			var c0 = Mem.getU8(sepBase, 0);
			var maxI = n - sl;
			while (i <= maxI) {
				var hit = RegExpRt.RxMemChr.memchr(sBase.add(i), c0, ((maxI - i + 1) : I64));
				if (hit.isNull()) break;
				i = (hit.toI64() - sBase.toI64()).toInt();
				if (sl == 1 || LibC.memcmp(sBase.add(i + 1), sepBase.add(1), ((sl - 1) : I64)) == 0) {
					Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, i - start)));
					i += sl;
					start = i;
				} else {
					i++;
				}
			}
			Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, n - start)));
			return Val.ofArr(out);
		}
		var c0 = Heap.strCodeAt(sep, 0);
		while (i <= n - sl) {
			if (Heap.strCodeAt(s, i) == c0) {
				var ok = true;
				for (j in 1...sl) if (Heap.strCodeAt(s, i + j) != Heap.strCodeAt(sep, j)) { ok = false; break; }
				if (ok) {
					Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, i - start)));
					i += sl;
					start = i;
					continue;
				}
			}
			i++;
		}
		Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, n - start)));
		return Val.ofArr(out);
	}

	public static function strMatch1(self:I64, pat:I64):I64 {
		var sp = Val.isStr(self) ? Val.asPtr(self) : toStrPtr(self);
		if (hasExc) return Val.EXC();
		return RegExpRt.strMatch(sp, pat);
	}

	// Array.prototype's methods that change their object (and %TypedArray%.prototype.fill): a plain array's fast
	// paths here, the rest as the spec has them (ArrayRt.mutate). Kept out of callBuiltin, whose frame every
	// builtin call sets up.
	static function arrayChange(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		switch bid {
			case B_ARR_PUSH:
				if (!Val.isArr(self)) return ArrayRt.mutate(bid, self, args, argc);
				var a = Val.asPtr(self);
				if (argc == 1) return Heap.arrPushVal(a, Mem.getI64(args, 0));
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				var nl = Mem.getI32(a, Val.ARR_LEN);
				for (i in 0...argc) nl = Heap.arrPush(a, Mem.getI64(args, i * 8));
				return Val.ofInt(nl);
			case B_ARR_POP:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				return Heap.arrPop(Val.asPtr(self));
			case B_ARR_SHIFT:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				if (n == 0) return Val.UNDEF();
				var first = Heap.arrGet(a, 0);
				for (i in 1...n) if (Heap.arrHas(a, i)) Heap.arrSet(a, i - 1, Heap.arrGet(a, i)) else Heap.arrMakeHole(a, i - 1);
				Mem.setI32(a, Val.ARR_LEN, n - 1);
				return first;
			case B_ARR_UNSHIFT:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var nl = n + argc;
				if (argc > 0) {
					Heap.arrTransition(a, Val.isHoleyKind(Mem.getI32(a, Val.ARR_KIND)) ? Val.ELEM_HOLEY : Val.ELEM_VAL);
					Heap.arrGrow(a, nl);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					var i = n - 1;
					while (i >= 0) { Mem.setI64(d, (i + argc) * 8, Mem.getI64(d, i * 8)); i--; }
					for (k in 0...argc) Mem.setI64(d, k * 8, Mem.getI64(args, k * 8));
					Mem.setI32(a, Val.ARR_LEN, nl);
					Heap.writeBarrier(a);
				}
				return Val.ofInt(nl);
			case B_ARR_SPLICE:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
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
				Heap.arrTransition(a, Val.isHoleyKind(Mem.getI32(a, Val.ARR_KIND)) ? Val.ELEM_HOLEY : Val.ELEM_VAL);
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
				if (ins > 0) Heap.writeBarrier(a);
				return Val.ofArr(rem);
			case B_ARR_REVERSE:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var i = 0, j = n - 1;
				while (i < j) {
					var t = Heap.arrGet(a, i), hi = Heap.arrHas(a, i), hj = Heap.arrHas(a, j);
					if (hj) Heap.arrSet(a, i, Heap.arrGet(a, j)) else Heap.arrMakeHole(a, i);
					if (hi) Heap.arrSet(a, j, t) else Heap.arrMakeHole(a, j);
					i++; j--;
				}
				return self;
			case B_ARR_FILL | B_TA_FILL:
				if (bid == B_ARR_FILL && !ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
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
				if ((kind == Val.ELEM_HOLEY || kind == Val.ELEM_HOLEY_DBL) && s == 0 && e == n && n > 0) {
					if (Val.isInt(v)) {
						var old = Mem.getPtr(a, Val.ARR_DATA);
						var neu = Heap.rawAlloc(n * 4);
						var iv = Val.asInt(v);
						for (i in 0...n) Mem.setI32(neu, i * 4, iv);
						if (!old.isNull() && old != a.add(Val.ARR_INLINE)) Heap.rawFree(old);
						Mem.setPtr(a, Val.ARR_DATA, neu);
						Heap.markSlabHasExt(a);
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
				if ((kind == Val.ELEM_INT || (kind == Val.ELEM_HOLEY_INT && Val.isInt(v) && Val.asInt(v) != Val.HOLE_I32)) && Val.isInt(v)) {
					var iv = Val.asInt(v);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					for (i in s...e) Mem.setI32(d, i * 4, iv);
					if (s == 0 && e == n) Mem.setI32(a, Val.ARR_KIND, Val.ELEM_INT);
				} else if ((kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL || kind == Val.ELEM_F64) && Val.isNum(v)) {
					var fv = Val.toNumFast(v);
					var d = Mem.getPtr(a, Val.ARR_DATA);
					for (i in s...e) Mem.setF64(d, i * 8, fv);
				} else {
					for (i in s...e) Heap.arrSet(a, i, v);
				}
				return self;
			case B_ARR_SORT:
				if (!ArrayRt.isFastArray(self)) return ArrayRt.mutate(bid, self, args, argc);
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				if (n <= 1) return self;
				var cmpFn = argAt(args, argc, 0);
				// Copy into Val buffer (or sort in-place if ELEM_VAL)
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var vals = kind == Val.ELEM_VAL ? Mem.getPtr(a, Val.ARR_DATA) : LibC.malloc((n * 8 : I64));
				// a holey array sorts its elements; its holes end up after them
				var m = n;
				if (kind != Val.ELEM_VAL) {
					m = 0;
					for (i in 0...n) if (Heap.arrHas(a, i)) Mem.setI64(vals, (m++) * 8, Heap.arrGet(a, i));
				}
				var tmp = LibC.malloc((m * 8 : I64));
				var ok = mergeSort(vals, tmp, 0, m, cmpFn);
				LibC.free(tmp);
				if (kind != Val.ELEM_VAL) {
					if (ok) {
						for (i in 0...m) Heap.arrSet(a, i, Mem.getI64(vals, i * 8));
						for (i in m...n) Heap.arrMakeHole(a, i);
					}
					LibC.free(vals);
				}
				return ok ? self : Val.EXC();
		}
		return Val.UNDEF();
	}

	// Math.min/max of two numbers, neither NaN: -0 below +0
	static inline function minNum(a:Float, b:Float):Float
		return a < b ? a : b < a ? b : (a == 0 && 1 / a < 0 ? a : b);
	static inline function maxNum(a:Float, b:Float):Float
		return a > b ? a : b > a ? b : (a == 0 && 1 / a > 0 ? a : b);

	// Array.prototype.push of one value, whatever this is (a JIT helper's entry): the new length, or EXC
	public static function pushOne(self:I64, val:I64):I64 {
		if (Val.isArr(self)) return Heap.arrPushVal(Val.asPtr(self), val);
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, val);
		return ArrayRt.mutate(B_ARR_PUSH, self, a1, 1);
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		if (bid >= 200 && bid <= 230) return PromiseRt.callBuiltin(bid, self, args, argc);
		if (bid >= 231 && bid <= 260) return ProxyRt.callBuiltin(bid, self, args, argc);
		if (bid >= PromiseRt.B_ASYNC_ITER_SELF && bid <= PromiseRt.B_AFS_CLOSE) return PromiseRt.callAsyncIterBuiltin(bid, self, args, argc);
		if (bid >= BigIntRt.B_BIGINT_CTOR && bid <= BigIntRt.B_BIGINT_TOLOCALE) return BigIntRt.callBuiltin(bid, self, args, argc);
		if (bid >= ModuleRt.B_MOD_FULFILLED && bid <= ModuleRt.B_IMPORT_FAIL) return ModuleRt.callBuiltin(bid, self, args, argc);
		if (bid == Host.B_HOST_CALL || bid == Host.B_DYN_IMPORT) return Host.callBuiltin(bid, self, args, argc);
		switch bid {
			case B_ARR_FOREACH | B_ARR_SOME | B_ARR_EVERY | B_ARR_MAP | B_ARR_FILTER | B_ARR_FIND | B_ARR_FINDIDX | B_ARR_FINDLAST
				| B_ARR_FINDLASTIDX | B_ARR_REDUCE | B_ARR_REDUCER | B_ARR_INDEXOF | B_ARR_INCLUDES | B_ARR_LASTIDX | B_ARR_AT:
				return ArrayRt.call(bid, self, args, argc, false);
			case B_TA_IT_FOREACH | B_TA_IT_MAP | B_TA_IT_FILTER | B_TA_IT_SOME | B_TA_IT_EVERY | B_TA_IT_FIND | B_TA_IT_FINDIDX | B_TA_IT_FINDLAST | B_TA_IT_FINDLASTIDX | B_TA_IT_REDUCE | B_TA_IT_REDUCER | B_TA_IT_INDEXOF | B_TA_IT_LASTIDX | B_TA_IT_INCLUDES | B_TA_IT_AT:
				return ArrayRt.call(ArrayRt.arrayIdOf(bid), self, args, argc, true);
			case B_CONSOLE_LOG | B_CONSOLE_ERR:
				var out = new StringBuf();
				for (i in 0...argc) {
					if (i > 0) out.addChar(32);
					var v = Mem.getI64(args, i * 8);
					if (Val.isDbl(v) && Val.asDbl(v) == 0.0 && Mem.f64Bits(Val.asDbl(v)) < (0 : I64)) {
						out.add("-0");
					} else if (Val.isSym(v)) {
						out.add(Heap.toHx(symToStr(Val.asPtr(v))));
					} else if (Val.isBigInt(v)) {
						out.add(Heap.toHx(BigIntRt.toStrPtr(v)) + "n");
					} else {
						var s = toStrPtr(v);
						if (hasExc) return Val.EXC();
						out.add(Heap.toHx(s));
					}
				}
				if (bid == B_CONSOLE_ERR) Sys.stderr().writeString(out.toString() + "\n");
				else Sys.println(out.toString());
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
				return Val.ofNum(helder.js.Numbers.round(f));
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
				return Val.ofNum(numberPow(toNum(argAt(args, argc, 0)), toNum(argAt(args, argc, 1))));
			case B_MATH_MIN:
				if (argc == 0) return Val.ofDbl(Math.POSITIVE_INFINITY);
				if (argc == 2) {
					var a = Mem.getI64(args, 0), b = Mem.getI64(args, 8);
					if (Val.isInt(a) && Val.isInt(b)) return Val.asInt(a) < Val.asInt(b) ? a : b;
					var fa = toNum(a); if (hasExc) return Val.EXC();
					var fb = toNum(b); if (hasExc) return Val.EXC();
					if (fa != fa || fb != fb) return Val.CANON_NAN();
					return Val.ofNum(minNum(fa, fb));
				}
				// (every argument converted first, as the spec does, then NaN if any is)
				var best = toNum(Mem.getI64(args, 0)); if (hasExc) return Val.EXC();
				var nan = best != best;
				for (i in 1...argc) {
					var f = toNum(Mem.getI64(args, i * 8)); if (hasExc) return Val.EXC();
					if (f != f) nan = true;
					else best = minNum(best, f);
				}
				return nan ? Val.CANON_NAN() : Val.ofNum(best);
			case B_MATH_MAX:
				if (argc == 0) return Val.ofDbl(Math.NEGATIVE_INFINITY);
				if (argc == 2) {
					var a = Mem.getI64(args, 0), b = Mem.getI64(args, 8);
					if (Val.isInt(a) && Val.isInt(b)) return Val.asInt(a) > Val.asInt(b) ? a : b;
					var fa = toNum(a); if (hasExc) return Val.EXC();
					var fb = toNum(b); if (hasExc) return Val.EXC();
					if (fa != fa || fb != fb) return Val.CANON_NAN();
					return Val.ofNum(maxNum(fa, fb));
				}
				// (every argument converted first, as the spec does, then NaN if any is)
				var best = toNum(Mem.getI64(args, 0)); if (hasExc) return Val.EXC();
				var nan = best != best;
				for (i in 1...argc) {
					var f = toNum(Mem.getI64(args, i * 8)); if (hasExc) return Val.EXC();
					if (f != f) nan = true;
					else best = maxNum(best, f);
				}
				return nan ? Val.CANON_NAN() : Val.ofNum(best);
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
				// (one value on an array: Heap.arrPushVal, which hands an array with slow elements to the runtime)
				if (argc == 1 && Val.isArr(self)) return Heap.arrPushVal(Val.asPtr(self), Mem.getI64(args, 0));
				return arrayChange(bid, self, args, argc);
			case B_ARR_POP | B_ARR_SHIFT | B_ARR_UNSHIFT | B_ARR_SPLICE | B_ARR_REVERSE | B_ARR_FILL | B_TA_FILL | B_ARR_SORT:
				return arrayChange(bid, self, args, argc);
			case B_ARR_SLICE:
				if (!Val.isArr(self)) {
					var lv = getProp(self, sLength);
					if (hasExc) return Val.EXC();
					var n = toInt32(lv);
					if (n < 0) n = 0;
					var s = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
					var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
					if (s < 0) s = n + s < 0 ? 0 : n + s;
					if (e < 0) e = n + e < 0 ? 0 : n + e;
					if (s > n) s = n;
					if (e > n) e = n;
					var len = e > s ? e - s : 0;
					var out = Heap.newArr(len, len, Val.ELEM_VAL, arrProto);
					for (i in 0...len) {
						var ev = getElemSlow(self, Val.ofInt(s + i), Ptr.nil());
						if (hasExc) return Val.EXC();
						Heap.arrSet(out, i, ev);
					}
					return Val.ofArr(out);
				}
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
				// (a holey kind starts as all holes: a hole stays one)
				for (i in 0...len) if (Heap.arrHas(a, s + i)) Heap.arrSet(out, i, Heap.arrGet(a, s + i));
				return Val.ofArr(out);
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
			case B_ARR_FLATMAP:
				if (!Val.isArr(self)) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_VAL, arrProto));
				var fn = argAt(args, argc, 0);
				if (!Val.isFn(fn)) return throwError("TypeError", "flatMap callback is not a function");
				var thisArg = argc > 1 ? argAt(args, argc, 1) : Val.UNDEF();
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var out = Heap.newArr(0, n, Val.ELEM_VAL, arrProto);
				var cbArgs = Mem.stack(24);
				for (i in 0...n) {
					var el = Heap.arrGet(a, i);
					if (el == Val.HOLE()) continue;
					Mem.setI64(cbArgs, 0, el);
					Mem.setI64(cbArgs, 8, Val.ofInt(i));
					Mem.setI64(cbArgs, 16, self);
					var mapped = callJsFn(fn, thisArg, cbArgs, 3);
					if (mapped == Val.EXC() || hasExc) return Val.EXC();
					if (Val.isArr(mapped) && Mem.getI32(Val.asPtr(mapped), Val.ARR_KIND) < Val.ELEM_U8) {
						var b = Val.asPtr(mapped);
						var m = Mem.getI32(b, Val.ARR_LEN);
						for (j in 0...m) {
							var sub = Heap.arrGet(b, j);
							if (sub != Val.HOLE()) Heap.arrPush(out, sub);
						}
					} else {
						Heap.arrPush(out, mapped);
					}
				}
				return Val.ofArr(out);
			case B_STR_AT:
				var sp = toStrPtr(self);
				if (hasExc || sp.isNull()) return Val.EXC();
				var n = Mem.getI32(sp, Val.STR_LEN);
				var idx = toInt32(argAt(args, argc, 0));
				if (idx < 0) idx += n;
				if (idx < 0 || idx >= n) return Val.UNDEF();
				return Val.ofStr(Heap.strSlice(sp, idx, idx + 1));
			case B_OBJ_FROMENTRIES:
				var iter = forOfStart(argAt(args, argc, 0));
				if (iter == Val.EXC() || hasExc) return Val.EXC();
				var o = Heap.newObj(objProto);
				var ov = Val.ofObj(o);
				while (true) {
					var entry = forOfNext(iter);
					if (entry == Val.EXC() || hasExc) return Val.EXC();
					if (entry == Val.HOLE()) break;
					var k = getElemSlow(entry, Val.ofInt(0), Ptr.nil());
					if (hasExc) return Val.EXC();
					var v = getElemSlow(entry, Val.ofInt(1), Ptr.nil());
					if (hasExc) return Val.EXC();
					var kp = toPropKey(k);
					if (hasExc) return Val.EXC();
					objSetOwn(o, kp, v);
				}
				return ov;
			case B_ARR_ISARRAY:
				var r = ArrayRt.isArray(argAt(args, argc, 0));
				return hasExc ? Val.EXC() : Val.ofBool(r);
			case B_ARR_FROM:
				var src = argAt(args, argc, 0);
				var mapFn = argc > 1 ? argAt(args, argc, 1) : Val.UNDEF();
				var thisArg = argc > 2 ? argAt(args, argc, 2) : Val.UNDEF();
				var hasMap = Val.isFn(mapFn);
				var out = Heap.newArr(0, 8, Val.ELEM_VAL, arrProto);
				if (Val.isArr(src) && Mem.getI32(Val.asPtr(src), Val.ARR_FLAGS) == 0) {
					var a = Val.asPtr(src);
					var n = Mem.getI32(a, Val.ARR_LEN);
					var ma = hasMap ? Mem.stack(16) : Ptr.nil();
					for (i in 0...n) {
						var v = Heap.arrGet(a, i);
						if (hasMap) {
							Mem.setI64(ma, 0, v); Mem.setI64(ma, 8, Val.ofInt(i));
							v = callJsFn(mapFn, thisArg, ma, 2);
							if (v == Val.EXC() || hasExc) return Val.EXC();
						}
						Heap.arrPush(out, v);
					}
					return Val.ofArr(out);
				}
				var hasSymIter = src != Val.UNDEF() && src != Val.NULL() && Val.isFn(getProp(src, symIterator));
				if (hasExc) return Val.EXC();
				if (hasSymIter || Val.isStr(src)) {
					var itVal = forOfStart(src);
					if (itVal == Val.EXC() || hasExc) return Val.EXC();
					var ma = hasMap ? Mem.stack(16) : Ptr.nil();
					var idx = 0;
					while (true) {
						var v = forOfNext(itVal);
						if (v == Val.EXC() || hasExc) return Val.EXC();
						if (v == Val.HOLE()) break;
						if (hasMap) {
							Mem.setI64(ma, 0, v); Mem.setI64(ma, 8, Val.ofInt(idx));
							v = callJsFn(mapFn, thisArg, ma, 2);
							if (v == Val.EXC() || hasExc) { iteratorClose(itVal); return Val.EXC(); }
						}
						Heap.arrPush(out, v);
						idx++;
					}
					return Val.ofArr(out);
				}
				var len = toInt32(getProp(src, sLength));
				if (hasExc) return Val.EXC();
				var ma = hasMap ? Mem.stack(16) : Ptr.nil();
				for (i in 0...len) {
					var v = getElemIC(src, Val.ofInt(i), Ptr.nil());
					if (hasExc) return Val.EXC();
					if (hasMap) {
						Mem.setI64(ma, 0, v); Mem.setI64(ma, 8, Val.ofInt(i));
						v = callJsFn(mapFn, thisArg, ma, 2);
						if (v == Val.EXC() || hasExc) return Val.EXC();
					}
					Heap.arrPush(out, v);
				}
				return Val.ofArr(out);
			case B_ARR_CTOR:
				// (a subclass's instance: its prototype from newTarget)
				var proto = isCtorCall ? protoFromNewTarget(arrProto) : arrProto;
				if (hasExc) return Val.EXC();
				if (argc == 1 && Val.isNum(Mem.getI64(args, 0))) {
					// (a length that is not a uint32 is a RangeError; past int32 the engine has no room yet)
					var f = Val.isInt(Mem.getI64(args, 0)) ? (Val.asInt(Mem.getI64(args, 0)) : Float) : Val.asDbl(Mem.getI64(args, 0));
					if (!(f >= 0 && f <= 2147483647.0 && Math.ffloor(f) == f)) return throwError("RangeError", "Invalid array length");
					var len = Std.int(f);
					if (len == 0) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, proto));
					return Val.ofArr(Heap.newArrHoley(len, proto));
				}
				var a = Heap.newArr(0, argc, Val.ELEM_INT, proto);
				for (i in 0...argc) Heap.arrPush(a, Mem.getI64(args, i * 8));
				return Val.ofArr(a);

			// ---- String ----
			case B_STR_CHARCODEAT:
				var s = toStrPtr(self);
				var i = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (i < 0 || i >= Heap.strLen(s)) return Val.CANON_NAN();
				return Val.ofInt(Heap.strCodeAt(s, i));
			case B_STR_CHARAT:
				var s = toStrPtr(self);
				var i = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (i < 0 || i >= Heap.strLen(s)) return Val.ofStr(Heap.emptyStr);
				return Val.ofStr(Heap.strCharStr(s, i));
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
				if (a == 0 && b == n) return Val.ofStr(s);
				return Val.ofStr(Heap.strSlice(s, a, b - a));
			case B_STR_SUBSTRING:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var b = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (a < 0) a = 0; if (a > n) a = n;
				if (b < 0) b = 0; if (b > n) b = n;
				if (a > b) { var t = a; a = b; b = t; }
				if (a == b) return Val.ofStr(Heap.emptyStr);
				if (a == 0 && b == n) return Val.ofStr(s);
				return Val.ofStr(Heap.strSlice(s, a, b - a));
			case B_STR_SUBSTR:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = argc > 0 ? toInt32(argAt(args, argc, 0)) : 0;
				if (a < 0) a = n + a < 0 ? 0 : n + a;
				if (a >= n) return Val.ofStr(Heap.emptyStr);
				var len = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : (n - a);
				if (len <= 0) return Val.ofStr(Heap.emptyStr);
				if (a + len > n) len = n - a;
				if (a == 0 && len == n) return Val.ofStr(s);
				return Val.ofStr(Heap.strSlice(s, a, len));
			case B_STR_INDEXOF:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var from = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (from < 0) from = 0;
				if (m == 0) return Val.ofInt(from <= n ? from : n);
				if (m > n) return Val.ofInt(-1);
				s = Heap.flat(s);
				sub = Heap.flat(sub);
				if ((Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0 && (Mem.getI32(sub, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0) {
					var sBase = s.add(Val.STR_DATA);
					var subBase = sub.add(Val.STR_DATA);
					var c0 = Mem.getU8(subBase, 0);
					var lim = n - m;
					var i = from;
					while (i <= lim) {
						var hit = RegExpRt.RxMemChr.memchr(sBase.add(i), c0, ((lim - i + 1) : I64));
						if (hit.isNull()) return Val.ofInt(-1);
						i = (hit.toI64() - sBase.toI64()).toInt();
						if (m == 1 || LibC.memcmp(sBase.add(i + 1), subBase.add(1), ((m - 1) : I64)) == 0) return Val.ofInt(i);
						i++;
					}
					return Val.ofInt(-1);
				}
				var c0 = Heap.strCodeAt(sub, 0);
				var lim = n - m;
				for (i in from...(lim + 1)) {
					if (Heap.strCodeAt(s, i) == c0) {
						var ok = true;
						for (j in 1...m) if (Heap.strCodeAt(s, i + j) != Heap.strCodeAt(sub, j)) { ok = false; break; }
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
				var c0 = Heap.strCodeAt(sub, 0);
				var i = from;
				while (i >= 0) {
					if (Heap.strCodeAt(s, i) == c0) {
						var ok = true;
						for (j in 1...m) if (Heap.strCodeAt(s, i + j) != Heap.strCodeAt(sub, j)) { ok = false; break; }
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
				for (i in 0...m) if (Heap.strCodeAt(s, pos + i) != Heap.strCodeAt(sub, i)) return Val.FALSE();
				return Val.TRUE();
			case B_STR_ENDSWITH:
				var s = toStrPtr(self);
				var sub = toStrPtr(argAt(args, argc, 0));
				var n = Heap.strLen(s), m = Heap.strLen(sub);
				var end = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (end > n) end = n;
				var pos = end - m;
				if (pos < 0) return Val.FALSE();
				for (i in 0...m) if (Heap.strCodeAt(s, pos + i) != Heap.strCodeAt(sub, i)) return Val.FALSE();
				return Val.TRUE();
			case B_STR_SPLIT:
				if (argc == 1) return strSplit1(self, Mem.getI64(args, 0));
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var out = Heap.newArr(0, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, arrProto);
				var lim = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0x7FFFFFFF;
				if (lim < 0) lim = 0x7FFFFFFF;
				if (lim == 0) return Val.ofArr(out);
				if (argc == 0 || argAt(args, argc, 0) == Val.UNDEF()) {
					Heap.arrPush(out, Val.ofStr(s));
					return Val.ofArr(out);
				}
				var sepArg = argAt(args, argc, 0);
				if (RegExpRt.isRegExp(sepArg)) {
					return RegExpRt.strSplit(s, sepArg, lim);
				}
				var sep = toStrPtr(sepArg);
				var sl = Heap.strLen(sep);
				if (sl == 0) {
					var cnt = n < lim ? n : lim;
					for (i in 0...cnt) Heap.arrPush(out, Val.ofStr(Heap.strCharStr(s, i)));
					return Val.ofArr(out);
				}
				var start = 0;
				var i = 0;
				var pushed = 0;
				s = Heap.flat(s);
				sep = Heap.flat(sep);
				if ((Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0 && (Mem.getI32(sep, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0) {
					var sBase = s.add(Val.STR_DATA);
					var sepBase = sep.add(Val.STR_DATA);
					var c0 = Mem.getU8(sepBase, 0);
					var maxI = n - sl;
					while (i <= maxI && pushed < lim) {
						var hit = RegExpRt.RxMemChr.memchr(sBase.add(i), c0, ((maxI - i + 1) : I64));
						if (hit.isNull()) break;
						i = (hit.toI64() - sBase.toI64()).toInt();
						if (sl == 1 || LibC.memcmp(sBase.add(i + 1), sepBase.add(1), ((sl - 1) : I64)) == 0) {
							Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, i - start)));
							pushed++;
							i += sl;
							start = i;
						} else {
							i++;
						}
					}
					if (pushed < lim) Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, n - start)));
					return Val.ofArr(out);
				}
				var c0 = Heap.strCodeAt(sep, 0);
				while (i <= n - sl && pushed < lim) {
					if (Heap.strCodeAt(s, i) == c0) {
						var ok = true;
						for (j in 1...sl) if (Heap.strCodeAt(s, i + j) != Heap.strCodeAt(sep, j)) { ok = false; break; }
						if (ok) {
							Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, i - start)));
							pushed++;
							i += sl;
							start = i;
							continue;
						}
					}
					i++;
				}
				if (pushed < lim) Heap.arrPush(out, Val.ofStr(Heap.strSlice(s, start, n - start)));
				return Val.ofArr(out);
			case B_STR_TRIMSTART:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var lo = 0;
				while (lo < n && isJsWhitespace(Heap.strCodeAt(s, lo))) lo++;
				return Val.ofStr(Heap.strSlice(s, lo, n - lo));
			case B_STR_TRIMEND:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var hi = n;
				while (hi > 0 && isJsWhitespace(Heap.strCodeAt(s, hi - 1))) hi--;
				return Val.ofStr(Heap.strSlice(s, 0, hi));
			case B_STR_CONCAT:
				var res = toStrPtr(self);
				if (hasExc) return Val.EXC();
				for (i in 0...argc) {
					var p = toStrPtr(Mem.getI64(args, i * 8));
					if (hasExc) return Val.EXC();
					res = Heap.concatStr(res, p);
				}
				return Val.ofStr(res);
			case B_STR_TRIM:
				var s = toStrPtr(self);
				var n = Heap.strLen(s);
				var a = 0, b = n;
				while (a < b && isJsWhitespace(Heap.strCodeAt(s, a))) a++;
				while (b > a && isJsWhitespace(Heap.strCodeAt(s, b - 1))) b--;
				return Val.ofStr(Heap.strSlice(s, a, b - a));
			case B_STR_TOLOWER:
				var s = Heap.flat(toStrPtr(self));
				if (Heap.strIsU16(s)) return Val.ofStr(Heap.fromHx(Heap.toHx(s).toLowerCase()));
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
				if (n <= 64) {
					var h:Int = 0x811c9dc5;
					for (i in 0...n) {
						var c = Mem.getU8(sd, i);
						if (c >= 65 && c <= 90) c += 32;
						Mem.setI8(dd, i, c);
						h = (h ^ c) * 16777619;
					}
					Mem.setI32(out, Val.STR_HASH, h == 0 ? 1 : h);
				} else {
					for (i in 0...n) {
						var c = Mem.getU8(sd, i);
						Mem.setI8(dd, i, (c >= 65 && c <= 90) ? c + 32 : c);
					}
				}
				return Val.ofStr(out);
			case B_STR_TOUPPER:
				var s = Heap.flat(toStrPtr(self));
				if (Heap.strIsU16(s)) return Val.ofStr(Heap.fromHx(Heap.toHx(s).toUpperCase()));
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
				if (n <= 64) {
					var h:Int = 0x811c9dc5;
					for (i in 0...n) {
						var c = Mem.getU8(sd, i);
						if (c >= 97 && c <= 122) c -= 32;
						Mem.setI8(dd, i, c);
						h = (h ^ c) * 16777619;
					}
					Mem.setI32(out, Val.STR_HASH, h == 0 ? 1 : h);
				} else {
					for (i in 0...n) {
						var c = Mem.getU8(sd, i);
						Mem.setI8(dd, i, (c >= 97 && c <= 122) ? c - 32 : c);
					}
				}
				return Val.ofStr(out);
			case B_STR_REPLACE | B_STR_REPLACEALL:
				var isAll = bid == B_STR_REPLACEALL;
				var sp = toStrPtr(self); if (hasExc) return Val.EXC();
				var findArg = argAt(args, argc, 0);
				if (RegExpRt.isRegExp(findArg)) {
					if (isAll && !RegExpRt.getEntryPtr(Val.asPtr(findArg)).global) {
						return throwError("TypeError", "String.prototype.replaceAll called with a non-global RegExp argument");
					}
					return RegExpRt.strReplace(sp, findArg, argAt(args, argc, 1));
				}
				var hs = Heap.toHx(sp);
				var fp = toStrPtr(findArg); if (hasExc) return Val.EXC();
				var find = Heap.toHx(fp);
				var repArg = argAt(args, argc, 1);
				var isFn = Val.isFn(repArg);
				var repStr = isFn ? "" : { var rp = toStrPtr(repArg); if (hasExc) return Val.EXC(); Heap.toHx(rp); };
				inline function expandRep(pos:Int):String {
					if (isFn) {
						var ca = Mem.stack(24);
						Mem.setI64(ca, 0, Val.ofStr(fp));
						Mem.setI64(ca, 8, Val.ofInt(pos));
						Mem.setI64(ca, 16, Val.ofStr(sp));
						var r = callJsFn(repArg, Val.UNDEF(), ca, 3);
						if (r == Val.EXC()) return "";
						var rs = toStrPtr(r);
						return hasExc ? "" : Heap.toHx(rs);
					}
					if (repStr.indexOf("$") < 0) return repStr;
					var sb = new StringBuf();
					var i = 0, rn = repStr.length;
					while (i < rn) {
						var ch = repStr.charCodeAt(i);
						if (ch == 36 && i + 1 < rn) {
							var nx = repStr.charCodeAt(i + 1);
							if (nx == 36) { sb.addChar(36); i += 2; continue; }
							if (nx == 38) { sb.add(find); i += 2; continue; }
							if (nx == 96) { sb.add(hs.substring(0, pos)); i += 2; continue; }
							if (nx == 39) { sb.add(hs.substring(pos + find.length)); i += 2; continue; }
						}
						sb.addChar(ch);
						i++;
					}
					return sb.toString();
				}
				if (!isAll) {
					var idx = find.length == 0 ? 0 : hs.indexOf(find);
					if (idx < 0) return Val.ofStr(sp);
					var r = expandRep(idx);
					if (hasExc) return Val.EXC();
					return Val.ofStr(Heap.fromHx(hs.substring(0, idx) + r + hs.substring(idx + find.length)));
				}
				var out = new StringBuf();
				if (find.length == 0) {
					for (p in 0...(hs.length + 1)) {
						var r = expandRep(p);
						if (hasExc) return Val.EXC();
						out.add(r);
						if (p < hs.length) out.addChar(hs.charCodeAt(p));
					}
				} else {
					var cur = 0;
					while (cur <= hs.length) {
						var idx = hs.indexOf(find, cur);
						if (idx < 0) { out.add(hs.substring(cur)); break; }
						out.add(hs.substring(cur, idx));
						var r = expandRep(idx);
						if (hasExc) return Val.EXC();
						out.add(r);
						cur = idx + find.length;
					}
				}
				return Val.ofStr(Heap.fromHx(out.toString()));
			case B_STR_REPEAT:
				var s = Heap.flat(toStrPtr(self));
				var cnt = toInt32(argAt(args, argc, 0));
				if (cnt <= 0) return Val.ofStr(Heap.emptyStr);
				var sl = Heap.strLen(s);
				var total = sl * cnt;
				if (Heap.strIsU16(s)) {
					var out = Heap.allocStrU16(total);
					var sd = s.add(Val.STR_DATA), dd = out.add(Val.STR_DATA);
					for (k in 0...cnt) for (i in 0...sl) Mem.setI16(dd, (k * sl + i) * 2, Mem.getU16(sd, i * 2));
					return Val.ofStr(out);
				}
				var out = Heap.allocStr(total);
				var sd = s.add(Val.STR_DATA), dd = out.add(Val.STR_DATA);
				for (k in 0...cnt) {
					for (i in 0...sl) Mem.setI8(dd, k * sl + i, Mem.getU8(sd, i));
				}
				return Val.ofStr(out);
			case B_STR_FROMCC:
				if (argc == 1) return Val.ofStr(Heap.makeStrCode(toInt32(Mem.getI64(args, 0)) & 0xFFFF));
				var buf = LibC.malloc(((argc + 4) * 2 : I64));
				for (i in 0...argc) Mem.setI16(buf, i * 2, toInt32(Mem.getI64(args, i * 8)) & 0xFFFF);
				var s = Heap.makeStrU16(buf, argc);
				LibC.free(buf);
				return Val.ofStr(s);
			case B_STR_CTOR:
				if (argc == 0) return Val.ofStr(Heap.emptyStr);
				var a0 = Mem.getI64(args, 0);
				if (Val.isSym(a0)) return Val.ofStr(symToStr(Val.asPtr(a0)));
				var sp = toStrPtr(a0);
				return hasExc ? Val.EXC() : Val.ofStr(sp);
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
				var ec = ProxyRt.hasAnyProxy && ProxyRt.isProxy(src) ? enumerableOwnKeys(src) : getOwnKeysArr(src);
				if (hasExc) return Val.EXC();
				// Clone so user mutations don't corrupt Shape.enumCache!
				var n = Mem.getI32(ec, Val.ARR_LEN);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var sd = Mem.getPtr(ec, Val.ARR_DATA), dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) Mem.setI64(dd, i * 8, Mem.getI64(sd, i * 8));
				return Val.ofArr(out);
			case B_OBJ_VALUES:
				var src = argAt(args, argc, 0);
				var ks = ProxyRt.hasAnyProxy && ProxyRt.isProxy(src) ? enumerableOwnKeys(src) : getOwnKeysArr(src);
				if (hasExc) return Val.EXC();
				var n = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) {
					var pv = getProp(src, Val.asPtr(Mem.getI64(kd, i * 8)));
					Mem.setI64(dd, i * 8, pv);
					Heap.writeBarrierVal(out, pv);
				}
				return Val.ofArr(out);
			case B_OBJ_ENTRIES:
				var src = argAt(args, argc, 0);
				var ks = ProxyRt.hasAnyProxy && ProxyRt.isProxy(src) ? enumerableOwnKeys(src) : getOwnKeysArr(src);
				if (hasExc) return Val.EXC();
				var n = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) {
					var kv = Mem.getI64(kd, i * 8);
					var pair = Heap.newArr(2, 2, Val.ELEM_VAL, arrProto);
					var pd = Mem.getPtr(pair, Val.ARR_DATA);
					Mem.setI64(pd, 0, kv);
					var pv = getProp(src, Val.asPtr(kv));
					Mem.setI64(pd, 8, pv);
					Heap.writeBarrierVal(pair, pv);
					Mem.setI64(dd, i * 8, Val.ofArr(pair));
					Heap.writeBarrierVal(out, Val.ofArr(pair));
				}
				return Val.ofArr(out);
			case B_OBJ_ASSIGN:
				var target = argAt(args, argc, 0);
				if (target == Val.NULL() || target == Val.UNDEF()) return throwError("TypeError", "Cannot convert undefined or null to object");
				if (!Val.isObj(target) && !Val.isFn(target) && !Val.isArr(target)) return target;
				for (k in 1...argc) {
					var src = Mem.getI64(args, k * 8);
					if (Val.isObj(src) || Val.isFn(src) || Val.isArr(src) || Val.isStr(src)) {
						var ks = getOwnKeysArr(src);
						var n = Mem.getI32(ks, Val.ARR_LEN);
						var kd = Mem.getPtr(ks, Val.ARR_DATA);
						for (i in 0...n) {
							var kp = Val.asPtr(Mem.getI64(kd, i * 8));
							var pv = getProp(src, kp);
							if (hasExc) return Val.EXC();
							setProp(target, kp, pv);
							if (hasExc) return Val.EXC();
						}
						if (Val.isObj(src)) {
							var syms = getOwnSymsArr(src);
							var sn = Mem.getI32(syms, Val.ARR_LEN);
							var sd = Mem.getPtr(syms, Val.ARR_DATA);
							for (i in 0...sn) {
								var kp = Val.asPtr(Mem.getI64(sd, i * 8));
								if (!isNonEnum(Val.asPtr(src), kp)) {
									var pv = getProp(src, kp);
									if (hasExc) return Val.EXC();
									setProp(target, kp, pv);
									if (hasExc) return Val.EXC();
								}
							}
						}
					}
				}
				return target;
			case B_OBJ_CREATE:
				var proto = argAt(args, argc, 0);
				if (proto != Val.NULL() && !Val.isObj(proto) && !Val.isArr(proto) && !Val.isFn(proto))
					return throwError("TypeError", "Object prototype may only be an Object or null: " + Heap.toHx(toStrPtr(proto)));
				var o = Heap.newObj(proto);
				// Object.create(null) is almost always a dictionary/hash-map!
				if (proto == Val.NULL()) Heap.objToDict(o);
				var props = argAt(args, argc, 1);
				if (props != Val.UNDEF()) return defineProperties(Val.ofObj(o), props);
				return Val.ofObj(o);
			case B_OBJ_HASOWN:
				var o = argAt(args, argc, 0);
				var k = toPropKey(argAt(args, argc, 1));
				if (hasExc) return Val.EXC();
				return Val.ofBool(hasOwnProp(o, k));
			case B_OBJ_IS:
				return Val.ofBool(sameValue(argAt(args, argc, 0), argAt(args, argc, 1)));
			case B_OBJ_HASOWNP:
				var k = toPropKey(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				return Val.ofBool(hasOwnProp(self, k));
			case B_OBJ_PROP_ENUM:
				if (self == Val.UNDEF() || self == Val.NULL()) return throwError("TypeError", "Cannot convert undefined or null to object");
				var kp = toPropKey(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				if (!hasOwnProp(self, kp)) return Val.FALSE();
				if (Val.isObj(self)) return Val.ofBool(!isNonEnum(Val.asPtr(self), kp));
				if (Val.isArr(self)) {
					if (kp == sLength) return Val.FALSE();
					var pr = Mem.getPtr(Val.asPtr(self), Val.ARR_PROPS);
					return Val.ofBool(pr.isNull() || !isNonEnum(pr, kp));
				}
				if (Val.isFn(self)) {
					var f = Val.asPtr(self);
					// (name, length while virtual, and prototype: not enumerable)
					if (fnVirtual(f, kp) || kp == sPrototype && fnHasProtoProp(f)) return Val.FALSE();
					var pr = Mem.getPtr(f, Val.FN_PROPS);
					return Val.ofBool(pr.isNull() || !isNonEnum(pr, kp));
				}
				return Val.TRUE();
			case B_OBJ_IS_PROTO_OF:
				if (self == Val.UNDEF() || self == Val.NULL()) return throwError("TypeError", "Cannot convert undefined or null to object");
				var v = argAt(args, argc, 0);
				if (!Val.isObj(v) && !Val.isArr(v) && !Val.isFn(v)) return Val.FALSE();
				var cur = getPrototypeOf(v);
				var depth = 0;
				while (depth < 64 && cur != Val.NULL() && cur != Val.UNDEF()) {
					if (cur == self) return Val.TRUE();
					cur = getPrototypeOf(cur);
					depth++;
				}
				return Val.FALSE();
			case B_OBJ_VALUEOF:
				return self;
			case B_OBJ_TOSTRING:
				if (self == Val.UNDEF()) return Val.ofStr(Heap.internHx("[object Undefined]"));
				if (self == Val.NULL()) return Val.ofStr(Heap.internHx("[object Null]"));
				if (!symToStringTag.isNull() && (Val.isObj(self) || Val.isArr(self) || Val.isFn(self) || Val.isSym(self) || Val.isBigInt(self))) {
					var tag = getProp(self, symToStringTag);
					if (hasExc) return Val.EXC();
					if (Val.isStr(tag)) return Val.ofStr(Heap.fromHx("[object " + Heap.toHx(Val.asPtr(tag)) + "]"));
				}
				if (Val.isArr(self)) return Val.ofStr(Heap.internHx("[object Array]"));
				if (Val.isStr(self)) return Val.ofStr(Heap.internHx("[object String]"));
				if (Val.isNum(self)) return Val.ofStr(Heap.internHx("[object Number]"));
				if (Val.isBool(self)) return Val.ofStr(Heap.internHx("[object Boolean]"));
				if (Val.isFn(self)) return Val.ofStr(Heap.internHx("[object Function]"));
				if (Val.isSym(self)) return Val.ofStr(Heap.internHx("[object Symbol]"));
				return Val.ofStr(Heap.internHx("[object Object]"));
			case B_OBJ_CTOR:
				var a = argAt(args, argc, 0);
				if (Val.isObj(a) || Val.isArr(a) || Val.isFn(a)) return a;
				return Val.ofObj(Heap.newObj(objProto));
			case B_OBJ_GETPROTO:
				var a = argAt(args, argc, 0);
				if (a == Val.UNDEF() || a == Val.NULL()) return throwError("TypeError", "Cannot convert undefined or null to object");
				return getPrototypeOf(a);
			case B_OBJ_SETPROTO:
				return setPrototypeOf(argAt(args, argc, 0), argAt(args, argc, 1), true);
			case B_OBJ_DEFPROP:
				var o = argAt(args, argc, 0);
				if (!Val.isObj(o) && !Val.isArr(o) && !Val.isFn(o)) return throwError("TypeError", "Object.defineProperty called on non-object");
				var k = toPropKey(argAt(args, argc, 1));
				if (hasExc) return Val.EXC();
				var desc = argAt(args, argc, 2);
				if (!Val.isObj(desc)) return throwError("TypeError", "Property description must be an object");
				return defineOwnProp(o, k, desc);
			case B_OBJ_DEFPROPS:
				var o = argAt(args, argc, 0);
				if (!Val.isObj(o) && !Val.isArr(o) && !Val.isFn(o)) return throwError("TypeError", "Object.defineProperties called on non-object");
				return defineProperties(o, argAt(args, argc, 1));
			case B_OBJ_GETDESC:
				var o = argAt(args, argc, 0);
				var k = toPropKey(argAt(args, argc, 1));
				if (hasExc) return Val.EXC();
				return getOwnDescObj(o, k);
			case B_OBJ_GETDESCS:
				var o = argAt(args, argc, 0);
				var res = Heap.newObj(objProto);
				var ks = getOwnKeysArr(o, true);
				var n = Mem.getI32(ks, Val.ARR_LEN);
				var kd = Mem.getPtr(ks, Val.ARR_DATA);
				for (i in 0...n) {
					var kp = Val.asPtr(Mem.getI64(kd, i * 8));
					var d = getOwnDescObj(o, kp);
					if (d != Val.UNDEF()) objSetOwn(res, kp, d);
				}
				var syms = getOwnSymsArr(o);
				var sn = Mem.getI32(syms, Val.ARR_LEN);
				var sd = Mem.getPtr(syms, Val.ARR_DATA);
				for (i in 0...sn) {
					var kp = Val.asPtr(Mem.getI64(sd, i * 8));
					var d = getOwnDescObj(o, kp);
					if (d != Val.UNDEF()) objSetOwn(res, kp, d);
				}
				return Val.ofObj(res);
			case B_OBJ_GETNAMES:
				var src = argAt(args, argc, 0);
				var ec = ProxyRt.hasAnyProxy && ProxyRt.isProxy(src) ? proxyKeysOf(src, false) : getOwnKeysArr(src, true);
				if (hasExc) return Val.EXC();
				var n = Mem.getI32(ec, Val.ARR_LEN);
				var out = Heap.newArr(n, n, Val.ELEM_VAL, arrProto);
				var sd = Mem.getPtr(ec, Val.ARR_DATA), dd = Mem.getPtr(out, Val.ARR_DATA);
				for (i in 0...n) Mem.setI64(dd, i * 8, Mem.getI64(sd, i * 8));
				return Val.ofArr(out);
			case B_OBJ_FREEZE | B_OBJ_SEAL:
				var a = argAt(args, argc, 0);
				if (Val.isObj(a)) setIntegrityLevel(Val.asPtr(a), bid == B_OBJ_FREEZE);
				else if (Val.isArr(a)) return arraySetIntegrity(Val.asPtr(a), bid == B_OBJ_FREEZE);
				else if (Val.isFn(a)) fnSetIntegrity(Val.asPtr(a), bid == B_OBJ_FREEZE);
				return a;
			case B_OBJ_PREVENTEXT:
				var a = argAt(args, argc, 0);
				if (!Val.isObj(a) && !Val.isArr(a) && !Val.isFn(a)) return a;
				var r = ProxyRt.preventExtensions(a);
				if (r == Val.EXC()) return r;
				return r == Val.TRUE() ? a : throwError("TypeError", "Cannot prevent extensions");
			case B_OBJ_ISFROZEN | B_OBJ_ISSEALED:
				var a = argAt(args, argc, 0);
				if (Val.isArr(a)) return Val.ofBool(arrayTestIntegrity(Val.asPtr(a), bid == B_OBJ_ISFROZEN));
				if (Val.isFn(a)) return Val.ofBool(fnTestIntegrity(Val.asPtr(a), bid == B_OBJ_ISFROZEN));
				if (!Val.isObj(a)) return Val.TRUE();
				return Val.ofBool(testIntegrityLevel(Val.asPtr(a), bid == B_OBJ_ISFROZEN));
			case B_OBJ_ISEXT:
				var a = argAt(args, argc, 0);
				if (!Val.isObj(a) && !Val.isArr(a) && !Val.isFn(a)) return Val.FALSE();
				return ProxyRt.isExtensible(a);
			case B_OBJ_GETOWNSYMS:
				return Val.ofArr(getOwnSymsArr(argAt(args, argc, 0)));

			// ---- Symbol ----
			case B_SYM_CTOR:
				if (isCtorCall) return throwError("TypeError", "Symbol is not a constructor");
				var desc = Ptr.nil();
				if (argc > 0) {
					var a0 = Mem.getI64(args, 0);
					if (a0 != Val.UNDEF()) {
						desc = toStrPtr(a0);
						if (hasExc) return Val.EXC();
					}
				}
				return Val.ofSym(Heap.newSym(desc, Ptr.nil()));
			case B_SYM_FOR:
				var kp = toStrPtr(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				var ks = Heap.toHx(kp);
				var existing = symReg.get(ks);
				if (existing != null) return Val.ofSym(existing);
				var ik = Heap.internStr(kp);
				var sym = Heap.newSym(ik, ik);
				symReg.set(ks, sym);
				return Val.ofSym(sym);
			case B_SYM_KEYFOR:
				var a0 = argAt(args, argc, 0);
				if (!Val.isSym(a0)) return throwError("TypeError", "Symbol.keyFor requires a symbol");
				var gk = Mem.getPtr(Val.asPtr(a0), Val.SYM_GKEY);
				return gk.isNull() ? Val.UNDEF() : Val.ofStr(gk);
			case B_SYM_TOSTRING:
				if (!Val.isSym(self)) return throwError("TypeError", "Symbol.prototype.toString requires that 'this' be a Symbol");
				return Val.ofStr(symToStr(Val.asPtr(self)));
			case B_SYM_VALUEOF:
				if (!Val.isSym(self)) return throwError("TypeError", "Symbol.prototype.valueOf requires that 'this' be a Symbol");
				return self;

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
				if (hasExc) return Val.EXC();
				var da = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toNum(Mem.getI64(args, 0)) : 0.0;
				if (hasExc) return Val.EXC();
				var d = (da != da || da == 0.0) ? 0.0 : (da > 0 ? Math.ffloor(da) : Math.fceil(da));
				if (d < 0 || d > 100) return throwError("RangeError", "toFixed() digits argument must be between 0 and 100");
				if (f == 0.0) f = 0.0;
				return Val.ofStr(Heap.fromHx(helder.js.Numbers.fixedText(f, Std.int(d))));
			case B_NUM_TOEXP:
				var f = toNum(self);
				if (hasExc) return Val.EXC();
				var hasD = argc > 0 && argAt(args, argc, 0) != Val.UNDEF();
				var da = hasD ? toNum(Mem.getI64(args, 0)) : 0.0;
				if (hasExc) return Val.EXC();
				if (!Math.isFinite(f)) return Val.ofStr(Heap.fromHx(helder.js.Numbers.text(f)));
				var d = (da != da || da == 0.0) ? 0.0 : (da > 0 ? Math.ffloor(da) : Math.fceil(da));
				if (hasD && (d < 0 || d > 100)) return throwError("RangeError", "toExponential() argument must be between 0 and 100");
				if (f == 0.0) f = 0.0;
				return Val.ofStr(Heap.fromHx(helder.js.Numbers.exponentialText(f, hasD ? Std.int(d) : -1)));
			case B_NUM_TOPREC:
				var f = toNum(self);
				if (hasExc) return Val.EXC();
				if (f == 0.0) f = 0.0;
				if (argc == 0 || argAt(args, argc, 0) == Val.UNDEF()) return Val.ofStr(Heap.fromHx(helder.js.Numbers.text(f)));
				var da = toNum(Mem.getI64(args, 0));
				if (hasExc) return Val.EXC();
				if (!Math.isFinite(f)) return Val.ofStr(Heap.fromHx(helder.js.Numbers.text(f)));
				var d = (da != da || da == 0.0) ? 0.0 : (da > 0 ? Math.ffloor(da) : Math.fceil(da));
				if (d < 1 || d > 100) return throwError("RangeError", "toPrecision() argument must be between 1 and 100");
				return Val.ofStr(Heap.fromHx(helder.js.Numbers.precisionText(f, Std.int(d))));
			case B_NUM_TOSTRING:
				var f = toNum(self);
				if (hasExc) return Val.EXC();
				var hasR = argc > 0 && argAt(args, argc, 0) != Val.UNDEF();
				var ra = hasR ? toNum(argAt(args, argc, 0)) : 10.0;
				if (hasExc) return Val.EXC();
				var rad = (ra != ra || ra == 0.0) ? 0.0 : (ra > 0 ? Math.ffloor(ra) : Math.fceil(ra));
				if (rad < 2 || rad > 36) return throwError("RangeError", "toString() radix must be between 2 and 36");
				if (f == 0.0) f = 0.0;
				var rInt = Std.int(rad);
				if (rInt == 10) return Val.ofStr(Heap.fromHx(helder.js.Numbers.text(f)));
				return Val.ofStr(Heap.fromHx(helder.js.Numbers.radixText(f, rInt)));
			case B_NUM_CTOR:
				// (ToNumeric: a BigInt is its nearest number)
				if (argc == 0) return Val.ofInt(0);
				var n = toNumericVal(Mem.getI64(args, 0));
				return n == Val.EXC() ? n : Val.isBigInt(n) ? Val.ofNum(BigIntRt.toNumber(n)) : n;
			case B_SPECIES_GET:
				return self;
			case B_THROW_ERROR:
				var name = Heap.toHx(toStrPtr(argAt(args, argc, 1)));
				return switch Val.asInt(argAt(args, argc, 0)) {
					case 0: throwError("TypeError", "Assignment to constant variable '" + name + "'");
					case 2: throwError("ReferenceError", "Cannot access '" + name + "' before initialization");
					case 3: throwError("ReferenceError", "Unsupported reference to 'super'");
					case 4: throwError("TypeError", "The iterator does not provide a 'throw' method");
					case _: throwError("SyntaxError", "Identifier '" + name + "' has already been declared");
				}
			case B_BOOL_CTOR:
				return Val.ofBool(truthy(argAt(args, argc, 0)));
			case B_BOOL_TOSTR | B_BOOL_VALUEOF:
				// (thisBooleanValue)
				var b = Val.isBool(self) ? self : self == boolProto ? Val.FALSE() : Val.UNDEF();
				if (b == Val.UNDEF()) return throwError("TypeError", "Boolean.prototype." + (bid == B_BOOL_TOSTR ? "toString" : "valueOf") + " requires that 'this' be a Boolean");
				return bid == B_BOOL_VALUEOF ? b : Val.ofStr(Heap.internHx(b == Val.TRUE() ? "true" : "false"));
			case B_PARSE_INT:
				var sp = toStrPtr(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				var hs = Heap.toHx(sp);
				var rad = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0;
				if (hasExc) return Val.EXC();
				return Val.ofNum(helder.js.Numbers.parseInteger(hs, rad));
			case B_PARSE_FLOAT:
				var sp = toStrPtr(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				return Val.ofNum(helder.js.Numbers.parseDecimalPrefix(Heap.toHx(sp)));

			// ---- JSON ----
			case B_JSON_STRINGIFY:
				var v = argAt(args, argc, 0);
				var repl = argAt(args, argc, 1);
				var space = argAt(args, argc, 2);
				// Setup replacer
				jReplFn = (0 : I64);
				jReplList = null;
				if (Val.isFn(repl)) {
					jReplFn = repl;
				} else if (Val.isArr(repl)) {
					var ra = Val.asPtr(repl);
					var rn = Mem.getI32(ra, Val.ARR_LEN);
					var list:Array<Ptr> = [];
					var seen = new Map<String, Bool>();
					for (i in 0...rn) {
						var it = Heap.arrGet(ra, i);
						if (Val.isStr(it) || Val.isNum(it)) {
							var ks = Heap.internStr(toStrPtr(it));
							var hs = Heap.toHx(ks);
							if (!seen.exists(hs)) { seen.set(hs, true); list.push(ks); }
						}
					}
					jReplList = list;
				}
				// Setup gap/space
				jGap = Heap.emptyStr;
				if (Val.isNum(space)) {
					var sc = toInt32(space);
					if (sc > 10) sc = 10;
					if (sc > 0) {
						var gs = Heap.allocStr(sc);
						for (i in 0...sc) Mem.setI8(gs, Val.STR_DATA + i, 32);
						jGap = gs;
					}
				} else if (Val.isStr(space)) {
					var sp = Val.asPtr(space);
					var sl = Heap.strLen(sp);
					jGap = sl > 10 ? Heap.strSlice(sp, 0, 10) : sp;
				}
				// Wrap root in holder {"": v} per ECMA-262 25.5.2
				var holder = Heap.newObj(objProto);
				objSetOwn(holder, Heap.emptyStr, v);
				var rootVal = jsonTransform(Val.ofObj(holder), Heap.emptyStr, v);
				if (hasExc || rootVal == Val.EXC()) { jReplFn = (0 : I64); jReplList = null; return Val.EXC(); }
				if (jsonIsOmitted(rootVal)) { jReplFn = (0 : I64); jReplList = null; return Val.UNDEF(); }
				jpos = 0;
				jWide = false;
				jsonActive.resize(0);
				jsonStringifyVal(rootVal, 0);
				jReplFn = (0 : I64);
				jReplList = null;
				if (hasExc) return Val.EXC();
				return Val.ofStr(jWide ? Heap.makeStrU16(jbuf, jpos) : Heap.makeStrBytes(jbuf, jpos));
			case B_JSON_PARSE:
				var s = Heap.flat(toStrPtr(argAt(args, argc, 0)));
				if (hasExc) return Val.EXC();
				jpStr = s;
				jpData = s.add(Val.STR_DATA);
				jpU16 = Heap.strIsU16(s);
				jpPos = 0;
				jpLen = Heap.strLen(s);
				var res = jpParseVal();
				if (res == Val.EXC()) return res;
				jpSkipWs();
				if (jpPos != jpLen) return throwError("SyntaxError", "Unexpected trailing characters in JSON");
				var rev = argAt(args, argc, 1);
				if (Val.isFn(rev)) {
					var root = Heap.newObj(objProto);
					objSetOwn(root, Heap.emptyStr, res);
					res = jpInternalize(Val.ofObj(root), Heap.emptyStr, rev);
					if (res == Val.EXC() || hasExc) return Val.EXC();
				}
				return res;

			// ---- Errors ----
			case B_ERR_CTOR | B_TYPEERR_CTOR | B_RANGEERR_CTOR | B_REFERR_CTOR | B_SYNERR_CTOR | B_EVALERR_CTOR | B_URIERR_CTOR | B_AGGERR_CTOR:
				// (the NativeError and AggregateError constructors: OrdinaryCreateFromConstructor, then the message,
				// InstallErrorCause, and AggregateError's errors)
				var own = switch bid {
					case B_TYPEERR_CTOR: typeErrProto;
					case B_RANGEERR_CTOR: rangeErrProto;
					case B_REFERR_CTOR: refErrProto;
					case B_SYNERR_CTOR: syntaxErrProto;
					case B_EVALERR_CTOR: evalErrProto;
					case B_URIERR_CTOR: uriErrProto;
					case B_AGGERR_CTOR: aggErrProto;
					case _: errProto;
				};
				var proto = protoFromNewTarget(own);
				if (hasExc) return Val.EXC();
				var o = Heap.newObj(proto);
				var agg = bid == B_AGGERR_CTOR;
				var msgV = argAt(args, argc, agg ? 1 : 0);
				if (msgV != Val.UNDEF()) {
					var msg = toStrPtr(msgV);
					if (hasExc) return Val.EXC();
					defineOwnRaw(o, sMessage, Val.ofStr(msg), Val.A_HIDDEN);
				}
				var options = argAt(args, argc, agg ? 2 : 1);
				if (Val.isObj(options) || Val.isArr(options) || Val.isFn(options)) {
					var kCause = Heap.internHx("cause");
					var has = inOp(Val.ofStr(kCause), options);
					if (hasExc) return Val.EXC();
					if (has) {
						var cause = getProp(options, kCause);
						if (hasExc) return Val.EXC();
						defineOwnRaw(o, kCause, cause, Val.A_HIDDEN);
					}
				}
				if (agg) {
					var list = Heap.newArr(0, 8, Val.ELEM_VAL, arrProto);
					if (appendArr(Val.ofArr(list), argAt(args, argc, 0)) == Val.EXC()) return Val.EXC();
					defineOwnRaw(o, Heap.internHx("errors"), Val.ofArr(list), Val.A_HIDDEN);
				}
				return Val.ofObj(o);

			case B_ERR_TOSTR:
				// (Error.prototype.toString, 20.5.3.4)
				if (!Val.isObj(self) && !Val.isArr(self) && !Val.isFn(self)) return throwError("TypeError", "Error.prototype.toString called on non-object");
				var nv = getProp(self, sName);
				if (hasExc) return Val.EXC();
				var n = nv == Val.UNDEF() ? "Error" : { var sp = toStrPtr(nv); if (hasExc) return Val.EXC(); Heap.toHx(sp); };
				var mv = getProp(self, sMessage);
				if (hasExc) return Val.EXC();
				var m = mv == Val.UNDEF() ? "" : { var sp = toStrPtr(mv); if (hasExc) return Val.EXC(); Heap.toHx(sp); };
				return Val.ofStr(Heap.fromHx(n == "" ? m : m == "" ? n : n + ": " + m));

			// ---- Function.prototype ----
			case B_FN_TOSTR:
				if (!Val.isFn(self)) return throwError("TypeError", "Function.prototype.toString requires that 'this' be a Function");
				var fp = Val.asPtr(self);
				var pid = Mem.getI32(fp, Val.FN_PROTO_ID);
				var nmV = getProp(self, sName);
				var nm = Val.isStr(nmV) ? Heap.toHx(Val.asPtr(nmV)) : "";
				if (pid < 0) return Val.ofStr(Heap.fromHx("function " + nm + "() { [native code] }"));
				return Val.ofStr(Heap.fromHx("function " + nm + "() { }"));
			case B_FN_CALL:
				var recv = argAt(args, argc, 0);
				var n = argc > 1 ? argc - 1 : 0;
				if (Val.isFn(self)) {
					var fptr = Val.asPtr(self);
					var pid = Mem.getI32(fptr, Val.FN_PROTO_ID);
					if (pid < 0) {
						var prevFn = curBuiltinFn;
						curBuiltinFn = fptr;
						var br = callBuiltin(-(pid + 1), recv, n > 0 ? args.add(8) : Ptr.nil(), n);
						curBuiltinFn = prevFn;
						return br;
					}
				}
				return callJsFn(self, recv, n > 0 ? args.add(8) : Ptr.nil(), n);
			case B_FN_APPLY:
				var recv = argAt(args, argc, 0);
				var arrArg = argAt(args, argc, 1);
				if (argc < 2 || arrArg == Val.UNDEF() || arrArg == Val.NULL()) return callJsFn(self, recv, Ptr.nil(), 0);
				if (!Val.isArr(arrArg) && !Val.isObj(arrArg)) return throwError("TypeError", "CreateListFromArrayLike called on non-object");
				if (Val.isArr(arrArg)) {
					var a = Val.asPtr(arrArg);
					var n = Mem.getI32(a, Val.ARR_LEN);
					var buf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
					for (i in 0...n) Mem.setI64(buf, i * 8, Heap.arrGet(a, i));
					var r = callJsFn(self, recv, buf, n);
					if (n > 16) LibC.free(buf);
					return r;
				}
				var lv = getProp(arrArg, sLength);
				if (hasExc) return Val.EXC();
				var n = toInt32(lv);
				if (n <= 0) return callJsFn(self, recv, Ptr.nil(), 0);
				var buf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
				for (i in 0...n) {
					var ev = getElemSlow(arrArg, Val.ofInt(i), Ptr.nil());
					if (hasExc) { if (n > 16) LibC.free(buf); return Val.EXC(); }
					Mem.setI64(buf, i * 8, ev);
				}
				var r = callJsFn(self, recv, buf, n);
				if (n > 16) LibC.free(buf);
				return r;

			case B_FN_BIND:
				if (!Val.isFn(self)) return throwError("TypeError", "Function.prototype.bind called on non-function");
				var boundThis = argAt(args, argc, 0);
				var preN = argc > 1 ? argc - 1 : 0;
				var state = Heap.newArr(2 + preN, 2 + preN, Val.ELEM_VAL, arrProto);
				Heap.arrSet(state, 0, self);
				Heap.arrSet(state, 1, boundThis);
				for (i in 0...preN) Heap.arrSet(state, 2 + i, Mem.getI64(args, (1 + i) * 8));
				var targetArity = Mem.getI32(Val.asPtr(self), Val.FN_ARITY);
				var arity = targetArity > preN ? targetArity - preN : 0;
				var bfn = makeBoundNative(B_BOUND_CALL, arity, Val.ofArr(state));
				var nameV = getProp(self, sName);
				var bname = "bound " + (Val.isStr(nameV) ? Heap.toHx(Val.asPtr(nameV)) : "");
				setNativeName(bfn, bname);
				return bfn;

			case B_BOUND_CALL:
				var stateVal = Mem.getI64(curBuiltinFn, Val.FN_HOME);
				var state = Val.asPtr(stateVal);
				var target = Heap.arrGet(state, 0);
				var boundThis = Heap.arrGet(state, 1);
				var preN = Mem.getI32(state, Val.ARR_LEN) - 2;
				var ctor = isCtorCall;
				isCtorCall = false;
				if (preN <= 0) {
					return ctor ? Vm.callNew(target, args, argc) : Vm.callValue(target, boundThis, args, argc);
				}
				var tot = preN + argc;
				var buf = tot <= 16 ? Mem.stack(128) : LibC.malloc((tot * 8 : I64));
				for (i in 0...preN) Mem.setI64(buf, i * 8, Heap.arrGet(state, 2 + i));
				for (i in 0...argc) Mem.setI64(buf, (preN + i) * 8, Mem.getI64(args, i * 8));
				var r = ctor ? Vm.callNew(target, buf, tot) : Vm.callValue(target, boundThis, buf, tot);
				if (tot > 16) LibC.free(buf);
				return r;

			// ---- ArrayBuffer & DataView ----
			case B_AB_CTOR:
				var len = argc > 0 ? toInt32(Mem.getI64(args, 0)) : 0;
				if (hasExc) return Val.EXC();
				if (len < 0) return throwError("RangeError", "Invalid array buffer length");
				return makeArrayBuffer(len);
			case B_AB_ISVIEW:
				var a0 = argAt(args, argc, 0);
				if (Val.isArr(a0) && Mem.getI32(Val.asPtr(a0), Val.ARR_KIND) >= Val.ELEM_U8) return Val.TRUE();
				if (Val.isObj(a0) && Mem.getI64(Val.asPtr(a0), Val.OBJ_PROTO) == dvProto) return Val.TRUE();
				return Val.FALSE();
			case B_AB_SLICE:
				var ba = abBackingArr(self);
				if (ba.isNull()) return throwError("TypeError", "ArrayBuffer.prototype.slice called on non-ArrayBuffer");
				var n = Mem.getI32(ba, Val.ARR_LEN);
				var s = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n; if (e > n) e = n;
				var len = e > s ? e - s : 0;
				var outAb = makeArrayBuffer(len);
				if (len > 0) {
					var dst = Mem.getPtr(abBackingArr(outAb), Val.ARR_DATA);
					var src = Mem.getPtr(ba, Val.ARR_DATA).add(s);
					LibC.memcpy(dst, src, (len : I64));
				}
				return outAb;
			case B_DV_CTOR:
				var abVal = argAt(args, argc, 0);
				var ba = abBackingArr(abVal);
				if (ba.isNull()) return throwError("TypeError", "First argument to DataView constructor must be an ArrayBuffer");
				var total = Mem.getI32(ba, Val.ARR_LEN);
				var off = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0;
				if (off < 0 || off > total) return throwError("RangeError", "Start offset is outside the bounds of the buffer");
				var blen = argc > 2 && argAt(args, argc, 2) != Val.UNDEF() ? toInt32(argAt(args, argc, 2)) : (total - off);
				if (blen < 0 || off + blen > total) return throwError("RangeError", "Invalid DataView length");
				var dv = Heap.newObj(dvProto);
				objSetOwn(dv, sBuffer, abVal);
				objSetOwn(dv, sByteOffset, Val.ofInt(off));
				objSetOwn(dv, sByteLength, Val.ofInt(blen));
				return Val.ofObj(dv);
			case B_DV_GET_I8:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 1);
				if (hasExc) return Val.EXC();
				return Val.ofInt(Mem.getI8(p, 0));
			case B_DV_GET_U8:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 1);
				if (hasExc) return Val.EXC();
				return Val.ofInt(Mem.getU8(p, 0));
			case B_DV_GET_I16 | B_DV_GET_U16:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 2);
				if (hasExc) return Val.EXC();
				var le = argc > 1 && truthy(Mem.getI64(args, 8));
				var b0 = Mem.getU8(p, 0), b1 = Mem.getU8(p, 1);
				var u = le ? (b0 | (b1 << 8)) : ((b0 << 8) | b1);
				if (bid == B_DV_GET_I16 && u >= 32768) u -= 65536;
				return Val.ofInt(u);
			case B_DV_GET_I32 | B_DV_GET_U32:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 4);
				if (hasExc) return Val.EXC();
				var le = argc > 1 && truthy(Mem.getI64(args, 8));
				var b0 = Mem.getU8(p, 0), b1 = Mem.getU8(p, 1), b2 = Mem.getU8(p, 2), b3 = Mem.getU8(p, 3);
				var v32 = le ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3);
				if (bid == B_DV_GET_U32) return Val.ofNum(v32 < 0 ? (v32 : Float) + 4294967296.0 : (v32 : Float));
				return Val.ofInt(v32);
			case B_DV_GET_F32:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 4);
				if (hasExc) return Val.EXC();
				var le = argc > 1 && truthy(Mem.getI64(args, 8));
				if (le) return Val.ofDbl(Mem.getF32(p, 0));
				var b0 = Mem.getU8(p, 0), b1 = Mem.getU8(p, 1), b2 = Mem.getU8(p, 2), b3 = Mem.getU8(p, 3);
				var bits = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
				return Val.ofDbl(Mem.bitsF32(bits));
			case B_DV_GET_F64:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 8);
				if (hasExc) return Val.EXC();
				var le = argc > 1 && truthy(Mem.getI64(args, 8));
				if (le) return Val.ofDbl(Mem.getF64(p, 0));
				var tmp = Mem.stack(8);
				for (i in 0...8) Mem.setI8(tmp, 7 - i, Mem.getU8(p, i));
				return Val.ofDbl(Mem.getF64(tmp, 0));
			case B_DV_GET_BI64 | B_DV_GET_BU64:
				var off = toInt32(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				var p = dvDataPtr(self, off, 8);
				if (hasExc) return Val.EXC();
				var le = argc > 1 && truthy(Mem.getI64(args, 8));
				var tmp = Mem.stack(8);
				for (i in 0...8) Mem.setI8(tmp, le ? i : 7 - i, Mem.getU8(p, i));
				return BigIntRt.make(BigNum.ofInt64(Mem.getI64(tmp, 0), bid == B_DV_GET_BI64));
			case B_DV_SET_BI64 | B_DV_SET_BU64:
				// (the value is ToBigInt before the bounds are checked)
				var off = toInt32(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				var b = BigIntRt.toBigInt(argAt(args, argc, 1));
				if (b == Val.EXC() || hasExc) return Val.EXC();
				var p = dvDataPtr(self, off, 8);
				if (hasExc) return Val.EXC();
				var le = argc > 2 && truthy(Mem.getI64(args, 16));
				var tmp = Mem.stack(8);
				Mem.setI64(tmp, 0, BigNum.toInt64(BigIntRt.num(b)));
				for (i in 0...8) Mem.setI8(p, le ? i : 7 - i, Mem.getU8(tmp, i));
				return Val.UNDEF();
			case B_DV_SET_I8 | B_DV_SET_U8:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 1);
				if (hasExc) return Val.EXC();
				Mem.setI8(p, 0, toInt32(argAt(args, argc, 1)));
				return Val.UNDEF();
			case B_DV_SET_I16 | B_DV_SET_U16:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 2);
				if (hasExc) return Val.EXC();
				var iv = toInt32(argAt(args, argc, 1));
				var le = argc > 2 && truthy(Mem.getI64(args, 16));
				if (le) { Mem.setI8(p, 0, iv & 0xFF); Mem.setI8(p, 1, (iv >>> 8) & 0xFF); }
				else { Mem.setI8(p, 0, (iv >>> 8) & 0xFF); Mem.setI8(p, 1, iv & 0xFF); }
				return Val.UNDEF();
			case B_DV_SET_I32 | B_DV_SET_U32:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 4);
				if (hasExc) return Val.EXC();
				var iv = toInt32(argAt(args, argc, 1));
				var le = argc > 2 && truthy(Mem.getI64(args, 16));
				if (le) {
					Mem.setI8(p, 0, iv & 0xFF); Mem.setI8(p, 1, (iv >>> 8) & 0xFF);
					Mem.setI8(p, 2, (iv >>> 16) & 0xFF); Mem.setI8(p, 3, (iv >>> 24) & 0xFF);
				} else {
					Mem.setI8(p, 0, (iv >>> 24) & 0xFF); Mem.setI8(p, 1, (iv >>> 16) & 0xFF);
					Mem.setI8(p, 2, (iv >>> 8) & 0xFF); Mem.setI8(p, 3, iv & 0xFF);
				}
				return Val.UNDEF();
			case B_DV_SET_F32:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 4);
				if (hasExc) return Val.EXC();
				var f = toNum(argAt(args, argc, 1));
				var le = argc > 2 && truthy(Mem.getI64(args, 16));
				if (le) { Mem.setF32(p, 0, f); return Val.UNDEF(); }
				var bits = Mem.f32Bits(f);
				Mem.setI8(p, 0, (bits >>> 24) & 0xFF); Mem.setI8(p, 1, (bits >>> 16) & 0xFF);
				Mem.setI8(p, 2, (bits >>> 8) & 0xFF); Mem.setI8(p, 3, bits & 0xFF);
				return Val.UNDEF();
			case B_DV_SET_F64:
				var p = dvDataPtr(self, toInt32(argAt(args, argc, 0)), 8);
				if (hasExc) return Val.EXC();
				var f = toNum(argAt(args, argc, 1));
				var le = argc > 2 && truthy(Mem.getI64(args, 16));
				if (le) { Mem.setF64(p, 0, f); return Val.UNDEF(); }
				var tmp = Mem.stack(8);
				Mem.setF64(tmp, 0, f);
				for (i in 0...8) Mem.setI8(p, i, Mem.getU8(tmp, 7 - i));
				return Val.UNDEF();

			// ---- TypedArrays ----
			case B_TA_I32 | B_TA_F64 | B_TA_U8 | B_TA_U8C | B_TA_U32 | B_TA_I8 | B_TA_I16 | B_TA_U16 | B_TA_F32 | B_TA_I64 | B_TA_U64:
				var kind = switch bid {
					case B_TA_I64: Val.ELEM_I64;
					case B_TA_U64: Val.ELEM_U64;
					case B_TA_I32: Val.ELEM_I32;
					case B_TA_F64: Val.ELEM_F64;
					case B_TA_U8:  Val.ELEM_U8;
					case B_TA_U8C: Val.ELEM_U8C;
					case B_TA_U32: Val.ELEM_U32;
					case B_TA_I8:  Val.ELEM_I8;
					case B_TA_I16: Val.ELEM_I16;
					case B_TA_U16: Val.ELEM_U16;
					case _:        Val.ELEM_F32;
				};
				var bpe = Heap.elemSize(kind);
				var a0 = argAt(args, argc, 0);
				var ba = abBackingArr(a0);
				if (!ba.isNull()) {
					var total = Mem.getI32(ba, Val.ARR_LEN);
					var off = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : 0;
					if (off < 0 || off > total || (off % bpe) != 0) return throwError("RangeError", "Start offset of TypedArray must be a multiple of BYTES_PER_ELEMENT");
					var len:Int;
					if (argc > 2 && argAt(args, argc, 2) != Val.UNDEF()) {
						len = toInt32(argAt(args, argc, 2));
						if (len < 0 || off + len * bpe > total) return throwError("RangeError", "Invalid typed array length");
					} else {
						if (((total - off) % bpe) != 0) return throwError("RangeError", "Byte length of TypedArray must be a multiple of BYTES_PER_ELEMENT");
						len = Std.int((total - off) / bpe);
					}
					var dptr = Mem.getPtr(ba, Val.ARR_DATA).add(off);
					return Val.ofArr(Heap.newArrView(len, kind, dptr, typedProtoFor(kind), a0, off, len * bpe));
				}
				if (Val.isArr(a0)) {
					var src = Val.asPtr(a0);
					var len = Mem.getI32(src, Val.ARR_LEN);
					var out = Heap.newArr(len, len, kind, typedProtoFor(kind));
					for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(src, i));
					return Val.ofArr(out);
				}
				if (Val.isObj(a0)) {
					var hasIt = Val.isFn(getProp(a0, symIterator));
					if (hasExc) return Val.EXC();
					if (hasIt) {
						var tmp = Heap.newArr(0, 8, Val.ELEM_VAL, arrProto);
						if (appendArr(Val.ofArr(tmp), a0) == Val.EXC()) return Val.EXC();
						var len = Mem.getI32(tmp, Val.ARR_LEN);
						var out = Heap.newArr(len, len, kind, typedProtoFor(kind));
						for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(tmp, i));
						return Val.ofArr(out);
					}
				}
				var len = toInt32(a0);
				if (len < 0) len = 0;
				return Val.ofArr(Heap.newArr(len, len, kind, typedProtoFor(kind)));
			case B_TA_ABSTRACT:
				return throwError("TypeError", "Abstract class TypedArray not directly constructable");
			case B_TA_GET_BUFFER | B_TA_GET_BYTELEN | B_TA_GET_BYTEOFF | B_TA_GET_LENGTH | B_TA_GET_TAG:
				var isTa = Val.isArr(self) && Mem.getI32(Val.asPtr(self), Val.ARR_KIND) >= Val.ELEM_U8;
				// (@@toStringTag answers undefined for anything else; the others require a typed array)
				if (!isTa) return bid == B_TA_GET_TAG ? Val.UNDEF() : throwError("TypeError", "Method %TypedArray%.prototype getter called on incompatible receiver");
				var a = Val.asPtr(self);
				var kind = Mem.getI32(a, Val.ARR_KIND);
				return switch bid {
					case B_TA_GET_BUFFER: ensureArrBuffer(a);
					case B_TA_GET_BYTELEN: Val.ofInt(Mem.getI32(a, Val.ARR_LEN) * Heap.elemSize(kind));
					case B_TA_GET_BYTEOFF: Val.ofInt((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0 ? Mem.getI32(a, Val.ARR_BYTE_OFF) : 0);
					case B_TA_GET_LENGTH: Val.ofInt(Mem.getI32(a, Val.ARR_LEN));
					case _: Val.ofStr(Heap.internHx(typedKindNames[kind]));
				};
			case B_TA_SUBARRAY:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var s = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n; if (e > n) e = n;
				var len = e > s ? e - s : 0;
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var bpe = Heap.elemSize(kind);
				var abVal = ensureArrBuffer(a);
				var baseOff = Mem.getI32(a, Val.ARR_BYTE_OFF);
				var newOff = baseOff + s * bpe;
				var dptr = Mem.getPtr(a, Val.ARR_DATA).add(s * bpe);
				return Val.ofArr(Heap.newArrView(len, kind, dptr, typedProtoFor(kind), abVal, newOff, len * bpe));
			case B_TA_SLICE:
				if (!Val.isArr(self)) return self;
				var a = Val.asPtr(self);
				var n = Mem.getI32(a, Val.ARR_LEN);
				var s = argc > 0 && argAt(args, argc, 0) != Val.UNDEF() ? toInt32(argAt(args, argc, 0)) : 0;
				var e = argc > 1 && argAt(args, argc, 1) != Val.UNDEF() ? toInt32(argAt(args, argc, 1)) : n;
				if (s < 0) s = n + s < 0 ? 0 : n + s;
				if (e < 0) e = n + e < 0 ? 0 : n + e;
				if (s > n) s = n; if (e > n) e = n;
				var len = e > s ? e - s : 0;
				var kind = Mem.getI32(a, Val.ARR_KIND);
				var out = Heap.newArr(len, len, kind, typedProtoFor(kind));
				for (i in 0...len) Heap.arrSet(out, i, Heap.arrGet(a, s + i));
				return Val.ofArr(out);
			case B_TA_SET:
				if (!Val.isArr(self)) return Val.UNDEF();
				var dst = Val.asPtr(self);
				var src = argAt(args, argc, 0);
				var off = argc > 1 ? toInt32(argAt(args, argc, 1)) : 0;
				if (off < 0) return throwError("RangeError", "offset is out of bounds");
				if (Val.isArr(src)) {
					var sa = Val.asPtr(src);
					var n = Mem.getI32(sa, Val.ARR_LEN);
					if (off + n > Mem.getI32(dst, Val.ARR_LEN)) return throwError("RangeError", "offset is out of bounds");
					var dk = Mem.getI32(dst, Val.ARR_KIND);
					var sk = Mem.getI32(sa, Val.ARR_KIND);
					if (dk == sk && n > 0) {
						var bpe = Heap.elemSize(dk);
						LibC.memmove(Mem.getPtr(dst, Val.ARR_DATA).add(off * bpe), Mem.getPtr(sa, Val.ARR_DATA), (n * bpe : I64));
					} else {
						// Copy via temp buffer if same backing ArrayBuffer to handle overlap cleanly
						for (i in 0...n) Heap.arrSet(dst, off + i, Heap.arrGet(sa, i));
					}
				}
				return Val.UNDEF();

			// ---- Map & Set ----
			// ---- Iterators ----
			case B_ITER_SELF:
				return self;
			case B_ITER_NEXT:
				if (!Val.isObj(self)) return throwError("TypeError", "Iterator.prototype.next called on non-object");
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isCell(st)) return throwError("TypeError", "Incompatible receiver for Iterator.prototype.next");
				var v = builtinIterNext(Val.asPtr(st));
				var res = Heap.newObj(objProto);
				if (v == Val.HOLE()) {
					objSetOwn(res, sValue, Val.UNDEF());
					objSetOwn(res, sDone, Val.TRUE());
				} else {
					objSetOwn(res, sValue, v);
					objSetOwn(res, sDone, Val.FALSE());
				}
				return Val.ofObj(res);
			case B_ARR_VALUES:
				return makeIterObj(self, 0);
			case B_ARR_KEYS:
				return makeIterObj(self, 1);
			case B_ARR_ENTRIES:
				return makeIterObj(self, 2);
			case B_STR_ITER:
				var sp = toStrPtr(self); if (hasExc) return Val.EXC();
				return makeIterObj(Val.ofStr(sp), 3);

			// ---- Map / Set (full SameValueZero any-value keys + insertion order + iterators) ----
			case B_MAP_CTOR:
				var o = Heap.newObj(mapProto);
				var st = makeMapState();
				objSetOwn(o, symIterState, Val.ofArr(st));
				var mv = Val.ofObj(o);
				if (argc > 0) {
					var init = Mem.getI64(args, 0);
					if (init != Val.UNDEF() && init != Val.NULL()) {
						var itVal = forOfStart(init);
						if (itVal == Val.EXC() || hasExc) return Val.EXC();
						var ka = Val.asPtr(Heap.arrGet(st, 1));
						var va = Val.asPtr(Heap.arrGet(st, 2));
						var sz = 0;
						while (true) {
							var pair = forOfNext(itVal);
							if (pair == Val.EXC() || hasExc) return Val.EXC();
							if (pair == Val.HOLE()) break;
							if (!Val.isObj(pair) && !Val.isArr(pair)) {
								iteratorClose(itVal);
								return throwError("TypeError", "Iterator value is not an entry object");
							}
							var k = getElemIC(pair, Val.ofInt(0), Ptr.nil()); if (hasExc) { iteratorClose(itVal); return Val.EXC(); }
							var v = getElemIC(pair, Val.ofInt(1), Ptr.nil()); if (hasExc) { iteratorClose(itVal); return Val.EXC(); }
							var idx = mapFindIdx(ka, k);
							if (idx >= 0) {
								Heap.arrSet(va, idx, v);
							} else {
								Heap.arrPush(ka, k);
								Heap.arrPush(va, v);
								sz++;
							}
						}
						Mem.setI64(Mem.getPtr(st, Val.ARR_DATA), 0, Val.ofInt(sz));
					}
				}
				return mv;
			case B_MAP_GET:
				if (!Val.isObj(self)) return Val.UNDEF();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return Val.UNDEF();
				var sa = Val.asPtr(st);
				var idx = mapFindIdx(Val.asPtr(Heap.arrGet(sa, 1)), argAt(args, argc, 0));
				return idx >= 0 ? Heap.arrGet(Val.asPtr(Heap.arrGet(sa, 2)), idx) : Val.UNDEF();
			case B_MAP_SET:
				if (!Val.isObj(self)) return self;
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return self;
				var sa = Val.asPtr(st);
				var ka = Val.asPtr(Heap.arrGet(sa, 1));
				var va = Val.asPtr(Heap.arrGet(sa, 2));
				var k = argAt(args, argc, 0);
				var v = argAt(args, argc, 1);
				var idx = mapFindIdx(ka, k);
				if (idx >= 0) {
					Heap.arrSet(va, idx, v);
				} else {
					Heap.arrPush(ka, k);
					Heap.arrPush(va, v);
					var sd = Mem.getPtr(sa, Val.ARR_DATA);
					Mem.setI64(sd, 0, Val.ofInt(Val.asInt(Mem.getI64(sd, 0)) + 1));
				}
				return self;
			case B_MAP_HAS:
				if (!Val.isObj(self)) return Val.FALSE();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return Val.FALSE();
				return Val.ofBool(mapFindIdx(Val.asPtr(Heap.arrGet(Val.asPtr(st), 1)), argAt(args, argc, 0)) >= 0);
			case B_MAP_DEL:
				if (!Val.isObj(self)) return Val.FALSE();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return Val.FALSE();
				var sa = Val.asPtr(st);
				var ka = Val.asPtr(Heap.arrGet(sa, 1));
				var va = Val.asPtr(Heap.arrGet(sa, 2));
				var idx = mapFindIdx(ka, argAt(args, argc, 0));
				if (idx < 0) return Val.FALSE();
				Mem.setI64(Mem.getPtr(ka, Val.ARR_DATA), idx * 8, Val.HOLE());
				Mem.setI64(Mem.getPtr(va, Val.ARR_DATA), idx * 8, Val.HOLE());
				var sd = Mem.getPtr(sa, Val.ARR_DATA);
				Mem.setI64(sd, 0, Val.ofInt(Val.asInt(Mem.getI64(sd, 0)) - 1));
				return Val.TRUE();
			case B_MAP_CLEAR:
				if (Val.isObj(self)) {
					var st = objGetOwn(Val.asPtr(self), symIterState);
					if (Val.isArr(st)) {
						var sa = Val.asPtr(st);
						Mem.setI32(Val.asPtr(Heap.arrGet(sa, 1)), Val.ARR_LEN, 0);
						Mem.setI32(Val.asPtr(Heap.arrGet(sa, 2)), Val.ARR_LEN, 0);
						Mem.setI64(Mem.getPtr(sa, Val.ARR_DATA), 0, Val.ofInt(0));
					}
				}
				return Val.UNDEF();
			case B_MAP_FOREACH:
				if (!Val.isObj(self)) return Val.UNDEF();
				var fn = argAt(args, argc, 0);
				if (!Val.isFn(fn)) return throwError("TypeError", "Map.prototype.forEach callback is not a function");
				var thisArg = argc > 1 ? argAt(args, argc, 1) : Val.UNDEF();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (Val.isArr(st)) {
					var sa = Val.asPtr(st);
					var ka = Val.asPtr(Heap.arrGet(sa, 1));
					var va = Val.asPtr(Heap.arrGet(sa, 2));
					var a3 = Mem.stack(24);
					var i = 0;
					while (i < Mem.getI32(ka, Val.ARR_LEN)) {
						var k = Mem.getI64(Mem.getPtr(ka, Val.ARR_DATA), i * 8);
						if (k != Val.HOLE()) {
							Mem.setI64(a3, 0, Mem.getI64(Mem.getPtr(va, Val.ARR_DATA), i * 8));
							Mem.setI64(a3, 8, k);
							Mem.setI64(a3, 16, self);
							if (callJsFn(fn, thisArg, a3, 3) == Val.EXC()) return Val.EXC();
						}
						i++;
					}
				}
				return Val.UNDEF();
			case B_MAP_ENTRIES:
				return makeIterObj(self, 4);
			case B_MAP_KEYS:
				return makeIterObj(self, 5);
			case B_MAP_VALUES:
				return makeIterObj(self, 6);
			case B_SET_CTOR:
				var o = Heap.newObj(setProto);
				var st = makeMapState();
				objSetOwn(o, symIterState, Val.ofArr(st));
				var sv = Val.ofObj(o);
				if (argc > 0) {
					var init = Mem.getI64(args, 0);
					if (init != Val.UNDEF() && init != Val.NULL()) {
						var itVal = forOfStart(init);
						if (itVal == Val.EXC() || hasExc) return Val.EXC();
						var ka = Val.asPtr(Heap.arrGet(st, 1));
						var sz = 0;
						while (true) {
							var v = forOfNext(itVal);
							if (v == Val.EXC() || hasExc) return Val.EXC();
							if (v == Val.HOLE()) break;
							if (mapFindIdx(ka, v) < 0) {
								Heap.arrPush(ka, v);
								sz++;
							}
						}
						Mem.setI64(Mem.getPtr(st, Val.ARR_DATA), 0, Val.ofInt(sz));
					}
				}
				return sv;
			case B_SET_ADD:
				if (!Val.isObj(self)) return self;
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return self;
				var sa = Val.asPtr(st);
				var ka = Val.asPtr(Heap.arrGet(sa, 1));
				var v = argAt(args, argc, 0);
				if (mapFindIdx(ka, v) < 0) {
					Heap.arrPush(ka, v);
					var sd = Mem.getPtr(sa, Val.ARR_DATA);
					Mem.setI64(sd, 0, Val.ofInt(Val.asInt(Mem.getI64(sd, 0)) + 1));
				}
				return self;
			case B_SET_HAS:
				if (!Val.isObj(self)) return Val.FALSE();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return Val.FALSE();
				return Val.ofBool(mapFindIdx(Val.asPtr(Heap.arrGet(Val.asPtr(st), 1)), argAt(args, argc, 0)) >= 0);
			case B_SET_DEL:
				if (!Val.isObj(self)) return Val.FALSE();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (!Val.isArr(st)) return Val.FALSE();
				var sa = Val.asPtr(st);
				var ka = Val.asPtr(Heap.arrGet(sa, 1));
				var idx = mapFindIdx(ka, argAt(args, argc, 0));
				if (idx < 0) return Val.FALSE();
				Mem.setI64(Mem.getPtr(ka, Val.ARR_DATA), idx * 8, Val.HOLE());
				var sd = Mem.getPtr(sa, Val.ARR_DATA);
				Mem.setI64(sd, 0, Val.ofInt(Val.asInt(Mem.getI64(sd, 0)) - 1));
				return Val.TRUE();
			case B_SET_CLEAR:
				if (Val.isObj(self)) {
					var st = objGetOwn(Val.asPtr(self), symIterState);
					if (Val.isArr(st)) {
						var sa = Val.asPtr(st);
						Mem.setI32(Val.asPtr(Heap.arrGet(sa, 1)), Val.ARR_LEN, 0);
						Mem.setI64(Mem.getPtr(sa, Val.ARR_DATA), 0, Val.ofInt(0));
					}
				}
				return Val.UNDEF();
			case B_SET_FOREACH:
				if (!Val.isObj(self)) return Val.UNDEF();
				var fn = argAt(args, argc, 0);
				if (!Val.isFn(fn)) return throwError("TypeError", "Set.prototype.forEach callback is not a function");
				var thisArg = argc > 1 ? argAt(args, argc, 1) : Val.UNDEF();
				var st = objGetOwn(Val.asPtr(self), symIterState);
				if (Val.isArr(st)) {
					var sa = Val.asPtr(st);
					var ka = Val.asPtr(Heap.arrGet(sa, 1));
					var a3 = Mem.stack(24);
					var i = 0;
					while (i < Mem.getI32(ka, Val.ARR_LEN)) {
						var k = Mem.getI64(Mem.getPtr(ka, Val.ARR_DATA), i * 8);
						if (k != Val.HOLE()) {
							Mem.setI64(a3, 0, k);
							Mem.setI64(a3, 8, k);
							Mem.setI64(a3, 16, self);
							if (callJsFn(fn, thisArg, a3, 3) == Val.EXC()) return Val.EXC();
						}
						i++;
					}
				}
				return Val.UNDEF();
			case B_SET_VALUES:
				return makeIterObj(self, 7);
			case B_SET_ENTRIES:
				return makeIterObj(self, 8);

			case B_STR_MATCH:
				var sp = toStrPtr(self); if (hasExc) return Val.EXC();
				return RegExpRt.strMatch(sp, argAt(args, argc, 0));
			case B_STR_SEARCH:
				var sp = toStrPtr(self); if (hasExc) return Val.EXC();
				return RegExpRt.strSearch(sp, argAt(args, argc, 0));

			// ---- RegExp ----
			case B_RX_CTOR:
				var pat = argAt(args, argc, 0);
				var flg = argAt(args, argc, 1);
				if (!isCtorCall && RegExpRt.isRegExp(pat) && flg == Val.UNDEF()) return pat;
				return RegExpRt.makeFromVals(pat, flg);
			case B_RX_EXEC:
				return RegExpRt.exec(self, argAt(args, argc, 0));
			case B_RX_TEST:
				return RegExpRt.test(self, argAt(args, argc, 0));
			case B_RX_TOSTRING:
				return RegExpRt.toString(self);
			case B_RX_COMPILE:
				return RegExpRt.recompile(self, argAt(args, argc, 0), argAt(args, argc, 1));

			// ---- Date & performance ----
			case B_DATE_CTOR:
				var ms:Float;
				if (argc == 0) {
					ms = Math.ffloor(haxe.Timer.stamp() * 1000.0);
				} else if (argc == 1) {
					var a0 = argAt(args, argc, 0);
					if (Val.isObj(a0) && (Mem.getU16(Val.asPtr(a0), -2) & RegExpRt.OBJ_FLAG_DATE) != 0) {
						ms = getDateMs(a0);
					} else if (Val.isStr(a0)) {
						var s = Heap.toHx(Val.asPtr(a0));
						#if !helder_jit3
						ms = helder.js.Dates.parse(s);
						#else
						ms = try Date.fromString(s).getTime() catch (_:Dynamic) Math.NaN;
						#end
					} else {
						ms = toNum(a0);
						if (hasExc) return Val.EXC();
						ms = (ms != ms || !Math.isFinite(ms)) ? Math.NaN : Math.ffloor(ms);
					}
				} else {
					var y = Std.int(toNum(argAt(args, argc, 0)));
					if (y >= 0 && y <= 99) y += 1900;
					var m = Std.int(toNum(argAt(args, argc, 1)));
					var d = argc > 2 ? Std.int(toNum(argAt(args, argc, 2))) : 1;
					var hh = argc > 3 ? Std.int(toNum(argAt(args, argc, 3))) : 0;
					var mm = argc > 4 ? Std.int(toNum(argAt(args, argc, 4))) : 0;
					var ss = argc > 5 ? Std.int(toNum(argAt(args, argc, 5))) : 0;
					var msv = argc > 6 ? toNum(argAt(args, argc, 6)) : 0.0;
					ms = new Date(y, m, d, hh, mm, ss).getTime() + msv;
				}
				if (!isCtorCall) {
					return Val.ofStr(Heap.fromHx(Date.fromTime(Math.ffloor(haxe.Timer.stamp() * 1000.0)).toString()));
				}
				return makeDateObj(ms);
			case B_DATE_GETTIME:
				if (!Val.isObj(self) || (Mem.getU16(Val.asPtr(self), -2) & RegExpRt.OBJ_FLAG_DATE) == 0) {
					return throwError("TypeError", "this is not a Date object.");
				}
				return Val.ofNum(getDateMs(self));
			case B_DATE_TOSTRING:
				if (!Val.isObj(self) || (Mem.getU16(Val.asPtr(self), -2) & RegExpRt.OBJ_FLAG_DATE) == 0) {
					return throwError("TypeError", "this is not a Date object.");
				}
				var ms = getDateMs(self);
				if (ms != ms || !Math.isFinite(ms)) return Val.ofStr(Heap.fromHx("Invalid Date"));
				return Val.ofStr(Heap.fromHx(Date.fromTime(ms).toString()));
			case B_DATE_ISO:
				if (!Val.isObj(self) || (Mem.getU16(Val.asPtr(self), -2) & RegExpRt.OBJ_FLAG_DATE) == 0)
					return throwError("TypeError", "this is not a Date object.");
				var ms = getDateMs(self);
				if (ms != ms || !Math.isFinite(ms)) return throwError("RangeError", "Invalid time value");
				var d = Date.fromTime(ms);
				inline function p2(n:Int) return n < 10 ? "0" + n : Std.string(n);
				inline function p3(n:Int) return n < 10 ? "00" + n : (n < 100 ? "0" + n : Std.string(n));
				var msi = Std.int(ms % 1000.0);
				if (msi < 0) msi += 1000;
				return Val.ofStr(Heap.fromHx(d.getUTCFullYear() + "-" + p2(d.getUTCMonth() + 1) + "-" + p2(d.getUTCDate())
					+ "T" + p2(d.getUTCHours()) + ":" + p2(d.getUTCMinutes()) + ":" + p2(d.getUTCSeconds()) + "." + p3(msi) + "Z"));
			case B_DATE_PART:
				if (!Val.isObj(self) || (Mem.getU16(Val.asPtr(self), -2) & RegExpRt.OBJ_FLAG_DATE) == 0)
					return throwError("TypeError", "this is not a Date object.");
				var ms = getDateMs(self);
				if (ms != ms || !Math.isFinite(ms)) return Val.CANON_NAN();
				var kind = Val.asInt(Mem.getI64(curBuiltinFn, Val.FN_HOME));
				var d = Date.fromTime(ms);
				if (d == null) return Val.CANON_NAN();
				var msi = Std.int(ms % 1000.0);
				if (msi < 0) msi += 1000;
				return Val.ofInt(switch kind {
					case 0: d.getFullYear();
					case 1: d.getMonth();
					case 2: d.getDate();
					case 3: d.getDay();
					case 4: d.getHours();
					case 5: d.getMinutes();
					case 6: d.getSeconds();
					case 7: msi;
					case 8: d.getUTCFullYear();
					case 9: d.getUTCMonth();
					case 10: d.getUTCDate();
					case 11: d.getUTCDay();
					case 12: d.getUTCHours();
					case 13: d.getUTCMinutes();
					case 14: d.getUTCSeconds();
					case 15: msi;
					case 16: d.getTimezoneOffset();
					default: 0;
				});
			case B_DATE_PARSE:
				if (argc == 0) return Val.CANON_NAN();
				var s = toStrPtr(Mem.getI64(args, 0));
				if (hasExc) return Val.EXC();
				#if !helder_jit3
				return Val.ofNum(helder.js.Dates.parse(Heap.toHx(s)));
				#else
				return Val.ofNum(try Date.fromString(Heap.toHx(s)).getTime() catch (_:Dynamic) Math.NaN);
				#end
			case B_DATE_UTC:
				if (argc == 0) return Val.CANON_NAN();
				var y = toNum(argAt(args, argc, 0));
				var mo = argc > 1 ? toNum(argAt(args, argc, 1)) : 0.0;
				var da = argc > 2 ? toNum(argAt(args, argc, 2)) : 1.0;
				var h = argc > 3 ? toNum(argAt(args, argc, 3)) : 0.0;
				var mi = argc > 4 ? toNum(argAt(args, argc, 4)) : 0.0;
				var se = argc > 5 ? toNum(argAt(args, argc, 5)) : 0.0;
				var msv = argc > 6 ? toNum(argAt(args, argc, 6)) : 0.0;
				if (hasExc) return Val.EXC();
				if (y != y || mo != mo || da != da || h != h || mi != mi || se != se || msv != msv) return Val.CANON_NAN();
				var yi = Std.int(y);
				if (yi >= 0 && yi <= 99) yi += 1900;
				var dt = new Date(yi, Std.int(mo), Std.int(da), Std.int(h), Std.int(mi), Std.int(se));
				return Val.ofNum(dt.getTime() - dt.getTimezoneOffset() * 60000.0 + msv);
			case B_MATH_LOG1P:
				var x = toNum(argAt(args, argc, 0));
				return hasExc ? Val.EXC() : Val.ofNum(Math.log(1.0 + x));
			case B_MATH_EXPM1:
				var x = toNum(argAt(args, argc, 0));
				return hasExc ? Val.EXC() : Val.ofNum(Math.exp(x) - 1.0);
			case B_MATH_CBRT:
				var x = toNum(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				return Val.ofNum(x < 0 ? -Math.pow(-x, 1.0 / 3.0) : Math.pow(x, 1.0 / 3.0));
			case B_MATH_HYPOT:
				var sum = 0.0;
				for (i in 0...argc) {
					var x = toNum(Mem.getI64(args, i * 8));
					if (hasExc) return Val.EXC();
					sum += x * x;
				}
				return Val.ofNum(Math.sqrt(sum));
			case B_MATH_UNARY:
				var x = toNum(argAt(args, argc, 0));
				if (hasExc) return Val.EXC();
				var kind = Val.asInt(Mem.getI64(curBuiltinFn, Val.FN_HOME));
				return Val.ofNum(switch kind {
					case 0: Math.asin(x);
					case 1: Math.acos(x);
					case 2: Math.atan(x);
					case 3: (Math.exp(x) - Math.exp(-x)) * 0.5;
					case 4: (Math.exp(x) + Math.exp(-x)) * 0.5;
					case 5: { var e2 = Math.exp(2.0 * x); Math.isFinite(e2) ? (e2 - 1.0) / (e2 + 1.0) : (x > 0 ? 1.0 : -1.0); }
					case 6: x >= 0 ? Math.log(x + Math.sqrt(x * x + 1.0)) : -Math.log(-x + Math.sqrt(x * x + 1.0));
					case 7: Math.log(x + Math.sqrt(x * x - 1.0));
					case 8: 0.5 * Math.log((1.0 + x) / (1.0 - x));
					case 9: Math.log(x) / 0.6931471805599453;
					case 10: Math.log(x) / 2.302585092994046;
					default: Math.NaN;
				});
			case B_DATE_SET:
				if (!Val.isObj(self) || (Mem.getU16(Val.asPtr(self), -2) & RegExpRt.OBJ_FLAG_DATE) == 0)
					return throwError("TypeError", "this is not a Date object.");
				var kind = Val.asInt(Mem.getI64(curBuiltinFn, Val.FN_HOME));
				var v0 = argc > 0 ? toNum(Mem.getI64(args, 0)) : Math.NaN;
				if (hasExc) return Val.EXC();
				if (kind == 0) return Val.ofNum(setDateMs(self, v0));
				var ms = getDateMs(self);
				if (ms != ms || !Math.isFinite(ms) || v0 != v0 || !Math.isFinite(v0)) return Val.ofNum(setDateMs(self, Math.NaN));
				var msi = Std.int(ms % 1000.0);
				if (msi < 0) msi += 1000;
				var d = Date.fromTime(ms);
				if (d == null) return Val.ofNum(setDateMs(self, Math.NaN));
				var isUtc = (kind & 1) == 0;
				if (kind <= 8) {
					var se = isUtc ? d.getUTCSeconds() : d.getSeconds();
					var mi = isUtc ? d.getUTCMinutes() : d.getMinutes();
					var hr = isUtc ? d.getUTCHours() : d.getHours();
					var delta = 0.0;
					switch kind {
						case 1 | 2: delta = (v0 - msi);
						case 3 | 4:
							delta = (v0 - se) * 1000.0;
							if (argc > 1) delta += (toNum(Mem.getI64(args, 8)) - msi);
						case 5 | 6:
							delta = (v0 - mi) * 60000.0;
							if (argc > 1) delta += (toNum(Mem.getI64(args, 8)) - se) * 1000.0;
							if (argc > 2) delta += (toNum(Mem.getI64(args, 16)) - msi);
						case 7 | 8:
							delta = (v0 - hr) * 3600000.0;
							if (argc > 1) delta += (toNum(Mem.getI64(args, 8)) - mi) * 60000.0;
							if (argc > 2) delta += (toNum(Mem.getI64(args, 16)) - se) * 1000.0;
							if (argc > 3) delta += (toNum(Mem.getI64(args, 24)) - msi);
						default:
					}
					if (hasExc) return Val.EXC();
					return Val.ofNum(setDateMs(self, ms + delta));
				}
				var yr = isUtc ? d.getUTCFullYear() : d.getFullYear();
				var mo = isUtc ? d.getUTCMonth() : d.getMonth();
				var da = isUtc ? d.getUTCDate() : d.getDate();
				var hr = isUtc ? d.getUTCHours() : d.getHours();
				var mi = isUtc ? d.getUTCMinutes() : d.getMinutes();
				var se = isUtc ? d.getUTCSeconds() : d.getSeconds();
				var targetDa:Float = da;
				switch kind {
					case 9 | 10: targetDa = v0;
					case 11 | 12:
						mo = Std.int(v0);
						if (argc > 1) targetDa = toNum(Mem.getI64(args, 8));
					case 13 | 14:
						yr = Std.int(v0);
						if (argc > 1) mo = Std.int(toNum(Mem.getI64(args, 8)));
						if (argc > 2) targetDa = toNum(Mem.getI64(args, 16));
					default:
				}
				if (hasExc) return Val.EXC();
				while (mo < 0) { mo += 12; yr--; }
				while (mo >= 12) { mo -= 12; yr++; }
				var nd = new Date(yr, mo, 1, hr, mi, se);
				if (nd == null) return Val.ofNum(setDateMs(self, Math.NaN));
				var nms = (isUtc ? (nd.getTime() - nd.getTimezoneOffset() * 60000.0) : nd.getTime()) + msi + (targetDa - 1.0) * 86400000.0;
				return Val.ofNum(setDateMs(self, nms));

			case B_FN_CTOR:
				var body = argc > 0 ? { var s = toStrPtr(Mem.getI64(args, (argc - 1) * 8)); if (hasExc) return Val.EXC(); Heap.toHx(s); } : "";
				var params:Array<String> = [];
				for (i in 0...(argc > 1 ? argc - 1 : 0)) {
					var ps = toStrPtr(Mem.getI64(args, i * 8));
					if (hasExc) return Val.EXC();
					params.push(Heap.toHx(ps));
				}
				// (the text CSP is asked about: the function's source, as main's Functions.create gives it)
				if (Vm.canCompileStrings != null && !Vm.canCompileStrings("function anonymous(" + params.join(",") + "\n) {\n" + body + "\n}")) return Vm.refuseEval();
				var src = "(function anonymous(" + params.join(",") + "\n) {\n" + body + "\n})";
				return Vm.evalCode(Val.ofStr(Heap.fromHx(src)), true);

			case B_EVAL:
				var a0 = argAt(args, argc, 0);
				if (!Val.isStr(a0)) return a0;
				return evalJsCode != null ? evalJsCode(a0) : Val.UNDEF();

			case B_DATE_NOW | B_PERF_NOW:
				return Val.ofDbl(haxe.Timer.stamp() * 1000.0);

			case _:
				return Val.UNDEF();
		}
	}
}
