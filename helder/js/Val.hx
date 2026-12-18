package helder.js;

import helder.js.jit.Deps;
import helder.js.jit.JitA64;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Off-heap NaN-boxed 64-bit JS values, bump-slab heap, interned strings,
// hidden-class shapes with EnumCache, flat open-addressed Dict, 64-byte Obj
// (4 inline slots), packed Arr (INT32/DOUBLE/VAL/HOLEY/TypedArrays), Fn, and ICs.
//
// Encoding (ARM64-optimal):
//   Double: unsigned bits < TAG_MIN (0xFFF9_0000_0000_0000), canonical NaN = 0x7FF8_0000_0000_0000
//   TAG_CELL = 0xFFF9_0000_0000_0000 | ptr48
//   TAG_FN   = 0xFFFA_0000_0000_0000 | ptr48
//   TAG_ARR  = 0xFFFB_0000_0000_0000 | ptr48
//   TAG_OBJ  = 0xFFFC_0000_0000_0000 | ptr48
//   TAG_STR  = 0xFFFD_0000_0000_0000 | ptr48
//   TAG_SPEC = 0xFFFE_0000_0000_0000 | code (0=undef,1=null,2=false,3=true,4=hole)
//   TAG_INT  = 0xFFFF_0000_0000_0000 | uint32(i)
@:hxmc.unsafe(gc)
class Val {
	// Tag prefixes (16-bit top tags; 0xFFF8 is reserved for x86-64 hardware negative QNaN)
	public static inline var T_CELL = 0xFFF9;
	public static inline var T_FN   = 0xFFFA;
	public static inline var T_ARR  = 0xFFFB;
	public static inline var T_OBJ  = 0xFFFC;
	public static inline var T_STR  = 0xFFFD;
	public static inline var T_SPEC = 0xFFFE;
	public static inline var T_INT  = 0xFFFF;

	public static inline function TAG_MIN():I64  return (0xFFF9 : I64) << 48;
	public static inline function TAG_CELL():I64 return (0xFFF9 : I64) << 48;
	public static inline function TAG_FN():I64   return (0xFFFA : I64) << 48;
	public static inline function TAG_ARR():I64  return (0xFFFB : I64) << 48;
	public static inline function TAG_OBJ():I64  return (0xFFFC : I64) << 48;
	public static inline function TAG_STR():I64  return (0xFFFD : I64) << 48;
	public static inline function TAG_SPEC():I64 return (0xFFFE : I64) << 48;
	public static inline function TAG_INT():I64  return (0xFFFF : I64) << 48;
	public static inline function PTR_MASK():I64 return ((1 : I64) << 48) - (1 : I64);
	public static inline function LOW32():I64    return ((1 : I64) << 32) - (1 : I64);
	public static inline function CANON_NAN():I64 return (0x7FF8 : I64) << 48;

	public static inline function UNDEF():I64 return TAG_SPEC();
	public static inline function NULL():I64  return TAG_SPEC() | (1 : I64);
	public static inline function FALSE():I64 return TAG_SPEC() | (2 : I64);
	public static inline function TRUE():I64  return TAG_SPEC() | (3 : I64);
	public static inline function HOLE():I64  return TAG_SPEC() | (4 : I64);
	public static inline function EXC():I64   return TAG_SPEC() | (5 : I64); // sentinel: exception pending

	public static inline function isDbl(v:I64):Bool  return Mem.ult(v, TAG_MIN());
	public static inline function isInt(v:I64):Bool  return !Mem.ult(v, TAG_INT());
	public static inline function isNum(v:I64):Bool  return Mem.ult(v, TAG_MIN()) || !Mem.ult(v, TAG_INT());
	public static inline function tagOf(v:I64):Int   return (v >>> 48).toInt();
	public static inline function isStr(v:I64):Bool  return tagOf(v) == T_STR;
	public static inline function isObj(v:I64):Bool  return tagOf(v) == T_OBJ;
	public static inline function isArr(v:I64):Bool  return tagOf(v) == T_ARR;
	public static inline function isFn(v:I64):Bool   return tagOf(v) == T_FN;
	public static inline function isCell(v:I64):Bool return tagOf(v) == T_CELL;
	// (a symbol and a BigInt are both T_SPEC pointers: their GC kinds tell them apart)
	public static inline function isSym(v:I64):Bool  return tagOf(v) == T_SPEC && (v & PTR_MASK()) > (5 : I64) && Mem.getU8(asPtr(v), -4) == GC_SYM;
	public static inline function isBigInt(v:I64):Bool return tagOf(v) == T_SPEC && (v & PTR_MASK()) > (5 : I64) && Mem.getU8(asPtr(v), -4) == GC_BIGINT;
	public static inline function isBool(v:I64):Bool return v == FALSE() || v == TRUE();
	public static inline function isNullish(v:I64):Bool return v == UNDEF() || v == NULL();
	public static inline function isPtr(v:I64):Bool {
		var t = tagOf(v);
		return (t >= T_CELL && t <= T_STR) || (t == T_SPEC && (v & PTR_MASK()) > (5 : I64));
	}

	public static inline function ofInt(i:Int):I64 return TAG_INT() | ((i : I64) & LOW32());
	public static inline function asInt(v:I64):Int return v.toInt();

	public static inline function ofDbl(f:Float):I64 {
		if (f != f) return CANON_NAN();
		return Mem.f64Bits(f);
	}

	public static inline function ofNum(f:Float):I64 {
		return if (f >= -2147483648.0 && f <= 2147483647.0) {
			var i = Std.int(f);
			if ((i : Float) == f && (i != 0 || (Mem.f64Bits(f) >= (0 : I64)))) ofInt(i) else ofDbl(f);
		} else ofDbl(f);
	}

	public static inline function asDbl(v:I64):Float return Mem.bitsF64(v);
	public static inline function toNumFast(v:I64):Float return isInt(v) ? (asInt(v) : Float) : asDbl(v);
	public static inline function ofBool(b:Bool):I64 return b ? TRUE() : FALSE();

	public static inline function ofPtr(tag:I64, p:Ptr):I64 return tag | (p.toI64() & PTR_MASK());
	public static inline function ofStr(p:Ptr):I64 return ofPtr(TAG_STR(), p);
	public static inline function ofObj(p:Ptr):I64 return ofPtr(TAG_OBJ(), p);
	public static inline function ofArr(p:Ptr):I64 return ofPtr(TAG_ARR(), p);
	public static inline function ofFn(p:Ptr):I64  return ofPtr(TAG_FN(), p);
	public static inline function ofCell(p:Ptr):I64 return ofPtr(TAG_CELL(), p);
	public static inline function ofSym(p:Ptr):I64  return ofPtr(TAG_SPEC(), p);
	public static inline function asPtr(v:I64):Ptr return Ptr.ofI64(v & PTR_MASK());

	// A property's attributes: A_HIDDEN, not enumerable; A_PERMANENT, not configurable; A_READONLY, not
	// writable; A_ACCESSOR, the value is a getter/setter pair. A shape's are its SH_ATTRS byte (A_HIDDEN and
	// A_PERMANENT only); a dictionary's are a byte per entry in DICT_ATTRS (made when the first is set), and
	// an object with any has its header bit 0 set (the JIT's inline dictionary probes skip such objects).
	public static inline var A_HIDDEN = 1;
	public static inline var A_PERMANENT = 2;
	public static inline var A_READONLY = 4;
	public static inline var A_ACCESSOR = 8;
	public static inline var A_MASK = 15;
	// (SH_ATTRS only: some shape of the chain, this one or an ancestor, has attributes)
	public static inline var A_CHAIN = 0x80;

	// ---- Struct Byte Offsets (shared with JitA64) ----

	// HeapCtl (16 bytes): [0]=bump, [8]=limit
	public static inline var HCTL_BUMP  = 0;
	public static inline var HCTL_LIMIT = 8;

	// Str: [0]=len(i32), [4]=hash(i32), [8]=flags(i32), [12]=pad(i32), [16]=bytes (Latin-1) or uint16[] (UTF-16)
	public static inline var STR_LEN   = 0;
	public static inline var STR_HASH  = 4;
	public static inline var STR_FLAGS = 8;
	// [12] of an interned string: the global slot + 1 of the name (Ir.internGlobal), 0 for none. The global
	// object's own properties are those slots (Rt.globalObj), found from a key in one load.
	public static inline var STR_GLOBAL = 12;
	public static inline var STR_DATA  = 16;
	public static inline var STR_FLAG_INTERN = 1;
	public static inline var STR_FLAG_UTF16  = 2;
	public static inline var STR_FLAG_SYMBOL = 4;
	public static inline var STR_FLAG_PRIVATE = 8;
	// Rope (cons string, GC_ROPE): [16]=left(Str*), [24]=right(Str*), length and STR_FLAG_UTF16 those of the whole.
	// Flattened in place by Heap.flat: left = the flat copy, right = null. Never interned, never hashed in place,
	// never shorter than Heap.ROPE_MIN. Readers of STR_DATA flatten first; JIT fast paths test STR_FLAG_ROPE.
	public static inline var STR_FLAG_ROPE = 16;
	public static inline var STR_ROPE_L = 16;
	public static inline var STR_ROPE_R = 24;

	// Sym (32 bytes, header layout [4]=hash, [8]=flags matches Str for Shape/Dict key compatibility):
	// [0]=id(i32), [4]=hash(i32), [8]=flags(i32: STR_FLAG_SYMBOL | STR_FLAG_INTERN), [12]=pad(i32),
	// [16]=desc(Ptr Str* or null), [24]=gkey(Ptr Str* or null for Symbol.for/keyFor)
	public static inline var SYM_ID    = 0;
	public static inline var SYM_HASH  = 4;
	public static inline var SYM_FLAGS = 8;
	public static inline var SYM_DESC  = 16;
	public static inline var SYM_GKEY  = 24;
	public static inline var SYM_SIZE  = 32;

	// Shape (64 bytes):
	// [0]=id(i32), [4]=propCount(i32), [8]=parent(Ptr), [16]=key(Ptr),
	// [24]=transKey(Ptr), [32]=transDst(Ptr), [40]=transMap(Ptr), [48]=enumCache(Ptr),
	// [56]=inlineN(i32: 2/4/8), [60]=allocSz(i32: 56/72/104)
	public static inline var SH_ID        = 0;
	public static inline var SH_COUNT     = 4;
	public static inline var SH_PARENT    = 8;
	public static inline var SH_KEY       = 16;
	public static inline var SH_TKEY      = 24;
	public static inline var SH_TDST      = 32;
	public static inline var SH_TMAP      = 40;
	public static inline var SH_ENUM      = 48;
	public static inline var SH_INLINE_N  = 56; // (a byte: 2, 4 or 8)
	public static inline var SH_ATTRS     = 57; // (a byte: the attributes of the property the shape adds)
	public static inline var SH_ALLOC_SZ  = 60;
	public static inline var SH_SIZE      = 64;

	// Obj (variable inline slots: inlineN = 2/4/8 -> payload 48/64/96 B, GC alloc 56/72/104 B):
	// [0]=shapeId(i32, 0=dict), [4]=cap(i32, overflow cap), [8]=shape(Ptr or Dict*),
	// [16]=overflow(Ptr, Val[cap] for slot>=OBJ_INLINE_N), [24]=proto(Val), [32..]=inline[0..inlineN-1]
	// Encoded slot convention: idx < inlineN -> slot = idx; idx >= inlineN -> slot = OBJ_INLINE_N + (idx - inlineN).
	public static inline var OBJ_SHAPE_ID = 0;
	public static inline var OBJ_CAP      = 4;
	public static inline var OBJ_SHAPE    = 8;
	public static inline var OBJ_OVERFLOW = 16;
	public static inline var OBJ_PROTO    = 24;
	public static inline var OBJ_INLINE   = 32;
	public static inline var OBJ_INLINE_N = 8;
	public static inline var OBJ_SIZE     = 96;

	public static inline function encodeSlot(idx:Int, inlineN:Int):Int {
		return idx < inlineN ? idx : OBJ_INLINE_N + (idx - inlineN);
	}
	public static inline function objPayloadSize(inlineN:Int):Int {
		return OBJ_INLINE + inlineN * 8;
	}
	public static inline function objAllocSize(inlineN:Int):Int {
		return GC_HDR + OBJ_INLINE + inlineN * 8;
	}

	// Arr (88 bytes: 40B header + 48B inline small-array storage = 12 i32 or 6 f64/Val):
	// [0]=len(i32), [4]=cap(i32), [8]=elemKind(i32), [12]=flags(i32),
	// [16]=data(Ptr), [24]=proto(Val), [32]=props(Ptr), [40..87]=inlineData
	public static inline var ARR_LEN      = 0;
	public static inline var ARR_CAP      = 4;
	public static inline var ARR_KIND     = 8;
	public static inline var ARR_FLAGS    = 12;
	public static inline var ARR_DATA     = 16;
	public static inline var ARR_PROTO    = 24;
	public static inline var ARR_PROPS    = 32;
	public static inline var ARR_INLINE   = 40;
	public static inline var ARR_BUF      = 40; // shared ArrayBuffer Val when (ARR_FLAGS & ARR_FLAG_SHARED) != 0
	public static inline var ARR_BYTE_OFF = 48; // byteOffset (i32) for TypedArray views
	public static inline var ARR_BYTE_LEN = 52; // byteLength (i32) for TypedArray views
	public static inline var ARR_FLAG_SHARED = 2;
	// Elements not all plain (the array frozen, sealed or not extensible, or an element with other attributes:
	// that one lives in ARR_PROPS with them, a hole in the data): element writes, deletes and length changes
	// go through the runtime (Rt.arraySetIndex, arrayDeleteIndex, arraySetLength). Reads need no check: a
	// hole already takes the slow path, which looks in ARR_PROPS. Such an array is always ELEM_HOLEY, so only a
	// store to that kind tests the flag.
	public static inline var ARR_FLAG_SLOW_ELEMS = 4;
	public static inline var ARR_FLAG_LEN_RO = 8; // length not writable (with ARR_FLAG_SLOW_ELEMS)
	public static inline var ARR_INLINE_BYTES = 48;
	public static inline var ARR_INLINE_INT_CAP = 12;
	public static inline var ARR_INLINE_VAL_CAP = 6;
	public static inline var ARR_SIZE     = 88;

	public static inline var ELEM_INT       = 0; // packed int32 (4B)
	public static inline var ELEM_DBL       = 1; // packed float64 (8B)
	public static inline var ELEM_VAL       = 2; // packed Val (8B)
	public static inline var ELEM_HOLEY     = 3; // holey Val (8B, may contain HOLE)
	// holey float64 (8B): a non-hole is a double's bits, always < TAG_MIN (every double a store can see is
	// canonical: see Val.ofDbl, and typed-array loads canonicalize); the hole is Val.HOLE(), a NaN bit
	// pattern no double ever has, so it never aliases a user NaN
	public static inline var ELEM_HOLEY_DBL = 4;
	// holey int32 (4B): an element is an int32 other than HOLE_I32, a hole is HOLE_I32; storing the int
	// HOLE_I32 itself moves the array to ELEM_HOLEY_DBL
	public static inline var ELEM_HOLEY_INT = 5;
	public static inline var ELEM_U8        = 6; // Uint8Array (1B); every kind from here on is a TypedArray
	public static inline var ELEM_I32       = 7; // Int32Array (4B)
	public static inline var ELEM_F64       = 8; // Float64Array (8B)
	public static inline var ELEM_U32       = 9; // Uint32Array (4B)
	public static inline var ELEM_I8        = 10; // Int8Array (1B)
	public static inline var ELEM_I16       = 11; // Int16Array (2B)
	public static inline var ELEM_U16       = 12; // Uint16Array (2B)
	public static inline var ELEM_F32       = 13; // Float32Array (4B)
	public static inline var ELEM_U8C       = 14; // Uint8ClampedArray (1B)
	public static inline var ELEM_I64       = 15; // BigInt64Array (8B): read as BigInts, written through ToBigInt
	public static inline var ELEM_U64       = 16; // BigUint64Array (8B)
	public static inline var HOLE_I32       = -2147483647 - 1; // the hole of ELEM_HOLEY_INT

	public static inline function isHoleyKind(kind:Int):Bool {
		return kind == ELEM_HOLEY || kind == ELEM_HOLEY_DBL || kind == ELEM_HOLEY_INT;
	}

	public static inline var EIC_BIT_OBJ     = 1 << 15; // keyed-object IC seen
	public static inline var EIC_BIT_STR     = 1 << 16; // string charAt seen
	public static inline var EIC_BIT_OBJ_INT = 1 << 17; // dense integer-indexed Obj seen

	// Dict (48 bytes):
	// [0]=count(i32), [4]=mask(i32), [8]=used(i32), [12]=orderCount(i32),
	// [16]=entries(Ptr, 16B each: key:Ptr, val:Val), [24]=order(Ptr, Ptr[orderCap]), [32]=orderCap(i32),
	// [36]=flags(i32: the object's DF_* integrity), [40]=attrs(Ptr: a byte per entry, A_*; null while none)
	public static inline var DICT_COUNT   = 0;
	public static inline var DICT_MASK    = 4;
	public static inline var DICT_USED    = 8;
	public static inline var DICT_OCOUNT  = 12;
	public static inline var DICT_ENTRIES = 16;
	public static inline var DICT_ORDER   = 24;
	public static inline var DICT_OCAP    = 32;
	public static inline var DICT_FLAGS   = 36;
	public static inline var DICT_ATTRS   = 40;
	public static inline var DICT_SIZE    = 48;
	// (DICT_FLAGS: not extensible; and what Object.isSealed/isFrozen answer quickly)
	public static inline var DF_NOT_EXTENSIBLE = 1;
	public static inline var DF_SEALED = 2;
	public static inline var DF_FROZEN = 4;
	// (the object's index keys are dictionary entries, not elements: some has attributes)
	public static inline var DF_KEYS_IN_DICT = 8;

	// Fn (64 bytes):
	// [0]=protoId(i32, >=0 JS proto, <0 builtin -(id+1)), [4]=arity(i32),
	// [8]=meta(Ptr, FnMeta*), [16]=upvals(Ptr, Ptr[] of Cell*),
	// [24]=props(Ptr, Obj*), [32]=ctorProto(Val), [40]=ctorShape(Ptr),
	// [48]=fnProto(Val, [[Prototype]] for class static inheritance), [56]=homeObj(Val, [[HomeObject]] for super)
	public static inline var FN_PROTO_ID  = 0;
	public static inline var FN_ARITY     = 4;
	public static inline var FN_META      = 8;
	public static inline var FN_UPVALS    = 16;
	public static inline var FN_PROPS     = 24;
	public static inline var FN_CTOR_PROTO = 32;
	public static inline var FN_CTOR_SHAPE = 40;
	public static inline var FN_PROTO     = 48;
	public static inline var FN_HOME      = 56;
	public static inline var FN_SIZE      = 64;

