package helder.js.jit;

import helder.js.jit.Masm;
import hxmc.I64;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;
import hxmc.unsafe.Ptr;

// The x86-64 MacroAssembler (see Masm): machine operations over hxmc.x64.Asm, SysV and Win64.
// Registers are Asm's numbers (GPRs 0-15, XMM0-15 as Asm.XMM0 + n). Operations name what they compute
// on registers and memory; each says which registers it uses beyond its operands. Out-of-line code
// (outOfLine) is emitted after the main code by the user, 64-bit constants in a pool after it.
@:hxmc.unsafe(gc)
@:allow(helder.js.jit)
class MasmX64 {
	var a:Asm;
	var win:Bool; // the Win64 ABI, else SysV
	var cold:Array<Void -> Void>; // out-of-line code, emitted by the user after the main code

	function new(win:Bool) {
		this.a = new Asm();
		this.win = win;
		this.cold = [];
	}

	// A memory operand for one assembler call. Asm encodes an operand at once and keeps none, so
	// these few are reused rather than one allocated per instruction emitted. Only ever pass the
	// result straight to an assembler call.
	static var memRing:Array<M> = null;
	static var memNext = 0;

	public static function mem(base:Int, disp:Int = 0, index:Int = -1, scale:Int = 1):M {
		if (memRing == null) memRing = [new M(-1), new M(-1), new M(-1), new M(-1)];
		var m = memRing[memNext];
		memNext = (memNext + 1) & 3;
		m.base = base;
		m.disp = disp;
		m.index = index;
		m.scale = scale;
		return m;
	}

