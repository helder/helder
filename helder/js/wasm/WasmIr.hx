package helder.js.wasm;

import haxe.ds.Vector;
import hxmc.I64;

// Stitch-inspired flat-slot Wasm IR:
// Every Wasm stack operand is mapped during single-pass validation to a dense frame slot
// (0..localCount-1 = params + locals, localCount..maxSlots-1 = operand stack slots).
// Instructions are packed into a dense Int array (4 ints per op: [op, dst, a, b])
// with immediate constants in side vectors so both the interpreter and the ARM64/x86_64
// Baseline JIT operate on the exact same validated flat-slot stream!
class WasmIr {
	// Control & Misc
	public static inline var OP_NOP = 0;
	public static inline var OP_UNREACHABLE = 1;
	public static inline var OP_JMP = 2; // a = targetPc
	public static inline var OP_BR_IF = 3; // dst = condSlot, a = targetPc (jump if != 0)
	public static inline var OP_BR_IF_Z = 4; // dst = condSlot, a = targetPc (jump if == 0)
	public static inline var OP_BR_TABLE = 5; // dst = idxSlot, a = brTableIdx
	public static inline var OP_RETURN = 6; // dst = firstResultSlot, a = resultCount
	public static inline var OP_CALL = 7; // dst = argBaseSlot, a = funcIdx, b = resBaseSlot
	public static inline var OP_CALL_INDIRECT = 8; // dst = argBaseSlot, a = typeIdx, b = (tableIdx << 16) | idxSlot
	public static inline var OP_MOV = 9; // dst = dstSlot, a = srcSlot
	public static inline var OP_MOV_RANGE = 10; // dst = dstBase, a = srcBase, b = count
	public static inline var OP_SELECT = 11; // dst = dstSlot, a = (val1Slot << 16) | val2Slot, b = condSlot

	// Constants (immediate fused!)
	public static inline var OP_I32_CONST = 12; // dst = slot, a = imm32
	public static inline var OP_I64_CONST = 13; // dst = slot, a = i64ConstIdx
	public static inline var OP_F32_CONST = 14; // dst = slot, a = rawBits32
	public static inline var OP_F64_CONST = 15; // dst = slot, a = f64ConstIdx
	public static inline var OP_REF_NULL = 16; // dst = slot, a = refType
	public static inline var OP_REF_FUNC = 17; // dst = slot, a = funcIdx
	public static inline var OP_REF_IS_NULL = 18; // dst = dstSlot, a = srcSlot

	// Globals
	public static inline var OP_GLOBAL_GET = 19; // dst = dstSlot, a = globalIdx
	public static inline var OP_GLOBAL_SET = 20; // dst = srcSlot, a = globalIdx

	// Memory loads & stores: dst = valSlot, a = addrSlot, b = memArgIdx (offset in memOffsets[b], memIdx=0)
	public static inline var OP_I32_LOAD = 21;
	public static inline var OP_I64_LOAD = 22;
	public static inline var OP_F32_LOAD = 23;
	public static inline var OP_F64_LOAD = 24;
	public static inline var OP_I32_LOAD8_S = 25;
	public static inline var OP_I32_LOAD8_U = 26;
	public static inline var OP_I32_LOAD16_S = 27;
	public static inline var OP_I32_LOAD16_U = 28;
	public static inline var OP_I64_LOAD8_S = 29;
	public static inline var OP_I64_LOAD8_U = 30;
	public static inline var OP_I64_LOAD16_S = 31;
	public static inline var OP_I64_LOAD16_U = 32;
	public static inline var OP_I64_LOAD32_S = 33;
	public static inline var OP_I64_LOAD32_U = 34;

	public static inline var OP_I32_STORE = 35;
	public static inline var OP_I64_STORE = 36;
	public static inline var OP_F32_STORE = 37;
	public static inline var OP_F64_STORE = 38;
	public static inline var OP_I32_STORE8 = 39;
	public static inline var OP_I32_STORE16 = 40;
	public static inline var OP_I64_STORE8 = 41;
	public static inline var OP_I64_STORE16 = 42;
	public static inline var OP_I64_STORE32 = 43;

	public static inline var OP_MEM_SIZE = 44; // dst = slot, a = memIdx
	public static inline var OP_MEM_GROW = 45; // dst = dstSlot, a = deltaSlot, b = memIdx
	public static inline var OP_MEM_COPY = 46; // dst = dstAddrSlot, a = srcAddrSlot, b = lenSlot
	public static inline var OP_MEM_FILL = 47; // dst = dstAddrSlot, a = valSlot, b = lenSlot
	public static inline var OP_MEM_INIT = 48; // dst = dataIdx, a = (dstSlot << 16) | srcSlot, b = lenSlot
	public static inline var OP_DATA_DROP = 49; // a = dataIdx

