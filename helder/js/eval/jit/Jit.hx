package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.Run;
import helder.js.eval.Slots;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import helder.js.eval.jit.JitMem.JitCall;
import helder.js.eval.jit.JitMem.JitCallSafe;
import hxmc.I64;
import hxmc.unsafe.BytesPtr;
import hxmc.unsafe.Callback;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.UInt8;

@:hxmc.unsafe
class JitCallee {
	public final refIdx:Int;
	public final expectedCode:Code;
	public final isSelf:Bool;
	public final entry:Ptr;
	public final consts:Ptr;
	public final argCount:Int;
	public final localCount:Int;
	public var entryConstIdx:Int = -1;
	public var constsConstIdx:Int = -1;

	public function new(refIdx:Int, expectedCode:Code, isSelf:Bool, entry:Ptr, consts:Ptr, argCount:Int, localCount:Int) {
		this.refIdx = refIdx;
		this.expectedCode = expectedCode;
		this.isSelf = isSelf;
		this.entry = entry;
		this.consts = consts;
		this.argCount = argCount;
		this.localCount = localCount;
	}
}

@:hxmc.unsafe
class JitOsrSlot {
	public final entryPc:Int;
	public final tier:Int; // 0 = ineligible, 1 = Tier 1A OSR, 2 = Tier 1B OSR
	public final entry:Ptr;
	public final consts:Ptr;
	public final localCount:Int;
	public final usedLocals:Null<Array<Bool>>;
	public final arrLocals:Null<Array<{slot:Int, kind:Int}>>;
	public final deoptShapes:Null<Map<Int, Array<Int>>>;
	public final maxLoopPc:Int;
	public var bails:Int = 0;
	// (SlotsJit's: the values on the operand stack where it enters)
	public var height:Int = 0;

	public function new(entryPc:Int, tier:Int, entry:Ptr, consts:Ptr, localCount:Int, ?usedLocals:Array<Bool>, ?arrLocals:Array<{slot:Int, kind:Int}>, ?deoptShapes:Map<Int, Array<Int>>, maxLoopPc = -1) {
		this.entryPc = entryPc;
		this.tier = tier;
		this.entry = entry;
		this.consts = consts;
		this.localCount = localCount;
		this.usedLocals = usedLocals;
		this.arrLocals = arrLocals;
		this.deoptShapes = deoptShapes;
		this.maxLoopPc = maxLoopPc;
	}
}

@:hxmc.unsafe
class JitCompiled {
	public final entry:Ptr;
	public final consts:Ptr;
	public final localCount:Int;
	public final maxStack:Int;
	public final constCount:Int;
	public final tier:Int;
	public final callees:Null<Array<JitCallee>>;
	public final extraSlots:Int;
	public final cacheThis:Bool;
	public final hasInlined:Bool;
	public final usedRefs:Null<Array<Int>>;
	public final writtenRefs:Null<Array<Int>>;
	public var tier2Tried:Bool = false;

