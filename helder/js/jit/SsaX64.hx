package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.SsaIr;
import helder.js.jit.SsaOpt;
import helder.js.jit.SsaLower;
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 SSA -> x86-64 Machine Code Lowerer (SysV + Win64 ABI safe).
// Uses SsaRegAlloc over GPRs (R15 callee; R8,R9,R10[,RSI,RDI] caller) + FPRs (XMM2..XMM15 SysV / XMM2..XMM5 Win64).
// Shared cold deopt stubs materialize live bytecode regs[] and resume via Vm.interpLoop (H_DEOPT).
@:hxmc.unsafe(gc)
@:allow(helder.js.jit.SsaLower)
class SsaX64 {
	// The interpreter register file (Val* regs) lives in a frame slot (slotRegs), so RBX is allocatable.
	// Deopt stubs alone keep it in RBX, after saving RBX's value to slotRbx (getGpr reads it there).
	static inline var R_REGS = Asm.RBX;
	var inStub = false;
	// TAG_INT is read from the constant pool (`or r, [rip]` boxes, `cmp r, [rip]` checks), so R13,
	// which Tier 1 pins to it, is an ordinary callee-saved register here.
	static var CALLEE_GPRS = [Asm.R12, Asm.R13, Asm.R14, Asm.R15, Asm.RBX];
	static var CALLER_GPRS_SYSV = [Asm.R8, Asm.R9, Asm.R10, Asm.RSI, Asm.RDI];
	static var CALLER_GPRS_WIN  = [Asm.R8, Asm.R9, Asm.R10];
	static var CALLEE_FPRS:Array<Int> = [];
	static var CALLER_FPRS_SYSV = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLER_FPRS_WIN  = [2, 3, 4, 5];

	var fn:SsaFunc;
	var a:Asm;
	var win:Bool;
	var slotBase:Int;
	var blkLabels:Array<Int>;
	var deoptLabels:Array<Int>;
	var epiLabel:Int;
	var excLabel:Int;
	var cold:Array<Void -> Void>;
	// Where an exception thrown by the code being emitted goes: excLabel (out of the function), or inside a
	// try the instruction's way to its handler (SsaInst.excDeopt). coldExc/coldInTry: the same for each cold
	// stub, as it was when the stub was asked for. excUnsafe: an exception inside a try had no way there.
	var curExcL:Int;
	var curInTry:Bool = false;
	var coldExc:Array<Int> = [];
	var coldInTry:Array<Bool> = [];
	var excUnsafe:Bool = false;
	var trackExc:Bool = false; // (a function with a try)

	// Fast entry (FM_FAST_ENTRY, SysV only): T2-to-T2 calls pass `this` in RDI and arguments 0..3 in
	// FAST_ARGS (RSI = Fn*, RDX = globals as at the standard entry; helpers are a constant) and no register file:
	// the deopt stubs build one on the stack. The standard entry loads them from regs[] and falls into it.
	var fastEntry = false;
	var fastEntryLabel = -1;
	static var FAST_ARGS = [Asm.R8, Asm.R9, Asm.R10, Asm.RAX];
	static inline var FAST_THIS = Asm.RDI;

	public static inline function isWindows():Bool return hxmc.Platform.os() == 2;

	public static function compile(p:Proto):Ptr return compileAt(p, -1);

	// A body entered only at the loop header at loopPc (on-stack replacement): see SsaFunc.osrPc
	public static function compileOsr(p:Proto, loopPc:Int):Ptr return compileAt(p, loopPc);

	static function compileAt(p:Proto, osrPc:Int):Ptr {
		if (!JitMem.isAvailable() || !JitMem.isX64()) return Ptr.nil();
		if (!SsaBuilder.canCompile(p)) return Ptr.nil();
		var ssa = SsaBuilder.build(p, osrPc);
		if (ssa == null) return Ptr.nil();
		var w = isWindows();
		// a parameter in the register the fast entry passes it in, if it can stay there
		var paramReg = w ? null : (v:Int) -> v == p.thisReg ? FAST_THIS : v < 3 ? FAST_ARGS[v] : -1;
		SsaRegAlloc.run(ssa, CALLEE_GPRS, w ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV, CALLEE_FPRS, w ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV, true, paramReg);
		SsaBuilder.dumpFuncSsa(ssa);
		var c = new SsaX64(ssa, w);
		return c.emit();
	}

	function new(fn:SsaFunc, win:Bool) {
		this.fn = fn;
		this.a = new Asm();
		this.win = win;
		this.slotBase = win ? -64 : -48;
		this.cold = [];
		computeZext();
	}

	inline function slotFn():Int   return slotBase;
	inline function slotGlob():Int return slotBase - 8;
	inline function slotHelp():Int return slotBase - 16; // unused (loadHelpers)
	inline function slotRegs():Int return slotBase - 24;
	inline function slotRbx():Int  return slotBase - 32; // a deopt stub saves RBX here while it holds regs
	inline function spillOff(loc:Int):Int return slotBase - 32 - ((-loc) * 8); // loc=-1 -> slotBase-40

	function movI64(dst:Int, v:I64) a.movRI64(dst, v.toInt(), (v >>> 32).toInt());
	function boxIntTag(r:Int) {
		aluRipConst(Asm.OR, r, Val.TAG_INT());
	}
	// Flags of r - TAG_MIN (unsigned: AE = not a double)
	inline function cmpTmin(r:Int) aluRipConst(Asm.CMP, r, Val.TAG_MIN());

	// A VAL that always holds an int: BOX_I32, or an int constant
	function isBoxedInt(id:Int):Bool {
		var x = fn.insts[id];
		return x.op == SsaOp.BOX_I32 || (x.op == SsaOp.CONST_VAL && (x.imm64 >>> 48).toInt() == 0xFFFF);
	}

	function cmpTint(r:Int) {
		aluRipConst(Asm.CMP, r, Val.TAG_INT());
	}
	// Boxed value in d -> its i32 in d, as UNBOX_I32 does: ints inline, integral doubles (not -0) in
	// cold code that jumps back to `got`, anything else to `deopt`. Falls through on the int path.
	// With src (the boxed value's own register) the value is checked there and copied to d once.
	// zx false: the int path may leave the tag in d's upper half (when src is d).
	function unboxI32(d:Int, deopt:Int, got:Int, src:Int = -1, zx:Bool = true) {
		if (src < 0) src = d;
		var tryDbl = a.newLabel();
		cmpTint(src);
		a.jcc(CC.B, tryDbl);
		if (src != d || zx) a.movRR(4, d, src);
		cold.push(() -> {
			a.bind(tryDbl);
			if (src != d) a.movRR(8, d, src);
			aluRipConst(Asm.CMP, d, Val.TAG_MIN());
			a.jcc(CC.AE, deopt);
			a.movqXR(Asm.XMM0, d);
			a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
			a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
			a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
			a.jcc(CC.P, deopt);
			a.jcc(CC.NE, deopt);
			var ok = a.newLabel();
			a.testRR(4, Asm.RCX, Asm.RCX);
			a.jcc(CC.NE, ok);
			a.testRR(8, d, d);
			a.jcc(CC.S, deopt);
			a.bind(ok);
			a.movRR(4, d, Asm.RCX);
			a.jmp(got);
		});
	}
	// Boxed value in d -> ToInt32 in d's low half, as TO_I32_TRUNC does: ints inline (the tag stays in
	// the high half), doubles below 2^52 in cold code that jumps back to `got`, anything else to `deopt`.
	function truncI32(d:Int, deopt:Int, got:Int) {
		var notInt = a.newLabel();
		cmpTint(d);
		a.jcc(CC.B, notInt);
		cold.push(() -> {
			a.bind(notInt);
			aluRipConst(Asm.CMP, d, Val.TAG_MIN());
			a.jcc(CC.AE, deopt);
			a.movRR(8, Asm.RCX, d);
			a.shiftI(Asm.SHR, 8, Asm.RCX, 52);
			a.aluRI(Asm.AND, 4, Asm.RCX, 0x7FF);
			a.aluRI(Asm.CMP, 4, Asm.RCX, 1075);
			a.jcc(CC.AE, deopt);
			a.movqXR(Asm.XMM0, d);
			a.cvttsd2si(8, d, Asm.XMM0);
			a.jmp(got);
		});
	}
	var wbObj0:Int = -1;
	var wbObj1:Int = -1;
	var lastSelectCondId:Int = -1;
	// The GUARD_CTOR_PROTO emitted last in this block, while only guards and constants have followed it
	// (nothing that could change a function's prototype): null otherwise
	var ctorProtoGuard:SsaInst = null;
	var knownCtorProto:I64 = 0; // for the ALLOC_CTOR_OBJ being emitted: its new.target's prototype, checked by that guard
	var epochMates:Map<Int, SsaInst> = null; // GUARD_GLOB_EPOCH -> the adjacent one it is emitted with

	function emitWb(objReg:Int, valId:Int = -1, objId:Int = -1, valReg:Int = -1) {
		if (objId >= 0 && (objId == wbObj0 || objId == wbObj1)) return;
		var isFreshYoung = false;
		if (valId >= 0) {
			if (SsaOp.isNonPtrVal(fn, valId)) return;
			var vi = fn.insts[valId];
			if (vi.op == SsaOp.NEW_OBJ_H || vi.op == SsaOp.NEW_ARR_H || vi.op == SsaOp.ALLOC_CTOR_OBJ
				|| vi.op == SsaOp.STR_ADD3) isFreshYoung = true;
		}
		var wbL = a.newLabel(), wbDone = a.newLabel();
		if (valReg >= 0 && !isFreshYoung && valReg != Asm.R11 && objReg != Asm.R11) {
			// Hot path: 3 ins (not taken for ALL young=0 & already-rem=4 objects!).
			// Cold stub: filter non-pointers & non-young targets before calling H_WB_STUB!
			a.movzx8(Asm.R11, JitX64.mem(objReg, -3));
			a.testRI(4, Asm.R11, 2);
			a.jcc(CC.NE, wbL);
			a.bind(wbDone);
			cold.push(() -> {
				a.bind(wbL);
				a.movRR(8, Asm.R11, valReg);
				a.shiftI(Asm.SAR, 8, Asm.R11, 48);
				a.aluRI(Asm.ADD, 8, Asm.R11, 7);
				a.aluRI(Asm.CMP, 8, Asm.R11, 4);
				a.jcc(CC.A, wbDone); // skip primitives
				untagPtr(Asm.R11, valReg);
				a.movzx8(Asm.R11, JitX64.mem(Asm.R11, -3));
				a.testRR(4, Asm.R11, Asm.R11);
				a.jcc(CC.NE, wbDone); // skip OLD/REM targets
				a.push(Asm.R10);
				a.push(Asm.R10);
				a.movRR(8, Asm.R11, objReg);
				loadHelpers(Asm.R10);
				a.callM(JitX64.mem(Asm.R10, JitA64.H_WB_STUB * 8));
				a.pop(Asm.R10);
				a.pop(Asm.R10);
				a.jmp(wbDone);
			});
			return;
		}
		a.movzx8(Asm.R11, JitX64.mem(objReg, -3));
		a.testRI(4, Asm.R11, 2);
		a.jcc(CC.NE, wbL);
		a.bind(wbDone);
		cold.push(() -> {
			a.bind(wbL);
			a.push(Asm.R10);
			a.push(Asm.R10);
			if (objReg != Asm.R11) a.movRR(8, Asm.R11, objReg);
			loadHelpers(Asm.R10);
			a.callM(JitX64.mem(Asm.R10, JitA64.H_WB_STUB * 8));
			a.pop(Asm.R10);
			a.pop(Asm.R10);
			a.jmp(wbDone);
		});
		if (objId >= 0) { wbObj1 = wbObj0; wbObj0 = objId; }
	}

	function movPtr(dst:Int, ptr:Ptr) movI64(dst, ptr.toI64());

	function argReg(idx:Int):Int {
		return if (win) {
			switch idx { case 0: Asm.RCX; case 1: Asm.RDX; case 2: Asm.R8; case _: Asm.R9; };
		} else {
			switch idx { case 0: Asm.RDI; case 1: Asm.RSI; case 2: Asm.RDX; case _: Asm.RCX; };
		};
	}

	function emitRematGpr(dst:Int, valId:Int) {
		var ci = fn.insts[valId];
		if (ci.op == SsaOp.CONST_I32) a.movRI(4, dst, ci.imm)
		else movI64(dst, ci.imm64);
	}

	function emitRematFpr(dst:Int, valId:Int) {
		movI64(Asm.R11, fn.insts[valId].imm64);
		a.movqXR(dst, Asm.R11);
	}

