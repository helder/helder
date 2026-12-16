package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.SsaIr;
import hxmc.I64;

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

// An argument of a helper call (SsaGen.callHelperSaving): a register, a constant, or a register's low 32
// bits plus k
enum HelperArg {
	Reg(r:Int);
	RegPlus32(r:Int, k:Int);
	I32(v:Int);
	I64(v:I64);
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
			case SsaOp.GUARD_STR: g.branchTag(NE, g.useReg(ins.a, SsaGen.scratchOp0), 3, g.deoptLabel(ins));
			case SsaOp.GUARD_EPOCH: guardEpoch(g, ins);
			case SsaOp.GUARD_GLOB_EPOCH: guardGlobEpoch(g, ins);
			case SsaOp.GUARD_SLOT: guardSlot(g, ins);
			case SsaOp.GUARD_BOUNDS: guardBounds(g, ins);
			case SsaOp.GUARD_RANGE: guardRange(g, ins);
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
		var s = g.useRegFor(ins.a, d);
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
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var fn = SsaGen.scratchPtr;
		g.untagChecked(fn, s, 6, deopt);
		g.branch32(NE, fn, Val.FN_PROTO_ID, ins.imm, deopt);
	}

	// a is a function with no own properties (imm == 0) or with own properties of shape imm, and a null
	// prototype slot (FN_PROTO: no prototype object made yet)
	static inline function guardFnPlain(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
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
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
		var deopt = g.deoptLabel(ins);
		var fn = SsaGen.scratchPtr, proto = SsaGen.scratchVal;
		g.untagChecked(fn, s, 6, deopt);
		g.loadPtr(proto, fn, Val.FN_CTOR_PROTO);
		Gc.jitPinnedVals.push(ins.imm64);
		g.branchPtrConst(NE, proto, ins.imm64, deopt);
	}

	// a is a function whose prototype object has no own shape (sid 0) and a root shape of id imm
	static inline function guardCtorShape(g:SsaGen, ins:SsaInst) {
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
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
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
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
		var s = g.useReg(ins.a, SsaGen.scratchOp0);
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

	// A helper's arguments into its argument registers: those from registers as one parallel move (a
	// cycle broken through argTmp), then the constants
	public static function setArgs(g:SsaGen, args:Array<HelperArg>) {
		var src = [for (x in args) switch x { case Reg(r) | RegPlus32(r, _): r; default: -1; }];
		var pending = 0;
		for (s in src) if (s >= 0) pending++;
		while (pending > 0) {
			var moved = false;
			for (i in 0...args.length) {
				if (src[i] < 0) continue;
				var dst = g.argReg(i);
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
				g.movePtr(SsaGen.argTmp, s);
				for (j in 0...src.length) if (src[j] == s) src[j] = SsaGen.argTmp;
			}
		}
		for (i in 0...args.length) switch args[i] {
			case I32(_) | I64(_): g.setArg(g.argReg(i), args[i], -1);
			default:
		}
	}

	// The globals epoch (imm2 == 0) or the shapes epoch (1) is still imm; with its mate (the other one,
	// adjacent), both at once
	static inline function guardGlobEpoch(g:SsaGen, ins:SsaInst) {
		var mate = g.epochMates != null ? g.epochMates.get(ins.id) : null;
		var deopt = g.deoptLabel(ins);
		var gl = g.globalsReg();
		if (mate != null) {
			// the globals epoch at GLOB_EPOCH_OFF, the shapes epoch just above it
			var ge = ins.imm2 == 1 ? mate.imm : ins.imm, se = ins.imm2 == 1 ? ins.imm : mate.imm;
			g.branch64Imm(NE, gl, Ir.GLOB_EPOCH_OFF, ((se : I64) << 32) | ((ge : I64) & (((1 : I64) << 32) - 1)), deopt);
		} else {
			g.branch32(NE, gl, ins.imm2 == 1 ? Ir.SHAPE_EPOCH_OFF : Ir.GLOB_EPOCH_OFF, ins.imm, deopt);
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
		var way = SsaGen.scratchPtr;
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
			g.branchTest32R(EQ, SsaGen.scratchRet, deopt);
			g.jump(back);
		});
	}

	// a (int32) is below b (an array's length, int32); with imm == 1 and c (the array) a store at the
	// length appends instead (the length grows by 1, the elements too if full: H_ARR_GROW)
	static inline function guardBounds(g:SsaGen, ins:SsaInst) {
		var ri = g.useReg(ins.a, SsaGen.scratchOp0);
		var rl = g.useReg(ins.b, SsaGen.scratchOp1);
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
				var arr = g.useReg(arrId, SsaGen.scratchOp2);
				g.branch32RM(HS, rl, arr, Val.ARR_CAP, grow);
				var len = SsaGen.scratchTmp;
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
		var trip = SsaGen.scratchOp0, base = SsaGen.scratchOp1, edge = SsaGen.scratchOp2;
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
}
