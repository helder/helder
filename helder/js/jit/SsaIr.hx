package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.ProxyRt;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.SsaInline;
import helder.js.jit.SsaOpt;
import helder.js.jit.SsaSra;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 Feedback-Driven Typed SSA IR, Builder, Type-Refiner, and Linear-Scan Register Allocator.
// Architecture-independent (shared by SsaA64 and SsaX64); cleanly MIR-aligned for future hxmc unification.

// Arrays of n equal elements made at their size: an array comprehension grows by pushes
class SsaArr {
	public static function ints(n:Int, v:Int):Array<Int> {
		var a:Array<Int> = [];
		if (n <= 0) return a;
		a.resize(n);
		if (v != 0) for (i in 0...n) a[i] = v;
		return a;
	}

	public static function bools(n:Int):Array<Bool> {
		var a:Array<Bool> = [];
		if (n > 0) a.resize(n);
		return a;
	}
}

class SsaRep {
	public static inline var VAL  = 0; // NaN-boxed 64-bit Val (GPR)
	public static inline var I32  = 1; // Unboxed signed 32-bit int (GPR)
	public static inline var F64  = 2; // Unboxed IEEE-754 double (FPR)
	public static inline var PTR  = 3; // Unboxed 48-bit raw pointer (GPR)
	public static inline var BOOL = 4; // Unboxed 0/1 boolean (GPR)
}

class SsaCmp {
	public static inline var LT   = 0;
	public static inline var LTE  = 1;
	public static inline var GT   = 2;
	public static inline var GTE  = 3;
	public static inline var EQ   = 4;
	public static inline var NEQ  = 5;
	public static inline var NLT  = 6;  // !(a < b)  (>= or NaN)
	public static inline var NLTE = 7;  // !(a <= b) (> or NaN)
	public static inline var NGT  = 8;  // !(a > b)  (<= or NaN)
	public static inline var NGTE = 9;  // !(a >= b) (< or NaN)
}

class SsaOp {
	public static inline var NOP             = 0;
	public static inline var CONST_I32       = 1;  // imm = int32
	public static inline var CONST_F64       = 2;  // imm64 = f64 bits
	public static inline var CONST_VAL       = 3;  // imm64 = NaN-boxed Val
	public static inline var PARAM           = 4;  // imm = bytecode vreg
	public static inline var PHI             = 5;  // args = pred values (parallel to block.preds)
	public static inline var MOV             = 6;  // a = src

	// Guards & boxing/unboxing (jump to shared cold deoptId on guard failure!)
	public static inline var GUARD_CTOR_SHAPE = 7; // a = ntVal(VAL), imm = expectedRootSid (deoptId)
	public static inline var TO_I32_TRUNC    = 8;  // a = VAL -> I32 (int32 or finite dbl |d|<2^52 trunc; deoptId)
	public static inline var GUARD_FN_PID    = 9;  // a = VAL, imm = expected protoId (deoptId)
	public static inline var UNBOX_I32       = 10; // a = VAL -> I32 (deoptId)
	public static inline var UNBOX_F64       = 11; // a = VAL -> F64 (accepts int32 or dbl; deoptId)
	public static inline var BOX_I32         = 12; // a = I32 -> VAL
	public static inline var BOX_F64         = 13; // a = F64 -> VAL
	public static inline var BOX_BOOL        = 14; // a = BOOL -> VAL
	public static inline var I32_TO_F64      = 15; // a = I32 -> F64
	public static inline var GUARD_OBJ_SHAPE = 16; // a = VAL, imm = shapeId -> PTR(Obj*) (deoptId)
	public static inline var GUARD_ARR       = 17; // a = VAL, imm = elemKind (-1 = any), imm2 = 1 for a store (deoptId) -> PTR(Arr*)
	public static inline var GUARD_EPOCH     = 18; // imm = wantEpoch (deoptId)
	public static inline var GUARD_BOUNDS    = 19; // a = idx(I32), b = len(I32) (deoptId)

	// Unboxed I32 arithmetic (native hardware overflow -> deoptId!)
	public static inline var ADD_I32_OVF     = 20;
	public static inline var SUB_I32_OVF     = 21;
	public static inline var MUL_I32_OVF     = 22;
	public static inline var NEG_I32_OVF     = 23;
	public static inline var ADD_I32         = 24; // wrapping 32-bit
	public static inline var SUB_I32         = 25;
	public static inline var DIV_I32         = 26; // signed int32 div, deopts on div0 / INT_MIN/-1
	public static inline var MOD_I32_POS     = 27; // a % b (deopts if a < 0 || b <= 0)
	public static inline var BAND_I32        = 28;
	public static inline var BOR_I32         = 29;
	public static inline var BXOR_I32        = 30;
	public static inline var SHL_I32         = 31;
	public static inline var SAR_I32         = 32;
	public static inline var BNOT_I32        = 33;
	public static inline var MUL_I32         = 34; // wrapping 32-bit Math.imul
	public static inline var USHR_VAL        = 35; // a = I32, b = I32 -> VAL (int32 if <2^31 else f64!)
	public static inline var USHR_I32        = 36; // a = I32, b = I32 -> I32 holding the uint32 a >>> b (only for unsigned uses: MOD_U32)
	public static inline var REL_CMP_H       = 38; // a = VAL, b = VAL, imm = SsaCmp.LT..GTE -> BOOL (ints inline, else H_REL_CMP: may run JS)
	public static inline var MOD_U32         = 37; // a = I32 as uint32, b = I32 -> I32 a % b (exact: 0 <= result < |b|; deopts if b == 0)

	// Unboxed F64 arithmetic
	public static inline var ADD_F64         = 40;
	public static inline var SUB_F64         = 41;
	public static inline var MUL_F64         = 42;
	public static inline var DIV_F64         = 43;
	public static inline var NEG_F64         = 44;
	public static inline var SQRT_F64        = 45;
	public static inline var ABS_F64         = 46;

	// Comparisons & boolean ops -> BOOL
	public static inline var CMP_I32         = 50; // imm = SsaCmp, a, b -> BOOL
	public static inline var CMP_F64         = 51; // imm = SsaCmp, a, b -> BOOL
	public static inline var CMP_VAL_EQ      = 52; // imm = isEq(1/0), a, b -> BOOL (deopts on str/dbl!)
	public static inline var IS_NULLISH      = 53; // a = VAL -> BOOL
	public static inline var IS_UNDEF        = 54; // a = VAL -> BOOL
	public static inline var IS_NULL         = 55; // a = VAL -> BOOL
	public static inline var LNOT_BOOL       = 56; // a = BOOL -> BOOL
	public static inline var TRUTHY          = 57; // a = VAL -> BOOL (may call helper!)

	// Object, Array, Global & Call ops
	public static inline var LOAD_SLOT       = 60; // a = Obj*(PTR), imm = slotIdx -> VAL
	public static inline var STORE_SLOT      = 61; // a = Obj*(PTR), b = VAL, imm = slotIdx
	public static inline var LOAD_ARR_LEN    = 62; // a = Arr*(PTR) -> I32
	public static inline var LOAD_ARR_DATA   = 63; // a = Arr*(PTR) -> PTR
	public static inline var LOAD_ARR_I32    = 64; // a = data*(PTR), b = idx(I32) -> I32
	public static inline var LOAD_ARR_F64    = 65; // a = data*(PTR), b = idx(I32) -> F64
	public static inline var LOAD_ARR_VAL    = 66; // a = data*(PTR), b = idx(I32) -> VAL
	public static inline var LOAD_ARR_HOLEY  = 67; // a = data*(PTR), b = idx(I32), deoptId -> VAL (deopt on HOLE)
	public static inline var STORE_ARR_I32   = 68; // a = data*(PTR), b = idx(I32), c = I32
	public static inline var STORE_ARR_F64   = 69; // a = data*(PTR), b = idx(I32), c = F64
	public static inline var STORE_ARR_VAL   = 70; // a = data*(PTR), b = idx(I32), c = VAL
	public static inline var LOAD_GLOB       = 71; // imm = slotIdx, deoptId -> VAL (deopt on HOLE)
	public static inline var STORE_GLOB      = 72; // a = VAL, imm = slotIdx, deoptId (deopt unless the write state is GLOB_MANY)
	public static inline var GET_PROP_IC     = 73; // a = VAL, imm = picIdx -> VAL (calls helper)
	public static inline var SET_PROP_IC     = 74; // a = VAL, b = VAL, imm = picIdx (calls helper)
	public static inline var GET_ELEM_IC     = 75; // a = VAL, b = VAL, imm = eicIdx -> VAL (calls helper)
	public static inline var SET_ELEM_IC     = 76; // a = VAL, b = VAL, c = VAL, imm = eicIdx (calls helper)
	public static inline var GET_LEN_IC      = 77; // a = VAL -> VAL (calls helper)
	public static inline var CALL_IC         = 78; // a = self(VAL/-1), b = fn(VAL), args = argVals, imm = cicIdx, imm2 = isMethod
	public static inline var BIN_VAL_HELPER  = 79; // a = VAL, b = VAL, imm = helperId (H_ADD/SUB/MUL/DIV/MOD/POW/REL)
	public static inline var NEW_OBJ_H       = 80; // -> VAL (calls H_NEW_OBJ(Rt.objProto))
	public static inline var NEW_ARR_H       = 81; // args = elemVals -> VAL (calls H_NEW_ARR)
	public static inline var CALL_NEW_IC     = 82; // a = callee(VAL), b = newTarget(VAL), args = argVals, imm = cicIdx -> VAL
	public static inline var LOAD_UPVAL      = 83; // imm = upvalIdx, a = fn(VAL) whose upval (-1: this frame's function) -> VAL
	public static inline var STORE_UPVAL     = 84; // a = VAL, imm = upvalIdx, b = fn(VAL) whose upval (-1: this frame's function)
	public static inline var UNARY_VAL_HELPER = 85; // a = VAL, imm = helperId (H_TYPEOF/H_TO_STR/H_TO_OBJ/H_THROW/H_INC_VAL...) -> VAL
	public static inline var LOOSE_EQ_H      = 86; // a = VAL, b = VAL, imm = isEq(1/0) -> BOOL
	public static inline var ARR_PUSH_FAST   = 87; // a = arr(VAL), b = val(VAL) -> I32 (inline push, cold H_ARR_PUSH)
	public static inline var ARR_POP_FAST    = 88; // a = arr(VAL) -> VAL (inline pop, cold H_ARR_POP)
	public static inline var ALLOC_CTOR_OBJ  = 89; // a = newTarget(VAL), deoptId -> VAL (inline ctor Obj alloc, cold H_NEW_OBJ)
	public static inline var CTOR_RET_SEL    = 90; // a = ctorRet(VAL), b = inst(VAL) -> VAL (isObj/Arr/Fn(a) ? a : b)
	public static inline var GUARD_CTOR_PROTO = 92; // a = fn(VAL), imm64 = expectedCtorProto(Val), deoptId
	public static inline var LOAD_ARR_HOLEY_DBL = 93; // a = data*(PTR), b = idx(I32), deoptId -> F64 (deopt on >= TAG_MIN)
	public static inline var F64_TO_I32_TRUNC = 94; // a = F64, deoptId -> I32 (inline JS ToInt32 truncation, deopt if >= 2^52/NaN)
	public static inline var F64_TO_I32_EXACT = 95; // a = F64, deoptId -> I32 (exact int32 conversion, deopt otherwise)
	public static inline var GUARD_RANGE      = 96; // args = [init, bound, baseInit, len], imm = minOff, imm2 = maxOff, imm64 = isIncl(1/0), deoptId
	public static inline var VIRTUAL_ARGS     = 97; // virtual `arguments` marker -> VAL (never materialized)
	public static inline var ARGS_LEN         = 98; // -> I32 (reads argc from regs[vaLenReg])
	public static inline var ARGS_GET         = 99; // a = idx(I32) -> VAL (bounds-checked regs[vaBaseReg + idx])
	public static inline var STR_CHARCODEAT   = 100; // a = str(VAL), b = idx(I32), deoptId -> I32 (Latin-1 fast path)
	public static inline var STR_CHARAT       = 101; // a = str(VAL), b = idx(I32), deoptId -> VAL (Latin-1 ASCII fast path)
	public static inline var MIN_I32          = 102; // a = I32, b = I32 -> I32
	public static inline var MAX_I32          = 103; // a = I32, b = I32 -> I32
	public static inline var MIN_F64          = 104; // a = F64, b = F64 -> F64
	public static inline var MAX_F64          = 105; // a = F64, b = F64 -> F64
	public static inline var RX_EXEC_FAST     = 106; // a = rx(VAL), b = str(VAL) -> VAL (calls H_RX_EXEC)
	public static inline var STR_REPLACE_FAST = 107; // a = str(VAL), b = pat(VAL), c = repl(VAL) -> VAL (calls H_STR_REPLACE)
	public static inline var INSTANCEOF_FAST  = 108; // a = lhs(VAL), b = ctor(VAL) -> BOOL (inline proto walk, cold H_INSTOF)
	public static inline var LOAD_ARR_INT_HOLEY  = 109; // a = data*(PTR), b = idx(I32), c = arr*(PTR), deoptId -> VAL (ELEM_INT|ELEM_VAL|ELEM_HOLEY)
	public static inline var STORE_ARR_INT_HOLEY = 110; // a = data*(PTR), b = idx(I32), c = val(VAL), args = [arr*(PTR)], deoptId
	public static inline var POW_F64             = 111; // a = F64, b = F64 -> F64 (leaf H_POW_F64)
	public static inline var MOD_F64             = 112; // a = F64, b = F64 -> F64 (leaf H_MOD_F64)
	public static inline var STR_ADD3            = 113; // a = VAL, b = VAL, c = VAL -> VAL (H_STR_ADD3)
	public static inline var GUARD_OBJ_SHAPES    = 114; // a = VAL, sids = sorted shapeIds -> PTR(Obj*) (deoptId)
	public static inline var GET_PROP_POLY       = 115; // a = obj(VAL), imm = icIdx, icProto, deoptId -> VAL (non-call!)
	public static inline var SELECT              = 116; // a = cond(BOOL), b = trueVal, c = falseVal -> rep (GPR: VAL/I32/PTR/BOOL)
	public static inline var FLOOR_F64           = 117; // a = F64 -> F64 (frintm / roundsd)
	public static inline var STR_FROM_CC         = 118; // a = I32, deoptId -> VAL (ASCII 0..127 fast path)
	public static inline var GUARD_FN_PROPS_SHAPE = 119; // a = fn(VAL), imm = propsShapeId, deoptId -> PTR(Obj*)
	public static inline var LOAD_FN_PROTO        = 120; // a = fn(VAL), deoptId -> VAL(ctorProto)
	public static inline var STR_ADD_INT          = 121; // a = str(VAL), b = int(I32), imm = 0(str+int)|1(int+str) -> VAL
	public static inline var STR_ADD_STR          = 122; // a = str(VAL), b = str(VAL) -> VAL (pure, preserves caller regs)
	public static inline var GUARD_STR            = 123; // a = VAL, deoptId (guard T_STR)
	public static inline var GUARD_PROTO_OBJ      = 124; // a = VAL, imm = expectedRootSid, deoptId (guard proto obj root shape)
	public static inline var GUARD_FN_PLAIN       = 125; // a = VAL, deoptId (guard T_FN, FN_PROPS==0, FN_PROTO==NULL)
	public static inline var GUARD_ARR_PLAIN      = 126; // a = VAL, deoptId (guard T_ARR, ARR_FLAGS==0)
	public static inline var LOAD_ARR_INT_HOLEY_I32 = 127; // LOAD_ARR_INT_HOLEY fused with the convert after it -> I32; imm 0 = as UNBOX_I32, 1 = as TO_I32_TRUNC (deoptId: the load's)
	// Cells (a captured local lives in a vreg as a TAG_CELL value; these ops only ever see a proven cell)
	public static inline var NEW_CELL_H           = 128; // a = init(VAL) -> VAL(cell) (inline bump, cold H_NEW_CELL)
	public static inline var LOAD_CELL            = 129; // a = cell(VAL) -> VAL
	public static inline var STORE_CELL           = 130; // a = cell(VAL), b = VAL (write barrier)
	// deoptId: deopt if something this code depends on (SsaFunc.depsCell: a global it folded, a stable shape, a
	// field's type, the prototypes) changed since it was compiled
	public static inline var GUARD_DEPS           = 132;
	// a = VAL, imm = slot, imm2 = 0 (load) or 1 + the field type stores need (1: generic, 2: int32), imm64 = PropIC address
	// -> PTR(Obj*) (deoptId): the object has the IC's key as an own data property at that slot, whatever its shape.
	// For sites that see shape after shape with the key at one slot (constructors recreated per call give every call
	// new shapes): compares the shape id with the IC's way 0, and on a miss asks hGuardSlot to check the new shape
	// and make it way 0. See SsaBuilder.slotStableWay.
	public static inline var GUARD_SLOT           = 133;
	public static inline var CLOSURE_H            = 131; // imm = child protoId, args = cells(VAL) of its local captures in closureVars order -> VAL(fn)
	// ELEM_HOLEY_INT (or ELEM_INT|ELEM_HOLEY_INT) element access: Val.HOLE_I32 is a hole unless the array is ELEM_INT
	public static inline var LOAD_ARR_I32_HOLEY   = 134; // a = data*(PTR), b = idx(I32), c = arr*(PTR), deoptId -> I32 (deopt on a hole)
	public static inline var STORE_ARR_I32_HOLEY  = 135; // a = data*(PTR), b = idx(I32), c = I32, args = [arr*(PTR)], deoptId (deopt on storing HOLE_I32)
	public static inline var GUARD_NUM            = 136; // a = VAL, deoptId (guard I32 or F64)

	public static inline function isRematConst(op:Int):Bool {
		return op == CONST_I32 || op == CONST_F64 || op == CONST_VAL;
	}

	public static function isNonPtrVal(fn:SsaFunc, vid:Int):Bool {
		if (vid < 0) return false;
		var vi = fn.insts[vid];
		return vi.rep == SsaRep.I32 || vi.rep == SsaRep.F64 || vi.rep == SsaRep.BOOL
			|| vi.op == BOX_I32 || vi.op == BOX_F64 || vi.op == BOX_BOOL
			|| (vi.op == CONST_VAL && !Val.isPtr(vi.imm64));
	}

	// An I32 value that cannot be Val.HOLE_I32 (an ELEM_HOLEY_INT store of it needs no hole check).
	public static function neverHoleI32(fn:SsaFunc, vid:Int):Bool {
		var vi = fn.insts[vid];
		inline function nonNegConst(x:Int) return x >= 0 && fn.insts[x].op == CONST_I32 && fn.insts[x].imm >= 0;
		inline function nzConst(x:Int) return x >= 0 && fn.insts[x].op == CONST_I32 && (fn.insts[x].imm & 31) != 0;
		return switch vi.op {
			case CONST_I32: vi.imm != Val.HOLE_I32;
			case BAND_I32: nonNegConst(vi.a) || nonNegConst(vi.b);
			case SAR_I32 | USHR_I32: nzConst(vi.b);
			case MOD_I32_POS | MOD_U32 | LOAD_ARR_LEN: true;
			case _: false;
		}
	}

	public static function isCall(op:Int):Bool {
		return op == GET_PROP_IC || op == SET_PROP_IC || op == GET_ELEM_IC || op == SET_ELEM_IC
			|| op == GET_LEN_IC || op == CALL_IC || op == BIN_VAL_HELPER
			|| op == NEW_OBJ_H || op == NEW_ARR_H || op == CALL_NEW_IC || op == UNARY_VAL_HELPER
			|| op == LOOSE_EQ_H || op == REL_CMP_H || op == ARR_PUSH_FAST || op == ARR_POP_FAST || op == ALLOC_CTOR_OBJ
			|| op == RX_EXEC_FAST || op == STR_REPLACE_FAST
			|| op == POW_F64 || op == MOD_F64 || op == STR_ADD3
			|| op == NEW_CELL_H || op == CLOSURE_H;
	}

	// The root shape objects made with prototype `proto` get, if proto is a prototype object that has one, else
	// nil. Shapes are permanent and never change; which root shape a prototype holds can, so code that uses the
	// result as a constant compares it with the prototype's OBJ_OVERFLOW when it runs.
	@:hxmc.unsafe(gc)
	public static function ctorRootShape(proto:I64):Ptr {
		if (!Val.isObj(proto)) return Ptr.nil();
		var po = Val.asPtr(proto);
		if (!Heap.isProtoObj(po) || Mem.getI32(po, Val.OBJ_SHAPE_ID) != 0) return Ptr.nil();
		return Mem.getPtr(po, Val.OBJ_OVERFLOW);
	}

	// The prototype ALLOC_CTOR_OBJ `al`'s new.target is expected to have: its own if it is a constant, else the
	// one the call site saw (imm64, set when inlining). A hint: code that relies on it checks it.
	@:hxmc.unsafe(gc)
	public static function ctorProtoHint(fn:SsaFunc, al:SsaInst):I64 {
		var c = al.a >= 0 ? fn.insts[al.a] : null;
		if (c != null && c.op == CONST_VAL && Val.isFn(c.imm64)) return Mem.getI64(Val.asPtr(c.imm64), Val.FN_CTOR_PROTO);
		return al.imm64;
	}

	// The shape id of the root shape ALLOC_CTOR_OBJ `al` expects to give its object, else 0. With al.imm set to it,
	// the allocation deopts unless its object gets that root shape.
	@:hxmc.unsafe(gc)
	public static function ctorRootSid(fn:SsaFunc, al:SsaInst):Int {
		var rsh = ctorRootShape(ctorProtoHint(fn, al));
		return rsh.isNull() ? 0 : Mem.getI32(rsh, Val.SH_ID);
	}

	public static function isInlineNewArr(fn:SsaFunc, ins:SsaInst):Bool {
		var n = ins.args != null ? ins.args.length : 0;
		if (n == 0 || n <= Val.ARR_INLINE_VAL_CAP) return true;
		if (n > Val.ARR_INLINE_INT_CAP) return false;
		for (i in 0...n) {
			var ai = fn.insts[ins.args[i]];
			if (!(ai.rep == SsaRep.I32 || ai.op == SsaOp.BOX_I32 || (ai.op == SsaOp.CONST_VAL && Val.isInt(ai.imm64)))) return false;
		}
		return true;
	}

	// The snapshot an exception thrown by `ins` resumes at, in a try's handler: -1 when none (a pass may have
	// turned the call it was given to into code that does not throw).
	public static inline function excDeoptOf(ins:SsaInst):Int return ins.excDeopt >= 0 && isCall(ins.op) ? ins.excDeopt : -1;

	public static function clobbersCallerRegsInst(fn:SsaFunc, ins:SsaInst):Bool {
		var op = ins.op;
		if (!isCall(op)) return false;
		if (op == NEW_OBJ_H || op == ALLOC_CTOR_OBJ || op == ARR_PUSH_FAST || op == ARR_POP_FAST || op == STR_ADD3
			|| op == NEW_CELL_H || op == CLOSURE_H) return false;
		if (op == NEW_ARR_H && isInlineNewArr(fn, ins)) return false;
		return true;
	}

	public static function hasSideEffect(op:Int):Bool {
		return isCall(op) || op == STORE_SLOT || op == STORE_ARR_I32 || op == STORE_ARR_F64 || op == STORE_ARR_VAL || op == STORE_ARR_INT_HOLEY
			|| op == STORE_ARR_I32_HOLEY || op == LOAD_ARR_I32_HOLEY
			|| op == STORE_GLOB || op == STORE_UPVAL || op == STORE_CELL || op == GUARD_OBJ_SHAPE || op == GUARD_OBJ_SHAPES || op == GUARD_SLOT || op == GET_PROP_POLY || op == GUARD_ARR
			|| op == GUARD_EPOCH || op == GUARD_DEPS || op == GUARD_BOUNDS || op == GUARD_RANGE || op == GUARD_FN_PID || op == GUARD_CTOR_SHAPE
			|| op == GUARD_CTOR_PROTO || op == LOAD_ARR_HOLEY || op == LOAD_ARR_HOLEY_DBL || op == LOAD_ARR_INT_HOLEY || op == LOAD_ARR_INT_HOLEY_I32
			|| op == F64_TO_I32_TRUNC || op == F64_TO_I32_EXACT || op == LOAD_GLOB
			|| op == STR_CHARCODEAT || op == STR_CHARAT || op == STR_FROM_CC
			|| op == GUARD_FN_PROPS_SHAPE || op == LOAD_FN_PROTO
			|| op == GUARD_STR || op == GUARD_NUM || op == GUARD_PROTO_OBJ || op == GUARD_FN_PLAIN || op == GUARD_ARR_PLAIN;
	}

