package helder.js.jit;

import helder.js.Gc;
import helder.js.Val;
import helder.js.jit.SsaIr;

// The code generator of this build's processor, named by hxmc.arch. Builds for no processor or one
// without a JIT (wasm32) type both backends but run neither; SsaA64 lowers on its own there.
#if (hxmc.arch == "arm64")
typedef SsaGen = SsaA64;
#else
typedef SsaGen = SsaX64;
#end

// A condition, in ARM64's numbering; each backend maps it to its own (SsaX64.cc, SsaA64.cc).
enum abstract Cond(Int) to Int {
	var EQ = 0;
	var NE = 1;
	var HS = 2; // unsigned >=
	var LO = 3; // unsigned <
	var MI = 4;
	var PL = 5;
	var VS = 6;
	var VC = 7;
	var HI = 8; // unsigned >
	var LS = 9; // unsigned <=
	var GE = 10;
	var LT = 11;
	var GT = 12;
	var LE = 13;
}

// SSA ops lowered once for both processors, through the same-named operations of SsaGen (a
// MacroAssembler: registers, untagging, compare-and-branch), which inline into each backend.
// Each backend's emitInst offers an instruction here first; false leaves it to the backend.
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
			case SsaOp.GUARD_STR: g.branchTag(NE, g.useReg(ins.a, SsaGen.scratchUse), 3, g.deoptLabel(ins));
			case SsaOp.GUARD_EPOCH: guardEpoch(g, ins);
			default: return false;
		}
		return true;
	}

	// The object in a, untagged, if its shape is imm (imm2 == 1: a fresh object of that shape, untag only)
	static inline function guardObjShape(g:SsaGen, ins:SsaInst) {
		var d = g.defReg(ins.id);
		var s = g.useReg(ins.a, d);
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
		var s = g.useReg(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 4, deopt);
		var sid = SsaGen.scratchVal;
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
		var s = g.useReg(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 5, deopt);
		if (ins.imm >= 0) {
			g.branch32(NE, d, Val.ARR_KIND, ins.imm, deopt);
		} else if (ins.imm <= -2) {
			var mask = -(ins.imm + 2);
			var kind = SsaGen.scratchVal;
			g.load32(kind, d, Val.ARR_KIND);
			var ok = g.newLabel();
			for (k in 0...8) if ((mask & (1 << k)) != 0) g.branch32RI(EQ, kind, k, ok);
			g.jump(deopt);
			g.bind(ok);
		}
		g.putGpr(ins.id, d);
	}

	// a is a function of proto id imm
	static inline function guardFnPid(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var fn = SsaGen.scratchPtr;
		g.untagChecked(fn, s, 6, deopt);
		g.branch32(NE, fn, Val.FN_PROTO_ID, ins.imm, deopt);
	}

	// a is a function with no own properties (imm == 0) or with own properties of shape imm, and a null
	// prototype slot (FN_PROTO: no prototype object made yet)
	static inline function guardFnPlain(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var fn = SsaGen.scratchPtr, v = SsaGen.scratchVal;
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
		var s = g.useReg(ins.a, d);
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
		var s = g.useReg(ins.a, d);
		var deopt = g.deoptLabel(ins);
		g.untagChecked(d, s, 6, deopt);
		g.loadPtr(d, d, Val.FN_CTOR_PROTO);
		g.branchTestPtr(EQ, d, deopt);
		g.branchPtrImm(EQ, d, Val.NULL(), deopt);
		g.putGpr(ins.id, d);
	}

	// a is a function whose prototype object is imm64 (pinned: the code embeds it)
	static inline function guardCtorProto(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var fn = SsaGen.scratchPtr, proto = SsaGen.scratchVal;
		g.untagChecked(fn, s, 6, deopt);
		g.loadPtr(proto, fn, Val.FN_CTOR_PROTO);
		Gc.jitPinnedVals.push(ins.imm64);
		g.branchPtrConst(NE, proto, ins.imm64, deopt);
	}

	// a is a function whose prototype object has no own shape (sid 0) and a root shape of id imm
	static inline function guardCtorShape(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var p = SsaGen.scratchPtr, v = SsaGen.scratchVal;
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
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var p = SsaGen.scratchPtr;
		g.untagChecked(p, s, 4, deopt);
		g.branchTest32(NE, p, Val.OBJ_SHAPE_ID, deopt);
		g.branchTestBit32(EQ, p, Val.OBJ_CAP, 30, deopt);
		g.loadPtr(p, p, Val.OBJ_OVERFLOW);
		g.branchTestPtr(EQ, p, deopt);
		g.branch32(NE, p, Val.SH_ID, ins.imm, deopt);
	}

	// a is an array with no flags (ARR_FLAGS: holes, own properties, ...)
	static inline function guardArrPlain(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchUse);
		var deopt = g.deoptLabel(ins);
		var arr = SsaGen.scratchPtr;
		g.untagChecked(arr, s, 5, deopt);
		g.branchTest32(NE, arr, Val.ARR_FLAGS, deopt);
	}

	// The constants epoch is still imm
	static inline function guardEpoch(g:SsaGen, ins:SsaInst) {
		var p = SsaGen.scratchPtr;
		g.loadHelperSlot(p, JitA64.H_CONST_EPOCH_PTR);
		g.branch32(NE, p, 0, ins.imm, g.deoptLabel(ins));
	}
}
