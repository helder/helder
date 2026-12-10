package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.Frames;
import helder.js.Kind;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Symbols.JsSymbol;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.Operators;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Run;
import helder.js.eval.Slots;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import hxmc.I64;
import hxmc.rt.Str;
import hxmc.rt.Types;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.Struct;
import hxmc.unsafe.UInt8;

@:hxmc.unsafe(gc)
class SlotsCompiled {
	// Off-heap 40-byte struct (+ numConsts tail at +40):
	//   [+0]  fastEntry:Ptr
	//   [+8]  numConsts:Ptr
	//   [+16] argCount:Int32
	//   [+20] localCount:Int32
	//   [+24] frameSize:Int32 (localCount + maxStack)
	//   [+28] flags:Int32 (bit 0: needArgs, bit 1: strict || isArrow, bit 2: isClassConstructor)
	//   [+32] budget:Int32 (countdown to MirJit or feedback-baked specialization, in bytecode words run: a call
	//         CALL_UNITS, a loop's turn its body's length; 0 = done/disabled)
	//   [+36] mirLeafBails:Int32 (bails of the direct MIR leaf entry)
	//   [+40] mirEntry:Ptr, [+48] mirNumConsts:Ptr
	public final info:Ptr;
	public final osrPcs:Null<Array<Int>>;
	public var osrAddrs:Null<Array<Ptr>>;
	final osrHeights:Null<Array<Int>>;
	public final enterFromHaxe:Bool;
	public var specialized:Bool = false;
	public var mir:Dynamic = null;
	public var mirEntry:Dynamic = null;

	public function new(info:Ptr, enterFromHaxe:Bool, ?osrPcs:Array<Int>, ?osrAddrs:Array<Ptr>, ?osrHeights:Array<Int>) {
		this.osrHeights = osrHeights;
		this.info = info;
		this.enterFromHaxe = enterFromHaxe;
		this.osrPcs = osrPcs;
		this.osrAddrs = osrAddrs;
	}

	public inline function osrHeight(pc:Int):Int return osrHeights[osrPcs.indexOf(pc)];

	public function findOsr(pc:Int):Ptr {
		if (osrPcs == null) return Ptr.nil();
		for (i in 0...osrPcs.length) if (osrPcs[i] == pc) return osrAddrs[i];
		return Ptr.nil();
	}
}

// Who waits for a MIR job: its entry and the function that sent it.
private class MirOwner {
	public final entry:MirEntry;
	public final comp:Dynamic;
	public final loop:Bool;

	public function new(entry:MirEntry, comp:Dynamic, loop:Bool) {
		this.entry = entry;
		this.comp = comp;
		this.loop = loop;
	}
}

// A template's MIR for the functions whose constants read the same: MIR bakes
// the sites' slots and the numbers, which a template's functions don't share.
private class MirEntry {
	final keys:Array<Null<String>>;
	public var mir:Dynamic = null;
	public var tried = false;
	// (on the worker: the functions sharing it keep counting down until it lands)
	public var pending = false;

	public function new(keys:Array<Null<String>>) {
		this.keys = keys;
	}

	public static function keysOf(b:Code):Array<Null<String>> {
		final keys:Array<Null<String>> = ['${b.argCount}/${b.needArgs}/${b.strict || b.isArrow}/${b.isClassConstructor}'];
		if (b.numConsts != null) for (n in b.numConsts) keys.push(n == 0 && 1 / n < 0 ? '#-0' : '#' + n);
		if (b.consts != null) for (c in b.consts) keys.push(Std.isOfType(c, Sites.Site) ? '.' + (cast c : Sites.Site).key : Kind.string(c) ? '"' + c : Kind.number(c) ? '#' + c : null);
		return keys;
	}

	public function fits(other:Array<Null<String>>):Bool {
		if (other.length != keys.length) return false;
		for (i in 0...keys.length) if (keys[i] != other[i]) return false;
		return true;
	}
}

// A function's machine code, which holds nothing of its own: the same bytecode with as many constants shares it
// (a page loaded again, its functions made anew).
@:hxmc.unsafe(gc)
private class Template {
	public final code:Vector<Int>;
	public final consts:Int;
	public final locals:Int;
	// (the type names it compares typeof's answer to: constant, name)
	public final names:Array<Dynamic> = [];
	// (the constants that are property names, those an object literal defines)
	public final sites:Array<Int> = [];
	public final defines:Array<Int> = [];
	public var entry:Ptr = Ptr.nil();
	public var enterFromHaxe = false;
	public var osrPcs:Null<Array<Int>> = null;
	public var osrAddrs:Null<Array<Ptr>> = null;
	public var osrHeights:Null<Array<Int>> = null;
	final mirs:Array<MirEntry> = [];

	public function new(b:Code) {
		code = b.code;
		consts = b.consts == null ? 0 : b.consts.length;
		locals = b.localCount;
	}

	public function mirFor(b:Code):Null<MirEntry> {
		var keys = MirEntry.keysOf(b);
		for (e in mirs) if (e.fits(keys)) return e;
		if (mirs.length >= 16) return null;
		var e = new MirEntry(keys);
		mirs.push(e);
		return e;
	}

	public function fits(b:Code):Bool {
		if (b.localCount != locals || b.code.length != code.length || (b.consts == null ? 0 : b.consts.length) != consts) return false;
		for (i in 0...code.length) if (code[i] != b.code[i]) return false;
		var i = 0;
		while (i < names.length) {
			var c:Dynamic = b.consts[names[i]];
			if (!Kind.string(c) || (c : String) != (names[i + 1] : String)) return false;
			i += 2;
		}
		return true;
	}
}

// Compact ARM64 Baseline JIT operating directly in-place on Slots (Slots.refs / Slots.nums / Slots.tags).
//
// Design invariants:
//   1. Zero-copy shadow stack: locals and operands stay in Slots.refs (hxmc shadow stack),
//      Slots.nums (off-heap double*), and Slots.tags (off-heap uint8*).
//   2. Thread stays in RUNNING state (entered via Mem.callRef2, helpers via @:hxmc.export):
//      no rt_blocking_enter/leave atomic barriers; no other thread can collect between helpers.
//   3. Zero GC pointers in callee-saved registers (X19..X25, X28 hold only shadow-stack or malloc'd
//      addresses, or numbers: X28 the running function's base). Per-call GC roots [frame, consts,
//      refs, self, fn] live in a shadow-stack meta entry (X23, META bytes) that hxmc's collector
//      scans and updates in place; shared ones [undef, UNINIT, globalObject, frames, ...] at X26.
//   3b. A call made in compiled code makes no Frame and leaves Run.top/depth/activeDepth as they are:
//      its entry's frame is null until a helper needs one (stubFrame makes it, and its callers', as
//      Run.enter would have), and a call whose Frame was made puts Run's state back on return.
//   4. Static operand-stack height (spAt[pc]) eliminates runtime SP tracking and uses constant
//      ARM64 immediate offsets for every slot access.
//   5. All slow paths live out-of-line at the end of each function for tight hot-loop I-cache.
// What stubClosure copies to make a function of a Code (Run.closureOf's, before its closure), and where each of its
// closure's variables comes from: a slot of the function that makes it, or (-1 - i) that one's closure's i
@:access(helder.js.eval.Run)
class FnTemplate {
	public final fn:JsFunction;
	public final vars:Null<Vector<Int>>;

	function new(fn:JsFunction, vars:Null<Vector<Int>>) {
		this.fn = fn;
		this.vars = vars;
	}

	public function stale():Bool
		return (fn.code : Closure).realm != Run.currentRealm;

	// (made, c the closure of the function that makes it, of a function as Run.closureOf made it: null where it did not)
	public static function of(b:Code, c:Closure, made:JsFunction):Null<FnTemplate> {
		if (b.funcKind != FuncKind.NORMAL || Lib.runCode == null || made.code == null) return null;
		var fn = new JsFunction(Builtins.FunctionProto, made.kind, b.name, b.definedArgCount);
		if (fn.hasOwn("name")) return null;
		var cvs = b.closureVars, n = cvs.length, argCount = c.code.argCount;
		if (n == 0) {
			fn.code = made.code;
			return new FnTemplate(fn, null);
		}
		fn.code = new Closure(b, Run.EMPTY_REFS);
		var vars = new Vector<Int>(n);
		for (i in 0...n) {
			var cv = cvs[i];
			vars[i] = cv.isLocal ? (cv.isArg ? cv.varIdx : argCount + cv.varIdx) : -1 - cv.varIdx;
		}
		return new FnTemplate(fn, vars);
	}
}

// A function's compiled code called over and over from Haxe (a built-in's callback): its Frame, meta entry and
// arguments made once, each call only its arguments and the entry; close puts Run's state back. args: 64 bytes of
// the caller's stack
@:access(helder.js.eval.Run)
@:access(helder.js.eval.jit.SlotsJit)
@:hxmc.unsafe(gc)
class Callback {
	var nf:Frame;
	var cbase = 0;
	var ac = 0;
	var lc = 0;
	var frameSize = 0;
	var d = 0;
	var prevActive = 0;
	var oldTop = 0;
	var oldDepth = 0;
	var meta:Ptr;
	var args:Ptr;
	var refsPtr:Ptr;
	var u:Dynamic;
	// (fn where MirJit made it a leaf, entered as the call stub enters it; what tiering it up waits for close)
	var leaf:Dynamic = null;
	var self:Dynamic = null;
	var ccRefs:Dynamic = null;
	var consts:Dynamic = null;
	var comp:SlotsCompiled;
	var code:Code;
	var tierUp = false;

	function new() {}

	// (null where fn's code is not compiled, or there is no room: the caller calls it as before. Inline: the meta
	// entries it takes from rt_sp, the shadow stack, are the caller's frame's, which a function of its own would give
	// back as it returns)
	public static inline function open(rawFn:JsFunction, rawSelf:Dynamic, n:Int, args:Ptr):Null<Callback> {
		if (!Jit.enabled || !SlotsJit.enabled || !SlotsJit.available) return null;
		var jfn = rawFn;
		if (jfn.boundFn != null && jfn.boundArgs == null && jfn.bits & JsObject.PROXY == 0) {
			rawSelf = jfn.boundSelf;
			jfn = jfn.boundFn;
		}
		var cc:Run.Closure = jfn.code;
		if (cc == null || jfn.kind >= JsFunction.BASE || jfn.bits & JsObject.PROXY != 0 || cc.realm != Run.currentRealm) return null;
		var cb = cc.code;
		if (cb.funcKind != FuncKind.NORMAL || cb.needArgs) return null;
		if (cb.code == null) Resolve.ensureCompiled(cb);
		if ((cb.jitState == 0 || cb.jitState == 6) && n >= 4) {
			var sj = SlotsJit.compile(cb);
			if (sj != null) {
				cb.jitEntry = sj;
				cb.jitState = 5;
			}
		}
		if (cb.jitState != 5) return null;
		var comp:SlotsCompiled = cast cb.jitEntry;
		if (comp == null) return null;
		var tierUp = false;
		if (!comp.specialized) {
			var bud = Mem.getI32(comp.info, 32);
			if (bud > n * SlotsJit.CALL_UNITS) Mem.setI32(comp.info, 32, bud - n * SlotsJit.CALL_UNITS) else tierUp = bud != 0;
		}
		if (MirJit.finished != MirJit.installed) MirJit.poll(SlotsJit.landMir);
		var lc = cb.localCount;
		var frameSize = lc + cb.maxStack;
		var cbase = Run.top;
		if (cbase + frameSize > Slots.end || Run.depth >= SlotsJit.FAST_FRAMES) return null;
		var frames = Run.jitFrames();
		var d = Run.depth;
		var nf = frames[d];
		if (nf == null) return null;

		var c = new Callback();
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		var u = Lib.undef();
		var info = comp.info;
		var cself:Dynamic = Run.thisOf(cb, rawSelf);
		nf.fn = jfn;
		nf.c = cc;
		nf.self = cself;
		nf.newTarget = u;
		nf.args = null;
		nf.caller = d > 0 ? frames[d - 1] : null;
		nf.S = S;
		nf.base = cbase;
		nf.stackBase = cbase + lc;
		nf.sp = cbase + lc;
		nf.pc = 0;
		nf.savedTop = cbase;

		var meta = Mem.tlsGet("rt_sp");
		var sharedMeta = meta.add(SlotsJit.slab(d));
		var nextMeta = sharedMeta.add(SlotsJit.SHARED);
		Mem.tlsSet("rt_sp", nextMeta);
		if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
		Mem.setRef(meta, 0, nf);
		Mem.setRef(meta, 8, cb.consts);
		Mem.setRef(meta, 16, cc.refs);
		Mem.setRef(meta, 24, cself);
		SlotsJit.share(sharedMeta, u, frames);

		Mem.setPtr(args, 8, N.ptr(cbase));
		Mem.setPtr(args, 16, T.ptr(cbase));
		Mem.setPtr(args, 24, Mem.getPtr(info, 8));
		Mem.setPtr(args, 32, meta);
		Mem.setPtr(args, 40, SlotsJit.rtTable);
		Mem.setPtr(args, 48, sharedMeta);
		Mem.setPtr(args, 56, Mem.getPtr(info, 0));
		Mem.setPtr(args, 64, Ptr.nil());

		c.nf = nf;
		c.cbase = cbase;
		c.ac = cb.argCount;
		c.lc = lc;
		c.frameSize = frameSize;
		c.d = d;
		c.prevActive = Run.activeDepth;
		c.oldTop = Run.top;
		c.oldDepth = Run.depth;
		c.meta = meta;
		c.args = args;
		c.refsPtr = S.ptr(cbase);
		c.u = u;
		c.comp = comp;
		c.code = cb;
		c.tierUp = tierUp;
		if (comp.mir != null && Mem.getI32(info, 28) & 16 != 0 && cb.argCount <= 3) {
			c.leaf = comp.mir;
			c.self = cself;
			c.ccRefs = cc.refs;
			c.consts = cb.consts;
		}
		Run.top = cbase + frameSize;
		Run.depth = d + 1;
		if (d + 1 > Run.highDepth) Run.highDepth = d + 1;
		Run.activeDepth = d;
		return c;
	}

	public function call3(x:Dynamic, y:Dynamic, z:Dynamic):Dynamic {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		if (ac > 0) Run.storeVal(S, N, T, cbase, x);
		if (ac > 1) Run.storeVal(S, N, T, cbase + 1, y);
		if (ac > 2) Run.storeVal(S, N, T, cbase + 2, z);
		if (leaf != null) {
			var st:I64 = MirJit.callLeaf(leaf, refsPtr, N.ptr(cbase), T.ptr(cbase), self, ccRefs, consts);
			if (st == (0 : I64)) return (N[cbase] : Dynamic);
			if (st == (1 : I64)) return u;
			if (st == (2 : I64)) return null;
			if (st > (2 : I64)) return Mem.obj(Ptr.ofI64(st));
			SlotsJit.leafBail(comp.info, st);
			var bails = Mem.getI32(comp.info, 36) + (st == MirJit.YOUNG_FULL ? 0 : 1);
			Mem.setI32(comp.info, 36, bails);
			if (bails >= 8) {
				Mem.setI32(comp.info, 28, Mem.getI32(comp.info, 28) & ~16);
				leaf = null;
			}
		}
		var li = ac < 3 ? ac : 3;
		while (li < lc) {
			T[cbase + li] = false;
			S[cbase + li] = u;
			li++;
		}
		nf.pc = 0;
		nf.sp = cbase + lc;
		Mem.setPtr(args, 0, refsPtr);
		calling = true;
		Mem.callRef2(SlotsJit.stubEnter, nf, args);
		calling = false;
		var status = Mem.getI32(args, 0);
		if (status == -2) {
			var je:Dynamic = SlotsJit.thrownError;
			SlotsJit.thrownError = null;
			return resume(je);
		}
		if (status == 1) return u;
		var ri = cbase + (status >> 2);
		return T[ri] ? (N[ri] : Dynamic) : S[ri];
	}

	// (call3 has no try of its own: its caller's catches what call3 threw, and resumes it here, calling)
	public var calling = false;

	// (a throw in it: where it catches, the interpreter runs the rest; else it leaves for the caller's close)
	public function resume(je:Dynamic):Dynamic {
		calling = false;
		var at = Run.activeDepth;
		Run.activeDepth = prevActive;
		var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
		Run.top = cbase + frameSize;
		Run.depth = d + 1;
		Run.activeDepth = d;
		return rv;
	}

	public function close():Void {
		Mem.tlsSet("rt_sp", meta);
		Run.top = oldTop;
		Run.depth = oldDepth;
		Run.activeDepth = prevActive;
		leaf = null;
		SlotsJit.leafFailed(code, comp);
		if (tierUp && !comp.specialized) {
			tierUp = false;
			Mem.setI32(comp.info, 32, SlotsJit.CALL_UNITS);
			SlotsJit.maybeSpecialize(code);
		}
	}
}

@:access(helder.js.eval.Run)
@:hxmc.unsafe(gc)
class SlotsJit {
	public static var enabled = true;
	public static var threshold = 8;
	public static var specializeEnabled = false;
	public static var specializeThreshold = 64;
	// (a function's budget before MirJit compiles it, in bytecode words run: what V8's interrupt budget is
	// for Maglev. A loop's turns spend their body's length, a call CALL_UNITS)
	public static var mirLoopBudget = 1 << 16;
	public static var mirCallBudget = 64 * CALL_UNITS;
	static inline var CALL_UNITS = 16;
	public static var compiledCount(default, null) = 0;
	public static var specializedCount(default, null) = 0;
	public static var polyIcCount(default, null) = 0;

	public static inline var DOM_INT = 1;
	public static inline var DOM_NODE = 2;
	public static inline var DOM_OWNER_DOC = 3;
	public static inline var DOM_PARENT_EL = 4;
	public static inline var DOM_EL_STR = 5;
	public static inline var DOM_EL_CACHED_STR = 6;

	static inline var MAX_SLOTS = 512;
	// (no argument)
	static inline var NONE = -0x7FFFFFFF;
	static inline var MAX_BC_LEN = 4096;
	static inline var META_SLAB = 128;
	// A meta entry: [frame, consts, refs, self, fn, at]. A call made in compiled code makes none of its Frame: its entry's
	// frame is null, fn and `at` (argStart | dst << 10 | pc << 20, the caller's: below 2^32, never a heap address) keep
	// what sj_frame makes it from when a helper needs one
	static inline var META = 48;
	static inline var FAST_FRAMES = 256;

	// Reusable compiler scratch buffers (avoid per-compile Map/Array churn)
	static final spAtBuf:Array<Int> = [];
	static final labelAtBuf:Array<Int> = [];
	static final workBuf:Array<Int> = [];
	static final backBuf:Array<Int> = [];

	// typeFlags bitmask
	static inline var TF_JSOBJ = 1;
	static inline var TF_JSARR = 2;
	static inline var TF_JSFN = 4;
	static inline var TF_STR = 8;
	static inline var TF_BOXFLOAT = 16;
	static inline var TF_BOXINT = 32;
	static inline var TF_BOXBOOL = 64;
	static inline var TF_TYPED = 128;

	// rtTable indices (X24)
	static inline var RT_TYPE_FLAGS = 0;
	static inline var RT_BOOL_FALSE = 1;
	static inline var RT_BOOL_TRUE = 2;
	static inline var RT_SMALL_INTS = 3;
	static inline var RT_SHAPES_EPOCH = 4;
	static inline var RT_YOUNG_START = 5;
	static inline var RT_YOUNG_END = 6;
	static inline var RT_WRITE_BARRIER = 7;
	static inline var RT_HX_BOX_FLOAT = 8;
	static inline var RT_RUN_TOP = 9;
	static inline var RT_RUN_DEPTH = 10;
	static inline var RT_RUN_HIGH_DEPTH = 11;
	static inline var RT_RUN_ACTIVE_DEPTH = 12;
	static inline var RT_RUN_LEX_EPOCH = 13;
	static inline var RT_SLOTS_END = 14;
	static inline var RT_STUB_SET_REF_WB = 15;
	static inline var RT_STUB_GET_FIELD = 16;
	static inline var RT_STUB_GET_FIELD_MISS = 17;
	static inline var RT_STUB_PUT_FIELD = 18;
	static inline var RT_STUB_GET_ARRAY_EL = 19;
	static inline var RT_STUB_PUT_ARRAY_EL = 20;
	static inline var RT_STUB_GET_VAR = 21;
	static inline var RT_STUB_CALL = 22;
	static inline var RT_STUB_CALL_METHOD = 23;
	static inline var RT_H_GET_FIELD = 24;
	static inline var RT_H_PUT_FIELD = 25;
	static inline var RT_H_GET_ARRAY_EL = 26;
	static inline var RT_H_PUT_ARRAY_EL = 27;
	static inline var RT_H_GET_LENGTH = 28;
	static inline var RT_H_CALL = 29;
	static inline var RT_H_CALL_METHOD = 30;
	static inline var RT_H_CALL_CTOR = 31;
	static inline var RT_H_BINOP = 32;
	static inline var RT_H_UNOP = 33;
	static inline var RT_H_CMP = 34;
	static inline var RT_H_CMP_LOC_NUM = 35;
	static inline var RT_H_TRUTH = 36;
	static inline var RT_H_LOC_SLOW = 37;
	static inline var RT_H_VAR_OP = 38;
	static inline var RT_H_MISC = 39;
	static inline var RT_H_EXIT = 40;
	static inline var RT_STUB_EQ = 41;
	public static inline var RT_STUB_GET_FIELD_PRIM = 42;
	static inline var RT_H_DEFINE_FIELD = 43;
	static inline var RT_H_NEW_CELL = 44;
	public static inline var RT_STUB_DEFINE_FIELD = 45;
	static inline var RT_RUN_CLEAN_ARRAY_EPOCH = 46;
	static inline var RT_TLS_BASE = 47;
	static inline var RT_HEAD_REF = 48;
	static inline var RT_HEAD_OBJECT = 49;
	static inline var RT_STUB_NEW_CELL = 50;
	static inline var RT_STUB_OBJECT = 51;
	static inline var RT_STUB_TRUTH = 52;
	static inline var RT_STUB_FOR_IN_NEXT = 53;
	static inline var RT_DOM_INFO = 54;
	public static inline var RT_MIR_LEAF_CTX = 55;
	static inline var RT_MIR_LEAF_BAILS = 56;
	static inline var RT_STUB_FRAME = 57;
	static inline var RT_H_FRAME = 58;
	// (JitStats': calls made in compiled code, to SlotsJit and to MirJit leaves; counted only where it is on)
	static inline var RT_STATS = 59;
	static inline var RT_H_MISC_NF = 60;
	static inline var RT_STUB_TYPEOF = 61;
	static inline var RT_STUB_ADD = 62;
	static inline var RT_STUB_FOR_OF_NEXT = 63;
	static inline var RT_HEAD_ROPE = 64;
	static inline var RT_STUB_CLOSURE = 65;
	static inline var RT_HEAD_FN = 66;
	static inline var RT_HEAD_CLOSURE = 67;
	static inline var RT_HEAD_REFS = 68;
	static inline var RT_STUB_ARRAY = 69;
	static inline var RT_HEAD_ARRAY = 70;
	static inline var RT_HEAD_JS_ARRAY = 71;
	static inline var RT_HEAD_NUMS = 72;
	static inline var RT_EMPTY_NUMS = 73;
	static inline var RT_STUB_CALL_CTOR = 74;
	static inline var RT_H_CALL_CTOR_NF = 75;
	static inline var RT_H_ENTER_ARGS = 76;
	// (the last bail of a leaf entered directly: its status and its function's info, for dropLeaf's flip)
	static inline var RT_LEAF_BAIL_ST = 77;
	static inline var RT_LEAF_BAIL_INFO = 78;
	static inline var RT_H_MAP = 79;
	// (a MirJit body's: the context its code shares, and the Haxe its bridged ops and its bails go to)
	public static inline var RT_MIR_BODY_CTX = 80;
	static inline var RT_STUB_MIR_STEP = 81;
	// (MirJit's, where it is built: MirJit.ensureCtx)
	public static inline var RT_H_MIR_BAIL = 82;
	public static inline var RT_H_MIR_STEP = 83;
	public static inline var RT_STUB_BODY_CALL = 84;
	public static inline var RT_STUB_BODY_CALL_METHOD = 85;
	static inline var RT_COUNT = 86;

	// The shared roots at X26: [undef, UNINIT, globalObject, frames, currentRealm, Shapes.string, StringProto, lookupMeta,
	// lookupKeys, ArrayProto, ObjectProto, Shapes.object, "", typeof's answers from SH_TYPEOF, an array iterator's next]
	static inline var SH_TYPEOF = 13;
	static inline var SH_ARRAY_NEXT = 20;
	static inline var SH_ADDS = 21;
	static inline var SH_ARRAY = 22;
	// (the global Number at the start: MirJit's Number(x) inline)
	public static inline var SH_NUMBER = 23;
	// (the shape of a function whose first key is its data `prototype`: stubCallCtor's `this` takes s0's)
	static inline var SHARED = 192;
	static final typeofNames = ["undefined", "object", "boolean", "number", "string", "function", "symbol"];
	// (the transitions keyed puts took: [shape, key, the shape after, -] by the key's hash and the shape's id)
	static inline var ADDS = 4096;
	static final adds = new Vector<Dynamic>(ADDS * 4);

	static var initialized = false;
	static var available = false;
	static var rtTable:Ptr = Ptr.nil();
	static var typeFlags:Ptr = Ptr.nil();
	static var domInfo:Ptr = Ptr.nil();
	static var domNodeFlags:Ptr = Ptr.nil();
	static var stubEnter:Ptr = Ptr.nil();

	static var stubGetFieldMissOff = 0;

	// (where the thread's block, X27, keeps hxmc's young space: rt_young_ptr, and rt_young_limit after it; -1: not found, nothing
	// allocated by compiled code itself)
	public static var offYoung = -1;
	public static var youngTlsPtr:Ptr = Ptr.nil();

	static var tHole = -1;
	static var tStrRope = -1;
	static var tJsIterator = -1;
	static var tJsArguments = -1;
	static var tSymbol = -1;
	// (a rope's words, 0 where its header is not what it is taken to be; whether a string of bytes' is)
	static var ropeWords = 0;
	static var flatHeads = false;
	// (a function's and a closure's words, 0 where their headers or a Vector<Ref>'s are not what they are taken to be)
	static var fnWords = 0;
	static var closureWords = 0;
	// (a JsArray's words, 0 where its, an Array's or its storages' headers are not what they are taken to be; what
	// stubArray copies, a JsArray of nothing made as array_from makes one)
	static var jsArrayWords = 0;
	static var arrayTemplate:Null<JsArray> = null;
	static var arrayShapeId = 0;
	// (JsObject.PROXY's)
	static inline var proxyBit = 3;

	// The fields compiled code reads, where hxmc laid them out. (Its nightly of 2026-11-27 gives an Int's or a Bool's place
	// twice as far as it is: asked of an object.)
	static final smallShift:Int = shift();

	static function shift():Int {
		var o = new JsObject(null);
		o.bits = 0x13572468;
		return Mem.getI32(Mem.addr(o), Struct.fieldOffset((null : JsObject), "bits")) == 0x13572468 ? 0 : 1;
	}

	static inline function small(off:Int):Int return off >> smallShift;

	static final offObjProto:Int = Struct.fieldOffset((null : JsObject), "proto");
	static final offObjShape:Int = Struct.fieldOffset((null : JsObject), "shape");
	static final offObjS0:Int = Struct.fieldOffset((null : JsObject), "s0");
	static final offObjSlots:Int = Struct.fieldOffset((null : JsObject), "slots");
	static final offObjForm:Int = small(Struct.fieldOffset((null : JsObject), "form"));
	static final offObjBits:Int = small(Struct.fieldOffset((null : JsObject), "bits"));
	static final offArrNums:Int = Struct.fieldOffset((null : JsArray), "nums");
	static final offArrItems:Int = Struct.fieldOffset((null : JsArray), "items");
	static final offArrLen:Int = Struct.fieldOffset((null : JsArray), "length");
	static final offShapeId:Int = small(Struct.fieldOffset((null : Shape), "id"));
	static final offShapeCtorProto:Int = small(Struct.fieldOffset((null : Shape), "ctorProto"));
	static final offShapeVersion:Int = small(Struct.fieldOffset((null : Shape), "version"));
	static final offShapeLookup:Int = small(Struct.fieldOffset((null : Shape), "lookup"));
	static final offShapeKeys:Int = Struct.fieldOffset((null : Shape), "keys");
	static final offShapeAttrs:Int = Struct.fieldOffset((null : Shape), "attrs");
	static final offShapeLayout:Int = Struct.fieldOffset((null : Shape), "layout");
	static final offShapeDict:Int = small(Struct.fieldOffset((null : Shape), "dict"));
	static final offSiteOwnShape:Int = Struct.fieldOffset((null : Sites.Site), "ownShape");
	static final offSiteOwnSlot:Int = small(Struct.fieldOffset((null : Sites.Site), "ownSlot"));
	static final offSiteProtoShape:Int = Struct.fieldOffset((null : Sites.Site), "protoShape");
	static final offSiteProtoObj:Int = Struct.fieldOffset((null : Sites.Site), "protoObj");
	static final offSiteProtoHolder:Int = Struct.fieldOffset((null : Sites.Site), "protoHolder");
	static final offSiteProtoSlot:Int = small(Struct.fieldOffset((null : Sites.Site), "protoSlot"));
	static final offSiteProtoEpoch:Int = small(Struct.fieldOffset((null : Sites.Site), "protoEpoch"));
	static final offSiteFound:Int = Struct.fieldOffset((null : Sites.Site), "found");
	static final offFoundKind:Int = small(Struct.fieldOffset((null : Sites.Found), "kind"));
	static final offFoundShape:Int = Struct.fieldOffset((null : Sites.Found), "shape");
	static final offFoundSlot:Int = small(Struct.fieldOffset((null : Sites.Found), "slot"));
	static final offFoundNext:Int = Struct.fieldOffset((null : Sites.Found), "next");
	static final offFoundProto:Int = Struct.fieldOffset((null : Sites.Found), "proto");
	static final offFoundHolder:Int = Struct.fieldOffset((null : Sites.Found), "holder");
	static final offFoundEpoch:Int = small(Struct.fieldOffset((null : Sites.Found), "epoch"));
	static final offForInObj:Int = Struct.fieldOffset((null : ForIn), "obj");
	static final offForInKeys:Int = Struct.fieldOffset((null : ForIn), "keys");
	static final offForInShape:Int = Struct.fieldOffset((null : ForIn), "shape");
	static final offForInI:Int = small(Struct.fieldOffset((null : ForIn), "i"));
	static final offAccGetter:Int = Struct.fieldOffset((null : Accessor), "getter");
	static final offAccSetter:Int = Struct.fieldOffset((null : Accessor), "setter");
	static final offRefV:Int = Struct.fieldOffset((null : Ref), "v");
	static final offRefN:Int = Struct.fieldOffset((null : Ref), "n");
	static final offRefIsNum:Int = small(Struct.fieldOffset((null : Ref), "isNum"));
	static final offGcEpoch:Int = small(Struct.fieldOffset((null : GlobalCache), "epoch"));
	static final offGcLex:Int = Struct.fieldOffset((null : GlobalCache), "lex");
	static final offLexConst:Int = small(Struct.fieldOffset((null : Run.LexRef), "isConst"));
	static final offGcShape:Int = Struct.fieldOffset((null : GlobalCache), "shape");
	static final offGcObj:Int = Struct.fieldOffset((null : GlobalCache), "obj");
	static final offGcSlot:Int = small(Struct.fieldOffset((null : GlobalCache), "slot"));
	static final offGcVersion:Int = small(Struct.fieldOffset((null : GlobalCache), "version"));
	static final offFnFast:Int = small(Struct.fieldOffset((null : JsFunction), "fast"));
	static final offFnDomKind:Int = small(Struct.fieldOffset((null : JsFunction), "domKind"));
	static final offFnDomOff:Int = small(Struct.fieldOffset((null : JsFunction), "domOff"));
	static final offFnCode:Int = Struct.fieldOffset((null : JsFunction), "code");
	static final offFnKind:Int = small(Struct.fieldOffset((null : JsFunction), "kind"));
	static final offFnAlloc:Int = Struct.fieldOffset((null : JsFunction), "alloc");
	static final offFnParent:Int = Struct.fieldOffset((null : JsFunction), "parent");
	static final offFnBoundFn:Int = Struct.fieldOffset((null : JsFunction), "boundFn");
	static final offFnBoundSelf:Int = Struct.fieldOffset((null : JsFunction), "boundSelf");
	static final offFnBoundArgs:Int = Struct.fieldOffset((null : JsFunction), "boundArgs");
	static final offFnName:Int = Struct.fieldOffset((null : JsFunction), "name");
	static final offCodeJitFn:Int = Struct.fieldOffset((null : Code), "jitFn");
	static final offTplFn:Int = Struct.fieldOffset((null : FnTemplate), "fn");
	static final offTplVars:Int = Struct.fieldOffset((null : FnTemplate), "vars");
	static final offClosureCode:Int = Struct.fieldOffset((null : Run.Closure), "code");
	static final offClosureRefs:Int = Struct.fieldOffset((null : Run.Closure), "refs");
	static final offClosureRealm:Int = Struct.fieldOffset((null : Run.Closure), "realm");
	static final offCodeConsts:Int = Struct.fieldOffset((null : Code), "consts");
	static final offCodeLocalCount:Int = small(Struct.fieldOffset((null : Code), "localCount"));
	static final offCodeMaxStack:Int = small(Struct.fieldOffset((null : Code), "maxStack"));
	static final offCodeMirId:Int = small(Struct.fieldOffset((null : Code), "mirId"));
	static final offCompInfo:Int = Struct.fieldOffset((null : SlotsCompiled), "info");
	static final offCodeJitInfo:Int = Struct.fieldOffset((null : Code), "jitInfo");
	static final offFrameFn:Int = Struct.fieldOffset((null : Frame), "fn");
	static final offFrameC:Int = Struct.fieldOffset((null : Frame), "c");
	static final offFrameSelf:Int = Struct.fieldOffset((null : Frame), "self");
	static final offFrameS:Int = Struct.fieldOffset((null : Frame), "S");
	static final offFrameBase:Int = small(Struct.fieldOffset((null : Frame), "base"));
	static final offFrameStackBase:Int = small(Struct.fieldOffset((null : Frame), "stackBase"));
	static final offFrameSp:Int = small(Struct.fieldOffset((null : Frame), "sp"));
	static final offFramePc:Int = small(Struct.fieldOffset((null : Frame), "pc"));
	static final offFrameNewTarget:Int = Struct.fieldOffset((null : Frame), "newTarget");
	static final offFrameArgs:Int = Struct.fieldOffset((null : Frame), "args");
	static final offFrameSavedTop:Int = small(Struct.fieldOffset((null : Frame), "savedTop"));
	static final offFrameCaller:Int = Struct.fieldOffset((null : Frame), "caller");
	static final offFrameDepth:Int = small(Struct.fieldOffset((null : Frame), "depth"));
	static final offTaBuffer:Int = Struct.fieldOffset((null : JsTypedArray), "buffer");
	static final offTaOffset:Int = small(Struct.fieldOffset((null : JsTypedArray), "offset"));
	static final offTaCount:Int = small(Struct.fieldOffset((null : JsTypedArray), "count"));
	static final offTaKind:Int = small(Struct.fieldOffset((null : JsTypedArray), "kind"));
	static final offBufData:Int = Struct.fieldOffset((null : helder.js.Buffers.JsBuffer), "data");
	static final offBytesB:Int = Struct.fieldOffset((null : haxe.io.Bytes), "b");
	static final offRopeLeft:Int = Struct.fieldOffset((null : StrRope), "left");
	static final offRopeRight:Int = Struct.fieldOffset((null : StrRope), "right");
	static final offRopeLen:Int = small(Struct.fieldOffset((null : StrRope), "len"));
	static final offRopeWide:Int = small(Struct.fieldOffset((null : StrRope), "wide"));
	static final offItTarget:Int = Struct.fieldOffset((null : JsIterator), "target");
	static final offItIndex:Int = Struct.fieldOffset((null : JsIterator), "index");
	static final offItKind:Int = Struct.fieldOffset((null : JsIterator), "kind");
	static final offArgsCount:Int = small(Struct.fieldOffset((null : Run.JsArguments), "count"));
	static final offArgsMade:Int = Struct.fieldOffset((null : Run.JsArguments), "made");
	static final offItFinished:Int = small(Struct.fieldOffset((null : JsIterator), "finished"));

	public static var thrownError:Dynamic = null;
	// (JitStats: where the stubs start, from the first: a profile's addresses)
	public static var stubsAt = "";
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;
	public static var outVal:Dynamic = null;

	static function isSubType(t:Int, target:Int):Bool {
		var cur = t;
		var guard = 0;
		while (cur >= Types.T_FIRST && guard++ < 64) {
			if (cur == target) return true;
			cur = Types.sup(Types.ty(cur));
		}
		return false;
	}

	static function init():Bool {
		if (initialized) return available;
		initialized = true;
		if (Sys.getEnv("HELDER_NO_SLOTS_JIT") == "1") return false;
		if (!JitMem.isAvailable() || !JitMem.isArm64()) return false;
		Code.infoOf = e -> Std.isOfType(e, SlotsCompiled) ? (e : SlotsCompiled).info : Ptr.nil();
		tHole = Mem.typeIndexOf(Values.Hole);
		tStrRope = Mem.typeIndexOf(StrRope);
		tJsIterator = Mem.typeIndexOf(JsIterator);
		tJsArguments = Mem.typeIndexOf(Run.JsArguments);
		tSymbol = Mem.typeIndexOf(JsSymbol);
		arrayShapeId = Shapes.array.id;

		var nt = Mem.getI32(Mem.sym("rt_ntypes"), 0);
		if (nt <= 0 || nt > 65536) return false;
		typeFlags = JitMem.allocOffHeap(nt);
		if (typeFlags.isNull()) return false;
		var tf:Ptr<UInt8> = typeFlags.raw();
		var tJsObj = Mem.typeIndexOf(Values.JsObject);
		var tJsArr = Mem.typeIndexOf(Values.JsArray);
		var tJsFn = Mem.typeIndexOf(Values.JsFunction);
		var tJsTyped = Mem.typeIndexOf(TypedArrays.JsTypedArray);
		for (t in 0...nt) {
			var f = 0;
			if (t == Types.T_STRING || t == Types.T_STRING1) f |= TF_STR;
			else if (t == Types.T_BOXFLOAT) f |= TF_BOXFLOAT;
			else if (t == Types.T_BOXINT) f |= TF_BOXINT;
			else if (t == Types.T_BOXBOOL) f |= TF_BOXBOOL;
			else if (t >= Types.T_FIRST) {
				if (isSubType(t, tJsObj)) {
					f |= TF_JSOBJ;
					if (isSubType(t, tJsArr)) f |= TF_JSARR;
					if (isSubType(t, tJsFn)) f |= TF_JSFN;
					if (isSubType(t, tJsTyped)) f |= TF_TYPED;
				}
			}
			tf[t] = f;
		}

		rtTable = JitMem.allocOffHeap(RT_COUNT * 8);
		domInfo = JitMem.allocOffHeap(40);
		domNodeFlags = JitMem.allocOffHeap(nt);
		if (rtTable.isNull() || domInfo.isNull() || domNodeFlags.isNull()) return false;
		Mem.setI64(rtTable, RT_MIR_LEAF_BAILS * 8, 0);
		Mem.setI32(domInfo, 0, 0);
		Mem.setI32(domInfo, 4, 0);
		Mem.setI32(domInfo, 8, 0);
		Mem.setI32(domInfo, 12, 0);
		Mem.setI32(domInfo, 16, 0);
		Mem.setI32(domInfo, 20, 0);
		Mem.setPtr(domInfo, 24, domNodeFlags);
		var df:Ptr<UInt8> = domNodeFlags.raw();
		for (t in 0...nt) df[t] = 0;
		Run.jitEnsureFrames(FAST_FRAMES);
		JitStats.hook();

		var rt:Ptr<Ptr> = rtTable.raw();
		rt[RT_TLS_BASE] = Mem.sym("hxmc_tls_base");
		rt[RT_H_MISC] = Mem.sym("sj_misc");
		rt[RT_H_MISC_NF] = Mem.sym("sj_misc_nf");
		rt[RT_H_NEW_CELL] = Mem.sym("sj_new_cell");
		findYoung();
		stubEnter = emitStubEnter();
		var stubFrame = emitStubFrame();
		var stubCell = emitStubNewCell(), stubObject = emitStubObject(), stubTruth = emitStubTruth(), stubForIn = emitStubForInNext();
		var stubWB = emitStubSetRefWB();
		var stubGet = emitStubGetField();
		var stubPut = emitStubPutField();
		var stubGetArr = emitStubGetArrayEl();
		var stubPutArr = emitStubPutArrayEl();
		var stubGetVar = emitStubGetVar();
		var stubDefine = emitStubDefineField();
		var stubEq = emitStubEq(), stubPrim = emitStubGetFieldPrim();
		var stubCall = emitStubCall(false);
		var stubCallMethod = emitStubCall(true);
		var stubCallCtor = emitStubCall(true, true);
		var stubTypeof = emitStubTypeof(), stubAdd = emitStubAdd(), stubForOf = emitStubForOfNext(), stubClosure = emitStubClosure();
		var stubArray = emitStubArray();
		var stubMirStep = emitStubMirStep();
		if (JitStats.on) {
			var all = [stubEnter, stubFrame, stubCell, stubObject, stubTruth, stubForIn, stubWB, stubGet, stubPut, stubGetArr, stubPutArr, stubGetVar, stubDefine, stubEq, stubPrim, stubCall, stubCallMethod, stubCallCtor, stubTypeof, stubAdd, stubForOf, stubClosure, stubArray];
			var names = "enter frame cell object truth forIn wb get put getArr putArr getVar define eq prim call callMethod callCtor typeof add forOf closure array".split(" ");
			stubsAt = [for (i in 0...all.length) names[i] + "@" + StringTools.hex(all[i].diff(stubEnter).toInt())].join(" ");
		}
		// (--print-code: each stub's address and bytes, up to the next's, for a profile's addresses)
		if (JitTrace.on() && JitTrace.printCode != null) {
			var all = [stubEnter, stubFrame, stubCell, stubObject, stubTruth, stubForIn, stubWB, stubGet, stubPut, stubGetArr, stubPutArr, stubGetVar, stubDefine, stubEq, stubPrim, stubCall, stubCallMethod, stubCallCtor, stubTypeof, stubAdd, stubForOf, stubClosure, stubArray];
			var names = "enter frame cell object truth forIn wb get put getArr putArr getVar define eq prim call callMethod callCtor typeof add forOf closure array".split(" ");
			for (i in 0...all.length) {
				var at = all[i], end = 4096;
				for (o in all) if (o.diff(at).toInt() > 0 && o.diff(at).toInt() < end) end = o.diff(at).toInt();
				var hex = new StringBuf(), bytes:Ptr<UInt8> = at.raw();
				for (k in 0...end) hex.add(StringTools.hex(bytes[k], 2).toLowerCase());
				JitTrace.line('{"ev":"code","fn":"stub ${names[i]}","loc":"stub","what":"stub@${at.toI64()}","text":"${hex.toString()}"}');
			}
		}
		if (stubForIn.isNull() || stubTruth.isNull() || stubCell.isNull() || stubObject.isNull() || stubDefine.isNull() || stubEq.isNull() || stubPrim.isNull() || stubEnter.isNull() || stubWB.isNull() || stubGet.isNull() || stubPut.isNull() || stubGetArr.isNull() || stubPutArr.isNull() || stubGetVar.isNull() || stubCall.isNull() || stubCallMethod.isNull() || stubCallCtor.isNull() || stubFrame.isNull() || stubTypeof.isNull() || stubAdd.isNull() || stubForOf.isNull() || stubClosure.isNull() || stubArray.isNull() || stubMirStep.isNull())
			return false;
		rt[RT_STUB_TYPEOF] = stubTypeof;
		rt[RT_STUB_ADD] = stubAdd;
		rt[RT_STUB_FOR_OF_NEXT] = stubForOf;
		rt[RT_STUB_CLOSURE] = stubClosure;
		rt[RT_STUB_ARRAY] = stubArray;

		rt[RT_STUB_NEW_CELL] = stubCell;
		rt[RT_STUB_OBJECT] = stubObject;
		rt[RT_STUB_TRUTH] = stubTruth;
		rt[RT_STUB_FOR_IN_NEXT] = stubForIn;
		rt[RT_TYPE_FLAGS] = typeFlags;
		rt[RT_BOOL_FALSE] = Mem.sym("rt_bool_boxes").add(8);
		rt[RT_BOOL_TRUE] = Mem.sym("rt_bool_boxes").add(24);
		rt[RT_SMALL_INTS] = Mem.sym("rt_small_ints");
		rt[RT_SHAPES_EPOCH] = Mem.sym("helder_shapes_epoch");
		rt[RT_YOUNG_START] = Mem.sym("rt_young_start");
		rt[RT_YOUNG_END] = Mem.sym("rt_young_end");
		rt[RT_WRITE_BARRIER] = Mem.sym("hxmc_barrier_slow");
		rt[RT_HX_BOX_FLOAT] = Mem.sym("hx_box_float");
		rt[RT_RUN_TOP] = Mem.sym("helder_run_top");
		rt[RT_RUN_DEPTH] = Mem.sym("helder_run_depth");
		rt[RT_RUN_HIGH_DEPTH] = Mem.sym("helder_run_high_depth");
		rt[RT_RUN_ACTIVE_DEPTH] = Mem.sym("helder_run_active_depth");
		rt[RT_RUN_LEX_EPOCH] = Mem.sym("helder_run_lex_epoch");
		rt[RT_SLOTS_END] = Mem.sym("helder_slots_end");
		rt[RT_STUB_SET_REF_WB] = stubWB;
		rt[RT_STUB_GET_FIELD] = stubGet;
		rt[RT_STUB_GET_FIELD_MISS] = stubGet.add(stubGetFieldMissOff << 2);
		rt[RT_STUB_PUT_FIELD] = stubPut;
		rt[RT_STUB_GET_ARRAY_EL] = stubGetArr;
		rt[RT_STUB_PUT_ARRAY_EL] = stubPutArr;
		rt[RT_STUB_GET_VAR] = stubGetVar;
		rt[RT_STUB_CALL] = stubCall;
		rt[RT_STUB_CALL_METHOD] = stubCallMethod;
		rt[RT_STUB_BODY_CALL] = stubCall.add(bodyCallAt[0]);
		rt[RT_STUB_BODY_CALL_METHOD] = stubCallMethod.add(bodyCallAt[1]);
		rt[RT_STUB_CALL_CTOR] = stubCallCtor;
		rt[RT_H_CALL_CTOR_NF] = Mem.sym("sj_call_ctor_nf");
		rt[RT_H_GET_FIELD] = Mem.sym("sj_get_field");
		rt[RT_H_PUT_FIELD] = Mem.sym("sj_put_field");
		rt[RT_H_GET_ARRAY_EL] = Mem.sym("sj_get_array_el");
		rt[RT_H_PUT_ARRAY_EL] = Mem.sym("sj_put_array_el");
		rt[RT_H_GET_LENGTH] = Mem.sym("sj_get_length");
		rt[RT_H_CALL] = Mem.sym("sj_call");
		rt[RT_H_CALL_METHOD] = Mem.sym("sj_call_method");
		rt[RT_H_MAP] = Mem.sym("sj_map");
		rt[RT_STUB_MIR_STEP] = stubMirStep;
		rt[RT_H_CALL_CTOR] = Mem.sym("sj_call_ctor");
		rt[RT_H_BINOP] = Mem.sym("sj_binop");
		rt[RT_H_UNOP] = Mem.sym("sj_unop");
		rt[RT_H_CMP] = Mem.sym("sj_cmp");
		rt[RT_H_CMP_LOC_NUM] = Mem.sym("sj_cmp_loc_num");
		rt[RT_H_TRUTH] = Mem.sym("sj_truth");
		rt[RT_H_LOC_SLOW] = Mem.sym("sj_loc_slow");
		rt[RT_H_VAR_OP] = Mem.sym("sj_var_op");
		rt[RT_H_EXIT] = Mem.sym("sj_exit");
		rt[RT_STUB_EQ] = stubEq;
		rt[RT_STUB_DEFINE_FIELD] = stubDefine;
		rt[RT_STUB_GET_FIELD_PRIM] = stubPrim;
		rt[RT_H_DEFINE_FIELD] = Mem.sym("sj_define_field");
		rt[RT_RUN_CLEAN_ARRAY_EPOCH] = Mem.sym("helder_run_clean_array_epoch");
		rt[RT_DOM_INFO] = domInfo;
		rt[RT_MIR_LEAF_CTX] = Ptr.nil();
		rt[RT_STUB_FRAME] = stubFrame;
		rt[RT_H_FRAME] = Mem.sym("sj_frame");
		rt[RT_H_ENTER_ARGS] = Mem.sym("sj_enter_args");
		rt[RT_STATS] = JitMem.allocOffHeap(32);
		if (rt[RT_STATS].isNull()) return false;
		for (i in 0...4) Mem.setI64(rt[RT_STATS], i * 8, 0);

		available = true;
		return true;
	}

	public static inline function domIntOffset(off:Int):Int return off >> smallShift;

	// Register JsDom / Node / Element field offsets and type indices at startup from Nodes.setup()
	// (keeps helder.js.eval.jit completely decoupled from helder.engine.dom for standalone JS builds).
	public static function registerDomLayout(tJsDom:Int, tNode:Int, tElement:Int, offDomTarget:Int, offTargetRare:Int, offRareScript:Int, offNodeType:Int, offElIcState:Int):Void {
		if (!init()) return;
		var nt = Mem.getI32(Mem.sym("rt_ntypes"), 0);
		if (nt <= 0 || nt > 65536) return;
		var df:Ptr<UInt8> = domNodeFlags.raw();
		for (t in Types.T_FIRST...nt) {
			if (isSubType(t, tNode)) df[t] = isSubType(t, tElement) ? 3 : 1;
		}
		Mem.setI32(domInfo, 0, tJsDom);
		Mem.setI32(domInfo, 4, offDomTarget);
		Mem.setI32(domInfo, 8, offTargetRare);
		Mem.setI32(domInfo, 12, offNodeType >> smallShift);
		Mem.setI32(domInfo, 16, offElIcState >> smallShift);
		Mem.setI32(domInfo, 20, offRareScript);
	}

	// ---- Shared ARM64 Entry, Write-Barrier, Call, and IC Stubs ----

	// What a new Ref's and a new object's headers are, and where the thread's young space is, looked for in its block.
	static function findYoung():Void {
		var a = new Arm64();
		a.stpPre(Arm64.X29, Arm64.X30, -32);
		a.strX(Arm64.X1, Arm64.SP, 2);
		a.ldrX(Arm64.X15, Arm64.X1, RT_TLS_BASE);
		a.blr(Arm64.X15);
		a.ldrX(Arm64.X1, Arm64.SP, 2);
		a.strX(Arm64.X0, Arm64.X1, RT_HEAD_REF);
		a.movzX(Arm64.X0, 0);
		a.ldpPost(Arm64.X29, Arm64.X30, 32);
		a.ret();
		var words = a.finish(), stub = words == null ? Ptr.nil() : JitMem.emitWords(words);
		if (stub.isNull()) return;
		Mem.callRef2(stub, null, rtTable);
		var block = Mem.getPtr(rtTable, RT_HEAD_REF * 8);
		var ref = new Ref(null), object = new JsObject(null);
		var refHead = Mem.getI64(Mem.addr(ref), -8), objectHead = Mem.getI64(Mem.addr(object), -8);
		Mem.setI64(rtTable, RT_HEAD_REF * 8, refHead);
		Mem.setI64(rtTable, RT_HEAD_OBJECT * 8, objectHead);
		if (refHead != ((3 << 16 | Mem.typeIndexOf(Ref)) : I64) || objectHead != ((8 << 16 | Mem.typeIndexOf(JsObject)) : I64)) return;
		var ropeHead = Mem.getI64(Mem.addr(new StrRope("", "", 0, false)), -8);
		for (w in 1...16) if (ropeHead == ((w << 16 | tStrRope) : I64)) {
			ropeWords = w;
			Mem.setI64(rtTable, RT_HEAD_ROPE * 8, ropeHead);
		}
		flatHeads = true;
		for (n in [1, 4, 5, 12, 13, 23]) {
			var str = Str.make1(n);
			if (Mem.getI64(Mem.addr(str), -8) != (((n + 11) >> 3) << 16 | Types.T_STRING1 : I64) || Mem.getI32(Mem.addr(str), 0) != n) flatHeads = false;
		}
		var fnHead = Mem.getI64(Mem.addr(new JsFunction(null, 0, null, 0)), -8);
		var closureHead = Mem.getI64(Mem.addr(new Closure(null, null)), -8);
		var refs1 = Mem.getI64(Mem.addr(new Vector<Ref>(1)), -8), refs3 = Mem.getI64(Mem.addr(new Vector<Ref>(3)), -8);
		// (an array's: its length in the high half, its words beside its type)
		var refsHead = refs1 - ((1 : I64) << 32) - ((1 : I64) << 16);
		if (refs3 == refsHead + ((3 : I64) << 32) + ((3 : I64) << 16) && (refsHead >>> 16) == (0 : I64)) {
			for (w in 1...64) if (fnHead == ((w << 16 | Mem.typeIndexOf(JsFunction)) : I64)) fnWords = w;
			for (w in 1...16) if (closureHead == ((w << 16 | Mem.typeIndexOf(Closure)) : I64)) closureWords = w;
			Mem.setI64(rtTable, RT_HEAD_FN * 8, fnHead);
			Mem.setI64(rtTable, RT_HEAD_CLOSURE * 8, closureHead);
			Mem.setI64(rtTable, RT_HEAD_REFS * 8, refsHead);
		}
		var nums0:Array<Float> = [], nums1:Array<Float> = [1.5], items1:Array<Dynamic> = [null], items3:Array<Dynamic> = [null, null, null];
		var arrHead = Mem.getI64(Mem.addr(nums0), -8), jsArrHead = Mem.getI64(Mem.addr(new JsArray(null, null, [])), -8);
		var store = (a:Dynamic) -> Mem.getPtr(Mem.addr(a), 8), head = (a:Dynamic) -> Mem.getI64(store(a), -8);
		var numsHead = head(nums1) - ((1 : I64) << 32) - ((1 : I64) << 16);
		var itemsHead = head(items1) - ((1 : I64) << 32) - ((1 : I64) << 16);
		if (arrHead == ((2 << 16 | Types.T_ARRAY) : I64) && head(items3) == itemsHead + ((3 : I64) << 32) + ((3 : I64) << 16) && itemsHead == refsHead
			&& (numsHead >>> 16) == (0 : I64) && store(nums0) == store(([] : Array<Float>)) && Mem.getI32(Mem.addr(nums1), 4) == Types.AK_F64
			&& Mem.getI32(Mem.addr(items1), 4) == Types.AK_PTR) {
			for (w in 1...32) if (jsArrHead == ((w << 16 | Mem.typeIndexOf(JsArray)) : I64)) jsArrayWords = w;
			Mem.setI64(rtTable, RT_HEAD_ARRAY * 8, arrHead);
			Mem.setI64(rtTable, RT_HEAD_JS_ARRAY * 8, jsArrHead);
			Mem.setI64(rtTable, RT_HEAD_NUMS * 8, numsHead);
			Mem.setPtr(rtTable, RT_EMPTY_NUMS * 8, store(nums0));
		}
		var ptr = Mem.tlsGet("rt_young_ptr"), limit = Mem.tlsGet("rt_young_limit");
		if (ptr.isNull() || limit.isNull()) return;
		for (i in 0...48) if (Mem.getPtr(block, i * 8) == ptr && Mem.getPtr(block, i * 8 + 8) == limit) {
			offYoung = i * 8;
			youngTlsPtr = block.add(offYoung);
			return;
		}
	}

	// Emits: `to` = room for an object of `bytes` with its header, in the young space (zeros), or to slowLbl. Clobbers `tmp`.
	static function emitAlloc(a:Arm64, to:Int, tmp:Int, bytes:Int, slowLbl:Int):Void {
		if (offYoung < 0) {
			a.b(slowLbl);
			return;
		}
		a.ldrXByte(to, Arm64.X27, offYoung);
		a.ldrXByte(tmp, Arm64.X27, offYoung + 8);
		a.addXImm(to, to, bytes);
		a.cmpX(to, tmp);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.strXByte(to, Arm64.X27, offYoung);
		a.subXImm(to, to, bytes - 8);
	}

	// Emits: X10 = D0 boxed. Clobbers X12.
	static function emitBoxFloat(a:Arm64, slowLbl:Int):Void {
		emitAlloc(a, Arm64.X10, Arm64.X12, 16, slowLbl);
		a.movImm32(Arm64.X12, 1 << 16 | Types.T_BOXFLOAT);
		a.subXImm(Arm64.X10, Arm64.X10, 8);
		a.strX(Arm64.X12, Arm64.X10, 0);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.strD(Arm64.D0, Arm64.X10, 0);
	}

	// stubNewCell(X0 = f, X1 = slot): sj_new_cell's
	static function emitStubNewCell():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), refLbl = a.newLabel(), doneLbl = a.newLabel();
		emitAlloc(a, Arm64.X9, Arm64.X10, 32, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_HEAD_REF);
		a.subXImm(Arm64.X11, Arm64.X9, 8);
		a.strX(Arm64.X10, Arm64.X11, 0);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X10, refLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.strDByte(Arm64.D0, Arm64.X9, offRefN);
		a.strb(Arm64.X10, Arm64.X9, offRefIsNum);
		a.b(doneLbl);
		a.bind(refLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1);
		a.strXByte(Arm64.X10, Arm64.X9, offRefV);
		a.bind(doneLbl);
		a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X1);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);
		a.ret();
		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_NEW_CELL);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubObject(sj_misc's arguments, X4 = slot): {}
	static function emitStubObject():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel();
		emitAlloc(a, Arm64.X9, Arm64.X10, 72, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_HEAD_OBJECT);
		a.subXImm(Arm64.X11, Arm64.X9, 8);
		a.strX(Arm64.X10, Arm64.X11, 0);
		a.ldrX(Arm64.X10, Arm64.X26, 10); // Builtins.ObjectProto
		a.strXByte(Arm64.X10, Arm64.X9, offObjProto);
		a.ldrX(Arm64.X10, Arm64.X26, 11); // Shapes.object
		a.strXByte(Arm64.X10, Arm64.X9, offObjShape);
		a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X4);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X4);
		a.ret();
		a.bind(slowLbl);
		emitFrameless(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MISC_NF);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubTruth(X0 = f, X1 = slot) -> W0: sj_truth's
	static function emitStubTruth():Ptr {
		var a = new Arm64(), refLbl = a.newLabel(), falseLbl = a.newLabel(), slowLbl = a.newLabel(), readLbl = a.newLabel();
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X9, refLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcmpZero(Arm64.D0);
		a.bCond(Arm64.COND_EQ, falseLbl);
		a.bCond(Arm64.COND_VS, falseLbl);
		a.movzX(Arm64.X0, 1);
		a.ret();
		a.bind(refLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X9, falseLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
		a.cmpX(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_EQ, falseLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.movzX(Arm64.X0, 1);
		a.tbnzX(Arm64.X10, 0, readLbl); // TF_JSOBJ
		// (a Bool's value, a string's length)
		a.ldrW(Arm64.X0, Arm64.X9, 0);
		a.tbnzX(Arm64.X10, 6, readLbl);
		a.tbzX(Arm64.X10, 3, slowLbl);
		a.bind(readLbl);
		a.ret();
		a.bind(falseLbl);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_TRUTH);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubForInNext(sj_misc's arguments, X4 = slot, the ForIn before it): the next key and false, of an object that still has
	// the shape it had, or its end
	static function emitStubForInNext():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), endLbl = a.newLabel(), storeLbl = a.newLabel();
		a.subXImm(Arm64.X9, Arm64.X4, 1);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X9); // ForIn
		a.ldrXByte(Arm64.X10, Arm64.X9, offForInKeys);
		a.ldrWByte(Arm64.X11, Arm64.X9, offForInI);
		a.ldrW(Arm64.X12, Arm64.X10, 0);
		a.ldrX(Arm64.X14, Arm64.X24, RT_BOOL_TRUE);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_GE, endLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offForInShape);
		a.cbzX(Arm64.X12, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offForInObj);
		a.ldrXByte(Arm64.X13, Arm64.X13, offObjShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1);
		a.ldrXIdx(Arm64.X10, Arm64.X10, Arm64.X11);
		a.cbzX(Arm64.X10, slowLbl);
		a.addWImm(Arm64.X11, Arm64.X11, 1);
		a.strWByte(Arm64.X11, Arm64.X9, offForInI);
		a.ldrX(Arm64.X14, Arm64.X24, RT_BOOL_FALSE);
		a.b(storeLbl);
		a.bind(endLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
		a.bind(storeLbl);
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X4);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X4);
		a.addXImm(Arm64.X9, Arm64.X4, 1);
		a.strXIdx(Arm64.X14, Arm64.X19, Arm64.X9);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X9);
		a.ret();
		a.bind(slowLbl);
		emitFrameless(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MISC_NF);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubTypeof(sj_unop's arguments, X2 = slot): typeof of what needs no lookup, sj_unop's otherwise
	static function emitStubTypeof():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), notObjLbl = a.newLabel();
		var answers = [for (_ in typeofNames) a.newLabel()];
		inline function answer(name:String):Int return answers[typeofNames.indexOf(name)];
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X2);
		a.cbnzW(Arm64.X9, answer("number"));
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X2);
		a.cbzX(Arm64.X9, answer("object"));
		a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
		a.cmpX(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_EQ, answer("undefined"));
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X10);
		a.tbnzX(Arm64.X11, 3, answer("string")); // TF_STR
		a.movImm32(Arm64.X12, tStrRope);
		a.cmpW(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_EQ, answer("string"));
		a.tbnzX(Arm64.X11, 6, answer("boolean"));
		a.tbnzX(Arm64.X11, 4, answer("number"));
		a.tbnzX(Arm64.X11, 5, answer("number"));
		a.tbzX(Arm64.X11, 0, notObjLbl); // TF_JSOBJ
		a.tbnzX(Arm64.X11, 2, answer("function"));
		a.b(answer("object"));
		a.bind(notObjLbl);
		a.movImm32(Arm64.X12, tSymbol);
		a.cmpW(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.b(answer("symbol"));
		for (i in 0...answers.length) {
			a.bind(answers[i]);
			a.ldrX(Arm64.X9, Arm64.X26, SH_TYPEOF + i);
			a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X2);
			a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
			a.ret();
		}
		a.bind(slowLbl);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_UNOP);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Emits: W`len`, W`wide` and W`rope` of the string or rope in `v` (StrRope.concat's operands), or to slowLbl. Clobbers
	// `tmp`.
	static function emitStrParts(a:Arm64, v:Int, len:Int, wide:Int, rope:Int, tmp:Int, slowLbl:Int):Void {
		var notOneLbl = a.newLabel(), notTwoLbl = a.newLabel(), doneLbl = a.newLabel();
		a.cbzX(v, slowLbl);
		a.ldurH(tmp, v, -8);
		a.movzX(rope, 0);
		a.cmpWImm(tmp, Types.T_STRING1);
		a.bCond(Arm64.COND_NE, notOneLbl);
		a.ldrW(len, v, 0);
		a.movzX(wide, 0);
		a.b(doneLbl);
		a.bind(notOneLbl);
		a.cmpWImm(tmp, Types.T_STRING);
		a.bCond(Arm64.COND_NE, notTwoLbl);
		a.ldrW(len, v, 0);
		a.movzX(wide, 1);
		a.b(doneLbl);
		a.bind(notTwoLbl);
		if (ropeWords == 0) a.b(slowLbl);
		a.movImm32(len, tStrRope);
		a.cmpW(tmp, len);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(len, v, offRopeLen);
		a.ldrb(wide, v, offRopeWide);
		a.movzX(rope, 1);
		a.bind(doneLbl);
	}

	// stubAdd(sj_binop's arguments, X2 = the left operand's slot): a string's or a rope's + another's, StrRope.concat's
	// (one of them empty: the other; a short one of bytes: a string; a rope), sj_binop's otherwise
	static function emitStubAdd():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), retLbl = a.newLabel(), rightLbl = a.newLabel(), ropeLbl = a.newLabel();
		var loopA = a.newLabel(), loopB = a.newLabel(), doneA = a.newLabel(), doneB = a.newLabel();
		a.addXImm(Arm64.X16, Arm64.X2, 1);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X2);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X16);
		a.orrW(Arm64.X9, Arm64.X9, Arm64.X10);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X2);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X16);
		// X9: W11 its length, W13 wide, W15 a rope; X10: W12, W14, W17
		emitStrParts(a, Arm64.X9, Arm64.X11, Arm64.X13, Arm64.X15, Arm64.X16, slowLbl);
		emitStrParts(a, Arm64.X10, Arm64.X12, Arm64.X14, Arm64.X17, Arm64.X16, slowLbl);
		a.cbzW(Arm64.X11, rightLbl);
		a.cbzW(Arm64.X12, retLbl);
		a.addW(Arm64.X16, Arm64.X11, Arm64.X12);
		a.orrW(Arm64.X13, Arm64.X13, Arm64.X14);
		a.movImm32(Arm64.X14, StrRope.MAX_LEN);
		a.cmpW(Arm64.X16, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.orrW(Arm64.X15, Arm64.X15, Arm64.X17);
		a.cbnzW(Arm64.X15, ropeLbl);
		a.cmpWImm(Arm64.X16, StrRope.MIN_LEN);
		a.bCond(Arm64.COND_CS, ropeLbl);
		if (!flatHeads || offYoung < 0) a.b(slowLbl);
		a.cbnzW(Arm64.X13, slowLbl);
		// a string of bytes: its words, its header and length, then the units of each
		a.addWImm(Arm64.X14, Arm64.X16, 11);
		a.lsrWImm(Arm64.X14, Arm64.X14, 3);
		a.addXImm(Arm64.X15, Arm64.X14, 1);
		a.lslXImm(Arm64.X15, Arm64.X15, 3);
		a.ldrXByte(Arm64.X17, Arm64.X27, offYoung);
		a.ldrXByte(Arm64.X13, Arm64.X27, offYoung + 8);
		a.addX(Arm64.X17, Arm64.X17, Arm64.X15);
		a.cmpX(Arm64.X17, Arm64.X13);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.strXByte(Arm64.X17, Arm64.X27, offYoung);
		a.subX(Arm64.X17, Arm64.X17, Arm64.X15);
		a.lslXImm(Arm64.X14, Arm64.X14, 16);
		a.addXImm(Arm64.X14, Arm64.X14, Types.T_STRING1);
		a.strX(Arm64.X14, Arm64.X17, 0);
		a.addXImm(Arm64.X17, Arm64.X17, 8);
		a.strW(Arm64.X16, Arm64.X17, 0);
		a.addXImm(Arm64.X9, Arm64.X9, 4);
		a.addXImm(Arm64.X14, Arm64.X17, 4);
		a.movzX(Arm64.X16, 0);
		a.bind(loopA);
		a.cmpW(Arm64.X16, Arm64.X11);
		a.bCond(Arm64.COND_CS, doneA);
		a.ldrbIdx(Arm64.X15, Arm64.X9, Arm64.X16);
		a.strbIdx(Arm64.X15, Arm64.X14, Arm64.X16);
		a.addXImm(Arm64.X16, Arm64.X16, 1);
		a.b(loopA);
		a.bind(doneA);
		a.addX(Arm64.X14, Arm64.X14, Arm64.X11);
		a.addXImm(Arm64.X10, Arm64.X10, 4);
		a.movzX(Arm64.X16, 0);
		a.bind(loopB);
		a.cmpW(Arm64.X16, Arm64.X12);
		a.bCond(Arm64.COND_CS, doneB);
		a.ldrbIdx(Arm64.X15, Arm64.X10, Arm64.X16);
		a.strbIdx(Arm64.X15, Arm64.X14, Arm64.X16);
		a.addXImm(Arm64.X16, Arm64.X16, 1);
		a.b(loopB);
		a.bind(doneB);
		a.strXIdx(Arm64.X17, Arm64.X19, Arm64.X2);
		a.ret();
		// a rope of the two
		a.bind(ropeLbl);
		if (ropeWords == 0) a.b(slowLbl);
		emitAlloc(a, Arm64.X17, Arm64.X15, 8 + ropeWords * 8, slowLbl);
		a.ldrX(Arm64.X15, Arm64.X24, RT_HEAD_ROPE);
		a.subXImm(Arm64.X14, Arm64.X17, 8);
		a.strX(Arm64.X15, Arm64.X14, 0);
		a.strXByte(Arm64.X9, Arm64.X17, offRopeLeft);
		a.strXByte(Arm64.X10, Arm64.X17, offRopeRight);
		a.strWByte(Arm64.X16, Arm64.X17, offRopeLen);
		a.strb(Arm64.X13, Arm64.X17, offRopeWide);
		a.strXIdx(Arm64.X17, Arm64.X19, Arm64.X2);
		a.ret();
		a.bind(rightLbl);
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.bind(retLbl);
		a.ret();
		a.bind(slowLbl);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_BINOP);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubClosure(sj_misc's arguments, X2 = a0, X3 = a1, X4 = slot): fclosure's (and set_name's) of a Code with a template:
	// its function copied, its closure and that's variables made (one allocation for the three), as Run.closureOf does
	static function emitStubClosure():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), sizedLbl = a.newLabel(), loopLbl = a.newLabel(), parentLbl = a.newLabel();
		var putLbl = a.newLabel(), namedLbl = a.newLabel(), storeLbl = a.newLabel();
		if (fnWords == 0 || closureWords == 0 || offYoung < 0) a.b(slowLbl);
		a.ldrX(Arm64.X9, Arm64.X23, 1); // consts
		a.ldrXIdx(Arm64.X9, Arm64.X9, Arm64.X2); // the Code
		a.cbzX(Arm64.X9, slowLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offCodeJitFn);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offTplFn);
		a.ldrXByte(Arm64.X12, Arm64.X11, offFnCode);
		a.ldrXByte(Arm64.X12, Arm64.X12, offClosureRealm);
		a.ldrX(Arm64.X13, Arm64.X26, 4); // currentRealm
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		// (its size: the function, and with variables a closure and their Vector<Ref>, X13 their number)
		a.ldrXByte(Arm64.X12, Arm64.X10, offTplVars);
		a.movImm32(Arm64.X14, 8 + fnWords * 8);
		a.cbzX(Arm64.X12, sizedLbl);
		a.ldurW(Arm64.X13, Arm64.X12, -4);
		a.addXShift(Arm64.X14, Arm64.X14, Arm64.X13, 3);
		a.addXImm(Arm64.X14, Arm64.X14, 16 + closureWords * 8);
		a.bind(sizedLbl);
		a.ldrXByte(Arm64.X15, Arm64.X27, offYoung);
		a.ldrXByte(Arm64.X16, Arm64.X27, offYoung + 8);
		a.addX(Arm64.X15, Arm64.X15, Arm64.X14);
		a.cmpX(Arm64.X15, Arm64.X16);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.strXByte(Arm64.X15, Arm64.X27, offYoung);
		a.subX(Arm64.X15, Arm64.X15, Arm64.X14);
		a.ldrX(Arm64.X16, Arm64.X24, RT_HEAD_FN);
		a.strX(Arm64.X16, Arm64.X15, 0);
		a.addXImm(Arm64.X15, Arm64.X15, 8); // the function
		for (w in 0...fnWords) {
			a.ldrX(Arm64.X16, Arm64.X11, w);
			a.strX(Arm64.X16, Arm64.X15, w);
		}
		a.cbzX(Arm64.X12, namedLbl);
		a.addXImm(Arm64.X16, Arm64.X15, fnWords * 8);
		a.ldrX(Arm64.X17, Arm64.X24, RT_HEAD_CLOSURE);
		a.strX(Arm64.X17, Arm64.X16, 0);
		a.addXImm(Arm64.X16, Arm64.X16, 8); // its closure
		a.strXByte(Arm64.X9, Arm64.X16, offClosureCode);
		a.ldrX(Arm64.X17, Arm64.X26, 4);
		a.strXByte(Arm64.X17, Arm64.X16, offClosureRealm);
		a.strXByte(Arm64.X16, Arm64.X15, offFnCode);
		a.addXImm(Arm64.X17, Arm64.X16, closureWords * 8);
		a.ldrX(Arm64.X14, Arm64.X24, RT_HEAD_REFS);
		a.orrXShift(Arm64.X14, Arm64.X14, Arm64.X13, 32);
		a.orrXShift(Arm64.X14, Arm64.X14, Arm64.X13, 16);
		a.strX(Arm64.X14, Arm64.X17, 0);
		a.addXImm(Arm64.X17, Arm64.X17, 8); // their Vector<Ref>
		a.strXByte(Arm64.X17, Arm64.X16, offClosureRefs);
		// (each from its slot, or from the closure of the function that makes it)
		a.ldrX(Arm64.X10, Arm64.X23, 2);
		a.movzX(Arm64.X14, 0);
		a.bind(loopLbl);
		a.cmpW(Arm64.X14, Arm64.X13);
		a.bCond(Arm64.COND_CS, namedLbl);
		a.ldrWIdx(Arm64.X11, Arm64.X12, Arm64.X14);
		a.tbnzX(Arm64.X11, 31, parentLbl);
		a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X11);
		a.b(putLbl);
		a.bind(parentLbl);
		a.mvnW(Arm64.X11, Arm64.X11);
		a.ldrXIdx(Arm64.X11, Arm64.X10, Arm64.X11);
		a.bind(putLbl);
		a.strXIdx(Arm64.X11, Arm64.X17, Arm64.X14);
		a.addXImm(Arm64.X14, Arm64.X14, 1);
		a.b(loopLbl);
		a.bind(namedLbl);
		a.cbzW(Arm64.X3, storeLbl);
		a.ldrX(Arm64.X9, Arm64.X23, 1);
		a.subXImm(Arm64.X10, Arm64.X3, 1);
		a.ldrXIdx(Arm64.X10, Arm64.X9, Arm64.X10);
		a.strXByte(Arm64.X10, Arm64.X15, offFnName);
		a.bind(storeLbl);
		a.strXIdx(Arm64.X15, Arm64.X19, Arm64.X4);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X4);
		a.ret();
		a.bind(slowLbl);
		emitFrameless(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MISC_NF);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubArray(sj_misc's arguments, X2 = n, X4 = slot): array_from's of n numbers or of n references (no rope): the
	// template copied, its Array and that's storage made with it (one allocation)
	static function emitStubArray():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), scanLbl = a.newLabel(), sizedLbl = a.newLabel(), nextLbl = a.newLabel();
		var storeLbl = a.newLabel(), fieldsLbl = a.newLabel(), copyLbl = a.newLabel(), copiedLbl = a.newLabel();
		var refCopyLbl = a.newLabel(), itemsLbl = a.newLabel(), headLbl = a.newLabel();
		if (jsArrayWords == 0 || offYoung < 0) a.b(slowLbl);
		a.ldrX(Arm64.X9, Arm64.X26, SH_ARRAY);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjProto);
		a.ldrX(Arm64.X11, Arm64.X26, 9); // ArrayProto
		a.cmpX(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_NE, slowLbl);
		// (X12: the kind, AK_F64 of numbers, AK_PTR of references, as the first is; each like it)
		a.movzX(Arm64.X12, Types.AK_F64);
		a.cbzW(Arm64.X2, sizedLbl);
		a.ldrbIdx(Arm64.X14, Arm64.X21, Arm64.X4);
		a.cbnzW(Arm64.X14, scanLbl);
		a.movzX(Arm64.X12, Types.AK_PTR);
		a.bind(scanLbl);
		a.movzX(Arm64.X13, 0);
		var loopLbl = a.newLabel();
		a.bind(loopLbl);
		a.cmpW(Arm64.X13, Arm64.X2);
		a.bCond(Arm64.COND_CS, sizedLbl);
		a.addX(Arm64.X10, Arm64.X4, Arm64.X13);
		a.ldrbIdx(Arm64.X11, Arm64.X21, Arm64.X10);
		a.cmpW(Arm64.X11, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cbnzW(Arm64.X11, nextLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X10);
		a.cbzX(Arm64.X10, nextLbl);
		a.ldurH(Arm64.X10, Arm64.X10, -8);
		a.movImm32(Arm64.X11, tStrRope);
		a.cmpW(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.bind(nextLbl);
		a.addXImm(Arm64.X13, Arm64.X13, 1);
		a.b(loopLbl);
		// (the JsArray, its Array, and with elements their storage)
		a.bind(sizedLbl);
		a.movImm32(Arm64.X14, 8 + jsArrayWords * 8 + 24);
		var allocLbl = a.newLabel();
		a.cbzW(Arm64.X2, allocLbl);
		a.addXShift(Arm64.X14, Arm64.X14, Arm64.X2, 3);
		a.addXImm(Arm64.X14, Arm64.X14, 8);
		a.bind(allocLbl);
		a.ldrXByte(Arm64.X15, Arm64.X27, offYoung);
		a.ldrXByte(Arm64.X16, Arm64.X27, offYoung + 8);
		a.addX(Arm64.X15, Arm64.X15, Arm64.X14);
		a.cmpX(Arm64.X15, Arm64.X16);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.strXByte(Arm64.X15, Arm64.X27, offYoung);
		a.subX(Arm64.X15, Arm64.X15, Arm64.X14);
		a.ldrX(Arm64.X16, Arm64.X24, RT_HEAD_JS_ARRAY);
		a.strX(Arm64.X16, Arm64.X15, 0);
		a.addXImm(Arm64.X15, Arm64.X15, 8); // the JsArray
		for (w in 0...jsArrayWords) {
			a.ldrX(Arm64.X16, Arm64.X9, w);
			a.strX(Arm64.X16, Arm64.X15, w);
		}
		a.addXImm(Arm64.X16, Arm64.X15, jsArrayWords * 8);
		a.ldrX(Arm64.X17, Arm64.X24, RT_HEAD_ARRAY);
		a.strX(Arm64.X17, Arm64.X16, 0);
		a.addXImm(Arm64.X16, Arm64.X16, 8); // the Array: its length and kind, its storage
		a.strW(Arm64.X2, Arm64.X16, 0);
		a.strW(Arm64.X12, Arm64.X16, 1);
		a.cbnzW(Arm64.X2, storeLbl);
		a.ldrX(Arm64.X17, Arm64.X24, RT_EMPTY_NUMS);
		a.strX(Arm64.X17, Arm64.X16, 1);
		a.b(fieldsLbl);
		a.bind(storeLbl);
		a.addXImm(Arm64.X17, Arm64.X16, 16);
		a.ldrX(Arm64.X10, Arm64.X24, RT_HEAD_REFS);
		a.cbzW(Arm64.X12, headLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_HEAD_NUMS);
		a.bind(headLbl);
		a.orrXShift(Arm64.X10, Arm64.X10, Arm64.X2, 32);
		a.orrXShift(Arm64.X10, Arm64.X10, Arm64.X2, 16);
		a.strX(Arm64.X10, Arm64.X17, 0);
		a.addXImm(Arm64.X17, Arm64.X17, 8);
		a.strX(Arm64.X17, Arm64.X16, 1);
		a.movzX(Arm64.X13, 0);
		a.cbzW(Arm64.X12, refCopyLbl);
		a.bind(copyLbl);
		a.cmpW(Arm64.X13, Arm64.X2);
		a.bCond(Arm64.COND_CS, fieldsLbl);
		a.addX(Arm64.X14, Arm64.X4, Arm64.X13);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X14);
		a.strDIdx(Arm64.D0, Arm64.X17, Arm64.X13);
		a.addXImm(Arm64.X13, Arm64.X13, 1);
		a.b(copyLbl);
		a.bind(refCopyLbl);
		a.cmpW(Arm64.X13, Arm64.X2);
		a.bCond(Arm64.COND_CS, fieldsLbl);
		a.addX(Arm64.X14, Arm64.X4, Arm64.X13);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X14);
		a.strXIdx(Arm64.X10, Arm64.X17, Arm64.X13);
		a.addXImm(Arm64.X13, Arm64.X13, 1);
		a.b(refCopyLbl);
		// (numbers its nums, references its items; its length)
		a.bind(fieldsLbl);
		a.cbzW(Arm64.X12, itemsLbl);
		a.strXByte(Arm64.X16, Arm64.X15, offArrNums);
		a.b(copiedLbl);
		a.bind(itemsLbl);
		a.strXByte(Arm64.XZR, Arm64.X15, offArrNums);
		a.strXByte(Arm64.X16, Arm64.X15, offArrItems);
		a.bind(copiedLbl);
		a.scvtfW(Arm64.D0, Arm64.X2);
		a.strDByte(Arm64.D0, Arm64.X15, offArrLen);
		a.strXIdx(Arm64.X15, Arm64.X19, Arm64.X4);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X4);
		a.ret();
		a.bind(slowLbl);
		emitFrameless(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MISC_NF);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubForOfNext(sj_misc's arguments, X2 = a0, X4 = slot): for_of_next's of an array's own iterator of its values, where
	// the element is there or the array has ended (Run.jitForOfNext's)
	static function emitStubForOfNext():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), itemsLbl = a.newLabel(), endLbl = a.newLabel(), valueLbl = a.newLabel();
		var haveLbl = a.newLabel();
		a.subX(Arm64.X9, Arm64.X4, Arm64.X2);
		a.subXImm(Arm64.X9, Arm64.X9, 3); // the iterator's slot, its next's after it
		a.addXImm(Arm64.X11, Arm64.X9, 1);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X11);
		a.orrW(Arm64.X10, Arm64.X10, Arm64.X12);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X11);
		a.ldrX(Arm64.X12, Arm64.X26, SH_ARRAY_NEXT);
		a.cbzX(Arm64.X12, slowLbl);
		a.cmpX(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X9); // it
		a.cbzX(Arm64.X10, slowLbl);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.movImm32(Arm64.X13, tJsIterator);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrb(Arm64.X12, Arm64.X10, offItFinished);
		a.cbnzW(Arm64.X12, slowLbl);
		// (of the kinds, "values" the one of six)
		a.ldrXByte(Arm64.X12, Arm64.X10, offItKind);
		a.cbzX(Arm64.X12, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X12, 0);
		a.cmpWImm(Arm64.X12, 6);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offItTarget); // the array
		a.cbzX(Arm64.X11, slowLbl);
		a.ldurH(Arm64.X12, Arm64.X11, -8);
		a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
		a.tbzX(Arm64.X12, 1, slowLbl); // TF_JSARR
		a.ldrWByte(Arm64.X12, Arm64.X11, offObjBits);
		a.tbnzX(Arm64.X12, proxyBit, slowLbl);
		a.ldrDByte(Arm64.D0, Arm64.X10, offItIndex);
		a.ldrDByte(Arm64.D1, Arm64.X11, offArrLen);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_GE, endLbl);
		a.fcvtzsW(Arm64.X12, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X12, 0);
		a.bCond(Arm64.COND_LT, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offArrNums);
		a.cbzX(Arm64.X13, itemsLbl);
		a.ldrW(Arm64.X14, Arm64.X13, 0);
		a.cmpW(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X13, 1);
		a.ldrDIdx(Arm64.D2, Arm64.X13, Arm64.X12);
		a.strDIdx(Arm64.D2, Arm64.X20, Arm64.X4);
		a.movzX(Arm64.X14, 1);
		a.strbIdx(Arm64.X14, Arm64.X21, Arm64.X4);
		a.b(valueLbl);
		a.bind(itemsLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offArrItems);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrW(Arm64.X14, Arm64.X13, 0);
		a.cmpW(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X13, 1);
		a.ldrXIdx(Arm64.X13, Arm64.X13, Arm64.X12);
		a.cbzX(Arm64.X13, haveLbl);
		a.ldurH(Arm64.X14, Arm64.X13, -8);
		a.movImm32(Arm64.X15, tHole);
		a.cmpW(Arm64.X14, Arm64.X15);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.bind(haveLbl);
		// (the value, then its index past it and done false)
		a.fmovOne(Arm64.D1);
		a.fadd(Arm64.D1, Arm64.D0, Arm64.D1);
		a.strDByte(Arm64.D1, Arm64.X10, offItIndex);
		a.ldrX(Arm64.X14, Arm64.X24, RT_BOOL_FALSE);
		a.addXImm(Arm64.X15, Arm64.X4, 1);
		a.strXIdx(Arm64.X14, Arm64.X19, Arm64.X15);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X15);
		emitStoreDynAndRet(a, Arm64.X13, Arm64.X4);
		a.bind(valueLbl);
		a.fmovOne(Arm64.D1);
		a.fadd(Arm64.D1, Arm64.D0, Arm64.D1);
		a.strDByte(Arm64.D1, Arm64.X10, offItIndex);
		a.ldrX(Arm64.X14, Arm64.X24, RT_BOOL_FALSE);
		a.addXImm(Arm64.X15, Arm64.X4, 1);
		a.strXIdx(Arm64.X14, Arm64.X19, Arm64.X15);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X15);
		a.ret();
		// (ended: the iterator finished and undefined on the stack, the value undefined and done true)
		a.bind(endLbl);
		a.movzX(Arm64.X12, 1);
		a.strb(Arm64.X12, Arm64.X10, offItFinished);
		a.ldrX(Arm64.X12, Arm64.X26, 0); // undef
		a.strXIdx(Arm64.X12, Arm64.X19, Arm64.X9);
		a.strXIdx(Arm64.X12, Arm64.X19, Arm64.X4);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X4);
		a.ldrX(Arm64.X14, Arm64.X24, RT_BOOL_TRUE);
		a.addXImm(Arm64.X15, Arm64.X4, 1);
		a.strXIdx(Arm64.X14, Arm64.X19, Arm64.X15);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X15);
		a.ret();
		a.bind(slowLbl);
		emitFrameless(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MISC_NF);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Shared top-level entry trampoline called via Mem.callRef2(stubEnter, f, argsPtr).
	// argsPtr[0..64]: [refs, nums, tags, numConsts, meta, rtTable, metaLimit, fastEntry, the thread block or null]
	static function emitStubEnter():Ptr {
		var a = new Arm64();
		a.stpPre(Arm64.X29, Arm64.X30, -112);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);
		a.stpOff(Arm64.X25, Arm64.X26, 64);
		a.stpOff(Arm64.X27, Arm64.X28, 96);
		a.strX(Arm64.X1, Arm64.SP, 10); // save argsPtr at [SP, #80]
		a.ldrWByte(Arm64.X28, Arm64.X0, offFrameBase); // X28: the running function's base (its Frame may not be made)
		// (the thread's block, hxmc's TLS: looked up once for the args that enter many times, args[64])
		var tlsLbl = a.newLabel();
		a.ldrX(Arm64.X27, Arm64.X1, 8);
		a.cbnzX(Arm64.X27, tlsLbl);
		a.ldrX(Arm64.X9, Arm64.X1, 5);
		a.ldrX(Arm64.X15, Arm64.X9, RT_TLS_BASE);
		a.blr(Arm64.X15);
		a.movX(Arm64.X27, Arm64.X0);
		a.ldrX(Arm64.X1, Arm64.SP, 10);
		a.strX(Arm64.X27, Arm64.X1, 8);
		a.bind(tlsLbl);
		a.ldrX(Arm64.X19, Arm64.X1, 0); // refs
		a.ldrX(Arm64.X20, Arm64.X1, 1); // nums
		a.ldrX(Arm64.X21, Arm64.X1, 2); // tags
		a.ldrX(Arm64.X22, Arm64.X1, 3); // numConsts
		a.ldrX(Arm64.X23, Arm64.X1, 4); // meta
		a.ldrX(Arm64.X24, Arm64.X1, 5); // rtTable
		a.ldrX(Arm64.X25, Arm64.X24, RT_TYPE_FLAGS);
		a.ldrX(Arm64.X26, Arm64.X1, 6); // metaLimit
		a.ldrX(Arm64.X15, Arm64.X1, 7); // fastEntry
		a.blr(Arm64.X15);
		a.ldrX(Arm64.X9, Arm64.SP, 10); // saved argsPtr
		a.strW(Arm64.X0, Arm64.X9, 0);  // write status into argsPtr[0]
		a.movzX(Arm64.X0, 0);           // return null (valid Dynamic for Mem.callRef2!)
		a.ldpOff(Arm64.X27, Arm64.X28, 96);
		a.ldpOff(Arm64.X25, Arm64.X26, 64);
		a.ldpOff(Arm64.X23, Arm64.X24, 48);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 112);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubFrame() -> X0: the running function's Frame (X23's entry), made with its callers' not yet made, as sj_frame
	// makes them (which it calls where Run.frames has none pooled). Keeps X1..X17 and D0..D7: a stub's slow path calls it
	// with a helper's arguments set up.
	static function emitStubFrame():Ptr {
		var a = new Arm64();
		a.stpPre(Arm64.X29, Arm64.X30, -208);
		a.stpOff(Arm64.X1, Arm64.X2, 16);
		a.stpOff(Arm64.X3, Arm64.X4, 32);
		a.stpOff(Arm64.X5, Arm64.X6, 48);
		a.stpOff(Arm64.X7, Arm64.X8, 64);
		a.stpOff(Arm64.X9, Arm64.X10, 80);
		a.stpOff(Arm64.X11, Arm64.X12, 96);
		a.stpOff(Arm64.X13, Arm64.X14, 112);
		a.stpOff(Arm64.X16, Arm64.X17, 128);
		a.stpDOff(Arm64.D0, Arm64.D1, 144);
		a.stpDOff(Arm64.D2, Arm64.D3, 160);
		a.stpDOff(Arm64.D4, Arm64.D5, 176);
		a.stpDOff(Arm64.D6, Arm64.D7, 192);
		if (JitStats.on) emitCount(a, 3, Arm64.X15, Arm64.X16);

		// X9 = the nearest entry with a Frame (X10), down from X23 (the slab's first has one)
		var findLbl = a.newLabel(), foundLbl = a.newLabel(), upLbl = a.newLabel(), doneLbl = a.newLabel(), haxeLbl = a.newLabel();
		a.movX(Arm64.X9, Arm64.X23);
		a.bind(findLbl);
		a.ldrX(Arm64.X10, Arm64.X9, 0);
		a.cbnzX(Arm64.X10, foundLbl);
		a.subXImm(Arm64.X9, Arm64.X9, META);
		a.b(findLbl);
		a.bind(foundLbl);
		a.movImm32(Arm64.X14, 1023);

		// Up to X23, an entry's Frame from its caller's (X10): Frame.set's, Run.enter's
		a.bind(upLbl);
		a.cmpX(Arm64.X9, Arm64.X23);
		a.bCond(Arm64.COND_EQ, doneLbl);
		a.ldrX(Arm64.X16, Arm64.X24, RT_RUN_DEPTH);
		a.ldrW(Arm64.X16, Arm64.X16, 0);          // W16 = d
		a.ldrX(Arm64.X8, Arm64.X26, 3);
		a.ldrXIdx(Arm64.X8, Arm64.X8, Arm64.X16); // X8 = nf = Run.frames[d]
		a.cbzX(Arm64.X8, haxeLbl);
		a.addXImm(Arm64.X9, Arm64.X9, META);
		a.ldrW(Arm64.X11, Arm64.X9, 10);           // W11 = at
		// the caller's pc and sp at the call
		a.lsrWImm(Arm64.X12, Arm64.X11, 20);
		a.strWByte(Arm64.X12, Arm64.X10, offFramePc);
		a.ldrWByte(Arm64.X13, Arm64.X10, offFrameBase);
		a.lsrWImm(Arm64.X12, Arm64.X11, 10);
		a.andW(Arm64.X12, Arm64.X12, Arm64.X14);
		a.addW(Arm64.X12, Arm64.X13, Arm64.X12);
		a.strWByte(Arm64.X12, Arm64.X10, offFrameSp);
		a.andW(Arm64.X12, Arm64.X11, Arm64.X14);
		a.addW(Arm64.X13, Arm64.X13, Arm64.X12);  // W13 = base
		a.ldrX(Arm64.X4, Arm64.X9, 4);            // fn
		a.ldrXByte(Arm64.X5, Arm64.X4, offFnCode); // c
		a.ldrXByte(Arm64.X6, Arm64.X5, offClosureCode);
		a.ldrWByte(Arm64.X11, Arm64.X6, offCodeLocalCount);
		a.ldrWByte(Arm64.X12, Arm64.X6, offCodeMaxStack);
		a.strWByte(Arm64.XZR, Arm64.X8, offFramePc);
		a.strWByte(Arm64.X13, Arm64.X8, offFrameBase);
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_TOP);
		a.ldrW(Arm64.X17, Arm64.X15, 0);
		a.strWByte(Arm64.X17, Arm64.X8, offFrameSavedTop);
		a.addW(Arm64.X17, Arm64.X13, Arm64.X11);
		a.strWByte(Arm64.X17, Arm64.X8, offFrameStackBase);
		a.strWByte(Arm64.X17, Arm64.X8, offFrameSp);
		a.addW(Arm64.X17, Arm64.X17, Arm64.X12);
		a.strW(Arm64.X17, Arm64.X15, 0);          // Run.top = base + localCount + maxStack
		a.ldrXByte(Arm64.X17, Arm64.X10, offFrameS);
		a.strXByte(Arm64.X17, Arm64.X8, offFrameS);
		a.ldrX(Arm64.X17, Arm64.X26, 0);          // undef (static old -> no barrier!)
		a.strXByte(Arm64.X17, Arm64.X8, offFrameNewTarget);
		a.strXByte(Arm64.XZR, Arm64.X8, offFrameArgs);
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_ACTIVE_DEPTH);
		a.strW(Arm64.X16, Arm64.X15, 0);          // Run.activeDepth = d
		a.addWImm(Arm64.X16, Arm64.X16, 1);
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_DEPTH);
		a.strW(Arm64.X16, Arm64.X15, 0);          // Run.depth = d + 1
		a.ldrX(Arm64.X12, Arm64.X9, 3);           // self
		// nf.fn, c, self, caller: no barrier where the value is old or the slot's was young (remembered)
		a.ldrX(Arm64.X3, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X3, Arm64.X3, 0);
		a.ldrX(Arm64.X7, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X7, Arm64.X7, 0);
		a.subX(Arm64.X7, Arm64.X7, Arm64.X3);     // X7 = youngSize
		emitSetRef(a, offFrameFn, Arm64.X4);
		emitSetRef(a, offFrameC, Arm64.X5);
		emitSetRef(a, offFrameSelf, Arm64.X12);
		emitSetRef(a, offFrameCaller, Arm64.X10);
		a.strX(Arm64.X8, Arm64.X9, 0);            // the entry's Frame (shadow stack: no barrier)
		if (JitStats.on) emitCount(a, 2, Arm64.X15, Arm64.X16);
		a.movX(Arm64.X10, Arm64.X8);
		a.b(upLbl);

		// (no frame pooled for d: sj_frame makes it and the rest)
		a.bind(haxeLbl);
		a.movX(Arm64.X0, Arm64.X23);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_FRAME);
		a.blr(Arm64.X15);
		a.movX(Arm64.X10, Arm64.X0);

		a.bind(doneLbl);
		a.movX(Arm64.X0, Arm64.X10);
		a.ldpDOff(Arm64.D6, Arm64.D7, 192);
		a.ldpDOff(Arm64.D4, Arm64.D5, 176);
		a.ldpDOff(Arm64.D2, Arm64.D3, 160);
		a.ldpDOff(Arm64.D0, Arm64.D1, 144);
		a.ldpOff(Arm64.X16, Arm64.X17, 128);
		a.ldpOff(Arm64.X13, Arm64.X14, 112);
		a.ldpOff(Arm64.X11, Arm64.X12, 96);
		a.ldpOff(Arm64.X9, Arm64.X10, 80);
		a.ldpOff(Arm64.X7, Arm64.X8, 64);
		a.ldpOff(Arm64.X5, Arm64.X6, 48);
		a.ldpOff(Arm64.X3, Arm64.X4, 32);
		a.ldpOff(Arm64.X1, Arm64.X2, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 208);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// X8's ref field at `off` = `val`: no barrier where it is the same, where `val` is old, or where the slot's was young
	// (remembered). X3 the young space's start, X7 its size; clobbers X0..X2, X15..X17 (stubSetRefWB)
	static function emitSetRef(a:Arm64, off:Int, val:Int):Void {
		var skipLbl = a.newLabel(), storeLbl = a.newLabel();
		a.ldrXByte(Arm64.X16, Arm64.X8, off);
		a.cmpX(Arm64.X16, val);
		a.bCond(Arm64.COND_EQ, skipLbl);
		a.subX(Arm64.X15, val, Arm64.X3);
		a.cmpX(Arm64.X15, Arm64.X7);
		a.bCond(Arm64.COND_CS, storeLbl);
		a.subX(Arm64.X15, Arm64.X16, Arm64.X3);
		a.cmpX(Arm64.X15, Arm64.X7);
		a.bCond(Arm64.COND_CC, storeLbl);
		a.movX(Arm64.X0, Arm64.X8);
		a.movImm32(Arm64.X1, off);
		a.movX(Arm64.X2, val);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_SET_REF_WB);
		a.blr(Arm64.X15);
		a.b(skipLbl);
		a.bind(storeLbl);
		a.strXByte(val, Arm64.X8, off);
		a.bind(skipLbl);
	}

	// one more of RT_STATS' `i`th count, with two registers free
	static function emitCount(a:Arm64, i:Int, r:Int, t:Int):Void {
		a.ldrX(r, Arm64.X24, RT_STATS);
		a.ldrX(t, r, i);
		a.addXImm(t, t, 1);
		a.strX(t, r, i);
	}

	// calls made in compiled code (JitStats): to SlotsJit (0), to MirJit leaves (1); Frames stubFrame made for them (2),
	// asked for (3)
	public static function calls(i:Int):Int
		return available ? Mem.getI64(Mem.getPtr(rtTable, RT_STATS * 8), i * 8).toInt() : 0;

	// sj_misc_nf's first and last arguments: X0 the running function's meta entry, W6 its base (its Frame may not be made)
	static function emitFrameless(a:Arm64):Void {
		a.movX(Arm64.X0, Arm64.X23);
		a.movW(Arm64.X6, Arm64.X28);
	}

	// X0 = the running function's Frame, made if not yet: in a stub (X30 its caller's, kept)
	static function emitFrame(a:Arm64):Void {
		var haveLbl = a.newLabel();
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.cbnzX(Arm64.X0, haveLbl);
		a.stpPre(Arm64.X29, Arm64.X30, -16);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_FRAME);
		a.blr(Arm64.X15);
		a.ldpPost(Arm64.X29, Arm64.X30, 16);
		a.bind(haveLbl);
	}

	// Write-barrier helper for ref fields: stubSetRefWB(X0 = obj, X1 = byteOff, X2 = val).
	// Preserves X3..X14 and X19..X26! Clobbers only X0, X1, X2, X15, X16, X17.
	// Safe across rt_write_barrier because rt_write_barrier NEVER triggers GC.
	static function emitStubSetRefWB():Ptr {
		var a = new Arm64();
		var doneLbl = a.newLabel();
		var slowLbl = a.newLabel();
		a.addX(Arm64.X16, Arm64.X0, Arm64.X1); // slotAddr = obj + byteOff
		a.ldrX(Arm64.X1, Arm64.X16, 0);        // X1 = prev
		a.cmpX(Arm64.X1, Arm64.X2);
		a.bCond(Arm64.COND_EQ, doneLbl);
		a.strX(Arm64.X2, Arm64.X16, 0);        // *slotAddr = val
		a.ldrX(Arm64.X17, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X17, Arm64.X17, 0);       // X17 = ys
		a.ldrX(Arm64.X15, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X15, Arm64.X15, 0);
		a.subX(Arm64.X15, Arm64.X15, Arm64.X17); // X15 = youngSize
		a.subX(Arm64.X1, Arm64.X1, Arm64.X17);   // prev - ys
		a.cmpX(Arm64.X1, Arm64.X15);
		a.bCond(Arm64.COND_CC, doneLbl);       // prev was already young -> slot already remembered!
		a.subX(Arm64.X1, Arm64.X2, Arm64.X17);   // val - ys
		a.cmpX(Arm64.X1, Arm64.X15);
		a.bCond(Arm64.COND_CS, doneLbl);       // val not young (incl. null!) -> no barrier
		a.subX(Arm64.X1, Arm64.X0, Arm64.X17);   // obj - ys
		a.cmpX(Arm64.X1, Arm64.X15);
		a.bCond(Arm64.COND_CC, doneLbl);       // obj is young -> no barrier

		a.bind(slowLbl);
		// rt_write_barrier(X0 = obj, X1 = slotAddr, X2 = val) — never allocates / never GCs!
		a.stpPre(Arm64.X29, Arm64.X30, -112);
		a.stpOff(Arm64.X3, Arm64.X4, 16);
		a.stpOff(Arm64.X5, Arm64.X6, 32);
		a.stpOff(Arm64.X7, Arm64.X8, 48);
		a.stpOff(Arm64.X9, Arm64.X10, 64);
		a.stpOff(Arm64.X11, Arm64.X12, 80);
		a.stpOff(Arm64.X13, Arm64.X14, 96);
		a.movX(Arm64.X1, Arm64.X16);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.blr(Arm64.X15);
		a.ldpOff(Arm64.X13, Arm64.X14, 96);
		a.ldpOff(Arm64.X11, Arm64.X12, 80);
		a.ldpOff(Arm64.X9, Arm64.X10, 64);
		a.ldpOff(Arm64.X7, Arm64.X8, 48);
		a.ldpOff(Arm64.X5, Arm64.X6, 32);
		a.ldpOff(Arm64.X3, Arm64.X4, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 112);
		a.bind(doneLbl);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Emits: store Dynamic value in `valReg` into dynamic slot `slotReg` (clobbers X12, D0), then `MOV W0, #0; RET`.
	static function emitStoreDynAndRet(a:Arm64, valReg:Int, slotReg:Int):Void {
		var isRefLbl = a.newLabel();
		var isF64Lbl = a.newLabel();
		var isI32Lbl = a.newLabel();
		a.cbzX(valReg, isRefLbl);
		a.ldurH(Arm64.X12, valReg, -8);
		a.cmpWImm(Arm64.X12, Types.T_BOXFLOAT);
		a.bCond(Arm64.COND_EQ, isF64Lbl);
		a.cmpWImm(Arm64.X12, Types.T_BOXINT);
		a.bCond(Arm64.COND_EQ, isI32Lbl);
		a.bind(isRefLbl);
		a.strXIdx(valReg, Arm64.X19, slotReg);
		a.strbIdx(Arm64.XZR, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(isF64Lbl);
		a.ldrD(Arm64.D0, valReg, 0);
		a.strDIdx(Arm64.D0, Arm64.X20, slotReg);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(isI32Lbl);
		a.ldrW(Arm64.X12, valReg, 0);
		a.scvtfW(Arm64.D0, Arm64.X12);
		a.strDIdx(Arm64.D0, Arm64.X20, slotReg);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
	}

	// Emits: read obj.getSlot(slotW) into X10, where obj is in `objReg` and slot index (u32) is in `slotReg`.
	// Clobbers X10, X12.
	static function emitReadObjSlot(a:Arm64, objReg:Int, slotReg:Int):Void {
		var ovfLbl = a.newLabel();
		var doneLbl = a.newLabel();
		a.cmpWImm(slotReg, 4);
		a.bCond(Arm64.COND_CS, ovfLbl);
		a.addXImm(Arm64.X12, objReg, offObjS0);
		a.ldrXIdx(Arm64.X10, Arm64.X12, slotReg);
		a.b(doneLbl);
		a.bind(ovfLbl);
		a.ldrXByte(Arm64.X12, objReg, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X12, 1); // slots.data at offset 8
		a.subXImm(Arm64.X10, slotReg, 4);
		a.ldrXIdx(Arm64.X10, Arm64.X12, Arm64.X10);
		a.bind(doneLbl);
	}

	// Emits: to eqLbl where the string `o` has the units of the string X10, to neLbl where not, to slowLbl where their widths
	// differ. Clobbers X12 to X14.
	static function emitSameStr(a:Arm64, o:Int, eqLbl:Int, neLbl:Int, slowLbl:Int):Void {
		var loopLbl = a.newLabel();
		a.ldrW(Arm64.X12, o, 0);
		a.ldrW(Arm64.X13, Arm64.X10, 0);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, neLbl);
		a.ldurH(Arm64.X13, o, -8);
		a.ldurH(Arm64.X14, Arm64.X10, -8);
		a.cmpW(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X13, Types.T_STRING);
		a.bCond(Arm64.COND_NE, loopLbl);
		a.lslXImm(Arm64.X12, Arm64.X12, 1);
		a.bind(loopLbl);
		a.cbzW(Arm64.X12, eqLbl);
		a.subXImm(Arm64.X12, Arm64.X12, 1);
		a.addX(Arm64.X13, o, Arm64.X12);
		a.ldrb(Arm64.X13, Arm64.X13, 4);
		a.addX(Arm64.X14, Arm64.X10, Arm64.X12);
		a.ldrb(Arm64.X14, Arm64.X14, 4);
		a.cmpW(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_EQ, loopLbl);
		a.b(neLbl);
	}

	// Emits: W14 = the shape X15's slot of the string X10, negative where it has none (Shape.slotOf's last lookups), to slowLbl
	// where they do not tell. Clobbers X11 to X13, X16.
	static function emitSlotOf(a:Arm64, slowLbl:Int):Void {
		var manyLbl = a.newLabel(), sameLbl = a.newLabel(), noneLbl = a.newLabel(), doneLbl = a.newLabel(), hitLbl = a.newLabel();
		a.ldrXByte(Arm64.X16, Arm64.X15, offShapeKeys);
		a.ldrW(Arm64.X12, Arm64.X16, 0);
		a.cmpWImm(Arm64.X12, 1);
		a.bCond(Arm64.COND_HI, manyLbl);
		a.movnX(Arm64.X14, 0);
		a.bCond(Arm64.COND_NE, doneLbl);
		a.ldrX(Arm64.X16, Arm64.X16, 1);
		a.ldrX(Arm64.X16, Arm64.X16, 0);
		a.cbzX(Arm64.X16, doneLbl);
		a.cmpX(Arm64.X16, Arm64.X10);
		a.bCond(Arm64.COND_EQ, sameLbl);
		// (hashes known and unequal: another key)
		var compareLbl = a.newLabel();
		a.ldurW(Arm64.X11, Arm64.X10, -4);
		a.cbzW(Arm64.X11, compareLbl);
		a.ldurW(Arm64.X12, Arm64.X16, -4);
		a.cbzW(Arm64.X12, compareLbl);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, noneLbl);
		a.bind(compareLbl);
		emitSameStr(a, Arm64.X16, sameLbl, noneLbl, slowLbl);
		a.bind(noneLbl);
		a.movnX(Arm64.X14, 0);
		a.b(doneLbl);
		a.bind(sameLbl);
		a.movzX(Arm64.X14, 0);
		a.b(doneLbl);
		a.bind(manyLbl);
		a.ldurW(Arm64.X11, Arm64.X10, -4); // hash
		a.cbzW(Arm64.X11, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X15, offShapeLookup);
		a.lslXImm(Arm64.X13, Arm64.X12, 5);
		a.subX(Arm64.X13, Arm64.X13, Arm64.X12);
		a.eorW(Arm64.X13, Arm64.X11, Arm64.X13);
		a.lsrWImm(Arm64.X14, Arm64.X11, 13);
		a.eorW(Arm64.X13, Arm64.X13, Arm64.X14);
		a.movImm32(Arm64.X14, Shape.LOOKUPS - 1);
		a.andW(Arm64.X13, Arm64.X13, Arm64.X14);
		a.ldrX(Arm64.X14, Arm64.X26, 7); // lookupMeta: [lookup, slot]
		a.addXShift(Arm64.X14, Arm64.X14, Arm64.X13, 3);
		a.ldrW(Arm64.X16, Arm64.X14, 0);
		a.cmpW(Arm64.X16, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrW(Arm64.X16, Arm64.X14, 1);
		a.ldrX(Arm64.X14, Arm64.X26, 8); // lookupKeys
		a.ldrXIdx(Arm64.X11, Arm64.X14, Arm64.X13);
		a.cmpX(Arm64.X11, Arm64.X10);
		a.bCond(Arm64.COND_EQ, hitLbl);
		// (the same key in another string: its hash, then its units)
		a.cbzX(Arm64.X11, slowLbl);
		a.ldurW(Arm64.X12, Arm64.X11, -4);
		a.ldurW(Arm64.X13, Arm64.X10, -4);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		emitSameStr(a, Arm64.X11, hitLbl, slowLbl, slowLbl);
		a.bind(hitLbl);
		a.sxtw(Arm64.X14, Arm64.X16);
		a.bind(doneLbl);
	}

	// stubGetField(X0 = obj, X1 = objSlot (-1 for this), X2 = ci, X3 = dstSlot, X4 = pc) -> W0 (0 or -2)
	// Handles: monomorphic own (inline + overflow), monomorphic proto, polymorphic site.found (OWN/PROTO/ABSENT).
	static function emitStubGetField():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkProtoLbl = a.newLabel();
		var checkFoundLbl = a.newLabel();
		var foundLoopLbl = a.newLabel();
		var foundNextLbl = a.newLabel();
		var storeValLbl = a.newLabel();

		// 1. Check obj != null && is JsObject
		a.cbzX(Arm64.X0, slowLbl);
		a.ldurH(Arm64.X9, Arm64.X0, -8);
		a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X9);
		a.tbzX(Arm64.X9, 0, slowLbl);

		// 2. X11 = b.consts[ci] (Site*), X12 = obj.shape
		a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X12, Arm64.X0, offObjShape);

		// Secondary entry point (RT_STUB_GET_FIELD_MISS): caller already verified non-null JsObject
		// and passed X0 = obj, X11 = Site*, X12 = obj.shape!
		stubGetFieldMissOff = a.code.length;

		// 3. Monomorphic own: obj.shape == site.ownShape
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkProtoLbl);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
		emitReadObjSlot(a, Arm64.X0, Arm64.X14);
		a.b(storeValLbl);

		// 4. Monomorphic proto: obj.shape == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch
		a.bind(checkProtoLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrXByte(Arm64.X13, Arm64.X0, offObjProto);
		a.ldrXByte(Arm64.X14, Arm64.X11, offSiteProtoObj);
		a.cmpX(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrX(Arm64.X13, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X13, Arm64.X13, 0);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoEpoch);
		a.cmpW(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoHolder);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoSlot);
		emitReadObjSlot(a, Arm64.X13, Arm64.X14);
		a.b(storeValLbl);

		// 5. Polymorphic site.found loop (X11 = Site*, X12 = obj.shape)
		// X5 = found.data, X6 = found.length, X7 = index (0..len)
		a.bind(checkFoundLbl);
		a.ldrXByte(Arm64.X5, Arm64.X11, offSiteFound);
		a.ldrW(Arm64.X6, Arm64.X5, 0); // found.length
		a.cbzW(Arm64.X6, slowLbl);
		a.ldrX(Arm64.X5, Arm64.X5, 1); // found.data
		a.movzX(Arm64.X7, 0);

		a.bind(foundLoopLbl);
		a.ldrXIdx(Arm64.X13, Arm64.X5, Arm64.X7); // X13 = Found*
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundShape);
		a.cmpX(Arm64.X14, Arm64.X12);
		a.bCond(Arm64.COND_NE, foundNextLbl);

		// Matched shape! Check fd.kind: OWN (0), PROTO (3), ABSENT (5)
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundKind);
		var notOwnLbl = a.newLabel(), ownLbl = a.newLabel();
		a.cbnzW(Arm64.X14, notOwnLbl);
		a.bind(ownLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X0, Arm64.X14);
		a.b(storeValLbl);

		a.bind(notOwnLbl);
		var isAbsentLbl = a.newLabel(), ownGetterLbl = a.newLabel(), callGetterLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.PROTO);
		a.bCond(Arm64.COND_EQ, isAbsentLbl); // shared epoch+proto check below
		a.cmpWImm(Arm64.X14, Sites.Found.ABSENT);
		a.bCond(Arm64.COND_EQ, isAbsentLbl);
		a.cmpWImm(Arm64.X14, Sites.Found.SET);
		a.bCond(Arm64.COND_EQ, ownLbl);
		a.cmpWImm(Arm64.X14, Sites.Found.GETTER);
		a.bCond(Arm64.COND_EQ, ownGetterLbl);
		a.cmpWImm(Arm64.X14, Sites.Found.INHERITED_GETTER);
		a.bCond(Arm64.COND_NE, foundNextLbl);

		a.bind(isAbsentLbl);
		// Check fd.epoch == Shapes.epoch && fd.proto == obj.proto
		a.ldrX(Arm64.X9, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X9, Arm64.X9, 0);
		a.ldrWByte(Arm64.X10, Arm64.X13, offFoundEpoch);
		a.cmpW(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrXByte(Arm64.X9, Arm64.X0, offObjProto);
		a.ldrXByte(Arm64.X10, Arm64.X13, offFoundProto);
		a.cmpX(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		// Differentiate PROTO vs ABSENT
		var doAbsentLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.ABSENT);
		a.bCond(Arm64.COND_EQ, doAbsentLbl);
		// PROTO / INHERITED_GETTER
		a.ldrXByte(Arm64.X9, Arm64.X13, offFoundHolder);
		a.ldrWByte(Arm64.X11, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X9, Arm64.X11);
		a.cmpWImm(Arm64.X14, Sites.Found.PROTO);
		a.bCond(Arm64.COND_EQ, storeValLbl);
		a.b(callGetterLbl);

		a.bind(ownGetterLbl);
		a.ldrWByte(Arm64.X11, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X0, Arm64.X11);

		// GETTER / INHERITED_GETTER: a call of it as a method's, obj and the getter where the value goes
		var domGetterLbl = a.newLabel();
		a.bind(callGetterLbl);
		a.ldrXByte(Arm64.X10, Arm64.X10, offAccGetter);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrWByte(Arm64.X11, Arm64.X10, offFnDomKind);
		a.cbnzW(Arm64.X11, domGetterLbl);
		a.strXIdx(Arm64.X0, Arm64.X19, Arm64.X3);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X3);
		a.addXImm(Arm64.X9, Arm64.X3, 1);
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X9);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X9);
		a.movzX(Arm64.X0, 0);
		a.addXImm(Arm64.X1, Arm64.X3, 2);
		a.movX(Arm64.X2, Arm64.X4);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_CALL_METHOD);
		a.br(Arm64.X15);

		// Direct inline ARM64 DOM field getters (bypasses Accessor + Bind + closure + wrapNode!)
		var domNotIntLbl = a.newLabel(), domNodeLbl = a.newLabel(), domNotNodeLbl = a.newLabel();
		var domNotOwnerLbl = a.newLabel(), domNotParentElLbl = a.newLabel(), domNotElStrLbl = a.newLabel();
		var domRetNullLbl = a.newLabel(), domStoreRefLbl = a.newLabel();
		a.bind(domGetterLbl);
		a.ldrX(Arm64.X14, Arm64.X24, RT_DOM_INFO);
		a.ldrW(Arm64.X13, Arm64.X14, 0); // domTypeIdx
		a.cbzW(Arm64.X13, slowLbl);
		a.ldurH(Arm64.X12, Arm64.X0, -8); // obj.tindex
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X14, 1); // offDomTarget
		a.addX(Arm64.X9, Arm64.X0, Arm64.X12);
		a.ldrX(Arm64.X9, Arm64.X9, 0); // X9 = obj.target
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X12, Arm64.X9, -8); // target.tindex
		a.ldrX(Arm64.X13, Arm64.X14, 3); // domNodeFlags (+24)
		a.ldrbIdx(Arm64.X12, Arm64.X13, Arm64.X12); // W12: bit 0 = Node, bit 1 = Element
		a.tbzX(Arm64.X12, 0, slowLbl);
		a.ldrWByte(Arm64.X13, Arm64.X10, offFnDomOff); // W13 = field byte offset

		// DOM_INT (1): nodeType
		a.cmpWImm(Arm64.X11, DOM_INT);
		a.bCond(Arm64.COND_NE, domNotIntLbl);
		a.addX(Arm64.X9, Arm64.X9, Arm64.X13);
		a.ldrW(Arm64.X10, Arm64.X9, 0);
		a.scvtfW(Arm64.D0, Arm64.X10);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X3);
		a.movzX(Arm64.X10, 1);
		a.strbIdx(Arm64.X10, Arm64.X21, Arm64.X3);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// DOM_NODE (2): firstChild, lastChild, previousSibling, nextSibling, parentNode
		var domWrapNodeLbl = a.newLabel();
		a.bind(domNotIntLbl);
		a.cmpWImm(Arm64.X11, DOM_NODE);
		a.bCond(Arm64.COND_NE, domNotNodeLbl);
		a.bind(domNodeLbl);
		a.addX(Arm64.X9, Arm64.X9, Arm64.X13);
		a.ldrX(Arm64.X10, Arm64.X9, 0); // child/sibling/parent Node
		a.cbzX(Arm64.X10, domRetNullLbl);
		a.bind(domWrapNodeLbl);
		a.ldrW(Arm64.X12, Arm64.X14, 2); // offTargetRare (+8)
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.ldrX(Arm64.X10, Arm64.X10, 0); // node.rare
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X14, 5); // offRareScript (+20)
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.ldrX(Arm64.X10, Arm64.X10, 0); // rare.script (cached JsDom wrapper)
		a.cbzX(Arm64.X10, slowLbl);
		a.b(domStoreRefLbl);

		// DOM_OWNER_DOC (3): ownerDocument (null for Document nodeType == 9, else node.doc)
		a.bind(domNotNodeLbl);
		a.cmpWImm(Arm64.X11, DOM_OWNER_DOC);
		a.bCond(Arm64.COND_NE, domNotOwnerLbl);
		a.ldrW(Arm64.X12, Arm64.X14, 3); // offNodeType (+12)
		a.addX(Arm64.X15, Arm64.X9, Arm64.X12);
		a.ldrW(Arm64.X15, Arm64.X15, 0);
		a.cmpWImm(Arm64.X15, 9); // Node.DOCUMENT_NODE
		a.bCond(Arm64.COND_EQ, domRetNullLbl);
		a.b(domNodeLbl);

		// DOM_PARENT_EL (4): parentElement
		a.bind(domNotOwnerLbl);
		a.cmpWImm(Arm64.X11, DOM_PARENT_EL);
		a.bCond(Arm64.COND_NE, domNotParentElLbl);
		a.addX(Arm64.X9, Arm64.X9, Arm64.X13);
		a.ldrX(Arm64.X10, Arm64.X9, 0); // parentNode
		a.cbzX(Arm64.X10, domRetNullLbl);
		a.ldrW(Arm64.X12, Arm64.X14, 3); // offNodeType (+12)
		a.addX(Arm64.X15, Arm64.X10, Arm64.X12);
		a.ldrW(Arm64.X15, Arm64.X15, 0);
		a.cmpWImm(Arm64.X15, 1); // Node.ELEMENT_NODE
		a.bCond(Arm64.COND_NE, domRetNullLbl);
		a.b(domWrapNodeLbl);

		// DOM_EL_STR (5): Element.localName / namespaceURI
		a.bind(domNotParentElLbl);
		a.cmpWImm(Arm64.X11, DOM_EL_STR);
		a.bCond(Arm64.COND_NE, domNotElStrLbl);
		a.tbzX(Arm64.X12, 1, slowLbl); // must be Element
		a.addX(Arm64.X9, Arm64.X9, Arm64.X13);
		a.ldrX(Arm64.X10, Arm64.X9, 0);
		a.b(domStoreRefLbl);

		// DOM_EL_CACHED_STR (6): Element.id / className (when (_icState & 1) == 0)
		a.bind(domNotElStrLbl);
		a.cmpWImm(Arm64.X11, DOM_EL_CACHED_STR);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.tbzX(Arm64.X12, 1, slowLbl); // must be Element
		a.ldrW(Arm64.X15, Arm64.X14, 4); // offElIcState (+16)
		a.addX(Arm64.X15, Arm64.X9, Arm64.X15);
		a.ldrW(Arm64.X15, Arm64.X15, 0);
		a.tbnzX(Arm64.X15, 0, slowLbl); // IC_DIRTY
		a.addX(Arm64.X9, Arm64.X9, Arm64.X13);
		a.ldrX(Arm64.X10, Arm64.X9, 0);
		a.cbnzX(Arm64.X10, domStoreRefLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 12); // "" from sharedMeta
		a.b(domStoreRefLbl);

		a.bind(domRetNullLbl);
		a.movzX(Arm64.X10, 0);
		a.bind(domStoreRefLbl);
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X3);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X3);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(doAbsentLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // Lib.undef()
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X3);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X3);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(foundNextLbl);
		a.addXImm(Arm64.X7, Arm64.X7, 1);
		a.cmpW(Arm64.X7, Arm64.X6);
		a.bCond(Arm64.COND_CC, foundLoopLbl);

		// 6. Slow path: tail-call sj_get_field(f, objSlot, ci, dstSlot, pc)
		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_GET_FIELD);
		a.br(Arm64.X15);

		// 7. Store X10 into dstSlot (X3) and return 0
		a.bind(storeValLbl);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X3);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubGetFieldPrim(X1 = objSlot (-1 for this), X2 = ci, X3 = dstSlot, X4 = pc): a string's method, else the runtime's way.
	static function emitStubGetFieldPrim():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		a.tbnzX(Arm64.X1, 31, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 3, slowLbl); // TF_STR
		a.ldrX(Arm64.X11, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
		a.ldrX(Arm64.X14, Arm64.X26, 5); // Shapes.string
		a.cmpX(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoObj);
		a.ldrX(Arm64.X14, Arm64.X26, 6); // Builtins.StringProto
		a.cmpX(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X13, Arm64.X13, 0);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoEpoch);
		a.cmpW(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoHolder);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoSlot);
		emitReadObjSlot(a, Arm64.X13, Arm64.X14);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X3);
		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_GET_FIELD);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubEq(X0 = f, X1 = kind (4 ===, 5 !==, 6 ==, 7 !=; 0 to 3 the helper's), X2 = sa, X3 = sb, X4 = pc, X5 = sp) -> W0.
	// What is known of two references by their addresses, types, lengths and hashes; sj_cmp for the rest.
	static function emitStubEq():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel(), eqLbl = a.newLabel(), neLbl = a.newLabel(), looseLbl = a.newLabel(), typesLbl = a.newLabel();
		var bNullishLbl = a.newLabel(), notStrLbl = a.newLabel(), numLbl = a.newLabel(), bytesLbl = a.newLabel(), wordLbl = a.newLabel(), lastLbl = a.newLabel();
		a.cmpWImm(Arm64.X1, 4);
		a.bCond(Arm64.COND_CC, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X2);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X3);
		a.orrW(Arm64.X11, Arm64.X9, Arm64.X10);
		a.cbnzW(Arm64.X11, numLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X2);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X3);
		a.cmpX(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_EQ, eqLbl);
		a.ldrX(Arm64.X11, Arm64.X26, 0); // undef
		a.tbnzX(Arm64.X1, 1, looseLbl);
		a.cbzX(Arm64.X9, neLbl);
		a.cbzX(Arm64.X10, neLbl);
		a.cmpX(Arm64.X9, Arm64.X11);
		a.bCond(Arm64.COND_EQ, neLbl);
		a.cmpX(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_EQ, neLbl);
		a.b(typesLbl);

		a.bind(looseLbl);
		a.cbzX(Arm64.X10, bNullishLbl);
		a.cmpX(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_EQ, bNullishLbl);
		a.cbzX(Arm64.X9, neLbl);
		a.cmpX(Arm64.X9, Arm64.X11);
		a.bCond(Arm64.COND_EQ, neLbl);
		a.b(typesLbl);
		a.bind(bNullishLbl);
		a.cbzX(Arm64.X9, eqLbl);
		a.cmpX(Arm64.X9, Arm64.X11);
		a.bCond(Arm64.COND_EQ, eqLbl);
		a.b(neLbl);

		a.bind(typesLbl);
		a.ldurH(Arm64.X11, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
		a.andW(Arm64.X13, Arm64.X11, Arm64.X12);
		a.tbnzX(Arm64.X13, 0, neLbl); // two objects
		a.tbzX(Arm64.X13, 3, notStrLbl); // two strings
		a.ldrW(Arm64.X11, Arm64.X9, 0);
		a.ldrW(Arm64.X12, Arm64.X10, 0);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, neLbl);
		a.ldurW(Arm64.X14, Arm64.X9, -4);
		a.ldurW(Arm64.X12, Arm64.X10, -4);
		a.cbzW(Arm64.X14, bytesLbl);
		a.cbzW(Arm64.X12, bytesLbl);
		a.cmpW(Arm64.X14, Arm64.X12);
		a.bCond(Arm64.COND_NE, neLbl);
		// (as long as each other: their words, the length's and the units' of a byte, what is past the last one shifted out)
		a.bind(bytesLbl);
		a.ldurH(Arm64.X12, Arm64.X9, -8);
		a.cmpWImm(Arm64.X12, Types.T_STRING1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.cmpWImm(Arm64.X12, Types.T_STRING1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addXImm(Arm64.X11, Arm64.X11, 4); // bytes left
		a.movzX(Arm64.X12, 0); // the word
		a.bind(wordLbl);
		a.ldrXIdx(Arm64.X13, Arm64.X9, Arm64.X12);
		a.ldrXIdx(Arm64.X14, Arm64.X10, Arm64.X12);
		a.eorX(Arm64.X13, Arm64.X13, Arm64.X14);
		a.cmpXImm(Arm64.X11, 8);
		a.bCond(Arm64.COND_LS, lastLbl);
		a.cbnzX(Arm64.X13, neLbl);
		a.subXImm(Arm64.X11, Arm64.X11, 8);
		a.addXImm(Arm64.X12, Arm64.X12, 1);
		a.b(wordLbl);
		a.bind(lastLbl);
		a.movzX(Arm64.X12, 8);
		a.subX(Arm64.X12, Arm64.X12, Arm64.X11);
		a.lslXImm(Arm64.X12, Arm64.X12, 3);
		a.lslvX(Arm64.X13, Arm64.X13, Arm64.X12);
		a.cbzX(Arm64.X13, eqLbl);
		a.b(neLbl);

		// (a number and null or undefined, a number and what is not one for ===)
		a.bind(numLbl);
		a.cmpW(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.tbzX(Arm64.X1, 1, neLbl);
		a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X2);
		a.ldrXIdx(Arm64.X12, Arm64.X19, Arm64.X3);
		a.cmpWImm(Arm64.X9, 0);
		a.cselX(Arm64.X11, Arm64.X11, Arm64.X12, Arm64.COND_EQ);
		a.cbzX(Arm64.X11, neLbl);
		a.ldrX(Arm64.X12, Arm64.X26, 0); // undef
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, neLbl);
		a.b(slowLbl);
		a.bind(notStrLbl);
		a.tbnzX(Arm64.X1, 1, slowLbl);
		a.orrW(Arm64.X13, Arm64.X11, Arm64.X12);
		a.tbnzX(Arm64.X13, 0, neLbl);
		a.tbnzX(Arm64.X13, 6, neLbl); // TF_BOXBOOL

		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_CMP);
		a.br(Arm64.X15);
		a.bind(eqLbl);
		a.movzX(Arm64.X9, 1);
		a.bicW(Arm64.X0, Arm64.X9, Arm64.X1);
		a.ret();
		a.bind(neLbl);
		a.movzX(Arm64.X9, 1);
		a.andW(Arm64.X0, Arm64.X1, Arm64.X9);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Emits: a young object's (X9) new property, the value of slot X1 in its slot W14 (inline < 4 OR in-capacity young overflow >= 4) and its shape X13,
	// and `RET`; to slowLbl, nothing written, for an old one (its barriers), or full overflow. Clobbers X10 to X12, X15, D0, D1.
	static function emitAddYoung(a:Arm64, slowLbl:Int):Void {
		var storeLbl = a.newLabel(), ovfCheckLbl = a.newLabel(), ovfStoreLbl = a.newLabel();
		var numLbl = a.newLabel(), notZeroLbl = a.newLabel(), valReadyLbl = a.newLabel(), boxLbl = a.newLabel();
		a.ldrX(Arm64.X15, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X15, Arm64.X15, 0); // ys
		a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X12, Arm64.X12, 0);
		a.subX(Arm64.X12, Arm64.X12, Arm64.X15); // ysz
		a.subX(Arm64.X10, Arm64.X9, Arm64.X15);
		a.cmpX(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl); // obj not young
		a.cmpWImm(Arm64.X14, JsObject.INLINE);
		a.bCond(Arm64.COND_CC, valReadyLbl);
		// Overflow slot (W14 >= 4): verify obj.slots != null, slots.length == W14 - 4 < cap, and slots.data is young!
		a.bind(ovfCheckLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjSlots);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrW(Arm64.X11, Arm64.X10, 0); // slots.length
		a.subXImm(Arm64.X10, Arm64.X14, JsObject.INLINE);
		a.cmpW(Arm64.X11, Arm64.X10);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // slots.data
		a.ldurW(Arm64.X10, Arm64.X10, -4); // cap
		a.cmpW(Arm64.X11, Arm64.X10);
		a.bCond(Arm64.COND_CS, slowLbl); // len >= cap
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // slots.data
		a.subX(Arm64.X10, Arm64.X10, Arm64.X15);
		a.cmpX(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl); // slots.data not young -> slow barrier
		a.bind(valReadyLbl);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X10, numLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X10, storeLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.movImm32(Arm64.X12, tStrRope);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.b(storeLbl);
		// (rt_small_ints: -128 to 1023, -0 not one)
		a.bind(numLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, boxLbl);
		a.cbnzW(Arm64.X11, notZeroLbl);
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.cbnzX(Arm64.X12, boxLbl);
		a.bind(notZeroLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 128);
		a.cmpWImm(Arm64.X12, 1152);
		a.bCond(Arm64.COND_CS, boxLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X12, Arm64.X12, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.b(storeLbl);
		a.bind(boxLbl);
		emitBoxFloat(a, slowLbl);
		a.bind(storeLbl);
		a.cmpWImm(Arm64.X14, JsObject.INLINE);
		a.bCond(Arm64.COND_CS, ovfStoreLbl);
		a.addXImm(Arm64.X12, Arm64.X9, offObjS0);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
		a.strXByte(Arm64.X13, Arm64.X9, offObjShape);
		a.ret();
		a.bind(ovfStoreLbl);
		a.ldrXByte(Arm64.X15, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X15, 1); // slots.data
		a.subXImm(Arm64.X11, Arm64.X14, JsObject.INLINE);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X11);
		a.addWImm(Arm64.X11, Arm64.X11, 1);
		a.strW(Arm64.X11, Arm64.X15, 0); // slots.length = len + 1
		a.strXByte(Arm64.X13, Arm64.X9, offObjShape);
		a.ret();
	}

	// stubDefineField(X0 = f, X1 = objSlot, X2 = ci, X3 = pc), the value after the object: sj_define_field's
	static function emitStubDefineField():Ptr {
		var a = new Arm64(), slowLbl = a.newLabel(), backLbl = a.newLabel();
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 0, slowLbl);
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
		a.ldrWByte(Arm64.X11, Arm64.X9, offObjForm);
		a.orrW(Arm64.X10, Arm64.X10, Arm64.X11);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrX(Arm64.X11, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
		a.addXImm(Arm64.X1, Arm64.X1, 1);
		emitAddYoung(a, backLbl);
		a.bind(backLbl);
		a.subXImm(Arm64.X1, Arm64.X1, 1);
		a.bind(slowLbl);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_DEFINE_FIELD);
		a.br(Arm64.X15);
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubPutField(X0 = objSlot, X1 = valSlot, X2 = ci, X3 = pc)
	// Handles: monomorphic own + polymorphic Found.SET, inline (<4) & overflow (>=4) slots,
	// ref values, small-int numbers (zero-alloc rt_small_ints!), general floats (hx_box_float),
	// and exact inline write-barrier skip + tail-call rt_write_barrier.
	static function emitStubPutField():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkFoundLbl = a.newLabel();
		var foundLoopLbl = a.newLabel();
		var foundNextLbl = a.newLabel();
		var haveSlotLbl = a.newLabel();
		var numValLbl = a.newLabel();
		var boxFloatLbl = a.newLabel();
		var storeNoWbLbl = a.newLabel();
		var storeRefLbl = a.newLabel();
		var ovfNoWbLbl = a.newLabel();
		var ovfRefLbl = a.newLabel();
		var doWbCheckLbl = a.newLabel();
		var doWbLbl = a.newLabel();
		var retLbl = a.newLabel();

		// Check tags[objSlot] == 0
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);

		// X9 = obj = refs[objSlot], check non-null JsObject
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 0, slowLbl);

		// X11 = Site*, X12 = obj.shape
		a.ldrX(Arm64.X11, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);

		// 1. Monomorphic ownShape hit
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
		a.b(haveSlotLbl);

		// 2. Polymorphic site.found loop (Found.SET only)
		a.bind(checkFoundLbl);
		a.ldrXByte(Arm64.X5, Arm64.X11, offSiteFound);
		a.ldrW(Arm64.X6, Arm64.X5, 0);
		a.cbzW(Arm64.X6, slowLbl);
		a.ldrX(Arm64.X5, Arm64.X5, 1);
		a.movzX(Arm64.X7, 0);
		a.bind(foundLoopLbl);
		a.ldrXIdx(Arm64.X13, Arm64.X5, Arm64.X7);
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundShape);
		a.cmpX(Arm64.X14, Arm64.X12);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundKind);
		var notSetLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.SET);
		a.bCond(Arm64.COND_NE, notSetLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		a.b(haveSlotLbl);
		// (an accessor's setter, as Sites.put calls it: a method call of it with obj and the value, in the slots above
		// both, its value dropped)
		a.bind(notSetLbl);
		var notSetterLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.SETTER);
		a.bCond(Arm64.COND_NE, notSetterLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X10, Arm64.X10, 0);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundEpoch);
		a.cmpW(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjProto);
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundProto);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrXByte(Arm64.X10, Arm64.X13, offFoundHolder);
		a.ldrWByte(Arm64.X11, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X10, Arm64.X11);
		a.ldrXByte(Arm64.X10, Arm64.X10, offAccSetter);
		a.cbzX(Arm64.X10, slowLbl);
		// X15 = T, past objSlot and valSlot; T + 3 within Slots.end
		a.cmpX(Arm64.X0, Arm64.X1);
		a.cselX(Arm64.X15, Arm64.X0, Arm64.X1, Arm64.COND_HI);
		a.addXImm(Arm64.X15, Arm64.X15, 1);
		a.addW(Arm64.X11, Arm64.X28, Arm64.X15);
		a.addWImm(Arm64.X11, Arm64.X11, 3);
		a.ldrX(Arm64.X12, Arm64.X24, RT_SLOTS_END);
		a.ldrW(Arm64.X12, Arm64.X12, 0);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addXImm(Arm64.X12, Arm64.X15, 2);
		a.ldrbIdx(Arm64.X11, Arm64.X21, Arm64.X1);
		a.strbIdx(Arm64.X11, Arm64.X21, Arm64.X12);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X12);
		a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X12);
		a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X15);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X15);
		a.addXImm(Arm64.X11, Arm64.X15, 1);
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X11);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X11);
		a.movzX(Arm64.X0, 1);
		a.movX(Arm64.X1, Arm64.X12);
		a.movX(Arm64.X2, Arm64.X3);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_CALL_METHOD);
		a.br(Arm64.X15);
		// (a new property: nothing above the object has changed, nothing is found through it)
		a.bind(notSetterLbl);
		a.cmpWImm(Arm64.X14, Sites.Found.ADD);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X10, Arm64.X10, 0);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundEpoch);
		a.cmpW(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjProto);
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundProto);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		a.ldrXByte(Arm64.X13, Arm64.X13, offFoundNext);
		emitAddYoung(a, slowLbl);
		a.bind(foundNextLbl);
		a.addXImm(Arm64.X7, Arm64.X7, 1);
		a.cmpW(Arm64.X7, Arm64.X6);
		a.bCond(Arm64.COND_CC, foundLoopLbl);
		a.b(slowLbl);

		// 3. Have X9 = obj, W14 = slot. Dispatch on tags[valSlot].
		a.bind(haveSlotLbl);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X10, numValLbl);
		// Ref value
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X10, storeRefLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.movImm32(Arm64.X12, tStrRope);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.b(storeRefLbl);

		// Numeric value: try zero-alloc static rt_small_ints [-128, 1023] (excluding -0.0!)
		a.bind(numValLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, boxFloatLbl);
		var notZeroLbl = a.newLabel();
		a.cbnzW(Arm64.X11, notZeroLbl);
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.cbnzX(Arm64.X12, boxFloatLbl); // -0.0 must box as Float!
		a.bind(notZeroLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 128);
		a.cmpWImm(Arm64.X12, 1152); // 1023 - (-128) + 1
		a.bCond(Arm64.COND_CS, boxFloatLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X12, Arm64.X12, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.addXImm(Arm64.X10, Arm64.X10, 8);

		// Static small int: store with ZERO write barrier!
		a.bind(storeNoWbLbl);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, ovfNoWbLbl);
		a.addXImm(Arm64.X12, Arm64.X9, offObjS0);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
		a.ret();
		a.bind(ovfNoWbLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X12, 1); // slots.data
		a.subXImm(Arm64.X13, Arm64.X14, 4);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X13);
		a.ret();

		// General float: box via hx_box_float(D0), reload obj from shadow stack (GC-safe!)
		a.bind(boxFloatLbl);
		var boxSlowLbl = a.newLabel();
		emitBoxFloat(a, boxSlowLbl);
		a.b(storeRefLbl);
		a.bind(boxSlowLbl);
		a.stpPre(Arm64.X29, Arm64.X30, -32);
		a.stpOff(Arm64.X0, Arm64.X14, 16); // save objSlot and slot (integers only!)
		a.ldrX(Arm64.X15, Arm64.X24, RT_HX_BOX_FLOAT);
		a.blr(Arm64.X15);
		a.movX(Arm64.X10, Arm64.X0);
		a.ldpOff(Arm64.X1, Arm64.X14, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 32);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X1); // reload obj from Slots.refs

		// Store X10 into obj slot W14 with write-barrier check
		a.bind(storeRefLbl);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, ovfRefLbl);
		a.addXImm(Arm64.X15, Arm64.X9, offObjS0);
		a.addXShift(Arm64.X15, Arm64.X15, Arm64.X14, 3);
		a.movX(Arm64.X13, Arm64.X9);
		a.b(doWbCheckLbl);
		a.bind(ovfRefLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X13, Arm64.X13, 1); // slots.data is the GC container
		a.subXImm(Arm64.X12, Arm64.X14, 4);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X12, 3);

		a.bind(doWbCheckLbl);
		a.ldrX(Arm64.X14, Arm64.X15, 0); // prev
		a.strX(Arm64.X10, Arm64.X15, 0);
		a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X11, Arm64.X11, 0);
		a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X12, Arm64.X12, 0);
		a.subX(Arm64.X12, Arm64.X12, Arm64.X11); // ysz
		a.subX(Arm64.X9, Arm64.X10, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CS, retLbl); // val not young (incl. null)
		a.subX(Arm64.X9, Arm64.X13, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl); // container is young
		a.subX(Arm64.X9, Arm64.X14, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl); // prev already young -> slot already remembered!

		a.bind(doWbLbl);
		a.movX(Arm64.X0, Arm64.X13);
		a.movX(Arm64.X1, Arm64.X15);
		a.movX(Arm64.X2, Arm64.X10);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.br(Arm64.X15); // tail call!

		a.bind(retLbl);
		a.ret();

		// Slow path: tail-call sj_put_field(f, objSlot, valSlot, ci, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_PUT_FIELD);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubGetArrayEl(X0 = objSlot, X1 = keySlot, X2 = dstSlot, X3 = pc) -> W0 (0 or -2)
	static function emitStubGetArrayEl():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var itemsLbl = a.newLabel();
		var strKeyLbl = a.newLabel();

		// tags[objSlot] == 0; branch to string-keyed IC when tags[keySlot] == 0
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X9, strKeyLbl);

		// X9 = obj, check non-null JsArray or JsTypedArray
		var typedLbl = a.newLabel();
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 1, typedLbl); // not TF_JSARR -> check TF_TYPED

		// Convert key to non-negative exact int32 in W11 (zero-extended in X11)
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);

		// Check a.nums != null
		var oobLbl = a.newLabel();
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
		a.cbzX(Arm64.X10, itemsLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // nums.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, oobLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // nums.data
		a.ldrDIdx(Arm64.D0, Arm64.X10, Arm64.X11);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// a.nums == null -> a.items
		a.bind(itemsLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
		a.cbzX(Arm64.X10, oobLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // items.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, oobLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // items.data
		a.ldrXIdx(Arm64.X10, Arm64.X10, Arm64.X11); // el
		// Check for hole (tindex == tHole)
		var notNullEl = a.newLabel();
		a.cbnzX(Arm64.X10, notNullEl);
		a.strXIdx(Arm64.XZR, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(notNullEl);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.movImm32(Arm64.X13, tHole);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_EQ, slowLbl);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);

		// Out-of-bounds dense array read -> undefined (when idx >= a.length && clean Array.prototype)
		a.bind(oobLbl);
		a.ldrDByte(Arm64.D1, Arm64.X9, offArrLen);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_LT, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
		a.ldrWByte(Arm64.X12, Arm64.X12, offShapeId);
		a.movImm32(Arm64.X13, arrayShapeId);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjProto);
		a.ldrX(Arm64.X13, Arm64.X26, 9); // Builtins.ArrayProto
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrDByte(Arm64.D1, Arm64.X13, offArrLen);
		a.fcmpZero(Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X12, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X12, Arm64.X12, 0);
		a.ldrX(Arm64.X13, Arm64.X24, RT_RUN_CLEAN_ARRAY_EPOCH);
		a.ldrW(Arm64.X13, Arm64.X13, 0);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// TypedArray fast path (UINT32, INT32, FLOAT64, UINT8)
		var otherLbl = a.newLabel();
		a.bind(typedLbl);
		a.tbzX(Arm64.X10, 7, otherLbl); // TF_TYPED
		// Exact non-negative int32 index in W11
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);
		// Check count > 0 && idx < count
		a.ldrWByte(Arm64.X12, Arm64.X9, offTaCount);
		a.cmpWImm(Arm64.X12, 0);
		a.bCond(Arm64.COND_LE, slowLbl);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		// X13 = ta.buffer.data.b (BytesData*), W14 = bytesLen
		a.ldrXByte(Arm64.X13, Arm64.X9, offTaBuffer);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBufData);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBytesB);
		a.subXImm(Arm64.X14, Arm64.X13, 4);
		a.ldrW(Arm64.X14, Arm64.X14, 0);
		a.ldrWByte(Arm64.X15, Arm64.X9, offTaOffset);
		a.ldrWByte(Arm64.X10, Arm64.X9, offTaKind);
		var taNotU32 = a.newLabel();
		var taNotI32 = a.newLabel();
		var taNotF64 = a.newLabel(), taNotF32 = a.newLabel(), taNotU16 = a.newLabel();
		var taStoreNum = a.newLabel();
		// UINT32 (6)
		a.cmpWImm(Arm64.X10, TypedArrays.UINT32);
		a.bCond(Arm64.COND_NE, taNotU32);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ucvtfW(Arm64.D0, Arm64.X12);
		a.b(taStoreNum);
		// INT32 (5)
		a.bind(taNotU32);
		a.cmpWImm(Arm64.X10, TypedArrays.INT32);
		a.bCond(Arm64.COND_NE, taNotI32);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.scvtfW(Arm64.D0, Arm64.X12);
		a.b(taStoreNum);
		// FLOAT64 (9)
		a.bind(taNotI32);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT64);
		a.bCond(Arm64.COND_NE, taNotF64);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 3);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrDIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.b(taStoreNum);
		// FLOAT32 (8)
		a.bind(taNotF64);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT32);
		a.bCond(Arm64.COND_NE, taNotF32);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrSIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.fcvtDFromS(Arm64.D0, Arm64.D0);
		a.b(taStoreNum);
		// UINT16 (4)
		a.bind(taNotF32);
		a.cmpWImm(Arm64.X10, TypedArrays.UINT16);
		a.bCond(Arm64.COND_NE, taNotU16);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 1);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrhIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ucvtfW(Arm64.D0, Arm64.X12);
		a.b(taStoreNum);
		// UINT8 (1)
		a.bind(taNotU16);
		a.cmpWImm(Arm64.X10, TypedArrays.UINT8);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addX(Arm64.X10, Arm64.X15, Arm64.X12);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrbIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ucvtfW(Arm64.D0, Arm64.X12);
		a.bind(taStoreNum);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// A string of bytes' unit as a string (String.charAt's), an arguments object's element while it has the shape it was
		// made with (sj_get_array_el's)
		var charLbl = a.newLabel();
		a.bind(otherLbl);
		a.ldurH(Arm64.X12, Arm64.X9, -8);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X12, Types.T_STRING1);
		a.bCond(Arm64.COND_EQ, charLbl);
		a.movImm32(Arm64.X13, tJsArguments);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X9, offArgsCount);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offArgsMade);
		a.ldrXByte(Arm64.X13, Arm64.X9, offObjShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		emitReadObjSlot(a, Arm64.X9, Arm64.X11);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);
		a.bind(charLbl);
		if (!flatHeads) a.b(slowLbl);
		a.ldrW(Arm64.X12, Arm64.X9, 0);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		emitAlloc(a, Arm64.X13, Arm64.X14, 16, slowLbl);
		a.movImm32(Arm64.X14, 1 << 16 | Types.T_STRING1);
		a.subXImm(Arm64.X15, Arm64.X13, 8);
		a.strX(Arm64.X14, Arm64.X15, 0);
		a.movzX(Arm64.X14, 1);
		a.strW(Arm64.X14, Arm64.X13, 0);
		a.addX(Arm64.X15, Arm64.X9, Arm64.X11);
		a.ldrb(Arm64.X14, Arm64.X15, 4);
		a.strb(Arm64.X14, Arm64.X13, 4);
		a.strXIdx(Arm64.X13, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// A string key's property: the object's own or one it inherits, as sj_get_array_el finds it (X9 = obj or above it, X10 = key)
		var strLoopLbl = a.newLabel(), strNextLbl = a.newLabel();
		a.bind(strKeyLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 0, slowLbl); // TF_JSOBJ
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
		a.tbzX(Arm64.X11, 3, slowLbl); // TF_STR
		a.bind(strLoopLbl);
		a.ldrWByte(Arm64.X11, Arm64.X9, offObjBits);
		a.tbnzX(Arm64.X11, proxyBit, slowLbl);
		a.ldrWByte(Arm64.X7, Arm64.X9, offObjForm);
		a.cmpWImm(Arm64.X7, Form.INDEXED);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.ldrXByte(Arm64.X15, Arm64.X9, offObjShape);
		emitSlotOf(a, slowLbl);
		a.tbnzX(Arm64.X14, 31, strNextLbl);
		a.ldrXByte(Arm64.X11, Arm64.X15, offShapeAttrs);
		a.ldrX(Arm64.X11, Arm64.X11, 1);
		a.ldrWIdx(Arm64.X11, Arm64.X11, Arm64.X14);
		a.tbnzX(Arm64.X11, 3, slowLbl); // Attr.ACCESSOR
		a.tbnzX(Arm64.X11, 4, slowLbl); // Attr.PRIVATE
		emitReadObjSlot(a, Arm64.X9, Arm64.X14);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);

		// (not its own: an ordinary object's is its prototype's)
		a.bind(strNextLbl);
		a.cbnzW(Arm64.X7, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X15, offShapeLayout);
		a.cbnzX(Arm64.X11, slowLbl);
		a.ldrXByte(Arm64.X9, Arm64.X9, offObjProto);
		a.cbnzX(Arm64.X9, strLoopLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// Slow path: tail-call sj_get_array_el(f, objSlot, keySlot, dstSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.movX(Arm64.X0, Arm64.X23);
		a.movW(Arm64.X5, Arm64.X28);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_GET_ARRAY_EL);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Emits: the object X9's shape = X16, through stubSetRefWB (the shape may be young). Clobbers X0 to X2, X15 to X17.
	static function emitShapeStore(a:Arm64):Void {
		a.movX(Arm64.X0, Arm64.X9);
		a.movImm32(Arm64.X1, offObjShape);
		a.movX(Arm64.X2, Arm64.X16);
		a.stpPre(Arm64.X29, Arm64.X30, -16);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_SET_REF_WB);
		a.blr(Arm64.X15);
		a.ldpPost(Arm64.X29, Arm64.X30, 16);
	}

	// Emits: a push's checks of the array X9 at W11, its list X10: Array.prototype as it was and room in the storage
	// (X13 = it), or to slowLbl. Clobbers X12, X14.
	static function emitPushChecks(a:Arm64, slowLbl:Int):Void {
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjProto);
		a.ldrX(Arm64.X14, Arm64.X26, 9); // ArrayProto
		a.cmpX(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X12, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X12, Arm64.X12, 0);
		a.ldrX(Arm64.X14, Arm64.X24, RT_RUN_CLEAN_ARRAY_EPOCH);
		a.ldrW(Arm64.X14, Arm64.X14, 0);
		a.cmpW(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X10, 1);
		a.ldurW(Arm64.X12, Arm64.X13, -4); // its capacity
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
	}

	// Emits: X10 = the value in slot X2 as an object keeps it (a reference, not a rope; a small integer's box; a number
	// boxed), or to slowLbl. Clobbers X12, X14, D0, D1.
	static function emitPutValue(a:Arm64, slowLbl:Int):Void {
		var numLbl = a.newLabel(), boxLbl = a.newLabel(), notZeroLbl = a.newLabel(), doneLbl = a.newLabel();
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbnzW(Arm64.X12, numLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.cbzX(Arm64.X10, doneLbl);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.movImm32(Arm64.X14, tStrRope);
		a.cmpW(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.b(doneLbl);
		a.bind(numLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.fcvtzsW(Arm64.X12, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, boxLbl);
		a.cbnzW(Arm64.X12, notZeroLbl);
		a.fmovXFromD(Arm64.X14, Arm64.D0);
		a.cbnzX(Arm64.X14, boxLbl);
		a.bind(notZeroLbl);
		a.addWImm(Arm64.X14, Arm64.X12, 128);
		a.cmpWImm(Arm64.X14, 1152);
		a.bCond(Arm64.COND_CS, boxLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X14, Arm64.X14, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X14);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.b(doneLbl);
		a.bind(boxLbl);
		emitBoxFloat(a, slowLbl);
		a.bind(doneLbl);
	}

	// stubPutArrayEl(X0 = objSlot, X1 = keySlot, X2 = valSlot, X3 = pc)
	// Fast path: in-bounds JsArray.nums write (zero GC barrier), JsArray.items write,
	// TypedArray writes, AND string-keyed JsObject existing-slot writes via Shape.lookup*!
	static function emitStubPutArrayEl():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var itemsLbl = a.newLabel();
		var itemsNotHoleLbl = a.newLabel();
		var itemsNumLbl = a.newLabel();
		var strKeyPutLbl = a.newLabel();
		var doWbCheckLbl = a.newLabel();
		var doWbLbl = a.newLabel();
		var retLbl = a.newLabel();
		var numsPushLbl = a.newLabel(), itemsPushLbl = a.newLabel(), absentLbl = a.newLabel();

		// tags[objSlot] == 0; branch to string-keyed IC when tags[keySlot] == 0
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X9, strKeyPutLbl);

		// Check non-null JsArray (or JsTypedArray)
		var typedPutLbl = a.newLabel();
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 1, typedPutLbl);
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
		a.tbnzX(Arm64.X10, 0, slowLbl); // NOT_EXTENSIBLE
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjShape);
		a.ldrWByte(Arm64.X10, Arm64.X10, offShapeId);
		a.movImm32(Arm64.X11, arrayShapeId);
		a.cmpW(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_NE, slowLbl);

		// Exact non-negative int32 index in W11
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);

		// Branch: a.nums != null vs a.items
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
		a.cbzX(Arm64.X10, itemsLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbzW(Arm64.X12, slowLbl); // non-num into nums array -> convert in slow helper
		a.ldrW(Arm64.X12, Arm64.X10, 0);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, numsPushLbl);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // nums.data
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.strDIdx(Arm64.D0, Arm64.X10, Arm64.X11);
		a.ret();

		// (one past the end, the storage with room for it, and Array.prototype as it was: a push)
		a.bind(numsPushLbl);
		emitPushChecks(a, slowLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.strDIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.addWImm(Arm64.X12, Arm64.X11, 1);
		a.strW(Arm64.X12, Arm64.X10, 0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.strDByte(Arm64.D1, Arm64.X9, offArrLen);
		a.ret();

		// a.items fast path
		a.bind(itemsLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // items.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, itemsPushLbl);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X10, 1); // X13 = items.data (GC container)
		a.ldrXIdx(Arm64.X12, Arm64.X13, Arm64.X11); // existing el
		a.cbzX(Arm64.X12, itemsNotHoleLbl);
		a.ldurH(Arm64.X14, Arm64.X12, -8);
		a.movImm32(Arm64.X15, tHole);
		a.cmpW(Arm64.X14, Arm64.X15);
		a.bCond(Arm64.COND_EQ, slowLbl);

		a.bind(itemsNotHoleLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbnzW(Arm64.X12, itemsNumLbl);
		// Ref value into a.items[idx]
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		var arrNotNullVal = a.newLabel();
		a.cbzX(Arm64.X10, arrNotNullVal);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.movImm32(Arm64.X14, tStrRope);
		a.cmpW(Arm64.X12, Arm64.X14);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.bind(arrNotNullVal);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X11, 3);
		a.bind(doWbCheckLbl);
		a.ldrX(Arm64.X14, Arm64.X15, 0); // prev
		a.strX(Arm64.X10, Arm64.X15, 0);
		a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X11, Arm64.X11, 0);
		a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X12, Arm64.X12, 0);
		a.subX(Arm64.X12, Arm64.X12, Arm64.X11); // ysz
		a.subX(Arm64.X9, Arm64.X10, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CS, retLbl); // val not young (incl. null)
		a.subX(Arm64.X9, Arm64.X13, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl); // container is young
		a.subX(Arm64.X9, Arm64.X14, Arm64.X11);
		a.cmpX(Arm64.X9, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl); // prev already young -> slot already remembered!

		a.bind(doWbLbl);
		a.movX(Arm64.X0, Arm64.X13);
		a.movX(Arm64.X1, Arm64.X15);
		a.movX(Arm64.X2, Arm64.X10);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.br(Arm64.X15);

		// Small-int number into a.items[idx] (zero barrier!)
		var elBoxLbl = a.newLabel();
		a.bind(itemsNumLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.fcvtzsW(Arm64.X12, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, elBoxLbl);
		var arrNotZeroLbl = a.newLabel();
		a.cbnzW(Arm64.X12, arrNotZeroLbl);
		a.fmovXFromD(Arm64.X14, Arm64.D0);
		a.cbnzX(Arm64.X14, elBoxLbl);
		a.bind(arrNotZeroLbl);
		a.addWImm(Arm64.X14, Arm64.X12, 128);
		a.cmpWImm(Arm64.X14, 1152);
		a.bCond(Arm64.COND_CS, elBoxLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X14, Arm64.X14, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X14);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.strXIdx(Arm64.X10, Arm64.X13, Arm64.X11);
		a.bind(retLbl);
		a.ret();
		a.bind(elBoxLbl);
		emitBoxFloat(a, slowLbl);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X11, 3);
		a.b(doWbCheckLbl);

		// (a push of items: the value as it is kept first, X10, then the lengths)
		a.bind(itemsPushLbl);
		emitPushChecks(a, slowLbl);
		a.movX(Arm64.X17, Arm64.X10);
		emitPutValue(a, slowLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 1);
		a.strW(Arm64.X12, Arm64.X17, 0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
		a.fmax(Arm64.D1, Arm64.D1, Arm64.D0);
		a.strDByte(Arm64.D1, Arm64.X9, offArrLen);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X11, 3);
		a.b(doWbCheckLbl);

		// TypedArray numeric write fast path (UINT32 / INT32 / FLOAT64)
		a.bind(typedPutLbl);
		a.tbzX(Arm64.X10, 7, slowLbl); // TF_TYPED
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbzW(Arm64.X12, slowLbl); // require numeric val
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X9, offTaCount);
		a.cmpWImm(Arm64.X12, 0);
		a.bCond(Arm64.COND_LE, slowLbl);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offTaBuffer);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBufData);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBytesB);
		a.subXImm(Arm64.X14, Arm64.X13, 4);
		a.ldrW(Arm64.X14, Arm64.X14, 0);
		a.ldrWByte(Arm64.X15, Arm64.X9, offTaOffset);
		a.ldrWByte(Arm64.X10, Arm64.X9, offTaKind);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		var tpF64Lbl = a.newLabel(), tpF32Lbl = a.newLabel();
		var tpIntLbl = a.newLabel();
		a.cmpWImm(Arm64.X10, TypedArrays.UINT32);
		a.bCond(Arm64.COND_EQ, tpIntLbl);
		a.cmpWImm(Arm64.X10, TypedArrays.INT32);
		a.bCond(Arm64.COND_NE, tpF64Lbl);
		a.bind(tpIntLbl);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.fjcvtzs(Arm64.X12, Arm64.D0);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.strWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ret();
		a.bind(tpF64Lbl);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT64);
		a.bCond(Arm64.COND_NE, tpF32Lbl);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 3);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.strDIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.ret();
		a.bind(tpF32Lbl);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT32);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.fcvtSFromD(Arm64.D0, Arm64.D0);
		a.strSIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.ret();

		// String-keyed plain JsObject existing writable slot write via Shape.lookupMeta/lookupKeys!
		var strPutNumLbl = a.newLabel(), strPutOvfRefLbl = a.newLabel(), strPutBoxLbl = a.newLabel();
		var strPutNotZeroLbl = a.newLabel(), strPutOvfNoWbLbl = a.newLabel(), strPutNotNullLbl = a.newLabel();
		a.bind(strKeyPutLbl);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0); // X9 = obj
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 0, slowLbl); // TF_JSOBJ
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjForm);
		a.cbnzW(Arm64.X10, slowLbl); // Form.PLAIN == 0
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
		a.movImm32(Arm64.X11, JsObject.PROXY | JsObject.LOCKED);
		a.andW(Arm64.X10, Arm64.X10, Arm64.X11);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1); // X10 = key
		a.cbzX(Arm64.X10, slowLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
		a.tbzX(Arm64.X11, 3, slowLbl); // TF_STR
		a.ldrXByte(Arm64.X15, Arm64.X9, offObjShape); // X15 = shape
		emitSlotOf(a, slowLbl);
		a.tbnzX(Arm64.X14, 31, absentLbl);
		// Verify writable data property (not READONLY | ACCESSOR | FROZEN | PRIVATE)
		a.ldrXByte(Arm64.X11, Arm64.X15, offShapeAttrs);
		a.ldrX(Arm64.X11, Arm64.X11, 1);
		a.ldrWIdx(Arm64.X11, Arm64.X11, Arm64.X14);
		a.movImm32(Arm64.X12, Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN | Attr.PRIVATE);
		a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
		a.cbnzW(Arm64.X11, slowLbl);
		// Dispatch on tags[valSlot] (X2)
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X2);
		a.cbnzW(Arm64.X10, strPutNumLbl);
		// Ref value -> guard StrRope
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.cbzX(Arm64.X10, strPutNotNullLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.movImm32(Arm64.X12, tStrRope);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.bind(strPutNotNullLbl);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, strPutOvfRefLbl);
		a.addXImm(Arm64.X15, Arm64.X9, offObjS0);
		a.addXShift(Arm64.X15, Arm64.X15, Arm64.X14, 3);
		a.movX(Arm64.X13, Arm64.X9);
		a.b(doWbCheckLbl);
		a.bind(strPutOvfRefLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X13, Arm64.X13, 1);
		a.subXImm(Arm64.X12, Arm64.X14, 4);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X12, 3);
		a.b(doWbCheckLbl);
		// Small-int number into obj slot (zero barrier!)
		a.bind(strPutNumLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, strPutBoxLbl);
		a.cbnzW(Arm64.X11, strPutNotZeroLbl);
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.cbnzX(Arm64.X12, strPutBoxLbl);
		a.bind(strPutNotZeroLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 128);
		a.cmpWImm(Arm64.X12, 1152);
		a.bCond(Arm64.COND_CS, strPutBoxLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X12, Arm64.X12, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, strPutOvfNoWbLbl);
		a.addXImm(Arm64.X12, Arm64.X9, offObjS0);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
		a.ret();
		a.bind(strPutOvfNoWbLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X12, 1);
		a.subXImm(Arm64.X13, Arm64.X14, 4);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X13);
		a.ret();
		// (another number, boxed)
		a.bind(strPutBoxLbl);
		emitBoxFloat(a, slowLbl);
		a.b(strPutNotNullLbl);

		// A new key (X9 the object, X10 the key, X15 its shape): the shape it goes to from the transitions seen (adds), where
		// its prototype has none of it, its value in s0 to s3 or in slots with room
		var protoOkLbl = a.newLabel(), keyLbl = a.newLabel(), ovfAddLbl = a.newLabel();
		a.bind(absentLbl);
		a.ldrWByte(Arm64.X11, Arm64.X9, offObjBits);
		a.movImm32(Arm64.X12, JsObject.NOT_EXTENSIBLE | JsObject.WATCHED);
		a.andW(Arm64.X11, Arm64.X11, Arm64.X12);
		a.cbnzW(Arm64.X11, slowLbl);
		a.ldrb(Arm64.X11, Arm64.X15, offShapeDict);
		a.cbnzW(Arm64.X11, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X15, offShapeLayout);
		a.cbnzX(Arm64.X11, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X9, offObjProto);
		a.cbzX(Arm64.X11, protoOkLbl);
		a.ldrX(Arm64.X12, Arm64.X26, 10); // ObjectProto
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X11, offObjProto);
		a.cbnzX(Arm64.X12, slowLbl);
		a.movX(Arm64.X17, Arm64.X15);
		a.ldrXByte(Arm64.X15, Arm64.X11, offObjShape);
		emitSlotOf(a, slowLbl);
		a.tbzX(Arm64.X14, 31, slowLbl);
		a.movX(Arm64.X15, Arm64.X17);
		a.bind(protoOkLbl);
		// (adds: [shape, key, the shape after] by the key's hash and the shape's id, Shape.slotOf's way)
		a.ldurW(Arm64.X11, Arm64.X10, -4);
		a.cbzW(Arm64.X11, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X15, offShapeId);
		a.lslXImm(Arm64.X13, Arm64.X12, 5);
		a.subX(Arm64.X13, Arm64.X13, Arm64.X12);
		a.eorW(Arm64.X13, Arm64.X11, Arm64.X13);
		a.lsrWImm(Arm64.X14, Arm64.X11, 13);
		a.eorW(Arm64.X13, Arm64.X13, Arm64.X14);
		a.movImm32(Arm64.X14, ADDS - 1);
		a.andW(Arm64.X13, Arm64.X13, Arm64.X14);
		a.ldrX(Arm64.X16, Arm64.X26, SH_ADDS);
		a.addXShift(Arm64.X16, Arm64.X16, Arm64.X13, 5);
		a.ldrX(Arm64.X11, Arm64.X16, 0);
		a.cmpX(Arm64.X11, Arm64.X15);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X11, Arm64.X16, 1);
		a.cmpX(Arm64.X11, Arm64.X10);
		a.bCond(Arm64.COND_EQ, keyLbl);
		a.cbzX(Arm64.X11, slowLbl);
		emitSameStr(a, Arm64.X11, keyLbl, slowLbl, slowLbl);
		a.bind(keyLbl);
		a.ldrX(Arm64.X16, Arm64.X16, 2);
		a.ldrXByte(Arm64.X11, Arm64.X15, offShapeKeys);
		a.ldrW(Arm64.X11, Arm64.X11, 0); // the new key's slot
		emitPutValue(a, slowLbl);
		a.cmpWImm(Arm64.X11, 4);
		a.bCond(Arm64.COND_CS, ovfAddLbl);
		emitShapeStore(a);
		a.addXImm(Arm64.X15, Arm64.X9, offObjS0);
		a.addXShift(Arm64.X15, Arm64.X15, Arm64.X11, 3);
		a.movX(Arm64.X13, Arm64.X9);
		a.b(doWbCheckLbl);
		a.bind(ovfAddLbl);
		a.ldrXByte(Arm64.X17, Arm64.X9, offObjSlots);
		a.cbzX(Arm64.X17, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X17, 0);
		a.subXImm(Arm64.X11, Arm64.X11, 4);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X17, 1);
		a.ldurW(Arm64.X12, Arm64.X13, -4);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 1);
		a.strW(Arm64.X12, Arm64.X17, 0);
		emitShapeStore(a);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X11, 3);
		a.b(doWbCheckLbl);

		// Slow path: tail-call sj_put_array_el(f, objSlot, keySlot, valSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.movX(Arm64.X0, Arm64.X23);
		a.movW(Arm64.X5, Arm64.X28);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_PUT_ARRAY_EL);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubGetVar(X0 = op, X1 = ci, X2 = dstSlot, X3 = pc)
	// Fast path for Op.get_var / Op.get_var_undef: GlobalCache hit on lex Ref or globalObject slot.
	static function emitStubGetVar():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkGlobLbl = a.newLabel();
		var lexRefLbl = a.newLabel();

		// X9 = b.consts[ci] (GlobalCache*)
		a.ldrX(Arm64.X9, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X9, Arm64.X9, Arm64.X1);

		// Check gc.epoch == Run.lexEpoch
		a.ldrWByte(Arm64.X10, Arm64.X9, offGcEpoch);
		a.ldrX(Arm64.X11, Arm64.X24, RT_RUN_LEX_EPOCH);
		a.ldrW(Arm64.X11, Arm64.X11, 0);
		a.cmpW(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_NE, slowLbl);

		// Check gc.lex != null
		a.ldrXByte(Arm64.X10, Arm64.X9, offGcLex);
		a.cbzX(Arm64.X10, checkGlobLbl);
		a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
		a.cbzW(Arm64.X11, lexRefLbl);
		a.ldrDByte(Arm64.D0, Arm64.X10, offRefN);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.strbIdx(Arm64.X11, Arm64.X21, Arm64.X2);
		a.ret();
		a.bind(lexRefLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
		a.ldrX(Arm64.X12, Arm64.X26, 1); // UNINIT
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.ret();

		// Global object property cache hit: g.shape == gc.shape && shape.version == gc.version
		a.bind(checkGlobLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 2); // globalObject
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offObjShape);
		a.ldrXByte(Arm64.X12, Arm64.X9, offGcShape);
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X11, offShapeVersion);
		a.ldrWByte(Arm64.X13, Arm64.X9, offGcVersion);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X14, Arm64.X9, offGcSlot);
		emitReadObjSlot(a, Arm64.X10, Arm64.X14);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);

		// Slow path: tail-call sj_var_op(f, op, ci, dstSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		emitFrame(a);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_VAR_OP);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubMirStep(W1..W4 = mir_slots_step's): a MirJit body's op with no stub of its own, through Haxe with its
	// Frame, made as a helper's (the body leaves X19..X28 as SlotsJit's)
	static function emitStubMirStep():Ptr {
		var a = new Arm64();
		a.stpPre(Arm64.X29, Arm64.X30, -16);
		a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_FRAME);
		a.blr(Arm64.X15);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_MIR_STEP);
		a.blr(Arm64.X15);
		a.ldpPost(Arm64.X29, Arm64.X30, 16);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Direct native ARM64 JIT-to-JIT call stub!
	// stubCall / stubCallMethod(X0 = argc, X1 = argStartSlot, X2 = pc).
	// Executes another SlotsJit-compiled function directly in-place on Slots with ZERO Haxe roundtrip!
	// Emits: Run.runFast's that only compute (W11 its number, not IS_ARRAY), W0 arguments from X1 on, the value put at X17.
	static function emitPure(a:Arm64, slowLbl:Int, boolLbl:Int, falseLbl:Int):Void {
		var oneLbl = a.newLabel(), isLbl = a.newLabel(), refsLbl = a.newLabel(), numLbl = a.newLabel(), trueLbl = a.newLabel();
		inline function on(id:Int, go:Void->Void):Void {
			var next = a.newLabel();
			a.cmpWImm(Arm64.X11, id);
			a.bCond(Arm64.COND_NE, next);
			go();
			a.bind(next);
		}
		a.cmpWImm(Arm64.X11, Run.SQRT);
		a.bCond(Arm64.COND_CS, oneLbl);
		a.cmpWImm(Arm64.X0, 2);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addXImm(Arm64.X9, Arm64.X1, 1);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X1);
		a.ldrbIdx(Arm64.X13, Arm64.X21, Arm64.X9);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.ldrDIdx(Arm64.D1, Arm64.X20, Arm64.X9);
		a.cmpWImm(Arm64.X11, Run.IS);
		a.bCond(Arm64.COND_EQ, isLbl);
		a.andW(Arm64.X12, Arm64.X12, Arm64.X13);
		a.cbzW(Arm64.X12, slowLbl);
		on(Run.MAX, () -> {
			a.fmax(Arm64.D0, Arm64.D0, Arm64.D1);
			a.b(numLbl);
		});
		on(Run.MIN, () -> {
			a.fmin(Arm64.D0, Arm64.D0, Arm64.D1);
			a.b(numLbl);
		});
		a.b(slowLbl);

		// Object.is
		a.bind(isLbl);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, falseLbl);
		a.cbzW(Arm64.X12, refsLbl);
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.fmovXFromD(Arm64.X13, Arm64.D1);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_EQ, trueLbl);
		a.fcmp(Arm64.D0, Arm64.D0);
		a.bCond(Arm64.COND_EQ, falseLbl);
		a.fcmp(Arm64.D1, Arm64.D1);
		a.bCond(Arm64.COND_EQ, falseLbl);
		a.bind(trueLbl);
		a.movzX(Arm64.X13, 1);
		a.b(boolLbl);
		a.bind(refsLbl);
		a.ldrXIdx(Arm64.X12, Arm64.X19, Arm64.X1);
		a.ldrXIdx(Arm64.X13, Arm64.X19, Arm64.X9);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_EQ, trueLbl);
		a.cbzX(Arm64.X12, falseLbl);
		a.cbzX(Arm64.X13, falseLbl);
		a.ldurH(Arm64.X12, Arm64.X12, -8);
		a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
		a.ldurH(Arm64.X13, Arm64.X13, -8);
		a.ldrbIdx(Arm64.X13, Arm64.X25, Arm64.X13);
		a.orrW(Arm64.X12, Arm64.X12, Arm64.X13);
		a.tbnzX(Arm64.X12, 0, falseLbl); // TF_JSOBJ
		a.tbnzX(Arm64.X12, 6, falseLbl); // TF_BOXBOOL
		a.b(slowLbl);

		a.bind(oneLbl);
		a.cmpWImm(Arm64.X0, 1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X12, slowLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		on(Run.IS_NAN, () -> {
			a.fcmp(Arm64.D0, Arm64.D0);
			a.csetW(Arm64.X13, Arm64.COND_NE);
			a.b(boolLbl);
		});
		on(Run.IS_FINITE, () -> {
			a.fsub(Arm64.D1, Arm64.D0, Arm64.D0);
			a.fcmpZero(Arm64.D1);
			a.csetW(Arm64.X13, Arm64.COND_EQ);
			a.b(boolLbl);
		});
		on(Run.SQRT, () -> {
			a.fsqrt(Arm64.D0, Arm64.D0);
			a.b(numLbl);
		});
		on(Run.ABS, () -> {
			a.fabs(Arm64.D0, Arm64.D0);
			a.b(numLbl);
		});
		on(Run.FLOOR, () -> {
			a.frintm(Arm64.D0, Arm64.D0);
			a.b(numLbl);
		});
		on(Run.CEIL, () -> {
			a.frintp(Arm64.D0, Arm64.D0);
			a.b(numLbl);
		});
		a.cmpWImm(Arm64.X11, Run.ROUND);
		a.bCond(Arm64.COND_NE, slowLbl);
		// (a negative one's may be -0: Numbers.round)
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.tbnzX(Arm64.X12, 63, slowLbl);
		a.frinta(Arm64.D0, Arm64.D0);
		a.bind(numLbl);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
		a.ret();
	}

	// isCtor: `new fn(args)`, [fn, newTarget, args] (a plain function as its own newTarget, `this` a new object of
	// its prototype, what it returns where that is an object)
	// (the byte offsets of stubCall's and stubCallMethod's entries for a MirJit body's call to a body it knows)
	static final bodyCallAt = [0, 0];

	static function emitStubCall(isMethod:Bool, isCtor = false):Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var haveSelfLbl = a.newLabel();

		// X17 = dstSlot (origArgStart - (isMethod ? 2 : 1)); preserved across fast checks and saved at [SP,#56]
		a.subXImm(Arm64.X17, Arm64.X1, isMethod ? 2 : 1);

		// 1. Check fn = refs[argStartSlot - 1] is a non-proxy JsFunction
		a.subXImm(Arm64.X9, Arm64.X1, 1);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X9); // X10 = jfn
		a.cbzX(Arm64.X10, slowLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
		a.tbzX(Arm64.X11, 2, slowLbl); // TF_JSFN
		a.ldrWByte(Arm64.X11, Arm64.X10, offObjBits);
		a.tbnzX(Arm64.X11, proxyBit, slowLbl);
		if (isCtor) {
			// (call_constructor's slots are fn, newTarget, the arguments: X10 so far newTarget, X16 fn, both checked
			// to be non-proxy functions, then swapped)
			a.subXImm(Arm64.X9, Arm64.X1, 2);
			a.ldrbIdx(Arm64.X11, Arm64.X21, Arm64.X9);
			a.cbnzW(Arm64.X11, slowLbl);
			a.ldrXIdx(Arm64.X16, Arm64.X19, Arm64.X9);
			var sameLbl = a.newLabel();
			a.cmpX(Arm64.X16, Arm64.X10);
			a.bCond(Arm64.COND_EQ, sameLbl);
			a.cbzX(Arm64.X16, slowLbl);
			a.ldurH(Arm64.X11, Arm64.X16, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
			a.tbzX(Arm64.X11, 2, slowLbl); // TF_JSFN
			a.ldrWByte(Arm64.X11, Arm64.X16, offObjBits);
			a.tbnzX(Arm64.X11, proxyBit, slowLbl);
			a.movX(Arm64.X9, Arm64.X10);
			a.movX(Arm64.X10, Arm64.X16);
			a.movX(Arm64.X16, Arm64.X9);
			a.bind(sameLbl);
			// (a plain function, a derived class, or a class without a parent whose instances are plain objects)
			var plainLbl = a.newLabel();
			a.ldrWByte(Arm64.X11, Arm64.X10, offFnKind);
			a.cbzW(Arm64.X11, plainLbl);
			a.cmpWImm(Arm64.X11, JsFunction.DERIVED);
			a.bCond(Arm64.COND_EQ, plainLbl);
			a.cmpWImm(Arm64.X11, JsFunction.BASE);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrXByte(Arm64.X11, Arm64.X10, offFnAlloc);
			a.cbnzX(Arm64.X11, slowLbl);
			a.ldrXByte(Arm64.X11, Arm64.X10, offFnParent);
			a.cbnzX(Arm64.X11, slowLbl);
			a.bind(plainLbl);
		}

		// 2. X11 = cc = jfn.code (non-null -> interpreted), same realm as caller (works in main realm AND iframes!)
		var nativeLbl = a.newLabel();
		a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode);
		a.cbzX(Arm64.X11, isCtor ? slowLbl : nativeLbl);
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureRealm);
		a.ldrX(Arm64.X13, Arm64.X26, 4); // currentRealm from sharedMeta
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);

		// 3. X12 = cb = cc.code, check cb.jitState == 5, X14 = comp.info (off-heap!)
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode);
		a.ldrXByte(Arm64.X14, Arm64.X12, offCodeJitInfo); // X14 = off-heap info, nil where not jitState 5
		a.cbzX(Arm64.X14, slowLbl);
		a.ldrW(Arm64.X15, Arm64.X14, 7); // flags at +28
		if (!isCtor) a.tbnzX(Arm64.X15, 2, slowLbl);  // isClassConstructor != 0 -> slow (must throw without new)
		a.tbnzX(Arm64.X15, 3, slowLbl);  // hasMir != 0 -> dispatch via runAt -> MirJit.run
		if (isCtor) {
			// (where newTarget is not fn, the meta entry has no room for it but a derived class's, whose `this`
			// is a local: elsewhere the callee must not read it)
			var ntOkLbl = a.newLabel();
			a.cmpX(Arm64.X16, Arm64.X10);
			a.bCond(Arm64.COND_EQ, ntOkLbl);
			a.ldrWByte(Arm64.X9, Arm64.X10, offFnKind);
			a.cmpWImm(Arm64.X9, JsFunction.DERIVED);
			a.bCond(Arm64.COND_EQ, ntOkLbl);
			a.tbnzX(Arm64.X15, 5, slowLbl);
			a.bind(ntOkLbl);
		}

		// 3b. Feedback-baked specialization countdown (before haveSelfLbl so fn.call/apply never bail with mutated X0/X1)
		var budgetOkLbl = a.newLabel();
		a.ldrW(Arm64.X6, Arm64.X14, 8); // budget at +32
		a.cbzW(Arm64.X6, budgetOkLbl);
		a.subsWImm(Arm64.X6, Arm64.X6, CALL_UNITS);
		a.strW(Arm64.X6, Arm64.X14, 8);
		a.bCond(Arm64.COND_LE, slowLbl);
		a.bind(budgetOkLbl);

		// 4. Compute cself in X4
		if (isCtor) {
			// (a derived class's `this` is its super call's: its meta entry's self is newTarget instead)
			var allocLbl = a.newLabel();
			a.ldrWByte(Arm64.X9, Arm64.X10, offFnKind);
			a.cmpWImm(Arm64.X9, JsFunction.DERIVED);
			a.bCond(Arm64.COND_NE, allocLbl);
			a.movX(Arm64.X4, Arm64.X16);
			a.b(haveSelfLbl);
			a.bind(allocLbl);
			// (its prototype: newTarget's s0 where its shape has `prototype` first, a data property; an object,
			// else the slow path)
			a.ldrXByte(Arm64.X13, Arm64.X16, offObjShape);
			a.ldrWByte(Arm64.X9, Arm64.X13, offShapeCtorProto);
			a.cbzW(Arm64.X9, slowLbl);
			a.ldrXByte(Arm64.X13, Arm64.X16, offObjS0);
			a.cbzX(Arm64.X13, slowLbl);
			a.ldurH(Arm64.X9, Arm64.X13, -8);
			a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X9);
			a.tbzX(Arm64.X9, 0, slowLbl); // TF_JSOBJ
			emitAlloc(a, Arm64.X4, Arm64.X9, 72, slowLbl);
			a.ldrX(Arm64.X9, Arm64.X24, RT_HEAD_OBJECT);
			a.subXImm(Arm64.X6, Arm64.X4, 8);
			a.strX(Arm64.X9, Arm64.X6, 0);
			a.strXByte(Arm64.X13, Arm64.X4, offObjProto);
			a.ldrX(Arm64.X9, Arm64.X26, 11); // Shapes.object
			a.strXByte(Arm64.X9, Arm64.X4, offObjShape);
		} else if (!isMethod) {
			var useUndefLbl = a.newLabel();
			a.tbnzX(Arm64.X15, 1, useUndefLbl); // strict || isArrow -> undef
			a.ldrX(Arm64.X4, Arm64.X26, 2);     // globalObject
			a.cbzX(Arm64.X4, slowLbl);
			a.b(haveSelfLbl);
			a.bind(useUndefLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 0);     // undef
		} else {
			var useGlobalLbl = a.newLabel();
			a.subXImm(Arm64.X6, Arm64.X1, 2);   // selfSlot = argStartSlot - 2
			a.ldrbIdx(Arm64.X7, Arm64.X21, Arm64.X6);
			a.cbnzW(Arm64.X7, slowLbl);         // numeric `this` -> slow
			a.ldrXIdx(Arm64.X4, Arm64.X19, Arm64.X6);
			a.tbnzX(Arm64.X15, 1, haveSelfLbl); // strict || isArrow -> pass ref as-is
			a.cbzX(Arm64.X4, useGlobalLbl);     // null -> global
			a.ldrX(Arm64.X7, Arm64.X26, 0);     // undef
			a.cmpX(Arm64.X4, Arm64.X7);
			a.bCond(Arm64.COND_EQ, useGlobalLbl);
			a.ldurH(Arm64.X7, Arm64.X4, -8);
			a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
			a.tbzX(Arm64.X7, 0, slowLbl);       // primitive ref (String/Bool/etc.) -> slow Lib.toObject
			a.b(haveSelfLbl);
			a.bind(useGlobalLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 2);     // globalObject
			a.cbzX(Arm64.X4, slowLbl);
		}
		a.bind(haveSelfLbl);

		// 4b. Direct ARM64 SlotsJit -> MirJit leaf fast entry (HAS_MIR_LEAF, bit 4):
		//     Zero Frame, zero Run.depth/top, zero Haxe bridge (~4 ns/call).
		//     Atomic bailout (status < 0) restores regs and falls through to SlotsJit fast path.
		var notMirLeafLbl = a.newLabel();
		if (isCtor) a.b(notMirLeafLbl);
		a.tbzX(Arm64.X15, 4, notMirLeafLbl);
		a.ldrW(Arm64.X9, Arm64.X14, 4);      // argCount at +16
		a.cmpW(Arm64.X0, Arm64.X9);          // exact argc == argCount
		a.bCond(Arm64.COND_NE, notMirLeafLbl);
		a.ldrX(Arm64.X16, Arm64.X24, RT_MIR_LEAF_CTX);
		a.cbzX(Arm64.X16, notMirLeafLbl);
		a.ldrX(Arm64.X9, Arm64.X14, 5);      // mirEntry at +40
		a.cbzX(Arm64.X9, notMirLeafLbl);
		// Ensure base (X28) + argStartSlot + frameSize <= Slots.end
		a.addW(Arm64.X7, Arm64.X28, Arm64.X1);
		a.ldrW(Arm64.X3, Arm64.X14, 6);      // frameSize at +24
		a.addW(Arm64.X3, Arm64.X7, Arm64.X3);
		a.ldrX(Arm64.X6, Arm64.X24, RT_SLOTS_END);
		a.ldrW(Arm64.X6, Arm64.X6, 0);
		a.cmpW(Arm64.X3, Arm64.X6);
		a.bCond(Arm64.COND_HI, notMirLeafLbl);

		if (JitStats.on) emitCount(a, 1, Arm64.X6, Arm64.X7);

		// Populate per-call leaf ctx fields: CTX_SELF(+0), CTX_CC_REFS(+48), CTX_CONSTS(+136)
		a.strX(Arm64.X4, Arm64.X16, 0);
		a.ldrXByte(Arm64.X13, Arm64.X11, offClosureRefs);
		a.strX(Arm64.X13, Arm64.X16, 6);
		a.ldrXByte(Arm64.X13, Arm64.X12, offCodeConsts);
		a.strX(Arm64.X13, Arm64.X16, 17);
		// (CTX_OBJECT_PROTO, CTX_SHAPE_OBJECT: what a leaf's object literal starts from, as stubObject's)
		a.ldrX(Arm64.X13, Arm64.X26, 10);
		a.strX(Arm64.X13, Arm64.X16, 25);
		a.ldrX(Arm64.X13, Arm64.X26, 11);
		a.strX(Arm64.X13, Arm64.X16, 26);

		// Save caller state (96 bytes, 16-byte aligned; restored only on rare bailout)
		a.stpPre(Arm64.X29, Arm64.X30, -96);
		a.stpOff(Arm64.X0, Arm64.X1, 16);
		a.stpOff(Arm64.X2, Arm64.X17, 32);
		a.stpOff(Arm64.X4, Arm64.X10, 48);
		a.stpOff(Arm64.X11, Arm64.X12, 64);
		a.stpOff(Arm64.X14, Arm64.X15, 80);

		// Call MirCompiled.entry(refs+argStart*8, nums+argStart*8, tags+argStart, mirNumConsts, mirLeafCtx, 0)
		a.addXShift(Arm64.X0, Arm64.X19, Arm64.X1, 3);
		a.addX(Arm64.X2, Arm64.X21, Arm64.X1);
		a.addXShift(Arm64.X1, Arm64.X20, Arm64.X1, 3);
		a.ldrX(Arm64.X3, Arm64.X14, 6);      // mirNumConsts at +48
		a.movX(Arm64.X4, Arm64.X16);
		a.movzX(Arm64.X5, 0);
		a.blr(Arm64.X9);

		var mirBailLbl = a.newLabel();
		var mirNotNumLbl = a.newLabel();
		var mirNotUndefLbl = a.newLabel();
		var mirNotNullLbl = a.newLabel();
		a.tbnzX(Arm64.X0, 63, mirBailLbl);   // status < 0 -> atomic bailout
		a.ldrX(Arm64.X17, Arm64.SP, 5);      // [SP, #40] = dstSlot
		a.cbnzX(Arm64.X0, mirNotNumLbl);
		// status == 0: numeric return at nums[argStartSlot]
		a.ldrX(Arm64.X1, Arm64.SP, 3);       // [SP, #24] = argStartSlot
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(mirNotNumLbl);
		a.cmpXImm(Arm64.X0, 1);
		a.bCond(Arm64.COND_NE, mirNotUndefLbl);
		a.ldrX(Arm64.X9, Arm64.X26, 0);      // undef
		a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X17);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X17);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(mirNotUndefLbl);
		a.cmpXImm(Arm64.X0, 2);
		a.bCond(Arm64.COND_NE, mirNotNullLbl);
		a.strXIdx(Arm64.XZR, Arm64.X19, Arm64.X17);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X17);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(mirNotNullLbl);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		emitStoreDynAndRet(a, Arm64.X0, Arm64.X17);

		a.bind(mirBailLbl);
		a.movX(Arm64.X9, Arm64.X0);
		a.ldpOff(Arm64.X14, Arm64.X15, 80);
		a.ldpOff(Arm64.X11, Arm64.X12, 64);
		a.ldpOff(Arm64.X4, Arm64.X10, 48);
		a.ldpOff(Arm64.X2, Arm64.X17, 32);
		a.ldpOff(Arm64.X0, Arm64.X1, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		a.strX(Arm64.X9, Arm64.X24, RT_LEAF_BAIL_ST);
		a.strX(Arm64.X14, Arm64.X24, RT_LEAF_BAIL_INFO);
		// (a full young space, MirJit.YOUNG_FULL: no speculation failed, not counted)
		a.movnX(Arm64.X13, 0x0100, 2);
		a.movkX(Arm64.X13, 0xC000, 1);
		a.movkX(Arm64.X13, 0, 0);
		a.cmpX(Arm64.X9, Arm64.X13);
		a.bCond(Arm64.COND_EQ, notMirLeafLbl);
		// Bails never reach MirJit.run here, so count them and drop the leaf after 8
		a.ldrX(Arm64.X9, Arm64.X24, RT_MIR_LEAF_BAILS);
		a.addXImm(Arm64.X9, Arm64.X9, 1);
		a.strX(Arm64.X9, Arm64.X24, RT_MIR_LEAF_BAILS);
		a.ldrW(Arm64.X9, Arm64.X14, 9);      // leaf bails at +36
		a.addWImm(Arm64.X9, Arm64.X9, 1);
		a.strW(Arm64.X9, Arm64.X14, 9);
		a.cmpWImm(Arm64.X9, 8);
		a.bCond(Arm64.COND_CC, notMirLeafLbl);
		a.ldrW(Arm64.X13, Arm64.X14, 7);
		a.movzX(Arm64.X9, 16);
		a.bicW(Arm64.X13, Arm64.X13, Arm64.X9);
		a.strW(Arm64.X13, Arm64.X14, 7);
		// (counted down again: maybeSpecialize compiles it anew from what the bails' calls taught its caches)
		a.movzX(Arm64.X9, 64 * CALL_UNITS);
		a.strW(Arm64.X9, Arm64.X14, 8);
		a.bind(notMirLeafLbl);

		// 5. Check meta slab room (X5 = X23 + META < X26: the slab is no deeper than Run.frames pools frames for)
		a.addXImm(Arm64.X5, Arm64.X23, META);
		a.cmpX(Arm64.X5, Arm64.X26);
		a.bCond(Arm64.COND_CS, slowLbl);

		// 6. Check Slots.end room: newTop = base (X28) + argStartSlot + frameSize <= Slots.end
		a.addW(Arm64.X7, Arm64.X28, Arm64.X1); // W7 = cbase
		a.ldrW(Arm64.X3, Arm64.X14, 6);        // frameSize at +24
		a.addW(Arm64.X3, Arm64.X7, Arm64.X3);  // W3 = newTop
		a.ldrX(Arm64.X9, Arm64.X24, RT_SLOTS_END);
		a.ldrW(Arm64.X9, Arm64.X9, 0);
		a.cmpW(Arm64.X3, Arm64.X9);
		a.bCond(Arm64.COND_HI, slowLbl);

		if (JitStats.on) emitCount(a, 0, Arm64.X9, Arm64.X13);

		// ---- Point of no return: the callee's meta entry, no Frame (sj_frame makes it, and its callers', for a helper) ----
		a.strX(Arm64.XZR, Arm64.X5, 0);
		a.ldrXByte(Arm64.X13, Arm64.X12, offCodeConsts);
		a.strX(Arm64.X13, Arm64.X5, 1); // cb.consts
		a.ldrXByte(Arm64.X13, Arm64.X11, offClosureRefs);
		a.strX(Arm64.X13, Arm64.X5, 2); // cc.refs
		a.strX(Arm64.X4, Arm64.X5, 3);  // cself
		a.strX(Arm64.X10, Arm64.X5, 4); // fn
		a.orrXShift(Arm64.X13, Arm64.X1, Arm64.X17, 10);
		a.orrXShift(Arm64.X13, Arm64.X13, Arm64.X2, 20);
		// (bit 32: a construction, its new.target the function)
		if (isCtor) {
			a.movzX(Arm64.X9, 1, 2);
			a.orrXShift(Arm64.X13, Arm64.X13, Arm64.X9, 0);
		}
		a.strX(Arm64.X13, Arm64.X5, 5); // at: argStartSlot | dstSlot << 10 | pc << 20

		// Save caller registers on the ARM64 stack (ZERO GC pointers!)
		a.stpPre(Arm64.X29, Arm64.X30, -80);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X28, 48);
		a.strX(Arm64.X17, Arm64.SP, 8); // [SP,#64] = dstSlot

		// Shift X19..X23, X28 to callee's view (X1 = argStartSlot)
		a.addXShift(Arm64.X19, Arm64.X19, Arm64.X1, 3);
		a.addXShift(Arm64.X20, Arm64.X20, Arm64.X1, 3);
		a.addX(Arm64.X21, Arm64.X21, Arm64.X1);
		a.ldrX(Arm64.X22, Arm64.X14, 1); // info.numConsts
		a.movX(Arm64.X23, Arm64.X5);     // calleeMeta
		a.movW(Arm64.X28, Arm64.X7);     // cbase

		// (a function that keeps its arguments, `arguments` or a rest parameter: its Frame made now, with them, while
		// those past its parameters are not yet its locals)
		var keepsLbl = a.newLabel();
		a.ldrW(Arm64.X15, Arm64.X14, 7);
		a.tbzX(Arm64.X15, 0, keepsLbl);
		a.stpPre(Arm64.X0, Arm64.X14, -16);
		a.movX(Arm64.X1, Arm64.X0);
		a.movX(Arm64.X0, Arm64.X23);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_ENTER_ARGS);
		a.blr(Arm64.X15);
		a.ldpPost(Arm64.X0, Arm64.X14, 16);
		a.bind(keepsLbl);

		// Initialize missing locals [min(argc, argCount) .. localCount) to undef
		// (W0 = argc, W15 = localCount)
		a.ldrW(Arm64.X15, Arm64.X14, 5); // localCount at +20
		a.ldrW(Arm64.X13, Arm64.X14, 4); // argCount at +16
		var haveGivenLbl = a.newLabel();
		a.cmpW(Arm64.X0, Arm64.X13);
		a.bCond(Arm64.COND_GE, haveGivenLbl);
		a.movW(Arm64.X13, Arm64.X0);
		a.bind(haveGivenLbl);
		var doneInitLbl = a.newLabel();
		a.cmpW(Arm64.X13, Arm64.X15);
		a.bCond(Arm64.COND_CS, doneInitLbl);
		a.ldrX(Arm64.X7, Arm64.X26, 0); // undef
		var initLoopLbl = a.newLabel();
		a.bind(initLoopLbl);
		a.strXIdx(Arm64.X7, Arm64.X19, Arm64.X13);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X13);
		a.addXImm(Arm64.X13, Arm64.X13, 1);
		a.cmpW(Arm64.X13, Arm64.X15);
		a.bCond(Arm64.COND_CC, initLoopLbl);
		a.bind(doneInitLbl);

		// (a MirJit body, bit 6: a C function on the slots set up here that leaves X19..X28 as they are, its calls
		// the stubs' as the slots code's; its status made a slots function's; a bail to mir_slots_bail, which runs the
		// rest or asks for the slots code from the start)
		var plainLbl = a.newLabel(), enteredLbl = a.newLabel();
		a.ldrW(Arm64.X15, Arm64.X14, 7);
		a.tbzX(Arm64.X15, 6, plainLbl);
		{
			var bailLbl = a.newLabel(), notNumLbl = a.newLabel(), refLbl = a.newLabel(), f64Lbl = a.newLabel(), i32Lbl = a.newLabel();
			a.stpPre(Arm64.X14, Arm64.X15, -16);
			a.movX(Arm64.X0, Arm64.X19);
			a.movX(Arm64.X1, Arm64.X20);
			a.movX(Arm64.X2, Arm64.X21);
			a.ldrX(Arm64.X3, Arm64.X14, 6);      // mirNumConsts at +48
			a.ldrX(Arm64.X4, Arm64.X24, RT_MIR_BODY_CTX);
			a.movX(Arm64.X5, Arm64.X23);
			a.movX(Arm64.X6, Arm64.X26);
			a.ldrX(Arm64.X9, Arm64.X14, 5);      // mirEntry at +40
			a.blr(Arm64.X9);
			a.ldpPost(Arm64.X14, Arm64.X15, 16);
			a.tbnzX(Arm64.X0, 63, bailLbl);
			a.cbnzX(Arm64.X0, notNumLbl);
			// (0: its number at slot 0)
			a.movzX(Arm64.X9, 1);
			a.strb(Arm64.X9, Arm64.X21, 0);
			a.b(enteredLbl);
			a.bind(notNumLbl);
			a.cmpXImm(Arm64.X0, 1);
			a.bCond(Arm64.COND_EQ, enteredLbl);
			a.cmpXImm(Arm64.X0, 2);
			a.bCond(Arm64.COND_NE, refLbl);
			a.movzX(Arm64.X0, 0);
			a.bind(refLbl);
			// (a reference, null at 2 made 0, at slot 0: a boxed number its number)
			var storeLbl = a.newLabel();
			a.movX(Arm64.X9, Arm64.X0);
			a.movzX(Arm64.X0, 0);
			a.cbzX(Arm64.X9, storeLbl);
			a.ldurH(Arm64.X12, Arm64.X9, -8);
			a.cmpWImm(Arm64.X12, Types.T_BOXFLOAT);
			a.bCond(Arm64.COND_EQ, f64Lbl);
			a.cmpWImm(Arm64.X12, Types.T_BOXINT);
			a.bCond(Arm64.COND_EQ, i32Lbl);
			a.bind(storeLbl);
			a.strX(Arm64.X9, Arm64.X19, 0);
			a.strb(Arm64.XZR, Arm64.X21, 0);
			a.b(enteredLbl);
			a.bind(f64Lbl);
			a.ldrD(Arm64.D0, Arm64.X9, 0);
			a.strD(Arm64.D0, Arm64.X20, 0);
			a.movzX(Arm64.X12, 1);
			a.strb(Arm64.X12, Arm64.X21, 0);
			a.b(enteredLbl);
			a.bind(i32Lbl);
			a.ldrW(Arm64.X12, Arm64.X9, 0);
			a.scvtfW(Arm64.D0, Arm64.X12);
			a.strD(Arm64.D0, Arm64.X20, 0);
			a.movzX(Arm64.X12, 1);
			a.strb(Arm64.X12, Arm64.X21, 0);
			a.b(enteredLbl);
			a.bind(bailLbl);
			// (X0 the Frame, its callers' made as a helper's: mir_slots_bail(f, status, info))
			a.movX(Arm64.X1, Arm64.X0);
			a.movX(Arm64.X2, Arm64.X14);
			a.stpPre(Arm64.X14, Arm64.X15, -16);
			a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_FRAME);
			a.blr(Arm64.X15);
			a.ldrX(Arm64.X15, Arm64.X24, RT_H_MIR_BAIL);
			a.blr(Arm64.X15);
			a.ldpPost(Arm64.X14, Arm64.X15, 16);
			a.tbzX(Arm64.X0, 63, enteredLbl);
		}
		a.bind(plainLbl);
		// Direct native call to callee's fastEntry!
		a.ldrX(Arm64.X15, Arm64.X14, 0);
		a.blr(Arm64.X15);
		a.bind(enteredLbl);

		// Copy return value into caller's dstSlot and restore caller registers (+ Run's state, where a Frame was made)
		var retUndefLbl = a.newLabel();
		var retRefLbl = a.newLabel();
		var finishLbl = a.newLabel();
		var madeLbl = a.newLabel();
		var retLbl = a.newLabel();

		a.ldrX(Arm64.X16, Arm64.X23, 0); // the callee's Frame, if sj_frame made one
		a.cbnzX(Arm64.X16, madeLbl);
		a.bind(retLbl);
		a.ldrX(Arm64.X1, Arm64.SP, 8); // dstSlot at [SP, #64]
		if (isCtor) {
			// (what it returns where that is an object, else `this`, from its meta entry, which the GC keeps)
			var selfLbl = a.newLabel(), objLbl = a.newLabel();
			a.cmpWImm(Arm64.X0, 1);
			a.bCond(Arm64.COND_EQ, selfLbl);
			a.lsrWImm(Arm64.X9, Arm64.X0, 2);
			a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
			a.cbnzW(Arm64.X10, selfLbl);
			a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X9);
			a.cbzX(Arm64.X11, selfLbl);
			a.ldurH(Arm64.X12, Arm64.X11, -8);
			a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
			a.tbnzX(Arm64.X12, 0, objLbl); // TF_JSOBJ
			a.bind(selfLbl);
			a.ldrX(Arm64.X11, Arm64.X23, 3);
			a.bind(objLbl);
			a.ldpOff(Arm64.X19, Arm64.X20, 16);
			a.ldpOff(Arm64.X21, Arm64.X22, 32);
			a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
			a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);
			a.b(finishLbl);
		}

		a.cmpWImm(Arm64.X0, 1);
		a.bCond(Arm64.COND_EQ, retUndefLbl);

		a.lsrWImm(Arm64.X9, Arm64.X0, 2); // retRel
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
		a.cbzW(Arm64.X10, retRefLbl);
		// Numeric return value
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.strbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.b(finishLbl);

		// Ref return value
		a.bind(retRefLbl);
		a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X9);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);
		a.b(finishLbl);

		// return_undef
		a.bind(retUndefLbl);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldrX(Arm64.X11, Arm64.X26, 0); // undef
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);

		a.bind(finishLbl);
		a.ldpOff(Arm64.X23, Arm64.X28, 48);
		a.ldpPost(Arm64.X29, Arm64.X30, 80);
		a.ret();

		// The callee's Frame was made (and so its caller's): Run's state is the caller's again, as Run.exec leaves it
		a.bind(madeLbl);
		a.ldrWByte(Arm64.X9, Arm64.X16, offFrameDepth);
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_DEPTH);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.subXImm(Arm64.X9, Arm64.X9, 1);
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_ACTIVE_DEPTH);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.ldrWByte(Arm64.X9, Arm64.X16, offFrameSavedTop);
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_TOP);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.b(retLbl);

		// Native fast paths: direct JIT-to-JIT bound functions, Array.isArray(x), s.charCodeAt(i), and fn.call/apply!
		a.bind(nativeLbl);
		var notBoundLbl = a.newLabel();
		a.ldrXByte(Arm64.X11, Arm64.X10, offFnBoundFn);
		a.cbzX(Arm64.X11, notBoundLbl);
		a.ldrXByte(Arm64.X12, Arm64.X10, offFnBoundArgs);
		a.cbnzX(Arm64.X12, slowLbl);
		a.ldrXByte(Arm64.X4, Arm64.X10, offFnBoundSelf);
		a.movX(Arm64.X10, Arm64.X11);
		a.ldrWByte(Arm64.X12, Arm64.X10, offObjBits);
		a.tbnzX(Arm64.X12, proxyBit, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode);
		a.cbzX(Arm64.X11, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureRealm);
		a.ldrX(Arm64.X13, Arm64.X26, 4);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode);
		a.ldrXByte(Arm64.X14, Arm64.X12, offCodeJitInfo); // X14 = off-heap info, nil where not jitState 5
		a.cbzX(Arm64.X14, slowLbl);
		a.ldrW(Arm64.X15, Arm64.X14, 7);
		a.tbnzX(Arm64.X15, 0, slowLbl); // needArgs
		a.tbnzX(Arm64.X15, 2, slowLbl); // isClassConstructor
		a.tbnzX(Arm64.X15, 1, haveSelfLbl); // strict || isArrow -> pass boundSelf ref directly
		var bdUseGlobalLbl = a.newLabel();
		a.cbzX(Arm64.X4, bdUseGlobalLbl);
		a.ldrX(Arm64.X7, Arm64.X26, 0); // undef
		a.cmpX(Arm64.X4, Arm64.X7);
		a.bCond(Arm64.COND_EQ, bdUseGlobalLbl);
		a.ldurH(Arm64.X7, Arm64.X4, -8);
		a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
		a.tbzX(Arm64.X7, 0, slowLbl); // primitive ref -> slow Lib.toObject
		a.b(haveSelfLbl);
		a.bind(bdUseGlobalLbl);
		a.ldrX(Arm64.X4, Arm64.X26, 2); // globalObject
		a.cbzX(Arm64.X4, slowLbl);
		a.b(haveSelfLbl);

		a.bind(notBoundLbl);
		a.ldrWByte(Arm64.X11, Arm64.X10, offFnFast);
		var mapLbl = a.newLabel();
		if (isMethod && !isCtor) {
			// (a Map's or a Set's get, has, set, add and delete: Run.runMap at once, not through sj_call_method)
			a.subXImm(Arm64.X12, Arm64.X11, Run.MAP_GET);
			a.cmpWImm(Arm64.X12, Run.SET_ADD - Run.MAP_GET + 1);
			a.bCond(Arm64.COND_CC, mapLbl);
			a.subXImm(Arm64.X12, Arm64.X11, Run.MAP_DELETE);
			a.cmpWImm(Arm64.X12, 2);
			a.bCond(Arm64.COND_CC, mapLbl);
		}
		var notIsArrayLbl = a.newLabel(), boolLbl = a.newLabel(), pureLbl = a.newLabel();
		a.cmpWImm(Arm64.X11, Run.IS);
		a.bCond(Arm64.COND_CC, notIsArrayLbl);
		a.cmpWImm(Arm64.X11, Run.IS_ARRAY);
		a.bCond(Arm64.COND_NE, pureLbl);
		// Array.isArray(arg0): non-proxy JsArray -> true, non-proxy non-array / num / null -> false
		var isArrFalseLbl = a.newLabel();
		a.cbzW(Arm64.X0, isArrFalseLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X12, isArrFalseLbl);
		a.ldrXIdx(Arm64.X12, Arm64.X19, Arm64.X1);
		a.cbzX(Arm64.X12, isArrFalseLbl);
		a.ldurH(Arm64.X13, Arm64.X12, -8);
		a.ldrbIdx(Arm64.X13, Arm64.X25, Arm64.X13);
		a.tbzX(Arm64.X13, 0, isArrFalseLbl); // not JsObject -> false
		a.ldrWByte(Arm64.X14, Arm64.X12, offObjBits);
		a.tbnzX(Arm64.X14, proxyBit, slowLbl); // Proxy -> slow
		a.tbzX(Arm64.X13, 1, isArrFalseLbl); // not TF_JSARR -> false
		a.movzX(Arm64.X13, 1);
		a.b(boolLbl);
		a.bind(isArrFalseLbl);
		a.movzX(Arm64.X13, 0);
		// (W13, 0 or 1: rt_bool_boxes has false's, then true's)
		a.bind(boolLbl);
		a.ldrX(Arm64.X12, Arm64.X24, RT_BOOL_FALSE);
		a.addXShift(Arm64.X12, Arm64.X12, Arm64.X13, 4);
		a.strXIdx(Arm64.X12, Arm64.X19, Arm64.X17);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X17);
		a.ret();
		a.bind(pureLbl);
		emitPure(a, slowLbl, boolLbl, isArrFalseLbl);

		a.bind(notIsArrayLbl);
		if (isMethod) {
			// Direct JIT-to-JIT fn.call(self, ...args) & fn.apply(self, arr) with ZERO Haxe roundtrip!
			var notFnCallLbl = a.newLabel(), notFnApplyLbl = a.newLabel();
			var fcUseGlobalLbl = a.newLabel(), fcReadyLbl = a.newLabel(), fcNoArgsLbl = a.newLabel();
			var hasOwnLbl = a.newLabel(), hasOwnGoLbl = a.newLabel(), callNativeLbl = a.newLabel();
			a.cmpWImm(Arm64.X11, Run.HAS_OWN);
			a.bCond(Arm64.COND_EQ, hasOwnLbl);
			a.cmpWImm(Arm64.X11, Run.CALL);
			a.bCond(Arm64.COND_NE, notFnCallLbl);
			// Target function at X17 (= argStartSlot - 2)
			a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X17);
			a.cbnzW(Arm64.X10, slowLbl);
			a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X17); // X10 = targetFn
			a.cbzX(Arm64.X10, slowLbl);
			a.ldurH(Arm64.X12, Arm64.X10, -8);
			a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
			a.tbzX(Arm64.X12, 2, slowLbl); // TF_JSFN
			a.ldrWByte(Arm64.X12, Arm64.X10, offObjBits);
			a.tbnzX(Arm64.X12, proxyBit, slowLbl);
			a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode); // X11 = cc
			a.cbzX(Arm64.X11, callNativeLbl);
			a.ldrXByte(Arm64.X12, Arm64.X11, offClosureRealm);
			a.ldrX(Arm64.X13, Arm64.X26, 4);
			a.cmpX(Arm64.X12, Arm64.X13);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode); // X12 = cb
			a.ldrXByte(Arm64.X14, Arm64.X12, offCodeJitInfo); // X14 = off-heap info, nil where not jitState 5
			a.cbzX(Arm64.X14, slowLbl);
			a.ldrW(Arm64.X15, Arm64.X14, 7); // flags
			a.tbnzX(Arm64.X15, 0, slowLbl);  // needArgs
			a.tbnzX(Arm64.X15, 2, slowLbl);  // isClassConstructor
			a.cbzW(Arm64.X0, fcNoArgsLbl);
			// New `this` is arg0 at X1
			a.ldrbIdx(Arm64.X7, Arm64.X21, Arm64.X1);
			a.cbnzW(Arm64.X7, slowLbl);
			a.ldrXIdx(Arm64.X4, Arm64.X19, Arm64.X1);
			a.tbnzX(Arm64.X15, 1, fcReadyLbl); // strict || isArrow
			a.cbzX(Arm64.X4, fcUseGlobalLbl);
			a.ldrX(Arm64.X7, Arm64.X26, 0); // undef
			a.cmpX(Arm64.X4, Arm64.X7);
			a.bCond(Arm64.COND_EQ, fcUseGlobalLbl);
			a.ldurH(Arm64.X7, Arm64.X4, -8);
			a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
			a.tbzX(Arm64.X7, 0, slowLbl); // primitive ref -> Lib.toObject
			a.b(fcReadyLbl);
			a.bind(fcNoArgsLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 0); // undef
			a.tbnzX(Arm64.X15, 1, haveSelfLbl); // strict || isArrow (X0=0, X1 unchanged)
			a.ldrX(Arm64.X4, Arm64.X26, 2); // globalObject
			a.cbzX(Arm64.X4, slowLbl);
			a.b(haveSelfLbl);
			a.bind(fcUseGlobalLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 2); // globalObject
			a.cbzX(Arm64.X4, slowLbl);
			a.bind(fcReadyLbl);
			// Adjust argc = argc - 1, argStartSlot = argStartSlot + 1 (X17 still holds dstSlot = origArgStart - 2!)
			a.subXImm(Arm64.X0, Arm64.X0, 1);
			a.addXImm(Arm64.X1, Arm64.X1, 1);
			a.b(haveSelfLbl);

			// hasOwnProperty.call(o, k) and o.hasOwnProperty(k): an ordinary object and a string (X5, X6 their slots)
			a.bind(callNativeLbl);
			a.ldrWByte(Arm64.X11, Arm64.X10, offFnFast);
			a.cmpWImm(Arm64.X11, Run.HAS_OWN);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.cmpWImm(Arm64.X0, 2);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.movX(Arm64.X5, Arm64.X1);
			a.addXImm(Arm64.X6, Arm64.X1, 1);
			a.b(hasOwnGoLbl);
			a.bind(hasOwnLbl);
			a.cbzW(Arm64.X0, slowLbl);
			a.movX(Arm64.X5, Arm64.X17);
			a.movX(Arm64.X6, Arm64.X1);
			a.bind(hasOwnGoLbl);
			a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X5);
			a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X6);
			a.orrW(Arm64.X9, Arm64.X9, Arm64.X10);
			a.cbnzW(Arm64.X9, slowLbl);
			a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X5);
			a.cbzX(Arm64.X9, slowLbl);
			a.ldurH(Arm64.X11, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
			a.tbzX(Arm64.X11, 0, slowLbl); // TF_JSOBJ
			a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X6);
			a.cbzX(Arm64.X10, slowLbl);
			a.ldurH(Arm64.X11, Arm64.X10, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
			a.tbzX(Arm64.X11, 3, slowLbl); // TF_STR
			a.ldrWByte(Arm64.X11, Arm64.X9, offObjBits);
			a.tbnzX(Arm64.X11, proxyBit, slowLbl);
			a.ldrWByte(Arm64.X11, Arm64.X9, offObjForm);
			a.cbnzW(Arm64.X11, slowLbl);
			a.ldrXByte(Arm64.X15, Arm64.X9, offObjShape);
			a.ldrXByte(Arm64.X11, Arm64.X15, offShapeLayout);
			a.cbnzX(Arm64.X11, slowLbl);
			emitSlotOf(a, slowLbl);
			a.mvnW(Arm64.X13, Arm64.X14);
			a.lsrWImm(Arm64.X13, Arm64.X13, 31);
			a.b(boolLbl);

			// Direct JIT-to-JIT fn.apply(self, denseJsArray) (len <= 8) with ZERO Haxe roundtrip!
			a.bind(notFnCallLbl);
			a.cmpWImm(Arm64.X11, Run.APPLY);
			a.bCond(Arm64.COND_NE, notFnApplyLbl);
			a.cmpWImm(Arm64.X0, 2);
			a.bCond(Arm64.COND_NE, slowLbl);
			// Target function at X17
			a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X17);
			a.cbnzW(Arm64.X10, slowLbl);
			a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X17);
			a.cbzX(Arm64.X10, slowLbl);
			a.ldurH(Arm64.X12, Arm64.X10, -8);
			a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
			a.tbzX(Arm64.X12, 2, slowLbl); // TF_JSFN
			a.ldrWByte(Arm64.X12, Arm64.X10, offObjBits);
			a.tbnzX(Arm64.X12, proxyBit, slowLbl);
			a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode);
			a.cbzX(Arm64.X11, slowLbl);
			a.ldrXByte(Arm64.X12, Arm64.X11, offClosureRealm);
			a.ldrX(Arm64.X13, Arm64.X26, 4);
			a.cmpX(Arm64.X12, Arm64.X13);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode);
			a.ldrXByte(Arm64.X14, Arm64.X12, offCodeJitInfo); // X14 = off-heap info, nil where not jitState 5
			a.cbzX(Arm64.X14, slowLbl);
			a.ldrW(Arm64.X15, Arm64.X14, 7);
			a.tbnzX(Arm64.X15, 0, slowLbl); // needArgs
			a.tbnzX(Arm64.X15, 2, slowLbl); // isClassConstructor
			// Compute cself in X4 from arg0 (X1)
			var faUseGlobalLbl = a.newLabel(), faSelfDoneLbl = a.newLabel();
			a.ldrbIdx(Arm64.X7, Arm64.X21, Arm64.X1);
			a.cbnzW(Arm64.X7, slowLbl);
			a.ldrXIdx(Arm64.X4, Arm64.X19, Arm64.X1);
			a.tbnzX(Arm64.X15, 1, faSelfDoneLbl);
			a.cbzX(Arm64.X4, faUseGlobalLbl);
			a.ldrX(Arm64.X7, Arm64.X26, 0);
			a.cmpX(Arm64.X4, Arm64.X7);
			a.bCond(Arm64.COND_EQ, faUseGlobalLbl);
			a.ldurH(Arm64.X7, Arm64.X4, -8);
			a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
			a.tbzX(Arm64.X7, 0, slowLbl);
			a.b(faSelfDoneLbl);
			a.bind(faUseGlobalLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 2);
			a.cbzX(Arm64.X4, slowLbl);
			a.bind(faSelfDoneLbl);
			// Pre-check meta slab BEFORE mutating X0/X1!
			a.addXImm(Arm64.X5, Arm64.X23, META);
			a.cmpX(Arm64.X5, Arm64.X26);
			a.bCond(Arm64.COND_CS, slowLbl);
			// Check arg1 (at X1 + 1) is null/undef or dense JsArray (len <= 8)
			var faZeroLbl = a.newLabel(), faItemsLbl = a.newLabel(), faGoLbl = a.newLabel();
			a.addXImm(Arm64.X6, Arm64.X1, 1);
			a.ldrbIdx(Arm64.X7, Arm64.X21, Arm64.X6);
			a.cbnzW(Arm64.X7, slowLbl);
			a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X6); // X9 = arr
			a.cbzX(Arm64.X9, faZeroLbl);
			a.ldrX(Arm64.X7, Arm64.X26, 0);
			a.cmpX(Arm64.X9, Arm64.X7);
			a.bCond(Arm64.COND_EQ, faZeroLbl);
			a.ldurH(Arm64.X7, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
			a.tbzX(Arm64.X7, 1, slowLbl); // TF_JSARR
			a.ldrWByte(Arm64.X7, Arm64.X9, offObjBits);
			a.cbnzW(Arm64.X7, slowLbl);
			a.ldrXByte(Arm64.X7, Arm64.X9, offObjShape);
			a.ldrWByte(Arm64.X7, Arm64.X7, offShapeId);
			a.movImm32(Arm64.X6, arrayShapeId);
			a.cmpW(Arm64.X7, Arm64.X6);
			a.bCond(Arm64.COND_NE, slowLbl);
			// Check Slots.end room for cbase = X1 + 2 with max(frameSize, 8)
			a.addW(Arm64.X7, Arm64.X28, Arm64.X1);
			a.addWImm(Arm64.X7, Arm64.X7, 2); // cbase = base + X1 + 2
			a.ldrW(Arm64.X3, Arm64.X14, 6);   // frameSize
			a.addWImm(Arm64.X3, Arm64.X3, 8); // conservative room for up to 8 spread args
			a.addW(Arm64.X3, Arm64.X7, Arm64.X3);
			a.ldrX(Arm64.X6, Arm64.X24, RT_SLOTS_END);
			a.ldrW(Arm64.X6, Arm64.X6, 0);
			a.cmpW(Arm64.X3, Arm64.X6);
			a.bCond(Arm64.COND_HI, slowLbl);
			// Branch on arr.nums vs arr.items
			a.ldrXByte(Arm64.X5, Arm64.X9, offArrNums);
			a.cbzX(Arm64.X5, faItemsLbl);
			a.ldrW(Arm64.X6, Arm64.X5, 0); // W6 = arrLen
			a.cmpWImm(Arm64.X6, 8);
			a.bCond(Arm64.COND_HI, slowLbl);
			a.cbzW(Arm64.X6, faZeroLbl);
			a.ldrX(Arm64.X5, Arm64.X5, 1); // nums.data
			a.movzX(Arm64.X7, 0);
			a.addXImm(Arm64.X3, Arm64.X1, 2); // dst base slot
			a.movzX(Arm64.X13, 1);
			var faNumLoop = a.newLabel();
			a.bind(faNumLoop);
			a.ldrDIdx(Arm64.D0, Arm64.X5, Arm64.X7);
			a.addW(Arm64.X15, Arm64.X3, Arm64.X7);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X15);
			a.strbIdx(Arm64.X13, Arm64.X21, Arm64.X15);
			a.addWImm(Arm64.X7, Arm64.X7, 1);
			a.cmpW(Arm64.X7, Arm64.X6);
			a.bCond(Arm64.COND_CC, faNumLoop);
			a.b(faGoLbl);

			// arr.items path (check items.length == arr.length && len <= 8 && no holes)
			a.bind(faItemsLbl);
			a.ldrXByte(Arm64.X5, Arm64.X9, offArrItems);
			a.cbzX(Arm64.X5, slowLbl);
			a.ldrW(Arm64.X6, Arm64.X5, 0); // items.length
			a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.scvtfW(Arm64.D1, Arm64.X6);
			a.fcmp(Arm64.D0, Arm64.D1);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.cmpWImm(Arm64.X6, 8);
			a.bCond(Arm64.COND_HI, slowLbl);
			a.cbzW(Arm64.X6, faZeroLbl);
			a.ldrX(Arm64.X5, Arm64.X5, 1); // items.data
			a.movzX(Arm64.X7, 0);
			a.addXImm(Arm64.X3, Arm64.X1, 2);
			var faItemLoop = a.newLabel(), faItemNext = a.newLabel(), faItemRef = a.newLabel(), faItemI32 = a.newLabel();
			a.bind(faItemLoop);
			a.ldrXIdx(Arm64.X9, Arm64.X5, Arm64.X7); // el
			a.addW(Arm64.X15, Arm64.X3, Arm64.X7);
			a.cbzX(Arm64.X9, faItemRef);
			a.ldurH(Arm64.X13, Arm64.X9, -8);
			a.movImm32(Arm64.X16, tHole);
			a.cmpW(Arm64.X13, Arm64.X16);
			a.bCond(Arm64.COND_EQ, slowLbl); // hole -> bail safely (X0/X1 untouched!)
			a.cmpWImm(Arm64.X13, Types.T_BOXFLOAT);
			a.bCond(Arm64.COND_NE, faItemI32);
			a.ldrD(Arm64.D0, Arm64.X9, 0);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X15);
			a.movzX(Arm64.X13, 1);
			a.strbIdx(Arm64.X13, Arm64.X21, Arm64.X15);
			a.b(faItemNext);
			a.bind(faItemI32);
			a.cmpWImm(Arm64.X13, Types.T_BOXINT);
			a.bCond(Arm64.COND_NE, faItemRef);
			a.ldrW(Arm64.X13, Arm64.X9, 0);
			a.scvtfW(Arm64.D0, Arm64.X13);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X15);
			a.movzX(Arm64.X13, 1);
			a.strbIdx(Arm64.X13, Arm64.X21, Arm64.X15);
			a.b(faItemNext);
			a.bind(faItemRef);
			a.strXIdx(Arm64.X9, Arm64.X19, Arm64.X15);
			a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X15);
			a.bind(faItemNext);
			a.addWImm(Arm64.X7, Arm64.X7, 1);
			a.cmpW(Arm64.X7, Arm64.X6);
			a.bCond(Arm64.COND_CC, faItemLoop);
			a.b(faGoLbl);

			a.bind(faZeroLbl);
			// Pre-check Slots.end for 0 args at X1 + 2
			a.addW(Arm64.X7, Arm64.X28, Arm64.X1);
			a.addWImm(Arm64.X7, Arm64.X7, 2);
			a.ldrW(Arm64.X3, Arm64.X14, 6);
			a.addW(Arm64.X3, Arm64.X7, Arm64.X3);
			a.ldrX(Arm64.X6, Arm64.X24, RT_SLOTS_END);
			a.ldrW(Arm64.X6, Arm64.X6, 0);
			a.cmpW(Arm64.X3, Arm64.X6);
			a.bCond(Arm64.COND_HI, slowLbl);
			a.movzX(Arm64.X6, 0);

			a.bind(faGoLbl);
			// All checks passed! Commit X0 = arrLen (W6), X1 = X1 + 2, jump to haveSelfLbl!
			a.movW(Arm64.X0, Arm64.X6);
			a.addXImm(Arm64.X1, Arm64.X1, 2);
			a.b(haveSelfLbl);

			// Array.prototype.push (1-arg, in-capacity) and Array.prototype.pop (0-arg) in ARM64!
			var notPushPopLbl = a.newLabel(), popLbl = a.newLabel();
			a.bind(notFnApplyLbl);
			a.cmpWImm(Arm64.X11, Run.PUSH);
			a.bCond(Arm64.COND_EQ, popLbl); // shared header below
			a.cmpWImm(Arm64.X11, Run.POP);
			a.bCond(Arm64.COND_NE, notPushPopLbl);
			a.bind(popLbl);
			// Verify clean Array.prototype, plain JsArray receiver at X17, shape == Shapes.array, proto == Builtins.ArrayProto
			a.ldrX(Arm64.X12, Arm64.X24, RT_SHAPES_EPOCH);
			a.ldrW(Arm64.X12, Arm64.X12, 0);
			a.ldrX(Arm64.X13, Arm64.X24, RT_RUN_CLEAN_ARRAY_EPOCH);
			a.ldrW(Arm64.X13, Arm64.X13, 0);
			a.cmpW(Arm64.X12, Arm64.X13);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
			a.cbnzW(Arm64.X12, slowLbl);
			a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X17); // X9 = arr
			a.cbzX(Arm64.X9, slowLbl);
			a.ldurH(Arm64.X12, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X12, Arm64.X25, Arm64.X12);
			a.tbzX(Arm64.X12, 1, slowLbl); // TF_JSARR
			a.ldrWByte(Arm64.X12, Arm64.X9, offObjBits);
			a.cbnzW(Arm64.X12, slowLbl);
			a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
			a.ldrWByte(Arm64.X12, Arm64.X12, offShapeId);
			a.movImm32(Arm64.X13, arrayShapeId);
			a.cmpW(Arm64.X12, Arm64.X13);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrXByte(Arm64.X12, Arm64.X9, offObjProto);
			a.ldrX(Arm64.X13, Arm64.X26, 9); // Builtins.ArrayProto
			a.cmpX(Arm64.X12, Arm64.X13);
			a.bCond(Arm64.COND_NE, slowLbl);

			var doPopLbl = a.newLabel();
			a.cmpWImm(Arm64.X11, Run.POP);
			a.bCond(Arm64.COND_EQ, doPopLbl);
			// ---- PUSH (require argc == 1) ----
			a.cmpWImm(Arm64.X0, 1);
			a.bCond(Arm64.COND_NE, slowLbl);
			var pushItemsLbl = a.newLabel();
			a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
			a.cbzX(Arm64.X10, pushItemsLbl);
			// nums.push(num)
			a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X1);
			a.cbzW(Arm64.X12, slowLbl);
			a.ldrW(Arm64.X12, Arm64.X10, 0); // len
			a.ldrX(Arm64.X13, Arm64.X10, 1); // data
			a.ldurW(Arm64.X14, Arm64.X13, -4); // cap
			a.cmpW(Arm64.X12, Arm64.X14);
			a.bCond(Arm64.COND_CS, slowLbl);
			a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
			a.strDIdx(Arm64.D0, Arm64.X13, Arm64.X12);
			a.addWImm(Arm64.X12, Arm64.X12, 1);
			a.strW(Arm64.X12, Arm64.X10, 0);
			a.scvtfW(Arm64.D0, Arm64.X12);
			a.strDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
			a.movzX(Arm64.X12, 1);
			a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
			a.ret();

			// items.push(val)
			a.bind(pushItemsLbl);
			a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
			a.cbzX(Arm64.X10, slowLbl);
			a.ldrW(Arm64.X12, Arm64.X10, 0); // len
			a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.scvtfW(Arm64.D1, Arm64.X12);
			a.fcmp(Arm64.D0, Arm64.D1);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrX(Arm64.X13, Arm64.X10, 1); // data (GC container)
			a.ldurW(Arm64.X14, Arm64.X13, -4); // cap
			a.cmpW(Arm64.X12, Arm64.X14);
			a.bCond(Arm64.COND_CS, slowLbl);
			var pushNumLbl = a.newLabel(), pushRefNotNull = a.newLabel(), pushRetLbl = a.newLabel();
			a.ldrbIdx(Arm64.X14, Arm64.X21, Arm64.X1);
			a.cbnzW(Arm64.X14, pushNumLbl);
			// Ref value -> guard StrRope
			a.ldrXIdx(Arm64.X14, Arm64.X19, Arm64.X1);
			a.cbzX(Arm64.X14, pushRefNotNull);
			a.ldurH(Arm64.X15, Arm64.X14, -8);
			a.movImm32(Arm64.X16, tStrRope);
			a.cmpW(Arm64.X15, Arm64.X16);
			a.bCond(Arm64.COND_EQ, slowLbl);
			a.bind(pushRefNotNull);
			a.addXShift(Arm64.X15, Arm64.X13, Arm64.X12, 3); // slotAddr = data + len*8
			a.strX(Arm64.X14, Arm64.X15, 0);
			a.addWImm(Arm64.X12, Arm64.X12, 1);
			a.strW(Arm64.X12, Arm64.X10, 0);
			a.scvtfW(Arm64.D0, Arm64.X12);
			a.strDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
			a.movzX(Arm64.X12, 1);
			a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
			// Write barrier iff X14 is young && X13 (data) is NOT young!
			a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
			a.ldrX(Arm64.X11, Arm64.X11, 0);
			a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
			a.ldrX(Arm64.X12, Arm64.X12, 0);
			a.subX(Arm64.X12, Arm64.X12, Arm64.X11);
			a.subX(Arm64.X16, Arm64.X14, Arm64.X11);
			a.cmpX(Arm64.X16, Arm64.X12);
			a.bCond(Arm64.COND_CS, pushRetLbl);
			a.subX(Arm64.X16, Arm64.X13, Arm64.X11);
			a.cmpX(Arm64.X16, Arm64.X12);
			a.bCond(Arm64.COND_CC, pushRetLbl);
			a.movX(Arm64.X0, Arm64.X13);
			a.movX(Arm64.X1, Arm64.X15);
			a.movX(Arm64.X2, Arm64.X14);
			a.movzX(Arm64.X3, 0);
			a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
			a.br(Arm64.X15);
			a.bind(pushRetLbl);
			a.ret();

			// Small-int number into items.push (zero barrier!)
			var pushBoxLbl = a.newLabel();
			a.bind(pushNumLbl);
			a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
			a.fcvtzsW(Arm64.X14, Arm64.D0);
			a.scvtfW(Arm64.D1, Arm64.X14);
			a.fcmp(Arm64.D0, Arm64.D1);
			a.bCond(Arm64.COND_NE, pushBoxLbl);
			var pushNotZero = a.newLabel();
			a.cbnzW(Arm64.X14, pushNotZero);
			a.fmovXFromD(Arm64.X15, Arm64.D0);
			a.cbnzX(Arm64.X15, pushBoxLbl);
			a.bind(pushNotZero);
			a.addWImm(Arm64.X15, Arm64.X14, 128);
			a.cmpWImm(Arm64.X15, 1152);
			a.bCond(Arm64.COND_CS, pushBoxLbl);
			a.ldrX(Arm64.X14, Arm64.X24, RT_SMALL_INTS);
			a.lslXImm(Arm64.X15, Arm64.X15, 4);
			a.addX(Arm64.X14, Arm64.X14, Arm64.X15);
			a.addXImm(Arm64.X14, Arm64.X14, 8);
			a.strXIdx(Arm64.X14, Arm64.X13, Arm64.X12);
			a.addWImm(Arm64.X12, Arm64.X12, 1);
			a.strW(Arm64.X12, Arm64.X10, 0);
			a.scvtfW(Arm64.D0, Arm64.X12);
			a.strDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
			a.movzX(Arm64.X12, 1);
			a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
			a.ret();
			a.bind(pushBoxLbl);
			a.movX(Arm64.X16, Arm64.X12);
			a.movX(Arm64.X14, Arm64.X10);
			emitBoxFloat(a, slowLbl);
			a.movX(Arm64.X12, Arm64.X16);
			a.movX(Arm64.X16, Arm64.X10);
			a.movX(Arm64.X10, Arm64.X14);
			a.movX(Arm64.X14, Arm64.X16);
			a.b(pushRefNotNull);

			// ---- POP (require argc == 0) ----
			a.bind(doPopLbl);
			a.cbnzW(Arm64.X0, slowLbl);
			var popItemsLbl = a.newLabel(), popEmptyLbl = a.newLabel();
			a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
			a.cbzX(Arm64.X10, popItemsLbl);
			a.ldrW(Arm64.X12, Arm64.X10, 0);
			a.cbzW(Arm64.X12, popEmptyLbl);
			a.subXImm(Arm64.X12, Arm64.X12, 1);
			a.strW(Arm64.X12, Arm64.X10, 0);
			a.ldrX(Arm64.X13, Arm64.X10, 1);
			a.ldrDIdx(Arm64.D0, Arm64.X13, Arm64.X12);
			a.scvtfW(Arm64.D1, Arm64.X12);
			a.strDByte(Arm64.D1, Arm64.X9, offArrLen);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X17);
			a.movzX(Arm64.X12, 1);
			a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X17);
			a.ret();

			a.bind(popItemsLbl);
			a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
			a.cbzX(Arm64.X10, slowLbl);
			a.ldrW(Arm64.X12, Arm64.X10, 0);
			a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
			a.scvtfW(Arm64.D1, Arm64.X12);
			a.fcmp(Arm64.D0, Arm64.D1);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.cbzW(Arm64.X12, popEmptyLbl);
			a.subXImm(Arm64.X12, Arm64.X12, 1);
			a.ldrX(Arm64.X13, Arm64.X10, 1);
			a.ldrXIdx(Arm64.X14, Arm64.X13, Arm64.X12);
			var popNotNull = a.newLabel();
			a.cbzX(Arm64.X14, popNotNull);
			a.ldurH(Arm64.X15, Arm64.X14, -8);
			a.movImm32(Arm64.X16, tHole);
			a.cmpW(Arm64.X15, Arm64.X16);
			a.bCond(Arm64.COND_EQ, slowLbl);
			a.bind(popNotNull);
			a.strXIdx(Arm64.XZR, Arm64.X13, Arm64.X12);
			a.strW(Arm64.X12, Arm64.X10, 0);
			a.scvtfW(Arm64.D1, Arm64.X12);
			a.strDByte(Arm64.D1, Arm64.X9, offArrLen);
			emitStoreDynAndRet(a, Arm64.X14, Arm64.X17);

			a.bind(popEmptyLbl);
			a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
			a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X17);
			a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X17);
			a.ret();

			// s.charCodeAt(i), an index in s: a string's length, then its units of one byte (T_STRING1) or two
			var wideLbl = a.newLabel(), codeLbl = a.newLabel();
			a.bind(notPushPopLbl);
			a.cmpWImm(Arm64.X11, Run.CHAR_CODE_AT);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.cbzW(Arm64.X0, slowLbl);
			a.ldrbIdx(Arm64.X11, Arm64.X21, Arm64.X1);
			a.cbzW(Arm64.X11, slowLbl);
			a.subXImm(Arm64.X9, Arm64.X1, 2);
			a.ldrbIdx(Arm64.X11, Arm64.X21, Arm64.X9);
			a.cbnzW(Arm64.X11, slowLbl);
			a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X9);
			a.cbzX(Arm64.X10, slowLbl);
			a.ldurH(Arm64.X12, Arm64.X10, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X12);
			a.tbzX(Arm64.X11, 3, slowLbl); // TF_STR
			a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
			a.fcvtzsW(Arm64.X11, Arm64.D0);
			a.scvtfW(Arm64.D1, Arm64.X11);
			a.fcmp(Arm64.D0, Arm64.D1);
			a.bCond(Arm64.COND_NE, slowLbl);
			a.ldrW(Arm64.X13, Arm64.X10, 0);
			a.cmpW(Arm64.X11, Arm64.X13);
			a.bCond(Arm64.COND_CS, slowLbl);
			a.addXImm(Arm64.X10, Arm64.X10, 4);
			a.cmpWImm(Arm64.X12, Types.T_STRING1);
			a.bCond(Arm64.COND_NE, wideLbl);
			a.ldrbIdx(Arm64.X11, Arm64.X10, Arm64.X11);
			a.b(codeLbl);
			a.bind(wideLbl);
			a.ldrhIdx(Arm64.X11, Arm64.X10, Arm64.X11);
			a.bind(codeLbl);
			a.ucvtfW(Arm64.D0, Arm64.X11);
			a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
			a.movzX(Arm64.X11, 1);
			a.strbIdx(Arm64.X11, Arm64.X21, Arm64.X9);
			a.ret();
		}

		if (isMethod && !isCtor) {
			a.bind(mapLbl);
			a.movX(Arm64.X3, Arm64.X2);
			a.movX(Arm64.X2, Arm64.X1);
			a.movX(Arm64.X1, Arm64.X0);
			a.movX(Arm64.X0, Arm64.X23);
			a.movW(Arm64.X4, Arm64.X28);
			a.ldrX(Arm64.X15, Arm64.X24, RT_H_MAP);
			a.br(Arm64.X15);
		}

		// Slow path: tail-call sj_call / sj_call_method / sj_call_ctor_nf(f, argc, argStartSlot, pc)
		a.bind(slowLbl);
		if (isMethod && !isCtor) {
			// If fn.call adjusted X0/X1 before a meta/Slots/depth bailout, restore them!
			var normalSlowLbl = a.newLabel();
			a.subX(Arm64.X9, Arm64.X1, Arm64.X17);
			a.cmpWImm(Arm64.X9, 2);
			a.bCond(Arm64.COND_EQ, normalSlowLbl);
			a.addWImm(Arm64.X0, Arm64.X0, 1);
			a.subXImm(Arm64.X1, Arm64.X1, 1);
			a.bind(normalSlowLbl);
		}
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.movX(Arm64.X0, Arm64.X23);
		a.movW(Arm64.X4, Arm64.X28);
		a.ldrX(Arm64.X15, Arm64.X24, isCtor ? RT_H_CALL_CTOR_NF : isMethod ? RT_H_CALL_METHOD : RT_H_CALL);
		a.br(Arm64.X15);

		// (a MirJit body's call to a strict function with as many arguments as it has, its function's checked there:
		// X0 = dstSlot, X1 = argStartSlot, X2 = pc, X3 = its info, X4 = the function)
		if (!isCtor) {
			var directLbl = a.newLabel();
			a.bind(directLbl);
			a.movX(Arm64.X17, Arm64.X0);
			a.movX(Arm64.X14, Arm64.X3);
			a.movX(Arm64.X10, Arm64.X4);
			a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode);
			a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode);
			a.ldrW(Arm64.X0, Arm64.X14, 4); // argCount at +16
			a.ldrW(Arm64.X15, Arm64.X14, 7); // flags at +28
			// (its countdown to MirJit, as the checks' path counts it)
			var budgetOkLbl = a.newLabel();
			a.ldrW(Arm64.X6, Arm64.X14, 8);
			a.cbzW(Arm64.X6, budgetOkLbl);
			a.subsWImm(Arm64.X6, Arm64.X6, CALL_UNITS);
			a.strW(Arm64.X6, Arm64.X14, 8);
			a.bCond(Arm64.COND_LE, slowLbl);
			a.bind(budgetOkLbl);
			if (isMethod) {
				a.subXImm(Arm64.X6, Arm64.X1, 2);
				a.ldrXIdx(Arm64.X4, Arm64.X19, Arm64.X6);
			} else a.ldrX(Arm64.X4, Arm64.X26, 0);
			a.b(haveSelfLbl);
			bodyCallAt[isMethod ? 1 : 0] = a.offsetOf(directLbl);
		}

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// ---- Runtime @:hxmc.export helpers (direct AAPCS64 calls, ZERO rt_blocking overhead!) ----

	static inline function boxSlot(f:Frame, relSlot:Int):Dynamic {
		var i = f.base + relSlot;
		if (Slots.tags[i]) return (Slots.nums[i] : Dynamic);
		var v:Dynamic = f.S[i];
		if (Std.isOfType(v, StrRope)) {
			var s = (cast v : StrRope).flatten();
			f.S[i] = s;
			return s;
		}
		return v;
	}

	static inline function storeSlot(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		if (Kind.number(v)) {
			Slots.tags[i] = true;
			Slots.nums[i] = Kind.float(v);
		} else {
			Slots.tags[i] = false;
			f.S[i] = v;
		}
	}

	static inline function storeNum(f:Frame, relSlot:Int, n:Float):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = true;
		Slots.nums[i] = n;
	}

	static inline function storeNumAt(i:Int, n:Float):Void {
		Slots.tags[i] = true;
		Slots.nums[i] = n;
	}

	static inline function storeRefAt(S:Refs, i:Int, v:Dynamic):Void {
		Slots.tags[i] = false;
		S[i] = v;
	}

	static inline function storeSlotAt(S:Refs, i:Int, v:Dynamic):Void
		Run.storeVal(S, Slots.nums, Slots.tags, i, v);

	static inline function storeRef(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = false;
		f.S[i] = v;
	}

	static inline function copySlotLocal(f:Frame, dst:Int, src:Int):Void {
		var di = f.base + dst, si = f.base + src;
		if (Slots.tags[si]) {
			Slots.tags[di] = true;
			Slots.nums[di] = Slots.nums[si];
		} else {
			Slots.tags[di] = false;
			f.S[di] = f.S[si];
		}
	}

	@:keep @:hxmc.export("sj_get_field")
	static function hjGetField(f:Frame, objSlot:Int, ci:Int, dstSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.GET_FIELD);
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var o:Dynamic = objSlot < 0 ? StrRope.flattenIf(f.self) : boxSlot(f, objSlot);
		var fv:Dynamic = Sites.get(o, Run.jitEnsureSite(f.c.code.consts, ci));
		storeSlot(f, dstSlot, fv);
	}

	@:keep @:hxmc.export("sj_put_field")
	static function hjPutField(f:Frame, objSlot:Int, valSlot:Int, ci:Int, pc:Int):Void {
		JitStats.hit(JitStats.PUT_FIELD);
		f.pc = pc;
		f.sp = f.base + objSlot;
		var b = f.c.code;
		var oi = f.base + objSlot;
		var raw:Dynamic = b.consts[ci];
		if (!Slots.tags[oi] && !Kind.string(raw)) {
			var site:Sites.Site = cast raw;
			var o:Dynamic = f.S[oi];
			if (Std.isOfType(o, JsObject)) {
				var obj:JsObject = cast o;
				var s = obj.shape;
				if (s == site.ownShape) {
					obj.setSlot(site.ownSlot, boxSlot(f, valSlot));
					return;
				}
				var fs = site.found;
				var fi = 0, fl = fs.length;
				while (fi < fl) {
					var fd = fs[fi++];
					if (fd.shape == s) {
						var fk = fd.kind;
						if (fk == Sites.Found.SET) {
							obj.setSlot(fd.slot, boxSlot(f, valSlot));
							return;
						} else if (fk == Sites.Found.ADD && fd.epoch == Shapes.epoch && fd.proto == obj.proto && obj.bits & JsObject.NOT_EXTENSIBLE == 0) {
							obj.pushSlot(fd.slot, boxSlot(f, valSlot));
							obj.shape = fd.next;
							if (obj.bits & JsObject.WATCHED != 0) Shapes.epoch++;
							return;
						}
					}
				}
			}
		}
		Sites.put(boxSlot(f, objSlot), Run.jitEnsureSite(b.consts, ci), boxSlot(f, valSlot), !b.strict);
	}

	// (compiled code's: the running function's meta entry for its Frame and `base` its base: what needs none needs none)
	@:keep @:hxmc.export("sj_get_array_el")
	static function hjGetArrayElNf(meta:Ptr, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.GET_ARRAY_EL);
		if (JitStats.detail) JitStats.count("sj_get_array_el of", JitStats.slot(base + objSlot) + "[" + JitStats.slot(base + keySlot) + "]");
		if (getQuick(Slots.refs, base, objSlot, keySlot, dstSlot)) return;
		if (JitStats.on && !made(meta)) JitStats.count("Frames made for", "sj_get_array_el");
		getSlow(frameAt(meta), objSlot, keySlot, dstSlot, pc);
	}

	public static function hjGetArrayEl(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.GET_ARRAY_EL);
		if (!getQuick(f.S, f.base, objSlot, keySlot, dstSlot)) getSlow(f, objSlot, keySlot, dstSlot, pc);
	}

	static function getSlow(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var av:Dynamic = Lib.get(boxSlot(f, objSlot), boxSlot(f, keySlot));
		storeSlot(f, dstSlot, av);
	}

	// o[k] of what it reads without running code or throwing (a getter's is not): false where not
	static function getQuick(S:Refs, base:Int, objSlot:Int, keySlot:Int, dstSlot:Int):Bool {
		var oi = base + objSlot, ki = base + keySlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = S[oi];
			if (Slots.tags[ki]) {
				// (the interpreter's: compiled code's stub has looked)
				if (Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0) {
						if (a.nums != null && idx < a.nums.length) {
							storeNumAt(base + dstSlot, a.nums[idx]);
							return true;
						}
						// (Array.prototype[1] = x is an element of its own)
						if (idx >= a.length && a.shape == Shapes.array && a.proto == Builtins.ArrayProto && (cast a.proto : JsArray).length == 0 && Run.jitCleanArrayProto()) {
							storeRefAt(S, base + dstSlot, Lib.undef());
							return true;
						}
					}
				} else if (Std.isOfType(o, Run.JsArguments)) {
					var a:Run.JsArguments = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0 && idx < a.count && a.shape == a.made) {
						storeSlotAt(S, base + dstSlot, a.getSlot(idx));
						return true;
					}
				} else if (Kind.string(o)) {
					var s:String = cast o, fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx == fi && idx >= 0 && idx < s.length) {
						storeRefAt(S, base + dstSlot, s.charAt(idx));
						return true;
					}
				} else if (Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							storeNumAt(base + dstSlot, TypedArrays.read(ta, idx));
							return true;
						}
					}
				} else if (Std.isOfType(o, JsObject)) {
					var obj:JsObject = cast o;
					var fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx >= 0 && fi == idx && obj.bits & JsObject.PROXY == 0) {
						if (obj.form == Form.INDEXED) {
							if (idx < Indexed.length(obj)) {
								storeSlotAt(S, base + dstSlot, Indexed.item(obj, idx));
								return true;
							}
						} else if (obj.form == Form.PLAIN && idx < 1024) {
							var key = Lib.intKey(idx);
							var p:JsObject = obj;
							while (p != null && p.bits & JsObject.PROXY == 0) {
								var s = p.shape, slot = s.slotOf(key);
								if (slot >= 0) {
									var v:Dynamic = p.getSlot(slot);
									if (s.attrs[slot] & Attr.ACCESSOR != 0) return false;
									storeSlotAt(S, base + dstSlot, v);
									return true;
								}
								if (p.form != Form.PLAIN || s.layout != null) break;
								p = p.proto;
								if (p == null) {
									storeRefAt(S, base + dstSlot, Lib.undef());
									return true;
								}
							}
						}
					}
				}
			} else if (Std.isOfType(o, JsObject)) {
				var k:Dynamic = S[ki], key:String = Kind.string(k) ? k : Std.isOfType(k, JsSymbol) ? (k : JsSymbol).key : null;
				var p:JsObject = key == null ? null : cast o;
				while (p != null && p.bits & JsObject.PROXY == 0) {
					var s = p.shape, slot = s.slotOf(key);
					if (slot >= 0) {
						var v:Dynamic = p.getSlot(slot);
						if (s.attrs[slot] & Attr.ACCESSOR != 0) return false;
						storeSlotAt(S, base + dstSlot, v);
						return true;
					}
					// (an element, a host's property, a function's own: Lib's way)
					if (p.form != Form.PLAIN || s.layout != null) break;
					p = p.proto;
					if (p == null) {
						storeRefAt(S, base + dstSlot, Lib.undef());
						return true;
					}
				}
			}
		}
		return false;
	}

	@:keep @:hxmc.export("sj_put_array_el")
	static function hjPutArrayElNf(meta:Ptr, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.PUT_ARRAY_EL);
		if (JitStats.detail) JitStats.count("sj_put_array_el of", JitStats.slot(base + objSlot) + "[" + JitStats.slot(base + keySlot) + "] = " + JitStats.slot(base + valSlot));
		if (putQuick(Slots.refs, base, objSlot, keySlot, valSlot)) return;
		if (JitStats.on && !made(meta)) JitStats.count("Frames made for", "sj_put_array_el");
		putSlow(frameAt(meta), objSlot, keySlot, valSlot, pc);
	}

	public static function hjPutArrayEl(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.PUT_ARRAY_EL);
		if (!putQuick(f.S, f.base, objSlot, keySlot, valSlot)) putSlow(f, objSlot, keySlot, valSlot, pc);
	}

	static function putSlow(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + (objSlot < f.c.code.localCount ? valSlot : objSlot);
		var ov:Dynamic = boxSlot(f, objSlot), kv:Dynamic = boxSlot(f, keySlot), vv:Dynamic = boxSlot(f, valSlot);
		if (f.c.code.strict) Lib.put(ov, kv, vv) else Run.jitSloppyPut(ov, kv, vv);
	}

	// o[k] = v that runs no code and throws nothing (a new key where nothing above takes it): false where not
	static function putQuick(S:Refs, base:Int, objSlot:Int, keySlot:Int, valSlot:Int):Bool {
		var oi = base + objSlot, ki = base + keySlot, vi = base + valSlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = S[oi];
			if (Slots.tags[ki]) {
				if (Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (Slots.tags[vi]) {
								var nv = Slots.nums[vi];
								if (idx < a.nums.length) {
									a.nums[idx] = nv;
									return true;
								}
								if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
									a.nums.push(nv);
									a.length = a.nums.length;
									return true;
								}
							} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items = [Run.boxAt(S, Slots.nums, Slots.tags, vi)];
								a.length = 1;
								return true;
							}
						} else {
							if (idx < a.items.length && (!Lib.same(a.items[idx], Lib.hole) || a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto())) {
								a.items[idx] = Run.boxAt(S, Slots.nums, Slots.tags, vi);
								return true;
							}
							if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items.push(Run.boxAt(S, Slots.nums, Slots.tags, vi));
								if (idx >= a.length) a.length = idx + 1;
								return true;
							}
						}
					}
				} else if (Slots.tags[vi] && Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							TypedArrays.write(ta, idx, Slots.nums[vi]);
							return true;
						}
					}
				} else if (Std.isOfType(o, JsObject)) {
					var obj:JsObject = cast o;
					var fi = Slots.nums[ki], idx = Std.int(fi);
					if (idx >= 0 && fi == idx && idx < 1024 && obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
						var key = Lib.intKey(idx);
						var s = obj.shape, slot = s.slotOf(key);
						if (slot >= 0) {
							if (s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
								obj.setSlot(slot, Run.boxAt(S, Slots.nums, Slots.tags, vi));
								return true;
							}
						} else if (obj.extensible && s.layout == null) {
							var p = obj.proto;
							if (p == null || p == Builtins.ObjectProto && p.proto == null && p.shape.slotOf(key) < 0) {
								obj.add(key, Run.boxAt(S, Slots.nums, Slots.tags, vi), 0, Shapes.KEYED, true);
								return true;
							}
						}
					}
				}
			} else if (Std.isOfType(o, JsObject) && Kind.string(S[ki])) {
				var obj:JsObject = cast o;
				if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
					var s = obj.shape;
					var slot = s.slotOf(cast S[ki]);
					if (slot >= 0) {
						if (s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
							obj.setSlot(slot, Run.boxAt(S, Slots.nums, Slots.tags, vi));
							return true;
						}
					} else if (obj.extensible && s.layout == null) {
						// (a new one: none above it takes the write)
						var p = obj.proto;
						if (p == null || p == Builtins.ObjectProto && p.proto == null && p.shape.slotOf(cast S[ki]) < 0) {
							obj.add(cast S[ki], Run.boxAt(S, Slots.nums, Slots.tags, vi), 0, Shapes.KEYED, true);
							if (obj.shape.parent == s && !s.dict) added(s, cast S[ki], obj.shape);
							return true;
						}
					}
				}
			}
		}
		return false;
	}

	// (a transition a keyed put took, for stubPutArrayEl's next ones)
	static function added(s:Shape, k:String, next:Shape):Void {
		var h = Str.strHash(k), i = ((h ^ (s.id * 31) ^ (h >>> 13)) & (ADDS - 1)) << 2;
		adds[i] = s;
		adds[i + 1] = k;
		adds[i + 2] = next;
	}

	@:keep @:hxmc.export("sj_get_length")
	static function hjGetLength(f:Frame, objSlot:Int, ci:Int, dstSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.GET_LENGTH);
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var oi = f.base + objSlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = f.S[oi];
			if (Std.isOfType(o, StrRope)) {
				storeNum(f, dstSlot, (cast o : StrRope).len);
				return;
			}
			if (Std.isOfType(o, JsTypedArray)) {
				var ta:JsTypedArray = cast o;
				if (ta.shape == Shapes.typed && ta.proto != null && Run.jitCleanArrayProto()) {
					storeNum(f, dstSlot, ta.length());
					return;
				}
			}
		}
		var lv:Dynamic = Sites.get(boxSlot(f, objSlot), Run.jitEnsureSite(f.c.code.consts, ci));
		storeSlot(f, dstSlot, lv);
	}

	// The Frame of the function running at `meta` (the entry X23 points to), made with its callers' not yet made, as
	// the calls would have made them: Run.frames' next, Run.top, depth and activeDepth as the interpreter has them in it
	@:keep @:hxmc.export("sj_frame")
	static function hjFrame(meta:Ptr):Frame {
		JitStats.hit(JitStats.FRAME);
		var at = meta, n = 0;
		while (Mem.getPtr(at, 0).isNull()) {
			at = at.add(-META);
			n++;
		}
		var f:Frame = Mem.getRef(at, 0);
		var frames = Run.jitFrames(), d = Run.depth, u = Lib.undef();
		while (n-- > 0) {
			at = at.add(META);
			var w = Mem.getI32(at, 40);
			f.pc = w >>> 20;
			f.sp = f.base + ((w >> 10) & 1023);
			var fn:JsFunction = Mem.getRef(at, 32);
			var c = fn.code, b = c.code, base = f.base + (w & 1023);
			var nf = frames[d];
			if (nf == null) {
				frames[d] = nf = new Frame();
				nf.depth = d;
			}
			nf.set(fn, c, base, selfAt(at), newTargetAt(at), null);
			nf.S = f.S;
			nf.savedTop = Run.top;
			if (nf.caller != f) nf.caller = f;
			Run.top = base + b.localCount + b.maxStack;
			Run.activeDepth = d++;
			Run.depth = d;
			Mem.setRef(at, 0, nf);
			if (JitStats.on) JitStats.framesMade++;
			f = nf;
		}
		return f;
	}

	// (stubCall's for a function that keeps its arguments: its Frame, with them as given)
	@:keep @:hxmc.export("sj_enter_args")
	static function enterArgs(meta:Ptr, argc:Int):Void {
		var f = hjFrame(meta);
		f.args = Run.slice(Slots.refs, Slots.nums, Slots.tags, f.base, argc);
	}

	// (a call run without a Frame: the function where stubCallCtor marked a construction, else undefined)
	// (a construction's: fn, or for a derived class the meta entry's self, which its `this` does not need)
	static function newTargetAt(meta:Ptr):Dynamic {
		if (Mem.getI32(meta, 44) & 1 == 0) return Lib.undef();
		var fn:JsFunction = Mem.getRef(meta, 32);
		return fn.kind == JsFunction.DERIVED ? Mem.getRef(meta, 24) : fn;
	}

	static function selfAt(meta:Ptr):Dynamic
		return Mem.getI32(meta, 44) & 1 != 0 && (Mem.getRef(meta, 32) : JsFunction).kind == JsFunction.DERIVED ? Lib.undef() : Mem.getRef(meta, 24);

	static function readsNewTarget(b:Code):Bool {
		var code = b.code, pc = 0;
		while (pc < code.length) {
			var op = code[pc];
			if (op == Op.special_object && code[pc + 1] == Special.NEW_TARGET) return true;
			pc += 1 + Op.SIZE[op];
		}
		return false;
	}

	// (a call's Frame made: its meta entry's)
	static inline function made(meta:Ptr):Bool
		return !Mem.getPtr(meta, 0).isNull();

	// the Frame of the function running at `meta`, made (and its callers') where it is not yet
	static inline function frameAt(meta:Ptr):Frame
		return made(meta) ? Mem.getRef(meta, 0) : hjFrame(meta);

	// the running function's closure, its Frame made or not
	static inline function closureAt(meta:Ptr):Closure {
		var f:Frame = Mem.getRef(meta, 0);
		return f != null ? f.c : (Mem.getRef(meta, 32) : JsFunction).code;
	}

	// (JitStats: the callee at argStart - 1 counted, and its name, before the call puts its value there)
	static function callee(argStart:Int, method:Bool):Null<String> {
		var S = Slots.refs, i = argStart - 1;
		if (Slots.tags[i] || !Std.isOfType(S[i], JsFunction)) return null;
		var fn:JsFunction = S[i], self:Dynamic = method ? Run.boxAt(S, Slots.nums, Slots.tags, argStart - 2) : null;
		fn = fn.boundFn ?? fn;
		JitStats.callee(self, fn, method);
		var name = JitStats.calleeName(self, fn, method);
		// (fn.call's: the function it calls)
		if (method && fn.fast == Run.CALL && Std.isOfType(self, JsFunction)) {
			var target:JsFunction = self;
			name += " of " + JitStats.calleeName(Slots.tags[argStart] ? null : S[argStart], target.boundFn ?? target, true);
		}
		return name;
	}

	static function calleeStats(meta:Ptr, name:Null<String>, frameless:Bool):Void {
		if (name == null) return;
		if (frameless) JitStats.count("calls run without a Frame", name);
		else if (!made(meta)) JitStats.count("Frames made for calls to", name);
	}

	// (a call's slow path: a native that needs no Frame runs without one)
	@:keep @:hxmc.export("sj_call")
	static function hjCall(meta:Ptr, argc:Int, argStartSlot:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.CALL);
		var name = JitStats.on ? callee(base + argStartSlot, false) : null;
		var frameless = Run.jitCallFrameless(argc, base + argStartSlot, false);
		if (JitStats.on) calleeStats(meta, name, frameless);
		if (frameless) return;
		var f = frameAt(meta);
		f.pc = pc;
		f.sp = f.base + argStartSlot - 1;
		Run.jitSlotsCall(f, argc, f.base + argStartSlot, pc, false);
	}

	@:keep @:hxmc.export("sj_map")
	static function hjMap(meta:Ptr, argc:Int, argStartSlot:Int, pc:Int, base:Int):Void {
		if (Run.jitMap(argc, base + argStartSlot)) return;
		hjCallMethod(meta, argc, argStartSlot, pc, base);
	}

	@:keep @:hxmc.export("sj_call_method")
	static function hjCallMethod(meta:Ptr, argc:Int, argStartSlot:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.CALL_METHOD);
		var name = JitStats.on ? callee(base + argStartSlot, true) : null;
		var frameless = Run.jitCallFrameless(argc, base + argStartSlot, true);
		if (JitStats.on) calleeStats(meta, name, frameless);
		if (frameless) return;
		var f = frameAt(meta);
		f.pc = pc;
		f.sp = f.base + argStartSlot - 2;
		Run.jitSlotsCall(f, argc, f.base + argStartSlot, pc, true);
	}

	// (stubCallCtor's slow path: sj_call_ctor's, from a meta entry)
	@:keep @:hxmc.export("sj_call_ctor_nf")
	static function hjCallCtorNf(meta:Ptr, argc:Int, argStartSlot:Int, pc:Int, base:Int):Void {
		hjCallCtor(frameAt(meta), argc, argStartSlot, pc);
	}

	@:keep @:hxmc.export("sj_call_ctor")
	static function hjCallCtor(f:Frame, argc:Int, argStartSlot:Int, pc:Int):Void {
		JitStats.hit(JitStats.CALL_CTOR);
		f.pc = pc;
		f.sp = f.base + argStartSlot - 2;
		Run.jitSlotsCallCtor(f, argc, f.base + argStartSlot, pc);
	}

	@:keep @:hxmc.export("sj_binop")
	static function hjBinOpNf(meta:Ptr, op:Int, sa:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.BINOP);
		if (JitStats.detail) JitStats.count("sj_binop of", JitStats.op(op) + " " + JitStats.slot(base + sa) + ", " + JitStats.slot(base + sa + 1));
		if (quietBinop(op, base + sa)) {
			binop(Slots.refs, base + sa, op, false);
			return;
		}
		if (JitStats.on && !made(meta)) JitStats.count("Frames made for", "sj_binop");
		var f = frameAt(meta);
		f.pc = pc;
		f.sp = f.base + sa + 2;
		binop(f.S, f.base + sa, op, f.c.code.strict);
	}

	public static function hjBinOp(f:Frame, op:Int, sa:Int, pc:Int):Void {
		JitStats.hit(JitStats.BINOP);
		f.pc = pc;
		f.sp = f.base + sa + 2;
		binop(f.S, f.base + sa, op, f.c.code.strict);
	}

	// (a value an operator converts without running code or throwing, a string's length, -1 another)
	static function quietLength(i:Int):Int {
		if (Slots.tags[i]) return 32;
		var v:Dynamic = Slots.refs[i];
		return Kind.string(v) ? (v : String).length : Std.isOfType(v, StrRope) ? (v : StrRope).len
			: v == null || Kind.bool(v) || Kind.number(v) || Lib.same(v, Lib.undef()) ? 32 : -1;
	}

	// an operator of the two values at i that runs no code and throws nothing: === of any, others of primitives (a
	// string no longer than one may be)
	static function quietBinop(op:Int, i:Int):Bool {
		if (op == Op.strict_eq || op == Op.strict_neq) return true;
		if (op == Op.instanceof_ || op == Op.in_ || op == Op.delete_) return false;
		var a = quietLength(i), b = quietLength(i + 1);
		return a >= 0 && b >= 0 && a + b < 1 << 28;
	}

	static function binop(S:Refs, ia:Int, op:Int, strict:Bool):Void {
		var N = Slots.nums, T = Slots.tags, ib = ia + 1;
		switch op {
			case Op.add:
				var rv:Dynamic = StrRope.addSlots(S[ia], T[ia], N[ia], S[ib], T[ib], N[ib]);
				if (rv != null) {
					storeRefAt(S, ia, rv);
				} else {
					rv = Seed.add(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
					storeSlotAt(S, ia, rv);
				}
			case Op.mod:
				if (T[ia] && T[ib]) {
					storeNumAt(ia, N[ia] % N[ib]);
				} else {
					var rv:Dynamic = Operators.binary(op, Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
					storeSlotAt(S, ia, rv);
				}
			case Op.sub | Op.mul | Op.div | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
				// (a boolean as the number it is: `found | 0`)
				inline function plain(i:Int):Bool return T[i] || Kind.bool(S[i]);
				inline function num(i:Int):Float {
					if (T[i]) return N[i];
					var b:Bool = S[i];
					return b ? 1 : 0;
				}
				if (plain(ia) && plain(ib)) storeNumAt(ia, Operators.number(op, num(ia), num(ib)));
				else storeSlotAt(S, ia, Operators.binary(op, Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
			case Op.lt:
				var r = T[ia] && T[ib] ? N[ia] < N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), "<");
				storeRefAt(S, ia, r);
			case Op.lte:
				var r = T[ia] && T[ib] ? N[ia] <= N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), "<=");
				storeRefAt(S, ia, r);
			case Op.gt:
				var r = T[ia] && T[ib] ? N[ia] > N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), ">");
				storeRefAt(S, ia, r);
			case Op.gte:
				var r = T[ia] && T[ib] ? N[ia] >= N[ib] : Lib.relation(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), ">=");
				storeRefAt(S, ia, r);
			case Op.eq:
				var r = T[ia] && T[ib] ? N[ia] == N[ib] : Seed.looseEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
				storeRefAt(S, ia, r);
			case Op.neq:
				var r = T[ia] && T[ib] ? N[ia] != N[ib] : !Seed.looseEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib));
				storeRefAt(S, ia, r);
			case Op.strict_eq:
				var r = T[ia] && T[ib] ? N[ia] == N[ib] : (T[ia] != T[ib] ? false : Seed.strictEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
				storeRefAt(S, ia, r);
			case Op.strict_neq:
				var r = T[ia] && T[ib] ? N[ia] != N[ib] : (T[ia] != T[ib] ? true : !Seed.strictEq(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
				storeRefAt(S, ia, r);
			case Op.instanceof_:
				storeRefAt(S, ia, Lib.instanceOf(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib)));
			case Op.in_:
				var obj:Dynamic = Run.boxAt(S, N, T, ib);
				if (!Lib.isObject(obj)) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(Run.boxAt(S, N, T, ia)) + "' in " + Seed.text(obj));
				storeRefAt(S, ia, Lib.has(obj, Lib.key(Run.boxAt(S, N, T, ia))));
			case Op.delete_:
				storeRefAt(S, ia, Run.jitDeleteProperty(Run.boxAt(S, N, T, ia), Run.boxAt(S, N, T, ib), strict));
			case _:
		}
	}

	@:keep @:hxmc.export("sj_unop")
	static function hjUnOpNf(meta:Ptr, op:Int, s:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.UNOP);
		if (JitStats.detail) JitStats.count("sj_unop of", JitStats.op(op) + " " + JitStats.slot(base + s));
		var i = base + s;
		if (op == Op.typeof_ || op == Op.lnot || op != Op.to_object && quietLength(i) >= 0) {
			unop(Slots.refs, i, op);
			return;
		}
		if (JitStats.on && !made(meta)) JitStats.count("Frames made for", "sj_unop");
		var f = frameAt(meta);
		f.pc = pc;
		f.sp = i + 1;
		unop(f.S, i, op);
	}

	static function unop(S:Refs, is:Int, op:Int):Void {
		var N = Slots.nums, T = Slots.tags;
		switch op {
			case Op.neg | Op.plus | Op.inc | Op.dec | Op.not:
				var rv:Dynamic = Operators.unary(op, Run.boxAt(S, N, T, is));
				storeSlotAt(S, is, rv);
			case Op.post_inc | Op.post_dec:
				var v:Dynamic = Operators.toNumeric(Run.boxAt(S, N, T, is));
				storeSlotAt(S, is, v);
				var r2:Dynamic = Operators.unary(op == Op.post_inc ? Op.inc : Op.dec, v);
				storeSlotAt(S, is + 1, r2);
			case Op.lnot:
				var truth = if (T[is]) {
					var x = N[is];
					x != 0 && x == x;
				} else {
					var v:Dynamic = S[is];
					Std.isOfType(v, StrRope) ? (cast v : StrRope).len > 0 : Seed.truth(v);
				}
				storeRefAt(S, is, !truth);
			case Op.typeof_:
				storeRefAt(S, is, T[is] ? "number" : (Std.isOfType(S[is], StrRope) ? "string" : Seed.typeOf(S[is])));
			case Op.to_string:
				if (!T[is] && Std.isOfType(S[is], StrRope)) return;
				var v:Dynamic = Run.boxAt(S, N, T, is);
				if (Std.isOfType(v, helder.js.Symbols.JsSymbol)) Lib.error("TypeError", "Cannot convert a Symbol value to a string");
				storeRefAt(S, is, Seed.text(v));
			case Op.to_object:
				storeRefAt(S, is, Lib.toObject(Run.boxAt(S, N, T, is)));
			case Op.to_propkey:
				storeSlotAt(S, is, Run.jitPropKey(Run.boxAt(S, N, T, is)));
			case _:
		}
	}

	@:keep @:hxmc.export("sj_cmp")
	static function hjCmp(f:Frame, kind:Int, sa:Int, sb:Int, pc:Int, sp:Int):Int {
		JitStats.hit(JitStats.CMP);
		f.sp = f.base + sp;
		f.pc = pc;
		var ia = f.base + sa, ib = f.base + sb;
		if (kind == 4 || kind == 5) {
			var ta = Slots.tags[ia], tb = Slots.tags[ib];
			var eq = if (ta && tb) Slots.nums[ia] == Slots.nums[ib] else if (ta != tb) false else Seed.strictEq(boxSlot(f, sa), boxSlot(f, sb));
			return (kind == 4 ? eq : !eq) ? 1 : 0;
		}
		var a:Dynamic = boxSlot(f, sa), b:Dynamic = boxSlot(f, sb);
		var res = switch kind {
			case 0: Lib.relation(a, b, "<");
			case 1: Lib.relation(a, b, "<=");
			case 2: Lib.relation(a, b, ">");
			case 3: Lib.relation(a, b, ">=");
			case 6: Seed.looseEq(a, b);
			case _: !Seed.looseEq(a, b);
		};
		return res ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_cmp_loc_num")
	static function hjCmpLocNum(f:Frame, loc:Int, ci:Int, kind:Int, pc:Int, sp:Int):Int {
		JitStats.hit(JitStats.CMP_LOC_NUM);
		f.sp = f.base + sp;
		f.pc = pc;
		var nv = f.c.code.numConsts[ci];
		if (kind == 4 || kind == 5) {
			var il = f.base + loc;
			var eq = Slots.tags[il] && Slots.nums[il] == nv;
			return (kind == 4 ? eq : !eq) ? 1 : 0;
		}
		var a:Dynamic = boxSlot(f, loc);
		var b:Dynamic = (nv : Dynamic);
		var res = switch kind {
			case 0: Lib.relation(a, b, "<");
			case 1: Lib.relation(a, b, "<=");
			case 2: Lib.relation(a, b, ">");
			case 3: Lib.relation(a, b, ">=");
			case 6: Seed.looseEq(a, b);
			case _: !Seed.looseEq(a, b);
		};
		return res ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_truth")
	static function hjTruth(f:Frame, slot:Int):Int {
		JitStats.hit(JitStats.TRUTH);
		var i = f.base + slot;
		if (Slots.tags[i]) {
			var x = Slots.nums[i];
			return x != 0 && x == x ? 1 : 0;
		}
		var v:Dynamic = f.S[i];
		if (Std.isOfType(v, StrRope)) return (cast v : StrRope).len > 0 ? 1 : 0;
		return Seed.truth(v) ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_loc_slow")
	static function hjLocSlow(f:Frame, kind:Int, a:Int, b:Int, dstOrPc:Int, pc:Int, sp:Int):Void {
		JitStats.hit(JitStats.LOC_SLOW);
		f.sp = f.base + sp;
		f.pc = pc;
		switch kind {
			case 0: // inc_loc a
				var r:Dynamic = Operators.unary(Op.inc, boxSlot(f, a));
				storeSlot(f, a, r);
			case 1: // dec_loc a
				var r:Dynamic = Operators.unary(Op.dec, boxSlot(f, a));
				storeSlot(f, a, r);
			case 2: // add_loc_loc dst=a src=b
				var ia = f.base + a, ib = f.base + b;
				var r:Dynamic = StrRope.addSlots(f.S[ia], Slots.tags[ia], Slots.nums[ia], f.S[ib], Slots.tags[ib], Slots.nums[ib]);
				if (r != null) storeRef(f, a, r) else {
					r = Seed.add(boxSlot(f, a), boxSlot(f, b));
					storeSlot(f, a, r);
				}
			case 3: // get_loc_add_num slot=a ci=b dst=dstOrPc
				var ia = f.base + a, nv = f.c.code.numConsts[b];
				var r:Dynamic = StrRope.addSlots(f.S[ia], Slots.tags[ia], Slots.nums[ia], null, true, nv);
				if (r != null) storeRef(f, dstOrPc, r) else {
					r = Seed.add(boxSlot(f, a), (nv : Dynamic));
					storeSlot(f, dstOrPc, r);
				}
			case _: // get_loc_sub_num slot=a ci=b dst=dstOrPc
				var r:Dynamic = Operators.binary(Op.sub, boxSlot(f, a), f.c.code.numConsts[b]);
				storeSlot(f, dstOrPc, r);
		}
	}

	@:keep @:hxmc.export("sj_var_op")
	static function hjVarOp(f:Frame, op:Int, arg:Int, slot:Int, pc:Int):Void {
		JitStats.hit(JitStats.VAR_OP);
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.get_var:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], false);
				storeSlot(f, slot, gv);
			case Op.get_var_undef:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], true);
				storeSlot(f, slot, gv);
			case Op.put_var:
				Run.jitGlobalPut(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.put_var_init:
				Run.jitGlobalPutInit(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.delete_var:
				storeRef(f, slot, Run.jitDeleteVar(b.consts[arg]));
			case Op.get_var_ref_check | Op.put_var_ref_check:
				Run.jitUninitializedRef(b, arg);
			case Op.inc_var_ref:
				var r = f.c.refs[arg];
				if (r.isNum) r.n = r.n + 1.0 else Run.slowIncRef(r);
			case Op.get_cell_check | Op.put_cell_check:
				Run.jitUninitialized(b, arg);
			case _:
		}
	}

	// sj_misc's, the running function's meta entry for its Frame and `base` its base: an op that needs no Frame runs
	// without one
	@:keep @:hxmc.export("sj_misc_nf")
	static function hjMiscNf(meta:Ptr, op:Int, a0:Int, a1:Int, slot:Int, pc:Int, base:Int):Void {
		JitStats.hit(JitStats.MISC);
		if (JitStats.on) JitStats.count("sj_misc ops", JitStats.op(op));
		if (frameless(meta, op, a0, a1, base, slot)) return;
		if (JitStats.on && !made(meta)) JitStats.count("Frames made for sj_misc ops", JitStats.op(op));
		misc(frameAt(meta), op, a0, a1, slot, pc);
	}

	// an op of sj_misc's that neither throws nor runs code, its operands from `slot` on: false where it might
	static function frameless(meta:Ptr, op:Int, a0:Int, a1:Int, base:Int, slot:Int):Bool {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags, i = base + slot;
		switch op {
			case Op.fclosure:
				var c = closureAt(meta), b:Code = c.code.consts[a0];
				var fn = Run.jitClosureOf(b, c, S, base);
				if (a1 > 0) Run.jitSetName(fn, c.code.consts[a1 - 1]);
				T[i] = false;
				S[i] = fn;
				if (fnWords > 0 && closureWords > 0 && (b.jitFn == null || (b.jitFn : FnTemplate).stale())) b.jitFn = FnTemplate.of(b, c, fn);
			case Op.set_name:
				if (!T[i - 1]) Run.jitSetName(S[i - 1], closureAt(meta).code.consts[a0]);
			case Op.array_from:
				var n = a0, allNum = true;
				for (k in 0...n) if (!T[i + k]) {
					allNum = false;
					break;
				}
				var arr = if (n == 0) new JsArray(Builtins.ArrayProto, null, []) else if (allNum) {
					var an = new Array<Float>();
					an.resize(n);
					for (k in 0...n) an[k] = N[i + k];
					new JsArray(Builtins.ArrayProto, null, an);
				} else {
					var items = new Array<Dynamic>();
					items.resize(n);
					for (k in 0...n) items[k] = T[i + k] ? (N[i + k] : Dynamic) : StrRope.flattenIf(S[i + k]);
					new JsArray(Builtins.ArrayProto, items);
				}
				arr.length = n;
				T[i] = false;
				S[i] = arr;
				if (jsArrayWords > 0 && (arrayTemplate == null || arrayTemplate.proto != Builtins.ArrayProto)) {
					arrayTemplate = new JsArray(Builtins.ArrayProto, null, []);
				}
			case Op.special_object:
				if (a0 == Special.ARGUMENTS || a0 == Special.MAPPED_ARGUMENTS || a0 == Special.GIVEN_ARGUMENTS) return false;
				var f:Frame = Mem.getRef(meta, 0);
				var v:Dynamic = a0 == Special.VAR_OBJECT ? new JsObject(null)
					: a0 == Special.THIS_FUNC ? (f != null ? f.fn : Mem.getRef(meta, 32))
					: a0 == Special.NEW_TARGET ? (f != null ? f.newTarget : newTargetAt(meta))
					: closureAt(meta).home;
				T[i] = false;
				S[i] = v;
			case Op.close_loc:
				var r:Ref = cast S[base + a0];
				S[base + a0] = new Ref(r.v, r.n, r.isNum);
			case Op.get_super:
				var o:Dynamic = T[i - 1] ? null : S[i - 1];
				var obj = Std.isOfType(o, JsObject);
				if (obj && (o : JsObject).bits & JsObject.PROXY != 0) return false;
				T[i - 1] = false;
				S[i - 1] = obj ? (o : JsObject).proto : null;
			case Op.for_in_start:
				return Run.jitForInPlain(i - 1);
			// (an array's own iterator while %ArrayIteratorPrototype%.next is a data property: no code of its runs)
			case Op.for_of_start:
				var j = i - 1;
				var it:Dynamic = T[j] ? null : Lib.arrayIterator(S[j]), next:Dynamic = it == null ? null : Lib.arrayIteratorNext();
				if (next == null) return false;
				T[j] = T[j + 1] = T[j + 2] = false;
				S[j] = it;
				S[j + 1] = next;
				S[j + 2] = Run.ITER_MARK;
			case Op.for_of_next:
				return Run.jitForOfNext(i - 1, a0);
			case Op.iterator_close:
				return !T[i - 3] && Run.jitClosesNothing(S[i - 3]);
			case Op.check_ctor:
				var f:Frame = Mem.getRef(meta, 0);
				return !Lib.same(f != null ? f.newTarget : newTargetAt(meta), Lib.undef());
			case _:
				return false;
		}
		return true;
	}

	@:keep @:hxmc.export("sj_misc")
	static function hjMisc(f:Frame, op:Int, a0:Int, a1:Int, slot:Int, pc:Int):Void {
		JitStats.hit(JitStats.MISC);
		if (JitStats.on) JitStats.count("sj_misc ops", JitStats.op(op));
		misc(f, op, a0, a1, slot, pc);
	}

	static function misc(f:Frame, op:Int, a0:Int, a1:Int, slot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.object:
				storeRef(f, slot, new JsObject(Builtins.ObjectProto));
			case Op.fclosure:
				var fn = Run.jitClosure(b.consts[a0], f);
				if (a1 > 0) Run.jitSetName(fn, b.consts[a1 - 1]);
				storeRef(f, slot, fn);
			case Op.array_from:
				var n = a0;
				var base = f.base + slot;
				if (n == 0) {
					storeRef(f, slot, new JsArray(Builtins.ArrayProto, null, []));
				} else {
					var allNum = true;
					for (i in 0...n) if (!Slots.tags[base + i]) {
						allNum = false;
						break;
					}
					if (allNum) {
						var an = new Array<Float>();
						an.resize(n);
						for (i in 0...n) an[i] = Slots.nums[base + i];
						var arr = new JsArray(Builtins.ArrayProto, null, an);
						arr.length = n;
						storeRef(f, slot, arr);
					} else {
						var items = new Array<Dynamic>();
						items.resize(n);
						for (i in 0...n) items[i] = boxSlot(f, slot + i);
						var arr = new JsArray(Builtins.ArrayProto, items);
						arr.length = n;
						storeRef(f, slot, arr);
					}
				}
			case Op.define_array_el:
				Lib.defineOwn(boxSlot(f, slot - 2), Lib.key(boxSlot(f, slot - 1)), boxSlot(f, slot));
			case Op.append:
				var idx = Run.jitAppend(boxSlot(f, slot - 2), boxSlot(f, slot - 1), boxSlot(f, slot));
				storeNum(f, slot - 1, idx);
			case Op.copy_data_properties:
				var m = a0;
				Run.jitCopyDataProperties(boxSlot(f, slot - 1 - (m & 3)), boxSlot(f, slot - 1 - ((m >> 2) & 7)), boxSlot(f, slot - 1 - ((m >> 5) & 7)));
			case Op.set_name:
				Run.jitSetName(boxSlot(f, slot - 1), b.consts[a0]);
			case Op.set_name_computed:
				Run.jitSetName(boxSlot(f, slot - 1), helder.js.Symbols.functionName(Lib.key(boxSlot(f, slot - 2))));
			case Op.set_proto:
				var p:Dynamic = boxSlot(f, slot);
				if (p == null || Lib.isObject(p)) Lib.setPrototype(boxSlot(f, slot - 1), p);
			case Op.define_method:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), b.consts[a0], boxSlot(f, slot), a1);
			case Op.define_method_computed:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), boxSlot(f, slot), boxSlot(f, slot + 1), a0);
			case Op.regexp:
				storeRef(f, slot - 1, Seed.libRegExp(boxSlot(f, slot - 1), boxSlot(f, slot)));
			case Op.special_object:
				var res:Dynamic = switch a0 {
					case Special.ARGUMENTS | Special.MAPPED_ARGUMENTS | Special.GIVEN_ARGUMENTS: Run.jitArguments(f, a0);
					case Special.VAR_OBJECT: new JsObject(null);
					case Special.THIS_FUNC: f.fn;
					case Special.NEW_TARGET: f.newTarget;
					case _: f.c.home;
				};
				storeRef(f, slot, res);
			case Op.rest:
				var first = a0;
				storeRef(f, slot, Lib.array(first < f.args.length ? f.args.slice(first) : []));
			case Op.apply:
				if (a0 == 0 && Run.jitApply(f, slot, pc)) return;
				var args = Lib.toList(boxSlot(f, slot + 2));
				var r:Dynamic = a0 == 0 ? Lib.call(boxSlot(f, slot), boxSlot(f, slot + 1), args) : Lib.construct(boxSlot(f, slot), args, boxSlot(f, slot + 1));
				storeSlot(f, slot, r);
			case Op.close_loc:
				var i = f.base + a0;
				var r:Ref = cast f.S[i];
				f.S[i] = new Ref(r.v, r.n, r.isNum);
			case Op.get_array_el2:
				hjGetArrayEl(f, slot - 2, slot - 1, slot - 1, pc);
			case Op.get_array_el3:
				var o:Dynamic = boxSlot(f, slot - 2), rawK:Dynamic = boxSlot(f, slot - 1);
				if (o == null || Lib.same(o, Lib.undef())) Lib.get(o, rawK);
				var k:Dynamic = Run.jitPropKey(rawK);
				storeSlot(f, slot - 1, k);
				var av:Dynamic = Lib.get(o, k);
				storeSlot(f, slot, av);
			case Op.put_array_el_loc_num:
				var al = a0 & 1023, il = a0 >> 10, ci = a1;
				var nv = b.numConsts[ci];
				var ai = f.base + al, ii = f.base + il;
				if (Slots.tags[ii] && !Slots.tags[ai] && Std.isOfType(f.S[ai], JsArray)) {
					var a:JsArray = cast f.S[ai];
					var fi = Slots.nums[ii];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (idx < a.nums.length) {
								a.nums[idx] = nv;
								return;
							}
							if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.nums.push(nv);
								a.length = a.nums.length;
								return;
							}
						} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
							a.items[idx] = (nv : Dynamic);
							return;
						}
					}
				}
				var ov:Dynamic = boxSlot(f, al), kv:Dynamic = boxSlot(f, il);
				if (b.strict) Lib.put(ov, kv, (nv : Dynamic)) else Run.jitSloppyPut(ov, kv, (nv : Dynamic));
			case Op.for_in_start:
				Run.jitForInStart(f, slot - 1);
			case Op.for_in_next:
				Run.jitForInNext(f, slot);
			case Op.throw_:
				throw Frames.throwing(boxSlot(f, slot));
			case Op.throw_error:
				Run.jitThrowError(b.consts[a0], a1);
			case Op.get_loc_check: // TDZ error
				Run.jitUninitialized(b, a0);
			case Op.perm4 | Op.perm5 | Op.insert4 | Op.swap2 | Op.rot4l | Op.rot5l | Op.dup3:
				doStackPerm(f, op, slot);
			case _:
				Run.jitRareOp(f, op, a0, slot - 1);
		}
	}

	// o.name = v in an object literal or a class's fields, after o the value; `ci` its site: the shape before (ownShape) and after (protoShape)
	@:keep @:hxmc.export("sj_define_field")
	static function hjDefineField(f:Frame, objSlot:Int, ci:Int, pc:Int):Void {
		JitStats.hit(JitStats.DEFINE_FIELD);
		f.pc = pc;
		f.sp = f.base + objSlot + 2;
		var site:Sites.Site = cast f.c.code.consts[ci];
		var o:Dynamic = f.S[f.base + objSlot];
		if (!Slots.tags[f.base + objSlot] && Std.isOfType(o, JsObject)) {
			var obj:JsObject = cast o;
			if (obj.bits == 0 && obj.form == Form.PLAIN) {
				var s = obj.shape;
				if (s == site.ownShape) {
					obj.pushSlot(site.ownSlot, boxSlot(f, objSlot + 1));
					obj.shape = site.protoShape;
					return;
				}
				if (!s.dict && s.layout == null) {
					var slot = s.slotOf(site.key);
					if (slot < 0) {
						var next = s.with(site.key, 0, Shapes.KEYS, false);
						if (next != null) {
							site.ownShape = s;
							site.ownSlot = s.size();
							site.protoShape = next;
							obj.pushSlot(s.size(), boxSlot(f, objSlot + 1));
							obj.shape = next;
							return;
						}
					} else if (s.attrs[slot] == 0) {
						obj.setSlot(slot, boxSlot(f, objSlot + 1));
						return;
					}
				}
			}
		}
		Lib.defineOwn(boxSlot(f, objSlot), site.key, boxSlot(f, objSlot + 1));
	}

	@:keep @:hxmc.export("sj_new_cell")
	static function hjNewCell(f:Frame, slot:Int):Void {
		JitStats.hit(JitStats.NEW_CELL);
		var i = f.base + slot;
		var r = Slots.tags[i] ? new Ref(null, Slots.nums[i], true) : new Ref(f.S[i], 0, false);
		Slots.tags[i] = false;
		f.S[i] = r;
	}

	// an operation's numbers for sj_misc: its operands, and the slot it works from, `top` the first free one
	static var arg0 = 0;
	static var arg1 = 0;

	static function decode(op:Int, code:Vector<Int>, pc:Int, top:Int):Int {
		var n = Op.SIZE[op];
		arg0 = n > 0 ? code[pc] : 0;
		arg1 = n > 1 ? code[pc + 1] : 0;
		return switch op {
			case Op.define_class | Op.define_class_computed:
				arg0 = (arg0 << 1) | (arg1 & 1);
				top;
			case Op.put_array_el_loc_num:
				arg0 |= arg1 << 10;
				arg1 = code[pc + 2];
				top;
			case Op.define_method_computed: top - 2;
			case Op.array_from: top - arg0;
			case Op.apply: top - 3;
			case Op.define_array_el | Op.append | Op.set_proto | Op.regexp | Op.define_method: top - 1;
			case _: top;
		}
	}

	// one of them run for the interpreter, at pc, `top` its first free slot: the next
	public static function step(f:Frame, op:Int, pc:Int, top:Int):Int {
		var code = f.c.code.code, slot = decode(op, code, pc, top);
		misc(f, op, arg0, arg1, slot, pc + Op.SIZE[op]);
		return top + stackEffect(code, pc - 1, op);
	}

	// An operation compiled code does not have: the interpreter runs the rest of the function. (In a loop, its loops are
	// not entered from the interpreter again: each turn would be a native frame deeper.)
	@:keep @:hxmc.export("sj_exit")
	static function hjExit(f:Frame, pc:Int, slot:Int, looped:Int):Void {
		JitStats.hit(JitStats.EXIT);
		if (JitStats.on) JitStats.count("sj_exit ops (the interpreter goes on)", JitStats.op(f.c.code.code[pc]));
		f.pc = pc;
		f.sp = f.base + slot;
		if (looped != 0) f.c.code.osrState = -1;
		var v:Dynamic = Run.jitResume(f);
		storeSlot(f, f.c.code.localCount, v);
	}

	static function doStackPerm(f:Frame, op:Int, sp:Int):Void {
		switch op {
			case Op.dup3: for (i in 0...3) copySlotLocal(f, sp + i, sp - 3 + i);
			case Op.insert4:
				copySlotLocal(f, sp, sp - 1);
				move(f, sp - 1, sp - 4);
			case Op.perm4: move(f, sp - 2, sp - 4);
			case Op.perm5: move(f, sp - 2, sp - 5);
			case Op.swap2:
				move(f, sp - 4, sp - 1);
				move(f, sp - 4, sp - 1);
			case Op.rot4l: move(f, sp - 4, sp - 1);
			case _: move(f, sp - 5, sp - 1);
		}
	}

	// a slot's value to another's place, those between one nearer to where it was
	static function move(f:Frame, from:Int, to:Int):Void {
		var i = f.base + from, t = Slots.tags[i], n = t ? Slots.nums[i] : 0.0, v:Dynamic = t ? null : f.S[i];
		var d = from < to ? 1 : -1, at = from;
		while (at != to) {
			copySlotLocal(f, at, at + d);
			at += d;
		}
		i = f.base + to;
		Slots.tags[i] = t;
		if (t) Slots.nums[i] = n else f.S[i] = v;
	}


	// ---- Compiler ----

	static function isSupported(op:Int):Bool {
		return switch op {
			case Op.push_num | Op.push_const | Op.fclosure | Op.undefined | Op.null_ | Op.push_this
				| Op.push_false | Op.push_true | Op.object | Op.special_object | Op.rest
				| Op.drop | Op.nip | Op.nip1 | Op.dup | Op.dup1 | Op.dup2 | Op.dup3
				| Op.insert2 | Op.insert3 | Op.insert4 | Op.perm3 | Op.perm4 | Op.perm5
				| Op.swap | Op.swap2 | Op.rot3l | Op.rot3r | Op.rot4l | Op.rot5l
				| Op.call | Op.call_method | Op.call_constructor | Op.array_from | Op.apply
				| Op.return_ | Op.return_undef | Op.throw_ | Op.throw_error | Op.regexp
				| Op.get_var_undef | Op.get_var | Op.put_var | Op.put_var_init | Op.delete_var
				| Op.get_field | Op.get_field2 | Op.put_field
				| Op.get_array_el | Op.get_array_el2 | Op.get_array_el3 | Op.put_array_el
				| Op.define_field | Op.set_name | Op.set_name_computed | Op.set_proto
				| Op.define_array_el | Op.append | Op.copy_data_properties
				| Op.define_method | Op.define_method_computed
				| Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized
				| Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.get_cell | Op.put_cell | Op.set_cell
				| Op.get_cell_check | Op.put_cell_check | Op.put_cell_check_init
				| Op.new_cell | Op.close_loc
				| Op.get_var_ref | Op.put_var_ref | Op.set_var_ref
				| Op.get_var_ref_check | Op.put_var_ref_check | Op.put_var_ref_check_init
				| Op.if_false | Op.if_true | Op.goto_
				| Op.to_object | Op.to_propkey | Op.to_string
				| Op.for_in_start | Op.for_in_next
				| Op.neg | Op.plus | Op.dec | Op.inc | Op.post_dec | Op.post_inc | Op.not | Op.lnot
				| Op.typeof_ | Op.delete_
				| Op.mul | Op.div | Op.mod | Op.add | Op.sub | Op.pow
				| Op.shl | Op.sar | Op.shr | Op.and | Op.xor | Op.or
				| Op.lt | Op.lte | Op.gt | Op.gte | Op.instanceof_ | Op.in_
				| Op.eq | Op.neq | Op.strict_eq | Op.strict_neq
				| Op.is_undefined_or_null | Op.is_undefined | Op.is_null
				| Op.nop | Op.line_num
				| Op.get_length | Op.cmp_jump
				| Op.inc_loc | Op.dec_loc | Op.inc_var_ref | Op.add_loc_loc
				| Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump
				| Op.get_loc_sub_num | Op.get_loc_add_num
				| Op.get_loc_array_el | Op.put_array_el_loc_num
				| Op.get_loc_field | Op.get_loc_length | Op.get_this_field
				| Op.catch_ | Op.nip_catch | Op.gosub | Op.ret
				| Op.for_of_start | Op.for_of_next | Op.iterator_close
				| Op.check_ctor | Op.check_ctor_return | Op.init_ctor
				| Op.get_super | Op.get_super_value | Op.set_home_object
				| Op.get_private_field | Op.put_private_field | Op.define_private_field
				| Op.add_brand | Op.check_brand | Op.define_class | Op.define_class_computed | Op.private_symbol:
				true;
			case _:
				false;
		}
	}

	static function typeofKnown(name:String):Bool
		return switch name {
			case "number" | "string" | "undefined" | "boolean" | "function" | "object": true;
			case _: false;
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

	static inline function stackEffect(code:Vector<Int>, pc:Int, op:Int):Int {
		return switch op {
			case Op.call: -code[pc + 1];
			case Op.call_method | Op.call_constructor: -code[pc + 1] - 1;
			case Op.array_from: 1 - code[pc + 1];
			case _: Op.STACK[op];
		};
	}

	public static function compile(b:Code):Null<SlotsCompiled> {
		if (!JitTrace.on()) return compileIn(b);
		var t0 = JitTrace.now(), made = compiledCount;
		rejected = null;
		var comp = compileIn(b);
		if (comp == null) JitTrace.reject(b, "slots", rejected ?? "no code")
		else JitTrace.slots(b, compiledCount == made, JitTrace.now() - t0);
		return comp;
	}

	static function compileIn(b:Code):Null<SlotsCompiled> {
		if (!Jit.enabled || !enabled || !init()) return null;
		if (b.funcKind != FuncKind.NORMAL) return reject("not a plain function");
		var code = b.code;
		if (code == null || code.length == 0) return null;
		if (code.length > MAX_BC_LEN) return reject("code too long");
		var lc = b.localCount;
		if (lc + b.maxStack >= MAX_SLOTS) return reject("too many slots");

		var t = find(b);
		if (t == null) {
			t = build(b);
			if (t == null) return reject(rejected ?? "no code");
			rejected = null;
			var h = hash(b.code);
			if (templates.exists(h)) templates.get(h).push(t) else templates.set(h, [t]);
			compiledCount++;
		}
		return instance(b, t);
	}

	static final templates = new Map<Int, Array<Template>>();
	// (why build made none: JitStats)
	static var rejected:Null<String> = null;

	static function reject(why:String):Null<SlotsCompiled> {
		rejected = why;
		if (JitStats.on) JitStats.count("slots rejects (attempts)", why);
		return null;
	}

	static function hash(code:Vector<Int>):Int {
		var h = code.length;
		for (i in 0...code.length) h = h * 31 + code[i];
		return h;
	}

	static function find(b:Code):Null<Template> {
		var known = templates.get(hash(b.code));
		if (known != null) for (t in known) if (t.fits(b)) return t;
		return null;
	}

	public static function compiledBefore(b:Code):Null<SlotsCompiled> {
		if (!enabled || !initialized || !available || b.funcKind != FuncKind.NORMAL || b.code.length > MAX_BC_LEN) return null;
		// (a copy's: compiled where it was run before, and not looked for where it was not)
		var t:Template = b.origin == null ? find(b) : b.origin.jitEntry;
		if (t == null) return null;
		var t0 = JitTrace.on() ? JitTrace.now() : 0.0;
		var comp = instance(b, t);
		if (comp != null && JitTrace.on()) JitTrace.slots(b, true, JitTrace.now() - t0);
		return comp;
	}

	// b's own of it: its numbers off the heap (they never move), its constants' sites, its counts for the call stubs
	static function instance(b:Code, t:Template):Null<SlotsCompiled> {
		var numConsts = b.numConsts, n = numConsts != null ? numConsts.length : 0;
		var info = JitMem.allocOffHeap(56 + n * 8);
		if (info.isNull()) return null;
		var nums = info.add(56);
		for (i in 0...n) Mem.setF64(nums, i * 8, numConsts[i]);
		for (ci in t.sites) Run.jitEnsureSite(b.consts, ci);
		if (t.defines.length > 0) {
			var all = new Vector<Dynamic>(t.consts + t.defines.length);
			Vector.blit(b.consts, 0, all, 0, t.consts);
			for (i in 0...t.defines.length) all[t.consts + i] = new Sites.Site(b.consts[t.defines[i]]);
			b.consts = all;
		}
		if (b.origin != null) b.origin.jitEntry = t;
		Mem.setPtr(info, 0, t.entry);
		Mem.setPtr(info, 8, nums);
		Mem.setI32(info, 16, b.argCount);
		Mem.setI32(info, 20, b.localCount);
		Mem.setI32(info, 24, b.localCount + b.maxStack);
		Mem.setI32(info, 28, (b.needArgs ? 1 : 0) | ((b.strict || b.isArrow) ? 2 : 0) | (b.isClassConstructor ? 4 : 0)
			| (readsNewTarget(b) ? 32 : 0));
		Mem.setI32(info, 36, 0);
		Mem.setPtr(info, 40, Ptr.nil());
		Mem.setPtr(info, 48, Ptr.nil());
		var hasLoop = codeHasLoop(b);
		var e = MirJit.enabled ? t.mirFor(b) : null;
		var wantMir = e != null && (!e.tried || e.pending) && (hasLoop || (MirJit.async && !specializeEnabled && b.code.length >= 6 && b.code.length <= (MirJit.bodies ? 2048 : 256)));
		var wantSpec = specializeEnabled && t.sites.length > 0;
		Mem.setI32(info, 32, wantMir ? (hasLoop ? mirLoopBudget : mirCallBudget) : (wantSpec ? specializeThreshold * CALL_UNITS : 0));
		var sc = new SlotsCompiled(info, t.enterFromHaxe, t.osrPcs, t.osrAddrs, t.osrHeights);
		sc.mirEntry = e;
		if (e != null && e.mir != null) {
			attachMir(sc, e.mir, hasLoop);
			sc.specialized = true;
		} else if (!wantMir && !wantSpec) {
			sc.specialized = true;
		}
		return sc;
	}

	public static function codeHasLoop(b:Code):Bool {
		var p = 0, code = b.code, back = false;
		while (p < code.length) {
			var op = code[p];
			if (op == Op.catch_ || op == Op.gosub || op == Op.ret || op >= Op.with_get_var && op <= Op.with_get_ref) return true;
			var t = jumpTarget(code, p);
			if (t >= 0 && t <= p) back = true;
			p += 1 + Op.SIZE[op];
		}
		return back && cycles(code);
	}

	static function jumpTarget(code:haxe.ds.Vector<Int>, p:Int):Int
		return switch code[p] {
			case Op.goto_ | Op.if_false | Op.if_true: code[p + 1];
			case Op.cmp_jump: code[p + 3];
			case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: code[p + 5];
			case _: -1;
		}

	// (a jump back is no loop where nothing after its target leads to it again: destructuring's `const {a} = b`
	// parses the pattern before b and jumps back to it)
	static function cycles(code:haxe.ds.Vector<Int>):Bool {
		var len = code.length;
		// (0 unseen, 1 on the path, 2 done)
		var state = new haxe.ds.Vector<Int>(len + 1), stack:Array<Int> = [0], next:Array<Int> = [0];
		for (i in 0...len + 1) state[i] = 0;
		state[0] = 1;
		while (stack.length > 0) {
			var p = stack[stack.length - 1], k = next[next.length - 1]++;
			var op = code[p], after = p + 1 + Op.SIZE[op], t = jumpTarget(code, p);
			var to = switch op {
				case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error: -1;
				case Op.goto_: k == 0 ? t : -1;
				case _: k == 0 ? after : k == 1 && t >= 0 ? t : -1;
			}
			if (to < 0) {
				state[p] = 2;
				stack.pop();
				next.pop();
				continue;
			}
			if (to >= len) continue;
			if (state[to] == 1) return true;
			if (state[to] == 0) {
				state[to] = 1;
				stack.push(to);
				next.push(0);
			}
		}
		return false;
	}

	// Tier-up a hot SlotsJit function to unified hxmc MIR Tier-2 (for loops) or feedback-baked SlotsJit.
	public static function maybeSpecialize(b:Code):Void {
		if (!enabled || !available) return;
		var comp:SlotsCompiled = cast b.jitEntry;
		if (comp != null && comp.mir != null && Mem.getI32(comp.info, 28) & 24 == 0 && Mem.getI32(comp.info, 36) >= 8) dropLeaf(b, comp);
		if (comp == null || comp.specialized) return;
		var bud = Mem.getI32(comp.info, 32);
		if (bud > CALL_UNITS) return;
		comp.specialized = true;
		Mem.setI32(comp.info, 32, 0);
		if (MirJit.enabled && (codeHasLoop(b) || !specializeEnabled)) {
			if (tryTierUpMir(b)) return;
			var e:Null<MirEntry> = comp.mirEntry;
			if (e != null && e.pending) {
				comp.specialized = false;
				Mem.setI32(comp.info, 32, 16 * CALL_UNITS);
				return;
			}
		}
		if (!specializeEnabled) return;
		var consts = b.consts;
		if (consts == null) return;
		var warm = false;
		for (i in 0...consts.length) {
			var c:Dynamic = consts[i];
			if (Std.isOfType(c, Sites.Site)) {
				var s:Sites.Site = cast c;
				if (s.ownShape != Shapes.none && !s.ownShape.dict) {
					warm = true;
					break;
				}
				for (f in s.found) {
					if ((f.kind == Sites.Found.OWN || f.kind == Sites.Found.SET) && !f.shape.dict) {
						warm = true;
						break;
					}
				}
				if (warm) break;
			}
		}
		if (!warm) return;
		var specT = build(b, false, b);
		if (specT == null || specT.entry.isNull()) return;
		Mem.setPtr(comp.info, 0, specT.entry);
		comp.osrAddrs = specT.osrAddrs;
		specializedCount++;
	}

	static function build(b:Code, far = false, spec:Null<Code> = null):Null<Template> {
		var code = b.code, lc = b.localCount, t = new Template(b);
		// Pass 1: verify all ops supported + compute exact static sp at every reachable PC
		var len = code.length;
		var spAt = spAtBuf;
		var labelAt = labelAtBuf;
		var work = workBuf;
		var backTargets = backBuf;
		spAt.resize(len);
		labelAt.resize(len);
		for (i in 0...len) {
			spAt[i] = -1;
			labelAt[i] = -1;
		}
		work.resize(0);
		backTargets.resize(0);
		work.push(0);
		spAt[0] = 0;

		var a = new Arm64();

		inline function getLabel(t:Int):Int {
			var l = labelAt[t];
			if (l < 0) {
				l = a.newLabel();
				labelAt[t] = l;
			}
			return l;
		}

		inline function recordBack(fromPc:Int, target:Int):Void {
			if (target <= fromPc && backTargets.indexOf(target) < 0) backTargets.push(target);
		}

		// the catches (and for-ofs) around each operation: the innermost's place on the stack, and the one around it
		var markAt = new Map<Int, Int>(), markPos = [-1], markOuter = [0];
		// (where finally blocks return to)
		var retSites:Array<Int> = [];
		// (each loop's first and last operation)
		var loops:Array<Int> = [];
		var nipTo = new Map<Int, Int>();
		var mark = 0;

		inline function edge(target:Int, d:Int):Bool {
			return if (target < 0 || target >= len || d < 0 || lc + d >= MAX_SLOTS) false else {
				var prev = spAt[target];
				if (prev == -1) {
					spAt[target] = d;
					if (mark != 0) markAt.set(target, mark);
					work.push(target);
					true;
				} else prev == d;
			}
		}
		inline function jump(from:Int, target:Int, d:Int):Bool {
			return if (target < 0 || target >= len) false else {
				getLabel(target);
				if (target <= from) {
					loops.push(target);
					loops.push(from);
				}
				recordBack(from, target);
				edge(target, d);
			}
		}

		var hasCalls = false;
		if (!isSupported(code[0])) {
			rejected = "starts with " + JitStats.op(code[0]);
			return null;
		}
		while (work.length > 0) {
			var p = work.pop();
			var d = spAt[p];
			var op = code[p];
			if (!isSupported(op)) {
				// (compiled code leaves here; a loop after it is entered from the interpreter)
				mark = markAt.exists(p) ? markAt.get(p) : 0;
				switch op {
					case Op.template_object | Op.put_super_value | Op.private_in | Op.import_: edge(p + 1 + Op.SIZE[op], d + Op.STACK[op]);
					case _:
				}
				continue;
			}
			if (op == Op.call || op == Op.call_method || op == Op.call_constructor || op == Op.apply) hasCalls = true;
			var next = p + 1 + Op.SIZE[op];
			var after = d + stackEffect(code, p, op);
			mark = markAt.exists(p) ? markAt.get(p) : 0;
			if (op == Op.nip_catch) {
				if (mark == 0) {
					rejected = "nip_catch out of a catch";
					return null;
				}
				after = markPos[mark] + 1;
				nipTo.set(p, after - 1);
			}
			while (markPos[mark] >= after) mark = markOuter[mark];
			if (op == Op.catch_ || op == Op.for_of_start) {
				markPos.push(after - 1);
				markOuter.push(mark);
				mark = markPos.length - 1;
			}
			var ok = switch op {
				case Op.return_ | Op.return_undef | Op.throw_ | Op.throw_error | Op.ret: true;
				case Op.goto_: jump(p, code[p + 1], after);
				case Op.if_false | Op.if_true: jump(p, code[p + 1], after) && edge(next, after);
				case Op.cmp_jump: jump(p, code[p + 3], after) && edge(next, after);
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump: jump(p, code[p + 5], after) && edge(next, after);
				case Op.gosub:
					if (retSites.indexOf(next) < 0) retSites.push(next);
					getLabel(next);
					jump(p, code[p + 1], d + 1) && edge(next, d);
				case _: next >= len || edge(next, after);
			}
			if (!ok) {
				rejected = "stack heights differ at a join";
				return null;
			}
		}
		// (TBZ reaches 8191 instructions: a slow path may be further in a long function)
		a.far = far || len > 600;

		// The property names' constants (Site objects from the start: compiled code reads them without asking),
		// and those of object literals, whose sites come after the function's constants
		var consts = b.consts;
		var p = 0;
		while (p < len) {
			var op = code[p];
			if (spAt[p] >= 0) switch op {
				case Op.get_field | Op.get_field2 | Op.put_field | Op.get_this_field | Op.get_length:
					t.sites.push(code[p + 1]);
				case Op.get_loc_field | Op.get_loc_length:
					t.sites.push(code[p + 2]);
				case Op.define_field:
					t.defines.push(code[p + 1]);
				case _:
			}
			p += 1 + Op.SIZE[op];
		}
		var defineSite = spec != null ? t.consts - t.defines.length : t.consts;

		inline function isIf(at:Int):Bool return at < len && (code[at] == Op.if_false || code[at] == Op.if_true);
		// a && b, a || b: where a jump of a value kept (dup, if, drop) ends up, `jt` what the value is, past the tests of it
		// there; keeps: whether the value is still asked for
		var keeps = false;
		function thread(to:Int, jt:Bool):Int {
			var same = jt ? Op.if_true : Op.if_false;
			keeps = true;
			for (_ in 0...16) {
				var dup = code[to] == Op.dup, at = dup ? to + 1 : to;
				if (!isIf(at)) break;
				if (code[at] == same) {
					to = code[at + 1];
					if (dup) continue;
				} else if (at + 3 >= len) break;
				else if (!dup) to = at + 2;
				else if (code[at + 2] == Op.drop) to = at + 3;
				else break;
				keeps = false;
				break;
			}
			return to;
		}
		p = 0;
		while (p < len) {
			if (spAt[p] >= 0 && code[p] == Op.dup && isIf(p + 1)) getLabel(thread(code[p + 2], code[p + 1] == Op.if_true));
			p += 1 + Op.SIZE[code[p]];
		}

		// Out-of-line slow stubs appended after main bytecode stream
		var slowFns:Array<() -> Void> = [];
		inline function addSlow(fn:() -> Void):Int {
			var lbl = a.newLabel();
			slowFns.push(() -> {
				a.bind(lbl);
				fn();
			});
			return lbl;
		}

		var epilogue = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueThrow = a.newLabel();

		var pc = 0, curSp = 0, litAt = -1, litCi = -1;

		// ---- Fast Entry Prologue ----
		// Entered from shared stubEnter OR directly from stubCall/stubCallMethod!
		// X19..X26 are already set up: [refs, nums, tags, numConsts, meta, rtTable, typeFlags, metaLimit].
		a.stpPre(Arm64.X29, Arm64.X30, -16);

		// Helper emitters
		inline function callRt(rtIdx:Int):Void {
			a.ldrX(Arm64.X15, Arm64.X24, rtIdx);
			a.blr(Arm64.X15);
		}
		// a stub or a runtime function called with these numbers from a register on; a runtime function of the frame (X0)
		// and these; that out of line, going on at a label
		function call(first:Int, rtIdx:Int, a1:Int, a2:Int, a3:Int, a4:Int, a5:Int, a6:Int):Void {
			a.movImm32(first, a1);
			if (a2 != NONE) a.movImm32(first + 1, a2);
			if (a3 != NONE) a.movImm32(first + 2, a3);
			if (a4 != NONE) a.movImm32(first + 3, a4);
			if (a5 != NONE) a.movImm32(first + 4, a5);
			if (a6 != NONE) a.movImm32(first + 5, a6);
			callRt(rtIdx);
		}
		// X0 = the Frame, made out of line if not yet (a stub given it makes it on its own slow path)
		function frame(stub:Bool):Void {
			a.ldrX(Arm64.X0, Arm64.X23, 0);
			if (stub) return;
			var back = a.newLabel();
			a.cbzX(Arm64.X0, addSlow(() -> {
				callRt(RT_STUB_FRAME);
				a.b(back);
			}));
			a.bind(back);
		}
		function helper(rtIdx:Int, a1:Int, a2 = NONE, a3 = NONE, a4 = NONE, a5 = NONE, a6 = NONE):Void {
			// (helpers that make the Frame only where they need it: X0 the meta entry, the running function's base after
			// the numbers)
			if (rtIdx == RT_H_MISC_NF || rtIdx == RT_H_BINOP || rtIdx == RT_H_UNOP || rtIdx == RT_STUB_ADD || rtIdx == RT_STUB_TYPEOF) {
				var n = a6 != NONE ? 6 : a5 != NONE ? 5 : a4 != NONE ? 4 : a3 != NONE ? 3 : a2 != NONE ? 2 : 1;
				a.movX(Arm64.X0, Arm64.X23);
				a.movW(Arm64.X1 + n, Arm64.X28);
				call(Arm64.X1, rtIdx, a1, a2, a3, a4, a5, a6);
				return;
			}
			frame(switch rtIdx {
				case RT_STUB_DEFINE_FIELD | RT_STUB_EQ | RT_STUB_FOR_IN_NEXT | RT_STUB_FOR_OF_NEXT | RT_STUB_CLOSURE | RT_STUB_ARRAY | RT_STUB_NEW_CELL | RT_STUB_OBJECT | RT_STUB_TRUTH: true;
				case _: false;
			});
			call(Arm64.X1, rtIdx, a1, a2, a3, a4, a5, a6);
		}
		function slowHelper(after:Int, rtIdx:Int, a1:Int, a2 = NONE, a3 = NONE, a4 = NONE, a5 = NONE, a6 = NONE):Int
			return addSlow(() -> {
				helper(rtIdx, a1, a2, a3, a4, a5, a6);
				a.b(after);
			});
		function stub0(rtIdx:Int, a1:Int, a2:Int, a3:Int, a4 = NONE):Void call(Arm64.X0, rtIdx, a1, a2, a3, a4, NONE, NONE);
		function stub1(rtIdx:Int, a1:Int, a2:Int, a3:Int, a4:Int):Void call(Arm64.X1, rtIdx, a1, a2, a3, a4, NONE, NONE);

		// to numLbl where `reg` is a boxed number, W12 then 0 for T_BOXINT, 1 for T_BOXFLOAT
		inline function emitIsNum(reg:Int, numLbl:Int):Void {
			a.ldurH(Arm64.X12, reg, -8);
			a.subXImm(Arm64.X12, Arm64.X12, Types.T_BOXINT);
			a.cmpXImm(Arm64.X12, Types.T_BOXFLOAT - Types.T_BOXINT);
			a.bCond(Arm64.COND_LS, numLbl);
		}

		// Copy slot `src` -> `dst` (branchless 6 instructions! Every Slots.refs slot holds null or valid GC ref)
		function emitCopySlot(dst:Int, src:Int):Void {
			if (dst == src) return;
			a.ldrb(Arm64.X9, Arm64.X21, src);
			a.ldrD(Arm64.D0, Arm64.X20, src);
			a.ldrX(Arm64.X10, Arm64.X19, src);
			a.strb(Arm64.X9, Arm64.X21, dst);
			a.strD(Arm64.D0, Arm64.X20, dst);
			a.strX(Arm64.X10, Arm64.X19, dst);
		}

		// Store Dynamic in `valReg` into constant slot `dst` (a boxed number unboxed; inline Float unbox when preferNum).
		function emitStoreDynConst(valReg:Int, dst:Int, preferNum:Bool = false):Void {
			if (preferNum) {
				var doneLbl = a.newLabel();
				var refLbl = addSlow(() -> {
					a.strX(valReg, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.b(doneLbl);
				});
				var intLbl = addSlow(() -> {
					a.ldrW(Arm64.X12, valReg, 0);
					a.scvtfW(Arm64.D0, Arm64.X12);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X12, 1);
					a.strb(Arm64.X12, Arm64.X21, dst);
					a.b(doneLbl);
				});
				a.cbzX(valReg, refLbl);
				a.ldurH(Arm64.X12, valReg, -8);
				a.subXImm(Arm64.X12, Arm64.X12, Types.T_BOXINT);
				a.cmpXImm(Arm64.X12, Types.T_BOXFLOAT - Types.T_BOXINT);
				a.bCond(Arm64.COND_HI, refLbl);
				a.cbzW(Arm64.X12, intLbl);
				a.ldrD(Arm64.D0, valReg, 0);
				a.strD(Arm64.D0, Arm64.X20, dst);
				a.movzX(Arm64.X12, 1);
				a.strb(Arm64.X12, Arm64.X21, dst);
				a.bind(doneLbl);
				return;
			}
			var refLbl = a.newLabel(), doneLbl = a.newLabel();
			var numLbl = addSlow(() -> {
				var intLbl = a.newLabel(), storeLbl = a.newLabel();
				a.cbzW(Arm64.X12, intLbl);
				a.ldrD(Arm64.D0, valReg, 0);
				a.b(storeLbl);
				a.bind(intLbl);
				a.ldrW(Arm64.X12, valReg, 0);
				a.scvtfW(Arm64.D0, Arm64.X12);
				a.bind(storeLbl);
				a.strD(Arm64.D0, Arm64.X20, dst);
				a.movzX(Arm64.X12, 1);
				a.strb(Arm64.X12, Arm64.X21, dst);
				a.b(doneLbl);
			});
			a.cbzX(valReg, refLbl);
			emitIsNum(valReg, numLbl);
			a.bind(refLbl);
			a.strX(valReg, Arm64.X19, dst);
			a.strb(Arm64.XZR, Arm64.X21, dst);
			a.bind(doneLbl);
		}

		function emitBool(dst:Int, rtIdx:Int):Void {
			a.ldrX(Arm64.X9, Arm64.X24, rtIdx);
			a.strX(Arm64.X9, Arm64.X19, dst);
			a.strb(Arm64.XZR, Arm64.X21, dst);
		}

		// Two numbers into D0 and D1.
		function emitTwoNums(sa:Int, sb:Int, slowLbl:Int):Void {
			a.ldrb(Arm64.X9, Arm64.X21, sa);
			a.ldrb(Arm64.X10, Arm64.X21, sb);
			a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
			a.cbzW(Arm64.X9, slowLbl);
			a.ldrD(Arm64.D0, Arm64.X20, sa);
			a.ldrD(Arm64.D1, Arm64.X20, sb);
		}

		// The value of `src` into the Ref in X10: a number with no barrier, a reference by the barrier's stub.
		function emitPutRef(src:Int):Void {
			var doneLbl = a.newLabel();
			a.ldrb(Arm64.X9, Arm64.X21, src);
			a.strb(Arm64.X9, Arm64.X10, offRefIsNum);
			var refLbl = addSlow(() -> {
				a.movX(Arm64.X0, Arm64.X10);
				a.movImm32(Arm64.X1, offRefV);
				a.ldrX(Arm64.X2, Arm64.X19, src);
				callRt(RT_STUB_SET_REF_WB);
				a.b(doneLbl);
			});
			a.cbzW(Arm64.X9, refLbl);
			a.ldrD(Arm64.D0, Arm64.X20, src);
			a.strDByte(Arm64.D0, Arm64.X10, offRefN);
			a.bind(doneLbl);
		}

		// `typeof` of the value in `s`, its answer compared to a type's name (typeofKnown's): the branches.
		function emitTypeofIs(s:Int, name:String, yes:Int, no:Int, curPc:Int):Void {
			a.ldrb(Arm64.X9, Arm64.X21, s);
			a.cbnzW(Arm64.X9, name == "number" ? yes : no);
			a.ldrX(Arm64.X9, Arm64.X19, s);
			a.cbzX(Arm64.X9, name == "object" ? yes : no);
			a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
			a.cmpX(Arm64.X9, Arm64.X10);
			a.bCond(Arm64.COND_EQ, name == "undefined" ? yes : no);
			if (name == "undefined") {
				a.b(no);
				return;
			}
			a.ldurH(Arm64.X11, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X11);
			switch name {
				case "string":
					a.tbnzX(Arm64.X10, 3, yes);
					a.movImm32(Arm64.X12, tStrRope);
					a.cmpW(Arm64.X11, Arm64.X12);
					a.bCond(Arm64.COND_EQ, yes);
				case "boolean": a.tbnzX(Arm64.X10, 6, yes);
				case "function": a.tbnzX(Arm64.X10, 2, yes);
				case "number":
					a.tbnzX(Arm64.X10, 4, yes);
					a.tbnzX(Arm64.X10, 5, yes);
				case _:
					// (a host's value is neither: asked)
					a.tbnzX(Arm64.X10, 2, no);
					a.tbnzX(Arm64.X10, 0, yes);
					a.movImm32(Arm64.X12, TF_STR | TF_BOXFLOAT | TF_BOXINT | TF_BOXBOOL);
					a.andW(Arm64.X12, Arm64.X10, Arm64.X12);
					a.cbnzW(Arm64.X12, no);
					a.movImm32(Arm64.X12, tStrRope);
					a.cmpW(Arm64.X11, Arm64.X12);
					a.bCond(Arm64.COND_EQ, no);
					a.movImm32(Arm64.X12, tSymbol);
					a.cmpW(Arm64.X11, Arm64.X12);
					a.bCond(Arm64.COND_EQ, no);
					helper(RT_H_UNOP, Op.typeof_, s, curPc);
					a.ldrX(Arm64.X9, Arm64.X19, s);
					a.ldrW(Arm64.X9, Arm64.X9, 0);
					a.cmpWImm(Arm64.X9, 6);
					// (of the answers as long as "object", the one that starts with an o)
					a.bCond(Arm64.COND_NE, no);
					a.ldrX(Arm64.X9, Arm64.X19, s);
					a.ldrb(Arm64.X9, Arm64.X9, 4);
					a.cmpWImm(Arm64.X9, 111);
					a.bCond(Arm64.COND_EQ, yes);
			}
			a.b(no);
		}

		// The branch that comes next: if, or dup, if and drop (a && b, a || b), the value then kept for where it goes (brKeeps)
		var brTrue = false, brTo = 0, brKeeps = false;
		function takeBranch():Bool {
			if (pc >= len || labelAt[pc] >= 0) return false;
			if (isIf(pc)) {
				brTrue = code[pc] == Op.if_true;
				brTo = labelAt[code[pc + 1]];
				brKeeps = false;
				pc += 2;
			} else if (code[pc] == Op.dup && isIf(pc + 1) && labelAt[pc + 1] < 0 && pc + 3 < len && code[pc + 3] == Op.drop) {
				brTrue = code[pc + 1] == Op.if_true;
				brTo = labelAt[thread(code[pc + 2], brTrue)];
				brKeeps = keeps;
				pc += 3;
			} else return false;
			litAt = -1;
			return true;
		}
		// (a branch on a Bool: where it goes, with the Bool in its slot if that is asked for)
		function takeBoolBranch(dst:Int):Bool {
			if (!takeBranch()) return false;
			if (brKeeps) {
				var to = brTo, rtIdx = brTrue ? RT_BOOL_TRUE : RT_BOOL_FALSE;
				brTo = addSlow(() -> {
					emitBool(dst, rtIdx);
					a.b(to);
				});
			}
			return true;
		}

		// The truth of the reference in `reg`: to otherLbl where it is no object, Bool or string, to numLbl (if it may be one)
		// where it is a boxed number. Clobbers X11 to X13.
		function emitTruthRef(reg:Int, jt:Bool, tgtLbl:Int, fallLbl:Int, otherLbl:Int, numLbl = -1):Void {
			var trueLbl = jt ? tgtLbl : fallLbl, falseLbl = jt ? fallLbl : tgtLbl;
			var strLbl = addSlow(() -> {
				a.tbzX(Arm64.X11, 3, otherLbl); // TF_STR
				a.ldrW(Arm64.X11, reg, 0); // String.length
				a.cbzW(Arm64.X11, falseLbl);
				a.b(trueLbl);
			});
			a.cbzX(reg, falseLbl);
			if (numLbl >= 0) emitIsNum(reg, numLbl);
			a.ldrX(Arm64.X13, Arm64.X26, 0); // undef
			a.cmpX(reg, Arm64.X13);
			a.bCond(Arm64.COND_EQ, falseLbl);
			a.ldurH(Arm64.X11, reg, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
			a.tbnzX(Arm64.X11, 0, trueLbl); // TF_JSOBJ
			a.tbzX(Arm64.X11, 6, strLbl); // TF_BOXBOOL
			a.ldrW(Arm64.X11, reg, 0);
			if (jt) a.cbnzW(Arm64.X11, tgtLbl) else a.cbzW(Arm64.X11, tgtLbl);
			a.bind(fallLbl);
		}

		// Emit inline monomorphic property read (with inline overflow!) + out-of-line stubGetField fallback.
		// `objSlot == -1` means `this` ([X23, #24]). `protoFirst == true` (for Op.get_field2 method calls) checks protoShape inline!
		// Where a branch on the value comes next (takeBranch), the value is tested where it is, and goes to its slot only if
		// it is asked for after.
		function emitGetField(objSlot:Int, ci:Int, dstSlot:Int, curPc:Int, protoFirst:Bool = false):Void {
			var contLbl = a.newLabel(), from = -1, readyLbl = a.newLabel();
			var slowNonObjLbl = addSlow(() -> {
				stub1(RT_STUB_GET_FIELD_PRIM, objSlot, ci, dstSlot, curPc);
				a.b(contLbl);
			});

			// Feedback-baked specialization: check up to 4 non-dict Shape.id immediates with exact baked byte offsets
			var bakedIds:Null<Array<Int>> = null;
			var bakedSlots:Null<Array<Int>> = null;
			var preferNum = false;
			if (spec != null && !protoFirst && ci < spec.consts.length && Std.isOfType(spec.consts[ci], Sites.Site)) {
				var site:Sites.Site = cast spec.consts[ci];
				var allNum = true;
				var found = site.found;
				var fi = found.length;
				while (--fi >= 0) {
					var f = found[fi];
					if ((f.kind == Sites.Found.OWN || f.kind == Sites.Found.SET) && !f.shape.dict) {
						var sid = f.shape.id;
						if (bakedIds == null) {
							bakedIds = [sid];
							bakedSlots = [f.slot];
							if (!f.hasNum) allNum = false;
						} else if (bakedIds.length < 4 && bakedIds.indexOf(sid) < 0) {
							bakedIds.push(sid);
							bakedSlots.push(f.slot);
							if (!f.hasNum) allNum = false;
						}
					}
				}
				if (site.ownShape != Shapes.none && !site.ownShape.dict) {
					var sid = site.ownShape.id;
					if (bakedIds == null) {
						bakedIds = [sid];
						bakedSlots = [site.ownSlot];
						allNum = false;
					} else if (bakedIds.length < 4 && bakedIds.indexOf(sid) < 0) {
						bakedIds.push(sid);
						bakedSlots.push(site.ownSlot);
						allNum = false;
					}
				}
				if (bakedIds != null) {
					preferNum = allNum;
					if (bakedIds.length >= 2) polyIcCount++;
				}
			}

			var shapeMissLbl = addSlow(() -> {
				// X9 = verified non-null JsObject; RT_STUB_GET_FIELD_MISS expects X0 = obj, X11 = Site*, X12 = obj.shape!
				a.movX(Arm64.X0, Arm64.X9);
				if (bakedIds != null) {
					a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
					if (ci <= 4095) a.ldrX(Arm64.X11, Arm64.X11, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X10);
					}
					a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
				}
				stub1(RT_STUB_GET_FIELD_MISS, objSlot, ci, dstSlot, curPc);
				a.b(contLbl);
			});

			// Hot inline fast path: JsObject + shape check + inline OR overflow slot read
			if (objSlot < 0) {
				a.ldrX(Arm64.X9, Arm64.X23, 3);
			} else {
				a.ldrb(Arm64.X9, Arm64.X21, objSlot);
				a.cbnzW(Arm64.X9, slowNonObjLbl);
				a.ldrX(Arm64.X9, Arm64.X19, objSlot);
			}
			a.cbzX(Arm64.X9, slowNonObjLbl);
			a.ldurH(Arm64.X10, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
			a.tbzX(Arm64.X10, 0, slowNonObjLbl);
			if (bakedIds != null) {
				inline function emitCmpId(sid:Int):Void {
					if (sid < 4096) a.cmpWImm(Arm64.X12, sid) else {
						a.movImm32(Arm64.X13, sid);
						a.cmpW(Arm64.X12, Arm64.X13);
					}
				}
				inline function emitLoadSlot(sl:Int):Void {
					if (sl < JsObject.INLINE) {
						a.ldrXByte(Arm64.X10, Arm64.X9, offObjS0 + sl * 8);
					} else {
						var oi = sl - JsObject.INLINE;
						a.ldrXByte(Arm64.X12, Arm64.X9, offObjSlots);
						a.ldrX(Arm64.X12, Arm64.X12, 1);
						if (oi <= 4095) a.ldrX(Arm64.X10, Arm64.X12, oi) else {
							a.movImm32(Arm64.X13, oi);
							a.ldrXIdx(Arm64.X10, Arm64.X12, Arm64.X13);
						}
					}
				}
				a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
				a.ldrWByte(Arm64.X12, Arm64.X12, offShapeId);
				var bn = bakedIds.length;
				if (bn == 1) {
					emitCmpId(bakedIds[0]);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					emitLoadSlot(bakedSlots[0]);
				} else {
					var hitLbls = [for (_ in 0...bn - 1) a.newLabel()];
					for (k in 0...bn - 1) {
						emitCmpId(bakedIds[k]);
						a.bCond(Arm64.COND_EQ, hitLbls[k]);
					}
					emitCmpId(bakedIds[bn - 1]);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					emitLoadSlot(bakedSlots[bn - 1]);
					a.b(readyLbl);
					for (k in 0...bn - 1) {
						a.bind(hitLbls[k]);
						emitLoadSlot(bakedSlots[k]);
						if (k < bn - 2) a.b(readyLbl);
					}
				}
				a.bind(readyLbl);
			} else {
				a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
				if (ci <= 4095) a.ldrX(Arm64.X11, Arm64.X11, ci) else {
					a.movImm32(Arm64.X10, ci);
					a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X10);
				}
				a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
				if (protoFirst) {
					// Method lookup (obj.method()): 95% prototype hit!
					a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
					a.cmpX(Arm64.X12, Arm64.X13);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					a.ldrXByte(Arm64.X13, Arm64.X9, offObjProto);
					a.ldrXByte(Arm64.X14, Arm64.X11, offSiteProtoObj);
					a.cmpX(Arm64.X13, Arm64.X14);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					a.ldrX(Arm64.X13, Arm64.X24, RT_SHAPES_EPOCH);
					a.ldrW(Arm64.X13, Arm64.X13, 0);
					a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoEpoch);
					a.cmpW(Arm64.X13, Arm64.X14);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoHolder);
					a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoSlot);
					from = Arm64.X13;
				} else {
					a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
					a.cmpX(Arm64.X12, Arm64.X13);
					a.bCond(Arm64.COND_NE, shapeMissLbl);
					a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
					from = Arm64.X9;
				}
				var moreLbl = addSlow(() -> {
					a.ldrXByte(Arm64.X12, from, offObjSlots);
					a.ldrX(Arm64.X12, Arm64.X12, 1);
					a.subXImm(Arm64.X10, Arm64.X14, JsObject.INLINE);
					a.ldrXIdx(Arm64.X10, Arm64.X12, Arm64.X10);
					a.b(readyLbl);
				});
				a.cmpWImm(Arm64.X14, JsObject.INLINE);
				a.bCond(Arm64.COND_CS, moreLbl);
				a.addXImm(Arm64.X12, from, offObjS0);
				a.ldrXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
				a.bind(readyLbl);
			}
			if (protoFirst || !takeBranch()) {
				emitStoreDynConst(Arm64.X10, dstSlot, preferNum);
				a.bind(contLbl);
				return;
			}
			// (the stubs': the value in its slot)
			var jt = brTrue, to = brTo, kept = brKeeps, fallLbl = a.newLabel();
			slowFns.push(() -> {
				a.bind(contLbl);
				helper(RT_STUB_TRUTH, dstSlot);
				if (jt) a.cbnzW(Arm64.X0, to) else a.cbzW(Arm64.X0, to);
				a.b(fallLbl);
			});
			var numLbl = addSlow(() -> {
				var intLbl = a.newLabel(), testLbl = a.newLabel(), zeroLbl = a.newLabel(), keepLbl = a.newLabel();
				a.cbzW(Arm64.X12, intLbl);
				a.ldrD(Arm64.D0, Arm64.X10, 0);
				a.b(testLbl);
				a.bind(intLbl);
				a.ldrW(Arm64.X12, Arm64.X10, 0);
				a.scvtfW(Arm64.D0, Arm64.X12);
				a.bind(testLbl);
				a.fcmpZero(Arm64.D0);
				a.bCond(Arm64.COND_EQ, zeroLbl);
				a.bCond(Arm64.COND_VS, zeroLbl);
				a.b(jt ? keepLbl : fallLbl);
				a.bind(zeroLbl);
				a.b(jt ? fallLbl : keepLbl);
				a.bind(keepLbl);
				if (kept) {
					a.strD(Arm64.D0, Arm64.X20, dstSlot);
					a.movzX(Arm64.X12, 1);
					a.strb(Arm64.X12, Arm64.X21, dstSlot);
				}
				a.b(to);
			});
			var outLbl = !kept ? to : addSlow(() -> {
				a.strX(Arm64.X10, Arm64.X19, dstSlot);
				a.strb(Arm64.XZR, Arm64.X21, dstSlot);
				a.b(to);
			});
			emitTruthRef(Arm64.X10, jt, outLbl, fallLbl, addSlow(() -> {
				a.strX(Arm64.X10, Arm64.X19, dstSlot);
				a.strb(Arm64.XZR, Arm64.X21, dstSlot);
				a.b(contLbl);
			}), numLbl);
		}

		// Inline monomorphic own inline-slot (<4) property write (small-int or young/old-ref without barrier),
		// falling out-of-line to RT_STUB_PUT_FIELD on miss/overflow/general-float/barrier.
		function emitPutField(objSlot:Int, valSlot:Int, ci:Int, curPc:Int):Void {
			var contLbl = a.newLabel();
			var slowLbl = addSlow(() -> {
				stub0(RT_STUB_PUT_FIELD, objSlot, valSlot, ci, curPc);
				a.b(contLbl);
			});
			var storeLbl = a.newLabel();
			// Small-int number (zero barrier!)
			var numLbl = addSlow(() -> {
				var notZeroLbl = a.newLabel();
				a.ldrD(Arm64.D0, Arm64.X20, valSlot);
				a.fcvtzsW(Arm64.X11, Arm64.D0);
				a.scvtfW(Arm64.D1, Arm64.X11);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(Arm64.COND_NE, slowLbl);
				a.cbnzW(Arm64.X11, notZeroLbl);
				a.fmovXFromD(Arm64.X12, Arm64.D0);
				a.cbnzX(Arm64.X12, slowLbl);
				a.bind(notZeroLbl);
				a.addWImm(Arm64.X12, Arm64.X11, 128);
				a.cmpWImm(Arm64.X12, 1152);
				a.bCond(Arm64.COND_CS, slowLbl);
				a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
				a.lslXImm(Arm64.X12, Arm64.X12, 4);
				a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
				a.addXImm(Arm64.X10, Arm64.X10, 8);
				a.b(storeLbl);
			});
			a.ldrb(Arm64.X9, Arm64.X21, objSlot);
			a.cbnzW(Arm64.X9, slowLbl);
			a.ldrX(Arm64.X9, Arm64.X19, objSlot);
			a.cbzX(Arm64.X9, slowLbl);
			a.ldurH(Arm64.X10, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
			a.tbzX(Arm64.X10, 0, slowLbl); // TF_JSOBJ
			var bakedPutSlot = -1;
			if (spec != null && ci < spec.consts.length && Std.isOfType(spec.consts[ci], Sites.Site)) {
				var site:Sites.Site = cast spec.consts[ci];
				if (site.ownShape != Shapes.none && !site.ownShape.dict && site.ownSlot < JsObject.INLINE) {
					bakedPutSlot = site.ownSlot;
					a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
					a.ldrWByte(Arm64.X12, Arm64.X12, offShapeId);
					var sid = site.ownShape.id;
					if (sid < 4096) a.cmpWImm(Arm64.X12, sid) else {
						a.movImm32(Arm64.X13, sid);
						a.cmpW(Arm64.X12, Arm64.X13);
					}
					a.bCond(Arm64.COND_NE, slowLbl);
				}
			}
			if (bakedPutSlot < 0) {
				a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
				if (ci <= 4095) a.ldrX(Arm64.X11, Arm64.X11, ci) else {
					a.movImm32(Arm64.X10, ci);
					a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X10);
				}
				a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
				a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
				a.cmpX(Arm64.X12, Arm64.X13);
				a.bCond(Arm64.COND_NE, slowLbl);
				a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
				a.cmpWImm(Arm64.X14, JsObject.INLINE);
				a.bCond(Arm64.COND_CS, slowLbl);
			}
			a.ldrb(Arm64.X10, Arm64.X21, valSlot);
			a.cbnzW(Arm64.X10, numLbl);
			// Ref value: guard StrRope + write-barrier skip (val not young || obj young)
			a.ldrX(Arm64.X10, Arm64.X19, valSlot);
			a.cbzX(Arm64.X10, storeLbl);
			a.ldurH(Arm64.X11, Arm64.X10, -8);
			a.movImm32(Arm64.X12, tStrRope);
			a.cmpW(Arm64.X11, Arm64.X12);
			a.bCond(Arm64.COND_EQ, slowLbl);
			a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
			a.ldrX(Arm64.X11, Arm64.X11, 0);
			a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
			a.ldrX(Arm64.X12, Arm64.X12, 0);
			a.subX(Arm64.X12, Arm64.X12, Arm64.X11);
			a.subX(Arm64.X13, Arm64.X10, Arm64.X11);
			a.cmpX(Arm64.X13, Arm64.X12);
			a.bCond(Arm64.COND_CS, storeLbl); // val not young
			a.subX(Arm64.X13, Arm64.X9, Arm64.X11);
			a.cmpX(Arm64.X13, Arm64.X12);
			a.bCond(Arm64.COND_CS, slowLbl); // obj not young & val young -> stubPutField handles prev-check + barrier
			a.bind(storeLbl);
			if (bakedPutSlot >= 0) {
				a.strXByte(Arm64.X10, Arm64.X9, offObjS0 + bakedPutSlot * 8);
			} else {
				a.addXImm(Arm64.X12, Arm64.X9, offObjS0);
				a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
			}
			a.bind(contLbl);
		}

		// Emit inline truthiness test on `slot`, a number's out of line
		// A loop's turn spends the budget its body's length (X22 is info + 56: the budget at -24), down to 1, never
		// to 0 (off): the next call tiers up, as MirJit has no entry into a running loop
		function tick(head:Int):Void {
			var body = 1;
			for (i in 0...loops.length >> 1) if (loops[i * 2] == head && loops[i * 2 + 1] - head > body) body = loops[i * 2 + 1] - head;
			var skip = a.newLabel();
			a.ldurW(Arm64.X9, Arm64.X22, -24);
			a.cbzW(Arm64.X9, skip);
			a.subsWImm(Arm64.X9, Arm64.X9, body > 4095 ? 4095 : body);
			a.csincW(Arm64.X9, Arm64.X9, 31, Arm64.COND_GT);
			a.sturW(Arm64.X9, Arm64.X22, -24);
			a.bind(skip);
		}

		function emitTruthBranch(slot:Int, jumpWhenTrue:Bool, tgtLbl:Int):Void {
			var fallLbl = a.newLabel();
			var numLbl = addSlow(() -> {
				var zeroLbl = jumpWhenTrue ? fallLbl : tgtLbl;
				a.ldrD(Arm64.D0, Arm64.X20, slot);
				a.fcmpZero(Arm64.D0);
				a.bCond(Arm64.COND_EQ, zeroLbl);
				a.bCond(Arm64.COND_VS, zeroLbl);
				a.b(jumpWhenTrue ? tgtLbl : fallLbl);
			});
			a.ldrb(Arm64.X9, Arm64.X21, slot);
			a.cbnzW(Arm64.X9, numLbl);
			a.ldrX(Arm64.X9, Arm64.X19, slot);
			emitTruthRef(Arm64.X9, jumpWhenTrue, tgtLbl, fallLbl, addSlow(() -> {
				helper(RT_H_TRUTH, slot);
				if (jumpWhenTrue) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
				a.b(fallLbl);
			}));
		}


		// Emit comparison + branch on slots `sa` and `sb` (numeric fast path + strict_eq/neq ref fast path!)
		function emitCmpBranch(sa:Int, sb:Int, kind:Int, jt:Bool, tgtLbl:Int, curPc:Int):Void {
			var opSp = lc + curSp;
			var fallLbl = a.newLabel();
			var slowLbl = addSlow(() -> {
				helper(kind >= 4 ? RT_STUB_EQ : RT_H_CMP, kind, sa, sb, curPc, opSp);
				if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
				a.b(fallLbl);
			});

			a.ldrb(Arm64.X9, Arm64.X21, sa);
			a.ldrb(Arm64.X10, Arm64.X21, sb);
			if (kind == 4 || kind == 5) {
				// strict_eq (4) / strict_neq (5): fast path for BOTH nums AND refs (null/undef/obj/bool)!
				var notBothNum = a.newLabel();
				a.andW(Arm64.X11, Arm64.X9, Arm64.X10);
				a.cbzW(Arm64.X11, notBothNum);
				a.ldrD(Arm64.D0, Arm64.X20, sa);
				a.ldrD(Arm64.D1, Arm64.X20, sb);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(cmpCond(kind, jt), tgtLbl);
				a.b(fallLbl);

				a.bind(notBothNum);
				var isEq = (kind == 4);
				var eqLbl = (isEq == jt) ? tgtLbl : fallLbl;
				var neLbl = (isEq == jt) ? fallLbl : tgtLbl;
				// If tags differ -> definitely not strictly equal!
				a.cmpW(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_NE, neLbl);
				// Both tags are 0 (refs): compare pointers
				a.ldrX(Arm64.X9, Arm64.X19, sa);
				a.ldrX(Arm64.X10, Arm64.X19, sb);
				a.cmpX(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_EQ, eqLbl);
				// Pointers differ: if either is null -> definitely not equal!
				a.cbzX(Arm64.X9, neLbl);
				a.cbzX(Arm64.X10, neLbl);
				// If X9 is JsObject or Bool -> identity equality -> definitely not equal!
				a.ldurH(Arm64.X11, Arm64.X9, -8);
				a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
				a.tbnzX(Arm64.X11, 0, neLbl); // TF_JSOBJ
				a.tbnzX(Arm64.X11, 6, neLbl); // TF_BOXBOOL
				// If X9 is undef -> identity equality -> definitely not equal!
				a.ldrX(Arm64.X12, Arm64.X26, 0);
				a.cmpX(Arm64.X9, Arm64.X12);
				a.bCond(Arm64.COND_EQ, neLbl);
				// Otherwise (String / BigInt): fall back to slow helper
				a.b(slowLbl);
			} else {
				a.andW(Arm64.X11, Arm64.X9, Arm64.X10);
				a.cbzW(Arm64.X11, slowLbl);
				a.ldrD(Arm64.D0, Arm64.X20, sa);
				a.ldrD(Arm64.D1, Arm64.X20, sb);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(cmpCond(kind, jt), tgtLbl);
			}
			a.bind(fallLbl);
		}

		// is_null, is_undefined or is_undefined_or_null of slot `s`, and the branch taken (brTrue, brTo)
		function emitNullBranch(op:Int, s:Int):Void {
			var fallLbl = a.newLabel(), matchLbl = brTrue ? brTo : fallLbl;
			a.ldrb(Arm64.X9, Arm64.X21, s);
			a.cbnzW(Arm64.X9, brTrue ? fallLbl : brTo);
			a.ldrX(Arm64.X9, Arm64.X19, s);
			if (op == Op.is_null) {
				if (brTrue) a.cbzX(Arm64.X9, brTo) else a.cbnzX(Arm64.X9, brTo);
			} else {
				if (op != Op.is_undefined) a.cbzX(Arm64.X9, matchLbl);
				a.ldrX(Arm64.X10, Arm64.X26, 0);
				a.cmpX(Arm64.X9, Arm64.X10);
				a.bCond(brTrue ? Arm64.COND_EQ : Arm64.COND_NE, brTo);
			}
			a.bind(fallLbl);
		}

		// ---- Main Bytecode Emission ----
		inline function dstOrPutLoc(defDst:Int):Int {
			if (pc < len && labelAt[pc] < 0 && (code[pc] == Op.put_loc || code[pc] == Op.put_loc_check_init)) {
				var loc = code[pc + 1];
				pc += 2;
				litAt = -1;
				return loc;
			}
			return defDst;
		}
		while (pc < len) {
			var sp = spAt[pc];
			if (sp < 0) {
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}
			var lbl = labelAt[pc];
			if (lbl >= 0) a.bind(lbl);
			curSp = sp;
			if (lbl >= 0 && backTargets.indexOf(pc) >= 0) tick(pc);

			var op = code[pc++];
			if (!isSupported(op)) {
				frame(false);
				a.movImm32(Arm64.X1, pc - 1);
				a.movImm32(Arm64.X2, lc + sp);
				var looped = 0;
				for (i in 0...loops.length >> 1) if (loops[i * 2] < pc && pc <= loops[i * 2 + 1] + 1) looped = 1;
				a.movImm32(Arm64.X3, looped);
				callRt(RT_H_EXIT);
				a.movImm32(Arm64.X0, lc << 2);
				a.b(epilogue);
				pc += Op.SIZE[op];
				continue;
			}

			// Fused comparison + branch when not jumped into the middle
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
			if (cmpKind >= 0 && takeBoolBranch(lc + sp - 2)) {
				emitCmpBranch(lc + sp - 2, lc + sp - 1, cmpKind, brTrue, brTo, pc);
				continue;
			}

			// Fused is_undefined / is_null / is_undefined_or_null + branch
			if ((op == Op.is_undefined || op == Op.is_null || op == Op.is_undefined_or_null) && takeBoolBranch(lc + sp - 1)) {
				emitNullBranch(op, lc + sp - 1);
				continue;
			}

			// Fused lnot + branch
			if (op == Op.lnot && takeBoolBranch(lc + sp - 1)) {
				emitTruthBranch(lc + sp - 1, !brTrue, brTo);
				continue;
			}

			// (dup and if: the value stays where it is)
			if (op == Op.dup && isIf(pc) && labelAt[pc] < 0) {
				litAt = -1;
				var jt = code[pc] == Op.if_true, to = thread(code[pc + 1], jt);
				pc += 2;
				emitTruthBranch(lc + sp - 1, jt, labelAt[to]);
				continue;
			}

			// typeof x == "name" or "name" == typeof x, and the branch on it
			if (lbl >= 0) litAt = -1;
			if (op == Op.typeof_) {
				var after = pc, ci = -1, dst = lc + sp - 1;
				if (litAt >= 0 && litAt == sp - 2) {
					ci = litCi;
					dst--;
				} else if (pc < len && labelAt[pc] < 0 && code[pc] == Op.push_const) {
					ci = code[pc + 1];
					after += 2;
				}
				var then = ci >= 0 && after < len && labelAt[after] < 0 && Kind.string(consts[ci]) && typeofKnown(consts[ci]) ? code[after] : -1;
				var jumps = then == Op.cmp_jump && code[after + 1] >= 4;
				if (jumps || then == Op.strict_eq || then == Op.strict_neq || then == Op.eq || then == Op.neq) {
					var name:String = consts[ci], at = pc;
					var negated = jumps ? code[after + 1] & 1 != 0 : then == Op.strict_neq || then == Op.neq;
					t.names.push(ci);
					t.names.push(name);
					litAt = -1;
					if (jumps) {
						brTrue = code[after + 2] != 0;
						brTo = labelAt[code[after + 3]];
					}
					pc = after + 1 + Op.SIZE[then];
					var fallLbl = a.newLabel();
					if (jumps || takeBoolBranch(dst)) {
						emitTypeofIs(lc + sp - 1, name, brTrue != negated ? brTo : fallLbl, brTrue != negated ? fallLbl : brTo, at);
						a.bind(fallLbl);
						continue;
					}
					var is = a.newLabel(), not = a.newLabel();
					emitTypeofIs(lc + sp - 1, name, is, not, at);
					a.bind(is);
					a.ldrX(Arm64.X9, Arm64.X24, negated ? RT_BOOL_FALSE : RT_BOOL_TRUE);
					a.b(fallLbl);
					a.bind(not);
					a.ldrX(Arm64.X9, Arm64.X24, negated ? RT_BOOL_TRUE : RT_BOOL_FALSE);
					a.bind(fallLbl);
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					continue;
				}
			}
			// (the string literal under the value being read for a typeof)
			switch op {
				case Op.push_const:
					litAt = sp;
					litCi = code[pc];
				case Op.get_loc | Op.get_loc_check | Op.get_cell | Op.get_cell_check | Op.get_var_ref | Op.get_var_ref_check
					| Op.get_var | Op.get_var_undef | Op.push_this | Op.get_loc_field | Op.get_this_field | Op.get_loc_array_el | Op.nop | Op.line_num:
				case Op.get_field if (sp - 1 > litAt):
				case _:
					litAt = -1;
			}

			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					if (sp >= 1 && pc < len && labelAt[pc] < 0 && (code[pc] == Op.add || code[pc] == Op.sub || code[pc] == Op.mul || code[pc] == Op.div)) {
						var binOp = code[pc++];
						litAt = -1;
						var sa = lc + sp - 1, sb = lc + sp, curPc = pc;
						var contLbl = a.newLabel();
						var slowLbl = addSlow(() -> {
							if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
								a.movImm32(Arm64.X9, ci);
								a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X9);
							}
							a.strD(Arm64.D1, Arm64.X20, sb);
							a.movzX(Arm64.X9, 1);
							a.strb(Arm64.X9, Arm64.X21, sb);
							helper(RT_H_BINOP, binOp, sa, curPc);
							a.b(contLbl);
						});
						a.ldrb(Arm64.X9, Arm64.X21, sa);
						a.cbzW(Arm64.X9, slowLbl);
						a.ldrD(Arm64.D0, Arm64.X20, sa);
						if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
							a.movImm32(Arm64.X9, ci);
							a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X9);
						}
						switch binOp {
							case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
							case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
							case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
							case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
						}
						a.strD(Arm64.D0, Arm64.X20, sa);
						a.bind(contLbl);
					} else {
						var dst = dstOrPutLoc(lc + sp);
						if (ci <= 4095) a.ldrD(Arm64.D0, Arm64.X22, ci) else {
							a.movImm32(Arm64.X9, ci);
							a.ldrDIdx(Arm64.D0, Arm64.X22, Arm64.X9);
						}
						a.strD(Arm64.D0, Arm64.X20, dst);
						a.movzX(Arm64.X9, 1);
						a.strb(Arm64.X9, Arm64.X21, dst);
					}

				case Op.push_const | Op.catch_:
					var ci = code[pc++];
					var dst = op == Op.push_const ? dstOrPutLoc(lc + sp) : lc + sp;
					a.ldrX(Arm64.X9, Arm64.X23, 1); // b.consts
					if (ci <= 4095) a.ldrX(Arm64.X9, Arm64.X9, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrXIdx(Arm64.X9, Arm64.X9, Arm64.X10);
					}
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.undefined:
					var dst = dstOrPutLoc(lc + sp);
					a.ldrX(Arm64.X9, Arm64.X26, 0);
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.null_:
					var dst = dstOrPutLoc(lc + sp);
					a.strX(Arm64.XZR, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.push_false:
					var dst = dstOrPutLoc(lc + sp);
					emitBool(dst, RT_BOOL_FALSE);

				case Op.push_true:
					var dst = dstOrPutLoc(lc + sp);
					emitBool(dst, RT_BOOL_TRUE);

				case Op.push_this:
					if (pc < len && labelAt[pc] < 0 && code[pc] == Op.get_field2) {
						var dst = lc + sp;
						a.ldrX(Arm64.X9, Arm64.X23, 3); // f.self
						emitStoreDynConst(Arm64.X9, dst);
						var ci = code[pc + 1];
						pc += 2;
						litAt = -1;
						emitGetField(-1, ci, dst + 1, pc, true);
					} else {
						var dst = dstOrPutLoc(lc + sp);
						a.ldrX(Arm64.X9, Arm64.X23, 3); // f.self
						emitStoreDynConst(Arm64.X9, dst);
					}

				case Op.get_loc:
					var slot = code[pc++];
					if (pc < len && labelAt[pc] < 0) {
						var nxt = code[pc];
						if (nxt == Op.put_loc || nxt == Op.put_loc_check_init) {
							var dst = code[pc + 1];
							pc += 2;
							litAt = -1;
							emitCopySlot(dst, slot);
						} else if (nxt == Op.return_) {
							pc++;
							litAt = -1;
							a.movImm32(Arm64.X0, slot << 2);
							a.b(epilogue);
						} else if (takeBranch()) {
							var to = brTo;
							emitTruthBranch(slot, brTrue, !brKeeps ? to : addSlow(() -> {
								emitCopySlot(lc + sp, slot);
								a.b(to);
							}));
						} else if (nxt == Op.lnot || nxt == Op.is_null || nxt == Op.is_undefined || nxt == Op.is_undefined_or_null) {
							pc++;
							if (!takeBoolBranch(lc + sp)) {
								pc--;
								emitCopySlot(lc + sp, slot);
							} else if (nxt == Op.lnot) emitTruthBranch(slot, !brTrue, brTo);
							else emitNullBranch(nxt, slot);
						} else if (nxt == Op.put_field && sp >= 1) {
							var ci = code[pc + 1];
							pc += 2;
							litAt = -1;
							emitPutField(lc + sp - 1, slot, ci, pc);
						} else if ((nxt == Op.add || nxt == Op.sub || nxt == Op.mul || nxt == Op.div) && sp >= 1) {
							pc++;
							litAt = -1;
							var sa = lc + sp - 1, sb = lc + sp, curPc = pc;
							var contLbl = a.newLabel();
							var slowLbl = addSlow(() -> {
								emitCopySlot(sb, slot);
								helper(nxt == Op.add ? RT_STUB_ADD : RT_H_BINOP, nxt, sa, curPc);
								a.b(contLbl);
							});
							emitTwoNums(sa, slot, slowLbl);
							switch nxt {
								case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
								case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
								case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
								case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
							}
							a.strD(Arm64.D0, Arm64.X20, sa);
							a.bind(contLbl);
						} else if (nxt == Op.get_field2) {
							emitCopySlot(lc + sp, slot);
							var ci = code[pc + 1];
							pc += 2;
							litAt = -1;
							emitGetField(slot, ci, lc + sp + 1, pc, true);
						} else {
							emitCopySlot(lc + sp, slot);
						}
					} else {
						emitCopySlot(lc + sp, slot);
					}

				case Op.get_loc_check:
					var slot = code[pc++];
					var dst = lc + sp;
					var curPc = pc;
					var tdzLbl = slowHelper(epilogueThrow, RT_H_MISC, Op.get_loc_check, slot, 0, dst, curPc);
					var refLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, refLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(refLbl);
					a.ldrX(Arm64.X10, Arm64.X19, slot);
					a.ldrX(Arm64.X11, Arm64.X26, 1); // UNINIT
					a.cmpX(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_EQ, tdzLbl);
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					emitCopySlot(slot, lc + sp - 1);

				case Op.put_loc_check:
					var slot = code[pc++];
					var curPc = pc;
					var tdzLbl = slowHelper(epilogueThrow, RT_H_MISC, Op.get_loc_check, slot, 0, lc + sp - 1, curPc);
					var okLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbnzW(Arm64.X9, okLbl);
					a.ldrX(Arm64.X10, Arm64.X19, slot);
					a.ldrX(Arm64.X11, Arm64.X26, 1);
					a.cmpX(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_EQ, tdzLbl);
					a.bind(okLbl);
					emitCopySlot(slot, lc + sp - 1);

				case Op.set_loc:
					var slot = code[pc++];
					emitCopySlot(slot, lc + sp - 1);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					a.ldrX(Arm64.X9, Arm64.X26, 1); // UNINIT
					a.strX(Arm64.X9, Arm64.X19, slot);
					a.strb(Arm64.XZR, Arm64.X21, slot);

				case Op.get_var_ref | Op.get_var_ref_check:
					var ri = code[pc++];
					var curPc = pc;
					var dst = op == Op.get_var_ref ? dstOrPutLoc(lc + sp) : lc + sp;
					var tdzLbl = op == Op.get_var_ref_check ? slowHelper(epilogueThrow, RT_H_VAR_OP, Op.get_var_ref_check, ri, dst, curPc) : -1;
					var isObjLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrX(Arm64.X9, Arm64.X23, 2); // c.refs
					a.ldrX(Arm64.X9, Arm64.X9, ri);
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, isObjLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X10, 1);
					a.strb(Arm64.X10, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(isObjLbl);
					a.ldrXByte(Arm64.X10, Arm64.X9, offRefV);
					if (op == Op.get_var_ref_check) {
						a.ldrX(Arm64.X11, Arm64.X26, 1);
						a.cmpX(Arm64.X10, Arm64.X11);
						a.bCond(Arm64.COND_EQ, tdzLbl);
					}
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_var_ref | Op.put_var_ref_check_init | Op.put_var_ref_check | Op.set_var_ref:
					var ri = code[pc++];
					var src = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_VAR_OP, op, ri, src, curPc);
					a.ldrX(Arm64.X10, Arm64.X23, 2); // c.refs
					a.ldrX(Arm64.X10, Arm64.X10, ri);
					if (op == Op.put_var_ref_check) {
						var okLbl = a.newLabel();
						a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
						a.cbnzW(Arm64.X11, okLbl);
						a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
						a.ldrX(Arm64.X12, Arm64.X26, 1);
						a.cmpX(Arm64.X11, Arm64.X12);
						a.bCond(Arm64.COND_EQ, slowLbl);
						a.bind(okLbl);
					}
					emitPutRef(src);
					a.bind(contLbl);

				case Op.inc_var_ref:
					var ri = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_VAR_OP, Op.inc_var_ref, ri, lc + sp, curPc);
					a.ldrX(Arm64.X9, Arm64.X23, 2);
					a.ldrX(Arm64.X9, Arm64.X9, ri);
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, slowLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.fmovOne(Arm64.D1);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strDByte(Arm64.D0, Arm64.X9, offRefN);
					a.bind(contLbl);

				case Op.get_cell | Op.get_cell_check:
					var loc = code[pc++];
					var curPc = pc;
					var dst = op == Op.get_cell ? dstOrPutLoc(lc + sp) : lc + sp;
					var tdzLbl = op == Op.get_cell_check ? slowHelper(epilogueThrow, RT_H_VAR_OP, Op.get_cell_check, loc, dst, curPc) : -1;
					var isObjLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrX(Arm64.X9, Arm64.X19, loc); // Ref*
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, isObjLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X10, 1);
					a.strb(Arm64.X10, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(isObjLbl);
					a.ldrXByte(Arm64.X10, Arm64.X9, offRefV);
					if (op == Op.get_cell_check) {
						a.ldrX(Arm64.X11, Arm64.X26, 1);
						a.cmpX(Arm64.X10, Arm64.X11);
						a.bCond(Arm64.COND_EQ, tdzLbl);
					}
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_cell | Op.put_cell_check_init | Op.put_cell_check | Op.set_cell:
					var loc = code[pc++];
					var src = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_VAR_OP, op, loc, src, curPc);
					a.ldrX(Arm64.X10, Arm64.X19, loc);
					if (op == Op.put_cell_check) {
						var okLbl = a.newLabel();
						a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
						a.cbnzW(Arm64.X11, okLbl);
						a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
						a.ldrX(Arm64.X12, Arm64.X26, 1);
						a.cmpX(Arm64.X11, Arm64.X12);
						a.bCond(Arm64.COND_EQ, slowLbl);
						a.bind(okLbl);
					}
					emitPutRef(src);
					a.bind(contLbl);

				case Op.get_var | Op.get_var_undef:
					var ci = code[pc++];
					var curPc = pc;
					var dst = sp == 0 ? dstOrPutLoc(lc + sp) : lc + sp;
					stub0(RT_STUB_GET_VAR, op, ci, dst, curPc);

				case Op.delete_var:
					var ci = code[pc++];
					helper(RT_H_VAR_OP, op, ci, lc + sp, pc);

				case Op.put_var if (code[pc] < 4096):
					// (a script's let or class, cached: its cell written, not looked up by name)
					var ci = code[pc++];
					var src = lc + sp - 1;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_VAR_OP, op, ci, src, pc);
					var okLbl = a.newLabel();
					a.ldrX(Arm64.X9, Arm64.X23, 1);
					a.ldrX(Arm64.X9, Arm64.X9, ci);
					a.ldrWByte(Arm64.X10, Arm64.X9, offGcEpoch);
					a.ldrX(Arm64.X11, Arm64.X24, RT_RUN_LEX_EPOCH);
					a.ldrW(Arm64.X11, Arm64.X11, 0);
					a.cmpW(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.ldrXByte(Arm64.X10, Arm64.X9, offGcLex);
					a.cbzX(Arm64.X10, slowLbl);
					a.ldrb(Arm64.X11, Arm64.X10, offLexConst);
					a.cbnzW(Arm64.X11, slowLbl);
					a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
					a.cbnzW(Arm64.X11, okLbl);
					a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
					a.ldrX(Arm64.X12, Arm64.X26, 1); // UNINIT
					a.cmpX(Arm64.X11, Arm64.X12);
					a.bCond(Arm64.COND_EQ, slowLbl);
					a.bind(okLbl);
					emitPutRef(src);
					a.bind(contLbl);

				case Op.put_var | Op.put_var_init:
					var ci = code[pc++];
					helper(RT_H_VAR_OP, op, ci, lc + sp - 1, pc);

				case Op.inc_loc | Op.dec_loc:
					var slot = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_LOC_SLOW, op == Op.inc_loc ? 0 : 1, slot, 0, 0, curPc, lc + sp);
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					a.fmovOne(Arm64.D1);
					if (op == Op.inc_loc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, slot);
					a.bind(contLbl);

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_LOC_SLOW, 2, dst, src, 0, curPc, lc + sp);
					a.ldrb(Arm64.X9, Arm64.X21, dst);
					a.ldrb(Arm64.X10, Arm64.X21, src);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, dst);
					a.ldrD(Arm64.D1, Arm64.X20, src);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.bind(contLbl);

				case Op.get_loc_add_num | Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					var curPc = pc;
					var dst = dstOrPutLoc(lc + sp);
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_LOC_SLOW, op == Op.get_loc_add_num ? 3 : 4, slot, ci, dst, curPc, lc + sp);
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X10);
					}
					if (op == Op.get_loc_add_num) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.get_field:
					var ci = code[pc++];
					emitGetField(lc + sp - 1, ci, lc + sp - 1, pc);

				case Op.get_field2:
					var ci = code[pc++];
					emitGetField(lc + sp - 1, ci, lc + sp, pc, true);

				case Op.get_loc_field:
					var loc = code[pc++], ci = code[pc++];
					emitGetField(loc, ci, lc + sp, pc);

				case Op.get_this_field:
					var ci = code[pc++];
					emitGetField(-1, ci, lc + sp, pc);

				case Op.put_field:
					var ci = code[pc++];
					emitPutField(lc + sp - 2, lc + sp - 1, ci, pc);

				case Op.get_length | Op.get_loc_length:
					var objSlot = op == Op.get_loc_length ? code[pc++] : lc + sp - 1;
					var ci = code[pc++];
					var dst = op == Op.get_loc_length ? lc + sp : lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_GET_LENGTH, objSlot, ci, dst, curPc);
					var checkStrLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, objSlot);
					a.cbnzW(Arm64.X9, slowLbl);
					a.ldrX(Arm64.X9, Arm64.X19, objSlot);
					a.cbzX(Arm64.X9, slowLbl);
					a.ldurH(Arm64.X10, Arm64.X9, -8);
					a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
					a.tbzX(Arm64.X10, 1, checkStrLbl); // TF_JSARR
					a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.b(contLbl);
					// (another object's, not a typed array's: its length as a field's, by the site's cache: an arguments')
					var fieldLbl = addSlow(() -> {
						a.tbnzX(Arm64.X10, 7, slowLbl); // TF_TYPED
						a.tbzX(Arm64.X10, 0, slowLbl); // TF_JSOBJ
						emitGetField(objSlot, ci, dst, curPc);
						a.b(contLbl);
					});
					a.bind(checkStrLbl);
					a.tbzX(Arm64.X10, 3, fieldLbl); // TF_STR
					a.ldrW(Arm64.X9, Arm64.X9, 0);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.get_array_el:
					stub0(RT_STUB_GET_ARRAY_EL, lc + sp - 2, lc + sp - 1, lc + sp - 2, pc);

				case Op.get_array_el2:
					stub0(RT_STUB_GET_ARRAY_EL, lc + sp - 2, lc + sp - 1, lc + sp - 1, pc);

				case Op.get_loc_array_el:
					var al = code[pc++], il = code[pc++];
					var curPc = pc;
					var dst = sp == 0 ? dstOrPutLoc(lc + sp) : lc + sp;
					stub0(RT_STUB_GET_ARRAY_EL, al, il, dst, curPc);

				case Op.put_array_el:
					stub0(RT_STUB_PUT_ARRAY_EL, lc + sp - 3, lc + sp - 2, lc + sp - 1, pc);

				case Op.put_array_el_loc_num:
					var al = code[pc++], il = code[pc++], ci = code[pc++];
					var tmp = lc + sp;
					if (ci <= 4095) a.ldrD(Arm64.D0, Arm64.X22, ci) else {
						a.movImm32(Arm64.X9, ci);
						a.ldrDIdx(Arm64.D0, Arm64.X22, Arm64.X9);
					}
					a.strD(Arm64.D0, Arm64.X20, tmp);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, tmp);
					stub0(RT_STUB_PUT_ARRAY_EL, al, il, tmp, pc);

				case Op.call:
					var argc = code[pc++];
					stub0(RT_STUB_CALL, argc, lc + sp - argc, pc);

				case Op.call_method:
					var argc = code[pc++];
					stub0(RT_STUB_CALL_METHOD, argc, lc + sp - argc, pc);

				case Op.call_constructor:
					var argc = code[pc++];
					stub0(RT_STUB_CALL_CTOR, argc, lc + sp - argc, pc);

				case Op.add | Op.sub | Op.mul | Op.div:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, op == Op.add ? RT_STUB_ADD : RT_H_BINOP, op, sa, curPc);
					emitTwoNums(sa, sb, slowLbl);
					switch op {
						case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
						case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
					}
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel(), retryLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_BINOP, op, sa, curPc);
					// (a boolean taken as its number in its slot, and the numbers tried again: `found | 0`)
					var boolLbl = addSlow(() -> {
						for (s in [sa, sb]) {
							var nextLbl = a.newLabel(), trueLbl = a.newLabel(), storeLbl = a.newLabel();
							a.ldrb(Arm64.X9, Arm64.X21, s);
							a.cbnzW(Arm64.X9, nextLbl);
							a.ldrX(Arm64.X9, Arm64.X19, s);
							a.ldrX(Arm64.X10, Arm64.X24, RT_BOOL_TRUE);
							a.cmpX(Arm64.X9, Arm64.X10);
							a.bCond(Arm64.COND_EQ, trueLbl);
							a.ldrX(Arm64.X10, Arm64.X24, RT_BOOL_FALSE);
							a.cmpX(Arm64.X9, Arm64.X10);
							a.bCond(Arm64.COND_NE, slowLbl);
							a.fmovZero(Arm64.D0);
							a.b(storeLbl);
							a.bind(trueLbl);
							a.fmovOne(Arm64.D0);
							a.bind(storeLbl);
							a.strD(Arm64.D0, Arm64.X20, s);
							a.movzX(Arm64.X9, 1);
							a.strb(Arm64.X9, Arm64.X21, s);
							a.bind(nextLbl);
						}
						a.b(retryLbl);
					});
					a.bind(retryLbl);
					emitTwoNums(sa, sb, boolLbl);
					a.fjcvtzs(Arm64.X9, Arm64.D0);
					a.fjcvtzs(Arm64.X10, Arm64.D1);
					switch op {
						case Op.and: a.andW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.or: a.orrW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.xor: a.eorW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.shl: a.lslvW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.sar: a.asrvW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case _: a.lsrvW(Arm64.X9, Arm64.X9, Arm64.X10); a.ucvtfW(Arm64.D0, Arm64.X9);
					}
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.neq | Op.strict_eq | Op.strict_neq:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var trueLbl = a.newLabel();
					var falseLbl = a.newLabel();
					var doneLbl = a.newLabel();
					emitCmpBranch(sa, sb, cmpKind, true, trueLbl, pc);
					a.bind(falseLbl);
					emitBool(sa, RT_BOOL_FALSE);
					a.b(doneLbl);
					a.bind(trueLbl);
					emitBool(sa, RT_BOOL_TRUE);
					a.bind(doneLbl);

				case Op.mod:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_BINOP, Op.mod, sa, curPc);
					emitTwoNums(sa, sb, slowLbl);
					// Exact fast path for non-negative int32 operands: a >= 0, b > 0 -> a - trunc(a / b) * b
					a.fcvtzsW(Arm64.X9, Arm64.D0);
					a.cmpWImm(Arm64.X9, 0);
					a.bCond(Arm64.COND_LT, slowLbl);
					a.scvtfW(Arm64.D2, Arm64.X9);
					a.fcmp(Arm64.D0, Arm64.D2);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.fcvtzsW(Arm64.X10, Arm64.D1);
					a.cmpWImm(Arm64.X10, 0);
					a.bCond(Arm64.COND_LE, slowLbl);
					a.scvtfW(Arm64.D2, Arm64.X10);
					a.fcmp(Arm64.D1, Arm64.D2);
					a.bCond(Arm64.COND_NE, slowLbl);
					// Also reject -0.0 (bit 63 set)
					a.fmovXFromD(Arm64.X11, Arm64.D0);
					a.tbnzX(Arm64.X11, 63, slowLbl);
					a.fdiv(Arm64.D2, Arm64.D0, Arm64.D1);
					a.frintz(Arm64.D2, Arm64.D2);
					a.fmsub(Arm64.D0, Arm64.D2, Arm64.D1, Arm64.D0);
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.pow | Op.instanceof_ | Op.in_ | Op.delete_:
					var sa = lc + sp - 2;
					helper(RT_H_BINOP, op, sa, pc);

				case Op.neg | Op.inc | Op.dec | Op.plus:
					var s = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_UNOP, op, s, curPc);
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					if (op != Op.plus) {
						a.ldrD(Arm64.D0, Arm64.X20, s);
						if (op == Op.neg) a.fneg(Arm64.D0, Arm64.D0) else {
							a.fmovOne(Arm64.D1);
							if (op == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						}
						a.strD(Arm64.D0, Arm64.X20, s);
					}
					a.bind(contLbl);

				case Op.post_inc | Op.post_dec:
					var s = lc + sp - 1, dst = lc + sp;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_UNOP, op, s, curPc);
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, s);
					a.fmovOne(Arm64.D1);
					if (op == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.not:
					var s = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_UNOP, Op.not, s, curPc);
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, s);
					a.fjcvtzs(Arm64.X9, Arm64.D0);
					a.mvnW(Arm64.X9, Arm64.X9);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X20, s);
					a.bind(contLbl);

				case Op.is_undefined | Op.is_null | Op.is_undefined_or_null:
					var s = lc + sp - 1;
					var trueLbl = a.newLabel();
					var falseLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbnzW(Arm64.X9, falseLbl);
					a.ldrX(Arm64.X9, Arm64.X19, s);
					if (op == Op.is_null) {
						a.cbzX(Arm64.X9, trueLbl);
					} else if (op == Op.is_undefined) {
						a.ldrX(Arm64.X10, Arm64.X26, 0);
						a.cmpX(Arm64.X9, Arm64.X10);
						a.bCond(Arm64.COND_EQ, trueLbl);
					} else {
						a.cbzX(Arm64.X9, trueLbl);
						a.ldrX(Arm64.X10, Arm64.X26, 0);
						a.cmpX(Arm64.X9, Arm64.X10);
						a.bCond(Arm64.COND_EQ, trueLbl);
					}
					a.bind(falseLbl);
					emitBool(s, RT_BOOL_FALSE);
					a.b(doneLbl);
					a.bind(trueLbl);
					emitBool(s, RT_BOOL_TRUE);
					a.bind(doneLbl);

				case Op.lnot:
					var s = lc + sp - 1;
					var trueLbl = a.newLabel();
					var doneLbl = a.newLabel();
					emitTruthBranch(s, false, trueLbl); // falsy -> !x is true!
					emitBool(s, RT_BOOL_FALSE);
					a.b(doneLbl);
					a.bind(trueLbl);
					emitBool(s, RT_BOOL_TRUE);
					a.bind(doneLbl);

				case Op.typeof_ | Op.to_string | Op.to_object | Op.to_propkey:
					var s = lc + sp - 1, doneLbl = a.newLabel(), slowLbl = a.newLabel();
					// (an object is one, a string is a key)
					if (op == Op.to_object || op == Op.to_propkey) {
						a.ldrb(Arm64.X9, Arm64.X21, s);
						a.cbnzW(Arm64.X9, slowLbl);
						a.ldrX(Arm64.X9, Arm64.X19, s);
						a.cbzX(Arm64.X9, slowLbl);
						a.ldurH(Arm64.X10, Arm64.X9, -8);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
						a.tbnzX(Arm64.X10, op == Op.to_object ? 0 : 3, doneLbl);
					}
					// (a string or a rope is one)
					if (op == Op.to_string) {
						a.ldrb(Arm64.X9, Arm64.X21, s);
						a.cbnzW(Arm64.X9, slowLbl);
						a.ldrX(Arm64.X9, Arm64.X19, s);
						a.cbzX(Arm64.X9, slowLbl);
						a.ldurH(Arm64.X10, Arm64.X9, -8);
						a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X10);
						a.tbnzX(Arm64.X11, 3, doneLbl);
						a.movImm32(Arm64.X12, tStrRope);
						a.cmpW(Arm64.X10, Arm64.X12);
						a.bCond(Arm64.COND_EQ, doneLbl);
					}
					a.bind(slowLbl);
					helper(op == Op.typeof_ ? RT_STUB_TYPEOF : RT_H_UNOP, op, s, pc);
					a.bind(doneLbl);

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					emitCmpBranch(lc + sp - 2, lc + sp - 1, kind, jt, labelAt[target], pc);

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = labelAt[target];
					var curPc = pc;
					var fallLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						helper(RT_H_CMP_LOC_NUM, slot, ci, kind, curPc, lc + sp);
						if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
						a.b(fallLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X10);
					}
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), tgtLbl);
					a.bind(fallLbl);

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					emitCmpBranch(la, lb, kind, jt, labelAt[target], pc);

				case Op.if_false:
					var target = code[pc++];
					emitTruthBranch(lc + sp - 1, false, labelAt[target]);

				case Op.if_true:
					var target = code[pc++];
					emitTruthBranch(lc + sp - 1, true, labelAt[target]);

				case Op.goto_:
					var target = code[pc++];
					a.b(labelAt[target]);

				case Op.drop:
					// Static sp! Zero instructions!

				case Op.dup:
					emitCopySlot(lc + sp, lc + sp - 1);

				case Op.dup1:
					emitCopySlot(lc + sp, lc + sp - 1);
					emitCopySlot(lc + sp - 1, lc + sp - 2);

				case Op.dup2:
					emitCopySlot(lc + sp, lc + sp - 2);
					emitCopySlot(lc + sp + 1, lc + sp - 1);

				case Op.nip:
					emitCopySlot(lc + sp - 2, lc + sp - 1);

				case Op.nip1:
					emitCopySlot(lc + sp - 3, lc + sp - 2);
					emitCopySlot(lc + sp - 2, lc + sp - 1);

				case Op.swap:
					var s0 = lc + sp - 2, s1 = lc + sp - 1;
					// Copy both tags, nums, and refs in place (no branches needed! Only touches valid refs/nums)
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.strb(Arm64.X10, Arm64.X21, s0);
					a.strb(Arm64.X9, Arm64.X21, s1);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.strD(Arm64.D1, Arm64.X20, s0);
					a.strD(Arm64.D0, Arm64.X20, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s0);
					a.ldrX(Arm64.X12, Arm64.X19, s1);
					a.strX(Arm64.X12, Arm64.X19, s0);
					a.strX(Arm64.X11, Arm64.X19, s1);

				case Op.rot3l:
					var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.ldrb(Arm64.X11, Arm64.X21, s2);
					a.strb(Arm64.X10, Arm64.X21, s0);
					a.strb(Arm64.X11, Arm64.X21, s1);
					a.strb(Arm64.X9, Arm64.X21, s2);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.ldrD(Arm64.D2, Arm64.X20, s2);
					a.strD(Arm64.D1, Arm64.X20, s0);
					a.strD(Arm64.D2, Arm64.X20, s1);
					a.strD(Arm64.D0, Arm64.X20, s2);
					a.ldrX(Arm64.X9, Arm64.X19, s0);
					a.ldrX(Arm64.X10, Arm64.X19, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s2);
					a.strX(Arm64.X10, Arm64.X19, s0);
					a.strX(Arm64.X11, Arm64.X19, s1);
					a.strX(Arm64.X9, Arm64.X19, s2);

				case Op.rot3r:
					var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.ldrb(Arm64.X11, Arm64.X21, s2);
					a.strb(Arm64.X11, Arm64.X21, s0);
					a.strb(Arm64.X9, Arm64.X21, s1);
					a.strb(Arm64.X10, Arm64.X21, s2);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.ldrD(Arm64.D2, Arm64.X20, s2);
					a.strD(Arm64.D2, Arm64.X20, s0);
					a.strD(Arm64.D0, Arm64.X20, s1);
					a.strD(Arm64.D1, Arm64.X20, s2);
					a.ldrX(Arm64.X9, Arm64.X19, s0);
					a.ldrX(Arm64.X10, Arm64.X19, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s2);
					a.strX(Arm64.X11, Arm64.X19, s0);
					a.strX(Arm64.X9, Arm64.X19, s1);
					a.strX(Arm64.X10, Arm64.X19, s2);

				case Op.nip_catch:
					emitCopySlot(lc + nipTo.get(pc - 1), lc + sp - 1);

				case Op.gosub:
					var target = code[pc++];
					a.movImm32(Arm64.X9, pc);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X20, lc + sp);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, lc + sp);
					a.b(labelAt[target]);

				case Op.ret:
					a.ldrD(Arm64.D0, Arm64.X20, lc + sp - 1);
					a.fcvtzsW(Arm64.X9, Arm64.D0);
					for (site in retSites) {
						a.movImm32(Arm64.X10, site);
						a.cmpW(Arm64.X9, Arm64.X10);
						a.bCond(Arm64.COND_EQ, labelAt[site]);
					}
					a.b(epilogueUndef);

				case Op.return_:
					var retSlot = lc + sp - 1;
					a.movImm32(Arm64.X0, retSlot << 2);
					a.b(epilogue);

				case Op.return_undef:
					a.b(epilogueUndef);

				case Op.throw_:
					helper(RT_H_MISC, Op.throw_, 0, 0, lc + sp - 1, pc);
					a.b(epilogueThrow);

				case Op.throw_error:
					var ci = code[pc++], kind = code[pc++];
					helper(RT_H_MISC, Op.throw_error, ci, kind, lc + sp, pc);
					a.b(epilogueThrow);

				case Op.define_field:
					pc++;
					helper(RT_STUB_DEFINE_FIELD, lc + sp - 2, defineSite++, pc);

				case Op.new_cell:
					helper(RT_STUB_NEW_CELL, code[pc++]);

				case Op.insert2:
					emitCopySlot(lc + sp, lc + sp - 1);
					emitCopySlot(lc + sp - 1, lc + sp - 2);
					emitCopySlot(lc + sp - 2, lc + sp);

				case Op.insert3:
					emitCopySlot(lc + sp, lc + sp - 1);
					emitCopySlot(lc + sp - 1, lc + sp - 2);
					emitCopySlot(lc + sp - 2, lc + sp - 3);
					emitCopySlot(lc + sp - 3, lc + sp);

				// (the slot above is free: Resolve.depth's room)
				case Op.perm3:
					emitCopySlot(lc + sp, lc + sp - 2);
					emitCopySlot(lc + sp - 2, lc + sp - 3);
					emitCopySlot(lc + sp - 3, lc + sp);

				case Op.special_object | Op.check_ctor | Op.get_super
					if (op != Op.special_object || code[pc] == Special.THIS_FUNC || code[pc] == Special.NEW_TARGET):
					// (a constructor's prologue: from the meta entry where no Frame was made, its `at` word's bit 32 a
					// construction's)
					var slotArg = decode(op, code, pc, lc + sp);
					var a0 = arg0, a1 = arg1;
					pc += Op.SIZE[op];
					var contLbl = a.newLabel();
					var slowLbl = slowHelper(contLbl, RT_H_MISC_NF, op, a0, a1, slotArg, pc);
					if (op == Op.get_super) {
						var s = slotArg - 1;
						a.ldrb(Arm64.X9, Arm64.X21, s);
						a.cbnzW(Arm64.X9, slowLbl);
						a.ldrX(Arm64.X9, Arm64.X19, s);
						a.cbzX(Arm64.X9, slowLbl);
						a.ldurH(Arm64.X10, Arm64.X9, -8);
						a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
						a.tbzX(Arm64.X10, 0, slowLbl); // TF_JSOBJ
						a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
						a.tbnzX(Arm64.X10, proxyBit, slowLbl);
						a.ldrXByte(Arm64.X9, Arm64.X9, offObjProto);
						a.strX(Arm64.X9, Arm64.X19, s);
					} else {
						a.ldrX(Arm64.X9, Arm64.X23, 0);
						a.cbnzX(Arm64.X9, slowLbl);
						if (op == Op.special_object && a0 == Special.THIS_FUNC) {
							a.ldrX(Arm64.X9, Arm64.X23, 4);
						} else {
							a.ldrWByte(Arm64.X9, Arm64.X23, 44);
							a.tbzX(Arm64.X9, 0, slowLbl);
							if (op == Op.special_object) {
								// (fn, or a derived class's meta entry's self)
								var fnLbl = a.newLabel();
								a.ldrX(Arm64.X9, Arm64.X23, 4);
								a.ldrWByte(Arm64.X10, Arm64.X9, offFnKind);
								a.cmpWImm(Arm64.X10, JsFunction.DERIVED);
								a.bCond(Arm64.COND_NE, fnLbl);
								a.ldrX(Arm64.X9, Arm64.X23, 3);
								a.bind(fnLbl);
							}
						}
						if (op == Op.special_object) {
							a.strX(Arm64.X9, Arm64.X19, slotArg);
							a.strb(Arm64.XZR, Arm64.X21, slotArg);
						}
					}
					a.bind(contLbl);

				case Op.object | Op.fclosure | Op.array_from | Op.define_array_el
					| Op.append | Op.copy_data_properties | Op.set_name | Op.set_name_computed
					| Op.set_proto | Op.define_method | Op.define_method_computed | Op.regexp
					| Op.special_object | Op.rest | Op.apply
					| Op.close_loc
					| Op.get_array_el3
					| Op.for_in_start | Op.for_in_next
					| Op.perm4 | Op.perm5 | Op.insert4
					| Op.swap2 | Op.rot4l | Op.rot5l | Op.dup3
					| Op.for_of_start | Op.for_of_next | Op.iterator_close
					| Op.check_ctor | Op.check_ctor_return | Op.init_ctor
					| Op.get_super | Op.get_super_value | Op.set_home_object
					| Op.get_private_field | Op.put_private_field | Op.define_private_field
					| Op.add_brand | Op.check_brand | Op.define_class | Op.define_class_computed | Op.private_symbol:
					var slotArg = decode(op, code, pc, lc + sp);
					pc += Op.SIZE[op];
					// (a function's name right after it is made: one call, its constant's index + 1 its second number)
					if (op == Op.fclosure && pc < len && labelAt[pc] < 0 && code[pc] == Op.set_name) {
						arg1 = code[pc + 1] + 1;
						pc += 1 + Op.SIZE[Op.set_name];
					}
					if (op == Op.object || op == Op.for_in_next || op == Op.for_of_next || op == Op.fclosure || op == Op.array_from)
						helper(switch op {
							case Op.object: RT_STUB_OBJECT;
							case Op.array_from: RT_STUB_ARRAY;
							case Op.for_in_next: RT_STUB_FOR_IN_NEXT;
							case Op.for_of_next: RT_STUB_FOR_OF_NEXT;
							case _: RT_STUB_CLOSURE;
						}, op, arg0, arg1, slotArg, pc);
					else helper(RT_H_MISC_NF, op, arg0, arg1, slotArg, pc);

				case _:
					rejected = JitStats.op(op);
					return null;
			}
		}

		// Fallthrough off end of bytecode = return_undef
		a.b(epilogueUndef);

		// ---- Out-of-line slow stubs ----
		var si = 0;
		while (si < slowFns.length) slowFns[si++]();

		// ---- Epilogues ----
		a.bind(epilogueUndef);
		a.movzX(Arm64.X0, 1);
		a.b(epilogue);

		a.bind(epilogueThrow);
		a.movImm32(Arm64.X0, -2);

		a.bind(epilogue);
		a.ldpPost(Arm64.X29, Arm64.X30, 16);
		a.ret();

		// ---- OSR Entry Trampolines (2 instructions per loop header) ----
		var osrPcs:Array<Int> = null;
		var osrWordOffs:Array<Int> = null;
		var osrHeights:Array<Int> = null;
		for (t in backTargets) {
			if (spAt[t] >= 0) {
				var lbl = labelAt[t];
				if (lbl >= 0) {
					if (osrPcs == null) {
						osrPcs = [];
						osrWordOffs = [];
						osrHeights = [];
					}
					osrPcs.push(t);
					osrHeights.push(spAt[t]);
					osrWordOffs.push(a.code.length);
					a.stpPre(Arm64.X29, Arm64.X30, -16);
					a.b(lbl);
				}
			}
		}

		var words = a.finish();
		if (words == null) {
			if (!a.far) return build(b, true, spec);
			rejected = "branches too far";
			return null;
		}
		t.entry = JitMem.emitWords(words);
		if (JitTrace.wants(b)) {
			JitTrace.code(b, 'bytecode', JitTrace.bytecode(b));
			var hex = new StringBuf();
			for (w in words) for (k in 0...4) hex.add(StringTools.hex((w >>> (k * 8)) & 255, 2).toLowerCase());
			JitTrace.code(b, 'slots@${t.entry.toI64()}', hex.toString());
		}
		if (t.entry.isNull()) {
			rejected = "no executable memory";
			return null;
		}
		t.osrPcs = osrPcs;
		t.osrHeights = osrHeights;
		if (osrPcs != null) t.osrAddrs = [for (off in osrWordOffs) t.entry.add(off << 2)];
		t.enterFromHaxe = osrPcs != null || hasCalls || len >= 12;
		return t;
	}

	// Execute a SlotsJit-compiled function directly in-place on `f`'s Slots segment.
	// Returns true when handled (result in outIsNum / outNum / outVal); throws on JS exception.
	public static inline function run(f:Frame):Bool {
		var comp:SlotsCompiled = cast f.c.code.jitEntry;
		if (comp == null || !comp.enterFromHaxe) return false;
		return runAt(f, Ptr.nil());
	}

	// Execute a SlotsJit-compiled function unconditionally (used from jitSlotsCall / jitSlotsCallCtor).
	public static inline function runAlways(f:Frame):Bool {
		return runAt(f, Ptr.nil());
	}

	static function attachMir(comp:SlotsCompiled, m:Dynamic, isLoop:Bool):Void {
		comp.mir = m;
		var entry = MirJit.entryPtr(m);
		Mem.setPtr(comp.info, 40, entry);
		Mem.setPtr(comp.info, 48, MirJit.numConstsPtr(m));
		var flags = Mem.getI32(comp.info, 28) & ~(24 | 64);
		if (!entry.isNull() && MirJit.isLeafComp(m)) {
			MirJit.leafCtxPtr();
			flags |= 16;
		} else if (!entry.isNull() && MirJit.isBodyComp(m)) {
			flags |= 64;
		} else if (isLoop) {
			flags |= 8;
		}
		Mem.setI32(comp.info, 28, flags);
	}

	// Bails taken by direct leaf entries from compiled callers (tests).
	public static function mirLeafBails():Int {
		return rtTable.isNull() ? 0 : Mem.getI64(rtTable, RT_MIR_LEAF_BAILS * 8).toInt();
	}

	// Whether compiled callers enter `b`'s MIR directly (tests).
	public static function hasMir(b:Code):Bool {
		var comp:SlotsCompiled = cast b.jitEntry;
		return comp != null && comp.mir != null;
	}

	// Whether MirJit's callers can't enter `b` directly: many functions, or one MirJit rejected or compiled whole.
	public static function notLeaf(b:Null<Code>):Bool {
		if (b == null) return false;
		if (b == Code.POLY_CALLEE) return true;
		var comp:SlotsCompiled = b.jitState == 5 ? cast b.jitEntry : null;
		if (comp == null) return false;
		if (comp.mir != null) return !MirJit.isLeafComp(comp.mir);
		var e:Null<MirEntry> = comp.mirEntry;
		return e != null && e.tried && !e.pending && e.mir == null;
	}

	public static function isMirLeaf(b:Code):Bool {
		var comp:SlotsCompiled = b.jitState == 5 ? cast b.jitEntry : null;
		return comp != null && (Mem.getI32(comp.info, 28) & 16) != 0;
	}

	// (a MIR leaf its compiled callers stopped entering, its bails at 8: compiled again where it may be, a few times
	// at most, its caches by now seeing what made it bail, a second shape)
	// (a leaf its Haxe callers stopped entering after 8 bails: dropped, and compiled again once its calls have
	// counted down a budget anew, flipped where its last bail says)
	static function leafFailed(b:Code, comp:SlotsCompiled):Void {
		if (comp.mir == null || Mem.getI32(comp.info, 28) & 24 != 0 || Mem.getI32(comp.info, 36) < 8) return;
		dropLeaf(b, comp);
		Mem.setI32(comp.info, 32, 64 * CALL_UNITS);
	}

	static function dropLeaf(b:Code, comp:SlotsCompiled):Void {
		var e:Null<MirEntry> = comp.mirEntry;
		if (e == null || e.mir != comp.mir) return;
		if (Mem.getPtr(rtTable, RT_LEAF_BAIL_INFO * 8) == comp.info) MirJit.noteBail(null, b, Mem.getI64(rtTable, RT_LEAF_BAIL_ST * 8));
		comp.mir = null;
		Mem.setPtr(comp.info, 40, Ptr.nil());
		Mem.setI32(comp.info, 36, 0);
		if (b.mirRecompiles >= 3) return;
		b.mirRecompiles++;
		e.tried = false;
		e.mir = null;
		comp.specialized = false;
	}

	public static function tryTierUpMir(b:Code):Bool {
		var comp:SlotsCompiled = b.jitState == 5 ? cast b.jitEntry : null;
		if (comp == null || comp.mir != null) return comp != null && comp.mir != null;
		var hasLoop = codeHasLoop(b);
		var e:Null<MirEntry> = comp.mirEntry;
		if (e == null) return false;
		if (e.tried) {
			if (e.mir == null) return false;
			attachMir(comp, e.mir, hasLoop);
			return true;
		}
		e.tried = true;
		if (MirJit.async) {
			e.pending = MirJit.submit(b, new MirOwner(e, comp, hasLoop));
			return false;
		}
		var m = MirJit.compile(b);
		e.mir = m;
		if (m == null) return false;
		attachMir(comp, m, hasLoop);
		return true;
	}

	static function landMir(owner:Dynamic, m:Dynamic):Void {
		var o:MirOwner = owner;
		var comp:SlotsCompiled = o.comp;
		o.entry.pending = false;
		o.entry.mir = m;
		if (m == null || comp.mir != null) return;
		comp.specialized = true;
		Mem.setI32(comp.info, 32, 0);
		attachMir(comp, m, o.loop);
	}

	// Installs what the worker finished (tests: waits for all of it).
	public static function landMirs(wait = false):Void {
		if (wait) MirJit.flush(landMir) else MirJit.poll(landMir);
	}

	// a slab's bytes for a function `depth` deep: an entry for each call deeper, as far as Run.frames pools frames
	// (FAST_FRAMES: sj_frame finds a frame for every entry)
	static inline function slab(depth:Int):Int {
		var n = FAST_FRAMES - depth;
		return (n < 1 ? 1 : n > META_SLAB ? META_SLAB : n) * META;
	}

	static function share(at:Ptr, u:Dynamic, frames:Dynamic):Void {
		Mem.setRef(at, 0, u);
		Mem.setRef(at, 8, Run.UNINIT);
		Mem.setRef(at, 16, Run.currentGlobal());
		Mem.setRef(at, 24, frames);
		Mem.setRef(at, 32, Run.currentRealm);
		Mem.setRef(at, 40, Shapes.string);
		Mem.setRef(at, 48, Builtins.StringProto);
		Mem.setRef(at, 56, Shape.lookupMeta);
		Mem.setRef(at, 64, Shape.lookupKeys);
		Mem.setRef(at, 72, Builtins.ArrayProto);
		Mem.setRef(at, 80, Builtins.ObjectProto);
		Mem.setRef(at, 88, Shapes.object);
		Mem.setRef(at, 96, "");
		for (i in 0...typeofNames.length) Mem.setRef(at, (SH_TYPEOF + i) * 8, typeofNames[i]);
		Mem.setRef(at, SH_ARRAY_NEXT * 8, Builtins.stepping.length > 0 ? Builtins.stepping[0] : null);
		Mem.setRef(at, SH_ADDS * 8, adds);
		Mem.setRef(at, SH_ARRAY * 8, arrayTemplate);
		Mem.setRef(at, SH_NUMBER * 8, Builtins.globals.get("Number"));
	}


	// (MIR code after 8 bails, or one that taught it another guess: dropped, its slots code run instead)
	static function dropMir(b:Code, comp:SlotsCompiled, mir:Dynamic):Void {
		var m:Dynamic = mir;
		if (m.bails < 8 && !m.flipped || comp.mir != mir) return;
		if (JitTrace.on()) JitTrace.drop(b, "mir", m.flipped ? "feedback" : "8 bails");
		comp.mir = null;
		Mem.setI32(comp.info, 28, Mem.getI32(comp.info, 28) & ~(24 | 64));
		Mem.setPtr(comp.info, 40, Ptr.nil());
		var e:Null<MirEntry> = comp.mirEntry;
		// (what the bails taught it, the feedback the slots code gathered meanwhile: compile again, a few times at most;
		// a body only when a bail flipped something, its bails resumed in Haxe)
		if (e != null && e.mir == mir && b.mirRecompiles < 3 && (m.flipped || !MirJit.isBodyComp(m))) {
			b.mirRecompiles++;
			e.tried = false;
			e.mir = null;
			comp.specialized = false;
			Mem.setI32(comp.info, 32, 16 * CALL_UNITS);
		}
	}

	// Execute a SlotsJit-compiled function at `entryPtr` (or fastEntry when entryPtr is null).
	public static function runAt(f:Frame, entryPtr:Ptr):Bool {
		if (!Jit.enabled || !enabled) return false;
		if (MirJit.finished != MirJit.installed) MirJit.poll(landMir);
		var b = f.c.code;
		var comp:SlotsCompiled = cast b.jitEntry;
		if (comp == null) return false;
		var mir = comp.mir;
		if (mir != null && entryPtr.isNull() && (Mem.getI32(comp.info, 28) & 24) != 0) {
			var ok = MirJit.run(mir, f);
			dropMir(b, comp, mir);
			if (ok) {
				outIsNum = MirJit.outIsNum;
				outNum = MirJit.outNum;
				outVal = MirJit.outVal;
				return true;
			}
		}
		if (!comp.specialized && entryPtr.isNull()) {
			var bud = Mem.getI32(comp.info, 32);
			if (bud > CALL_UNITS) Mem.setI32(comp.info, 32, bud - CALL_UNITS)
			else maybeSpecialize(b);
		}

		var base = f.base;
		var info = comp.info;
		// Reserve a slab of shadow-stack meta entries (META bytes each) + the shared roots at X26 (SHARED bytes).
		var meta = Mem.tlsGet("rt_sp");
		var sharedMeta = meta.add(slab(Run.depth - 1));
		var nextMeta = sharedMeta.add(SHARED);
		Mem.tlsSet("rt_sp", nextMeta);
		if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
		Mem.setRef(meta, 0, f);
		Mem.setRef(meta, 8, b.consts);
		Mem.setRef(meta, 16, f.c.refs);
		Mem.setRef(meta, 24, f.self);
		share(sharedMeta, Lib.undef(), Run.jitFrames());

		var args = Mem.stack(72);
		Mem.setPtr(args, 64, Ptr.nil());
		Mem.setPtr(args, 0, f.S.ptr(base));
		Mem.setPtr(args, 8, Slots.nums.ptr(base));
		Mem.setPtr(args, 16, Slots.tags.ptr(base));
		Mem.setPtr(args, 24, Mem.getPtr(info, 8)); // numConsts
		Mem.setPtr(args, 32, meta);
		Mem.setPtr(args, 40, rtTable);
		Mem.setPtr(args, 48, sharedMeta); // metaLimit + shared roots [undef, UNINIT, globalObject, frames] (X26)
		Mem.setPtr(args, 56, entryPtr.isNull() ? Mem.getPtr(info, 0) : entryPtr);

		Mem.callRef2(stubEnter, f, args);
		Mem.tlsSet("rt_sp", meta);

		var status = Mem.getI32(args, 0);
		if (status == 1) {
			outIsNum = false;
			outVal = Lib.undef();
			return true;
		}
		if (status == -2) {
			var err:Dynamic = thrownError;
			thrownError = null;
			throw err;
		}
		var retIdx = base + (status >> 2);
		if (Slots.tags[retIdx]) {
			outIsNum = true;
			outNum = Slots.nums[retIdx];
		} else {
			outIsNum = false;
			outVal = StrRope.flattenIf(f.S[retIdx]);
		}
		return true;
	}

	// Unboxed direct-SlotsJit loop for Array.prototype.{forEach, map, filter, some, every, reduce}.
	// Reuses a single Frame + META_SLAB + args buffer across all elements with zero boxing of numbers or indices.
	// an array built-in's callback (Run's FOR_EACH to FIND_INDEX) run over arr compiled, its result put at dst: false
	// where it is not for this
	public static function runArrayHof(callerF:Frame, id:Int, arr:JsArray, argc:Int, argStart:Int, dst:Int):Bool {
		if (!Jit.enabled || !enabled || !available || argc < 1 || argc > 2) return false;
		var S = callerF.S, N = Slots.nums, T = Slots.tags;
		var rawFn:Dynamic = T[argStart] ? null : S[argStart];
		var jfn:JsFunction = Std.isOfType(rawFn, JsFunction) ? cast rawFn : null;
		var cc:Run.Closure = jfn != null && jfn.boundFn == null ? jfn.code : null;
		var cb = cc != null ? cc.code : null;
		var comp:SlotsCompiled = cb != null && cb.jitState == 5 ? cast cb.jitEntry : null;
		if (comp == null || arr.length == 0) return hofLoop(callerF, id, arr, argc, argStart, dst, 0);
		var len = Std.int(arr.length);
		// (each element a call toward MirJit, as the call stub counts them: compiled once this loop's calls have left
		// their feedback)
		var tierUp = false;
		if (!comp.specialized) {
			var bud = Mem.getI32(comp.info, 32);
			if (bud > len * CALL_UNITS) Mem.setI32(comp.info, 32, bud - len * CALL_UNITS) else tierUp = bud != 0;
		}
		if (MirJit.finished != MirJit.installed) MirJit.poll(landMir);
		var isReduce = id == Run.REDUCE, ac = cb.argCount;
		var cbase = Run.top;
		if (cbase < argStart + argc) cbase = argStart + argc;
		// (a callback MirJit made a leaf: entered as compiled callers enter it, no frame, a bail its element's slots call)
		var leaf = comp.mir != null && Mem.getI32(comp.info, 28) & 16 != 0 && ac <= (isReduce ? 4 : 3) && (!isReduce || argc >= 2)
			&& arr.bits == 0 && arr.shape == Shapes.array && arr.proto == Builtins.ArrayProto && arr.length <= 2147483647.0
			&& jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.realm == Run.currentRealm
			&& cb.funcKind == FuncKind.NORMAL && !cb.needArgs && cbase + cb.localCount + cb.maxStack <= Slots.end && Run.jitCleanArrayProto();
		var ok = if (!leaf) hofLoop(callerF, id, arr, argc, argStart, dst, 0) else {
			var u = Lib.undef();
			var cself:Dynamic = Run.thisOf(cb, !isReduce && argc >= 2 ? Run.boxAt(S, N, T, argStart + 1) : u);
			leafNums = id == Run.MAP || id == Run.FILTER && arr.nums != null ? [] : null;
			leafItems = id == Run.FILTER && arr.nums == null ? [] : null;
			leafAccIsNum = isReduce && T[argStart + 1];
			leafAccNum = leafAccIsNum ? N[argStart + 1] : 0.0;
			leafAccRef = isReduce && !leafAccIsNum ? S[argStart + 1] : u;
			var r = leafLoop(comp.mir, id, arr, len, cbase, ac, cself, cc.refs, cb.consts);
			if (r < 0) {
				// (an element not plain, or a bail: that element's call and the rest the loop's)
				if (leafBailed) {
					leafBail(comp.info, leafBailSt);
					var bails = Mem.getI32(comp.info, 36) + (leafBailSt == MirJit.YOUNG_FULL ? 0 : 1);
					Mem.setI32(comp.info, 36, bails);
					if (bails >= 8) Mem.setI32(comp.info, 28, Mem.getI32(comp.info, 28) & ~16);
				}
				hofLoop(callerF, id, arr, argc, argStart, dst, -1 - r);
			} else {
				var nums = leafNums, items = leafItems;
				leafNums = null;
				leafItems = null;
				switch id {
					case Run.REDUCE:
						T[dst] = leafAccIsNum;
						if (leafAccIsNum) N[dst] = leafAccNum else S[dst] = leafAccRef;
					case Run.FIND_INDEX:
						T[dst] = true;
						N[dst] = r < len ? r : -1;
					case Run.FIND:
						var an = arr.nums;
						if (r >= len) {
							T[dst] = false;
							S[dst] = u;
						} else if (an != null) {
							T[dst] = true;
							N[dst] = an[r];
						} else Run.storeVal(S, N, T, dst, arr.items[r]);
					case Run.MAP | Run.FILTER:
						var out = new JsArray(Builtins.ArrayProto, items, nums);
						out.length = id == Run.MAP ? len : nums != null ? nums.length : items.length;
						T[dst] = false;
						S[dst] = out;
					case _:
						T[dst] = false;
						S[dst] = id == Run.FOR_EACH ? u : id == Run.SOME ? r < len : r >= len;
				}
				leafAccRef = null;
				true;
			}
		}
		leafFailed(cb, comp);
		if (tierUp && !comp.specialized) {
			Mem.setI32(comp.info, 32, CALL_UNITS);
			maybeSpecialize(cb);
		}
		return ok;
	}

	// (runArrayHof's loop through SlotsJit: from 0, or from where a leaf left off, what it made so far in leafNums, leafItems
	// and leafAcc*)
	static function hofLoop(callerF:Frame, id:Int, arr:JsArray, argc:Int, argStart:Int, dst:Int, from:Int):Bool {
		if (!Jit.enabled || !enabled || !available) return false;
		if (argc < 1 || argc > 2) return false;
		if (arr.bits != 0 || arr.shape != Shapes.array || arr.proto != Builtins.ArrayProto || arr.length > 2147483647.0 || !Run.jitCleanArrayProto()) return false;
		var len = Std.int(arr.length);
		var S = callerF.S, N = Slots.nums, T = Slots.tags;
		if (T[argStart]) return false;
		var rawFn:Dynamic = S[argStart];
		if (!Std.isOfType(rawFn, JsFunction)) return false;
		var jfn:JsFunction = cast rawFn;
		var u = Lib.undef();
		var hasBoundSelf = false;
		var boundSelfVal:Dynamic = u;
		if (jfn.boundFn != null && jfn.boundArgs == null && jfn.bits & JsObject.PROXY == 0) {
			boundSelfVal = jfn.boundSelf;
			jfn = jfn.boundFn;
			hasBoundSelf = true;
		}
		var cc:Run.Closure = jfn.code;
		if (cc == null || jfn.kind >= JsFunction.BASE || jfn.bits & JsObject.PROXY != 0 || cc.realm != Run.currentRealm) return false;
		var cb = cc.code;
		if (cb.funcKind != FuncKind.NORMAL || cb.needArgs) return false;
		if (cb.code == null) Resolve.ensureCompiled(cb);
		if (cb.jitState == 0 || cb.jitState == 6) {
			if (len >= 4) {
				var sj = compile(cb);
				if (sj != null) {
					cb.jitEntry = sj;
					cb.jitState = 5;
				}
			}
		}
		if (cb.jitState != 5) return false;
		var comp:SlotsCompiled = cast cb.jitEntry;
		if (comp == null) return false;

		var lc = cb.localCount, ac = cb.argCount;
		var frameSize = lc + cb.maxStack;
		var cbase = Run.top;
		if (cbase < argStart + argc) cbase = argStart + argc;
		if (cbase + frameSize > Slots.end || Run.depth >= FAST_FRAMES) return false;
		var frames = Run.jitFrames();
		var d = Run.depth;
		var nf = frames[d];
		if (nf == null) return false;

		var isReduce = id == Run.REDUCE;
		var isFind = id == Run.FIND || id == Run.FIND_INDEX;
		var rawSelf:Dynamic = hasBoundSelf ? boundSelfVal : (!isReduce && argc >= 2 ? Run.boxAt(S, N, T, argStart + 1) : u);
		var cself:Dynamic = Run.thisOf(cb, rawSelf);

		// Empty array fast paths (before allocating meta slab)
		if (len == 0) {
			if (isReduce) {
				if (argc < 2) Lib.error("TypeError", "Reduce of empty array with no initial value");
				Run.copySlot(S, N, T, dst, argStart + 1);
				return true;
			}
			if (id == Run.FIND_INDEX) {
				T[dst] = true;
				N[dst] = -1.0;
				return true;
			}
			T[dst] = false;
			var emptyRes:Dynamic = switch id {
				case Run.FOR_EACH | Run.FIND: u;
				case Run.MAP | Run.FILTER: (new JsArray(Builtins.ArrayProto, [], null) : JsObject);
				case Run.SOME: false;
				case _: true; // EVERY
			};
			S[dst] = emptyRes;
			return true;
		}

		var err:Dynamic = null;
		var thrown = false;
		var outNums:Null<Array<Float>> = null;
		var outItems:Null<Array<Dynamic>> = null;
		var boolRes = id == Run.EVERY;
		var foundIdx = -1;
		var foundIsNum = false;
		var foundNum = 0.0;
		var foundRef:Dynamic = u;
		var accIsNum = false;
		var accNum = 0.0;
		var accRef:Dynamic = u;
		var accSet = false;
		var k = 0;

		// (a map's results kept as numbers while they are, whatever its array's elements)
		if (id == Run.MAP) {
			outNums = [];
		} else if (id == Run.FILTER) {
			if (arr.nums != null) outNums = [] else outItems = [];
		} else if (isReduce && argc >= 2) {
			accIsNum = T[argStart + 1];
			if (accIsNum) accNum = N[argStart + 1] else accRef = S[argStart + 1];
			accSet = true;
		}

		var hole = Lib.hole;
		var needIdx = isReduce ? ac > 2 : ac > 1;
		var needArr = isReduce ? ac > 3 : ac > 2;
		var initFrom = isReduce ? (ac < 4 ? ac : 4) : (ac < 3 ? ac : 3);
		if (initFrom > lc) initFrom = lc;

		var present = false, elIsNum = false, elNum = 0.0;
		var elRef:Dynamic = null;
		// (one try for the loop, not one an element: a throw out of the callback's call resumes there, its element's
		// value then taken as the call's; one elsewhere leaves)
		var calling = false, resumed = false;
		if (from > 0) {
			k = from;
			outNums = leafNums;
			outItems = leafItems;
			accIsNum = leafAccIsNum;
			accNum = leafAccNum;
			accRef = leafAccRef;
			accSet = isReduce;
			leafNums = null;
			leafItems = null;
			leafAccRef = null;
		}
		{
			// Set up Frame & META_SLAB ONCE for the entire array loop!
			var oldTop = Run.top, oldDepth = Run.depth, prevActive = Run.activeDepth;
			var info = comp.info;
			var fastEntry = Mem.getPtr(info, 0);
			var refsPtr = S.ptr(cbase);

			nf.fn = jfn;
			nf.c = cc;
			nf.self = cself;
			nf.newTarget = u;
			nf.args = null;
			nf.caller = callerF;
			nf.S = S;
			nf.base = cbase;
			nf.stackBase = cbase + lc;
			nf.sp = cbase + lc;
			nf.pc = 0;
			nf.savedTop = oldTop;

			var meta = Mem.tlsGet("rt_sp");
			var sharedMeta = meta.add(slab(d));
			var nextMeta = sharedMeta.add(SHARED);
			Mem.tlsSet("rt_sp", nextMeta);
			if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
			Mem.setRef(meta, 0, nf);
			Mem.setRef(meta, 8, cb.consts);
			Mem.setRef(meta, 16, cc.refs);
			Mem.setRef(meta, 24, cself);
			share(sharedMeta, u, frames);

			var args = Mem.stack(72);
			Mem.setPtr(args, 64, Ptr.nil());
			Mem.setPtr(args, 8, N.ptr(cbase));
			Mem.setPtr(args, 16, T.ptr(cbase));
			Mem.setPtr(args, 24, Mem.getPtr(info, 8));
			Mem.setPtr(args, 32, meta);
			Mem.setPtr(args, 40, rtTable);
			Mem.setPtr(args, 48, sharedMeta);
			Mem.setPtr(args, 56, fastEntry);

			Run.top = cbase + frameSize;
			Run.depth = d + 1;
			if (d + 1 > Run.highDepth) Run.highDepth = d + 1;
			Run.activeDepth = d;

			try {
				while (true) {
					try {
						while (k < len) {
							var status = 0;
							if (resumed) resumed = false;
							else {
								present = false;
								elIsNum = false;
								elNum = 0.0;
								elRef = null;

								if (arr.shape == Shapes.array && arr.bits == 0) {
									var an = arr.nums;
									if (an != null) {
										if (k < an.length) {
											elIsNum = true;
											elNum = an[k];
											present = true;
										} else {
											var ks = Seed.numberText(k);
											if (Lib.has(arr, ks)) {
												elRef = Lib.get(arr, k);
												present = true;
											}
										}
									} else {
										var ai = arr.items;
										if (ai != null && k < ai.length) {
											var raw:Dynamic = ai[k];
											if (!Lib.same(raw, hole)) {
												elRef = raw;
												present = true;
											} else {
												var ks = Seed.numberText(k);
												if (Lib.has(arr, ks)) {
													elRef = Lib.get(arr, k);
													present = true;
												}
											}
										} else {
											var ks = Seed.numberText(k);
											if (Lib.has(arr, ks)) {
												elRef = Lib.get(arr, k);
												present = true;
											}
										}
									}
								} else {
									var ks = Seed.numberText(k);
									if (Lib.has(arr, ks)) {
										elRef = Lib.get(arr, k);
										present = true;
									}
								}

								if (!present) {
									if (isFind) {
										elIsNum = false;
										elRef = u;
									} else {
										k++;
										continue;
									}
								}

								if (isReduce && !accSet) {
									if (elIsNum) {
										accIsNum = true;
										accNum = elNum;
									} else if (Std.isOfType(elRef, Float)) {
										accIsNum = true;
										accNum = (elRef : Float);
									} else {
										accIsNum = false;
										accRef = elRef;
									}
									accSet = true;
									k++;
									continue;
								}

								// Populate callback arguments in Slots[cbase..]
								if (isReduce) {
									if (ac > 0) {
										T[cbase] = accIsNum;
										if (accIsNum) N[cbase] = accNum else S[cbase] = accRef;
									}
									if (ac > 1) {
										if (elIsNum) {
											T[cbase + 1] = true;
											N[cbase + 1] = elNum;
										} else {
											Run.storeVal(S, N, T, cbase + 1, elRef);
										}
									}
									if (needIdx) {
										T[cbase + 2] = true;
										N[cbase + 2] = k;
									}
									if (needArr) {
										T[cbase + 3] = false;
										S[cbase + 3] = arr;
									}
								} else {
									if (ac > 0) {
										if (elIsNum) {
											T[cbase] = true;
											N[cbase] = elNum;
										} else {
											Run.storeVal(S, N, T, cbase, elRef);
										}
									}
									if (needIdx) {
										T[cbase + 1] = true;
										N[cbase + 1] = k;
									}
									if (needArr) {
										T[cbase + 2] = false;
										S[cbase + 2] = arr;
									}
								}
								var li = initFrom;
								while (li < lc) {
									T[cbase + li] = false;
									S[cbase + li] = u;
									li++;
								}

								nf.pc = 0;
								nf.sp = cbase + lc;
								Mem.setPtr(args, 0, refsPtr);
								calling = true;
								Mem.callRef2(stubEnter, nf, args);
								calling = false;
								status = Mem.getI32(args, 0);
								if (status == -2) {
									var je:Dynamic = thrownError;
									thrownError = null;
									var at = Run.activeDepth;
									Run.activeDepth = prevActive;
									var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
									Run.top = cbase + frameSize;
									Run.depth = d + 1;
									Run.activeDepth = d;
									Run.storeVal(S, N, T, cbase, rv);
									status = 0;
								}
							}

							switch id {
								case Run.FOR_EACH:
								case Run.MAP:
									var retIsNum = false;
									var retNum = 0.0;
									var retRef:Dynamic = u;
									if (status != 1) {
										var ri = cbase + (status >> 2);
										if (T[ri]) {
											retIsNum = true;
											retNum = N[ri];
										} else {
											retRef = StrRope.flattenIf(S[ri]);
										}
									}
									if (outNums != null) {
										if (retIsNum && outNums.length == k) {
											outNums.push(retNum);
										} else {
											outItems = [for (x in outNums) (x : Dynamic)];
											outNums = null;
											while (outItems.length < k) outItems.push(hole);
											outItems.push(retIsNum ? (retNum : Dynamic) : retRef);
										}
									} else {
										while (outItems.length < k) outItems.push(hole);
										outItems.push(retIsNum ? (retNum : Dynamic) : retRef);
									}
								case Run.FILTER:
									var truthy = false;
									if (status != 1) {
										var ri = cbase + (status >> 2);
										truthy = T[ri] ? { var dv = N[ri]; dv != 0.0 && dv == dv; } : Seed.truth(S[ri]);
									}
									if (truthy) {
										if (outNums != null) {
											if (elIsNum) outNums.push(elNum)
											else {
												outItems = [for (x in outNums) (x : Dynamic)];
												outNums = null;
												outItems.push(elRef);
											}
										} else {
											outItems.push(elIsNum ? (elNum : Dynamic) : elRef);
										}
									}
								case Run.SOME:
									var truthy = false;
									if (status != 1) {
										var ri = cbase + (status >> 2);
										truthy = T[ri] ? { var dv = N[ri]; dv != 0.0 && dv == dv; } : Seed.truth(S[ri]);
									}
									if (truthy) {
										boolRes = true;
										break;
									}
								case Run.EVERY:
									var truthy = false;
									if (status != 1) {
										var ri = cbase + (status >> 2);
										truthy = T[ri] ? { var dv = N[ri]; dv != 0.0 && dv == dv; } : Seed.truth(S[ri]);
									}
									if (!truthy) {
										boolRes = false;
										break;
									}
								case Run.FIND | Run.FIND_INDEX:
									var truthy = false;
									if (status != 1) {
										var ri = cbase + (status >> 2);
										truthy = T[ri] ? { var dv = N[ri]; dv != 0.0 && dv == dv; } : Seed.truth(S[ri]);
									}
									if (truthy) {
										foundIdx = k;
										foundIsNum = elIsNum;
										foundNum = elNum;
										foundRef = elRef;
										break;
									}
								case _: // REDUCE
									if (status == 1) {
										accIsNum = false;
										accRef = u;
									} else {
										var ri = cbase + (status >> 2);
										accIsNum = T[ri];
										if (accIsNum) accNum = N[ri] else accRef = StrRope.flattenIf(S[ri]);
									}
							}
							k++;
						}
						break;
					} catch (je:Dynamic) {
						if (!calling) throw je;
						calling = false;
						var at = Run.activeDepth;
						Run.activeDepth = prevActive;
						var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
						Run.top = cbase + frameSize;
						Run.depth = d + 1;
						Run.activeDepth = d;
						Run.storeVal(S, N, T, cbase, rv);
						resumed = true;
					}
				}
			} catch (e:Dynamic) {
				err = e;
				thrown = true;
			}

			Mem.tlsSet("rt_sp", meta);
			Run.top = oldTop;
			Run.depth = oldDepth;
			Run.activeDepth = prevActive;
		}

		if (thrown) throw err;
		if (isReduce) {
			if (!accSet) Lib.error("TypeError", "Reduce of empty array with no initial value");
			T[dst] = accIsNum;
			if (accIsNum) N[dst] = accNum else S[dst] = accRef;
			return true;
		}
		if (id == Run.FIND_INDEX) {
			T[dst] = true;
			N[dst] = foundIdx;
			return true;
		}
		if (id == Run.FIND) {
			if (foundIdx < 0) {
				T[dst] = false;
				S[dst] = u;
			} else if (foundIsNum) {
				T[dst] = true;
				N[dst] = foundNum;
			} else {
				Run.storeVal(S, N, T, dst, foundRef);
			}
			return true;
		}
		T[dst] = false;
		var hofRes:Dynamic = switch id {
			case Run.FOR_EACH: u;
			case Run.MAP:
				var out = new JsArray(Builtins.ArrayProto, outItems, outNums);
				out.length = len;
				(out : JsObject);
			case Run.FILTER:
				var out = new JsArray(Builtins.ArrayProto, outItems, outNums);
				out.length = outNums != null ? outNums.length : outItems.length;
				(out : JsObject);
			case _: boolRes; // SOME | EVERY
		};
		S[dst] = hofRes;
		return true;
	}

	// (leafLoop's: a reduce's accumulator, a map's or a filter's results so far, whether it stopped for a bail)
	static var leafAccIsNum = false;
	static var leafAccNum = 0.0;
	static var leafAccRef:Dynamic = null;
	static var leafNums:Null<Array<Float>> = null;
	static var leafItems:Null<Array<Dynamic>> = null;
	static var leafBailed = false;
	static var leafBailSt:I64 = (0 : I64);

	// (a leaf's bail from Haxe, recorded as the call stub records its own)
	static inline function leafBail(info:Ptr, st:I64):Void {
		Mem.setI64(rtTable, RT_LEAF_BAIL_ST * 8, st);
		Mem.setPtr(rtTable, RT_LEAF_BAIL_INFO * 8, info);
	}

	// (a leaf callback over arr's elements, plain ones, from 0, as runArrayHof's loop: for find, findIndex and some
	// the first whose result is truthy, for every the first falsy, else len; -1 - k where element k is not plain or
	// its call bailed, nothing of that call done)
	static function leafLoop(leaf:Dynamic, id:Int, arr:JsArray, len:Int, cbase:Int, ac:Int, self:Dynamic, refs:Dynamic, consts:Dynamic):Int {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags, hole = Lib.hole, u = Lib.undef();
		var refsPtr = S.ptr(cbase), numsPtr = N.ptr(cbase), tagsPtr = T.ptr(cbase);
		var yes = Mem.getPtr(rtTable, RT_BOOL_TRUE * 8).toI64(), no = Mem.getPtr(rtTable, RT_BOOL_FALSE * 8).toI64();
		var isReduce = id == Run.REDUCE, at = isReduce ? cbase + 1 : cbase, extra = isReduce ? 1 : 0;
		var stop = id == Run.EVERY ? -1 : id == Run.FIND || id == Run.FIND_INDEX || id == Run.SOME ? 1 : 0;
		leafBailed = false;
		var ctx = MirJit.leafCtx(leaf, self, refs, consts);
		if (ctx.isNull()) {
			leafBailSt = -1;
			leafBailed = true;
			return -1;
		}
		var k = 0;
		while (k < len) {
			if (arr.shape != Shapes.array || arr.bits != 0) return -1 - k;
			var an = arr.nums, elIsNum = an != null, elNum = 0.0, elRef:Dynamic = null;
			if (elIsNum) {
				if (k >= an.length) return -1 - k;
				elNum = an[k];
				T[at] = true;
				N[at] = elNum;
			} else {
				var ai = arr.items;
				if (ai == null || k >= ai.length) return -1 - k;
				elRef = ai[k];
				if (Lib.same(elRef, hole)) return -1 - k;
				Run.storeVal(S, N, T, at, elRef);
			}
			if (isReduce) {
				T[cbase] = leafAccIsNum;
				if (leafAccIsNum) N[cbase] = leafAccNum else S[cbase] = leafAccRef;
			}
			if (ac > 1 + extra) {
				T[at + 1] = true;
				N[at + 1] = k;
			}
			if (ac > 2 + extra) {
				T[at + 2] = false;
				S[at + 2] = arr;
			}
			var st:I64 = MirJit.leafAt(leaf, ctx, refsPtr, numsPtr, tagsPtr);
			if (st < (0 : I64)) {
				leafBailSt = st;
				leafBailed = true;
				return -1 - k;
			}
			switch id {
				case Run.MAP | Run.REDUCE:
					var isNum = st == (0 : I64), n = isNum ? N[cbase] : 0.0;
					var v:Dynamic = isNum ? null : st == (1 : I64) ? u : st == (2 : I64) ? null : StrRope.flattenIf(Mem.obj(Ptr.ofI64(st)));
					if (isReduce) {
						leafAccIsNum = isNum;
						if (isNum) leafAccNum = n else leafAccRef = v;
					} else if (leafNums != null && isNum) leafNums.push(n);
					else {
						if (leafNums != null) {
							leafItems = [for (x in leafNums) (x : Dynamic)];
							leafNums = null;
						}
						leafItems.push(isNum ? (n : Dynamic) : v);
					}
				case Run.FOR_EACH:
				case _:
					var truthy = st == (0 : I64) ? { var dv = N[cbase]; dv != 0.0 && dv == dv; } : st == yes ? true : st == no || st <= (2 : I64) ? false : Seed.truth(Mem.obj(Ptr.ofI64(st)));
					if (id == Run.FILTER) {
						if (truthy) {
							if (leafNums != null && elIsNum) leafNums.push(elNum);
							else {
								if (leafNums != null) {
									leafItems = [for (x in leafNums) (x : Dynamic)];
									leafNums = null;
								}
								leafItems.push(elIsNum ? (elNum : Dynamic) : elRef);
							}
						}
					} else if (truthy == (stop > 0)) return k;
			}
			k++;
		}
		return len;
	}

	static inline var SORT_RUN = 32;

	// (the running sort's comparator where MirJit made it a leaf, and what entering it takes)
	static var sortLeaf:Dynamic = null;
	static var sortSelf:Dynamic = null;
	static var sortRefs:Dynamic = null;
	static var sortConsts:Dynamic = null;
	static var sortComp:Null<SlotsCompiled> = null;

	// (a comparison by the sort's leaf comparator: its sign, 2 where it bailed or there is none)
	static function leafCmp(refsPtr:Ptr, cbase:Int):Int {
		var N = Slots.nums;
		var st:I64 = MirJit.callLeaf(sortLeaf, refsPtr, N.ptr(cbase), Slots.tags.ptr(cbase), sortSelf, sortRefs, sortConsts);
		if (st >= (0 : I64)) {
			var r = st == (0 : I64) ? N[cbase] : st <= (2 : I64) ? 0.0 : Seed.numeric(StrRope.flattenIf(Mem.obj(Ptr.ofI64(st))));
			// (no branch on the sign: a sort's comparisons go either way at random)
			return (r > 0 ? 1 : 0) - (r < 0 ? 1 : 0);
		}
		leafBail(sortComp.info, st);
		var bails = Mem.getI32(sortComp.info, 36) + (st == MirJit.YOUNG_FULL ? 0 : 1);
		Mem.setI32(sortComp.info, 36, bails);
		if (bails >= 8) {
			Mem.setI32(sortComp.info, 28, Mem.getI32(sortComp.info, 28) & ~16);
			sortLeaf = null;
		}
		return 2;
	}

	static inline function cmpNumPair(nf:Frame, args:Ptr, refsPtr:Ptr, S:Refs, N:Nums, T:Tags, cbase:Int, ac:Int, lc:Int, frameSize:Int, d:Int, prevActive:Int, u:Dynamic, x:Float, y:Float):Int {
		var r = 2;
		if (sortLeaf != null) {
			T[cbase] = true;
			N[cbase] = x;
			T[cbase + 1] = true;
			N[cbase + 1] = y;
			r = leafCmp(refsPtr, cbase);
		}
		return r != 2 ? r : cmpNumSlots(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, x, y);
	}

	static inline function cmpItemPair(nf:Frame, args:Ptr, refsPtr:Ptr, S:Refs, N:Nums, T:Tags, cbase:Int, ac:Int, lc:Int, frameSize:Int, d:Int, prevActive:Int, u:Dynamic, x:Dynamic, y:Dynamic):Int {
		var r = 2;
		if (sortLeaf != null) {
			Run.storeVal(S, N, T, cbase, x);
			Run.storeVal(S, N, T, cbase + 1, y);
			r = leafCmp(refsPtr, cbase);
		}
		return r != 2 ? r : cmpItemSlots(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, x, y);
	}

	static function cmpNumSlots(nf:Frame, args:Ptr, refsPtr:Ptr, S:Refs, N:Nums, T:Tags, cbase:Int, ac:Int, lc:Int, frameSize:Int, d:Int, prevActive:Int, u:Dynamic, x:Float, y:Float):Int {
		if (ac > 0) {
			T[cbase] = true;
			N[cbase] = x;
		}
		if (ac > 1) {
			T[cbase + 1] = true;
			N[cbase + 1] = y;
		}
		var li = ac < 2 ? ac : 2;
		while (li < lc) {
			T[cbase + li] = false;
			S[cbase + li] = u;
			li++;
		}
		nf.pc = 0;
		nf.sp = cbase + lc;
		Mem.setPtr(args, 0, refsPtr);
		var status = 0;
		try {
			Mem.callRef2(stubEnter, nf, args);
			status = Mem.getI32(args, 0);
			if (status == -2) {
				var je:Dynamic = thrownError;
				thrownError = null;
				var at = Run.activeDepth;
				Run.activeDepth = prevActive;
				var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
				Run.top = cbase + frameSize;
				Run.depth = d + 1;
				Run.activeDepth = d;
				var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
				return r > 0 ? 1 : r < 0 ? -1 : 0;
			}
		} catch (je:Dynamic) {
			var at = Run.activeDepth;
			Run.activeDepth = prevActive;
			var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
			Run.top = cbase + frameSize;
			Run.depth = d + 1;
			Run.activeDepth = d;
			var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
			return r > 0 ? 1 : r < 0 ? -1 : 0;
		}
		if (status == 1) return 0;
		var ri = cbase + (status >> 2);
		var r:Float = T[ri] ? N[ri] : Seed.numeric(StrRope.flattenIf(S[ri]));
		return r > 0 ? 1 : r < 0 ? -1 : 0;
	}

	static function cmpItemSlots(nf:Frame, args:Ptr, refsPtr:Ptr, S:Refs, N:Nums, T:Tags, cbase:Int, ac:Int, lc:Int, frameSize:Int, d:Int, prevActive:Int, u:Dynamic, x:Dynamic, y:Dynamic):Int {
		if (ac > 0) Run.storeVal(S, N, T, cbase, x);
		if (ac > 1) Run.storeVal(S, N, T, cbase + 1, y);
		var li = ac < 2 ? ac : 2;
		while (li < lc) {
			T[cbase + li] = false;
			S[cbase + li] = u;
			li++;
		}
		nf.pc = 0;
		nf.sp = cbase + lc;
		Mem.setPtr(args, 0, refsPtr);
		var status = 0;
		try {
			Mem.callRef2(stubEnter, nf, args);
			status = Mem.getI32(args, 0);
			if (status == -2) {
				var je:Dynamic = thrownError;
				thrownError = null;
				var at = Run.activeDepth;
				Run.activeDepth = prevActive;
				var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
				Run.top = cbase + frameSize;
				Run.depth = d + 1;
				Run.activeDepth = d;
				var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
				return r > 0 ? 1 : r < 0 ? -1 : 0;
			}
		} catch (je:Dynamic) {
			var at = Run.activeDepth;
			Run.activeDepth = prevActive;
			var rv:Dynamic = Run.jitResumeThrow(nf, je, at);
			Run.top = cbase + frameSize;
			Run.depth = d + 1;
			Run.activeDepth = d;
			var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
			return r > 0 ? 1 : r < 0 ? -1 : 0;
		}
		if (status == 1) return 0;
		var ri = cbase + (status >> 2);
		var r:Float = T[ri] ? N[ri] : Seed.numeric(StrRope.flattenIf(S[ri]));
		return r > 0 ? 1 : r < 0 ? -1 : 0;
	}

	// Stable unboxed TimSort for Array.prototype.sort / toSorted on dense Float arrays with a SlotsJit comparator.
	public static function sortNums(a:Array<Float>, rawFn:JsFunction):Bool {
		var n = a.length;
		if (n < 2) return true;
		if (!Jit.enabled || !enabled || !available) return false;
		var jfn = rawFn;
		var u = Lib.undef();
		var rawSelf:Dynamic = u;
		if (jfn.boundFn != null && jfn.boundArgs == null && jfn.bits & JsObject.PROXY == 0) {
			rawSelf = jfn.boundSelf;
			jfn = jfn.boundFn;
		}
		var cc:Run.Closure = jfn.code;
		if (cc == null || jfn.kind >= JsFunction.BASE || jfn.bits & JsObject.PROXY != 0 || cc.realm != Run.currentRealm) return false;
		var cb = cc.code;
		if (cb.funcKind != FuncKind.NORMAL || cb.needArgs) return false;
		if (cb.code == null) Resolve.ensureCompiled(cb);
		if (byNum(a, cb)) return true;
		if ((cb.jitState == 0 || cb.jitState == 6) && n >= 4) {
			var sj = compile(cb);
			if (sj != null) {
				cb.jitEntry = sj;
				cb.jitState = 5;
			}
		}
		if (cb.jitState != 5) return false;
		var comp:SlotsCompiled = cast cb.jitEntry;
		if (comp == null) return false;
		// (each comparison a call toward MirJit, as the call stub counts them; n of them, the fewest a sort makes)
		var tierUp = false;
		if (!comp.specialized) {
			var bud = Mem.getI32(comp.info, 32);
			if (bud > n * CALL_UNITS) Mem.setI32(comp.info, 32, bud - n * CALL_UNITS) else tierUp = bud != 0;
		}
		if (MirJit.finished != MirJit.installed) MirJit.poll(landMir);

		var lc = cb.localCount, ac = cb.argCount;
		var frameSize = lc + cb.maxStack;
		var cbase = Run.top;
		if (cbase + frameSize > Slots.end || Run.depth >= FAST_FRAMES) return false;
		var frames = Run.jitFrames();
		var d = Run.depth;
		var nf = frames[d];
		if (nf == null) return false;

		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		var oldTop = Run.top, oldDepth = Run.depth, prevActive = Run.activeDepth;
		var info = comp.info;
		var fastEntry = Mem.getPtr(info, 0);
		var refsPtr = S.ptr(cbase);
		var cself:Dynamic = Run.thisOf(cb, rawSelf);
		var prevLeaf = sortLeaf, prevSelf:Dynamic = sortSelf, prevRefs:Dynamic = sortRefs, prevConsts:Dynamic = sortConsts, prevComp = sortComp;
		sortLeaf = comp.mir != null && Mem.getI32(comp.info, 28) & 16 != 0 && cb.argCount <= 2 ? comp.mir : null;
		sortSelf = cself;
		sortRefs = cc.refs;
		sortConsts = cb.consts;
		sortComp = comp;

		nf.fn = jfn;
		nf.c = cc;
		nf.self = cself;
		nf.newTarget = u;
		nf.args = null;
		nf.caller = d > 0 ? frames[d - 1] : null;
		nf.S = S;
		nf.base = cbase;
		nf.stackBase = cbase + lc;
		nf.sp = cbase + lc;
		nf.pc = 0;
		nf.savedTop = oldTop;

		var meta = Mem.tlsGet("rt_sp");
		var sharedMeta = meta.add(slab(d));
		var nextMeta = sharedMeta.add(SHARED);
		Mem.tlsSet("rt_sp", nextMeta);
		if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
		Mem.setRef(meta, 0, nf);
		Mem.setRef(meta, 8, cb.consts);
		Mem.setRef(meta, 16, cc.refs);
		Mem.setRef(meta, 24, cself);
		share(sharedMeta, u, frames);

		var args = Mem.stack(72);
		Mem.setPtr(args, 64, Ptr.nil());
		Mem.setPtr(args, 8, N.ptr(cbase));
		Mem.setPtr(args, 16, T.ptr(cbase));
		Mem.setPtr(args, 24, Mem.getPtr(info, 8));
		Mem.setPtr(args, 32, meta);
		Mem.setPtr(args, 40, rtTable);
		Mem.setPtr(args, 48, sharedMeta);
		Mem.setPtr(args, 56, fastEntry);

		Run.top = cbase + frameSize;
		Run.depth = d + 1;
		if (d + 1 > Run.highDepth) Run.highDepth = d + 1;
		Run.activeDepth = d;

		var err:Dynamic = null;
		var thrown = false;
		try {
			var bounds = [0];
			var lo = 0;
			while (lo < n) {
				var hi = lo + 1;
				if (hi < n) {
					if (cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi], a[lo]) < 0) {
						while (hi + 1 < n && cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi + 1], a[hi]) < 0) hi++;
						var i = lo, j = hi;
						while (i < j) {
							var x = a[i];
							a[i++] = a[j];
							a[j--] = x;
						}
					} else {
						while (hi + 1 < n && cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi + 1], a[hi]) >= 0) hi++;
					}
					hi++;
				}
				var end = lo + SORT_RUN < n ? lo + SORT_RUN : n;
				if (hi < end) {
					for (i in hi...end) {
						var x = a[i];
						var l = lo, r = i;
						while (l < r) {
							var m = (l + r) >> 1;
							if (cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, x, a[m]) < 0) r = m else l = m + 1;
						}
						var j = i;
						while (j > l) {
							a[j] = a[j - 1];
							j--;
						}
						a[l] = x;
					}
					hi = end;
				}
				bounds.push(hi);
				lo = hi;
			}
			var scratch:Array<Float> = [];
			while (bounds.length > 2) {
				var next = [0], k = 0;
				while (k + 2 < bounds.length) {
					var mlo = bounds[k], mid = bounds[k + 1], mhi = bounds[k + 2];
					if (cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[mid - 1], a[mid]) > 0) {
						var leftLen = mid - mlo;
						for (x in 0...leftLen) scratch[x] = a[mlo + x];
						var i = 0, j = mid, w = mlo;
						while (i < leftLen && j < mhi) {
							if (cmpNumPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, scratch[i], a[j]) <= 0) a[w++] = scratch[i++] else a[w++] = a[j++];
						}
						while (i < leftLen) a[w++] = scratch[i++];
					}
					next.push(mhi);
					k += 2;
				}
				if (k + 1 < bounds.length) next.push(bounds[k + 1]);
				bounds = next;
			}
		} catch (e:Dynamic) {
			err = e;
			thrown = true;
		}

		Mem.tlsSet("rt_sp", meta);
		Run.top = oldTop;
		Run.depth = oldDepth;
		Run.activeDepth = prevActive;
		sortLeaf = prevLeaf;
		sortSelf = prevSelf;
		sortRefs = prevRefs;
		sortConsts = prevConsts;
		sortComp = prevComp;
		leafFailed(cb, comp);
		if (tierUp && !comp.specialized) {
			Mem.setI32(comp.info, 32, CALL_UNITS);
			maybeSpecialize(cb);
		}
		if (thrown) throw err;
		return true;
	}

	// Stable TimSort for Array.prototype.sort / toSorted on boxed/object arrays with a SlotsJit comparator.
	// Map and Set's forEach with a compiled callback: entered from here, no call through Lib.call3 per entry
	public static function mapEach(m:JsMap, fn:JsFunction, self:Dynamic):Bool {
		// (the caller's stack: open's would not outlive it)
		var c = Callback.open(fn, self, m.count, Mem.stack(72));
		if (c == null) return false;
		var i = 0;
		try {
			while (true) {
				try {
					while (i < m.keys.length) {
						if (m.active[i]) c.call3(m.values[i], m.keys[i], m);
						i++;
					}
					break;
				} catch (e:Dynamic) {
					if (!c.calling) throw e;
					c.resume(e);
					i++;
				}
			}
		} catch (e:Dynamic) {
			c.close();
			throw e;
		}
		c.close();
		return true;
	}

	// (a comparator a.k - b.k or b.k - a.k over objects whose k is their own
	// data property, a finite number: it has no effect, so each key read once
	// and the keys sorted stand in for its n log n calls)
	static function byKey(a:Array<Dynamic>, cb:Code):Bool {
		var c = cb.code;
		if (c.length != 8 || cb.argCount != 2 || c[0] != Op.get_loc_field || c[3] != Op.get_loc_field || c[6] != Op.sub || c[7] != Op.return_) return false;
		var l0 = c[1], l1 = c[4];
		if (l0 + l1 != 1 || l0 == l1) return false;
		var key = keyOf(cb.consts[c[2]]);
		if (key == null || key != keyOf(cb.consts[c[5]])) return false;
		var n = a.length;
		var keys = new Vector<Float>(n);
		for (i in 0...n) {
			var o:Dynamic = a[i];
			if (!Std.isOfType(o, JsObject)) return false;
			var obj:JsObject = cast o;
			if (obj.form != Form.PLAIN || obj.bits & JsObject.PROXY != 0 || obj.layout != null) return false;
			var s = obj.shape.slotOf(key);
			if (s < 0 || obj.shape.attrs[s] & Attr.ACCESSOR != 0) return false;
			var v:Dynamic = obj.getSlot(s);
			if (!Kind.number(v)) return false;
			var k = Kind.float(v);
			if (k - k != 0) return false;
			keys[i] = l0 == 0 ? k : -k;
		}
		keyMerge(keys, a, n);
		return true;
	}

	static function keyOf(raw:Dynamic):Null<String>
		return Std.isOfType(raw, Site) ? (raw : Site).key : Std.isOfType(raw, String) ? raw : null;

	// (a comparator a - b or b - a over numbers, none NaN: the numbers sorted as they are)
	static function byNum(a:Array<Float>, cb:Code):Bool {
		var c = cb.code;
		if (c.length != 6 || cb.argCount != 2 || c[0] != Op.get_loc || c[2] != Op.get_loc || c[4] != Op.sub || c[5] != Op.return_) return false;
		var l0 = c[1], l1 = c[3];
		if (l0 + l1 != 1 || l0 == l1) return false;
		var n = a.length;
		var keys = new Vector<Float>(n);
		for (i in 0...n) {
			var x = a[i];
			if (x != x) return false;
			keys[i] = l0 == 0 ? x : -x;
		}
		keyMerge(keys, a, n);
		return true;
	}

	// (stable: of equal keys the left one first; runs of 16 sorted, then merged in pairs)
	@:generic static function keyMerge<T>(k:Vector<Float>, v:Array<T>, n:Int):Void {
		var lo = 0;
		while (lo < n) {
			var hi = lo + 16 < n ? lo + 16 : n;
			for (i in lo + 1...hi) {
				var x = k[i], y = v[i];
				var j = i;
				while (j > lo && k[j - 1] > x) {
					k[j] = k[j - 1];
					v[j] = v[j - 1];
					j--;
				}
				k[j] = x;
				v[j] = y;
			}
			lo = hi;
		}
		var tk = new Vector<Float>(n), tv = v.copy();
		var width = 16;
		while (width < n) {
			var lo = 0;
			while (lo + width < n) {
				var mid = lo + width, hi = mid + width < n ? mid + width : n;
				if (k[mid - 1] > k[mid]) {
					for (i in lo...mid) {
						tk[i] = k[i];
						tv[i] = v[i];
					}
					var i = lo, j = mid, w = lo;
					while (i < mid && j < hi) {
						if (tk[i] <= k[j]) {
							k[w] = tk[i];
							v[w++] = tv[i++];
						} else {
							k[w] = k[j];
							v[w++] = v[j++];
						}
					}
					while (i < mid) {
						k[w] = tk[i];
						v[w++] = tv[i++];
					}
				}
				lo = hi;
			}
			width <<= 1;
		}
	}

	public static function sortItems(a:Array<Dynamic>, rawFn:JsFunction):Bool {
		var n = a.length;
		if (n < 2) return true;
		if (!Jit.enabled || !enabled || !available) return false;
		var jfn = rawFn;
		var u = Lib.undef();
		var rawSelf:Dynamic = u;
		if (jfn.boundFn != null && jfn.boundArgs == null && jfn.bits & JsObject.PROXY == 0) {
			rawSelf = jfn.boundSelf;
			jfn = jfn.boundFn;
		}
		var cc:Run.Closure = jfn.code;
		if (cc == null || jfn.kind >= JsFunction.BASE || jfn.bits & JsObject.PROXY != 0 || cc.realm != Run.currentRealm) return false;
		var cb = cc.code;
		if (cb.funcKind != FuncKind.NORMAL || cb.needArgs) return false;
		if (cb.code == null) Resolve.ensureCompiled(cb);
		if (byKey(a, cb)) return true;
		if ((cb.jitState == 0 || cb.jitState == 6) && n >= 4) {
			var sj = compile(cb);
			if (sj != null) {
				cb.jitEntry = sj;
				cb.jitState = 5;
			}
		}
		if (cb.jitState != 5) return false;
		var comp:SlotsCompiled = cast cb.jitEntry;
		if (comp == null) return false;
		// (each comparison a call toward MirJit, as the call stub counts them; n of them, the fewest a sort makes)
		var tierUp = false;
		if (!comp.specialized) {
			var bud = Mem.getI32(comp.info, 32);
			if (bud > n * CALL_UNITS) Mem.setI32(comp.info, 32, bud - n * CALL_UNITS) else tierUp = bud != 0;
		}
		if (MirJit.finished != MirJit.installed) MirJit.poll(landMir);

		var lc = cb.localCount, ac = cb.argCount;
		var frameSize = lc + cb.maxStack;
		var cbase = Run.top;
		if (cbase + frameSize > Slots.end || Run.depth >= FAST_FRAMES) return false;
		var frames = Run.jitFrames();
		var d = Run.depth;
		var nf = frames[d];
		if (nf == null) return false;

		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		var oldTop = Run.top, oldDepth = Run.depth, prevActive = Run.activeDepth;
		var info = comp.info;
		var fastEntry = Mem.getPtr(info, 0);
		var refsPtr = S.ptr(cbase);
		var cself:Dynamic = Run.thisOf(cb, rawSelf);
		var prevLeaf = sortLeaf, prevSelf:Dynamic = sortSelf, prevRefs:Dynamic = sortRefs, prevConsts:Dynamic = sortConsts, prevComp = sortComp;
		sortLeaf = comp.mir != null && Mem.getI32(comp.info, 28) & 16 != 0 && cb.argCount <= 2 ? comp.mir : null;
		sortSelf = cself;
		sortRefs = cc.refs;
		sortConsts = cb.consts;
		sortComp = comp;

		nf.fn = jfn;
		nf.c = cc;
		nf.self = cself;
		nf.newTarget = u;
		nf.args = null;
		nf.caller = d > 0 ? frames[d - 1] : null;
		nf.S = S;
		nf.base = cbase;
		nf.stackBase = cbase + lc;
		nf.sp = cbase + lc;
		nf.pc = 0;
		nf.savedTop = oldTop;

		var meta = Mem.tlsGet("rt_sp");
		var sharedMeta = meta.add(slab(d));
		var nextMeta = sharedMeta.add(SHARED);
		Mem.tlsSet("rt_sp", nextMeta);
		if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
		Mem.setRef(meta, 0, nf);
		Mem.setRef(meta, 8, cb.consts);
		Mem.setRef(meta, 16, cc.refs);
		Mem.setRef(meta, 24, cself);
		share(sharedMeta, u, frames);

		var args = Mem.stack(72);
		Mem.setPtr(args, 64, Ptr.nil());
		Mem.setPtr(args, 8, N.ptr(cbase));
		Mem.setPtr(args, 16, T.ptr(cbase));
		Mem.setPtr(args, 24, Mem.getPtr(info, 8));
		Mem.setPtr(args, 32, meta);
		Mem.setPtr(args, 40, rtTable);
		Mem.setPtr(args, 48, sharedMeta);
		Mem.setPtr(args, 56, fastEntry);

		Run.top = cbase + frameSize;
		Run.depth = d + 1;
		if (d + 1 > Run.highDepth) Run.highDepth = d + 1;
		Run.activeDepth = d;

		var err:Dynamic = null;
		var thrown = false;
		try {
			var bounds = [0];
			var lo = 0;
			while (lo < n) {
				var hi = lo + 1;
				if (hi < n) {
					if (cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi], a[lo]) < 0) {
						while (hi + 1 < n && cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi + 1], a[hi]) < 0) hi++;
						var i = lo, j = hi;
						while (i < j) {
							var x = a[i];
							a[i++] = a[j];
							a[j--] = x;
						}
					} else {
						while (hi + 1 < n && cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[hi + 1], a[hi]) >= 0) hi++;
					}
					hi++;
				}
				var end = lo + SORT_RUN < n ? lo + SORT_RUN : n;
				if (hi < end) {
					for (i in hi...end) {
						var x = a[i];
						var l = lo, r = i;
						while (l < r) {
							var m = (l + r) >> 1;
							if (cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, x, a[m]) < 0) r = m else l = m + 1;
						}
						var j = i;
						while (j > l) {
							a[j] = a[j - 1];
							j--;
						}
						a[l] = x;
					}
					hi = end;
				}
				bounds.push(hi);
				lo = hi;
			}
			var scratch:Array<Dynamic> = [];
			while (bounds.length > 2) {
				var next = [0], k = 0;
				while (k + 2 < bounds.length) {
					var mlo = bounds[k], mid = bounds[k + 1], mhi = bounds[k + 2];
					if (cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, a[mid - 1], a[mid]) > 0) {
						var leftLen = mid - mlo;
						for (x in 0...leftLen) scratch[x] = a[mlo + x];
						var i = 0, j = mid, w = mlo;
						while (i < leftLen && j < mhi) {
							if (cmpItemPair(nf, args, refsPtr, S, N, T, cbase, ac, lc, frameSize, d, prevActive, u, scratch[i], a[j]) <= 0) a[w++] = scratch[i++] else a[w++] = a[j++];
						}
						while (i < leftLen) a[w++] = scratch[i++];
					}
					next.push(mhi);
					k += 2;
				}
				if (k + 1 < bounds.length) next.push(bounds[k + 1]);
				bounds = next;
			}
		} catch (e:Dynamic) {
			err = e;
			thrown = true;
		}

		Mem.tlsSet("rt_sp", meta);
		Run.top = oldTop;
		Run.depth = oldDepth;
		Run.activeDepth = prevActive;
		sortLeaf = prevLeaf;
		sortSelf = prevSelf;
		sortRefs = prevRefs;
		sortConsts = prevConsts;
		sortComp = prevComp;
		leafFailed(cb, comp);
		if (tierUp && !comp.specialized) {
			Mem.setI32(comp.info, 32, CALL_UNITS);
			maybeSpecialize(cb);
		}
		if (thrown) throw err;
		return true;
	}
}
#else
class SlotsJit {
	public static var enabled = false;
	public static var threshold = 64;
	public static var compiledCount(default, null) = 0;
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;
	public static var outVal:Dynamic = null;

	public static inline var DOM_INT = 1;
	public static inline var DOM_NODE = 2;
	public static inline var DOM_OWNER_DOC = 3;
	public static inline var DOM_PARENT_EL = 4;
	public static inline var DOM_EL_STR = 5;
	public static inline var DOM_EL_CACHED_STR = 6;

	public static inline function domIntOffset(off:Int):Int return off;
	public static inline function registerDomLayout(tJsDom:Int, tNode:Int, tElement:Int, offDomTarget:Int, offTargetRare:Int, offRareScript:Int, offNodeType:Int, offElIcState:Int):Void {}
	public static inline function compile(b:Code):Dynamic return null;
	public static inline function run(f:Frame):Bool return false;
	public static inline function runAlways(f:Frame):Bool return false;
	public static inline function step(f:Frame, op:Int, pc:Int, top:Int):Int return top;
	public static inline function hjGetArrayEl(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {}
	public static inline function hjPutArrayEl(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {}
	public static inline function hjBinOp(f:Frame, op:Int, sa:Int, pc:Int):Void {}
}
#end