	public static function hasResult(op:Int):Bool {
		return op != NOP && op != GUARD_EPOCH && op != GUARD_DEPS && op != GUARD_BOUNDS && op != GUARD_RANGE && op != GUARD_FN_PID && op != GUARD_CTOR_SHAPE
			&& op != GUARD_CTOR_PROTO && op != GUARD_STR && op != GUARD_NUM && op != GUARD_PROTO_OBJ && op != GUARD_FN_PLAIN && op != GUARD_ARR_PLAIN
			&& op != STORE_SLOT && op != STORE_ARR_I32 && op != STORE_ARR_F64 && op != STORE_ARR_VAL && op != STORE_ARR_INT_HOLEY && op != STORE_ARR_I32_HOLEY
			&& op != STORE_GLOB && op != STORE_UPVAL && op != STORE_CELL && op != SET_PROP_IC && op != SET_ELEM_IC;
	}
}

class SsaTerm {
	public static inline var NONE          = 0;
	public static inline var JUMP          = 1; // t0 = target block
	public static inline var BRANCH_BOOL   = 2; // a = BOOL, t0 = trueBlk, t1 = falseBlk
	public static inline var BRANCH_I32    = 3; // cmp, a = I32, b = I32, t0 = trueBlk, t1 = falseBlk
	public static inline var BRANCH_F64    = 4; // cmp, a = F64, b = F64, t0 = trueBlk, t1 = falseBlk
	public static inline var BRANCH_VAL_EQ = 5; // cmp (EQ/NEQ), a = VAL, b = VAL, t0, t1, deoptId
	public static inline var RET           = 6; // a = VAL
	public static inline var DEOPT         = 7; // deoptId
	public static inline var BRANCH_FN_PID    = 8; // a = fnVal(VAL), cmp = expectedPid, t0 = match, t1 = mismatch
	public static inline var BRANCH_OBJ_SHAPE = 9; // a = objVal(VAL), cmp = expectedSid, t0 = match, t1 = mismatch
}

@:hxmc.unsafe(gc)
class SsaInst {
	public var id:Int;
	public var op:Int;
	public var rep:Int;
	public var blk:Int;
	public var a:Int = -1;
	public var b:Int = -1;
	public var c:Int = -1;
	public var imm:Int = 0;
	public var imm2:Int = 0;
	public var imm64:I64 = (0 : I64);
	public var deoptId:Int = -1;
	public var args:Array<Int> = null; // for PHI and CALL_IC
	public var sids:Array<Int> = null; // for GUARD_OBJ_SHAPES (sorted ascending shapeIds)
	public var callSaves:Array<Int> = null; // packed (slot<<8)|(isFpr?0x80:0)|reg for caller-saved vals live across outer calls
	public var dead:Bool = false;
	// Inlining metadata (Slice 3)
	public var callDstVreg:Int = -1;
	public var callPreDeopt:Int = -1;
	public var callPostDeopt:Int = -1;
	public var epochDeopt:Int = -1; // the state just after this instruction's bytecode op ran a helper that may run JS
	// A call (SsaOp.isCall) inside a try: the state its exception resumes at, in the handler (SsaDeopt.catchReg >= 0)
	public var excDeopt:Int = -1;
	public var icProto:Proto = null;
	public var inlineDepth:Int = 0;

	public function new(id:Int, op:Int, rep:Int, blk:Int) {
		this.id = id;
		this.op = op;
		this.rep = rep;
		this.blk = blk;
	}
}

@:hxmc.unsafe(gc)
class SsaVirtObj {
	public var matId:Int;
	public var deoptSlotIdx:Int;
	public var isCtor:Bool;
	public var ntValId:Int;
	public var shapePtr:I64;
	public var shapeId:Int;
	public var fieldVals:Array<Int>;

	public function new(matId:Int, deoptSlotIdx:Int, isCtor:Bool, ntValId:Int, shapePtr:I64, shapeId:Int, fieldVals:Array<Int>) {
		this.matId = matId;
		this.deoptSlotIdx = deoptSlotIdx;
		this.isCtor = isCtor;
		this.ntValId = ntValId;
		this.shapePtr = shapePtr;
		this.shapeId = shapeId;
		this.fieldVals = fieldVals;
	}
}

@:hxmc.unsafe(gc)
class SsaDeopt {
	public var id:Int;
	public var pc:Int;
	public var vregs:Array<Int>;
	public var vals:Array<Int>;
	public var used:Bool = false;
	// Not a use of its values (yet): an SsaInst.epochDeopt that SsaOpt.runGvn has not put on a guard. Passes that count
	// uses skip it; passes that rewrite values must still rewrite it.
	public var weak:Bool = false;
	// Inlined frame chaining (Slice 3)
	public var protoId:Int = -1;
	public var fnValId:Int = -1;
	public var parentDeoptId:Int = -1;
	public var retVreg:Int = -1;
	public var isCtor:Bool = false;
	public var ctorThisValId:Int = -1;
	// Scalar-replaced virtual objects to materialize lazily on deopt (Slice 4)
	public var virtObjs:Array<SsaVirtObj> = null;
	// >= 0: where an exception thrown inside a try resumes; pc is the handler's, which gets the exception in this register
	public var catchReg:Int = -1;

	public function new(id:Int, pc:Int, vregs:Array<Int>, vals:Array<Int>) {
		this.id = id;
		this.pc = pc;
		this.vregs = vregs;
		this.vals = vals;
	}
}

@:hxmc.unsafe(gc)
class SsaDeoptFrameDesc {
	public var protoId:Int;
	public var pc:Int;
	public var vregs:Array<Int>;
	public var retVreg:Int;
	public var isCtor:Bool;
	public var valsOff:Int;
	public var fnOff:Int;
	public var thisOff:Int;

	public function new(protoId:Int, pc:Int, vregs:Array<Int>, retVreg:Int, isCtor:Bool, valsOff:Int, fnOff:Int, thisOff:Int) {
		this.protoId = protoId;
		this.pc = pc;
		this.vregs = vregs;
		this.retVreg = retVreg;
		this.isCtor = isCtor;
		this.valsOff = valsOff;
		this.fnOff = fnOff;
		this.thisOff = thisOff;
	}
}

@:hxmc.unsafe(gc)
class SsaBlock {
	public var id:Int;
	public var startPc:Int;
	public var endPc:Int; // exclusive
	public var preds:Array<Int> = [];
	public var succs:Array<Int> = [];
	public var phis:Array<SsaInst> = [];
	public var insts:Array<SsaInst> = [];
	// Inside a try: an exception thrown here must go to its handler (SsaInst.excDeopt), not out of the function
	public var inTry:Bool = false;

	// Terminator
	public var term:Int = SsaTerm.NONE;
	public var termCmp:Int = 0;
	public var termA:Int = -1;
	public var termB:Int = -1;
	public var termT0:Int = -1;
	public var termT1:Int = -1;
	public var termDeopt:Int = -1;

	// CFG / RA metadata
	public var rpoIdx:Int = -1;
	public var isLoopHeader:Bool = false;
	public var entryDeoptId:Int = -1;
	public var startPos:Int = 0;
	public var endPos:Int = 0;

	public function new(id:Int, startPc:Int, endPc:Int) {
		this.id = id;
		this.startPc = startPc;
		this.endPc = endPc;
	}
}

@:hxmc.unsafe(gc)
class SsaFunc {
	public var p:Proto;
	public var blocks:Array<SsaBlock> = [];
	public var rpo:Array<Int> = []; // block ids in RPO order
	public var insts:Array<SsaInst> = [];
	public var deopts:Array<SsaDeopt> = [];

	// Register allocation outputs
	public var loc:Array<Int> = [];       // valId -> >=0 hwReg (GPR or FPR), <0 spillSlot = -(loc+1)
	public var spillCount:Int = 0;
	public var usedCalleeGprs:Array<Int> = [];
	public var usedCalleeFprs:Array<Int> = [];
	// >= 0: an on-stack-replacement body, entered only at the loop header at this pc with every
	// register live there read from the regs array (PARAM); -1: the function's own entry
	public var osrPc:Int = -1;
	// The code's invalidation word (Deps): what it assumed while compiled is recorded against it
	public var depsCell:Ptr = Ptr.nil();
	// No usable snapshot after a call that GUARD_DEPS placement relied on (SsaOpt): do not compile
	public var depsBail:Bool = false;

	public function new(p:Proto) {
		this.p = p;
	}

	public function addInst(blk:SsaBlock, op:Int, rep:Int):SsaInst {
		var ins = new SsaInst(insts.length, op, rep, blk.id);
		insts.push(ins);
		if (op == SsaOp.PHI) blk.phis.push(ins) else blk.insts.push(ins);
		return ins;
	}

	public function addDeopt(pc:Int, vregs:Array<Int>, vals:Array<Int>):Int {
		var id = deopts.length;
		deopts.push(new SsaDeopt(id, pc, vregs, vals));
		return id;
	}
}

@:hxmc.unsafe(gc)
class SsaBuilder {
	// Whether pc is in a loop (a back edge to a header at or before it) that holds the loop header
	// osrPc an OSR body enters at: code Tier 1 has most likely run, unlike code after those loops
	// The slot every way of PropIC `ic` has its key at, when its shapes keep changing but not that slot: a
	// GUARD_SLOT site. They do when they are a re-created constructor's objects' (Heap.recreatedShape): the
	// next one is new, with the same layout. Else -1. (Not merely megamorphic: those have several shapes at
	// once, which GUARD_SLOT's one remembered shape would keep missing; GET_PROP_IC has Rt's megamorphic cache.)
	// Stores: ways to an existing field (no transition), all with the type of way 0's field, generic or int32.
	static function slotStableWay(ic:Ptr, cnt:Int, store:Bool):Int {
		if (cnt < 1 || cnt > Val.PIC_MAX_WAYS) return -1;
		var n = cnt;
		var slot = Mem.getI32(ic, Val.PIC_WAYS + 4);
		if (slot < 0) return -1;
		var ft0 = Val.Heap.FT_GENERIC;
		for (k in 0...n) {
			var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
			var wsid = Mem.getI32(ic, off);
			if (store) wsid &= ~Val.Heap.FT_WAY_BIT;
			if (wsid <= 0 || Mem.getI32(ic, off + 4) != slot) return -1;
			if (store) {
				if (!Mem.getPtr(ic, off + 8).isNull()) return -1;
				var ft = Val.Heap.slotTypeOf(Val.Heap.shapeById(wsid), slot);
				if (k == 0) ft0 = ft;
				if (ft != ft0 || (ft != Val.Heap.FT_GENERIC && ft != Val.Heap.FT_INT)) return -1;
			}
			if (!Val.Heap.recreatedShape(wsid)) return -1;
		}
		return slot;
	}

	// Whether every way of get PropIC `ic` is a value found on the prototype of a re-created
	// constructor's objects (Heap.recreatedShape): the next class's is another value.
	static function recreatedProtoHits(ic:Ptr, cnt:Int):Bool {
		if (cnt < 1 || cnt > Val.PIC_MAX_WAYS) return false;
		for (k in 0...cnt) {
			var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
			var wsid = Mem.getI32(ic, off);
			if (wsid <= 0 || Mem.getI32(ic, off + 4) != -1 || !Val.Heap.recreatedShape(wsid)) return false;
		}
		return true;
	}

	static function inOsrLoop(p:Proto, osrPc:Int, pc:Int):Bool {
		var n = p.insLen;
		var lo = pc < osrPc ? pc : osrPc, hi = pc > osrPc ? pc : osrPc;
		for (j in hi...n) {
			var w0 = Mem.getI32(p.ins, j * 8);
			if (IrOp.isJumpOp(w0 & 0xFF) && Mem.getI32(p.ins, j * 8 + 4) <= lo) return true;
		}
		return false;
	}

	// The method call of the GET_PROP at pc (receiver reg rb) with nargs arguments, if Tier 1 could run
	// it fused and its call IC is empty (Tier 1 fills it when its fused call took the slow path)
	static function fusedCallCicEmpty(p:Proto, pc:Int, rb:Int, nargs:Int):Bool {
		var n = p.insLen;
		var end = pc + 8 < n ? pc + 8 : n;
		for (j in (pc + 1)...end) {
			var w0 = Mem.getI32(p.ins, j * 8);
			var op = w0 & 0xFF;
			if (op == IrOp.CALL_METHOD) {
				if (((w0 >>> 20) & 0xFFF) != rb) return false;
				var c = Mem.getI32(p.ins, j * 8 + 4);
				return (c & 0xFF) == nargs && Mem.getI32(p.callIcs, (c >>> 8) * Val.CIC_SIZE + Val.CIC_PID) == -1;
			}
			if (IrOp.isJumpOp(op) || op == IrOp.CALL || op == IrOp.CALL_NEW || op == IrOp.RET || op == IrOp.THROW) return false;
		}
		return false;
	}

	// Array.prototype.push / pop if it is still the builtin, else null
	static function arrProtoBuiltin(name:Ptr):I64 {
		var v = Rt.objGetOwn(Val.asPtr(Rt.arrProto), name);
		if (!Val.isFn(v)) return Val.NULL();
		var want = name == Rt.sPush ? Rt.B_ARR_PUSH : Rt.B_ARR_POP;
		return Mem.getI32(Val.asPtr(v), Val.FN_PROTO_ID) == -(want + 1) ? v : Val.NULL();
	}

	public static var enabled:Bool = true;
	public static var forceAll:Bool = false;
	public static var trace:Bool = false;
	public static var traceDeopt:Bool = false;
	public static var printCode:Bool = false;
	public static var codeFilter:String = null;
	public static var dumpSsa:Bool = false;
	public static var ssaFilter:String = null;
	public static var jitMap:Bool = false;
	static var skipLogged:Map<Int, Bool> = new Map();
	static var jitMapPath:String = null;

	public static function matchFilter(p:Proto, flt:String):Bool {
		if (flt == null || flt.length == 0) return true;
		var tag = p.name + "#" + p.id;
		return tag.indexOf(flt) >= 0;
	}

	static function hexI64(v:I64):String {
		var h = "0123456789abcdef";
		var s = new StringBuf();
		var started = false;
		var i = 60;
		while (i >= 0) {
			var nib = ((v >>> i).toInt()) & 0xF;
			if (nib != 0 || started || i == 0) {
				started = true;
				s.addChar(h.charCodeAt(nib));
			}
			i -= 4;
		}
		return s.toString();
	}

	public static function recordJitMap(p:Proto, tier:String, ptr:Ptr, len:Int) {
		if (!jitMap || ptr.isNull() || len <= 0) return;
		if (jitMapPath == null) {
			var pid = Std.int(haxe.Timer.stamp() * 1000) & 0xFFFF;
			jitMapPath = "/tmp/perf-jit3-" + pid + ".map";
			Sys.stderr().writeString('[jit-map] writing ${jitMapPath}\n');
		}
		var line = hexI64(ptr.toI64()) + " " + StringTools.hex(len).toLowerCase() + " js:" + p.name + "#" + p.id + "[" + tier + "]\n";
		var f = sys.io.File.append(jitMapPath, false);
		f.writeString(line);
		f.close();
	}

	public static function dumpOptCode(p:Proto, tier:String, arch:String, ptr:Ptr, bytes:haxe.io.Bytes, len:Int, spills:Int, fastOff:Int, blkOffs:Array<Int>) {
		if (!printCode || !matchFilter(p, codeFilter)) return;
		Sys.stderr().writeString('[opt-code] proto#${p.id} ${p.name} tier=${tier} arch=${arch} addr=0x${hexI64(ptr.toI64())} bytes=${len} spills=${spills} fastOff=${fastOff}\n');
		if (blkOffs != null) {
			var sb = new StringBuf();
			sb.add("[opt-blocks]");
			for (i in 0...blkOffs.length) if (blkOffs[i] >= 0) sb.add(' B${i}:0x${StringTools.hex(blkOffs[i]).toLowerCase()}');
			sb.add("\n");
			Sys.stderr().writeString(sb.toString());
		}
		var h = "0123456789abcdef";
		var hb = new StringBuf();
		hb.add("[opt-hex] ");
		for (i in 0...len) {
			var b = bytes.get(i);
			hb.addChar(h.charCodeAt((b >>> 4) & 0xF));
			hb.addChar(h.charCodeAt(b & 0xF));
		}
		hb.add("\n");
		Sys.stderr().writeString(hb.toString());
	}

	static function fmtLoc(fn:SsaFunc, id:Int):String {
		if (id < 0 || id >= fn.loc.length) return "?";
		var l = fn.loc[id];
		var isFp = fn.insts[id].rep == SsaRep.F64;
		return l >= 0 ? ((isFp ? "f" : "r") + l) : ("s" + (-(l + 1)));
	}

