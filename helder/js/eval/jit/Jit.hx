package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.eval.Def;
import helder.js.eval.Op;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import helder.js.eval.jit.JitMem.JitCall;
import helder.js.eval.jit.JitMem.LibM;
import hxmc.I64;
import hxmc.unsafe.Callback;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.UInt8;

@:hxmc.unsafe
class JitCompiled {
	public final entry:Ptr;
	public final consts:Ptr;
	public final localCount:Int;
	public final maxStack:Int;
	public final constCount:Int;

	public function new(entry:Ptr, consts:Ptr, localCount:Int, maxStack:Int, constCount:Int) {
		this.entry = entry;
		this.consts = consts;
		this.localCount = localCount;
		this.maxStack = maxStack;
		this.constCount = constCount;
	}
}

// Safe ARM64 Baseline JIT for hot pure-numeric JS functions and loops.
//
// Safety guarantees:
//   1. Strict W^X (MAP_JIT + pthread_jit_write_protect_np try/finally + sys_icache_invalidate).
//   2. Zero GC pointers in JIT registers/stack: operates strictly on off-heap C double[]/uint8_t[]
//      scratch buffers (no allocations, no GC safepoints, no heap mutations).
//   3. Zero side effects before return: any runtime guard failure (uninitialized local,
//      ToInt32 overflow/NaN, non-numeric arg) returns < 0 and cleanly falls back to Run.hx at pc = 0.
@:hxmc.unsafe(gc)
class Jit {
	public static var enabled = true;
	// Number of calls before attempting tier-up compilation.
	public static var threshold = 32;
	public static var compiledCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;

	static inline var MAX_LOCALS = 64;
	static inline var MAX_STACK = 64;
	static inline var MAX_BC_LEN = 2048;

	// Reusable off-heap scratch buffers for single-threaded JS execution
	// (allocated once via LibC.malloc; never traced by hxmc GC).
	static var scratchLocals:Ptr = Ptr.nil();
	static var scratchStack:Ptr = Ptr.nil();
	static var scratchTags:Ptr = Ptr.nil();
	static var inUse = false;

	// Pure IEEE-754 JS exponentiation helper (zero GC, @:hxmc.noGc-safe for @:hxmc.fast JIT calls).
	@:hxmc.callback @:hxmc.noGc static function jsPow(a:Float, b:Float):Float {
		if (b != b) return b; // NaN exponent -> NaN
		if (b == 0.0) return 1.0; // x ** ±0 === 1 (even for NaN)
		if ((a == 1.0 || a == -1.0) && ((b - b) != 0.0)) return b - b; // (±1) ** ±Infinity -> NaN
		return LibM.pow(a, b);
	}

	static function ensureScratch():Bool {
		if (!scratchLocals.isNull()) return true;
		scratchLocals = JitMem.allocOffHeap(MAX_LOCALS * 8);
		scratchStack = JitMem.allocOffHeap(MAX_STACK * 8);
		scratchTags = JitMem.allocOffHeap(MAX_LOCALS);
		return !scratchLocals.isNull() && !scratchStack.isNull() && !scratchTags.isNull();
	}

	// Execute a compiled function if all arguments are numbers; returns:
	//   true  -> `outVal` / `outUndef` holds the exact JS return value
	//   false -> caller must execute normally in the interpreter
	public static var outNum:Float = 0.0;
	public static var outUndef:Bool = false;

