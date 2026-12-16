package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.SsaIr;
import helder.js.jit.SsaOpt;
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.a64.Asm;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 SSA -> ARM64 Machine Code Lowerer.
// Uses SsaRegAlloc over 12 GPRs (x23..x26 callee, x8..x15 caller) + 14 FPRs (d8..d15 callee, d2..d7 caller).
// Shared cold deopt stubs materialize live bytecode regs[] and resume via Vm.interpLoop (H_DEOPT).
@:hxmc.unsafe(gc)
class SsaA64 {
	static inline var R_REGS = 19;
	static inline var R_FN   = 20;
	static inline var R_GLOB = 21;
	static inline var R_HELP = 22;

	static var CALLEE_GPRS      = [23, 24, 25, 26, 27, 28];
	static var CALLEE_GPRS_LEAF = [23, 24, 25, 26, 27, 28, 21];
	static var CALLER_GPRS = [6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLEE_FPRS = [8, 9, 10, 11, 12, 13, 14, 15];
	static var CALLER_FPRS = [2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31];

	var fn:SsaFunc;
	var a:Asm;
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
				if (ins.op == SsaOp.LOAD_GLOB || ins.op == SsaOp.STORE_GLOB || ins.op == SsaOp.GUARD_GLOB_EPOCH || SsaOp.clobbersCallerRegsInst(ssa, ins)) {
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
		this.fn = fn;
		this.a = new Asm();
		this.cold = [];
	}

	function movI64(d:Int, v:I64) a.movI(true, d, v.toInt(), (v >>> 32).toInt());
	var wbObj0:Int = -1;
	var wbObj1:Int = -1;
	var lastSelectCondId:Int = -1;
	// The GUARD_CTOR_PROTO emitted last in this block, while only guards and constants have followed it
	// (nothing that could change a function's prototype): null otherwise
	var ctorProtoGuard:SsaInst = null;
	var knownCtorProto:I64 = 0; // for the ALLOC_CTOR_OBJ being emitted: its new.target's prototype, checked by that guard
	var epochMates:Map<Int, SsaInst> = null; // GUARD_GLOB_EPOCH -> the adjacent one it is emitted with
	var fastEntry:Bool = false;
	var fastEntryLabel:Int = -1;
	var usedCallerFprs:Array<Int>;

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
		if (valReg >= 0 && !isFreshYoung && valReg != 16 && valReg != 17 && objReg != 16 && objReg != 17) {
			// Hot path: 2 ins (not taken for ALL young=0 & already-rem=4 objects!).
			// Cold stub: filter non-pointers & non-young targets before calling H_WB_STUB!
			a.b.u32(0x385FD000 | ((objReg & 31) << 5) | 17); // ldurb w17, [objReg, #-3]
			a.tbz(17, 1, wbL, true); // tbnz w17, #1, wbL
			a.bind(wbDone);
			cold.push(() -> {
				a.bind(wbL);
				a.asrI(true, 16, valReg, 48);
				a.addSubI(0, true, 16, 16, 7);
				a.cmpI(true, 16, 4);
				a.bcond(Asm.HI, wbDone); // skip primitives (int/f64/bool/null/undef)
				a.logicI(0, true, 16, valReg, -1, 0xFFFF); // valPtr
				a.b.u32(0x385FD000 | (16 << 5) | 17); // ldurb w17, [valPtr, #-3]
				a.cbz(false, 17, wbDone, true); // cbnz -> skip OLD/REM targets!
				a.movR(true, 16, objReg);
				ldr64(17, R_HELP, JitA64.H_WB_STUB * 8);
				a.blr(17);
				a.bLabel(wbDone);
			});
			return;
		}
		a.b.u32(0x385FD000 | ((objReg & 31) << 5) | 17); // ldurb w17, [objReg, #-3]
		a.tbz(17, 1, wbL, true); // tbnz w17, #1, wbL
		a.bind(wbDone);
		cold.push(() -> {
			a.bind(wbL);
			if (objReg != 16) a.movR(true, 16, objReg);
			ldr64(17, R_HELP, JitA64.H_WB_STUB * 8);
			a.blr(17);
			a.bLabel(wbDone);
		});
		if (objId >= 0) { wbObj1 = wbObj0; wbObj0 = objId; }
	}

	function movPtr(d:Int, ptr:Ptr) movI64(d, ptr.toI64());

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