	function movI64(dst:Int, v:I64) a.movRI64(dst, v.toInt(), (v >>> 32).toInt());
	function movPtr(dst:Int, ptr:Ptr) movI64(dst, ptr.toI64());
	function argReg(idx:Int):Int {
		return if (win) {
			switch idx { case 0: Asm.RCX; case 1: Asm.RDX; case 2: Asm.R8; case _: Asm.R9; };
		} else {
			switch idx { case 0: Asm.RDI; case 1: Asm.RSI; case 2: Asm.RDX; case 3: Asm.RCX; case _: Asm.R8; };
		};
	}
	// 64-bit constants placed after the code (emitConstPool), read RIP-relative
	var poolVals:Array<I64> = [];
	var poolLabels:Array<Int> = [];
	function poolLabel(v:I64):Int {
		for (i in 0...poolVals.length) if (poolVals[i] == v) return poolLabels[i];
		var l = a.newLabel();
		poolVals.push(v);
		poolLabels.push(l);
		return l;
	}
	// r <op>= [rip + constant v] (op: Asm.SUB, Asm.CMP, ...), the way Asm.leaLabel refers to a label
	@:access(hxmc.x64.Asm)
	function aluRipConst(op:Int, r:Int, v:I64) {
		a.ripPlaceholder = true;
		a.aluRM(op, 8, r, mem(-1, 0));
		a.ripPlaceholder = false;
		a.b.len -= 4;
		a.labelRefs.push({at: a.b.len, label: poolLabel(v)});
		a.b.u32(0);
	}
	// At the end of the code. emitConstPool binds the labels; Asm.finish then shortens branches before
	// the pool, so alignConstPool (after finish, before patchLabelRefs) re-aligns it to 8 bytes.
	function emitConstPool() {
		for (i in 0...poolVals.length) {
			a.bind(poolLabels[i]);
			a.b.u32(poolVals[i].toInt());
			a.b.u32((poolVals[i] >>> 32).toInt());
		}
	}
	@:access(hxmc.x64.Asm)
	function alignConstPool() {
		if (poolVals.length == 0) return;
		var start = a.labels[poolLabels[0]];
		var pad = (8 - (start & 7)) & 7;
		a.b.len = start;
		for (_ in 0...pad) a.b.u8(0xCC);
		for (l in poolLabels) a.labels[l] += pad;
		emitConstPool();
	}
	static inline function cc(c:Cond):CC {
		return switch c {
			case EQ: CC.E; case NE: CC.NE; case HS: CC.AE; case LO: CC.B; case MI: CC.S; case PL: CC.NS;
			case VS: CC.O; case VC: CC.NO; case HI: CC.A; case LS: CC.BE; case GE: CC.GE; case LT: CC.L;
			case GT: CC.G; case LE: CC.LE;
		}
	}
	// to l if the 32 bits at [base + off] compare c with imm
	function branch32(c:Cond, base:Int, off:Int, imm:Int, l:Int) {
		a.aluMI(Asm.CMP, 4, mem(base, off), imm);
		a.jcc(cc(c), l);
	}
	// to l if the low 32 bits of r compare c with imm
	function branch32RI(c:Cond, r:Int, imm:Int, l:Int) {
		if (imm == 0) a.testRR(4, r, r) else a.aluRI(Asm.CMP, 4, r, imm);
		a.jcc(cc(c), l);
	}
	// to l if r (c: EQ) is, or (NE) is not, 0
	function branchTestPtr(c:Cond, r:Int, l:Int) {
		a.testRR(8, r, r);
		a.jcc(cc(c), l);
	}
	// to l if the 32 bits at [base + off] (c: EQ) are, or (NE) are not, 0
	function branchTest32(c:Cond, base:Int, off:Int, l:Int) {
		a.aluMI(Asm.CMP, 4, mem(base, off), 0);
		a.jcc(cc(c), l);
	}
	// to l if bit of the 32 bits at [base + off] (c: EQ) is, or (NE) is not, 0
	function branchTestBit32(c:Cond, base:Int, off:Int, bit:Int, l:Int) {
		a.testMI(4, mem(base, off), 1 << bit);
		a.jcc(cc(c), l);
	}
	// to l if r compares c with the 64-bit v (from the constant pool; branchPtrConst: the same)
	function branchPtrImm(c:Cond, r:Int, v:I64, l:Int) {
		aluRipConst(Asm.CMP, r, v);
		a.jcc(cc(c), l);
	}
	inline function branchPtrConst(c:Cond, r:Int, v:I64, l:Int) branchPtrImm(c, r, v, l);
	// the flags of r compared with the 64-bit v (from the constant pool), for branchFlags
	inline function cmp64Imm(r:Int, v:I64) aluRipConst(Asm.CMP, r, v);
	inline function load32(d:Int, base:Int, off:Int) a.load(4, d, mem(base, off));
	inline function loadPtr(d:Int, base:Int, off:Int) a.load(8, d, mem(base, off));
	inline function newLabel():Int return a.newLabel();
	inline function bind(l:Int) a.bind(l);
	// where the code emitted next starts; where label l is (after Asm.finish: in the final code)
	inline function codeOffset():Int return a.b.len;
	inline function labelPos(l:Int):Int return a.labelPos(l);
	inline function jump(l:Int) a.jmp(l);
	// Registers set aside for the users of the masm, which no register allocator hands out: for a pointer
	// and a value an operation works on, for up to four operands built or loaded into registers, for a
	// call's result kept and a temporary
	static inline var scratchPtr = Asm.RDX;
	static inline var scratchVal = Asm.RCX;
	static inline var scratchOp0 = Asm.RAX;
	static inline var scratchOp1 = Asm.RCX;
	static inline var scratchOp2 = Asm.RDX;
	static inline var scratchRet = Asm.R11;
	static inline var scratchTmp = Asm.R11;
	// (R11 too: not across an operation that uses R11, as moveF64Imm and JsMasm's tag tests)
	static inline var scratchOp3 = Asm.R11;
	// where a cycle of argument moves is broken (SsaLower.setArgs)
	static inline var argTmp = Asm.R11;
	inline function outOfLine(f:Void -> Void) cold.push(f);
	inline function branchFlags(c:Cond, l:Int) a.jcc(cc(c), l);
	inline function cmp32(r1:Int, r2:Int) a.aluRR(Asm.CMP, 4, r1, r2);
	inline function cmp64(r1:Int, r2:Int) a.aluRR(Asm.CMP, 8, r1, r2);
	// to l if the low 32 bits of r compare c with the 32 bits at [base + off]
	function branch32RM(c:Cond, r:Int, base:Int, off:Int, l:Int) {
		a.aluRM(Asm.CMP, 4, r, mem(base, off));
		a.jcc(cc(c), l);
	}
	// to l if the low 32 bits of r (c: EQ) are, or (NE) are not, 0
	function branchTest32R(c:Cond, r:Int, l:Int) {
		a.testRR(4, r, r);
		a.jcc(cc(c), l);
	}
	// to l if r is negative
	function branchNeg64(r:Int, l:Int) {
		a.testRR(8, r, r);
		a.jcc(CC.S, l);
	}
	// to l if the 64 bits at [base + off] are (c: EQ) or are not (NE) v (built in RAX)
	function branch64Imm(c:Cond, base:Int, off:Int, v:I64, l:Int) {
		movI64(Asm.RAX, v);
		a.aluRM(Asm.CMP, 8, Asm.RAX, mem(base, off));
		a.jcc(cc(c), l);
	}
	// d = s + k (k < 0: a subtract)
	function add32Imm(d:Int, s:Int, k:Int) {
		if (d != s) a.movRR(4, d, s);
		if (k < 0) a.aluRI(Asm.SUB, 4, d, -k) else a.aluRI(Asm.ADD, 4, d, k);
	}
	function add64Imm(d:Int, s:Int, k:Int) {
		if (d != s) a.movRR(8, d, s);
		if (k != 0) a.aluRI(Asm.ADD, 8, d, k);
	}
	// d = a + b, a - b (d is not b unless it is a)
	function add64(d:Int, x:Int, y:Int) {
		if (d != x) a.movRR(8, d, x);
		a.aluRR(Asm.ADD, 8, d, y);
	}
	function sub64(d:Int, x:Int, y:Int) {
		if (d != x) a.movRR(8, d, x);
		a.aluRR(Asm.SUB, 8, d, y);
	}
	inline function and32Imm(r:Int, k:Int) a.aluRI(Asm.AND, 4, r, k);
	inline function sext32(d:Int, s:Int) a.movsxdR(d, s);
	inline function zext32(d:Int, s:Int) a.movRR(4, d, s);
	inline function store32(base:Int, off:Int, r:Int) a.store(4, mem(base, off), r);
	inline function movePtr(d:Int, s:Int) a.movRR(8, d, s);
	inline function movePtrImm(d:Int, v:I64) movI64(d, v);
	// One call argument into its register dst, from register from (an argument Reg(from) or RegPlus32(from))
	function setArg(dst:Int, arg:HelperArg, from:Int) {
		switch arg {
			case Reg(_): if (dst != from) a.movRR(8, dst, from);
			case RegPlus32(_, k):
				if (k == 0) a.movRR(4, dst, from);
				else { if (dst != from) a.movRR(4, dst, from); a.aluRI(Asm.ADD, 4, dst, k); }
			case I32(v): a.movRI(4, dst, v);
			case I64(v): movI64(dst, v);
			case StackAddr(off): a.lea(8, dst, mem(Asm.RSP, off + spBias));
		}
	}
	// (StackAddr's offsets are from the stack pointer before the caller moved it by this)
	var spBias = 0;
	static inline var scratchF0 = Asm.XMM0;
	static inline var scratchF1 = Asm.XMM0 + 1;
	inline function move32Imm(d:Int, k:Int) a.movRI(4, d, k);
	// fd = the double of bits v (built in R11)
	function moveF64Imm(fd:Int, v:I64) {
		movI64(Asm.R11, v);
		a.movqXR(fd, Asm.R11);
	}
	static inline function aluOf(op:IntOp):Int {
		return switch op { case ADD: Asm.ADD; case SUB: Asm.SUB; case AND: Asm.AND; case OR: Asm.OR; default: Asm.XOR; };
	}
	static inline function shiftOf(op:IntOp):Int return op == SHL ? Asm.SHL : (op == SAR ? Asm.SAR : Asm.SHR);
	// 32-bit integer operations, wrapping, with the second operand an immediate k, a register y or the 32
	// bits at [base + off] (the upper half of d is zeroed)
	// d = x op k (an add or subtract into another register: lea)
	function int32OpImm(op:IntOp, d:Int, x:Int, k:Int) {
		switch op {
			case SHL | SAR | SHR:
				if (d != x) a.movRR(4, d, x);
				if ((k & 31) != 0) a.shiftI(shiftOf(op), 4, d, k & 31);
			case MUL:
				a.imulRRI(4, d, x, k);
			default:
				if (d != x && (op == ADD || op == SUB)) {
					a.lea(4, d, mem(x, op == ADD ? k : -k));
				} else {
					if (d != x) a.movRR(4, d, x);
					a.aluRI(aluOf(op), 4, d, k);
				}
		}
	}
	// d = x op y (d is not y unless it is x; a shift's count moves to RCX: x is then not RCX; an add into
	// another register: lea)
	function int32OpReg(op:IntOp, d:Int, x:Int, y:Int) {
		switch op {
			case SHL | SAR | SHR:
				if (y != Asm.RCX) a.movRR(8, Asm.RCX, y);
				if (d != x) a.movRR(4, d, x);
				a.shiftCl(shiftOf(op), 4, d);
			case MUL:
				if (d != x) a.movRR(4, d, x);
				a.imulRR(4, d, y);
			default:
				if (d != x && op == ADD && y != d) {
					a.lea(4, d, mem(x, 0, y, 1));
				} else {
					if (d != x) a.movRR(4, d, x);
					a.aluRR(aluOf(op), 4, d, y);
				}
		}
	}
	// d = x op [base + off] (d is not base; a shift's count is loaded into RCX: x is then not RCX)
	function int32OpMem(op:IntOp, d:Int, x:Int, base:Int, off:Int) {
		switch op {
			case SHL | SAR | SHR:
				a.load(8, Asm.RCX, mem(base, off));
				int32OpReg(op, d, x, Asm.RCX);
			case MUL:
				if (d != x) a.movRR(4, d, x);
				a.imulRM(4, d, mem(base, off));
			default:
				if (d != x) a.movRR(4, d, x);
				a.aluRM(aluOf(op), 4, d, mem(base, off));
		}
	}
	// d = x op k, x op y, x op [base + off] for an add or subtract, to l on signed overflow (d is not y
	// or base unless it is x)
	function int32OpOvfImm(op:IntOp, d:Int, x:Int, k:Int, l:Int) {
		if (d != x) a.movRR(4, d, x);
		a.aluRI(aluOf(op), 4, d, k);
		a.jcc(CC.O, l);
	}
	function int32OpOvfReg(op:IntOp, d:Int, x:Int, y:Int, l:Int) {
		if (d != x) a.movRR(4, d, x);
		a.aluRR(aluOf(op), 4, d, y);
		a.jcc(CC.O, l);
	}
	function int32OpOvfMem(op:IntOp, d:Int, x:Int, base:Int, off:Int, l:Int) {
		if (d != x) a.movRR(4, d, x);
		a.aluRM(aluOf(op), 4, d, mem(base, off));
		a.jcc(CC.O, l);
	}
	// d = x * y, to l on overflow and (negZero) on a -0 result: 0 with an operand negative (x, y not RDX)
	function mul32Ovf(d:Int, x:Int, y:Int, l:Int, negZero:Bool) {
		var t = x;
		if (negZero && d == x) { a.movRR(4, Asm.RDX, x); t = Asm.RDX; }
		if (d != x) a.movRR(4, d, x);
		a.imulRR(4, d, y);
		a.jcc(CC.O, l);
		if (negZero) {
			var ok = a.newLabel();
			a.testRR(4, d, d); a.jcc(CC.NE, ok);
			if (t != Asm.RDX) a.movRR(4, Asm.RDX, t);
			a.aluRR(Asm.OR, 4, Asm.RDX, y);
			a.jcc(CC.S, l);
			a.bind(ok);
		}
	}
	// d = -s, to l on overflow (s is INT_MIN)
	function neg32Ovf(d:Int, s:Int, l:Int) {
		if (d != s) a.movRR(4, d, s);
		a.neg(4, d);
		a.jcc(CC.O, l);
	}
	function not32(d:Int, s:Int) {
		if (d != s) a.movRR(4, d, s);
		a.not(4, d);
	}
	// d = x / y truncated (y is not 0, nor -1 with x INT_MIN), through EAX and EDX (y is not RAX or RDX)
	function div32(d:Int, x:Int, y:Int) {
		if (x != Asm.RAX) a.movRR(4, Asm.RAX, x);
		a.signExtendAx(4);
		a.idiv(4, y);
		if (d != Asm.RAX) a.movRR(4, d, Asm.RAX);
	}
	// d = x % y for x >= 0, y > 0, through EAX and EDX (y is not RAX or RDX)
	function mod32Pos(d:Int, x:Int, y:Int) {
		if (x != Asm.RAX) a.movRR(4, Asm.RAX, x);
		a.signExtendAx(4);
		a.idiv(4, y);
		a.movRR(4, d, Asm.RDX);
	}
	// d = x (uint32) % |y| (|INT_MIN| is 2^31 as a uint32), to l when y is 0; through EAX, ECX and EDX
	// (x is not RCX)
	function modAbsU32(d:Int, x:Int, y:Int, l:Int) {
		var pos = a.newLabel();
		if (y != Asm.RCX) a.movRR(4, Asm.RCX, y);
		if (x != Asm.RAX) a.movRR(4, Asm.RAX, x);
		a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, l);
		a.jcc(CC.NS, pos);
		a.neg(4, Asm.RCX);
		a.bind(pos);
		a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
		a.unary(6, 4, Asm.RCX); // div ecx
		a.movRR(4, d, Asm.RDX);
	}
	// d = the lesser (isMax: greater) of x and y (d is not y)
	function minMax32(isMax:Bool, d:Int, x:Int, y:Int) {
		if (d != x) a.movRR(4, d, x);
		a.aluRR(Asm.CMP, 4, d, y);
		a.cmovRR(isMax ? CC.L : CC.G, 4, d, y);
	}
	// fd = -fs, |fs|: the sign bit flipped, cleared (through RAX)
	function negF64(fd:Int, fs:Int) {
		a.movqRX(Asm.RAX, fs);
		aluRipConst(Asm.XOR, Asm.RAX, (1 : I64) << 63);
		a.movqXR(fd, Asm.RAX);
	}
	function absF64(fd:Int, fs:Int) {
		a.movqRX(Asm.RAX, fs);
		aluRipConst(Asm.AND, Asm.RAX, ~((1 : I64) << 63));
		a.movqXR(fd, Asm.RAX);
	}
	static inline function sdOf(op:FpOp):Int return switch op { case FADD: 0x58; case FSUB: 0x5C; case FMUL: 0x59; default: 0x5E; };
	// fd = fx op fy, fx op the double at [base + off] (fd = fy, not fx: commuted, or through XMM0,
	// which is then not fy)
	function f64OpReg(op:FpOp, fd:Int, fx:Int, fy:Int) {
		if (fd == fy && fd != fx) {
			if (op == FADD || op == FMUL) {
				a.sdRR(sdOf(op), fd, fx);
			} else {
				a.movsdRR(Asm.XMM0, fx);
				a.sdRR(sdOf(op), Asm.XMM0, fy);
				a.movsdRR(fd, Asm.XMM0);
			}
			return;
		}
		a.movsdRR(fd, fx);
		a.sdRR(sdOf(op), fd, fy);
	}
	function f64OpMem(op:FpOp, fd:Int, fx:Int, base:Int, off:Int) {
		a.movsdRR(fd, fx);
		a.sdRM(sdOf(op), fd, mem(base, off));
	}
	inline function sqrtF64(fd:Int, fs:Int) a.sdRR(0x51, fd, fs);
	inline function floorF64(fd:Int, fs:Int) a.roundsd(fd, fs, 9);
	inline function ceilF64(fd:Int, fs:Int) a.roundsd(fd, fs, 10);
	inline function truncF64(fd:Int, fs:Int) a.roundsd(fd, fs, 11);
	// fd = the lesser (isMax: greater) of x and y, NaN if either is, -0 below +0 (built in XMM0, through
	// RAX and RCX; y is not XMM0)
	function minMaxF64(isMax:Bool, fd:Int, x:Int, y:Int) {
		a.movsdRR(Asm.XMM0, x);
		var done = a.newLabel(), nanL = a.newLabel(), eqL = a.newLabel();
		a.ucomisdRR(Asm.XMM0, y);
		a.jcc(CC.P, nanL);
		a.jcc(isMax ? CC.A : CC.B, done);
		a.jcc(CC.E, eqL);
		a.movsdRR(Asm.XMM0, y);
		a.jmp(done);
		a.bind(nanL);
		a.sdRR(0x58, Asm.XMM0, y); // addsd -> NaN
		a.jmp(done);
		a.bind(eqL);
		// equal: max(-0, +0) = +0 (AND of the bits), min(-0, +0) = -0 (OR)
		a.movqRX(Asm.RAX, Asm.XMM0);
		a.movqRX(Asm.RCX, y);
		a.aluRR(isMax ? Asm.AND : Asm.OR, 8, Asm.RAX, Asm.RCX);
		a.movqXR(Asm.XMM0, Asm.RAX);
		a.bind(done);
		a.movsdRR(fd, Asm.XMM0);
	}
	// After ucomisd: c's ordered part (see Cond; parity is checked apart)
	static inline function fcc(c:Cond):CC {
		return switch c {
			case MI | LT: CC.B; case LS | LE: CC.BE; case GT | HI: CC.A; case GE | PL: CC.AE; case EQ: CC.E;
			default: CC.NE;
		}
	}
	// true when a double compare c holds unordered (a NaN)
	static inline function fltTrueOnNaN(c:Cond):Bool return c == NE || c == PL || c == HI || c == LE || c == LT;
	// d = 1 if the doubles x and y compare c (a double condition, see Cond), else 0
	function cmpF64Set(c:Cond, d:Int, x:Int, y:Int) {
		var setT = a.newLabel(), done = a.newLabel();
		a.movRI(4, d, 0);
		a.ucomisdRR(x, y);
		a.jcc(CC.P, fltTrueOnNaN(c) ? setT : done);
		a.jcc(fcc(c), setT);
		a.jmp(done);
		a.bind(setT);
		a.movRI(4, d, 1);
		a.bind(done);
	}
	function convertInt32ToF64(fd:Int, s:Int) {
		a.xorpd(fd, fd); // break the false dependency on fd's old value
		a.cvtsi2sd(4, fd, s);
	}
	// d = f truncated, modulo 2^32, to fail where |f| >= 2^52 or f is not finite (through RCX)
	function truncF64ToInt32(d:Int, f:Int, fail:Int) {
		a.movqRX(Asm.RCX, f);
		a.shiftI(Asm.SHR, 8, Asm.RCX, 52);
		a.aluRI(Asm.AND, 4, Asm.RCX, 0x7FF);
		a.aluRI(Asm.CMP, 4, Asm.RCX, 1075);
		a.jcc(CC.AE, fail);
		a.cvttsd2si(8, d, f);
	}
	// d = f where f is an int32 (-0: 0), else to fail (through XMM1; f is not XMM1)
	function convertF64ToInt32Exact(d:Int, f:Int, fail:Int) {
		a.cvttsd2si(4, d, f);
		a.cvtsi2sd(4, Asm.XMM0 + 1, d);
		a.ucomisdRR(f, Asm.XMM0 + 1);
		a.jcc(CC.P, fail);
		a.jcc(CC.NE, fail);
	}
	static inline var helperRet = Asm.RAX;
	// d = 1 if r compares c with the 64-bit constant v (from the constant pool), else 0
	function cmpPtrImmSet(c:Cond, d:Int, r:Int, v:I64) {
		if (d != r) a.aluRR(Asm.XOR, 4, d, d);
		aluRipConst(Asm.CMP, r, v);
		a.setcc(cc(c), d);
		if (d == r) a.movzx8R(d, d);
	}
	// d = 1 if the low 32 bits of s compare c with 0, else 0
	function test32Set(c:Cond, d:Int, s:Int) {
		if (d != s) a.aluRR(Asm.XOR, 4, d, d);
		a.testRR(4, s, s);
		a.setcc(cc(c), d);
		if (d == s) a.movzx8R(d, d);
	}
	// the flags of the low 32 bits of r against 0 (for select)
	inline function test32(r:Int) a.testRR(4, r, r);
	// d = t if the flags say c, else f (d is not f; wide: all 64 bits, else the low 32 suffice)
	function select(c:Cond, wide:Bool, d:Int, t:Int, f:Int) {
		if (d != t) a.movRR(8, d, t);
		a.cmovRR(cc(cast (c ^ 1)), 8, d, f);
	}
	// to l if the low 32 bits of r are negative
	function branchNeg32(r:Int, l:Int) {
		a.testRR(4, r, r);
		a.jcc(CC.S, l);
	}
	// fd = the 64 bits of s
	inline function move64ToF64(fd:Int, s:Int) a.movqXR(fd, s);
	// d = s with its sign bit (63) flipped (through R11)
	function flipSign64(d:Int, s:Int) {
		if (d != s) a.movRR(8, d, s);
		movI64(Asm.R11, (1 : I64) << 63);
		a.aluRR(Asm.XOR, 8, d, Asm.R11);
	}
	// d = the double f as an integer, to fail unless it is one exactly, from +0 to below 2^63 (-0 fails;
	// through XMM1)
	function convertF64ToUint63Exact(d:Int, f:Int, fail:Int) {
		a.movqRX(d, f);
		a.testRR(8, d, d);
		a.jcc(CC.S, fail);
		a.cvttsd2si(8, d, f);
		a.testRR(8, d, d);
		a.jcc(CC.S, fail);
		a.cvtsi2sd(8, Asm.XMM0 + 1, d);
		a.ucomisdRR(f, Asm.XMM0 + 1);
		a.jcc(CC.P, fail);
		a.jcc(CC.NE, fail);
	}
	// d = x % y, x a 64-bit integer not negative, y's low 32 bits a uint32 above 0; through RAX, RDX
	// and R11 (y is not R11)
	function modU64ByU32(d:Int, x:Int, y:Int) {
		a.movRR(4, Asm.R11, y);
		if (x != Asm.RAX) a.movRR(8, Asm.RAX, x);
		a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
		a.unary(6, 8, Asm.R11); // div r11
		a.movRR(4, d, Asm.RDX);
	}
	// fd = the uint32 in the low 32 bits of s (zeroing s's upper half)
	function convertUint32ToF64(fd:Int, s:Int) {
		a.movRR(4, s, s);
		a.cvtsi2sd(8, fd, s);
	}
	// d = 1 if x compares c with y (all 64 bits; cmp32RSet: the low 32), else 0; the flags stay those
	// of the compare
	function cmpPtrSet(c:Cond, d:Int, x:Int, y:Int) cmpSetRR(8, c, d, x, y);
	function cmp32RSet(c:Cond, d:Int, x:Int, y:Int) cmpSetRR(4, c, d, x, y);
	// d = 1 if the low 32 bits of x compare c with k, with the 32 bits at [base + off] (d is not base), else 0
	function cmp32ImmSet(c:Cond, d:Int, x:Int, k:Int) {
		if (d != x) a.aluRR(Asm.XOR, 4, d, d);
		a.aluRI(Asm.CMP, 4, x, k);
		a.setcc(cc(c), d);
		if (d == x) a.movzx8R(d, d);
	}
	function cmp32MemSet(c:Cond, d:Int, x:Int, base:Int, off:Int) {
		if (d != x) a.aluRR(Asm.XOR, 4, d, d);
		a.aluRM(Asm.CMP, 4, x, mem(base, off));
		a.setcc(cc(c), d);
		if (d == x) a.movzx8R(d, d);
	}
	function cmpSetRR(size:Int, c:Cond, d:Int, x:Int, y:Int) {
		var zeroFirst = d != x && d != y;
		if (zeroFirst) a.aluRR(Asm.XOR, 4, d, d);
		a.aluRR(Asm.CMP, size, x, y);
		a.setcc(cc(c), d);
		if (!zeroFirst) a.movzx8R(d, d);
	}
	// Indexed memory: the 32 or 64 bits or the double at [base + idx * size] (loadPtrIndex: + off; idx a
	// register whose upper half is zero, see zextIndex)
	inline function load32Index(d:Int, base:Int, idx:Int) a.load(4, d, mem(base, 0, idx, 4));
	inline function loadPtrIndex(d:Int, base:Int, idx:Int, off:Int = 0) a.load(8, d, mem(base, off, idx, 8));
	inline function loadF64Index(fd:Int, base:Int, idx:Int) a.movsdRM(fd, mem(base, 0, idx, 8));
	inline function store32Index(base:Int, idx:Int, r:Int) a.store(4, mem(base, 0, idx, 4), r);
	inline function storePtrIndex(base:Int, idx:Int, r:Int) a.store(8, mem(base, 0, idx, 8), r);
	inline function storeF64Index(base:Int, idx:Int, fs:Int) a.movsdMR(mem(base, 0, idx, 8), fs);
	// the low 32 bits of s as an index register: zero-extended into scratch
	function zextIndex(s:Int, scratch:Int):Int {
		a.movRR(4, scratch, s);
		return scratch;
	}
	inline function storePtr(base:Int, off:Int, r:Int) a.store(8, mem(base, off), r);
	inline function store32Imm(base:Int, off:Int, k:Int) a.storeI(4, mem(base, off), k);
	// to l if fd is NaN
	function branchNaN(fd:Int, l:Int) {
		a.ucomisdRR(fd, fd);
		a.jcc(CC.P, l);
	}
	// to l if the low 32 bits of r and mask have (NE) or have not (EQ) a bit in common
	function branchTestMask32(c:Cond, r:Int, mask:Int, l:Int) {
		a.testRI(4, r, mask);
		a.jcc(cc(c), l);
	}
	// d = the byte at [base + off + idx] (idx: useIndex), zero-extended
	inline function load8Index(d:Int, base:Int, idx:Int, off:Int) a.movzx8(d, mem(base, off, idx, 1));
	// the byte at [base + idx] = r's low byte
	inline function store8Index(base:Int, idx:Int, r:Int) a.store(1, mem(base, 0, idx, 1), r);
	// to l if the byte at [base + off] compares c (unsigned) with imm
	function branch8(c:Cond, base:Int, off:Int, imm:Int, l:Int) {
		a.aluMI(Asm.CMP, 1, mem(base, off), imm);
		a.jcc(cc(c), l);
	}
	// d = the bump pointer at [ctl], which moves on by size (into t) unless that passes the limit at
	// [ctl + 8]: then to fail (d, t and ctl distinct)
	function bumpAlloc(d:Int, ctl:Int, size:Int, t:Int, fail:Int) {
		a.load(8, d, mem(ctl, 0));
		a.lea(8, t, mem(d, size));
		a.aluRM(Asm.CMP, 8, t, mem(ctl, 8));
		a.jcc(CC.A, fail);
		a.store(8, mem(ctl, 0), t);
	}
	// d = the bump pointer at [ctl], which moves on by the 32-bit size at [sb + so] unless that passes the
	// limit at [ctl + 8]: then to fail; ctl then holds the size (d, ctl and sb distinct)
	function bumpAllocLoad(d:Int, ctl:Int, sb:Int, so:Int, fail:Int) {
		a.load(4, d, mem(sb, so));
		a.aluRM(Asm.ADD, 8, d, mem(ctl, 0));
		a.aluRM(Asm.CMP, 8, d, mem(ctl, 8));
		a.jcc(CC.A, fail);
		a.store(8, mem(ctl, 0), d);
		a.load(4, ctl, mem(sb, so));
		a.aluRR(Asm.SUB, 8, d, ctl);
	}
	// d = v, a pointer the code embeds (where a moving or patching collector would find it)
	inline function movePtrConst(d:Int, v:I64) movI64(d, v);
	// d = s + v, a 64-bit constant (from the constant pool)
	function addPtrConst(d:Int, s:Int, v:I64) {
		if (d != s) a.movRR(8, d, s);
		aluRipConst(Asm.ADD, d, v);
	}
	// the 64 bits at [base + off] = v (through R11 unless v is a sign-extended 32-bit immediate)
	function store64Imm(base:Int, off:Int, v:I64) {
		var lo = v.toInt();
		if ((lo : I64) == v) {
			a.storeI(8, mem(base, off), lo);
		} else {
			movI64(Asm.R11, v);
			a.store(8, mem(base, off), Asm.R11);
		}
	}
	// the 64 bits at [base + off] = r1, at [base + off + 8] = r2 (a register of -1: 0)
	function storePtrPair(base:Int, off:Int, r1:Int, r2:Int) {
		if (r1 < 0) a.storeI(8, mem(base, off), 0) else a.store(8, mem(base, off), r1);
		if (r2 < 0) a.storeI(8, mem(base, off + 8), 0) else a.store(8, mem(base, off + 8), r2);
	}
	// Room on the stack for n 8-byte values, below them what the ABI wants under a call of a function with
	// nArgs arguments (Win64: 32 bytes of shadow space, and the stack arguments past the fourth): the
	// first value's offset from the stack pointer (StackAddr). popValues gives it back.
	function pushValues(n:Int, nArgs:Int):Int {
		var below = stackBelow(nArgs);
		var bytes = ((n * 8 + 15) & ~15) + below;
		if (bytes > 0) a.aluRI(Asm.SUB, 8, Asm.RSP, bytes);
		return below;
	}
	function popValues(n:Int, nArgs:Int) {
		var bytes = ((n * 8 + 15) & ~15) + stackBelow(nArgs);
		if (bytes > 0) a.aluRI(Asm.ADD, 8, Asm.RSP, bytes);
	}
	inline function stackBelow(nArgs:Int):Int return win ? 32 + (nArgs > 4 ? ((nArgs - 4) * 8 + 15) & ~15 : 0) : 0;
	// the 64 bits at [stack pointer + off] = r
	inline function storeStack(off:Int, r:Int) a.store(8, mem(Asm.RSP, off), r);
	// d = the 64 bits at [stack pointer + off]; d = stack pointer + off
	inline function loadStack(d:Int, off:Int) a.load(8, d, mem(Asm.RSP, off));
	inline function stackAddr(d:Int, off:Int) a.lea(8, d, mem(Asm.RSP, off));
	// the double at [stack pointer + off] = fs
	inline function storeStackF64(off:Int, fs:Int) a.movsdMR(mem(Asm.RSP, off), fs);
	// Local calls: calls the code at l, its return address on the stack (call
	// rel32: callLocalBytes long); d = that return address, popped; d = the address of label l
	static inline var callLocalBytes = 5;
	@:access(hxmc.x64.Asm)
	function callLocal(l:Int) {
		a.b.u8(0xe8);
		a.labelRefs.push({at: a.b.len, label: l});
		a.b.u32(0);
	}
	inline function takeReturnAddress(d:Int) a.pop(d);
	inline function addressOf(d:Int, l:Int) a.leaLabel(d, l);
	// the registers by number (GPRs 0-15, XMM0-15), the frame pointer
	static inline var numGprs = 16;
	static inline var numFprs = 16;
	static inline var framePtr = Asm.RBP;
	// 16 bytes of stack hold r1 and r2; popPair reads them back into its r1 and r2
	function pushPair(r1:Int, r2:Int) {
		a.push(r1);
		a.push(r2);
	}
	function popPair(r1:Int, r2:Int) {
		a.pop(r2);
		a.pop(r1);
	}
	// The stack pointer moves down by the bytes in size (a multiple of 16; clobbered), hdr more (one too)
	// and what the ABI wants under a call (Win64: 32 bytes of shadow space): the offset of the hdr bytes,
	// whose first 8 hold the old stack pointer (popFrame takes it back)
	function pushFrame(size:Int, hdr:Int):Int {
		var below = win ? 32 : 0;
		a.aluRI(Asm.ADD, 8, size, hdr + below);
		a.aluRR(Asm.SUB, 8, Asm.RSP, size);
		a.aluRR(Asm.ADD, 8, size, Asm.RSP);
		a.store(8, mem(Asm.RSP, below), size);
		return below;
	}
	inline function popFrame(off:Int) a.load(8, Asm.RSP, mem(Asm.RSP, off));
	// where a function returns its result (helperRet: where a called one leaves it)
	static inline var returnReg = Asm.RAX;
	inline function moveF64(fd:Int, fs:Int) a.movsdRR(fd, fs);
	// to l if the double x compares c with 0 (through XMM1, or XMM0 when x is XMM1)
	function branchF64Zero(c:Cond, x:Int, l:Int) {
		var z = x == Asm.XMM0 + 1 ? Asm.XMM0 : Asm.XMM0 + 1;
		a.xorpd(z, z);
		branchF64(c, x, z, l);
	}
	// to l if the doubles x and y compare c (a double condition, see Cond)
	function branchF64(c:Cond, x:Int, y:Int, l:Int) {
		a.ucomisdRR(x, y);
		if (fltTrueOnNaN(c)) {
			a.jcc(CC.P, l);
			a.jcc(fcc(c), l);
		} else {
			var skip = a.newLabel();
			a.jcc(CC.P, skip);
			a.jcc(fcc(c), l);
			a.bind(skip);
		}
	}
}