	// Table ops
	public static inline var OP_TABLE_GET = 50; // dst = dstSlot, a = idxSlot, b = tableIdx
	public static inline var OP_TABLE_SET = 51; // dst = idxSlot, a = valSlot, b = tableIdx
	public static inline var OP_TABLE_SIZE = 52; // dst = dstSlot, a = tableIdx
	public static inline var OP_TABLE_GROW = 53; // dst = dstSlot, a = (valSlot << 16) | deltaSlot, b = tableIdx
	public static inline var OP_TABLE_FILL = 54; // dst = tableIdx, a = (iSlot << 16) | valSlot, b = nSlot
	public static inline var OP_TABLE_COPY = 55; // dst = (dstTbl << 16) | srcTbl, a = (dSlot << 16) | sSlot, b = nSlot
	public static inline var OP_TABLE_INIT = 56; // dst = (tblIdx << 16) | elemIdx, a = (dSlot << 16) | sSlot, b = nSlot
	public static inline var OP_ELEM_DROP = 57; // a = elemIdx

	// i32 ops (dst, a, b)
	public static inline var OP_I32_EQZ = 60;
	public static inline var OP_I32_EQ = 61;
	public static inline var OP_I32_NE = 62;
	public static inline var OP_I32_LT_S = 63;
	public static inline var OP_I32_LT_U = 64;
	public static inline var OP_I32_GT_S = 65;
	public static inline var OP_I32_GT_U = 66;
	public static inline var OP_I32_LE_S = 67;
	public static inline var OP_I32_LE_U = 68;
	public static inline var OP_I32_GE_S = 69;
	public static inline var OP_I32_GE_U = 70;
	public static inline var OP_I32_CLZ = 71;
	public static inline var OP_I32_CTZ = 72;
	public static inline var OP_I32_POPCNT = 73;
	public static inline var OP_I32_ADD = 74;
	public static inline var OP_I32_SUB = 75;
	public static inline var OP_I32_MUL = 76;
	public static inline var OP_I32_DIV_S = 77;
	public static inline var OP_I32_DIV_U = 78;
	public static inline var OP_I32_REM_S = 79;
	public static inline var OP_I32_REM_U = 80;
	public static inline var OP_I32_AND = 81;
	public static inline var OP_I32_OR = 82;
	public static inline var OP_I32_XOR = 83;
	public static inline var OP_I32_SHL = 84;
	public static inline var OP_I32_SHR_S = 85;
	public static inline var OP_I32_SHR_U = 86;
	public static inline var OP_I32_ROTL = 87;
	public static inline var OP_I32_ROTR = 88;
	// Stitch-style immediate variants for hottest i32 ops
	public static inline var OP_I32_ADD_IMM = 89; // dst = slot, a = srcSlot, b = imm32
	public static inline var OP_I32_SUB_IMM = 90;
	public static inline var OP_I32_LT_S_IMM = 91;

	// i64 ops
	public static inline var OP_I64_EQZ = 95;
	public static inline var OP_I64_EQ = 96;
	public static inline var OP_I64_NE = 97;
	public static inline var OP_I64_LT_S = 98;
	public static inline var OP_I64_LT_U = 99;
	public static inline var OP_I64_GT_S = 100;
	public static inline var OP_I64_GT_U = 101;
	public static inline var OP_I64_LE_S = 102;
	public static inline var OP_I64_LE_U = 103;
	public static inline var OP_I64_GE_S = 104;
	public static inline var OP_I64_GE_U = 105;
	public static inline var OP_I64_CLZ = 106;
	public static inline var OP_I64_CTZ = 107;
	public static inline var OP_I64_POPCNT = 108;
	public static inline var OP_I64_ADD = 109;
	public static inline var OP_I64_SUB = 110;
	public static inline var OP_I64_MUL = 111;
	public static inline var OP_I64_DIV_S = 112;
	public static inline var OP_I64_DIV_U = 113;
	public static inline var OP_I64_REM_S = 114;
	public static inline var OP_I64_REM_U = 115;
	public static inline var OP_I64_AND = 116;
	public static inline var OP_I64_OR = 117;
	public static inline var OP_I64_XOR = 118;
	public static inline var OP_I64_SHL = 119;
	public static inline var OP_I64_SHR_S = 120;
	public static inline var OP_I64_SHR_U = 121;
	public static inline var OP_I64_ROTL = 122;
	public static inline var OP_I64_ROTR = 123;