	// FnMeta (72 bytes, one per JS Proto, off-heap for zero-overhead JIT access):
	// [0]=jitEntry(Ptr), [8]=consts(Ptr, Val[]), [16]=ics(Ptr, PropIC[]),
	// [24]=callIcs(Ptr, CallIC[]), [32]=elemIcs(Ptr, ElemIC[]),
	// [40]=numRegs(i32), [44]=argCount(i32), [48]=hotCount(i32), [52]=protoId(i32),
	// [56]=jitState(i32: 0=interp, 1=compiled, 2=compiling, -1=ineligible),
	// [60]=localCount(i32), [64]=thisReg(i32), [68]=frameBytes(i32)
	public static inline var FM_ENTRY      = 0;
	public static inline var FM_CONSTS     = 8;
	public static inline var FM_PROP_ICS   = 16;
	public static inline var FM_CALL_ICS   = 24;
	public static inline var FM_ELEM_ICS   = 32;
	public static inline var FM_NUM_REGS   = 40;
	public static inline var FM_ARG_COUNT  = 44;
	public static inline var FM_HOT        = 48;
	public static inline var FM_PROTO_ID   = 52;
	public static inline var FM_JIT_STATE  = 56;
	public static inline var FM_LOCAL_CNT  = 60;
	public static inline var FM_THIS_REG   = 64;
	public static inline var FM_FRAME_BYTES = 68;
	public static inline var FM_FLAGS      = 72; // bit 0: isClassCtor/hasCheckCtor/needsNewTarget, bit 1: isDerivedCtor
	public static inline var FM_JIT_CALLS  = 76; // Tier-1 entries counted by its prologue (JitX64 tier-up)
	public static inline var FM_FAST_ENTRY = 80; // Tier-2 register-arg direct entry (0 if Tier-1 or ineligible)
	public static inline var FM_LOOP_PASSES = 88; // i64: loop-header passes in the FM_LOOP_CALLS calls (Tier-1 epilogue)
	public static inline var FM_LOOP_CALLS = 96;  // i64: calls that returned from Tier-1 code (a function with loops)
	public static inline var FM_LOOP_HOT   = 104; // jumps back counted apart from calls (Vm.loopHotSlot)
	public static inline var FM_SIZE       = 112;

	// PropIC (112 bytes, 6-way polymorphic — covers 6-class ASTs like expr_parser!):
	// [0]=name(Ptr Str*), [8]=count(i32, 0..6, 7=mega), [12]=epoch(i32)
	// [16 + k*16]: [0]=shapeId(i32), [4]=slot(i32, >=0 own, -1 protoVal), [8]=dstShapeOrVal(I64)
	public static inline var PIC_NAME     = 0;
	public static inline var PIC_COUNT    = 8;
	public static inline var PIC_EPOCH    = 12;
	public static inline var PIC_WAYS     = 16;
	public static inline var PIC_WAY_SIZE = 16;
	public static inline var PIC_MAX_WAYS = 6;
	public static inline var PIC_OWNER    = 112;
	public static inline var PIC_SIZE     = 120;

	// CallIC (56 bytes):
	// [0]=targetFn(Ptr), [8]=targetProtoId(i32, -1=empty, -2=poly, >=0 JS, <=-3 builtin),
	// [12]=hits(i32), [16]=recvShapeId(i32), [20]=epoch(i32), [24]=cachedMethod(Val),
	// [32]=polyCount(i32, 0..4, 5=mega), [36..51]=polyPids[0..3](i32)
	public static inline var CIC_FN        = 0;
	public static inline var CIC_PID       = 8;
	public static inline var CIC_HITS      = 12;
	public static inline var CIC_SHAPE     = 16;
	public static inline var CIC_EPOCH     = 20;
	public static inline var CIC_METHOD    = 24;
	public static inline var CIC_POLY_N    = 32;
	public static inline var CIC_POLY_PIDS = 36;
	public static inline var CIC_OWNER     = 52;
	public static inline var CIC_SIZE      = 56;

	public static inline function recordCic(cic:Ptr, cf:Ptr, cpid:Int) {
		var prev = Mem.getI32(cic, CIC_PID);
		if (prev == -1) {
			Mem.setPtr(cic, CIC_FN, cf);
			Heap.recordIcPtr(cf);
			Mem.setI32(cic, CIC_PID, cpid);
			Mem.setI32(cic, CIC_POLY_N, 1);
			Mem.setI32(cic, CIC_POLY_PIDS, cpid);
		} else if (prev != cpid) {
			if (prev != -2) Mem.setI32(cic, CIC_PID, -2);
			var pn = Mem.getI32(cic, CIC_POLY_N);
			if (pn < 5) {
				var found = false;
				for (i in 0...pn) if (Mem.getI32(cic, CIC_POLY_PIDS + i * 4) == cpid) { found = true; break; }
				if (!found) {
					if (pn < 4) Mem.setI32(cic, CIC_POLY_PIDS + pn * 4, cpid);
					Mem.setI32(cic, CIC_POLY_N, pn + 1);
				}
			}
		}
	}

	public static inline function recordCallTarget(cic:Ptr, rpid:Int) {
		var prev = Mem.getI32(cic, CIC_SHAPE);
		var enc = rpid + 1;
		if (prev == 0) Mem.setI32(cic, CIC_SHAPE, enc);
		else if (prev != enc && prev != -1) Mem.setI32(cic, CIC_SHAPE, -1);
	}

	public static inline function recordForwardCtor(cic:Ptr, ctorProto:I64, initPid:Int) {
		var prev = Mem.getI32(cic, CIC_SHAPE);
		var enc = initPid + 1;
		if (prev == 0) {
			Mem.setI32(cic, CIC_SHAPE, enc);
			Mem.setI64(cic, CIC_METHOD, ctorProto);
			Heap.recordIcVal(ctorProto);
		} else if (prev != -1 && (prev != enc || Mem.getI64(cic, CIC_METHOD) != ctorProto)) {
			Mem.setI32(cic, CIC_SHAPE, -1);
			Mem.setI64(cic, CIC_METHOD, (0 : I64));
		}
	}

	// ElemIC (160 bytes: array/string bitmask + 6-way keyed-object IC for obj[strKey]!):
	// [0]=seenKinds(i32 bitmask), [4]=ocount(i32, 0..6, 7=mega), [8]=flags(i32), [12]=pad(i32)
	// [16 + k*24]: [0]=shapeId(i32), [4]=slot(i32), [8]=keyPtr(Ptr Str*), [16]=dstShape(Ptr)
	public static inline var EIC_KINDS    = 0;
	public static inline var EIC_OCOUNT   = 4;
	public static inline var EIC_FLAGS    = 8;
	public static inline var EIC_F_APPEND = 1; // flags: a store to an array at its length (an append) seen
	public static inline var EIC_OWNER    = 12;
	public static inline var EIC_WAYS     = 16;
	public static inline var EIC_WAY_SIZE = 24;
	public static inline var EIC_MAX_WAYS = 6;
	public static inline var EIC_SIZE     = 160;

	// GC 8-byte header placed immediately BEFORE every GC-managed payload ([ptr - 8]):
	// [0..3]=totalBytes(i32, multiple of 8, includes 8B header), [4]=kind(u8), [5]=mark(u8), [6..7]=flags(u16)
	public static inline var GC_HDR       = 8;
	public static inline var GC_FREE      = 0;
	public static inline var GC_OBJ       = 1;
	public static inline var GC_ARR       = 2;
	public static inline var GC_FN        = 3;
	public static inline var GC_STR       = 4;
	public static inline var GC_CELL      = 5;
	public static inline var GC_DICT      = 6;
	public static inline var GC_UPVALS    = 7;
	public static inline var GC_ITER      = 8;
	public static inline var GC_SYM       = 9;
	public static inline var GC_ROPE      = 10;
	// A BigInt (T_SPEC | ptr, as a symbol): [0]=limb count(i32), [4]=negative(i32), [8]=0 (where a string's or
	// symbol's flags are: never a symbol's), [16..]=limbs (i32, 30 bits each, the least first; BigNum's)
	public static inline var GC_BIGINT    = 11;
	public static inline var BIG_COUNT    = 0;
	public static inline var BIG_NEG      = 4;
	public static inline var BIG_LIMBS    = 16;
	public static inline var GC_OBJ_ALLOC = OBJ_SIZE + GC_HDR; // 88
	public static inline var GC_ARR_ALLOC = ARR_SIZE + GC_HDR; // 96
	public static inline var GC_FN_ALLOC  = FN_SIZE + GC_HDR;  // 72
	public static inline var GC_CELL_ALLOC = 16;               // 8B header + 8B Val
}

@:hxmc.unsafe(gc)
class GcSlab {
	public var base:Ptr;
	public var cap:Int;
	public var used:Ptr;
	public var bitmap:Ptr;
	public var bitmapBytes:Int;
	public var dirty:Bool = true;
	public var bmValid:Bool = false;
	public var dirtyBmValid:Bool = false;
	public var hasOld:Bool = false;
	public var hasMarked:Bool = false;
	public var hasExt:Bool = false;
	public var dirtyLo:Ptr = Ptr.nil();
	public var dirtyHi:Ptr = Ptr.nil();
	public var dirtySpans:Array<GcSpan> = [];
	public var youngExtObjs:Array<Ptr> = [];
	public var youngExtOverflow:Bool = false;
	public function new(base:Ptr, cap:Int) {
		this.base = base;
		this.cap = cap;
		this.used = base;
		this.bitmapBytes = (cap >>> 6) + 8;
		this.bitmap = LibC.malloc((this.bitmapBytes : I64));
		this.dirty = true;
		this.bmValid = false;
		this.dirtyBmValid = false;
		this.hasOld = false;
		this.hasMarked = false;
		this.hasExt = false;
		this.dirtyLo = base;
		this.dirtyHi = base.add(cap);
		this.dirtySpans = [];
		this.youngExtObjs = [];
		this.youngExtOverflow = false;
	}
}

@:hxmc.unsafe(gc)
class GcSpan {
	public var base:Ptr;
	public var limit:Ptr;
	public var slab:GcSlab;
	public var isTail:Bool;
	public var usedBytes:Int = 0;
	public function new(base:Ptr, limit:Ptr, slab:GcSlab, isTail:Bool) {
		this.base = base;
		this.limit = limit;
		this.slab = slab;
		this.isTail = isTail;
		this.usedBytes = 0;
	}
}

@:hxmc.unsafe(gc)
class Heap {
	public static inline var SLAB_SIZE = 1024 * 1024; // 1 MiB slabs for tight RSS + fast bump
	public static var ctl:Ptr = Ptr.nil(); // [0]=bump, [8]=limit (pinned/loaded by JIT)
	public static var totalBytes:I64 = (0 : I64); // cumulative bytes allocated
	public static var currentSlabBytes:I64 = (0 : I64);
	public static var liveBytes:I64 = (0 : I64);
	public static var externalBytes:I64 = (0 : I64);
	public static var bytesSinceGC:I64 = (0 : I64);
	public static var extBytesSinceGC:I64 = (0 : I64);
	public static var gcThreshold:I64 = (8 * 1024 * 1024 : I64);
	public static var extGcThreshold:I64 = (4 * 1024 * 1024 : I64);
	public static var gcEnabled:Bool = true;
	public static var gcInProgress:Bool = false;
	public static var gcCount:Int = 0;
	public static var gcMs:Float = 0.0;
	public static var gcReclaimedBytes:I64 = (0 : I64);
	public static var onCollect:Void->Void = null;
	public static var onSweepDeadObj:Ptr->Void = null;
	public static var onWriteBarrier:Ptr->Void = null;

	public static inline function writeBarrier(obj:Ptr) {
		if (!obj.isNull() && Mem.getU8(obj, -3) == 2 && onWriteBarrier != null) onWriteBarrier(obj);
	}

	public static inline function writeBarrierVal(obj:Ptr, val:I64) {
		if (Val.isPtr(val) && !obj.isNull() && Mem.getU8(obj, -3) == 2 && Mem.getU8(Val.asPtr(val), -3) == 0 && onWriteBarrier != null) onWriteBarrier(obj);
	}

	public static var slabs:Array<GcSlab> = [];
	public static var minSlabAddr:I64 = (0 : I64);
	public static var maxSlabAddr:I64 = (0 : I64);
	public static var freeSlabs:Array<GcSlab> = [];
	public static var freeSpans:Array<GcSpan> = [];   // >= 64 KB
	public static var medSpans:Array<GcSpan> = [];    // 16 KB .. 64 KB
	public static var smallSpans:Array<GcSpan> = [];  // MIN_SPAN .. 16 KB
	public static inline var MIN_SPAN:Int = 4096; // the smallest free run kept as a span to allocate in
	// Off-heap intrusive size-classed free-lists for fragmented old slabs (rebuilt on major GC, O(1) pop)
	static var fl56:Ptr = Ptr.nil();   // blocks 56..71 B   (serves <= 56 B, exact Obj2!)
	static var fl72:Ptr = Ptr.nil();   // blocks 72..103 B  (serves <= 72 B, exact Obj4/Fn!)
	static var fl104:Ptr = Ptr.nil();  // blocks 104..255 B (serves <= 104 B, exact Obj8/Arr!)
	static var fl256:Ptr = Ptr.nil();  // blocks 256..1023 B (serves <= 256 B)
	static var fl1024:Ptr = Ptr.nil(); // blocks 1024..16383 B (serves <= 1024 B)
	public static var smallFreeCount:Int = 0;
	public static var reusedOldBytes:I64 = (0 : I64);

	public static inline function clearSmallFree() {
		fl56 = Ptr.nil(); fl72 = Ptr.nil(); fl104 = Ptr.nil(); fl256 = Ptr.nil(); fl1024 = Ptr.nil();
		smallFreeCount = 0;
	}

	public static inline function pushSmallFree(p:Ptr, sz:Int) {
		if (sz >= 1024) { Mem.setPtr(p, 8, fl1024); fl1024 = p; smallFreeCount++; }
		else if (sz >= 256) { Mem.setPtr(p, 8, fl256); fl256 = p; smallFreeCount++; }
		else if (sz >= 104) { Mem.setPtr(p, 8, fl104); fl104 = p; smallFreeCount++; }
		else if (sz >= 72) { Mem.setPtr(p, 8, fl72); fl72 = p; smallFreeCount++; }
		else if (sz >= 56) { Mem.setPtr(p, 8, fl56); fl56 = p; smallFreeCount++; }
	}

	static function popSmallFree(total:Int):Ptr {
		var p = Ptr.nil();
		if (total <= 56 && !fl56.isNull()) { p = fl56; fl56 = Mem.getPtr(p, 8); }
		else if (total <= 72 && !fl72.isNull()) { p = fl72; fl72 = Mem.getPtr(p, 8); }
		else if (total <= 104 && !fl104.isNull()) { p = fl104; fl104 = Mem.getPtr(p, 8); }
		else if (total <= 256 && !fl256.isNull()) { p = fl256; fl256 = Mem.getPtr(p, 8); }
		else if (total <= 1024 && !fl1024.isNull()) { p = fl1024; fl1024 = Mem.getPtr(p, 8); }
		else return Ptr.nil();
		smallFreeCount--;
		var bsz = Mem.getI32(p, 0);
		var rem = bsz - total;
		if (rem >= 16) {
			var tail = p.add(total);
			Mem.setI32(tail, 0, rem);
			Mem.setI32(tail, 4, 0); // GC_FREE
			if (rem >= 56) pushSmallFree(tail, rem);
			Mem.setI32(p, 0, total);
		} else {
			// Absorb 0 or 8 byte remainder into this block so sweep() walks cleanly
			Mem.setI32(p, 0, bsz);
			total = bsz;
		}
		reusedOldBytes += (total : I64);
		totalBytes += (total : I64);
		return p;
	}
	public static var curSlab:GcSlab = null;
	public static var curSpan:GcSpan = null;
	static var curSpanStart:Ptr = Ptr.nil();
	static var curSpanLimit:Ptr = Ptr.nil();
	static var curSpanIsTail:Bool = false;

	// Permanent non-GC bump arena for Shapes (tiny, never swept)
	static var permBump:Ptr = Ptr.nil();
	static var permLimit:Ptr = Ptr.nil();
	public static var allShapes:Array<Ptr> = [];
	public static var youngShapeStart:Int = 0;
	public static var dirtyIcVals:Array<Ptr> = [];

	public static inline function recordIcPtr(p:Ptr) {
		if (!p.isNull() && Mem.getU8(p, -3) == 0) dirtyIcVals.push(p);
	}

	public static inline function recordIcVal(v:I64) {
		if (Val.isPtr(v)) {
			var p = Val.asPtr(v);
			if (Mem.getU8(p, -3) == 0) dirtyIcVals.push(p);
		}
	}

	// Interned string hash table (off-heap open addressing: Ptr[mask+1], weak during GC)
	public static var internTab:Ptr = Ptr.nil();
	public static var internMask:Int = 0;
	public static var internCount:Int = 0;
	public static var ascii1:Ptr = Ptr.nil(); // Ptr[128] of interned 1-char ASCII Str*
	public static var emptyStr:Ptr = Ptr.nil();

	// Shapes (rootShape = inlineN 4 id=1, rootShape2 = inlineN 2 id=2, rootShape8 = inlineN 8 id=3, nullProtoShape = id=4)
	public static var rootShape:Ptr = Ptr.nil();
	public static var rootShape2:Ptr = Ptr.nil();
	public static var rootShape8:Ptr = Ptr.nil();
	public static var nullProtoShape:Ptr = Ptr.nil();
	public static var nextShapeId:Int = 1;

	// Shape stability. A shape is stable while no object has left it: it has no transition (shapeAdd
	// made none from it) and no object in it went to dictionary mode (shapesLeft). Objects only leave a
	// shape through shapeAdd's first transition from it or objToDict, so every faster path that moves an
	// object (inline caches, compiled stores) follows one of those. Optimized code may keep a shape check
	// across calls for a stable shape it assumed (assumeShapeStable): when an object leaves an assumed shape,
	// the code that assumed it is invalidated (Deps, JsDep.SHAPE) and deopts at its next check.
	static var shapesLeft:Map<Int, Bool> = new Map();
	static var shapesAssumed:Map<Int, Bool> = new Map();

	public static function shapeById(sid:Int):Ptr {
		if (sid > 0 && sid <= allShapes.length) {
			var sh = allShapes[sid - 1];
			if (Mem.getI32(sh, Val.SH_ID) == sid) return sh;
		}
		return Ptr.nil();
	}

	public static function isShapeStable(sid:Int):Bool {
		var sh = shapeById(sid);
		if (sh.isNull() || shapesLeft.exists(sid)) return false;
		return Mem.getPtr(sh, Val.SH_TKEY).isNull() && Mem.getPtr(sh, Val.SH_TMAP).isNull();
	}

	// Optimized code being compiled relies on no object leaving stable shape `sid`.
	public static function assumeShapeStable(sid:Int) {
		shapesAssumed.set(sid, true);
		Deps.depend(JsDep.SHAPE, sid);
	}

	static function noteShapeLeft(sid:Int) {
		if (shapesAssumed.exists(sid)) {
			shapesAssumed.remove(sid);
			Deps.invalidate(JsDep.SHAPE, sid);
		}
	}

	// Field types. Each field (named by its owner: the shape whose shapeAdd added it, so all shapes after it
	// share it) has a type covering every value ever stored in it: FT_NONE (none yet), FT_INT (int32 values),
	// a shape id > 0 (objects in that shape when stored) or FT_GENERIC (anything; also every field not listed,
	// e.g. those of shapes made elsewhere). Types only widen, to FT_GENERIC. Every write to a slot of a shaped
	// object either goes through the runtime (objSetOwn, setPropIC's tracked ways, hMatObj), which widens the
	// type here, or is a fast path that can only reach FT_GENERIC fields or checks the value against the type:
	// a store IC way to a field not FT_GENERIC is installed tagged with FT_WAY_BIT (no fast path matches it),
	// keyed element ICs get no way for such a field, and optimized STORE_SLOTs check the value they store.
	// Optimized code that relies on a field's type (assumeFieldType) is invalidated (Deps, JsDep.FIELD)
	// when the type widens.
	public static inline var FT_GENERIC = 0;
	public static inline var FT_INT = -1;
	public static inline var FT_NONE = -2;
	public static inline var FT_WAY_BIT = 0x40000000;
	static var fieldTypes:Array<Int> = [];
	static var fieldTypesAssumed:Map<Int, Bool> = new Map();

