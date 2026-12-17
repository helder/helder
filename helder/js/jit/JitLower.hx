package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.Masm;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// An element's index register, and the labels of a double key's cold conversion (JitLower.elemIndex)
typedef ElemIndex = {i:Int, dbl:Int, ok:Int};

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

	// ra = rb op rc for &, |, ^, <<, >>, >>>: both ToInt32 (ints and doubles inline), >>> boxing a result
	// of 2^31 or more as a double; anything else (an object, a BigInt) through H_NUM_BIN
	public static function bitwise(g:JitGen, irOp:Int, ra:Int, rb:Int, rc:Int) {
		var op = intOp(irOp);
		// (x is the result's register too; y is not x64's RCX, which the ToInt32 of a double uses)
		var x = Masm.scratchOp0, y = Masm.scratchOp2, d = Masm.scratchOp0;
		var k1 = g.isKnownInt(rb), k2 = g.isKnownInt(rc);
		var slow = g.newLabel(), done = g.newLabel();
		if (k1 && k2) {
			x = g.regOf(rb, x);
			y = g.regOf(rc, y);
		} else {
			int32Of(g, x, rb, k1, slow);
			int32Of(g, y, rc, k2, slow);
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
		// (an int: two BigInts give a BigInt, a BigInt with an int throws)
		g.setKnownInt(ra, op != SHR && (k1 || k2));
		if (!(k1 && k2)) {
			g.addCold(() -> {
				g.bind(slow);
				g.move32Imm(g.argReg(0), irOp);
				g.loadV(g.argReg(1), rb);
				g.loadV(g.argReg(2), rc);
				g.callHelper(JitA64.H_NUM_BIN);
				g.checkExc();
				if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
				g.jump(done);
			});
		}
	}

	// ra = ~rb (ToInt32 as bitwise does; anything else, a BigInt too, through H_BNOT_VAL)
	public static function bnot(g:JitGen, ra:Int, rb:Int) {
		var x = Masm.scratchOp0, d = Masm.scratchOp0;
		var k = g.isKnownInt(rb);
		var slow = g.newLabel(), done = g.newLabel();
		if (k) x = g.regOf(rb, x) else int32Of(g, x, rb, false, slow);
		g.not32(d, x);
		g.boxInt32Zx(d, d);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, k);
		if (!k) {
			g.addCold(() -> {
				g.bind(slow);
				g.loadV(g.argReg(0), rb);
				g.callHelper(JitA64.H_BNOT_VAL);
				g.checkExc();
				if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
				g.jump(done);
			});
		}
	}

	// ra = (rb + rc) | 0 or (rb - rc) | 0: ints inline, anything else through H_ADD or H_SUB, then
	// toInt32Val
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
				toInt32Val(g, d);
				g.jump(done);
			});
		}
	}

	// ra = (rb / rc) | 0: ints inline (not by 0, nor INT_MIN by -1), anything else through H_DIV, then
	// toInt32Val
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
			toInt32Val(g, d);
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
	// always one), anything else through H_INC_VAL or H_DEC_VAL (ToNumeric: a BigInt stays one)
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
			g.callHelper(isInc ? JitA64.H_INC_VAL : JitA64.H_DEC_VAL); // (never a string concat)
			g.checkExc();
			g.jump(done);
		});
	}

	// ra = rb++ / rb--: ra the old value (ToNumeric), rb one more or less; ints inline, anything else
	// through H_TO_NUMERIC, then H_INC_VAL or H_DEC_VAL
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
			g.callHelper(JitA64.H_TO_NUMERIC);
			g.checkExc();
			g.saveAcrossCall(Masm.helperRet);
			if (g.argReg(0) != Masm.helperRet) g.movePtr(g.argReg(0), Masm.helperRet);
			g.callHelper(isInc ? JitA64.H_INC_VAL : JitA64.H_DEC_VAL);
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
		// (an FPR holds a number only: a BigInt result needs both operands BigInts, so neither known)
		var canKeepF64 = bothNum || (op != FADD && (num1 || num2));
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

	// ra = -rb: as a double where rb is known to be a number and has been seen to be a double, else an
	// int first (0 and INT_MIN, doubles out of line), anything else (a BigInt too) through H_NEG_VAL
	public static function neg(g:JitGen, ra:Int, rb:Int, sawDbl:Bool) {
		if (g.isKnownF64(rb) || (sawDbl && g.isKnownInt(rb))) {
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
			g.callHelper(JitA64.H_NEG_VAL);
			g.checkExc();
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// ra = -rb as a double, rb known to be a number
	static function negF64(g:JitGen, ra:Int, rb:Int) {
		var da = numberOf(g, rb, Masm.scratchF0, Masm.scratchOp0, -1, -1);
		var dd = g.pickF64Dst(ra, da, -1);
		g.negF64(dd, da);
		g.storeF64(ra, dd);
	}

	// ra = +rb (POS) or ToNumeric(rb) (TO_NUM): a number as it is, anything else through H_TO_NUM or
	// H_TO_NUMERIC (which keeps a BigInt one)
	public static function toNum(g:JitGen, ra:Int, rb:Int, irOp:Int) {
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
			g.callHelper(irOp == IrOp.POS ? JitA64.H_TO_NUM : JitA64.H_TO_NUMERIC);
			g.checkExc();
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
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
		// only two strings, or two BigInts (T_SPEC pointers above 5, as symbols are), may be equal as
		// different values
		var mayStr = !k1 && !k2 && (!isK || Val.isStr(kv));
		var mayBig = !k1 && !k2 && (!isK || Val.isBigInt(kv));
		// (the tags in order: ..., a string, T_SPEC, an int; specs sorts out an int)
		var specs = g.newLabel(), t = JitGen.tmp0;
		if (mayStr && mayBig) {
			g.loadTag(t, x);
			g.branchTagIn(LO, t, 3, neL);
			g.branchTagIn(HI, t, 3, specs);
			g.branchTag(EQ, y, 3, strs);
		} else if (mayStr) {
			g.branchTag(NE, x, 3, neL);
			g.branchTag(EQ, y, 3, strs);
		} else if (mayBig) {
			g.branchTag(EQ, x, 2, specs);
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
				#else
				if (mayBig) g.jump(slow);
				#end
			}
			if (mayBig) {
				// (x a T_SPEC value or an int: H_STRICT_EQ where y is a T_SPEC pointer, a BigInt or a symbol)
				g.bind(specs);
				if (!isK) {
					g.branchTag(NE, y, 2, back);
					g.movePtrImm(JitGen.tmp1, Val.TAG_SPEC() | (5 : I64)); // (not cmp64Imm: ARM64's x1 may be y)
					g.cmp64(y, JitGen.tmp1);
					g.branchFlags(LS, back);
				}
			}
			if (mayStr || mayBig) {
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
		// true is above false, null and undefined; the pointers above it are a symbol (truthy) or a BigInt,
		// whose limb count is where a string's length is
		var len = g.newLabel();
		g.cmp64Imm(s, Val.TRUE());
		g.branchFlags(EQ, trueL);
		g.branchFlags(LO, falseL);
		g.untagKnown(p, s, 2);
		g.branchTestBit32(NE, p, Val.STR_FLAGS, 2, trueL); // (STR_FLAG_SYMBOL: 0 in a BigInt)
		g.jump(len);
		g.bind(notSpec);
		g.branchTagIn(NE, t, 3, notStr);
		g.untagKnown(p, s, 3);
		g.bind(len);
		g.load32(p, p, Val.STR_LEN); // (Val.BIG_COUNT)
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

	// upvalue k++ (its value unused): an int inline, anything else through H_INC_VAL (ToNumeric(x) + 1)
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
			g.callHelper(JitA64.H_INC_VAL);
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

	// ---- Property ICs (GET_PROP, SET_PROP / DEF_PROP): the IC's ways as they are when the code is made,
	// inline; a miss tries the IC's current ways (dynGetProp / dynSetProp), then H_GET_PROP / H_SET_PROP.
	// Registers: the value in scratchOp0, the object's pointer in tmp0, its shape id (or a function's
	// props) in scratchOp2, tmp1 for overflow slots, tmp2 the tag (ARM64's branchPtrImm uses scratchOp1).

	// helperRet = rb's property through H_GET_PROP (its IC ic)
	static function getPropCall(g:JitGen, rb:Int, ic:Ptr) {
		g.loadV(g.argReg(0), rb);
		g.movPtr(g.argReg(1), ic);
		g.callHelper(JitA64.H_GET_PROP);
		g.checkExc();
	}

	// ra's property = rb through H_SET_PROP (its IC ic)
	static function setPropCall(g:JitGen, ra:Int, rb:Int, ic:Ptr) {
		g.loadV(g.argReg(0), ra);
		g.movPtr(g.argReg(1), ic);
		g.loadV(g.argReg(2), rb);
		g.callHelper(JitA64.H_SET_PROP);
		g.checkExc();
	}

	// to slow unless the prototypes' epoch (Heap.protoEpoch) is still `epoch` (through scratchTmp)
	static function checkEpoch(g:JitGen, epoch:Int, slow:Int) {
		var t = Masm.scratchTmp;
		g.loadHelperSlot(t, JitA64.H_CONST_EPOCH_PTR);
		g.branch32(NE, t, 0, epoch, slow);
	}

	// d = v, a value an IC found (kept alive for the code)
	static function cachedVal(g:JitGen, d:Int, v:I64) {
		Gc.jitPinnedVals.push(v);
		g.movePtrImm(d, v);
	}

	// d = slot `slot` of the object at o (an overflow slot through t)
	static function loadSlot(g:JitGen, d:Int, o:Int, slot:Int, t:Int) {
		if (slot < Val.OBJ_INLINE_N) {
			g.loadPtr(d, o, Val.OBJ_INLINE + slot * 8);
		} else {
			g.loadPtr(t, o, Val.OBJ_OVERFLOW);
			g.loadPtr(d, t, (slot - Val.OBJ_INLINE_N) * 8);
		}
	}

	// ra = rb's property through its IC icIdx
	public static function getProp(g:JitGen, ra:Int, rb:Int, icIdx:Int) {
		var ic = g.p.propIcs.add(icIdx * Val.PIC_SIZE);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		var icEpoch = Mem.getI32(ic, Val.PIC_EPOCH);
		var d = Masm.scratchOp0, o = JitGen.tmp0, sh = Masm.scratchOp2, t = JitGen.tmp1;

		// `.length` even where the IC saw nothing
		if (nameKey == Rt.sLength && cnt == 0) {
			g.emitOp(0, IrOp.GET_LEN, ra, rb, 0);
			return;
		}

		var slow = g.newLabel(), done = g.newLabel();
		if (cnt == 0 && (nameKey == Rt.sPush || nameKey == Rt.sPop || nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt)) {
			// (a cold site: the Array or String method itself, while its prototype is as it was)
			var isStrM = nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt;
			var cachedFn = Rt.getProp(isStrM ? Rt.strProto : Rt.arrProto, nameKey);
			var v = g.regOf(rb, d);
			g.branchTag(NE, v, isStrM ? 3 : 5, slow);
			if (!isStrM) {
				g.untagKnown(o, v, 5);
				g.loadPtr(t, o, Val.ARR_PROPS);
				g.branchTestPtr(NE, t, slow);
				g.loadPtr(t, o, Val.ARR_PROTO);
				g.loadHelperSlot(sh, JitA64.H_CONST_ARR_PROTO);
				g.cmp64(t, sh);
				g.branchFlags(NE, slow);
			}
			checkEpoch(g, Heap.protoEpoch, slow);
			cachedVal(g, d, cachedFn);
			g.bind(done);
			g.storeV(ra, d);
			g.setKnownInt(ra, false);
			g.addCold(() -> {
				g.bind(slow);
				var propSlow = g.newLabel();
				dynGetProp(g, rb, ic, propSlow, done);
				g.bind(propSlow);
				getPropCall(g, rb, ic);
				g.jump(done);
			});
			return;
		}

		if (nameKey == Rt.sPrototype) {
			// a function's own .prototype (FN_CTOR_PROTO: 0 or null where it has none yet)
			var v = g.regOf(rb, d);
			g.branchTag(NE, v, 6, slow);
			g.untagKnown(o, v, 6);
			g.loadPtr(d, o, Val.FN_CTOR_PROTO);
			g.branchTestPtr(EQ, d, slow);
			g.branchPtrImm(EQ, d, Val.NULL(), slow);
			g.bind(done);
			g.storeV(ra, d);
			g.setKnownInt(ra, false);
			g.addCold(() -> {
				g.bind(slow);
				getPropCall(g, rb, ic);
				g.jump(done);
			});
			return;
		}

		if (cnt > Val.PIC_MAX_WAYS) {
			getPropCall(g, rb, ic);
			g.storeV(ra, Masm.helperRet);
			g.setKnownInt(ra, false);
			return;
		}

		if (cnt == 0) {
			// a cold site: the IC's ways when the code runs
			dynGetProp(g, rb, ic, slow, done);
		} else {
			// Ways: shape id > 0 an object's own slot (or, slot < 0, a value on its prototype chain);
			// <= -100000000 a prototype object's own property; -5, -3, -1 an array's, a string's, a
			// number's (from their prototypes); -6, (-100000000, -10000], (-10000, -1000) a function's
			var hasObjWays = false, hasFnWays = false;
			var arrVal:I64 = 0, strVal:I64 = 0, numVal:I64 = 0;
			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				if (sid > 0 || sid <= -100000000) hasObjWays = true;
				else if (sid == -5) arrVal = Mem.getI64(ic, off + 8);
				else if (sid == -3) strVal = Mem.getI64(ic, off + 8);
				else if (sid == -1) numVal = Mem.getI64(ic, off + 8);
				else if (sid == -6 || (sid <= -10000 && sid > -100000000) || (sid < -1000 && sid > -10000)) hasFnWays = true;
			}
			var hasArr = arrVal != (0 : I64), hasStr = strVal != (0 : I64), hasNum = numVal != (0 : I64);
			if (!hasObjWays && !hasArr && !hasStr && !hasNum && !hasFnWays) {
				getPropCall(g, rb, ic);
				g.storeV(ra, Masm.helperRet);
				g.setKnownInt(ra, false);
				return;
			}
			var v = g.regOf(rb, d);
			var tg = JitGen.tmp2;
			g.loadTag(tg, v);

			if (hasObjWays) {
				var notObj = g.newLabel();
				g.branchTagIn(NE, tg, 4, (hasArr || hasStr || hasNum || hasFnWays) ? notObj : slow);
				g.untagKnown(o, v, 4);
				g.load32(sh, o, Val.OBJ_SHAPE_ID);
				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var sid = Mem.getI32(ic, off);
					if (sid <= 0 && sid > -100000000) continue;
					var slot = Mem.getI32(ic, off + 4);
					var nextWay = g.newLabel();
					if (sid <= -100000000) {
						// a prototype object (shape id 0) whose own shape is rshId
						g.branch32RI(NE, sh, 0, nextWay);
						g.loadPtr(t, o, Val.OBJ_OVERFLOW);
						g.branchTestPtr(EQ, t, nextWay);
						g.branch32(NE, t, Val.SH_ID, -100000000 - sid, nextWay);
						checkEpoch(g, icEpoch, slow);
						cachedVal(g, d, Mem.getI64(ic, off + 8));
					} else {
						g.branch32RI(NE, sh, sid, nextWay);
						if (slot >= 0) {
							loadSlot(g, d, o, slot, t);
						} else {
							checkEpoch(g, icEpoch, slow);
							cachedVal(g, d, Mem.getI64(ic, off + 8));
						}
					}
					g.jump(done);
					g.bind(nextWay);
				}
				g.jump(slow);
				if (hasArr || hasStr || hasNum || hasFnWays) g.bind(notObj);
			}

			if (hasArr) {
				// (an array with no own named properties: ARR_FLAGS 0)
				var notArr = g.newLabel();
				g.branchTagIn(NE, tg, 5, (hasStr || hasNum || hasFnWays) ? notArr : slow);
				g.untagKnown(o, v, 5);
				g.branchTest32(NE, o, Val.ARR_FLAGS, slow);
				checkEpoch(g, icEpoch, slow);
				cachedVal(g, d, arrVal);
				if (hasStr || hasNum || hasFnWays) { g.jump(done); g.bind(notArr); }
			}

			if (hasStr) {
				var notStr = g.newLabel();
				g.branchTagIn(NE, tg, 3, (hasNum || hasFnWays) ? notStr : slow);
				checkEpoch(g, icEpoch, slow);
				cachedVal(g, d, strVal);
				if (hasNum || hasFnWays) { g.jump(done); g.bind(notStr); }
			}

			if (hasNum) {
				var isNum = g.newLabel(), notNum = g.newLabel();
				g.branchInt(true, v, isNum);
				g.branchDouble(false, v, hasFnWays ? notNum : slow);
				g.bind(isNum);
				checkEpoch(g, icEpoch, slow);
				cachedVal(g, d, numVal);
				if (hasFnWays) { g.jump(done); g.bind(notNum); }
			}

			if (hasFnWays) {
				// sh = the function's own properties object (FN_PROPS, or 0)
				g.branchTagIn(NE, tg, 6, slow);
				g.untagKnown(o, v, 6);
				g.loadPtr(sh, o, Val.FN_PROPS);
				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var ws = Mem.getI32(ic, off);
					var sl = Mem.getI32(ic, off + 4);
					var nextW = g.newLabel();
					if (ws == -6 && sl >= 0) {
						// an own property: slot sl of props of shape psid
						g.branchTestPtr(EQ, sh, nextW);
						g.branch32(NE, sh, Val.OBJ_SHAPE_ID, Mem.getI64(ic, off + 8).toInt(), nextW);
						loadSlot(g, d, sh, sl, t);
					} else if ((ws == -6 || (ws <= -10000 && ws > -100000000)) && sl == -1) {
						// from Function.prototype: no own props (-6) or props of shape psid, the default proto
						if (ws == -6) {
							g.branchTestPtr(NE, sh, nextW);
						} else {
							g.branchTestPtr(EQ, sh, nextW);
							g.branch32(NE, sh, Val.OBJ_SHAPE_ID, -10000 - ws, nextW);
						}
						g.loadPtr(t, o, Val.FN_PROTO);
						g.branchPtrImm(NE, t, Val.NULL(), nextW);
						checkEpoch(g, icEpoch, slow);
						cachedVal(g, d, Mem.getI64(ic, off + 8));
					} else if (ws < -1000 && ws > -10000 && sl == -1) {
						// a builtin function's (its proto id ws + 1000)
						g.branch32(NE, o, Val.FN_PROTO_ID, ws + 1000, nextW);
						checkEpoch(g, icEpoch, slow);
						cachedVal(g, d, Mem.getI64(ic, off + 8));
					} else {
						continue;
					}
					g.jump(done);
					g.bind(nextW);
				}
				g.jump(slow);
			}
		}
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			if (cnt > 0 && cnt < Val.PIC_MAX_WAYS) {
				var realSlow = g.newLabel();
				dynGetProp(g, rb, ic, realSlow, done);
				g.bind(realSlow);
			}
			getPropCall(g, rb, ic);
			g.jump(done);
		});
	}

	// scratchOp0 = rb's property by the IC's ways as they are when the code runs (an object's own slot
	// or a value from its prototypes), then to done; else to slow
	public static function dynGetProp(g:JitGen, rb:Int, ic:Ptr, slow:Int, done:Int) {
		var d = Masm.scratchOp0, o = JitGen.tmp0, sh = Masm.scratchOp2, icr = Masm.scratchOp1, w = JitGen.tmp2;
		var hit = g.newLabel(), protoHit = g.newLabel(), ovfHit = g.newLabel();
		dynFindWay(g, g.regOf(rb, d), ic, slow, hit);
		g.bind(hit);
		g.load32(sh, w, 4); // the way's slot
		g.branch32RI(LT, sh, 0, protoHit);
		g.branch32RI(HS, sh, Val.OBJ_INLINE_N, ovfHit);
		g.loadPtrIndex(d, o, sh, Val.OBJ_INLINE);
		g.jump(done);
		g.bind(ovfHit);
		g.loadPtr(o, o, Val.OBJ_OVERFLOW);
		g.add32Imm(sh, sh, -Val.OBJ_INLINE_N);
		g.loadPtrIndex(d, o, sh, 0);
		g.jump(done);
		g.bind(protoHit);
		var t = Masm.scratchTmp;
		g.loadHelperSlot(t, JitA64.H_CONST_EPOCH_PTR);
		g.load32(sh, t, 0);
		g.branch32RM(NE, sh, icr, Val.PIC_EPOCH, slow);
		g.loadPtr(d, w, 8);
		g.jump(done);
	}

	// The way of the IC ic for the object v by its shape id, to hit with the object's pointer in tmp0,
	// the IC in scratchOp1 and the way in tmp2; else (not an object, a prototype object, no way) to slow
	static function dynFindWay(g:JitGen, v:Int, ic:Ptr, slow:Int, hit:Int) {
		var o = JitGen.tmp0, sh = Masm.scratchOp2, icr = Masm.scratchOp1, n = JitGen.tmp1, w = JitGen.tmp2;
		var loop = g.newLabel();
		g.branchTag(NE, v, 4, slow);
		g.untagKnown(o, v, 4);
		g.load32(sh, o, Val.OBJ_SHAPE_ID);
		g.branch32RI(EQ, sh, 0, slow);
		g.movPtr(icr, ic);
		g.load32(n, icr, Val.PIC_COUNT);
		g.branch32RI(EQ, n, 0, slow);
		g.branch32RI(HI, n, Val.PIC_MAX_WAYS, slow);
		g.add64Imm(w, icr, Val.PIC_WAYS);
		g.bind(loop);
		g.branch32RM(EQ, sh, w, 0, hit);
		g.add64Imm(w, w, Val.PIC_WAY_SIZE);
		g.add32Imm(n, n, -1);
		g.branch32RI(NE, n, 0, loop);
		g.jump(slow);
	}

	// ra's property = rb by the IC's ways as they are when the code runs (an own slot, or an inline slot
	// it adds: the object's shape changes), then to done; else to slow
	static function dynSetProp(g:JitGen, ra:Int, rb:Int, ic:Ptr, slow:Int, done:Int) {
		var o = JitGen.tmp0, sh = Masm.scratchOp2, w = JitGen.tmp2, dst = JitGen.tmp1;
		var hit = g.newLabel(), ovfWrite = g.newLabel(), noShape = g.newLabel();
		dynFindWay(g, g.regOf(ra, Masm.scratchOp0), ic, slow, hit);
		g.bind(hit);
		g.load32(sh, w, 4); // the way's slot
		g.branch32RI(LT, sh, 0, slow);
		g.loadPtr(dst, w, 8); // the shape it moves to, or 0
		var v = g.regOf(rb, Masm.scratchOp1);
		g.branch32RI(HS, sh, Val.OBJ_INLINE_N, ovfWrite);
		g.add64Imm(w, o, Val.OBJ_INLINE);
		g.storePtrIndex(w, sh, v);
		g.branchTestPtr(EQ, dst, noShape);
		g.storePtr(o, Val.OBJ_SHAPE, dst);
		g.load32(sh, dst, Val.SH_ID);
		g.store32(o, Val.OBJ_SHAPE_ID, sh);
		g.bind(noShape);
		g.emitWb(o);
		g.jump(done);
		g.bind(ovfWrite);
		// (an overflow slot only as it is: adding one may need a bigger overflow)
		g.branchTestPtr(NE, dst, slow);
		g.loadPtr(w, o, Val.OBJ_OVERFLOW);
		g.add32Imm(sh, sh, -Val.OBJ_INLINE_N);
		g.storePtrIndex(w, sh, v);
		g.emitWb(o);
		g.jump(done);
	}

	// ra's property = rb (SET_PROP, DEF_PROP) through its IC icIdx
	public static function setProp(g:JitGen, ra:Int, rb:Int, icIdx:Int) {
		var ic = g.p.propIcs.add(icIdx * Val.PIC_SIZE);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		var o = JitGen.tmp0, sh = Masm.scratchOp2, t = JitGen.tmp1;
		var slow = g.newLabel(), done = g.newLabel();
		if (nameKey == Rt.sLength) {
			// arr.length = n shrinking (or keeping) a plain array: its length only
			var ov = g.regOf(ra, Masm.scratchOp0), v = g.regOf(rb, Masm.scratchOp1);
			g.branchTag(NE, ov, 5, slow);
			g.branchInt(false, v, slow);
			g.untagKnown(o, ov, 5);
			g.branch32(HS, o, Val.ARR_KIND, Val.ELEM_U8, slow);
			// (not with slow elements or a read-only length: Rt.arraySetLength)
			g.load32(t, o, Val.ARR_FLAGS);
			g.branchTestMask32(NE, t, Val.ARR_FLAG_SLOW_ELEMS | Val.ARR_FLAG_LEN_RO, slow);
			g.branch32RM(HI, v, o, Val.ARR_LEN, slow); // (unsigned: a negative n too)
			g.store32(o, Val.ARR_LEN, v);
			g.bind(done);
			g.addCold(() -> {
				g.bind(slow);
				setPropCall(g, ra, rb, ic);
				g.jump(done);
			});
			return;
		}
		if (cnt > Val.PIC_MAX_WAYS) {
			setPropCall(g, ra, rb, ic);
			return;
		}
		if (cnt == 0) {
			dynSetProp(g, ra, rb, ic, slow, done);
		} else {
			// Ways: an object's own slot (shape id > 0), or an inline slot it adds (to shape dstSh)
			var ov = g.regOf(ra, Masm.scratchOp0);
			g.branchTag(NE, ov, 4, slow);
			var v = g.regOf(rb, Masm.scratchOp1);
			g.untagKnown(o, ov, 4);
			g.load32(sh, o, Val.OBJ_SHAPE_ID);
			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				var slot = Mem.getI32(ic, off + 4);
				var dstSh = Mem.getPtr(ic, off + 8);
				if (sid <= 0 || slot < 0) continue;
				if (!dstSh.isNull() && slot >= Val.OBJ_INLINE_N) continue;
				// a way to a tracked field (Heap.fieldTypes): store only a value of its type, else the helper
				var ft = (sid & Heap.FT_WAY_BIT) != 0 ? Heap.wayFieldType(sid, slot, dstSh) : Heap.FT_GENERIC;
				if (ft == Heap.FT_NONE) continue;
				var nextWay = g.newLabel();
				g.branch32RI(NE, sh, sid & ~Heap.FT_WAY_BIT, nextWay);
				if (ft == Heap.FT_INT) {
					g.branchInt(false, v, slow);
				} else if (ft > 0) {
					g.branchTag(NE, v, 4, slow);
					g.untagKnown(t, v, 4);
					g.branch32(NE, t, Val.OBJ_SHAPE_ID, ft, slow);
				}
				if (slot < Val.OBJ_INLINE_N) {
					g.storePtr(o, Val.OBJ_INLINE + slot * 8, v);
				} else {
					g.loadPtr(t, o, Val.OBJ_OVERFLOW);
					g.storePtr(t, (slot - Val.OBJ_INLINE_N) * 8, v);
				}
				if (!dstSh.isNull()) {
					g.movPtr(t, dstSh);
					g.storePtr(o, Val.OBJ_SHAPE, t);
					g.store32Imm(o, Val.OBJ_SHAPE_ID, Mem.getI32(dstSh, Val.SH_ID));
				}
				if (!g.isKnownInt(rb)) g.emitWb(o);
				g.jump(done);
				g.bind(nextWay);
			}
			g.jump(slow);
		}
		g.bind(done);
		g.addCold(() -> {
			g.bind(slow);
			if (cnt > 0 && cnt < Val.PIC_MAX_WAYS) {
				var realSlow = g.newLabel();
				dynSetProp(g, ra, rb, ic, realSlow, done);
				g.bind(realSlow);
			}
			setPropCall(g, ra, rb, ic);
			g.jump(done);
		});
	}

	// Element ICs. Registers: the array or object in scratchOp0 (a GET's result too), the key in
	// scratchOp1, a SET's value in scratchOp2, the Arr* (then its data) in tmp0, its kind in tmp1, the
	// index as zextIndex has it in the key's register or tmp2.

	// helperRet = rb[rk] through H_GET_ELEM (its IC eic)
	static function getElemCall(g:JitGen, rb:Int, rk:Int, eic:Ptr) {
		g.loadV(g.argReg(0), rb);
		g.loadV(g.argReg(1), rk);
		g.movPtr(g.argReg(2), eic);
		g.callHelper(JitA64.H_GET_ELEM);
		g.checkExc();
	}

	// ra[rb] = rv through H_SET_ELEM (its IC eic)
	static function setElemCall(g:JitGen, ra:Int, rb:Int, rv:Int, eic:Ptr) {
		g.loadV(g.argReg(0), ra);
		g.loadV(g.argReg(1), rb);
		g.loadV(g.argReg(2), rv);
		g.movPtr(g.argReg(3), eic);
		g.callHelper(JitA64.H_SET_ELEM);
		g.checkExc();
	}

	// The key in IR register rk as an index register (zextIndex's): a known double's int, an int's low
	// half, else to slow. A double in a fresh copy (scratchOp1) is converted out of line: elemIndexCold
	// emits that path (dbl >= 0).
	static function elemIndex(g:JitGen, rk:Int, slow:Int):ElemIndex {
		var k = Masm.scratchOp1, dbl = -1, ok = -1;
		if (g.isKnownF64(rk)) {
			g.convertF64ToInt32Exact(k, g.getKnownF64Reg(rk, Masm.scratchF0, -1), slow);
		} else {
			k = g.regOf(rk, k);
			if (!g.isKnownInt(rk)) {
				g.cmpTint(k);
				if (k == Masm.scratchOp1) {
					dbl = g.newLabel();
					ok = g.newLabel();
					g.branchFlags(LO, dbl);
					g.bind(ok);
				} else {
					g.branchFlags(LO, slow);
				}
			}
		}
		return {i: g.zextIndex(k, JitGen.tmp2), dbl: dbl, ok: ok};
	}

	static function elemIndexCold(g:JitGen, ix:ElemIndex, slow:Int) {
		if (ix.dbl < 0) return;
		g.bind(ix.dbl);
		g.unboxIndex(Masm.scratchOp1, Masm.scratchOp1, slow);
		g.jump(ix.ok);
	}

	// eic's kinds |= 1 << the kind in t (through e, w and scratchTmp; MasmX64's shift moves t into RCX,
	// the key's register, which the index no longer needs there)
	static function recordKind(g:JitGen, eic:Ptr, t:Int, e:Int, w:Int) {
		var s = Masm.scratchTmp;
		g.move32Imm(w, 1);
		g.int32OpReg(SHL, w, w, t);
		g.movPtr(e, eic);
		g.load32(s, e, Val.EIC_KINDS);
		g.int32OpReg(OR, w, w, s);
		g.store32(e, Val.EIC_KINDS, w);
	}

	// The kinds a GET tries, in order: the one kind seen (an int array's next kind, a packed array of
	// values' holey one, too), else holey arrays' first where only those were seen, else ints' first;
	// where none were seen (a cold site, which Tier 2 takes over when hot) ints, doubles and values only
	static function getKinds(kinds:Int):Array<Int> {
		if (kinds == 0) return [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_VAL];
		if (kinds == 1 << Val.ELEM_INT) return [Val.ELEM_INT, Val.ELEM_DBL];
		if (kinds == 1 << Val.ELEM_VAL) return [Val.ELEM_VAL, Val.ELEM_HOLEY];
		for (k in [Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_HOLEY_INT, Val.ELEM_F64, Val.ELEM_I32, Val.ELEM_U8])
			if (kinds == 1 << k) return [k];
		if (kinds == 1 << Val.ELEM_HOLEY) return [Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL, Val.ELEM_VAL, Val.ELEM_DBL, Val.ELEM_INT];
		return [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_F64, Val.ELEM_VAL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_INT];
	}

	// d = element i of the data at p, of kind k; a hole or a NaN's bits to slow (t free)
	static function loadElem(g:JitGen, k:Int, d:Int, p:Int, i:Int, t:Int, slow:Int) {
		switch k {
			case Val.ELEM_INT | Val.ELEM_I32 | Val.ELEM_HOLEY_INT:
				g.load32Index(d, p, i);
				if (k == Val.ELEM_HOLEY_INT) g.branch32RI(EQ, d, Val.HOLE_I32, slow);
				g.boxInt32Zx(d, d);
			case Val.ELEM_U8:
				g.load8Index(d, p, i, 0);
				g.boxInt32Zx(d, d);
			case Val.ELEM_F64:
				// any NaN's bits: the slow way canonicalizes it
				g.loadF64Index(Masm.scratchF0, p, i);
				g.branchNaN(Masm.scratchF0, slow);
				g.boxDouble(d, Masm.scratchF0);
			case Val.ELEM_HOLEY_DBL:
				// a canonical double, or the hole: a NaN pattern above them
				g.loadPtrIndex(d, p, i);
				g.cmpTmin(d);
				g.branchFlags(HS, slow);
			case Val.ELEM_HOLEY:
				// a hole reads the prototype chain
				g.loadPtrIndex(d, p, i);
				g.movePtrImm(t, Val.HOLE());
				g.cmp64(d, t);
				g.branchFlags(EQ, slow);
			default:
				g.loadPtrIndex(d, p, i);
		}
	}

	// ra = rb[rk] through its element IC eicIdx: a string's Latin-1 char where only strings were seen; an
	// array's element by the kinds seen (where none were, recording the kind met); a dictionary object's
	// integer-keyed slot; an object's keyed property
	public static function getElem(g:JitGen, ra:Int, rb:Int, rk:Int, eicIdx:Int) {
		var eic = g.p.elemIcs.add(eicIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var d = Masm.scratchOp0, p = JitGen.tmp0, t = JitGen.tmp1;
		var slow = g.newLabel(), done = g.newLabel();
		var ix:Null<ElemIndex> = null;
		if (kinds == Val.EIC_BIT_STR) {
			var rope = g.newLabel(), back = g.newLabel();
			var x = g.regOf(rb, d);
			g.branchTag(NE, x, 3, slow);
			g.untagKnown(p, x, 3);
			var k = g.regOf(rk, Masm.scratchOp1);
			if (!g.isKnownInt(rk)) {
				g.cmpTint(k);
				g.branchFlags(LO, slow);
			}
			var i = g.zextIndex(k, JitGen.tmp2);
			g.load32(t, p, Val.STR_FLAGS);
			g.branchTestMask32(NE, t, Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE, rope);
			g.bind(back);
			g.branch32RM(HS, i, p, Val.STR_LEN, slow);
			g.load8Index(t, p, i, Val.STR_DATA);
			g.branch32RI(HS, t, 128, slow);
			g.loadHelperSlot(p, JitA64.H_CONST_ASCII1);
			g.loadPtrIndex(d, p, t);
			g.tagPtr(d, d, 3);
			g.addCold(() -> {
				// a rope: its flat copy (made by H_STR_FLAT the first time); UTF-16 the slow way
				var flat = g.newLabel();
				g.bind(rope);
				g.branchTestMask32(NE, t, Val.STR_FLAG_UTF16, slow);
				g.loadPtr(t, p, Val.STR_ROPE_R);
				g.branchTestPtr(EQ, t, flat);
				g.callStub(JitA64.H_STR_FLAT, p);
				g.jump(back);
				g.bind(flat);
				g.loadPtr(p, p, Val.STR_ROPE_L);
				g.jump(back);
			});
		} else if ((kinds & Val.EIC_BIT_OBJ) == 0) {
			var x = g.regOf(rb, d);
			g.branchTag(NE, x, 5, slow);
			ix = elemIndex(g, rk, slow);
			var i = ix.i;
			g.untagKnown(p, x, 5);
			g.branch32RM(HS, i, p, Val.ARR_LEN, slow);
			g.load32(t, p, Val.ARR_KIND);
			g.loadPtr(p, p, Val.ARR_DATA);
			var order = getKinds(kinds);
			if (kinds == 0) {
				// a cold site: the kind met, for Tier 2
				recordKind(g, eic, t, d, Masm.scratchOp2);
			}
			for (n in 0...order.length) {
				var last = n == order.length - 1;
				var next = last ? slow : g.newLabel();
				g.branch32RI(NE, t, order[n], next);
				loadElem(g, order[n], d, p, i, t, slow);
				if (!last) {
					g.jump(done);
					g.bind(next);
				}
			}
		} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
			// a dictionary object (shape id 0, not a prototype) whose integer keys are dense in its overflow
			var x = g.regOf(rb, d);
			g.branchTag(NE, x, 4, slow);
			g.untagKnown(p, x, 4);
			var k = g.regOf(rk, Masm.scratchOp1);
			if (!g.isKnownInt(rk)) {
				g.cmpTint(k);
				g.branchFlags(LO, slow);
			}
			var i = g.zextIndex(k, JitGen.tmp2);
			g.branch32(NE, p, Val.OBJ_SHAPE_ID, 0, slow);
			g.load32(t, p, Val.OBJ_CAP);
			g.branchTestMask32(NE, t, 1 << 30, slow);
			g.cmp32(i, t);
			g.branchFlags(HS, slow);
			g.loadPtr(p, p, Val.OBJ_OVERFLOW);
			loadElem(g, Val.ELEM_HOLEY, d, p, i, t, slow);
		} else {
			g.emitDynKeyedGetElem(rb, rk, eic, slow, done);
		}
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			if (ix != null) elemIndexCold(g, ix, slow);
			g.bind(slow);
			getElemCall(g, rb, rk, eic);
			if (Masm.helperRet != d) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// Element i of the data at p, of a double kind, = the number v (an int converted)
	static function storeElemF64(g:JitGen, p:Int, i:Int, v:Int, kVal:Bool, slow:Int) {
		var f = Masm.scratchF0;
		if (kVal) {
			g.convertInt32ToF64(f, v);
			g.storeF64Index(p, i, f);
			return;
		}
		var isInt = g.newLabel(), stored = g.newLabel();
		g.cmpTint(v);
		g.branchFlags(HS, isInt);
		g.cmpTmin(v);
		g.branchFlags(HS, slow);
		g.storePtrIndex(p, i, v);
		g.jump(stored);
		g.bind(isInt);
		g.convertInt32ToF64(f, v);
		g.storeF64Index(p, i, f);
		g.bind(stored);
	}

	// Element i of the data at p, of an int kind k, = the int v (storing HOLE_I32 into a holey int array
	// the slow way: a transition)
	static function storeElemInt(g:JitGen, k:Int, p:Int, i:Int, v:Int, kVal:Bool, slow:Int) {
		if (!kVal) {
			g.cmpTint(v);
			g.branchFlags(LO, slow);
		}
		if (k == Val.ELEM_U8) {
			g.store8Index(p, i, v);
		} else {
			if (k == Val.ELEM_HOLEY_INT) g.branch32RI(EQ, v, Val.HOLE_I32, slow);
			g.store32Index(p, i, v);
		}
	}

	// ra[rb] = rv through its element IC eicIdx: into an array by the kinds seen (where none were,
	// recording the kind met, and ints, doubles and values only); a dictionary object's integer-keyed
	// slot; an object's keyed property
	public static function setElem(g:JitGen, ra:Int, rb:Int, rv:Int, eicIdx:Int) {
		var eic = g.p.elemIcs.add(eicIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var x0 = Masm.scratchOp0, p = JitGen.tmp0, t = JitGen.tmp1;
		var kVal = g.isKnownInt(rv);
		var slow = g.newLabel(), done = g.newLabel();
		var ix:Null<ElemIndex> = null;
		if ((kinds & Val.EIC_BIT_OBJ) == 0) {
			var x = g.regOf(ra, x0);
			g.branchTag(NE, x, 5, slow);
			ix = elemIndex(g, rb, slow);
			var i = ix.i;
			g.untagKnown(p, x, 5);
			g.branch32RM(HS, i, p, Val.ARR_LEN, slow);
			g.load32(t, p, Val.ARR_KIND);
			g.loadPtr(p, p, Val.ARR_DATA);
			var mono = -1;
			for (k in [Val.ELEM_F64, Val.ELEM_HOLEY_DBL, Val.ELEM_I32, Val.ELEM_U8, Val.ELEM_HOLEY_INT])
				if (kinds == 1 << k) mono = k;
			if (mono >= 0) {
				var v = g.regOf(rv, Masm.scratchOp2);
				g.branch32RI(NE, t, mono, slow);
				if (mono == Val.ELEM_F64 || mono == Val.ELEM_HOLEY_DBL) storeElemF64(g, p, i, v, kVal, slow);
				else storeElemInt(g, mono, p, i, v, kVal, slow);
			} else {
				if (kinds == 0) {
					// a cold site: the kind met, for Tier 2 (x0 is the array's again for the barrier)
					recordKind(g, eic, t, x0, Masm.scratchOp2);
					if (x == x0) x = g.regOf(ra, x0);
				}
				var v = g.regOf(rv, Masm.scratchOp2);
				var order = kinds == 0 ? [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_VAL]
					: kinds == 1 << Val.ELEM_DBL ? [Val.ELEM_DBL, Val.ELEM_INT, Val.ELEM_VAL]
					: kinds == 1 << Val.ELEM_VAL || kinds == 1 << Val.ELEM_HOLEY ? [Val.ELEM_VAL, Val.ELEM_INT, Val.ELEM_DBL]
					: [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_F64, Val.ELEM_VAL];
				for (n in 0...order.length) {
					var k = order[n], last = n == order.length - 1;
					var next = last ? slow : g.newLabel();
					if (k == Val.ELEM_VAL) {
						// a packed or holey array of values: the barrier for the array (unless v is an int)
						var store = g.newLabel();
						g.branch32RI(EQ, t, Val.ELEM_VAL, store);
						g.branch32RI(NE, t, Val.ELEM_HOLEY, next);
						// (not an array with slow elements: Val.ARR_FLAG_SLOW_ELEMS, always ELEM_HOLEY)
						g.untagKnown(t, x, 5);
						g.branchTestBit32(NE, t, Val.ARR_FLAGS, 2, slow);
						g.bind(store);
						g.storePtrIndex(p, i, v);
						if (!kVal) {
							g.untagKnown(p, x, 5);
							g.emitWb(p);
						}
					} else {
						g.branch32RI(NE, t, k, next);
						if (k == Val.ELEM_INT) storeElemInt(g, k, p, i, v, kVal, slow);
						else storeElemF64(g, p, i, v, kVal, slow);
					}
					if (!last) {
						g.jump(done);
						g.bind(next);
					}
				}
			}
		} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
			// a dictionary object (shape id 0, not a prototype) whose integer keys are dense in its overflow
			var x = g.regOf(ra, x0);
			g.branchTag(NE, x, 4, slow);
			g.untagKnown(p, x, 4);
			var k = g.regOf(rb, Masm.scratchOp1);
			if (!g.isKnownInt(rb)) {
				g.cmpTint(k);
				g.branchFlags(LO, slow);
			}
			var i = g.zextIndex(k, JitGen.tmp2);
			g.branch32(NE, p, Val.OBJ_SHAPE_ID, 0, slow);
			g.load32(t, p, Val.OBJ_CAP);
			g.branchTestMask32(NE, t, 1 << 30, slow);
			g.cmp32(i, t);
			g.branchFlags(HS, slow);
			var v = g.regOf(rv, Masm.scratchOp2);
			g.loadPtr(t, p, Val.OBJ_OVERFLOW);
			g.storePtrIndex(t, i, v);
			if (!kVal) g.emitWb(p);
		} else {
			g.emitDynKeyedSetElem(ra, rb, rv, eic, slow, done);
		}
		g.bind(done);
		g.addCold(() -> {
			if (ix != null) elemIndexCold(g, ix, slow);
			g.bind(slow);
			setElemCall(g, ra, rb, rv, eic);
			g.jump(done);
		});
	}

	// ra = helper hid of IR registers r0, r1, r2 (those >= 0) and the int k3 (>= 0) as its first
	// arguments, through checkExc where it may throw (ra < 0: no result kept)
	static function helperCall(g:JitGen, hid:Int, ra:Int, r0:Int, r1:Int, r2:Int, k3:Int, throws:Bool) {
		if (r0 >= 0) g.loadV(g.argReg(0), r0);
		if (r1 >= 0) g.loadV(g.argReg(1), r1);
		if (r2 >= 0) g.loadV(g.argReg(2), r2);
		if (k3 >= 0) g.move32Imm(g.argReg(3), k3);
		g.callHelper(hid);
		if (throws) g.checkExc();
		if (ra >= 0) {
			g.storeV(ra, Masm.helperRet);
			g.setKnownInt(ra, false);
		}
	}

	// Ops that are a runtime helper's call, with at most a little code around it
	public static function helperOp(g:JitGen, op:Int, ra:Int, rb:Int, c:Int) {
		switch op {
			case IrOp.COPY_PROPS: helperCall(g, JitA64.H_COPY_PROPS, -1, ra, rb, -1, -1, false);
			case IrOp.SET_PROTO: helperCall(g, JitA64.H_SET_PROTO, -1, ra, rb, -1, -1, false);
			case IrOp.ITER_CLOSE: helperCall(g, JitA64.H_ITER_CLOSE, -1, ra, -1, -1, -1, true);
			case IrOp.REST_ARGS: helperCall(g, JitA64.H_REST_ARGS, ra, -1, -1, -1, -1, false);
			case IrOp.FOR_IN_START: helperCall(g, JitA64.H_FORIN_ST, ra, rb, -1, -1, -1, false);
			case IrOp.TO_OBJ: helperCall(g, JitA64.H_TO_OBJ, ra, rb, -1, -1, -1, true);
			case IrOp.TO_STR: helperCall(g, c == 1 ? JitA64.H_TO_PROPKEY : JitA64.H_TO_STR, ra, rb, -1, -1, -1, true);
			case IrOp.DEL_ELEM: helperCall(g, JitA64.H_DEL_ELEM, ra, rb, c, -1, -1, true);
			case IrOp.INSTANCEOF: helperCall(g, JitA64.H_INSTOF, ra, rb, c, -1, -1, true);
			case IrOp.IN_OP: helperCall(g, JitA64.H_IN_OP, ra, rb, c, -1, -1, true);
			case IrOp.GET_SUPER_VAL:
				// (the receiver: ra before the op, this)
				helperCall(g, JitA64.H_GET_SUPER_VAL, ra, rb, c, ra, -1, true);
			case IrOp.REGEXP: helperCall(g, JitA64.H_REGEXP, ra, rb, c, -1, -1, true);
			case IrOp.APPEND_ARR: helperCall(g, JitA64.H_APPEND_ARR, c, ra, rb, -1, -1, true);
			case IrOp.DEF_ARR_EL: helperCall(g, JitA64.H_DEF_ELEM, -1, ra, rb, c, -1, true);
			case IrOp.DEF_METHOD_COMP: helperCall(g, JitA64.H_DEF_METH_COMP, -1, ra, rb, c & 0xFFFF, (c >>> 16) & 0xFF, true);
			case IrOp.APPLY_CALL: helperCall(g, JitA64.H_APPLY_CALL, ra, rb, rb + 1, rb + 2, c, true);
			case IrOp.DEF_METHOD:
				// (the name: a string constant)
				g.movPtr(g.argReg(2), Val.asPtr(Mem.getI64(g.p.consts, (c & 0xFFFF) * 8)));
				helperCall(g, JitA64.H_DEF_METH, -1, ra, rb, -1, (c >>> 16) & 0xFF, false);
			case IrOp.THROW:
				g.loadV(g.argReg(0), ra);
				g.callHelper(JitA64.H_THROW);
				g.jump(g.excLabel);
			case IrOp.FOR_OF_START:
				// ra = the iterator; rb, c (its next method's cache, done) undefined
				var d = Masm.scratchOp0;
				helperCall(g, JitA64.H_FOROF_ST, ra, ra, -1, -1, -1, true);
				g.movePtrImm(d, Val.UNDEF());
				g.storeV(rb, d);
				g.storeV(c, d);
				g.setKnownInt(rb, false);
				g.setKnownInt(c, false);
			case IrOp.FOR_IN_NEXT | IrOp.FOR_OF_NEXT:
				// ra = the next value and rb = false, or (the helper's hole: the end) undefined and true
				var d = Masm.scratchOp0, t = Masm.scratchOp1;
				var end = g.newLabel(), next = g.newLabel();
				g.loadV(g.argReg(0), c);
				g.callHelper(op == IrOp.FOR_OF_NEXT ? JitA64.H_FOROF_NX : JitA64.H_FORIN_NX);
				if (op == IrOp.FOR_OF_NEXT) g.checkExc();
				if (Masm.helperRet != d) g.movePtr(d, Masm.helperRet);
				g.movePtrImm(t, Val.HOLE());
				g.cmp64(d, t);
				g.branchFlags(EQ, end);
				g.storeV(ra, d);
				g.movePtrImm(t, Val.FALSE());
				g.storeV(rb, t);
				g.jump(next);
				g.bind(end);
				g.movePtrImm(d, Val.UNDEF());
				g.storeV(ra, d);
				g.movePtrImm(t, Val.TRUE());
				g.storeV(rb, t);
				g.bind(next);
				g.setKnownInt(ra, false);
				g.setKnownInt(rb, false);
			case IrOp.CHECK_CTOR:
				// a class constructor called without new: H_CHECK_CTOR throws
				var bad = g.newLabel(), ok = g.newLabel(), t = JitGen.tmp0; // (MasmX64.branch64Imm: through RAX)
				g.loadHelperSlot(t, JitA64.H_CONST_NEWTARGET_PTR);
				g.branch64Imm(EQ, t, 0, Val.UNDEF(), bad);
				g.bind(ok);
				g.addCold(() -> {
					g.bind(bad);
					g.callHelper(JitA64.H_CHECK_CTOR);
					g.checkExc();
					g.jump(ok);
				});
			case IrOp.CHECK_CTOR_RET:
				// ra = false where rb is an object (the constructor's result), true where undefined (this
				// is), else H_THROW_CTOR_RET throws
				var d = Masm.scratchOp0, isObj = g.newLabel(), bad = g.newLabel(), done = g.newLabel();
				var v = g.regOf(rb, Masm.scratchOp1);
				g.cmpTagOffset(v, 6, 2); // a function, an array, an object: 0..2
				g.branchFlags(LS, isObj);
				g.movePtrImm(d, Val.UNDEF());
				g.cmp64(v, d);
				g.branchFlags(NE, bad);
				g.movePtrImm(d, Val.TRUE());
				g.jump(done);
				g.bind(isObj);
				g.movePtrImm(d, Val.FALSE());
				g.bind(done);
				g.storeV(ra, d);
				g.setKnownInt(ra, false);
				g.addCold(() -> {
					g.bind(bad);
					g.callHelper(JitA64.H_THROW_CTOR_RET);
					g.checkExc();
					g.jump(done);
				});
			case IrOp.GET_SUPER:
				// ra = the prototype of rb, else null: an object's or an array's (none: null); a function's as
				// Rt.fnProtoOf has it (an object or a function; the hole: null; else Function.prototype)
				var d = Masm.scratchOp0, o = JitGen.tmp0, t = JitGen.tmp1;
				var notFn = g.newLabel(), notObj = g.newLabel(), got = g.newLabel(), none = g.newLabel(), done = g.newLabel();
				var v = g.regOf(rb, Masm.scratchOp1);
				g.branchTag(NE, v, 6, notFn);
				g.untagKnown(o, v, 6);
				g.loadPtr(d, o, Val.FN_PROTO);
				g.branchTag(EQ, d, 4, done);
				g.branchTag(EQ, d, 6, done);
				g.movePtrImm(t, Val.HOLE());
				g.cmp64(d, t);
				g.branchFlags(EQ, none);
				g.loadHelperSlot(d, JitA64.H_CONST_FN_PROTO);
				g.jump(done);
				g.bind(notFn);
				g.branchTag(NE, v, 4, notObj);
				g.untagKnown(o, v, 4);
				g.loadPtr(d, o, Val.OBJ_PROTO);
				g.jump(got);
				g.bind(notObj);
				g.branchTag(NE, v, 5, none);
				g.untagKnown(o, v, 5);
				g.loadPtr(d, o, Val.ARR_PROTO);
				g.bind(got);
				g.branchTestPtr(NE, d, done);
				g.bind(none);
				g.movePtrImm(d, Val.NULL());
				g.bind(done);
				g.storeV(ra, d);
				g.setKnownInt(ra, false);
			case IrOp.SET_HOME_OBJ:
				// a method's home object (rb: the method) = ra, and the barrier for the method
				var skip = g.newLabel(), f = JitGen.tmp0, v = Masm.scratchOp0;
				var fv = g.regOf(rb, Masm.scratchOp1);
				g.branchTag(NE, fv, 6, skip);
				g.untagKnown(f, fv, 6);
				g.storePtr(f, Val.FN_HOME, g.regOf(ra, v));
				g.emitWb(f);
				g.bind(skip);
			default:
				throw 'JitLower.helperOp: op $op';
		}
	}

	// The builtin a cold method call (its IC saw no callee) speculates on, from the GET_PROP of fnReg
	// within the 8 ops before pc (0: none); each processor inlines those it can, else calls
	static function speculatedBuiltin(g:JitGen, pc:Int, fnReg:Int, nargs:Int):Int {
		var scan = pc - 1, lim = pc > 8 ? pc - 8 : 0;
		while (scan >= lim) {
			var w = Mem.getI32(g.p.ins, scan * 8);
			if ((w & 0xFF) == IrOp.GET_PROP && ((w >>> 8) & 0xFFF) == fnReg) {
				var picIdx = Mem.getI32(g.p.ins, scan * 8 + 4);
				var name = Mem.getPtr(g.p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_NAME);
				if (name == Rt.sPush && nargs == 1) return Rt.B_ARR_PUSH;
				if (name == Rt.sPop && nargs == 0) return Rt.B_ARR_POP;
				if (name == Rt.sCharCodeAt && nargs == 1) return Rt.B_STR_CHARCODEAT;
				if (name == Rt.sCharAt && nargs == 1) return Rt.B_STR_CHARAT;
				if (name == Rt.sIsArray && nargs == 1) return Rt.B_ARR_ISARRAY;
				if (name == Rt.sSubstring && nargs == 1) return Rt.B_STR_SUBSTRING;
				if (name == Rt.sImul && nargs == 2) return Rt.B_MATH_IMUL;
				return switch Heap.toHx(name) {
					case "floor" if (nargs == 1): Rt.B_MATH_FLOOR;
					case "ceil" if (nargs == 1): Rt.B_MATH_CEIL;
					case "round" if (nargs == 1): Rt.B_MATH_ROUND;
					case "trunc" if (nargs == 1): Rt.B_MATH_TRUNC;
					case "sqrt" if (nargs == 1): Rt.B_MATH_SQRT;
					case "abs" if (nargs == 1): Rt.B_MATH_ABS;
					case "sin" if (nargs == 1): Rt.B_MATH_SIN;
					case "cos" if (nargs == 1): Rt.B_MATH_COS;
					case "min" if (nargs == 2): Rt.B_MATH_MIN;
					case "max" if (nargs == 2): Rt.B_MATH_MAX;
					case "pow" if (nargs == 2): Rt.B_MATH_POW;
					case _: 0;
				}
			}
			scan--;
		}
		return 0;
	}

	// to slow unless IR register fnReg is still the builtin bid (through scratchOp2)
	static function guardBuiltin(g:JitGen, bid:Int, fnReg:Int, slow:Int) {
		var p = Masm.scratchOp2;
		var f = g.regOf(fnReg, p);
		g.branchTag(NE, f, 6, slow);
		g.untagKnown(p, f, 6);
		g.branch32(NE, p, Val.FN_PROTO_ID, -(bid + 1), slow);
	}

	// ra = the builtin bid called (see call) on its arguments at argBase: inlined where it is one this
	// file knows: Math's, methodBuiltin's; false for any other
	static function builtin(g:JitGen, bid:Int, ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, cic:Ptr):Bool {
		if (mathBuiltin(g, bid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return true;
		if (methodArity(bid, false) != nargs || !(isMethod || bid == Rt.B_ARR_ISARRAY)) return false;
		var slow = g.newLabel(), done = g.newLabel();
		guardBuiltin(g, bid, fnReg, slow);
		methodBuiltin(g, bid, ra, rb, argBase, false, false, slow, done);
		g.addCold(() -> {
			g.bind(slow);
			g.callSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			g.jump(done);
		});
		return true;
	}

	// Math's imul, floor, ceil, trunc, round, sqrt, abs, min, max (ints as ints where the result is
	// one), sin, cos, pow (libm's, by helpers); the callee guarded, anything else through the call
	static function mathBuiltin(g:JitGen, bid:Int, ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, cic:Ptr):Bool {
		var arity = switch bid {
			case Rt.B_MATH_IMUL | Rt.B_MATH_MIN | Rt.B_MATH_MAX | Rt.B_MATH_POW: 2;
			case Rt.B_MATH_FLOOR | Rt.B_MATH_CEIL | Rt.B_MATH_TRUNC | Rt.B_MATH_ROUND | Rt.B_MATH_SQRT | Rt.B_MATH_ABS
				| Rt.B_MATH_SIN | Rt.B_MATH_COS: 1;
			default: -1;
		}
		if (nargs != arity) return false;
		var d = Masm.scratchOp0, f0 = Masm.scratchF0, f1 = Masm.scratchF1;
		var slow = g.newLabel(), done = g.newLabel();
		guardBuiltin(g, bid, fnReg, slow);
		switch bid {
			case Rt.B_MATH_IMUL:
				// (ToInt32 of a double below 2^52 inline)
				int32Of(g, d, argBase, g.isKnownInt(argBase), slow);
				int32Of(g, Masm.scratchOp2, argBase + 1, g.isKnownInt(argBase + 1), slow);
				g.int32OpReg(MUL, d, d, Masm.scratchOp2);
				g.boxInt32Zx(d, d);

			case Rt.B_MATH_FLOOR | Rt.B_MATH_CEIL | Rt.B_MATH_TRUNC:
				// an int as it is; a double rounded, an int if it is one (-0 is not: to slow)
				g.loadV(d, argBase);
				if (!g.isKnownInt(argBase)) {
					var fx = f0;
					if (g.isKnownF64(argBase)) {
						fx = g.getKnownF64Reg(argBase, f0, -1);
					} else {
						g.branchInt(true, d, done);
						g.branchDouble(false, d, slow);
						g.move64ToF64(f0, d);
					}
					if (bid == Rt.B_MATH_FLOOR) g.floorF64(f0, fx) else if (bid == Rt.B_MATH_CEIL) g.ceilF64(f0, fx) else g.truncF64(f0, fx);
					toInt32Result(g, d, f0, -1, slow);
				}

			case Rt.B_MATH_ROUND:
				// t = floor(x), + 1 if x - t >= 0.5 (x + 0.5 would round); -0 when x < 0 rounds to 0
				g.loadV(d, argBase);
				if (!g.isKnownInt(argBase)) {
					if (!g.isKnownF64(argBase)) {
						g.branchInt(true, d, done);
						g.branchDouble(false, d, slow);
					}
					var noInc = g.newLabel(), t = Masm.scratchOp2;
					g.move64ToF64(f1, d);
					g.floorF64(f0, f1);
					g.f64OpReg(FSUB, f1, f1, f0);
					// (x - t is +0 to below 1, or NaN: as bits, ordered as the numbers)
					g.boxDouble(t, f1);
					g.branchPtrImm(LO, t, Val.ofDbl(0.5), noInc);
					g.moveF64Imm(f1, Val.ofDbl(1.0));
					g.f64OpReg(FADD, f0, f0, f1);
					g.bind(noInc);
					toInt32Result(g, d, f0, d, slow);
				}

			case Rt.B_MATH_SQRT:
				var fx = numberOf(g, argBase, f0, d, -1, slow);
				g.sqrtF64(f0, fx);
				g.boxDouble(d, f0);

			case Rt.B_MATH_ABS:
				if (g.isKnownF64(argBase)) {
					g.absF64(f0, g.getKnownF64Reg(argBase, f0, -1));
					g.boxDouble(d, f0);
				} else {
					// (INT_MIN's is a double)
					var dbl = g.newLabel(), neg = g.newLabel();
					g.loadV(d, argBase);
					g.branchInt(false, d, dbl);
					g.branchNeg32(d, neg);
					g.jump(done);
					g.bind(neg);
					g.neg32Ovf(d, d, slow);
					g.boxInt32Zx(d, d);
					g.jump(done);
					g.bind(dbl);
					g.branchDouble(false, d, slow);
					g.move64ToF64(f0, d);
					g.absF64(f0, f0);
					g.boxDouble(d, f0);
				}

			case Rt.B_MATH_MIN | Rt.B_MATH_MAX:
				// two ints compared as ints; else as doubles (a NaN wins, -0 is below +0)
				var isMax = bid == Rt.B_MATH_MAX, dbl = g.newLabel(), y = Masm.scratchOp1;
				g.loadV(d, argBase);
				g.loadV(y, argBase + 1);
				if (!g.isKnownInt(argBase)) g.branchInt(false, d, dbl);
				if (!g.isKnownInt(argBase + 1)) g.branchInt(false, y, dbl);
				g.minMax32(isMax, d, d, y);
				g.boxInt32Zx(d, d);
				g.jump(done);
				g.bind(dbl);
				g.unboxNumber(f0, d, slow);
				g.unboxNumber(f1, y, slow);
				g.minMaxF64(isMax, f0, f0, f1);
				g.boxDouble(d, f0);

			case Rt.B_MATH_SIN | Rt.B_MATH_COS:
				var x = g.argReg(0), isNum = g.newLabel();
				g.loadV(x, argBase);
				g.branchInt(true, x, isNum);
				g.branchDouble(false, x, slow);
				g.bind(isNum);
				g.callHelper(bid == Rt.B_MATH_SIN ? JitA64.H_MATH_SIN : JitA64.H_MATH_COS);
				if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);

			case Rt.B_MATH_POW:
				var fx = numberOf(g, argBase, f0, d, -1, slow);
				var fy = numberOf(g, argBase + 1, f1, Masm.scratchOp1, fx, slow);
				g.callHelperF64(JitA64.H_POW_F64, fx, fy);
				boxNumber(g, d, f0);
		}
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			g.callSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
		return true;
	}

	// d = the double fd (rounded already) as an int, where it is an int32 and not -0 (zero with the
	// sign bit of fd, or of the value neg if it is not -1), else to slow (through scratchOp1, scratchOp2)
	static function toInt32Result(g:JitGen, d:Int, fd:Int, neg:Int, slow:Int) {
		var i = Masm.scratchOp1, ok = g.newLabel();
		g.convertF64ToInt32Exact(i, fd, slow);
		g.branchTest32R(NE, i, ok);
		if (neg < 0) {
			neg = Masm.scratchOp2;
			g.boxDouble(neg, fd);
		}
		g.branchNeg64(neg, slow);
		g.bind(ok);
		g.boxInt32Zx(d, i);
	}

	// The argument count of a builtin methodBuiltin inlines, else -1 (fused: those it fuses with a GET_PROP)
	static function methodArity(bid:Int, fused:Bool):Int {
		if (fused && (bid == Rt.B_NUM_TOSTRING || bid == Rt.B_RX_EXEC || bid == Rt.B_STR_REPLACE)) return -1;
		return switch bid {
			case Rt.B_ARR_POP: 0;
			case Rt.B_ARR_PUSH | Rt.B_STR_CHARCODEAT | Rt.B_STR_CHARAT | Rt.B_ARR_ISARRAY | Rt.B_STR_SUBSTRING
				| Rt.B_NUM_TOSTRING | Rt.B_RX_EXEC: 1;
			case Rt.B_STR_REPLACE: 2;
			default: -1;
		}
	}

	// ra = the builtin bid called on rb (Array.isArray: on argBase), inline, then to done (if dead, ra is not kept: the
	// call's result is overwritten unread); slow for anything else. fused: the callee came from a
	// GET_PROP checked by the epoch alone, so Array.isArray checks its receiver is Array.
	// Registers: the value in scratchOp0, an array's or a string's pointer in tmp0.
	static function methodBuiltin(g:JitGen, bid:Int, ra:Int, rb:Int, argBase:Int, fused:Bool, dead:Bool, slow:Int, done:Int) {
		var d = Masm.scratchOp0, p = JitGen.tmp0, t = JitGen.tmp1;
		switch bid {
			case Rt.B_ARR_PUSH:
				// in place where there is room and the value suits the kind (an int array's first push of
				// anything else makes it a double or value one, of half the capacity); else H_ARR_PUSH for
				// a plain array, the call for any other
				var kVal = g.isKnownInt(argBase), len = Masm.scratchOp2, data = JitGen.tmp2;
				var grow = g.newLabel(), bump = g.newLabel(), notVal = g.newLabel(), notInt = g.newLabel();
				var notDbl = g.newLabel(), isVal = g.newLabel(), trans = g.newLabel();
				var x = g.regOf(rb, d);
				var v = g.regOf(argBase, Masm.scratchOp1);
				g.branchTag(NE, x, 5, slow);
				g.untagKnown(p, x, 5);
				arrPlain(g, p, slow);
				g.load32(len, p, Val.ARR_LEN);
				g.branch32RM(HS, len, p, Val.ARR_CAP, grow);
				g.load32(t, p, Val.ARR_KIND);
				g.loadPtr(data, p, Val.ARR_DATA);
				g.branch32RI(NE, t, Val.ELEM_VAL, notVal);
				g.bind(isVal);
				g.storePtrIndex(data, len, v);
				if (!kVal) g.emitWb(p);
				g.jump(bump);
				g.bind(notVal);
				g.branch32RI(NE, t, Val.ELEM_INT, notInt);
				if (!kVal) g.branchInt(false, v, trans);
				g.store32Index(data, len, v);
				g.jump(bump);
				g.bind(notInt);
				g.branch32RI(NE, t, Val.ELEM_DBL, notDbl);
				if (kVal) g.convertInt32ToF64(Masm.scratchF0, v) else g.unboxNumber(Masm.scratchF0, v, grow);
				g.storeF64Index(data, len, Masm.scratchF0);
				g.bind(bump);
				g.add32Imm(len, len, 1);
				g.store32(p, Val.ARR_LEN, len);
				if (!dead) g.boxInt32Zx(d, len);
				g.addCold(() -> {
					g.bind(notDbl);
					g.branch32RI(EQ, t, Val.ELEM_HOLEY, isVal);
					g.jump(grow);
					if (!kVal) {
						g.bind(trans);
						g.branchTest32R(NE, len, grow);
						g.load32(t, p, Val.ARR_CAP);
						g.branch32RI(LO, t, 2, grow);
						g.int32OpImm(SHR, t, t, 1);
						g.store32(p, Val.ARR_CAP, t);
						var isDbl = g.newLabel(), set = g.newLabel();
						g.branchDouble(true, v, isDbl);
						g.store32Imm(p, Val.ARR_KIND, Val.ELEM_VAL);
						g.jump(set);
						g.bind(isDbl);
						g.store32Imm(p, Val.ARR_KIND, Val.ELEM_DBL);
						g.bind(set);
						g.storePtr(data, 0, v);
						g.emitWb(p);
						g.jump(bump);
					}
					// (H_ARR_PUSH for one on Array.prototype)
					g.bind(grow);
					g.loadPtr(t, p, Val.ARR_PROTO);
					g.loadHelperSlot(data, JitA64.H_CONST_ARR_PROTO);
					g.cmp64(t, data);
					g.branchFlags(NE, slow);
					g.loadV(g.argReg(0), rb);
					g.loadV(g.argReg(1), argBase);
					g.callHelper(JitA64.H_ARR_PUSH);
					if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
					g.jump(done);
				});

			case Rt.B_ARR_POP:
				// an int, double or value array's last element (empty: the call, for undefined)
				var len = Masm.scratchOp2, data = JitGen.tmp2, notVal = g.newLabel(), notInt = g.newLabel();
				var x = g.regOf(rb, d);
				g.branchTag(NE, x, 5, slow);
				g.untagKnown(p, x, 5);
				arrPlain(g, p, slow);
				g.load32(len, p, Val.ARR_LEN);
				g.branchTest32R(EQ, len, slow);
				g.add32Imm(len, len, -1);
				g.load32(t, p, Val.ARR_KIND);
				g.loadPtr(data, p, Val.ARR_DATA);
				g.branch32RI(NE, t, Val.ELEM_VAL, notVal);
				g.store32(p, Val.ARR_LEN, len);
				if (!dead) g.loadPtrIndex(d, data, len);
				g.jump(done);
				g.bind(notVal);
				g.branch32RI(NE, t, Val.ELEM_INT, notInt);
				g.store32(p, Val.ARR_LEN, len);
				if (!dead) {
					g.load32Index(d, data, len);
					g.boxInt32Zx(d, d);
				}
				g.jump(done);
				g.bind(notInt);
				g.branch32RI(NE, t, Val.ELEM_DBL, slow);
				g.store32(p, Val.ARR_LEN, len);
				if (!dead) g.loadPtrIndex(d, data, len);

			case Rt.B_STR_CHARCODEAT | Rt.B_STR_CHARAT:
				var x = g.regOf(rb, d);
				strByte(g, x, argBase, t, slow);
				if (bid == Rt.B_STR_CHARCODEAT) {
					g.boxInt32Zx(d, t);
				} else {
					g.branch32RI(HS, t, 128, slow);
					asciiChar(g, d, t);
				}

			case Rt.B_ARR_ISARRAY:
				// an array not typed; a proxy the call's way; anything else false
				var notArr = g.newLabel(), no = g.newLabel();
				if (fused) {
					var f = g.regOf(rb, d);
					g.branchTag(NE, f, 6, slow);
					g.untagKnown(p, f, 6);
					g.branch32(NE, p, Val.FN_PROTO_ID, -(Rt.B_ARR_CTOR + 1), slow);
				}
				var x = g.regOf(argBase, Masm.scratchOp1);
				g.branchTag(NE, x, 5, notArr);
				g.untagKnown(p, x, 5);
				g.branch32(HS, p, Val.ARR_KIND, Val.ELEM_U8, no);
				g.movePtrImm(d, Val.TRUE());
				g.jump(done);
				g.bind(notArr);
				g.branchTag(NE, x, 4, no);
				g.untagKnown(p, x, 4);
				g.branchTestBit32(NE, p, -2, 0, slow);
				g.bind(no);
				g.movePtrImm(d, Val.FALSE());

			case Rt.B_STR_SUBSTRING:
				// s.substring(0) is s
				g.loadV(d, rb);
				g.branchTag(NE, d, 3, slow);
				var k = g.regOf(argBase, Masm.scratchOp1);
				g.cmpTint(k);
				g.branchFlags(NE, slow);

			case Rt.B_NUM_TOSTRING:
				// n.toString(16) of an int n from 0 to 15: its digit
				var r = g.regOf(argBase, Masm.scratchOp2), t = JitGen.tmp1, digit = g.newLabel();
				g.loadV(d, rb);
				g.branchInt(false, d, slow);
				g.branchInt(false, r, slow);
				g.branch32RI(NE, r, 16, slow);
				g.branch32RI(HI, d, 15, slow);
				g.int32OpImm(ADD, t, d, "0".code);
				g.branch32RI(LO, d, 10, digit);
				g.int32OpImm(ADD, t, d, "a".code - 10);
				g.bind(digit);
				asciiChar(g, d, t);

			case Rt.B_RX_EXEC | Rt.B_STR_REPLACE:
				// (the helpers check their receiver and arguments)
				g.loadV(g.argReg(0), rb);
				g.loadV(g.argReg(1), argBase);
				if (bid == Rt.B_STR_REPLACE) g.loadV(g.argReg(2), argBase + 1);
				g.callHelper(bid == Rt.B_RX_EXEC ? JitA64.H_RX_EXEC : JitA64.H_STR_REPLACE);
				g.checkExc();
				if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
		}
		g.bind(done);
		if (!dead) g.storeV(ra, d);
		g.setKnownInt(ra, false);
	}

	// to slow unless the array at p has ARR_FLAGS 0: no own properties (a push or pop of its own), not
	// typed, no slow elements (Val.ARR_FLAG_SLOW_ELEMS: frozen, sealed, ...)
	static inline function arrPlain(g:JitGen, p:Int, slow:Int) g.branch32(NE, p, Val.ARR_FLAGS, 0, slow);

	// t = the byte at the index IR register k holds in the string value x, a flat Latin-1 one (a rope's
	// flat copy, made by H_STR_FLAT the first time), its pointer in tmp0; anything else (not a string,
	// not an int index in range, UTF-16) to slow (through tmp2)
	static function strByte(g:JitGen, x:Int, k:Int, t:Int, slow:Int) {
		var p = JitGen.tmp0, rope = g.newLabel(), back = g.newLabel();
		g.branchTag(NE, x, 3, slow);
		g.untagKnown(p, x, 3);
		var kv = g.regOf(k, Masm.scratchOp1);
		if (!g.isKnownInt(k)) {
			g.cmpTint(kv);
			g.branchFlags(LO, slow);
		}
		var i = g.zextIndex(kv, JitGen.tmp2);
		g.load32(t, p, Val.STR_FLAGS);
		g.branchTestMask32(NE, t, Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE, rope);
		g.bind(back);
		g.branch32RM(HS, i, p, Val.STR_LEN, slow);
		g.load8Index(t, p, i, Val.STR_DATA);
		g.addCold(() -> {
			var flat = g.newLabel();
			g.bind(rope);
			g.branchTestMask32(NE, t, Val.STR_FLAG_UTF16, slow);
			g.loadPtr(t, p, Val.STR_ROPE_R);
			g.branchTestPtr(EQ, t, flat);
			g.callStub(JitA64.H_STR_FLAT, p);
			g.jump(back);
			g.bind(flat);
			g.loadPtr(p, p, Val.STR_ROPE_L);
			g.jump(back);
		});
	}

	// d = the one-character string of the ASCII code t (below 128; through tmp0)
	static function asciiChar(g:JitGen, d:Int, t:Int) {
		g.loadHelperSlot(JitGen.tmp0, JitA64.H_CONST_ASCII1);
		g.loadPtrIndex(d, JitGen.tmp0, t);
		g.tagPtr(d, d, 3);
	}

	// ra = a CALL_METHOD of a builtin method bid fused with the GET_PROP (its IC picIdx) of rb + 1
	// before it (pc: the call), inline while no prototype has changed (Heap.protoEpoch); else the
	// GET_PROP and the call as they would have been
	static function fusedBuiltin(g:JitGen, pc:Int, bid:Int, picIdx:Int, ra:Int, rb:Int, argBase:Int, nargs:Int, cic:Ptr):Bool {
		if (methodArity(bid, true) != nargs) return false;
		var pic = g.p.propIcs.add(picIdx * Val.PIC_SIZE);
		var slow = g.newLabel(), done = g.newLabel();
		checkEpoch(g, Heap.protoEpoch, slow);
		methodBuiltin(g, bid, ra, rb, argBase, true, g.isDeadDst(pc), slow, done);
		g.addCold(() -> {
			g.bind(slow);
			var call = g.newLabel();
			if (bid == Rt.B_ARR_PUSH || bid == Rt.B_ARR_POP) {
				// (an object's own push or pop by the IC's ways, called as any function would be)
				var propSlow = g.newLabel(), got = g.newLabel();
				dynGetProp(g, rb, pic, propSlow, got);
				g.bind(propSlow);
				getPropCall(g, rb, pic);
				g.bind(got);
				g.storeV(rb + 1, Masm.helperRet);
				polyCall(g, rb, rb + 1, argBase, nargs, true, call, done);
			} else {
				getPropCall(g, rb, pic);
				g.storeV(rb + 1, Masm.helperRet);
			}
			g.bind(call);
			g.callSlow(rb, rb + 1, argBase, nargs, true, cic);
			g.jump(done);
		});
		return true;
	}

	// ra = a call of rb (CALL_METHOD: of rb + 1 with rb as this) with nargs arguments after it, through
	// its call IC cicIdx: a builtin inlined (fused with the GET_PROP before it, seen by the IC, or
	// speculated on at a cold method call); a direct call of the one JS function the IC saw, into a
	// frame on the native stack; any compiled JS function's (up to 6 arguments); else H_CALL / H_CALL_METH
	public static function call(g:JitGen, pc:Int, ra:Int, rb:Int, nargs:Int, cicIdx:Int, isMethod:Bool) {
		var cic = g.p.callIcs.add(cicIdx * Val.CIC_SIZE);
		var targetPid = Mem.getI32(cic, Val.CIC_PID);
		var fnReg = isMethod ? rb + 1 : rb;
		var argBase = fnReg + 1;
		if (isMethod && g.fusedCallBid.exists(pc)) {
			if (fusedBuiltin(g, pc, g.fusedCallBid.get(pc), g.fusedCallPic.get(pc), ra, rb, argBase, nargs, cic)) return;
		}
		g.forgetProtoEpoch();
		if (targetPid <= -3 && builtin(g, -(targetPid + 1), ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
		if (targetPid == -1 && isMethod) {
			var bid = speculatedBuiltin(g, pc, fnReg, nargs);
			if (bid > 0 && builtin(g, bid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
		}
		var slow = g.newLabel(), done = g.newLabel();
		var direct = false;
		var cp = targetPid >= 0 && targetPid < Ir.protos.length ? Ir.protos[targetPid] : null;
		if (cp != null && (JitA64.isEligible(cp) || (cp.virtualArgs && nargs <= 8)) && cp.numRegs <= JitGen.maxCallRegs
			&& !cp.needsNewTarget && !cp.hasCheckCtor && !cp.isClassCtor) {
			// (compiled now if it is not yet: a recursive call finds its entry when it runs)
			direct = true;
			var entry = Mem.getPtr(cp.meta, Val.FM_ENTRY);
			if (entry.isNull() && cp.id != g.p.id && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 0) entry = JitGen.compileFn(cp);
			var f = JitGen.callFnReg, t = JitGen.callTmp;
			var fv = g.regOf(fnReg, f);
			g.branchTag(NE, fv, 6, slow);
			g.untagKnown(f, fv, 6);
			g.branch32(NE, f, Val.FN_PROTO_ID, targetPid, slow);
			if (entry.isNull()) {
				var e = Masm.scratchTmp;
				g.loadPtr(e, f, Val.FN_META);
				g.loadPtr(e, e, Val.FM_ENTRY);
				g.branchTestPtr(EQ, e, slow);
			}
			// the callee's registers: its arguments, undefined up to its locals, its virtual arguments, this
			var bytes = (cp.numRegs * 8 + 15) & ~15;
			g.callFrameEnter(bytes);
			var copyN = nargs < cp.argCount ? nargs : cp.argCount;
			for (i in 0...copyN) {
				g.loadV(t, argBase + i);
				g.storeCallFrame(i, t);
			}
			if (copyN < cp.localCount) {
				g.movePtrImm(t, Val.UNDEF());
				for (i in copyN...cp.localCount) g.storeCallFrame(i, t);
			}
			if (cp.virtualArgs) {
				for (i in 0...nargs) {
					g.loadV(t, argBase + i);
					g.storeCallFrame(cp.vaBaseReg + i, t);
				}
				g.movePtrImm(t, Val.ofInt(nargs));
				g.storeCallFrame(cp.vaLenReg, t);
			}
			if (isMethod) g.loadV(t, rb) else g.movePtrImm(t, Val.UNDEF());
			g.storeCallFrame(cp.thisReg, t);
			// (the entry FM_ENTRY has when the call runs: Tier 2's, once it replaces this one)
			g.callJs(f);
			g.callFrameLeave(bytes);
			g.checkExc();
			g.afterJsCall();
		} else if (nargs <= 6) {
			polyCall(g, rb, fnReg, argBase, nargs, isMethod, slow, done);
		} else {
			g.callSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			g.storeV(ra, Masm.helperRet);
			g.setKnownInt(ra, false);
			return;
		}
		g.bind(done);
		g.storeV(ra, Masm.helperRet);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			if (direct && nargs <= 6) {
				var call = g.newLabel();
				polyCall(g, rb, fnReg, argBase, nargs, isMethod, call, done);
				g.bind(call);
			}
			g.callSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			g.jump(done);
		});
	}

	// ra = a new object of inlineN (2, 8, else 4) inline slots of their root shape, its prototype
	// Object.prototype: bump-allocated from the young generation, else by H_NEW_OBJ_N
	public static function newObj(g:JitGen, ra:Int, inlineN:Int) {
		var inlN = inlineN == 2 || inlineN == 8 ? inlineN : 4;
		var size = Val.objAllocSize(inlN), o = Val.GC_HDR;
		var rsh = inlN == 2 ? Heap.rootShape2 : (inlN == 8 ? Heap.rootShape8 : Heap.rootShape);
		var d = Masm.scratchOp0, t = Masm.scratchOp1, p = JitGen.tmp1, ctl = JitGen.tmp2;
		var slow = g.newLabel(), done = g.newLabel();
		g.loadHelperSlot(ctl, JitA64.H_CONST_HEAP_CTL);
		g.bumpAlloc(p, ctl, size, t, slow);
		g.movePtrImm(t, (size : I64) | ((Val.GC_OBJ : I64) << 32));
		g.storePtr(p, 0, t);
		g.store64Imm(p, o + Val.OBJ_SHAPE_ID, Mem.getI32(rsh, Val.SH_ID)); // and OBJ_CAP 0
		g.movePtrImm(t, rsh.toI64());
		g.storePtrPair(p, o + Val.OBJ_SHAPE, t, -1); // and OBJ_OVERFLOW null
		g.loadHelperSlot(t, JitA64.H_CONST_OBJ_PROTO);
		g.storePtr(p, o + Val.OBJ_PROTO, t);
		g.add64Imm(d, p, o);
		g.tagPtr(d, d, 4);
		g.bind(done);
		g.storeV(ra, d);
		g.setKnownInt(ra, false);
		g.addCold(() -> {
			g.bind(slow);
			g.loadHelperSlot(g.argReg(0), JitA64.H_CONST_OBJ_PROTO);
			g.move32Imm(g.argReg(1), inlN);
			g.callHelper(JitA64.H_NEW_OBJ_N);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// d (scratchOp0) = a new object of the prototype proto (scratchOp2) and its root shape (OBJ_OVERFLOW
	// of a prototype object, shape id 0), bump-allocated from the young generation; else (no such
	// prototype object, or no room) by H_NEW_OBJ (through tmp0-2)
	static function objFromProto(g:JitGen, proto:Int) {
		var d = Masm.scratchOp0, sh = JitGen.tmp0, p = JitGen.tmp1, ctl = JitGen.tmp2, o = Val.GC_HDR;
		var full = g.newLabel(), done = g.newLabel();
		g.untagChecked(sh, proto, 4, full);
		g.branchTest32(NE, sh, Val.OBJ_SHAPE_ID, full);
		g.loadPtr(sh, sh, Val.OBJ_OVERFLOW);
		g.branchTestPtr(EQ, sh, full);
		g.loadHelperSlot(ctl, JitA64.H_CONST_HEAP_CTL);
		g.bumpAllocLoad(p, ctl, sh, Val.SH_ALLOC_SZ, full);
		g.addPtrConst(ctl, ctl, (Val.GC_OBJ : I64) << 32);
		g.storePtr(p, 0, ctl);
		g.load32(ctl, sh, Val.SH_ID);
		g.storePtr(p, o + Val.OBJ_SHAPE_ID, ctl); // and OBJ_CAP 0
		g.storePtrPair(p, o + Val.OBJ_SHAPE, sh, -1);
		g.storePtr(p, o + Val.OBJ_PROTO, proto);
		g.add64Imm(d, p, o);
		g.tagPtr(d, d, 4);
		g.bind(done);
		g.addCold(() -> {
			g.bind(full);
			g.movePtr(g.argReg(0), proto);
			g.callHelper(JitA64.H_NEW_OBJ);
			if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
			g.jump(done);
		});
	}

	// scratchOp2 = the prototype `new` with the new target nt (IR register) gives its object: the
	// function's FN_CTOR_PROTO; not a function, or no such object made yet, to slow (through tmp0)
	static function ctorProtoOf(g:JitGen, nt:Int, slow:Int) {
		var proto = Masm.scratchOp2;
		var v = g.regOf(nt, Masm.scratchOp1);
		g.branchTag(NE, v, 6, slow);
		g.untagKnown(JitGen.tmp0, v, 6);
		g.loadPtr(proto, JitGen.tmp0, Val.FN_CTOR_PROTO);
		g.branchTestPtr(EQ, proto, slow);
		g.branchPtrImm(EQ, proto, Val.NULL(), slow);
	}

	// The new target of the call about to be made: nt (IR register), the one before kept by keep(the
	// register it is in) (through scratchTmp, callTmp)
	static function pushNewTarget(g:JitGen, nt:Int, keep:Int -> Void) {
		var p = Masm.scratchTmp, t = JitGen.callTmp;
		g.loadHelperSlot(p, JitA64.H_CONST_NEWTARGET_PTR);
		g.loadPtr(t, p, 0);
		keep(t);
		g.loadV(t, nt);
		g.storePtr(p, 0, t);
	}

	// After the call: the new target back, and helperRet what `new` gives: the value the constructor
	// returned if it is an object (a function, an array, an object), else the object made; then to done
	// (load(d, k): d = the object made (k 0) or the new target before (1); the frame left by leave;
	// through scratchTmp, callTmp)
	static function newResult(g:JitGen, load:(Int, Int) -> Void, leave:Void -> Void, done:Int) {
		var p = Masm.scratchTmp, t = JitGen.callTmp, r = Masm.helperRet;
		g.loadHelperSlot(p, JitA64.H_CONST_NEWTARGET_PTR);
		load(t, 1);
		g.storePtr(p, 0, t);
		load(t, 0);
		leave();
		g.checkExc();
		g.afterJsCall();
		g.cmpTagOffset(r, 0x10000 - Val.T_FN, Val.T_OBJ - Val.T_FN);
		g.branchFlags(LS, done);
		g.movePtr(r, t);
		g.jump(done);
	}

	// ra = new rb(nargs arguments after the new target rb + 1), through its call IC cicIdx: the one
	// constructor the IC saw called directly, its object allocated inline (a derived class's: none, it
	// comes from super()); any compiled constructor but a derived class's (up to 6 arguments); else
	// H_CALL_NEW. The object made and the new target the call replaced are kept across it where the
	// arch keeps them (storeNewKeep).
	public static function callNew(g:JitGen, ra:Int, rb:Int, nargs:Int, cicIdx:Int) {
		var cic = g.p.callIcs.add(cicIdx * Val.CIC_SIZE);
		var targetPid = Mem.getI32(cic, Val.CIC_PID);
		var argBase = rb + 2;
		var d = Masm.scratchOp0;
		g.forgetProtoEpoch();
		var cp = targetPid >= 0 && targetPid < Ir.protos.length ? Ir.protos[targetPid] : null;
		var slow = g.newLabel(), done = g.newLabel();
		if (cp != null && JitA64.isEligible(cp) && cp.numRegs <= JitGen.maxCallRegs) {
			var entry = Mem.getPtr(cp.meta, Val.FM_ENTRY);
			if (entry.isNull() && cp.id != g.p.id && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 0) entry = JitGen.compileFn(cp);
			var f = JitGen.callFnReg, t = JitGen.callTmp;
			var fv = g.regOf(rb, f);
			g.branchTag(NE, fv, 6, slow);
			g.untagKnown(f, fv, 6);
			g.branch32(NE, f, Val.FN_PROTO_ID, targetPid, slow);
			if (entry.isNull()) {
				var e = Masm.scratchTmp;
				g.loadPtr(e, f, Val.FN_META);
				g.loadPtr(e, e, Val.FM_ENTRY);
				g.branchTestPtr(EQ, e, slow);
			}
			if (cp.isDerivedCtor) {
				g.branchTag(NE, g.regOf(rb + 1, Masm.scratchOp1), 6, slow);
				g.movePtrImm(d, Val.UNDEF());
			} else {
				ctorProtoOf(g, rb + 1, slow);
				objFromProto(g, Masm.scratchOp2);
			}
			// the callee's registers (the object and the new target before kept where the arch keeps them)
			var bytes = ((cp.numRegs * 8 + 15) & ~15) + JitGen.newKeepBytes, r0 = 0;
			g.callFrameEnter(bytes);
			g.storeNewKeep(0, d, bytes);
			pushNewTarget(g, rb + 1, t -> g.storeNewKeep(1, t, bytes));
			var copyN = nargs < cp.argCount ? nargs : cp.argCount;
			for (i in 0...copyN) {
				g.loadV(t, argBase + i);
				g.storeCallFrame(r0 + i, t);
			}
			if (copyN < cp.localCount) {
				g.movePtrImm(t, Val.UNDEF());
				for (i in copyN...cp.localCount) g.storeCallFrame(r0 + i, t);
			}
			if (cp.virtualArgs) {
				for (i in 0...nargs) {
					g.loadV(t, argBase + i);
					g.storeCallFrame(r0 + cp.vaBaseReg + i, t);
				}
				g.movePtrImm(t, Val.ofInt(nargs));
				g.storeCallFrame(r0 + cp.vaLenReg, t);
			}
			g.storeCallFrame(r0 + cp.thisReg, d);
			// (the Fn* again: the allocation may have used its register)
			g.loadV(f, rb);
			g.untagKnown(f, f, 6);
			g.callJs(f, r0);
			newResult(g, (d, k) -> g.loadNewKeep(d, k, bytes), () -> g.callFrameLeave(bytes), done);
			g.addCold(() -> {
				g.bind(slow);
				if (nargs <= 6) {
					var call = g.newLabel();
					polyNew(g, rb, argBase, nargs, call, done);
					g.bind(call);
				}
				g.callNewSlow(rb, nargs, cic);
				g.jump(done);
			});
		} else if (nargs <= 6) {
			polyNew(g, rb, argBase, nargs, slow, done);
			g.addCold(() -> {
				g.bind(slow);
				g.callNewSlow(rb, nargs, cic);
				g.jump(done);
			});
		} else {
			g.callNewSlow(rb, nargs, cic);
		}
		g.bind(done);
		g.storeV(ra, Masm.helperRet);
		g.setKnownInt(ra, false);
	}

	// helperRet = rb(nargs arguments at argBase; CALL_METHOD: rb + 1 of them, this rb) of any compiled
	// function but a class constructor or one that reads new.target, called directly into a frame of its
	// FM_FRAME_BYTES; then to done; else to slow
	public static function polyCall(g:JitGen, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, slow:Int, done:Int) {
		var f = JitGen.callFnReg, m = JitGen.tmp0, r = JitGen.tmp1;
		var fv = g.regOf(fnReg, f);
		g.branchTag(NE, fv, 6, slow);
		g.untagKnown(f, fv, 6);
		g.branch32(LT, f, Val.FN_PROTO_ID, 0, slow); // a builtin
		g.loadPtr(m, f, Val.FN_META);
		g.branchTest32(NE, m, Val.FM_FLAGS, slow);
		g.loadPtr(r, m, Val.FM_ENTRY);
		g.branchTestPtr(EQ, r, slow);
		if (isMethod) g.loadV(Masm.scratchOp0, rb) else g.movePtrImm(Masm.scratchOp0, Val.UNDEF());
		dynFrame(g, f, m, argBase, nargs, Masm.scratchOp0);
		g.callJs(f, dynFrameRegs);
		g.callFrameDynLeave();
		g.checkExc();
		g.afterJsCall();
		g.jump(done);
	}

	// helperRet = new rb(nargs arguments at argBase) of any compiled constructor but a derived class's,
	// called directly into a frame of its FM_FRAME_BYTES (slot 1: the object made, slot 2: the new
	// target before), then to done; else to slow
	static function polyNew(g:JitGen, rb:Int, argBase:Int, nargs:Int, slow:Int, done:Int) {
		var f = JitGen.callFnReg, m = JitGen.tmp0, r = JitGen.tmp1, d = Masm.scratchOp0;
		var fv = g.regOf(rb, f);
		g.branchTag(NE, fv, 6, slow);
		g.untagKnown(f, fv, 6);
		g.branch32(LT, f, Val.FN_PROTO_ID, 0, slow); // a builtin
		g.loadPtr(m, f, Val.FN_META);
		g.branchTestBit32(NE, m, Val.FM_FLAGS, 1, slow); // a derived class's
		g.loadPtr(r, m, Val.FM_ENTRY);
		g.branchTestPtr(EQ, r, slow);
		ctorProtoOf(g, rb + 1, slow);
		objFromProto(g, Masm.scratchOp2);
		// (Fn* and FnMeta* again: the allocation used their registers)
		g.loadV(f, rb);
		g.untagKnown(f, f, 6);
		g.loadPtr(m, f, Val.FN_META);
		dynFrame(g, f, m, argBase, nargs, d);
		g.storeCallFrame(1, d);
		pushNewTarget(g, rb + 1, t -> g.storeCallFrame(2, t));
		g.callJs(f, dynFrameRegs);
		newResult(g, (d, k) -> g.loadCallFrame(d, 1 + k), () -> g.callFrameDynLeave(), done);
	}

	// dynFrame's: the slot its callee's registers start at
	static inline var dynFrameRegs = 4;

	// A frame for the function f (FnMeta* m) of its FM_FRAME_BYTES, slots 0 to 3 before its registers
	// (slot 0: the stack pointer before it), the registers: its locals undefined, this th, its arguments
	// (as many of nargs at argBase as it has) (through m, scratchOp2, scratchTmp, tmp1, tmp2)
	static function dynFrame(g:JitGen, f:Int, m:Int, argBase:Int, nargs:Int, th:Int) {
		var r = JitGen.tmp1, n = JitGen.tmp2, i = Masm.scratchOp2, u = Masm.scratchTmp;
		var fill = g.newLabel(), filled = g.newLabel();
		g.load32(r, m, Val.FM_FRAME_BYTES);
		g.callFrameDynEnter(r, n);
		g.callFrameAddr(r, dynFrameRegs);
		g.load32(n, m, Val.FM_LOCAL_CNT);
		g.branchTest32R(EQ, n, filled);
		g.movePtrImm(u, Val.UNDEF());
		g.move32Imm(i, 0);
		g.bind(fill);
		g.storePtrIndex(r, i, u);
		g.add32Imm(i, i, 1);
		g.cmp32(i, n);
		g.branchFlags(LO, fill);
		g.bind(filled);
		g.load32(i, m, Val.FM_THIS_REG);
		g.storePtrIndex(r, i, th);
		if (nargs > 0) {
			var v = m;
			g.load32(n, m, Val.FM_ARG_COUNT);
			for (k in 0...nargs) {
				var skip = g.newLabel();
				g.branch32RI(LS, n, k, skip);
				g.loadV(v, argBase + k);
				g.storePtr(r, k * 8, v);
				g.bind(skip);
			}
		}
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

	// d = helperRet | 0 as a value, through H_NUM_BIN (a BigInt throws), for cold code after a helper
	static function toInt32Val(g:JitGen, d:Int) {
		g.movePtr(g.argReg(1), Masm.helperRet);
		g.move32Imm(g.argReg(0), IrOp.BOR);
		g.movePtrImm(g.argReg(2), Val.ofInt(0));
		g.callHelper(JitA64.H_NUM_BIN);
		g.checkExc();
		if (d != Masm.helperRet) g.movePtr(d, Masm.helperRet);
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
