package helder.js.jit;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.Masm;
import hxmc.I64;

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
			g.unboxNumber(f0, Masm.scratchOp0, slow);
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

	// ra = rb + rc, rb - rc, rb * rc, rb / rc: as doubles where one is known to be or has been seen to
	// be one (binF64), else ints first (arith)
	public static function arithOp(g:JitGen, irOp:Int, ra:Int, rb:Int, rc:Int, sawDbl:Bool) {
		var op:FpOp = switch irOp { case IrOp.ADD: FADD; case IrOp.SUB: FSUB; case IrOp.MUL: FMUL; default: FDIV; };
		if (op == FDIV || g.isKnownF64(rb) || g.isKnownF64(rc) || sawDbl) binF64(g, op, ra, rb, rc, false, 0, 0);
		else arith(g, op, ra, rb, rc, false, 0);
	}

	// ra = rb + k, rb - k, rb * k for the constant kv (ADD_K, SUB_K, MUL_K)
	public static function arithK(g:JitGen, irOp:Int, ra:Int, rb:Int, kv:I64, sawDbl:Bool) {
		var op:FpOp = switch irOp { case IrOp.ADD_K: FADD; case IrOp.SUB_K: FSUB; default: FMUL; };
		if (Val.isDbl(kv) || (Val.isInt(kv) && (g.isKnownF64(rb) || sawDbl))) {
			var kvDbl = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
			binF64(g, op, ra, rb, 0, true, kvDbl, kv);
		} else {
			arith(g, op, ra, rb, 0, true, kv);
		}
	}

	static inline function arithHelper(op:FpOp):Int {
		return switch op { case FADD: JitA64.H_ADD; case FSUB: JitA64.H_SUB; case FMUL: JitA64.H_MUL; default: JitA64.H_DIV; };
	}

	// ra = rb op rc (or the int constant kv) for +, -, *: ints inline (an overflow, -0 or a double
	// operand as doubles out of line), anything else through the helper
	static function arith(g:JitGen, op:FpOp, ra:Int, rb:Int, rc:Int, isK:Bool, kv:I64) {
		var d = Masm.scratchOp0, iop:IntOp = op == FADD ? ADD : (op == FSUB ? SUB : MUL);
		var k1 = g.isKnownInt(rb), k2 = isK || g.isKnownInt(rc);
		var notInt = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		var x = g.regOf(rb, Masm.scratchOp0);
		var y = Masm.scratchOp1;
		if (!isK) y = g.regOf(rc, y) else if (iop == MUL) g.move32Imm(y, Val.asInt(kv));
		if (!k1) g.branchInt(false, x, notInt);
		if (!k2) g.branchInt(false, y, notInt);
		// (d may be x: notInt loads the operands again)
		if (iop == MUL) g.mul32Ovf(d, x, y, notInt, true);
		else if (isK) g.int32OpOvfImm(iop, d, x, Val.asInt(kv), notInt);
		else g.int32OpOvfReg(iop, d, x, y, notInt);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			var f0 = Masm.scratchF0, f1 = Masm.scratchF1;
			g.bind(notInt);
			g.unboxNumber(f0, g.regOf(rb, Masm.scratchOp0), slow);
			if (isK) {
				g.move32Imm(Masm.scratchOp1, Val.asInt(kv));
				g.convertInt32ToF64(f1, Masm.scratchOp1);
			} else {
				g.unboxNumber(f1, g.regOf(rc, Masm.scratchOp1), slow);
			}
			g.f64OpReg(op, f0, f0, f1);
			boxNumber(g, d, f0);
			g.jump(done);
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			if (isK) g.movePtrImm(g.argReg(1), kv) else g.loadV(g.argReg(1), rc);
			g.callHelper(arithHelper(op));
			g.checkExc();
			g.jump(done);
		});
	}

	// fd = IR register r as a double: the FPR caching it if it is known to be one (getKnownF64Reg, not
	// avoid), converted if it is known to be an int, else checked through scratch (an int converted out
	// of line, anything else to slow); the register it is in
	static function numberOf(g:JitGen, r:Int, fd:Int, scratch:Int, avoid:Int, slow:Int):Int {
		if (g.isKnownF64(r)) return g.getKnownF64Reg(r, fd, avoid);
		var s = g.regOf(r, scratch);
		if (g.isKnownInt(r)) g.convertInt32ToF64(fd, s) else g.unboxDouble(fd, s, slow);
		return fd;
	}

	// ra = rb op rc (or the double constant kvDbl, origKv the constant as it is) as doubles: ints
	// converted, the result kept in an FPR where it is known to be a double (not for + of values
	// that may be strings); anything else through the helper
	static function binF64(g:JitGen, op:FpOp, ra:Int, rb:Int, rc:Int, isK:Bool, kvDbl:I64, origKv:I64) {
		var f0 = Masm.scratchF0, f1 = Masm.scratchF1;
		var num1 = g.isKnownF64(rb) || g.isKnownInt(rb);
		var num2 = isK || g.isKnownF64(rc) || g.isKnownInt(rc);
		var bothNum = num1 && num2;
		var canKeepF64 = bothNum || op != FADD;
		var slow = g.newLabel(), done = g.newLabel();
		var da = numberOf(g, rb, f0, Masm.scratchOp0, -1, slow);
		var db:Int;
		if (!isK && rb == rc) {
			db = da;
		} else if (isK) {
			g.moveF64Imm(f1, kvDbl);
			db = f1;
		} else {
			db = numberOf(g, rc, f1, Masm.scratchOp1, da, slow);
		}
		var dd = canKeepF64 ? g.pickF64Dst(ra, da, db) : f0;
		g.f64OpReg(op, dd, da, db);
		if (bothNum) {
			g.storeF64(ra, dd);
			return;
		}
		if (canKeepF64) {
			g.bind(done);
			g.storeF64(ra, dd);
		} else {
			g.boxDouble(Masm.scratchOp0, dd);
			g.bind(done);
			g.storeV(ra, Masm.scratchOp0);
			g.setKnownInt(ra, false);
		}
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			if (isK) g.movePtrImm(g.argReg(1), origKv) else g.loadV(g.argReg(1), rc);
			g.callHelper(arithHelper(op));
			g.checkExc();
			if (canKeepF64) {
				var isInt = g.newLabel();
				g.branchInt(true, Masm.helperRet, isInt);
				g.move64ToF64(dd, Masm.helperRet);
				g.jump(done);
				g.bind(isInt);
				g.convertInt32ToF64(dd, Masm.helperRet);
			}
			g.jump(done);
		});
	}

	// ra = -rb: as a double where rb is known to be or has been seen to be one, else an int first (0 and
	// INT_MIN, doubles out of line), anything else ToNumber (H_TO_NUM) with its sign flipped
	public static function neg(g:JitGen, ra:Int, rb:Int, sawDbl:Bool) {
		if (g.isKnownF64(rb) || sawDbl) {
			negF64(g, ra, rb);
			return;
		}
		var d = Masm.scratchOp0;
		var x = g.regOf(rb, Masm.scratchOp0);
		var notInt = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		g.branchInt(false, x, notInt);
		g.branch32RI(EQ, x, 0, slow); // (-0 is a double)
		g.neg32Ovf(d, x, slow);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(notInt);
			g.branchDouble(false, x, slow);
			g.flipSign64(d, x);
			g.jump(done);
			// (0 - x would give +0 for a zero)
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.callHelper(JitA64.H_TO_NUM);
			g.checkExc();
			var isDbl = g.newLabel();
			g.branchInt(false, Masm.helperRet, isDbl);
			g.convertInt32ToF64(Masm.scratchF0, Masm.helperRet);
			g.boxDouble(Masm.helperRet, Masm.scratchF0);
			g.bind(isDbl);
			g.flipSign64(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// ra = -rb as a double
	static function negF64(g:JitGen, ra:Int, rb:Int) {
		var f0 = Masm.scratchF0;
		if (g.isKnownF64(rb) || g.isKnownInt(rb)) {
			var da = numberOf(g, rb, f0, Masm.scratchOp0, -1, -1);
			var dd = g.pickF64Dst(ra, da, -1);
			g.negF64(dd, da);
			g.storeF64(ra, dd);
			return;
		}
		var x = g.regOf(rb, Masm.scratchOp0);
		var notDbl = g.newLabel(), got = g.newLabel(), slow = g.newLabel();
		g.branchDouble(false, x, notDbl);
		g.move64ToF64(f0, x);
		g.bind(got);
		var dd = g.pickF64Dst(ra, f0, -1);
		g.negF64(dd, f0);
		g.storeF64(ra, dd);
		g.addCold(() -> {
			g.bind(notDbl);
			g.branchInt(false, x, slow);
			g.convertInt32ToF64(f0, x);
			g.jump(got);
			// ToNumber(x), then negated at got (0 - x would give +0 for a zero)
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.callHelper(JitA64.H_TO_NUM);
			g.checkExc();
			var isInt = g.newLabel();
			g.branchInt(true, Masm.helperRet, isInt);
			g.move64ToF64(f0, Masm.helperRet);
			g.jump(got);
			g.bind(isInt);
			g.convertInt32ToF64(f0, Masm.helperRet);
			g.jump(got);
		});
	}

	// ra = +rb (POS, TO_NUM): a number as it is, anything else through H_TO_NUM
	public static function toNum(g:JitGen, ra:Int, rb:Int) {
		if (g.isKnownInt(rb)) {
			if (ra != rb) g.storeV(ra, g.regOf(rb, Masm.scratchOp0));
			g.setKnownInt(ra, true);
			return;
		}
		var d = Masm.scratchOp0;
		var slow = g.newLabel(), done = g.newLabel();
		g.loadV(d, rb);
		g.branchInt(true, d, done);
		g.branchDouble(false, d, slow);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			if (g.argReg(0) != d) g.movePtr(g.argReg(0), d);
			g.callHelper(JitA64.H_TO_NUM);
			g.checkExc();
			g.jump(done);
		});
	}

	// ra = rb % rc: ints inline for a dividend not negative and a divisor above 0 (a dividend that is
	// a double holding such an integer too, out of line), anything else through H_MOD
	public static function mod(g:JitGen, ra:Int, rb:Int, rc:Int) {
		var d = Masm.scratchOp0, t = Masm.scratchOp2;
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var x = g.regOf(rb, Masm.scratchOp0), y = g.regOf(rc, Masm.scratchOp1);
		var xDbl = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		if (!k2) g.branchInt(false, y, slow);
		g.branch32RI(LE, y, 0, slow);
		if (!k1) g.branchInt(false, x, xDbl);
		g.branchNeg32(x, slow); // (a negative dividend may give -0)
		g.mod32Pos(d, x, y);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			if (!k1) {
				// (e.g. `(state >>> 0) % n`)
				g.bind(xDbl);
				g.branchDouble(false, x, slow);
				g.move64ToF64(Masm.scratchF0, x);
				g.convertF64ToUint63Exact(t, Masm.scratchF0, slow);
				g.modU64ByU32(d, t, y);
				g.boxInt32Zx(d, d);
				g.jump(done);
			}
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.loadV(g.argReg(1), rc);
			g.callHelper(JitA64.H_MOD);
			g.checkExc();
			g.jump(done);
		});
	}

	// ra = rb ** rc, through H_POW
	public static function pow(g:JitGen, ra:Int, rb:Int, rc:Int) {
		g.loadV(g.argReg(0), rb);
		g.loadV(g.argReg(1), rc);
		g.callHelper(JitA64.H_POW);
		g.checkExc();
		g.storeV(ra, Masm.helperRet);
		g.setKnownInt(ra, false);
	}

	// ARM64's Tier 1 inlines more of the compares than x64's: two flat one-byte strings compared
	// (compareFlatStrings), two strings tested for === (emitStrPairEq), ToBoolean of a string, an object
	// or a double. On x64 those cost Tier-1 compile time (+2.6% on crypto, +8% on earley-boyer with
	// --no-ssa, for no gain in the suites' Ir), so x64 keeps its helper calls: a follow-up decides.
	static inline var STRS_INLINE = #if (hxmc.arch == "arm64") true #else false #end;

	// The condition of rel (0 <, 1 <=, 2 >, 3 >=), negated (!(a < b), ...) if isNeg: on ints (signed),
	// on doubles (see Cond: a negated one holds when unordered), on strings (unsigned: compareFlatStrings)
	static inline function intCondOf(rel:Int, isNeg:Bool):Cond {
		return switch rel { case 0: isNeg ? GE : LT; case 1: isNeg ? GT : LE; case 2: isNeg ? LE : GT; default: isNeg ? LT : GE; };
	}
	static inline function fltCondOf(rel:Int, isNeg:Bool):Cond {
		return switch rel { case 0: isNeg ? PL : MI; case 1: isNeg ? HI : LS; case 2: isNeg ? LE : GT; default: isNeg ? LT : GE; };
	}
	static inline function strCondOf(rel:Int, isNeg:Bool):Cond {
		return switch rel { case 0: isNeg ? HS : LO; case 1: isNeg ? HI : LS; case 2: isNeg ? LS : HI; default: isNeg ? LO : HS; };
	}

	// fd = IR register r's value as a double, from its register s: converted if it is known to be an int,
	// else checked inline (for code out of line already), anything else to fail
	static inline function numberInline(g:JitGen, fd:Int, s:Int, known:Bool, fail:Int) {
		if (known) g.convertInt32ToF64(fd, s) else g.unboxNumber(fd, s, fail);
	}

	// ra = rb < rc, <=, >, >= (irOp LT..GTE) as true or false: as doubles where one is known to be or
	// has been seen to be one, else ints first
	public static function relCmp(g:JitGen, irOp:Int, ra:Int, rb:Int, rc:Int, sawDbl:Bool) {
		var rel = irOp - IrOp.LT;
		if (g.isKnownF64(rb) || g.isKnownF64(rc) || sawDbl) relCmpF64(g, rel, ra, rb, rc)
		else relCmpInt(g, rel, ra, rb, rc);
		g.setKnownInt(ra, false);
	}

	// ints inline; numbers and two flat one-byte strings out of line, anything else through H_REL_CMP
	static function relCmpInt(g:JitGen, rel:Int, ra:Int, rb:Int, rc:Int) {
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var x = g.regOf(rb, Masm.scratchOp0), y = g.regOf(rc, Masm.scratchOp1);
		var d = Masm.scratchOp0;
		var notInt = g.newLabel(), done = g.newLabel();
		if (!k1) g.branchInt(false, x, notInt);
		if (!k2) g.branchInt(false, y, notInt);
		g.cmp32(x, y);
		g.boxBoolIf(intCondOf(rel, false), d);
		g.bind(done);
		g.storeV(ra, d);
		if (k1 && k2) return;
		g.addCold(() -> {
			var slow = g.newLabel(), notNum = (k1 || k2 || !STRS_INLINE) ? slow : g.newLabel();
			g.bind(notInt);
			numberInline(g, Masm.scratchF0, x, k1, notNum);
			numberInline(g, Masm.scratchF1, y, k2, slow);
			g.boxCmpF64(fltCondOf(rel, false), d, Masm.scratchF0, Masm.scratchF1);
			g.jump(done);
			#if (hxmc.arch == "arm64")
			if (!k1 && !k2) {
				g.bind(notNum);
				g.compareFlatStrings(x, y, slow);
				g.boxBoolIf(strCondOf(rel, false), d);
				g.jump(done);
			}
			#end
			g.bind(slow);
			relCmpHelper(g, rel, rb, rc, false, 0);
			g.test32(Masm.helperRet);
			g.boxBoolIf(NE, d);
			g.jump(done);
		});
	}

	// as doubles: ints converted; anything else through H_REL_CMP
	static function relCmpF64(g:JitGen, rel:Int, ra:Int, rb:Int, rc:Int) {
		var bothNum = (g.isKnownF64(rb) || g.isKnownInt(rb)) && (g.isKnownF64(rc) || g.isKnownInt(rc));
		var d = Masm.scratchOp0;
		var slow = g.newLabel(), done = g.newLabel();
		var da = numberOf(g, rb, Masm.scratchF0, Masm.scratchOp0, -1, slow);
		var db = rb == rc ? da : numberOf(g, rc, Masm.scratchF1, Masm.scratchOp1, da, slow);
		g.boxCmpF64(fltCondOf(rel, false), d, da, db);
		g.bind(done);
		g.storeV(ra, d);
		if (bothNum) return;
		g.addCold(() -> {
			g.bind(slow);
			relCmpHelper(g, rel, rb, rc, false, 0);
			g.test32(Masm.helperRet);
			g.boxBoolIf(NE, d);
			g.jump(done);
		});
	}

	// helperRet = H_REL_CMP of IR registers a and b (or the constant kv): 1 or 0, gone to excLabel if it
	// threw (-1)
	static function relCmpHelper(g:JitGen, rel:Int, ra:Int, rb:Int, isK:Bool, kv:I64) {
		g.loadV(g.argReg(0), ra);
		if (isK) g.movePtrImm(g.argReg(1), kv) else g.loadV(g.argReg(1), rb);
		g.move32Imm(g.argReg(2), rel);
		g.callHelper(JitA64.H_REL_CMP);
		g.branchNeg32(Masm.helperRet, g.excLabel);
	}

	// To target if ra op rb (or the constant kv: the _K_ ops) for the compare-and-jump ops LT_JMP ..
	// NGTE_K_JMP: === and !== by strictEqBranch, else as relCmp does
	public static function cmpJump(g:JitGen, op:Int, ra:Int, rb:Int, target:Int, kv:I64, sawDbl:Bool) {
		var isK = op >= IrOp.LT_K_JMP;
		var b = op - (isK ? IrOp.LT_K_JMP : IrOp.LT_JMP); // 0-3 < <= > >=, 4 ===, 5 !==, 6-9 negated 0-3
		if (b == 4 || b == 5) {
			var isEq = b == 4;
			var fall = g.newLabel();
			strictEqBranch(g, ra, rb, isK, kv, isEq ? target : fall, isEq ? fall : target, isEq);
			g.bind(fall);
			return;
		}
		var isNeg = b >= 6, rel = isNeg ? b - 6 : b;
		if ((!isK || Val.isNum(kv))
			&& (g.isKnownF64(ra) || (!isK && g.isKnownF64(rb)) || (isK && Val.isDbl(kv)) || sawDbl)) {
			relJumpF64(g, rel, isNeg, ra, rb, isK, kv, target);
		} else {
			relJumpInt(g, rel, isNeg, ra, rb, isK, kv, target);
		}
	}

	// ints inline (against an int constant as an immediate); numbers and two flat one-byte strings out
	// of line, anything else through H_REL_CMP
	static function relJumpInt(g:JitGen, rel:Int, isNeg:Bool, ra:Int, rb:Int, isK:Bool, kv:I64, target:Int) {
		var kInt = isK && Val.isInt(kv), ki = kInt ? Val.asInt(kv) : 0;
		var k1 = g.isKnownInt(ra), k2 = isK ? kInt : g.isKnownInt(rb);
		var x = g.regOf(ra, Masm.scratchOp0), y = Masm.scratchOp1;
		if (!isK) y = g.regOf(rb, y) else if (!kInt) g.movePtrImm(y, kv);
		var c = intCondOf(rel, isNeg);
		var notInt = g.newLabel(), fall = g.newLabel();
		if (!k1) g.branchInt(false, x, notInt);
		if (!k2) g.branchInt(false, y, notInt);
		if (kInt) {
			g.branch32RI(c, x, ki, target);
		} else {
			g.cmp32(x, y);
			g.branchFlags(c, target);
		}
		g.bind(fall);
		if (k1 && k2) return;
		g.addCold(() -> {
			var f0 = Masm.scratchF0, f1 = Masm.scratchF1;
			var slow = g.newLabel(), notNum = (k1 || k2 || !STRS_INLINE) ? slow : g.newLabel();
			g.bind(notInt);
			numberInline(g, f0, x, k1, notNum);
			if (kInt) g.moveF64Imm(f1, Val.ofDbl((ki : Float))) else numberInline(g, f1, y, k2, slow);
			g.branchF64(fltCondOf(rel, isNeg), f0, f1, target);
			g.jump(fall);
			#if (hxmc.arch == "arm64")
			if (!k1 && !k2) {
				g.bind(notNum);
				g.compareFlatStrings(x, y, slow);
				g.branchFlags(strCondOf(rel, isNeg), target);
				g.jump(fall);
			}
			#end
			g.bind(slow);
			relCmpHelper(g, rel, ra, rb, isK, kv);
			g.branchTest32R(isNeg ? EQ : NE, Masm.helperRet, target);
			g.jump(fall);
		});
	}

	// as doubles: ints converted, a compare with a zero constant against 0; anything else through H_REL_CMP
	static function relJumpF64(g:JitGen, rel:Int, isNeg:Bool, ra:Int, rb:Int, isK:Bool, kv:I64, target:Int) {
		var bothNum = (g.isKnownF64(ra) || g.isKnownInt(ra)) && (isK || g.isKnownF64(rb) || g.isKnownInt(rb));
		var c = fltCondOf(rel, isNeg);
		var slow = g.newLabel(), fall = g.newLabel();
		var da = numberOf(g, ra, Masm.scratchF0, Masm.scratchOp0, -1, slow);
		if (isK && (kv == (0 : I64) || kv == Val.ofInt(0) || kv == ((1 : I64) << 63))) {
			g.branchF64Zero(c, da, target);
		} else {
			var db = if (!isK && ra == rb) {
				da;
			} else if (isK) {
				g.moveF64Imm(Masm.scratchF1, Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float)));
				Masm.scratchF1;
			} else {
				numberOf(g, rb, Masm.scratchF1, Masm.scratchOp1, da, slow);
			}
			g.branchF64(c, da, db, target);
		}
		g.bind(fall);
		if (bothNum) return;
		g.addCold(() -> {
			g.bind(slow);
			relCmpHelper(g, rel, ra, rb, isK, kv);
			g.branchTest32R(isNeg ? EQ : NE, Masm.helperRet, target);
			g.jump(fall);
		});
	}

	// To eqL if ra === rb (or the constant kv), else to neL, which follows if neFalls: identical values
	// and ints inline, two strings by emitStrPairEq and numbers out of line, else H_STRICT_EQ
	static function strictEqBranch(g:JitGen, ra:Int, rb:Int, isK:Bool, kv:I64, eqL:Int, neL:Int, neFalls:Bool) {
		var kInt = isK && Val.isInt(kv);
		var k1 = g.isKnownInt(ra), k2 = isK ? kInt : g.isKnownInt(rb);
		var x = g.regOf(ra, Masm.scratchOp0);
		if (kInt) {
			// against an int constant: an int by its low half, a double against it out of line
			var ki = Val.asInt(kv), notInt = g.newLabel(), back = g.newLabel();
			if (!k1) g.branchInt(false, x, notInt);
			g.branch32RI(EQ, x, ki, eqL);
			g.bind(back);
			if (!neFalls) g.jump(neL);
			if (k1) return;
			g.addCold(() -> {
				g.bind(notInt);
				g.branchDouble(false, x, neL);
				g.move64ToF64(Masm.scratchF0, x);
				g.moveF64Imm(Masm.scratchF1, Val.ofDbl((ki : Float)));
				g.branchF64(EQ, Masm.scratchF0, Masm.scratchF1, eqL);
				g.jump(back);
			});
			return;
		}
		var y = Masm.scratchOp1;
		if (!isK) y = g.regOf(rb, y) else g.movePtrImm(y, kv);
		if (k1 && k2) {
			g.cmp32(x, y);
			g.branchFlags(EQ, eqL);
			if (!neFalls) g.jump(neL);
			return;
		}
		var num = g.newLabel(), strs = g.newLabel(), slow = g.newLabel(), back = g.newLabel();
		if (!k1) g.branchDouble(true, x, num);
		if (!k2 && (!isK || Val.isDbl(kv) || Val.isStr(kv))) g.branchDouble(true, y, num);
		g.cmp64(x, y);
		g.branchFlags(EQ, eqL);
		// only two strings may be equal as different values
		var mayStr = !k1 && !k2 && (!isK || Val.isStr(kv));
		if (mayStr) {
			g.branchTag(NE, x, 3, neL);
			g.branchTag(EQ, y, 3, strs);
		}
		g.bind(back);
		if (!neFalls) g.jump(neL);
		g.addCold(() -> {
			g.bind(num);
			numberInline(g, Masm.scratchF0, x, k1, neL);
			numberInline(g, Masm.scratchF1, y, k2, neL);
			g.branchF64(EQ, Masm.scratchF0, Masm.scratchF1, eqL);
			g.jump(back);
			if (mayStr) {
				g.bind(strs);
				#if (hxmc.arch == "arm64")
				g.emitStrPairEq(x, y, eqL, neL, slow);
				#end
				g.bind(slow);
				g.loadV(g.argReg(0), ra);
				if (isK) g.movePtrImm(g.argReg(1), kv) else g.loadV(g.argReg(1), rb);
				g.callHelper(JitA64.H_STRICT_EQ);
				g.branchTest32R(NE, Masm.helperRet, eqL);
				g.jump(back);
			}
		});
	}

	// ra = rb === rc (isEq) or !== as true or false
	public static function strictEq(g:JitGen, isEq:Bool, ra:Int, rb:Int, rc:Int) {
		var d = Masm.scratchOp0;
		var eqL = g.newLabel(), neL = g.newLabel(), done = g.newLabel();
		strictEqBranch(g, rb, rc, false, 0, eqL, neL, true);
		g.bind(neL);
		g.movePtrImm(d, isEq ? Val.FALSE() : Val.TRUE());
		g.jump(done);
		g.bind(eqL);
		g.movePtrImm(d, isEq ? Val.TRUE() : Val.FALSE());
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// ra = rb == rc (isEq) or != as true or false: two ints, two objects, null or undefined on a side
	// inline, anything else through H_LOOSE_EQ
	public static function looseEq(g:JitGen, isEq:Bool, ra:Int, rb:Int, rc:Int) {
		var x = g.regOf(rb, Masm.scratchOp0), y = g.regOf(rc, Masm.scratchOp1);
		var d = Masm.scratchOp0, c:Cond = isEq ? EQ : NE;
		var notInt = g.newLabel(), notObj = g.newLabel(), notNull = g.newLabel();
		var yes = g.newLabel(), no = g.newLabel(), slow = g.newLabel(), done = g.newLabel();
		g.branchInt(false, x, notInt);
		g.branchInt(false, y, notInt);
		g.cmp32(x, y);
		g.boxBoolIf(c, d);
		g.jump(done);
		g.bind(notInt);
		g.branchObject(false, x, notObj);
		g.branchObject(false, y, notObj);
		g.cmp64(x, y);
		g.boxBoolIf(c, d);
		g.jump(done);
		g.bind(notObj);
		// (null == undefined; neither is == anything else)
		g.branchNullish(false, x, notNull);
		g.branchNullish(true, y, yes);
		g.jump(no);
		g.bind(notNull);
		g.branchNullish(false, y, slow);
		g.bind(no);
		g.movePtrImm(d, isEq ? Val.FALSE() : Val.TRUE());
		g.jump(done);
		g.bind(yes);
		g.movePtrImm(d, isEq ? Val.TRUE() : Val.FALSE());
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), rb);
			g.loadV(g.argReg(1), rc);
			g.callHelper(JitA64.H_LOOSE_EQ);
			g.branchNeg32(Masm.helperRet, g.excLabel);
			g.test32(Masm.helperRet);
			g.boxBoolIf(c == EQ ? NE : EQ, d);
			g.jump(done);
		});
	}

	// ra = rb is undefined or null (IS_NULLISH), is undefined (IS_UNDEF), is null (IS_NULL)
	public static function isNullish(g:JitGen, irOp:Int, ra:Int, rb:Int) {
		var x = g.regOf(rb, Masm.scratchOp0), d = Masm.scratchOp0;
		if (irOp == IrOp.IS_NULLISH) {
			g.nullishSet(true, Masm.scratchOp2, x);
			g.boxBool(d, Masm.scratchOp2);
		} else {
			g.movePtrImm(Masm.scratchOp1, irOp == IrOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
			g.cmp64(x, Masm.scratchOp1);
			g.boxBoolIf(EQ, d);
		}
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// ra = typeof rb, through H_TYPEOF
	public static function typeOf(g:JitGen, ra:Int, rb:Int) {
		g.loadV(g.argReg(0), rb);
		g.callHelper(JitA64.H_TYPEOF);
		g.storeV(ra, Masm.helperRet);
		g.setKnownInt(ra, false);
	}

	// To trueL or falseL by ToBoolean of IR register r: an int, undefined, null, a boolean, a symbol, a
	// string, an object and a double inline (x64: an int, undefined, null and a boolean; see
	// STRS_INLINE), anything else through H_TRUTHY. The last jump is left out where its label follows
	// (trueFalls, falseFalls).
	static function truthyBranch(g:JitGen, r:Int, trueL:Int, falseL:Int, trueFalls:Bool, falseFalls:Bool) {
		var s = g.regOf(r, Masm.scratchOp0);
		if (g.isKnownInt(r)) {
			if (falseFalls) g.branchTest32R(NE, s, trueL) else {
				g.branchTest32R(EQ, s, falseL);
				if (!trueFalls) g.jump(trueL);
			}
			return;
		}
		var notInt = g.newLabel(), notSpec = g.newLabel(), notStr = g.newLabel(), slow = g.newLabel();
		var t = Masm.scratchVal, p = Masm.scratchPtr;
		g.branchInt(false, s, notInt);
		g.branchTest32R(EQ, s, falseL);
		g.jump(trueL);
		g.bind(notInt);
		#if (hxmc.arch != "arm64")
		g.branchPtrImm(EQ, s, Val.TRUE(), trueL);
		g.branchPtrImm(EQ, s, Val.FALSE(), falseL);
		g.branchNullish(true, s, falseL);
		g.jump(slow);
		#else
		g.loadTag(t, s);
		g.branchTagIn(NE, t, 2, notSpec);
		// true and the symbols are above false, null and undefined
		g.branchPtrImm(HS, s, Val.TRUE(), trueL);
		g.jump(falseL);
		g.bind(notSpec);
		g.branchTagIn(NE, t, 3, notStr);
		g.untagKnown(p, s, 3);
		g.load32(p, p, Val.STR_LEN);
		g.branchTest32R(EQ, p, falseL);
		g.jump(trueL);
		g.bind(notStr);
		g.branchObject(true, s, trueL);
		g.branchDouble(false, s, slow);
		g.branchFalsyDouble(s, falseL);
		if (!trueFalls) g.jump(trueL);
		#end
		g.addCold(() -> {
			g.bind(slow);
			g.loadV(g.argReg(0), r);
			g.callHelper(JitA64.H_TRUTHY);
			g.branchTest32R(NE, Masm.helperRet, trueL);
			g.jump(falseL);
		});
	}

	// To target if IR register r is truthy (JMP_T) or falsy (JMP_F)
	public static function truthyJump(g:JitGen, ifTrue:Bool, r:Int, target:Int) {
		var fall = g.newLabel();
		if (ifTrue) truthyBranch(g, r, target, fall, false, true) else truthyBranch(g, r, fall, target, true, false);
		g.bind(fall);
	}

	// ra = !rb as true or false
	public static function lnot(g:JitGen, ra:Int, rb:Int) {
		var d = Masm.scratchOp0;
		var isT = g.newLabel(), isF = g.newLabel(), done = g.newLabel();
		truthyBranch(g, rb, isT, isF, false, true);
		g.bind(isF);
		g.movePtrImm(d, Val.TRUE());
		g.jump(done);
		g.bind(isT);
		g.movePtrImm(d, Val.FALSE());
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// ra = rb (a double the block keeps unboxed stays so)
	public static function mov(g:JitGen, ra:Int, rb:Int) {
		if (g.isKnownF64(rb)) {
			if (ra != rb) g.storeF64(ra, g.getKnownF64Reg(rb, Masm.scratchF0, -1));
			return;
		}
		var k = g.isKnownInt(rb);
		if (ra != rb) g.storeV(ra, g.regOf(rb, Masm.scratchOp0));
		g.setKnownInt(ra, k);
	}

	// ra = global `slot` (a slot of the globals object); its hole (an accessor, or not declared) through
	// H_GLOB_GET: the getter, else a ReferenceError, or undefined for typeof
	public static function getGlob(g:JitGen, ra:Int, slot:Int, forTypeof:Bool) {
		var d = Masm.scratchOp0;
		var slow = g.newLabel(), done = g.newLabel();
		g.loadPtr(d, g.globalsReg(Masm.scratchPtr), slot * 8);
		g.branchPtrImm(EQ, d, Val.HOLE(), slow);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			g.move32Imm(g.argReg(0), slot);
			g.move32Imm(g.argReg(1), forTypeof ? 1 : 0);
			g.callHelper(JitA64.H_GLOB_GET);
			g.checkExc();
			g.jump(done);
		});
	}

	// Global `slot` = ra, inline only where its whole write state byte (at GLOB_STATE_OFF - slot) is
	// GLOB_MANY, else through H_GLOB_SET. No write barrier: the globals are a root of every collection.
	public static function setGlob(g:JitGen, ra:Int, slot:Int, strict:Bool) {
		var v = g.regOf(ra, Masm.scratchOp0);
		var gl = g.globalsReg(Masm.scratchPtr);
		var slow = g.newLabel(), done = g.newLabel();
		g.branch8(NE, gl, Ir.GLOB_STATE_OFF - slot, Ir.GLOB_MANY, slow);
		g.storePtr(gl, slot * 8, v);
		g.bind(done);
		g.addCold(() -> {
			g.bind(slow);
			g.movePtr(g.argReg(1), v); // (first: v may be argReg(0))
			g.move32Imm(g.argReg(0), slot);
			g.move32Imm(g.argReg(2), strict ? 1 : 0);
			g.callHelper(JitA64.H_GLOB_SET);
			g.checkExc();
			g.jump(done);
		});
	}

	// ra = a new variable cell holding ra (init) or undefined: bump-allocated from the young generation
	// (H_CONST_HEAP_CTL), else by H_NEW_CELL
	public static function newCell(g:JitGen, ra:Int, init:Bool) {
		var ctl = Masm.scratchPtr, p = Masm.scratchOp0, t = Masm.scratchOp1;
		var slow = g.newLabel(), done = g.newLabel();
		g.loadHelperSlot(ctl, JitA64.H_CONST_HEAP_CTL);
		g.bumpAlloc(p, ctl, Val.GC_CELL_ALLOC, t, slow);
		g.movePtrImm(t, ((Val.GC_CELL : I64) << 32) | (Val.GC_CELL_ALLOC : I64));
		g.storePtr(p, 0, t);
		if (init) g.storePtr(p, Val.GC_HDR, g.regOf(ra, t));
		else g.store64Imm(p, Val.GC_HDR, Val.UNDEF());
		g.add64Imm(p, p, Val.GC_HDR);
		g.tagPtr(p, p, 7);
		g.bind(done);
		g.storeV(ra, p);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			if (init) g.loadV(g.argReg(0), ra) else g.movePtrImm(g.argReg(0), Val.UNDEF());
			g.callHelper(JitA64.H_NEW_CELL);
			g.jump(done);
		});
	}

	// ra = its own cell's value in a new cell (a loop's fresh binding), a value not in a cell as it is
	public static function closeLoc(g:JitGen, ra:Int) {
		g.loadV(g.argReg(0), ra);
		g.callHelper(JitA64.H_CLOSE_LOC);
		g.storeV(ra, Masm.helperRet);
		g.setKnownInt(ra, false);
	}

	// ra = the value in the cell rb
	public static function getCell(g:JitGen, ra:Int, rb:Int) {
		var p = Masm.scratchPtr, d = Masm.scratchOp0;
		g.untagKnown(p, g.regOf(rb, d), 7);
		g.loadPtr(d, p, 0);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// the cell ra = rb, with the write barrier unless rb is known to be an int
	public static function setCell(g:JitGen, ra:Int, rb:Int) {
		var p = Masm.scratchPtr;
		g.untagKnown(p, g.regOf(ra, Masm.scratchOp0), 7);
		g.storePtr(p, 0, g.regOf(rb, Masm.scratchOp1));
		if (!g.isKnownInt(rb)) g.emitWb(p);
	}

	// The cell of this frame's upvalue k, in scratchPtr
	static function upvalCell(g:JitGen, k:Int):Int {
		var p = Masm.scratchPtr;
		g.loadPtr(p, g.frameFnReg(p), Val.FN_UPVALS);
		g.loadPtr(p, p, k * 8);
		return p;
	}

	// ra = upvalue k
	public static function getUpval(g:JitGen, ra:Int, k:Int) {
		var d = Masm.scratchOp0;
		g.loadPtr(d, upvalCell(g, k), 0);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// upvalue k = ra, with the write barrier on its cell unless ra is known to be an int
	public static function setUpval(g:JitGen, ra:Int, k:Int) {
		var v = g.regOf(ra, Masm.scratchOp0);
		var p = upvalCell(g, k);
		g.storePtr(p, 0, v);
		if (!g.isKnownInt(ra)) g.emitWb(p);
	}

	// upvalue k++ (its value unused): an int inline, anything else ToNumber(x) + 1 through H_TO_NUM and
	// H_ADD
	public static function incUpval(g:JitGen, k:Int) {
		var x = Masm.scratchOp0;
		var slow = g.newLabel(), done = g.newLabel();
		var p = upvalCell(g, k);
		g.loadPtr(x, p, 0);
		g.branchInt(false, x, slow);
		g.int32OpOvfImm(ADD, x, x, 1, slow); // (the slow path loads it again)
		g.boxInt32Zx(x, x);
		g.storePtr(p, 0, x);
		g.bind(done);
		g.addCold(() -> {
			g.bind(slow);
			g.loadPtr(g.argReg(0), upvalCell(g, k), 0);
			g.callHelper(JitA64.H_TO_NUM);
			g.checkExc();
			if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
			g.movePtrImm(g.argReg(1), Val.ofInt(1));
			g.callHelper(JitA64.H_ADD);
			g.checkExc();
			var c = upvalCell(g, k); // (the call kept no scratch)
			g.storePtr(c, 0, Masm.helperRet);
			g.emitWb(c);
			g.jump(done);
		});
	}

	// ra = this frame's function
	public static function thisFunc(g:JitGen, ra:Int) {
		var d = Masm.scratchOp0;
		g.tagPtr(d, g.frameFnReg(Masm.scratchPtr), 6);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// ra = new.target (the runtime keeps it where H_CONST_NEWTARGET_PTR points)
	public static function newTarget(g:JitGen, ra:Int) {
		var p = Masm.scratchPtr, d = Masm.scratchOp0;
		g.loadHelperSlot(p, JitA64.H_CONST_NEWTARGET_PTR);
		g.loadPtr(d, p, 0);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// ra = this frame's function's home object
	public static function homeObject(g:JitGen, ra:Int) {
		var d = Masm.scratchOp0;
		g.loadPtr(d, g.frameFnReg(Masm.scratchPtr), Val.FN_HOME);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// d = the boxed double fd, a NaN as the canonical NaN (a NaN with tag bits would box as a tagged value);
	// all inline, for code already out of line
	static function boxNumber(g:JitGen, d:Int, fd:Int) {
		var isNan = g.newLabel(), got = g.newLabel();
		g.branchNaN(fd, isNan);
		g.boxDouble(d, fd);
		g.jump(got);
		g.bind(isNan);
		g.movePtrImm(d, Val.CANON_NAN());
		g.bind(got);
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
