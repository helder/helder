package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.SsaIr;
import helder.js.jit.SsaOpt;
import helder.js.jit.SsaLower;
import helder.js.jit.Masm;
import helder.js.jit.MasmX64.mem;
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 SSA -> x86-64 Machine Code Lowerer (SysV + Win64 ABI safe).
// Uses SsaRegAlloc over GPRs (R15 callee; R8,R9,R10[,RSI,RDI] caller) + FPRs (XMM2..XMM15 SysV / XMM2..XMM5 Win64).
// Deopt points call the function's one deopt exit (SsaLower.deoptExits), which resumes in Vm.interpLoop (Deopt.exit).
@:hxmc.unsafe(gc)
@:allow(helder.js.jit.SsaLower)
class SsaX64 extends JsMasmX64 {
	// The interpreter register file (Val* regs) lives in a frame slot (slotRegs), so RBX is allocatable.
	// TAG_INT is read from the constant pool (`or r, [rip]` boxes, `cmp r, [rip]` checks), so R13,
	// which Tier 1 pins to it, is an ordinary callee-saved register here.
	static var CALLEE_GPRS = [Asm.R12, Asm.R13, Asm.R14, Asm.R15, Asm.RBX];
	static var CALLER_GPRS_SYSV = [Asm.R8, Asm.R9, Asm.R10, Asm.RSI, Asm.RDI];
	static var CALLER_GPRS_WIN  = [Asm.R8, Asm.R9, Asm.R10];
	static var CALLEE_FPRS:Array<Int> = [];
	static var CALLER_FPRS_SYSV = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLER_FPRS_WIN  = [2, 3, 4, 5];

