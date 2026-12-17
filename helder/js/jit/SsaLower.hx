package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.Deopt;
import helder.js.jit.Masm;
import helder.js.jit.SsaIr;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// The code generator of this build's processor, named by hxmc.arch. Builds for no processor or one
// without a JIT (wasm32) type both backends but run neither; SsaA64 lowers on its own there.
#if (hxmc.arch == "arm64")
typedef SsaGen = SsaA64;
#else
typedef SsaGen = SsaX64;
#end

// this or an argument of a call (SsaLower.setFastArgs, stdCall): a value, a register, or undefined
enum CallArg {
	Value(id:Int);
	InReg(r:Int);
	Undef;
}

// SSA ops lowered once for both processors, through the same-named operations of SsaGen: the
// MacroAssembler it extends (Masm, JsMasm: registers, untagging, compare-and-branch) and its own over
// SSA values (where a value lives, deopts), which inline into each backend.
// Each backend's emitInst offers an instruction here first; false leaves it to the backend.
@:hxmc.unsafe(gc)
class SsaLower {
	public static function emit(g:SsaGen, ins:SsaInst):Bool {
		switch ins.op {
			case SsaOp.GUARD_OBJ_SHAPE: guardObjShape(g, ins);
			case SsaOp.GUARD_OBJ_SHAPES: guardObjShapes(g, ins);
			case SsaOp.GUARD_ARR: guardArr(g, ins);
			case SsaOp.GUARD_FN_PID: guardFnPid(g, ins);
			case SsaOp.GUARD_FN_PLAIN: guardFnPlain(g, ins);
			case SsaOp.GUARD_FN_PROPS_SHAPE: guardFnPropsShape(g, ins);
			case SsaOp.LOAD_FN_PROTO: loadFnProto(g, ins);
			case SsaOp.GUARD_CTOR_PROTO: guardCtorProto(g, ins);
			case SsaOp.GUARD_CTOR_SHAPE: guardCtorShape(g, ins);
			case SsaOp.GUARD_PROTO_OBJ: guardProtoObj(g, ins);
			case SsaOp.GUARD_ARR_PLAIN: guardArrPlain(g, ins);
			case SsaOp.GUARD_STR: g.branchTag(NE, g.useReg(ins.a, Masm.scratchOp0), 3, g.deoptLabel(ins));
			case SsaOp.GUARD_NUM: g.unboxDouble(Masm.scratchF0, g.useReg(ins.a, Masm.scratchOp0), g.deoptLabel(ins));
			case SsaOp.GUARD_EPOCH: guardEpoch(g, ins);
			case SsaOp.GUARD_DEPS: g.branchInvalid(g.deoptLabel(ins));
			case SsaOp.GUARD_SLOT: guardSlot(g, ins);
			case SsaOp.GUARD_BOUNDS: guardBounds(g, ins);
			case SsaOp.GUARD_RANGE: guardRange(g, ins);
			case SsaOp.CONST_I32: constI32(g, ins);
			case SsaOp.CONST_F64: constF64(g, ins);
			case SsaOp.ADD_I32: int32(g, ins, ADD);
			case SsaOp.SUB_I32: int32(g, ins, SUB);
			case SsaOp.MUL_I32: int32(g, ins, MUL);
			case SsaOp.BAND_I32: int32(g, ins, AND);
			case SsaOp.BOR_I32: int32(g, ins, OR);
			case SsaOp.BXOR_I32: int32(g, ins, XOR);
			case SsaOp.SHL_I32: int32(g, ins, SHL);
			case SsaOp.SAR_I32: int32(g, ins, SAR);
			case SsaOp.USHR_I32: int32(g, ins, SHR);
			case SsaOp.ADD_I32_OVF: int32Ovf(g, ins, ADD);
			case SsaOp.SUB_I32_OVF: int32Ovf(g, ins, SUB);
			case SsaOp.MUL_I32_OVF: mulI32Ovf(g, ins);
			case SsaOp.NEG_I32_OVF: negI32Ovf(g, ins);
			case SsaOp.BNOT_I32: bnotI32(g, ins);
			case SsaOp.DIV_I32: divI32(g, ins);
			case SsaOp.MOD_I32_POS: modI32Pos(g, ins);
			case SsaOp.MOD_U32: modU32(g, ins);
			case SsaOp.MIN_I32 | SsaOp.MAX_I32: minMaxI32(g, ins);
			case SsaOp.CMP_I32: cmpI32(g, ins);
			case SsaOp.ADD_F64: f64(g, ins, FADD);
			case SsaOp.SUB_F64: f64(g, ins, FSUB);
			case SsaOp.MUL_F64: f64(g, ins, FMUL);
			case SsaOp.DIV_F64: f64(g, ins, FDIV);
			case SsaOp.POW_F64 | SsaOp.MOD_F64: f64Helper(g, ins);
			case SsaOp.NEG_F64 | SsaOp.ABS_F64 | SsaOp.SQRT_F64 | SsaOp.FLOOR_F64: f64Unary(g, ins);
			case SsaOp.MIN_F64 | SsaOp.MAX_F64: minMaxF64(g, ins);
			case SsaOp.CMP_F64: cmpF64(g, ins);
			case SsaOp.I32_TO_F64: i32ToF64(g, ins);
			case SsaOp.F64_TO_I32_TRUNC: f64ToI32Trunc(g, ins);
			case SsaOp.F64_TO_I32_EXACT: f64ToI32Exact(g, ins);
			case SsaOp.TO_I32_TRUNC: toI32Trunc(g, ins);
			case SsaOp.CONST_VAL: constVal(g, ins);
			case SsaOp.UNBOX_I32: unboxI32(g, ins);
			case SsaOp.UNBOX_F64: unboxF64(g, ins);
			case SsaOp.BOX_I32: boxI32(g, ins);
			case SsaOp.BOX_F64: boxF64(g, ins);
			case SsaOp.BOX_BOOL: boxBool(g, ins);
			case SsaOp.CMP_VAL_EQ if (g.identityConstOf(ins.a) || g.identityConstOf(ins.b)): cmpValEqConst(g, ins);
			case SsaOp.IS_NULLISH: isNullish(g, ins);
			case SsaOp.IS_UNDEF | SsaOp.IS_NULL: isUndefOrNull(g, ins);
			case SsaOp.LNOT_BOOL: lnotBool(g, ins);
			case SsaOp.BIN_VAL_HELPER: binValHelper(g, ins);
			case SsaOp.UNARY_VAL_HELPER: unaryValHelper(g, ins);
			case SsaOp.INSTANCEOF_FAST: instanceofFast(g, ins);
			case SsaOp.SELECT: select(g, ins);
			case SsaOp.USHR_VAL: ushrVal(g, ins);
			case SsaOp.TRUTHY: truthy(g, ins);
			case SsaOp.CMP_VAL_EQ: cmpValEq(g, ins);
			case SsaOp.REL_CMP_H: relCmpH(g, ins);
			case SsaOp.LOOSE_EQ_H: looseEqH(g, ins);
			case SsaOp.LOAD_ARR_LEN: loadArrLen(g, ins);
			case SsaOp.LOAD_ARR_DATA: loadArrData(g, ins);
			case SsaOp.LOAD_ARR_I32: loadArrI32(g, ins);
			case SsaOp.LOAD_ARR_I32_HOLEY: loadArrI32Holey(g, ins);
			case SsaOp.LOAD_ARR_F64: loadArrF64(g, ins);
			case SsaOp.LOAD_ARR_HOLEY_DBL: loadArrHoleyDbl(g, ins);
			case SsaOp.LOAD_ARR_VAL | SsaOp.LOAD_ARR_HOLEY: loadArrVal(g, ins);
			case SsaOp.LOAD_ARR_INT_HOLEY: loadArrIntHoley(g, ins);
			case SsaOp.LOAD_ARR_INT_HOLEY_I32: loadArrIntHoleyI32(g, ins);
			case SsaOp.STORE_ARR_I32: storeArrI32(g, ins);
			case SsaOp.STORE_ARR_I32_HOLEY: storeArrI32Holey(g, ins);
			case SsaOp.STORE_ARR_F64: storeArrF64(g, ins);
			case SsaOp.STORE_ARR_VAL: storeArrVal(g, ins);
			case SsaOp.STORE_ARR_INT_HOLEY: storeArrIntHoley(g, ins);
			case SsaOp.ARR_PUSH_FAST: arrPushFast(g, ins);
			case SsaOp.ARR_POP_FAST: arrPopFast(g, ins);
			case SsaOp.STR_CHARCODEAT: strCharCodeAt(g, ins);
			case SsaOp.STR_CHARAT: strCharAt(g, ins);
			case SsaOp.STR_FROM_CC: strFromCharCode(g, ins);
			case SsaOp.STR_ADD_INT: strAddInt(g, ins);
			case SsaOp.STR_ADD_STR: strAddStr(g, ins);
			case SsaOp.STR_ADD3: strAdd3(g, ins);
			case SsaOp.RX_EXEC_FAST: callValHelper(g, ins, JitA64.H_RX_EXEC, false);
			case SsaOp.STR_REPLACE_FAST: callValHelper(g, ins, JitA64.H_STR_REPLACE, true);
			case SsaOp.LOAD_SLOT: loadSlot(g, ins);
			case SsaOp.STORE_SLOT: storeSlot(g, ins);
			case SsaOp.LOAD_GLOB: loadGlob(g, ins);
			case SsaOp.STORE_GLOB: storeGlob(g, ins);
			case SsaOp.LOAD_UPVAL: loadUpval(g, ins);
			case SsaOp.STORE_UPVAL: storeUpval(g, ins);
			case SsaOp.NEW_CELL_H: newCell(g, ins);
			case SsaOp.LOAD_CELL: loadCell(g, ins);
			case SsaOp.STORE_CELL: storeCell(g, ins);
			case SsaOp.VIRTUAL_ARGS: virtualArgs(g, ins);
			case SsaOp.ARGS_LEN: argsLen(g, ins);
			case SsaOp.ARGS_GET: argsGet(g, ins);
			case SsaOp.NEW_OBJ_H: newObj(g, ins);
			case SsaOp.NEW_ARR_H: newArr(g, ins);
			case SsaOp.ALLOC_CTOR_OBJ: allocCtorObj(g, ins);
			case SsaOp.CTOR_RET_SEL: ctorRetSel(g, ins);
			case SsaOp.CLOSURE_H: closure(g, ins);
			case SsaOp.CALL_IC: callIc(g, ins);
			case SsaOp.CALL_NEW_IC: callNewIc(g, ins);
			case SsaOp.GET_PROP_POLY: getPropPoly(g, ins);
			case SsaOp.GET_PROP_IC: getPropIc(g, ins);
			case SsaOp.SET_PROP_IC: setPropIc(g, ins);
			case SsaOp.GET_ELEM_IC: getElemIc(g, ins);
			case SsaOp.SET_ELEM_IC: setElemIc(g, ins);
			case SsaOp.GET_LEN_IC: getLenIc(g, ins);
			case SsaOp.PARAM: param(g, ins);
			default: return false;
		}
		return true;
	}

	// The object in a, untagged, if its shape is imm (imm2 == 1: a fresh object of that shape, untag only)
	static inline function guardObjShape(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		if (ins.imm2 == 1) {
			g.untagKnown(d, s, 4);
		} else {
			var deopt = g.deoptLabel(ins);
			g.untagChecked(d, s, 4, deopt);
			g.branch32(NE, d, Val.OBJ_SHAPE_ID, ins.imm, deopt);
		}
		g.putGpr(ins.id, d);
	}

