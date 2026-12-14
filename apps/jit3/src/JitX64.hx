import Gc;
import Ir;
import IrOpt;
import JitA64;
import Rt;
import SsaIr;
import SsaX64;
import Val;
import Vm;
import helder.js.eval.jit.JitMem;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Direct x86-64 JIT compiler using hxmc.x64.Asm + JitMem (SysV AMD64 & Windows x64).
// Mirrors JitA64's single-pass direct IR-to-machine-code architecture:
// - Zero MIR/SSA compile overhead (< 0.2ms/fn)
// - Callee-saved pins: rbx=regs, r12=helpers, r13=TAG_INT, r14=TAG_MIN, r15=top hot local
// - Inline int32 + SSE2 double arithmetic, bitwise, and NaN-exact compare-jumps
// - Inline 6-way polymorphic PropIC (own + proto + shape transition)
// - Inline packed-array GET_ELEM / SET_ELEM (INT32 / DBL / VAL / HOLEY / U8 / I32 / F64)
// - Inline GC-headered bump allocation for NEW_OBJ
// - Direct native JS-to-JS calls + inline builtins (Math.*, Array.push/pop, String.charCodeAt/charAt)
// - O(1) x86-64 jump table for SWITCH_INT + OSR + tier-2 IC recompilation
@:hxmc.unsafe(gc)
class JitX64 {
	// Pinned callee-saved GPRs
	static inline var R_REGS = Asm.RBX; // Val* regs
	static inline var R_HELP = Asm.R12; // Ptr* helpers
	static inline var R_TINT = Asm.R13; // TAG_INT (0xFFFF_0000_0000_0000)
	static inline var R_TMIN = Asm.R14; // TAG_MIN (0xFFF9_0000_0000_0000)
	static inline var R_PIN0 = Asm.R15; // top 1 hottest local vreg

	// Fixed frame slots relative to RBP (below pushed callee-saved regs)
	// SysV pushes: rbx, r12, r13, r14, r15 (40 bytes) -> locals start at [rbp - 48]
	// Win64 pushes: rbx, r12, r13, r14, r15, rsi, rdi (56 bytes) -> locals start at [rbp - 64]
	var slotBase:Int = -48;
	inline function slotFn():Int return slotBase;
	inline function slotGlob():Int return slotBase - 8;
	inline function slotTmp0():Int return slotBase - 16;
	inline function slotTmp1():Int return slotBase - 24;
	inline function slotTmp2():Int return slotBase - 32;
	inline function slotTmp3():Int return slotBase - 40;
	inline function slotTmp4():Int return slotBase - 48;

	static inline var isWin:Bool = false;

	static inline function isWindows():Bool return hxmc.Platform.os() == 2;

	static function emitEntryTramp():Ptr {
		// Outer C/Haxe -> JIT entry trampoline: saves & pins R_TINT (R13) ONCE across all JIT-to-JIT calls!
		var win = isWindows();
		var a = new Asm();
		a.push(Asm.RBP);
		a.movRR(8, Asm.RBP, Asm.RSP);
		a.push(Asm.R13);
		var ti = Val.TAG_INT();
		a.movRI64(Asm.R13, ti.toInt(), (ti >>> 32).toInt());
		if (win) {
			// Win64: RCX=target, RDX=regs, R8=fn, R9=globals, [RBP+48]=helpers
			a.aluRI(Asm.SUB, 8, Asm.RSP, 40); // 8B align + 32B shadow
			a.movRR(8, Asm.RAX, Asm.RCX);
			a.movRR(8, Asm.RCX, Asm.RDX);
			a.movRR(8, Asm.RDX, Asm.R8);
			a.movRR(8, Asm.R8, Asm.R9);
			a.load(8, Asm.R9, new M(Asm.RBP, 48));
			a.callR(Asm.RAX);
			a.aluRI(Asm.ADD, 8, Asm.RSP, 40);
		} else {
			// SysV: RDI=target, RSI=regs, RDX=fn, RCX=globals, R8=helpers
			a.aluRI(Asm.SUB, 8, Asm.RSP, 8); // keep 16B alignment
			a.movRR(8, Asm.RAX, Asm.RDI);
			a.movRR(8, Asm.RDI, Asm.RSI);
			a.movRR(8, Asm.RSI, Asm.RDX);
			a.movRR(8, Asm.RDX, Asm.RCX);
			a.movRR(8, Asm.RCX, Asm.R8);
			a.callR(Asm.RAX);
			a.aluRI(Asm.ADD, 8, Asm.RSP, 8);
		}
		a.pop(Asm.R13);
		a.pop(Asm.RBP);
		a.ret();
		a.finish(0);
		return JitMem.emitRawBytes(a.b.b, a.b.len);
	}

	public static function init() {
		if (!JitMem.isAvailable() || !JitMem.isX64()) return;
		JitA64.initHelpers();
		Vm.jitHelpers = JitA64.helpersTable;
		Vm.jitEntryTramp = emitEntryTramp();
		Vm.jitCompileFn = compileFn;
		Vm.jitCompileOsr = compileOsr;
		Vm.jitMaybeRecompile = maybeRecompile;
	}

	public static function compileFn(p:Proto):Ptr {
		var existing = Mem.getPtr(p.meta, Val.FM_ENTRY);
		if (!existing.isNull()) return existing;
		if (Mem.getI32(p.meta, Val.FM_JIT_STATE) != 0) return Ptr.nil();
		if (!JitA64.isEligible(p)) {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
			return Ptr.nil();
		}
		var t0 = haxe.Timer.stamp();
		Mem.setI32(p.meta, Val.FM_JIT_STATE, 2);
		var j = new JitX64(p, -1);
		var entry = j.compile();
		JitA64.compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		JitA64.compileCount++;
		if (!entry.isNull()) {
			p.tier1Entry = entry;
			Mem.setPtr(p.meta, Val.FM_ENTRY, entry);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
			p.icChecksum = JitA64.computeIcChecksum(p);
		} else {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
		}
		return entry;
	}

	public static function compileOsr(p:Proto, loopPc:Int):Ptr {
		if (!JitA64.isEligible(p)) return Ptr.nil();
		var existing = p.osrEntries.get(loopPc);
		if (existing != null && !existing.isNull()) return existing;
		var t0 = haxe.Timer.stamp();
		var j = new JitX64(p, loopPc);
		var entry = j.compile();
		JitA64.compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		JitA64.compileCount++;
		if (!entry.isNull()) {
			p.osrEntries.set(loopPc, entry);
			p.icChecksum = JitA64.computeIcChecksum(p);
		}
		return entry;
	}

	public static function maybeRecompile(p:Proto) {
		if (!p.callIcs.isNull()) {
			inline function tryCallee(cpid:Int) {
				if (cpid >= 0 && cpid < Ir.protos.length && cpid != p.id) {
					var cp = Ir.protos[cpid];
					if (cp.recompileCount < 3 && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 1 && JitA64.isEligible(cp) && (JitA64.computeIcChecksum(cp) != cp.icChecksum || (!cp.isTier2 && SsaBuilder.enabled))) {
						maybeRecompileOne(cp);
					}
				}
			}
			for (i in 0...p.callIcLen) {
				var cic = p.callIcs.add(i * Val.CIC_SIZE);
				var cpid = Mem.getI32(cic, Val.CIC_PID);
				if (cpid >= 0) {
					tryCallee(cpid);
				} else if (cpid == -2) {
					var pn = Mem.getI32(cic, Val.CIC_POLY_N);
					if (pn > 4) pn = 4;
					for (k in 0...pn) tryCallee(Mem.getI32(cic, Val.CIC_POLY_PIDS + k * 4));
				}
			}
		}
		maybeRecompileOne(p);
	}

