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
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.a64.Asm;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 SSA -> ARM64 Machine Code Lowerer.
// Uses SsaRegAlloc over 12 GPRs (x23..x26 callee, x8..x15 caller) + 14 FPRs (d8..d15 callee, d2..d7 caller).
// Deopt points call the function's one deopt exit (SsaLower.deoptExits), which resumes in Vm.interpLoop (Deopt.exit).
@:hxmc.unsafe(gc)
@:allow(helder.js.jit.SsaLower)
class SsaA64 extends JsMasmA64 {
	static inline var R_REGS = 19;
	static inline var R_FN   = 20;
	static inline var R_GLOB = 21;

	static var CALLEE_GPRS      = [23, 24, 25, 26, 27, 28];
	static var CALLEE_GPRS_LEAF = [23, 24, 25, 26, 27, 28, 21];
	static var CALLER_GPRS = [6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLEE_FPRS = [8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLER_FPRS = [2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31];

	var fn:SsaFunc;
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

	public static function compile(p:Proto):Ptr return compileAt(p, -1);

	// A body entered only at the loop header at loopPc (on-stack replacement): see SsaFunc.osrPc
	public static function compileOsr(p:Proto, loopPc:Int):Ptr return compileAt(p, loopPc);

	static function compileAt(p:Proto, osrPc:Int):Ptr {
		if (!JitMem.isAvailable() || !JitMem.isArm64()) return Ptr.nil();
		if (!SsaBuilder.canCompile(p)) return Ptr.nil();
		var ssa = SsaBuilder.build(p, osrPc);
		if (ssa == null) return Ptr.nil();
		var canUseGlobReg = true;
		for (bid in ssa.rpo) {
			for (ins in ssa.blocks[bid].insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.LOAD_GLOB || ins.op == SsaOp.STORE_GLOB || SsaOp.clobbersCallerRegsInst(ssa, ins)) {
					canUseGlobReg = false; break;
				}
			}
			if (!canUseGlobReg) break;
		}
		SsaRegAlloc.run(ssa, canUseGlobReg ? CALLEE_GPRS_LEAF : CALLEE_GPRS, CALLER_GPRS, CALLEE_FPRS, CALLER_FPRS);
		SsaBuilder.dumpFuncSsa(ssa);
		var c = new SsaA64(ssa);
		return c.emit();
	}

	function new(fn:SsaFunc) {
		super();
		this.fn = fn;
	}

	var wbObj0:Int = -1;
	var wbObj1:Int = -1;
	var lastSelectCondId:Int = -1;
	// The GUARD_CTOR_PROTO emitted last in this block, while only guards and constants have followed it
	// (nothing that could change a function's prototype): null otherwise
	var ctorProtoGuard:SsaInst = null;
	var knownCtorProto:I64 = 0; // for the ALLOC_CTOR_OBJ being emitted: its new.target's prototype, checked by that guard
	var fastEntry:Bool = false;
	var fastEntryLabel:Int = -1;
	var usedCallerFprs:Array<Int>;

	// The function a CONST_VAL holds, else 0
	function constFnOf(id:Int):I64 {
		if (id < 0) return 0;
		var c = fn.insts[id];
		return c.op == SsaOp.CONST_VAL && Val.isFn(c.imm64) ? c.imm64 : (0 : I64);
	}

	// A VAL that always holds an int: BOX_I32, or an int constant
	function isBoxedInt(id:Int):Bool {
		var x = fn.insts[id];
		return x.op == SsaOp.BOX_I32 || (x.op == SsaOp.CONST_VAL && (x.imm64 >>> 48).toInt() == 0xFFFF);
	}

	inline function spillOff(loc:Int):Int return -((-loc) * 8); // loc=-1 -> -8, loc=-2 -> -16

	function emitRematGpr(dst:Int, valId:Int) {
		var ci = fn.insts[valId];
		if (ci.op == SsaOp.CONST_I32) a.movI(false, dst, ci.imm, 0)
		else movI64(dst, ci.imm64);
	}

	function emitRematFpr(dst:Int, valId:Int) {
		movI64(16, fn.insts[valId].imm64);
		a.fmovFromGpr(dst, 16);
	}

	// Load SSA GPR value into its assigned reg or scratch; returns register holding value
	function getGpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		if (l >= 0) return l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(scratch, valId);
			return scratch;
		}
		ldr64(scratch, 29, spillOff(l));
		return scratch;
	}

	function getGprIn(valId:Int, dst:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			if (l != dst) a.movR(true, dst, l);
		} else if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematGpr(dst, valId);
		} else {
			ldr64(dst, 29, spillOff(l));
		}
	}

	function dstGpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		return l >= 0 ? l : scratch;
	}

	function putGpr(valId:Int, reg:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			if (l != reg) a.movR(true, l, reg);
		} else {
			str64(reg, 29, spillOff(l));
		}
	}

	function getFpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		if (l >= 0) return l;
		if (l == SsaRegAlloc.LOC_REMAT) {
			emitRematFpr(scratch, valId);
			return scratch;
		}
		ldrD64(scratch, 29, spillOff(l));
		return scratch;
	}

	function dstFpr(valId:Int, scratch:Int):Int {
		var l = fn.loc[valId];
		return l >= 0 ? l : scratch;
	}

	function putFpr(valId:Int, dreg:Int) {
		var l = fn.loc[valId];
		if (l >= 0) {
			if (l != dreg) fmovD(l, dreg);
		} else {
			strD64(dreg, 29, spillOff(l));
		}
	}

	// A constant that `===` compares by identity: undefined, null, booleans, symbols and objects (not a
	// number or string): the strict equality is then one 64-bit compare.
	function identityConstOf(id:Int):Bool {
		if (id < 0) return false;
		var c = fn.insts[id];
		if (c.op != SsaOp.CONST_VAL) return false;
		var t = Val.tagOf(c.imm64);
		return t == Val.T_SPEC || (t >= Val.T_FN && t <= Val.T_OBJ);
	}

	// SsaLower's operations (see there): a result's register, an operand's (useRegFor: built in x0 when
	// not in one, where x64 builds it in the result's), a deopt's label, untagging and compare-and-branch.
	inline function defReg(valId:Int):Int return dstGpr(valId, 0);
	inline function useRegFor(valId:Int, d:Int):Int return getGpr(valId, 0);
	inline function useReg(valId:Int, scratch:Int):Int return getGpr(valId, scratch);
	inline function deoptLabel(ins:SsaInst):Int return deoptLabels[ins.deoptId];
	// to l if this code is invalid: its dependency cell (Deps, a constant address) is not 0
	function branchInvalid(l:Int) {
		ldrConst(17, fn.depsCell.toI64());
		branch32(NE, 17, 0, 0, l);
	}
	// the globals object (its epochs)
	inline function globalsReg():Int return R_GLOB;
	// Helper hid called with args, the caller-saved registers kept; keep (a scratch register, or -1)
	// kept too, on the stack; its result in helperRet (unless keep is it), with result in scratchRet too
	function callHelperSaving(hid:Int, args:Array<HelperArg>, keep:Int = -1, result:Bool = false) {
		if (keep >= 0) {
			a.addSubI(2, true, Asm.SP, Asm.SP, 16);
			a.ldst(false, 8, false, true, keep, Asm.SP, 0);
		}
		spBias = keep >= 0 ? 16 : 0;
		#if (hxmc.arch == "arm64")
		SsaLower.setArgs(this, args);
		#end
		spBias = 0;
		callHelperPreserveCaller(hid);
		if (result) a.movR(true, MasmA64.scratchRet, 0);
		if (keep >= 0) {
			a.ldst(true, 8, false, true, keep, Asm.SP, 0);
			a.addSubI(0, true, Asm.SP, Asm.SP, 16);
		}
	}

	// FPRs: a double result's register (useFprFor: built in d0 when not in one), an operand's; scratch
	inline function defFpr(valId:Int):Int return dstFpr(valId, 0);
	inline function useFprFor(valId:Int, fd:Int):Int return getFpr(valId, 0);
	inline function useFpr(valId:Int, scratch:Int):Int return getFpr(valId, scratch);
	// v's value is in register r
	inline function holds(v:Int, r:Int):Bool return fn.loc[v] >= 0 && fn.loc[v] == r;
	// Operands named yv are I32 values (ids): a constant is an immediate where the instruction takes
	// it, else (or not constant) in its register or built in x1 (x is then not x1).
	// d = x op yv, wrapping
	function int32Op(op:IntOp, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv];
		var k = yi.op == SsaOp.CONST_I32;
		switch op {
			case ADD | SUB:
				addSub32V(op == ADD ? 0 : 2, d, x, yv);
			case AND | OR | XOR:
				var lop = op == AND ? 0 : (op == OR ? 1 : 2);
				var nb = k ? lowMaskBits(yi.imm) : 0;
				if (nb > 0) {
					var baseOp = lop == 0 ? 0x12000000 : (lop == 1 ? 0x32000000 : 0x52000000);
					a.b.u32(baseOp | (((nb - 1) & 31) << 10) | ((x & 31) << 5) | (d & 31));
				} else {
					a.logicR(lop, false, d, x, getGpr(yv, 1));
				}
			case MUL:
				a.mul(false, d, x, getGpr(yv, 1));
			default:
				if (k) {
					var n = yi.imm & 31;
					if (n == 0) a.movR(false, d, x);
					else if (op == SHL) a.b.u32(0x53000000 | (((32 - n) & 31) << 16) | (((31 - n) & 31) << 10) | ((x & 31) << 5) | (d & 31));
					else if (op == SAR) a.b.u32(0x13007C00 | ((n & 31) << 16) | ((x & 31) << 5) | (d & 31));
					else a.b.u32(0x53007C00 | ((n & 31) << 16) | ((x & 31) << 5) | (d & 31)); // lsr
				} else {
					a.dp2(op == SHL ? 2 : (op == SAR ? 4 : 3), false, d, x, getGpr(yv, 1));
				}
		}
	}
	// d = x op yv for an add or subtract, to l on signed overflow
	function int32OpOvf(op:IntOp, d:Int, x:Int, yv:Int, l:Int) {
		addSub32V(op == ADD ? 1 : 3, d, x, yv);
		a.bcond(Asm.VS, l);
	}
	// d = x + yv, x - yv (o: addSubI's op, 0 add, 2 sub, 1 and 3 setting the flags); a constant within
	// 4095 of 0 an immediate, a negative one by the opposite op (the same flags)
	function addSub32V(o:Int, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv];
		if (yi.op == SsaOp.CONST_I32 && yi.imm >= 0 && yi.imm < 4096) a.addSubI(o, false, d, x, yi.imm);
		else if (yi.op == SsaOp.CONST_I32 && yi.imm < 0 && yi.imm > -4096) a.addSubI(o ^ 2, false, d, x, -yi.imm);
		else a.addSubR(o, false, d, x, getGpr(yv, 1));
	}
	// d = 1 if x compares c with yv, else 0
	function cmp32Set(c:Cond, d:Int, x:Int, yv:Int) {
		var yi = fn.insts[yv];
		if (yi.op == SsaOp.CONST_I32 && yi.imm >= 0 && yi.imm < 4096) a.cmpI(false, x, yi.imm);
		else if (yi.op == SsaOp.CONST_I32 && yi.imm < 0 && yi.imm > -4096) a.cmnI(false, x, -yi.imm);
		else a.cmpR(false, x, getGpr(yv, 1));
		a.cset(false, d, MasmA64.cc(c));
	}
	// fd = fx op yv (an F64 value: in its register or built in d1; fx is not d1)
	function f64Op(op:FpOp, fd:Int, fx:Int, yv:Int) {
		var fop = switch op { case FADD: 2; case FSUB: 3; case FMUL: 0; default: 1; };
		a.fop2(fop, fd, fx, getFpr(yv, 1));
	}

	// Values: a BOOL result's register (its own, else scratchOp2: apart from operands built in
	// scratchOp0/1), v's value into r
	inline function defBool(valId:Int):Int return dstGpr(valId, 2);
	inline function useRegIn(valId:Int, r:Int) getGprIn(valId, r);
	// d = the int32 in the boxed value s; with fail -1 s holds an int, else ints inline, integral
	// doubles (not -0) out of line (through x16, d0, d1), anything else to fail (s is not x16, x17)
	// (then: where the out-of-line path continues, else after)
	function unboxInt32(d:Int, s:Int, fail:Int, v:Int, then:Int = -1) {
		if (fail < 0) {
			a.movR(false, d, s);
		} else {
			var got = then >= 0 ? then : a.newLabel();
			unboxI32(s, d, fail, got);
			if (then < 0) a.bind(got);
		}
	}
	// d = the boxed int of the low 32 bits of s (through x16; v: the I32 value, or -1)
	function boxInt32(d:Int, s:Int, v:Int) {
		a.movR(false, 16, s);
		boxIntTag(d, 16);
	}
	// Helper hid called with args (SsaLower.setArgs), the caller-saved registers not kept (the register
	// allocator saw a call): its result in helperRet
	function callHelperArgs(hid:Int, args:Array<HelperArg>) {
		#if (hxmc.arch == "arm64")
		SsaLower.setArgs(this, args);
		#end
		callHelper(hid);
	}
	// building v (useReg) keeps the flags (constants are built by moves)
	inline function useKeepsFlags(v:Int):Bool return true;

	// Arrays: an I32 value's register to index memory by (the masm's accesses extend its low 32 bits)
	inline function useIndex(v:Int, scratch:Int):Int return getGpr(v, scratch);

	// the frame's interpreter register file (Val*), its running function (Fn*, untagged): their registers
	inline function frameRegsReg(scratch:Int):Int return R_REGS;
	inline function frameFnReg(scratch:Int):Int return R_FN;
	// the frame-pointer offset of spill slot loc (< 0) is spillBase() + 8 * loc
	inline function spillBase():Int return 0;
	// the frame's register file, or 0 where it has none (entered at the fast entry, which passes x0 = 0)
	inline function deoptRegsReg(scratch:Int):Int return R_REGS;
	// A call's registers: the callee's closure (Fn*), the entry called
	static inline var callFn = 1;
	static inline var callTarget = 17;
	// The fast entry's registers: operand 0 (x2), then up to fastArgRegs() more (x3..x6)
	inline function fastArgRegs():Int return 4;
	inline function fastArgReg(i:Int):Int return 2 + i;
	// this code has a fast entry (callFast(-1, ...))
	inline function hasFastEntry():Bool return fastEntry;
	// Calls the fast entry at target (or, -1, this code's own), its operands in fastArgReg, the callee's
	// closure in callFn or, non-zero, the constant fnConst (x0 = 0: no register file)
	function callFast(target:Int, fnConst:I64) {
		if (fnConst != (0 : I64)) ldrConst(callFn, fnConst);
		a.movI(true, 0, 0, 0);
		if (target >= 0) a.blr(target) else a.bl(fastEntryLabel);
	}
	// Calls the standard entry at target with the register file at [stack pointer + off] (x0) and the
	// callee's closure in callFn; the globals and helpers stay in their registers
	function callStd(target:Int, off:Int) {
		a.addSubI(0, true, 0, Asm.SP, off);
		a.blr(target);
	}

	// Frames: set up this code's frame (x29/x30, x19/x20, the other callee-saved pairs and FPRs it uses,
	// its spill slots; the register file and function in their registers). x21/x22 (R_GLOB, R_HELP) are
	// pinned by JitA64.entryTramp; x21 is allocated only in code that calls nothing and reads no global.
	function enterFrame() {
		var used = fn.usedCalleeGprs;
		savedPairs = [for (r in [23, 25, 27]) if (used.indexOf(r) >= 0 || used.indexOf(r + 1) >= 0) r];
		if (used.indexOf(21) >= 0) savedPairs.push(21);
		var gprSaveBytes = 32 + savedPairs.length * 16;
		frameSz = gprSaveBytes + ((fn.usedCalleeFprs.length * 8 + 15) & ~15);
		a.pair(false, 29, 30, Asm.SP, -frameSz, 1);
		a.movSp(29, Asm.SP);
		a.pair(false, 19, 20, Asm.SP, 16, 0);
		for (i in 0...savedPairs.length) a.pair(false, savedPairs[i], savedPairs[i] + 1, Asm.SP, 32 + i * 16, 0);
		for (i in 0...fn.usedCalleeFprs.length) strD(fn.usedCalleeFprs[i], Asm.SP, gprSaveBytes + i * 8);
		subSp((fn.spillCount * 8 + 15) & ~15);
		a.movR(true, R_REGS, 0);
		a.movR(true, R_FN, 1);
	}
	var savedPairs:Array<Int>;
	var frameSz = 0;
	// tear it down and return
	function exitFrame() {
		if (fn.spillCount > 0) a.movSp(Asm.SP, 29);
		var gprSaveBytes = 32 + savedPairs.length * 16;
		for (i in 0...fn.usedCalleeFprs.length) ldrD(fn.usedCalleeFprs[i], Asm.SP, gprSaveBytes + i * 8);
		for (i in 0...savedPairs.length) a.pair(true, savedPairs[i], savedPairs[i] + 1, Asm.SP, 32 + i * 16, 0);
		a.pair(true, 19, 20, Asm.SP, 16, 0);
		a.pair(true, 29, 30, Asm.SP, frameSz, 2);
		a.ret();
	}
	// Spill slots (SsaRegAlloc locations < 0): d = the slot's 64 bits, the slot = s; the same for doubles
	// (through x16 where no immediate holds the offset); fd = fs; the FPR of an FPR location >= 0
	inline function loadSpill(d:Int, slot:Int) ldr64(d, 29, spillOff(slot));
	inline function storeSpill(slot:Int, s:Int) str64(s, 29, spillOff(slot));
	inline function loadSpillF64(fd:Int, slot:Int) ldrD64(fd, 29, spillOff(slot));
	inline function storeSpillF64(slot:Int, fs:Int) strD64(fs, 29, spillOff(slot));
	inline function fprOfLoc(l:Int):Int return l;

	function callHelperPreserveCaller(hid:Int) {
		var nF = usedCallerFprs.length;
		var bytes = (80 + nF * 8 + 15) & ~15;
		a.addSubI(2, true, Asm.SP, Asm.SP, bytes);
		a.pair(false, 6, 7, Asm.SP, 0, 0);
		a.pair(false, 8, 9, Asm.SP, 16, 0);
		a.pair(false, 10, 11, Asm.SP, 32, 0);
		a.pair(false, 12, 13, Asm.SP, 48, 0);
		a.pair(false, 14, 15, Asm.SP, 64, 0);
		for (i in 0...nF) strD(usedCallerFprs[i], Asm.SP, 80 + i * 8);
		callHelper(hid);
		for (i in 0...nF) ldrD(usedCallerFprs[i], Asm.SP, 80 + i * 8);
		a.pair(true, 6, 7, Asm.SP, 0, 0);
		a.pair(true, 8, 9, Asm.SP, 16, 0);
		a.pair(true, 10, 11, Asm.SP, 32, 0);
		a.pair(true, 12, 13, Asm.SP, 48, 0);
		a.pair(true, 14, 15, Asm.SP, 64, 0);
		a.addSubI(0, true, Asm.SP, Asm.SP, bytes);
	}

	function checkExc() {
		movI64(16, Val.EXC());
		a.cmpR(true, 0, 16);
		a.bcond(Asm.EQ, excTarget());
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
		var usedFprSet = new Map<Int, Bool>();
		for (i in 0...fn.insts.length) {
			if (!fn.insts[i].dead && fn.insts[i].rep == SsaRep.F64) {
				var r = fn.loc[i];
				if (r >= 0 && CALLER_FPRS.indexOf(r) >= 0) usedFprSet.set(r, true);
			}
		}
		usedCallerFprs = [for (r in CALLER_FPRS) if (usedFprSet.exists(r)) r];
		#if (hxmc.arch == "arm64")
		var c = SsaLower.code(this);
		if (c == null) return Ptr.nil();
		emitLitPool();
		if (!patchLitRefs(a.finish(0, fn.p.name))) return Ptr.nil();
		var ptr = JitMem.emitRawBytes(a.b.b, a.b.len);
		SsaLower.installed(this, c, ptr, a.b.b, a.b.len, "arm64");
		return ptr;
		#else
		return Ptr.nil();
		#end
	}

	// Every instruction is lowered by SsaLower (NOP: nothing)
	function emitInst(ins:SsaInst) {
		#if (hxmc.arch == "arm64")
		SsaLower.emit(this, ins);
		#end
	}

	// What the block's end fuses with its last instruction (SsaLower.fuseTerm), uses counted for it
	var fusedBool = -1;
	var fusedGs = -1;
	var shapeInScratch = false;
	var boolUses:Array<Int>;

	// lhs instanceof ctor (INSTANCEOF_FAST): jumps to retF when false, to retT or falls through when true
	function emitInstanceof(ins:SsaInst, retT:Int, retF:Int) {
		var dl = deoptLabels[ins.deoptId];
		var loop = a.newLabel(), walk = a.newLabel(), notObj = a.newLabel(), chk = a.newLabel(), anyProto = a.newLabel();
		var lr = getGpr(ins.a, 0); // lhs (its own register, else x0)
		// x2 = the ctor's prototype, an object (else deopt: lazy prototype or TypeError)
		var cfn = constFnOf(ins.b);
		var cproto = cfn != (0 : I64) ? Mem.getI64(Val.asPtr(cfn), Val.FN_CTOR_PROTO) : (0 : I64);
		if (Val.isObj(cproto)) {
			// A constant function (kept alive by the code) whose prototype was this object when compiled:
			// one compare shows it still is, so it is an object.
			Gc.jitPinnedVals.push(cfn);
			ldrConst(16, Val.asPtr(cfn).toI64());
			ldr64(2, 16, Val.FN_CTOR_PROTO);
			ldrConst(16, cproto);
			a.cmpR(true, 2, 16);
			a.bcond(Asm.NE, anyProto);
			cold.push(() -> {
				a.bind(anyProto);
				checkTag(2, 4); a.bcond(Asm.NE, dl); // not an object -> deopt
				a.bLabel(chk);
			});
			a.bind(chk);
		} else {
			getGprIn(ins.b, 1); // ctor
			checkTag(1, 6); a.bcond(Asm.NE, dl); // !isFn(ctor) -> deopt (TypeError!)
			a.logicI(0, true, 16, 1, -1, 0xFFFF); // x16 = Fn*
			ldr64(2, 16, Val.FN_CTOR_PROTO); // x2 = targetProto
			checkTag(2, 4); a.bcond(Asm.NE, dl); // lazy ctorProto -> deopt
		}
		// x16 = v - TAG_OBJ: the pointer of an object, else some of the top 16 bits are set
		ldrConst(4, Val.TAG_OBJ());
		a.addSubR(2, true, 16, lr, 4);
		a.logicI(3, true, Asm.ZR, 16, 0, 0xFFFF0000); // tst x16, #0xFFFF << 48
		a.bcond(Asm.NE, notObj);
		ldr64(3, 16, Val.OBJ_PROTO);
		// x3 = a prototype of lhs: walk the chain while it holds objects
		a.bind(walk);
		a.cmpR(true, 3, 2); a.bcond(Asm.EQ, retT);
		var notObjLink = a.newLabel();
		a.bind(loop);
		a.addSubR(2, true, 16, 3, 4);
		a.logicI(3, true, Asm.ZR, 16, 0, 0xFFFF0000);
		a.bcond(Asm.NE, notObjLink);
		ldr64(3, 16, Val.OBJ_PROTO);
		a.cmpR(true, 3, 2); a.bcond(Asm.NE, loop);
		cold.push(() -> {
			// the chain ends at null; a function or array link takes the generic walk
			a.bind(notObjLink);
			ldrConst(16, Val.NULL());
			a.cmpR(true, 3, 16);
			a.bcond(Asm.EQ, retF);
			a.bLabel(dl);
		});
		cold.push(() -> {
			a.bind(notObj);
			var notArr = a.newLabel();
			checkTag(lr, 5); a.bcond(Asm.NE, notArr); // T_ARR (-5)
			a.logicI(0, true, 16, lr, -1, 0xFFFF);
			ldr64(3, 16, Val.ARR_PROTO);
			a.bLabel(walk);
			a.bind(notArr);
			checkTag(lr, 6); a.bcond(Asm.EQ, dl); // T_FN (-6) -> deopt; all primitives -> false!
			a.bLabel(retF);
		});
	}

}