	public static function dumpFuncSsa(fn:SsaFunc) {
		if (!dumpSsa || !matchFilter(fn.p, ssaFilter)) return;
		var reps = ["VAL", "I32", "F64", "BOOL", "PTR"];
		var out = new StringBuf();
		out.add('[ssa-dump] proto#${fn.p.id} ${fn.p.name} spills=${fn.spillCount} blocks=${fn.rpo.length} insts=${fn.insts.length}\n');
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			out.add('  B${b.id}${b.isLoopHeader ? " [LOOP]" : ""} preds=[${b.preds.join(",")}] succs=[${b.succs.join(",")}]:\n');
			for (phi in b.phis) {
				if (phi.dead) continue;
				var argsS = phi.args != null ? [for (x in phi.args) "v" + x].join(",") : "";
				out.add('    v${phi.id}[${reps[phi.rep]}@${fmtLoc(fn, phi.id)}] = PHI(${argsS})\n');
			}
			for (ins in b.insts) {
				if (ins.dead || ins.op == SsaOp.NOP) continue;
				var argsS = ins.args != null ? ' args=[${[for (x in ins.args) "v" + x].join(",")}]' : "";
				var dS = ins.deoptId >= 0 ? ' deopt=${ins.deoptId}' : "";
				out.add('    v${ins.id}[${reps[ins.rep]}@${fmtLoc(fn, ins.id)}] = op${ins.op}(a=v${ins.a}, b=v${ins.b}, c=v${ins.c}, imm=${ins.imm}, imm2=${ins.imm2}${argsS}${dS})\n');
			}
			out.add('    TERM op=${b.term} cmp=${b.termCmp} a=v${b.termA} b=v${b.termB} t0=B${b.termT0} t1=B${b.termT1}\n');
		}
		Sys.stderr().writeString(out.toString());
	}

	static function logSkip(p:Proto, reason:String):Bool {
		if (traceDeopt && p != null && !skipLogged.exists(p.id)) {
			skipLogged.set(p.id, true);
			Sys.stderr().writeString('[skip-t2] ${p.name}#${p.id} reason=${reason}\n');
		}
		return false;
	}

	public static function canCompile(p:Proto):Bool {
		if (!enabled || p == null || p.isScript) return false;
		if (p.hasCatch && (p.virtualArgs || catchStacks(p) == null)) return logSkip(p, "hasCatch");
		if (p.switches.length > 0) return logSkip(p, "switches");
		if (p.needsNewTarget || p.isDerivedCtor || p.hasCheckCtor || p.isClassCtor) return logSkip(p, "classOrNewTarget");
		if (p.deoptCount >= 10) return logSkip(p, "deoptBanned(" + p.deoptCount + ")");
		if (p.insLen < 4 || p.insLen > 2400 || p.numRegs > 128) return logSkip(p, "size(ins=" + p.insLen + ",regs=" + p.numRegs + ")");
		if (!checkSupportedOps(p, true)) return logSkip(p, "unsupportedOp(" + lastUnsupportedOp + ")");
		return true;
	}

	public static function canCompileForInline(p:Proto):Bool {
		if (!enabled || p == null || p.isScript || p.hasCatch || p.switches.length > 0) return false;
		// a generator or async function returns its iterator or promise, which its body does not
		// make (the functions Tier 1 does not compile either)
		if (p.funcKind != 0 || p.hasPriv) return false;
		if (p.virtualArgs || p.needsNewTarget || p.isDerivedCtor || p.hasCheckCtor || p.isClassCtor) return false;
		if (p.insLen < 1 || p.insLen > 120 || p.numRegs > 96) return false;
		return checkSupportedOps(p, false);
	}

	static var lastUnsupportedOp:Int = -1;

	// cells: also the cell and closure ops (a function compiled on its own; not yet an inlined callee)
	static function checkSupportedOps(p:Proto, cells:Bool):Bool {
		// Check every opcode is supported by Tier-2 SSA builder
		var ins = p.ins;
		for (pc in 0...p.insLen) {
			var op = Mem.getI32(ins, pc * 8) & 0xFF;
			switch op {
				case IrOp.NOP | IrOp.MOV | IrOp.LOAD_K | IrOp.LOAD_INT | IrOp.LOAD_SPEC | IrOp.LOAD_THIS
					| IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.POW
					| IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.DIV_I32
					| IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K
					| IrOp.INC | IrOp.DEC | IrOp.POST_INC | IrOp.POST_DEC
					| IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR | IrOp.SHR | IrOp.BNOT
					| IrOp.NEG | IrOp.POS | IrOp.TO_NUM | IrOp.TO_STR | IrOp.TO_OBJ | IrOp.LNOT | IrOp.TYPEOF
					| IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE | IrOp.EQ | IrOp.NEQ | IrOp.SEQ | IrOp.SNEQ
					| IrOp.IN_OP | IrOp.INSTANCEOF | IrOp.REGEXP
					| IrOp.IS_NULLISH | IrOp.IS_UNDEF | IrOp.IS_NULL
					| IrOp.JMP | IrOp.JMP_T | IrOp.JMP_F | IrOp.LOOP
					| IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
					| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
					| IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
					| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP
					| IrOp.NEW_OBJ | IrOp.NEW_ARR | IrOp.GET_PROP | IrOp.SET_PROP | IrOp.DEF_PROP
					| IrOp.GET_LEN | IrOp.GET_ELEM | IrOp.SET_ELEM
					| IrOp.GET_GLOB | IrOp.SET_GLOB | IrOp.GET_UPVAL | IrOp.SET_UPVAL | IrOp.INC_UPVAL
					| IrOp.CALL | IrOp.CALL_METHOD | IrOp.CALL_NEW
					| IrOp.RET | IrOp.RET_UNDEF | IrOp.THROW:
				case IrOp.GET_ARGUMENTS:
					if (!p.virtualArgs) { lastUnsupportedOp = op; return false; }
				case IrOp.PUSH_CATCH | IrOp.POP_CATCH | IrOp.GOSUB | IrOp.FIN_RET:
					// (code compiled on its own; catchStacks has checked how they nest, and that finally
					// blocks are empty)
					if (!cells) { lastUnsupportedOp = op; return false; }
				case IrOp.NEW_CELL | IrOp.NEW_CELL_UNINIT | IrOp.CLOSE_LOC | IrOp.GET_CELL | IrOp.SET_CELL | IrOp.CLOSURE:
					if (!cells) { lastUnsupportedOp = op; return false; }
				case _:
					lastUnsupportedOp = op;
					return false;
			}
		}
		return true;
	}

	// Whether the sign of a zero in each register can still be observed from each pc on: zeroObs[pc][v].
	// A read observes it unless the op converts to int32 or compares (bitwise ops, comparisons, branches,
	// `!`, typeof); +, -, *, negation and moves pass it on to their result, which observes it if read so
	// later. Deopt snapshots use this: a register no later code can tell -0 in may hold +0 instead.
	// Null when it cannot tell (an `arguments` object may read any register).
	public static inline function regWords(p:Proto):Int return (p.numRegs + 31) >> 5;

	// Bit v of the w-word register set of `pc` in a per-pc bitset table (liveIn, zeroSignObs)
	public static inline function bitAt(bits:Array<Int>, w:Int, pc:Int, v:Int):Bool
		return ((bits[pc * w + (v >> 5)] >>> (v & 31)) & 1) != 0;

	// Per-pc register sets read (rm) and written (wm) by p's bytecode, w words per pc
	static function pcRegMasks(p:Proto, w:Int, rm:Array<Int>, wm:Array<Int>) {
		var n = p.insLen, nreg = p.numRegs, ins = p.ins;
		var rBuf:Array<Int> = [], wBuf:Array<Int> = [];
		for (pc in 0...n) {
			var w0 = Mem.getI32(ins, pc * 8);
			opRW(w0 & 0xFF, (w0 >>> 8) & 0xFFF, (w0 >>> 20) & 0xFFF, Mem.getI32(ins, pc * 8 + 4), p.thisReg, p.argCount, rBuf, wBuf);
			for (r in rBuf) if (r < nreg) rm[pc * w + (r >> 5)] |= 1 << (r & 31);
			for (x in wBuf) if (x < nreg) wm[pc * w + (x >> 5)] |= 1 << (x & 31);
		}
	}

	// The try handlers active at each pc: null where none, else [handlerPc, catchReg, ...] innermost last.
	// An exception thrown at a pc goes to the innermost handler, whose own pc has the handlers around it.
	// Null when the function has none, or when they do not nest the same way on every path (or use
	// `finally`, GOSUB/FIN_RET). Computed once per function.
	public static function catchStacks(p:Proto):Array<Array<Int>> {
		if (!p.hasCatch) return null;
		if (p.ssaCatchState != 0) return p.ssaCatchState > 0 ? p.ssaCatch : null;
		p.ssaCatchState = -1;
		var n = p.insLen, ins = p.ins;
		var st:Array<Array<Int>> = [for (_ in 0...(n + 1)) null];
		var seen = SsaArr.bools(n + 1);
		var empty:Array<Int> = [];
		var work:Array<Int> = [0];
		seen[0] = true;
		st[0] = empty;
		function flow(to:Int, s:Array<Int>):Bool {
			if (to < 0 || to > n) return false;
			if (!seen[to]) {
				seen[to] = true;
				st[to] = s;
				work.push(to);
				return true;
			}
			var o = st[to];
			if (o.length != s.length) return false;
			for (k in 0...s.length) if (o[k] != s[k]) return false;
			return true;
		}
		while (work.length > 0) {
			var pc = work.pop();
			if (pc == n) continue;
			var s = st[pc];
			var op = Mem.getI32(ins, pc * 8) & 0xFF;
			var ra = (Mem.getI32(ins, pc * 8) >>> 8) & 0xFFF;
			var c = Mem.getI32(ins, pc * 8 + 4);
			var ok = true;
			if (op == IrOp.PUSH_CATCH) {
				var t = s.copy();
				t.push(c);
				t.push(ra);
				ok = flow(pc + 1, t) && flow(c, s);
			} else if (op == IrOp.POP_CATCH) {
				if (s.length == 0) return null;
				ok = flow(pc + 1, s.slice(0, s.length - 2));
			} else if (op == IrOp.GOSUB) {
				// (every try has a finally block, empty when the source has none: a GOSUB to a FIN_RET
				// does nothing more than go on, which the SSA builder does)
				if (!emptyFinally(p, pc)) return null;
				ok = flow(pc + 1, s);
			} else if (op == IrOp.FIN_RET) {
				return null; // (reached only by a GOSUB to a finally block that is not empty)
			} else if (op == IrOp.RET || op == IrOp.RET_UNDEF || op == IrOp.THROW) {
			} else if (op == IrOp.JMP) {
				ok = flow(c, s);
			} else if (IrOp.isJumpOp(op)) {
				ok = flow(pc + 1, s) && flow(c, s);
			} else {
				ok = flow(pc + 1, s);
			}
			if (!ok) return null;
		}
		var res:Array<Array<Int>> = [for (pc in 0...(n + 1)) (st[pc] != null && st[pc].length > 0) ? st[pc] : null];
		p.ssaCatch = res;
		p.ssaCatchState = 1;
		return res;
	}

	// The calls made in block b from instruction opFirst on (one bytecode op's, inside a try) get a snapshot
	// of the state before that op at its handler h, which gets the exception in register r
	static function excFlush(fn:SsaFunc, b:SsaBlock, opFirst:Int, h:Int, r:Int, vr:Array<Int>, vl:Array<Int>) {
		var did = -1;
		for (k in opFirst...fn.insts.length) {
			var ki = fn.insts[k];
			if (ki.blk == b.id && SsaOp.isCall(ki.op)) {
				if (did < 0) {
					did = fn.addDeopt(h, vr, vl);
					fn.deopts[did].catchReg = r;
				}
				ki.excDeopt = did;
			}
		}
	}

	// Whether the GOSUB at pc goes to a FIN_RET that returns to it at once (a finally block with no code)
	public static function emptyFinally(p:Proto, pc:Int):Bool {
		var w0 = Mem.getI32(p.ins, pc * 8);
		var t = Mem.getI32(p.ins, pc * 8 + 4);
		while (t >= 0 && t < p.insLen && (Mem.getI32(p.ins, t * 8) & 0xFF) == IrOp.NOP) t++;
		if (t < 0 || t >= p.insLen) return false;
		var w1 = Mem.getI32(p.ins, t * 8);
		return (w1 & 0xFF) == IrOp.FIN_RET && ((w1 >>> 8) & 0xFFF) == ((w0 >>> 8) & 0xFFF);
	}

	// Adds to pc's set what the innermost handler around it (cs) has, but its catch register: the edge an
	// exception thrown at pc takes. Whether that changed pc's set.
	static function excEdge(bits:Array<Int>, w:Int, pc:Int, cs:Array<Int>):Bool {
		var h = cs[cs.length - 2], cr = cs[cs.length - 1];
		var changed = false;
		for (k in 0...w) {
			var o = bits[h * w + k];
			if (cr >> 5 == k) o &= ~(1 << (cr & 31));
			var i = pc * w + k;
			var nv = bits[i] | o;
			if (nv != bits[i]) { bits[i] = nv; changed = true; }
		}
		return changed;
	}

	// Registers live on entry to each pc (and pc == insLen): a bitset of regWords(p) words per pc.
	// The bytecode does not change once made, so this is computed once per function.
	public static function liveIn(p:Proto):Array<Int> {
		if (p.ssaLiveIn != null) return p.ssaLiveIn;
		var n = p.insLen, ins = p.ins, w = regWords(p);
		var live = SsaArr.ints(((n + 1) * w), 0);
		var rm = SsaArr.ints((n * w), 0);
		var wm = SsaArr.ints((n * w), 0);
		pcRegMasks(p, w, rm, wm);
		var cst = catchStacks(p);
		var changed = true, iter = 0;
		while (changed && iter < 40) {
			changed = false;
			iter++;
			var pc = n - 1;
			while (pc >= 0) {
				var op = Mem.getI32(ins, pc * 8) & 0xFF;
				var c = Mem.getI32(ins, pc * 8 + 4);
				var succ1 = -1, succ2 = -1;
				if (op == IrOp.RET || op == IrOp.RET_UNDEF) {
				} else if (op == IrOp.JMP) succ1 = c
				else if (IrOp.isJumpOp(op)) { succ1 = pc + 1; succ2 = c; }
				else succ1 = pc + 1;
				if (succ1 > n) succ1 = -1;
				if (succ2 > n) succ2 = -1;
				for (k in 0...w) {
					var o = succ1 >= 0 ? live[succ1 * w + k] : 0;
					if (succ2 >= 0) o |= live[succ2 * w + k];
					var i = pc * w + k;
					var old = live[i];
					var nv = old | (o & ~wm[i]) | rm[i];
					if (nv != old) { live[i] = nv; changed = true; }
				}
				// an exception thrown here resumes at the innermost handler, which gets it in its register
				if (cst != null && cst[pc] != null && excEdge(live, w, pc, cst[pc])) changed = true;
				pc--;
			}
		}
		p.ssaLiveIn = live;
		return live;
	}

	// Whether the sign of a zero in each register can still be observed from each pc on: bitAt(zeroObs, w, pc, v).
	// A read observes it unless the op converts to int32 or compares (bitwise ops, comparisons, branches,
	// `!`, typeof); +, -, *, negation and moves pass it on to their result, which observes it if read so
	// later. Deopt snapshots use this: a register no later code can tell -0 in may hold +0 instead.
	// Null when it cannot tell (an `arguments` object may read any register). Computed once per function.
	public static function zeroSignObs(p:Proto):Array<Int> {
		if (p.ssaZeroObs != null) return p.ssaZeroObs.length == 0 ? null : p.ssaZeroObs;
		var n = p.insLen, nreg = p.numRegs, ins = p.ins, w = regWords(p);
		for (pc in 0...n) if (Mem.getI32(ins, pc * 8) & 0xFF == IrOp.GET_ARGUMENTS) {
			p.ssaZeroObs = [];
			return null;
		}
		var obs = SsaArr.ints(((n + 1) * w), 0);
		var rm = SsaArr.ints((n * w), 0);
		var wm = SsaArr.ints((n * w), 0);
		pcRegMasks(p, w, rm, wm);
		var cst = catchStacks(p);
		var changed = true, iter = 0;
		while (changed && iter < 40) {
			changed = false;
			iter++;
			var pc = n - 1;
			while (pc >= 0) {
				var w0 = Mem.getI32(ins, pc * 8);
				var op = w0 & 0xFF;
				var ra = (w0 >>> 8) & 0xFFF;
				var c = Mem.getI32(ins, pc * 8 + 4);
				var succ1 = -1, succ2 = -1;
				if (op == IrOp.RET || op == IrOp.RET_UNDEF || op == IrOp.THROW) {
				} else if (op == IrOp.JMP) succ1 = c
				else if (IrOp.isJumpOp(op)) { succ1 = pc + 1; succ2 = c; }
				else succ1 = pc + 1;
				if (succ1 < 0 || succ1 > n) succ1 = -1;
				if (succ2 < 0 || succ2 > n) succ2 = -1;
				var kind = switch op {
					case IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR | IrOp.SHR | IrOp.BNOT
						| IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE | IrOp.EQ | IrOp.NEQ | IrOp.SEQ | IrOp.SNEQ
						| IrOp.JMP_T | IrOp.JMP_F | IrOp.LNOT | IrOp.IS_NULLISH | IrOp.IS_UNDEF | IrOp.IS_NULL | IrOp.TYPEOF
						| IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
						| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
						| IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
						| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP: 0;
					case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K
						| IrOp.ADD_INT | IrOp.MOV | IrOp.POS | IrOp.TO_NUM | IrOp.NEG | IrOp.INC | IrOp.DEC: 1;
					case _: 2;
				};
				// a read observes the sign (kind 2), or passes it on to ra, which observes it after (kind 1)
				var readsObs = kind == 2;
				if (kind == 1 && ra < nreg)
					readsObs = (succ1 >= 0 && bitAt(obs, w, succ1, ra)) || (succ2 >= 0 && bitAt(obs, w, succ2, ra));
				for (k in 0...w) {
					var o = succ1 >= 0 ? obs[succ1 * w + k] : 0;
					if (succ2 >= 0) o |= obs[succ2 * w + k];
					var i = pc * w + k;
					var old = obs[i];
					var nv = old | (o & ~wm[i]) | (readsObs ? rm[i] : 0);
					if (nv != old) { obs[i] = nv; changed = true; }
				}
				if (cst != null && cst[pc] != null && excEdge(obs, w, pc, cst[pc])) changed = true;
				pc--;
			}
		}
		p.ssaZeroObs = obs;
		return obs;
	}

	// Collect read/written bytecode vregs for backward liveness
	static function opRW(op:Int, ra:Int, rb:Int, c:Int, thisReg:Int, argCount:Int, r:Array<Int>, w:Array<Int>) {
		r.resize(0); w.resize(0);
		switch op {
			case IrOp.NOP | IrOp.LOOP | IrOp.JMP | IrOp.RET_UNDEF | IrOp.INC_UPVAL:
			case IrOp.LOAD_K | IrOp.LOAD_INT | IrOp.LOAD_SPEC | IrOp.GET_GLOB | IrOp.GET_UPVAL | IrOp.NEW_OBJ | IrOp.GET_ARGUMENTS:
				w.push(ra);
			case IrOp.LOAD_THIS:
				r.push(thisReg); w.push(ra);
			case IrOp.MOV | IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K
				| IrOp.NEG | IrOp.POS | IrOp.TO_NUM | IrOp.TO_STR | IrOp.TO_OBJ | IrOp.BNOT | IrOp.LNOT | IrOp.TYPEOF
				| IrOp.IS_NULLISH | IrOp.IS_UNDEF | IrOp.IS_NULL
				| IrOp.GET_PROP | IrOp.GET_LEN:
				r.push(rb); w.push(ra);
			case IrOp.INC | IrOp.DEC:
				r.push(ra); w.push(ra);
			case IrOp.POST_INC | IrOp.POST_DEC:
				r.push(rb); w.push(rb); w.push(ra);
			case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.POW
				| IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.DIV_I32
				| IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR | IrOp.SHR
				| IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE | IrOp.EQ | IrOp.NEQ | IrOp.SEQ | IrOp.SNEQ
				| IrOp.IN_OP | IrOp.INSTANCEOF | IrOp.REGEXP:
				r.push(rb); r.push(c); w.push(ra);
			case IrOp.JMP_T | IrOp.JMP_F | IrOp.RET | IrOp.THROW | IrOp.SET_GLOB | IrOp.SET_UPVAL:
				r.push(ra);
			case IrOp.NEW_CELL | IrOp.CLOSE_LOC:
				r.push(ra); w.push(ra);
			case IrOp.NEW_CELL_UNINIT:
				w.push(ra);
			case IrOp.GET_CELL:
				r.push(rb); w.push(ra);
			case IrOp.SET_CELL:
				r.push(ra); r.push(rb);
			case IrOp.CLOSURE:
				// reads the cells of the locals the child captures
				var cp = Ir.protos[c];
				for (cv in cp.closureVars) if (cv.isLocal) r.push(cv.isArg ? cv.varIdx : argCount + cv.varIdx);
				w.push(ra);
			case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
				| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP:
				r.push(ra); r.push(rb);
			case IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
				| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP:
				r.push(ra);
			case IrOp.SET_PROP | IrOp.DEF_PROP:
				r.push(ra); r.push(rb);
			case IrOp.NEW_ARR:
				for (i in 0...c) r.push(rb + i);
				w.push(ra);
			case IrOp.GET_ELEM:
				r.push(rb); r.push(c & 0xFFF); w.push(ra);
			case IrOp.SET_ELEM:
				r.push(ra); r.push(rb); r.push(c & 0xFFF);
			case IrOp.CALL:
				var nargs = c & 0xFF;
				for (i in 0...(nargs + 1)) r.push(rb + i);
				w.push(ra);
			case IrOp.CALL_METHOD | IrOp.CALL_NEW:
				var nargs = c & 0xFF;
				for (i in 0...(nargs + 2)) r.push(rb + i);
				w.push(ra);
			case _:
		}
	}

	public static function build(p:Proto, osrPc:Int = -1):SsaFunc {
		var cell = Deps.begin();
		var fn = buildOpt(p, osrPc);
		Deps.end();
		if (fn == null || fn.depsBail) return null;
		fn.depsCell = cell;
		if (osrPc < 0) Deps.setCodeCell(p.id, cell);
		return fn;
	}

	static function buildOpt(p:Proto, osrPc:Int):SsaFunc {
		var fn = buildRaw(p, osrPc);
		if (fn == null) return null;
		// Slice 3: CFG-aware inlining -> Slice 4: Escape Analysis & SRA -> Slice 2: LICM/GVN/Guard/BCE -> Refine + DCE
		SsaInline.run(fn);
		resolveKnownUpvals(fn);
		refineTypes(fn);
		if (SsaSra.run(fn)) {
			refineTypes(fn);
			if (SsaSra.run(fn)) refineTypes(fn);
		}
		SsaOpt.run(fn);
		refineTypes(fn);
		unwrapDeoptBoxes(fn);
		dce(fn);
		return fn;
	}

	public static function buildRaw(p:Proto, osrPc:Int = -1):SsaFunc {
		Val.Heap.optimized = true;
		var n = p.insLen;
		if (osrPc >= n || (osrPc >= 0 && (p.virtualArgs || osrPc >= p.loopHeaders.length || !p.loopHeaders[osrPc]))) return null;
		var nreg = p.numRegs;
		var ins = p.ins;

		// 1. Identify basic block leaders
		var isLeader = SsaArr.bools((n + 1));
		isLeader[0] = true;
		isLeader[n] = true;
		for (pc in 0...n) {
			var op = Mem.getI32(ins, pc * 8) & 0xFF;
			if (IrOp.isJumpOp(op)) {
				var t = Mem.getI32(ins, pc * 8 + 4);
				if (t >= 0 && t <= n) isLeader[t] = true;
				if (pc + 1 <= n) isLeader[pc + 1] = true;
			} else if (op == IrOp.RET || op == IrOp.RET_UNDEF || op == IrOp.THROW
				|| op == IrOp.PUSH_CATCH || op == IrOp.POP_CATCH) {
				// (a block is all inside a try or all outside: SsaBlock.inTry)
				if (pc + 1 <= n) isLeader[pc + 1] = true;
			}
		}

		var fn = new SsaFunc(p);
		fn.osrPc = osrPc;
		var pcToBlk = SsaArr.ints((n + 1), -1);
		// A jump back to pc 0 (a body that starts with a loop) would make the entry block a loop
		// header: give the function an empty entry block that falls into it instead.
		var entryPad = false;
		for (pc in 0...n) {
			var op = Mem.getI32(ins, pc * 8) & 0xFF;
			if (IrOp.isJumpOp(op) && Mem.getI32(ins, pc * 8 + 4) == 0) entryPad = true;
		}
		// An OSR body starts with an empty block that falls into the loop header (the code before the
		// loop is unreachable from it and is pruned below).
		if (osrPc >= 0) entryPad = true;
		if (entryPad) fn.blocks.push(new SsaBlock(0, osrPc >= 0 ? osrPc : 0, osrPc >= 0 ? osrPc : 0));
		var curStart = 0;
		for (pc in 1...(n + 1)) {
			if (isLeader[pc]) {
				var bid = fn.blocks.length;
				fn.blocks.push(new SsaBlock(bid, curStart, pc));
				for (k in curStart...pc) pcToBlk[k] = bid;
				curStart = pc;
			}
		}
		// Synthetic exit block if any branch targets pc == n
		var exitBlkId = -1;
		for (pc in 0...n) {
			var op = Mem.getI32(ins, pc * 8) & 0xFF;
			if (IrOp.isJumpOp(op) && Mem.getI32(ins, pc * 8 + 4) == n) {
				if (exitBlkId < 0) {
					exitBlkId = fn.blocks.length;
					fn.blocks.push(new SsaBlock(exitBlkId, n, n));
					pcToBlk[n] = exitBlkId;
				}
			}
		}

		var cst = catchStacks(p);
		if (p.hasCatch && cst == null) return null;
		if (cst != null) for (b in fn.blocks) b.inTry = b.startPc < n && cst[b.startPc] != null;

		// 2. Wire CFG edges
		var nb = fn.blocks.length;
		if (entryPad) {
			var eb = osrPc >= 0 ? pcToBlk[osrPc] : 1;
			fn.blocks[0].succs.push(eb);
			fn.blocks[eb].preds.push(0);
		}
		for (b in fn.blocks) {
			if (b.startPc == b.endPc) continue;
			var lastPc = b.endPc - 1;
			var w0 = Mem.getI32(ins, lastPc * 8);
			var op = w0 & 0xFF;
			var c = Mem.getI32(ins, lastPc * 8 + 4);
			if (op == IrOp.RET || op == IrOp.RET_UNDEF) {
				// no succ
			} else if (op == IrOp.JMP) {
				var t = pcToBlk[c];
				if (t >= 0) { b.succs.push(t); fn.blocks[t].preds.push(b.id); }
			} else if (IrOp.isJumpOp(op)) {
				var t0 = pcToBlk[c];
				var t1 = b.endPc < n ? pcToBlk[b.endPc] : exitBlkId;
				if (t0 >= 0) { b.succs.push(t0); fn.blocks[t0].preds.push(b.id); }
				if (t1 >= 0 && t1 != t0) { b.succs.push(t1); fn.blocks[t1].preds.push(b.id); }
			} else {
				var t = b.endPc < n ? pcToBlk[b.endPc] : exitBlkId;
				if (t >= 0) { b.succs.push(t); fn.blocks[t].preds.push(b.id); }
			}
		}

		// 3. Compute RPO from block 0 & prune unreachable predecessors
		var visited = SsaArr.bools(nb);
		var postOrder:Array<Int> = [];
		function dfs(bid:Int) {
			visited[bid] = true;
			var succs = fn.blocks[bid].succs;
			var i = succs.length - 1;
			while (i >= 0) {
				var s = succs[i];
				if (!visited[s]) dfs(s);
				i--;
			}
			postOrder.push(bid);
		}
		dfs(0);
		var ri = postOrder.length - 1;
		while (ri >= 0) {
			var bid = postOrder[ri];
			fn.blocks[bid].rpoIdx = fn.rpo.length;
			fn.rpo.push(bid);
			ri--;
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var cleanPreds:Array<Int> = [];
			for (pr in b.preds) if (fn.blocks[pr].rpoIdx >= 0) cleanPreds.push(pr);
			b.preds = cleanPreds;
			for (s in b.succs) {
				if (fn.blocks[s].rpoIdx <= b.rpoIdx) fn.blocks[s].isLoopHeader = true;
			}
		}

		if (fn.blocks[0].preds.length > 0) return null; // avoid entry-pc loop header edge case

		// 4. Exact backward liveness per bytecode PC (for pruned Phis AND minimal deopt states!)
		var liveBits = liveIn(p);
		var lw = regWords(p);

		// 5. Pre-allocate pruned Phis for merge/loop-header blocks, and initial PARAMs in block 0
		// (a row of -1s shared by every block not given its own: read only)
		var noDefs = SsaArr.ints(nreg, -1);
		var entryDefs:Array<Array<Int>> = [for (_ in 0...nb) noDefs];
		var exitDefs:Array<Array<Int>> = [for (_ in 0...nb) noDefs];
		entryDefs[0] = noDefs.copy();
		for (bid in fn.rpo) if (bid != 0 && fn.blocks[bid].preds.length > 1) entryDefs[bid] = noDefs.copy();
		var anyEarlyDeopt = false;
		var phiVreg:Map<Int, Int> = new Map(); // phi inst.id -> bytecode vreg

		var b0 = fn.blocks[0];
		var initDef0 = SsaArr.ints(nreg, -1);
		var hasEntryBackEdge = b0.preds.length > 0;
		var entryPc = osrPc >= 0 ? osrPc : 0;
		for (v in 0...nreg) {
			if (!bitAt(liveBits, lw, entryPc, v)) continue;
			var initVal:SsaInst;
			if (osrPc >= 0 || v < p.argCount || v == p.thisReg) {
				initVal = fn.addInst(b0, SsaOp.PARAM, SsaRep.VAL);
				initVal.imm = v;
			} else {
				initVal = fn.addInst(b0, SsaOp.CONST_VAL, SsaRep.VAL);
				initVal.imm64 = Val.UNDEF();
			}
			initDef0[v] = initVal.id;
			if (hasEntryBackEdge) {
				var phi = fn.addInst(b0, SsaOp.PHI, SsaRep.VAL);
				phi.args = SsaArr.ints((b0.preds.length + 1), -1);
				phi.args[0] = initVal.id;
				phiVreg.set(phi.id, v);
				entryDefs[0][v] = phi.id;
			} else {
				entryDefs[0][v] = initVal.id;
			}
		}

		for (bid in fn.rpo) {
			if (bid == 0) continue;
			var b = fn.blocks[bid];
			if (b.preds.length > 1) {
				var lpc = b.startPc < n ? b.startPc : n;
				for (v in 0...nreg) {
					if (!bitAt(liveBits, lw, lpc, v)) continue;
					var phi = fn.addInst(b, SsaOp.PHI, SsaRep.VAL);
					phi.args = SsaArr.ints(b.preds.length, -1);
					phiVreg.set(phi.id, v);
					entryDefs[bid][v] = phi.id;
				}
			}
		}

		// 5b. Identify vregs seen with packed/holey array elem ICs (so GET_LEN specializes cleanly for BCE without deopting on strings!)
		var isArrVreg = SsaArr.bools(nreg);
		for (pc in 0...n) {
			var w0 = Mem.getI32(ins, pc * 8);
			var op = w0 & 0xFF;
			if (op == IrOp.GET_ELEM || op == IrOp.SET_ELEM) {
				var c = Mem.getI32(ins, pc * 8 + 4);
				var eicIdx = c >>> 12;
				var kinds = Mem.getI32(p.elemIcs, eicIdx * Val.EIC_SIZE + Val.EIC_KINDS);
				if ((kinds & ((1 << Val.ELEM_INT) | (1 << Val.ELEM_DBL) | (1 << Val.ELEM_VAL) | (1 << Val.ELEM_HOLEY) | (1 << Val.ELEM_HOLEY_DBL) | (1 << Val.ELEM_HOLEY_INT) | (1 << Val.ELEM_F64) | (1 << Val.ELEM_I32))) != 0) {
					var av = op == IrOp.GET_ELEM ? ((w0 >>> 20) & 0xFFF) : ((w0 >>> 8) & 0xFFF);
					if (av < nreg) isArrVreg[av] = true;
				}
			}
		}

		// 6. Emit typed SSA instructions per RPO block
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			// (a block's entryDefs row is not read again: it becomes its cur)
			var cur = (bid == 0 || b.preds.length > 1) ? entryDefs[bid]
				: (b.preds.length == 1 ? exitDefs[b.preds[0]].copy() : noDefs.copy());

			if (b.startPc == b.endPc && !(entryPad && bid == 0)) {
				var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
				u.imm64 = Val.UNDEF();
				b.term = SsaTerm.RET;
				b.termA = u.id;
				exitDefs[bid] = cur;
				continue;
			}

			// Helper: snapshot live bytecode state at `pc` BEFORE executing pc (for deopt!)
			var cachedDeoptPc = -1;
			var cachedDeoptId = -1;
			function deoptAt(pc:Int):Int {
				if (pc == cachedDeoptPc && cachedDeoptId >= 0) return cachedDeoptId;
				var vr:Array<Int> = [];
				var vl:Array<Int> = [];
				for (v in 0...nreg) {
					if (cur[v] >= 0 && bitAt(liveBits, lw, pc, v)) {
						vr.push(v);
						vl.push(cur[v]);
					}
				}
				cachedDeoptPc = pc;
				cachedDeoptId = fn.addDeopt(pc, vr, vl);
				return cachedDeoptId;
			}

			function deoptAfterCall(resumePc:Int, dstVreg:Int):Int {
				var lpc = resumePc <= n ? resumePc : n;
				var vr:Array<Int> = [];
				var vl:Array<Int> = [];
				for (v in 0...nreg) {
					if (v != dstVreg && cur[v] >= 0 && bitAt(liveBits, lw, lpc, v)) {
						vr.push(v);
						vl.push(cur[v]);
					}
				}
				return fn.addDeopt(resumePc, vr, vl);
			}

			// Record block-entry deopt snapshot on loop headers / merge blocks for sound LICM guard hoisting!
			if (b.isLoopHeader && b.startPc < n) {
				b.entryDeoptId = deoptAt(b.startPc);
			} else if (bid == 0 && b.startPc < n) {
				// (the function's entry state: where SsaOpt.runGvn puts the first epoch guard)
				b.entryDeoptId = deoptAt(b.startPc);
			}

			function readVal(v:Int):Int {
				var id = cur[v];
				if (id < 0) {
					var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
					u.imm64 = Val.UNDEF();
					cur[v] = u.id;
					return u.id;
				}
				return id;
			}
			function ensureI32(valId:Int, pc:Int):Int {
				var ins0 = fn.insts[valId];
				if (ins0.rep == SsaRep.I32) return valId;
				if (ins0.op == SsaOp.BOX_I32) return ins0.a;
				if (ins0.op == SsaOp.CONST_VAL && Val.isInt(ins0.imm64)) {
					var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
					ci.imm = Val.asInt(ins0.imm64);
					return ci.id;
				}
				if (ins0.rep == SsaRep.F64 || ins0.op == SsaOp.BOX_F64) {
					var u = fn.addInst(b, SsaOp.F64_TO_I32_EXACT, SsaRep.I32);
					u.a = ins0.rep == SsaRep.F64 ? valId : ins0.a;
					u.deoptId = deoptAt(pc);
					return u.id;
				}
				var u = fn.addInst(b, SsaOp.UNBOX_I32, SsaRep.I32);
				u.a = valId;
				u.deoptId = deoptAt(pc);
				return u.id;
			}
			function ensureF64(valId:Int, pc:Int):Int {
				var ins0 = fn.insts[valId];
				if (ins0.rep == SsaRep.F64) return valId;
				if (ins0.op == SsaOp.BOX_F64) return ins0.a;
				if (ins0.op == SsaOp.BOX_I32) {
					var cv = fn.addInst(b, SsaOp.I32_TO_F64, SsaRep.F64);
					cv.a = ins0.a;
					return cv.id;
				}
				if (ins0.rep == SsaRep.I32) {
					var cv = fn.addInst(b, SsaOp.I32_TO_F64, SsaRep.F64);
					cv.a = valId;
					return cv.id;
				}
				if (ins0.op == SsaOp.CONST_VAL && Val.isNum(ins0.imm64)) {
					var cf = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
					cf.imm64 = Val.isDbl(ins0.imm64) ? ins0.imm64 : Val.ofDbl((Val.asInt(ins0.imm64) : Float));
					return cf.id;
				}
				var u = fn.addInst(b, SsaOp.UNBOX_F64, SsaRep.F64);
				u.a = valId;
				u.deoptId = deoptAt(pc);
				return u.id;
			}
			function boxIfNeeded(id:Int):Int {
				var rep = fn.insts[id].rep;
				if (rep == SsaRep.VAL) return id;
				var bx = fn.addInst(b, rep == SsaRep.I32 ? SsaOp.BOX_I32 : (rep == SsaRep.F64 ? SsaOp.BOX_F64 : SsaOp.BOX_BOOL), SsaRep.VAL);
				bx.a = id;
				return bx.id;
			}
			function ensureI32Trunc(valId:Int, pc:Int):Int {
				var ins0 = fn.insts[valId];
				if (ins0.rep == SsaRep.I32) return valId;
				if (ins0.op == SsaOp.BOX_I32) return ins0.a;
				if (ins0.op == SsaOp.CONST_VAL && Val.isInt(ins0.imm64)) {
					var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
					ci.imm = Val.asInt(ins0.imm64);
					return ci.id;
				}
				if (ins0.op == SsaOp.CONST_F64 || (ins0.op == SsaOp.CONST_VAL && Val.isDbl(ins0.imm64))) {
					// ToInt32 of a constant double (as `x & 0xffffffff`): computed now
					var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
					ci.imm = Rt.toInt32(Val.ofDbl(Val.asDbl(ins0.imm64)));
					return ci.id;
				}
				if (ins0.rep == SsaRep.F64 || ins0.op == SsaOp.BOX_F64) {
					var u = fn.addInst(b, SsaOp.F64_TO_I32_TRUNC, SsaRep.I32);
					u.a = ins0.rep == SsaRep.F64 ? valId : ins0.a;
					u.deoptId = deoptAt(pc);
					return u.id;
				}
				var u = fn.addInst(b, SsaOp.TO_I32_TRUNC, SsaRep.I32);
				u.a = boxIfNeeded(valId);
				u.deoptId = deoptAt(pc);
				return u.id;
			}
			// A relational compare goes generic once its number paths deopted at pc: twice, or once
			// on operands that were not doubles (the interpreter marks doubles there as it resumes).
			function relGeneric(pc:Int):Bool {
				return p.hasDeoptedPc(pc) || (p.hasDeoptedPc1(pc) && !p.hasSawDbl(pc));
			}
			function isF64Hint(valId:Int):Bool {
				var ins0 = fn.insts[valId];
				return ins0.rep == SsaRep.F64 || ins0.op == SsaOp.BOX_F64 || (ins0.op == SsaOp.CONST_VAL && Val.isDbl(ins0.imm64));
			}

			var opFirstIns = fn.insts.length;
			// Inside a try: the state before the current op, at its handler (what an exception thrown by
			// one of the op's calls resumes at). Its calls get it as excDeopt once the op is done.
			var excVr:Array<Int> = null, excVl:Array<Int> = null, excH = -1, excR = -1;
			for (pc in b.startPc...b.endPc) {
				var w0 = Mem.getI32(ins, pc * 8);
				var c  = Mem.getI32(ins, pc * 8 + 4);
				var op = w0 & 0xFF;
				var ra = (w0 >>> 8) & 0xFFF;
				var rb = (w0 >>> 20) & 0xFFF;
				if (excVr != null) { excFlush(fn, b, opFirstIns, excH, excR, excVr, excVl); excVr = null; }
				cachedDeoptPc = -1;
				// The previous op ran a helper that may run JS (an IC miss, valueOf...): note the state after it
				// on its last instruction, for SsaOpt.runGvn's epoch guards (calls have callPostDeopt).
				if (fn.insts.length > opFirstIns) {
					var mayRunJs = false;
					for (k in opFirstIns...fn.insts.length) {
						var ki = fn.insts[k];
						if (SsaOp.isCall(ki.op) && ki.op != SsaOp.CALL_IC && ki.op != SsaOp.CALL_NEW_IC) { mayRunJs = true; break; }
					}
					var last = fn.insts[fn.insts.length - 1];
					if (mayRunJs && last.blk == b.id) {
						// a fresh snapshot (not deoptAt's cached one, which a guard of this op may use)
						var vr:Array<Int> = [], vl:Array<Int> = [];
						for (v in 0...nreg) if (cur[v] >= 0 && bitAt(liveBits, lw, pc, v)) { vr.push(v); vl.push(cur[v]); }
						last.epochDeopt = fn.addDeopt(pc, vr, vl);
						fn.deopts[last.epochDeopt].weak = true;
					}
				}
				opFirstIns = fn.insts.length;
				if (cst != null && cst[pc] != null) {
					var cs = cst[pc];
					excH = cs[cs.length - 2];
					excR = cs[cs.length - 1];
					excVr = [];
					excVl = [];
					for (v in 0...nreg) if (v != excR && cur[v] >= 0 && bitAt(liveBits, lw, excH, v)) { excVr.push(v); excVl.push(cur[v]); }
				}

				switch op {
					case IrOp.NOP | IrOp.LOOP:

					case IrOp.MOV:
						cur[ra] = readVal(rb);

					case IrOp.LOAD_INT:
						var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
						ci.imm = c;
						cur[ra] = boxIfNeeded(ci.id);

					case IrOp.LOAD_K:
						var kv = Mem.getI64(p.consts, c * 8);
						if (Val.isInt(kv)) {
							var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
							ci.imm = Val.asInt(kv);
							cur[ra] = boxIfNeeded(ci.id);
						} else if (Val.isDbl(kv)) {
							var cf = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
							cf.imm64 = kv;
							cur[ra] = boxIfNeeded(cf.id);
						} else {
							var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
							cv.imm64 = kv;
							cur[ra] = cv.id;
						}

					case IrOp.LOAD_SPEC:
						var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
						cv.imm64 = Val.TAG_SPEC() | (c : I64);
						cur[ra] = cv.id;

					case IrOp.LOAD_THIS:
						cur[ra] = readVal(p.thisReg);

					case IrOp.ADD | IrOp.SUB | IrOp.MUL:
						var va = readVal(rb), vb = readVal(c);
						inline function isKnownStr(vid:Int):Bool {
							var vi = fn.insts[vid];
							return (vi.op == SsaOp.CONST_VAL && Val.isStr(vi.imm64))
								|| vi.op == SsaOp.STR_ADD_INT || vi.op == SsaOp.STR_ADD3 || vi.op == SsaOp.STR_CHARAT || vi.op == SsaOp.STR_FROM_CC
								|| (vi.op == SsaOp.BIN_VAL_HELPER && vi.imm == JitA64.H_STR_ADD)
								|| (vi.op == SsaOp.UNARY_VAL_HELPER && vi.imm == JitA64.H_TO_STR);
						}
						function unwrapI32(vid:Int):Int {
							var vi = fn.insts[vid];
							if (vi.rep == SsaRep.I32) return vid;
							if (vi.op == SsaOp.BOX_I32) return vi.a;
							if (vi.op == SsaOp.CONST_VAL && Val.isInt(vi.imm64)) {
								var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
								ci.imm = Val.asInt(vi.imm64);
								return ci.id;
							}
							return -1;
						}
						var strA = op == IrOp.ADD && isKnownStr(va);
						var strB = op == IrOp.ADD && isKnownStr(vb);
						var siInt = strA ? unwrapI32(vb) : (strB ? unwrapI32(va) : -1);
						if ((strA || strB) && siInt >= 0) {
							var si = fn.addInst(b, SsaOp.STR_ADD_INT, SsaRep.VAL);
							si.a = strA ? va : vb;
							si.b = siInt;
							si.imm = strA ? 0 : 1;
							cur[ra] = si.id;
						} else if (strA || strB || p.hasDeoptedPc(pc)) {
							var bh = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							bh.a = boxIfNeeded(va); bh.b = boxIfNeeded(vb);
							bh.imm = (strA || strB) ? JitA64.H_STR_ADD : (op == IrOp.ADD ? JitA64.H_ADD : (op == IrOp.SUB ? JitA64.H_SUB : JitA64.H_MUL));
							cur[ra] = bh.id;
						} else {
							var useF64 = p.hasSawDbl(pc) || p.hasDeoptedPc1(pc) || isF64Hint(va) || isF64Hint(vb);
							if (useF64) {
								var fa = ensureF64(va, pc), fb = ensureF64(vb, pc);
								var r = fn.addInst(b, op == IrOp.ADD ? SsaOp.ADD_F64 : (op == IrOp.SUB ? SsaOp.SUB_F64 : SsaOp.MUL_F64), SsaRep.F64);
								r.a = fa; r.b = fb;
								cur[ra] = boxIfNeeded(r.id);
							} else {
								var ia = ensureI32(va, pc), ib = ensureI32(vb, pc);
								var r = fn.addInst(b, op == IrOp.ADD ? SsaOp.ADD_I32_OVF : (op == IrOp.SUB ? SsaOp.SUB_I32_OVF : SsaOp.MUL_I32_OVF), SsaRep.I32);
								r.a = ia; r.b = ib; r.deoptId = deoptAt(pc);
								cur[ra] = boxIfNeeded(r.id);
							}
						}

					case IrOp.DIV:
						if (p.hasDeoptedPc1(pc)) {
							var bh = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							bh.a = boxIfNeeded(readVal(rb)); bh.b = boxIfNeeded(readVal(c));
							bh.imm = JitA64.H_DIV;
							cur[ra] = bh.id;
						} else {
							var fa = ensureF64(readVal(rb), pc), fb = ensureF64(readVal(c), pc);
							var r = fn.addInst(b, SsaOp.DIV_F64, SsaRep.F64);
							r.a = fa; r.b = fb;
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.MOD:
						var va = readVal(rb), vb = readVal(c);
						if (p.hasDeoptedPc(pc)) {
							var bh = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							bh.a = boxIfNeeded(va); bh.b = boxIfNeeded(vb);
							bh.imm = JitA64.H_MOD;
							cur[ra] = bh.id;
						} else if (!p.hasDeoptedPc1(pc) && fn.insts[va].op == SsaOp.USHR_VAL && !isF64Hint(vb)) {
							// (x >>> k) % n: a uint32 dividend (a double from 2^31 on, so the interpreter saw doubles here)
							// over an int32 divisor. The remainder is exact in integers: 0 <= r < |n| <= 2^31, so an
							// int32, and +0 for a zero remainder (the dividend is not negative). n == 0 (NaN) deopts.
							var us = fn.insts[va];
							var ib = ensureI32(vb, pc);
							var u = fn.addInst(b, SsaOp.USHR_I32, SsaRep.I32);
							u.a = us.a; u.b = us.b;
							var r = fn.addInst(b, SsaOp.MOD_U32, SsaRep.I32);
							r.a = u.id; r.b = ib; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						} else if (p.hasSawDbl(pc) || p.hasDeoptedPc1(pc) || isF64Hint(va) || isF64Hint(vb)) {
							var fa = ensureF64(va, pc), fb = ensureF64(vb, pc);
							var r = fn.addInst(b, SsaOp.MOD_F64, SsaRep.F64);
							r.a = fa; r.b = fb;
							cur[ra] = boxIfNeeded(r.id);
						} else {
							var ia = ensureI32(va, pc), ib = ensureI32(vb, pc);
							var r = fn.addInst(b, SsaOp.MOD_I32_POS, SsaRep.I32);
							r.a = ia; r.b = ib; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.ADD_I32 | IrOp.SUB_I32:
						if (p.hasDeoptedPc1(pc)) {
							// (an operand was not an int32 here: add the numbers as doubles, then ToInt32)
							var fa = ensureF64(readVal(rb), pc), fb = ensureF64(readVal(c), pc);
							var sum = fn.addInst(b, op == IrOp.ADD_I32 ? SsaOp.ADD_F64 : SsaOp.SUB_F64, SsaRep.F64);
							sum.a = fa; sum.b = fb;
							var tr = fn.addInst(b, SsaOp.F64_TO_I32_TRUNC, SsaRep.I32);
							tr.a = sum.id; tr.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(tr.id);
						} else {
							var ia = ensureI32(readVal(rb), pc), ib = ensureI32(readVal(c), pc);
							var r = fn.addInst(b, op == IrOp.ADD_I32 ? SsaOp.ADD_I32 : SsaOp.SUB_I32, SsaRep.I32);
							r.a = ia; r.b = ib;
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.DIV_I32:
						var va = readVal(rb), vb = readVal(c);
						if (p.hasDeoptedPc(pc)) {
							var bh = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							bh.a = boxIfNeeded(va); bh.b = boxIfNeeded(vb);
							bh.imm = JitA64.H_DIV;
							// (H_TO_INT32 returns a raw int: the boxed one here)
							var tr = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							tr.a = bh.id; tr.imm = JitA64.H_TO_INT32_VAL;
							cur[ra] = tr.id;
						} else if (p.hasDeoptedPc1(pc) || p.hasSawDbl(pc) || isF64Hint(va) || isF64Hint(vb)) {
							var fa = ensureF64(va, pc), fb = ensureF64(vb, pc);
							var dv = fn.addInst(b, SsaOp.DIV_F64, SsaRep.F64);
							dv.a = fa; dv.b = fb;
							var tr = fn.addInst(b, SsaOp.F64_TO_I32_TRUNC, SsaRep.I32);
							tr.a = dv.id; tr.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(tr.id);
						} else {
							var ia = ensureI32(va, pc), ib = ensureI32(vb, pc);
							var r = fn.addInst(b, SsaOp.DIV_I32, SsaRep.I32);
							r.a = ia; r.b = ib; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.ADD_INT:
						var va = readVal(rb);
						if (p.hasDeoptedPc(pc)) {
							var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
							cv.imm64 = Val.ofInt(c);
							var h = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(va); h.b = cv.id;
							h.imm = JitA64.H_ADD;
							cur[ra] = h.id;
						} else if (isF64Hint(va) || p.hasSawDbl(pc) || p.hasDeoptedPc1(pc)) {
							var fa = ensureF64(va, pc);
							var cf = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
							cf.imm64 = Val.ofDbl((c : Float));
							var r = fn.addInst(b, SsaOp.ADD_F64, SsaRep.F64);
							r.a = fa; r.b = cf.id;
							cur[ra] = boxIfNeeded(r.id);
						} else {
							var ia = ensureI32(va, pc);
							var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
							ci.imm = c;
							var r = fn.addInst(b, SsaOp.ADD_I32_OVF, SsaRep.I32);
							r.a = ia; r.b = ci.id; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
						var kv = Mem.getI64(p.consts, c * 8);
						var va = readVal(rb);
						if (Val.isNum(kv) && !p.hasDeoptedPc(pc)) {
							var useF64 = Val.isDbl(kv) || p.hasSawDbl(pc) || p.hasDeoptedPc1(pc) || isF64Hint(va);
							if (useF64) {
								var fa = ensureF64(va, pc);
								var cf = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
								cf.imm64 = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
								var r = fn.addInst(b, op == IrOp.ADD_K ? SsaOp.ADD_F64 : (op == IrOp.SUB_K ? SsaOp.SUB_F64 : SsaOp.MUL_F64), SsaRep.F64);
								r.a = fa; r.b = cf.id;
								cur[ra] = boxIfNeeded(r.id);
							} else {
								var ia = ensureI32(va, pc);
								var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
								ci.imm = Val.asInt(kv);
								var r = fn.addInst(b, op == IrOp.ADD_K ? SsaOp.ADD_I32_OVF : (op == IrOp.SUB_K ? SsaOp.SUB_I32_OVF : SsaOp.MUL_I32_OVF), SsaRep.I32);
								r.a = ia; r.b = ci.id; r.deoptId = deoptAt(pc);
								cur[ra] = boxIfNeeded(r.id);
							}
						} else {
							var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
							cv.imm64 = kv;
							var h = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(va); h.b = cv.id;
							h.imm = op == IrOp.ADD_K ? 0 : (op == IrOp.SUB_K ? 1 : 2); // H_ADD/H_SUB/H_MUL
							cur[ra] = h.id;
						}

					case IrOp.INC | IrOp.DEC:
						var va = readVal(ra);
						if (p.hasDeoptedPc(pc)) {
							// generic once the number paths deopted: ToNumeric(x) +/- 1 (a BigInt stays one)
							var h = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(va); h.imm = op == IrOp.INC ? JitA64.H_INC_VAL : JitA64.H_DEC_VAL;
							cur[ra] = h.id;
						} else if (p.hasDeoptedPc1(pc) || p.hasSawDbl(pc) || isF64Hint(va)) {
							var fa = ensureF64(va, pc);
							var one = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
							one.imm64 = Val.ofDbl(1.0);
							var r = fn.addInst(b, op == IrOp.INC ? SsaOp.ADD_F64 : SsaOp.SUB_F64, SsaRep.F64);
							r.a = fa; r.b = one.id;
							cur[ra] = boxIfNeeded(r.id);
						} else {
							var ia = ensureI32(va, pc);
							var one = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
							one.imm = 1;
							var r = fn.addInst(b, op == IrOp.INC ? SsaOp.ADD_I32_OVF : SsaOp.SUB_I32_OVF, SsaRep.I32);
							r.a = ia; r.b = one.id; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.POST_INC | IrOp.POST_DEC:
						var va = readVal(rb);
						if (p.hasDeoptedPc(pc)) {
							var tn = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							tn.a = boxIfNeeded(va); tn.imm = JitA64.H_TO_NUMERIC;
							var h = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							h.a = tn.id; h.imm = op == IrOp.POST_INC ? JitA64.H_INC_VAL : JitA64.H_DEC_VAL;
							cur[rb] = h.id;
							cur[ra] = tn.id;
						} else if (p.hasSawDbl(pc) || p.hasDeoptedPc1(pc) || isF64Hint(va)) {
							var fa = ensureF64(va, pc);
							var one = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
							one.imm64 = Val.ofDbl(1.0);
							var r = fn.addInst(b, op == IrOp.POST_INC ? SsaOp.ADD_F64 : SsaOp.SUB_F64, SsaRep.F64);
							r.a = fa; r.b = one.id;
							var oldBox = boxIfNeeded(fa);
							cur[rb] = boxIfNeeded(r.id);
							cur[ra] = oldBox;
						} else {
							var ia = ensureI32(va, pc);
							var one = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
							one.imm = 1;
							var r = fn.addInst(b, op == IrOp.POST_INC ? SsaOp.ADD_I32_OVF : SsaOp.SUB_I32_OVF, SsaRep.I32);
							r.a = ia; r.b = one.id; r.deoptId = deoptAt(pc);
							var oldBox = boxIfNeeded(ia);
							cur[rb] = boxIfNeeded(r.id);
							cur[ra] = oldBox;
						}

					case IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
						var ia = ensureI32Trunc(readVal(rb), pc), ib = ensureI32Trunc(readVal(c), pc);
						var sop = switch op {
							case IrOp.BAND: SsaOp.BAND_I32;
							case IrOp.BOR:  SsaOp.BOR_I32;
							case IrOp.BXOR: SsaOp.BXOR_I32;
							case IrOp.SHL:  SsaOp.SHL_I32;
							case _:         SsaOp.SAR_I32;
						};
						var r = fn.addInst(b, sop, SsaRep.I32);
						r.a = ia; r.b = ib;
						cur[ra] = boxIfNeeded(r.id);

					case IrOp.SHR:
						var ia = ensureI32Trunc(readVal(rb), pc), ib = ensureI32Trunc(readVal(c), pc);
						var r = fn.addInst(b, SsaOp.USHR_VAL, SsaRep.VAL);
						r.a = ia; r.b = ib;
						cur[ra] = r.id;

					case IrOp.POW:
						var h = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
						h.a = boxIfNeeded(readVal(rb)); h.b = boxIfNeeded(readVal(c));
						h.imm = 5; // JitA64.H_POW
						cur[ra] = h.id;

					case IrOp.IN_OP | IrOp.REGEXP:
						var h = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
						h.a = boxIfNeeded(readVal(rb)); h.b = boxIfNeeded(readVal(c));
						h.imm = op == IrOp.IN_OP ? JitA64.H_IN_OP : JitA64.H_REGEXP;
						cur[ra] = h.id;

					case IrOp.INSTANCEOF:
						if (!p.hasDeoptedPc1(pc) && !Heap.hasInstanceSeen && !ProxyRt.hasAnyProxy) {
							// the inline walk is ordinary instanceof: valid while no object has a Symbol.hasInstance key
							// (giving one bumps the prototype epoch)
							var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
							ge.imm = Heap.protoEpoch; ge.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.INSTANCEOF_FAST, SsaRep.BOOL);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(c));
							r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						} else {
							var h = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(readVal(rb));
							h.b = boxIfNeeded(readVal(c));
							h.imm = JitA64.H_INSTOF;
							cur[ra] = h.id;
						}

					case IrOp.TO_STR | IrOp.TO_OBJ | IrOp.TYPEOF:
						var h = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
						h.a = boxIfNeeded(readVal(rb));
						h.imm = op == IrOp.TYPEOF ? 23 : (op == IrOp.TO_STR ? (c == 1 ? JitA64.H_TO_PROPKEY : 27) : 28); // H_TYPEOF=23, H_TO_STR=27, H_TO_PROPKEY=85, H_TO_OBJ=28
						cur[ra] = h.id;

					case IrOp.BNOT:
						var ia = ensureI32(readVal(rb), pc);
						var r = fn.addInst(b, SsaOp.BNOT_I32, SsaRep.I32);
						r.a = ia;
						cur[ra] = boxIfNeeded(r.id);

					case IrOp.NEG:
						var va = readVal(rb);
						if (p.hasDeoptedPc(pc)) {
							// generic once the number paths deopted: -ToNumeric(x) (a BigInt stays one)
							var h = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(va); h.imm = JitA64.H_NEG_VAL;
							cur[ra] = h.id;
						} else if (p.hasDeoptedPc1(pc) || p.hasSawDbl(pc) || isF64Hint(va)) {
							var fa = ensureF64(va, pc);
							var r = fn.addInst(b, SsaOp.NEG_F64, SsaRep.F64);
							r.a = fa;
							cur[ra] = boxIfNeeded(r.id);
						} else {
							var ia = ensureI32(va, pc);
							var r = fn.addInst(b, SsaOp.NEG_I32_OVF, SsaRep.I32);
							r.a = ia; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						}

					case IrOp.POS | IrOp.TO_NUM:
						var va = readVal(rb);
						if (p.hasDeoptedPc(pc)) {
							var h = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							h.a = boxIfNeeded(va);
							h.imm = op == IrOp.POS ? JitA64.H_TO_NUM : JitA64.H_TO_NUMERIC;
							cur[ra] = h.id;
						} else if (p.hasSawDbl(pc) || p.hasDeoptedPc1(pc) || isF64Hint(va)) {
							cur[ra] = boxIfNeeded(ensureF64(va, pc));
						} else {
							cur[ra] = boxIfNeeded(ensureI32(va, pc));
						}

					case IrOp.LNOT:
						var va = readVal(rb);
						var tr = fn.addInst(b, SsaOp.TRUTHY, SsaRep.BOOL);
						tr.a = boxIfNeeded(va);
						var ln = fn.addInst(b, SsaOp.LNOT_BOOL, SsaRep.BOOL);
						ln.a = tr.id;
						cur[ra] = boxIfNeeded(ln.id);

					case IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE:
						var va = readVal(rb), vb = readVal(c);
						var cmp = op - IrOp.LT;
						var r:SsaInst;
						if (relGeneric(pc)) {
							r = fn.addInst(b, SsaOp.REL_CMP_H, SsaRep.BOOL);
							r.a = boxIfNeeded(va); r.b = boxIfNeeded(vb); r.imm = cmp;
						} else if (p.hasSawDbl(pc) || isF64Hint(va) || isF64Hint(vb)) {
							var fa = ensureF64(va, pc), fb = ensureF64(vb, pc);
							r = fn.addInst(b, SsaOp.CMP_F64, SsaRep.BOOL);
							r.a = fa; r.b = fb; r.imm = cmp;
						} else {
							var ia = ensureI32(va, pc), ib = ensureI32(vb, pc);
							r = fn.addInst(b, SsaOp.CMP_I32, SsaRep.BOOL);
							r.a = ia; r.b = ib; r.imm = cmp;
						}
						cur[ra] = boxIfNeeded(r.id);

					case IrOp.EQ | IrOp.NEQ:
						var va = readVal(rb), vb = readVal(c);
						var ia = fn.insts[va], ib = fn.insts[vb];
						var aNullish = ia.op == SsaOp.CONST_VAL && (ia.imm64 == Val.NULL() || ia.imm64 == Val.UNDEF());
						var bNullish = ib.op == SsaOp.CONST_VAL && (ib.imm64 == Val.NULL() || ib.imm64 == Val.UNDEF());
						if (aNullish || bNullish) {
							var other = aNullish ? boxIfNeeded(vb) : boxIfNeeded(va);
							var n = fn.addInst(b, SsaOp.IS_NULLISH, SsaRep.BOOL);
							n.a = other;
							var resId = n.id;
							if (op == IrOp.NEQ) {
								var inv = fn.addInst(b, SsaOp.LNOT_BOOL, SsaRep.BOOL);
								inv.a = resId;
								resId = inv.id;
							}
							cur[ra] = boxIfNeeded(resId);
						} else {
							var uia = ia.rep == SsaRep.I32 ? va : (ia.op == SsaOp.BOX_I32 ? ia.a : -1);
							var uib = ib.rep == SsaRep.I32 ? vb : (ib.op == SsaOp.BOX_I32 ? ib.a : -1);
							if (uia >= 0 && uib >= 0) {
								var r = fn.addInst(b, SsaOp.CMP_I32, SsaRep.BOOL);
								r.a = uia; r.b = uib; r.imm = op == IrOp.EQ ? SsaCmp.EQ : SsaCmp.NEQ;
								cur[ra] = boxIfNeeded(r.id);
							} else {
								var ufa = ia.rep == SsaRep.F64 ? va : (ia.op == SsaOp.BOX_F64 ? ia.a : -1);
								var ufb = ib.rep == SsaRep.F64 ? vb : (ib.op == SsaOp.BOX_F64 ? ib.a : -1);
								if ((ufa >= 0 || uia >= 0) && (ufb >= 0 || uib >= 0)) {
									var fa = ufa >= 0 ? ufa : ensureF64(uia, pc);
									var fb = ufb >= 0 ? ufb : ensureF64(uib, pc);
									var r = fn.addInst(b, SsaOp.CMP_F64, SsaRep.BOOL);
									r.a = fa; r.b = fb; r.imm = op == IrOp.EQ ? SsaCmp.EQ : SsaCmp.NEQ;
									cur[ra] = boxIfNeeded(r.id);
								} else if (!p.hasDeoptedPc(pc) && p.deoptCount < 4) {
									var ea = ensureI32(va, pc);
									var eb = ensureI32(vb, pc);
									var r = fn.addInst(b, SsaOp.CMP_I32, SsaRep.BOOL);
									r.a = ea; r.b = eb; r.imm = op == IrOp.EQ ? SsaCmp.EQ : SsaCmp.NEQ;
									cur[ra] = boxIfNeeded(r.id);
								} else {
									var r = fn.addInst(b, SsaOp.LOOSE_EQ_H, SsaRep.BOOL);
									r.a = boxIfNeeded(va); r.b = boxIfNeeded(vb);
									r.imm = op == IrOp.EQ ? 1 : 0;
									cur[ra] = boxIfNeeded(r.id);
								}
							}
						}

					case IrOp.SEQ | IrOp.SNEQ:
						var va = readVal(rb), vb = readVal(c);
						var r = fn.addInst(b, SsaOp.CMP_VAL_EQ, SsaRep.BOOL);
						r.a = boxIfNeeded(va); r.b = boxIfNeeded(vb);
						r.imm = op == IrOp.SEQ ? 1 : 0;
						r.deoptId = deoptAt(pc);
						cur[ra] = boxIfNeeded(r.id);

					case IrOp.IS_NULLISH | IrOp.IS_UNDEF | IrOp.IS_NULL:
						var r = fn.addInst(b, op == IrOp.IS_NULLISH ? SsaOp.IS_NULLISH : (op == IrOp.IS_UNDEF ? SsaOp.IS_UNDEF : SsaOp.IS_NULL), SsaRep.BOOL);
						r.a = boxIfNeeded(readVal(rb));
						cur[ra] = boxIfNeeded(r.id);

					// ---- Object / Array / Global ----
					case IrOp.GET_ARGUMENTS:
						var va = fn.addInst(b, SsaOp.VIRTUAL_ARGS, SsaRep.VAL);
						cur[ra] = va.id;

					case IrOp.GET_PROP:
						var rawObj = readVal(rb);
						var ic = p.propIcs.add(c * Val.PIC_SIZE);
						var cnt = Mem.getI32(ic, Val.PIC_COUNT);
						var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
						var isVa = p.virtualArgs && ((rawObj >= 0 && fn.insts[rawObj].op == SsaOp.VIRTUAL_ARGS) || (p.vaArgVregs != null && p.vaArgVregs.indexOf(rb) >= 0));
						if (nameKey == Rt.sLength && isVa) {
							var al = fn.addInst(b, SsaOp.ARGS_LEN, SsaRep.I32);
							cur[ra] = boxIfNeeded(al.id);
						} else {
						var objV = boxIfNeeded(rawObj);
						var fusedBuiltinFn = cnt == 0 && ra == rb + 1 && (nameKey == Rt.sPush || nameKey == Rt.sPop) && !p.hasDeoptedPc(pc)
							&& (osrPc >= 0 ? inOsrLoop(p, osrPc, pc) : p.deoptCount < 4) && fusedCallCicEmpty(p, pc, rb, nameKey == Rt.sPush ? 1 : 0) ? arrProtoBuiltin(nameKey) : Val.NULL();
						var slotSl = slotStableWay(ic, cnt, false);
						if (slotSl >= 0) {
							var g = fn.addInst(b, SsaOp.GUARD_SLOT, SsaRep.PTR);
							g.a = objV; g.imm = slotSl; g.imm2 = 0; g.imm64 = ic.toI64(); g.deoptId = deoptAt(pc);
							var ld = fn.addInst(b, SsaOp.LOAD_SLOT, SsaRep.VAL);
							ld.a = g.id; ld.imm = slotSl;
							cur[ra] = ld.id;
						} else if (recreatedProtoHits(ic, cnt)) {
							// (a re-created class's method: each class has its own; calls guard the code, not the closure)
							var gp = fn.addInst(b, SsaOp.GET_PROP_IC, SsaRep.VAL);
							gp.a = objV; gp.imm = c;
							cur[ra] = gp.id;
						} else if (cnt == 1 && (!p.hasDeoptedPc(pc) || p.deoptCount < 8)) {
							var sid = Mem.getI32(ic, Val.PIC_WAYS);
							var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
							if (sid > 0 && sl >= 0) {
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPE, SsaRep.PTR);
								g.a = objV; g.imm = sid; g.deoptId = deoptAt(pc);
								var ld = fn.addInst(b, SsaOp.LOAD_SLOT, SsaRep.VAL);
								ld.a = g.id; ld.imm = sl;
								cur[ra] = ld.id;
							} else if (sid > 0 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPE, SsaRep.PTR);
								g.a = objV; g.imm = sid; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid == -6 && sl >= 0) {
								var psid = Mem.getI64(ic, Val.PIC_WAYS + 8).toInt();
								if (psid > 0) {
									var g = fn.addInst(b, SsaOp.GUARD_FN_PROPS_SHAPE, SsaRep.PTR);
									g.a = objV; g.imm = psid; g.deoptId = deoptAt(pc);
									var ld = fn.addInst(b, SsaOp.LOAD_SLOT, SsaRep.VAL);
									ld.a = g.id; ld.imm = sl;
									cur[ra] = ld.id;
								} else {
									var gp = fn.addInst(b, SsaOp.GET_PROP_IC, SsaRep.VAL);
									gp.a = objV; gp.imm = c;
									cur[ra] = gp.id;
								}
							} else if (sid == -6 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_FN_PLAIN, SsaRep.VAL);
								g.a = objV; g.imm = 0; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid <= -10000 && sid > -100000000 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_FN_PLAIN, SsaRep.VAL);
								g.a = objV; g.imm = -10000 - sid; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid == -5 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_ARR_PLAIN, SsaRep.VAL);
								g.a = objV; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid == -3 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_STR, SsaRep.VAL);
								g.a = objV; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid == -1 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_NUM, SsaRep.VAL);
								g.a = objV; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else if (sid <= -100000000 && sl == -1) {
								var g = fn.addInst(b, SsaOp.GUARD_PROTO_OBJ, SsaRep.VAL);
								g.a = objV; g.imm = -100000000 - sid; g.deoptId = deoptAt(pc);
								var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
								ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								var pval = Mem.getI64(ic, Val.PIC_WAYS + 8);
								Gc.jitPinnedVals.push(pval);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = pval;
								cur[ra] = cv.id;
							} else {
								var gp = fn.addInst(b, SsaOp.GET_PROP_IC, SsaRep.VAL);
								gp.a = objV; gp.imm = c;
								cur[ra] = gp.id;
							}
						} else if (cnt >= 2 && cnt <= Val.PIC_MAX_WAYS && (!p.hasDeoptedPc(pc) || p.deoptCount < 8)) {
							var sids:Array<Int> = [];
							var firstSl = Mem.getI32(ic, Val.PIC_WAYS + 4);
							var firstVal = Mem.getI64(ic, Val.PIC_WAYS + 8);
							var sameOwnSlot = firstSl >= 0;
							var sameProtoVal = firstSl == -1;
							var allPosSid = true;
							for (k in 0...cnt) {
								var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
								var wsid = Mem.getI32(ic, off);
								var wsl = Mem.getI32(ic, off + 4);
								if (wsid <= 0) { allPosSid = false; break; }
								sids.push(wsid);
								if (wsl != firstSl) { sameOwnSlot = false; sameProtoVal = false; }
								if (sameProtoVal && Mem.getI64(ic, off + 8) != firstVal) sameProtoVal = false;
							}
							if (allPosSid && (sameOwnSlot || sameProtoVal)) {
								sids.sort((a, b) -> a - b);
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPES, SsaRep.PTR);
								g.a = objV; g.sids = sids; g.deoptId = deoptAt(pc);
								if (sameOwnSlot) {
									var ld = fn.addInst(b, SsaOp.LOAD_SLOT, SsaRep.VAL);
									ld.a = g.id; ld.imm = firstSl;
									cur[ra] = ld.id;
								} else {
									var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
									ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
									Gc.jitPinnedVals.push(firstVal);
									var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
									cv.imm64 = firstVal;
									cur[ra] = cv.id;
								}
							} else if (allPosSid) {
								var hasProtoWay = false;
								for (k in 0...cnt) {
									var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
									if (Mem.getI32(ic, off + 4) == -1) {
										hasProtoWay = true;
										Gc.jitPinnedVals.push(Mem.getI64(ic, off + 8));
									}
								}
								if (hasProtoWay) {
									var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
									ge.imm = Mem.getI32(ic, Val.PIC_EPOCH); ge.deoptId = deoptAt(pc);
								}
								var gp = fn.addInst(b, SsaOp.GET_PROP_POLY, SsaRep.VAL);
								gp.a = objV; gp.imm = c; gp.icProto = p; gp.deoptId = deoptAt(pc);
								cur[ra] = gp.id;
							} else if (nameKey == Rt.sLength) {
								var gl = fn.addInst(b, SsaOp.GET_LEN_IC, SsaRep.VAL);
								gl.a = objV;
								cur[ra] = gl.id;
							} else {
								var gp = fn.addInst(b, SsaOp.GET_PROP_IC, SsaRep.VAL);
								gp.a = objV; gp.imm = c;
								cur[ra] = gp.id;
							}
						} else if (nameKey == Rt.sLength) {
							if (!p.hasDeoptedPc(pc) && cnt == 0) {
								var g = fn.addInst(b, SsaOp.GUARD_ARR, SsaRep.PTR);
								g.a = objV; g.imm = -1; g.deoptId = deoptAt(pc);
								var ln = fn.addInst(b, SsaOp.LOAD_ARR_LEN, SsaRep.I32);
								ln.a = g.id;
								cur[ra] = boxIfNeeded(ln.id);
							} else {
								var gl = fn.addInst(b, SsaOp.GET_LEN_IC, SsaRep.VAL);
								gl.a = objV;
								cur[ra] = gl.id;
							}
						} else if (nameKey == Rt.sPrototype && cnt == 0 && !p.hasDeoptedPc1(pc)) {
							var lp = fn.addInst(b, SsaOp.LOAD_FN_PROTO, SsaRep.VAL);
							lp.a = objV; lp.deoptId = deoptAt(pc);
							cur[ra] = lp.id;
						} else if (Val.isFn(fusedBuiltinFn)) {
							// Tier 1 runs arr.push(x) / arr.pop() without filling this IC or the call's (see
							// JitX64's fused builtin calls): speculate on what Tier 1 does there, a plain array
							// with the prototypes as they are now. (Otherwise: a generic IC in an OSR body, where
							// most code has run in Tier 1 only, a deopt elsewhere, as for code never run.)
							var g = fn.addInst(b, SsaOp.GUARD_ARR_PLAIN, SsaRep.VAL);
							g.a = objV; g.deoptId = deoptAt(pc);
							var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
							ge.imm = Heap.protoEpoch; ge.deoptId = deoptAt(pc);
							Gc.jitPinnedVals.push(fusedBuiltinFn);
							var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
							cv.imm64 = fusedBuiltinFn;
							cur[ra] = cv.id;
						} else if (cnt == 0 && !p.hasDeoptedPc(pc) && p.deoptCount < 4 && osrPc < 0) {
							// (not in an OSR body: its feedback is from Tier 1, which leaves some ICs empty on
							// code it ran, e.g. a fused builtin method call's GET_PROP; the generic IC there)
							b.term = SsaTerm.DEOPT;
							b.termDeopt = deoptAt(pc);
							anyEarlyDeopt = true;
							break;
						} else {
							var gp = fn.addInst(b, SsaOp.GET_PROP_IC, SsaRep.VAL);
							gp.a = objV; gp.imm = c;
							cur[ra] = gp.id;
						}
						}

					case IrOp.NEW_OBJ:
						var no = fn.addInst(b, SsaOp.NEW_OBJ_H, SsaRep.VAL);
						no.imm = c;
						cur[ra] = no.id;

					case IrOp.NEW_ARR:
						var na = fn.addInst(b, SsaOp.NEW_ARR_H, SsaRep.VAL);
						var allInt = c > 0 && c <= Val.ARR_INLINE_INT_CAP;
						if (allInt) {
							for (i in 0...c) {
								var v = readVal(rb + i);
								var vi = fn.insts[v];
								if (!(vi.rep == SsaRep.I32 || vi.op == SsaOp.BOX_I32 || (vi.op == SsaOp.CONST_VAL && Val.isInt(vi.imm64)))) {
									allInt = false;
									break;
								}
							}
						}
						if (allInt) {
							na.args = [for (i in 0...c) {
								var v = readVal(rb + i);
								var vi = fn.insts[v];
								vi.op == SsaOp.BOX_I32 ? vi.a : v;
							}];
						} else {
							na.args = [for (i in 0...c) boxIfNeeded(readVal(rb + i))];
						}
						cur[ra] = na.id;

					case IrOp.SET_PROP | IrOp.DEF_PROP:
						var objV = boxIfNeeded(readVal(ra));
						var valV = boxIfNeeded(readVal(rb));
						var ic = p.propIcs.add(c * Val.PIC_SIZE);
						var cnt = Mem.getI32(ic, Val.PIC_COUNT);
						var specialized = false;
						// The type of the field a way stores to (Heap.fieldTypes): a STORE_SLOT to a tracked field checks
						// its value (FT_INT: an int32, sid > 0: an object in that shape); FT_NONE: no STORE_SLOT
						function wayType(wsid:Int, wsl:Int, wdst:Ptr):Int {
							return Val.Heap.slotTypeOf(wdst.isNull() ? Val.Heap.shapeById(wsid & ~Val.Heap.FT_WAY_BIT) : wdst, wsl);
						}
						function checkedVal(ft:Int):Int {
							if (ft == Val.Heap.FT_INT) return boxIfNeeded(ensureI32(valV, pc));
							if (ft > 0) {
								var gv = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPE, SsaRep.PTR);
								gv.a = valV; gv.imm = ft; gv.deoptId = deoptAt(pc);
							}
							return valV;
						}
						var slotSl = slotStableWay(ic, cnt, true);
						if (slotSl >= 0) {
							// (slotStableWay checked every way's field has the type of way 0's)
							var ft = wayType(Mem.getI32(ic, Val.PIC_WAYS), slotSl, Ptr.nil());
							var g = fn.addInst(b, SsaOp.GUARD_SLOT, SsaRep.PTR);
							g.a = objV; g.imm = slotSl; g.imm2 = ft == Val.Heap.FT_INT ? 2 : 1; g.imm64 = ic.toI64(); g.deoptId = deoptAt(pc);
							var sv = checkedVal(ft);
							var st = fn.addInst(b, SsaOp.STORE_SLOT, SsaRep.VAL);
							st.a = g.id; st.b = sv; st.imm = slotSl;
							specialized = true;
						} else if (cnt == 1 && (!p.hasDeoptedPc(pc) || p.deoptCount < 8) && !Val.Heap.recreatedShape(Mem.getI32(ic, Val.PIC_WAYS) & ~Val.Heap.FT_WAY_BIT)) {
							var sid = Mem.getI32(ic, Val.PIC_WAYS) & ~Val.Heap.FT_WAY_BIT;
							var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
							var dstSh = Mem.getPtr(ic, Val.PIC_WAYS + 8);
							var ft = sid > 0 && sl >= 0 ? wayType(sid, sl, dstSh) : Val.Heap.FT_GENERIC;
							if (ft == Val.Heap.FT_NONE) {
							} else if (sid > 0 && sl >= 0 && dstSh.isNull()) {
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPE, SsaRep.PTR);
								g.a = objV; g.imm = sid; g.deoptId = deoptAt(pc);
								var sv = checkedVal(ft);
								var st = fn.addInst(b, SsaOp.STORE_SLOT, SsaRep.VAL);
								st.a = g.id; st.b = sv; st.imm = sl;
								specialized = true;
							} else if (sid > 0 && sl >= 0 && sl < Val.OBJ_INLINE_N && !dstSh.isNull()) {
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPE, SsaRep.PTR);
								g.a = objV; g.imm = sid; g.deoptId = deoptAt(pc);
								var sv = checkedVal(ft);
								var st = fn.addInst(b, SsaOp.STORE_SLOT, SsaRep.VAL);
								st.a = g.id; st.b = sv; st.imm = sl;
								st.imm2 = Mem.getI32(dstSh, Val.SH_ID);
								st.imm64 = dstSh.toI64();
								specialized = true;
							}
						} else if (cnt >= 2 && cnt <= Val.PIC_MAX_WAYS && (!p.hasDeoptedPc(pc) || p.deoptCount < 8)) {
							var sids:Array<Int> = [];
							var firstSl = Mem.getI32(ic, Val.PIC_WAYS + 4);
							var ok = firstSl >= 0;
							var ft = Val.Heap.FT_GENERIC;
							if (ok) {
								for (k in 0...cnt) {
									var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
									var wsid = Mem.getI32(ic, off) & ~Val.Heap.FT_WAY_BIT;
									var wsl = Mem.getI32(ic, off + 4);
									var wdst = Mem.getPtr(ic, off + 8);
									if (wsid <= 0 || wsl != firstSl || !wdst.isNull()) { ok = false; break; }
									// one check must do for every way's field
									var wft = wayType(wsid, wsl, wdst);
									if (wft == Val.Heap.FT_NONE || (wft != Val.Heap.FT_GENERIC && ft != Val.Heap.FT_GENERIC && wft != ft)) { ok = false; break; }
									if (wft != Val.Heap.FT_GENERIC) ft = wft;
									sids.push(wsid);
								}
							}
							if (ok) {
								sids.sort((a, b) -> a - b);
								var g = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPES, SsaRep.PTR);
								g.a = objV; g.sids = sids; g.deoptId = deoptAt(pc);
								var sv = checkedVal(ft);
								var st = fn.addInst(b, SsaOp.STORE_SLOT, SsaRep.VAL);
								st.a = g.id; st.b = sv; st.imm = firstSl;
								specialized = true;
							}
						}
						if (!specialized) {
							if (cnt == 0 && !p.hasDeoptedPc(pc) && p.deoptCount < 4 && osrPc < 0) {
								b.term = SsaTerm.DEOPT;
								b.termDeopt = deoptAt(pc);
								anyEarlyDeopt = true;
								break;
							}
							var sp = fn.addInst(b, SsaOp.SET_PROP_IC, SsaRep.VAL);
							sp.a = objV; sp.b = valV; sp.imm = c;
						}

					case IrOp.GET_LEN:
						var rawObj = readVal(rb);
						var isVaLen = p.virtualArgs && ((rawObj >= 0 && fn.insts[rawObj].op == SsaOp.VIRTUAL_ARGS) || (p.vaArgVregs != null && p.vaArgVregs.indexOf(rb) >= 0));
						if (isVaLen) {
							var al = fn.addInst(b, SsaOp.ARGS_LEN, SsaRep.I32);
							cur[ra] = boxIfNeeded(al.id);
						} else {
						var objV = boxIfNeeded(rawObj);
						if (!p.hasDeoptedPc1(pc) && (isArrVreg[rb] || p.deoptCount < 4)) {
							var g = fn.addInst(b, SsaOp.GUARD_ARR, SsaRep.PTR);
							g.a = objV; g.imm = -1; g.deoptId = deoptAt(pc);
							var ln = fn.addInst(b, SsaOp.LOAD_ARR_LEN, SsaRep.I32);
							ln.a = g.id;
							cur[ra] = boxIfNeeded(ln.id);
						} else {
							var gl = fn.addInst(b, SsaOp.GET_LEN_IC, SsaRep.VAL);
							gl.a = objV;
							cur[ra] = gl.id;
						}
						}

					case IrOp.GET_ELEM:
						var rk = c & 0xFFF;
						var rawArr = readVal(rb);
						var isVaElem = p.virtualArgs && ((rawArr >= 0 && fn.insts[rawArr].op == SsaOp.VIRTUAL_ARGS) || (p.vaArgVregs != null && p.vaArgVregs.indexOf(rb) >= 0));
						if (isVaElem) {
							var idx = ensureI32(readVal(rk), pc);
							var ag = fn.addInst(b, SsaOp.ARGS_GET, SsaRep.VAL);
							ag.a = idx;
							cur[ra] = ag.id;
						} else {
						var eicIdx = c >>> 12;
						var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
						var kinds = Mem.getI32(eic, Val.EIC_KINDS);
						var arrV = boxIfNeeded(rawArr);
						var mono = -1;
						if (kinds == (1 << Val.ELEM_INT)) mono = Val.ELEM_INT;
						else if (kinds == (1 << Val.ELEM_DBL)) mono = Val.ELEM_DBL;
						else if (kinds == (1 << Val.ELEM_VAL)) mono = Val.ELEM_VAL;
						else if (kinds == (1 << Val.ELEM_HOLEY)) mono = Val.ELEM_HOLEY;
						else if (kinds == (1 << Val.ELEM_HOLEY_DBL)) mono = Val.ELEM_HOLEY_DBL;
						else if (kinds == (1 << Val.ELEM_HOLEY_INT)) mono = Val.ELEM_HOLEY_INT;
						else if (kinds == (1 << Val.ELEM_F64)) mono = Val.ELEM_F64;
						else if (kinds == (1 << Val.ELEM_I32)) mono = Val.ELEM_I32;
						var dblMask = (1 << Val.ELEM_DBL) | (1 << Val.ELEM_HOLEY_DBL);
						var intHoleyMask = (1 << Val.ELEM_INT) | (1 << Val.ELEM_VAL) | (1 << Val.ELEM_HOLEY);
						var i32Mask = (1 << Val.ELEM_INT) | (1 << Val.ELEM_HOLEY_INT);
						var multiMask = (mono < 0 && kinds != 0) ? ((kinds & ~dblMask) == 0 ? dblMask : ((kinds & ~intHoleyMask) == 0 ? intHoleyMask
							: ((kinds & ~i32Mask) == 0 ? i32Mask : 0))) : 0;
						if ((mono >= 0 && !p.hasDeoptedPc1(pc)) || (multiMask != 0 && !p.hasDeoptedPc(pc))) {
							var g = fn.addInst(b, SsaOp.GUARD_ARR, SsaRep.PTR);
							g.a = arrV; g.imm = mono >= 0 ? mono : -(multiMask + 2); g.deoptId = deoptAt(pc);
							var idx = ensureI32(readVal(rk), pc);
							var ln = fn.addInst(b, SsaOp.LOAD_ARR_LEN, SsaRep.I32);
							ln.a = g.id;
							var gb = fn.addInst(b, SsaOp.GUARD_BOUNDS, SsaRep.VAL);
							gb.a = idx; gb.b = ln.id; gb.deoptId = deoptAt(pc);
							var dp = fn.addInst(b, SsaOp.LOAD_ARR_DATA, SsaRep.PTR);
							dp.a = g.id;
							if (mono == Val.ELEM_INT || mono == Val.ELEM_I32) {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_I32, SsaRep.I32);
								ld.a = dp.id; ld.b = idx;
								cur[ra] = boxIfNeeded(ld.id);
							} else if (mono == Val.ELEM_HOLEY_INT || multiMask == i32Mask) {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_I32_HOLEY, SsaRep.I32);
								ld.a = dp.id; ld.b = idx; ld.c = g.id; ld.deoptId = deoptAt(pc);
								cur[ra] = boxIfNeeded(ld.id);
							} else if (mono == Val.ELEM_DBL || mono == Val.ELEM_F64) {
								// a Float64Array element can be any bit pattern: imm 1 canonicalizes a NaN
								// (every F64 value here must be a double a Val can hold, see BOX_F64)
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_F64, SsaRep.F64);
								ld.a = dp.id; ld.b = idx; ld.imm = mono == Val.ELEM_F64 ? 1 : 0;
								cur[ra] = boxIfNeeded(ld.id);
							} else if (mono == Val.ELEM_HOLEY_DBL || multiMask == dblMask) {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_HOLEY_DBL, SsaRep.F64);
								ld.a = dp.id; ld.b = idx; ld.deoptId = deoptAt(pc);
								cur[ra] = boxIfNeeded(ld.id);
							} else if (mono == Val.ELEM_VAL) {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_VAL, SsaRep.VAL);
								ld.a = dp.id; ld.b = idx;
								cur[ra] = ld.id;
							} else if (multiMask == intHoleyMask) {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_INT_HOLEY, SsaRep.VAL);
								ld.a = dp.id; ld.b = idx; ld.c = g.id; ld.deoptId = deoptAt(pc);
								cur[ra] = ld.id;
							} else {
								var ld = fn.addInst(b, SsaOp.LOAD_ARR_HOLEY, SsaRep.VAL);
								ld.a = dp.id; ld.b = idx; ld.deoptId = deoptAt(pc);
								cur[ra] = ld.id;
							}
						} else {
							var ge = fn.addInst(b, SsaOp.GET_ELEM_IC, SsaRep.VAL);
							ge.a = arrV; ge.b = boxIfNeeded(readVal(rk)); ge.imm = eicIdx;
							cur[ra] = ge.id;
						}
						}

					case IrOp.SET_ELEM:
						var rv = c & 0xFFF;
						var eicIdx = c >>> 12;
						var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
						var kinds = Mem.getI32(eic, Val.EIC_KINDS);
						var arrV = boxIfNeeded(readVal(ra));
						var mono = -1;
						if (kinds == (1 << Val.ELEM_INT)) mono = Val.ELEM_INT;
						else if (kinds == (1 << Val.ELEM_DBL)) mono = Val.ELEM_DBL;
						else if (kinds == (1 << Val.ELEM_VAL)) mono = Val.ELEM_VAL;
						else if (kinds == (1 << Val.ELEM_HOLEY)) mono = Val.ELEM_HOLEY;
						else if (kinds == (1 << Val.ELEM_HOLEY_DBL)) mono = Val.ELEM_HOLEY_DBL;
						else if (kinds == (1 << Val.ELEM_HOLEY_INT)) mono = Val.ELEM_HOLEY_INT;
						else if (kinds == (1 << Val.ELEM_F64)) mono = Val.ELEM_F64;
						else if (kinds == (1 << Val.ELEM_I32)) mono = Val.ELEM_I32;
						var dblMask = (1 << Val.ELEM_DBL) | (1 << Val.ELEM_HOLEY_DBL);
						var intHoleyMask = (1 << Val.ELEM_INT) | (1 << Val.ELEM_VAL) | (1 << Val.ELEM_HOLEY);
						var i32Mask = (1 << Val.ELEM_INT) | (1 << Val.ELEM_HOLEY_INT);
						var multiMask = (mono < 0 && kinds != 0) ? ((kinds & ~dblMask) == 0 ? dblMask : ((kinds & ~intHoleyMask) == 0 ? intHoleyMask
							: ((kinds & ~i32Mask) == 0 ? i32Mask : 0))) : 0;
						// appending (a store at the length): seen before this compile, or a deopt here once
						var sawAppend = (Mem.getI32(eic, Val.EIC_FLAGS) & Val.EIC_F_APPEND) != 0;
						// (an ELEM_HOLEY_INT append that then deopts on storing HOLE_I32 leaves the length one longer: the
						// interpreter redoes the store, now in bounds)
						var appendOk = (mono == Val.ELEM_INT || mono == Val.ELEM_VAL || mono == Val.ELEM_HOLEY_INT) && (sawAppend || p.hasDeoptedPc1(pc)) && !p.hasDeoptedPc(pc);
						if ((mono >= 0 && (!p.hasDeoptedPc1(pc) || appendOk)) || (multiMask != 0 && !p.hasDeoptedPc(pc))) {
							var g = fn.addInst(b, SsaOp.GUARD_ARR, SsaRep.PTR);
							g.a = arrV; g.imm = mono >= 0 ? mono : -(multiMask + 2); g.deoptId = deoptAt(pc);
							// (a store to ELEM_HOLEY: not with slow elements, see guardArr)
							if (mono == Val.ELEM_HOLEY || multiMask == intHoleyMask) g.imm2 = 1;
							var idx = ensureI32(readVal(rb), pc);
							var iv = -1, fv = -1;
							if (appendOk && (mono == Val.ELEM_INT || mono == Val.ELEM_HOLEY_INT)) iv = ensureI32(readVal(rv), pc);
							var ln = fn.addInst(b, SsaOp.LOAD_ARR_LEN, SsaRep.I32);
							ln.a = g.id;
							var gb = fn.addInst(b, SsaOp.GUARD_BOUNDS, SsaRep.VAL);
							gb.a = idx; gb.b = ln.id; gb.deoptId = deoptAt(pc);
							if (appendOk) { gb.imm = 1; gb.c = g.id; }
							var dp = fn.addInst(b, SsaOp.LOAD_ARR_DATA, SsaRep.PTR);
							dp.a = g.id;
							if (mono == Val.ELEM_INT || mono == Val.ELEM_I32) {
								if (iv < 0) iv = ensureI32(readVal(rv), pc);
								var st = fn.addInst(b, SsaOp.STORE_ARR_I32, SsaRep.VAL);
								st.a = dp.id; st.b = idx; st.c = iv;
							} else if (mono == Val.ELEM_HOLEY_INT || multiMask == i32Mask) {
								if (iv < 0) iv = ensureI32(readVal(rv), pc);
								var st = fn.addInst(b, SsaOp.STORE_ARR_I32_HOLEY, SsaRep.VAL);
								st.a = dp.id; st.b = idx; st.c = iv;
								st.args = [g.id]; st.deoptId = deoptAt(pc);
							} else if (mono == Val.ELEM_DBL || mono == Val.ELEM_HOLEY_DBL || mono == Val.ELEM_F64 || multiMask == dblMask) {
								fv = ensureF64(readVal(rv), pc);
								var st = fn.addInst(b, SsaOp.STORE_ARR_F64, SsaRep.VAL);
								st.a = dp.id; st.b = idx; st.c = fv;
							} else if (multiMask == intHoleyMask) {
								var st = fn.addInst(b, SsaOp.STORE_ARR_INT_HOLEY, SsaRep.VAL);
								st.a = dp.id; st.b = idx; st.c = boxIfNeeded(readVal(rv));
								st.args = [g.id]; st.deoptId = deoptAt(pc);
							} else {
								var st = fn.addInst(b, SsaOp.STORE_ARR_VAL, SsaRep.VAL);
								st.a = dp.id; st.b = idx; st.c = boxIfNeeded(readVal(rv));
								st.args = [g.id];
							}
						} else {
							var se = fn.addInst(b, SsaOp.SET_ELEM_IC, SsaRep.VAL);
							se.a = arrV; se.b = boxIfNeeded(readVal(rb)); se.c = boxIfNeeded(readVal(rv)); se.imm = eicIdx;
						}

					case IrOp.GET_GLOB:
						var decl = c < Ir.globalDeclared.length ? Ir.globalDeclared[c] : -1;
						var curV = Mem.getI64(Ir.globals, c * 8);
						if (decl == 3 && curV != Val.HOLE() && curV != Val.UNDEF()) {
							// Initialized `const` global: cannot be reassigned or deleted!
							if (Val.isInt(curV)) {
								var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
								ci.imm = Val.asInt(curV);
								cur[ra] = boxIfNeeded(ci.id);
							} else {
								if (Val.isPtr(curV)) Gc.jitPinnedVals.push(curV);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = curV;
								cur[ra] = cv.id;
							}
						} else if (decl >= 0 && curV != Val.HOLE() && curV != Val.UNDEF()
							&& (Ir.globalState(c) == Ir.GLOB_ONCE || Ir.globalState(c) == Ir.GLOB_ASSUMED)) {
							// Declared global written exactly once so far (a function declaration, or `var x = ...` run once):
							// use its value. Writing it again invalidates this code (Deps), which it checks.
							Ir.assumeGlobal(c);
							var gg = fn.addInst(b, SsaOp.GUARD_DEPS, SsaRep.VAL);
							gg.deoptId = deoptAt(pc);
							if (Val.isInt(curV)) {
								var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
								ci.imm = Val.asInt(curV);
								cur[ra] = boxIfNeeded(ci.id);
							} else {
								if (Val.isPtr(curV)) Gc.jitPinnedVals.push(curV);
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = curV;
								cur[ra] = cv.id;
							}
						} else if (decl >= 0 && curV != Val.HOLE()) {
							// Initialized declared global (var/function/let): non-configurable, zero-TDZ!
							var lg = fn.addInst(b, SsaOp.LOAD_GLOB, SsaRep.VAL);
							lg.imm = c; lg.imm2 = 1; lg.deoptId = -1;
							cur[ra] = lg.id;
						} else {
							var lg = fn.addInst(b, SsaOp.LOAD_GLOB, SsaRep.VAL);
							lg.imm = c; lg.imm2 = 0; lg.deoptId = deoptAt(pc);
							cur[ra] = lg.id;
						}

					case IrOp.SET_GLOB:
						var sg = fn.addInst(b, SsaOp.STORE_GLOB, SsaRep.VAL);
						sg.a = boxIfNeeded(readVal(ra)); sg.imm = c; sg.deoptId = deoptAt(pc);

					case IrOp.GET_UPVAL:
						var lu = fn.addInst(b, SsaOp.LOAD_UPVAL, SsaRep.VAL);
						lu.imm = c;
						cur[ra] = lu.id;

					case IrOp.SET_UPVAL:
						var su = fn.addInst(b, SsaOp.STORE_UPVAL, SsaRep.VAL);
						su.a = boxIfNeeded(readVal(ra)); su.imm = c;

					case IrOp.NEW_CELL | IrOp.NEW_CELL_UNINIT:
						var init:Int;
						if (op == IrOp.NEW_CELL) init = boxIfNeeded(readVal(ra));
						else {
							var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
							u.imm64 = Val.UNDEF();
							init = u.id;
						}
						var nc = fn.addInst(b, SsaOp.NEW_CELL_H, SsaRep.VAL);
						nc.a = init;
						cur[ra] = nc.id;

					case IrOp.CLOSE_LOC:
						// a fresh cell holding the old one's value (a `let` per loop iteration)
						var old = readVal(ra);
						var lc = fn.addInst(b, SsaOp.LOAD_CELL, SsaRep.VAL);
						lc.a = old;
						var nc = fn.addInst(b, SsaOp.NEW_CELL_H, SsaRep.VAL);
						nc.a = lc.id;
						cur[ra] = nc.id;

					case IrOp.GET_CELL:
						var cell = readVal(rb);
						var lc = fn.addInst(b, SsaOp.LOAD_CELL, SsaRep.VAL);
						lc.a = cell;
						cur[ra] = lc.id;

					case IrOp.SET_CELL:
						var cell = readVal(ra);
						var nv = boxIfNeeded(readVal(rb));
						var sc = fn.addInst(b, SsaOp.STORE_CELL, SsaRep.VAL);
						sc.a = cell;
						sc.b = nv;

					case IrOp.CLOSURE:
						var cp = Ir.protos[c];
						var cells:Array<Int> = [];
						for (cv in cp.closureVars) if (cv.isLocal) cells.push(readVal(cv.isArg ? cv.varIdx : p.argCount + cv.varIdx));
						var cl = fn.addInst(b, SsaOp.CLOSURE_H, SsaRep.VAL);
						cl.imm = c;
						cl.args = cells;
						cur[ra] = cl.id;

					case IrOp.INC_UPVAL:
						var lu = fn.addInst(b, SsaOp.LOAD_UPVAL, SsaRep.VAL);
						lu.imm = c;
						var iu = ensureI32(lu.id, pc);
						var one = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
						one.imm = 1;
						var add = fn.addInst(b, SsaOp.ADD_I32_OVF, SsaRep.I32);
						add.a = iu; add.b = one.id; add.deoptId = deoptAt(pc);
						var boxed = boxIfNeeded(add.id); // (before the store, which reads it)
						var su = fn.addInst(b, SsaOp.STORE_UPVAL, SsaRep.VAL);
						su.a = boxed; su.imm = c;

					case IrOp.CALL | IrOp.CALL_METHOD:
						var isMeth = op == IrOp.CALL_METHOD;
						var nargs = c & 0xFF;
						var cicIdx = c >>> 8;
						var calleeV = boxIfNeeded(readVal(isMeth ? rb + 1 : rb));
						var argBase = isMeth ? rb + 2 : rb + 1;
						var cic = p.callIcs.add(cicIdx * Val.CIC_SIZE);
						var tpid = Mem.getI32(cic, Val.CIC_PID);
						if (tpid == -1) {
							// (empty: e.g. a builtin method Tier 1 called fused; see GET_PROP)
							var ci = fn.insts[calleeV];
							if (ci.op == SsaOp.CONST_VAL && Val.isFn(ci.imm64)) {
								var cp = Mem.getI32(Val.asPtr(ci.imm64), Val.FN_PROTO_ID);
								if (cp <= -3) tpid = cp;
							}
						}
						var bid = tpid <= -3 ? -(tpid + 1) : -1;
						if (bid == Rt.B_MATH_SQRT && nargs >= 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var fa = ensureF64(readVal(argBase), pc);
							var r = fn.addInst(b, SsaOp.SQRT_F64, SsaRep.F64);
							r.a = fa;
							cur[ra] = boxIfNeeded(r.id);
						} else if (bid == Rt.B_MATH_ABS && nargs >= 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var fa = ensureF64(readVal(argBase), pc);
							var r = fn.addInst(b, SsaOp.ABS_F64, SsaRep.F64);
							r.a = fa;
							cur[ra] = boxIfNeeded(r.id);
						} else if (bid == Rt.B_MATH_FLOOR && nargs >= 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var va = readVal(argBase);
							var vai = fn.insts[va];
							if (vai.rep == SsaRep.I32 || vai.op == SsaOp.BOX_I32) {
								cur[ra] = boxIfNeeded(va);
							} else {
								var fa = ensureF64(va, pc);
								var r = fn.addInst(b, SsaOp.FLOOR_F64, SsaRep.F64);
								r.a = fa;
								cur[ra] = boxIfNeeded(r.id);
							}
						} else if (bid == Rt.B_MATH_POW && nargs >= 2) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var fa = ensureF64(readVal(argBase), pc);
							var fb = ensureF64(readVal(argBase + 1), pc);
							var fbi = fn.insts[fb];
							if (fbi.op == SsaOp.CONST_F64 && fbi.imm64 == Val.ofDbl(2.0)) {
								var r = fn.addInst(b, SsaOp.MUL_F64, SsaRep.F64);
								r.a = fa; r.b = fa;
								cur[ra] = boxIfNeeded(r.id);
							} else {
								var r = fn.addInst(b, SsaOp.POW_F64, SsaRep.F64);
								r.a = fa; r.b = fb;
								cur[ra] = boxIfNeeded(r.id);
							}
						} else if (bid == Rt.B_MATH_IMUL && nargs >= 2) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var ia = ensureI32Trunc(readVal(argBase), pc);
							var ib = ensureI32Trunc(readVal(argBase + 1), pc);
							var r = fn.addInst(b, SsaOp.MUL_I32, SsaRep.I32);
							r.a = ia; r.b = ib;
							cur[ra] = boxIfNeeded(r.id);
						} else if ((bid == Rt.B_MATH_MAX || bid == Rt.B_MATH_MIN) && nargs == 2) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var va = readVal(argBase), vb = readVal(argBase + 1);
							if (fn.insts[va].rep == SsaRep.I32 && fn.insts[vb].rep == SsaRep.I32) {
								var r = fn.addInst(b, bid == Rt.B_MATH_MAX ? SsaOp.MAX_I32 : SsaOp.MIN_I32, SsaRep.I32);
								r.a = va; r.b = vb;
								cur[ra] = boxIfNeeded(r.id);
							} else {
								var fa = ensureF64(va, pc);
								var fb = ensureF64(vb, pc);
								var r = fn.addInst(b, bid == Rt.B_MATH_MAX ? SsaOp.MAX_F64 : SsaOp.MIN_F64, SsaRep.F64);
								r.a = fa; r.b = fb;
								cur[ra] = boxIfNeeded(r.id);
							}
						} else if (isMeth && bid == Rt.B_STR_CHARCODEAT && nargs == 1 && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var sVal = boxIfNeeded(readVal(rb));
							var idxI = ensureI32(readVal(argBase), pc);
							var r = fn.addInst(b, SsaOp.STR_CHARCODEAT, SsaRep.I32);
							r.a = sVal; r.b = idxI; r.deoptId = deoptAt(pc);
							cur[ra] = boxIfNeeded(r.id);
						} else if (isMeth && bid == Rt.B_STR_CHARAT && nargs == 1 && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var sVal = boxIfNeeded(readVal(rb));
							var idxI = ensureI32(readVal(argBase), pc);
							var r = fn.addInst(b, SsaOp.STR_CHARAT, SsaRep.VAL);
							r.a = sVal; r.b = idxI; r.deoptId = deoptAt(pc);
							cur[ra] = r.id;
						} else if (bid == Rt.B_STR_FROMCC && nargs == 1 && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var ic = ensureI32Trunc(readVal(argBase), pc);
							var r = fn.addInst(b, SsaOp.STR_FROM_CC, SsaRep.VAL);
							r.a = ic; r.deoptId = deoptAt(pc);
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_ARR_PUSH && nargs == 1 && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							// (an array of plain elements: H_ARR_PUSH would not refuse a frozen one, see
							// Val.ARR_FLAG_SLOW_ELEMS; a call that can freeze it kills the guard)
							var ga = fn.addInst(b, SsaOp.GUARD_ARR_PLAIN, SsaRep.VAL);
							ga.a = boxIfNeeded(readVal(rb)); ga.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.ARR_PUSH_FAST, SsaRep.I32);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(argBase));
							cur[ra] = boxIfNeeded(r.id);
						} else if (isMeth && bid == Rt.B_ARR_POP && nargs == 0 && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							// (an array of plain elements: H_ARR_POP would not refuse a frozen one, see
							// Val.ARR_FLAG_SLOW_ELEMS; a call that can freeze it kills the guard)
							var ga = fn.addInst(b, SsaOp.GUARD_ARR_PLAIN, SsaRep.VAL);
							ga.a = boxIfNeeded(readVal(rb)); ga.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.ARR_POP_FAST, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(rb));
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_RX_EXEC && nargs == 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.RX_EXEC_FAST, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(argBase));
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_STR_REPLACE && nargs == 2) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.STR_REPLACE_FAST, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(argBase));
							r.c = boxIfNeeded(readVal(argBase + 1));
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_STR_SPLIT && nargs == 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(argBase));
							r.imm = 80; // JitA64.H_STR_SPLIT
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_STR_MATCH && nargs == 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.BIN_VAL_HELPER, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(rb));
							r.b = boxIfNeeded(readVal(argBase));
							r.imm = 81; // JitA64.H_STR_MATCH
							cur[ra] = r.id;
						} else if (!isMeth && bid == Rt.B_STR_CTOR && nargs == 1) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							r.a = boxIfNeeded(readVal(argBase));
							r.imm = 27; // JitA64.H_TO_STR
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_NUM_TOSTRING && nargs == 0) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var recvV = boxIfNeeded(readVal(rb));
							var gn = fn.addInst(b, SsaOp.GUARD_NUM, SsaRep.VAL);
							gn.a = recvV; gn.deoptId = deoptAt(pc);
							var r = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							r.a = recvV;
							r.imm = 27; // JitA64.H_TO_STR
							cur[ra] = r.id;
						} else if (isMeth && bid == Rt.B_FN_CALL && nargs >= 1 && Mem.getI32(cic, Val.CIC_SHAPE) > 0) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							var ci = fn.addInst(b, SsaOp.CALL_IC, SsaRep.VAL);
							ci.a = boxIfNeeded(readVal(argBase)); // thisArg
							ci.b = boxIfNeeded(readVal(rb)); // target fn
							ci.args = [for (i in 1...nargs) boxIfNeeded(readVal(argBase + i))];
							ci.imm = cicIdx;
							ci.imm2 = 2; // Function.prototype.call site (target pid in CIC_SHAPE - 1)
							ci.callDstVreg = ra;
							ci.callPreDeopt = deoptAt(pc);
							ci.callPostDeopt = deoptAt(pc + 1);
							ci.icProto = p;
							cur[ra] = ci.id;
						} else {
							var ci = fn.addInst(b, SsaOp.CALL_IC, SsaRep.VAL);
							ci.a = isMeth ? boxIfNeeded(readVal(rb)) : -1;
							ci.b = calleeV;
							ci.args = [for (i in 0...nargs) boxIfNeeded(readVal(argBase + i))];
							ci.imm = cicIdx;
							ci.imm2 = isMeth ? 1 : 0;
							ci.callDstVreg = ra;
							ci.callPreDeopt = deoptAt(pc);
							ci.callPostDeopt = deoptAfterCall(pc + 1, ra);
							cur[ra] = ci.id;
						}

					case IrOp.CALL_NEW:
						var nargs = c & 0xFF;
						var cicIdx = c >>> 8;
						var calleeV = boxIfNeeded(readVal(rb));
						var ntV = boxIfNeeded(readVal(rb + 1));
						var cic = p.callIcs.add(cicIdx * Val.CIC_SIZE);
						var tpid = Mem.getI32(cic, Val.CIC_PID);
						var bid = tpid <= -3 ? -(tpid + 1) : -1;
						if (nargs == 0 && (bid == Rt.B_ARR_CTOR || bid == Rt.B_OBJ_CTOR) && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							if (ntV != calleeV) {
								var gf2 = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
								gf2.a = ntV; gf2.imm = tpid; gf2.deoptId = deoptAt(pc);
							}
							if (bid == Rt.B_ARR_CTOR) {
								var na = fn.addInst(b, SsaOp.NEW_ARR_H, SsaRep.VAL);
								na.args = [];
								cur[ra] = na.id;
							} else {
								var no = fn.addInst(b, SsaOp.NEW_OBJ_H, SsaRep.VAL);
								cur[ra] = no.id;
							}
						} else if (nargs == 1 && bid == Rt.B_ARR_CTOR && !p.hasDeoptedPc(pc)) {
							var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
							gf.a = calleeV; gf.imm = tpid; gf.deoptId = deoptAt(pc);
							if (ntV != calleeV) {
								var gf2 = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
								gf2.a = ntV; gf2.imm = tpid; gf2.deoptId = deoptAt(pc);
							}
							var na = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
							na.a = boxIfNeeded(readVal(rb + 2));
							na.imm = 79; // JitA64.H_NEW_ARR_LEN
							cur[ra] = na.id;
						} else {
							var cn = fn.addInst(b, SsaOp.CALL_NEW_IC, SsaRep.VAL);
							cn.a = calleeV;
							cn.b = ntV;
							cn.args = [for (i in 0...nargs) boxIfNeeded(readVal(rb + 2 + i))];
							cn.imm = cicIdx;
							cn.callDstVreg = ra;
							cn.callPreDeopt = deoptAt(pc);
							cn.callPostDeopt = deoptAfterCall(pc + 1, ra);
							cur[ra] = cn.id;
						}

					case IrOp.THROW:
						var th = fn.addInst(b, SsaOp.UNARY_VAL_HELPER, SsaRep.VAL);
						th.a = boxIfNeeded(readVal(ra));
						th.imm = 31; // JitA64.H_THROW
						var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
						u.imm64 = Val.UNDEF();
						b.term = SsaTerm.RET;
						b.termA = u.id;

					// ---- Terminators ----
					case IrOp.JMP:
						b.term = SsaTerm.JUMP;
						b.termT0 = pcToBlk[c];

					case IrOp.JMP_T | IrOp.JMP_F:
						var tr = fn.addInst(b, SsaOp.TRUTHY, SsaRep.BOOL);
						tr.a = boxIfNeeded(readVal(ra));
						var tTgt = pcToBlk[c];
						var fTgt = b.endPc < n ? pcToBlk[b.endPc] : exitBlkId;
						b.term = SsaTerm.BRANCH_BOOL;
						b.termA = tr.id;
						b.termT0 = op == IrOp.JMP_T ? tTgt : fTgt;
						b.termT1 = op == IrOp.JMP_T ? fTgt : tTgt;

					case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
						| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
						| IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
						| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP:
						var isK = op >= IrOp.LT_K_JMP;
						var baseOp = isK ? (op - IrOp.LT_K_JMP) : (op - IrOp.LT_JMP);
						var va = readVal(ra);
						var vb:Int;
						var kv:I64 = (0 : I64);
						if (isK) {
							kv = Mem.getI64(p.consts, rb * 8);
							if (Val.isInt(kv)) {
								var ci = fn.addInst(b, SsaOp.CONST_I32, SsaRep.I32);
								ci.imm = Val.asInt(kv);
								vb = boxIfNeeded(ci.id);
							} else if (Val.isDbl(kv)) {
								var cf = fn.addInst(b, SsaOp.CONST_F64, SsaRep.F64);
								cf.imm64 = kv;
								vb = boxIfNeeded(cf.id);
							} else {
								var cv = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
								cv.imm64 = kv;
								vb = cv.id;
							}
						} else {
							vb = readVal(rb);
						}
						var tTgt = pcToBlk[c];
						var fTgt = b.endPc < n ? pcToBlk[b.endPc] : exitBlkId;
						if (baseOp == 4 || baseOp == 5) {
							// SEQ / SNEQ: if both are I32, emit BRANCH_I32; else BRANCH_VAL_EQ
							if ((fn.insts[va].op == SsaOp.BOX_I32 || fn.insts[va].rep == SsaRep.I32)
								&& (fn.insts[vb].op == SsaOp.BOX_I32 || fn.insts[vb].rep == SsaRep.I32)) {
								b.term = SsaTerm.BRANCH_I32;
								b.termCmp = baseOp == 4 ? SsaCmp.EQ : SsaCmp.NEQ;
								b.termA = ensureI32(va, pc);
								b.termB = ensureI32(vb, pc);
							} else {
								b.term = SsaTerm.BRANCH_VAL_EQ;
								b.termCmp = baseOp == 4 ? SsaCmp.EQ : SsaCmp.NEQ;
								b.termA = boxIfNeeded(va);
								b.termB = boxIfNeeded(vb);
								b.termDeopt = deoptAt(pc);
							}
						} else if (relGeneric(pc)) {
							// (a relational compare whose number paths deopted: the generic compare, then a branch)
							var neg = baseOp >= SsaCmp.NLT;
							var r = fn.addInst(b, SsaOp.REL_CMP_H, SsaRep.BOOL);
							r.a = boxIfNeeded(va); r.b = boxIfNeeded(vb); r.imm = neg ? baseOp - SsaCmp.NLT : baseOp;
							b.term = SsaTerm.BRANCH_BOOL;
							b.termA = r.id;
							if (neg) { var t = tTgt; tTgt = fTgt; fTgt = t; }
						} else {
							var useF64 = p.hasSawDbl(pc) || isF64Hint(va) || isF64Hint(vb);
							if (useF64) {
								b.term = SsaTerm.BRANCH_F64;
								b.termCmp = baseOp;
								b.termA = ensureF64(va, pc);
								b.termB = ensureF64(vb, pc);
							} else {
								b.term = SsaTerm.BRANCH_I32;
								b.termCmp = baseOp;
								b.termA = ensureI32(va, pc);
								b.termB = ensureI32(vb, pc);
							}
						}
						b.termT0 = tTgt;
						b.termT1 = fTgt;

					case IrOp.RET:
						b.term = SsaTerm.RET;
						b.termA = boxIfNeeded(readVal(ra));

					case IrOp.RET_UNDEF:
						var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
						u.imm64 = Val.UNDEF();
						b.term = SsaTerm.RET;
						b.termA = u.id;

					case _:
						// Unreachable due to canCompile (PUSH_CATCH, POP_CATCH, GOSUB to an empty finally:
						// nothing to do; FIN_RET is reached only from such a GOSUB)
				}
			}
			if (excVr != null) { excFlush(fn, b, opFirstIns, excH, excR, excVr, excVl); excVr = null; }

			// Implicit fallthrough jump if block had no explicit terminator
			if (b.term == SsaTerm.NONE) {
				var nextBlk = b.endPc < n ? pcToBlk[b.endPc] : exitBlkId;
				if (nextBlk >= 0) {
					b.term = SsaTerm.JUMP;
					b.termT0 = nextBlk;
				} else {
					var u = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
					u.imm64 = Val.UNDEF();
					b.term = SsaTerm.RET;
					b.termA = u.id;
				}
			}
			exitDefs[bid] = cur;
		}

		// 7. Wire Phi incoming arguments from every predecessor's exitDefs
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var off = (bid == 0 && hasEntryBackEdge) ? 1 : 0;
			for (phi in b.phis) {
				var v = phiVreg.get(phi.id);
				for (pi in 0...b.preds.length) {
					var pid = b.preds[pi];
					var srcId = exitDefs[pid][v];
					if (srcId < 0) {
						var u = fn.addInst(fn.blocks[pid], SsaOp.CONST_VAL, SsaRep.VAL);
						u.imm64 = Val.UNDEF();
						srcId = u.id;
					}
					phi.args[off + pi] = srcId;
				}
			}
		}

		// 7b. Prune dead outgoing CFG edges from early soft-DEOPT blocks (e.g. cold cnt==0 PropICs)
		if (anyEarlyDeopt) {
			var subst = SsaArr.ints(fn.insts.length, -1);
			var anySub = false;
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				if (b.term != SsaTerm.DEOPT || b.succs.length == 0) continue;
				for (sid in b.succs) {
					var sb = fn.blocks[sid];
					var pi = sb.preds.indexOf(bid);
					if (pi >= 0) {
						sb.preds.splice(pi, 1);
						var off = (sid == 0 && hasEntryBackEdge) ? 1 : 0;
						for (phi in sb.phis) {
							if (off + pi < phi.args.length) phi.args.splice(off + pi, 1);
						}
					}
				}
				b.succs = [];
			}
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				if (b.phis.length == 0) continue;
				var keepPhis:Array<SsaInst> = [];
				for (phi in b.phis) {
					if (phi.args.length == 1) {
						subst[phi.id] = phi.args[0];
						phi.dead = true;
						anySub = true;
					} else {
						keepPhis.push(phi);
					}
				}
				b.phis = keepPhis;
			}
			if (anySub) replaceAll(fn, subst);
			// Recompute reachable RPO after pruning dead edges
			for (b in fn.blocks) b.rpoIdx = -1;
			var vis2 = SsaArr.bools(nb);
			var post2:Array<Int> = [];
			function dfs2(u:Int) {
				vis2[u] = true;
				for (s in fn.blocks[u].succs) if (!vis2[s]) dfs2(s);
				post2.push(u);
			}
			dfs2(0);
			post2.reverse();
			fn.rpo = post2;
			for (i in 0...fn.rpo.length) fn.blocks[fn.rpo[i]].rpoIdx = i;
		}

		// 7c. The cell ops take the vreg's value to be a cell, as Tier 1 does; the interpreter also
		// accepts a plain value there (GET_CELL reads it, SET_CELL replaces it, CLOSURE boxes it in
		// a new cell in the frame). Compile only when every such operand is a cell on every path.
		if (!cellOperandsProven(fn)) return logSkipNull(p, "cellNotProven");

		// 8. Refine Phi representations on raw SSA (for clean inlining & optimization)
		refineTypes(fn);
		return fn;
	}

	// An inlined closure's upvals through the CLOSURE_H that made it (always in the root frame, as an
	// inlined callee makes no closure): its own cells, or the root function's upvals.
	static function resolveKnownUpvals(fn:SsaFunc) {
		for (bid in fn.rpo) for (ins in fn.blocks[bid].insts) {
			if (ins.dead) continue;
			var isLoad = ins.op == SsaOp.LOAD_UPVAL;
			if (!isLoad && ins.op != SsaOp.STORE_UPVAL) continue;
			var fv = isLoad ? ins.a : ins.b;
			if (fv < 0 || fn.insts[fv].op != SsaOp.CLOSURE_H) continue;
			var cl = fn.insts[fv];
			// (code of another function, on a path where this closure is not the one called)
			if (ins.icProto == null || ins.icProto.id != cl.imm) continue;
			var cvs = Ir.protos[cl.imm].closureVars;
			var cv = cvs[ins.imm];
			if (cv.isLocal) {
				var k = 0;
				for (j in 0...ins.imm) if (cvs[j].isLocal) k++;
				if (isLoad) { ins.op = SsaOp.LOAD_CELL; ins.a = cl.args[k]; }
				else { ins.op = SsaOp.STORE_CELL; ins.b = ins.a; ins.a = cl.args[k]; }
				ins.imm = 0;
			} else {
				if (isLoad) ins.a = -1 else ins.b = -1;
				ins.imm = cv.varIdx;
			}
		}
	}

	static function logSkipNull(p:Proto, reason:String):SsaFunc {
		logSkip(p, reason);
		return null;
	}

	// Whether every LOAD_CELL / STORE_CELL / CLOSURE_H operand is a NEW_CELL_H, or a phi of cells
	// (greatest fixed point: phis start as cells and lose it when an input is not one).
	static function cellOperandsProven(fn:SsaFunc):Bool {
		var any = false;
		for (bid in fn.rpo) for (ins in fn.blocks[bid].insts) {
			if (!ins.dead && (ins.op == SsaOp.LOAD_CELL || ins.op == SsaOp.STORE_CELL || ins.op == SsaOp.CLOSURE_H)) { any = true; break; }
		}
		if (!any) return true;
		var n = fn.insts.length;
		var isCell = [for (i in 0...n) fn.insts[i].op == SsaOp.NEW_CELL_H || (fn.insts[i].op == SsaOp.PHI && !fn.insts[i].dead)];
		var changed = true;
		while (changed) {
			changed = false;
			for (bid in fn.rpo) for (phi in fn.blocks[bid].phis) {
				if (phi.dead || !isCell[phi.id]) continue;
				for (a in phi.args) if (a < 0 || !isCell[a]) { isCell[phi.id] = false; changed = true; break; }
			}
		}
		for (bid in fn.rpo) for (ins in fn.blocks[bid].insts) {
			if (ins.dead) continue;
			if ((ins.op == SsaOp.LOAD_CELL || ins.op == SsaOp.STORE_CELL) && (ins.a < 0 || !isCell[ins.a])) return false;
			if (ins.op == SsaOp.CLOSURE_H) for (a in ins.args) if (a < 0 || !isCell[a]) return false;
		}
		return true;
	}

	// Substitute value id `oldId -> newId` across all instructions, terminators, and deopt states
	// Every use of value `from` becomes `to` (replaceAll with that one substitution, `to` not itself replaced)
	public static function replaceOne(fn:SsaFunc, from:Int, to:Int) {
		for (ins in fn.insts) {
			if (ins.dead) continue;
			if (ins.a == from) ins.a = to;
			if (ins.b == from) ins.b = to;
			if (ins.c == from) ins.c = to;
			var args = ins.args;
			if (args != null) for (i in 0...args.length) if (args[i] == from) args[i] = to;
		}
		for (b in fn.blocks) {
			if (b.termA == from) b.termA = to;
			if (b.termB == from) b.termB = to;
		}
		for (d in fn.deopts) {
			var vals = d.vals;
			for (i in 0...vals.length) if (vals[i] == from) vals[i] = to;
			if (d.fnValId == from) d.fnValId = to;
			if (d.ctorThisValId == from) d.ctorThisValId = to;
			if (d.virtObjs != null) {
				for (vo in d.virtObjs) {
					if (vo.ntValId == from) vo.ntValId = to;
					var fv = vo.fieldVals;
					for (k in 0...fv.length) if (fv[k] == from) fv[k] = to;
				}
			}
		}
	}

	// The value id stands for under subst (-1 or itself: none): its chain followed to the end, however
	// long (a run of single-input phis, one per pruned join, is as long as the function). A cycle (not
	// expected) stops after subst.length links.
	public static inline function resolveSubst(subst:Array<Int>, id:Int):Int {
		var cur = id, n = subst.length, steps = 0;
		if (cur < 0) cur = -1;
		else while (cur < n && subst[cur] >= 0 && subst[cur] != cur && steps < n) {
			cur = subst[cur];
			steps++;
		}
		return cur;
	}

	public static function replaceAll(fn:SsaFunc, subst:Array<Int>) {
		inline function r(id:Int):Int return resolveSubst(subst, id);
		for (ins in fn.insts) {
			if (ins.dead) continue;
			if (ins.a >= 0) ins.a = r(ins.a);
			if (ins.b >= 0) ins.b = r(ins.b);
			if (ins.c >= 0) ins.c = r(ins.c);
			if (ins.args != null) {
				for (i in 0...ins.args.length) ins.args[i] = r(ins.args[i]);
			}
		}
		for (b in fn.blocks) {
			if (b.termA >= 0) b.termA = r(b.termA);
			if (b.termB >= 0) b.termB = r(b.termB);
		}
		for (d in fn.deopts) {
			for (i in 0...d.vals.length) d.vals[i] = r(d.vals[i]);
			if (d.fnValId >= 0) d.fnValId = r(d.fnValId);
			if (d.ctorThisValId >= 0) d.ctorThisValId = r(d.ctorThisValId);
			if (d.virtObjs != null) {
				for (vo in d.virtObjs) {
					if (vo.ntValId >= 0) vo.ntValId = r(vo.ntValId);
					// A negative field is SsaSra's nested-object sentinel -(matId + 10): keep it.
					for (k in 0...vo.fieldVals.length) if (vo.fieldVals[k] >= 0) vo.fieldVals[k] = r(vo.fieldVals[k]);
				}
			}
		}
	}

	public static function refineTypes(fn:SsaFunc) {
		var changed = true;
		var iter = 0;
		while (changed && iter < 8) {
			changed = false;
			iter++;
			var n = fn.insts.length;
			var subst:Array<Int> = null; // made at the first substitution
			var anySubst = false;
			inline function substitute(from:Int, to:Int) {
				if (subst == null) subst = SsaArr.ints(n, -1);
				subst[from] = to;
			}

			// 1) Local peepholes: UNBOX(BOX(x)) -> x, TRUTHY(BOX_BOOL(x)) -> x, trivial PHI(x, x) -> x
			var pendBefore:Array<{blk:Int, ins:SsaInst, add:Array<SsaInst>}> = [];
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				for (phi in b.phis) {
					if (phi.dead) continue;
					var uniq = -1;
					var trivial = true;
					for (a in phi.args) {
						if (a == phi.id) continue;
						if (uniq < 0) uniq = a else if (uniq != a) { trivial = false; break; }
					}
					if (trivial && uniq >= 0) {
						substitute(phi.id, uniq);
						phi.dead = true;
						anySubst = true;
						changed = true;
					}
				}
				for (ins in b.insts) {
					if (ins.dead) continue;
					if (ins.op == SsaOp.UNBOX_I32 || ins.op == SsaOp.TO_I32_TRUNC) {
						var src = fn.insts[ins.a];
						if (src.op == SsaOp.BOX_I32) {
							substitute(ins.id, src.a);
							ins.dead = true; anySubst = true; changed = true;
						} else if (src.op == SsaOp.BOX_F64) {
							ins.op = ins.op == SsaOp.TO_I32_TRUNC ? SsaOp.F64_TO_I32_TRUNC : SsaOp.F64_TO_I32_EXACT;
							ins.a = src.a;
							changed = true;
						}
					} else if (ins.op == SsaOp.UNBOX_F64) {
						var src = fn.insts[ins.a];
						if (src.op == SsaOp.BOX_F64) {
							substitute(ins.id, src.a);
							ins.dead = true; anySubst = true; changed = true;
						} else if (src.op == SsaOp.BOX_I32) {
							ins.op = SsaOp.I32_TO_F64;
							ins.a = src.a;
							ins.deoptId = -1;
							changed = true;
						}
					} else if (ins.op == SsaOp.TRUTHY) {
						var src = fn.insts[ins.a];
						if (src.op == SsaOp.BOX_BOOL) {
							substitute(ins.id, src.a);
							ins.dead = true; anySubst = true; changed = true;
						} else if (src.rep == SsaRep.BOOL) {
							substitute(ins.id, src.id);
							ins.dead = true; anySubst = true; changed = true;
						} else if (src.op == SsaOp.CONST_VAL && constTruthy(src.imm64) >= 0) {
							ins.op = SsaOp.CONST_I32;
							ins.imm = constTruthy(src.imm64);
							ins.a = -1;
							ins.deoptId = -1;
							changed = true;
						} else if (src.op == SsaOp.GUARD_OBJ_SHAPE || src.op == SsaOp.GUARD_OBJ_SHAPES || src.op == SsaOp.GUARD_SLOT || src.op == SsaOp.GUARD_ARR
							|| src.op == SsaOp.ALLOC_CTOR_OBJ || src.op == SsaOp.NEW_OBJ_H || src.op == SsaOp.NEW_ARR_H || src.op == SsaOp.CLOSURE_H) {
							// an object
							ins.op = SsaOp.CONST_I32;
							ins.imm = 1;
							ins.a = -1;
							ins.deoptId = -1;
							changed = true;
						} else if (src.op == SsaOp.BOX_I32) {
							// x != 0
							var z = new SsaInst(fn.insts.length, SsaOp.CONST_I32, SsaRep.I32, bid);
							fn.insts.push(z);
							z.imm = 0;
							pendBefore.push({blk: bid, ins: ins, add: [z]});
							ins.op = SsaOp.CMP_I32;
							ins.imm = SsaCmp.NEQ;
							ins.a = src.a;
							ins.b = z.id;
							ins.deoptId = -1;
							changed = true;
						} else if (src.op == SsaOp.BOX_F64) {
							// |x| > 0: false for +-0 and NaN
							var z = new SsaInst(fn.insts.length, SsaOp.CONST_F64, SsaRep.F64, bid);
							fn.insts.push(z);
							z.imm64 = (0 : I64);
							var ab = new SsaInst(fn.insts.length, SsaOp.ABS_F64, SsaRep.F64, bid);
							fn.insts.push(ab);
							ab.a = src.a;
							pendBefore.push({blk: bid, ins: ins, add: [z, ab]});
							ins.op = SsaOp.CMP_F64;
							ins.imm = SsaCmp.GT;
							ins.a = ab.id;
							ins.b = z.id;
							ins.deoptId = -1;
							changed = true;
						}
					} else if (ins.op == SsaOp.MOV) {
						substitute(ins.id, ins.a);
						ins.dead = true; anySubst = true; changed = true;
					}
				}
			}
			for (pb in pendBefore) {
				var blk = fn.blocks[pb.blk];
				var at = blk.insts.indexOf(pb.ins);
				for (k in 0...pb.add.length) blk.insts.insert(at + k, pb.add[k]);
			}
			if (anySubst) replaceAll(fn, subst);

			// 2) Promote VAL Phis whose non-self inputs are all BOX_I32 -> I32 Phi, or all BOX_F64/BOX_I32 -> F64 Phi!
			// Track which VAL Phis are promoted in this round
			var promoted = false;
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				for (phi in b.phis) {
					if (phi.dead || phi.rep != SsaRep.VAL) continue;
					var allI32 = true;
					var allNum = true;
					var sawF64 = false;
					var hasNonSelf = false;
					var allBool = true, sawBoxBool = false;
					for (aid in phi.args) {
						if (aid == phi.id) continue;
						var src = fn.insts[aid];
						if (src.op == SsaOp.BOX_BOOL) sawBoxBool = true
						else if (src.op != SsaOp.CONST_VAL || (src.imm64 != Val.TRUE() && src.imm64 != Val.FALSE())) { allBool = false; break; }
					}
					if (allBool && sawBoxBool) {
						promoteBoolPhi(fn, b, phi);
						promoted = true;
						changed = true;
						continue;
					}
					for (aid in phi.args) {
						if (aid == phi.id) continue;
						hasNonSelf = true;
						var src = fn.insts[aid];
						if (src.op == SsaOp.BOX_I32) {
							// ok for both
						} else if (src.op == SsaOp.BOX_F64) {
							allI32 = false;
							sawF64 = true;
						} else {
							allI32 = false;
							allNum = false;
							break;
						}
					}
					if (!hasNonSelf || !allNum) continue;
					var newRep = allI32 ? SsaRep.I32 : (sawF64 ? SsaRep.F64 : SsaRep.VAL);
					if (newRep == SsaRep.VAL) continue;

					// Create a fresh unboxed PHI and replace the old VAL PHI with BOX(newPhi) at start of block!
					var uphi = new SsaInst(fn.insts.length, SsaOp.PHI, newRep, b.id);
					fn.insts.push(uphi);
					uphi.args = [];
					for (pi in 0...phi.args.length) {
						var aid = phi.args[pi];
						if (aid == phi.id) {
							uphi.args.push(uphi.id);
						} else {
							var src = fn.insts[aid];
							if (newRep == SsaRep.I32) {
								uphi.args.push(src.a);
							} else {
								if (src.op == SsaOp.BOX_F64) {
									uphi.args.push(src.a);
								} else {
									// BOX_I32 -> emit I32_TO_F64 at end of predecessor block!
									var predBlk = (b.id == 0 && b.preds.length + 1 == phi.args.length)
										? (pi == 0 ? b : fn.blocks[b.preds[pi - 1]])
										: fn.blocks[b.preds[pi]];
									var cv = new SsaInst(fn.insts.length, SsaOp.I32_TO_F64, SsaRep.F64, predBlk.id);
									fn.insts.push(cv);
									cv.a = src.a;
									predBlk.insts.push(cv);
									uphi.args.push(cv.id);
								}
							}
						}
					}
					b.phis.push(uphi);
					// Mutate old `phi` in-place into BOX_I32/BOX_F64(uphi) and move it to the top of b.insts!
					phi.op = newRep == SsaRep.I32 ? SsaOp.BOX_I32 : SsaOp.BOX_F64;
					phi.rep = SsaRep.VAL;
					phi.a = uphi.id;
					phi.args = null;
					b.insts.unshift(phi);
					promoted = true;
					changed = true;
				}
				if (promoted) {
					var cleanPhis:Array<SsaInst> = [];
					for (p0 in b.phis) if (p0.op == SsaOp.PHI) cleanPhis.push(p0);
					b.phis = cleanPhis;
				}
			}
		}
	}

	// ToBoolean of a constant: 1 or 0, or -1 for one this does not decide (a string, a double)
	static function constTruthy(v:I64):Int {
		if (Val.isInt(v)) return Val.asInt(v) != 0 ? 1 : 0;
		if (v == Val.TRUE()) return 1;
		if (v == Val.FALSE() || v == Val.UNDEF() || v == Val.NULL()) return 0;
		var t = Val.tagOf(v);
		return t >= Val.T_FN && t <= Val.T_OBJ ? 1 : -1;
	}

	// VAL phi of BOX_BOOL / true / false inputs -> BOX_BOOL(BOOL phi), so TRUTHY of it folds
	static function promoteBoolPhi(fn:SsaFunc, b:SsaBlock, phi:SsaInst) {
		var uphi = new SsaInst(fn.insts.length, SsaOp.PHI, SsaRep.BOOL, b.id);
		fn.insts.push(uphi);
		uphi.args = [];
		for (pi in 0...phi.args.length) {
			var aid = phi.args[pi];
			if (aid == phi.id) { uphi.args.push(uphi.id); continue; }
			var src = fn.insts[aid];
			if (src.op == SsaOp.BOX_BOOL) { uphi.args.push(src.a); continue; }
			var predBlk = (b.id == 0 && b.preds.length + 1 == phi.args.length)
				? (pi == 0 ? b : fn.blocks[b.preds[pi - 1]])
				: fn.blocks[b.preds[pi]];
			var c = new SsaInst(fn.insts.length, SsaOp.CONST_I32, SsaRep.BOOL, predBlk.id);
			fn.insts.push(c);
			c.imm = src.imm64 == Val.TRUE() ? 1 : 0;
			predBlk.insts.push(c);
			uphi.args.push(c.id);
		}
		b.phis.push(uphi);
		phi.op = SsaOp.BOX_BOOL;
		phi.rep = SsaRep.VAL;
		phi.a = uphi.id;
		phi.args = null;
		b.insts.unshift(phi);
	}

	static function unwrapDeoptVal(fn:SsaFunc, id:Int):Int {
		var cur = id;
		var hops = 0;
		while (cur >= 0 && hops < 8) {
			var ins = fn.insts[cur];
			if ((ins.op == SsaOp.BOX_I32 || ins.op == SsaOp.BOX_F64 || ins.op == SsaOp.BOX_BOOL || ins.op == SsaOp.MOV) && ins.a >= 0) {
				cur = ins.a;
				hops++;
				continue;
			}
			break;
		}
		return cur;
	}

	public static function unwrapDeoptBoxes(fn:SsaFunc) {
		for (d in fn.deopts) {
			for (i in 0...d.vals.length) {
				if (d.vals[i] >= 0) d.vals[i] = unwrapDeoptVal(fn, d.vals[i]);
			}
			if (d.fnValId >= 0) d.fnValId = unwrapDeoptVal(fn, d.fnValId);
			if (d.ctorThisValId >= 0) d.ctorThisValId = unwrapDeoptVal(fn, d.ctorThisValId);
			if (d.virtObjs != null) {
				for (vo in d.virtObjs) {
					if (vo.ntValId >= 0) vo.ntValId = unwrapDeoptVal(fn, vo.ntValId);
					for (k in 0...vo.fieldVals.length) {
						if (vo.fieldVals[k] >= 0) vo.fieldVals[k] = unwrapDeoptVal(fn, vo.fieldVals[k]);
					}
				}
			}
		}
	}

	public static function dce(fn:SsaFunc) {
		var n = fn.insts.length;
		var used = SsaArr.bools(n);
		var work:Array<Int> = [];
		function mark(id:Int) {
			if (id >= 0 && !used[id] && !fn.insts[id].dead) {
				used[id] = true;
				work.push(id);
			}
		}
		function markDeoptVal(id:Int) {
			if (id >= 0 && !SsaOp.isRematConst(fn.insts[id].op)) mark(id);
		}
		// Mark all side-effecting instructions, terminators, and reachable deopt snapshots (including parent chains!)
		for (d in fn.deopts) d.used = false;
		function markDeopt(did:Int) {
			var cur = did;
			while (cur >= 0) {
				var d = fn.deopts[cur];
				if (d.used) break;
				d.used = true;
				for (dv in d.vals) markDeoptVal(dv);
				if (d.fnValId >= 0) markDeoptVal(d.fnValId);
				if (d.ctorThisValId >= 0) markDeoptVal(d.ctorThisValId);
				if (d.virtObjs != null) {
					for (vo in d.virtObjs) {
						if (vo.ntValId >= 0) markDeoptVal(vo.ntValId);
						for (fv in vo.fieldVals) markDeoptVal(fv);
					}
				}
				cur = d.parentDeoptId;
			}
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (SsaOp.hasSideEffect(ins.op) && !(ins.op == SsaOp.LOAD_GLOB && ins.imm2 == 1)) {
					mark(ins.id);
					markDeopt(ins.deoptId);
					markDeopt(SsaOp.excDeoptOf(ins));
				}
			}
			if (b.termA >= 0) mark(b.termA);
			if (b.termB >= 0) mark(b.termB);
			markDeopt(b.termDeopt);
		}
		var wi = 0;
		while (wi < work.length) {
			var ins = fn.insts[work[wi++]];
			markDeopt(ins.deoptId);
			mark(ins.a);
			mark(ins.b);
			mark(ins.c);
			if (ins.args != null) for (a in ins.args) mark(a);
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var keepPhis:Array<SsaInst> = [];
			for (p0 in b.phis) {
				if (used[p0.id]) keepPhis.push(p0) else p0.dead = true;
			}
			b.phis = keepPhis;
			var keepIns:Array<SsaInst> = [];
			for (ins in b.insts) {
				if (used[ins.id]) keepIns.push(ins) else ins.dead = true;
			}
			b.insts = keepIns;
		}
	}
}