	static function maybeRecompileOne(p:Proto) {
		if (p.recompileCount >= 3 || Mem.getI32(p.meta, Val.FM_JIT_STATE) != 1 || !JitA64.isEligible(p)) return;
		var cs = JitA64.computeIcChecksum(p);
		var trySsa = SsaBuilder.enabled && !p.isTier2 && p.deoptCount < 3 && SsaBuilder.canCompile(p);
		if (cs == p.icChecksum && !trySsa) return;
		p.recompileCount++;
		Mem.setI32(p.meta, Val.FM_JIT_STATE, 2);
		var t0 = haxe.Timer.stamp();
		var entry = Ptr.nil();
		if (trySsa) {
			entry = SsaX64.compile(p);
			if (!entry.isNull()) {
				p.isTier2 = true;
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa] compiled ${p.name}#${p.id} (x64)\n');
			}
		}
		if (entry.isNull()) {
			var j = new JitX64(p, -1);
			entry = j.compile();
			if (!entry.isNull()) p.tier1Entry = entry;
		}
		JitA64.compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		JitA64.compileCount++;
		if (!entry.isNull()) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, entry);
			p.icChecksum = cs;
		}
		Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
	}

	// ---- Per-compilation instance state ----
	var p:Proto;
	var origP:Proto;
	var osrPc:Int;
	var a:Asm;
	var pcLabels:Array<Int>;
	var epiLabel:Int;
	var excLabel:Int;
	var cold:Array<Void -> Void>;
	var switchPatches:Array<{tblPos:Int, tbl:SwitchTable}>;
	var fastLoops:Map<Int, FastLoop>;
	var slowHdrLabels:Map<Int, Int>;
	var skipProp:Array<Bool>;
	var fusedCallBid:Map<Int, Int>;
	var fusedCallPic:Map<Int, Int>;
	var pinVreg:Int = -1;
	var win:Bool;
	// Stage 7: basic-block knownF64 + 4-slot caller-saved FPR shadow cache (XMM2..XMM5)
	var knownF64:Array<Bool>;
	var fprShadowVreg:Array<Int>;
	var fprShadowNext:Int = 0;
	var inCold:Bool = false;
	var coldFprSnap:Array<Int>;

	function new(p:Proto, osrPc:Int, ?origP:Proto) {
		this.p = p;
		this.origP = origP != null ? origP : p;
		this.osrPc = osrPc;
		this.a = new Asm();
		this.cold = [];
		this.switchPatches = [];
		this.fastLoops = new Map();
		this.slowHdrLabels = new Map();
		this.skipProp = [];
		this.fusedCallBid = new Map();
		this.fusedCallPic = new Map();
		this.win = isWindows();
		this.slotBase = this.win ? -56 : -40;
		this.knownF64 = [];
		this.fprShadowVreg = [-1, -1, -1, -1];
		this.coldFprSnap = [-1, -1, -1, -1];
	}

	inline function resetKnownF64(n:Int) {
		knownF64 = new Array<Bool>();
		knownF64.resize(n);
		for (i in 0...n) knownF64[i] = false;
	}
	inline function clearKnownF64() {
		for (i in 0...knownF64.length) knownF64[i] = false;
	}
	inline function isKnownF64(vreg:Int):Bool {
		return vreg >= 0 && vreg < knownF64.length && knownF64[vreg];
	}
	inline function setKnownF64(vreg:Int, v:Bool) {
		if (vreg >= 0 && vreg < knownF64.length) knownF64[vreg] = v;
	}
	inline function clearFprShadow() {
		fprShadowVreg[0] = -1; fprShadowVreg[1] = -1; fprShadowVreg[2] = -1; fprShadowVreg[3] = -1;
	}
	inline function invalidateFprShadow(vreg:Int) {
		if (!inCold) {
			for (k in 0...4) if (fprShadowVreg[k] == vreg) fprShadowVreg[k] = -1;
		}
	}
	inline function findFprShadow(vreg:Int):Int {
		if (inCold) return -1;
		if (fprShadowVreg[0] == vreg) return Asm.XMM0 + 2;
		if (fprShadowVreg[1] == vreg) return Asm.XMM0 + 3;
		if (fprShadowVreg[2] == vreg) return Asm.XMM0 + 4;
		if (fprShadowVreg[3] == vreg) return Asm.XMM0 + 5;
		return -1;
	}
	inline function clearBbState() {
		clearKnownF64();
		clearFprShadow();
	}
	function loadF64NoShadow(xmm:Int, vreg:Int) {
		if (vreg == pinVreg) a.movqXR(xmm, R_PIN0);
		else a.movsdRM(xmm, new M(R_REGS, vreg * 8));
	}
	function restoreColdFpr() {
		for (k in 0...4) {
			var v = coldFprSnap[k];
			if (v >= 0) loadF64NoShadow(Asm.XMM0 + 2 + k, v);
		}
	}
	function getKnownF64Reg(vreg:Int, scratchX:Int, avoidX:Int):Int {
		var fs = findFprShadow(vreg);
		if (fs >= 0) return fs;
		if (!inCold) {
			var slot = fprShadowNext;
			fprShadowNext = (fprShadowNext + 1) & 3;
			if (Asm.XMM0 + 2 + slot == avoidX) { slot = fprShadowNext; fprShadowNext = (fprShadowNext + 1) & 3; }
			fprShadowVreg[slot] = vreg;
			var dt = Asm.XMM0 + 2 + slot;
			loadF64NoShadow(dt, vreg);
			return dt;
		}
		loadF64NoShadow(scratchX, vreg);
		return scratchX;
	}
	function pickF64Dst(ra:Int, avoid1:Int, avoid2:Int):Int {
		if (!inCold) {
			for (k in 0...4) {
				var x = Asm.XMM0 + 2 + k;
				if (fprShadowVreg[k] == ra && x != avoid1 && x != avoid2) return x;
			}
			for (_ in 0...4) {
				var slot = fprShadowNext;
				fprShadowNext = (fprShadowNext + 1) & 3;
				var x = Asm.XMM0 + 2 + slot;
				if (x != avoid1 && x != avoid2) return x;
			}
		}
		return Asm.XMM0;
	}
	function storeF64(vreg:Int, xSrc:Int) {
		if (vreg == pinVreg) a.movqRX(R_PIN0, xSrc);
		else a.movsdMR(new M(R_REGS, vreg * 8), xSrc);
		if (!inCold) {
			var slot = -1;
			for (k in 0...4) if (fprShadowVreg[k] == vreg) { slot = k; break; }
			var idx = xSrc - (Asm.XMM0 + 2);
			if (idx >= 0 && idx < 4) {
				if (slot >= 0 && slot != idx) fprShadowVreg[slot] = -1;
				fprShadowVreg[idx] = vreg;
			} else {
				if (slot < 0) {
					slot = fprShadowNext;
					fprShadowNext = (fprShadowNext + 1) & 3;
					fprShadowVreg[slot] = vreg;
				}
				a.movsdRR(Asm.XMM0 + 2 + slot, xSrc);
			}
		}
		setKnownF64(vreg, true);
	}

	// ---- Helpers ----

	inline function movI64(dst:Int, v:I64) {
		a.movRI64(dst, v.toInt(), (v >>> 32).toInt());
	}

	inline function movPtr(dst:Int, ptr:Ptr) {
		movI64(dst, ptr.toI64());
	}

	inline function loadV(dst:Int, vreg:Int) {
		if (vreg == pinVreg) {
			if (dst != R_PIN0) a.movRR(8, dst, R_PIN0);
		} else {
			a.load(8, dst, new M(R_REGS, vreg * 8));
		}
	}

	inline function storeV(vreg:Int, src:Int) {
		if (!inCold) {
			setKnownF64(vreg, false);
			invalidateFprShadow(vreg);
		}
		if (vreg == pinVreg) {
			if (src != R_PIN0) a.movRR(8, R_PIN0, src);
		} else {
			a.store(8, new M(R_REGS, vreg * 8), src);
		}
	}

	inline function flushPin() {
		if (pinVreg >= 0) a.store(8, new M(R_REGS, pinVreg * 8), R_PIN0);
	}

	inline function reloadPin() {
		if (pinVreg >= 0) a.load(8, R_PIN0, new M(R_REGS, pinVreg * 8));
	}

	// Check tag: shift right 48 into R11, compare against -negTag (STR=3, OBJ=4, ARR=5, FN=6, CELL=7)
	inline function checkTag(r:Int, negTag:Int) {
		a.movRR(8, Asm.R11, r);
		a.shiftI(Asm.SAR, 8, Asm.R11, 48);
		a.aluRI(Asm.CMP, 8, Asm.R11, -negTag);
	}

	// Untag 48-bit pointer: dst = src & 0x0000_FFFF_FFFF_FFFF
	inline function untagPtr(dst:Int, src:Int) {
		a.movRR(8, dst, src);
		a.shiftI(Asm.SHL, 8, dst, 16);
		a.shiftI(Asm.SHR, 8, dst, 16);
	}

	// Box signed 32-bit int in r (low 32 bits) into NaN-boxed Val in r
	inline function boxInt32(r:Int) {
		a.movRR(4, r, r); // zero-extend low 32 bits to 64 bits
		a.aluRR(Asm.OR, 8, r, R_TINT);
	}

	inline function argReg(idx:Int):Int {
		return if (win) {
			switch idx { case 0: Asm.RCX; case 1: Asm.RDX; case 2: Asm.R8; case _: Asm.R9; };
		} else {
			switch idx { case 0: Asm.RDI; case 1: Asm.RSI; case 2: Asm.RDX; case _: Asm.RCX; };
		};
	}

	// Call helper by H_* index (args already placed in argReg(0..3))
	inline function callHelper(hid:Int) {
		a.callM(new M(R_HELP, hid * 8));
		if (inCold) restoreColdFpr() else clearFprShadow();
	}

	// Call helper with up to 4 args, flushing pin only if needed
	inline function checkExc() {
		movI64(Asm.R11, Val.EXC());
		a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R11);
		a.jcc(CC.E, excLabel);
	}

	inline function addCold(fn:Void -> Void) {
		var capFpr = [fprShadowVreg[0], fprShadowVreg[1], fprShadowVreg[2], fprShadowVreg[3]];
		cold.push(() -> {
			var prevCold = inCold, prevSnap = coldFprSnap;
			inCold = true; coldFprSnap = capFpr;
			fn();
			inCold = prevCold; coldFprSnap = prevSnap;
		});
	}

	// Select hottest local vreg for R15 pinning
	function selectPin() {
		var nloc = p.localCount;
		if (nloc <= 0) return;
		var score = [for (_ in 0...nloc) 0];
		var loopDepth = [for (_ in 0...p.insLen) 0];
		for (i in 0...p.insLen) {
			var w0 = Mem.getI32(p.ins, i * 8);
			var op = w0 & 0xFF;
			if (op >= IrOp.JMP && op <= IrOp.NGTE_K_JMP) {
				var tgt = Mem.getI32(p.ins, i * 8 + 4);
				if (tgt >= 0 && tgt <= i) {
					for (k in tgt...(i + 1)) loopDepth[k]++;
				}
			}
		}
		for (i in 0...p.insLen) {
			var w0 = Mem.getI32(p.ins, i * 8);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			var c = Mem.getI32(p.ins, i * 8 + 4);
			var w = loopDepth[i] == 0 ? 1 : (loopDepth[i] == 1 ? 16 : 128);
			if (op == IrOp.NOP || op == IrOp.JMP || op == IrOp.LOOP || op == IrOp.RET_UNDEF) continue;
			if (ra < nloc) score[ra] += w;
			if (rb < nloc && (op == IrOp.MOV || (op >= IrOp.ADD && op <= IrOp.TYPEOF) || (op >= IrOp.ADD_INT && op <= IrOp.IS_NULL)
				|| (op >= IrOp.LT_JMP && op <= IrOp.NGTE_JMP) || (op >= IrOp.ADD_I32 && op <= IrOp.POST_DEC)
				|| op == IrOp.GET_PROP || op == IrOp.SET_PROP || op == IrOp.DEF_PROP || op == IrOp.GET_LEN
				|| op == IrOp.GET_ELEM || op == IrOp.SET_ELEM)) score[rb] += w;
			if (c >= 0 && c < nloc && ((op >= IrOp.ADD && op <= IrOp.GTE) || (op >= IrOp.EQ && op <= IrOp.SNEQ)
				|| op == IrOp.GET_ELEM || op == IrOp.SET_ELEM || (op >= IrOp.ADD_I32 && op <= IrOp.DIV_I32))) score[c] += w;
		}
		// Never pin a register that is read by CALL/NEW_ARR contiguous arg window or TRY/CATCH
		if (p.hasCatch) return;
		var best = -1, bestS = 8;
		for (r in 0...nloc) {
			if (score[r] > bestS) { bestS = score[r]; best = r; }
		}
		pinVreg = best;
	}

	function compile():Ptr {
		selectPin();
		var n = p.insLen;
		fastLoops = IrOpt.analyze(p, win ? 4 : 14);
		slowHdrLabels = new Map();
		for (hdr => _ in fastLoops) slowHdrLabels.set(hdr, a.newLabel());
		pcLabels = [for (_ in 0...(n + 1)) a.newLabel()];
		epiLabel = a.newLabel();
		excLabel = a.newLabel();

		// Discover fusible GET_PROP + CALL_METHOD pairs (cfg-safe straight-line window)
		skipProp = [for (_ in 0...n) false];
		fusedCallBid = new Map();
		fusedCallPic = new Map();
		var isIrTgt = [for (_ in 0...(n + 1)) false];
		if (osrPc >= 0 && osrPc < n) isIrTgt[osrPc] = true;
		for (i in 0...n) {
			var op = Mem.getI32(p.ins, i * 8) & 0xFF;
			if (IrOp.isJumpOp(op)) {
				var t = Mem.getI32(p.ins, i * 8 + 4);
				if (t >= 0 && t <= n) isIrTgt[t] = true;
			} else if (op == IrOp.SWITCH_INT) {
				var tbl = p.switches[Mem.getI32(p.ins, i * 8 + 4)];
				if (tbl.defaultPc >= 0 && tbl.defaultPc <= n) isIrTgt[tbl.defaultPc] = true;
				for (t in tbl.targets) if (t >= 0 && t <= n) isIrTgt[t] = true;
			}
		}
		var sBase = p.localCount;
		for (i in 0...n) {
			var w0 = Mem.getI32(p.ins, i * 8);
			if ((w0 & 0xFF) != IrOp.GET_PROP) continue;
			var ira = (w0 >>> 8) & 0xFFF;
			var irb = (w0 >>> 20) & 0xFFF;
			if (ira != irb + 1 || ira < sBase) continue;
			var picIdx = Mem.getI32(p.ins, i * 8 + 4);
			var pname = Mem.getPtr(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_NAME);
			var scanEnd = i + 8 < n ? i + 8 : n;
			for (j in (i + 1)...scanEnd) {
				if (isIrTgt[j]) break;
				var jw0 = Mem.getI32(p.ins, j * 8);
				var jop = jw0 & 0xFF;
				var jra = (jw0 >>> 8) & 0xFFF;
				var jrb = (jw0 >>> 20) & 0xFFF;
				if (jop == IrOp.CALL_METHOD && jrb == irb) {
					var jc = Mem.getI32(p.ins, j * 8 + 4);
					var nargs = jc & 0xFF;
					var cicIdx = jc >>> 8;
					var cicPid = Mem.getI32(p.callIcs, cicIdx * Val.CIC_SIZE + Val.CIC_PID);
					var picCnt = Mem.getI32(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_COUNT);
					var picSid0 = picCnt > 0 ? Mem.getI32(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_WAYS) : 0;
					if (cicPid >= 0 || picSid0 > 0) break;
					var bid = if (pname == Rt.sPush && nargs == 1) Rt.B_ARR_PUSH
						else if (pname == Rt.sPop && nargs == 0) Rt.B_ARR_POP
						else if (pname == Rt.sCharCodeAt && nargs == 1) Rt.B_STR_CHARCODEAT
						else if (pname == Rt.sCharAt && nargs == 1) Rt.B_STR_CHARAT
						else if (pname == Rt.sIsArray && nargs == 1) Rt.B_ARR_ISARRAY
						else if (pname == Rt.sSubstring && nargs == 1) Rt.B_STR_SUBSTRING
						else 0;
					if (bid > 0) {
						skipProp[i] = true;
						fusedCallBid.set(j, bid);
						fusedCallPic.set(j, picIdx);
					}
					break;
				}
				if (IrOp.isJumpOp(jop) || jop == IrOp.SWITCH_INT || jop == IrOp.CALL || jop == IrOp.CALL_METHOD || jop == IrOp.CALL_NEW || jop == IrOp.THROW || jop == IrOp.RET || jop == IrOp.RET_UNDEF || jop == IrOp.SET_PROP || jop == IrOp.DEF_PROP) break;
				if (jra == irb || jra == ira) break;
			}
		}

		// ---- Prologue ----
		// Entry args: (regs, fn, globals, helpers) in argReg(0..3)
		a.push(Asm.RBP);
		a.movRR(8, Asm.RBP, Asm.RSP);
		a.push(Asm.RBX);
		a.push(Asm.R12);
		a.push(Asm.R14);
		a.push(Asm.R15);
		if (win) {
			a.push(Asm.RSI);
			a.push(Asm.RDI);
		}
		// Keep RSP 16-byte aligned (R13=R_TINT pinned by outer entry trampoline!):
		// SysV: ret(8) + rbp(8) + 4 pushes(32) = 48 -> sub rsp, 64 gives 112 (16-aligned)
		// Win64: ret(8) + rbp(8) + 6 pushes(48) = 64 -> sub rsp, 96 gives 160 (16-aligned)
		var localRegsBytes = (osrPc < 0 && p.numRegs > origP.numRegs) ? ((p.numRegs * 8 + 15) & ~15) : 0;
		var subBytes = (win ? 96 : 64) + localRegsBytes;
		a.aluRI(Asm.SUB, 8, Asm.RSP, subBytes);

		// Move entry arguments into pinned registers / frame slots
		if (win) {
			a.store(8, new M(Asm.RBP, slotFn()), Asm.RDX);
			a.store(8, new M(Asm.RBP, slotGlob()), Asm.R8);
			a.movRR(8, R_HELP, Asm.R9);
			if (localRegsBytes > 0) {
				a.lea(8, R_REGS, new M(Asm.RSP, 32));
				for (i in 0...origP.argCount) {
					a.load(8, Asm.RAX, new M(Asm.RCX, i * 8));
					a.store(8, new M(R_REGS, i * 8), Asm.RAX);
				}
				if (origP.argCount < origP.localCount) {
					movI64(Asm.RAX, Val.UNDEF());
					for (i in origP.argCount...origP.localCount) a.store(8, new M(R_REGS, i * 8), Asm.RAX);
				}
				a.load(8, Asm.RAX, new M(Asm.RCX, origP.thisReg * 8));
				a.store(8, new M(R_REGS, origP.thisReg * 8), Asm.RAX);
			} else {
				a.movRR(8, R_REGS, Asm.RCX);
			}
		} else {
			a.store(8, new M(Asm.RBP, slotFn()), Asm.RSI);
			a.store(8, new M(Asm.RBP, slotGlob()), Asm.RDX);
			a.movRR(8, R_HELP, Asm.RCX);
			if (localRegsBytes > 0) {
				a.movRR(8, R_REGS, Asm.RSP);
				for (i in 0...origP.argCount) {
					a.load(8, Asm.RAX, new M(Asm.RDI, i * 8));
					a.store(8, new M(R_REGS, i * 8), Asm.RAX);
				}
				if (origP.argCount < origP.localCount) {
					movI64(Asm.RAX, Val.UNDEF());
					for (i in origP.argCount...origP.localCount) a.store(8, new M(R_REGS, i * 8), Asm.RAX);
				}
				a.load(8, Asm.RAX, new M(Asm.RDI, origP.thisReg * 8));
				a.store(8, new M(R_REGS, origP.thisReg * 8), Asm.RAX);
			} else {
				a.movRR(8, R_REGS, Asm.RDI);
			}
		}

		// Native stack overflow guard
		if (osrPc < 0) {
			var stackOvf = a.newLabel();
			a.load(8, Asm.RAX, new M(R_HELP, JitA64.H_CONST_REG_LIMIT * 8));
			a.aluRR(Asm.CMP, 8, Asm.RSP, Asm.RAX);
			a.jcc(CC.B, stackOvf);
			addCold(() -> {
				a.bind(stackOvf);
				callHelper(JitA64.H_STACK_OVF);
				a.jmp(excLabel);
			});
		}

		movI64(R_TMIN, Val.TAG_MIN());
		reloadPin();

		resetKnownF64(p.numRegs);
		clearFprShadow();
		if (osrPc >= 0) a.jmp(pcLabels[osrPc]);

		// ---- Emit IR Instructions ----
		for (pc in 0...n) {
			if (isIrTgt[pc]) clearBbState();
			a.bind(pcLabels[pc]);
			if (fastLoops.exists(pc)) {
				emitFastLoop(fastLoops.get(pc), slowHdrLabels.get(pc));
				a.bind(slowHdrLabels.get(pc));
				clearBbState();
			}
			var w0 = Mem.getI32(p.ins, pc * 8);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			var c = Mem.getI32(p.ins, pc * 8 + 4);
			emitOp(pc, op, ra, rb, c);
		}
		a.bind(pcLabels[n]);
		movI64(Asm.RAX, Val.UNDEF());

		// ---- Epilogue ----
		a.bind(epiLabel);
		if (osrPc >= 0) flushPin();
		a.aluRI(Asm.ADD, 8, Asm.RSP, subBytes);
		if (win) {
			a.pop(Asm.RDI);
			a.pop(Asm.RSI);
		}
		a.pop(Asm.R15);
		a.pop(Asm.R14);
		a.pop(Asm.R12);
		a.pop(Asm.RBX);
		a.pop(Asm.RBP);
		a.ret();

		// ---- Exception exit ----
		a.bind(excLabel);
		movI64(Asm.RAX, Val.EXC());
		a.jmp(epiLabel);

		// ---- Cold paths ----
		var ci = 0;
		while (ci < cold.length) { cold[ci](); ci++; }

		// ---- Resolve labels & patch jump tables ----
		var map = a.finish(0);
		a.patchLabelRefs();
		for (sp in switchPatches) {
			var tblPos = map != null ? map(sp.tblPos) : sp.tblPos;
			var tgs = sp.tbl.targets;
			for (i in 0...tgs.length) {
				var targetOff = a.labelPos(pcLabels[tgs[i]]);
				a.b.set32(tblPos + i * 4, targetOff - tblPos);
			}
		}

		var ptr = JitMem.emitRawBytes(a.b.b, a.b.len);
		if (!ptr.isNull()) {
			origP.jitCodeBytes += a.b.len;
			JitA64.totalCodeBytes += a.b.len;
		}
		return ptr;
	}

	// ---- Unbox double/int into XMM0 / XMM1; jumps to slow if non-number ----
	function unboxToXmm(rVal:Int, xmm:Int, slow:Int) {
		var isDbl = a.newLabel(), done = a.newLabel();
		a.aluRR(Asm.CMP, 8, rVal, R_TMIN);
		a.jcc(CC.B, isDbl);
		a.aluRR(Asm.CMP, 8, rVal, R_TINT);
		a.jcc(CC.B, slow);
		a.cvtsi2sd(4, xmm, rVal);
		a.jmp(done);
		a.bind(isDbl);
		a.movqXR(xmm, rVal);
		a.bind(done);
	}

	// Box double in XMM0 -> RAX (canonicalize NaN!)
	function boxXmm0() {
		var isNan = a.newLabel(), done = a.newLabel();
		a.ucomisdRR(Asm.XMM0, Asm.XMM0);
		a.jcc(CC.P, isNan);
		a.movqRX(Asm.RAX, Asm.XMM0);
		a.jmp(done);
		a.bind(isNan);
		movI64(Asm.RAX, Val.CANON_NAN());
		a.bind(done);
	}

	function emitOp(pc:Int, op:Int, ra:Int, rb:Int, c:Int) {
		switch op {
			case IrOp.NOP:

			case IrOp.LOAD_INT:
				movI64(Asm.RAX, Val.ofInt(c));
				storeV(ra, Asm.RAX);

			case IrOp.LOAD_K:
				var kv = Mem.getI64(p.consts, c * 8);
				movI64(Asm.RAX, kv);
				storeV(ra, Asm.RAX);
				if (Val.isDbl(kv)) setKnownF64(ra, true);

			case IrOp.LOAD_SPEC:
				movI64(Asm.RAX, Val.TAG_SPEC() | (c : I64));
				storeV(ra, Asm.RAX);

			case IrOp.LOAD_THIS:
				loadV(Asm.RAX, p.thisReg);
				storeV(ra, Asm.RAX);

			case IrOp.MOV:
				if (isKnownF64(rb)) {
					if (ra != rb) {
						var da = getKnownF64Reg(rb, Asm.XMM0, -1);
						storeF64(ra, da);
					}
				} else if (ra != rb) {
					loadV(Asm.RAX, rb);
					storeV(ra, Asm.RAX);
				}

			case IrOp.ADD:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 0, false, (0 : I64), (0 : I64))
				else emitArithBin(0, ra, rb, c, JitA64.H_ADD);
			case IrOp.SUB:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 1, false, (0 : I64), (0 : I64))
				else emitArithBin(1, ra, rb, c, JitA64.H_SUB);
			case IrOp.MUL:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 2, false, (0 : I64), (0 : I64))
				else emitArithBin(2, ra, rb, c, JitA64.H_MUL);
			case IrOp.DIV:
				emitBinF64(ra, rb, c, 3, false, (0 : I64), (0 : I64));
			case IrOp.MOD:
				emitMod(ra, rb, c);
			case IrOp.POW:
				loadV(argReg(0), rb);
				loadV(argReg(1), c);
				callHelper(JitA64.H_POW);
				checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.ADD_INT:
				emitAddSubInt(true, ra, rb, c);
			case IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
				var kv = Mem.getI64(p.consts, c * 8);
				var kind = op == IrOp.ADD_K ? 0 : (op == IrOp.SUB_K ? 1 : 2);
				if (Val.isDbl(kv) || (Val.isInt(kv) && (isKnownF64(rb) || p.hasSawDbl(pc)))) {
					var kvDbl = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
					emitBinF64(ra, rb, 0, kind, true, kvDbl, kv);
				} else {
					var hid = kind == 0 ? JitA64.H_ADD : (kind == 1 ? JitA64.H_SUB : JitA64.H_MUL);
					emitArithK(kind, ra, rb, kv, hid);
				}

			case IrOp.ADD_I32 | IrOp.SUB_I32:
				var isAdd = op == IrOp.ADD_I32;
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				loadV(Asm.RCX, c);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				a.aluRR(isAdd ? Asm.ADD : Asm.SUB, 4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb); loadV(argReg(1), c);
					callHelper(isAdd ? JitA64.H_ADD : JitA64.H_SUB); checkExc();
					a.movRR(8, argReg(0), Asm.RAX);
					callHelper(JitA64.H_TO_INT32);
					boxInt32(Asm.RAX);
					a.jmp(done);
				});

			case IrOp.DIV_I32:
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				loadV(Asm.RCX, c);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, slow);
				a.aluRI(Asm.CMP, 4, Asm.RAX, -2147483647 - 1);
				var okDiv = a.newLabel();
				a.jcc(CC.NE, okDiv);
				a.aluRI(Asm.CMP, 4, Asm.RCX, -1); a.jcc(CC.E, slow);
				a.bind(okDiv);
				a.signExtendAx(4);
				a.idiv(4, Asm.RCX);
				boxInt32(Asm.RAX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb); loadV(argReg(1), c);
					callHelper(JitA64.H_DIV); checkExc();
					a.movRR(8, argReg(0), Asm.RAX);
					callHelper(JitA64.H_TO_INT32);
					boxInt32(Asm.RAX);
					a.jmp(done);
				});

			case IrOp.NEG:
				if (isKnownF64(rb) || p.hasSawDbl(pc)) {
					emitNegF64(ra, rb);
				} else {
					var slow = a.newLabel(), dblL = a.newLabel(), done = a.newLabel();
					loadV(Asm.RAX, rb);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
					a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.E, slow); // -0 -> -0.0
					a.aluRI(Asm.CMP, 4, Asm.RAX, -2147483647 - 1); a.jcc(CC.E, slow);
					a.neg(4, Asm.RAX);
					boxInt32(Asm.RAX);
					a.bind(done);
					storeV(ra, Asm.RAX);
					addCold(() -> {
						a.bind(dblL);
						a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, slow);
						movI64(Asm.RCX, (1 : I64) << 63);
						a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
						a.jmp(done);
						a.bind(slow);
						loadV(argReg(0), rb);
						callHelper(JitA64.H_TO_NUM); checkExc();
						a.movRR(8, Asm.RCX, Asm.RAX);
						a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT);
						var snDbl = a.newLabel();
						a.jcc(CC.B, snDbl);
						a.cvtsi2sd(4, Asm.XMM0, Asm.RAX);
						a.movqRX(Asm.RAX, Asm.XMM0);
						a.bind(snDbl);
						movI64(Asm.RCX, (1 : I64) << 63);
						a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
						a.jmp(done);
					});
				}

			case IrOp.POS | IrOp.TO_NUM:
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.B, done);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, done);
				a.jmp(slow);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb);
					callHelper(JitA64.H_TO_NUM); checkExc();
					a.jmp(done);
				});

			case IrOp.INC | IrOp.DEC:
				var isInc = op == IrOp.INC;
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, ra);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.aluRI(isInc ? Asm.ADD : Asm.SUB, 4, Asm.RAX, 1);
				a.jcc(CC.O, slow);
				boxInt32(Asm.RAX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), ra);
					movI64(argReg(1), Val.ofInt(1));
					callHelper(isInc ? JitA64.H_ADD : JitA64.H_SUB); checkExc();
					a.jmp(done);
				});

			case IrOp.POST_INC | IrOp.POST_DEC:
				var isInc = op == IrOp.POST_INC;
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.movRR(8, Asm.RCX, Asm.RAX);
				a.aluRI(isInc ? Asm.ADD : Asm.SUB, 4, Asm.RCX, 1);
				a.jcc(CC.O, slow);
				boxInt32(Asm.RCX);
				storeV(rb, Asm.RCX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb);
					callHelper(JitA64.H_TO_NUM); checkExc();
					a.store(8, new M(Asm.RBP, slotTmp0()), Asm.RAX);
					a.movRR(8, argReg(0), Asm.RAX);
					movI64(argReg(1), Val.ofInt(1));
					callHelper(isInc ? JitA64.H_ADD : JitA64.H_SUB); checkExc();
					storeV(rb, Asm.RAX);
					a.load(8, Asm.RAX, new M(Asm.RBP, slotTmp0()));
					a.jmp(done);
				});

			case IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR | IrOp.SHR:
				emitBitwise(op, ra, rb, c);

			case IrOp.BNOT:
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.not(4, Asm.RAX);
				boxInt32(Asm.RAX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb);
					callHelper(JitA64.H_TO_INT32);
					a.not(4, Asm.RAX);
					boxInt32(Asm.RAX);
					a.jmp(done);
				});

			case IrOp.LNOT:
				emitTruthyJump(rb, -1, false, ra);

			case IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE:
				var rop = op - IrOp.LT;
				var fltCC:CC = switch rop { case 0: CC.B; case 1: CC.BE; case 2: CC.A; case _: CC.AE; };
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitRelCmpValF64(rop, fltCC, ra, rb, c)
				else {
					var intCC:CC = switch rop { case 0: CC.L; case 1: CC.LE; case 2: CC.G; case _: CC.GE; };
					emitRelCmpVal(rop, intCC, fltCC, ra, rb, c);
				}

			case IrOp.SEQ:  emitStrictEqVal(true, ra, rb, c);
			case IrOp.SNEQ: emitStrictEqVal(false, ra, rb, c);

			case IrOp.EQ | IrOp.NEQ:
				var isEq = op == IrOp.EQ;
				var notBothInt = a.newLabel(), notBothObj = a.newLabel(), notANull = a.newLabel();
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				loadV(Asm.RCX, c);
				movI64(Asm.R8, Val.TRUE());
				movI64(Asm.R9, Val.FALSE());
				// Fast 1: both INT
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, notBothInt);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, notBothInt);
				a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.RCX);
				a.movRR(8, Asm.RAX, isEq ? Asm.R9 : Asm.R8);
				a.cmovRR(CC.E, 8, Asm.RAX, isEq ? Asm.R8 : Asm.R9);
				a.jmp(done);
				a.bind(notBothInt);
				// Fast 2: both in Object family (FN/ARR/OBJ: signed top16 + 6 <= 2 unsigned)
				a.movRR(8, Asm.RDX, Asm.RAX); a.shiftI(Asm.SAR, 8, Asm.RDX, 48);
				a.aluRI(Asm.ADD, 8, Asm.RDX, 6); a.aluRI(Asm.CMP, 8, Asm.RDX, 2); a.jcc(CC.A, notBothObj);
				a.movRR(8, Asm.RDX, Asm.RCX); a.shiftI(Asm.SAR, 8, Asm.RDX, 48);
				a.aluRI(Asm.ADD, 8, Asm.RDX, 6); a.aluRI(Asm.CMP, 8, Asm.RDX, 2); a.jcc(CC.A, notBothObj);
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				a.movRR(8, Asm.RAX, isEq ? Asm.R9 : Asm.R8);
				a.cmovRR(CC.E, 8, Asm.RAX, isEq ? Asm.R8 : Asm.R9);
				a.jmp(done);
				a.bind(notBothObj);
				// Fast 3: either is null/undefined ((v - UNDEF) <= 1 unsigned)
				movI64(Asm.R10, Val.UNDEF());
				a.movRR(8, Asm.RDX, Asm.RAX); a.aluRR(Asm.SUB, 8, Asm.RDX, Asm.R10);
				a.aluRI(Asm.CMP, 8, Asm.RDX, 1); a.jcc(CC.A, notANull);
				a.movRR(8, Asm.RDX, Asm.RCX); a.aluRR(Asm.SUB, 8, Asm.RDX, Asm.R10);
				a.aluRI(Asm.CMP, 8, Asm.RDX, 1);
				a.movRR(8, Asm.RAX, isEq ? Asm.R9 : Asm.R8);
				a.cmovRR(CC.BE, 8, Asm.RAX, isEq ? Asm.R8 : Asm.R9);
				a.jmp(done);
				a.bind(notANull);
				a.movRR(8, Asm.RDX, Asm.RCX); a.aluRR(Asm.SUB, 8, Asm.RDX, Asm.R10);
				a.aluRI(Asm.CMP, 8, Asm.RDX, 1); a.jcc(CC.A, slow);
				a.movRR(8, Asm.RAX, isEq ? Asm.R9 : Asm.R8);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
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
					a.jcc(CC.S, excLabel);
					movI64(Asm.RDX, Val.TRUE());
					movI64(Asm.RCX, Val.FALSE());
					a.movRR(8, Asm.RAX, isEq ? Asm.RCX : Asm.RDX);
					a.cmovRR(CC.NE, 8, Asm.RAX, isEq ? Asm.RDX : Asm.RCX);
					a.jmp(done);
				});

			case IrOp.TYPEOF:
				loadV(argReg(0), rb);
				callHelper(JitA64.H_TYPEOF);
				storeV(ra, Asm.RAX);

			case IrOp.IN_OP:
				loadV(argReg(0), rb); loadV(argReg(1), c);
				callHelper(JitA64.H_IN_OP);
				storeV(ra, Asm.RAX);

			case IrOp.INSTANCEOF:
				loadV(argReg(0), rb); loadV(argReg(1), c);
				callHelper(JitA64.H_INSTOF);
				storeV(ra, Asm.RAX);

			case IrOp.IS_NULLISH:
				loadV(Asm.RAX, rb);
				movI64(Asm.RCX, Val.UNDEF());
				movI64(Asm.RDX, Val.NULL());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				var yes = a.newLabel(), done = a.newLabel();
				a.jcc(CC.E, yes);
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RDX);
				a.jcc(CC.E, yes);
				movI64(Asm.RAX, Val.FALSE());
				a.jmp(done);
				a.bind(yes);
				movI64(Asm.RAX, Val.TRUE());
				a.bind(done);
				storeV(ra, Asm.RAX);

			case IrOp.IS_UNDEF | IrOp.IS_NULL:
				loadV(Asm.RAX, rb);
				movI64(Asm.RCX, op == IrOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				movI64(Asm.RDX, Val.TRUE()); movI64(Asm.RAX, Val.FALSE());
				a.cmovRR(CC.E, 8, Asm.RAX, Asm.RDX);
				storeV(ra, Asm.RAX);

			case IrOp.JMP:
				if (slowHdrLabels.exists(c) && pc >= c && pc <= fastLoops.get(c).backPc) {
					a.jmp(slowHdrLabels.get(c));
				} else {
					a.jmp(pcLabels[c]);
				}

			case IrOp.LOOP:
				// Already in JIT code

			case IrOp.JMP_T:
				emitTruthyJump(ra, pcLabels[c], true, -1);

			case IrOp.JMP_F:
				emitTruthyJump(ra, pcLabels[c], false, -1);

			case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
				| IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
				| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
				| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP:
				emitCmpJump(pc, op, ra, rb, c);

			case IrOp.SWITCH_INT:
				emitSwitchInt(ra, c);

			case IrOp.GET_GLOB:
				var undefL = a.newLabel();
				a.load(8, Asm.RCX, new M(Asm.RBP, slotGlob()));
				a.load(8, Asm.RAX, new M(Asm.RCX, c * 8));
				movI64(Asm.RDX, Val.HOLE());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RDX);
				a.jcc(CC.E, undefL);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(undefL);
					a.movRI(4, argReg(0), c);
					callHelper(JitA64.H_REF_ERR);
					a.jmp(excLabel);
				});

			case IrOp.GET_GLOB_UNDEF:
				a.load(8, Asm.RCX, new M(Asm.RBP, slotGlob()));
				a.load(8, Asm.RAX, new M(Asm.RCX, c * 8));
				movI64(Asm.RDX, Val.HOLE());
				movI64(Asm.R8, Val.UNDEF());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RDX);
				a.cmovRR(CC.E, 8, Asm.RAX, Asm.R8);
				storeV(ra, Asm.RAX);

			case IrOp.SET_GLOB:
				loadV(Asm.RAX, ra);
				a.load(8, Asm.RCX, new M(Asm.RBP, slotGlob()));
				a.store(8, new M(Asm.RCX, c * 8), Asm.RAX);

			case IrOp.GLOBAL_DECL:
				flushPin();
				a.movRI(4, argReg(0), p.id);
				a.movRI(4, argReg(1), c);
				a.movRR(8, argReg(2), R_REGS);
				a.load(8, argReg(3), new M(Asm.RBP, slotFn()));
				callHelper(JitA64.H_GLOB_DECL);
				reloadPin();

			case IrOp.GET_PROP:
				if (!skipProp[pc]) emitGetPropIC(ra, rb, c);

			case IrOp.SET_PROP | IrOp.DEF_PROP:
				emitSetPropIC(ra, rb, c);

			case IrOp.GET_LEN:
				var notArr = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				checkTag(Asm.RAX, 5); // T_ARR
				a.jcc(CC.NE, notArr);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(4, Asm.RAX, new M(Asm.RCX, Val.ARR_LEN));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(notArr);
				checkTag(Asm.RAX, 3); // T_STR
				a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(4, Asm.RAX, new M(Asm.RCX, Val.STR_LEN));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					loadV(argReg(0), rb);
					callHelper(JitA64.H_GET_LEN); checkExc();
					a.jmp(done);
				});

			case IrOp.GET_ELEM:
				emitGetElemIC(ra, rb, c);

			case IrOp.SET_ELEM:
				emitSetElemIC(ra, rb, c);

			case IrOp.DEL_ELEM:
				loadV(argReg(0), rb); loadV(argReg(1), c);
				callHelper(JitA64.H_DEL_ELEM); checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.NEW_OBJ:
				emitInlineNewObj(ra, true);

			case IrOp.NEW_ARR:
				if (c == 0 || c == 1) {
					emitInlineNewArr(ra, rb, c);
				} else {
					flushPin();
					a.lea(8, argReg(0), new M(R_REGS, rb * 8));
					a.movRI(4, argReg(1), c);
					callHelper(JitA64.H_NEW_ARR);
					storeV(ra, Asm.RAX);
				}

			case IrOp.DEF_ARR_EL:
				loadV(argReg(0), ra);
				loadV(argReg(1), rb);
				loadV(argReg(2), c);
				movPtr(argReg(3), Ptr.nil());
				callHelper(JitA64.H_SET_ELEM); checkExc();

			case IrOp.APPEND_ARR:
				loadV(argReg(0), ra);
				loadV(argReg(1), rb);
				callHelper(JitA64.H_APPEND_ARR);

			case IrOp.SET_PROTO:
				loadV(argReg(0), ra); loadV(argReg(1), rb);
				callHelper(JitA64.H_SET_PROTO);

			case IrOp.COPY_PROPS:
				loadV(argReg(0), ra); loadV(argReg(1), rb);
				callHelper(JitA64.H_COPY_PROPS);

			case IrOp.REGEXP:
				loadV(argReg(0), rb); loadV(argReg(1), c);
				callHelper(JitA64.H_REGEXP);
				checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.CLOSURE:
				var childP = Ir.protos[c];
				var nup = childP.closureVars.length;
				if (nup <= 32) {
					flushPin();
					var slow = a.newLabel(), done = a.newLabel();
					var hasParentUpv = false;
					var nLocal = 0;
					for (i in 0...nup) {
						if (childP.closureVars[i].isLocal) nLocal++ else hasParentUpv = true;
					}
					var upvAlloc = nup > 0 ? (Val.GC_HDR + nup * 8) : 0;
					var baseAlloc = Val.GC_FN_ALLOC + upvAlloc;
					var maxAlloc = baseAlloc + nLocal * Val.GC_CELL_ALLOC;
					a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_HEAP_CTL * 8));
					a.load(8, Asm.RAX, new M(Asm.R8, Val.HCTL_BUMP));
					a.lea(8, Asm.RCX, new M(Asm.RAX, maxAlloc));
					a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R8, Val.HCTL_LIMIT));
					a.jcc(CC.A, slow);
					a.lea(8, Asm.R11, new M(Asm.RAX, baseAlloc)); // R11 = bump cursor after Fn+Upvals
					// Init Fn header & fields (RAX = fnHdr -> fnPayload)
					a.movRI64(Asm.R10, Val.GC_FN_ALLOC, Val.GC_FN);
					a.store(8, new M(Asm.RAX, 0), Asm.R10);
					a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = Fn*
					a.storeI(4, new M(Asm.RAX, Val.FN_PROTO_ID), c);
					a.storeI(4, new M(Asm.RAX, Val.FN_ARITY), childP.argCount);
					movI64(Asm.RCX, childP.meta.toI64());
					a.store(8, new M(Asm.RAX, Val.FN_META), Asm.RCX);
					if (nup > 0) {
						a.lea(8, Asm.RDX, new M(Asm.RAX, Val.FN_SIZE)); // RDX = upvHdr
						a.movRI64(Asm.R10, upvAlloc, Val.GC_UPVALS);
						a.store(8, new M(Asm.RDX, 0), Asm.R10);
						a.aluRI(Asm.ADD, 8, Asm.RDX, Val.GC_HDR); // RDX = upvPayload
						a.store(8, new M(Asm.RAX, Val.FN_UPVALS), Asm.RDX);
						if (hasParentUpv) {
							a.load(8, Asm.R9, new M(Asm.RBP, slotFn()));
							a.load(8, Asm.R9, new M(Asm.R9, Val.FN_UPVALS));
						}
						for (i in 0...nup) {
							var cv = childP.closureVars[i];
							if (cv.isLocal) {
								var slot = cv.isArg ? cv.varIdx : (p.argCount + cv.varIdx);
								var isCell = a.newLabel(), gotCell = a.newLabel();
								a.load(8, Asm.RCX, new M(R_REGS, slot * 8));
								a.movRR(8, Asm.R10, Asm.RCX);
								a.shiftI(Asm.SAR, 8, Asm.R10, 48);
								a.aluRI(Asm.CMP, 8, Asm.R10, -7); // T_CELL
								a.jcc(CC.E, isCell);
								// Inline-allocate 16B Cell at R11
								a.movRI64(Asm.R10, Val.GC_CELL_ALLOC, Val.GC_CELL);
								a.store(8, new M(Asm.R11, 0), Asm.R10);
								a.lea(8, Asm.R10, new M(Asm.R11, Val.GC_HDR)); // R10 = Cell*
								a.store(8, new M(Asm.R10, 0), Asm.RCX);
								a.aluRI(Asm.ADD, 8, Asm.R11, Val.GC_CELL_ALLOC);
								movI64(Asm.RCX, Val.TAG_CELL());
								a.aluRR(Asm.OR, 8, Asm.RCX, Asm.R10);
								a.store(8, new M(R_REGS, slot * 8), Asm.RCX);
								a.movRR(8, Asm.RCX, Asm.R10);
								a.jmp(gotCell);
								a.bind(isCell);
								untagPtr(Asm.RCX, Asm.RCX);
								a.bind(gotCell);
								a.store(8, new M(Asm.RDX, i * 8), Asm.RCX);
							} else {
								a.load(8, Asm.RCX, new M(Asm.R9, cv.varIdx * 8));
								a.store(8, new M(Asm.RDX, i * 8), Asm.RCX);
							}
						}
					} else {
						a.storeI(8, new M(Asm.RAX, Val.FN_UPVALS), 0);
					}
					a.store(8, new M(Asm.R8, Val.HCTL_BUMP), Asm.R11);
					a.storeI(8, new M(Asm.RAX, Val.FN_PROPS), 0);
					movI64(Asm.RCX, Val.NULL());
					a.store(8, new M(Asm.RAX, Val.FN_CTOR_PROTO), Asm.RCX);
					a.storeI(8, new M(Asm.RAX, Val.FN_CTOR_SHAPE), 0);
					a.store(8, new M(Asm.RAX, Val.FN_PROTO), Asm.RCX);
					a.store(8, new M(Asm.RAX, Val.FN_HOME), Asm.RCX);
					movI64(Asm.RCX, Val.TAG_FN());
					a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
					a.bind(done);
					storeV(ra, Asm.RAX);
					addCold(() -> {
						a.bind(slow);
						a.movRI(4, argReg(0), c);
						a.movRI(4, argReg(1), p.id);
						a.movRR(8, argReg(2), R_REGS);
						a.load(8, argReg(3), new M(Asm.RBP, slotFn()));
						callHelper(JitA64.H_CLOSURE);
						reloadPin();
						a.jmp(done);
					});
				} else {
					flushPin();
					a.movRI(4, argReg(0), c);
					a.movRI(4, argReg(1), p.id);
					a.movRR(8, argReg(2), R_REGS);
					a.load(8, argReg(3), new M(Asm.RBP, slotFn()));
					callHelper(JitA64.H_CLOSURE);
					reloadPin();
					storeV(ra, Asm.RAX);
				}

			case IrOp.NEW_CELL | IrOp.NEW_CELL_UNINIT:
				var slow = a.newLabel(), done = a.newLabel();
				if (op == IrOp.NEW_CELL) loadV(Asm.RDX, ra) else movI64(Asm.RDX, Val.UNDEF());
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_HEAP_CTL * 8));
				a.load(8, Asm.RAX, new M(Asm.R8, Val.HCTL_BUMP));
				a.lea(8, Asm.RCX, new M(Asm.RAX, Val.GC_CELL_ALLOC));
				a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R8, Val.HCTL_LIMIT));
				a.jcc(CC.A, slow);
				a.store(8, new M(Asm.R8, Val.HCTL_BUMP), Asm.RCX);
				a.movRI64(Asm.R10, Val.GC_CELL_ALLOC, Val.GC_CELL);
				a.store(8, new M(Asm.RAX, 0), Asm.R10);
				a.store(8, new M(Asm.RAX, Val.GC_HDR), Asm.RDX);
				a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR);
				movI64(Asm.RCX, Val.TAG_CELL());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					a.movRR(8, argReg(0), Asm.RDX);
					callHelper(JitA64.H_NEW_CELL);
					a.jmp(done);
				});

			case IrOp.CLOSE_LOC:
				loadV(argReg(0), ra);
				callHelper(JitA64.H_CLOSE_LOC);
				storeV(ra, Asm.RAX);

			case IrOp.GET_CELL:
				loadV(Asm.RAX, rb);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(8, Asm.RAX, new M(Asm.RCX, 0));
				storeV(ra, Asm.RAX);

			case IrOp.SET_CELL:
				loadV(Asm.RAX, ra);
				untagPtr(Asm.RCX, Asm.RAX);
				loadV(Asm.RDX, rb);
				a.store(8, new M(Asm.RCX, 0), Asm.RDX);

			case IrOp.GET_UPVAL:
				a.load(8, Asm.RCX, new M(Asm.RBP, slotFn()));
				a.load(8, Asm.RCX, new M(Asm.RCX, Val.FN_UPVALS));
				a.load(8, Asm.RCX, new M(Asm.RCX, c * 8));
				a.load(8, Asm.RAX, new M(Asm.RCX, 0));
				storeV(ra, Asm.RAX);

			case IrOp.SET_UPVAL:
				loadV(Asm.RDX, ra);
				a.load(8, Asm.RCX, new M(Asm.RBP, slotFn()));
				a.load(8, Asm.RCX, new M(Asm.RCX, Val.FN_UPVALS));
				a.load(8, Asm.RCX, new M(Asm.RCX, c * 8));
				a.store(8, new M(Asm.RCX, 0), Asm.RDX);

			case IrOp.INC_UPVAL:
				var slow = a.newLabel(), done = a.newLabel();
				a.load(8, Asm.RCX, new M(Asm.RBP, slotFn()));
				a.load(8, Asm.RCX, new M(Asm.RCX, Val.FN_UPVALS));
				a.load(8, Asm.R8, new M(Asm.RCX, c * 8));
				a.load(8, Asm.RAX, new M(Asm.R8, 0));
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.aluRI(Asm.ADD, 4, Asm.RAX, 1); a.jcc(CC.O, slow);
				boxInt32(Asm.RAX);
				a.store(8, new M(Asm.R8, 0), Asm.RAX);
				a.bind(done);
				addCold(() -> {
					a.bind(slow);
					a.load(8, Asm.RCX, new M(Asm.RBP, slotFn()));
					a.load(8, Asm.RCX, new M(Asm.RCX, Val.FN_UPVALS));
					a.load(8, Asm.R8, new M(Asm.RCX, c * 8));
					a.store(8, new M(Asm.RBP, slotTmp0()), Asm.R8);
					a.load(8, argReg(0), new M(Asm.R8, 0));
					movI64(argReg(1), Val.ofInt(1));
					callHelper(JitA64.H_ADD); checkExc();
					a.load(8, Asm.R8, new M(Asm.RBP, slotTmp0()));
					a.store(8, new M(Asm.R8, 0), Asm.RAX);
					a.jmp(done);
				});

			case IrOp.THIS_FUNC:
				a.load(8, Asm.RAX, new M(Asm.RBP, slotFn()));
				movI64(Asm.RCX, Val.TAG_FN());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
				storeV(ra, Asm.RAX);

			case IrOp.TO_STR:
				loadV(argReg(0), rb);
				callHelper(JitA64.H_TO_STR); checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.TO_OBJ:
				loadV(argReg(0), rb);
				callHelper(JitA64.H_TO_OBJ); checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.FOR_IN_START:
				loadV(argReg(0), rb);
				callHelper(JitA64.H_FORIN_ST);
				storeV(ra, Asm.RAX);

			case IrOp.FOR_IN_NEXT:
				loadV(argReg(0), c);
				callHelper(JitA64.H_FORIN_NX);
				movI64(Asm.RCX, Val.HOLE());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				var doneL = a.newLabel(), endL = a.newLabel();
				a.jcc(CC.E, doneL);
				storeV(ra, Asm.RAX);
				movI64(Asm.RAX, Val.FALSE());
				storeV(rb, Asm.RAX);
				a.jmp(endL);
				a.bind(doneL);
				movI64(Asm.RAX, Val.UNDEF()); storeV(ra, Asm.RAX);
				movI64(Asm.RAX, Val.TRUE()); storeV(rb, Asm.RAX);
				a.bind(endL);

			case IrOp.FOR_OF_START:
				loadV(argReg(0), ra);
				callHelper(JitA64.H_FOROF_ST);
				storeV(ra, Asm.RAX);
				movI64(Asm.RAX, Val.UNDEF());
				storeV(rb, Asm.RAX);
				storeV(c, Asm.RAX);

			case IrOp.FOR_OF_NEXT:
				loadV(argReg(0), c);
				callHelper(JitA64.H_FOROF_NX);
				movI64(Asm.RCX, Val.HOLE());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				var doneL = a.newLabel(), endL = a.newLabel();
				a.jcc(CC.E, doneL);
				storeV(ra, Asm.RAX);
				movI64(Asm.RAX, Val.FALSE()); storeV(rb, Asm.RAX);
				a.jmp(endL);
				a.bind(doneL);
				movI64(Asm.RAX, Val.UNDEF()); storeV(ra, Asm.RAX);
				movI64(Asm.RAX, Val.TRUE()); storeV(rb, Asm.RAX);
				a.bind(endL);

			case IrOp.THROW:
				loadV(argReg(0), ra);
				callHelper(JitA64.H_THROW);
				a.jmp(excLabel);

			case IrOp.DEF_METHOD:
				var ki = c & 0xFFFF;
				var flags = (c >>> 16) & 0xFF;
				loadV(argReg(0), ra);
				loadV(argReg(1), rb);
				movPtr(argReg(2), Val.asPtr(Mem.getI64(p.consts, ki * 8)));
				a.movRI(4, argReg(3), flags);
				callHelper(JitA64.H_DEF_METH);

			case IrOp.DEF_METHOD_COMP:
				loadV(argReg(0), ra);
				loadV(argReg(1), rb);
				loadV(argReg(2), c);
				movPtr(argReg(3), Ptr.nil());
				callHelper(JitA64.H_SET_ELEM); checkExc();

			case IrOp.REST_ARGS:
				callHelper(JitA64.H_REST_ARGS);
				storeV(ra, Asm.RAX);

			case IrOp.CHECK_CTOR:
				var badL = a.newLabel(), okL = a.newLabel();
				a.load(8, Asm.R10, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
				a.load(8, Asm.RAX, new M(Asm.R10, 0));
				movI64(Asm.RCX, Val.UNDEF());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				a.jcc(CC.E, badL);
				a.bind(okL);
				addCold(() -> {
					a.bind(badL);
					callHelper(JitA64.H_CHECK_CTOR); checkExc();
					a.jmp(okL);
				});

			case IrOp.NEW_TARGET:
				a.load(8, Asm.R10, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
				a.load(8, Asm.RAX, new M(Asm.R10, 0));
				storeV(ra, Asm.RAX);

			case IrOp.CHECK_CTOR_RET:
				var isObjL = a.newLabel(), badL = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, rb);
				a.movRR(8, Asm.RCX, Asm.RAX);
				a.shiftI(Asm.SAR, 8, Asm.RCX, 48);
				a.aluRI(Asm.ADD, 8, Asm.RCX, 6); // FN=-6->0, ARR=-5->1, OBJ=-4->2
				a.aluRI(Asm.CMP, 8, Asm.RCX, 2);
				a.jcc(CC.BE, isObjL);
				movI64(Asm.RCX, Val.UNDEF());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				a.jcc(CC.NE, badL);
				movI64(Asm.RAX, Val.TRUE());
				a.jmp(done);
				a.bind(isObjL);
				movI64(Asm.RAX, Val.FALSE());
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(badL);
					callHelper(JitA64.H_THROW_CTOR_RET); checkExc();
					a.jmp(done);
				});

			case IrOp.HOME_OBJECT:
				a.load(8, Asm.RCX, new M(Asm.RBP, slotFn()));
				a.load(8, Asm.RAX, new M(Asm.RCX, Val.FN_HOME));
				storeV(ra, Asm.RAX);

			case IrOp.SET_HOME_OBJ:
				var skipL = a.newLabel();
				loadV(Asm.RCX, rb);
				checkTag(Asm.RCX, 6); a.jcc(CC.NE, skipL);
				untagPtr(Asm.RCX, Asm.RCX);
				loadV(Asm.RAX, ra);
				a.store(8, new M(Asm.RCX, Val.FN_HOME), Asm.RAX);
				a.bind(skipL);

			case IrOp.GET_SUPER:
				var notFn = a.newLabel(), notObj = a.newLabel(), notArr = a.newLabel(), checkZero = a.newLabel(), done = a.newLabel();
				loadV(Asm.RCX, rb);
				a.movRR(8, Asm.RDX, Asm.RCX);
				a.shiftI(Asm.SAR, 8, Asm.RDX, 48);
				a.aluRI(Asm.CMP, 8, Asm.RDX, -6); a.jcc(CC.NE, notFn);
				untagPtr(Asm.R8, Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R8, Val.FN_PROTO));
				a.jmp(checkZero);
				a.bind(notFn);
				a.aluRI(Asm.CMP, 8, Asm.RDX, -4); a.jcc(CC.NE, notObj);
				untagPtr(Asm.R8, Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R8, Val.OBJ_PROTO));
				a.jmp(checkZero);
				a.bind(notObj);
				a.aluRI(Asm.CMP, 8, Asm.RDX, -5); a.jcc(CC.NE, notArr);
				untagPtr(Asm.R8, Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R8, Val.ARR_PROTO));
				a.bind(checkZero);
				a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.E, notArr);
				a.jmp(done);
				a.bind(notArr);
				movI64(Asm.RAX, Val.NULL());
				a.bind(done);
				storeV(ra, Asm.RAX);

			case IrOp.GET_SUPER_VAL:
				loadV(argReg(0), rb);
				loadV(argReg(1), c);
				callHelper(JitA64.H_GET_SUPER_VAL); checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.APPLY_CALL:
				loadV(argReg(0), rb);
				loadV(argReg(1), rb + 1);
				loadV(argReg(2), rb + 2);
				callHelper(JitA64.H_APPLY_CALL); checkExc();
				storeV(ra, Asm.RAX);

			case IrOp.CALL:
				emitCall(pc, ra, rb, c, false, false);

			case IrOp.CALL_METHOD:
				emitCall(pc, ra, rb, c, true, false);

			case IrOp.CALL_NEW:
				emitCall(pc, ra, rb, c, false, true);

			case IrOp.RET:
				loadV(Asm.RAX, ra);
				a.jmp(epiLabel);

			case IrOp.RET_UNDEF:
				movI64(Asm.RAX, Val.UNDEF());
				a.jmp(epiLabel);

			case _:
				// Unhandled op: return UNDEF (filtered by isEligible)
				movI64(Asm.RAX, Val.UNDEF());
		}
	}

	// ---- Arithmetic Emitters ----

	function emitArithBin(kind:Int, ra:Int, rb:Int, rc:Int, helperId:Int) {
		var dblL = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
		a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, dblL);
		if (kind == 0) {
			a.aluRR(Asm.ADD, 4, Asm.RAX, Asm.RCX);
			a.jcc(CC.O, dblL);
		} else if (kind == 1) {
			a.aluRR(Asm.SUB, 4, Asm.RAX, Asm.RCX);
			a.jcc(CC.O, dblL);
		} else {
			// Check -0 case: (0 * neg) or (neg * 0) -> double
			a.movRR(4, Asm.RDX, Asm.RAX);
			a.imulRR(4, Asm.RAX, Asm.RCX);
			a.jcc(CC.O, dblL);
			a.testRR(4, Asm.RAX, Asm.RAX);
			var okMul = a.newLabel();
			a.jcc(CC.NE, okMul);
			a.aluRR(Asm.OR, 4, Asm.RDX, Asm.RCX);
			a.testRR(4, Asm.RDX, Asm.RDX);
			a.jcc(CC.S, dblL); // negative zero!
			a.bind(okMul);
		}
		boxInt32(Asm.RAX);
		a.bind(done);
		storeV(ra, Asm.RAX);

		addCold(() -> {
			a.bind(dblL);
			loadV(Asm.RAX, rb);
			loadV(Asm.RCX, rc);
			unboxToXmm(Asm.RAX, Asm.XMM0, slow);
			unboxToXmm(Asm.RCX, Asm.XMM0 + 1, slow);
			a.sdRR(kind == 0 ? 0x58 : (kind == 1 ? 0x5C : 0x59), Asm.XMM0, Asm.XMM0 + 1);
			boxXmm0();
			a.jmp(done);

			a.bind(slow);
			loadV(argReg(0), rb);
			loadV(argReg(1), rc);
			callHelper(helperId); checkExc();
			a.jmp(done);
		});
	}

	function emitArithK(kind:Int, ra:Int, rb:Int, kv:I64, helperId:Int) {
		var dblL = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		movI64(Asm.RCX, kv);
		if (Val.isInt(kv)) {
			a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
			if (kind == 0) {
				a.aluRR(Asm.ADD, 4, Asm.RAX, Asm.RCX); a.jcc(CC.O, dblL);
			} else if (kind == 1) {
				a.aluRR(Asm.SUB, 4, Asm.RAX, Asm.RCX); a.jcc(CC.O, dblL);
			} else {
				a.movRR(4, Asm.RDX, Asm.RAX);
				a.imulRR(4, Asm.RAX, Asm.RCX); a.jcc(CC.O, dblL);
				a.testRR(4, Asm.RAX, Asm.RAX);
				var okM = a.newLabel();
				a.jcc(CC.NE, okM);
				a.aluRR(Asm.OR, 4, Asm.RDX, Asm.RCX);
				a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, dblL);
				a.bind(okM);
			}
			boxInt32(Asm.RAX);
		} else {
			a.jmp(dblL);
		}
		a.bind(done);
		storeV(ra, Asm.RAX);
		addCold(() -> {
			a.bind(dblL);
			loadV(Asm.RAX, rb);
			movI64(Asm.RCX, kv);
			unboxToXmm(Asm.RAX, Asm.XMM0, slow);
			unboxToXmm(Asm.RCX, Asm.XMM0 + 1, slow);
			a.sdRR(kind == 0 ? 0x58 : (kind == 1 ? 0x5C : 0x59), Asm.XMM0, Asm.XMM0 + 1);
			boxXmm0();
			a.jmp(done);
			a.bind(slow);
			loadV(argReg(0), rb); movI64(argReg(1), kv);
			callHelper(helperId); checkExc();
			a.jmp(done);
		});
	}

	function emitAddSubInt(isAdd:Bool, ra:Int, rb:Int, k:Int) {
		var dblL = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
		a.aluRI(isAdd ? Asm.ADD : Asm.SUB, 4, Asm.RAX, k);
		a.jcc(CC.O, dblL);
		boxInt32(Asm.RAX);
		a.bind(done);
		storeV(ra, Asm.RAX);

		addCold(() -> {
			a.bind(dblL);
			loadV(Asm.RAX, rb);
			unboxToXmm(Asm.RAX, Asm.XMM0, slow);
			a.movRI(4, Asm.RCX, k);
			a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
			a.sdRR(isAdd ? 0x58 : 0x5C, Asm.XMM0, Asm.XMM0 + 1);
			boxXmm0();
			a.jmp(done);

			a.bind(slow);
			loadV(argReg(0), rb);
			movI64(argReg(1), Val.ofInt(k));
			callHelper(isAdd ? JitA64.H_ADD : JitA64.H_SUB); checkExc();
			a.jmp(done);
		});
	}

	// Inline F64 hot-path binary arithmetic (0=ADD, 1=SUB, 2=MUL, 3=DIV) with XMM2..XMM5 shadow cache!
	function emitBinF64(ra:Int, rb:Int, rc:Int, kind:Int, isK:Bool, kvDbl:I64, origKv:I64) {
		var kF1 = isKnownF64(rb);
		var kF2 = isK ? true : isKnownF64(rc);
		var bothKnownF64 = kF1 && kF2;
		var sameOp = !isK && rb == rc;
		var canKeepF64 = bothKnownF64 || kind != 0;
		var slow = a.newLabel();
		var done = a.newLabel();
		var aNotDbl = -1, aGot = -1;
		var bNotDbl = -1, bGot = -1;

		var da:Int;
		if (kF1) {
			da = getKnownF64Reg(rb, Asm.XMM0, -1);
		} else {
			loadV(Asm.RAX, rb);
			aNotDbl = a.newLabel();
			aGot = a.newLabel();
			a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, aNotDbl);
			a.movqXR(Asm.XMM0, Asm.RAX);
			a.bind(aGot);
			da = Asm.XMM0;
		}

		var db:Int;
		if (sameOp) {
			db = da;
		} else if (isK) {
			movI64(Asm.R11, kvDbl);
			a.movqXR(Asm.XMM0 + 1, Asm.R11);
			db = Asm.XMM0 + 1;
		} else if (kF2) {
			db = getKnownF64Reg(rc, Asm.XMM0 + 1, da);
		} else {
			loadV(Asm.RCX, rc);
			bNotDbl = a.newLabel();
			bGot = a.newLabel();
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, bNotDbl);
			a.movqXR(Asm.XMM0 + 1, Asm.RCX);
			a.bind(bGot);
			db = Asm.XMM0 + 1;
		}

		var sseOp = switch kind { case 0: 0x58; case 1: 0x5C; case 2: 0x59; case _: 0x5E; };
		var dDst = canKeepF64 ? pickF64Dst(ra, da, db) : Asm.XMM0;
		// 2-address SSE2: never clobber live da/db before reading!
		if (dDst == da) {
			a.sdRR(sseOp, dDst, db);
		} else if (dDst == db && (kind == 0 || kind == 2)) {
			a.sdRR(sseOp, dDst, da);
		} else if (dDst == db) {
			a.movsdRR(Asm.XMM0, da);
			a.sdRR(sseOp, Asm.XMM0, db);
			a.movsdRR(dDst, Asm.XMM0);
		} else {
			a.movsdRR(dDst, da);
			a.sdRR(sseOp, dDst, db);
		}

		if (bothKnownF64) {
			storeF64(ra, dDst);
			return;
		}

		if (canKeepF64) {
			a.bind(done);
			storeF64(ra, dDst);
		} else {
			a.movqRX(Asm.RAX, dDst);
			a.bind(done);
			storeV(ra, Asm.RAX);
		}

		addCold(() -> {
			if (aNotDbl >= 0) {
				a.bind(aNotDbl);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.cvtsi2sd(4, Asm.XMM0, Asm.RAX);
				a.jmp(aGot);
			}
			if (bNotDbl >= 0) {
				a.bind(bNotDbl);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.jmp(bGot);
			}
			a.bind(slow);
			loadV(argReg(0), rb);
			if (isK) movI64(argReg(1), origKv) else loadV(argReg(1), rc);
			callHelper(kind == 0 ? JitA64.H_ADD : kind == 1 ? JitA64.H_SUB : kind == 2 ? JitA64.H_MUL : JitA64.H_DIV);
			checkExc();
			if (canKeepF64) {
				var sIsInt = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, sIsInt);
				a.movqXR(dDst, Asm.RAX);
				a.jmp(done);
				a.bind(sIsInt);
				a.cvtsi2sd(4, dDst, Asm.RAX);
			}
			a.jmp(done);
		});
	}

	function emitNegF64(ra:Int, rb:Int) {
		var kF = isKnownF64(rb);
		if (kF) {
			var da = getKnownF64Reg(rb, Asm.XMM0, -1);
			var dDst = pickF64Dst(ra, da, -1);
			a.movqRX(Asm.RAX, da);
			movI64(Asm.RCX, (1 : I64) << 63);
			a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
			a.movqXR(dDst, Asm.RAX);
			storeF64(ra, dDst);
			return;
		}
		var notDbl = a.newLabel(), gotA = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, notDbl);
		a.bind(gotA);
		movI64(Asm.RCX, (1 : I64) << 63);
		a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
		var dDst = pickF64Dst(ra, -1, -1);
		a.movqXR(dDst, Asm.RAX);
		a.bind(done);
		storeF64(ra, dDst);
		addCold(() -> {
			a.bind(notDbl);
			a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
			a.cvtsi2sd(4, Asm.XMM0, Asm.RAX);
			a.movqRX(Asm.RAX, Asm.XMM0);
			a.jmp(gotA);
			a.bind(slow);
			loadV(argReg(0), rb);
			callHelper(JitA64.H_TO_NUM); checkExc();
			var snDbl = a.newLabel();
			a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, snDbl);
			a.cvtsi2sd(4, Asm.XMM0, Asm.RAX);
			a.movqRX(Asm.RAX, Asm.XMM0);
			a.bind(snDbl);
			movI64(Asm.RCX, (1 : I64) << 63);
			a.aluRR(Asm.XOR, 8, Asm.RAX, Asm.RCX);
			a.movqXR(dDst, Asm.RAX);
			a.jmp(done);
		});
	}

	function emitDiv(ra:Int, rb:Int, rc:Int) {
		var slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		unboxToXmm(Asm.RAX, Asm.XMM0, slow);
		unboxToXmm(Asm.RCX, Asm.XMM0 + 1, slow);
		a.sdRR(0x5E, Asm.XMM0, Asm.XMM0 + 1);
		boxXmm0();
		a.bind(done);
		storeV(ra, Asm.RAX);
		addCold(() -> {
			a.bind(slow);
			loadV(argReg(0), rb); loadV(argReg(1), rc);
			callHelper(JitA64.H_DIV); checkExc();
			a.jmp(done);
		});
	}

	function emitMod(ra:Int, rb:Int, rc:Int) {
		var slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
		a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
		a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.LE, slow);
		a.testRR(4, Asm.RAX, Asm.RAX); a.jcc(CC.S, slow);
		a.signExtendAx(4);
		a.idiv(4, Asm.RCX);
		a.movRR(4, Asm.RAX, Asm.RDX);
		a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
		a.bind(done);
		storeV(ra, Asm.RAX);
		addCold(() -> {
			a.bind(slow);
			loadV(argReg(0), rb); loadV(argReg(1), rc);
			callHelper(JitA64.H_MOD); checkExc();
			a.jmp(done);
		});
	}

	function emitBitwise(op:Int, ra:Int, rb:Int, rc:Int) {
		var slow = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
		a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
		var isShr = op == IrOp.SHR;
		switch op {
			case IrOp.BAND: a.aluRR(Asm.AND, 4, Asm.RAX, Asm.RCX);
			case IrOp.BOR:  a.aluRR(Asm.OR, 4, Asm.RAX, Asm.RCX);
			case IrOp.BXOR: a.aluRR(Asm.XOR, 4, Asm.RAX, Asm.RCX);
			case IrOp.SHL:  a.shiftCl(Asm.SHL, 4, Asm.RAX);
			case IrOp.SAR:  a.shiftCl(Asm.SAR, 4, Asm.RAX);
			case IrOp.SHR:
				a.shiftCl(Asm.SHR, 4, Asm.RAX);
				a.testRR(4, Asm.RAX, Asm.RAX);
				var shrBig = a.newLabel();
				a.jcc(CC.S, shrBig);
				addCold(() -> {
					a.bind(shrBig);
					a.movRR(4, Asm.RAX, Asm.RAX); // zero-extend u32 -> i64
					a.cvtsi2sd(8, Asm.XMM0, Asm.RAX);
					a.movqRX(Asm.RAX, Asm.XMM0);
					a.jmp(done);
				});
			case _:
		}
		boxInt32(Asm.RAX);
		a.bind(done);
		storeV(ra, Asm.RAX);

		addCold(() -> {
			a.bind(slow);
			loadV(argReg(0), rb);
			callHelper(JitA64.H_TO_INT32);
			a.store(4, new M(Asm.RBP, slotTmp0()), Asm.RAX);
			loadV(argReg(0), rc);
			callHelper(JitA64.H_TO_INT32);
			a.movRR(4, Asm.RCX, Asm.RAX);
			a.load(4, Asm.RAX, new M(Asm.RBP, slotTmp0()));
			switch op {
				case IrOp.BAND: a.aluRR(Asm.AND, 4, Asm.RAX, Asm.RCX);
				case IrOp.BOR:  a.aluRR(Asm.OR, 4, Asm.RAX, Asm.RCX);
				case IrOp.BXOR: a.aluRR(Asm.XOR, 4, Asm.RAX, Asm.RCX);
				case IrOp.SHL:  a.shiftCl(Asm.SHL, 4, Asm.RAX);
				case IrOp.SAR:  a.shiftCl(Asm.SAR, 4, Asm.RAX);
				case IrOp.SHR:
					a.shiftCl(Asm.SHR, 4, Asm.RAX);
					a.testRR(4, Asm.RAX, Asm.RAX);
					var okS = a.newLabel();
					a.jcc(CC.NS, okS);
					a.movRR(4, Asm.RAX, Asm.RAX);
					a.cvtsi2sd(8, Asm.XMM0, Asm.RAX);
					a.movqRX(Asm.RAX, Asm.XMM0);
					a.jmp(done);
					a.bind(okS);
				case _:
			}
			boxInt32(Asm.RAX);
			a.jmp(done);
		});
	}

	// ---- Truthy jump or LNOT ----
	function emitTruthyJump(rv:Int, targetL:Int, jumpIfTrue:Bool, lnotDst:Int) {
		var slow = a.newLabel(), done = a.newLabel(), falsy = a.newLabel(), truthy = a.newLabel();
		loadV(Asm.RAX, rv);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT);
		var notInt = a.newLabel();
		a.jcc(CC.B, notInt);
		a.testRR(4, Asm.RAX, Asm.RAX);
		a.jcc(CC.E, falsy);
		a.jmp(truthy);

		a.bind(notInt);
		movI64(Asm.RCX, Val.FALSE()); a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX); a.jcc(CC.E, falsy);
		movI64(Asm.RCX, Val.UNDEF()); a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX); a.jcc(CC.E, falsy);
		movI64(Asm.RCX, Val.NULL());  a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX); a.jcc(CC.E, falsy);
		movI64(Asm.RCX, Val.TRUE());  a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX); a.jcc(CC.E, truthy);
		a.jmp(slow);

		a.bind(truthy);
		if (lnotDst >= 0) {
			movI64(Asm.RAX, Val.FALSE()); storeV(lnotDst, Asm.RAX); a.jmp(done);
		} else {
			if (jumpIfTrue) a.jmp(targetL) else a.jmp(done);
		}

		a.bind(falsy);
		if (lnotDst >= 0) {
			movI64(Asm.RAX, Val.TRUE()); storeV(lnotDst, Asm.RAX);
		} else {
			if (!jumpIfTrue) a.jmp(targetL);
		}
		a.bind(done);

		addCold(() -> {
			a.bind(slow);
			loadV(argReg(0), rv);
			callHelper(JitA64.H_TRUTHY);
			a.testRR(4, Asm.RAX, Asm.RAX);
			a.jcc(CC.NE, truthy);
			a.jmp(falsy);
		});
	}

	// ---- Comparisons ----

	function emitRelCmpVal(rop:Int, intCC:CC, fltCC:CC, ra:Int, rb:Int, rc:Int) {
		var dblL = a.newLabel(), slow = a.newLabel(), tL = a.newLabel(), fL = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
		a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, dblL);
		a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.RCX);
		a.jcc(intCC, tL);
		a.bind(fL);
		movI64(Asm.RAX, Val.FALSE());
		a.jmp(done);
		a.bind(tL);
		movI64(Asm.RAX, Val.TRUE());
		a.bind(done);
		storeV(ra, Asm.RAX);

		addCold(() -> {
			a.bind(dblL);
			loadV(Asm.RAX, rb); loadV(Asm.RCX, rc);
			unboxToXmm(Asm.RAX, Asm.XMM0, slow);
			unboxToXmm(Asm.RCX, Asm.XMM0 + 1, slow);
			a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
			a.jcc(CC.P, fL); // NaN -> always false!
			a.jcc(fltCC, tL);
			a.jmp(fL);

			a.bind(slow);
			loadV(argReg(0), rb); loadV(argReg(1), rc); a.movRI(4, argReg(2), rop);
			callHelper(JitA64.H_REL_CMP);
			a.testRR(4, Asm.RAX, Asm.RAX);
			a.jcc(CC.S, excLabel);
			a.jcc(CC.NE, tL);
			a.jmp(fL);
		});
	}

	function emitStrictEqVal(isEq:Bool, ra:Int, rb:Int, rc:Int) {
		var slow = a.newLabel(), dblEq = a.newLabel(), same = a.newLabel(), diff = a.newLabel(), done = a.newLabel();
		loadV(Asm.RAX, rb);
		loadV(Asm.RCX, rc);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.B, dblEq);
		a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.B, dblEq);
		a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX); a.jcc(CC.E, same);
		checkTag(Asm.RAX, 3); a.jcc(CC.NE, diff);
		checkTag(Asm.RCX, 3); a.jcc(CC.NE, diff);
		a.jmp(slow);
		a.bind(same);
		movI64(Asm.RAX, isEq ? Val.TRUE() : Val.FALSE());
		a.jmp(done);
		a.bind(diff);
		movI64(Asm.RAX, isEq ? Val.FALSE() : Val.TRUE());
		a.bind(done);
		storeV(ra, Asm.RAX);
		addCold(() -> {
			a.bind(dblEq);
			unboxToXmm(Asm.RAX, Asm.XMM0, diff);
			unboxToXmm(Asm.RCX, Asm.XMM0 + 1, diff);
			a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
			a.jcc(CC.P, diff);
			a.jcc(CC.E, same);
			a.jmp(diff);
			a.bind(slow);
			loadV(argReg(0), rb); loadV(argReg(1), rc);
			callHelper(JitA64.H_STRICT_EQ);
			a.testRR(4, Asm.RAX, Asm.RAX);
			a.jcc(CC.NE, same);
			a.jmp(diff);
		});
	}

	function emitRelCmpValF64(rop:Int, fltCC:CC, ra:Int, rb:Int, rc:Int) {
		var kF1 = isKnownF64(rb), kF2 = isKnownF64(rc);
		var bothF64 = kF1 && kF2;
		var slow = a.newLabel(), tL = a.newLabel(), fL = a.newLabel(), done = a.newLabel();
		var aNotDbl = -1, aGot = -1, bNotDbl = -1, bGot = -1;
		var da:Int;
		if (kF1) da = getKnownF64Reg(rb, Asm.XMM0, -1)
		else {
			loadV(Asm.RAX, rb); aNotDbl = a.newLabel(); aGot = a.newLabel();
			a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, aNotDbl);
			a.movqXR(Asm.XMM0, Asm.RAX); a.bind(aGot); da = Asm.XMM0;
		}
		var db:Int;
		if (rb == rc) db = da
		else if (kF2) db = getKnownF64Reg(rc, Asm.XMM0 + 1, da)
		else {
			loadV(Asm.RCX, rc); bNotDbl = a.newLabel(); bGot = a.newLabel();
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, bNotDbl);
			a.movqXR(Asm.XMM0 + 1, Asm.RCX); a.bind(bGot); db = Asm.XMM0 + 1;
		}
		a.ucomisdRR(da, db);
		a.jcc(CC.P, fL);
		a.jcc(fltCC, tL);
		a.bind(fL); movI64(Asm.RAX, Val.FALSE()); a.jmp(done);
		a.bind(tL); movI64(Asm.RAX, Val.TRUE());
		a.bind(done);
		storeV(ra, Asm.RAX);
		if (bothF64) return;
		addCold(() -> {
			if (aNotDbl >= 0) {
				a.bind(aNotDbl); a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
				a.cvtsi2sd(4, Asm.XMM0, Asm.RAX); a.jmp(aGot);
			}
			if (bNotDbl >= 0) {
				a.bind(bNotDbl); a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX); a.jmp(bGot);
			}
			a.bind(slow);
			loadV(argReg(0), rb); loadV(argReg(1), rc); a.movRI(4, argReg(2), rop);
			callHelper(JitA64.H_REL_CMP);
			a.testRR(4, Asm.RAX, Asm.RAX);
			a.jcc(CC.S, excLabel);
			a.jcc(CC.NE, tL);
			a.jmp(fL);
		});
	}

	function emitCmpJump(pc:Int, op:Int, ra:Int, rbOrKi:Int, targetPc:Int) {
		var isK = op >= IrOp.LT_K_JMP;
		var isNeg = (op >= IrOp.NLT_JMP && op <= IrOp.NGTE_JMP) || (op >= IrOp.NLT_K_JMP && op <= IrOp.NGTE_K_JMP);
		var baseOp = if (op >= IrOp.NLT_K_JMP) op - IrOp.NLT_K_JMP
			else if (op >= IrOp.LT_K_JMP) op - IrOp.LT_K_JMP
			else if (op >= IrOp.NLT_JMP) op - IrOp.NLT_JMP
			else op - IrOp.LT_JMP;
		var targetL = pcLabels[targetPc];
		var fall = a.newLabel();
		var slow = a.newLabel();
		var kv:I64 = isK ? Mem.getI64(p.consts, rbOrKi * 8) : (0 : I64);

		if (baseOp < 4 && (!isK || Val.isNum(kv))
			&& (isKnownF64(ra) || (!isK && isKnownF64(rbOrKi)) || (isK && Val.isDbl(kv)) || p.hasSawDbl(pc))) {
			var fltCC:CC = switch baseOp {
				case 0: isNeg ? CC.AE : CC.B;
				case 1: isNeg ? CC.A  : CC.BE;
				case 2: isNeg ? CC.BE : CC.A;
				case _: isNeg ? CC.B  : CC.AE;
			};
			var kF1 = isKnownF64(ra), kF2 = isK ? true : isKnownF64(rbOrKi);
			var bothF64 = kF1 && kF2;
			var aNotDbl = -1, aGot = -1, bNotDbl = -1, bGot = -1;
			var da:Int;
			if (kF1) da = getKnownF64Reg(ra, Asm.XMM0, -1)
			else {
				loadV(Asm.RAX, ra); aNotDbl = a.newLabel(); aGot = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, aNotDbl);
				a.movqXR(Asm.XMM0, Asm.RAX); a.bind(aGot); da = Asm.XMM0;
			}
			var db:Int;
			if (!isK && ra == rbOrKi) db = da
			else if (isK) {
				var kvDbl = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
				movI64(Asm.R11, kvDbl);
				a.movqXR(Asm.XMM0 + 1, Asm.R11);
				db = Asm.XMM0 + 1;
			} else if (kF2) db = getKnownF64Reg(rbOrKi, Asm.XMM0 + 1, da)
			else {
				loadV(Asm.RCX, rbOrKi); bNotDbl = a.newLabel(); bGot = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, bNotDbl);
				a.movqXR(Asm.XMM0 + 1, Asm.RCX); a.bind(bGot); db = Asm.XMM0 + 1;
			}
			a.ucomisdRR(da, db);
			a.jcc(CC.P, isNeg ? targetL : fall);
			a.jcc(fltCC, targetL);
			a.bind(fall);
			if (bothF64) return;
			addCold(() -> {
				if (aNotDbl >= 0) {
					a.bind(aNotDbl); a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, slow);
					a.cvtsi2sd(4, Asm.XMM0, Asm.RAX); a.jmp(aGot);
				}
				if (bNotDbl >= 0) {
					a.bind(bNotDbl); a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
					a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX); a.jmp(bGot);
				}
				a.bind(slow);
				loadV(argReg(0), ra);
				if (isK) movI64(argReg(1), kv) else loadV(argReg(1), rbOrKi);
				a.movRI(4, argReg(2), baseOp);
				callHelper(JitA64.H_REL_CMP);
				a.testRR(4, Asm.RAX, Asm.RAX);
				a.jcc(CC.S, excLabel);
				a.jcc(isNeg ? CC.E : CC.NE, targetL);
				a.jmp(fall);
			});
			return;
		}

		if (baseOp < 4) {
			var intCC:CC = switch baseOp {
				case 0: isNeg ? CC.GE : CC.L;
				case 1: isNeg ? CC.G  : CC.LE;
				case 2: isNeg ? CC.LE : CC.G;
				case _: isNeg ? CC.L  : CC.GE;
			};
			// For ucomisd: NaN sets PF=1! If !isNeg -> NaN falls through; if isNeg -> NaN JUMPS to targetL!
			var fltCC:CC = switch baseOp {
				case 0: isNeg ? CC.AE : CC.B;
				case 1: isNeg ? CC.A  : CC.BE;
				case 2: isNeg ? CC.BE : CC.A;
				case _: isNeg ? CC.B  : CC.AE;
			};
			var dblL = a.newLabel();
			loadV(Asm.RAX, ra);
			if (isK && Val.isInt(kv)) {
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
				a.aluRI(Asm.CMP, 4, Asm.RAX, Val.asInt(kv));
				a.jcc(intCC, targetL);
			} else {
				if (isK) movI64(Asm.RCX, kv) else loadV(Asm.RCX, rbOrKi);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, dblL);
				a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.RCX);
				a.jcc(intCC, targetL);
			}
			a.bind(fall);
			addCold(() -> {
				a.bind(dblL);
				loadV(Asm.RAX, ra);
				if (isK) movI64(Asm.RCX, kv) else loadV(Asm.RCX, rbOrKi);
				unboxToXmm(Asm.RAX, Asm.XMM0, slow);
				unboxToXmm(Asm.RCX, Asm.XMM0 + 1, slow);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, isNeg ? targetL : fall);
				a.jcc(fltCC, targetL);
				a.jmp(fall);

				a.bind(slow);
				loadV(argReg(0), ra);
				if (isK) movI64(argReg(1), kv) else loadV(argReg(1), rbOrKi);
				a.movRI(4, argReg(2), baseOp);
				callHelper(JitA64.H_REL_CMP);
				a.testRR(4, Asm.RAX, Asm.RAX);
				a.jcc(CC.S, excLabel);
				a.jcc(isNeg ? CC.E : CC.NE, targetL);
				a.jmp(fall);
			});
		} else {
			var isEq = baseOp == 4;
			loadV(Asm.RAX, ra);
			if (isK && Val.isInt(kv)) {
				var notInt = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, notInt);
				a.aluRI(Asm.CMP, 4, Asm.RAX, Val.asInt(kv));
				a.jcc(isEq ? CC.E : CC.NE, targetL);
				a.bind(fall);
				addCold(() -> {
					a.bind(notInt);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN);
					a.jcc(CC.AE, isEq ? fall : targetL);
					a.movqXR(Asm.XMM0, Asm.RAX);
					a.movRI(4, Asm.RCX, Val.asInt(kv));
					a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
					a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
					a.jcc(CC.P, isEq ? fall : targetL);
					a.jcc(isEq ? CC.E : CC.NE, targetL);
					a.jmp(fall);
				});
			} else {
				var dblJmp = a.newLabel();
				var notEqL = isEq ? fall : targetL;
				if (isK) movI64(Asm.RCX, kv) else loadV(Asm.RCX, rbOrKi);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.B, dblJmp);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.B, dblJmp);
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RCX);
				a.jcc(CC.E, isEq ? targetL : fall);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, notEqL);
				checkTag(Asm.RCX, 3); a.jcc(CC.NE, notEqL);
				a.jmp(slow);
				a.bind(fall);
				addCold(() -> {
					a.bind(dblJmp);
					unboxToXmm(Asm.RAX, Asm.XMM0, notEqL);
					unboxToXmm(Asm.RCX, Asm.XMM0 + 1, notEqL);
					a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
					a.jcc(CC.P, notEqL);
					a.jcc(isEq ? CC.E : CC.NE, targetL);
					a.jmp(fall);
					a.bind(slow);
					loadV(argReg(0), ra);
					if (isK) movI64(argReg(1), kv) else loadV(argReg(1), rbOrKi);
					callHelper(JitA64.H_STRICT_EQ);
					a.testRR(4, Asm.RAX, Asm.RAX);
					a.jcc(isEq ? CC.NE : CC.E, targetL);
					a.jmp(fall);
				});
			}
		}
	}

	function emitSwitchInt(ra:Int, swIdx:Int) {
		var tbl = p.switches[swIdx];
		var span = tbl.maxVal - tbl.minVal + 1;
		var defL = pcLabels[tbl.defaultPc];
		var tblL = a.newLabel();

		loadV(Asm.RAX, ra);
		a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, defL);
		a.movRR(4, Asm.RAX, Asm.RAX);
		if (tbl.minVal != 0) a.aluRI(Asm.SUB, 4, Asm.RAX, tbl.minVal);
		a.aluRI(Asm.CMP, 4, Asm.RAX, span);
		a.jcc(CC.AE, defL);
		a.leaLabel(Asm.RCX, tblL);
		a.movsxd(Asm.RDX, new M(Asm.RCX, 0, Asm.RAX, 4));
		a.aluRR(Asm.ADD, 8, Asm.RCX, Asm.RDX);
		a.jmpR(Asm.RCX);

		addCold(() -> {
			while ((a.b.len & 3) != 0) a.b.u8(0x90);
			a.bind(tblL);
			var tblPos = a.b.len;
			for (_ in 0...span) a.b.u32(0);
			switchPatches.push({tblPos: tblPos, tbl: tbl});
		});
	}

	// ---- Inline GC-Headered Bump-Alloc Obj (72 bytes) ----
	function emitInlineNewObj(ra:Int, useDefaultProto:Bool) {
		var slow = a.newLabel(), doneTagged = a.newLabel();
		if (!useDefaultProto) {
			// ctorProto is in RDX; ensure marked proto with root Shape* in OBJ_OVERFLOW -> R9
			checkTag(Asm.RDX, 4); a.jcc(CC.NE, slow);
			untagPtr(Asm.R8, Asm.RDX);
			a.load(4, Asm.R9, new M(Asm.R8, Val.OBJ_SHAPE_ID));
			a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
			a.load(8, Asm.R9, new M(Asm.R8, Val.OBJ_OVERFLOW));
			a.testRR(8, Asm.R9, Asm.R9); a.jcc(CC.E, slow);
		}
		a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_HEAP_CTL * 8));
		a.load(8, Asm.RAX, new M(Asm.R8, Val.HCTL_BUMP));
		a.lea(8, Asm.RCX, new M(Asm.RAX, Val.GC_OBJ_ALLOC));
		a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R8, Val.HCTL_LIMIT));
		a.jcc(CC.A, slow);
		a.store(8, new M(Asm.R8, Val.HCTL_BUMP), Asm.RCX);
		// Write 8-byte GC header: [0..3]=72, [4]=GC_OBJ(1), [5..7]=0
		a.movRI64(Asm.R10, Val.GC_OBJ_ALLOC, Val.GC_OBJ);
		a.store(8, new M(Asm.RAX, 0), Asm.R10);
		a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = payload Obj*
		if (useDefaultProto) {
			a.storeI(4, new M(Asm.RAX, Val.OBJ_SHAPE_ID), 1);
			a.storeI(4, new M(Asm.RAX, Val.OBJ_CAP), 0);
			a.load(8, Asm.RCX, new M(R_HELP, JitA64.H_CONST_ROOT_SHAPE * 8));
			a.store(8, new M(Asm.RAX, Val.OBJ_SHAPE), Asm.RCX);
			a.storeI(8, new M(Asm.RAX, Val.OBJ_OVERFLOW), 0);
			a.load(8, Asm.RCX, new M(R_HELP, JitA64.H_CONST_OBJ_PROTO * 8));
			a.store(8, new M(Asm.RAX, Val.OBJ_PROTO), Asm.RCX);
		} else {
			a.load(4, Asm.RCX, new M(Asm.R9, Val.SH_ID));
			a.store(4, new M(Asm.RAX, Val.OBJ_SHAPE_ID), Asm.RCX);
			a.storeI(4, new M(Asm.RAX, Val.OBJ_CAP), 0);
			a.store(8, new M(Asm.RAX, Val.OBJ_SHAPE), Asm.R9);
			a.storeI(8, new M(Asm.RAX, Val.OBJ_OVERFLOW), 0);
			a.store(8, new M(Asm.RAX, Val.OBJ_PROTO), Asm.RDX);
		}
		movI64(Asm.RCX, Val.TAG_OBJ());
		a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
		a.bind(doneTagged);
		if (ra >= 0) storeV(ra, Asm.RAX);

		addCold(() -> {
			a.bind(slow);
			if (useDefaultProto) a.load(8, argReg(0), new M(R_HELP, JitA64.H_CONST_OBJ_PROTO * 8))
			else a.movRR(8, argReg(0), Asm.RDX);
			callHelper(JitA64.H_NEW_OBJ);
			a.jmp(doneTagged);
		});
	}

	// ---- Inline GC-Headered Bump-Alloc Small Arr (80 bytes: 8B GC hdr + 40B header + 32B inline data) ----
	function emitInlineNewArr(ra:Int, rb:Int, c:Int) {
		var slow = a.newLabel(), doneTagged = a.newLabel();
		if (c == 1) loadV(Asm.RDX, rb); // RDX = elem0
		a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_HEAP_CTL * 8));
		a.load(8, Asm.RAX, new M(Asm.R8, Val.HCTL_BUMP));
		a.lea(8, Asm.RCX, new M(Asm.RAX, Val.GC_ARR_ALLOC));
		a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R8, Val.HCTL_LIMIT));
		a.jcc(CC.A, slow);
		a.store(8, new M(Asm.R8, Val.HCTL_BUMP), Asm.RCX);
		a.movRI64(Asm.R10, Val.GC_ARR_ALLOC, Val.GC_ARR);
		a.store(8, new M(Asm.RAX, 0), Asm.R10);
		a.aluRI(Asm.ADD, 8, Asm.RAX, Val.GC_HDR); // RAX = payload Arr*
		a.lea(8, Asm.RCX, new M(Asm.RAX, Val.ARR_INLINE));
		a.store(8, new M(Asm.RAX, Val.ARR_DATA), Asm.RCX);
		a.load(8, Asm.RCX, new M(R_HELP, JitA64.H_CONST_ARR_PROTO * 8));
		a.store(8, new M(Asm.RAX, Val.ARR_PROTO), Asm.RCX);
		a.storeI(8, new M(Asm.RAX, Val.ARR_PROPS), 0);
		a.storeI(4, new M(Asm.RAX, Val.ARR_FLAGS), 0);
		if (c == 0) {
			a.storeI(4, new M(Asm.RAX, Val.ARR_LEN), 0);
			a.storeI(4, new M(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_INT_CAP);
			a.storeI(4, new M(Asm.RAX, Val.ARR_KIND), Val.ELEM_INT);
		} else {
			var notInt = a.newLabel(), isVal = a.newLabel(), elemDone = a.newLabel();
			a.storeI(4, new M(Asm.RAX, Val.ARR_LEN), 1);
			a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, notInt);
			a.storeI(4, new M(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_INT_CAP);
			a.storeI(4, new M(Asm.RAX, Val.ARR_KIND), Val.ELEM_INT);
			a.store(4, new M(Asm.RAX, Val.ARR_INLINE), Asm.RDX);
			a.jmp(elemDone);
			a.bind(notInt);
			a.storeI(4, new M(Asm.RAX, Val.ARR_CAP), Val.ARR_INLINE_VAL_CAP);
			a.store(8, new M(Asm.RAX, Val.ARR_INLINE), Asm.RDX);
			a.aluRR(Asm.CMP, 8, Asm.RDX, R_TMIN); a.jcc(CC.AE, isVal);
			a.storeI(4, new M(Asm.RAX, Val.ARR_KIND), Val.ELEM_DBL);
			a.jmp(elemDone);
			a.bind(isVal);
			a.storeI(4, new M(Asm.RAX, Val.ARR_KIND), Val.ELEM_VAL);
			a.bind(elemDone);
		}
		movI64(Asm.RCX, Val.TAG_ARR());
		a.aluRR(Asm.OR, 8, Asm.RAX, Asm.RCX);
		a.bind(doneTagged);
		storeV(ra, Asm.RAX);
		addCold(() -> {
			a.bind(slow);
			if (c > 0) flushPin();
			a.lea(8, argReg(0), new M(R_REGS, rb * 8));
			a.movRI(4, argReg(1), c);
			callHelper(JitA64.H_NEW_ARR);
			a.jmp(doneTagged);
		});
	}

	// ---- Inline 6-way Polymorphic PropIC ----

	function emitGetPropIC(ra:Int, rb:Int, icIdx:Int) {
		var ic = p.propIcs.add(icIdx * Val.PIC_SIZE);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		var icEpoch = Mem.getI32(ic, Val.PIC_EPOCH);

		if (nameKey == Rt.sLength && cnt == 0) {
			emitOp(0, IrOp.GET_LEN, ra, rb, 0);
			return;
		}

		// Speculative fast path for well-known Array/String methods on cold OSR arms!
		if (cnt == 0 && (nameKey == Rt.sPush || nameKey == Rt.sPop || nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt)) {
			var isStrM = nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt;
			var cachedFn = Rt.getProp(isStrM ? Rt.strProto : Rt.arrProto, nameKey);
			Gc.jitPinnedVals.push(cachedFn);
			var curEpoch = Heap.protoEpoch;
			var slow = a.newLabel(), done = a.newLabel();
			loadV(Asm.RAX, rb);
			checkTag(Asm.RAX, isStrM ? 3 : 5);
			a.jcc(CC.NE, slow);
			if (!isStrM) {
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(8, Asm.RDX, new M(Asm.RCX, Val.ARR_PROPS));
				a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.NE, slow);
				a.load(8, Asm.RDX, new M(Asm.RCX, Val.ARR_PROTO));
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_ARR_PROTO * 8));
				a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.R8); a.jcc(CC.NE, slow);
			}
			a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
			a.load(4, Asm.R9, new M(Asm.R8, 0));
			a.aluRI(Asm.CMP, 4, Asm.R9, curEpoch); a.jcc(CC.NE, slow);
			movI64(Asm.RAX, cachedFn);
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				var propSlow = a.newLabel();
				emitDynGetProp(rb, ic, propSlow, done);
				a.bind(propSlow);
				loadV(argReg(0), rb);
				movPtr(argReg(1), ic);
				callHelper(JitA64.H_GET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}

		if (Mem.getPtr(ic, Val.PIC_NAME) == Rt.sPrototype) {
			var slow = a.newLabel(), done = a.newLabel();
			loadV(Asm.RAX, rb);
			a.movRR(8, Asm.R11, Asm.RAX);
			a.shiftI(Asm.SAR, 8, Asm.R11, 48);
			a.aluRI(Asm.CMP, 8, Asm.R11, -6); // T_FN
			a.jcc(CC.NE, slow);
			untagPtr(Asm.RCX, Asm.RAX);
			a.load(8, Asm.RAX, new M(Asm.RCX, Val.FN_CTOR_PROTO));
			a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.E, slow);
			movI64(Asm.RDX, Val.NULL());
			a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.RDX); a.jcc(CC.E, slow);
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), rb);
				movPtr(argReg(1), ic);
				callHelper(JitA64.H_GET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}

		if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
			var hasObjWays = false;
			var arrVal:I64 = (0 : I64);
			var strVal:I64 = (0 : I64);
			var numVal:I64 = (0 : I64);
			var hasFnWays = false;
			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				if (sid > 0 || sid <= -100000000) hasObjWays = true;
				else if (sid == -5) arrVal = Mem.getI64(ic, off + 8);
				else if (sid == -3) strVal = Mem.getI64(ic, off + 8);
				else if (sid == -1) numVal = Mem.getI64(ic, off + 8);
				else if (sid == -6 || (sid <= -10000 && sid > -100000000) || (sid < -1000 && sid > -10000)) hasFnWays = true;
			}

			if (!hasObjWays && arrVal == (0 : I64) && strVal == (0 : I64) && numVal == (0 : I64) && !hasFnWays) {
				loadV(argReg(0), rb);
				movPtr(argReg(1), ic);
				callHelper(JitA64.H_GET_PROP);
				checkExc();
				storeV(ra, Asm.RAX);
				return;
			}
			var slow = a.newLabel(), done = a.newLabel();
			loadV(Asm.RAX, rb);
			a.movRR(8, Asm.R11, Asm.RAX);
			a.shiftI(Asm.SAR, 8, Asm.R11, 48); // signed tag

			if (hasObjWays) {
				var notObj = a.newLabel();
				a.aluRI(Asm.CMP, 8, Asm.R11, -4); // T_OBJ
				a.jcc(CC.NE, (arrVal != (0 : I64) || strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) ? notObj : slow);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(4, Asm.RDX, new M(Asm.RCX, Val.OBJ_SHAPE_ID));
				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var sid = Mem.getI32(ic, off);
					if (sid <= 0 && sid > -100000000) continue;
					var slot = Mem.getI32(ic, off + 4);
					var nextWay = a.newLabel();
					if (sid <= -100000000) {
						var rshId = -100000000 - sid;
						a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, nextWay);
						a.load(8, Asm.R8, new M(Asm.RCX, Val.OBJ_OVERFLOW));
						a.testRR(8, Asm.R8, Asm.R8); a.jcc(CC.E, nextWay);
						a.load(4, Asm.R9, new M(Asm.R8, Val.SH_ID));
						a.aluRI(Asm.CMP, 4, Asm.R9, rshId); a.jcc(CC.NE, nextWay);
						a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
						a.load(4, Asm.R9, new M(Asm.R8, 0));
						a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(Asm.RAX, pval);
						a.jmp(done);
						a.bind(nextWay);
						continue;
					}
					a.aluRI(Asm.CMP, 4, Asm.RDX, sid);
					a.jcc(CC.NE, nextWay);
					if (slot >= 0) {
						if (slot < Val.OBJ_INLINE_N) {
							a.load(8, Asm.RAX, new M(Asm.RCX, Val.OBJ_INLINE + slot * 8));
						} else {
							a.load(8, Asm.R8, new M(Asm.RCX, Val.OBJ_OVERFLOW));
							a.load(8, Asm.RAX, new M(Asm.R8, (slot - Val.OBJ_INLINE_N) * 8));
						}
						a.jmp(done);
					} else {
						a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
						a.load(4, Asm.R9, new M(Asm.R8, 0));
						a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch);
						a.jcc(CC.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(Asm.RAX, pval);
						a.jmp(done);
					}
					a.bind(nextWay);
				}
				a.jmp(slow);
				if (arrVal != (0 : I64) || strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) a.bind(notObj);
			}

			if (arrVal != (0 : I64)) {
				var notArr = a.newLabel();
				a.aluRI(Asm.CMP, 8, Asm.R11, -5); // T_ARR
				a.jcc(CC.NE, (strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) ? notArr : slow);
				untagPtr(Asm.RCX, Asm.RAX);
				a.load(4, Asm.RDX, new M(Asm.RCX, Val.ARR_FLAGS));
				a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, slow);
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
				a.load(4, Asm.R9, new M(Asm.R8, 0));
				a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
				Gc.jitPinnedVals.push(arrVal);
				movI64(Asm.RAX, arrVal);
				a.jmp(done);
				if (strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) a.bind(notArr);
			}

			if (strVal != (0 : I64)) {
				var notStr = a.newLabel();
				a.aluRI(Asm.CMP, 8, Asm.R11, -3); // T_STR
				a.jcc(CC.NE, (numVal != (0 : I64) || hasFnWays) ? notStr : slow);
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
				a.load(4, Asm.R9, new M(Asm.R8, 0));
				a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
				Gc.jitPinnedVals.push(strVal);
				movI64(Asm.RAX, strVal);
				if (numVal != (0 : I64) || hasFnWays) { a.jmp(done); a.bind(notStr); }
			}

			if (numVal != (0 : I64)) {
				var isNum = a.newLabel(), notNum = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, isNum);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, hasFnWays ? notNum : slow);
				a.bind(isNum);
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
				a.load(4, Asm.R9, new M(Asm.R8, 0));
				a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
				Gc.jitPinnedVals.push(numVal);
				movI64(Asm.RAX, numVal);
				if (hasFnWays) { a.jmp(done); a.bind(notNum); }
			}

			if (hasFnWays) {
				a.aluRI(Asm.CMP, 8, Asm.R11, -6); // T_FN
				a.jcc(CC.NE, slow);
				untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
				a.load(8, Asm.RDX, new M(Asm.RCX, Val.FN_PROPS)); // RDX = FN_PROPS (Ptr or 0)
				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var ws = Mem.getI32(ic, off);
					var sl = Mem.getI32(ic, off + 4);
					if (ws == -6 && sl >= 0) {
						var psid = Mem.getI64(ic, off + 8).toInt();
						var nextW = a.newLabel();
						a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, nextW);
						a.load(4, Asm.R8, new M(Asm.RDX, Val.OBJ_SHAPE_ID));
						a.aluRI(Asm.CMP, 4, Asm.R8, psid); a.jcc(CC.NE, nextW);
						if (sl < Val.OBJ_INLINE_N) {
							a.load(8, Asm.RAX, new M(Asm.RDX, Val.OBJ_INLINE + sl * 8));
						} else {
							a.load(8, Asm.R8, new M(Asm.RDX, Val.OBJ_OVERFLOW));
							a.load(8, Asm.RAX, new M(Asm.R8, (sl - Val.OBJ_INLINE_N) * 8));
						}
						a.jmp(done);
						a.bind(nextW);
					} else if (ws == -6 && sl == -1) {
						var nextW = a.newLabel();
						a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.NE, nextW);
						a.load(8, Asm.R8, new M(Asm.RCX, Val.FN_PROTO));
						movI64(Asm.R9, Val.NULL());
						a.aluRR(Asm.CMP, 8, Asm.R8, Asm.R9); a.jcc(CC.NE, nextW);
						a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
						a.load(4, Asm.R9, new M(Asm.R8, 0));
						a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(Asm.RAX, pval);
						a.jmp(done);
						a.bind(nextW);
					} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
						var psid = -10000 - ws;
						var nextW = a.newLabel();
						a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, nextW);
						a.load(4, Asm.R8, new M(Asm.RDX, Val.OBJ_SHAPE_ID));
						a.aluRI(Asm.CMP, 4, Asm.R8, psid); a.jcc(CC.NE, nextW);
						a.load(8, Asm.R8, new M(Asm.RCX, Val.FN_PROTO));
						movI64(Asm.R9, Val.NULL());
						a.aluRR(Asm.CMP, 8, Asm.R8, Asm.R9); a.jcc(CC.NE, nextW);
						a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
						a.load(4, Asm.R9, new M(Asm.R8, 0));
						a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(Asm.RAX, pval);
						a.jmp(done);
						a.bind(nextW);
					} else if (ws < -1000 && ws > -10000 && sl == -1) {
						var bpid = ws + 1000;
						var nextW = a.newLabel();
						a.load(4, Asm.R8, new M(Asm.RCX, Val.FN_PROTO_ID));
						a.aluRI(Asm.CMP, 4, Asm.R8, bpid); a.jcc(CC.NE, nextW);
						a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
						a.load(4, Asm.R9, new M(Asm.R8, 0));
						a.aluRI(Asm.CMP, 4, Asm.R9, icEpoch); a.jcc(CC.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(Asm.RAX, pval);
						a.jmp(done);
						a.bind(nextW);
					}
				}
				a.jmp(slow);
			}

			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				if (cnt < Val.PIC_MAX_WAYS) {
					var realSlow = a.newLabel();
					emitDynGetProp(rb, ic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(argReg(0), rb);
				movPtr(argReg(1), ic);
				callHelper(JitA64.H_GET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}

		// Cold site (cnt == 0): dynamic polymorphic IC loop reading ic->count & ic->ways at runtime!
		if (cnt == 0) {
			var slow = a.newLabel(), done = a.newLabel();
			emitDynGetProp(rb, ic, slow, done);
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), rb);
				movPtr(argReg(1), ic);
				callHelper(JitA64.H_GET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}

		loadV(argReg(0), rb);
		movPtr(argReg(1), ic);
		callHelper(JitA64.H_GET_PROP); checkExc();
		storeV(ra, Asm.RAX);
	}

	function emitDynGetProp(rb:Int, ic:Ptr, slow:Int, done:Int) {
		var loop = a.newLabel(), hit = a.newLabel(), protoHit = a.newLabel(), ovfHit = a.newLabel();
		loadV(Asm.RAX, rb);
		checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow); // T_OBJ
		untagPtr(Asm.RCX, Asm.RAX); // RCX = Obj*
		a.load(4, Asm.RDX, new M(Asm.RCX, Val.OBJ_SHAPE_ID)); // EDX = shapeId
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.E, slow);
		movPtr(Asm.R8, ic); // R8 = ic*
		a.load(4, Asm.R9, new M(Asm.R8, Val.PIC_COUNT)); // R9D = cnt
		a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.E, slow);
		a.aluRI(Asm.CMP, 4, Asm.R9, Val.PIC_MAX_WAYS); a.jcc(CC.A, slow);
		a.lea(8, Asm.R10, new M(Asm.R8, Val.PIC_WAYS)); // R10 = &ways[0]
		a.bind(loop);
		a.aluRM(Asm.CMP, 4, Asm.RDX, new M(Asm.R10, 0));
		a.jcc(CC.E, hit);
		a.aluRI(Asm.ADD, 8, Asm.R10, Val.PIC_WAY_SIZE);
		a.aluRI(Asm.SUB, 4, Asm.R9, 1);
		a.jcc(CC.NE, loop);
		a.jmp(slow);
		a.bind(hit);
		a.load(4, Asm.RDX, new M(Asm.R10, 4)); // EDX = slot
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, protoHit);
		a.aluRI(Asm.CMP, 4, Asm.RDX, Val.OBJ_INLINE_N); a.jcc(CC.AE, ovfHit);
		a.load(8, Asm.RAX, new M(Asm.RCX, Val.OBJ_INLINE, Asm.RDX, 8));
		a.jmp(done);
		a.bind(ovfHit);
		a.load(8, Asm.RCX, new M(Asm.RCX, Val.OBJ_OVERFLOW));
		a.aluRI(Asm.SUB, 4, Asm.RDX, Val.OBJ_INLINE_N);
		a.load(8, Asm.RAX, new M(Asm.RCX, 0, Asm.RDX, 8));
		a.jmp(done);
		a.bind(protoHit);
		a.load(8, Asm.R11, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
		a.load(4, Asm.RDX, new M(Asm.R11, 0));
		a.aluRM(Asm.CMP, 4, Asm.RDX, new M(Asm.R8, Val.PIC_EPOCH));
		a.jcc(CC.NE, slow);
		a.load(8, Asm.RAX, new M(Asm.R10, 8));
		a.jmp(done);
	}

	function emitDynSetProp(ra:Int, rb:Int, ic:Ptr, slow:Int, done:Int) {
		var loop = a.newLabel(), hit = a.newLabel(), ovfWrite = a.newLabel();
		loadV(Asm.RAX, ra);
		checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow);
		untagPtr(Asm.RCX, Asm.RAX); // RCX = Obj*
		a.load(4, Asm.RDX, new M(Asm.RCX, Val.OBJ_SHAPE_ID));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.E, slow);
		movPtr(Asm.R8, ic);
		a.load(4, Asm.R9, new M(Asm.R8, Val.PIC_COUNT));
		a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.E, slow);
		a.aluRI(Asm.CMP, 4, Asm.R9, Val.PIC_MAX_WAYS); a.jcc(CC.A, slow);
		a.lea(8, Asm.R10, new M(Asm.R8, Val.PIC_WAYS));
		a.bind(loop);
		a.aluRM(Asm.CMP, 4, Asm.RDX, new M(Asm.R10, 0));
		a.jcc(CC.E, hit);
		a.aluRI(Asm.ADD, 8, Asm.R10, Val.PIC_WAY_SIZE);
		a.aluRI(Asm.SUB, 4, Asm.R9, 1);
		a.jcc(CC.NE, loop);
		a.jmp(slow);
		a.bind(hit);
		a.load(4, Asm.RDX, new M(Asm.R10, 4)); // EDX = slot
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, slow);
		a.load(8, Asm.R8, new M(Asm.R10, 8)); // R8 = dstSh (0 if overwrite)
		loadV(Asm.R9, rb); // R9 = val
		a.aluRI(Asm.CMP, 4, Asm.RDX, Val.OBJ_INLINE_N); a.jcc(CC.AE, ovfWrite);
		a.store(8, new M(Asm.RCX, Val.OBJ_INLINE, Asm.RDX, 8), Asm.R9);
		a.testRR(8, Asm.R8, Asm.R8); a.jcc(CC.E, done);
		a.store(8, new M(Asm.RCX, Val.OBJ_SHAPE), Asm.R8);
		a.load(4, Asm.RDX, new M(Asm.R8, Val.SH_ID));
		a.store(4, new M(Asm.RCX, Val.OBJ_SHAPE_ID), Asm.RDX);
		a.jmp(done);
		a.bind(ovfWrite);
		a.testRR(8, Asm.R8, Asm.R8); a.jcc(CC.NE, slow);
		a.load(8, Asm.RCX, new M(Asm.RCX, Val.OBJ_OVERFLOW));
		a.aluRI(Asm.SUB, 4, Asm.RDX, Val.OBJ_INLINE_N);
		a.store(8, new M(Asm.RCX, 0, Asm.RDX, 8), Asm.R9);
		a.jmp(done);
	}

	function emitSetPropIC(ra:Int, rb:Int, icIdx:Int) {
		var ic = p.propIcs.add(icIdx * Val.PIC_SIZE);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		// Fast path for `arr.length = newLen` (shrinking array!)
		if (nameKey == Rt.sLength) {
			var slow = a.newLabel(), done = a.newLabel();
			loadV(Asm.RAX, ra);
			loadV(Asm.R9, rb);
			checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow); // T_ARR
			a.aluRR(Asm.CMP, 8, Asm.R9, R_TINT); a.jcc(CC.B, slow);
			untagPtr(Asm.RCX, Asm.RAX);
			a.load(4, Asm.RDX, new M(Asm.RCX, Val.ARR_KIND));
			a.aluRI(Asm.CMP, 4, Asm.RDX, Val.ELEM_U8); a.jcc(CC.AE, slow);
			a.load(4, Asm.RDX, new M(Asm.RCX, Val.ARR_LEN));
			a.aluRR(Asm.CMP, 4, Asm.R9, Asm.RDX); a.jcc(CC.A, slow); // unsigned > curLen (covers < 0 or growing)
			a.store(4, new M(Asm.RCX, Val.ARR_LEN), Asm.R9);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), ra); movPtr(argReg(1), ic); loadV(argReg(2), rb);
				callHelper(JitA64.H_SET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
			var slow = a.newLabel(), done = a.newLabel();
			loadV(Asm.RAX, ra);
			checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow);
			loadV(Asm.R9, rb);
			untagPtr(Asm.RCX, Asm.RAX);
			a.load(4, Asm.RDX, new M(Asm.RCX, Val.OBJ_SHAPE_ID));
			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				if (sid <= 0) continue;
				var slot = Mem.getI32(ic, off + 4);
				if (slot < 0) continue;
				var dstSh = Mem.getPtr(ic, off + 8);
				if (!dstSh.isNull() && slot >= Val.OBJ_INLINE_N) continue;
				var nextWay = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.RDX, sid);
				a.jcc(CC.NE, nextWay);
				if (dstSh.isNull()) {
					if (slot < Val.OBJ_INLINE_N) {
						a.store(8, new M(Asm.RCX, Val.OBJ_INLINE + slot * 8), Asm.R9);
					} else {
						a.load(8, Asm.R8, new M(Asm.RCX, Val.OBJ_OVERFLOW));
						a.store(8, new M(Asm.R8, (slot - Val.OBJ_INLINE_N) * 8), Asm.R9);
					}
					a.jmp(done);
				} else {
					var dstSid = Mem.getI32(dstSh, Val.SH_ID);
					a.store(8, new M(Asm.RCX, Val.OBJ_INLINE + slot * 8), Asm.R9);
					movPtr(Asm.R8, dstSh);
					a.store(8, new M(Asm.RCX, Val.OBJ_SHAPE), Asm.R8);
					a.storeI(4, new M(Asm.RCX, Val.OBJ_SHAPE_ID), dstSid);
					a.jmp(done);
				}
				a.bind(nextWay);
			}
			a.jmp(slow);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				if (cnt < Val.PIC_MAX_WAYS) {
					var realSlow = a.newLabel();
					emitDynSetProp(ra, rb, ic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(argReg(0), ra); movPtr(argReg(1), ic); loadV(argReg(2), rb);
				callHelper(JitA64.H_SET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}
		if (cnt == 0) {
			var slow = a.newLabel(), done = a.newLabel();
			emitDynSetProp(ra, rb, ic, slow, done);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), ra); movPtr(argReg(1), ic); loadV(argReg(2), rb);
				callHelper(JitA64.H_SET_PROP); checkExc();
				a.jmp(done);
			});
			return;
		}
		loadV(argReg(0), ra); movPtr(argReg(1), ic); loadV(argReg(2), rb);
		callHelper(JitA64.H_SET_PROP); checkExc();
	}

	// ---- Inline Packed Array GET_ELEM / SET_ELEM ----

	function emitGetElemIC(ra:Int, rb:Int, c:Int) {
		var rk = c & 0xFFF;
		var icIdx = c >>> 12;
		var eic = p.elemIcs.add(icIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var slow = a.newLabel(), done = a.newLabel();

		// Determine single monomorphic array kind if observed
		var monoKind = -1;
		for (k in [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_VAL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL, Val.ELEM_U8, Val.ELEM_I32, Val.ELEM_F64]) {
			if (kinds == (1 << k)) { monoKind = k; break; }
		}

		if (monoKind >= 0) {
			var idxDbl = a.newLabel(), idxOk = a.newLabel();
			loadV(Asm.RAX, rb);
			loadV(Asm.RCX, rk);
			checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow); // T_ARR
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, idxDbl);
			a.bind(idxOk);
			untagPtr(Asm.R8, Asm.RAX);
			a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
			if (monoKind == Val.ELEM_VAL) {
				var tryHoleyM = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.NE, tryHoleyM);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
				a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
				a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
				a.jmp(done);
				a.bind(tryHoleyM);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
				a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
				a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
				movI64(Asm.R9, Val.HOLE());
				a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R9); a.jcc(CC.E, slow);
			} else {
				a.aluRI(Asm.CMP, 4, Asm.R9, monoKind); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
				a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
				switch monoKind {
					case Val.ELEM_INT | Val.ELEM_I32:
						a.load(4, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 4));
						a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
					case Val.ELEM_U8:
						a.movzx8(Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 1));
						a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
					case Val.ELEM_DBL | Val.ELEM_HOLEY_DBL | Val.ELEM_F64:
						a.movsdRM(Asm.XMM0, new M(Asm.R8, 0, Asm.RCX, 8));
						boxXmm0();
					case Val.ELEM_HOLEY | Val.ELEM_HOLEY_DBL:
						a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
						movI64(Asm.R9, Val.HOLE());
						a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R9); a.jcc(CC.E, slow);
					case _:
				}
			}
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(idxDbl);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RCX);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.jmp(idxOk);
				a.bind(slow);
				loadV(argReg(0), rb); loadV(argReg(1), rk); movPtr(argReg(2), eic);
				callHelper(JitA64.H_GET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		// Multi-kind array ElemIC fast path (only once at least one array kind was recorded so IrOpt/monomorphic IC feedback populates!)
		var tryObjKeyed = (kinds & Val.EIC_BIT_OBJ) != 0 || kinds == 0;
		var tryMultiArr = (kinds & 0xFFF) != 0;
		if (tryMultiArr) {
			var notArr = tryObjKeyed ? a.newLabel() : slow;
			var idxDbl2 = a.newLabel(), idxOk2 = a.newLabel();
			loadV(Asm.RAX, rb);
			checkTag(Asm.RAX, 5); a.jcc(CC.NE, notArr); // T_ARR
			loadV(Asm.RCX, rk);
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, idxDbl2);
			a.bind(idxOk2);
			untagPtr(Asm.R8, Asm.RAX);
			a.movRR(4, Asm.RCX, Asm.RCX);
			a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
			a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
			a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
			var tryValG = a.newLabel(), tryDblG = a.newLabel(), tryHoleyG = a.newLabel(), tryU8G = a.newLabel(), tryI32G = a.newLabel();
			// ELEM_INT (0)
			a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, tryValG);
			a.load(4, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 4));
			a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
			a.jmp(done);
			// ELEM_VAL (2)
			a.bind(tryValG);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.NE, tryDblG);
			a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
			a.jmp(done);
			// ELEM_DBL (1) or ELEM_F64 (6)
			a.bind(tryDblG);
			var doDblG = a.newLabel();
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.E, doDblG);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_F64); a.jcc(CC.NE, tryHoleyG);
			a.bind(doDblG);
			a.movsdRM(Asm.XMM0, new M(Asm.R8, 0, Asm.RCX, 8));
			boxXmm0();
			a.jmp(done);
			// ELEM_HOLEY (3) or ELEM_HOLEY_DBL (4)
			a.bind(tryHoleyG);
			var doHoleyG = a.newLabel();
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY); a.jcc(CC.E, doHoleyG);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY_DBL); a.jcc(CC.NE, tryU8G);
			a.bind(doHoleyG);
			a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
			movI64(Asm.R9, Val.HOLE());
			a.aluRR(Asm.CMP, 8, Asm.RAX, Asm.R9);
			movI64(Asm.R9, Val.UNDEF());
			a.cmovRR(CC.E, 8, Asm.RAX, Asm.R9);
			a.jmp(done);
			// ELEM_U8 (4)
			a.bind(tryU8G);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_U8); a.jcc(CC.NE, tryI32G);
			a.movzx8(Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 1));
			a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
			a.jmp(done);
			// ELEM_I32 (5)
			a.bind(tryI32G);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_I32); a.jcc(CC.NE, slow);
			a.load(4, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 4));
			a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
			a.jmp(done);
			if (tryObjKeyed) {
				a.bind(notArr);
				emitDynKeyedGetElem(rb, rk, eic, slow, done);
			}
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(idxDbl2);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RCX);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.jmp(idxOk2);
				a.bind(slow);
				loadV(argReg(0), rb); loadV(argReg(1), rk); movPtr(argReg(2), eic);
				callHelper(JitA64.H_GET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		// Keyed-object ElemIC fast path (`obj[strKey]` when only bit 12 seen)
		if (tryObjKeyed) {
			emitDynKeyedGetElem(rb, rk, eic, slow, done);
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), rb); loadV(argReg(1), rk); movPtr(argReg(2), eic);
				callHelper(JitA64.H_GET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		loadV(argReg(0), rb); loadV(argReg(1), rk); movPtr(argReg(2), eic);
		callHelper(JitA64.H_GET_ELEM); checkExc();
		storeV(ra, Asm.RAX);
	}

	function emitDynKeyedGetElem(rb:Int, rk:Int, eic:Ptr, slow:Int, done:Int) {
		var loop = a.newLabel(), hit = a.newLabel(), nextW = a.newLabel(), ovfHit = a.newLabel();
		var dictPath = a.newLabel(), dictProbe = a.newLabel(), dictHit = a.newLabel(), dictNext = a.newLabel(), cmpLoop = a.newLabel();
		loadV(Asm.RAX, rb);
		checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow); // T_OBJ
		loadV(Asm.RCX, rk);
		checkTag(Asm.RCX, 3); a.jcc(CC.NE, slow); // T_STR
		untagPtr(Asm.R8, Asm.RAX); // R8 = Obj*
		untagPtr(Asm.RCX, Asm.RCX); // RCX = Str*
		a.load(4, Asm.RDX, new M(Asm.R8, Val.OBJ_SHAPE_ID));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.E, dictPath);
		movPtr(Asm.R9, eic);
		a.load(4, Asm.R10, new M(Asm.R9, Val.EIC_OCOUNT));
		a.testRR(4, Asm.R10, Asm.R10); a.jcc(CC.E, slow);
		a.aluRI(Asm.CMP, 4, Asm.R10, Val.EIC_MAX_WAYS); a.jcc(CC.A, slow);
		a.lea(8, Asm.R11, new M(Asm.R9, Val.EIC_WAYS));
		a.bind(loop);
		a.aluRM(Asm.CMP, 4, Asm.RDX, new M(Asm.R11, 0)); a.jcc(CC.NE, nextW);
		a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R11, 8)); a.jcc(CC.E, hit);
		a.bind(nextW);
		a.aluRI(Asm.ADD, 8, Asm.R11, Val.EIC_WAY_SIZE);
		a.aluRI(Asm.SUB, 4, Asm.R10, 1);
		a.jcc(CC.NE, loop);
		a.jmp(slow);
		a.bind(hit);
		a.load(4, Asm.RDX, new M(Asm.R11, 4)); // EDX = slot
		a.aluRI(Asm.CMP, 4, Asm.RDX, Val.OBJ_INLINE_N); a.jcc(CC.AE, ovfHit);
		a.load(8, Asm.RAX, new M(Asm.R8, Val.OBJ_INLINE, Asm.RDX, 8));
		a.jmp(done);
		a.bind(ovfHit);
		a.load(8, Asm.R8, new M(Asm.R8, Val.OBJ_OVERFLOW));
		a.aluRI(Asm.SUB, 4, Asm.RDX, Val.OBJ_INLINE_N);
		a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RDX, 8));
		a.jmp(done);
		// Inline Dict-mode linear probe fast path (R8=Obj*, RCX=Str*)
		a.bind(dictPath);
		a.load(4, Asm.R9, new M(Asm.RCX, Val.STR_HASH));
		a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.E, slow);
		a.load(4, Asm.RAX, new M(Asm.RCX, Val.STR_FLAGS));
		a.testRI(4, Asm.RAX, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
		a.load(8, Asm.R8, new M(Asm.R8, Val.OBJ_SHAPE)); // R8 = Dict*
		a.load(4, Asm.R10, new M(Asm.R8, Val.DICT_MASK));
		a.load(8, Asm.R8, new M(Asm.R8, Val.DICT_ENTRIES));
		a.movRR(4, Asm.RDX, Asm.R9);
		a.aluRR(Asm.AND, 4, Asm.RDX, Asm.R10); // RDX = idx = h & mask
		a.bind(dictProbe);
		a.movRR(8, Asm.R11, Asm.RDX);
		a.shiftI(Asm.SHL, 8, Asm.R11, 4);
		a.load(8, Asm.RSI, new M(Asm.R8, 0, Asm.R11, 1));
		a.testRR(8, Asm.RSI, Asm.RSI); a.jcc(CC.E, slow);
		a.aluRR(Asm.CMP, 8, Asm.RSI, Asm.RCX); a.jcc(CC.E, dictHit);
		a.aluRI(Asm.CMP, 8, Asm.RSI, 1); a.jcc(CC.E, dictNext);
		a.aluRM(Asm.CMP, 4, Asm.R9, new M(Asm.RSI, Val.STR_HASH)); a.jcc(CC.NE, dictNext);
		a.load(4, Asm.RAX, new M(Asm.RSI, Val.STR_FLAGS));
		a.testRI(4, Asm.RAX, Val.STR_FLAG_UTF16); a.jcc(CC.NE, dictNext);
		a.load(4, Asm.RDI, new M(Asm.RSI, Val.STR_LEN));
		a.aluRM(Asm.CMP, 4, Asm.RDI, new M(Asm.RCX, Val.STR_LEN)); a.jcc(CC.NE, dictNext);
		a.testRR(4, Asm.RDI, Asm.RDI); a.jcc(CC.E, dictHit);
		a.bind(cmpLoop);
		a.aluRI(Asm.SUB, 4, Asm.RDI, 1);
		a.movzx8(Asm.RAX, new M(Asm.RSI, Val.STR_DATA, Asm.RDI, 1));
		a.movzx8(Asm.R11, new M(Asm.RCX, Val.STR_DATA, Asm.RDI, 1));
		a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.R11); a.jcc(CC.NE, dictNext);
		a.testRR(4, Asm.RDI, Asm.RDI); a.jcc(CC.NE, cmpLoop);
		a.bind(dictHit);
		a.movRR(8, Asm.R11, Asm.RDX);
		a.shiftI(Asm.SHL, 8, Asm.R11, 4);
		a.load(8, Asm.RAX, new M(Asm.R8, 8, Asm.R11, 1));
		a.jmp(done);
		a.bind(dictNext);
		a.aluRI(Asm.ADD, 4, Asm.RDX, 1);
		a.aluRR(Asm.AND, 4, Asm.RDX, Asm.R10);
		a.jmp(dictProbe);
	}

	function emitDynKeyedSetElem(ra:Int, rb:Int, rv:Int, eic:Ptr, slow:Int, done:Int) {
		var loop = a.newLabel(), hit = a.newLabel(), nextW = a.newLabel(), ovfWrite = a.newLabel();
		var dictPath = a.newLabel(), dictProbe = a.newLabel(), dictHit = a.newLabel(), dictNext = a.newLabel(), cmpLoop = a.newLabel();
		loadV(Asm.RAX, ra);
		checkTag(Asm.RAX, 4); a.jcc(CC.NE, slow); // T_OBJ
		loadV(Asm.RCX, rb);
		checkTag(Asm.RCX, 3); a.jcc(CC.NE, slow); // T_STR
		untagPtr(Asm.R8, Asm.RAX); // R8 = Obj*
		untagPtr(Asm.RCX, Asm.RCX); // RCX = Str*
		a.load(4, Asm.RDX, new M(Asm.R8, Val.OBJ_SHAPE_ID));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.E, dictPath);
		movPtr(Asm.R9, eic);
		a.load(4, Asm.R10, new M(Asm.R9, Val.EIC_OCOUNT));
		a.testRR(4, Asm.R10, Asm.R10); a.jcc(CC.E, slow);
		a.aluRI(Asm.CMP, 4, Asm.R10, Val.EIC_MAX_WAYS); a.jcc(CC.A, slow);
		a.lea(8, Asm.R11, new M(Asm.R9, Val.EIC_WAYS));
		a.bind(loop);
		a.aluRM(Asm.CMP, 4, Asm.RDX, new M(Asm.R11, 0)); a.jcc(CC.NE, nextW);
		a.aluRM(Asm.CMP, 8, Asm.RCX, new M(Asm.R11, 8)); a.jcc(CC.E, hit);
		a.bind(nextW);
		a.aluRI(Asm.ADD, 8, Asm.R11, Val.EIC_WAY_SIZE);
		a.aluRI(Asm.SUB, 4, Asm.R10, 1);
		a.jcc(CC.NE, loop);
		a.jmp(slow);
		a.bind(hit);
		a.load(4, Asm.RDX, new M(Asm.R11, 4)); // EDX = slot
		a.load(8, Asm.R9, new M(Asm.R11, 16)); // R9 = dstSh (0 if overwrite)
		loadV(Asm.RAX, rv); // RAX = val
		a.aluRI(Asm.CMP, 4, Asm.RDX, Val.OBJ_INLINE_N); a.jcc(CC.AE, ovfWrite);
		a.store(8, new M(Asm.R8, Val.OBJ_INLINE, Asm.RDX, 8), Asm.RAX);
		a.testRR(8, Asm.R9, Asm.R9); a.jcc(CC.E, done);
		a.store(8, new M(Asm.R8, Val.OBJ_SHAPE), Asm.R9);
		a.load(4, Asm.RDX, new M(Asm.R9, Val.SH_ID));
		a.store(4, new M(Asm.R8, Val.OBJ_SHAPE_ID), Asm.RDX);
		a.jmp(done);
		a.bind(ovfWrite);
		a.testRR(8, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
		a.load(8, Asm.R8, new M(Asm.R8, Val.OBJ_OVERFLOW));
		a.aluRI(Asm.SUB, 4, Asm.RDX, Val.OBJ_INLINE_N);
		a.store(8, new M(Asm.R8, 0, Asm.RDX, 8), Asm.RAX);
		a.jmp(done);
		// Inline Dict-mode overwrite fast path (R8=Obj*, RCX=Str*)
		a.bind(dictPath);
		a.load(4, Asm.RAX, new M(Asm.R8, Val.OBJ_CAP));
		a.testRI(4, Asm.RAX, 0x40000000); a.jcc(CC.NE, slow); // proto object -> slow
		a.load(4, Asm.R9, new M(Asm.RCX, Val.STR_HASH));
		a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.E, slow);
		a.load(4, Asm.RAX, new M(Asm.RCX, Val.STR_FLAGS));
		a.testRI(4, Asm.RAX, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
		a.load(8, Asm.R8, new M(Asm.R8, Val.OBJ_SHAPE)); // R8 = Dict*
		a.load(4, Asm.R10, new M(Asm.R8, Val.DICT_MASK));
		a.load(8, Asm.R8, new M(Asm.R8, Val.DICT_ENTRIES));
		a.movRR(4, Asm.RDX, Asm.R9);
		a.aluRR(Asm.AND, 4, Asm.RDX, Asm.R10);
		a.bind(dictProbe);
		a.movRR(8, Asm.R11, Asm.RDX);
		a.shiftI(Asm.SHL, 8, Asm.R11, 4);
		a.load(8, Asm.RSI, new M(Asm.R8, 0, Asm.R11, 1));
		a.testRR(8, Asm.RSI, Asm.RSI); a.jcc(CC.E, slow);
		a.aluRR(Asm.CMP, 8, Asm.RSI, Asm.RCX); a.jcc(CC.E, dictHit);
		a.aluRI(Asm.CMP, 8, Asm.RSI, 1); a.jcc(CC.E, dictNext);
		a.aluRM(Asm.CMP, 4, Asm.R9, new M(Asm.RSI, Val.STR_HASH)); a.jcc(CC.NE, dictNext);
		a.load(4, Asm.RAX, new M(Asm.RSI, Val.STR_FLAGS));
		a.testRI(4, Asm.RAX, Val.STR_FLAG_UTF16); a.jcc(CC.NE, dictNext);
		a.load(4, Asm.RDI, new M(Asm.RSI, Val.STR_LEN));
		a.aluRM(Asm.CMP, 4, Asm.RDI, new M(Asm.RCX, Val.STR_LEN)); a.jcc(CC.NE, dictNext);
		a.testRR(4, Asm.RDI, Asm.RDI); a.jcc(CC.E, dictHit);
		a.bind(cmpLoop);
		a.aluRI(Asm.SUB, 4, Asm.RDI, 1);
		a.movzx8(Asm.RAX, new M(Asm.RSI, Val.STR_DATA, Asm.RDI, 1));
		a.movzx8(Asm.R11, new M(Asm.RCX, Val.STR_DATA, Asm.RDI, 1));
		a.aluRR(Asm.CMP, 4, Asm.RAX, Asm.R11); a.jcc(CC.NE, dictNext);
		a.testRR(4, Asm.RDI, Asm.RDI); a.jcc(CC.NE, cmpLoop);
		a.bind(dictHit);
		a.movRR(8, Asm.R11, Asm.RDX);
		a.shiftI(Asm.SHL, 8, Asm.R11, 4);
		loadV(Asm.RAX, rv);
		a.store(8, new M(Asm.R8, 8, Asm.R11, 1), Asm.RAX);
		a.jmp(done);
		a.bind(dictNext);
		a.aluRI(Asm.ADD, 4, Asm.RDX, 1);
		a.aluRR(Asm.AND, 4, Asm.RDX, Asm.R10);
		a.jmp(dictProbe);
	}

	function emitSetElemIC(ra:Int, rb:Int, c:Int) {
		var rv = c & 0xFFF;
		var icIdx = c >>> 12;
		var eic = p.elemIcs.add(icIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var slow = a.newLabel(), done = a.newLabel();

		var monoKind = -1;
		for (k in [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_VAL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL, Val.ELEM_U8, Val.ELEM_I32, Val.ELEM_F64]) {
			if (kinds == (1 << k)) { monoKind = k; break; }
		}

		if (monoKind >= 0) {
			var idxDbl = a.newLabel(), idxOk = a.newLabel();
			loadV(Asm.RAX, ra);
			loadV(Asm.RCX, rb);
			loadV(Asm.RDX, rv);
			checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, idxDbl);
			a.bind(idxOk);
			untagPtr(Asm.R8, Asm.RAX);
			a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
			a.aluRI(Asm.CMP, 4, Asm.R9, monoKind); a.jcc(CC.NE, slow);
			a.movRR(4, Asm.RCX, Asm.RCX);
			a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
			a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
			switch monoKind {
				case Val.ELEM_INT | Val.ELEM_I32:
					a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, slow);
					a.store(4, new M(Asm.R8, 0, Asm.RCX, 4), Asm.RDX);
				case Val.ELEM_U8:
					a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, slow);
					a.store(1, new M(Asm.R8, 0, Asm.RCX, 1), Asm.RDX);
				case Val.ELEM_DBL | Val.ELEM_HOLEY_DBL | Val.ELEM_F64:
					unboxToXmm(Asm.RDX, Asm.XMM0, slow);
					a.movsdMR(new M(Asm.R8, 0, Asm.RCX, 8), Asm.XMM0);
				case Val.ELEM_VAL | Val.ELEM_HOLEY:
					a.store(8, new M(Asm.R8, 0, Asm.RCX, 8), Asm.RDX);
				case _:
			}
			a.bind(done);
			addCold(() -> {
				a.bind(idxDbl);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RCX);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.jmp(idxOk);
				a.bind(slow);
				loadV(argReg(0), ra); loadV(argReg(1), rb); loadV(argReg(2), rv); movPtr(argReg(3), eic);
				callHelper(JitA64.H_SET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		var tryObjKeyedS = (kinds & Val.EIC_BIT_OBJ) != 0 || kinds == 0;
		var tryMultiArrS = (kinds & 0xFFF) != 0;
		if (tryMultiArrS) {
			var notArrS = tryObjKeyedS ? a.newLabel() : slow;
			var idxDblS = a.newLabel(), idxOkS = a.newLabel();
			loadV(Asm.RAX, ra);
			checkTag(Asm.RAX, 5); a.jcc(CC.NE, notArrS);
			loadV(Asm.RCX, rb);
			loadV(Asm.RDX, rv);
			a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, idxDblS);
			a.bind(idxOkS);
			untagPtr(Asm.R8, Asm.RAX);
			a.movRR(4, Asm.RCX, Asm.RCX);
			a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN)); a.jcc(CC.AE, slow);
			a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
			a.load(8, Asm.R8, new M(Asm.R8, Val.ARR_DATA));
			var tryValS = a.newLabel(), tryDblS = a.newLabel(), tryU8S = a.newLabel(), tryI32S = a.newLabel();
			// ELEM_INT (0)
			a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, tryValS);
			a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, slow);
			a.store(4, new M(Asm.R8, 0, Asm.RCX, 4), Asm.RDX);
			a.jmp(done);
			// ELEM_VAL (2) or ELEM_HOLEY (3)
			a.bind(tryValS);
			var doValS = a.newLabel();
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.E, doValS);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY); a.jcc(CC.NE, tryDblS);
			a.bind(doValS);
			a.store(8, new M(Asm.R8, 0, Asm.RCX, 8), Asm.RDX);
			a.jmp(done);
			// ELEM_DBL (1) or ELEM_HOLEY_DBL (4) or ELEM_F64 (7)
			a.bind(tryDblS);
			var doDblS = a.newLabel();
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.E, doDblS);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY_DBL); a.jcc(CC.E, doDblS);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_F64); a.jcc(CC.NE, tryU8S);
			a.bind(doDblS);
			unboxToXmm(Asm.RDX, Asm.XMM0, slow);
			a.movsdMR(new M(Asm.R8, 0, Asm.RCX, 8), Asm.XMM0);
			a.jmp(done);
			// ELEM_U8 (4)
			a.bind(tryU8S);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_U8); a.jcc(CC.NE, tryI32S);
			a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, slow);
			a.store(1, new M(Asm.R8, 0, Asm.RCX, 1), Asm.RDX);
			a.jmp(done);
			// ELEM_I32 (5)
			a.bind(tryI32S);
			a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_I32); a.jcc(CC.NE, slow);
			a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, slow);
			a.store(4, new M(Asm.R8, 0, Asm.RCX, 4), Asm.RDX);
			a.jmp(done);
			if (tryObjKeyedS) {
				a.bind(notArrS);
				emitDynKeyedSetElem(ra, rb, rv, eic, slow, done);
			}
			a.bind(done);
			addCold(() -> {
				a.bind(idxDblS);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RCX);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.jmp(idxOkS);
				a.bind(slow);
				loadV(argReg(0), ra); loadV(argReg(1), rb); loadV(argReg(2), rv); movPtr(argReg(3), eic);
				callHelper(JitA64.H_SET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		if (tryObjKeyedS) {
			emitDynKeyedSetElem(ra, rb, rv, eic, slow, done);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				loadV(argReg(0), ra); loadV(argReg(1), rb); loadV(argReg(2), rv); movPtr(argReg(3), eic);
				callHelper(JitA64.H_SET_ELEM); checkExc();
				a.jmp(done);
			});
			return;
		}

		loadV(argReg(0), ra); loadV(argReg(1), rb); loadV(argReg(2), rv); movPtr(argReg(3), eic);
		callHelper(JitA64.H_SET_ELEM); checkExc();
	}

	// ---- Direct Polymorphic JS-to-JS Call (any already-JIT'd non-ctor JS function!) ----
	function emitPolyCallChecked(rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, slow:Int, done:Int) {
		loadV(Asm.RAX, fnReg);
		checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN (-6)
		untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
		a.load(4, Asm.RDX, new M(Asm.RCX, Val.FN_PROTO_ID));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, slow); // negative protoId -> builtin -> slow
		a.load(8, Asm.R8, new M(Asm.RCX, Val.FN_META)); // R8 = FnMeta*
		a.load(4, Asm.RDX, new M(Asm.R8, Val.FM_FLAGS));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.NE, slow); // class ctor / needsNewTarget -> slow
		a.load(8, Asm.R10, new M(Asm.R8, Val.FM_ENTRY));
		a.testRR(8, Asm.R10, Asm.R10); a.jcc(CC.E, slow); // not yet JIT-compiled -> slow

		// Save old RSP, Fn*, FnMeta*, jitEntry in RBP-relative slots
		a.store(8, new M(Asm.RBP, slotTmp0()), Asm.RSP);
		a.store(8, new M(Asm.RBP, slotTmp1()), Asm.RCX);
		a.store(8, new M(Asm.RBP, slotTmp2()), Asm.R8);
		a.store(8, new M(Asm.RBP, slotTmp3()), Asm.R10);

		// Allocate dynamic callee frame on native stack (FM_FRAME_BYTES is 16-aligned!)
		var extraShadow = win ? 32 : 0;
		a.load(4, Asm.RDX, new M(Asm.R8, Val.FM_FRAME_BYTES)); // zero-extended 32->64
		if (extraShadow > 0) a.aluRI(Asm.ADD, 8, Asm.RDX, extraShadow);
		a.aluRR(Asm.SUB, 8, Asm.RSP, Asm.RDX);
		a.lea(8, Asm.R9, new M(Asm.RSP, extraShadow)); // R9 = calleeRegs

		// Fill 0..localCount-1 with UNDEF
		a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_LOCAL_CNT));
		var fillEnd = a.newLabel(), fillLoop = a.newLabel();
		a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, fillEnd);
		movI64(Asm.RAX, Val.UNDEF());
		a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
		a.bind(fillLoop);
		a.store(8, new M(Asm.R9, 0, Asm.RDX, 8), Asm.RAX);
		a.aluRI(Asm.ADD, 4, Asm.RDX, 1);
		a.aluRR(Asm.CMP, 4, Asm.RDX, Asm.RCX);
		a.jcc(CC.B, fillLoop);
		a.bind(fillEnd);

		// Copy 0..min(nargs, argCount)-1 args
		if (nargs > 0) {
			a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_ARG_COUNT));
			for (i in 0...nargs) {
				var skipA = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.RCX, i);
				a.jcc(CC.BE, skipA);
				loadV(Asm.RAX, argBase + i);
				a.store(8, new M(Asm.R9, i * 8), Asm.RAX);
				a.bind(skipA);
			}
		}
		// Set callee `this`
		a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_THIS_REG));
		if (isMethod) loadV(Asm.RAX, rb) else movI64(Asm.RAX, Val.UNDEF());
		a.store(8, new M(Asm.R9, 0, Asm.RCX, 8), Asm.RAX);

		// Set up C ABI args: (calleeRegs, Fn*, globals, helpers) & call R10!
		a.lea(8, argReg(0), new M(Asm.RSP, extraShadow));
		a.load(8, argReg(1), new M(Asm.RBP, slotTmp1()));
		a.load(8, argReg(2), new M(Asm.RBP, slotGlob()));
		a.movRR(8, argReg(3), R_HELP);
		a.load(8, Asm.R10, new M(Asm.RBP, slotTmp3()));
		a.callR(Asm.R10);
		if (inCold) restoreColdFpr() else clearFprShadow();
		a.load(8, Asm.RSP, new M(Asm.RBP, slotTmp0()));
		checkExc();
		a.jmp(done);
	}

	// ---- Calls (Direct JIT-to-JIT + Polymorphic CallIC + Inline Builtins + Fallback) ----

	function emitCall(pc:Int, ra:Int, rb:Int, c:Int, isMethod:Bool, isNew:Bool) {
		var nargs = c & 0xFF;
		var icIdx = c >>> 8;
		var cic = p.callIcs.add(icIdx * Val.CIC_SIZE);
		var fnReg = isMethod ? (rb + 1) : rb;
		var argBase = isMethod ? (rb + 2) : (isNew ? (rb + 2) : (rb + 1));

		// Fused GET_PROP + CALL_METHOD builtin fast path (eliminates GET_PROP entirely!)
		if (isMethod && fusedCallBid.exists(pc)) {
			if (tryEmitFusedBuiltin(fusedCallBid.get(pc), fusedCallPic.get(pc), ra, rb, argBase, nargs, cic)) return;
		}

		var targetPid = Mem.getI32(cic, Val.CIC_PID);
		if (!isNew && targetPid <= -3) {
			var bid = -(targetPid + 1);
			if (tryEmitBuiltin(bid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
		}
		// Speculatively inline hot builtins on cold OSR/early-compiled arms (guarded by exact builtin ID!)
		if (!isNew && targetPid == -1 && isMethod) {
			var scan = pc - 1;
			var lim = pc > 8 ? pc - 8 : 0;
			while (scan >= lim) {
				var sw0 = Mem.getI32(p.ins, scan * 8);
				if ((sw0 & 0xFF) == IrOp.GET_PROP && ((sw0 >>> 8) & 0xFFF) == fnReg) {
					var picIdx = Mem.getI32(p.ins, scan * 8 + 4);
					var pname = Mem.getPtr(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_NAME);
					var pstr = Heap.toHx(pname);
					var specBid = if (pname == Rt.sPush && nargs == 1) Rt.B_ARR_PUSH
						else if (pname == Rt.sPop && nargs == 0) Rt.B_ARR_POP
						else if (pname == Rt.sCharCodeAt && nargs == 1) Rt.B_STR_CHARCODEAT
						else if (pname == Rt.sCharAt && nargs == 1) Rt.B_STR_CHARAT
						else if (pname == Rt.sIsArray && nargs == 1) Rt.B_ARR_ISARRAY
						else if (pname == Rt.sSubstring && nargs == 1) Rt.B_STR_SUBSTRING
						else if (pname == Rt.sImul && nargs == 2) Rt.B_MATH_IMUL
						else if (pstr == "floor" && nargs == 1) Rt.B_MATH_FLOOR
						else if (pstr == "ceil" && nargs == 1) Rt.B_MATH_CEIL
						else if (pstr == "round" && nargs == 1) Rt.B_MATH_ROUND
						else if (pstr == "trunc" && nargs == 1) Rt.B_MATH_TRUNC
						else if (pstr == "sqrt" && nargs == 1) Rt.B_MATH_SQRT
						else if (pstr == "abs" && nargs == 1) Rt.B_MATH_ABS
						else if (pstr == "sin" && nargs == 1) Rt.B_MATH_SIN
						else if (pstr == "cos" && nargs == 1) Rt.B_MATH_COS
						else 0;
					if (specBid > 0 && tryEmitBuiltin(specBid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
					break;
				}
				scan--;
			}
		}

		// Monomorphic direct native JS-to-JS call fast path (including base & derived ES6 class ctors for CALL_NEW!)
		if (targetPid >= 0 && targetPid < Ir.protos.length) {
			var cp = Ir.protos[targetPid];
			var okMono = JitA64.isEligible(cp) && cp.numRegs <= 64
				&& (isNew ? true : (!cp.needsNewTarget && !cp.hasCheckCtor && !cp.isClassCtor));
			if (okMono) {
				var calleeEntry = Mem.getPtr(cp.meta, Val.FM_ENTRY);
				if (calleeEntry.isNull() && cp.id != p.id && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 0) {
					calleeEntry = compileFn(cp);
				}
				var slow = a.newLabel(), done = a.newLabel();
				loadV(Asm.RAX, fnReg);
				checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN
				untagPtr(Asm.RSI, Asm.RAX); // RSI = Fn*
				a.load(4, Asm.RCX, new M(Asm.RSI, Val.FN_PROTO_ID));
				a.aluRI(Asm.CMP, 4, Asm.RCX, targetPid); a.jcc(CC.NE, slow);
				if (calleeEntry.isNull()) {
					a.load(8, Asm.R10, new M(Asm.RSI, Val.FN_META));
					a.load(8, Asm.R10, new M(Asm.R10, Val.FM_ENTRY));
					a.testRR(8, Asm.R10, Asm.R10); a.jcc(CC.E, slow);
				}

				if (isNew) {
					// Guard newTarget (regs[rb + 1]) is T_FN -> save ntVal in slotTmp3
					loadV(Asm.RAX, rb + 1);
					checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
					a.store(8, new M(Asm.RBP, slotTmp0()), Asm.RSI);
					if (calleeEntry.isNull()) a.store(8, new M(Asm.RBP, slotTmp2()), Asm.R10);
					a.store(8, new M(Asm.RBP, slotTmp3()), Asm.RAX);
					if (!cp.isDerivedCtor) {
						untagPtr(Asm.R8, Asm.RAX); // R8 = ntFn*
						a.load(8, Asm.RDX, new M(Asm.R8, Val.FN_CTOR_PROTO));
						movI64(Asm.RCX, Val.NULL());
						a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.RCX); a.jcc(CC.E, slow);
						a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, slow);
						emitInlineNewObj(-1, false); // RAX = Val.ofObj(inst)
						a.store(8, new M(Asm.RBP, slotTmp1()), Asm.RAX);
					} else {
						movI64(Asm.RAX, Val.UNDEF());
						a.store(8, new M(Asm.RBP, slotTmp1()), Asm.RAX);
					}
					// Save prevNt = *curNewTargetPtr into slotTmp4 and write *curNewTargetPtr = ntVal
					a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
					a.load(8, Asm.RCX, new M(Asm.R8, 0));
					a.store(8, new M(Asm.RBP, slotTmp4()), Asm.RCX);
					a.load(8, Asm.RCX, new M(Asm.RBP, slotTmp3()));
					a.store(8, new M(Asm.R8, 0), Asm.RCX);
					a.load(8, Asm.RSI, new M(Asm.RBP, slotTmp0()));
					if (calleeEntry.isNull()) a.load(8, Asm.R10, new M(Asm.RBP, slotTmp2()));
				}

				// Allocate callee register frame on native stack (16-byte aligned + Win64 shadow!)
				var fbytes = (cp.numRegs * 8 + 15) & ~15;
				var extraShadow = win ? 32 : 0;
				a.aluRI(Asm.SUB, 8, Asm.RSP, fbytes + extraShadow);
				var regOff = extraShadow;
				var copyN = nargs < cp.argCount ? nargs : cp.argCount;
				for (i in 0...copyN) {
					loadV(Asm.RCX, argBase + i);
					a.store(8, new M(Asm.RSP, regOff + i * 8), Asm.RCX);
				}
				if (copyN < cp.localCount) {
					movI64(Asm.RCX, Val.UNDEF());
					for (i in copyN...cp.localCount) a.store(8, new M(Asm.RSP, regOff + i * 8), Asm.RCX);
				}
				if (isNew) {
					a.load(8, Asm.RCX, new M(Asm.RBP, slotTmp1()));
					a.store(8, new M(Asm.RSP, regOff + cp.thisReg * 8), Asm.RCX);
				} else if (isMethod) {
					loadV(Asm.RCX, rb);
					a.store(8, new M(Asm.RSP, regOff + cp.thisReg * 8), Asm.RCX);
				} else {
					movI64(Asm.RCX, Val.UNDEF());
					a.store(8, new M(Asm.RSP, regOff + cp.thisReg * 8), Asm.RCX);
				}

				// Set up C ABI args: (calleeRegs, Fn*, globals, helpers) & load live FM_ENTRY so tier-2 recompiles apply!
				a.movRR(8, Asm.R11, Asm.RSI);
				a.load(8, Asm.R10, new M(Asm.R11, Val.FN_META));
				a.load(8, Asm.R10, new M(Asm.R10, Val.FM_ENTRY));
				a.lea(8, argReg(0), new M(Asm.RSP, regOff));
				a.movRR(8, argReg(1), Asm.R11);
				a.load(8, argReg(2), new M(Asm.RBP, slotGlob()));
				a.movRR(8, argReg(3), R_HELP);
				a.callR(Asm.R10);
				if (inCold) restoreColdFpr() else clearFprShadow();
				a.aluRI(Asm.ADD, 8, Asm.RSP, fbytes + extraShadow);
				if (isNew) {
					// ALWAYS restore prevNt BEFORE checkExc()!
					a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
					a.load(8, Asm.RCX, new M(Asm.RBP, slotTmp4()));
					a.store(8, new M(Asm.R8, 0), Asm.RCX);
				}
				checkExc();
				if (isNew) {
					checkTag(Asm.RAX, 4); a.jcc(CC.E, done);
					checkTag(Asm.RAX, 5); a.jcc(CC.E, done);
					checkTag(Asm.RAX, 6); a.jcc(CC.E, done);
					a.load(8, Asm.RAX, new M(Asm.RBP, slotTmp1()));
				}
				a.bind(done);
				storeV(ra, Asm.RAX);

				addCold(() -> {
					a.bind(slow);
					if (nargs <= 6) {
						var realSlow = a.newLabel();
						if (isNew) emitPolyCallNewChecked(rb, argBase, nargs, realSlow, done)
						else emitPolyCallChecked(rb, fnReg, argBase, nargs, isMethod, realSlow, done);
						a.bind(realSlow);
					}
					emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, isNew, cic);
					a.jmp(done);
				});
				return;
			}
		}

		// Direct Polymorphic JS-to-JS call / `new Ctor(...)` (zero C-callback!)
		if (nargs <= 6) {
			var slow = a.newLabel(), done = a.newLabel();
			if (isNew) emitPolyCallNewChecked(rb, argBase, nargs, slow, done)
			else emitPolyCallChecked(rb, fnReg, argBase, nargs, isMethod, slow, done);
			a.bind(done);
			storeV(ra, Asm.RAX);
			addCold(() -> {
				a.bind(slow);
				emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, isNew, cic);
				a.jmp(done);
			});
			return;
		}

		emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, isNew, cic);
		storeV(ra, Asm.RAX);
	}

	function emitPolyCallNewChecked(rb:Int, argBase:Int, nargs:Int, slow:Int, done:Int) {
		loadV(Asm.RAX, rb);
		checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN
		untagPtr(Asm.RCX, Asm.RAX); // RCX = Fn*
		a.load(4, Asm.RDX, new M(Asm.RCX, Val.FN_PROTO_ID));
		a.testRR(4, Asm.RDX, Asm.RDX); a.jcc(CC.S, slow); // builtin -> slow
		a.load(8, Asm.R8, new M(Asm.RCX, Val.FN_META)); // R8 = FnMeta*
		a.load(4, Asm.RDX, new M(Asm.R8, Val.FM_FLAGS));
		a.testRI(4, Asm.RDX, 2); a.jcc(CC.NE, slow); // bit 1 = isDerivedCtor -> slow
		a.load(8, Asm.R10, new M(Asm.R8, Val.FM_ENTRY));
		a.testRR(8, Asm.R10, Asm.R10); a.jcc(CC.E, slow);

		loadV(Asm.RAX, rb + 1); // ntVal
		checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
		untagPtr(Asm.R9, Asm.RAX); // ntFn*
		a.load(8, Asm.RDX, new M(Asm.R9, Val.FN_CTOR_PROTO));
		movI64(Asm.R11, Val.NULL());
		a.aluRR(Asm.CMP, 8, Asm.RDX, Asm.R11); a.jcc(CC.E, slow);
		a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.E, slow);

		a.store(8, new M(Asm.RBP, slotTmp0()), Asm.RCX); // Fn*
		a.store(8, new M(Asm.RBP, slotTmp1()), Asm.R8);  // FnMeta*
		a.store(8, new M(Asm.RBP, slotTmp2()), Asm.R10); // jitEntry
		a.store(8, new M(Asm.RBP, slotTmp3()), Asm.RAX); // ntVal
		emitInlineNewObj(-1, false); // RAX = Val.ofObj(inst)

		// Save prevNt -> R11, set *curNewTargetPtr = ntVal
		a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
		a.load(8, Asm.R11, new M(Asm.R8, 0));
		a.load(8, Asm.RCX, new M(Asm.RBP, slotTmp3()));
		a.store(8, new M(Asm.R8, 0), Asm.RCX);

		// Allocate [oldRsp, inst, prevNt, pad] (32B) + FM_FRAME_BYTES + extraShadow on native stack
		var extraShadow = win ? 32 : 0;
		a.load(8, Asm.R8, new M(Asm.RBP, slotTmp1())); // R8 = FnMeta*
		a.load(4, Asm.RDX, new M(Asm.R8, Val.FM_FRAME_BYTES));
		a.aluRI(Asm.ADD, 8, Asm.RDX, 32 + extraShadow);
		a.movRR(8, Asm.RCX, Asm.RSP); // oldRsp
		a.aluRR(Asm.SUB, 8, Asm.RSP, Asm.RDX);
		a.store(8, new M(Asm.RSP, extraShadow + 0), Asm.RCX);  // oldRsp
		a.store(8, new M(Asm.RSP, extraShadow + 8), Asm.RAX);  // inst
		a.store(8, new M(Asm.RSP, extraShadow + 16), Asm.R11); // prevNt
		a.lea(8, Asm.R9, new M(Asm.RSP, extraShadow + 32));    // R9 = calleeRegs

		// Fill 0..localCount-1 with UNDEF
		a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_LOCAL_CNT));
		var fillEnd = a.newLabel(), fillLoop = a.newLabel();
		a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, fillEnd);
		movI64(Asm.R10, Val.UNDEF());
		a.aluRR(Asm.XOR, 4, Asm.RDX, Asm.RDX);
		a.bind(fillLoop);
		a.store(8, new M(Asm.R9, 0, Asm.RDX, 8), Asm.R10);
		a.aluRI(Asm.ADD, 4, Asm.RDX, 1);
		a.aluRR(Asm.CMP, 4, Asm.RDX, Asm.RCX);
		a.jcc(CC.B, fillLoop);
		a.bind(fillEnd);

		// Store `this = inst` (still in RAX!)
		a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_THIS_REG));
		a.store(8, new M(Asm.R9, 0, Asm.RCX, 8), Asm.RAX);

		if (nargs > 0) {
			a.load(4, Asm.RCX, new M(Asm.R8, Val.FM_ARG_COUNT));
			for (i in 0...nargs) {
				var skipA = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.RCX, i);
				a.jcc(CC.BE, skipA);
				loadV(Asm.RAX, argBase + i);
				a.store(8, new M(Asm.R9, i * 8), Asm.RAX);
				a.bind(skipA);
			}
		}

		// C ABI args: (calleeRegs, Fn*, globals, helpers)
		a.lea(8, argReg(0), new M(Asm.RSP, extraShadow + 32));
		a.load(8, argReg(1), new M(Asm.RBP, slotTmp0()));
		a.load(8, argReg(2), new M(Asm.RBP, slotGlob()));
		a.movRR(8, argReg(3), R_HELP);
		a.load(8, Asm.R10, new M(Asm.RBP, slotTmp2()));
		a.callR(Asm.R10);
		if (inCold) restoreColdFpr() else clearFprShadow();

		// Restore prevNt, inst, RSP BEFORE checkExc()!
		a.load(8, Asm.RCX, new M(Asm.RSP, extraShadow + 8));  // inst
		a.load(8, Asm.RDX, new M(Asm.RSP, extraShadow + 16)); // prevNt
		a.load(8, Asm.RSP, new M(Asm.RSP, extraShadow + 0));  // oldRsp
		a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_NEWTARGET_PTR * 8));
		a.store(8, new M(Asm.R8, 0), Asm.RDX);
		checkExc();
		checkTag(Asm.RAX, 4); a.jcc(CC.E, done);
		checkTag(Asm.RAX, 5); a.jcc(CC.E, done);
		checkTag(Asm.RAX, 6); a.jcc(CC.E, done);
		a.movRR(8, Asm.RAX, Asm.RCX);
		a.jmp(done);
	}

	function emitCallSlow(ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, isNew:Bool, cic:Ptr) {
		flushPin();
		if (isNew) {
			a.lea(8, argReg(0), new M(R_REGS, rb * 8));
			a.movRI(4, argReg(1), nargs);
			movPtr(argReg(2), cic);
			callHelper(JitA64.H_CALL_NEW);
		} else if (isMethod) {
			loadV(argReg(0), rb);
			loadV(argReg(1), fnReg);
			a.lea(8, argReg(2), new M(R_REGS, argBase * 8));
			a.movRI(4, argReg(3), nargs);
			// Note: H_CALL_METH takes 5 args (self, fn, args, argc, cic) -> use H_CALL_METH with 5th arg on stack!
			// Wait: for simplicity and ABI cleanliness across SysV + Win64, check hCallMethod args!
			// SysV 5th arg = R8; Win64 5th arg = [rsp + 32]!
			if (win) {
				movPtr(Asm.R10, cic);
				a.store(8, new M(Asm.RSP, 32), Asm.R10);
			} else {
				movPtr(Asm.R8, cic);
			}
			callHelper(JitA64.H_CALL_METH);
		} else {
			loadV(argReg(0), fnReg);
			a.lea(8, argReg(1), new M(R_REGS, argBase * 8));
			a.movRI(4, argReg(2), nargs);
			movPtr(argReg(3), cic);
			callHelper(JitA64.H_CALL);
		}
		checkExc();
	}

	// ---- Inline Hot Builtins ----

	function tryEmitBuiltin(bid:Int, ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, cic:Ptr):Bool {
		var expectPid = -(bid + 1);
		inline function guardBuiltin(slow:Int) {
			loadV(Asm.RAX, fnReg);
			checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow);
			untagPtr(Asm.RCX, Asm.RAX);
			a.load(4, Asm.RDX, new M(Asm.RCX, Val.FN_PROTO_ID));
			a.aluRI(Asm.CMP, 4, Asm.RDX, expectPid); a.jcc(CC.NE, slow);
		}

		switch bid {
			case Rt.B_MATH_IMUL if (nargs == 2):
				var slow = a.newLabel(), done = a.newLabel(), aOk = a.newLabel(), bOk = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, argBase); loadV(Asm.RCX, argBase + 1);
				// Arg 0: T_INT or finite double |d| < 2^52 -> exact int64 trunc -> low 32 bits
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, aOk);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, slow);
				a.movRR(8, Asm.R8, Asm.RAX);
				a.shiftI(Asm.SHR, 8, Asm.R8, 52);
				a.aluRI(Asm.AND, 4, Asm.R8, 0x7FF);
				a.aluRI(Asm.CMP, 4, Asm.R8, 1075); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RAX);
				a.cvttsd2si(8, Asm.RAX, Asm.XMM0);
				a.bind(aOk);
				// Arg 1: T_INT or finite double |d| < 2^52 (e.g. 0x9e3779b1!)
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.AE, bOk);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TMIN); a.jcc(CC.AE, slow);
				a.movRR(8, Asm.R8, Asm.RCX);
				a.shiftI(Asm.SHR, 8, Asm.R8, 52);
				a.aluRI(Asm.AND, 4, Asm.R8, 0x7FF);
				a.aluRI(Asm.CMP, 4, Asm.R8, 1075); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RCX);
				a.cvttsd2si(8, Asm.RCX, Asm.XMM0);
				a.bind(bOk);
				a.imulRR(4, Asm.RAX, Asm.RCX);
				boxInt32(Asm.RAX);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_MATH_FLOOR | Rt.B_MATH_CEIL | Rt.B_MATH_TRUNC if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel(), okI = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, argBase);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, done);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RAX);
				var rmode = bid == Rt.B_MATH_FLOOR ? 9 : (bid == Rt.B_MATH_CEIL ? 10 : 11);
				a.roundsd(Asm.XMM0, Asm.XMM0, rmode);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
				a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
				a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, okI);
				a.movqRX(Asm.RDX, Asm.XMM0);
				a.testRR(8, Asm.RDX, Asm.RDX); a.jcc(CC.S, slow); // -0.0
				a.bind(okI);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_MATH_ROUND if (nargs == 1):
				clearFprShadow();
				var slow = a.newLabel(), done = a.newLabel(), noInc = a.newLabel(), okI = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, argBase);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.AE, done);
				a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, slow);
				a.movqXR(Asm.XMM0, Asm.RAX); // xmm0 = x
				a.roundsd(Asm.XMM0 + 1, Asm.XMM0, 9); // xmm1 = t = floor(x)
				a.movsdRR(Asm.XMM0 + 2, Asm.XMM0);
				a.sdRR(0x5C, Asm.XMM0 + 2, Asm.XMM0 + 1); // xmm2 = x - t
				movI64(Asm.RDX, Val.ofDbl(0.5));
				a.movqXR(Asm.XMM0 + 3, Asm.RDX);
				a.ucomisdRR(Asm.XMM0 + 2, Asm.XMM0 + 3);
				a.jcc(CC.P, slow); a.jcc(CC.B, noInc);
				movI64(Asm.RDX, Val.ofDbl(1.0));
				a.movqXR(Asm.XMM0 + 3, Asm.RDX);
				a.sdRR(0x58, Asm.XMM0 + 1, Asm.XMM0 + 3); // xmm1 = t + 1.0
				a.bind(noInc);
				a.cvttsd2si(4, Asm.RCX, Asm.XMM0 + 1);
				a.cvtsi2sd(4, Asm.XMM0 + 2, Asm.RCX);
				a.ucomisdRR(Asm.XMM0 + 1, Asm.XMM0 + 2);
				a.jcc(CC.P, slow); a.jcc(CC.NE, slow);
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, okI);
				a.testRR(8, Asm.RAX, Asm.RAX); a.jcc(CC.S, slow); // x < 0 -> -0.0
				a.bind(okI);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_MATH_SIN | Rt.B_MATH_COS if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel(), isOk = a.newLabel();
				guardBuiltin(slow);
				loadV(argReg(0), argBase);
				a.aluRR(Asm.CMP, 8, argReg(0), R_TINT); a.jcc(CC.AE, isOk);
				a.aluRR(Asm.CMP, 8, argReg(0), R_TMIN); a.jcc(CC.AE, slow);
				a.bind(isOk);
				callHelper(bid == Rt.B_MATH_SIN ? JitA64.H_MATH_SIN : JitA64.H_MATH_COS);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_MATH_SQRT if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				if (isKnownF64(argBase)) {
					var da = getKnownF64Reg(argBase, Asm.XMM0, -1);
					a.sdRR(0x51, Asm.XMM0, da);
					a.movqRX(Asm.RAX, Asm.XMM0);
				} else {
					loadV(Asm.RAX, argBase);
					unboxToXmm(Asm.RAX, Asm.XMM0, slow);
					a.sdRR(0x51, Asm.XMM0, Asm.XMM0);
					a.movqRX(Asm.RAX, Asm.XMM0);
				}
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_MATH_ABS if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				if (isKnownF64(argBase)) {
					var da = getKnownF64Reg(argBase, Asm.XMM0, -1);
					a.movqRX(Asm.RAX, da);
					movI64(Asm.RCX, (~((1 : I64) << 63)));
					a.aluRR(Asm.AND, 8, Asm.RAX, Asm.RCX);
				} else {
					var dblL = a.newLabel();
					loadV(Asm.RAX, argBase);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, dblL);
					a.aluRI(Asm.CMP, 4, Asm.RAX, -2147483647 - 1); a.jcc(CC.E, slow);
					a.movRR(4, Asm.RCX, Asm.RAX);
					a.neg(4, Asm.RCX);
					a.testRR(4, Asm.RAX, Asm.RAX);
					a.cmovRR(CC.S, 4, Asm.RAX, Asm.RCX);
					boxInt32(Asm.RAX);
					a.jmp(done);
					a.bind(dblL);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.AE, slow);
					movI64(Asm.RCX, (~((1 : I64) << 63)));
					a.aluRR(Asm.AND, 8, Asm.RAX, Asm.RCX);
				}
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(slow);
					emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic);
					a.jmp(done);
				});
				return true;

			case Rt.B_STR_CHARCODEAT if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.STR_FLAGS));
				a.testRI(4, Asm.R9, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.STR_LEN)); a.jcc(CC.AE, slow);
				a.movzx8(Asm.RAX, new M(Asm.R8, Val.STR_DATA, Asm.RCX, 1));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_ARR_PUSH if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, rb); loadV(Asm.RDX, argBase);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_FLAGS));
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
				a.load(4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN));
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_CAP)); a.jcc(CC.AE, slow);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
				a.load(8, Asm.R10, new M(Asm.R8, Val.ARR_DATA));
				var notIntA = a.newLabel(), transIntA = a.newLabel();
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, notIntA);
				a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, transIntA);
				a.store(4, new M(Asm.R10, 0, Asm.RCX, 4), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(transIntA);
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, slow);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_CAP));
				a.aluRI(Asm.CMP, 4, Asm.R9, 2); a.jcc(CC.B, slow);
				a.shiftI(Asm.SHR, 4, Asm.R9, 1);
				a.store(4, new M(Asm.R8, Val.ARR_CAP), Asm.R9);
				var trValA = a.newLabel(), trStA = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RDX, R_TMIN); a.jcc(CC.AE, trValA);
				a.storeI(4, new M(Asm.R8, Val.ARR_KIND), Val.ELEM_DBL); a.jmp(trStA);
				a.bind(trValA); a.storeI(4, new M(Asm.R8, Val.ARR_KIND), Val.ELEM_VAL);
				a.bind(trStA);
				a.store(8, new M(Asm.R10, 0), Asm.RDX);
				a.storeI(4, new M(Asm.R8, Val.ARR_LEN), 1);
				a.movRI(4, Asm.RAX, 1);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(notIntA);
				var tryValA = a.newLabel(), doValPush = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.NE, tryValA);
				unboxToXmm(Asm.RDX, Asm.XMM0, slow);
				a.movsdMR(new M(Asm.R10, 0, Asm.RCX, 8), Asm.XMM0);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(tryValA);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.E, doValPush);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY); a.jcc(CC.NE, slow);
				a.bind(doValPush);
				a.store(8, new M(Asm.R10, 0, Asm.RCX, 8), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_ARR_POP if (isMethod && nargs == 0):
				var slow = a.newLabel(), tryDbl = a.newLabel(), tryVal = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, rb);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN));
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, slow);
				a.aluRI(Asm.SUB, 4, Asm.RCX, 1);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
				a.load(8, Asm.R10, new M(Asm.R8, Val.ARR_DATA));
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, tryDbl); // ELEM_INT == 0
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(4, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 4));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(tryDbl);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.NE, tryVal);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 8));
				a.jmp(done);
				a.bind(tryVal);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.NE, slow);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 8));
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_STR_CHARAT if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.STR_FLAGS));
				a.testRI(4, Asm.R9, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.STR_LEN)); a.jcc(CC.AE, slow);
				a.movzx8(Asm.RCX, new M(Asm.R8, Val.STR_DATA, Asm.RCX, 1));
				a.aluRI(Asm.CMP, 4, Asm.RCX, 128); a.jcc(CC.AE, slow);
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_ASCII1 * 8));
				a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
				movI64(Asm.R9, Val.TAG_STR());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.R9);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_ARR_ISARRAY if (nargs == 1):
				var slow = a.newLabel(), notArr = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, argBase);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, notArr);
				movI64(Asm.RAX, Val.TRUE()); a.jmp(done);
				a.bind(notArr);
				movI64(Asm.RAX, Val.FALSE());
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case Rt.B_STR_SUBSTRING if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.NE, slow); // start === 0 -> return str unchanged!
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> { a.bind(slow); emitCallSlow(ra, rb, fnReg, argBase, nargs, isMethod, false, cic); a.jmp(done); });
				return true;

			case _:
				return false;
		}
	}

	// ---- Fused GET_PROP + CALL_METHOD builtin fast path (guards protoEpoch directly!) ----
	function tryEmitFusedBuiltin(bid:Int, picIdx:Int, ra:Int, rb:Int, argBase:Int, nargs:Int, cic:Ptr):Bool {
		var pic = p.propIcs.add(picIdx * Val.PIC_SIZE);
		var curEpoch = Heap.protoEpoch;
		var slow = a.newLabel(), done = a.newLabel();
		inline function guardEpoch() {
			a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_EPOCH_PTR * 8));
			a.load(4, Asm.R9, new M(Asm.R8, 0));
			a.aluRI(Asm.CMP, 4, Asm.R9, curEpoch); a.jcc(CC.NE, slow);
		}
		inline function addFusedCold(tryObjMethod:Bool = false) {
			addCold(() -> {
				a.bind(slow);
				if (tryObjMethod) {
					var propSlow = a.newLabel(), gotProp = a.newLabel(), callSlow = a.newLabel();
					emitDynGetProp(rb, pic, propSlow, gotProp);
					a.bind(propSlow);
					loadV(argReg(0), rb); movPtr(argReg(1), pic);
					callHelper(JitA64.H_GET_PROP); checkExc();
					a.bind(gotProp);
					storeV(rb + 1, Asm.RAX);
					emitPolyCallChecked(rb, rb + 1, argBase, nargs, true, callSlow, done);
					a.bind(callSlow);
					emitCallSlow(ra, rb, rb + 1, argBase, nargs, true, false, cic);
					a.jmp(done);
				} else {
					loadV(argReg(0), rb); movPtr(argReg(1), pic);
					callHelper(JitA64.H_GET_PROP); checkExc();
					storeV(rb + 1, Asm.RAX);
					emitCallSlow(ra, rb, rb + 1, argBase, nargs, true, false, cic);
					a.jmp(done);
				}
			});
		}
		switch bid {
			case Rt.B_ARR_PUSH if (nargs == 1):
				var growSlow = a.newLabel();
				guardEpoch();
				loadV(Asm.RAX, rb); loadV(Asm.RDX, argBase);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_FLAGS));
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
				a.load(4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN));
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.ARR_CAP)); a.jcc(CC.AE, growSlow);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
				a.load(8, Asm.R10, new M(Asm.R8, Val.ARR_DATA));
				var notIntF = a.newLabel(), transIntF = a.newLabel();
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, notIntF);
				a.aluRR(Asm.CMP, 8, Asm.RDX, R_TINT); a.jcc(CC.B, transIntF);
				a.store(4, new M(Asm.R10, 0, Asm.RCX, 4), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(transIntF);
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.NE, growSlow);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_CAP));
				a.aluRI(Asm.CMP, 4, Asm.R9, 2); a.jcc(CC.B, growSlow);
				a.shiftI(Asm.SHR, 4, Asm.R9, 1);
				a.store(4, new M(Asm.R8, Val.ARR_CAP), Asm.R9);
				var trValF = a.newLabel(), trStF = a.newLabel();
				a.aluRR(Asm.CMP, 8, Asm.RDX, R_TMIN); a.jcc(CC.AE, trValF);
				a.storeI(4, new M(Asm.R8, Val.ARR_KIND), Val.ELEM_DBL); a.jmp(trStF);
				a.bind(trValF); a.storeI(4, new M(Asm.R8, Val.ARR_KIND), Val.ELEM_VAL);
				a.bind(trStF);
				a.store(8, new M(Asm.R10, 0), Asm.RDX);
				a.storeI(4, new M(Asm.R8, Val.ARR_LEN), 1);
				a.movRI(4, Asm.RAX, 1);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(notIntF);
				var tryValF = a.newLabel(), doValPF = a.newLabel();
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.NE, tryValF);
				unboxToXmm(Asm.RDX, Asm.XMM0, growSlow);
				a.movsdMR(new M(Asm.R10, 0, Asm.RCX, 8), Asm.XMM0);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(tryValF);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.E, doValPF);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_HOLEY); a.jcc(CC.NE, growSlow);
				a.bind(doValPF);
				a.store(8, new M(Asm.R10, 0, Asm.RCX, 8), Asm.RDX);
				a.aluRI(Asm.ADD, 4, Asm.RCX, 1);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.movRR(4, Asm.RAX, Asm.RCX);
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addCold(() -> {
					a.bind(growSlow);
					// Direct H_ARR_PUSH when normal unpatched Array (epoch+T_ARR+flags==0 already verified!)
					a.load(8, Asm.R9, new M(Asm.R8, Val.ARR_PROPS));
					a.testRR(8, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
					a.load(8, Asm.R9, new M(Asm.R8, Val.ARR_PROTO));
					a.aluRM(Asm.CMP, 8, Asm.R9, new M(R_HELP, JitA64.H_CONST_ARR_PROTO * 8)); a.jcc(CC.NE, slow);
					loadV(argReg(0), rb); loadV(argReg(1), argBase);
					callHelper(JitA64.H_ARR_PUSH);
					a.jmp(done);
				});
				addFusedCold(true);
				return true;

			case Rt.B_ARR_POP if (nargs == 0):
				var tryDbl = a.newLabel(), tryVal = a.newLabel();
				guardEpoch();
				loadV(Asm.RAX, rb);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_FLAGS));
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, slow);
				a.load(4, Asm.RCX, new M(Asm.R8, Val.ARR_LEN));
				a.testRR(4, Asm.RCX, Asm.RCX); a.jcc(CC.E, slow);
				a.aluRI(Asm.SUB, 4, Asm.RCX, 1);
				a.load(4, Asm.R9, new M(Asm.R8, Val.ARR_KIND));
				a.load(8, Asm.R10, new M(Asm.R8, Val.ARR_DATA));
				a.testRR(4, Asm.R9, Asm.R9); a.jcc(CC.NE, tryDbl);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(4, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 4));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.jmp(done);
				a.bind(tryDbl);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_DBL); a.jcc(CC.NE, tryVal);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 8));
				a.jmp(done);
				a.bind(tryVal);
				a.aluRI(Asm.CMP, 4, Asm.R9, Val.ELEM_VAL); a.jcc(CC.NE, slow);
				a.store(4, new M(Asm.R8, Val.ARR_LEN), Asm.RCX);
				a.load(8, Asm.RAX, new M(Asm.R10, 0, Asm.RCX, 8));
				a.bind(done);
				storeV(ra, Asm.RAX);
				addFusedCold(true);
				return true;

			case Rt.B_STR_CHARCODEAT if (nargs == 1):
				guardEpoch();
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.STR_FLAGS));
				a.testRI(4, Asm.R9, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.STR_LEN)); a.jcc(CC.AE, slow);
				a.movzx8(Asm.RAX, new M(Asm.R8, Val.STR_DATA, Asm.RCX, 1));
				a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addFusedCold();
				return true;

			case Rt.B_STR_CHARAT if (nargs == 1):
				guardEpoch();
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.B, slow);
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.STR_FLAGS));
				a.testRI(4, Asm.R9, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
				a.movRR(4, Asm.RCX, Asm.RCX);
				a.aluRM(Asm.CMP, 4, Asm.RCX, new M(Asm.R8, Val.STR_LEN)); a.jcc(CC.AE, slow);
				a.movzx8(Asm.RCX, new M(Asm.R8, Val.STR_DATA, Asm.RCX, 1));
				a.aluRI(Asm.CMP, 4, Asm.RCX, 128); a.jcc(CC.AE, slow);
				a.load(8, Asm.R8, new M(R_HELP, JitA64.H_CONST_ASCII1 * 8));
				a.load(8, Asm.RAX, new M(Asm.R8, 0, Asm.RCX, 8));
				movI64(Asm.R9, Val.TAG_STR());
				a.aluRR(Asm.OR, 8, Asm.RAX, Asm.R9);
				a.bind(done);
				storeV(ra, Asm.RAX);
				addFusedCold();
				return true;

			case Rt.B_ARR_ISARRAY if (nargs == 1):
				var notArr = a.newLabel();
				guardEpoch();
				loadV(Asm.RAX, rb);
				checkTag(Asm.RAX, 6); a.jcc(CC.NE, slow); // T_FN
				untagPtr(Asm.R8, Asm.RAX);
				a.load(4, Asm.R9, new M(Asm.R8, Val.FN_PROTO_ID));
				a.aluRI(Asm.CMP, 4, Asm.R9, -(Rt.B_ARR_CTOR + 1)); a.jcc(CC.NE, slow);
				loadV(Asm.RAX, argBase);
				checkTag(Asm.RAX, 5); a.jcc(CC.NE, notArr);
				movI64(Asm.RAX, Val.TRUE()); a.jmp(done);
				a.bind(notArr);
				movI64(Asm.RAX, Val.FALSE());
				a.bind(done);
				storeV(ra, Asm.RAX);
				addFusedCold();
				return true;

			case Rt.B_STR_SUBSTRING if (nargs == 1):
				guardEpoch();
				loadV(Asm.RAX, rb); loadV(Asm.RCX, argBase);
				checkTag(Asm.RAX, 3); a.jcc(CC.NE, slow);
				a.aluRR(Asm.CMP, 8, Asm.RCX, R_TINT); a.jcc(CC.NE, slow); // start === 0
				a.bind(done);
				storeV(ra, Asm.RAX);
				addFusedCold();
				return true;

			case _:
				return false;
		}
	}

	// ---- Shared IrOpt FastLoop Emitter (x86-64 SysV & Win64) ----
	// GPR pool: rsi, rdi, r8, r9, r10, rcx, rdx (7 regs; scratch: rax, r11)
	// FPR pool: xmm0..xmm13 (SysV, scratch xmm14); xmm0..xmm3 (Win64, scratch xmm4)
	static var FL_GPR:Array<Int> = [Asm.RSI, Asm.RDI, Asm.R8, Asm.R9, Asm.R10, Asm.RCX, Asm.RDX];

	function emitFastLoop(fl:FastLoop, slowHdr:Int) {
		inline function fg(i:Int):Int return FL_GPR[i];
		inline function ff(i:Int):Int return Asm.XMM0 + i;
		var scrFpr = win ? (Asm.XMM0 + 4) : (Asm.XMM0 + 14);
		var bodyL = a.newLabel();
		var bailL = fl.hasInLoopBail ? a.newLabel() : slowHdr;
		var locLabels = [for (_ in 0...fl.numLocalLabels) a.newLabel()];

		inline function emitLoadObjSlot(dst:Int, objR:Int, slot:Int) {
			if (slot < Val.OBJ_INLINE_N) {
				a.load(8, dst, new M(objR, Val.OBJ_INLINE + slot * 8));
			} else {
				a.load(8, Asm.R11, new M(objR, Val.OBJ_OVERFLOW));
				a.load(8, dst, new M(Asm.R11, (slot - Val.OBJ_INLINE_N) * 8));
			}
		}
		inline function emitF64Bin(sseOp:Int, comm:Bool, fd:Int, fa:Int, fb:Int) {
			if (fd == fa) {
				a.sdRR(sseOp, fd, fb);
			} else if (fd == fb && comm) {
				a.sdRR(sseOp, fd, fa);
			} else if (fd == fb) {
				a.movsdRR(scrFpr, fa);
				a.sdRR(sseOp, scrFpr, fb);
				a.movsdRR(fd, scrFpr);
			} else {
				a.movsdRR(fd, fa);
				a.sdRR(sseOp, fd, fb);
			}
		}
		inline function emitI32Bin(aluOp:Int, comm:Bool, gd:Int, ga:Int, gb:Int) {
			if (gd == ga) {
				a.aluRR(aluOp, 4, gd, gb);
			} else if (gd == gb && comm) {
				a.aluRR(aluOp, 4, gd, ga);
			} else if (gd == gb) {
				a.movRR(4, Asm.RAX, ga);
				a.aluRR(aluOp, 4, Asm.RAX, gb);
				a.movRR(4, gd, Asm.RAX);
			} else {
				a.movRR(4, gd, ga);
				a.aluRR(aluOp, 4, gd, gb);
			}
		}
		inline function emitFastOp(ins:FastIns, failL:Int) {
			switch ins.op {
				case FastOp.UNBOX_I32:
					loadV(Asm.RAX, ins.b);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);

				case FastOp.UNBOX_F64:
					loadV(Asm.RAX, ins.b);
					unboxToXmm(Asm.RAX, ff(ins.a), failL);

				case FastOp.LOAD_I32_K:
					a.movRI(4, fg(ins.a), ins.c);

				case FastOp.LOAD_F64_K:
					var kv = Mem.getI64(p.consts, ins.c * 8);
					var bits = Val.isInt(kv) ? Mem.f64Bits((Val.asInt(kv) : Float)) : kv;
					movI64(Asm.RAX, bits);
					a.movqXR(ff(ins.a), Asm.RAX);

				case FastOp.GUARD_LEN_I32:
					loadV(Asm.RAX, ins.b);
					checkTag(Asm.RAX, 5); a.jcc(CC.NE, failL);
					untagPtr(Asm.RAX, Asm.RAX);
					a.load(4, fg(ins.a), new M(Asm.RAX, Val.ARR_LEN));

				case FastOp.PRE_CMP_SKIP:
					var ivR = fg(ins.a), limR = fg(ins.b), ck = ins.c;
					if (ck == 1) {
						a.aluRI(Asm.CMP, 4, limR, 2147483647); a.jcc(CC.E, failL);
					} else if (ck == 3) {
						a.aluRI(Asm.CMP, 4, limR, -2147483647 - 1); a.jcc(CC.E, failL);
					}
					a.aluRR(Asm.CMP, 4, ivR, limR);
					var skipCC:CC = switch ck {
						case 0: CC.GE;
						case 1: CC.G;
						case 2: CC.LE;
						case _: CC.L;
					};
					a.jcc(skipCC, pcLabels[fl.exitPc]);

				case FastOp.GUARD_ARR:
					var arrV = ins.c & 0xFFFF;
					var mk = ins.c >>> 16;
					loadV(Asm.RAX, arrV);
					checkTag(Asm.RAX, 5); a.jcc(CC.NE, failL);
					untagPtr(Asm.RAX, Asm.RAX);
					a.load(4, Asm.R11, new M(Asm.RAX, Val.ARR_KIND));
					a.aluRI(Asm.CMP, 4, Asm.R11, mk); a.jcc(CC.NE, failL);
					a.load(8, fg(ins.a), new M(Asm.RAX, Val.ARR_DATA));
					if (ins.b >= 0) a.load(4, fg(ins.b), new M(Asm.RAX, Val.ARR_LEN));

				case FastOp.GUARD_ARR_FROM_PTR:
					var lg = (ins.b & 0xFF) - 1;
					var parentArrV = ins.b >>> 8;
					var pParentR = fg(ins.c & 0xFF);
					var idxR = fg((ins.c >>> 8) & 0xFF);
					var mk = ins.c >>> 16;
					loadV(Asm.RAX, parentArrV);
					untagPtr(Asm.RAX, Asm.RAX);
					a.aluRM(Asm.CMP, 4, idxR, new M(Asm.RAX, Val.ARR_LEN)); a.jcc(CC.AE, failL);
					a.movRR(4, Asm.RAX, idxR); // zero-extend u32 -> u64
					a.load(8, Asm.RAX, new M(pParentR, 0, Asm.RAX, 8));
					checkTag(Asm.RAX, 5); a.jcc(CC.NE, failL);
					untagPtr(Asm.RAX, Asm.RAX);
					a.load(4, Asm.R11, new M(Asm.RAX, Val.ARR_KIND));
					a.aluRI(Asm.CMP, 4, Asm.R11, mk); a.jcc(CC.NE, failL);
					a.load(8, fg(ins.a), new M(Asm.RAX, Val.ARR_DATA));
					if (lg >= 0) a.load(4, fg(lg), new M(Asm.RAX, Val.ARR_LEN));

				case FastOp.GUARD_RANGE:
					var ivR = fg(ins.a & 0xFF);
					var limR = fg((ins.a >>> 8) & 0xFF);
					var incl = (ins.a >>> 16) & 1;
					var baseG = ins.b;
					var arrV = ins.c;
					a.testRR(4, ivR, ivR); a.jcc(CC.S, failL);
					a.movsxdR(Asm.R11, limR);
					if (incl != 0) a.aluRI(Asm.ADD, 8, Asm.R11, 1);
					if (baseG >= 0) {
						var bR = fg(baseG);
						a.testRR(4, bR, bR); a.jcc(CC.S, failL);
						a.movsxdR(Asm.RAX, bR);
						a.aluRR(Asm.ADD, 8, Asm.R11, Asm.RAX);
					}
					if (arrV < 0) {
						a.movRR(4, Asm.RAX, fg(-(arrV + 1))); // zero-extended u32->u64
					} else {
						loadV(Asm.RAX, arrV);
						untagPtr(Asm.RAX, Asm.RAX);
						a.load(4, Asm.RAX, new M(Asm.RAX, Val.ARR_LEN)); // zero-extended u32->u64
					}
					a.aluRR(Asm.CMP, 8, Asm.R11, Asm.RAX); a.jcc(CC.A, failL);

				case FastOp.PTR_ADD_I32:
					var offR = fg(ins.c & 0xFF);
					var sh = ins.c >>> 8;
					a.movsxdR(Asm.RAX, offR);
					if (sh > 0) a.shiftI(Asm.SHL, 8, Asm.RAX, sh);
					a.lea(8, fg(ins.a), new M(fg(ins.b), 0, Asm.RAX, 1));

				case FastOp.GUARD_OBJ_SHAPE:
					loadV(Asm.RAX, ins.b);
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, failL);
					untagPtr(fg(ins.a), Asm.RAX);
					a.load(4, Asm.R11, new M(fg(ins.a), Val.OBJ_SHAPE_ID));
					a.aluRI(Asm.CMP, 4, Asm.R11, ins.c); a.jcc(CC.NE, failL);

				case FastOp.GUARD_BUILTIN:
					var gslot = ins.a;
					var picIdx = ins.b;
					var expectPid = ins.c;
					var ic = p.propIcs.add(picIdx * Val.PIC_SIZE);
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					a.load(8, Asm.RAX, new M(Asm.RBP, slotGlob()));
					a.load(8, Asm.RAX, new M(Asm.RAX, gslot * 8));
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, failL);
					untagPtr(Asm.RAX, Asm.RAX);
					a.load(4, Asm.R11, new M(Asm.RAX, Val.OBJ_SHAPE_ID));
					a.aluRI(Asm.CMP, 4, Asm.R11, sid); a.jcc(CC.NE, failL);
					emitLoadObjSlot(Asm.RAX, Asm.RAX, sl);
					checkTag(Asm.RAX, 6); a.jcc(CC.NE, failL);
					untagPtr(Asm.RAX, Asm.RAX);
					a.load(4, Asm.R11, new M(Asm.RAX, Val.FN_PROTO_ID));
					a.aluRI(Asm.CMP, 4, Asm.R11, expectPid); a.jcc(CC.NE, failL);

				case FastOp.F64_ADD: emitF64Bin(0x58, true, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_SUB: emitF64Bin(0x5C, false, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_MUL: emitF64Bin(0x59, true, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_DIV: emitF64Bin(0x5E, false, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_SQRT: a.sdRR(0x51, ff(ins.a), ff(ins.b));
				case FastOp.F64_ABS:
					movI64(Asm.RAX, (~((1 : I64) << 63)));
					a.movqXR(scrFpr, Asm.RAX);
					if (ins.a != ins.b) a.movsdRR(ff(ins.a), ff(ins.b));
					a.andpd(ff(ins.a), scrFpr);
				case FastOp.F64_NEG:
					movI64(Asm.RAX, ((1 : I64) << 63));
					a.movqXR(scrFpr, Asm.RAX);
					if (ins.a != ins.b) a.movsdRR(ff(ins.a), ff(ins.b));
					a.xorpd(ff(ins.a), scrFpr);
				case FastOp.F64_MOV:  a.movsdRR(ff(ins.a), ff(ins.b));
				case FastOp.I32_TO_F64: a.cvtsi2sd(4, ff(ins.a), fg(ins.b));

				case FastOp.I32_ADD: emitI32Bin(Asm.ADD, true, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_ADD_OVF:
					a.movRR(4, Asm.RAX, fg(ins.b));
					a.aluRR(Asm.ADD, 4, Asm.RAX, fg(ins.c));
					a.jcc(CC.O, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);
				case FastOp.I32_SUB: emitI32Bin(Asm.SUB, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_SUB_OVF:
					a.movRR(4, Asm.RAX, fg(ins.b));
					a.aluRR(Asm.SUB, 4, Asm.RAX, fg(ins.c));
					a.jcc(CC.O, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);
				case FastOp.I32_MUL:
					var gd = fg(ins.a), ga = fg(ins.b), gb = fg(ins.c);
					if (gd == ga) a.imulRR(4, gd, gb)
					else if (gd == gb) a.imulRR(4, gd, ga)
					else { a.movRR(4, gd, ga); a.imulRR(4, gd, gb); }
				case FastOp.I32_MUL_OVF:
					a.movRR(4, Asm.RAX, fg(ins.b));
					a.imulRR(4, Asm.RAX, fg(ins.c));
					a.jcc(CC.O, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);
				case FastOp.I32_ADDI:
					a.movRR(4, Asm.RAX, fg(ins.b));
					a.aluRI(Asm.ADD, 4, Asm.RAX, ins.c);
					a.jcc(CC.O, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);
				case FastOp.I32_BAND: emitI32Bin(Asm.AND, true, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_BOR:  emitI32Bin(Asm.OR, true, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_BXOR: emitI32Bin(Asm.XOR, true, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_SHL | FastOp.I32_SAR:
					var sOp = ins.op == FastOp.I32_SHL ? Asm.SHL : Asm.SAR;
					a.movRR(8, Asm.R11, Asm.RCX);
					a.movRR(4, Asm.RAX, fg(ins.b));
					if (fg(ins.c) != Asm.RCX) a.movRR(4, Asm.RCX, fg(ins.c));
					a.shiftCl(sOp, 4, Asm.RAX);
					a.movRR(8, Asm.RCX, Asm.R11);
					a.movRR(4, fg(ins.a), Asm.RAX);
				case FastOp.I32_MOV:  a.movRR(4, fg(ins.a), fg(ins.b));
				case FastOp.I32_MOD_POS:
					var gd = fg(ins.a), ga = fg(ins.b), gb = fg(ins.c);
					a.testRR(4, ga, ga); a.jcc(CC.S, failL);
					a.testRR(4, gb, gb); a.jcc(CC.LE, failL);
					a.movRR(8, Asm.R11, Asm.RDX);
					a.movRR(4, Asm.RAX, ga);
					a.signExtendAx(4);
					a.idiv(4, gb == Asm.RDX ? Asm.R11 : gb);
					a.movRR(4, Asm.RAX, Asm.RDX);
					a.movRR(8, Asm.RDX, Asm.R11);
					a.movRR(4, gd, Asm.RAX);

				case FastOp.GUARD_IDX:
					a.aluRR(Asm.CMP, 4, fg(ins.a), fg(ins.b));
					a.jcc(CC.AE, failL);

				case FastOp.ARR_LOAD_F64:
					var idxR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_HOLEY) {
						a.load(8, Asm.RAX, new M(fg(ins.b), 0, idxR, 8));
						unboxToXmm(Asm.RAX, ff(ins.a), failL);
					} else {
						a.movsdRM(ff(ins.a), new M(fg(ins.b), 0, idxR, 8));
					}

				case FastOp.ARR_STORE_F64:
					var faR = ff(ins.c & 0xFF);
					a.movsdMR(new M(fg(ins.a), 0, fg(ins.b), 8), faR);

				case FastOp.ARR_LOAD_I32:
					var idxR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_U8) {
						a.movzx8(fg(ins.a), new M(fg(ins.b), 0, idxR, 1));
					} else if (mk == Val.ELEM_HOLEY) {
						a.load(8, Asm.RAX, new M(fg(ins.b), 0, idxR, 8));
						a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, failL);
						a.movRR(4, fg(ins.a), Asm.RAX);
					} else {
						a.load(4, fg(ins.a), new M(fg(ins.b), 0, idxR, 4));
					}

				case FastOp.ARR_STORE_I32:
					var gaR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_U8) {
						a.store(1, new M(fg(ins.a), 0, fg(ins.b), 1), gaR);
					} else if (mk == Val.ELEM_HOLEY) {
						a.movRR(4, Asm.RAX, gaR);
						a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
						a.store(8, new M(fg(ins.a), 0, fg(ins.b), 8), Asm.RAX);
					} else {
						a.store(4, new M(fg(ins.a), 0, fg(ins.b), 4), gaR);
					}

				case FastOp.ARR_LOAD_OBJ:
					var idxR = fg(ins.c & 0xFF);
					var sid = ins.c >>> 8;
					a.load(8, Asm.RAX, new M(fg(ins.b), 0, idxR, 8));
					checkTag(Asm.RAX, 4); a.jcc(CC.NE, failL);
					untagPtr(fg(ins.a), Asm.RAX);
					a.load(4, Asm.R11, new M(fg(ins.a), Val.OBJ_SHAPE_ID));
					a.aluRI(Asm.CMP, 4, Asm.R11, sid); a.jcc(CC.NE, failL);

				case FastOp.GUARD_PTR_NE:
					a.aluRR(Asm.CMP, 8, fg(ins.a), fg(ins.b));
					a.jcc(CC.E, failL);

				case FastOp.GUARD_OBJ_NUM:
					emitLoadObjSlot(Asm.RAX, fg(ins.a), ins.c);
					var okN = a.newLabel();
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.B, okN);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, failL);
					a.bind(okN);

				case FastOp.OBJ_LOAD_F64:
					emitLoadObjSlot(Asm.RAX, fg(ins.b), ins.c);
					unboxToXmm(Asm.RAX, ff(ins.a), failL);

				case FastOp.OBJ_LOAD_F64_UC:
					emitLoadObjSlot(Asm.RAX, fg(ins.b), ins.c);
					var isD = a.newLabel(), ok = a.newLabel();
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TMIN); a.jcc(CC.B, isD);
					a.cvtsi2sd(4, ff(ins.a), Asm.RAX);
					a.jmp(ok);
					a.bind(isD);
					a.movqXR(ff(ins.a), Asm.RAX);
					a.bind(ok);

				case FastOp.OBJ_LOAD_I32:
					emitLoadObjSlot(Asm.RAX, fg(ins.b), ins.c);
					a.aluRR(Asm.CMP, 8, Asm.RAX, R_TINT); a.jcc(CC.B, failL);
					a.movRR(4, fg(ins.a), Asm.RAX);

				case FastOp.OBJ_STORE_F64:
					if (ins.b < Val.OBJ_INLINE_N) {
						a.movsdMR(new M(fg(ins.a), Val.OBJ_INLINE + ins.b * 8), ff(ins.c));
					} else {
						a.load(8, Asm.R11, new M(fg(ins.a), Val.OBJ_OVERFLOW));
						a.movsdMR(new M(Asm.R11, (ins.b - Val.OBJ_INLINE_N) * 8), ff(ins.c));
					}

				case FastOp.LOCAL_LABEL:
					a.bind(locLabels[ins.a]);

				case FastOp.F64_CMP_JMP:
					var lbl = locLabels[ins.c & 0xFFFF];
					var ck = ins.c >>> 16;
					a.ucomisdRR(ff(ins.a), ff(ins.b));
					if (ck < 4) {
						var skip = a.newLabel();
						a.jcc(CC.P, skip);
						var cc:CC = switch ck { case 0: CC.B; case 1: CC.BE; case 2: CC.A; case _: CC.AE; };
						a.jcc(cc, lbl);
						a.bind(skip);
					} else {
						a.jcc(CC.P, lbl);
						var cc:CC = switch ck { case 4: CC.AE; case 5: CC.A; case 6: CC.BE; case _: CC.B; };
						a.jcc(cc, lbl);
					}

				case FastOp.I32_CMP_JMP:
					var lbl = locLabels[ins.c & 0xFFFF];
					var ck = ins.c >>> 16;
					a.aluRR(Asm.CMP, 4, fg(ins.a), fg(ins.b));
					var cc:CC = switch ck {
						case 0: CC.L;
						case 1: CC.LE;
						case 2: CC.G;
						case 3: CC.GE;
						case 4: CC.E;
						case _: CC.NE;
					};
					a.jcc(cc, lbl);

				case _:
			}
		}

		// 1. Preheader guards (any failure -> slowHdr)
		for (ins in fl.preOps) emitFastOp(ins, slowHdr);

		// 2. Tight unboxed fast loop body
		a.bind(bodyL);
		for (ins in fl.bodyOps) emitFastOp(ins, bailL);

		// 3. Induction step + backedge compare
		var ivR = fg(fl.ivGpr);
		var limR = fg(fl.limGpr);
		a.aluRI(Asm.ADD, 4, ivR, fl.ivStep);
		a.aluRR(Asm.CMP, 4, ivR, limR);
		var backCC:CC = switch fl.cmpKind {
			case 0: CC.L;
			case 1: CC.LE;
			case 2: CC.G;
			case _: CC.GE;
		};
		a.jcc(backCC, bodyL);

		// 4. Normal exit: re-box live modified JS vregs and jump to exitPc!
		inline function emitWriteBack(writes:Array<LiveOut>) {
			for (w in writes) {
				if (w.isF64) {
					var fR = ff(w.reg);
					var isNan = a.newLabel(), doneW = a.newLabel();
					a.ucomisdRR(fR, fR); a.jcc(CC.P, isNan);
					a.movqRX(Asm.RAX, fR); a.jmp(doneW);
					a.bind(isNan); movI64(Asm.RAX, Val.CANON_NAN());
					a.bind(doneW);
					storeV(w.jsVreg, Asm.RAX);
				} else {
					a.movRR(4, Asm.RAX, fg(w.reg));
					a.aluRR(Asm.OR, 8, Asm.RAX, R_TINT);
					storeV(w.jsVreg, Asm.RAX);
				}
			}
		}
		emitWriteBack(fl.exitWrites);
		a.jmp(pcLabels[fl.exitPc]);

		// 5. Cold in-loop bailout stub (re-box pre-step live vars & resume at slowHdr!)
		if (fl.hasInLoopBail) {
			addCold(() -> {
				a.bind(bailL);
				emitWriteBack(fl.bailWrites);
				a.jmp(slowHdr);
			});
		}
	}
}
