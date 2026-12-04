package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.eval.Def;
import helder.js.eval.Op;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import helder.js.eval.jit.JitMem.JitCall;
import hxmc.I64;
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

	public static function canCompile(b:Code):Bool {
		if (!enabled || !JitMem.isAvailable()) return false;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return false;
		if (b.localCount > MAX_LOCALS || b.maxStack > MAX_STACK) return false;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN) return false;
		var pc = 0;
		while (pc < code.length) {
			var op = code[pc++];
			if (!isSupported(op)) return false;
			pc += Op.SIZE[op];
		}
		return true;
	}

	static function isSupported(op:Int):Bool {
		return switch op {
			case Op.push_num | Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized | Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.inc_loc | Op.dec_loc | Op.add_loc_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.drop | Op.dup | Op.swap | Op.add | Op.sub | Op.mul | Op.div | Op.neg | Op.plus | Op.inc | Op.dec | Op.post_inc | Op.post_dec
				| Op.and | Op.or | Op.xor | Op.not | Op.shl | Op.sar | Op.shr
				| Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.goto_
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

		// Allocate off-heap constants array: [numConsts..., 2147483648.0]
		var limitConstIdx = nConsts;
		var constBuf = JitMem.allocOffHeap((nConsts + 1) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nConsts) constF[i] = numConsts[i];
		constF[limitConstIdx] = 2147483648.0;

		var a = new Arm64();

		// Pre-create labels for every bytecode PC that is a branch target
		var pcLabels = new Map<Int, Int>();
		var scanPc = 0;
		while (scanPc < code.length) {
			var op = code[scanPc++];
			switch op {
				case Op.goto_:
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
			scanPc += Op.SIZE[op];
		}
		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();

		// ---- Prologue ----
		// Save x29, x30, x19..x24 (64-byte stack frame, 16-byte aligned)
		a.stpPre(Arm64.X29, Arm64.X30, -64);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);

		a.movX(Arm64.X19, Arm64.X0); // locals (double*)
		a.movX(Arm64.X20, Arm64.X1); // stack  (double*)
		a.movX(Arm64.X21, Arm64.X2); // tags   (uint8_t*)
		a.movX(Arm64.X22, Arm64.X3); // consts (double*)
		a.movzX(Arm64.X23, 0);       // sp = 0
		a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx); // D5 = 2147483648.0 (for ToInt32 guard)
		a.fmovOne(Arm64.D4);         // D4 = 1.0 (for inc/dec)

		inline function pushD(dReg:Int) {
			a.strDIdx(dReg, Arm64.X20, Arm64.X23);
			a.addXImm(Arm64.X23, Arm64.X23, 1);
		}
		inline function popD(dReg:Int) {
			a.subXImm(Arm64.X23, Arm64.X23, 1);
			a.ldrDIdx(dReg, Arm64.X20, Arm64.X23);
		}
		inline function guardLocal(slot:Int) {
			a.ldrb(Arm64.X9, Arm64.X21, slot);
			a.cbzW(Arm64.X9, epilogueBail);
		}
		inline function markLocalNum(slot:Int) {
			a.movzX(Arm64.X9, 1);
			a.strb(Arm64.X9, Arm64.X21, slot);
		}
		// Convert Dreg -> Wreg with exact ToInt32 range guard (bails on |d| >= 2^31 or NaN)
		inline function toInt32Guarded(wReg:Int, dReg:Int) {
			a.fabs(Arm64.D3, dReg);
			a.fcmp(Arm64.D3, Arm64.D5);
			a.bCond(Arm64.COND_CS, epilogueBail); // CS = >= or unordered (NaN)
			a.fcvtzsW(wReg, dReg);
		}

		// ---- Bytecode emission ----
		var pc = 0;
		while (pc < code.length) {
			var lbl = pcLabels.get(pc);
			if (lbl != null) a.bind(lbl);
			var op = code[pc++];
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
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					pushD(Arm64.D0);

				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					popD(Arm64.D0);
					a.strD(Arm64.D0, Arm64.X19, slot);
					markLocalNum(slot);

				case Op.put_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					popD(Arm64.D0);
					a.strD(Arm64.D0, Arm64.X19, slot);
					markLocalNum(slot);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					a.strb(Arm64.XZR, Arm64.X21, slot);

				case Op.set_loc:
					var slot = code[pc++];
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X19, slot);
					markLocalNum(slot);

				case Op.inc_loc:
					var slot = code[pc++];
					guardLocal(slot);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
					a.strD(Arm64.D0, Arm64.X19, slot);

				case Op.dec_loc:
					var slot = code[pc++];
					guardLocal(slot);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
					a.strD(Arm64.D0, Arm64.X19, slot);

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					guardLocal(dst);
					guardLocal(src);
					a.ldrD(Arm64.D0, Arm64.X19, dst);
					a.ldrD(Arm64.D1, Arm64.X19, src);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X19, dst);

				case Op.get_loc_add_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					pushD(Arm64.D0);

				case Op.drop:
					a.subXImm(Arm64.X23, Arm64.X23, 1);

				case Op.dup:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					pushD(Arm64.D0);

				case Op.swap:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);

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
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(la);
					guardLocal(lb);
					a.ldrD(Arm64.D0, Arm64.X19, la);
					a.ldrD(Arm64.D1, Arm64.X19, lb);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));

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
		a.ldpOff(Arm64.X23, Arm64.X24, 48);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 64);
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

	public static inline function canCompile(b:Code):Bool
		return false;
}
#end