	public static function tryRun(b:Code, fromN:Vector<Float>, fromT:Vector<Bool>, at:Int, argc:Int):Bool {
		if (!enabled || inUse) return false;
		var state = b.jitState;
		if (state < 0) return false;
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits < threshold) return false;
			var comp = compile(b);
			if (comp == null) {
				b.jitState = -1;
				return false;
			}
			b.jitEntry = comp;
			b.jitState = 1;
		}
		var comp:JitCompiled = cast b.jitEntry;
		if (comp == null || !ensureScratch()) return false;

		var given = argc < b.argCount ? argc : b.argCount;
		for (i in 0...given) {
			if (!fromT[at + i]) return false;
		}

		var locF:Ptr<Float> = scratchLocals.raw();
		var tagsU:Ptr<UInt8> = scratchTags.raw();
		for (i in 0...given) {
			locF[i] = fromN[at + i];
			tagsU[i] = 1;
		}
		for (i in given...comp.localCount) {
			tagsU[i] = 0;
		}

		inUse = true;
		var status:I64 = JitCall.call4(comp.entry, scratchLocals, scratchStack, scratchTags, comp.consts);
		inUse = false;

		if (status == (0 : I64)) {
			var stkF:Ptr<Float> = scratchStack.raw();
			outNum = stkF[0];
			outUndef = false;
			return true;
		}
		if (status == (1 : I64)) {
			outUndef = true;
			return true;
		}
		bailoutCount++;
		return false;
	}

	// Execute a compiled function from boxed Haxe/JS arguments (for Run.call / host callbacks).
	public static function tryRunArgs(b:Code, args:Array<Dynamic>):Bool {
		if (!enabled || inUse) return false;
		var state = b.jitState;
		if (state < 0) return false;
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits < threshold) return false;
			var comp = compile(b);
			if (comp == null) {
				b.jitState = -1;
				return false;
			}
			b.jitEntry = comp;
			b.jitState = 1;
		}
		var comp:JitCompiled = cast b.jitEntry;
		if (comp == null || !ensureScratch()) return false;

		var argc = args != null ? args.length : 0;
		var given = argc < b.argCount ? argc : b.argCount;
		for (i in 0...given) {
			if (!Std.isOfType(args[i], Float)) return false;
		}

		var locF:Ptr<Float> = scratchLocals.raw();
		var tagsU:Ptr<UInt8> = scratchTags.raw();
		for (i in 0...given) {
			locF[i] = (args[i] : Float);
			tagsU[i] = 1;
		}
		for (i in given...comp.localCount) {
			tagsU[i] = 0;
		}

		inUse = true;
		var status:I64 = JitCall.call4(comp.entry, scratchLocals, scratchStack, scratchTags, comp.consts);
		inUse = false;

		if (status == (0 : I64)) {
			var stkF:Ptr<Float> = scratchStack.raw();
			outNum = stkF[0];
			outUndef = false;
			return true;
		}
		if (status == (1 : I64)) {
			outUndef = true;
			return true;
		}
		bailoutCount++;
		return false;
	}

	public static function canCompile(b:Code):Bool {
		if (!enabled || !JitMem.isAvailable()) return false;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return false;
		if (b.localCount > MAX_LOCALS || b.maxStack > MAX_STACK) return false;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN) return false;
		var pairedBranches:Array<Int> = null;
		var pc = 0;
		while (pc < code.length) {
			var op = code[pc++];
			if (boolProdKind(op) >= 0) {
				// Only allow boolean-producing ops when immediately consumed (after optional lnot)
				// by if_false/if_true, so a JS Boolean is never materialized as a Float64 on the stack.
				if (pairedBranches == null) pairedBranches = [];
				while (pc < code.length && code[pc] == Op.lnot) {
					pairedBranches.push(pc);
					pc++;
				}
				if (pc >= code.length) return false;
				var nextOp = code[pc];
				if (nextOp != Op.if_false && nextOp != Op.if_true) return false;
				pairedBranches.push(pc);
				pc += 1 + Op.SIZE[nextOp];
				continue;
			}
			if (!isSupported(op)) return false;
			pc += Op.SIZE[op];
		}
		if (pairedBranches != null) {
			// Verify no branch jumps directly into the middle of a fused bool + if_false/if_true pair.
			var p = 0;
			while (p < code.length) {
				var op = code[p++];
				var t = switch op {
					case Op.goto_ | Op.if_false | Op.if_true: code[p];
					case Op.cmp_jump: code[p + 2];
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: code[p + 4];
					case _: -1;
				};
				if (t >= 0 && pairedBranches.indexOf(t) >= 0) return false;
				p += Op.SIZE[op];
			}
		}
		return true;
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

	static function isSupported(op:Int):Bool {
		return switch op {
			case Op.push_num | Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized | Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.inc_loc | Op.dec_loc | Op.add_loc_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.drop | Op.nip | Op.nip1 | Op.dup | Op.dup1 | Op.dup2 | Op.swap | Op.rot3l | Op.rot3r
				| Op.add | Op.sub | Op.mul | Op.div | Op.mod | Op.pow | Op.neg | Op.plus | Op.inc | Op.dec | Op.post_inc | Op.post_dec
				| Op.and | Op.or | Op.xor | Op.not | Op.shl | Op.sar | Op.shr
				| Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.if_false | Op.if_true | Op.goto_
				| Op.return_ | Op.return_undef | Op.nop | Op.line_num:
				true;
			case _:
				false;
		}
	}

	static inline function cmpCond(kind:Int, jumpWhenTrue:Bool):Int {
		var base = switch kind {
			case 0: Arm64.COND_MI; // <  (false for NaN)
			case 1: Arm64.COND_LS; // <= (false for NaN)
			case 2: Arm64.COND_GT; // >  (false for NaN)
			case 3: Arm64.COND_GE; // >= (false for NaN)
			case 4: Arm64.COND_EQ; // == (false for NaN)
			case _: Arm64.COND_NE; // != (true for NaN)
		};
		return jumpWhenTrue ? base : (base ^ 1);
	}

	public static function compile(b:Code):Null<JitCompiled> {
		if (!canCompile(b)) return null;
		var code = b.code;
		var numConsts = b.numConsts;
		var nConsts = numConsts != null ? numConsts.length : 0;

		// Allocate off-heap constants array: [numConsts..., 2147483648.0, &jsPow]
		var limitConstIdx = nConsts;
		var powFnConstIdx = nConsts + 1;
		var constBuf = JitMem.allocOffHeap((nConsts + 2) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nConsts) constF[i] = numConsts[i];
		constF[limitConstIdx] = 2147483648.0;
		var constP:Ptr<Ptr> = constBuf.raw();
		constP[powFnConstIdx] = Callback.addr(jsPow);

		var a = new Arm64();
		var localCount = b.localCount;
		var argCount = b.argCount;

		// Pass 1: pre-create labels for every branch target and count local references
		var pcLabels = new Map<Int, Int>();
		var localRefs = [for (_ in 0...localCount) 0];
		var scanPc = 0;
		while (scanPc < code.length) {
			var op = code[scanPc++];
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

		// Referenced parameters with no TDZ uninit are checked once in the prologue
		var paramHoisted = [for (s in 0...argCount) localRefs[s] > 0 && !hasUninitAny[s]];
		for (s in 0...argCount) {
			if (paramHoisted[s]) entryInit[s] = true;
		}
		var alwaysInit = [for (s in 0...localCount) entryInit[s] && !hasUninitAfterEntry[s]];

		// Assign top 8 most-referenced locals to callee-saved FP registers D8..D15
		var localReg = [for (_ in 0...localCount) -1];
		var candidates:Array<Int> = [];
		for (s in 0...localCount) {
			if (localRefs[s] > 0) candidates.push(s);
		}
		candidates.sort((x, y) -> localRefs[y] - localRefs[x]);
		var regCount = candidates.length < 8 ? candidates.length : 8;
		for (i in 0...regCount) {
			localReg[candidates[i]] = Arm64.D8 + i;
		}
		var fpPairs = (regCount + 1) >> 1;
		var frameSize = 64 + fpPairs * 16;

		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();

		// ---- Prologue ----
		// Save x29, x30, x19..x24, and used callee-saved FP pairs D8..D15 (16-byte aligned)
		a.stpPre(Arm64.X29, Arm64.X30, -frameSize);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);
		for (p in 0...fpPairs) {
			a.stpDOff(Arm64.D8 + p * 2, Arm64.D8 + p * 2 + 1, 64 + p * 16);
		}

		a.movX(Arm64.X19, Arm64.X0); // locals (double*)
		a.movX(Arm64.X20, Arm64.X1); // stack  (double*)
		a.movX(Arm64.X21, Arm64.X2); // tags   (uint8_t*)
		a.movX(Arm64.X22, Arm64.X3); // consts (double*)
		a.movzX(Arm64.X23, 0);       // sp = 0
		a.movzX(Arm64.X24, 0);       // initializedMask = 0 (64-bit bitmask of initialized locals)
		a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx); // D5 = 2147483648.0 (for ToInt32 & mod guard)
		a.fmovOne(Arm64.D4);         // D4 = 1.0 (for inc/dec)

		// Load parameter locals once in the prologue; hoist tag checks for referenced params
		var curInit = [for (_ in 0...localCount) false];
		for (s in 0...argCount) {
			if (localRefs[s] == 0) continue;
			if (paramHoisted[s]) {
				a.ldrb(Arm64.X9, Arm64.X21, s);
				a.cbzW(Arm64.X9, epilogueBail);
				if (localReg[s] >= 0) a.ldrD(localReg[s], Arm64.X19, s);
				curInit[s] = true;
			} else {
				a.ldrb(Arm64.X9, Arm64.X21, s);
				a.orrXShift(Arm64.X24, Arm64.X24, Arm64.X9, s);
				if (localReg[s] >= 0) a.ldrD(localReg[s], Arm64.X19, s);
			}
		}

		var inEntry = true;
		inline function isKnownInit(slot:Int):Bool {
			return inEntry ? curInit[slot] : alwaysInit[slot];
		}
		inline function pushD(dReg:Int) {
			a.strDIdx(dReg, Arm64.X20, Arm64.X23);
			a.addXImm(Arm64.X23, Arm64.X23, 1);
		}
		inline function popD(dReg:Int) {
			a.subXImm(Arm64.X23, Arm64.X23, 1);
			a.ldrDIdx(dReg, Arm64.X20, Arm64.X23);
		}
		inline function guardLocal(slot:Int) {
			if (!isKnownInit(slot)) {
				a.tbzX(Arm64.X24, slot, epilogueBail);
			}
		}
		inline function markLocalNum(slot:Int) {
			if (inEntry) curInit[slot] = true;
			if (!alwaysInit[slot]) {
				a.orrXBit(Arm64.X24, Arm64.X24, slot);
			}
		}
		inline function clearLocalInit(slot:Int) {
			if (inEntry) curInit[slot] = false;
			if (!alwaysInit[slot]) {
				a.andXClearBit(Arm64.X24, Arm64.X24, slot);
			}
		}
		// Convert Dreg -> Wreg with exact ToInt32 range guard (bails on |d| >= 2^31 or NaN)
		inline function toInt32Guarded(wReg:Int, dReg:Int) {
			a.fabs(Arm64.D3, dReg);
			a.fcmp(Arm64.D3, Arm64.D5);
			a.bCond(Arm64.COND_CS, epilogueBail); // CS = >= or unordered (NaN)
			a.fcvtzsW(wReg, dReg);
		}

		inline function isGetLoc(op:Int):Bool {
			return op == Op.get_loc || op == Op.get_loc_check;
		}
		inline function isPutLoc(op:Int):Bool {
			return op == Op.put_loc || op == Op.put_loc_check || op == Op.put_loc_check_init;
		}
		inline function loadLocReg(slot:Int, scratchD:Int):Int {
			var r = localReg[slot];
			if (r >= 0) return r;
			a.ldrD(scratchD, Arm64.X19, slot);
			return scratchD;
		}
		inline function emitArithReg(arithOp:Int, rd:Int, ra:Int, rb:Int) {
			switch arithOp {
				case Op.add: a.fadd(rd, ra, rb);
				case Op.sub: a.fsub(rd, ra, rb);
				case Op.mul: a.fmul(rd, ra, rb);
				case Op.div: a.fdiv(rd, ra, rb);
				case _:
			}
		}

		// ---- Bytecode emission ----
		var pc = 0;
		while (pc < code.length) {
			if (inEntry && pc >= entryEndPc) inEntry = false;
			var lbl = pcLabels.get(pc);
			if (lbl != null) a.bind(lbl);

			// Peephole fusions for register-allocated locals (also covers let's get_loc_check/put_loc_check):
			// only fuse when no interior instruction is a branch target.
			var op0 = code[pc];
			if (op0 == Op.push_num && pc + 3 < code.length && !pcLabels.exists(pc + 2) && isPutLoc(code[pc + 2])) {
				// push_num ci; put_loc[_check|_check_init] dst  ->  dst = consts[ci]
				var ci = code[pc + 1];
				var putOp = code[pc + 2];
				var dst = code[pc + 3];
				if (putOp == Op.put_loc_check) guardLocal(dst);
				var rd = localReg[dst];
				if (rd >= 0) {
					a.ldrD(rd, Arm64.X22, ci);
				} else {
					a.ldrD(Arm64.D0, Arm64.X22, ci);
					a.strD(Arm64.D0, Arm64.X19, dst);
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
					// get_loc[_check] a; return_
					if (op1 == Op.return_) {
						guardLocal(la);
						var ra = loadLocReg(la, Arm64.D0);
						a.strD(ra, Arm64.X20, 0);
						a.b(epilogueOk);
						pc = p1 + 1;
						continue;
					}
					// get_loc[_check] a; post_inc/post_dec; put_loc[_check] a; drop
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
							if (op1 == Op.post_inc) a.fadd(r, r, Arm64.D4) else a.fsub(r, r, Arm64.D4);
						} else {
							a.ldrD(Arm64.D0, Arm64.X19, la);
							if (op1 == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D4) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
							a.strD(Arm64.D0, Arm64.X19, la);
						}
						pc = p1 + 4;
						continue;
					}
					// get_loc[_check] a; inc/dec; put_loc[_check] a
					if ((op1 == Op.inc || op1 == Op.dec)
						&& p1 + 2 < code.length
						&& !pcLabels.exists(p1 + 1)
						&& isPutLoc(code[p1 + 1])
						&& code[p1 + 2] == la) {
						guardLocal(la);
						var r = localReg[la];
						if (r >= 0) {
							if (op1 == Op.inc) a.fadd(r, r, Arm64.D4) else a.fsub(r, r, Arm64.D4);
						} else {
							a.ldrD(Arm64.D0, Arm64.X19, la);
							if (op1 == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D4) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
							a.strD(Arm64.D0, Arm64.X19, la);
						}
						pc = p1 + 3;
						continue;
					}
					// get_loc[_check] a; get_loc[_check] b; ...
					if (isGetLoc(op1) && p1 + 2 < code.length && !pcLabels.exists(p1 + 2)) {
						var lb = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						// ... cmp_jump kind jt target
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							guardLocal(lb);
							var ra = loadLocReg(la, Arm64.D0);
							var rb = loadLocReg(lb, Arm64.D1);
							a.fcmp(ra, rb);
							a.bCond(cmpCond(kind, jt), pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						// ... (add|sub|mul|div); put_loc[_check] dst
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& p2 + 2 < code.length
							&& !pcLabels.exists(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							guardLocal(lb);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, Arm64.D0);
							var rb = loadLocReg(lb, Arm64.D1);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(op2, rd, ra, rb);
							} else {
								emitArithReg(op2, Arm64.D0, ra, rb);
								a.strD(Arm64.D0, Arm64.X19, dst);
							}
							markLocalNum(dst);
							pc = p2 + 3;
							continue;
						}
					}
					// get_loc[_check] a; push_num ci; ...
					if (op1 == Op.push_num && p1 + 2 < code.length && !pcLabels.exists(p1 + 2)) {
						var ci = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
						// ... cmp_jump kind jt target
						if (op2 == Op.cmp_jump) {
							var kind = code[p2 + 1], jt = code[p2 + 2] != 0, target = code[p2 + 3];
							guardLocal(la);
							var ra = loadLocReg(la, Arm64.D0);
							a.ldrD(Arm64.D1, Arm64.X22, ci);
							a.fcmp(ra, Arm64.D1);
							a.bCond(cmpCond(kind, jt), pcLabels.get(target));
							pc = p2 + 4;
							continue;
						}
						// ... (add|sub|mul|div); put_loc[_check] dst
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& p2 + 2 < code.length
							&& !pcLabels.exists(p2 + 1)
							&& isPutLoc(code[p2 + 1])) {
							var putOp = code[p2 + 1];
							var dst = code[p2 + 2];
							guardLocal(la);
							if (putOp == Op.put_loc_check) guardLocal(dst);
							var ra = loadLocReg(la, Arm64.D0);
							a.ldrD(Arm64.D1, Arm64.X22, ci);
							var rd = localReg[dst];
							if (rd >= 0) {
								emitArithReg(op2, rd, ra, Arm64.D1);
							} else {
								emitArithReg(op2, Arm64.D0, ra, Arm64.D1);
								a.strD(Arm64.D0, Arm64.X19, dst);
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
				// Fused boolean producer (+ optional lnot chain) + if_false/if_true
				// (never materializes a JS Bool as Float64 on the numeric stack)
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
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(bk, jt), tgtLbl);
				} else if (bk == 6) {
					// push_true
					if (jt) a.b(tgtLbl);
				} else if (bk == 7) {
					// push_false
					if (!jt) a.b(tgtLbl);
				} else if (bk == 8) {
					// lnot
					popD(Arm64.D0);
					a.fcmpZero(Arm64.D0);
					if (jt) {
						a.bCond(Arm64.COND_EQ, tgtLbl);
						a.bCond(Arm64.COND_VS, tgtLbl);
					} else {
						var skipLbl = a.newLabel();
						a.bCond(Arm64.COND_EQ, skipLbl);
						a.bCond(Arm64.COND_VS, skipLbl);
						a.b(tgtLbl);
						a.bind(skipLbl);
					}
				} else {
					// is_undefined | is_null | is_undefined_or_null: numeric values are always false
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					if (!jt) a.b(tgtLbl);
				}
				continue;
			}
			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					a.ldrD(Arm64.D0, Arm64.X22, ci);
					pushD(Arm64.D0);

				case Op.get_loc | Op.get_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						pushD(r);
					} else {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						pushD(Arm64.D0);
					}

				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) {
						popD(r);
					} else {
						popD(Arm64.D0);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
					markLocalNum(slot);

				case Op.put_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						popD(r);
					} else {
						popD(Arm64.D0);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
					markLocalNum(slot);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					clearLocalInit(slot);

				case Op.set_loc:
					var slot = code[pc++];
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					var r = localReg[slot];
					if (r >= 0) {
						a.ldrDIdx(r, Arm64.X20, Arm64.X9);
					} else {
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
					markLocalNum(slot);

				case Op.inc_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						a.fadd(r, r, Arm64.D4);
					} else {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}

				case Op.dec_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) {
						a.fsub(r, r, Arm64.D4);
					} else {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					guardLocal(dst);
					guardLocal(src);
					var rd = localReg[dst], rs = localReg[src];
					if (rd >= 0 && rs >= 0) {
						a.fadd(rd, rd, rs);
					} else if (rd >= 0) {
						a.ldrD(Arm64.D1, Arm64.X19, src);
						a.fadd(rd, rd, Arm64.D1);
					} else if (rs >= 0) {
						a.ldrD(Arm64.D0, Arm64.X19, dst);
						a.fadd(Arm64.D0, Arm64.D0, rs);
						a.strD(Arm64.D0, Arm64.X19, dst);
					} else {
						a.ldrD(Arm64.D0, Arm64.X19, dst);
						a.ldrD(Arm64.D1, Arm64.X19, src);
						a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
						a.strD(Arm64.D0, Arm64.X19, dst);
					}

				case Op.get_loc_add_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = localReg[slot];
					if (rs < 0) {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						rs = Arm64.D0;
					}
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fadd(Arm64.D0, rs, Arm64.D1);
					pushD(Arm64.D0);

				case Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = localReg[slot];
					if (rs < 0) {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						rs = Arm64.D0;
					}
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fsub(Arm64.D0, rs, Arm64.D1);
					pushD(Arm64.D0);

				case Op.drop:
					a.subXImm(Arm64.X23, Arm64.X23, 1);

				case Op.nip:
					// [a, b] -> [b]
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.movX(Arm64.X23, Arm64.X9);

				case Op.nip1:
					// [a, b, c] -> [b, c]
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.subXImm(Arm64.X11, Arm64.X23, 3);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X11);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.movX(Arm64.X23, Arm64.X9);

				case Op.dup:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					pushD(Arm64.D0);

				case Op.dup1:
					// [a, b] -> [a, a, b]
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.dup2:
					// [a, b] -> [a, b, a, b]
					a.subXImm(Arm64.X9, Arm64.X23, 2);
					a.subXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.addXImm(Arm64.X9, Arm64.X23, 1);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.addXImm(Arm64.X23, Arm64.X23, 2);

				case Op.swap:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);

				case Op.rot3l:
					// [x, a, b] -> [a, b, x]
					a.subXImm(Arm64.X9, Arm64.X23, 3);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.subXImm(Arm64.X11, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.ldrDIdx(Arm64.D2, Arm64.X20, Arm64.X11);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D2, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X11);

				case Op.rot3r:
					// [a, b, x] -> [x, a, b]
					a.subXImm(Arm64.X9, Arm64.X23, 3);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.subXImm(Arm64.X11, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.ldrDIdx(Arm64.D2, Arm64.X20, Arm64.X11);
					a.strDIdx(Arm64.D2, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X11);

				case Op.add:
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.sub:
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.mul:
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.div:
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.mod:
					// Exact IEEE-754 a - trunc(a / b) * b via fdiv + frintz + fmsub.
					// Bails cleanly on b == 0, NaN, ±Infinity, |a/b| >= 2^31, or rounding-induced sign flip.
					popD(Arm64.D1); // b
					popD(Arm64.D0); // a
					a.fsub(Arm64.D3, Arm64.D1, Arm64.D1);
					a.fcmpZero(Arm64.D3);
					a.bCond(Arm64.COND_VS, epilogueBail); // b is NaN or ±Infinity
					a.fdiv(Arm64.D2, Arm64.D0, Arm64.D1);
					a.frintz(Arm64.D2, Arm64.D2);
					a.fabs(Arm64.D3, Arm64.D2);
					a.fcmp(Arm64.D3, Arm64.D5);
					a.bCond(Arm64.COND_CS, epilogueBail); // b == 0, a is NaN/±Inf, or |q| >= 2^31
					a.fmsub(Arm64.D2, Arm64.D2, Arm64.D1, Arm64.D0); // D2 = a - q * b
					a.fmovXFromD(Arm64.X9, Arm64.D0); // sign bit of a
					var modZero = a.newLabel();
					var modDone = a.newLabel();
					a.fcmpZero(Arm64.D2);
					a.bCond(Arm64.COND_EQ, modZero);
					a.fmovXFromD(Arm64.X10, Arm64.D2);
					a.eorX(Arm64.X9, Arm64.X9, Arm64.X10);
					a.tbnzX(Arm64.X9, 63, epilogueBail); // sign mismatch (a/b rounded up to integer)
					a.b(modDone);
					a.bind(modZero);
					a.fabs(Arm64.D2, Arm64.D2); // +0.0
					a.tbzX(Arm64.X9, 63, modDone);
					a.fneg(Arm64.D2, Arm64.D2); // -0.0 when dividend is negative
					a.bind(modDone);
					pushD(Arm64.D2);

				case Op.pow:
					popD(Arm64.D1); // exponent
					popD(Arm64.D0); // base
					a.ldrX(Arm64.X9, Arm64.X22, powFnConstIdx);
					a.blr(Arm64.X9);
					// Restore caller-saved constant registers D4 (1.0) and D5 (2^31)
					a.fmovOne(Arm64.D4);
					a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx);
					pushD(Arm64.D0);

				case Op.neg:
					popD(Arm64.D0);
					a.fneg(Arm64.D0, Arm64.D0);
					pushD(Arm64.D0);

				case Op.plus:
					// Value on numeric stack is already a Float64

				case Op.inc:
					popD(Arm64.D0);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
					pushD(Arm64.D0);

				case Op.dec:
					popD(Arm64.D0);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
					pushD(Arm64.D0);

				case Op.post_inc:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
					pushD(Arm64.D0);

				case Op.post_dec:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
					pushD(Arm64.D0);

				case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					popD(Arm64.D1);
					popD(Arm64.D0);
					toInt32Guarded(Arm64.X9, Arm64.D0);
					toInt32Guarded(Arm64.X10, Arm64.D1);
					switch op {
						case Op.and: a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
						case Op.or: a.orrW(Arm64.X9, Arm64.X9, Arm64.X10);
						case Op.xor: a.eorW(Arm64.X9, Arm64.X9, Arm64.X10);
						case Op.shl: a.lslvW(Arm64.X9, Arm64.X9, Arm64.X10);
						case Op.sar: a.asrvW(Arm64.X9, Arm64.X9, Arm64.X10);
						case Op.shr: a.lsrvW(Arm64.X9, Arm64.X9, Arm64.X10);
						case _:
					}
					if (op == Op.shr) a.ucvtfW(Arm64.D0, Arm64.X9) else a.scvtfW(Arm64.D0, Arm64.X9);
					pushD(Arm64.D0);

				case Op.not:
					popD(Arm64.D0);
					toInt32Guarded(Arm64.X9, Arm64.D0);
					a.mvnW(Arm64.X9, Arm64.X9);
					a.scvtfW(Arm64.D0, Arm64.X9);
					pushD(Arm64.D0);

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(slot);
					var rs = localReg[slot];
					if (rs < 0) {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						rs = Arm64.D0;
					}
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fcmp(rs, Arm64.D1);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(la);
					guardLocal(lb);
					var ra = localReg[la], rb = localReg[lb];
					if (ra < 0) {
						a.ldrD(Arm64.D0, Arm64.X19, la);
						ra = Arm64.D0;
					}
					if (rb < 0) {
						a.ldrD(Arm64.D1, Arm64.X19, lb);
						rb = Arm64.D1;
					}
					a.fcmp(ra, rb);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));

				case Op.if_false:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					popD(Arm64.D0);
					a.fcmpZero(Arm64.D0);
					a.bCond(Arm64.COND_EQ, tgtLbl); // ±0.0 is falsy
					a.bCond(Arm64.COND_VS, tgtLbl); // NaN is falsy

				case Op.if_true:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var skipLbl = a.newLabel();
					popD(Arm64.D0);
					a.fcmpZero(Arm64.D0);
					a.bCond(Arm64.COND_EQ, skipLbl);
					a.bCond(Arm64.COND_VS, skipLbl);
					a.b(tgtLbl);
					a.bind(skipLbl);

				case Op.goto_:
					var target = code[pc++];
					a.b(pcLabels.get(target));

				case Op.return_:
					popD(Arm64.D0);
					a.strD(Arm64.D0, Arm64.X20, 0);
					a.b(epilogueOk);

				case Op.return_undef:
					a.b(epilogueUndef);

				case _:
					a.failed = true;
			}
		}

		// ---- Epilogues ----
		a.bind(epilogueUndef);
		a.movzX(Arm64.X0, 1);
		var epilogueDone = a.newLabel();
		a.b(epilogueDone);

		a.bind(epilogueBail);
		a.movImm32(Arm64.X0, -1);
		a.b(epilogueDone);

		a.bind(epilogueOk);
		a.movzX(Arm64.X0, 0);

		a.bind(epilogueDone);
		for (p in 0...fpPairs) {
			var idx = fpPairs - 1 - p;
			a.ldpDOff(Arm64.D8 + idx * 2, Arm64.D8 + idx * 2 + 1, 64 + idx * 16);
		}
		a.ldpOff(Arm64.X23, Arm64.X24, 48);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, frameSize);
		a.ret();

		var words = a.finish();
		if (words == null) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		var entry = JitMem.emitWords(words);
		if (entry.isNull()) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		compiledCount++;
		return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, nConsts);
	}
}
#else
class Jit {
	public static var enabled = false;
	public static var threshold = 32;
	public static var compiledCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var outNum:Float = 0.0;
	public static var outUndef:Bool = false;

	public static inline function tryRun(b:Code, fromN:Vector<Float>, fromT:Vector<Bool>, at:Int, argc:Int):Bool
		return false;

	public static inline function tryRunArgs(b:Code, args:Array<Dynamic>):Bool
		return false;

	public static inline function canCompile(b:Code):Bool
		return false;
}
#end
