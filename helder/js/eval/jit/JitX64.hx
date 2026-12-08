package helder.js.eval.jit;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.jit.Jit.JitCallee;

// x86_64 Baseline JIT backend (Win64 ABI + System V AMD64 ABI).
// Mirrors the ARM64 backend in Jit.hx across all 3 compilation modes:
//   - Tier 1A pure-numeric JIT (with register allocation, peepholes, and direct native calls)
//   - Tier 1B GC-safe general callback JIT (full JS semantics + OSR)
//   - Tier 1A numeric OSR (loop-header entry + clean deopt back to interpreter)
//
// Universal callee-saved GPR register map (identical across Win64 & SysV):
//   RBX = locals  (double*)
//   R12 = stack   (double*)
//   R13 = tags    (uint8_t*)   [Tier 1B: stkTags[sp] = [R13 + R15 + localCount]]
//   R14 = consts  (double*)
//   R15 = sp      (int64_t)
//   RBP = initializedMask (Tier 1A / OSR) or helpers (Tier 1B)
//
// Scratch GPRs (caller-saved on both ABIs): RAX, RCX, RDX, R8, R9, R10, R11.
// Win64 XMM6..XMM15 are callee-saved (top 8 hot locals in XMM6..XMM13, 1.0 in XMM14, 2^31 in XMM15).
class JitX64 {
	static inline var DEOPT_FLAG = 0x40000000;
	static inline var MAX_LOCALS = 64;
	static inline var MAX_STACK = 64;

	// Tier 1B helper indices (must match Jit.hx H_* constants)
	static inline var H_COPY_SLOT = 0;
	static inline var H_SWAP_SLOT = 1;
	static inline var H_PUSH_CONST = 2;
	static inline var H_PUSH_SPECIAL = 3;
	static inline var H_GET_FIELD = 4;
	static inline var H_GET_FIELD2 = 5;
	static inline var H_GET_LOC_FIELD = 6;
	static inline var H_GET_THIS_FIELD = 7;
	static inline var H_PUT_FIELD = 8;
	static inline var H_GET_ARRAY_EL = 9;
	static inline var H_GET_LOC_ARRAY_EL = 10;
	static inline var H_PUT_ARRAY_EL = 11;
	static inline var H_PUT_ARRAY_EL_LOC_NUM = 12;
	static inline var H_GET_LENGTH = 13;
	static inline var H_GET_LOC_LENGTH = 14;
	static inline var H_CALL = 15;
	static inline var H_CALL_METHOD = 16;
	static inline var H_BINOP = 17;
	static inline var H_UNOP = 18;
	static inline var H_TRUTH = 19;
	static inline var H_CMP_JUMP = 20;
	static inline var H_CMP_LOC_NUM = 21;
	static inline var H_CMP_LOC_LOC = 22;
	static inline var H_LOC_SLOW = 23;
	static inline var H_TDZ = 24;
	static inline var H_THROW = 25;
	static inline var H_STACK_PERM = 26;
	static inline var H_VAR_OP = 27;
	static inline var H_DEFINE_FIELD = 28;

	static inline function isWin64():Bool {
		return hxmc.Platform.os() == 2;
	}

	static inline function argReg(i:Int):Int {
		return if (isWin64()) {
			switch i {
				case 0: X64.RCX;
				case 1: X64.RDX;
				case 2: X64.R8;
				default: X64.R9;
			}
		} else {
			switch i {
				case 0: X64.RDI;
				case 1: X64.RSI;
				case 2: X64.RDX;
				default: X64.RCX;
			}
		};
	}

	static inline function boolProdKind(op:Int):Int {
		return switch op {
			case Op.lt: 0;
			case Op.lte: 1;
			case Op.gt: 2;
			case Op.gte: 3;
			case Op.eq | Op.strict_eq: 4;
			case Op.neq | Op.strict_neq: 5;
			case Op.push_true: 6;
			case Op.push_false: 7;
			case Op.lnot: 8;
			case Op.is_undefined | Op.is_null | Op.is_undefined_or_null: 9;
			case _: -1;
		}
	}

	static inline function isGetLoc(op:Int):Bool {
		return op == Op.get_loc || op == Op.get_loc_check;
	}

	static inline function isPutLoc(op:Int):Bool {
		return op == Op.put_loc || op == Op.put_loc_check || op == Op.put_loc_check_init;
	}

	// Exact IEEE-754 floating-point comparison & conditional jump using SSE2 ucomisd.
	static function emitCmpBranch(a:X64, lhs:Int, rhs:Int, kind:Int, jt:Bool, tgtLbl:Int):Void {
		switch kind {
			case 0: // <
				a.ucomisd(rhs, lhs);
				a.jcc(jt ? X64.CC_A : X64.CC_BE, tgtLbl);
			case 1: // <=
				a.ucomisd(rhs, lhs);
				a.jcc(jt ? X64.CC_AE : X64.CC_B, tgtLbl);
			case 2: // >
				a.ucomisd(lhs, rhs);
				a.jcc(jt ? X64.CC_A : X64.CC_BE, tgtLbl);
			case 3: // >=
				a.ucomisd(lhs, rhs);
				a.jcc(jt ? X64.CC_AE : X64.CC_B, tgtLbl);
			case 4 | 6: // === / ==
				a.ucomisd(lhs, rhs);
				if (jt) {
					var skip = a.newLabel();
					a.jcc(X64.CC_P, skip);
					a.jcc(X64.CC_E, tgtLbl);
					a.bind(skip);
				} else {
					a.jcc(X64.CC_P, tgtLbl);
					a.jcc(X64.CC_NE, tgtLbl);
				}
			case _: // !== / !=
				a.ucomisd(lhs, rhs);
				if (jt) {
					a.jcc(X64.CC_P, tgtLbl);
					a.jcc(X64.CC_NE, tgtLbl);
				} else {
					var skip = a.newLabel();
					a.jcc(X64.CC_P, skip);
					a.jcc(X64.CC_E, tgtLbl);
					a.bind(skip);
				}
		}
	}

	// Numeric truthiness branch: ucomisd(xmm, 0.0) sets ZF=1 iff xmm is +0.0, -0.0, or NaN!
	static inline function emitFalsyBranch(a:X64, xmm:Int, jumpWhenFalsy:Bool, tgtLbl:Int):Void {
		a.xorpd(X64.XMM3, X64.XMM3);
		a.ucomisd(xmm, X64.XMM3);
		a.jcc(jumpWhenFalsy ? X64.CC_E : X64.CC_NE, tgtLbl);
	}

	// dst = |src| (clobbers R10)
	static inline function emitAbsXmm(a:X64, dst:Int, src:Int):Void {
		a.movqGprFromXmm(X64.R10, src);
		a.btr64Imm(X64.R10, 63);
		a.movqXmmFromGpr(dst, X64.R10);
	}

	// dst = -src (clobbers R10)
	static inline function emitNegXmm(a:X64, dst:Int, src:Int):Void {
		a.movqGprFromXmm(X64.R10, src);
		a.btc64Imm(X64.R10, 63);
		a.movqXmmFromGpr(dst, X64.R10);
	}

	// 3-operand SSE2 arithmetic: rd = ra op rb (safe when rd == rb && rd != ra using XMM2)
	static function emitArithReg(a:X64, arithOp:Int, rd:Int, ra:Int, rb:Int):Void {
		inline function apply(dst:Int, src:Int) {
			switch arithOp {
				case Op.add: a.addsd(dst, src);
				case Op.sub: a.subsd(dst, src);
				case Op.mul: a.mulsd(dst, src);
				case Op.div: a.divsd(dst, src);
				case _:
			}
		}
		if (rd == ra) {
			apply(rd, rb);
		} else if (rd != rb) {
			a.movsdRR(rd, ra);
			apply(rd, rb);
		} else {
			a.movsdRR(X64.XMM2, ra);
			apply(X64.XMM2, rb);
			a.movsdRR(rd, X64.XMM2);
		}
	}

	// Guarded double -> int32 conversion (bails if |d| >= 2^31 or NaN). Clobbers R10 & XMM3.
	static inline function emitToInt32Guarded(a:X64, gpr:Int, xmm:Int, bailLbl:Int):Void {
		emitAbsXmm(a, X64.XMM3, xmm);
		a.ucomisd(X64.XMM3, X64.XMM15);
		a.jcc(X64.CC_P, bailLbl);
		a.jcc(X64.CC_AE, bailLbl);
		a.cvttsd2si32(gpr, xmm);
	}

