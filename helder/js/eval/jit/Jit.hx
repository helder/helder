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

class CallSiteFeedback {
	public var state:Int = 0; // 0 = empty, 1 = monomorphic, 2 = polymorphic/megamorphic
	public var callee:Code = null;
	public var hits:Int = 0;

	public function new() {}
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
	// Tiers 1B (general code through callbacks) and 2 (polymorphic property
	// reads, small callees inlined): not in a release, where they cost what
	// they win (Speedometer 3.1 2% faster without) and 130 KB
	#if helder.release
	public static inline var enableTier1B = false;
	public static inline var enableTier2 = false;
	#else
	public static var enableTier1B = false;
	public static var enableTier2 = false;
	#end
	// Number of calls before attempting tier-up compilation.
	public static var threshold = 16;
	// Number of calls before attempting Tier 2 optimizing compilation with collected IC/callee feedback.
	public static var tier2Threshold = 64;
	// Number of backward-branch iterations before attempting OSR compilation/entry.
	public static var osrThreshold = 32;
	public static var compiledCount(default, null) = 0;
	public static var generalCompiledCount(default, null) = 0;
	public static var tier2CompiledCount(default, null) = 0;
	public static var polyIcSitesCompiled(default, null) = 0;
	public static var inlinedCallSites(default, null) = 0;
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

	static inline var MAX_LOCALS_GENERAL = 128;
	static inline var MAX_STACK_GENERAL = 128;
	static inline var MAX_BC_LEN_GENERAL = 4096;
	static inline var T1B_CAP = 65536;

	// Tier 1B helper table indices (passed in X24 as void** helpers)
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
	// Tier 2 off-heap per-frame object/callee cache pointers (loaded into X26..X28 in Tier 2 prologue)
	static inline var H_T2_META = 29;
	static inline var H_T2_OBJ_NUMS = 30;
	static inline var H_T2_OBJ_TAGS = 31;
	static inline var HELPER_COUNT = 32;

	// Tier 2 constants: up to 8 cached numeric slots per object (s0..s3 inline + slots[0..3] overflow)
	static inline var OBJ_SLOTS = 8;
	static inline var MAX_INLINE_BC = 128;
	static inline var MAX_INLINE_LOCALS = 16;
	static inline var MAX_INLINE_STACK = 16;
	static inline var MAX_INLINE_ARGS = 4;

	// Reusable off-heap scratch buffers for single-threaded Tier 1A execution
	// (allocated once via LibC.malloc; never traced by hxmc GC).
	static var scratchLocals:Ptr = Ptr.nil();
	static var scratchStack:Ptr = Ptr.nil();
	static var scratchTags:Ptr = Ptr.nil();
	static var scratchArrs:Ptr = Ptr.nil();
	static var inUse = false;

