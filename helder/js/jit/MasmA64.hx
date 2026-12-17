package helder.js.jit;

import helder.js.jit.Masm;
import hxmc.I64;
import hxmc.a64.Asm;

// The ARM64 MacroAssembler (see Masm): machine operations over hxmc.a64.Asm (AAPCS64). Registers are
// numbers (x0-x30, 31 the stack pointer or zero register by instruction; d0-d31). x16 and x17 (IP0, IP1)
// are the masm's own scratch registers: an operation says when it uses them or others. Out-of-line code
// (outOfLine) is emitted after the main code by the user, 64-bit constants in a literal pool after it.
@:hxmc.unsafe(gc)
@:allow(helder.js.jit)
class MasmA64 {
	var a:Asm;
	var cold:Array<Void -> Void>; // out-of-line code, emitted by the user after the main code

	var addrTmp = 16; // (ldr64, str64, ldrD64, strD64: where an offset no instruction reaches is built)

	function new() {
		this.a = new Asm();
		this.cold = [];
	}

	function movI64(d:Int, v:I64) a.movI(true, d, v.toInt(), (v >>> 32).toInt());
	// 64-bit constants placed after the code (emitLitPool), each read by one PC-relative LDR (literal)
	var litVals:Array<I64> = [];
	var litLabels:Array<Int> = [];
	var litRefs:Array<{at:Int, label:Int}> = [];
	function ldrConst(rt:Int, v:I64) {
		var l = -1;
		for (i in 0...litVals.length) if (litVals[i] == v) { l = litLabels[i]; break; }
		if (l < 0) {
			l = a.newLabel();
			litVals.push(v);
			litLabels.push(l);
		}
		litRefs.push({at: a.b.len, label: l});
		a.b.u32(0x58000000 | rt); // LDR Xt, <literal>: offset patched by patchLitRefs
	}
	function emitLitPool() {
		if (litVals.length == 0) return;
		if ((a.b.len & 7) != 0) a.b.u32(0xD4200000); // brk: pad to 8 bytes
		for (i in 0...litVals.length) {
			a.bind(litLabels[i]);
			a.b.u32(litVals[i].toInt());
			a.b.u32((litVals[i] >>> 32).toInt());
		}
	}
	// After Asm.finish (map: where branch relaxation moved an offset, null if nothing moved)
	function patchLitRefs(map:Null<Int -> Int>):Bool {
		for (r in litRefs) {
			var at = map != null ? map(r.at) : r.at;
			var d = a.labelPos(r.label) - at;
			if ((d & 3) != 0 || d < -(1 << 20) || d >= (1 << 20)) return false;
			a.b.set32(at, a.b.get32(at) | (((d >> 2) & 0x7FFFF) << 5));
		}
		return true;
	}
	inline function smull(xd:Int, wn:Int, wm:Int) a.b.u32(0x9B207C00 | (wm << 16) | (wn << 5) | xd);
	inline function fmovD(dd:Int, dn:Int) a.b.u32(0x1E604000 | ((dn & 31) << 5) | (dd & 31));
	inline function strD(dt:Int, rn:Int, off:Int) a.b.u32(0xFD000000 | (((off >>> 3) & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	inline function ldrD(dt:Int, rn:Int, off:Int) a.b.u32(0xFD400000 | (((off >>> 3) & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	// Direct ARM64 FP scaled-index load/store: LDR/STR Dt, [Xn, Wm, UXTW #3]
	inline function ldrDR(dt:Int, rn:Int, wm:Int) a.b.u32(0xFC605800 | ((wm & 31) << 16) | ((rn & 31) << 5) | (dt & 31));
	inline function strDR(dt:Int, rn:Int, wm:Int) a.b.u32(0xFC205800 | ((wm & 31) << 16) | ((rn & 31) << 5) | (dt & 31));
	// ARMv8.3-A Javascript Convert to Signed fixed-point, rounding toward Zero (Apple Silicon M1-M4): FJCVTZS Wd, Dn
	inline function fjcvtzs(wd:Int, dn:Int) a.b.u32(0x1E7E0000 | ((dn & 31) << 5) | (wd & 31));
	function lowMaskBits(v:Int):Int {
		if (v <= 0 || (v & (v + 1)) != 0) return 0;
		var n = 0;
		var t = v;
		while (t != 0) { n++; t = t >>> 1; }
		return n <= 31 ? n : 0;
	}
	function subSp(bytes:Int) {
		if (bytes <= 0) return;
		if (bytes < 4096) a.addSubI(2, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(2, true, Asm.SP, Asm.SP, 16); }
	}
	function addSp(bytes:Int) {
		if (bytes <= 0) return;
		if (bytes < 4096) a.addSubI(0, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(0, true, Asm.SP, Asm.SP, 16); }
	}
	// 64 bits, a double at [rn + off] loaded or stored: one instruction where its offset reaches, else through
	// addrTmp (x16; Tier 1: x15)
	function ldr64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(true, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, addrTmp, off, 0);
				a.ldstR(true, 8, false, true, rt, rn, addrTmp, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, addrTmp, rn, pos);
				else { a.movI(true, addrTmp, pos, 0); a.addSubR(2, true, addrTmp, rn, addrTmp); }
				a.ldst(true, 8, false, true, rt, addrTmp, 0);
			}
		}
	}
	function str64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(false, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, addrTmp, off, 0);
				a.ldstR(false, 8, false, true, rt, rn, addrTmp, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, addrTmp, rn, pos);
				else { a.movI(true, addrTmp, pos, 0); a.addSubR(2, true, addrTmp, rn, addrTmp); }
				a.ldst(false, 8, false, true, rt, addrTmp, 0);
			}
		}
	}
	function ldrD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			ldrD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, addrTmp, off, 0);
			a.addSubR(0, true, addrTmp, rn, addrTmp);
			ldrD(dt, addrTmp, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, addrTmp, rn, pos);
			else { a.movI(true, addrTmp, pos, 0); a.addSubR(2, true, addrTmp, rn, addrTmp); }
			ldrD(dt, addrTmp, 0);
		}
	}
	function strD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			strD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, addrTmp, off, 0);
			a.addSubR(0, true, addrTmp, rn, addrTmp);
			strD(dt, addrTmp, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, addrTmp, rn, pos);
			else { a.movI(true, addrTmp, pos, 0); a.addSubR(2, true, addrTmp, rn, addrTmp); }
			strD(dt, addrTmp, 0);
		}
	}
	static inline function cc(c:Cond):Int return c; // Cond is ARM64's numbering
	// to l if the 32 bits at [base + off] compare c with imm
	function branch32(c:Cond, base:Int, off:Int, imm:Int, l:Int) {
		a.ldst(true, 4, false, false, 17, base, off);
		branch32RI(c, 17, imm, l);
	}
	// to l if the low 32 bits of r compare c with imm (built in x16, or x17 when r is x16, where cmp's
	// immediate cannot hold it)
	function branch32RI(c:Cond, r:Int, imm:Int, l:Int) {
		if (imm == 0 && (c == EQ || c == NE)) {
			a.cbz(false, r, l, c == NE);
			return;
		} else if (imm == 0 && (c == LT || c == GE)) {
			a.tbz(r, 31, l, c == LT); // the sign bit
			return;
		} else if (imm >= 0 && imm < 4096) {
			a.cmpI(false, r, imm);
		} else if (imm < 0 && imm > -4096) {
			a.cmnI(false, r, -imm);
		} else {
			var t = r == 16 ? 17 : 16;
			a.movI(false, t, imm, 0);
			a.cmpR(false, r, t);
		}
		a.bcond(cc(c), l);
	}
	// to l if r (c: EQ) is, or (NE) is not, 0
	inline function branchTestPtr(c:Cond, r:Int, l:Int) a.cbz(true, r, l, c == NE);
	// to l if the 32 bits at [base + off] (c: EQ) are, or (NE) are not, 0
	function branchTest32(c:Cond, base:Int, off:Int, l:Int) {
		a.ldst(true, 4, false, false, 17, base, off);
		a.cbz(false, 17, l, c == NE);
	}
	// to l if bit of the 32 bits at [base + off] (c: EQ) is, or (NE) is not, 0
	function branchTestBit32(c:Cond, base:Int, off:Int, bit:Int, l:Int) {
		a.ldst(true, 4, false, false, 17, base, off);
		a.tbz(17, bit, l, c == NE);
	}
	// to l if r compares c with the 64-bit v, built in x1 (branchPtrConst: from the literal pool)
	function branchPtrImm(c:Cond, r:Int, v:I64, l:Int) {
		movI64(1, v);
		a.cmpR(true, r, 1);
		a.bcond(cc(c), l);
	}
	// the flags of r compared with the 64-bit v (built in x1, as branchPtrImm does), for branchFlags
	function cmp64Imm(r:Int, v:I64) {
		movI64(1, v);
		a.cmpR(true, r, 1);
	}
	function branchPtrConst(c:Cond, r:Int, v:I64, l:Int) {
		ldrConst(1, v);
		a.cmpR(true, r, 1);
		a.bcond(cc(c), l);
	}
	inline function load32(d:Int, base:Int, off:Int) a.ldst(true, 4, false, false, d, base, off);
	inline function loadPtr(d:Int, base:Int, off:Int) ldr64(d, base, off);
	inline function newLabel():Int return a.newLabel();
	// where the code emitted next starts; where label l is (after Asm.finish: in the final code)
	inline function codeOffset():Int return a.b.len;
	inline function labelPos(l:Int):Int return a.labelPos(l);
	inline function bind(l:Int) a.bind(l);
	inline function jump(l:Int) a.bLabel(l);
	// Registers set aside for the users of the masm, which no register allocator hands out: for a pointer
	// and a value an operation works on (IP0, IP1: branch32, branchTest32 and branchTestBit32 load into
	// x17, branch32RI may build its immediate in x16, branchPtrImm/Const use x1), for up to four operands
	// built or loaded into registers, for a call's result kept and a temporary
	static inline var scratchPtr = 16;
	static inline var scratchVal = 17;
	static inline var scratchOp0 = 0;
	static inline var scratchOp1 = 1;
	static inline var scratchOp2 = 2;
	static inline var scratchRet = 17;
	static inline var scratchTmp = 16;
	static inline var scratchOp3 = 3;
	// where a cycle of argument moves is broken (SsaLower.setArgs)
	static inline var argTmp = 16;
	inline function argReg(i:Int):Int return i;
	inline function outOfLine(f:Void -> Void) cold.push(f);
	inline function branchFlags(c:Cond, l:Int) a.bcond(cc(c), l);
	inline function cmp32(r1:Int, r2:Int) a.cmpR(false, r1, r2);
	inline function cmp64(r1:Int, r2:Int) a.cmpR(true, r1, r2);
	// to l if the low 32 bits of r compare c with the 32 bits at [base + off] (loaded into x17)
	function branch32RM(c:Cond, r:Int, base:Int, off:Int, l:Int) {
		a.ldst(true, 4, false, false, 17, base, off);
		a.cmpR(false, r, 17);
		a.bcond(cc(c), l);
	}
	// to l if the low 32 bits of r (c: EQ) are, or (NE) are not, 0
	inline function branchTest32R(c:Cond, r:Int, l:Int) a.cbz(false, r, l, c == NE);
	// to l if r is negative
	inline function branchNeg64(r:Int, l:Int) a.tbz(r, 63, l, true);
	// to l if the 64 bits at [base + off] (into x16) are (c: EQ) or are not (NE) v (built in x17)
	function branch64Imm(c:Cond, base:Int, off:Int, v:I64, l:Int) {
		a.ldst(true, 8, false, true, 16, base, off);
		movI64(17, v);
		a.cmpR(true, 16, 17);
		a.bcond(cc(c), l);
	}
	// d = s + k (-4096 < k < 4096)
	inline function add32Imm(d:Int, s:Int, k:Int) {
		if (k < 0) a.addSubI(2, false, d, s, -k) else a.addSubI(0, false, d, s, k);
	}
	// d = s + k (built in x16 where no immediate holds k)
	function add64Imm(d:Int, s:Int, k:Int) {
		if (k == 0) { if (d != s) a.movR(true, d, s); }
		else if (k > 0 && k < 4096) a.addSubI(0, true, d, s, k);
		else if (k < 0 && -k < 4096) a.addSubI(2, true, d, s, -k);
		else { movI64(16, (k : I64)); a.addSubR(0, true, d, s, 16); }
	}
	inline function add64(d:Int, x:Int, y:Int) a.addSubR(0, true, d, x, y);
	inline function sub64(d:Int, x:Int, y:Int) a.addSubR(2, true, d, x, y);
	inline function and32Imm(r:Int, k:Int) a.logicI(0, false, r, r, k, 0);
	inline function sext32(d:Int, s:Int) a.sxtw(d, s);
	inline function zext32(d:Int, s:Int) a.movR(false, d, s);
	inline function store32(base:Int, off:Int, r:Int) a.ldst(false, 4, false, false, r, base, off);
	inline function movePtr(d:Int, s:Int) a.movR(true, d, s);
	inline function movePtrImm(d:Int, v:I64) movI64(d, v);
	// One call argument into its register dst, from register from (an argument Reg(from) or RegPlus32(from))
	function setArg(dst:Int, arg:HelperArg, from:Int) {
		switch arg {
			case Reg(_): if (dst != from) a.movR(true, dst, from);
			case RegPlus32(_, k): if (k == 0) a.movR(false, dst, from) else a.addSubI(0, false, dst, from, k);
			case I32(v): movI64(dst, (v : I64));
			case I64(v): movI64(dst, v);
			case StackAddr(off): a.addSubI(0, true, dst, Asm.SP, off + spBias);
		}
	}
	// (StackAddr's offsets are from the stack pointer before the caller moved it by this)
	var spBias = 0;
	static inline var scratchF0 = 0;
	static inline var scratchF1 = 1;
	inline function move32Imm(d:Int, k:Int) a.movI(false, d, k, 0);
	// fd = the double of bits v (built in x16)
	function moveF64Imm(fd:Int, v:I64) {
		movI64(16, v);
		a.fmovFromGpr(fd, 16);
	}
	// d = x * y, to l on overflow and (negZero) on a -0 result: 0 with an operand negative (through x16,
	// x17)
	// 32-bit integer operations, wrapping, with the second operand an immediate k, a register y or the 32
	// bits at [base + off] (loaded into x16: base is not x16; the upper half of d is zeroed)
	// k is an immediate of op's instruction: an add or subtract's within 4095 of 0, an and, or or xor's a
	// mask of low bits, a shift's any; else int32OpImm builds it in x16 (x is then not x16)
	function int32ImmFits(op:IntOp, k:Int):Bool {
		return switch op {
			case ADD | SUB: k > -4096 && k < 4096;
			case AND | OR | XOR: lowMaskBits(k) > 0;
			case MUL: false;
			default: true;
		}
	}
	// d = x op k
	function int32OpImm(op:IntOp, d:Int, x:Int, k:Int) {
		if (!int32ImmFits(op, k)) {
			a.movI(false, 16, k, 0);
			int32OpReg(op, d, x, 16);
			return;
		}
		switch op {
			case ADD | SUB:
				var o = op == ADD ? 0 : 2;
				if (k >= 0) a.addSubI(o, false, d, x, k) else a.addSubI(o ^ 2, false, d, x, -k);
			case AND | OR | XOR:
				var baseOp = op == AND ? 0x12000000 : (op == OR ? 0x32000000 : 0x52000000);
				a.b.u32(baseOp | (((lowMaskBits(k) - 1) & 31) << 10) | ((x & 31) << 5) | (d & 31));
			case MUL:
			default:
				var n = k & 31;
				if (n == 0) a.movR(false, d, x);
				else if (op == SHL) a.b.u32(0x53000000 | (((32 - n) & 31) << 16) | (((31 - n) & 31) << 10) | ((x & 31) << 5) | (d & 31));
				else if (op == SAR) a.b.u32(0x13007C00 | ((n & 31) << 16) | ((x & 31) << 5) | (d & 31));
				else a.b.u32(0x53007C00 | ((n & 31) << 16) | ((x & 31) << 5) | (d & 31)); // lsr
		}
	}
	// d = x op y
	function int32OpReg(op:IntOp, d:Int, x:Int, y:Int) {
		switch op {
			case ADD: a.addSubR(0, false, d, x, y);
			case SUB: a.addSubR(2, false, d, x, y);
			case AND: a.logicR(0, false, d, x, y);
			case OR: a.logicR(1, false, d, x, y);
			case XOR: a.logicR(2, false, d, x, y);
			case MUL: a.mul(false, d, x, y);
			default: a.dp2(op == SHL ? 2 : (op == SAR ? 4 : 3), false, d, x, y);
		}
	}
	// d = x op [base + off]
	function int32OpMem(op:IntOp, d:Int, x:Int, base:Int, off:Int) {
		ldr64(16, base, off);
		int32OpReg(op, d, x, 16);
	}
	// d = x op k, x op y, x op [base + off] for an add or subtract, to l on signed overflow (k within 4095
	// of 0, else built in x16)
	function int32OpOvfImm(op:IntOp, d:Int, x:Int, k:Int, l:Int) {
		var o = op == ADD ? 1 : 3;
		if (k >= 0 && k < 4096) a.addSubI(o, false, d, x, k);
		else if (k < 0 && k > -4096) a.addSubI(o ^ 2, false, d, x, -k);
		else { a.movI(false, 16, k, 0); a.addSubR(o, false, d, x, 16); }
		a.bcond(Asm.VS, l);
	}
	function int32OpOvfReg(op:IntOp, d:Int, x:Int, y:Int, l:Int) {
		a.addSubR(op == ADD ? 1 : 3, false, d, x, y);
		a.bcond(Asm.VS, l);
	}
	function int32OpOvfMem(op:IntOp, d:Int, x:Int, base:Int, off:Int, l:Int) {
		ldr64(16, base, off);
		int32OpOvfReg(op, d, x, 16, l);
	}
	function mul32Ovf(d:Int, x:Int, y:Int, l:Int, negZero:Bool) {
		smull(16, x, y);
		a.sxtw(17, 16);
		a.cmpR(true, 16, 17);
		a.bcond(Asm.NE, l);
		if (negZero) {
			var ok = a.newLabel();
			a.cbz(false, 16, ok, true);
			a.logicR(1, false, 17, x, y);
			a.tbz(17, 31, l, true);
			a.bind(ok);
		}
		a.movR(false, d, 16);
	}
	// d = -s, to l on overflow (s is INT_MIN)
	function neg32Ovf(d:Int, s:Int, l:Int) {
		a.addSubR(3, false, d, Asm.ZR, s);
		a.bcond(Asm.VS, l);
	}
	inline function not32(d:Int, s:Int) a.mvn(false, d, s);
	// d = x / y truncated (y is not 0, nor -1 with x INT_MIN)
	inline function div32(d:Int, x:Int, y:Int) a.dp2(1, false, d, x, y);
	// d = x % y for x >= 0, y > 0: x, or x - y, else (out of line) by a divide (through x16; d is not y)
	function mod32Pos(d:Int, x:Int, y:Int) {
		var modOk = a.newLabel(), modDiv = a.newLabel();
		a.addSubR(3, false, 16, x, y); // subs w16, x, y
		a.csel(false, d, x, 16, Asm.LO);
		a.cmpR(false, d, y);
		a.bcond(Asm.HS, modDiv);
		a.bind(modOk);
		outOfLine(() -> {
			a.bind(modDiv);
			// (d may be x, then x - y: the same remainder)
			a.dp2(1, false, 16, x, y);
			a.msub(false, d, 16, y, x);
			a.bLabel(modOk);
		});
	}
	// d = x (uint32) % |y| (|INT_MIN| is 2^31 as a uint32), to l when y is 0 (through x16, x17)
	function modAbsU32(d:Int, x:Int, y:Int, l:Int) {
		a.cbz(false, y, l);
		a.addSubR(3, false, 16, Asm.ZR, y); // negs w16, y
		a.csel(false, 16, y, 16, Asm.LT);   // y > 0 ? y : -y
		a.dp2(0, false, 17, x, 16);         // udiv w17, x, w16
		a.msub(false, d, 17, 16, x);        // d = x - w17 * w16
	}
	// d = the lesser (isMax: greater) of x and y
	function minMax32(isMax:Bool, d:Int, x:Int, y:Int) {
		a.cmpR(false, x, y);
		a.csel(false, d, x, y, isMax ? Asm.GT : Asm.LT);
	}
	// fd = fx op fy, fx op the double at [base + off] (loaded into d1: fx is not d1)
	inline function f64OpReg(op:FpOp, fd:Int, fx:Int, fy:Int) a.fop2(switch op { case FADD: 2; case FSUB: 3; case FMUL: 0; default: 1; }, fd, fx, fy);
	function f64OpMem(op:FpOp, fd:Int, fx:Int, base:Int, off:Int) {
		ldrD64(1, base, off);
		f64OpReg(op, fd, fx, 1);
	}
	inline function negF64(fd:Int, fs:Int) a.fop1(2, fd, fs);
	inline function absF64(fd:Int, fs:Int) a.fop1(1, fd, fs);
	inline function sqrtF64(fd:Int, fs:Int) a.fop1(3, fd, fs);
	inline function floorF64(fd:Int, fs:Int) a.fop1(4, fd, fs);
	inline function ceilF64(fd:Int, fs:Int) a.fop1(5, fd, fs);
	inline function truncF64(fd:Int, fs:Int) a.b.u32(0x1E65C000 | ((fs & 31) << 5) | (fd & 31)); // FRINTZ
	// fd = the lesser (isMax: greater) of x and y, NaN if either is, -0 below +0 (FMIN, FMAX)
	function minMaxF64(isMax:Bool, fd:Int, x:Int, y:Int) {
		a.b.u32((isMax ? 0x1E604800 : 0x1E605800) | ((y & 31) << 16) | ((x & 31) << 5) | (fd & 31));
	}
	// d = 1 if the doubles x and y compare c (a double condition, see Cond), else 0
	function cmpF64Set(c:Cond, d:Int, x:Int, y:Int) {
		a.fcmp(x, y);
		a.cset(false, d, cc(c));
	}
	inline function convertInt32ToF64(fd:Int, s:Int) a.scvtf(false, fd, s);
	// d = f truncated, modulo 2^32: FJCVTZS converts any (macOS); else to fail where |f| >= 2^52 or f is not finite
	// (through x16, x17)
	function truncF64ToInt32(d:Int, f:Int, fail:Int) {
		#if (helder.os == "macos")
		fjcvtzs(d, f);
		#else
		a.fmovToGpr(16, f);
		a.lsrI(true, 16, 16, 52);
		a.movI(false, 17, 0x7FF, 0);
		a.logicR(0, false, 16, 16, 17);
		a.cmpI(false, 16, 1075);
		a.bcond(Asm.HS, fail);
		a.fcvtzs(true, d, f);
		#end
	}
	// d = f where f is an int32, else to fail (through d1; f is not d1)
	function convertF64ToInt32Exact(d:Int, f:Int, fail:Int) {
		#if (helder.os == "macos")
		fjcvtzs(d, f);
		a.bcond(Asm.NE, fail);
		#else
		a.fcvtzs(false, d, f);
		a.scvtf(false, 1, d);
		a.fcmp(f, 1);
		a.bcond(Asm.NE, fail);
		#end
	}
	static inline var helperRet = 0;
	// d = 1 if r compares c with the 64-bit constant v (built in x16), else 0
	function cmpPtrImmSet(c:Cond, d:Int, r:Int, v:I64) {
		movI64(16, v);
		a.cmpR(true, r, 16);
		a.cset(false, d, cc(c));
	}
	// d = 1 if the low 32 bits of s compare c with 0, else 0
	function test32Set(c:Cond, d:Int, s:Int) {
		a.cmpI(false, s, 0);
		a.cset(false, d, cc(c));
	}
	// the flags of the low 32 bits of r against 0 (for select)
	inline function test32(r:Int) a.cmpI(false, r, 0);
	// d = t if the flags say c, else f (wide: all 64 bits, else the low 32 suffice)
	inline function select(c:Cond, wide:Bool, d:Int, t:Int, f:Int) a.csel(wide, d, t, f, cc(c));
	// to l if the low 32 bits of r are negative
	inline function branchNeg32(r:Int, l:Int) a.tbz(r, 31, l, true);
	// fd = the 64 bits of s
	inline function move64ToF64(fd:Int, s:Int) a.fmovFromGpr(fd, s);
	// d = s with its sign bit (63) flipped
	inline function flipSign64(d:Int, s:Int) a.logicI(2, true, d, s, 0, 0x80000000);
	// d = the double f as an integer, to fail unless it is one exactly, from +0 to below 2^63 (-0 fails;
	// through d1)
	function convertF64ToUint63Exact(d:Int, f:Int, fail:Int) {
		a.fmovToGpr(d, f);
		a.tbz(d, 63, fail, true);
		a.fcvtzs(true, d, f);
		a.cmnI(true, d, 1);
		a.bcond(Asm.VS, fail); // (saturated)
		a.scvtf(true, 1, d);
		a.fcmp(f, 1);
		a.bcond(Asm.NE, fail);
	}
	// d = x % y, x a 64-bit integer not negative, y's low 32 bits a uint32 above 0 (through x16, x17)
	function modU64ByU32(d:Int, x:Int, y:Int) {
		a.movR(false, 17, y);
		a.dp2(0, true, 16, x, 17); // udiv x16, x, x17
		a.msub(true, d, 16, 17, x);
	}
	// fd = the uint32 in the low 32 bits of s (UCVTF Dd, Wn)
	inline function convertUint32ToF64(fd:Int, s:Int) a.b.u32(0x1E630000 | ((s & 31) << 5) | (fd & 31));
	// d = 1 if x compares c with y (all 64 bits; cmp32RSet: the low 32), else 0; the flags stay those
	// of the compare
	function cmpPtrSet(c:Cond, d:Int, x:Int, y:Int) {
		a.cmpR(true, x, y);
		a.cset(false, d, cc(c));
	}
	function cmp32RSet(c:Cond, d:Int, x:Int, y:Int) {
		a.cmpR(false, x, y);
		a.cset(false, d, cc(c));
	}
	// d = 1 if the low 32 bits of x compare c with k (within 4095 of 0, else built in x16), with the 32
	// bits at [base + off] (loaded into x16), else 0
	function cmp32ImmSet(c:Cond, d:Int, x:Int, k:Int) {
		if (k >= 0 && k < 4096) a.cmpI(false, x, k);
		else if (k < 0 && k > -4096) a.cmnI(false, x, -k);
		else { a.movI(false, 16, k, 0); a.cmpR(false, x, 16); }
		a.cset(false, d, cc(c));
	}
	function cmp32MemSet(c:Cond, d:Int, x:Int, base:Int, off:Int) {
		ldr64(16, base, off);
		cmp32RSet(c, d, x, 16);
	}
	// Indexed memory: the 32 or 64 bits or the double at [base + idx * size] (loadPtrIndex: + off, see
	// offsetBase; the accesses extend idx's low 32 bits)
	inline function load32Index(d:Int, base:Int, idx:Int) a.ldstR(true, 4, false, false, d, base, idx, true, 6);
	inline function loadPtrIndex(d:Int, base:Int, idx:Int, off:Int = 0) a.ldstR(true, 8, false, true, d, offsetBase(base, off), idx, true, 6);
	inline function loadF64Index(fd:Int, base:Int, idx:Int) ldrDR(fd, base, idx);
	inline function store32Index(base:Int, idx:Int, r:Int) a.ldstR(false, 4, false, false, r, base, idx, true, 6);
	inline function storePtrIndex(base:Int, idx:Int, r:Int) a.ldstR(false, 8, false, true, r, base, idx, true, 6);
	inline function storeF64Index(base:Int, idx:Int, fs:Int) strDR(fs, base, idx);
	// the low 32 bits of s as an index register: s itself (the accesses extend the low half)
	inline function zextIndex(s:Int, scratch:Int):Int return s;
	// (through x16 where no immediate holds off: base is then not x16)
	inline function storePtr(base:Int, off:Int, r:Int) str64(r, base, off);
	// (through w17)
	function store32Imm(base:Int, off:Int, k:Int) {
		a.movI(false, 17, k, 0);
		a.ldst(false, 4, false, false, 17, base, off);
	}
	// to l if fd is NaN
	function branchNaN(fd:Int, l:Int) {
		a.fcmp(fd, fd);
		a.bcond(Asm.VS, l);
	}
	// base + off: base itself for off 0, else in x16 (through x17 when off is 4096 or more; an index used
	// with it is then not x17)
	function offsetBase(base:Int, off:Int):Int {
		if (off == 0) return base;
		if (off > 0 && off < 4096) a.addSubI(0, true, 16, base, off);
		else { movI64(17, (off : I64)); a.addSubR(0, true, 16, base, 17); }
		return 16;
	}
	// to l if the low 32 bits of r and mask have (NE) or have not (EQ) a bit in common (NE: a
	// test-and-branch per bit; EQ: through x16 where no logical immediate holds mask)
	function branchTestMask32(c:Cond, r:Int, mask:Int, l:Int) {
		if (c == NE || (mask & (mask - 1)) == 0) {
			for (b in 0...32) if ((mask & (1 << b)) != 0) a.tbz(r, b, l, c == NE);
			return;
		}
		if (!a.logicI(3, false, Asm.ZR, r, mask, 0)) {
			a.movI(false, 16, mask, 0);
			a.tstR(false, r, 16);
		}
		a.bcond(cc(c), l);
	}
	// d = the byte at [base + off + idx] (idx: useIndex), zero-extended (see offsetBase)
	inline function load8Index(d:Int, base:Int, idx:Int, off:Int) a.ldstR(true, 1, false, false, d, offsetBase(base, off), idx, false, 6);
	// the byte at [base + idx] = r's low byte
	inline function store8Index(base:Int, idx:Int, r:Int) a.ldstR(false, 1, false, false, r, base, idx, false, 6);
	// to l if the byte at [base + off] compares c (unsigned) with imm
	// (through x17)
	function branch8(c:Cond, base:Int, off:Int, imm:Int, l:Int) {
		if (!a.ldst(true, 1, false, false, 17, base, off)) {
			if (off < 0 && off > -4096) a.addSubI(2, true, 17, base, -off);
			else { movI64(17, (off : I64)); a.addSubR(0, true, 17, base, 17); }
			a.ldst(true, 1, false, false, 17, 17, 0);
		}
		branch32RI(c, 17, imm, l);
	}
	// d = the bump pointer at [ctl], which moves on by size (into t) unless that passes the limit at
	// [ctl + 8] (loaded with it into x17): then to fail (d, t and ctl distinct, none x17)
	function bumpAlloc(d:Int, ctl:Int, size:Int, t:Int, fail:Int) {
		a.pair(true, d, 17, ctl, 0, 0);
		if (size < 4096) a.addSubI(0, true, t, d, size);
		else { movI64(t, (size : I64)); a.addSubR(0, true, t, d, t); }
		a.cmpR(true, t, 17);
		a.bcond(Asm.HI, fail);
		a.ldst(false, 8, false, true, t, ctl, 0);
	}
	// d = the bump pointer at [ctl], which moves on by the 32-bit size at [sb + so] unless that passes the
	// limit at [ctl + 8]: then to fail; ctl then holds the size (d, ctl and sb distinct, none x16 or x17)
	function bumpAllocLoad(d:Int, ctl:Int, sb:Int, so:Int, fail:Int) {
		a.pair(true, d, 17, ctl, 0, 0);
		a.ldst(true, 4, false, false, 16, sb, so);
		a.addSubR(0, true, 16, d, 16);
		a.cmpR(true, 16, 17);
		a.bcond(Asm.HI, fail);
		a.ldst(false, 8, false, true, 16, ctl, 0);
		a.addSubR(2, true, ctl, 16, d);
	}
	// d = v, a pointer the code embeds (from the literal pool)
	inline function movePtrConst(d:Int, v:I64) ldrConst(d, v);
	// d = s + v, a 64-bit constant built in x16 (one move when it has one 16-bit part, else from the
	// literal pool; s is not x16)
	function addPtrConst(d:Int, s:Int, v:I64) {
		var parts = 0;
		for (i in 0...4) if (((v >>> (i * 16)) & (0xFFFF : I64)) != (0 : I64)) parts++;
		if (parts <= 1) movI64(16, v) else ldrConst(16, v);
		a.addSubR(0, true, d, s, 16);
	}
	// the 64 bits at [base + off] = v (xzr for 0, else built in x17; base is not x17)
	function store64Imm(base:Int, off:Int, v:I64) {
		if (v == (0 : I64)) {
			str64(Asm.ZR, base, off);
		} else {
			movI64(17, v);
			str64(17, base, off);
		}
	}
	// the 64 bits at [base + off] = r1, at [base + off + 8] = r2 (a register of -1: 0): one stp where
	// its offset reaches
	function storePtrPair(base:Int, off:Int, r1:Int, r2:Int) {
		var x1 = r1 < 0 ? Asm.ZR : r1, x2 = r2 < 0 ? Asm.ZR : r2;
		if ((off & 7) == 0 && off >= -512 && off <= 504) {
			a.pair(false, x1, x2, base, off, 0);
		} else {
			str64(x1, base, off);
			str64(x2, base, off + 8);
		}
	}
	// Room on the stack for n 8-byte values (a call's arguments are all in registers): the first
	// value's offset from the stack pointer (StackAddr). popValues gives it back.
	function pushValues(n:Int, nArgs:Int):Int {
		subSp((n * 8 + 15) & ~15);
		return 0;
	}
	inline function popValues(n:Int, nArgs:Int) addSp((n * 8 + 15) & ~15);
	// the 64 bits at [stack pointer + off] = r
	inline function storeStack(off:Int, r:Int) str64(r, Asm.SP, off);
	// d = the 64 bits at [stack pointer + off]; d = stack pointer + off (off < 4096)
	inline function loadStack(d:Int, off:Int) ldr64(d, Asm.SP, off);
	inline function stackAddr(d:Int, off:Int) a.addSubI(0, true, d, Asm.SP, off);
	// the double at [stack pointer + off] = fs
	inline function storeStackF64(off:Int, fs:Int) strD64(fs, Asm.SP, off);
	// Local calls: calls the code at l, its return address in x30 (BL:
	// callLocalBytes long); d = that return address; d = the address of label l (ADR: within 1 MB)
	static inline var callLocalBytes = 4;
	inline function callLocal(l:Int) a.bl(l);
	inline function takeReturnAddress(d:Int) a.movR(true, d, 30);
	inline function addressOf(d:Int, l:Int) a.adrLabel(d, l);
	// the registers by number (x0-x30, d0-d31), the frame pointer
	static inline var numGprs = 32;
	static inline var numFprs = 32;
	static inline var framePtr = 29;
	// 16 bytes of stack hold r1 and r2; popPair reads them back into its r1 and r2
	inline function pushPair(r1:Int, r2:Int) a.pair(false, r1, r2, Asm.SP, -16, 1);
	inline function popPair(r1:Int, r2:Int) a.pair(true, r1, r2, Asm.SP, 16, 2);
	// The stack pointer moves down by the bytes in size (a multiple of 16; clobbered, not x16) and hdr
	// more (one too, < 4096): the offset of the hdr bytes, whose first 8 hold the old stack pointer
	// (popFrame takes it back)
	function pushFrame(size:Int, hdr:Int):Int {
		a.addSubI(0, true, size, size, hdr);
		a.movSp(16, Asm.SP);
		a.addSubR(2, true, size, 16, size);
		a.movSp(Asm.SP, size);
		str64(16, Asm.SP, 0);
		return 0;
	}
	function popFrame(off:Int) {
		ldr64(16, Asm.SP, off);
		a.movSp(Asm.SP, 16);
	}
	// where a function returns its result (helperRet: where a called one leaves it)
	static inline var returnReg = 0;
	inline function moveF64(fd:Int, fs:Int) fmovD(fd, fs);
	// to l if the double x compares c with 0
	function branchF64Zero(c:Cond, x:Int, l:Int) {
		a.fcmpZero(x);
		a.bcond(cc(c), l);
	}
	// to l if the doubles x and y compare c (a double condition, see Cond)
	function branchF64(c:Cond, x:Int, y:Int, l:Int) {
		a.fcmp(x, y);
		a.bcond(cc(c), l);
	}
}