	// The owner of the field at (encoded) slot `slot` of shape `sh`, or 0
	public static function fieldOwner(sh:Ptr, slot:Int):Int {
		if (sh.isNull() || slot < 0) return 0;
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		var idx = slot < Val.OBJ_INLINE_N ? slot : slot - Val.OBJ_INLINE_N + inlN;
		var cur = sh;
		while (!cur.isNull() && Mem.getI32(cur, Val.SH_COUNT) > idx + 1) cur = Mem.getPtr(cur, Val.SH_PARENT);
		if (cur.isNull() || Mem.getI32(cur, Val.SH_COUNT) != idx + 1) return 0;
		return Mem.getI32(cur, Val.SH_ID);
	}

	public static inline function fieldType(owner:Int):Int {
		return owner > 0 && owner < fieldTypes.length ? fieldTypes[owner] : FT_GENERIC;
	}

	public static function slotTypeOf(sh:Ptr, slot:Int):Int {
		return fieldType(fieldOwner(sh, slot));
	}

	// The type of the field a store IC way (shape id `sid`, maybe tagged with FT_WAY_BIT) writes
	public static function wayFieldType(sid:Int, slot:Int, dstSh:Ptr):Int {
		return slotTypeOf(dstSh.isNull() ? shapeById(sid & ~FT_WAY_BIT) : dstSh, slot);
	}

	static function valFieldType(v:I64):Int {
		if (Val.isInt(v)) return FT_INT;
		if (Val.isObj(v)) {
			var s = Mem.getI32(Val.asPtr(v), Val.OBJ_SHAPE_ID);
			if (s > 0) return s;
		}
		return FT_GENERIC;
	}

	// The value to store in field `owner`: an integral double (not -0) in an int field is stored as the int,
	// as Val.ofNum and optimized code's checked stores (UNBOX_I32) make it: the same number either way
	public static inline function fieldValue(owner:Int, v:I64):I64 {
		return Val.isDbl(v) && fieldType(owner) == FT_INT ? Val.ofNum(Val.asDbl(v)) : v;
	}

	// A value `v` is stored in field `owner`: widen its type. Returns the new type.
	public static function fieldStore(owner:Int, v:I64):Int {
		var st = fieldType(owner);
		if (st == FT_GENERIC) return st;
		var vt = valFieldType(v);
		var nt = st == FT_NONE ? vt : (st == vt ? st : FT_GENERIC);
		if (nt != st) setFieldType(owner, nt);
		return nt;
	}

	public static function setFieldType(owner:Int, nt:Int) {
		if (owner <= 0 || owner >= fieldTypes.length) return;
		fieldTypes[owner] = nt;
		if (fieldTypesAssumed.exists(owner)) {
			fieldTypesAssumed.remove(owner);
			Deps.invalidate(JsDep.FIELD, owner);
		}
	}