	var fn:SsaFunc;
	var slotBase:Int;
	var blkLabels:Array<Int>;
	var deoptLabels:Array<Int>;
	var epiLabel:Int;
	var excLabel:Int;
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
	// the deopt exit makes one on the stack. The standard entry loads them from regs[] and falls into it.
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
		super(win);
		this.fn = fn;
		this.slotBase = win ? -64 : -48;
		computeZext();
	}

	inline function slotFn():Int   return slotBase;
	inline function slotGlob():Int return slotBase - 8;
	inline function slotHelp():Int return slotBase - 16; // unused (loadHelpers)
	inline function slotRegs():Int return slotBase - 24;
	// (slotBase - 32: unused)
	inline function spillOff(loc:Int):Int return slotBase - 32 - ((-loc) * 8); // loc=-1 -> slotBase-40

	// A VAL that always holds an int: BOX_I32, or an int constant
	function isBoxedInt(id:Int):Bool {
		var x = fn.insts[id];
		return x.op == SsaOp.BOX_I32 || (x.op == SsaOp.CONST_VAL && (x.imm64 >>> 48).toInt() == 0xFFFF);
	}

	var wbObj0:Int = -1;
	var wbObj1:Int = -1;
	var lastSelectCondId:Int = -1;
	// The GUARD_CTOR_PROTO emitted last in this block, while only guards and constants have followed it
	// (nothing that could change a function's prototype): null otherwise
	var ctorProtoGuard:SsaInst = null;
	var knownCtorProto:I64 = 0; // for the ALLOC_CTOR_OBJ being emitted: its new.target's prototype, checked by that guard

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
		if (l >= 0) return l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(scratch, valId);
			return scratch;
		}
		a.load(8, scratch, mem(Asm.RBP, spillOff(l)));
		return scratch;
	}

	function getGprIn(valId:Int, dst:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			if (l != dst) a.movRR(8, dst, l);
		} else if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(dst, valId);
		} else {
			a.load(8, dst, mem(Asm.RBP, spillOff(l)));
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
			a.store(8, mem(Asm.RBP, spillOff(l)), src);
		}
	}

	function getFpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		if (l >= 0) return Asm.XMM0 + l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematFpr(scratch, valId);
			return scratch;
		}
		a.movsdRM(scratch, mem(Asm.RBP, spillOff(l)));
		return scratch;
	}

	function putFpr(valId:Int, xSrc:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			var dl = Asm.XMM0 + l;
			if (dl != xSrc) a.movsdRR(dl, xSrc);
		} else {
			a.movsdMR(mem(Asm.RBP, spillOff(l)), xSrc);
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

	// to l if this code is invalid: its dependency cell (Deps, a constant address) is not 0
	@:access(hxmc.x64.Asm)
	function branchInvalid(l:Int) {
		var p = fn.depsCell;
		a.ripPlaceholder = true;
		a.load(8, MasmX64.scratchVal, mem(-1, 0));
		a.ripPlaceholder = false;
		a.b.len -= 4;
		a.labelRefs.push({at: a.b.len, label: poolLabel(p.toI64())});
		a.b.u32(0);
		a.aluMI(Asm.CMP, 4, mem(MasmX64.scratchVal, 0), 0);
		a.jcc(CC.NE, l);
	}

	// SsaLower's operations (see there): a result's register, an operand's (built in hint when not in
	// one), a deopt's label, untagging and compare-and-branch.
	inline function defReg(valId:Int):Int return gdst(valId);
	inline function useRegFor(valId:Int, d:Int):Int return getGpr(valId, d);
	inline function useReg(valId:Int, scratch:Int):Int return getGpr(valId, scratch);
	inline function deoptLabel(ins:SsaInst):Int return deoptLabels[ins.deoptId];
	// the globals object (its epochs): in scratchVal
	function globalsReg():Int {
		a.load(8, MasmX64.scratchVal, mem(Asm.RBP, slotGlob()));
		return MasmX64.scratchVal;
	}
	// Helper hid called with args, the caller-saved registers kept; keep (a scratch register, or -1)
	// kept too, on the stack; its result in helperRet (unless keep is it), with result in scratchRet too
	function callHelperSaving(hid:Int, args:Array<HelperArg>, keep:Int = -1, result:Bool = false) {
		if (keep >= 0) {
			a.aluRI(Asm.SUB, 8, Asm.RSP, 16);
			a.store(8, mem(Asm.RSP, 0), keep);
		}
		var saved = saveCallerRegs();
		spBias = saved + (keep >= 0 ? 16 : 0);
		SsaLower.setArgs(this, args);
		spBias = 0;
		callHelper(hid);
		if (result) a.movRR(8, MasmX64.scratchRet, Asm.RAX);
		restoreCallerRegs(saved);
		if (keep >= 0) {
			a.load(8, keep, mem(Asm.RSP, 0));
			a.aluRI(Asm.ADD, 8, Asm.RSP, 16);
		}
	}

	// FPRs: a double result's register (useFprFor: built in fd when not in one), an operand's; scratch
	inline function defFpr(valId:Int):Int return xdst(valId);
	inline function useFprFor(valId:Int, fd:Int):Int return getFpr(valId, fd);
	inline function useFpr(valId:Int, scratch:Int):Int return getFpr(valId, scratch);
	// v's value is in register r (an FPR for an F64)
	function holds(v:Int, r:Int):Bool {
		var l = fn.loc[v];
		return l >= 0 && (fn.insts[v].rep == SsaRep.F64 ? Asm.XMM0 + l : l) == r;
	}
	// Operands named yv are I32 values (ids): a constant is an immediate, a spilled value a memory
	// operand, a rematerialized one built in RCX (shift counts: always in RCX).
	// d = x op yv, wrapping (d is not yv's register unless it is x; x is not RCX)
	function int32Op(op:IntOp, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv], ly = fn.loc[yv];
		var k = yi.op == SsaOp.CONST_I32;
		switch op {
			case SHL | SAR | SHR:
				var o = op == SHL ? Asm.SHL : (op == SAR ? Asm.SAR : Asm.SHR);
				if (k) {
					if (d != x) a.movRR(4, d, x);
					if ((yi.imm & 31) != 0) a.shiftI(o, 4, d, yi.imm & 31);
				} else {
					getGprIn(yv, Asm.RCX);
					if (d != x) a.movRR(4, d, x);
					a.shiftCl(o, 4, d);
				}
			case MUL:
				if (k) {
					a.imulRRI(4, d, x, yi.imm);
				} else if (ly < 0 && ly != SsaRegAlloc.LOC_REMAT) {
					if (d != x) a.movRR(4, d, x);
					a.imulRM(4, d, mem(Asm.RBP, spillOff(ly)));
				} else {
					var ry = getGpr(yv, Asm.RCX);
					if (d != x) a.movRR(4, d, x);
					a.imulRR(4, d, ry);
				}
			default:
				if (d != x && (op == ADD || op == SUB) && (k || (op == ADD && ly >= 0 && ly != d))) {
					// a three-operand add: lea
					a.lea(4, d, k ? mem(x, op == ADD ? yi.imm : -yi.imm) : mem(x, 0, ly, 1));
				} else {
					alu32V(MasmX64.aluOf(op), d, x, yv);
				}
		}
	}
	// d = x op yv for an add or subtract, to l on signed overflow (d is not yv's register unless it is x)
	function int32OpOvf(op:IntOp, d:Int, x:Int, yv:Int, l:Int) {
		alu32V(MasmX64.aluOf(op), d, x, yv);
		a.jcc(CC.O, l);
	}
	// d = x <o> yv (an Asm ALU op)
	function alu32V(o:Int, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv], ly = fn.loc[yv];
		if (yi.op == SsaOp.CONST_I32) {
			if (d != x) a.movRR(4, d, x);
			a.aluRI(o, 4, d, yi.imm);
		} else if (ly < 0 && ly != SsaRegAlloc.LOC_REMAT) {
			if (d != x) a.movRR(4, d, x);
			a.aluRM(o, 4, d, mem(Asm.RBP, spillOff(ly)));
		} else {
			var ry = getGpr(yv, Asm.RCX);
			if (d != x) a.movRR(4, d, x);
			a.aluRR(o, 4, d, ry);
		}
	}
	// d = 1 if x compares c with yv, else 0
	function cmp32Set(c:Cond, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv], ly = fn.loc[yv];
		var k = yi.op == SsaOp.CONST_I32, m = !k && ly < 0 && ly != SsaRegAlloc.LOC_REMAT;
		var ry = k || m ? -1 : getGpr(yv, Asm.RCX);
		// zeroed before the compare unless an operand is in d
		var zeroFirst = d != x && d != ry;
		if (zeroFirst) a.aluRR(Asm.XOR, 4, d, d);
		if (k) a.aluRI(Asm.CMP, 4, x, yi.imm)
		else if (m) a.aluRM(Asm.CMP, 4, x, mem(Asm.RBP, spillOff(ly)))
		else a.aluRR(Asm.CMP, 4, x, ry);
		a.setcc(MasmX64.cc(c), d);
		if (!zeroFirst) a.movzx8R(d, d);
	}
	// fd = fx op yv (an F64 value: a spilled one a memory operand, else built in XMM1; fd is not yv's
	// register unless it is fx)
	function f64Op(op:FpOp, fd:Int, fx:Int, yv:Int) {
		var o = switch op { case FADD: 0x58; case FSUB: 0x5C; case FMUL: 0x59; default: 0x5E; };
		var ly = fn.loc[yv];
		if (ly < 0 && ly != SsaRegAlloc.LOC_REMAT) {
			a.movsdRR(fd, fx);
			a.sdRM(o, fd, mem(Asm.RBP, spillOff(ly)));
		} else {
			var fy = getFpr(yv, Asm.XMM0 + 1);
			a.movsdRR(fd, fx);
			a.sdRR(o, fd, fy);
		}
	}

	// Values: a BOOL result's register (its own, else scratchOp2: apart from operands built in
	// scratchOp0/1), v's value into r
	inline function defBool(valId:Int):Int return bdst(valId);
	inline function useRegIn(valId:Int, r:Int) getGprIn(valId, r);
	// d = the int32 in the boxed value s (I32 value v: its upper half may keep the tag where zext[v]
	// allows); with fail -1 s holds an int, else ints inline, integral doubles (not -0) out of line
	// (through RCX, XMM0, XMM1), anything else to fail
	// (then: where the out-of-line path continues, else after)
	function unboxInt32(d:Int, s:Int, fail:Int, v:Int, then:Int = -1) {
		if (fail < 0) {
			if (s != d || zext[v]) a.movRR(4, d, s);
		} else {
			var got = then >= 0 ? then : a.newLabel();
			unboxI32(d, fail, got, s, zext[v]);
			if (then < 0) a.bind(got);
		}
	}
	// d = the boxed int of s, the I32 value v (-1: any; its upper half is zeroed unless zext[v])
	function boxInt32(d:Int, s:Int, v:Int) {
		if (s != d || v < 0 || !zext[v]) a.movRR(4, d, s);
		boxIntTag(d);
	}
	// Helper hid called with args (SsaLower.setArgs), the caller-saved registers not kept (the register
	// allocator saw a call): its result in helperRet. Win64: arguments past the fourth, constants, go on
	// the stack above the shadow space (pushValues leaves room for them).
	function callHelperArgs(hid:Int, args:Array<HelperArg>) {
		if (win && args.length > 4) {
			SsaLower.setArgs(this, args.slice(0, 4));
			for (i in 4...args.length) {
				setArg(Asm.R11, args[i], -1);
				a.store(8, mem(Asm.RSP, 32 + (i - 4) * 8), Asm.R11);
			}
		} else {
			SsaLower.setArgs(this, args);
		}
		callHelper(hid);
	}
	// building v (useReg) keeps the flags: a rematerialized constant may be built by xor
	inline function useKeepsFlags(v:Int):Bool return fn.loc[v] != SsaRegAlloc.LOC_REMAT;

	// Arrays: an I32 value's register to index memory by (zero-extended; built in scratch when it is
	// not)
	inline function useIndex(v:Int, scratch:Int):Int return idxGpr(v, scratch);

	// the frame's interpreter register file (Val*), its running function (Fn*, untagged): loaded into
	// scratch
	function frameRegsReg(scratch:Int):Int {
		a.load(8, scratch, mem(Asm.RBP, slotRegs()));
		return scratch;
	}
	function frameFnReg(scratch:Int):Int {
		a.load(8, scratch, mem(Asm.RBP, slotFn()));
		return scratch;
	}
	// the frame-pointer offset of spill slot loc (< 0) is spillBase() + 8 * loc
	inline function spillBase():Int return slotBase - 32;
	// the frame's register file, or 0 where it has none (code with a fast entry keeps none: the
	// standard entry falls into the fast one): in scratch
	function deoptRegsReg(scratch:Int):Int {
		if (!fastEntry) return frameRegsReg(scratch);
		a.aluRR(Asm.XOR, 4, scratch, scratch);
		return scratch;
	}
	// A call's registers: the callee's closure (Fn*), the entry called
	static inline var callFn = Asm.RCX;
	static inline var callTarget = Asm.R11;
	// The fast entry's registers: operand 0 (FAST_THIS), then up to fastArgRegs() more (none on Win64: -1)
	inline function fastArgRegs():Int return win ? -1 : FAST_ARGS.length;
	inline function fastArgReg(i:Int):Int return i == 0 ? FAST_THIS : FAST_ARGS[i - 1];
	// this code has a fast entry (callFast(-1, ...))
	inline function hasFastEntry():Bool return fastEntry;
	// Calls the fast entry at target (or, -1, this code's own), its operands in fastArgReg, the callee's
	// closure in callFn or, non-zero, the constant fnConst (into RSI; RDX the globals)
	function callFast(target:Int, fnConst:I64) {
		if (fnConst != (0 : I64)) movI64(Asm.RSI, fnConst) else a.movRR(8, Asm.RSI, callFn);
		a.load(8, Asm.RDX, mem(Asm.RBP, slotGlob()));
		if (target >= 0) {
			a.callR(target);
		} else {
			a.b.u8(0xe8);
			a.labelRefs.push({at: a.b.len, label: fastEntryLabel});
			a.b.u32(0);
		}
	}
	// Calls the standard entry at target (not an argument register) with the register file at [stack
	// pointer + off] and the callee's closure in callFn; the globals and helpers as this code's
	function callStd(target:Int, off:Int) {
		if (win) {
			a.movRR(8, Asm.RDX, callFn);
			a.lea(8, Asm.RCX, mem(Asm.RSP, off));
			a.load(8, Asm.R8, mem(Asm.RBP, slotGlob()));
			loadHelpers(Asm.R9);
		} else {
			a.lea(8, Asm.RDI, mem(Asm.RSP, off));
			a.movRR(8, Asm.RSI, callFn);
			a.load(8, Asm.RDX, mem(Asm.RBP, slotGlob()));
			loadHelpers(Asm.RCX);
		}
		a.callR(target);
	}

	// Frames: set up this code's frame (the frame pointer, the callee-saved registers it uses, its
	// spill slots and fixed slots, the standard entry's arguments in them)
	function enterFrame() {
		var usedCallee = fn.usedCalleeGprs;
		nPushed = usedCallee.length + (win ? 2 : 0);
		slotBase = -(nPushed + 1) * 8;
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
			a.store(8, mem(Asm.RBP, slotRegs()), Asm.RCX);
			a.store(8, mem(Asm.RBP, slotFn()), Asm.RDX);
			a.store(8, mem(Asm.RBP, slotGlob()), Asm.R8);
		} else {
			if (!fastEntry) a.store(8, mem(Asm.RBP, slotRegs()), Asm.RDI);
			a.store(8, mem(Asm.RBP, slotFn()), Asm.RSI);
			a.store(8, mem(Asm.RBP, slotGlob()), Asm.RDX);
		}
	}
	var nPushed = 0;
	// tear it down and return (the stack pointer from the frame pointer)
	function exitFrame() {
		a.lea(8, Asm.RSP, mem(Asm.RBP, -nPushed * 8));
		if (win) {
			a.pop(Asm.RDI);
			a.pop(Asm.RSI);
		}
		var usedCallee = fn.usedCalleeGprs;
		var i = usedCallee.length - 1;
		while (i >= 0) { a.pop(usedCallee[i]); i--; }
		a.pop(Asm.RBP);
		a.ret();
	}
	// Spill slots (SsaRegAlloc locations < 0): d = the slot's 64 bits, the slot = s; the same for doubles;
	// fd = fs; the FPR of an FPR location >= 0
	inline function loadSpill(d:Int, slot:Int) a.load(8, d, mem(Asm.RBP, spillOff(slot)));
	inline function storeSpill(slot:Int, s:Int) a.store(8, mem(Asm.RBP, spillOff(slot)), s);
	inline function loadSpillF64(fd:Int, slot:Int) a.movsdRM(fd, mem(Asm.RBP, spillOff(slot)));
	inline function storeSpillF64(slot:Int, fs:Int) a.movsdMR(mem(Asm.RBP, spillOff(slot)), fs);
	inline function fprOfLoc(l:Int):Int return Asm.XMM0 + l;

	function saveCallerRegs():Int {
		var gprs = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
		var fprs = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
		var base = win ? 32 : 0;
		var total = ((base + (gprs.length + fprs.length) * 8) + 15) & ~15;
		a.aluRI(Asm.SUB, 8, Asm.RSP, total);
		var off = base;
		for (r in gprs) { a.store(8, mem(Asm.RSP, off), r); off += 8; }
		for (f in fprs) { a.movsdMR(mem(Asm.RSP, off), f); off += 8; }
		return total;
	}

	function restoreCallerRegs(total:Int) {
		var gprs = win ? CALLER_GPRS_WIN : CALLER_GPRS_SYSV;
		var fprs = win ? CALLER_FPRS_WIN : CALLER_FPRS_SYSV;
		var off = win ? 32 : 0;
		for (r in gprs) { a.load(8, r, mem(Asm.RSP, off)); off += 8; }
		for (f in fprs) { a.movsdRM(f, mem(Asm.RSP, off)); off += 8; }
		a.aluRI(Asm.ADD, 8, Asm.RSP, total);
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

	function emit():Ptr {
		var c = SsaLower.code(this);
		if (c == null) return Ptr.nil();
		emitConstPool();
		a.finish(0);
		alignConstPool();
		a.patchLabelRefs();
		var ptr = JitMem.emitRawBytes(a.b.b, a.b.len);
		SsaLower.installed(this, c, ptr, a.b.b, a.b.len, "x64");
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

	// Every instruction is lowered by SsaLower (NOP: nothing)
	inline function emitInst(ins:SsaInst) SsaLower.emit(this, ins);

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
			a.load(8, Asm.RCX, mem(Asm.R11, Val.FN_CTOR_PROTO));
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
			a.load(8, Asm.RCX, mem(Asm.R11, Val.FN_CTOR_PROTO));
			untagChecked(Asm.R11, Asm.RCX, 4, dl); // lazy ctorProto -> deopt
		}
		untagChecked(Asm.R11, lr, 4, notObj); // T_OBJ
		a.load(8, Asm.RDX, mem(Asm.R11, Val.OBJ_PROTO));
		// RDX = a prototype of lhs: walk the chain while it holds objects
		var walk = a.newLabel();
		a.bind(walk);
		a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.RCX); a.jcc(CC.E, retT);
		movI64(Asm.RAX, -Val.TAG_OBJ()); // RDX + RAX: the pointer of an object, else >= 2^48
		a.bind(loop);
		var notObjLink = a.newLabel();
		a.lea(8, Asm.R11, mem(Asm.RDX, 0, Asm.RAX, 1));
		aluRipConst(Asm.CMP, Asm.R11, (1 : I64) << 48);
		a.jcc(CC.AE, notObjLink);
		a.load(8, Asm.RDX, mem(Asm.R11, Val.OBJ_PROTO));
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
			a.load(8, Asm.RDX, mem(Asm.R11, Val.ARR_PROTO));
			a.jmp(walk);
			a.bind(notArr);
			checkTag(lr, 6); a.jcc(CC.E, dl); // T_FN -> deopt; all primitives -> false!
			a.jmp(retF);
		});
	}

	// What the block's end fuses with its last instruction (SsaLower.fuseTerm), uses counted for it
	var fusedBool = -1;
	var fusedGs = -1;
	var shapeInScratch = false;
	var boolUses:Array<Int>;
}