	// f32 ops
	public static inline var OP_F32_EQ = 125;
	public static inline var OP_F32_NE = 126;
	public static inline var OP_F32_LT = 127;
	public static inline var OP_F32_GT = 128;
	public static inline var OP_F32_LE = 129;
	public static inline var OP_F32_GE = 130;
	public static inline var OP_F32_ABS = 131;
	public static inline var OP_F32_NEG = 132;
	public static inline var OP_F32_CEIL = 133;
	public static inline var OP_F32_FLOOR = 134;
	public static inline var OP_F32_TRUNC = 135;
	public static inline var OP_F32_NEAREST = 136;
	public static inline var OP_F32_SQRT = 137;
	public static inline var OP_F32_ADD = 138;
	public static inline var OP_F32_SUB = 139;
	public static inline var OP_F32_MUL = 140;
	public static inline var OP_F32_DIV = 141;
	public static inline var OP_F32_MIN = 142;
	public static inline var OP_F32_MAX = 143;
	public static inline var OP_F32_COPYSIGN = 144;

	// f64 ops
	public static inline var OP_F64_EQ = 145;
	public static inline var OP_F64_NE = 146;
	public static inline var OP_F64_LT = 147;
	public static inline var OP_F64_GT = 148;
	public static inline var OP_F64_LE = 149;
	public static inline var OP_F64_GE = 150;
	public static inline var OP_F64_ABS = 151;
	public static inline var OP_F64_NEG = 152;
	public static inline var OP_F64_CEIL = 153;
	public static inline var OP_F64_FLOOR = 154;
	public static inline var OP_F64_TRUNC = 155;
	public static inline var OP_F64_NEAREST = 156;
	public static inline var OP_F64_SQRT = 157;
	public static inline var OP_F64_ADD = 158;
	public static inline var OP_F64_SUB = 159;
	public static inline var OP_F64_MUL = 160;
	public static inline var OP_F64_DIV = 161;
	public static inline var OP_F64_MIN = 162;
	public static inline var OP_F64_MAX = 163;
	public static inline var OP_F64_COPYSIGN = 164;

	// Conversions, reinterprets, sign-extensions, saturating truncations
	public static inline var OP_I32_WRAP_I64 = 165;
	public static inline var OP_I32_TRUNC_F32_S = 166;
	public static inline var OP_I32_TRUNC_F32_U = 167;
	public static inline var OP_I32_TRUNC_F64_S = 168;
	public static inline var OP_I32_TRUNC_F64_U = 169;
	public static inline var OP_I64_EXTEND_I32_S = 170;
	public static inline var OP_I64_EXTEND_I32_U = 171;
	public static inline var OP_I64_TRUNC_F32_S = 172;
	public static inline var OP_I64_TRUNC_F32_U = 173;
	public static inline var OP_I64_TRUNC_F64_S = 174;
	public static inline var OP_I64_TRUNC_F64_U = 175;
	public static inline var OP_F32_CONVERT_I32_S = 176;
	public static inline var OP_F32_CONVERT_I32_U = 177;
	public static inline var OP_F32_CONVERT_I64_S = 178;
	public static inline var OP_F32_CONVERT_I64_U = 179;
	public static inline var OP_F32_DEMOTE_F64 = 180;
	public static inline var OP_F64_CONVERT_I32_S = 181;
	public static inline var OP_F64_CONVERT_I32_U = 182;
	public static inline var OP_F64_CONVERT_I64_S = 183;
	public static inline var OP_F64_CONVERT_I64_U = 184;
	public static inline var OP_F64_PROMOTE_F32 = 185;
	public static inline var OP_I32_REINTERPRET_F32 = 186;
	public static inline var OP_I64_REINTERPRET_F64 = 187;
	public static inline var OP_F32_REINTERPRET_I32 = 188;
	public static inline var OP_F64_REINTERPRET_I64 = 189;
	public static inline var OP_I32_EXTEND8_S = 190;
	public static inline var OP_I32_EXTEND16_S = 191;
	public static inline var OP_I64_EXTEND8_S = 192;
	public static inline var OP_I64_EXTEND16_S = 193;
	public static inline var OP_I64_EXTEND32_S = 194;
	public static inline var OP_I32_TRUNC_SAT_F32_S = 195;
	public static inline var OP_I32_TRUNC_SAT_F32_U = 196;
	public static inline var OP_I32_TRUNC_SAT_F64_S = 197;
	public static inline var OP_I32_TRUNC_SAT_F64_U = 198;
	public static inline var OP_I64_TRUNC_SAT_F32_S = 199;
	public static inline var OP_I64_TRUNC_SAT_F32_U = 200;
	public static inline var OP_I64_TRUNC_SAT_F64_S = 201;
	public static inline var OP_I64_TRUNC_SAT_F64_U = 202;