	// A value `v` was stored at slot `slot` of object `o` (in its current shape)
	public static function fieldStoreAt(o:Ptr, slot:Int, v:I64):Int {
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0) return FT_GENERIC;
		return fieldStore(fieldOwner(Mem.getPtr(o, Val.OBJ_SHAPE), slot), v);
	}

	// Optimized code being compiled relies on field `owner` keeping its type.
	public static function assumeFieldType(owner:Int) {
		fieldTypesAssumed.set(owner, true);
		Deps.depend(JsDep.FIELD, owner);
	}
	public static var nextSymId:Int = 1;
	public static var protoEpoch:Int = 1;
	public static var protoEpochPtr:Ptr = Ptr.nil();

	public static inline function bumpEpoch() {
		protoEpoch++;
		if (!protoEpochPtr.isNull()) Mem.setI32(protoEpochPtr, 0, protoEpoch);
		Deps.invalidate(JsDep.PROTOS, 0);
	}

	public static function permAllocZero(bytes:Int):Ptr {
		var aligned = (bytes + 7) & ~7;
		var next = permBump.add(aligned);
		if (permBump.isNull() || Mem.ult(permLimit.toI64(), next.toI64())) {
			var sz = aligned > 65536 ? ((aligned + 4095) & ~4095) : 65536;
			permBump = LibC.malloc((sz : I64));
			permLimit = permBump.add(sz);
		}
		var p = permBump;
		permBump = p.add(aligned);
		Mem.zero(p, (aligned : I64));
		return p;
	}

	public static function init() {
		ctl = rawCalloc(16);
		protoEpochPtr = rawCalloc(8);
		Mem.setI32(protoEpochPtr, 0, protoEpoch);
		var s0 = allocNewSlab(SLAB_SIZE);
		installSpan(new GcSpan(s0.base, s0.base.add(s0.cap), s0, true));
		// Pre-allocate empty string & 128 ASCII 1-char strings
		ascii1 = rawCalloc(128 * 8);
		digits200 = rawCalloc(200);
		for (d in 0...100) {
			Mem.setI8(digits200, d * 2, 48 + Std.int(d / 10));
			Mem.setI8(digits200, d * 2 + 1, 48 + (d % 10));
		}
		emptyStr = internBytes(Ptr.nil(), 0);
		var tmp = Mem.stack(8);
		for (c in 0...128) {
			Mem.setI8(tmp, 0, c);
			Mem.setPtr(ascii1, c * 8, internBytes(tmp, 1));
		}
		// Root empty shapes for Object.prototype (id=1 inlineN=4, id=2 inlineN=2, id=3 inlineN=8) + nullProtoShape (id=4)
		rootShape = newRootShape(4);
		rootShape2 = newRootShape(2);
		rootShape8 = newRootShape(8);
		nullProtoShape = newRootShape(4);
		slackOn = true;
	}

	public static function insertSlabSorted(s:GcSlab) {
		var sb = s.base.toI64();
		var n = slabs.length;
		slabs.push(s);
		var i = n;
		while (i > 0 && Mem.ult(sb, slabs[i - 1].base.toI64())) {
			slabs[i] = slabs[i - 1];
			i--;
		}
		slabs[i] = s;
		var send = sb + (s.cap : I64);
		if (n == 0) {
			minSlabAddr = sb;
			maxSlabAddr = send;
		} else {
			if (Mem.ult(sb, minSlabAddr)) minSlabAddr = sb;
			if (Mem.ult(maxSlabAddr, send)) maxSlabAddr = send;
		}
	}

	public static function recomputeSlabBounds() {
		var n = slabs.length;
		if (n == 0) {
			minSlabAddr = (0 : I64);
			maxSlabAddr = (0 : I64);
			return;
		}
		minSlabAddr = slabs[0].base.toI64();
		var last = slabs[n - 1];
		maxSlabAddr = last.base.toI64() + (last.cap : I64);
	}

	public static function allocNewSlab(minBytes:Int):GcSlab {
		if (minBytes <= SLAB_SIZE && freeSlabs.length > 0) {
			var recycled = freeSlabs.pop();
			recycled.used = recycled.base;
			recycled.dirty = true;
			recycled.bmValid = false;
			recycled.dirtyBmValid = false;
			recycled.hasOld = false;
			recycled.hasMarked = false;
			recycled.hasExt = false;
			recycled.dirtyLo = recycled.base;
			recycled.dirtyHi = recycled.base.add(recycled.cap);
			recycled.dirtySpans.resize(0);
			recycled.youngExtObjs.resize(0);
			recycled.youngExtOverflow = false;
			insertSlabSorted(recycled);
			return recycled;
		}
		var sz = minBytes > SLAB_SIZE ? ((minBytes + 4095) & ~4095) : SLAB_SIZE;
		var p = hxmc.rt.Os.reserve((sz : I64));
		var s = new GcSlab(p, sz);
		insertSlabSorted(s);
		currentSlabBytes += (sz : I64);
		return s;
	}

	// A slab with nothing live left: kept for the next allocations while fewer than maxFree are, else its
	// memory goes back to the system (slabs are mapped, not malloc'ed, so that it does)
	public static function retireSlab(slab:GcSlab, maxFree:Int) {
		if (slab.cap == SLAB_SIZE && freeSlabs.length < maxFree) {
			slab.used = slab.base;
			slab.dirty = true;
			slab.bmValid = false;
			slab.hasOld = false;
			slab.hasMarked = false;
			slab.hasExt = false;
			slab.dirtyLo = slab.base;
			slab.dirtyHi = slab.base.add(slab.cap);
			slab.dirtySpans.resize(0);
			slab.youngExtObjs.resize(0);
			slab.youngExtOverflow = false;
			slab.dirtyBmValid = false;
			freeSlabs.push(slab);
		} else {
			hxmc.rt.Os.release(slab.base, (slab.cap : I64));
			LibC.free(slab.bitmap);
			currentSlabBytes -= (slab.cap : I64);
		}
	}

	public static function closeActiveSpan() {
		if (curSlab == null) return;
		var bump = Mem.getPtr(ctl, Val.HCTL_BUMP);
		var used = bump.toI64() - curSpanStart.toI64();
		if (used > (0 : I64)) {
			bytesSinceGC += used;
			totalBytes += used;
		}
		if (curSpan != null) curSpan.usedBytes = used.toInt();
		if (curSpanIsTail) {
			curSlab.used = bump;
		} else {
			var rem = (curSpanLimit.toI64() - bump.toI64()).toInt();
			if (rem > 0) {
				Mem.setI32(bump, 0, rem);
				Mem.setI32(bump, 4, 0); // kind=GC_FREE, mark=0, flags=0
			}
		}
		Mem.setPtr(ctl, Val.HCTL_BUMP, Ptr.nil());
		Mem.setPtr(ctl, Val.HCTL_LIMIT, Ptr.nil());
		curSlab = null;
		curSpan = null;
	}

	public static function installSpan(sp:GcSpan) {
		var sl = sp.slab;
		curSlab = sl;
		curSpan = sp;
		sp.usedBytes = 0;
		if (!sl.dirty || sl.dirtyLo.isNull()) {
			sl.dirtyLo = sp.base;
			sl.dirtyHi = sp.limit;
		} else {
			if (Mem.ult(sp.base.toI64(), sl.dirtyLo.toI64())) sl.dirtyLo = sp.base;
			if (Mem.ult(sl.dirtyHi.toI64(), sp.limit.toI64())) sl.dirtyHi = sp.limit;
		}
		sl.dirty = true;
		sl.bmValid = false;
		sl.dirtyBmValid = false;
		sl.dirtySpans.push(sp);
		curSpanStart = sp.base;
		curSpanLimit = sp.limit;
		curSpanIsTail = sp.isTail;
		Mem.setPtr(ctl, Val.HCTL_BUMP, sp.base);
		Mem.setPtr(ctl, Val.HCTL_LIMIT, sp.limit);
	}

	static inline function recordSlabExt(sl:GcSlab, p:Ptr) {
		sl.hasExt = true;
		var hdr = p.add(-Val.GC_HDR);
		if (Mem.getU8(hdr, 5) == 0 && !sl.youngExtOverflow) {
			var n = sl.youngExtObjs.length;
			if (n < 256) {
				if (n == 0 || sl.youngExtObjs[n - 1] != hdr) sl.youngExtObjs.push(hdr);
			} else {
				sl.youngExtOverflow = true;
			}
		}
	}

	public static function markSlabHasExt(p:Ptr) {
		if (p.isNull()) return;
		var rawI = p.toI64();
		var cs = curSlab;
		if (cs != null) {
			var cb = cs.base.toI64();
			if (!Mem.ult(rawI, cb) && Mem.ult(rawI, cb + (cs.cap : I64))) {
				recordSlabExt(cs, p);
				return;
			}
		}
		var lo = 0, hi = slabs.length - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >>> 1;
			var sl = slabs[mid];
			var sb = sl.base.toI64();
			if (Mem.ult(rawI, sb)) {
				hi = mid - 1;
			} else if (Mem.ult(rawI, sb + (sl.cap : I64))) {
				recordSlabExt(sl, p);
				return;
			} else {
				lo = mid + 1;
			}
		}
	}

	public static inline function pushFreeSpan(sp:GcSpan) {
		var sz = (sp.limit.toI64() - sp.base.toI64()).toInt();
		if (sz >= 65536) freeSpans.push(sp);
		else if (sz >= 16384) medSpans.push(sp);
		else if (sz >= MIN_SPAN) smallSpans.push(sp);
	}

	public static function installBestSpan(minBytes:Int) {
		// O(1) fast path: prefer clean empty 1 MiB nursery slabs!
		if (minBytes <= SLAB_SIZE && freeSlabs.length > 0) {
			var s = allocNewSlab(minBytes);
			installSpan(new GcSpan(s.base, s.base.add(s.cap), s, true));
			return;
		}
		// O(1) pop from size-classed free span buckets (largest first -> fewest refills!)
		if (minBytes <= 65536 && freeSpans.length > 0) {
			installSpan(freeSpans.pop());
			return;
		}
		if (minBytes <= 16384 && medSpans.length > 0) {
			installSpan(medSpans.pop());
			return;
		}
		if (minBytes <= MIN_SPAN && smallSpans.length > 0) {
			installSpan(smallSpans.pop());
			return;
		}
		// Rare: minBytes > 64 KB -> scan freeSpans for a large enough span
		for (i in 0...freeSpans.length) {
			var sp = freeSpans[i];
			if ((sp.limit.toI64() - sp.base.toI64()).toInt() >= minBytes) {
				var last = freeSpans.pop();
				if (i < freeSpans.length) freeSpans[i] = last;
				installSpan(sp);
				return;
			}
		}
		var s = allocNewSlab(minBytes);
		installSpan(new GcSpan(s.base, s.base.add(s.cap), s, true));
	}

	static inline function allocBlock(total:Int):Ptr {
		var p = Mem.getPtr(ctl, Val.HCTL_BUMP);
		var next = p.add(total);
		if (Mem.ult(Mem.getPtr(ctl, Val.HCTL_LIMIT).toI64(), next.toI64())) {
			return allocBlockSlow(total);
		}
		Mem.setPtr(ctl, Val.HCTL_BUMP, next);
		return p;
	}

	@:noInline
	static function allocBlockSlow(total:Int):Ptr {
		closeActiveSpan();
		if (gcEnabled && !gcInProgress && onCollect != null && (bytesSinceGC >= gcThreshold || extBytesSinceGC >= extGcThreshold)) {
			onCollect();
		}
		// Large object (> 256 KB): allocate dedicated slab so we don't churn the bump span
		if (total > 262144) {
			var ls = allocNewSlab(total);
			ls.used = ls.base.add(total);
			bytesSinceGC += (total : I64);
			totalBytes += (total : I64);
			if (curSlab == null) installBestSpan(4096);
			return ls.base;
		}
		// Check if curSlab (installed by onCollect) already has room
		if (curSlab != null) {
			var p = Mem.getPtr(ctl, Val.HCTL_BUMP);
			var next = p.add(total);
			if (!Mem.ult(Mem.getPtr(ctl, Val.HCTL_LIMIT).toI64(), next.toI64())) {
				Mem.setPtr(ctl, Val.HCTL_BUMP, next);
				return p;
			}
			closeActiveSpan();
		}
		installBestSpan(total);
		var p = Mem.getPtr(ctl, Val.HCTL_BUMP);
		Mem.setPtr(ctl, Val.HCTL_BUMP, p.add(total));
		return p;
	}

	public static inline function allocGc(payloadBytes:Int, kind:Int):Ptr {
		var total = ((payloadBytes + 7) & ~7) + Val.GC_HDR;
		var rh = (smallFreeCount > 0 && total <= 1024) ? popSmallFree(total) : Ptr.nil();
		var hdr:Ptr;
		if (!rh.isNull()) {
			Mem.setI32(rh, 4, kind | (2 << 8)); // OLD (mark=2): lives in old slab, WB tracks young writes
			hdr = rh;
			if (kind != Val.GC_STR) writeBarrier(hdr.add(Val.GC_HDR));
		} else {
			hdr = allocBlock(total);
			Mem.setI32(hdr, 0, total);
			Mem.setI32(hdr, 4, kind); // kind=kind, mark=0, flags=0
		}
		return hdr.add(Val.GC_HDR);
	}

	public static inline function allocGcZero(payloadBytes:Int, kind:Int):Ptr {
		var aligned = (payloadBytes + 7) & ~7;
		var p = allocGc(aligned, kind);
		var actualPayload = Mem.getI32(p.add(-Val.GC_HDR), 0) - Val.GC_HDR;
		Mem.zero(p, (actualPayload : I64));
		return p;
	}

	public static inline function noteExternalAlloc(bytes:Int) {
		if (bytes <= 0) return;
		extBytesSinceGC += (bytes : I64);
	}

	public static inline function maybeCollectExternal() {
		if (gcEnabled && !gcInProgress && onCollect != null && extBytesSinceGC >= extGcThreshold) {
			onCollect();
		}
	}

	// Sweep unmarked strings from the weak intern table
	public static function sweepInternTab(isMinor:Bool = false) {
		if (internTab.isNull()) return;
		var cap = internMask + 1;
		var dead = 0;
		for (i in 0...cap) {
			var s = Mem.getPtr(internTab, i * 8);
			if (!s.isNull()) {
				var m = Mem.getU8(s, -3);
				if (isMinor ? (m == 0) : ((m & 1) == 0)) dead++;
			}
		}
		if (dead == 0) return;
		var newTab = rawCalloc(cap * 8);
		var live = 0;
		for (i in 0...cap) {
			var s = Mem.getPtr(internTab, i * 8);
			if (!s.isNull()) {
				var m = Mem.getU8(s, -3);
				if (isMinor ? (m != 0) : ((m & 1) != 0)) {
					var idx = strHash(s) & internMask;
					while (!Mem.getPtr(newTab, idx * 8).isNull()) idx = (idx + 1) & internMask;
					Mem.setPtr(newTab, idx * 8, s);
					live++;
				}
			}
		}
		LibC.free(internTab);
		internTab = newTab;
		internCount = live;
	}

	// Large raw buffers (array backing stores) via malloc/realloc so resizing doesn't leak slabs
	public static inline function rawAlloc(bytes:Int):Ptr return LibC.malloc((bytes : I64));
	public static function rawCalloc(bytes:Int):Ptr {
		var p = LibC.malloc((bytes : I64));
		if (bytes > 0) Mem.zero(p, (bytes : I64));
		return p;
	}
	public static inline function rawFree(p:Ptr):Void if (!p.isNull()) LibC.free(p);

	// ---- Strings (Latin-1 1-byte fast path + UTF-16 2-byte exact code units) ----

	public static inline function fnv1a(p:Ptr, len:Int):Int {
		var h:Int = 0x811c9dc5;
		for (i in 0...len) {
			h = (h ^ Mem.getU8(p, i)) * 16777619;
		}
		return h == 0 ? 1 : h;
	}

	public static inline function fnv1aU16(p:Ptr, len:Int):Int {
		var h:Int = 0x811c9dc5;
		for (i in 0...len) {
			var c = Mem.getU16(p, i * 2);
			h = (h ^ (c & 0xFF)) * 16777619;
			if (c > 0xFF) h = (h ^ (c >>> 8)) * 16777619;
		}
		return h == 0 ? 1 : h;
	}

	public static inline function strLen(s:Ptr):Int return Mem.getI32(s, Val.STR_LEN);
	public static inline function strIsU16(s:Ptr):Bool return (Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) != 0;
	public static inline function isSymPtr(p:Ptr):Bool return !p.isNull() && (Mem.getI32(p, Val.STR_FLAGS) & Val.STR_FLAG_SYMBOL) != 0;

	// a BigInt's cell for n (a leaf: nothing in it for the GC to trace)
	public static function newBigInt(n:BigNum):Ptr {
		var count = n.mag.length;
		var p = allocGcZero(Val.BIG_LIMBS + count * 4, Val.GC_BIGINT);
		Mem.setI32(p, Val.BIG_COUNT, count);
		Mem.setI32(p, Val.BIG_NEG, n.neg ? 1 : 0);
		for (i in 0...count) Mem.setI32(p, Val.BIG_LIMBS + i * 4, n.mag[i]);
		return p;
	}

	public static function bigIntOf(p:Ptr):BigNum {
		var count = Mem.getI32(p, Val.BIG_COUNT);
		return new BigNum(Mem.getI32(p, Val.BIG_NEG) != 0, [for (i in 0...count) Mem.getI32(p, Val.BIG_LIMBS + i * 4)]);
	}

	public static function newSym(desc:Ptr, gkey:Ptr, isPrivate:Bool = false):Ptr {
		var id = nextSymId++;
		var h = (id * 0x9E3779B9) | 1;
		var p = allocGcZero(Val.SYM_SIZE, Val.GC_SYM);
		Mem.setI32(p, Val.SYM_ID, id);
		Mem.setI32(p, Val.SYM_HASH, h);
		Mem.setI32(p, Val.SYM_FLAGS, Val.STR_FLAG_SYMBOL | Val.STR_FLAG_INTERN | (isPrivate ? Val.STR_FLAG_PRIVATE : 0));
		Mem.setPtr(p, Val.SYM_DESC, desc);
		Mem.setPtr(p, Val.SYM_GKEY, gkey);
		return p;
	}
	public static inline function strCodeAt(s:Ptr, i:Int):Int {
		s = flat(s);
		return strIsU16(s) ? Mem.getU16(s, Val.STR_DATA + i * 2) : Mem.getU8(s, Val.STR_DATA + i);
	}

	// ---- Ropes ----

	// The shortest concatenation result made a rope; shorter ones are copied flat (so no rope is ever shorter).
	// Measured: at 24 Splay costs +21% Ir (its short key strings become ropes), at 64 medium strings built once
	// and then read (keys) cost up to +9%; 256 keeps the wins on long += loops at no cost on the suites.
	public static inline var ROPE_MIN = 256;
	// Longer results are copied flat, as before ropes (the allocation fails for them as it did then).
	public static inline var ROPE_MAX = 0x1FFFFFE8;

	public static inline function isRope(s:Ptr):Bool return (Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_ROPE) != 0;

	// The flat string with s's content: s itself, or for a rope its flat copy (made on first use).
	public static inline function flat(s:Ptr):Ptr return isRope(s) ? ropeFlat(s) : s;

	// A rope of a and b (both non-empty, la + lb in [ROPE_MIN, ROPE_MAX]). A flattened rope child is replaced
	// by its flat copy, so chains of flattened ropes do not build up.
	static function makeRope(a:Ptr, b:Ptr, n:Int):Ptr {
		if (isRope(a) && Mem.getPtr(a, Val.STR_ROPE_R).isNull()) a = Mem.getPtr(a, Val.STR_ROPE_L);
		if (isRope(b) && Mem.getPtr(b, Val.STR_ROPE_R).isNull()) b = Mem.getPtr(b, Val.STR_ROPE_L);
		var r = allocGc(Val.STR_DATA + 16, Val.GC_ROPE);
		Mem.setI32(r, Val.STR_LEN, n);
		Mem.setI32(r, Val.STR_HASH, 0);
		Mem.setI32(r, Val.STR_FLAGS, Val.STR_FLAG_ROPE | ((Mem.getI32(a, Val.STR_FLAGS) | Mem.getI32(b, Val.STR_FLAGS)) & Val.STR_FLAG_UTF16));
		Mem.setI32(r, 12, 0);
		Mem.setPtr(r, Val.STR_ROPE_L, a);
		Mem.setPtr(r, Val.STR_ROPE_R, b);
		// allocGc can hand out an old block: then its young children must be remembered
		writeBarrier(r);
		return r;
	}

	// Copies flat string f (Latin-1 or UTF-16) to dst at code unit off; dst is UTF-16 when wide.
	static inline function copyFlat(dst:Ptr, wide:Bool, off:Int, f:Ptr) {
		var n = strLen(f);
		var src = f.add(Val.STR_DATA);
		if (!wide) LibC.memcpy(dst.add(off), src, (n : I64));
		else if (strIsU16(f)) LibC.memcpy(dst.add(off * 2), src, (n * 2 : I64));
		else for (i in 0...n) Mem.setI16(dst, (off + i) * 2, Mem.getU8(src, i));
	}

	// The node's flat content when it has one without walking: a flat string or a flattened rope; else null.
	static inline function flatOrNull(s:Ptr):Ptr {
		if (!isRope(s)) return s;
		return Mem.getPtr(s, Val.STR_ROPE_R).isNull() ? Mem.getPtr(s, Val.STR_ROPE_L) : Ptr.nil();
	}

	// Flattens rope r in place (r stays a valid string: its left becomes the flat copy, its right null) and
	// returns the copy. Iterative: a child that is already flat is copied at once and the walk goes on into
	// the other one, so left- and right-leaning chains of any depth take no stack; only nodes whose children
	// are both unflattened ropes push one entry on a heap stack.
	@:noInline
	public static function ropeFlat(r:Ptr):Ptr {
		var done = flatOrNull(r);
		if (!done.isNull()) return done;
		var f = strIsU16(r) ? allocStrU16(strLen(r)) : allocStr(strLen(r));
		ropeFill(r, f.add(Val.STR_DATA));
		Mem.setPtr(r, Val.STR_ROPE_L, f);
		Mem.setPtr(r, Val.STR_ROPE_R, Ptr.nil());
		writeBarrier(r);
		return f;
	}

	// Copies rope r's content to dst (in r's encoding). Allocates nothing on the GC heap.
	static function ropeFill(r:Ptr, dst:Ptr) {
		var wide = strIsU16(r);
		var stk = Ptr.nil(), top = 0, cap = 0;
		var node = r, off = 0;
		while (true) {
			var leaf = flatOrNull(node);
			if (!leaf.isNull()) {
				copyFlat(dst, wide, off, leaf);
				if (top == 0) break;
				top--;
				node = Mem.getPtr(stk, top * 16);
				off = Mem.getI32(stk, top * 16 + 8);
				continue;
			}
			var l = Mem.getPtr(node, Val.STR_ROPE_L), rt = Mem.getPtr(node, Val.STR_ROPE_R);
			var ll = strLen(l);
			var rf = flatOrNull(rt);
			if (!rf.isNull()) {
				copyFlat(dst, wide, off + ll, rf);
				node = l;
				continue;
			}
			var lf = flatOrNull(l);
			if (!lf.isNull()) {
				copyFlat(dst, wide, off, lf);
				node = rt;
				off += ll;
				continue;
			}
			if (top == cap) {
				cap = cap == 0 ? 64 : cap * 2;
				var ns = LibC.malloc((cap * 16 : I64));
				if (top > 0) LibC.memcpy(ns, stk, (top * 16 : I64));
				if (!stk.isNull()) LibC.free(stk);
				stk = ns;
			}
			Mem.setPtr(stk, top * 16, rt);
			Mem.setI32(stk, top * 16 + 8, off + ll);
			top++;
			node = l;
		}
		if (!stk.isNull()) LibC.free(stk);
	}

	// Content equality of two strings, at least one of them a rope, of the same length and encoding, without a
	// GC allocation (for leaf JIT helpers): an unflattened rope is copied to a malloc'd buffer, not flattened.
	public static function ropeEqNoGc(a:Ptr, b:Ptr):Bool {
		var fa = flatOrNull(a), fb = flatOrNull(b);
		var bytes = strIsU16(a) ? strLen(a) * 2 : strLen(a);
		var pa = fa.isNull() ? LibC.malloc((bytes : I64)) : fa.add(Val.STR_DATA);
		var pb = fb.isNull() ? LibC.malloc((bytes : I64)) : fb.add(Val.STR_DATA);
		if (fa.isNull()) ropeFill(a, pa);
		if (fb.isNull()) ropeFill(b, pb);
		var eq = LibC.memcmp(pa, pb, (bytes : I64)) == 0;
		if (fa.isNull()) LibC.free(pa);
		if (fb.isNull()) LibC.free(pb);
		return eq;
	}

	public static function strHash(s:Ptr):Int {
		var h = Mem.getI32(s, Val.STR_HASH);
		if (h != 0) return h;
		if (isRope(s)) return strHash(ropeFlat(s)); // (a rope's own hash stays 0: the flat copy has it)
		var len = Mem.getI32(s, Val.STR_LEN);
		h = strIsU16(s) ? fnv1aU16(s.add(Val.STR_DATA), len) : fnv1a(s.add(Val.STR_DATA), len);
		Mem.setI32(s, Val.STR_HASH, h);
		return h;
	}
	public static inline function strData(s:Ptr):Ptr return flat(s).add(Val.STR_DATA);

	public static function strEq(a:Ptr, b:Ptr):Bool {
		if (a == b) return true;
		var fa = Mem.getI32(a, Val.STR_FLAGS), fb = Mem.getI32(b, Val.STR_FLAGS);
		if (((fa | fb) & (Val.STR_FLAG_SYMBOL | Val.STR_FLAG_ROPE)) != 0) return ((fa | fb) & Val.STR_FLAG_SYMBOL) == 0 && ropeStrEq(a, b);
		var la = strLen(a);
		if (la != strLen(b)) return false;
		// Both interned => pointer equality would have matched!
		if ((fa & fb & Val.STR_FLAG_INTERN) != 0) return false;
		// Canonicalized: a UTF-16 string always contains >= 0x100, a Latin-1 string never does!
		if (((fa ^ fb) & Val.STR_FLAG_UTF16) != 0) return false;
		var ha = Mem.getI32(a, Val.STR_HASH), hb = Mem.getI32(b, Val.STR_HASH);
		if (ha != 0 && hb != 0 && ha != hb) return false;
		var bytes = (fa & Val.STR_FLAG_UTF16) != 0 ? la * 2 : la;
		var pa = a.add(Val.STR_DATA), pb = b.add(Val.STR_DATA);
		var i = 0;
		while (i + 8 <= bytes) {
			if (Mem.getI64(pa, i) != Mem.getI64(pb, i)) return false;
			i += 8;
		}
		while (i < bytes) {
			if (Mem.getU8(pa, i) != Mem.getU8(pb, i)) return false;
			i++;
		}
		return true;
	}

	@:noInline
	static function ropeStrEq(a:Ptr, b:Ptr):Bool return strLen(a) == strLen(b) && strEq(flat(a), flat(b));

	@:noInline
	static function ropeStrCmp(a:Ptr, b:Ptr):Int return strCmp(flat(a), flat(b));

	public static function strCmp(a:Ptr, b:Ptr):Int {
		if (a == b) return 0;
		var la = strLen(a), lb = strLen(b);
		var n = la < lb ? la : lb;
		var fab = Mem.getI32(a, Val.STR_FLAGS) | Mem.getI32(b, Val.STR_FLAGS);
		if ((fab & (Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE)) == 0) {
			var pa = a.add(Val.STR_DATA), pb = b.add(Val.STR_DATA);
			for (i in 0...n) {
				var ca = Mem.getU8(pa, i), cb = Mem.getU8(pb, i);
				if (ca != cb) return ca - cb;
			}
			return la - lb;
		}
		if ((fab & Val.STR_FLAG_ROPE) != 0) return ropeStrCmp(a, b);
		var ua = strIsU16(a), ub = strIsU16(b);
		var pa = a.add(Val.STR_DATA), pb = b.add(Val.STR_DATA);
		for (i in 0...n) {
			var ca = ua ? Mem.getU16(pa, i * 2) : Mem.getU8(pa, i);
			var cb = ub ? Mem.getU16(pb, i * 2) : Mem.getU8(pb, i);
			if (ca != cb) return ca - cb;
		}
		return la - lb;
	}

	public static function allocStr(len:Int):Ptr {
		var s = allocGc(Val.STR_DATA + len + 1, Val.GC_STR);
		Mem.setI32(s, Val.STR_LEN, len);
		Mem.setI32(s, Val.STR_HASH, 0);
		Mem.setI32(s, Val.STR_FLAGS, 0);
		Mem.setI32(s, 12, 0);
		Mem.setI8(s, Val.STR_DATA + len, 0);
		return s;
	}

	public static function allocStrU16(len:Int):Ptr {
		var s = allocGc(Val.STR_DATA + len * 2 + 2, Val.GC_STR);
		Mem.setI32(s, Val.STR_LEN, len);
		Mem.setI32(s, Val.STR_HASH, 0);
		Mem.setI32(s, Val.STR_FLAGS, Val.STR_FLAG_UTF16);
		Mem.setI32(s, 12, 0);
		Mem.setI16(s, Val.STR_DATA + len * 2, 0);
		return s;
	}

	public static function makeStrCode(c:Int):Ptr {
		c &= 0xFFFF;
		if (c < 128) return Mem.getPtr(ascii1, c * 8);
		if (c < 256) {
			var s = allocStr(1);
			Mem.setI8(s, Val.STR_DATA, c);
			return s;
		}
		var s = allocStrU16(1);
		Mem.setI16(s, Val.STR_DATA, c);
		return s;
	}

	public static inline function strCharStr(s:Ptr, i:Int):Ptr {
		return makeStrCode(strCodeAt(s, i));
	}

	public static function makeStrBytes(src:Ptr, len:Int):Ptr {
		if (len == 0) return emptyStr;
		if (len == 1) {
			var c = Mem.getU8(src, 0);
			if (c < 128) return Mem.getPtr(ascii1, c * 8);
		}
		var s = allocStr(len);
		var dst = s.add(Val.STR_DATA);
		var i = 0;
		while (i + 8 <= len) {
			Mem.setI64(dst, i, Mem.getI64(src, i));
			i += 8;
		}
		while (i < len) {
			Mem.setI8(dst, i, Mem.getU8(src, i));
			i++;
		}
		return s;
	}

	public static function makeStrU16(src:Ptr, len:Int):Ptr {
		if (len == 0) return emptyStr;
		if (len == 1) return makeStrCode(Mem.getU16(src, 0));
		var wide = false;
		for (i in 0...len) if (Mem.getU16(src, i * 2) > 0xFF) { wide = true; break; }
		if (!wide) {
			var s = allocStr(len);
			var dst = s.add(Val.STR_DATA);
			for (i in 0...len) Mem.setI8(dst, i, Mem.getU16(src, i * 2));
			return s;
		}
		var s = allocStrU16(len);
		var dst = s.add(Val.STR_DATA);
		for (i in 0...len) Mem.setI16(dst, i * 2, Mem.getU16(src, i * 2));
		return s;
	}

	// (start and len pass through statics, not registers, so that strSlice's common path keeps a small frame)
	static var sliceStart = 0;
	static var sliceLen = 0;
	static function ropeSlice(s:Ptr):Ptr {
		var f = ropeFlat(s);
		return strSlice(f, sliceStart, sliceLen);
	}

	public static function strSlice(s:Ptr, start:Int, len:Int):Ptr {
		if (len <= 0) return emptyStr;
		if (start == 0 && len == strLen(s)) return s;
		if (isRope(s)) { sliceStart = start; sliceLen = len; return ropeSlice(s); }
		if (!strIsU16(s)) {
			if (len == 1) {
				var ch = Mem.getU8(s, Val.STR_DATA + start);
				if (ch < 128 && !ascii1.isNull()) return Mem.getPtr(ascii1, ch * 8);
			}
			return makeStrBytes(s.add(Val.STR_DATA + start), len);
		}
		return makeStrU16(s.add(Val.STR_DATA + start * 2), len);
	}

	static function internGrow() {
		var oldCap = internTab.isNull() ? 0 : (internMask + 1);
		var newCap = oldCap == 0 ? 1024 : oldCap * 2;
		var newMask = newCap - 1;
		var newTab = rawCalloc(newCap * 8);
		if (!internTab.isNull()) {
			for (i in 0...oldCap) {
				var s = Mem.getPtr(internTab, i * 8);
				if (!s.isNull()) {
					var idx = strHash(s) & newMask;
					while (!Mem.getPtr(newTab, idx * 8).isNull()) idx = (idx + 1) & newMask;
					Mem.setPtr(newTab, idx * 8, s);
				}
			}
			LibC.free(internTab);
		}
		internTab = newTab;
		internMask = newMask;
	}

	public static function internBytes(src:Ptr, len:Int):Ptr {
		if (len == 0 && !emptyStr.isNull()) return emptyStr;
		if (len == 1 && !ascii1.isNull()) {
			var c = Mem.getU8(src, 0);
			if (c < 128) {
				var cached = Mem.getPtr(ascii1, c * 8);
				if (!cached.isNull()) return cached;
			}
		}
		if (internTab.isNull() || (internCount + 1) * 4 >= (internMask + 1) * 3) internGrow();
		var h = len == 0 ? 1 : fnv1a(src, len);
		var idx = h & internMask;
		while (true) {
			var s = Mem.getPtr(internTab, idx * 8);
			if (s.isNull()) {
				var ns = allocStr(len);
				if (len > 0) {
					var dst = ns.add(Val.STR_DATA);
					for (i in 0...len) Mem.setI8(dst, i, Mem.getU8(src, i));
				}
				Mem.setI32(ns, Val.STR_HASH, h);
				Mem.setI32(ns, Val.STR_FLAGS, Val.STR_FLAG_INTERN);
				Mem.setPtr(internTab, idx * 8, ns);
				internCount++;
				return ns;
			}
			if (!strIsU16(s) && strHash(s) == h && strLen(s) == len) {
				var ok = true;
				var sd = s.add(Val.STR_DATA);
				for (i in 0...len) {
					if (Mem.getU8(sd, i) != Mem.getU8(src, i)) { ok = false; break; }
				}
				if (ok) return s;
			}
			idx = (idx + 1) & internMask;
		}
	}

	public static function internU16(src:Ptr, len:Int):Ptr {
		if (len == 0 && !emptyStr.isNull()) return emptyStr;
		var wide = false;
		for (i in 0...len) if (Mem.getU16(src, i * 2) > 0xFF) { wide = true; break; }
		if (!wide) {
			var buf = len <= 256 ? Mem.stack(256) : LibC.malloc((len : I64));
			for (i in 0...len) Mem.setI8(buf, i, Mem.getU16(src, i * 2));
			var r = internBytes(buf, len);
			if (len > 256) LibC.free(buf);
			return r;
		}
		if (internTab.isNull() || (internCount + 1) * 4 >= (internMask + 1) * 3) internGrow();
		var h = fnv1aU16(src, len);
		var idx = h & internMask;
		while (true) {
			var s = Mem.getPtr(internTab, idx * 8);
			if (s.isNull()) {
				var ns = allocStrU16(len);
				var dst = ns.add(Val.STR_DATA);
				for (i in 0...len) Mem.setI16(dst, i * 2, Mem.getU16(src, i * 2));
				Mem.setI32(ns, Val.STR_HASH, h);
				Mem.setI32(ns, Val.STR_FLAGS, Val.STR_FLAG_INTERN | Val.STR_FLAG_UTF16);
				Mem.setPtr(internTab, idx * 8, ns);
				internCount++;
				return ns;
			}
			if (strIsU16(s) && strHash(s) == h && strLen(s) == len) {
				var ok = true;
				var sd = s.add(Val.STR_DATA);
				for (i in 0...len) {
					if (Mem.getU16(sd, i * 2) != Mem.getU16(src, i * 2)) { ok = false; break; }
				}
				if (ok) return s;
			}
			idx = (idx + 1) & internMask;
		}
	}

	public static function internStr(s:Ptr):Ptr {
		if ((Mem.getI32(s, Val.STR_FLAGS) & Val.STR_FLAG_INTERN) != 0) return s;
		if (isRope(s)) return internStr(ropeFlat(s));
		if (strIsU16(s)) return internU16(s.add(Val.STR_DATA), strLen(s));
		return internBytes(s.add(Val.STR_DATA), strLen(s));
	}

	// Convert Haxe String (UTF-16 code units in hxmc) -> interned off-heap Str*
	public static function internHx(hs:String):Ptr {
		var len = hs.length;
		if (len == 0) return emptyStr;
		if (len == 1) {
			var c = StringTools.fastCodeAt(hs, 0);
			if (c < 128) return Mem.getPtr(ascii1, c * 8);
		}
		var wide = false;
		for (i in 0...len) if (StringTools.fastCodeAt(hs, i) > 0xFF) { wide = true; break; }
		if (!wide) {
			var buf = len <= 256 ? Mem.stack(256) : LibC.malloc((len : I64));
			for (i in 0...len) Mem.setI8(buf, i, StringTools.fastCodeAt(hs, i));
			var r = internBytes(buf, len);
			if (len > 256) LibC.free(buf);
			return r;
		}
		var buf = len <= 128 ? Mem.stack(256) : LibC.malloc((len * 2 : I64));
		for (i in 0...len) Mem.setI16(buf, i * 2, StringTools.fastCodeAt(hs, i));
		var r = internU16(buf, len);
		if (len > 128) LibC.free(buf);
		return r;
	}

	// Convert Haxe String (UTF-16 code units in hxmc) -> non-interned off-heap Str*
	public static function fromHx(hs:String):Ptr {
		var len = hs.length;
		if (len == 0) return emptyStr;
		if (len == 1) return makeStrCode(StringTools.fastCodeAt(hs, 0));
		if (hxmc.rt.Str.isOne(hs)) {
			var s = allocStr(len);
			LibC.memcpy(s.add(Val.STR_DATA), hxmc.rt.Str.unitsAddr(hs), (len : I64));
			return s;
		}
		var s = allocStrU16(len);
		LibC.memcpy(s.add(Val.STR_DATA), hxmc.rt.Str.unitsAddr(hs), (len * 2 : I64));
		return s;
	}

	// Convert off-heap Str* (Latin-1 or UTF-16) -> Haxe String via direct memcpy
	public static function toHx(s:Ptr):String {
		var len = strLen(s);
		if (len == 0) return "";
		if (isRope(s)) return toHx(ropeFlat(s));
		if (!strIsU16(s)) {
			var hs = hxmc.rt.Str.make1(len);
			LibC.memcpy(hxmc.rt.Str.unitsAddr(hs), s.add(Val.STR_DATA), (len : I64));
			return hs;
		}
		var hs = hxmc.rt.Str.make2(len);
		LibC.memcpy(hxmc.rt.Str.unitsAddr(hs), s.add(Val.STR_DATA), (len * 2 : I64));
		return hs;
	}

	static function copyBytesFast(dst:Ptr, off:Int, src:Ptr, len:Int) {
		if (len >= 48) {
			LibC.memcpy(dst.add(off), src, (len : I64));
		} else if (len >= 8) {
			var i = 0;
			while (i + 8 < len) {
				Mem.setI64(dst, off + i, Mem.getI64(src, i));
				i += 8;
			}
			Mem.setI64(dst, off + len - 8, Mem.getI64(src, len - 8));
		} else if (len >= 4) {
			Mem.setI32(dst, off, Mem.getI32(src, 0));
			Mem.setI32(dst, off + len - 4, Mem.getI32(src, len - 4));
		} else if (len >= 1) {
			Mem.setI8(dst, off, Mem.getU8(src, 0));
			if (len >= 2) Mem.setI8(dst, off + 1, Mem.getU8(src, 1));
			if (len >= 3) Mem.setI8(dst, off + 2, Mem.getU8(src, 2));
		}
	}

	public static function concatStr(a:Ptr, b:Ptr):Ptr {
		var la = strLen(a), lb = strLen(b);
		if (la == 0) return b;
		if (lb == 0) return a;
		var n = la + lb;
		if (n >= ROPE_MIN && n <= ROPE_MAX) return makeRope(a, b, n);
		if (n >= ROPE_MIN) { a = flat(a); b = flat(b); } // (shorter: neither is a rope)
		var ua = strIsU16(a), ub = strIsU16(b);
		if (!ua && !ub) {
			var s = allocStr(n);
			var dst = s.add(Val.STR_DATA);
			copyBytesFast(dst, 0, a.add(Val.STR_DATA), la);
			if (lb == 1) Mem.setI8(dst, la, Mem.getU8(b.add(Val.STR_DATA), 0))
			else copyBytesFast(dst, la, b.add(Val.STR_DATA), lb);
			return s;
		}
		var s = allocStrU16(n);
		var dst = s.add(Val.STR_DATA);
		var pa = a.add(Val.STR_DATA);
		var pb = b.add(Val.STR_DATA);
		if (ua) {
			for (i in 0...la) Mem.setI16(dst, i * 2, Mem.getU16(pa, i * 2));
		} else {
			for (i in 0...la) Mem.setI16(dst, i * 2, Mem.getU8(pa, i));
		}
		if (ub) {
			for (j in 0...lb) Mem.setI16(dst, (la + j) * 2, Mem.getU16(pb, j * 2));
		} else {
			for (j in 0...lb) Mem.setI16(dst, (la + j) * 2, Mem.getU8(pb, j));
		}
		return s;
	}

	public static var digits200:Ptr = Ptr.nil();

	public static inline function i32DigitLen(iv:Int):Int {
		if (iv >= 0) {
			return iv < 10 ? 1 : (iv < 100 ? 2 : (iv < 1000 ? 3 : (iv < 10000 ? 4 :
				(iv < 100000 ? 5 : (iv < 1000000 ? 6 : (iv < 10000000 ? 7 :
				(iv < 100000000 ? 8 : (iv < 1000000000 ? 9 : 10))))))));
		}
		if (iv == -2147483647 - 1) return 11;
		var u = -iv;
		return 1 + (u < 10 ? 1 : (u < 100 ? 2 : (u < 1000 ? 3 : (u < 10000 ? 4 :
			(u < 100000 ? 5 : (u < 1000000 ? 6 : (u < 10000000 ? 7 :
			(u < 100000000 ? 8 : (u < 1000000000 ? 9 : 10)))))))));
	}

	public static inline function writeI32Ascii(dst:Ptr, off:Int, numLen:Int, iv:Int) {
		if (iv >= 0 && iv < 10) {
			Mem.setI8(dst, off, 48 + iv);
		} else if (iv >= 10 && iv < 100) {
			Mem.setI16(dst, off, Mem.getU16(digits200, iv * 2));
		} else if (iv == -2147483647 - 1) {
			// "-2147483648"
			Mem.setI8(dst, off, 45);
			Mem.setI16(dst, off + 1, Mem.getU16(digits200, 21 * 2));
			Mem.setI16(dst, off + 3, Mem.getU16(digits200, 47 * 2));
			Mem.setI16(dst, off + 5, Mem.getU16(digits200, 48 * 2));
			Mem.setI16(dst, off + 7, Mem.getU16(digits200, 36 * 2));
			Mem.setI16(dst, off + 9, Mem.getU16(digits200, 48 * 2));
		} else {
			var u = iv < 0 ? -iv : iv;
			if (iv < 0) Mem.setI8(dst, off, 45);
			var pos = off + numLen;
			var lut = digits200;
			while (u >= 100) {
				var q = (((u : I64) * (1374389535 : I64)) >>> 37).toInt();
				var r = (u - q * 100) * 2;
				pos -= 2;
				Mem.setI16(dst, pos, Mem.getU16(lut, r));
				u = q;
			}
			if (u >= 10) {
				pos -= 2;
				Mem.setI16(dst, pos, Mem.getU16(lut, u * 2));
			} else {
				Mem.setI8(dst, pos - 1, 48 + u);
			}
		}
	}

	// Single-allocation Latin-1 `str + int` (avoids allocating a temporary int string for `"v" + i` etc.)
	public static function concatStrInt(a:Ptr, iv:Int):Ptr {
		if ((Mem.getI32(a, Val.STR_FLAGS) & 2) != 0) return Ptr.nil();
		var la = Mem.getI32(a, Val.STR_LEN);
		var numLen = i32DigitLen(iv);
		var total = la + numLen;
		if (total >= ROPE_MIN) return concatStr(a, Rt.intToStrPtr(iv));
		var s = allocStr(total);
		var dst = s.add(Val.STR_DATA);
		var pa = a.add(Val.STR_DATA);
		var i = 0;
		while (i + 8 <= la) { Mem.setI64(dst, i, Mem.getI64(pa, i)); i += 8; }
		while (i < la) { Mem.setI8(dst, i, Mem.getU8(pa, i)); i++; }
		writeI32Ascii(dst, la, numLen, iv);
		return s;
	}

	public static function concatIntStr(iv:Int, b:Ptr):Ptr {
		if ((Mem.getI32(b, Val.STR_FLAGS) & 2) != 0) return Ptr.nil();
		var lb = Mem.getI32(b, Val.STR_LEN);
		var numLen = i32DigitLen(iv);
		var total = numLen + lb;
		if (total >= ROPE_MIN) return concatStr(Rt.intToStrPtr(iv), b);
		var s = allocStr(total);
		var dst = s.add(Val.STR_DATA);
		writeI32Ascii(dst, 0, numLen, iv);
		var pb = b.add(Val.STR_DATA);
		var j = 0;
		while (j + 8 <= lb) { Mem.setI64(dst, numLen + j, Mem.getI64(pb, j)); j += 8; }
		while (j < lb) { Mem.setI8(dst, numLen + j, Mem.getU8(pb, j)); j++; }
		return s;
	}

	static function strPieceLen(v:I64):Int {
		if (Val.isStr(v)) {
			var p = Val.asPtr(v);
			return (Mem.getI32(p, Val.STR_FLAGS) & (Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE)) != 0 ? -1 : Mem.getI32(p, Val.STR_LEN);
		}
		if (Val.isInt(v)) {
			return i32DigitLen(Val.asInt(v));
		}
		if (Val.isDbl(v)) {
			var f = Val.asDbl(v);
			if (f >= -2147483648.0 && f <= 2147483647.0) {
				var iv = Std.int(f);
				if ((iv : Float) == f) return i32DigitLen(iv);
			}
		}
		return -1;
	}

	static function writeStrPiece(dst:Ptr, off:Int, len:Int, v:I64) {
		if (Val.isStr(v)) {
			copyBytesFast(dst, off, Val.asPtr(v).add(Val.STR_DATA), len);
		} else {
			var iv = Val.isInt(v) ? Val.asInt(v) : Std.int(Val.asDbl(v));
			writeI32Ascii(dst, off, len, iv);
		}
	}

	public static function concatStr3(a:I64, b:I64, c:I64):Ptr {
		if (Val.isStr(a) && Val.isStr(b) && Val.isStr(c)) {
			var pa = Val.asPtr(a), pb = Val.asPtr(b), pc = Val.asPtr(c);
			if (((Mem.getI32(pa, Val.STR_FLAGS) | Mem.getI32(pb, Val.STR_FLAGS) | Mem.getI32(pc, Val.STR_FLAGS)) & (Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE)) == 0) {
				var la = Mem.getI32(pa, Val.STR_LEN);
				var lb = Mem.getI32(pb, Val.STR_LEN);
				var lc = Mem.getI32(pc, Val.STR_LEN);
				// long results: two binary concatenations, which make ropes (the caller falls back to them)
				if (la + lb + lc >= ROPE_MIN) return Ptr.nil();
				var s = allocStr(la + lb + lc);
				var dst = s.add(Val.STR_DATA);
				copyBytesFast(dst, 0, pa.add(Val.STR_DATA), la);
				copyBytesFast(dst, la, pb.add(Val.STR_DATA), lb);
				copyBytesFast(dst, la + lb, pc.add(Val.STR_DATA), lc);
				return s;
			}
		}
		var la = strPieceLen(a);
		if (la < 0) return Ptr.nil();
		var lb = strPieceLen(b);
		if (lb < 0) return Ptr.nil();
		var lc = strPieceLen(c);
		if (lc < 0 || la + lb + lc >= ROPE_MIN) return Ptr.nil();
		var s = allocStr(la + lb + lc);
		var dst = s.add(Val.STR_DATA);
		writeStrPiece(dst, 0, la, a);
		writeStrPiece(dst, la, lb, b);
		writeStrPiece(dst, la + lb, lc, c);
		return s;
	}

	// ---- Shapes ----

	public static function shapeFind(sh:Ptr, key:Ptr):Int {
		var cur = sh;
		while (!cur.isNull()) {
			var k = Mem.getPtr(cur, Val.SH_KEY);
			if (k == key) return Val.encodeSlot(Mem.getI32(cur, Val.SH_COUNT) - 1, Mem.getU8(cur, Val.SH_INLINE_N));
			cur = Mem.getPtr(cur, Val.SH_PARENT);
		}
		return -1;
	}

	// Symbol.hasInstance, and whether any object was ever given it as a key: until then instanceof is ordinary
	// everywhere (compiled code relies on it through the prototype epoch, bumped when that changes)
	public static var hasInstanceKey:Ptr = Ptr.nil();
	public static var hasInstanceSeen:Bool = false;

	static inline function noteNewKey(key:Ptr) {
		if (key == hasInstanceKey && !hasInstanceSeen && !key.isNull()) {
			hasInstanceSeen = true;
			bumpEpoch();
		}
	}

	public static function shapeAdd(sh:Ptr, key:Ptr):Ptr {
		var tk = Mem.getPtr(sh, Val.SH_TKEY);
		if (tk == key) return Mem.getPtr(sh, Val.SH_TDST);
		var tm = Mem.getPtr(sh, Val.SH_TMAP);
		if (!tm.isNull()) {
			var cnt = Mem.getI32(tm, 0);
			for (i in 0...cnt) {
				if (Mem.getPtr(tm, 8 + i * 16) == key) return Mem.getPtr(tm, 16 + i * 16);
			}
		}
		noteShapeLeft(Mem.getI32(sh, Val.SH_ID)); // the first transition from sh
		noteNewKey(key);
		var nsh = permAllocZero(Val.SH_SIZE);
		Mem.setI32(nsh, Val.SH_ID, nextShapeId++);
		Mem.setI32(nsh, Val.SH_COUNT, Mem.getI32(sh, Val.SH_COUNT) + 1);
		Mem.setPtr(nsh, Val.SH_PARENT, sh);
		Mem.setPtr(nsh, Val.SH_KEY, key);
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		Mem.setI32(nsh, Val.SH_INLINE_N, inlN);
		Mem.setI8(nsh, Val.SH_ATTRS, Mem.getU8(sh, Val.SH_ATTRS) & Val.A_CHAIN);
		Mem.setI32(nsh, Val.SH_ALLOC_SZ, Val.objAllocSize(inlN));
		allShapes.push(nsh);
		var nid = Mem.getI32(nsh, Val.SH_ID);
		while (fieldTypes.length < nid) fieldTypes.push(FT_GENERIC);
		fieldTypes.push(FT_NONE); // fieldTypes[nid]: the field nsh adds, no value yet
		if (tk.isNull()) {
			Mem.setPtr(sh, Val.SH_TKEY, key);
			Mem.setPtr(sh, Val.SH_TDST, nsh);
		} else {
			if (tm.isNull()) {
				tm = rawAlloc(8 + 4 * 16);
				Mem.setI32(tm, 0, 0);
				Mem.setI32(tm, 4, 4);
				Mem.setPtr(sh, Val.SH_TMAP, tm);
			}
			var cnt = Mem.getI32(tm, 0);
			var cap = Mem.getI32(tm, 4);
			if (cnt >= cap) {
				var ncap = cap * 2;
				var ntm = rawAlloc(8 + ncap * 16);
				Mem.setI32(ntm, 0, cnt);
				Mem.setI32(ntm, 4, ncap);
				for (i in 0...cnt) {
					Mem.setPtr(ntm, 8 + i * 16, Mem.getPtr(tm, 8 + i * 16));
					Mem.setPtr(ntm, 16 + i * 16, Mem.getPtr(tm, 16 + i * 16));
				}
				rawFree(tm);
				tm = ntm;
				Mem.setPtr(sh, Val.SH_TMAP, tm);
			}
			Mem.setPtr(tm, 8 + cnt * 16, key);
			Mem.setPtr(tm, 16 + cnt * 16, nsh);
			Mem.setI32(tm, 0, cnt + 1);
		}
		return nsh;
	}


	// the shape after sh with key added with attributes (A_HIDDEN, A_PERMANENT): a transition of its own, its key
	// the key with the attributes above its 48 bits (a transition's key is compared, never followed)
	public static function shapeAddAttrs(sh:Ptr, key:Ptr, attrs:Int):Ptr {
		var wk = Ptr.ofI64(key.toI64() | ((attrs : I64) << 48));
		var tk = Mem.getPtr(sh, Val.SH_TKEY);
		if (tk == wk) return Mem.getPtr(sh, Val.SH_TDST);
		var tm = Mem.getPtr(sh, Val.SH_TMAP);
		if (!tm.isNull()) {
			var cnt = Mem.getI32(tm, 0);
			for (i in 0...cnt) {
				if (Mem.getPtr(tm, 8 + i * 16) == wk) return Mem.getPtr(tm, 16 + i * 16);
			}
		}
		noteShapeLeft(Mem.getI32(sh, Val.SH_ID)); // the first transition from sh
		noteNewKey(key);
		var nsh = permAllocZero(Val.SH_SIZE);
		Mem.setI32(nsh, Val.SH_ID, nextShapeId++);
		Mem.setI32(nsh, Val.SH_COUNT, Mem.getI32(sh, Val.SH_COUNT) + 1);
		Mem.setPtr(nsh, Val.SH_PARENT, sh);
		Mem.setPtr(nsh, Val.SH_KEY, key);
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		Mem.setI32(nsh, Val.SH_INLINE_N, inlN);
		Mem.setI8(nsh, Val.SH_ATTRS, attrs | Val.A_CHAIN);
		Mem.setI32(nsh, Val.SH_ALLOC_SZ, Val.objAllocSize(inlN));
		allShapes.push(nsh);
		var nid = Mem.getI32(nsh, Val.SH_ID);
		while (fieldTypes.length < nid) fieldTypes.push(FT_GENERIC);
		fieldTypes.push(FT_NONE); // fieldTypes[nid]: the field nsh adds, no value yet
		if (tk.isNull()) {
			Mem.setPtr(sh, Val.SH_TKEY, wk);
			Mem.setPtr(sh, Val.SH_TDST, nsh);
		} else {
			if (tm.isNull()) {
				tm = rawAlloc(8 + 4 * 16);
				Mem.setI32(tm, 0, 0);
				Mem.setI32(tm, 4, 4);
				Mem.setPtr(sh, Val.SH_TMAP, tm);
			}
			var cnt = Mem.getI32(tm, 0);
			var cap = Mem.getI32(tm, 4);
			if (cnt >= cap) {
				var ncap = cap * 2;
				var ntm = rawAlloc(8 + ncap * 16);
				Mem.setI32(ntm, 0, cnt);
				Mem.setI32(ntm, 4, ncap);
				for (i in 0...cnt) {
					Mem.setPtr(ntm, 8 + i * 16, Mem.getPtr(tm, 8 + i * 16));
					Mem.setPtr(ntm, 16 + i * 16, Mem.getPtr(tm, 16 + i * 16));
				}
				rawFree(tm);
				tm = ntm;
				Mem.setPtr(sh, Val.SH_TMAP, tm);
			}
			Mem.setPtr(tm, 8 + cnt * 16, wk);
			Mem.setPtr(tm, 16 + cnt * 16, nsh);
			Mem.setI32(tm, 0, cnt + 1);
		}
		return nsh;
	}

	// ---- Flat Open-Addressed Dict ----

	public static function newDict(initCap:Int):Ptr {
		var cap = 16;
		while (cap < initCap) cap <<= 1;
		maybeCollectExternal();
		var d = allocGcZero(Val.DICT_SIZE, Val.GC_DICT);
		Mem.setI32(d, Val.DICT_MASK, cap - 1);
		Mem.setPtr(d, Val.DICT_ENTRIES, rawCalloc(cap * 16));
		Mem.setPtr(d, Val.DICT_ORDER, rawAlloc(cap * 8));
		Mem.setI32(d, Val.DICT_OCAP, cap);
		markSlabHasExt(d);
		noteExternalAlloc(cap * 24);
		return d;
	}

	static function dictGrow(d:Ptr) {
		var oldMask = Mem.getI32(d, Val.DICT_MASK);
		var oldCap = oldMask + 1;
		var newCap = oldCap * 2;
		var newMask = newCap - 1;
		var oldE = Mem.getPtr(d, Val.DICT_ENTRIES);
		var newE = rawCalloc(newCap * 16);
		var oldA = Mem.getPtr(d, Val.DICT_ATTRS);
		var newA = oldA.isNull() ? Ptr.nil() : rawCalloc(newCap);
		var live = 0;
		for (i in 0...oldCap) {
			var k = Mem.getPtr(oldE, i * 16);
			if (!k.isNull() && k.toI64() != (1 : I64)) {
				var v = Mem.getI64(oldE, i * 16 + 8);
				var idx = strHash(k) & newMask;
				while (!Mem.getPtr(newE, idx * 16).isNull()) idx = (idx + 1) & newMask;
				Mem.setPtr(newE, idx * 16, k);
				Mem.setI64(newE, idx * 16 + 8, v);
				if (!oldA.isNull()) Mem.setI8(newA, idx, Mem.getU8(oldA, i));
				live++;
			}
		}
		rawFree(oldE);
		if (!oldA.isNull()) {
			rawFree(oldA);
			Mem.setPtr(d, Val.DICT_ATTRS, newA);
		}
		Mem.setPtr(d, Val.DICT_ENTRIES, newE);
		Mem.setI32(d, Val.DICT_MASK, newMask);
		Mem.setI32(d, Val.DICT_COUNT, live);
		Mem.setI32(d, Val.DICT_USED, live);
	}

	public static function dictGet(d:Ptr, key:Ptr):I64 {
		var mask = Mem.getI32(d, Val.DICT_MASK);
		var entries = Mem.getPtr(d, Val.DICT_ENTRIES);
		var h = strHash(key);
		var idx = h & mask;
		while (true) {
			var k = Mem.getPtr(entries, idx * 16);
			if (k.isNull()) return Val.HOLE();
			if (k == key || (k.toI64() != (1 : I64) && Mem.getI32(k, Val.STR_HASH) == h && strEq(k, key))) return Mem.getI64(entries, idx * 16 + 8);
			idx = (idx + 1) & mask;
		}
	}

	public static function dictSet(d:Ptr, key:Ptr, val:I64) {
		if (isRope(key)) { dictSet(d, ropeFlat(key), val); return; } // keys are stored flat (dictGet/dictDel take a rope)
		writeBarrier(d);
		var mask = Mem.getI32(d, Val.DICT_MASK);
		var used = Mem.getI32(d, Val.DICT_USED);
		if ((used + 1) * 4 >= (mask + 1) * 3) {
			dictGrow(d);
			mask = Mem.getI32(d, Val.DICT_MASK);
		}
		var entries = Mem.getPtr(d, Val.DICT_ENTRIES);
		var h = strHash(key);
		var idx = h & mask;
		var firstTomb = -1;
		while (true) {
			var k = Mem.getPtr(entries, idx * 16);
			if (k.isNull()) {
				noteNewKey(key);
				var slot = firstTomb >= 0 ? firstTomb : idx;
				Mem.setPtr(entries, slot * 16, key);
				Mem.setI64(entries, slot * 16 + 8, val);
				var at = Mem.getPtr(d, Val.DICT_ATTRS);
				if (!at.isNull()) Mem.setI8(at, slot, 0);
				Mem.setI32(d, Val.DICT_COUNT, Mem.getI32(d, Val.DICT_COUNT) + 1);
				if (firstTomb < 0) Mem.setI32(d, Val.DICT_USED, Mem.getI32(d, Val.DICT_USED) + 1);
				// Append to insertion order list
				var oc = Mem.getI32(d, Val.DICT_OCOUNT);
				var ocap = Mem.getI32(d, Val.DICT_OCAP);
				var ord = Mem.getPtr(d, Val.DICT_ORDER);
				if (oc >= ocap) {
					var ncap = ocap * 2;
					var nord = rawAlloc(ncap * 8);
					for (i in 0...oc) Mem.setPtr(nord, i * 8, Mem.getPtr(ord, i * 8));
					rawFree(ord);
					ord = nord;
					Mem.setPtr(d, Val.DICT_ORDER, ord);
					Mem.setI32(d, Val.DICT_OCAP, ncap);
				}
				Mem.setPtr(ord, oc * 8, key);
				Mem.setI32(d, Val.DICT_OCOUNT, oc + 1);
				return;
			}
			if (k == key || (k.toI64() != (1 : I64) && Mem.getI32(k, Val.STR_HASH) == h && strEq(k, key))) {
				Mem.setI64(entries, idx * 16 + 8, val);
				return;
			}
			if (k.toI64() == (1 : I64) && firstTomb < 0) firstTomb = idx;
			idx = (idx + 1) & mask;
		}
	}

	public static function dictDel(d:Ptr, key:Ptr):Bool {
		var mask = Mem.getI32(d, Val.DICT_MASK);
		var entries = Mem.getPtr(d, Val.DICT_ENTRIES);
		var h = strHash(key);
		var idx = h & mask;
		while (true) {
			var k = Mem.getPtr(entries, idx * 16);
			if (k.isNull()) return false;
			if (k == key || (k.toI64() != (1 : I64) && Mem.getI32(k, Val.STR_HASH) == h && strEq(k, key))) {
				Mem.setPtr(entries, idx * 16, Ptr.ofI64((1 : I64))); // tombstone
				Mem.setI64(entries, idx * 16 + 8, Val.HOLE());
				Mem.setI32(d, Val.DICT_COUNT, Mem.getI32(d, Val.DICT_COUNT) - 1);
				return true;
			}
			idx = (idx + 1) & mask;
		}
	}

	// the entry index of a key, -1 where it has none
	public static function dictFind(d:Ptr, key:Ptr):Int {
		var mask = Mem.getI32(d, Val.DICT_MASK);
		var entries = Mem.getPtr(d, Val.DICT_ENTRIES);
		var h = strHash(key);
		var idx = h & mask;
		while (true) {
			var k = Mem.getPtr(entries, idx * 16);
			if (k.isNull()) return -1;
			if (k == key || (k.toI64() != (1 : I64) && Mem.getI32(k, Val.STR_HASH) == h && strEq(k, key))) return idx;
			idx = (idx + 1) & mask;
		}
	}

	// a key's attributes (Val.A_*), 0 where it has none or is not there
	public static function dictAttrs(d:Ptr, key:Ptr):Int {
		var at = Mem.getPtr(d, Val.DICT_ATTRS);
		if (at.isNull()) return 0;
		var i = dictFind(d, key);
		return i < 0 ? 0 : Mem.getU8(at, i);
	}

	// set a present key's attributes (its byte array made on the first)
	public static function dictSetAttrs(d:Ptr, key:Ptr, attrs:Int) {
		var i = dictFind(d, key);
		if (i < 0) return;
		var at = Mem.getPtr(d, Val.DICT_ATTRS);
		if (at.isNull()) {
			if (attrs == 0) return;
			at = rawCalloc(Mem.getI32(d, Val.DICT_MASK) + 1);
			Mem.setPtr(d, Val.DICT_ATTRS, at);
		}
		Mem.setI8(at, i, attrs);
	}

	// a key's attributes in a shape chain (Val.A_*), -1 where the chain does not have the key
	public static function shapeAttrs(sh:Ptr, key:Ptr):Int {
		if ((Mem.getU8(sh, Val.SH_ATTRS) & Val.A_CHAIN) == 0) return shapeFind(sh, key) < 0 ? -1 : 0;
		var cur = sh;
		while (!cur.isNull()) {
			if (Mem.getPtr(cur, Val.SH_KEY) == key) return Mem.getU8(cur, Val.SH_ATTRS) & Val.A_MASK;
			cur = Mem.getPtr(cur, Val.SH_PARENT);
		}
		return -1;
	}

	// a shaped object's new key added with attributes (A_HIDDEN, A_PERMANENT): its own transition. False where
	// the object cannot (a dictionary, or too many keys): the caller sets the key, then its attributes.
	public static function objAddAttrs(o:Ptr, key:Ptr, val:I64, attrs:Int):Bool {
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0) return false;
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		var cnt = Mem.getI32(sh, Val.SH_COUNT);
		if (cnt >= 64 || parseSmallIdx(key) >= 0) return false;
		var nsh = shapeAddAttrs(sh, key, attrs);
		objEnsureCap(o, cnt + 1);
		Mem.setPtr(o, Val.OBJ_SHAPE, nsh);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(nsh, Val.SH_ID));
		var eslot = Val.encodeSlot(cnt, Mem.getU8(nsh, Val.SH_INLINE_N));
		val = fieldValue(Mem.getI32(nsh, Val.SH_ID), val);
		objSetSlot(o, eslot, val);
		fieldStore(Mem.getI32(nsh, Val.SH_ID), val);
		return true;
	}

	// a shaped object's last key given other attributes (A_HIDDEN, A_PERMANENT): the sibling transition, the
	// same layout. False where the key is not its last one.
	public static function objReattrLast(o:Ptr, key:Ptr, attrs:Int):Bool {
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		if (Mem.getPtr(sh, Val.SH_KEY) != key) return false;
		if ((Mem.getU8(sh, Val.SH_ATTRS) & Val.A_MASK) == attrs) return true;
		var parent = Mem.getPtr(sh, Val.SH_PARENT);
		var nsh = attrs == 0 ? shapeAdd(parent, key) : shapeAddAttrs(parent, key, attrs);
		var sid = Mem.getI32(sh, Val.SH_ID);
		shapesLeft.set(sid, true);
		noteShapeLeft(sid);
		var nid = Mem.getI32(nsh, Val.SH_ID);
		// (the field keeps its value: its type, whatever it was, is the sibling's too)
		if (nid < fieldTypes.length) fieldTypes[nid] = FT_GENERIC;
		Mem.setPtr(o, Val.OBJ_SHAPE, nsh);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, nid);
		writeBarrier(o);
		return true;
	}

	// a dictionary object's elements moved to its dictionary (an index key with attributes needs an entry);
	// from then on its index keys are entries (DF_KEYS_IN_DICT)
	public static function objKeysToDict(o:Ptr) {
		var d = Mem.getPtr(o, Val.OBJ_SHAPE);
		if ((Mem.getI32(d, Val.DICT_FLAGS) & Val.DF_KEYS_IN_DICT) != 0) return;
		if (objHasElems(o)) {
			var cap = Mem.getI32(o, Val.OBJ_CAP) & 0x3FFFFFFF;
			var el = Mem.getPtr(o, Val.OBJ_OVERFLOW);
			for (i in 0...cap) {
				var v = Mem.getI64(el, i * 8);
				if (v != Val.HOLE()) dictSet(d, internHx(Std.string(i)), v);
				Mem.setI64(el, i * 8, Val.HOLE());
			}
		}
		Mem.setI32(d, Val.DICT_FLAGS, Mem.getI32(d, Val.DICT_FLAGS) | Val.DF_KEYS_IN_DICT);
		Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
		markSlabHasExt(o);
	}

	// ---- Objects ----

	public static inline function isProtoObj(o:Ptr):Bool return (Mem.getI32(o, Val.OBJ_CAP) & 0x40000000) != 0;

	public static function newRootShape(inlineN:Int = 4):Ptr {
		var sh = permAllocZero(Val.SH_SIZE);
		Mem.setI32(sh, Val.SH_ID, nextShapeId++);
		Mem.setI32(sh, Val.SH_COUNT, 0);
		Mem.setI32(sh, Val.SH_INLINE_N, inlineN);
		Mem.setI32(sh, Val.SH_ALLOC_SZ, Val.objAllocSize(inlineN));
		allShapes.push(sh);
		if (inlineN > 2 && slackOn) {
			slackRoots.push(sh);
			slackSince.push(gcCount);
		}
		return sh;
	}

	// Slack tracking. The inline slots a prototype's root shape gives its objects (Ir's ctorInlineN: 2, 4 or 8)
	// are a guess made before the constructor ran. Once objects have been made from a root shape for a whole
	// collection cycle, settleSlack gives the root and every shape descending from it the fewest inline slots
	// (2 or 4) that hold the most properties any of them has, when that is fewer, so the next objects are
	// smaller. Encoded slots stay as they were: every existing shape has no more properties than the new count,
	// and Val.encodeSlot(idx, n) == idx for idx < n. Objects already made keep their size and their unused
	// slots (the collector reads the size from the object's header); properties added to any of them later,
	// past the new count, go to the overflow storage, as they do for any object with all inline slots taken.
	static var slackOn = false;
	static var slackRoots:Array<Ptr> = [];
	static var slackSince:Array<Int> = [];

	// The root shapes made at least a collection cycle ago (or root `only`) settled
	public static function settleSlack(only:Ptr) {
		var due:Map<Int, Int> = null; // root shape id -> the most properties of a shape from it
		var from = allShapes.length;
		var i = 0;
		while (i < slackRoots.length) {
			if (only.isNull() ? gcCount < slackSince[i] + 2 : slackRoots[i] != only) {
				i++;
				continue;
			}
			var rid = Mem.getI32(slackRoots[i], Val.SH_ID);
			if (due == null) due = new Map();
			due.set(rid, 0);
			if (rid - 1 < from) from = rid - 1;
			var last = slackRoots.length - 1;
			slackRoots[i] = slackRoots[last];
			slackSince[i] = slackSince[last];
			slackRoots.pop();
			slackSince.pop();
		}
		if (due == null) return;
		// (ids are allShapes' indexes + 1, and a shape's descendants come after it)
		var tops:Array<Int> = [];
		for (k in from...allShapes.length) {
			var top = allShapes[k];
			var par = Mem.getPtr(top, Val.SH_PARENT);
			while (!par.isNull()) { top = par; par = Mem.getPtr(top, Val.SH_PARENT); }
			var tid = Mem.getI32(top, Val.SH_ID);
			tops.push(tid);
			var m = due.get(tid);
			if (m != null) {
				var c = Mem.getI32(allShapes[k], Val.SH_COUNT);
				if (c > m) due.set(tid, c);
			}
		}
		for (k in from...allShapes.length) {
			var tid = tops[k - from];
			var m = due.get(tid);
			if (m == null || m == 0) continue; // (no object has a property yet: nothing to go by)
			var fit = m <= 2 ? 2 : (m <= 4 ? 4 : 8);
			var sh = allShapes[k];
			if (fit < Mem.getU8(sh, Val.SH_INLINE_N)) {
				Mem.setI8(sh, Val.SH_INLINE_N, fit);
				Mem.setI32(sh, Val.SH_ALLOC_SZ, Val.objAllocSize(fit));
			}
		}
	}

	// The size of the objects root shape `rsh` makes, for compiled code that makes them: settled first, as the
	// code runs once the constructor is hot (the size is a constant in it)
	public static function ctorAllocSize(rsh:Ptr):Int {
		for (r in slackRoots) if (r == rsh) {
			settleSlack(rsh);
			break;
		}
		return Mem.getI32(rsh, Val.SH_ALLOC_SZ);
	}

	public static inline function objHasElems(o:Ptr):Bool {
		return Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0 && !isProtoObj(o) && Mem.getI32(o, Val.OBJ_CAP) > 0;
	}

	public static inline function objGetElemFast(o:Ptr, idx:Int):I64 {
		var cap = Mem.getI32(o, Val.OBJ_CAP);
		if (Mem.spanUlt(idx, cap)) return Mem.getI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), idx * 8);
		return Val.HOLE();
	}

	public static function objSetElemFast(o:Ptr, idx:Int, val:I64) {
		var cap = Mem.getI32(o, Val.OBJ_CAP);
		if (!Mem.spanUlt(idx, cap)) {
			var ncap = cap == 0 ? 16 : cap * 2;
			while (ncap <= idx) ncap <<= 1;
			var old = Mem.getPtr(o, Val.OBJ_OVERFLOW);
			var neu = rawAlloc(ncap * 8);
			if (!old.isNull()) {
				for (i in 0...cap) Mem.setI64(neu, i * 8, Mem.getI64(old, i * 8));
				rawFree(old);
			}
			var hole = Val.HOLE();
			for (i in cap...ncap) Mem.setI64(neu, i * 8, hole);
			Mem.setPtr(o, Val.OBJ_OVERFLOW, neu);
			Mem.setI32(o, Val.OBJ_CAP, ncap);
			markSlabHasExt(o);
			noteExternalAlloc(ncap * 8);
		}
		Mem.setI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), idx * 8, val);
		writeBarrierVal(o, val);
	}

	public static function parseSmallIdx(s:Ptr):Int {
		var len = strLen(s);
		if (len == 0 || len > 4 || (Mem.getI32(s, Val.STR_FLAGS) & (Val.STR_FLAG_UTF16 | Val.STR_FLAG_SYMBOL)) != 0) return -1;
		var c0 = Mem.getU8(s, Val.STR_DATA);
		if (c0 < 48 || c0 > 57) return -1;
		if (c0 == 48) return len == 1 ? 0 : -1;
		var n = c0 - 48;
		for (i in 1...len) {
			var c = Mem.getU8(s, Val.STR_DATA + i);
			if (c < 48 || c > 57) return -1;
			n = n * 10 + (c - 48);
		}
		return n < 4096 ? n : -1;
	}

	public static function markProto(v:I64, useRootShape:Bool = false, inlineN:Int = 4) {
		if (!Val.isObj(v)) return;
		var o = Val.asPtr(v);
		if (isProtoObj(o)) return;
		objToDict(o);
		var ecap = Mem.getI32(o, Val.OBJ_CAP);
		if (ecap > 0) {
			var el = Mem.getPtr(o, Val.OBJ_OVERFLOW);
			var d = Mem.getPtr(o, Val.OBJ_SHAPE);
			var hole = Val.HOLE();
			for (i in 0...ecap) {
				var ev = Mem.getI64(el, i * 8);
				if (ev != hole) dictSet(d, internHx(Std.string(i)), ev);
			}
			rawFree(el);
		}
		Mem.setI32(o, Val.OBJ_CAP, 0x40000000);
		var rsh = useRootShape ? rootShape : newRootShape(inlineN);
		Mem.setPtr(o, Val.OBJ_OVERFLOW, rsh);
		if (!useRootShape) {
			if (ctorKey.isNull()) ctorKey = internHx("constructor");
			var c = dictGet(Mem.getPtr(o, Val.OBJ_SHAPE), ctorKey);
			if (Val.isFn(c)) noteCtorRoot(rsh, Mem.getI32(Val.asPtr(c), Val.FN_PROTO_ID));
		}
	}

	// Root shapes of constructors' prototypes: root shape id -> the constructor's code (Proto id). Code that makes
	// a new function or class each time it runs gives each its own prototype, so its objects new shapes each time.
	// Code that makes classes once, at startup (a Class.create helper), has as many prototypes, and properties on
	// its objects are as polymorphic as their classes. What tells re-creation apart is that it goes on: a new root
	// for code that already had one, once code has been optimized (`optimized`, set by the SSA builder), marks
	// that code's prototypes' objects as re-created (Proto.ctorRecreated).
	static var rootOwner:Map<Int, Int> = new Map();
	static var ctorKey:Ptr = Ptr.nil();
	public static var optimized = false;

	public static function noteCtorRoot(rsh:Ptr, pid:Int) {
		if (pid < 0 || pid >= Ir.protos.length || rsh.isNull()) return;
		var rsid = Mem.getI32(rsh, Val.SH_ID);
		if (rootOwner.exists(rsid)) return;
		rootOwner.set(rsid, pid);
		var p = Ir.protos[pid];
		if (++p.ctorRoots >= 2 && optimized) p.ctorRecreated = true;
	}

	// Shape `sid` descends from the root shape of a prototype of a constructor re-created as the program runs
	// (see rootOwner): the next objects made the same way have the same layout, in other shapes
	public static function recreatedShape(sid:Int):Bool {
		var sh = shapeById(sid);
		if (sh.isNull()) return false;
		var par = Mem.getPtr(sh, Val.SH_PARENT);
		while (!par.isNull()) { sh = par; par = Mem.getPtr(sh, Val.SH_PARENT); }
		var pid = rootOwner.get(Mem.getI32(sh, Val.SH_ID));
		return pid != null && Ir.protos[pid].ctorRecreated;
	}

	public static inline function newObj(proto:I64):Ptr {
		var sh:Ptr;
		if (Val.isObj(proto)) {
			var po = Val.asPtr(proto);
			if (!isProtoObj(po)) markProto(proto);
			sh = Mem.getPtr(po, Val.OBJ_OVERFLOW);
			if (sh.isNull()) sh = rootShape;
		} else if (proto == Val.NULL()) {
			sh = nullProtoShape;
		} else {
			sh = newRootShape(4);
		}
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		var o = allocGc(Val.objPayloadSize(inlN), Val.GC_OBJ);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(sh, Val.SH_ID));
		Mem.setI32(o, Val.OBJ_CAP, 0);
		Mem.setPtr(o, Val.OBJ_SHAPE, sh);
		Mem.setPtr(o, Val.OBJ_OVERFLOW, Ptr.nil());
		Mem.setI64(o, Val.OBJ_PROTO, proto);
		return o;
	}

	public static inline function newObjN(proto:I64, inlineN:Int):Ptr {
		var sh = inlineN == 2 ? rootShape2 : (inlineN == 8 ? rootShape8 : rootShape);
		var o = allocGc(Val.objPayloadSize(inlineN == 2 || inlineN == 8 ? inlineN : 4), Val.GC_OBJ);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(sh, Val.SH_ID));
		Mem.setI32(o, Val.OBJ_CAP, 0);
		Mem.setPtr(o, Val.OBJ_SHAPE, sh);
		Mem.setPtr(o, Val.OBJ_OVERFLOW, Ptr.nil());
		Mem.setI64(o, Val.OBJ_PROTO, proto);
		return o;
	}

	public static inline function newObjWithShape(proto:I64, sh:Ptr, sid:Int):Ptr {
		var inlN = !sh.isNull() ? Mem.getU8(sh, Val.SH_INLINE_N) : 4;
		var o = allocGc(Val.objPayloadSize(inlN), Val.GC_OBJ);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, sid);
		Mem.setI32(o, Val.OBJ_CAP, 0);
		Mem.setPtr(o, Val.OBJ_SHAPE, sh);
		Mem.setPtr(o, Val.OBJ_OVERFLOW, Ptr.nil());
		Mem.setI64(o, Val.OBJ_PROTO, proto);
		return o;
	}

	public static inline function objGetSlot(o:Ptr, slot:Int):I64 {
		if (slot < Val.OBJ_INLINE_N) return Mem.getI64(o, Val.OBJ_INLINE + slot * 8);
		return Mem.getI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), (slot - Val.OBJ_INLINE_N) * 8);
	}

	public static inline function objSetSlot(o:Ptr, slot:Int, val:I64) {
		if (slot < Val.OBJ_INLINE_N) {
			Mem.setI64(o, Val.OBJ_INLINE + slot * 8, val);
		} else {
			Mem.setI64(Mem.getPtr(o, Val.OBJ_OVERFLOW), (slot - Val.OBJ_INLINE_N) * 8, val);
		}
		writeBarrierVal(o, val);
	}

	public static function objEnsureCap(o:Ptr, count:Int) {
		var inlN = Mem.getU8(Mem.getPtr(o, Val.OBJ_SHAPE), Val.SH_INLINE_N);
		if (count <= inlN) return;
		var need = count - inlN;
		var cap = Mem.getI32(o, Val.OBJ_CAP);
		if (need <= cap) return;
		var ncap = cap == 0 ? 4 : cap * 2;
		while (ncap < need) ncap <<= 1;
		var old = Mem.getPtr(o, Val.OBJ_OVERFLOW);
		var neu = rawAlloc(ncap * 8);
		if (!old.isNull()) {
			for (i in 0...cap) Mem.setI64(neu, i * 8, Mem.getI64(old, i * 8));
			rawFree(old);
		}
		Mem.setPtr(o, Val.OBJ_OVERFLOW, neu);
		Mem.setI32(o, Val.OBJ_CAP, ncap);
		markSlabHasExt(o);
		noteExternalAlloc(ncap * 8);
	}

	public static function objToDict(o:Ptr) {
		if (Mem.getI32(o, Val.OBJ_SHAPE_ID) == 0) return;
		var leftSid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		shapesLeft.set(leftSid, true);
		noteShapeLeft(leftSid);
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		var cnt = Mem.getI32(sh, Val.SH_COUNT);
		var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
		var d = newDict(cnt * 2 + 8);
		// Collect keys in creation order
		var keys:Array<Ptr> = [];
		var attrs:Array<Int> = null;
		var cur = sh;
		while (!cur.isNull()) {
			var k = Mem.getPtr(cur, Val.SH_KEY);
			if (!k.isNull()) {
				keys.push(k);
				var a = Mem.getU8(cur, Val.SH_ATTRS) & Val.A_MASK;
				if (a != 0) {
					if (attrs == null) attrs = [];
					attrs.push(keys.length - 1);
					attrs.push(a);
				}
			}
			cur = Mem.getPtr(cur, Val.SH_PARENT);
		}
		// (an index key with attributes: the index keys stay entries, DF_KEYS_IN_DICT)
		var keysInDict = false;
		if (attrs != null) {
			var j = 0;
			while (j < attrs.length) {
				if (parseSmallIdx(keys[attrs[j]]) >= 0) keysInDict = true;
				j += 2;
			}
		}
		var i = keys.length - 1;
		var slot = 0;
		var intIdx:Array<Int> = null;
		var intVals:Array<I64> = null;
		while (i >= 0) {
			var k = keys[i];
			var v = objGetSlot(o, Val.encodeSlot(slot, inlN));
			var idx = keysInDict ? -1 : parseSmallIdx(k);
			if (idx >= 0) {
				if (intIdx == null) { intIdx = []; intVals = []; }
				intIdx.push(idx);
				intVals.push(v);
			} else {
				dictSet(d, k, v);
			}
			slot++;
			i--;
		}
		var ov = Mem.getPtr(o, Val.OBJ_OVERFLOW);
		if (!ov.isNull()) { rawFree(ov); Mem.setPtr(o, Val.OBJ_OVERFLOW, Ptr.nil()); }
		// (the shape's attributes, its keys' own in the dictionary)
		if (attrs != null) {
			var j = 0;
			while (j < attrs.length) {
				dictSetAttrs(d, keys[attrs[j]], attrs[j + 1]);
				j += 2;
			}
		}
		if (keysInDict) {
			Mem.setI32(d, Val.DICT_FLAGS, Mem.getI32(d, Val.DICT_FLAGS) | Val.DF_KEYS_IN_DICT);
			// (the JIT's element fast paths skip the object)
			Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
			markSlabHasExt(o);
		}
		Mem.setI32(o, Val.OBJ_SHAPE_ID, 0);
		Mem.setI32(o, Val.OBJ_CAP, 0);
		Mem.setPtr(o, Val.OBJ_SHAPE, d);
		writeBarrier(o);
		if (intIdx != null) {
			for (j in 0...intIdx.length) objSetElemFast(o, intIdx[j], intVals[j]);
		}
	}

	// ---- Arrays (Packed INT32 -> DBL -> VAL -> HOLEY) ----

	public static inline function elemSize(kind:Int):Int {
		return switch kind {
			case Val.ELEM_INT | Val.ELEM_HOLEY_INT | Val.ELEM_I32 | Val.ELEM_U32 | Val.ELEM_F32: 4;
			case Val.ELEM_U8 | Val.ELEM_I8 | Val.ELEM_U8C: 1;
			case Val.ELEM_I16 | Val.ELEM_U16: 2;
			case _: 8;
		}
	}

	public static function newArr(len:Int, cap:Int, kind:Int, proto:I64):Ptr {
		if (cap < len) cap = len;
		var esz = elemSize(kind);
		var dataBytes = cap > 0 ? cap * esz : 0;
		if (kind < Val.ELEM_U8 && dataBytes <= Val.ARR_INLINE_BYTES) {
			var a = allocGc(Val.ARR_SIZE, Val.GC_ARR);
			var data = a.add(Val.ARR_INLINE);
			if (len > 0) {
				Mem.setI64(a, Val.ARR_INLINE, (0 : I64));
				Mem.setI64(a, Val.ARR_INLINE + 8, (0 : I64));
				Mem.setI64(a, Val.ARR_INLINE + 16, (0 : I64));
				Mem.setI64(a, Val.ARR_INLINE + 24, (0 : I64));
				Mem.setI64(a, Val.ARR_INLINE + 32, (0 : I64));
				Mem.setI64(a, Val.ARR_INLINE + 40, (0 : I64));
			}
			Mem.setI32(a, Val.ARR_LEN, len);
			Mem.setI32(a, Val.ARR_CAP, esz == 4 ? Val.ARR_INLINE_INT_CAP : Val.ARR_INLINE_VAL_CAP);
			Mem.setI32(a, Val.ARR_KIND, kind);
			Mem.setI32(a, Val.ARR_FLAGS, 0);
			Mem.setPtr(a, Val.ARR_DATA, data);
			Mem.setI64(a, Val.ARR_PROTO, proto);
			Mem.setPtr(a, Val.ARR_PROPS, Ptr.nil());
			if (Val.isHoleyKind(kind)) fillHoles(data, kind, 0, len);
			return a;
		}
		if (dataBytes > 0) {
			noteExternalAlloc(dataBytes);
			maybeCollectExternal();
		}
		var a = allocGc(Val.ARR_SIZE, Val.GC_ARR);
		var data = dataBytes > 0 ? rawCalloc(dataBytes) : Ptr.nil();
		if (dataBytes > 0) markSlabHasExt(a);
		Mem.setI32(a, Val.ARR_LEN, len);
		Mem.setI32(a, Val.ARR_CAP, cap);
		Mem.setI32(a, Val.ARR_KIND, kind);
		Mem.setI32(a, Val.ARR_FLAGS, kind >= Val.ELEM_U8 ? 1 : 0);
		Mem.setPtr(a, Val.ARR_DATA, data);
		Mem.setI64(a, Val.ARR_PROTO, proto);
		Mem.setPtr(a, Val.ARR_PROPS, Ptr.nil());
		if (Val.isHoleyKind(kind)) fillHoles(data, kind, 0, len);
		return a;
	}

	// Writes holes into [from, to) of a holey kind's data.
	public static function fillHoles(data:Ptr, kind:Int, from:Int, to:Int) {
		if (kind == Val.ELEM_HOLEY_INT) {
			for (k in from...to) Mem.setI32(data, k * 4, Val.HOLE_I32);
		} else {
			var hole = Val.HOLE();
			for (k in from...to) Mem.setI64(data, k * 8, hole);
		}
	}

	// Makes room for holes in [len, to) (a write past the length, or a longer length) and writes them;
	// a packed array becomes the holey kind of its element type first.
	public static function arrExtendHoley(a:Ptr, to:Int) {
		var kind = Mem.getI32(a, Val.ARR_KIND);
		var hk = holeyKindOf(kind);
		if (hk != kind) arrTransition(a, hk);
		arrGrow(a, to);
		var len = Mem.getI32(a, Val.ARR_LEN);
		fillHoles(Mem.getPtr(a, Val.ARR_DATA), hk, len, to);
		Mem.setI32(a, Val.ARR_LEN, to);
	}

	public static inline function holeyKindOf(kind:Int):Int {
		return switch kind {
			case Val.ELEM_INT: Val.ELEM_HOLEY_INT;
			case Val.ELEM_DBL: Val.ELEM_HOLEY_DBL;
			case Val.ELEM_VAL: Val.ELEM_HOLEY;
			case _: kind;
		}
	}

	public static function newArrHoley(len:Int, proto:I64):Ptr {
		if (len <= Val.ARR_INLINE_VAL_CAP) {
			var a = allocGc(Val.ARR_SIZE, Val.GC_ARR);
			var data = a.add(Val.ARR_INLINE);
			var hole = Val.HOLE();
			for (i in 0...len) Mem.setI64(data, i * 8, hole);
			Mem.setI32(a, Val.ARR_LEN, len);
			Mem.setI32(a, Val.ARR_CAP, Val.ARR_INLINE_VAL_CAP);
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_HOLEY_DBL);
			Mem.setI32(a, Val.ARR_FLAGS, 0);
			Mem.setPtr(a, Val.ARR_DATA, data);
			Mem.setI64(a, Val.ARR_PROTO, proto);
			Mem.setPtr(a, Val.ARR_PROPS, Ptr.nil());
			return a;
		}
		var dataBytes = len * 8;
		noteExternalAlloc(dataBytes);
		maybeCollectExternal();
		var a = allocGc(Val.ARR_SIZE, Val.GC_ARR);
		var data = rawAlloc(dataBytes);
		markSlabHasExt(a);
		var hole = Val.HOLE();
		for (i in 0...len) Mem.setI64(data, i * 8, hole);
		Mem.setI32(a, Val.ARR_LEN, len);
		Mem.setI32(a, Val.ARR_CAP, len);
		Mem.setI32(a, Val.ARR_KIND, Val.ELEM_HOLEY_DBL);
		Mem.setI32(a, Val.ARR_FLAGS, 0);
		Mem.setPtr(a, Val.ARR_DATA, data);
		Mem.setI64(a, Val.ARR_PROTO, proto);
		Mem.setPtr(a, Val.ARR_PROPS, Ptr.nil());
		return a;
	}

	public static function newArrView(len:Int, kind:Int, dataPtr:Ptr, proto:I64, abVal:I64, byteOff:Int, byteLen:Int):Ptr {
		var a = allocGc(Val.ARR_SIZE, Val.GC_ARR);
		Mem.setI32(a, Val.ARR_LEN, len);
		Mem.setI32(a, Val.ARR_CAP, len);
		Mem.setI32(a, Val.ARR_KIND, kind);
		Mem.setI32(a, Val.ARR_FLAGS, 1 | Val.ARR_FLAG_SHARED);
		Mem.setPtr(a, Val.ARR_DATA, dataPtr);
		Mem.setI64(a, Val.ARR_PROTO, proto);
		Mem.setPtr(a, Val.ARR_PROPS, Ptr.nil());
		Mem.setI64(a, Val.ARR_BUF, abVal);
		Mem.setI32(a, Val.ARR_BYTE_OFF, byteOff);
		Mem.setI32(a, Val.ARR_BYTE_LEN, byteLen);
		return a;
	}

	public static function arrGrow(a:Ptr, need:Int) {
		var cap = Mem.getI32(a, Val.ARR_CAP);
		if (need <= cap) return;
		var ncap = cap < 8 ? 8 : cap * 2;
		while (ncap < need) ncap <<= 1;
		var kind = Mem.getI32(a, Val.ARR_KIND);
		var esz = elemSize(kind);
		var len = Mem.getI32(a, Val.ARR_LEN);
		var old = Mem.getPtr(a, Val.ARR_DATA);
		var neu = rawAlloc(ncap * esz);
		if (!old.isNull() && len > 0) {
			var bytes = len * esz;
			var i = 0;
			while (i + 8 <= bytes) { Mem.setI64(neu, i, Mem.getI64(old, i)); i += 8; }
			while (i < bytes) { Mem.setI8(neu, i, Mem.getU8(old, i)); i++; }
		}
		if (!old.isNull() && old != a.add(Val.ARR_INLINE)) rawFree(old);
		Mem.setPtr(a, Val.ARR_DATA, neu);
		Mem.setI32(a, Val.ARR_CAP, ncap);
		markSlabHasExt(a);
		noteExternalAlloc(ncap * esz);
	}

	public static function arrTransition(a:Ptr, newKind:Int) {
		var oldKind = Mem.getI32(a, Val.ARR_KIND);
		if (oldKind == newKind) return;
		var len = Mem.getI32(a, Val.ARR_LEN);
		var cap = Mem.getI32(a, Val.ARR_CAP);
		var old = Mem.getPtr(a, Val.ARR_DATA);
		if ((oldKind == Val.ELEM_VAL || oldKind == Val.ELEM_HOLEY_DBL) && newKind == Val.ELEM_HOLEY) {
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_HOLEY);
			return;
		}
		if (oldKind == Val.ELEM_DBL && newKind == Val.ELEM_HOLEY_DBL) {
			// a DBL element is a canonical double (< TAG_MIN), so it is already a HOLEY_DBL element
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_HOLEY_DBL);
			return;
		}
		if (oldKind == Val.ELEM_INT && newKind == Val.ELEM_HOLEY_INT) {
			// HOLE_I32 is an int a packed array can hold: such an array has to take a wider holey kind
			for (i in 0...len) {
				if (Mem.getI32(old, i * 4) == Val.HOLE_I32) { arrTransition(a, Val.ELEM_HOLEY_DBL); return; }
			}
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_HOLEY_INT);
			return;
		}
		if (oldKind == Val.ELEM_HOLEY_INT && newKind == Val.ELEM_INT) {
			// only when no element is a hole (the caller knows)
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_INT);
			return;
		}
		if ((oldKind == Val.ELEM_HOLEY_DBL || oldKind == Val.ELEM_HOLEY) && newKind == Val.ELEM_VAL) {
			var hole = Val.HOLE();
			var undef = Val.UNDEF();
			for (i in 0...len) {
				if (Mem.getI64(old, i * 8) == hole) Mem.setI64(old, i * 8, undef);
			}
			Mem.setI32(a, Val.ARR_KIND, Val.ELEM_VAL);
			return;
		}
		if (len == 0 && old == a.add(Val.ARR_INLINE) && newKind < Val.ELEM_U8) {
			Mem.setI32(a, Val.ARR_CAP, elemSize(newKind) == 4 ? Val.ARR_INLINE_INT_CAP : Val.ARR_INLINE_VAL_CAP);
			Mem.setI32(a, Val.ARR_KIND, newKind);
			return;
		}
		var ncap = cap < len ? len : cap;
		var neu = ncap > 0 ? rawAlloc(ncap * 8) : Ptr.nil();
		if (oldKind == Val.ELEM_INT) {
			if (newKind == Val.ELEM_DBL || newKind == Val.ELEM_HOLEY_DBL) {
				for (i in 0...len) Mem.setF64(neu, i * 8, (Mem.getI32(old, i * 4) : Float));
			} else {
				for (i in 0...len) Mem.setI64(neu, i * 8, Val.ofInt(Mem.getI32(old, i * 4)));
			}
		} else if (oldKind == Val.ELEM_HOLEY_INT) {
			// to HOLEY_DBL or HOLEY: the holes stay holes; to VAL they read as undefined
			var hole = newKind == Val.ELEM_VAL ? Val.UNDEF() : Val.HOLE();
			for (i in 0...len) {
				var v = Mem.getI32(old, i * 4);
				Mem.setI64(neu, i * 8, v == Val.HOLE_I32 ? hole : (newKind == Val.ELEM_HOLEY_DBL || newKind == Val.ELEM_DBL ? Mem.f64Bits((v : Float)) : Val.ofInt(v)));
			}
		} else if (oldKind == Val.ELEM_DBL) {
			for (i in 0...len) Mem.setI64(neu, i * 8, Val.ofDbl(Mem.getF64(old, i * 8)));
		} else {
			for (i in 0...len) Mem.setI64(neu, i * 8, Mem.getI64(old, i * 8));
		}
		if (!old.isNull() && old != a.add(Val.ARR_INLINE)) rawFree(old);
		Mem.setPtr(a, Val.ARR_DATA, neu);
		if (!neu.isNull()) markSlabHasExt(a);
		Mem.setI32(a, Val.ARR_CAP, ncap);
		Mem.setI32(a, Val.ARR_KIND, newKind);
	}

	public static inline function arrGet(a:Ptr, idx:Int):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (Mem.spanUlt(idx, len)) {
			var kind = Mem.getI32(a, Val.ARR_KIND);
			var data = Mem.getPtr(a, Val.ARR_DATA);
			if (kind == Val.ELEM_INT) return Val.ofInt(Mem.getI32(data, idx * 4));
			if (kind == Val.ELEM_DBL) return Val.ofDbl(Mem.getF64(data, idx * 8));
			if (kind == Val.ELEM_VAL) return Mem.getI64(data, idx * 8);
			return arrGetSlow(a, idx, kind, data);
		}
		return Val.UNDEF();
	}

	// arrGet for a script's a[i]: a negative i is a property name, not past the end
	public static inline function arrGetElem(a:Ptr, idx:Int):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (Mem.spanUlt(idx, len)) {
			var kind = Mem.getI32(a, Val.ARR_KIND);
			var data = Mem.getPtr(a, Val.ARR_DATA);
			if (kind == Val.ELEM_INT) return Val.ofInt(Mem.getI32(data, idx * 4));
			if (kind == Val.ELEM_DBL) return Val.ofDbl(Mem.getF64(data, idx * 8));
			if (kind == Val.ELEM_VAL) return Mem.getI64(data, idx * 8);
			return arrGetSlow(a, idx, kind, data);
		}
		return idx < 0 ? arrGetNegative(a, idx) : Val.UNDEF();
	}

	// a negative index: on an array an ordinary property ("-1"), on a typed array nothing (a canonical numeric
	// string that is not a valid index)
	@:noInline
	static function arrGetNegative(a:Ptr, idx:Int):I64 {
		if (Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8) return Val.UNDEF();
		return Rt.getProp(Val.ofArr(a), internStr(Rt.intToStrPtr(idx)));
	}

	@:noInline
	static function arrGetSlow(a:Ptr, idx:Int, kind:Int, data:Ptr):I64 {
		return switch kind {
			case Val.ELEM_HOLEY_INT:
				var v = Mem.getI32(data, idx * 4);
				v == Val.HOLE_I32 ? holeGet(a, idx) : Val.ofInt(v);
			case Val.ELEM_HOLEY | Val.ELEM_HOLEY_DBL:
				var v = Mem.getI64(data, idx * 8);
				v == Val.HOLE() ? holeGet(a, idx) : v;
			case Val.ELEM_U8 | Val.ELEM_U8C: Val.ofInt(Mem.getU8(data, idx));
			case Val.ELEM_I8: Val.ofInt(Mem.getI8(data, idx));
			case Val.ELEM_I16: Val.ofInt(Mem.getI16(data, idx * 2));
			case Val.ELEM_U16: Val.ofInt(Mem.getU16(data, idx * 2));
			case Val.ELEM_I32: Val.ofInt(Mem.getI32(data, idx * 4));
			case Val.ELEM_U32:
				var u = (Mem.getI32(data, idx * 4) : I64) & Val.LOW32();
				u <= (0x7FFFFFFF : I64) ? Val.ofInt(u.toInt()) : Val.ofDbl((u.toInt() : Float) + 4294967296.0);
			case Val.ELEM_F64: Val.ofDbl(Mem.getF64(data, idx * 8));
			case Val.ELEM_F32: Val.ofDbl(Mem.getF32(data, idx * 4));
			case Val.ELEM_I64: Val.ofSym(newBigInt(BigNum.ofInt64(Mem.getI64(data, idx * 8), true)));
			case Val.ELEM_U64: Val.ofSym(newBigInt(BigNum.ofInt64(Mem.getI64(data, idx * 8), false)));
			case _: Val.UNDEF();
		}
	}

	// arrSet's in-place store, where the array takes it as it is (an index it holds, a value of its kind, no
	// attributes): false where arrSetSlow's work is needed
	public static inline function arrSetFast(a:Ptr, idx:Int, val:I64):Bool {
		var len = Mem.getI32(a, Val.ARR_LEN);
		var kind = Mem.getI32(a, Val.ARR_KIND);
		if (!Mem.spanUlt(idx, len)) return false;
		var data = Mem.getPtr(a, Val.ARR_DATA);
		if (kind == Val.ELEM_INT && Val.isInt(val)) {
			Mem.setI32(data, idx * 4, Val.asInt(val));
			return true;
		}
		if ((kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL) && Val.isNum(val)) {
			Mem.setI64(data, idx * 8, Val.ofDbl(Val.toNumFast(val)));
			return true;
		}
		if (kind == Val.ELEM_HOLEY_INT && Val.isInt(val) && Val.asInt(val) != Val.HOLE_I32) {
			Mem.setI32(data, idx * 4, Val.asInt(val));
			return true;
		}
		if (kind == Val.ELEM_VAL || (kind == Val.ELEM_HOLEY && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0)) {
			Mem.setI64(data, idx * 8, val);
			writeBarrierVal(a, val);
			return true;
		}
		return false;
	}

	public static function arrSet(a:Ptr, idx:Int, val:I64) {
		var len = Mem.getI32(a, Val.ARR_LEN);
		var kind = Mem.getI32(a, Val.ARR_KIND);
		if (Mem.spanUlt(idx, len)) {
			var data = Mem.getPtr(a, Val.ARR_DATA);
			if (kind == Val.ELEM_INT && Val.isInt(val)) {
				Mem.setI32(data, idx * 4, Val.asInt(val));
				return;
			}
			if ((kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL) && Val.isNum(val)) {
				Mem.setI64(data, idx * 8, Val.ofDbl(Val.toNumFast(val)));
				return;
			}
			if (kind == Val.ELEM_HOLEY_INT && Val.isInt(val) && Val.asInt(val) != Val.HOLE_I32) {
				Mem.setI32(data, idx * 4, Val.asInt(val));
				return;
			}
			// (an array with slow elements is ELEM_HOLEY: Val.ARR_FLAG_SLOW_ELEMS)
			if (kind == Val.ELEM_VAL || (kind == Val.ELEM_HOLEY && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0)) {
				Mem.setI64(data, idx * 8, val);
				writeBarrierVal(a, val);
				return;
			}
		}
		arrSetSlow(a, idx, val);
	}

	@:noInline
	public static function arrSetSlow(a:Ptr, idx:Int, val:I64) {
		if (idx < 0 || (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0) {
			if (Mem.getI32(a, Val.ARR_KIND) < Val.ELEM_U8) {
				if (idx < 0) Rt.setProp(Val.ofArr(a), internStr(Rt.intToStrPtr(idx)), val);
				else if (!Rt.arraySetIndex(a, idx, val) && !Rt.hasExc) Rt.refusedWrite(Val.ofArr(a), Ptr.nil(), val);
				return;
			}
		}
		arrSetBody(a, idx, val);
	}

	// an element written as a plain one (no attributes looked at: the caller has)
	@:noInline
	public static function arrSetRaw(a:Ptr, idx:Int, val:I64) {
		arrSetBody(a, idx, val);
	}

	static inline function arrSetBody(a:Ptr, idx:Int, val:I64) {
		if (idx < 0) return;
		writeBarrierVal(a, val);
		var kind = Mem.getI32(a, Val.ARR_KIND);
		var len = Mem.getI32(a, Val.ARR_LEN);
		// TypedArray fixed length: the value converted first (ToBigInt for a BigInt kind, else ToNumber; a throw
		// stores nothing), then an index past the end ignored (IntegerIndexedElementSet)
		if (kind >= Val.ELEM_U8) {
			if (kind == Val.ELEM_I64 || kind == Val.ELEM_U64) {
				var b = Val.isBigInt(val) ? val : BigIntRt.toBigInt(val);
				if (b == Val.EXC() || Rt.hasExc || idx < 0 || idx >= len) return;
				Mem.setI64(Mem.getPtr(a, Val.ARR_DATA), idx * 8, BigNum.toInt64(BigIntRt.num(b)));
				return;
			}
			var f = Val.isNum(val) ? Val.toNumFast(val) : Rt.toNum(val);
			if (Rt.hasExc || idx < 0 || idx >= len) return;
			var data = Mem.getPtr(a, Val.ARR_DATA);
			var iv = Val.isInt(val) ? Val.asInt(val) : Rt.toInt32(Val.ofDbl(f));
			switch kind {
				case Val.ELEM_U8 | Val.ELEM_I8: Mem.setI8(data, idx, iv);
				case Val.ELEM_U8C:
					var c:Int;
					if (f != f || f <= 0.0) c = 0;
					else if (f >= 255.0) c = 255;
					else {
						var fl = Math.ffloor(f);
						var diff = f - fl;
						if (diff < 0.5) c = Std.int(fl);
						else if (diff > 0.5) c = Std.int(fl) + 1;
						else {
							var fi = Std.int(fl);
							c = (fi & 1) == 0 ? fi : fi + 1; // ES6 round-half-to-even
						}
					}
					Mem.setI8(data, idx, c);
				case Val.ELEM_I16 | Val.ELEM_U16: Mem.setI16(data, idx * 2, iv);
				case Val.ELEM_I32 | Val.ELEM_U32: Mem.setI32(data, idx * 4, iv);
				case Val.ELEM_F64: Mem.setF64(data, idx * 8, f);
				case Val.ELEM_F32: Mem.setF32(data, idx * 4, f);
				case _:
			}
			return;
		}
		// A write past the length leaves holes: the array takes the holey kind of its elements
		if (idx > len) {
			arrExtendHoley(a, idx);
			kind = Mem.getI32(a, Val.ARR_KIND);
			len = idx;
		}
		// Check element kind transition
		if (kind == Val.ELEM_INT) {
			if (!Val.isInt(val)) {
				if (Val.isDbl(val)) { arrTransition(a, Val.ELEM_DBL); kind = Val.ELEM_DBL; }
				else { arrTransition(a, Val.ELEM_VAL); kind = Val.ELEM_VAL; }
			}
		} else if (kind == Val.ELEM_DBL) {
			if (!Val.isNum(val)) { arrTransition(a, Val.ELEM_VAL); kind = Val.ELEM_VAL; }
		} else if (kind == Val.ELEM_HOLEY_DBL) {
			if (!Val.isNum(val)) { arrTransition(a, Val.ELEM_HOLEY); kind = Val.ELEM_HOLEY; }
		} else if (kind == Val.ELEM_HOLEY_INT) {
			if (!Val.isInt(val) || Val.asInt(val) == Val.HOLE_I32) {
				kind = Val.isNum(val) ? Val.ELEM_HOLEY_DBL : Val.ELEM_HOLEY;
				arrTransition(a, kind);
			}
		}
		if (idx == len) {
			arrGrow(a, len + 1);
			Mem.setI32(a, Val.ARR_LEN, len + 1);
		}
		var data = Mem.getPtr(a, Val.ARR_DATA);
		if (kind == Val.ELEM_INT || kind == Val.ELEM_HOLEY_INT) Mem.setI32(data, idx * 4, Val.asInt(val));
		else if (kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL) Mem.setI64(data, idx * 8, Val.ofDbl(Val.toNumFast(val)));
		else Mem.setI64(data, idx * 8, val);
	}

	// Whether idx is an element of a (not a hole); a plain array's holes are its only missing indices below its length.
	public static inline function arrHas(a:Ptr, idx:Int):Bool {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (idx < 0 || idx >= len) return false;
		var kind = Mem.getI32(a, Val.ARR_KIND);
		return !Val.isHoleyKind(kind) || !arrIsHole(Mem.getPtr(a, Val.ARR_DATA), kind, idx) || holeHas(a, idx);
	}

	// A hole is a missing own element: reading it, or asking whether the index is there, goes on to the
	// prototype chain (Array.prototype[i] = x shows through every hole at i).
	@:noInline
	static function holeGet(a:Ptr, idx:Int):I64 {
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0) {
			var own = Rt.arrayOwnSlowGet(a, idx);
			if (own != Val.HOLE()) return own;
		}
		var proto = Mem.getI64(a, Val.ARR_PROTO);
		return Val.isNullish(proto) ? Val.UNDEF() : Rt.getElemSlow(proto, Val.ofInt(idx), Ptr.nil());
	}

	@:noInline
	static function holeHas(a:Ptr, idx:Int):Bool {
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0 && Rt.arrayHasSlowOwn(a, idx)) return true;
		var proto = Mem.getI64(a, Val.ARR_PROTO);
		return !Val.isNullish(proto) && Rt.inOp(Val.ofInt(idx), proto);
	}

	// Whether idx is an own element of a (a hole is not; the prototype chain is not looked at).
	public static inline function arrHasOwn(a:Ptr, idx:Int):Bool {
		var kind = Mem.getI32(a, Val.ARR_KIND);
		return idx >= 0 && idx < Mem.getI32(a, Val.ARR_LEN) && (!Val.isHoleyKind(kind) || !arrIsHole(Mem.getPtr(a, Val.ARR_DATA), kind, idx));
	}

	public static inline function arrIsHole(data:Ptr, kind:Int, idx:Int):Bool {
		return kind == Val.ELEM_HOLEY_INT ? Mem.getI32(data, idx * 4) == Val.HOLE_I32 : Mem.getI64(data, idx * 8) == Val.HOLE();
	}

	// Makes idx (< length) a hole (delete): a packed array takes its holey kind.
	public static function arrMakeHole(a:Ptr, idx:Int) {
		var kind = Mem.getI32(a, Val.ARR_KIND);
		var hk = holeyKindOf(kind);
		if (hk != kind) arrTransition(a, hk);
		hk = Mem.getI32(a, Val.ARR_KIND);
		var data = Mem.getPtr(a, Val.ARR_DATA);
		if (hk == Val.ELEM_HOLEY_INT) Mem.setI32(data, idx * 4, Val.HOLE_I32) else Mem.setI64(data, idx * 8, Val.HOLE());
	}

	// Array.prototype.push of one value on an array: its new length as a value, or EXC (an array with slow
	// elements refusing it: Rt.arrayPush)
	public static function arrPushVal(a:Ptr, val:I64):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		var cap = Mem.getI32(a, Val.ARR_CAP);
		var kind = Mem.getI32(a, Val.ARR_KIND);
		if (len < cap) {
			var data = Mem.getPtr(a, Val.ARR_DATA);
			if (kind == Val.ELEM_INT && Val.isInt(val)) {
				Mem.setI32(data, len * 4, Val.asInt(val));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return Val.ofInt(len + 1);
			}
			if ((kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL) && Val.isNum(val)) {
				Mem.setI64(data, len * 8, Val.ofDbl(Val.toNumFast(val)));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return Val.ofInt(len + 1);
			}
			if (kind == Val.ELEM_HOLEY_INT && Val.isInt(val) && Val.asInt(val) != Val.HOLE_I32) {
				Mem.setI32(data, len * 4, Val.asInt(val));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return Val.ofInt(len + 1);
			}
			if (kind == Val.ELEM_VAL || (kind == Val.ELEM_HOLEY && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0)) {
				Mem.setI64(data, len * 8, val);
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				writeBarrierVal(a, val);
				return Val.ofInt(len + 1);
			}
		}
		if ((Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0 && kind < Val.ELEM_U8) return Rt.arrayPush(a, val);
		return Val.ofInt(arrPush(a, val));
	}

	public static function arrPush(a:Ptr, val:I64):Int {
		var len = Mem.getI32(a, Val.ARR_LEN);
		var cap = Mem.getI32(a, Val.ARR_CAP);
		var kind = Mem.getI32(a, Val.ARR_KIND);
		if (len < cap) {
			var data = Mem.getPtr(a, Val.ARR_DATA);
			if (kind == Val.ELEM_INT && Val.isInt(val)) {
				Mem.setI32(data, len * 4, Val.asInt(val));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return len + 1;
			}
			if ((kind == Val.ELEM_DBL || kind == Val.ELEM_HOLEY_DBL) && Val.isNum(val)) {
				Mem.setI64(data, len * 8, Val.ofDbl(Val.toNumFast(val)));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return len + 1;
			}
			if (kind == Val.ELEM_HOLEY_INT && Val.isInt(val) && Val.asInt(val) != Val.HOLE_I32) {
				Mem.setI32(data, len * 4, Val.asInt(val));
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				return len + 1;
			}
			if (kind == Val.ELEM_VAL || (kind == Val.ELEM_HOLEY && (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0)) {
				Mem.setI64(data, len * 8, val);
				Mem.setI32(a, Val.ARR_LEN, len + 1);
				writeBarrierVal(a, val);
				return len + 1;
			}
		}
		if (len == 0 && kind == Val.ELEM_INT && !Val.isInt(val) && Mem.getPtr(a, Val.ARR_DATA) == a.add(Val.ARR_INLINE)) {
			// the first element of an empty array in its inline storage: the array takes that element's kind
			// (what arrSetSlow's transition does, without the detour)
			var inl = a.add(Val.ARR_INLINE);
			Mem.setI32(a, Val.ARR_CAP, Val.ARR_INLINE_VAL_CAP);
			if (Val.isDbl(val)) {
				Mem.setI32(a, Val.ARR_KIND, Val.ELEM_DBL);
				Mem.setI64(inl, 0, val);
			} else {
				Mem.setI32(a, Val.ARR_KIND, Val.ELEM_VAL);
				Mem.setI64(inl, 0, val);
				writeBarrierVal(a, val);
			}
			Mem.setI32(a, Val.ARR_LEN, 1);
			return 1;
		}
		arrSetSlow(a, len, val);
		return len + 1;
	}

	public static inline function arrPop(a:Ptr):I64 {
		var len = Mem.getI32(a, Val.ARR_LEN);
		if (len <= 0) return Val.UNDEF();
		var nlen = len - 1;
		var v = arrGet(a, nlen);
		Mem.setI32(a, Val.ARR_LEN, nlen);
		return v;
	}

	// ---- Functions, Cells, Upvals & Iterators ----

	public static function newCell(initVal:I64):Ptr {
		var c = allocGc(8, Val.GC_CELL);
		Mem.setI64(c, 0, initVal);
		return c;
	}

	public static function newUpvals(count:Int):Ptr {
		if (count <= 0) return Ptr.nil();
		return allocGcZero(count * 8, Val.GC_UPVALS);
	}

	public static function newIter(v0:I64, v1:I64, len:Int, origSid:Int = 0):Ptr {
		var it = allocGc(32, Val.GC_ITER);
		Mem.setI64(it, 0, v0);
		Mem.setI64(it, 8, v1);
		Mem.setI32(it, 16, 0);
		Mem.setI32(it, 20, len);
		Mem.setI32(it, 24, origSid);
		Mem.setI32(it, 28, 0);
		return it;
	}

	public static function newFn(protoId:Int, arity:Int, meta:Ptr, upvals:Ptr, ctorProto:I64):Ptr {
		var f = allocGcZero(Val.FN_SIZE, Val.GC_FN);
		Mem.setI32(f, Val.FN_PROTO_ID, protoId);
		Mem.setI32(f, Val.FN_ARITY, arity);
		Mem.setPtr(f, Val.FN_META, meta);
		Mem.setPtr(f, Val.FN_UPVALS, upvals);
		Mem.setI64(f, Val.FN_CTOR_PROTO, ctorProto);
		Mem.setI64(f, Val.FN_PROTO, Val.NULL());
		Mem.setI64(f, Val.FN_HOME, Val.NULL());
		return f;
	}
}
