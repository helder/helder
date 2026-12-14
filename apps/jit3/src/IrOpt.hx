import Ir;
import Rt;
import Val;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Typed micro-IR opcodes for versioned unboxed inner loops (shared by JitA64 & JitX64).
// All register indices are virtual indices inside the loop's register pools:
//   - GPR pool (0..6): holds both PTR (raw data*/Obj*) and I32 (unboxed int32)
//   - FPR pool (0..13): holds unboxed IEEE-754 F64 doubles
class FastOp {
	// Preheader guards & setup (failure -> slowHdr)
	public static inline var UNBOX_I32       = 1;  // a=gprDst, b=jsVreg
	public static inline var UNBOX_F64       = 2;  // a=fprDst, b=jsVreg
	public static inline var LOAD_I32_K      = 3;  // a=gprDst, c=imm32
	public static inline var LOAD_F64_K      = 4;  // a=fprDst, c=constIdx
	public static inline var GUARD_ARR       = 5;  // a=gprData, b=gprLen(-1=none), c=(jsArrVreg | (elemKind << 16))
	public static inline var GUARD_ARR_FROM_PTR = 6; // a=gprData, b=gprLen(-1=none), c=(parentGprData | (idxGpr << 8) | (elemKind << 16))
	public static inline var GUARD_RANGE     = 7;  // a=gprStart, b=gprEnd, c=(gprLen | ((gprBase+1) << 8) | (inclusive << 16))
	public static inline var PTR_ADD_I32     = 8;  // a=gprDst, b=gprSrc, c=(gprOff | (shift << 8))
	public static inline var GUARD_OBJ_SHAPE = 9;  // a=gprObj, b=jsObjVreg, c=shapeId
	public static inline var GUARD_BUILTIN   = 10; // a=jsFnVreg, c=expectPid (negative)
	public static inline var GUARD_LEN_I32   = 11; // a=gprDst, b=jsArrVreg (checks T_ARR, loads ARR_LEN)
	public static inline var PRE_CMP_SKIP    = 12; // a=gprLhs, b=gprRhs, c=cmpKind (0:lt,1:le,2:gt,3:ge -> skip fast loop if FALSE -> exitPc)

	// Body operations (in-loop guards jump to bailLabel BEFORE any side effect!)
	public static inline var F64_ADD         = 20; // a=fd, b=fa, c=fb
	public static inline var F64_SUB         = 21;
	public static inline var F64_MUL         = 22;
	public static inline var F64_DIV         = 23;
	public static inline var F64_SQRT        = 24; // a=fd, b=fa
	public static inline var F64_ABS         = 25; // a=fd, b=fa
	public static inline var F64_NEG         = 26; // a=fd, b=fa
	public static inline var F64_MOV         = 27; // a=fd, b=fa
	public static inline var I32_TO_F64      = 28; // a=fd, b=gprI32

	public static inline var I32_ADD         = 30; // a=gd, b=ga, c=gb (wrapping/safe)
	public static inline var I32_ADD_OVF     = 31; // a=gd, b=ga, c=gb (overflow -> bail)
	public static inline var I32_SUB         = 32;
	public static inline var I32_SUB_OVF     = 33;
	public static inline var I32_MUL         = 34; // wrapping imul32
	public static inline var I32_MUL_OVF     = 35; // overflow -> bail
	public static inline var I32_ADDI        = 36; // a=gd, b=ga, c=imm32
	public static inline var I32_BAND        = 37;
	public static inline var I32_BOR         = 38;
	public static inline var I32_BXOR        = 39;
	public static inline var I32_SHL         = 40;
	public static inline var I32_SAR         = 41;
	public static inline var I32_MOV         = 42; // a=gd, b=ga
	public static inline var I32_MOD_POS     = 43; // a=gd, b=ga, c=gb (if ga<0 || gb<=0 -> bail; gd = ga % gb)

	public static inline var GUARD_IDX       = 50; // a=gprIdx, b=gprLen (unsigned >= -> bail)
	public static inline var ARR_LOAD_F64    = 51; // a=fd, b=gprData, c=(gprIdx | (elemKind << 8))
	public static inline var ARR_STORE_F64   = 52; // a=gprData, b=gprIdx, c=(fa | (elemKind << 8))
	public static inline var ARR_LOAD_I32    = 53; // a=gd, b=gprData, c=(gprIdx | (elemKind << 8))
	public static inline var ARR_STORE_I32   = 54; // a=gprData, b=gprIdx, c=(ga | (elemKind << 8))
	public static inline var ARR_LOAD_OBJ    = 55; // a=gprObjDst, b=gprData, c=(gprIdx | (shapeId << 8)) (bail if !T_OBJ or shape!=shapeId)
	public static inline var GUARD_PTR_NE    = 56; // a=gprA, b=gprB (if equal -> bail)

	public static inline var OBJ_LOAD_F64    = 60; // a=fd, b=gprObj, c=slot (inline <4 or overflow >=4; !isNum -> bail/slowHdr)
	public static inline var OBJ_STORE_F64   = 61; // a=gprObj, b=slot, c=fa
	public static inline var OBJ_LOAD_I32    = 62; // a=gd, b=gprObj, c=slot (!isInt -> bail/slowHdr)
	public static inline var GUARD_OBJ_NUM   = 63; // a=gprObj, c=slot (!isNum -> bail)
	public static inline var OBJ_LOAD_F64_UC = 64; // a=fd, b=gprObj, c=slot (already guarded isNum -> unbox without bail!)

	// Simple forward branches inside loop body
	public static inline var LOCAL_LABEL     = 70; // a=labelId
	public static inline var F64_CMP_JMP     = 71; // a=fa, b=fb, c=(labelId | (cmpKind << 16)) (cmpKind: 0=lt,1=le,2=gt,3=ge,4=nlt,5=nle,6=ngt,7=nge)
	public static inline var I32_CMP_JMP     = 72; // a=ga, b=gb, c=(labelId | (cmpKind << 16)) (0=lt,1=le,2=gt,3=ge,4=eq,5=ne)
}

class FastIns {
	public var op:Int;
	public var a:Int;
	public var b:Int;
	public var c:Int;
	public function new(op:Int, a:Int, b:Int, c:Int) {
		this.op = op; this.a = a; this.b = b; this.c = c;
	}
}

class LiveOut {
	public var jsVreg:Int;
	public var reg:Int; // gpr or fpr index
	public var isF64:Bool;
	public function new(jsVreg:Int, reg:Int, isF64:Bool) {
		this.jsVreg = jsVreg; this.reg = reg; this.isF64 = isF64;
	}
}

class FastLoop {
	public var hdrPc:Int;
	public var backPc:Int;
	public var exitPc:Int;
	public var preOps:Array<FastIns> = [];
	public var bodyOps:Array<FastIns> = [];
	// Loop backedge test: ivGpr <cmpKind> limGpr -> jump to bodyStart
	// cmpKind: 0=LT, 1=LE, 2=GT, 3=GE
	public var ivGpr:Int;
	public var limGpr:Int;
	public var ivStep:Int; // +1 or -1 (or small const)
	public var cmpKind:Int;
	public var numLocalLabels:Int = 0;
	public var gprCount:Int = 0;
	public var fprCount:Int = 0;
	// Live modified JS vregs to re-box on normal exit (after final step) & on bailout (before current iter's step/writes)
	public var exitWrites:Array<LiveOut> = [];
	public var bailWrites:Array<LiveOut> = [];
	public var hasInLoopBail:Bool = false;

	public function new(hdrPc:Int, backPc:Int, exitPc:Int) {
		this.hdrPc = hdrPc; this.backPc = backPc; this.exitPc = exitPc;
	}
}

// Shared Tier-2 IR Optimizer: discovers hot innermost numeric/array/object-field loops
// and produces versioned unboxed FastLoop IR consumed identically by JitA64 & JitX64.
@:hxmc.unsafe(gc)
class IrOpt {
	public static var trace:Bool = false;

	// Max register pools matching BOTH ARM64 (x1..x7, d0..d7+d16..d21) & x86-64 (rsi,rdi,r8,r9,r10,rcx,rdx; xmm0..xmm13)
	static inline var MAX_GPR = 7;
	static inline var MAX_FPR = 14;

	static inline var TY_NONE = 0;
	static inline var TY_I32  = 1;
	static inline var TY_F64  = 2;
	static inline var TY_ARR  = 3;
	static inline var TY_OBJ  = 4;

	public static function analyze(p:Proto, maxFpr:Int = MAX_FPR):Map<Int, FastLoop> {
		var res = new Map<Int, FastLoop>();
		var n = p.insLen;
		if (n < 4) return res;
		var ins = p.ins;

		// 1. Find all backedges (hdr <= back) and mark jump targets
		var loops:Array<{hdr:Int, back:Int}> = [];
		var jumpTargets:Array<Array<Int>> = [for (_ in 0...(n + 1)) []]; // target -> list of source pcs
		for (pc in 0...n) {
			var w0 = Mem.getI32(ins, pc * 8);
			var op = w0 & 0xFF;
			var c = Mem.getI32(ins, pc * 8 + 4);
			if (IrOp.isJumpOp(op)) {
				if (c >= 0 && c <= n) jumpTargets[c].push(pc);
				if (op == IrOp.JMP && c >= 0 && c < pc) {
					loops.push({hdr: c, back: pc});
				}
			} else if (op == IrOp.SWITCH_INT) {
				var tbl = p.switches[c];
				if (tbl.defaultPc >= 0 && tbl.defaultPc <= n) jumpTargets[tbl.defaultPc].push(pc);
				for (t in tbl.targets) if (t >= 0 && t <= n) jumpTargets[t].push(pc);
			}
		}
		if (loops.length == 0) return res;

		// 2. Try to build a FastLoop for each innermost natural loop
		for (lp in loops) {
			var hdr = lp.hdr, back = lp.back;
			// Must be innermost: no other loop strictly contained inside [hdr..back]
			var isInner = true;
			for (other in loops) {
				if (other == lp) continue;
				if (other.hdr >= hdr && other.back <= back) { isInner = false; break; }
			}
			if (!isInner) continue;
			// Single entry: no jump from outside [hdr..back] may target strictly inside (hdr..back]
			var singleEntry = true;
			for (pc in (hdr + 1)...(back + 1)) {
				for (src in jumpTargets[pc]) {
					if (src < hdr || src > back) { singleEntry = false; break; }
				}
				if (!singleEntry) break;
			}
			if (!singleEntry) continue;
			// No duplicate headers
			if (res.exists(hdr)) continue;

			var fl = tryBuildLoop(p, hdr, back, maxFpr < MAX_FPR ? maxFpr : MAX_FPR);
			if (fl != null) {
				res.set(hdr, fl);
				if (trace) {
					Sys.stderr().writeString('[iropt] ${p.name}#${p.id} loop ${hdr}..${back}->${fl.exitPc} pre=${fl.preOps.length} body=${fl.bodyOps.length} gpr=${fl.gprCount} fpr=${fl.fprCount} bail=${fl.hasInLoopBail}\n');
				}
			}
		}
		return res;
	}

