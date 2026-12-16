package helder.js.jit;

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

	// The object in a, untagged, if its shape is one of sids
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
}