	// Re-entrant off-heap numeric/tag stack + GC-traced Haxe Frame stack for Tier 1B.
	// Zero raw GC pointers ever live in t1bNums/t1bTags or ARM64 JIT registers!
	static var t1bNums:Ptr = Ptr.nil();
	static var t1bTags:Ptr = Ptr.nil();
	static var t1bHelpers:Ptr = Ptr.nil();
	static var t1bTop = 0;
	static var t1bFrames:Array<Frame> = [];
	static var t1bOffs:Array<Int> = [];
	static var t1bDepth = 0;
	// Tier 2 off-heap metadata & object numeric-slot mirror (zero raw GC pointers!)
	static var t2Meta:Ptr = Ptr.nil();     // 2 * int64 per slot: [shapeId, funcId]
	static var t2ObjNums:Ptr = Ptr.nil();  // OBJ_SLOTS * double per slot
	static var t2ObjTags:Ptr = Ptr.nil();  // OBJ_SLOTS * uint8 per slot
	static var t2Active:Array<Bool> = [];
	static var t2FrameSlots:Array<Int> = [];
	// (a shape's and a code's ids, given once: 0 is none)
	static var nextShapeId = 1;
	static var nextCodeId = 1;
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
		if (!SlotsJit.enabled || enableTier1B || enableTier2) return false;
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
			if (b.jitHits == 2 && reuse(b)) return;
			if (b.jitHits < threshold) return;
			var comp = compile(b);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
				return;
			}
			if (enableTier1B) {
				var gen = compileGeneral(b);
				if (gen != null) {
					b.jitEntry = gen;
					b.jitState = 2;
					return;
				}
			}
			if (enableTier2 && canCompileGeneral(b)) {
				b.jitState = 4; // Warm up in interpreter to collect IC & callee feedback for Tier 2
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
		} else if (state == 4) {
			if (!enableTier2) {
				b.jitState = -1;
				return;
			}
			b.jitHits++;
			if (b.jitHits < tier2Threshold) return;
			var t2 = compileTier2(b);
			if (t2 != null) {
				b.jitEntry = t2;
				b.jitState = 2;
			} else {
				b.jitState = -1;
			}
		}
	}

	public static function tryRun(b:Code, fromN:Nums, fromT:Tags, at:Int, argc:Int, ?refs:Vector<Ref>):Bool {
		if (!enabled || inUse) return false;
		var state = b.jitState;
		if (state < 0 || state == 2 || state == 5) return false;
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
		if (state == 4) {
			if (!enableTier2) {
				b.jitState = -1;
				return false;
			}
			b.jitHits++;
			if (b.jitHits >= tier2Threshold) {
				var t2 = compileTier2(b);
				if (t2 != null) {
					b.jitEntry = t2;
					b.jitState = 2;
				} else {
					b.jitState = -1;
				}
			}
			return false;
		}
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits == 2 && reuse(b)) return false;
			if (b.jitHits < threshold) return false;
			var comp = compile(b, refs);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
			} else if (enableTier1B) {
				var gen = compileGeneral(b);
				if (gen != null) {
					b.jitEntry = gen;
					b.jitState = 2;
				} else {
					b.jitState = -1;
				}
				return false;
			} else if (enableTier2 && canCompileGeneral(b)) {
				b.jitState = 4;
				return false;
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
				b.jitState = -1;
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
		if (state < 0 || state == 2 || state == 5) return false;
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
		if (state == 4) {
			if (!enableTier2) {
				b.jitState = -1;
				return false;
			}
			b.jitHits++;
			if (b.jitHits >= tier2Threshold) {
				var t2 = compileTier2(b);
				if (t2 != null) {
					b.jitEntry = t2;
					b.jitState = 2;
				} else {
					b.jitState = -1;
				}
			}
			return false;
		}
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits < threshold) return false;
			var comp = compile(b);
			if (comp != null) {
				b.jitEntry = comp;
				b.jitState = 1;
			} else if (enableTier1B) {
				var gen = compileGeneral(b);
				if (gen != null) {
					b.jitEntry = gen;
					b.jitState = 2;
				} else {
					b.jitState = -1;
				}
				return false;
			} else if (enableTier2 && canCompileGeneral(b)) {
				b.jitState = 4;
				return false;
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
				b.jitState = -1;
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
				| Op.drop | Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump | Op.if_false | Op.if_true
				| Op.goto_ | Op.return_ | Op.return_undef | Op.nop | Op.line_num:
				0;
			case Op.push_num | Op.get_loc | Op.get_loc_check | Op.set_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.add_loc_loc | Op.add | Op.sub | Op.mul | Op.div | Op.mod | Op.pow | Op.neg | Op.plus | Op.inc | Op.dec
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
	// Tier 1B: GC-Safe General Baseline JIT (via JitCallSafe.call5)
	//
	// Safety invariants:
	//   1. ZERO raw GC pointers ever live in ARM64 registers, JIT stack, or
	//      off-heap buffers (t1bNums/t1bTags).
	//   2. Every boxed JS value lives in Run.values (f.S[f.base + slot]),
	//      which is traced by hxmc GC at all times.
	//   3. All object/array/string/call/slow-path ops go through @:hxmc.callback
	//      helpers taking ONLY integer arguments (slot/op/sp/pc).
	//   4. Full re-entrancy via t1bFrames/t1bOffs/t1bTop stacks for nested
	//      JIT -> callback -> JS -> JIT calls and exact JS exception propagation.
	// =========================================================================

	static function ensureT1b():Bool {
		if (!t1bHelpers.isNull()) return true;
		t1bNums = JitMem.allocOffHeap(T1B_CAP * 8);
		t1bTags = JitMem.allocOffHeap(T1B_CAP);
		t1bHelpers = JitMem.allocOffHeap(HELPER_COUNT * 8);
		if (t1bNums.isNull() || t1bTags.isNull() || t1bHelpers.isNull()) return false;
		var hp:Ptr<Ptr> = t1bHelpers.raw();
		hp[H_COPY_SLOT] = Callback.addr(hCopySlot);
		hp[H_SWAP_SLOT] = Callback.addr(hSwapSlot);
		hp[H_PUSH_CONST] = Callback.addr(hPushConst);
		hp[H_PUSH_SPECIAL] = Callback.addr(hPushSpecial);
		hp[H_GET_FIELD] = Callback.addr(hGetField);
		hp[H_GET_FIELD2] = Callback.addr(hGetField2);
		hp[H_GET_LOC_FIELD] = Callback.addr(hGetLocField);
		hp[H_GET_THIS_FIELD] = Callback.addr(hGetThisField);
		hp[H_PUT_FIELD] = Callback.addr(hPutField);
		hp[H_GET_ARRAY_EL] = Callback.addr(hGetArrayEl);
		hp[H_GET_LOC_ARRAY_EL] = Callback.addr(hGetLocArrayEl);
		hp[H_PUT_ARRAY_EL] = Callback.addr(hPutArrayEl);
		hp[H_PUT_ARRAY_EL_LOC_NUM] = Callback.addr(hPutArrayElLocNum);
		hp[H_GET_LENGTH] = Callback.addr(hGetLength);
		hp[H_GET_LOC_LENGTH] = Callback.addr(hGetLocLength);
		hp[H_CALL] = Callback.addr(hCall);
		hp[H_CALL_METHOD] = Callback.addr(hCallMethod);
		hp[H_BINOP] = Callback.addr(hBinOp);
		hp[H_UNOP] = Callback.addr(hUnOp);
		hp[H_TRUTH] = Callback.addr(hTruth);
		hp[H_CMP_JUMP] = Callback.addr(hCmpJump);
		hp[H_CMP_LOC_NUM] = Callback.addr(hCmpLocNum);
		hp[H_CMP_LOC_LOC] = Callback.addr(hCmpLocLoc);
		hp[H_LOC_SLOW] = Callback.addr(hLocSlow);
		hp[H_TDZ] = Callback.addr(hTdzError);
		hp[H_THROW] = Callback.addr(hThrow);
		hp[H_STACK_PERM] = Callback.addr(hStackPerm);
		hp[H_VAR_OP] = Callback.addr(hVarOp);
		hp[H_DEFINE_FIELD] = Callback.addr(hDefineField);
		hp[H_T2_META] = Ptr.nil();
		hp[H_T2_OBJ_NUMS] = Ptr.nil();
		hp[H_T2_OBJ_TAGS] = Ptr.nil();
		return true;
	}

	static function ensureT2():Bool {
		if (!ensureT1b()) return false;
		if (!t2Meta.isNull()) return true;
		t2Meta = JitMem.allocOffHeap(T1B_CAP * 16);
		t2ObjNums = JitMem.allocOffHeap(T1B_CAP * OBJ_SLOTS * 8);
		t2ObjTags = JitMem.allocOffHeap(T1B_CAP * OBJ_SLOTS);
		return !t2Meta.isNull() && !t2ObjNums.isNull() && !t2ObjTags.isNull();
	}

	static inline function isTier2Active():Bool
		return t1bDepth > 0 && t2Active[t1bDepth - 1];

	static inline function shapeIdOf(s:Shape):Int
		return s.jitId != 0 ? s.jitId : s.jitId = nextShapeId++;

	static inline function codeIdOf(c:Code):Int
		return c.jitId != 0 ? c.jitId : c.jitId = nextCodeId++;

	public static function recordCallFeedback(caller:Code, callPc:Int, callee:Code):Void {
		if (!enableTier2 || caller == null || callee == null) return;
		var m:Map<Int, CallSiteFeedback> = caller.jitCalls;
		if (m == null) caller.jitCalls = m = new Map<Int, CallSiteFeedback>();
		var fb = m.get(callPc);
		if (fb == null) {
			fb = new CallSiteFeedback();
			fb.state = 1;
			fb.callee = callee;
			fb.hits = 1;
			m.set(callPc, fb);
			return;
		}
		if (fb.state == 1) {
			if (fb.callee == callee) {
				fb.hits++;
			} else {
				fb.state = 2;
				fb.callee = null;
			}
		}
	}

	static inline function clearObjSlot(absSlot:Int):Void {
		var metaP:Ptr<I64> = t2Meta.raw();
		var mIdx = absSlot << 1;
		metaP[mIdx] = (0 : I64);
		metaP[mIdx + 1] = (0 : I64);
	}

	// (v typed here: a local inferred from a Dynamic takes the type of its first use, `(v : Float)` made every value a number)
	static inline function cacheNum(numP:Ptr<Float>, tagP:Ptr<UInt8>, at:Int, v:Dynamic):Void {
		if (Std.isOfType(v, Float)) {
			numP[at] = (v : Float);
			tagP[at] = 1;
		} else tagP[at] = 0;
	}

	static function cacheObjSlot(absSlot:Int, v:Dynamic, needFuncId = true):Void {
		var metaP:Ptr<I64> = t2Meta.raw();
		var mIdx = absSlot << 1;
		if (Std.isOfType(v, JsObject)) {
			var obj:JsObject = cast v;
			if (needFuncId && Std.isOfType(v, JsFunction)) {
				var fn:JsFunction = cast v;
				var cl:Closure = fn.code;
				metaP[mIdx + 1] = cl != null && cl.code != null ? (codeIdOf(cl.code) : I64) : (0 : I64);
			} else {
				metaP[mIdx + 1] = (0 : I64);
			}
			if (obj.bits & JsObject.PROXY == 0) {
				var s = obj.shape;
				if (!s.dict) {
					metaP[mIdx] = (s.id : I64);
					var n = s.size();
					if (n > OBJ_SLOTS) n = OBJ_SLOTS;
					var numP:Ptr<Float> = t2ObjNums.raw();
					var tagP:Ptr<UInt8> = t2ObjTags.raw();
					var base = absSlot * OBJ_SLOTS;
					if (n > 0) cacheNum(numP, tagP, base, obj.s0);
					if (n > 1) cacheNum(numP, tagP, base + 1, obj.s1);
					if (n > 2) cacheNum(numP, tagP, base + 2, obj.s2);
					if (n > 3) cacheNum(numP, tagP, base + 3, obj.s3);
					if (n > 4 && obj.slots != null) {
						var sl = obj.slots;
						var ov = n - 4;
						if (ov > sl.length) ov = sl.length;
						for (k in 0...ov) cacheNum(numP, tagP, base + 4 + k, sl[k]);
					}
					return;
				}
			}
		} else {
			metaP[mIdx + 1] = (0 : I64);
		}
		metaP[mIdx] = (0 : I64);
	}

	static function copyObjCache(dstAbs:Int, srcAbs:Int):Void {
		var metaP:Ptr<I64> = t2Meta.raw();
		var sIdx = srcAbs << 1;
		var dIdx = dstAbs << 1;
		var sid = metaP[sIdx];
		metaP[dIdx] = sid;
		metaP[dIdx + 1] = metaP[sIdx + 1];
		if (sid != (0 : I64)) {
			var numP:Ptr<Float> = t2ObjNums.raw();
			var tagP:Ptr<UInt8> = t2ObjTags.raw();
			var sb = srcAbs * OBJ_SLOTS;
			var db = dstAbs * OBJ_SLOTS;
			for (k in 0...OBJ_SLOTS) {
				var t = tagP[sb + k];
				tagP[db + k] = t;
				if (t == 1) numP[db + k] = numP[sb + k];
			}
		}
	}

	// (a helper that may have run the program's code, a getter's or a
	// valueOf's: what the frame's slots mirror of their objects is stale)
	static function invalidateObjCache(off:Int, count:Int):Void {
		var metaP:Ptr<I64> = t2Meta.raw();
		for (i in 0...count) {
			metaP[(off + i) << 1] = (0 : I64);
		}
	}

	// A property was written or other code may have run (a call, a getter, a valueOf): the frame's cached objects may be stale.
	static inline function dirty(off:Int):Void
		if (isTier2Active()) invalidateObjCache(off, t2FrameSlots[t1bDepth - 1]);

	// (an object's conversion to a primitive runs code of its own)
	static inline function converts(f:Frame, off:Int, slot:Int):Bool {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		return tagP[off + slot] == 0 && Std.isOfType(f.S[f.base + slot], JsObject);
	}

	// Execute a Tier 1B or Tier 2 compiled function on an already-initialized Run.Frame.
	// Returns true when handled (result in outIsNum / outNum / outVal); throws on JS exception.
	public static function runGeneral(f:Frame):Bool {
		if (!enabled) return false;
		var b = f.c.code;
		var comp:JitCompiled = cast b.jitEntry;
		if (comp == null || (comp.tier != 2 && comp.tier != 3)) return false;
		if (comp.tier == 2 && enableTier2 && !comp.tier2Tried) {
			b.jitHits++;
			if (b.jitHits >= tier2Threshold) {
				comp.tier2Tried = true;
				var t2 = compileTier2(b);
				if (t2 != null) {
					b.jitEntry = t2;
					comp = t2;
				}
			}
		}
		var isT2 = comp.tier == 3;
		if (isT2 ? !ensureT2() : !ensureT1b()) return false;
		var localCount = b.localCount;
		var baseSlots = localCount + b.maxStack;
		var slots = baseSlots + comp.extraSlots;
		if (t1bTop + slots > T1B_CAP) return false;

		var off = t1bTop;
		t1bTop = off + slots;

		var base = f.base;
		var N = f.N, T = f.T;
		var numP:Ptr<Float> = t1bNums.raw();
		var tagP:Ptr<UInt8> = t1bTags.raw();
		if (isT2) {
			var needFn = comp.hasInlined;
			for (i in 0...localCount) {
				if (T[base + i]) {
					numP[off + i] = N[base + i];
					tagP[off + i] = 1;
					clearObjSlot(off + i);
				} else {
					tagP[off + i] = 0;
					cacheObjSlot(off + i, f.S[base + i], needFn);
				}
			}
			// Cache `this` at slot baseSlots only when used by get_this_field poly IC
			if (comp.cacheThis) cacheObjSlot(off + baseSlots, f.self, false);
		} else {
			for (i in 0...localCount) {
				if (T[base + i]) {
					numP[off + i] = N[base + i];
					tagP[off + i] = 1;
				} else {
					tagP[off + i] = 0;
				}
			}
		}

		var d = t1bDepth++;
		if (d < t1bFrames.length) {
			t1bFrames[d] = f;
			t1bOffs[d] = off;
			t2Active[d] = isT2;
			t2FrameSlots[d] = baseSlots + 1;
		} else {
			t1bFrames.push(f);
			t1bOffs.push(off);
			t2Active.push(isT2);
			t2FrameSlots.push(baseSlots + 1);
		}

		if (isT2) {
			var hp:Ptr<Ptr> = t1bHelpers.raw();
			hp[H_T2_META] = t2Meta.add(off * 16);
			hp[H_T2_OBJ_NUMS] = t2ObjNums.add(off * OBJ_SLOTS * 8);
			hp[H_T2_OBJ_TAGS] = t2ObjTags.add(off * OBJ_SLOTS);
		}

		var numsPtr = t1bNums.add(off * 8);
		var stkNumsPtr = t1bNums.add((off + localCount) * 8);
		var tagsPtr = t1bTags.add(off);
		var status:I64 = JitCallSafe.call5(comp.entry, numsPtr, stkNumsPtr, tagsPtr, comp.consts, t1bHelpers);

		t1bFrames[d] = null;
		t2Active[d] = false;
		t1bDepth = d;
		t1bTop = off;

		if (status == (0 : I64)) {
			if (tagP[off + localCount] == 1) {
				outIsNum = true;
				outNum = numP[off + localCount];
				outVal = null;
			} else {
				outIsNum = false;
				outVal = f.S[f.base + localCount];
			}
			return true;
		}
		if (status == (1 : I64)) {
			outIsNum = false;
			outVal = Lib.undef();
			return true;
		}
		if (status == (-2 : I64)) {
			var err = thrownError;
			thrownError = null;
			throw err;
		}
		return false;
	}

	// ---- Tier 1B internal slot accessors ----

	static inline function curFrame():Frame
		return t1bFrames[t1bDepth - 1];

	static inline function curOff():Int
		return t1bOffs[t1bDepth - 1];

	static inline function readSlot(f:Frame, off:Int, slot:Int):Dynamic {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		if (tagP[off + slot] == 1) {
			var numP:Ptr<Float> = t1bNums.raw();
			return (numP[off + slot] : Dynamic);
		}
		return f.S[f.base + slot];
	}

	static inline function writeSlot(f:Frame, off:Int, slot:Int, v:Dynamic):Void {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		if (Std.isOfType(v, Float)) {
			var numP:Ptr<Float> = t1bNums.raw();
			numP[off + slot] = (v : Float);
			tagP[off + slot] = 1;
			if (isTier2Active()) clearObjSlot(off + slot);
		} else {
			tagP[off + slot] = 0;
			var S = f.S;
			var idx = f.base + slot;
			if (!Lib.same(S[idx], v)) S[idx] = v;
			if (isTier2Active()) cacheObjSlot(off + slot, v);
		}
	}

	static inline function writeNumSlot(off:Int, slot:Int, v:Float):Void {
		var numP:Ptr<Float> = t1bNums.raw();
		var tagP:Ptr<UInt8> = t1bTags.raw();
		numP[off + slot] = v;
		tagP[off + slot] = 1;
		if (isTier2Active()) clearObjSlot(off + slot);
	}

	static inline function writeBoxedSlot(f:Frame, off:Int, slot:Int, v:Dynamic):Void {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		tagP[off + slot] = 0;
		var S = f.S;
		var idx = f.base + slot;
		if (!Lib.same(S[idx], v)) S[idx] = v;
		if (isTier2Active()) cacheObjSlot(off + slot, v);
	}

	static inline function copyAnySlot(f:Frame, off:Int, dst:Int, src:Int):Void {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		var t = tagP[off + src];
		tagP[off + dst] = t;
		if (t == 1) {
			var numP:Ptr<Float> = t1bNums.raw();
			numP[off + dst] = numP[off + src];
			if (isTier2Active()) clearObjSlot(off + dst);
		} else {
			var S = f.S;
			var v = S[f.base + src];
			if (!Lib.same(S[f.base + dst], v)) S[f.base + dst] = v;
			if (isTier2Active()) copyObjCache(off + dst, off + src);
		}
	}

	static function icReadField(f:Frame, off:Int, objVal:Dynamic, isNum:Bool, ci:Int, dstSlot:Int):Void {
		var consts = f.c.code.consts;
		var raw:Dynamic = consts[ci];
		if (!isNum && Std.isOfType(raw, Sites.Site) && Std.isOfType(objVal, JsObject)) {
			var site:Sites.Site = cast raw;
			var obj:JsObject = cast objVal;
			if (obj.bits & JsObject.PROXY == 0) {
				var s = obj.shape;
				if (s == site.ownShape) {
					writeSlot(f, off, dstSlot, obj.getSlot(site.ownSlot));
					return;
				}
				if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
					writeSlot(f, off, dstSlot, site.protoHolder.getSlot(site.protoSlot));
					return;
				}
				var fs = site.found;
				var fi = 0, fl = fs.length;
				while (fi < fl) {
					var fd = fs[fi++];
					if (fd.shape == s) {
						var fk = fd.kind;
						if (fk == Sites.Found.OWN) {
							writeSlot(f, off, dstSlot, obj.getSlot(fd.slot));
							return;
						}
						if (fk == Sites.Found.PROTO && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
							writeSlot(f, off, dstSlot, fd.holder.getSlot(fd.slot));
							return;
						}
						if (fk == Sites.Found.ABSENT && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
							writeBoxedSlot(f, off, dstSlot, Lib.undef());
							return;
						}
						break;
					}
				}
			}
		}
		var fv = Sites.get(objVal, Run.jitEnsureSite(consts, ci));
		dirty(off);
		writeSlot(f, off, dstSlot, fv);
	}

	static function readArrayElFast(f:Frame, off:Int, objSlot:Int, keySlot:Int, dstSlot:Int):Void {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		var numP:Ptr<Float> = t1bNums.raw();
		if (tagP[off + objSlot] == 0) {
			var o:Dynamic = f.S[f.base + objSlot];
			if (tagP[off + keySlot] == 1 && Std.isOfType(o, JsArray)) {
				var a:JsArray = cast o;
				var fi = numP[off + keySlot];
				var idx = Std.int(fi);
				if (idx >= 0 && fi == idx) {
					if (a.nums != null && idx < a.nums.length) {
						writeNumSlot(off, dstSlot, a.nums[idx]);
						return;
					}
					if (a.nums == null && idx < a.items.length) {
						var el = a.items[idx];
						if (!Lib.same(el, Lib.hole)) {
							writeSlot(f, off, dstSlot, el);
							return;
						}
					}
				}
			} else if (tagP[off + keySlot] == 0 && Std.isOfType(o, JsObject) && Std.isOfType(f.S[f.base + keySlot], String)) {
				var obj:JsObject = cast o;
				if (obj.bits & JsObject.PROXY == 0) {
					var s = obj.shape;
					var slot = s.slotOf(cast f.S[f.base + keySlot]);
					if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
						writeSlot(f, off, dstSlot, obj.getSlot(slot));
						return;
					}
				}
			}
		}
		var av = Lib.get(readSlot(f, off, objSlot), readSlot(f, off, keySlot));
		dirty(off);
		writeSlot(f, off, dstSlot, av);
	}

	static inline function evalCmp(f:Frame, off:Int, sa:Int, sb:Int, kind:Int):Int {
		var tagP:Ptr<UInt8> = t1bTags.raw();
		var numP:Ptr<Float> = t1bNums.raw();
		if (kind == 4 || kind == 5) {
			var ta = tagP[off + sa] == 1, tb = tagP[off + sb] == 1;
			var eq:Bool;
			if (ta && tb) eq = numP[off + sa] == numP[off + sb];
			else if (ta != tb) eq = false;
			else eq = Seed.strictEq(f.S[f.base + sa], f.S[f.base + sb]);
			return (kind == 4 ? eq : !eq) ? 1 : 0;
		}
		var a = readSlot(f, off, sa), b = readSlot(f, off, sb);
		if (converts(f, off, sa) || converts(f, off, sb)) dirty(off);
		var res = switch kind {
			case 0: Lib.relation(a, b, "<");
			case 1: Lib.relation(a, b, "<=");
			case 2: Lib.relation(a, b, ">");
			case 3: Lib.relation(a, b, ">=");
			case 6: Seed.looseEq(a, b);
			case _: !Seed.looseEq(a, b);
		};
		dirty(off);
		return res ? 1 : 0;
	}

	// ---- Tier 1B @:hxmc.callback helpers (integer args only, GC-safe!) ----

	@:hxmc.callback static function hCopySlot(dstSlot:Int, srcSlot:Int):Void {
		var f = curFrame();
		var S = f.S;
		var base = f.base;
		var v = S[base + srcSlot];
		if (!Lib.same(S[base + dstSlot], v)) S[base + dstSlot] = v;
		if (isTier2Active()) {
			var off = curOff();
			copyObjCache(off + dstSlot, off + srcSlot);
		}
	}

	@:hxmc.callback static function hSwapSlot(s1:Int, s2:Int):Void {
		var f = curFrame(), off = curOff();
		var tagP:Ptr<UInt8> = t1bTags.raw();
		var numP:Ptr<Float> = t1bNums.raw();
		var S = f.S, base = f.base;
		var t1 = tagP[off + s1], t2 = tagP[off + s2];
		var n1 = numP[off + s1], n2 = numP[off + s2];
		var v1 = t1 == 0 ? S[base + s1] : null;
		var v2 = t2 == 0 ? S[base + s2] : null;
		tagP[off + s1] = t2;
		tagP[off + s2] = t1;
		if (t2 == 1) numP[off + s1] = n2 else if (!Lib.same(S[base + s1], v2)) S[base + s1] = v2;
		if (t1 == 1) numP[off + s2] = n1 else if (!Lib.same(S[base + s2], v1)) S[base + s2] = v1;
		if (isTier2Active()) {
			if (t2 == 0) cacheObjSlot(off + s1, v2) else clearObjSlot(off + s1);
			if (t1 == 0) cacheObjSlot(off + s2, v1) else clearObjSlot(off + s2);
		}
	}

	@:hxmc.callback static function hPushConst(ci:Int, sp:Int):Void {
		var f = curFrame(), off = curOff();
		var dst = f.c.code.localCount + sp;
		writeBoxedSlot(f, off, dst, f.c.code.consts[ci]);
	}

	@:hxmc.callback static function hPushSpecial(kind:Int, sp:Int):Void {
		var f = curFrame(), off = curOff();
		var dst = f.c.code.localCount + sp;
		switch kind {
			case 0: writeBoxedSlot(f, off, dst, Lib.undef());
			case 1: writeBoxedSlot(f, off, dst, null);
			case 2: writeBoxedSlot(f, off, dst, false);
			case 3: writeBoxedSlot(f, off, dst, true);
			case 5: writeBoxedSlot(f, off, dst, new JsObject(Builtins.ObjectProto));
			case _: writeSlot(f, off, dst, f.self);
		}
	}

	@:hxmc.callback static function hGetField(ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var slot = f.c.code.localCount + sp - 1;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var isNum = tagP[off + slot] == 1;
			var o = isNum ? ((t1bNums.raw() : Ptr<Float>)[off + slot] : Dynamic) : f.S[f.base + slot];
			icReadField(f, off, o, isNum, ci, slot);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetField2(ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var objSlot = lc + sp - 1;
		var dstSlot = lc + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var isNum = tagP[off + objSlot] == 1;
			var o = isNum ? ((t1bNums.raw() : Ptr<Float>)[off + objSlot] : Dynamic) : f.S[f.base + objSlot];
			icReadField(f, off, o, isNum, ci, dstSlot);
			if (isTier2Active() && !isNum) cacheObjSlot(off + objSlot, o);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetLocField(loc:Int, ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var dstSlot = f.c.code.localCount + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var isNum = tagP[off + loc] == 1;
			var o = isNum ? ((t1bNums.raw() : Ptr<Float>)[off + loc] : Dynamic) : f.S[f.base + loc];
			icReadField(f, off, o, isNum, ci, dstSlot);
			if (isTier2Active() && !isNum) cacheObjSlot(off + loc, o);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetThisField(ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var dstSlot = f.c.code.localCount + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var o = f.self;
			icReadField(f, off, o, Std.isOfType(o, Float), ci, dstSlot);
			if (isTier2Active()) cacheObjSlot(off + f.c.code.localCount + f.c.code.maxStack, o);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hPutField(ci:Int, baseSp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var objSlot = lc + baseSp;
		var valSlot = objSlot + 1;
		f.pc = pc;
		f.sp = f.stackBase + baseSp;
		try {
			var consts = f.c.code.consts;
			var raw:Dynamic = consts[ci];
			var tagP:Ptr<UInt8> = t1bTags.raw();
			if (tagP[off + objSlot] == 0 && Std.isOfType(raw, Sites.Site)) {
				var site:Sites.Site = cast raw;
				var o:Dynamic = f.S[f.base + objSlot];
				if (Std.isOfType(o, JsObject)) {
					var obj:JsObject = cast o;
					if (obj.bits & JsObject.PROXY == 0) {
						var s = obj.shape;
						if (s == site.ownShape) {
							obj.setSlot(site.ownSlot, readSlot(f, off, valSlot));
							dirty(off);
							return 0;
						}
						var fs = site.found;
						var fi = 0, fl = fs.length;
						while (fi < fl) {
							var fd = fs[fi++];
							if (fd.shape == s) {
								var fk = fd.kind;
								if (fk == Sites.Found.SET) {
									obj.setSlot(fd.slot, readSlot(f, off, valSlot));
									dirty(off);
									return 0;
								} else if (fk == Sites.Found.ADD && fd.epoch == Shapes.epoch && fd.proto == obj.proto && obj.bits & JsObject.NOT_EXTENSIBLE == 0) {
									obj.pushSlot(fd.slot, readSlot(f, off, valSlot));
									obj.shape = fd.next;
									if (obj.bits & JsObject.WATCHED != 0) Shapes.epoch++;
									dirty(off);
									return 0;
								}
								break;
							}
						}
					}
				}
			}
			Sites.put(readSlot(f, off, objSlot), Run.jitEnsureSite(consts, ci), readSlot(f, off, valSlot), !f.c.code.strict);
			dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetArrayEl(sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var objSlot = lc + sp - 1;
		var keySlot = lc + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			readArrayElFast(f, off, objSlot, keySlot, objSlot);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetLocArrayEl(al:Int, il:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var dstSlot = f.c.code.localCount + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			readArrayElFast(f, off, al, il, dstSlot);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hPutArrayEl(baseSp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var objSlot = lc + baseSp;
		var keySlot = objSlot + 1;
		var valSlot = objSlot + 2;
		f.pc = pc;
		f.sp = f.stackBase + baseSp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			if (tagP[off + objSlot] == 0) {
				var o:Dynamic = f.S[f.base + objSlot];
				if (tagP[off + keySlot] == 1 && Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o;
					var fi = numP[off + keySlot];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (tagP[off + valSlot] == 1) {
								var nv = numP[off + valSlot];
								if (idx < a.nums.length) {
									a.nums[idx] = nv;
									return 0;
								}
								if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
									a.nums.push(nv);
									a.length = a.nums.length;
									return 0;
								}
							} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items = [f.S[f.base + valSlot]];
								a.length = 1;
								return 0;
							}
						} else {
							if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
								a.items[idx] = readSlot(f, off, valSlot);
								return 0;
							}
							if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items.push(readSlot(f, off, valSlot));
								if (idx >= a.length) a.length = idx + 1;
								return 0;
							}
						}
					}
				} else if (tagP[off + keySlot] == 0 && Std.isOfType(o, JsObject) && Std.isOfType(f.S[f.base + keySlot], String)) {
					var obj:JsObject = cast o;
					if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
						var s = obj.shape;
						var slot = s.slotOf(cast f.S[f.base + keySlot]);
						if (slot >= 0 && s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
							obj.setSlot(slot, readSlot(f, off, valSlot));
							dirty(off);
							return 0;
						}
					}
				}
			}
			var ov = readSlot(f, off, objSlot);
			var kv = readSlot(f, off, keySlot);
			var vv = readSlot(f, off, valSlot);
			if (f.c.code.strict) Lib.put(ov, kv, vv) else Run.jitSloppyPut(ov, kv, vv);
			dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hPutArrayElLocNum(al:Int, il:Int, ci:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		f.pc = pc;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			var nv = f.c.code.numConsts[ci];
			if (tagP[off + il] == 1 && tagP[off + al] == 0 && Std.isOfType(f.S[f.base + al], JsArray)) {
				var a:JsArray = cast f.S[f.base + al];
				var fi = numP[off + il];
				var idx = Std.int(fi);
				if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
					if (a.nums != null) {
						if (idx < a.nums.length) {
							a.nums[idx] = nv;
							return 0;
						}
						if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
							a.nums.push(nv);
							a.length = a.nums.length;
							return 0;
						}
					} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
						a.items[idx] = (nv : Dynamic);
						return 0;
					}
				}
			}
			var ov = readSlot(f, off, al);
			var kv = readSlot(f, off, il);
			if (f.c.code.strict) Lib.put(ov, kv, (nv : Dynamic)) else Run.jitSloppyPut(ov, kv, (nv : Dynamic));
			dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetLength(ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var slot = f.c.code.localCount + sp - 1;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			if (tagP[off + slot] == 0) {
				var o:Dynamic = f.S[f.base + slot];
				if (Std.isOfType(o, JsArray)) {
					writeNumSlot(off, slot, (o : JsArray).length);
					return 0;
				}
				if (Std.isOfType(o, String)) {
					writeNumSlot(off, slot, (o : String).length);
					return 0;
				}
			}
			var lv = Sites.get(readSlot(f, off, slot), Run.jitEnsureSite(f.c.code.consts, ci));
			dirty(off);
			writeSlot(f, off, slot, lv);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hGetLocLength(loc:Int, ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var dstSlot = f.c.code.localCount + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			if (tagP[off + loc] == 0) {
				var o:Dynamic = f.S[f.base + loc];
				if (Std.isOfType(o, JsArray)) {
					writeNumSlot(off, dstSlot, (o : JsArray).length);
					return 0;
				}
				if (Std.isOfType(o, String)) {
					writeNumSlot(off, dstSlot, (o : String).length);
					return 0;
				}
			}
			var lv = Sites.get(readSlot(f, off, loc), Run.jitEnsureSite(f.c.code.consts, ci));
			dirty(off);
			writeSlot(f, off, dstSlot, lv);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hCall(argc:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var argStart = sp - argc;
		var fnSlot = lc + argStart - 1;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			var fnIsNum = tagP[off + fnSlot] == 1;
			var fn:Dynamic = fnIsNum ? (numP[off + fnSlot] : Dynamic) : f.S[f.base + fnSlot];
			var N = f.N, T = f.T;
			var stkBase = f.stackBase + argStart;
			var t1bArgBase = off + lc + argStart;
			for (i in 0...argc) {
				if (tagP[t1bArgBase + i] == 1) {
					T[stkBase + i] = true;
					N[stkBase + i] = numP[t1bArgBase + i];
				} else {
					T[stkBase + i] = false;
				}
			}
			if (!fnIsNum && enableTier2 && Std.isOfType(fn, JsFunction)) {
				var jcl:Closure = (cast fn : JsFunction).code;
				if (jcl != null && jcl.code != null) recordCallFeedback(f.c.code, pc - 2, jcl.code);
			}
			Run.jitCallFromStack(f, fn, fnIsNum, Lib.undef(), stkBase, argc, pc);
			dirty(off);
			if (outIsNum) writeNumSlot(off, fnSlot, outNum) else writeBoxedSlot(f, off, fnSlot, outVal);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hCallMethod(argc:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var argStart = sp - argc;
		var fnSlot = lc + argStart - 1;
		var selfSlot = lc + argStart - 2;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			var fnIsNum = tagP[off + fnSlot] == 1;
			var fn:Dynamic = fnIsNum ? (numP[off + fnSlot] : Dynamic) : f.S[f.base + fnSlot];
			var selfVal:Dynamic = readSlot(f, off, selfSlot);
			var N = f.N, T = f.T;
			var stkBase = f.stackBase + argStart;
			var t1bArgBase = off + lc + argStart;
			for (i in 0...argc) {
				if (tagP[t1bArgBase + i] == 1) {
					T[stkBase + i] = true;
					N[stkBase + i] = numP[t1bArgBase + i];
				} else {
					T[stkBase + i] = false;
				}
			}
			if (!fnIsNum && enableTier2 && Std.isOfType(fn, JsFunction)) {
				var jcl:Closure = (cast fn : JsFunction).code;
				if (jcl != null && jcl.code != null) recordCallFeedback(f.c.code, pc - 2, jcl.code);
			}
			Run.jitCallFromStack(f, fn, fnIsNum, selfVal, stkBase, argc, pc);
			dirty(off);
			if (outIsNum) writeNumSlot(off, selfSlot, outNum) else writeBoxedSlot(f, off, selfSlot, outVal);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hBinOp(op:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var sa = lc + sp - 2;
		var sb = lc + sp - 1;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			var ran = converts(f, off, sa) || converts(f, off, sb);
			switch op {
				case Op.add:
					if (tagP[off + sa] == 0 && tagP[off + sb] == 0 && Std.isOfType(f.S[f.base + sa], String) && Std.isOfType(f.S[f.base + sb], String)) {
						writeBoxedSlot(f, off, sa, (f.S[f.base + sa] : String) + (f.S[f.base + sb] : String));
					} else {
						writeSlot(f, off, sa, Seed.add(readSlot(f, off, sa), readSlot(f, off, sb)));
					}
				case Op.sub | Op.mul | Op.div | Op.mod | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					writeSlot(f, off, sa, Operators.binary(op, readSlot(f, off, sa), readSlot(f, off, sb)));
				case Op.lt:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] < numP[off + sb] : Lib.relation(readSlot(f, off, sa), readSlot(f, off, sb), "<");
					writeBoxedSlot(f, off, sa, r);
				case Op.lte:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] <= numP[off + sb] : Lib.relation(readSlot(f, off, sa), readSlot(f, off, sb), "<=");
					writeBoxedSlot(f, off, sa, r);
				case Op.gt:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] > numP[off + sb] : Lib.relation(readSlot(f, off, sa), readSlot(f, off, sb), ">");
					writeBoxedSlot(f, off, sa, r);
				case Op.gte:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] >= numP[off + sb] : Lib.relation(readSlot(f, off, sa), readSlot(f, off, sb), ">=");
					writeBoxedSlot(f, off, sa, r);
				case Op.eq:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] == numP[off + sb] : Seed.looseEq(readSlot(f, off, sa), readSlot(f, off, sb));
					writeBoxedSlot(f, off, sa, r);
				case Op.neq:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] != numP[off + sb] : !Seed.looseEq(readSlot(f, off, sa), readSlot(f, off, sb));
					writeBoxedSlot(f, off, sa, r);
				case Op.strict_eq:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] == numP[off + sb] : (tagP[off + sa] != tagP[off + sb] ? false : Seed.strictEq(f.S[f.base + sa], f.S[f.base + sb]));
					writeBoxedSlot(f, off, sa, r);
				case Op.strict_neq:
					var r = tagP[off + sa] == 1 && tagP[off + sb] == 1 ? numP[off + sa] != numP[off + sb] : (tagP[off + sa] != tagP[off + sb] ? true : !Seed.strictEq(f.S[f.base + sa], f.S[f.base + sb]));
					writeBoxedSlot(f, off, sa, r);
				case _:
			}
			if (ran) dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hUnOp(op:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var s = lc + sp - 1;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			var ran = converts(f, off, s);
			switch op {
				case Op.neg | Op.plus | Op.inc | Op.dec | Op.not:
					writeSlot(f, off, s, Operators.unary(op, readSlot(f, off, s)));
				case Op.post_inc | Op.post_dec:
					var v = Operators.toNumeric(readSlot(f, off, s));
					writeSlot(f, off, s, v);
					writeSlot(f, off, s + 1, Operators.unary(op == Op.post_inc ? Op.inc : Op.dec, v));
				case Op.lnot:
					var truth = if (tagP[off + s] == 1) {
						var x = numP[off + s];
						x != 0 && x == x;
					} else Seed.truth(f.S[f.base + s]);
					writeBoxedSlot(f, off, s, !truth);
				case Op.typeof_:
					var ts = tagP[off + s] == 1 ? "number" : Seed.typeOf(f.S[f.base + s]);
					writeBoxedSlot(f, off, s, ts);
				case Op.is_undefined:
					var r = tagP[off + s] == 0 && Lib.same(f.S[f.base + s], Lib.undef());
					writeBoxedSlot(f, off, s, r);
				case Op.is_null:
					var r = tagP[off + s] == 0 && f.S[f.base + s] == null;
					writeBoxedSlot(f, off, s, r);
				case Op.is_undefined_or_null:
					var r = tagP[off + s] == 0 && (f.S[f.base + s] == null || Lib.same(f.S[f.base + s], Lib.undef()));
					writeBoxedSlot(f, off, s, r);
				case _:
			}
			if (ran) dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hTruth(sp:Int):Int {
		var f = curFrame();
		var v:Dynamic = f.S[f.stackBase + sp];
		if (v == null || Lib.same(v, Lib.undef())) return 0;
		if (Std.isOfType(v, Bool)) return (v : Bool) ? 1 : 0;
		return Seed.truth(v) ? 1 : 0;
	}

	@:hxmc.callback static function hCmpJump(kind:Int, baseSp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		f.pc = pc;
		f.sp = f.stackBase + baseSp;
		try {
			return evalCmp(f, off, lc + baseSp, lc + baseSp + 1, kind);
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hCmpLocNum(loc:Int, ci:Int, kind:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		f.pc = pc;
		try {
			var nv = f.c.code.numConsts[ci];
			if (kind == 4 || kind == 5) {
				var tagP:Ptr<UInt8> = t1bTags.raw();
				var eq = tagP[off + loc] == 1 && (t1bNums.raw() : Ptr<Float>)[off + loc] == nv;
				return (kind == 4 ? eq : !eq) ? 1 : 0;
			}
			if (converts(f, off, loc)) dirty(off);
			var a = readSlot(f, off, loc);
			var b:Dynamic = (nv : Dynamic);
			var res = switch kind {
				case 0: Lib.relation(a, b, "<");
				case 1: Lib.relation(a, b, "<=");
				case 2: Lib.relation(a, b, ">");
				case _: Lib.relation(a, b, ">=");
			};
			return res ? 1 : 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hCmpLocLoc(la:Int, lb:Int, kind:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		f.pc = pc;
		try {
			return evalCmp(f, off, la, lb, kind);
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hLocSlow(kind:Int, a:Int, b:Int, spOrPc:Int):Int {
		var f = curFrame(), off = curOff();
		try {
			if (converts(f, off, a) || kind == 2 && converts(f, off, b)) dirty(off);
			switch kind {
				case 0: // inc_loc a
					f.pc = spOrPc;
					writeSlot(f, off, a, Operators.unary(Op.inc, readSlot(f, off, a)));
				case 1: // dec_loc a
					f.pc = spOrPc;
					writeSlot(f, off, a, Operators.unary(Op.dec, readSlot(f, off, a)));
				case 2: // add_loc_loc dst=a src=b
					f.pc = spOrPc;
					writeSlot(f, off, a, Seed.add(readSlot(f, off, a), readSlot(f, off, b)));
				case 3: // get_loc_add_num slot=a ci=b sp=spOrPc
					var dst = f.c.code.localCount + spOrPc;
					writeSlot(f, off, dst, Seed.add(readSlot(f, off, a), (f.c.code.numConsts[b] : Dynamic)));
				case _: // get_loc_sub_num slot=a ci=b sp=spOrPc
					var dst = f.c.code.localCount + spOrPc;
					writeSlot(f, off, dst, Operators.binary(Op.sub, readSlot(f, off, a), f.c.code.numConsts[b]));
			}
			dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hTdzError(slot:Int, pc:Int):Int {
		var f = curFrame();
		f.pc = pc;
		try {
			Run.jitUninitialized(f.c.code, slot);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hThrow(sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		f.pc = pc;
		f.sp = f.stackBase + sp;
		thrownError = readSlot(f, off, f.c.code.localCount + sp);
		return -2;
	}

	@:hxmc.callback static function hStackPerm(op:Int, sp:Int):Void {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var tagP:Ptr<UInt8> = t1bTags.raw();
		var numP:Ptr<Float> = t1bNums.raw();
		var S = f.S, base = f.base;
		switch op {
			case Op.nip:
				// [a, b] -> [b]
				copyAnySlot(f, off, lc + sp - 2, lc + sp - 1);
			case Op.nip1:
				// [a, b, c] -> [b, c]
				copyAnySlot(f, off, lc + sp - 3, lc + sp - 2);
				copyAnySlot(f, off, lc + sp - 2, lc + sp - 1);
			case Op.dup1:
				// [a, b] -> [a, a, b]
				copyAnySlot(f, off, lc + sp, lc + sp - 1);
				copyAnySlot(f, off, lc + sp - 1, lc + sp - 2);
			case Op.dup2:
				// [a, b] -> [a, b, a, b]
				copyAnySlot(f, off, lc + sp, lc + sp - 2);
				copyAnySlot(f, off, lc + sp + 1, lc + sp - 1);
			case Op.rot3l:
				// [x, a, b] -> [a, b, x]
				var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
				var tt = tagP[off + s0], tn = numP[off + s0], tv = tt == 0 ? S[base + s0] : null;
				copyAnySlot(f, off, s0, s1);
				copyAnySlot(f, off, s1, s2);
				tagP[off + s2] = tt;
				if (tt == 1) {
					numP[off + s2] = tn;
					if (isTier2Active()) clearObjSlot(off + s2);
				} else {
					if (!Lib.same(S[base + s2], tv)) S[base + s2] = tv;
					if (isTier2Active()) cacheObjSlot(off + s2, tv);
				}
			case Op.rot3r:
				// [a, b, x] -> [x, a, b]
				var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
				var tt = tagP[off + s2], tn = numP[off + s2], tv = tt == 0 ? S[base + s2] : null;
				copyAnySlot(f, off, s2, s1);
				copyAnySlot(f, off, s1, s0);
				tagP[off + s0] = tt;
				if (tt == 1) {
					numP[off + s0] = tn;
					if (isTier2Active()) clearObjSlot(off + s0);
				} else {
					if (!Lib.same(S[base + s0], tv)) S[base + s0] = tv;
					if (isTier2Active()) cacheObjSlot(off + s0, tv);
				}
			case _:
		}
	}

	@:hxmc.callback static function hVarOp(op:Int, arg:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var tagP:Ptr<UInt8> = t1bTags.raw();
			var numP:Ptr<Float> = t1bNums.raw();
			switch op {
				case Op.get_var:
					if (!Run.jitGlobalCached(f.c.code.consts[arg])) dirty(off);
					var gv = Run.jitGlobalGet(f.c.code.consts[arg], false);
					writeSlot(f, off, lc + sp, gv);
				case Op.get_var_undef:
					if (!Run.jitGlobalCached(f.c.code.consts[arg])) dirty(off);
					var gv = Run.jitGlobalGet(f.c.code.consts[arg], true);
					writeSlot(f, off, lc + sp, gv);
				case Op.put_var:
					Run.jitGlobalPut(f.c.code.consts[arg], readSlot(f, off, lc + sp), f.c.code.strict);
					dirty(off);
				case Op.get_var_ref:
					var r = f.c.refs[arg];
					if (r.isNum) writeNumSlot(off, lc + sp, r.n) else writeBoxedSlot(f, off, lc + sp, r.v);
				case Op.get_var_ref_check:
					var r = f.c.refs[arg];
					if (r.isNum) {
						writeNumSlot(off, lc + sp, r.n);
					} else {
						if (Lib.same(r.v, Run.UNINIT)) Run.jitUninitializedRef(f.c.code, arg);
						writeBoxedSlot(f, off, lc + sp, r.v);
					}
				case Op.put_var_ref | Op.put_var_ref_check_init:
					var r = f.c.refs[arg];
					var s = lc + sp;
					if (tagP[off + s] == 1) {
						r.isNum = true;
						r.n = numP[off + s];
					} else {
						r.isNum = false;
						r.v = f.S[f.base + s];
					}
				case Op.put_var_ref_check:
					var r = f.c.refs[arg];
					if (!r.isNum && Lib.same(r.v, Run.UNINIT)) Run.jitUninitializedRef(f.c.code, arg);
					var s = lc + sp;
					if (tagP[off + s] == 1) {
						r.isNum = true;
						r.n = numP[off + s];
					} else {
						r.isNum = false;
						r.v = f.S[f.base + s];
					}
				case Op.set_var_ref:
					var r = f.c.refs[arg];
					var s = lc + sp - 1;
					if (tagP[off + s] == 1) {
						r.isNum = true;
						r.n = numP[off + s];
					} else {
						r.isNum = false;
						r.v = f.S[f.base + s];
					}
				case Op.inc_var_ref:
					var r = f.c.refs[arg];
					if (r.isNum) r.n = r.n + 1.0 else {
						Run.slowIncRef(r);
						dirty(off);
					}
				case _:
			}
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	@:hxmc.callback static function hDefineField(ci:Int, sp:Int, pc:Int):Int {
		var f = curFrame(), off = curOff();
		var lc = f.c.code.localCount;
		var objSlot = lc + sp - 1;
		var valSlot = lc + sp;
		f.pc = pc;
		f.sp = f.stackBase + sp;
		try {
			var name:String = f.c.code.consts[ci];
			var obj = readSlot(f, off, objSlot);
			var val = readSlot(f, off, valSlot);
			Lib.defineOwn(obj, name, val);
			dirty(off);
			return 0;
		} catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
	}

	// ---- Tier 1B compiler ----

	static function isSupportedGeneral(op:Int):Bool {
		return switch op {
			case Op.push_num | Op.push_const | Op.undefined | Op.null_ | Op.push_true | Op.push_false | Op.push_this | Op.object
				| Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized | Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.get_var | Op.get_var_undef | Op.put_var
				| Op.get_var_ref | Op.put_var_ref | Op.set_var_ref | Op.get_var_ref_check | Op.put_var_ref_check | Op.put_var_ref_check_init | Op.inc_var_ref
				| Op.inc_loc | Op.dec_loc | Op.add_loc_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.get_field | Op.get_field2 | Op.get_loc_field | Op.get_this_field | Op.put_field | Op.define_field
				| Op.get_array_el | Op.get_loc_array_el | Op.put_array_el | Op.put_array_el_loc_num
				| Op.get_length | Op.get_loc_length
				| Op.call | Op.call_method
				| Op.add | Op.sub | Op.mul | Op.div | Op.mod | Op.pow
				| Op.neg | Op.plus | Op.inc | Op.dec | Op.post_inc | Op.post_dec
				| Op.and | Op.or | Op.xor | Op.not | Op.shl | Op.sar | Op.shr
				| Op.strict_eq | Op.strict_neq | Op.eq | Op.neq | Op.lt | Op.lte | Op.gt | Op.gte
				| Op.lnot | Op.typeof_ | Op.is_undefined | Op.is_null | Op.is_undefined_or_null
				| Op.if_false | Op.if_true | Op.goto_ | Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump
				| Op.throw_ | Op.drop | Op.nip | Op.nip1 | Op.dup | Op.dup1 | Op.dup2 | Op.swap | Op.rot3l | Op.rot3r
				| Op.return_ | Op.return_undef | Op.nop | Op.line_num:
				true;
			case _:
				false;
		}
	}

	public static function canCompileGeneral(b:Code):Bool {
		if (!enabled || !JitMem.isAvailable()) return false;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return false;
		if (b.localCount > MAX_LOCALS_GENERAL || b.maxStack > MAX_STACK_GENERAL) return false;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN_GENERAL) return false;
		var pc = 0;
		while (pc < code.length) {
			var op = code[pc++];
			if (!isSupportedGeneral(op)) return false;
			pc += Op.SIZE[op];
		}
		return true;
	}

	public static function compileGeneral(b:Code):Null<JitCompiled> {
		#if helder.release
		return null;
		#else
		if (!canCompileGeneral(b)) return null;
		return compileGeneralImpl(b, -1, false);
		#end
	}

	public static function compileTier2(b:Code):Null<JitCompiled> {
		#if helder.release
		return null;
		#else
		if (!enableTier2 || !canCompileGeneral(b)) return null;
		if (!ensureT2()) return null;
		return compileGeneralImpl(b, -1, true);
		#end
	}

	// Extract up to 8 polymorphic OWN-property (shapeId, slot) entries from a Site constant.
	static function extractPolyEntries(consts:Vector<Dynamic>, ci:Int):Null<Array<{shapeId:Int, slot:Int}>> {
		if (consts == null || ci < 0 || ci >= consts.length) return null;
		var raw:Dynamic = consts[ci];
		if (!Std.isOfType(raw, Sites.Site)) return null;
		var site:Sites.Site = cast raw;
		var fs = site.found;
		if (fs == null || fs.length == 0) return null;
		var out:Array<{shapeId:Int, slot:Int}> = [];
		var i = fs.length;
		// Most-recently-seen shapes first for optimal branch prediction; only numeric OWN slots
		while (i-- > 0 && out.length < 8) {
			var fd = fs[i];
			if (fd.kind == Sites.Found.OWN && fd.hasNum && fd.shape != null && !fd.shape.dict && fd.slot >= 0 && fd.slot < OBJ_SLOTS) {
				out.push({shapeId: fd.shape.id, slot: fd.slot});
			}
		}
		return out.length > 0 ? out : null;
	}

	static function isInlineableOp(op:Int, isMethod:Bool):Bool {
		return switch op {
			case Op.push_num | Op.undefined | Op.null_ | Op.push_true | Op.push_false
				| Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized | Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.inc_loc | Op.dec_loc | Op.add_loc_loc | Op.get_loc_add_num | Op.get_loc_sub_num
				| Op.get_field | Op.get_loc_field
				| Op.add | Op.sub | Op.mul | Op.div | Op.mod
				| Op.neg | Op.plus | Op.inc | Op.dec | Op.post_inc | Op.post_dec
				| Op.and | Op.or | Op.xor | Op.not | Op.shl | Op.sar | Op.shr
				| Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.neq | Op.strict_eq | Op.strict_neq | Op.lnot
				| Op.if_false | Op.if_true | Op.goto_ | Op.cmp_jump | Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump
				| Op.drop | Op.nip | Op.dup | Op.swap
				| Op.throw_ | Op.return_ | Op.return_undef | Op.nop | Op.line_num:
				true;
			case Op.get_this_field:
				isMethod;
			case _:
				false;
		}
	}

	// Check whether `callee` is a small, leaf, non-recursive JS function safe to inline into `caller`.
	static function canInlineCallee(caller:Code, callee:Code, argc:Int, isMethod:Bool):Bool {
		if (callee == null || callee == caller) return false;
		if (callee.code == null) Resolve.ensureCompiled(callee);
		if (callee.code == null || callee.code.length == 0 || callee.code.length > MAX_INLINE_BC) return false;
		if (callee.funcKind != FuncKind.NORMAL || callee.needArgs) return false;
		if (callee.isClassConstructor || callee.isDerivedClassConstructor) return false;
		if (callee.closureVars != null && callee.closureVars.length > 0) return false;
		if (callee.argCount > MAX_INLINE_ARGS || argc > MAX_INLINE_ARGS) return false;
		if (callee.localCount > MAX_INLINE_LOCALS || callee.maxStack > MAX_INLINE_STACK) return false;
		var cc = callee.code;
		var pc = 0;
		while (pc < cc.length) {
			var op = cc[pc++];
			if (!isInlineableOp(op, isMethod)) return false;
			pc += Op.SIZE[op];
		}
		return true;
	}

	static function compileGeneralImpl(b:Code, entryPc:Int, isTier2 = false):Null<JitCompiled> {
		var isOsr = entryPc >= 0;
		var code = b.code;
		var numConsts = b.numConsts;
		var nConsts = numConsts != null ? numConsts.length : 0;

		var visited:Map<Int, Bool> = null;
		var deoptPcs:Map<Int, Bool> = null;
		if (isOsr) {
			if (!enabled || !enableTier1B || !JitMem.isAvailable()) return null;
			if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) return null;
			if (b.localCount > MAX_LOCALS_GENERAL || b.maxStack > MAX_STACK_GENERAL) return null;
			if (code == null || code.length == 0 || code.length > MAX_BC_LEN_GENERAL || entryPc >= code.length) return null;
			visited = new Map<Int, Bool>();
			deoptPcs = new Map<Int, Bool>();
			var hasBackEdge = false;
			var wl:Array<Int> = [entryPc];
			visited.set(entryPc, true);
			while (wl.length > 0) {
				var p = wl.pop();
				if (p < 0 || p >= code.length) continue;
				var op = code[p];
				if (!isSupportedGeneral(op)) {
					deoptPcs.set(p, true);
					continue;
				}
				inline function addSucc(s:Int) {
					if (s == entryPc) hasBackEdge = true;
					if (s >= 0 && s < code.length && !visited.exists(s)) {
						visited.set(s, true);
						wl.push(s);
					}
				}
				var nextPc = p + 1 + Op.SIZE[op];
				switch op {
					case Op.goto_:
						addSucc(code[p + 1]);
					case Op.if_false | Op.if_true:
						addSucc(code[p + 1]);
						addSucc(nextPc);
					case Op.cmp_jump:
						addSucc(code[p + 3]);
						addSucc(nextPc);
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
						addSucc(code[p + 5]);
						addSucc(nextPc);
					case Op.return_ | Op.return_undef | Op.throw_:
					case _:
						addSucc(nextPc);
				}
			}
			if (!hasBackEdge || deoptPcs.exists(entryPc)) return null;
		}

		var constVals:Array<Float> = [];
		for (i in 0...nConsts) constVals.push(numConsts[i]);

		if (JitMem.isX64()) {
			var bytes = JitX64.emitTier1B(b, entryPc, visited, deoptPcs);
			if (bytes == null) return null;
			var constBuf = JitMem.allocOffHeap((nConsts > 0 ? nConsts : 1) * 8);
			if (constBuf.isNull()) return null;
			var constF:Ptr<Float> = constBuf.raw();
			for (i in 0...nConsts) constF[i] = numConsts[i];
			var entry = JitMem.emitBytes(bytes);
			if (entry.isNull()) {
				JitMem.freeOffHeap(constBuf);
				return null;
			}
			compiledCount++;
			generalCompiledCount++;
			return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, nConsts, 2);
		}

		var a = new Arm64();
		var localCount = b.localCount;
		var thisCacheSlot = localCount + b.maxStack;
		// (an inlined callee's operands are pushed over the caller's, past its maxStack: its locals start beyond them)
		var inlBase = thisCacheSlot + 1 + MAX_INLINE_STACK;
		var polyCount = 0;
		var inlinedCount = 0;
		var putOps = 0;
		var uninlinedCalls = 0;
		var usesThisPoly = false;
		var hasLoop = false;
		var maxInlLocals = 0;
		var callerFeedback:Null<Map<Int, CallSiteFeedback>> = isTier2 ? b.jitCalls : null;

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
						if (t <= opPc) hasLoop = true;
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_jump:
						var t = code[scanPc + 2];
						if (t <= opPc) hasLoop = true;
						if (!pcLabels.exists(t)) pcLabels.set(t, a.newLabel());
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
						var t = code[scanPc + 4];
						if (t <= opPc) hasLoop = true;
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
		// Save X29, X30, X19..X26 (Tier 1B: 80 bytes) or X29, X30, X19..X28 + scratch (Tier 2: 112 bytes).
		// Zero GC pointers in registers!
		// Register map:
		//   X19 = locals  (double*)
		//   X20 = stack   (double*)
		//   X21 = locTags (uint8_t*)
		//   X22 = consts  (double*)
		//   X23 = sp      (0-based operand stack index; X5 on OSR entry)
		//   X24 = helpers (void**)
		//   X25 = stkTags (uint8_t* = locTags + localCount)
		//   (Tier 2 only:)
		//   X26 = t2Meta    (int64_t[2]* per slot: [shapeId, funcId])
		//   X27 = t2ObjNums (double[8]* per slot)
		//   X28 = t2ObjTags (uint8_t[8]* per slot)
		if (isTier2) {
			a.stpPre(Arm64.X29, Arm64.X30, -112);
			a.stpOff(Arm64.X19, Arm64.X20, 16);
			a.stpOff(Arm64.X21, Arm64.X22, 32);
			a.stpOff(Arm64.X23, Arm64.X24, 48);
			a.stpOff(Arm64.X25, Arm64.X26, 64);
			a.stpOff(Arm64.X27, Arm64.X28, 80);
		} else {
			a.stpPre(Arm64.X29, Arm64.X30, -80);
			a.stpOff(Arm64.X19, Arm64.X20, 16);
			a.stpOff(Arm64.X21, Arm64.X22, 32);
			a.stpOff(Arm64.X23, Arm64.X24, 48);
			a.stpOff(Arm64.X25, Arm64.X26, 64);
		}

		a.movX(Arm64.X19, Arm64.X0);
		a.movX(Arm64.X20, Arm64.X1);
		a.movX(Arm64.X21, Arm64.X2);
		a.movX(Arm64.X22, Arm64.X3);
		if (isOsr) a.movX(Arm64.X23, Arm64.X5) else a.movzX(Arm64.X23, 0);
		a.movX(Arm64.X24, Arm64.X4);
		a.addXImm(Arm64.X25, Arm64.X21, localCount);
		if (isTier2) {
			a.ldrX(Arm64.X26, Arm64.X24, H_T2_META);
			a.ldrX(Arm64.X27, Arm64.X24, H_T2_OBJ_NUMS);
			a.ldrX(Arm64.X28, Arm64.X24, H_T2_OBJ_TAGS);
		}
		if (isOsr) a.b(pcLabels.get(entryPc));

		inline function callHelper(helperIdx:Int) {
			a.ldrX(Arm64.X9, Arm64.X24, helperIdx);
			a.blr(Arm64.X9);
		}
		inline function checkThrow() {
			a.cbnzW(Arm64.X0, epilogueThrow);
		}
		inline function pushNumD(dReg:Int) {
			a.strDIdx(dReg, Arm64.X20, Arm64.X23);
			a.movzX(Arm64.X9, 1);
			a.strbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
			a.addXImm(Arm64.X23, Arm64.X23, 1);
		}

		// Emit polymorphic shape-check chain for a known constant slot index (e.g. local or thisCacheSlot).
		// On hit: loads numeric slot into D0 and jumps to `hitOutLbl`. On miss: jumps to `missLbl`.
		function emitPolyCheckConst(absSlot:Int, entries:Array<{shapeId:Int, slot:Int}>, missLbl:Int, hitOutLbl:Int, checkTag = true) {
			if (checkTag) {
				a.ldrb(Arm64.X9, Arm64.X21, absSlot);
				a.cbnzW(Arm64.X9, missLbl);
			}
			a.ldrX(Arm64.X9, Arm64.X26, absSlot << 1);
			var hitLbls = [for (_ in 0...entries.length) a.newLabel()];
			for (i in 0...entries.length) {
				a.movImm32(Arm64.X10, entries[i].shapeId);
				a.cmpX(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_EQ, hitLbls[i]);
			}
			a.b(missLbl);
			var baseIdx = absSlot * OBJ_SLOTS;
			for (i in 0...entries.length) {
				a.bind(hitLbls[i]);
				var slotIdx = baseIdx + entries[i].slot;
				a.ldrb(Arm64.X10, Arm64.X28, slotIdx);
				a.cbzW(Arm64.X10, missLbl);
				a.ldrD(Arm64.D0, Arm64.X27, slotIdx);
				a.b(hitOutLbl);
			}
		}

		// Emit polymorphic shape-check chain for a dynamic absolute slot index in X11 (e.g. localCount + sp - 1).
		// Clobbers X9, X10, X12, X13. On hit: loads numeric slot into D0 and jumps to `hitOutLbl`.
		function emitPolyCheckDyn(entries:Array<{shapeId:Int, slot:Int}>, missLbl:Int, hitOutLbl:Int) {
			a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X11);
			a.cbnzW(Arm64.X9, missLbl);
			a.addXShift(Arm64.X12, Arm64.X26, Arm64.X11, 4);
			a.ldrX(Arm64.X9, Arm64.X12, 0);
			var hitLbls = [for (_ in 0...entries.length) a.newLabel()];
			for (i in 0...entries.length) {
				a.movImm32(Arm64.X10, entries[i].shapeId);
				a.cmpX(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_EQ, hitLbls[i]);
			}
			a.b(missLbl);
			for (i in 0...entries.length) {
				a.bind(hitLbls[i]);
				var fSlot = entries[i].slot;
				a.addXShift(Arm64.X13, Arm64.X28, Arm64.X11, 3);
				a.ldrb(Arm64.X10, Arm64.X13, fSlot);
				a.cbzW(Arm64.X10, missLbl);
				a.addXShift(Arm64.X13, Arm64.X27, Arm64.X11, 6);
				a.ldrD(Arm64.D0, Arm64.X13, fSlot);
				a.b(hitOutLbl);
			}
		}

		// Emit an inlined small hot callee at Op.call / Op.call_method with callee identity guard.
		function emitInlinedCallee(callee:Code, argc:Int, isMethod:Bool, slowCallLbl:Int, doneCallLbl:Int) {
			var cCode = callee.code;
			var cConsts = callee.numConsts;
			var cConstBase = constVals.length;
			if (cConsts != null) for (i in 0...cConsts.length) constVals.push(cConsts[i]);
			var cLocals = callee.localCount;
			var inlThisSlot = inlBase + cLocals;
			var needLocals = cLocals + (isMethod ? 1 : 0);
			if (needLocals > maxInlLocals) maxInlLocals = needLocals;

			var calleeId = codeIdOf(callee);

			// 1. Callee identity guard: check tag == 0 && t2Meta[fnSlot].funcId == calleeId
			a.subXImm(Arm64.X10, Arm64.X23, argc + 1);
			a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
			a.cbnzW(Arm64.X9, slowCallLbl);
			a.addXImm(Arm64.X11, Arm64.X10, localCount);
			a.addXShift(Arm64.X12, Arm64.X26, Arm64.X11, 4);
			a.ldrX(Arm64.X9, Arm64.X12, 1);
			a.movImm32(Arm64.X10, calleeId);
			a.cmpX(Arm64.X9, Arm64.X10);
			a.bCond(Arm64.COND_NE, slowCallLbl);

			// 2. Save caller's pre-call sp to [SP, #96] for clean deopt on miss/throw
			a.strX(Arm64.X23, Arm64.SP, 12);

			// 3. Copy arguments into inlBase..inlBase+cLocals-1 (preserving numeric + objCache)
			var given = argc < callee.argCount ? argc : callee.argCount;
			for (i in 0...given) {
				var dstSlot = inlBase + i;
				var argFromTop = argc - i;
				a.subXImm(Arm64.X10, Arm64.X23, argFromTop);
				a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
				a.strb(Arm64.X9, Arm64.X21, dstSlot);
				var boxedArgLbl = a.newLabel();
				var nextArgLbl = a.newLabel();
				a.cbzW(Arm64.X9, boxedArgLbl);
				// Numeric arg
				a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
				a.strD(Arm64.D0, Arm64.X19, dstSlot);
				a.strX(Arm64.XZR, Arm64.X26, dstSlot << 1);
				a.b(nextArgLbl);
				// Boxed arg: copy shapeId + 8 cached numeric slots if shapeId != 0
				a.bind(boxedArgLbl);
				a.addXImm(Arm64.X11, Arm64.X10, localCount);
				a.addXShift(Arm64.X12, Arm64.X26, Arm64.X11, 4);
				a.ldrX(Arm64.X9, Arm64.X12, 0);
				a.strX(Arm64.X9, Arm64.X26, dstSlot << 1);
				a.cbzX(Arm64.X9, nextArgLbl);
				// Copy 8 tag bytes (1 x 64-bit load/store)
				a.addXShift(Arm64.X13, Arm64.X28, Arm64.X11, 3);
				a.ldrX(Arm64.X14, Arm64.X13, 0);
				a.strX(Arm64.X14, Arm64.X28, dstSlot);
				// Copy 8 cached double slots
				a.addXShift(Arm64.X13, Arm64.X27, Arm64.X11, 6);
				var dstNumBase = dstSlot * OBJ_SLOTS;
				for (k in 0...OBJ_SLOTS) {
					a.ldrD(Arm64.D0, Arm64.X13, k);
					a.strD(Arm64.D0, Arm64.X27, dstNumBase + k);
				}
				a.bind(nextArgLbl);
			}
			for (i in given...cLocals) {
				var dstSlot = inlBase + i;
				a.strb(Arm64.XZR, Arm64.X21, dstSlot);
				a.strX(Arm64.XZR, Arm64.X26, dstSlot << 1);
			}
			if (isMethod) {
				// Copy receiver into inlThisSlot
				a.subXImm(Arm64.X10, Arm64.X23, argc + 2);
				a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
				a.strb(Arm64.X9, Arm64.X21, inlThisSlot);
				var rSkipLbl = a.newLabel();
				a.cbnzW(Arm64.X9, rSkipLbl);
				a.addXImm(Arm64.X11, Arm64.X10, localCount);
				a.addXShift(Arm64.X12, Arm64.X26, Arm64.X11, 4);
				a.ldrX(Arm64.X9, Arm64.X12, 0);
				a.strX(Arm64.X9, Arm64.X26, inlThisSlot << 1);
				a.cbzX(Arm64.X9, rSkipLbl);
				a.addXShift(Arm64.X13, Arm64.X28, Arm64.X11, 3);
				a.ldrX(Arm64.X14, Arm64.X13, 0);
				a.strX(Arm64.X14, Arm64.X28, inlThisSlot);
				a.addXShift(Arm64.X13, Arm64.X27, Arm64.X11, 6);
				var dstNumBase = inlThisSlot * OBJ_SLOTS;
				for (k in 0...OBJ_SLOTS) {
					a.ldrD(Arm64.D0, Arm64.X13, k);
					a.strD(Arm64.D0, Arm64.X27, dstNumBase + k);
				}
				a.bind(rSkipLbl);
			}

			// 4. Collect callee branch targets
			var cLabels = new Map<Int, Int>();
			var cp = 0;
			while (cp < cCode.length) {
				var cop = cCode[cp++];
				switch cop {
					case Op.goto_ | Op.if_false | Op.if_true:
						var t = cCode[cp];
						if (!cLabels.exists(t)) cLabels.set(t, a.newLabel());
					case Op.cmp_jump:
						var t = cCode[cp + 2];
						if (!cLabels.exists(t)) cLabels.set(t, a.newLabel());
					case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
						var t = cCode[cp + 4];
						if (!cLabels.exists(t)) cLabels.set(t, a.newLabel());
					case _:
				}
				cp += Op.SIZE[cop];
			}

			var inlDeoptLbl = a.newLabel();
			var inlRetLbl = a.newLabel();
			var inlRetUndefLbl = a.newLabel();

			// 5. Emit inlined callee body (pure ARM64, deopts cleanly to slowCallLbl on any miss/throw)
			var cpc = 0;
			while (cpc < cCode.length) {
				var cl = cLabels.get(cpc);
				if (cl != null) a.bind(cl);
				var cop = cCode[cpc++];

				// Fused comparison + branch inside inlined callee
				var cCmp = switch cop {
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
				if (cCmp >= 0 && cpc < cCode.length && !cLabels.exists(cpc) && (cCode[cpc] == Op.if_false || cCode[cpc] == Op.if_true)) {
					var brOp = cCode[cpc++];
					var tgt = cCode[cpc++];
					var jt = brOp == Op.if_true;
					a.subXImm(Arm64.X23, Arm64.X23, 2);
					a.addXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X23);
					a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
					a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
					a.cbzW(Arm64.X11, inlDeoptLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(cCmp, jt), cLabels.get(tgt));
					continue;
				}

				switch cop {
					case Op.nop | Op.line_num:
						cpc += Op.SIZE[cop];
					case Op.push_num:
						var ci = cCode[cpc++];
						a.ldrD(Arm64.D0, Arm64.X22, cConstBase + ci);
						pushNumD(Arm64.D0);
					case Op.get_loc | Op.get_loc_check:
						var slot = inlBase + cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, slot);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						pushNumD(Arm64.D0);
					case Op.put_loc | Op.put_loc_check_init | Op.put_loc_check:
						var slot = inlBase + cCode[cpc++];
						a.subXImm(Arm64.X23, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
						a.strD(Arm64.D0, Arm64.X19, slot);
						a.strb(Arm64.X9, Arm64.X21, slot);
						a.strX(Arm64.XZR, Arm64.X26, slot << 1);
					case Op.set_loc:
						var slot = inlBase + cCode[cpc++];
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
						a.strD(Arm64.D0, Arm64.X19, slot);
						a.strb(Arm64.X9, Arm64.X21, slot);
						a.strX(Arm64.XZR, Arm64.X26, slot << 1);
					case Op.set_loc_uninitialized:
						var slot = inlBase + cCode[cpc++];
						a.movzX(Arm64.X9, 2);
						a.strb(Arm64.X9, Arm64.X21, slot);
						a.strX(Arm64.XZR, Arm64.X26, slot << 1);
					case Op.inc_loc | Op.dec_loc:
						var slot = inlBase + cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, slot);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.fmovOne(Arm64.D1);
						if (cop == Op.inc_loc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						a.strD(Arm64.D0, Arm64.X19, slot);
					case Op.add_loc_loc:
						var dst = inlBase + cCode[cpc++], src = inlBase + cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, dst);
						a.ldrb(Arm64.X10, Arm64.X21, src);
						a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, dst);
						a.ldrD(Arm64.D1, Arm64.X19, src);
						a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
						a.strD(Arm64.D0, Arm64.X19, dst);
					case Op.get_loc_add_num | Op.get_loc_sub_num:
						var slot = inlBase + cCode[cpc++], ci = cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, slot);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, slot);
						a.ldrD(Arm64.D1, Arm64.X22, cConstBase + ci);
						if (cop == Op.get_loc_add_num) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						pushNumD(Arm64.D0);
					case Op.get_loc_field:
						var loc = inlBase + cCode[cpc++], ci = cCode[cpc++];
						var entries = extractPolyEntries(callee.consts, ci);
						if (entries != null) {
							var hitOut = a.newLabel();
							emitPolyCheckConst(loc, entries, inlDeoptLbl, hitOut, true);
							a.bind(hitOut);
							pushNumD(Arm64.D0);
							polyCount++;
						} else {
							a.b(inlDeoptLbl);
						}
					case Op.get_this_field:
						var ci = cCode[cpc++];
						var entries = extractPolyEntries(callee.consts, ci);
						if (isMethod && entries != null) {
							var hitOut = a.newLabel();
							emitPolyCheckConst(inlThisSlot, entries, inlDeoptLbl, hitOut, true);
							a.bind(hitOut);
							pushNumD(Arm64.D0);
							polyCount++;
						} else {
							a.b(inlDeoptLbl);
						}
					case Op.get_field:
						var ci = cCode[cpc++];
						var entries = extractPolyEntries(callee.consts, ci);
						if (entries != null) {
							var hitOut = a.newLabel();
							a.subXImm(Arm64.X10, Arm64.X23, 1);
							a.addXImm(Arm64.X11, Arm64.X10, localCount);
							emitPolyCheckDyn(entries, inlDeoptLbl, hitOut);
							a.bind(hitOut);
							a.subXImm(Arm64.X10, Arm64.X23, 1);
							a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
							a.movzX(Arm64.X9, 1);
							a.strbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
							polyCount++;
						} else {
							a.b(inlDeoptLbl);
						}
					case Op.add | Op.sub | Op.mul | Op.div:
						a.subXImm(Arm64.X9, Arm64.X23, 2);
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
						a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
						a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
						a.cbzW(Arm64.X11, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
						switch cop {
							case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
							case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
							case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
							case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
						}
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.movX(Arm64.X23, Arm64.X10);
					case Op.neg | Op.inc | Op.dec | Op.plus:
						a.subXImm(Arm64.X9, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
						a.cbzW(Arm64.X10, inlDeoptLbl);
						if (cop != Op.plus) {
							a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
							if (cop == Op.neg) {
								a.fneg(Arm64.D0, Arm64.D0);
							} else {
								a.fmovOne(Arm64.D1);
								if (cop == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
							}
							a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						}
					case Op.post_inc | Op.post_dec:
						a.subXImm(Arm64.X9, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
						a.cbzW(Arm64.X10, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.fmovOne(Arm64.D1);
						if (cop == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						pushNumD(Arm64.D0);
					case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
						a.subXImm(Arm64.X9, Arm64.X23, 2);
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
						a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
						a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
						a.cbzW(Arm64.X11, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
						a.fcvtzsW(Arm64.X11, Arm64.D0);
						a.scvtfW(Arm64.D2, Arm64.X11);
						a.fcmp(Arm64.D0, Arm64.D2);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.fcvtzsW(Arm64.X12, Arm64.D1);
						a.scvtfW(Arm64.D2, Arm64.X12);
						a.fcmp(Arm64.D1, Arm64.D2);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						switch cop {
							case Op.and: a.andW(Arm64.X11, Arm64.X11, Arm64.X12); a.scvtfW(Arm64.D0, Arm64.X11);
							case Op.or: a.orrW(Arm64.X11, Arm64.X11, Arm64.X12); a.scvtfW(Arm64.D0, Arm64.X11);
							case Op.xor: a.eorW(Arm64.X11, Arm64.X11, Arm64.X12); a.scvtfW(Arm64.D0, Arm64.X11);
							case Op.shl: a.lslvW(Arm64.X11, Arm64.X11, Arm64.X12); a.scvtfW(Arm64.D0, Arm64.X11);
							case Op.sar: a.asrvW(Arm64.X11, Arm64.X11, Arm64.X12); a.scvtfW(Arm64.D0, Arm64.X11);
							case _: a.lsrvW(Arm64.X11, Arm64.X11, Arm64.X12); a.ucvtfW(Arm64.D0, Arm64.X11);
						}
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.movX(Arm64.X23, Arm64.X10);
					case Op.not:
						a.subXImm(Arm64.X9, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
						a.cbzW(Arm64.X10, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.fcvtzsW(Arm64.X11, Arm64.D0);
						a.scvtfW(Arm64.D2, Arm64.X11);
						a.fcmp(Arm64.D0, Arm64.D2);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.mvnW(Arm64.X11, Arm64.X11);
						a.scvtfW(Arm64.D0, Arm64.X11);
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					case Op.goto_:
						a.b(cLabels.get(cCode[cpc++]));
					case Op.if_false | Op.if_true:
						var tgt = cCode[cpc++];
						a.subXImm(Arm64.X23, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
						a.cbzW(Arm64.X9, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
						a.fcmpZero(Arm64.D0);
						if (cop == Op.if_false) {
							a.bCond(Arm64.COND_EQ, cLabels.get(tgt));
							a.bCond(Arm64.COND_VS, cLabels.get(tgt));
						} else {
							var skipBr = a.newLabel();
							a.bCond(Arm64.COND_EQ, skipBr);
							a.bCond(Arm64.COND_VS, skipBr);
							a.b(cLabels.get(tgt));
							a.bind(skipBr);
						}
					case Op.cmp_jump:
						var kind = cCode[cpc++], jt = cCode[cpc++] != 0, tgt = cCode[cpc++];
						a.subXImm(Arm64.X23, Arm64.X23, 2);
						a.addXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X23);
						a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
						a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
						a.cbzW(Arm64.X11, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
						a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
						a.fcmp(Arm64.D0, Arm64.D1);
						a.bCond(cmpCond(kind, jt), cLabels.get(tgt));
					case Op.cmp_loc_num_jump:
						var loc = inlBase + cCode[cpc++], ci = cCode[cpc++], kind = cCode[cpc++], jt = cCode[cpc++] != 0, tgt = cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, loc);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, loc);
						a.ldrD(Arm64.D1, Arm64.X22, cConstBase + ci);
						a.fcmp(Arm64.D0, Arm64.D1);
						a.bCond(cmpCond(kind, jt), cLabels.get(tgt));
					case Op.cmp_loc_loc_jump:
						var la = inlBase + cCode[cpc++], lb = inlBase + cCode[cpc++], kind = cCode[cpc++], jt = cCode[cpc++] != 0, tgt = cCode[cpc++];
						a.ldrb(Arm64.X9, Arm64.X21, la);
						a.ldrb(Arm64.X10, Arm64.X21, lb);
						a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
						a.cmpWImm(Arm64.X9, 1);
						a.bCond(Arm64.COND_NE, inlDeoptLbl);
						a.ldrD(Arm64.D0, Arm64.X19, la);
						a.ldrD(Arm64.D1, Arm64.X19, lb);
						a.fcmp(Arm64.D0, Arm64.D1);
						a.bCond(cmpCond(kind, jt), cLabels.get(tgt));
					case Op.drop:
						a.subXImm(Arm64.X23, Arm64.X23, 1);
					case Op.dup:
						a.subXImm(Arm64.X9, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
						a.cbzW(Arm64.X10, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						pushNumD(Arm64.D0);
					case Op.nip:
						a.subXImm(Arm64.X9, Arm64.X23, 2);
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X10);
						a.cbzW(Arm64.X11, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.strbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
						a.movX(Arm64.X23, Arm64.X10);
					case Op.swap:
						a.subXImm(Arm64.X9, Arm64.X23, 2);
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
						a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
						a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
						a.cbzW(Arm64.X11, inlDeoptLbl);
						a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
						a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
						a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					case Op.return_:
						a.b(inlRetLbl);
					case Op.return_undef:
						a.b(inlRetUndefLbl);
					case Op.throw_ | Op.mod | Op.undefined | Op.null_ | Op.push_true | Op.push_false
						| Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.neq | Op.strict_eq | Op.strict_neq | Op.lnot:
						// Clean deopt to slowCallLbl (preserves exact exception stack trace & JS semantics!)
						a.b(inlDeoptLbl);
					case _:
						a.b(inlDeoptLbl);
				}
			}

			// Normal numeric return from inlined callee
			a.bind(inlRetLbl);
			a.subXImm(Arm64.X9, Arm64.X23, 1);
			a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
			a.cbzW(Arm64.X10, inlDeoptLbl);
			a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
			a.ldrX(Arm64.X23, Arm64.SP, 12);
			var popCount = isMethod ? argc + 1 : argc;
			if (popCount > 0) a.subXImm(Arm64.X23, Arm64.X23, popCount);
			a.subXImm(Arm64.X9, Arm64.X23, 1);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
			a.movzX(Arm64.X10, 1);
			a.strbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
			a.b(doneCallLbl);

			// Undefined return from inlined callee
			a.bind(inlRetUndefLbl);
			a.ldrX(Arm64.X23, Arm64.SP, 12);
			a.subXImm(Arm64.X23, Arm64.X23, popCount + 1);
			a.movzX(Arm64.X0, 0);
			a.movX(Arm64.X1, Arm64.X23);
			callHelper(H_PUSH_SPECIAL);
			a.addXImm(Arm64.X23, Arm64.X23, 1);
			a.b(doneCallLbl);

			// Deopt on guard miss, exception, or non-numeric edge case: restore caller sp & run H_CALL!
			a.bind(inlDeoptLbl);
			a.ldrX(Arm64.X23, Arm64.SP, 12);
			a.b(slowCallLbl);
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
				a.movImm32(Arm64.X0, DEOPT_FLAG | (pc << 8));
				a.b(epilogueDeopt);
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}

			var op = code[pc++];

			// Fused comparison + branch when not jumped into the middle:
			// (lt|lte|gt|gte|strict_eq|strict_neq|eq|neq) followed directly by (if_false|if_true)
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
				a.subXImm(Arm64.X23, Arm64.X23, 2);
				a.addXImm(Arm64.X10, Arm64.X23, 1);
				a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X23);
				a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
				a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
				a.cbzW(Arm64.X11, slowLbl);
				a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
				a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(cmpCond(cmpKind, jt), tgtLbl);
				a.b(doneLbl);
				a.bind(slowLbl);
				a.movImm32(Arm64.X0, cmpKind);
				a.movX(Arm64.X1, Arm64.X23);
				a.movImm32(Arm64.X2, pc);
				callHelper(H_CMP_JUMP);
				a.tbnzX(Arm64.X0, 31, epilogueThrow);
				if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
				a.bind(doneLbl);
				continue;
			}

			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					a.ldrD(Arm64.D0, Arm64.X22, ci);
					pushNumD(Arm64.D0);

				case Op.push_const:
					var ci = code[pc++];
					a.movImm32(Arm64.X0, ci);
					a.movX(Arm64.X1, Arm64.X23);
					callHelper(H_PUSH_CONST);
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.undefined | Op.null_ | Op.push_false | Op.push_true | Op.push_this | Op.object:
					var sk = switch op {
						case Op.undefined: 0;
						case Op.null_: 1;
						case Op.push_false: 2;
						case Op.push_true: 3;
						case Op.object: 5;
						case _: 4;
					};
					a.movzX(Arm64.X0, sk);
					a.movX(Arm64.X1, Arm64.X23);
					callHelper(H_PUSH_SPECIAL);
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.get_loc | Op.get_loc_check:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.b(doneLbl);
					a.bind(slowLbl);
					if (op == Op.get_loc_check) {
						var okLbl = a.newLabel();
						a.cmpWImm(Arm64.X9, 2);
						a.bCond(Arm64.COND_NE, okLbl);
						a.movImm32(Arm64.X0, slot);
						a.movImm32(Arm64.X1, pc);
						callHelper(H_TDZ);
						a.b(epilogueThrow);
						a.bind(okLbl);
					}
					a.addXImm(Arm64.X0, Arm64.X23, localCount);
					a.movImm32(Arm64.X1, slot);
					callHelper(H_COPY_SLOT);
					a.strbIdx(Arm64.XZR, Arm64.X25, Arm64.X23);
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.bind(doneLbl);

				case Op.put_loc | Op.put_loc_check_init | Op.put_loc_check:
					var slot = code[pc++];
					if (op == Op.put_loc_check) {
						var okLbl = a.newLabel();
						a.ldrb(Arm64.X9, Arm64.X21, slot);
						a.cmpWImm(Arm64.X9, 2);
						a.bCond(Arm64.COND_NE, okLbl);
						a.movImm32(Arm64.X0, slot);
						a.movImm32(Arm64.X1, pc);
						callHelper(H_TDZ);
						a.b(epilogueThrow);
						a.bind(okLbl);
					}
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strD(Arm64.D0, Arm64.X19, slot);
					a.strb(Arm64.X9, Arm64.X21, slot);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, slot);
					a.addXImm(Arm64.X1, Arm64.X23, localCount);
					callHelper(H_COPY_SLOT);
					a.strb(Arm64.XZR, Arm64.X21, slot);
					a.bind(doneLbl);

				case Op.set_loc:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.strD(Arm64.D0, Arm64.X19, slot);
					a.strb(Arm64.X9, Arm64.X21, slot);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, slot);
					a.addXImm(Arm64.X1, Arm64.X10, localCount);
					callHelper(H_COPY_SLOT);
					a.strb(Arm64.XZR, Arm64.X21, slot);
					a.bind(doneLbl);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					a.movzX(Arm64.X9, 2);
					a.strb(Arm64.X9, Arm64.X21, slot);

				case Op.get_var | Op.get_var_undef | Op.get_var_ref | Op.get_var_ref_check:
					var arg = code[pc++];
					a.movImm32(Arm64.X0, op);
					a.movImm32(Arm64.X1, arg);
					a.movX(Arm64.X2, Arm64.X23);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_VAR_OP);
					checkThrow();
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.put_var | Op.put_var_ref | Op.put_var_ref_check | Op.put_var_ref_check_init:
					var arg = code[pc++];
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.movImm32(Arm64.X0, op);
					a.movImm32(Arm64.X1, arg);
					a.movX(Arm64.X2, Arm64.X23);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_VAR_OP);
					checkThrow();

				case Op.set_var_ref | Op.inc_var_ref:
					var arg = code[pc++];
					a.movImm32(Arm64.X0, op);
					a.movImm32(Arm64.X1, arg);
					a.movX(Arm64.X2, Arm64.X23);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_VAR_OP);
					checkThrow();

				case Op.inc_loc | Op.dec_loc:
					var slot = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.fmovOne(Arm64.D1);
					if (op == Op.inc_loc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X19, slot);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movzX(Arm64.X0, op == Op.inc_loc ? 0 : 1);
					a.movImm32(Arm64.X1, slot);
					a.movzX(Arm64.X2, 0);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.bind(doneLbl);

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, dst);
					a.ldrb(Arm64.X10, Arm64.X21, src);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, dst);
					a.ldrD(Arm64.D1, Arm64.X19, src);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X19, dst);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movzX(Arm64.X0, 2);
					a.movImm32(Arm64.X1, dst);
					a.movImm32(Arm64.X2, src);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.bind(doneLbl);

				case Op.get_loc_add_num | Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					if (op == Op.get_loc_add_num) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					pushNumD(Arm64.D0);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movzX(Arm64.X0, op == Op.get_loc_add_num ? 3 : 4);
					a.movImm32(Arm64.X1, slot);
					a.movImm32(Arm64.X2, ci);
					a.movX(Arm64.X3, Arm64.X23);
					callHelper(H_LOC_SLOW);
					checkThrow();
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.bind(doneLbl);

				case Op.get_field:
					var ci = code[pc++];
					var poly = isTier2 ? extractPolyEntries(b.consts, ci) : null;
					if (poly != null) {
						polyCount++;
						var slowLbl = a.newLabel();
						var hitOut = a.newLabel();
						var doneLbl = a.newLabel();
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.addXImm(Arm64.X11, Arm64.X10, localCount);
						emitPolyCheckDyn(poly, slowLbl, hitOut);
						a.bind(hitOut);
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
						a.movzX(Arm64.X9, 1);
						a.strbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
						a.b(doneLbl);
						a.bind(slowLbl);
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_FIELD);
						checkThrow();
						a.bind(doneLbl);
					} else {
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_FIELD);
						checkThrow();
					}

				case Op.get_field2:
					var ci = code[pc++];
					var poly = isTier2 ? extractPolyEntries(b.consts, ci) : null;
					if (poly != null) {
						polyCount++;
						var slowLbl = a.newLabel();
						var hitOut = a.newLabel();
						var doneLbl = a.newLabel();
						a.subXImm(Arm64.X10, Arm64.X23, 1);
						a.addXImm(Arm64.X11, Arm64.X10, localCount);
						emitPolyCheckDyn(poly, slowLbl, hitOut);
						a.bind(hitOut);
						pushNumD(Arm64.D0);
						a.b(doneLbl);
						a.bind(slowLbl);
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_FIELD2);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
						a.bind(doneLbl);
					} else {
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_FIELD2);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
					}

				case Op.get_loc_field:
					var loc = code[pc++], ci = code[pc++];
					var poly = isTier2 ? extractPolyEntries(b.consts, ci) : null;
					if (poly != null) {
						polyCount++;
						var slowLbl = a.newLabel();
						var hitOut = a.newLabel();
						var doneLbl = a.newLabel();
						emitPolyCheckConst(loc, poly, slowLbl, hitOut, true);
						a.bind(hitOut);
						pushNumD(Arm64.D0);
						a.b(doneLbl);
						a.bind(slowLbl);
						a.movImm32(Arm64.X0, loc);
						a.movImm32(Arm64.X1, ci);
						a.movX(Arm64.X2, Arm64.X23);
						a.movImm32(Arm64.X3, pc);
						callHelper(H_GET_LOC_FIELD);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
						a.bind(doneLbl);
					} else {
						a.movImm32(Arm64.X0, loc);
						a.movImm32(Arm64.X1, ci);
						a.movX(Arm64.X2, Arm64.X23);
						a.movImm32(Arm64.X3, pc);
						callHelper(H_GET_LOC_FIELD);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
					}

				case Op.get_this_field:
					var ci = code[pc++];
					var poly = isTier2 ? extractPolyEntries(b.consts, ci) : null;
					if (poly != null) {
						polyCount++;
						usesThisPoly = true;
						var slowLbl = a.newLabel();
						var hitOut = a.newLabel();
						var doneLbl = a.newLabel();
						emitPolyCheckConst(thisCacheSlot, poly, slowLbl, hitOut, false);
						a.bind(hitOut);
						pushNumD(Arm64.D0);
						a.b(doneLbl);
						a.bind(slowLbl);
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_THIS_FIELD);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
						a.bind(doneLbl);
					} else {
						a.movImm32(Arm64.X0, ci);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_GET_THIS_FIELD);
						checkThrow();
						a.addXImm(Arm64.X23, Arm64.X23, 1);
					}

				case Op.put_field:
					putOps++;
					var ci = code[pc++];
					a.subXImm(Arm64.X23, Arm64.X23, 2);
					a.movImm32(Arm64.X0, ci);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_PUT_FIELD);
					checkThrow();

				case Op.define_field:
					putOps++;
					var ci = code[pc++];
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.movImm32(Arm64.X0, ci);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_DEFINE_FIELD);
					checkThrow();

				case Op.get_array_el:
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.movX(Arm64.X0, Arm64.X23);
					a.movImm32(Arm64.X1, pc);
					callHelper(H_GET_ARRAY_EL);
					checkThrow();

				case Op.get_loc_array_el:
					var al = code[pc++], il = code[pc++];
					a.movImm32(Arm64.X0, al);
					a.movImm32(Arm64.X1, il);
					a.movX(Arm64.X2, Arm64.X23);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_GET_LOC_ARRAY_EL);
					checkThrow();
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.put_array_el:
					putOps++;
					a.subXImm(Arm64.X23, Arm64.X23, 3);
					a.movX(Arm64.X0, Arm64.X23);
					a.movImm32(Arm64.X1, pc);
					callHelper(H_PUT_ARRAY_EL);
					checkThrow();

				case Op.put_array_el_loc_num:
					putOps++;
					var al = code[pc++], il = code[pc++], ci = code[pc++];
					a.movImm32(Arm64.X0, al);
					a.movImm32(Arm64.X1, il);
					a.movImm32(Arm64.X2, ci);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_PUT_ARRAY_EL_LOC_NUM);
					checkThrow();

				case Op.get_length:
					var ci = code[pc++];
					a.movImm32(Arm64.X0, ci);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_GET_LENGTH);
					checkThrow();

				case Op.get_loc_length:
					var loc = code[pc++], ci = code[pc++];
					a.movImm32(Arm64.X0, loc);
					a.movImm32(Arm64.X1, ci);
					a.movX(Arm64.X2, Arm64.X23);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_GET_LOC_LENGTH);
					checkThrow();
					a.addXImm(Arm64.X23, Arm64.X23, 1);

				case Op.call:
					var callPc = pc - 1;
					var argc = code[pc++];
					var fb = callerFeedback != null ? callerFeedback.get(callPc) : null;
					if (isTier2 && fb != null && fb.state == 1 && fb.callee != null && canInlineCallee(b, fb.callee, argc, false)) {
						inlinedCount++;
						var slowCallLbl = a.newLabel();
						var doneCallLbl = a.newLabel();
						emitInlinedCallee(fb.callee, argc, false, slowCallLbl, doneCallLbl);
						a.bind(slowCallLbl);
						a.movImm32(Arm64.X0, argc);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_CALL);
						checkThrow();
						if (argc > 0) a.subXImm(Arm64.X23, Arm64.X23, argc);
						a.bind(doneCallLbl);
					} else {
						uninlinedCalls++;
						a.movImm32(Arm64.X0, argc);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_CALL);
						checkThrow();
						if (argc > 0) a.subXImm(Arm64.X23, Arm64.X23, argc);
					}

				case Op.call_method:
					var callPc = pc - 1;
					var argc = code[pc++];
					var fb = callerFeedback != null ? callerFeedback.get(callPc) : null;
					if (isTier2 && fb != null && fb.state == 1 && fb.callee != null && canInlineCallee(b, fb.callee, argc, true)) {
						inlinedCount++;
						var slowCallLbl = a.newLabel();
						var doneCallLbl = a.newLabel();
						emitInlinedCallee(fb.callee, argc, true, slowCallLbl, doneCallLbl);
						a.bind(slowCallLbl);
						a.movImm32(Arm64.X0, argc);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_CALL_METHOD);
						checkThrow();
						a.subXImm(Arm64.X23, Arm64.X23, argc + 1);
						a.bind(doneCallLbl);
					} else {
						uninlinedCalls++;
						a.movImm32(Arm64.X0, argc);
						a.movX(Arm64.X1, Arm64.X23);
						a.movImm32(Arm64.X2, pc);
						callHelper(H_CALL_METHOD);
						checkThrow();
						a.subXImm(Arm64.X23, Arm64.X23, argc + 1);
					}

				case Op.add | Op.sub | Op.mul | Op.div:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X9, Arm64.X23, 2);
					a.subXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
					a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
					a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
					a.cbzW(Arm64.X11, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					switch op {
						case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
						case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
					}
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.movX(Arm64.X23, Arm64.X10);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_BINOP);
					checkThrow();
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.bind(doneLbl);

				case Op.mod | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr
					| Op.strict_eq | Op.strict_neq | Op.eq | Op.neq | Op.lt | Op.lte | Op.gt | Op.gte:
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_BINOP);
					checkThrow();
					a.subXImm(Arm64.X23, Arm64.X23, 1);

				case Op.neg | Op.inc | Op.dec:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
					a.cbzW(Arm64.X10, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					if (op == Op.neg) {
						a.fneg(Arm64.D0, Arm64.D0);
					} else {
						a.fmovOne(Arm64.D1);
						if (op == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					}
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_UNOP);
					checkThrow();
					a.bind(doneLbl);

				case Op.post_inc | Op.post_dec:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X9, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X9);
					a.cbzW(Arm64.X10, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.fmovOne(Arm64.D1);
					if (op == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					pushNumD(Arm64.D0);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_UNOP);
					checkThrow();
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.bind(doneLbl);

				case Op.plus | Op.not | Op.lnot | Op.typeof_ | Op.is_undefined | Op.is_null | Op.is_undefined_or_null:
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_UNOP);
					checkThrow();

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X23, Arm64.X23, 2);
					a.addXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X23);
					a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
					a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
					a.cbzW(Arm64.X11, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), tgtLbl);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, kind);
					a.movX(Arm64.X1, Arm64.X23);
					a.movImm32(Arm64.X2, pc);
					callHelper(H_CMP_JUMP);
					a.tbnzX(Arm64.X0, 31, epilogueThrow);
					if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
					a.bind(doneLbl);

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, slot);
					a.ldrD(Arm64.D1, Arm64.X22, ci);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), tgtLbl);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, slot);
					a.movImm32(Arm64.X1, ci);
					a.movImm32(Arm64.X2, kind);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_CMP_LOC_NUM);
					a.tbnzX(Arm64.X0, 31, epilogueThrow);
					if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
					a.bind(doneLbl);

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, la);
					a.ldrb(Arm64.X10, Arm64.X21, lb);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cmpWImm(Arm64.X9, 1);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X19, la);
					a.ldrD(Arm64.D1, Arm64.X19, lb);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), tgtLbl);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movImm32(Arm64.X0, la);
					a.movImm32(Arm64.X1, lb);
					a.movImm32(Arm64.X2, kind);
					a.movImm32(Arm64.X3, pc);
					callHelper(H_CMP_LOC_LOC);
					a.tbnzX(Arm64.X0, 31, epilogueThrow);
					if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
					a.bind(doneLbl);

				case Op.if_false:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.fcmpZero(Arm64.D0);
					a.bCond(Arm64.COND_EQ, tgtLbl);
					a.bCond(Arm64.COND_VS, tgtLbl);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.movX(Arm64.X0, Arm64.X23);
					callHelper(H_TRUTH);
					a.cbzW(Arm64.X0, tgtLbl);
					a.bind(doneLbl);

				case Op.if_true:
					var target = code[pc++];
					var tgtLbl = pcLabels.get(target);
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.fcmpZero(Arm64.D0);
					a.bCond(Arm64.COND_EQ, doneLbl);
					a.bCond(Arm64.COND_VS, doneLbl);
					a.b(tgtLbl);
					a.bind(slowLbl);
					a.movX(Arm64.X0, Arm64.X23);
					callHelper(H_TRUTH);
					a.cbnzW(Arm64.X0, tgtLbl);
					a.bind(doneLbl);

				case Op.goto_:
					var target = code[pc++];
					a.b(pcLabels.get(target));

				case Op.throw_:
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.movX(Arm64.X0, Arm64.X23);
					a.movImm32(Arm64.X1, pc);
					callHelper(H_THROW);
					a.b(epilogueThrow);

				case Op.drop:
					a.subXImm(Arm64.X23, Arm64.X23, 1);

				case Op.dup:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.addXImm(Arm64.X0, Arm64.X23, localCount);
					a.addXImm(Arm64.X1, Arm64.X10, localCount);
					callHelper(H_COPY_SLOT);
					a.strbIdx(Arm64.XZR, Arm64.X25, Arm64.X23);
					a.addXImm(Arm64.X23, Arm64.X23, 1);
					a.bind(doneLbl);

				case Op.swap:
					var slowLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.subXImm(Arm64.X9, Arm64.X23, 2);
					a.subXImm(Arm64.X10, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X9);
					a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X10);
					a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
					a.cbzW(Arm64.X11, slowLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
					a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X10);
					a.strDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
					a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X10);
					a.b(doneLbl);
					a.bind(slowLbl);
					a.addXImm(Arm64.X0, Arm64.X9, localCount);
					a.addXImm(Arm64.X1, Arm64.X10, localCount);
					callHelper(H_SWAP_SLOT);
					a.bind(doneLbl);

				case Op.nip | Op.nip1 | Op.dup1 | Op.dup2 | Op.rot3l | Op.rot3r:
					a.movImm32(Arm64.X0, op);
					a.movX(Arm64.X1, Arm64.X23);
					callHelper(H_STACK_PERM);
					switch op {
						case Op.nip | Op.nip1: a.subXImm(Arm64.X23, Arm64.X23, 1);
						case Op.dup1: a.addXImm(Arm64.X23, Arm64.X23, 1);
						case Op.dup2: a.addXImm(Arm64.X23, Arm64.X23, 2);
						case _:
					}

				case Op.return_:
					var boxedLbl = a.newLabel();
					a.subXImm(Arm64.X23, Arm64.X23, 1);
					a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X23);
					a.cbzW(Arm64.X9, boxedLbl);
					a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X23);
					a.strD(Arm64.D0, Arm64.X20, 0);
					a.strb(Arm64.X9, Arm64.X25, 0);
					a.b(epilogueOk);
					a.bind(boxedLbl);
					a.movImm32(Arm64.X0, localCount);
					a.addXImm(Arm64.X1, Arm64.X23, localCount);
					callHelper(H_COPY_SLOT);
					a.strb(Arm64.XZR, Arm64.X25, 0);
					a.b(epilogueOk);

				case Op.return_undef:
					a.b(epilogueUndef);

				case _:
					a.failed = true;
			}
		}

		// ---- Epilogues ----
		var epilogueDone = a.newLabel();
		if (isOsr) {
			a.bind(epilogueDeopt);
			a.orrXShift(Arm64.X0, Arm64.X0, Arm64.X23, 0);
			a.b(epilogueDone);
		}
		a.bind(epilogueUndef);
		a.movzX(Arm64.X0, 1);
		a.b(epilogueDone);

		a.bind(epilogueThrow);
		a.movImm32(Arm64.X0, -2);
		a.b(epilogueDone);

		a.bind(epilogueOk);
		a.movzX(Arm64.X0, 0);

		a.bind(epilogueDone);
		if (isTier2) {
			a.ldpOff(Arm64.X27, Arm64.X28, 80);
			a.ldpOff(Arm64.X25, Arm64.X26, 64);
			a.ldpOff(Arm64.X23, Arm64.X24, 48);
			a.ldpOff(Arm64.X21, Arm64.X22, 32);
			a.ldpOff(Arm64.X19, Arm64.X20, 16);
			a.ldpPost(Arm64.X29, Arm64.X30, 112);
		} else {
			a.ldpOff(Arm64.X25, Arm64.X26, 64);
			a.ldpOff(Arm64.X23, Arm64.X24, 48);
			a.ldpOff(Arm64.X21, Arm64.X22, 32);
			a.ldpOff(Arm64.X19, Arm64.X20, 16);
			a.ldpPost(Arm64.X29, Arm64.X30, 80);
		}
		a.ret();

		// Tier 2 profitability gate: off-heap object mirroring (cacheObjSlot) + callback
		// invalidation (dirty) only beats the interpreter when putOps == 0 and either:
		//  - at least 1 call site is inlined and uninlinedCalls <= inlinedCount, OR
		//  - function has a loop with >= 1 numeric poly IC site and uninlinedCalls < polyCount.
		var profitable = putOps == 0 && ((inlinedCount > 0 && uninlinedCalls <= inlinedCount)
			|| (hasLoop && polyCount > 0 && uninlinedCalls < polyCount));
		if (isTier2 && !profitable && !enableTier1B) return null;

		var words = a.finish();
		if (words == null) return null;
		var totalConsts = constVals.length;
		var constBuf = JitMem.allocOffHeap((totalConsts > 0 ? totalConsts : 1) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...totalConsts) constF[i] = constVals[i];

		var entry = JitMem.emitWords(words);
		if (entry.isNull()) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		compiledCount++;
		if (isTier2) {
			tier2CompiledCount++;
			polyIcSitesCompiled += polyCount;
			inlinedCallSites += inlinedCount;
			var extra = 1 + (inlinedCount > 0 ? MAX_INLINE_STACK + maxInlLocals : 0);
			return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, totalConsts, 3, null, extra, usesThisPoly, inlinedCount > 0);
		}
		generalCompiledCount++;
		return new JitCompiled(entry, constBuf, b.localCount, b.maxStack, totalConsts, 2);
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

	static function syncT1bToFrame(f:Frame, off:Int, localCount:Int, relSp:Int):Void {
		var base = f.base;
		var stackBase = f.stackBase;
		var S = f.S, N = f.N, T = f.T;
		var numP:Ptr<Float> = t1bNums.raw();
		var tagP:Ptr<UInt8> = t1bTags.raw();
		for (i in 0...localCount) {
			var tg = tagP[off + i];
			if (tg == 1) {
				N[base + i] = numP[off + i];
				T[base + i] = true;
			} else if (tg == 2) {
				T[base + i] = false;
				S[base + i] = Run.UNINIT;
			} else {
				T[base + i] = false;
			}
		}
		var maxS = f.c.code.maxStack;
		var lim = relSp < maxS ? relSp : maxS;
		for (i in 0...lim) {
			if (tagP[off + localCount + i] == 1) {
				N[stackBase + i] = numP[off + localCount + i];
				T[stackBase + i] = true;
			} else {
				T[stackBase + i] = false;
			}
		}
	}

	static function runOsrGeneral(f:Frame, slot:JitOsrSlot, sp:Int):Int {
		if (!ensureT1b()) return 0;
		var b = f.c.code;
		var localCount = b.localCount;
		var slots = localCount + b.maxStack;
		if (t1bTop + slots > T1B_CAP) return 0;

		var entryRelSp = sp - f.stackBase;
		if (entryRelSp < 0 || entryRelSp > b.maxStack) return 0;

		var off = t1bTop;
		t1bTop = off + slots;

		var base = f.base;
		var stackBase = f.stackBase;
		var S = f.S, N = f.N, T = f.T;
		var numP:Ptr<Float> = t1bNums.raw();
		var tagP:Ptr<UInt8> = t1bTags.raw();
		for (i in 0...localCount) {
			if (T[base + i]) {
				numP[off + i] = N[base + i];
				tagP[off + i] = 1;
			} else if (Lib.same(S[base + i], Run.UNINIT)) {
				tagP[off + i] = 2;
			} else {
				tagP[off + i] = 0;
			}
		}
		for (i in 0...entryRelSp) {
			if (T[stackBase + i]) {
				numP[off + localCount + i] = N[stackBase + i];
				tagP[off + localCount + i] = 1;
			} else {
				tagP[off + localCount + i] = 0;
			}
		}

		var d = t1bDepth++;
		if (d < t1bFrames.length) {
			t1bFrames[d] = f;
			t1bOffs[d] = off;
		} else {
			t1bFrames.push(f);
			t1bOffs.push(off);
		}

		osrEntryCount++;
		var numsPtr = t1bNums.add(off * 8);
		var stkNumsPtr = t1bNums.add((off + localCount) * 8);
		var tagsPtr = t1bTags.add(off);
		var status:I64 = JitCallSafe.call6(slot.entry, numsPtr, stkNumsPtr, tagsPtr, slot.consts, t1bHelpers, (entryRelSp : I64));

		t1bFrames[d] = null;
		t1bDepth = d;
		t1bTop = off;

		if (status == (0 : I64)) {
			if (tagP[off + localCount] == 1) {
				outIsNum = true;
				outNum = numP[off + localCount];
				outVal = null;
			} else {
				outIsNum = false;
				outVal = f.S[f.base + localCount];
			}
			return 1;
		}
		if (status == (1 : I64)) {
			outIsNum = false;
			outVal = Lib.undef();
			return 1;
		}
		if (status >= (DEOPT_FLAG : I64)) {
			var packed = status.toInt();
			var exitPc = (packed & ~DEOPT_FLAG) >> 8;
			var exitSp = packed & 0xFF;
			syncT1bToFrame(f, off, localCount, exitSp);
			f.pc = exitPc;
			f.sp = f.stackBase + exitSp;
			slot.bails++;
			return 2;
		}
		if (status == (-2 : I64)) {
			var curRelSp = f.sp - f.stackBase;
			if (curRelSp < entryRelSp) curRelSp = entryRelSp;
			syncT1bToFrame(f, off, localCount, curRelSp);
			var err = thrownError;
			thrownError = null;
			throw err;
		}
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
		var map:Map<Int, JitOsrSlot> = cast b.osrEntries;
		if (map == null) {
			map = new Map<Int, JitOsrSlot>();
			b.osrEntries = map;
		}
		var slot = map.get(entryPc);
		if (slot == null) {
			slot = compileOsr(b, entryPc, f);
			#if !helder.release
			if (slot == null && enableTier1B) {
				var gen = compileGeneralImpl(b, entryPc);
				if (gen != null) {
					osrCompiledCount++;
					slot = new JitOsrSlot(entryPc, 2, gen.entry, gen.consts, b.localCount);
				}
			}
			#end
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (slot == null && !enableTier1B && !enableTier2 && SlotsJit.enabled) {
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
						slot = new JitOsrSlot(entryPc, 5, osrEntry, Ptr.nil(), b.localCount);
						slot.height = comp.osrHeight(entryPc);
					}
				}
			}
			#end
			if (slot == null) {
				slot = new JitOsrSlot(entryPc, enableTier1B ? -1 : 0, Ptr.nil(), Ptr.nil(), b.localCount);
			}
			map.set(entryPc, slot);
		}
		// If Tier 1B was turned on after an earlier Tier-1A-only check, allow trying Tier 1B once.
		if (slot.tier <= 0) {
			#if !helder.release
			if (slot.tier == 0 && enableTier1B) {
				var gen = compileGeneralImpl(b, entryPc);
				if (gen != null) {
					osrCompiledCount++;
					slot = new JitOsrSlot(entryPc, 2, gen.entry, gen.consts, b.localCount);
					map.set(entryPc, slot);
				} else {
					slot = new JitOsrSlot(entryPc, -1, Ptr.nil(), Ptr.nil(), b.localCount);
					map.set(entryPc, slot);
					b.osrHits = 0;
					return 0;
				}
			} else
			#end
			{
				b.osrHits = 0;
				return 0;
			}
		}
		if (slot.bails >= MAX_OSR_BAILS) {
			b.osrHits = 0;
			return 0;
		}
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (slot.tier == 5) {
			if (sp != f.stackBase + slot.height || !SlotsJit.enabled) {
				b.osrHits = 0;
				return 0;
			}
			osrEntryCount++;
			if (SlotsJit.runAt(f, slot.entry)) {
				outIsNum = SlotsJit.outIsNum;
				outNum = SlotsJit.outNum;
				outVal = SlotsJit.outVal;
				return 1;
			}
			b.osrHits = 0;
			return 0;
		}
		#end
		var res = slot.tier == 1 ? runOsrTier1A(f, slot, sp) : #if helder.release 0 #else runOsrGeneral(f, slot, sp) #end;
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
	public static var enableTier1B = false;
	public static var enableTier2 = false;
	public static var threshold = 32;
	public static var tier2Threshold = 64;
	public static var osrThreshold = 64;
	public static var compiledCount(default, null) = 0;
	public static var generalCompiledCount(default, null) = 0;
	public static var tier2CompiledCount(default, null) = 0;
	public static var polyIcSitesCompiled(default, null) = 0;
	public static var inlinedCallSites(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var osrCompiledCount(default, null) = 0;
	public static var osrEntryCount(default, null) = 0;
	public static var osrBailoutCount(default, null) = 0;
	public static var outNum:Float = 0.0;
	public static var outUndef:Bool = false;
	public static var outVal:Dynamic = null;
	public static var outIsNum:Bool = false;

	public static inline function tryCompile(b:Code):Void {}

	public static inline function recordCallFeedback(caller:Code, callPc:Int, callee:Code):Void {}

	public static inline function tryRun(b:Code, fromN:Nums, fromT:Tags, at:Int, argc:Int, ?refs:Vector<Ref>):Bool
		return false;

	public static inline function tryRunArgs(b:Code, args:Array<Dynamic>):Bool
		return false;

	public static inline function runGeneral(f:Frame):Bool
		return false;

	public static inline function tryOsr(f:Frame, entryPc:Int, sp:Int):Int
		return 0;

	public static inline function canCompile(b:Code):Bool
		return false;

	public static inline function canCompileGeneral(b:Code):Bool
		return false;
}
#end