// Single-pass Linear-Scan Register Allocator over RPO SSA blocks (shared by ARM64 & x64!).
// Cold deopt blocks are NOT in RPO so exit spills never stretch hot intervals!
@:hxmc.unsafe(gc)
class SsaRegAlloc {
	public static inline var LOC_REMAT = -0x40000000;

	// twoAddress (x86-64): an op whose operand dies at it may take that operand's register
	// for its result, which a two-operand ISA otherwise copies first (see coalesceSrc).
	// paramReg (optional): the caller-saved register a PARAM arrives in (fast entry), else -1: taken
	// when free and the parameter is not live across a call.
	public static function run(fn:SsaFunc, calleeGprs:Array<Int>, callerGprs:Array<Int>, calleeFprs:Array<Int>, callerFprs:Array<Int>,
			twoAddress:Bool = false, paramReg:Int->Int = null) {
		var nv = fn.insts.length;
		var start = SsaArr.ints(nv, 0x3FFFFFFF);
		var end   = SsaArr.ints(nv, -1);
		var weight = SsaArr.ints(nv, 0);
		var maxDepth = SsaArr.ints(nv, 0);
		var hotDepth = SsaArr.ints(nv, -1);
		var callPositions:Array<Int> = [];
		var callDepths:Array<Int> = [];
		var callInsts:Array<SsaInst> = [];

		// 0. Natural loops (blocks that reach a latch without passing its header) give each
		// block's loop depth for loop-weighted spill priority, and each loop's extent. RPO
		// does not keep a loop's blocks contiguous (an exit can sit between header and latch,
		// a body block after the latch), so an RPO index range is neither.
		var nblk = fn.blocks.length;
		var loopDepth = SsaArr.ints(nblk, 0);
		var loopHeaders:Array<Int> = [];
		var loopMembers:Array<Array<Int>> = [];
		var latches:Map<Int, Array<Int>> = new Map();
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (s in b.succs) {
				var sb = fn.blocks[s];
				if (sb.rpoIdx >= 0 && sb.rpoIdx <= b.rpoIdx) {
					if (!latches.exists(s)) { latches.set(s, []); loopHeaders.push(s); }
					latches.get(s).push(bid);
				}
			}
		}
		var inLoop = SsaArr.ints(nblk, -1);
		for (li in 0...loopHeaders.length) {
			var h = loopHeaders[li];
			var members = [h];
			inLoop[h] = li;
			var stack = latches.get(h).copy();
			while (stack.length > 0) {
				var x = stack.pop();
				if (inLoop[x] == li || fn.blocks[x].rpoIdx < 0) continue;
				inLoop[x] = li;
				members.push(x);
				for (pb in fn.blocks[x].preds) stack.push(pb);
			}
			for (m in members) loopDepth[m]++;
			loopMembers.push(members);
		}