	// Exact IEEE-754 a % b fast path for integer divisors with |a| < 2^31 and |b| < 2^31.
	// Preserves exact -0.0 sign and bails cleanly on non-integer b, b == 0, NaN, ±Inf, or |a| >= 2^31
	// so interpreter fmod handles non-integer divisors bit-for-bit identically.
	// Inputs: XMM0 = a, XMM1 = b. Output: XMM2 = a % b. Clobbers RAX, R10, R11, XMM3.
	static function emitMod(a:X64, bailLbl:Int):Void {
		// Guard |a| < 2^31 (rejects a = NaN, ±Inf, or huge)
		emitAbsXmm(a, X64.XMM3, X64.XMM0);
		a.ucomisd(X64.XMM3, X64.XMM15);
		a.jcc(X64.CC_P, bailLbl);
		a.jcc(X64.CC_AE, bailLbl);

		// Guard |b| < 2^31 (rejects b = NaN, ±Inf, or huge)
		emitAbsXmm(a, X64.XMM3, X64.XMM1);
		a.ucomisd(X64.XMM3, X64.XMM15);
		a.jcc(X64.CC_P, bailLbl);
		a.jcc(X64.CC_AE, bailLbl);

		// Guard b is a non-zero integer (guarantees q * b is 100% exact in IEEE-754 double)
		a.cvttsd2si32(X64.RAX, X64.XMM1);
		a.test32RR(X64.RAX, X64.RAX);
		a.jcc(X64.CC_E, bailLbl);
		a.cvtsi2sd32(X64.XMM3, X64.RAX);
		a.ucomisd(X64.XMM3, X64.XMM1);
		a.jcc(X64.CC_NE, bailLbl);

		// q = trunc(a / b); rem = a - q * b
		a.movsdRR(X64.XMM2, X64.XMM0);
		a.divsd(X64.XMM2, X64.XMM1);
		a.cvttsd2si64(X64.RAX, X64.XMM2);
		a.cvtsi2sd64(X64.XMM2, X64.RAX);
		a.mulsd(X64.XMM2, X64.XMM1);
		a.movsdRR(X64.XMM3, X64.XMM0);
		a.subsd(X64.XMM3, X64.XMM2);
		a.movsdRR(X64.XMM2, X64.XMM3);

		// Verify remainder sign matches dividend sign & preserve -0.0
		a.movqGprFromXmm(X64.R10, X64.XMM0);
		var modZero = a.newLabel();
		var modDone = a.newLabel();
		a.xorpd(X64.XMM3, X64.XMM3);
		a.ucomisd(X64.XMM2, X64.XMM3);
		a.jcc(X64.CC_E, modZero);
		a.movqGprFromXmm(X64.R11, X64.XMM2);
		a.xorRR(X64.R11, X64.R10);
		a.bt64Imm(X64.R11, 63);
		a.jcc(X64.CC_B, bailLbl); // CF=1 => sign mismatch
		a.jmp(modDone);
		a.bind(modZero);
		// +0.0, then negate if dividend sign bit is 1
		a.xorpd(X64.XMM2, X64.XMM2);
		a.bt64Imm(X64.R10, 63);
		a.jcc(X64.CC_AE, modDone); // CF=0 => +0.0
		emitNegXmm(a, X64.XMM2, X64.XMM2); // -0.0
		a.bind(modDone);
	}