	static function tryBuildLoop(p:Proto, hdr:Int, back:Int, maxFpr:Int):Null<FastLoop> {
		var ins = p.ins;
		var n = p.insLen;
		inline function opAt(pc:Int):Int return Mem.getI32(ins, pc * 8) & 0xFF;
		inline function raAt(pc:Int):Int return (Mem.getI32(ins, pc * 8) >>> 8) & 0xFFF;
		inline function rbAt(pc:Int):Int return (Mem.getI32(ins, pc * 8) >>> 20) & 0xFFF;
		inline function cAt(pc:Int):Int return Mem.getI32(ins, pc * 8 + 4);
		function rej(why:String):Null<FastLoop> {
			if (trace) {
				Sys.stderr().writeString('[iropt-rej] ${p.name}#${p.id} ${hdr}..${back}: ${why}\n');
			}
			return null;
		}

		// A. Identify header exit comparison within first 6 ops from hdr
		var cmpPc = -1;
		var hdrSetupPcs:Array<Int> = [];
		var scanLim = hdr + 7 < back ? hdr + 7 : back;
		var scan = hdr;
		while (scan < scanLim) {
			var op = opAt(scan);
			if (op == IrOp.NOP || op == IrOp.LOOP) { scan++; continue; }
			if (op == IrOp.GET_PROP || op == IrOp.GET_LEN || op == IrOp.MOV || op == IrOp.MUL || op == IrOp.ADD || op == IrOp.SUB || op == IrOp.LOAD_INT) {
				hdrSetupPcs.push(scan);
				scan++;
				continue;
			}
			if (op == IrOp.NLT_JMP || op == IrOp.NLTE_JMP || op == IrOp.NGT_JMP || op == IrOp.NGTE_JMP
				|| op == IrOp.NLT_K_JMP || op == IrOp.NLTE_K_JMP || op == IrOp.NGT_K_JMP || op == IrOp.NGTE_K_JMP) {
				cmpPc = scan;
			}
			break;
		}
		if (cmpPc < 0) return rej("hdr_cmp");

		var exitPc = cAt(cmpPc);
		if (exitPc <= back || exitPc > n) return rej("U" + 2);

		var cmpOp = opAt(cmpPc);
		var ivVreg = raAt(cmpPc);
		var limIsK = cmpOp >= IrOp.NLT_K_JMP;
		var limRb = rbAt(cmpPc);
		var cmpKind = if (limIsK) cmpOp - IrOp.NLT_K_JMP else cmpOp - IrOp.NLT_JMP; // 0:LT, 1:LE, 2:GT, 3:GE
		var limKInt = 0;
		if (limIsK) {
			var kv = Mem.getI64(p.consts, limRb * 8);
			if (!Val.isInt(kv)) return rej("U" + 3);
			limKInt = Val.asInt(kv);
		}
		// Unwrap `MOV tmp, realIv` in hdrSetupPcs (e.g. `for (var j = 0; j < o.cols; j++)`)
		var hdrSetupUsed:Array<Int> = [];
		for (spc in hdrSetupPcs) {
			var sop = opAt(spc), sra = raAt(spc), srb = rbAt(spc);
			if (sop == IrOp.MOV && sra == ivVreg) {
				ivVreg = srb;
			} else if (!limIsK && sop == IrOp.MOV && sra == limRb) {
				limRb = srb;
			} else {
				hdrSetupUsed.push(spc);
			}
		}
		hdrSetupPcs = hdrSetupUsed;

		// B. Compute written vregs, written property names, and verify loop structure
		var numRegs = p.numRegs;
		var written = [for (_ in 0...numRegs) false];
		var writeCount = [for (_ in 0...numRegs) 0];
		var writtenPropNames = new Map<Int, Bool>(); // Ptr hash -> true
		var writtenPropPtrs:Array<Ptr> = [];
		var ivStepPc = -1;
		var ivStep = 0;
		var hasInternalBranch = false;

		var bodyStart = cmpPc + 1;
		for (pc in bodyStart...back) {
			var op = opAt(pc);
			var ra = raAt(pc), rb = rbAt(pc), c = cAt(pc);
			// Reject any jump targeting backwards or outside body (except forward-only branch within body)
			if (op >= IrOp.JMP && op <= IrOp.NGTE_K_JMP) {
				if (c <= pc || c > back) return rej("U" + 4);
				if (op == IrOp.JMP || op == IrOp.JMP_T || op == IrOp.JMP_F) return rej("U" + 5);
				hasInternalBranch = true;
				continue;
			}
			if (op == IrOp.SWITCH_INT) return rej("U" + 6);

			// Record writes
			var dst = opWriteDst(op, ra, rb);
			if (dst >= 0 && dst < numRegs) {
				written[dst] = true;
				writeCount[dst]++;
				if (dst == ivVreg) {
					if (op == IrOp.INC && ra == ivVreg) { ivStepPc = pc; ivStep = 1; }
					else if (op == IrOp.DEC && ra == ivVreg) { ivStepPc = pc; ivStep = -1; }
					else if (op == IrOp.POST_INC && rb == ivVreg) { ivStepPc = pc; ivStep = 1; }
					else if (op == IrOp.POST_DEC && rb == ivVreg) { ivStepPc = pc; ivStep = -1; }
					else if (op == IrOp.ADD_INT && ra == ivVreg && rb == ivVreg && c != 0) { ivStepPc = pc; ivStep = c; }
					else return rej("R7 op=" + op + " pc=" + pc + " ra=" + ra + " rb=" + rb + " c=" + c);
				}
			}
			// POST_INC / POST_DEC also writes ra (temp result)
			if ((op == IrOp.POST_INC || op == IrOp.POST_DEC) && ra < numRegs) {
				written[ra] = true;
				writeCount[ra]++;
			}
			if (op == IrOp.SET_PROP || op == IrOp.DEF_PROP) {
				var ic = p.propIcs.add(c * Val.PIC_SIZE);
				writtenPropPtrs.push(Mem.getPtr(ic, Val.PIC_NAME));
			}
		}

		// Induction var must be stepped exactly once, in direction matching cmpKind
		if (ivStepPc < 0 || writeCount[ivVreg] != 1) return rej("U" + 7);
		// For simplicity and exact bounds safety, require step == +1 for < / <= and step == -1 for > / >=
		if ((cmpKind == 0 || cmpKind == 1) && ivStep != 1) return rej("U" + 8);
		if ((cmpKind == 2 || cmpKind == 3) && ivStep != -1) return rej("U" + 9);
		// Induction step must be at the very end of the body (no ops after it except NOPs)
		for (pc in (ivStepPc + 1)...back) {
			var op = opAt(pc);
			if (op != IrOp.NOP) return rej("U" + 10);
		}
		// Header setup (if any) must only depend on loop-invariant vregs!
		var limFromProp:Null<{objVreg:Int, shapeId:Int, slot:Int}> = null;
		var limFromLen:Int = -1;
		var limFromBin:Null<{op:Int, a:Int, b:Int}> = null;
		for (spc in hdrSetupPcs) {
			var sop = opAt(spc), sra = raAt(spc), srb = rbAt(spc), sc = cAt(spc);
			if (sra != limRb || limIsK) return rej("hdr_dst");
			if (written[srb]) return rej("hdr_wr");
			if (sop == IrOp.GET_LEN) {
				limFromLen = srb;
			} else if (sop == IrOp.GET_PROP) {
				var ic = p.propIcs.add(sc * Val.PIC_SIZE);
				var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
				for (wp in writtenPropPtrs) if (wp == nameKey) return rej("hdr_prop_wr");
				if (nameKey == Rt.sLength && Mem.getI32(ic, Val.PIC_COUNT) == 0) {
					limFromLen = srb;
				} else {
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt != 1) return rej("hdr_prop_ic");
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					if (sid <= 0 || sl < 0) return rej("hdr_prop_sl");
					limFromProp = {objVreg: srb, shapeId: sid, slot: sl};
				}
			} else if ((sop == IrOp.MUL || sop == IrOp.ADD || sop == IrOp.SUB) && !written[sc]) {
				limFromBin = {op: sop, a: srb, b: sc};
			} else {
				return rej("hdr_op_" + sop);
			}
			written[sra] = true; // temp written in header
		}
		if (!limIsK && limFromLen < 0 && limFromProp == null && limFromBin == null && written[limRb]) return rej("lim_wr");

		// Helper: check if a property name is written anywhere in the loop
		function isPropWritten(nameKey:Ptr):Bool {
			for (wp in writtenPropPtrs) if (wp == nameKey) return true;
			return false;
		}