	function getGpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		if (l == R_REGS && inStub) { a.load(8, scratch, JitX64.mem(Asm.RBP, slotRbx())); return scratch; }
		if (l >= 0) return l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(scratch, valId);
			return scratch;
		}
		a.load(8, scratch, JitX64.mem(Asm.RBP, spillOff(l)));
		return scratch;
	}

	function getGprIn(valId:Int, dst:Int) {
		var l = fn.loc[valId];
		if (l == R_REGS && inStub) {
			a.load(8, dst, JitX64.mem(Asm.RBP, slotRbx()));
		} else if (l >= 0) {
			if (l != dst) a.movRR(8, dst, l);
		} else if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(dst, valId);
		} else {
			a.load(8, dst, JitX64.mem(Asm.RBP, spillOff(l)));
		}
	}

	// Register a BOOL result is built in: its own, else RDX (getGpr may have put an operand in RAX).
	inline function bdst(valId:Int):Int {
		var l = fn.loc[valId];
		return l >= 0 ? l : Asm.RDX;
	}

	// Result register of `valId`: its allocated register, else RAX (stored by putGpr).
	// The allocator never gives a result the register of an operand or deopt value
	// live at its own instruction, so computing straight into it clobbers nothing.
	inline function gdst(valId:Int):Int {
		var l = fn.loc[valId];
		return l >= 0 ? l : Asm.RAX;
	}

	inline function xdst(valId:Int):Int {
		var l = fn.loc[valId];
		return l >= 0 ? Asm.XMM0 + l : Asm.XMM0;
	}

	function putGpr(valId:Int, src:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			if (l != src) a.movRR(8, l, src);
		} else {
			a.store(8, JitX64.mem(Asm.RBP, spillOff(l)), src);
		}
	}

	function getFpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		if (l >= 0) return Asm.XMM0 + l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematFpr(scratch, valId);
			return scratch;
		}
		a.movsdRM(scratch, JitX64.mem(Asm.RBP, spillOff(l)));
		return scratch;
	}

	function putFpr(valId:Int, xSrc:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			var dl = Asm.XMM0 + l;
			if (dl != xSrc) a.movsdRR(dl, xSrc);
		} else {
			a.movsdMR(JitX64.mem(Asm.RBP, spillOff(l)), xSrc);
		}
	}

	// A constant that `===` compares by identity: undefined, null, booleans, symbols and objects (not a
	// number or string): the strict equality is then one 64-bit compare.
	// The function a CONST_VAL holds, else 0
	function constFnOf(id:Int):I64 {
		if (id < 0) return 0;
		var c = fn.insts[id];
		return c.op == SsaOp.CONST_VAL && Val.isFn(c.imm64) ? c.imm64 : (0 : I64);
	}

	function identityConstOf(id:Int):Bool {
		if (id < 0) return false;
		var c = fn.insts[id];
		if (c.op != SsaOp.CONST_VAL) return false;
		var t = Val.tagOf(c.imm64);
		return t == Val.T_SPEC || (t >= Val.T_FN && t <= Val.T_OBJ);
	}

	function checkTag(r:Int, negTag:Int) {
		a.movRR(8, Asm.R11, r);
		a.shiftI(Asm.SAR, 8, Asm.R11, 48);
		a.aluRI(Asm.CMP, 8, Asm.R11, -negTag);
	}

	function untagPtr(dst:Int, src:Int) {
		if (dst != src) a.movRR(8, dst, src);
		a.shiftI(Asm.SHL, 8, dst, 16);
		a.shiftI(Asm.SHR, 8, dst, 16);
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

	// r = the helpers table: one table for the process (JitA64.initHelpers), so a constant, not a frame
	// slot (callers do not pass it to a fast entry; the standard entry's RCX/R9 is ignored)
	@:access(hxmc.x64.Asm)
	function loadHelpers(r:Int) {
		a.ripPlaceholder = true;
		a.load(8, r, JitX64.mem(-1, 0));
		a.ripPlaceholder = false;
		a.b.len -= 4;
		a.labelRefs.push({at: a.b.len, label: poolLabel(JitA64.helpersTable.toI64())});
		a.b.u32(0);
	}

	// r <op>= [rip + constant v] (op: Asm.SUB, Asm.CMP, ...), the way Asm.leaLabel refers to a label
	@:access(hxmc.x64.Asm)
	function aluRipConst(op:Int, r:Int, v:I64) {
		a.ripPlaceholder = true;
		a.aluRM(op, 8, r, JitX64.mem(-1, 0));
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

	// d = the pointer in src, which must carry tag 0x10000 - negTag (4: object, 5: array, 6: function),
	// else jump to fail. Same as checkTag + untagPtr in 4 instructions instead of 7, but d is written
	// before the jump: only for a fail path that reads neither d nor (when d == src) src.
	// v - (tag << 48) is below 2^48 exactly when v's top 16 bits are the tag, and is then the pointer.
	function untagChecked(d:Int, src:Int, negTag:Int, fail:Int) {
		if (d != src) a.movRR(8, d, src);
		aluRipConst(Asm.SUB, d, (0x10000 - negTag : I64) << 48);
		aluRipConst(Asm.CMP, d, (1 : I64) << 48);
		a.jcc(CC.AE, fail);
	}

	// SsaLower's operations (see there): a result's register, an operand's (built in hint when not in
	// one), a deopt's label, untagging and compare-and-branch.
	inline function defReg(valId:Int):Int return gdst(valId);
	inline function useReg(valId:Int, hint:Int):Int return getGpr(valId, hint);
	inline function deoptLabel(ins:SsaInst):Int return deoptLabels[ins.deoptId];
	static inline function cc(c:Cond):CC {
		return switch c {
			case EQ: CC.E; case NE: CC.NE; case HS: CC.AE; case LO: CC.B; case MI: CC.S; case PL: CC.NS;
			case VS: CC.O; case VC: CC.NO; case HI: CC.A; case LS: CC.BE; case GE: CC.GE; case LT: CC.L;
			case GT: CC.G; case LE: CC.LE;
		}
	}
	// d = the pointer in s, whose tag is known to be 0x10000 - negTag
	function untagKnown(d:Int, s:Int, negTag:Int) {
		if (d != s) a.movRR(8, d, s);
		aluRipConst(Asm.SUB, d, (0x10000 - negTag : I64) << 48);
	}
	// to l if the 32 bits at [base + off] compare c with imm
	function branch32(c:Cond, base:Int, off:Int, imm:Int, l:Int) {
		a.aluMI(Asm.CMP, 4, JitX64.mem(base, off), imm);
		a.jcc(cc(c), l);
	}
	// to l if the low 32 bits of r compare c with imm
	function branch32RI(c:Cond, r:Int, imm:Int, l:Int) {
		a.aluRI(Asm.CMP, 4, r, imm);
		a.jcc(cc(c), l);
	}
	inline function load32(d:Int, base:Int, off:Int) a.load(4, d, JitX64.mem(base, off));
	inline function newLabel():Int return a.newLabel();
	inline function bind(l:Int) a.bind(l);
	inline function jump(l:Int) a.jmp(l);
	// Scratch registers (one here: hold one at a time): a pointer an op untags, a value it loads
	static inline var scratchPtr = Asm.RCX;
	static inline var scratchVal = Asm.RCX;
	// Where an operand not in a register is built when the op needs no particular one
	static inline var scratchUse = Asm.RAX;

	function callHelper(hid:Int) {
		loadHelpers(Asm.R11);
		a.callM(JitX64.mem(Asm.R11, hid * 8));
	}

	function saveCallerRegs():Int {
		var gprs = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
		var fprs = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
		var base = win ? 32 : 0;
		var total = ((base + (gprs.length + fprs.length) * 8) + 15) & ~15;
		a.aluRI(Asm.SUB, 8, Asm.RSP, total);
		var off = base;
		for (r in gprs) { a.store(8, JitX64.mem(Asm.RSP, off), r); off += 8; }
		for (f in fprs) { a.movsdMR(JitX64.mem(Asm.RSP, off), f); off += 8; }
		return total;
	}

	function restoreCallerRegs(total:Int) {
		var gprs = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
		var fprs = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
		var off = win ? 32 : 0;
		for (r in gprs) { a.load(8, r, JitX64.mem(Asm.RSP, off)); off += 8; }
		for (f in fprs) { a.movsdRM(f, JitX64.mem(Asm.RSP, off)); off += 8; }
		a.aluRI(Asm.ADD, 8, Asm.RSP, total);
	}

	// r1, r2: two strings, not the same one. Jumps to `equal` or `differ` when that is quick to tell: lengths
	// differ, both are interned (the intern table holds one string per content), or one code unit each in the
	// same encoding. Else to `slow` (the helper compares them). Clobbers R11 and RDX.
	function emitStrPairEq(r1:Int, r2:Int, equal:Int, differ:Int, slow:Int) {
		var notOne = a.newLabel(), u16 = a.newLabel(), cmpOne = a.newLabel();
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, JitX64.mem(Asm.R11, Val.STR_LEN));
		untagPtr(Asm.RDX, r2);
		a.aluRM(Asm.CMP, 4, Asm.R11, JitX64.mem(Asm.RDX, Val.STR_LEN));
		a.jcc(CC.NE, differ);
		a.aluRI(Asm.CMP, 4, Asm.R11, 1); a.jcc(CC.NE, notOne);
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, JitX64.mem(Asm.R11, Val.STR_FLAGS));
		a.aluRM(Asm.XOR, 4, Asm.R11, JitX64.mem(Asm.RDX, Val.STR_FLAGS));
		a.testRI(4, Asm.R11, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
		untagPtr(Asm.R11, r1);
		a.testMI(4, JitX64.mem(Asm.RDX, Val.STR_FLAGS), Val.STR_FLAG_UTF16); a.jcc(CC.NE, u16);
		a.movzx8(Asm.R11, JitX64.mem(Asm.R11, Val.STR_DATA));
		a.movzx8(Asm.RDX, JitX64.mem(Asm.RDX, Val.STR_DATA));
		a.jmp(cmpOne);
		a.bind(u16);
		a.movzx16(Asm.R11, JitX64.mem(Asm.R11, Val.STR_DATA));
		a.movzx16(Asm.RDX, JitX64.mem(Asm.RDX, Val.STR_DATA));
		a.bind(cmpOne);
		a.aluRR(Asm.CMP, 4, Asm.R11, Asm.RDX);
		a.jcc(CC.E, equal);
		a.jmp(differ);
		a.bind(notOne);
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, JitX64.mem(Asm.R11, Val.STR_FLAGS));
		a.aluRM(Asm.AND, 4, Asm.R11, JitX64.mem(Asm.RDX, Val.STR_FLAGS));
		a.testRI(4, Asm.R11, Val.STR_FLAG_INTERN);
		a.jcc(CC.NE, differ);
		a.jmp(slow);
	}

	// RDX = a Str*: continues with RDX a flat Latin-1 string (for a rope, its flat copy, made by the H_STR_FLAT
	// stub the first time), else (UTF-16) jumps to dl. Clobbers R11 and RAX.
	function emitStrLatin1(dl:Int) {
		var ropeL = a.newLabel(), back = a.newLabel();
		a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.STR_FLAGS));
		a.testRI(4, Asm.R11, Val.STR_FLAG_UTF16 | Val.STR_FLAG_ROPE); a.jcc(CC.NE, ropeL);
		a.bind(back);
		cold.push(() -> {
			var flatL = a.newLabel();
			a.bind(ropeL);
			a.testRI(4, Asm.R11, Val.STR_FLAG_UTF16); a.jcc(CC.NE, dl);
			a.load(8, Asm.R11, JitX64.mem(Asm.RDX, Val.STR_ROPE_R));
			a.testRR(8, Asm.R11, Asm.R11); a.jcc(CC.E, flatL);
			a.movRR(8, Asm.R11, Asm.RDX);
			loadHelpers(Asm.RAX);
			a.callM(JitX64.mem(Asm.RAX, JitA64.H_STR_FLAT * 8));
			a.movRR(8, Asm.RDX, Asm.R11);
			a.jmp(back);
			a.bind(flatL);
			a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, Val.STR_ROPE_L));
			a.jmp(back);
		});
	}

	function checkExc() {
		aluRipConst(Asm.CMP, Asm.RAX, Val.EXC());
		a.jcc(CC.E, excTarget());
	}

	function excTarget():Int {
		if (curExcL == excLabel && curInTry) excUnsafe = true;
		return curExcL;
	}

	inline function noteColdExc() {
		if (trackExc) while (coldExc.length < cold.length) {
			coldExc.push(curExcL);
			coldInTry.push(curInTry);
		}
	}

	function emitPhiCopies(fromBlk:Int, toBlk:Int) {
		var tb = fn.blocks[toBlk];
		if (tb.phis.length == 0) return;
		var pi = tb.preds.indexOf(fromBlk);
		if (pi < 0) return;

		var gMoves:Array<{dst:Int, src:Int}> = [];
		var fMoves:Array<{dst:Int, src:Int}> = [];
		var rematMoves:Array<{dst:Int, valId:Int, isFpr:Bool}> = [];
		for (phi in tb.phis) {
			var srcId = phi.args[pi];
			var dl = fn.loc[phi.id];
			var sl = fn.loc[srcId];
			if (dl == sl) continue;
			if (sl == SsaRegAlloc.LOC_REMAT) {
				rematMoves.push({dst: dl, valId: srcId, isFpr: phi.rep == SsaRep.F64});
			} else if (phi.rep == SsaRep.F64) {
				fMoves.push({dst: dl, src: sl});
			} else {
				gMoves.push({dst: dl, src: sl});
			}
		}

		function runMoves(moves:Array<{dst:Int, src:Int}>, isFpr:Bool) {
			function emitOne(d:Int, s:Int) {
				if (isFpr) {
					if (d >= 0 && s >= 0) a.movsdRR(Asm.XMM0 + d, Asm.XMM0 + s);
					else if (d >= 0) a.movsdRM(Asm.XMM0 + d, JitX64.mem(Asm.RBP, spillOff(s)));
					else if (s >= 0) a.movsdMR(JitX64.mem(Asm.RBP, spillOff(d)), Asm.XMM0 + s);
					else { a.movsdRM(Asm.XMM0, JitX64.mem(Asm.RBP, spillOff(s))); a.movsdMR(JitX64.mem(Asm.RBP, spillOff(d)), Asm.XMM0); }
				} else {
					if (d >= 0 && s >= 0) a.movRR(8, d, s);
					else if (d >= 0) a.load(8, d, JitX64.mem(Asm.RBP, spillOff(s)));
					else if (s >= 0) a.store(8, JitX64.mem(Asm.RBP, spillOff(d)), s);
					else { a.load(8, Asm.RAX, JitX64.mem(Asm.RBP, spillOff(s))); a.store(8, JitX64.mem(Asm.RBP, spillOff(d)), Asm.RAX); }
				}
			}
			var tmpReg = isFpr ? 1 : Asm.R11; // XMM1 or R11 (never used for spill-to-spill!)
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
					emitOne(m.dst, m.src);
				} else {
					var s = moves[0].src;
					emitOne(tmpReg, s);
					for (m in moves) if (m.src == s) m.src = tmpReg;
				}
			}
		}

		runMoves(gMoves, false);
		runMoves(fMoves, true);
		for (rm in rematMoves) {
			if (rm.isFpr) {
				if (rm.dst >= 0) emitRematFpr(Asm.XMM0 + rm.dst, rm.valId);
				else { emitRematFpr(Asm.XMM0, rm.valId); a.movsdMR(JitX64.mem(Asm.RBP, spillOff(rm.dst)), Asm.XMM0); }
			} else {
				if (rm.dst >= 0) emitRematGpr(rm.dst, rm.valId);
				else { emitRematGpr(Asm.RAX, rm.valId); a.store(8, JitX64.mem(Asm.RBP, spillOff(rm.dst)), Asm.RAX); }
			}
		}
	}

	// The live PARAMs when this function can have a fast entry, else null. Their values arrive in
	// registers and are moved before the entry block runs, which is only right when nothing ahead of
	// a PARAM there holds a PARAM's register (the entry block is not a loop header).
	function fastEntryParams():Array<SsaInst> {
		var p = fn.p;
		if (win || p.argCount > FAST_ARGS.length || p.virtualArgs || fn.osrPc >= 0) return null;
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

	// Parallel GPR moves (registers >= 0, spill slots < 0; no slot-to-slot move), cycles broken with tmp
	function runGprMoves(moves:Array<{dst:Int, src:Int}>, tmp:Int) {
		function emitOne(d:Int, s:Int) {
			if (d >= 0 && s >= 0) a.movRR(8, d, s);
			else if (d >= 0) a.load(8, d, JitX64.mem(Asm.RBP, spillOff(s)));
			else a.store(8, JitX64.mem(Asm.RBP, spillOff(d)), s);
		}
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
				emitOne(m.dst, m.src);
			} else {
				var s = moves[0].src;
				emitOne(tmp, s);
				for (m in moves) if (m.src == s) m.src = tmp;
			}
		}
	}

	function emit():Ptr {
		var p = fn.p;
		var nb = fn.blocks.length;
		blkLabels = [for (_ in 0...nb) a.newLabel()];
		deoptLabels = [for (_ in 0...fn.deopts.length) a.newLabel()];
		epiLabel = a.newLabel();
		excLabel = a.newLabel();
		curExcL = excLabel;
		trackExc = p.hasCatch;
		var excTramps:Array<SsaInst> = [];
		var excTrampL:Array<Int> = [];

		var params = fastEntryParams();
		fastEntry = params != null;
		fastEntryLabel = a.newLabel();

		// Standard entry (FM_ENTRY, RDI = regs[]): the live parameters into their fast-entry registers
		if (fastEntry) {
			for (pi in params) if (pi.imm != p.thisReg) a.load(8, FAST_ARGS[pi.imm], JitX64.mem(Asm.RDI, pi.imm * 8));
			for (pi in params) if (pi.imm == p.thisReg) a.load(8, FAST_THIS, JitX64.mem(Asm.RDI, pi.imm * 8));
			a.bind(fastEntryLabel);
		}

		// ---- Prologue ----
		// Save RBP plus ONLY actually-used callee GPRs (R12/R13/R14/R15/RBX)!
		var usedCallee = fn.usedCalleeGprs;
		var nPushed = usedCallee.length + (win ? 2 : 0);
		this.slotBase = -(nPushed + 1) * 8;
		a.push(Asm.RBP);
		a.movRR(8, Asm.RBP, Asm.RSP);
		for (r in usedCallee) a.push(r);
		if (win) {
			a.push(Asm.RSI);
			a.push(Asm.RDI);
		}
		// Keep RSP 16-byte aligned: ret(8) + rbp(8) + nPushed*8 + subBytes == 0 (mod 16)
		var spillBytes = ((fn.spillCount * 8) + 15) & ~15;
		var baseLocals = (win ? 72 : 40) + spillBytes;
		var subBytes = baseLocals + (((nPushed * 8 + baseLocals) & 15) != 0 ? 8 : 0);
		a.aluRI(Asm.SUB, 8, Asm.RSP, subBytes);

		if (win) {
			a.store(8, JitX64.mem(Asm.RBP, slotRegs()), Asm.RCX);
			a.store(8, JitX64.mem(Asm.RBP, slotFn()), Asm.RDX);
			a.store(8, JitX64.mem(Asm.RBP, slotGlob()), Asm.R8);
		} else {
			if (!fastEntry) a.store(8, JitX64.mem(Asm.RBP, slotRegs()), Asm.RDI);
			a.store(8, JitX64.mem(Asm.RBP, slotFn()), Asm.RSI);
			a.store(8, JitX64.mem(Asm.RBP, slotGlob()), Asm.RDX);
		}

		// Stack overflow guard (skip on leaf functions!)
		var hasJsCall = false;
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				switch ins.op {
					case SsaOp.CALL_IC | SsaOp.CALL_NEW_IC | SsaOp.GET_PROP_IC | SsaOp.SET_PROP_IC | SsaOp.GET_ELEM_IC | SsaOp.SET_ELEM_IC:
						hasJsCall = true; break;
					case _:
				}
			}
			if (hasJsCall) break;
		}
		if (hasJsCall) {
			var ovfL = a.newLabel();
			loadHelpers(Asm.R11);
			a.aluRM(Asm.CMP, 8, Asm.RSP, JitX64.mem(Asm.R11, JitA64.H_CONST_REG_LIMIT * 8));
			a.jcc(CC.B, ovfL);
			cold.push(() -> {
				a.bind(ovfL);
				callHelper(JitA64.H_STACK_OVF);
				a.jmp(excLabel);
			});
		}
		// Fast entry: the parameters from their registers to where the allocator put them
		if (fastEntry) {
			var moves:Array<{dst:Int, src:Int}> = [];
			for (pi in params) {
				var src = pi.imm == p.thisReg ? FAST_THIS : FAST_ARGS[pi.imm];
				if (fn.loc[pi.id] != src) moves.push({dst: fn.loc[pi.id], src: src});
			}
			runGprMoves(moves, Asm.R11);
		}

		noteColdExc();
		var blkOffs:Array<Int> = SsaBuilder.printCode ? SsaArr.ints(fn.blocks.length, -1) : null;
		// ---- Emit RPO blocks ----
		var prevBid = -1;
		var prevFallthrough = false;
		for (ri in 0...fn.rpo.length) {
			var bid = fn.rpo[ri];
			var b = fn.blocks[bid];
			var nextBid = ri + 1 < fn.rpo.length ? fn.rpo[ri + 1] : -1;
			a.bind(blkLabels[bid]);
			if (blkOffs != null) blkOffs[bid] = a.b.len;
			curInTry = b.inTry;
			wbObj0 = -1; wbObj1 = -1;
			if (!prevFallthrough || b.preds.length != 1 || b.preds[0] != prevBid) lastSelectCondId = -1;
			var lastLive:SsaInst = null;
			for (ins in b.insts) if (!ins.dead) lastLive = ins;
			var fusedGsId = -1;
			var shapeInScratch = false;
			if (b.term == SsaTerm.BRANCH_OBJ_SHAPE && lastLive != null && lastLive.id == b.termA && lastLive.op == SsaOp.GUARD_OBJ_SHAPES && lastLive.sids != null) {
				if (lastLive.sids.length == 2 && (lastLive.sids[0] == b.termCmp || lastLive.sids[1] == b.termCmp)) {
					fusedGsId = lastLive.id;
				} else if (lastLive.sids.length >= 3) {
					shapeInScratch = true;
				}
			}
			fusedBool = -1;
			if (b.term == SsaTerm.BRANCH_BOOL && lastLive != null && lastLive.id == b.termA
				&& (lastLive.op == SsaOp.IS_NULLISH || lastLive.op == SsaOp.IS_UNDEF || lastLive.op == SsaOp.IS_NULL || lastLive.op == SsaOp.INSTANCEOF_FAST)
				&& soleUseIsTerm(lastLive.id)) {
				fusedBool = lastLive.id;
			}
			// Two adjacent epoch guards (globals and shapes) with one deopt: one 64-bit compare of both counters
			epochMates = null;
			var epochSkip:Map<Int, Bool> = null;
			var prevLive:SsaInst = null;
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (prevLive != null && ins.op == SsaOp.GUARD_GLOB_EPOCH && prevLive.op == SsaOp.GUARD_GLOB_EPOCH && ins.imm2 != prevLive.imm2
					&& ins.deoptId == prevLive.deoptId && (epochSkip == null || !epochSkip.exists(prevLive.id))) {
					if (epochMates == null) { epochMates = new Map(); epochSkip = new Map(); }
					epochMates.set(prevLive.id, ins);
					epochSkip.set(ins.id, true);
				}
				prevLive = ins;
			}
			ctorProtoGuard = null;
			for (ins in b.insts) {
				if (ins.id == fusedGsId || ins.id == fusedBool) continue;
				if (epochSkip != null && epochSkip.exists(ins.id)) continue;
				if (ins.op != SsaOp.SELECT) lastSelectCondId = -1;
				var cpg = ctorProtoGuard;
				switch ins.op {
					case SsaOp.GUARD_CTOR_PROTO: ctorProtoGuard = ins;
					case SsaOp.CONST_VAL | SsaOp.CONST_I32 | SsaOp.GUARD_FN_PID | SsaOp.GUARD_EPOCH | SsaOp.GUARD_GLOB_EPOCH | SsaOp.NOP:
					case _: ctorProtoGuard = null;
				}
				if (ins.op == SsaOp.ALLOC_CTOR_OBJ) knownCtorProto = cpg != null && cpg.a == ins.a ? cpg.imm64 : (0 : I64);
				if (ins.callSaves != null) {
					for (cs in ins.callSaves) {
						var off = spillOff(-((cs >>> 8) + 1));
						var r = cs & 0x7F;
						if ((cs & 0x80) != 0) a.movsdMR(JitX64.mem(Asm.RBP, off), r) else a.store(8, JitX64.mem(Asm.RBP, off), r);
					}
				}
				var exD = SsaOp.excDeoptOf(ins);
				if (exD >= 0 && !ins.dead && fn.deopts[exD].used) {
					curExcL = a.newLabel();
					excTramps.push(ins);
					excTrampL.push(curExcL);
				}
				emitInst(ins);
				noteColdExc();
				curExcL = excLabel;
				if (ins.callSaves != null) {
					for (cs in ins.callSaves) {
						var off = spillOff(-((cs >>> 8) + 1));
						var r = cs & 0x7F;
						if ((cs & 0x80) != 0) a.movsdRM(r, JitX64.mem(Asm.RBP, off)) else a.load(8, r, JitX64.mem(Asm.RBP, off));
					}
				}
				if (ins.op == SsaOp.ALLOC_CTOR_OBJ || ins.op == SsaOp.NEW_OBJ_H || ins.op == SsaOp.NEW_ARR_H || ins.op == SsaOp.NEW_CELL_H) {
					wbObj0 = ins.id; wbObj1 = -1;
				} else if ((ins.op == SsaOp.GUARD_OBJ_SHAPE || ins.op == SsaOp.GUARD_OBJ_SHAPES || ins.op == SsaOp.GUARD_ARR || ins.op == SsaOp.MOV) && (ins.a == wbObj0 || ins.a == wbObj1)) {
					wbObj1 = wbObj0; wbObj0 = ins.id;
				} else if (SsaOp.isCall(ins.op)) {
					wbObj0 = -1; wbObj1 = -1;
				}
			}
			var isDirectFall = b.term == SsaTerm.JUMP && b.termT0 == nextBid && (nextBid < 0 || fn.blocks[nextBid].phis.length == 0);
			emitTerm(b, nextBid, ri, fusedGsId, shapeInScratch);
			noteColdExc();
			prevBid = bid;
			prevFallthrough = isDirectFall;
		}

		// ---- Exception exit (cold: a return in the last block falls into the epilogue) ----
		cold.push(() -> {
			a.bind(excLabel);
			movI64(Asm.RAX, Val.EXC());
			a.jmp(epiLabel);
		});

		// ---- Epilogue ----
		a.bind(epiLabel);
		// (from RBP: a deopt stub may have left its register file on the stack)
		a.lea(8, Asm.RSP, JitX64.mem(Asm.RBP, -nPushed * 8));
		if (win) {
			a.pop(Asm.RDI);
			a.pop(Asm.RSI);
		}
		var ri2 = usedCallee.length - 1;
		while (ri2 >= 0) { a.pop(usedCallee[ri2]); ri2--; }
		a.pop(Asm.RBP);
		a.ret();

		// ---- Cold stubs ----
		var ci = 0;
		while (ci < cold.length) {
			if (trackExc) {
				noteColdExc(); // (stubs the one before asked for)
				curExcL = coldExc[ci];
				curInTry = coldInTry[ci];
			}
			cold[ci]();
			ci++;
		}
		curExcL = excLabel;
		curInTry = false;
		if (excUnsafe) {
			if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-fail] ${p.name}#${p.id}: an exception inside a try has no way to its handler\n');
			return Ptr.nil();
		}
		// An exception inside a try: the values the call kept in caller-saved registers are back where its
		// snapshot reads them, then on to the handler (H_DEOPT_CATCH)
		for (ti in 0...excTramps.length) {
			var ins = excTramps[ti];
			a.bind(excTrampL[ti]);
			if (ins.callSaves != null) {
				for (cs in ins.callSaves) {
					var off = spillOff(-((cs >>> 8) + 1));
					var r = cs & 0x7F;
					if ((cs & 0x80) != 0) a.movsdRM(r, JitX64.mem(Asm.RBP, off)) else a.load(8, r, JitX64.mem(Asm.RBP, off));
				}
			}
			a.jmp(deoptLabels[ins.excDeopt]);
		}

		// ---- Shared cold deopt stubs (normal H_DEOPT + inlined chain H_DEOPT_INLINE) ----
		function storeDeoptVal(vid:Int, baseReg:Int, byteOff:Int) {
			var ins = fn.insts[vid];
			switch ins.op {
				case SsaOp.CONST_I32:
					movI64(Asm.RAX, Val.ofInt(ins.imm));
					a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
					return;
				case SsaOp.CONST_F64 | SsaOp.CONST_VAL:
					movI64(Asm.RAX, ins.imm64);
					a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
					return;
				case _:
			}
			var rep = ins.rep;
			if (rep == SsaRep.F64) {
				var fx = getFpr(vid, Asm.XMM0);
				var notNan = a.newLabel(), doneF = a.newLabel();
				a.ucomisdRR(fx, fx);
				a.jcc(CC.NP, notNan);
				movI64(Asm.RAX, Val.CANON_NAN());
				a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
				a.jmp(doneF);
				a.bind(notNan);
				a.movsdMR(JitX64.mem(baseReg, byteOff), fx);
				a.bind(doneF);
			} else if (rep == SsaRep.I32) {
				getGprIn(vid, Asm.RAX);
				a.movRR(4, Asm.RAX, Asm.RAX);
				boxIntTag(Asm.RAX);
				a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
			} else if (rep == SsaRep.BOOL) {
				getGprIn(vid, Asm.RCX);
				movI64(Asm.RAX, Val.FALSE());
				movI64(Asm.RDX, Val.TRUE());
				a.testRR(4, Asm.RCX, Asm.RCX);
				a.cmovRR(CC.NE, 8, Asm.RAX, Asm.RDX);
				a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
			} else {
				getGprIn(vid, Asm.RAX);
				a.store(8, JitX64.mem(baseReg, byteOff), Asm.RAX);
			}
		}

		function emitVirtObjsMat(dList:Array<SsaDeopt>, dstBases:Array<Int>, dstBaseOffs:Array<Int>) {
			var groups:Array<{vo:SsaVirtObj, targets:Array<{base:Int, off:Int, vreg:Int, slot:Int}>}> = [];
			var gIdx:Map<Int, Int> = new Map();
			for (di in 0...dList.length) {
				var d = dList[di];
				if (d.virtObjs == null) continue;
				for (vo in d.virtObjs) {
					var gi = gIdx.exists(vo.matId) ? gIdx.get(vo.matId) : -1;
					if (gi < 0) {
						gi = groups.length;
						gIdx.set(vo.matId, gi);
						groups.push({vo: vo, targets: []});
					}
					if (vo.deoptSlotIdx >= 0) {
						groups[gi].targets.push({base: dstBases[di], off: dstBaseOffs[di], vreg: d.vregs[vo.deoptSlotIdx], slot: vo.deoptSlotIdx});
					} else if (vo.deoptSlotIdx == -2) {
						groups[gi].targets.push({base: dstBases[di], off: dstBaseOffs[di], vreg: -1, slot: d.vals.length + 1});
					}
				}
			}
			if (groups.length == 0) return;
			var scratchSlots = 0;
			for (g in groups) scratchSlots += 1 + g.vo.fieldVals.length;
			var matBytes = ((scratchSlots * 8) + 15) & ~15;
			var winExtra = win ? 48 : 0; // 32B shadow + 16B stack args (5th & 6th args)
			var sd = matBytes + winExtra;
			a.aluRI(Asm.SUB, 8, Asm.RSP, sd);
			// Pass 1: save ALL non-nested virtObj inputs BEFORE any H_MAT_OBJ call!
			var curSlot = 0;
			var voOffs:Array<Int> = [];
			for (gi in 0...groups.length) {
				var g = groups[gi];
				var vo = g.vo;
				voOffs.push(curSlot);
				if (vo.isCtor && vo.ntValId >= 0) storeDeoptVal(vo.ntValId, Asm.RSP, winExtra + curSlot * 8)
				else { a.movRI(4, Asm.RAX, 0); a.store(8, JitX64.mem(Asm.RSP, winExtra + curSlot * 8), Asm.RAX); }
				curSlot++;
				for (fi in 0...vo.fieldVals.length) {
					var fv = vo.fieldVals[fi];
					if (fv >= 0) {
						storeDeoptVal(fv, Asm.RSP, winExtra + curSlot * 8);
					} else if (fv <= -10) {
						var innerMatId = -fv - 10;
						if (gIdx.exists(innerMatId)) {
							groups[gIdx.get(innerMatId)].targets.push({base: -1, off: 0, vreg: -1, slot: curSlot});
						}
					}
					curSlot++;
				}
			}
			// Pass 2: call H_MAT_OBJ ONCE per unique matId (inner before outer) and store result into every aliased slot!
			for (gi in 0...groups.length) {
				var g = groups[gi];
				var vo = g.vo;
				var off = voOffs[gi];
				if (win) {
					a.load(8, Asm.RCX, JitX64.mem(Asm.RSP, winExtra + off * 8));
					a.movRI(4, Asm.RDX, vo.isCtor ? 1 : 0);
					movI64(Asm.R8, vo.shapePtr);
					a.movRI(4, Asm.R9, vo.shapeId);
					a.lea(8, Asm.RAX, JitX64.mem(Asm.RSP, winExtra + (off + 1) * 8));
					a.store(8, JitX64.mem(Asm.RSP, 32), Asm.RAX);
					a.movRI(4, Asm.RAX, vo.fieldVals.length);
					a.store(8, JitX64.mem(Asm.RSP, 40), Asm.RAX);
				} else {
					a.load(8, Asm.RDI, JitX64.mem(Asm.RSP, off * 8));
					a.movRI(4, Asm.RSI, vo.isCtor ? 1 : 0);
					movI64(Asm.RDX, vo.shapePtr);
					a.movRI(4, Asm.RCX, vo.shapeId);
					a.lea(8, Asm.R8, JitX64.mem(Asm.RSP, (off + 1) * 8));
					a.movRI(4, Asm.R9, vo.fieldVals.length);
				}
				callHelper(JitA64.H_MAT_OBJ);
				for (t in g.targets) {
					if (t.base == -1) {
						a.store(8, JitX64.mem(Asm.RSP, winExtra + t.slot * 8), Asm.RAX);
					} else {
						var targetByteOff = t.base == R_REGS ? t.vreg * 8 : (sd + t.off + t.slot * 8);
						a.store(8, JitX64.mem(t.base, targetByteOff), Asm.RAX);
					}
				}
			}
			a.aluRI(Asm.ADD, 8, Asm.RSP, sd);
		}

		inStub = true;
		var lazyRegsLabel = -1;
		for (d in fn.deopts) {
			if (!d.used) continue;
			a.bind(deoptLabels[d.id]);
			a.store(8, JitX64.mem(Asm.RBP, slotRbx()), R_REGS);
			if (fastEntry) {
				// entered without a register file: the interpreter's goes on the stack, locals undefined
				if (lazyRegsLabel < 0) lazyRegsLabel = a.newLabel();
				a.b.u8(0xe8); // call lazyRegs (shared below)
				a.labelRefs.push({at: a.b.len, label: lazyRegsLabel});
				a.b.u32(0);
			} else {
				a.load(8, R_REGS, JitX64.mem(Asm.RBP, slotRegs()));
			}
			if (d.parentDeoptId < 0) {
				for (i in 0...d.vregs.length) {
					if (d.vals[i] >= 0) storeDeoptVal(d.vals[i], R_REGS, d.vregs[i] * 8);
				}
				if (d.virtObjs != null) emitVirtObjsMat([d], [R_REGS], [0]);
				a.movRR(8, argReg(0), R_REGS);
				a.load(8, argReg(1), JitX64.mem(Asm.RBP, slotFn()));
				a.movRI(4, argReg(2), d.pc);
				a.movRI(4, argReg(3), d.catchReg >= 0 ? p.id | ((fn.osrPc + 1) << 20) : p.id);
				callHelper(d.catchReg >= 0 ? JitA64.H_DEOPT_CATCH : JitA64.H_DEOPT);
				a.load(8, R_REGS, JitX64.mem(Asm.RBP, slotRbx()));
				if (d.catchReg >= 0 && fn.osrPc >= 0) {
					// (back at this body's loop header: every live register is in regs again)
					aluRipConst(Asm.CMP, Asm.RAX, helder.js.Vm.REENTER());
					a.jcc(CC.E, blkLabels[0]);
				}
				a.jmp(epiLabel);
			} else {
				var inl:Array<SsaDeopt> = [];
				var cur = d;
				while (cur.parentDeoptId >= 0) {
					inl.push(cur);
					cur = fn.deopts[cur.parentDeoptId];
				}
				var rootD = cur;
				for (i in 0...rootD.vregs.length) {
					if (rootD.vals[i] >= 0) storeDeoptVal(rootD.vals[i], R_REGS, rootD.vregs[i] * 8);
				}
				var descs:Array<SsaDeoptFrameDesc> = [];
				var totalSlots = 0;
				for (f in inl) {
					var vOff = totalSlots;
					totalSlots += f.vals.length;
					var fOff = totalSlots++;
					var tOff = f.isCtor ? totalSlots++ : -1;
					descs.push(new SsaDeoptFrameDesc(f.protoId, f.pc, f.vregs.copy(), f.retVreg, f.isCtor, vOff, fOff, tOff));
				}
				var chainId = SsaDeoptChain.register(p.id, rootD.pc, descs);
				var bufBytes = ((totalSlots * 8) + 15) & ~15;
				var sd = bufBytes + (win ? 32 : 0);
				var boff = win ? 32 : 0;
				if (sd > 0) a.aluRI(Asm.SUB, 8, Asm.RSP, sd);
				var anyVirt = rootD.virtObjs != null;
				for (fi in 0...inl.length) {
					var f = inl[fi];
					var fd = descs[fi];
					if (f.virtObjs != null) anyVirt = true;
					for (j in 0...f.vals.length) {
						if (f.vals[j] >= 0) storeDeoptVal(f.vals[j], Asm.RSP, boff + (fd.valsOff + j) * 8);
					}
					storeDeoptVal(f.fnValId, Asm.RSP, boff + fd.fnOff * 8);
					if (f.isCtor && f.ctorThisValId >= 0) storeDeoptVal(f.ctorThisValId, Asm.RSP, boff + fd.thisOff * 8);
				}
				if (anyVirt) {
					var dList:Array<SsaDeopt> = [rootD];
					var dBases:Array<Int> = [R_REGS];
					var dOffs:Array<Int> = [0];
					for (fi in 0...inl.length) {
						dList.push(inl[fi]);
						dBases.push(Asm.RSP);
						dOffs.push(boff + descs[fi].valsOff * 8);
					}
					emitVirtObjsMat(dList, dBases, dOffs);
				}
				a.movRR(8, argReg(0), R_REGS);
				a.load(8, argReg(1), JitX64.mem(Asm.RBP, slotFn()));
				a.lea(8, argReg(2), JitX64.mem(Asm.RSP, boff));
				a.movRI(4, argReg(3), chainId);
				callHelper(JitA64.H_DEOPT_INLINE);
				if (sd > 0) a.aluRI(Asm.ADD, 8, Asm.RSP, sd);
				a.load(8, R_REGS, JitX64.mem(Asm.RBP, slotRbx()));
				a.jmp(epiLabel);
			}
		}
		inStub = false;
		if (lazyRegsLabel >= 0) {
			// called by a deopt stub: a register file on the stack (left there: the epilogue restores RSP
			// from RBP) in R_REGS, its locals undefined
			a.bind(lazyRegsLabel);
			a.pop(Asm.R11);
			a.aluRI(Asm.SUB, 8, Asm.RSP, (p.numRegs * 8 + 15) & ~15);
			a.movRR(8, R_REGS, Asm.RSP);
			if (p.localCount > 0) movI64(Asm.RAX, Val.UNDEF());
			for (li in 0...p.localCount) a.store(8, JitX64.mem(R_REGS, li * 8), Asm.RAX);
			a.jmpR(Asm.R11);
		}

		emitConstPool();
		a.finish(0);
		alignConstPool();
		a.patchLabelRefs();
		var ptr = JitMem.emitRawBytes(a.b.b, a.b.len);
		if (!ptr.isNull()) {
			p.jitCodeBytes += a.b.len;
			JitA64.totalCodeBytes += a.b.len;
			var fastOff = fastEntry ? a.labelPos(fastEntryLabel) : -1;
			// FM_FAST_ENTRY follows once this code is installed (JitA64.syncFastEntry); not for an OSR body
			if (fn.osrPc < 0) {
				p.t2Code = ptr;
				p.t2Fast = fastEntry ? ptr.add(fastOff) : Ptr.nil();
			}
			SsaBuilder.dumpOptCode(p, "T2", "x64", ptr, a.b.b, a.b.len, fn.spillCount, fastOff, blkOffs);
			SsaBuilder.recordJitMap(p, "T2", ptr, a.b.len);
		}
		return ptr;
	}

	// zext[v]: the I32 value v is held with its upper 32 bits zero, so it can index memory as is.
	// x86-64 zeroes them on every 32-bit register write; these ops end with one (CONST_I32 and
	// its remat are `mov r32, imm`), and spills, reloads and phi moves copy all 64 bits.
	// TO_I32_TRUNC and the truncating LOAD_ARR_INT_HOLEY_I32 keep the tag or a sign there.
	var zext:Array<Bool>;

	function computeZext() {
		var n = fn.insts.length;
		zext = SsaArr.bools(n);
		// Uses that read an I32 operand's upper half as zero (they test zext[] or index memory).
		var demand = SsaArr.bools(n);
		for (ins in fn.insts) {
			if (ins.dead) continue;
			if (ins.args != null) for (x in ins.args) if (x >= 0) demand[x] = true;
			switch ins.op {
				case SsaOp.BOX_I32:
					demand[ins.a] = true;
				case SsaOp.LOAD_ARR_F64 | SsaOp.LOAD_ARR_HOLEY | SsaOp.LOAD_ARR_HOLEY_DBL | SsaOp.LOAD_ARR_I32
					| SsaOp.LOAD_ARR_INT_HOLEY | SsaOp.LOAD_ARR_INT_HOLEY_I32 | SsaOp.LOAD_ARR_VAL | SsaOp.LOAD_ARR_I32_HOLEY
					| SsaOp.STORE_ARR_F64 | SsaOp.STORE_ARR_I32 | SsaOp.STORE_ARR_INT_HOLEY | SsaOp.STORE_ARR_VAL | SsaOp.STORE_ARR_I32_HOLEY:
					if (ins.b >= 0) demand[ins.b] = true;
				default:
			}
		}
		var phis:Array<SsaInst> = [];
		for (ins in fn.insts) {
			if (ins.dead || ins.rep != SsaRep.I32) continue;
			zext[ins.id] = switch ins.op {
				case SsaOp.ADD_I32 | SsaOp.SUB_I32 | SsaOp.ADD_I32_OVF | SsaOp.SUB_I32_OVF | SsaOp.MUL_I32 | SsaOp.MUL_I32_OVF
					| SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32 | SsaOp.NEG_I32_OVF | SsaOp.BNOT_I32
					| SsaOp.MIN_I32 | SsaOp.MAX_I32 | SsaOp.LOAD_ARR_LEN | SsaOp.LOAD_ARR_I32 | SsaOp.LOAD_ARR_I32_HOLEY | SsaOp.CONST_I32:
					true;
				case SsaOp.UNBOX_I32:
					// the int path keeps the tag in the upper half unless a use needs it zero or the
					// value moves to another register anyway (see the UNBOX_I32 case)
					demand[ins.id] || (fn.loc[ins.a] >= 0 && fn.loc[ins.a] != fn.loc[ins.id]);
				case SsaOp.SHL_I32 | SsaOp.SAR_I32:
					// a constant count of 0 (mod 32) emits nothing
					var bi = fn.insts[ins.b];
					bi.op != SsaOp.CONST_I32 || (bi.imm & 31) != 0;
				case SsaOp.LOAD_ARR_INT_HOLEY_I32:
					ins.imm == 0;
				case SsaOp.PHI:
					phis.push(ins);
					ins.args != null;
				default:
					false;
			}
		}
		var changed = true;
		while (changed) {
			changed = false;
			for (phi in phis) {
				if (!zext[phi.id]) continue;
				for (x in phi.args) if (x < 0 || !zext[x]) { zext[phi.id] = false; changed = true; break; }
			}
		}
	}

	// Register holding I32 value v zero-extended, to index memory: v's own when zext, else scratch.
	function idxGpr(v:Int, scratch:Int):Int {
		if (zext[v]) return getGpr(v, scratch);
		getGprIn(v, scratch);
		a.movRR(4, scratch, scratch);
		return scratch;
	}

	// d = a <op> b for a 32-bit ALU op (op -1: imul), computed in d's register:
	// a constant b folds to an immediate, a spilled b to a memory operand.
	function emitAlu32(ins:SsaInst, op:Int) {
		var d = gdst(ins.id);
		var bi = fn.insts[ins.b];
		var lb = fn.loc[ins.b];
		if (lb == d && ins.a != ins.b) {
			// commutative op whose result took b's register (SsaRegAlloc.coalesceSrc): d = b <op> a,
			// a spilled a read as a memory operand
			var la = fn.loc[ins.a];
			if (la < 0 && la != SsaRegAlloc.LOC_REMAT) {
				var m = JitX64.mem(Asm.RBP, spillOff(la));
				if (op >= 0) a.aluRM(op, 4, d, m) else a.imulRM(4, d, m);
			} else {
				var ra = getGpr(ins.a, Asm.RCX);
				if (op >= 0) a.aluRR(op, 4, d, ra) else a.imulRR(4, d, ra);
			}
		} else if (bi.op == SsaOp.CONST_I32 && op >= 0) {
			getGprIn(ins.a, d);
			a.aluRI(op, 4, d, bi.imm);
		} else if (bi.op == SsaOp.CONST_I32) {
			var ra = getGpr(ins.a, d);
			a.imulRRI(4, d, ra, bi.imm);
		} else if (lb >= 0 || lb == SsaRegAlloc.LOC_REMAT) {
			var r2 = getGpr(ins.b, Asm.RCX);
			getGprIn(ins.a, d);
			if (op >= 0) a.aluRR(op, 4, d, r2) else a.imulRR(4, d, r2);
		} else {
			getGprIn(ins.a, d);
			var m = JitX64.mem(Asm.RBP, spillOff(lb));
			if (op >= 0) a.aluRM(op, 4, d, m) else a.imulRM(4, d, m);
		}
	}

	function emitInst(ins:SsaInst) {
		if (SsaLower.emit(this, ins)) return;
		var p = fn.p;
		switch ins.op {
			case SsaOp.NOP:

			case SsaOp.PARAM:
				if (fastEntry) return; // moved in the prologue
				var d = gdst(ins.id);
				a.load(8, Asm.R11, JitX64.mem(Asm.RBP, slotRegs()));
				a.load(8, d, JitX64.mem(Asm.R11, ins.imm * 8));
				putGpr(ins.id, d);

			case SsaOp.CONST_I32:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				a.movRI(4, Asm.RAX, ins.imm);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.CONST_F64:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				movI64(Asm.RAX, ins.imm64);
				a.movqXR(Asm.XMM0, Asm.RAX);
				putFpr(ins.id, Asm.XMM0);

			case SsaOp.CONST_VAL:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				movI64(Asm.RAX, ins.imm64);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.UNBOX_I32:
				var d = gdst(ins.id);
				var rs = getGpr(ins.a, d);
				if (ins.imm2 == 1) {
					// an int by its field's type (SsaOpt: Heap.fieldTypes)
					if (rs != d || zext[ins.id]) a.movRR(4, d, rs);
				} else {
					var got = a.newLabel();
					unboxI32(d, deoptLabels[ins.deoptId], got, rs, zext[ins.id]);
					a.bind(got);
				}
				putGpr(ins.id, d);

			case SsaOp.UNBOX_F64:
				var src = getGpr(ins.a, Asm.RAX);
				var xd = xdst(ins.id);
				var isInt = a.newLabel(), got = a.newLabel();
				cmpTmin(src);
				a.jcc(CC.AE, isInt);
				a.movqXR(xd, src);
				a.bind(got);
				putFpr(ins.id, xd);
				cold.push(() -> {
					a.bind(isInt);
					cmpTint(src);
					a.jcc(CC.B, deoptLabels[ins.deoptId]);
					a.cvtsi2sd(4, xd, src);
					a.jmp(got);
				});

			case SsaOp.TO_I32_TRUNC:
				var d = gdst(ins.id);
				getGprIn(ins.a, d);
				var got = a.newLabel();
				truncI32(d, deoptLabels[ins.deoptId], got);
				a.bind(got);
				putGpr(ins.id, d);

			case SsaOp.F64_TO_I32_TRUNC:
				var fx = getFpr(ins.a, Asm.XMM0);
				var deopt = deoptLabels[ins.deoptId];
				a.movqRX(Asm.RCX, fx);
				a.shiftI(Asm.SHR, 8, Asm.RCX, 52);
				a.aluRI(Asm.AND, 4, Asm.RCX, 0x7FF);
				a.aluRI(Asm.CMP, 4, Asm.RCX, 1075);
				a.jcc(CC.AE, deopt);
				a.cvttsd2si(8, Asm.RAX, fx);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.F64_TO_I32_EXACT:
				var fx = getFpr(ins.a, Asm.XMM0);
				var deopt = deoptLabels[ins.deoptId];
				a.cvttsd2si(4, Asm.RAX, fx);
				a.cvtsi2sd(4, 1, Asm.RAX);
				a.ucomisdRR(fx, 1);
				a.jcc(CC.P, deopt);
				a.jcc(CC.NE, deopt);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.BOX_I32:
				var d = gdst(ins.id);
				var r = getGpr(ins.a, d);
				if (r != d || !zext[ins.a]) a.movRR(4, d, r);
				boxIntTag(d);
				putGpr(ins.id, d);

			case SsaOp.BOX_F64:
				var fx = getFpr(ins.a, Asm.XMM0);
				var d = gdst(ins.id);
				a.movqRX(d, fx);
				putGpr(ins.id, d);

			case SsaOp.BOX_BOOL:
				var d = gdst(ins.id);
				var r = getGpr(ins.a, Asm.RCX);
				a.testRR(4, r, r);
				movI64(d, Val.FALSE());
				movI64(Asm.RDX, Val.TRUE());
				a.cmovRR(CC.NE, 8, d, Asm.RDX);
				putGpr(ins.id, d);

			case SsaOp.I32_TO_F64:
				var r = getGpr(ins.a, Asm.RAX);
				var xd = xdst(ins.id);
				a.xorpd(xd, xd); // break the false dependency on xd's old value
				a.cvtsi2sd(4, xd, r);
				putFpr(ins.id, xd);

			case SsaOp.SELECT:
				// d is no operand's register (SELECT is never coalesced, see SsaRegAlloc.coalesceSrc)
				var d = gdst(ins.id);
				var rf = getGpr(ins.c, Asm.RCX);
				getGprIn(ins.b, d);
				var reuseFlags = lastSelectCondId == ins.a && fn.loc[ins.b] != SsaRegAlloc.LOC_REMAT && fn.loc[ins.c] != SsaRegAlloc.LOC_REMAT;
				if (!reuseFlags) {
					var rc = getGpr(ins.a, Asm.RDX);
					a.testRR(4, rc, rc);
					lastSelectCondId = ins.a;
				}
				a.cmovRR(CC.E, 8, d, rf);
				putGpr(ins.id, d);

			case SsaOp.GUARD_SLOT:
				// the shape id against the PropIC's way 0 (a store IC's is maybe tagged FT_WAY_BIT); a miss asks
				// hGuardSlot whether the object has the key at the slot too (it then becomes way 0), else deopts
				var d = gdst(ins.id);
				var src = getGpr(ins.a, d);
				var deopt = deoptLabels[ins.deoptId];
				var miss = a.newLabel(), back = a.newLabel();
				untagChecked(d, src, 4, deopt);
				movI64(Asm.R11, ins.imm64);
				a.load(4, Asm.RCX, JitX64.mem(Asm.R11, Val.PIC_WAYS));
				if (ins.imm2 != 0) a.aluRI(Asm.AND, 4, Asm.RCX, ~Val.Heap.FT_WAY_BIT);
				a.aluRM(Asm.CMP, 4, Asm.RCX, JitX64.mem(d, Val.OBJ_SHAPE_ID));
				a.jcc(CC.NE, miss);
				a.bind(back);
				putGpr(ins.id, d);
				var slotMode = ins.imm | (ins.imm2 << 24), icAddr = ins.imm64;
				cold.push(() -> {
					a.bind(miss);
					a.aluRI(Asm.SUB, 8, Asm.RSP, 16);
					a.store(8, JitX64.mem(Asm.RSP, 0), d); // (d may be RAX, which the call clobbers)
					var saved = saveCallerRegs();
					a.movRR(8, argReg(0), d);
					movI64(argReg(1), icAddr);
					a.movRI(4, argReg(2), slotMode);
					callHelper(JitA64.H_GUARD_SLOT);
					a.movRR(8, Asm.R11, Asm.RAX);
					restoreCallerRegs(saved);
					a.load(8, d, JitX64.mem(Asm.RSP, 0));
					a.aluRI(Asm.ADD, 8, Asm.RSP, 16);
					a.testRR(4, Asm.R11, Asm.R11);
					a.jcc(CC.E, deopt);
					a.jmp(back);
				});

			case SsaOp.GUARD_CTOR_PROTO:
				var s = getGpr(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(Asm.RCX, s, 6, deopt);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_CTOR_PROTO));
				Gc.jitPinnedVals.push(ins.imm64);
				aluRipConst(Asm.CMP, Asm.RDX, ins.imm64);
				a.jcc(CC.NE, deopt);

			case SsaOp.GUARD_CTOR_SHAPE:
				var s = getGpr(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(Asm.RCX, s, 6, deopt);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_CTOR_PROTO));
				untagChecked(Asm.RCX, Asm.RDX, 4, deopt);
				a.load(4, Asm.RAX, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID));
				a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.NE, deopt);
				a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, Val.OBJ_OVERFLOW));
				a.testRR(8, Asm.RCX, Asm.RCX); a.jcc(CC.E, deopt);
				a.load(4, Asm.RAX, JitX64.mem(Asm.RCX, Val.SH_ID));
				a.aluRI(Asm.CMP, 4, Asm.RAX, ins.imm);
				a.jcc(CC.NE, deopt);

			case SsaOp.GUARD_STR:
				getGprIn(ins.a, Asm.RAX);
				checkTag(Asm.RAX, 3); // T_STR (-3)
				a.jcc(CC.NE, deoptLabels[ins.deoptId]);

			case SsaOp.GUARD_ARR_PLAIN:
				getGprIn(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(Asm.RAX, Asm.RAX, 5, deopt);
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.ARR_FLAGS));
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, deopt);

			case SsaOp.GUARD_PROTO_OBJ:
				getGprIn(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(Asm.RAX, Asm.RAX, 4, deopt);
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID));
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, deopt);
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.OBJ_CAP));
				a.aluRI(Asm.AND, 4, Asm.RCX, 0x40000000);
				a.jcc(CC.E, deopt);
				a.load(8, Asm.RAX, JitX64.mem(Asm.RAX, Val.OBJ_OVERFLOW));
				a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.E, deopt);
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.SH_ID));
				a.aluRI(Asm.CMP, 4, Asm.RCX, ins.imm);
				a.jcc(CC.NE, deopt);

			case SsaOp.GUARD_FN_PLAIN:
				getGprIn(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(Asm.RAX, Asm.RAX, 6, deopt);
				a.load(8, Asm.RCX, JitX64.mem(Asm.RAX, Val.FN_PROPS));
				if (ins.imm == 0) {
					a.testRR(8, Asm.RCX, Asm.RCX); a.jcc(CC.NE, deopt);
				} else {
					a.testRR(8, Asm.RCX, Asm.RCX); a.jcc(CC.E, deopt);
					a.load(4, Asm.RCX, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID));
					a.aluRI(Asm.CMP, 4, Asm.RCX, ins.imm);
					a.jcc(CC.NE, deopt);
				}
				a.load(8, Asm.RCX, JitX64.mem(Asm.RAX, Val.FN_PROTO));
				aluRipConst(Asm.CMP, Asm.RCX, Val.NULL());
				a.jcc(CC.NE, deopt);

			case SsaOp.GUARD_EPOCH:
				loadHelpers(Asm.R11);
				a.load(8, Asm.RAX, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, 0));
				a.aluRI(Asm.CMP, 4, Asm.RCX, ins.imm);
				a.jcc(CC.NE, deoptLabels[ins.deoptId]);

			case SsaOp.GUARD_FN_PROPS_SHAPE:
				var d = gdst(ins.id);
				var r = getGpr(ins.a, d);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(d, r, 6, deopt);
				a.load(8, d, JitX64.mem(d, Val.FN_PROPS));
				a.testRR(8, d, d); a.jcc(CC.E, deopt);
				a.aluMI(Asm.CMP, 4, JitX64.mem(d, Val.OBJ_SHAPE_ID), ins.imm); a.jcc(CC.NE, deopt);
				putGpr(ins.id, d);

			case SsaOp.LOAD_FN_PROTO:
				var d = gdst(ins.id);
				var r = getGpr(ins.a, d);
				var deopt = deoptLabels[ins.deoptId];
				untagChecked(d, r, 6, deopt);
				a.load(8, d, JitX64.mem(d, Val.FN_CTOR_PROTO));
				a.testRR(8, d, d); a.jcc(CC.E, deopt);
				aluRipConst(Asm.CMP, d, Val.NULL()); a.jcc(CC.E, deopt);
				putGpr(ins.id, d);

			case SsaOp.GUARD_BOUNDS:
				var ri = getGpr(ins.a, Asm.RAX);
				var rl = getGpr(ins.b, Asm.RCX);
				if (ins.imm == 1 && ins.c >= 0) {
					var chk = a.newLabel(), ok = a.newLabel(), grow = a.newLabel();
					a.aluRR(Asm.CMP, 4, ri, rl);
					a.jcc(CC.AE, chk);
					a.bind(ok);
					var dl = deoptLabels[ins.deoptId];
					var cId = ins.c;
					cold.push(() -> {
						a.bind(chk);
						a.jcc(CC.NE, dl);
						var raPtr = getGpr(cId, Asm.RDX);
						a.aluRM(Asm.CMP, 4, rl, JitX64.mem(raPtr, Val.ARR_CAP));
						a.jcc(CC.AE, grow);
						a.movRR(4, Asm.R11, rl);
						a.aluRI(Asm.ADD, 4, Asm.R11, 1);
						a.store(4, JitX64.mem(raPtr, Val.ARR_LEN), Asm.R11);
						a.jmp(ok);
						a.bind(grow);
						var saved = saveCallerRegs();
						a.movRR(4, Asm.R11, rl);
						a.aluRI(Asm.ADD, 4, Asm.R11, 1);
						a.movRR(8, argReg(0), raPtr);
						a.movRR(4, argReg(1), Asm.R11);
						callHelper(JitA64.H_ARR_GROW);
						restoreCallerRegs(saved);
						a.jmp(ok);
					});
				} else {
					a.aluRR(Asm.CMP, 4, ri, rl);
					a.jcc(CC.AE, deoptLabels[ins.deoptId]);
				}

			case SsaOp.GUARD_RANGE:
				// args = [init, bound, baseInit, len], imm = minOff, imm2 = maxOff, imm64 = isIncl(1/0)
				var deopt = deoptLabels[ins.deoptId];
				var skipRange = a.newLabel();
				getGprIn(ins.args[1], Asm.RAX); // bound
				a.shiftI(Asm.SHL, 8, Asm.RAX, 32); a.shiftI(Asm.SAR, 8, Asm.RAX, 32);
				getGprIn(ins.args[0], Asm.RCX); // init
				a.shiftI(Asm.SHL, 8, Asm.RCX, 32); a.shiftI(Asm.SAR, 8, Asm.RCX, 32);
				a.aluRR(Asm.SUB, 8, Asm.RAX, Asm.RCX); // RAX = sxtw(bound) - sxtw(init)
				if (ins.imm64 == (0 : I64)) a.aluRI(Asm.SUB, 8, Asm.RAX, 1); // trip (exclusive)
				a.testRR(8, Asm.RAX, Asm.RAX);
				a.jcc(CC.S, skipRange); // trip < 0 -> 0-trip loop -> skip
				getGprIn(ins.args[2], Asm.RCX); // baseInit
				a.shiftI(Asm.SHL, 8, Asm.RCX, 32); a.shiftI(Asm.SAR, 8, Asm.RCX, 32);
				// Check lo = RCX + minOff >= 0
				a.movRR(8, Asm.RDX, Asm.RCX);
				if (ins.imm != 0) a.aluRI(Asm.ADD, 8, Asm.RDX, ins.imm);
				a.testRR(8, Asm.RDX, Asm.RDX);
				a.jcc(CC.S, deopt);
				// Check hi = RCX + trip + maxOff < uxtw(len)
				a.aluRR(Asm.ADD, 8, Asm.RAX, Asm.RCX);
				if (ins.imm2 != 0) a.aluRI(Asm.ADD, 8, Asm.RAX, ins.imm2);
				getGprIn(ins.args[3], Asm.RDX); // len
				a.movRR(4, Asm.RDX, Asm.RDX); // zero-extend 32->64
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RDX);
				a.jcc(CC.AE, deopt);
				a.bind(skipRange);

			// ---- I32 Arithmetic ----
			case SsaOp.ADD_I32_OVF | SsaOp.SUB_I32_OVF:
				var isAdd = ins.op == SsaOp.ADD_I32_OVF;
				emitAlu32(ins, isAdd ? Asm.ADD : Asm.SUB);
				var d = gdst(ins.id);
				var deopt = deoptLabels[ins.deoptId];
				// The result in an operand's register (SsaRegAlloc.coalesceSrc), which the snapshot may
				// read: on overflow, undo the wrapped 32-bit op (exact mod 2^32) before deopting.
				var inA = fn.loc[ins.a] == d, inB = !inA && fn.loc[ins.b] == d && ins.a != ins.b;
				if (inA || inB) {
					var ovf = a.newLabel();
					a.jcc(CC.O, ovf);
					var other = inA ? ins.b : ins.a, undoOp = inA && !isAdd ? Asm.ADD : Asm.SUB;
					cold.push(() -> {
						a.bind(ovf);
						var oi = fn.insts[other], lo = fn.loc[other];
						if (oi.op == SsaOp.CONST_I32) a.aluRI(undoOp, 4, d, oi.imm)
						else if (lo >= 0 || lo == SsaRegAlloc.LOC_REMAT) a.aluRR(undoOp, 4, d, getGpr(other, Asm.RCX))
						else a.aluRM(undoOp, 4, d, JitX64.mem(Asm.RBP, spillOff(lo)));
						a.jmp(deopt);
					});
				} else a.jcc(CC.O, deopt);
				putGpr(ins.id, d);

			case SsaOp.MUL_I32_OVF:
				var d = gdst(ins.id);
				// x in d's register (b's when the result took it: SsaRegAlloc.coalesceSrc), times y
				var bInD = fn.loc[ins.b] == d && ins.a != ins.b;
				var r2 = getGpr(bInD ? ins.a : ins.b, Asm.RCX);
				getGprIn(bInD ? ins.b : ins.a, d);
				var deopt = deoptLabels[ins.deoptId];
				var negZero = ins.imm2 != 1; // imm2 1: SsaOpt.runRangeNarrow found no -0 that matters
				if (negZero) a.movRR(4, Asm.RDX, d);
				a.imulRR(4, d, r2);
				a.jcc(CC.O, deopt);
				if (negZero) {
					var okM = a.newLabel();
					a.testRR(4, d, d); a.jcc(CC.NE, okM);
					a.aluRR(Asm.OR, 4, Asm.RDX, r2);
					a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, deopt);
					a.bind(okM);
				}
				putGpr(ins.id, d);

			case SsaOp.NEG_I32_OVF:
				var d = gdst(ins.id);
				getGprIn(ins.a, d);
				var deopt = deoptLabels[ins.deoptId];
				a.testRR(4, d, d); a.jcc(CC.E, deopt);
				a.neg(4, d);
				a.jcc(CC.O, deopt);
				putGpr(ins.id, d);

			case SsaOp.ADD_I32 | SsaOp.SUB_I32:
				emitAlu32(ins, ins.op == SsaOp.ADD_I32 ? Asm.ADD : Asm.SUB);
				putGpr(ins.id, gdst(ins.id));

			case SsaOp.DIV_I32:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var deopt = deoptLabels[ins.deoptId];
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, deopt);
				var okD = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.RCX, -1); a.jcc(CC.NE, okD);
				a.aluRI(Asm.CMP, 4, Asm.RAX, -2147483647 - 1); a.jcc(CC.E, deopt);
				a.bind(okD);
				a.signExtendAx(4);
				a.idiv(4, Asm.RCX);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.MOD_I32_POS:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var deopt = deoptLabels[ins.deoptId];
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.LE, deopt);
				a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.S, deopt);
				a.signExtendAx(4);
				a.idiv(4, Asm.RCX);
				putGpr(ins.id, Asm.RDX);

			case SsaOp.MOD_U32:
				// edx = eax (uint32) mod |ecx|, by an unsigned divide (|INT_MIN| is 2^31 as a uint32)
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var deopt = deoptLabels[ins.deoptId];
				var pos = a.newLabel();
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, deopt);
				a.jcc(CC.NS, pos);
				a.neg(4, Asm.RCX);
				a.bind(pos);
				a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
				a.unary(6, 4, Asm.RCX); // div ecx
				putGpr(ins.id, Asm.RDX);

			case SsaOp.USHR_I32:
				var d = gdst(ins.id);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					getGprIn(ins.a, d);
					a.movRR(4, d, d);
					var k = bi.imm & 31;
					if (k != 0) a.shiftI(Asm.SHR, 4, d, k);
				} else {
					getGprIn(ins.b, Asm.RCX);
					getGprIn(ins.a, d);
					a.shiftCl(Asm.SHR, 4, d);
				}
				putGpr(ins.id, d);

			case SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32:
				emitAlu32(ins, ins.op == SsaOp.BAND_I32 ? Asm.AND : (ins.op == SsaOp.BOR_I32 ? Asm.OR : Asm.XOR));
				putGpr(ins.id, gdst(ins.id));

			case SsaOp.SHL_I32 | SsaOp.SAR_I32:
				var d = gdst(ins.id);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					getGprIn(ins.a, d);
					var k = bi.imm & 31;
					if (k != 0) a.shiftI(ins.op == SsaOp.SHL_I32 ? Asm.SHL : Asm.SAR, 4, d, k);
				} else {
					getGprIn(ins.b, Asm.RCX);
					getGprIn(ins.a, d);
					a.shiftCl(ins.op == SsaOp.SHL_I32 ? Asm.SHL : Asm.SAR, 4, d);
				}
				putGpr(ins.id, d);

			case SsaOp.BNOT_I32:
				var d = gdst(ins.id);
				getGprIn(ins.a, d);
				a.not(4, d);
				putGpr(ins.id, d);

			case SsaOp.MUL_I32:
				emitAlu32(ins, -1);
				putGpr(ins.id, gdst(ins.id));

			case SsaOp.USHR_VAL:
				getGprIn(ins.a, Asm.RAX);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					var k = bi.imm & 31;
					if (k != 0) a.shiftI(Asm.SHR, 4, Asm.RAX, k);
				} else {
					getGprIn(ins.b, Asm.RCX);
					a.shiftCl(Asm.SHR, 4, Asm.RAX);
				}
				var big = a.newLabel(), done = a.newLabel();
				a.testRR(4, Asm.RAX, Asm.RAX);
				a.jcc(CC.S, big);
				a.movRR(4, Asm.RAX, Asm.RAX);
				boxIntTag(Asm.RAX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(big);
					a.movRR(4, Asm.RAX, Asm.RAX); // zero-extend u32 -> i64
					a.cvtsi2sd(8, Asm.XMM0, Asm.RAX);
					a.movqRX(Asm.RAX, Asm.XMM0);
					a.jmp(done);
				});

			// ---- F64 Arithmetic ----
			case SsaOp.ADD_F64 | SsaOp.SUB_F64 | SsaOp.MUL_F64 | SsaOp.DIV_F64:
				var sseOp = switch ins.op { case SsaOp.ADD_F64: 0x58; case SsaOp.SUB_F64: 0x5C; case SsaOp.MUL_F64: 0x59; case _: 0x5E; };
				var xd = xdst(ins.id);
				var lb = fn.loc[ins.b];
				if (lb >= 0 && Asm.XMM0 + lb == xd && ins.a != ins.b) {
					// add/mul whose result took b's register (SsaRegAlloc.coalesceSrc): d = b <op> a
					var f1 = getFpr(ins.a, Asm.XMM0 + 1);
					a.sdRR(sseOp, xd, f1);
				} else if (lb < 0 && lb != SsaRegAlloc.LOC_REMAT) {
					var f1 = getFpr(ins.a, xd);
					a.movsdRR(xd, f1);
					a.sdRM(sseOp, xd, JitX64.mem(Asm.RBP, spillOff(lb)));
				} else {
					var f2 = getFpr(ins.b, Asm.XMM0 + 1);
					var f1 = getFpr(ins.a, xd);
					a.movsdRR(xd, f1);
					a.sdRR(sseOp, xd, f2);
				}
				putFpr(ins.id, xd);

			case SsaOp.POW_F64 | SsaOp.MOD_F64:
				var f1 = getFpr(ins.a, Asm.XMM0);
				if (f1 != Asm.XMM0) a.movsdRR(Asm.XMM0, f1);
				var f2 = getFpr(ins.b, 1);
				if (f2 != 1) a.movsdRR(1, f2);
				callHelper(ins.op == SsaOp.POW_F64 ? JitA64.H_POW_F64 : JitA64.H_MOD_F64);
				putFpr(ins.id, Asm.XMM0);

			case SsaOp.NEG_F64:
				var f1 = getFpr(ins.a, Asm.XMM0);
				a.movqRX(Asm.RAX, f1);
				movI64(Asm.RCX, (1 : I64) << 63);
				a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
				a.movqXR(Asm.XMM0, Asm.RAX);
				putFpr(ins.id, Asm.XMM0);

			case SsaOp.SQRT_F64:
				var xd = xdst(ins.id);
				var f1 = getFpr(ins.a, xd);
				a.sdRR(0x51, xd, f1);
				putFpr(ins.id, xd);

			case SsaOp.FLOOR_F64:
				var xd = xdst(ins.id);
				var f1 = getFpr(ins.a, xd);
				a.roundsd(xd, f1, 9);
				putFpr(ins.id, xd);

			case SsaOp.MIN_I32 | SsaOp.MAX_I32:
				var d = gdst(ins.id);
				var r2 = getGpr(ins.b, Asm.RCX);
				getGprIn(ins.a, d);
				a.aluRR(Asm.CMP, 4, d, r2);
				a.cmovRR(ins.op == SsaOp.MIN_I32 ? CC.G : CC.L, 4, d, r2);
				putGpr(ins.id, d);

			case SsaOp.MIN_F64 | SsaOp.MAX_F64:
				var isMax = ins.op == SsaOp.MAX_F64;
				var f1 = getFpr(ins.a, Asm.XMM0);
				if (f1 != Asm.XMM0) a.movsdRR(Asm.XMM0, f1);
				var f2 = getFpr(ins.b, Asm.XMM0 + 1);
				var done = a.newLabel(), nanL = a.newLabel(), eqL = a.newLabel();
				a.ucomisdRR(Asm.XMM0, f2);
				a.jcc(CC.P, nanL);
				a.jcc(isMax ? CC.A : CC.B, done);
				a.jcc(CC.E, eqL);
				a.movsdRR(Asm.XMM0, f2);
				a.jmp(done);
				a.bind(nanL);
				a.sdRR(0x58, Asm.XMM0, f2); // addsd -> NaN
				a.jmp(done);
				a.bind(eqL);
				// Exact ±0 handling: max(-0,+0)=+0 (AND bits), min(-0,+0)=-0 (OR bits)
				a.movqRX(Asm.RAX, Asm.XMM0);
				a.movqRX(Asm.RCX, f2);
				a.aluRR(isMax ? Asm.AND : Asm.OR, 8, Asm.RAX, Asm.RCX);
				a.movqXR(Asm.XMM0, Asm.RAX);
				a.bind(done);
				putFpr(ins.id, Asm.XMM0);

			case SsaOp.STR_CHARCODEAT:
				var rs = getGpr(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var dl = deoptLabels[ins.deoptId];
				checkTag(rs, 3); a.jcc(CC.NE, dl);
				untagPtr(Asm.RDX, rs);
				emitStrLatin1(dl);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, JitX64.mem(Asm.RDX, Val.STR_LEN)); a.jcc(CC.AE, dl);
				a.movzx8(Asm.RAX, JitX64.mem(Asm.RDX, Val.STR_DATA, Asm.RCX, 1));
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STR_CHARAT:
				var rs = getGpr(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var dl = deoptLabels[ins.deoptId];
				checkTag(rs, 3); a.jcc(CC.NE, dl);
				untagPtr(Asm.RDX, rs);
				emitStrLatin1(dl);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, JitX64.mem(Asm.RDX, Val.STR_LEN)); a.jcc(CC.AE, dl);
				a.movzx8(Asm.RCX, JitX64.mem(Asm.RDX, Val.STR_DATA, Asm.RCX, 1));
				a.aluRI(Asm.CMP, 4, Asm.RCX, 128); a.jcc(CC.AE, dl);
				loadHelpers(Asm.RDX);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, JitA64.H_CONST_ASCII1 * 8));
				a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 8));
				movI64(Asm.RCX, Val.TAG_STR());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STR_FROM_CC:
				getGprIn(ins.a, Asm.RCX);
				var dl = deoptLabels[ins.deoptId];
				a.aluRI(Asm.CMP, 4, Asm.RCX, 128); a.jcc(CC.AE, dl);
				a.movRR(4, Asm.RCX, Asm.RCX);
				loadHelpers(Asm.RDX);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, JitA64.H_CONST_ASCII1 * 8));
				a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 8));
				movI64(Asm.RCX, Val.TAG_STR());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.ABS_F64:
				var f1 = getFpr(ins.a, Asm.XMM0);
				a.movqRX(Asm.RAX, f1);
				movI64(Asm.RCX, ~((1 : I64) << 63));
				a.aluRR(Asm.AND, 8, Asm.RAX, Asm.RCX);
				a.movqXR(Asm.XMM0, Asm.RAX);
				putFpr(ins.id, Asm.XMM0);

			// ---- Comparisons -> BOOL ----
			case SsaOp.CMP_I32:
				var d = bdst(ins.id);
				var r1 = getGpr(ins.a, Asm.RAX);
				var bi = fn.insts[ins.b];
				var r2 = bi.op == SsaOp.CONST_I32 ? -1 : getGpr(ins.b, Asm.RCX);
				a.aluRR(Asm.XOR, 4, d, d);
				if (r2 < 0) a.aluRI(Asm.CMP, 4, r1, bi.imm) else a.aluRR(Asm.CMP, 4, r1, r2);
				a.setcc(intCC(ins.imm), d);
				putGpr(ins.id, d);

			case SsaOp.CMP_F64:
				var f1 = getFpr(ins.a, Asm.XMM0), f2 = getFpr(ins.b, Asm.XMM0 + 1);
				var isNeg = ins.imm >= SsaCmp.NLT;
				var d = bdst(ins.id);
				a.movRI(4, d, 0);
				a.ucomisdRR(f1, f2);
				var setT = a.newLabel(), done = a.newLabel();
				a.jcc(CC.P, isNeg ? setT : done);
				a.jcc(fltCC(ins.imm), setT);
				a.jmp(done);
				a.bind(setT);
				a.movRI(4, d, 1);
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.CMP_VAL_EQ if (identityConstOf(ins.a) || identityConstOf(ins.b)):
				var kb = identityConstOf(ins.b);
				var d = bdst(ins.id);
				var r = getGpr(kb ? ins.a : ins.b, Asm.RAX);
				a.aluRR(Asm.XOR, 4, d, d);
				aluRipConst(Asm.CMP, r, fn.insts[kb ? ins.b : ins.a].imm64);
				a.setcc(ins.imm != 0 ? CC.E : CC.NE, d);
				putGpr(ins.id, d);

			case SsaOp.CMP_VAL_EQ:
				var r1 = getGpr(ins.a, Asm.RAX), r2 = getGpr(ins.b, Asm.RCX);
				var isEq = ins.imm != 0;
				var slow = a.newLabel(), eqDone = a.newLabel();
				movI64(Asm.R11, Val.TAG_MIN());
				a.aluRR(Asm.CMP, 8, r1, Asm.R11); a.jcc(CC.B, slow);
				a.aluRR(Asm.CMP, 8, r2, Asm.R11); a.jcc(CC.B, slow);
				a.movRI(4, Asm.RDX, isEq ? 1 : 0);
				a.aluRR(Asm.CMP, 8, r1, r2);
				a.jcc(CC.E, eqDone);
				a.movRI(4, Asm.RDX, isEq ? 0 : 1);
				var strs = a.newLabel();
				checkTag(r1, 3); a.jcc(CC.NE, eqDone);
				checkTag(r2, 3); a.jcc(CC.E, strs);
				a.bind(eqDone);
				putGpr(ins.id, Asm.RDX);
				cold.push(() -> {
					a.bind(strs);
					var eqL = a.newLabel(), neL = a.newLabel();
					emitStrPairEq(r1, r2, eqL, neL, slow);
					a.bind(eqL);
					a.movRI(4, Asm.RDX, isEq ? 1 : 0);
					a.jmp(eqDone);
					a.bind(neL);
					a.movRI(4, Asm.RDX, isEq ? 0 : 1);
					a.jmp(eqDone);
					a.bind(slow);
					// Preserve caller-saved GPRs & XMMs across pure-leaf H_STRICT_EQ
					var cg = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
					var cf = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
					var saveBytes = (((cg.length + cf.length) * 8 + (win ? 32 : 0)) + 15) & ~15;
					var baseOff = win ? 32 : 0;
					a.aluRI(Asm.SUB, 8, Asm.RSP, saveBytes);
					for (i in 0...cg.length) a.store(8, JitX64.mem(Asm.RSP, baseOff + i * 8), cg[i]);
					for (i in 0...cf.length) a.movsdMR(JitX64.mem(Asm.RSP, baseOff + (cg.length + i) * 8), cf[i]);
					// Move r1, r2 into argReg(0), argReg(1) safely via RAX/RCX
					if (r1 == Asm.RCX && r2 == Asm.RAX) { a.movRR(8, Asm.R11, Asm.RAX); a.movRR(8, Asm.RAX, Asm.RCX); a.movRR(8, Asm.RCX, Asm.R11); }
					else if (r2 == Asm.RAX) { a.movRR(8, Asm.RCX, Asm.RAX); if (r1 != Asm.RAX) a.movRR(8, Asm.RAX, r1); }
					else { if (r1 != Asm.RAX) a.movRR(8, Asm.RAX, r1); if (r2 != Asm.RCX) a.movRR(8, Asm.RCX, r2); }
					if (win) { a.movRR(8, Asm.RDX, Asm.RCX); a.movRR(8, Asm.RCX, Asm.RAX); }
					else { a.movRR(8, Asm.RDI, Asm.RAX); a.movRR(8, Asm.RSI, Asm.RCX); }
					callHelper(JitA64.H_STRICT_EQ);
					for (i in 0...cf.length) a.movsdRM(cf[i], JitX64.mem(Asm.RSP, baseOff + (cg.length + i) * 8));
					for (i in 0...cg.length) a.load(8, cg[i], JitX64.mem(Asm.RSP, baseOff + i * 8));
					a.aluRI(Asm.ADD, 8, Asm.RSP, saveBytes);
					if (isEq) {
						a.movRR(4, Asm.RDX, Asm.RAX);
					} else {
						a.movRI(4, Asm.RDX, 0); a.movRI(4, Asm.R11, 1);
						a.testRR(4, Asm.RAX, Asm.RAX);
						a.cmovRR(CC.E, 4, Asm.RDX, Asm.R11);
					}
					a.jmp(eqDone);
				});

			case SsaOp.IS_NULLISH:
				// undefined | 1 == null: one compare
				var d = bdst(ins.id);
				var r1 = getGpr(ins.a, Asm.RAX);
				a.movRR(8, Asm.RCX, r1);
				a.aluRI(Asm.OR, 8, Asm.RCX, 1);
				a.aluRR(Asm.XOR, 4, d, d);
				aluRipConst(Asm.CMP, Asm.RCX, Val.NULL());
				a.setcc(CC.E, d);
				putGpr(ins.id, d);

			case SsaOp.IS_UNDEF | SsaOp.IS_NULL:
				var d = bdst(ins.id);
				var r1 = getGpr(ins.a, Asm.RAX);
				a.aluRR(Asm.XOR, 4, d, d);
				aluRipConst(Asm.CMP, r1, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
				a.setcc(CC.E, d);
				putGpr(ins.id, d);

			case SsaOp.LNOT_BOOL:
				var d = bdst(ins.id);
				var r1 = getGpr(ins.a, Asm.RAX);
				a.aluRR(Asm.XOR, 4, d, d);
				a.testRR(4, r1, r1);
				a.setcc(CC.E, d);
				putGpr(ins.id, d);

			case SsaOp.TRUTHY:
				getGprIn(ins.a, Asm.RAX);
				var notInt = a.newLabel(), notDbl = a.newLabel(), notSpec = a.newLabel(), notStr = a.newLabel(), ret0 = a.newLabel(), ret1 = a.newLabel(), done = a.newLabel();
				// Fast 1: INT (>= TAG_INT)
				cmpTint(Asm.RAX);
				a.jcc(CC.B, notInt);
				a.testRR(4, Asm.RAX, Asm.RAX);
				a.jcc(CC.E, ret0);
				a.jmp(ret1);
				a.bind(notInt);
				// Fast 2: DOUBLE (< TAG_MIN)
				aluRipConst(Asm.CMP, Asm.RAX, Val.TAG_MIN());
				a.jcc(CC.AE, notDbl);
				a.movqXR(Asm.XMM0, Asm.RAX);
				a.movRI(8, Asm.RCX, 0);
				a.movqXR(Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, ret0);
				a.jcc(CC.E, ret0);
				a.jmp(ret1);
				a.bind(notDbl);
				// Top 16 bits in RCX
				a.movRR(8, Asm.RCX, Asm.RAX);
				a.shiftI(Asm.SHR, 8, Asm.RCX, 48);
				// Fast 3: SPEC (0xFFFE): true iff TRUE (3) or Symbol (ptr > 5)
				a.aluRI(Asm.CMP, 4, Asm.RCX, Val.T_SPEC);
				a.jcc(CC.NE, notSpec);
				aluRipConst(Asm.CMP, Asm.RAX, Val.TRUE());
				a.jcc(CC.AE, ret1);
				a.jmp(ret0);
				a.bind(notSpec);
				// Fast 4: STR (0xFFFD)
				a.aluRI(Asm.CMP, 4, Asm.RCX, Val.T_STR);
				a.jcc(CC.NE, notStr);
				movI64(Asm.RCX, Val.PTR_MASK());
				a.aluRR(Asm.AND, 8, Asm.RAX, Asm.RCX);
				a.load(4, Asm.RAX, JitX64.mem(Asm.RAX, Val.STR_LEN));
				a.testRR(4, Asm.RAX, Asm.RAX);
				a.jcc(CC.E, ret0);
				a.jmp(ret1);
				a.bind(notStr);
				// Fast 5: FN/ARR/OBJ -> always truthy
				a.bind(ret1);
				a.movRI(4, Asm.RAX, 1);
				a.jmp(done);
				a.bind(ret0);
				a.movRI(4, Asm.RAX, 0);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);

			// ---- Memory ----
			case SsaOp.LOAD_SLOT:
				var d = gdst(ins.id);
				var ro = getGpr(ins.a, d);
				if (ins.imm < Val.OBJ_INLINE_N) {
					a.load(8, d, JitX64.mem(ro, Val.OBJ_INLINE + ins.imm * 8));
				} else {
					a.load(8, d, JitX64.mem(ro, Val.OBJ_OVERFLOW));
					a.load(8, d, JitX64.mem(d, (ins.imm - Val.OBJ_INLINE_N) * 8));
				}
				putGpr(ins.id, d);

			case SsaOp.STORE_SLOT:
				var ro = getGpr(ins.a, Asm.RAX);
				var rv = getGpr(ins.b, Asm.RCX);
				if (ins.imm < Val.OBJ_INLINE_N) {
					a.store(8, JitX64.mem(ro, Val.OBJ_INLINE + ins.imm * 8), rv);
				} else {
					a.load(8, Asm.RDX, JitX64.mem(ro, Val.OBJ_OVERFLOW));
					a.store(8, JitX64.mem(Asm.RDX, (ins.imm - Val.OBJ_INLINE_N) * 8), rv);
				}
				if (ins.imm2 > 0) {
					movI64(Asm.RDX, ins.imm64);
					a.store(8, JitX64.mem(ro, Val.OBJ_SHAPE), Asm.RDX);
					a.movRI(4, Asm.RDX, ins.imm2);
					a.store(4, JitX64.mem(ro, Val.OBJ_SHAPE_ID), Asm.RDX);
				}
				emitWb(ro, ins.b, ins.a, rv);

			case SsaOp.LOAD_ARR_LEN:
				var d = gdst(ins.id);
				var ra = getGpr(ins.a, d);
				a.load(4, d, JitX64.mem(ra, Val.ARR_LEN));
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_DATA:
				var d = gdst(ins.id);
				var ra = getGpr(ins.a, d);
				a.load(8, d, JitX64.mem(ra, Val.ARR_DATA));
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_I32:
				var d = gdst(ins.id);
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				a.load(4, d, JitX64.mem(dp, 0, ri, 4));
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_F64:
				var xd = xdst(ins.id);
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				a.movsdRM(xd, JitX64.mem(dp, 0, ri, 8));
				if (ins.imm == 1) {
					// a Float64Array element: any NaN becomes the canonical NaN (a NaN with tag bits would box as a tagged value)
					var isNan = a.newLabel(), got = a.newLabel();
					a.ucomisdRR(xd, xd);
					a.jcc(CC.P, isNan);
					a.bind(got);
					cold.push(() -> {
						a.bind(isNan);
						movI64(Asm.RAX, Val.CANON_NAN());
						a.movqXR(xd, Asm.RAX);
						a.jmp(got);
					});
				}
				putFpr(ins.id, xd);

			case SsaOp.LOAD_ARR_I32_HOLEY:
				// HOLE_I32 is a hole (deopt) unless the array is ELEM_INT, where it is that int
				var d = gdst(ins.id);
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				a.load(4, d, JitX64.mem(dp, 0, ri, 4));
				a.aluRI(Asm.CMP, 4, d, Val.HOLE_I32);
				var maybeHole = a.newLabel(), got = a.newLabel();
				a.jcc(CC.E, maybeHole);
				a.bind(got);
				putGpr(ins.id, d);
				var deopt = deoptLabels[ins.deoptId], arrId = ins.c;
				cold.push(() -> {
					a.bind(maybeHole);
					var rArr = getGpr(arrId, Asm.RDX);
					a.aluMI(Asm.CMP, 4, JitX64.mem(rArr, Val.ARR_KIND), Val.ELEM_INT);
					a.jcc(CC.NE, deopt);
					a.jmp(got);
				});

			case SsaOp.LOAD_ARR_INT_HOLEY:
				var dp = getGpr(ins.a, Asm.RCX);
				var ri = idxGpr(ins.b, Asm.RDX);
				var rArr = getGpr(ins.c, Asm.RAX);
				var isHoley = a.newLabel(), done = a.newLabel();
				a.load(4, Asm.R11, JitX64.mem(rArr, Val.ARR_KIND));
				a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, isHoley);
				a.load(4, Asm.RAX, JitX64.mem(dp, 0, ri, 4));
				boxIntTag(Asm.RAX);
				a.jmp(done);
				a.bind(isHoley);
				a.load(8, Asm.RAX, JitX64.mem(dp, 0, ri, 8));
				aluRipConst(Asm.CMP, Asm.RAX, Val.HOLE());
				a.jcc(CC.E, deoptLabels[ins.deoptId]);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.LOAD_ARR_INT_HOLEY_I32:
				// LOAD_ARR_INT_HOLEY + UNBOX_I32: ELEM_INT loads the int; the holey path is cold
				var dp = getGpr(ins.a, Asm.RCX);
				var ri = idxGpr(ins.b, Asm.RDX);
				var rArr = getGpr(ins.c, Asm.RAX);
				var d = gdst(ins.id);
				var isHoley = a.newLabel(), got = a.newLabel();
				a.aluMI(Asm.CMP, 4, JitX64.mem(rArr, Val.ARR_KIND), 0);
				a.jcc(CC.NE, isHoley);
				a.load(4, d, JitX64.mem(dp, 0, ri, 4));
				a.bind(got);
				putGpr(ins.id, d);
				var deopt = deoptLabels[ins.deoptId], trunc = ins.imm == 1;
				cold.push(() -> {
					a.bind(isHoley);
					a.load(8, d, JitX64.mem(dp, 0, ri, 8));
					// HOLE is neither int nor double: deopts
					if (trunc) truncI32(d, deopt, got) else unboxI32(d, deopt, got);
					a.jmp(got);
				});

			case SsaOp.STORE_ARR_INT_HOLEY:
				var rArr = getGpr(ins.args[0], Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var rv = getGpr(ins.c, Asm.RDX);
				var isHoley = a.newLabel(), done = a.newLabel();
				a.load(4, Asm.R11, JitX64.mem(rArr, Val.ARR_KIND));
				a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, isHoley);
				cmpTint(rv); a.jcc(CC.B, deoptLabels[ins.deoptId]);
				var dp = getGpr(ins.a, Asm.R11);
				a.store(4, JitX64.mem(dp, 0, ri, 4), rv);
				a.jmp(done);
				a.bind(isHoley);
				var dp2 = getGpr(ins.a, Asm.R11);
				a.store(8, JitX64.mem(dp2, 0, ri, 8), rv);
				emitWb(rArr, ins.c, ins.args[0], rv);
				a.bind(done);

			case SsaOp.LOAD_ARR_VAL:
				var d = gdst(ins.id);
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				a.load(8, d, JitX64.mem(dp, 0, ri, 8));
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_HOLEY:
				var d = gdst(ins.id);
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				a.load(8, d, JitX64.mem(dp, 0, ri, 8));
				aluRipConst(Asm.CMP, d, Val.HOLE());
				a.jcc(CC.E, deoptLabels[ins.deoptId]);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_HOLEY_DBL:
				// Load as a double; only a NaN bit pattern can be the hole (or any tag): check those in cold code
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var xd = xdst(ins.id);
				a.movsdRM(xd, JitX64.mem(dp, 0, ri, 8));
				a.ucomisdRR(xd, xd);
				var isNan = a.newLabel(), got = a.newLabel();
				a.jcc(CC.P, isNan);
				a.bind(got);
				putFpr(ins.id, xd);
				var deopt = deoptLabels[ins.deoptId];
				cold.push(() -> {
					a.bind(isNan);
					a.movqRX(Asm.RAX, xd);
					cmpTmin(Asm.RAX);
					a.jcc(CC.AE, deopt);
					a.jmp(got);
				});

			case SsaOp.STORE_ARR_I32:
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var rv = getGpr(ins.c, Asm.RDX);
				a.store(4, JitX64.mem(dp, 0, ri, 4), rv);

			case SsaOp.STORE_ARR_I32_HOLEY:
				// storing the int HOLE_I32 is only an int in an ELEM_INT array: otherwise deopt (the runtime transitions)
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var rv = getGpr(ins.c, Asm.RDX);
				if (SsaOp.neverHoleI32(fn, ins.c)) {
					a.store(4, JitX64.mem(dp, 0, ri, 4), rv);
				} else {
					var isHoleBits = a.newLabel(), st = a.newLabel();
					a.aluRI(Asm.CMP, 4, rv, Val.HOLE_I32);
					a.jcc(CC.E, isHoleBits);
					a.bind(st);
					a.store(4, JitX64.mem(dp, 0, ri, 4), rv);
					var deopt = deoptLabels[ins.deoptId], arrId = ins.args[0];
					cold.push(() -> {
						a.bind(isHoleBits);
						var rArr = getGpr(arrId, Asm.R11);
						a.aluMI(Asm.CMP, 4, JitX64.mem(rArr, Val.ARR_KIND), Val.ELEM_INT);
						a.jcc(CC.NE, deopt);
						a.jmp(st);
					});
				}

			case SsaOp.STORE_ARR_F64:
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var fv = getFpr(ins.c, Asm.XMM0);
				a.movsdMR(JitX64.mem(dp, 0, ri, 8), fv);

			case SsaOp.STORE_ARR_VAL:
				var dp = getGpr(ins.a, Asm.RAX);
				var ri = idxGpr(ins.b, Asm.RCX);
				var rv = getGpr(ins.c, Asm.RDX);
				a.store(8, JitX64.mem(dp, 0, ri, 8), rv);
				if (ins.args != null && ins.args.length > 0 && !SsaOp.isNonPtrVal(fn, ins.c)) {
					var ar = getGpr(ins.args[0], Asm.RAX);
					emitWb(ar, ins.c, ins.args[0], rv);
				}

			case SsaOp.LOAD_GLOB:
				var d = gdst(ins.id);
				a.load(8, Asm.RCX, JitX64.mem(Asm.RBP, slotGlob()));
				a.load(8, d, JitX64.mem(Asm.RCX, ins.imm * 8));
				if (ins.imm2 == 0) {
					aluRipConst(Asm.CMP, d, Val.HOLE());
					a.jcc(CC.E, deoptLabels[ins.deoptId]);
				}
				putGpr(ins.id, d);

			case SsaOp.STORE_GLOB:
				var rv = getGpr(ins.a, Asm.RAX);
				a.load(8, Asm.RCX, JitX64.mem(Asm.RBP, slotGlob()));
				a.store(8, JitX64.mem(Asm.RCX, ins.imm * 8), rv);
				JitX64.markGlobStored(a, Asm.RCX, ins.imm);

			case SsaOp.GUARD_GLOB_EPOCH:
				var mate = epochMates != null ? epochMates.get(ins.id) : null;
				a.load(8, Asm.RCX, JitX64.mem(Asm.RBP, slotGlob()));
				if (mate != null) {
					// the globals epoch at GLOB_EPOCH_OFF, the shapes epoch just above it
					var ge = ins.imm2 == 1 ? mate.imm : ins.imm, se = ins.imm2 == 1 ? ins.imm : mate.imm;
					movI64(Asm.RAX, ((se : I64) << 32) | ((ge : I64) & (((1 : I64) << 32) - 1)));
					a.aluRM(Asm.CMP, 8, Asm.RAX, JitX64.mem(Asm.RCX, Ir.GLOB_EPOCH_OFF));
				} else {
					a.aluMI(Asm.CMP, 4, JitX64.mem(Asm.RCX, ins.imm2 == 1 ? Ir.SHAPE_EPOCH_OFF : Ir.GLOB_EPOCH_OFF), ins.imm);
				}
				a.jcc(CC.NE, deoptLabels[ins.deoptId]);

			// ---- Generic IC / Polymorphic Inline IC / Fast Alloc & Array Helpers ----
			case SsaOp.GET_PROP_POLY:
				var ip = ins.icProto != null ? ins.icProto : p;
				var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
				var d = gdst(ins.id);
				if (ins.imm2 == 2) {
					// a = the guard's Obj*, whose shape is one of ins.sids (SsaOpt): test all but the last
					var obj = getGpr(ins.a, Asm.RAX);
					var done = a.newLabel();
					var n = ins.sids.length;
					if (n > 1) a.load(4, Asm.RCX, JitX64.mem(obj, Val.OBJ_SHAPE_ID));
					for (k in 0...n) {
						var w = 0;
						while (Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE) != ins.sids[k]) w++;
						var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
						var sl = Mem.getI32(ic, off + 4);
						var next = a.newLabel();
						if (k < n - 1) {
							a.aluRI(Asm.CMP, 4, Asm.RCX, ins.sids[k]);
							a.jcc(CC.NE, next);
						}
						if (sl < 0) movI64(d, Mem.getI64(ic, off + 8))
						else if (sl < Val.OBJ_INLINE_N) a.load(8, d, JitX64.mem(obj, Val.OBJ_INLINE + sl * 8))
						else {
							a.load(8, Asm.R11, JitX64.mem(obj, Val.OBJ_OVERFLOW));
							a.load(8, d, JitX64.mem(Asm.R11, (sl - Val.OBJ_INLINE_N) * 8));
						}
						if (k < n - 1) {
							a.jmp(done);
							a.bind(next);
						}
					}
					a.bind(done);
					putGpr(ins.id, d);
					return;
				}
				var d = gdst(ins.id);
				var src = getGpr(ins.a, Asm.RAX);
				var deopt = deoptLabels[ins.deoptId];
				var done = a.newLabel();
				untagChecked(Asm.RAX, src, 4, deopt);
				a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID));
				var last = cnt - 1;
				for (w in 0...cnt) {
					var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
					var sid = Mem.getI32(ic, off);
					var sl = Mem.getI32(ic, off + 4);
					var nextW = w < last ? a.newLabel() : deopt;
					a.aluRI(Asm.CMP, 4, Asm.RCX, sid);
					a.jcc(CC.NE, nextW);
					if (sl >= 0) {
						if (sl < Val.OBJ_INLINE_N) {
							a.load(8, d, JitX64.mem(Asm.RAX, Val.OBJ_INLINE + sl * 8));
						} else {
							a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.OBJ_OVERFLOW));
							a.load(8, d, JitX64.mem(Asm.R11, (sl - Val.OBJ_INLINE_N) * 8));
						}
					} else {
						movI64(d, Mem.getI64(ic, off + 8));
					}
					if (w < last) {
						a.jmp(done);
						a.bind(nextW);
					}
				}
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.GET_PROP_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
				var key = Mem.getPtr(ic, Val.PIC_NAME);
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (key == Rt.sPrototype) {
					getGprIn(ins.a, Asm.RAX);
					var slow = a.newLabel(), done = a.newLabel();
					checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN (-6)
					untagPtr(Asm.RCX, Asm.RAX);
					a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_CTOR_PROTO));
					a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, slow);
					aluRipConst(Asm.CMP, Asm.RDX, Val.NULL()); a.jcc(CC.E, slow);
					a.movRR(8, Asm.RAX, Asm.RDX);
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, argReg(0));
						movPtr(argReg(1), ic);
						callHelper(JitA64.H_GET_PROP); checkExc();
						a.jmp(done);
					});
				} else if (cnt >= 1 && cnt <= Val.PIC_MAX_WAYS) {
					var hasObj = false, hasArr = false, hasStr = false, hasFn = false;
					var arrVal:I64 = (0 : I64), strVal:I64 = (0 : I64);
					for (w in 0...cnt) {
						var sid = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
						var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
						if (sid > 0 || sid <= -100000000) hasObj = true;
						else if (sid == -5 && sl == -1) { hasArr = true; arrVal = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8); }
						else if (sid == -3 && sl == -1) { hasStr = true; strVal = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8); }
						else if (sid == -6 || (sid <= -10000 && sid > -100000000) || (sid < -1000 && sid > -10000)) hasFn = true;
					}
					if (hasObj || hasArr || hasStr || hasFn) {
						getGprIn(ins.a, Asm.RAX);
						var slow = a.newLabel(), done = a.newLabel();
						var ep = Mem.getI32(ic, Val.PIC_EPOCH);
						if (hasObj) {
							var notObj = a.newLabel();
							checkTag(Asm.RAX, 4); a.jcc(CC.NE, notObj);
							untagPtr(Asm.RCX, Asm.RAX); // RCX = Obj*
							a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID));
							for (w in 0...cnt) {
								var sid = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
								var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
								if (sid <= 0 && sid > -100000000) continue;
								var nextW = a.newLabel();
								if (sid <= -100000000) {
									var rshId = -100000000 - sid;
									a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, nextW);
									a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.OBJ_OVERFLOW));
									a.testRR(8, Asm.R11, Asm.R11); a.jcc(CC.E, nextW);
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, Val.SH_ID));
									a.aluRI(Asm.CMP, 4, Asm.R11, rshId); a.jcc(CC.NE, nextW);
									loadHelpers(Asm.R11);
									a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
									a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(Asm.RAX, pval);
									a.jmp(done);
									a.bind(nextW);
									continue;
								}
								a.aluRI(Asm.CMP, 4, Asm.RDX, sid);
								a.jcc(CC.NE, nextW);
								if (sl >= 0) {
									if (sl < Val.OBJ_INLINE_N) {
										a.load(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.OBJ_INLINE + sl * 8));
									} else {
										a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.OBJ_OVERFLOW));
										a.load(8, Asm.RAX, JitX64.mem(Asm.R11, (sl - Val.OBJ_INLINE_N) * 8));
									}
									a.jmp(done);
								} else if (sl == -1) {
									loadHelpers(Asm.R11);
									a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
									a.aluRI(Asm.CMP, 4, Asm.R11, ep);
									a.jcc(CC.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(Asm.RAX, pval);
									a.jmp(done);
								}
								a.bind(nextW);
							}
							a.jmp(slow);
							a.bind(notObj);
						}
						if (hasArr) {
							var notArr = a.newLabel();
							checkTag(Asm.RAX, 5); a.jcc(CC.NE, notArr);
							untagPtr(Asm.RCX, Asm.RAX);
							a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.ARR_FLAGS));
							a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, slow);
							loadHelpers(Asm.R11);
							a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
							a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
							a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
							Gc.jitPinnedVals.push(arrVal);
							movI64(Asm.RAX, arrVal);
							a.jmp(done);
							a.bind(notArr);
						}
						if (hasStr) {
							var notStr = a.newLabel();
							checkTag(Asm.RAX, 3); a.jcc(CC.NE, notStr);
							loadHelpers(Asm.R11);
							a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
							a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
							a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
							Gc.jitPinnedVals.push(strVal);
							movI64(Asm.RAX, strVal);
							a.jmp(done);
							a.bind(notStr);
						}
						if (hasFn) {
							var notFn = a.newLabel();
							checkTag(Asm.RAX, 6); a.jcc(CC.NE, notFn);
							untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
							a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROPS)); // RDX = FN_PROPS
							for (w in 0...cnt) {
								var ws = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
								var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
								if (ws == -6 && sl >= 0) {
									var psid = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8).toInt();
									var nextW = a.newLabel();
									a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, nextW);
									a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.OBJ_SHAPE_ID));
									a.aluRI(Asm.CMP, 4, Asm.R11, psid); a.jcc(CC.NE, nextW);
									if (sl < Val.OBJ_INLINE_N) {
										a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, Val.OBJ_INLINE + sl * 8));
									} else {
										a.load(8, Asm.R11, JitX64.mem(Asm.RDX, Val.OBJ_OVERFLOW));
										a.load(8, Asm.RAX, JitX64.mem(Asm.R11, (sl - Val.OBJ_INLINE_N) * 8));
									}
									a.jmp(done);
									a.bind(nextW);
								} else if (ws == -6 && sl == -1) {
									var nextW = a.newLabel();
									a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.NE, nextW);
									a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_PROTO));
									aluRipConst(Asm.CMP, Asm.R11, Val.NULL()); a.jcc(CC.NE, nextW);
									loadHelpers(Asm.R11);
									a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
									a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(Asm.RAX, pval);
									a.jmp(done);
									a.bind(nextW);
								} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
									var psid = -10000 - ws;
									var nextW = a.newLabel();
									a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, nextW);
									a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.OBJ_SHAPE_ID));
									a.aluRI(Asm.CMP, 4, Asm.R11, psid); a.jcc(CC.NE, nextW);
									a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_PROTO));
									aluRipConst(Asm.CMP, Asm.R11, Val.NULL()); a.jcc(CC.NE, nextW);
									loadHelpers(Asm.R11);
									a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
									a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(Asm.RAX, pval);
									a.jmp(done);
									a.bind(nextW);
								} else if (ws < -1000 && ws > -10000 && sl == -1) {
									var bpid = ws + 1000;
									var nextW = a.newLabel();
									a.load(4, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
									a.aluRI(Asm.CMP, 4, Asm.R11, bpid); a.jcc(CC.NE, nextW);
									loadHelpers(Asm.R11);
									a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
									a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
									a.aluRI(Asm.CMP, 4, Asm.R11, ep); a.jcc(CC.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(Asm.RAX, pval);
									a.jmp(done);
									a.bind(nextW);
								}
							}
							a.bind(notFn);
						}
						a.jmp(slow);
						a.bind(done);
						putGpr(ins.id, Asm.RAX);
						cold.push(() -> {
							a.bind(slow);
							getGprIn(ins.a, argReg(0));
							movPtr(argReg(1), ic);
							callHelper(JitA64.H_GET_PROP); checkExc();
							a.jmp(done);
						});
					} else {
						getGprIn(ins.a, argReg(0));
						movPtr(argReg(1), ic);
						callHelper(JitA64.H_GET_PROP); checkExc();
						putGpr(ins.id, Asm.RAX);
					}
				} else {
					getGprIn(ins.a, argReg(0));
					movPtr(argReg(1), ic);
					callHelper(JitA64.H_GET_PROP); checkExc();
					putGpr(ins.id, Asm.RAX);
				}

			case SsaOp.SET_PROP_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt >= 1 && cnt <= 4) {
					getGprIn(ins.a, Asm.RAX);
					var slow = a.newLabel(), done = a.newLabel();
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow);
					untagPtr(Asm.RCX, Asm.RAX); // RCX = Obj*
					a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID));
					for (w in 0...cnt) {
						var sid = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
						var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
						var dstSh = Mem.getPtr(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
						if (sid <= 0 || sl < 0) continue;
						if (!dstSh.isNull() && sl >= Val.OBJ_INLINE_N) continue;
						// a way to a tracked field (Heap.fieldTypes): store only a value of its type, else the helper
						var ft = (sid & Val.Heap.FT_WAY_BIT) != 0 ? Val.Heap.wayFieldType(sid, sl, dstSh) : Val.Heap.FT_GENERIC;
						if (ft == Val.Heap.FT_NONE) continue;
						sid &= ~Val.Heap.FT_WAY_BIT;
						var nextW = a.newLabel();
						a.aluRI(Asm.CMP, 4, Asm.RDX, sid);
						a.jcc(CC.NE, nextW);
						getGprIn(ins.b, Asm.RAX);
						if (ft == Val.Heap.FT_INT) {
							cmpTint(Asm.RAX); a.jcc(CC.B, slow);
						} else if (ft > 0) {
							untagChecked(Asm.R11, Asm.RAX, 4, slow);
							a.aluMI(Asm.CMP, 4, JitX64.mem(Asm.R11, Val.OBJ_SHAPE_ID), ft); a.jcc(CC.NE, slow);
						}
						if (sl < Val.OBJ_INLINE_N) {
							a.store(8, JitX64.mem(Asm.RCX, Val.OBJ_INLINE + sl * 8), Asm.RAX);
						} else {
							a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.OBJ_OVERFLOW));
							a.store(8, JitX64.mem(Asm.R11, (sl - Val.OBJ_INLINE_N) * 8), Asm.RAX);
						}
						if (!dstSh.isNull()) {
							movPtr(Asm.R11, dstSh);
							a.store(8, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE), Asm.R11);
							a.movRI(4, Asm.R11, Mem.getI32(dstSh, Val.SH_ID));
							a.store(4, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID), Asm.R11);
						}
						emitWb(Asm.RCX, ins.b);
						a.jmp(done);
						a.bind(nextW);
					}
					a.jmp(slow);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, Asm.RAX);
						getGprIn(ins.b, Asm.RDX);
						if (win) {
							a.movRR(8, Asm.R8, Asm.RDX);
							a.movRR(8, Asm.RCX, Asm.RAX);
							movPtr(Asm.RDX, ic);
						} else {
							a.movRR(8, Asm.RDI, Asm.RAX);
							movPtr(Asm.RSI, ic);
						}
						callHelper(JitA64.H_SET_PROP); checkExc();
						a.jmp(done);
					});
				} else {
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RDX);
					if (win) {
						a.movRR(8, Asm.R8, Asm.RDX);
						a.movRR(8, Asm.RCX, Asm.RAX);
						movPtr(Asm.RDX, ic);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						movPtr(Asm.RSI, ic);
					}
					callHelper(JitA64.H_SET_PROP); checkExc();
				}

			case SsaOp.GET_ELEM_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var eic = ip.elemIcs.add(ins.imm * Val.EIC_SIZE);
				var kinds = Mem.getI32(eic, Val.EIC_KINDS);
				if (kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow); // T_ARR (-5)
					var idxOk = a.newLabel();
					cmpTint(Asm.RCX); a.jcc(CC.AE, idxOk);
					aluRipConst(Asm.CMP, Asm.RCX, Val.TAG_MIN()); a.jcc(CC.AE, slow);
					a.movqXR(Asm.XMM0, Asm.RCX);
					a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
					a.cvtsi2sd(4, 1, Asm.RCX);
					a.ucomisdRR(Asm.XMM0, 1); a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
					a.bind(idxOk);
					a.movRR(4, Asm.RCX, Asm.RCX); // zero-extend u32 idx
					untagPtr(Asm.RDX, Asm.RAX); // RDX = Arr*
					a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.ARR_LEN));
					a.aluRR(Asm.CMP, 4, Asm.RCX, Asm.R11); a.jcc(CC.AE, slow);
					a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.ARR_KIND));
					a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, Val.ARR_DATA));
					var notInt = a.newLabel(), notVal = a.newLabel();
					a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, notInt);
					a.load(4, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 4));
					boxIntTag(Asm.RAX);
					a.jmp(done);
					a.bind(notInt);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_VAL); a.jcc(CC.A, notVal);
					a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 8));
					a.jmp(done);
					a.bind(notVal);
					var isHi = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY_INT); a.jcc(CC.E, isHi);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY_DBL); a.jcc(CC.A, slow); // ELEM_HOLEY(3) or ELEM_HOLEY_DBL(4)
					a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 8));
					aluRipConst(Asm.CMP, Asm.RAX, Val.HOLE()); a.jcc(CC.E, slow);
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
					cold.push(() -> {
						// ELEM_HOLEY_INT (a hole goes the slow way)
						a.bind(isHi);
						a.load(4, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 4));
						a.aluRI(Asm.CMP, 4, Asm.RAX, Val.HOLE_I32); a.jcc(CC.E, slow);
						boxIntTag(Asm.RAX);
						a.jmp(done);
						a.bind(slow);
						getGprIn(ins.a, Asm.RAX);
						getGprIn(ins.b, Asm.RCX);
						if (win) {
							a.movRR(8, Asm.RDX, Asm.RCX);
							a.movRR(8, Asm.RCX, Asm.RAX);
							movPtr(Asm.R8, eic);
						} else {
							a.movRR(8, Asm.RDI, Asm.RAX);
							a.movRR(8, Asm.RSI, Asm.RCX);
							movPtr(Asm.RDX, eic);
						}
						callHelper(JitA64.H_GET_ELEM); checkExc();
						a.jmp(done);
					});
				} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow); // T_OBJ (-4)
					cmpTint(Asm.RCX); a.jcc(CC.B, slow);
					a.movRR(4, Asm.RCX, Asm.RCX);
					untagPtr(Asm.RDX, Asm.RAX); // RDX = Obj*
					a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.OBJ_SHAPE_ID));
					a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, slow);
					a.load(4, Asm.R11, JitX64.mem(Asm.RDX, Val.OBJ_CAP));
					a.testRI(4, Asm.R11, 0x40000000); a.jcc(CC.NE, slow);
					a.aluRR(Asm.CMP, 4, Asm.RCX, Asm.R11); a.jcc(CC.AE, slow);
					a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, Val.OBJ_OVERFLOW));
					a.load(8, Asm.RAX, JitX64.mem(Asm.RDX, 0, Asm.RCX, 8));
					aluRipConst(Asm.CMP, Asm.RAX, Val.HOLE()); a.jcc(CC.E, slow);
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, Asm.RAX);
						getGprIn(ins.b, Asm.RCX);
						if (win) {
							a.movRR(8, Asm.RDX, Asm.RCX);
							a.movRR(8, Asm.RCX, Asm.RAX);
							movPtr(Asm.R8, eic);
						} else {
							a.movRR(8, Asm.RDI, Asm.RAX);
							a.movRR(8, Asm.RSI, Asm.RCX);
							movPtr(Asm.RDX, eic);
						}
						callHelper(JitA64.H_GET_ELEM); checkExc();
						a.jmp(done);
					});
				} else {
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					if (win) {
						a.movRR(8, Asm.RDX, Asm.RCX);
						a.movRR(8, Asm.RCX, Asm.RAX);
						movPtr(Asm.R8, eic);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						a.movRR(8, Asm.RSI, Asm.RCX);
						movPtr(Asm.RDX, eic);
					}
					callHelper(JitA64.H_GET_ELEM); checkExc();
					putGpr(ins.id, Asm.RAX);
				}

			case SsaOp.SET_ELEM_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var eic = ip.elemIcs.add(ins.imm * Val.EIC_SIZE);
				var kinds = Mem.getI32(eic, Val.EIC_KINDS);
				if (kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					getGprIn(ins.c, Asm.RDX);
					checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow); // T_ARR (-5)
					var idxOk = a.newLabel();
					cmpTint(Asm.RCX); a.jcc(CC.AE, idxOk);
					aluRipConst(Asm.CMP, Asm.RCX, Val.TAG_MIN()); a.jcc(CC.AE, slow);
					a.movqXR(Asm.XMM0, Asm.RCX);
					a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
					a.cvtsi2sd(4, 1, Asm.RCX);
					a.ucomisdRR(Asm.XMM0, 1); a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
					a.bind(idxOk);
					a.movRR(4, Asm.RCX, Asm.RCX); // zero-extend u32 idx
					untagPtr(Asm.RAX, Asm.RAX); // RAX = Arr*
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_LEN));
					var inBounds = a.newLabel();
					a.aluRR(Asm.CMP, 4, Asm.RCX, Asm.R11); a.jcc(CC.B, inBounds);
					// Append fast path: idx == len && len < cap
					a.jcc(CC.NE, slow);
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_CAP));
					a.aluRR(Asm.CMP, 4, Asm.RCX, Asm.R11); a.jcc(CC.AE, slow);
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_KIND));
					var appNotInt = a.newLabel();
					a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, appNotInt);
					cmpTint(Asm.RDX); a.jcc(CC.B, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(4, JitX64.mem(Asm.R11, 0, Asm.RCX, 4), Asm.RDX);
					a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
					a.store(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), Asm.RCX);
					a.jmp(done);
					a.bind(appNotInt);
					var appNotHi = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY_INT); a.jcc(CC.NE, appNotHi);
					cmpTint(Asm.RDX); a.jcc(CC.B, slow);
					a.aluRI(Asm.CMP, 4, Asm.RDX, Val.HOLE_I32); a.jcc(CC.E, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(4, JitX64.mem(Asm.R11, 0, Asm.RCX, 4), Asm.RDX);
					a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
					a.store(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), Asm.RCX);
					a.jmp(done);
					a.bind(appNotHi);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_VAL); a.jcc(CC.B, slow);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY); a.jcc(CC.A, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
					a.store(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), Asm.RCX);
					emitWb(Asm.RAX, ins.c);
					a.jmp(done);

					a.bind(inBounds);
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_KIND));
					var notInt = a.newLabel();
					a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, notInt);
					cmpTint(Asm.RDX); a.jcc(CC.B, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(4, JitX64.mem(Asm.R11, 0, Asm.RCX, 4), Asm.RDX);
					a.jmp(done);
					a.bind(notInt);
					var notDbl = a.newLabel(), dblInt = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_DBL); a.jcc(CC.NE, notDbl);
					aluRipConst(Asm.CMP, Asm.RDX, Val.TAG_MIN()); a.jcc(CC.AE, dblInt);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					a.jmp(done);
					a.bind(dblInt);
					cmpTint(Asm.RDX); a.jcc(CC.B, slow);
					a.cvtsi2sd(4, Asm.XMM0, Asm.RDX);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.movsdMR(JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.XMM0);
					a.jmp(done);
					a.bind(notDbl);
					var notHoley = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_VAL); a.jcc(CC.B, slow);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY); a.jcc(CC.A, notHoley);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					emitWb(Asm.RAX, ins.c);
					a.jmp(done);
					a.bind(notHoley);
					var notHi = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY_INT); a.jcc(CC.NE, notHi);
					cmpTint(Asm.RDX); a.jcc(CC.B, slow);
					a.aluRI(Asm.CMP, 4, Asm.RDX, Val.HOLE_I32); a.jcc(CC.E, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(4, JitX64.mem(Asm.R11, 0, Asm.RCX, 4), Asm.RDX);
					a.jmp(done);
					a.bind(notHi);
					a.aluRI(Asm.CMP, 4, Asm.R11, Val.ELEM_HOLEY_DBL); a.jcc(CC.NE, slow);
					var hdNonDbl = a.newLabel();
					aluRipConst(Asm.CMP, Asm.RDX, Val.TAG_MIN()); a.jcc(CC.AE, hdNonDbl);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					a.jmp(done);
					a.bind(hdNonDbl);
					a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_HOLEY);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.ARR_DATA));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					emitWb(Asm.RAX, ins.c);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, Asm.RAX);
						getGprIn(ins.b, Asm.RCX);
						getGprIn(ins.c, Asm.RDX);
						if (win) {
							a.movRR(8, Asm.R8, Asm.RDX);
							a.movRR(8, Asm.RDX, Asm.RCX);
							a.movRR(8, Asm.RCX, Asm.RAX);
							movPtr(Asm.R9, eic);
						} else {
							a.movRR(8, Asm.RDI, Asm.RAX);
							a.movRR(8, Asm.RSI, Asm.RCX);
							movPtr(Asm.RCX, eic);
						}
						callHelper(JitA64.H_SET_ELEM); checkExc();
						a.jmp(done);
					});
				} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					getGprIn(ins.c, Asm.RDX);
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow); // T_OBJ (-4)
					cmpTint(Asm.RCX); a.jcc(CC.B, slow);
					a.movRR(4, Asm.RCX, Asm.RCX);
					untagPtr(Asm.RAX, Asm.RAX); // RAX = Obj*
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID));
					a.testRR(4, Asm.R11, Asm.R11); a.jcc(CC.NE, slow);
					a.load(4, Asm.R11, JitX64.mem(Asm.RAX, Val.OBJ_CAP));
					a.testRI(4, Asm.R11, 0x40000000); a.jcc(CC.NE, slow);
					a.aluRR(Asm.CMP, 4, Asm.RCX, Asm.R11); a.jcc(CC.AE, slow);
					a.load(8, Asm.R11, JitX64.mem(Asm.RAX, Val.OBJ_OVERFLOW));
					a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RDX);
					emitWb(Asm.RAX, ins.c);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, Asm.RAX);
						getGprIn(ins.b, Asm.RCX);
						getGprIn(ins.c, Asm.RDX);
						if (win) {
							a.movRR(8, Asm.R8, Asm.RDX);
							a.movRR(8, Asm.RDX, Asm.RCX);
							a.movRR(8, Asm.RCX, Asm.RAX);
							movPtr(Asm.R9, eic);
						} else {
							a.movRR(8, Asm.RDI, Asm.RAX);
							a.movRR(8, Asm.RSI, Asm.RCX);
							movPtr(Asm.RCX, eic);
						}
						callHelper(JitA64.H_SET_ELEM); checkExc();
						a.jmp(done);
					});
				} else {
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					getGprIn(ins.c, Asm.RDX);
					if (win) {
						a.movRR(8, Asm.R8, Asm.RDX);
						a.movRR(8, Asm.RDX, Asm.RCX);
						a.movRR(8, Asm.RCX, Asm.RAX);
						movPtr(Asm.R9, eic);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						a.movRR(8, Asm.RSI, Asm.RCX);
						movPtr(Asm.RCX, eic);
					}
					callHelper(JitA64.H_SET_ELEM); checkExc();
				}

			case SsaOp.GET_LEN_IC:
				getGprIn(ins.a, Asm.RAX);
				var notArr = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				a.movRR(8, Asm.RCX, Asm.RAX);
				a.shiftI(Asm.SAR, 8, Asm.RCX, 48);
				a.aluRI(Asm.CMP, 8, Asm.RCX, -5); // T_ARR
				a.jcc(CC.NE, notArr);
				untagPtr(Asm.RDX, Asm.RAX);
				a.load(4, Asm.RAX, JitX64.mem(Asm.RDX, Val.ARR_LEN));
				boxIntTag(Asm.RAX);
				a.jmp(done);
				a.bind(notArr);
				a.aluRI(Asm.CMP, 8, Asm.RCX, -3); // T_STR
				a.jcc(CC.NE, slow);
				untagPtr(Asm.RDX, Asm.RAX);
				a.load(4, Asm.RAX, JitX64.mem(Asm.RDX, Val.STR_LEN));
				boxIntTag(Asm.RAX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					a.movRR(8, argReg(0), Asm.RAX);
					callHelper(JitA64.H_GET_LEN); checkExc();
					a.jmp(done);
				});

			case SsaOp.STR_ADD_INT:
				var saved = saveCallerRegs();
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				if (win) {
					a.movRR(4, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
					a.movRI(4, Asm.R8, ins.imm);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(4, Asm.RSI, Asm.RCX);
					a.movRI(4, Asm.RDX, ins.imm);
				}
				callHelper(JitA64.H_STR_ADD_INT);
				restoreCallerRegs(saved);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STR_ADD_STR:
				var saved = saveCallerRegs();
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				if (win) {
					a.movRR(8, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(8, Asm.RSI, Asm.RCX);
				}
				callHelper(JitA64.H_STR_ADD_STR);
				restoreCallerRegs(saved);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.BIN_VAL_HELPER:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				if (win) {
					a.movRR(8, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(8, Asm.RSI, Asm.RCX);
				}
				callHelper(ins.imm); checkExc();
				putGpr(ins.id, Asm.RAX);

			case SsaOp.UNARY_VAL_HELPER:
				getGprIn(ins.a, argReg(0));
				callHelper(ins.imm); checkExc();
				putGpr(ins.id, Asm.RAX);

			case SsaOp.REL_CMP_H:
				// both ints: a signed compare inline; anything else: H_REL_CMP (Rt.relCmp; -1 = exception)
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var slow = a.newLabel(), done = a.newLabel();
				cmpTint(Asm.RAX); a.jcc(CC.B, slow);
				cmpTint(Asm.RCX); a.jcc(CC.B, slow);
				var cc = switch ins.imm { case SsaCmp.LT: CC.L; case SsaCmp.LTE: CC.LE; case SsaCmp.GT: CC.G; case _: CC.GE; };
				a.movRI(4, Asm.RDX, 0); a.movRI(4, Asm.R11, 1);
				a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.RCX);
				a.cmovRR(cc, 4, Asm.RDX, Asm.R11);
				a.movRR(4, Asm.RAX, Asm.RDX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					if (win) {
						a.movRR(8, Asm.RDX, Asm.RCX);
						a.movRR(8, Asm.RCX, Asm.RAX);
						a.movRI(4, Asm.R8, ins.imm);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						a.movRR(8, Asm.RSI, Asm.RCX);
						a.movRI(4, Asm.RDX, ins.imm);
					}
					callHelper(JitA64.H_REL_CMP);
					a.testRR(4, Asm.RAX, Asm.RAX);
					a.jcc(CC.S, excTarget());
					a.jmp(done);
				});

			case SsaOp.LOOSE_EQ_H:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				var notBothInt = a.newLabel(), notBothNum = a.newLabel(), notBothObj = a.newLabel(), notANull = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				var eqCC = ins.imm == 1 ? CC.E : CC.NE;
				// Fast 0: both in the object family (T_FN..T_OBJ): identity. This op is chosen once the int
				// speculation deopted, so objects come first.
				if (!isBoxedInt(ins.a) && !isBoxedInt(ins.b)) {
					var notObjPair = a.newLabel();
					a.movRR(8, Asm.RDX, Asm.RAX); a.shiftI(Asm.SHR, 8, Asm.RDX, 48);
					a.aluRI(Asm.SUB, 4, Asm.RDX, Val.T_FN);
					a.aluRI(Asm.CMP, 4, Asm.RDX, 2); a.jcc(CC.A, notObjPair);
					a.movRR(8, Asm.R11, Asm.RCX); a.shiftI(Asm.SHR, 8, Asm.R11, 48);
					a.aluRI(Asm.SUB, 4, Asm.R11, Val.T_FN);
					a.aluRI(Asm.CMP, 4, Asm.R11, 2); a.jcc(CC.A, notObjPair);
					a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
					a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
					a.setcc(eqCC, Asm.RDX);
					a.movRR(4, Asm.RAX, Asm.RDX);
					a.jmp(done);
					a.bind(notObjPair);
				}
				// Fast 1: both INT (>= TAG_INT); a side known to hold an int is not tested
				if (!isBoxedInt(ins.a)) { cmpTint(Asm.RAX); a.jcc(CC.B, notBothInt); }
				if (!isBoxedInt(ins.b)) { cmpTint(Asm.RCX); a.jcc(CC.B, notBothInt); }
				a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
				a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.RCX);
				a.setcc(eqCC, Asm.RDX);
				a.movRR(4, Asm.RAX, Asm.RDX);
				a.jmp(done);
				a.bind(notBothInt);
				// Fast 1b: both NUM (INT or DOUBLE)
				movI64(Asm.R11, Val.TAG_MIN());
				var aIsDbl = a.newLabel(), aGotF = a.newLabel(), bIsDbl = a.newLabel(), bGotF = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R11); a.jcc(CC.B, aIsDbl);
				cmpTint(Asm.RAX); a.jcc(CC.B, notBothNum);
				a.cvtsi2sd(4, Asm.XMM0, Asm.RAX); a.jmp(aGotF);
				a.bind(aIsDbl); a.movqXR(Asm.XMM0, Asm.RAX);
				a.bind(aGotF);
				a.aluRR(Asm.CMP, 8, Asm.RCX, Asm.R11); a.jcc(CC.B, bIsDbl);
				cmpTint(Asm.RCX); a.jcc(CC.B, notBothNum);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX); a.jmp(bGotF);
				a.bind(bIsDbl); a.movqXR(Asm.XMM0 + 1, Asm.RCX);
				a.bind(bGotF);
				var fRes0 = a.newLabel(), fRes1 = a.newLabel();
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				if (ins.imm == 1) {
					a.jcc(CC.P, fRes0);
					a.jcc(CC.E, fRes1);
					a.bind(fRes0); a.movRI(4, Asm.RAX, 0); a.jmp(done);
					a.bind(fRes1); a.movRI(4, Asm.RAX, 1); a.jmp(done);
				} else {
					a.jcc(CC.P, fRes1);
					a.jcc(CC.NE, fRes1);
					a.movRI(4, Asm.RAX, 0); a.jmp(done);
					a.bind(fRes1); a.movRI(4, Asm.RAX, 1); a.jmp(done);
				}
				a.bind(notBothNum);
				// Fast 2: both in Object family (T_FN..T_OBJ: 0xFFFA..0xFFFC)
				a.movRR(8, Asm.RDX, Asm.RAX); a.shiftI(Asm.SHR, 8, Asm.RDX, 48);
				a.aluRI(Asm.SUB, 4, Asm.RDX, Val.T_FN);
				a.aluRI(Asm.CMP, 4, Asm.RDX, 2); a.jcc(CC.A, notBothObj);
				a.movRR(8, Asm.R11, Asm.RCX); a.shiftI(Asm.SHR, 8, Asm.R11, 48);
				a.aluRI(Asm.SUB, 4, Asm.R11, Val.T_FN);
				a.aluRI(Asm.CMP, 4, Asm.R11, 2); a.jcc(CC.A, notBothObj);
				a.movRI(4, Asm.RDX, 0); a.movRI(4, Asm.R11, 1);
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				a.cmovRR(eqCC, 4, Asm.RDX, Asm.R11);
				a.movRR(4, Asm.RAX, Asm.RDX);
				a.jmp(done);
				a.bind(notBothObj);
				// Fast 3: either is null/undefined ((v - UNDEF) <= 1 unsigned)
				movI64(Asm.RDX, Val.UNDEF());
				a.movRR(8, Asm.R11, Asm.RAX); a.aluRR(Asm.SUB, 8, Asm.R11, Asm.RDX);
				a.aluRI(Asm.CMP, 8, Asm.R11, 1); a.jcc(CC.A, notANull);
				a.movRR(8, Asm.R11, Asm.RCX); a.aluRR(Asm.SUB, 8, Asm.R11, Asm.RDX);
				a.movRI(4, Asm.RAX, 0); a.movRI(4, Asm.RDX, 1);
				a.aluRI(Asm.CMP, 8, Asm.R11, 1);
				a.cmovRR(ins.imm == 1 ? CC.BE : CC.A, 4, Asm.RAX, Asm.RDX);
				a.jmp(done);
				a.bind(notANull);
				a.movRR(8, Asm.R11, Asm.RCX); a.aluRR(Asm.SUB, 8, Asm.R11, Asm.RDX);
				a.aluRI(Asm.CMP, 8, Asm.R11, 1); a.jcc(CC.A, slow);
				a.movRI(4, Asm.RAX, ins.imm == 1 ? 0 : 1);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					if (win) {
						a.movRR(8, Asm.RDX, Asm.RCX);
						a.movRR(8, Asm.RCX, Asm.RAX);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						a.movRR(8, Asm.RSI, Asm.RCX);
					}
					callHelper(JitA64.H_LOOSE_EQ);
					a.testRR(4, Asm.RAX, Asm.RAX);
					a.jcc(CC.S, excTarget());
					if (ins.imm == 0) {
						a.movRI(4, Asm.RDX, 0); a.movRI(4, Asm.R11, 1);
						a.testRR(4, Asm.RAX, Asm.RAX);
						a.cmovRR(CC.E, 4, Asm.RDX, Asm.R11);
						a.movRR(4, Asm.RAX, Asm.RDX);
					}
					a.jmp(done);
				});

			case SsaOp.NEW_OBJ_H:
				var inlN = ins.imm == 2 || ins.imm == 8 ? ins.imm : 4;
				var allocSz = Val.objAllocSize(inlN);
				var rsh = inlN == 2 ? Heap.rootShape2 : (inlN == 8 ? Heap.rootShape8 : Heap.rootShape);
				var rsid = Mem.getI32(rsh, Val.SH_ID);
				var slow = a.newLabel(), done = a.newLabel();
				loadHelpers(Asm.R11);
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_HEAP_CTL * 8));
				a.load(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.HCTL_BUMP));
				a.lea(8, Asm.RDX, JitX64.mem(Asm.RAX, allocSz));
				a.aluRM(Asm.CMP, 8, Asm.RDX, JitX64.mem(Asm.RCX, Val.HCTL_LIMIT));
				a.jcc(CC.A, slow);
				a.store(8, JitX64.mem(Asm.RCX, Val.HCTL_BUMP), Asm.RDX);
				movI64(Asm.RDX, (allocSz : I64) | ((Val.GC_OBJ : I64) << 32));
				a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RDX);
				a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = Obj*
				a.movRI(4, Asm.RDX, rsid);
				a.store(4, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID), Asm.RDX);
				a.movRI(4, Asm.RDX, 0);
				a.store(4, JitX64.mem(Asm.RAX, Val.OBJ_CAP), Asm.RDX);
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_OVERFLOW), Asm.RDX);
				movPtr(Asm.RDX, rsh);
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE), Asm.RDX);
				a.load(8, Asm.RDX, JitX64.mem(Asm.R11, JitA64.H_CONST_OBJ_PROTO * 8));
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_PROTO), Asm.RDX);
				movI64(Asm.RDX, Val.TAG_OBJ());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RDX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					var saved = saveCallerRegs();
					movI64(argReg(0), Rt.objProto);
					a.movRI(4, argReg(1), inlN);
					callHelper(JitA64.H_NEW_OBJ_N);
					restoreCallerRegs(saved);
					a.jmp(done);
				});

			case SsaOp.NEW_ARR_H:
				var n = ins.args != null ? ins.args.length : 0;
				var allInt = n > 0 && n <= Val.ARR_INLINE_INT_CAP;
				var allDbl = n > 0 && n <= Val.ARR_INLINE_VAL_CAP;
				if (allInt || allDbl) {
					for (i in 0...n) {
						var ai = fn.insts[ins.args[i]];
						if (allInt && !(ai.rep == SsaRep.I32 || ai.op == SsaOp.BOX_I32 || (ai.op == SsaOp.CONST_VAL && Val.isInt(ai.imm64)))) allInt = false;
						if (allDbl && !(ai.op == SsaOp.BOX_F64 || (ai.op == SsaOp.CONST_VAL && Val.isDbl(ai.imm64)))) allDbl = false;
					}
				}
				if (n == 0 || allInt || allDbl || n <= Val.ARR_INLINE_VAL_CAP) {
					var slow = a.newLabel(), done = a.newLabel();
					loadHelpers(Asm.R11);
					a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_HEAP_CTL * 8));
					a.load(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.HCTL_BUMP));
					a.lea(8, Asm.RDX, JitX64.mem(Asm.RAX, Val.GC_ARR_ALLOC));
					a.aluRM(Asm.CMP, 8, Asm.RDX, JitX64.mem(Asm.RCX, Val.HCTL_LIMIT));
					a.jcc(CC.A, slow);
					a.store(8, JitX64.mem(Asm.RCX, Val.HCTL_BUMP), Asm.RDX);
					movI64(Asm.RDX, (Val.GC_ARR_ALLOC : I64) | ((Val.GC_ARR : I64) << 32));
					a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RDX);
					a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = Arr*
					a.lea(8, Asm.RDX, JitX64.mem(Asm.RAX, Val.ARR_INLINE));
					a.store(8, JitX64.mem(Asm.RAX, Val.ARR_DATA), Asm.RDX);
					a.load(8, Asm.RDX, JitX64.mem(Asm.R11, JitA64.H_CONST_ARR_PROTO * 8));
					a.store(8, JitX64.mem(Asm.RAX, Val.ARR_PROTO), Asm.RDX);
					a.storeI(8, JitX64.mem(Asm.RAX, Val.ARR_PROPS), 0);
					a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_FLAGS), 0);
					if (n == 0) {
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), 0);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_INT_CAP);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_INT);
					} else if (allInt) {
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), n);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_INT_CAP);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_INT);
						function isConstI(vid:Int):Bool {
							var vi = fn.insts[vid];
							return vi.op == SsaOp.CONST_I32 || (vi.op == SsaOp.BOX_I32 && fn.insts[vi.a].op == SsaOp.CONST_I32)
								|| (vi.op == SsaOp.CONST_VAL && Val.isInt(vi.imm64));
						}
						function constIVal(vid:Int):Int {
							var vi = fn.insts[vid];
							return vi.op == SsaOp.CONST_I32 ? vi.imm : (vi.op == SsaOp.BOX_I32 ? fn.insts[vi.a].imm : Val.asInt(vi.imm64));
						}
						var i = 0;
						while (i < n) {
							if (i + 1 < n && isConstI(ins.args[i]) && isConstI(ins.args[i + 1])) {
								var c0:I64 = (constIVal(ins.args[i]) : I64) & (0xFFFFFFFF : I64);
								var c1:I64 = (constIVal(ins.args[i + 1]) : I64) << 32;
								movI64(Asm.RDX, c0 | c1);
								a.store(8, JitX64.mem(Asm.RAX, Val.ARR_INLINE + i * 4), Asm.RDX);
								i += 2;
							} else {
								var r = getGpr(ins.args[i], Asm.RDX);
								a.store(4, JitX64.mem(Asm.RAX, Val.ARR_INLINE + i * 4), r);
								i++;
							}
						}
					} else if (allDbl) {
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), n);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_VAL_CAP);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_DBL);
						for (i in 0...n) {
							var r = getGpr(ins.args[i], Asm.RDX);
							a.store(8, JitX64.mem(Asm.RAX, Val.ARR_INLINE + i * 8), r);
						}
					} else if (n == 1) {
						var r = getGpr(ins.args[0], Asm.RDX);
						var notInt = a.newLabel(), isVal = a.newLabel(), elemDone = a.newLabel();
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), 1);
						cmpTint(r); a.jcc(CC.B, notInt);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_INT_CAP);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_INT);
						a.store(4, JitX64.mem(Asm.RAX, Val.ARR_INLINE), r);
						a.jmp(elemDone);
						a.bind(notInt);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_VAL_CAP);
						a.store(8, JitX64.mem(Asm.RAX, Val.ARR_INLINE), r);
						aluRipConst(Asm.CMP, r, Val.TAG_MIN()); a.jcc(CC.AE, isVal);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_DBL);
						a.jmp(elemDone);
						a.bind(isVal);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_VAL);
						a.bind(elemDone);
					} else {
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_LEN), n);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_VAL_CAP);
						a.storeI(4, JitX64.mem(Asm.RAX, Val.ARR_KIND), Val.ELEM_VAL);
						for (i in 0...n) {
							var r = getGpr(ins.args[i], Asm.RDX);
							a.store(8, JitX64.mem(Asm.RAX, Val.ARR_INLINE + i * 8), r);
						}
					}
					movI64(Asm.RDX, Val.TAG_ARR());
					a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RDX);
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
					cold.push(() -> {
						a.bind(slow);
						var saved = saveCallerRegs();
						var ab = n > 0 ? ((n * 8 + 15) & ~15) : 0;
						var sd = ab + (win ? 32 : 0);
						var aoff = win ? 32 : 0;
						if (sd > 0) a.aluRI(Asm.SUB, 8, Asm.RSP, sd);
						for (i in 0...n) {
							getGprIn(ins.args[i], Asm.RAX);
							if (fn.insts[ins.args[i]].rep == SsaRep.I32) {
								if (!zext[ins.args[i]]) a.movRR(4, Asm.RAX, Asm.RAX);
								boxIntTag(Asm.RAX);
							}
							a.store(8, JitX64.mem(Asm.RSP, aoff + i * 8), Asm.RAX);
						}
						if (n > 0) a.lea(8, argReg(0), JitX64.mem(Asm.RSP, aoff)) else a.movRI(4, argReg(0), 0);
						a.movRI(4, argReg(1), n);
						callHelper(JitA64.H_NEW_ARR);
						if (sd > 0) a.aluRI(Asm.ADD, 8, Asm.RSP, sd);
						restoreCallerRegs(saved);
						a.jmp(done);
					});
				} else {
					var ab = n > 0 ? ((n * 8 + 15) & ~15) : 0;
					var sd = ab + (win ? 32 : 0);
					var aoff = win ? 32 : 0;
					if (sd > 0) a.aluRI(Asm.SUB, 8, Asm.RSP, sd);
					for (i in 0...n) {
						getGprIn(ins.args[i], Asm.RAX);
						a.store(8, JitX64.mem(Asm.RSP, aoff + i * 8), Asm.RAX);
					}
					if (n > 0) a.lea(8, argReg(0), JitX64.mem(Asm.RSP, aoff)) else a.movRI(4, argReg(0), 0);
					a.movRI(4, argReg(1), n);
					callHelper(JitA64.H_NEW_ARR);
					if (sd > 0) a.aluRI(Asm.ADD, 8, Asm.RSP, sd);
					putGpr(ins.id, Asm.RAX);
				}

			case SsaOp.CALL_NEW_IC:
				emitCallNew(ins);

			case SsaOp.ALLOC_CTOR_OBJ:
				var deopt = deoptLabels[ins.deoptId];
				var slowAlloc = a.newLabel(), done = a.newLabel(), generic = a.newLabel();
				var ntConst = constFnOf(ins.a);
				var known = knownCtorProto != (0 : I64);
				if (known) {
					movI64(Asm.RDX, knownCtorProto); // RDX = ctorProto Val, as the guard just checked
				} else {
					if (ntConst != (0 : I64)) {
						Gc.jitPinnedVals.push(ntConst);
						movPtr(Asm.RCX, Val.asPtr(ntConst)); // RCX = ntFn*
					} else {
						getGprIn(ins.a, Asm.RAX);
						untagChecked(Asm.RCX, Asm.RAX, 6, deopt); // RCX = ntFn*
					}
					a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_CTOR_PROTO)); // RDX = ctorProto Val
				}
				var hint = known ? knownCtorProto : SsaOp.ctorProtoHint(fn, ins);
				var rsh = SsaOp.ctorRootShape(hint);
				if (!rsh.isNull() && ins.imm != 0 && Mem.getI32(rsh, Val.SH_ID) != ins.imm) rsh = Ptr.nil();
				if (!rsh.isNull()) {
					// The prototype seen when compiling, and its root shape: when both still hold, size, shape id and
					// shape are constants. Checked here, so nothing is assumed of the code before. RDX stays ctorProto.
					var sz = Mem.getI32(rsh, Val.SH_ALLOC_SZ);
					if (!known) {
						aluRipConst(Asm.CMP, Asm.RDX, hint);
						a.jcc(CC.NE, generic);
					}
					movPtr(Asm.R11, Val.asPtr(hint));
					a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.OBJ_OVERFLOW));
					aluRipConst(Asm.CMP, Asm.R11, rsh.toI64());
					a.jcc(CC.NE, generic);
					movPtr(Asm.R11, Heap.ctl);
					a.load(8, Asm.RAX, JitX64.mem(Asm.R11, Val.HCTL_BUMP));
					a.lea(8, Asm.RCX, JitX64.mem(Asm.RAX, sz));
					a.aluRM(Asm.CMP, 8, Asm.RCX, JitX64.mem(Asm.R11, Val.HCTL_LIMIT));
					a.jcc(CC.A, slowAlloc);
					a.store(8, JitX64.mem(Asm.R11, Val.HCTL_BUMP), Asm.RCX);
					movI64(Asm.RCX, (sz : I64) | ((Val.GC_OBJ : I64) << 32)); // header: size, kind GC_OBJ, mark 0, flags 0
					a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RCX);
					a.storeI(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_SHAPE_ID), Mem.getI32(rsh, Val.SH_ID)); // and OBJ_CAP = 0
					a.storeI(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_OVERFLOW), 0);
					movPtr(Asm.RCX, rsh);
					a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_SHAPE), Asm.RCX);
					a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_PROTO), Asm.RDX);
					aluRipConst(Asm.ADD, Asm.RAX, Val.TAG_OBJ() + (Val.GC_HDR : I64));
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
				}
				// Any prototype: read its root shape (RCX = ntFn*, RDX = ctorProto Val)
				// (a prototype not made yet: H_NEW_CTOR_OBJ makes it, unless a root shape was promised)
				var lazyProto = known || ins.imm != 0 ? deopt : a.newLabel();
				var emitGeneric = () -> {
					a.bind(generic);
					untagChecked(Asm.RCX, Asm.RDX, 4, lazyProto); // RCX = protoObj*
					a.aluMI(Asm.CMP, 4, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID), 0); a.jcc(CC.NE, deopt);
					a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, Val.OBJ_OVERFLOW)); // RCX = rootShape*
					a.testRR(8, Asm.RCX, Asm.RCX); a.jcc(CC.E, deopt);
					// imm: the root shape it promised (SsaOpt dropped a shape guard on that)
					if (ins.imm != 0) { a.aluMI(Asm.CMP, 4, JitX64.mem(Asm.RCX, Val.SH_ID), ins.imm); a.jcc(CC.NE, deopt); }
					// Inline bump-pointer allocate Obj (RCX = rootShape*, RDX = ctorProto Val, size = [RCX + SH_ALLOC_SZ])
					movPtr(Asm.R11, Heap.ctl);
					a.load(4, Asm.RAX, JitX64.mem(Asm.RCX, Val.SH_ALLOC_SZ));
					a.aluRM(Asm.ADD, 8, Asm.RAX, JitX64.mem(Asm.R11, Val.HCTL_BUMP));
					a.aluRM(Asm.CMP, 8, Asm.RAX, JitX64.mem(Asm.R11, Val.HCTL_LIMIT));
					a.jcc(CC.A, slowAlloc);
					a.store(8, JitX64.mem(Asm.R11, Val.HCTL_BUMP), Asm.RAX);
					a.load(4, Asm.R11, JitX64.mem(Asm.RCX, Val.SH_ALLOC_SZ));
					a.aluRR(Asm.SUB, 8, Asm.RAX, Asm.R11);
					a.store(4, JitX64.mem(Asm.RAX, 0), Asm.R11);
					a.storeI(4, JitX64.mem(Asm.RAX, 4), Val.GC_OBJ);
					a.load(4, Asm.R11, JitX64.mem(Asm.RCX, Val.SH_ID));
					a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_SHAPE_ID), Asm.R11); // and OBJ_CAP = 0
					a.storeI(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_OVERFLOW), 0);
					a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_SHAPE), Asm.RCX);
					a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR + Val.OBJ_PROTO), Asm.RDX);
					aluRipConst(Asm.ADD, Asm.RAX, Val.TAG_OBJ() + (Val.GC_HDR : I64));
				};
				if (rsh.isNull()) {
					emitGeneric();
					a.bind(done);
					putGpr(ins.id, Asm.RAX);
				} else {
					cold.push(() -> {
						emitGeneric();
						a.jmp(done);
					});
				}
				cold.push(() -> {
					a.bind(slowAlloc);
					var saved = saveCallerRegs();
					a.movRR(8, argReg(0), Asm.RDX); // ctorProto Val
					callHelper(JitA64.H_NEW_OBJ);
					restoreCallerRegs(saved);
					a.jmp(done);
				});
				if (lazyProto != deopt) cold.push(() -> {
					a.bind(lazyProto);
					if (ntConst != (0 : I64)) movI64(Asm.RAX, ntConst) else getGprIn(ins.a, Asm.RAX);
					var saved = saveCallerRegs();
					a.movRR(8, argReg(0), Asm.RAX); // new.target
					callHelper(JitA64.H_NEW_CTOR_OBJ);
					restoreCallerRegs(saved);
					a.jmp(done);
				});

			case SsaOp.CTOR_RET_SEL:
				getGprIn(ins.a, Asm.RAX);
				var rInst = getGpr(ins.b, Asm.RDX);
				a.movRR(8, Asm.RCX, Asm.RAX);
				a.shiftI(Asm.SAR, 8, Asm.RCX, 48);
				a.aluRI(Asm.ADD, 8, Asm.RCX, 6);
				a.aluRI(Asm.CMP, 8, Asm.RCX, 2);
				a.cmovRR(CC.A, 8, Asm.RAX, rInst);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.INSTANCEOF_FAST:
				var d = gdst(ins.id);
				var retF = a.newLabel(), retT = a.newLabel(), done = a.newLabel();
				emitInstanceof(ins, retT, retF);
				a.bind(retT);
				a.movRI(4, d, 1);
				a.jmp(done);
				a.bind(retF);
				a.aluRR(Asm.XOR, 4, d, d);
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.RX_EXEC_FAST:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				if (win) {
					a.movRR(8, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(8, Asm.RSI, Asm.RCX);
				}
				callHelper(JitA64.H_RX_EXEC);
				checkExc();
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STR_REPLACE_FAST:
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				getGprIn(ins.c, Asm.RDX);
				if (win) {
					a.movRR(8, Asm.R8, Asm.RDX);
					a.movRR(8, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(8, Asm.RSI, Asm.RCX);
				}
				callHelper(JitA64.H_STR_REPLACE);
				checkExc();
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STR_ADD3:
				var saved = saveCallerRegs();
				getGprIn(ins.a, Asm.RAX);
				getGprIn(ins.b, Asm.RCX);
				getGprIn(ins.c, Asm.RDX);
				if (win) {
					a.movRR(8, Asm.R8, Asm.RDX);
					a.movRR(8, Asm.RDX, Asm.RCX);
					a.movRR(8, Asm.RCX, Asm.RAX);
				} else {
					a.movRR(8, Asm.RDI, Asm.RAX);
					a.movRR(8, Asm.RSI, Asm.RCX);
				}
				callHelper(JitA64.H_STR_ADD3);
				restoreCallerRegs(saved);
				checkExc();
				putGpr(ins.id, Asm.RAX);

			case SsaOp.ARR_PUSH_FAST:
				var slow = a.newLabel(), done = a.newLabel(), notInt = a.newLabel(), notVal = a.newLabel();
				getGprIn(ins.a, Asm.RAX);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX); // RCX = Arr*
				a.load(4, Asm.RAX, JitX64.mem(Asm.RCX, Val.ARR_LEN));
				a.aluRM(Asm.CMP, 4, Asm.RAX, JitX64.mem(Asm.RCX, Val.ARR_CAP));
				a.jcc(CC.AE, slow);
				a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.ARR_KIND));
				a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.ARR_DATA));
				a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, notInt); // kind != ELEM_INT(0)
				getGprIn(ins.b, Asm.RDX);
				var firstPush = a.newLabel();
				cmpTint(Asm.RDX); a.jcc(CC.B, firstPush);
				a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.ARR_DATA));
				a.movRR(4, Asm.RAX, Asm.RAX);
				a.store(4, JitX64.mem(Asm.R11, 0, Asm.RAX, 4), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RAX, 1);
				a.store(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), Asm.RAX);
				a.jmp(done);
				a.bind(notInt);
				a.aluRI(Asm.CMP, 4, Asm.RDX, Val.ELEM_VAL); a.jcc(CC.NE, notVal);
				getGprIn(ins.b, Asm.RDX);
				a.movRR(4, Asm.RAX, Asm.RAX);
				a.store(8, JitX64.mem(Asm.R11, 0, Asm.RAX, 8), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RAX, 1);
				a.store(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), Asm.RAX);
				emitWb(Asm.RCX, ins.b);
				a.jmp(done);
				a.bind(notVal);
				a.aluRI(Asm.CMP, 4, Asm.RDX, Val.ELEM_DBL); a.jcc(CC.NE, slow);
				getGprIn(ins.b, Asm.RDX);
				aluRipConst(Asm.CMP, Asm.RDX, Val.TAG_MIN()); a.jcc(CC.AE, slow);
				a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.ARR_DATA));
				a.movRR(4, Asm.RAX, Asm.RAX);
				a.store(8, JitX64.mem(Asm.R11, 0, Asm.RAX, 8), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RAX, 1);
				a.store(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), Asm.RAX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					// The first element of an empty int array in its inline storage, not an int: the array takes
					// that element's kind (Heap.arrPush's transition). RCX = Arr*, RAX = len, RDX = value, R11 = data.
					a.bind(firstPush);
					a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.NE, slow);
					a.lea(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.ARR_INLINE));
					a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R11); a.jcc(CC.NE, slow);
					a.storeI(4, JitX64.mem(Asm.RCX, Val.ARR_CAP), Val.ARR_INLINE_VAL_CAP);
					a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RDX);
					a.storeI(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), 1);
					var isVal = a.newLabel();
					aluRipConst(Asm.CMP, Asm.RDX, Val.TAG_MIN()); a.jcc(CC.AE, isVal);
					a.storeI(4, JitX64.mem(Asm.RCX, Val.ARR_KIND), Val.ELEM_DBL);
					a.movRI(4, Asm.RAX, 1);
					a.jmp(done);
					a.bind(isVal);
					a.storeI(4, JitX64.mem(Asm.RCX, Val.ARR_KIND), Val.ELEM_VAL);
					a.movRI(4, Asm.RAX, 1);
					emitWb(Asm.RCX, ins.b);
					a.jmp(done);
					a.bind(slow);
					var saved = saveCallerRegs();
					getGprIn(ins.a, Asm.RAX);
					getGprIn(ins.b, Asm.RCX);
					if (win) {
						a.movRR(8, Asm.RDX, Asm.RCX);
						a.movRR(8, Asm.RCX, Asm.RAX);
					} else {
						a.movRR(8, Asm.RDI, Asm.RAX);
						a.movRR(8, Asm.RSI, Asm.RCX);
					}
					callHelper(JitA64.H_ARR_PUSH);
					restoreCallerRegs(saved);
					a.movRR(4, Asm.RAX, Asm.RAX);
					a.jmp(done);
				});

			case SsaOp.ARR_POP_FAST:
				var slow = a.newLabel(), done = a.newLabel(), notInt = a.newLabel();
				getGprIn(ins.a, Asm.RAX);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX); // RCX = Arr*
				a.load(4, Asm.RAX, JitX64.mem(Asm.RCX, Val.ARR_LEN));
				a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.E, slow);
				a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.ARR_KIND));
				a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.ARR_DATA));
				a.aluRI(Asm.SUB, 4, Asm.RAX, 1);
				a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, notInt); // kind != ELEM_INT(0)
				a.store(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), Asm.RAX);
				a.movRR(4, Asm.RAX, Asm.RAX);
				a.load(4, Asm.RAX, JitX64.mem(Asm.R11, 0, Asm.RAX, 4));
				boxIntTag(Asm.RAX);
				a.jmp(done);
				a.bind(notInt);
				a.aluRI(Asm.CMP, 4, Asm.RDX, Val.ELEM_VAL); a.jcc(CC.A, slow); // accept ELEM_DBL(1) and ELEM_VAL(2)
				a.store(4, JitX64.mem(Asm.RCX, Val.ARR_LEN), Asm.RAX);
				a.movRR(4, Asm.RAX, Asm.RAX);
				a.load(8, Asm.RAX, JitX64.mem(Asm.R11, 0, Asm.RAX, 8));
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					var saved = saveCallerRegs();
					getGprIn(ins.a, argReg(0));
					callHelper(JitA64.H_ARR_POP);
					restoreCallerRegs(saved);
					a.jmp(done);
				});

			case SsaOp.LOAD_UPVAL:
				if (ins.a >= 0) untagPtr(Asm.RCX, getGpr(ins.a, Asm.RCX));
				else a.load(8, Asm.RCX, JitX64.mem(Asm.RBP, slotFn()));
				a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, Val.FN_UPVALS));
				a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, ins.imm * 8));
				var d = gdst(ins.id);
				a.load(8, d, JitX64.mem(Asm.RCX, 0));
				putGpr(ins.id, d);

			case SsaOp.VIRTUAL_ARGS:
				movI64(Asm.RAX, Val.UNDEF());
				putGpr(ins.id, Asm.RAX);

			case SsaOp.ARGS_LEN:
				a.load(8, Asm.RAX, JitX64.mem(Asm.RBP, slotRegs()));
				a.load(4, Asm.RAX, JitX64.mem(Asm.RAX, p.vaLenReg * 8));
				putGpr(ins.id, Asm.RAX);

			case SsaOp.ARGS_GET:
				getGprIn(ins.a, Asm.RCX);
				var oob = a.newLabel(), done = a.newLabel();
				a.load(8, Asm.RAX, JitX64.mem(Asm.RBP, slotRegs()));
				a.aluRM(Asm.CMP, 4, Asm.RCX, JitX64.mem(Asm.RAX, p.vaLenReg * 8));
				a.jcc(CC.AE, oob);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.load(8, Asm.RAX, JitX64.mem(Asm.RAX, p.vaBaseReg * 8, Asm.RCX, 8));
				a.jmp(done);
				a.bind(oob);
				movI64(Asm.RAX, Val.UNDEF());
				a.bind(done);
				putGpr(ins.id, Asm.RAX);

			case SsaOp.STORE_UPVAL:
				var rv = getGpr(ins.a, Asm.RDX);
				if (ins.b >= 0) untagPtr(Asm.RCX, getGpr(ins.b, Asm.RCX));
				else a.load(8, Asm.RCX, JitX64.mem(Asm.RBP, slotFn()));
				a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, Val.FN_UPVALS));
				a.load(8, Asm.RCX, JitX64.mem(Asm.RCX, ins.imm * 8));
				a.store(8, JitX64.mem(Asm.RCX, 0), rv);
				emitWb(Asm.RCX, ins.a);

			case SsaOp.NEW_CELL_H:
				var slow = a.newLabel(), done = a.newLabel();
				loadHelpers(Asm.R11);
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_HEAP_CTL * 8));
				a.load(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.HCTL_BUMP));
				a.lea(8, Asm.RDX, JitX64.mem(Asm.RAX, Val.GC_CELL_ALLOC));
				a.aluRM(Asm.CMP, 8, Asm.RDX, JitX64.mem(Asm.RCX, Val.HCTL_LIMIT));
				a.jcc(CC.A, slow);
				a.store(8, JitX64.mem(Asm.RCX, Val.HCTL_BUMP), Asm.RDX);
				a.movRI64(Asm.RDX, Val.GC_CELL_ALLOC, Val.GC_CELL);
				a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RDX);
				var rv = getGpr(ins.a, Asm.RDX);
				a.store(8, JitX64.mem(Asm.RAX, Val.GC_HDR), rv);
				a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR);
				movI64(Asm.RDX, Val.TAG_CELL());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RDX);
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					var saved = saveCallerRegs();
					getGprIn(ins.a, argReg(0));
					callHelper(JitA64.H_NEW_CELL);
					restoreCallerRegs(saved);
					a.jmp(done);
				});

			case SsaOp.LOAD_CELL:
				var rc = getGpr(ins.a, Asm.RCX);
				untagPtr(Asm.RCX, rc);
				var d = gdst(ins.id);
				a.load(8, d, JitX64.mem(Asm.RCX, 0));
				putGpr(ins.id, d);

			case SsaOp.STORE_CELL:
				var rc = getGpr(ins.a, Asm.RCX);
				untagPtr(Asm.RCX, rc);
				var rv = getGpr(ins.b, Asm.RDX);
				a.store(8, JitX64.mem(Asm.RCX, 0), rv);
				emitWb(Asm.RCX, ins.b, ins.a, rv);

			case SsaOp.CLOSURE_H:
				// Vm.makeClosure: Fn + upvals in one bump (cold H_NEW_CLOSURE), then the upvals: the
				// captured cells (ins.args, all proven cells) and this function's own upvals
				var childP = Ir.protos[ins.imm];
				var nup = childP.closureVars.length;
				var upvAlloc = nup > 0 ? Val.GC_HDR + nup * 8 : 0;
				var allocSz = Val.GC_FN_ALLOC + upvAlloc;
				var slow = a.newLabel(), fill = a.newLabel();
				loadHelpers(Asm.R11);
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_HEAP_CTL * 8));
				a.load(8, Asm.RAX, JitX64.mem(Asm.RCX, Val.HCTL_BUMP));
				a.lea(8, Asm.RDX, JitX64.mem(Asm.RAX, allocSz));
				a.aluRM(Asm.CMP, 8, Asm.RDX, JitX64.mem(Asm.RCX, Val.HCTL_LIMIT));
				a.jcc(CC.A, slow);
				a.store(8, JitX64.mem(Asm.RCX, Val.HCTL_BUMP), Asm.RDX);
				a.movRI64(Asm.RDX, Val.GC_FN_ALLOC, Val.GC_FN);
				a.store(8, JitX64.mem(Asm.RAX, 0), Asm.RDX);
				a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = Fn*
				a.storeI(4, JitX64.mem(Asm.RAX, Val.FN_PROTO_ID), ins.imm);
				a.storeI(4, JitX64.mem(Asm.RAX, Val.FN_ARITY), childP.argCount);
				movPtr(Asm.RDX, childP.meta);
				a.store(8, JitX64.mem(Asm.RAX, Val.FN_META), Asm.RDX);
				a.storeI(8, JitX64.mem(Asm.RAX, Val.FN_PROPS), 0);
				a.storeI(8, JitX64.mem(Asm.RAX, Val.FN_CTOR_SHAPE), 0);
				movI64(Asm.RDX, Val.NULL());
				a.store(8, JitX64.mem(Asm.RAX, Val.FN_CTOR_PROTO), Asm.RDX);
				a.store(8, JitX64.mem(Asm.RAX, Val.FN_PROTO), Asm.RDX);
				a.store(8, JitX64.mem(Asm.RAX, Val.FN_HOME), Asm.RDX);
				if (nup > 0) {
					a.lea(8, Asm.RCX, JitX64.mem(Asm.RAX, Val.FN_SIZE)); // upvals header
					a.movRI64(Asm.RDX, upvAlloc, Val.GC_UPVALS);
					a.store(8, JitX64.mem(Asm.RCX, 0), Asm.RDX);
					a.aluRI(Asm.ADD, 8, Asm.RCX, Val.GC_HDR); // RCX = upvals
					a.store(8, JitX64.mem(Asm.RAX, Val.FN_UPVALS), Asm.RCX);
				} else {
					a.storeI(8, JitX64.mem(Asm.RAX, Val.FN_UPVALS), 0);
				}
				a.bind(fill);
				var k = 0;
				var parentLoaded = false;
				for (i in 0...nup) {
					var cv = childP.closureVars[i];
					if (cv.isLocal) {
						var r = getGpr(ins.args[k++], Asm.RDX);
						untagPtr(Asm.RDX, r);
					} else {
						if (!parentLoaded) {
							a.load(8, Asm.R11, JitX64.mem(Asm.RBP, slotFn()));
							a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.FN_UPVALS));
							parentLoaded = true;
						}
						a.load(8, Asm.RDX, JitX64.mem(Asm.R11, cv.varIdx * 8));
					}
					a.store(8, JitX64.mem(Asm.RCX, i * 8), Asm.RDX);
				}
				movI64(Asm.RDX, Val.TAG_FN());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RDX);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					var saved = saveCallerRegs();
					a.movRI(4, argReg(0), ins.imm);
					callHelper(JitA64.H_NEW_CLOSURE);
					restoreCallerRegs(saved);
					untagPtr(Asm.RAX, Asm.RAX);
					if (nup > 0) a.load(8, Asm.RCX, JitX64.mem(Asm.RAX, Val.FN_UPVALS));
					a.jmp(fill);
				});

			case SsaOp.CALL_IC:
				emitCall(ins);

			case _:
		}
	}

	function emitCallNew(ins:SsaInst) {
		var p = ins.icProto != null ? ins.icProto : fn.p;
		var cic = p.callIcs.add(ins.imm * Val.CIC_SIZE);
		var nargs = ins.args != null ? ins.args.length : 0;
		var tpid = Mem.getI32(cic, Val.CIC_PID);
		var extraShadow = win ? 32 : 0;

		if (tpid >= 0 && tpid < Ir.protos.length) {
			var cp = Ir.protos[tpid];
			var fwdInitP:Proto = null;
			var fwdProto:I64 = (0 : I64);
			var fwdInitFn:I64 = (0 : I64);
			var fwdEpoch = 0;
			if (!cp.forwardInitKey.isNull()) {
				var sh = Mem.getI32(cic, Val.CIC_SHAPE);
				var cproto = Mem.getI64(cic, Val.CIC_METHOD);
				if (sh > 0 && cproto != (0 : I64)) {
					var ipid = sh - 1;
					if (ipid >= 0 && ipid < Ir.protos.length) {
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
			}
			var callP = fwdInitP != null ? fwdInitP : cp;
			if (!callP.isDerivedCtor && (cp.forwardInitKey.isNull() || fwdInitP != null)) {
				var slow = a.newLabel(), done = a.newLabel();
				// Guard callee (ins.a) is T_FN with FN_PROTO_ID == tpid
				getGprIn(ins.a, Asm.RAX);
				checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
				a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
				a.aluRI(Asm.CMP, 4, Asm.RDX, tpid); a.jcc(CC.NE, slow);
				// Guard newTarget (ins.b) is T_FN with marked ctorProto
				getGprIn(ins.b, Asm.RAX);
				checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
				untagPtr(Asm.RDX, Asm.RAX); // RDX = ntFn*
				a.load(8, Asm.RDX, JitX64.mem(Asm.RDX, Val.FN_CTOR_PROTO));
				if (fwdInitP != null) {
					Gc.jitPinnedVals.push(fwdProto);
					Gc.jitPinnedVals.push(fwdInitFn);
					movI64(Asm.R11, fwdProto);
					a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.R11); a.jcc(CC.NE, slow);
					loadHelpers(Asm.R11);
					a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_EPOCH_PTR * 8));
					a.load(4, Asm.R11, JitX64.mem(Asm.R11, 0));
					a.aluRI(Asm.CMP, 4, Asm.R11, fwdEpoch); a.jcc(CC.NE, slow);
					movPtr(Asm.RCX, Val.asPtr(fwdInitFn)); // RCX = initFn*
				}
				a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_META));
				a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.FM_ENTRY));
				a.testRR(8, Asm.R11, Asm.R11); a.jcc(CC.E, slow);
				checkTag(Asm.RDX, 4); a.jcc(CC.NE, slow); // ctorProto must be T_OBJ
				untagPtr(Asm.R11, Asm.RDX); // R11 = protoObj*
				a.load(4, Asm.RAX, JitX64.mem(Asm.R11, Val.OBJ_SHAPE_ID));
				a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.NE, slow);
				a.load(8, Asm.RAX, JitX64.mem(Asm.R11, Val.OBJ_OVERFLOW)); // RAX = rootShape*
				a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.E, slow);

				// Check bump-pointer nursery space before allocating frame (RAX = rootShape*)
				a.load(4, Asm.RAX, JitX64.mem(Asm.RAX, Val.SH_ALLOC_SZ));
				loadHelpers(Asm.R11);
				a.load(8, Asm.R11, JitX64.mem(Asm.R11, JitA64.H_CONST_HEAP_CTL * 8));
				a.aluRM(Asm.ADD, 8, Asm.RAX, JitX64.mem(Asm.R11, Val.HCTL_BUMP));
				a.aluRM(Asm.CMP, 8, Asm.RAX, JitX64.mem(Asm.R11, Val.HCTL_LIMIT));
				a.jcc(CC.A, slow);

				// Fast path guaranteed to succeed! Allocate stack space: extraShadow + fbytes + 32B save(Fn*, inst, prevNt, pad)
				var fbytes = (callP.numRegs * 8 + 15) & ~15;
				var saveOff = extraShadow + fbytes;
				var total = saveOff + 32;
				a.aluRI(Asm.SUB, 8, Asm.RSP, total);
				a.store(8, JitX64.mem(Asm.RSP, saveOff), Asm.RCX); // save Fn*

				// Commit bump allocation (R11 = heapCtl, RAX = newBump, RDX = ctorProto Val)
				a.store(8, JitX64.mem(Asm.R11, Val.HCTL_BUMP), Asm.RAX);
				untagPtr(Asm.R11, Asm.RDX); // R11 = protoObj*
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, Val.OBJ_OVERFLOW)); // RCX = rootShape*
				a.load(4, Asm.R11, JitX64.mem(Asm.RCX, Val.SH_ALLOC_SZ));
				a.aluRR(Asm.SUB, 8, Asm.RAX, Asm.R11); // RAX = raw gc header ptr
				a.store(4, JitX64.mem(Asm.RAX, 0), Asm.R11);
				a.storeI(4, JitX64.mem(Asm.RAX, 4), Val.GC_OBJ);
				a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = Obj*
				a.load(4, Asm.R11, JitX64.mem(Asm.RCX, Val.SH_ID));
				a.store(4, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID), Asm.R11);
				a.movRI(4, Asm.R11, 0);
				a.store(4, JitX64.mem(Asm.RAX, Val.OBJ_CAP), Asm.R11);
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_OVERFLOW), Asm.R11);
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE), Asm.RCX);
				a.store(8, JitX64.mem(Asm.RAX, Val.OBJ_PROTO), Asm.RDX);
				movI64(Asm.RCX, Val.TAG_OBJ());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX); // RAX = inst Val
				a.store(8, JitX64.mem(Asm.RSP, saveOff + 8), Asm.RAX); // save inst
				a.store(8, JitX64.mem(Asm.RSP, extraShadow + callP.thisReg * 8), Asm.RAX); // callee this = inst

				// Save prevNt and set *curNewTargetPtr = ntVal (ins.b)
				loadHelpers(Asm.R11);
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_NEWTARGET_PTR * 8));
				a.load(8, Asm.RDX, JitX64.mem(Asm.RCX, 0));
				a.store(8, JitX64.mem(Asm.RSP, saveOff + 16), Asm.RDX); // save prevNt
				getGprIn(ins.b, Asm.RAX);
				a.store(8, JitX64.mem(Asm.RCX, 0), Asm.RAX);

				// Populate callee args
				var copyN = nargs < callP.argCount ? nargs : callP.argCount;
				for (i in 0...copyN) {
					getGprIn(ins.args[i], Asm.RAX);
					a.store(8, JitX64.mem(Asm.RSP, extraShadow + i * 8), Asm.RAX);
				}
				if (copyN < callP.localCount) {
					movI64(Asm.RAX, Val.UNDEF());
					for (i in copyN...callP.localCount) a.store(8, JitX64.mem(Asm.RSP, extraShadow + i * 8), Asm.RAX);
				}

				// Call ctor/init FM_ENTRY directly!
				a.load(8, Asm.RDX, JitX64.mem(Asm.RSP, saveOff)); // RDX = Fn*
				a.load(8, Asm.R11, JitX64.mem(Asm.RDX, Val.FN_META));
				a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.FM_ENTRY));
				if (win) {
					a.lea(8, Asm.RCX, JitX64.mem(Asm.RSP, extraShadow));
					// RDX = Fn* already
					a.load(8, Asm.R8, JitX64.mem(Asm.RBP, slotGlob()));
					loadHelpers(Asm.R9);
				} else {
					a.lea(8, Asm.RDI, JitX64.mem(Asm.RSP, extraShadow));
					a.movRR(8, Asm.RSI, Asm.RDX);
					a.load(8, Asm.RDX, JitX64.mem(Asm.RBP, slotGlob()));
					loadHelpers(Asm.RCX);
				}
				a.callR(Asm.R11);

				// Restore prevNt BEFORE checkExc!
				loadHelpers(Asm.R11);
				a.load(8, Asm.RCX, JitX64.mem(Asm.R11, JitA64.H_CONST_NEWTARGET_PTR * 8));
				a.load(8, Asm.RDX, JitX64.mem(Asm.RSP, saveOff + 16));
				a.store(8, JitX64.mem(Asm.RCX, 0), Asm.RDX);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RSP, saveOff + 8)); // RDX = inst
				a.aluRI(Asm.ADD, 8, Asm.RSP, total);
				checkExc();
				if (fwdInitP != null) {
					a.movRR(8, Asm.RAX, Asm.RDX);
				} else {
					// If ctor returned Obj/Arr/Fn keep RAX, else use inst (RDX)
					a.movRR(8, Asm.RCX, Asm.RAX);
					a.shiftI(Asm.SAR, 8, Asm.RCX, 48);
					a.aluRI(Asm.ADD, 8, Asm.RCX, 6);
					a.aluRI(Asm.CMP, 8, Asm.RCX, 2);
					a.jcc(CC.BE, done);
					a.movRR(8, Asm.RAX, Asm.RDX);
				}
				a.bind(done);
				putGpr(ins.id, Asm.RAX);
				cold.push(() -> {
					a.bind(slow);
					emitCallNewHelper(ins, cic, nargs);
					a.jmp(done);
				});
				return;
			}
		}
		emitCallNewHelper(ins, cic, nargs);
		putGpr(ins.id, Asm.RAX);
	}

	function emitCallNewHelper(ins:SsaInst, cic:Ptr, nargs:Int) {
		var ab = ((nargs + 2) * 8 + 15) & ~15;
		var sd = ab + (win ? 32 : 0);
		var aoff = win ? 32 : 0;
		a.aluRI(Asm.SUB, 8, Asm.RSP, sd);
		getGprIn(ins.a, Asm.RAX); a.store(8, JitX64.mem(Asm.RSP, aoff), Asm.RAX);
		getGprIn(ins.b, Asm.RAX); a.store(8, JitX64.mem(Asm.RSP, aoff + 8), Asm.RAX);
		for (i in 0...nargs) {
			getGprIn(ins.args[i], Asm.RAX);
			a.store(8, JitX64.mem(Asm.RSP, aoff + (2 + i) * 8), Asm.RAX);
		}
		a.lea(8, argReg(0), JitX64.mem(Asm.RSP, aoff));
		a.movRI(4, argReg(1), nargs);
		movPtr(argReg(2), cic);
		callHelper(JitA64.H_CALL_NEW);
		a.aluRI(Asm.ADD, 8, Asm.RSP, sd);
		checkExc();
	}

	// RCX = the callee Fn* (code for cp): the call through FM_ENTRY with a register file on the stack
	function stdCall(ins:SsaInst, cp:Proto, isMeth:Bool, nargs:Int, slow:Int) {
		var extraShadow = win ? 32 : 0;
		a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_META));
		a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.FM_ENTRY));
		a.testRR(8, Asm.R11, Asm.R11); a.jcc(CC.E, slow);

		var fbytes = (cp.numRegs * 8 + 15) & ~15;
		var total = fbytes + extraShadow;
		a.aluRI(Asm.SUB, 8, Asm.RSP, total);
		// arguments straight from their registers; undefined materialized once for this and the locals
		var copyN = nargs < cp.argCount ? nargs : cp.argCount;
		for (i in 0...copyN) a.store(8, JitX64.mem(Asm.RSP, extraShadow + i * 8), getGpr(ins.args[i], Asm.RAX));
		var undefInRax = !isMeth || copyN < cp.localCount;
		if (undefInRax) movI64(Asm.RAX, Val.UNDEF());
		a.store(8, JitX64.mem(Asm.RSP, extraShadow + cp.thisReg * 8), isMeth ? getGpr(ins.a, Asm.RDX) : Asm.RAX);
		for (i in copyN...cp.localCount) a.store(8, JitX64.mem(Asm.RSP, extraShadow + i * 8), Asm.RAX);
		if (cp.virtualArgs) {
			for (i in 0...nargs) {
				getGprIn(ins.args[i], Asm.RAX);
				a.store(8, JitX64.mem(Asm.RSP, extraShadow + (cp.vaBaseReg + i) * 8), Asm.RAX);
			}
			movI64(Asm.RAX, Val.ofInt(nargs));
			a.store(8, JitX64.mem(Asm.RSP, extraShadow + cp.vaLenReg * 8), Asm.RAX);
		}
		if (win) {
			a.movRR(8, Asm.RDX, Asm.RCX); // RDX = Fn*
			a.lea(8, Asm.RCX, JitX64.mem(Asm.RSP, extraShadow));
			a.load(8, Asm.R8, JitX64.mem(Asm.RBP, slotGlob()));
			loadHelpers(Asm.R9);
		} else {
			a.lea(8, Asm.RDI, JitX64.mem(Asm.RSP, extraShadow));
			a.movRR(8, Asm.RSI, Asm.RCX); // RSI = Fn*
			a.load(8, Asm.RDX, JitX64.mem(Asm.RBP, slotGlob()));
			loadHelpers(Asm.RCX);
		}
		a.callR(Asm.R11);
		a.aluRI(Asm.ADD, 8, Asm.RSP, total);
	}

	// `this` and the arguments into their fast-entry registers (RCX, R11 untouched; RDX is the scratch)
	function fastCallArgs(ins:SsaInst, cp:Proto, isMeth:Bool, nargs:Int) {
		var moves:Array<{dst:Int, src:Int}> = [];
		var late:Array<{dst:Int, v:Int}> = []; // v: value id, or -1 for undefined
		function arg(dst:Int, v:Int) {
			var l = v < 0 ? SsaRegAlloc.LOC_REMAT : fn.loc[v];
			if (v >= 0 && l >= 0) { if (l != dst) moves.push({dst: dst, src: l}); }
			else late.push({dst: dst, v: v});
		}
		arg(FAST_THIS, isMeth ? ins.a : -1);
		for (i in 0...cp.argCount) arg(FAST_ARGS[i], i < nargs ? ins.args[i] : -1);
		runGprMoves(moves, Asm.RDX);
		var undefIn = -1;
		for (m in late) {
			if (m.v >= 0) getGprIn(m.v, m.dst);
			else if (undefIn >= 0) a.movRR(8, m.dst, undefIn);
			else { movI64(m.dst, Val.UNDEF()); undefIn = m.dst; }
		}
	}

	// Called through FM_FAST_ENTRY (JitA64.syncFastEntry sets it for such a function)
	inline function fastCallable(cp:Proto):Bool
		return !win && cp.argCount <= FAST_ARGS.length && !cp.virtualArgs && cp.funcKind == 0;

	// Fn* (the constant callee, else RCX) -> RSI; globals and helpers
	function fastCallTail(constFn:I64) {
		if (constFn != (0 : I64)) movPtr(Asm.RSI, Val.asPtr(constFn)) else a.movRR(8, Asm.RSI, Asm.RCX);
		a.load(8, Asm.RDX, JitX64.mem(Asm.RBP, slotGlob()));
	}

	function emitCall(ins:SsaInst) {
		var p = ins.icProto != null ? ins.icProto : fn.p;
		var cic = p.callIcs.add(ins.imm * Val.CIC_SIZE);
		var isMeth = ins.imm2 != 0;
		var isFnCall = ins.imm2 == 2;
		var nargs = ins.args != null ? ins.args.length : 0;
		var tpid = isFnCall ? (Mem.getI32(cic, Val.CIC_SHAPE) - 1) : Mem.getI32(cic, Val.CIC_PID);
		var helperCic = isFnCall ? Ptr.nil() : cic;
		var extraShadow = win ? 32 : 0;

		var targets:Array<Int> = [];
		if (tpid >= 0 && tpid < Ir.protos.length) {
			if (!Ir.protos[tpid].virtualArgs || nargs <= 8) targets.push(tpid);
		} else if (!isFnCall && tpid == -2) {
			var pn = Mem.getI32(cic, Val.CIC_POLY_N);
			if (pn >= 2 && pn <= 4) {
				for (i in 0...pn) {
					var pid = Mem.getI32(cic, Val.CIC_POLY_PIDS + i * 4);
					if (pid >= 0 && pid < Ir.protos.length && (!Ir.protos[pid].virtualArgs || nargs <= 8)) targets.push(pid);
				}
			}
		}

		if (targets.length > 0) {
			var slow = a.newLabel(), done = a.newLabel();
			// A constant callee: its code (protoId) is known here and never changes
			var calleeConst = constFnOf(ins.b);
			var knownPid = calleeConst != (0 : I64) ? Mem.getI32(Val.asPtr(calleeConst), Val.FN_PROTO_ID) : -1;
			if (knownPid >= 0 && targets.indexOf(knownPid) >= 0) {
				targets = [knownPid];
				Gc.jitPinnedVals.push(calleeConst);
				if (!fastCallable(Ir.protos[knownPid])) movPtr(Asm.RCX, Val.asPtr(calleeConst)); // RCX = Fn*
			} else {
				knownPid = -1;
				untagChecked(Asm.RCX, getGpr(ins.b, Asm.RAX), 6, slow); // RCX = Fn*
				a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
			}

			for (ti in 0...targets.length) {
				var pid = targets[ti];
				var cp = Ir.protos[pid];
				var nextL = ti + 1 < targets.length ? a.newLabel() : slow;
				if (knownPid < 0) { a.aluRI(Asm.CMP, 4, Asm.RDX, pid); a.jcc(CC.NE, nextL); }
				if (fastCallable(cp)) {
					if (pid == fn.p.id && fastEntry) {
						// self-recursive: straight to this code's own fast entry
						fastCallArgs(ins, cp, isMeth, nargs);
						fastCallTail(knownPid >= 0 ? calleeConst : (0 : I64));
						a.b.u8(0xe8);
						a.labelRefs.push({at: a.b.len, label: fastEntryLabel});
						a.b.u32(0);
					} else {
						// FM_FAST_ENTRY is set whenever FM_ENTRY is (Tier 1 code: JitA64.fastAdapter)
						if (knownPid >= 0) {
							// a constant callee: its FnMeta is known (Fn* goes straight to RSI below)
							movPtr(Asm.R11, cp.meta.add(Val.FM_FAST_ENTRY));
							a.load(8, Asm.R11, JitX64.mem(Asm.R11, 0));
						} else {
							a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_META));
							a.load(8, Asm.R11, JitX64.mem(Asm.R11, Val.FM_FAST_ENTRY));
						}
						a.testRR(8, Asm.R11, Asm.R11); a.jcc(CC.E, slow);
						fastCallArgs(ins, cp, isMeth, nargs);
						fastCallTail(knownPid >= 0 ? calleeConst : (0 : I64));
						a.callR(Asm.R11);
					}
				} else {
					stdCall(ins, cp, isMeth, nargs, slow);
				}
				checkExc();
				if (ti + 1 < targets.length) {
					a.jmp(done);
					a.bind(nextL);
				}
			}
			a.bind(done);
			putGpr(ins.id, Asm.RAX);
			cold.push(() -> {
				a.bind(slow);
				emitCallHelper(ins, helperCic, isMeth, nargs);
				a.jmp(done);
			});
			return;
		}

		// Megamorphic JS call site (tpid == -2) OR Function.prototype.call (tpid == -(B_FN_CALL+1)): direct FnMeta JIT-to-JIT dispatch!
		var isDirectFnCall = isMeth && !isFnCall && tpid == -(Rt.B_FN_CALL + 1) && nargs >= 1 && nargs <= 7;
		if ((!isFnCall && tpid == -2 && nargs <= 6) || isDirectFnCall) {
			var slow = a.newLabel(), done = a.newLabel();
			if (isDirectFnCall) {
				getGprIn(ins.b, Asm.RAX);
				checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
				a.aluRI(Asm.CMP, 4, Asm.RDX, -(Rt.B_FN_CALL + 1)); a.jcc(CC.NE, slow);
				getGprIn(ins.a, Asm.RAX); // target JS fn = self!
			} else {
				getGprIn(ins.b, Asm.RAX);
			}
			checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN (-6)
			untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
			a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
			a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, slow); // builtin -> slow
			a.load(8, Asm.R11, JitX64.mem(Asm.RCX, Val.FN_META)); // R11 = FnMeta*
			a.load(4, Asm.RDX, JitX64.mem(Asm.R11, Val.FM_FLAGS));
			a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, slow); // class ctor / needsNewTarget -> slow
			a.load(8, Asm.RAX, JitX64.mem(Asm.R11, Val.FM_ENTRY));
			a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.E, slow); // not yet JIT-compiled -> slow

			// Allocate [shadow (win?32:0) | old_rsp (0) | Fn* (8) | entry (16) | meta (24) | calleeRegs (32..)]
			// Uses ONLY scratch regs RAX, RCX, RDX, R11 so R8/R9/R10/RSI/RDI stay intact for ins.args and ins.a!
			a.load(4, Asm.RDX, JitX64.mem(Asm.R11, Val.FM_FRAME_BYTES)); // 16-aligned
			a.aluRI(Asm.ADD, 8, Asm.RDX, 32 + extraShadow);
			a.aluRR(Asm.SUB, 8, Asm.RSP, Asm.RDX);
			a.aluRR(Asm.ADD, 8, Asm.RDX, Asm.RSP); // RDX = old RSP
			a.store(8, JitX64.mem(Asm.RSP, extraShadow), Asm.RDX);
			a.store(8, JitX64.mem(Asm.RSP, extraShadow + 8), Asm.RCX); // Fn*
			a.store(8, JitX64.mem(Asm.RSP, extraShadow + 16), Asm.RAX); // entry
			a.store(8, JitX64.mem(Asm.RSP, extraShadow + 24), Asm.R11); // FnMeta*
			// Fill 0..localCount-1 with UNDEF
			a.load(4, Asm.RCX, JitX64.mem(Asm.R11, Val.FM_LOCAL_CNT));
			a.lea(8, Asm.R11, JitX64.mem(Asm.RSP, extraShadow + 32)); // R11 = calleeRegs
			var fillEnd = a.newLabel(), fillLoop = a.newLabel();
			a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, fillEnd);
			movI64(Asm.RAX, Val.UNDEF());
			a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
			a.bind(fillLoop);
			a.store(8, JitX64.mem(Asm.R11, 0, Asm.RDX, 8), Asm.RAX);
			a.aluRI(Asm.ADD, 4, Asm.RDX, 1);
			a.aluRR(Asm.CMP, 4, Asm.RDX, Asm.RCX);
			a.jcc(CC.B, fillLoop);
			a.bind(fillEnd);
			var effNargs = isDirectFnCall ? (nargs - 1) : nargs;
			var argOff = isDirectFnCall ? 1 : 0;
			if (effNargs > 0) {
				a.load(8, Asm.RCX, JitX64.mem(Asm.RSP, extraShadow + 24)); // FnMeta*
				a.load(4, Asm.RCX, JitX64.mem(Asm.RCX, Val.FM_ARG_COUNT));
				for (i in 0...effNargs) {
					var skipA = a.newLabel();
					a.aluRI(Asm.CMP, 4, Asm.RCX, i);
					a.jcc(CC.BE, skipA);
					getGprIn(ins.args[argOff + i], Asm.RAX);
					a.store(8, JitX64.mem(Asm.R11, i * 8), Asm.RAX);
					a.bind(skipA);
				}
			}
			a.load(8, Asm.RCX, JitX64.mem(Asm.RSP, extraShadow + 24)); // FnMeta*
			a.load(4, Asm.RCX, JitX64.mem(Asm.RCX, Val.FM_THIS_REG));
			if (isDirectFnCall) getGprIn(ins.args[0], Asm.RAX)
			else if (isMeth) getGprIn(ins.a, Asm.RAX)
			else movI64(Asm.RAX, Val.UNDEF());
			a.store(8, JitX64.mem(Asm.R11, 0, Asm.RCX, 8), Asm.RAX);
			// Call entry(calleeRegs, Fn*, globals, helpers)
			a.load(8, Asm.R10, JitX64.mem(Asm.RSP, extraShadow + 16)); // entry
			a.load(8, Asm.RDX, JitX64.mem(Asm.RSP, extraShadow + 8)); // Fn*
			if (win) {
				a.movRR(8, Asm.RCX, Asm.R11);
				a.load(8, Asm.R8, JitX64.mem(Asm.RBP, slotGlob()));
				loadHelpers(Asm.R9);
			} else {
				a.movRR(8, Asm.RDI, Asm.R11);
				a.movRR(8, Asm.RSI, Asm.RDX);
				a.load(8, Asm.RDX, JitX64.mem(Asm.RBP, slotGlob()));
				loadHelpers(Asm.RCX);
			}
			a.callR(Asm.R10);
			a.load(8, Asm.RSP, JitX64.mem(Asm.RSP, extraShadow)); // restore old RSP
			checkExc();
			a.bind(done);
			putGpr(ins.id, Asm.RAX);
			cold.push(() -> {
				a.bind(slow);
				emitCallHelper(ins, helperCic, isMeth, nargs);
				a.jmp(done);
			});
			return;
		}

		emitCallHelper(ins, helperCic, isMeth, nargs);
		putGpr(ins.id, Asm.RAX);
	}

	function emitCallHelper(ins:SsaInst, cic:Ptr, isMeth:Bool, nargs:Int) {
		var argBytes = nargs > 0 ? ((nargs * 8 + 15) & ~15) : 0;
		var stackDelta = argBytes + (win ? 48 : 0); // +48 on Win64: 32B shadow + 16B stack-arg slot
		if (stackDelta > 0) a.aluRI(Asm.SUB, 8, Asm.RSP, stackDelta);
		var argOff = win ? 48 : 0; // above 32B shadow + 16B stack-arg slot on Win64
		for (i in 0...nargs) {
			getGprIn(ins.args[i], Asm.RAX);
			a.store(8, JitX64.mem(Asm.RSP, argOff + i * 8), Asm.RAX);
		}
		if (isMeth) {
			// Load into RAX/RCX first so argReg(0)/argReg(1) can't clobber each other
			getGprIn(ins.a, Asm.RAX);
			getGprIn(ins.b, Asm.RCX);
			if (win) {
				a.movRR(8, Asm.RDX, Asm.RCX);
				a.movRR(8, Asm.RCX, Asm.RAX);
			} else {
				a.movRR(8, Asm.RDI, Asm.RAX);
				a.movRR(8, Asm.RSI, Asm.RCX);
			}
			if (nargs > 0) a.lea(8, argReg(2), JitX64.mem(Asm.RSP, argOff)) else a.movRI(4, argReg(2), 0);
			a.movRI(4, argReg(3), nargs);
			if (win) {
				movPtr(Asm.RAX, cic);
				a.store(8, JitX64.mem(Asm.RSP, 32), Asm.RAX);
			} else {
				movPtr(Asm.R8, cic);
			}
			callHelper(JitA64.H_CALL_METH);
		} else {
			getGprIn(ins.b, argReg(0));
			if (nargs > 0) a.lea(8, argReg(1), JitX64.mem(Asm.RSP, argOff)) else a.movRI(4, argReg(1), 0);
			a.movRI(4, argReg(2), nargs);
			movPtr(argReg(3), cic);
			callHelper(JitA64.H_CALL);
		}
		if (stackDelta > 0) a.aluRI(Asm.ADD, 8, Asm.RSP, stackDelta);
		checkExc();
	}

	function intCC(cmp:Int):CC {
		return switch cmp {
			case SsaCmp.LT | SsaCmp.NGTE: CC.L;
			case SsaCmp.LTE | SsaCmp.NGT: CC.LE;
			case SsaCmp.GT | SsaCmp.NLTE: CC.G;
			case SsaCmp.GTE | SsaCmp.NLT: CC.GE;
			case SsaCmp.EQ: CC.E;
			case _: CC.NE;
		};
	}

	function fltCC(cmp:Int):CC {
		return switch cmp {
			case SsaCmp.LT:   CC.B;
			case SsaCmp.LTE:  CC.BE;
			case SsaCmp.GT:   CC.A;
			case SsaCmp.GTE:  CC.AE;
			case SsaCmp.EQ:   CC.E;
			case SsaCmp.NEQ:  CC.NE;
			case SsaCmp.NLT:  CC.AE;
			case SsaCmp.NLTE: CC.A;
			case SsaCmp.NGT:  CC.BE;
			case _:           CC.B;
		};
	}

	// lhs instanceof ctor (INSTANCEOF_FAST): jumps to retF when false, to retT or falls through when true
	function emitInstanceof(ins:SsaInst, retT:Int, retF:Int) {
		var dl = deoptLabels[ins.deoptId];
		var loop = a.newLabel(), chk = a.newLabel(), notObj = a.newLabel(), anyProto = a.newLabel();
		var lr = getGpr(ins.a, Asm.RAX); // lhs (its own register, else RAX): read until the walk starts
		// RCX = the ctor's prototype, an object (else deopt: lazy prototype or TypeError)
		var cfn = constFnOf(ins.b);
		var cproto = cfn != (0 : I64) ? Mem.getI64(Val.asPtr(cfn), Val.FN_CTOR_PROTO) : (0 : I64);
		if (Val.isObj(cproto)) {
			// A constant function (kept alive by the code) whose prototype was this object when compiled:
			// one compare shows it still is, so it is an object.
			Gc.jitPinnedVals.push(cfn);
			movPtr(Asm.R11, Val.asPtr(cfn));
			a.load(8, Asm.RCX, JitX64.mem(Asm.R11, Val.FN_CTOR_PROTO));
			aluRipConst(Asm.CMP, Asm.RCX, cproto);
			a.jcc(CC.NE, anyProto);
			cold.push(() -> {
				a.bind(anyProto);
				untagChecked(Asm.R11, Asm.RCX, 4, dl);
				a.jmp(chk);
			});
			a.bind(chk);
		} else {
			getGprIn(ins.b, Asm.RCX); // ctor
			untagChecked(Asm.R11, Asm.RCX, 6, dl); // !isFn(ctor) -> deopt (TypeError!)
			a.load(8, Asm.RCX, JitX64.mem(Asm.R11, Val.FN_CTOR_PROTO));
			untagChecked(Asm.R11, Asm.RCX, 4, dl); // lazy ctorProto -> deopt
		}
		untagChecked(Asm.R11, lr, 4, notObj); // T_OBJ
		a.load(8, Asm.RDX, JitX64.mem(Asm.R11, Val.OBJ_PROTO));
		// RDX = a prototype of lhs: walk the chain while it holds objects
		var walk = a.newLabel();
		a.bind(walk);
		a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.RCX); a.jcc(CC.E, retT);
		movI64(Asm.RAX, -Val.TAG_OBJ()); // RDX + RAX: the pointer of an object, else >= 2^48
		a.bind(loop);
		var notObjLink = a.newLabel();
		a.lea(8, Asm.R11, JitX64.mem(Asm.RDX, 0, Asm.RAX, 1));
		aluRipConst(Asm.CMP, Asm.R11, (1 : I64) << 48);
		a.jcc(CC.AE, notObjLink);
		a.load(8, Asm.RDX, JitX64.mem(Asm.R11, Val.OBJ_PROTO));
		a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.RCX); a.jcc(CC.NE, loop);
		cold.push(() -> {
			// the chain ends at null; a function or array link takes the generic walk
			a.bind(notObjLink);
			aluRipConst(Asm.CMP, Asm.RDX, Val.NULL());
			a.jcc(CC.E, retF);
			a.jmp(dl);
		});
		cold.push(() -> {
			a.bind(notObj);
			var notArr = a.newLabel();
			untagChecked(Asm.R11, lr, 5, notArr); // T_ARR
			a.load(8, Asm.RDX, JitX64.mem(Asm.R11, Val.ARR_PROTO));
			a.jmp(walk);
			a.bind(notArr);
			checkTag(lr, 6); a.jcc(CC.E, dl); // T_FN -> deopt; all primitives -> false!
			a.jmp(retF);
		});
	}

	// A bool the block's BRANCH_BOOL alone reads, emitted by the branch as flags (boolJcc), not as 0/1.
	var fusedBool = -1;
	var boolUses:Array<Int>;

	// True when v is read by nothing but one block terminator: no instruction, phi or deopt snapshot.
	function soleUseIsTerm(v:Int):Bool {
		if (boolUses == null) {
			var n = fn.insts.length;
			boolUses = SsaArr.ints(n, 0);
			inline function use(x:Int) if (x >= 0 && x < n) boolUses[x]++;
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
		}
		return boolUses[v] == 1;
	}

	// Jump to target when bool v is true (ifTrue) or false. The fused null tests compare here:
	// undefined | 1 == null, so `v | 1 == null` is exactly `v == undefined || v == null`.
	function boolJcc(v:Int, ifTrue:Bool, target:Int) {
		if (v == fusedBool) {
			var ins = fn.insts[v];
			if (ins.op == SsaOp.INSTANCEOF_FAST) {
				var other = a.newLabel();
				if (ifTrue) { emitInstanceof(ins, target, other); a.jmp(target); }
				else emitInstanceof(ins, other, target);
				a.bind(other);
				return;
			}
			var r1 = getGpr(ins.a, Asm.RAX);
			if (ins.op == SsaOp.IS_NULLISH) {
				a.movRR(8, Asm.RCX, r1);
				a.aluRI(Asm.OR, 8, Asm.RCX, 1);
				aluRipConst(Asm.CMP, Asm.RCX, Val.NULL());
			} else {
				aluRipConst(Asm.CMP, r1, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
			}
			a.jcc(ifTrue ? CC.E : CC.NE, target);
			return;
		}
		var r = getGpr(v, Asm.RAX);
		a.testRR(4, r, r);
		a.jcc(ifTrue ? CC.NE : CC.E, target);
	}

	function isFallthroughTo(ri:Int, targetBid:Int):Bool {
		var idx = ri + 1;
		while (idx < fn.rpo.length) {
			var nb = fn.rpo[idx];
			if (nb == targetBid) return true;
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

	function emitTerm(b:SsaBlock, nextBid:Int, ri:Int, fusedGsId:Int = -1, shapeInScratch:Bool = false) {
		switch b.term {
			case SsaTerm.JUMP:
				emitPhiCopies(b.id, b.termT0);
				if (!isFallthroughTo(ri, b.termT0)) a.jmp(blkLabels[b.termT0]);

			case SsaTerm.RET:
				getGprIn(b.termA, Asm.RAX);
				if (nextBid >= 0) a.jmp(epiLabel);

			case SsaTerm.DEOPT:
				a.jmp(deoptLabels[b.termDeopt]);

			case SsaTerm.BRANCH_BOOL | SsaTerm.BRANCH_I32 | SsaTerm.BRANCH_F64 | SsaTerm.BRANCH_VAL_EQ | SsaTerm.BRANCH_FN_PID | SsaTerm.BRANCH_OBJ_SHAPE:
				var t0 = b.termT0;
				var t1 = b.termT1;
				var needT0Copy = fn.blocks[t0].phis.length > 0;
				var needT1Copy = fn.blocks[t1].phis.length > 0;

				if (fusedGsId >= 0) {
					var gs = fn.insts[fusedGsId];
					var otherSid = gs.sids[0] == b.termCmp ? gs.sids[1] : gs.sids[0];
					getGprIn(gs.a, Asm.RAX);
					var deopt = deoptLabels[gs.deoptId];
					untagChecked(Asm.RAX, Asm.RAX, 4, deopt);
					putGpr(gs.id, Asm.RAX);
					a.load(4, Asm.RCX, JitX64.mem(Asm.RAX, Val.OBJ_SHAPE_ID));
					if (t0 == nextBid && !needT0Copy) {
						var falseTarget = needT1Copy ? a.newLabel() : blkLabels[t1];
						a.aluRI(Asm.CMP, 4, Asm.RCX, otherSid);
						a.jcc(CC.E, falseTarget);
						a.aluRI(Asm.CMP, 4, Asm.RCX, b.termCmp);
						a.jcc(CC.NE, deopt);
						if (needT1Copy) {
							cold.push(() -> {
								a.bind(falseTarget);
								emitPhiCopies(b.id, t1);
								a.jmp(blkLabels[t1]);
							});
						}
						return;
					}
					var trueTarget = needT0Copy ? a.newLabel() : blkLabels[t0];
					a.aluRI(Asm.CMP, 4, Asm.RCX, b.termCmp);
					a.jcc(CC.E, trueTarget);
					a.aluRI(Asm.CMP, 4, Asm.RCX, otherSid);
					a.jcc(CC.NE, deopt);
					if (needT1Copy) emitPhiCopies(b.id, t1);
					if (t1 != nextBid) a.jmp(blkLabels[t1]);
					if (needT0Copy) {
						cold.push(() -> {
							a.bind(trueTarget);
							emitPhiCopies(b.id, t0);
							a.jmp(blkLabels[t0]);
						});
					}
					return;
				}

				var isShapePtr = b.term == SsaTerm.BRANCH_OBJ_SHAPE && fn.insts[b.termA].rep == SsaRep.PTR;
				if (t0 == nextBid && !needT0Copy && (b.term == SsaTerm.BRANCH_BOOL || b.term == SsaTerm.BRANCH_I32 || isShapePtr)) {
					var falseTarget = needT1Copy ? a.newLabel() : blkLabels[t1];
					if (b.term == SsaTerm.BRANCH_BOOL) {
						boolJcc(b.termA, false, falseTarget);
					} else if (isShapePtr) {
						var sReg = Asm.RDX;
						if (shapeInScratch) sReg = Asm.RCX;
						else {
							var r = getGpr(b.termA, Asm.RAX);
							a.load(4, Asm.RDX, JitX64.mem(r, Val.OBJ_SHAPE_ID));
						}
						a.aluRI(Asm.CMP, 4, sReg, b.termCmp);
						a.jcc(CC.NE, falseTarget);
					} else {
						var r1 = getGpr(b.termA, Asm.RAX);
						var bi = fn.insts[b.termB];
						if (bi.op == SsaOp.CONST_I32) {
							a.aluRI(Asm.CMP, 4, r1, bi.imm);
						} else {
							var r2 = getGpr(b.termB, Asm.RCX);
							a.aluRR(Asm.CMP, 4, r1, r2);
						}
						a.jcc(intCC(SsaOpt.invertCmp(b.termCmp)), falseTarget);
					}
					if (needT1Copy) {
						cold.push(() -> {
							a.bind(falseTarget);
							emitPhiCopies(b.id, t1);
							a.jmp(blkLabels[t1]);
						});
					}
					return;
				}

				var trueTarget = needT0Copy ? a.newLabel() : blkLabels[t0];

				if (b.term == SsaTerm.BRANCH_BOOL) {
					boolJcc(b.termA, true, trueTarget);
				} else if (b.term == SsaTerm.BRANCH_FN_PID) {
					var r = getGpr(b.termA, Asm.RAX);
					var miss = a.newLabel();
					untagChecked(Asm.RCX, r, 6, miss);
					a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.FN_PROTO_ID));
					a.aluRI(Asm.CMP, 4, Asm.RDX, b.termCmp);
					a.jcc(CC.E, trueTarget);
					a.bind(miss);
				} else if (b.term == SsaTerm.BRANCH_OBJ_SHAPE) {
					if (isShapePtr) {
						var sReg = Asm.RDX;
						if (shapeInScratch) sReg = Asm.RCX;
						else {
							var r = getGpr(b.termA, Asm.RAX);
							a.load(4, Asm.RDX, JitX64.mem(r, Val.OBJ_SHAPE_ID));
						}
						a.aluRI(Asm.CMP, 4, sReg, b.termCmp);
						a.jcc(CC.E, trueTarget);
					} else {
						var r = getGpr(b.termA, Asm.RAX);
						var miss = a.newLabel();
						untagChecked(Asm.RCX, r, 4, miss);
						a.load(4, Asm.RDX, JitX64.mem(Asm.RCX, Val.OBJ_SHAPE_ID));
						a.aluRI(Asm.CMP, 4, Asm.RDX, b.termCmp);
						a.jcc(CC.E, trueTarget);
						a.bind(miss);
					}
				} else if (b.term == SsaTerm.BRANCH_I32) {
					var r1 = getGpr(b.termA, Asm.RAX);
					var bi = fn.insts[b.termB];
					if (bi.op == SsaOp.CONST_I32) {
						a.aluRI(Asm.CMP, 4, r1, bi.imm);
					} else {
						var r2 = getGpr(b.termB, Asm.RCX);
						a.aluRR(Asm.CMP, 4, r1, r2);
					}
					a.jcc(intCC(b.termCmp), trueTarget);
				} else if (b.term == SsaTerm.BRANCH_F64) {
					var f1 = getFpr(b.termA, Asm.XMM0), f2 = getFpr(b.termB, Asm.XMM0 + 1);
					var isNeg = b.termCmp >= SsaCmp.NLT || b.termCmp == SsaCmp.NEQ;
					var fallL = a.newLabel();
					a.ucomisdRR(f1, f2);
					a.jcc(CC.P, isNeg ? trueTarget : fallL);
					a.jcc(fltCC(b.termCmp), trueTarget);
					a.bind(fallL);
				} else if (identityConstOf(b.termA) || identityConstOf(b.termB)) {
					var kb = identityConstOf(b.termB);
					var r = getGpr(kb ? b.termA : b.termB, Asm.RAX);
					aluRipConst(Asm.CMP, r, fn.insts[kb ? b.termB : b.termA].imm64);
					a.jcc(b.termCmp == SsaCmp.EQ ? CC.E : CC.NE, trueTarget);
				} else {
					var r1 = getGpr(b.termA, Asm.RAX), r2 = getGpr(b.termB, Asm.RCX);
					var slow = a.newLabel(), fallDone = a.newLabel();
					var isEq = b.termCmp == SsaCmp.EQ;
					movI64(Asm.R11, Val.TAG_MIN());
					a.aluRR(Asm.CMP, 8, r1, Asm.R11); a.jcc(CC.B, slow);
					a.aluRR(Asm.CMP, 8, r2, Asm.R11); a.jcc(CC.B, slow);
					a.aluRR(Asm.CMP, 8, r1, r2);
					var strs = a.newLabel();
					if (isEq) {
						a.jcc(CC.E, trueTarget);
						checkTag(r1, 3); a.jcc(CC.NE, fallDone);
						checkTag(r2, 3); a.jcc(CC.E, strs);
					} else {
						a.jcc(CC.E, fallDone);
						checkTag(r1, 3); a.jcc(CC.NE, trueTarget);
						checkTag(r2, 3); a.jcc(CC.E, strs);
						a.jmp(trueTarget);
					}
					a.bind(fallDone);
					cold.push(() -> {
						a.bind(strs);
						emitStrPairEq(r1, r2, isEq ? trueTarget : fallDone, isEq ? fallDone : trueTarget, slow);
						a.bind(slow);
						var cg = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
						var cf = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
						var saveBytes = (((cg.length + cf.length) * 8 + (win ? 32 : 0)) + 15) & ~15;
						var baseOff = win ? 32 : 0;
						a.aluRI(Asm.SUB, 8, Asm.RSP, saveBytes);
						for (i in 0...cg.length) a.store(8, JitX64.mem(Asm.RSP, baseOff + i * 8), cg[i]);
						for (i in 0...cf.length) a.movsdMR(JitX64.mem(Asm.RSP, baseOff + (cg.length + i) * 8), cf[i]);
						if (r1 == Asm.RCX && r2 == Asm.RAX) { a.movRR(8, Asm.R11, Asm.RAX); a.movRR(8, Asm.RAX, Asm.RCX); a.movRR(8, Asm.RCX, Asm.R11); }
						else if (r2 == Asm.RAX) { a.movRR(8, Asm.RCX, Asm.RAX); if (r1 != Asm.RAX) a.movRR(8, Asm.RAX, r1); }
						else { if (r1 != Asm.RAX) a.movRR(8, Asm.RAX, r1); if (r2 != Asm.RCX) a.movRR(8, Asm.RCX, r2); }
						if (win) { a.movRR(8, Asm.RDX, Asm.RCX); a.movRR(8, Asm.RCX, Asm.RAX); }
						else { a.movRR(8, Asm.RDI, Asm.RAX); a.movRR(8, Asm.RSI, Asm.RCX); }
						callHelper(JitA64.H_STRICT_EQ);
						for (i in 0...cf.length) a.movsdRM(cf[i], JitX64.mem(Asm.RSP, baseOff + (cg.length + i) * 8));
						for (i in 0...cg.length) a.load(8, cg[i], JitX64.mem(Asm.RSP, baseOff + i * 8));
						a.aluRI(Asm.ADD, 8, Asm.RSP, saveBytes);
						a.testRR(4, Asm.RAX, Asm.RAX);
						a.jcc(isEq ? CC.NE : CC.E, trueTarget);
						a.jmp(fallDone);
					});
				}

				emitPhiCopies(b.id, t1);
				if (t1 != nextBid) a.jmp(blkLabels[t1]);

				if (needT0Copy) {
					cold.push(() -> {
						a.bind(trueTarget);
						emitPhiCopies(b.id, t0);
						a.jmp(blkLabels[t0]);
					});
				}

			case _:
		}
	}
}