	// The object in a, untagged, if its shape is one of sids. Leaves the shape id in scratchVal, where
	// a BRANCH_OBJ_SHAPE right after reads it (emitTerm's shapeInScratch).
	static inline function guardObjShapes(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 4, deopt);
		var sid = Masm.scratchVal;
		g.load32(sid, d, Val.OBJ_SHAPE_ID);
		var ok = g.newLabel();
		var last = ins.sids.length - 1;
		for (i in 0...ins.sids.length) {
			if (i < last) g.branch32RI(EQ, sid, ins.sids[i], ok);
			else g.branch32RI(NE, sid, ins.sids[i], deopt);
		}
		g.bind(ok);
		g.putGpr(ins.id, d);
	}

	// The array in a, untagged, if its kind is imm (>= 0), one of the kinds of mask -(imm + 2) (<= -2),
	// or any (-1)
	static inline function guardArr(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 5, deopt);
		if (ins.imm >= 0) {
			g.branch32(NE, d, Val.ARR_KIND, ins.imm, deopt);
		} else if (ins.imm <= -2) {
			var mask = -(ins.imm + 2);
			var kind = Masm.scratchVal;
			g.load32(kind, d, Val.ARR_KIND);
			var ok = g.newLabel();
			for (k in 0...8) if ((mask & (1 << k)) != 0) g.branch32RI(EQ, kind, k, ok);
			g.jump(deopt);
			g.bind(ok);
		}
		// a store to ELEM_HOLEY (imm2): not to an array with slow elements (frozen, sealed, an element with
		// other attributes), which is always that kind. Calls kill this guard as they do its kind test.
		if (ins.imm2 == 1) g.branchTestBit32(NE, d, Val.ARR_FLAGS, 2, deopt);
		g.putGpr(ins.id, d);
	}

	// a is a function of proto id imm
	static inline function guardFnPid(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var fn = Masm.scratchPtr;
		g.untagChecked(fn, s, 6, deopt);
		g.branch32(NE, fn, Val.FN_PROTO_ID, ins.imm, deopt);
	}

	// a is a function with no own properties (imm == 0) or with own properties of shape imm, and a null
	// prototype slot (FN_PROTO: no prototype object made yet)
	static inline function guardFnPlain(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var fn = Masm.scratchPtr, v = Masm.scratchVal;
		g.untagChecked(fn, s, 6, deopt);
		g.loadPtr(v, fn, Val.FN_PROTO);
		g.branchPtrImm(NE, v, Val.NULL(), deopt);
		g.loadPtr(v, fn, Val.FN_PROPS);
		if (ins.imm == 0) {
			g.branchTestPtr(NE, v, deopt);
		} else {
			g.branchTestPtr(EQ, v, deopt);
			g.branch32(NE, v, Val.OBJ_SHAPE_ID, ins.imm, deopt);
		}
	}

	// The own properties of the function in a, if of shape imm
	static inline function guardFnPropsShape(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 6, deopt);
		g.loadPtr(d, d, Val.FN_PROPS);
		g.branchTestPtr(EQ, d, deopt);
		g.branch32(NE, d, Val.OBJ_SHAPE_ID, ins.imm, deopt);
		g.putGpr(ins.id, d);
	}

	// The prototype object of the function in a, if it has one (not made yet, or null: deopt)
	static inline function loadFnProto(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 6, deopt);
		g.loadPtr(d, d, Val.FN_CTOR_PROTO);
		g.branchTestPtr(EQ, d, deopt);
		g.branchPtrImm(EQ, d, Val.NULL(), deopt);
		g.putGpr(ins.id, d);
	}

	// a is a function whose prototype object is imm64 (pinned: the code embeds it)
	static inline function guardCtorProto(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var fn = Masm.scratchPtr, proto = Masm.scratchVal;
		g.untagChecked(fn, s, 6, deopt);
		g.loadPtr(proto, fn, Val.FN_CTOR_PROTO);
		Gc.jitPinnedVals.push(ins.imm64);
		g.branchPtrConst(NE, proto, ins.imm64, deopt);
	}

	// a is a function whose prototype object has no own shape (sid 0) and a root shape of id imm
	static inline function guardCtorShape(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var p = Masm.scratchPtr, v = Masm.scratchVal;
		g.untagChecked(p, s, 6, deopt);
		g.loadPtr(v, p, Val.FN_CTOR_PROTO);
		g.untagChecked(p, v, 4, deopt);
		g.branchTest32(NE, p, Val.OBJ_SHAPE_ID, deopt);
		g.loadPtr(p, p, Val.OBJ_OVERFLOW);
		g.branchTestPtr(EQ, p, deopt);
		g.branch32(NE, p, Val.SH_ID, ins.imm, deopt);
	}

	// a is a prototype object (OBJ_CAP's bit 30) with no own shape and a root shape of id imm
	static inline function guardProtoObj(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var p = Masm.scratchPtr;
		g.untagChecked(p, s, 4, deopt);
		g.branchTest32(NE, p, Val.OBJ_SHAPE_ID, deopt);
		g.branchTestBit32(EQ, p, Val.OBJ_CAP, 30, deopt);
		g.loadPtr(p, p, Val.OBJ_OVERFLOW);
		g.branchTestPtr(EQ, p, deopt);
		g.branch32(NE, p, Val.SH_ID, ins.imm, deopt);
	}

	// a is an array with no flags (ARR_FLAGS: holes, own properties, ...)
	static inline function guardArrPlain(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var arr = Masm.scratchPtr;
		g.untagChecked(arr, s, 5, deopt);
		g.branchTest32(NE, arr, Val.ARR_FLAGS, deopt);
	}

	// The constants epoch is still imm
	static inline function guardEpoch(g:SsaGen, ins:SsaInst)
		branchConstEpoch(g, Masm.scratchPtr, ins.imm, g.deoptLabel(ins));

	// A helper's arguments into its argument registers: those from registers as one parallel move (a
	// cycle broken through argTmp), then the constants
	public static function setArgs(g:SsaGen, args:Array<HelperArg>)
		moveArgs(g, [for (i in 0...args.length) g.argReg(i)], args, Masm.argTmp);

	// args into the registers dsts, in parallel (a cycle broken through tmp)
	static function moveArgs(g:SsaGen, dsts:Array<Int>, args:Array<HelperArg>, tmp:Int) {
		var src = [for (x in args) switch x { case Reg(r) | RegPlus32(r, _): r; default: -1; }];
		var pending = 0;
		for (s in src) if (s >= 0) pending++;
		while (pending > 0) {
			var moved = false;
			for (i in 0...args.length) {
				if (src[i] < 0) continue;
				var dst = dsts[i];
				var blocked = false;
				for (j in 0...args.length) if (j != i && src[j] == dst) blocked = true;
				if (blocked) continue;
				g.setArg(dst, args[i], src[i]);
				src[i] = -1;
				pending--;
				moved = true;
			}
			if (!moved) {
				var s = -1;
				for (x in src) if (x >= 0) { s = x; break; }
				g.movePtr(tmp, s);
				for (j in 0...src.length) if (src[j] == s) src[j] = tmp;
			}
		}
		for (i in 0...args.length) switch args[i] {
			case I32(_) | I64(_) | StackAddr(_): g.setArg(dsts[i], args[i], -1);
			default:
		}
	}

	// The object in a, untagged, if its shape is the PropIC imm64's way 0 (a store IC's maybe tagged
	// FT_WAY_BIT: imm2). A miss asks hGuardSlot whether the object has the key at the slot too (it then
	// becomes way 0), else deopts.
	static inline function guardSlot(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		var miss = g.newLabel(), back = g.newLabel();
		g.untagChecked(d, s, 4, deopt);
		var way = Masm.scratchPtr;
		g.movePtrImm(way, ins.imm64);
		g.load32(way, way, Val.PIC_WAYS);
		if (ins.imm2 != 0) g.and32Imm(way, ~Val.Heap.FT_WAY_BIT);
		g.branch32RM(NE, way, d, Val.OBJ_SHAPE_ID, miss);
		g.bind(back);
		g.putGpr(ins.id, d);
		var slotMode = ins.imm | (ins.imm2 << 24), icAddr = ins.imm64;
		g.outOfLine(() -> {
			g.bind(miss);
			// (d may be where the result comes back)
			g.callHelperSaving(JitA64.H_GUARD_SLOT, [Reg(d), I64(icAddr), I32(slotMode)], d, true);
			g.branchTest32R(EQ, Masm.scratchRet, deopt);
			g.jump(back);
		});
	}

	// a (int32) is below b (an array's length, int32); with imm == 1 and c (the array) a store at the
	// length appends instead (the length grows by 1, the elements too if full: H_ARR_GROW)
	static inline function guardBounds(g:SsaGen, ins:SsaInst) {
		var ri = g.useReg(ins.a, Masm.scratchOp0);
		var rl = g.useReg(ins.b, Masm.scratchOp1);
		var deopt = g.deoptLabel(ins);
		g.cmp32(ri, rl);
		if (ins.imm == 1 && ins.c >= 0) {
			var chk = g.newLabel(), ok = g.newLabel(), grow = g.newLabel();
			g.branchFlags(HS, chk);
			g.bind(ok);
			var arrId = ins.c;
			g.outOfLine(() -> {
				g.bind(chk);
				g.branchFlags(NE, deopt);
				var arr = g.useReg(arrId, Masm.scratchOp2);
				g.branch32RM(HS, rl, arr, Val.ARR_CAP, grow);
				var len = Masm.scratchTmp;
				g.add32Imm(len, rl, 1);
				g.store32(arr, Val.ARR_LEN, len);
				g.jump(ok);
				g.bind(grow);
				g.callHelperSaving(JitA64.H_ARR_GROW, [Reg(arr), RegPlus32(rl, 1)]);
				g.jump(ok);
			});
		} else {
			g.branchFlags(HS, deopt);
		}
	}

	// A counted loop's accesses stay in bounds: args = [init, bound, baseInit, len], imm = the lowest
	// offset, imm2 = the highest, imm64 = 1 for an inclusive bound. For trip = bound - init (- 1), the
	// indices baseInit + minOff .. baseInit + trip + maxOff are within [0, len); no trip: nothing to check.
	static inline function guardRange(g:SsaGen, ins:SsaInst) {
		var deopt = g.deoptLabel(ins), skip = g.newLabel();
		var trip = Masm.scratchOp0, base = Masm.scratchOp1, edge = Masm.scratchOp2;
		g.sext32(trip, g.useReg(ins.args[1], trip));
		g.sext32(base, g.useReg(ins.args[0], base));
		g.sub64(trip, trip, base);
		if (ins.imm64 == (0 : I64)) g.add64Imm(trip, trip, -1);
		g.branchNeg64(trip, skip);
		g.sext32(base, g.useReg(ins.args[2], base));
		if (ins.imm == 0) {
			g.branchNeg64(base, deopt);
		} else {
			g.add64Imm(edge, base, ins.imm);
			g.branchNeg64(edge, deopt);
		}
		g.add64(trip, trip, base);
		g.add64Imm(trip, trip, ins.imm2);
		g.zext32(edge, g.useReg(ins.args[3], edge));
		g.cmp64(trip, edge);
		g.branchFlags(HS, deopt);
		g.bind(skip);
	}

	// The condition of an int32 compare SsaCmp (a negated one is its plain opposite on ints)
	public static function intCond(cmp:Int):Cond {
		return switch cmp {
			case SsaCmp.LT | SsaCmp.NGTE: LT;
			case SsaCmp.LTE | SsaCmp.NGT: LE;
			case SsaCmp.GT | SsaCmp.NLTE: GT;
			case SsaCmp.GTE | SsaCmp.NLT: GE;
			case SsaCmp.EQ: EQ;
			case _: NE;
		}
	}

	// The condition of a double compare SsaCmp (SsaGen.cmpF64Set): MI <, LS <=, GT >, GE >=, EQ ==, all
	// false when unordered (a NaN); NE !=, PL !<, HI !<=, LE !>, LT !>=, all true when unordered
	public static function fltCond(cmp:Int):Cond {
		return switch cmp {
			case SsaCmp.LT: MI;
			case SsaCmp.LTE: LS;
			case SsaCmp.GT: GT;
			case SsaCmp.GTE: GE;
			case SsaCmp.EQ: EQ;
			case SsaCmp.NEQ: NE;
			case SsaCmp.NLT: PL;
			case SsaCmp.NLTE: HI;
			case SsaCmp.NGT: LE;
			case _: LT;
		}
	}

	// A constant not rematerialized at its uses, in its register or slot
	static inline function constI32(g:SsaGen, ins:SsaInst) {
		if (g.fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
		var d = g.defReg(ins.id);
		g.move32Imm(d, ins.imm);
		g.putGpr(ins.id, d);
	}

	static inline function constF64(g:SsaGen, ins:SsaInst) {
		if (g.fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
		var fd = g.defFpr(ins.id);
		g.moveF64Imm(fd, ins.imm64);
		g.putFpr(ins.id, fd);
	}

	static inline function commutes(op:IntOp):Bool return op == ADD || op == MUL || op == AND || op == OR || op == XOR;

	// a op b, wrapping. A commutative op whose result took b's register (x64: SsaRegAlloc.coalesceSrc)
	// computes b op a.
	static inline function int32(g:SsaGen, ins:SsaInst, op:IntOp) {
		var d = g.defReg(ins.id);
		var x = ins.a, y = ins.b;
		if (commutes(op) && x != y && g.holds(y, d)) { x = ins.b; y = ins.a; }
		g.int32Op(op, d, g.useRegFor(x, d), y);
		g.putGpr(ins.id, d);
	}

	// a + b, a - b, deopting on overflow. When the result took an operand's register (x64:
	// SsaRegAlloc.coalesceSrc), which the deopt snapshot may read, the wrapped op is undone (exact mod
	// 2^32) before deopting.
	static inline function int32Ovf(g:SsaGen, ins:SsaInst, op:IntOp) {
		var d = g.defReg(ins.id);
		var deopt = g.deoptLabel(ins);
		var x = ins.a, y = ins.b;
		if (op == ADD && x != y && g.holds(y, d)) { x = ins.b; y = ins.a; }
		var undo = x != y && g.holds(x, d);
		var rx = g.useRegFor(x, d);
		if (undo) {
			var ovf = g.newLabel();
			g.int32OpOvf(op, d, rx, y, ovf);
			g.outOfLine(() -> {
				g.bind(ovf);
				g.int32Op(op == ADD ? SUB : ADD, d, d, y);
				g.jump(deopt);
			});
		} else {
			g.int32OpOvf(op, d, rx, y, deopt);
		}
		g.putGpr(ins.id, d);
	}

	// a * b, deopting on overflow and (unless imm2 == 1: SsaOpt.runRangeNarrow found no -0 that
	// matters) on a -0 result. a times b, or b times a where the result took b's register.
	static inline function mulI32Ovf(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var x = ins.a, y = ins.b;
		if (x != y && g.holds(y, d)) { x = ins.b; y = ins.a; }
		var ry = g.useReg(y, Masm.scratchOp1);
		var rx = g.useRegFor(x, d);
		g.mul32Ovf(d, rx, ry, g.deoptLabel(ins), ins.imm2 != 1);
		g.putGpr(ins.id, d);
	}

	// -a, deopting on -0 (a == 0) and overflow (INT_MIN)
	static inline function negI32Ovf(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.branchTest32R(EQ, s, deopt);
		g.neg32Ovf(d, s, deopt);
		g.putGpr(ins.id, d);
	}

	static inline function bnotI32(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.not32(d, g.useRegFor(ins.a, d));
		g.putGpr(ins.id, d);
	}

	// a / b truncated, deopting on b == 0 and INT_MIN / -1
	static inline function divI32(g:SsaGen, ins:SsaInst) {
		var rx = g.useReg(ins.a, Masm.scratchOp0), ry = g.useReg(ins.b, Masm.scratchOp1);
		var deopt = g.deoptLabel(ins);
		g.branchTest32R(EQ, ry, deopt);
		var ok = g.newLabel();
		g.branch32RI(NE, ry, -1, ok);
		g.branch32RI(EQ, rx, -2147483647 - 1, deopt);
		g.bind(ok);
		var d = g.defReg(ins.id);
		g.div32(d, rx, ry);
		g.putGpr(ins.id, d);
	}

	// a % b for a >= 0 and b > 0, else deopt
	static inline function modI32Pos(g:SsaGen, ins:SsaInst) {
		var rx = g.useReg(ins.a, Masm.scratchOp0), ry = g.useReg(ins.b, Masm.scratchOp1);
		var deopt = g.deoptLabel(ins);
		g.branch32RI(LE, ry, 0, deopt);
		g.branch32RI(LT, rx, 0, deopt);
		var d = g.defReg(ins.id);
		g.mod32Pos(d, rx, ry);
		g.putGpr(ins.id, d);
	}

	// a (uint32) % |b|, deopting on b == 0
	static inline function modU32(g:SsaGen, ins:SsaInst) {
		var rx = g.useReg(ins.a, Masm.scratchOp0), ry = g.useReg(ins.b, Masm.scratchOp1);
		var d = g.defReg(ins.id);
		g.modAbsU32(d, rx, ry, g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	static inline function minMaxI32(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var ry = g.useReg(ins.b, Masm.scratchOp1);
		var rx = g.useRegFor(ins.a, d);
		g.minMax32(ins.op == SsaOp.MAX_I32, d, rx, ry);
		g.putGpr(ins.id, d);
	}

	// a compared with b (imm: SsaCmp) as 1 or 0
	static inline function cmpI32(g:SsaGen, ins:SsaInst) {
		var rx = g.useReg(ins.a, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		g.cmp32Set(intCond(ins.imm), d, rx, ins.b);
		g.putGpr(ins.id, d);
	}

	// a op b on doubles; an add or multiply whose result took b's register computes b op a
	static inline function f64(g:SsaGen, ins:SsaInst, op:FpOp) {
		var fd = g.defFpr(ins.id);
		var x = ins.a, y = ins.b;
		if ((op == FADD || op == FMUL) && x != y && g.holds(y, fd)) { x = ins.b; y = ins.a; }
		g.f64Op(op, fd, g.useFprFor(x, fd), y);
		g.putFpr(ins.id, fd);
	}

	// Math.pow(a, b) or a % b on doubles, by a helper
	static inline function f64Helper(g:SsaGen, ins:SsaInst) {
		var fx = g.useFpr(ins.a, Masm.scratchF0);
		var fy = g.useFpr(ins.b, Masm.scratchF1);
		g.callHelperF64(ins.op == SsaOp.POW_F64 ? JitA64.H_POW_F64 : JitA64.H_MOD_F64, fx, fy);
		g.putFpr(ins.id, Masm.scratchF0);
	}

	static inline function f64Unary(g:SsaGen, ins:SsaInst) {
		var fd = g.defFpr(ins.id);
		var fs = g.useFprFor(ins.a, fd);
		switch ins.op {
			case SsaOp.NEG_F64: g.negF64(fd, fs);
			case SsaOp.ABS_F64: g.absF64(fd, fs);
			case SsaOp.SQRT_F64: g.sqrtF64(fd, fs);
			default: g.floorF64(fd, fs);
		}
		g.putFpr(ins.id, fd);
	}

	static inline function minMaxF64(g:SsaGen, ins:SsaInst) {
		var fx = g.useFpr(ins.a, Masm.scratchF0);
		var fy = g.useFpr(ins.b, Masm.scratchF1);
		var fd = g.defFpr(ins.id);
		g.minMaxF64(ins.op == SsaOp.MAX_F64, fd, fx, fy);
		g.putFpr(ins.id, fd);
	}

	// a compared with b (imm: SsaCmp) as 1 or 0
	static inline function cmpF64(g:SsaGen, ins:SsaInst) {
		var fx = g.useFpr(ins.a, Masm.scratchF0);
		var fy = g.useFpr(ins.b, Masm.scratchF1);
		var d = g.defReg(ins.id);
		g.cmpF64Set(fltCond(ins.imm), d, fx, fy);
		g.putGpr(ins.id, d);
	}

	static inline function i32ToF64(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var fd = g.defFpr(ins.id);
		g.convertInt32ToF64(fd, s);
		g.putFpr(ins.id, fd);
	}

	// ToInt32(a) of a double, deopting where the processor cannot convert it (SsaGen.truncF64ToInt32)
	static inline function f64ToI32Trunc(g:SsaGen, ins:SsaInst) {
		var fx = g.useFpr(ins.a, Masm.scratchF0);
		var d = g.defReg(ins.id);
		g.truncF64ToInt32(d, fx, g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	// a double that is an int32, deopting otherwise
	static inline function f64ToI32Exact(g:SsaGen, ins:SsaInst) {
		var fx = g.useFpr(ins.a, Masm.scratchF0);
		var d = g.defReg(ins.id);
		g.convertF64ToInt32Exact(d, fx, g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	// ToInt32(a) of a boxed number, deopting on anything else
	static inline function toI32Trunc(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		g.truncValueToInt32(d, s, g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	// A boxed value not rematerialized at its uses, in its register or slot
	static inline function constVal(g:SsaGen, ins:SsaInst) {
		if (g.fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
		var d = g.defReg(ins.id);
		g.movePtrImm(d, ins.imm64);
		g.putGpr(ins.id, d);
	}

	// The int32 in a, deopting on anything else (an integral double converts, not -0); imm2 == 1: a is
	// known to hold an int (SsaOpt: Heap.fieldTypes)
	static inline function unboxI32(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useRegFor(ins.a, d);
		g.unboxInt32(d, s, ins.imm2 == 1 ? -1 : g.deoptLabel(ins), ins.id);
		g.putGpr(ins.id, d);
	}

	// The number in a as a double, deopting on anything else
	static inline function unboxF64(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var fd = g.defFpr(ins.id);
		g.unboxDouble(fd, s, g.deoptLabel(ins));
		g.putFpr(ins.id, fd);
	}

	static inline function boxI32(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.boxInt32(d, g.useRegFor(ins.a, d), ins.a);
		g.putGpr(ins.id, d);
	}

	static inline function boxF64(g:SsaGen, ins:SsaInst) {
		var fs = g.useFpr(ins.a, Masm.scratchF0);
		var d = g.defReg(ins.id);
		g.boxDouble(d, fs);
		g.putGpr(ins.id, d);
	}

	static inline function boxBool(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.boxBool(d, g.useReg(ins.a, Masm.scratchOp1));
		g.putGpr(ins.id, d);
	}

	// a === b (imm 1) or !== (imm 0) where one of them is a constant compared by identity
	// (identityConstOf: undefined, null, a boolean, a symbol, an object): one 64-bit compare
	static inline function cmpValEqConst(g:SsaGen, ins:SsaInst) {
		var kb = g.identityConstOf(ins.b);
		var d = g.defBool(ins.id);
		var r = g.useReg(kb ? ins.a : ins.b, Masm.scratchOp0);
		g.cmpPtrImmSet(ins.imm != 0 ? EQ : NE, d, r, g.fn.insts[kb ? ins.b : ins.a].imm64);
		g.putGpr(ins.id, d);
	}

	// a == null (undefined or null)
	static inline function isNullish(g:SsaGen, ins:SsaInst) {
		var d = g.defBool(ins.id);
		g.nullishSet(true, d, g.useReg(ins.a, Masm.scratchOp0));
		g.putGpr(ins.id, d);
	}

	static inline function isUndefOrNull(g:SsaGen, ins:SsaInst) {
		var d = g.defBool(ins.id);
		var r = g.useReg(ins.a, Masm.scratchOp0);
		g.cmpPtrImmSet(EQ, d, r, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
		g.putGpr(ins.id, d);
	}

	static inline function lnotBool(g:SsaGen, ins:SsaInst) {
		var d = g.defBool(ins.id);
		g.test32Set(EQ, d, g.useReg(ins.a, Masm.scratchOp0));
		g.putGpr(ins.id, d);
	}

	// Helper imm of a and b (+, -, ... on any values): may run JS, so may throw
	static inline function binValHelper(g:SsaGen, ins:SsaInst) {
		var x = Masm.scratchOp0, y = Masm.scratchOp1;
		g.useRegIn(ins.a, x);
		g.useRegIn(ins.b, y);
		g.callHelperArgs(ins.imm, [Reg(x), Reg(y)]);
		g.checkExc();
		g.putGpr(ins.id, Masm.helperRet);
	}

	// Helper imm of a (typeof, ToString, ...): may run JS, so may throw
	static inline function unaryValHelper(g:SsaGen, ins:SsaInst) {
		g.useRegIn(ins.a, g.argReg(0));
		g.callHelper(ins.imm);
		g.checkExc();
		g.putGpr(ins.id, Masm.helperRet);
	}

	// a instanceof b as 1 or 0: the prototype walk of SsaGen.emitInstanceof (a fused BRANCH_BOOL walks
	// to its targets instead)
	static inline function instanceofFast(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var retF = g.newLabel(), retT = g.newLabel(), done = g.newLabel();
		g.emitInstanceof(ins, retT, retF);
		g.bind(retT);
		g.move32Imm(d, 1);
		g.jump(done);
		g.bind(retF);
		g.move32Imm(d, 0);
		g.bind(done);
		g.putGpr(ins.id, d);
	}

	// a ? b : c. d is no operand's register (SELECT is never coalesced, see SsaRegAlloc.coalesceSrc).
	// Selects in a row on one condition test it once, when building their operands keeps the flags.
	static inline function select(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var rf = g.useReg(ins.c, Masm.scratchOp1);
		var rt = g.useRegFor(ins.b, d);
		if (g.lastSelectCondId != ins.a || !g.useKeepsFlags(ins.b) || !g.useKeepsFlags(ins.c)) {
			g.test32(g.useReg(ins.a, Masm.scratchOp2));
			g.lastSelectCondId = ins.a;
		}
		g.select(NE, ins.rep != SsaRep.I32 && ins.rep != SsaRep.BOOL, d, rt, rf);
		g.putGpr(ins.id, d);
	}

	// a >>> b boxed: an int below 2^31, else a double
	static inline function ushrVal(g:SsaGen, ins:SsaInst) {
		var u = Masm.scratchOp0;
		g.int32Op(SHR, u, g.useReg(ins.a, u), ins.b);
		var big = g.newLabel(), done = g.newLabel();
		g.branchNeg32(u, big);
		var d = g.defReg(ins.id);
		g.boxInt32(d, u, -1);
		g.bind(done);
		g.putGpr(ins.id, d);
		g.outOfLine(() -> {
			g.bind(big);
			g.convertUint32ToF64(Masm.scratchF0, u);
			g.boxDouble(d, Masm.scratchF0);
			g.jump(done);
		});
	}

	// ToBoolean(a) as 1 or 0: an int or double not 0 (nor NaN), true, a symbol, a BigInt not 0n, a string
	// not empty, any object
	static inline function truthy(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var notInt = g.newLabel(), notDbl = g.newLabel(), notSpec = g.newLabel();
		var ret0 = g.newLabel(), ret1 = g.newLabel(), done = g.newLabel();
		g.branchInt(false, s, notInt);
		g.branchTest32R(EQ, s, ret0);
		g.jump(ret1);
		g.bind(notInt);
		g.branchDouble(false, s, notDbl);
		g.branchFalsyDouble(s, ret0);
		g.jump(ret1);
		g.bind(notDbl);
		var t = Masm.scratchVal;
		g.loadTag(t, s);
		g.branchTagIn(NE, t, 2, notSpec);
		// true is above false, null and undefined; the pointers above it are a symbol (truthy) or a BigInt,
		// whose limb count is where a string's length is
		var p = Masm.scratchPtr, len = g.newLabel();
		g.cmp64Imm(s, Val.TRUE());
		g.branchFlags(EQ, ret1);
		g.branchFlags(LO, ret0);
		g.untagKnown(p, s, 2);
		g.branchTestBit32(NE, p, Val.STR_FLAGS, 2, ret1); // (STR_FLAG_SYMBOL: 0 in a BigInt)
		g.jump(len);
		g.bind(notSpec);
		g.branchTagIn(NE, t, 3, ret1); // a function, an array, an object
		g.untagKnown(p, s, 3);
		g.bind(len);
		g.load32(p, p, Val.STR_LEN); // (Val.BIG_COUNT)
		g.branchTest32R(EQ, p, ret0);
		g.bind(ret1);
		g.move32Imm(d, 1);
		g.jump(done);
		g.bind(ret0);
		g.move32Imm(d, 0);
		g.bind(done);
		g.putGpr(ins.id, d);
	}

	// a === b (imm 1) or !== (imm 0), deopting on nothing: identical values inline, two strings by
	// SsaGen.emitStrPairEq, else (a double, a string that needs comparing, two BigInts) by H_STRICT_EQ
	static inline function cmpValEq(g:SsaGen, ins:SsaInst) {
		var x = g.useReg(ins.a, Masm.scratchOp0), y = g.useReg(ins.b, Masm.scratchOp1);
		var d = g.defBool(ins.id);
		var isEq = ins.imm != 0;
		var slow = g.newLabel(), strs = g.newLabel(), specs = g.newLabel(), done = g.newLabel();
		g.branchDouble(true, x, slow);
		g.branchDouble(true, y, slow);
		g.cmpPtrSet(isEq ? EQ : NE, d, x, y);
		g.branchFlags(EQ, done);
		otherBits(g, x, y, done, strs, specs);
		g.bind(done);
		g.putGpr(ins.id, d);
		g.outOfLine(() -> {
			bigIntPair(g, x, y, specs, done, slow);
			g.bind(strs);
			var eqL = g.newLabel(), neL = g.newLabel();
			g.emitStrPairEq(x, y, eqL, neL, slow);
			g.bind(eqL);
			g.move32Imm(d, isEq ? 1 : 0);
			g.jump(done);
			g.bind(neL);
			g.move32Imm(d, isEq ? 0 : 1);
			g.jump(done);
			g.bind(slow);
			g.callHelperSaving(JitA64.H_STRICT_EQ, [Reg(x), Reg(y)], -1, true);
			if (isEq) g.zext32(d, Masm.scratchRet) else g.test32Set(EQ, d, Masm.scratchRet);
			g.jump(done);
		});
	}

	// a < b, <=, >, >= (imm: SsaCmp) as 1 or 0: two ints inline, else H_REL_CMP (may run JS; -1: it threw)
	static inline function relCmpH(g:SsaGen, ins:SsaInst) {
		var x = Masm.scratchOp0, y = Masm.scratchOp1;
		g.useRegIn(ins.a, x);
		g.useRegIn(ins.b, y);
		var d = g.defReg(ins.id);
		var slow = g.newLabel(), done = g.newLabel();
		g.branchInt(false, x, slow);
		g.branchInt(false, y, slow);
		g.cmp32RSet(intCond(ins.imm), d, x, y);
		g.bind(done);
		g.putGpr(ins.id, d);
		var cmp = ins.imm;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperArgs(JitA64.H_REL_CMP, [Reg(x), Reg(y), I32(cmp)]);
			g.branchNeg32(Masm.helperRet, g.excTarget());
			if (d != Masm.helperRet) g.zext32(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// a == b (imm 1) or != (imm 0) once the int speculation deopted: two objects, two ints, two numbers,
	// null or undefined on a side inline, else H_LOOSE_EQ (may run JS; -1: it threw)
	static inline function looseEqH(g:SsaGen, ins:SsaInst) {
		var x = Masm.scratchOp0, y = Masm.scratchOp1;
		g.useRegIn(ins.a, x);
		g.useRegIn(ins.b, y);
		var d = g.defReg(ins.id);
		var eq:Cond = ins.imm == 1 ? EQ : NE;
		var notBothInt = g.newLabel(), notBothNum = g.newLabel(), notANull = g.newLabel();
		var slow = g.newLabel(), done = g.newLabel();
		var aInt = g.isBoxedInt(ins.a), bInt = g.isBoxedInt(ins.b);
		// two objects (functions, arrays, objects) first: by identity. (A side known to hold an int is
		// no object; when neither does, this is the only place two objects can meet.)
		if (!aInt && !bInt) {
			var notObjPair = g.newLabel();
			g.branchObject(false, x, notObjPair);
			g.branchObject(false, y, notObjPair);
			g.cmpPtrSet(eq, d, x, y);
			g.jump(done);
			g.bind(notObjPair);
		}
		// two ints (a side known to hold one is not tested)
		if (!aInt) g.branchInt(false, x, notBothInt);
		if (!bInt) g.branchInt(false, y, notBothInt);
		g.cmp32RSet(eq, d, x, y);
		g.jump(done);
		g.bind(notBothInt);
		// two numbers: as doubles (NaN equals nothing)
		g.unboxDouble(Masm.scratchF0, x, notBothNum);
		g.unboxDouble(Masm.scratchF1, y, notBothNum);
		g.cmpF64Set(eq, d, Masm.scratchF0, Masm.scratchF1);
		g.jump(done);
		g.bind(notBothNum);
		// null or undefined on a side: equal if both are
		g.branchNullish(false, x, notANull);
		g.nullishSet(ins.imm == 1, d, y);
		g.jump(done);
		g.bind(notANull);
		g.branchNullish(false, y, slow);
		g.move32Imm(d, ins.imm == 1 ? 0 : 1);
		g.bind(done);
		g.putGpr(ins.id, d);
		var isEq = ins.imm == 1;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperArgs(JitA64.H_LOOSE_EQ, [Reg(x), Reg(y)]);
			g.branchNeg32(Masm.helperRet, g.excTarget());
			if (isEq) {
				if (d != Masm.helperRet) g.zext32(d, Masm.helperRet);
			} else {
				g.test32Set(EQ, d, Masm.helperRet);
			}
			g.jump(done);
		});
	}

	// The write barrier after a store of the value valId (-1: not known; in register val, -1: not at
	// hand) into the object at obj (untagged; the SSA value objId, -1: none): an old object not yet
	// remembered goes to H_WB_STUB, out of line. Nothing when the value is no pointer, or objId went
	// there already in this block (wbObj0/1). With val, the stub is skipped for a value that is no young
	// heap reference (a fresh allocation is one), and the object is not counted as remembered.
	public static function writeBarrier(g:SsaGen, obj:Int, valId:Int = -1, objId:Int = -1, val:Int = -1) {
		if (objId >= 0 && (objId == g.wbObj0 || objId == g.wbObj1)) return;
		var fresh = false;
		if (valId >= 0) {
			if (SsaOp.isNonPtrVal(g.fn, valId)) return;
			var op = g.fn.insts[valId].op;
			fresh = op == SsaOp.NEW_OBJ_H || op == SsaOp.NEW_ARR_H || op == SsaOp.ALLOC_CTOR_OBJ || op == SsaOp.STR_ADD3;
		}
		var filter = val >= 0 && !fresh && g.barrierCanFilter(obj, val);
		var stub = g.newLabel(), done = g.newLabel();
		g.branchUnremembered(obj, stub);
		g.bind(done);
		g.outOfLine(() -> {
			g.bind(stub);
			if (filter) g.branchNotYoungRef(val, done);
			g.callBarrierStub(obj);
			g.jump(done);
		});
		if (!filter && objId >= 0) { g.wbObj1 = g.wbObj0; g.wbObj0 = objId; }
	}

	// The length of the array a (an Arr*), its elements (data*)
	static inline function loadArrLen(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.load32(d, g.useRegFor(ins.a, d), Val.ARR_LEN);
		g.putGpr(ins.id, d);
	}

	static inline function loadArrData(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.loadPtr(d, g.useRegFor(ins.a, d), Val.ARR_DATA);
		g.putGpr(ins.id, d);
	}

	// Element b of the elements a, an int32
	static inline function loadArrI32(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.load32Index(d, dp, ri);
		g.putGpr(ins.id, d);
	}

	// Element b of the elements a, an int32: HOLE_I32 is a hole (deopt) unless the array c is ELEM_INT,
	// where it is that int
	static inline function loadArrI32Holey(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.load32Index(d, dp, ri);
		var maybeHole = g.newLabel(), got = g.newLabel();
		g.branch32RI(EQ, d, Val.HOLE_I32, maybeHole);
		g.bind(got);
		g.putGpr(ins.id, d);
		var deopt = g.deoptLabel(ins), arrId = ins.c;
		g.outOfLine(() -> {
			g.bind(maybeHole);
			g.branch32(NE, g.useReg(arrId, Masm.scratchOp2), Val.ARR_KIND, Val.ELEM_INT, deopt);
			g.jump(got);
		});
	}

	// Element b of the elements a, a double; imm == 1 (a Float64Array's): any NaN becomes the canonical
	// NaN (a NaN with tag bits would box as a tagged value)
	static inline function loadArrF64(g:SsaGen, ins:SsaInst) {
		var fd = g.defFpr(ins.id);
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.loadF64Index(fd, dp, ri);
		if (ins.imm == 1) {
			var isNan = g.newLabel(), got = g.newLabel();
			g.branchNaN(fd, isNan);
			g.bind(got);
			g.outOfLine(() -> {
				g.bind(isNan);
				g.moveF64Imm(fd, Val.CANON_NAN());
				g.jump(got);
			});
		}
		g.putFpr(ins.id, fd);
	}

	// Element b of the elements a as a double, deopting on the hole or any tagged value: only a NaN's
	// bits can be one, checked out of line
	static inline function loadArrHoleyDbl(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		var fd = g.defFpr(ins.id);
		g.loadF64Index(fd, dp, ri);
		var isNan = g.newLabel(), got = g.newLabel();
		g.branchNaN(fd, isNan);
		g.bind(got);
		g.putFpr(ins.id, fd);
		var deopt = g.deoptLabel(ins);
		g.outOfLine(() -> {
			g.bind(isNan);
			var bits = Masm.scratchOp0;
			g.boxDouble(bits, fd);
			g.branchDouble(false, bits, deopt);
			g.jump(got);
		});
	}

	// Element b of the elements a, a value (LOAD_ARR_HOLEY: deopting on the hole)
	static inline function loadArrVal(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.loadPtrIndex(d, dp, ri);
		if (ins.op == SsaOp.LOAD_ARR_HOLEY) g.branchPtrImm(EQ, d, Val.HOLE(), g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	// Element b of the elements a of the array c, as a value: an int boxed (ELEM_INT), else a value,
	// deopting on the hole
	static inline function loadArrIntHoley(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp1), ri = g.useIndex(ins.b, Masm.scratchOp2);
		var arr = g.useReg(ins.c, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var isHoley = g.newLabel(), done = g.newLabel();
		g.branchTest32(NE, arr, Val.ARR_KIND, isHoley);
		g.load32Index(d, dp, ri);
		g.boxInt32Zx(d, d);
		g.jump(done);
		g.bind(isHoley);
		g.loadPtrIndex(d, dp, ri);
		g.branchPtrImm(EQ, d, Val.HOLE(), g.deoptLabel(ins));
		g.bind(done);
		g.putGpr(ins.id, d);
	}

	// LOAD_ARR_INT_HOLEY + UNBOX_I32 (imm 0) or TO_I32_TRUNC (imm 1): ELEM_INT loads the int; the holey
	// path is out of line (the hole is neither int nor double: deopts)
	static inline function loadArrIntHoleyI32(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp1), ri = g.useIndex(ins.b, Masm.scratchOp2);
		var arr = g.useReg(ins.c, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var isHoley = g.newLabel(), got = g.newLabel();
		g.branchTest32(NE, arr, Val.ARR_KIND, isHoley);
		g.load32Index(d, dp, ri);
		g.bind(got);
		g.putGpr(ins.id, d);
		var deopt = g.deoptLabel(ins), trunc = ins.imm == 1, id = ins.id;
		g.outOfLine(() -> {
			g.bind(isHoley);
			g.loadPtrIndex(d, dp, ri);
			if (trunc) g.truncValueToInt32(d, d, deopt, got) else g.unboxInt32(d, d, deopt, id, got);
			g.jump(got);
		});
	}

	// Element b of the elements a = c, an int32
	static inline function storeArrI32(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.store32Index(dp, ri, g.useReg(ins.c, Masm.scratchOp2));
	}

	// Element b of the elements a = c, an int32: HOLE_I32 is only an int in an ELEM_INT array (args[0]),
	// otherwise deopt (the runtime transitions)
	static inline function storeArrI32Holey(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		var v = g.useReg(ins.c, Masm.scratchOp2);
		if (SsaOp.neverHoleI32(g.fn, ins.c)) {
			g.store32Index(dp, ri, v);
			return;
		}
		var isHoleBits = g.newLabel(), st = g.newLabel();
		g.branch32RI(EQ, v, Val.HOLE_I32, isHoleBits);
		g.bind(st);
		g.store32Index(dp, ri, v);
		var deopt = g.deoptLabel(ins), arrId = ins.args[0];
		g.outOfLine(() -> {
			g.bind(isHoleBits);
			g.branch32(NE, g.useReg(arrId, Masm.scratchOp3), Val.ARR_KIND, Val.ELEM_INT, deopt);
			g.jump(st);
		});
	}

	static inline function storeArrF64(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		g.storeF64Index(dp, ri, g.useFpr(ins.c, Masm.scratchF0));
	}

	// Element b of the elements a = c, a value; the write barrier on the array args[0] (none: a store
	// that needs none)
	static inline function storeArrVal(g:SsaGen, ins:SsaInst) {
		var dp = g.useReg(ins.a, Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		var v = g.useReg(ins.c, Masm.scratchOp2);
		g.storePtrIndex(dp, ri, v);
		if (ins.args != null && ins.args.length > 0 && !SsaOp.isNonPtrVal(g.fn, ins.c))
			writeBarrier(g, g.useReg(ins.args[0], Masm.scratchOp0), ins.c, ins.args[0], v);
	}

	// Element b of the elements a of the array args[0] = c: an ELEM_INT array takes an int (else
	// deopt), a holey or value one any value (with the write barrier)
	static inline function storeArrIntHoley(g:SsaGen, ins:SsaInst) {
		var arr = g.useReg(ins.args[0], Masm.scratchOp0), ri = g.useIndex(ins.b, Masm.scratchOp1);
		var v = g.useReg(ins.c, Masm.scratchOp2);
		var dp = g.useReg(ins.a, Masm.scratchOp3);
		var isHoley = g.newLabel(), done = g.newLabel();
		g.branchTest32(NE, arr, Val.ARR_KIND, isHoley);
		g.branchInt(false, v, g.deoptLabel(ins));
		g.store32Index(dp, ri, v);
		g.jump(done);
		g.bind(isHoley);
		g.storePtrIndex(dp, ri, v);
		writeBarrier(g, arr, ins.c, ins.args[0], v);
		g.bind(done);
	}

	// a.push(b), its new length: in place in an array with room of kind ELEM_INT (b an int), ELEM_VAL
	// or ELEM_DBL (b a double); an empty int array in its inline storage takes the kind of a b that is
	// no int (Heap.arrPush's transition); anything else by H_ARR_PUSH (the caller-saved registers kept)
	static inline function arrPushFast(g:SsaGen, ins:SsaInst) {
		var slow = g.newLabel(), done = g.newLabel(), notInt = g.newLabel(), notVal = g.newLabel();
		var firstPush = g.newLabel();
		// the array, its length, elements and kind. The value is copied where the kind was on each path,
		// even from a register: that copy stays behind in a scratch register, and the collector's
		// conservative scan seeing it or not changes its schedule (earley-boyer: 3 more collections
		// under callgrind without it).
		var p = Masm.scratchOp1, n = Masm.scratchOp0, dp = Masm.scratchOp3, k = Masm.scratchOp2;
		var s = g.useReg(ins.a, Masm.scratchOp0);
		g.branchTag(NE, s, 5, slow);
		g.untagKnown(p, s, 5);
		g.load32(n, p, Val.ARR_LEN);
		g.branch32RM(HS, n, p, Val.ARR_CAP, slow);
		g.load32(k, p, Val.ARR_KIND);
		g.loadPtr(dp, p, Val.ARR_DATA);
		var d = g.defReg(ins.id);
		g.branchTest32R(NE, k, notInt);
		var v = k;
		g.useRegIn(ins.b, v);
		g.branchInt(false, v, firstPush);
		g.store32Index(dp, n, v);
		g.add32Imm(d, n, 1);
		g.store32(p, Val.ARR_LEN, d);
		g.jump(done);
		g.bind(notInt);
		g.branch32RI(NE, k, Val.ELEM_VAL, notVal);
		g.useRegIn(ins.b, v);
		g.storePtrIndex(dp, n, v);
		g.add32Imm(d, n, 1);
		g.store32(p, Val.ARR_LEN, d);
		writeBarrier(g, p, ins.b);
		g.jump(done);
		g.bind(notVal);
		g.branch32RI(NE, k, Val.ELEM_DBL, slow);
		g.useRegIn(ins.b, v);
		g.branchDouble(false, v, slow);
		g.storePtrIndex(dp, n, v);
		g.add32Imm(d, n, 1);
		g.store32(p, Val.ARR_LEN, d);
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a, bId = ins.b;
		g.outOfLine(() -> {
			g.bind(firstPush);
			g.branchTest32R(NE, n, slow);
			var inl = n; // (n is 0)
			g.add64Imm(inl, p, Val.ARR_INLINE);
			g.cmp64(inl, dp);
			g.branchFlags(NE, slow);
			g.store32Imm(p, Val.ARR_CAP, Val.ARR_INLINE_VAL_CAP);
			g.storePtr(inl, 0, v);
			g.store32Imm(p, Val.ARR_LEN, 1);
			var isVal = g.newLabel();
			g.branchDouble(false, v, isVal);
			g.store32Imm(p, Val.ARR_KIND, Val.ELEM_DBL);
			g.move32Imm(d, 1);
			g.jump(done);
			g.bind(isVal);
			g.store32Imm(p, Val.ARR_KIND, Val.ELEM_VAL);
			g.move32Imm(d, 1);
			writeBarrier(g, p, bId);
			g.jump(done);
			g.bind(slow);
			var ra = g.useReg(aId, Masm.scratchOp0), rb = g.useReg(bId, Masm.scratchOp1);
			g.callHelperSaving(JitA64.H_ARR_PUSH, [Reg(ra), Reg(rb)]);
			g.zext32(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// a.pop(): in place from a non-empty array of kind ELEM_INT (boxed), ELEM_DBL or ELEM_VAL, else by
	// H_ARR_POP (the caller-saved registers kept)
	static inline function arrPopFast(g:SsaGen, ins:SsaInst) {
		var slow = g.newLabel(), done = g.newLabel(), notInt = g.newLabel();
		var p = Masm.scratchPtr, n = Masm.scratchOp0, dp = Masm.scratchOp1, k = Masm.scratchOp3;
		var s = g.useReg(ins.a, Masm.scratchOp0);
		g.branchTag(NE, s, 5, slow);
		g.untagKnown(p, s, 5);
		g.load32(n, p, Val.ARR_LEN);
		g.branchTest32R(EQ, n, slow);
		g.load32(k, p, Val.ARR_KIND);
		g.loadPtr(dp, p, Val.ARR_DATA);
		g.add32Imm(n, n, -1);
		var d = g.defReg(ins.id);
		g.branchTest32R(NE, k, notInt);
		g.store32(p, Val.ARR_LEN, n);
		g.load32Index(d, dp, n);
		g.boxInt32Zx(d, d);
		g.jump(done);
		g.bind(notInt);
		g.branch32RI(HI, k, Val.ELEM_VAL, slow); // ELEM_DBL and ELEM_VAL stay
		g.store32(p, Val.ARR_LEN, n);
		g.loadPtrIndex(d, dp, n);
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperSaving(JitA64.H_ARR_POP, [Reg(g.useReg(aId, Masm.scratchOp0))]);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// The string a's Str* in scratchPtr, flat and Latin-1 (a rope's flat copy, made by the H_STR_FLAT stub
	// the first time), with b below its length; else deopt. b's index register.
	static inline function strLatin1Index(g:SsaGen, ins:SsaInst):Int {
		var s = g.useReg(ins.a, Masm.scratchOp0), i = g.useIndex(ins.b, Masm.scratchOp1);
		var deopt = g.deoptLabel(ins);
		var p = Masm.scratchPtr, f = Masm.scratchOp3;
		var rope = g.newLabel(), flat = g.newLabel(), back = g.newLabel();
		g.untagChecked(p, s, 3, deopt);
		g.load32(f, p, Val.STR_FLAGS);
		g.branchTestMask32(NE, f, Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE, rope);
		g.bind(back);
		g.outOfLine(() -> {
			g.bind(rope);
			// (a rope's STR_FLAG_UTF16 is that of the whole)
			g.branchTestMask32(NE, f, Val.STR_FLAG_UTF16, deopt);
			g.loadPtr(f, p, Val.STR_ROPE_R);
			g.branchTestPtr(EQ, f, flat);
			g.callStub(JitA64.H_STR_FLAT, p);
			g.jump(back);
			g.bind(flat); // flattened already: the flat copy on the left
			g.loadPtr(p, p, Val.STR_ROPE_L);
			g.jump(back);
		});
		g.branch32RM(HS, i, p, Val.STR_LEN, deopt);
		return i;
	}

	// a.charCodeAt(b) of a Latin-1 string, else deopt
	static inline function strCharCodeAt(g:SsaGen, ins:SsaInst) {
		var i = strLatin1Index(g, ins);
		var d = g.defReg(ins.id);
		g.load8Index(d, Masm.scratchPtr, i, Val.STR_DATA);
		g.putGpr(ins.id, d);
	}

	// a.charAt(b) of a Latin-1 string where that is ASCII, else deopt
	static inline function strCharAt(g:SsaGen, ins:SsaInst) {
		var i = strLatin1Index(g, ins);
		var c = Masm.scratchVal;
		g.load8Index(c, Masm.scratchPtr, i, Val.STR_DATA);
		g.branch32RI(HS, c, 128, g.deoptLabel(ins));
		ascii1(g, ins, c);
	}

	// String.fromCharCode(a) for an ASCII a, else deopt
	static inline function strFromCharCode(g:SsaGen, ins:SsaInst) {
		var c = g.useIndex(ins.a, Masm.scratchOp1);
		g.branch32RI(HS, c, 128, g.deoptLabel(ins));
		ascii1(g, ins, c);
	}

	// The one-character string of the ASCII code c (below 128), from H_CONST_ASCII1's table
	static inline function ascii1(g:SsaGen, ins:SsaInst, c:Int) {
		var t = Masm.scratchPtr;
		g.loadHelperSlot(t, JitA64.H_CONST_ASCII1);
		var d = g.defReg(ins.id);
		g.loadPtrIndex(d, t, c);
		g.tagPtr(d, d, 3);
		g.putGpr(ins.id, d);
	}

	// The string a + the int b (imm 0) or b + a (imm 1) by H_STR_ADD_INT, a + b of two strings by
	// H_STR_ADD_STR, a + b + c by H_STR_ADD3 (may throw), the caller-saved registers kept
	static inline function strAddInt(g:SsaGen, ins:SsaInst) {
		var x = g.useReg(ins.a, Masm.scratchOp0), y = g.useReg(ins.b, Masm.scratchOp1);
		g.callHelperSaving(JitA64.H_STR_ADD_INT, [Reg(x), RegPlus32(y, 0), I32(ins.imm)]);
		g.putGpr(ins.id, Masm.helperRet);
	}

	static inline function strAddStr(g:SsaGen, ins:SsaInst) {
		var x = g.useReg(ins.a, Masm.scratchOp0), y = g.useReg(ins.b, Masm.scratchOp1);
		g.callHelperSaving(JitA64.H_STR_ADD_STR, [Reg(x), Reg(y)]);
		g.putGpr(ins.id, Masm.helperRet);
	}

	static inline function strAdd3(g:SsaGen, ins:SsaInst) {
		var x = g.useReg(ins.a, Masm.scratchOp0), y = g.useReg(ins.b, Masm.scratchOp1);
		var z = g.useReg(ins.c, Masm.scratchOp2);
		g.callHelperSaving(JitA64.H_STR_ADD3, [Reg(x), Reg(y), Reg(z)]);
		g.checkExc();
		g.putGpr(ins.id, Masm.helperRet);
	}

	// Helper hid of the values a, b (and c with three: RX_EXEC_FAST is a regexp's exec of a string,
	// STR_REPLACE_FAST a string's replace): may run JS, so may throw
	static inline function callValHelper(g:SsaGen, ins:SsaInst, hid:Int, three:Bool) {
		var x = g.useReg(ins.a, Masm.scratchOp0), y = g.useReg(ins.b, Masm.scratchOp1);
		if (three) g.callHelperArgs(hid, [Reg(x), Reg(y), Reg(g.useReg(ins.c, Masm.scratchOp2))]);
		else g.callHelperArgs(hid, [Reg(x), Reg(y)]);
		g.checkExc();
		g.putGpr(ins.id, Masm.helperRet);
	}

	// Slot imm of the object a (an Obj*): inline, or in its overflow array
	static inline function loadSlot(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		loadSlotOf(g, d, g.useRegFor(ins.a, d), ins.imm);
		g.putGpr(ins.id, d);
	}

	// Slot imm of the object a = b, with the write barrier; imm2 > 0: a store that adds the slot, the
	// object's shape becomes imm64 (of id imm2)
	static inline function storeSlot(g:SsaGen, ins:SsaInst) {
		var o = g.useReg(ins.a, Masm.scratchOp0), v = g.useReg(ins.b, Masm.scratchOp1);
		var t = Masm.scratchPtr;
		if (ins.imm < Val.OBJ_INLINE_N) {
			g.storePtr(o, Val.OBJ_INLINE + ins.imm * 8, v);
		} else {
			g.loadPtr(t, o, Val.OBJ_OVERFLOW);
			g.storePtr(t, (ins.imm - Val.OBJ_INLINE_N) * 8, v);
		}
		if (ins.imm2 > 0) {
			g.movePtrImm(t, ins.imm64);
			g.storePtr(o, Val.OBJ_SHAPE, t);
			g.store32Imm(o, Val.OBJ_SHAPE_ID, ins.imm2);
		}
		writeBarrier(g, o, ins.b, ins.a, v);
	}

	// Global imm (slot imm of the globals object), deopting on the hole unless imm2 == 1 (known set)
	static inline function loadGlob(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.loadPtr(d, g.globalsReg(), ins.imm * 8);
		if (ins.imm2 == 0) g.branchPtrImm(EQ, d, Val.HOLE(), g.deoptLabel(ins));
		g.putGpr(ins.id, d);
	}

	// Global imm = a where the global's whole state byte (at GLOB_STATE_OFF - imm; the accessor and
	// read-only bits are its high bits) is GLOB_MANY, else deopt (the interpreter's SET_GLOB). No
	// write barrier: the globals are a root of every collection (Gc).
	static inline function storeGlob(g:SsaGen, ins:SsaInst) {
		var v = g.useReg(ins.a, Masm.scratchOp0);
		var gl = g.globalsReg();
		g.branch8(NE, gl, Ir.GLOB_STATE_OFF - ins.imm, Ir.GLOB_MANY, g.deoptLabel(ins));
		g.storePtr(gl, ins.imm * 8, v);
	}

	// The cell of upvalue k of the function fnId (-1: this frame's), in scratchPtr
	static inline function upvalCell(g:SsaGen, fnId:Int, k:Int):Int {
		var p = Masm.scratchPtr;
		var f = p;
		if (fnId >= 0) g.untagKnown(p, g.useReg(fnId, p), 6);
		else f = g.frameFnReg(p);
		g.loadPtr(p, f, Val.FN_UPVALS);
		g.loadPtr(p, p, k * 8);
		return p;
	}

	// Upvalue imm of the function a (-1: this frame's)
	static inline function loadUpval(g:SsaGen, ins:SsaInst) {
		var p = upvalCell(g, ins.a, ins.imm);
		var d = g.defReg(ins.id);
		g.loadPtr(d, p, 0);
		g.putGpr(ins.id, d);
	}

	// Upvalue imm of the function b (-1: this frame's) = a, with the write barrier on its cell
	static inline function storeUpval(g:SsaGen, ins:SsaInst) {
		var v = g.useReg(ins.a, Masm.scratchOp0);
		var p = upvalCell(g, ins.b, ins.imm);
		g.storePtr(p, 0, v);
		writeBarrier(g, p, ins.a);
	}

	// A new cell holding a: bump-allocated from the young generation (H_CONST_HEAP_CTL: its bump pointer
	// at HCTL_BUMP == 0, its limit at HCTL_LIMIT == 8), else by H_NEW_CELL (the caller-saved registers kept)
	static inline function newCell(g:SsaGen, ins:SsaInst) {
		var ctl = Masm.scratchPtr, p = Masm.scratchOp0, t = Masm.scratchOp1;
		var slow = g.newLabel(), done = g.newLabel();
		g.loadHelperSlot(ctl, JitA64.H_CONST_HEAP_CTL);
		g.bumpAlloc(p, ctl, Val.GC_CELL_ALLOC, t, slow);
		g.movePtrImm(t, ((Val.GC_CELL : I64) << 32) | (Val.GC_CELL_ALLOC : I64));
		g.storePtr(p, 0, t);
		g.storePtr(p, Val.GC_HDR, g.useReg(ins.a, t));
		g.add64Imm(p, p, Val.GC_HDR);
		var d = g.defReg(ins.id);
		g.tagPtr(d, p, 7);
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperSaving(JitA64.H_NEW_CELL, [Reg(g.useReg(aId, Masm.scratchOp0))]);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// The value in the cell a, a = b (with the write barrier)
	static inline function loadCell(g:SsaGen, ins:SsaInst) {
		var p = Masm.scratchOp1;
		g.untagKnown(p, g.useReg(ins.a, p), 7);
		var d = g.defReg(ins.id);
		g.loadPtr(d, p, 0);
		g.putGpr(ins.id, d);
	}

	static inline function storeCell(g:SsaGen, ins:SsaInst) {
		var p = Masm.scratchOp1;
		g.untagKnown(p, g.useReg(ins.a, p), 7);
		var v = g.useReg(ins.b, Masm.scratchOp2);
		g.storePtr(p, 0, v);
		writeBarrier(g, p, ins.b, ins.a, v);
	}

	// `arguments` never made (its uses read the frame): undefined
	static inline function virtualArgs(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.movePtrImm(d, Val.UNDEF());
		g.putGpr(ins.id, d);
	}

	// arguments.length: the count in the frame's register vaLenReg (its low 32 bits)
	static inline function argsLen(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		g.load32(d, g.frameRegsReg(d), g.fn.p.vaLenReg * 8);
		g.putGpr(ins.id, d);
	}

	// arguments[a]: the frame's register vaBaseReg + a when a is below the count, else undefined
	static inline function argsGet(g:SsaGen, ins:SsaInst) {
		var i = g.useIndex(ins.a, Masm.scratchOp1);
		var r = g.frameRegsReg(Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var oob = g.newLabel(), done = g.newLabel();
		g.branch32RM(HS, i, r, g.fn.p.vaLenReg * 8, oob);
		g.loadPtrIndex(d, r, i, g.fn.p.vaBaseReg * 8);
		g.jump(done);
		g.bind(oob);
		g.movePtrImm(d, Val.UNDEF());
		g.bind(done);
		g.putGpr(ins.id, d);
	}

	// The PropIC imm of icProto (inlined code's), else of this function
	static inline function propIc(g:SsaGen, ins:SsaInst):Ptr {
		var ip = ins.icProto != null ? ins.icProto : g.fn.p;
		return ip.propIcs.add(ins.imm * Val.PIC_SIZE);
	}

	// The ElemIC imm, the same way
	static inline function elemIc(g:SsaGen, ins:SsaInst):Ptr {
		var ip = ins.icProto != null ? ins.icProto : g.fn.p;
		return ip.elemIcs.add(ins.imm * Val.EIC_SIZE);
	}

	// Where a PropIC's way w starts: its shape id, slot (+ 4) and value or shape (+ 8)
	static inline function wayOff(w:Int):Int return Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;

	// d = slot sl of the object obj (an Obj*): inline, or in its overflow array (through d; d may be obj)
	static inline function loadSlotOf(g:SsaGen, d:Int, obj:Int, sl:Int) {
		if (sl < Val.OBJ_INLINE_N) {
			g.loadPtr(d, obj, Val.OBJ_INLINE + sl * 8);
		} else {
			g.loadPtr(d, obj, Val.OBJ_OVERFLOW);
			g.loadPtr(d, d, (sl - Val.OBJ_INLINE_N) * 8);
		}
	}

	// to l if the constants epoch is not ep (through t)
	static inline function branchConstEpoch(g:SsaGen, t:Int, ep:Int, l:Int) {
		g.loadHelperSlot(t, JitA64.H_CONST_EPOCH_PTR);
		g.branch32(NE, t, 0, ep, l);
	}

	// Property imm of the object a by its PropIC's ways (at most PIC_MAX_WAYS; a way: a slot, or a
	// constant the frontend pinned and guarded by GUARD_EPOCH); any other shape deopts. imm2 == 2: a is
	// the Obj* of a guard that found its shape among sids, all but the last tested here.
	static inline function getPropPoly(g:SsaGen, ins:SsaInst) {
		var ic = propIc(g, ins);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
		var d = g.defReg(ins.id);
		var sid = Masm.scratchVal;
		var done = g.newLabel();
		if (ins.imm2 == 2) {
			var obj = g.useRegFor(ins.a, d);
			var n = ins.sids.length;
			if (n > 1) g.load32(sid, obj, Val.OBJ_SHAPE_ID);
			for (k in 0...n) {
				var w = 0;
				while (Mem.getI32(ic, wayOff(w)) != ins.sids[k]) w++;
				var next = g.newLabel();
				if (k < n - 1) g.branch32RI(NE, sid, ins.sids[k], next);
				polyWay(g, d, obj, ic, w);
				if (k < n - 1) {
					g.jump(done);
					g.bind(next);
				}
			}
		} else {
			var deopt = g.deoptLabel(ins);
			g.untagChecked(d, g.useRegFor(ins.a, d), 4, deopt);
			g.load32(sid, d, Val.OBJ_SHAPE_ID);
			for (w in 0...cnt) {
				var last = w == cnt - 1;
				var next = last ? deopt : g.newLabel();
				g.branch32RI(NE, sid, Mem.getI32(ic, wayOff(w)), next);
				polyWay(g, d, d, ic, w);
				if (!last) {
					g.jump(done);
					g.bind(next);
				}
			}
		}
		g.bind(done);
		g.putGpr(ins.id, d);
	}

	// d = way w's value for the object obj: its slot, or (slot < 0) its constant (d may be obj)
	static inline function polyWay(g:SsaGen, d:Int, obj:Int, ic:Ptr, w:Int) {
		var sl = Mem.getI32(ic, wayOff(w) + 4);
		if (sl < 0) g.movePtrImm(d, Mem.getI64(ic, wayOff(w) + 8));
		else loadSlotOf(g, d, obj, sl);
	}

	// H_GET_PROP(a, ic), H_SET_PROP(a, ic, b): a property by the runtime (may run JS, so may throw); the
	// result in helperRet
	static inline function getPropHelper(g:SsaGen, aId:Int, ic:Ptr) {
		g.callHelperArgs(JitA64.H_GET_PROP, [Reg(g.useReg(aId, Masm.scratchOp0)), I64(ic.toI64())]);
		g.checkExc();
	}

	static inline function setPropHelper(g:SsaGen, aId:Int, bId:Int, ic:Ptr) {
		var x = g.useReg(aId, Masm.scratchOp0), v = g.useReg(bId, Masm.scratchOp1);
		g.callHelperArgs(JitA64.H_SET_PROP, [Reg(x), I64(ic.toI64()), Reg(v)]);
		g.checkExc();
	}

	// Property imm of a by its PropIC (a call: the caller-saved registers are free). Inline: for 1 to
	// PIC_MAX_WAYS ways, an object's own slot by shape, and constants found on the prototypes (while the
	// constants epoch holds) of a dictionary-mode object by its root shape, of an object by shape, of an
	// array without flags, a string and a function (by its own properties' shape or proto id), and a
	// function's own slot; a function's `prototype` once made. Anything else by H_GET_PROP.
	static function getPropIc(g:SsaGen, ins:SsaInst) {
		var ic = propIc(g, ins);
		var isProto = Mem.getPtr(ic, Val.PIC_NAME) == Rt.sPrototype;
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		var hasObj = false, hasArr = false, hasStr = false, hasFn = false;
		var arrVal:I64 = 0, strVal:I64 = 0;
		if (!isProto && cnt >= 1 && cnt <= Val.PIC_MAX_WAYS) for (w in 0...cnt) {
			var ws = Mem.getI32(ic, wayOff(w)), sl = Mem.getI32(ic, wayOff(w) + 4);
			if (ws > 0 || ws <= -100000000) hasObj = true;
			else if (ws == -5 && sl == -1) { hasArr = true; arrVal = Mem.getI64(ic, wayOff(w) + 8); }
			else if (ws == -3 && sl == -1) { hasStr = true; strVal = Mem.getI64(ic, wayOff(w) + 8); }
			else if (ws == -6 || (ws <= -10000 && ws > -100000000) || (ws < -1000 && ws > -10000)) hasFn = true;
		}
		if (!isProto && !hasObj && !hasArr && !hasStr && !hasFn) {
			getPropHelper(g, ins.a, ic);
			g.putGpr(ins.id, Masm.helperRet);
			return;
		}
		// x: the value; p: its Obj*, Arr* or Fn*; t: the epoch's (x may be built there: no way reads x
		// once it has matched)
		var x = g.useReg(ins.a, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var p = Masm.scratchOp2, t = Masm.scratchOp0;
		var slow = g.newLabel(), done = g.newLabel();
		if (isProto) {
			g.branchTag(NE, x, 6, slow);
			g.untagKnown(p, x, 6);
			g.loadPtr(d, p, Val.FN_CTOR_PROTO);
			g.branchTestPtr(EQ, d, slow);
			g.branchPtrImm(EQ, d, Val.NULL(), slow);
		} else {
			var ep = Mem.getI32(ic, Val.PIC_EPOCH);
			if (hasObj) {
				var notObj = g.newLabel(), sid = Masm.scratchOp1, sh = Masm.scratchOp3;
				g.branchTag(NE, x, 4, notObj);
				g.untagKnown(p, x, 4);
				g.load32(sid, p, Val.OBJ_SHAPE_ID);
				for (w in 0...cnt) {
					var ws = Mem.getI32(ic, wayOff(w)), sl = Mem.getI32(ic, wayOff(w) + 4);
					if (ws <= 0 && ws > -100000000) continue;
					var next = g.newLabel();
					if (ws <= -100000000) {
						// a dictionary-mode object (shape id 0) of root shape -100000000 - ws
						g.branchTest32R(NE, sid, next);
						g.loadPtr(sh, p, Val.OBJ_OVERFLOW);
						g.branchTestPtr(EQ, sh, next);
						g.branch32(NE, sh, Val.SH_ID, -100000000 - ws, next);
						icConst(g, d, t, Mem.getI64(ic, wayOff(w) + 8), ep, slow, done);
					} else {
						g.branch32RI(NE, sid, ws, next);
						if (sl >= 0) {
							loadSlotOf(g, d, p, sl);
							g.jump(done);
						} else if (sl == -1) {
							icConst(g, d, t, Mem.getI64(ic, wayOff(w) + 8), ep, slow, done);
						}
					}
					g.bind(next);
				}
				g.jump(slow);
				g.bind(notObj);
			}
			if (hasArr) {
				var notArr = g.newLabel();
				g.branchTag(NE, x, 5, notArr);
				g.untagKnown(p, x, 5);
				g.branchTest32(NE, p, Val.ARR_FLAGS, slow);
				icConst(g, d, t, arrVal, ep, slow, done);
				g.bind(notArr);
			}
			if (hasStr) {
				var notStr = g.newLabel();
				g.branchTag(NE, x, 3, notStr);
				icConst(g, d, t, strVal, ep, slow, done);
				g.bind(notStr);
			}
			if (hasFn) {
				// props: the function's own properties (an Obj*, or 0); proto: its prototype slot, as t
				var notFn = g.newLabel(), props = Masm.scratchOp3, proto = t;
				g.branchTag(NE, x, 6, notFn);
				g.untagKnown(p, x, 6);
				g.loadPtr(props, p, Val.FN_PROPS);
				for (w in 0...cnt) {
					var ws = Mem.getI32(ic, wayOff(w)), sl = Mem.getI32(ic, wayOff(w) + 4);
					var v = Mem.getI64(ic, wayOff(w) + 8);
					var next = g.newLabel();
					if (ws == -6 && sl >= 0) {
						// an own property (the value's low 32 bits: the properties' shape id)
						g.branchTestPtr(EQ, props, next);
						g.branch32(NE, props, Val.OBJ_SHAPE_ID, v.toInt(), next);
						loadSlotOf(g, d, props, sl);
						g.jump(done);
					} else if (ws == -6 && sl == -1) {
						// no own properties and no prototype object
						g.branchTestPtr(NE, props, next);
						g.loadPtr(proto, p, Val.FN_PROTO);
						g.branchPtrImm(NE, proto, Val.NULL(), next);
						icConst(g, d, t, v, ep, slow, done);
					} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
						// own properties of shape -10000 - ws and no prototype object
						g.branchTestPtr(EQ, props, next);
						g.branch32(NE, props, Val.OBJ_SHAPE_ID, -10000 - ws, next);
						g.loadPtr(proto, p, Val.FN_PROTO);
						g.branchPtrImm(NE, proto, Val.NULL(), next);
						icConst(g, d, t, v, ep, slow, done);
					} else if (ws < -1000 && ws > -10000 && sl == -1) {
						// a function of proto id ws + 1000
						g.branch32(NE, p, Val.FN_PROTO_ID, ws + 1000, next);
						icConst(g, d, t, v, ep, slow, done);
					}
					g.bind(next);
				}
				g.bind(notFn);
			}
			g.jump(slow);
		}
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a;
		g.outOfLine(() -> {
			g.bind(slow);
			getPropHelper(g, aId, ic);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// d = v, a constant the code embeds (pinned), while the constants epoch is still ep (else to slow;
	// through t), then to done
	static function icConst(g:SsaGen, d:Int, t:Int, v:I64, ep:Int, slow:Int, done:Int) {
		branchConstEpoch(g, t, ep, slow);
		Gc.jitPinnedVals.push(v);
		g.movePtrImm(d, v);
		g.jump(done);
	}

	// Property imm of a = b by its PropIC's 1 to 4 ways (a call: the caller-saved registers are free):
	// an object of a way's shape stores into the slot (a way with a shape to move to: an inline slot it
	// adds), with the write barrier; a way to a tracked field (Heap.fieldTypes) only a value of its type.
	// Anything else by H_SET_PROP.
	static function setPropIc(g:SsaGen, ins:SsaInst) {
		var ic = propIc(g, ins);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		if (cnt < 1 || cnt > 4) {
			setPropHelper(g, ins.a, ins.b, ic);
			return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		var p = Masm.scratchOp2, sid = Masm.scratchOp1, t = Masm.scratchOp3;
		var x = g.useReg(ins.a, Masm.scratchOp0);
		g.branchTag(NE, x, 4, slow);
		g.untagKnown(p, x, 4);
		g.load32(sid, p, Val.OBJ_SHAPE_ID);
		var v = g.useReg(ins.b, Masm.scratchOp0);
		for (w in 0...cnt) {
			var ws = Mem.getI32(ic, wayOff(w)), sl = Mem.getI32(ic, wayOff(w) + 4);
			var dstSh = Mem.getPtr(ic, wayOff(w) + 8);
			if (ws <= 0 || sl < 0) continue;
			if (!dstSh.isNull() && sl >= Val.OBJ_INLINE_N) continue;
			var ft = (ws & Val.Heap.FT_WAY_BIT) != 0 ? Val.Heap.wayFieldType(ws, sl, dstSh) : Val.Heap.FT_GENERIC;
			if (ft == Val.Heap.FT_NONE) continue;
			var next = g.newLabel();
			g.branch32RI(NE, sid, ws & ~Val.Heap.FT_WAY_BIT, next);
			if (ft == Val.Heap.FT_INT) {
				g.branchInt(false, v, slow);
			} else if (ft > 0) {
				// an object of shape ft
				g.untagChecked(t, v, 4, slow);
				g.branch32(NE, t, Val.OBJ_SHAPE_ID, ft, slow);
			}
			if (sl < Val.OBJ_INLINE_N) {
				g.storePtr(p, Val.OBJ_INLINE + sl * 8, v);
			} else {
				g.loadPtr(t, p, Val.OBJ_OVERFLOW);
				g.storePtr(t, (sl - Val.OBJ_INLINE_N) * 8, v);
			}
			if (!dstSh.isNull()) {
				g.movePtrImm(t, dstSh.toI64());
				g.storePtr(p, Val.OBJ_SHAPE, t);
				g.store32Imm(p, Val.OBJ_SHAPE_ID, Mem.getI32(dstSh, Val.SH_ID));
			}
			writeBarrier(g, p, ins.b);
			g.jump(done);
			g.bind(next);
		}
		g.jump(slow);
		g.bind(done);
		var aId = ins.a, bId = ins.b;
		g.outOfLine(() -> {
			g.bind(slow);
			setPropHelper(g, aId, bId, ic);
			g.jump(done);
		});
	}

	// The length of an array or a string a, else by H_GET_LEN (a call)
	static inline function getLenIc(g:SsaGen, ins:SsaInst) {
		var x = g.useReg(ins.a, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		var t = Masm.scratchOp1;
		var notArr = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		g.loadTag(t, x);
		g.branchTagIn(NE, t, 5, notArr);
		g.untagKnown(d, x, 5);
		g.load32(d, d, Val.ARR_LEN);
		g.boxInt32Zx(d, d);
		g.jump(done);
		g.bind(notArr);
		g.branchTagIn(NE, t, 3, slow);
		g.untagKnown(d, x, 3);
		g.load32(d, d, Val.STR_LEN);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperArgs(JitA64.H_GET_LEN, [Reg(g.useReg(aId, Masm.scratchOp0))]);
			g.checkExc();
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// H_GET_ELEM(a, b, eic), H_SET_ELEM(a, b, c, eic): an element by the runtime (may run JS, so may
	// throw); the result in helperRet
	static inline function getElemHelper(g:SsaGen, aId:Int, bId:Int, eic:Ptr) {
		var x = g.useReg(aId, Masm.scratchOp0), k = g.useReg(bId, Masm.scratchOp1);
		g.callHelperArgs(JitA64.H_GET_ELEM, [Reg(x), Reg(k), I64(eic.toI64())]);
		g.checkExc();
	}

	static inline function setElemHelper(g:SsaGen, aId:Int, bId:Int, cId:Int, eic:Ptr) {
		var x = g.useReg(aId, Masm.scratchOp0), k = g.useReg(bId, Masm.scratchOp1);
		var v = g.useReg(cId, Masm.scratchOp2);
		g.callHelperArgs(JitA64.H_SET_ELEM, [Reg(x), Reg(k), Reg(v), I64(eic.toI64())]);
		g.checkExc();
	}

	// a[b] by its ElemIC (a call: the caller-saved registers are free). Inline: an array the IC saw (no
	// keyed object), b an int or an integral double, within its length, of any kind but a typed array's
	// (a hole goes the slow way); a dictionary-mode object's dense element at an int b. Anything else by
	// H_GET_ELEM.
	static function getElemIc(g:SsaGen, ins:SsaInst) {
		var eic = elemIc(g, ins);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var isArr = kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0;
		if (!isArr && (kinds & Val.EIC_BIT_OBJ_INT) == 0) {
			getElemHelper(g, ins.a, ins.b, eic);
			g.putGpr(ins.id, Masm.helperRet);
			return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		var x = g.useReg(ins.a, Masm.scratchOp0);
		var d = g.defReg(ins.id);
		// i: the index; p: the Arr* or Obj*, then its elements; k: the kind or capacity
		var i = Masm.scratchOp1, p = Masm.scratchOp2, k = Masm.scratchOp3;
		if (isArr) {
			var notInt = g.newLabel(), notVal = g.newLabel(), isHi = g.newLabel();
			g.branchTag(NE, x, 5, slow);
			g.unboxIndex(i, g.useReg(ins.b, i), slow);
			g.untagKnown(p, x, 5);
			g.branch32RM(HS, i, p, Val.ARR_LEN, slow);
			g.load32(k, p, Val.ARR_KIND);
			g.loadPtr(p, p, Val.ARR_DATA);
			g.branchTest32R(NE, k, notInt);
			g.load32Index(d, p, i);
			g.boxInt32Zx(d, d);
			g.jump(done);
			g.bind(notInt);
			g.branch32RI(HI, k, Val.ELEM_VAL, notVal); // ELEM_DBL and ELEM_VAL: the value's bits
			g.loadPtrIndex(d, p, i);
			g.jump(done);
			g.bind(notVal);
			g.branch32RI(EQ, k, Val.ELEM_HOLEY_INT, isHi);
			g.branch32RI(HI, k, Val.ELEM_HOLEY_DBL, slow); // ELEM_HOLEY and ELEM_HOLEY_DBL
			g.loadPtrIndex(d, p, i);
			g.branchPtrImm(EQ, d, Val.HOLE(), slow);
			g.outOfLine(() -> {
				g.bind(isHi);
				g.load32Index(d, p, i);
				g.branch32RI(EQ, d, Val.HOLE_I32, slow);
				g.boxInt32Zx(d, d);
				g.jump(done);
			});
		} else {
			var s = g.useReg(ins.b, i);
			g.branchTag(NE, x, 4, slow);
			g.branchInt(false, s, slow);
			i = g.zextIndex(s, i);
			g.untagKnown(p, x, 4);
			dictElements(g, k, p, i, slow);
			g.loadPtrIndex(d, k, i);
			g.branchPtrImm(EQ, d, Val.HOLE(), slow);
		}
		g.bind(done);
		g.putGpr(ins.id, d);
		var aId = ins.a, bId = ins.b;
		g.outOfLine(() -> {
			g.bind(slow);
			getElemHelper(g, aId, bId, eic);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// e = the elements of the object p (an Obj*) where it is a dictionary-mode object (shape id 0), not
	// a prototype object (OBJ_CAP's bit 30), with the index i below their capacity (OBJ_CAP's low bits);
	// else to slow
	static inline function dictElements(g:SsaGen, e:Int, p:Int, i:Int, slow:Int) {
		g.branchTest32(NE, p, Val.OBJ_SHAPE_ID, slow);
		g.load32(e, p, Val.OBJ_CAP);
		g.branchTestMask32(NE, e, 0x40000000, slow);
		g.cmp32(i, e);
		g.branchFlags(HS, slow);
		g.loadPtr(e, p, Val.OBJ_OVERFLOW);
	}

	// a[b] = c by its ElemIC (a call: the caller-saved registers are free). Inline: an array the IC saw,
	// b an int or an integral double, within its length or at it (appending where the capacity allows:
	// an int to ELEM_INT, an int but HOLE_I32 to ELEM_HOLEY_INT, anything to ELEM_VAL and ELEM_HOLEY);
	// within it: an int to ELEM_INT, a double or an int (converted) to ELEM_DBL, anything to ELEM_VAL and
	// ELEM_HOLEY, an int but HOLE_I32 to ELEM_HOLEY_INT, a double to ELEM_HOLEY_DBL, which anything else
	// turns ELEM_HOLEY; a dictionary-mode object's dense element at an int b. With the write barrier
	// where a value may be a reference. Anything else by H_SET_ELEM.
	static function setElemIc(g:SsaGen, ins:SsaInst) {
		var eic = elemIc(g, ins);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var isArr = kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0;
		if (!isArr && (kinds & Val.EIC_BIT_OBJ_INT) == 0) {
			setElemHelper(g, ins.a, ins.b, ins.c, eic);
			return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		var x = g.useReg(ins.a, Masm.scratchOp0);
		// p: the Arr* or Obj* (x is then free); i: the index; v: the value; t: the length, kind,
		// capacity or elements
		var p = Masm.scratchOp0, i = Masm.scratchOp1, t = Masm.scratchOp3;
		var v = -1;
		if (isArr) {
			var inBounds = g.newLabel();
			g.branchTag(NE, x, 5, slow);
			g.unboxIndex(i, g.useReg(ins.b, i), slow);
			g.untagKnown(p, x, 5);
			v = g.useReg(ins.c, Masm.scratchOp2);
			g.load32(t, p, Val.ARR_LEN);
			g.cmp32(i, t);
			g.branchFlags(LO, inBounds);
			// at the length: an append where there is room
			g.branchFlags(NE, slow);
			g.branch32RM(HS, i, p, Val.ARR_CAP, slow);
			var appNotInt = g.newLabel(), appNotHi = g.newLabel();
			g.load32(t, p, Val.ARR_KIND);
			g.branchTest32R(NE, t, appNotInt);
			g.branchInt(false, v, slow);
			arrAppend(g, p, i, v, t, true);
			g.jump(done);
			g.bind(appNotInt);
			g.branch32RI(NE, t, Val.ELEM_HOLEY_INT, appNotHi);
			g.branchInt(false, v, slow);
			g.branch32RI(EQ, v, Val.HOLE_I32, slow);
			arrAppend(g, p, i, v, t, true);
			g.jump(done);
			g.bind(appNotHi);
			g.branch32RI(LO, t, Val.ELEM_VAL, slow);
			g.branch32RI(HI, t, Val.ELEM_HOLEY, slow);
			g.branchTestBit32(NE, p, Val.ARR_FLAGS, 2, slow); // (Val.ARR_FLAG_SLOW_ELEMS)
			arrAppend(g, p, i, v, t, false);
			writeBarrier(g, p, ins.c);
			g.jump(done);
			// within the length
			var notInt = g.newLabel(), notDbl = g.newLabel(), dblInt = g.newLabel();
			var notHoley = g.newLabel(), notHi = g.newLabel(), hdNonDbl = g.newLabel();
			g.bind(inBounds);
			g.load32(t, p, Val.ARR_KIND);
			g.branchTest32R(NE, t, notInt);
			g.branchInt(false, v, slow);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.store32Index(t, i, v);
			g.jump(done);
			g.bind(notInt);
			g.branch32RI(NE, t, Val.ELEM_DBL, notDbl);
			g.branchDouble(false, v, dblInt);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.storePtrIndex(t, i, v);
			g.jump(done);
			g.bind(dblInt);
			g.branchInt(false, v, slow);
			g.convertInt32ToF64(Masm.scratchF0, v);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.storeF64Index(t, i, Masm.scratchF0);
			g.jump(done);
			g.bind(notDbl);
			g.branch32RI(LO, t, Val.ELEM_VAL, slow);
			g.branch32RI(HI, t, Val.ELEM_HOLEY, notHoley);
			g.branchTestBit32(NE, p, Val.ARR_FLAGS, 2, slow); // (Val.ARR_FLAG_SLOW_ELEMS)
			g.loadPtr(t, p, Val.ARR_DATA);
			g.storePtrIndex(t, i, v);
			writeBarrier(g, p, ins.c);
			g.jump(done);
			g.bind(notHoley);
			g.branch32RI(NE, t, Val.ELEM_HOLEY_INT, notHi);
			g.branchInt(false, v, slow);
			g.branch32RI(EQ, v, Val.HOLE_I32, slow);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.store32Index(t, i, v);
			g.jump(done);
			g.bind(notHi);
			g.branch32RI(NE, t, Val.ELEM_HOLEY_DBL, slow);
			g.branchDouble(false, v, hdNonDbl);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.storePtrIndex(t, i, v);
			g.jump(done);
			g.bind(hdNonDbl);
			g.store32Imm(p, Val.ARR_KIND, Val.ELEM_HOLEY);
			g.loadPtr(t, p, Val.ARR_DATA);
			g.storePtrIndex(t, i, v);
			writeBarrier(g, p, ins.c);
		} else {
			var s = g.useReg(ins.b, i);
			g.branchTag(NE, x, 4, slow);
			g.branchInt(false, s, slow);
			i = g.zextIndex(s, i);
			g.untagKnown(p, x, 4);
			v = g.useReg(ins.c, Masm.scratchOp2);
			dictElements(g, t, p, i, slow);
			g.storePtrIndex(t, i, v);
			writeBarrier(g, p, ins.c);
		}
		g.bind(done);
		var aId = ins.a, bId = ins.b, cId = ins.c;
		g.outOfLine(() -> {
			g.bind(slow);
			setElemHelper(g, aId, bId, cId, eic);
			g.jump(done);
		});
	}

	// Element i (the array p's length) = v, an int32 (as32) or a value, and the length i + 1 (through t;
	// i is clobbered)
	static inline function arrAppend(g:SsaGen, p:Int, i:Int, v:Int, t:Int, as32:Bool) {
		g.loadPtr(t, p, Val.ARR_DATA);
		if (as32) g.store32Index(t, i, v) else g.storePtrIndex(t, i, v);
		g.add32Imm(i, i, 1);
		g.store32(p, Val.ARR_LEN, i);
	}

	// The function a CONST_VAL holds, else 0
	public static function constFnOf(fn:SsaFunc, id:Int):I64 {
		if (id < 0) return 0;
		var c = fn.insts[id];
		return c.op == SsaOp.CONST_VAL && Val.isFn(c.imm64) ? c.imm64 : (0 : I64);
	}

	// The young generation's control block (H_CONST_HEAP_CTL's: its bump pointer at HCTL_BUMP == 0, its
	// limit at HCTL_LIMIT == 8), a constant, into d
	static inline function heapCtl(g:SsaGen, d:Int) g.movePtrConst(d, Heap.ctl.toI64());

	// A GC header: the allocation's size and its kind
	static inline function gcHeader(size:Int, kind:Int):I64 return (size : I64) | ((kind : I64) << 32);

	// The values vals into the stack area at off (SsaGen.pushValues), an I32 one boxed
	static function storeValues(g:SsaGen, vals:Array<Int>, off:Int) {
		for (i in 0...vals.length) {
			var v = vals[i];
			var r = g.useReg(v, Masm.scratchOp0);
			if (g.fn.insts[v].rep == SsaRep.I32) {
				g.boxInt32(Masm.scratchOp0, r, v);
				r = Masm.scratchOp0;
			}
			g.storeStack(off + i * 8, r);
		}
	}

	// A new object with imm inline slots (2, 8, else 4) of their root shape: bump-allocated from the young
	// generation (p is the allocation, its header at 0), else by H_NEW_OBJ_N (the caller-saved registers
	// kept)
	static inline function newObj(g:SsaGen, ins:SsaInst) {
		var inlN = ins.imm == 2 || ins.imm == 8 ? ins.imm : 4;
		var size = Val.objAllocSize(inlN);
		var rsh = inlN == 2 ? Heap.rootShape2 : (inlN == 8 ? Heap.rootShape8 : Heap.rootShape);
		var ctl = Masm.scratchPtr, p = Masm.scratchOp0, t = Masm.scratchOp1;
		var o = Val.GC_HDR;
		var slow = g.newLabel(), done = g.newLabel();
		heapCtl(g, ctl);
		g.bumpAlloc(p, ctl, size, t, slow);
		g.movePtrImm(t, gcHeader(size, Val.GC_OBJ));
		g.storePtr(p, 0, t);
		g.store64Imm(p, o + Val.OBJ_SHAPE_ID, Mem.getI32(rsh, Val.SH_ID)); // and OBJ_CAP 0
		g.movePtrConst(t, rsh.toI64());
		g.storePtrPair(p, o + Val.OBJ_SHAPE, t, -1); // and OBJ_OVERFLOW null
		g.loadHelperSlot(t, JitA64.H_CONST_OBJ_PROTO);
		g.storePtr(p, o + Val.OBJ_PROTO, t);
		var d = g.defReg(ins.id);
		g.addPtrConst(d, p, Val.TAG_OBJ() + (o : I64));
		g.bind(done);
		g.putGpr(ins.id, d);
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperSaving(JitA64.H_NEW_OBJ_N, [I64(Rt.objProto), I32(inlN)]);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// A new array of the values args. Up to ARR_INLINE_VAL_CAP values (ARR_INLINE_INT_CAP ints) are
	// bump-allocated in its inline storage: ints as ELEM_INT (constant pairs as one store), doubles as
	// ELEM_DBL, one value by its kind, else ELEM_VAL; H_NEW_ARR out of line (the caller-saved registers
	// kept). More: H_NEW_ARR (a call the register allocator saw).
	static inline function newArr(g:SsaGen, ins:SsaInst) {
		var fn = g.fn;
		var n = ins.args != null ? ins.args.length : 0;
		var args = n > 0 ? ins.args : [];
		var allInt = n > 0 && n <= Val.ARR_INLINE_INT_CAP;
		var allDbl = n > 0 && n <= Val.ARR_INLINE_VAL_CAP;
		if (allInt || allDbl) {
			for (i in 0...n) {
				var ai = fn.insts[args[i]];
				if (allInt && !(ai.rep == SsaRep.I32 || ai.op == SsaOp.BOX_I32 || (ai.op == SsaOp.CONST_VAL && Val.isInt(ai.imm64)))) allInt = false;
				if (allDbl && !(ai.op == SsaOp.BOX_F64 || (ai.op == SsaOp.CONST_VAL && Val.isDbl(ai.imm64)))) allDbl = false;
			}
		}
		if (!(allInt || n <= Val.ARR_INLINE_VAL_CAP)) {
			var off = g.pushValues(n, 2);
			storeValues(g, args, off);
			g.callHelperArgs(JitA64.H_NEW_ARR, [StackAddr(off), I32(n)]);
			g.popValues(n, 2);
			g.putGpr(ins.id, Masm.helperRet);
			return;
		}
		var ctl = Masm.scratchPtr, p = Masm.scratchOp0, t = Masm.scratchOp1, t2 = Masm.scratchOp2;
		var o = Val.GC_HDR, e = Val.GC_HDR + Val.ARR_INLINE;
		var slow = g.newLabel(), done = g.newLabel();
		heapCtl(g, ctl);
		g.bumpAlloc(p, ctl, Val.GC_ARR_ALLOC, t, slow);
		g.movePtrImm(t, gcHeader(Val.GC_ARR_ALLOC, Val.GC_ARR));
		g.storePtr(p, 0, t);
		g.add64Imm(t, p, e);
		g.loadHelperSlot(t2, JitA64.H_CONST_ARR_PROTO);
		g.storePtrPair(p, o + Val.ARR_DATA, t, t2); // ARR_DATA, ARR_PROTO
		g.store64Imm(p, o + Val.ARR_PROPS, 0);
		// ARR_LEN and ARR_CAP, ARR_KIND and ARR_FLAGS (0), built in r
		inline function header(len:Int, cap:Int, kind:Int, r:Int) {
			g.movePtrImm(r, (len : I64) | ((cap : I64) << 32));
			if (kind == 0) {
				g.storePtrPair(p, o + Val.ARR_LEN, r, -1);
			} else {
				g.storePtr(p, o + Val.ARR_LEN, r);
				g.store64Imm(p, o + Val.ARR_KIND, kind);
			}
		}
		if (n == 0) {
			header(0, Val.ARR_INLINE_INT_CAP, Val.ELEM_INT, t);
		} else if (allInt) {
			header(n, Val.ARR_INLINE_INT_CAP, Val.ELEM_INT, t);
			inline function isConstI(vid:Int):Bool {
				var vi = fn.insts[vid];
				return vi.op == SsaOp.CONST_I32 || (vi.op == SsaOp.BOX_I32 && fn.insts[vi.a].op == SsaOp.CONST_I32)
					|| (vi.op == SsaOp.CONST_VAL && Val.isInt(vi.imm64));
			}
			inline function constI(vid:Int):I64 {
				var vi = fn.insts[vid];
				var k = vi.op == SsaOp.CONST_I32 ? vi.imm : (vi.op == SsaOp.BOX_I32 ? fn.insts[vi.a].imm : Val.asInt(vi.imm64));
				return ((k : I64) << 32) >>> 32;
			}
			// constants two to a 64-bit store, four to a pair
			inline function constPair(i:Int):I64 return constI(args[i]) | (constI(args[i + 1]) << 32);
			var i = 0;
			while (i < n) {
				if (i + 3 < n && isConstI(args[i]) && isConstI(args[i + 1]) && isConstI(args[i + 2]) && isConstI(args[i + 3])) {
					g.movePtrImm(t, constPair(i));
					g.movePtrImm(t2, constPair(i + 2));
					g.storePtrPair(p, e + i * 4, t, t2);
					i += 4;
				} else if (i + 1 < n && isConstI(args[i]) && isConstI(args[i + 1])) {
					g.store64Imm(p, e + i * 4, constPair(i));
					i += 2;
				} else {
					g.store32(p, e + i * 4, g.useReg(args[i], t));
					i++;
				}
			}
		} else if (allDbl) {
			header(n, Val.ARR_INLINE_VAL_CAP, Val.ELEM_DBL, t);
			for (i in 0...n) g.storePtr(p, e + i * 8, g.useReg(args[i], t));
		} else if (n == 1) {
			var r = g.useReg(args[0], t);
			var notInt = g.newLabel(), isVal = g.newLabel(), elemDone = g.newLabel();
			g.branchInt(false, r, notInt);
			header(1, Val.ARR_INLINE_INT_CAP, Val.ELEM_INT, t2);
			g.store32(p, e, r);
			g.jump(elemDone);
			g.bind(notInt);
			g.movePtrImm(t2, (1 : I64) | ((Val.ARR_INLINE_VAL_CAP : I64) << 32));
			g.storePtr(p, o + Val.ARR_LEN, t2);
			g.storePtr(p, e, r);
			g.branchDouble(false, r, isVal);
			g.store64Imm(p, o + Val.ARR_KIND, Val.ELEM_DBL);
			g.jump(elemDone);
			g.bind(isVal);
			g.store64Imm(p, o + Val.ARR_KIND, Val.ELEM_VAL);
			g.bind(elemDone);
		} else {
			header(n, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, t);
			for (i in 0...n) g.storePtr(p, e + i * 8, g.useReg(args[i], t));
		}
		var d = g.defReg(ins.id);
		g.addPtrConst(d, p, Val.TAG_ARR() + (o : I64));
		g.bind(done);
		g.putGpr(ins.id, d);
		g.outOfLine(() -> {
			g.bind(slow);
			var off = g.pushValues(n, 2);
			storeValues(g, args, off);
			g.callHelperSaving(JitA64.H_NEW_ARR, [n > 0 ? StackAddr(off) : I32(0), I32(n)]);
			g.popValues(n, 2);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// `new` of the function a's object: imm64 its prototype checked by the GUARD_CTOR_PROTO just before
	// (SsaGen.knownCtorProto), else a function (deopt) whose FN_CTOR_PROTO is read; a prototype object
	// with no own shape (sid 0, else deopt) and a root shape (imm != 0: of id imm, else deopt) gives the
	// new object's shape and size. The prototype and root shape seen when compiling are constants, with
	// that path checked first (the other then out of line). Bump-allocated, else H_NEW_OBJ; a prototype
	// not made yet (not an object) H_NEW_CTOR_OBJ makes, unless a root shape was promised (deopt).
	static inline function allocCtorObj(g:SsaGen, ins:SsaInst) {
		var deopt = g.deoptLabel(ins);
		var slowAlloc = g.newLabel(), done = g.newLabel(), generic = g.newLabel();
		var ntConst = constFnOf(g.fn, ins.a);
		var known = g.knownCtorProto != (0 : I64);
		// the prototype (kept for H_NEW_OBJ), the root shape, the allocation, the control block
		var proto = Masm.scratchOp2, sh = Masm.scratchOp1, p = Masm.scratchOp0, ctl = Masm.scratchOp3;
		var o = Val.GC_HDR;
		if (known) {
			g.movePtrConst(proto, g.knownCtorProto);
		} else {
			var nt = Masm.scratchOp1;
			if (ntConst != (0 : I64)) {
				Gc.jitPinnedVals.push(ntConst);
				g.movePtrConst(nt, Val.asPtr(ntConst).toI64());
			} else {
				g.untagChecked(nt, g.useReg(ins.a, Masm.scratchOp0), 6, deopt);
			}
			g.loadPtr(proto, nt, Val.FN_CTOR_PROTO);
		}
		var hint = known ? g.knownCtorProto : SsaOp.ctorProtoHint(g.fn, ins);
		var rsh = SsaOp.ctorRootShape(hint);
		if (!rsh.isNull() && ins.imm != 0 && Mem.getI32(rsh, Val.SH_ID) != ins.imm) rsh = Ptr.nil();
		var d = g.defReg(ins.id);
		if (!rsh.isNull()) {
			var size = Heap.ctorAllocSize(rsh);
			if (!known) g.branchPtrConst(NE, proto, hint, generic);
			g.movePtrConst(ctl, Val.asPtr(hint).toI64());
			g.loadPtr(ctl, ctl, Val.OBJ_OVERFLOW);
			g.branchPtrConst(NE, ctl, rsh.toI64(), generic);
			heapCtl(g, ctl);
			g.bumpAlloc(p, ctl, size, sh, slowAlloc);
			g.movePtrImm(sh, gcHeader(size, Val.GC_OBJ));
			g.storePtr(p, 0, sh);
			g.store64Imm(p, o + Val.OBJ_SHAPE_ID, Mem.getI32(rsh, Val.SH_ID)); // and OBJ_CAP 0
			g.movePtrConst(sh, rsh.toI64());
			g.storePtrPair(p, o + Val.OBJ_SHAPE, sh, -1); // and OBJ_OVERFLOW null
			g.storePtr(p, o + Val.OBJ_PROTO, proto);
			g.addPtrConst(d, p, Val.TAG_OBJ() + (o : I64));
			g.bind(done);
			g.putGpr(ins.id, d);
		}
		var lazyProto = known || ins.imm != 0 ? deopt : g.newLabel();
		var imm = ins.imm;
		var emitGeneric = () -> {
			g.bind(generic);
			objFromProto(g, d, p, proto, sh, ctl, imm, lazyProto, deopt, slowAlloc);
		};
		if (rsh.isNull()) {
			emitGeneric();
			g.bind(done);
			g.putGpr(ins.id, d);
		} else {
			g.outOfLine(() -> {
				emitGeneric();
				g.jump(done);
			});
		}
		g.outOfLine(() -> {
			g.bind(slowAlloc);
			g.callHelperSaving(JitA64.H_NEW_OBJ, [Reg(proto)]);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
		var aId = ins.a;
		if (lazyProto != deopt) g.outOfLine(() -> {
			g.bind(lazyProto);
			g.callHelperSaving(JitA64.H_NEW_CTOR_OBJ, [ntConst != (0 : I64) ? I64(ntConst) : Reg(g.useReg(aId, Masm.scratchOp0))]);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// A new object of the root shape (OBJ_OVERFLOW) of the prototype proto, an object of shape id 0 (imm,
	// if not 0: that root shape's id), bump-allocated from the young generation into p, tagged into d: to
	// notObj if proto is no object, fail if it is no such prototype, full if the young generation is
	static function objFromProto(g:SsaGen, d:Int, p:Int, proto:Int, sh:Int, ctl:Int, imm:Int, notObj:Int, fail:Int, full:Int) {
		var o = Val.GC_HDR;
		g.untagChecked(sh, proto, 4, notObj);
		g.branchTest32(NE, sh, Val.OBJ_SHAPE_ID, fail);
		g.loadPtr(sh, sh, Val.OBJ_OVERFLOW);
		g.branchTestPtr(EQ, sh, fail);
		if (imm != 0) g.branch32(NE, sh, Val.SH_ID, imm, fail);
		heapCtl(g, ctl);
		g.bumpAllocLoad(p, ctl, sh, Val.SH_ALLOC_SZ, full);
		g.addPtrConst(ctl, ctl, (Val.GC_OBJ : I64) << 32);
		g.storePtr(p, 0, ctl);
		g.load32(ctl, sh, Val.SH_ID);
		g.storePtr(p, o + Val.OBJ_SHAPE_ID, ctl); // and OBJ_CAP 0
		g.storePtrPair(p, o + Val.OBJ_SHAPE, sh, -1);
		g.storePtr(p, o + Val.OBJ_PROTO, proto);
		g.addPtrConst(d, p, Val.TAG_OBJ() + (o : I64));
	}

	// What `new` gives: a, the value the constructor returned, if it is an object (a function, an array,
	// an object), else b, the object it made
	static inline function ctorRetSel(g:SsaGen, ins:SsaInst) {
		var r = g.useReg(ins.a, Masm.scratchOp0), inst = g.useReg(ins.b, Masm.scratchOp1);
		var d = g.defReg(ins.id);
		g.cmpTagOffset(r, 0x10000 - Val.T_FN, Val.T_OBJ - Val.T_FN);
		g.select(LS, true, d, r, inst);
		g.putGpr(ins.id, d);
	}

	// A new closure of the function proto imm (Vm.makeClosure): its Fn and upvalue array in one bump
	// allocation (p, its header at 0), else by H_NEW_CLOSURE (the caller-saved registers kept); then the
	// upvalues: the captured cells (args, each a proven cell) and this function's own upvalues
	static inline function closure(g:SsaGen, ins:SsaInst) {
		var childP = Ir.protos[ins.imm];
		var nup = childP.closureVars.length;
		var upvAlloc = nup > 0 ? Val.GC_HDR + nup * 8 : 0;
		var size = Val.GC_FN_ALLOC + upvAlloc;
		// the control block, the allocation, its upvalue array, a temporary (x64: the control block's
		// register), the parent's upvalues
		var ctl = Masm.scratchPtr, p = Masm.scratchOp0, up = Masm.scratchOp1, t = Masm.scratchOp2;
		var parent = Masm.scratchOp3;
		var o = Val.GC_HDR;
		var slow = g.newLabel(), fill = g.newLabel();
		heapCtl(g, ctl);
		g.bumpAlloc(p, ctl, size, up, slow);
		g.movePtrImm(t, gcHeader(Val.GC_FN_ALLOC, Val.GC_FN));
		g.storePtr(p, 0, t);
		g.store64Imm(p, o + Val.FN_PROTO_ID, (ins.imm : I64) | ((childP.argCount : I64) << 32)); // and FN_ARITY
		g.movePtrConst(t, childP.meta.toI64());
		g.storePtr(p, o + Val.FN_META, t);
		g.movePtrImm(t, Val.NULL());
		g.storePtrPair(p, o + Val.FN_PROPS, -1, t); // FN_PROPS 0, FN_CTOR_PROTO null
		g.storePtrPair(p, o + Val.FN_CTOR_SHAPE, -1, t); // FN_CTOR_SHAPE 0, FN_PROTO null
		g.storePtr(p, o + Val.FN_HOME, t);
		if (nup > 0) {
			g.movePtrImm(t, gcHeader(upvAlloc, Val.GC_UPVALS));
			g.storePtr(p, o + Val.FN_SIZE, t);
			g.add64Imm(up, p, o + Val.FN_SIZE + o);
			g.storePtr(p, o + Val.FN_UPVALS, up);
		} else {
			g.store64Imm(p, o + Val.FN_UPVALS, 0);
		}
		g.bind(fill);
		var k = 0, parentLoaded = false;
		for (i in 0...nup) {
			var cv = childP.closureVars[i];
			if (cv.isLocal) {
				g.untagKnown(t, g.useReg(ins.args[k++], t), 7);
			} else {
				if (!parentLoaded) {
					g.loadPtr(parent, g.frameFnReg(parent), Val.FN_UPVALS);
					parentLoaded = true;
				}
				g.loadPtr(t, parent, cv.varIdx * 8);
			}
			g.storePtr(up, i * 8, t);
		}
		var d = g.defReg(ins.id);
		g.addPtrConst(d, p, Val.TAG_FN() + (o : I64));
		g.putGpr(ins.id, d);
		var pid = ins.imm;
		g.outOfLine(() -> {
			g.bind(slow);
			g.callHelperSaving(JitA64.H_NEW_CLOSURE, [I32(pid)]);
			g.untagKnown(p, Masm.helperRet, 6);
			if (nup > 0) g.loadPtr(up, p, Val.FN_UPVALS);
			g.add64Imm(p, p, -o);
			g.jump(fill);
		});
	}

	// The callee's fast entry (FM_FAST_ENTRY, JitA64.syncFastEntry) takes cp's this and arguments in
	// registers
	static inline function fastCallable(g:SsaGen, cp:Proto):Bool
		return cp.argCount <= g.fastArgRegs() && !cp.virtualArgs && cp.funcKind == 0;

	// A plain call of cp can go to its code directly: not a class constructor (the call throws), nor one
	// that checks it was called by `new`, nor one that reads new.target, which is undefined in a plain
	// call while a direct call leaves it as the caller's (a constructor's). The runtime (H_CALL,
	// Vm.callValue) does those; Tier 1 and the megamorphic path below (FM_FLAGS) check the same.
	static inline function plainCallable(cp:Proto):Bool
		return !cp.needsNewTarget && !cp.hasCheckCtor && !cp.isClassCtor;

	// this and cp's arguments (args, then undefined) into the fast entry's registers, in parallel
	static function setFastArgs(g:SsaGen, cp:Proto, thisArg:CallArg, args:Array<Int>) {
		var dsts = [], srcs:Array<HelperArg> = [], late:Array<{dst:Int, v:Int}> = []; // v -1: undefined
		function arg(dst:Int, x:CallArg) {
			switch x {
				case InReg(r): dsts.push(dst); srcs.push(Reg(r));
				case Value(v) if (g.fn.loc[v] >= 0): dsts.push(dst); srcs.push(Reg(g.fn.loc[v]));
				case Value(v): late.push({dst: dst, v: v});
				case Undef: late.push({dst: dst, v: -1});
			}
		}
		arg(g.fastArgReg(0), thisArg);
		for (i in 0...cp.argCount) arg(g.fastArgReg(i + 1), i < args.length ? Value(args[i]) : Undef);
		moveArgs(g, dsts, srcs, Masm.scratchPtr);
		var u = -1;
		for (m in late) {
			if (m.v >= 0) g.useRegIn(m.v, m.dst);
			else if (u >= 0) g.movePtr(m.dst, u);
			else { g.movePtrImm(m.dst, Val.UNDEF()); u = m.dst; }
		}
	}

	// A call of cp's standard entry (in callTarget; the callee in callFn) with a register file on the
	// stack: this, the arguments, undefined in the other locals; va: the arguments again for `arguments`
	static function stdCall(g:SsaGen, cp:Proto, thisArg:CallArg, args:Array<Int>, va:Bool) {
		var n = args.length, u = Masm.scratchOp0;
		var off = g.pushValues(cp.numRegs, 4);
		var thisOff = off + cp.thisReg * 8;
		switch thisArg { case InReg(r): g.storeStack(thisOff, r); default: }
		var copyN = n < cp.argCount ? n : cp.argCount;
		for (i in 0...copyN) g.storeStack(off + i * 8, g.useReg(args[i], Masm.scratchOp0));
		var thisUndef = thisArg.match(Undef);
		if (thisUndef || copyN < cp.localCount) g.movePtrImm(u, Val.UNDEF());
		switch thisArg {
			case Value(v): g.storeStack(thisOff, g.useReg(v, Masm.scratchOp2));
			case Undef: g.storeStack(thisOff, u);
			default:
		}
		for (i in copyN...cp.localCount) g.storeStack(off + i * 8, u);
		if (va) {
			for (i in 0...n) g.storeStack(off + (cp.vaBaseReg + i) * 8, g.useReg(args[i], Masm.scratchOp0));
			g.movePtrImm(Masm.scratchOp0, Val.ofInt(n));
			g.storeStack(off + cp.vaLenReg * 8, Masm.scratchOp0);
		}
		g.callStd(SsaGen.callTarget, off);
		g.popValues(cp.numRegs, 4);
	}

	// The call by H_CALL (H_CALL_METH: this in ins.a), the arguments on the stack
	static function callByHelper(g:SsaGen, ins:SsaInst, cic:Ptr, isMeth:Bool) {
		var args = ins.args != null ? ins.args : [], n = args.length;
		var nh = isMeth ? 5 : 4;
		var off = g.pushValues(n, nh);
		storeValues(g, args, off);
		var argp = n > 0 ? StackAddr(off) : I32(0);
		var f = g.useReg(ins.b, Masm.scratchOp1);
		if (isMeth) g.callHelperArgs(JitA64.H_CALL_METH, [Reg(g.useReg(ins.a, Masm.scratchOp0)), Reg(f), argp, I32(n), I64(cic.toI64())]);
		else g.callHelperArgs(JitA64.H_CALL, [Reg(f), argp, I32(n), I64(cic.toI64())]);
		g.popValues(n, nh);
		g.checkExc();
	}

	// A call (imm: its call IC; imm2 1: this in ins.a, 2: fn.call(this, ...)) of the function ins.b: to
	// the 1 to 4 functions the IC saw, by their protoId (no check for a constant callee), through the fast
	// entry, or the standard one with a register file on the stack; a megamorphic site (or fn.call) to
	// any compiled plain function, its register file sized at run time; else, and when that fails, by
	// H_CALL or H_CALL_METH. The result in helperRet.
	static function callIc(g:SsaGen, ins:SsaInst) {
		var fn = g.fn;
		var p = ins.icProto != null ? ins.icProto : fn.p;
		var cic = p.callIcs.add(ins.imm * Val.CIC_SIZE);
		var isMeth = ins.imm2 != 0;
		var isFnCall = ins.imm2 == 2;
		var args = ins.args != null ? ins.args : [], nargs = args.length;
		var tpid = isFnCall ? (Mem.getI32(cic, Val.CIC_SHAPE) - 1) : Mem.getI32(cic, Val.CIC_PID);
		var helperCic = isFnCall ? Ptr.nil() : cic;
		var thisArg = isMeth ? Value(ins.a) : Undef;
		var f = SsaGen.callFn, e = SsaGen.callTarget;
		var slow = g.newLabel(), done = g.newLabel();

		var targets:Array<Int> = [];
		inline function direct(pid:Int):Bool
			return pid >= 0 && pid < Ir.protos.length && (!Ir.protos[pid].virtualArgs || nargs <= 8) && plainCallable(Ir.protos[pid]);
		if (tpid >= 0 && tpid < Ir.protos.length) {
			if (direct(tpid)) targets.push(tpid);
		} else if (!isFnCall && tpid == -2) {
			var pn = Mem.getI32(cic, Val.CIC_POLY_N);
			if (pn >= 2 && pn <= 4) {
				for (i in 0...pn) {
					var pid = Mem.getI32(cic, Val.CIC_POLY_PIDS + i * 4);
					if (direct(pid)) targets.push(pid);
				}
			}
		}
		var isDirectFnCall = isMeth && !isFnCall && tpid == -(Rt.B_FN_CALL + 1) && nargs >= 1 && nargs <= 7;

		if (targets.length > 0) {
			// a constant callee: its code (protoId) is known here and never changes
			var calleeConst = constFnOf(fn, ins.b);
			var knownPid = calleeConst != (0 : I64) ? Mem.getI32(Val.asPtr(calleeConst), Val.FN_PROTO_ID) : -1;
			var pidR = Masm.scratchPtr, fnConst = (0 : I64);
			if (knownPid >= 0 && targets.indexOf(knownPid) >= 0) {
				targets = [knownPid];
				Gc.jitPinnedVals.push(calleeConst);
				fnConst = Val.asPtr(calleeConst).toI64();
			} else {
				knownPid = -1;
				g.untagChecked(f, g.useReg(ins.b, Masm.scratchOp0), 6, slow);
				g.load32(pidR, f, Val.FN_PROTO_ID);
			}
			for (ti in 0...targets.length) {
				var pid = targets[ti];
				var cp = Ir.protos[pid];
				var next = ti + 1 < targets.length ? g.newLabel() : slow;
				if (knownPid < 0) g.branch32RI(NE, pidR, pid, next);
				if (fastCallable(g, cp) && pid == fn.p.id && g.hasFastEntry()) {
					// recursion: straight to this code's own fast entry
					setFastArgs(g, cp, thisArg, args);
					g.callFast(-1, fnConst);
				} else if (fastCallable(g, cp)) {
					// FM_FAST_ENTRY is set whenever FM_ENTRY is (Tier 1 code: JitA64.fastAdapter)
					if (knownPid >= 0) {
						g.movePtrConst(e, cp.meta.add(Val.FM_FAST_ENTRY).toI64());
						g.loadPtr(e, e, 0);
					} else {
						g.loadPtr(e, f, Val.FN_META);
						g.loadPtr(e, e, Val.FM_FAST_ENTRY);
					}
					g.branchTestPtr(EQ, e, slow);
					setFastArgs(g, cp, thisArg, args);
					g.callFast(e, fnConst);
				} else {
					if (knownPid >= 0) g.movePtrConst(f, fnConst);
					g.loadPtr(e, f, Val.FN_META);
					g.loadPtr(e, e, Val.FM_ENTRY);
					g.branchTestPtr(EQ, e, slow);
					stdCall(g, cp, thisArg, args, cp.virtualArgs);
				}
				g.checkExc();
				if (ti + 1 < targets.length) {
					g.jump(done);
					g.bind(next);
				}
			}
		} else if ((!isFnCall && tpid == -2 && nargs <= 6) || isDirectFnCall) {
			// the callee's FnMeta, the frame size and then the arguments' count and this's index, its
			// register file (and a temporary)
			var m = Masm.scratchOp2, t = Masm.scratchOp0, regs = Masm.scratchOp3;
			if (isDirectFnCall) {
				// fn.call(this, ...): ins.b the builtin, ins.a the callee
				g.untagChecked(f, g.useReg(ins.b, t), 6, slow);
				g.branch32(NE, f, Val.FN_PROTO_ID, -(Rt.B_FN_CALL + 1), slow);
			}
			g.untagChecked(f, g.useReg(isDirectFnCall ? ins.a : ins.b, t), 6, slow);
			g.load32(t, f, Val.FN_PROTO_ID);
			g.branchNeg32(t, slow); // a builtin
			g.loadPtr(m, f, Val.FN_META);
			g.branchTest32(NE, m, Val.FM_FLAGS, slow); // a class constructor, or one that reads new.target
			g.loadPtr(e, m, Val.FM_ENTRY);
			g.branchTestPtr(EQ, e, slow); // not compiled yet
			// [old stack pointer | Fn* | FnMeta* | (pad) | register file]
			g.load32(t, m, Val.FM_FRAME_BYTES);
			var off = g.pushFrame(t, 32), regsOff = off + 32;
			g.storeStack(off + 8, f);
			g.storeStack(off + 16, m);
			var cnt = f, i = m, u = t;
			g.stackAddr(regs, regsOff);
			g.load32(cnt, m, Val.FM_LOCAL_CNT);
			var fill = g.newLabel(), filled = g.newLabel();
			g.branchTest32R(EQ, cnt, filled);
			g.movePtrImm(u, Val.UNDEF());
			g.move32Imm(i, 0);
			g.bind(fill);
			g.storePtrIndex(regs, i, u);
			g.add32Imm(i, i, 1);
			g.cmp32(i, cnt);
			g.branchFlags(LO, fill);
			g.bind(filled);
			g.loadStack(m, off + 16);
			var argOff = isDirectFnCall ? 1 : 0;
			if (nargs > argOff) {
				g.load32(cnt, m, Val.FM_ARG_COUNT);
				for (k in 0...nargs - argOff) {
					var skip = g.newLabel();
					g.branch32RI(LS, cnt, k, skip);
					g.storePtr(regs, k * 8, g.useReg(args[argOff + k], t));
					g.bind(skip);
				}
			}
			g.load32(cnt, m, Val.FM_THIS_REG);
			var tv = isDirectFnCall ? args[0] : isMeth ? ins.a : -1;
			if (tv >= 0) g.useRegIn(tv, t) else g.movePtrImm(t, Val.UNDEF());
			g.storePtrIndex(regs, cnt, t);
			g.loadStack(f, off + 8);
			g.loadPtr(e, m, Val.FM_ENTRY);
			g.callStd(e, regsOff);
			g.popFrame(off);
			g.checkExc();
		} else {
			callByHelper(g, ins, helperCic, isMeth);
			g.putGpr(ins.id, Masm.helperRet);
			return;
		}
		g.bind(done);
		g.putGpr(ins.id, Masm.helperRet);
		g.outOfLine(() -> {
			g.bind(slow);
			callByHelper(g, ins, helperCic, isMeth);
			g.jump(done);
		});
	}

	// The call by H_CALL_NEW: the function, new.target and the arguments on the stack
	static function callNewByHelper(g:SsaGen, ins:SsaInst, cic:Ptr) {
		var vals = [ins.a, ins.b].concat(ins.args != null ? ins.args : []), n = vals.length;
		var off = g.pushValues(n, 3);
		storeValues(g, vals, off);
		g.callHelperArgs(JitA64.H_CALL_NEW, [StackAddr(off), I32(n - 2), I64(cic.toI64())]);
		g.popValues(n, 3);
		g.checkExc();
	}

	// `new ins.a(...)` with new.target ins.b (imm: its call IC): for the one plain constructor the IC saw
	// (or, Class.create's, the initialize it forwards to while the prototypes are as they were), the
	// object allocated from its root shape here, new.target set around a call of the fast or standard
	// entry, and what it returns chosen (CTOR_RET_SEL's rule); else, and when that fails, by H_CALL_NEW.
	// The result in helperRet.
	static function callNewIc(g:SsaGen, ins:SsaInst) {
		var fn = g.fn;
		var p = ins.icProto != null ? ins.icProto : fn.p;
		var cic = p.callIcs.add(ins.imm * Val.CIC_SIZE);
		var args = ins.args != null ? ins.args : [];
		var tpid = Mem.getI32(cic, Val.CIC_PID);
		var cp = tpid >= 0 && tpid < Ir.protos.length ? Ir.protos[tpid] : null;
		var fwdInitP:Proto = null, fwdProto = (0 : I64), fwdInitFn = (0 : I64), fwdEpoch = 0;
		if (cp != null && !cp.forwardInitKey.isNull()) {
			var sh = Mem.getI32(cic, Val.CIC_SHAPE);
			var cproto = Mem.getI64(cic, Val.CIC_METHOD);
			var ipid = sh - 1;
			if (sh > 0 && cproto != (0 : I64) && ipid < Ir.protos.length) {
				var ip0 = Ir.protos[ipid];
				var ifn = Rt.getProp(cproto, cp.forwardInitKey);
				if (Val.isFn(ifn) && Mem.getI32(Val.asPtr(ifn), Val.FN_PROTO_ID) == ipid && !ip0.isDerivedCtor) {
					fwdInitP = ip0;
					fwdProto = cproto;
					fwdInitFn = ifn;
					fwdEpoch = Heap.protoEpoch;
				}
			}
		}
		var callP = fwdInitP != null ? fwdInitP : cp;
		if (cp == null || callP.isDerivedCtor || !(cp.forwardInitKey.isNull() || fwdInitP != null)) {
			callNewByHelper(g, ins, cic);
			g.putGpr(ins.id, Masm.helperRet);
			return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		var f = SsaGen.callFn, e = SsaGen.callTarget, t = Masm.scratchOp0;
		// the prototype, the root shape, the object, the control block
		var proto = Masm.scratchOp2, sh = Masm.scratchOp1, inst = Masm.scratchOp0, ctl = Masm.scratchOp3;
		g.untagChecked(f, g.useReg(ins.a, t), 6, slow);
		g.branch32(NE, f, Val.FN_PROTO_ID, tpid, slow);
		g.untagChecked(proto, g.useReg(ins.b, t), 6, slow);
		g.loadPtr(proto, proto, Val.FN_CTOR_PROTO);
		if (fwdInitP != null) {
			Gc.jitPinnedVals.push(fwdProto);
			Gc.jitPinnedVals.push(fwdInitFn);
			g.branchPtrConst(NE, proto, fwdProto, slow);
			g.loadHelperSlot(t, JitA64.H_CONST_EPOCH_PTR);
			g.branch32(NE, t, 0, fwdEpoch, slow);
			g.movePtrConst(f, Val.asPtr(fwdInitFn).toI64());
		}
		g.loadPtr(e, f, Val.FN_META);
		g.loadPtr(e, e, Val.FM_ENTRY);
		g.branchTestPtr(EQ, e, slow);
		objFromProto(g, inst, inst, proto, sh, ctl, 0, slow, slow, slow);
		// new.target (its previous value kept with the object), the callee again
		var nt = Masm.scratchOp3, prev = Masm.scratchOp1;
		g.loadHelperSlot(nt, JitA64.H_CONST_NEWTARGET_PTR);
		g.loadPtr(prev, nt, 0);
		g.storePtr(nt, 0, g.useReg(ins.b, Masm.scratchOp2));
		g.pushPair(inst, prev);
		if (fwdInitP != null) g.movePtrConst(f, Val.asPtr(fwdInitFn).toI64());
		else g.untagKnown(f, g.useReg(ins.a, f), 6);
		if (fastCallable(g, callP)) {
			var std = g.newLabel(), called = g.newLabel();
			g.loadPtr(e, f, Val.FN_META);
			g.loadPtr(e, e, Val.FM_FAST_ENTRY);
			g.branchTestPtr(EQ, e, std);
			setFastArgs(g, callP, InReg(inst), args);
			g.callFast(e, 0);
			g.bind(called);
			g.outOfLine(() -> {
				g.bind(std);
				g.loadPtr(e, f, Val.FN_META);
				g.loadPtr(e, e, Val.FM_ENTRY);
				stdCall(g, callP, InReg(inst), args, false);
				g.jump(called);
			});
		} else {
			g.loadPtr(e, f, Val.FN_META);
			g.loadPtr(e, e, Val.FM_ENTRY);
			stdCall(g, callP, InReg(inst), args, false);
		}
		var obj = Masm.scratchOp2;
		g.popPair(obj, prev);
		g.loadHelperSlot(nt, JitA64.H_CONST_NEWTARGET_PTR);
		g.storePtr(nt, 0, prev);
		g.checkExc();
		var r = Masm.helperRet;
		if (fwdInitP != null) {
			// the forwarding constructor returns undefined
			g.movePtr(r, obj);
		} else {
			g.cmpTagOffset(r, 0x10000 - Val.T_FN, Val.T_OBJ - Val.T_FN);
			g.select(LS, true, r, r, obj);
		}
		g.bind(done);
		g.putGpr(ins.id, r);
		g.outOfLine(() -> {
			g.bind(slow);
			callNewByHelper(g, ins, cic);
			g.jump(done);
		});
	}

	// The fast entry's live PARAMs when this code can have one, else null. Their values arrive in
	// fastArgReg(0) (this) and fastArgReg(1 + i) (argument i) and move to their locations in the
	// prologue, which is only right when nothing ahead of a PARAM in the entry block holds a PARAM's
	// location (the entry block is never a loop header: SsaBuilder gives such a body an empty one).
	static function fastEntryParams(g:SsaGen):Array<SsaInst> {
		var fn = g.fn, p = fn.p;
		if (p.argCount > g.fastArgRegs() || p.virtualArgs || fn.osrPc >= 0) return null;
		var b0 = fn.blocks[0];
		if (b0.preds.length != 0 || b0.phis.length != 0) return null;
		var params:Array<SsaInst> = [];
		var paramLocs:Array<Int> = [];
		for (ins in b0.insts) if (!ins.dead && ins.op == SsaOp.PARAM) {
			if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return null;
			params.push(ins);
			paramLocs.push(fn.loc[ins.id]);
		}
		for (bid in fn.rpo) if (bid != 0) for (ins in fn.blocks[bid].insts) if (!ins.dead && ins.op == SsaOp.PARAM) return null;
		var seen = 0;
		for (ins in b0.insts) {
			if (seen == params.length) break;
			if (ins.dead) continue;
			if (ins.op == SsaOp.PARAM) { seen++; continue; }
			switch ins.op {
				case SsaOp.CONST_VAL | SsaOp.CONST_I32 | SsaOp.CONST_F64 | SsaOp.NOP:
				case _: return null;
			}
			var l = fn.loc[ins.id];
			if (ins.op != SsaOp.NOP && l != SsaRegAlloc.LOC_REMAT && (l < 0 || ins.rep != SsaRep.F64) && paramLocs.indexOf(l) >= 0) return null;
		}
		return params;
	}

	// Code that can call JS (and so recurse) checks the native stack on entry
	static function callsJs(fn:SsaFunc):Bool {
		for (bid in fn.rpo) for (ins in fn.blocks[bid].insts) {
			if (ins.dead) continue;
			switch ins.op {
				case SsaOp.CALL_IC | SsaOp.CALL_NEW_IC | SsaOp.GET_PROP_IC | SsaOp.SET_PROP_IC | SsaOp.GET_ELEM_IC | SsaOp.SET_ELEM_IC:
					return true;
				case _:
			}
		}
		return false;
	}

	// The entries and the prologue. The standard entry (the register file in argReg(0)) loads the live
	// parameters into the fast entry's registers and falls into the fast entry (fastEntryLabel); then
	// the frame, the stack check, and the parameters from their registers to their locations.
	public static function prologue(g:SsaGen) {
		var fn = g.fn, p = fn.p;
		var params = fastEntryParams(g);
		g.fastEntry = params != null;
		g.fastEntryLabel = g.newLabel();
		if (g.fastEntry) {
			var regs = g.argReg(0);
			// (this last: on x64 its register is the register file's)
			for (pi in params) if (pi.imm != p.thisReg) g.loadPtr(g.fastArgReg(1 + pi.imm), regs, pi.imm * 8);
			for (pi in params) if (pi.imm == p.thisReg) g.loadPtr(g.fastArgReg(0), regs, pi.imm * 8);
			g.bind(g.fastEntryLabel);
		}
		g.enterFrame();
		if (callsJs(fn)) {
			var ovf = g.newLabel();
			g.branchStackBelow(JitA64.H_CONST_REG_LIMIT, ovf);
			g.outOfLine(() -> {
				g.bind(ovf);
				g.callHelper(JitA64.H_STACK_OVF);
				g.jump(g.excLabel);
			});
		}
		if (g.fastEntry) {
			var moves:Array<{dst:Int, src:Int}> = [];
			for (pi in params) {
				var src = g.fastArgReg(pi.imm == p.thisReg ? 0 : 1 + pi.imm);
				if (fn.loc[pi.id] != src) moves.push({dst: fn.loc[pi.id], src: src});
			}
			parallelMoves(g, moves, false);
		}
	}

	// A parameter, from the register file (at the fast entry the prologue moved it)
	static inline function param(g:SsaGen, ins:SsaInst) {
		if (g.fastEntry) return;
		var d = g.defReg(ins.id);
		g.loadPtr(d, g.frameRegsReg(Masm.scratchTmp), ins.imm * 8);
		g.putGpr(ins.id, d);
	}

	// The exception exit (out of line: a return in the last block falls into the epilogue), the epilogue
	public static function epilogue(g:SsaGen) {
		g.outOfLine(() -> {
			g.bind(g.excLabel);
			g.movePtrImm(Masm.returnReg, Val.EXC());
			g.jump(g.epiLabel);
		});
		g.bind(g.epiLabel);
		g.exitFrame();
	}

	// The function's code but for its constant pool: the prologue, the blocks in RPO, the epilogue, the
	// out-of-line code, then the deopt exits (exceptionExits, deoptExits). null when it cannot be
	// compiled: an exception inside a try with no way to its handler.
	public static function code(g:SsaGen):SsaCode {
		var fn = g.fn, p = fn.p;
		g.blkLabels = [for (_ in 0...fn.blocks.length) g.newLabel()];
		g.deoptLabels = [for (_ in 0...fn.deopts.length) g.newLabel()];
		g.epiLabel = g.newLabel();
		g.excLabel = g.newLabel();
		g.curExcL = g.excLabel;
		g.trackExc = p.hasCatch;
		var c = new SsaCode();
		prologue(g);
		g.noteColdExc();
		c.blkOffs = SsaBuilder.printCode ? SsaArr.ints(fn.blocks.length, -1) : null;
		var prevBid = -1;
		var prevFallthrough = false;
		for (ri in 0...fn.rpo.length) {
			var bid = fn.rpo[ri];
			var b = fn.blocks[bid];
			var nextBid = ri + 1 < fn.rpo.length ? fn.rpo[ri + 1] : -1;
			g.bind(g.blkLabels[bid]);
			if (c.blkOffs != null) c.blkOffs[bid] = g.codeOffset();
			g.curInTry = b.inTry;
			g.wbObj0 = -1;
			g.wbObj1 = -1;
			if (!prevFallthrough || b.preds.length != 1 || b.preds[0] != prevBid) g.lastSelectCondId = -1;
			fuseTerm(g, b);
			g.ctorProtoGuard = null;
			for (ins in b.insts) {
				if (ins.id == g.fusedGs || ins.id == g.fusedBool) continue;
				if (ins.op != SsaOp.SELECT) g.lastSelectCondId = -1;
				var cpg = g.ctorProtoGuard;
				switch ins.op {
					case SsaOp.GUARD_CTOR_PROTO: g.ctorProtoGuard = ins;
					case SsaOp.CONST_VAL | SsaOp.CONST_I32 | SsaOp.GUARD_FN_PID | SsaOp.GUARD_EPOCH | SsaOp.GUARD_DEPS | SsaOp.NOP:
					case _: g.ctorProtoGuard = null;
				}
				if (ins.op == SsaOp.ALLOC_CTOR_OBJ) g.knownCtorProto = cpg != null && cpg.a == ins.a ? cpg.imm64 : (0 : I64);
				if (ins.callSaves != null) callSaves(g, ins, true);
				// a call inside a try: an exception goes to its handler through an exit of its own
				var exD = SsaOp.excDeoptOf(ins);
				if (exD >= 0 && !ins.dead && fn.deopts[exD].used) {
					g.curExcL = g.newLabel();
					c.excCalls.push(ins);
					c.excLabels.push(g.curExcL);
				}
				g.emitInst(ins);
				g.noteColdExc();
				g.curExcL = g.excLabel;
				if (ins.callSaves != null) callSaves(g, ins, false);
				if (ins.op == SsaOp.ALLOC_CTOR_OBJ || ins.op == SsaOp.NEW_OBJ_H || ins.op == SsaOp.NEW_ARR_H || ins.op == SsaOp.NEW_CELL_H) {
					g.wbObj0 = ins.id;
					g.wbObj1 = -1;
				} else if ((ins.op == SsaOp.GUARD_OBJ_SHAPE || ins.op == SsaOp.GUARD_OBJ_SHAPES || ins.op == SsaOp.GUARD_ARR || ins.op == SsaOp.MOV)
					&& (ins.a == g.wbObj0 || ins.a == g.wbObj1)) {
					g.wbObj1 = g.wbObj0;
					g.wbObj0 = ins.id;
				} else if (SsaOp.isCall(ins.op)) {
					g.wbObj0 = -1;
					g.wbObj1 = -1;
				}
			}
			var isDirectFall = b.term == SsaTerm.JUMP && b.termT0 == nextBid && (nextBid < 0 || fn.blocks[nextBid].phis.length == 0);
			term(g, b, nextBid, ri);
			g.noteColdExc();
			prevBid = bid;
			prevFallthrough = isDirectFall;
		}
		epilogue(g);
		c.coldStart = g.newLabel();
		g.bind(c.coldStart);
		// the out-of-line code, each piece where an exception goes as it was when it was asked for
		var ci = 0;
		while (ci < g.cold.length) {
			if (g.trackExc) {
				g.noteColdExc(); // (pieces the one before asked for)
				g.curExcL = g.coldExc[ci];
				g.curInTry = g.coldInTry[ci];
			}
			g.cold[ci]();
			ci++;
		}
		g.curExcL = g.excLabel;
		g.curInTry = false;
		if (g.excUnsafe) {
			if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-fail] ${p.name}#${p.id}: an exception inside a try has no way to its handler\n');
			return null;
		}
		c.deoptStart = g.newLabel();
		g.bind(c.deoptStart);
		exceptionExits(g, c);
		c.tableBytes = deoptExits(g);
		c.deoptEnd = g.newLabel();
		g.bind(c.deoptEnd);
		return c;
	}

	// The values a call keeps in caller-saved registers (SsaInst.callSaves), to their spill slots before
	// it (save) or back after it
	static function callSaves(g:SsaGen, ins:SsaInst, save:Bool) {
		for (cs in ins.callSaves) {
			var slot = -((cs >>> 8) + 1), r = cs & 0x7F;
			if ((cs & 0x80) != 0) {
				if (save) g.storeSpillF64(slot, g.fprOfLoc(r)) else g.loadSpillF64(g.fprOfLoc(r), slot);
			} else {
				if (save) g.storeSpill(slot, r) else g.loadSpill(r, slot);
			}
		}
	}

	// An exception inside a try, out of a call: the values the call kept in caller-saved registers back
	// where its deopt's frame state reads them, then that deopt's site (Deopt.exit resumes at the
	// handler: JitA64.deoptCatch)
	static function exceptionExits(g:SsaGen, c:SsaCode) {
		for (i in 0...c.excCalls.length) {
			var ins = c.excCalls[i];
			g.bind(c.excLabels[i]);
			if (ins.callSaves != null) callSaves(g, ins, false);
			g.jump(g.deoptLabels[ins.excDeopt]);
		}
	}

	// The code SsaLower.code made is installed at ptr (nil: it was not; its bytes and len as emitted
	// for arch): the function's Tier-2 entries (not an OSR body's), the counts and dumps
	public static function installed(g:SsaGen, c:SsaCode, ptr:Ptr, bytes:haxe.io.Bytes, len:Int, arch:String) {
		if (ptr.isNull()) return;
		var fn = g.fn, p = fn.p;
		p.jitCodeBytes += len;
		JitA64.totalCodeBytes += len;
		var nd = 0;
		for (d in fn.deopts) if (d.used) nd++;
		JitA64.noteT2Code(len, len - g.labelPos(c.coldStart), g.labelPos(c.deoptEnd) - g.labelPos(c.deoptStart), nd, c.tableBytes);
		var fastOff = g.fastEntry ? g.labelPos(g.fastEntryLabel) : -1;
		// FM_FAST_ENTRY follows once this code is installed (JitA64.syncFastEntry); not for an OSR body
		if (fn.osrPc < 0) {
			p.t2Code = ptr;
			p.t2Fast = g.fastEntry ? ptr.add(fastOff) : Ptr.nil();
		}
		SsaBuilder.dumpOptCode(p, "T2", arch, ptr, bytes, len, fn.spillCount, fastOff, c.blkOffs);
		SsaBuilder.recordJitMap(p, "T2", ptr, len);
	}

	// The deopt exits, after the cold code (Deopt). Each used deopt's label is a site: a call of the
	// function's one exit (callLocal), whose return address tells which site it came from. The exit
	// saves the registers the deopt table reads values in, with the frame's register file, function
	// and frame pointer, and calls H_DEOPT_EXIT, which resumes the function in the interpreter. Its
	// result leaves through the epilogue, or (Vm.REENTER, an OSR body's catch: the interpreter is back
	// at this body's loop header, every live register in regs again) goes on at the body's entry.
	// Returns the table's bytes (0: no deopt is used).
	public static function deoptExits(g:SsaGen):Int {
		var fn = g.fn;
		var used = [for (d in fn.deopts) if (d.used) d];
		if (used.length == 0) return 0;
		var gprBase = Deopt.S_HEADER, fprBase = gprBase + Masm.numGprs;
		var tb = new DeoptTable(fn, g.spillBase());
		var table = tb.build(used, Masm.callLocalBytes, gprBase, fprBase, Masm.numFprs, fn.p.numRegs, g.fastEntry);
		var sitesL = g.newLabel(), exitL = g.newLabel();
		g.bind(sitesL);
		for (d in used) {
			g.bind(g.deoptLabels[d.id]);
			g.callLocal(exitL);
		}
		g.bind(exitL);
		g.takeReturnAddress(Masm.scratchTmp);
		var base = g.pushValues(tb.slots, 2);
		for (r in tb.gprs) g.storeStack(base + (gprBase + r) * 8, r);
		for (l in tb.fprs) g.storeStackF64(base + (fprBase + l) * 8, g.fprOfLoc(l));
		g.addressOf(Masm.scratchOp0, sitesL);
		g.sub64(Masm.scratchTmp, Masm.scratchTmp, Masm.scratchOp0);
		g.storeStack(base + Deopt.S_SITE * 8, Masm.scratchTmp);
		g.storeStack(base + Deopt.S_REGS * 8, g.deoptRegsReg(Masm.scratchOp0));
		g.storeStack(base + Deopt.S_FN * 8, g.frameFnReg(Masm.scratchOp0));
		g.storeStack(base + Deopt.S_FP * 8, Masm.framePtr);
		g.stackAddr(g.argReg(0), base);
		g.movePtrImm(g.argReg(1), table.toI64());
		g.callHelper(JitA64.H_DEOPT_EXIT);
		g.popValues(tb.slots, 2);
		if (tb.anyCatch && fn.osrPc >= 0) g.branchPtrImm(EQ, Masm.returnReg, helder.js.Vm.REENTER(), g.blkLabels[0]);
		g.jump(g.epiLabel);
		return tb.bytes;
	}

	// What block b's end fuses with its last instruction: a GUARD_OBJ_SHAPES of two shapes, one of them
	// the BRANCH_OBJ_SHAPE's, whose compares the branch makes (fusedGs: not emitted); one of three or
	// more, which leaves the shape id in scratchVal (shapeInScratch); a bool test only BRANCH_BOOL reads
	// (fusedBool: compared by the branch, not emitted)
	public static function fuseTerm(g:SsaGen, b:SsaBlock) {
		var fn = g.fn;
		g.fusedGs = -1;
		g.shapeInScratch = false;
		g.fusedBool = -1;
		var last:SsaInst = null;
		for (ins in b.insts) if (!ins.dead) last = ins;
		if (last == null || last.id != b.termA) return;
		if (b.term == SsaTerm.BRANCH_OBJ_SHAPE && last.op == SsaOp.GUARD_OBJ_SHAPES && last.sids != null) {
			if (last.sids.length == 2 && (last.sids[0] == b.termCmp || last.sids[1] == b.termCmp)) g.fusedGs = last.id;
			else if (last.sids.length >= 3) g.shapeInScratch = true;
		}
		if (b.term == SsaTerm.BRANCH_BOOL
			&& (last.op == SsaOp.IS_NULLISH || last.op == SsaOp.IS_UNDEF || last.op == SsaOp.IS_NULL || last.op == SsaOp.INSTANCEOF_FAST)
			&& soleUseIsTerm(g, last.id)) {
			g.fusedBool = last.id;
		}
	}

	// True when v is read by nothing but one block end: no instruction, phi or deopt snapshot
	static function soleUseIsTerm(g:SsaGen, v:Int):Bool {
		if (g.boolUses == null) {
			var fn = g.fn;
			var n = fn.insts.length;
			var uses = SsaArr.ints(n, 0);
			inline function use(x:Int) if (x >= 0 && x < n) uses[x]++;
			for (ins in fn.insts) {
				if (ins.dead) continue;
				use(ins.a); use(ins.b); use(ins.c);
				if (ins.args != null) for (x in ins.args) use(x);
			}
			for (bl in fn.blocks) { use(bl.termA); use(bl.termB); }
			for (d in fn.deopts) {
				for (x in d.vals) use(x);
				use(d.fnValId); use(d.ctorThisValId);
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					use(vo.ntValId);
					for (fv in vo.fieldVals) use(fv);
				}
			}
			g.boolUses = uses;
		}
		return g.boolUses[v] == 1;
	}

	// True when the code of block bid comes right after that of the block at ri in fn.rpo, maybe past
	// empty blocks that only jump on
	static function fallsInto(fn:SsaFunc, ri:Int, bid:Int):Bool {
		var idx = ri + 1;
		while (idx < fn.rpo.length) {
			var nb = fn.rpo[idx];
			if (nb == bid) return true;
			var fb = fn.blocks[nb];
			if (fb.term == SsaTerm.JUMP && fb.phis.length == 0 && fn.blocks[fb.termT0].phis.length == 0) {
				var anyLive = false;
				for (fi in fb.insts) if (!fi.dead) { anyLive = true; break; }
				if (!anyLive && idx + 1 < fn.rpo.length && fb.termT0 == fn.rpo[idx + 1]) {
					idx++;
					continue;
				}
			}
			return false;
		}
		return false;
	}

	// Block b's end (after fuseTerm): nextBid is the block emitted next (-1: none), ri b's place in fn.rpo
	public static function term(g:SsaGen, b:SsaBlock, nextBid:Int, ri:Int) {
		switch b.term {
			case SsaTerm.JUMP:
				edgeMoves(g, b.id, b.termT0);
				if (!fallsInto(g.fn, ri, b.termT0)) g.jump(g.blkLabels[b.termT0]);
			case SsaTerm.RET:
				g.useRegIn(b.termA, Masm.returnReg);
				if (nextBid >= 0) g.jump(g.epiLabel);
			case SsaTerm.DEOPT:
				g.jump(g.deoptLabels[b.termDeopt]);
			case SsaTerm.BRANCH_BOOL | SsaTerm.BRANCH_I32 | SsaTerm.BRANCH_F64 | SsaTerm.BRANCH_VAL_EQ | SsaTerm.BRANCH_FN_PID | SsaTerm.BRANCH_OBJ_SHAPE:
				branch(g, b, nextBid);
			case _:
		}
	}

	// A two-way branch to t0 (true) or t1. A target with phis is reached through its edge moves: t1's
	// after the branch, t0's out of line. When t0 comes next and has none, the branch tests the opposite
	// (bools, ints, shape ids) to t1 and falls into t0.
	static function branch(g:SsaGen, b:SsaBlock, nextBid:Int) {
		var fn = g.fn;
		var t0 = b.termT0, t1 = b.termT1;
		var shapePtr = b.term == SsaTerm.BRANCH_OBJ_SHAPE && fn.insts[b.termA].rep == SsaRep.PTR;
		var inv = t0 == nextBid && fn.blocks[t0].phis.length == 0
			&& (g.fusedGs >= 0 || b.term == SsaTerm.BRANCH_BOOL || b.term == SsaTerm.BRANCH_I32 || shapePtr);
		// where the branch goes (t1 when inverted), through its edge moves if it has phis
		var to = inv ? t1 : t0;
		var toL = fn.blocks[to].phis.length > 0 ? g.newLabel() : g.blkLabels[to];
		if (g.fusedGs >= 0) {
			// the guard's object, and its shape id compared with the branch's and the other one
			var gs = fn.insts[g.fusedGs];
			var other = gs.sids[0] == b.termCmp ? gs.sids[1] : gs.sids[0];
			var d = g.defReg(gs.id);
			var s = g.useRegFor(gs.a, d);
			var deopt = g.deoptLabel(gs);
			g.untagChecked(d, s, 4, deopt);
			g.putGpr(gs.id, d);
			var sid = Masm.scratchVal;
			g.load32(sid, d, Val.OBJ_SHAPE_ID);
			g.branch32RI(EQ, sid, inv ? other : b.termCmp, toL);
			g.branch32RI(NE, sid, inv ? b.termCmp : other, deopt);
		} else if (b.term == SsaTerm.BRANCH_BOOL) {
			boolBranch(g, b.termA, !inv, toL);
		} else if (b.term == SsaTerm.BRANCH_I32) {
			var c = intCond(inv ? SsaOpt.invertCmp(b.termCmp) : b.termCmp);
			var x = g.useReg(b.termA, Masm.scratchOp0);
			var bi = fn.insts[b.termB];
			if (bi.op == SsaOp.CONST_I32) {
				g.branch32RI(c, x, bi.imm, toL);
			} else {
				g.cmp32(x, g.useReg(b.termB, Masm.scratchOp1));
				g.branchFlags(c, toL);
			}
		} else if (shapePtr) {
			var c:Cond = inv ? NE : EQ;
			if (g.shapeInScratch) g.branch32RI(c, Masm.scratchVal, b.termCmp, toL);
			else g.branch32(c, g.useReg(b.termA, Masm.scratchOp0), Val.OBJ_SHAPE_ID, b.termCmp, toL);
		} else if (b.term == SsaTerm.BRANCH_FN_PID || b.term == SsaTerm.BRANCH_OBJ_SHAPE) {
			// a function of proto id termCmp, an object of shape termCmp
			var isFn = b.term == SsaTerm.BRANCH_FN_PID;
			var r = g.useReg(b.termA, Masm.scratchOp0);
			var ptr = Masm.scratchPtr;
			var miss = g.newLabel();
			g.untagChecked(ptr, r, isFn ? 6 : 4, miss);
			g.branch32(EQ, ptr, isFn ? Val.FN_PROTO_ID : Val.OBJ_SHAPE_ID, b.termCmp, toL);
			g.bind(miss);
		} else if (b.term == SsaTerm.BRANCH_F64) {
			var x = g.useFpr(b.termA, Masm.scratchF0), y = g.useFpr(b.termB, Masm.scratchF1);
			g.branchF64(fltCond(b.termCmp), x, y, toL);
		} else if (g.identityConstOf(b.termA) || g.identityConstOf(b.termB)) {
			// === against a constant compared by identity: one 64-bit compare
			var kb = g.identityConstOf(b.termB);
			var r = g.useReg(kb ? b.termA : b.termB, Masm.scratchOp0);
			g.branchPtrConst(b.termCmp == SsaCmp.EQ ? EQ : NE, r, fn.insts[kb ? b.termB : b.termA].imm64, toL);
		} else {
			valEqBranch(g, b, toL);
		}
		if (!inv) {
			edgeMoves(g, b.id, t1);
			if (t1 != nextBid) g.jump(g.blkLabels[t1]);
		}
		if (toL != g.blkLabels[to]) {
			g.outOfLine(() -> {
				g.bind(toL);
				edgeMoves(g, b.id, to);
				g.jump(g.blkLabels[to]);
			});
		}
	}

	// To l when the bool v is (ifTrue) or is not true. A fused test (fusedBool) is made here: a null
	// test compares the value, instanceof walks to the targets.
	static function boolBranch(g:SsaGen, v:Int, ifTrue:Bool, l:Int) {
		if (v == g.fusedBool) {
			var ins = g.fn.insts[v];
			if (ins.op == SsaOp.INSTANCEOF_FAST) {
				var other = g.newLabel();
				if (ifTrue) { g.emitInstanceof(ins, l, other); g.jump(l); }
				else g.emitInstanceof(ins, other, l);
				g.bind(other);
				return;
			}
			var r = g.useReg(ins.a, Masm.scratchOp0);
			if (ins.op == SsaOp.IS_NULLISH) g.branchNullish(ifTrue, r, l);
			else g.branchPtrImm(ifTrue ? EQ : NE, r, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL(), l);
			return;
		}
		g.branchTest32R(ifTrue ? NE : EQ, g.useReg(v, Masm.scratchOp0), l);
	}

	// x and y, not doubles, have different bits: to strs if both are strings, to specs if x is a T_SPEC
	// value or an int (bigIntPair tells), else to ne. (The tags in order: ..., a string, T_SPEC, an int.)
	static inline function otherBits(g:SsaGen, x:Int, y:Int, ne:Int, strs:Int, specs:Int) {
		var t = Masm.scratchTmp;
		g.loadTag(t, x);
		g.branchTagIn(LO, t, 3, ne);
		g.branchTagIn(HI, t, 3, specs);
		g.branchTag(EQ, y, 3, strs);
	}

	// At specs (x a T_SPEC value or an int): to slow (H_STRICT_EQ) if y is a T_SPEC pointer above 5 (a
	// BigInt, a symbol), else to ne
	static function bigIntPair(g:SsaGen, x:Int, y:Int, specs:Int, ne:Int, slow:Int) {
		g.bind(specs);
		g.branchTag(NE, y, 2, ne);
		g.movePtrImm(Masm.scratchTmp, Val.TAG_SPEC() | (5 : I64)); // (not cmp64Imm: ARM64's x1 may be y)
		g.cmp64(y, Masm.scratchTmp);
		g.branchFlags(LS, ne);
		g.jump(slow);
	}

	// BRANCH_VAL_EQ: termA === termB (termCmp EQ) or !==, to l when it holds, as cmpValEq decides it
	static function valEqBranch(g:SsaGen, b:SsaBlock, l:Int) {
		var x = g.useReg(b.termA, Masm.scratchOp0), y = g.useReg(b.termB, Masm.scratchOp1);
		var isEq = b.termCmp == SsaCmp.EQ;
		var slow = g.newLabel(), strs = g.newLabel(), done = g.newLabel();
		g.branchDouble(true, x, slow);
		g.branchDouble(true, y, slow);
		var specs = g.newLabel();
		g.cmp64(x, y);
		if (isEq) {
			g.branchFlags(EQ, l);
			otherBits(g, x, y, done, strs, specs);
		} else {
			g.branchFlags(EQ, done);
			otherBits(g, x, y, l, strs, specs);
			g.jump(l);
		}
		g.bind(done);
		g.outOfLine(() -> {
			bigIntPair(g, x, y, specs, isEq ? done : l, slow);
			g.bind(strs);
			g.emitStrPairEq(x, y, isEq ? l : done, isEq ? done : l, slow);
			g.bind(slow);
			g.callHelperSaving(JitA64.H_STRICT_EQ, [Reg(x), Reg(y)]);
			g.branchTest32R(isEq ? NE : EQ, Masm.helperRet, l);
			g.jump(done);
		});
	}

	// The phi moves of the edge from block `from` to `to`: the GPRs' in parallel, the FPRs', then the
	// constants rematerialized
	public static function edgeMoves(g:SsaGen, from:Int, to:Int) {
		var fn = g.fn;
		var tb = fn.blocks[to];
		if (tb.phis.length == 0) return;
		var pi = tb.preds.indexOf(from);
		if (pi < 0) return;
		var gMoves:Array<{dst:Int, src:Int}> = [];
		var fMoves:Array<{dst:Int, src:Int}> = [];
		var remat:Array<SsaInst> = [];
		for (phi in tb.phis) {
			var dl = fn.loc[phi.id], sl = fn.loc[phi.args[pi]];
			if (dl == sl) continue;
			if (sl == SsaRegAlloc.LOC_REMAT) remat.push(phi);
			else if (phi.rep == SsaRep.F64) fMoves.push({dst: fprLoc(g, dl), src: fprLoc(g, sl)});
			else gMoves.push({dst: dl, src: sl});
		}
		parallelMoves(g, gMoves, false);
		parallelMoves(g, fMoves, true);
		for (phi in remat) {
			var dl = fn.loc[phi.id], v = phi.args[pi];
			if (phi.rep == SsaRep.F64) {
				if (dl >= 0) g.emitRematFpr(g.fprOfLoc(dl), v);
				else { g.emitRematFpr(Masm.scratchF0, v); g.storeSpillF64(dl, Masm.scratchF0); }
			} else {
				if (dl >= 0) g.emitRematGpr(dl, v);
				else { g.emitRematGpr(Masm.scratchOp0, v); g.storeSpill(dl, Masm.scratchOp0); }
			}
		}
	}

	// An FPR location as parallelMoves takes it: its register, or its spill slot (< 0)
	static inline function fprLoc(g:SsaGen, l:Int):Int return l >= 0 ? g.fprOfLoc(l) : l;

	// Moves between registers and spill slots (< 0) in parallel: GPRs, or FPRs (f64). A cycle is broken
	// through scratchVal (scratchF1); slot to slot goes through scratchOp0 (scratchF0).
	static function parallelMoves(g:SsaGen, moves:Array<{dst:Int, src:Int}>, f64:Bool) {
		var tmp = f64 ? Masm.scratchF1 : Masm.scratchVal;
		while (moves.length > 0) {
			var ready = -1;
			for (i in 0...moves.length) {
				var d = moves[i].dst;
				var blocked = false;
				for (j in 0...moves.length) if (i != j && moves[j].src == d) { blocked = true; break; }
				if (!blocked) { ready = i; break; }
			}
			if (ready >= 0) {
				var m = moves.splice(ready, 1)[0];
				moveLoc(g, m.dst, m.src, f64);
			} else {
				var s = moves[0].src;
				moveLoc(g, tmp, s, f64);
				for (m in moves) if (m.src == s) m.src = tmp;
			}
		}
	}

	static function moveLoc(g:SsaGen, d:Int, s:Int, f64:Bool) {
		if (f64) {
			if (d >= 0 && s >= 0) g.moveF64(d, s);
			else if (d >= 0) g.loadSpillF64(d, s);
			else if (s >= 0) g.storeSpillF64(d, s);
			else { g.loadSpillF64(Masm.scratchF0, s); g.storeSpillF64(d, Masm.scratchF0); }
		} else {
			if (d >= 0 && s >= 0) g.movePtr(d, s);
			else if (d >= 0) g.loadSpill(d, s);
			else if (s >= 0) g.storeSpill(d, s);
			else { g.loadSpill(Masm.scratchOp0, s); g.storeSpill(d, Masm.scratchOp0); }
		}
	}
}

// What SsaLower.code made, for SsaLower.installed: where the cold tail and the deopt exits start and
// end, the deopt table's bytes, each block's offset (SsaBuilder.printCode), the calls inside a try
// and their exception exits' labels
@:hxmc.unsafe(gc)
class SsaCode {
	public var coldStart:Int = -1;
	public var deoptStart:Int = -1;
	public var deoptEnd:Int = -1;
	public var tableBytes:Int = 0;
	public var blkOffs:Array<Int> = null;
	public var excCalls:Array<SsaInst> = [];
	public var excLabels:Array<Int> = [];

	public function new() {}
}
