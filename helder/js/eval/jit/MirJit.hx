package helder.js.eval.jit;

import helder.js.eval.Def;
import helder.js.eval.Run.Frame;

#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
import haxe.ds.Vector;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Op as JsOp;
import helder.js.eval.Run;
import helder.js.eval.Slots;
import helder.js.eval.jit.JitMem.JitCall;
import hxmc.Abi;
import hxmc.I64;
import hxmc.Mir;
import hxmc.Obj;
import hxmc.Opt;
import hxmc.Regalloc;
import hxmc.Regalloc.Scratch;
import hxmc.Ssa.SsaReader;
import hxmc.Target;
import hxmc.rt.Types;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

@:hxmc.unsafe(gc)
class MirCompiled {
	public final entry:Ptr;
	public final numConsts:Ptr;
	public final codeLen:Int;
	public final localCount:Int;
	public final totalSlots:Int;
	public final isLeaf:Bool;
	// (a function that calls, without a loop, run in its slots code's place: SlotsJit's call stub enters it as it
	// enters slots code, its calls and the ops it leaves to Haxe straight to SlotsJit's stubs, the rest through stubMirStep)
	public var body = false;
	// (how deep the leaves it calls directly call others directly: each a context and a window of slots past its own)
	public var depth = 0;
	// (the loop header it enters at, its locals read from the frame: -1 where it enters at pc 0, OSR_ALL any of osrPcs,
	// the one run is given)
	public var osr = -1;
	public var osrPcs:Null<Array<Int>> = null;
	public var bails = 0;
	// (its index in MirJit.dnlCallees, once code calls it directly: -1 none)
	public var dnlIdx = -1;
	// (a bail that taught it another guess: recompile rather than bail again)
	public var flipped = false;
	// (flipped as a function it calls through Haxe has code now, to call that: not a recompile of its own where it
	// never bailed)
	public var forCallee = false;

	public function new(entry:Ptr, numConsts:Ptr, codeLen:Int, localCount:Int, totalSlots:Int, isLeaf:Bool) {
		this.entry = entry;
		this.numConsts = numConsts;
		this.codeLen = codeLen;
		this.localCount = localCount;
		this.totalSlots = totalSlots;
		this.isLeaf = isLeaf;
	}
}

// A function's MIR on its way to machine code: built on the main thread, lowered wherever (the worker),
// installed on the main thread. Holds no JS value but `owner`, which only the main thread reads.
class MirJob {
	public var mf:Null<MFunc>;
	public final abi:Abi;
	public final nums:Vector<Float>;
	public final lc:Int;
	public final slots:Int;
	public final leaf:Bool;
	public var body = false;
	public var depth = 0;
	public var osr = -1;
	public var osrPcs:Null<Array<Int>> = null;
	// (the functions it calls through Haxe that MirTier compiles yet: its code compiled again once theirs lands)
	public var awaits:Null<Array<Code>> = null;
	public var owner:Dynamic = null;
	public var text:Null<haxe.io.Bytes> = null;
	public var len = 0;
	// (JitTrace's, set only while it traces: the function, its phases' ms, when it was queued and lowered, its MIR)
	public var code:Null<Code> = null;
	public var times:Null<Array<Float>> = null;
	public var queued = 0.0;
	public var started = 0.0;
	public var sync = true;
	public var dump = false;
	public var before:Null<String> = null;
	public var after:Null<String> = null;
	// (--print-code: the machine code's offsets with the bytecode op, its pc and a load's or store's memory class each
	// instruction came from, "offset:op@class:pc,...", which apps/js/jitdb/mix.mjs joins with callgrind's counts)
	public var map:Null<String> = null;

	public function new(mf:MFunc, abi:Abi, nums:Vector<Float>, lc:Int, slots:Int, leaf:Bool) {
		this.mf = mf;
		this.abi = abi;
		this.nums = nums;
		this.lc = lc;
		this.slots = slots;
		this.leaf = leaf;
	}
}

// Unified Tier-2 Optimizing JS JIT built directly on hxmc's SSA MIR + Opt + Regalloc + a64/x64 stack.
//
// Lowers hot Def.Code + warm Sites.Site IC feedback into speculative SSA MIR:
//   - Numeric locals & expressions live in unboxed F64 hardware registers across loops (zero Slots traffic).
//   - Object/Array/TypedArray/DOM locals live in I64 hardware registers (hot path is GC-free; guard misses
//     exit to @cold bailout blocks that flush live locals + stack back to Slots + off-heap bailRefs, then
//     resume Run.jitResume(f) cleanly at the exact bytecode PC & SP with 100% GC write-barrier safety).
//   - Feedback-baked 1..4 shape poly-ICs for get_field & put_field, dense JsArray.nums / items,
//     JsTypedArray (UINT32/INT32/FLOAT64/UINT8), closure upvalues (Ref), and direct inline DOM getters
//     with typed memory classes (MConst, MFieldAt, MHdr, MElem) so hxmc.Opt's GVN + condProp + LICM
//     automatically eliminate redundant checks and hoist loop-invariant guards & headers out of loops.
//   - Compiles for both ARM64 and x86-64 via hxmc.Target.selector + Regalloc + Target.emitter.
@:access(hxmc.Opt)
@:access(helder.js.eval.jit.SlotsJit)
@:access(helder.js.eval.Run)
@:hxmc.unsafe(gc)
class MirJit {
	public static var enabled = true;
	public static var compiledCount(default, null) = 0;
	public static var inlinedCount(default, null) = 0;
	public static var directCallCount(default, null) = 0;
	public static var runCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var midBailoutCount(default, null) = 0;
	public static var totalBytes(default, null) = 0;
	public static var rejectLog:Array<String> = [];

	// (why the last prepare made no job: JitTrace)
	public static var lastReject = "";
	// (a calls reject's: how many times its bytecode its calls out cost, rounded up)
	public static var lastExcess = 0;

	static inline function rej(reason:String):Dynamic {
		if (rejectLog.length < 30) rejectLog.push(reason);
		lastReject = reason;
		if (JitStats.on) JitStats.count("mir rejects (attempts)", JitStats.why(reason));
		return null;
	}

	public static var outIsNum = false;
	public static var outNum = 0.0;
	public static var outVal:Dynamic = null;

	static inline var TY_UNK = 0;
	static inline var TY_NUM = 1;
	static inline var TY_REF = 2;
	// (a join's operand stack slot, as prepare's stkAt has it)
	static inline var STK_REF = 1;
	static inline var STK_NUM = 2;
	static inline var STK_BOX = 3;

	// Off-heap execution context (128 bytes) passed as param 4 (`ctx`) to every compiled MIR function:
	//   [+0]  selfPtr:Ptr
	//   [+8]  typeFlags:Ptr
	//   [+16] rtTable:Ptr
	//   [+24] bailRefs:Ptr (off-heap Ptr[96] for GC-safe ref flushing on @cold mid-function deopt)
	//   [+32] bailRefMaskLo:I64 (slots 0..63)
	//   [+40] bailRefMaskHi:I64 (slots 64..95)
	//   [+48] ccRefs:Ptr (f.c.refs data pointer for upvalues)
	//   [+56] youngStart:Ptr
	//   [+64] youngSize:I64
	//   [+72] smallInts:Ptr
	//   [+80] undefPtr:Ptr
	//   [+88] boolFalsePtr:Ptr
	//   [+96] boolTruePtr:Ptr
	//   [+104] emptyStrPtr:Ptr
	//   [+112] domInfo:Ptr
	//   [+120] shapesEpochPtr:Ptr
	static inline var CTX_SELF = 0;
	static inline var CTX_TYPE_FLAGS = 8;
	static inline var CTX_RT_TABLE = 16;
	static inline var CTX_BAIL_REFS = 24;
	static inline var CTX_BAIL_MASK_LO = 32;
	static inline var CTX_BAIL_MASK_HI = 40;
	static inline var CTX_CC_REFS = 48;
	static inline var CTX_YOUNG_START = 56;
	static inline var CTX_YOUNG_SIZE = 64;
	static inline var CTX_SMALL_INTS = 72;
	static inline var CTX_UNDEF = 80;
	static inline var CTX_BOOL_FALSE = 88;
	static inline var CTX_BOOL_TRUE = 96;
	static inline var CTX_EMPTY_STR = 104;
	static inline var CTX_DOM_INFO = 112;
	static inline var CTX_SHAPES_EPOCH = 120;
	static inline var CTX_MIR_CALL = 128;
	static inline var CTX_CONSTS = 136;
	static inline var CTX_MIR_SET_NUM = 144;
	static inline var CTX_MATH_SQRT = 152;
	static inline var CTX_MATH_ABS = 160;
	static inline var CTX_YOUNG_TLS = 168;
	static inline var CTX_BARRIER = 176;
	// (the addresses of rt_young_start and rt_young_end: a leaf's ctx, which no refreshCtx fills, reads the
	// nursery through them, as it moves when it grows)
	static inline var CTX_YOUNG_START_AT = 184;
	static inline var CTX_YOUNG_END_AT = 192;
	// (the realm's Object.prototype and the shape of its {}: what a leaf's object literal starts from)
	static inline var CTX_OBJECT_PROTO = 200;
	static inline var CTX_SHAPE_OBJECT = 208;
	// (a direct call's callee: its function, 1 while it has no Frame, 2 once a call out made it one (ctxFrames', kept
	// until it returns, its caller taking it off: mir_dnl_leave), 0 run's; and where its slots start)
	static inline var CTX_FN = 216;
	static inline var CTX_STATE = 224;
	static inline var CTX_REFS_AT = 232;
	// (the collection count when refreshCtx last wrote its references: none moved since, none written again)
	static inline var CTX_GC = 240;
	// (String.prototype, a body's in its shared roots)
	static inline var CTX_STRING_PROTO = 248;
	// (a power of two: a context's depth its offset shifted)
	// (the realm the code runs in, Run.currentRealm: a direct call's callee in it)
	static inline var CTX_REALM = 256;
	// (the global Number at the start, Number(x)'s)
	static inline var CTX_NUMBER_FN = 264;
	// (a direct call's callee: 1 where its this is in its caller's slot before its function's, 0 undefined; its function in the
	// slot before its own: what a collection moved read back from them while it has no Frame)
	static inline var CTX_SELF_SLOT = 272;
	// (the realm's Array.prototype: a push made in compiled code)
	static inline var CTX_ARRAY_PROTO = 280;
	static inline var CTX_STRIDE = 512;
	static inline var CTX_SHIFT = 9;
	static inline var BAIL_REFS_STRIDE = 128 * 8;
	static inline var MAX_MIR_DEPTH = 16;
	// (the deepest chain of leaves a function calls directly: MirCompiled.depth below it)
	static inline var MAX_LEAF_DEPTH = 4;
	static var CALL_WORDS = Std.parseInt(Sys.getEnv("HELDER_MIR_CALL_WORDS") ?? "") ?? 32;
	// (as CALL_WORDS, for a call in a loop to a JS function: where no slots code runs (x64) the interpreter, which runs
	// what MirJit rejects, calls it through Haxe too)
	static var JS_CALL_WORDS = Std.parseInt(Sys.getEnv("HELDER_MIR_JS_CALL_WORDS") ?? "") ?? (JitMem.isArm64() ? 32 : 0);
	// (as CALL_WORDS, for an op in a loop left to Haxe (mir_call kind 5))
	static var STEP_WORDS = Std.parseInt(Sys.getEnv("HELDER_MIR_STEP_WORDS") ?? "") ?? 32;
	// (HELDER_MIR_DNL=0: no direct calls to code that calls out, to measure them)
	static final DNL = Sys.getEnv("HELDER_MIR_DNL") != "0";
	// (a function without a loop up to 2048 words, as a body may be: parse5's _callState, 1618, its tokenizer's
	// dispatch; HELDER_MIR_MOST=0 1024, to measure it)
	static final MOST = Sys.getEnv("HELDER_MIR_MOST") != "0";
	// (the most bytecode words of a function without a loop)
	static var MAX_BODY_LEN = Std.parseInt(Sys.getEnv("HELDER_MIR_MAX_BODY_LEN") ?? "") ?? 2048;
	// (and of one with a loop)
	static var MAX_LEN = Std.parseInt(Sys.getEnv("HELDER_MIR_MAX_LEN") ?? "") ?? 1024;
	// (a function without a loop that calls out compiled where it has this many bytecode words a call; see whole)
	static var WHOLE_WORDS = Std.parseInt(Sys.getEnv("HELDER_MIR_WHOLE_WORDS") ?? "") ?? 16;

	static var mirCtxBase:Ptr = Ptr.nil();
	static var mirLeafCtxBase:Ptr = Ptr.nil();
	// (the context every MirJit body shares: what refreshCtx fills is the same for all, the rest read from the
	// running body's meta entry; a second after it for the leaves a body calls directly)
	static var mirBodyCtxBase:Ptr = Ptr.nil();
	static var bailRefsBase:Ptr = Ptr.nil();
	static var symYoungStart:Ptr = Ptr.nil();
	static var symGcCount:Ptr = Ptr.nil();
	static var symYoungEnd:Ptr = Ptr.nil();
	static var mirDepth = 0;
	static var curFrame:Null<Frame> = null;
	// (each run context's Frame: run's own, or the one last made for a direct call's code that has none)
	static final ctxFrames = new haxe.ds.Vector<Frame>(MAX_MIR_DEPTH);
	// (the code direct calls call that has a Frame made where it bails: mir_dnl_bail's index into it)
	static final dnlCallees:Array<MirCompiled> = [];
	static var curCtx:Ptr = Ptr.nil();
	static var curBailRefs:Ptr = Ptr.nil();
	// Whether run mode's code puts the references it flushes (a call's, a bail's) in its frame's slots, as a body's:
	// hxmc's shadow stack, which each collection scans and moves, where no write barrier is wanted (Slots.Refs). Where
	// MirJit runs alone (x86-64): no copy of them to and from bailRefs around each call. (On arm64 as before.)
	static final slotRefs = !JitMem.isArm64();
	static var thrownError:Dynamic = null;
	static var cachedAbi:Null<Abi> = null;
	static var cachedScratch:Null<Scratch> = null;
	static var mathSqrtFn:Dynamic = null;
	static var mathAbsFn:Dynamic = null;
	static var mathLookedUp = false;

	// a leaf entered as compiled callers enter it (SlotsJit's call stub): its arguments in place from refs, nums and
	// tags on, its status as the stub sees it (< 0 a bail before any write)
	public static function callLeaf(comp:Dynamic, refs:Ptr, nums:Ptr, tags:Ptr, self:Dynamic, ccRefs:Dynamic, consts:Dynamic):I64 {
		var c:MirCompiled = cast comp, ctx = mirLeafCtxBase;
		if (ctx.isNull() || c.entry.isNull()) return (-1 : I64);
		if (Mem.getI32(symGcCount, 0) != movedGc) ctxMoved();
		Mem.setPtr(ctx, CTX_SELF, self != null ? Mem.addr(self) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CC_REFS, ccRefs != null ? Mem.addr(ccRefs) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CONSTS, consts != null ? Mem.addr(consts) : Ptr.nil());
		realmCtx(ctx);
		var st:I64 = JitCall.call6Fast(c.entry, refs, nums, tags, c.numConsts, ctx.toI64(), (0 : I64));
		if (st == (-2 : I64)) {
			var err:Dynamic = thrownError;
			thrownError = null;
			throw err;
		}
		if (st < (0 : I64) && st != YOUNG_FULL) bailoutCount++;
		return st;
	}

	// (a leaf's context once for many calls of it: leafAt, with nothing between them that enters another leaf)
	public static function leafCtx(comp:Dynamic, self:Dynamic, ccRefs:Dynamic, consts:Dynamic):Ptr {
		var c:MirCompiled = cast comp, ctx = mirLeafCtxBase;
		if (ctx.isNull() || c.entry.isNull()) return Ptr.nil();
		if (Mem.getI32(symGcCount, 0) != movedGc) ctxMoved();
		Mem.setPtr(ctx, CTX_SELF, self != null ? Mem.addr(self) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CC_REFS, ccRefs != null ? Mem.addr(ccRefs) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CONSTS, consts != null ? Mem.addr(consts) : Ptr.nil());
		realmCtx(ctx);
		return ctx;
	}

	static inline function realmCtx(ctx:Ptr):Void {
		Mem.setPtr(ctx, CTX_OBJECT_PROTO, Mem.addr(helder.js.Builtins.ObjectProto));
		Mem.setPtr(ctx, CTX_SHAPE_OBJECT, Mem.addr(Shapes.object));
		Mem.setPtr(ctx, CTX_STRING_PROTO, Mem.addr(helder.js.Builtins.StringProto));
		Mem.setPtr(ctx, CTX_ARRAY_PROTO, Mem.addr(helder.js.Builtins.ArrayProto));
		Mem.setPtr(ctx, CTX_REALM, Run.currentRealm != null ? Mem.addr(Run.currentRealm) : Ptr.nil());
		Mem.setPtr(ctx, CTX_NUMBER_FN, Run.numberFn != null ? Mem.addr(Run.numberFn) : Ptr.nil());
	}

	public static inline function leafAt(comp:Dynamic, ctx:Ptr, refs:Ptr, nums:Ptr, tags:Ptr):I64 {
		var c:MirCompiled = cast comp;
		var st:I64 = JitCall.call6Fast(c.entry, refs, nums, tags, c.numConsts, ctx.toI64(), (0 : I64));
		if (st == (-2 : I64)) leafThrow();
		return st;
	}

	static function leafThrow():Void {
		var err:Dynamic = thrownError;
		thrownError = null;
		throw err;
	}

	public static function leafCtxPtr():Ptr {
		if (!ensureCtx()) return Ptr.nil();
		return mirLeafCtxBase;
	}

	public static inline function entryPtr(comp:Dynamic):Ptr {
		var c:MirCompiled = cast comp;
		return c != null ? c.entry : Ptr.nil();
	}

	public static inline function numConstsPtr(comp:Dynamic):Ptr {
		var c:MirCompiled = cast comp;
		return c != null ? c.numConsts : Ptr.nil();
	}

	public static inline function isLeafComp(comp:Dynamic):Bool {
		var c:MirCompiled = cast comp;
		return c != null && c.isLeaf;
	}

	static function ensureCtx():Bool {
		if (!mirCtxBase.isNull()) return true;
		mirCtxBase = JitMem.allocOffHeap(MAX_MIR_DEPTH * CTX_STRIDE);
		mirLeafCtxBase = JitMem.allocOffHeap(MAX_MIR_DEPTH * CTX_STRIDE);
		mirBodyCtxBase = JitMem.allocOffHeap(2 * CTX_STRIDE);
		bailRefsBase = JitMem.allocOffHeap((MAX_MIR_DEPTH + 1) * BAIL_REFS_STRIDE);
		if (mirCtxBase.isNull() || mirLeafCtxBase.isNull() || mirBodyCtxBase.isNull() || bailRefsBase.isNull()) return false;
		var mirCallAddr = Mem.sym("mir_call");
		var mirSetNumAddr = Mem.sym("mir_set_num");
		var barrierAddr = Mem.sym("hxmc_barrier_slow");
		symYoungStart = Mem.sym("rt_young_start");
		symYoungEnd = Mem.sym("rt_young_end");
		symGcCount = Mem.sym("hxmc_gc_count");
		var rt:Ptr<Ptr> = JitRt.rtTable.raw();
		for (d in 0...MAX_MIR_DEPTH) {
			var br = bailRefsBase.add(d * BAIL_REFS_STRIDE);
			var bodies = d < 2 ? [mirBodyCtxBase] : [];
			for (baseP in [mirCtxBase, mirLeafCtxBase].concat(bodies)) {
				var c = baseP.add(d * CTX_STRIDE);
				if (baseP == mirBodyCtxBase) br = bailRefsBase.add(MAX_MIR_DEPTH * BAIL_REFS_STRIDE);
				Mem.setPtr(c, CTX_TYPE_FLAGS, JitRt.typeFlags);
				Mem.setPtr(c, CTX_RT_TABLE, JitRt.rtTable);
				Mem.setPtr(c, CTX_BAIL_REFS, br);
				Mem.setPtr(c, CTX_SMALL_INTS, rt[JitRt.RT_SMALL_INTS]);
				Mem.setPtr(c, CTX_UNDEF, Mem.addr(Lib.undef()));
				Mem.setPtr(c, CTX_BOOL_FALSE, rt[JitRt.RT_BOOL_FALSE]);
				Mem.setPtr(c, CTX_BOOL_TRUE, rt[JitRt.RT_BOOL_TRUE]);
				Mem.setPtr(c, CTX_EMPTY_STR, Mem.addr(""));
				Mem.setPtr(c, CTX_DOM_INFO, JitRt.domInfo);
				Mem.setPtr(c, CTX_SHAPES_EPOCH, rt[JitRt.RT_SHAPES_EPOCH]);
				Mem.setPtr(c, CTX_MIR_CALL, mirCallAddr);
				Mem.setPtr(c, CTX_MIR_SET_NUM, mirSetNumAddr);
				Mem.setPtr(c, CTX_YOUNG_TLS, JitRt.youngTlsPtr);
				Mem.setPtr(c, CTX_BARRIER, barrierAddr);
				Mem.setPtr(c, CTX_YOUNG_START_AT, symYoungStart);
				Mem.setPtr(c, CTX_YOUNG_END_AT, symYoungEnd);
			}
		}
		Mem.setPtr(JitRt.rtTable, JitRt.RT_MIR_LEAF_CTX * 8, mirLeafCtxBase);
		Mem.setPtr(JitRt.rtTable, JitRt.RT_MIR_BODY_CTX * 8, mirBodyCtxBase);
		Mem.setPtr(JitRt.rtTable, JitRt.RT_H_MIR_STEP * 8, Mem.sym("mir_slots_step"));
		Mem.setPtr(JitRt.rtTable, JitRt.RT_H_MIR_BAIL * 8, Mem.sym("mir_slots_bail"));
		return true;
	}

	// (the collection count when the values a collection moves were last written in every context: -1 none yet)
	static var movedGc = -1;

	static function refreshCtx(ctx:Ptr, f:Frame):Void {
		// (first: its lookup of Math can allocate, and so collect, which would move what is written below)
		if (Mem.getI32(symGcCount, 0) != movedGc) ctxMoved();
		var gc = Mem.getI32(symGcCount, 0);
		// (a run context's own: a leaf's and a body's are shared by the functions they run)
		if (Mem.getI32(ctx, CTX_GC) != gc || ctxDepth(ctx) < 0) {
			Mem.setPtr(ctx, CTX_SELF, f.self != null ? Mem.addr(f.self) : Ptr.nil());
			Mem.setPtr(ctx, CTX_CC_REFS, f.c.refs != null ? Mem.addr(f.c.refs) : Ptr.nil());
			Mem.setPtr(ctx, CTX_CONSTS, f.c.code.consts != null ? Mem.addr(f.c.code.consts) : Ptr.nil());
			Mem.setI32(ctx, CTX_GC, gc);
			realmCtx(ctx);
		} else if (realmMoved(ctx)) realmCtx(ctx);
	}

	// (the realm's values in ctx another's than the one running: what a collection did not move changes with it only)
	static inline function realmMoved(ctx:Ptr):Bool
		return Mem.getPtr(ctx, CTX_REALM) != (Run.currentRealm != null ? Mem.addr(Run.currentRealm) : Ptr.nil());

	// The values a collection moves written in every context (run, leaf, body: a direct call's takes its caller's
	// young space only)
	static function ctxMoved():Void {
		if (!mathLookedUp) {
			var g = Run.currentGlobal();
			if (g != null) {
				mathLookedUp = true;
				var m:Dynamic = Lib.get(g, "Math");
				if (m != null && Std.isOfType(m, JsObject)) {
					mathSqrtFn = Lib.get(m, "sqrt");
					mathAbsFn = Lib.get(m, "abs");
				}
			}
		}
		// (Math looked up only once there is a global: until then, every entry; the count read after, as the lookup
		// can collect)
		var gc = Mem.getI32(symGcCount, 0);
		if (mathLookedUp) movedGc = gc;
		var ys = Mem.getPtr(symYoungStart, 0);
		var ye = Mem.getPtr(symYoungEnd, 0);
		var rt:Ptr<Ptr> = JitRt.rtTable.raw();
		var undef = Mem.addr(Lib.undef()), empty = Mem.addr("");
		var sqrt = mathSqrtFn != null ? Mem.addr(mathSqrtFn) : Ptr.nil(), abs = mathAbsFn != null ? Mem.addr(mathAbsFn) : Ptr.nil();
		for (k in 0...2 * MAX_MIR_DEPTH + 2) {
			var ctx = k < MAX_MIR_DEPTH ? mirCtxBase.add(k * CTX_STRIDE) : k < 2 * MAX_MIR_DEPTH ? mirLeafCtxBase.add((k - MAX_MIR_DEPTH) * CTX_STRIDE)
				: mirBodyCtxBase.add((k - 2 * MAX_MIR_DEPTH) * CTX_STRIDE);
			Mem.setPtr(ctx, CTX_YOUNG_START, ys);
			Mem.setI64(ctx, CTX_YOUNG_SIZE, ye.toI64() - ys.toI64());
			Mem.setPtr(ctx, CTX_SMALL_INTS, rt[JitRt.RT_SMALL_INTS]);
			Mem.setPtr(ctx, CTX_UNDEF, undef);
			Mem.setPtr(ctx, CTX_BOOL_FALSE, rt[JitRt.RT_BOOL_FALSE]);
			Mem.setPtr(ctx, CTX_BOOL_TRUE, rt[JitRt.RT_BOOL_TRUE]);
			Mem.setPtr(ctx, CTX_EMPTY_STR, empty);
			Mem.setPtr(ctx, CTX_MATH_SQRT, sqrt);
			Mem.setPtr(ctx, CTX_MATH_ABS, abs);
		}
	}

	// (two flat strings' units the same: 1, else 0; compiled code's ===, which calls it without a Frame: it neither
	// allocates nor throws)
	@:keep @:hxmc.export("mir_str_eq")
	static function mirStrEq(a:Ptr, b:Ptr):Int {
		var x:String = Mem.obj(a), y:String = Mem.obj(b);
		return x == y ? 1 : 0;
	}

	static var strEqAt:Ptr = Ptr.nil();

	static function strEqAddr():Ptr {
		if (strEqAt.isNull()) strEqAt = Mem.sym("mir_str_eq");
		return strEqAt;
	}

	// (a % b of numbers at p and p + 8, put at p: Haxe's %, fmod's)
	@:keep @:hxmc.export("mir_fmod")
	static function mirFmod(p:Ptr):Void {
		Mem.setF64(p, 0, Mem.getF64(p, 0) % Mem.getF64(p, 8));
	}

	static var fmodAt:Ptr = Ptr.nil();

	static function fmodScratch():Ptr {
		if (fmodAt.isNull()) fmodAt = JitMem.allocOffHeap(16);
		return fmodAt;
	}

	// Fast GC-safe float-boxing slot setter (ONLY roots/reloads live I64 refs; keeps all FP locals in registers!).
	@:keep @:hxmc.export("mir_set_num")
	static function mirSetNum(ctx:Ptr, objSlot:Int, slotIdx:Int, liveTotal:Int, val:Float):Void {
		JitStats.hit(JitStats.MIR_SET_NUM);
		var d = ctxDepth(ctx);
		if (d > 0 && Mem.getI64(ctx, CTX_STATE) != (0 : I64)) {
			// (a direct call's code without a Frame: its slots where its context says)
			// (its Frames and its callers' made first, as framelessCall's: what refreshChain reads the moved values from,
			// not the Frames of code that ran at those depths before)
			chainFrame(ctx, d);
			var o:JsObject = cast Slots.refs[refsAt(ctx) + objSlot];
			o.setSlot(slotIdx, val);
			refreshChain(ctx, d);
			return;
		}
		var f = d >= 0 ? ctxFrames[d] : curFrame;
		var bRefs = curBailRefs;
		var base = f.base;
		var maskLo = Mem.getI64(ctx, CTX_BAIL_MASK_LO);
		var maskHi = Mem.getI64(ctx, CTX_BAIL_MASK_HI);
		if (!slotRefs) for (s in 0...liveTotal) {
			var hasRef = s < 64 ? ((maskLo >> s) & (1 : I64)) != (0 : I64) : ((maskHi >> (s - 64)) & (1 : I64)) != (0 : I64);
			if (hasRef) {
				var p = Mem.getPtr(bRefs, s * 8);
				f.S[base + s] = p.isNull() ? null : Mem.obj(p);
			}
		}
		var o:JsObject = cast f.S[base + objSlot];
		o.setSlot(slotIdx, val);
		if (!slotRefs) for (s in 0...liveTotal) {
			var hasRef = s < 64 ? ((maskLo >> s) & (1 : I64)) != (0 : I64) : ((maskHi >> (s - 64)) & (1 : I64)) != (0 : I64);
			if (hasRef) {
				var v:Dynamic = f.S[base + s];
				Mem.setPtr(bRefs, s * 8, v != null ? Mem.addr(v) : Ptr.nil());
			}
		}
		refreshCtx(ctx, f);
	}

	// A call that may be to a built-in that runs without a Frame and without throwing (Run.jitCallFrameless's, which
	// slots code calls as it is): 0 where it ran, its value at its slot, 1 where the code calls mir_call instead.
	@:keep @:hxmc.export("mir_native")
	static function mirNative(ctx:Ptr, argc:Int, argStart:Int, pc:Int, kind:Int):Int {
		var d = ctxDepth(ctx);
		// (a direct call's code with no Frame: its slots where its context says, what a collection moves read back
		// from its caller's)
		var st = d > 0 ? Mem.getI64(ctx, CTX_STATE) : (0 : I64);
		var f = st == (1 : I64) ? null : d >= 0 ? ctxFrames[d] : curFrame;
		var base = f == null ? refsAt(ctx) : f.base;
		if (f != null) {
			f.pc = pc;
			f.sp = base + argStart - 1 - kind;
		}
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		for (i in base + argStart...base + argStart + argc) if (!T[i]) {
			var v:Dynamic = S[i];
			if (helder.js.Kind.number(v)) {
				N[i] = helder.js.Kind.float(v);
				T[i] = true;
			}
		}
		if (JitStats.on) { var fv:Dynamic = S[base + argStart - 1]; JitStats.count("mir_native", Std.isOfType(fv, JsFunction) ? callLabel(fv) : "?"); }
		var gc = Mem.getI32(symGcCount, 0);
		// (or one mir_call does without a Frame: hasOwnProperty.call, a RegExp's exec)
		if (!Run.jitCallFrameless(argc, base + argStart, kind == 1) && !Run.jitQuietFast(argc, base + argStart, kind == 1)) return 1;
		// (one that allocated, where a collection moved what the contexts hold)
		if (Mem.getI32(symGcCount, 0) != gc) {
			if (st == (0 : I64)) refreshCtx(ctx, f) else refreshChain(ctx, d);
		}
		return 0;
	}

	// (Run.jitHasOwn and Run.jitMapGet for compiled code: they neither allocate nor run code, so take its references as
	// they are; mir_map_get's 1 is the call's way)
	@:keep @:hxmc.export("mir_has_own")
	static function mirHasOwn(fn:Ptr, self:Ptr, a0:Ptr, a1:Ptr, argc:Int):Int
		return Run.jitHasOwn(Mem.obj(fn), Mem.obj(self), Mem.obj(a0), Mem.obj(a1), argc);

	@:keep @:hxmc.export("mir_map_get")
	static function mirMapGet(fn:Ptr, m:Ptr, k:Ptr):Ptr {
		var v:Dynamic = Run.jitMapGet(Mem.obj(fn), Mem.obj(m), Mem.obj(k));
		return Lib.same(v, Lib.hole) ? Ptr.ofI64((1 : I64)) : v == null ? Ptr.nil() : Mem.addr(v);
	}

	// GC-safe runtime call bridge invoked from MirJit via indirect Op.Call:
	//   kind 0 = call, 1 = call_method, 2 = call_constructor
	// Roots live I64 refs into f.S (with Haxe write barriers), executes the call,
	// copies post-GC ref addresses back to bailRefs, refreshes mirCtx, and returns 0 (or -2 on throw).
	@:keep @:hxmc.export("mir_call")
	static function mirCall(ctx:Ptr, argc:Int, argStart:Int, pc:Int, kind:Int, liveTotal:Int):Int {
		JitStats.hit(JitStats.MIR_CALL);
		var d = ctxDepth(ctx);
		if (d > 0 && Mem.getI64(ctx, CTX_STATE) != (0 : I64)) {
			// (ops and built-ins that run no code: in the slots, no Frame made)
			var gc = Mem.getI32(symGcCount, 0);
			var fn:JsFunction = Mem.obj(Mem.getPtr(ctx, CTX_FN));
			// (an exactArgs function's arguments object, at its start: its slots what the direct call passed)
			if (kind == 5 && argc == JsOp.special_object && Mem.getI64(ctx, CTX_STATE) == (1 : I64)) {
				var cb = (fn.code : Closure).code, base = refsAt(ctx);
				// (a function that keeps its arguments is called directly only where exactArgs, DNL_EXACT, has it)
				if (pc == 1 && cb.needArgs && cb.code[1] == Special.ARGUMENTS) {
					var a = Run.jitArgumentsAt(base, cb.argCount);
					Slots.refs[base + argStart] = a;
					Slots.tags[base + argStart] = false;
					if (Mem.getI32(symGcCount, 0) != gc) refreshChain(ctx, d);
					return 0;
				}
			}
			if (quietStep((fn.code : Closure).code, refsAt(ctx), argc, argStart, pc, kind)) {
				if (Mem.getI32(symGcCount, 0) != gc) refreshChain(ctx, d);
				return 0;
			}
			return framelessCall(ctx, d, argc, argStart, pc, kind);
		}
		var f = d >= 0 ? ctxFrames[d] : curFrame;
		var dstSlot = kind == 0 ? argStart - 1 : (kind >= 3 ? argStart : argStart - 2);
		if (slotRefs) {
			// (as from a direct call's: what runs no code done in the frame's slots, the code's references there)
			var gc = Mem.getI32(symGcCount, 0);
			if (quietStep(f.c.code, f.base, argc, argStart, pc, kind)) {
				if (Mem.getI32(symGcCount, 0) != gc) refreshCtx(ctx, f);
				return 0;
			}
			try bridgeOp(f, argc, argStart, pc, kind) catch (e:Dynamic) {
				thrownError = e;
				return -2;
			}
			// (its references in the frame's slots, where the code reads them again)
			refreshCtx(ctx, f);
			return 0;
		}
		var bRefs = curBailRefs;
		var base = f.base;
		var maskLo = Mem.getI64(ctx, CTX_BAIL_MASK_LO);
		var maskHi = Mem.getI64(ctx, CTX_BAIL_MASK_HI);
		for (s in 0...liveTotal) {
			var hasRef = s < 64 ? ((maskLo >> s) & (1 : I64)) != (0 : I64) : ((maskHi >> (s - 64)) & (1 : I64)) != (0 : I64);
			if (hasRef) {
				var p = Mem.getPtr(bRefs, s * 8);
				f.S[base + s] = p.isNull() ? null : Mem.obj(p);
			}
		}
		try bridgeOp(f, argc, argStart, pc, kind) catch (e:Dynamic) {
			thrownError = e;
			return -2;
		}
		if (kind == 5) {
			var eff = helder.js.eval.SlowOps.stackEffect(f.c.code.code, pc - 1, argc);
			var newTop = argStart + eff;
			var refreshEnd = newTop > argStart ? newTop : argStart;
			for (s in 0...refreshEnd) {
				if (!Slots.tags[base + s]) {
					var v:Dynamic = f.S[base + s];
					Mem.setPtr(bRefs, s * 8, v != null ? Mem.addr(v) : Ptr.nil());
				}
			}
			refreshCtx(ctx, f);
			return 0;
		}
		// Copy post-GC ref pointers back to off-heap bailRefs (for live refs + dstSlot!)
		for (s in 0...dstSlot) {
			var hasRef = s < 64 ? ((maskLo >> s) & (1 : I64)) != (0 : I64) : ((maskHi >> (s - 64)) & (1 : I64)) != (0 : I64);
			if (hasRef) {
				var v:Dynamic = f.S[base + s];
				Mem.setPtr(bRefs, s * 8, v != null ? Mem.addr(v) : Ptr.nil());
			}
		}
		if (!Slots.tags[base + dstSlot]) {
			var rv:Dynamic = f.S[base + dstSlot];
			Mem.setPtr(bRefs, dstSlot * 8, rv != null ? Mem.addr(rv) : Ptr.nil());
		}
		refreshCtx(ctx, f);
		return 0;
	}

	// (a run context's depth: -1 where ctx is no run context)
	static inline function ctxDepth(ctx:Ptr):Int {
		var off = (ctx.toI64() - mirCtxBase.toI64()).toInt();
		return off >= 0 && off < MAX_MIR_DEPTH * CTX_STRIDE ? off >> CTX_SHIFT : -1;
	}

	static inline function refsAt(ctx:Ptr):Int
		return ((Mem.getPtr(ctx, CTX_REFS_AT).toI64() - Slots.refs.ptr(0).toI64()) >> 3).toInt();

	// The Frame of the code at context d, made for a direct call's code that has none (and for its callers', that have
	// none either), on top of Run's: what a call out of it or its bail takes. Each made reads its context before any is
	// made, which allocates. Each is kept (state 2) for the call outs after, until its caller takes it off as it returns.
	static function chainFrame(ctx:Ptr, d:Int):Frame {
		var st = Mem.getI64(ctx, CTX_STATE);
		if (d <= 0 || st != (1 : I64)) return ctxFrames[d];
		var fn:JsFunction = Mem.obj(Mem.getPtr(ctx, CTX_FN));
		var self:Dynamic = Mem.obj(Mem.getPtr(ctx, CTX_SELF));
		var base = refsAt(ctx);
		var caller = chainFrame(ctx.add(-CTX_STRIDE), d - 1);
		var f = Run.jitFrameAt(fn, fn.code, base, self, caller);
		ctxFrames[d] = f;
		Mem.setI64(ctx, CTX_STATE, (2 : I64));
		return f;
	}

	// (after a call out of code at context d: the values a collection moved, in its context and its callers' up to
	// run's, from their Frames)
	static function refreshChain(ctx:Ptr, d:Int):Void {
		if (Mem.getI32(symGcCount, 0) != movedGc) ctxMoved();
		var gc = Mem.getI32(symGcCount, 0);
		while (d > 0 && Mem.getI64(ctx, CTX_STATE) != (0 : I64)) {
			// (one no collection ran since it was written: as it is, unless the realm changed)
			if (Mem.getI32(ctx, CTX_GC) != gc) {
				if (Mem.getI64(ctx, CTX_STATE) == (1 : I64)) refreshFrameless(ctx, gc) else {
					var f = ctxFrames[d];
					refreshCtx(ctx, f);
					Mem.setPtr(ctx, CTX_FN, Mem.addr(f.fn));
				}
			} else if (realmMoved(ctx)) realmCtx(ctx);
			ctx = ctx.add(-CTX_STRIDE);
			d--;
		}
		if (d >= 0) refreshCtx(ctx, ctxFrames[d]);
	}

	// (a direct call's context with no Frame (state 1), after a collection: its function and this from its caller's
	// slots, which the collection moved)
	static function refreshFrameless(ctx:Ptr, gc:Int):Void {
		var base = refsAt(ctx), S = Slots.refs;
		var fn:JsFunction = S[base - 1];
		var self:Dynamic = Mem.getI64(ctx, CTX_SELF_SLOT) != (0 : I64) ? S[base - 2] : Lib.undef();
		var c:Closure = fn.code;
		Mem.setPtr(ctx, CTX_FN, Mem.addr(fn));
		Mem.setPtr(ctx, CTX_SELF, self != null ? Mem.addr(self) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CC_REFS, c.refs != null ? Mem.addr(c.refs) : Ptr.nil());
		Mem.setPtr(ctx, CTX_CONSTS, c.code.consts != null ? Mem.addr(c.code.consts) : Ptr.nil());
		Mem.setI32(ctx, CTX_GC, gc);
		realmCtx(ctx);
	}

	// (a direct call's put_field, at top, of a write its site saw that runs no code (Sites.quietPut): made in the
	// slots, no Frame made; false where it is not one)
	// (mir_call's op or call of code cb, its slots from base, where it runs no code: done there, or false)
	static function quietStep(cb:Code, base:Int, argc:Int, argStart:Int, pc:Int, kind:Int):Bool {
		var at = base + argStart;
		return switch kind {
			case 0 | 1: Run.jitQuietFast(argc, at, kind == 1);
			case 5: switch argc {
				case JsOp.add: helder.js.eval.SlowOps.quietOp(JsOp.add, at - 2);
				case JsOp.put_field: quietPutField(cb, at, pc);
				case JsOp.for_in_start: Run.jitForInPlain(at - 1);
				case JsOp.for_in_next: Run.jitForInNextQuiet(at);
				case JsOp.get_loc_array_el: quietGetEl(cb, base, pc, at);
				// (a field read a site's record answers: an own or inherited data property, or none)
				case JsOp.get_field: quietGetField(cb, cb.code[pc], at - 1, at - 1);
				case JsOp.get_loc_field: quietGetField(cb, cb.code[pc + 1], base + cb.code[pc], at);
				case _: false;
			}
			case _: false;
		}
	}

	static function quietGetField(cb:Code, ci:Int, from:Int, dst:Int):Bool {
		var site:Dynamic = cb.consts[ci];
		if (!Std.isOfType(site, Sites.Site) || Slots.tags[from]) return false;
		return Sites.quietGet(Slots.refs[from], site, dst);
	}

	static function quietPutField(cb:Code, i:Int, pc:Int):Bool {
		var site:Dynamic = cb.consts[cb.code[pc]];
		if (!Std.isOfType(site, Sites.Site) || Slots.tags[i - 2]) return false;
		var o:Dynamic = Slots.refs[i - 2];
		var v:Dynamic = Slots.tags[i - 1] ? (Slots.nums[i - 1] : Dynamic) : Slots.refs[i - 1];
		if (Std.isOfType(v, helder.js.eval.StrRope)) return false;
		return Sites.quietPut(o, site, v);
	}

	// (get_loc_array_el's own data property of a plain object by a string key, at its destination dst: false where it
	// may run code or is no such one)
	static function quietGetEl(cb:Code, base:Int, pc:Int, dst:Int):Bool {
		var oi = base + cb.code[pc], ki = base + cb.code[pc + 1];
		if (Slots.tags[oi] || Slots.tags[ki]) return false;
		var o:Dynamic = Slots.refs[oi], k:Dynamic = Slots.refs[ki];
		if (!Std.isOfType(o, JsObject) || !helder.js.Kind.string(k)) return false;
		var obj:JsObject = o;
		if (obj.form != Form.PLAIN || obj.bits & JsObject.PROXY != 0 || obj.layout != null) return false;
		var s = obj.shape, i = s.slotOf(k);
		if (i < 0 || s.attrs[i] & Attr.ACCESSOR != 0) return false;
		var v:Dynamic = obj.getSlot(i);
		if (helder.js.Kind.number(v)) {
			Slots.tags[dst] = true;
			Slots.nums[dst] = helder.js.Kind.float(v);
		} else {
			Slots.tags[dst] = false;
			Slots.refs[dst] = v;
		}
		return true;
	}

	// mir_call from a direct call's code: the op on the Frame made for it (or made before), kept after
	static function framelessCall(ctx:Ptr, d:Int, argc:Int, argStart:Int, pc:Int, kind:Int):Int {
		var md = mirDepth;
		var f = chainFrame(ctx, d);
		// (its Frames kept: the op's own taken off)
		var rd = Run.jitDepth(), rt = Run.jitTop();
		var act = Run.jitActive(f.depth);
		mirDepth = d + 1;
		var st = 0;
		try bridgeOp(f, argc, argStart, pc, kind) catch (e:Dynamic) {
			thrownError = e;
			st = -2;
		}
		mirDepth = md;
		Run.jitActive(act);
		Run.jitLeave(rd, rt);
		refreshChain(ctx, d);
		return st;
	}

	// A direct call's callee that a call out made a Frame for (state 2), returned: its Frame taken off
	@:keep @:hxmc.export("mir_dnl_leave")
	static function dnlLeave(ctx:Ptr):Void {
		var f = ctxFrames[ctxDepth(ctx)];
		Run.jitLeave(f.depth, f.savedTop);
		Mem.setI64(ctx, CTX_STATE, (1 : I64));
	}

	// A direct construct's this: a new object of the function's prototype, for a function in slot at that is its own
	// new.target and an ordinary one (0 where it is not: the construct made through Haxe); the contexts read again
	// after a collection, as after mir_native.
	@:keep @:hxmc.export("mir_new_this")
	static function mirNewThis(ctx:Ptr, at:Int):I64 {
		var d = ctxDepth(ctx);
		var st = d > 0 ? Mem.getI64(ctx, CTX_STATE) : (0 : I64);
		var f = st == (1 : I64) ? null : d >= 0 ? ctxFrames[d] : curFrame;
		var base = f == null ? refsAt(ctx) : f.base;
		var fn:Dynamic = Slots.refs[base + at];
		if (!Std.isOfType(fn, JsFunction) || Slots.refs[base + at + 1] != fn) return 0;
		var jfn:JsFunction = fn;
		var cc:Closure = Std.isOfType(jfn.code, Closure) ? jfn.code : null;
		if (cc == null || jfn.kind == JsFunction.METHOD || jfn.bits & JsObject.PROXY != 0
			|| cc.code.funcKind != FuncKind.NORMAL || cc.code.isClassConstructor || cc.realm != Run.currentRealm) return 0;
		var gc = Mem.getI32(symGcCount, 0);
		var self = new JsObject(helder.js.Lib.protoFrom(jfn, helder.js.Builtins.ObjectProto));
		if (Mem.getI32(symGcCount, 0) != gc) {
			if (st == (0 : I64)) refreshCtx(ctx, f) else refreshChain(ctx, d);
		}
		return Mem.addr(self).toI64();
	}

	static var newThisAt:Ptr = Ptr.nil();

	static function newThisAddr():Ptr {
		if (newThisAt.isNull()) newThisAt = Mem.sym("mir_new_this");
		return newThisAt;
	}

	// A direct call's callee (dnlCallees[idx], at context ctx) that bailed: the rest of it, or all of it where it bailed
	// before any effect, run by the interpreter on a Frame made for it. Its status as the callee's own: 0 its number
	// in its slot 0, 1 undefined, 2 null, more a reference, -2 thrown.
	@:keep @:hxmc.export("mir_dnl_bail")
	static function dnlBail(ctx:Ptr, status:I64, idx:Int):I64 {
		var comp = dnlCallees[idx], d = ctxDepth(ctx);
		var md = mirDepth;
		var f = chainFrame(ctx, d), b = f.c.code;
		mirDepth = d;
		// (its value's kind as the status has it, 3 a reference: its address taken last, past what may allocate)
		var kind = 0, res:Dynamic = null;
		try {
			if (status == YOUNG_FULL || status == (-1 : I64) || status <= -ATOMIC) {
				if (status != YOUNG_FULL) {
					bailoutCount++;
					comp.bails++;
					noteBail(comp, b, status, f.base);
					if (JitTrace.on()) JitTrace.bail(b, "mir", atomicPc(b, status), "entry", comp.bails);
				}
				Run.jitResetLocals(f);
				untagNums(f, f.base, f.base + b.argCount);
			} else {
				var enc = (-(status)).toInt();
				var pc = (enc >>> 8) & 0xfffff, sp = enc & 0xff;
				if (enc & YOUNG == 0) {
					bailoutCount++;
					midBailoutCount++;
					comp.bails++;
					if (JitTrace.on()) JitTrace.bail(b, "mir", pc, enc & AFTER != 0 ? "after" : "guard", comp.bails);
					flip(comp, f, b, pc, sp, enc & AFTER != 0);
				}
				f.pc = pc;
				f.sp = f.base + comp.localCount + sp;
				untagNums(f, f.base, f.sp);
			}
			var r:Dynamic = Run.jitResume(f);
			if (helder.js.Kind.number(r)) {
				Slots.nums[f.base] = (r : Float);
				Slots.tags[f.base] = true;
			} else if (Lib.same(r, Lib.undef())) kind = 1;
			else if (r == null) kind = 2;
			else {
				kind = 3;
				res = r;
			}
		} catch (e:Dynamic) {
			thrownError = e;
			kind = -2;
		}
		mirDepth = md;
		// (its Frame taken off as it returned, its callers' kept)
		Run.jitLeave(f.depth, f.savedTop);
		Mem.setI64(ctx, CTX_STATE, (1 : I64));
		MirTier.calleeBailed(b, comp);
		refreshChain(ctx.add(-CTX_STRIDE), d - 1);
		return kind == 3 ? Mem.addr(res).toI64() : (kind : I64);
	}

	// A function's code that compiled code calls directly, read at each call: its entry (0 none), constants, index in
	// dnlCallees, depth and slots. Published as MirTier installs it, cleared as it drops it, so its callers call what it
	// has now (not the code it had when they compiled) and need no compile of their own when it changes.
	static inline var DNL_SHIFT = 5;
	static inline var DNL_MAX = 1 << 16;
	// (word 28: the arguments it takes, and how it may be called: as a function (strict, or an arrow), as a method (strict))
	static inline var DNL_CALLABLE = 1 << 16;
	static inline var DNL_METHOD = 1 << 17;
	// (and as a constructor: a function that does not read new.target)
	static inline var DNL_CTOR = 1 << 18;
	// (and only with as many arguments as it takes: its arguments object made from its slots, exactArgs)
	static inline var DNL_EXACT = 1 << 19;
	// (and as a method only where its this is an object: a sloppy function that reads it)
	static inline var DNL_OBJ_METHOD = 1 << 20;
	// (the arguments a direct call may leave out, given undefined)
	static inline var DNL_PAD = 3;
	static var dnlTable:Ptr = Ptr.nil();
	static var dnlSlots = 0;

	static function ensureDnl():Bool {
		if (!dnlTable.isNull()) return true;
		if (!ensureCtx()) return false;
		dnlTable = JitMem.allocOffHeap(DNL_MAX << DNL_SHIFT);
		return !dnlTable.isNull();
	}

	// (m b's code now, null none: what its direct callers call; only code entered at pc 0)
	public static function publish(b:Code, m:Null<MirCompiled>):Void {
		if (b.dnlSlot < 0 && m == null) return;
		if (b.dnlSlot < 0) {
			if (!ensureDnl() || dnlSlots >= DNL_MAX) return;
			b.dnlSlot = dnlSlots++;
		}
		var p = dnlTable.add(b.dnlSlot << DNL_SHIFT);
		if (m == null || m.body || m.osr >= 0) {
			Mem.setI64(p, 0, (0 : I64));
			Mem.setI32(p, 28, 0);
			return;
		}
		if (m.dnlIdx < 0) {
			m.dnlIdx = dnlCallees.length;
			dnlCallees.push(m);
		}
		Mem.setI64(p, 8, m.numConsts.toI64());
		Mem.setI32(p, 16, m.dnlIdx);
		Mem.setI32(p, 20, m.depth);
		Mem.setI32(p, 24, m.totalSlots);
		var exact = b.needArgs && exactArgs(b);
		var plain = b.funcKind == FuncKind.NORMAL && (!b.needArgs || exact) && !b.isClassConstructor;
		// (a sloppy function's this is its caller's made an object, the global one for none: one that never reads it takes
		// any, one that does is called directly as a method only on an object, DNL_OBJ_METHOD)
		var anyThis = b.strict || !readsThis(b);
		Mem.setI32(p, 28, !plain ? 0 : b.argCount | (anyThis || b.isArrow ? DNL_CALLABLE : 0) | (anyThis ? DNL_METHOD : DNL_OBJ_METHOD)
			| (!b.isArrow && !helder.js.eval.SlowOps.readsNewTarget(b) ? DNL_CTOR : 0) | (exact ? DNL_EXACT : 0));
		Mem.setI64(p, 0, m.entry.toI64());
	}

	// (b's arguments: a strict one made at its start, and nothing else of them read (no rest, no other arguments object), so a
	// direct call that passes as many as it takes makes it from its slots: DNL_EXACT)
	static function exactArgs(b:Code):Bool {
		var code = b.code;
		if (!b.strict || code.length < 2 || code[0] != JsOp.special_object || code[1] != Special.ARGUMENTS) return false;
		var p = 2;
		while (p < code.length) {
			var op = code[p];
			if (op == JsOp.rest || op == JsOp.special_object && (code[p + 1] == Special.ARGUMENTS || code[p + 1] == Special.MAPPED_ARGUMENTS
				|| code[p + 1] == Special.GIVEN_ARGUMENTS)) return false;
			p += 1 + JsOp.SIZE[op];
		}
		return true;
	}

	// (b reads its this: as a value, a field of it, or where a direct eval or a with may)
	public static function readsThis(b:Code):Bool {
		var code = b.code, p = 0;
		while (p < code.length) {
			switch (code[p]) {
				case JsOp.push_this | JsOp.get_this_field | JsOp.eval | JsOp.apply_eval | JsOp.with_get_var | JsOp.with_put_var
					| JsOp.with_delete_var | JsOp.with_get_ref | JsOp.scope_get_var_checkthis | JsOp.get_super | JsOp.get_super_value
					| JsOp.put_super_value:
					return true;
				default:
			}
			p += 1 + JsOp.SIZE[code[p]];
		}
		return false;
	}

	// (b makes a mapped arguments object: its parameters and its elements one)
	static function mappedArgs(b:Code):Bool {
		var code = b.code, p = 0;
		while (p < code.length) {
			if (code[p] == JsOp.special_object && code[p + 1] == Special.MAPPED_ARGUMENTS) return true;
			p += 1 + JsOp.SIZE[code[p]];
		}
		return false;
	}

	static var dnlBailAt:Ptr = Ptr.nil();

	static function dnlBailAddr():Ptr {
		if (dnlBailAt.isNull()) dnlBailAt = Mem.sym("mir_dnl_bail");
		return dnlBailAt;
	}

	// (a string literal's address: static, never moved)
	static function litAddr(s:String):I64
		return Mem.addr(s).toI64();

	static var dnlLeaveAt:Ptr = Ptr.nil();

	static function dnlLeaveAddr():Ptr {
		if (dnlLeaveAt.isNull()) dnlLeaveAt = Mem.sym("mir_dnl_leave");
		return dnlLeaveAt;
	}

	static var nativeAt:Ptr = Ptr.nil();

	static function nativeAddr():Ptr {
		if (nativeAt.isNull()) nativeAt = Mem.sym("mir_native");
		return nativeAt;
	}

	static var hasOwnAt:Ptr = Ptr.nil();
	static var mapGetAt:Ptr = Ptr.nil();

	// (a callee as HELDER_JIT_STATS=2 names it: a built-in's id and name, or a function's source offset and tier state)
	static function callLabel(callee:JsFunction):String {
		var c:Code = Std.isOfType(callee.code, Closure) ? (callee.code : Closure).code : null;
		return c != null ? 'js @${c.sourceStart} state ${c.jitState}' : 'call ${callee.fast} ${Std.string(helder.js.Lib.getNamed(callee, "name"))}';
	}

	// (slots from..to the interpreter takes over from compiled code: a reference that boxes a number, as a get_array_el's
	// that may be a hole leaves one, put back as Run keeps a number, in nums and tagged; Run's ops take a slot tagged a
	// reference for one that holds no number, a === of it against a number false)
	static function untagNums(f:Frame, from:Int, to:Int):Void {
		var refs = f.S, nums = f.N, tags = f.T;
		for (i in from...to) if (!tags[i]) {
			var v:Dynamic = refs[i];
			if (helder.js.Kind.number(v)) {
				nums[i] = helder.js.Kind.float(v);
				tags[i] = true;
			}
		}
	}

	// The op behind a mir_call or a body's stubMirStep, on f's slots (their references in f.S).
	static function bridgeOp(f:Frame, argc:Int, argStart:Int, pc:Int, kind:Int):Void {
		var base = f.base;
		var dstSlot = kind == 0 ? argStart - 1 : (kind >= 3 ? argStart : argStart - 2);
		f.pc = pc;
		f.sp = base + dstSlot;
		// (a call's arguments as its callee, the interpreter's or Haxe's, takes them)
		if (kind <= 2) untagNums(f, base + argStart, base + argStart + argc);
		// (HELDER_JIT_STATS=2: what the calls and ops through Haxe are, by name)
		if (JitStats.detail) {
			var callee:Dynamic = kind <= 2 ? Slots.refs[base + argStart - 1] : null;
			JitStats.count("mir_call", kind <= 2 ? (Std.isOfType(callee, JsFunction) ? callLabel(callee) : "call ?")
				: kind == 5 ? JitTrace.opName(f.c.code.code[pc - 1]) + ((argc == JsOp.put_field || argc == JsOp.get_field) && Std.isOfType(f.c.code.consts[f.c.code.code[pc]], Sites.Site) ? " " + (f.c.code.consts[f.c.code.code[pc]] : Sites.Site).key : argc == JsOp.get_loc_field && Std.isOfType(f.c.code.consts[f.c.code.code[pc + 1]], Sites.Site) ? " " + (f.c.code.consts[f.c.code.code[pc + 1]] : Sites.Site).key + " in " + JitTrace.name(f.c.code) : " in " + JitTrace.name(f.c.code)) : 'kind $kind');
		}
		if (kind <= 1 && Run.jitCallFrameless(argc, base + argStart, kind == 1)) {}
		else if (kind == 2) Run.jitSlotsCallCtor(f, argc, base + argStart, pc)
		else if (kind == 3) {
			var arr:JsArray;
			if (argc > 0) {
				var allNum = true;
				for (i in 0...argc) if (!Slots.tags[base + argStart + i]) { allNum = false; break; }
				if (allNum) {
					var ns = new Array<Float>();
					for (i in 0...argc) ns.push(Slots.nums[base + argStart + i]);
					arr = new JsArray(helder.js.Builtins.ArrayProto, null, ns);
				} else {
					var its = new Array<Dynamic>();
					for (i in 0...argc) its.push(Slots.tags[base + argStart + i] ? (Slots.nums[base + argStart + i] : Dynamic) : f.S[base + argStart + i]);
					arr = new JsArray(helder.js.Builtins.ArrayProto, its, null);
				}
			} else {
				arr = new JsArray(helder.js.Builtins.ArrayProto, null, []);
			}
			arr.length = argc;
			f.S[base + argStart] = arr;
			Slots.tags[base + argStart] = false;
		} else if (kind == 4) {
			helder.js.eval.SlowOps.hjVarOp(f, JsOp.get_var, argc, argStart, pc);
		} else if (kind == 5) {
			// Explicit rare/setup op bridge (argc = op, argStart = top = lc + sp, pc = p + 1)
			var bc = f.c.code.code;
			switch argc {
				case JsOp.object:
					helder.js.eval.SlowOps.storeRef(f, argStart, new JsObject(helder.js.Builtins.ObjectProto));
				case JsOp.throw_:
					f.sp = base + argStart - 1;
					throw helder.js.Frames.throwing(helder.js.eval.SlowOps.boxSlot(f, argStart - 1));
				case JsOp.fclosure:
					helder.js.eval.SlowOps.storeRef(f, argStart, Run.jitClosure(f.c.code.consts[bc[pc]], f));
				case JsOp.define_field:
					Run.jitDefineField(f.c.code.consts, bc[pc], base + argStart - 1);
				case JsOp.to_string:
					helder.js.eval.SlowOps.storeRef(f, argStart - 1, helder.js.Seed.text(helder.js.eval.SlowOps.boxSlot(f, argStart - 1)));
				case JsOp.put_var | JsOp.put_var_init:
					helder.js.eval.SlowOps.hjVarOp(f, argc, bc[pc], argStart - 1, pc);
				case JsOp.add:
					helder.js.eval.SlowOps.hjBinOp(f, JsOp.add, argStart - 2, pc);
				case JsOp.new_cell:
					var i = base + bc[pc];
					var isN = Slots.tags[i];
					Slots.tags[i] = false;
					f.S[i] = new helder.js.eval.Run.Ref(isN ? null : f.S[i], isN ? Slots.nums[i] : 0, isN);
				case JsOp.new_cell_uninit:
					var i = base + bc[pc];
					Slots.tags[i] = false;
					f.S[i] = new helder.js.eval.Run.Ref(Lib.undef(), 0, false);
				case JsOp.close_loc:
					var i = base + bc[pc];
					var r:helder.js.eval.Run.Ref = cast f.S[i];
					f.S[i] = new helder.js.eval.Run.Ref(r.v, r.n, r.isNum);
				case JsOp.set_name:
					Run.setName(helder.js.eval.SlowOps.boxSlot(f, argStart - 1), f.c.code.consts[bc[pc]]);
				case JsOp.copy_data_properties:
					var mask = bc[pc];
					Run.copyDataProperties(helder.js.eval.SlowOps.boxSlot(f, argStart - 1 - (mask & 3)), helder.js.eval.SlowOps.boxSlot(f, argStart - 1 - ((mask >> 2) & 7)), helder.js.eval.SlowOps.boxSlot(f, argStart - 1 - ((mask >> 5) & 7)));
				case JsOp.get_field:
					var o:Dynamic = helder.js.eval.SlowOps.boxSlot(f, argStart - 1);
					var site = Run.ensureSite(f.c.code.consts, bc[pc]);
					var v:Dynamic = Sites.get(o, site);
					if (helder.js.Kind.number(v)) { Slots.tags[base + argStart - 1] = true; Slots.nums[base + argStart - 1] = (v : Float); }
					else helder.js.eval.SlowOps.storeRef(f, argStart - 1, v);
				case JsOp.get_loc_field:
					var o:Dynamic = helder.js.eval.SlowOps.boxSlot(f, bc[pc]);
					var site = Run.ensureSite(f.c.code.consts, bc[pc + 1]);
					var v:Dynamic = Sites.get(o, site);
					if (helder.js.Kind.number(v)) { Slots.tags[base + argStart] = true; Slots.nums[base + argStart] = (v : Float); }
					else helder.js.eval.SlowOps.storeRef(f, argStart, v);
				case JsOp.get_this_field:
					var site = Run.ensureSite(f.c.code.consts, bc[pc]);
					var v:Dynamic = Sites.get(f.self, site);
					if (helder.js.Kind.number(v)) { Slots.tags[base + argStart] = true; Slots.nums[base + argStart] = (v : Float); }
					else helder.js.eval.SlowOps.storeRef(f, argStart, v);
				case JsOp.get_field2:
					var o:Dynamic = helder.js.eval.SlowOps.boxSlot(f, argStart - 1);
					var site = Run.ensureSite(f.c.code.consts, bc[pc]);
					var v:Dynamic = Sites.get(o, site);
					if (helder.js.Kind.number(v)) { Slots.tags[base + argStart] = true; Slots.nums[base + argStart] = (v : Float); }
					else helder.js.eval.SlowOps.storeRef(f, argStart, v);
				case JsOp.put_field:
					var o:Dynamic = helder.js.eval.SlowOps.boxSlot(f, argStart - 2);
					var v:Dynamic = helder.js.eval.SlowOps.boxSlot(f, argStart - 1);
					var site = Run.ensureSite(f.c.code.consts, bc[pc]);
					Sites.put(o, site, v, !f.c.code.strict);
				case JsOp.put_array_el:
					helder.js.eval.SlowOps.hjPutArrayEl(f, argStart - 3, argStart - 2, argStart - 1, pc);
				// (an element read of an object that is no array: its value either kind, as the slot's tag says)
				case JsOp.get_array_el:
					helder.js.eval.SlowOps.hjGetArrayEl(f, argStart - 2, argStart - 1, argStart - 2, pc);
				case JsOp.get_loc_array_el:
					helder.js.eval.SlowOps.hjGetArrayEl(f, bc[pc], bc[pc + 1], argStart, pc);
				// (an array's destructuring, a for-of loop: its value a reference, as MirJit takes what such an op
				// pushes)
				case JsOp.for_of_start | JsOp.for_of_next | JsOp.iterator_close:
					Run.jitRareOp(f, argc, argc == JsOp.for_of_next ? bc[pc] : 0, argStart - 1);
					var i = base + argStart;
					if (argc == JsOp.for_of_next && Slots.tags[i]) {
						Slots.tags[i] = false;
						f.S[i] = (Slots.nums[i] : Dynamic);
					}
				// (a for-in loop: its ForIn a reference; its key and done a value and a boolean, as for_of_next's)
				case JsOp.for_in_start:
					f.sp = base + argStart;
					Run.jitForInStart(f, argStart - 1);
				case JsOp.for_in_next:
					f.sp = base + argStart;
					Run.jitForInNext(f, argStart);
					var i = base + argStart;
					if (Slots.tags[i]) {
						Slots.tags[i] = false;
						f.S[i] = (Slots.nums[i] : Dynamic);
					}
				case JsOp.special_object:
					helder.js.eval.SlowOps.storeRef(f, argStart, Run.jitArguments(f, bc[pc]));
				case JsOp.rest:
					var first = bc[pc];
					helder.js.eval.SlowOps.storeRef(f, argStart, Lib.array(first < f.args.length ? f.args.slice(first) : []));
				case JsOp.typeof_:
					var i = base + argStart - 1;
					var t = Slots.tags[i] ? helder.js.Seed.TYPEOF[helder.js.Seed.NUMBER] : (Std.isOfType(f.S[i], helder.js.eval.StrRope) ? helder.js.Seed.TYPEOF[helder.js.Seed.STRING] : helder.js.Seed.typeOf(f.S[i]));
					helder.js.eval.SlowOps.storeRef(f, argStart - 1, t);
				// (`key in obj`: its boolean in the key's slot)
				case JsOp.in_:
					helder.js.eval.SlowOps.hjBinOp(f, JsOp.in_, argStart - 2, pc);
				case _:
			}
		} else Run.jitSlotsCall(f, argc, base + argStart, pc, kind == 1);
	}

	// A MirJit body's op left to Haxe (stubMirStep: kind 5 and what stubCall can't take), its references in f.S
	// where the body put them.
	@:keep @:hxmc.export("mir_slots_step")
	static function slotsStep(f:Frame, argc:Int, argStart:Int, pc:Int, kind:Int):Void {
		JitStats.hit(JitStats.MIR_CALL);
		bridgeOp(f, argc, argStart, pc, kind);
	}

	// A MirJit body's bail, from SlotsJit's call stub with its Frame made: one before any effect -1, the slots code
	// runs the call from the start; elsewhere the rest runs here from where it bailed, its value put at slot 0, 0.
	@:keep @:hxmc.export("mir_slots_bail")
	static function slotsBail(f:Frame, status:I64, info:Ptr):I64 {
		var b = f.c.code;
		var sc:Null<SlotsJit.SlotsCompiled> = cast b.jitEntry;
		var comp:Null<MirCompiled> = sc != null ? cast sc.mir : null;
		var enc = status > -ATOMIC ? (-(status)).toInt() : 0;
		var pc = (enc >>> 8) & 0xfffff, sp = enc & 0xff;
		if (status == YOUNG_FULL) return (-1 : I64);
		var young = status > -ATOMIC && enc & YOUNG != 0;
		if (!young) bailoutCount++;
		if (comp != null && !young) comp.bails++;
		if (status == (-1 : I64) || status <= -ATOMIC || pc == 0) {
			noteBail(comp, b, status, f.base);
			if (JitTrace.on()) JitTrace.bail(b, "mir", status <= -ATOMIC ? (-(status + ATOMIC)).toInt() : -1, "entry", comp != null ? comp.bails : 0);
			if (sc != null && comp != null) SlotsJit.dropMir(b, sc, comp);
			return (-1 : I64);
		}
		if (!young) {
			midBailoutCount++;
			if (JitTrace.on()) JitTrace.bail(b, "mir", pc, enc & AFTER != 0 ? "after" : "guard", comp != null ? comp.bails : 0);
			if (comp != null) flip(comp, f, b, pc, sp, enc & AFTER != 0);
			if (sc != null && comp != null) SlotsJit.dropMir(b, sc, comp);
		}
		var base = f.base;
		f.pc = pc;
		f.sp = base + b.localCount + sp;
		var r:Dynamic = Run.jitResume(f);
		if (helder.js.Kind.number(r)) {
			Slots.nums[base] = (r : Float);
			Slots.tags[base] = true;
		} else {
			f.S[base] = r;
			Slots.tags[base] = false;
		}
		return (0 : I64);
	}

	public static inline function isBodyComp(comp:Dynamic):Bool {
		var c:MirCompiled = cast comp;
		return c != null && c.body;
	}

	static function hostAbi():Null<Abi> {
		if (cachedAbi != null) return cachedAbi;
		var t = hxmc.Platform.target();
		cachedAbi = switch t {
			// (Platform.target: 0 and 1 Linux's static modes, 7 and 8 its glibc mode)
			case 3: Abi.get("macos-arm64");
			case 0 | 7: Abi.get("linux-x86_64");
			case 2: Abi.get("macos-x86_64");
			case 4: Abi.get("windows-x86_64");
			case 1 | 8: Abi.get("linux-arm64");
			case _: null;
		};
		// (as hxmc's driver makes the program's: every function keeps a frame record, x86-64's too, so a walk of the
		// stack through compiled code (the collector's, a stack trace's) finds the frames under it)
		if (cachedAbi != null) cachedAbi.framePointers = true;
		if (cachedAbi != null) cachedScratch = new Scratch(Target.selector(cachedAbi));
		return cachedAbi;
	}

	// Block layout identical to hxmc.Driver.Layout.order (hot loops fall through, @cold blocks last).
	static function orderBlocks(f:MFunc):Vector<MBlock> {
		var cfg = f.cfg(), rpo = cfg.rpo, n = rpo.length;
		var r = new Vector<MBlock>(n);
		var k = 0;
		var placed = new Vector<Bool>(n);
		cfg.loops();
		var head = cfg.loopHead;
		function next(b:MBlock):Null<MBlock> {
			var t = b.term();
			if (t == null || t.op != Br) return null;
			var h = head[cfg.index(b)];
			if (h < 0) return null;
			var x = cfg.index(t.targets[0]), y = cfg.index(t.targets[1]);
			if (x < 0 || y < 0) return null;
			var inX = head[x] == h, inY = head[y] == h;
			if (inX == inY) return null;
			var s = inX ? x : y;
			return placed[s] || rpo[s].cold ? null : rpo[s];
		}
		var start = 0;
		while (true) {
			while (start < n && (placed[start] || rpo[start].cold)) start++;
			if (start == n) break;
			var b = rpo[start];
			while (b != null) {
				placed[cfg.index(b)] = true;
				r[k++] = b;
				b = next(b);
			}
		}
		for (b in rpo) if (b.cold) r[k++] = b;
		return r;
	}

	// Lean JIT pass preset on hxmc.Opt (1-pass GVN + condProp + 1-pass LICM + lowered cleanup + compact).
	static function optimizeJit(mf:MFunc, arm:Bool):Void {
		var o = new Opt(mf);
		o.simplifyCfg();
		var cfg = mf.cfg();
		if (cfg.size == 0) return;
		o.redundancy(cfg);
		if (o.cmpFolded || o.constJoin()) {
			o.simplifyCfg();
			o.pruneBlocks();
			o.mergeBlocks();
			o.simplifyCfg();
			o.dce();
		}
		if (o.condProp()) {
			o.pruneBlocks();
			o.mergeBlocks();
			o.simplifyCfg();
			o.dce();
		}
		if (o.licm()) {
			o.redundancy(mf.cfg());
		}
		Opt.lowered(mf, arm);
		mf.compact();
	}

	// MIR -> Opt -> Isel -> Regalloc -> Emit, into job.text: touches nothing but the job's MFunc, so it runs
	// on the worker as well as here.
	static function lower(job:MirJob, scratch:Scratch):Void {
		var mf = job.mf, abi = job.abi, times = job.times;
		job.mf = null;
		if (times != null) job.started = JitTrace.now();
		if (job.dump) job.before = mf.dump();
		var t = times != null ? JitTrace.now() : 0.0;
		// (on this thread, not the main one: a pure rewrite of the MIR)
		IntForm.run(mf);
		optimizeJit(mf, abi.arm);
		if (times != null) t = lap(times, t);
		if (job.dump) job.after = mf.dump();
		var layout = orderBlocks(mf);
		// (a body leaves X19..X28 to SlotsJit, whose stubs it calls as the slots code does; its frame's pointers are
		// those registers, never a value's, not even by a hint)
		var isel = job.body ? new BodyIsel(abi) : Target.selector(abi);
		var lf = isel.select(mf, layout);
		if (times != null) t = lap(times, t);
		var ra = new Regalloc(lf, isel, scratch);
		if (job.body) for (r in 19...29) scratch.isFpr[r] = 0;
		try ra.run() catch (e:Dynamic) {
			if (job.body) for (r in 19...29) scratch.isFpr[r] = 2;
			throw e;
		}
		if (job.body) for (r in 19...29) {
			scratch.isFpr[r] = 2;
			ra.usedRegs[r] = false;
		}
		if (times != null) t = lap(times, t);
		var obj = new Obj();
		var emit = Target.emitter(abi, obj);
		if (job.dump) lf.display = "js";
		emit.func(lf, ra.usedRegs, true);
		if (job.dump && obj.funcs.length > 0 && obj.funcs[obj.funcs.length - 1].lines != null) {
			var rows = obj.funcs[obj.funcs.length - 1].lines, out = [];
			var k = 0;
			while (k + 2 < rows.length) {
				out.push(rows[k] + ":" + obj.files[rows[k + 1]] + ":" + rows[k + 2]);
				k += 3;
			}
			job.map = out.join(",");
		}
		var text = obj.section(".text", Text, 16);
		if (times != null) lap(times, t);
		if (text.buf.len == 0) return;
		if (text.relocs.length == 0) {
			job.text = text.buf.b;
			job.len = text.buf.len;
			return;
		}
		// (x86-64's constants in .rodata, read RIP-relative: put after the code, their offsets made here)
		var ro:Null<hxmc.Obj.Section> = null;
		for (sec in obj.sections) if (sec.name == ".rodata") ro = sec;
		if (ro == null || ro.relocs.length > 0) return;
		var roAt = (text.buf.len + ro.align - 1) & -ro.align;
		var out = haxe.io.Bytes.alloc(roAt + ro.buf.len);
		out.blit(0, text.buf.b, 0, text.buf.len);
		out.blit(roAt, ro.buf.b, 0, ro.buf.len);
		for (r in text.relocs) {
			var at = r.sym.section == text ? 0 : r.sym.section == ro ? roAt : -1;
			if (at < 0 || (r.kind : Int) != (hxmc.Obj.RelKind.RPc32 : Int)) return;
			out.setInt32(r.offset, at + r.sym.offset + r.addend - r.offset);
		}
		job.text = out;
		job.len = out.length;
	}

	static function lap(times:Array<Float>, t:Float):Float {
		var now = JitTrace.now();
		times.push(now - t);
		return now;
	}

	// (a job JitTrace reports on: b's, its prepare's ms)
	static function traced(job:MirJob, b:Code, t0:Float, sync:Bool) {
		job.code = b;
		job.times = [JitTrace.now() - t0];
		job.queued = JitTrace.now();
		job.sync = sync;
		job.dump = JitTrace.wants(b);
	}

	// The lowered code made executable, on the main thread (MAP_JIT's write protection is per thread).
	static function install(job:MirJob):Null<MirCompiled> {
		var t = job.times != null ? JitTrace.now() : 0.0;
		var hex = job.dump && job.text != null ? job.text.sub(0, job.len).toHex() : null;
		var comp = made(job);
		if (comp != null && job.awaits != null) MirTier.awaitCallees(comp, job.awaits);
		if (job.times != null) {
			job.times.push(JitTrace.now() - t);
			JitTrace.mir(job.code, comp != null, job.sync, job.started - job.queued, job.times, comp == null ? 0 : comp.codeLen, job.before, job.after, hex, comp == null ? "" : '@${comp.entry.toI64()}', job.map);
		}
		return comp;
	}

	static function made(job:MirJob):Null<MirCompiled> {
		if (job.text == null) return null;
		var ptr = JitMem.emitRawBytes(job.text, job.len);
		job.text = null;
		if (ptr.isNull()) return null;
		var nums = job.nums, n = nums.length;
		var numBuf = n > 0 ? JitMem.allocOffHeap(n * 8) : Ptr.nil();
		if (!numBuf.isNull()) for (i in 0...n) Mem.setF64(numBuf, i * 8, nums[i]);
		compiledCount++;
		totalBytes += job.len;
		ensureCtx();
		var comp = new MirCompiled(ptr, numBuf, job.len, job.lc, job.slots, job.leaf);
		comp.body = job.body;
		comp.depth = job.depth;
		comp.osr = job.osr;
		comp.osrPcs = job.osrPcs;
		return comp;
	}

	// Compile on the main thread, waited for.
	// (an element read bails out of bounds too: it flips only when the array holds the other kind)
	static function flip(comp:MirCompiled, f:Frame, b:Code, pc:Int, sp:Int, after:Bool):Void {
		var op = b.code[pc];
		if (!after && b.mirUnboxAt != null && b.mirUnboxAt.indexOf(pc) >= 0) joinBoxes(comp, f, b, pc, sp);
		if (after) {
			// (a ref put in a local taken for a number: the local a ref the next time, as put_loc's own bail's)
			if (!(op == JsOp.put_loc || op == JsOp.put_loc_check || op == JsOp.put_loc_check_init || op == JsOp.set_loc)
				|| sp < 1 || Slots.tags[f.base + b.localCount + sp - 1]) {
				flipAfter(comp, b, pc);
				return;
			}
		}
		switch op {
			case JsOp.get_var_ref | JsOp.get_var_ref_check | JsOp.get_cell | JsOp.get_cell_check | JsOp.add | JsOp.call:
			// (an element write the inline one does not take (no number storage, past the end): Haxe's the next time)
			case JsOp.put_array_el:
			// (a branch's way the compile left out, taken: compiled the next time)
			case JsOp.if_false | JsOp.if_true | JsOp.cmp_jump | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump:
			case JsOp.get_field | JsOp.get_field2:
				numGone(f, b, pc, sp, op);
			case JsOp.get_loc_field | JsOp.get_this_field:
				if (numGone(f, b, pc, sp, op)) comp.flipped = true;
				return;
			// (a local taken for a number that is put a ref: one the next time)
			case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
				var s = b.code[pc + 1], flips = b.mirFlips ?? [];
				if (sp < 1 || Slots.tags[f.base + b.localCount + sp - 1] || flips.indexOf(LOCAL_REF - s) >= 0) return;
				b.mirFlips = flips.concat([LOCAL_REF - s]);
				comp.flipped = true;
				return;
			// (a put of a number a read before it took for a ref: -1 - pc, the read's value a number the next time)
			case JsOp.put_field:
				var flips = b.mirFlips ?? [];
				if (sp >= 1 && Slots.tags[f.base + b.localCount + sp - 1] && flips.indexOf(-1 - pc) < 0) b.mirFlips = flips.concat([-1 - pc]);
			// (a length read of what is no array, typed array or string (arguments, an object): read as a field the next time)
			case JsOp.get_length | JsOp.get_loc_length:
				var at = f.base + (op == JsOp.get_loc_length ? b.code[pc + 1] : b.localCount + sp - 1);
				var o:Dynamic = Slots.tags[at] ? null : f.S[at];
				if (o != null && !Std.isOfType(o, JsArray) && !Std.isOfType(o, helder.js.TypedArrays.JsTypedArray) && !helder.js.Kind.string(o)
					&& !Std.isOfType(o, helder.js.eval.StrRope)) learn(comp, b, ELEM_SLOW - pc);
				return;
			case JsOp.get_array_el | JsOp.get_loc_array_el | JsOp.get_array_el2:
				var at = f.base + (op == JsOp.get_loc_array_el ? b.code[pc + 1] : b.localCount + sp - 2);
				var arr:Dynamic = Slots.tags[at] ? null : f.S[at];
				if (!Std.isOfType(arr, JsArray) && !Std.isOfType(arr, helder.js.TypedArrays.JsTypedArray)) {
					if (op != JsOp.get_array_el2) learn(comp, b, ELEM_SLOW - pc);
					return;
				}
				// (read as a reference where the array holds unboxed numbers, or as a number where it holds references:
				// ELEM_NUM - pc or pc, the read of that kind the next time; both seen, through Haxe where it may be)
				var asRef = b.mirRefEls != null && b.mirRefEls.indexOf(pc) >= 0;
				var unboxed = Std.isOfType(arr, helder.js.TypedArrays.JsTypedArray) || (arr : JsArray).nums != null;
				if (asRef != unboxed) return;
				var want = asRef ? ELEM_NUM - pc : pc, other = asRef ? pc : ELEM_NUM - pc;
				if (flipped(b, other) && op != JsOp.get_array_el2) want = ELEM_SLOW - pc;
				learn(comp, b, want);
				return;
			case _:
				return;
		}
		learn(comp, b, pc);
	}

	// (a memory class's name in MirJob.map: frame the slots, field an object's, elem and hdr an array's, const never
	// written, callonly changed by calls)
	static function memName(m:Int):String {
		return if (m == Opt.MFrame || m >= Opt.MFrameAt && m < Opt.MScalar) "frame"
			else if (m == Opt.MField || m >= Opt.MFieldAt && m < Opt.MFieldAt + 8) "field"
			else switch m {
				case Opt.MElem: "elem";
				case Opt.MHdr: "hdr";
				case Opt.MConst: "const";
				case Opt.MCallOnly: "callonly";
				case Opt.MGlobal: "global";
				case Opt.MInit: "init";
				case Opt.MTls: "tls";
				case _: "other";
			}
	}

	// (a field read compiled for a number, as its site found the slot the first time it saw the shape, that holds no
	// number now: the site's record of it says so, a ref's read the next time; true when that changed it)
	static function numGone(f:Frame, b:Code, pc:Int, sp:Int, op:Int):Bool {
		var code = b.code, ci = op == JsOp.get_loc_field ? code[pc + 2] : code[pc + 1];
		var c:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		if (!Std.isOfType(c, Sites.Site)) return false;
		var o:Dynamic = switch op {
			case JsOp.get_loc_field: helder.js.eval.SlowOps.boxSlot(f, code[pc + 1]);
			case JsOp.get_this_field: f.self;
			case _: sp >= 1 && !Slots.tags[f.base + b.localCount + sp - 1] ? f.S[f.base + b.localCount + sp - 1] : null;
		}
		if (!Std.isOfType(o, JsObject)) return false;
		var obj:JsObject = o, changed = false;
		for (fd in (c : Sites.Site).found)
			if (fd.hasNum && fd.shape == obj.shape && fd.slot < obj.shape.size() && !helder.js.Kind.number(obj.getSlot(fd.slot))) {
				fd.hasNum = false;
				changed = true;
			}
		return changed;
	}

	// (a bail where the block ends, at the jump or the join it falls into, that unboxed what its joins take: those
	// a reference holds the next time, references, their numbers boxed)
	static function joinBoxes(comp:MirCompiled, f:Frame, b:Code, pc:Int, sp:Int):Void {
		var code = b.code, op = code[pc], next = pc + 1 + JsOp.SIZE[op];
		var to = switch op {
			case JsOp.goto_: [code[pc + 1]];
			case JsOp.if_false | JsOp.if_true: [code[pc + 1], next];
			case JsOp.cmp_jump: [code[pc + 3], next];
			case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: [code[pc + 5], next];
			case _: [pc];
		}
		var kept = switch op {
			case JsOp.if_false | JsOp.if_true: sp - 1;
			case JsOp.cmp_jump: sp - 2;
			case _: sp;
		}
		for (k in 0...kept) {
			var i = f.base + b.localCount + k;
			if (Slots.tags[i] || helder.js.Kind.number(f.S[i])) continue;
			for (t in to) learn(comp, b, JOIN_BOX - (t * 128 + k));
		}
	}

	// (a bail at pc learned: the other guess there the next time)
	static function learn(comp:Null<MirCompiled>, b:Code, pc:Int):Void {
		var flips = b.mirFlips;
		if (flips != null && flips.indexOf(pc) >= 0) return;
		b.mirFlips = flips == null ? [pc] : flips.concat([pc]);
		if (comp != null) comp.flipped = true;
	}

	// (a site that found a method on String.prototype itself, while its shape is not a dictionary's)
	static function stringMethod(b:Code, ci:Int):Bool {
		var c:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		if (!Std.isOfType(c, Sites.Site)) return false;
		var s:Sites.Site = c, p = Builtins.StringProto;
		return s.protoObj == p && s.protoHolder == p && !p.shape.dict && Std.isOfType(p.getSlot(s.protoSlot), JsFunction);
	}

	// (a field site that found the field on the object itself)
	static function ownSeen(b:Code, ci:Int):Bool {
		var c:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		return Std.isOfType(c, Sites.Site) && (c : Sites.Site).ownShape != Shapes.none;
	}

	// (a field site that saw more shapes than its code checks)
	static function manyShapes(b:Code, ci:Int):Bool {
		var c:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		if (!Std.isOfType(c, Sites.Site)) return false;
		var s:Sites.Site = c;
		return s.found.length >= 6 || s.polyEvictions > 0;
	}

	// (a field site no read has reached yet)
	static function unseen(b:Code, ci:Int):Bool {
		var c:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		// (its key, not yet a site: the interpreter makes it one the first time it runs)
		if (helder.js.Kind.string(c)) return true;
		if (!Std.isOfType(c, Sites.Site)) return false;
		var s:Sites.Site = c;
		return s.found.length == 0 && s.ownShape == Shapes.none;
	}

	// (an atomic bail's status: -(ATOMIC + its pc))
	public static inline var ATOMIC:I64 = (1 : I64) << 40;
	// (a late bail's: after the op before its pc)
	static inline var AFTER = 1 << 28;
	// (a mid-way bail where the young space was full: no guess that failed, not counted)
	static inline var YOUNG = 1 << 29;
	// (flip's mark of a local a put found a ref in: LOCAL_REF - its index, below any -1 - pc)
	static inline var LOCAL_REF = -(1 << 24);
	// (a value after an op that bailed both ways, a number where the compile took a ref and a ref where the next took a
	// number: AFTER_BOX - the pc after it, a reference with its numbers boxed the next time)
	static inline var AFTER_BOX = -(1 << 25);
	// (an element read that found no array or typed array, a key on an object: ELEM_SLOW - pc, through Haxe the next time)
	static inline var ELEM_SLOW = -(1 << 26);
	// (an element read that found unboxed numbers where it was compiled for a reference: ELEM_NUM - pc, for a number
	// the next time; pc itself the other way)
	static inline var ELEM_NUM = -(1 << 27);
	// (a join's stack slot k at pc that a bail found a reference that is no number going to, where the compile unboxed it:
	// JOIN_BOX - (pc * 128 + k), a reference its numbers are boxed into the next time)
	static inline var JOIN_BOX = -(1 << 28);
	// (a body call's `via` modes besides a stub's RT index: X0 the object in slot via[2]; stubMirStep's)
	static inline var BODY_OBJ = 0x100;
	static inline var BODY_STEP = 0x200;
	// (a leaf's bail where the young space has no room for what it makes: no speculation failed, so not one its
	// callers count toward dropping it)
	public static inline var YOUNG_FULL:I64 = -(((1 : I64) << 40) + ((1 : I64) << 30));

	// an atomic bail at a speculation flip can take: the next compile speculates the other way
	// (an atomic bail's pc, for the trace: -1 where it names none (an argument's, a value's after an op))
	static function atomicPc(b:Code, st:I64):Int {
		if (st > -ATOMIC) return -1;
		var pc = (-st - ATOMIC).toInt();
		// (one after an op: that op's pc)
		var past = b.code.length + 2 * b.argCount;
		if (pc >= past && pc < past + b.code.length) return pc - past;
		return pc < b.code.length ? pc : -1;
	}

	public static function noteBail(comp:Null<MirCompiled>, b:Code, st:I64, argsAt = -1):Void {
		if (st > -ATOMIC) return;
		var pc = (-st - ATOMIC).toInt();
		var past = b.code.length + 2 * b.argCount;
		// (an argument taken for a number passed a ref, argsAt the call's arguments' slot: every one passed a ref taken for
		// one at once, not one a compile)
		var len = b.code.length;
		if (argsAt >= 0 && pc >= len && pc < len + b.argCount)
			for (i in 0...b.argCount) if (!Slots.tags[argsAt + i] && !helder.js.Kind.number(Slots.refs[argsAt + i])) learn(comp, b, len + i);
		if (pc >= past && pc < past + b.code.length) {
			flipAfter(comp, b, pc - past);
			return;
		}
		// (a loop's entry that found a local of the other kind)
		if (pc >= past + b.code.length) {
			var i = pc - past - b.code.length;
			if (i < b.localCount) learn(comp, b, LOCAL_REF - i);
			return;
		}
		if (pc < 0 || pc >= past) return;
		// (a number passed for an argument already taken for a ref the other way: its flip as any, whose next compile
		// keeps it a ref and boxes a number passed)
		if (pc < len) switch b.code[pc] {
			case JsOp.get_var_ref | JsOp.get_var_ref_check | JsOp.get_cell | JsOp.get_cell_check | JsOp.add | JsOp.call:
			case JsOp.if_false | JsOp.if_true | JsOp.cmp_jump | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump:
			case JsOp.get_field | JsOp.get_field2 | JsOp.put_field:
			// (a length read before any effect: of what is no array or string, as flip's, read as a field the next time)
			case JsOp.get_length | JsOp.get_loc_length:
				pc = ELEM_SLOW - pc;
			// (a put's one bail: a local taken for a number put a ref, as flip's)
			case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
				pc = LOCAL_REF - b.code[pc + 1];
			case _:
				return;
		}
		learn(comp, b, pc);
	}

	// (a value the op before pc left of the other kind than the compile took it for: -1 - pc, the other kind the
	// next time; a put_field's value a number)
	static function flipAfter(comp:Null<MirCompiled>, b:Code, pc:Int):Void {
		var flips = b.mirFlips ?? [];
		if (flips.indexOf(-1 - pc) >= 0) {
			learn(comp, b, AFTER_BOX - pc);
			return;
		}
		b.mirFlips = flips.concat([-1 - pc]);
		if (comp != null) comp.flipped = true;
	}

	static inline function flipped(b:Code, pc:Int):Bool {
		return b.mirFlips != null && b.mirFlips.indexOf(pc) >= 0;
	}

	// a global name read inline where it is cached now: 1 a let, const or class, 2 the global object's data property;
	// 2 more where it holds a number (0: read through Haxe)
	static function globalRead(b:Code, ci:Int):Int {
		var gc:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
		if (!Std.isOfType(gc, helder.js.eval.Resolve.GlobalCache)) return 0;
		var g:helder.js.eval.Resolve.GlobalCache = gc;
		if (!Run.jitGlobalCached(g)) return 0;
		var r = g.lex;
		if (r != null) return r.isNum ? 3 : Lib.same(r.v, Run.UNINIT) ? 0 : 1;
		return Std.isOfType(Run.global().getSlot(g.slot), Float) ? 4 : 2;
	}

	// a global let's write inline: where it is made (cached now, past its declaration)
	static function globalWrite(b:Code, ci:Int):Bool {
		var k = globalRead(b, ci);
		return k & 1 == 1 && !(b.consts[ci] : helder.js.eval.Resolve.GlobalCache).lex.isConst;
	}

	public static function compile(b:Code, osr = -1):Null<MirCompiled> {
		JitStats.hook();
		var t0 = JitTrace.on() ? JitTrace.now() : 0.0;
		osrAt = osr;
		var job = prepare(b);
		osrAt = -1;
		if (job == null) {
			if (JitTrace.on()) JitTrace.reject(b, "mir", lastReject);
			return null;
		}
		if (JitTrace.on()) traced(job, b, t0, true);
		// (as the worker: a function its lowering fails on is rejected, not thrown at the script)
		try lower(job, cachedScratch) catch (e:Dynamic) {
			job.text = null;
			cachedScratch = new Scratch(Target.selector(job.abi));
		}
		return install(job);
	}

	// Whether hot functions compile on the worker; HELDER_MIR_ASYNC=0 waits for each as before.
	public static var async = Sys.getEnv('HELDER_MIR_ASYNC') != '0';
	// Whether a function that calls, without a loop, compiles as a body (MirCompiled.body); HELDER_MIR_BODY=0 rejects
	// it as before.
	public static var bodies = JitMem.isArm64() && Sys.getEnv('HELDER_MIR_BODY') != '0';

	// Jobs the worker finished (written by it alone) and those the main thread installed: read without
	// the lock, a late read only installs on a later poll.
	public static var finished(default, null) = 0;
	public static var installed(default, null) = 0;
	static var pending = 0;
	static var todo:Null<sys.thread.Deque<MirJob>> = null;
	static final done = new sys.thread.Deque<MirJob>();

	// b's MIR built here (it reads b's live feedback), lowered on the worker; `owner` comes back with it
	// from poll. False when b is rejected.
	public static function submit(b:Code, owner:Dynamic, osr = -1):Bool {
		JitStats.hook();
		var t0 = JitTrace.on() ? JitTrace.now() : 0.0;
		osrAt = osr;
		var job = prepare(b);
		osrAt = -1;
		if (job == null) {
			if (JitTrace.on()) JitTrace.reject(b, "mir", lastReject);
			return false;
		}
		if (JitTrace.on()) traced(job, b, t0, false);
		job.owner = owner;
		var q = todo;
		if (q == null) {
			q = todo = new sys.thread.Deque<MirJob>();
			sys.thread.Thread.create(() -> work(q, job.abi));
		}
		pending++;
		q.add(job);
		return true;
	}

	static function work(q:sys.thread.Deque<MirJob>, abi:Abi):Void {
		var scratch = new Scratch(Target.selector(abi));
		while (true) {
			var job = q.pop(true);
			try lower(job, scratch) catch (e:Dynamic) {
				job.text = null;
				scratch = new Scratch(Target.selector(abi));
			}
			// (counted before it is handed over: installed never passes finished)
			finished++;
			done.add(job);
		}
	}

	// The finished jobs installed: each owner with its code, null where lowering failed.
	public static function poll(f:(Dynamic, Null<MirCompiled>) -> Void):Void {
		var job = done.pop(false);
		while (job != null) {
			installed++;
			pending--;
			f(job.owner, install(job));
			job = done.pop(false);
		}
	}

	// Waits for every submitted job and installs it (tests).
	public static function flush(f:(Dynamic, Null<MirCompiled>) -> Void):Void {
		while (pending > 0) {
			var job = done.pop(true);
			installed++;
			pending--;
			f(job.owner, install(job));
		}
	}

	// (prepare's loop entry: the header pc its code enters at, -1 for pc 0)
	static var osrAt = -1;
	// (osrAt for code entered at any loop header with nothing on the stack)
	public static inline var OSR_ALL = 0x7fffffff;

	// Lower Def.Code + warm Site feedback to speculative SSA MIR, on the main thread.
	// (stkAt: what a try before found a join's operand stack slot to hold, by `pc * 128 + slot`: STK_REF a reference
	// (a ternary's result under an object being built or called), STK_NUM a number its references are unboxed into,
	// STK_BOX a reference its numbers are boxed into; none a number)
	static function prepare(b:Code, ?stkAt:Map<Int, Int>, body = false, tries = 0):Null<MirJob> {
		if (!enabled || !JitMem.isAvailable()) return null;
		var abi = hostAbi();
		if (abi == null) return null;
		if (!(JitMem.isArm64() ? SlotsJit.init() : JitRt.init()) || !ensureCtx()) return null;
		if (b.funcKind != FuncKind.NORMAL || b.isClassConstructor || b.isDerivedClassConstructor) return rej('${JitTrace.name(b)}:kind');
		var code = b.code;
		// (one that keeps its arguments: run with a Frame, which has them; not one whose arguments object is its parameters
		// (a sloppy function's mapped one), as the code keeps them in registers)
		if (b.needArgs && mappedArgs(b)) return rej('${JitTrace.name(b)}:mapped arguments');
		// (the joins bails found references that are no numbers going to: references)
		if (tries == 0 && b.mirFlips != null) for (x in b.mirFlips) if (x <= JOIN_BOX && x > JOIN_BOX - (1 << 27)) {
			if (stkAt == null) stkAt = new Map();
			stkAt.set(JOIN_BOX - x, STK_BOX);
		}
		// (where this compile unboxes a join's references: the jump, or the join a block falls into)
		// (what this try found the joins to need: for the next, and for the joins this one lowers after)
		var fixAt:Map<Int, Int> = null;
		var unboxAt:Null<Array<Int>> = null;
		function stkKind(pc:Int, k:Int):Int {
			var m = fixAt ?? stkAt;
			if (m == null) return 0;
			var c = m.get(pc * 128 + k);
			return c == null ? 0 : c;
		}
		function stkRef(pc:Int, k:Int):Bool {
			var c = stkKind(pc, k);
			return c == STK_REF || c == STK_BOX;
		}
		// (a function without a loop runs once a call: a body may be larger)
		var most = (bodies || MOST) && !helder.js.eval.SlowOps.codeHasLoop(b) ? MAX_BODY_LEN : MAX_LEN;
		if (code == null || code.length == 0 || code.length > (b.branchSeen != null && !JitMem.isArm64() ? 8 * most : most)) return rej('${JitTrace.name(b)}:len=${code == null ? 0 : code.length}');
		var lc = b.localCount, ms = b.maxStack;
		if (lc > 64 || ms > 80 || lc + ms > 128) return rej('${JitTrace.name(b)}:slots=$lc+$ms');

		var len = code.length;
		var refEls:Array<Int> = [];
		// (a leaf makes its object literals in the young space itself: each define_field's site, SlotsJit's, by its
		// pc, where its feedback names the shapes before and after and an inline slot)
		var allocs = !JitRt.youngTlsPtr.isNull() && b.consts != null;
		var defineAt = new Map<Int, Int>();
		// (a body's define_field without its own: SlotsJit's stub on its site)
		var defineSite = new Map<Int, Int>();
		if ((allocs || body) && b.consts != null) {
			var defines:Array<Int> = [], q = 0;
			while (q < len) {
				if (code[q] == JsOp.define_field) defines.push(q);
				q += 1 + JsOp.SIZE[code[q]];
			}
			// (SlotsJit's sites past the function's constants, in the order of its define_fields; where no slots code
			// runs (MirTier) the op's own, the interpreter's)
			var own = !JitMem.isArm64();
			var base = b.consts.length - defines.length;
			for (k in 0...defines.length) {
				var at = defines[k], key:Dynamic = b.consts[code[at + 1]];
				var si = own ? code[at + 1] : base + k;
				var raw:Dynamic = si >= 0 ? b.consts[si] : null;
				if (!Std.isOfType(raw, Sites.Site)) continue;
				var site:Sites.Site = raw;
				if (Std.isOfType(key, Sites.Site)) key = (key : Sites.Site).key;
				if (body) defineSite.set(at, si);
				if (!allocs || site.key != key || site.ownShape == Shapes.none || site.protoShape == Shapes.none || site.ownSlot >= JsObject.INLINE) continue;
				defineAt.set(at, si);
			}
		}
		// Pass 1: Verify supported ops, compute static spAt[pc], block headers, and slot types.
		var spAt = new Vector<Int>(len);
		for (i in 0...len) spAt[i] = -1;
		var isHeader = new Vector<Bool>(len);
		isHeader[0] = true;

		var locTy = new Vector<Int>(lc);
		// (an argument an earlier compile took for a number and was passed a ref: noteBail's flip at len + i)
		// (len + argCount + i: one it took for a ref and was passed a number)
		// (a local a put found a ref for where the compile took it for a number: LOCAL_REF - i, see flip)
		for (i in 0...lc) locTy[i] = flipped(b, LOCAL_REF - i) ? TY_REF : i >= b.argCount ? TY_UNK : flipped(b, len + i) ? TY_REF : flipped(b, len + b.argCount + i) ? TY_NUM : TY_UNK;
		var hasSideEffect = false;
		// (the first op that writes or may run code: in a function without a loop, a bail before it can start
		// over at pc 0)
		var firstEffect = len;
		var hasGcCall = false;
		// (the first op that calls out where a GC may run: what a :gc reject names)
		var gcOp = -1;
		// (calls through mir_call)
		var bridged = 0, bridgedJs = 0, steps = 0, loopCalls = 0, outCalls = 0;
		var awaits:Array<Code> = [];
		// (the deepest chain of leaves called directly from here: MirCompiled.depth)
		var callDepth = 0;

		// Feedback metadata for get_field / put_field / inline DOM getters
		var siteShapes = new Map<Int, Array<Int>>();
		var siteAdds = new Map<Int, Array<{k:Int, sid:Int, slot:Int}>>();
		var siteSlots = new Map<Int, Array<Int>>();
		var siteIsNum = new Map<Int, Bool>();
		var siteVer = new Map<Int, Int>();
		var siteInferred = new Map<Int, Bool>();
		// Inline DOM getter metadata per ci: {domKind, domOff, shapes, epoch}
		var siteDom = new Map<Int, {kind:Int, off:Int, shapes:Array<Int>, epoch:Int}>();

		// (a field site whose guards a body's code failed: the stub's or Haxe's, as the slots code reads it)
		var generic = new Map<Int, Bool>();
		// (x86-64: compiled again with the site's shapes as they are now, unless it has more than the code checks)
		if (b.mirFlips != null) for (fp in b.mirFlips) if (fp >= 0 && fp < len) switch code[fp] {
			case JsOp.get_field | JsOp.get_field2 | JsOp.put_field:
				if (body || JitMem.isArm64() || manyShapes(b, code[fp + 1])) generic.set(code[fp + 1], true);
			case _:
		}
		var dictOk = !body && !JitMem.isArm64();
		function analyzeSite(ci:Int, forPut:Bool):Bool {
			if (generic.exists(ci)) return false;
			if (forPut) {
				if (siteShapes.exists(ci)) return true;
			} else {
				if (siteShapes.exists(ci) || siteDom.exists(ci)) return true;
			}
			if (b.consts == null || ci < 0 || ci >= b.consts.length) return false;
			var c:Dynamic = b.consts[ci];
			if (!Std.isOfType(c, Sites.Site)) return false;
			var s:Sites.Site = cast c;
			var sids:Array<Int> = [];
			var sls:Array<Int> = [];
			var allNum = true;
			var domKind = 0, domOff = 0, domEpoch = Shapes.epoch;
			var domSids:Array<Int> = [];
			var fi = s.found.length;
			while (--fi >= 0) {
				var fd = s.found[fi];
				var okKind = forPut ? (fd.kind == Sites.Found.SET) : (fd.kind == Sites.Found.OWN || fd.kind == Sites.Found.SET);
				// (x86-64: a dictionary's too, which Sites recorded settled: one a site saw moves to another shape before a
				// slot it saw changes meaning, as the interpreter's own check of it has it)
				if (okKind && (!fd.shape.dict || dictOk)) {
					var sid = fd.shape.id;
					if (sids.length < 6 && sids.indexOf(sid) < 0) {
						sids.push(sid);
						sls.push(fd.slot);
						if (!fd.hasNum) allNum = false;
					}
				} else if (!forPut && fd.kind == Sites.Found.INHERITED_GETTER && !fd.shape.dict && fd.epoch == domEpoch && fd.holder != null) {
					var acc:Dynamic = fd.holder.getSlot(fd.slot);
					if (Std.isOfType(acc, Accessor)) {
						var g = (cast acc : Accessor).getter;
						if (g != null && g.domKind > 0) {
							if (domKind == 0) { domKind = g.domKind; domOff = g.domOff; }
							if (domKind == g.domKind && domOff == g.domOff && domSids.length < 4 && domSids.indexOf(fd.shape.id) < 0) {
								domSids.push(fd.shape.id);
							}
						}
					}
				}
			}
			if (!forPut && s.ownShape != Shapes.none && (!s.ownShape.dict || dictOk)) {
				var sid = s.ownShape.id;
				if (sids.length < 6 && sids.indexOf(sid) < 0) {
					sids.push(sid);
					sls.push(s.ownSlot);
					allNum = false;
				}
			}
			if (sids.length > 0) {
				siteShapes.set(ci, sids);
				siteSlots.set(ci, sls);
				siteIsNum.set(ci, allNum);
				return true;
			}
			// (a put that only ever added the property: each new property's found, by its index, its shape's id and
			// an inline slot)
			if (forPut && allocs) {
				var adds:Array<{k:Int, sid:Int, slot:Int}> = [];
				for (k in 0...s.found.length) {
					var fd = s.found[k];
					if (fd.kind != Sites.Found.ADD || fd.shape.dict || fd.next == null || fd.next.dict || fd.slot >= JsObject.INLINE) continue;
					// (one shape's for each prototype it was added to with: the next where the prototype is another)
					if (adds.length < 6) adds.push({k: k, sid: fd.shape.id, slot: fd.slot});
				}
				if (adds.length > 0) {
					siteAdds.set(ci, adds);
					return true;
				}
			}
			if (!forPut && domKind > 0 && domSids.length > 0) {
				siteDom.set(ci, {kind: domKind, off: domOff, shapes: domSids, epoch: domEpoch});
				return true;
			}
			return false;
		}

		// Prototype method cache for Op.get_field2: ci -> {shapeId, epoch}
		var siteProto = new Map<Int, Bool>();

		// (a method site that found its key on more than one prototype: the Found records it read it by, each its index
		// in site.found, its receiver's shape and its holder's slot, checked again as the code runs; one shape may have
		// one for each prototype)
		var sitePolyProto = new Map<Int, Array<{k:Int, sid:Int, slot:Int}>>();
		function analyzeProtoSite(ci:Int):Bool {
			if (generic.exists(ci)) return false;
			if (siteProto.exists(ci) || sitePolyProto.exists(ci)) return true;
			if (b.consts == null || ci < 0 || ci >= b.consts.length) return false;
			var c:Dynamic = b.consts[ci];
			if (!Std.isOfType(c, Sites.Site)) return false;
			var s:Sites.Site = cast c;
			if (!body && !JitMem.isArm64()) {
				var poly:Array<{k:Int, sid:Int, slot:Int}> = [], protos:Array<JsObject> = [], own = false;
				for (k in 0...s.found.length) {
					var fd = s.found[k];
					if (fd.kind != Sites.Found.PROTO) { own = true; continue; }
					if (fd.shape.dict || fd.epoch != Shapes.epoch || fd.holder == null || poly.length >= 6) continue;
					poly.push({k: k, sid: fd.shape.id, slot: fd.slot});
					if (protos.indexOf(fd.proto) < 0) protos.push(fd.proto);
				}
				if (!own && protos.length >= 2) {
					sitePolyProto.set(ci, poly);
					return true;
				}
			}
			if (s.protoShape != Shapes.none && !s.protoShape.dict && s.protoHolder != null && s.protoEpoch == Shapes.epoch) {
				siteProto.set(ci, true);
				return true;
			}
			return analyzeSite(ci, false);
		}
		// (reads off one variable, a site no run has reached among them: its key in the shape another of them found,
		// State.DATA ... State.CDATA_SECTION in parse5's switch, one shape check where GVN finds them alike)
		{
			var groups = new Map<String, Array<Int>>(), q = 0;
			while (q < len) {
				var op = code[q], at = q + 1 + JsOp.SIZE[op];
				var key = switch op {
					case JsOp.get_var_ref | JsOp.get_var_ref_check: 'r' + code[q + 1];
					case JsOp.get_loc | JsOp.get_loc_check: 'l' + code[q + 1];
					case JsOp.push_this: 't';
					case _: null;
				}
				inline function put(k:String, ci:Int) {
					if (!groups.exists(k)) groups.set(k, []);
					groups.get(k).push(ci);
				}
				// (not one whose bail taught it: its own feedback by then)
				if (key != null && at < len && code[at] == JsOp.get_field && !flipped(b, at)) put(key, code[at + 1]);
				if (op == JsOp.get_loc_field && !flipped(b, q)) put('l' + code[q + 1], code[q + 2]);
				if (op == JsOp.get_this_field && !flipped(b, q)) put('t', code[q + 1]);
				q = at;
			}
			inline function siteAt(ci:Int):Null<Sites.Site> {
				var c:Dynamic = b.consts != null && ci >= 0 && ci < b.consts.length ? b.consts[ci] : null;
				return Std.isOfType(c, Sites.Site) ? c : null;
			}
			for (cis in groups) {
				var shape:Null<Shape> = null, num = false;
				for (ci in cis) {
					var st = siteAt(ci);
					if (st != null && st.ownShape != Shapes.none && st.found.length <= 1) {
						shape = st.ownShape;
						// (x86-64: of the kind the read it is taken from found, an enum's numbers numbers)
						num = !body && !JitMem.isArm64() && st.found.length == 1 && st.found[0].shape == shape && st.found[0].hasNum;
					}
				}
				if (shape == null) continue;
				// (a dictionary's, an enum's of many members: its slots as they are, checked by its version, all of the reads)
				for (ci in cis) {
					var st = siteAt(ci);
					if (st == null || generic.exists(ci) || siteShapes.exists(ci) || st.key == null) continue;
					if (!shape.dict && (st.found.length > 0 || st.ownShape != Shapes.none)) continue;
					var sl = shape.slotOf(st.key);
					if (sl < 0 || shape.attrs[sl] & Attr.ACCESSOR != 0) continue;
					siteShapes.set(ci, [shape.id]);
					siteSlots.set(ci, [sl]);
					siteIsNum.set(ci, num);
					if (shape.dict) siteVer.set(ci, shape.version);
					siteInferred.set(ci, true);
				}
			}
		}
		// (a branch's way the interpreter never took, outside loops (whose exits a compile in their first run has not
		// seen yet), forward: not compiled, a bail there, which teaches it (flip), its next compile having it: 1 its
		// jump, 2 the way on past it)
		var inAnyLoop = new Vector<Bool>(len);
		{
			var cover = new Vector<Int>(len + 1);
			for (i in 0...len + 1) cover[i] = 0;
			var q = 0;
			while (q < len) {
				var op = code[q];
				var t = switch op {
					case JsOp.goto_ | JsOp.if_false | JsOp.if_true: code[q + 1];
					case JsOp.cmp_jump: code[q + 3];
					case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: code[q + 5];
					case _: len;
				}
				if (t <= q && t >= 0) {
					cover[t]++;
					cover[q + 1]--;
				}
				q += 1 + JsOp.SIZE[op];
			}
			var c = 0;
			for (i in 0...len) {
				c += cover[i];
				inAnyLoop[i] = c > 0;
			}
		}
		var seenWays = !body && !JitMem.isArm64() && b.branchSeen != null && b.branchSeen.length == len ? b.branchSeen : null;
		var coldAt = new Map<Int, Int>();
		function coldWay(p:Int, t:Int):Int {
			if (seenWays == null || inAnyLoop[p] || t <= p || flipped(b, p)) return 0;
			var s = seenWays.get(p);
			var w = s == 1 ? 2 : s == 2 ? 1 : 0;
			if (w != 0) coldAt.set(p, w);
			return w;
		}
		var wl = [0];
		spAt[0] = 0;

		function setLocTy(s:Int, ty:Int):Bool {
			if (s < 0 || s >= lc) return false;
			if (locTy[s] == TY_UNK) { locTy[s] = ty; return true; }
			if (locTy[s] != ty) rej('${JitTrace.name(b)}:loc_ty ' + s);
			return locTy[s] == ty;
		}

		function enq(t:Int, sp:Int):Bool {
			if (t < 0 || t >= len || sp < 0 || sp > ms) return false;
			if (spAt[t] < 0) {
				spAt[t] = sp;
				wl.push(t);
			} else if (spAt[t] != sp) return false;
			return true;
		}

		// (a for-in loop's key, put in a local where the loop's body starts: a string, a reference; an element access
		// by it an object's, by key, through Haxe)
		var keyEls = new Map<Int, Bool>();
		{
			var q = 0;
			while (q < len) {
				var qn = q + 1 + JsOp.SIZE[code[q]];
				if (code[q] == JsOp.for_in_next && qn < len && (code[qn] == JsOp.if_false || code[qn] == JsOp.if_true)) {
					var t = code[qn] == JsOp.if_false ? code[qn + 1] : qn + 1 + JsOp.SIZE[code[qn]];
					if (t >= 0 && t < len && (code[t] == JsOp.put_loc || code[t] == JsOp.put_loc_check)) setLocTy(code[t + 1], TY_REF);
				}
				q = qn;
			}
		}
		while (wl.length > 0) {
			var p = wl.pop();
			var sp = spAt[p];
			var op = code[p];
			var next = p + 1 + JsOp.SIZE[op];
			switch op {
				case JsOp.set_loc_uninitialized | JsOp.nop:
					if (!enq(next, sp)) return null;
				case JsOp.push_num | JsOp.push_const | JsOp.push_true | JsOp.push_false | JsOp.undefined | JsOp.null_ | JsOp.push_this | JsOp.get_var:
					if (op == JsOp.get_var) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp + 1)) return null;
				case JsOp.get_loc | JsOp.get_loc_check | JsOp.get_var_ref | JsOp.get_var_ref_check:
					if (!enq(next, sp + 1)) return null;
				case JsOp.get_cell | JsOp.get_cell_check:
					if (!setLocTy(code[p + 1], TY_REF)) return null;
					if (!enq(next, sp + 1)) return null;
				case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init:
					if (sp < 1) return null;
					if (!enq(next, sp - 1)) return null;
				case JsOp.put_cell | JsOp.put_cell_check | JsOp.put_cell_check_init:
					if (sp < 1 || !setLocTy(code[p + 1], TY_REF)) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - 1)) return null;
				case JsOp.set_cell:
					if (sp < 1 || !setLocTy(code[p + 1], TY_REF)) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.new_cell | JsOp.new_cell_uninit | JsOp.close_loc:
					if (code[p + 1] < b.argCount || !setLocTy(code[p + 1], TY_REF)) return rej('${JitTrace.name(b)}:cell_arg');
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.put_var_ref | JsOp.put_var_ref_check:
					if (sp < 1) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - 1)) return null;
				case JsOp.set_loc:
					if (sp < 1) return null;
					if (!enq(next, sp)) return null;
				case JsOp.set_var_ref:
					if (sp < 1) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.inc_var_ref:
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.drop | JsOp.nip:
					if (sp < (op == JsOp.nip ? 2 : 1)) return null;
					if (!enq(next, sp - 1)) return null;
				case JsOp.to_object:
					if (sp < 1 || !enq(next, sp)) return null;
				case JsOp.dup | JsOp.dup1 | JsOp.insert2:
					if (sp < (op == JsOp.dup ? 1 : 2)) return null;
					if (!enq(next, sp + 1)) return null;
				case JsOp.insert3:
					if (sp < 3 || !enq(next, sp + 1)) return null;
				case JsOp.dup2:
					if (sp < 2) return null;
					if (!enq(next, sp + 2)) return null;
				case JsOp.swap | JsOp.perm3 | JsOp.rot3l | JsOp.rot3r:
					if (sp < (op == JsOp.swap ? 2 : 3)) return null;
					if (!enq(next, sp)) return null;
				case JsOp.add | JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr
					| JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq | JsOp.strict_neq:
					if (sp < 2) return null;
					if (!enq(next, sp - 1)) return null;
				case JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec | JsOp.post_inc | JsOp.post_dec | JsOp.not | JsOp.lnot | JsOp.is_undefined_or_null | JsOp.is_undefined | JsOp.is_null:
					if (sp < 1) return null;
					if (!enq(next, op == JsOp.post_inc || op == JsOp.post_dec ? sp + 1 : sp)) return null;
				case JsOp.inc_loc | JsOp.dec_loc:
					if (!setLocTy(code[p + 1], TY_NUM)) return null;
					if (!enq(next, sp)) return null;
				case JsOp.add_loc_loc:
					if (!setLocTy(code[p + 1], TY_NUM) || !setLocTy(code[p + 2], TY_NUM)) return null;
					if (!enq(next, sp)) return null;
				case JsOp.get_loc_add_num | JsOp.get_loc_sub_num:
					if (!setLocTy(code[p + 1], TY_NUM)) return null;
					if (!enq(next, sp + 1)) return null;
				case JsOp.get_field:
					if (sp < 1) return null;
					if (!analyzeSite(code[p + 1], false)) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.get_field2:
					if (sp < 1) return null;
					if (!analyzeProtoSite(code[p + 1])) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp + 1)) return null;
				case JsOp.call:
					var n = code[p + 1];
					if (sp < n + 1) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - n)) return null;
				case JsOp.call_method | JsOp.call_constructor:
					var n = code[p + 1];
					if (sp < n + 2) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - n - 1)) return null;
				case JsOp.array_from:
					var n = code[p + 1];
					if (sp < n) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - n + 1)) return null;
				case JsOp.get_array_el2:
					if (sp < 2) return null;
					if (!enq(next, sp)) return null;
				case JsOp.get_loc_field:
					if (!setLocTy(code[p + 1], TY_REF)) return null;
					if (!analyzeSite(code[p + 2], false)) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp + 1)) return null;
				case JsOp.get_this_field:
					if (!analyzeSite(code[p + 1], false)) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp + 1)) return null;
				case JsOp.put_field:
					if (sp < 2) return null;
					analyzeSite(code[p + 1], true);
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - 2)) return null;
				case JsOp.get_length:
					if (sp < 1) return null;
					if (flipped(b, ELEM_SLOW - p)) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp)) return null;
				case JsOp.get_loc_length:
					if (!setLocTy(code[p + 1], TY_REF)) return null;
					if (flipped(b, ELEM_SLOW - p)) { hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp + 1)) return null;
				case JsOp.get_array_el:
					if (sp < 2) return null;
					if (!enq(next, sp - 1)) return null;
				case JsOp.get_loc_array_el:
					if (code[p + 2] < lc && locTy[code[p + 2]] == TY_REF) keyEls.set(p, true)
					else if (!setLocTy(code[p + 2], TY_NUM)) return null;
					if (!setLocTy(code[p + 1], TY_REF)) return null;
					if (!enq(next, sp + 1)) return null;
				case JsOp.put_array_el:
					if (sp < 3) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - 3)) return null;
				case JsOp.put_array_el_loc_num:
					if (sp < 1 || !setLocTy(code[p + 1], TY_REF)) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					if (!enq(next, sp - 1)) return null;
				case JsOp.goto_:
					var t = code[p + 1];
					isHeader[t] = true;
					if (!enq(t, sp)) return null;
				case JsOp.if_false | JsOp.if_true:
					if (sp < 1) return null;
					var t = code[p + 1], cw = coldWay(p, t);
					if (cw != 1) isHeader[t] = true;
					if (next < len && cw != 2) isHeader[next] = true;
					if (cw != 1 && !enq(t, sp - 1) || cw != 2 && !enq(next, sp - 1)) return null;
				case JsOp.cmp_jump:
					if (sp < 2) return null;
					var t = code[p + 3], cw = coldWay(p, t);
					if (cw != 1) isHeader[t] = true;
					if (next < len && cw != 2) isHeader[next] = true;
					if (cw != 1 && !enq(t, sp - 2) || cw != 2 && !enq(next, sp - 2)) return null;
				case JsOp.cmp_loc_num_jump:
					if (!setLocTy(code[p + 1], TY_NUM)) return null;
					var t = code[p + 5], cw = coldWay(p, t);
					if (cw != 1) isHeader[t] = true;
					if (next < len && cw != 2) isHeader[next] = true;
					if (cw != 1 && !enq(t, sp) || cw != 2 && !enq(next, sp)) return null;
				case JsOp.cmp_loc_loc_jump:
					if (!setLocTy(code[p + 1], TY_NUM) || !setLocTy(code[p + 2], TY_NUM)) return null;
					var t = code[p + 5];
					isHeader[t] = true;
					if (next < len) isHeader[next] = true;
					if (!enq(t, sp) || !enq(next, sp)) return null;
				case JsOp.object if (allocs):
					if (!enq(next, sp + 1)) return null;
				case JsOp.define_field if (defineAt.exists(p)):
					if (sp < 2 || !enq(next, sp - 1)) return null;
				// (the arguments as an object or an array: made through Haxe from the Frame's)
				case JsOp.special_object if (code[p + 1] == Special.ARGUMENTS || code[p + 1] == Special.GIVEN_ARGUMENTS):
					if (!enq(next, sp + 1)) return null;
				case JsOp.rest:
					if (!enq(next, sp + 1)) return null;
				case JsOp.fclosure | JsOp.object | JsOp.define_field | JsOp.put_var | JsOp.put_var_init | JsOp.to_string | JsOp.set_name | JsOp.copy_data_properties
					| JsOp.for_of_start | JsOp.for_of_next | JsOp.iterator_close | JsOp.typeof_ | JsOp.for_in_start | JsOp.for_in_next | JsOp.in_:
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
					var eff = helder.js.eval.SlowOps.stackEffect(code, p, op);
					if (!enq(next, sp + eff)) return null;
				case JsOp.return_:
					if (sp < 1) return null;
				case JsOp.return_undef:
				// (thrown through Haxe: an effect, nothing after it in its block)
				case JsOp.throw_:
					if (sp < 1) return null;
					{ hasSideEffect = true; if (p < firstEffect) firstEffect = p; }
				case _:
					return rej('${JitTrace.name(b)}:op$op');
			}
		}

		// (without a loop only a leaf's MIR runs, entered by compiled callers: the rest would never run)
		var loop = helder.js.eval.SlowOps.codeHasLoop(b);
		var lateBail = false;
		// (a branch's cold side left out: what a bail must keep is what the whole function goes on to read)
		var live = Liveness.of(code, len, lc, coldAt.keys().hasNext() ? Liveness.reachAll(code, len) : spAt, b);
		var osr = osrAt;
		if (osr == OSR_ALL ? !loop : osr >= 0 && (!loop || osr >= len || spAt[osr] != 0 || !isHeader[osr]))
			return rej('${JitTrace.name(b)}:osr@$osr');
		// (OSR_ALL's entries: the targets of jumps back with nothing on the stack)
		var osrPcs:Array<Int> = [];
		// (the ops in the deepest loops: between jumps back and their targets, inside the most of them; a loop
		// around them runs once for many of their turns, as a setup loop before them does)
		var depth = new Vector<Int>(len);
		for (i in 0...len) depth[i] = 0;
		for (q in 0...len) {
			if (spAt[q] < 0) continue;
			var t = switch code[q] {
				case JsOp.goto_ | JsOp.if_false | JsOp.if_true: code[q + 1];
				case JsOp.cmp_jump: code[q + 3];
				case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: code[q + 5];
				case _: len;
			}
			for (i in t...q + 1) depth[i]++;
			if (osr == OSR_ALL && t <= q && spAt[t] == 0 && isHeader[t] && osrPcs.indexOf(t) < 0) osrPcs.push(t);
		}
		if (osr == OSR_ALL && osrPcs.length == 0) return rej('${JitTrace.name(b)}:osr');
		// (as many words as are compiled: what the branches never took left out, up to eight times as many in all)
		if (code.length > most) {
			var words = 0;
			for (p in 0...len) if (spAt[p] >= 0) words += 1 + JsOp.SIZE[code[p]];
			if (words > most) return rej('${JitTrace.name(b)}:len=${words}');
		}
		var deepest = 0;
		for (d in depth) if (d > deepest) deepest = d;
		var inLoop = new Vector<Bool>(len);
		for (i in 0...len) inLoop[i] = deepest > 0 && depth[i] == deepest;

		// (an op whose value is never a number)
		function notNumber(op:Int):Bool
			return switch op {
				case JsOp.strict_eq | JsOp.strict_neq | JsOp.eq | JsOp.neq | JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.lnot
					| JsOp.push_true | JsOp.push_false | JsOp.null_ | JsOp.undefined | JsOp.object | JsOp.fclosure | JsOp.array_from
					| JsOp.push_this: true;
				case _: false;
			}
		// (the op that pushed the value at stack position pos as op p sees it, in p's block: -1 when unknown)
		var order = [for (p in 0...len) if (spAt[p] >= 0) p];
		var orderAt = new Vector<Int>(len);
		for (j in 0...order.length) orderAt[order[j]] = j;
		function producer(p:Int, pos:Int):Int {
			var k = orderAt[p];
			while (!isHeader[order[k]] && --k >= 0) {
				var q = order[k], op = code[q];
				var pops = switch op {
					case JsOp.push_num | JsOp.push_const | JsOp.push_true | JsOp.push_false | JsOp.undefined | JsOp.null_
						| JsOp.push_this | JsOp.get_var | JsOp.get_loc | JsOp.get_loc_check | JsOp.get_var_ref
						| JsOp.get_var_ref_check | JsOp.get_cell | JsOp.get_cell_check | JsOp.get_loc_add_num
						| JsOp.get_loc_sub_num | JsOp.get_loc_length | JsOp.get_loc_field | JsOp.get_this_field
						| JsOp.get_loc_array_el | JsOp.fclosure | JsOp.object | JsOp.dup:
						0;
					case JsOp.array_from: code[q + 1];
					case JsOp.define_field: 2;
					case JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec | JsOp.not | JsOp.lnot | JsOp.get_field
						| JsOp.get_field2 | JsOp.get_length:
						1;
					case JsOp.add | JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl
						| JsOp.sar | JsOp.shr | JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq
						| JsOp.strict_neq | JsOp.get_array_el | JsOp.get_array_el2:
						2;
					case JsOp.call: code[q + 1] + 1;
					case JsOp.call_method | JsOp.call_constructor: code[q + 1] + 2;
					case _: -1;
				}
				if (pops < 0) return -1;
				if (spAt[q] - pops <= pos) return q;
			}
			return -1;
		}
		// (whether each block op p ends in (fall: the block falls into p) takes stack position pos to its truth alone, first
		// thing: an if_false, if_true, lnot or drop of it, or a dup of it an if_false or if_true tests, whose ways do the same)
		function testedOnly(p:Int, pos:Int, fall:Bool, depth = 0):Bool {
			var op = code[p];
			var to = fall ? [p] : switch op {
				case JsOp.goto_: [helder.js.eval.SlowOps.jumpTarget(code, p)];
				case JsOp.if_false | JsOp.if_true | JsOp.cmp_jump | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump:
					[helder.js.eval.SlowOps.jumpTarget(code, p), p + 1 + JsOp.SIZE[op]];
				case _: [];
			}
			if (to.length == 0) return false;
			for (t in to) {
				if (t < 0 || t >= len || spAt[t] - 1 != pos) return false;
				switch code[t] {
					case JsOp.if_false | JsOp.if_true | JsOp.lnot | JsOp.drop:
					case JsOp.dup if (depth < 4 && t + 1 < len && (code[t + 1] == JsOp.if_false || code[t + 1] == JsOp.if_true)):
						if (!testedOnly(t + 1, pos, false, depth + 1)) return false;
					case _: return false;
				}
			}
			return true;
		}
		function fromLoc(p:Int, pos:Int):Int {
			var q = producer(p, pos);
			return q >= 0 && (code[q] == JsOp.get_loc || code[q] == JsOp.get_loc_check) ? code[q + 1] : -1;
		}
		// (a local read only as the object of an element or field access, `out[i] = s`: a ref, where the peek at
		// the op after its get_loc sees only the index)
		for (p in order) {
			var sp = spAt[p];
			var pos = switch code[p] {
				case JsOp.put_array_el: sp - 3;
				case JsOp.get_array_el | JsOp.get_array_el2 | JsOp.put_field: sp - 2;
				case JsOp.get_field | JsOp.get_field2 | JsOp.get_length | JsOp.to_object: sp - 1;
				case _: -1;
			}
			var s = pos >= 0 ? fromLoc(p, pos) : -1;
			if (s >= 0) setLocTy(s, TY_REF);
		}
		// (a local written once, with `new Uint32Array(...)`: its element accesses check that kind alone, not
		// dispatch on every kind, and read its elements as integers; a hint from the code, so still checked)
		var taKindOf = new Vector<Int>(lc);
		for (i in 0...lc) taKindOf[i] = i < b.argCount ? -1 : 0;
		for (p in order) {
			var op = code[p];
			switch op {
				case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
					var s = code[p + 1];
					if (s >= lc || taKindOf[s] != 0) { if (s < lc) taKindOf[s] = -1; continue; }
					var q = producer(p, spAt[p] - 1), kind = -1;
					if (q >= 0 && code[q] == JsOp.call_constructor) {
						var c = producer(q, spAt[q] - code[q + 1] - 2);
						if (c >= 0 && code[c] == JsOp.get_var) {
							var gc:Dynamic = b.consts[code[c + 1]];
							kind = switch Std.isOfType(gc, helder.js.eval.Resolve.GlobalCache) ? (gc : helder.js.eval.Resolve.GlobalCache).name : '' {
								case 'Uint32Array': TypedArrays.UINT32;
								case 'Int32Array': TypedArrays.INT32;
								case 'Float64Array': TypedArrays.FLOAT64;
								case 'Uint8Array': TypedArrays.UINT8;
								case _: -1;
							}
						}
					}
					taKindOf[s] = kind;
				case JsOp.inc_loc | JsOp.dec_loc | JsOp.new_cell | JsOp.new_cell_uninit | JsOp.close_loc | JsOp.put_cell
					| JsOp.put_cell_check | JsOp.put_cell_check_init | JsOp.set_cell:
					if (code[p + 1] < lc) taKindOf[code[p + 1]] = -1;
				case JsOp.add_loc_loc:
					taKindOf[code[p + 1]] = -1;
				case _:
			}
		}
		function kindAt(s:Int):Int
			return s >= 0 && s < lc && taKindOf[s] > 0 ? taKindOf[s] : 0;

		// (a value that came to a join as the other kind than its compile read it, an op's result there (-1 - pc): the join
		// a reference, its numbers boxed)
		if (tries == 0 && b.mirFlips != null) for (x in b.mirFlips) if (x < 0 && x > LOCAL_REF) {
			var pc = -1 - x;
			if (pc >= len || !isHeader[pc] || spAt[pc] < 1) continue;
			if (stkAt == null) stkAt = new Map();
			if (!stkAt.exists(pc * 128 + spAt[pc] - 1)) stkAt.set(pc * 128 + spAt[pc] - 1, STK_BOX);
		}

		// Per-block forward type inference for locals (a stack slot reset at each join)
		var curStk = new Vector<Int>(ms + 4);
		var changed = true;
		var rounds = 0;
		while (changed && rounds++ < 6) {
			changed = false;
			for (i in 0...curStk.length) curStk[i] = TY_UNK;
			var p = 0;
			while (p < len) {
				if (spAt[p] < 0) { p++; continue; }
				// (a join's slot a try before found a reference in: one, as a local it is put in, isCommonValidRange's ||)
				if (isHeader[p]) for (i in 0...curStk.length) curStk[i] = stkRef(p, i) ? TY_REF : TY_UNK;
				var op = code[p];
				var sp = spAt[p];
				var next = p + 1 + JsOp.SIZE[op];
				switch op {
					case JsOp.get_loc | JsOp.get_loc_check:
						var s = code[p + 1];
						curStk[sp] = locTy[s];
						// Peek consumer if locTy[s] is still unknown
						if (locTy[s] == TY_UNK && next < len) {
							switch code[next] {
								// (before a call only its callee where it takes no arguments, else its last argument)
								case JsOp.get_field | JsOp.get_field2 | JsOp.get_length:
									locTy[s] = TY_REF; curStk[sp] = TY_REF; changed = true;
								case JsOp.call if (code[next + 1] == 0):
									locTy[s] = TY_REF; curStk[sp] = TY_REF; changed = true;
								case JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr | JsOp.neg | JsOp.inc | JsOp.dec | JsOp.post_inc | JsOp.post_dec | JsOp.not | JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.cmp_jump:
									locTy[s] = TY_NUM; curStk[sp] = TY_NUM; changed = true;
								case _:
							}
						}
					case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
						var s = code[p + 1];
						if (curStk[sp - 1] != TY_UNK && locTy[s] == TY_UNK) { locTy[s] = curStk[sp - 1]; changed = true; }
					case JsOp.push_num | JsOp.get_loc_add_num | JsOp.get_loc_sub_num | JsOp.get_loc_length:
						curStk[sp] = TY_NUM;
					case JsOp.get_loc_array_el:
						curStk[sp] = (next < len && (code[next] == JsOp.get_field || code[next] == JsOp.get_field2 || code[next] == JsOp.put_field || code[next] == JsOp.get_length || code[next] == JsOp.get_array_el || code[next] == JsOp.put_array_el)) ? TY_REF : TY_UNK;
					case JsOp.get_var_ref | JsOp.get_var_ref_check | JsOp.get_cell | JsOp.get_cell_check:
						curStk[sp] = TY_UNK;
					case JsOp.get_var:
						curStk[sp] = globalRead(b, code[p + 1]) > 2 ? TY_UNK : TY_REF;
					case JsOp.push_this | JsOp.push_const | JsOp.push_true | JsOp.push_false | JsOp.undefined | JsOp.null_ | JsOp.object | JsOp.fclosure
						| JsOp.special_object | JsOp.rest:
						curStk[sp] = TY_REF;
					case JsOp.to_string | JsOp.lnot | JsOp.is_undefined_or_null | JsOp.is_undefined | JsOp.is_null | JsOp.typeof_ | JsOp.for_in_start:
						curStk[sp - 1] = TY_REF;
					case JsOp.in_:
						curStk[sp - 2] = TY_REF;
					case JsOp.for_in_next:
						curStk[sp] = TY_REF;
						curStk[sp + 1] = TY_REF;
					case JsOp.define_field:
						curStk[sp - 2] = TY_REF;
					case JsOp.array_from:
						curStk[sp - code[p + 1]] = TY_REF;
					case JsOp.get_field2:
						curStk[sp] = TY_REF;
					case JsOp.get_array_el2:
						curStk[sp - 1] = TY_REF;
					case JsOp.call | JsOp.call_method | JsOp.call_constructor:
						var n = code[p + 1];
						var retSp = op == JsOp.call ? sp - n - 1 : sp - n - 2;
						// Propagate ref-param hints from monomorphic callee bytecode (e.g. measure(n) reads n.x -> n is TY_REF!)
						if ((op == JsOp.call || op == JsOp.call_method) && b.callTargets != null && n > 0) {
							var callee = b.callTargets.get(p);
							if (callee != null && callee != Code.POLY_CALLEE && callee.code != null && callee.argCount == n) {
								var cc = callee.code;
								var cp = 0;
								while (cp < cc.length) {
									var cop = cc[cp];
									if ((cop == JsOp.get_loc_field || cop == JsOp.get_loc_length || cop == JsOp.get_loc_array_el) && cc[cp + 1] < n) {
										var ai = cc[cp + 1];
										// Check if caller pushed a local into arg slot ai
										var argSp = sp - n + ai;
										if (curStk[argSp] == TY_UNK) { curStk[argSp] = TY_REF; }
										// Also find if preceding get_loc loaded this arg
										var scanP = p;
										var backSp = sp;
										// Simple scan for direct `get_loc s` in caller before call
										var k = 0;
										while (k < p) {
											var kop = code[k];
											var knext = k + 1 + JsOp.SIZE[kop];
											if ((kop == JsOp.get_loc || kop == JsOp.get_loc_check) && spAt[k] == argSp && knext <= p) {
												var ls = code[k + 1];
												if (locTy[ls] == TY_UNK) { locTy[ls] = TY_REF; changed = true; }
											}
											k = knext;
										}
									}
									cp += 1 + JsOp.SIZE[cop];
								}
							}
						}
						curStk[retSp] = op == JsOp.call_constructor ? TY_REF : TY_UNK;
					case JsOp.get_field:
						var ci = code[p + 1];
						var dom = siteDom.get(ci);
						curStk[sp - 1] = dom != null ? (dom.kind == JitRt.DOM_INT ? TY_NUM : TY_REF) : (siteIsNum.get(ci) == true ? TY_NUM : TY_REF);
					case JsOp.get_loc_field | JsOp.get_this_field:
						var ci = op == JsOp.get_loc_field ? code[p + 2] : code[p + 1];
						var dom = siteDom.get(ci);
						curStk[sp] = dom != null ? (dom.kind == JitRt.DOM_INT ? TY_NUM : TY_REF) : (siteIsNum.get(ci) == true ? TY_NUM : TY_REF);
					case JsOp.get_length:
						curStk[sp - 1] = TY_NUM;
					case JsOp.get_array_el:
						curStk[sp - 2] = (next < len && (code[next] == JsOp.get_field || code[next] == JsOp.get_field2 || code[next] == JsOp.put_field || code[next] == JsOp.get_length || code[next] == JsOp.get_array_el || code[next] == JsOp.put_array_el)) ? TY_REF : TY_UNK;
					case JsOp.add:
						curStk[sp - 2] = (curStk[sp - 2] == TY_REF || curStk[sp - 1] == TY_REF) ? TY_REF : TY_NUM;
					case JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr:
						curStk[sp - 2] = TY_NUM;
					case JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq | JsOp.strict_neq:
						curStk[sp - 2] = TY_REF;
					case JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec | JsOp.not:
						curStk[sp - 1] = TY_NUM;
					case JsOp.post_inc | JsOp.post_dec:
						curStk[sp - 1] = TY_NUM;
						curStk[sp] = TY_NUM;
					case JsOp.dup:
						curStk[sp] = curStk[sp - 1];
					case JsOp.swap:
						var t = curStk[sp - 2]; curStk[sp - 2] = curStk[sp - 1]; curStk[sp - 1] = t;
					case JsOp.to_object:
						curStk[sp - 1] = TY_REF;
					case JsOp.nip:
						curStk[sp - 2] = curStk[sp - 1];
					// (a b -> a a b)
					case JsOp.dup1:
						curStk[sp] = curStk[sp - 1]; curStk[sp - 1] = curStk[sp - 2];
					// (a b -> b a b)
					case JsOp.insert2:
						var a = curStk[sp - 2], bv = curStk[sp - 1];
						curStk[sp - 2] = bv; curStk[sp - 1] = a; curStk[sp] = bv;
					// (o k a -> a o k a)
					case JsOp.insert3:
						var o = curStk[sp - 3], k = curStk[sp - 2], a = curStk[sp - 1];
						curStk[sp - 3] = a; curStk[sp - 2] = o; curStk[sp - 1] = k; curStk[sp] = a;
					case JsOp.dup2:
						curStk[sp] = curStk[sp - 2]; curStk[sp + 1] = curStk[sp - 1];
					case JsOp.perm3:
						var t = curStk[sp - 3]; curStk[sp - 3] = curStk[sp - 2]; curStk[sp - 2] = t;
					case JsOp.rot3l:
						var a = curStk[sp - 3]; curStk[sp - 3] = curStk[sp - 2]; curStk[sp - 2] = curStk[sp - 1]; curStk[sp - 1] = a;
					case JsOp.rot3r:
						var c = curStk[sp - 1]; curStk[sp - 1] = curStk[sp - 2]; curStk[sp - 2] = curStk[sp - 3]; curStk[sp - 3] = c;
					case _:
				}
				p = next;
			}
		}
		for (i in 0...lc) if (locTy[i] == TY_UNK) locTy[i] = TY_NUM;
		function wantRefArrayEl(nextPc:Int, spAfter:Int):Bool {
			if (nextPc >= len) return false;
			switch code[nextPc] {
				case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
					return locTy[code[nextPc + 1]] == TY_REF;
				case JsOp.get_field | JsOp.get_field2 | JsOp.put_field | JsOp.get_length | JsOp.get_array_el | JsOp.put_array_el | JsOp.call | JsOp.call_method:
					return true;
				case _:
					// Check if this element is used as the callee of a subsequent JsOp.call (e.g. subs[i](value)!), or the
					// object a later field or element op reads or writes (bodies[0].vx = -px / m)
					var scan = nextPc;
					var steps = 0, at = spAfter - 1;
					while (scan < len && steps++ < 10) {
						var sop = code[scan];
						var ssp = spAt[scan];
						if (ssp < spAfter) break;
						if ((sop == JsOp.call || sop == JsOp.call_method || sop == JsOp.call_constructor) && ssp - code[scan + 1] - 1 == at) return true;
						if ((sop == JsOp.get_field || sop == JsOp.get_field2 || sop == JsOp.get_length) && ssp - 1 == at) return true;
						if ((sop == JsOp.put_field || sop == JsOp.get_array_el || sop == JsOp.get_array_el2) && ssp - 2 == at) return true;
						if (sop == JsOp.put_array_el && ssp - 3 == at) return true;
						if (sop == JsOp.goto_ || sop == JsOp.if_false || sop == JsOp.if_true || sop == JsOp.cmp_jump || sop == JsOp.return_ || sop == JsOp.return_undef) break;
						scan += 1 + JsOp.SIZE[sop];
					}
					return false;
			}
		}
		inline function wantRefNext(nextPc:Int, spAfter:Int, curIsRefVec:Vector<Bool>):Bool {
			if (nextPc >= len) return true;
			// (a join: as its slot is, a ref or a number, whichever way comes to it)
			if (isHeader[nextPc] && spAfter >= 1) return stkRef(nextPc, spAfter - 1);
			return switch code[nextPc] {
				case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init | JsOp.set_loc:
					locTy[code[nextPc + 1]] == TY_REF;
				case JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr
					| JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.cmp_jump | JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec | JsOp.post_inc | JsOp.post_dec | JsOp.not:
					false;
				case JsOp.add:
					spAfter >= 2 && curIsRefVec[lc + spAfter - 2];
				// (as the other side is: a number against a number, state === SUSPENDED, compares as numbers)
				case JsOp.strict_eq | JsOp.strict_neq | JsOp.eq | JsOp.neq:
					spAfter < 2 || curIsRefVec[lc + spAfter - 2];
				case JsOp.return_:
					false;
				// (a ternary's arm into a join that holds a number: a call's result there read as one)
				case JsOp.goto_ if (spAfter >= 1):
					stkRef(code[nextPc + 1], spAfter - 1);
				case _:
					true;
			};
		}

		// (an op's result as a reference, as what comes next takes it, the other where a bail found it the other: a join's
		// as the join holds it, which such a bail made a reference)
		function wantRefAfter(nextPc:Int, spAfter:Int, curIsRefVec:Vector<Bool>):Bool
			return nextPc < len && isHeader[nextPc] && spAfter >= 1 ? stkRef(nextPc, spAfter - 1)
				: flipped(b, AFTER_BOX - nextPc) || wantRefNext(nextPc, spAfter, curIsRefVec) != flipped(b, -1 - nextPc);

		// (--print-code: each instruction's source position its bytecode op and pc, MirJob.map)
		var posMap = JitTrace.wants(b), curPos = posMap ? hxmc.Mir.SrcPos.id("entry", 0) : 0, curOp = "entry", curPc = 0;
		function memPos(mem:Int):Int return hxmc.Mir.SrcPos.id(curOp + "@" + memName(mem), curPc);
		// (a stretch of an op's code that is one thing, as a number's box or a bail's flush: "op#what" in the map, until
		// tagOff puts back what tagOn returned)
		function tagOn(what:String):Null<String> {
			if (!posMap) return null;
			var was = curOp, cut = was.indexOf("#");
			curOp = (cut < 0 ? was : was.substr(0, cut)) + "#" + what;
			curPos = hxmc.Mir.SrcPos.id(curOp, curPc);
			return was;
		}
		function tagOff(was:Null<String>):Void {
			if (!posMap) return;
			curOp = was;
			curPos = hxmc.Mir.SrcPos.id(curOp, curPc);
		}

		// Build MFunc: fn(refs:I64, nums:I64, tags:I64, numConsts:I64, ctx:I64) -> I64
		var mf = new MFunc("js_mir_" + compiledCount);
		// (OSR_ALL's sixth: the loop header it enters at)
		// (a body's sixth to eighth: its meta entry, the shared roots and type flags, which BodyIsel reads from X23, X26
		// and X25 as it reads its first four from X19..X22)
		mf.params = Vector.fromArrayCopy(body ? [MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64] : osr == OSR_ALL ? [MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64] : [MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64]);
		mf.ret = MTy.I64;
		var entry = mf.newBlock();
		mf.entry = entry;

		function emit(blk:MBlock, op:Op, ty:MTy):MIns {
			var ins = new MIns(op, ty);
			ins.pos = curPos;
			ins.id = mf.vals.length;
			ins.block = blk;
			mf.vals.push(ins);
			blk.ins.push(ins);
			return ins;
		}
		function i32Const(blk:MBlock, v:Int):Int {
			var ins = emit(blk, Const, I32);
			ins.imm = v;
			return ins.id;
		}
		function i64Const(blk:MBlock, v:Int):Int {
			var ins = emit(blk, Const, I64);
			ins.imm = v;
			ins.imm2 = v < 0 ? -1 : 0;
			return ins.id;
		}
		function i64Const2(blk:MBlock, lo:Int, hi:Int):Int {
			var ins = emit(blk, Const, I64);
			ins.imm = lo;
			ins.imm2 = hi;
			return ins.id;
		}
		function f64Const(blk:MBlock, v:Float):Int {
			var ins = emit(blk, ConstF, F64);
			ins.f = v;
			return ins.id;
		}
		function bin(blk:MBlock, op:Op, ty:MTy, a:Int, b:Int):Int {
			var ins = emit(blk, op, ty);
			ins.a = a;
			ins.b = b;
			return ins.id;
		}
		function un(blk:MBlock, op:Op, ty:MTy, a:Int):Int {
			var ins = emit(blk, op, ty);
			ins.a = a;
			return ins.id;
		}
		function cmp(blk:MBlock, cond:Cond, a:Int, b:Int):Int {
			var ins = emit(blk, Cmp, I32);
			ins.imm = cond;
			ins.a = a;
			ins.b = b;
			return ins.id;
		}
		function load(blk:MBlock, ty:MTy, base:Int, disp:Int, size:Int, mem:Int, signed = false, idx = -1, scale = 0):Int {
			var ins = emit(blk, Load, ty);
			ins.a = base;
			ins.b = idx;
			ins.imm = disp;
			ins.imm2 = scale;
			ins.size = size;
			ins.signed = signed;
			ins.mem = mem;
			if (posMap) ins.pos = memPos(mem);
			return ins.id;
		}
		function store(blk:MBlock, base:Int, val:Int, disp:Int, size:Int, mem:Int, idx = -1, scale = 0):Void {
			var ins = emit(blk, Store, Void);
			ins.a = base;
			ins.b = idx;
			ins.c = val;
			ins.imm = disp;
			ins.imm2 = scale;
			ins.size = size;
			ins.mem = mem;
			if (posMap) ins.pos = memPos(mem);
		}
		function addEdge(from:MBlock, to:MBlock):Void {
			from.succs.push(to);
			to.preds.push(from);
		}
		function jmp(from:MBlock, to:MBlock):Void {
			var ins = emit(from, Jmp, Void);
			ins.targets = Vector.fromArrayCopy([to]);
			addEdge(from, to);
		}
		function br(from:MBlock, cond:Int, tBlk:MBlock, fBlk:MBlock):Void {
			var ins = emit(from, Br, Void);
			ins.a = cond;
			ins.targets = Vector.fromArrayCopy([tBlk, fBlk]);
			addEdge(from, tBlk);
			addEdge(from, fBlk);
		}
		function select(blk:MBlock, ty:MTy, cond:Int, tVal:Int, fVal:Int):Int {
			var ins = emit(blk, Select, ty);
			ins.a = cond;
			ins.b = tVal;
			ins.c = fVal;
			return ins.id;
		}
		function ret(blk:MBlock, val:Int):Void {
			var ins = emit(blk, Ret, Void);
			ins.a = val;
		}

		// Parameters
		var pRefs = emit(entry, Param, I64); pRefs.imm = 0;
		var pNums = emit(entry, Param, I64); pNums.imm = 1;
		var pTags = emit(entry, Param, I64); pTags.imm = 2;
		var pNConsts = emit(entry, Param, I64); pNConsts.imm = 3;
		var pCtx = emit(entry, Param, I64); pCtx.imm = 4;
		var pMeta = -1, pRoots = -1;
		if (body) {
			var pm = emit(entry, Param, I64);
			pm.imm = 5;
			pMeta = pm.id;
			var pr = emit(entry, Param, I64);
			pr.imm = 6;
			pRoots = pr.id;
		}
		// A context field: a body's own from its meta entry (consts, closure refs, self, which a GC moves as it moves
		// them), Object.prototype and {}'s shape from the shared roots (X26), its flushes straight to its slots
		function ctxLoad(blk:MBlock, field:Int):Int {
			// (run mode's flushes straight to its frame's slots where MirJit runs alone: slotRefs)
			if (!body && field == CTX_BAIL_REFS && slotRefs) return pRefs.id;
			if (!body) return load(blk, I64, pCtx.id, field, 8, field == CTX_BAIL_REFS ? Opt.MConst : Opt.MCallOnly);
			return switch field {
				case CTX_SELF: load(blk, I64, pMeta, 24, 8, Opt.MCallOnly);
				case CTX_CC_REFS: load(blk, I64, pMeta, 16, 8, Opt.MCallOnly);
				case CTX_CONSTS: load(blk, I64, pMeta, 8, 8, Opt.MCallOnly);
				case CTX_OBJECT_PROTO: load(blk, I64, pRoots, 80, 8, Opt.MCallOnly);
				case CTX_SHAPE_OBJECT: load(blk, I64, pRoots, 88, 8, Opt.MCallOnly);
				case CTX_STRING_PROTO: load(blk, I64, pRoots, 48, 8, Opt.MCallOnly);
				case CTX_BAIL_REFS: pRefs.id;
				case _: load(blk, I64, pCtx.id, field, 8, Opt.MCallOnly);
			}
		}

		// (a body's call out: straight to the SlotsJit stub via[0] names, X0..X4 = via[1..5]; BODY_OBJ: X0 the
		// object in slot via[2]; BODY_STEP: stubMirStep, mir_slots_step's X1..X4; the stub throws past it, so it
		// always goes on)
		function bodyCall(call:MIns, blk:MBlock, via:Array<Int>, obj = -1):Void {
			var mode = via[0];
			var idx = mode & BODY_STEP != 0 ? JitRt.RT_STUB_MIR_STEP : mode & 0xff;
			var at:I64 = Mem.getPtr(JitRt.rtTable, idx * 8).toI64();
			call.a = i64Const2(blk, at.toInt(), (at >>> 32).toInt());
			call.ty = Void;
			var args = [];
			var tys = [];
			for (k in 1...6) {
				if (k == 1 && mode & BODY_OBJ != 0) {
					args.push(obj);
					tys.push(MTy.I64);
				} else {
					args.push(i32Const(blk, k < via.length ? via[k] : 0));
					tys.push(MTy.I32);
				}
			}
			call.args = Vector.fromArrayCopy(args);
			call.argTys = Vector.fromArrayCopy(tys);
		}

		var pSelf = ctxLoad(entry, CTX_SELF);
		var pTypeFlags = if (body) {
			var pt = emit(entry, Param, I64);
			pt.imm = 7;
			pt.id;
		} else load(entry, I64, pCtx.id, CTX_TYPE_FLAGS, 8, Opt.MConst);

		// Shared @cold entry bailout block (returns -1 -> clean atomic fallback to SlotsJit at pc=0)
		var entryBailBlk = mf.newBlock();
		entryBailBlk.cold = true;
		ret(entryBailBlk, i64Const(entryBailBlk, -1));
		// (a bail before any effect at a pc a speculation made: -(ATOMIC + pc), its pc for the next compile's flip)
		var atomicBails = new Map<Int, MBlock>();
		// (after: the op before pc left a value of the other kind, its key past the arguments')
		function atomicBail(pc:Int, after = false):MBlock {
			if (pc < 0 || pc >= len) return entryBailBlk;
			var key = after ? len + 2 * b.argCount + pc : pc;
			var known = atomicBails.get(key);
			if (known != null) return known;
			var tg = tagOn("bail");
			var bb = mf.newBlock();
			bb.cold = true;
			var v:I64 = -(ATOMIC + (key : I64));
			ret(bb, i64Const2(bb, v.toInt(), (v >>> 32).toInt()));
			atomicBails.set(key, bb);
			tagOff(tg);
			return bb;
		}
		var youngFull:Null<MBlock> = null;
		function youngFullBail():MBlock {
			if (youngFull != null) return youngFull;
			var tg = tagOn("bail");
			youngFull = mf.newBlock();
			youngFull.cold = true;
			ret(youngFull, i64Const2(youngFull, YOUNG_FULL.toInt(), (YOUNG_FULL >>> 32).toInt()));
			tagOff(tg);
			return youngFull;
		}

		// Create MIR blocks for each JS bytecode basic block header
		var pcToBlk = new Map<Int, MBlock>();
		var headerPcs:Array<Int> = [];
		for (p in 0...len) {
			if (spAt[p] >= 0 && isHeader[p]) {
				pcToBlk.set(p, mf.newBlock());
				headerPcs.push(p);
			}
		}

		// (a local's variable its slot's; an operand stack slot's two, lc + i its references and lc + ms + i its numbers,
		// each join taking the one stkAt says)
		var numVars = lc + 2 * ms;
		var varTy = new Vector<MTy>(numVars);
		for (i in 0...lc) varTy[i] = locTy[i] == TY_REF ? MTy.I64 : MTy.F64;
		for (i in 0...ms) {
			varTy[lc + i] = MTy.I64;
			varTy[lc + ms + i] = MTy.F64;
		}
		inline function vv(s:Int, isRef:Bool):Int
			return s < lc || isRef ? s : s + ms;
		// (a reject that may come of a join's slot taken for the wrong kind: again with what this try found so far)
		function refused(reason:String):Null<MirJob>
			return fixAt != null && tries < 12 ? prepare(b, fixAt, body, tries + 1) : rej(reason);
		function fix(pc:Int, k:Int, kind:Int):Void {
			if (fixAt == null) fixAt = stkAt == null ? new Map() : stkAt.copy();
			var key = pc * 128 + k, was = fixAt.get(key);
			if (was == null || was < kind) fixAt.set(key, kind);
		}

		// (a number as a reference from blk on: -128 to 1023 the small ints' box (-0 not one), else a box of its own in
		// the young space, `full` where it has no room)
		function boxF64(blk:MBlock, valV:Int, full:MBlock):{blk:MBlock, val:Int} {
			var tg = tagOn("box");
			var exactI = mf.newBlock(), checkZ = mf.newBlock(), notNegZero = mf.newBlock(), inRange = mf.newBlock();
			var boxBlk = mf.newBlock(), boxed = mf.newBlock(), join = mf.newBlock();
			var vi = un(blk, F2I, I32, valV);
			br(blk, cmp(blk, FEq, valV, un(blk, I2F, F64, vi)), exactI, boxBlk);
			br(exactI, cmp(exactI, CNe, vi, i32Const(exactI, 0)), notNegZero, checkZ);
			br(checkZ, cmp(checkZ, CEq, un(checkZ, FToBits, I64, valV), i64Const(checkZ, 0)), notNegZero, boxBlk);
			var shifted = bin(notNegZero, Add, I32, vi, i32Const(notNegZero, 128));
			br(notNegZero, cmp(notNegZero, CULt, shifted, i32Const(notNegZero, 1152)), inRange, boxBlk);
			var smBase = load(inRange, I64, pCtx.id, CTX_SMALL_INTS, 8, Opt.MConst);
			var smRef = bin(inRange, Add, I64, smBase, bin(inRange, Add, I64, bin(inRange, Shl, I64, un(inRange, ZExt, I64, shifted), i64Const(inRange, 4)), i64Const(inRange, 8)));
			jmp(inRange, join);
			var yTls = load(boxBlk, I64, pCtx.id, CTX_YOUNG_TLS, 8, Opt.MConst);
			var yCur = load(boxBlk, I64, yTls, 0, 8, Opt.MFrame);
			var yNxt = bin(boxBlk, Add, I64, yCur, i64Const(boxBlk, 16));
			br(boxBlk, cmp(boxBlk, CULe, yNxt, load(boxBlk, I64, yTls, 8, 8, Opt.MFrame)), boxed, full);
			store(boxed, yTls, yNxt, 0, 8, Opt.MFrame);
			store(boxed, yCur, i64Const(boxed, (1 << 16) | Types.T_BOXFLOAT), 0, 8, Opt.MFrame);
			var fltRef = bin(boxed, Add, I64, yCur, i64Const(boxed, 8));
			store(boxed, fltRef, valV, 0, 8, Opt.MFrame);
			jmp(boxed, join);
			var phi = emit(join, Phi, I64);
			phi.args = Vector.fromArrayCopy([smRef, fltRef]);
			tagOff(tg);
			return {blk: join, val: phi.id};
		}

		// Entry block: the arguments or a loop header's live locals with type guards, the remaining locals zero
		// (a loop's entry (osr): the locals live at its header read from the frame, each of the kind the compile took it
		// for, else the interpreter goes on; the rest as at pc 0)
		var argc = osr < 0 ? b.argCount : 0;
		var cZeroI32 = i32Const(entry, 0);
		var zeroF = f64Const(entry, 0.0);
		var zeroP = i64Const(entry, 0);
		// Track cross-block variable reads for SsaReader
		var blkEnds = new Map<Int, Vector<Int>>();
		var blkReads:Array<{blk:MBlock, v:Int, placeholder:MIns}> = [];
		// (the values push_const loaded a flat string constant as: strConstSame's)
		var constStrs = new Map<Int, String>();
		// (typeof's answers: one of Seed.TYPEOF, told by its address)
		var typeofVals = new Map<Int, Bool>();
		// (from cur on: the locals live at loop header at, or the arguments where at is -1; then to its block)
		function enter(cur:MBlock, at:Int):Void {
			var entryVals = new Vector<Int>(numVars);
			for (i in 0...numVars) entryVals[i] = -1;
			// (local i as a ref from cur to ok: a number boxed, as the code would have it)
			function refOrBoxed(tag:Int, i:Int, ok:MBlock):Int {
				var numBlk = mf.newBlock(), refBlk = mf.newBlock();
				br(cur, cmp(cur, CEq, tag, cZeroI32), refBlk, numBlk);
				var r = load(refBlk, I64, pRefs.id, i * 8, 8, Opt.MConst);
				jmp(refBlk, ok);
				var bx = boxF64(numBlk, load(numBlk, F64, pNums.id, i * 8, 8, Opt.MConst), entryBailBlk);
				jmp(bx.blk, ok);
				var phi = emit(ok, Phi, I64);
				phi.args = Vector.fromArrayCopy([r, bx.val]);
				cur = ok;
				return phi.id;
			}
			// (local i of the kind the compile took it for from cur to ok, else status key: noteBail's flip of it)
			function guarded(tag:Int, i:Int, ok:MBlock, key:Int):Int {
				var isRef = locTy[i] == TY_REF;
				var bail = mf.newBlock();
				bail.cold = true;
				var v:I64 = -(ATOMIC + (key : I64));
				ret(bail, i64Const2(bail, v.toInt(), (v >>> 32).toInt()));
				br(cur, cmp(cur, isRef ? CEq : CNe, tag, cZeroI32), ok, bail);
				cur = ok;
				return isRef ? load(cur, I64, pRefs.id, i * 8, 8, Opt.MConst) : load(cur, F64, pNums.id, i * 8, 8, Opt.MConst);
			}
			// (at a loop: a ref where the compile took a number its own status past the after bails', whose flip the next
			// compile takes the local for a ref)
			if (at >= 0) for (i in 0...lc) {
				if (live != null && !live.live(at, i)) continue;
				var tag = load(cur, I32, pTags.id, i, 1, Opt.MConst);
				entryVals[i] = locTy[i] == TY_REF ? refOrBoxed(tag, i, mf.newBlock()) : guarded(tag, i, mf.newBlock(), 2 * len + 2 * b.argCount + i);
			}
			// (an argument of the other kind: its own status, whose flip the next compile takes it for that kind; a ref
			// one that was passed numbers too, a flip each way, a number boxed)
			else for (i in 0...argc) {
				var tag = load(cur, I32, pTags.id, i, 1, Opt.MConst);
				var isRef = locTy[i] == TY_REF;
				entryVals[i] = isRef && flipped(b, len + argc + i) ? refOrBoxed(tag, i, mf.newBlock()) : guarded(tag, i, mf.newBlock(), isRef ? len + argc + i : len + i);
			}
			for (i in 0...lc) if (entryVals[i] < 0) entryVals[i] = locTy[i] == TY_REF ? zeroP : zeroF;
			for (i in 0...ms) {
				entryVals[lc + i] = zeroP;
				entryVals[lc + ms + i] = zeroF;
			}
			jmp(cur, pcToBlk.get(at < 0 ? 0 : at));
			blkEnds.set(cur.id, entryVals);
		}
		if (osr != OSR_ALL) enter(entry, osr);
		else {
			// (the header the interpreter is at, run's sixth argument)
			var pPc = emit(entry, Param, I64);
			pPc.imm = 5;
			var cur = entry;
			for (at in osrPcs) {
				var yes = mf.newBlock(), no = mf.newBlock();
				br(cur, cmp(cur, CEq, pPc.id, i64Const(cur, at)), yes, no);
				enter(yes, at);
				cur = no;
			}
			jmp(cur, entryBailBlk);
		}

		// Pass 2: Lower each JS basic block
		for (hi in 0...headerPcs.length) {
			var startPc = headerPcs[hi];
			var startBlk = pcToBlk.get(startPc);
			var curB = startBlk;
			var curVals = new Vector<Int>(numVars);
			for (i in 0...numVars) curVals[i] = -1;
			var curIsRef = new Vector<Bool>(numVars);
			for (i in 0...lc) curIsRef[i] = locTy[i] == TY_REF;
			for (i in 0...ms) curIsRef[lc + i] = stkRef(startPc, i);
			// (a stack value converted for a join that takes the other kind: that one, -1 none)
			// (a slot the frame holds as it is, where compiled code writes references in it (slotRefs): written since a call
			// or a step flushed all, or loaded from it then; a bail leaves it)
			var clean = new Vector<Bool>(lc + ms);
			for (i in 0...lc + ms) clean[i] = false;
			var altVals = new Vector<Int>(lc + ms);
			for (i in 0...lc + ms) altVals[i] = -1;
			// (the joins the block ends going to)
			var succPcs:Array<Int> = [];
			var slotKey = new Vector<Null<String>>(numVars);
			// Optional cached I32 SSA value for intra-block bitwise chaining (eliminates I2F->F2I round-trips; Opt DCE drops dead I2F!)
			var curI32 = new Vector<Int>(numVars);
			for (i in 0...numVars) curI32[i] = -1;

			function readVar(v:Int):Int {
				if (curVals[v] >= 0) return curVals[v];
				var x = vv(v, curIsRef[v]);
				var ph = emit(curB, Copy, varTy[x]);
				blkReads.push({blk: startBlk, v: x, placeholder: ph});
				curVals[v] = ph.id;
				return ph.id;
			}
			inline function writeVar(v:Int, id:Int, isRef:Bool):Void {
				curVals[v] = id;
				curIsRef[v] = isRef;
				clean[v] = false;
				if (v >= lc) altVals[v] = -1;
				slotKey[v] = null;
				curI32[v] = -1;
			}

			// Create a @cold bailout block at `(pc, sp)`:
			// - If `!hasSideEffect`: returns shared `entryBailBlk` (zero flushes, atomic rollback!).
			// - If `hasSideEffect`: flushes all live locals 0..lc-1 & stack 0..sp-1 to Slots.nums/tags + off-heap bailRefs,
			//   records ref bitmask in ctx, and returns `-(0x40000000 | (pc << 8) | sp)` for Run.jitResume(f)!
			// base[off] = val, a ref field of obj, with hxmc's write barrier (MemLower.setPtr's): hxmc_barrier_slow,
			// which never collects, where val is young, obj old and the field held no young pointer
			function setRef(blk:MBlock, obj:Int, base:Int, off:Int, val:Int, cls:Int):MBlock {
				var tg = tagOn("wb");
				var prev = load(blk, I64, base, off, 8, cls);
				store(blk, base, val, off, 8, cls);
				var ys = load(blk, I64, load(blk, I64, pCtx.id, CTX_YOUNG_START_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly);
				var ysz = bin(blk, Sub, I64, load(blk, I64, load(blk, I64, pCtx.id, CTX_YOUNG_END_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly), ys);
				var done = mf.newBlock(), chkObj = mf.newBlock(), chkPrev = mf.newBlock(), call = mf.newBlock();
				chkPrev.cold = true;
				call.cold = true;
				br(blk, cmp(blk, CULt, bin(blk, Sub, I64, val, ys), ysz), chkObj, done);
				br(chkObj, cmp(chkObj, CULt, bin(chkObj, Sub, I64, obj, ys), ysz), done, chkPrev);
				br(chkPrev, cmp(chkPrev, CULt, bin(chkPrev, Sub, I64, prev, ys), ysz), done, call);
				var fn = load(call, I64, pCtx.id, CTX_BARRIER, 8, Opt.MConst);
				var slot = bin(call, Add, I64, base, i64Const(call, off));
				var c = emit(call, Call, Void);
				c.a = fn;
				c.args = Vector.fromArrayCopy([obj, slot, val, prev]);
				c.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I64, MTy.I64]);
				jmp(call, done);
				tagOff(tg);
				return done;
			}

			// (a fused === or !== with a ref operand)
			// (=== of two references, from curB on: 1 where they are the same, else 0. An object, null, undefined or a
			// boolean on either side: the same reference; two flat strings: the same units (mir_str_eq, which neither
			// allocates nor throws); else (a boxed number, a rope) a bail)
			// (=== of a and c, a flat string constant, from curB to eq or ne: the same string; else null, any other kind
			// but a rope, or a string of another length not; a rope a bail; else as mir_str_eq has it)
			function strConstSame(a:Int, c:Int, eq:MBlock, ne:MBlock, bail:MBlock):Void {
				var notPtr = mf.newBlock(), notNull = mf.newBlock(), flat = mf.newBlock(), notFlat = mf.newBlock(), units = mf.newBlock();
				br(curB, cmp(curB, CEq, a, c), eq, notPtr);
				br(notPtr, cmp(notPtr, CEq, a, i64Const(notPtr, 0)), ne, notNull);
				var ti = load(notNull, I32, a, -8, 2, Opt.MConst);
				var tf = load(notNull, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(notNull, ZExt, I64, ti), 1);
				br(notNull, cmp(notNull, CNe, bin(notNull, And, I32, tf, i32Const(notNull, JitRt.TF_STR)), i32Const(notNull, 0)), flat, notFlat);
				br(notFlat, cmp(notFlat, CEq, ti, i32Const(notFlat, JitRt.tStrRope)), bail, ne);
				br(flat, cmp(flat, CEq, load(flat, I32, a, 0, 4, Opt.MConst), load(flat, I32, c, 0, 4, Opt.MConst)), units, ne);
				var eqAt:I64 = strEqAddr().toI64();
				var call = emit(units, Call, I32);
				call.a = i64Const2(units, eqAt.toInt(), (eqAt >>> 32).toInt());
				call.args = Vector.fromArrayCopy([a, c]);
				call.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64]);
				br(units, cmp(units, CNe, call.id, i32Const(units, 0)), eq, ne);
			}

			function refSame(a:Int, bv:Int, bail:MBlock):Int {
				var uPtr = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
				var bFalse = load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
				var bTrue = load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
				function special(blk:MBlock, v:Int):Int
					return bin(blk, Or, I32, bin(blk, Or, I32, cmp(blk, CEq, v, i64Const(blk, 0)), cmp(blk, CEq, v, uPtr)),
						bin(blk, Or, I32, cmp(blk, CEq, v, bFalse), cmp(blk, CEq, v, bTrue)));
				function flags(blk:MBlock, v:Int):Int
					return load(blk, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(blk, ZExt, I64, load(blk, I32, v, -8, 2, Opt.MConst)), 1);
				var join = mf.newBlock(), same = mf.newBlock(), notSame = mf.newBlock(), loadA = mf.newBlock(), strA = mf.newBlock();
				var loadB = mf.newBlock(), strB = mf.newBlock(), strs = mf.newBlock();
				br(curB, cmp(curB, CNe, special(curB, a), i32Const(curB, 0)), same, loadA);
				var tfA = flags(loadA, a);
				br(loadA, cmp(loadA, CNe, bin(loadA, And, I32, tfA, i32Const(loadA, JitRt.TF_JSOBJ)), i32Const(loadA, 0)), same, strA);
				// (else a boxed number or a rope: against null, undefined or a boolean not the same; a boxed number against
				// another its value, against a string or an object not the same; else a bail)
				var otherA = mf.newBlock(), fltA = mf.newBlock(), fltB = mf.newBlock(), fltAB = mf.newBlock(), fltObj = mf.newBlock(), ropeA = mf.newBlock();
				br(strA, cmp(strA, CNe, bin(strA, And, I32, tfA, i32Const(strA, JitRt.TF_STR)), i32Const(strA, 0)), loadB, otherA);
				br(otherA, cmp(otherA, CEq, load(otherA, I32, a, -8, 2, Opt.MConst), i32Const(otherA, Types.T_BOXFLOAT)), fltA, ropeA);
				br(ropeA, cmp(ropeA, CNe, special(ropeA, bv), i32Const(ropeA, 0)), notSame, bail);
				br(fltA, cmp(fltA, CNe, special(fltA, bv), i32Const(fltA, 0)), notSame, fltB);
				br(fltB, cmp(fltB, CEq, load(fltB, I32, bv, -8, 2, Opt.MConst), i32Const(fltB, Types.T_BOXFLOAT)), fltAB, fltObj);
				br(fltObj, cmp(fltObj, CNe, bin(fltObj, And, I32, flags(fltObj, bv), i32Const(fltObj, JitRt.TF_JSOBJ | JitRt.TF_STR)), i32Const(fltObj, 0)), notSame, bail);
				var fltRes = cmp(fltAB, FEq, load(fltAB, F64, a, 0, 8, Opt.MConst), load(fltAB, F64, bv, 0, 8, Opt.MConst));
				// (a string's against null, undefined, a boolean or an object: not the same)
				br(loadB, cmp(loadB, CNe, special(loadB, bv), i32Const(loadB, 0)), notSame, strB);
				var tfB = flags(strB, bv);
				var strB2 = mf.newBlock();
				br(strB, cmp(strB, CNe, bin(strB, And, I32, tfB, i32Const(strB, JitRt.TF_JSOBJ)), i32Const(strB, 0)), notSame, strB2);
				var strFlt = mf.newBlock();
				br(strB2, cmp(strB2, CNe, bin(strB2, And, I32, tfB, i32Const(strB2, JitRt.TF_STR)), i32Const(strB2, 0)), strs, strFlt);
				br(strFlt, cmp(strFlt, CEq, load(strFlt, I32, bv, -8, 2, Opt.MConst), i32Const(strFlt, Types.T_BOXFLOAT)), notSame, bail);
				// (two flat strings: the same one, or of other lengths, known here; a switch's cases mostly are)
				var lenChk = mf.newBlock(), units = mf.newBlock(), samePtr = mf.newBlock();
				br(strs, cmp(strs, CEq, a, bv), samePtr, lenChk);
				br(lenChk, cmp(lenChk, CNe, load(lenChk, I32, a, 0, 4, Opt.MConst), load(lenChk, I32, bv, 0, 4, Opt.MConst)), notSame, units);
				var eqAt:I64 = strEqAddr().toI64();
				var call = emit(units, Call, I32);
				call.a = i64Const2(units, eqAt.toInt(), (eqAt >>> 32).toInt());
				call.args = Vector.fromArrayCopy([a, bv]);
				call.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64]);
				var strRes = cmp(units, CNe, call.id, i32Const(units, 0));
				var sameRes = cmp(same, CEq, a, bv);
				var zero = i32Const(notSame, 0);
				var one = i32Const(samePtr, 1);
				jmp(same, join);
				jmp(notSame, join);
				jmp(units, join);
				jmp(samePtr, join);
				jmp(fltAB, join);
				var phi = emit(join, Phi, I32);
				phi.args = Vector.fromArrayCopy([sameRes, zero, strRes, one, fltRes]);
				curB = join;
				return phi.id;
			}

			function refCmp(op:Int, p:Int, sp:Int):Bool {
				var kind = code[p + (op == JsOp.cmp_jump ? 1 : 3)];
				if (kind != 4 && kind != 5) return false;
				return switch op {
					case JsOp.cmp_jump: curIsRef[lc + sp - 2] || curIsRef[lc + sp - 1];
					case JsOp.cmp_loc_loc_jump: curIsRef[code[p + 1]] || curIsRef[code[p + 2]];
					case _: curIsRef[code[p + 1]];
				}
			}

			function makeBail(bailPc:Int, bailSp:Int, resumeSp = -1, young = false):MBlock {
				// (pc 0 a loop's header where code entered at another: what ran before it written)
				if (bailPc == 0 && bailSp == 0 && resumeSp <= 0 && osr < 0 || !hasSideEffect) return atomicBail(bailPc, resumeSp >= 0);
				var effectOp = firstEffect < len ? code[firstEffect] : -1;
				var call = effectOp == JsOp.call || effectOp == JsOp.call_method || effectOp == JsOp.call_constructor;
				if (!loop && resumeSp < 0 && (bailPc < firstEffect || bailPc == firstEffect && !call)) return atomicBail(bailPc);
				lateBail = true;
				var tg = tagOn("bail");
				var bb = mf.newBlock();
				bb.cold = true;
				var bRefsPtr = ctxLoad(bb, CTX_BAIL_REFS);
				var cOne = i32Const(bb, 1);
				var cZero = i32Const(bb, 0);
				var maskLo0 = 0, maskLo1 = 0, maskHi0 = 0, maskHi1 = 0;
				var totalSlots = lc + bailSp;
				for (s in 0...totalSlots) {
					// (a local no op after the bail reads keeps whatever the frame holds)
					if (s < lc && live != null && !live.live(bailPc, s)) continue;
					var valId:Int;
					var isR = curIsRef[s];
					// (one the frame holds as it is since a call or a step flushed it: only its kind said)
					if (clean[s]) {
						if (!isR) continue;
						if (s < 32) maskLo0 |= (1 << s)
						else if (s < 64) maskLo1 |= (1 << (s - 32))
						else if (s < 96) maskHi0 |= (1 << (s - 64))
						else if (s < 128) maskHi1 |= (1 << (s - 96));
						continue;
					}
					if (JitStats.on) JitStats.count("mir bail stores", JitTrace.name(b));
					if (curVals[s] >= 0) {
						valId = curVals[s];
					} else {
						var x = vv(s, isR);
						var ph = emit(bb, Copy, varTy[x]);
						blkReads.push({blk: startBlk, v: x, placeholder: ph});
						valId = ph.id;
					}
					if (isR) {
						store(bb, bRefsPtr, valId, s * 8, 8, Opt.MFrame);
						store(bb, pTags.id, cZero, s, 1, Opt.MFrame);
						if (s < 32) maskLo0 |= (1 << s)
						else if (s < 64) maskLo1 |= (1 << (s - 32))
						else if (s < 96) maskHi0 |= (1 << (s - 64))
						else if (s < 128) maskHi1 |= (1 << (s - 96));
					} else {
						store(bb, pNums.id, valId, s * 8, 8, Opt.MFrame);
						store(bb, pTags.id, cOne, s, 1, Opt.MFrame);
					}
				}
				// (a bail after an op: its value, in the slots from bailSp to resumeSp, put there by the code that jumps
				// here, either kind, its tag saying which; copied back where it says a reference)
				for (s in totalSlots...lc + resumeSp) {
					if (s < 32) maskLo0 |= (1 << s)
					else if (s < 64) maskLo1 |= (1 << (s - 32))
					else if (s < 96) maskHi0 |= (1 << (s - 64))
					else if (s < 128) maskHi1 |= (1 << (s - 96));
				}
				store(bb, pCtx.id, i64Const2(bb, maskLo0, maskLo1), CTX_BAIL_MASK_LO, 8, Opt.MFrame);
				store(bb, pCtx.id, i64Const2(bb, maskHi0, maskHi1), CTX_BAIL_MASK_HI, 8, Opt.MFrame);
				var encSp = resumeSp >= 0 ? resumeSp : bailSp;
				var enc = -(0x40000000 | (resumeSp >= 0 ? AFTER : 0) | (young ? YOUNG : 0) | (bailPc << 8) | encSp);
				ret(bb, i64Const(bb, enc));
				tagOff(tg);
				return bb;
			}

			// (a step's value in its slot, its tag saying its kind: the kind wanted, a bail after the op (to nextPc, the
			// stack from bailSp to resumeSp) where it is the other; one that bailed both ways there (AFTER_BOX), a
			// reference, a number boxed into one)
			function takeOut(slot:Int, refsP:Int, wantR:Bool, nextPc:Int, bailSp:Int, resumeSp:Int):Void {
				var tag = load(curB, I32, pTags.id, slot, 1, Opt.MFrame);
				if (flipped(b, AFTER_BOX - nextPc) && !JitRt.youngTlsPtr.isNull()) {
					var refB = mf.newBlock(), numB = mf.newBlock(), join = mf.newBlock();
					br(curB, cmp(curB, CEq, tag, i32Const(curB, 0)), refB, numB);
					var r = load(refB, I64, refsP, slot * 8, 8, Opt.MFrame);
					jmp(refB, join);
					// (no room in the young space: on in the interpreter after the op, its value in the slot)
					var young = makeBail(nextPc, bailSp, resumeSp, true);
					var bx = boxF64(numB, load(numB, F64, pNums.id, slot * 8, 8, Opt.MFrame), young == atomicBail(nextPc, true) ? youngFullBail() : young);
					jmp(bx.blk, join);
					var phi = emit(join, Phi, I64);
					phi.args = Vector.fromArrayCopy([r, bx.val]);
					curB = join;
					writeVar(slot, phi.id, true);
					return;
				}
				var ok = mf.newBlock();
				br(curB, cmp(curB, wantR ? CEq : CNe, tag, i32Const(curB, 0)), ok, makeBail(nextPc, bailSp, resumeSp));
				curB = ok;
				if (wantR) writeVar(slot, load(curB, I64, refsP, slot * 8, 8, Opt.MFrame), true);
				else writeVar(slot, load(curB, F64, pNums.id, slot * 8, 8, Opt.MFrame), false);
			}

			// (a flat string: T_STRING1's bytes or T_STRING's units, its length at +0 and its units at +4)
			function guardStr(blk:MBlock, v:Int, bail:MBlock):MBlock {
				var nn = mf.newBlock(), ok = mf.newBlock();
				br(blk, cmp(blk, CNe, v, i64Const(blk, 0)), nn, bail);
				var ti = un(nn, ZExt, I64, load(nn, I32, v, -8, 2, Opt.MConst));
				var tf = load(nn, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti, 1);
				br(nn, cmp(nn, CNe, bin(nn, And, I32, tf, i32Const(nn, 8)), i32Const(nn, 0)), ok, bail); // TF_STR
				return ok;
			}

			// (a reference's truth, from blk to yes or no: null, undefined, false false, true and an object true, a flat string
			// by its length, a boxed number by its value (NaN false); else (a rope) a bail)
			function refTruth(blk:MBlock, v:Int, yes:MBlock, no:MBlock, bail:MBlock):Void {
				var bFalse = load(blk, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
				var bTrue = load(blk, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
				var uPtr = load(blk, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
				var isFalsy = bin(blk, Or, I32, bin(blk, Or, I32, cmp(blk, CEq, v, i64Const(blk, 0)), cmp(blk, CEq, v, bFalse)),
					cmp(blk, CEq, v, uPtr));
				var notFalsy = mf.newBlock(), chkObj = mf.newBlock(), chkStr = mf.newBlock(), strB = mf.newBlock();
				var chkFlt = mf.newBlock(), fltB = mf.newBlock(), chkInt = mf.newBlock(), intB = mf.newBlock();
				br(blk, cmp(blk, CNe, isFalsy, i32Const(blk, 0)), no, notFalsy);
				br(notFalsy, cmp(notFalsy, CEq, v, bTrue), yes, chkObj);
				var ti = load(chkObj, I32, v, -8, 2, Opt.MConst);
				var tf = load(chkObj, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(chkObj, ZExt, I64, ti), 1);
				br(chkObj, cmp(chkObj, CNe, bin(chkObj, And, I32, tf, i32Const(chkObj, 1)), i32Const(chkObj, 0)), yes, chkStr);
				br(chkStr, cmp(chkStr, CNe, bin(chkStr, And, I32, tf, i32Const(chkStr, 8)), i32Const(chkStr, 0)), strB, chkFlt);
				br(strB, cmp(strB, CNe, load(strB, I32, v, 0, 4, Opt.MConst), i32Const(strB, 0)), yes, no);
				br(chkFlt, cmp(chkFlt, CEq, ti, i32Const(chkFlt, Types.T_BOXFLOAT)), fltB, chkInt);
				var fv = load(fltB, F64, v, 0, 8, Opt.MConst);
				br(fltB, bin(fltB, Or, I32, cmp(fltB, FEq, fv, f64Const(fltB, 0.0)), cmp(fltB, FNe, fv, fv)), no, yes);
				br(chkInt, cmp(chkInt, CEq, ti, i32Const(chkInt, Types.T_BOXINT)), intB, bail);
				br(intB, cmp(intB, CNe, load(intB, I32, v, 0, 4, Opt.MConst), i32Const(intB, 0)), yes, no);
			}

			// (a value as a slot holds it, from curB on: a reference not a rope (Haxe flattens one), a number -128 to
			// 1023 the small ints' box (-0 not one), else a box of its own in the young space, `full` where it has no room)
			// (arr.push(v, ...) of a plain array, Array.prototype as it was, room in its storage: the values, all numbers or
			// all references, stored, its length as many more in arr and as the call's value at dstSlot, then to done; from
			// the block returned, the call as it is: numbers into a list of references (boxes) or references into one of
			// numbers, no room, another function)
			function inlinePush(blk:MBlock, arrV:Int, fnV:Int, valSlot:Int, argc:Int, dstSlot:Int, done:MBlock):MBlock {
				var slow = mf.newBlock();
				var fnNn = mf.newBlock(), isFn = mf.newBlock(), fastOk = mf.newBlock();
				br(blk, cmp(blk, CNe, fnV, i64Const(blk, 0)), fnNn, slow);
				var ftf = load(fnNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(fnNn, ZExt, I64, load(fnNn, I32, fnV, -8, 2, Opt.MConst)), 1);
				br(fnNn, cmp(fnNn, CNe, bin(fnNn, And, I32, ftf, i32Const(fnNn, 4)), i32Const(fnNn, 0)), isFn, slow);
				br(isFn, cmp(isFn, CEq, load(isFn, I32, fnV, JitRt.offFnFast, 4, Opt.MConst), i32Const(isFn, Run.PUSH)), fastOk, slow);
				var arrNn = mf.newBlock(), isArr = mf.newBlock(), plain = mf.newBlock(), shapeOk = mf.newBlock(), protoOk = mf.newBlock(), clean = mf.newBlock();
				br(fastOk, cmp(fastOk, CNe, arrV, i64Const(fastOk, 0)), arrNn, slow);
				var atf = load(arrNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(arrNn, ZExt, I64, load(arrNn, I32, arrV, -8, 2, Opt.MConst)), 1);
				br(arrNn, cmp(arrNn, CNe, bin(arrNn, And, I32, atf, i32Const(arrNn, 2)), i32Const(arrNn, 0)), isArr, slow);
				br(isArr, cmp(isArr, CEq, load(isArr, I32, arrV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), i32Const(isArr, 0)), plain, slow);
				// (Shapes.array's: a length lockLength left writable, no own keys)
				var shape = load(plain, I64, arrV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
				br(plain, cmp(plain, CEq, load(plain, I32, shape, JitRt.offShapeId, 4, Opt.MConst), i32Const(plain, JitRt.arrayShapeId)), shapeOk, slow);
				br(shapeOk, cmp(shapeOk, CEq, load(shapeOk, I64, arrV, JitRt.offObjProto, 8, Opt.MFieldAt + 0), ctxLoad(shapeOk, CTX_ARRAY_PROTO)), protoOk, slow);
				var epochNow = load(protoOk, I32, load(protoOk, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst), 0, 4, Opt.MCallOnly);
				var cleanAt = load(protoOk, I64, load(protoOk, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst), JitRt.RT_RUN_CLEAN_ARRAY_EPOCH * 8, 8, Opt.MConst);
				br(protoOk, cmp(protoOk, CEq, epochNow, load(protoOk, I32, cleanAt, 0, 4, Opt.MCallOnly)), clean, slow);
				// (its storage, a list: its length at 0, its data at 8 with room for as many as the word before it says)
				function room(list:Int, ok:MBlock):{blk:MBlock, n:Int, data:Int} {
					var n = load(ok, I32, list, 0, 4, Opt.MHdr), data = load(ok, I64, list, 8, 8, Opt.MHdr), fits = mf.newBlock();
					br(ok, cmp(ok, CULe, bin(ok, Add, I32, n, i32Const(ok, argc)), load(ok, I32, data, -4, 4, Opt.MHdr)), fits, slow);
					return {blk: fits, n: n, data: data};
				}
				function grown(r:{blk:MBlock, n:Int, data:Int}, list:Int, at:MBlock):Int {
					var n1 = bin(at, Add, I32, r.n, i32Const(at, argc));
					store(at, list, n1, 0, 4, Opt.MHdr);
					var lenF = un(at, I2F, F64, n1);
					store(at, arrV, lenF, JitRt.offArrLen, 8, Opt.MHdr);
					store(at, pNums.id, lenF, dstSlot * 8, 8, Opt.MFrame);
					store(at, pTags.id, i32Const(at, 1), dstSlot, 1, Opt.MFrame);
					jmp(at, done);
					return lenF;
				}
				var nums = load(clean, I64, arrV, JitRt.offArrNums, 8, Opt.MHdr);
				var vals = [for (i in 0...argc) readVar(valSlot + i)];
				if (!curIsRef[valSlot]) {
					var hasNums = mf.newBlock();
					br(clean, cmp(clean, CNe, nums, i64Const(clean, 0)), hasNums, slow);
					var r = room(nums, hasNums), n64 = un(r.blk, ZExt, I64, r.n);
					for (i in 0...argc) store(r.blk, r.data, vals[i], i * 8, 8, Opt.MElem, n64, 8);
					grown(r, nums, r.blk);
					return slow;
				}
				var noNums = mf.newBlock(), hasItems = mf.newBlock(), whole = mf.newBlock();
				br(clean, cmp(clean, CEq, nums, i64Const(clean, 0)), noNums, slow);
				var items = load(noNums, I64, arrV, JitRt.offArrItems, 8, Opt.MHdr);
				br(noNums, cmp(noNums, CNe, items, i64Const(noNums, 0)), hasItems, slow);
				// (no holes past its list's end: its length the list's)
				var n0 = load(hasItems, I32, items, 0, 4, Opt.MHdr);
				br(hasItems, cmp(hasItems, FEq, load(hasItems, F64, arrV, JitRt.offArrLen, 8, Opt.MHdr), un(hasItems, I2F, F64, n0)), whole, slow);
				// (no rope among them: an array keeps a flat string)
				var cur = whole;
				for (v in vals) {
					var notRope = mf.newBlock(), chkRope = mf.newBlock();
					br(cur, cmp(cur, CEq, v, i64Const(cur, 0)), notRope, chkRope);
					br(chkRope, cmp(chkRope, CNe, load(chkRope, I32, v, -8, 2, Opt.MConst), i32Const(chkRope, JitRt.tStrRope)), notRope, slow);
					cur = notRope;
				}
				var r = room(items, cur);
				var at = bin(r.blk, Add, I64, r.data, bin(r.blk, Shl, I64, un(r.blk, ZExt, I64, r.n), i64Const(r.blk, 3)));
				var st = r.blk;
				for (i in 0...argc) st = setRef(st, r.data, at, i * 8, vals[i], Opt.MElem);
				grown(r, items, st);
				return slow;
			}

			function storable(valSlot:Int, valV:Int, bl:MBlock, full:MBlock):Int {
				if (curIsRef[valSlot]) {
					var chkRope = mf.newBlock(), notRope = mf.newBlock();
					br(curB, cmp(curB, CEq, valV, i64Const(curB, 0)), notRope, chkRope);
					var vti = load(chkRope, I32, valV, -8, 2, Opt.MConst);
					br(chkRope, cmp(chkRope, CNe, vti, i32Const(chkRope, JitRt.tStrRope)), notRope, bl);
					curB = notRope;
					return valV;
				}
				var r = boxF64(curB, valV, full);
				curB = r.blk;
				return r.val;
			}

			// Guard helpers (branch to `bail` on failure)
			function guardJsObj(blk:MBlock, objV:Int, bail:MBlock):MBlock {
				var notNullBlk = mf.newBlock();
				br(blk, cmp(blk, CNe, objV, i64Const(blk, 0)), notNullBlk, bail);
				var ti = load(notNullBlk, I32, objV, -8, 2, Opt.MConst);
				var ti64 = un(notNullBlk, ZExt, I64, ti);
				var tf = load(notNullBlk, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti64, 1);
				var okObjBlk = mf.newBlock();
				var isObj = bin(notNullBlk, And, I32, tf, i32Const(notNullBlk, 1)); // TF_JSOBJ
				br(notNullBlk, cmp(notNullBlk, CNe, isObj, i32Const(notNullBlk, 0)), okObjBlk, bail);
				return okObjBlk;
			}

			function unboxNum(blk:MBlock, refV:Int, bail:MBlock):{blk:MBlock, val:Int} {
				var tg = tagOn("unbox");
				var notNullBlk = mf.newBlock();
				br(blk, cmp(blk, CNe, refV, i64Const(blk, 0)), notNullBlk, bail);
				var ti = load(notNullBlk, I32, refV, -8, 2, Opt.MConst);
				var isFlt = cmp(notNullBlk, CEq, ti, i32Const(notNullBlk, Types.T_BOXFLOAT));
				var fltBlk = mf.newBlock(), chkIntBlk = mf.newBlock(), intBlk = mf.newBlock(), joinBlk = mf.newBlock();
				br(notNullBlk, isFlt, fltBlk, chkIntBlk);
				var fv = load(fltBlk, F64, refV, 0, 8, Opt.MConst);
				jmp(fltBlk, joinBlk);
				var isInt = cmp(chkIntBlk, CEq, ti, i32Const(chkIntBlk, Types.T_BOXINT));
				br(chkIntBlk, isInt, intBlk, bail);
				var iv = load(intBlk, I32, refV, 0, 4, Opt.MConst);
				var ifv = un(intBlk, I2F, F64, iv);
				jmp(intBlk, joinBlk);
				var phi = emit(joinBlk, Phi, F64);
				phi.args = Vector.fromArrayCopy([fv, ifv]);
				tagOff(tg);
				return {blk: joinBlk, val: phi.id};
			}

			// (a block's stack values below `upto`, for the joins `to` it goes to that take the other kind: STK_NUM's a
			// reference unboxed, else a bail; STK_BOX's a number boxed. What can't be is left for the block's end to
			// find, and the next try to take)
			function convertEnds(bailPc:Int, bailSp:Int, upto:Int, to:Array<Int>, fall = false):Void {
				for (t in to) succPcs.push(t);
				if (stkAt == null) return;
				for (s in lc...upto) for (t in to) {
					var c = stkKind(t, s - lc), wantR = c == STK_REF || c == STK_BOX;
					if (wantR == curIsRef[s] || altVals[s] >= 0) continue;
					if (c == STK_BOX) {
						if (JitRt.youngTlsPtr.isNull()) continue;
						var v = readVar(s);
						// (no room in the young space: the jump again in the interpreter, as put_loc's box)
						var young = makeBail(bailPc, bailSp, -1, true);
						var bx = boxF64(curB, v, young == atomicBail(bailPc) ? youngFullBail() : young);
						curB = bx.blk;
						altVals[s] = bx.val;
					} else if (c == STK_NUM) {
						var v = readVar(s);
						// (a boolean or an object there: not a number, ever)
						var q = producer(bailPc, s - lc);
						if (q >= 0 && notNumber(code[q])) {
							// (one the join only tests, as if_false or if_true first thing: its truth as 1 or 0, which the test
							// and a bail before it take as they would the reference)
							if (!testedOnly(bailPc, s - lc, fall)) continue;
							var yes = mf.newBlock(), no = mf.newBlock(), join = mf.newBlock();
							refTruth(curB, v, yes, no, makeBail(bailPc, bailSp));
							var one = f64Const(yes, 1.0), zero = f64Const(no, 0.0);
							jmp(yes, join);
							jmp(no, join);
							var phi = emit(join, Phi, F64);
							phi.args = Vector.fromArrayCopy([one, zero]);
							curB = join;
							altVals[s] = phi.id;
							continue;
						}
						var r = unboxNum(curB, v, makeBail(bailPc, bailSp));
						curB = r.blk;
						altVals[s] = r.val;
						if (unboxAt == null) unboxAt = [bailPc] else if (unboxAt.indexOf(bailPc) < 0) unboxAt.push(bailPc);
					}
				}
			}

			function emitGetFieldMir(blk:MBlock, objV:Int, ci:Int, bail:MBlock, numNext = false):{blk:MBlock, val:Int, isNum:Bool} {
				var dom = siteDom.get(ci);
				if (dom != null) {
					// Direct inline DOM getter in MIR (hoistable & CSE-able by hxmc.Opt!)
					var curB = blk;
					var epochPtr = load(curB, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst);
					var curEpoch = load(curB, I32, epochPtr, 0, 4, Opt.MCallOnly);
					var epOk = mf.newBlock();
					br(curB, cmp(curB, CEq, curEpoch, i32Const(curB, dom.epoch)), epOk, bail);
					curB = epOk;
					var nnBlk = mf.newBlock();
					br(curB, cmp(curB, CNe, objV, i64Const(curB, 0)), nnBlk, bail);
					curB = nnBlk;
					var dInfo = load(curB, I64, pCtx.id, CTX_DOM_INFO, 8, Opt.MConst);
					var tDom = load(curB, I32, dInfo, 0, 4, Opt.MConst);
					var objTi = load(curB, I32, objV, -8, 2, Opt.MConst);
					var domOk = mf.newBlock();
					br(curB, cmp(curB, CEq, objTi, tDom), domOk, bail);
					curB = domOk;
					// Shape check (1..4 seen JsDom shapes)
					var shape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
					var sid = load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst);
					var shapeOk = mf.newBlock();
					for (k in 0...dom.shapes.length) {
						var nextCheck = k < dom.shapes.length - 1 ? mf.newBlock() : bail;
						br(curB, cmp(curB, CEq, sid, i32Const(curB, dom.shapes[k])), shapeOk, nextCheck);
						curB = nextCheck;
					}
					curB = shapeOk;
					var offTarget = un(curB, ZExt, I64, load(curB, I32, dInfo, 4, 4, Opt.MConst));
					var target = load(curB, I64, objV, 0, 8, Opt.MConst, false, offTarget, 1);
					var tnn = mf.newBlock();
					br(curB, cmp(curB, CNe, target, i64Const(curB, 0)), tnn, bail);
					curB = tnn;
					var tFlagsPtr = load(curB, I64, dInfo, 24, 8, Opt.MConst);
					var tgtTi = un(curB, ZExt, I64, load(curB, I32, target, -8, 2, Opt.MConst));
					var df = load(curB, I32, tFlagsPtr, 0, 1, Opt.MConst, false, tgtTi, 1);
					var reqBit = (dom.kind == JitRt.DOM_EL_STR || dom.kind == JitRt.DOM_EL_CACHED_STR) ? 2 : 1;
					var tgtOk = mf.newBlock();
					br(curB, cmp(curB, CNe, bin(curB, And, I32, df, i32Const(curB, reqBit)), i32Const(curB, 0)), tgtOk, bail);
					curB = tgtOk;
					if (dom.kind == JitRt.DOM_INT) {
						var iv = load(curB, I32, target, dom.off, 4, Opt.MFieldAt + 2);
						return {blk: curB, val: un(curB, I2F, F64, iv), isNum: true};
					} else if (dom.kind == JitRt.DOM_EL_STR) {
						var sv = load(curB, I64, target, dom.off, 8, Opt.MFieldAt + 3);
						return {blk: curB, val: sv, isNum: false};
					} else if (dom.kind == JitRt.DOM_EL_CACHED_STR) {
						var offIc = un(curB, ZExt, I64, load(curB, I32, dInfo, 16, 4, Opt.MConst));
						var icSt = load(curB, I32, target, 0, 4, Opt.MFieldAt + 4, false, offIc, 1);
						var cleanBlk = mf.newBlock();
						br(curB, cmp(curB, CEq, bin(curB, And, I32, icSt, i32Const(curB, 1)), i32Const(curB, 0)), cleanBlk, bail);
						curB = cleanBlk;
						var sv = load(curB, I64, target, dom.off, 8, Opt.MFieldAt + 5);
						var emptyS = load(curB, I64, pCtx.id, CTX_EMPTY_STR, 8, Opt.MConst);
						var isNn = cmp(curB, CNe, sv, i64Const(curB, 0));
						return {blk: curB, val: select(curB, I64, isNn, sv, emptyS), isNum: false};
					} else {
						// DOM_NODE / DOM_OWNER_DOC / DOM_PARENT_EL
						var nodeV = load(curB, I64, target, dom.off, 8, Opt.MFieldAt + 3);
						var isNull = cmp(curB, CEq, nodeV, i64Const(curB, 0));
						var nullBlk = mf.newBlock(), wrapBlk = mf.newBlock(), joinBlk = mf.newBlock();
						if (dom.kind == JitRt.DOM_OWNER_DOC) {
							var offNt = un(curB, ZExt, I64, load(curB, I32, dInfo, 12, 4, Opt.MConst));
							var nt = load(curB, I32, target, 0, 4, Opt.MConst, false, offNt, 1);
							var isDoc = cmp(curB, CEq, nt, i32Const(curB, 9));
							var notDocBlk = mf.newBlock();
							br(curB, isDoc, nullBlk, notDocBlk);
							br(notDocBlk, isNull, nullBlk, wrapBlk);
						} else {
							br(curB, isNull, nullBlk, wrapBlk);
						}
						var nullZero = i64Const(nullBlk, 0);
						jmp(nullBlk, joinBlk);
						var wCur = wrapBlk;
						if (dom.kind == JitRt.DOM_PARENT_EL) {
							var offNt = un(wCur, ZExt, I64, load(wCur, I32, dInfo, 12, 4, Opt.MConst));
							var pnt = load(wCur, I32, nodeV, 0, 4, Opt.MConst, false, offNt, 1);
							var isElBlk = mf.newBlock();
							br(wCur, cmp(wCur, CEq, pnt, i32Const(wCur, 1)), isElBlk, nullBlk);
							wCur = isElBlk;
						}
						var offRare = un(wCur, ZExt, I64, load(wCur, I32, dInfo, 8, 4, Opt.MConst));
						var rare = load(wCur, I64, nodeV, 0, 8, Opt.MFieldAt + 6, false, offRare, 1);
						var rOk = mf.newBlock();
						br(wCur, cmp(wCur, CNe, rare, i64Const(wCur, 0)), rOk, bail);
						var offScr = un(rOk, ZExt, I64, load(rOk, I32, dInfo, 20, 4, Opt.MConst));
						var scr = load(rOk, I64, rare, 0, 8, Opt.MFieldAt + 7, false, offScr, 1);
						var sOk = mf.newBlock();
						br(rOk, cmp(rOk, CNe, scr, i64Const(rOk, 0)), sOk, bail);
						jmp(sOk, joinBlk);
						var phi = emit(joinBlk, Phi, I64);
						phi.args = Vector.fromArrayCopy([nullZero, scr]);
						return {blk: joinBlk, val: phi.id, isNum: false};
					}
				}

				var curB = guardJsObj(blk, objV, bail);
				var shape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
				var sid = load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst);
				var sids = siteShapes.get(ci);
				var sls = siteSlots.get(ci);
				var bn = sids.length;
				// (a read a sibling's shape found the slot of: the kind the next op wants, a bail where it holds the other)
				var inferred = siteInferred.exists(ci);
				// (x86-64: or the kind the read it is taken from found)
				var wantNum = inferred ? numNext || siteIsNum.get(ci) == true : siteIsNum.get(ci) == true;

				inline function loadSlot(b0:MBlock, sl:Int):Int {
					if (sl < JsObject.INLINE) {
						return load(b0, I64, objV, JitRt.offObjS0 + sl * 8, 8, Opt.MFieldAt + (sl & 7));
					} else {
						var oi = sl - JsObject.INLINE;
						var arr = load(b0, I64, objV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
						var data = load(b0, I64, arr, 8, 8, Opt.MHdr);
						return load(b0, I64, data, oi * 8, 8, Opt.MElem);
					}
				}

				var rawRef:Int;
				if (bn == 1) {
					var hitBlk = mf.newBlock();
					br(curB, cmp(curB, CEq, sid, i32Const(curB, sids[0])), hitBlk, bail);
					curB = hitBlk;
					if (siteVer.exists(ci)) {
						var verOk = mf.newBlock();
						br(curB, cmp(curB, CEq, load(curB, I32, shape, JitRt.offShapeVersion, 4, Opt.MCallOnly), i32Const(curB, siteVer.get(ci))), verOk, bail);
						curB = verOk;
					}
					rawRef = loadSlot(curB, sls[0]);
				} else {
					var joinBlk = mf.newBlock();
					var phiArgs:Array<Int> = [];
					for (k in 0...bn) {
						var hitBlk = mf.newBlock();
						var nextBlk = k < bn - 1 ? mf.newBlock() : bail;
						br(curB, cmp(curB, CEq, sid, i32Const(curB, sids[k])), hitBlk, nextBlk);
						var rv = loadSlot(hitBlk, sls[k]);
						jmp(hitBlk, joinBlk);
						phiArgs.push(rv);
						curB = nextBlk;
					}
					var phi = emit(joinBlk, Phi, I64);
					phi.args = Vector.fromArrayCopy(phiArgs);
					curB = joinBlk;
					rawRef = phi.id;
				}
				if (wantNum) {
					var ub = unboxNum(curB, rawRef, bail);
					return {blk: ub.blk, val: ub.val, isNum: true};
				}
				if (inferred) {
					var nn = mf.newBlock(), notF = mf.newBlock(), ok = mf.newBlock();
					br(curB, cmp(curB, CNe, rawRef, i64Const(curB, 0)), nn, ok);
					var ti = load(nn, I32, rawRef, -8, 2, Opt.MConst);
					br(nn, cmp(nn, CEq, ti, i32Const(nn, Types.T_BOXFLOAT)), bail, notF);
					br(notF, cmp(notF, CEq, ti, i32Const(notF, Types.T_BOXINT)), bail, ok);
					curB = ok;
				}
				return {blk: curB, val: rawRef, isNum: false};
			}

			// Array / TypedArray element read (handles JsArray.nums, JsArray.items, and JsTypedArray UINT32/INT32/FLOAT64/UINT8!)
			function emitGetArrayElMir(blk:MBlock, arrV:Int, idxF:Int, wantRef:Bool, bail:MBlock, kind = 0):{blk:MBlock, val:Int, isRef:Bool} {
				var nnBlk = mf.newBlock();
				br(blk, cmp(blk, CNe, arrV, i64Const(blk, 0)), nnBlk, bail);
				var ti = load(nnBlk, I32, arrV, -8, 2, Opt.MConst);
				var ti64 = un(nnBlk, ZExt, I64, ti);
				var tf = load(nnBlk, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti64, 1);
				var idxI = un(nnBlk, F2I, I32, idxF);
				var idxBack = un(nnBlk, I2F, F64, idxI);
				var exactBlk = mf.newBlock();
				br(nnBlk, cmp(nnBlk, FEq, idxF, idxBack), exactBlk, bail);

				if (wantRef) {
					// Dense JsArray.items (object/ref array)
					var arrOk = mf.newBlock();
					br(exactBlk, cmp(exactBlk, CNe, bin(exactBlk, And, I32, tf, i32Const(exactBlk, 2)), i32Const(exactBlk, 0)), arrOk, bail);
					var itemsArr = load(arrOk, I64, arrV, JitRt.offArrItems, 8, Opt.MHdr);
					var hasItems = mf.newBlock();
					br(arrOk, cmp(arrOk, CNe, itemsArr, i64Const(arrOk, 0)), hasItems, bail);
					var alen = load(hasItems, I32, itemsArr, 0, 4, Opt.MHdr);
					var inBnd = mf.newBlock();
					br(hasItems, cmp(hasItems, CULt, idxI, alen), inBnd, bail);
					var data = load(inBnd, I64, itemsArr, 8, 8, Opt.MHdr);
					var idx64 = un(inBnd, ZExt, I64, idxI);
					var el = load(inBnd, I64, data, 0, 8, Opt.MElem, false, idx64, 8);
					// Check not hole (tHole)
					var notHole = mf.newBlock(), checkHole = mf.newBlock();
					br(inBnd, cmp(inBnd, CEq, el, i64Const(inBnd, 0)), notHole, checkHole);
					var elTi = load(checkHole, I32, el, -8, 2, Opt.MConst);
					br(checkHole, cmp(checkHole, CNe, elTi, i32Const(checkHole, JitRt.tHole)), notHole, bail);
					return {blk: notHole, val: el, isRef: true};
				}

				// Numeric read: JsArray.nums OR JsTypedArray (UINT32 / INT32 / FLOAT64 / UINT8)
				var jsArrBlk = mf.newBlock(), taCheckBlk = mf.newBlock(), joinBlk = mf.newBlock();
				br(exactBlk, cmp(exactBlk, CNe, bin(exactBlk, And, I32, tf, i32Const(exactBlk, 2)), i32Const(exactBlk, 0)), kind > 0 ? bail : jsArrBlk, taCheckBlk);

				// JsArray.nums
				var numsArr = load(jsArrBlk, I64, arrV, JitRt.offArrNums, 8, Opt.MHdr);
				var hasNums = mf.newBlock(), itemsBlk = mf.newBlock();
				br(jsArrBlk, cmp(jsArrBlk, CNe, numsArr, i64Const(jsArrBlk, 0)), hasNums, itemsBlk);
				// (or its items, an array that holds some reference besides its numbers: a number of them unboxed, else a
				// bail; arrays of both storages at one read no longer bail it until the function is dropped)
				var itemsArr = load(itemsBlk, I64, arrV, JitRt.offArrItems, 8, Opt.MHdr);
				var hasItems = mf.newBlock();
				br(itemsBlk, cmp(itemsBlk, CNe, itemsArr, i64Const(itemsBlk, 0)), hasItems, bail);
				var ilen = load(hasItems, I32, itemsArr, 0, 4, Opt.MHdr);
				var iInBnd = mf.newBlock();
				br(hasItems, cmp(hasItems, CULt, idxI, ilen), iInBnd, bail);
				var idata = load(iInBnd, I64, itemsArr, 8, 8, Opt.MHdr);
				var iel = load(iInBnd, I64, idata, 0, 8, Opt.MElem, false, un(iInBnd, ZExt, I64, idxI), 8);
				var iub = unboxNum(iInBnd, iel, bail);
				jmp(iub.blk, joinBlk);
				var nlen = load(hasNums, I32, numsArr, 0, 4, Opt.MHdr);
				var nInBnd = mf.newBlock();
				br(hasNums, cmp(hasNums, CULt, idxI, nlen), nInBnd, bail);
				var ndata = load(nInBnd, I64, numsArr, 8, 8, Opt.MHdr);
				var idx64A = un(nInBnd, ZExt, I64, idxI);
				var elA = load(nInBnd, F64, ndata, 0, 8, Opt.MElem, false, idx64A, 8);
				jmp(nInBnd, joinBlk);

				// JsTypedArray
				var taBlk = mf.newBlock();
				br(taCheckBlk, cmp(taCheckBlk, CNe, bin(taCheckBlk, And, I32, tf, i32Const(taCheckBlk, 128)), i32Const(taCheckBlk, 0)), taBlk, bail);
				var taCount = load(taBlk, I32, arrV, JitRt.offTaCount, 4, Opt.MHdr);
				var taInBnd = mf.newBlock();
				br(taBlk, cmp(taBlk, CULt, idxI, taCount), taInBnd, bail);
				var taBuf = load(taInBnd, I64, arrV, JitRt.offTaBuffer, 8, Opt.MConst);
				var taBytes = load(taInBnd, I64, taBuf, JitRt.offBufData, 8, Opt.MHdr);
				var taDataOk = mf.newBlock();
				br(taInBnd, cmp(taInBnd, CNe, taBytes, i64Const(taInBnd, 0)), taDataOk, bail);
				var rawPtr = load(taDataOk, I64, taBytes, JitRt.offBytesB, 8, Opt.MHdr);
				var taOff = un(taDataOk, ZExt, I64, load(taDataOk, I32, arrV, JitRt.offTaOffset, 4, Opt.MConst));
				var basePtr = bin(taDataOk, Add, I64, rawPtr, taOff);
				var taKind = load(taDataOk, I32, arrV, JitRt.offTaKind, 4, Opt.MConst);
				var idx64T = un(taDataOk, ZExt, I64, idxI);
				if (kind > 0) {
					var one = mf.newBlock();
					br(taDataOk, cmp(taDataOk, CEq, taKind, i32Const(taDataOk, kind)), one, bail);
					var v = kind == TypedArrays.UINT32 ? un(one, I2F, F64, un(one, ZExt, I64, load(one, I32, basePtr, 0, 4, Opt.MElem, false, idx64T, 4)))
						: kind == TypedArrays.INT32 ? un(one, I2F, F64, load(one, I32, basePtr, 0, 4, Opt.MElem, false, idx64T, 4))
						: kind == TypedArrays.FLOAT64 ? load(one, F64, basePtr, 0, 8, Opt.MElem, false, idx64T, 8)
						: un(one, I2F, F64, load(one, I32, basePtr, 0, 1, Opt.MElem, false, idx64T, 1));
					return {blk: one, val: v, isRef: false};
				}

				// UINT32 | INT32 | FLOAT64 | UINT8
				var u32Blk = mf.newBlock(), notU32 = mf.newBlock();
				br(taDataOk, cmp(taDataOk, CEq, taKind, i32Const(taDataOk, TypedArrays.UINT32)), u32Blk, notU32);
				var u32v = un(u32Blk, I2F, F64, un(u32Blk, ZExt, I64, load(u32Blk, I32, basePtr, 0, 4, Opt.MElem, false, idx64T, 4)));
				jmp(u32Blk, joinBlk);

				var i32Blk = mf.newBlock(), notI32 = mf.newBlock();
				br(notU32, cmp(notU32, CEq, taKind, i32Const(notU32, TypedArrays.INT32)), i32Blk, notI32);
				var i32v = un(i32Blk, I2F, F64, load(i32Blk, I32, basePtr, 0, 4, Opt.MElem, false, idx64T, 4));
				jmp(i32Blk, joinBlk);

				var f64Blk = mf.newBlock(), notF64 = mf.newBlock();
				br(notI32, cmp(notI32, CEq, taKind, i32Const(notI32, TypedArrays.FLOAT64)), f64Blk, notF64);
				var f64v = load(f64Blk, F64, basePtr, 0, 8, Opt.MElem, false, idx64T, 8);
				jmp(f64Blk, joinBlk);

				var u8Blk = mf.newBlock();
				br(notF64, cmp(notF64, CEq, taKind, i32Const(notF64, TypedArrays.UINT8)), u8Blk, bail);
				var u8v = un(u8Blk, I2F, F64, load(u8Blk, I32, basePtr, 0, 1, Opt.MElem, false, idx64T, 1));
				jmp(u8Blk, joinBlk);

				var phi = emit(joinBlk, Phi, F64);
				phi.args = Vector.fromArrayCopy([iub.val, elA, u32v, i32v, f64v, u8v]);
				return {blk: joinBlk, val: phi.id, isRef: false};
			}

			// Array / TypedArray numeric element write (zero GC barriers!)
			// (ToInt32 by way of a 64-bit conversion, exact below 2^63: the rare |x| >= 2^62, infinities and x86's NaN
			// bail, where it would saturate)
			function i32Of(blk:MBlock, x:Int, bail:MBlock):{blk:MBlock, val:Int} {
				var r = un(blk, F2I, I64, x);
				var t = bin(blk, Xor, I64, r, bin(blk, Sar, I64, r, i64Const(blk, 63)));
				var ok = mf.newBlock();
				br(blk, cmp(blk, CEq, bin(blk, Shr, I64, t, i64Const(blk, 62)), i64Const(blk, 0)), ok, bail);
				return {blk: ok, val: un(ok, Trunc, I32, r)};
			}

			// (arr[i] = v of a JsArray's items, v a reference not a rope (an array keeps a flat string), from blk on: an
			// element there replaced; a hole there or the one past the end (with room for it) written where it is a plain
			// array (Shapes.array's, extensible, nothing in its bits) with Array.prototype as it was, as Lib.setIndex
			// would; else bail. Returns the block after the store)
			function emitPutItemsMir(blk:MBlock, arrV:Int, idxI:Int, valV:Int, bail:MBlock):MBlock {
				var plain = mf.newBlock(), shapeOk = mf.newBlock(), hasItems = mf.newBlock(), notRope = mf.newBlock(), chkRope = mf.newBlock();
				br(blk, cmp(blk, CEq, valV, i64Const(blk, 0)), notRope, chkRope);
				br(chkRope, cmp(chkRope, CNe, load(chkRope, I32, valV, -8, 2, Opt.MConst), i32Const(chkRope, JitRt.tStrRope)), notRope, bail);
				br(notRope, cmp(notRope, CEq, load(notRope, I32, arrV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), i32Const(notRope, 0)), plain, bail);
				var shape = load(plain, I64, arrV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
				br(plain, cmp(plain, CEq, load(plain, I32, shape, JitRt.offShapeId, 4, Opt.MConst), i32Const(plain, JitRt.arrayShapeId)), shapeOk, bail);
				var items = load(shapeOk, I64, arrV, JitRt.offArrItems, 8, Opt.MHdr);
				br(shapeOk, cmp(shapeOk, CNe, items, i64Const(shapeOk, 0)), hasItems, bail);
				var n = load(hasItems, I32, items, 0, 4, Opt.MHdr);
				var data = load(hasItems, I64, items, 8, 8, Opt.MHdr);
				var inBnd = mf.newBlock(), past = mf.newBlock(), atEnd = mf.newBlock(), chkHole = mf.newBlock(), put = mf.newBlock();
				var hole = mf.newBlock(), protoOk = mf.newBlock(), clean = mf.newBlock(), whole = mf.newBlock(), fits = mf.newBlock();
				var done = mf.newBlock();
				br(hasItems, cmp(hasItems, CULt, idxI, n), inBnd, past);
				var at = bin(inBnd, Add, I64, data, bin(inBnd, Shl, I64, un(inBnd, ZExt, I64, idxI), i64Const(inBnd, 3)));
				var el = load(inBnd, I64, at, 0, 8, Opt.MElem);
				br(inBnd, cmp(inBnd, CEq, el, i64Const(inBnd, 0)), put, chkHole);
				br(chkHole, cmp(chkHole, CNe, load(chkHole, I32, el, -8, 2, Opt.MConst), i32Const(chkHole, JitRt.tHole)), put, hole);
				// (a hole filled, or the end grown: Array.prototype as it was, no element it or Object.prototype holds)
				br(past, cmp(past, CEq, idxI, n), hole, bail);
				br(hole, cmp(hole, CEq, load(hole, I64, arrV, JitRt.offObjProto, 8, Opt.MFieldAt + 0), ctxLoad(hole, CTX_ARRAY_PROTO)), protoOk, bail);
				var epochNow = load(protoOk, I32, load(protoOk, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst), 0, 4, Opt.MCallOnly);
				var cleanAt = load(protoOk, I64, load(protoOk, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst), JitRt.RT_RUN_CLEAN_ARRAY_EPOCH * 8, 8, Opt.MConst);
				br(protoOk, cmp(protoOk, CEq, epochNow, load(protoOk, I32, cleanAt, 0, 4, Opt.MCallOnly)), clean, bail);
				br(clean, cmp(clean, CULt, idxI, n), put, atEnd);
				// (past the end: no holes past its list's end, its length the list's, and room for one more)
				br(atEnd, cmp(atEnd, FEq, load(atEnd, F64, arrV, JitRt.offArrLen, 8, Opt.MHdr), un(atEnd, I2F, F64, n)), whole, bail);
				br(whole, cmp(whole, CULt, n, load(whole, I32, data, -4, 4, Opt.MHdr)), fits, bail);
				var n1 = bin(fits, Add, I32, n, i32Const(fits, 1));
				store(fits, items, n1, 0, 4, Opt.MHdr);
				store(fits, arrV, un(fits, I2F, F64, n1), JitRt.offArrLen, 8, Opt.MHdr);
				jmp(fits, put);
				var at2 = bin(put, Add, I64, data, bin(put, Shl, I64, un(put, ZExt, I64, idxI), i64Const(put, 3)));
				var st = setRef(put, data, at2, 0, valV, Opt.MElem);
				jmp(st, done);
				return done;
			}

			function emitPutArrayElMir(blk:MBlock, arrV:Int, idxF:Int, valF:Int, bail:MBlock, kind = 0, ?full:MBlock):MBlock {
				var nnBlk = mf.newBlock();
				br(blk, cmp(blk, CNe, arrV, i64Const(blk, 0)), nnBlk, bail);
				var ti = load(nnBlk, I32, arrV, -8, 2, Opt.MConst);
				var ti64 = un(nnBlk, ZExt, I64, ti);
				var tf = load(nnBlk, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti64, 1);
				var idxI = un(nnBlk, F2I, I32, idxF);
				var idxBack = un(nnBlk, I2F, F64, idxI);
				var exactBlk = mf.newBlock();
				br(nnBlk, cmp(nnBlk, FEq, idxF, idxBack), exactBlk, bail);

				var jsArrBlk = mf.newBlock(), taCheckBlk = mf.newBlock(), joinBlk = mf.newBlock();
				br(exactBlk, cmp(exactBlk, CNe, bin(exactBlk, And, I32, tf, i32Const(exactBlk, 2)), i32Const(exactBlk, 0)), kind > 0 ? bail : jsArrBlk, taCheckBlk);

				// JsArray.nums write (guard !NOT_EXTENSIBLE && arrayShapeId)
				var numsArr = load(jsArrBlk, I64, arrV, JitRt.offArrNums, 8, Opt.MHdr);
				var hasNums = mf.newBlock(), itemsBlk = mf.newBlock();
				br(jsArrBlk, cmp(jsArrBlk, CNe, numsArr, i64Const(jsArrBlk, 0)), hasNums, itemsBlk);
				var nlen = load(hasNums, I32, numsArr, 0, 4, Opt.MHdr);
				var nInBnd = mf.newBlock();
				br(hasNums, cmp(hasNums, CULt, idxI, nlen), nInBnd, bail);
				var ndata = load(nInBnd, I64, numsArr, 8, 8, Opt.MHdr);
				var idx64A = un(nInBnd, ZExt, I64, idxI);
				store(nInBnd, ndata, valF, 0, 8, Opt.MElem, idx64A, 8);
				jmp(nInBnd, joinBlk);
				// (or its items, the number boxed: an array that isn't a number array, every one the plain code makes)
				// (no room in the young space: a bail that isn't a failed guess, the interpreter allocating it)
				var bx = boxF64(itemsBlk, valF, full != null ? full : bail);
				jmp(emitPutItemsMir(bx.blk, arrV, idxI, bx.val, bail), joinBlk);

				// JsTypedArray write (UINT32 / INT32 / FLOAT64 / UINT8)
				var taBlk = mf.newBlock();
				br(taCheckBlk, cmp(taCheckBlk, CNe, bin(taCheckBlk, And, I32, tf, i32Const(taCheckBlk, 128)), i32Const(taCheckBlk, 0)), taBlk, bail);
				var taCount = load(taBlk, I32, arrV, JitRt.offTaCount, 4, Opt.MHdr);
				var taInBnd = mf.newBlock();
				br(taBlk, cmp(taBlk, CULt, idxI, taCount), taInBnd, bail);
				var taBuf = load(taInBnd, I64, arrV, JitRt.offTaBuffer, 8, Opt.MConst);
				var taBytes = load(taInBnd, I64, taBuf, JitRt.offBufData, 8, Opt.MHdr);
				var taDataOk = mf.newBlock();
				br(taInBnd, cmp(taInBnd, CNe, taBytes, i64Const(taInBnd, 0)), taDataOk, bail);
				var rawPtr = load(taDataOk, I64, taBytes, JitRt.offBytesB, 8, Opt.MHdr);
				var taOff = un(taDataOk, ZExt, I64, load(taDataOk, I32, arrV, JitRt.offTaOffset, 4, Opt.MConst));
				var basePtr = bin(taDataOk, Add, I64, rawPtr, taOff);
				var taKind = load(taDataOk, I32, arrV, JitRt.offTaKind, 4, Opt.MConst);
				var idx64T = un(taDataOk, ZExt, I64, idxI);
				if (kind > 0) {
					var one = mf.newBlock();
					br(taDataOk, cmp(taDataOk, CEq, taKind, i32Const(taDataOk, kind)), one, bail);
					if (kind == TypedArrays.FLOAT64) store(one, basePtr, valF, 0, 8, Opt.MElem, idx64T, 8);
					else {
						var w = i32Of(one, valF, bail);
						var size = kind == TypedArrays.UINT8 ? 1 : 4;
						store(w.blk, basePtr, w.val, 0, size, Opt.MElem, idx64T, size);
						return w.blk;
					}
					return one;
				}

				var u32Blk = mf.newBlock(), notU32 = mf.newBlock();
				br(taDataOk, cmp(taDataOk, CEq, taKind, i32Const(taDataOk, TypedArrays.UINT32)), u32Blk, notU32);
				var u32w = i32Of(u32Blk, valF, bail);
				store(u32w.blk, basePtr, u32w.val, 0, 4, Opt.MElem, idx64T, 4);
				jmp(u32w.blk, joinBlk);

				var i32Blk = mf.newBlock(), notI32 = mf.newBlock();
				br(notU32, cmp(notU32, CEq, taKind, i32Const(notU32, TypedArrays.INT32)), i32Blk, notI32);
				var i32w = i32Of(i32Blk, valF, bail);
				store(i32w.blk, basePtr, i32w.val, 0, 4, Opt.MElem, idx64T, 4);
				jmp(i32w.blk, joinBlk);

				var f64Blk = mf.newBlock(), notF64 = mf.newBlock();
				br(notI32, cmp(notI32, CEq, taKind, i32Const(notI32, TypedArrays.FLOAT64)), f64Blk, notF64);
				store(f64Blk, basePtr, valF, 0, 8, Opt.MElem, idx64T, 8);
				jmp(f64Blk, joinBlk);

				var u8Blk = mf.newBlock();
				br(notF64, cmp(notF64, CEq, taKind, i32Const(notF64, TypedArrays.UINT8)), u8Blk, bail);
				var u8w = i32Of(u8Blk, valF, bail);
				store(u8w.blk, basePtr, u8w.val, 0, 1, Opt.MElem, idx64T, 1);
				jmp(u8w.blk, joinBlk);

				return joinBlk;
			}

			// Shared GC-safe mir_call(kind=5) helper: flushes live locals + stack (up to 128 slots),
			// invokes mir_call(op, liveTotal, p + 1, 5, liveTotal), checks throw, and reloads live refs.
			// (a body's `via`: the SlotsJit stub and its arguments, stubMirStep's by default)
			function emitMirStep(stepOp:Int, stepPc:Int, liveTotal:Int, reloadEnd:Int, ?via:Array<Int>):Int {
				hasGcCall = true;
				if (gcOp < 0) gcOp = stepOp;
				if (inLoop[stepPc]) steps++;
				var tg = tagOn("step");
				var bRefsP = ctxLoad(curB, CTX_BAIL_REFS);
				var cOne = i32Const(curB, 1), cZero = i32Const(curB, 0);
				var maskLo0 = 0, maskLo1 = 0, maskHi0 = 0, maskHi1 = 0;
				// (a slot the frame holds as it is: only its kind said)
				for (s in 0...liveTotal) {
					var dirty = !clean[s];
					var valId = dirty ? readVar(s) : -1;
					if (curIsRef[s]) {
						if (dirty) {
							store(curB, bRefsP, valId, s * 8, 8, Opt.MFrame);
							store(curB, pTags.id, cZero, s, 1, Opt.MFrame);
						}
						if (s < 32) maskLo0 |= (1 << s)
						else if (s < 64) maskLo1 |= (1 << (s - 32))
						else if (s < 96) maskHi0 |= (1 << (s - 64))
						else if (s < 128) maskHi1 |= (1 << (s - 96));
					} else if (dirty) {
						store(curB, pNums.id, valId, s * 8, 8, Opt.MFrame);
						store(curB, pTags.id, cOne, s, 1, Opt.MFrame);
					}
				}
				store(curB, pCtx.id, i64Const2(curB, maskLo0, maskLo1), CTX_BAIL_MASK_LO, 8, Opt.MFrame);
				store(curB, pCtx.id, i64Const2(curB, maskHi0, maskHi1), CTX_BAIL_MASK_HI, 8, Opt.MFrame);
				var fnPtr = load(curB, I64, pCtx.id, CTX_MIR_CALL, 8, Opt.MConst);
				var callIns = emit(curB, Call, I32);
				callIns.a = fnPtr;
				callIns.args = Vector.fromArrayCopy([pCtx.id, i32Const(curB, stepOp), i32Const(curB, liveTotal), i32Const(curB, stepPc + 1), i32Const(curB, 5), i32Const(curB, liveTotal)]);
				callIns.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32, MTy.I32, MTy.I32, MTy.I32, MTy.I32]);
				if (body) bodyCall(callIns, curB, via ?? [BODY_STEP, 0, stepOp, liveTotal, stepPc + 1, 5], via != null && via[0] & BODY_OBJ != 0 ? readVar(via[2]) : -1);
				var okStep = mf.newBlock(), throwStep = mf.newBlock();
				throwStep.cold = true;
				ret(throwStep, i64Const(throwStep, -2));
				if (body) jmp(curB, okStep) else br(curB, cmp(curB, CEq, callIns.id, i32Const(curB, 0)), okStep, throwStep);
				curB = okStep;
				var bRefsP2 = ctxLoad(curB, CTX_BAIL_REFS);
				for (s in 0...reloadEnd) if (curIsRef[s]) {
					// (the key it was read by kept: a collection moves it, it is the same value)
					var k = slotKey[s];
					writeVar(s, load(curB, I64, bRefsP2, s * 8, 8, Opt.MFrame), true);
					slotKey[s] = k;
				}
				// (the step writes only its own results, which its caller loads)
				if (slotRefs) for (s in 0...liveTotal) clean[s] = true;
				tagOff(tg);
				return bRefsP2;
			}

			var p = startPc;
			var sp = spAt[p];
			function toI32(x:Int, bail:MBlock):Int {
				var r = i32Of(curB, x, bail);
				curB = r.blk;
				return r.val;
			}
			// (a reference there, a read of a site only some of whose shapes hold numbers: unboxed, a bail where it is none)
			function readNum(v:Int):Int {
				var x = readVar(v);
				if (!curIsRef[v]) return x;
				var ub = unboxNum(curB, x, makeBail(p, sp));
				curB = ub.blk;
				return ub.val;
			}
			function readI32(v:Int):Int {
				return curI32[v] >= 0 ? curI32[v] : toI32(readNum(v), makeBail(p, sp));
			}
			var terminated = false;
			// (a block that leaves the function: no successor takes its values)
			var exits = false;
			while (p < len && !terminated) {
				if (p != startPc && isHeader[p]) {
					convertEnds(p, sp, lc + sp, [p], true);
					jmp(curB, pcToBlk.get(p));
					terminated = true;
					break;
				}
				var op = code[p];
				if (posMap) {
					curOp = JitTrace.opName(op);
					curPc = p;
					curPos = hxmc.Mir.SrcPos.id(curOp, p);
				}
				var next = p + 1 + JsOp.SIZE[op];
				var kept = switch op {
					case JsOp.goto_ | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: sp;
					case JsOp.if_false | JsOp.if_true: sp - 1;
					case JsOp.cmp_jump: sp - 2;
					case _: -1;
				}
				if (kept >= 0) convertEnds(p, sp, lc + kept, switch op {
					case JsOp.goto_: [code[p + 1]];
					case JsOp.if_false | JsOp.if_true: [code[p + 1], next];
					case JsOp.cmp_jump: [code[p + 3], next];
					case _: [code[p + 5], next];
				});
				switch op {
					case JsOp.set_loc_uninitialized | JsOp.nop:
						// no-op
					case JsOp.push_num:
						var nv = b.numConsts[code[p + 1]];
						writeVar(lc + sp, f64Const(curB, nv), false);
						var ni = Std.int(nv);
						if ((ni : Float) == nv) curI32[lc + sp] = i32Const(curB, ni);
						sp++;
					case JsOp.push_const:
						var constsP = ctxLoad(curB, CTX_CONSTS);
						var cv = load(curB, I64, constsP, code[p + 1] * 8, 8, Opt.MCallOnly);
						if (Std.isOfType(b.consts[code[p + 1]], String)) constStrs.set(cv, b.consts[code[p + 1]]);
						writeVar(lc + sp, cv, true);
						sp++;
					case JsOp.push_this:
						writeVar(lc + sp, ctxLoad(curB, CTX_SELF), true);
						sp++;
					case JsOp.push_true:
						writeVar(lc + sp, load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst), true);
						sp++;
					case JsOp.push_false:
						writeVar(lc + sp, load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst), true);
						sp++;
					case JsOp.undefined:
						writeVar(lc + sp, load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst), true);
						sp++;
					case JsOp.null_:
						writeVar(lc + sp, i64Const(curB, 0), true);
						sp++;
					case JsOp.get_loc | JsOp.get_loc_check:
						var s = code[p + 1];
						var ci32 = curI32[s];
						writeVar(lc + sp, readVar(s), locTy[s] == TY_REF);
						curI32[lc + sp] = ci32;
						sp++;
					case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init:
						sp--;
						var s = code[p + 1];
						var v = readVar(lc + sp);
						var ci32 = curI32[lc + sp];
						if (curIsRef[lc + sp] && locTy[s] == TY_NUM) {
							var ub = unboxNum(curB, v, makeBail(p, sp + 1));
							curB = ub.blk;
							v = ub.val;
							ci32 = -1;
						} else if (!curIsRef[lc + sp] && locTy[s] == TY_REF) {
							// (a number into a local that holds references: boxed, as the interpreter's slot would hold it)
							if (JitRt.youngTlsPtr.isNull()) return rej('${JitTrace.name(b)}:put_loc_ty');
							// (no room in the young space: the op again in the interpreter, which allocates it; before any effect, an
							// atomic bail, its status YOUNG_FULL not a failed guess)
							var young = makeBail(p, sp + 1, -1, true);
							var bx = boxF64(curB, v, young == atomicBail(p) ? youngFullBail() : young);
							curB = bx.blk;
							v = bx.val;
							ci32 = -1;
						}
						writeVar(s, v, locTy[s] == TY_REF);
						curI32[s] = ci32;
					case JsOp.set_loc:
						var s = code[p + 1];
						var v = readVar(lc + sp - 1);
						var ci32 = curI32[lc + sp - 1];
						if (curIsRef[lc + sp - 1] && locTy[s] == TY_NUM) {
							var ub = unboxNum(curB, v, makeBail(p, sp));
							curB = ub.blk;
							v = ub.val;
							ci32 = -1;
						} else if (!curIsRef[lc + sp - 1] && locTy[s] == TY_REF) {
							// (a number into a local that holds references: boxed, as the interpreter's slot would hold it)
							if (JitRt.youngTlsPtr.isNull()) return rej('${JitTrace.name(b)}:set_loc_ty');
							// (no room in the young space: the op again in the interpreter, which allocates it; before any effect, an
							// atomic bail, its status YOUNG_FULL not a failed guess)
							var young = makeBail(p, sp, -1, true);
							var bx = boxF64(curB, v, young == atomicBail(p) ? youngFullBail() : young);
							curB = bx.blk;
							v = bx.val;
							ci32 = -1;
						}
						writeVar(s, v, locTy[s] == TY_REF);
						curI32[s] = ci32;
					case JsOp.get_var_ref | JsOp.get_var_ref_check | JsOp.get_cell | JsOp.get_cell_check:
						var bail = makeBail(p, sp);
						var refObj:Int;
						if (op == JsOp.get_cell || op == JsOp.get_cell_check) {
							refObj = readVar(code[p + 1]);
						} else {
							var ccRefs = ctxLoad(curB, CTX_CC_REFS);
							refObj = load(curB, I64, ccRefs, code[p + 1] * 8, 8, Opt.MCallOnly);
						}
						var isN = load(curB, I32, refObj, JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						var okBlk = mf.newBlock();
						if (wantRefNext(next, sp + 1, curIsRef) != flipped(b, p)) {
							br(curB, cmp(curB, CEq, isN, i32Const(curB, 0)), okBlk, bail);
							curB = okBlk;
							writeVar(lc + sp, load(curB, I64, refObj, JitRt.offRefV, 8, Opt.MFieldAt + 2), true);
						} else {
							br(curB, cmp(curB, CNe, isN, i32Const(curB, 0)), okBlk, bail);
							curB = okBlk;
							writeVar(lc + sp, load(curB, F64, refObj, JitRt.offRefN, 8, Opt.MFieldAt + 3), false);
						}
						sp++;
					case JsOp.put_var_ref | JsOp.put_var_ref_check | JsOp.set_var_ref | JsOp.put_cell | JsOp.put_cell_check | JsOp.put_cell_check_init | JsOp.set_cell:
						var bail = makeBail(p, sp);
						var valSlot = lc + sp - 1;
						var v = readVar(valSlot);
						var refObj:Int;
						var isCell = op == JsOp.put_cell || op == JsOp.put_cell_check || op == JsOp.put_cell_check_init || op == JsOp.set_cell;
						if (isCell) {
							refObj = readVar(code[p + 1]);
						} else {
							var ccRefs = ctxLoad(curB, CTX_CC_REFS);
							refObj = load(curB, I64, ccRefs, code[p + 1] * 8, 8, Opt.MCallOnly);
						}
						if (curIsRef[valSlot]) {
							curB = setRef(curB, refObj, refObj, JitRt.offRefV, v, Opt.MFieldAt + 2);
							store(curB, refObj, i32Const(curB, 0), JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						} else {
							store(curB, refObj, v, JitRt.offRefN, 8, Opt.MFieldAt + 3);
							store(curB, refObj, i32Const(curB, 1), JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						}
						if (op != JsOp.set_var_ref && op != JsOp.set_cell) sp--;
					case JsOp.inc_var_ref:
						var bail = makeBail(p, sp);
						var ri = code[p + 1];
						var ccRefs = ctxLoad(curB, CTX_CC_REFS);
						var refObj = load(curB, I64, ccRefs, ri * 8, 8, Opt.MCallOnly);
						var isN = load(curB, I32, refObj, JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						var okBlk = mf.newBlock();
						br(curB, cmp(curB, CNe, isN, i32Const(curB, 0)), okBlk, bail);
						curB = okBlk;
						var nv = bin(curB, FAdd, F64, load(curB, F64, refObj, JitRt.offRefN, 8, Opt.MFieldAt + 3), f64Const(curB, 1.0));
						store(curB, refObj, nv, JitRt.offRefN, 8, Opt.MFieldAt + 3);
					case JsOp.drop:
						sp--;
					case JsOp.to_object:
						// (an object is itself: what destructuring reads from; anything else a bail, Lib.toObject's to box
						// or throw)
						if (!curIsRef[lc + sp - 1]) return refused('${JitTrace.name(b)}:to_object@$p');
						curB = guardJsObj(curB, readVar(lc + sp - 1), makeBail(p, sp));
					case JsOp.nip:
						var v = readVar(lc + sp - 1);
						var r = curIsRef[lc + sp - 1];
						sp--;
						writeVar(lc + sp - 1, v, r);
					case JsOp.dup:
						var v = readVar(lc + sp - 1);
						writeVar(lc + sp, v, curIsRef[lc + sp - 1]);
						sp++;
					// (a b -> a a b, as the interpreter's)
					case JsOp.dup1:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 2], brr = curIsRef[lc + sp - 1];
						writeVar(lc + sp, bv, brr);
						writeVar(lc + sp - 1, a, ar);
						sp++;
					// (obj a -> a obj a: an assignment's value kept past its put_field)
					case JsOp.insert2:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 2], brr = curIsRef[lc + sp - 1];
						writeVar(lc + sp - 2, bv, brr);
						writeVar(lc + sp - 1, a, ar);
						writeVar(lc + sp, bv, brr);
						sp++;
					// (obj key a -> a obj key a: an element assignment's value kept past its put_array_el)
					case JsOp.insert3:
						var o = readVar(lc + sp - 3), k = readVar(lc + sp - 2), a = readVar(lc + sp - 1);
						var orr = curIsRef[lc + sp - 3], kr = curIsRef[lc + sp - 2], ar = curIsRef[lc + sp - 1];
						writeVar(lc + sp - 3, a, ar);
						writeVar(lc + sp - 2, o, orr);
						writeVar(lc + sp - 1, k, kr);
						writeVar(lc + sp, a, ar);
						sp++;
					case JsOp.dup2:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 2], brr = curIsRef[lc + sp - 1];
						writeVar(lc + sp, a, ar);
						writeVar(lc + sp + 1, bv, brr);
						sp += 2;
					case JsOp.swap:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 2], brr = curIsRef[lc + sp - 1];
						writeVar(lc + sp - 2, bv, brr);
						writeVar(lc + sp - 1, a, ar);
					case JsOp.perm3:
						// obj a b -> a obj b (swaps sp-3 and sp-2)
						var a = readVar(lc + sp - 3), bv = readVar(lc + sp - 2);
						var ar = curIsRef[lc + sp - 3], brr = curIsRef[lc + sp - 2];
						writeVar(lc + sp - 3, bv, brr);
						writeVar(lc + sp - 2, a, ar);
					case JsOp.rot3l:
						var a = readVar(lc + sp - 3), bv = readVar(lc + sp - 2), cv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 3], brr = curIsRef[lc + sp - 2], cr = curIsRef[lc + sp - 1];
						writeVar(lc + sp - 3, bv, brr);
						writeVar(lc + sp - 2, cv, cr);
						writeVar(lc + sp - 1, a, ar);
					case JsOp.rot3r:
						var a = readVar(lc + sp - 3), bv = readVar(lc + sp - 2), cv = readVar(lc + sp - 1);
						var ar = curIsRef[lc + sp - 3], brr = curIsRef[lc + sp - 2], cr = curIsRef[lc + sp - 1];
						writeVar(lc + sp - 3, cv, cr);
						writeVar(lc + sp - 2, a, ar);
						writeVar(lc + sp - 1, bv, brr);
					case JsOp.add:
						// (without a loop, a number and what holds one, a cell's or a field's: added as numbers, a bail where
						// it is not one, so the function can stay a leaf)
						if (!loop && curIsRef[lc + sp - 2] != curIsRef[lc + sp - 1] && !flipped(b, p)) {
							var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
							if (curIsRef[lc + sp - 2]) { var ub = unboxNum(curB, a, makeBail(p, sp)); curB = ub.blk; a = ub.val; }
							else { var ub = unboxNum(curB, bv, makeBail(p, sp)); curB = ub.blk; bv = ub.val; }
							sp--;
							writeVar(lc + sp - 1, bin(curB, FAdd, F64, a, bv), false);
						} else if (curIsRef[lc + sp - 2] || curIsRef[lc + sp - 1]) {
							var bRefsP2 = emitMirStep(JsOp.add, p, lc + sp, lc + sp - 2);
							sp--;
							var outSlot = lc + sp - 1;
							takeOut(outSlot, bRefsP2, wantRefAfter(next, sp, curIsRef), next, sp - 1, sp);
						} else {
							var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
							sp--;
							writeVar(lc + sp - 1, bin(curB, FAdd, F64, a, bv), false);
						}
					case JsOp.sub:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						if (curIsRef[lc + sp - 2]) { var ub = unboxNum(curB, a, makeBail(p, sp)); curB = ub.blk; a = ub.val; }
						if (curIsRef[lc + sp - 1]) { var ub = unboxNum(curB, bv, makeBail(p, sp)); curB = ub.blk; bv = ub.val; }
						sp--;
						writeVar(lc + sp - 1, bin(curB, FSub, F64, a, bv), false);
					case JsOp.mul:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						if (curIsRef[lc + sp - 2]) { var ub = unboxNum(curB, a, makeBail(p, sp)); curB = ub.blk; a = ub.val; }
						if (curIsRef[lc + sp - 1]) { var ub = unboxNum(curB, bv, makeBail(p, sp)); curB = ub.blk; bv = ub.val; }
						sp--;
						writeVar(lc + sp - 1, bin(curB, FMul, F64, a, bv), false);
					case JsOp.div:
						var a = readVar(lc + sp - 2), bv = readVar(lc + sp - 1);
						if (curIsRef[lc + sp - 2]) { var ub = unboxNum(curB, a, makeBail(p, sp)); curB = ub.blk; a = ub.val; }
						if (curIsRef[lc + sp - 1]) { var ub = unboxNum(curB, bv, makeBail(p, sp)); curB = ub.blk; bv = ub.val; }
						sp--;
						writeVar(lc + sp - 1, bin(curB, FDiv, F64, a, bv), false);
					case JsOp.mod:
						var a = readNum(lc + sp - 2), bv = readNum(lc + sp - 1);
						sp--;
						// (int32s: a - trunc(a / b) * b, exact, a zero of a's sign; else fmod, as Haxe's % is, through memory)
						var ai = un(curB, F2I, I32, a), bi = un(curB, F2I, I32, bv);
						var ints = bin(curB, And, I32, bin(curB, And, I32, cmp(curB, FEq, a, un(curB, I2F, F64, ai)), cmp(curB, FEq, bv, un(curB, I2F, F64, bi))),
							cmp(curB, CNe, bi, i32Const(curB, 0)));
						var intB = mf.newBlock(), qOk = mf.newBlock(), slowB = mf.newBlock(), join = mf.newBlock();
						br(curB, ints, intB, slowB);
						var q = bin(intB, FDiv, F64, a, bv);
						br(intB, cmp(intB, FLt, un(intB, FAbs, F64, q), f64Const(intB, 2147483647.0)), qOk, slowB);
						var r = bin(qOk, FSub, F64, a, bin(qOk, FMul, F64, un(qOk, I2F, F64, un(qOk, F2I, I32, q)), bv));
						// (a zero of a negative a's sign, -0: fmod's, which no constant folding makes +0)
						var negA = cmp(qOk, CLt, un(qOk, FToBits, I64, a), i64Const(qOk, 0));
						var rOk = mf.newBlock();
						br(qOk, bin(qOk, Or, I32, cmp(qOk, FNe, r, f64Const(qOk, 0.0)), cmp(qOk, CEq, negA, i32Const(qOk, 0))), rOk, slowB);
						var rI = r;
						jmp(rOk, join);
						var scr = fmodScratch().toI64(), scrV = i64Const2(slowB, scr.toInt(), (scr >>> 32).toInt());
						store(slowB, scrV, a, 0, 8, Opt.MFrame);
						store(slowB, scrV, bv, 8, 8, Opt.MFrame);
						var fm = Mem.sym("mir_fmod").toI64();
						var fc = emit(slowB, Call, Void);
						fc.a = i64Const2(slowB, fm.toInt(), (fm >>> 32).toInt());
						fc.args = Vector.fromArrayCopy([scrV]);
						fc.argTys = Vector.fromArrayCopy([MTy.I64]);
						var rS = load(slowB, F64, scrV, 0, 8, Opt.MFrame);
						jmp(slowB, join);
						var phi = emit(join, Phi, F64);
						phi.args = Vector.fromArrayCopy([rI, rS]);
						curB = join;
						writeVar(lc + sp - 1, phi.id, false);
					case JsOp.neg:
						// (the read first: an unboxing moves curB)
						var x = readNum(lc + sp - 1);
						writeVar(lc + sp - 1, un(curB, FNeg, F64, x), false);
					case JsOp.plus:
						if (curIsRef[lc + sp - 1]) writeVar(lc + sp - 1, readNum(lc + sp - 1), false);
					case JsOp.inc:
						var x = readNum(lc + sp - 1);
						writeVar(lc + sp - 1, bin(curB, FAdd, F64, x, f64Const(curB, 1.0)), false);
					case JsOp.dec:
						var x = readNum(lc + sp - 1);
						writeVar(lc + sp - 1, bin(curB, FSub, F64, x, f64Const(curB, 1.0)), false);
					case JsOp.post_inc | JsOp.post_dec:
						var oldV = readNum(lc + sp - 1);
						var newV = bin(curB, op == JsOp.post_inc ? FAdd : FSub, F64, oldV, f64Const(curB, 1.0));
						writeVar(lc + sp - 1, oldV, false);
						writeVar(lc + sp, newV, false);
						sp++;
					case JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr:
						var a = readI32(lc + sp - 2);
						var bv = readI32(lc + sp - 1);
						sp--;
						var mop:Op = switch op {
							case JsOp.and: And;
							case JsOp.or: Or;
							case JsOp.xor: Xor;
							case JsOp.shl: Shl;
							case JsOp.sar: Sar;
							case _: Shr;
						};
						var ir = bin(curB, mop, I32, a, bv);
						var fr = op == JsOp.shr ? un(curB, I2F, F64, un(curB, ZExt, I64, ir)) : un(curB, I2F, F64, ir);
						writeVar(lc + sp - 1, fr, false);
						curI32[lc + sp - 1] = ir;
					case JsOp.not:
						var a = readI32(lc + sp - 1);
						var ir = un(curB, Not, I32, a);
						writeVar(lc + sp - 1, un(curB, I2F, F64, ir), false);
						curI32[lc + sp - 1] = ir;
					case JsOp.lnot:
						var slot = lc + sp - 1;
						var v = readVar(slot);
						var isFalse:Int;
						if (curIsRef[slot]) {
							var yes = mf.newBlock(), no = mf.newBlock(), join = mf.newBlock();
							refTruth(curB, v, yes, no, makeBail(p, sp));
							var y = i32Const(yes, 0), n = i32Const(no, 1);
							jmp(yes, join);
							jmp(no, join);
							var phi = emit(join, Phi, I32);
							phi.args = Vector.fromArrayCopy([y, n]);
							curB = join;
							isFalse = phi.id;
						} else {
							// (0, -0 and NaN, which != tells by itself)
							isFalse = bin(curB, Or, I32, cmp(curB, FEq, v, f64Const(curB, 0.0)), cmp(curB, FNe, v, v));
						}
						var bT = load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
						var bF = load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
						writeVar(slot, select(curB, I64, isFalse, bT, bF), true);
					case JsOp.is_undefined_or_null | JsOp.is_undefined | JsOp.is_null:
						var slot = lc + sp - 1;
						var v = readVar(slot);
						var resC:Int;
						if (!curIsRef[slot]) {
							resC = i32Const(curB, 0);
						} else if (op == JsOp.is_null) {
							resC = cmp(curB, CEq, v, i64Const(curB, 0));
						} else if (op == JsOp.is_undefined) {
							resC = cmp(curB, CEq, v, load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst));
						} else {
							resC = bin(curB, Or, I32, cmp(curB, CEq, v, i64Const(curB, 0)),
								cmp(curB, CEq, v, load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst)));
						}
						var bT = load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
						var bF = load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
						writeVar(slot, select(curB, I64, resC, bT, bF), true);
					case JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq | JsOp.strict_neq:
						var bail = makeBail(p, sp);
						var s0 = lc + sp - 2, s1 = lc + sp - 1;
						var a = readVar(s0), bv = readVar(s1);
						var r0 = curIsRef[s0], r1 = curIsRef[s1];
						// (== null, == undefined: whether the other is null or undefined, document.all's a bail)
						inline function nullConst(pos:Int):Bool {
							var q = producer(p, pos);
							return q >= 0 && (code[q] == JsOp.null_ || code[q] == JsOp.undefined);
						}
						var nul = op == JsOp.eq || op == JsOp.neq ? (r1 && nullConst(sp - 1) ? 1 : r0 && nullConst(sp - 2) ? 0 : -1) : -1;
						sp--;
						var resC:Int;
						if (nul >= 0) {
							var v = nul == 1 ? a : bv;
							if (!(nul == 1 ? r0 : r1)) resC = i32Const(curB, op == JsOp.eq ? 0 : 1)
							else {
								var uPtr = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
								var isN = bin(curB, Or, I32, cmp(curB, CEq, v, i64Const(curB, 0)), cmp(curB, CEq, v, uPtr));
								var chkT = mf.newBlock(), join = mf.newBlock();
								var yes = i32Const(curB, op == JsOp.eq ? 1 : 0);
								br(curB, cmp(curB, CNe, isN, i32Const(curB, 0)), join, chkT);
								var ti = load(chkT, I32, v, -8, 2, Opt.MConst);
								var no = i32Const(chkT, op == JsOp.eq ? 0 : 1);
								br(chkT, cmp(chkT, CEq, ti, i32Const(chkT, JitRt.tUndefined)), bail, join);
								var phi = emit(join, Phi, I32);
								phi.args = Vector.fromArrayCopy([yes, no]);
								curB = join;
								resC = phi.id;
							}
						} else if (r0 && r1 && (op == JsOp.strict_eq || op == JsOp.strict_neq) && (typeofVals.exists(a) && constStrs.exists(bv) || typeofVals.exists(bv) && constStrs.exists(a))) {
							// (typeof x === "name", as cmp_jump's: by the answer's address)
							var t = typeofVals.exists(a) ? a : bv, k = helder.js.Seed.TYPEOF.indexOf(constStrs.get(t == a ? bv : a));
							if (k < 0) resC = i32Const(curB, op == JsOp.strict_eq ? 0 : 1)
							else {
								var at = litAddr(helder.js.Seed.TYPEOF[k]);
								resC = cmp(curB, op == JsOp.strict_eq ? CEq : CNe, t, i64Const2(curB, at.toInt(), (at >>> 32).toInt()));
							}
						} else if (r0 && r1 && (op == JsOp.strict_eq || op == JsOp.strict_neq) && (constStrs.exists(a) || constStrs.exists(bv))) {
							// (=== against a string constant, as cmp_jump's: strConstSame's ways joined)
							var eq = mf.newBlock(), ne = mf.newBlock(), join = mf.newBlock();
							if (constStrs.exists(bv)) strConstSame(a, bv, eq, ne, bail) else strConstSame(bv, a, eq, ne, bail);
							var one = i32Const(eq, op == JsOp.strict_eq ? 1 : 0), zero = i32Const(ne, op == JsOp.strict_eq ? 0 : 1);
							jmp(eq, join);
							jmp(ne, join);
							var phi = emit(join, Phi, I32);
							phi.args = Vector.fromArrayCopy([one, zero]);
							curB = join;
							resC = phi.id;
						} else if (r0 && r1 && (op == JsOp.strict_eq || op == JsOp.strict_neq)) {
							var same = refSame(a, bv, bail);
							resC = op == JsOp.strict_eq ? same : cmp(curB, CEq, same, i32Const(curB, 0));
						} else if (r0 && r1 && (op == JsOp.eq || op == JsOp.neq)) {
							// Safe pointer equality ONLY for JsObjects / null / undefined / bools; bail on Strings & boxed numbers!
							var bFalse = load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
							var bTrue = load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
							var uPtr = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
							inline function guardPtrEqSafe(v:Int):Void {
								var isSpec = bin(curB, Or, I32,
									bin(curB, Or, I32, cmp(curB, CEq, v, i64Const(curB, 0)), cmp(curB, CEq, v, uPtr)),
									bin(curB, Or, I32, cmp(curB, CEq, v, bFalse), cmp(curB, CEq, v, bTrue)));
								var okS = mf.newBlock(), chkT = mf.newBlock();
								br(curB, cmp(curB, CNe, isSpec, i32Const(curB, 0)), okS, chkT);
								var ti = un(chkT, ZExt, I64, load(chkT, I32, v, -8, 2, Opt.MConst));
								var tf = load(chkT, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti, 1);
								br(chkT, cmp(chkT, CNe, bin(chkT, And, I32, tf, i32Const(chkT, 1)), i32Const(chkT, 0)), okS, bail);
								curB = okS;
							}
							guardPtrEqSafe(a);
							guardPtrEqSafe(bv);
							if (op == JsOp.eq || op == JsOp.neq) {
								var aNullish = bin(curB, Or, I32, cmp(curB, CEq, a, i64Const(curB, 0)), cmp(curB, CEq, a, uPtr));
								var bNullish = bin(curB, Or, I32, cmp(curB, CEq, bv, i64Const(curB, 0)), cmp(curB, CEq, bv, uPtr));
								var eqC = bin(curB, Or, I32, cmp(curB, CEq, a, bv), bin(curB, And, I32, aNullish, bNullish));
								resC = op == JsOp.eq ? eqC : cmp(curB, CEq, eqC, i32Const(curB, 0));
							} else {
								resC = cmp(curB, op == JsOp.strict_eq ? CEq : CNe, a, bv);
							}
						} else if (r0 != r1 && (op == JsOp.strict_eq || op == JsOp.strict_neq)) {
							// (a number against a reference: that reference's number, where it boxes one; else not the same)
							var refV = r0 ? a : bv, numV = r0 ? bv : a;
							var notNum = mf.newBlock(), join = mf.newBlock();
							var ub = unboxNum(curB, refV, notNum);
							var numRes = cmp(ub.blk, op == JsOp.strict_eq ? FEq : FNe, numV, ub.val);
							jmp(ub.blk, join);
							var other = i32Const(notNum, op == JsOp.strict_eq ? 0 : 1);
							jmp(notNum, join);
							var phi = emit(join, Phi, I32);
							phi.args = Vector.fromArrayCopy([numRes, other]);
							curB = join;
							resC = phi.id;
						} else {
							if (r0) { var ub = unboxNum(curB, a, bail); curB = ub.blk; a = ub.val; }
							if (r1) { var ub = unboxNum(curB, bv, bail); curB = ub.blk; bv = ub.val; }
							var cc:Cond = switch op {
								case JsOp.lt: FLt;
								case JsOp.lte: FLe;
								case JsOp.gt: FGt;
								case JsOp.gte: FGe;
								case JsOp.eq | JsOp.strict_eq: FEq;
								case _: FNe;
							};
							resC = cmp(curB, cc, a, bv);
						}
						var bT = load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
						var bF = load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
						writeVar(lc + sp - 1, select(curB, I64, resC, bT, bF), true);
					case JsOp.inc_loc:
						var s = code[p + 1];
						// (a local a call or a field left a reference: unboxed, a bail where it is no number, a string's +)
						var x = readNum(s);
						writeVar(s, bin(curB, FAdd, F64, x, f64Const(curB, 1.0)), false);
					case JsOp.dec_loc:
						var s = code[p + 1];
						var x = readNum(s);
						writeVar(s, bin(curB, FSub, F64, x, f64Const(curB, 1.0)), false);
					case JsOp.add_loc_loc:
						var d = code[p + 1], s = code[p + 2];
						var x = readNum(d), y = readNum(s);
						writeVar(d, bin(curB, FAdd, F64, x, y), false);
					case JsOp.get_loc_add_num:
						var s = code[p + 1], ci = code[p + 2];
						var x = readNum(s);
						writeVar(lc + sp, bin(curB, FAdd, F64, x, f64Const(curB, b.numConsts[ci])), false);
						sp++;
					case JsOp.get_loc_sub_num:
						var s = code[p + 1], ci = code[p + 2];
						var x = readNum(s);
						writeVar(lc + sp, bin(curB, FSub, F64, x, f64Const(curB, b.numConsts[ci])), false);
						sp++;
					case JsOp.get_field:
						var ci = code[p + 1];
						if (!loop && !body && unseen(b, ci) && !flipped(b, p)) {
							// (as get_loc_field's: a read that never ran, a bail)
							var undefP = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
							var cont = mf.newBlock();
							br(curB, cmp(curB, CNe, undefP, i64Const(curB, 0)), makeBail(p, sp), cont);
							curB = cont;
							writeVar(lc + sp - 1, undefP, true);
						} else if (!curIsRef[lc + sp - 1] || (!siteShapes.exists(ci) && !siteDom.exists(ci))) {
							// (a body's object: SlotsJit's stubGetField, a dictionary's or many shapes' as the slots code reads them)
							var via = curIsRef[lc + sp - 1] ? [BODY_OBJ | JitRt.RT_STUB_GET_FIELD, 0, lc + sp - 1, ci, lc + sp - 1, next] : null;
							var outSlot = lc + sp - 1;
							var wantR = wantRefAfter(next, sp, curIsRef);
							// (a body's ref read: the site's own shape first, as stubGetField does, a dictionary's too; a
							// number boxed there, another shape or a getter a bail, or the stub where one flipped it, its
							// refs merged after)
							var fastEnd:MBlock = null, fastV = -1, pre:Array<Int> = null, spec = false;
							if (body && via != null) {
								pre = [for (s in 0...outSlot) curIsRef[s] ? readVar(s) : -1];
								var objV = readVar(outSlot);
								// (a site whose own reads never missed: a miss a bail, flipped to the stub after, so the reads around it
								// share their loads and guards)
								spec = !flipped(b, p) && ownSeen(b, ci);
								var slow = spec ? makeBail(p, sp) : mf.newBlock();
								var okObj = guardJsObj(curB, objV, slow);
								var siteP = load(okObj, I64, ctxLoad(okObj, CTX_CONSTS), ci * 8, 8, Opt.MCallOnly);
								var shOk = mf.newBlock();
								br(okObj, cmp(okObj, CEq, load(okObj, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1), load(okObj, I64, siteP, JitRt.offSiteOwnShape, 8, Opt.MCallOnly)), shOk, slow);
								var sl = load(shOk, I32, siteP, JitRt.offSiteOwnSlot, 4, Opt.MCallOnly);
								var inl = mf.newBlock(), ovf = mf.newBlock(), got = mf.newBlock();
								br(shOk, cmp(shOk, CULt, sl, i32Const(shOk, JsObject.INLINE)), inl, ovf);
								var at = bin(inl, Add, I64, objV, bin(inl, Shl, I64, un(inl, ZExt, I64, sl), i64Const(inl, 3)));
								var vInl = load(inl, I64, at, JitRt.offObjS0, 8, Opt.MCallOnly);
								jmp(inl, got);
								var arr = load(ovf, I64, objV, JitRt.offObjSlots, 8, Opt.MCallOnly);
								var data = load(ovf, I64, arr, 8, 8, Opt.MHdr);
								var oi = un(ovf, ZExt, I64, bin(ovf, Sub, I32, sl, i32Const(ovf, JsObject.INLINE)));
								var vOvf = load(ovf, I64, data, 0, 8, Opt.MCallOnly, false, oi, 8);
								jmp(ovf, got);
								var v = emit(got, Phi, I64);
								v.args = Vector.fromArrayCopy([vInl, vOvf]);
								fastEnd = mf.newBlock();
								if (wantR) {
									var nn = mf.newBlock(), notF = mf.newBlock();
									br(got, cmp(got, CEq, v.id, i64Const(got, 0)), fastEnd, nn);
									var ti = load(nn, I32, v.id, -8, 2, Opt.MConst);
									br(nn, cmp(nn, CEq, ti, i32Const(nn, Types.T_BOXFLOAT)), slow, notF);
									br(notF, cmp(notF, CEq, ti, i32Const(notF, Types.T_BOXINT)), slow, fastEnd);
									fastV = v.id;
								} else {
									var u = unboxNum(got, v.id, slow);
									jmp(u.blk, fastEnd);
									fastV = u.val;
								}
								if (spec) {
									curB = fastEnd;
									writeVar(outSlot, fastV, wantR);
								} else curB = slow;
							}
							if (!spec) {
								var bRefsP2 = emitMirStep(JsOp.get_field, p, lc + sp, lc + sp - 1, via);
								var outTag = load(curB, I32, pTags.id, outSlot, 1, Opt.MFrame);
								var outOk = mf.newBlock();
								var bailAfter = makeBail(next, sp - 1, sp);
								if (wantR) {
									br(curB, cmp(curB, CEq, outTag, i32Const(curB, 0)), outOk, bailAfter);
									curB = outOk;
									writeVar(outSlot, load(curB, I64, bRefsP2, outSlot * 8, 8, Opt.MFrame), true);
								} else {
									br(curB, cmp(curB, CNe, outTag, i32Const(curB, 0)), outOk, bailAfter);
									curB = outOk;
									writeVar(outSlot, load(curB, F64, pNums.id, outSlot * 8, 8, Opt.MFrame), false);
								}
								if (fastEnd != null) {
									var join = mf.newBlock();
									jmp(fastEnd, join);
									var slowVals = [for (s in 0...outSlot + 1) s == outSlot || curIsRef[s] ? readVar(s) : -1];
									jmp(curB, join);
									curB = join;
									for (s in 0...outSlot) if (pre[s] >= 0 && curIsRef[s]) {
										var ph = emit(join, Phi, I64);
										ph.args = Vector.fromArrayCopy([pre[s], slowVals[s]]);
										writeVar(s, ph.id, true);
									}
									var ph = emit(join, Phi, wantR ? I64 : F64);
									ph.args = Vector.fromArrayCopy([fastV, slowVals[outSlot]]);
									writeVar(outSlot, ph.id, wantR);
								}
								}
						} else {
							var bail = makeBail(p, sp);
							var objV = readVar(lc + sp - 1);
							var r = emitGetFieldMir(curB, objV, ci, bail, !wantRefNext(next, sp, curIsRef));
							curB = r.blk;
							writeVar(lc + sp - 1, r.val, !r.isNum);
						}
					case JsOp.get_field2:
						var ci = code[p + 1];
						if ((body || !JitMem.isArm64()) && curIsRef[lc + sp - 1] && !flipped(b, p) && stringMethod(b, ci)) {
							// (a string's method: String.prototype's slot the site found it in, its shape as it was)
							var bail = makeBail(p, sp);
							var str = readVar(lc + sp - 1);
							curB = guardStr(curB, str, bail);
							var proto = ctxLoad(curB, CTX_STRING_PROTO);
							var shape = load(curB, I64, proto, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
							var protoShape = Builtins.StringProto.shape, idOk = mf.newBlock(), verOk = mf.newBlock();
							br(curB, cmp(curB, CEq, load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst), i32Const(curB, protoShape.id)), idOk, bail);
							br(idOk, cmp(idOk, CEq, load(idOk, I32, shape, JitRt.offShapeVersion, 4, Opt.MCallOnly), i32Const(idOk, protoShape.version)), verOk, bail);
							curB = verOk;
							var sl = (b.consts[ci] : Sites.Site).protoSlot;
							var v = if (sl < JsObject.INLINE) {
								load(curB, I64, proto, JitRt.offObjS0 + sl * 8, 8, Opt.MFieldAt + (sl & 7));
							} else {
								var arr = load(curB, I64, proto, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
								var data = load(curB, I64, arr, 8, 8, Opt.MHdr);
								load(curB, I64, data, (sl - JsObject.INLINE) * 8, 8, Opt.MElem);
							}
							writeVar(lc + sp, v, true);
							sp++;
						} else if (sitePolyProto.exists(ci)) {
							// (the receiver's shape picks the Found record, which says its prototype, the shapes' epoch and the
							// holder whose slot holds the method)
							var bail = makeBail(p, sp);
							var objV = readVar(lc + sp - 1);
							curB = guardJsObj(curB, objV, bail);
							var shape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
							var sid = load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst);
							var epochNow = load(curB, I32, load(curB, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst), 0, 4, Opt.MCallOnly);
							var protoNow = load(curB, I64, objV, JitRt.offObjProto, 8, Opt.MFieldAt + 2);
							var siteV = load(curB, I64, ctxLoad(curB, CTX_CONSTS), ci * 8, 8, Opt.MCallOnly);
							var fArr = load(curB, I64, siteV, JitRt.offSiteFound, 8, Opt.MCallOnly);
							var fLen = load(curB, I32, fArr, 0, 4, Opt.MCallOnly);
							var fData = load(curB, I64, fArr, 8, 8, Opt.MCallOnly);
							var done = mf.newBlock(), vals:Array<Int> = [];
							var poly = sitePolyProto.get(ci);
							for (n in 0...poly.length) {
								var a = poly[n];
								var hit = mf.newBlock(), miss = n < poly.length - 1 ? mf.newBlock() : bail;
								br(curB, cmp(curB, CEq, sid, i32Const(curB, a.sid)), hit, miss);
								var inB = mf.newBlock(), shapeOk = mf.newBlock(), kindOk = mf.newBlock(), epochOk = mf.newBlock(), protoOk = mf.newBlock(), slotOk = mf.newBlock();
								br(hit, cmp(hit, CULt, i32Const(hit, a.k), fLen), inB, miss);
								var fnd = load(inB, I64, fData, a.k * 8, 8, Opt.MCallOnly);
								br(inB, cmp(inB, CEq, load(inB, I64, fnd, JitRt.offFoundShape, 8, Opt.MCallOnly), shape), shapeOk, miss);
								br(shapeOk, cmp(shapeOk, CEq, load(shapeOk, I32, fnd, JitRt.offFoundKind, 4, Opt.MCallOnly), i32Const(shapeOk, Sites.Found.PROTO)), kindOk, miss);
								br(kindOk, cmp(kindOk, CEq, load(kindOk, I32, fnd, JitRt.offFoundEpoch, 4, Opt.MCallOnly), epochNow), epochOk, miss);
								br(epochOk, cmp(epochOk, CEq, load(epochOk, I64, fnd, JitRt.offFoundProto, 8, Opt.MCallOnly), protoNow), protoOk, miss);
								br(protoOk, cmp(protoOk, CEq, load(protoOk, I32, fnd, JitRt.offFoundSlot, 4, Opt.MCallOnly), i32Const(protoOk, a.slot)), slotOk, miss);
								var holder = load(slotOk, I64, fnd, JitRt.offFoundHolder, 8, Opt.MCallOnly);
								var v = if (a.slot < JsObject.INLINE) {
									load(slotOk, I64, holder, JitRt.offObjS0 + a.slot * 8, 8, Opt.MCallOnly);
								} else {
									var arr = load(slotOk, I64, holder, JitRt.offObjSlots, 8, Opt.MCallOnly);
									var data = load(slotOk, I64, arr, 8, 8, Opt.MHdr);
									load(slotOk, I64, data, (a.slot - JsObject.INLINE) * 8, 8, Opt.MCallOnly);
								}
								vals.push(v);
								jmp(slotOk, done);
								curB = miss;
							}
							var phiM = emit(done, Phi, I64);
							phiM.args = Vector.fromArrayCopy(vals);
							curB = done;
							writeVar(lc + sp, phiM.id, true);
							sp++;
						} else if (siteProto.exists(ci)) {
							var bail = makeBail(p, sp);
							var objV = readVar(lc + sp - 1);
							// Prototype method lookup: guard JsObject + site.protoShape + obj.proto + Shapes.epoch -> load protoHolder[protoSlot]!
							curB = guardJsObj(curB, objV, bail);
							var constsP = ctxLoad(curB, CTX_CONSTS);
							var siteP = load(curB, I64, constsP, ci * 8, 8, Opt.MCallOnly);
							var objShape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
							var pShape = load(curB, I64, siteP, JitRt.offSiteProtoShape, 8, Opt.MCallOnly);
							var shOk = mf.newBlock();
							// (or another shape the site found the key on a prototype for, not a dictionary's: one without it
							// as its own, as the cached one; the prototype and the epoch checked as for that)
							var alt:Array<Int> = [];
							for (fd in (b.consts[ci] : Sites.Site).found)
								if (fd.kind == Sites.Found.PROTO && !fd.shape.dict && alt.length < 4 && alt.indexOf(fd.shape.id) < 0) alt.push(fd.shape.id);
							if (alt.length < 2) br(curB, cmp(curB, CEq, objShape, pShape), shOk, bail)
							else {
								var other = mf.newBlock();
								br(curB, cmp(curB, CEq, objShape, pShape), shOk, other);
								var sid = load(other, I32, objShape, JitRt.offShapeId, 4, Opt.MConst);
								for (k in 0...alt.length) {
									var nextChk = k < alt.length - 1 ? mf.newBlock() : bail;
									br(other, cmp(other, CEq, sid, i32Const(other, alt[k])), shOk, nextChk);
									other = nextChk;
								}
							}
							curB = shOk;
							var objProto = load(curB, I64, objV, JitRt.offObjProto, 8, Opt.MFieldAt + 2);
							var pObj = load(curB, I64, siteP, JitRt.offSiteProtoObj, 8, Opt.MCallOnly);
							var prOk = mf.newBlock();
							br(curB, cmp(curB, CEq, objProto, pObj), prOk, bail);
							curB = prOk;
							var epPtr = load(curB, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst);
							var epCur = load(curB, I32, epPtr, 0, 4, Opt.MCallOnly);
							var epSite = load(curB, I32, siteP, JitRt.offSiteProtoEpoch, 4, Opt.MCallOnly);
							var epOk = mf.newBlock();
							br(curB, cmp(curB, CEq, epCur, epSite), epOk, bail);
							curB = epOk;
							var holder = load(curB, I64, siteP, JitRt.offSiteProtoHolder, 8, Opt.MCallOnly);
							var pSlot = load(curB, I32, siteP, JitRt.offSiteProtoSlot, 4, Opt.MCallOnly);
							var inlBlk = mf.newBlock(), ovfBlk = mf.newBlock(), joinP = mf.newBlock();
							br(curB, cmp(curB, CULt, pSlot, i32Const(curB, JsObject.INLINE)), inlBlk, ovfBlk);
							var pSlot64 = un(inlBlk, ZExt, I64, pSlot);
							var hSlotPtr = bin(inlBlk, Add, I64, holder, bin(inlBlk, Shl, I64, pSlot64, i64Const(inlBlk, 3)));
							var vInl = load(inlBlk, I64, hSlotPtr, JitRt.offObjS0, 8, Opt.MCallOnly);
							jmp(inlBlk, joinP);
							var ovfArr = load(ovfBlk, I64, holder, JitRt.offObjSlots, 8, Opt.MCallOnly);
							var ovfData = load(ovfBlk, I64, ovfArr, 8, 8, Opt.MHdr);
							var oi64 = un(ovfBlk, ZExt, I64, bin(ovfBlk, Sub, I32, pSlot, i32Const(ovfBlk, JsObject.INLINE)));
							var vOvf = load(ovfBlk, I64, ovfData, 0, 8, Opt.MCallOnly, false, oi64, 8);
							jmp(ovfBlk, joinP);
							var phiM = emit(joinP, Phi, I64);
							phiM.args = Vector.fromArrayCopy([vInl, vOvf]);
							curB = joinP;
							writeVar(lc + sp, phiM.id, true);
							sp++;
						} else if (siteShapes.exists(ci) || siteDom.exists(ci)) {
							var bail = makeBail(p, sp);
							var objV = readVar(lc + sp - 1);
							var r = emitGetFieldMir(curB, objV, ci, bail, !wantRefNext(next, sp + 1, curIsRef));
							curB = r.blk;
							writeVar(lc + sp, r.val, !r.isNum);
							sp++;
						} else {
							// (a body's: stubGetField, a number it finds a bail after)
							var stub = body && curIsRef[lc + sp - 1];
							// (a string's method, as the site last found it: stubGetFieldPrim, from the slot it is flushed to)
							var site:Dynamic = b.consts != null && ci < b.consts.length ? b.consts[ci] : null;
							var prim = stub && Std.isOfType(site, Sites.Site) && (site : Sites.Site).protoObj == Builtins.StringProto;
							var bRefsP2 = emitMirStep(JsOp.get_field2, p, lc + sp, lc + sp, prim ? [JitRt.RT_STUB_GET_FIELD_PRIM, 0, lc + sp - 1, ci, lc + sp, next] : stub ? [BODY_OBJ | JitRt.RT_STUB_GET_FIELD, 0, lc + sp - 1, ci, lc + sp, next] : null);
							// (its value of the kind its tag says, a bail after it where it is the other: a number's reference
							// slot holds whatever was there before)
							var wantR = stub || wantRefAfter(next, sp + 1, curIsRef);
							takeOut(lc + sp, bRefsP2, wantR, next, sp, sp + 1);
							sp++;
						}
						if (b.consts != null && ci >= 0 && ci < b.consts.length && Std.isOfType(b.consts[ci], Sites.Site)) {
							slotKey[lc + sp - 1] = (cast b.consts[ci] : Sites.Site).key;
						}
					case JsOp.get_var if (globalRead(b, code[p + 1]) != 0):
						// (checked against the epoch it was cached in: a binding made since, or another realm, moves it)
						var gk = globalRead(b, code[p + 1]), isNum = gk > 2;
						var bail = makeBail(p, sp);
						var rtP = load(curB, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst);
						var epP = load(curB, I64, rtP, JitRt.RT_RUN_LEX_EPOCH * 8, 8, Opt.MConst);
						var epOk = mf.newBlock();
						br(curB, cmp(curB, CEq, load(curB, I32, epP, 0, 4, Opt.MCallOnly), i32Const(curB, Run.lexEpoch)), epOk, bail);
						curB = epOk;
						var constsP = ctxLoad(curB, CTX_CONSTS);
						var gcP = load(curB, I64, constsP, code[p + 1] * 8, 8, Opt.MCallOnly);
						if (gk & 1 == 1) {
							var refObj = load(curB, I64, gcP, JitRt.offGcLex, 8, Opt.MCallOnly);
							var isN = load(curB, I32, refObj, JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
							var okBlk = mf.newBlock();
							br(curB, cmp(curB, isNum ? CNe : CEq, isN, i32Const(curB, 0)), okBlk, bail);
							curB = okBlk;
							writeVar(lc + sp, isNum ? load(curB, F64, refObj, JitRt.offRefN, 8, Opt.MFieldAt + 3) : load(curB, I64, refObj, JitRt.offRefV, 8, Opt.MFieldAt + 2), !isNum);
						} else {
							var g = load(curB, I64, gcP, JitRt.offGcObj, 8, Opt.MCallOnly);
							var nnBlk = mf.newBlock(), shapeOk = mf.newBlock(), verOk = mf.newBlock(), slotOk = mf.newBlock();
							br(curB, cmp(curB, CNe, g, i64Const(curB, 0)), nnBlk, bail);
							var shape = load(nnBlk, I64, g, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
							br(nnBlk, cmp(nnBlk, CEq, shape, load(nnBlk, I64, gcP, JitRt.offGcShape, 8, Opt.MCallOnly)), shapeOk, bail);
							var ver = load(shapeOk, I32, shape, JitRt.offShapeVersion, 4, Opt.MCallOnly);
							br(shapeOk, cmp(shapeOk, CEq, ver, load(shapeOk, I32, gcP, JitRt.offGcVersion, 4, Opt.MCallOnly)), verOk, bail);
							var sl = (b.consts[code[p + 1]] : helder.js.eval.Resolve.GlobalCache).slot;
							br(verOk, cmp(verOk, CEq, load(verOk, I32, gcP, JitRt.offGcSlot, 4, Opt.MCallOnly), i32Const(verOk, sl)), slotOk, bail);
							curB = slotOk;
							var v = if (sl < JsObject.INLINE) {
								load(curB, I64, g, JitRt.offObjS0 + sl * 8, 8, Opt.MFieldAt + (sl & 7));
							} else {
								var arr = load(curB, I64, g, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
								var data = load(curB, I64, arr, 8, 8, Opt.MHdr);
								load(curB, I64, data, (sl - JsObject.INLINE) * 8, 8, Opt.MElem);
							}
							if (isNum) {
								var ub = unboxNum(curB, v, bail);
								curB = ub.blk;
								v = ub.val;
							}
							writeVar(lc + sp, v, !isNum);
						}
						if ((body || !JitMem.isArm64()) && !isNum && gk == 2 && Lib.same(Run.global().getSlot((b.consts[code[p + 1]] : helder.js.eval.Resolve.GlobalCache).slot), Builtins.globals.get("Number")))
							slotKey[lc + sp] = "Number";
						sp++;
					case JsOp.call_method if ((body || !JitMem.isArm64()) && code[p + 1] == 1 && slotKey[lc + sp - 2] == "charCodeAt" && curIsRef[lc + sp - 3] && curIsRef[lc + sp - 2] && !curIsRef[lc + sp - 1] && !flipped(b, p) && !wantRefNext(next, sp - 2, curIsRef)):
						// (s.charCodeAt(i): the function charCodeAt by its fast number, i an index in a flat string s)
						var bail = makeBail(p, sp);
						var fnV = readVar(lc + sp - 2), fnNn = mf.newBlock(), isFn = mf.newBlock(), fastOk = mf.newBlock();
						br(curB, cmp(curB, CNe, fnV, i64Const(curB, 0)), fnNn, bail);
						var fti = un(fnNn, ZExt, I64, load(fnNn, I32, fnV, -8, 2, Opt.MConst));
						var ftf = load(fnNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, fti, 1);
						br(fnNn, cmp(fnNn, CNe, bin(fnNn, And, I32, ftf, i32Const(fnNn, 4)), i32Const(fnNn, 0)), isFn, bail);
						br(isFn, cmp(isFn, CEq, load(isFn, I32, fnV, JitRt.offFnFast, 4, Opt.MConst), i32Const(isFn, Run.CHAR_CODE_AT)), fastOk, bail);
						curB = fastOk;
						var str = readVar(lc + sp - 3);
						curB = guardStr(curB, str, bail);
						var idxF = readVar(lc + sp - 1);
						var idxI = un(curB, F2I, I32, idxF), exact = mf.newBlock(), inside = mf.newBlock();
						br(curB, cmp(curB, FEq, idxF, un(curB, I2F, F64, idxI)), exact, bail);
						br(exact, cmp(exact, CULt, idxI, load(exact, I32, str, 0, 4, Opt.MConst)), inside, bail);
						var one = mf.newBlock(), two = mf.newBlock(), join = mf.newBlock();
						var idx64 = un(inside, ZExt, I64, idxI);
						br(inside, cmp(inside, CEq, load(inside, I32, str, -8, 2, Opt.MConst), i32Const(inside, Types.T_STRING1)), one, two);
						var c1 = load(one, I32, str, 4, 1, Opt.MConst, false, idx64, 1);
						jmp(one, join);
						var c2 = load(two, I32, str, 4, 2, Opt.MConst, false, idx64, 2);
						jmp(two, join);
						var phi = emit(join, Phi, I32);
						phi.args = Vector.fromArrayCopy([c1, c2]);
						curB = join;
						sp -= 2;
						writeVar(lc + sp - 1, un(curB, I2F, F64, phi.id), false);
					case JsOp.call if ((body || !JitMem.isArm64()) && code[p + 1] == 1 && slotKey[lc + sp - 2] == "Number" && !flipped(b, p) && !wantRefNext(next, sp - 1, curIsRef)):
						// (Number(x) of a number or a boolean, the function the global Number was at the start)
						var bail = makeBail(p, sp);
						var fnOk = mf.newBlock();
						var numberFnV = body ? load(curB, I64, pRoots, SlotsJit.SH_NUMBER * 8, 8, Opt.MCallOnly) : load(curB, I64, pCtx.id, CTX_NUMBER_FN, 8, Opt.MCallOnly);
						br(curB, cmp(curB, CEq, readVar(lc + sp - 2), numberFnV), fnOk, bail);
						curB = fnOk;
						var x = readVar(lc + sp - 1);
						if (curIsRef[lc + sp - 1]) {
							var isT = cmp(curB, CEq, x, load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst));
							var isF = cmp(curB, CEq, x, load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst));
							var boolOk = mf.newBlock();
							br(curB, bin(curB, Or, I32, isT, isF), boolOk, bail);
							curB = boolOk;
							x = un(curB, I2F, F64, isT);
						}
						sp--;
						writeVar(lc + sp - 1, x, false);
					case JsOp.call | JsOp.call_method | JsOp.call_constructor | JsOp.array_from | JsOp.get_var:
						var argcCall = code[p + 1];
						var inlined = false;
						// Hardware Math.sqrt / Math.abs intrinsic (1-arg numeric call_method!)
						if (!body && op == JsOp.call_method && argcCall == 1 && curIsRef[lc + sp - 2] && !curIsRef[lc + sp - 1]) {
							var fk = slotKey[lc + sp - 2];
							if (fk == "sqrt" || fk == "abs") {
								if (gcOp < 0) gcOp = op;
								hasGcCall = true; // CTX_MATH_SQRT/ABS refreshed by MirJit.run (not in static mirLeafCtx)
								var bail = makeBail(p, sp);
								var fnV = readVar(lc + sp - 2);
								var argV = readVar(lc + sp - 1);
								var wantFn = load(curB, I64, pCtx.id, fk == "sqrt" ? CTX_MATH_SQRT : CTX_MATH_ABS, 8, Opt.MCallOnly);
								var okFn = mf.newBlock();
								br(curB, cmp(curB, CEq, fnV, wantFn), okFn, bail);
								curB = okFn;
								var res = un(curB, fk == "sqrt" ? FSqrt : FAbs, F64, argV);
								writeVar(lc + sp - 3, res, false);
								sp -= 2;
								inlinedCount++;
								inlined = true;
							}
						}
						if ((op == JsOp.call || op == JsOp.call_method) && b.callTargets != null) {
							var callee = b.callTargets.get(p);
							var fnSlot = lc + sp - argcCall - 1;
							if (callee != null && callee != Code.POLY_CALLEE && callee != b
								&& callee.code != null && callee.code.length > 0 && callee.code.length <= 64
								&& callee.funcKind == FuncKind.NORMAL && !callee.needArgs
								&& !callee.isClassConstructor && !callee.isDerivedClassConstructor
								&& callee.argCount == argcCall && callee.localCount <= 12 && callee.maxStack <= 12
								&& curIsRef[fnSlot]) {
								// Verify straight-line callee body (pure, or <= 2 numeric put_field writes and one put_var_ref, guards upfront)
								// (its bails the call's, made again by the interpreter: none after a write that is made where it is, a put_var_ref's;
								// a put_field's made at its return, after all of them, and no field of its key read after it)
								var ccode = callee.code;
								var canInl = true;
								var cp = 0;
								var cSiteShapes = new Map<Int, Array<Int>>();
								var cSiteSlots = new Map<Int, Array<Int>>();
								var cSiteIsNum = new Map<Int, Bool>();
								var cPutShapes = new Map<Int, Array<Int>>();
								var cPutSlots = new Map<Int, Array<Int>>();
								var cHasVarRef = false;
								var cWriteCount = 0, cPutKeys:Array<String> = [];
								var lastCop = -1;
								while (cp < ccode.length) {
									var cop = ccode[cp];
									if (cWriteCount > 0 && !(cop == JsOp.nop || cop == JsOp.push_num || cop == JsOp.push_this || cop == JsOp.get_loc || cop == JsOp.put_loc
										|| cop == JsOp.set_loc || cop == JsOp.drop || cop == JsOp.dup || cop == JsOp.swap || cop == JsOp.return_ || cop == JsOp.return_undef)) {
										canInl = false;
										break;
									}
									switch cop {
										case JsOp.set_loc_uninitialized | JsOp.nop | JsOp.push_num | JsOp.push_this
											| JsOp.get_loc | JsOp.get_loc_check | JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init
											| JsOp.set_loc | JsOp.drop | JsOp.dup | JsOp.swap
											| JsOp.add | JsOp.sub | JsOp.mul | JsOp.div | JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec
											| JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr | JsOp.not
											| JsOp.inc_loc | JsOp.dec_loc | JsOp.add_loc_loc | JsOp.get_loc_add_num | JsOp.get_loc_sub_num
											| JsOp.get_length | JsOp.get_loc_length | JsOp.return_ | JsOp.return_undef:
										case JsOp.get_var_ref | JsOp.get_var_ref_check:
											cHasVarRef = true;
										case JsOp.put_var_ref | JsOp.put_var_ref_check | JsOp.set_var_ref | JsOp.inc_var_ref:
											cHasVarRef = true;
											cWriteCount++;
										case JsOp.get_field | JsOp.get_loc_field | JsOp.get_this_field:
											var cci = cop == JsOp.get_loc_field ? ccode[cp + 2] : ccode[cp + 1];
											if (cPutKeys.length > 0 && (callee.consts == null || cci < 0 || cci >= callee.consts.length || !Std.isOfType(callee.consts[cci], Sites.Site)
												|| cPutKeys.indexOf((cast callee.consts[cci] : Sites.Site).key) >= 0)) { canInl = false; break; }
											if (!cSiteShapes.exists(cci)) {
												if (callee.consts == null || cci < 0 || cci >= callee.consts.length || !Std.isOfType(callee.consts[cci], Sites.Site)) {
													canInl = false; break;
												}
												var cs:Sites.Site = cast callee.consts[cci];
												var csids:Array<Int> = [], csls:Array<Int> = [];
												var cAllNum = true;
												var cfi = cs.found.length;
												while (--cfi >= 0) {
													var cfd = cs.found[cfi];
													if ((cfd.kind == Sites.Found.OWN || cfd.kind == Sites.Found.SET) && !cfd.shape.dict) {
														if (csids.length < 6 && csids.indexOf(cfd.shape.id) < 0) {
															csids.push(cfd.shape.id); csls.push(cfd.slot);
															if (!cfd.hasNum) cAllNum = false;
														}
													}
												}
												if (cs.ownShape != Shapes.none && !cs.ownShape.dict) {
													if (csids.length < 6 && csids.indexOf(cs.ownShape.id) < 0) {
														csids.push(cs.ownShape.id); csls.push(cs.ownSlot);
														if (csids.length == 1) cAllNum = false;
													}
												}
												if (csids.length == 0) { canInl = false; break; }
												cSiteShapes.set(cci, csids); cSiteSlots.set(cci, csls); cSiteIsNum.set(cci, cAllNum);
											}
										case JsOp.put_field:
											if (cPutKeys.length >= 2) { canInl = false; break; }
											// Only inline put_field when preceded by a numeric op (add/sub/mul/div/inc/dec/push_num) so ref puts never bail mid-callee!
											if (cp < 1 || !(lastCop == JsOp.add || lastCop == JsOp.sub || lastCop == JsOp.mul || lastCop == JsOp.div || lastCop == JsOp.inc || lastCop == JsOp.dec || lastCop == JsOp.push_num)) {
												canInl = false; break;
											}
											var cci = ccode[cp + 1];
											if (callee.consts == null || cci < 0 || cci >= callee.consts.length || !Std.isOfType(callee.consts[cci], Sites.Site)) {
												canInl = false; break;
											}
											cPutKeys.push((cast callee.consts[cci] : Sites.Site).key);
											if (!cPutShapes.exists(cci)) {
												var cs:Sites.Site = cast callee.consts[cci];
												var csids:Array<Int> = [], csls:Array<Int> = [];
												var cfi = cs.found.length;
												while (--cfi >= 0) {
													var cfd = cs.found[cfi];
													if (cfd.kind == Sites.Found.SET && !cfd.shape.dict) {
														if (csids.length < 6 && csids.indexOf(cfd.shape.id) < 0) {
															csids.push(cfd.shape.id); csls.push(cfd.slot);
														}
													}
												}
												if (csids.length == 0) { canInl = false; break; }
												cPutShapes.set(cci, csids); cPutSlots.set(cci, csls);
											}
										case _:
											canInl = false; break;
									}
									lastCop = cop;
									cp += 1 + JsOp.SIZE[cop];
								}
								if (canInl) {
									var bail = makeBail(p, sp);
									// Guard callee identity: fn is non-null JsFunction, fn.code.code.mirId == callee.mirId!
									var fnV = readVar(fnSlot);
									var fnNn = mf.newBlock();
									br(curB, cmp(curB, CNe, fnV, i64Const(curB, 0)), fnNn, bail);
									var fnTi = un(fnNn, ZExt, I64, load(fnNn, I32, fnV, -8, 2, Opt.MConst));
									var fnTf = load(fnNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, fnTi, 1);
									var isFnBlk = mf.newBlock();
									br(fnNn, cmp(fnNn, CNe, bin(fnNn, And, I32, fnTf, i32Const(fnNn, 4)), i32Const(fnNn, 0)), isFnBlk, bail);
									var ccP = load(isFnBlk, I64, fnV, JitRt.offFnCode, 8, Opt.MConst);
									var ccOk = mf.newBlock();
									br(isFnBlk, cmp(isFnBlk, CNe, ccP, i64Const(isFnBlk, 0)), ccOk, bail);
									var cbP = load(ccOk, I64, ccP, JitRt.offClosureCode, 8, Opt.MConst);
									var mid = load(ccOk, I32, cbP, JitRt.offCodeMirId, 4, Opt.MConst);
									var idOk = mf.newBlock();
									br(ccOk, cmp(ccOk, CEq, mid, i32Const(ccOk, callee.ensureMirId())), idOk, bail);
									curB = idOk;
									var cRefsP = cHasVarRef ? load(curB, I64, ccP, JitRt.offClosureRefs, 8, Opt.MCallOnly) : -1;
									// (its field writes' addresses and values, stored at its return)
									var cPending:Array<{at:Int, v:Int}> = [];

									// Inline straight-line callee body directly into curB!
									var cLoc = new Vector<Int>(callee.localCount);
									var cLocRef = new Vector<Bool>(callee.localCount);
									var cStk = new Vector<Int>(callee.maxStack + 2);
									var cStkRef = new Vector<Bool>(callee.maxStack + 2);
									var argBase = lc + sp - argcCall;
									for (ai in 0...argcCall) {
										cLoc[ai] = readVar(argBase + ai);
										cLocRef[ai] = curIsRef[argBase + ai];
									}
									for (ai in argcCall...callee.localCount) { cLoc[ai] = zeroF; cLocRef[ai] = false; }
									var cSelf = op == JsOp.call_method ? readVar(argBase - 2) : zeroP;
									var csp = 0;
									var retVal = zeroF;
									var retIsRef = false;
									cp = 0;
									while (cp < ccode.length) {
										var cop = ccode[cp];
										var cnext = cp + 1 + JsOp.SIZE[cop];
										switch cop {
											case JsOp.set_loc_uninitialized | JsOp.nop:
											case JsOp.push_num:
												cStk[csp] = f64Const(curB, callee.numConsts[ccode[cp + 1]]); cStkRef[csp] = false; csp++;
											case JsOp.push_this:
												cStk[csp] = cSelf; cStkRef[csp] = true; csp++;
											case JsOp.get_loc | JsOp.get_loc_check:
												var cs = ccode[cp + 1]; cStk[csp] = cLoc[cs]; cStkRef[csp] = cLocRef[cs]; csp++;
											case JsOp.put_loc | JsOp.put_loc_check | JsOp.put_loc_check_init:
												csp--; var cs = ccode[cp + 1]; cLoc[cs] = cStk[csp]; cLocRef[cs] = cStkRef[csp];
											case JsOp.set_loc:
												var cs = ccode[cp + 1]; cLoc[cs] = cStk[csp - 1]; cLocRef[cs] = cStkRef[csp - 1];
											case JsOp.drop: csp--;
											case JsOp.dup: cStk[csp] = cStk[csp - 1]; cStkRef[csp] = cStkRef[csp - 1]; csp++;
											case JsOp.swap:
												var tv = cStk[csp - 2], tr = cStkRef[csp - 2];
												cStk[csp - 2] = cStk[csp - 1]; cStkRef[csp - 2] = cStkRef[csp - 1];
												cStk[csp - 1] = tv; cStkRef[csp - 1] = tr;
											case JsOp.add | JsOp.sub | JsOp.mul | JsOp.div:
												var ca = cStk[csp - 2], cb = cStk[csp - 1];
												if (cStkRef[csp - 2]) { var ub = unboxNum(curB, ca, bail); curB = ub.blk; ca = ub.val; }
												if (cStkRef[csp - 1]) { var ub = unboxNum(curB, cb, bail); curB = ub.blk; cb = ub.val; }
												csp--;
												var fop:Op = cop == JsOp.add ? FAdd : (cop == JsOp.sub ? FSub : (cop == JsOp.mul ? FMul : FDiv));
												cStk[csp - 1] = bin(curB, fop, F64, ca, cb); cStkRef[csp - 1] = false;
											case JsOp.get_var_ref | JsOp.get_var_ref_check:
												var refObj = load(curB, I64, cRefsP, ccode[cp + 1] * 8, 8, Opt.MCallOnly);
												var isN = load(curB, I32, refObj, JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
												var okR = mf.newBlock();
												br(curB, cmp(curB, CNe, isN, i32Const(curB, 0)), okR, bail);
												curB = okR;
												cStk[csp] = load(curB, F64, refObj, JitRt.offRefN, 8, Opt.MFieldAt + 3);
												cStkRef[csp] = false;
												csp++;
											case JsOp.put_var_ref | JsOp.put_var_ref_check | JsOp.set_var_ref:
												var refObj = load(curB, I64, cRefsP, ccode[cp + 1] * 8, 8, Opt.MCallOnly);
												var cv = cStk[csp - 1];
												if (cStkRef[csp - 1]) { var ub = unboxNum(curB, cv, bail); curB = ub.blk; cv = ub.val; }
												store(curB, refObj, cv, JitRt.offRefN, 8, Opt.MFieldAt + 3);
												store(curB, refObj, i32Const(curB, 1), JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
												if (cop != JsOp.set_var_ref) csp--;
											case JsOp.inc_var_ref:
												var refObj = load(curB, I64, cRefsP, ccode[cp + 1] * 8, 8, Opt.MCallOnly);
												var isN = load(curB, I32, refObj, JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
												var okR = mf.newBlock();
												br(curB, cmp(curB, CNe, isN, i32Const(curB, 0)), okR, bail);
												curB = okR;
												var nv = bin(curB, FAdd, F64, load(curB, F64, refObj, JitRt.offRefN, 8, Opt.MFieldAt + 3), f64Const(curB, 1.0));
												store(curB, refObj, nv, JitRt.offRefN, 8, Opt.MFieldAt + 3);
											case JsOp.neg: cStk[csp - 1] = un(curB, FNeg, F64, cStk[csp - 1]); cStkRef[csp - 1] = false;
											case JsOp.plus:
											case JsOp.inc: cStk[csp - 1] = bin(curB, FAdd, F64, cStk[csp - 1], f64Const(curB, 1.0)); cStkRef[csp - 1] = false;
											case JsOp.dec: cStk[csp - 1] = bin(curB, FSub, F64, cStk[csp - 1], f64Const(curB, 1.0)); cStkRef[csp - 1] = false;
											case JsOp.inc_loc: var cs = ccode[cp + 1]; cLoc[cs] = bin(curB, FAdd, F64, cLoc[cs], f64Const(curB, 1.0)); cLocRef[cs] = false;
											case JsOp.dec_loc: var cs = ccode[cp + 1]; cLoc[cs] = bin(curB, FSub, F64, cLoc[cs], f64Const(curB, 1.0)); cLocRef[cs] = false;
											case JsOp.add_loc_loc: var cd = ccode[cp + 1], cs = ccode[cp + 2]; cLoc[cd] = bin(curB, FAdd, F64, cLoc[cd], cLoc[cs]); cLocRef[cd] = false;
											case JsOp.get_loc_add_num: cStk[csp] = bin(curB, FAdd, F64, cLoc[ccode[cp + 1]], f64Const(curB, callee.numConsts[ccode[cp + 2]])); cStkRef[csp] = false; csp++;
											case JsOp.get_loc_sub_num: cStk[csp] = bin(curB, FSub, F64, cLoc[ccode[cp + 1]], f64Const(curB, callee.numConsts[ccode[cp + 2]])); cStkRef[csp] = false; csp++;
											case JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr:
												var ca = toI32(cStk[csp - 2], bail);
												var cb = toI32(cStk[csp - 1], bail);
												csp--;
												var mop:Op = cop == JsOp.and ? And : (cop == JsOp.or ? Or : (cop == JsOp.xor ? Xor : (cop == JsOp.shl ? Shl : (cop == JsOp.sar ? Sar : Shr))));
												var ir = bin(curB, mop, I32, ca, cb);
												cStk[csp - 1] = cop == JsOp.shr ? un(curB, I2F, F64, un(curB, ZExt, I64, ir)) : un(curB, I2F, F64, ir);
												cStkRef[csp - 1] = false;
											case JsOp.not:
												var ci32 = toI32(cStk[csp - 1], bail);
												cStk[csp - 1] = un(curB, I2F, F64, un(curB, Not, I32, ci32));
												cStkRef[csp - 1] = false;
											case JsOp.get_field | JsOp.get_loc_field | JsOp.get_this_field:
												var cObjV = cop == JsOp.get_this_field ? cSelf : (cop == JsOp.get_loc_field ? cLoc[ccode[cp + 1]] : cStk[csp - 1]);
												var cci = cop == JsOp.get_loc_field ? ccode[cp + 2] : ccode[cp + 1];
												curB = guardJsObj(curB, cObjV, bail);
												var csh = load(curB, I64, cObjV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
												var csid = load(curB, I32, csh, JitRt.offShapeId, 4, Opt.MConst);
												var csids = cSiteShapes.get(cci), csls = cSiteSlots.get(cci);
												var cRaw:Int;
												if (csids.length == 1) {
													var ch = mf.newBlock();
													br(curB, cmp(curB, CEq, csid, i32Const(curB, csids[0])), ch, bail);
													curB = ch;
													var sl = csls[0];
													cRaw = sl < JsObject.INLINE ? load(curB, I64, cObjV, JitRt.offObjS0 + sl * 8, 8, Opt.MFieldAt + (sl & 7))
														: load(curB, I64, load(curB, I64, load(curB, I64, cObjV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6), 8, 8, Opt.MHdr), (sl - JsObject.INLINE) * 8, 8, Opt.MElem);
												} else {
													var cj = mf.newBlock();
													var cpa:Array<Int> = [];
													for (k in 0...csids.length) {
														var ch = mf.newBlock();
														var cn = k < csids.length - 1 ? mf.newBlock() : bail;
														br(curB, cmp(curB, CEq, csid, i32Const(curB, csids[k])), ch, cn);
														var sl = csls[k];
														var rv = sl < JsObject.INLINE ? load(ch, I64, cObjV, JitRt.offObjS0 + sl * 8, 8, Opt.MFieldAt + (sl & 7))
															: load(ch, I64, load(ch, I64, load(ch, I64, cObjV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6), 8, 8, Opt.MHdr), (sl - JsObject.INLINE) * 8, 8, Opt.MElem);
														jmp(ch, cj);
														cpa.push(rv);
														curB = cn;
													}
													var cphi = emit(cj, Phi, I64);
													cphi.args = Vector.fromArrayCopy(cpa);
													curB = cj;
													cRaw = cphi.id;
												}
												var cOutV = cRaw, cOutRef = true;
												if (cSiteIsNum.get(cci) == true) {
													var ub = unboxNum(curB, cRaw, bail);
													curB = ub.blk; cOutV = ub.val; cOutRef = false;
												}
												if (cop == JsOp.get_field) { cStk[csp - 1] = cOutV; cStkRef[csp - 1] = cOutRef; }
												else { cStk[csp] = cOutV; cStkRef[csp] = cOutRef; csp++; }
											case JsOp.put_field:
												// Inlined numeric put_field: match shape -> small-int 0-alloc fast path OR young-gen BoxFloat!
												var cObjV = cStk[csp - 2], cValV = cStk[csp - 1];
												if (cStkRef[csp - 1]) { var ub = unboxNum(curB, cValV, bail); curB = ub.blk; cValV = ub.val; }
												csp -= 2;
												var cci = ccode[cp + 1];
												curB = guardJsObj(curB, cObjV, bail);
												var csh = load(curB, I64, cObjV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
												var csid = load(curB, I32, csh, JitRt.offShapeId, 4, Opt.MConst);
												var csids = cPutShapes.get(cci), csls = cPutSlots.get(cci);
												var cSlBlk = mf.newBlock();
												var cSlArgs:Array<Int> = [];
												for (k in 0...csids.length) {
													var ch = mf.newBlock();
													var cn = k < csids.length - 1 ? mf.newBlock() : bail;
													br(curB, cmp(curB, CEq, csid, i32Const(curB, csids[k])), ch, cn);
													cSlArgs.push(i32Const(ch, csls[k]));
													jmp(ch, cSlBlk);
													curB = cn;
												}
												var cSlVal:Int;
												if (csids.length == 1) cSlVal = cSlArgs[0]
												else {
													var phiCS = emit(cSlBlk, Phi, I32);
													phiCS.args = Vector.fromArrayCopy(cSlArgs);
													cSlVal = phiCS.id;
												}
												curB = cSlBlk;
												var cFltBlk = mf.newBlock(), cStoreBlk = mf.newBlock(), cPutJoin = mf.newBlock();
												var cBoxTg = tagOn("box");
												var cvi = un(curB, F2I, I32, cValV);
												var cvback = un(curB, I2F, F64, cvi);
												var cExact = mf.newBlock();
												br(curB, cmp(curB, FEq, cValV, cvback), cExact, cFltBlk);
												var cNotNZ = mf.newBlock(), cChkZ = mf.newBlock();
												br(cExact, cmp(cExact, CNe, cvi, i32Const(cExact, 0)), cNotNZ, cChkZ);
												br(cChkZ, cmp(cChkZ, CEq, un(cChkZ, FToBits, I64, cValV), i64Const(cChkZ, 0)), cNotNZ, cFltBlk);
												var cSh = bin(cNotNZ, Add, I32, cvi, i32Const(cNotNZ, 128));
												var cInR = mf.newBlock();
												br(cNotNZ, cmp(cNotNZ, CULt, cSh, i32Const(cNotNZ, 1152)), cInR, cFltBlk);
												var cSmBase = load(cInR, I64, pCtx.id, CTX_SMALL_INTS, 8, Opt.MConst);
												var cSmOff = bin(cInR, Add, I64, bin(cInR, Shl, I64, un(cInR, ZExt, I64, cSh), i64Const(cInR, 4)), i64Const(cInR, 8));
												var cSmBox = bin(cInR, Add, I64, cSmBase, cSmOff);
												jmp(cInR, cStoreBlk);
												// Young-gen BoxFloat bump alloc (zero call when target is young!)
												var cYTls = load(cFltBlk, I64, pCtx.id, CTX_YOUNG_TLS, 8, Opt.MConst);
												var cHasTls = mf.newBlock();
												br(cFltBlk, cmp(cFltBlk, CNe, cYTls, i64Const(cFltBlk, 0)), cHasTls, bail);
												var cYs = load(cHasTls, I64, load(cHasTls, I64, pCtx.id, CTX_YOUNG_START_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly);
												var cYsz = bin(cHasTls, Sub, I64, load(cHasTls, I64, load(cHasTls, I64, pCtx.id, CTX_YOUNG_END_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly), cYs);
												var cObjY = mf.newBlock();
												br(cHasTls, cmp(cHasTls, CULt, bin(cHasTls, Sub, I64, cObjV, cYs), cYsz), cObjY, bail);
												var cYCur = load(cObjY, I64, cYTls, 0, 8, Opt.MFrame);
												var cYLim = load(cObjY, I64, cYTls, 8, 8, Opt.MFrame);
												var cYNxt = bin(cObjY, Add, I64, cYCur, i64Const(cObjY, 16));
												var cRoom = mf.newBlock();
												br(cObjY, cmp(cObjY, CULe, cYNxt, cYLim), cRoom, bail);
												store(cRoom, cYTls, cYNxt, 0, 8, Opt.MFrame);
												store(cRoom, cYCur, i64Const(cRoom, (1 << 16) | Types.T_BOXFLOAT), 0, 8, Opt.MFrame);
												var cFltBox = bin(cRoom, Add, I64, cYCur, i64Const(cRoom, 8));
												store(cRoom, cFltBox, cValV, 0, 8, Opt.MFrame);
												jmp(cRoom, cStoreBlk);
												var cPhiB = emit(cStoreBlk, Phi, I64);
												cPhiB.args = Vector.fromArrayCopy([cSmBox, cFltBox]);
												var cBox = cPhiB.id;
												tagOff(cBoxTg);
												var cInl = mf.newBlock(), cOvf = mf.newBlock();
												br(cStoreBlk, cmp(cStoreBlk, CULt, cSlVal, i32Const(cStoreBlk, JsObject.INLINE)), cInl, cOvf);
												var cInlP = bin(cInl, Add, I64, cObjV, bin(cInl, Shl, I64, un(cInl, ZExt, I64, cSlVal), i64Const(cInl, 3)));
												var cInlAt = bin(cInl, Add, I64, cInlP, i64Const(cInl, JitRt.offObjS0));
												jmp(cInl, cPutJoin);
												var cArr = load(cOvf, I64, cObjV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
												var cArrNn = mf.newBlock(), cInB = mf.newBlock(), cWbOk = mf.newBlock(), cChkDY = mf.newBlock();
												br(cOvf, cmp(cOvf, CNe, cArr, i64Const(cOvf, 0)), cArrNn, bail);
												var cOi = bin(cArrNn, Sub, I32, cSlVal, i32Const(cArrNn, JsObject.INLINE));
												br(cArrNn, cmp(cArrNn, CULt, cOi, load(cArrNn, I32, cArr, 0, 4, Opt.MHdr)), cInB, bail);
												var cData = load(cInB, I64, cArr, 8, 8, Opt.MHdr);
												var cYs2 = load(cInB, I64, load(cInB, I64, pCtx.id, CTX_YOUNG_START_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly);
												var cYsz2 = bin(cInB, Sub, I64, load(cInB, I64, load(cInB, I64, pCtx.id, CTX_YOUNG_END_AT, 8, Opt.MConst), 0, 8, Opt.MCallOnly), cYs2);
												br(cInB, cmp(cInB, CUGe, bin(cInB, Sub, I64, cBox, cYs2), cYsz2), cWbOk, cChkDY);
												br(cChkDY, cmp(cChkDY, CULt, bin(cChkDY, Sub, I64, cData, cYs2), cYsz2), cWbOk, bail);
												var cOvfAt = bin(cWbOk, Add, I64, cData, bin(cWbOk, Shl, I64, un(cWbOk, ZExt, I64, cOi), i64Const(cWbOk, 3)));
												jmp(cWbOk, cPutJoin);
												curB = cPutJoin;
												var cAt = emit(curB, Phi, I64);
												cAt.args = Vector.fromArrayCopy([cInlAt, cOvfAt]);
												cPending.push({at: cAt.id, v: cBox});
											case JsOp.get_length | JsOp.get_loc_length:
												var cArrV = cop == JsOp.get_loc_length ? cLoc[ccode[cp + 1]] : cStk[csp - 1];
												var cnn = mf.newBlock();
												br(curB, cmp(curB, CNe, cArrV, i64Const(curB, 0)), cnn, bail);
												var clen = load(cnn, F64, cArrV, JitRt.offArrLen, 8, Opt.MHdr);
												curB = cnn;
												if (cop == JsOp.get_loc_length) { cStk[csp] = clen; cStkRef[csp] = false; csp++; }
												else { cStk[csp - 1] = clen; cStkRef[csp - 1] = false; }
											case JsOp.return_:
												csp--; retVal = cStk[csp]; retIsRef = cStkRef[csp]; break;
											case JsOp.return_undef:
												retVal = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst); retIsRef = true; break;
											case _:
										}
										cp = cnext;
									}
									// (no bail past here: the writes made once; any field's, as their slots are known only now)
									for (w in cPending) store(curB, w.at, w.v, 0, 8, Opt.MOther);
									var dstSlot = op == JsOp.call ? argBase - 1 : argBase - 2;
									var retSp = dstSlot - lc;
									writeVar(dstSlot, retVal, retIsRef);
									sp = retSp + 1;
									inlinedCount++;
									inlined = true;
								}
							}
						}
						if (!inlined && (op == JsOp.call || op == JsOp.call_method) && b.callTargets != null) {
							var callee = b.callTargets.get(p);
							var fnSlot = lc + sp - argcCall - 1;
							var known = callee != null && callee != Code.POLY_CALLEE && callee != b;
							// (a leaf's MIR, slots code's or MirTier's; its code kept as long as the process, so a caller holding its
							// entry calls correct code after the callee dropped it)
							var calleeMir:Null<MirCompiled> = !known ? null : callee.jitState == 5 ? (cast callee.jitEntry : SlotsJit.SlotsCompiled).mir : callee.jitState == 7 || callee.jitState == -2 ? MirTier.mirOf(callee) : null;
							// (a body has two contexts: its own and one for a leaf that calls none)
							if (calleeMir != null && calleeMir.isLeaf && calleeMir.depth < (body ? 0 : MAX_LEAF_DEPTH) && callee.argCount == argcCall
								&& lc + sp + calleeMir.totalSlots <= 128 && curIsRef[fnSlot]
								&& (op == JsOp.call || curIsRef[lc + sp - argcCall - 2])) {
								// Direct MIR->MIR call to a GC-free leaf MirCompiled callee (ZERO Frame, ZERO mir_call!)
								var bail = makeBail(p, sp);
								var fnV = readVar(fnSlot);
								var fnNn = mf.newBlock();
								br(curB, cmp(curB, CNe, fnV, i64Const(curB, 0)), fnNn, bail);
								var fnTi = un(fnNn, ZExt, I64, load(fnNn, I32, fnV, -8, 2, Opt.MConst));
								var fnTf = load(fnNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, fnTi, 1);
								var isFnBlk = mf.newBlock();
								br(fnNn, cmp(fnNn, CNe, bin(fnNn, And, I32, fnTf, i32Const(fnNn, 4)), i32Const(fnNn, 0)), isFnBlk, bail);
								var ccP = load(isFnBlk, I64, fnV, JitRt.offFnCode, 8, Opt.MConst);
								var ccOk = mf.newBlock();
								br(isFnBlk, cmp(isFnBlk, CNe, ccP, i64Const(isFnBlk, 0)), ccOk, bail);
								var cbP = load(ccOk, I64, ccP, JitRt.offClosureCode, 8, Opt.MConst);
								var mid = load(ccOk, I32, cbP, JitRt.offCodeMirId, 4, Opt.MConst);
								var idOk = mf.newBlock();
								br(ccOk, cmp(ccOk, CEq, mid, i32Const(ccOk, callee.ensureMirId())), idOk, bail);
								curB = idOk;

								var subOff = lc + sp;
								var bRefsP = ctxLoad(curB, CTX_BAIL_REFS);
								var subRefs = bin(curB, Add, I64, bRefsP, i64Const(curB, subOff * 8));
								var subNums = bin(curB, Add, I64, pNums.id, i64Const(curB, subOff * 8));
								var subTags = bin(curB, Add, I64, pTags.id, i64Const(curB, subOff));
								var argBase = lc + sp - argcCall;
								var cZeroB = i32Const(curB, 0);
								var cOneB = i32Const(curB, 1);
								for (ai in 0...argcCall) {
									var av = readVar(argBase + ai);
									if (curIsRef[argBase + ai]) {
										store(curB, subRefs, av, ai * 8, 8, Opt.MFrame);
										store(curB, subTags, cZeroB, ai, 1, Opt.MFrame);
									} else {
										store(curB, subNums, av, ai * 8, 8, Opt.MFrame);
										store(curB, subTags, cOneB, ai, 1, Opt.MFrame);
									}
								}
								var childCtx = bin(curB, Add, I64, pCtx.id, i64Const(curB, CTX_STRIDE));
								var cSelfV = op == JsOp.call_method ? readVar(argBase - 2) : i64Const(curB, 0);
								store(curB, childCtx, cSelfV, CTX_SELF, 8, Opt.MFrame);
								store(curB, childCtx, load(curB, I64, ccP, JitRt.offClosureRefs, 8, Opt.MCallOnly), CTX_CC_REFS, 8, Opt.MFrame);
								store(curB, childCtx, load(curB, I64, pCtx.id, CTX_YOUNG_START, 8, Opt.MCallOnly), CTX_YOUNG_START, 8, Opt.MFrame);
								store(curB, childCtx, load(curB, I64, pCtx.id, CTX_YOUNG_SIZE, 8, Opt.MCallOnly), CTX_YOUNG_SIZE, 8, Opt.MFrame);
								store(curB, childCtx, load(curB, I64, cbP, JitRt.offCodeConsts, 8, Opt.MCallOnly), CTX_CONSTS, 8, Opt.MFrame);
								store(curB, childCtx, ctxLoad(curB, CTX_OBJECT_PROTO), CTX_OBJECT_PROTO, 8, Opt.MFrame);
								store(curB, childCtx, ctxLoad(curB, CTX_SHAPE_OBJECT), CTX_SHAPE_OBJECT, 8, Opt.MFrame);
								store(curB, childCtx, ctxLoad(curB, CTX_STRING_PROTO), CTX_STRING_PROTO, 8, Opt.MFrame);
								store(curB, childCtx, ctxLoad(curB, CTX_REALM), CTX_REALM, 8, Opt.MFrame);
								store(curB, childCtx, ctxLoad(curB, CTX_NUMBER_FN), CTX_NUMBER_FN, 8, Opt.MFrame);
								var entryI64 = calleeMir.entry.toI64();
								var ncI64 = calleeMir.numConsts.toI64();
								var entryPtrV = i64Const2(curB, entryI64.toInt(), (entryI64 >>> 32).toInt());
								var ncPtrV = i64Const2(curB, ncI64.toInt(), (ncI64 >>> 32).toInt());
								var dCall = emit(curB, Call, I64);
								dCall.a = entryPtrV;
								dCall.args = Vector.fromArrayCopy([subRefs, subNums, subTags, ncPtrV, childCtx]);
								dCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64]);
								var st = dCall.id;
								var dstSlot = op == JsOp.call ? argBase - 1 : argBase - 2;
								var retSp = dstSlot - lc;
								sp = retSp + 1;
								// (st < 0: the leaf bailed before any effect, the call made again by the interpreter; else it ran, st 0 its
								// number in its slot 0, 1 undefined, 2 null, more a reference: never made again)
								var ran = mf.newBlock();
								br(curB, cmp(curB, CLt, st, i64Const(curB, 0)), bail, ran);
								curB = ran;
								function refOf(blk:MBlock):Int {
									var r1 = select(blk, I64, cmp(blk, CEq, st, i64Const(blk, 2)), i64Const(blk, 0), st);
									return select(blk, I64, cmp(blk, CEq, st, i64Const(blk, 1)), load(blk, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst), r1);
								}
								if (next < len && code[next] == JsOp.return_ && !isHeader[next] && !body) {
									// (returned at once: as the leaf returned it, either kind)
									var numRet = mf.newBlock(), refRet = mf.newBlock();
									br(curB, cmp(curB, CEq, st, i64Const(curB, 0)), numRet, refRet);
									store(numRet, pNums.id, load(numRet, F64, subNums, 0, 8, Opt.MFrame), 0, 8, Opt.MFrame);
									ret(numRet, i64Const(numRet, 0));
									ret(refRet, st);
									sp = retSp;
									terminated = true;
								} else {
									// (the other kind: put where a call's result goes, a bail after the call, which teaches it)
									var wantRetRef = wantRefAfter(next, sp, curIsRef);
									var okRet = mf.newBlock(), other = mf.newBlock();
									other.cold = true;
									var isNum = cmp(curB, CEq, st, i64Const(curB, 0));
									if (wantRetRef) br(curB, isNum, other, okRet) else br(curB, isNum, okRet, other);
									if (wantRetRef) {
										store(other, pNums.id, load(other, F64, subNums, 0, 8, Opt.MFrame), dstSlot * 8, 8, Opt.MFrame);
										store(other, pTags.id, i32Const(other, 1), dstSlot, 1, Opt.MFrame);
									} else {
										store(other, bRefsP, refOf(other), dstSlot * 8, 8, Opt.MFrame);
										store(other, pTags.id, i32Const(other, 0), dstSlot, 1, Opt.MFrame);
									}
									jmp(other, makeBail(next, retSp, retSp + 1));
									curB = okRet;
									if (wantRetRef) writeVar(dstSlot, refOf(curB), true)
									else writeVar(dstSlot, load(curB, F64, subNums, 0, 8, Opt.MFrame), false);
								}
								directCallCount++;
								if (calleeMir.depth + 1 > callDepth) callDepth = calleeMir.depth + 1;
								inlined = true;
							}
						}
						if (!inlined) {
						hasGcCall = true;
						if (gcOp < 0) gcOp = op;
						var callKind = op == JsOp.call ? 0 : (op == JsOp.call_method ? 1 : (op == JsOp.call_constructor ? 2 : (op == JsOp.array_from ? 3 : 4)));
						var argStartSlot = op == JsOp.get_var ? lc + sp : lc + sp - argcCall;
						// (run's call to code MirJit compiled that calls out, called as compiled: entered directly, the arguments
						// in place, its Frame made only where it calls out or bails (mir_call, mir_dnl_bail); strict, or an
						// arrow called as a function, for the this it has)
						var dnlCallee:Null<Code> = DNL && !body && slotRefs && callKind <= 2 && b.callTargets != null ? b.callTargets.get(p) : null;
						// (its code read at the call from the slot MirTier publishes it in, whatever function it is: none there,
						// or no room for it, through Haxe)
						// (f.call(t, ...): f called with t its this, the arguments after it its own, where the method is Function.prototype.call)
						var viaCall = callKind == 1 && argcCall >= 1 && slotKey[argStartSlot - 1] == "call" && curIsRef[argStartSlot];
						var cBase = viaCall ? argStartSlot + 1 : argStartSlot, cArgc = viaCall ? argcCall - 1 : argcCall;
						var dnlAt = DNL && !body && slotRefs && callKind <= 2 && !JitMem.isArm64() && ensureDnl()
							&& curIsRef[argStartSlot - 1] && (callKind == 0 || curIsRef[argStartSlot - 2]);
						// (one of a target that will not have code of its own: as a call through Haxe, for the gate)
						var dnlKnown = dnlAt && dnlCallee != null && dnlCallee != Code.POLY_CALLEE && (dnlCallee.jitState == 7 || dnlCallee.jitState == 0)
							&& dnlCallee.argCount >= argcCall && dnlCallee.argCount <= argcCall + (argStartSlot + argcCall + DNL_PAD <= 128 ? DNL_PAD : 0)
							&& (callKind == 2 ? !dnlCallee.isArrow && !dnlCallee.isClassConstructor && dnlCallee.funcKind == FuncKind.NORMAL
								: dnlCallee.strict || callKind == 0 && dnlCallee.isArrow || callKind == 1 && !viaCall || !readsThis(dnlCallee));
						if (!dnlKnown) {
						// (a call out through Haxe in the deepest loops, to what will not be a leaf, costs what MirJit saves
						// there: SlotsJit calls it directly)
						if (inLoop[p]) loopCalls++;
						if (op == JsOp.call || op == JsOp.call_method || op == JsOp.call_constructor) outCalls++;
						// (where no slots code runs, any call out of a loop goes through Haxe as a non-leaf's does there)
						// (on x86-64 a call outside the loops costs what the interpreter's does, which runs what MirJit rejects)
						var w = inLoop[p] && (!bodies || b.callTargets != null && SlotsJit.notLeaf(b.callTargets.get(p))) ? 2 : inLoop[p] || JitMem.isArm64() ? 1 : 0;
						var target = b.callTargets != null ? b.callTargets.get(p) : null;
						if (target != null) bridgedJs += w else bridged += w;
						// (a callee MirTier has no code for yet, or again: this compiled again when it has)
						if (inLoop[p] && target != null && target != Code.POLY_CALLEE && target != b && target.jitState == 7 && MirTier.mirOf(target) == null
							&& awaits.indexOf(target) < 0) awaits.push(target);
						}
						var dstSlot = callKind == 0 ? argStartSlot - 1 : (callKind >= 3 ? argStartSlot : argStartSlot - 2);
						var liveTotal = lc + sp;
						// Flush all live locals + stack + call args to Slots.nums/tags + off-heap bailRefs
						var bRefsP = ctxLoad(curB, CTX_BAIL_REFS);
						var cOne = i32Const(curB, 1);
						var cZero = i32Const(curB, 0);
						var maskLo0 = 0, maskLo1 = 0, maskHi0 = 0;
						// (a slot the frame holds as it is: only its kind said)
						for (s in 0...liveTotal) {
							var dirty = !clean[s];
							var valId = dirty ? readVar(s) : -1;
							if (curIsRef[s]) {
								if (dirty) {
									store(curB, bRefsP, valId, s * 8, 8, Opt.MFrame);
									store(curB, pTags.id, cZero, s, 1, Opt.MFrame);
								}
								if (s < 32) maskLo0 |= (1 << s)
								else if (s < 64) maskLo1 |= (1 << (s - 32))
								else if (s < 96) maskHi0 |= (1 << (s - 64));
							} else if (dirty) {
								store(curB, pNums.id, valId, s * 8, 8, Opt.MFrame);
								store(curB, pTags.id, cOne, s, 1, Opt.MFrame);
							}
						}
						store(curB, pCtx.id, i64Const2(curB, maskLo0, maskLo1), CTX_BAIL_MASK_LO, 8, Opt.MFrame);
						store(curB, pCtx.id, i64Const2(curB, maskHi0, 0), CTX_BAIL_MASK_HI, 8, Opt.MFrame);
						// (a body's call to the strict function it has called with as many arguments as it takes: the stub
						// entered past its checks where the function's code is that one's, in this realm)
						var directJoin:Null<MBlock> = null;
						var known:Null<Code> = body && callKind <= 1 && b.callTargets != null ? b.callTargets.get(p) : null;
						var knownSc:Null<SlotsJit.SlotsCompiled> = known != null && known != Code.POLY_CALLEE && known.jitState == 5 ? cast known.jitEntry : null;
						if (knownSc != null && Mem.getI32(knownSc.info, 28) & 3 == 2 && known.argCount == argcCall && !known.isClassConstructor
							&& curIsRef[argStartSlot - 1] && (callKind == 0 || curIsRef[argStartSlot - 2])) {
							var fnV = readVar(argStartSlot - 1);
							var fast = mf.newBlock(), slow = mf.newBlock(), isFn = mf.newBlock(), hasCode = mf.newBlock();
							directJoin = mf.newBlock();
							br(curB, cmp(curB, CNe, fnV, i64Const(curB, 0)), isFn, slow);
							var tf = load(isFn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(isFn, ZExt, I64, load(isFn, I32, fnV, -8, 2, Opt.MConst)), 1);
							var cl = mf.newBlock();
							br(isFn, cmp(isFn, CNe, bin(isFn, And, I32, tf, i32Const(isFn, 4)), i32Const(isFn, 0)), cl, slow); // TF_FN
							var clV = load(cl, I64, fnV, JitRt.offFnCode, 8, Opt.MConst);
							br(cl, cmp(cl, CNe, clV, i64Const(cl, 0)), hasCode, slow);
							var infoV = load(hasCode, I64, load(hasCode, I64, clV, JitRt.offClosureCode, 8, Opt.MConst), JitRt.offCodeJitInfo, 8, Opt.MCallOnly);
							var info:I64 = knownSc.info.toI64();
							var sameInfo = cmp(hasCode, CEq, infoV, i64Const2(hasCode, info.toInt(), (info >>> 32).toInt()));
							var sameRealm = cmp(hasCode, CEq, load(hasCode, I64, clV, JitRt.offClosureRealm, 8, Opt.MConst), load(hasCode, I64, pRoots, 32, 8, Opt.MCallOnly));
							var notProxy = cmp(hasCode, CEq, bin(hasCode, And, I32, load(hasCode, I32, fnV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), i32Const(hasCode, 1 << JitRt.proxyBit)), i32Const(hasCode, 0));
							br(hasCode, cmp(hasCode, CNe, bin(hasCode, And, I32, bin(hasCode, And, I32, sameInfo, sameRealm), notProxy), i32Const(hasCode, 0)), fast, slow);
							var stubAt:I64 = Mem.getPtr(JitRt.rtTable, (callKind == 1 ? JitRt.RT_STUB_BODY_CALL_METHOD : JitRt.RT_STUB_BODY_CALL) * 8).toI64();
							var fc = emit(fast, Call, Void);
							fc.a = i64Const2(fast, stubAt.toInt(), (stubAt >>> 32).toInt());
							fc.args = Vector.fromArrayCopy([i32Const(fast, dstSlot), i32Const(fast, argStartSlot), i32Const(fast, next), i64Const2(fast, info.toInt(), (info >>> 32).toInt()), fnV]);
							fc.argTys = Vector.fromArrayCopy([MTy.I32, MTy.I32, MTy.I32, MTy.I64, MTy.I64]);
							jmp(fast, directJoin);
							curB = slow;
						}
						var dnlJoin:Null<MBlock> = null, dnlThrown = -1, dnlOk = -1;
						if (dnlAt) {
							dnlThrown = i32Const(curB, -2);
							dnlOk = i32Const(curB, 0);
							var fnV = readVar(viaCall ? argStartSlot - 2 : argStartSlot - 1);
							var isFn = mf.newBlock(), cl = mf.newBlock(), hasCode = mf.newBlock(), published = mf.newBlock(), fits = mf.newBlock(), fast = mf.newBlock(), slow = mf.newBlock();
							if (viaCall) {
								var mV = readVar(argStartSlot - 1), mNn = mf.newBlock(), mFn = mf.newBlock(), mOk = mf.newBlock();
								br(curB, cmp(curB, CNe, mV, i64Const(curB, 0)), mNn, slow);
								var mTf = load(mNn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(mNn, ZExt, I64, load(mNn, I32, mV, -8, 2, Opt.MConst)), 1);
								br(mNn, cmp(mNn, CNe, bin(mNn, And, I32, mTf, i32Const(mNn, JitRt.TF_JSFN)), i32Const(mNn, 0)), mFn, slow);
								br(mFn, cmp(mFn, CEq, load(mFn, I32, mV, JitRt.offFnFast, 4, Opt.MConst), i32Const(mFn, Run.CALL)), mOk, slow);
								curB = mOk;
							}
							br(curB, cmp(curB, CNe, fnV, i64Const(curB, 0)), isFn, slow);
							var tf = load(isFn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(isFn, ZExt, I64, load(isFn, I32, fnV, -8, 2, Opt.MConst)), 1);
							br(isFn, cmp(isFn, CNe, bin(isFn, And, I32, tf, i32Const(isFn, 4)), i32Const(isFn, 0)), cl, slow); // TF_FN
							var clV = load(cl, I64, fnV, JitRt.offFnCode, 8, Opt.MConst);
							br(cl, cmp(cl, CNe, clV, i64Const(cl, 0)), hasCode, slow);
							var cbP = load(hasCode, I64, clV, JitRt.offClosureCode, 8, Opt.MConst);
							var realmOk = mf.newBlock(), hasSlot = mf.newBlock();
							var realmV = load(hasCode, I64, clV, JitRt.offClosureRealm, 8, Opt.MConst);
							br(hasCode, cmp(hasCode, CEq, realmV, ctxLoad(hasCode, CTX_REALM)), realmOk, slow);
							var dslot = load(realmOk, I32, cbP, JitRt.offCodeDnlSlot, 4, Opt.MCallOnly);
							br(realmOk, cmp(realmOk, CGe, dslot, i32Const(realmOk, 0)), hasSlot, slow);
							var tI64 = dnlTable.toI64();
							var slotV = bin(hasSlot, Add, I64, i64Const2(hasSlot, tI64.toInt(), (tI64 >>> 32).toInt()),
								bin(hasSlot, Shl, I64, un(hasSlot, ZExt, I64, dslot), i64Const(hasSlot, DNL_SHIFT)));
							// (its code now, taking as many arguments, a this as given, where its contexts and slots have room as
							// MirJit.run has them)
							// (or up to DNL_PAD more, given undefined)
							var how = callKind == 0 ? DNL_CALLABLE : callKind == 1 ? DNL_METHOD : DNL_CTOR;
							var pad = cBase + cArgc + DNL_PAD <= 128 ? DNL_PAD : 0;
							var keyV = load(hasSlot, I32, slotV, 28, 4, Opt.MCallOnly);
							var keyHow = mf.newBlock();
							if (callKind == 1 && !viaCall) {
								// (a sloppy one that reads its this, on an object: as given)
								var objM = mf.newBlock(), recvNn = mf.newBlock();
								br(hasSlot, cmp(hasSlot, CNe, bin(hasSlot, And, I32, keyV, i32Const(hasSlot, how)), i32Const(hasSlot, 0)), keyHow, objM);
								br(objM, cmp(objM, CNe, bin(objM, And, I32, keyV, i32Const(objM, DNL_OBJ_METHOD)), i32Const(objM, 0)), recvNn, slow);
								var recvV = readVar(argStartSlot - 2), recvObj = mf.newBlock();
								br(recvNn, cmp(recvNn, CNe, recvV, i64Const(recvNn, 0)), recvObj, slow);
								var rtf = load(recvObj, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(recvObj, ZExt, I64, load(recvObj, I32, recvV, -8, 2, Opt.MConst)), 1);
								br(recvObj, cmp(recvObj, CNe, bin(recvObj, And, I32, rtf, i32Const(recvObj, JitRt.TF_JSOBJ)), i32Const(recvObj, 0)), keyHow, slow);
							} else
							br(hasSlot, cmp(hasSlot, CNe, bin(hasSlot, And, I32, keyV, i32Const(hasSlot, how)), i32Const(hasSlot, 0)), keyHow, slow);
							var more = bin(keyHow, Sub, I32, bin(keyHow, And, I32, keyV, i32Const(keyHow, 0xffff)), i32Const(keyHow, cArgc));
							var padV = select(keyHow, I32, cmp(keyHow, CNe, bin(keyHow, And, I32, keyV, i32Const(keyHow, DNL_EXACT)), i32Const(keyHow, 0)), i32Const(keyHow, 0), i32Const(keyHow, pad));
							br(keyHow, cmp(keyHow, CULe, more, padV), published, slow);
							var entryV = load(published, I64, slotV, 0, 8, Opt.MCallOnly);
							var room = mf.newBlock();
							br(published, cmp(published, CNe, entryV, i64Const(published, 0)), room, slow);
							var depthV = un(room, ZExt, I64, load(room, I32, slotV, 20, 4, Opt.MCallOnly));
							var slotsV = load(room, I32, slotV, 24, 4, Opt.MCallOnly);
							var ctxEnd = mirCtxBase.add((MAX_MIR_DEPTH - 1) * CTX_STRIDE).toI64();
							var childEnd = bin(room, Add, I64, pCtx.id, bin(room, Shl, I64, bin(room, Add, I64, depthV, i64Const(room, 1)), i64Const(room, CTX_SHIFT)));
							var ctxOk = cmp(room, CULt, childEnd, i64Const2(room, ctxEnd.toInt(), (ctxEnd >>> 32).toInt()));
							var slotsOk = cmp(room, CLe, slotsV, i32Const(room, 128 - cBase));
							var numsEnd = Slots.nums.ptr(0).add(Slots.LIMIT * 8).toI64();
							var childNums = bin(room, Add, I64, pNums.id, i64Const(room, cBase * 8));
							var numsOk = cmp(room, CULe, bin(room, Add, I64, childNums, bin(room, Shl, I64, bin(room, Add, I64, depthV, i64Const(room, 1)), i64Const(room, 10))),
								i64Const2(room, numsEnd.toInt(), (numsEnd >>> 32).toInt()));
							br(room, bin(room, And, I32, bin(room, And, I32, ctxOk, slotsOk), numsOk), fits, slow);
							var thisV = -1;
							if (callKind == 2) {
								// (a construct: its this made first, as {} is with the function's prototype where it has one in its
								// first slot, else by mir_new_this; then what a collection moved read again; the construct through
								// Haxe where the function is not an ordinary one)
								var helperB = mf.newBlock(), made = mf.newBlock(), c1 = mf.newBlock(), c2 = mf.newBlock(), c3 = mf.newBlock(), c4 = mf.newBlock(), alloc = mf.newBlock();
								br(fits, cmp(fits, CEq, readVar(argStartSlot - 2), fnV), c1, helperB);
								var fnSh = load(c1, I64, fnV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
								var plainFn = cmp(c1, CEq, load(c1, I32, fnV, JitRt.offFnKind, 4, Opt.MConst), i32Const(c1, JsFunction.PLAIN));
								var hasProto = cmp(c1, CNe, load(c1, I32, fnSh, JitRt.offShapeCtorProto, 4, Opt.MConst), i32Const(c1, 0));
								var notProxy = cmp(c1, CEq, bin(c1, And, I32, load(c1, I32, fnV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), i32Const(c1, 1 << JitRt.proxyBit)), i32Const(c1, 0));
								br(c1, bin(c1, And, I32, bin(c1, And, I32, plainFn, hasProto), notProxy), c2, helperB);
								var protoV = load(c2, I64, fnV, JitRt.offObjS0, 8, Opt.MFieldAt + 0);
								br(c2, cmp(c2, CNe, protoV, i64Const(c2, 0)), c3, helperB);
								var ptf = load(c3, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(c3, ZExt, I64, load(c3, I32, protoV, -8, 2, Opt.MConst)), 1);
								br(c3, cmp(c3, CNe, bin(c3, And, I32, ptf, i32Const(c3, JitRt.TF_JSOBJ)), i32Const(c3, 0)), c4, helperB);
								var yTls = -1, yCur = -1;
								if (!JitRt.youngTlsPtr.isNull()) {
									yTls = load(c4, I64, pCtx.id, CTX_YOUNG_TLS, 8, Opt.MConst);
									yCur = load(c4, I64, yTls, 0, 8, Opt.MFrame);
									var yNxt = bin(c4, Add, I64, yCur, i64Const(c4, 72));
									br(c4, cmp(c4, CULe, yNxt, load(c4, I64, yTls, 8, 8, Opt.MFrame)), alloc, helperB);
									store(alloc, yTls, yNxt, 0, 8, Opt.MFrame);
								} else {
									// (no young space to take from: mir_new_this's)
									jmp(c4, helperB);
									yCur = i64Const(alloc, 0);
								}
								var rtP = load(alloc, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst);
								store(alloc, yCur, load(alloc, I64, rtP, JitRt.RT_HEAD_OBJECT * 8, 8, Opt.MConst), 0, 8, Opt.MFrame);
								var objV = bin(alloc, Add, I64, yCur, i64Const(alloc, 8));
								store(alloc, objV, protoV, JitRt.offObjProto, 8, Opt.MFieldAt + 0);
								store(alloc, objV, ctxLoad(alloc, CTX_SHAPE_OBJECT), JitRt.offObjShape, 8, Opt.MFieldAt + 1);
								jmp(alloc, made);
								var tAt:I64 = newThisAddr().toI64();
								var tCall = emit(helperB, Call, I64);
								tCall.a = i64Const2(helperB, tAt.toInt(), (tAt >>> 32).toInt());
								tCall.args = Vector.fromArrayCopy([pCtx.id, i32Const(helperB, cBase - 2)]);
								tCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32]);
								br(helperB, cmp(helperB, CNe, tCall.id, i64Const(helperB, 0)), made, slow);
								// (its preds: alloc's, helperB's)
								var tPhi = emit(made, Phi, I64);
								tPhi.args = Vector.fromArrayCopy([objV, tCall.id]);
								thisV = tPhi.id;
								fnV = load(made, I64, bRefsP, (cBase - 1) * 8, 8, Opt.MFrame);
								clV = load(made, I64, fnV, JitRt.offFnCode, 8, Opt.MConst);
								cbP = load(made, I64, clV, JitRt.offClosureCode, 8, Opt.MConst);
								entryV = load(made, I64, slotV, 0, 8, Opt.MCallOnly);
								br(made, cmp(made, CNe, entryV, i64Const(made, 0)), fast, slow);
								// (in the function's slot, where a collection in the call finds it)
								store(fast, bRefsP, thisV, dstSlot * 8, 8, Opt.MFrame);
							} else jmp(fits, fast);
							var subRefs = bin(fast, Add, I64, bRefsP, i64Const(fast, cBase * 8));
							var subNums = bin(fast, Add, I64, pNums.id, i64Const(fast, cBase * 8));
							var subTags = bin(fast, Add, I64, pTags.id, i64Const(fast, cBase));
							if (viaCall) {
								// (its function and this where a direct call's are, in the two slots before its own)
								store(fast, bRefsP, fnV, (cBase - 1) * 8, 8, Opt.MFrame);
								store(fast, bRefsP, readVar(argStartSlot), (cBase - 2) * 8, 8, Opt.MFrame);
							}
							var childCtx = bin(fast, Add, I64, pCtx.id, i64Const(fast, CTX_STRIDE));
							if (pad > 0) {
								// (the arguments it takes past those given: undefined; slots past them its own, as it starts)
								var undefV = load(fast, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
								for (j in 0...pad) {
									store(fast, subRefs, undefV, (cArgc + j) * 8, 8, Opt.MFrame);
									store(fast, subTags, i32Const(fast, 0), cArgc + j, 1, Opt.MFrame);
								}
							}
							var selfV = viaCall ? readVar(argStartSlot) : callKind == 1 ? readVar(argStartSlot - 2) : callKind == 2 ? thisV : load(fast, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
							store(fast, childCtx, selfV, CTX_SELF, 8, Opt.MFrame);
							store(fast, childCtx, load(fast, I64, clV, JitRt.offClosureRefs, 8, Opt.MCallOnly), CTX_CC_REFS, 8, Opt.MFrame);
							store(fast, childCtx, load(fast, I64, pCtx.id, CTX_YOUNG_START, 8, Opt.MCallOnly), CTX_YOUNG_START, 8, Opt.MFrame);
							store(fast, childCtx, load(fast, I64, pCtx.id, CTX_YOUNG_SIZE, 8, Opt.MCallOnly), CTX_YOUNG_SIZE, 8, Opt.MFrame);
							store(fast, childCtx, load(fast, I64, cbP, JitRt.offCodeConsts, 8, Opt.MCallOnly), CTX_CONSTS, 8, Opt.MFrame);
							store(fast, childCtx, ctxLoad(fast, CTX_OBJECT_PROTO), CTX_OBJECT_PROTO, 8, Opt.MFrame);
							store(fast, childCtx, ctxLoad(fast, CTX_SHAPE_OBJECT), CTX_SHAPE_OBJECT, 8, Opt.MFrame);
							store(fast, childCtx, ctxLoad(fast, CTX_STRING_PROTO), CTX_STRING_PROTO, 8, Opt.MFrame);
							store(fast, childCtx, ctxLoad(fast, CTX_REALM), CTX_REALM, 8, Opt.MFrame);
							store(fast, childCtx, ctxLoad(fast, CTX_NUMBER_FN), CTX_NUMBER_FN, 8, Opt.MFrame);
							store(fast, childCtx, i64Const(fast, callKind >= 1 ? 1 : 0), CTX_SELF_SLOT, 8, Opt.MFrame);
							store(fast, childCtx, fnV, CTX_FN, 8, Opt.MFrame);
							store(fast, childCtx, i64Const(fast, 1), CTX_STATE, 8, Opt.MFrame);
							store(fast, childCtx, subRefs, CTX_REFS_AT, 8, Opt.MFrame);
							var ncV = load(fast, I64, slotV, 8, 8, Opt.MCallOnly);
							// (its index as of the call: the code that bails is the code called)
							var idxV = load(fast, I32, slotV, 16, 4, Opt.MCallOnly);
							var dCall = emit(fast, Call, I64);
							dCall.a = entryV;
							dCall.args = Vector.fromArrayCopy([subRefs, subNums, subTags, ncV, childCtx]);
							dCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I64]);
							var st = dCall.id;
							// (a callee a call out made a Frame for: taken off)
							var framed = mf.newBlock(), back = mf.newBlock();
							br(fast, cmp(fast, CEq, load(fast, I64, childCtx, CTX_STATE, 8, Opt.MFrame), i64Const(fast, 2)), framed, back);
							var lAt:I64 = dnlLeaveAddr().toI64();
							var lCall = emit(framed, Call, Void);
							lCall.a = i64Const2(framed, lAt.toInt(), (lAt >>> 32).toInt());
							lCall.args = Vector.fromArrayCopy([childCtx]);
							lCall.argTys = Vector.fromArrayCopy([MTy.I64]);
							jmp(framed, back);
							fast = back;
							// (0 its number in its slot 0, 1 undefined, 2 null, more a reference; -2 thrown; less a bail, which
							// mir_dnl_bail finishes as the interpreter)
							dnlJoin = mf.newBlock();
							var res = mf.newBlock(), neg = mf.newBlock(), bailB = mf.newBlock();
							neg.cold = true;
							bailB.cold = true;
							br(fast, cmp(fast, CLt, st, i64Const(fast, 0)), neg, res);
							br(neg, cmp(neg, CEq, st, i64Const(neg, -2)), dnlJoin, bailB);
							var bAt:I64 = dnlBailAddr().toI64();
							var bAtV = i64Const2(bailB, bAt.toInt(), (bAt >>> 32).toInt());
							var bCall = emit(bailB, Call, I64);
							bCall.a = bAtV;
							bCall.args = Vector.fromArrayCopy([childCtx, st, idxV]);
							bCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I32]);
							br(bailB, cmp(bailB, CLt, bCall.id, i64Const(bailB, 0)), dnlJoin, res);
							// (its value put where mir_call puts a call's, read as after mir_call)
							var stV = emit(res, Phi, I64);
							stV.args = Vector.fromArrayCopy([st, bCall.id]);
							if (callKind == 2) {
								// (a construct's value: an object it returned, else its this, in its slot)
								var big = mf.newBlock(), isObj = mf.newBlock(), done = mf.newBlock();
								br(res, cmp(res, CUGt, stV.id, i64Const(res, 2)), big, done);
								var otf = load(big, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(big, ZExt, I64, load(big, I32, stV.id, -8, 2, Opt.MConst)), 1);
								br(big, cmp(big, CNe, bin(big, And, I32, otf, i32Const(big, JitRt.TF_JSOBJ)), i32Const(big, 0)), isObj, done);
								store(isObj, bRefsP, stV.id, dstSlot * 8, 8, Opt.MFrame);
								jmp(isObj, done);
								jmp(done, dnlJoin);
								directCallCount++;
								curB = slow;
							} else {
							var isNum = cmp(res, CEq, stV.id, i64Const(res, 0));
							store(res, pNums.id, load(res, F64, subNums, 0, 8, Opt.MFrame), dstSlot * 8, 8, Opt.MFrame);
							var r1 = select(res, I64, cmp(res, CEq, stV.id, i64Const(res, 2)), i64Const(res, 0), stV.id);
							var r2 = select(res, I64, cmp(res, CEq, stV.id, i64Const(res, 1)), load(res, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst), r1);
							store(res, bRefsP, select(res, I64, isNum, i64Const(res, 0), r2), dstSlot * 8, 8, Opt.MFrame);
							store(res, pTags.id, isNum, dstSlot, 1, Opt.MFrame);
							jmp(res, dnlJoin);
							directCallCount++;
							curB = slow;
							}
						}
						// (a call no function of the script's was seen at: a built-in that runs without a Frame first, through
						// mir_native, mir_call where it is not one)
						var natDone:Null<MBlock> = null;
						if (!body && slotRefs && callKind <= 1 && (b.callTargets == null || !b.callTargets.exists(p))) {
							natDone = mf.newBlock();
							var key = slotKey[argStartSlot - 1];
							var allRefs = callKind == 1 && curIsRef[argStartSlot - 1] && curIsRef[argStartSlot - 2] && [for (i in 0...argcCall) curIsRef[argStartSlot + i]].indexOf(false) < 0;
							if (callKind == 1 && argcCall >= 1 && argcCall <= 8 && key == "push" && curIsRef[argStartSlot - 1] && curIsRef[argStartSlot - 2]
								&& [for (i in 1...argcCall) curIsRef[argStartSlot + i]].indexOf(!curIsRef[argStartSlot]) < 0)
								curB = inlinePush(curB, readVar(argStartSlot - 2), readVar(argStartSlot - 1), argStartSlot, argcCall, dstSlot, natDone);
							else if (allRefs && (key == "call" && argcCall == 2 || key == "hasOwnProperty" && argcCall == 1)) {
								// (hasOwnProperty, or its .call: true or false straight from mir_has_own)
								if (hasOwnAt.isNull()) hasOwnAt = Mem.sym("mir_has_own");
								var at:I64 = hasOwnAt.toI64();
								var c = emit(curB, Call, I32);
								c.a = i64Const2(curB, at.toInt(), (at >>> 32).toInt());
								c.args = Vector.fromArrayCopy([readVar(argStartSlot - 1), readVar(argStartSlot - 2), readVar(argStartSlot), argcCall == 2 ? readVar(argStartSlot + 1) : i64Const(curB, 0), i32Const(curB, argcCall)]);
								c.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I64, MTy.I64, MTy.I32]);
								var got = mf.newBlock(), slow = mf.newBlock();
								br(curB, cmp(curB, CGe, c.id, i32Const(curB, 0)), got, slow);
								var v = select(got, I64, cmp(got, CEq, c.id, i32Const(got, 1)), load(got, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst), load(got, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst));
								store(got, ctxLoad(got, CTX_BAIL_REFS), v, dstSlot * 8, 8, Opt.MFrame);
								store(got, pTags.id, i32Const(got, 0), dstSlot, 1, Opt.MFrame);
								jmp(got, natDone);
								curB = slow;
							} else if (allRefs && key == "get" && argcCall == 1) {
								// (a Map's get of a string: its value straight from mir_map_get)
								if (mapGetAt.isNull()) mapGetAt = Mem.sym("mir_map_get");
								var at:I64 = mapGetAt.toI64();
								var c = emit(curB, Call, I64);
								c.a = i64Const2(curB, at.toInt(), (at >>> 32).toInt());
								c.args = Vector.fromArrayCopy([readVar(argStartSlot - 1), readVar(argStartSlot - 2), readVar(argStartSlot)]);
								c.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I64, MTy.I64]);
								var got = mf.newBlock(), slow = mf.newBlock();
								br(curB, cmp(curB, CNe, c.id, i64Const(curB, 1)), got, slow);
								store(got, ctxLoad(got, CTX_BAIL_REFS), c.id, dstSlot * 8, 8, Opt.MFrame);
								store(got, pTags.id, i32Const(got, 0), dstSlot, 1, Opt.MFrame);
								jmp(got, natDone);
								curB = slow;
							}
							var nAt:I64 = nativeAddr().toI64();
							var nCall = emit(curB, Call, I32);
							nCall.a = i64Const2(curB, nAt.toInt(), (nAt >>> 32).toInt());
							nCall.args = Vector.fromArrayCopy([pCtx.id, i32Const(curB, argcCall), i32Const(curB, argStartSlot), i32Const(curB, next), i32Const(curB, callKind)]);
							nCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32, MTy.I32, MTy.I32, MTy.I32]);
							var callB = mf.newBlock();
							br(curB, cmp(curB, CEq, nCall.id, i32Const(curB, 0)), natDone, callB);
							curB = callB;
						}
						// Indirect call to mir_call(argc, argStartSlot, pc, kind, liveTotal)
						var fnPtr = load(curB, I64, pCtx.id, CTX_MIR_CALL, 8, Opt.MConst);
						var callIns = emit(curB, Call, I32);
						callIns.a = fnPtr;
						callIns.args = Vector.fromArrayCopy([
							pCtx.id,
							i32Const(curB, argcCall),
							i32Const(curB, argStartSlot),
							i32Const(curB, next),
							i32Const(curB, callKind),
							i32Const(curB, liveTotal)
						]);
						callIns.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32, MTy.I32, MTy.I32, MTy.I32, MTy.I32]);
						if (body) bodyCall(callIns, curB, switch callKind {
							case 0: [JitRt.RT_STUB_CALL, argcCall, argStartSlot, next];
							case 1: [JitRt.RT_STUB_CALL_METHOD, argcCall, argStartSlot, next];
							case 2: [JitRt.RT_STUB_CALL_CTOR, argcCall, argStartSlot, next];
							case _: [BODY_STEP, 0, argcCall, argStartSlot, next, callKind];
						});
						var callRes = callIns.id;
						if (natDone != null) {
							// (its preds: natDone's 0, mir_call's)
							var natJoin = mf.newBlock(), natZero = i32Const(natDone, 0);
							jmp(natDone, natJoin);
							jmp(curB, natJoin);
							var nPhi = emit(natJoin, Phi, I32);
							nPhi.args = Vector.fromArrayCopy([natZero, callIns.id]);
							curB = natJoin;
							callRes = nPhi.id;
						}
						if (directJoin != null) {
							jmp(curB, directJoin);
							curB = directJoin;
						}
						var callSt = callRes;
						if (dnlJoin != null) {
							// (its preds: neg's -2, bailB's -2, res's 0, mir_call's)
							jmp(curB, dnlJoin);
							var stPhi = emit(dnlJoin, Phi, I32);
							stPhi.args = Vector.fromArrayCopy([dnlThrown, dnlThrown, dnlOk, callRes]);
							curB = dnlJoin;
							callSt = stPhi.id;
						}
						var okCall = mf.newBlock(), throwBlk = mf.newBlock();
						throwBlk.cold = true;
						ret(throwBlk, i64Const(throwBlk, -2));
						if (body) jmp(curB, okCall) else br(curB, cmp(curB, CEq, callSt, i32Const(curB, 0)), okCall, throwBlk);
						curB = okCall;
						// Reload all live I64 refs from post-GC bailRefs!
						var bRefsP2 = ctxLoad(curB, CTX_BAIL_REFS);
						for (s in 0...dstSlot) {
							if (curIsRef[s]) {
								var k = slotKey[s];
								writeVar(s, load(curB, I64, bRefsP2, s * 8, 8, Opt.MFrame), true);
								slotKey[s] = k;
							}
						}
						if (slotRefs) for (s in 0...dstSlot) clean[s] = true;
						// Read return value at dstSlot into the expected SSA type (bail if mismatched!)
						var retSp = dstSlot - lc;
						sp = retSp + 1;
						var retTag = load(curB, I32, pTags.id, dstSlot, 1, Opt.MFrame);
						if (next < len && code[next] == JsOp.drop) {
							// (a result dropped unread: either kind, no guard; at a join, one of the kind the join holds)
							var asRef = !isHeader[next] || stkRef(next, retSp);
							writeVar(dstSlot, asRef ? i64Const(curB, 0) : f64Const(curB, 0.0), asRef);
						} else if (next < len && code[next] == JsOp.return_ && !isHeader[next] && !body) {
							// (a result returned at once: returned as it is, either kind, no guard; return_'s own way)
							var refRet = mf.newBlock(), numRet = mf.newBlock();
							br(curB, cmp(curB, CEq, retTag, i32Const(curB, 0)), refRet, numRet);
							var rv = load(refRet, I64, bRefsP2, dstSlot * 8, 8, Opt.MFrame);
							ret(refRet, select(refRet, I64, cmp(refRet, CEq, rv, i64Const(refRet, 0)), i64Const(refRet, 2), rv));
							store(numRet, pNums.id, load(numRet, F64, pNums.id, dstSlot * 8, 8, Opt.MFrame), 0, 8, Opt.MFrame);
							ret(numRet, i64Const(numRet, 0));
							terminated = true;
						} else {
						var wantRetRef = (callKind == 2 || callKind == 3 || callKind == 4) ? true : wantRefAfter(next, sp, curIsRef);
						// (the result already in its slot: a bail after the call where it is the other kind)
						takeOut(dstSlot, bRefsP2, wantRetRef, next, retSp, retSp + 1);
						}
						}
					case JsOp.get_loc_field | JsOp.get_this_field:
						var ci = op == JsOp.get_loc_field ? code[p + 2] : code[p + 1];
						if (!loop && !body && unseen(b, ci) && !flipped(b, p)) {
							// (a read that never ran, without a loop: a bail where it runs, so the function can stay a leaf;
							// its leaf dropped after its bails and compiled again with what the read saw)
							var undefP = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
							var cont = mf.newBlock();
							br(curB, cmp(curB, CNe, undefP, i64Const(curB, 0)), makeBail(p, sp), cont);
							curB = cont;
							writeVar(lc + sp, undefP, true);
							sp++;
						} else if (!siteShapes.exists(ci) && !siteDom.exists(ci)) {
							var liveTotal = lc + sp;
							var bRefsP2 = emitMirStep(op, p, liveTotal, liveTotal);
							takeOut(liveTotal, bRefsP2, wantRefAfter(next, sp + 1, curIsRef), next, sp, sp + 1);
							sp++;
						} else {
							var bail = makeBail(p, sp);
							var objV = op == JsOp.get_loc_field ? readVar(code[p + 1]) : ctxLoad(curB, CTX_SELF);
							var r = emitGetFieldMir(curB, objV, ci, bail, !wantRefNext(next, sp + 1, curIsRef));
							curB = r.blk;
							writeVar(lc + sp, r.val, !r.isNum);
							sp++;
						}
					case JsOp.put_field:
						var ci = code[p + 1];
						if (!loop && !body && unseen(b, ci) && !flipped(b, p)) {
							// (as get_loc_field's: a write that never ran, a bail before it)
							var undefP = load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
							var cont = mf.newBlock();
							br(curB, cmp(curB, CNe, undefP, i64Const(curB, 0)), makeBail(p, sp), cont);
							curB = cont;
							sp -= 2;
						} else if (curIsRef[lc + sp - 2] && !siteShapes.exists(ci) && siteAdds.exists(ci)) {
							// (Sites.put's Found.ADD: the shape it was added to, the prototype and the shapes' epoch then, an
							// object with no bits (extensible, not watched); its value in the inline slot, the next shape its own)
							var bl = makeBail(p, sp);
							var full = bl == atomicBail(p) ? youngFullBail() : makeBail(p, sp, -1, true);
							var objV = readVar(lc + sp - 2), valSlot = lc + sp - 1, valV = readVar(valSlot);
							curB = guardJsObj(curB, objV, bl);
							var plain = mf.newBlock();
							br(curB, cmp(curB, CEq, load(curB, I32, objV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), i32Const(curB, 0)), plain, bl);
							curB = plain;
							var shape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
							var sid = load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst);
							var stored = storable(valSlot, valV, bl, full);
							var epochNow = load(curB, I32, load(curB, I64, pCtx.id, CTX_SHAPES_EPOCH, 8, Opt.MConst), 0, 4, Opt.MCallOnly);
							var protoNow = load(curB, I64, objV, JitRt.offObjProto, 8, Opt.MFieldAt + 0);
							var siteV = load(curB, I64, ctxLoad(curB, CTX_CONSTS), ci * 8, 8, Opt.MCallOnly);
							var fArr = load(curB, I64, siteV, JitRt.offSiteFound, 8, Opt.MCallOnly);
							var fLen = load(curB, I32, fArr, 0, 4, Opt.MCallOnly);
							var fData = load(curB, I64, fArr, 8, 8, Opt.MCallOnly);
							var done = mf.newBlock();
							var adds = siteAdds.get(ci);
							for (n in 0...adds.length) {
								var a = adds[n];
								var hit = mf.newBlock(), miss = n < adds.length - 1 ? mf.newBlock() : bl;
								br(curB, cmp(curB, CEq, sid, i32Const(curB, a.sid)), hit, miss);
								var inB = mf.newBlock(), shapeOk = mf.newBlock(), kindOk = mf.newBlock(), epochOk = mf.newBlock(), protoOk = mf.newBlock(), slotOk = mf.newBlock();
								br(hit, cmp(hit, CULt, i32Const(hit, a.k), fLen), inB, miss);
								var fnd = load(inB, I64, fData, a.k * 8, 8, Opt.MCallOnly);
								br(inB, cmp(inB, CEq, load(inB, I64, fnd, JitRt.offFoundShape, 8, Opt.MCallOnly), shape), shapeOk, miss);
								br(shapeOk, cmp(shapeOk, CEq, load(shapeOk, I32, fnd, JitRt.offFoundKind, 4, Opt.MCallOnly), i32Const(shapeOk, Sites.Found.ADD)), kindOk, miss);
								br(kindOk, cmp(kindOk, CEq, load(kindOk, I32, fnd, JitRt.offFoundEpoch, 4, Opt.MCallOnly), epochNow), epochOk, miss);
								br(epochOk, cmp(epochOk, CEq, load(epochOk, I64, fnd, JitRt.offFoundProto, 8, Opt.MCallOnly), protoNow), protoOk, miss);
								br(protoOk, cmp(protoOk, CEq, load(protoOk, I32, fnd, JitRt.offFoundSlot, 4, Opt.MCallOnly), i32Const(protoOk, a.slot)), slotOk, miss);
								var nextShape = load(slotOk, I64, fnd, JitRt.offFoundNext, 8, Opt.MCallOnly);
								var st = setRef(slotOk, objV, objV, JitRt.offObjS0 + a.slot * 8, stored, Opt.MFieldAt + (a.slot & 7));
								st = setRef(st, objV, objV, JitRt.offObjShape, nextShape, Opt.MFieldAt + 1);
								jmp(st, done);
								curB = miss;
							}
							curB = done;
							sp -= 2;
						} else if (!curIsRef[lc + sp - 2] || !siteShapes.exists(ci)) {
							var via = curIsRef[lc + sp - 2] ? [JitRt.RT_STUB_PUT_FIELD, lc + sp - 2, lc + sp - 1, ci, next] : null;
							emitMirStep(JsOp.put_field, p, lc + sp, lc + sp - 2, via);
							sp -= 2;
						} else {
						var bail = makeBail(p, sp);
						var objSlot = lc + sp - 2;
						var objV = readVar(objSlot);
						var valSlot = lc + sp - 1;
						var valV = readVar(valSlot);
						curB = guardJsObj(curB, objV, bail);
						var shape = load(curB, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
						var sid = load(curB, I32, shape, JitRt.offShapeId, 4, Opt.MConst);
						var sids = siteShapes.get(ci);
						var sls = siteSlots.get(ci);

						if (curIsRef[valSlot]) {
							// Guard not StrRope; the store's write barrier is setRef's
							var chkRope = mf.newBlock(), wbOk = mf.newBlock();
							br(curB, cmp(curB, CEq, valV, i64Const(curB, 0)), wbOk, chkRope);
							var vti = load(chkRope, I32, valV, -8, 2, Opt.MConst);
							br(chkRope, cmp(chkRope, CNe, vti, i32Const(chkRope, JitRt.tStrRope)), wbOk, bail);
							curB = wbOk;
							var putJoin = mf.newBlock();
							for (k in 0...sids.length) {
								var hitBlk = mf.newBlock();
								var nextBlk = k < sids.length - 1 ? mf.newBlock() : bail;
								br(curB, cmp(curB, CEq, sid, i32Const(curB, sids[k])), hitBlk, nextBlk);
								var sl = sls[k];
								if (sl < JsObject.INLINE) {
									jmp(setRef(hitBlk, objV, objV, JitRt.offObjS0 + sl * 8, valV, Opt.MFieldAt + (sl & 7)), putJoin);
								} else {
									var oi = sl - JsObject.INLINE;
									var arr = load(hitBlk, I64, objV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
									var arrNn = mf.newBlock(), inBnd = mf.newBlock();
									br(hitBlk, cmp(hitBlk, CNe, arr, i64Const(hitBlk, 0)), arrNn, bail);
									var alen = load(arrNn, I32, arr, 0, 4, Opt.MHdr);
									br(arrNn, cmp(arrNn, CULt, i32Const(arrNn, oi), alen), inBnd, bail);
									var data = load(inBnd, I64, arr, 8, 8, Opt.MHdr);
									jmp(setRef(inBnd, data, data, oi * 8, valV, Opt.MElem), putJoin);
								}
								curB = nextBlk;
							}
							curB = putJoin;
							sp -= 2;
						} else {
							// Numeric put_field: match shape -> small-int 0-alloc fast path OR mir_set_num float path (no bailout!)
							var slPhiBlk = mf.newBlock();
							var slArgs:Array<Int> = [];
							for (k in 0...sids.length) {
								var hitBlk = mf.newBlock();
								var nextBlk = k < sids.length - 1 ? mf.newBlock() : bail;
								br(curB, cmp(curB, CEq, sid, i32Const(curB, sids[k])), hitBlk, nextBlk);
								slArgs.push(i32Const(hitBlk, sls[k]));
								jmp(hitBlk, slPhiBlk);
								curB = nextBlk;
							}
							var slVal:Int;
							if (sids.length == 1) {
								slVal = slArgs[0];
							} else {
								var phiS = emit(slPhiBlk, Phi, I32);
								phiS.args = Vector.fromArrayCopy(slArgs);
								slVal = phiS.id;
							}
							curB = slPhiBlk;
							// Materialize live ref SSA values before terminating slPhiBlk!
							var liveTotal = lc + sp - 1; // up to and including objSlot
							var liveRefIds = new Vector<Int>(liveTotal);
							for (s in 0...liveTotal) liveRefIds[s] = curIsRef[s] ? readVar(s) : -1;
							var floatFastBlk = mf.newBlock(), floatBlk = mf.newBlock(), putJoin = mf.newBlock();
							// Small-int fast path (-128..1023 -> smallInts table, immortal / zero GC barrier!)
							var boxTg = tagOn("box");
							var vi = un(curB, F2I, I32, valV);
							var vback = un(curB, I2F, F64, vi);
							var exactI = mf.newBlock();
							br(curB, cmp(curB, FEq, valV, vback), exactI, floatFastBlk);
							var notNegZero = mf.newBlock(), checkZ = mf.newBlock();
							br(exactI, cmp(exactI, CNe, vi, i32Const(exactI, 0)), notNegZero, checkZ);
							var bits = un(checkZ, FToBits, I64, valV);
							br(checkZ, cmp(checkZ, CEq, bits, i64Const(checkZ, 0)), notNegZero, floatFastBlk);
							var shifted = bin(notNegZero, Add, I32, vi, i32Const(notNegZero, 128));
							var inRange = mf.newBlock();
							br(notNegZero, cmp(notNegZero, CULt, shifted, i32Const(notNegZero, 1152)), inRange, floatFastBlk);
							var smBase = load(inRange, I64, pCtx.id, CTX_SMALL_INTS, 8, Opt.MConst);
							var smOff = bin(inRange, Add, I64, bin(inRange, Shl, I64, un(inRange, ZExt, I64, shifted), i64Const(inRange, 4)), i64Const(inRange, 8));
							var smBoxRef = bin(inRange, Add, I64, smBase, smOff);
							var storeRefBlk = mf.newBlock();
							jmp(inRange, storeRefBlk);

							// Inline young-gen bump allocation for BoxFloat (8 insns, zero call, zero barrier when target is young!)
							var yTls = load(floatFastBlk, I64, pCtx.id, CTX_YOUNG_TLS, 8, Opt.MConst);
							var hasTls = mf.newBlock();
							br(floatFastBlk, cmp(floatFastBlk, CNe, yTls, i64Const(floatFastBlk, 0)), hasTls, floatBlk);
							// Check target (objV for inline, or check young for objV first; overflow checks data below)
							var objYOk = mf.newBlock();
							jmp(hasTls, objYOk);
							var yCur = load(objYOk, I64, yTls, 0, 8, Opt.MFrame);
							var yLim = load(objYOk, I64, yTls, 8, 8, Opt.MFrame);
							var yNxt = bin(objYOk, Add, I64, yCur, i64Const(objYOk, 16));
							var roomOk = mf.newBlock();
							br(objYOk, cmp(objYOk, CULe, yNxt, yLim), roomOk, floatBlk);
							store(roomOk, yTls, yNxt, 0, 8, Opt.MFrame);
							store(roomOk, yCur, i64Const(roomOk, (1 << 16) | Types.T_BOXFLOAT), 0, 8, Opt.MFrame);
							var fltBoxRef = bin(roomOk, Add, I64, yCur, i64Const(roomOk, 8));
							store(roomOk, fltBoxRef, valV, 0, 8, Opt.MFrame);
							jmp(roomOk, storeRefBlk);

							var phiBox = emit(storeRefBlk, Phi, I64);
							phiBox.args = Vector.fromArrayCopy([smBoxRef, fltBoxRef]);
							var boxRef = phiBox.id;
							tagOff(boxTg);
							// Store boxRef into inline or overflow slot
							var inlBlk = mf.newBlock(), ovfBlk = mf.newBlock();
							br(storeRefBlk, cmp(storeRefBlk, CULt, slVal, i32Const(storeRefBlk, JsObject.INLINE)), inlBlk, ovfBlk);
							var inlPtr = bin(inlBlk, Add, I64, objV, bin(inlBlk, Shl, I64, un(inlBlk, ZExt, I64, slVal), i64Const(inlBlk, 3)));
							jmp(setRef(inlBlk, objV, inlPtr, JitRt.offObjS0, boxRef, Opt.MFieldAt + 1), putJoin);
							var arr = load(ovfBlk, I64, objV, JitRt.offObjSlots, 8, Opt.MFieldAt + 6);
							var arrNn = mf.newBlock(), inBnd = mf.newBlock(), ovfWbOk = mf.newBlock();
							br(ovfBlk, cmp(ovfBlk, CNe, arr, i64Const(ovfBlk, 0)), arrNn, floatBlk);
							var oi = bin(arrNn, Sub, I32, slVal, i32Const(arrNn, JsObject.INLINE));
							var alen = load(arrNn, I32, arr, 0, 4, Opt.MHdr);
							br(arrNn, cmp(arrNn, CULt, oi, alen), inBnd, floatBlk);
							var data = load(inBnd, I64, arr, 8, 8, Opt.MHdr);
							var elem = bin(inBnd, Add, I64, data, bin(inBnd, Shl, I64, un(inBnd, ZExt, I64, oi), i64Const(inBnd, 3)));
							jmp(setRef(inBnd, data, elem, 0, boxRef, Opt.MElem), ovfWbOk);
							jmp(ovfWbOk, putJoin);

							// (without a loop: a full nursery is rare, a bail, so the function stays a leaf)
							// (a body's: stubPutField boxes it, its refs merged after)
							if (body) {
								curB = floatBlk;
								emitMirStep(JsOp.put_field, p, lc + sp, lc + sp - 2, [JitRt.RT_STUB_PUT_FIELD, objSlot, valSlot, ci, next]);
								var slowRefs = [for (s in 0...lc + sp - 2) curIsRef[s] ? readVar(s) : -1];
								jmp(curB, putJoin);
								curB = putJoin;
								for (s in 0...lc + sp - 2) if (curIsRef[s]) {
									var ph = emit(curB, Phi, I64);
									ph.args = Vector.fromArrayCopy([liveRefIds[s], liveRefIds[s], slowRefs[s]]);
									writeVar(s, ph.id, true);
								}
							} else if (!loop) {
								// (the young space full: no guess that failed, not counted)
								var bl = makeBail(p, sp);
								jmp(floatBlk, bl == atomicBail(p) ? youngFullBail() : makeBail(p, sp, -1, true));
								curB = putJoin;
							} else {
							// Float path: mir_set_num(objSlot, slVal, liveTotal, valV) — ONLY roots/reloads live I64 refs!
							hasGcCall = true;
							if (gcOp < 0) gcOp = op;
							var bRefsP = ctxLoad(floatBlk, CTX_BAIL_REFS);
							var maskLo0 = 0, maskLo1 = 0, maskHi0 = 0;
							for (s in 0...liveTotal) {
								if (curIsRef[s]) {
									store(floatBlk, bRefsP, liveRefIds[s], s * 8, 8, Opt.MFrame);
									if (s < 32) maskLo0 |= (1 << s) else if (s < 64) maskLo1 |= (1 << (s - 32)) else if (s < 96) maskHi0 |= (1 << (s - 64));
								}
							}
							store(floatBlk, pCtx.id, i64Const2(floatBlk, maskLo0, maskLo1), CTX_BAIL_MASK_LO, 8, Opt.MFrame);
							store(floatBlk, pCtx.id, i64Const2(floatBlk, maskHi0, 0), CTX_BAIL_MASK_HI, 8, Opt.MFrame);
							var snPtr = load(floatBlk, I64, pCtx.id, CTX_MIR_SET_NUM, 8, Opt.MConst);
							var snCall = emit(floatBlk, Call, Void);
							snCall.a = snPtr;
							snCall.args = Vector.fromArrayCopy([pCtx.id, i32Const(floatBlk, objSlot), slVal, i32Const(floatBlk, liveTotal), valV]);
							snCall.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32, MTy.I32, MTy.I32, MTy.F64]);
							var bRefsP2 = ctxLoad(floatBlk, CTX_BAIL_REFS);
							// Reload live I64 refs via Phi at putJoin so fast path keeps original register values!
							var preRefs = new Array<{s:Int, fastV:Int, slowV:Int}>();
							for (s in 0...lc + sp - 2) {
								if (curIsRef[s]) {
									preRefs.push({s: s, fastV: liveRefIds[s], slowV: load(floatBlk, I64, bRefsP2, s * 8, 8, Opt.MFrame)});
								}
							}
							jmp(floatBlk, putJoin);
							curB = putJoin;
							for (pr in preRefs) {
								// putJoin has 3 preds: inlBlk, inBnd, floatBlk
								var ph = emit(curB, Phi, I64);
								ph.args = Vector.fromArrayCopy([pr.fastV, pr.fastV, pr.slowV]);
								writeVar(pr.s, ph.id, true);
							}
							}
							sp -= 2;
						}
						}
					// (a length that was no array's or string's: a field read through Haxe, its value either kind as before)
					case JsOp.get_length | JsOp.get_loc_length if (flipped(b, ELEM_SLOW - p)):
						var bRefsP2 = emitMirStep(op == JsOp.get_length ? JsOp.get_field : JsOp.get_loc_field, p, lc + sp, 0);
						if (op == JsOp.get_loc_length) sp++;
						var valAt = lc + sp - 1;
						for (s in 0...valAt) {
							var wantR = s < lc ? (locTy[s] == TY_REF) : curIsRef[s];
							if (wantR) writeVar(s, load(curB, I64, bRefsP2, s * 8, 8, Opt.MFrame), true)
							else writeVar(s, load(curB, F64, pNums.id, s * 8, 8, Opt.MFrame), false);
						}
						takeOut(valAt, bRefsP2, flipped(b, -1 - next), next, sp - 1, sp);
					case JsOp.get_length | JsOp.get_loc_length:
						var bail = makeBail(p, sp);
						var arrV = op == JsOp.get_loc_length ? readVar(code[p + 1]) : readVar(lc + sp - 1);
						var nnBlk = mf.newBlock();
						br(curB, cmp(curB, CNe, arrV, i64Const(curB, 0)), nnBlk, bail);
						var ti = load(nnBlk, I32, arrV, -8, 2, Opt.MConst);
						var ti64 = un(nnBlk, ZExt, I64, ti);
						var tf = load(nnBlk, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti64, 1);
						var arrBlk = mf.newBlock(), taChk = mf.newBlock(), taBlk = mf.newBlock(), joinL = mf.newBlock();
						br(nnBlk, cmp(nnBlk, CNe, bin(nnBlk, And, I32, tf, i32Const(nnBlk, 2)), i32Const(nnBlk, 0)), arrBlk, taChk);
						var lenA = load(arrBlk, F64, arrV, JitRt.offArrLen, 8, Opt.MHdr);
						jmp(arrBlk, joinL);
						// (a string's: a flat one's at its start, a rope's in its len)
						var strChk = mf.newBlock(), strBlk = mf.newBlock(), ropeChk = mf.newBlock(), ropeBlk = mf.newBlock();
						br(taChk, cmp(taChk, CNe, bin(taChk, And, I32, tf, i32Const(taChk, 128)), i32Const(taChk, 0)), taBlk, strChk);
						var lenT = un(taBlk, I2F, F64, load(taBlk, I32, arrV, JitRt.offTaCount, 4, Opt.MHdr));
						jmp(taBlk, joinL);
						br(strChk, cmp(strChk, CNe, bin(strChk, And, I32, tf, i32Const(strChk, 8)), i32Const(strChk, 0)), strBlk, ropeChk);
						var lenS = un(strBlk, I2F, F64, load(strBlk, I32, arrV, 0, 4, Opt.MConst));
						jmp(strBlk, joinL);
						br(ropeChk, cmp(ropeChk, CEq, ti, i32Const(ropeChk, JitRt.tStrRope)), ropeBlk, bail);
						var lenR = un(ropeBlk, I2F, F64, load(ropeBlk, I32, arrV, JitRt.offRopeLen, 4, Opt.MConst));
						jmp(ropeBlk, joinL);
						var phiL = emit(joinL, Phi, F64);
						phiL.args = Vector.fromArrayCopy([lenA, lenT, lenS, lenR]);
						curB = joinL;
						if (op == JsOp.get_loc_length) { writeVar(lc + sp, phiL.id, false); sp++; }
						else writeVar(lc + sp - 1, phiL.id, false);
					case JsOp.get_array_el | JsOp.get_loc_array_el if (flipped(b, ELEM_SLOW - p) || keyEls.exists(p)):
						// (an object's element, a key not an index: through Haxe, its value taken as a ref, or as a number
						// where it was one before, a bail after it where it is the other)
						var oldTotal = lc + sp;
						var bRefsP2 = emitMirStep(op, p, oldTotal, 0);
						sp += op == JsOp.get_loc_array_el ? 1 : -1;
						var valAt = lc + sp - 1;
						for (s in 0...valAt) {
							var wantR = s < lc ? (locTy[s] == TY_REF) : curIsRef[s];
							if (wantR) writeVar(s, load(curB, I64, bRefsP2, s * 8, 8, Opt.MFrame), true)
							else writeVar(s, load(curB, F64, pNums.id, s * 8, 8, Opt.MFrame), false);
						}
						takeOut(valAt, bRefsP2, !flipped(b, -1 - next), next, sp - 1, sp);
					case JsOp.get_array_el | JsOp.get_loc_array_el | JsOp.get_array_el2:
						var bail = makeBail(p, sp);
						var arrV:Int, idxF:Int, wantRef:Bool;
						// (the index a number: unboxed where a call or a field left it a reference, a bail where it is none)
						if (op == JsOp.get_loc_array_el) {
							arrV = readVar(code[p + 1]);
							idxF = readNum(code[p + 2]);
							wantRef = wantRefArrayEl(next, sp + 1);
						} else if (op == JsOp.get_array_el2) {
							arrV = readVar(lc + sp - 2);
							idxF = readNum(lc + sp - 1);
							wantRef = wantRefArrayEl(next, sp);
						} else {
							arrV = readVar(lc + sp - 2);
							idxF = readNum(lc + sp - 1);
							wantRef = wantRefArrayEl(next, sp - 1);
						}
						if (flipped(b, p)) wantRef = true;
						else if (flipped(b, ELEM_NUM - p)) wantRef = false;
						var kind = kindAt(op == JsOp.get_loc_array_el ? code[p + 1] : fromLoc(p, sp - 2));
						// (an element returned as it is read: either kind, as the array holds it)
						if (next < len && code[next] == JsOp.return_ && !isHeader[next] && op != JsOp.get_array_el2) {
							var asArr = mf.newBlock(), refAt = mf.newBlock(), numAt = mf.newBlock();
							br(curB, cmp(curB, CNe, arrV, i64Const(curB, 0)), asArr, bail);
							var ti = un(asArr, ZExt, I64, load(asArr, I32, arrV, -8, 2, Opt.MConst));
							var tf = load(asArr, I32, pTypeFlags, 0, 1, Opt.MConst, false, ti, 1);
							var chkItems = mf.newBlock();
							br(asArr, cmp(asArr, CNe, bin(asArr, And, I32, tf, i32Const(asArr, 2)), i32Const(asArr, 0)), chkItems, numAt);
							br(chkItems, cmp(chkItems, CNe, load(chkItems, I64, arrV, JitRt.offArrItems, 8, Opt.MHdr), i64Const(chkItems, 0)), refAt, numAt);
							var r = emitGetArrayElMir(refAt, arrV, idxF, true, bail, 0);
							ret(r.blk, select(r.blk, I64, cmp(r.blk, CEq, r.val, i64Const(r.blk, 0)), i64Const(r.blk, 2), r.val));
							var n = emitGetArrayElMir(numAt, arrV, idxF, false, bail, kind);
							store(n.blk, pNums.id, n.val, 0, 8, Opt.MFrame);
							ret(n.blk, i64Const(n.blk, 0));
							// (the stack as the return leaves it)
							if (op == JsOp.get_array_el) sp -= 2;
							terminated = true;
							continue;
						}
						if (wantRef) refEls.push(p);
						var r = emitGetArrayElMir(curB, arrV, idxF, wantRef, bail, kind);
						curB = r.blk;
						if (op == JsOp.get_loc_array_el) { writeVar(lc + sp, r.val, r.isRef); sp++; }
						else if (op == JsOp.get_array_el2) { writeVar(lc + sp - 1, r.val, r.isRef); }
						else { sp--; writeVar(lc + sp - 1, r.val, r.isRef); }
					case JsOp.put_array_el:
						// (or one whose inline write bailed: an array without number storage (new Array(n)'s holes), through
						// Haxe the next time, not the same bail until the function is dropped)
						if (!curIsRef[lc + sp - 3] || curIsRef[lc + sp - 2] || flipped(b, p)) {
							emitMirStep(JsOp.put_array_el, p, lc + sp, lc + sp - 3);
							sp -= 3;
						} else if (curIsRef[lc + sp - 1]) {
							// (a reference into a plain array's items)
							var bail = makeBail(p, sp);
							var arrV = readVar(lc + sp - 3);
							var idxF = readVar(lc + sp - 2);
							var valV = readVar(lc + sp - 1);
							var nn = mf.newBlock(), isArr = mf.newBlock(), exact = mf.newBlock();
							br(curB, cmp(curB, CNe, arrV, i64Const(curB, 0)), nn, bail);
							var tf = load(nn, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(nn, ZExt, I64, load(nn, I32, arrV, -8, 2, Opt.MConst)), 1);
							br(nn, cmp(nn, CNe, bin(nn, And, I32, tf, i32Const(nn, 2)), i32Const(nn, 0)), isArr, bail);
							var idxI = un(isArr, F2I, I32, idxF);
							br(isArr, cmp(isArr, FEq, idxF, un(isArr, I2F, F64, idxI)), exact, bail);
							curB = emitPutItemsMir(exact, arrV, idxI, valV, bail);
							sp -= 3;
						} else {
							var bail = makeBail(p, sp);
							var arrV = readVar(lc + sp - 3);
							var idxF = readVar(lc + sp - 2);
							var valF = readVar(lc + sp - 1);
							var young = makeBail(p, sp, -1, true);
							curB = emitPutArrayElMir(curB, arrV, idxF, valF, bail, kindAt(fromLoc(p, sp - 3)), young == atomicBail(p) ? youngFullBail() : young);
							sp -= 3;
						}
					case JsOp.put_array_el_loc_num:
						if (curIsRef[lc + sp - 1]) return rej('${JitTrace.name(b)}:put_arr_loc_ref');
						var bail = makeBail(p, sp);
						var arrV = readVar(code[p + 1]);
						var idxF = f64Const(curB, b.numConsts[code[p + 2]]);
						var valF = readVar(lc + sp - 1);
						curB = emitPutArrayElMir(curB, arrV, idxF, valF, bail, kindAt(code[p + 1]));
						sp--;
					case JsOp.goto_:
						jmp(curB, pcToBlk.get(code[p + 1]));
						terminated = true;
					case JsOp.if_false | JsOp.if_true:
						var bail = makeBail(p, sp);
						sp--;
						var slot = lc + sp;
						var v = readVar(slot);
						var cw = coldAt.exists(p) ? coldAt.get(p) : 0;
						var tBlk = cw == 1 ? bail : pcToBlk.get(code[p + 1]);
						var fBlk = cw == 2 ? bail : pcToBlk.get(next);
						var trueDst = op == JsOp.if_true ? tBlk : fBlk;
						var falseDst = op == JsOp.if_true ? fBlk : tBlk;
						if (curIsRef[slot]) {
							refTruth(curB, v, trueDst, falseDst, bail);
						} else {
							// (0, -0 and NaN false, which != tells by itself)
							var falsy = bin(curB, Or, I32, cmp(curB, FEq, v, f64Const(curB, 0.0)), cmp(curB, FNe, v, v));
							br(curB, falsy, falseDst, trueDst);
						}
						terminated = true;
					case JsOp.cmp_jump | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump if (refCmp(op, p, sp)):
						// === and !== with a ref: as refSame has it of two, a boxed number's against a number
						var sa = op == JsOp.cmp_jump ? lc + sp - 2 : code[p + 1];
						var sb = op == JsOp.cmp_jump ? lc + sp - 1 : op == JsOp.cmp_loc_loc_jump ? code[p + 2] : -1;
						var kind = code[p + (op == JsOp.cmp_jump ? 1 : 3)], jt = code[p + (op == JsOp.cmp_jump ? 2 : 4)] != 0;
						var target = code[p + (op == JsOp.cmp_jump ? 3 : 5)];
						var bail = makeBail(p, sp);
						var refA = curIsRef[sa], refB = sb >= 0 && curIsRef[sb];
						var va = readVar(sa), vb = sb >= 0 ? readVar(sb) : -1;
						if (op == JsOp.cmp_jump) sp -= 2;
						var cw = coldAt.exists(p) ? coldAt.get(p) : 0;
						var tBlk = cw == 1 ? bail : pcToBlk.get(target), fBlk = cw == 2 ? bail : pcToBlk.get(next);
						var eqDst = (kind == 4) == jt ? tBlk : fBlk, neDst = (kind == 4) == jt ? fBlk : tBlk;
						if (refA && refB && (typeofVals.exists(va) && constStrs.exists(vb) || typeofVals.exists(vb) && constStrs.exists(va))) {
							// (typeof x === "name": its answer the name's string of Seed.TYPEOF, or not; a name none is never)
							var t = typeofVals.exists(va) ? va : vb, k = helder.js.Seed.TYPEOF.indexOf(constStrs.get(t == va ? vb : va));
							if (k < 0) jmp(curB, neDst)
							else {
								var a = litAddr(helder.js.Seed.TYPEOF[k]);
								br(curB, cmp(curB, CEq, t, i64Const2(curB, a.toInt(), (a >>> 32).toInt())), eqDst, neDst);
							}
						} else if (refA && refB && (constStrs.exists(vb) || constStrs.exists(va))) {
							if (constStrs.exists(vb)) strConstSame(va, vb, eqDst, neDst, bail) else strConstSame(vb, va, eqDst, neDst, bail);
						} else if (refA && refB) {
							var same = refSame(va, vb, bail);
							br(curB, cmp(curB, CNe, same, i32Const(curB, 0)), eqDst, neDst);
						} else {
							// (a number and a ref: equal only where the ref is a boxed number of it)
							var numV = sb < 0 ? f64Const(curB, b.numConsts[code[p + 2]]) : refA ? vb : va;
							var ub = unboxNum(curB, refA ? va : vb, neDst);
							br(ub.blk, cmp(ub.blk, FEq, numV, ub.val), eqDst, neDst);
						}
						terminated = true;
					case JsOp.cmp_jump | JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump:
						var a:Int, bv:Int, kind:Int, jt:Bool, target:Int;
						var cw = coldAt.exists(p) ? coldAt.get(p) : 0, coldB = cw != 0 ? makeBail(p, sp) : null;
						if (op == JsOp.cmp_jump) {
							if (curIsRef[lc + sp - 2] || curIsRef[lc + sp - 1]) return rej('${JitTrace.name(b)}:cmp_ref');
							a = readVar(lc + sp - 2);
							bv = readVar(lc + sp - 1);
							sp -= 2;
							kind = code[p + 1];
							jt = code[p + 2] != 0;
							target = code[p + 3];
						} else if (op == JsOp.cmp_loc_num_jump) {
							if (curIsRef[code[p + 1]]) return rej('${JitTrace.name(b)}:cmp_ref');
							a = readVar(code[p + 1]);
							bv = f64Const(curB, b.numConsts[code[p + 2]]);
							kind = code[p + 3];
							jt = code[p + 4] != 0;
							target = code[p + 5];
						} else {
							if (curIsRef[code[p + 1]] || curIsRef[code[p + 2]]) return rej('${JitTrace.name(b)}:cmp_ref');
							a = readVar(code[p + 1]);
							bv = readVar(code[p + 2]);
							kind = code[p + 3];
							jt = code[p + 4] != 0;
							target = code[p + 5];
						}
						var cc:Cond = switch kind {
							case 0: FLt;
							case 1: FLe;
							case 2: FGt;
							case 3: FGe;
							case 4: FEq;
							case _: FNe;
						};
						var c = cmp(curB, cc, a, bv);
						var tBlk = cw == 1 ? coldB : pcToBlk.get(target);
						var fBlk = cw == 2 ? coldB : pcToBlk.get(next);
						if (jt) br(curB, c, tBlk, fBlk) else br(curB, c, fBlk, tBlk);
						terminated = true;
					case JsOp.put_var if (globalWrite(b, code[p + 1])):
						var bail = makeBail(p, sp);
						var rtP = load(curB, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst);
						var epP = load(curB, I64, rtP, JitRt.RT_RUN_LEX_EPOCH * 8, 8, Opt.MConst);
						var epOk = mf.newBlock();
						br(curB, cmp(curB, CEq, load(curB, I32, epP, 0, 4, Opt.MCallOnly), i32Const(curB, Run.lexEpoch)), epOk, bail);
						curB = epOk;
						var constsP = ctxLoad(curB, CTX_CONSTS);
						var refObj = load(curB, I64, load(curB, I64, constsP, code[p + 1] * 8, 8, Opt.MCallOnly), JitRt.offGcLex, 8, Opt.MCallOnly);
						var valSlot = lc + sp - 1, v = readVar(valSlot);
						if (curIsRef[valSlot]) {
							curB = setRef(curB, refObj, refObj, JitRt.offRefV, v, Opt.MFieldAt + 2);
							store(curB, refObj, i32Const(curB, 0), JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						} else {
							store(curB, refObj, v, JitRt.offRefN, 8, Opt.MFieldAt + 3);
							store(curB, refObj, i32Const(curB, 1), JitRt.offRefIsNum, 1, Opt.MFieldAt + 1);
						}
						sp--;
					case JsOp.object if (allocs):
						// (made as SlotsJit's stubObject makes one: its header, the realm's Object.prototype and {}'s
						// shape, its slots the young space's zeros)
						var bl = makeBail(p, sp);
						var full = bl == atomicBail(p) ? youngFullBail() : makeBail(p, sp, -1, true);
						var yTls = load(curB, I64, pCtx.id, CTX_YOUNG_TLS, 8, Opt.MConst);
						var yCur = load(curB, I64, yTls, 0, 8, Opt.MFrame);
						var yLim = load(curB, I64, yTls, 8, 8, Opt.MFrame);
						var yNxt = bin(curB, Add, I64, yCur, i64Const(curB, 72));
						var room = mf.newBlock();
						br(curB, cmp(curB, CULe, yNxt, yLim), room, full);
						curB = room;
						store(curB, yTls, yNxt, 0, 8, Opt.MFrame);
						var rtP = load(curB, I64, pCtx.id, CTX_RT_TABLE, 8, Opt.MConst);
						store(curB, yCur, load(curB, I64, rtP, JitRt.RT_HEAD_OBJECT * 8, 8, Opt.MConst), 0, 8, Opt.MFrame);
						var objV = bin(curB, Add, I64, yCur, i64Const(curB, 8));
						store(curB, objV, ctxLoad(curB, CTX_OBJECT_PROTO), JitRt.offObjProto, 8, Opt.MFieldAt + 0);
						store(curB, objV, ctxLoad(curB, CTX_SHAPE_OBJECT), JitRt.offObjShape, 8, Opt.MFieldAt + 1);
						writeVar(lc + sp, objV, true);
						sp++;
					case JsOp.define_field if (defineAt.exists(p)):
						// (SlotsJit's stubDefineField: the site's shape before, its slot, the shape after)
						var at = defineAt.get(p);
						var slot = (b.consts[at] : Sites.Site).ownSlot;
						var objV = readVar(lc + sp - 2), valSlot = lc + sp - 1, valV = readVar(valSlot);
						var bl = makeBail(p, sp);
						var full = bl == atomicBail(p) ? youngFullBail() : makeBail(p, sp, -1, true);
						if (!curIsRef[lc + sp - 2]) {
							jmp(curB, bl);
							curB = mf.newBlock();
						}
						curB = guardJsObj(curB, objV, bl);
						var plain = mf.newBlock(), shapeOk = mf.newBlock(), slotOk = mf.newBlock();
						var flags = bin(curB, Or, I32, load(curB, I32, objV, JitRt.offObjBits, 4, Opt.MFieldAt + 6), load(curB, I32, objV, JitRt.offObjForm, 4, Opt.MFieldAt + 6));
						br(curB, cmp(curB, CEq, flags, i32Const(curB, 0)), plain, bl);
						var constsP = ctxLoad(plain, CTX_CONSTS);
						var siteV = load(plain, I64, constsP, at * 8, 8, Opt.MCallOnly);
						var shapeNow = load(plain, I64, objV, JitRt.offObjShape, 8, Opt.MFieldAt + 1);
						br(plain, cmp(plain, CEq, shapeNow, load(plain, I64, siteV, JitRt.offSiteOwnShape, 8, Opt.MCallOnly)), shapeOk, bl);
						br(shapeOk, cmp(shapeOk, CEq, load(shapeOk, I32, siteV, JitRt.offSiteOwnSlot, 4, Opt.MCallOnly), i32Const(shapeOk, slot)), slotOk, bl);
						curB = slotOk;
						var after = load(curB, I64, siteV, JitRt.offSiteProtoShape, 8, Opt.MCallOnly);
						var stored = storable(valSlot, valV, bl, full);
						curB = setRef(curB, objV, objV, JitRt.offObjS0 + slot * 8, stored, Opt.MFieldAt + (slot & 7));
						curB = setRef(curB, objV, objV, JitRt.offObjShape, after, Opt.MFieldAt + 1);
						sp--;
					// (typeof inline, its string a constant: a number, null, undefined, a boolean, a string, a boxed number, a
					// function or an object; else (a symbol, a bigint) through Haxe, the refs it may move merged after)
					case JsOp.typeof_ if (!body && slotRefs):
						var top = lc + sp - 1;
						function str(blk:MBlock, s:String):Int {
							var a = litAddr(helder.js.Seed.TYPEOF[helder.js.Seed.TYPEOF.indexOf(s)]);
							return i64Const2(blk, a.toInt(), (a >>> 32).toInt());
						}
						if (!curIsRef[top]) {
							writeVar(top, str(curB, "number"), true);
							typeofVals.set(readVar(top), true);
						}
						else {
							var v = readVar(top);
							var pre = [for (s in 0...top) curIsRef[s] ? readVar(s) : -1];
							var cleanPre = [for (s in 0...lc + ms) clean[s]];
							var fastJoin = mf.newBlock(), slow = mf.newBlock();
							var outs:Array<Int> = [];
							function to(blk:MBlock, s:String):Void {
								outs.push(str(blk, s));
								jmp(blk, fastJoin);
							}
							function test(c:Int, s:String):Void {
								var yes = mf.newBlock(), no = mf.newBlock();
								br(curB, c, yes, no);
								to(yes, s);
								curB = no;
							}
							test(cmp(curB, CEq, v, i64Const(curB, 0)), "object");
							test(cmp(curB, CEq, v, load(curB, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst)), "undefined");
							test(bin(curB, Or, I32, cmp(curB, CEq, v, load(curB, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst)),
								cmp(curB, CEq, v, load(curB, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst))), "boolean");
							var ti = load(curB, I32, v, -8, 2, Opt.MConst);
							var tf = load(curB, I32, pTypeFlags, 0, 1, Opt.MConst, false, un(curB, ZExt, I64, ti), 1);
							inline function has(bits:Int):Int
								return cmp(curB, CNe, bin(curB, And, I32, tf, i32Const(curB, bits)), i32Const(curB, 0));
							test(has(JitRt.TF_STR), "string");
							test(cmp(curB, CEq, ti, i32Const(curB, JitRt.tStrRope)), "string");
							test(has(JitRt.TF_BOXFLOAT | JitRt.TF_BOXINT), "number");
							test(has(JitRt.TF_JSFN), "function");
							test(has(JitRt.TF_JSOBJ), "object");
							jmp(curB, slow);
							var fastV = emit(fastJoin, Phi, I64);
							fastV.args = Vector.fromArrayCopy(outs);
							curB = slow;
							var bRefsP2 = emitMirStep(op, p, lc + sp, top);
							var slowV = load(curB, I64, bRefsP2, top * 8, 8, Opt.MFrame);
							var slowVals = [for (s in 0...top) curIsRef[s] ? readVar(s) : -1];
							var join = mf.newBlock();
							jmp(fastJoin, join);
							jmp(curB, join);
							curB = join;
							for (s in 0...top) if (pre[s] >= 0 && slowVals[s] >= 0) {
								var ph = emit(join, Phi, I64);
								ph.args = Vector.fromArrayCopy([pre[s], slowVals[s]]);
								writeVar(s, ph.id, true);
							}
							var ph = emit(join, Phi, I64);
							ph.args = Vector.fromArrayCopy([fastV.id, slowV]);
							writeVar(top, ph.id, true);
							typeofVals.set(ph.id, true);
							// (the slots the frame held as they are before: the fast way flushed none)
							for (s in 0...lc + ms) clean[s] = cleanPre[s] && s != top;
						}
					// (for_in_next inline: the next key and false, of an object that still has the shape it had, or undefined and
					// true at the end; else (a key gone, a proxy, a dictionary) through Haxe, the refs it may move merged after)
					case JsOp.for_in_next if (!body && slotRefs && curIsRef[lc + sp - 1] && !flipped(b, -1 - next)):
						var top = lc + sp - 1, oldTotal = lc + sp;
						var pre = [for (s in 0...oldTotal) curIsRef[s] ? readVar(s) : -1];
						var cleanPre = [for (s in 0...lc + ms) clean[s]];
						var e = pre[top];
						var keys = load(curB, I64, e, JitRt.offForInKeys, 8, Opt.MHdr);
						var i = load(curB, I32, e, JitRt.offForInI, 4, Opt.MHdr);
						var more = mf.newBlock(), end = mf.newBlock(), same = mf.newBlock(), got = mf.newBlock(), slow = mf.newBlock();
						var fastJoin = mf.newBlock();
						br(curB, cmp(curB, CLt, i, load(curB, I32, keys, 0, 4, Opt.MHdr)), more, end);
						var shape = load(more, I64, e, JitRt.offForInShape, 8, Opt.MHdr);
						var hasShape = mf.newBlock();
						br(more, cmp(more, CNe, shape, i64Const(more, 0)), hasShape, slow);
						var obj = load(hasShape, I64, e, JitRt.offForInObj, 8, Opt.MHdr);
						br(hasShape, cmp(hasShape, CEq, load(hasShape, I64, obj, JitRt.offObjShape, 8, Opt.MFieldAt + 1), shape), same, slow);
						var key = load(same, I64, load(same, I64, keys, 8, 8, Opt.MHdr), 0, 8, Opt.MElem, false, un(same, ZExt, I64, i), 8);
						br(same, cmp(same, CNe, key, i64Const(same, 0)), got, slow);
						store(got, e, bin(got, Add, I32, i, i32Const(got, 1)), JitRt.offForInI, 4, Opt.MHdr);
						var gotDone = load(got, I64, pCtx.id, CTX_BOOL_FALSE, 8, Opt.MConst);
						jmp(got, fastJoin);
						var endKey = load(end, I64, pCtx.id, CTX_UNDEF, 8, Opt.MConst);
						var endDone = load(end, I64, pCtx.id, CTX_BOOL_TRUE, 8, Opt.MConst);
						jmp(end, fastJoin);
						var fastKey = emit(fastJoin, Phi, I64), fastDone = emit(fastJoin, Phi, I64);
						fastKey.args = Vector.fromArrayCopy([key, endKey]);
						fastDone.args = Vector.fromArrayCopy([gotDone, endDone]);
						curB = slow;
						var bRefsP2 = emitMirStep(op, p, oldTotal, oldTotal);
						var slowVals = [for (s in 0...oldTotal) curIsRef[s] ? readVar(s) : -1];
						var keyOk = mf.newBlock();
						br(curB, cmp(curB, CEq, load(curB, I32, pTags.id, oldTotal, 1, Opt.MFrame), i32Const(curB, 0)), keyOk, makeBail(next, sp, sp + 2));
						curB = keyOk;
						var slowKey = load(curB, I64, bRefsP2, oldTotal * 8, 8, Opt.MFrame);
						var slowDone = load(curB, I64, bRefsP2, (oldTotal + 1) * 8, 8, Opt.MFrame);
						var join = mf.newBlock();
						jmp(fastJoin, join);
						jmp(curB, join);
						curB = join;
						for (s in 0...oldTotal) if (pre[s] >= 0 && slowVals[s] >= 0) {
							var ph = emit(join, Phi, I64);
							ph.args = Vector.fromArrayCopy([pre[s], slowVals[s]]);
							var k = slotKey[s];
							writeVar(s, ph.id, true);
							slotKey[s] = k;
						}
						var kPh = emit(join, Phi, I64), dPh = emit(join, Phi, I64);
						kPh.args = Vector.fromArrayCopy([fastKey.id, slowKey]);
						dPh.args = Vector.fromArrayCopy([fastDone.id, slowDone]);
						sp += 2;
						writeVar(oldTotal, kPh.id, true);
						writeVar(oldTotal + 1, dPh.id, true);
						// (the slots the frame held as they are before: the fast way flushed none)
						for (s in 0...lc + ms) clean[s] = cleanPre[s] && s < oldTotal;
					case JsOp.fclosure | JsOp.object | JsOp.define_field | JsOp.put_var | JsOp.put_var_init | JsOp.to_string | JsOp.new_cell | JsOp.new_cell_uninit | JsOp.close_loc | JsOp.set_name | JsOp.copy_data_properties
						| JsOp.for_of_start | JsOp.for_of_next | JsOp.iterator_close | JsOp.typeof_ | JsOp.for_in_start | JsOp.for_in_next | JsOp.in_
						| JsOp.special_object | JsOp.rest:
						var eff = helder.js.eval.SlowOps.stackEffect(code, p, op);
						var oldTotal = lc + sp;
						var via = op == JsOp.define_field && defineSite.exists(p) ? [JitRt.RT_STUB_DEFINE_FIELD, 0, lc + sp - 2, defineSite.get(p), next] : null;
						var bRefsP2 = emitMirStep(op, p, oldTotal, 0, via);
						sp += eff;
						var newTotal = lc + sp;
						// (for_of_next's value either kind: as its tag says, a bail after it where it is the other)
						var valAt = op == JsOp.for_of_next || op == JsOp.for_in_next ? newTotal - 2 : -1;
						// (what the op leaves a reference from: an op that puts its value in its operand's slot, from that one)
						var outFrom = switch op {
							case JsOp.typeof_ | JsOp.to_string | JsOp.for_in_start | JsOp.for_of_start: oldTotal - 1;
							case JsOp.in_: oldTotal - 2;
							case _: oldTotal;
						}
						for (s in 0...newTotal) {
							if (s == valAt) continue;
							var wantR = s < lc ? (locTy[s] == TY_REF) : (s < outFrom ? curIsRef[s] : true);
							if (wantR) writeVar(s, load(curB, I64, bRefsP2, s * 8, 8, Opt.MFrame), true)
							else writeVar(s, load(curB, F64, pNums.id, s * 8, 8, Opt.MFrame), false);
						}
						if (valAt >= 0) {
							var wantR = !flipped(b, -1 - next), outOk = mf.newBlock();
							var outTag = load(curB, I32, pTags.id, valAt, 1, Opt.MFrame);
							br(curB, cmp(curB, wantR ? CEq : CNe, outTag, i32Const(curB, 0)), outOk, makeBail(next, sp - 2, sp));
							curB = outOk;
							if (wantR) writeVar(valAt, load(curB, I64, bRefsP2, valAt * 8, 8, Opt.MFrame), true);
							else writeVar(valAt, load(curB, F64, pNums.id, valAt * 8, 8, Opt.MFrame), false);
						}
				case JsOp.return_:
						sp--;
						var rv = readVar(lc + sp);
						if (curIsRef[lc + sp]) {
							var isNull = cmp(curB, CEq, rv, i64Const(curB, 0));
							var two = i64Const(curB, 2);
							ret(curB, select(curB, I64, isNull, two, rv));
						} else {
							store(curB, pNums.id, rv, 0, 8, Opt.MFrame);
							ret(curB, i64Const(curB, 0));
						}
						terminated = true;
						exits = true;
					case JsOp.return_undef:
						ret(curB, i64Const(curB, 1));
						terminated = true;
						exits = true;
					case JsOp.throw_:
						emitMirStep(JsOp.throw_, p, lc + sp, 0);
						ret(curB, i64Const(curB, 1));
						terminated = true;
						exits = true;
					case _:
						return null;
				}
				p = next;
			}
			var endV = new Vector<Int>(numVars);
			for (i in 0...numVars) endV[i] = -1;
			var liveEnd = lc + sp;
			for (i in 0...lc) endV[i] = curVals[i];
			if (!exits) for (i in lc...liveEnd) {
				// (each join's slot of the kind it takes: a reference where it holds a number, STK_REF, a number where
				// that holds a reference, STK_NUM, and a reference where it isn't one, STK_BOX)
				var k = i - lc;
				for (t in succPcs) {
					var c = stkKind(t, k), wantR = c == STK_REF || c == STK_BOX;
					if (wantR == curIsRef[i] || altVals[i] >= 0) continue;
					if (c == STK_BOX) return rej('${JitTrace.name(b)}:blk_ty ' + k + " at " + t);
					fix(t, k, c == 0 ? STK_REF : c == STK_REF ? STK_NUM : STK_BOX);
				}
				if (curVals[i] >= 0) {
					endV[vv(i, curIsRef[i])] = curVals[i];
					endV[vv(i, !curIsRef[i])] = altVals[i] >= 0 ? altVals[i] : curIsRef[i] ? zeroF : zeroP;
				}
			}
			blkEnds.set(curB.id, endV);
		}

		// (joins that took the other kind of a slot than a block brought them: again, as found)
		if (fixAt != null) return tries < 12 ? prepare(b, fixAt, body, tries + 1) : rej('${JitTrace.name(b)}:blk_ty');

		// Pass 3: Resolve all cross-block variable reads using hxmc.Ssa.SsaReader (Braun et al.)!
		var nb = mf.blocks.length;
		var memo = new Vector<Int>(nb);
		var made:Array<MIns> = [];
		for (v in 0...numVars) {
			var anyRead = false;
			for (r in blkReads) if (r.v == v) { anyRead = true; break; }
			if (!anyRead) continue;
			var ends = new Vector<Int>(nb);
			for (bi in 0...nb) {
				memo[bi] = SsaReader.NOTSET;
				var ev = blkEnds.get(bi);
				ends[bi] = (ev != null && ev[v] >= 0) ? ev[v] : SsaReader.NONE;
			}
			var undefId = varTy[v] == MTy.I64 ? zeroP : zeroF;
			var reader = new SsaReader(entry, undefId, ends, memo, blk -> {
				var phi = new MIns(Phi, varTy[v]);
				phi.id = mf.vals.length;
				phi.block = blk;
				mf.vals.push(phi);
				blk.ins.insert(0, phi);
				made.push(phi);
				return phi.id;
			}, (phiId, args) -> {
				mf.vals[phiId].args = args;
			});
			for (r in blkReads) {
				if (r.v == v) r.placeholder.a = reader.readEntry(r.blk);
			}
			reader.finish();
		}
		// (a join whose ways all bring one value: that value, not a phi the register allocator moves on each way)
		hxmc.Ssa.trivialPhis(mf.vals, made);

		var nums = b.numConsts == null ? new Vector<Float>(0) : b.numConsts.copy();
		// (a function that calls, without a loop: a body where it may be one, its calls as cheap as slots code's)
		var bodyAt = !body && bodies && !loop;
		// (where no slots code runs (MirTier), a function without a loop that allocates or leaves an op to Haxe runs
		// in run mode as a loop's does, through mir_call; one that calls out where it has WHOLE_WORDS of bytecode a
		// call: its calls to compiled code direct (DNL), the rest a mir_call each. With 16, parse5 runs 17% faster than
		// with none (its tokenizer's states compiled, called from _callState's), apps/js/bench and acorn as before)
		var whole = !JitMem.isArm64() && (outCalls == 0 || code.length >= WHOLE_WORDS * outCalls);
		if (hasGcCall && !loop && !body && !whole) return bodyAt ? prepare(b, stkAt, true) : rej('${JitTrace.name(b)}:gc ${gcOp >= 0 ? JitTrace.opName(gcOp) : ""}');
		// (without a loop only a leaf's MIR runs, entered by compiled callers: one that writes, a leaf where its
		// bails all come before its first write)
		if (hasSideEffect && !loop && lateBail && !body && !whole) return bodyAt ? prepare(b, stkAt, true) : rej('${JitTrace.name(b)}:fx');
		// (a call through mir_call costs ~45 ns more than SlotsJit's, and an op MirJit leaves to Haxe (an object,
		// its fields) in a loop ~25 ns more than SlotsJit's stub: MirJit pays where each has 32 words of the
		// function's bytecode around it, apps/js/bench's richards and crypto-sha256)
		// (where MirTier runs it, a no only for now: compiled whatever they cost once it ran as often again as they cost,
		// b.mirUngated, the interpreter costing more than they do; acorn 42k instructions a word to 21k)
		// (a loop's calls as a body's: through SlotsJit's stubs, not mir_call)
		if (loopCalls > 0 && !body && bodies) return prepare(b, stkAt, true);
		var callCost = bridged * CALL_WORDS + bridgedJs * JS_CALL_WORDS + steps * STEP_WORDS;
		if (callCost > code.length && !body && !b.mirUngated) {
			lastExcess = Std.int((callCost + code.length - 1) / code.length);
			return rej('${JitTrace.name(b)}:calls=${bridged}+${bridgedJs}js+${steps}steps');
		}
		b.mirRefEls = refEls;
		b.mirUnboxAt = unboxAt;
		// (a leaf: what a compiled caller enters and, where it bails, runs the call again from the interpreter: none that
		// writes and then may bail)
		var job = new MirJob(mf, abi, nums, lc, lc + ms, osr < 0 && !body && !hasGcCall && (!hasSideEffect || !loop && !lateBail));
		if (awaits.length > 0) job.awaits = awaits;
		job.body = body;
		job.osr = osr;
		if (osr == OSR_ALL) job.osrPcs = osrPcs;
		job.depth = callDepth;
		return job;
	}

	// Execute a MirCompiled function on Frame `f`!
	// Handles:
	//   - status == 0: numeric return in Slots.nums[base]
	//   - status == 1: undefined return
	//   - status == 2: null return
	//   - status > 2:  ref return (unboxes boxed numbers!)
	//   - status == -1: atomic entry bailout (returns false -> SlotsJit runs from pc=0)
	//   - status < -1: @cold mid-function deopt -> restores flushed refs with GC barriers & calls Run.jitResume(f)!
	//   (entryPc: the loop header the interpreter is at, for code compiled with OSR_ALL)
	public static function run(comp:MirCompiled, f:Frame, entryPc = 0):Bool {
		// (its direct calls' contexts past its own, their slots past its 128)
		if (!enabled || comp == null || mirDepth + comp.depth >= MAX_MIR_DEPTH - 1 || f.base + (comp.depth + 1) * 128 > Slots.LIMIT) return false;
		var d = mirDepth++;
		var ctx = mirCtxBase.add(d * CTX_STRIDE);
		var bRefs = bailRefsBase.add(d * BAIL_REFS_STRIDE);
		var prevFrame = curFrame, prevCtx = curCtx, prevBailRefs = curBailRefs;
		curFrame = f;
		curCtx = ctx;
		curBailRefs = bRefs;
		var base = f.base;
		ctxFrames[d] = f;
		Mem.setI64(ctx, CTX_STATE, (0 : I64));
		Mem.setI32(ctx, CTX_GC, -1);
		refreshCtx(ctx, f);

		var status:I64 = JitCall.call6Fast(
			comp.entry,
			f.S.ptr(base),
			Slots.nums.ptr(base),
			Slots.tags.ptr(base),
			comp.numConsts,
			ctx.toI64(),
			(entryPc : I64)
		);
		mirDepth = d;
		curFrame = prevFrame;
		curCtx = prevCtx;
		curBailRefs = prevBailRefs;

		if (status == (-2 : I64)) {
			var err:Dynamic = thrownError;
			thrownError = null;
			throw err;
		}
		if (status == (0 : I64)) {
			runCount++;
			outIsNum = true;
			outNum = Slots.nums[base];
			return true;
		}
		if (status == (1 : I64)) {
			runCount++;
			outIsNum = false;
			outVal = Lib.undef();
			return true;
		}
		if (status == (2 : I64)) {
			runCount++;
			outIsNum = false;
			outVal = null;
			return true;
		}
		// (the young space full where it allocated: this call interpreted, whose allocation takes the next, not a guess
		// that failed; one before any effect likewise, from where it was entered. An op it gave Haxe before it, as the
		// arguments object a function makes first, moved the Frame's pc and sp: put back, or the interpreter would go on
		// from the middle of that op)
		if (status == YOUNG_FULL) {
			f.pc = entryPc;
			f.sp = f.stackBase;
			return false;
		}
		if (status == (-1 : I64) || status <= -ATOMIC) {
			bailoutCount++;
			comp.bails++;
			noteBail(comp, f.c.code, status, f.base);
			if (JitTrace.on()) JitTrace.bail(f.c.code, "mir", atomicPc(f.c.code, status), "entry", comp.bails);
			f.pc = entryPc;
			f.sp = f.stackBase;
			return false;
		}
		if (status < (-2 : I64)) {
			// @cold mid-function deopt: restore flushed I64 refs with GC write barriers and resume in Run.hx!
			var enc = (-(status)).toInt();
			var pc = (enc >>> 8) & 0xfffff;
			var sp = enc & 0xff;
			var young = enc & YOUNG != 0;
			if (!young) {
				bailoutCount++;
				midBailoutCount++;
				comp.bails++;
				if (JitTrace.on()) JitTrace.bail(f.c.code, "mir", pc, enc & AFTER != 0 ? "after" : "guard", comp.bails);
			}
			if (pc == 0 && comp.osr < 0) return false;
			var maskLo = Mem.getI64(ctx, CTX_BAIL_MASK_LO);
			var maskHi = Mem.getI64(ctx, CTX_BAIL_MASK_HI);
			var total = comp.localCount + sp;
			if (!slotRefs) for (s in 0...total) {
				var hasRef = s < 64 ? ((maskLo >> s) & (1 : I64)) != (0 : I64) : ((maskHi >> (s - 64)) & (1 : I64)) != (0 : I64);
				if (hasRef && !Slots.tags[base + s]) {
					var p = Mem.getPtr(bRefs, s * 8);
					f.S[base + s] = p.isNull() ? null : Mem.obj(p);
				}
			}
			untagNums(f, base, base + total);
			if (!young) flip(comp, f, f.c.code, pc, sp, enc & AFTER != 0);
			f.pc = pc;
			f.sp = base + total;
			var r:Dynamic = Run.jitResume(f);
			if (helder.js.Kind.number(r)) {
				outIsNum = true;
				outNum = (r : Float);
			} else {
				outIsNum = false;
				outVal = r;
			}
			return true;
		}
		runCount++;
		var rv:Dynamic = Mem.obj(Ptr.ofI64(status));
		if (helder.js.Kind.number(rv)) {
			outIsNum = true;
			outNum = (rv : Float);
		} else {
			outIsNum = false;
			outVal = rv;
		}
		return true;
	}
}
// A MirJit body's instruction selection: without X19..X28, its refs, nums, tags, numConsts, meta entry and shared
// roots read from SlotsJit's registers where stubCall leaves them
class BodyIsel extends hxmc.a64.Isel {
	static final PINS = [19, 20, 21, 22, -1, 23, 26, 25];

	public function new(abi:hxmc.Abi) {
		super(abi);
		gprs = haxe.ds.Vector.fromArrayCopy([9, 10, 11, 12, 13, 14, 15, 0, 1, 2, 3, 4, 5, 6, 7, 8]);
	}

	override function param(i:hxmc.Mir.MIns) {
		if (i.imm >= 0 && i.imm < PINS.length && PINS[i.imm] >= 0) {
			vreg[i.id] = PINS[i.imm];
			return;
		}
		super.param(i);
	}
}

#else
class MirJit {
	public static var enabled = false;
	public static var compiledCount(default, null) = 0;
	public static var inlinedCount(default, null) = 0;
	public static var directCallCount(default, null) = 0;
	public static var runCount(default, null) = 0;
	public static var bailoutCount(default, null) = 0;
	public static var midBailoutCount(default, null) = 0;
	public static var totalBytes(default, null) = 0;
	public static var rejectLog:Array<String> = [];

	static inline function rej(reason:String):Dynamic {
		if (rejectLog.length < 30) rejectLog.push(reason);
		if (JitStats.on) JitStats.count("mir rejects (attempts)", JitStats.why(reason));
		return null;
	}
	public static var outIsNum = false;
	public static var outNum = 0.0;
	public static var outVal:Dynamic = null;
	public static inline function compile(b:Code):Dynamic return null;
	public static inline function run(comp:Dynamic, f:Frame):Bool return false;
	public static inline function leafCtxPtr():hxmc.unsafe.Ptr return hxmc.unsafe.Ptr.nil();
	public static inline function callLeaf(comp:Dynamic, refs:hxmc.unsafe.Ptr, nums:hxmc.unsafe.Ptr, tags:hxmc.unsafe.Ptr, self:Dynamic, ccRefs:Dynamic, consts:Dynamic):hxmc.I64 return (-1 : hxmc.I64);
	public static inline function leafCtx(comp:Dynamic, self:Dynamic, ccRefs:Dynamic, consts:Dynamic):hxmc.unsafe.Ptr return hxmc.unsafe.Ptr.nil();
	public static inline function leafAt(comp:Dynamic, ctx:hxmc.unsafe.Ptr, refs:hxmc.unsafe.Ptr, nums:hxmc.unsafe.Ptr, tags:hxmc.unsafe.Ptr):hxmc.I64 return (-1 : hxmc.I64);
	public static inline function noteBail(comp:Dynamic, b:Code, st:hxmc.I64, argsAt = -1):Void {}
	public static inline var YOUNG_FULL:hxmc.I64 = -(((1 : hxmc.I64) << 40) + ((1 : hxmc.I64) << 30));
	public static inline function entryPtr(comp:Dynamic):hxmc.unsafe.Ptr return hxmc.unsafe.Ptr.nil();
	public static inline function numConstsPtr(comp:Dynamic):hxmc.unsafe.Ptr return hxmc.unsafe.Ptr.nil();
	public static inline function isLeafComp(comp:Dynamic):Bool return false;
	public static inline function isBodyComp(comp:Dynamic):Bool return false;
	public static var bodies = false;
	public static var async = false;
	public static var finished(default, null) = 0;
	public static var installed(default, null) = 0;
	public static inline function submit(b:Code, owner:Dynamic):Bool return false;
	public static inline function poll(f:(Dynamic, Dynamic) -> Void):Void {}
	public static inline function flush(f:(Dynamic, Dynamic) -> Void):Void {}
}
#end