	// =========================================================================
	// Tier 1A: Pure-Numeric x86_64 Baseline JIT
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, int64_t depth)
	// =========================================================================
	public static function emitTier1A(
		b:Code,
		callInfo:Null<{callTargets:Map<Int, JitCallee>, callees:Array<JitCallee>}>,
		limitConstIdx:Int,
		powFnConstIdx:Int
	):Null<Array<Int>> {
		var code = b.code;
		var localCount = b.localCount;
		var argCount = b.argCount;
		var a = new X64();
		var win = isWin64();

		// Pass 1: labels, local ref counts, and check whether code contains calls (Op.pow or Op.call)
		var pcLabels = new Map<Int, Int>();
		var localRefs = [for (_ in 0...localCount) 0];
		var hasAnyCall = callInfo != null;
		var scanPc = 0;
		while (scanPc < code.length) {
			var op = code[scanPc++];
			if (op == Op.pow || op == Op.call) hasAnyCall = true;
			switch op {
				case Op.goto_ | Op.if_false | Op.if_true:
					var t = code[scanPc];
					if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
				case Op.cmp_jump:
					var t = code[scanPc + 2];
					if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					var t = code[scanPc + 4];
					if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					localRefs[code[scanPc]]++;
					if (op == Op.cmp_loc_loc_jump) localRefs[code[scanPc + 1]]++;
				case Op.get_loc | Op.get_loc_check | Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc | Op.inc_loc | Op.dec_loc
					| Op.get_loc_add_num | Op.get_loc_sub_num:
					localRefs[code[scanPc]]++;
				case Op.add_loc_loc:
					localRefs[code[scanPc]]++;
					localRefs[code[scanPc + 1]]++;
				case _:
			}
			scanPc += Op.SIZE[op];
		}

		// Pass 2: straight-line entry block & initialization analysis
		var hasUninitAny = [for (_ in 0...localCount) false];
		var hasUninitAfterEntry = [for (_ in 0...localCount) false];
		var entryInit = [for (_ in 0...localCount) false];
		var entryEndPc = code.length;
		var scanInEntry = true;
		scanPc = 0;
		while (scanPc < code.length) {
			if (scanInEntry && pcLabels.exists(scanPc)) {
				scanInEntry = false;
				entryEndPc = scanPc;
			}
			var op = code[scanPc++];
			switch op {
				case Op.set_loc_uninitialized:
					var s = code[scanPc];
					hasUninitAny[s] = true;
					if (scanInEntry) entryInit[s] = false else hasUninitAfterEntry[s] = true;
				case Op.put_loc | Op.put_loc_check_init | Op.set_loc:
					if (scanInEntry) entryInit[code[scanPc]] = true;
				case Op.goto_ | Op.if_false | Op.if_true | Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.return_ | Op.return_undef:
					if (scanInEntry) {
						scanInEntry = false;
						entryEndPc = scanPc + Op.SIZE[op];
					}
				case _:
			}
			scanPc += Op.SIZE[op];
		}

		var paramHoisted = [for (s in 0...argCount) localRefs[s] > 0 && !hasUninitAny[s]];
		for (s in 0...argCount) {
			if (paramHoisted[s]) entryInit[s] = true;
		}
		var alwaysInit = [for (s in 0...localCount) entryInit[s] && !hasUninitAfterEntry[s]];

		// Assign top 8 hot locals to XMM6..XMM13 (on Win64 always callee-saved; on SysV only when leaf)
		var localReg = [for (_ in 0...localCount) -1];
		var regCount = 0;
		if (win || !hasAnyCall) {
			var candidates:Array<Int> = [];
			for (s in 0...localCount) {
				if (localRefs[s] > 0) candidates.push(s);
			}
			candidates.sort((x, y) -> localRefs[y] - localRefs[x]);
			regCount = candidates.length < 8 ? candidates.length : 8;
			for (i in 0...regCount) {
				localReg[candidates[i]] = X64.XMM6 + i;
			}
		}

		// Stack frame layout (after 6 GPR pushes = 48 bytes -> RSP % 16 == 8; stackSub % 16 == 8 -> RSP % 16 == 0):
		// Win64: [RSP+0..31] shadow, [RSP+32] out arg5, [RSP+40] depth, [RSP+48..] saved XMM6..(6+regCount-1) + XMM14, XMM15
		// SysV:  [RSP+0] depth (stackSub = 24)
		var winSaveRegs:Array<Int> = [];
		if (win) {
			for (i in 0...regCount) winSaveRegs.push(X64.XMM6 + i);
			winSaveRegs.push(X64.XMM14);
			winSaveRegs.push(X64.XMM15);
		}
		var stackSub = win ? (56 + winSaveRegs.length * 16) : 24;
		var depthSlotOff = win ? 40 : 0;

		var selfEntry = a.newLabel();
		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();

		// ---- Prologue ----
		a.bind(selfEntry);
		a.push(X64.RBX);
		a.push(X64.RBP);
		a.push(X64.R12);
		a.push(X64.R13);
		a.push(X64.R14);
		a.push(X64.R15);
		a.subImm(X64.RSP, stackSub);
		if (win) {
			for (i in 0...winSaveRegs.length) {
				a.movapsStore(X64.RSP, 48 + i * 16, winSaveRegs[i]);
			}
			a.movRR(X64.RBX, X64.RCX); // locals
			a.movRR(X64.R12, X64.RDX); // stack
			a.movRR(X64.R13, X64.R8);  // tags
			a.movRR(X64.R14, X64.R9);  // consts
			// Incoming 5th arg (depth) is at [entry_RSP + 40] = [RSP + stackSub + 48 + 40]
			a.movLoad64(X64.RAX, X64.RSP, stackSub + 88);
			a.movStore64(X64.RSP, depthSlotOff, X64.RAX);
		} else {
			a.movRR(X64.RBX, X64.RDI); // locals
			a.movRR(X64.R12, X64.RSI); // stack
			a.movRR(X64.R13, X64.RDX); // tags
			a.movRR(X64.R14, X64.RCX); // consts
			a.movStore64(X64.RSP, depthSlotOff, X64.R8); // depth
		}
		a.movImm32(X64.R15, 0); // sp = 0
		a.movImm32(X64.RBP, 0); // initializedMask = 0
		// XMM14 = 1.0, XMM15 = 2147483648.0
		a.movImm32(X64.RAX, 1);
		a.cvtsi2sd32(X64.XMM14, X64.RAX);
		a.movsdLoad(X64.XMM15, X64.R14, limitConstIdx * 8);

		// Load parameter locals once in the prologue; hoist tag checks for referenced params
		var curInit = [for (_ in 0...localCount) false];
		for (s in 0...argCount) {
			if (localRefs[s] == 0) continue;
			if (paramHoisted[s]) {
				a.movzx8(X64.RAX, X64.R13, s);
				a.test32RR(X64.RAX, X64.RAX);
				a.jcc(X64.CC_E, epilogueBail);
				if (localReg[s] >= 0) a.movsdLoad(localReg[s], X64.RBX, s * 8);
				curInit[s] = true;
			} else {
				a.movzx8(X64.RAX, X64.R13, s);
				a.shl64Imm(X64.RAX, s);
				a.orRR(X64.RBP, X64.RAX);
				if (localReg[s] >= 0) a.movsdLoad(localReg[s], X64.RBX, s * 8);
			}
		}

		var inEntry = true;
		inline function isKnownInit(slot:Int):Bool {
			return inEntry ? curInit[slot] : alwaysInit[slot];
		}
		inline function pushD(xmm:Int) {
			a.movsdStoreIdx(X64.R12, X64.R15, xmm, 0);
			a.addImm(X64.R15, 1);
		}
		inline function popD(xmm:Int) {
			a.subImm(X64.R15, 1);
			a.movsdLoadIdx(xmm, X64.R12, X64.R15, 0);
		}
		inline function guardLocal(slot:Int) {
			if (!isKnownInit(slot)) {
				a.bt64Imm(X64.RBP, slot);
				a.jcc(X64.CC_AE, epilogueBail); // CF=0 => bit is 0
			}
		}
		inline function markLocalNum(slot:Int) {
			if (inEntry) curInit[slot] = true;
			if (!alwaysInit[slot]) a.bts64Imm(X64.RBP, slot);
		}
		inline function clearLocalInit(slot:Int) {
			if (inEntry) curInit[slot] = false;
			if (!alwaysInit[slot]) a.btr64Imm(X64.RBP, slot);
		}
		inline function loadLocReg(slot:Int, scratchXmm:Int):Int {
			var r = localReg[slot];
			if (r >= 0) return r;
			a.movsdLoad(scratchXmm, X64.RBX, slot * 8);
			return scratchXmm;
		}

		// ---- Bytecode emission ----
		var pc = 0;
		while (pc < code.length) {
			if (inEntry && pc >= entryEndPc) inEntry = false;
			var lbl = pcLabels.get(pc);
			if (lbl != null) a.bind(lbl);

			var op0 = code[pc];
			if (op0 == Op.push_num && pc + 3 < code.length && !pcLabels.exists(pc + 2) && isPutLoc(code[pc + 2])) {
				var ci = code[pc + 1];
				var putOp = code[pc + 2];
				var dst = code[pc + 3];
				if (putOp == Op.put_loc_check) guardLocal(dst);
				var rd = localReg[dst];
				if (rd >= 0) {
					a.movsdLoad(rd, X64.R14, ci * 8);
				} else {
					a.movsdLoad(X64.XMM0, X64.R14, ci * 8);
					a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
				}
				markLocalNum(dst);
				pc += 4;
				continue;
			}
			if (isGetLoc(op0)) {
				var la = code[pc + 1];
				var p1 = pc + 2;
				if (p1 < code.length && !pcLabels.exists(p1)) {
					var op1 = code[p1];
					if (op1 == Op.return_) {
						guardLocal(la);
						var ra = loadLocReg(la, X64.XMM0);
						a.movsdStore(X64.R12, 0, ra);
						a.jmp(epilogueOk);
						pc = p1 + 1;
						continue;
					}
					if ((op1 == Op.post_inc || op1 == Op.post_dec)
						&& p1 + 3 < code.length
						&& !pcLabels.exists(p1 + 1)
						&& !pcLabels.exists(p1 + 3)
						&& isPutLoc(code[p1 + 1])
						&& code[p1 + 2] == la
						&& code[p1 + 3] == Op.drop) {
						guardLocal(la);
						var r = localReg[la];
						if (r >= 0) {
							if (op1 == Op.post_inc) a.addsd(r, X64.XMM14) else a.subsd(r, X64.XMM14);
						} else {
							a.movsdLoad(X64.XMM0, X64.RBX, la * 8);
							if (op1 == Op.post_inc) a.addsd(X64.XMM0, X64.XMM14) else a.subsd(X64.XMM0, X64.XMM14);
							a.movsdStore(X64.RBX, la * 8, X64.XMM0);
						}
						pc = p1 + 4;
						continue;
					}
					if ((op1 == Op.inc || op1 == Op.dec)
						&& p1 + 2 < code.length
						&& !pcLabels.exists(p1 + 1)
						&& isPutLoc(code[p1 + 1])
						&& code[p1 + 2] == la) {
						guardLocal(la);
						var r = localReg[la];
						if (r >= 0) {
							if (op1 == Op.inc) a.addsd(r, X64.XMM14) else a.subsd(r, X64.XMM14);
						} else {
							a.movsdLoad(X64.XMM0, X64.RBX, la * 8);
							if (op1 == Op.inc) a.addsd(X64.XMM0, X64.XMM14) else a.subsd(X64.XMM0, X64.XMM14);
							a.movsdStore(X64.RBX, la * 8, X64.XMM0);
						}
						pc = p1 + 3;
						continue;
					}
					if (isGetLoc(op1) && p1 + 2 < code.length && !pcLabels.exists(p1 + 2)) {
						var lb = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							guardLocal(lb);
							var ra = loadLocReg(la, X64.XMM0);
							var rb = loadLocReg(lb, X64.XMM1);
							emitCmpBranch(a, ra, rb, kind, jt, pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& p2 + 2 < code.length
							&& !pcLabels.exists(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							guardLocal(lb);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, X64.XMM0);
							var rb = loadLocReg(lb, X64.XMM1);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(a, op2, rd, ra, rb);
							} else {
								emitArithReg(a, op2, X64.XMM0, ra, rb);
								a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
							}
							markLocalNum(dst);
							pc = p2 + 3;
							continue;
						}
					}
					if (op1 == Op.push_num && p1 + 2 < code.length && !pcLabels.exists(p1 + 2)) {
						var ci = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							var ra = loadLocReg(la, X64.XMM0);
							a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
							emitCmpBranch(a, ra, X64.XMM1, kind, jt, pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& p2 + 2 < code.length
							&& !pcLabels.exists(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, X64.XMM0);
							a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(a, op2, rd, ra, X64.XMM1);
							} else {
								emitArithReg(a, op2, X64.XMM0, ra, X64.XMM1);
								a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
							}
							markLocalNum(dst);
							pc = p2 + 3;
							continue;
						}
					}
				}
			}

			var op = code[pc++];
			var bk = boolProdKind(op);
			if (bk >= 0) {
				var invert = false;
				while (code[pc] == Op.lnot) {
					invert = !invert;
					pc++;
				}
				var brOp = code[pc++];
				var target = code[pc++];
				var jt = (brOp == Op.if_true) != invert;
				var tgtLbl = pcLabels.get(target);
				if (bk <= 5) {
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, bk, jt, tgtLbl);
				} else if (bk == 6) {
					if (jt) a.jmp(tgtLbl);
				} else if (bk == 7) {
					if (!jt) a.jmp(tgtLbl);
				} else if (bk == 8) {
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, jt, tgtLbl);
				} else {
					a.subImm(X64.R15, 1);
					if (!jt) a.jmp(tgtLbl);
				}
				continue;
			}
			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					a.movsdLoad(X64.XMM0, X64.R14, ci * 8);
					pushD(X64.XMM0);

				case Op.get_loc | Op.get_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						pushD(r);
					} else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						pushD(X64.XMM0);
					}

				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) {
						popD(r);
					} else {
						popD(X64.XMM0);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);

				case Op.put_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						popD(r);
					} else {
						popD(X64.XMM0);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					clearLocalInit(slot);

				case Op.set_loc:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) {
						a.movsdLoadIdx(r, X64.R12, X64.R15, -8);
					} else {
						a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);

				case Op.inc_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						a.addsd(r, X64.XMM14);
					} else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						a.addsd(X64.XMM0, X64.XMM14);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}

				case Op.dec_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						a.subsd(r, X64.XMM14);
					} else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						a.subsd(X64.XMM0, X64.XMM14);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					guardLocal(dst);
					guardLocal(src);
					var rd = localReg[dst], rs = localReg[src];
					if (rd >= 0 && rs >= 0) {
						a.addsd(rd, rs);
					} else if (rd >= 0) {
						a.movsdLoad(X64.XMM1, X64.RBX, src * 8);
						a.addsd(rd, X64.XMM1);
					} else if (rs >= 0) {
						a.movsdLoad(X64.XMM0, X64.RBX, dst * 8);
						a.addsd(X64.XMM0, rs);
						a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
					} else {
						a.movsdLoad(X64.XMM0, X64.RBX, dst * 8);
						a.movsdLoad(X64.XMM1, X64.RBX, src * 8);
						a.addsd(X64.XMM0, X64.XMM1);
						a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
					}

				case Op.get_loc_add_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitArithReg(a, Op.add, X64.XMM0, rs, X64.XMM1);
					pushD(X64.XMM0);

				case Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitArithReg(a, Op.sub, X64.XMM0, rs, X64.XMM1);
					pushD(X64.XMM0);

				case Op.drop:
					a.subImm(X64.R15, 1);

				case Op.nip:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
					a.subImm(X64.R15, 1);

				case Op.nip1:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -16);
					a.subImm(X64.R15, 1);

				case Op.dup:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					pushD(X64.XMM0);

				case Op.dup1:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, 0);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);
					a.addImm(X64.R15, 1);

				case Op.dup2:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, 0);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, 8);
					a.addImm(X64.R15, 2);

				case Op.swap:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);

				case Op.rot3l:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -24);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM2, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM2, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -8);

				case Op.rot3r:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -24);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM2, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM2, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);

				case Op.add:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.addsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);

				case Op.sub:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.subsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);

				case Op.mul:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.mulsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);

				case Op.div:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.divsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);

				case Op.mod:
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitMod(a, epilogueBail);
					pushD(X64.XMM2);

				case Op.pow:
					popD(X64.XMM1); // exponent
					popD(X64.XMM0); // base
					a.movLoad64(X64.RAX, X64.R14, powFnConstIdx * 8);
					a.callReg(X64.RAX);
					if (!win) {
						a.movImm32(X64.RAX, 1);
						a.cvtsi2sd32(X64.XMM14, X64.RAX);
						a.movsdLoad(X64.XMM15, X64.R14, limitConstIdx * 8);
					}
					pushD(X64.XMM0);

				case Op.neg:
					popD(X64.XMM0);
					emitNegXmm(a, X64.XMM0, X64.XMM0);
					pushD(X64.XMM0);

				case Op.plus:
					// Already a Float64 on the numeric stack

				case Op.inc:
					popD(X64.XMM0);
					a.addsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);

				case Op.dec:
					popD(X64.XMM0);
					a.subsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);

				case Op.post_inc:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.addsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);

				case Op.post_dec:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.subsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);

				case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitToInt32Guarded(a, X64.RAX, X64.XMM0, epilogueBail);
					emitToInt32Guarded(a, X64.RCX, X64.XMM1, epilogueBail);
					switch op {
						case Op.and: a.and32(X64.RAX, X64.RCX);
						case Op.or: a.or32(X64.RAX, X64.RCX);
						case Op.xor: a.xor32(X64.RAX, X64.RCX);
						case Op.shl: a.shl32Cl(X64.RAX);
						case Op.sar: a.sar32Cl(X64.RAX);
						case Op.shr: a.shr32Cl(X64.RAX);
						case _:
					}
					if (op == Op.shr) a.cvtsi2sd64(X64.XMM0, X64.RAX) else a.cvtsi2sd32(X64.XMM0, X64.RAX);
					pushD(X64.XMM0);

				case Op.not:
					popD(X64.XMM0);
					emitToInt32Guarded(a, X64.RAX, X64.XMM0, epilogueBail);
					a.not32(X64.RAX);
					a.cvtsi2sd32(X64.XMM0, X64.RAX);
					pushD(X64.XMM0);

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, kind, jt, pcLabels.get(target));

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitCmpBranch(a, rs, X64.XMM1, kind, jt, pcLabels.get(target));

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(la);
					guardLocal(lb);
					var ra = loadLocReg(la, X64.XMM0);
					var rb = loadLocReg(lb, X64.XMM1);
					emitCmpBranch(a, ra, rb, kind, jt, pcLabels.get(target));

				case Op.if_false:
					var target = code[pc++];
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, true, pcLabels.get(target));

				case Op.if_true:
					var target = code[pc++];
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, false, pcLabels.get(target));

				case Op.goto_:
					var target = code[pc++];
					a.jmp(pcLabels.get(target));

				case Op.get_var_ref | Op.get_var_ref_check:
					pc++;
					a.addImm(X64.R15, 1);

				case Op.call:
					var callPc = pc - 1;
					var argc = code[pc++];
					var ce = callInfo != null ? callInfo.callTargets.get(callPc) : null;
					if (ce == null) {
						a.failed = true;
					} else {
						a.movLoad64(X64.RAX, X64.RSP, depthSlotOff);
						a.test32RR(X64.RAX, X64.RAX);
						a.jcc(X64.CC_E, epilogueBail);

						var r0 = argReg(0);
						var r1 = argReg(1);
						var r2 = argReg(2);
						var r3 = argReg(3);
						a.leaDisp(r0, X64.RBX, MAX_LOCALS * 8);
						a.leaDisp(r1, X64.R12, MAX_STACK * 8);
						a.leaDisp(r2, X64.R13, MAX_LOCALS);
						if (argc > 0) a.subImm(X64.R15, argc);
						for (i in 0...argc) {
							a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, i * 8);
							a.movsdStore(r0, i * 8, X64.XMM0);
							a.movStore8Imm(r2, i, 1);
						}
						for (i in argc...ce.localCount) {
							a.movStore8Imm(r2, i, 0);
						}
						if (ce.isSelf) {
							a.movRR(r3, X64.R14);
						} else {
							a.movLoad64(r3, X64.R14, ce.constsConstIdx * 8);
						}
						a.subImm(X64.RAX, 1);
						if (win) {
							a.movStore64(X64.RSP, 32, X64.RAX);
						} else {
							a.movRR(X64.R8, X64.RAX);
						}
						if (ce.isSelf) {
							a.callRel(selfEntry);
						} else {
							a.movLoad64(X64.RAX, X64.R14, ce.entryConstIdx * 8);
							a.callReg(X64.RAX);
						}
						a.test32RR(X64.RAX, X64.RAX);
						a.jcc(X64.CC_NE, epilogueBail);
						if (!win) {
							a.movImm32(X64.RAX, 1);
							a.cvtsi2sd32(X64.XMM14, X64.RAX);
							a.movsdLoad(X64.XMM15, X64.R14, limitConstIdx * 8);
						}
						a.movsdLoad(X64.XMM0, X64.R12, MAX_STACK * 8);
						a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -8);
					}

				case Op.return_:
					popD(X64.XMM0);
					a.movsdStore(X64.R12, 0, X64.XMM0);
					a.jmp(epilogueOk);

				case Op.return_undef:
					a.jmp(epilogueUndef);

				case _:
					a.failed = true;
			}
		}

		// ---- Epilogues ----
		var epilogueDone = a.newLabel();
		a.bind(epilogueUndef);
		a.movImm32(X64.RAX, 1);
		a.jmp(epilogueDone);

		a.bind(epilogueBail);
		a.movImm32(X64.RAX, -1);
		a.jmp(epilogueDone);

		a.bind(epilogueOk);
		a.movImm32(X64.RAX, 0);

		a.bind(epilogueDone);
		if (win) {
			for (i in 0...winSaveRegs.length) {
				var idx = winSaveRegs.length - 1 - i;
				a.movapsLoad(winSaveRegs[idx], X64.RSP, 48 + idx * 16);
			}
		}
		a.addImm(X64.RSP, stackSub);
		a.pop(X64.R15);
		a.pop(X64.R14);
		a.pop(X64.R13);
		a.pop(X64.R12);
		a.pop(X64.RBP);
		a.pop(X64.RBX);
		a.ret();

		return a.finish();
	}

	// =========================================================================
	// Tier 1B: GC-Safe General Baseline JIT + Tier 1B OSR (via JitCallSafe.call5 / call6)
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers [, int64_t initSp])
	// =========================================================================
	public static function emitTier1B(
		b:Code,
		entryPc:Int,
		visited:Null<Map<Int, Bool>>,
		deoptPcs:Null<Map<Int, Bool>>
	):Null<Array<Int>> {
		var isOsr = entryPc >= 0;
		var code = b.code;
		var localCount = b.localCount;
		var a = new X64();
		var win = isWin64();

		// Pass 1: collect all branch targets
		var pcLabels = new Map<Int, Int>();
		if (isOsr) pcLabels.set(entryPc, a.newLabel());
		var scanPc = 0;
		while (scanPc < code.length) {
			var opPc = scanPc;
			var op = code[scanPc++];
			if (!isOsr || (visited.exists(opPc) && !deoptPcs.exists(opPc))) {
				switch op {
					case Op.goto_ | Op.if_false | Op.if_true:
						var t = code[scanPc];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_jump:
						var t = code[scanPc + 2];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
						var t = code[scanPc + 4];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case _:
				}
			}
			scanPc += Op.SIZE[op];
		}

		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueThrow = a.newLabel();
		var epilogueDeopt = isOsr ? a.newLabel() : -1;

		// ---- Prologue ----
		// 6 pushes (48 bytes) + subImm(RSP, stackSub) -> RSP % 16 == 0
		// Win64: stackSub = 40 (32-byte shadow space + 8 alignment).
		//   Incoming arg4 (helpers) at [RSP + 40 + 48 + 40] = [RSP + 128]
		//   Incoming arg5 (initSp)  at [RSP + 40 + 48 + 48] = [RSP + 136]
		// SysV: stackSub = 8 (alignment).
		var stackSub = win ? 40 : 8;
		a.push(X64.RBX);
		a.push(X64.RBP);
		a.push(X64.R12);
		a.push(X64.R13);
		a.push(X64.R14);
		a.push(X64.R15);
		a.subImm(X64.RSP, stackSub);

		if (win) {
			a.movRR(X64.RBX, X64.RCX); // locals
			a.movRR(X64.R12, X64.RDX); // stack
			a.movRR(X64.R13, X64.R8);  // locTags (stkTags[sp] = [R13 + R15 + localCount])
			a.movRR(X64.R14, X64.R9);  // consts
			a.movLoad64(X64.RBP, X64.RSP, stackSub + 88); // helpers
			if (isOsr) a.movLoad64(X64.R15, X64.RSP, stackSub + 96) else a.movImm32(X64.R15, 0);
		} else {
			a.movRR(X64.RBX, X64.RDI); // locals
			a.movRR(X64.R12, X64.RSI); // stack
			a.movRR(X64.R13, X64.RDX); // locTags
			a.movRR(X64.R14, X64.RCX); // consts
			a.movRR(X64.RBP, X64.R8);  // helpers
			if (isOsr) a.movRR(X64.R15, X64.R9) else a.movImm32(X64.R15, 0);
		}
		if (isOsr) a.jmp(pcLabels.get(entryPc));

		inline function callHelper(helperIdx:Int) {
			a.movLoad64(X64.RAX, X64.RBP, helperIdx * 8);
			a.callReg(X64.RAX);
		}
		inline function checkThrow() {
			a.test32RR(X64.RAX, X64.RAX);
			a.jcc(X64.CC_NE, epilogueThrow);
		}
		inline function pushNumD(xmm:Int) {
			a.movsdStoreIdx(X64.R12, X64.R15, xmm, 0);
			a.movStore8SibImm(X64.R13, X64.R15, localCount, 1);
			a.addImm(X64.R15, 1);
		}
		inline function setArgImm(i:Int, v:Int) {
			a.movImm32(argReg(i), v);
		}
		inline function setArgReg(i:Int, r:Int) {
			a.movRR(argReg(i), r);
		}
		inline function setArgAdd(i:Int, base:Int, disp:Int) {
			a.leaDisp(argReg(i), base, disp);
		}

		// ---- Bytecode emission ----
		var pc = 0;
		while (pc < code.length) {
			if (isOsr && !visited.exists(pc)) {
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}
			var lbl = pcLabels.get(pc);
			if (lbl != null) a.bind(lbl);
			if (isOsr && deoptPcs.exists(pc)) {
				a.movImm32(X64.RAX, DEOPT_FLAG | (pc << 8));
				a.jmp(epilogueDeopt);
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}

			var op = code[pc++];

			// Fused comparison + branch
			var cmpKind = switch op {
				case Op.lt: 0;
				case Op.lte: 1;
				case Op.gt: 2;
				case Op.gte: 3;
				case Op.strict_eq: 4;
				case Op.strict_neq: 5;
				case Op.eq: 6;
				case Op.neq: 7;
				case _: -1;
			};
			if (cmpKind >= 0 && pc < code.length && !pcLabels.exists(pc) && (!isOsr || (visited.exists(pc) && !deoptPcs.exists(pc))) && (code[pc] == Op.if_false || code[pc] == Op.if_true)) {
				var brOp = code[pc++];
				var target = code[pc++];
				var jt = brOp == Op.if_true;
				var tgtLbl = pcLabels.get(target);
				var slowLbl = a.newLabel();
				var doneLbl = a.newLabel();
				a.subImm(X64.R15, 2);
				a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
				a.movzx8Sib(X64.R11, X64.R13, X64.R15, localCount + 1);
				a.and32(X64.R10, X64.R11);
				a.test32RR(X64.R10, X64.R10);
				a.jcc(X64.CC_E, slowLbl);
				a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
				a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, 8);
				emitCmpBranch(a, X64.XMM0, X64.XMM1, cmpKind, jt, tgtLbl);
				a.jmp(doneLbl);
				a.bind(slowLbl);
				setArgImm(0, cmpKind);
				setArgReg(1, X64.R15);
				setArgImm(2, pc);
				callHelper(H_CMP_JUMP);
				a.test32RR(X64.RAX, X64.RAX);
				a.jcc(X64.CC_S, epilogueThrow);
				a.jcc(jt ? X64.CC_NE : X64.CC_E, tgtLbl);
				a.bind(doneLbl);
				continue;
			}

			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					a.movsdLoad(X64.XMM0, X64.R14, ci * 8);
					pushNumD(X64.XMM0);

				case Op.push_const:
					var ci = code[pc++];
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					callHelper(H_PUSH_CONST);
					a.addImm(X64.R15, 1);

				case Op.undefined | Op.null_ | Op.push_false | Op.push_true | Op.push_this | Op.object:
					var sk = switch op {
						case Op.undefined: 0;
						case Op.null_: 1;
						case Op.push_false: 2;
						case Op.push_true: 3;
						case Op.object: 5;
						case _: 4;
					};
					setArgImm(0, sk);
					setArgReg(1, X64.R15);
					callHelper(H_PUSH_SPECIAL);
					a.addImm(X64.R15, 1);

				case Op.get_loc | Op.get_loc_check:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, slot);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
					pushNumD(X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					if (op == Op.get_loc_check) {
						var okLbl = a.newLabel();
						a.cmp32Imm(X64.R10, 2);
						a.jcc(X64.CC_NE, okLbl);
						setArgImm(0, slot);
						setArgImm(1, pc);
						callHelper(H_TDZ);
						a.jmp(epilogueThrow);
						a.bind(okLbl);
					}
					setArgAdd(0, X64.R15, localCount);
					setArgImm(1, slot);
					callHelper(H_COPY_SLOT);
					a.movStore8SibImm(X64.R13, X64.R15, localCount, 0);
					a.addImm(X64.R15, 1);
					a.bind(doneLbl);

				case Op.put_loc | Op.put_loc_check_init | Op.put_loc_check:
					var slot = code[pc++];
					if (op == Op.put_loc_check) {
						var okLbl = a.newLabel();
						a.movzx8(X64.R10, X64.R13, slot);
						a.cmp32Imm(X64.R10, 2);
						a.jcc(X64.CC_NE, okLbl);
						setArgImm(0, slot);
						setArgImm(1, pc);
						callHelper(H_TDZ);
						a.jmp(epilogueThrow);
						a.bind(okLbl);
					}
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subImm(X64.R15, 1);
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
					a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					a.movStore8Imm(X64.R13, slot, 1);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, slot);
					setArgAdd(1, X64.R15, localCount);
					callHelper(H_COPY_SLOT);
					a.movStore8Imm(X64.R13, slot, 0);
					a.bind(doneLbl);

				case Op.set_loc:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 1);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					a.movStore8Imm(X64.R13, slot, 1);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, slot);
					setArgAdd(1, X64.R15, localCount - 1);
					callHelper(H_COPY_SLOT);
					a.movStore8Imm(X64.R13, slot, 0);
					a.bind(doneLbl);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					a.movStore8Imm(X64.R13, slot, 2);

				case Op.get_var | Op.get_var_undef | Op.get_var_ref | Op.get_var_ref_check:
					var arg = code[pc++];
					setArgImm(0, op);
					setArgImm(1, arg);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_VAR_OP);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.put_var | Op.put_var_ref | Op.put_var_ref_check | Op.put_var_ref_check_init:
					var arg = code[pc++];
					a.subImm(X64.R15, 1);
					setArgImm(0, op);
					setArgImm(1, arg);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_VAR_OP);
					checkThrow();

				case Op.set_var_ref | Op.inc_var_ref:
					var arg = code[pc++];
					setArgImm(0, op);
					setArgImm(1, arg);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_VAR_OP);
					checkThrow();

				case Op.inc_loc | Op.dec_loc:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, slot);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
					a.movImm32(X64.RAX, 1);
					a.cvtsi2sd32(X64.XMM1, X64.RAX);
					if (op == Op.inc_loc) a.addsd(X64.XMM0, X64.XMM1) else a.subsd(X64.XMM0, X64.XMM1);
					a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, op == Op.inc_loc ? 0 : 1);
					setArgImm(1, slot);
					setArgImm(2, 0);
					setArgImm(3, pc);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.bind(doneLbl);

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, dst);
					a.movzx8(X64.R11, X64.R13, src);
					a.and32(X64.R10, X64.R11);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, dst * 8);
					a.movsdLoad(X64.XMM1, X64.RBX, src * 8);
					a.addsd(X64.XMM0, X64.XMM1);
					a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, 2);
					setArgImm(1, dst);
					setArgImm(2, src);
					setArgImm(3, pc);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.bind(doneLbl);

				case Op.get_loc_add_num | Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, slot);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					if (op == Op.get_loc_add_num) a.addsd(X64.XMM0, X64.XMM1) else a.subsd(X64.XMM0, X64.XMM1);
					pushNumD(X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, op == Op.get_loc_add_num ? 3 : 4);
					setArgImm(1, slot);
					setArgImm(2, ci);
					setArgReg(3, X64.R15);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.addImm(X64.R15, 1);
					a.bind(doneLbl);

				case Op.get_field:
					var ci = code[pc++];
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_GET_FIELD);
					checkThrow();

				case Op.get_field2:
					var ci = code[pc++];
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_GET_FIELD2);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.get_loc_field:
					var loc = code[pc++], ci = code[pc++];
					setArgImm(0, loc);
					setArgImm(1, ci);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_GET_LOC_FIELD);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.get_this_field:
					var ci = code[pc++];
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_GET_THIS_FIELD);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.put_field:
					var ci = code[pc++];
					a.subImm(X64.R15, 2);
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_PUT_FIELD);
					checkThrow();

				case Op.define_field:
					var ci = code[pc++];
					a.subImm(X64.R15, 1);
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_DEFINE_FIELD);
					checkThrow();

				case Op.get_array_el:
					a.subImm(X64.R15, 1);
					setArgReg(0, X64.R15);
					setArgImm(1, pc);
					callHelper(H_GET_ARRAY_EL);
					checkThrow();

				case Op.get_loc_array_el:
					var al = code[pc++], il = code[pc++];
					setArgImm(0, al);
					setArgImm(1, il);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_GET_LOC_ARRAY_EL);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.put_array_el:
					a.subImm(X64.R15, 3);
					setArgReg(0, X64.R15);
					setArgImm(1, pc);
					callHelper(H_PUT_ARRAY_EL);
					checkThrow();

				case Op.put_array_el_loc_num:
					var al = code[pc++], il = code[pc++], ci = code[pc++];
					setArgImm(0, al);
					setArgImm(1, il);
					setArgImm(2, ci);
					setArgImm(3, pc);
					callHelper(H_PUT_ARRAY_EL_LOC_NUM);
					checkThrow();

				case Op.get_length:
					var ci = code[pc++];
					setArgImm(0, ci);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_GET_LENGTH);
					checkThrow();

				case Op.get_loc_length:
					var loc = code[pc++], ci = code[pc++];
					setArgImm(0, loc);
					setArgImm(1, ci);
					setArgReg(2, X64.R15);
					setArgImm(3, pc);
					callHelper(H_GET_LOC_LENGTH);
					checkThrow();
					a.addImm(X64.R15, 1);

				case Op.call:
					var argc = code[pc++];
					setArgImm(0, argc);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_CALL);
					checkThrow();
					if (argc > 0) a.subImm(X64.R15, argc);

				case Op.call_method:
					var argc = code[pc++];
					setArgImm(0, argc);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_CALL_METHOD);
					checkThrow();
					a.subImm(X64.R15, argc + 1);

				case Op.add | Op.sub | Op.mul | Op.div:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 2);
					a.movzx8Sib(X64.R11, X64.R13, X64.R15, localCount - 1);
					a.and32(X64.R10, X64.R11);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					switch op {
						case Op.add: a.addsd(X64.XMM0, X64.XMM1);
						case Op.sub: a.subsd(X64.XMM0, X64.XMM1);
						case Op.mul: a.mulsd(X64.XMM0, X64.XMM1);
						case _: a.divsd(X64.XMM0, X64.XMM1);
					}
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
					a.subImm(X64.R15, 1);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_BINOP);
					checkThrow();
					a.subImm(X64.R15, 1);
					a.bind(doneLbl);

				case Op.mod | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr
					| Op.strict_eq | Op.strict_neq | Op.eq | Op.neq | Op.lt | Op.lte | Op.gt | Op.gte:
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_BINOP);
					checkThrow();
					a.subImm(X64.R15, 1);

				case Op.neg | Op.inc | Op.dec:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 1);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					if (op == Op.neg) {
						emitNegXmm(a, X64.XMM0, X64.XMM0);
					} else {
						a.movImm32(X64.RAX, 1);
						a.cvtsi2sd32(X64.XMM1, X64.RAX);
						if (op == Op.inc) a.addsd(X64.XMM0, X64.XMM1) else a.subsd(X64.XMM0, X64.XMM1);
					}
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -8);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_UNOP);
					checkThrow();
					a.bind(doneLbl);

				case Op.post_inc | Op.post_dec:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 1);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movImm32(X64.RAX, 1);
					a.cvtsi2sd32(X64.XMM1, X64.RAX);
					if (op == Op.post_inc) a.addsd(X64.XMM0, X64.XMM1) else a.subsd(X64.XMM0, X64.XMM1);
					pushNumD(X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_UNOP);
					checkThrow();
					a.addImm(X64.R15, 1);
					a.bind(doneLbl);

				case Op.plus | Op.not | Op.lnot | Op.typeof_ | Op.is_undefined | Op.is_null | Op.is_undefined_or_null:
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_UNOP);
					checkThrow();

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subImm(X64.R15, 2);
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
					a.movzx8Sib(X64.R11, X64.R13, X64.R15, localCount + 1);
					a.and32(X64.R10, X64.R11);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, 8);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, kind, jt, tgtLbl);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, kind);
					setArgReg(1, X64.R15);
					setArgImm(2, pc);
					callHelper(H_CMP_JUMP);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_S, epilogueThrow);
					a.jcc(jt ? X64.CC_NE : X64.CC_E, tgtLbl);
					a.bind(doneLbl);

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, slot);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, kind, jt, tgtLbl);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, slot);
					setArgImm(1, ci);
					setArgImm(2, kind);
					setArgImm(3, pc);
					callHelper(H_CMP_LOC_NUM);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_S, epilogueThrow);
					a.jcc(jt ? X64.CC_NE : X64.CC_E, tgtLbl);
					a.bind(doneLbl);

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8(X64.R10, X64.R13, la);
					a.movzx8(X64.R11, X64.R13, lb);
					a.and32(X64.R10, X64.R11);
					a.cmp32Imm(X64.R10, 1);
					a.jcc(X64.CC_NE, slowLbl);
					a.movsdLoad(X64.XMM0, X64.RBX, la * 8);
					a.movsdLoad(X64.XMM1, X64.RBX, lb * 8);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, kind, jt, tgtLbl);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgImm(0, la);
					setArgImm(1, lb);
					setArgImm(2, kind);
					setArgImm(3, pc);
					callHelper(H_CMP_LOC_LOC);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_S, epilogueThrow);
					a.jcc(jt ? X64.CC_NE : X64.CC_E, tgtLbl);
					a.bind(doneLbl);

				case Op.if_false:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subImm(X64.R15, 1);
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
					emitFalsyBranch(a, X64.XMM0, true, tgtLbl);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgReg(0, X64.R15);
					callHelper(H_TRUTH);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_E, tgtLbl);
					a.bind(doneLbl);

				case Op.if_true:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subImm(X64.R15, 1);
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
					emitFalsyBranch(a, X64.XMM0, false, tgtLbl);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgReg(0, X64.R15);
					callHelper(H_TRUTH);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_NE, tgtLbl);
					a.bind(doneLbl);

				case Op.goto_:
					var target = code[pc++];
					a.jmp(pcLabels.get(target));

				case Op.throw_:
					a.subImm(X64.R15, 1);
					setArgReg(0, X64.R15);
					setArgImm(1, pc);
					callHelper(H_THROW);
					a.jmp(epilogueThrow);

				case Op.drop:
					a.subImm(X64.R15, 1);

				case Op.dup:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 1);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					pushNumD(X64.XMM0);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgAdd(0, X64.R15, localCount);
					setArgAdd(1, X64.R15, localCount - 1);
					callHelper(H_COPY_SLOT);
					a.movStore8SibImm(X64.R13, X64.R15, localCount, 0);
					a.addImm(X64.R15, 1);
					a.bind(doneLbl);

				case Op.swap:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount - 2);
					a.movzx8Sib(X64.R11, X64.R13, X64.R15, localCount - 1);
					a.and32(X64.R10, X64.R11);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, slowLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -8);
					a.jmp(doneLbl);
					a.bind(slowLbl);
					setArgAdd(0, X64.R15, localCount - 2);
					setArgAdd(1, X64.R15, localCount - 1);
					callHelper(H_SWAP_SLOT);
					a.bind(doneLbl);

				case Op.nip | Op.nip1 | Op.dup1 | Op.dup2 | Op.rot3l | Op.rot3r:
					setArgImm(0, op);
					setArgReg(1, X64.R15);
					callHelper(H_STACK_PERM);
					switch op {
						case Op.nip | Op.nip1: a.subImm(X64.R15, 1);
						case Op.dup1: a.addImm(X64.R15, 1);
						case Op.dup2: a.addImm(X64.R15, 2);
						case _:
					}

				case Op.return_:
					var boxedLbl = a.newLabel();
					a.subImm(X64.R15, 1);
					a.movzx8Sib(X64.R10, X64.R13, X64.R15, localCount);
					a.test32RR(X64.R10, X64.R10);
					a.jcc(X64.CC_E, boxedLbl);
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, 0);
					a.movsdStore(X64.R12, 0, X64.XMM0);
					a.movStore8Imm(X64.R13, localCount, 1);
					a.jmp(epilogueOk);
					a.bind(boxedLbl);
					setArgImm(0, localCount);
					setArgAdd(1, X64.R15, localCount);
					callHelper(H_COPY_SLOT);
					a.movStore8Imm(X64.R13, localCount, 0);
					a.jmp(epilogueOk);

				case Op.return_undef:
					a.jmp(epilogueUndef);

				case _:
					a.failed = true;
			}
		}

		// ---- Epilogues ----
		var epilogueDone = a.newLabel();
		if (isOsr) {
			a.bind(epilogueDeopt);
			a.orRR(X64.RAX, X64.R15);
			a.jmp(epilogueDone);
		}
		a.bind(epilogueUndef);
		a.movImm32(X64.RAX, 1);
		a.jmp(epilogueDone);

		a.bind(epilogueThrow);
		a.movImm32(X64.RAX, -2);
		a.jmp(epilogueDone);

		a.bind(epilogueOk);
		a.movImm32(X64.RAX, 0);

		a.bind(epilogueDone);
		a.addImm(X64.RSP, stackSub);
		a.pop(X64.R15);
		a.pop(X64.R14);
		a.pop(X64.R13);
		a.pop(X64.R12);
		a.pop(X64.RBP);
		a.pop(X64.RBX);
		a.ret();

		return a.finish();
	}

	// =========================================================================
	// Tier 1A OSR: Numeric On-Stack Replacement (via JitCall.call6Fast)
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, int64_t depth, int64_t initSp)
	// =========================================================================
	public static function emitTier1AOsr(
		b:Code,
		entryPc:Int,
		visited:Map<Int, Int>,
		deoptPcs:Map<Int, Bool>,
		limitConstIdx:Int,
		powFnConstIdx:Int
	):Null<{bytes:Array<Int>, usedLocals:Array<Bool>}> {
		var code = b.code;
		var localCount = b.localCount;
		var a = new X64();
		var win = isWin64();

		// Pass 1: labels, local ref counts, and check for Op.pow in visited region
		var pcLabels = new Map<Int, Int>();
		pcLabels.set(entryPc, a.newLabel());
		var localRefs = [for (_ in 0...localCount) 0];
		var hasPow = false;
		var scanPc = 0;
		while (scanPc < code.length) {
			var opPc = scanPc;
			var op = code[scanPc++];
			if (visited.exists(opPc) && !deoptPcs.exists(opPc)) {
				if (op == Op.pow) hasPow = true;
				var bk = boolProdKind(op);
				if (bk >= 0) {
					while (scanPc < code.length && code[scanPc] == Op.lnot) scanPc++;
					scanPc++; // brOp
					var t = code[scanPc++];
					if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					continue;
				}
				switch op {
					case Op.goto_ | Op.if_false | Op.if_true:
						var t = code[scanPc];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_jump:
						var t = code[scanPc + 2];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
						var t = code[scanPc + 4];
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
						localRefs[code[scanPc]]++;
						if (op == Op.cmp_loc_loc_jump) localRefs[code[scanPc + 1]]++;
					case Op.get_loc | Op.get_loc_check | Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc | Op.inc_loc | Op.dec_loc
						| Op.get_loc_add_num | Op.get_loc_sub_num | Op.set_loc_uninitialized:
						localRefs[code[scanPc]]++;
					case Op.add_loc_loc:
						localRefs[code[scanPc]]++;
						localRefs[code[scanPc + 1]]++;
					case _:
				}
			}
			scanPc += Op.SIZE[op];
		}

		var localReg = [for (_ in 0...localCount) -1];
		var usedLocals = [for (s in 0...localCount) localRefs[s] > 0];
		var regCount = 0;
		if (win || !hasPow) {
			var candidates:Array<Int> = [];
			for (s in 0...localCount) {
				if (localRefs[s] > 0) candidates.push(s);
			}
			candidates.sort((x, y) -> localRefs[y] - localRefs[x]);
			regCount = candidates.length < 8 ? candidates.length : 8;
			for (i in 0...regCount) {
				localReg[candidates[i]] = X64.XMM6 + i;
			}
		}

		var winSaveRegs:Array<Int> = [];
		if (win) {
			for (i in 0...regCount) winSaveRegs.push(X64.XMM6 + i);
			winSaveRegs.push(X64.XMM14);
			winSaveRegs.push(X64.XMM15);
		}
		var stackSub = win ? (56 + winSaveRegs.length * 16) : 24;

		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();
		var epilogueDeopt = a.newLabel();

		// ---- OSR Prologue ----
		a.push(X64.RBX);
		a.push(X64.RBP);
		a.push(X64.R12);
		a.push(X64.R13);
		a.push(X64.R14);
		a.push(X64.R15);
		a.subImm(X64.RSP, stackSub);
		if (win) {
			for (i in 0...winSaveRegs.length) {
				a.movapsStore(X64.RSP, 48 + i * 16, winSaveRegs[i]);
			}
			a.movRR(X64.RBX, X64.RCX); // locals
			a.movRR(X64.R12, X64.RDX); // stack
			a.movRR(X64.R13, X64.R8);  // tags
			a.movRR(X64.R14, X64.R9);  // consts
			// arg5 (initSp) is at [RSP + stackSub + 48 + 48] = [RSP + stackSub + 96]
			a.movLoad64(X64.R15, X64.RSP, stackSub + 96);
		} else {
			a.movRR(X64.RBX, X64.RDI); // locals
			a.movRR(X64.R12, X64.RSI); // stack
			a.movRR(X64.R13, X64.RDX); // tags
			a.movRR(X64.R14, X64.RCX); // consts
			a.movRR(X64.R15, X64.R9);  // initSp
		}
		a.movImm32(X64.RBP, 0); // initializedMask = 0
		a.movImm32(X64.RAX, 1);
		a.cvtsi2sd32(X64.XMM14, X64.RAX);
		a.movsdLoad(X64.XMM15, X64.R14, limitConstIdx * 8);

		// Materialize all live referenced locals from interpreter scratch buffer into RBP mask & XMM6..XMM13
		for (s in 0...localCount) {
			if (localRefs[s] == 0) continue;
			a.movzx8(X64.RAX, X64.R13, s);
			a.shl64Imm(X64.RAX, s);
			a.orRR(X64.RBP, X64.RAX);
			if (localReg[s] >= 0) a.movsdLoad(localReg[s], X64.RBX, s * 8);
		}
		a.jmp(pcLabels.get(entryPc));

		inline function pushD(xmm:Int) {
			a.movsdStoreIdx(X64.R12, X64.R15, xmm, 0);
			a.addImm(X64.R15, 1);
		}
		inline function popD(xmm:Int) {
			a.subImm(X64.R15, 1);
			a.movsdLoadIdx(xmm, X64.R12, X64.R15, 0);
		}
		inline function guardLocal(slot:Int) {
			a.bt64Imm(X64.RBP, slot);
			a.jcc(X64.CC_AE, epilogueBail);
		}
		inline function markLocalNum(slot:Int) {
			a.bts64Imm(X64.RBP, slot);
		}
		inline function clearLocalInit(slot:Int) {
			a.btr64Imm(X64.RBP, slot);
		}
		inline function canFuseAt(p:Int):Bool {
			return p < code.length && !pcLabels.exists(p) && visited.exists(p) && !deoptPcs.exists(p);
		}
		inline function loadLocReg(slot:Int, scratchXmm:Int):Int {
			var r = localReg[slot];
			if (r >= 0) return r;
			a.movsdLoad(scratchXmm, X64.RBX, slot * 8);
			return scratchXmm;
		}

		// ---- Bytecode emission for visited region ----
		var pc = 0;
		while (pc < code.length) {
			if (!visited.exists(pc)) {
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}
			var lbl = pcLabels.get(pc);
			if (lbl != null) a.bind(lbl);
			if (deoptPcs.exists(pc)) {
				a.movImm32(X64.RAX, DEOPT_FLAG | (pc << 8));
				a.jmp(epilogueDeopt);
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}

			var op0 = code[pc];
			if (op0 == Op.push_num && canFuseAt(pc + 2) && isPutLoc(code[pc + 2])) {
				var ci = code[pc + 1];
				var putOp = code[pc + 2];
				var dst = code[pc + 3];
				if (putOp == Op.put_loc_check) guardLocal(dst);
				var rd = localReg[dst];
				if (rd >= 0) {
					a.movsdLoad(rd, X64.R14, ci * 8);
				} else {
					a.movsdLoad(X64.XMM0, X64.R14, ci * 8);
					a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
				}
				markLocalNum(dst);
				pc += 4;
				continue;
			}
			if (isGetLoc(op0)) {
				var la = code[pc + 1];
				var p1 = pc + 2;
				if (canFuseAt(p1)) {
					var op1 = code[p1];
					if (op1 == Op.return_) {
						guardLocal(la);
						var ra = loadLocReg(la, X64.XMM0);
						a.movsdStore(X64.R12, 0, ra);
						a.jmp(epilogueOk);
						pc = p1 + 1;
						continue;
					}
					if ((op1 == Op.post_inc || op1 == Op.post_dec)
						&& canFuseAt(p1 + 1)
						&& canFuseAt(p1 + 3)
						&& isPutLoc(code[p1 + 1])
						&& code[p1 + 2] == la
						&& code[p1 + 3] == Op.drop) {
						guardLocal(la);
						var r = localReg[la];
						if (r >= 0) {
							if (op1 == Op.post_inc) a.addsd(r, X64.XMM14) else a.subsd(r, X64.XMM14);
						} else {
							a.movsdLoad(X64.XMM0, X64.RBX, la * 8);
							if (op1 == Op.post_inc) a.addsd(X64.XMM0, X64.XMM14) else a.subsd(X64.XMM0, X64.XMM14);
							a.movsdStore(X64.RBX, la * 8, X64.XMM0);
						}
						pc = p1 + 4;
						continue;
					}
					if ((op1 == Op.inc || op1 == Op.dec)
						&& canFuseAt(p1 + 1)
						&& isPutLoc(code[p1 + 1])
						&& code[p1 + 2] == la) {
						guardLocal(la);
						var r = localReg[la];
						if (r >= 0) {
							if (op1 == Op.inc) a.addsd(r, X64.XMM14) else a.subsd(r, X64.XMM14);
						} else {
							a.movsdLoad(X64.XMM0, X64.RBX, la * 8);
							if (op1 == Op.inc) a.addsd(X64.XMM0, X64.XMM14) else a.subsd(X64.XMM0, X64.XMM14);
							a.movsdStore(X64.RBX, la * 8, X64.XMM0);
						}
						pc = p1 + 3;
						continue;
					}
					if (isGetLoc(op1) && canFuseAt(p1 + 2)) {
						var lb = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							guardLocal(lb);
							var ra = loadLocReg(la, X64.XMM0);
							var rb = loadLocReg(lb, X64.XMM1);
							emitCmpBranch(a, ra, rb, kind, jt, pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& canFuseAt(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							guardLocal(lb);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, X64.XMM0);
							var rb = loadLocReg(lb, X64.XMM1);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(a, op2, rd, ra, rb);
							} else {
								emitArithReg(a, op2, X64.XMM0, ra, rb);
								a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
							}
							markLocalNum(dst);
							pc = p2 + 3;
							continue;
						}
					}
					if (op1 == Op.push_num && canFuseAt(p1 + 2)) {
						var ci = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							var ra = loadLocReg(la, X64.XMM0);
							a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
							emitCmpBranch(a, ra, X64.XMM1, kind, jt, pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& canFuseAt(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, X64.XMM0);
							a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(a, op2, rd, ra, X64.XMM1);
							} else {
								emitArithReg(a, op2, X64.XMM0, ra, X64.XMM1);
								a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
							}
							markLocalNum(dst);
							pc = p2 + 3;
							continue;
						}
					}
				}
			}

			var op = code[pc++];
			var bk = boolProdKind(op);
			if (bk >= 0) {
				var invert = false;
				while (code[pc] == Op.lnot) {
					invert = !invert;
					pc++;
				}
				var brOp = code[pc++];
				var target = code[pc++];
				var jt = (brOp == Op.if_true) != invert;
				var tgtLbl = pcLabels.get(target);
				if (bk <= 5) {
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, bk, jt, tgtLbl);
				} else if (bk == 6) {
					if (jt) a.jmp(tgtLbl);
				} else if (bk == 7) {
					if (!jt) a.jmp(tgtLbl);
				} else if (bk == 8) {
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, jt, tgtLbl);
				} else {
					a.subImm(X64.R15, 1);
					if (!jt) a.jmp(tgtLbl);
				}
				continue;
			}
			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];
				case Op.push_num:
					var ci = code[pc++];
					a.movsdLoad(X64.XMM0, X64.R14, ci * 8);
					pushD(X64.XMM0);
				case Op.get_loc | Op.get_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) pushD(r) else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						pushD(X64.XMM0);
					}
				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) popD(r) else {
						popD(X64.XMM0);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);
				case Op.put_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) popD(r) else {
						popD(X64.XMM0);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);
				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					clearLocalInit(slot);
				case Op.set_loc:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) a.movsdLoadIdx(r, X64.R12, X64.R15, -8) else {
						a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
					markLocalNum(slot);
				case Op.inc_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) a.addsd(r, X64.XMM14) else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						a.addsd(X64.XMM0, X64.XMM14);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
				case Op.dec_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) a.subsd(r, X64.XMM14) else {
						a.movsdLoad(X64.XMM0, X64.RBX, slot * 8);
						a.subsd(X64.XMM0, X64.XMM14);
						a.movsdStore(X64.RBX, slot * 8, X64.XMM0);
					}
				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					guardLocal(dst);
					guardLocal(src);
					var rd = localReg[dst], rs = localReg[src];
					if (rd >= 0 && rs >= 0) {
						a.addsd(rd, rs);
					} else if (rd >= 0) {
						a.movsdLoad(X64.XMM1, X64.RBX, src * 8);
						a.addsd(rd, X64.XMM1);
					} else if (rs >= 0) {
						a.movsdLoad(X64.XMM0, X64.RBX, dst * 8);
						a.addsd(X64.XMM0, rs);
						a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
					} else {
						a.movsdLoad(X64.XMM0, X64.RBX, dst * 8);
						a.movsdLoad(X64.XMM1, X64.RBX, src * 8);
						a.addsd(X64.XMM0, X64.XMM1);
						a.movsdStore(X64.RBX, dst * 8, X64.XMM0);
					}
				case Op.get_loc_add_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitArithReg(a, Op.add, X64.XMM0, rs, X64.XMM1);
					pushD(X64.XMM0);
				case Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitArithReg(a, Op.sub, X64.XMM0, rs, X64.XMM1);
					pushD(X64.XMM0);
				case Op.drop:
					a.subImm(X64.R15, 1);
				case Op.nip:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
					a.subImm(X64.R15, 1);
				case Op.nip1:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -16);
					a.subImm(X64.R15, 1);
				case Op.dup:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					pushD(X64.XMM0);
				case Op.dup1:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, 0);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);
					a.addImm(X64.R15, 1);
				case Op.dup2:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, 0);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, 8);
					a.addImm(X64.R15, 2);
				case Op.swap:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
				case Op.rot3l:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -24);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM2, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM2, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -8);
				case Op.rot3r:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -24);
					a.movsdLoadIdx(X64.XMM1, X64.R12, X64.R15, -16);
					a.movsdLoadIdx(X64.XMM2, X64.R12, X64.R15, -8);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM2, -24);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM0, -16);
					a.movsdStoreIdx(X64.R12, X64.R15, X64.XMM1, -8);
				case Op.add:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.addsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);
				case Op.sub:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.subsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);
				case Op.mul:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.mulsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);
				case Op.div:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.divsd(X64.XMM0, X64.XMM1);
					pushD(X64.XMM0);
				case Op.mod:
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitMod(a, epilogueBail);
					pushD(X64.XMM2);
				case Op.pow:
					popD(X64.XMM1);
					popD(X64.XMM0);
					a.movLoad64(X64.RAX, X64.R14, powFnConstIdx * 8);
					a.callReg(X64.RAX);
					if (!win) {
						a.movImm32(X64.RAX, 1);
						a.cvtsi2sd32(X64.XMM14, X64.RAX);
						a.movsdLoad(X64.XMM15, X64.R14, limitConstIdx * 8);
					}
					pushD(X64.XMM0);
				case Op.neg:
					popD(X64.XMM0);
					emitNegXmm(a, X64.XMM0, X64.XMM0);
					pushD(X64.XMM0);
				case Op.plus:
				case Op.inc:
					popD(X64.XMM0);
					a.addsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);
				case Op.dec:
					popD(X64.XMM0);
					a.subsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);
				case Op.post_inc:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.addsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);
				case Op.post_dec:
					a.movsdLoadIdx(X64.XMM0, X64.R12, X64.R15, -8);
					a.subsd(X64.XMM0, X64.XMM14);
					pushD(X64.XMM0);
				case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitToInt32Guarded(a, X64.RAX, X64.XMM0, epilogueBail);
					emitToInt32Guarded(a, X64.RCX, X64.XMM1, epilogueBail);
					switch op {
						case Op.and: a.and32(X64.RAX, X64.RCX);
						case Op.or: a.or32(X64.RAX, X64.RCX);
						case Op.xor: a.xor32(X64.RAX, X64.RCX);
						case Op.shl: a.shl32Cl(X64.RAX);
						case Op.sar: a.sar32Cl(X64.RAX);
						case Op.shr: a.shr32Cl(X64.RAX);
						case _:
					}
					if (op == Op.shr) a.cvtsi2sd64(X64.XMM0, X64.RAX) else a.cvtsi2sd32(X64.XMM0, X64.RAX);
					pushD(X64.XMM0);
				case Op.not:
					popD(X64.XMM0);
					emitToInt32Guarded(a, X64.RAX, X64.XMM0, epilogueBail);
					a.not32(X64.RAX);
					a.cvtsi2sd32(X64.XMM0, X64.RAX);
					pushD(X64.XMM0);
				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					popD(X64.XMM1);
					popD(X64.XMM0);
					emitCmpBranch(a, X64.XMM0, X64.XMM1, kind, jt, pcLabels.get(target));
				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, X64.XMM0);
					a.movsdLoad(X64.XMM1, X64.R14, ci * 8);
					emitCmpBranch(a, rs, X64.XMM1, kind, jt, pcLabels.get(target));
				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(la);
					guardLocal(lb);
					var ra = loadLocReg(la, X64.XMM0);
					var rb = loadLocReg(lb, X64.XMM1);
					emitCmpBranch(a, ra, rb, kind, jt, pcLabels.get(target));
				case Op.if_false:
					var target = code[pc++];
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, true, pcLabels.get(target));
				case Op.if_true:
					var target = code[pc++];
					popD(X64.XMM0);
					emitFalsyBranch(a, X64.XMM0, false, pcLabels.get(target));
				case Op.goto_:
					var target = code[pc++];
					a.jmp(pcLabels.get(target));
				case Op.return_:
					popD(X64.XMM0);
					a.movsdStore(X64.R12, 0, X64.XMM0);
					a.jmp(epilogueOk);
				case Op.return_undef:
					a.jmp(epilogueUndef);
				case _:
					a.failed = true;
			}
		}

		// ---- Epilogues ----
		var epilogueDone = a.newLabel();
		a.bind(epilogueDeopt);
		for (s in 0...localCount) {
			if (localReg[s] >= 0) a.movsdStore(X64.RBX, s * 8, localReg[s]);
		}
		a.movStore64(X64.R12, MAX_STACK * 8, X64.RBP);
		a.orRR(X64.RAX, X64.R15);
		a.jmp(epilogueDone);

		a.bind(epilogueUndef);
		a.movImm32(X64.RAX, 1);
		a.jmp(epilogueDone);

		a.bind(epilogueBail);
		a.movImm32(X64.RAX, -1);
		a.jmp(epilogueDone);

		a.bind(epilogueOk);
		a.movImm32(X64.RAX, 0);

		a.bind(epilogueDone);
		if (win) {
			for (i in 0...winSaveRegs.length) {
				var idx = winSaveRegs.length - 1 - i;
				a.movapsLoad(winSaveRegs[idx], X64.RSP, 48 + idx * 16);
			}
		}
		a.addImm(X64.RSP, stackSub);
		a.pop(X64.R15);
		a.pop(X64.R14);
		a.pop(X64.R13);
		a.pop(X64.R12);
		a.pop(X64.RBP);
		a.pop(X64.RBX);
		a.ret();

		var bytes = a.finish();
		if (bytes == null) return null;
		return {bytes: bytes, usedLocals: usedLocals};
	}
}
#end