		// 1. Assign linear positions in RPO order
		var pos = 0;
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var d = loopDepth[bid];
			var bw = 1 << ((d > 4 ? 4 : d) * 3); // 1, 8, 64, 512, 4096
			b.startPos = pos;
			if (b.phis.length > 0) {
				for (phi in b.phis) {
					start[phi.id] = pos;
					if (end[phi.id] < pos) end[phi.id] = pos;
					if (maxDepth[phi.id] < d) maxDepth[phi.id] = d;
					if (hotDepth[phi.id] < d) hotDepth[phi.id] = d;
					weight[phi.id] += bw;
				}
				pos += 2;
			}
			for (ins in b.insts) {
				var p = pos;
				if (SsaOp.hasResult(ins.op)) {
					if (start[ins.id] > p) start[ins.id] = p;
					if (end[ins.id] < p) end[ins.id] = p;
					if (maxDepth[ins.id] < d) maxDepth[ins.id] = d;
					weight[ins.id] += bw; // spilled, its definition is a store
				}
				inline function useAt(vid:Int, up:Int) {
					if (vid >= 0) {
						if (start[vid] > up) start[vid] = up;
						if (end[vid] < up) end[vid] = up;
						if (maxDepth[vid] < d) maxDepth[vid] = d;
						if (hotDepth[vid] < d) hotDepth[vid] = d;
						weight[vid] += bw;
					}
				}
				useAt(ins.a, p);
				useAt(ins.b, p);
				useAt(ins.c, p);
				if (ins.args != null) for (a in ins.args) useAt(a, p);
				// Deopt snapshot at `p` keeps its non-rematerializable values live up to `p`, with weight 0!
				inline function useDeoptAt(vid:Int, up:Int) {
					if (vid >= 0 && !SsaOp.isRematConst(fn.insts[vid].op)) {
						if (start[vid] > up) start[vid] = up;
						if (end[vid] < up) end[vid] = up;
					}
				}
				var curD = ins.deoptId;
				while (curD >= 0) {
					var d = fn.deopts[curD];
					for (dv in d.vals) useDeoptAt(dv, p);
					if (d.fnValId >= 0) useDeoptAt(d.fnValId, p);
					if (d.ctorThisValId >= 0) useDeoptAt(d.ctorThisValId, p);
					if (d.virtObjs != null) {
						for (vo in d.virtObjs) {
							if (vo.ntValId >= 0) useDeoptAt(vo.ntValId, p);
							for (fv in vo.fieldVals) useDeoptAt(fv, p);
						}
					}
					curD = d.parentDeoptId;
				}
				// An exception's snapshot is read after the call returns, its values must outlive it
				var exD = SsaOp.excDeoptOf(ins);
				if (exD >= 0) for (dv in fn.deopts[exD].vals) useDeoptAt(dv, p + 1);
				if (SsaOp.clobbersCallerRegsInst(fn, ins)) {
					callPositions.push(p);
					callDepths.push(d);
					callInsts.push(ins);
				}
				pos += 2;
			}
			// Terminator uses
			var tp = pos;
			if (b.termA >= 0) { if (end[b.termA] < tp) end[b.termA] = tp; if (maxDepth[b.termA] < d) maxDepth[b.termA] = d; if (hotDepth[b.termA] < d) hotDepth[b.termA] = d; weight[b.termA] += bw; }
			if (b.termB >= 0) { if (end[b.termB] < tp) end[b.termB] = tp; if (maxDepth[b.termB] < d) maxDepth[b.termB] = d; if (hotDepth[b.termB] < d) hotDepth[b.termB] = d; weight[b.termB] += bw; }
			inline function useDeoptEnd(vid:Int) {
				if (vid >= 0 && !SsaOp.isRematConst(fn.insts[vid].op) && end[vid] < tp) end[vid] = tp;
			}
			var curTd = b.termDeopt;
			while (curTd >= 0) {
				var d = fn.deopts[curTd];
				for (dv in d.vals) useDeoptEnd(dv);
				if (d.fnValId >= 0) useDeoptEnd(d.fnValId);
				if (d.ctorThisValId >= 0) useDeoptEnd(d.ctorThisValId);
				if (d.virtObjs != null) {
					for (vo in d.virtObjs) {
						if (vo.ntValId >= 0) useDeoptEnd(vo.ntValId);
						for (fv in vo.fieldVals) useDeoptEnd(fv);
					}
				}
				curTd = d.parentDeoptId;
			}
			// Phi inputs live until end of predecessor block
			for (s in b.succs) {
				var sb = fn.blocks[s];
				var pi = sb.preds.indexOf(bid);
				if (pi >= 0) {
					var off = (s == 0 && sb.phis.length > 0 && sb.phis[0].args.length == sb.preds.length + 1) ? 1 : 0;
					for (phi in sb.phis) {
						var src = phi.args[off + pi];
						if (src >= 0) { if (end[src] < tp) end[src] = tp; if (maxDepth[src] < d) maxDepth[src] = d; if (hotDepth[src] < d) hotDepth[src] = d; weight[src] += bw; }
					}
				}
			}
			pos += 2;
			b.endPos = pos;
		}

		// 2. Extend intervals live across a loop header (defined before it) over the whole
		// loop, every member block included. Twice, so nested loops propagate. The header's
		// own phis start at the header and are not extended: what crosses the back edge is
		// their argument (used at the latch), so a phi may share a register with its update.
		for (_ in 0...2) {
			for (li in 0...loopHeaders.length) {
				var loopStart = fn.blocks[loopHeaders[li]].startPos;
				var loopEnd = loopStart;
				for (m in loopMembers[li]) if (fn.blocks[m].endPos > loopEnd) loopEnd = fn.blocks[m].endPos;
				for (v in 0...nv) {
					if (end[v] >= loopStart && start[v] < loopStart && end[v] < loopEnd) end[v] = loopEnd;
				}
			}
		}

		// 3. Identify intervals that cross a call site, and record max call loop-depth crossed!
		var crossesCall = SsaArr.bools(nv);
		var maxCallDepth = SsaArr.ints(nv, -1);
		if (callPositions.length > 0) {
			for (v in 0...nv) {
				if (end[v] < start[v]) continue;
				var s = start[v], e = end[v];
				var isVCall = fn.insts[v].op == SsaOp.CALL_IC || SsaOp.clobbersCallerRegsInst(fn, fn.insts[v]);
				for (ci in 0...callPositions.length) {
					var cp = callPositions[ci];
					if ((cp > s && cp < e) || (cp == s && !isVCall && e > cp)) {
						crossesCall[v] = true;
						if (callDepths[ci] > maxCallDepth[v]) maxCallDepth[v] = callDepths[ci];
					}
				}
			}
		}

		// 4. Separate GPR and FPR intervals and run Linear-Scan!
		fn.loc = SsaArr.ints(nv, -1);
		fn.spillCount = 0;
		var usedCalleeG:Map<Int, Bool> = new Map();
		var usedCalleeF:Map<Int, Bool> = new Map();

		var isFprPool = false;

		// Whether value `x` is read by instruction `ins`'s deopt snapshot (frames included).
		function inSnapshot(ins:SsaInst, x:Int):Bool {
			var di = ins.deoptId;
			while (di >= 0) {
				var d = fn.deopts[di];
				if (d.vals.indexOf(x) >= 0 || d.fnValId == x || d.ctorThisValId == x) return true;
				if (d.virtObjs != null) for (vo in d.virtObjs) if (vo.ntValId == x || vo.fieldVals.indexOf(x) >= 0) return true;
				di = d.parentDeoptId;
			}
			var exD = SsaOp.excDeoptOf(ins);
			return exD >= 0 && fn.deopts[exD].vals.indexOf(x) >= 0;
		}

		// The operand of v's instruction whose register v may take (-1: none): one whose last
		// use is that instruction, of an op the x64 emitter computes in place (it reads every
		// other operand first, or b from its own register). An op that can deopt after writing
		// its result only takes an operand its deopt snapshot does not read, except an int add or
		// subtract of two different values: the emitter undoes it before deopting on overflow.
		// Commutative ops may take b's register instead.
		function coalesceSrc(v:Int, active:Array<Int>):Int {
			var ins = fn.insts[v];
			var s = start[v];
			var commutative = false, deoptsAfter = false;
			var undoable = (ins.op == SsaOp.ADD_I32_OVF || ins.op == SsaOp.SUB_I32_OVF) && ins.a != ins.b;
			switch ins.op {
				case SsaOp.ADD_I32 | SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32 | SsaOp.MUL_I32 | SsaOp.ADD_F64 | SsaOp.MUL_F64:
					commutative = true;
				case SsaOp.SUB_I32 | SsaOp.SHL_I32 | SsaOp.SAR_I32 | SsaOp.BNOT_I32 | SsaOp.BOX_I32 | SsaOp.UNBOX_I32 | SsaOp.TO_I32_TRUNC
					| SsaOp.LOAD_SLOT | SsaOp.LOAD_ARR_LEN | SsaOp.LOAD_ARR_DATA | SsaOp.SUB_F64 | SsaOp.DIV_F64 | SsaOp.SQRT_F64
					| SsaOp.MIN_I32 | SsaOp.MAX_I32:
				case SsaOp.ADD_I32_OVF | SsaOp.MUL_I32_OVF:
					commutative = true;
					deoptsAfter = true;
				case SsaOp.SUB_I32_OVF | SsaOp.NEG_I32_OVF | SsaOp.GUARD_OBJ_SHAPE | SsaOp.GUARD_OBJ_SHAPES | SsaOp.GUARD_ARR:
					deoptsAfter = true;
				case _:
					return -1;
			}
			inline function ok(x:Int):Bool {
				return x >= 0 && end[x] == s && fn.loc[x] >= 0 && (fn.insts[x].rep == SsaRep.F64) == isFprPool
					&& active.indexOf(x) >= 0 && !(deoptsAfter && !undoable && inSnapshot(ins, x));
			}
			if (ok(ins.a)) return ins.a;
			if (commutative && ins.b != ins.a && ok(ins.b)) return ins.b;
			return -1;
		}

		function allocPool(isFpr:Bool, callee:Array<Int>, caller:Array<Int>, usedCallee:Map<Int, Bool>) {
			isFprPool = isFpr;
			var order:Array<Int> = [];
			for (v in 0...nv) {
				if (fn.insts[v].dead || end[v] < start[v] || !SsaOp.hasResult(fn.insts[v].op)) continue;
				if (SsaOp.isRematConst(fn.insts[v].op)) {
					fn.loc[v] = LOC_REMAT;
					continue;
				}
				var vf = fn.insts[v].rep == SsaRep.F64;
				if (vf == isFpr) order.push(v);
			}
			order.sort((a, b) -> start[a] != start[b] ? start[a] - start[b] : end[a] - end[b]);

			var active:Array<Int> = []; // active valIds holding a physical register
			var freeCaller = caller.copy();
			var freeCallee = callee.copy();

			for (v in order) {
				var s = start[v];
				// Expire ended intervals strictly before s (never alias an operand or deopt-used value at s!)
				var kept = 0; // in place, in order
				for (i in 0...active.length) {
					var av = active[i];
					if (end[av] < s) {
						var r = fn.loc[av];
						if (callee.indexOf(r) >= 0) freeCallee.push(r) else freeCaller.push(r);
					} else {
						active[kept++] = av;
					}
				}
				if (kept < active.length) active.resize(kept);

				var chosen = -1;
				var canUseCallerAroundOuterCall = crossesCall[v] && hotDepth[v] > maxCallDepth[v];
				if (twoAddress) {
					var cs = coalesceSrc(v, active);
					if (cs >= 0) {
						var r = fn.loc[cs];
						if (!crossesCall[v] || callee.indexOf(r) >= 0 || canUseCallerAroundOuterCall) {
							active.remove(cs);
							fn.loc[v] = r;
							active.push(v);
							continue;
						}
					}
				}
				var hint = paramReg != null && !isFpr && !crossesCall[v] && fn.insts[v].op == SsaOp.PARAM ? paramReg(fn.insts[v].imm) : -1;
				if (hint >= 0 && freeCaller.indexOf(hint) >= 0) {
					freeCaller.remove(hint);
					chosen = hint;
				} else if (!crossesCall[v] && freeCaller.length > 0) {
					chosen = freeCaller.pop();
				} else if (freeCallee.length > 0) {
					chosen = freeCallee.pop();
					usedCallee.set(chosen, true);
				} else if (canUseCallerAroundOuterCall && freeCaller.length > 0) {
					chosen = freeCaller.pop();
				}

				if (chosen >= 0) {
					fn.loc[v] = chosen;
					active.push(v);
				} else {
					// Spill whichever of v and the eligible active intervals costs least per
					// position it frees: loop-weighted defs and uses (8^depth each; deopt-only uses
					// weigh 0) over the interval's length, then the furthest-ending.
					inline function density(x:Int):Float return weight[x] / (end[x] - start[x] + 2.0);
					var bestIdx = -1;
					var bestW = density(v);
					var bestEnd = end[v];
					for (i in 0...active.length) {
						var av = active[i];
						var r = fn.loc[av];
						if (crossesCall[v] && !canUseCallerAroundOuterCall && callee.indexOf(r) < 0) continue;
						var aw = density(av);
						if (aw < bestW || (aw == bestW && end[av] > bestEnd)) {
							bestW = aw;
							bestEnd = end[av];
							bestIdx = i;
						}
					}
					if (bestIdx >= 0) {
						var victim = active[bestIdx];
						var r = fn.loc[victim];
						fn.loc[victim] = -2;
						fn.loc[v] = r;
						active[bestIdx] = v;
					} else {
						fn.loc[v] = -2;
					}
				}
			}
		}

		allocPool(false, calleeGprs, callerGprs, usedCalleeG);
		allocPool(true, calleeFprs, callerFprs, usedCalleeF);

		// 4b. Assign reusable spill slots by non-overlapping live intervals (strict `<` avoids aliasing!)
		// Extend PHI spill ranges to cover all predecessor copy points (pred.endPos - 2 .. pred.endPos)!
		var spillStart = start.copy();
		var spillEnd = end.copy();
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			if (b.phis.length == 0) continue;
			var minP = b.startPos;
			var maxP = b.startPos;
			for (pid in b.preds) {
				var pe = fn.blocks[pid].endPos;
				if (pe - 2 < minP) minP = pe - 2;
				if (pe > maxP) maxP = pe;
			}
			for (phi in b.phis) {
				if (phi.dead) continue;
				if (minP < spillStart[phi.id]) spillStart[phi.id] = minP;
				if (maxP > spillEnd[phi.id]) spillEnd[phi.id] = maxP;
			}
		}
		var spillSlotEnd:Array<Int> = [];
		function allocSpillSlot(s:Int, e:Int):Int {
			for (k in 0...spillSlotEnd.length) {
				if (spillSlotEnd[k] < s) {
					spillSlotEnd[k] = e;
					return k;
				}
			}
			var k = spillSlotEnd.length;
			spillSlotEnd.push(e);
			return k;
		}
		var slotVals:Array<Int> = [];
		var isCsVal = SsaArr.bools(nv);
		for (v in 0...nv) {
			if (fn.loc[v] == -2) {
				slotVals.push(v);
			} else if (callPositions.length > 0 && crossesCall[v] && fn.loc[v] >= 0) {
				var r = fn.loc[v];
				var isFpr = fn.insts[v].rep == SsaRep.F64;
				var isCaller = isFpr ? callerFprs.indexOf(r) >= 0 : callerGprs.indexOf(r) >= 0;
				if (isCaller) {
					isCsVal[v] = true;
					slotVals.push(v);
				}
			}
		}
		slotVals.sort((a, b) -> spillStart[a] != spillStart[b] ? spillStart[a] - spillStart[b] : spillEnd[a] - spillEnd[b]);
		for (v in slotVals) {
			var slot = allocSpillSlot(spillStart[v], spillEnd[v]);
			if (!isCsVal[v]) {
				fn.loc[v] = -(slot + 1);
			} else {
				var r = fn.loc[v];
				var isFpr = fn.insts[v].rep == SsaRep.F64;
				var entry = (slot << 8) | (isFpr ? 0x80 : 0) | (r & 0x7F);
				var s = start[v], e = end[v];
				var isVCall = fn.insts[v].op == SsaOp.CALL_IC || SsaOp.clobbersCallerRegsInst(fn, fn.insts[v]);
				for (ci in 0...callPositions.length) {
					var cp = callPositions[ci];
					if ((cp > s && cp < e) || (cp == s && !isVCall && e > cp)) {
						var cins = callInsts[ci];
						if (cins.callSaves == null) cins.callSaves = [];
						cins.callSaves.push(entry);
					}
				}
			}
		}
		fn.spillCount = spillSlotEnd.length;

		fn.usedCalleeGprs = [for (r in calleeGprs) if (usedCalleeG.exists(r)) r];
		fn.usedCalleeFprs = [for (r in calleeFprs) if (usedCalleeF.exists(r)) r];
	}
}