		// C. Detect Math.sqrt / Math.abs / Math.imul builtin call sequences inside body
		// Pattern: (GET_GLOB Math -> tmpM; GET_PROP sqrt -> tmpFn;)? CALL_METHOD dst, recv, nargs|ic
		var builtinCalls = new Map<Int, {bid:Int, fnReg:Int, arg0:Int, arg1:Int}>();
		var skipBodyPc = new Map<Int, Bool>();
		for (pc in bodyStart...ivStepPc) {
			var op = opAt(pc);
			if (op == IrOp.CALL_METHOD || op == IrOp.CALL) {
				var ra = raAt(pc), rb = rbAt(pc), c = cAt(pc);
				var nargs = c & 0xFF;
				var icIdx = c >>> 8;
				var cic = p.callIcs.add(icIdx * Val.CIC_SIZE);
				var tpid = Mem.getI32(cic, Val.CIC_PID);
				if (tpid >= 0 || tpid == -1 || tpid == -2) return rej("U" + 11); // non-monomorphic or JS call!
				var bid = -(tpid + 1);
				var isMethod = op == IrOp.CALL_METHOD;
				var fnReg = isMethod ? (rb + 1) : rb;
				var argBase = isMethod ? (rb + 2) : (rb + 1);
				if ((bid == Rt.B_MATH_SQRT || bid == Rt.B_MATH_ABS) && nargs == 1) {
					builtinCalls.set(pc, {bid: bid, fnReg: fnReg, arg0: argBase, arg1: -1});
				} else if (bid == Rt.B_MATH_IMUL && nargs == 2) {
					builtinCalls.set(pc, {bid: bid, fnReg: fnReg, arg0: argBase, arg1: argBase + 1});
				} else {
					return rej("U" + 12);
				}
			}
		}
		// Check if Math.sqrt/abs/imul fnReg is produced by GET_GLOB + GET_PROP inside the loop -> verify those ops are invariant & skip them!
		var preGuardBuiltins:Array<{globSlot:Int, propIcIdx:Int, bid:Int, fnReg:Int}> = [];
		var mathGlobVregs = new Map<Int, Bool>();
		var mathFnVregs = new Map<Int, Bool>();
		for (cpc => bc in builtinCalls) {
			// Scan backward from cpc to find who wrote bc.fnReg
			var fnWriter = -1;
			var k = cpc - 1;
			while (k >= bodyStart) {
				var kop = opAt(k), kra = raAt(k);
				if (kra == bc.fnReg && kop != IrOp.SET_PROP && kop != IrOp.SET_ELEM) { fnWriter = k; break; }
				k--;
			}
			if (fnWriter >= 0) {
				var fop = opAt(fnWriter), frb = rbAt(fnWriter), fc = cAt(fnWriter);
				if (fop != IrOp.GET_PROP) return rej("U" + 13);
				// Check prop name matches Math.sqrt/abs/imul and object came from GET_GLOB (or invariant local)
				var objWriter = -1;
				var m = fnWriter - 1;
				while (m >= bodyStart) {
					var mop = opAt(m), mra = raAt(m);
					if (mra == frb && mop != IrOp.SET_PROP && mop != IrOp.SET_ELEM) { objWriter = m; break; }
					m--;
				}
				if (objWriter >= 0 && opAt(objWriter) == IrOp.GET_GLOB) {
					var gslot = cAt(objWriter);
					// Only hoist if global is Math and property lookup on Math is monomorphic!
					var gv = Mem.getI64(Ir.globals, gslot * 8);
					if (!Val.isObj(gv)) return rej("U" + 14);
					var ic = p.propIcs.add(fc * Val.PIC_SIZE);
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt != 1) return rej("U" + 15);
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					if (sid <= 0 || sl < 0) return rej("U" + 16);
					var curObj = Val.asPtr(gv);
					if (Mem.getI32(curObj, Val.OBJ_SHAPE_ID) != sid) return rej("U" + 17);
					var curFn = sl < Val.OBJ_INLINE_N ? Mem.getI64(curObj, Val.OBJ_INLINE + sl * 8) : Mem.getI64(Mem.getPtr(curObj, Val.OBJ_OVERFLOW), (sl - Val.OBJ_INLINE_N) * 8);
					if (!Val.isFn(curFn) || Mem.getI32(Val.asPtr(curFn), Val.FN_PROTO_ID) != -(bc.bid + 1)) return rej("U" + 18);
					// Check no MOV between objWriter and cpc expects frb for anything else
					skipBodyPc.set(objWriter, true);
					skipBodyPc.set(fnWriter, true);
					// Also skip `MOV argBase, src` if present? No, keep normal MOV lowering for arg0/arg1!
					// Note: `frb` is `rb` (receiver of CALL_METHOD = Math), unused by our F64_SQRT/F64_ABS!
					mathGlobVregs.set(frb, true);
					mathFnVregs.set(bc.fnReg, true);
					preGuardBuiltins.push({globSlot: gslot, propIcIdx: fc, bid: bc.bid, fnReg: bc.fnReg});
				} else {
					return rej("U" + 19);
				}
			} else if (written[bc.fnReg]) {
				return rej("U" + 20);
			}
		}

		// Flow-sensitive single-basic-block MOV alias table (handles repeated `MOV S0, bi; ... MOV S0, bj;` cleanly!)
		// AND skip dead `LOAD_SPEC vreg, UNDEF` (QuickJS TDZ init for `let`/`const` inside loop bodies)!
		var pcAlias:Array<Array<Int>> = []; // only allocated if needed; use flat per-pc resolved operands instead!
		var resRb = [for (_ in 0...back) -1];
		var resRa = [for (_ in 0...back) -1];
		var resC  = [for (_ in 0...back) -1];
		var curAlias = [for (v in 0...numRegs) v];
		var isDeadMov = new Map<Int, Bool>();
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rbAt(pc), c = cAt(pc);
			if (hasInternalBranch && pc > bodyStart) {
				// Reset aliases at branch targets
				var isTgt = false;
				for (k in bodyStart...pc) {
					var kop = opAt(k);
					if (kop >= IrOp.LT_JMP && kop <= IrOp.NGTE_K_JMP && cAt(k) == pc) { isTgt = true; break; }
				}
				if (isTgt) for (v in 0...numRegs) curAlias[v] = v;
			}
			var rrb = curAlias[rb];
			var rra = curAlias[ra];
			var rc = if (op == IrOp.GET_ELEM || op == IrOp.SET_ELEM) ((c & ~0xFFF) | curAlias[c & 0xFFF])
				else if (opUsesCAsVreg(op)) curAlias[c]
				else c;
			resRb[pc] = rrb;
			resRa[pc] = rra;
			resC[pc] = rc;
			if (builtinCalls.exists(pc)) {
				var bc = builtinCalls.get(pc);
				bc.arg0 = curAlias[bc.arg0];
				if (bc.arg1 >= 0) bc.arg1 = curAlias[bc.arg1];
			}

			if (op == IrOp.MOV && !written[rrb] && ra >= p.localCount) {
				// Temp stack slot copying a loop-invariant variable (e.g. `MOV S0, c` or `MOV S0, bi`)
				curAlias[ra] = rrb;
				skipBodyPc.set(pc, true);
				isDeadMov.set(pc, true);
				continue;
			}
			if (op == IrOp.MOV && !hasInternalBranch && rb >= p.localCount && ra >= p.localCount) {
				curAlias[ra] = rrb;
			} else if (op == IrOp.MOV && ra < p.localCount && !written[rrb]) {
				curAlias[ra] = ra;
			} else if (op == IrOp.LOAD_SPEC && !hasInternalBranch) {
				var overwrittenBeforeRead = false;
				for (k in (pc + 1)...ivStepPc) {
					var kop = opAt(k), kra = raAt(k), krb = rbAt(k), kc = cAt(k);
					var readsRa = false;
					switch kop {
						case IrOp.MOV | IrOp.NEG | IrOp.POS | IrOp.TO_NUM | IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K | IrOp.GET_PROP | IrOp.GET_LEN:
							readsRa = (krb == ra);
						case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
							readsRa = (krb == ra || kc == ra);
						case IrOp.GET_ELEM:
							readsRa = (krb == ra || (kc & 0xFFF) == ra);
						case IrOp.SET_ELEM:
							readsRa = (kra == ra || krb == ra || (kc & 0xFFF) == ra);
						case IrOp.SET_PROP:
							readsRa = (kra == ra || krb == ra);
						case IrOp.CALL_METHOD | IrOp.CALL:
							var bc = builtinCalls.get(k);
							if (bc != null) readsRa = (bc.arg0 == ra || bc.arg1 == ra);
						case _:
							if (kop >= IrOp.LT_JMP && kop <= IrOp.NGTE_K_JMP) readsRa = (kra == ra || krb == ra);
					}
					if (readsRa) break;
					if (opWriteDst(kop, kra, krb) == ra) { overwrittenBeforeRead = true; break; }
				}
				if (overwrittenBeforeRead) {
					skipBodyPc.set(pc, true);
					continue;
				}
			}
			// Any write to `dst` resets `curAlias[dst] = dst` (and invalidates any temp aliasing `dst`)
			var dst = opWriteDst(op, ra, rb);
			if (dst >= 0 && dst < numRegs) {
				for (v in 0...numRegs) if (curAlias[v] == dst) curAlias[v] = v;
				curAlias[dst] = dst;
				if (op == IrOp.MOV && !hasInternalBranch && ra >= p.localCount && rrb < p.localCount) {
					// Also alias & skip `MOV S0, bj` (stack temp copying a local dynamic object/var!)
					curAlias[ra] = rrb;
					skipBodyPc.set(pc, true);
				}
			}
		}
		inline function rRb(pc:Int):Int return resRb[pc] >= 0 ? resRb[pc] : rbAt(pc);
		inline function rRaObj(pc:Int):Int return resRa[pc] >= 0 ? resRa[pc] : raAt(pc);
		inline function rC(pc:Int):Int return resC[pc] >= 0 ? resC[pc] : cAt(pc);

		// D. Validate all remaining body ops & collect type constraints!
		var vtype = [for (_ in 0...numRegs) TY_NONE];
		var arrKinds = new Map<Int, Int>(); // jsArrVreg -> mono elemKind
		var objShapes = new Map<Int, Int>(); // jsObjVreg -> mono shapeId
		var dynObjArrs = new Map<Int, {arrVreg:Int, idxVreg:Int, shapeId:Int}>(); // bjVreg -> {bodies, j, shapeId}
		var nestedArrLoads = new Map<Int, {parentArr:Int, idxVreg:Int, elemKind:Int}>(); // defPc of `a[i]` -> {a, i, elemKind}
		var nestedUseDefPc = new Map<Int, Int>(); // usePc of `row[j]` -> defPc of `a[i]`
		var curValElemLoad:Array<Null<{parentArr:Int, idxVreg:Int, defPc:Int}>> = [for (_ in 0...numRegs) null];
		var isBranchTgt = [for (_ in 0...back) false];
		if (hasInternalBranch) {
			for (k in bodyStart...ivStepPc) {
				var kop = opAt(k);
				if (kop >= IrOp.LT_JMP && kop <= IrOp.NGTE_K_JMP) {
					var t = cAt(k);
					if (t >= bodyStart && t < back) isBranchTgt[t] = true;
				}
			}
		}

		vtype[ivVreg] = TY_I32;
		if (!limIsK && limFromLen < 0 && limFromProp == null && limFromBin == null) vtype[limRb] = TY_I32;

		// Pass 1: validate every instruction & identify arrays, objects, obvious F64/I32 ops
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			if (isBranchTgt[pc]) for (v in 0...numRegs) curValElemLoad[v] = null;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			switch op {
				case IrOp.NOP:
				case IrOp.MOV:
				case IrOp.LOAD_INT:
					vtype[ra] = TY_I32;
				case IrOp.LOAD_K:
					var kv = Mem.getI64(p.consts, c * 8);
					if (Val.isInt(kv)) vtype[ra] = TY_I32;
					else if (Val.isDbl(kv)) vtype[ra] = TY_F64;
					else return rej("load_k");
				case IrOp.LOAD_THIS:
				case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K | IrOp.NEG | IrOp.POS | IrOp.TO_NUM:
					if (op == IrOp.ADD_K || op == IrOp.SUB_K || op == IrOp.MUL_K) {
						var kv = Mem.getI64(p.consts, c * 8);
						if (!Val.isNum(kv)) return rej("arith_k");
						if (Val.isDbl(kv)) vtype[ra] = TY_F64;
					}
				case IrOp.DIV:
					vtype[ra] = TY_F64;
				case IrOp.MOD | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
					vtype[ra] = TY_I32;
				case IrOp.GET_ELEM:
					var rk = c & 0xFFF;
					var eicIdx = c >>> 12;
					var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
					var kinds = Mem.getI32(eic, Val.EIC_KINDS);
					var mk = singleArrKind(kinds);
					if (mk < 0) return rej("ge_kind=" + kinds);
					var newValLoad:Null<{parentArr:Int, idxVreg:Int, defPc:Int}> = null;
					if (written[rb]) {
						var vl = curValElemLoad[rb];
						if (vl != null && mk != Val.ELEM_VAL) {
							var prevN = nestedArrLoads.get(vl.defPc);
							if (prevN != null && prevN.elemKind != mk) return rej("ge_diff_k");
							nestedArrLoads.set(vl.defPc, {parentArr: vl.parentArr, idxVreg: vl.idxVreg, elemKind: mk});
							nestedUseDefPc.set(pc, vl.defPc);
						} else {
							return rej("ge_wr_arr");
						}
					} else {
						var prevK = arrKinds.get(rb);
						if (prevK != null && prevK != mk) return rej("ge_diff_k");
						arrKinds.set(rb, mk);
						vtype[rb] = TY_ARR;
						if (mk == Val.ELEM_VAL && !written[rk] && ra >= p.localCount) {
							newValLoad = {parentArr: rb, idxVreg: rk, defPc: pc};
						}
					}
					vtype[rk] = TY_I32;
					if (mk == Val.ELEM_F64 || mk == Val.ELEM_DBL) {
						vtype[ra] = TY_F64;
					} else if (mk == Val.ELEM_INT || mk == Val.ELEM_I32 || mk == Val.ELEM_U8) {
						vtype[ra] = TY_I32;
					} else if (mk == Val.ELEM_VAL || mk == Val.ELEM_HOLEY) {
						// ELEM_HOLEY can hold either I32 (e.g. elementary) or F64 (e.g. LU.solve) -> inferred in Pass 2!
					} else {
						return rej("ge_bad_k");
					}
					curValElemLoad[ra] = newValLoad;
				case IrOp.SET_ELEM:
					var arrV = rRaObj(pc);
					var rv = c & 0xFFF;
					var eicIdx = c >>> 12;
					var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
					var kinds = Mem.getI32(eic, Val.EIC_KINDS);
					var mk = singleArrKind(kinds);
					if (mk < 0 || mk == Val.ELEM_VAL) return rej("se_kind=" + kinds);
					if (written[arrV]) {
						var vl = curValElemLoad[arrV];
						if (vl != null) {
							var prevN = nestedArrLoads.get(vl.defPc);
							if (prevN != null && prevN.elemKind != mk) return rej("se_diff_k");
							nestedArrLoads.set(vl.defPc, {parentArr: vl.parentArr, idxVreg: vl.idxVreg, elemKind: mk});
							nestedUseDefPc.set(pc, vl.defPc);
						} else {
							return rej("se_wr_arr");
						}
					} else {
						var prevK = arrKinds.get(arrV);
						if (prevK != null && prevK != mk) return rej("se_diff_k");
						arrKinds.set(arrV, mk);
						vtype[arrV] = TY_ARR;
					}
					vtype[rb] = TY_I32;
					if (mk == Val.ELEM_F64 || mk == Val.ELEM_DBL) vtype[rv] = TY_F64;
					else if (mk == Val.ELEM_HOLEY) { /* inferred as I32 or F64 in Pass 2 */ }
					else vtype[rv] = TY_I32;
				case IrOp.GET_PROP:
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt != 1) return rej("gp_cnt=" + cnt);
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					if (sid <= 0 || sl < 0) return rej("gp_sl");
					var prevS = objShapes.get(rb);
					if (prevS != null && prevS != sid) return rej("gp_sh");
					objShapes.set(rb, sid);
					vtype[rb] = TY_OBJ;
				case IrOp.SET_PROP:
					var objV = rRaObj(pc);
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt != 1) return rej("sp_cnt=" + cnt);
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					var dstSh = Mem.getPtr(ic, Val.PIC_WAYS + 8);
					if (sid <= 0 || sl < 0 || !dstSh.isNull()) return rej("sp_tr");
					var prevS = objShapes.get(objV);
					if (prevS != null && prevS != sid) return rej("sp_sh");
					objShapes.set(objV, sid);
					vtype[objV] = TY_OBJ;
				case IrOp.CALL_METHOD | IrOp.CALL:
					var bc = builtinCalls.get(pc);
					if (bc == null) return rej("U" + 21);
					if (bc.bid == Rt.B_MATH_SQRT || bc.bid == Rt.B_MATH_ABS) {
						vtype[ra] = TY_F64;
						vtype[bc.arg0] = TY_F64;
					} else if (bc.bid == Rt.B_MATH_IMUL) {
						vtype[ra] = TY_I32;
						vtype[bc.arg0] = TY_I32;
						vtype[bc.arg1] = TY_I32;
					}
				case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
					| IrOp.SEQ_JMP | IrOp.SNEQ_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP:
					// Allowed forward branch (checked below)
				case _:
					return rej("R45 op=" + op + " pc=" + pc);
			}
			if (op != IrOp.GET_ELEM) {
				var wd = opWriteDst(op, ra, rb);
				if (wd >= 0 && wd < numRegs) curValElemLoad[wd] = null;
			}
		}

		// Pass 2: Propagate F64 / I32 / OBJ / ARR types to fixed point (max 6 iterations)
		for (_iter in 0...6) {
			var changed = false;
			for (pc in bodyStart...ivStepPc) {
				if (skipBodyPc.exists(pc)) continue;
				var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
				var cV = opUsesCAsVreg(op) ? c : c;
				switch op {
					case IrOp.MOV:
						if (vtype[ra] == TY_NONE && vtype[rb] != TY_NONE) { vtype[ra] = vtype[rb]; changed = true; }
						else if (vtype[rb] == TY_NONE && vtype[ra] != TY_NONE) { vtype[rb] = vtype[ra]; changed = true; }
						else if (vtype[ra] == TY_F64 && vtype[rb] == TY_I32 && !written[rb]) { /* fine: will convert */ }
						else if (vtype[ra] == TY_I32 && vtype[rb] == TY_F64) { vtype[ra] = TY_F64; changed = true; }
						if (vtype[ra] == TY_OBJ && objShapes.exists(ra) && !objShapes.exists(rb)) { objShapes.set(rb, objShapes.get(ra)); changed = true; }
						if (vtype[rb] == TY_OBJ && objShapes.exists(rb) && !objShapes.exists(ra)) { objShapes.set(ra, objShapes.get(rb)); changed = true; }
						if (dynObjArrs.exists(rb) && !dynObjArrs.exists(ra)) { dynObjArrs.set(ra, dynObjArrs.get(rb)); changed = true; }
					case IrOp.ADD | IrOp.SUB | IrOp.MUL:
						if (vtype[ra] == TY_F64 || vtype[rb] == TY_F64 || vtype[cV] == TY_F64) {
							if (vtype[ra] != TY_F64) { vtype[ra] = TY_F64; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
							if (vtype[cV] == TY_NONE) { vtype[cV] = TY_F64; changed = true; }
						} else if (vtype[ra] == TY_I32 || (vtype[rb] == TY_I32 && vtype[cV] == TY_I32)) {
							if (vtype[ra] == TY_NONE) { vtype[ra] = TY_I32; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_I32; changed = true; }
							if (vtype[cV] == TY_NONE) { vtype[cV] = TY_I32; changed = true; }
						}
					case IrOp.DIV:
						if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
						if (vtype[cV] == TY_NONE) { vtype[cV] = TY_F64; changed = true; }
					case IrOp.ADD_INT:
						if (vtype[ra] == TY_F64 || vtype[rb] == TY_F64) {
							if (vtype[ra] != TY_F64) { vtype[ra] = TY_F64; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
						} else if (vtype[ra] == TY_I32 || vtype[rb] == TY_I32) {
							if (vtype[ra] == TY_NONE) { vtype[ra] = TY_I32; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_I32; changed = true; }
						}
					case IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
						if (vtype[ra] == TY_F64 || vtype[rb] == TY_F64) {
							if (vtype[ra] != TY_F64) { vtype[ra] = TY_F64; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
						}
					case IrOp.NEG | IrOp.POS | IrOp.TO_NUM:
						if (vtype[ra] == TY_F64 || vtype[rb] == TY_F64) {
							if (vtype[ra] != TY_F64) { vtype[ra] = TY_F64; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
						} else if (vtype[ra] == TY_I32 || vtype[rb] == TY_I32) {
							if (vtype[ra] == TY_NONE) { vtype[ra] = TY_I32; changed = true; }
							if (vtype[rb] == TY_NONE) { vtype[rb] = TY_I32; changed = true; }
						}
					case IrOp.MOD | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
						if (vtype[rb] == TY_NONE) { vtype[rb] = TY_I32; changed = true; }
						if (vtype[cV] == TY_NONE) { vtype[cV] = TY_I32; changed = true; }
					case IrOp.GET_PROP:
					case IrOp.SET_PROP:
						if (vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
					case IrOp.GET_ELEM:
						if (nestedArrLoads.exists(pc)) continue;
						var rk = c & 0xFFF;
						var eic = p.elemIcs.add((c >>> 12) * Val.EIC_SIZE);
						var mk = singleArrKind(Mem.getI32(eic, Val.EIC_KINDS));
						if (mk == Val.ELEM_VAL && vtype[ra] == TY_OBJ && objShapes.exists(ra)) {
							dynObjArrs.set(ra, {arrVreg: rb, idxVreg: rk, shapeId: objShapes.get(ra)});
						}
					case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP:
						if (vtype[ra] == TY_F64 && vtype[rb] == TY_NONE) { vtype[rb] = TY_F64; changed = true; }
						else if (vtype[rb] == TY_F64 && vtype[ra] == TY_NONE) { vtype[ra] = TY_F64; changed = true; }
						else if (vtype[ra] == TY_I32 && vtype[rb] == TY_NONE) { vtype[rb] = TY_I32; changed = true; }
						else if (vtype[rb] == TY_I32 && vtype[ra] == TY_NONE) { vtype[ra] = TY_I32; changed = true; }
					case _:
				}
			}
			if (!changed) break;
		}

		// Default any still-untyped ELEM_HOLEY element loads/stores to F64 (and re-propagate once)
		var holeyDefaulted = false;
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), c = rC(pc);
			if (op == IrOp.GET_ELEM) {
				var mk = singleArrKind(Mem.getI32(p.elemIcs.add((c >>> 12) * Val.EIC_SIZE), Val.EIC_KINDS));
				if (mk == Val.ELEM_HOLEY && vtype[ra] == TY_NONE) { vtype[ra] = TY_F64; holeyDefaulted = true; }
			} else if (op == IrOp.SET_ELEM) {
				var rv = c & 0xFFF;
				var mk = singleArrKind(Mem.getI32(p.elemIcs.add((c >>> 12) * Val.EIC_SIZE), Val.EIC_KINDS));
				if (mk == Val.ELEM_HOLEY && vtype[rv] == TY_NONE) { vtype[rv] = TY_F64; holeyDefaulted = true; }
			}
		}
		if (holeyDefaulted) {
			for (pc in bodyStart...ivStepPc) {
				if (skipBodyPc.exists(pc)) continue;
				var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
				var cV = opUsesCAsVreg(op) ? c : c;
				if ((op == IrOp.ADD || op == IrOp.SUB || op == IrOp.MUL) && (vtype[ra] == TY_F64 || vtype[rb] == TY_F64 || vtype[cV] == TY_F64)) {
					vtype[ra] = TY_F64;
					if (vtype[rb] == TY_NONE) vtype[rb] = TY_F64;
					if (vtype[cV] == TY_NONE) vtype[cV] = TY_F64;
				}
			}
		}

		// Check if any GET_ELEM(ELEM_VAL) is still unresolved, or any written vreg has TY_NONE
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			if (op == IrOp.GET_ELEM) {
				var eic = p.elemIcs.add((c >>> 12) * Val.EIC_SIZE);
				var mk = singleArrKind(Mem.getI32(eic, Val.EIC_KINDS));
				if (mk == Val.ELEM_VAL && !dynObjArrs.exists(ra) && !nestedArrLoads.exists(pc)) return rej("unres_val");
			}
			if (op == IrOp.GET_PROP && vtype[ra] != TY_F64 && vtype[ra] != TY_I32) return rej("gp_ty");
			if (op == IrOp.SET_PROP && vtype[rb] != TY_F64) return rej("sp_ty");
			if (op == IrOp.GET_PROP && written[rb] && !dynObjArrs.exists(rb)) return rej("gp_obj");
			if (op == IrOp.SET_PROP && written[rRaObj(pc)] && !dynObjArrs.exists(rRaObj(pc))) return rej("sp_obj");
			if (op == IrOp.LOAD_THIS) return rej("load_this");
		}

		// E. Check affine index expressions: `tmp = base + iv` (where `base` is loop-invariant I32)
		var affineAddPc = new Map<Int, {baseVreg:Int, dstVreg:Int}>(); // pc -> info
		var affineVreg = new Map<Int, {baseVreg:Int, defPc:Int}>(); // tmpVreg -> {base, defPc}
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			if (op == IrOp.ADD && vtype[ra] == TY_I32 && writeCount[ra] == 1) {
				if (rb == ivVreg && !written[c] && c != ivVreg) {
					affineAddPc.set(pc, {baseVreg: c, dstVreg: ra});
					affineVreg.set(ra, {baseVreg: c, defPc: pc});
				} else if (c == ivVreg && !written[rb] && rb != ivVreg) {
					affineAddPc.set(pc, {baseVreg: rb, dstVreg: ra});
					affineVreg.set(ra, {baseVreg: rb, defPc: pc});
				}
			}
		}
		// Check which affineVregs are ONLY used as array indices (so we can fold `base + iv` completely into `PTR_ADD_I32`!)
		var affineUsedElsewhere = new Map<Int, Bool>();
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rbAt(pc), c = cAt(pc);
			if (affineAddPc.exists(pc)) continue;
			if (op == IrOp.GET_ELEM) {
				if (affineVreg.exists(rb)) affineUsedElsewhere.set(rb, true);
				// rk = c & 0xFFF is array index -> OK!
			} else if (op == IrOp.SET_ELEM) {
				if (affineVreg.exists(ra)) affineUsedElsewhere.set(ra, true);
				if (affineVreg.exists(c & 0xFFF)) affineUsedElsewhere.set(c & 0xFFF, true);
				// rb is array index -> OK!
			} else {
				if (affineVreg.exists(rb)) affineUsedElsewhere.set(rb, true);
				if (opUsesCAsVreg(op) && affineVreg.exists(c)) affineUsedElsewhere.set(c, true);
				if ((op == IrOp.LT_JMP || op == IrOp.LTE_JMP || op == IrOp.GT_JMP || op == IrOp.GTE_JMP
					|| op == IrOp.NLT_JMP || op == IrOp.NLTE_JMP || op == IrOp.NGT_JMP || op == IrOp.NGTE_JMP
					|| op == IrOp.SEQ_JMP || op == IrOp.SNEQ_JMP) && affineVreg.exists(ra)) affineUsedElsewhere.set(ra, true);
			}
		}

		// F. Build FastLoop: allocate GPR & FPR registers cleanly!
		var fl = new FastLoop(hdr, back, exitPc);
		fl.ivStep = ivStep;
		fl.cmpKind = cmpKind;

		var nextGpr = 0;
		var nextFpr = 0;
		function allocGpr():Int {
			if (nextGpr >= MAX_GPR) return -1;
			return nextGpr++;
		}
		function allocFpr():Int {
			if (nextFpr >= maxFpr) return -1;
			return nextFpr++;
		}

		// Maps from JS vreg -> allocated GPR / FPR
		var vGpr = new Map<Int, Int>();
		var vFpr = new Map<Int, Int>();
		var arrDataGpr = new Map<Int, Int>(); // jsArrVreg -> pData GPR
		var arrLenGpr = new Map<Int, Int>();  // jsArrVreg -> iLen GPR (-1 if range-hoisted and unused in body)
		var shiftedPtrGpr = new Map<String, Int>(); // "arrVreg:baseVreg" -> pShifted GPR
		var objPtrGpr = new Map<Int, Int>();  // jsObjVreg -> pObj GPR

		// 1) Allocate & unbox iv and limit
		var ivG = allocGpr();
		var limG = allocGpr();
		if (ivG < 0 || limG < 0) return rej("U" + 22);
		fl.ivGpr = ivG;
		fl.limGpr = limG;
		vGpr.set(ivVreg, ivG);
		fl.preOps.push(new FastIns(FastOp.UNBOX_I32, ivG, ivVreg, 0));

		if (limIsK) {
			fl.preOps.push(new FastIns(FastOp.LOAD_I32_K, limG, 0, limKInt));
		} else if (limFromLen >= 0) {
			fl.preOps.push(new FastIns(FastOp.GUARD_LEN_I32, limG, limFromLen, 0));
		} else if (limFromProp != null) {
			var og = objPtrGpr.get(limFromProp.objVreg);
			if (og == null) {
				og = allocGpr();
				if (og < 0) return rej("gpr_lp");
				objPtrGpr.set(limFromProp.objVreg, og);
				fl.preOps.push(new FastIns(FastOp.GUARD_OBJ_SHAPE, og, limFromProp.objVreg, limFromProp.shapeId));
			}
			fl.preOps.push(new FastIns(FastOp.OBJ_LOAD_I32, limG, og, limFromProp.slot));
		} else if (limFromBin != null) {
			var ga = vGpr.exists(limFromBin.a) ? vGpr.get(limFromBin.a) : allocGpr();
			if (ga < 0) return rej("gpr_lb");
			if (!vGpr.exists(limFromBin.a)) { vGpr.set(limFromBin.a, ga); fl.preOps.push(new FastIns(FastOp.UNBOX_I32, ga, limFromBin.a, 0)); }
			var gb = vGpr.exists(limFromBin.b) ? vGpr.get(limFromBin.b) : allocGpr();
			if (gb < 0) return rej("gpr_lb2");
			if (!vGpr.exists(limFromBin.b)) { vGpr.set(limFromBin.b, gb); fl.preOps.push(new FastIns(FastOp.UNBOX_I32, gb, limFromBin.b, 0)); }
			var bop = limFromBin.op == IrOp.MUL ? FastOp.I32_MUL_OVF : (limFromBin.op == IrOp.ADD ? FastOp.I32_ADD_OVF : FastOp.I32_SUB_OVF);
			fl.preOps.push(new FastIns(bop, limG, ga, gb));
		} else {
			vGpr.set(limRb, limG);
			fl.preOps.push(new FastIns(FastOp.UNBOX_I32, limG, limRb, 0));
		}

		// Zero-trip check: if initial `iv <cmpKind> lim` is FALSE, skip fast loop straight to exitPc!
		fl.preOps.push(new FastIns(FastOp.PRE_CMP_SKIP, ivG, limG, cmpKind));

		// 2) Hoist Math.* builtin guards (checked once via global + shape + slot -> already verified at compile time;
		//    still verify live Math global & slot at runtime? Actually Math is non-writable builtin unless user mutates Math.sqrt!
		//    Let's emit GUARD_BUILTIN on the actual global/prop? Even simpler: keep a tiny check in preheader using GUARD_OBJ_SHAPE?)
		//    Wait: `Math` is a global object — if a user never replaces `Math.sqrt`, checking `Math.sqrt` via `GUARD_OBJ_SHAPE` + `GUARD_BUILTIN`
		//    is 4 instructions ONCE at preheader! Even better: `GUARD_BUILTIN` can check a global's slot directly or we don't skip `GET_GLOB`/`GET_PROP`?
		//    Actually, let's verify in `preGuardBuiltins`: emit `GUARD_BUILTIN` with `a = globSlot`, `b = propIcIdx`, `c = -(bid + 1)`!
		for (gb in preGuardBuiltins) {
			fl.preOps.push(new FastIns(FastOp.GUARD_BUILTIN, gb.globSlot, gb.propIcIdx, -(gb.bid + 1)));
		}

		// 3) Identify which arrays need `iLen` kept in a GPR vs can be purely range-checked at preheader!
		//    An array access at `idx` is range-provable if (cmpKind == 0 || cmpKind == 1) and `idx` is `iv` or `affine(base + iv)`!
		var arrNeedsBodyLen = new Map<Int, Bool>();
		var arrRangeChecks:Array<{arrVreg:Int, baseVreg:Int}> = [];
		var rangeSeen = new Map<String, Bool>();
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			var arrV = -1, idxV = -1;
			if (op == IrOp.GET_ELEM) { arrV = rb; idxV = c & 0xFFF; }
			else if (op == IrOp.SET_ELEM) { arrV = rRaObj(pc); idxV = rb; }
			else continue;
			if (nestedArrLoads.exists(pc) || nestedUseDefPc.exists(pc)) continue; // handled below
			if (cmpKind == 0 || cmpKind == 1) {
				if (idxV == ivVreg) {
					var key = arrV + ":-1";
					if (!rangeSeen.exists(key)) { rangeSeen.set(key, true); arrRangeChecks.push({arrVreg: arrV, baseVreg: -1}); }
					continue;
				} else if (affineVreg.exists(idxV)) {
					var bv = affineVreg.get(idxV).baseVreg;
					var key = arrV + ":" + bv;
					if (!rangeSeen.exists(key)) { rangeSeen.set(key, true); arrRangeChecks.push({arrVreg: arrV, baseVreg: bv}); }
					continue;
				}
			}
			arrNeedsBodyLen.set(arrV, true);
		}

		// Allocate hoisted array data pointers (+ len if needed in body, else reuse a single temp GPR for preheader GUARD_RANGE!)
		// Note: we can allocate a temp len GPR during preheader for range-checked arrays and FREE it before body!
		// Even simpler: compute `tempPreGpr` as the last GPR (or allocate on-demand). Actually, let's check how many GPRs we need!
		// For matmul_hoisted: iv(j), lim(N), b_ptr, c_ptr = ONLY 4 GPRs! (plus 1 temp for io/ko/len in preheader -> 5 GPRs total <= 7!)
		// For nbody_hoisted: iv(j), lim(n), bodies_data, pBi, pBj = ONLY 5 GPRs! (<= 7!)
		var preBaseGprs = new Map<Int, Int>();
		var arrTmpLenGpr = new Map<Int, Int>();
		for (arrV => mk in arrKinds) {
			var dg = allocGpr();
			if (dg < 0) return rej("U" + 23);
			arrDataGpr.set(arrV, dg);
			if (arrNeedsBodyLen.exists(arrV)) {
				var lg = allocGpr();
				if (lg < 0) return rej("U" + 24);
				arrLenGpr.set(arrV, lg);
				fl.preOps.push(new FastIns(FastOp.GUARD_ARR, dg, lg, arrV | (mk << 16)));
			} else {
				// Needs len only during preheader GUARD_RANGE -> use scratch reg -2 (emitted via GUARD_ARR + GUARD_RANGE using backend scratch!)
				arrLenGpr.set(arrV, -1);
				fl.preOps.push(new FastIns(FastOp.GUARD_ARR, dg, -1, arrV | (mk << 16)));
			}
		}

		// Emit preheader GUARD_RANGE & PTR_ADD_I32 for range-provable array accesses!
		for (rc in arrRangeChecks) {
			var arrV = rc.arrVreg;
			var dg = arrDataGpr.get(arrV);
			var mk = arrKinds.get(arrV);
			var lg = arrLenGpr.get(arrV);
			var baseG = -1;
			if (rc.baseVreg >= 0) {
				if (vGpr.exists(rc.baseVreg)) {
					baseG = vGpr.get(rc.baseVreg);
				} else {
					baseG = allocGpr();
					if (baseG < 0) return rej("U" + 25);
					vGpr.set(rc.baseVreg, baseG);
					fl.preOps.push(new FastIns(FastOp.UNBOX_I32, baseG, rc.baseVreg, 0));
				}
			}
			// If lg == -1, GUARD_RANGE loads len directly from `arrV` (passed via a separate GUARD_LEN_I32 into scratch, or we encode arrV)!
			// Even cleaner: if lg == -1, allocate a shared preheader-only scratch GPR or just pass `GUARD_ARR` len into `MAX_GPR - 1`?
			// Actually: check if `nextGpr < MAX_GPR` -> emit GUARD_RANGE with `lg >= 0` by loading len into a reusable preheader temp!
			// Let's keep it 100% clean: in `GUARD_RANGE`, if `lg == -1`, `GUARD_LEN_I32` loads len into a dedicated temp GPR (`preScratchGpr`)?
			// Wait: what if we just allocate `arrLenGpr` in a temp GPR when `baseVreg >= 0`? Wait — in `matmul_hoisted`:
			// GPRs used in body: `j(0), N(1), b_ptr(2), c_ptr(3)`! Notice `io` and `ko` and `b_len` and `c_len` are ALL DEAD after preheader!
			// So if we do `PTR_ADD_I32(dg, dg, baseG, shift)` IN-PLACE when `arrV` is ONLY indexed with that single `baseVreg`!
			// YES!! In `matmul_hoisted`, `c` is ONLY indexed with `io + j`, and `b` is ONLY indexed with `ko + j`!
			// Updating `c_data` IN-PLACE (`c_data += io * 8`) uses ZERO extra GPRs!
			// And if we use `preTmpGpr` (a backend scratch register `x0` / `RAX`, encoded as `-1` in `GUARD_RANGE`? Wait: `GUARD_ARR` can store `len` into backend scratch? Better: `GUARD_RANGE` takes `(ivG, limG, arrVreg | ...)` or we allocate `lg` cleanly when `nextGpr < MAX_GPR`!).
			// Let's allocate `tmpG = MAX_GPR - 1`? No, just reserve `preLenTmp` or pass `arrV` to `GUARD_RANGE`!
			// WAIT: Passing `arrV` directly to `GUARD_RANGE` (`GUARD_RANGE` loads `arr->len` from `regs[arrV]` which is ALREADY verified `T_ARR` by `GUARD_ARR`!) uses **ZERO GPRs**!!
			var shift = elemShift(mk);
			var incl = cmpKind == 1 ? 1 : 0;
			// Encode GUARD_RANGE: a = (ivG | (limG << 8) | (incl << 16)), b = baseG (-1 if none), c = arrV
			fl.preOps.push(new FastIns(FastOp.GUARD_RANGE, ivG | (limG << 8) | (incl << 16), baseG, arrV));
			if (rc.baseVreg >= 0) {
				var key = arrV + ":" + rc.baseVreg;
				// Count how many distinct bases use `arrV`: if only 1 and no non-range access, shift `dg` in-place!
				var multiUse = arrNeedsBodyLen.exists(arrV);
				if (!multiUse) {
					var cntUses = 0;
					for (rc2 in arrRangeChecks) if (rc2.arrVreg == arrV) cntUses++;
					if (cntUses > 1) multiUse = true;
				}
				var targetG = dg;
				if (multiUse) {
					targetG = allocGpr();
					if (targetG < 0) return rej("U" + 26);
				}
				fl.preOps.push(new FastIns(FastOp.PTR_ADD_I32, targetG, dg, baseG | (shift << 8)));
				shiftedPtrGpr.set(key, targetG);
			}
		}

		// Note: `io` and `ko` GPRs that were ONLY used for preheader `PTR_ADD_I32` can be reclaimed if they are not used in body!
		// Even better: check if we need to reclaim them — `matmul_hoisted` has j(0), N(1), b(2), c(3), io(4), ko(5) = 6 GPRs <= 7! Fits without even reclaiming!

		// 4) Guard loop-invariant objects (`GUARD_OBJ_SHAPE`)
		for (objV => sid in objShapes) {
			if (written[objV]) continue; // dynamic object (e.g. bj = bodies[j]) handled in body!
			if (objPtrGpr.exists(objV)) continue;
			var og = allocGpr();
			if (og < 0) return rej("U" + 27);
			objPtrGpr.set(objV, og);
			fl.preOps.push(new FastIns(FastOp.GUARD_OBJ_SHAPE, og, objV, sid));
		}

		// 5) Hoist loop-invariant nested array loads (`row = a[i]` in LU.solve / matmul!)
		var nestedDataGpr = new Map<Int, Int>(); // defPc -> dg
		var nestedLenGpr = new Map<Int, Int>();  // defPc -> lg
		for (defPc => na in nestedArrLoads) {
			var pParent = arrDataGpr.get(na.parentArr);
			if (pParent == null) return rej("U" + 28);
			var idxG = vGpr.get(na.idxVreg);
			if (idxG == null) {
				idxG = allocGpr();
				if (idxG < 0) return rej("U" + 29);
				vGpr.set(na.idxVreg, idxG);
				fl.preOps.push(new FastIns(FastOp.UNBOX_I32, idxG, na.idxVreg, 0));
			}
			var dg = allocGpr();
			var lg = allocGpr();
			if (dg < 0 || lg < 0) return rej("U" + 30);
			nestedDataGpr.set(defPc, dg);
			nestedLenGpr.set(defPc, lg);
			fl.preOps.push(new FastIns(FastOp.GUARD_ARR_FROM_PTR, dg, (lg + 1) | (na.parentArr << 8), pParent | (idxG << 8) | (na.elemKind << 16)));
			// Emit preheader GUARD_RANGE on row if accessed via iv (cmpKind 0 or 1)!
			var rowNeedsIvRange = false;
			for (pc in bodyStart...ivStepPc) {
				if (nestedUseDefPc.get(pc) != defPc) continue;
				var op = opAt(pc), rb = rRb(pc), c = rC(pc);
				var iv = op == IrOp.GET_ELEM ? (c & 0xFFF) : rb;
				if ((cmpKind == 0 || cmpKind == 1) && iv == ivVreg) rowNeedsIvRange = true;
				else if ((cmpKind == 0 || cmpKind == 1) && affineVreg.exists(iv)) return rej("U" + 31);
			}
			if (rowNeedsIvRange) {
				var incl = cmpKind == 1 ? 1 : 0;
				fl.preOps.push(new FastIns(FastOp.GUARD_RANGE, ivG | (limG << 8) | (incl << 16), -1, -(lg + 1)));
			}
		}

		// 6) Hoist loop-invariant GET_PROP fields on loop-invariant objects (e.g. bi.x, bi.y, bi.z, bi.mass!)
		var hoistedPropPc = new Map<Int, Int>(); // pc -> fpr (or gpr)
		var hoistedPropKeyToReg = new Map<String, Int>(); // "objV:slot" -> fpr
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc);
			if (op != IrOp.GET_PROP) continue;
			var ra = raAt(pc), rb = rRb(pc), c = cAt(pc);
			if (written[rb]) continue; // dynamic object
			var ic = p.propIcs.add(c * Val.PIC_SIZE);
			var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
			if (isPropWritten(nameKey)) continue; // field is mutated in loop -> cannot hoist!
			var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
			var og = objPtrGpr.get(rb);
			if (og == null) continue;
			if (vtype[ra] == TY_F64) {
				var key = rb + ":" + sl;
				var fg = hoistedPropKeyToReg.get(key);
				if (fg == null) {
					fg = allocFpr();
					if (fg < 0) return rej("U" + 32);
					hoistedPropKeyToReg.set(key, fg);
					fl.preOps.push(new FastIns(FastOp.OBJ_LOAD_F64, fg, og, sl));
				}
				hoistedPropPc.set(pc, fg);
			}
		}

		// 7) Identify loop-carried variables (written inside body AND read before being written or live across iterations!)
		//    Allocate dedicated persistent FPR/GPR for every loop-carried var + every loop-invariant scalar used in body!
		var loopCarried = new Map<Int, Bool>();
		var readBeforeWrite = [for (_ in 0...numRegs) false];
		var seenWrite = [for (_ in 0...numRegs) false];
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			var cV = opUsesCAsVreg(op) ? c : c;
			if (affineAddPc.exists(pc) && !affineUsedElsewhere.exists(ra)) {
				if (ra >= 0 && ra < numRegs && !hasInternalBranch) seenWrite[ra] = true;
				continue;
			}
			if (hoistedPropPc.exists(pc)) {
				if (ra >= 0 && ra < numRegs && !hasInternalBranch) seenWrite[ra] = true;
				continue;
			}
			inline function markRead(vr:Int) {
				if (vr >= 0 && vr < numRegs && !seenWrite[vr]) readBeforeWrite[vr] = true;
			}
			switch op {
				case IrOp.MOV | IrOp.NEG | IrOp.POS | IrOp.TO_NUM | IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
					markRead(rb);
				case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.ADD_I32 | IrOp.SUB_I32
					| IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
					markRead(rb); markRead(cV);
				case IrOp.GET_ELEM:
					var rk = c & 0xFFF;
					markRead(rb);
					if (!(affineVreg.exists(rk) && !affineUsedElsewhere.exists(rk))) markRead(rk);
				case IrOp.SET_ELEM:
					markRead(rRaObj(pc));
					if (!(affineVreg.exists(rb) && !affineUsedElsewhere.exists(rb))) markRead(rb);
					markRead(c & 0xFFF);
				case IrOp.GET_PROP:
					markRead(rb);
				case IrOp.SET_PROP:
					markRead(rRaObj(pc)); markRead(rb);
				case IrOp.CALL_METHOD | IrOp.CALL:
					var bc = builtinCalls.get(pc);
					if (bc != null) { markRead(bc.arg0); if (bc.arg1 >= 0) markRead(bc.arg1); }
				case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
					| IrOp.SEQ_JMP | IrOp.SNEQ_JMP:
					markRead(rRaObj(pc)); markRead(rb);
				case IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP:
					markRead(rRaObj(pc));
				case _:
			}
			var dst = opWriteDst(op, ra, rb);
			if (dst >= 0 && dst < numRegs && !hasInternalBranch) seenWrite[dst] = true;
		}
		// Compute which locals are actually read OUTSIDE [hdr..back] so block-scoped locals (e.g. `const dx, dy, dz, d2, mag`)
		// don't waste persistent FPRs or exitWrites!
		var liveOutside = [for (_ in 0...numRegs) false];
		for (pc in 0...n) {
			if (pc >= hdr && pc <= back) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rbAt(pc), c = cAt(pc);
			inline function mk(vr:Int) if (vr >= 0 && vr < numRegs) liveOutside[vr] = true;
			switch op {
				case IrOp.NOP | IrOp.LOOP | IrOp.LOAD_INT | IrOp.LOAD_K | IrOp.LOAD_SPEC | IrOp.LOAD_THIS | IrOp.NEW_OBJ
					| IrOp.GET_GLOB | IrOp.GET_GLOB_UNDEF | IrOp.GET_UPVAL | IrOp.THIS_FUNC | IrOp.NEW_TARGET | IrOp.REST_ARGS
					| IrOp.RET_UNDEF | IrOp.JMP | IrOp.NEW_CELL_UNINIT:
				case IrOp.MOV | IrOp.NEG | IrOp.POS | IrOp.BNOT | IrOp.LNOT | IrOp.TYPEOF | IrOp.TO_NUM | IrOp.TO_OBJ | IrOp.TO_STR
					| IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K | IrOp.GET_PROP | IrOp.GET_LEN | IrOp.GET_CELL | IrOp.FOR_IN_START:
					mk(rb);
				case IrOp.INC | IrOp.DEC | IrOp.SET_GLOB | IrOp.SET_UPVAL | IrOp.NEW_CELL | IrOp.CLOSE_LOC | IrOp.RET | IrOp.THROW
					| IrOp.JMP_T | IrOp.JMP_F | IrOp.SWITCH_INT | IrOp.FOR_OF_START:
					mk(ra);
				case IrOp.POST_INC | IrOp.POST_DEC:
					mk(rb);
				case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.POW | IrOp.BAND | IrOp.BOR | IrOp.BXOR
					| IrOp.SHL | IrOp.SAR | IrOp.SHR | IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE | IrOp.EQ | IrOp.NEQ
					| IrOp.SEQ | IrOp.SNEQ | IrOp.IN_OP | IrOp.INSTANCEOF | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.DIV_I32 | IrOp.DEL_ELEM:
					mk(rb); mk(c);
				case IrOp.GET_ELEM:
					mk(rb); mk(c & 0xFFF);
				case IrOp.SET_ELEM:
					mk(ra); mk(rb); mk(c & 0xFFF);
				case IrOp.SET_PROP | IrOp.DEF_PROP | IrOp.SET_CELL | IrOp.SET_PROTO | IrOp.APPEND_ARR | IrOp.COPY_PROPS | IrOp.DEF_METHOD:
					mk(ra); mk(rb);
				case IrOp.DEF_ARR_EL | IrOp.DEF_METHOD_COMP:
					mk(ra); mk(rb); mk(c);
				case IrOp.NEW_ARR:
					for (k in 0...c) mk(rb + k);
				case IrOp.CALL | IrOp.CALL_METHOD | IrOp.CALL_NEW:
					var nargs = c & 0xFF;
					var span = op == IrOp.CALL ? (nargs + 1) : (nargs + 2);
					for (k in 0...span) mk(rb + k);
				case IrOp.APPLY_CALL:
					mk(rb); mk(rb + 1); mk(rb + 2);
				case IrOp.CLOSURE | IrOp.GLOBAL_DECL:
					// Conservative: any local could be captured by a closure outside the loop
					for (v in 0...p.localCount) liveOutside[v] = true;
				case IrOp.FOR_IN_NEXT | IrOp.FOR_OF_NEXT:
					mk(c);
				case _:
					if (op >= IrOp.LT_JMP && op <= IrOp.NGTE_JMP) { mk(ra); mk(rb); }
					else if (op >= IrOp.LT_K_JMP && op <= IrOp.NGTE_K_JMP) { mk(ra); }
					else { for (v in 0...p.localCount) liveOutside[v] = true; }
			}
		}

		// Only real locals (`vr < p.localCount`) can be live outside a loop!
		for (v in p.localCount...numRegs) liveOutside[v] = false;

		// Any local (`vr < p.localCount`) that is written in body AND liveOutside might be read AFTER loop exit -> must be in exitWrites!
		// Any vreg that is BOTH `readBeforeWrite` AND `written` (or written inside an `if` branch and liveOutside!) is loop-carried!
		var dedicatedDstReg = new Map<Int, Int>(); // vreg -> its OWN dedicated reg (never a hoisted invariant!)
		for (vr in 0...numRegs) {
			if (vr == ivVreg) continue;
			if (!written[vr]) continue;
			if (vtype[vr] != TY_I32 && vtype[vr] != TY_F64) continue;
			if (readBeforeWrite[vr] || (hasInternalBranch && liveOutside[vr])) {
				loopCarried.set(vr, true);
				if (vtype[vr] == TY_F64) {
					var fg = allocFpr();
					if (fg < 0) return rej("U" + 33);
					vFpr.set(vr, fg);
					dedicatedDstReg.set(vr, fg);
					fl.preOps.push(new FastIns(FastOp.UNBOX_F64, fg, vr, 0));
					fl.exitWrites.push(new LiveOut(vr, fg, true));
					fl.bailWrites.push(new LiveOut(vr, fg, true));
				} else {
					var gg = allocGpr();
					if (gg < 0) return rej("U" + 34);
					vGpr.set(vr, gg);
					dedicatedDstReg.set(vr, gg);
					fl.preOps.push(new FastIns(FastOp.UNBOX_I32, gg, vr, 0));
					fl.exitWrites.push(new LiveOut(vr, gg, false));
					fl.bailWrites.push(new LiveOut(vr, gg, false));
				}
			} else if (liveOutside[vr] && !mathGlobVregs.exists(vr) && !mathFnVregs.exists(vr)) {
				if (vtype[vr] == TY_F64) {
					var fg = allocFpr();
					if (fg < 0) return rej("U" + 35);
					vFpr.set(vr, fg);
					dedicatedDstReg.set(vr, fg);
					fl.exitWrites.push(new LiveOut(vr, fg, true));
				} else if (vtype[vr] == TY_I32) {
					var gg = allocGpr();
					if (gg < 0) return rej("U" + 36);
					vGpr.set(vr, gg);
					dedicatedDstReg.set(vr, gg);
					fl.exitWrites.push(new LiveOut(vr, gg, false));
				}
			}
		}
		// Always write back `iv` on normal exit AND on bailout!
		fl.exitWrites.push(new LiveOut(ivVreg, ivG, false));
		fl.bailWrites.push(new LiveOut(ivVreg, ivG, false));

		// Unbox loop-invariant scalar F64 / I32 variables ONCE at preheader!
		for (vr in 0...numRegs) {
			if (written[vr] || !readBeforeWrite[vr]) continue;
			if (arrKinds.exists(vr) || objShapes.exists(vr)) continue;
			if (vtype[vr] == TY_F64) {
				if (!vFpr.exists(vr)) {
					var fg = allocFpr();
					if (fg < 0) return rej("U" + 37);
					vFpr.set(vr, fg);
					fl.preOps.push(new FastIns(FastOp.UNBOX_F64, fg, vr, 0));
				}
			} else if (vtype[vr] == TY_I32) {
				if (!vGpr.exists(vr)) {
					var gg = allocGpr();
					if (gg < 0) return rej("U" + 38);
					vGpr.set(vr, gg);
					fl.preOps.push(new FastIns(FastOp.UNBOX_I32, gg, vr, 0));
				}
			}
		}

		// Allocate registers for dynamic objects (e.g. `bj = bodies[j]`, sharing same GPR across MOV copies!)
		var dynObjArrSrcGpr = new Map<String, Int>();
		for (dynV => info in dynObjArrs) {
			var k = info.arrVreg + ":" + info.idxVreg + ":" + info.shapeId;
			var og = dynObjArrSrcGpr.get(k);
			if (og == null) {
				og = allocGpr();
				if (og < 0) return rej("gpr_dyn");
				dynObjArrSrcGpr.set(k, og);
			}
			objPtrGpr.set(dynV, og);
		}

		// Helper: get/allocate temp FPR or GPR for body-local temporaries (reusing dead temp slots!)
		// Compute last-use PC of every non-persistent body temp so we recycle FPR/GPR registers cleanly!
		var lastUse = [for (_ in 0...numRegs) -1];
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			var cV = opUsesCAsVreg(op) ? c : c;
			inline function u(vr:Int) if (vr >= 0 && vr < numRegs) lastUse[vr] = pc;
			switch op {
				case IrOp.MOV | IrOp.NEG | IrOp.POS | IrOp.TO_NUM | IrOp.ADD_INT | IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K | IrOp.GET_PROP: u(rb);
				case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV | IrOp.MOD | IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR: u(rb); u(cV);
				case IrOp.GET_ELEM: u(rb); u(c & 0xFFF);
				case IrOp.SET_ELEM: u(rRaObj(pc)); u(rb); u(c & 0xFFF);
				case IrOp.SET_PROP: u(rRaObj(pc)); u(rb);
				case IrOp.CALL_METHOD | IrOp.CALL:
					var bc = builtinCalls.get(pc);
					if (bc != null) { u(bc.arg0); if (bc.arg1 >= 0) u(bc.arg1); }
				case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP
					| IrOp.SEQ_JMP | IrOp.SNEQ_JMP: u(rRaObj(pc)); u(rb);
				case IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP: u(rRaObj(pc));
				case _:
			}
		}

		// Pool of persistent vs recyclable temp registers
		var fixedGprEnd = nextGpr;
		var fixedFprEnd = nextFpr;
		var tempGprOwner:Array<Int> = [for (_ in 0...MAX_GPR) -1]; // gpr -> jsVreg
		var tempFprOwner:Array<Int> = [for (_ in 0...maxFpr) -1];  // fpr -> jsVreg
		var peakGpr = nextGpr;
		var peakFpr = nextFpr;

		function expireTemps(curPc:Int) {
			for (g in fixedGprEnd...MAX_GPR) {
				var ov = tempGprOwner[g];
				if (ov >= 0 && lastUse[ov] < curPc) { tempGprOwner[g] = -1; vGpr.remove(ov); }
			}
			for (f in fixedFprEnd...maxFpr) {
				var ov = tempFprOwner[f];
				if (ov >= 0 && lastUse[ov] < curPc) { tempFprOwner[f] = -1; vFpr.remove(ov); }
			}
		}
		function getDstGpr(vr:Int, curPc:Int):Int {
			if (dedicatedDstReg.exists(vr)) {
				var dg = dedicatedDstReg.get(vr);
				vGpr.set(vr, dg);
				return dg;
			}
			if (vGpr.exists(vr)) {
				var g = vGpr.get(vr);
				if (g >= fixedGprEnd && tempGprOwner[g] == vr) return g;
			}
			expireTemps(curPc);
			for (i in fixedGprEnd...MAX_GPR) {
				if (tempGprOwner[i] < 0) {
					tempGprOwner[i] = vr;
					vGpr.set(vr, i);
					if (i + 1 > peakGpr) peakGpr = i + 1;
					return i;
				}
			}
			return -1;
		}
		function getDstFpr(vr:Int, curPc:Int):Int {
			if (dedicatedDstReg.exists(vr)) {
				var df = dedicatedDstReg.get(vr);
				vFpr.set(vr, df);
				return df;
			}
			if (vFpr.exists(vr)) {
				var f = vFpr.get(vr);
				// NEVER overwrite a preheader-hoisted invariant FPR (like bi.x / bi.mass)!
				if (f >= fixedFprEnd && tempFprOwner[f] == vr) return f;
			}
			expireTemps(curPc);
			for (i in fixedFprEnd...maxFpr) {
				if (tempFprOwner[i] < 0) {
					tempFprOwner[i] = vr;
					vFpr.set(vr, i);
					if (i + 1 > peakFpr) peakFpr = i + 1;
					return i;
				}
			}
			return -1;
		}
		// Helper: read vreg as F64 (converting from I32 into temp FPR if needed!)
		function readAsFpr(vr:Int, curPc:Int, avoidFpr:Int = -1):Int {
			var f = vFpr.get(vr);
			if (f != null) return f;
			var g = vGpr.get(vr);
			if (g != null) {
				// Convert I32 -> F64 into a scratch FPR
				expireTemps(curPc);
				for (i in fixedFprEnd...maxFpr) {
					if (tempFprOwner[i] < 0 && i != avoidFpr) {
						fl.bodyOps.push(new FastIns(FastOp.I32_TO_F64, i, g, 0));
						if (i + 1 > peakFpr) peakFpr = i + 1;
						return i;
					}
				}
			}
			return -1;
		}

		// G. Pre-scan for `OBJ_LOAD_F64` after `OBJ_STORE_F64` (e.g. `nbody`: bi.vx/vy/vz & bj.vx/vy/vz):
		//    Emit pairwise alias guard (`pObjA != pObjB`) + `GUARD_OBJ_NUM` (0 FPRs!) BEFORE the first write,
		//    then load unchecked with `OBJ_LOAD_F64_UC` at the point of use!
		var firstWritePc = -1;
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc);
			if (op == IrOp.SET_PROP || op == IrOp.SET_ELEM) { firstWritePc = pc; break; }
		}
		var preguardedObjSlots = new Map<String, Bool>(); // "objVreg:slot" -> guarded before firstWritePc
		var needGuardSlots:Array<{objVreg:Int, slot:Int, key:String}> = [];
		if (firstWritePc >= 0) {
			var writtenObjSlots = new Map<String, Bool>();
			for (pc in firstWritePc...ivStepPc) {
				if (skipBodyPc.exists(pc)) continue;
				var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = cAt(pc);
				if (op == IrOp.GET_PROP && !hoistedPropPc.exists(pc)) {
					if (vtype[ra] != TY_F64) return rej("pg_ty");
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					var key = rb + ":" + sl;
					if (writtenObjSlots.exists(key)) return rej("pg_raw");
					if (!preguardedObjSlots.exists(key)) {
						preguardedObjSlots.set(key, true);
						needGuardSlots.push({objVreg: rb, slot: sl, key: key});
					}
				} else if (op == IrOp.SET_PROP) {
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					writtenObjSlots.set(rRaObj(pc) + ":" + sl, true);
				}
			}
		}

		// Map body jump targets to local labels
		var pcToLocalLabel = new Map<Int, Int>();
		for (pc in bodyStart...ivStepPc) {
			if (skipBodyPc.exists(pc)) continue;
			var op = opAt(pc);
			if (op >= IrOp.LT_JMP && op <= IrOp.NGTE_K_JMP) {
				var tgt = cAt(pc);
				if (!pcToLocalLabel.exists(tgt)) {
					pcToLocalLabel.set(tgt, fl.numLocalLabels++);
				}
			}
		}

		// H. Emit body ops!
		var hasSideEffect = false;
		var hasMutatedLoopCarried = false;
		var emittedPreloads = false;

		for (pc in bodyStart...ivStepPc) {
			if (pcToLocalLabel.exists(pc)) {
				fl.bodyOps.push(new FastIns(FastOp.LOCAL_LABEL, pcToLocalLabel.get(pc), 0, 0));
			}
			if (skipBodyPc.exists(pc)) continue;

			// Before the VERY FIRST write in the iteration: emit alias guards (`pBi != pBj`) and `GUARD_OBJ_NUM` for post-write GET_PROP fields!
			if (pc == firstWritePc && !emittedPreloads && needGuardSlots.length > 0) {
				emittedPreloads = true;
				var objList:Array<Int> = [];
				for (ov => _ in objPtrGpr) objList.push(ov);
				for (i in 0...objList.length) {
					for (j in (i + 1)...objList.length) {
						var ga = objPtrGpr.get(objList[i]), gb = objPtrGpr.get(objList[j]);
						if (ga != gb) {
							fl.bodyOps.push(new FastIns(FastOp.GUARD_PTR_NE, ga, gb, 0));
							fl.hasInLoopBail = true;
						}
					}
				}
				for (ns in needGuardSlots) {
					var og = objPtrGpr.get(ns.objVreg);
					if (og == null) return rej("U" + 40);
					fl.bodyOps.push(new FastIns(FastOp.GUARD_OBJ_NUM, og, 0, ns.slot));
					fl.hasInLoopBail = true;
				}
			}

			var op = opAt(pc), ra = raAt(pc), rb = rRb(pc), c = rC(pc);
			var cV = opUsesCAsVreg(op) ? c : c;
			if (affineAddPc.exists(pc) && !affineUsedElsewhere.exists(ra)) continue; // folded into PTR_ADD_I32!
			if (hoistedPropPc.exists(pc)) {
				// Release any previous temp slot owned by `ra` before aliasing to the preheader-hoisted FPR!
				for (i in fixedFprEnd...maxFpr) if (tempFprOwner[i] == ra) tempFprOwner[i] = -1;
				vFpr.set(ra, hoistedPropPc.get(pc));
				continue;
			}

			switch op {
				case IrOp.NOP:

				case IrOp.MOV:
					if (ra == rb) continue;
					if (vtype[ra] == TY_F64) {
						var fa = readAsFpr(rb, pc);
						var fd = getDstFpr(ra, pc);
						if (fa < 0 || fd < 0) return rej("U41 pc=" + pc + " ra=" + ra + " rb=" + rb + " fa=" + fa + " fd=" + fd + " fixF=" + fixedFprEnd);
						if (fd != fa) fl.bodyOps.push(new FastIns(FastOp.F64_MOV, fd, fa, 0));
					} else if (vtype[ra] == TY_I32) {
						var ga = vGpr.get(rb);
						var gd = getDstGpr(ra, pc);
						if (ga == null || gd < 0) return rej("U" + 42);
						if (gd != ga) fl.bodyOps.push(new FastIns(FastOp.I32_MOV, gd, ga, 0));
					} else if (vtype[ra] == TY_OBJ && objPtrGpr.exists(rb)) {
						objPtrGpr.set(ra, objPtrGpr.get(rb));
					} else {
						return rej("U" + 43);
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.LOAD_INT:
					var gd = getDstGpr(ra, pc);
					if (gd < 0) return rej("U" + 44);
					fl.bodyOps.push(new FastIns(FastOp.LOAD_I32_K, gd, 0, c));
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.LOAD_K:
					var kv = Mem.getI64(p.consts, c * 8);
					if (vtype[ra] == TY_F64) {
						var fd = getDstFpr(ra, pc);
						if (fd < 0) return rej("U" + 45);
						fl.bodyOps.push(new FastIns(FastOp.LOAD_F64_K, fd, 0, c));
					} else {
						var gd = getDstGpr(ra, pc);
						if (gd < 0) return rej("U" + 46);
						fl.bodyOps.push(new FastIns(FastOp.LOAD_I32_K, gd, 0, Val.asInt(kv)));
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.ADD | IrOp.SUB | IrOp.MUL | IrOp.DIV:
					if (vtype[ra] == TY_F64) {
						var fa = readAsFpr(rb, pc);
						var fb = readAsFpr(cV, pc, fa);
						var fd = getDstFpr(ra, pc);
						if (fa < 0 || fb < 0 || fd < 0) return rej("b_f64_reg");
						var fop = switch op {
							case IrOp.ADD: FastOp.F64_ADD;
							case IrOp.SUB: FastOp.F64_SUB;
							case IrOp.MUL: FastOp.F64_MUL;
							case _:        FastOp.F64_DIV;
						};
						fl.bodyOps.push(new FastIns(fop, fd, fa, fb));
					} else {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("b_i32_se");
						var ga = vGpr.get(rb), gb = vGpr.get(cV);
						var gd = getDstGpr(ra, pc);
						if (ga == null || gb == null || gd < 0) return rej("b_i32_reg");
						var iop = switch op {
							case IrOp.ADD: FastOp.I32_ADD_OVF;
							case IrOp.SUB: FastOp.I32_SUB_OVF;
							case _:        FastOp.I32_MUL_OVF;
						};
						fl.bodyOps.push(new FastIns(iop, gd, ga, gb));
						fl.hasInLoopBail = true;
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.ADD_INT:
					if (vtype[ra] == TY_F64) {
						// Avoid extra constant load; just bail if needed or use LOAD_I32_K + I32_TO_F64
						return rej("U" + 47);
					} else {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("U" + 48);
						var ga = vGpr.get(rb);
						var gd = getDstGpr(ra, pc);
						if (ga == null || gd < 0) return rej("U" + 49);
						fl.bodyOps.push(new FastIns(FastOp.I32_ADDI, gd, ga, c));
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
					if (vtype[ra] != TY_F64) return rej("U" + 50);
					var fa = readAsFpr(rb, pc);
					if (fa < 0) return rej("U" + 51);
					// Allocate a temp FPR for constant
					expireTemps(pc);
					var fk = -1;
					for (i in fixedFprEnd...maxFpr) if (tempFprOwner[i] < 0 && i != fa) { fk = i; break; }
					if (fk < 0) return rej("U" + 52);
					if (fk + 1 > peakFpr) peakFpr = fk + 1;
					fl.bodyOps.push(new FastIns(FastOp.LOAD_F64_K, fk, 0, c));
					var fd = getDstFpr(ra, pc);
					if (fd < 0) return rej("U" + 53);
					var fop = op == IrOp.ADD_K ? FastOp.F64_ADD : (op == IrOp.SUB_K ? FastOp.F64_SUB : FastOp.F64_MUL);
					fl.bodyOps.push(new FastIns(fop, fd, fa, fk));
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.NEG:
					if (vtype[ra] != TY_F64) return rej("U" + 54);
					var fa = readAsFpr(rb, pc);
					var fd = getDstFpr(ra, pc);
					if (fa < 0 || fd < 0) return rej("U" + 55);
					fl.bodyOps.push(new FastIns(FastOp.F64_NEG, fd, fa, 0));
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.POS | IrOp.TO_NUM:
					if (vtype[ra] == TY_F64) {
						var fa = readAsFpr(rb, pc);
						var fd = getDstFpr(ra, pc);
						if (fa < 0 || fd < 0) return rej("U" + 56);
						if (fd != fa) fl.bodyOps.push(new FastIns(FastOp.F64_MOV, fd, fa, 0));
					} else {
						var ga = vGpr.get(rb);
						var gd = getDstGpr(ra, pc);
						if (ga == null || gd < 0) return rej("U" + 57);
						if (gd != ga) fl.bodyOps.push(new FastIns(FastOp.I32_MOV, gd, ga, 0));
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.ADD_I32 | IrOp.SUB_I32 | IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR:
					var ga = vGpr.get(rb), gb = vGpr.get(cV);
					var gd = getDstGpr(ra, pc);
					if (ga == null || gb == null || gd < 0) return rej("b_bit_reg");
					var iop = switch op {
						case IrOp.ADD_I32: FastOp.I32_ADD;
						case IrOp.SUB_I32: FastOp.I32_SUB;
						case IrOp.BAND:    FastOp.I32_BAND;
						case IrOp.BOR:     FastOp.I32_BOR;
						case IrOp.BXOR:    FastOp.I32_BXOR;
						case IrOp.SHL:     FastOp.I32_SHL;
						case _:            FastOp.I32_SAR;
					};
					fl.bodyOps.push(new FastIns(iop, gd, ga, gb));
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.MOD:
					if (hasSideEffect || hasMutatedLoopCarried) return rej("b_mod_se");
					var ga = vGpr.get(rb), gb = vGpr.get(cV);
					var gd = getDstGpr(ra, pc);
					if (ga == null || gb == null || gd < 0) return rej("b_mod_reg");
					fl.bodyOps.push(new FastIns(FastOp.I32_MOD_POS, gd, ga, gb));
					fl.hasInLoopBail = true;
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.GET_ELEM:
					if (nestedArrLoads.exists(pc)) continue; // already hoisted via GUARD_ARR_FROM_PTR in preheader!
					var rk = c & 0xFFF;
					var ndef = nestedUseDefPc.get(pc);
					var mk = ndef != null ? nestedArrLoads.get(ndef).elemKind : arrKinds.get(rb);
					var pData = ndef != null ? nestedDataGpr.get(ndef) : arrDataGpr.get(rb);
					var idxG = -1;
					var rangeProved = false;
					if ((cmpKind == 0 || cmpKind == 1) && rk == ivVreg) {
						idxG = ivG;
						rangeProved = true;
					} else if (ndef == null && (cmpKind == 0 || cmpKind == 1) && affineVreg.exists(rk)) {
						var bv = affineVreg.get(rk).baseVreg;
						var key = rb + ":" + bv;
						if (shiftedPtrGpr.exists(key)) {
							pData = shiftedPtrGpr.get(key);
							idxG = ivG;
							rangeProved = true;
						}
					}
					if (!rangeProved) {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("b_ge_se");
						var ig = vGpr.get(rk);
						var lg = ndef != null ? nestedLenGpr.get(ndef) : arrLenGpr.get(rb);
						if (ig == null || lg == null || lg < 0) return rej("b_ge_idx");
						idxG = ig;
						fl.bodyOps.push(new FastIns(FastOp.GUARD_IDX, idxG, lg, 0));
						fl.hasInLoopBail = true;
					}
					if (mk == Val.ELEM_F64 || mk == Val.ELEM_DBL || (mk == Val.ELEM_HOLEY && vtype[ra] != TY_I32)) {
						if (mk == Val.ELEM_HOLEY && (hasSideEffect || hasMutatedLoopCarried)) return rej("b_ge_h_se");
						var fd = getDstFpr(ra, pc);
						if (fd < 0) return rej("b_ge_fpr");
						fl.bodyOps.push(new FastIns(FastOp.ARR_LOAD_F64, fd, pData, idxG | (mk << 8)));
						if (mk == Val.ELEM_HOLEY) fl.hasInLoopBail = true;
					} else if (mk == Val.ELEM_INT || mk == Val.ELEM_I32 || mk == Val.ELEM_U8 || (mk == Val.ELEM_HOLEY && vtype[ra] == TY_I32)) {
						if (mk == Val.ELEM_HOLEY && (hasSideEffect || hasMutatedLoopCarried)) return rej("b_ge_h_se");
						var gd = getDstGpr(ra, pc);
						if (gd < 0) return rej("b_ge_gpr");
						fl.bodyOps.push(new FastIns(FastOp.ARR_LOAD_I32, gd, pData, idxG | (mk << 8)));
						if (mk == Val.ELEM_HOLEY) fl.hasInLoopBail = true;
					} else if (mk == Val.ELEM_VAL && dynObjArrs.exists(ra)) {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("b_ge_obj_se");
						var og = objPtrGpr.get(ra);
						var sid = dynObjArrs.get(ra).shapeId;
						fl.bodyOps.push(new FastIns(FastOp.ARR_LOAD_OBJ, og, pData, idxG | (sid << 8)));
						fl.hasInLoopBail = true;
					} else {
						return rej("b_ge_mk");
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.SET_ELEM:
					var arrV = rRaObj(pc);
					var rv = c & 0xFFF;
					var ndefS = nestedUseDefPc.get(pc);
					var mk = ndefS != null ? nestedArrLoads.get(ndefS).elemKind : arrKinds.get(arrV);
					var pData = ndefS != null ? nestedDataGpr.get(ndefS) : arrDataGpr.get(arrV);
					var idxG = -1;
					var rangeProved = false;
					if ((cmpKind == 0 || cmpKind == 1) && rb == ivVreg) {
						idxG = ivG;
						rangeProved = true;
					} else if (ndefS == null && (cmpKind == 0 || cmpKind == 1) && affineVreg.exists(rb)) {
						var bv = affineVreg.get(rb).baseVreg;
						var key = arrV + ":" + bv;
						if (shiftedPtrGpr.exists(key)) {
							pData = shiftedPtrGpr.get(key);
							idxG = ivG;
							rangeProved = true;
						}
					}
					if (!rangeProved) {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("b_se_se");
						var ig = vGpr.get(rb);
						var lg = ndefS != null ? nestedLenGpr.get(ndefS) : arrLenGpr.get(arrV);
						if (ig == null || lg == null || lg < 0) return rej("b_se_idx");
						idxG = ig;
						fl.bodyOps.push(new FastIns(FastOp.GUARD_IDX, idxG, lg, 0));
						fl.hasInLoopBail = true;
					}
					if (mk == Val.ELEM_F64 || mk == Val.ELEM_DBL || (mk == Val.ELEM_HOLEY && vtype[rv] != TY_I32)) {
						var fa = readAsFpr(rv, pc);
						if (fa < 0) return rej("b_se_fpr");
						fl.bodyOps.push(new FastIns(FastOp.ARR_STORE_F64, pData, idxG, fa | (mk << 8)));
					} else {
						var ga = vGpr.get(rv);
						if (ga == null) return rej("b_se_gpr");
						fl.bodyOps.push(new FastIns(FastOp.ARR_STORE_I32, pData, idxG, ga | (mk << 8)));
					}
					hasSideEffect = true;

				case IrOp.GET_PROP:
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					var key = rb + ":" + sl;
					var og = objPtrGpr.get(rb);
					if (og == null) return rej("b_gp_obj");
					if (preguardedObjSlots.exists(key)) {
						var fd = getDstFpr(ra, pc);
						if (fd < 0) return rej("b_gp_fpr1");
						fl.bodyOps.push(new FastIns(FastOp.OBJ_LOAD_F64_UC, fd, og, sl));
					} else {
						if (hasSideEffect || hasMutatedLoopCarried) return rej("b_gp_se");
						if (vtype[ra] == TY_F64) {
							var fd = getDstFpr(ra, pc);
							if (fd < 0) return rej("b_gp_fpr2");
							fl.bodyOps.push(new FastIns(FastOp.OBJ_LOAD_F64, fd, og, sl));
							fl.hasInLoopBail = true;
						} else if (vtype[ra] == TY_I32) {
							var gd = getDstGpr(ra, pc);
							if (gd < 0) return rej("b_gp_gpr");
							fl.bodyOps.push(new FastIns(FastOp.OBJ_LOAD_I32, gd, og, sl));
							fl.hasInLoopBail = true;
						} else {
							return rej("b_gp_ty");
						}
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.SET_PROP:
					var ic = p.propIcs.add(c * Val.PIC_SIZE);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					var og = objPtrGpr.get(rRaObj(pc));
					var fa = readAsFpr(rb, pc);
					if (og == null || fa < 0) return rej("b_sp_reg");
					fl.bodyOps.push(new FastIns(FastOp.OBJ_STORE_F64, og, sl, fa));
					hasSideEffect = true;

				case IrOp.CALL_METHOD | IrOp.CALL:
					var bc = builtinCalls.get(pc);
					if (bc == null) return rej("b_call");
					if (bc.bid == Rt.B_MATH_SQRT || bc.bid == Rt.B_MATH_ABS) {
						var fa = readAsFpr(bc.arg0, pc);
						var fd = getDstFpr(ra, pc);
						if (fa < 0 || fd < 0) return rej("b_math_fpr");
						fl.bodyOps.push(new FastIns(bc.bid == Rt.B_MATH_SQRT ? FastOp.F64_SQRT : FastOp.F64_ABS, fd, fa, 0));
					} else if (bc.bid == Rt.B_MATH_IMUL) {
						var ga = vGpr.get(bc.arg0), gb = vGpr.get(bc.arg1);
						var gd = getDstGpr(ra, pc);
						if (ga == null || gb == null || gd < 0) return rej("b_imul_gpr");
						fl.bodyOps.push(new FastIns(FastOp.I32_MUL, gd, ga, gb));
					}
					if (loopCarried.exists(ra)) hasMutatedLoopCarried = true;

				case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP:
					var lbl = pcToLocalLabel.get(c);
					var ck = if (op >= IrOp.NLT_JMP) (op - IrOp.NLT_JMP) + 4 else (op - IrOp.LT_JMP);
					var raV = rRaObj(pc);
					if (vtype[raV] == TY_F64 || vtype[rb] == TY_F64) {
						var fa = readAsFpr(raV, pc);
						var fb = readAsFpr(rb, pc, fa);
						if (fa < 0 || fb < 0) return rej("b_fcmp");
						fl.bodyOps.push(new FastIns(FastOp.F64_CMP_JMP, fa, fb, lbl | (ck << 16)));
					} else {
						var ga = vGpr.get(raV), gb = vGpr.get(rb);
						if (ga == null || gb == null) return rej("b_icmp");
						// Convert negated int cmp: NLT(4)->GE(3), NLTE(5)->GT(2), NGT(6)->LE(1), NGTE(7)->LT(0)
						var ick = ck < 4 ? ck : (3 - (ck - 4));
						fl.bodyOps.push(new FastIns(FastOp.I32_CMP_JMP, ga, gb, lbl | (ick << 16)));
					}

				case _:
					return rej("U" + 58);
			}
		}

		// Bind any local label targeting ivStepPc (e.g. `if (cond) continue;` jumping to step!)
		if (pcToLocalLabel.exists(ivStepPc)) {
			fl.bodyOps.push(new FastIns(FastOp.LOCAL_LABEL, pcToLocalLabel.get(ivStepPc), 0, 0));
		}

		fl.gprCount = peakGpr;
		fl.fprCount = peakFpr;
		// Only emit FastLoop if it actually has meaningful body ops
		if (fl.bodyOps.length == 0) return rej("U" + 59);
		return fl;
	}

	static inline function singleArrKind(kinds:Int):Int {
		if (kinds == (1 << Val.ELEM_F64)) return Val.ELEM_F64;
		if (kinds == (1 << Val.ELEM_DBL) || kinds == ((1 << Val.ELEM_INT) | (1 << Val.ELEM_DBL))) return Val.ELEM_DBL;
		if (kinds == (1 << Val.ELEM_INT)) return Val.ELEM_INT;
		if (kinds == (1 << Val.ELEM_I32)) return Val.ELEM_I32;
		if (kinds == (1 << Val.ELEM_U8))  return Val.ELEM_U8;
		if (kinds == (1 << Val.ELEM_VAL)) return Val.ELEM_VAL;
		if (kinds == (1 << Val.ELEM_HOLEY) || kinds == ((1 << Val.ELEM_INT) | (1 << Val.ELEM_HOLEY)) || kinds == ((1 << Val.ELEM_DBL) | (1 << Val.ELEM_HOLEY))) return Val.ELEM_HOLEY;
		return -1;
	}

	static inline function elemShift(kind:Int):Int {
		return switch kind {
			case Val.ELEM_F64 | Val.ELEM_DBL | Val.ELEM_VAL | Val.ELEM_HOLEY: 3;
			case Val.ELEM_INT | Val.ELEM_I32: 2;
			case _: 0;
		};
	}

	static inline function opWriteDst(op:Int, ra:Int, rb:Int):Int {
		return switch op {
			case IrOp.NOP | IrOp.LOOP | IrOp.SET_PROP | IrOp.DEF_PROP | IrOp.SET_ELEM | IrOp.SET_GLOB | IrOp.SET_UPVAL
				| IrOp.SET_CELL | IrOp.SET_PROTO | IrOp.COPY_PROPS | IrOp.APPEND_ARR | IrOp.DEF_ARR_EL
				| IrOp.DEF_METHOD | IrOp.DEF_METHOD_COMP | IrOp.GLOBAL_DECL | IrOp.THROW | IrOp.RET | IrOp.RET_UNDEF
				| IrOp.CHECK_CTOR | IrOp.SET_HOME_OBJ: -1;
			case IrOp.POST_INC | IrOp.POST_DEC: rb;
			case _:
				if (op >= IrOp.JMP && op <= IrOp.SWITCH_INT) -1 else ra;
		};
	}

	static inline function opUsesCAsVreg(op:Int):Bool {
		return (op >= IrOp.ADD && op <= IrOp.SHR) || (op >= IrOp.LT && op <= IrOp.INSTANCEOF)
			|| op == IrOp.ADD_I32 || op == IrOp.SUB_I32 || op == IrOp.DIV_I32;
	}

}