	// The function a CONST_VAL holds, else 0
	function constFnOf(id:Int):I64 {
		if (id < 0) return 0;
		var c = fn.insts[id];
		return c.op == SsaOp.CONST_VAL && Val.isFn(c.imm64) ? c.imm64 : (0 : I64);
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
	// Single-instruction ARM64 logical-immediate OR: ORR Xd, Xn, #0xFFFF000000000000 (N=1, immr=16, imms=15)
	inline function boxIntTag(xd:Int, xn:Int) a.b.u32(0xB2400000 | (1 << 22) | (16 << 16) | (15 << 10) | ((xn & 31) << 5) | (xd & 31));
	// 3-ins ARM64 T_OBJ tag check + untag: EOR dst, s, #0xFFFC000000000000; TST dst, #0xFFFF000000000000; B.NE deopt
	function checkUntagObj(d:Int, s:Int, deopt:Int) {
		var dst = (d == s) ? 16 : d;
		a.b.u32(0xD2400000 | (1 << 22) | (14 << 16) | (13 << 10) | ((s & 31) << 5) | (dst & 31));
		a.b.u32(0xF240001F | (1 << 22) | (16 << 16) | (15 << 10) | ((dst & 31) << 5));
		a.bcond(Asm.NE, deopt);
		if (dst != d) a.movR(true, d, dst);
	}
	function lowMaskBits(v:Int):Int {
		if (v <= 0 || (v & (v + 1)) != 0) return 0;
		var n = 0;
		var t = v;
		while (t != 0) { n++; t = t >>> 1; }
		return n <= 31 ? n : 0;
	}
	function cmpTint(r:Int) {
		var sc = r == 17 ? 16 : 17;
		a.movI(true, sc, 0, 0xFFFF0000);
		a.cmpR(true, r, sc);
	}
	// A VAL that always holds an int: BOX_I32, or an int constant
	function isBoxedInt(id:Int):Bool {
		var x = fn.insts[id];
		return x.op == SsaOp.BOX_I32 || (x.op == SsaOp.CONST_VAL && (x.imm64 >>> 48).toInt() == 0xFFFF);
	}

	function cmpTmin(r:Int) {
		var sc = r == 17 ? 16 : 17;
		a.movI(true, sc, 0, 0xFFF90000);
		a.cmpR(true, r, sc);
	}

	// Boxed value in s -> its i32 in d, as UNBOX_I32 does: ints inline, integral doubles (not -0) in
	// cold code that branches back to `got`, anything else to `deopt`. Falls through on the int path.
	// s must not be x16/x17.
	function unboxI32(s:Int, d:Int, deopt:Int, got:Int) {
		var tryDbl = a.newLabel();
		cmpTint(s);
		a.bcond(Asm.LO, tryDbl);
		a.movR(false, d, s);
		cold.push(() -> {
			a.bind(tryDbl);
			cmpTmin(s);
			a.bcond(Asm.HS, deopt);
			a.fmovFromGpr(0, s);
			a.fcvtzs(false, 16, 0);
			a.scvtf(false, 1, 16);
			a.fcmp(0, 1);
			a.bcond(Asm.NE, deopt);
			var ok = a.newLabel();
			a.cbz(false, 16, ok, true);
			a.tbz(s, 63, deopt, true);
			a.bind(ok);
			a.movR(false, d, 16);
			a.bLabel(got);
		});
	}

	// Boxed value in s -> ToInt32 in d, as TO_I32_TRUNC does: ints inline, doubles in cold code that
	// branches back to `got` (below 2^52 unless FJCVTZS converts any), anything else to `deopt`.
	// s must not be x16/x17.
	function truncI32(s:Int, d:Int, deopt:Int, got:Int) {
		var notInt = a.newLabel();
		cmpTint(s);
		a.bcond(Asm.LO, notInt);
		if (d != s) a.movR(false, d, s);
		cold.push(() -> {
			a.bind(notInt);
			cmpTmin(s);
			a.bcond(Asm.HS, deopt);
			#if (helder.os == "macos")
			a.fmovFromGpr(Asm.D0, s);
			fjcvtzs(d, Asm.D0);
			#else
			a.lsrI(true, 16, s, 52);
			a.movI(false, 17, 0x7FF, 0);
			a.logicR(0, false, 16, 16, 17);
			a.cmpI(false, 16, 1075);
			a.bcond(Asm.HS, deopt);
			a.fmovFromGpr(Asm.D0, s);
			a.fcvtzs(true, d, Asm.D0);
			#end
			a.bLabel(got);
		});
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

	function ldr64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(true, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, 16, off, 0);
				a.ldstR(true, 8, false, true, rt, rn, 16, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, 16, rn, pos);
				else { a.movI(true, 16, pos, 0); a.addSubR(2, true, 16, rn, 16); }
				a.ldst(true, 8, false, true, rt, 16, 0);
			}
		}
	}

	function str64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(false, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, 16, off, 0);
				a.ldstR(false, 8, false, true, rt, rn, 16, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, 16, rn, pos);
				else { a.movI(true, 16, pos, 0); a.addSubR(2, true, 16, rn, 16); }
				a.ldst(false, 8, false, true, rt, 16, 0);
			}
		}
	}

	function ldrD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			ldrD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, 16, off, 0);
			a.addSubR(0, true, 16, rn, 16);
			ldrD(dt, 16, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, 16, rn, pos);
			else { a.movI(true, 16, pos, 0); a.addSubR(2, true, 16, rn, 16); }
			ldrD(dt, 16, 0);
		}
	}

	function strD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			strD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, 16, off, 0);
			a.addSubR(0, true, 16, rn, 16);
			strD(dt, 16, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, 16, rn, pos);
			else { a.movI(true, 16, pos, 0); a.addSubR(2, true, 16, rn, 16); }
			strD(dt, 16, 0);
		}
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

	function checkTag(r:Int, negTag:Int) {
		a.asrI(true, 16, r, 48);
		a.cmnI(true, 16, negTag);
	}

	function callHelper(hid:Int) {
		ldr64(16, R_HELP, hid * 8);
		a.blr(16);
	}

	// x16 = a Str*, w17 = its STR_FLAGS: continues with x16 a flat Latin-1 string (for a rope, its flat copy, made
	// by the H_STR_FLAT stub the first time), else (UTF-16) jumps to dl. Clobbers x17 and x30.
	function emitStrLatin1(dl:Int) {
		var ropeL = a.newLabel(), back = a.newLabel();
		a.tbz(17, 4, ropeL, true); // STR_FLAG_ROPE
		a.tbz(17, 1, dl, true); // STR_FLAG_UTF16 -> deopt
		a.bind(back);
		cold.push(() -> {
			var flatL = a.newLabel();
			a.bind(ropeL);
			a.tbz(17, 1, dl, true);
			ldr64(17, 16, Val.STR_ROPE_R);
			a.cbz(true, 17, flatL);
			ldr64(17, R_HELP, JitA64.H_STR_FLAT * 8);
			a.blr(17);
			a.bLabel(back);
			a.bind(flatL);
			ldr64(16, 16, Val.STR_ROPE_L);
			a.bLabel(back);
		});
	}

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

	// Emit cycle-safe parallel copies for edge (fromBlk -> toBlk)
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
					if (d >= 0 && s >= 0) fmovD(d, s);
					else if (d >= 0) ldrD64(d, 29, spillOff(s));
					else if (s >= 0) strD64(s, 29, spillOff(d));
					else { ldrD64(0, 29, spillOff(s)); strD64(0, 29, spillOff(d)); }
				} else {
					if (d >= 0 && s >= 0) a.movR(true, d, s);
					else if (d >= 0) ldr64(d, 29, spillOff(s));
					else if (s >= 0) str64(s, 29, spillOff(d));
					else { ldr64(0, 29, spillOff(s)); str64(0, 29, spillOff(d)); }
				}
			}
			var tmpReg = isFpr ? 1 : 17;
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
					// Break cycle via tmpReg (x17 or d1)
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
				if (rm.dst >= 0) emitRematFpr(rm.dst, rm.valId);
				else { emitRematFpr(0, rm.valId); strD64(0, 29, spillOff(rm.dst)); }
			} else {
				if (rm.dst >= 0) emitRematGpr(rm.dst, rm.valId);
				else { emitRematGpr(0, rm.valId); str64(0, 29, spillOff(rm.dst)); }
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
		// (an OSR body has no call entry: its PARAMs read every live register from regs)
		fastEntry = p.argCount <= 4 && !p.virtualArgs && fn.osrPc < 0;
		fastEntryLabel = a.newLabel();
		var usedFprSet = new Map<Int, Bool>();
		for (i in 0...fn.insts.length) {
			if (!fn.insts[i].dead && fn.insts[i].rep == SsaRep.F64) {
				var r = fn.loc[i];
				if (r >= 0 && CALLER_FPRS.indexOf(r) >= 0) usedFprSet.set(r, true);
			}
		}
		usedCallerFprs = [for (r in CALLER_FPRS) if (usedFprSet.exists(r)) r];

		// Standard entry (FM_ENTRY): load this + arg0..argCount-1 from regs[] into x2..x6, then fall through to fastEntry!
		if (fastEntry) {
			ldr64(2, 0, p.thisReg * 8);
			for (i in 0...p.argCount) ldr64(3 + i, 0, i * 8);
			a.bind(fastEntryLabel);
		}

		// ---- Prologue ----
		// Save only x29, x30, x19, x20 (32B) + actually used callee GPR pairs (x23/24, x25/26, x27/28, x21/22) + used callee FPRs!
		// VM-constant regs (x21=R_GLOB, x22=R_HELP) are pinned by JitA64.entryTramp; x21 is only allocated on call-free, glob-free leaf fns.
		var save2324 = fn.usedCalleeGprs.indexOf(23) >= 0 || fn.usedCalleeGprs.indexOf(24) >= 0;
		var save2526 = fn.usedCalleeGprs.indexOf(25) >= 0 || fn.usedCalleeGprs.indexOf(26) >= 0;
		var save2728 = fn.usedCalleeGprs.indexOf(27) >= 0 || fn.usedCalleeGprs.indexOf(28) >= 0;
		var save2122 = fn.usedCalleeGprs.indexOf(21) >= 0;
		var gprSaveBytes = 32 + (save2324 ? 16 : 0) + (save2526 ? 16 : 0) + (save2728 ? 16 : 0) + (save2122 ? 16 : 0);
		var nFprSave = fn.usedCalleeFprs.length;
		var fprBytes = ((nFprSave * 8) + 15) & ~15;
		var frameSz = gprSaveBytes + fprBytes;
		var spillBytes = (fn.spillCount * 8 + 15) & ~15;
		a.pair(false, 29, 30, Asm.SP, -frameSz, 1);
		a.movSp(29, Asm.SP);
		a.pair(false, 19, 20, Asm.SP, 16, 0);
		var gOff = 32;
		if (save2324) { a.pair(false, 23, 24, Asm.SP, gOff, 0); gOff += 16; }
		if (save2526) { a.pair(false, 25, 26, Asm.SP, gOff, 0); gOff += 16; }
		if (save2728) { a.pair(false, 27, 28, Asm.SP, gOff, 0); gOff += 16; }
		if (save2122) { a.pair(false, 21, 22, Asm.SP, gOff, 0); gOff += 16; }
		for (i in 0...nFprSave) strD(fn.usedCalleeFprs[i], Asm.SP, gprSaveBytes + i * 8);
		subSp(spillBytes);

		a.movR(true, R_REGS, 0);
		a.movR(true, R_FN, 1);

		// Native stack overflow guard (skip on leaf functions that cannot recurse!)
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
			a.movSp(16, Asm.SP);
			ldr64(17, R_HELP, JitA64.H_CONST_REG_LIMIT * 8);
			a.cmpR(true, 16, 17);
			a.bcond(Asm.LO, ovfL);
			cold.push(() -> {
				a.bind(ovfL);
				callHelper(JitA64.H_STACK_OVF);
				a.bLabel(excLabel);
			});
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
			var skipArg3Id = -1;
			if (ri == 0 && fastEntry && p.argCount >= 4) {
				// Emit PARAM(3) first while arg3 is still intact in x6 (before any earlier PARAM can write x6).
				for (ins in b.insts) {
					if (!ins.dead && ins.op == SsaOp.PARAM && ins.imm == 3) {
						emitInst(ins);
						skipArg3Id = ins.id;
						break;
					}
				}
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
				if (ins.id == fusedGsId || ins.id == fusedBool || ins.id == skipArg3Id) continue;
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
						if ((cs & 0x80) != 0) strD(r, 29, off) else str64(r, 29, off);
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
						if ((cs & 0x80) != 0) ldrD(r, 29, off) else ldr64(r, 29, off);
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
			movI64(0, Val.EXC());
			a.bLabel(epiLabel);
		});

		// ---- Epilogue ----
		a.bind(epiLabel);
		if (spillBytes > 0) a.movSp(Asm.SP, 29);
		for (i in 0...nFprSave) ldrD(fn.usedCalleeFprs[i], Asm.SP, gprSaveBytes + i * 8);
		var rOff = 32;
		if (save2324) { a.pair(true, 23, 24, Asm.SP, rOff, 0); rOff += 16; }
		if (save2526) { a.pair(true, 25, 26, Asm.SP, rOff, 0); rOff += 16; }
		if (save2728) { a.pair(true, 27, 28, Asm.SP, rOff, 0); rOff += 16; }
		if (save2122) { a.pair(true, 21, 22, Asm.SP, rOff, 0); rOff += 16; }
		a.pair(true, 19, 20, Asm.SP, 16, 0);
		a.pair(true, 29, 30, Asm.SP, frameSz, 2);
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
					if ((cs & 0x80) != 0) ldrD(r, 29, off) else ldr64(r, 29, off);
				}
			}
			a.bLabel(deoptLabels[ins.excDeopt]);
		}

		// ---- Shared cold deopt stubs (materialize live regs[] -> H_DEOPT / H_DEOPT_INLINE -> epiLabel!) ----
		function storeDeoptVal(vid:Int, baseReg:Int, byteOff:Int) {
			var ins = fn.insts[vid];
			switch ins.op {
				case SsaOp.CONST_I32:
					movI64(0, Val.ofInt(ins.imm));
					str64(0, baseReg, byteOff);
					return;
				case SsaOp.CONST_F64 | SsaOp.CONST_VAL:
					movI64(0, ins.imm64);
					str64(0, baseReg, byteOff);
					return;
				case _:
			}
			var rep = ins.rep;
			if (rep == SsaRep.F64) {
				var fd = getFpr(vid, 0);
				var notNan = a.newLabel(), doneF = a.newLabel();
				a.fcmp(fd, fd);
				a.bcond(Asm.VC, notNan);
				movI64(0, Val.CANON_NAN());
				str64(0, baseReg, byteOff);
				a.bLabel(doneF);
				a.bind(notNan);
				strD64(fd, baseReg, byteOff);
				a.bind(doneF);
			} else if (rep == SsaRep.I32) {
				var gr = getGpr(vid, 0);
				a.movR(false, 0, gr);
				boxIntTag(0, 0);
				str64(0, baseReg, byteOff);
			} else if (rep == SsaRep.BOOL) {
				var gr = getGpr(vid, 0);
				a.cmpI(false, gr, 0);
				movI64(1, Val.TRUE());
				movI64(2, Val.FALSE());
				a.csel(true, 0, 1, 2, Asm.NE);
				str64(0, baseReg, byteOff);
			} else {
				var gr = getGpr(vid, 0);
				str64(gr, baseReg, byteOff);
			}
		}

		// Helper: materialize any virtual objects on `dList` (grouping by `matId` to preserve exact JS object identity!)
		function emitVirtObjsMat(dList:Array<SsaDeopt>, dstBases:Array<Int>, dstBaseOffs:Array<Int>, baseStackOff:Int) {
			// Group all occurrences by matId so each unique virtual object is allocated ONCE and stored into all its slots!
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
			subSp(matBytes);
			// Pass 1: store ALL non-nested virtObj inputs (ntVal + fieldVals) into [SP, ...] BEFORE any H_MAT_OBJ call!
			var curSlot = 0;
			var voOffs:Array<Int> = [];
			for (gi in 0...groups.length) {
				var g = groups[gi];
				var vo = g.vo;
				voOffs.push(curSlot);
				if (vo.isCtor && vo.ntValId >= 0) storeDeoptVal(vo.ntValId, Asm.SP, curSlot * 8)
				else str64(Asm.ZR, Asm.SP, curSlot * 8);
				curSlot++;
				for (fi in 0...vo.fieldVals.length) {
					var fv = vo.fieldVals[fi];
					if (fv >= 0) {
						storeDeoptVal(fv, Asm.SP, curSlot * 8);
					} else if (fv <= -10) {
						var innerMatId = -fv - 10;
						if (gIdx.exists(innerMatId)) {
							groups[gIdx.get(innerMatId)].targets.push({base: -1, off: 0, vreg: -1, slot: curSlot});
						}
					}
					curSlot++;
				}
			}
			// Pass 2: call H_MAT_OBJ ONCE per unique matId (inner before outer) and write result to every aliased target slot!
			for (gi in 0...groups.length) {
				var g = groups[gi];
				var vo = g.vo;
				var off = voOffs[gi];
				ldr64(0, Asm.SP, off * 8);
				a.movI(false, 1, vo.isCtor ? 1 : 0, 0);
				movI64(2, vo.shapePtr);
				movI64(3, (vo.shapeId : I64));
				a.addSubI(0, true, 4, Asm.SP, (off + 1) * 8);
				a.movI(false, 5, vo.fieldVals.length, 0);
				callHelper(JitA64.H_MAT_OBJ);
				for (t in g.targets) {
					if (t.base == -1) {
						str64(0, Asm.SP, t.slot * 8);
					} else {
						var targetByteOff = t.base == R_REGS ? t.vreg * 8 : (matBytes + t.off + t.slot * 8);
						str64(0, t.base, targetByteOff);
					}
				}
			}
			addSp(matBytes);
		}

		var fillLocalsLabel = -1;
		for (d in fn.deopts) {
			if (!d.used) continue;
			a.bind(deoptLabels[d.id]);
			if (fastEntry) {
				var hasR = a.newLabel();
				a.cbz(true, R_REGS, hasR, true); // cbnz R_REGS, hasR
				subSp((p.numRegs * 8 + 15) & ~15);
				a.movSp(R_REGS, Asm.SP);
				if (p.localCount > 0) {
					if (fillLocalsLabel < 0) fillLocalsLabel = a.newLabel();
					a.bl(fillLocalsLabel); // shared below (x30 is restored by the epilogue)
				}
				a.bind(hasR);
			}
			if (d.parentDeoptId < 0) {
				for (i in 0...d.vregs.length) {
					if (d.vals[i] >= 0) storeDeoptVal(d.vals[i], R_REGS, d.vregs[i] * 8);
				}
				if (d.virtObjs != null) emitVirtObjsMat([d], [R_REGS], [0], 0);
				a.movR(true, 0, R_REGS);
				a.movR(true, 1, R_FN);
				a.movI(false, 2, d.pc, 0);
				a.movI(false, 3, d.catchReg >= 0 ? p.id | ((fn.osrPc + 1) << 20) : p.id, 0);
				callHelper(d.catchReg >= 0 ? JitA64.H_DEOPT_CATCH : JitA64.H_DEOPT);
				if (fastEntry) a.movSp(Asm.SP, 29);
				if (d.catchReg >= 0 && fn.osrPc >= 0) {
					// (back at this body's loop header: every live register is in regs again)
					movI64(16, helder.js.Vm.REENTER());
					a.cmpR(true, 0, 16);
					a.bcond(Asm.EQ, blkLabels[0]);
				}
				a.bLabel(epiLabel);
			} else {
				// Collect chain [innermost .. outermost inlined] + root
				var inl:Array<SsaDeopt> = [];
				var cur = d;
				while (cur.parentDeoptId >= 0) {
					inl.push(cur);
					cur = fn.deopts[cur.parentDeoptId];
				}
				var rootD = cur;
				// 1. Materialize root frame non-virtual vals directly into R_REGS
				for (i in 0...rootD.vregs.length) {
					if (rootD.vals[i] >= 0) storeDeoptVal(rootD.vals[i], R_REGS, rootD.vregs[i] * 8);
				}
				// 2. Compute flat stack buffer layout for inlined frames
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
				if (bufBytes > 0) subSp(bufBytes);
				var anyVirt = rootD.virtObjs != null;
				for (fi in 0...inl.length) {
					var f = inl[fi];
					var fd = descs[fi];
					if (f.virtObjs != null) anyVirt = true;
					for (j in 0...f.vals.length) {
						if (f.vals[j] >= 0) storeDeoptVal(f.vals[j], Asm.SP, (fd.valsOff + j) * 8);
					}
					storeDeoptVal(f.fnValId, Asm.SP, fd.fnOff * 8);
					if (f.isCtor && f.ctorThisValId >= 0) storeDeoptVal(f.ctorThisValId, Asm.SP, fd.thisOff * 8);
				}
				if (anyVirt) {
					var dList:Array<SsaDeopt> = [rootD];
					var dBases:Array<Int> = [R_REGS];
					var dOffs:Array<Int> = [0];
					for (fi in 0...inl.length) {
						dList.push(inl[fi]);
						dBases.push(Asm.SP);
						dOffs.push(descs[fi].valsOff * 8);
					}
					emitVirtObjsMat(dList, dBases, dOffs, bufBytes);
				}
				a.movR(true, 0, R_REGS);
				a.movR(true, 1, R_FN);
				a.movSp(2, Asm.SP);
				movI64(3, (chainId : I64));
				callHelper(JitA64.H_DEOPT_INLINE);
				if (bufBytes > 0) addSp(bufBytes);
				if (fastEntry) a.movSp(Asm.SP, 29);
				a.bLabel(epiLabel);
			}
		}

		if (fillLocalsLabel >= 0) {
			// the locals of a register file made in a deopt stub (R_REGS) undefined
			a.bind(fillLocalsLabel);
			movI64(16, Val.UNDEF());
			for (li in 0...p.localCount) str64(16, R_REGS, li * 8);
			a.ret();
		}

		emitLitPool();
		if (!patchLitRefs(a.finish(0, p.name))) return Ptr.nil();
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
			SsaBuilder.dumpOptCode(p, "T2", "arm64", ptr, a.b.b, a.b.len, fn.spillCount, fastOff, blkOffs);
			SsaBuilder.recordJitMap(p, "T2", ptr, a.b.len);
		}
		return ptr;
	}

	function emitInst(ins:SsaInst) {
		var p = fn.p;
		switch ins.op {
			case SsaOp.NOP:

			case SsaOp.PARAM:
				var d = dstGpr(ins.id, 0);
				if (fastEntry) {
					if (ins.imm == p.thisReg) a.movR(true, d, 2);
					else if (ins.imm >= 0 && ins.imm < p.argCount) a.movR(true, d, 3 + ins.imm);
					else movI64(d, Val.UNDEF());
				} else {
					ldr64(d, R_REGS, ins.imm * 8);
				}
				putGpr(ins.id, d);

			case SsaOp.CONST_I32:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				var d = dstGpr(ins.id, 0);
				a.movI(false, d, ins.imm, 0);
				putGpr(ins.id, d);

			case SsaOp.CONST_F64:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				var fd = dstFpr(ins.id, 0);
				movI64(16, ins.imm64);
				a.fmovFromGpr(fd, 16);
				putFpr(ins.id, fd);

			case SsaOp.CONST_VAL:
				if (fn.loc[ins.id] == SsaRegAlloc.LOC_REMAT) return;
				var d = dstGpr(ins.id, 0);
				movI64(d, ins.imm64);
				putGpr(ins.id, d);

			case SsaOp.UNBOX_I32:
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				if (ins.imm2 == 1) {
					a.movR(false, d, s); // an int by its field's type (SsaOpt: Heap.fieldTypes)
				} else {
					var got = a.newLabel();
					unboxI32(s, d, deoptLabels[ins.deoptId], got);
					a.bind(got);
				}
				putGpr(ins.id, d);

			case SsaOp.UNBOX_F64:
				var s = getGpr(ins.a, 0);
				var fd = dstFpr(ins.id, 0);
				var isInt = a.newLabel(), got = a.newLabel();
				cmpTmin(s);
				a.bcond(Asm.HS, isInt);
				a.fmovFromGpr(fd, s);
				a.bind(got);
				putFpr(ins.id, fd);
				cold.push(() -> {
					a.bind(isInt);
					cmpTint(s);
					a.bcond(Asm.LO, deoptLabels[ins.deoptId]);
					a.scvtf(false, fd, s);
					a.bLabel(got);
				});

			case SsaOp.BOX_I32:
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.movR(false, 16, s);
				boxIntTag(d, 16);
				putGpr(ins.id, d);

			case SsaOp.BOX_F64:
				var fs = getFpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.fmovToGpr(d, fs);
				putGpr(ins.id, d);

			case SsaOp.BOX_BOOL:
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.cmpI(false, s, 0);
				movI64(16, Val.TRUE());
				movI64(17, Val.FALSE());
				a.csel(true, d, 16, 17, Asm.NE);
				putGpr(ins.id, d);

			case SsaOp.I32_TO_F64:
				var s = getGpr(ins.a, 0);
				var fd = dstFpr(ins.id, 0);
				a.scvtf(false, fd, s);
				putFpr(ins.id, fd);

			case SsaOp.GUARD_OBJ_SHAPE:
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				if (ins.imm2 == 1) {
					a.logicI(0, true, d, s, -1, 0xFFFF); // proven fresh-object shape: untag-only!
				} else {
					var deopt = deoptLabels[ins.deoptId];
					checkUntagObj(d, s, deopt);
					a.ldst(true, 4, false, false, 17, d, Val.OBJ_SHAPE_ID);
					if (ins.imm < 4096) a.cmpI(false, 17, ins.imm);
					else { a.movI(false, 16, ins.imm, 0); a.cmpR(false, 17, 16); }
					a.bcond(Asm.NE, deopt);
				}
				putGpr(ins.id, d);

			case SsaOp.SELECT:
				var rt = getGpr(ins.b, 16);
				var rf = getGpr(ins.c, 17);
				var d = dstGpr(ins.id, 0);
				if (lastSelectCondId != ins.a) {
					var rc = getGpr(ins.a, 0);
					a.cmpI(false, rc, 0);
					lastSelectCondId = ins.a;
				}
				a.csel(ins.rep != SsaRep.I32 && ins.rep != SsaRep.BOOL, d, rt, rf, Asm.NE);
				putGpr(ins.id, d);

			case SsaOp.GUARD_SLOT:
				// as in SsaX64: the shape id against the PropIC's way 0, a miss asks hGuardSlot
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				var miss = a.newLabel(), back = a.newLabel();
				checkUntagObj(d, s, deopt);
				a.ldst(true, 4, false, false, 17, d, Val.OBJ_SHAPE_ID);
				movI64(16, ins.imm64);
				a.ldst(true, 4, false, false, 16, 16, Val.PIC_WAYS);
				if (ins.imm2 != 0) a.logicI(0, false, 16, 16, ~Val.Heap.FT_WAY_BIT, 0);
				a.cmpR(false, 17, 16);
				a.bcond(Asm.NE, miss);
				a.bind(back);
				putGpr(ins.id, d);
				var slotMode = ins.imm | (ins.imm2 << 24), icAddr = ins.imm64;
				cold.push(() -> {
					a.bind(miss);
					a.addSubI(2, true, Asm.SP, Asm.SP, 16);
					a.ldst(false, 8, false, true, d, Asm.SP, 0); // (d may be x0, which the call clobbers)
					a.movR(true, 0, d);
					movI64(1, icAddr);
					movI64(2, (slotMode : I64));
					callHelperPreserveCaller(JitA64.H_GUARD_SLOT);
					a.movR(true, 17, 0);
					a.ldst(true, 8, false, true, d, Asm.SP, 0);
					a.addSubI(0, true, Asm.SP, Asm.SP, 16);
					a.cbz(false, 17, deopt);
					a.bLabel(back);
				});

			case SsaOp.GUARD_OBJ_SHAPES:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				var d = dstGpr(ins.id, 0);
				checkUntagObj(d, s, deopt);
				a.ldst(true, 4, false, false, 17, d, Val.OBJ_SHAPE_ID);
				var ok = a.newLabel();
				var last = ins.sids.length - 1;
				for (i in 0...ins.sids.length) {
					var sid = ins.sids[i];
					if (sid < 4096) a.cmpI(false, 17, sid);
					else { a.movI(false, 16, sid, 0); a.cmpR(false, 17, 16); }
					if (i < last) a.bcond(Asm.EQ, ok);
					else a.bcond(Asm.NE, deopt);
				}
				a.bind(ok);
				putGpr(ins.id, d);

			case SsaOp.GUARD_ARR:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 5); // T_ARR (-5)
				a.bcond(Asm.NE, deopt);
				var d = dstGpr(ins.id, 0);
				a.logicI(0, true, d, s, -1, 0xFFFF); // Arr*
				if (ins.imm >= 0) {
					a.ldst(true, 4, false, false, 17, d, Val.ARR_KIND);
					a.cmpI(false, 17, ins.imm);
					a.bcond(Asm.NE, deopt);
				} else if (ins.imm <= -2) {
					var mask = -(ins.imm + 2);
					a.ldst(true, 4, false, false, 17, d, Val.ARR_KIND);
					var ok = a.newLabel();
					for (k in 0...8) {
						if ((mask & (1 << k)) != 0) {
							a.cmpI(false, 17, k);
							a.bcond(Asm.EQ, ok);
						}
					}
					a.bLabel(deopt);
					a.bind(ok);
				}
				putGpr(ins.id, d);

			case SsaOp.GUARD_FN_PID:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 6); // T_FN (-6)
				a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF); // Fn*
				a.ldst(true, 4, false, false, 17, 16, Val.FN_PROTO_ID);
				if (ins.imm >= 0 && ins.imm < 4096) a.cmpI(false, 17, ins.imm);
				else { movI64(16, (ins.imm : I64)); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, deopt);

			case SsaOp.GUARD_CTOR_PROTO:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 6); a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF); // Fn*
				ldr64(17, 16, Val.FN_CTOR_PROTO);
				Gc.jitPinnedVals.push(ins.imm64);
				ldrConst(16, ins.imm64);
				a.cmpR(true, 17, 16);
				a.bcond(Asm.NE, deopt);

			case SsaOp.GUARD_CTOR_SHAPE:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 6); a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF); // ntFn*
				ldr64(1, 16, Val.FN_CTOR_PROTO);
				checkTag(1, 4); a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, 1, -1, 0xFFFF); // protoObj*
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
				a.cbz(false, 17, deopt, true); // sid != 0 -> deopt
				ldr64(16, 16, Val.OBJ_OVERFLOW); // rootShape*
				a.cbz(true, 16, deopt);
				a.ldst(true, 4, false, false, 17, 16, Val.SH_ID);
				if (ins.imm >= 0 && ins.imm < 4096) a.cmpI(false, 17, ins.imm);
				else { movI64(16, (ins.imm : I64)); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, deopt);

			case SsaOp.TO_I32_TRUNC:
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var got = a.newLabel();
				truncI32(s, d, deoptLabels[ins.deoptId], got);
				a.bind(got);
				putGpr(ins.id, d);

			case SsaOp.F64_TO_I32_TRUNC:
				var fx = getFpr(ins.a, Asm.D0);
				var d = dstGpr(ins.id, 0);
				#if (helder.os == "macos")
				fjcvtzs(d, fx);
				#else
				var deopt = deoptLabels[ins.deoptId];
				a.fmovToGpr(16, fx);
				a.lsrI(true, 16, 16, 52);
				a.movI(false, 17, 0x7FF, 0);
				a.logicR(0, false, 16, 16, 17);
				a.cmpI(false, 16, 1075);
				a.bcond(Asm.HS, deopt);
				a.fcvtzs(true, d, fx);
				#end
				putGpr(ins.id, d);

			case SsaOp.F64_TO_I32_EXACT:
				var fx = getFpr(ins.a, Asm.D0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				#if (helder.os == "macos")
				fjcvtzs(d, fx);
				a.bcond(Asm.NE, deopt);
				#else
				a.fcvtzs(false, d, fx);
				a.scvtf(false, 1, d);
				a.fcmp(fx, 1);
				a.bcond(Asm.NE, deopt);
				#end
				putGpr(ins.id, d);

			case SsaOp.GUARD_STR:
				var s = getGpr(ins.a, 0);
				checkTag(s, 3); // T_STR (-3)
				a.bcond(Asm.NE, deoptLabels[ins.deoptId]);

			case SsaOp.GUARD_ARR_PLAIN:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 5); // T_ARR (-5)
				a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_FLAGS);
				a.cbz(false, 17, deopt, true); // cbnz -> deopt

			case SsaOp.GUARD_PROTO_OBJ:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkUntagObj(16, s, deopt);
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
				a.cbz(false, 17, deopt, true); // sid != 0 -> deopt
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_CAP);
				a.tbz(17, 30, deopt, false); // (OBJ_CAP & 0x40000000) == 0 -> deopt
				ldr64(16, 16, Val.OBJ_OVERFLOW);
				a.cbz(true, 16, deopt);
				a.ldst(true, 4, false, false, 17, 16, Val.SH_ID);
				if (ins.imm < 4096) a.cmpI(false, 17, ins.imm);
				else { a.movI(false, 16, ins.imm, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, deopt);

			case SsaOp.GUARD_FN_PLAIN:
				var s = getGpr(ins.a, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(s, 6); // T_FN (-6)
				a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF);
				ldr64(17, 16, Val.FN_PROPS);
				if (ins.imm == 0) {
					a.cbz(true, 17, deopt, true); // FN_PROPS != 0 -> deopt
				} else {
					a.cbz(true, 17, deopt); // FN_PROPS == 0 -> deopt
					a.ldst(true, 4, false, false, 17, 17, Val.OBJ_SHAPE_ID);
					if (ins.imm < 4096) a.cmpI(false, 17, ins.imm);
					else { a.movI(false, 1, ins.imm, 0); a.cmpR(false, 17, 1); }
					a.bcond(Asm.NE, deopt);
				}
				ldr64(17, 16, Val.FN_PROTO);
				movI64(16, Val.NULL());
				a.cmpR(true, 17, 16);
				a.bcond(Asm.NE, deopt);

			case SsaOp.GUARD_EPOCH:
				var deopt = deoptLabels[ins.deoptId];
				ldr64(16, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
				a.ldst(true, 4, false, false, 17, 16, 0);
				if (ins.imm < 4096) a.cmpI(false, 17, ins.imm);
				else { a.movI(false, 16, ins.imm, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, deopt);

			case SsaOp.GUARD_FN_PROPS_SHAPE:
				var r = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(r, 6); a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, r, -1, 0xFFFF);
				ldr64(16, 16, Val.FN_PROPS);
				a.cbz(true, 16, deopt);
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
				if (ins.imm >= 0 && ins.imm < 4096) a.cmpI(false, 17, ins.imm);
				else { a.movI(false, 1, ins.imm, 0); a.cmpR(false, 17, 1); }
				a.bcond(Asm.NE, deopt);
				a.movR(true, d, 16);
				putGpr(ins.id, d);

			case SsaOp.LOAD_FN_PROTO:
				var r = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				checkTag(r, 6); a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, r, -1, 0xFFFF);
				ldr64(16, 16, Val.FN_CTOR_PROTO);
				a.cbz(true, 16, deopt);
				movI64(17, Val.NULL());
				a.cmpR(true, 16, 17); a.bcond(Asm.EQ, deopt);
				a.movR(true, d, 16);
				putGpr(ins.id, d);

			case SsaOp.GUARD_BOUNDS:
				var ri = getGpr(ins.a, 0);
				var rl = getGpr(ins.b, 1);
				if (ins.imm == 1 && ins.c >= 0) {
					var chk = a.newLabel(), ok = a.newLabel(), grow = a.newLabel();
					a.cmpR(false, ri, rl);
					a.bcond(Asm.HS, chk);
					a.bind(ok);
					var dl = deoptLabels[ins.deoptId];
					var cId = ins.c;
					cold.push(() -> {
						a.bind(chk);
						a.bcond(Asm.NE, dl);
						var raPtr = getGpr(cId, 2);
						a.ldst(true, 4, false, false, 16, raPtr, Val.ARR_CAP);
						a.cmpR(false, rl, 16);
						a.bcond(Asm.HS, grow);
						a.addSubI(0, false, 16, rl, 1);
						a.ldst(false, 4, false, false, 16, raPtr, Val.ARR_LEN);
						a.bLabel(ok);
						a.bind(grow);
						a.movR(true, 0, raPtr);
						a.addSubI(0, false, 1, rl, 1);
						callHelperPreserveCaller(JitA64.H_ARR_GROW);
						a.bLabel(ok);
					});
				} else {
					a.cmpR(false, ri, rl);
					a.bcond(Asm.HS, deoptLabels[ins.deoptId]);
				}

			case SsaOp.GUARD_RANGE:
				// args = [init, bound, baseInit, len], imm = minOff, imm2 = maxOff, imm64 = isIncl(1/0)
				var deopt = deoptLabels[ins.deoptId];
				var skipRange = a.newLabel();
				var rInit = getGpr(ins.args[0], 0);
				var rBound = getGpr(ins.args[1], 1);
				a.sxtw(16, rBound);
				a.sxtw(17, rInit);
				a.addSubR(3, true, 16, 16, 17); // x16 = sxtw(bound) - sxtw(init)
				if (ins.imm64 == (0 : I64)) a.addSubI(3, true, 16, 16, 1); // x16 = trip (exclusive)
				a.bcond(Asm.LT, skipRange); // 0-trip loop never enters body -> never deopt
				var rBase = getGpr(ins.args[2], 2);
				var rLen = getGpr(ins.args[3], 3);
				a.sxtw(17, rBase); // x17 = sxtw(baseInit)
				// Check lo = x17 + minOff >= 0
				if (ins.imm == 0) {
					a.tbz(17, 63, deopt, true); // tbnz x17, #63, deopt
				} else if (ins.imm > 0 && ins.imm < 4096) {
					a.addSubI(1, true, 0, 17, ins.imm);
					a.bcond(Asm.LT, deopt);
				} else if (ins.imm < 0 && -ins.imm < 4096) {
					a.addSubI(3, true, 0, 17, -ins.imm);
					a.bcond(Asm.LT, deopt);
				} else {
					movI64(0, (ins.imm : I64));
					a.addSubR(1, true, 0, 17, 0);
					a.bcond(Asm.LT, deopt);
				}
				// Check hi = x17 + trip + maxOff < uxtw(len) (unsigned compare rejects hi < 0 too!)
				a.addSubR(0, true, 16, 17, 16); // x16 = sxtw(baseInit) + trip
				if (ins.imm2 > 0 && ins.imm2 < 4096) {
					a.addSubI(0, true, 16, 16, ins.imm2);
				} else if (ins.imm2 < 0 && -ins.imm2 < 4096) {
					a.addSubI(2, true, 16, 16, -ins.imm2);
				} else if (ins.imm2 != 0) {
					movI64(0, (ins.imm2 : I64));
					a.addSubR(0, true, 16, 16, 0);
				}
				a.movR(false, 17, rLen); // zero-extend wLen -> x17
				a.cmpR(true, 16, 17);
				a.bcond(Asm.HS, deopt);
				a.bind(skipRange);

			// ---- I32 Arithmetic ----
			case SsaOp.ADD_I32_OVF:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bIns = fn.insts[ins.b];
				if (bIns.op == SsaOp.CONST_I32 && bIns.imm >= 0 && bIns.imm < 4096) {
					a.addSubI(1, false, d, r1, bIns.imm);
				} else {
					var r2 = getGpr(ins.b, 1);
					a.addSubR(1, false, d, r1, r2);
				}
				a.bcond(Asm.VS, deoptLabels[ins.deoptId]);
				putGpr(ins.id, d);

			case SsaOp.SUB_I32_OVF:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bIns = fn.insts[ins.b];
				if (bIns.op == SsaOp.CONST_I32 && bIns.imm >= 0 && bIns.imm < 4096) {
					a.addSubI(3, false, d, r1, bIns.imm);
				} else {
					var r2 = getGpr(ins.b, 1);
					a.addSubR(3, false, d, r1, r2);
				}
				a.bcond(Asm.VS, deoptLabels[ins.deoptId]);
				putGpr(ins.id, d);

			case SsaOp.MUL_I32_OVF:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				smull(16, r1, r2);
				a.sxtw(17, 16);
				a.cmpR(true, 16, 17);
				a.bcond(Asm.NE, deopt);
				if (ins.imm2 != 1) { // imm2 1: SsaOpt.runRangeNarrow found no -0 that matters
					var okM = a.newLabel();
					a.cbz(false, 16, okM, true);
					a.logicR(1, false, 17, r1, r2);
					a.tbz(17, 31, deopt, true); // -0 -> deopt
					a.bind(okM);
				}
				a.movR(false, d, 16);
				putGpr(ins.id, d);

			case SsaOp.NEG_I32_OVF:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				a.cbz(false, r1, deopt); // -0
				a.addSubR(3, false, d, Asm.ZR, r1);
				a.bcond(Asm.VS, deopt);
				putGpr(ins.id, d);

			case SsaOp.ADD_I32 | SsaOp.SUB_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bIns = fn.insts[ins.b];
				var isAdd = ins.op == SsaOp.ADD_I32;
				if (bIns.op == SsaOp.CONST_I32 && bIns.imm >= 0 && bIns.imm < 4096) {
					a.addSubI(isAdd ? 0 : 2, false, d, r1, bIns.imm);
				} else if (bIns.op == SsaOp.CONST_I32 && bIns.imm < 0 && -bIns.imm < 4096) {
					a.addSubI(isAdd ? 2 : 0, false, d, r1, -bIns.imm);
				} else {
					var r2 = getGpr(ins.b, 1);
					a.addSubR(isAdd ? 0 : 2, false, d, r1, r2);
				}
				putGpr(ins.id, d);

			case SsaOp.DIV_I32:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				a.cbz(false, r2, deopt);
				var okD = a.newLabel();
				a.cmnI(false, r2, 1);
				a.bcond(Asm.NE, okD);
				a.movI(false, 16, 0x80000000, 0);
				a.cmpR(false, r1, 16);
				a.bcond(Asm.EQ, deopt);
				a.bind(okD);
				a.dp2(1, false, d, r1, r2);
				putGpr(ins.id, d);

			case SsaOp.MOD_I32_POS:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				a.cbz(false, r2, deopt);
				a.tbz(r2, 31, deopt, true);
				a.tbz(r1, 31, deopt, true);
				var modOk = a.newLabel(), modDiv = a.newLabel();
				a.addSubR(3, false, 16, r1, r2); // subs w16, r1, r2
				a.csel(false, d, r1, 16, Asm.LO);
				a.cmpR(false, d, r2);
				a.bcond(Asm.HS, modDiv);
				a.bind(modOk);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(modDiv);
					a.dp2(1, false, 16, r1, r2);
					a.msub(false, d, 16, r2, r1);
					a.bLabel(modOk);
				});

			case SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var lop = ins.op == SsaOp.BAND_I32 ? 0 : (ins.op == SsaOp.BOR_I32 ? 1 : 2);
				var bi = fn.insts[ins.b];
				var nb = bi.op == SsaOp.CONST_I32 ? lowMaskBits(bi.imm) : 0;
				if (nb > 0) {
					var baseOp = lop == 0 ? 0x12000000 : (lop == 1 ? 0x32000000 : 0x52000000);
					a.b.u32(baseOp | (((nb - 1) & 31) << 10) | ((r1 & 31) << 5) | (d & 31));
				} else {
					var r2 = getGpr(ins.b, 1);
					a.logicR(lop, false, d, r1, r2);
				}
				putGpr(ins.id, d);

			case SsaOp.SHL_I32 | SsaOp.SAR_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					var k = bi.imm & 31;
					if (k == 0) {
						a.movR(false, d, r1);
					} else if (ins.op == SsaOp.SHL_I32) {
						a.b.u32(0x53000000 | (((32 - k) & 31) << 16) | (((31 - k) & 31) << 10) | ((r1 & 31) << 5) | (d & 31));
					} else {
						a.b.u32(0x13007C00 | ((k & 31) << 16) | ((r1 & 31) << 5) | (d & 31));
					}
				} else {
					var r2 = getGpr(ins.b, 1);
					a.dp2(ins.op == SsaOp.SHL_I32 ? 2 : 4, false, d, r1, r2);
				}
				putGpr(ins.id, d);

			case SsaOp.BNOT_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.mvn(false, d, r1);
				putGpr(ins.id, d);

			case SsaOp.MUL_I32:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.mul(false, d, r1, r2);
				putGpr(ins.id, d);

			case SsaOp.MOD_U32:
				// d = r1 (uint32) mod |r2|, by an unsigned divide (|INT_MIN| is 2^31 as a uint32)
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.cbz(false, r2, deoptLabels[ins.deoptId]);
				a.addSubR(3, false, 16, Asm.ZR, r2); // negs w16, r2
				a.csel(false, 16, r2, 16, Asm.LT);   // r2 > 0 ? r2 : -r2
				a.dp2(0, false, 17, r1, 16);         // udiv w17, r1, w16
				a.msub(false, d, 17, 16, r1);        // d = r1 - w17 * w16
				putGpr(ins.id, d);

			case SsaOp.USHR_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					var k = bi.imm & 31;
					if (k == 0) a.movR(false, d, r1);
					else a.b.u32(0x53007C00 | ((k & 31) << 16) | ((r1 & 31) << 5) | (d & 31)); // lsr wd, r1, #k
				} else {
					var r2 = getGpr(ins.b, 1);
					a.dp2(3, false, d, r1, r2); // lsrv wd, r1, r2
				}
				putGpr(ins.id, d);

			case SsaOp.USHR_VAL:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var big = a.newLabel(), done = a.newLabel();
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32) {
					var k = bi.imm & 31;
					if (k == 0) a.movR(false, 16, r1);
					else a.b.u32(0x53007C00 | ((k & 31) << 16) | ((r1 & 31) << 5) | 16);
				} else {
					var r2 = getGpr(ins.b, 1);
					a.dp2(3, false, 16, r1, r2); // lsrv w16, r1, r2 (zero-extends to x16)
				}
				a.tbz(16, 31, big, true);
				boxIntTag(d, 16);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(big);
					a.scvtf(true, Asm.D0, 16);
					a.fmovToGpr(d, Asm.D0);
					a.bLabel(done);
				});

			// ---- F64 Arithmetic ----
			case SsaOp.ADD_F64 | SsaOp.SUB_F64 | SsaOp.MUL_F64 | SsaOp.DIV_F64:
				var f1 = getFpr(ins.a, 0), f2 = getFpr(ins.b, 1);
				var fd = dstFpr(ins.id, 0);
				var fop = switch ins.op { case SsaOp.ADD_F64: 2; case SsaOp.SUB_F64: 3; case SsaOp.MUL_F64: 0; case _: 1; };
				a.fop2(fop, fd, f1, f2);
				putFpr(ins.id, fd);

			case SsaOp.POW_F64 | SsaOp.MOD_F64:
				var f1 = getFpr(ins.a, 0);
				if (f1 != 0) fmovD(0, f1);
				var f2 = getFpr(ins.b, 1);
				if (f2 != 1) fmovD(1, f2);
				callHelper(ins.op == SsaOp.POW_F64 ? JitA64.H_POW_F64 : JitA64.H_MOD_F64);
				putFpr(ins.id, 0);

			case SsaOp.NEG_F64 | SsaOp.SQRT_F64 | SsaOp.ABS_F64 | SsaOp.FLOOR_F64:
				var f1 = getFpr(ins.a, 0);
				var fd = dstFpr(ins.id, 0);
				var u = ins.op == SsaOp.NEG_F64 ? 2 : (ins.op == SsaOp.SQRT_F64 ? 3 : (ins.op == SsaOp.FLOOR_F64 ? 4 : 1));
				a.fop1(u, fd, f1);
				putFpr(ins.id, fd);

			case SsaOp.MIN_I32 | SsaOp.MAX_I32:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.cmpR(false, r1, r2);
				a.csel(false, d, r1, r2, ins.op == SsaOp.MIN_I32 ? Asm.LT : Asm.GT);
				putGpr(ins.id, d);

			case SsaOp.MIN_F64 | SsaOp.MAX_F64:
				var f1 = getFpr(ins.a, 0), f2 = getFpr(ins.b, 1);
				var fd = dstFpr(ins.id, 0);
				var enc = ins.op == SsaOp.MAX_F64 ? 0x1E604800 : 0x1E605800; // FMAX / FMIN (IEEE-754 NaN & ±0 exact!)
				a.b.u32(enc | ((f2 & 31) << 16) | ((f1 & 31) << 5) | (fd & 31));
				putFpr(ins.id, fd);

			case SsaOp.STR_CHARCODEAT:
				var rs = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var dl = deoptLabels[ins.deoptId];
				checkTag(rs, 3); a.bcond(Asm.NE, dl); // T_STR (-3)
				a.logicI(0, true, 16, rs, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				emitStrLatin1(dl);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, ri, 17); a.bcond(Asm.HS, dl); // OOB -> deopt
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, d, 16, ri, false, 6); // ldrb wd, [x16, wi, sxtw]
				putGpr(ins.id, d);

			case SsaOp.STR_CHARAT:
				var rs = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var dl = deoptLabels[ins.deoptId];
				checkTag(rs, 3); a.bcond(Asm.NE, dl); // T_STR (-3)
				a.logicI(0, true, 16, rs, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				emitStrLatin1(dl);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, ri, 17); a.bcond(Asm.HS, dl); // OOB -> deopt
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, 17, 16, ri, false, 6);
				a.cmpI(false, 17, 128); a.bcond(Asm.HS, dl); // non-ASCII -> deopt
				ldr64(16, R_HELP, JitA64.H_CONST_ASCII1 * 8);
				a.ldstR(true, 8, false, true, d, 16, 17, true, 3);
				movI64(16, Val.TAG_STR());
				a.logicR(1, true, d, d, 16);
				putGpr(ins.id, d);

			case SsaOp.STR_FROM_CC:
				var rc = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var dl = deoptLabels[ins.deoptId];
				a.cmpI(false, rc, 128); a.bcond(Asm.HS, dl);
				ldr64(16, R_HELP, JitA64.H_CONST_ASCII1 * 8);
				a.ldstR(true, 8, false, true, d, 16, rc, true, 3);
				movI64(16, Val.TAG_STR());
				a.logicR(1, true, d, d, 16);
				putGpr(ins.id, d);

			// ---- Comparisons -> BOOL ----
			case SsaOp.CMP_I32:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var bi = fn.insts[ins.b];
				if (bi.op == SsaOp.CONST_I32 && bi.imm >= 0 && bi.imm <= 4095) {
					a.cmpI(false, r1, bi.imm);
				} else {
					var r2 = getGpr(ins.b, 1);
					a.cmpR(false, r1, r2);
				}
				a.cset(false, d, intCond(ins.imm));
				putGpr(ins.id, d);

			case SsaOp.CMP_F64:
				var f1 = getFpr(ins.a, 0), f2 = getFpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.fcmp(f1, f2);
				a.cset(false, d, fltCond(ins.imm));
				putGpr(ins.id, d);

			case SsaOp.CMP_VAL_EQ if (identityConstOf(ins.a) || identityConstOf(ins.b)):
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.cmpR(true, r1, r2);
				a.cset(false, d, ins.imm != 0 ? Asm.EQ : Asm.NE);
				putGpr(ins.id, d);

			case SsaOp.CMP_VAL_EQ:
				var r1 = getGpr(ins.a, 0), r2 = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var isEq = ins.imm != 0;
				var slow = a.newLabel(), eqDone = a.newLabel();
				// Fast identity/int/bool/spec/obj/arr/fn strict equality; cold non-deopting leaf helper for doubles/strings!
				a.movI(true, 17, 0, 0xFFF90000);
				a.cmpR(true, r1, 17); a.bcond(Asm.LO, slow);
				a.cmpR(true, r2, 17); a.bcond(Asm.LO, slow);
				a.cmpR(true, r1, r2);
				a.cset(false, d, isEq ? Asm.EQ : Asm.NE);
				a.bcond(Asm.EQ, eqDone);
				var strs = a.newLabel();
				checkTag(r1, 3); a.bcond(Asm.NE, eqDone);
				checkTag(r2, 3); a.bcond(Asm.EQ, strs);
				a.bind(eqDone);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(strs);
					var eqL = a.newLabel(), neL = a.newLabel();
					emitStrPairEq(r1, r2, eqL, neL, slow);
					a.bind(eqL);
					a.movI(false, d, isEq ? 1 : 0, 0);
					a.bLabel(eqDone);
					a.bind(neL);
					a.movI(false, d, isEq ? 0 : 1, 0);
					a.bLabel(eqDone);
					a.bind(slow);
					if (r1 == 1 && r2 == 0) { a.movR(true, 16, 0); a.movR(true, 0, 1); a.movR(true, 1, 16); }
					else if (r2 == 0) { a.movR(true, 1, 0); if (r1 != 0) a.movR(true, 0, r1); }
					else { if (r1 != 0) a.movR(true, 0, r1); if (r2 != 1) a.movR(true, 1, r2); }
					callHelperPreserveCaller(JitA64.H_STRICT_EQ);
					if (!isEq) { a.cmpI(false, 0, 0); a.cset(false, d, Asm.EQ); }
					else if (d != 0) a.movR(false, d, 0);
					a.bLabel(eqDone);
				});

			case SsaOp.IS_NULLISH:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				movI64(16, Val.UNDEF());
				a.addSubR(2, true, 16, r1, 16);
				a.cmpI(true, 16, 1);
				a.cset(false, d, Asm.LS);
				putGpr(ins.id, d);

			case SsaOp.IS_UNDEF | SsaOp.IS_NULL:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				movI64(16, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
				a.cmpR(true, r1, 16);
				a.cset(false, d, Asm.EQ);
				putGpr(ins.id, d);

			case SsaOp.LNOT_BOOL:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.cmpI(false, r1, 0);
				a.cset(false, d, Asm.EQ);
				putGpr(ins.id, d);

			case SsaOp.TRUTHY:
				getGprIn(ins.a, 0);
				var notInt = a.newLabel(), notDbl = a.newLabel(), notSpec = a.newLabel(), notStr = a.newLabel(), ret0 = a.newLabel(), done = a.newLabel();
				var d = dstGpr(ins.id, 0);
				// Fast 1: INT (>= TAG_INT)
				cmpTint(0); a.bcond(Asm.LO, notInt);
				a.cmpI(false, 0, 0); a.cset(false, d, Asm.NE); a.bLabel(done);
				a.bind(notInt);
				// Fast 2: DOUBLE (< TAG_MIN) -> truthy iff f != 0.0 && !isNaN(f)
				cmpTmin(0); a.bcond(Asm.HS, notDbl);
				a.fmovFromGpr(0, 0); a.fmovFromGpr(1, 31); a.fcmp(0, 1);
				a.bcond(Asm.EQ, ret0);
				a.bcond(Asm.VS, ret0);
				a.movI(false, d, 1, 0); a.bLabel(done);
				a.bind(ret0);
				a.movI(false, d, 0, 0); a.bLabel(done);
				a.bind(notDbl);
				// Fast 3: SPEC (tag == -2): true iff code == 3 (TRUE) or Symbol (ptr > 5)
				a.asrI(true, 16, 0, 48);
				a.cmnI(true, 16, 2); a.bcond(Asm.NE, notSpec);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.cmpI(true, 16, 3); a.cset(false, d, Asm.HS); a.bLabel(done);
				a.bind(notSpec);
				// Fast 4: STR (tag == -3): truthy iff len != 0
				a.cmnI(true, 16, 3); a.bcond(Asm.NE, notStr);
				movI64(17, Val.PTR_MASK());
				a.logicR(0, true, 16, 0, 17);
				a.ldst(true, 4, false, false, 16, 16, Val.STR_LEN);
				a.cmpI(false, 16, 0); a.cset(false, d, Asm.NE); a.bLabel(done);
				a.bind(notStr);
				// Fast 5: FN/ARR/OBJ (tags -6..-4): always truthy
				a.movI(false, d, 1, 0);
				a.bind(done);
				putGpr(ins.id, d);

			// ---- Memory: Object slots, Array elements, Globals ----
			case SsaOp.LOAD_SLOT:
				var ro = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				if (ins.imm < Val.OBJ_INLINE_N) {
					ldr64(d, ro, Val.OBJ_INLINE + ins.imm * 8);
				} else {
					ldr64(16, ro, Val.OBJ_OVERFLOW);
					ldr64(d, 16, (ins.imm - Val.OBJ_INLINE_N) * 8);
				}
				putGpr(ins.id, d);

			case SsaOp.STORE_SLOT:
				var ro = getGpr(ins.a, 0);
				var rv = getGpr(ins.b, 1);
				if (ins.imm < Val.OBJ_INLINE_N) {
					str64(rv, ro, Val.OBJ_INLINE + ins.imm * 8);
				} else {
					ldr64(16, ro, Val.OBJ_OVERFLOW);
					str64(rv, 16, (ins.imm - Val.OBJ_INLINE_N) * 8);
				}
				if (ins.imm2 > 0) {
					movI64(16, ins.imm64);
					str64(16, ro, Val.OBJ_SHAPE);
					movI64(16, (ins.imm2 : I64));
					a.ldst(false, 4, false, false, 16, ro, Val.OBJ_SHAPE_ID);
				}
				emitWb(ro, ins.b, ins.a, rv);

			case SsaOp.LOAD_ARR_LEN:
				var ra = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				a.ldst(true, 4, false, false, d, ra, Val.ARR_LEN);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_DATA:
				var ra = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				ldr64(d, ra, Val.ARR_DATA);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_I32:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.ldstR(true, 4, false, false, d, dp, ri, true, 6);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_F64:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var fd = dstFpr(ins.id, 0);
				ldrDR(fd, dp, ri);
				if (ins.imm == 1) {
					// a Float64Array element: any NaN becomes the canonical NaN (a NaN with tag bits would box as a tagged value)
					var isNan = a.newLabel(), got = a.newLabel();
					a.fcmp(fd, fd);
					a.bcond(Asm.VS, isNan);
					a.bind(got);
					cold.push(() -> {
						a.bind(isNan);
						movI64(16, Val.CANON_NAN());
						a.fmovFromGpr(fd, 16);
						a.bLabel(got);
					});
				}
				putFpr(ins.id, fd);

			case SsaOp.LOAD_ARR_I32_HOLEY:
				// HOLE_I32 is a hole (deopt) unless the array is ELEM_INT, where it is that int
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.ldstR(true, 4, false, false, d, dp, ri, true, 6);
				a.movI(false, 16, 0x80000000, 0);
				a.cmpR(false, d, 16);
				var maybeHole = a.newLabel(), got = a.newLabel();
				a.bcond(Asm.EQ, maybeHole);
				a.bind(got);
				putGpr(ins.id, d);
				var deopt = deoptLabels[ins.deoptId], arrId = ins.c;
				cold.push(() -> {
					a.bind(maybeHole);
					var rArr = getGpr(arrId, 2);
					a.ldst(true, 4, false, false, 17, rArr, Val.ARR_KIND);
					a.cbz(false, 17, deopt, true); // cbnz: not ELEM_INT -> a hole
					a.bLabel(got);
				});

			case SsaOp.LOAD_ARR_INT_HOLEY:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rArr = getGpr(ins.c, 2);
				var d = dstGpr(ins.id, 0);
				var isHoley = a.newLabel(), done = a.newLabel();
				a.ldst(true, 4, false, false, 17, rArr, Val.ARR_KIND);
				a.cbz(false, 17, isHoley, true); // cbnz -> ELEM_VAL or ELEM_HOLEY
				a.ldstR(true, 4, false, false, d, dp, ri, true, 6);
				boxIntTag(d, d);
				a.bLabel(done);
				a.bind(isHoley);
				a.ldstR(true, 8, false, true, d, dp, ri, true, 6);
				movI64(16, Val.HOLE());
				a.cmpR(true, d, 16);
				a.bcond(Asm.EQ, deoptLabels[ins.deoptId]);
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_INT_HOLEY_I32:
				// LOAD_ARR_INT_HOLEY + UNBOX_I32: ELEM_INT loads the int; the holey path is cold
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rArr = getGpr(ins.c, 2);
				var d = dstGpr(ins.id, 0);
				var isHoley = a.newLabel(), got = a.newLabel();
				a.ldst(true, 4, false, false, 17, rArr, Val.ARR_KIND);
				a.cbz(false, 17, isHoley, true); // cbnz -> ELEM_VAL or ELEM_HOLEY
				a.ldstR(true, 4, false, false, d, dp, ri, true, 6);
				a.bind(got);
				putGpr(ins.id, d);
				var deopt = deoptLabels[ins.deoptId], trunc = ins.imm == 1;
				cold.push(() -> {
					a.bind(isHoley);
					a.ldstR(true, 8, false, true, d, dp, ri, true, 6);
					// HOLE is neither int nor double: deopts
					if (trunc) truncI32(d, d, deopt, got) else unboxI32(d, d, deopt, got);
					a.bLabel(got);
				});

			case SsaOp.STORE_ARR_INT_HOLEY:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rv = getGpr(ins.c, 2);
				var rArr = getGpr(ins.args[0], 3);
				var isHoley = a.newLabel(), done = a.newLabel();
				a.ldst(true, 4, false, false, 17, rArr, Val.ARR_KIND);
				a.cbz(false, 17, isHoley, true); // cbnz -> ELEM_VAL or ELEM_HOLEY
				cmpTint(rv);
				a.bcond(Asm.LO, deoptLabels[ins.deoptId]);
				a.ldstR(false, 4, false, false, rv, dp, ri, true, 6);
				a.bLabel(done);
				a.bind(isHoley);
				a.ldstR(false, 8, false, true, rv, dp, ri, true, 6);
				emitWb(rArr, ins.c, ins.args[0], rv);
				a.bind(done);

			case SsaOp.LOAD_ARR_VAL:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.ldstR(true, 8, false, true, d, dp, ri, true, 6);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_HOLEY:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.ldstR(true, 8, false, true, d, dp, ri, true, 6);
				movI64(16, Val.HOLE());
				a.cmpR(true, d, 16);
				a.bcond(Asm.EQ, deoptLabels[ins.deoptId]);
				putGpr(ins.id, d);

			case SsaOp.LOAD_ARR_HOLEY_DBL:
				// Load as a double; only a NaN bit pattern can be the hole (or any tag): check those in cold code
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var fd = dstFpr(ins.id, 0);
				ldrDR(fd, dp, ri);
				a.fcmp(fd, fd);
				var isNan = a.newLabel(), got = a.newLabel();
				a.bcond(Asm.VS, isNan);
				a.bind(got);
				putFpr(ins.id, fd);
				var deopt = deoptLabels[ins.deoptId];
				cold.push(() -> {
					a.bind(isNan);
					a.fmovToGpr(16, fd);
					cmpTmin(16);
					a.bcond(Asm.HS, deopt);
					a.bLabel(got);
				});

			case SsaOp.STORE_ARR_I32:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rv = getGpr(ins.c, 2);
				a.ldstR(false, 4, false, false, rv, dp, ri, true, 6);

			case SsaOp.STORE_ARR_I32_HOLEY:
				// storing the int HOLE_I32 is only an int in an ELEM_INT array: otherwise deopt (the runtime transitions)
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rv = getGpr(ins.c, 2);
				if (SsaOp.neverHoleI32(fn, ins.c)) {
					a.ldstR(false, 4, false, false, rv, dp, ri, true, 6);
				} else {
					var isHoleBits = a.newLabel(), st = a.newLabel();
					a.movI(false, 16, 0x80000000, 0);
					a.cmpR(false, rv, 16);
					a.bcond(Asm.EQ, isHoleBits);
					a.bind(st);
					a.ldstR(false, 4, false, false, rv, dp, ri, true, 6);
					var deopt = deoptLabels[ins.deoptId], arrId = ins.args[0];
					cold.push(() -> {
						a.bind(isHoleBits);
						var rArr = getGpr(arrId, 3);
						a.ldst(true, 4, false, false, 17, rArr, Val.ARR_KIND);
						a.cbz(false, 17, deopt, true); // cbnz: not ELEM_INT -> deopt
						a.bLabel(st);
					});
				}

			case SsaOp.STORE_ARR_F64:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1);
				var fv = getFpr(ins.c, 0);
				strDR(fv, dp, ri);

			case SsaOp.STORE_ARR_VAL:
				var dp = getGpr(ins.a, 0), ri = getGpr(ins.b, 1), rv = getGpr(ins.c, 2);
				a.ldstR(false, 8, false, true, rv, dp, ri, true, 6);
				if (ins.args != null && ins.args.length > 0 && !SsaOp.isNonPtrVal(fn, ins.c)) {
					var ar = getGpr(ins.args[0], 3);
					emitWb(ar, ins.c, ins.args[0], rv);
				}

			case SsaOp.LOAD_GLOB:
				var d = dstGpr(ins.id, 0);
				ldr64(d, R_GLOB, ins.imm * 8);
				if (ins.imm2 == 0) {
					movI64(16, Val.HOLE());
					a.cmpR(true, d, 16);
					a.bcond(Asm.EQ, deoptLabels[ins.deoptId]);
				}
				putGpr(ins.id, d);

			case SsaOp.STORE_GLOB:
				var rv = getGpr(ins.a, 0);
				str64(rv, R_GLOB, ins.imm * 8);
				a.movR(true, 16, R_GLOB);
				JitA64.markGlobStored(a, ins.imm, () -> a.movR(true, 16, R_GLOB));

			case SsaOp.GUARD_GLOB_EPOCH:
				var mate = epochMates != null ? epochMates.get(ins.id) : null;
				if (mate != null) {
					// the globals epoch at GLOB_EPOCH_OFF, the shapes epoch just above it
					var ge = ins.imm2 == 1 ? mate.imm : ins.imm, se = ins.imm2 == 1 ? ins.imm : mate.imm;
					a.ldst(true, 8, false, true, 16, R_GLOB, Ir.GLOB_EPOCH_OFF);
					a.movI(true, 17, ge, se);
					a.cmpR(true, 16, 17);
				} else {
					a.ldst(true, 4, false, false, 16, R_GLOB, ins.imm2 == 1 ? Ir.SHAPE_EPOCH_OFF : Ir.GLOB_EPOCH_OFF);
					if (ins.imm < 4096) a.cmpI(false, 16, ins.imm);
					else { a.movI(false, 17, ins.imm, 0); a.cmpR(false, 16, 17); }
				}
				a.bcond(Asm.NE, deoptLabels[ins.deoptId]);

			// ---- Generic IC / Polymorphic Inline IC / Fast Alloc & Array Helpers ----
			case SsaOp.GET_PROP_POLY:
				var ip = ins.icProto != null ? ins.icProto : p;
				var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
				if (ins.imm2 == 2) {
					// a = the guard's Obj*, whose shape is one of ins.sids (SsaOpt): test all but the last
					var obj = getGpr(ins.a, 16);
					var d = dstGpr(ins.id, 0);
					var done = a.newLabel();
					var n = ins.sids.length;
					if (n > 1) a.ldst(true, 4, false, false, 17, obj, Val.OBJ_SHAPE_ID);
					for (k in 0...n) {
						var w = 0;
						while (Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE) != ins.sids[k]) w++;
						var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
						var sl = Mem.getI32(ic, off + 4);
						var next = a.newLabel();
						if (k < n - 1) {
							var sid = ins.sids[k];
							if (sid < 4096) a.cmpI(false, 17, sid);
							else { a.movI(false, 4, sid, 0); a.cmpR(false, 17, 4); }
							a.bcond(Asm.NE, next);
						}
						if (sl < 0) movI64(d, Mem.getI64(ic, off + 8))
						else if (sl < Val.OBJ_INLINE_N) ldr64(d, obj, Val.OBJ_INLINE + sl * 8)
						else {
							ldr64(4, obj, Val.OBJ_OVERFLOW);
							ldr64(d, 4, (sl - Val.OBJ_INLINE_N) * 8);
						}
						if (k < n - 1) {
							a.bLabel(done);
							a.bind(next);
						}
					}
					a.bind(done);
					putGpr(ins.id, d);
					return;
				}
				var s = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				var done = a.newLabel();
				checkTag(s, 4); // T_OBJ (-4)
				a.bcond(Asm.NE, deopt);
				a.logicI(0, true, 16, s, -1, 0xFFFF); // x16 = Obj*
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
				var last = cnt - 1;
				for (w in 0...cnt) {
					var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
					var sid = Mem.getI32(ic, off);
					var sl = Mem.getI32(ic, off + 4);
					var nextW = w < last ? a.newLabel() : deopt;
					if (sid < 4096) a.cmpI(false, 17, sid);
					else { a.movI(false, 4, sid, 0); a.cmpR(false, 17, 4); }
					a.bcond(Asm.NE, nextW);
					if (sl >= 0) {
						if (sl < Val.OBJ_INLINE_N) {
							ldr64(d, 16, Val.OBJ_INLINE + sl * 8);
						} else {
							ldr64(4, 16, Val.OBJ_OVERFLOW);
							ldr64(d, 4, (sl - Val.OBJ_INLINE_N) * 8);
						}
					} else {
						movI64(d, Mem.getI64(ic, off + 8));
					}
					if (w < last) {
						a.bLabel(done);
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
					var objR = getGpr(ins.a, 0);
					var d = dstGpr(ins.id, 0);
					var slow = a.newLabel(), done = a.newLabel();
					checkTag(objR, 6); // T_FN (-6)
					a.bcond(Asm.NE, slow);
					a.logicI(0, true, 16, objR, -1, 0xFFFF); // x16 = Fn*
					ldr64(17, 16, Val.FN_CTOR_PROTO);
					a.cbz(true, 17, slow);
					movI64(2, Val.NULL());
					a.cmpR(true, 17, 2);
					a.bcond(Asm.EQ, slow);
					a.movR(true, d, 17);
					a.bind(done);
					putGpr(ins.id, d);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						movPtr(1, ic);
						callHelper(JitA64.H_GET_PROP);
						checkExc();
						if (d != 0) a.movR(true, d, 0);
						a.bLabel(done);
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
						var objR = getGpr(ins.a, 0);
						var d = dstGpr(ins.id, 0);
						var slow = a.newLabel(), done = a.newLabel();
						var ep = Mem.getI32(ic, Val.PIC_EPOCH);
						if (hasObj) {
							var notObj = a.newLabel();
							checkTag(objR, 4); // T_OBJ (-4)
							a.bcond(Asm.NE, notObj);
							a.logicI(0, true, 16, objR, -1, 0xFFFF); // x16 = Obj*
							a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
							for (w in 0...cnt) {
								var sid = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
								var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
								if (sid <= 0 && sid > -100000000) continue;
								var nextW = a.newLabel();
								if (sid <= -100000000) {
									var rshId = -100000000 - sid;
									a.cbz(false, 17, nextW, true);
									ldr64(2, 16, Val.OBJ_OVERFLOW);
									a.cbz(true, 2, nextW);
									a.ldst(true, 4, false, false, 3, 2, Val.SH_ID);
									if (rshId < 4096) a.cmpI(false, 3, rshId);
									else { a.movI(false, 2, rshId, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, nextW);
									ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
									a.ldst(true, 4, false, false, 3, 2, 0);
									if (ep < 4096) a.cmpI(false, 3, ep);
									else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(d, pval);
									a.bLabel(done);
									a.bind(nextW);
									continue;
								}
								if (sid < 4096) a.cmpI(false, 17, sid);
								else { a.movI(false, 2, sid, 0); a.cmpR(false, 17, 2); }
								a.bcond(Asm.NE, nextW);
								if (sl >= 0) {
									if (sl < Val.OBJ_INLINE_N) {
										ldr64(d, 16, Val.OBJ_INLINE + sl * 8);
									} else {
										ldr64(2, 16, Val.OBJ_OVERFLOW);
										ldr64(d, 2, (sl - Val.OBJ_INLINE_N) * 8);
									}
									a.bLabel(done);
								} else if (sl == -1) {
									ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
									a.ldst(true, 4, false, false, 3, 2, 0);
									if (ep < 4096) a.cmpI(false, 3, ep);
									else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(d, pval);
									a.bLabel(done);
								}
								a.bind(nextW);
							}
							a.bLabel(slow);
							a.bind(notObj);
						}
						if (hasArr) {
							var notArr = a.newLabel();
							checkTag(objR, 5); // T_ARR (-5)
							a.bcond(Asm.NE, notArr);
							a.logicI(0, true, 16, objR, -1, 0xFFFF); // x16 = Arr*
							a.ldst(true, 4, false, false, 17, 16, Val.ARR_FLAGS);
							a.cbz(false, 17, slow, true);
							ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
							a.ldst(true, 4, false, false, 3, 2, 0);
							if (ep < 4096) a.cmpI(false, 3, ep);
							else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
							a.bcond(Asm.NE, slow);
							Gc.jitPinnedVals.push(arrVal);
							movI64(d, arrVal);
							a.bLabel(done);
							a.bind(notArr);
						}
						if (hasStr) {
							var notStr = a.newLabel();
							checkTag(objR, 3); // T_STR (-3)
							a.bcond(Asm.NE, notStr);
							ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
							a.ldst(true, 4, false, false, 3, 2, 0);
							if (ep < 4096) a.cmpI(false, 3, ep);
							else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
							a.bcond(Asm.NE, slow);
							Gc.jitPinnedVals.push(strVal);
							movI64(d, strVal);
							a.bLabel(done);
							a.bind(notStr);
						}
						if (hasFn) {
							var notFn = a.newLabel();
							checkTag(objR, 6); // T_FN (-6)
							a.bcond(Asm.NE, notFn);
							a.logicI(0, true, 16, objR, -1, 0xFFFF); // x16 = Fn*
							ldr64(17, 16, Val.FN_PROPS); // x17 = FN_PROPS (Ptr or 0)
							for (w in 0...cnt) {
								var ws = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE);
								var sl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
								if (ws == -6 && sl >= 0) {
									var psid = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8).toInt();
									var nextW = a.newLabel();
									a.cbz(true, 17, nextW);
									a.ldst(true, 4, false, false, 2, 17, Val.OBJ_SHAPE_ID);
									if (psid < 4096) a.cmpI(false, 2, psid);
									else { a.movI(false, 3, psid, 0); a.cmpR(false, 2, 3); }
									a.bcond(Asm.NE, nextW);
									if (sl < Val.OBJ_INLINE_N) {
										ldr64(d, 17, Val.OBJ_INLINE + sl * 8);
									} else {
										ldr64(2, 17, Val.OBJ_OVERFLOW);
										ldr64(d, 2, (sl - Val.OBJ_INLINE_N) * 8);
									}
									a.bLabel(done);
									a.bind(nextW);
								} else if (ws == -6 && sl == -1) {
									var nextW = a.newLabel();
									a.cbz(true, 17, nextW, true);
									ldr64(2, 16, Val.FN_PROTO);
									movI64(3, Val.NULL());
									a.cmpR(true, 2, 3);
									a.bcond(Asm.NE, nextW);
									ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
									a.ldst(true, 4, false, false, 3, 2, 0);
									if (ep < 4096) a.cmpI(false, 3, ep);
									else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(d, pval);
									a.bLabel(done);
									a.bind(nextW);
								} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
									var psid = -10000 - ws;
									var nextW = a.newLabel();
									a.cbz(true, 17, nextW);
									a.ldst(true, 4, false, false, 2, 17, Val.OBJ_SHAPE_ID);
									if (psid < 4096) a.cmpI(false, 2, psid);
									else { a.movI(false, 3, psid, 0); a.cmpR(false, 2, 3); }
									a.bcond(Asm.NE, nextW);
									ldr64(2, 16, Val.FN_PROTO);
									movI64(3, Val.NULL());
									a.cmpR(true, 2, 3);
									a.bcond(Asm.NE, nextW);
									ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
									a.ldst(true, 4, false, false, 3, 2, 0);
									if (ep < 4096) a.cmpI(false, 3, ep);
									else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(d, pval);
									a.bLabel(done);
									a.bind(nextW);
								} else if (ws < -1000 && ws > -10000 && sl == -1) {
									var bpid = ws + 1000;
									var nextW = a.newLabel();
									a.ldst(true, 4, false, false, 2, 16, Val.FN_PROTO_ID);
									a.movI(false, 3, bpid, 0);
									a.cmpR(false, 2, 3);
									a.bcond(Asm.NE, nextW);
									ldr64(2, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
									a.ldst(true, 4, false, false, 3, 2, 0);
									if (ep < 4096) a.cmpI(false, 3, ep);
									else { a.movI(false, 2, ep, 0); a.cmpR(false, 3, 2); }
									a.bcond(Asm.NE, slow);
									var pval = Mem.getI64(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 8);
									Gc.jitPinnedVals.push(pval);
									movI64(d, pval);
									a.bLabel(done);
									a.bind(nextW);
								}
							}
							a.bind(notFn);
						}
						a.bLabel(slow);
						a.bind(done);
						putGpr(ins.id, d);
						cold.push(() -> {
							a.bind(slow);
							getGprIn(ins.a, 0);
							movPtr(1, ic);
							callHelper(JitA64.H_GET_PROP);
							checkExc();
							if (d != 0) a.movR(true, d, 0);
							a.bLabel(done);
						});
					} else {
						getGprIn(ins.a, 0);
						movPtr(1, ic);
						callHelper(JitA64.H_GET_PROP);
						checkExc();
						putGpr(ins.id, 0);
					}
				} else {
					getGprIn(ins.a, 0);
					movPtr(1, ic);
					callHelper(JitA64.H_GET_PROP);
					checkExc();
					putGpr(ins.id, 0);
				}

			case SsaOp.SET_PROP_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
				var cnt = Mem.getI32(ic, Val.PIC_COUNT);
				if (cnt >= 1 && cnt <= 4) {
					var objR = getGpr(ins.a, 0);
					var valR = getGpr(ins.b, 1);
					var slow = a.newLabel(), done = a.newLabel();
					checkTag(objR, 4); // T_OBJ (-4)
					a.bcond(Asm.NE, slow);
					a.logicI(0, true, 16, objR, -1, 0xFFFF); // x16 = Obj*
					a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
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
						if (sid < 4096) a.cmpI(false, 17, sid);
						else { a.movI(false, 2, sid, 0); a.cmpR(false, 17, 2); }
						a.bcond(Asm.NE, nextW);
						if (ft == Val.Heap.FT_INT) {
							a.movI(true, 17, 0, 0xFFFF0000); a.cmpR(true, valR, 17); a.bcond(Asm.LO, slow);
						} else if (ft > 0) {
							a.asrI(true, 2, valR, 48); a.cmnI(true, 2, 4); a.bcond(Asm.NE, slow);
							a.logicI(0, true, 2, valR, -1, 0xFFFF);
							a.ldst(true, 4, false, false, 17, 2, Val.OBJ_SHAPE_ID);
							if (ft < 4096) a.cmpI(false, 17, ft);
							else { a.movI(false, 2, ft, 0); a.cmpR(false, 17, 2); }
							a.bcond(Asm.NE, slow);
						}
						if (sl < Val.OBJ_INLINE_N) {
							str64(valR, 16, Val.OBJ_INLINE + sl * 8);
						} else {
							ldr64(2, 16, Val.OBJ_OVERFLOW);
							str64(valR, 2, (sl - Val.OBJ_INLINE_N) * 8);
						}
						if (!dstSh.isNull()) {
							movPtr(2, dstSh);
							str64(2, 16, Val.OBJ_SHAPE);
							var dsid = Mem.getI32(dstSh, Val.SH_ID);
							movI64(2, (dsid : I64));
							a.ldst(false, 4, false, false, 2, 16, Val.OBJ_SHAPE_ID);
						}
						emitWb(16, ins.b);
						a.bLabel(done);
						a.bind(nextW);
					}
					a.bLabel(slow);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						movPtr(1, ic);
						getGprIn(ins.b, 2);
						callHelper(JitA64.H_SET_PROP);
						checkExc();
						a.bLabel(done);
					});
				} else {
					getGprIn(ins.a, 0);
					movPtr(1, ic);
					getGprIn(ins.b, 2);
					callHelper(JitA64.H_SET_PROP);
					checkExc();
				}

			case SsaOp.GET_ELEM_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var eic = ip.elemIcs.add(ins.imm * Val.EIC_SIZE);
				var kinds = Mem.getI32(eic, Val.EIC_KINDS);
				if (kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0) {
					var d = dstGpr(ins.id, 0);
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					checkTag(0, 5); a.bcond(Asm.NE, slow); // T_ARR (-5)
					var idxOk = a.newLabel();
					cmpTint(1); a.bcond(Asm.HS, idxOk);
					cmpTmin(1); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, 1);
					#if (helder.os == "macos")
					fjcvtzs(1, Asm.D0); a.bcond(Asm.NE, slow);
					#else
					a.fcvtzs(false, 1, Asm.D0);
					a.scvtf(false, 1, 1);
					a.fcmp(Asm.D0, 1); a.bcond(Asm.NE, slow);
					#end
					a.bind(idxOk);
					a.logicI(0, true, 16, 0, -1, 0xFFFF); // x16 = Arr*
					a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
					a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow); // unsigned idx >= len
					a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
					ldr64(16, 16, Val.ARR_DATA);
					var notInt = a.newLabel(), notVal = a.newLabel();
					a.cbz(false, 17, notInt, true); // kind != ELEM_INT(0)
					a.ldstR(true, 4, false, false, d, 16, 1, true, 6);
					boxIntTag(d, d);
					a.bLabel(done);
					a.bind(notInt);
					a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.HI, notVal); // ELEM_DBL(1) or ELEM_VAL(2)
					a.ldstR(true, 8, false, true, d, 16, 1, true, 6);
					a.bLabel(done);
					a.bind(notVal);
					var isHi = a.newLabel();
					a.cmpI(false, 17, Val.ELEM_HOLEY_INT); a.bcond(Asm.EQ, isHi);
					a.cmpI(false, 17, Val.ELEM_HOLEY_DBL); a.bcond(Asm.HI, slow); // ELEM_HOLEY(3) or ELEM_HOLEY_DBL(4)
					a.ldstR(true, 8, false, true, 17, 16, 1, true, 6);
					movI64(2, Val.HOLE());
					a.cmpR(true, 17, 2); a.bcond(Asm.EQ, slow);
					a.movR(true, d, 17);
					a.bLabel(done);
					// ELEM_HOLEY_INT (a hole goes the slow way)
					a.bind(isHi);
					a.ldstR(true, 4, false, false, 17, 16, 1, true, 6);
					a.movI(false, 2, 0x80000000, 0);
					a.cmpR(false, 17, 2); a.bcond(Asm.EQ, slow);
					boxIntTag(d, 17);
					a.bind(done);
					putGpr(ins.id, d);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						getGprIn(ins.b, 1);
						movPtr(2, eic);
						callHelper(JitA64.H_GET_ELEM);
						checkExc();
						if (d != 0) a.movR(true, d, 0);
						a.bLabel(done);
					});
				} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
					var d = dstGpr(ins.id, 0);
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					checkTag(0, 4); a.bcond(Asm.NE, slow); // T_OBJ (-4)
					cmpTint(1); a.bcond(Asm.LO, slow); // idx must be INT
					a.logicI(0, true, 16, 0, -1, 0xFFFF); // x16 = Obj*
					a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
					a.cbz(false, 17, slow, true); // must be dict mode (sid == 0)
					a.ldst(true, 4, false, false, 17, 16, Val.OBJ_CAP);
					a.tbz(17, 30, slow, true); // proto obj -> slow
					a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow); // idx >=u elemsCap
					ldr64(16, 16, Val.OBJ_OVERFLOW);
					a.ldstR(true, 8, false, true, 17, 16, 1, true, 6);
					movI64(2, Val.HOLE());
					a.cmpR(true, 17, 2); a.bcond(Asm.EQ, slow);
					a.movR(true, d, 17);
					a.bind(done);
					putGpr(ins.id, d);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						getGprIn(ins.b, 1);
						movPtr(2, eic);
						callHelper(JitA64.H_GET_ELEM);
						checkExc();
						if (d != 0) a.movR(true, d, 0);
						a.bLabel(done);
					});
				} else {
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					movPtr(2, eic);
					callHelper(JitA64.H_GET_ELEM);
					checkExc();
					putGpr(ins.id, 0);
				}

			case SsaOp.SET_ELEM_IC:
				var ip = ins.icProto != null ? ins.icProto : p;
				var eic = ip.elemIcs.add(ins.imm * Val.EIC_SIZE);
				var kinds = Mem.getI32(eic, Val.EIC_KINDS);
				if (kinds != 0 && (kinds & Val.EIC_BIT_OBJ) == 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					getGprIn(ins.c, 2);
					checkTag(0, 5); a.bcond(Asm.NE, slow); // T_ARR (-5)
					var idxOk = a.newLabel();
					cmpTint(1); a.bcond(Asm.HS, idxOk);
					cmpTmin(1); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, 1);
					#if (helder.os == "macos")
					fjcvtzs(1, Asm.D0); a.bcond(Asm.NE, slow);
					#else
					a.fcvtzs(false, 1, Asm.D0);
					a.scvtf(false, 1, 1);
					a.fcmp(Asm.D0, 1); a.bcond(Asm.NE, slow);
					#end
					a.bind(idxOk);
					a.logicI(0, true, 16, 0, -1, 0xFFFF); // x16 = Arr*
					a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
					var inBounds = a.newLabel();
					a.cmpR(false, 1, 17); a.bcond(Asm.LO, inBounds);
					// Append fast path: idx == len && len < cap
					a.bcond(Asm.NE, slow);
					a.ldst(true, 4, false, false, 3, 16, Val.ARR_CAP);
					a.cmpR(false, 17, 3); a.bcond(Asm.HS, slow);
					a.ldst(true, 4, false, false, 3, 16, Val.ARR_KIND);
					ldr64(4, 16, Val.ARR_DATA);
					var appNotInt = a.newLabel();
					a.cbz(false, 3, appNotInt, true);
					a.movI(true, 5, 0, 0xFFFF0000);
					a.cmpR(true, 2, 5); a.bcond(Asm.LO, slow);
					a.ldstR(false, 4, false, false, 2, 4, 1, true, 6);
					a.addSubI(0, false, 17, 17, 1);
					a.ldst(false, 4, false, false, 17, 16, Val.ARR_LEN);
					a.bLabel(done);
					a.bind(appNotInt);
					var appNotHi = a.newLabel();
					a.cmpI(false, 3, Val.ELEM_HOLEY_INT); a.bcond(Asm.NE, appNotHi);
					a.movI(true, 5, 0, 0xFFFF0000);
					a.cmpR(true, 2, 5); a.bcond(Asm.LO, slow);
					a.movI(false, 5, 0x80000000, 0);
					a.cmpR(false, 2, 5); a.bcond(Asm.EQ, slow); // HOLE_I32: a transition
					a.ldstR(false, 4, false, false, 2, 4, 1, true, 6);
					a.addSubI(0, false, 17, 17, 1);
					a.ldst(false, 4, false, false, 17, 16, Val.ARR_LEN);
					a.bLabel(done);
					a.bind(appNotHi);
					a.cmpI(false, 3, Val.ELEM_VAL); a.bcond(Asm.LO, slow);
					a.cmpI(false, 3, Val.ELEM_HOLEY); a.bcond(Asm.HI, slow);
					a.ldstR(false, 8, false, true, 2, 4, 1, true, 6);
					a.addSubI(0, false, 17, 17, 1);
					a.ldst(false, 4, false, false, 17, 16, Val.ARR_LEN);
					emitWb(16, ins.c);
					a.bLabel(done);

					a.bind(inBounds);
					a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
					ldr64(4, 16, Val.ARR_DATA);
					var notInt = a.newLabel(), notVal = a.newLabel();
					a.cbz(false, 17, notInt, true); // kind != ELEM_INT(0)
					a.movI(true, 5, 0, 0xFFFF0000);
					a.cmpR(true, 2, 5); a.bcond(Asm.LO, slow);
					a.ldstR(false, 4, false, false, 2, 4, 1, true, 6);
					a.bLabel(done);
					a.bind(notInt);
					var notHoley = a.newLabel();
					a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.LO, notVal); // ELEM_DBL(1)
					a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.HI, notHoley); // accept ELEM_VAL(2) & ELEM_HOLEY(3)
					a.ldstR(false, 8, false, true, 2, 4, 1, true, 6);
					emitWb(16, ins.c);
					a.bLabel(done);
					a.bind(notHoley);
					var notHi = a.newLabel();
					a.cmpI(false, 17, Val.ELEM_HOLEY_INT); a.bcond(Asm.NE, notHi);
					a.movI(true, 5, 0, 0xFFFF0000);
					a.cmpR(true, 2, 5); a.bcond(Asm.LO, slow);
					a.movI(false, 5, 0x80000000, 0);
					a.cmpR(false, 2, 5); a.bcond(Asm.EQ, slow); // HOLE_I32: a transition
					a.ldstR(false, 4, false, false, 2, 4, 1, true, 6);
					a.bLabel(done);
					a.bind(notHi);
					a.cmpI(false, 17, Val.ELEM_HOLEY_DBL); a.bcond(Asm.NE, slow);
					var hdNonDbl = a.newLabel();
					cmpTmin(2); a.bcond(Asm.HS, hdNonDbl);
					a.ldstR(false, 8, false, true, 2, 4, 1, true, 6);
					a.bLabel(done);
					a.bind(hdNonDbl);
					a.movI(false, 5, Val.ELEM_HOLEY, 0);
					a.ldst(false, 4, false, false, 5, 16, Val.ARR_KIND);
					a.ldstR(false, 8, false, true, 2, 4, 1, true, 6);
					emitWb(16, ins.c);
					a.bLabel(done);
					a.bind(notVal);
					// ELEM_DBL(1): accept F64 (< R_TMIN) or INT (>= R_TINT, converted via scvtf)
					var dblInt = a.newLabel();
					cmpTmin(2); a.bcond(Asm.HS, dblInt);
					a.ldstR(false, 8, false, true, 2, 4, 1, true, 6);
					a.bLabel(done);
					a.bind(dblInt);
					a.movI(true, 5, 0, 0xFFFF0000);
					a.cmpR(true, 2, 5); a.bcond(Asm.LO, slow);
					a.scvtf(false, Asm.D0, 2);
					strDR(Asm.D0, 4, 1);
					a.bLabel(done);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						getGprIn(ins.b, 1);
						getGprIn(ins.c, 2);
						movPtr(3, eic);
						callHelper(JitA64.H_SET_ELEM);
						checkExc();
						a.bLabel(done);
					});
				} else if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
					var slow = a.newLabel(), done = a.newLabel();
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					getGprIn(ins.c, 2);
					checkTag(0, 4); a.bcond(Asm.NE, slow); // T_OBJ (-4)
					cmpTint(1); a.bcond(Asm.LO, slow); // idx must be INT
					a.logicI(0, true, 3, 0, -1, 0xFFFF); // x3 = Obj*
					a.ldst(true, 4, false, false, 17, 3, Val.OBJ_SHAPE_ID);
					a.cbz(false, 17, slow, true); // must be dict mode (sid == 0)
					a.ldst(true, 4, false, false, 17, 3, Val.OBJ_CAP);
					a.tbz(17, 30, slow, true); // proto obj -> slow
					a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow); // idx >=u elemsCap
					ldr64(16, 3, Val.OBJ_OVERFLOW);
					a.ldstR(false, 8, false, true, 2, 16, 1, true, 6);
					emitWb(3, ins.c);
					a.bind(done);
					cold.push(() -> {
						a.bind(slow);
						getGprIn(ins.a, 0);
						getGprIn(ins.b, 1);
						getGprIn(ins.c, 2);
						movPtr(3, eic);
						callHelper(JitA64.H_SET_ELEM);
						checkExc();
						a.bLabel(done);
					});
				} else {
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					getGprIn(ins.c, 2);
					movPtr(3, eic);
					callHelper(JitA64.H_SET_ELEM);
					checkExc();
				}

			case SsaOp.GET_LEN_IC:
				var r1 = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var notArr = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				a.asrI(true, 16, r1, 48);
				a.cmnI(true, 16, 5); // T_ARR (-5)
				a.bcond(Asm.NE, notArr);
				a.logicI(0, true, 16, r1, -1, 0xFFFF);
				a.ldst(true, 4, false, false, d, 16, Val.ARR_LEN);
				boxIntTag(d, d);
				a.bLabel(done);
				a.bind(notArr);
				a.cmnI(true, 16, 3); // T_STR (-3)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, r1, -1, 0xFFFF);
				a.ldst(true, 4, false, false, d, 16, Val.STR_LEN);
				boxIntTag(d, d);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					if (r1 != 0) a.movR(true, 0, r1);
					callHelper(JitA64.H_GET_LEN);
					checkExc();
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
				});

			case SsaOp.STR_ADD_INT:
				var d = dstGpr(ins.id, 0);
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				a.movI(false, 2, ins.imm, 0);
				callHelperPreserveCaller(JitA64.H_STR_ADD_INT);
				if (d != 0) a.movR(true, d, 0);
				putGpr(ins.id, d);

			case SsaOp.STR_ADD_STR:
				var d = dstGpr(ins.id, 0);
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				callHelperPreserveCaller(JitA64.H_STR_ADD_STR);
				if (d != 0) a.movR(true, d, 0);
				putGpr(ins.id, d);

			case SsaOp.BIN_VAL_HELPER:
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				callHelper(ins.imm);
				checkExc();
				putGpr(ins.id, 0);

			case SsaOp.UNARY_VAL_HELPER:
				getGprIn(ins.a, 0);
				callHelper(ins.imm);
				checkExc();
				putGpr(ins.id, 0);

			case SsaOp.REL_CMP_H:
				// both ints: a signed compare inline; anything else: H_REL_CMP (Rt.relCmp; -1 = exception)
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), done = a.newLabel();
				var cc = switch ins.imm { case SsaCmp.LT: Asm.LT; case SsaCmp.LTE: Asm.LE; case SsaCmp.GT: Asm.GT; case _: Asm.GE; };
				a.movI(true, 17, 0, 0xFFFF0000);
				a.cmpR(true, 0, 17); a.bcond(Asm.LO, slow);
				a.cmpR(true, 1, 17); a.bcond(Asm.LO, slow);
				a.cmpR(false, 0, 1); a.cset(false, d, cc);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					a.movI(false, 2, ins.imm, 0);
					callHelper(JitA64.H_REL_CMP);
					a.cmpI(false, 0, 0);
					a.bcond(Asm.LT, excTarget());
					if (d != 0) a.movR(false, d, 0);
					a.bLabel(done);
				});

			case SsaOp.LOOSE_EQ_H:
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var cc = ins.imm == 1 ? Asm.EQ : Asm.NE;
				var notBothInt = a.newLabel(), notBothNum = a.newLabel(), notBothObj = a.newLabel(), notANull = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				// Fast 0: both in the object family (FN/ARR/OBJ): identity. This op is chosen once the int
				// speculation deopted, so objects come first.
				if (!isBoxedInt(ins.a) && !isBoxedInt(ins.b)) {
					var notObjPair = a.newLabel();
					a.asrI(true, 16, 0, 48); a.addSubI(0, true, 16, 16, 6);
					a.cmpI(true, 16, 2); a.bcond(Asm.HI, notObjPair);
					a.asrI(true, 17, 1, 48); a.addSubI(0, true, 17, 17, 6);
					a.cmpI(true, 17, 2); a.bcond(Asm.HI, notObjPair);
					a.cmpR(true, 0, 1); a.cset(false, d, cc); a.bLabel(done);
					a.bind(notObjPair);
				}
				// Fast 1: both INT (>= TAG_INT)
				// (a side known to hold an int is not tested)
				a.movI(true, 17, 0, 0xFFFF0000);
				if (!isBoxedInt(ins.a)) { a.cmpR(true, 0, 17); a.bcond(Asm.LO, notBothInt); }
				if (!isBoxedInt(ins.b)) { a.cmpR(true, 1, 17); a.bcond(Asm.LO, notBothInt); }
				a.cmpR(false, 0, 1); a.cset(false, d, cc); a.bLabel(done);
				a.bind(notBothInt);
				// Fast 1b: both NUM (INT or DOUBLE: (< TAG_MIN) || (>= TAG_INT))
				var aIsDbl = a.newLabel(), aGotF = a.newLabel(), bIsDbl = a.newLabel(), bGotF = a.newLabel();
				a.movI(true, 16, 0, 0xFFF90000);
				a.cmpR(true, 0, 16); a.bcond(Asm.LO, aIsDbl);
				a.cmpR(true, 0, 17); a.bcond(Asm.LO, notBothNum);
				a.scvtf(false, 0, 0); a.bLabel(aGotF);
				a.bind(aIsDbl); a.fmovFromGpr(0, 0);
				a.bind(aGotF);
				a.cmpR(true, 1, 16); a.bcond(Asm.LO, bIsDbl);
				a.cmpR(true, 1, 17); a.bcond(Asm.LO, notBothNum);
				a.scvtf(false, 1, 1); a.bLabel(bGotF);
				a.bind(bIsDbl); a.fmovFromGpr(1, 1);
				a.bind(bGotF);
				a.fcmp(0, 1);
				a.cset(false, d, cc); // ARM64: EQ is Z==1 (false for NaN), NE is Z==0 (true for NaN) — exact IEEE754!
				a.bLabel(done);
				a.bind(notBothNum);
				// Fast 2: both in Object family (FN/ARR/OBJ: signed top16 + 6 <= 2 unsigned)
				a.asrI(true, 16, 0, 48); a.addSubI(0, true, 16, 16, 6);
				a.cmpI(true, 16, 2); a.bcond(Asm.HI, notBothObj);
				a.asrI(true, 17, 1, 48); a.addSubI(0, true, 17, 17, 6);
				a.cmpI(true, 17, 2); a.bcond(Asm.HI, notBothObj);
				a.cmpR(true, 0, 1); a.cset(false, d, cc); a.bLabel(done);
				a.bind(notBothObj);
				// Fast 3: either is null/undefined ((v - UNDEF) <= 1 unsigned)
				movI64(16, Val.UNDEF());
				a.addSubR(2, true, 17, 0, 16); a.cmpI(true, 17, 1); a.bcond(Asm.HI, notANull);
				a.addSubR(2, true, 17, 1, 16); a.cmpI(true, 17, 1);
				a.cset(false, d, ins.imm == 1 ? Asm.LS : Asm.HI); a.bLabel(done);
				a.bind(notANull);
				a.addSubR(2, true, 17, 1, 16); a.cmpI(true, 17, 1); a.bcond(Asm.HI, slow);
				a.movI(false, d, ins.imm == 1 ? 0 : 1, 0);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					callHelper(JitA64.H_LOOSE_EQ);
					a.cmpI(false, 0, 0);
					a.bcond(Asm.LT, excTarget());
					if (ins.imm == 0) {
						a.cmpI(false, 0, 0);
						a.cset(false, d, Asm.EQ);
					} else if (d != 0) {
						a.movR(false, d, 0);
					}
					a.bLabel(done);
				});

			case SsaOp.NEW_OBJ_H:
				var inlN = ins.imm == 2 || ins.imm == 8 ? ins.imm : 4;
				var allocSz = Val.objAllocSize(inlN);
				var rsh = inlN == 2 ? Heap.rootShape2 : (inlN == 8 ? Heap.rootShape8 : Heap.rootShape);
				var rsid = Mem.getI32(rsh, Val.SH_ID);
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), done = a.newLabel();
				ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
				a.pair(true, 0, 17, 16, 0, 0);
				a.addSubI(0, true, 1, 0, allocSz);
				a.cmpR(true, 1, 17);
				a.bcond(Asm.HI, slow);
				str64(1, 16, Val.HCTL_BUMP);
				a.movI(true, 17, allocSz, Val.GC_OBJ);
				str64(17, 0, 0);
				a.addSubI(0, true, 0, 0, Val.GC_HDR);
				a.movI(true, 16, rsid, 0); // OBJ_SHAPE_ID=rsid, OBJ_CAP=0 in one 64-bit store
				str64(16, 0, Val.OBJ_SHAPE_ID);
				movPtr(16, rsh);
				a.pair(false, 16, Asm.ZR, 0, Val.OBJ_SHAPE, 0); // STP rootShape, XZR -> OBJ_SHAPE + OBJ_OVERFLOW
				ldr64(16, R_HELP, JitA64.H_CONST_OBJ_PROTO * 8);
				str64(16, 0, Val.OBJ_PROTO);
				movI64(16, Val.TAG_OBJ());
				a.logicR(1, true, d, 0, 16);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					movI64(0, Rt.objProto);
					a.movI(false, 1, inlN, 0);
					callHelperPreserveCaller(JitA64.H_NEW_OBJ_N);
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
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
					ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
					a.pair(true, 0, 17, 16, 0, 0); // x0 = bump, x17 = limit
					a.addSubI(0, true, 1, 0, Val.GC_ARR_ALLOC);
					a.cmpR(true, 1, 17);
					a.bcond(Asm.HI, slow);
					str64(1, 16, Val.HCTL_BUMP);
					a.movI(true, 17, Val.GC_ARR_ALLOC, Val.GC_ARR);
					str64(17, 0, 0);
					a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = Arr*
					a.addSubI(0, true, 16, 0, Val.ARR_INLINE);
					ldr64(17, R_HELP, JitA64.H_CONST_ARR_PROTO * 8);
					a.pair(false, 16, 17, 0, Val.ARR_DATA, 0); // ARR_DATA + ARR_PROTO
					str64(Asm.ZR, 0, Val.ARR_PROPS);
					if (n == 0) {
						a.movI(true, 16, 0, Val.ARR_INLINE_INT_CAP);
						a.pair(false, 16, Asm.ZR, 0, Val.ARR_LEN, 0); // LEN+CAP + KIND=0+FLAGS=0
					} else if (allInt) {
						a.movI(true, 16, n, Val.ARR_INLINE_INT_CAP);
						a.pair(false, 16, Asm.ZR, 0, Val.ARR_LEN, 0);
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
							if (i + 3 < n && isConstI(ins.args[i]) && isConstI(ins.args[i + 1]) && isConstI(ins.args[i + 2]) && isConstI(ins.args[i + 3])) {
								a.movI(true, 16, constIVal(ins.args[i]), constIVal(ins.args[i + 1]));
								a.movI(true, 17, constIVal(ins.args[i + 2]), constIVal(ins.args[i + 3]));
								a.pair(false, 16, 17, 0, Val.ARR_INLINE + i * 4, 0);
								i += 4;
							} else if (i + 1 < n && isConstI(ins.args[i]) && isConstI(ins.args[i + 1])) {
								a.movI(true, 16, constIVal(ins.args[i]), constIVal(ins.args[i + 1]));
								str64(16, 0, Val.ARR_INLINE + i * 4);
								i += 2;
							} else {
								var r = getGpr(ins.args[i], 4);
								a.ldst(false, 4, false, false, r, 0, Val.ARR_INLINE + i * 4);
								i++;
							}
						}
					} else if (allDbl) {
						a.movI(true, 16, n, Val.ARR_INLINE_VAL_CAP);
						str64(16, 0, Val.ARR_LEN);
						a.movI(true, 16, Val.ELEM_DBL, 0);
						str64(16, 0, Val.ARR_KIND);
						for (i in 0...n) {
							var r = getGpr(ins.args[i], 4);
							str64(r, 0, Val.ARR_INLINE + i * 8);
						}
					} else if (n == 1) {
						var r = getGpr(ins.args[0], 4);
						var notInt = a.newLabel(), isVal = a.newLabel(), elemDone = a.newLabel();
						cmpTint(r); a.bcond(Asm.LO, notInt);
						a.movI(true, 16, 1, Val.ARR_INLINE_INT_CAP);
						str64(16, 0, Val.ARR_LEN);
						str64(Asm.ZR, 0, Val.ARR_KIND);
						a.ldst(false, 4, false, false, r, 0, Val.ARR_INLINE);
						a.bLabel(elemDone);
						a.bind(notInt);
						a.movI(true, 16, 1, Val.ARR_INLINE_VAL_CAP);
						str64(16, 0, Val.ARR_LEN);
						str64(r, 0, Val.ARR_INLINE);
						cmpTmin(r); a.bcond(Asm.HS, isVal);
						a.movI(true, 16, Val.ELEM_DBL, 0);
						str64(16, 0, Val.ARR_KIND);
						a.bLabel(elemDone);
						a.bind(isVal);
						a.movI(true, 16, Val.ELEM_VAL, 0);
						str64(16, 0, Val.ARR_KIND);
						a.bind(elemDone);
					} else {
						a.movI(true, 16, n, Val.ARR_INLINE_VAL_CAP);
						str64(16, 0, Val.ARR_LEN);
						a.movI(true, 16, Val.ELEM_VAL, 0);
						str64(16, 0, Val.ARR_KIND);
						for (i in 0...n) {
							var r = getGpr(ins.args[i], 4);
							str64(r, 0, Val.ARR_INLINE + i * 8);
						}
					}
					movI64(16, Val.TAG_ARR());
					a.logicR(1, true, 0, 0, 16);
					a.bind(done);
					putGpr(ins.id, 0);
					cold.push(() -> {
						a.bind(slow);
						var ab = n > 0 ? ((n * 8 + 15) & ~15) : 0;
						if (ab > 0) {
							subSp(ab);
							for (i in 0...n) {
								getGprIn(ins.args[i], 4);
								if (fn.insts[ins.args[i]].rep == SsaRep.I32) {
									a.movR(false, 4, 4);
									boxIntTag(4, 4);
								}
								str64(4, Asm.SP, i * 8);
							}
							a.movSp(0, Asm.SP);
						} else {
							a.movI(true, 0, 0, 0);
						}
						a.movI(false, 1, n, 0);
						callHelperPreserveCaller(JitA64.H_NEW_ARR);
						if (ab > 0) addSp(ab);
						a.bLabel(done);
					});
				} else {
					var ab = n > 0 ? ((n * 8 + 15) & ~15) : 0;
					if (ab > 0) {
						subSp(ab);
						for (i in 0...n) {
							getGprIn(ins.args[i], 4);
							str64(4, Asm.SP, i * 8);
						}
						a.movSp(0, Asm.SP);
					} else {
						a.movI(true, 0, 0, 0);
					}
					a.movI(false, 1, n, 0);
					callHelper(JitA64.H_NEW_ARR);
					if (ab > 0) addSp(ab);
					putGpr(ins.id, 0);
				}

			case SsaOp.CALL_NEW_IC:
				emitCallNew(ins);

			case SsaOp.ALLOC_CTOR_OBJ:
				// Guard newTarget (ins.a) is T_FN with marked ctorProto (else deopt!); bump-alloc Obj (cold H_NEW_OBJ on full!)
				var d = dstGpr(ins.id, 0);
				var deopt = deoptLabels[ins.deoptId];
				var slowAlloc = a.newLabel(), done = a.newLabel(), generic = a.newLabel();
				var ntConst = constFnOf(ins.a);
				var known = knownCtorProto != (0 : I64);
				if (known) {
					ldrConst(2, knownCtorProto); // x2 = ctorProto Val, as the guard just checked
				} else {
					if (ntConst != (0 : I64)) {
						Gc.jitPinnedVals.push(ntConst);
						ldrConst(16, Val.asPtr(ntConst).toI64()); // ntFn*
					} else {
						var ntR = getGpr(ins.a, 0);
						checkTag(ntR, 6); a.bcond(Asm.NE, deopt);
						a.logicI(0, true, 16, ntR, -1, 0xFFFF); // ntFn*
					}
					ldr64(2, 16, Val.FN_CTOR_PROTO); // x2 = ctorProto Val
				}
				var hint = known ? knownCtorProto : SsaOp.ctorProtoHint(fn, ins);
				var rsh = SsaOp.ctorRootShape(hint);
				if (!rsh.isNull() && ins.imm != 0 && Mem.getI32(rsh, Val.SH_ID) != ins.imm) rsh = Ptr.nil();
				var sz = rsh.isNull() ? 0 : Mem.getI32(rsh, Val.SH_ALLOC_SZ);
				if (!rsh.isNull() && sz < 4096) {
					// The prototype seen when compiling, and its root shape: when both still hold, size, shape id and
					// shape are constants. Checked here, so nothing is assumed of the code before. x2 stays ctorProto.
					if (!known) {
						ldrConst(3, hint);
						a.cmpR(true, 2, 3);
						a.bcond(Asm.NE, generic);
					}
					ldrConst(3, Val.asPtr(hint).toI64());
					ldr64(4, 3, Val.OBJ_OVERFLOW); // x4 = rootShape*
					ldrConst(3, rsh.toI64());
					a.cmpR(true, 4, 3);
					a.bcond(Asm.NE, generic);
					ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
					a.pair(true, 0, 3, 16, 0, 0);
					a.addSubI(0, true, 1, 0, sz);
					a.cmpR(true, 1, 3);
					a.bcond(Asm.HI, slowAlloc);
					str64(1, 16, Val.HCTL_BUMP);
					ldrConst(5, (sz : I64) | ((Val.GC_OBJ : I64) << 32)); // header: size, kind GC_OBJ, mark 0, flags 0
					str64(5, 0, 0);
					a.movI(false, 3, Mem.getI32(rsh, Val.SH_ID), 0);
					str64(3, 0, Val.GC_HDR + Val.OBJ_SHAPE_ID); // OBJ_SHAPE_ID=sid, OBJ_CAP=0 in one 64-bit store
					a.pair(false, 4, Asm.ZR, 0, Val.GC_HDR + Val.OBJ_SHAPE, 0); // STP rootShape, XZR -> OBJ_SHAPE + OBJ_OVERFLOW
					str64(2, 0, Val.GC_HDR + Val.OBJ_PROTO);
					ldrConst(16, Val.TAG_OBJ() + (Val.GC_HDR : I64));
					a.addSubR(0, true, d, 0, 16);
					a.bind(done);
					putGpr(ins.id, d);
				}
				// Any prototype: read its root shape (x2 = ctorProto Val)
				// (a prototype not made yet: H_NEW_CTOR_OBJ makes it, unless a root shape was promised)
				var lazyProto = known || ins.imm != 0 ? deopt : a.newLabel();
				var emitGeneric = () -> {
					a.bind(generic);
					checkTag(2, 4); a.bcond(Asm.NE, lazyProto);
					a.logicI(0, true, 16, 2, -1, 0xFFFF); // protoObj*
					a.ldst(true, 4, false, false, 3, 16, Val.OBJ_SHAPE_ID);
					a.cbz(false, 3, deopt, true); // sid != 0 -> not yet marked -> deopt
					ldr64(4, 16, Val.OBJ_OVERFLOW); // x4 = rootShape*
					a.cbz(true, 4, deopt);
					// imm: the root shape it promised (SsaOpt dropped a shape guard on that)
					if (ins.imm != 0) {
						a.ldst(true, 4, false, false, 3, 4, Val.SH_ID);
						a.movI(false, 5, ins.imm, 0);
						a.cmpR(false, 3, 5);
						a.bcond(Asm.NE, deopt);
					}
					// Inline bump-pointer allocate Obj (x4 = rootShape*, size = [x4 + SH_ALLOC_SZ])
					ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
					a.pair(true, 0, 3, 16, 0, 0);
					a.ldst(true, 4, false, false, 5, 4, Val.SH_ALLOC_SZ);
					a.addSubR(0, true, 1, 0, 5);
					a.cmpR(true, 1, 3);
					a.bcond(Asm.HI, slowAlloc);
					str64(1, 16, Val.HCTL_BUMP);
					a.logicI(1, true, 5, 5, 0, 1); // | GC_OBJ << 32: kind GC_OBJ, mark 0, flags 0
					str64(5, 0, 0);
					a.ldst(true, 4, false, false, 3, 4, Val.SH_ID);
					str64(3, 0, Val.GC_HDR + Val.OBJ_SHAPE_ID); // OBJ_SHAPE_ID=sid, OBJ_CAP=0 in one 64-bit store
					a.pair(false, 4, Asm.ZR, 0, Val.GC_HDR + Val.OBJ_SHAPE, 0); // STP rootShape, XZR -> OBJ_SHAPE + OBJ_OVERFLOW
					str64(2, 0, Val.GC_HDR + Val.OBJ_PROTO);
					ldrConst(16, Val.TAG_OBJ() + (Val.GC_HDR : I64));
					a.addSubR(0, true, d, 0, 16);
				};
				if (rsh.isNull() || sz >= 4096) {
					emitGeneric();
					a.bind(done);
					putGpr(ins.id, d);
				} else {
					cold.push(() -> {
						emitGeneric();
						a.bLabel(done);
					});
				}
				cold.push(() -> {
					a.bind(slowAlloc);
					a.movR(true, 0, 2); // x0 = ctorProto Val
					callHelperPreserveCaller(JitA64.H_NEW_OBJ);
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
				});
				if (lazyProto != deopt) cold.push(() -> {
					a.bind(lazyProto);
					if (ntConst != (0 : I64)) ldrConst(0, ntConst);
					else { var ntR = getGpr(ins.a, 0); if (ntR != 0) a.movR(true, 0, ntR); }
					callHelperPreserveCaller(JitA64.H_NEW_CTOR_OBJ); // x0 = new.target
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
				});

			case SsaOp.CTOR_RET_SEL:
				var rRet = getGpr(ins.a, 0);
				var rInst = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				a.asrI(true, 16, rRet, 48);
				a.addSubI(0, true, 16, 16, 6); // FN=-6->0, ARR=-5->1, OBJ=-4->2
				a.cmpI(true, 16, 2);
				a.csel(true, d, rRet, rInst, Asm.LS);
				putGpr(ins.id, d);

			case SsaOp.INSTANCEOF_FAST:
				var d = dstGpr(ins.id, 0);
				var retF = a.newLabel(), retT = a.newLabel(), done = a.newLabel();
				emitInstanceof(ins, retT, retF);
				a.bind(retT);
				a.movI(false, d, 1, 0);
				a.bLabel(done);
				a.bind(retF);
				a.movI(false, d, 0, 0);
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.RX_EXEC_FAST:
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				callHelper(JitA64.H_RX_EXEC);
				checkExc();
				putGpr(ins.id, 0);

			case SsaOp.STR_REPLACE_FAST:
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				getGprIn(ins.c, 2);
				callHelper(JitA64.H_STR_REPLACE);
				checkExc();
				putGpr(ins.id, 0);

			case SsaOp.STR_ADD3:
				var d = dstGpr(ins.id, 0);
				getGprIn(ins.a, 0);
				getGprIn(ins.b, 1);
				getGprIn(ins.c, 2);
				callHelperPreserveCaller(JitA64.H_STR_ADD3);
				checkExc();
				if (d != 0) a.movR(true, d, 0);
				putGpr(ins.id, d);

			case SsaOp.ARR_PUSH_FAST:
				var arrR = getGpr(ins.a, 0);
				var valR = getGpr(ins.b, 1);
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), done = a.newLabel(), notInt = a.newLabel(), notVal = a.newLabel();
				checkTag(arrR, 5); // T_ARR (-5)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, arrR, -1, 0xFFFF); // x16 = Arr*
				a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldst(true, 4, false, false, 3, 16, Val.ARR_CAP);
				a.cmpR(false, 2, 3);
				a.bcond(Asm.HS, slow);
				a.ldst(true, 4, false, false, 3, 16, Val.ARR_KIND);
				ldr64(4, 16, Val.ARR_DATA);
				a.cbz(false, 3, notInt, true); // kind != ELEM_INT(0)
				var firstPush = a.newLabel();
				cmpTint(valR);
				a.bcond(Asm.LO, firstPush);
				a.ldstR(false, 4, false, false, valR, 4, 2, true, 6);
				a.addSubI(0, false, d, 2, 1);
				a.ldst(false, 4, false, false, d, 16, Val.ARR_LEN);
				a.bLabel(done);
				a.bind(notInt);
				a.cmpI(false, 3, Val.ELEM_VAL);
				a.bcond(Asm.NE, notVal);
				a.ldstR(false, 8, false, true, valR, 4, 2, true, 6);
				a.addSubI(0, false, d, 2, 1);
				a.ldst(false, 4, false, false, d, 16, Val.ARR_LEN);
				emitWb(16, ins.b);
				a.bLabel(done);
				a.bind(notVal);
				a.cmpI(false, 3, Val.ELEM_DBL);
				a.bcond(Asm.NE, slow);
				cmpTmin(valR);
				a.bcond(Asm.HS, slow);
				a.ldstR(false, 8, false, true, valR, 4, 2, true, 6);
				a.addSubI(0, false, d, 2, 1);
				a.ldst(false, 4, false, false, d, 16, Val.ARR_LEN);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					// The first element of an empty int array in its inline storage, not an int: the array takes
					// that element's kind (Heap.arrPush's transition). x16 = Arr*, w2 = len, x4 = data.
					a.bind(firstPush);
					a.cbz(false, 2, slow, true);
					a.addSubI(0, true, 17, 16, Val.ARR_INLINE);
					a.cmpR(true, 4, 17);
					a.bcond(Asm.NE, slow);
					a.movI(false, 3, Val.ARR_INLINE_VAL_CAP, 0);
					a.ldst(false, 4, false, false, 3, 16, Val.ARR_CAP);
					a.ldst(false, 8, false, true, valR, 17, 0);
					var isVal = a.newLabel();
					cmpTmin(valR);
					a.bcond(Asm.HS, isVal);
					a.movI(false, 3, Val.ELEM_DBL, 0);
					a.ldst(false, 4, false, false, 3, 16, Val.ARR_KIND);
					a.movI(false, d, 1, 0);
					a.ldst(false, 4, false, false, d, 16, Val.ARR_LEN);
					a.bLabel(done);
					a.bind(isVal);
					a.movI(false, 3, Val.ELEM_VAL, 0);
					a.ldst(false, 4, false, false, 3, 16, Val.ARR_KIND);
					a.movI(false, d, 1, 0);
					a.ldst(false, 4, false, false, d, 16, Val.ARR_LEN);
					emitWb(16, ins.b);
					a.bLabel(done);
					a.bind(slow);
					getGprIn(ins.a, 0);
					getGprIn(ins.b, 1);
					callHelperPreserveCaller(JitA64.H_ARR_PUSH);
					a.movR(false, d, 0);
					a.bLabel(done);
				});

			case SsaOp.ARR_POP_FAST:
				var arrR = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), done = a.newLabel(), notInt = a.newLabel();
				checkTag(arrR, 5); // T_ARR (-5)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, arrR, -1, 0xFFFF); // x16 = Arr*
				a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
				a.cbz(false, 2, slow);
				a.ldst(true, 4, false, false, 3, 16, Val.ARR_KIND);
				ldr64(4, 16, Val.ARR_DATA);
				a.addSubI(2, false, 2, 2, 1); // len - 1
				a.cbz(false, 3, notInt, true); // kind != ELEM_INT(0)
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldstR(true, 4, false, false, d, 4, 2, true, 6);
				boxIntTag(d, d);
				a.bLabel(done);
				a.bind(notInt);
				a.cmpI(false, 3, Val.ELEM_VAL);
				a.bcond(Asm.HI, slow); // accept ELEM_DBL(1) and ELEM_VAL(2)!
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldstR(true, 8, false, true, d, 4, 2, true, 6);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					getGprIn(ins.a, 0);
					callHelperPreserveCaller(JitA64.H_ARR_POP);
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
				});

			case SsaOp.LOAD_UPVAL:
				var d = dstGpr(ins.id, 0);
				if (ins.a >= 0) {
					a.logicI(0, true, 16, getGpr(ins.a, 16), -1, 0xFFFF); // Fn*
					ldr64(16, 16, Val.FN_UPVALS);
				} else ldr64(16, R_FN, Val.FN_UPVALS);
				ldr64(16, 16, ins.imm * 8);
				ldr64(d, 16, 0);
				putGpr(ins.id, d);

			case SsaOp.VIRTUAL_ARGS:
				var d = dstGpr(ins.id, 0);
				movI64(d, Val.UNDEF());
				putGpr(ins.id, d);

			case SsaOp.ARGS_LEN:
				var d = dstGpr(ins.id, 0);
				a.ldst(true, 4, false, false, d, R_REGS, p.vaLenReg * 8);
				putGpr(ins.id, d);

			case SsaOp.ARGS_GET:
				var ri = getGpr(ins.a, 0);
				var d = dstGpr(ins.id, 0);
				var oob = a.newLabel(), done = a.newLabel();
				a.ldst(true, 4, false, false, 16, R_REGS, p.vaLenReg * 8);
				a.cmpR(false, ri, 16);
				a.bcond(Asm.HS, oob);
				a.addSubI(0, true, 16, R_REGS, p.vaBaseReg * 8);
				a.ldstR(true, 8, false, true, d, 16, ri, true, 6);
				a.bLabel(done);
				a.bind(oob);
				movI64(d, Val.UNDEF());
				a.bind(done);
				putGpr(ins.id, d);

			case SsaOp.STORE_UPVAL:
				var rv = getGpr(ins.a, 0);
				if (ins.b >= 0) {
					a.logicI(0, true, 16, getGpr(ins.b, 16), -1, 0xFFFF); // Fn*
					ldr64(16, 16, Val.FN_UPVALS);
				} else ldr64(16, R_FN, Val.FN_UPVALS);
				ldr64(16, 16, ins.imm * 8);
				str64(rv, 16, 0);
				emitWb(16, ins.a);

			case SsaOp.NEW_CELL_H:
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), done = a.newLabel();
				ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
				a.pair(true, 0, 17, 16, 0, 0); // x0 = bump, x17 = limit
				a.addSubI(0, true, 1, 0, Val.GC_CELL_ALLOC);
				a.cmpR(true, 1, 17);
				a.bcond(Asm.HI, slow);
				str64(1, 16, Val.HCTL_BUMP);
				a.movI(true, 17, Val.GC_CELL_ALLOC, Val.GC_CELL);
				str64(17, 0, 0);
				var rv = getGpr(ins.a, 17);
				str64(rv, 0, Val.GC_HDR);
				a.addSubI(0, true, 0, 0, Val.GC_HDR);
				movI64(16, Val.TAG_CELL());
				a.logicR(1, true, d, 0, 16);
				a.bind(done);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					getGprIn(ins.a, 0);
					callHelperPreserveCaller(JitA64.H_NEW_CELL);
					if (d != 0) a.movR(true, d, 0);
					a.bLabel(done);
				});

			case SsaOp.LOAD_CELL:
				var rc = getGpr(ins.a, 1);
				a.logicI(0, true, 1, rc, -1, 0xFFFF); // Cell*
				var d = dstGpr(ins.id, 0);
				ldr64(d, 1, 0);
				putGpr(ins.id, d);

			case SsaOp.STORE_CELL:
				var rc = getGpr(ins.a, 1);
				a.logicI(0, true, 1, rc, -1, 0xFFFF); // Cell*
				var rv = getGpr(ins.b, 2);
				str64(rv, 1, 0);
				emitWb(1, ins.b, ins.a, rv);

			case SsaOp.CLOSURE_H:
				// Vm.makeClosure: Fn + upvals in one bump (cold H_NEW_CLOSURE), then the upvals: the
				// captured cells (ins.args, all proven cells) and this function's own upvals
				var childP = Ir.protos[ins.imm];
				var nup = childP.closureVars.length;
				var upvAlloc = nup > 0 ? Val.GC_HDR + nup * 8 : 0;
				var allocSz = Val.GC_FN_ALLOC + upvAlloc;
				var d = dstGpr(ins.id, 0);
				var slow = a.newLabel(), fill = a.newLabel();
				if (allocSz < 4096) {
					ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
					a.pair(true, 0, 17, 16, 0, 0); // x0 = bump, x17 = limit
					a.addSubI(0, true, 1, 0, allocSz);
					a.cmpR(true, 1, 17);
					a.bcond(Asm.HI, slow);
					str64(1, 16, Val.HCTL_BUMP);
					a.movI(true, 17, Val.GC_FN_ALLOC, Val.GC_FN);
					str64(17, 0, 0);
					a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = Fn*
					a.movI(true, 16, ins.imm, childP.argCount); // FN_PROTO_ID | (FN_ARITY << 32)
					str64(16, 0, Val.FN_PROTO_ID);
					movPtr(16, childP.meta);
					str64(16, 0, Val.FN_META);
					str64(Asm.ZR, 0, Val.FN_PROPS);
					str64(Asm.ZR, 0, Val.FN_CTOR_SHAPE);
					movI64(16, Val.NULL());
					str64(16, 0, Val.FN_CTOR_PROTO);
					str64(16, 0, Val.FN_PROTO);
					str64(16, 0, Val.FN_HOME);
					if (nup > 0) {
						a.addSubI(0, true, 3, 0, Val.FN_SIZE); // x3 = upvals header
						a.movI(true, 17, upvAlloc, Val.GC_UPVALS);
						str64(17, 3, 0);
						a.addSubI(0, true, 3, 3, Val.GC_HDR); // x3 = upvals
						str64(3, 0, Val.FN_UPVALS);
					} else {
						str64(Asm.ZR, 0, Val.FN_UPVALS);
					}
				} else {
					a.bLabel(slow);
				}
				a.bind(fill);
				var k = 0;
				var parentLoaded = false;
				for (i in 0...nup) {
					var cv = childP.closureVars[i];
					if (cv.isLocal) {
						var r = getGpr(ins.args[k++], 16);
						a.logicI(0, true, 16, r, -1, 0xFFFF); // Cell*
					} else {
						if (!parentLoaded) { ldr64(4, R_FN, Val.FN_UPVALS); parentLoaded = true; }
						ldr64(16, 4, cv.varIdx * 8);
					}
					str64(16, 3, i * 8);
				}
				movI64(16, Val.TAG_FN());
				a.logicR(1, true, d, 0, 16);
				putGpr(ins.id, d);
				cold.push(() -> {
					a.bind(slow);
					a.movI(false, 0, ins.imm, 0);
					callHelperPreserveCaller(JitA64.H_NEW_CLOSURE);
					a.logicI(0, true, 0, 0, -1, 0xFFFF); // Fn*
					if (nup > 0) ldr64(3, 0, Val.FN_UPVALS);
					a.bLabel(fill);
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
				// Guard callee (ins.a) is T_FN with FN_PROTO_ID == tpid -> x1 = Fn*
				getGprIn(ins.a, 1);
				checkTag(1, 6); a.bcond(Asm.NE, slow);
				a.logicI(0, true, 1, 1, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
				if (tpid < 4096) a.cmpI(false, 16, tpid);
				else { a.movI(false, 17, tpid, 0); a.cmpR(false, 16, 17); }
				a.bcond(Asm.NE, slow);
				// Guard newTarget (ins.b) is T_FN -> x5 = ntVal, x3 = ntFn*
				getGprIn(ins.b, 5);
				checkTag(5, 6); a.bcond(Asm.NE, slow);
				a.logicI(0, true, 3, 5, -1, 0xFFFF);
				if (fwdInitP != null) {
					// Forward ctor (Class.create): guard ntFn->FN_CTOR_PROTO == fwdProto & protoEpoch == fwdEpoch, call fwdInitFn!
					Gc.jitPinnedVals.push(fwdProto);
					Gc.jitPinnedVals.push(fwdInitFn);
					ldr64(2, 3, Val.FN_CTOR_PROTO);
					movI64(16, fwdProto);
					a.cmpR(true, 2, 16);
					a.bcond(Asm.NE, slow);
					ldr64(16, R_HELP, JitA64.H_CONST_EPOCH_PTR * 8);
					a.ldst(true, 4, false, false, 17, 16, 0);
					if (fwdEpoch < 4096) a.cmpI(false, 17, fwdEpoch);
					else { a.movI(false, 16, fwdEpoch, 0); a.cmpR(false, 17, 16); }
					a.bcond(Asm.NE, slow);
					movPtr(1, Val.asPtr(fwdInitFn)); // x1 = initFn*
				} else {
					ldr64(2, 3, Val.FN_CTOR_PROTO);
				}
				// Check ctor/init entry != null
				ldr64(16, 1, Val.FN_META);
				ldr64(17, 16, Val.FM_ENTRY);
				a.cbz(true, 17, slow);
				// Check ctorProto (x2) is marked prototype Obj with rootShape in OBJ_OVERFLOW -> x4 = rootShape*
				checkTag(2, 4); a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, 2, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
				a.cbz(false, 17, slow, true); // sid != 0 -> slow
				ldr64(4, 16, Val.OBJ_OVERFLOW);
				a.cbz(true, 4, slow);
				// Inline bump-pointer allocate Obj -> x0 = Val.ofObj(inst) (x4 = rootShape*, never clobbering x6/x7!)
				ldr64(16, R_HELP, JitA64.H_CONST_HEAP_CTL * 8);
				ldr64(0, 16, Val.HCTL_BUMP);
				a.ldst(true, 4, false, false, 3, 4, Val.SH_ALLOC_SZ);
				a.addSubR(0, true, 17, 0, 3);
				ldr64(3, 16, Val.HCTL_LIMIT);
				a.cmpR(true, 17, 3);
				a.bcond(Asm.HI, slow);
				str64(17, 16, Val.HCTL_BUMP);
				a.ldst(true, 4, false, false, 3, 4, Val.SH_ALLOC_SZ);
				a.ldst(false, 4, false, false, 3, 0, 0);
				a.movI(false, 17, Val.GC_OBJ, 0);
				a.ldst(false, 4, false, false, 17, 0, 4);
				a.addSubI(0, true, 0, 0, Val.GC_HDR);
				a.ldst(true, 4, false, false, 17, 4, Val.SH_ID);
				str64(17, 0, Val.OBJ_SHAPE_ID); // OBJ_SHAPE_ID=sid, OBJ_CAP=0
				a.pair(false, 4, Asm.ZR, 0, Val.OBJ_SHAPE, 0); // OBJ_SHAPE=rootShape, OBJ_OVERFLOW=0
				str64(2, 0, Val.OBJ_PROTO);
				movI64(16, Val.TAG_OBJ());
				a.logicR(1, true, 0, 0, 16); // x0 = inst Val

				// Save prevNt = *curNewTargetPtr into x3, set *curNewTargetPtr = ntVal (x5)
				ldr64(16, R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8);
				ldr64(3, 16, 0);
				str64(5, 16, 0);

				a.pair(false, 0, 3, Asm.SP, -16, 1); // save (inst, prevNt)
				var copyN = nargs < callP.argCount ? nargs : callP.argCount;
				if (callP.argCount <= 4 && !callP.virtualArgs) {
					var useStdN = a.newLabel(), doneN = a.newLabel();
					ldr64(16, 1, Val.FN_META);
					ldr64(17, 16, Val.FM_FAST_ENTRY);
					a.cbz(true, 17, useStdN);
					a.movR(true, 2, 0); // x2 = inst (this)
					for (i in 0...copyN) getGprIn(ins.args[i], 3 + i);
					if (copyN < callP.argCount) {
						movI64(16, Val.UNDEF());
						for (i in copyN...callP.argCount) a.movR(true, 3 + i, 16);
					}
					a.movI(true, 0, 0, 0);
					a.blr(17);
					a.bind(doneN);
					cold.push(() -> {
						a.bind(useStdN);
						ldr64(16, 1, Val.FN_META);
						ldr64(17, 16, Val.FM_ENTRY);
						var fbytes = (callP.numRegs * 8 + 15) & ~15;
						subSp(fbytes);
						a.movSp(3, Asm.SP);
						str64(0, 3, callP.thisReg * 8);
						for (i in 0...copyN) str64(getGpr(ins.args[i], 4), 3, i * 8);
						if (copyN < callP.localCount) {
							movI64(4, Val.UNDEF());
							for (i in copyN...callP.localCount) str64(4, 3, i * 8);
						}
						a.movR(true, 0, 3);
						a.blr(17);
						addSp(fbytes);
						a.bLabel(doneN);
					});
				} else {
					var fbytes = (callP.numRegs * 8 + 15) & ~15;
					subSp(fbytes);
					a.movSp(3, Asm.SP);
					str64(0, 3, callP.thisReg * 8);
					for (i in 0...copyN) str64(getGpr(ins.args[i], 4), 3, i * 8);
					if (copyN < callP.localCount) {
						movI64(4, Val.UNDEF());
						for (i in copyN...callP.localCount) str64(4, 3, i * 8);
					}
					a.movR(true, 0, 3);
					ldr64(16, 1, Val.FN_META);
					ldr64(17, 16, Val.FM_ENTRY);
					// x1 = Fn* already, x17 = FM_ENTRY; R_GLOB/R_HELP pinned by jitEntryTramp!
					a.blr(17);
					addSp(fbytes);
				}
				a.pair(true, 2, 3, Asm.SP, 16, 2); // x2 = inst, x3 = prevNt
				ldr64(16, R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8);
				str64(3, 16, 0);
				checkExc();
				if (fwdInitP != null) {
					// Forwarding `this.initialize.apply(this, arguments)` returns undefined -> always return inst (x2)!
					a.movR(true, 0, 2);
				} else {
					// If ctor returned Obj/Arr/Fn keep x0, else return inst (x2)
					a.asrI(true, 16, 0, 48);
					a.addSubI(0, true, 16, 16, 6);
					a.cmpI(true, 16, 2);
					a.bcond(Asm.LS, done);
					a.movR(true, 0, 2);
				}
				a.bind(done);
				putGpr(ins.id, 0);

				cold.push(() -> {
					a.bind(slow);
					emitCallNewHelper(ins, cic, nargs);
					a.bLabel(done);
				});
				return;
			}
		}
		emitCallNewHelper(ins, cic, nargs);
		putGpr(ins.id, 0);
	}

	function emitCallNewHelper(ins:SsaInst, cic:Ptr, nargs:Int) {
		var ab = ((nargs + 2) * 8 + 15) & ~15;
		subSp(ab);
		getGprIn(ins.a, 4); str64(4, Asm.SP, 0);
		getGprIn(ins.b, 4); str64(4, Asm.SP, 8);
		for (i in 0...nargs) {
			getGprIn(ins.args[i], 4);
			str64(4, Asm.SP, (2 + i) * 8);
		}
		a.movSp(0, Asm.SP);
		a.movI(false, 1, nargs, 0);
		movPtr(2, cic);
		callHelper(JitA64.H_CALL_NEW);
		addSp(ab);
		checkExc();
	}

	function emitCall(ins:SsaInst) {
		var p = ins.icProto != null ? ins.icProto : fn.p;
		var cic = p.callIcs.add(ins.imm * Val.CIC_SIZE);
		var isMeth = ins.imm2 != 0;
		var isFnCall = ins.imm2 == 2;
		var nargs = ins.args != null ? ins.args.length : 0;
		var tpid = isFnCall ? (Mem.getI32(cic, Val.CIC_SHAPE) - 1) : Mem.getI32(cic, Val.CIC_PID);
		var helperCic = isFnCall ? Ptr.nil() : cic;

		// Collect 1..4 monomorphic/polymorphic JS call targets for direct JIT-to-JIT dispatch!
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
				ldrConst(1, Val.asPtr(calleeConst).toI64()); // x1 = Fn*
			} else {
				knownPid = -1;
				getGprIn(ins.b, 1);
				checkTag(1, 6); // T_FN (-6)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
				a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
			}

			for (ti in 0...targets.length) {
				var pid = targets[ti];
				var cp = Ir.protos[pid];
				var nextL = ti + 1 < targets.length ? a.newLabel() : slow;
				if (knownPid < 0) {
					if (pid < 4096) a.cmpI(false, 16, pid);
					else { a.movI(false, 17, pid, 0); a.cmpR(false, 16, 17); }
					a.bcond(Asm.NE, nextL);
				}
				if (pid == fn.p.id && fastEntry) {
					// Direct PC-relative self-recursive call to own FAST_ENTRY (zero meta/entry loads, zero indirect branch!)
					if (isMeth) getGprIn(ins.a, 2) else movI64(2, Val.UNDEF());
					var copyN = nargs < cp.argCount ? nargs : cp.argCount;
					for (i in 0...copyN) getGprIn(ins.args[i], 3 + i);
					if (copyN < cp.argCount) {
						movI64(16, Val.UNDEF());
						for (i in copyN...cp.argCount) a.movR(true, 3 + i, 16);
					}
					a.movI(true, 0, 0, 0);
					a.bl(fastEntryLabel);
					checkExc();
				} else if (cp.argCount <= 4 && !cp.virtualArgs) {
					// FM_FAST_ENTRY is set whenever FM_ENTRY is (Tier 1 code: JitA64.fastAdapter)
					ldr64(16, 1, Val.FN_META);
					ldr64(17, 16, Val.FM_FAST_ENTRY);
					a.cbz(true, 17, slow);
					// Register-arg JIT-to-JIT fast call: x0=0 (lazy regs[]), x1=Fn*, x2=this, x3..x6=arg0..arg3!
					if (isMeth) getGprIn(ins.a, 2) else movI64(2, Val.UNDEF());
					var copyN = nargs < cp.argCount ? nargs : cp.argCount;
					for (i in 0...copyN) getGprIn(ins.args[i], 3 + i);
					if (copyN < cp.argCount) {
						movI64(16, Val.UNDEF());
						for (i in copyN...cp.argCount) a.movR(true, 3 + i, 16);
					}
					a.movI(true, 0, 0, 0);
					a.blr(17);
					checkExc();
				} else {
					ldr64(16, 1, Val.FN_META);
					ldr64(17, 16, Val.FM_ENTRY);
					a.cbz(true, 17, slow);

					var fbytes = (cp.numRegs * 8 + 15) & ~15;
					subSp(fbytes);
					a.movSp(3, Asm.SP);
					if (isMeth) getGprIn(ins.a, 4) else movI64(4, Val.UNDEF());
					str64(4, 3, cp.thisReg * 8);
					var copyN = nargs < cp.argCount ? nargs : cp.argCount;
					for (i in 0...copyN) str64(getGpr(ins.args[i], 4), 3, i * 8);
					if (copyN < cp.localCount) {
						movI64(4, Val.UNDEF());
						for (i in copyN...cp.localCount) str64(4, 3, i * 8);
					}
					if (cp.virtualArgs) {
						for (i in 0...nargs) {
							getGprIn(ins.args[i], 4);
							str64(4, 3, (cp.vaBaseReg + i) * 8);
						}
						movI64(4, Val.ofInt(nargs));
						str64(4, 3, cp.vaLenReg * 8);
					}
					a.movR(true, 0, 3);
					// x1 = Fn* already; R_GLOB/R_HELP pinned by jitEntryTramp!
					a.blr(17);
					addSp(fbytes);
					checkExc();
				}
				if (ti + 1 < targets.length) {
					a.bLabel(done);
					a.bind(nextL);
				}
			}
			a.bind(done);
			putGpr(ins.id, 0);

			cold.push(() -> {
				a.bind(slow);
				emitCallHelper(ins, helperCic, isMeth, nargs);
				a.bLabel(done);
			});
			return;
		}

		// Megamorphic JS call site (tpid == -2) OR Function.prototype.call (tpid == -(B_FN_CALL+1)): direct FnMeta JIT-to-JIT dispatch!
		var isDirectFnCall = isMeth && !isFnCall && tpid == -(Rt.B_FN_CALL + 1) && nargs >= 1 && nargs <= 7;
		if ((!isFnCall && tpid == -2 && nargs <= 6) || isDirectFnCall) {
			var slow = a.newLabel(), done = a.newLabel();
			if (isDirectFnCall) {
				getGprIn(ins.b, 1);
				checkTag(1, 6); a.bcond(Asm.NE, slow); // fn must be T_FN
				a.logicI(0, true, 1, 1, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
				a.cmnI(false, 16, Rt.B_FN_CALL + 1); // pid == -(B_FN_CALL + 1)
				a.bcond(Asm.NE, slow);
				getGprIn(ins.a, 1); // target JS fn = self!
			} else {
				getGprIn(ins.b, 1);
			}
			checkTag(1, 6); a.bcond(Asm.NE, slow); // T_FN (-6)
			a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
			a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
			a.tbz(16, 31, slow, true); // builtin -> slow
			ldr64(4, 1, Val.FN_META); // x4 = FnMeta*
			a.ldst(true, 4, false, false, 16, 4, Val.FM_FLAGS);
			a.cbz(false, 16, slow, true); // class ctor / needsNewTarget -> slow
			ldr64(17, 4, Val.FM_ENTRY);
			a.cbz(true, 17, slow); // not yet JIT-compiled -> slow
			// Allocate [old_sp (16B), calleeRegs (frameBytes)] dynamically on stack (never clobbering allocatable x6..x15!)
			a.ldst(true, 4, false, false, 5, 4, Val.FM_FRAME_BYTES);
			a.addSubI(0, true, 5, 5, 16);
			a.movSp(16, Asm.SP);
			a.addSubR(2, true, 5, 16, 5);
			a.movSp(Asm.SP, 5);
			str64(16, Asm.SP, 0);
			a.addSubI(0, true, 0, 5, 16); // x0 = calleeRegs
			// Fill 0..localCount-1 with UNDEF (using scratch x2, x3, x5 — never clobbering allocatable x6..x15!)
			a.ldst(true, 4, false, false, 5, 4, Val.FM_LOCAL_CNT);
			var fillEnd = a.newLabel(), fillLoop = a.newLabel();
			a.cbz(false, 5, fillEnd);
			movI64(2, Val.UNDEF());
			a.movI(true, 3, 0, 0);
			a.bind(fillLoop);
			a.ldstR(false, 8, false, true, 2, 0, 3, true, 3);
			a.addSubI(0, false, 3, 3, 1);
			a.cmpR(false, 3, 5);
			a.bcond(Asm.LO, fillLoop);
			a.bind(fillEnd);
			var effNargs = isDirectFnCall ? (nargs - 1) : nargs;
			var argOff = isDirectFnCall ? 1 : 0;
			if (effNargs > 0) {
				a.ldst(true, 4, false, false, 5, 4, Val.FM_ARG_COUNT);
				for (i in 0...effNargs) {
					var skipA = a.newLabel();
					a.cmpI(false, 5, i);
					a.bcond(Asm.LS, skipA);
					getGprIn(ins.args[argOff + i], 2);
					str64(2, 0, i * 8);
					a.bind(skipA);
				}
			}
			a.ldst(true, 4, false, false, 5, 4, Val.FM_THIS_REG);
			if (isDirectFnCall) getGprIn(ins.args[0], 2)
			else if (isMeth) getGprIn(ins.a, 2)
			else movI64(2, Val.UNDEF());
			a.ldstR(false, 8, false, true, 2, 0, 5, true, 3);
			a.blr(17);
			ldr64(16, Asm.SP, 0);
			a.movSp(Asm.SP, 16);
			checkExc();
			a.bind(done);
			putGpr(ins.id, 0);
			cold.push(() -> {
				a.bind(slow);
				emitCallHelper(ins, helperCic, isMeth, nargs);
				a.bLabel(done);
			});
			return;
		}

		emitCallHelper(ins, helperCic, isMeth, nargs);
		putGpr(ins.id, 0);
	}

	function emitCallHelper(ins:SsaInst, cic:Ptr, isMeth:Bool, nargs:Int) {
		var argBytes = nargs > 0 ? ((nargs * 8 + 15) & ~15) : 0;
		if (argBytes > 0) {
			subSp(argBytes);
			for (i in 0...nargs) {
				getGprIn(ins.args[i], 4);
				str64(4, Asm.SP, i * 8);
			}
		}
		if (isMeth) {
			getGprIn(ins.a, 0);
			getGprIn(ins.b, 1);
			if (argBytes > 0) a.movSp(2, Asm.SP) else a.movI(true, 2, 0, 0);
			a.movI(false, 3, nargs, 0);
			movPtr(4, cic);
			callHelper(JitA64.H_CALL_METH);
		} else {
			getGprIn(ins.b, 0);
			if (argBytes > 0) a.movSp(1, Asm.SP) else a.movI(true, 1, 0, 0);
			a.movI(false, 2, nargs, 0);
			movPtr(3, cic);
			callHelper(JitA64.H_CALL);
		}
		if (argBytes > 0) addSp(argBytes);
		checkExc();
	}

	function intCond(cmp:Int):Int {
		return switch cmp {
			case SsaCmp.LT | SsaCmp.NGTE: Asm.LT;
			case SsaCmp.LTE | SsaCmp.NGT: Asm.LE;
			case SsaCmp.GT | SsaCmp.NLTE: Asm.GT;
			case SsaCmp.GTE | SsaCmp.NLT: Asm.GE;
			case SsaCmp.EQ: Asm.EQ;
			case _: Asm.NE;
		};
	}

	function fltCond(cmp:Int):Int {
		return switch cmp {
			case SsaCmp.LT:   Asm.MI;
			case SsaCmp.LTE:  Asm.LS;
			case SsaCmp.GT:   Asm.GT;
			case SsaCmp.GTE:  Asm.GE;
			case SsaCmp.EQ:   Asm.EQ;
			case SsaCmp.NEQ:  Asm.NE;
			case SsaCmp.NLT:  Asm.PL;
			case SsaCmp.NLTE: Asm.HI;
			case SsaCmp.NGT:  Asm.LE;
			case _:           Asm.LT;
		};
	}

	// A bool the block's BRANCH_BOOL alone reads, emitted by the branch as flags (boolBranch), not as 0/1.
	var fusedBool = -1;
	var boolUses:Array<Int>;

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

	// r1, r2: two strings, not the same one. Branches to `equal` or `differ` when that is quick to tell: lengths
	// differ, both are interned (the intern table holds one string per content), or one code unit each in the
	// same encoding. Else to `slow` (the helper compares them). Clobbers x2, x16 and x17.
	function emitStrPairEq(r1:Int, r2:Int, equal:Int, differ:Int, slow:Int) {
		var notOne = a.newLabel(), u16 = a.newLabel(), cmpOne = a.newLabel();
		a.logicI(0, true, 16, r1, -1, 0xFFFF); // x16 = string a
		a.logicI(0, true, 17, r2, -1, 0xFFFF); // x17 = string b
		a.ldst(true, 4, false, false, 16, 16, Val.STR_LEN);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_LEN);
		a.cmpR(false, 16, 2);
		a.bcond(Asm.NE, differ);
		a.cmpI(false, 16, 1); a.bcond(Asm.NE, notOne);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 16, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_FLAGS);
		a.logicR(2, false, 16, 16, 2);
		a.tbz(16, 1, slow, true); // encodings differ (STR_FLAG_UTF16)
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.tbz(2, 1, u16, true);
		a.ldst(true, 1, false, false, 16, 16, Val.STR_DATA);
		a.ldst(true, 1, false, false, 2, 17, Val.STR_DATA);
		a.bLabel(cmpOne);
		a.bind(u16);
		a.ldst(true, 2, false, false, 16, 16, Val.STR_DATA);
		a.ldst(true, 2, false, false, 2, 17, Val.STR_DATA);
		a.bind(cmpOne);
		a.cmpR(false, 16, 2);
		a.bcond(Asm.EQ, equal);
		a.bLabel(differ);
		a.bind(notOne);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 16, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_FLAGS);
		a.logicR(0, false, 16, 16, 2);
		a.tbz(16, 0, differ, true); // both interned
		a.bLabel(slow);
	}

	function boolBranch(v:Int, ifTrue:Bool, target:Int) {
		if (v == fusedBool) {
			var ins = fn.insts[v];
			if (ins.op == SsaOp.INSTANCEOF_FAST) {
				var other = a.newLabel();
				if (ifTrue) { emitInstanceof(ins, target, other); a.bLabel(target); }
				else emitInstanceof(ins, other, target);
				a.bind(other);
				return;
			}
			var r1 = getGpr(ins.a, 0);
			if (ins.op == SsaOp.IS_NULLISH) {
				movI64(16, Val.UNDEF());
				a.addSubR(2, true, 16, r1, 16);
				a.cmpI(true, 16, 1);
				a.bcond(ifTrue ? Asm.LS : Asm.HI, target);
			} else {
				movI64(16, ins.op == SsaOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
				a.cmpR(true, r1, 16);
				a.bcond(ifTrue ? Asm.EQ : Asm.NE, target);
			}
			return;
		}
		var r = getGpr(v, 0);
		a.cbz(false, r, target, ifTrue);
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
				if (!isFallthroughTo(ri, b.termT0)) a.bLabel(blkLabels[b.termT0]);

			case SsaTerm.RET:
				getGprIn(b.termA, 0);
				if (nextBid >= 0) a.bLabel(epiLabel);

			case SsaTerm.DEOPT:
				a.bLabel(deoptLabels[b.termDeopt]);

			case SsaTerm.BRANCH_BOOL | SsaTerm.BRANCH_I32 | SsaTerm.BRANCH_F64 | SsaTerm.BRANCH_VAL_EQ | SsaTerm.BRANCH_FN_PID | SsaTerm.BRANCH_OBJ_SHAPE:
				var t0 = b.termT0;
				var t1 = b.termT1;
				var needT0Copy = fn.blocks[t0].phis.length > 0;
				var needT1Copy = fn.blocks[t1].phis.length > 0;

				// Fused 2-way GUARD_OBJ_SHAPES + BRANCH_OBJ_SHAPE: single load of OBJ_SHAPE_ID + 2 compares!
				if (fusedGsId >= 0) {
					var gs = fn.insts[fusedGsId];
					var otherSid = gs.sids[0] == b.termCmp ? gs.sids[1] : gs.sids[0];
					var s = getGpr(gs.a, 0);
					var deopt = deoptLabels[gs.deoptId];
					var d = dstGpr(gs.id, 0);
					checkUntagObj(d, s, deopt);
					putGpr(gs.id, d);
					a.ldst(true, 4, false, false, 17, d, Val.OBJ_SHAPE_ID);
					if (t0 == nextBid && !needT0Copy) {
						var falseTarget = needT1Copy ? a.newLabel() : blkLabels[t1];
						if (otherSid >= 0 && otherSid < 4096) a.cmpI(false, 17, otherSid);
						else { a.movI(false, 16, otherSid, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.EQ, falseTarget);
						if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
						else { a.movI(false, 16, b.termCmp, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.NE, deopt);
						if (needT1Copy) {
							cold.push(() -> {
								a.bind(falseTarget);
								emitPhiCopies(b.id, t1);
								a.bLabel(blkLabels[t1]);
							});
						}
						return;
					}
					var trueTarget = needT0Copy ? a.newLabel() : blkLabels[t0];
					if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
					else { a.movI(false, 16, b.termCmp, 0); a.cmpR(false, 17, 16); }
					a.bcond(Asm.EQ, trueTarget);
					if (otherSid >= 0 && otherSid < 4096) a.cmpI(false, 17, otherSid);
					else { a.movI(false, 16, otherSid, 0); a.cmpR(false, 17, 16); }
					a.bcond(Asm.NE, deopt);
					if (needT1Copy) emitPhiCopies(b.id, t1);
					if (t1 != nextBid) a.bLabel(blkLabels[t1]);
					if (needT0Copy) {
						cold.push(() -> {
							a.bind(trueTarget);
							emitPhiCopies(b.id, t0);
							a.bLabel(blkLabels[t0]);
						});
					}
					return;
				}

				// Fallthrough inversion: when true target `t0` is immediately next with no phi copies,
				// branch on the inverted condition to `t1` and fall straight through into `t0`!
				var isShapePtr = b.term == SsaTerm.BRANCH_OBJ_SHAPE && fn.insts[b.termA].rep == SsaRep.PTR;
				if (t0 == nextBid && !needT0Copy && (b.term == SsaTerm.BRANCH_BOOL || b.term == SsaTerm.BRANCH_I32 || isShapePtr)) {
					var falseTarget = needT1Copy ? a.newLabel() : blkLabels[t1];
					if (b.term == SsaTerm.BRANCH_BOOL) {
						boolBranch(b.termA, false, falseTarget);
					} else if (isShapePtr) {
						if (!shapeInScratch) {
							var r = getGpr(b.termA, 0);
							a.ldst(true, 4, false, false, 17, r, Val.OBJ_SHAPE_ID);
						}
						if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
						else { a.movI(false, 16, b.termCmp, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.NE, falseTarget);
					} else {
						var r1 = getGpr(b.termA, 0);
						var bi = fn.insts[b.termB];
						if (bi.op == SsaOp.CONST_I32 && bi.imm >= 0 && bi.imm <= 4095) {
							a.cmpI(false, r1, bi.imm);
						} else {
							var r2 = getGpr(b.termB, 1);
							a.cmpR(false, r1, r2);
						}
						a.bcond(intCond(SsaOpt.invertCmp(b.termCmp)), falseTarget);
					}
					if (needT1Copy) {
						cold.push(() -> {
							a.bind(falseTarget);
							emitPhiCopies(b.id, t1);
							a.bLabel(blkLabels[t1]);
						});
					}
					return;
				}

				var trueTarget = needT0Copy ? a.newLabel() : blkLabels[t0];

				if (b.term == SsaTerm.BRANCH_BOOL) {
					boolBranch(b.termA, true, trueTarget);
				} else if (b.term == SsaTerm.BRANCH_FN_PID) {
					var r = getGpr(b.termA, 0);
					var miss = a.newLabel();
					checkTag(r, 6); // T_FN (-6)
					a.bcond(Asm.NE, miss);
					a.logicI(0, true, 16, r, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 17, 16, Val.FN_PROTO_ID);
					if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
					else { movI64(16, (b.termCmp : I64)); a.cmpR(false, 17, 16); }
					a.bcond(Asm.EQ, trueTarget);
					a.bind(miss);
				} else if (b.term == SsaTerm.BRANCH_OBJ_SHAPE) {
					if (isShapePtr) {
						if (!shapeInScratch) {
							var r = getGpr(b.termA, 0);
							a.ldst(true, 4, false, false, 17, r, Val.OBJ_SHAPE_ID);
						}
						if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
						else { a.movI(false, 16, b.termCmp, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.EQ, trueTarget);
					} else {
						var r = getGpr(b.termA, 0);
						var miss = a.newLabel();
						checkTag(r, 4); // T_OBJ (-4)
						a.bcond(Asm.NE, miss);
						a.logicI(0, true, 16, r, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
						if (b.termCmp >= 0 && b.termCmp < 4096) a.cmpI(false, 17, b.termCmp);
						else { a.movI(false, 16, b.termCmp, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.EQ, trueTarget);
						a.bind(miss);
					}
				} else if (b.term == SsaTerm.BRANCH_I32) {
					var r1 = getGpr(b.termA, 0);
					var bi = fn.insts[b.termB];
					if (bi.op == SsaOp.CONST_I32 && bi.imm == 0 && (b.termCmp == SsaCmp.EQ || b.termCmp == SsaCmp.NEQ)) {
						a.cbz(false, r1, trueTarget, b.termCmp == SsaCmp.NEQ);
					} else {
						if (bi.op == SsaOp.CONST_I32 && bi.imm >= 0 && bi.imm <= 4095) {
							a.cmpI(false, r1, bi.imm);
						} else {
							var r2 = getGpr(b.termB, 1);
							a.cmpR(false, r1, r2);
						}
						a.bcond(intCond(b.termCmp), trueTarget);
					}
				} else if (b.term == SsaTerm.BRANCH_F64) {
					var f1 = getFpr(b.termA, 0), f2 = getFpr(b.termB, 1);
					a.fcmp(f1, f2);
					a.bcond(fltCond(b.termCmp), trueTarget);
				} else if (identityConstOf(b.termA) || identityConstOf(b.termB)) {
					var r1 = getGpr(b.termA, 0), r2 = getGpr(b.termB, 1);
					a.cmpR(true, r1, r2);
					a.bcond(b.termCmp == SsaCmp.EQ ? Asm.EQ : Asm.NE, trueTarget);
				} else {
					var r1 = getGpr(b.termA, 0), r2 = getGpr(b.termB, 1);
					var slow = a.newLabel(), fallDone = a.newLabel();
					var isEq = b.termCmp == SsaCmp.EQ;
					a.movI(true, 17, 0, 0xFFF90000);
					a.cmpR(true, r1, 17); a.bcond(Asm.LO, slow);
					a.cmpR(true, r2, 17); a.bcond(Asm.LO, slow);
					a.cmpR(true, r1, r2);
					var strs = a.newLabel();
					if (isEq) {
						a.bcond(Asm.EQ, trueTarget);
						checkTag(r1, 3); a.bcond(Asm.NE, fallDone);
						checkTag(r2, 3); a.bcond(Asm.EQ, strs);
					} else {
						a.bcond(Asm.EQ, fallDone);
						checkTag(r1, 3); a.bcond(Asm.NE, trueTarget);
						checkTag(r2, 3); a.bcond(Asm.EQ, strs);
						a.bLabel(trueTarget);
					}
					a.bind(fallDone);
					cold.push(() -> {
						a.bind(strs);
						emitStrPairEq(r1, r2, isEq ? trueTarget : fallDone, isEq ? fallDone : trueTarget, slow);
						a.bind(slow);
						if (r1 == 1 && r2 == 0) { a.movR(true, 16, 0); a.movR(true, 0, 1); a.movR(true, 1, 16); }
						else if (r2 == 0) { a.movR(true, 1, 0); if (r1 != 0) a.movR(true, 0, r1); }
						else { if (r1 != 0) a.movR(true, 0, r1); if (r2 != 1) a.movR(true, 1, r2); }
						callHelperPreserveCaller(JitA64.H_STRICT_EQ);
						a.cbz(false, 0, trueTarget, isEq); // if isEq: cbnz -> trueTarget; else cbz -> trueTarget
						a.bLabel(fallDone);
					});
				}

				// Fallthrough to false branch t1
				emitPhiCopies(b.id, t1);
				if (t1 != nextBid) a.bLabel(blkLabels[t1]);

				if (needT0Copy) {
					cold.push(() -> {
						a.bind(trueTarget);
						emitPhiCopies(b.id, t0);
						a.bLabel(blkLabels[t0]);
					});
				}

			case _:
		}
	}
}
