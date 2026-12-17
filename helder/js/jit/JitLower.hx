package helder.js.jit;

import helder.js.Ir;
import helder.js.jit.Masm;

// The Tier-1 code generator of this build's processor, named by hxmc.arch
#if (hxmc.arch == "arm64")
typedef JitGen = JitA64;
#else
typedef JitGen = JitX64;
#end

// Tier-1 (baseline) ops lowered once for both processors, through the MacroAssembler JitGen extends
// (Masm, JsMasm) and its own operations over IR registers: regOf (the register holding one, loaded
// into a scratch if need be), loadV, storeV, isKnownInt and setKnownInt (what is known of a register's
// value within the block), addCold (out-of-line code that may call helpers), callHelper, checkExc,
// saveAcrossCall and restoreAfterCall (one register kept across a helper call).
// Values are worked on in the masm's scratch registers: scratchOp0-2 and scratchF0.
@:hxmc.unsafe(gc)
class JitLower {
	static inline function intOp(op:Int):IntOp {
		return switch op {
			case IrOp.BAND: AND;
			case IrOp.BOR: OR;
			case IrOp.BXOR: XOR;
			case IrOp.SHL: SHL;
			case IrOp.SAR: SAR;
			case IrOp.ADD_I32: ADD;
			case IrOp.SUB_I32: SUB;
			default: SHR;
		}
	}

	// ra = rb op rc for &, |, ^, <<, >>, >>>: both ToInt32 (ints and doubles inline, anything else
	// through H_TO_INT32), >>> boxing a result of 2^31 or more as a double
	public static function bitwise(g:JitGen, irOp:Int, ra:Int, rb:Int, rc:Int) {
		var op = intOp(irOp);
		// (x is the result's register too; y is not x64's RCX, which the ToInt32 of a double uses)
		var x = Masm.scratchOp0, y = Masm.scratchOp2, d = Masm.scratchOp0;
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var slow = g.newLabel(), doOp = g.newLabel(), done = g.newLabel();
		if (k1 && k2) {
			x = g.regOf(rb, x);
			y = g.regOf(rc, y);
		} else {
			// (the int halves joined in x and y, where the slow path leaves them too)
			int32Of(g, x, rb, k1, slow);
			int32Of(g, y, rc, k2, slow);
			g.bind(doOp);
		}
		g.int32OpReg(op, d, x, y);
		if (op == SHR) {
			var big = g.newLabel();
			g.branchNeg32(d, big);
			g.outOfLine(() -> {
				g.bind(big);
				g.convertUint32ToF64(Masm.scratchF0, d);
				g.boxDouble(d, Masm.scratchF0);
				g.jump(done);
			});
		}
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, op != SHR);
		if (!(k1 && k2)) {
			g.addCold(() -> {
				g.bind(slow);
				g.loadV(g.argReg(0), rb);
				g.callHelper(JitA64.H_TO_INT32);
				g.saveAcrossCall(Masm.helperRet);
				g.loadV(g.argReg(0), rc);
				g.callHelper(JitA64.H_TO_INT32);
				g.movePtr(y, Masm.helperRet);
				g.restoreAfterCall(x);
				g.jump(doOp);
			});
		}
	}

	// ra = ~rb (ToInt32 as bitwise does)
	public static function bnot(g:JitGen, ra:Int, rb:Int) {
		var x = Masm.scratchOp0, d = Masm.scratchOp0;
		var k = g.isKnownInt(rb);
		var slow = g.newLabel(), doOp = g.newLabel();
		if (k) {
			x = g.regOf(rb, x);
		} else {
			int32Of(g, x, rb, false, slow);
			g.bind(doOp);
		}
		g.not32(d, x);
		g.boxInt32Zx(d, d);
		g.storeV(ra, d);
		g.setKnownInt(ra, true);
		if (!k) {
			g.addCold(() -> {
				g.bind(slow);
				g.loadV(g.argReg(0), rb);
				g.callHelper(JitA64.H_TO_INT32);
				if (x != Masm.helperRet) g.movePtr(x, Masm.helperRet);
				g.jump(doOp);
			});
		}
	}

	// ra = (rb + rc) | 0 or (rb - rc) | 0: ints inline, anything else through H_ADD or H_SUB, then
	// H_TO_INT32
	public static function addSubInt32(g:JitGen, irOp:Int, ra:Int, rb:Int, rc:Int) {
		var op = intOp(irOp);
		var d = Masm.scratchOp0;
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var x = g.regOf(rb, Masm.scratchOp0), y = g.regOf(rc, Masm.scratchOp1);
		var slow = g.newLabel(), done = g.newLabel();
		if (!k1) g.branchInt(false, x, slow);
		if (!k2) g.branchInt(false, y, slow);
		g.int32OpReg(op, d, x, y);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, true);
		if (!(k1 && k2)) {
			g.addCold(() -> {
				g.bind(slow);
				g.loadV(g.argReg(0), rb);
				g.loadV(g.argReg(1), rc);
				g.callHelper(op == ADD ? JitA64.H_ADD : JitA64.H_SUB);
				g.checkExc();
				if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
				g.callHelper(JitA64.H_TO_INT32);
				g.zext32(d, Masm.helperRet);
				g.boxInt32Zx(d, d);
				g.jump(done);
			});
		}
	}

	// d = ToInt32 of IR register r: its int half if it is known to be an int; else an int's, or a
	// double's converted inline, anything else to slow
	static function int32Of(g:JitGen, d:Int, r:Int, known:Bool, slow:Int) {
		var s = g.regOf(r, d);
		if (known) {
			if (s != d) g.zext32(d, s);
		} else {
			g.truncValueToInt32(d, s, slow);
		}
	}
}