	// Wasm 2.0 128-bit SIMD (0xFD prefix)
	public static inline var OP_V128_CONST = 203; // dst = slot, a = v128ConstIdx (lo = v128Consts[a*2], hi = v128Consts[a*2+1])
	public static inline var OP_SIMD_UN = 204; // dst = dstSlot, a = srcSlot, b = subOp
	public static inline var OP_SIMD_BIN = 205; // dst = dstSlot, a = (srcA << 16) | srcB, b = subOp
	public static inline var OP_SIMD_TERN = 206; // dst = dstSlot, a = (srcA << 16) | srcB, b = (subOp << 16) | srcC
	public static inline var OP_SIMD_MEM = 207; // dst = valSlot, a = (addrSlot << 16) | memArgIdx, b = (subOp << 8) | laneIdx
	public static inline var OP_SIMD_LANE = 208; // dst = dstSlot, a = (srcA << 16) | srcB, b = (subOp << 8) | laneIdx

	// References, exceptions
	public static inline var OP_GC = 209; // dst = first operand's slot and the result's, a = (immediate << 8) | WasmGc.exec's op, b = immediate
	public static inline var OP_CALL_REF = 210; // dst = argBaseSlot, a = refSlot
	public static inline var OP_MARK = 211; // what comes next may throw: where it is, for tries
	public static inline var OP_THROW = 212; // dst = argBaseSlot, a = tagIdx
	public static inline var OP_THROW_REF = 213; // dst = exnref slot
	public static inline var OP_RETHROW = 214; // a = the catch's try

	public final code:Vector<Int>; // 4 ints per instruction: [op, dst, a, b]
	public final opCount:Int;
	public final maxSlots:Int;
	public final localCount:Int;
	public final resultCount:Int;
	public final i64Consts:Vector<I64>;
	public final f64Consts:Vector<Float>;
	public final memOffsets:Vector<I64>;
	public final memIdxs:Vector<Int>;
	public final v128Consts:Vector<I64>;
	public final brTables:Array<BrTableInfo>;
	public final hasRefs:Bool;
	public final hasCalls:Bool;
	public final hasGlobals:Bool;
	public final hasMemGrow:Bool;
	public final hasSimd:Bool;
	public final tries:Array<TryRegion>; // (an inner one before those around it)

	public function new(code:Vector<Int>, opCount:Int, maxSlots:Int, localCount:Int, resultCount:Int, i64Consts:Vector<I64>, f64Consts:Vector<Float>,
			memOffsets:Vector<I64>, memIdxs:Vector<Int>, v128Consts:Vector<I64>, brTables:Array<BrTableInfo>, hasRefs:Bool, hasCalls:Bool, hasGlobals:Bool,
			hasMemGrow:Bool, hasSimd:Bool, tries:Array<TryRegion>) {
		this.code = code;
		this.opCount = opCount;
		this.maxSlots = maxSlots;
		this.localCount = localCount;
		this.resultCount = resultCount;
		this.i64Consts = i64Consts;
		this.f64Consts = f64Consts;
		this.memOffsets = memOffsets;
		this.memIdxs = memIdxs;
		this.v128Consts = v128Consts;
		this.brTables = brTables;
		this.hasRefs = hasRefs;
		this.hasCalls = hasCalls;
		this.hasGlobals = hasGlobals;
		this.hasMemGrow = hasMemGrow;
		this.hasSimd = hasSimd;
		this.tries = tries;
	}
}

@:structInit
class BrTableInfo {
	public var targets:Array<Int>; // PCs for labels 0..N-1
	public var defaultTarget:Int;
	public var copyDsts:Array<Int>; // base dst slot for each label's arity copy (-1 if arity 0)
	public var copySrcs:Array<Int>; // base src slot at br_table site
	public var copyCounts:Array<Int>; // arity per label
	public var defaultDst:Int;
	public var defaultSrc:Int;
	public var defaultCount:Int;
}

// Where a try's body is in the code, and what catches there
@:structInit
class TryRegion {
	public var id:Int; // (its rethrow's)
	public var start:Int;
	public var end:Int;
	public var depth:Int; // of its block
	public var catches:Array<CatchClause>;
	public var delegate:Int = -1; // the depth of the block handling it instead
}

@:structInit
class CatchClause {
	public var tag:Int; // -1: all
	public var ref:Bool; // the exnref after its arguments
	public var dst:Int;
	public var pc:Int;
}
