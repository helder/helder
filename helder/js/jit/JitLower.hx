package helder.js.jit;

import helder.js.Ir;
import helder.js.Val;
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

	// ra = (rb / rc) | 0: ints inline (not by 0, nor INT_MIN by -1), anything else through H_DIV, then
	// H_TO_INT32
	public static function divInt32(g:JitGen, ra:Int, rb:Int, rc:Int) {
		var d = Masm.scratchOp0;
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var x = g.regOf(rb, Masm.scratchOp0), y = g.regOf(rc, Masm.scratchOp1);
		var slow = g.newLabel(), ok = g.newLabel(), done = g.newLabel();
		if (!k1) g.branchInt(false, x, slow);
		if (!k2) g.branchInt(false, y, slow);
		g.branch32RI(EQ, y, 0, slow);
		g.branch32RI(NE, y, -1, ok);
		g.branch32RI(EQ, x, -2147483647 - 1, slow);
		g.bind(ok);
		g.div32(d, x, y);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, true);
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.loadV(g.argReg(1), rc);
			g.callHelper(JitA64.H_DIV);
			g.checkExc();
			if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
			g.callHelper(JitA64.H_TO_INT32);
			g.zext32(d, Masm.helperRet);
			g.boxInt32Zx(d, d);
			g.jump(done);
		});
	}

	// ra = rb + k (ADD_INT): an int inline, a double (or an int overflowing) out of line, anything else
	// through H_ADD
	public static function addInt(g:JitGen, ra:Int, rb:Int, k:Int) {
		var d = Masm.scratchOp0;
		var kB = g.isKnownInt(rb);
		var x = g.regOf(rb, Masm.scratchOp0);
		var dbl = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		if (!kB) g.branchInt(false, x, dbl);
		g.int32OpOvfImm(ADD, d, x, k, dbl); // (d may be x: dbl loads rb again)
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(dbl);
			var f0 = Masm.scratchF0, f1 = Masm.scratchF1;
			g.loadV(Masm.scratchOp0, rb);
			g.unboxDouble(f0, Masm.scratchOp0, slow);
			g.move32Imm(Masm.scratchOp2, k);
			g.convertInt32ToF64(f1, Masm.scratchOp2);
			g.f64OpReg(FADD, f0, f0, f1);
			boxNumber(g, d, f0);
			g.jump(done);
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.movePtrImm(g.argReg(1), Val.ofInt(k));
			g.callHelper(JitA64.H_ADD);
			g.checkExc();
			g.jump(done);
		});
	}

	// ++ra / --ra: an int inline (no check where ra is known to be one; no overflow check where it is
	// always one), anything else through H_TO_NUM, then H_ADD or H_SUB
	public static function incDec(g:JitGen, isInc:Bool, ra:Int) {
		var d = Masm.scratchOp0;
		var kA = g.isKnownInt(ra), always = g.isAlwaysInt(ra);
		var x = g.regOf(ra, Masm.scratchOp0);
		if (kA && always && isInc) {
			g.int32OpImm(ADD, d, x, 1);
			g.boxInt32Zx(d, d);
			g.storeV(ra, d);
			g.setKnownInt(ra, true);
			return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		if (!kA) g.branchInt(false, x, slow);
		g.int32OpOvfImm(isInc ? ADD : SUB, d, x, 1, slow);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, always);
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), ra);
			g.callHelper(JitA64.H_TO_NUM); // ++x is ToNumber(x) + 1, never a string concat
			g.checkExc();
			if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
			g.movePtrImm(g.argReg(1), Val.ofInt(1));
			g.callHelper(isInc ? JitA64.H_ADD : JitA64.H_SUB);
			g.checkExc();
			g.jump(done);
		});
	}

	// ra = rb++ / rb--: ra the old value (ToNumber), rb one more or less; ints inline, anything else
	// through H_TO_NUM, then H_ADD or H_SUB
	public static function postIncDec(g:JitGen, isInc:Bool, ra:Int, rb:Int) {
		var d = Masm.scratchOp0, n = Masm.scratchOp1;
		var kB = g.isKnownInt(rb);
		var x = g.regOf(rb, Masm.scratchOp0);
		var slow = g.newLabel(), done = g.newLabel();
		if (!kB) g.branchInt(false, x, slow);
		g.int32OpOvfImm(isInc ? ADD : SUB, n, x, 1, slow);
		if (x != d) g.movePtr(d, x);
		g.boxInt32Zx(n, n);
		g.storeV(rb, n);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, kB);
		g.setKnownInt(rb, false);
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.callHelper(JitA64.H_TO_NUM);
			g.checkExc();
			g.saveAcrossCall(Masm.helperRet);
			if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
			g.movePtrImm(g.argReg(1), Val.ofInt(1));
			g.callHelper(isInc ? JitA64.H_ADD : JitA64.H_SUB);
			g.storeVInCold(rb, Masm.helperRet);
			g.restoreAfterCall(d);
			g.jump(done);
		});
	}

	// d = the boxed double fd, a NaN as the canonical NaN (a NaN with tag bits would box as a tagged value)
	static function boxNumber(g:JitGen, d:Int, fd:Int) {
		var isNan = g.newLabel(), got = g.newLabel();
		g.branchNaN(fd, isNan);
		g.boxDouble(d, fd);
		g.bind(got);
		g.outOfLine(() -> {
			g.bind(isNan);
			g.movePtrImm(d, Val.CANON_NAN());
			g.jump(got);
		});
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