	public function new(entry:Ptr, consts:Ptr, localCount:Int, maxStack:Int, constCount:Int, tier = 1, ?callees:Array<JitCallee>, extraSlots = 0, cacheThis = true, hasInlined = true, ?usedRefs:Array<Int>, ?writtenRefs:Array<Int>) {
		this.entry = entry;
		this.consts = consts;
		this.localCount = localCount;
		this.maxStack = maxStack;
		this.constCount = constCount;
		this.tier = tier;
		this.callees = callees;
		this.extraSlots = extraSlots;
		this.cacheThis = cacheThis;
		this.hasInlined = hasInlined;
		this.usedRefs = usedRefs;
		this.writtenRefs = writtenRefs;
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
	// Tier 1A's functions (of numbers alone): where SlotsJit is, it has them too, and calls them without the runtime
	// (100 KB less). A long loop of numbers is compiled by itself everywhere (OSR).
	public static var enableTier1A = JitMem.isX64();
	// Number of calls before attempting tier-up compilation.
	public static var threshold = 8;
	// Backward branches before a loop is compiled and entered (OSR): a cold loop's few hundred turns cost less in the
	// interpreter than its compile does. Once its code is there, osrAgain more turns enter it again.
	public static var osrThreshold = 300;
	static inline var osrAgain = 32;
	public static var compiledCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var osrCompiledCount(default, null) = 0;
	public static var osrEntryCount(default, null) = 0;
	public static var osrBailoutCount(default, null) = 0;

	static inline var DEOPT_FLAG = 0x40000000;
	static inline var MAX_OSR_BAILS = 4;

	static inline var MAX_LOCALS = 64;
	static inline var MAX_STACK = 64;
	static inline var MAX_BC_LEN = 2048;
	static inline var MAX_NATIVE_DEPTH = 96;

	// Reusable off-heap scratch buffers for single-threaded Tier 1A execution
	// (allocated once via LibC.malloc; never traced by hxmc GC).
	static var scratchLocals:Ptr = Ptr.nil();
	static var scratchStack:Ptr = Ptr.nil();
	static var scratchTags:Ptr = Ptr.nil();
	static var scratchArrs:Ptr = Ptr.nil();
	static var inUse = false;

	public static var thrownError:Dynamic = null;
	public static var outVal:Dynamic = null;
	public static var outIsNum:Bool = false;

	// Pure IEEE-754 JS exponentiation helper (zero GC, @:hxmc.noGc-safe for @:hxmc.fast JIT calls).
	@:hxmc.callback @:hxmc.noGc static function jsPow(a:Float, b:Float):Float {
		if (b != b) return b; // NaN exponent -> NaN
		if (b == 0.0) return 1.0; // x ** ±0 === 1 (even for NaN)
		if ((a == 1.0 || a == -1.0) && ((b - b) != 0.0)) return b - b; // (±1) ** ±Infinity -> NaN
		// (hxmc's own pow: libm is no library of Linux's glibc mode)
		return Math.pow(a, b);
	}

	static function ensureScratch():Bool {
		if (!scratchLocals.isNull()) return true;
		scratchLocals = JitMem.allocOffHeap(MAX_NATIVE_DEPTH * MAX_LOCALS * 8);
		scratchStack = JitMem.allocOffHeap(MAX_NATIVE_DEPTH * MAX_STACK * 8);
		scratchTags = JitMem.allocOffHeap(MAX_NATIVE_DEPTH * MAX_LOCALS);
		scratchArrs = JitMem.allocOffHeap(MAX_LOCALS * 16);
		return !scratchLocals.isNull() && !scratchStack.isNull() && !scratchTags.isNull() && !scratchArrs.isNull();
	}

	// Execute a compiled function if all arguments are numbers; returns:
	//   true  -> `outVal` / `outUndef` holds the exact JS return value
	//   false -> caller must execute normally in the interpreter
	public static var outNum:Float = 0.0;
	public static var outUndef:Bool = false;

	// (a function SlotsJit compiled before, its page loaded again: compiled at its second call)
	static function reuse(b:Code):Bool {
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (!SlotsJit.enabled) return false;
		var known = SlotsJit.compiledBefore(b);
		if (known == null) return false;
		b.jitEntry = known;
		b.jitState = 5;
		return true;
		#else
		return false;
		#end
	}

	public static function tryCompile(b:Code):Void {
		if (!enabled) return;
		var state = b.jitState;
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits == 1 && threshold <= SlotsJit.threshold && reuse(b)) return;
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (MirJit.enabled && SlotsJit.enabled && b.osrEntries != null && b.jitHits >= 2 && threshold <= SlotsJit.threshold) {
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
					return;
				}
			}
			#end
			if (b.jitHits < threshold) return;
			var comp = compile(b);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
				return;
			}
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (SlotsJit.enabled) {
				if (b.jitHits < SlotsJit.threshold) {
					b.jitState = 6;
					return;
				}
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
					return;
				}
			}
			#end
			if (MirTier.adopt(b)) return;
			b.jitState = -1;
		} else if (state == 6) {
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (!SlotsJit.enabled) {
				b.jitState = -1;
				return;
			}
			b.jitHits++;
			if (b.jitHits < SlotsJit.threshold) return;
			var sj = SlotsJit.compile(b);
			if (sj != null) {
				b.jitEntry = sj;
				b.jitState = 5;
			} else {
				b.jitState = -1;
			}
			#else
			b.jitState = -1;
			#end
		}
	}

	public static function tryRun(b:Code, fromN:Nums, fromT:Tags, at:Int, argc:Int, ?refs:Vector<Ref>):Bool {
		if (!enabled || inUse) return false;
		var state = b.jitState;
		if (state < 0 || state == 5 || state == 7) return false;
		if (state == 6) {
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (!SlotsJit.enabled) {
				b.jitState = -1;
				return false;
			}
			b.jitHits++;
			if (b.jitHits >= SlotsJit.threshold) {
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
				} else {
					b.jitState = -1;
				}
			}
			#else
			b.jitState = -1;
			#end
			return false;
		}
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits == 1 && threshold <= SlotsJit.threshold && reuse(b)) return false;
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (MirJit.enabled && SlotsJit.enabled && b.osrEntries != null && b.jitHits >= 2 && threshold <= SlotsJit.threshold) {
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
					return false;
				}
			}
			#end
			if (b.jitHits < threshold) return false;
			// (MirJit's where it runs alone (x86-64), not Tier 1A's)
			if (MirTier.adopt(b)) return false;
			var comp = compile(b, refs);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
			} else {
				#if (!hxmc.target || hxmc.target == "macos-arm64")
				if (SlotsJit.enabled) {
					if (b.jitHits < SlotsJit.threshold) {
						b.jitState = 6;
						return false;
					}
					var sj = SlotsJit.compile(b);
					if (sj != null) {
						b.jitEntry = sj;
						b.jitState = 5;
						return false;
					}
				}
				#end
				if (!MirTier.adopt(b)) b.jitState = -1;
				return false;
			}
		}
		#if (helder.release && hxmc.target == "macos-arm64")
		return false;
		#else
		var comp:JitCompiled = cast b.jitEntry;
		if (comp == null || !ensureScratch()) return false;

		if (comp.callees != null) {
			if (refs == null) return false;
			for (ce in comp.callees) {
				if (ce.refIdx >= refs.length) return false;
				var r = refs[ce.refIdx];
				if (r == null || r.isNum || !Std.isOfType(r.v, JsFunction)) return false;
				var fn:JsFunction = cast r.v;
				var cl:Closure = fn.code;
				if (cl == null || cl.code != ce.expectedCode) return false;
			}
		}

		var locF:Ptr<Float> = scratchLocals.raw();
		var tagsU:Ptr<UInt8> = scratchTags.raw();
		if (comp.usedRefs != null) {
			if (refs == null) return false;
			var lc = comp.localCount;
			for (ri in comp.usedRefs) {
				if (ri >= refs.length) return false;
				var r = refs[ri];
				if (r == null || !r.isNum) return false;
				locF[lc + ri] = r.n;
			}
		}

		var given = argc < b.argCount ? argc : b.argCount;
		for (i in 0...given) {
			if (!fromT[at + i]) return false;
		}

		for (i in 0...given) {
			locF[i] = fromN[at + i];
			tagsU[i] = 1;
		}
		for (i in given...comp.localCount) {
			tagsU[i] = 0;
		}

		inUse = true;
		var status:I64 = JitCall.call5Fast(comp.entry, scratchLocals, scratchStack, scratchTags, comp.consts, (MAX_NATIVE_DEPTH - 1 : I64));
		inUse = false;

		if (status == (0 : I64)) {
			if (comp.writtenRefs != null) {
				var lc = comp.localCount;
				for (ri in comp.writtenRefs) {
					var r = refs[ri];
					r.n = locF[lc + ri];
					r.isNum = true;
				}
			}
			var stkF:Ptr<Float> = scratchStack.raw();
			outNum = stkF[0];
			outUndef = false;
			return true;
		}
		if (status == (1 : I64)) {
			if (comp.writtenRefs != null) {
				var lc = comp.localCount;
				for (ri in comp.writtenRefs) {
					var r = refs[ri];
					r.n = locF[lc + ri];
					r.isNum = true;
				}
			}
			outUndef = true;
			return true;
		}
		bailoutCount++;
		return false;
		#end
	}

	// Execute a compiled function from boxed Haxe/JS arguments (for Run.call / host callbacks).
	public static function tryRunArgs(b:Code, args:Array<Dynamic>):Bool {
		if (!enabled || inUse) return false;
		var state = b.jitState;
		if (state < 0 || state == 2 || state == 5 || state == 7) return false;
		if (state == 6) {
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (!SlotsJit.enabled) {
				b.jitState = -1;
				return false;
			}
			b.jitHits++;
			if (b.jitHits >= SlotsJit.threshold) {
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
				} else {
					b.jitState = -1;
				}
			}
			#else
			b.jitState = -1;
			#end
			return false;
		}
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits < threshold) return false;
			var comp = compile(b);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
			} else {
				#if (!hxmc.target || hxmc.target == "macos-arm64")
				if (SlotsJit.enabled) {
					if (b.jitHits < SlotsJit.threshold) {
						b.jitState = 6;
						return false;
					}
					var sj = SlotsJit.compile(b);
					if (sj != null) {
						b.jitEntry = sj;
						b.jitState = 5;
						return false;
					}
				}
				#end
				if (!MirTier.adopt(b)) b.jitState = -1;
				return false;
			}
		}
		var comp:JitCompiled = cast b.jitEntry;
		if (comp == null || !ensureScratch()) return false;

		if (comp.callees != null || comp.usedRefs != null) return false;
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
		var status:I64 = JitCall.call5Fast(comp.entry, scratchLocals, scratchStack, scratchTags, comp.consts, (MAX_NATIVE_DEPTH - 1 : I64));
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
			if (!isSupported(op)) {
				var allowRef = !JitMem.isX64()
					&& (op == Op.get_var_ref || op == Op.get_var_ref_check || op == Op.put_var_ref || op == Op.put_var_ref_check || op == Op.set_var_ref || op == Op.inc_var_ref)
					&& b.closureVars != null && b.localCount + b.closureVars.length <= MAX_LOCALS;
				if (!allowRef) return false;
			}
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
			case 4 | 6: Arm64.COND_EQ; // === / == (false for NaN)
			case _: Arm64.COND_NE; // !== / != (true for NaN)
		};
		return jumpWhenTrue ? base : (base ^ 1);
	}

	static function opStackPop(op:Int):Int {
		return switch op {
			case Op.push_num | Op.get_loc | Op.get_loc_check | Op.get_loc_add_num | Op.get_loc_sub_num | Op.add_loc_loc
				| Op.set_loc_uninitialized | Op.inc_loc | Op.dec_loc | Op.goto_ | Op.return_undef | Op.nop | Op.line_num
				| Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.push_true | Op.push_false:
				0;
			case Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc | Op.drop | Op.dup | Op.neg | Op.plus
				| Op.inc | Op.dec | Op.post_inc | Op.post_dec | Op.not | Op.lnot | Op.is_undefined | Op.is_null
				| Op.is_undefined_or_null | Op.if_false | Op.if_true | Op.return_:
				1;
			case Op.add | Op.sub | Op.mul | Op.div | Op.mod | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr
				| Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.strict_eq | Op.neq | Op.strict_neq
				| Op.cmp_jump | Op.nip | Op.dup1 | Op.dup2 | Op.swap:
				2;
			case Op.nip1 | Op.rot3l | Op.rot3r:
				3;
			case _:
				-1;
		}
	}

	static function opStackPush(op:Int):Int {
		return switch op {
			case Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc_uninitialized | Op.inc_loc | Op.dec_loc
				| Op.add_loc_loc | Op.drop | Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.if_false | Op.if_true
				| Op.goto_ | Op.return_ | Op.return_undef | Op.nop | Op.line_num:
				0;
			case Op.push_num | Op.get_loc | Op.get_loc_check | Op.set_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.add | Op.sub | Op.mul | Op.div | Op.mod | Op.pow | Op.neg | Op.plus | Op.inc | Op.dec
				| Op.and | Op.or | Op.xor | Op.not | Op.shl | Op.sar | Op.shr | Op.nip
				| Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.strict_eq | Op.neq | Op.strict_neq
				| Op.push_true | Op.push_false | Op.lnot | Op.is_undefined | Op.is_null | Op.is_undefined_or_null:
				1;
			case Op.dup | Op.swap | Op.post_inc | Op.post_dec | Op.nip1:
				2;
			case Op.dup1 | Op.rot3l | Op.rot3r:
				3;
			case Op.dup2:
				4;
			case _:
				-1;
		}
	}

	static function analyzeDirectCalls(b:Code, refs:Null<Vector<Ref>>):Null<{callTargets:Map<Int, JitCallee>, callees:Array<JitCallee>}> {
		if (!enabled || !JitMem.isAvailable()) return null;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return null;
		if (b.localCount > MAX_LOCALS || b.maxStack > MAX_STACK) return null;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN) return null;

		var hasCalls = false;
		var p0 = 0;
		var targets = new Map<Int, Bool>();
		while (p0 < code.length) {
			var op = code[p0++];
			if (op == Op.get_var_ref || op == Op.get_var_ref_check || op == Op.call) hasCalls = true;
			switch op {
				case Op.goto_ | Op.if_false | Op.if_true: targets.set(code[p0], true);
				case Op.cmp_jump: targets.set(code[p0 + 2], true);
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: targets.set(code[p0 + 4], true);
				case _:
			}
			p0 += Op.SIZE[op];
		}
		if (!hasCalls) return null;
		if (refs == null) return null;

		var pairedBranches:Array<Int> = null;
		var callTargets = new Map<Int, JitCallee>();
		var calleeByRef = new Map<Int, JitCallee>();
		var callees:Array<JitCallee> = [];
		var refDepths:Array<Int> = [];
		var refSlots:Array<Int> = [];
		var curDepth = 0;
		var pc = 0;
		while (pc < code.length) {
			if (targets.exists(pc)) {
				if (refDepths.length > 0) return null;
				curDepth = 0;
			}
			var opPc = pc;
			var op = code[pc++];
			if (boolProdKind(op) >= 0) {
				if (refDepths.length > 0) return null;
				if (pairedBranches == null) pairedBranches = [];
				while (pc < code.length && code[pc] == Op.lnot) {
					pairedBranches.push(pc);
					pc++;
				}
				if (pc >= code.length) return null;
				var nextOp = code[pc];
				if (nextOp != Op.if_false && nextOp != Op.if_true) return null;
				pairedBranches.push(pc);
				pc += 1 + Op.SIZE[nextOp];
				curDepth = 0;
				continue;
			}
			if (op == Op.get_var_ref || op == Op.get_var_ref_check) {
				var r = code[pc++];
				if (r < 0 || r >= refs.length) return null;
				var rv = refs[r];
				if (rv == null || rv.isNum || !Std.isOfType(rv.v, JsFunction)) return null;
				var fn:JsFunction = cast rv.v;
				var cl:Closure = fn.code;
				if (cl == null || cl.code == null) return null;
				var calleeCode = cl.code;
				if (calleeCode.funcKind != FuncKind.NORMAL || calleeCode.needArgs || calleeCode.localCount > MAX_LOCALS || calleeCode.maxStack > MAX_STACK) return null;
				var ce = calleeByRef.get(r);
				if (ce == null) {
					if (calleeCode == b) {
						ce = new JitCallee(r, b, true, Ptr.nil(), Ptr.nil(), b.argCount, b.localCount);
					} else {
						if (calleeCode.code == null) Resolve.ensureCompiled(calleeCode);
						if (calleeCode.jitState == 0) {
							var ccomp = compile(calleeCode);
							if (ccomp != null) {
								calleeCode.jitEntry = ccomp;
								calleeCode.jitState = 1;
							}
						}
						if (calleeCode.jitState != 1) return null;
						var ccomp:JitCompiled = cast calleeCode.jitEntry;
						// (a function that reads captured numbers finds them where tryRun puts them: never called natively)
						if (ccomp == null || ccomp.callees != null || ccomp.usedRefs != null) return null;
						ce = new JitCallee(r, calleeCode, false, ccomp.entry, ccomp.consts, calleeCode.argCount, calleeCode.localCount);
					}
					calleeByRef.set(r, ce);
					callees.push(ce);
				}
				refDepths.push(curDepth);
				refSlots.push(r);
				curDepth++;
				continue;
			}
			if (op == Op.call) {
				var argc = code[pc++];
				if (refDepths.length == 0) return null;
				var rDepth = refDepths.pop();
				var rSlot = refSlots.pop();
				if (curDepth - argc - 1 != rDepth) return null;
				var ce = calleeByRef.get(rSlot);
				if (ce == null || argc != ce.argCount) return null;
				callTargets.set(opPc, ce);
				curDepth = rDepth + 1;
				continue;
			}
			if (!isSupported(op)) return null;
			var pop = opStackPop(op);
			var push = opStackPush(op);
			if (pop < 0 || push < 0) return null;
			if (refDepths.length > 0) {
				var topRef = refDepths[refDepths.length - 1];
				if (curDepth - pop <= topRef) return null;
				if (op == Op.goto_ || op == Op.if_false || op == Op.if_true || op == Op.cmp_jump
					|| op == Op.cmp_loc_num_jump || op == Op.cmp_loc_loc_jump || op == Op.return_ || op == Op.return_undef) return null;
			}
			curDepth = curDepth - pop + push;
			if (curDepth < 0) curDepth = 0;
			pc += Op.SIZE[op];
		}
		if (refDepths.length != 0) return null;
		if (pairedBranches != null) {
			var p = 0;
			while (p < code.length) {
				var op = code[p++];
				var t = switch op {
					case Op.goto_ | Op.if_false | Op.if_true: code[p];
					case Op.cmp_jump: code[p + 2];
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: code[p + 4];
					case _: -1;
				};
				if (t >= 0 && pairedBranches.indexOf(t) >= 0) return null;
				p += Op.SIZE[op];
			}
		}
		return {callTargets: callTargets, callees: callees};
	}

	public static function compile(b:Code, ?refs:Vector<Ref>):Null<JitCompiled> {
		#if (helder.release && hxmc.target == "macos-arm64")
		return null;
		#else
		if (!enableTier1A) return null;
		var callInfo:Null<{callTargets:Map<Int, JitCallee>, callees:Array<JitCallee>}> = null;
		if (!canCompile(b)) {
			callInfo = analyzeDirectCalls(b, refs);
			if (callInfo == null) return null;
		}
		var code = b.code;
		var numConsts = b.numConsts;
		var nConsts = numConsts != null ? numConsts.length : 0;

		// Allocate off-heap constants array: [numConsts..., 2147483648.0, &jsPow, 2^52, (callee entry, callee consts)...]
		var limitConstIdx = nConsts;
		var powFnConstIdx = nConsts + 1;
		var int52ConstIdx = nConsts + 2;
		var extraPtrSlots = 0;
		if (callInfo != null) {
			for (ce in callInfo.callees) {
				if (!ce.isSelf) {
					ce.entryConstIdx = nConsts + 3 + extraPtrSlots;
					ce.constsConstIdx = nConsts + 3 + extraPtrSlots + 1;
					extraPtrSlots += 2;
				}
			}
		}
		var constBuf = JitMem.allocOffHeap((nConsts + 3 + extraPtrSlots) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nConsts) constF[i] = numConsts[i];
		constF[limitConstIdx] = 2147483648.0;
		constF[int52ConstIdx] = 4503599627370496.0;
		var constP:Ptr<Ptr> = constBuf.raw();
		constP[powFnConstIdx] = Callback.addr(jsPow);
		if (callInfo != null) {
			for (ce in callInfo.callees) {
				if (!ce.isSelf) {
					constP[ce.entryConstIdx] = ce.entry;
					constP[ce.constsConstIdx] = ce.consts;
				}
			}
		}

		if (JitMem.isX64()) {
			var bytes = JitX64.emitTier1A(b, callInfo, limitConstIdx, powFnConstIdx);
			if (bytes == null) {
				JitMem.freeOffHeap(constBuf);
				return null;
			}
			var entry = JitMem.emitBytes(bytes);
			if (entry.isNull()) {
				JitMem.freeOffHeap(constBuf);
				return null;
			}
			compiledCount++;
			return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, nConsts, 1, callInfo != null ? callInfo.callees : null);
		}

		var a = new Arm64();
		var localCount = b.localCount;
		var argCount = b.argCount;
		var refCount = (callInfo == null && b.closureVars != null && localCount + b.closureVars.length <= MAX_LOCALS) ? b.closureVars.length : 0;
		var totalSlots = localCount + refCount;

		// Pass 1: pre-create labels for every branch target and count local/ref references
		var pcLabels = new Map<Int, Int>();
		var localRefs = [for (_ in 0...totalSlots) 0];
		var refRead = [for (_ in 0...refCount) false];
		var refWrite = [for (_ in 0...refCount) false];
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
				case Op.get_var_ref | Op.get_var_ref_check:
					if (callInfo == null) {
						var ri = code[scanPc];
						if (ri >= 0 && ri < refCount) {
							localRefs[localCount + ri]++;
							refRead[ri] = true;
						}
					}
				case Op.put_var_ref | Op.put_var_ref_check | Op.set_var_ref | Op.inc_var_ref:
					var ri = code[scanPc];
					if (ri >= 0 && ri < refCount) {
						localRefs[localCount + ri]++;
						refRead[ri] = true;
						refWrite[ri] = true;
					}
				case _:
			}
			scanPc += Op.SIZE[op];
		}

		var usedRefsList:Null<Array<Int>> = null;
		var writtenRefsList:Null<Array<Int>> = null;
		for (ri in 0...refCount) {
			if (refRead[ri]) {
				if (usedRefsList == null) usedRefsList = [];
				usedRefsList.push(ri);
			}
			if (refWrite[ri]) {
				if (writtenRefsList == null) writtenRefsList = [];
				writtenRefsList.push(ri);
			}
		}

		// Pass 2: straight-line entry block & initialization analysis
		var hasUninitAny = [for (_ in 0...totalSlots) false];
		var hasUninitAfterEntry = [for (_ in 0...totalSlots) false];
		var entryInit = [for (_ in 0...totalSlots) false];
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

		// Referenced parameters with no TDZ uninit are checked once in the prologue;
		// referenced numeric closure upvalues are validated in tryRun before entry.
		var paramHoisted = [for (s in 0...argCount) localRefs[s] > 0 && !hasUninitAny[s]];
		for (s in 0...argCount) {
			if (paramHoisted[s]) entryInit[s] = true;
		}
		for (ri in 0...refCount) {
			if (refRead[ri]) entryInit[localCount + ri] = true;
		}
		var alwaysInit = [for (s in 0...totalSlots) entryInit[s] && !hasUninitAfterEntry[s]];

		// Assign top 8 most-referenced locals/refs to callee-saved FP registers D8..D15
		var localReg = [for (_ in 0...totalSlots) -1];
		var candidates:Array<Int> = [];
		for (s in 0...totalSlots) {
			if (localRefs[s] > 0) candidates.push(s);
		}
		candidates.sort((x, y) -> localRefs[y] - localRefs[x]);
		var regCount = candidates.length < 8 ? candidates.length : 8;
		for (i in 0...regCount) {
			localReg[candidates[i]] = Arm64.D8 + i;
		}
		var fpPairs = (regCount + 1) >> 1;
		var frameSize = 80 + fpPairs * 16;

		var selfEntry = a.newLabel();
		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();

		// ---- Prologue ----
		// Save x29, x30, x19..x26, and used callee-saved FP pairs D8..D15 (16-byte aligned)
		a.bind(selfEntry);
		a.stpPre(Arm64.X29, Arm64.X30, -frameSize);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);
		a.stpOff(Arm64.X25, Arm64.X26, 64);
		for (p in 0...fpPairs) {
			a.stpDOff(Arm64.D8 + p * 2, Arm64.D8 + p * 2 + 1, 80 + p * 16);
		}

		a.movX(Arm64.X19, Arm64.X0); // locals (double*)
		a.movX(Arm64.X20, Arm64.X1); // stack  (double*)
		a.movX(Arm64.X21, Arm64.X2); // tags   (uint8_t*)
		a.movX(Arm64.X22, Arm64.X3); // consts (double*)
		a.movzX(Arm64.X23, 0);       // sp = 0
		a.movzX(Arm64.X24, 0);       // initializedMask = 0 (64-bit bitmask of initialized locals)
		a.movX(Arm64.X25, Arm64.X4); // depthRemaining for native Tier 1A calls
		a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx); // D5 = 2147483648.0 (for ToInt32 & mod guard)
		a.fmovOne(Arm64.D4);         // D4 = 1.0 (for inc/dec)

		// Load parameter locals once in the prologue; hoist tag checks for referenced params
		var curInit = [for (_ in 0...totalSlots) false];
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
		for (ri in 0...refCount) {
			if (refRead[ri]) {
				var s = localCount + ri;
				if (localReg[s] >= 0) a.ldrD(localReg[s], Arm64.X19, s);
				curInit[s] = true;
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
		// Convert Dreg -> Wreg with exact ToInt32 range guard (|d| < 2^52 via 64-bit fcvtzsX, covers all uint32/int32/sums)
		inline function toInt32Guarded(wReg:Int, dReg:Int) {
			a.ldrD(Arm64.D2, Arm64.X22, int52ConstIdx);
			a.fabs(Arm64.D3, dReg);
			a.fcmp(Arm64.D3, Arm64.D2);
			a.bCond(Arm64.COND_CS, epilogueBail); // CS = >= or unordered (NaN)
			a.fcvtzsX(wReg, dReg);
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

				case Op.get_var_ref | Op.get_var_ref_check:
					var ri = code[pc++];
					if (callInfo != null) {
						// Push placeholder slot for direct native Tier 1A call target
						a.addXImm(Arm64.X23, Arm64.X23, 1);
					} else {
						var slot = localCount + ri;
						var r = localReg[slot];
						if (r >= 0) pushD(r) else {
							a.ldrD(Arm64.D0, Arm64.X19, slot);
							pushD(Arm64.D0);
						}
					}

				case Op.put_var_ref | Op.put_var_ref_check:
					var slot = localCount + code[pc++];
					var r = localReg[slot];
					if (r >= 0) {
						popD(r);
					} else {
						popD(Arm64.D0);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}

				case Op.set_var_ref:
					var slot = localCount + code[pc++];
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					var r = localReg[slot];
					if (r >= 0) {
						a.ldrDIdx(r, Arm64.X20, Arm64.X9);
					} else {
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}

				case Op.inc_var_ref:
					var slot = localCount + code[pc++];
					var r = localReg[slot];
					if (r >= 0) {
						a.fadd(r, r, Arm64.D4);
					} else {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}

				case Op.call:
					var callPc = pc - 1;
					var argc = code[pc++];
					var ce = callInfo != null ? callInfo.callTargets.get(callPc) : null;
					if (ce == null) {
						a.failed = true;
					} else {
						a.cbzW(Arm64.X25, epilogueBail);
						a.addXImm(Arm64.X0, Arm64.X19, MAX_LOCALS * 8);
						a.addXImm(Arm64.X1, Arm64.X20, MAX_STACK * 8);
						a.addXImm(Arm64.X2, Arm64.X21, MAX_LOCALS);
						if (argc > 0) a.subXImm(Arm64.X23, Arm64.X23, argc);
						a.movzX(Arm64.X11, 1);
						for (i in 0...argc) {
							if (i == 0) {
								a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
							} else {
								a.addXImm(Arm64.X9, Arm64.X23, i);
								a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
							}
							a.strD(Arm64.D0, Arm64.X0, i);
							a.strb(Arm64.X11, Arm64.X2, i);
						}
						for (i in argc...ce.localCount) {
							a.strb(Arm64.XZR, Arm64.X2, i);
						}
						if (ce.isSelf) {
							a.movX(Arm64.X3, Arm64.X22);
						} else {
							a.ldrX(Arm64.X3, Arm64.X22, ce.constsConstIdx);
						}
						a.subXImm(Arm64.X4, Arm64.X25, 1);
						if (ce.isSelf) {
							a.bl(selfEntry);
						} else {
							a.ldrX(Arm64.X12, Arm64.X22, ce.entryConstIdx);
							a.blr(Arm64.X12);
						}
						a.cbnzW(Arm64.X0, epilogueBail);
						// Restore caller-saved FP constants & read callee return value from callee stack[0]
						a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx);
						a.fmovOne(Arm64.D4);
						a.addXImm(Arm64.X9, Arm64.X20, MAX_STACK * 8);
						a.ldrD(Arm64.D0, Arm64.X9, 0);
						a.subXImm(Arm64.X9, Arm64.X23, 1);
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					}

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
		if (writtenRefsList != null) {
			for (ri in writtenRefsList) {
				var s = localCount + ri;
				if (localReg[s] >= 0) a.strD(localReg[s], Arm64.X19, s);
			}
		}
		a.movzX(Arm64.X0, 1);
		var epilogueDone = a.newLabel();
		a.b(epilogueDone);

		a.bind(epilogueBail);
		a.movImm32(Arm64.X0, -1);
		a.b(epilogueDone);

		a.bind(epilogueOk);
		if (writtenRefsList != null) {
			for (ri in writtenRefsList) {
				var s = localCount + ri;
				if (localReg[s] >= 0) a.strD(localReg[s], Arm64.X19, s);
			}
		}
		a.movzX(Arm64.X0, 0);

		a.bind(epilogueDone);
		for (p in 0...fpPairs) {
			var idx = fpPairs - 1 - p;
			a.ldpDOff(Arm64.D8 + idx * 2, Arm64.D8 + idx * 2 + 1, 80 + idx * 16);
		}
		a.ldpOff(Arm64.X25, Arm64.X26, 64);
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
		return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, nConsts, 1, callInfo != null ? callInfo.callees : null, 0, true, true, usedRefsList, writtenRefsList);
		#end
	}


	// =========================================================================
	// OSR (On-Stack Replacement) into Tier 1A (numeric) and Tier 1B (general)
	// =========================================================================

	static inline function isOsrTypedArrayKind(k:Int):Bool {
		return k == TypedArrays.UINT8 || k == TypedArrays.INT32 || k == TypedArrays.UINT32 || k == TypedArrays.FLOAT32 || k == TypedArrays.FLOAT64;
	}

	static function compileOsr(b:Code, entryPc:Int, ?f:Frame):Null<JitOsrSlot> {
		if (!enabled || !JitMem.isAvailable()) return null;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return null;
		if (b.localCount > MAX_LOCALS || b.maxStack > MAX_STACK) return null;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN || entryPc < 0 || entryPc >= code.length) return null;
		var localCount = b.localCount;

		// Identify candidate immutable TypedArray locals from the live OSR frame (ARM64 only)
		var arrKind = [for (_ in 0...localCount) -1];
		var hasAnyArr = false;
		if (!JitMem.isX64() && f != null && ensureScratch()) {
			var fBase = f.base;
			var fS = f.S, fT = f.T;
			for (s in 0...localCount) {
				if (!fT[fBase + s]) {
					var sv:Dynamic = fS[fBase + s];
					if (Std.isOfType(sv, TypedArrays.JsTypedArray)) {
						var ta:TypedArrays.JsTypedArray = cast sv;
						if (isOsrTypedArrayKind(ta.kind) && ta.buffer.data != null && ta.count >= 0) {
							arrKind[s] = ta.kind;
							hasAnyArr = true;
						}
					}
				}
			}
		}

		// Pre-scan reachable region from entryPc to disqualify any arrKind local that is written inside the loop
		if (hasAnyArr) {
			var preVis = new Map<Int, Bool>();
			var preWl:Array<Int> = [entryPc];
			preVis.set(entryPc, true);
			inline function preEnq(s:Int) {
				if (s >= 0 && s < code.length && !preVis.exists(s)) {
					preVis.set(s, true);
					preWl.push(s);
				}
			}
			while (preWl.length > 0) {
				var p = preWl.pop();
				var op = code[p];
				switch op {
					case Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc | Op.set_loc_uninitialized
						| Op.inc_loc | Op.dec_loc | Op.add_loc_loc:
						var s = code[p + 1];
						if (s >= 0 && s < localCount) arrKind[s] = -1;
					case _:
				}
				var nextPc = p + 1 + Op.SIZE[op];
				switch op {
					case Op.goto_: preEnq(code[p + 1]);
					case Op.if_false | Op.if_true: preEnq(code[p + 1]); preEnq(nextPc);
					case Op.cmp_jump: preEnq(code[p + 3]); preEnq(nextPc);
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: preEnq(code[p + 5]); preEnq(nextPc);
					case Op.return_ | Op.return_undef:
					case _ if (isSupported(op) || boolProdKind(op) >= 0 || op == Op.get_loc_array_el || op == Op.get_array_el || op == Op.put_array_el):
						preEnq(nextPc);
					case _:
				}
			}
			hasAnyArr = false;
			for (s in 0...localCount) if (arrKind[s] >= 0) { hasAnyArr = true; break; }
		}

		// Pass 0: BFS reachability + static relative stack depth & array-base stack shape from entryPc.
		// Any unsupported op or op that pops below entryRelSp (relDepth < 0) becomes a clean deopt exit.
		var visited = new Map<Int, Int>();
		var stackShape = new Map<Int, Array<Int>>();
		var deoptPcs = new Map<Int, Bool>();
		var pairedBranches = new Map<Int, Bool>();
		var arrUsed = [for (_ in 0...localCount) false];
		var hasArrWrites = false;
		var hasBackEdge = false;
		var maxLoopPc = entryPc;
		var wl:Array<Int> = [entryPc];
		visited.set(entryPc, 0);
		stackShape.set(entryPc, []);

		inline function shapesEq(a:Array<Int>, b:Array<Int>):Bool {
			if (a.length != b.length) return false;
			var ok = true;
			for (i in 0...a.length) if (a[i] != b[i]) { ok = false; break; }
			return ok;
		}

		inline function enqueue(s:Int, d:Int, sh:Array<Int>, fromPc:Int):Bool {
			if (s == entryPc) hasBackEdge = true;
			if (s <= fromPc && fromPc > maxLoopPc) maxLoopPc = fromPc;
			if (s < 0 || s >= code.length) return false;
			if (visited.exists(s)) return visited.get(s) == d && shapesEq(stackShape.get(s), sh);
			visited.set(s, d);
			stackShape.set(s, sh);
			wl.push(s);
			return true;
		}

		while (wl.length > 0) {
			var p = wl.pop();
			var curDepth = visited.get(p);
			var curSh = stackShape.get(p);
			var op = code[p];
			var bk = boolProdKind(op);
			if (bk >= 0) {
				var q = p + 1;
				var inner:Array<Int> = [];
				while (q < code.length && code[q] == Op.lnot) {
					inner.push(q);
					q++;
				}
				if (q < code.length && (code[q] == Op.if_false || code[q] == Op.if_true)) {
					var pop = bk <= 5 ? 2 : (bk <= 7 ? 0 : 1);
					var okPop = curDepth - pop >= 0;
					if (okPop) for (k in (curDepth - pop)...curDepth) if (curSh[k] >= 0) { okPop = false; break; }
					if (!okPop) {
						deoptPcs.set(p, true);
						continue;
					}
					for (ip in inner) pairedBranches.set(ip, true);
					pairedBranches.set(q, true);
					var nextDepth = curDepth - pop;
					var nextSh = pop > 0 ? curSh.slice(0, nextDepth) : curSh;
					var target = code[q + 1];
					var afterPc = q + 2;
					if (!enqueue(target, nextDepth, nextSh, q) || !enqueue(afterPc, nextDepth, nextSh, q)) return null;
				} else {
					deoptPcs.set(p, true);
				}
				continue;
			}
			// TypedArray fast-path ops (ARM64 OSR only)
			if (hasAnyArr && op == Op.get_loc_array_el) {
				var al = code[p + 1], il = code[p + 2];
				if (al >= 0 && al < localCount && arrKind[al] >= 0 && il >= 0 && il < localCount && arrKind[il] < 0) {
					arrUsed[al] = true;
					var nextSh = curSh.copy();
					nextSh.push(-1);
					if (!enqueue(p + 3, curDepth + 1, nextSh, p)) return null;
				} else {
					deoptPcs.set(p, true);
				}
				continue;
			}
			if (hasAnyArr && op == Op.get_array_el) {
				if (curDepth >= 2 && curSh[curDepth - 1] == -1 && curSh[curDepth - 2] >= 0) {
					arrUsed[curSh[curDepth - 2]] = true;
					var nextSh = curSh.slice(0, curDepth - 2);
					nextSh.push(-1);
					if (!enqueue(p + 1, curDepth - 1, nextSh, p)) return null;
				} else {
					deoptPcs.set(p, true);
				}
				continue;
			}
			if (hasAnyArr && op == Op.put_array_el) {
				if (curDepth >= 3 && curSh[curDepth - 1] == -1 && curSh[curDepth - 2] == -1 && curSh[curDepth - 3] >= 0) {
					arrUsed[curSh[curDepth - 3]] = true;
					hasArrWrites = true;
					var nextSh = curSh.slice(0, curDepth - 3);
					if (!enqueue(p + 1, curDepth - 3, nextSh, p)) return null;
				} else {
					deoptPcs.set(p, true);
				}
				continue;
			}
			if (!isSupported(op)) {
				deoptPcs.set(p, true);
				continue;
			}
			var pop = opStackPop(op);
			var push = opStackPush(op);
			if (pop < 0 || push < 0 || curDepth - pop < 0) {
				deoptPcs.set(p, true);
				continue;
			}
			// Verify popped operands are numeric (except Op.drop which may drop an array base)
			var popOk = true;
			if (op != Op.drop) {
				for (k in (curDepth - pop)...curDepth) if (curSh[k] >= 0) { popOk = false; break; }
			}
			if (!popOk) {
				deoptPcs.set(p, true);
				continue;
			}
			var nextDepth = curDepth - pop + push;
			var nextSh:Array<Int>;
			if (pop == 0 && push == 0) {
				nextSh = curSh;
			} else if (hasAnyArr && (op == Op.get_loc || op == Op.get_loc_check) && arrKind[code[p + 1]] >= 0) {
				nextSh = curSh.copy();
				nextSh.push(code[p + 1]);
			} else {
				nextSh = pop > 0 ? curSh.slice(0, curDepth - pop) : curSh.copy();
				for (_ in 0...push) nextSh.push(-1);
			}
			var nextPc = p + 1 + Op.SIZE[op];
			switch op {
				case Op.goto_:
					if (!enqueue(code[p + 1], nextDepth, nextSh, p)) return null;
				case Op.if_false | Op.if_true:
					if (!enqueue(code[p + 1], nextDepth, nextSh, p) || !enqueue(nextPc, nextDepth, nextSh, p)) return null;
				case Op.cmp_jump:
					if (!enqueue(code[p + 3], nextDepth, nextSh, p) || !enqueue(nextPc, nextDepth, nextSh, p)) return null;
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					if (!enqueue(code[p + 5], nextDepth, nextSh, p) || !enqueue(nextPc, nextDepth, nextSh, p)) return null;
				case Op.return_ | Op.return_undef:
				case _:
					if (!enqueue(nextPc, nextDepth, nextSh, p)) return null;
			}
		}

		if (!hasBackEdge || deoptPcs.exists(entryPc)) return null;
		for (p in visited.keys()) {
			if (pairedBranches.exists(p)) return null;
		}

		var arrLocalsList:Null<Array<{slot:Int, kind:Int}>> = null;
		if (hasAnyArr) {
			for (s in 0...localCount) {
				if (arrUsed[s]) {
					if (arrLocalsList == null) arrLocalsList = [];
					arrLocalsList.push({slot: s, kind: arrKind[s]});
				}
			}
		}

		var numConsts = b.numConsts;
		var nConsts = numConsts != null ? numConsts.length : 0;
		var limitConstIdx = nConsts;
		var powFnConstIdx = nConsts + 1;
		var int52ConstIdx = nConsts + 2;
		var arrBufConstIdx = nConsts + 3;
		var constBuf = JitMem.allocOffHeap((nConsts + 4) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nConsts) constF[i] = numConsts[i];
		constF[limitConstIdx] = 2147483648.0;
		constF[int52ConstIdx] = 4503599627370496.0;
		var constP:Ptr<Ptr> = constBuf.raw();
		constP[powFnConstIdx] = Callback.addr(jsPow);
		constP[arrBufConstIdx] = scratchArrs;

		if (JitMem.isX64()) {
			var res = JitX64.emitTier1AOsr(b, entryPc, visited, deoptPcs, limitConstIdx, powFnConstIdx);
			if (res == null) {
				JitMem.freeOffHeap(constBuf);
				return null;
			}
			var entry = JitMem.emitBytes(res.bytes);
			if (entry.isNull()) {
				JitMem.freeOffHeap(constBuf);
				return null;
			}
			compiledCount++;
			osrCompiledCount++;
			return new JitOsrSlot(entryPc, 1, entry, constBuf, b.localCount, res.usedLocals, null, null, maxLoopPc);
		}

		var a = new Arm64();

		// Pass 1: create labels for branch targets & count local references in visited region
		var pcLabels = new Map<Int, Int>();
		pcLabels.set(entryPc, a.newLabel());
		var localRefs = [for (_ in 0...localCount) 0];
		var scanPc = 0;
		while (scanPc < code.length) {
			var opPc = scanPc;
			var op = code[scanPc++];
			if (visited.exists(opPc) && !deoptPcs.exists(opPc)) {
				var bk = boolProdKind(op);
				if (bk >= 0) {
					while (scanPc < code.length && code[scanPc] == Op.lnot) scanPc++;
					var brOp = code[scanPc++];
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
					case Op.get_loc | Op.get_loc_check:
						var s = code[scanPc];
						if (arrKind[s] < 0) localRefs[s]++;
					case Op.get_loc_array_el:
						localRefs[code[scanPc + 1]]++;
					case Op.put_loc | Op.put_loc_check | Op.put_loc_check_init | Op.set_loc | Op.inc_loc | Op.dec_loc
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

		// Assign top 8 most-referenced locals to callee-saved FP registers D8..D15
		var localReg = [for (_ in 0...localCount) -1];
		var usedLocals = [for (s in 0...localCount) localRefs[s] > 0];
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
		var frameSize = 80 + fpPairs * 16;

		var epilogueOk = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueBail = a.newLabel();
		var epilogueDeopt = a.newLabel();

		// ---- OSR Prologue ----
		a.stpPre(Arm64.X29, Arm64.X30, -frameSize);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);
		a.stpOff(Arm64.X25, Arm64.X26, 64);
		for (p in 0...fpPairs) {
			a.stpDOff(Arm64.D8 + p * 2, Arm64.D8 + p * 2 + 1, 80 + p * 16);
		}

		a.movX(Arm64.X19, Arm64.X0); // locals (double*)
		a.movX(Arm64.X20, Arm64.X1); // stack  (double*)
		a.movX(Arm64.X21, Arm64.X2); // tags   (uint8_t*)
		a.movX(Arm64.X22, Arm64.X3); // consts (double*)
		a.movX(Arm64.X23, Arm64.X5); // sp = initSp (from interpreter)
		a.movzX(Arm64.X24, 0);       // initializedMask = 0
		a.movX(Arm64.X25, Arm64.X4); // depthRemaining
		a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx);
		a.fmovOne(Arm64.D4);

		// Materialize all live referenced locals from interpreter scratch buffer into X24 mask & D8..D15
		for (s in 0...localCount) {
			if (localRefs[s] == 0) continue;
			a.ldrb(Arm64.X9, Arm64.X21, s);
			a.orrXShift(Arm64.X24, Arm64.X24, Arm64.X9, s);
			if (localReg[s] >= 0) a.ldrD(localReg[s], Arm64.X19, s);
		}
		a.b(pcLabels.get(entryPc));

		var inlineDeopts:Array<{lbl:Int, pc:Int, spDelta:Int}> = [];
		var deoptShapes:Null<Map<Int, Array<Int>>> = hasAnyArr ? new Map<Int, Array<Int>>() : null;
		var curOpPc = 0;

		function makeFail(spDelta:Int):Int {
			if (!hasArrWrites) return epilogueBail;
			var lbl = a.newLabel();
			inlineDeopts.push({lbl: lbl, pc: curOpPc, spDelta: spDelta});
			if (deoptShapes != null) deoptShapes.set(curOpPc, stackShape.get(curOpPc));
			return lbl;
		}
		inline function pushD(dReg:Int) {
			a.strDIdx(dReg, Arm64.X20, Arm64.X23);
			a.addXImm(Arm64.X23, Arm64.X23, 1);
		}
		inline function popD(dReg:Int) {
			a.subXImm(Arm64.X23, Arm64.X23, 1);
			a.ldrDIdx(dReg, Arm64.X20, Arm64.X23);
		}
		inline function guardLocal(slot:Int, fail = -1) {
			a.tbzX(Arm64.X24, slot, fail >= 0 ? fail : makeFail(0));
		}
		inline function markLocalNum(slot:Int) {
			a.orrXBit(Arm64.X24, Arm64.X24, slot);
		}
		inline function clearLocalInit(slot:Int) {
			a.andXClearBit(Arm64.X24, Arm64.X24, slot);
		}
		inline function toInt32Guarded(wReg:Int, dReg:Int, fail:Int) {
			a.ldrD(Arm64.D2, Arm64.X22, int52ConstIdx);
			a.fabs(Arm64.D3, dReg);
			a.fcmp(Arm64.D3, Arm64.D2);
			a.bCond(Arm64.COND_CS, fail);
			a.fcvtzsX(wReg, dReg);
		}
		function emitTypedLoad(al:Int, fail:Int) {
			a.fcvtzsW(Arm64.X9, Arm64.D0);
			a.scvtfW(Arm64.D2, Arm64.X9);
			a.fcmp(Arm64.D0, Arm64.D2);
			a.bCond(Arm64.COND_NE, fail);
			a.ldrX(Arm64.X12, Arm64.X22, arrBufConstIdx);
			a.ldrX(Arm64.X10, Arm64.X12, al * 2 + 1);
			a.cmpX(Arm64.X9, Arm64.X10);
			a.bCond(Arm64.COND_CS, fail);
			a.ldrX(Arm64.X11, Arm64.X12, al * 2);
			switch arrKind[al] {
				case TypedArrays.UINT8:
					a.ldrbIdx(Arm64.X9, Arm64.X11, Arm64.X9);
					a.ucvtfW(Arm64.D0, Arm64.X9);
				case TypedArrays.INT32:
					a.ldrWIdx(Arm64.X9, Arm64.X11, Arm64.X9);
					a.scvtfW(Arm64.D0, Arm64.X9);
				case TypedArrays.UINT32:
					a.ldrWIdx(Arm64.X9, Arm64.X11, Arm64.X9);
					a.ucvtfW(Arm64.D0, Arm64.X9);
				case TypedArrays.FLOAT32:
					a.ldrSIdx(Arm64.D0, Arm64.X11, Arm64.X9);
					a.fcvtDFromS(Arm64.D0, Arm64.D0);
				case _:
					a.ldrDIdx(Arm64.D0, Arm64.X11, Arm64.X9);
			}
		}
		function emitTypedStore(al:Int, fail:Int) {
			a.fcvtzsW(Arm64.X9, Arm64.D0);
			a.scvtfW(Arm64.D2, Arm64.X9);
			a.fcmp(Arm64.D0, Arm64.D2);
			a.bCond(Arm64.COND_NE, fail);
			a.ldrX(Arm64.X12, Arm64.X22, arrBufConstIdx);
			a.ldrX(Arm64.X10, Arm64.X12, al * 2 + 1);
			a.cmpX(Arm64.X9, Arm64.X10);
			a.bCond(Arm64.COND_CS, fail);
			switch arrKind[al] {
				case TypedArrays.UINT8:
					toInt32Guarded(Arm64.X11, Arm64.D1, fail);
					a.ldrX(Arm64.X12, Arm64.X22, arrBufConstIdx);
					a.ldrX(Arm64.X12, Arm64.X12, al * 2);
					a.strbIdx(Arm64.X11, Arm64.X12, Arm64.X9);
				case TypedArrays.INT32 | TypedArrays.UINT32:
					toInt32Guarded(Arm64.X11, Arm64.D1, fail);
					a.ldrX(Arm64.X12, Arm64.X22, arrBufConstIdx);
					a.ldrX(Arm64.X12, Arm64.X12, al * 2);
					a.strWIdx(Arm64.X11, Arm64.X12, Arm64.X9);
				case TypedArrays.FLOAT32:
					a.ldrX(Arm64.X12, Arm64.X12, al * 2);
					a.fcvtSFromD(Arm64.D2, Arm64.D1);
					a.strSIdx(Arm64.D2, Arm64.X12, Arm64.X9);
				case _:
					a.ldrX(Arm64.X12, Arm64.X12, al * 2);
					a.strDIdx(Arm64.D1, Arm64.X12, Arm64.X9);
			}
		}
		inline function isGetLoc(op:Int):Bool {
			return op == Op.get_loc || op == Op.get_loc_check;
		}
		inline function isPutLoc(op:Int):Bool {
			return op == Op.put_loc || op == Op.put_loc_check || op == Op.put_loc_check_init;
		}
		inline function canFuseAt(p:Int):Bool {
			return p < code.length && !pcLabels.exists(p) && visited.exists(p) && !deoptPcs.exists(p);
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
				if (deoptShapes != null) deoptShapes.set(pc, stackShape.get(pc));
				a.movImm32(Arm64.X0, DEOPT_FLAG | (pc << 8));
				a.b(epilogueDeopt);
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}
			curOpPc = pc;

			var op0 = code[pc];
			if (op0 == Op.push_num && canFuseAt(pc + 2) && isPutLoc(code[pc + 2])) {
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
			if (isGetLoc(op0) && arrKind[code[pc + 1]] < 0) {
				var la = code[pc + 1];
				var p1 = pc + 2;
				if (canFuseAt(p1)) {
					var op1 = code[p1];
					if (op1 == Op.return_) {
						guardLocal(la);
						var ra = loadLocReg(la, Arm64.D0);
						a.strD(ra, Arm64.X20, 0);
						a.b(epilogueOk);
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
							if (op1 == Op.post_inc) a.fadd(r, r, Arm64.D4) else a.fsub(r, r, Arm64.D4);
						} else {
							a.ldrD(Arm64.D0, Arm64.X19, la);
							if (op1 == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D4) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
							a.strD(Arm64.D0, Arm64.X19, la);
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
							if (op1 == Op.inc) a.fadd(r, r, Arm64.D4) else a.fsub(r, r, Arm64.D4);
						} else {
							a.ldrD(Arm64.D0, Arm64.X19, la);
							if (op1 == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D4) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D4);
							a.strD(Arm64.D0, Arm64.X19, la);
						}
						pc = p1 + 3;
						continue;
					}
					if (isGetLoc(op1) && arrKind[code[p1 + 1]] < 0 && canFuseAt(p1 + 2)) {
						var lb = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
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
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& canFuseAt(p2 + 1)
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
					if (op1 == Op.push_num && canFuseAt(p1 + 2)) {
						var ci = code[p1 + 1];
						var p2 = p1 + 2;
						var op2 = code[p2];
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
						if ((op2 == Op.add || op2 == Op.sub || op2 == Op.mul || op2 == Op.div)
							&& canFuseAt(p2 + 1)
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
					if (jt) a.b(tgtLbl);
				} else if (bk == 7) {
					if (!jt) a.b(tgtLbl);
				} else if (bk == 8) {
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
					if (arrKind[slot] >= 0) {
						// Reserve stack slot for static TypedArray base (no float value needed)
						a.addXImm(Arm64.X23, Arm64.X23, 1);
					} else {
						guardLocal(slot);
						var r = localReg[slot];
						if (r >= 0) pushD(r) else {
							a.ldrD(Arm64.D0, Arm64.X19, slot);
							pushD(Arm64.D0);
						}
					}
				case Op.get_loc_array_el:
					var al = code[pc++], il = code[pc++];
					var fail = makeFail(0);
					guardLocal(il, fail);
					var ri = loadLocReg(il, Arm64.D0);
					if (ri != Arm64.D0) a.fmovD(Arm64.D0, ri);
					emitTypedLoad(al, fail);
					pushD(Arm64.D0);
				case Op.get_array_el:
					var sh = stackShape.get(curOpPc);
					var al = sh[sh.length - 2];
					var fail = makeFail(0);
					a.subXImm(Arm64.X13, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X13);
					emitTypedLoad(al, fail);
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.subXImm(Arm64.X13, Arm64.X23, 1);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X13);
				case Op.put_array_el:
					var sh = stackShape.get(curOpPc);
					var al = sh[sh.length - 3];
					var fail = makeFail(0);
					a.subXImm(Arm64.X13, Arm64.X23, 1);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X13);
					a.subXImm(Arm64.X13, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X13);
					emitTypedStore(al, fail);
					a.subXImm(Arm64.X23, Arm64.X23, 3);
				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					var r = localReg[slot];
					if (r >= 0) popD(r) else {
						popD(Arm64.D0);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
					markLocalNum(slot);
				case Op.put_loc_check:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) popD(r) else {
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
					if (r >= 0) a.ldrDIdx(r, Arm64.X20, Arm64.X9) else {
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
					markLocalNum(slot);
				case Op.inc_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) a.fadd(r, r, Arm64.D4) else {
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.fadd(Arm64.D0, Arm64.D0, Arm64.D4);
						a.strD(Arm64.D0, Arm64.X19, slot);
					}
				case Op.dec_loc:
					var slot = code[pc++];
					guardLocal(slot);
					var r = localReg[slot];
					if (r >= 0) a.fsub(r, r, Arm64.D4) else {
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
					var rs = loadLocReg(slot, Arm64.D0);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fadd(Arm64.D0, rs, Arm64.D1);
					pushD(Arm64.D0);
				case Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					guardLocal(slot);
					var rs = loadLocReg(slot, Arm64.D0);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fsub(Arm64.D0, rs, Arm64.D1);
					pushD(Arm64.D0);
				case Op.drop:
					a.subXImm(Arm64.X23, Arm64.X23, 1);
				case Op.nip:
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.movX(Arm64.X23, Arm64.X9);
				case Op.nip1:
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
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.subXImm(Arm64.X10, Arm64.X23, 2);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.addXImm(Arm64.X23, Arm64.X23, 1);
				case Op.dup2:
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
					var modFail = makeFail(2);
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.fsub(Arm64.D3, Arm64.D1, Arm64.D1);
					a.fcmpZero(Arm64.D3);
					a.bCond(Arm64.COND_VS, modFail);
					a.fdiv(Arm64.D2, Arm64.D0, Arm64.D1);
					a.frintz(Arm64.D2, Arm64.D2);
					a.fabs(Arm64.D3, Arm64.D2);
					a.fcmp(Arm64.D3, Arm64.D5);
					a.bCond(Arm64.COND_CS, modFail);
					a.fmsub(Arm64.D2, Arm64.D2, Arm64.D1, Arm64.D0);
					a.fmovXFromD(Arm64.X9, Arm64.D0);
					var modZero = a.newLabel();
					var modDone = a.newLabel();
					a.fcmpZero(Arm64.D2);
					a.bCond(Arm64.COND_EQ, modZero);
					a.fmovXFromD(Arm64.X10, Arm64.D2);
					a.eorX(Arm64.X9, Arm64.X9, Arm64.X10);
					a.tbnzX(Arm64.X9, 63, modFail);
					a.b(modDone);
					a.bind(modZero);
					a.fabs(Arm64.D2, Arm64.D2);
					a.tbzX(Arm64.X9, 63, modDone);
					a.fneg(Arm64.D2, Arm64.D2);
					a.bind(modDone);
					pushD(Arm64.D2);
				case Op.pow:
					popD(Arm64.D1);
					popD(Arm64.D0);
					a.ldrX(Arm64.X9, Arm64.X22, powFnConstIdx);
					a.blr(Arm64.X9);
					a.fmovOne(Arm64.D4);
					a.ldrD(Arm64.D5, Arm64.X22, limitConstIdx);
					pushD(Arm64.D0);
				case Op.neg:
					popD(Arm64.D0);
					a.fneg(Arm64.D0, Arm64.D0);
					pushD(Arm64.D0);
				case Op.plus:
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
					var bitFail = makeFail(2);
					popD(Arm64.D1);
					popD(Arm64.D0);
					toInt32Guarded(Arm64.X9, Arm64.D0, bitFail);
					toInt32Guarded(Arm64.X10, Arm64.D1, bitFail);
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
					var notFail = makeFail(1);
					popD(Arm64.D0);
					toInt32Guarded(Arm64.X9, Arm64.D0, notFail);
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
					var rs = loadLocReg(slot, Arm64.D0);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fcmp(rs, Arm64.D1);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));
				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					guardLocal(la);
					guardLocal(lb);
					var ra = loadLocReg(la, Arm64.D0);
					var rb = loadLocReg(lb, Arm64.D1);
					a.fcmp(ra, rb);
					a.bCond(cmpCond(kind, jt), pcLabels.get(target));
				case Op.if_false:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					popD(Arm64.D0);
					a.fcmpZero(Arm64.D0);
					a.bCond(Arm64.COND_EQ, tgtLbl);
					a.bCond(Arm64.COND_VS, tgtLbl);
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

		// ---- Inline guard deopt stubs (used when hasArrWrites is true) ----
		for (d in inlineDeopts) {
			a.bind(d.lbl);
			if (d.spDelta > 0) a.addXImm(Arm64.X23, Arm64.X23, d.spDelta);
			a.movImm32(Arm64.X0, DEOPT_FLAG | (d.pc << 8));
			a.b(epilogueDeopt);
		}

		// ---- Epilogues ----
		var epilogueDone = a.newLabel();
		a.bind(epilogueDeopt);
		for (s in 0...localCount) {
			if (localReg[s] >= 0) a.strD(localReg[s], Arm64.X19, s);
		}
		a.strX(Arm64.X24, Arm64.X20, MAX_STACK);
		a.orrXShift(Arm64.X0, Arm64.X0, Arm64.X23, 0);
		a.b(epilogueDone);

		a.bind(epilogueUndef);
		a.movzX(Arm64.X0, 1);
		a.b(epilogueDone);

		a.bind(epilogueBail);
		a.movImm32(Arm64.X0, -1);
		a.b(epilogueDone);

		a.bind(epilogueOk);
		a.movzX(Arm64.X0, 0);

		a.bind(epilogueDone);
		for (p in 0...fpPairs) {
			var idx = fpPairs - 1 - p;
			a.ldpDOff(Arm64.D8 + idx * 2, Arm64.D8 + idx * 2 + 1, 80 + idx * 16);
		}
		a.ldpOff(Arm64.X25, Arm64.X26, 64);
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
		osrCompiledCount++;
		return new JitOsrSlot(entryPc, 1, entry, constBuf, localCount, usedLocals, arrLocalsList, deoptShapes, maxLoopPc);
	}

	static function runOsrTier1A(f:Frame, slot:JitOsrSlot, sp:Int):Int {
		if (inUse || !ensureScratch()) return 0;
		var localCount = slot.localCount;
		var base = f.base;
		var stackBase = f.stackBase;
		var entryRelSp = sp - stackBase;
		if (entryRelSp < 0 || entryRelSp > MAX_STACK) return 0;

		var S = f.S, N = f.N, T = f.T;
		if (slot.arrLocals != null) {
			var arrPtrs:Ptr<Ptr> = scratchArrs.raw();
			var arrLens:Ptr<I64> = scratchArrs.raw();
			for (al in slot.arrLocals) {
				var s = al.slot;
				if (T[base + s]) return 0;
				var sv:Dynamic = S[base + s];
				if (!Std.isOfType(sv, TypedArrays.JsTypedArray)) return 0;
				var ta:TypedArrays.JsTypedArray = cast sv;
				if (ta.kind != al.kind || ta.count < 0) return 0;
				var data = ta.buffer.data;
				var w = TypedArrays.WIDTHS[ta.kind];
				if (data == null || ta.offset + ta.count * w > data.length) return 0;
				arrPtrs[s * 2] = BytesPtr.of(data, ta.offset, ta.count * w);
				arrLens[s * 2 + 1] = (ta.count : I64);
			}
		}

		var locF:Ptr<Float> = scratchLocals.raw();
		var stkF:Ptr<Float> = scratchStack.raw();
		var tagsU:Ptr<UInt8> = scratchTags.raw();
		var used = slot.usedLocals;
		for (s in 0...localCount) {
			if (used[s] && T[base + s]) {
				locF[s] = N[base + s];
				tagsU[s] = 1;
			} else {
				tagsU[s] = 0;
			}
		}

		osrEntryCount++;
		inUse = true;
		var status:I64 = JitCall.call6Fast(slot.entry, scratchLocals, scratchStack, scratchTags, slot.consts, (MAX_NATIVE_DEPTH - 1 : I64), (entryRelSp : I64));
		inUse = false;

		if (status == (0 : I64)) {
			outIsNum = true;
			outNum = stkF[0];
			outUndef = false;
			outVal = null;
			return 1;
		}
		if (status == (1 : I64)) {
			outIsNum = false;
			outUndef = true;
			outVal = Lib.undef();
			return 1;
		}
		if (status >= (DEOPT_FLAG : I64)) {
			var packed = status.toInt();
			var exitPc = (packed & ~DEOPT_FLAG) >> 8;
			var exitSp = packed & 0xFF;
			var maskBytes:Ptr<UInt8> = scratchStack.add(MAX_STACK * 8).raw();
			for (s in 0...localCount) {
				if (!used[s]) continue;
				var isNumNow = (maskBytes[s >> 3] & (1 << (s & 7))) != 0;
				if (isNumNow) {
					N[base + s] = locF[s];
					T[base + s] = true;
				} else if (tagsU[s] == 1) {
					T[base + s] = false;
					S[base + s] = Run.UNINIT;
				}
			}
			var shape = slot.deoptShapes != null ? slot.deoptShapes.get(exitPc) : null;
			for (i in entryRelSp...exitSp) {
				var rel = i - entryRelSp;
				var arrSlot = shape != null && rel < shape.length ? shape[rel] : -1;
				if (arrSlot >= 0) {
					// (the local as it is now: one no native code read was not checked to be an array still)
					S[stackBase + i] = S[base + arrSlot];
					N[stackBase + i] = N[base + arrSlot];
					T[stackBase + i] = T[base + arrSlot];
				} else {
					N[stackBase + i] = stkF[i];
					T[stackBase + i] = true;
				}
			}
			f.pc = exitPc;
			f.sp = stackBase + exitSp;
			// Only count as a bailout when deopting inside the loop body (not a normal post-loop exit)
			if (slot.maxLoopPc < 0 || exitPc <= slot.maxLoopPc) slot.bails++;
			return 2;
		}
		// Speculative guard failure (-1): zero side effects, atomic rollback to interpreter at entryPc!
		bailoutCount++;
		osrBailoutCount++;
		slot.bails++;
		return 0;
	}

	// Attempt OSR entry at loop header `entryPc` with current interpreter frame `f` and stack pointer `sp`.
	// Returns:
	//   0 = not taken (continue interpreting at entryPc)
	//   1 = function returned (value in outIsNum / outNum / outVal)
	//   2 = clean deopt back to interpreter (f.pc, f.sp, and locals/stack already synced)
	// Throws on uncaught JS exception (locals/stack already synced for Run.exec try/catch).
	public static function tryOsr(f:Frame, entryPc:Int, sp:Int):Int {
		if (!enabled || !JitMem.isAvailable()) return 0;
		var b = f.c.code;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) {
			b.osrState = -1;
			return 0;
		}
		// (MirJit's where it runs alone (x86-64); while its code is compiled, or bailed, osrAgain more turns)
		var mir = MirTier.osr(f, entryPc, sp);
		if (mir >= 0) {
			if (mir > 0) osrEntryCount++;
			if (mir != 1) b.osrHits = osrThreshold - osrAgain;
			else {
				outIsNum = MirJit.outIsNum;
				outNum = MirJit.outNum;
				outVal = MirJit.outVal;
			}
			return mir;
		}
		var map:Map<Int, JitOsrSlot> = cast b.osrEntries;
		if (map == null) {
			map = new Map<Int, JitOsrSlot>();
			b.osrEntries = map;
		}
		var slot = map.get(entryPc);
		if (slot == null) {
			slot = compileOsr(b, entryPc, f);
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (slot == null && SlotsJit.enabled) {
				var comp:helder.js.eval.jit.SlotsJit.SlotsCompiled = b.jitState == 5 ? cast b.jitEntry : null;
				if (comp == null && (b.jitState == 0 || b.jitState == 6 || b.jitState == -1)) {
					comp = SlotsJit.compile(b);
					if (comp != null) {
						b.jitEntry = comp;
						b.jitState = 5;
					}
				}
				if (comp != null) {
					var osrEntry:Ptr = comp.findOsr(entryPc);
					if (!osrEntry.isNull()) {
						osrCompiledCount++;
						if (JitTrace.on()) JitTrace.osr(b, entryPc);
						slot = new JitOsrSlot(entryPc, 5, osrEntry, Ptr.nil(), b.localCount);
						slot.height = comp.osrHeight(entryPc);
					}
				}
			}
			#end
			if (slot == null) {
				slot = new JitOsrSlot(entryPc, 0, Ptr.nil(), Ptr.nil(), b.localCount);
			}
			map.set(entryPc, slot);
		}
		if (slot.tier <= 0) {
			b.osrHits = 0;
			return 0;
		}
		if (slot.bails >= MAX_OSR_BAILS) {
			b.osrHits = 0;
			return 0;
		}
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (slot.tier == 5) {
			if (sp != f.stackBase + slot.height || !SlotsJit.enabled) {
				b.osrHits = osrThreshold - osrAgain;
				return 0;
			}
			osrEntryCount++;
			if (SlotsJit.runAt(f, slot.entry)) {
				outIsNum = SlotsJit.outIsNum;
				outNum = SlotsJit.outNum;
				outVal = SlotsJit.outVal;
				return 1;
			}
			b.osrHits = osrThreshold - osrAgain;
			return 0;
		}
		#end
		var res = slot.tier == 1 ? runOsrTier1A(f, slot, sp) : 0;
		if (res == 0 || (res == 2 && (slot.maxLoopPc < 0 || f.pc <= slot.maxLoopPc))) {
			b.osrHits = 0;
		}
		return res;
	}
}
#else
class Jit {
	public static var enabled = false;
	public static var enableTier1A = false;
	public static var threshold = 8;
	public static var osrThreshold = 32;
	public static var compiledCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var osrCompiledCount(default, null) = 0;
	public static var osrEntryCount(default, null) = 0;
	public static var osrBailoutCount(default, null) = 0;
	public static var outNum:Float = 0.0;
	public static var outUndef:Bool = false;
	public static var outVal:Dynamic = null;
	public static var outIsNum:Bool = false;

	public static inline function tryCompile(b:Code):Void {}

	public static inline function tryRun(b:Code, fromN:Nums, fromT:Tags, at:Int, argc:Int, ?refs:Vector<Ref>):Bool
		return false;

	public static inline function tryRunArgs(b:Code, args:Array<Dynamic>):Bool
		return false;

	public static inline function tryOsr(f:Frame, entryPc:Int, sp:Int):Int
		return 0;

	public static inline function canCompile(b:Code):Bool
		return false;
}
#end
