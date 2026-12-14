import Rt.*;
import Rt.CCall;
import Rt.W;
import haxe.ds.Vector;
import helder.js.eval.Def;
import helder.js.eval.Op as B;
import hxmc.I64;
import hxmc.Mir;
import hxmc.Opt;
import hxmc.Regalloc;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// A function of the program: its bytecode and, once called, its machine code.
class Fn {
	public static var all:Array<Fn> = [];

	public var code:Code;
	public var id:Int;
	public var entry:Ptr = Ptr.nil();
	public var bytes = 0;
	// (lazy versioning: the versions run so far, by key; the code's generation,
	// also in a roots word that stale code checks on entry)
	public var reached:Map<String, Bool> = new Map();
	// (loop headers whose learning region was compiled: Jit.learnRegions)
	public var learned:Map<Int, Bool> = new Map();
	// (the region compiled for each exit key: stale activations, as recursion
	// leaves, taking an exit already compiled go there, compiling nothing)
	public var regionOf:Map<String, Ptr> = new Map();
	public var gen = 0;
	public var genRoot = -1;
	// (tiers: the gen of its baseline code, which demotion makes current again)
	public var baseGen = -1;
	public var compiles = 0;
	// (runs of its code's not-yet-run sites, since its last compilation)
	public var firstRuns = 0;
	// (ops whose specialized access missed: generic in later compilations)
	public var unspec:Map<Int, Bool> = new Map();
	// (pcs whose specialized access missed under --graph, by the shape word it
	// was specialized on: generic while that shape lives; once deprecated, the
	// miss was its objects' migration (a store's widening one, often), and
	// the op specializes again)
	public var unspecBy:Map<Int, I64> = new Map();
	// (pcs where exits kept being taken with nothing learned: compiled
	// without speculation there, Jit.noSpecAfter)
	public var noSpec:Map<Int, Bool> = new Map();
	public var settled = false; // (Jit.futile's compile past the budget taken)
	public var futile:Map<Int, Int> = new Map();
	public var noProof:Map<Int, Bool> = new Map(); // (Jit.arrayVers 3)
	// (roots words of its caches and constants, by site: kept across
	// recompilations, and shared by a site's versions)
	public var sites:Map<Int, Int> = new Map();
	// (the same cells as a list: read by jit2_hot, which must not allocate)
	public var siteCells:Array<Int> = [];
	// (which of them are outcome cells, whose counts jit2_hot leaves out)
	public var siteOutcome:Array<Bool> = [];
	// (tiers, --outcome-counts: cold arms' exits taken past the limit, so the
	// next compile has every recorded arm)
	public var allWarm = false;
	// (tiers: header * 1024 + slot -> its kinds cell)
	public var headerCells:Map<Int, Int> = new Map();
	public var constRoots:Map<Int, Int> = new Map();

	public var declared = false;
	// (a script's top level: run once, so nothing is learned by waiting)
	public var top = false;
	public var dirty = false; // (lazy versioning: versions run that its code lacks) // (its global declarations made)
	// (reached keys per pc, so that goto need not scan them)
	public var reachedAt:Map<Int, Int> = new Map();
	// (tiers, --base-resume: the baseline's code, the pcs it can be resumed
	// at (an index each, argc -2 - index) with their exits' kinds, and how
	// many of them the current baseline code has)
	public var baseCode:Ptr = Ptr.nil();
	public var resumeOrder:Array<Int> = [];
	public var resumeKindsList:Array<Array<Int>> = [];
	public var baseResumeN = 0;
	// (Jit.tiers: 0 none yet, 1 the baseline, 2 optimized; the counter's roots
	// word; exits taken from optimized code; optimizing compiles so far)
	public var tier = 0;
	public var counterRoot = -1;
	public var deopts = 0;
	public var optCompiles = 0;
	// (tiers: its feedback's signature at the last hot count, and the counts
	// waited for it to settle)
	public var feedbackSig:I64 = 0;
	public var waits = 0;

	public function reach(key:String, pc:Int) {
		if (reached.exists(key)) return;
		reached.set(key, true);
		reachedAt.set(pc, (reachedAt.exists(pc) ? reachedAt.get(pc) : 0) + 1);
	}
	static var byCode = new haxe.ds.ObjectMap<Code, Fn>();

	// the function of a bytecode function: one, whatever compiles name it
	// (a recompilation's closures are the same functions)
	public static function of(code:Code):Fn {
		var f = byCode.get(code);
		if (f == null) byCode.set(code, f = new Fn(code));
		return f;
	}

	function new(code:Code) {
		this.code = code;
		id = all.length;
		all.push(this);
	}
}

// The kinds a value of the bytecode's locals and stack has where the compiler
// knows it: the representation of its MIR value.
class K {
	public static inline var DEAD = 0; // a local not read again: no value
	public static inline var INT = 1; // I32, an int32
	public static inline var NUM = 2; // F64, a number
	public static inline var BOOL = 3; // I32, 0 or 1
	public static inline var WORD = 4; // I64, any value
	public static inline var REF = 5; // I64, a value that is no number
	// (only in versions' kinds: an INT known below 2^31 - 1, so that adding 1
	// cannot overflow; in the state an INT with idx set)
	public static inline var IDX = 6;
	// (stack slots of try and finally, their value 0: a catch mark, MARK + the
	// handler's pc; a finally's return address, RET + the pc to return to)
	public static inline var MARK = 64;
	public static inline var RET = 1 << 20;

	public static inline function isMark(k:Int):Bool return k >= MARK && k < RET;

	public static inline function ty(k:Int):MTy return k == INT || k == BOOL || k == IDX ? I32 : k == NUM ? F64 : I64;

	// (the least kind both a and b fit)
	public static inline function join(a:Int, b:Int):Int {
		if (a == IDX && b == IDX) return IDX;
		// (marks and return addresses: structure, never widened; a version with
		// another there is no candidate: see version())
		if (a >= MARK || b >= MARK) return a == b ? a : -1;
		if (a == IDX) a = INT;
		if (b == IDX) b = INT;
		return a == b ? a : (a == INT && b == NUM) || (a == NUM && b == INT) ? NUM : a == DEAD || b == DEAD ? DEAD : WORD;
	}

	// (a value of kind a can go where b is expected)
	public static inline function fits(a:Int, b:Int):Bool
		return a == b || (a < MARK && b < MARK && (b == DEAD || (b == WORD && a != DEAD) || ((a == INT || a == IDX) && b == NUM) || (a == IDX && b == INT)));
}

// A jump to a version not yet run (lazy versioning): its function, pc, kinds
class Exit {
	public static var all:Array<Exit> = [];

	public var fn:Int;
	public var pc:Int;
	public var kinds:Array<Int>;
	// (the op at pc as its generic code: a shape-specialized access that missed)
	public var generic = false;
	// (a learning region's way out: its region compiled with what it learned)
	// (1: from the iteration's end, to learn over more; 2: what was learned compiled)
	// (3: not a learning one: a loop's entry whose array locals were not all arrays)
	public var learned = 0;
	// (tiers: the continuation a deopt here runs, once compiled)
	public var target:Ptr = Ptr.nil();
	public var targetArg = -1; // (the argc target is called with)
	// (tiers: the refinement outcome this exit is, recorded when taken: its
	// cell's roots word, or -1, and bit)
	public var cell = -1;
	public var bit = 0;
	// (the cell's word when the code was compiled: what the code knew. An
	// outcome the cell has but the code did not know is new to it, recorded
	// by other code (an inlined copy of the same function, or the function
	// the copy is of): its code compiled again, not counted as futile)
	public var known:I64 = 0;
	// (the generation of the code it is in)
	public var gen = 0;
	// (--inl-exits: in code inlined into another function's, that function,
	// the one compiled again for what the exit learns, and its generation)
	public var outer = -1;
	public var outerGen = 0;
	// (a refinement's exit: the frame slot whose word it records in cell, by
	// what the word is, rather than bit; -1 none)
	public var slot = -1;
	// (times taken)
	public var taken = 0;
	// (a specialized access's miss: the shape word it was specialized on; 0
	// for others. A shape since deprecated: the miss of an object migrating,
	// not of a second shape, so the op stays specializable)
	public var spec:I64 = 0;

	public function new(fn, pc, kinds, generic = false) {
		this.fn = fn;
		this.pc = pc;
		this.kinds = kinds;
		this.generic = generic;
	}
}

// A version of the code from a pc on, for one assignment of kinds to the live
// locals and the stack (basic block versioning): its block, a phi per value.
class Ver {
	public var pc:Int;
	public var kinds:Array<Int>;
	public var block:MBlock;
	public var phis:Array<Int>;
	public var widened = false; // (made by widening another: not counted in the cap)
	// (the generic baseline's: its words in their frame homes, not phis)
	public var home = false;
	// (a loop header's: the shape word each slot's object is known to have, 0
	// none; null none at all. Jit.shapeVersions)
	public var shapes:Array<I64> = null;
	// (the local each stack slot holds the same value as, -1 none; null none
	// at all. Jit.aliasVers)
	public var alias:Array<Int> = null;
	// (--single-version: a refinement's arm, compiled from the op its pc; the
	// version's code begun; the wider version that replaced it before then)
	public var exact = false;
	public var started = false;
	public var fwd:Ver = null;

	public function new(pc, kinds, block) {
		this.pc = pc;
		this.kinds = kinds;
		this.block = block;
	}
}

// Bytecode to MIR, a function at a time, at its first call. No interpreter and
// no feedback: kinds come from what the code itself proves and from tests that
// split the code that follows into versions (bounded per pc and per function).
// Frame (words from fp, on the shadow stack, scanned by the collector):
//   0 the callee, 1 this, 2.. the locals (arguments first), then the stack's
//   homes; a call's frame starts after them. A value that may be a reference is
//   stored home before a call that may collect and read back after it.
@:access(hxmc.Opt)
@:hxmc.unsafe(gc)
class Jit {
	public static var verCap = 8;
	public static var optimize = false;
	// small callees compiled into their callers, from the target a call site saw
	public static var inlining = true;
	// (experiments, 0 off: the ops inlined into one compilation at most this many
	// times its function's bytecode; versions already run at most this many a pc;
	// a region compiled to the end of its exit's innermost loop, the code after it
	// its own region)
	public static var inlineBudget = 0;
	public static var exactCap = 0;
	public static var regionLoop = false;

	public static var regionNoInline = false;
	// tiers (DESIGN.md, review E18): a function compiled first as a baseline
	// (eager, no exits) that counts its calls and loop iterations and records
	// its refinements' outcomes; hot, it is compiled again from what was
	// recorded (optimized: unrecorded outcomes exit), entered at a loop header
	// where hot inside a call (OSR). An exit from optimized code runs an eager
	// continuation of the function from there, compiled once per exit; exits
	// taken often have it compiled again with them, at most tierCap times.
	public static var tiers = false;
	public static var tierUp = 500; // the count that makes a function hot: tierUp + tierPerOp * its ops
	public static var tierPerOp = 2;
	public static var tierCap = 4;
	public static var deoptLimit = 8;
	// (outcome cells count each outcome, 15 bits each from bit 3, besides the
	// sticky bits 1 int, 2 number, 4 other; an optimized compile takes an arm
	// whose count is at least 1/coldRatio of the cell's, the rest exit)
	public static var outcomeCounts = false;
	public static var coldRatio = 64;
	public static var tierUps = 0;
	public static var osrs = 0;
	public static var deoptRecompiles = 0;
	public static var recompileAtExit = true;
	public static var osrKinds = true;
	public static var refWord = true;
	// (tiers: optimized code joins at every pc but loop headers, splitting only there)
	public static var optJoin = true;
	// (--opt-join: at loop headers too)
	public static var joinAll = false;
	// (tiers, optimized code: falling into a loop header goes to its version,
	// so the first iteration is not a copy of the loop at the entry's kinds)
	public static var hdrJoin = true;
	var fresh = false;
	// (tiers: a header local wanted as an int whose back edges saw ints and
	// numbers, versioned as a number)
	public static var hdrNum = true;
	// (tiers: an int op's overflow arm exits in optimized code that is not
	// inlined and not the last compile, rather than continue as a number)
	public static var ovfExit = true;
	public static var numMerge = false;
	public static var baseGeneric = true;
	public static var headerKinds = true;
	public static var canonNum = false;
	public static var raRounds = 0;
	public static var raInsns = 0;
	public static var phase = [0.0, 0.0, 0.0, 0.0, 0.0];
	public static var baseResume = true;
	public static var frameHome = true;
	public static var fastInt = false;
	// (E24: optimized code with one version a pc, its kinds from feedback)
	public static var singleVersion = false;
	public static var narrowExits = 0;
	var armJoin = false;
	var noFast = -1;
	// (the last optimized compile keeps its exits too: past the budget they
	// resume the baseline, which keeps running)
	public static var finalExits = false;
	public static var baseRecompiles = 0;
	public static var baseResumes = 0;
	public static var numMerges = 0;
	public static var capNum = false;
	public static var budgetJoin = false;
	public static var numCheck = false;
	public static var graph = false;
	public static var ideal = Sys.getEnv("JIT2_IDEAL");
	public static var idealCompiles = 0;
	public static var graphCold = true;
	public static var coldExits = 0;
	public static var capNums = 0;
	public static var exitIns = 0; // (MIR values made by exits)
	public static var mirIns = 0; // (MIR values in optimized compiles)
	var numOp = false;
	public static var exitRecompiles = 0;
	var lz = lazyVers; // (this compile's: lazy exits)
	var lastOpt = false; // (the last optimized compile the budget allows)
	var baseline = false;
	var cheap = false; // (tiers: the baseline or a continuation, with fewer versions)
	// (tiers, --base-resume: a continuation only to the next loop header, where
	// the baseline is resumed; armed once its own entry is compiled)
	var bridge = false;
	var bridgeArmed = false;
	var vcap = verCap;
	public static var baseVerCap = 2;
	public static var baseBudget = 1;
	public static var tierInline = 1; // (inlined steps per compile: this many times the function's ops)

	function inlineRoom():Bool {
		if ((regionNoInline || tiers) && (outer().region || outer().baseline)) return false;
		if (overBudget()) return false;
		var b = inlineBudget > 0 ? inlineBudget : tiers ? tierInline : 0;
		// (steps inlined so far, counted where logging or not)
		if (b > 0 && inlSteps > b * outer().code.length) return false;
		return true;
	}

	static var inlSteps = 0;
	// (tiers, optimized code: the ops compiled, inlined ones too, against a
	// budget of stepBudget per op of the function; past it, no more inlining,
	// and new versions are generic: what bounds a compile whatever its versions)
	public static var stepBudget = 6;
	static var allSteps = 0;
	static var stepCap = 0;
	public static var overSteps = 0;

	inline function overBudget():Bool
		return tiers && !baseline && !cheap && stepBudget > 0 && allSteps > stepCap;
	public static var inlined = 0;
	// property reads and writes of a site that saw one shape: specialized to it
	public static var shapes = true;
	public static var specialized = 0;
	// (loop headers' versions by the objects' shapes known there)
	public static var shapeVersions = true;
	public static var shapeVers = 0;
	public static var specCalls = 0;
	// (an op's two refined operands: up to four states at its pc)
	public static var shapeCap = 4;
	// (array facts carried across versions: 2 everywhere, 1 at loop headers, 0
	// never, the default: carried, they cost more versions than they saved, E14)
	public static var aliasVers = false;
	public static var entryProofs = 0;
	public static var arrAlias = true;
	public static var inlineAlloc = true;
	// (new F() inlined in an inlined body too, one level down: a method that
	// returns a new object, its allocation and stores then in the caller's code)
	public static var nestedCtors = true;
	public static var nestedInlined = 0;
	// (not where an inlined body's exits rejoin its caller's code: with a
	// constructor inlined in an inlined method, that crashed under a 16 KB
	// nursery (graphexitsout.js, --no-exits-out); cause not found, E32-A5)
	inline function nestedOk():Bool return nestedCtors && inl.inl == null && (!inlExits || graph && exitsOut);
	// (class constructors inlined at a new too)
	public static var classCtors = true;
	// (--graph: an inlined body's exit leaves the caller too, after the call)
	public static var exitsOut = true;
	// (and its call not one of the body's: the caller's values kept in registers)
	public static var exitsQuiet = true;
	public static var newFacts = false;
	public static var stackScan = false;
	public static var stringProofs = true;
	public static var skipNormal = true;
	public static var keepFacts = true;
	public static var splitJoins = true;
	public static var epochFacts = true;
	public static var allocs = 0;
	public static var arrayVers = 3;
	// (sites compiled with nothing observed yet, and with more than one shape)
	public static var emptySites = 0;
	public static var polySites = 0;
	// a site nothing has run through yet: a call of the runtime's cache, whose
	// first run has the function compiled again at its next call (selective
	// recompilation, with what the run observed), at most recompileCap times
	public static var firstCall = false;
	public static var recompileCap = 8;
	public static var firstAfter = 1;
	public static var feedbackRecompiles = 0;
	// lazy versioning: versions compiled once run (exits to the runtime where
	// not yet), the function recompiled with an entry at the exit's state
	// (by default a refined value's outcomes compile when first run: E6)
	public static var lazyVers = true;
	public static var lazyExits = 0;
	public static var readSites = 0;
	public static var regions = 0;
	// lazy versioning's exits: 0 recompile the function with an entry at the
	// exit, 1 compile the code from the exit on (the function again at its next call)
	public static var lazyMode = 2;
	// the first exit inside a loop compiles a learning region: the loop's
	// code from the exit, its refined values' outcomes recorded (not split),
	// to an exit at the back edge (or out of the loop), whose region then has
	// the iteration's outcomes as its versions. Outcomes recorded are
	// compiled eagerly wherever compiled (EXPERIMENTS E10)
	public static var learnRegions = true;
	public static var learning = 0;
	public static var learnIters = 0;
	public static var learnBytes = 0;
	// (an inner loop in a learning region: generic up to learnInner iterations, then an exit)
	public static var learnInner = 256;
	static var traceExits = Sys.getEnv("JIT2_TRACE_EXITS") != null;
	// entries of a property read's inline cache (polymorphic up to this many shapes)
	public static var ways = 2;
	// past them, the megamorphic cache (probed inline before the runtime)
	public static var mega = true;
	// where above 0: that many entries inline, the others (and the megamorphic
	// cache) probed by the runtime
	public static var probe = 2; // specializations per loop header (EXPERIMENTS.md, E1)
	public static var verBudget = 4; // versions per function: this many per bytecode op, at most
	public static var dump = false;
	public static var traceVers = false;
	public static var policy = 1;
	public static var totalVers = 0;
	public static var totalBytes = 0;
	public static var totalMs = 0.0;
	public static var compiled = 0;
	static var abi:hxmc.Abi;
	static var scratch:Scratch;

	var fn:Fn;
	var code:Vector<Int>;
	var nloc:Int;
	var mf:MFunc;
	var cur:MBlock;
	var fp:Int;
	var argc:Int;
	var frameWords:Int;
	// (words past the frame a call or an inlined body writes before its callee checks the stack)
	var stackExtra = 0;
	var live:Array<Vector<Bool>>;
	var vers:Map<Int, Array<Ver>> = new Map();
	// (versions with objects' shapes known: apart, found only by their shapes)
	var svers:Map<Int, Array<Ver>> = new Map();
	var nvers = 0;
	var budget:Int;
	var work:Array<Ver> = [];
	// the state at the op being compiled
	var pc = 0;
	var sp = 0;
	var kind:Array<Int>;
	var val:Array<Int>;
	var homed:Array<Bool>;
	var idx:Array<Bool>; // (by slot: an INT below 2^31 - 1, as K.IDX)
	var pcold = false; // (the code is on a cold path, for version())
	var learn = false;
	var learnArmed = false;
	var learnLoop = false;
	var learnCount = -1;
	var innerCount = -1;
	var learnBypass = false;
	var learnHead = -1;
	var learnEnd = -1;
	var headers:Array<Bool>; // (by pc: a loop header, the target of a backward jump)
	// (arrayVers 3: by loop header, its end and the locals its body uses as arrays)
	// (sites: by array local, the pcs of the element ops that read or write it)
	var arrLoops:Array<{head:Int, end:Int, locs:Array<Int>, strs:Array<Int>, proto:Bool, inv:Array<Int>, sites:Map<Int, Array<Int>>}> = [];
	var argsSlot = -1; // (a local holding the call's arguments as an array, or -1)
	var ntSlot = -1; // (a local holding new.target, or -1)
	var ntVal = -1; // (inlined at a new: new.target, the function)
	var osr:Null<Exit> = null; // (lazy versioning: the state an entry resumes)
	var region = false; // (lazy versioning: only from osr's state on, no other entry)
	var icOrd = 0; // (the op's caches so far)
	var forced = false; // (lazy versioning: the next version made whether run or not)
	// inlining: the caller where this compiles a callee into it, its returns
	// (blocks to the caller's join, each with its value) and its throws
	var inl:Jit = null;
	var rets:Array<{b:MBlock, k:Int, v:Int, hole:Bool}> = [];
	var excs:Array<MBlock> = [];
	// shape facts: MIR values (references) whose object's shape word the code
	// here has tested, by value; dropped by any call (which may change shapes),
	// by a store that may change one, and where versions meet
	var facts:Map<Int, I64> = new Map();

	function new(fn:Fn) {
		// (a function whose body the parser deferred, as it does past a size:
		// parsed and compiled to bytecode now)
		helder.js.eval.Resolve.ensureCompiled(fn.code);
		this.fn = fn;
		code = fn.code.code;
		nloc = fn.code.localCount;
		// (the call's arguments as an array, for init_ctor and rest: a hidden
		// local, made before the locals' homes overwrite arguments past argCount)
		var at = 0;
		while (at < code.length) {
			if (code[at] == B.init_ctor || code[at] == B.rest) argsSlot = nloc;
			if (code[at] == B.check_ctor || code[at] == B.init_ctor || (code[at] == B.special_object && code[at + 1] == 2)) ntSlot = 1;
			at += 1 + B.SIZE[code[at]];
		}
		if (argsSlot >= 0) nloc++;
		// (new.target, from the word after the call's arguments: a hidden local)
		if (ntSlot >= 0) ntSlot = nloc++;
		frameWords = 2 + nloc + fn.code.maxStack;
	}

	// ---- lazy versioning's runtime: an exit's version compiled, run from the exit
	// (exits and OSR entries run their target as a nested native call, not in
	// the frame's place: exits under way, and past maxNest of them, no OSR
	// from the baseline they run, so that a loop that keeps leaving optimized
	// code and coming back cannot grow the native stack without bound)
	static var nest = 0;
	// (--inl-exits: inlined code exits too, at the refinement arms its
	// function's own baseline did not record, into that baseline at the pc)
	public static var inlExits = false;
	// (--miss-exits: an access's slow path, where the site never took it, an
	// exit that records it, not a runtime call whose result rejoins the fast
	// path's code and, at the join, loses what that code knew)
	public static var missExits = false;
	// (--loop-facts: see enter)
	public static var loopFacts = false;
	static inline var maxNest = 8;

	@:keep @:hxmc.export("jit2_exit")
	static function exit(fp:Ptr, at:Int):I64 {
		nest++;
		var r = exitBody(fp, at);
		nest--;
		return r;
	}

	static function exitBody(fp:Ptr, at:Int):I64 {
		var e = Exit.all[at], f = Fn.all[e.fn];
		lazyExits++;
		if (!e.target.isNull()) {
			if (traceExits) Sys.stderr().writeString('exit f${f.id} ${f.code.name} ${e.pc}:${e.kinds.join(",")}${e.generic ? ":g" : ""}${e.learned > 0 ? ":l" + e.learned : ""} target\n');
			futile(f, e);
			if (e.learned != 5) deopted(e.outer >= 0 ? Fn.all[e.outer] : f);
			return CCall.c2(e.target, fp, e.targetArg);
		}
		var key = e.pc + ":" + e.kinds.join(",") + (e.generic ? ":g" : "") + (e.learned > 0 ? ":l" + e.learned : "");
		if (traceExits) Sys.stderr().writeString('exit ${f.code.name} $key memo ${f.regionOf.exists(key)} cell ${e.cell} bit ${e.bit} slot ${e.slot} gen ${e.gen}/${f.gen} opt ${f.optCompiles}${e.spec != 0 ? " spec " + Obj.Shape.all[(e.spec & 0xFFFFFF).toInt()].layout + (Obj.Shape.all[(e.spec & 0xFFFFFF).toInt()].deprecated ? "D" : "") : ""}\n');
		if (e.generic && e.spec != 0) f.unspecBy.set(e.pc, e.spec) else if (e.generic) f.unspec.set(e.pc, true);
		// (a loop's array locals not all arrays: not tested there again)
		if (e.learned == 3) f.noProof.set(e.pc, true);
		if (tiers) return tierExit(fp, e, f, key);
		if (lazyMode >= 1 && f.regionOf.exists(key)) {
			// (a specialized access that keeps missing: its function, compiled
			// again, has the op generic)
			if (e.generic && !f.dirty && f.genRoot >= 0 && f.compiles < recompileCap) {
				f.dirty = true;
				Mem.setI64(rootAddr(f.genRoot), 0, f.gen + 1);
			}
			return CCall.c2(f.regionOf.get(key), fp, -1);
		}
		f.reach(key, e.pc);
		var code = Ptr.nil();
		var msg = try {
			code = compile(f, e, lazyMode >= 1);
			null;
		} catch (x:Dynamic) failed(x);
		if (msg != null) return error("SyntaxError", "jit2: " + msg);
		if (lazyMode >= 1) f.regionOf.set(key, code);
		if (lazyMode >= 1) {
			// (the function's code is behind what has run: compiled again at its
			// next call, which its prologue sends to redirect)
			f.dirty = true;
			Mem.setI64(rootAddr(f.genRoot), 0, f.gen + 1);
		}
		return CCall.c2(code, fp, -1);
	}

	// tiers: an exit of the baseline (4: hot at a loop header, OSR) or of
	// optimized code (a deopt: an outcome or shape not recorded)
	static function tierExit(fp:Ptr, e:Exit, f:Fn, key:String):I64 {
		if (baseResume && baseGeneric && e.learned == 4) key += "@" + f.gen;
		var memo = f.regionOf.get(key);
		if (e.learned == 4) {
			Mem.setI64(rootAddr(f.counterRoot), 0, INT_TAG);
			// (the baseline's kinds at the header are joins; the optimized code
			// is entered at the kinds of the values there now, so that the loop
			// runs in the version they fit rather than the widened one)
			if (osrKinds) {
				var ks = e.kinds.copy(), sharper = false;
				for (s in 0...ks.length) {
					var k = ks[s];
					if (k != K.WORD && k != K.NUM) continue;
					var w = Mem.getI64(fp, (2 + s) * 8);
					var hi = Std.int(haxe.Int64.getHigh(w) >>> 16);
					var nk = hi == 0xFFFF ? K.INT : k == K.NUM ? K.NUM : hi == 0 ? K.REF : K.NUM;
					// (what the back edges saw, where recorded: more than this one value)
					var hc = f.headerCells.get(e.pc * 1024 + s);
					if (hc != null) {
						var bits = Mem.getI64(rootAddr(hc), 0).toInt() & 7;
						var ck = bits == 0 ? -1 : bits == 1 ? K.INT : bits & 4 == 0 ? K.NUM : bits == 4 ? K.REF : K.WORD;
						// (the value here must fit: else what it is)
						var fits = ck == K.WORD || ck == K.INT && hi == 0xFFFF || ck == K.NUM && hi != 0 || ck == K.REF && hi == 0;
						if (ck >= 0 && fits) nk = ck;
					}
					// (an int entered as a number: its frame word made the number's)
					if (nk == K.NUM && hi == 0xFFFF) {
						var d:Float = haxe.Int64.getLow(w);
						Mem.setI64(fp, (2 + s) * 8, Mem.f64Bits(d) + DBL_OFF);
					}
					if (nk != k) {
						ks[s] = nk;
						sharper = true;
					}
				}
				if (sharper) {
					var e2 = new Exit(e.fn, e.pc, ks);
					e2.learned = 4;
					e2.gen = e.gen;
					e = e2;
					key = e.pc + ":" + ks.join(",") + ":l4";
					memo = f.regionOf.get(key);
				}
			}
			// (not the code a deopt since made stale: compiled again)
			if (memo != null && !f.dirty) return CCall.c2(memo, fp, -1);
			// (--outcome-counts: back in the baseline after a cold arm's exit,
			// nothing new learned: into the code there is, else the baseline on)
			if (outcomeCounts && f.tier == 2 && !f.dirty) {
				var i = resumeAt(f, e.pc, e.kinds);
				if (i >= 0) return CCall.c2(f.baseCode, fp, -2 - i);
			}
			// (optimized code with an entry here, unless the budget is spent:
			// then a continuation)
			var asRegion = f.tier == 2 && f.optCompiles >= tierCap;
			var code = Ptr.nil();
			var msg = try {
				code = compile(f, e, asRegion);
				null;
			} catch (x:Dynamic) failed(x);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
			if (!asRegion) osrs++;
			f.regionOf.set(key, code);
			return CCall.c2(code, fp, -1);
		}
		f.deopts++;
		var had = e.cell >= 0 ? Mem.getI64(rootAddr(e.cell), 0) : 0;
		var bit = e.bit;
		if (e.slot >= 0) {
			// (what the word is, as the baseline's refine records it)
			var hi = Std.int(haxe.Int64.getHigh(Mem.getI64(fp, (2 + e.slot) * 8)) >>> 16);
			bit = hi == 0xFFFF ? 1 : hi >= 2 ? 2 : 4;
		}
		var learnedNew = e.learned != 5 && (e.cell < 0 || (had & bit) == 0 || (e.known & bit) == 0);
		if (e.cell >= 0) Mem.setI64(rootAddr(e.cell), 0, countOutcome(had, bit) | (INT_TAG | bit));
		if (!learnedNew) futile(f, e);
		if (baseResume && baseGeneric) {
			// (what the exit learned is new: the function compiled again, at its
			// next call or by OSR from the baseline, while the budget allows)
			// (in inlined code: the function it is inlined into)
			var df = e.outer >= 0 ? Fn.all[e.outer] : f, dg = e.outer >= 0 ? e.outerGen : e.gen;
			// (past the budget, something new learned: the one compile more
			// futile() would give after noSpecAfter takes, now, rather than
			// leaving the rest of a long call to the baseline that many times)
			if (learnedNew && graph && !df.dirty && !df.settled && df.optCompiles >= tierCap && df.genRoot >= 0 && dg == df.gen) {
				df.settled = true;
				df.optCompiles = tierCap - 1;
			}
			if (learnedNew && !df.dirty && df.optCompiles < tierCap && df.genRoot >= 0 && dg == df.gen) {
				if (affordable(df)) {
					deoptRecompiles++;
					df.dirty = true;
					Mem.setI64(rootAddr(df.genRoot), 0, df.gen + 1);
				} else demote(df);
			}
			// (at a loop header: the baseline resumed there; else a bridge to the
			// next header, compiled once per exit)
			var i = resumeAt(f, e.pc, e.kinds);
			if (i >= 0) {
				f.deopts--;
				if (e.learned != 5) deopted(df);
				baseResumes++;
				e.target = f.baseCode;
				e.targetArg = -2 - i;
				return CCall.c2(f.baseCode, fp, -2 - i);
			}
		}
		// (an exit of the current optimized code: that code compiled again, with
		// what the exit learned and an entry here, while the budget allows)
		// (where a continuation, from here to the end, would cost about as much:
		// at least half the function)
		// (--outcome-counts: not for a cold arm's exit, which a compile now would
		// leave cold again)
		if (memo == null && recompileAtExit && f.tier == 2 && e.gen == f.gen && f.optCompiles < tierCap && !f.top
			&& (learnedNew || !outcomeCounts) && affordable(f)
			&& 2 * (f.code.code.length - e.pc) >= f.code.code.length) {
			f.reach(key, e.pc);
			var code = Ptr.nil();
			var msg = try {
				code = compile(f, e, false);
				null;
			} catch (x:Dynamic) failed(x);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
			exitRecompiles++;
			f.regionOf.set(key, code);
			e.target = code;
			return CCall.c2(code, fp, -1);
		}
		if (memo == null) {
			f.reach(key, e.pc);
			var code = Ptr.nil();
			var msg = try {
				code = compile(f, e, true);
				null;
			} catch (x:Dynamic) failed(x);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
			f.regionOf.set(key, memo = code);
		}
		f.deopts--;
		deopted(f);
		e.target = memo;
		return CCall.c2(memo, fp, -1);
	}

	// (the index of e's pc among f's baseline's resume entries, the baseline
	// compiled again where it has no entry there yet: with every pc the
	// current optimized code can exit at, so that once per optimized compile)
	static var resumeMsg = "";

	static function resumeAt(f:Fn, pc:Int, kinds:Array<Int>):Int {
		if (f.baseCode.isNull()) return -1;
		for (i in 0...f.baseResumeN) if (f.resumeOrder[i] == pc) {
			var ks = f.resumeKindsList[i], ok = ks.length == kinds.length;
			if (ok) for (s in 0...ks.length) {
				var a = ks[s], b = kinds[s];
				// (the same liveness; marks and return addresses equal)
				if ((a == K.DEAD) != (b == K.DEAD) || (a >= K.MARK || b >= K.MARK) && a != b) {
					ok = false;
					break;
				}
			}
			if (ok) return i;
		}
		return -1;
	}

	// (an exit of the current code taken again with nothing new learned, no
	// recompile pending: past noSpecAfter times at a pc, the op there compiled
	// without speculation (refinement checks, cold and miss exits) at the next
	// compile, which deopted() asks for while the budget allows, as V8 does
	// after a deopt loop)
	public static var noSpecAfter = 8;
	public static var noSpecs = 0;
	public static var coldGeneric = 0;

	static function futile(f:Fn, e:Exit) {
		if (e.learned != 0) return;
		var df = e.outer >= 0 ? Fn.all[e.outer] : f, dg = e.outer >= 0 ? e.outerGen : e.gen;
		if (df.dirty || dg != df.gen) return;
		if (++e.taken == noSpecAfter && !f.noSpec.exists(e.pc)) {
			f.noSpec.set(e.pc, true);
			noSpecs++;
			// (in the last compile the budget allowed: one compile more, once a
			// function, so that the exit does not leave it at every run)
			if (df.optCompiles >= tierCap && !df.settled) {
				df.settled = true;
				df.optCompiles = tierCap - 1;
				df.deopts = deoptLimit;
			}
		}
	}

	// (exits taken often: compiled again with them, a bounded number of times)
	static function deopted(f:Fn) {
		if (++f.deopts >= deoptLimit && !f.dirty && f.genRoot >= 0 && f.optCompiles < tierCap && (affordable(f) || {
			demote(f);
			false;
		})) {
			deoptRecompiles++;
			f.allWarm = true;
			f.dirty = true;
			Mem.setI64(rootAddr(f.genRoot), 0, f.gen + 1);
		}
	}

	// the baseline's count past its threshold: optimized at the next call
	// (profitability: hot by its count, which weighs runs against the
	// function's size, the compile's cost; and only once its feedback, the
	// words of its caches and outcome cells, held still over a count, at most
	// maxWaits counts: compiled from feedback still changing, it would be
	// compiled again)
	public static var maxWaits = 3;

	// (profitability: an optimized compile only while compilation so far is at
	// most compileShare of the time run, plus compileGrace ms: a program is
	// expected to run about as long again as it has, so what a compile can
	// save is bounded by that; a long run affords more, a short one less)
	public static var compileShare = 0.25;
	public static var compileGrace = 20.0;
	public static var startStamp = 0.0;
	public static var unaffordable = 0;

	// (and the compile asked for, by its predicted cost: the optimized
	// compiles' ms per code word so far, times f's size)
	static var optMs = 0.0;
	static var optWords = 0;

	static function affordable(f:Fn):Bool {
		if (compileShare <= 0) return true;
		var perWord = optWords > 0 ? optMs / optWords : 0.5;
		if (totalMs + perWord * f.code.code.length <= compileShare * (haxe.Timer.stamp() - startStamp) * 1000 + compileGrace) return true;
		unaffordable++;
		return false;
	}

	// (optimized code that must be compiled again, which is not affordable now:
	// the function back in its baseline, which may tier up again later, rather
	// than its stale code exiting at every run)
	public static var demotions = 0;

	static function demote(f:Fn) {
		if (f.tier != 2 || f.baseCode.isNull() || f.baseGen < 0 || f.genRoot < 0) return;
		demotions++;
		f.tier = 1;
		f.entry = f.baseCode;
		f.dirty = false;
		Mem.setI64(rootAddr(f.genRoot), 0, f.baseGen);
	}
	public static var waited = 0;

	@:keep @:hxmc.export("jit2_hot")
	static function hotFn(fid:Int, loop:Int):I64 {
		var f = Fn.all[fid];
		Mem.setI64(rootAddr(f.counterRoot), 0, INT_TAG);
		if (f.genRoot < 0 || loop != 0 && nest >= maxNest) return 0;
		// (run back in the baseline after a deopt: into optimized code again, by
		// OSR, while the recompiles allow)
		// (--outcome-counts: also into the same code, after a cold arm's exit:
		// bounded by deoptLimit, past which the function is compiled again)
		if (f.tier == 2) return baseResume && baseGeneric && loop != 0 && (f.dirty || outcomeCounts) && f.optCompiles < tierCap && affordable(f) ? 1 : 0;
		if (f.tier != 1 || f.dirty) return 0;
		if (!affordable(f)) return 0;
		// (no allocation here: its callers keep references in registers, not
		// homed, so a collection would leave them stale)
		var sig:I64 = 0, sites = f.siteCells;
		for (i in 0...sites.length) {
			var w = Mem.getI64(rootAddr(sites[i]), 0);
			if (f.siteOutcome[i]) w = w & (INT_TAG | 7);
			sig = sig * 31 + w;
		}
		if (sig != f.feedbackSig && f.waits < maxWaits) {
			f.feedbackSig = sig;
			f.waits++;
			waited++;
			return 0;
		}
		tierUps++;
		if (loop != 0) return 1;
		f.dirty = true;
		Mem.setI64(rootAddr(f.genRoot), 0, f.gen + 1);
		return 0;
	}

	// (a compiler failure's message; with JIT2_RETHROW set, the failure itself,
	// with its stack: a bug's report)
	static var rethrow = Sys.getEnv("JIT2_RETHROW") != null;

	static function failed(x:Dynamic):String {
		if (rethrow) throw x;
		return Std.string(x);
	}

	// a call of replaced code: the function object given the current code
	@:keep @:hxmc.export("jit2_redirect")
	static function redirect(fp:Ptr, n:Int):I64 {
		var f = Fn.all[Mem.getI64(Ptr.ofI64(Mem.getI64(fp, 0)), Obj.W_FN * 8).toInt()];
		if (f.dirty) {
			f.dirty = false;
			var msg = try {
				compile(f);
				null;
			} catch (x:Dynamic) failed(x);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
		}
		Mem.setI64(Ptr.ofI64(Mem.getI64(fp, 0)), Obj.W_ENTRY * 8, f.entry.toI64());
		return CCall.c2(f.entry, fp, n);
	}

	// ---- the lazy entry: what a function object's entry is until compiled
	@:keep @:hxmc.export("jit2_lazy")
	static function lazy(fp:Ptr, n:Int):I64 {
		var f = Fn.all[Mem.getI64(Ptr.ofI64(Mem.getI64(fp, 0)), Obj.W_FN * 8).toInt()];
		if (f.entry.isNull() || f.dirty) {
			f.dirty = false;
			var msg = try {
				compile(f);
				null;
			} catch (e:Dynamic) failed(e);
			if (msg != null) return error("SyntaxError", "jit2: " + msg);
		}
		// (compiling allocates: the callee may have moved. fp[0] is in the scanned
		// shadow stack, so read it again rather than hold its address)
		Mem.setI64(Ptr.ofI64(Mem.getI64(fp, 0)), Obj.W_ENTRY * 8, f.entry.toI64());
		return CCall.c2(f.entry, fp, n);
	}

	// (region: only the code from the exit osr's state on, its entry returned;
	// the function's own code stays)
	// (JIT2_COMPILE_LOG=path: a line per compilation, and at exit the ops
		// compiled again: the measure of overlap and duplication)
	public static var clog:Null<sys.io.FileOutput> = Sys.getEnv("JIT2_COMPILE_LOG") == null ? null : sys.io.File.write(Sys.getEnv("JIT2_COMPILE_LOG"));
	static var cSteps = 0;
	static var cInl = 0;
	public static var clogOps:Map<String, Int> = new Map();
	public static var clogKinds:Map<String, Bool> = new Map();

	public static function compile(f:Fn, ?osr:Exit, region = false, asBaseline = false):Ptr {
		var t0 = haxe.Timer.stamp();
		helder.js.eval.Resolve.ensureCompiled(f.code); // (a deferred body: Jit.new)
		cSteps = 0;
		cInl = 0;
		inlSteps = 0;
		allSteps = 0;
		stepCap = stepBudget * f.code.code.length + 256;
		if (abi == null) {
			abi = hxmc.Abi.get("linux-x86_64");
			abi.framePointers = true;
			scratch = new Scratch(hxmc.Target.selector(abi));
		}
		// (a baseline compiled again for its resume entries replaces nothing)
		var replace = !region && !(asBaseline && f.tier == 2);
		if (lazyVers && replace) f.gen++;
		var j = new Jit(f);
		j.osr = osr;
		j.region = region;
		if (tiers) {
			j.baseline = (f.tier == 0 || asBaseline) && !region;
			// (the last optimized compile the budget allows: no exits, settled)
			j.lz = lazyVers && !j.baseline && !region && (f.optCompiles < tierCap - 1 || finalExits && baseResume && baseGeneric);
			j.cheap = j.baseline || region;
			j.lastOpt = !j.baseline && !region && f.optCompiles >= tierCap - 1;
			j.bridge = region && baseResume && baseGeneric && !(osr != null && osr.learned == 5);
			if (replace) f.dirty = false;
		}
		// (--base-emit: the baseline as templates, Base; null where it has an op not there)
		var be = tiers && j.baseline && Base.on && osr == null && !region ? Base.emit(j) : null;
		var mf:MFunc = null;
		var bytes:haxe.io.Bytes = null, len = 0;
		if (be != null) {
			bytes = be.bytes;
			len = be.len;
		} else {
		var tb0 = haxe.Timer.stamp();
		// (E35, --graph2: Graph's MIR for an optimizing compile, where it can)
		if (Graph.on && tiers && !j.baseline && !region) mf = Graph.build(j);
		var walked = mf == null;
		if (mf == null) mf = j.build();
		// (E34: hand-built MIR in place of this compile's, for the ceiling)
		if (ideal != null && ideal == f.code.name && !j.baseline && j.osr == null && !region) {
			var m = Ideal.build(j, ideal);
			if (m != null) {
				mf = m;
				idealCompiles++;
			}
		}
		// (--graph: preheaders, trivial phis, invariant guards hoisted: Guards)
		if (graph && guardPass && tiers && !j.baseline && !region && j.lz && !j.cheap && !f.top) Guards.run(mf, j.loopHeads());
		// (and frame stores of what the word holds: the walker's MIR, its fp)
		if (graph && guardPass && walked && !(ideal != null && ideal == f.code.name) && tiers && !j.baseline && !region && !j.cheap) Guards.stores(mf, j.fp);
		// (and heap loads repeated on a one-way path, then tests a dominating
		// test decided: Guards)
		if (graph && guardPass && !(ideal != null && ideal == f.code.name) && tiers && !j.baseline && !region && !j.cheap) {
			Guards.loads(mf);
			Guards.tests(mf);
		}
		var tb1 = haxe.Timer.stamp();
		if (dump) Sys.stderr().writeString(mf.dump() + "\n");
		var o = new Opt(mf);
		// (tier 0: hxmc's optimizer off by default. It halves compile cost,
		// mostly fewer allocation rounds, for under 2% more instructions:
		// EXPERIMENTS E5)
		mirIns += mf.vals.length;
		if (optimize) o.run();
		Opt.lowered(mf, false);
		mf.compact();
		if (dump) Sys.stderr().writeString("--- opt\n" + mf.dump() + "\n");
		var isel = hxmc.Target.selector(abi);
		var tb2 = haxe.Timer.stamp();
		var lf = isel.select(mf, order(mf));
		var tb3 = haxe.Timer.stamp();
		var ra = new Regalloc(lf, isel, scratch);
		ra.run();
		raRounds += ra.rounds;
		raInsns += ra.insns;
		var tb4 = haxe.Timer.stamp();
		phase[0] += tb1 - tb0; phase[1] += tb2 - tb1; phase[2] += tb3 - tb2; phase[3] += tb4 - tb3;
		var obj = new hxmc.Obj();
		hxmc.Target.emitter(abi, obj).func(lf, ra.usedRegs, true);
		var text = obj.section(".text", Text, 16);
		bytes = text.buf.b;
		len = text.buf.len;
		if (text.relocs.length > 0) {
			// (x86-64's constants in .rodata, RIP-relative: put after the code)
			var ro:hxmc.Obj.Section = null;
			for (s in obj.sections) if (s.name == ".rodata") ro = s;
			var roAt = (len + ro.align - 1) & -ro.align;
			var out = haxe.io.Bytes.alloc(roAt + ro.buf.len);
			out.blit(0, bytes, 0, len);
			out.blit(roAt, ro.buf.b, 0, ro.buf.len);
			for (r in text.relocs) {
				var at = r.sym.section == text ? 0 : roAt;
				out.setInt32(r.offset, at + r.sym.offset + r.addend - r.offset);
			}
			bytes = out;
			len = out.length;
		}
		}
		var dir = Sys.getEnv("JIT2_CODE_DIR");
		var entry = helder.js.eval.jit.JitMem.emitRawBytes(bytes, len);
		if (entry.isNull()) throw "out of code memory";
		// (the code and where it went: f's id, name, compile number, address)
		if (dir != null) sys.io.File.saveBytes(dir + "/" + f.id + "_" + f.code.name + "_" + f.compiles + "_" + StringTools.hex(haxe.Int64.getHigh(entry.toI64()), 0) + StringTools.hex(haxe.Int64.getLow(entry.toI64()), 8) + ".bin", bytes.sub(0, len));
		f.compiles++;
		if (tiers && j.baseline) {
			f.baseGen = f.gen;
			f.baseCode = entry;
			f.baseResumeN = f.resumeOrder.length;
		}
		if (region) regions++;
		else if (!replace) baseRecompiles++;
		else {
			f.entry = entry;
			if (lazyVers) Mem.setI64(rootAddr(f.genRoot), 0, f.gen);
			f.bytes = len;
			if (tiers) {
				if (!j.baseline) f.optCompiles++;
				f.tier = j.baseline ? 1 : 2;
				f.deopts = 0;
			}
		}
		totalBytes += len;
		if (clog != null) {
			var key = osr == null ? "-" : osr.pc + ":" + osr.kinds.join(",") + (osr.generic ? ":g" : "") + (osr.learned > 0 ? ":l" + osr.learned : "");
			var pcs = 0, maxv = 0, sv = 0, phis = 0;
			for (l in j.vers) {
				pcs++;
				if (l.length > maxv) maxv = l.length;
				for (v in l) phis += v.phis.length;
			}
			for (l in j.svers) {
				sv += l.length;
				for (v in l) phis += v.phis.length;
			}
			clog.writeString('C ${f.id} ${f.code.name} ${region ? "region" : j.baseline ? "base" : tiers ? "opt" : "fn"} key=$key learn=${j.learn} steps=$cSteps inl=$cInl vers=${j.nvers} pcs=$pcs maxv=$maxv svers=$sv phis=$phis ops=${f.code.code.length} mir=${mf == null ? 0 : mf.vals.length} bytes=$len ms=${Std.int((haxe.Timer.stamp() - t0) * 1000)}\n');
		}
		if (Sys.getEnv("JIT2_VERS") == f.code.name) {
			var ats = [for (k in j.vers.keys()) k];
			ats.sort((a, b) -> a - b);
			for (at in ats) for (v in j.vers.get(at)) Sys.stderr().writeString('V ${region ? "R" : j.baseline ? "B" : "O"} $at ${v.kinds.join("")}${v.widened ? " w" : ""}${v.block.cold ? " c" : ""}\n');
			for (at in j.svers.keys()) for (v in j.svers.get(at)) Sys.stderr().writeString('S $at ${v.kinds.join("")} ${v.shapes}\n');
		}
		if (j.learn) learnBytes += len;
		compiled++;
		var ms = (haxe.Timer.stamp() - t0) * 1000;
		totalMs += ms;
		if (tiers && !j.baseline && !region) {
			optMs += ms;
			optWords += f.code.code.length;
		}
		return entry;
	}

	// blocks in reverse postorder, the cold ones last
	static function order(f:MFunc):Vector<MBlock> {
		var rpo = f.cfg().rpo, r = new Vector<MBlock>(rpo.length), k = 0;
		for (b in rpo) if (!b.cold) r[k++] = b;
		for (b in rpo) if (b.cold) r[k++] = b;
		return r;
	}

	// ---- MIR
	inline function ins(op:Op, ty:MTy):MIns {
		var i = new MIns(op, ty);
		i.id = mf.vals.length;
		i.block = cur;
		mf.vals.push(i);
		cur.ins.push(i);
		return i;
	}

	function i32(v:Int):Int {
		var i = ins(Const, I32);
		i.imm = v;
		return i.id;
	}

	function i64(v:I64):Int {
		var i = ins(Const, I64);
		i.imm = v.toInt();
		i.imm2 = (v >> 32).toInt();
		return i.id;
	}

	function f64(v:Float):Int {
		var i = ins(ConstF, F64);
		i.f = v;
		return i.id;
	}

	function op1(op:Op, ty:MTy, a:Int):Int {
		var i = ins(op, ty);
		i.a = a;
		return i.id;
	}

	function op2(op:Op, ty:MTy, a:Int, b:Int):Int {
		var i = ins(op, ty);
		i.a = a;
		i.b = b;
		return i.id;
	}

	function cmp(c:Cond, a:Int, b:Int):Int {
		var i = ins(Cmp, I32);
		i.imm = c;
		i.a = a;
		i.b = b;
		return i.id;
	}

	function select(ty:MTy, c:Int, a:Int, b:Int):Int {
		// (not of doubles until hxmc has apps/jit2/hxmc-patches/0001-select-f64.patch:
		// its x64 and a64 selection lower those to an integer cmov/csel, wrongly)
		if (ty == F64) throw "jit2: a Select of doubles";
		var i = ins(Select, ty);
		i.a = c;
		i.b = a;
		i.c = b;
		return i.id;
	}

	function load(base:Int, disp:Int, mem:Int, ty:MTy = I64, size = 8):Int {
		var i = ins(Load, ty);
		i.a = base;
		i.imm = disp;
		i.size = size;
		i.mem = mem;
		return i.id;
	}

	function store(base:Int, disp:Int, v:Int, mem:Int, size = 8) {
		if (v < 0 || base < 0) throw 'a store of no value at pc $pc (op ${code[pc]}) in ${fn.code.name}';
		var i = ins(Store, Void);
		i.a = base;
		i.imm = disp;
		i.c = v;
		i.size = size;
		i.mem = mem;
	}

	function call(fnAddr:Int, args:Array<Int>, tys:Array<MTy>, ret:MTy):Int {
		clearFacts("call");
		calls = true;
		thisLive = false;
		var i = ins(Call, ret);
		i.a = fnAddr;
		i.args = Vector.fromArrayCopy(args);
		i.argTys = Vector.fromArrayCopy(tys);
		return i.id;
	}

	// ---- references to the runtime: by name and index, never by a process
	// address chosen elsewhere. These three are the only way compiled code
	// reaches runtime state or code; the JIT resolves them to immediates here, an
	// AOT backend would emit a relocation for each (DESIGN.md, "AOT").
	// (word i of the roots area: constants, global cells, inline caches, the epoch)
	inline function rtRoot(i:Int):Int return i64(rootAddr(i).toI64());

	// (a helper's or built-in's entry)
	inline function rtHelper(name:String):Int return i64(Lib.sym(name).toI64());

	// (a runtime variable: the thread's shadow stack pointer cell, its limit,
	// the nursery's bounds)
	function rtVar(name:String):Int
		return i64(switch name {
			case "sp": spAddr.toI64();
			case "sp_hw": spHwAddr.toI64();
			case "stack_limit": stackLimit.toI64();
			case "young_start": youngStart.toI64();
			case "young_end": youngEnd.toI64();
			case "young_ptr": youngPtr.toI64();
			case "young_limit": youngLimit.toI64();
			case _: throw "no runtime variable " + name;
		});

	function edge(from:MBlock, to:MBlock) {
		from.succs.push(to);
		to.preds.push(from);
	}

	function jmp(to:MBlock) {
		var i = ins(Jmp, Void);
		i.targets = Vector.fromArrayCopy([to]);
		edge(cur, to);
	}

	function br(c:Int, t:MBlock, f:MBlock) {
		var i = ins(Br, Void);
		i.a = c;
		i.targets = Vector.fromArrayCopy([t, f]);
		edge(cur, t);
		edge(cur, f);
	}

	function block(cold = false):MBlock {
		var b = mf.newBlock();
		b.cold = cold;
		return b;
	}

	function ret(v:Int) {
		var i = ins(Ret, Void);
		i.a = v;
	}

	// ---- words
	function box(k:Int, v:Int):Int {
		return switch k {
			case K.INT: op2(Or, I64, op1(ZExt, I64, v), i64(INT_TAG));
			// (a branch to a cold NaN block instead: 3% more Ir on the object kernels,
			// in compile cost: EXPERIMENTS E11)
			case K.NUM if (baseline && baseGeneric && canonNum):
				// (the generic baseline computes in numbers: an integral one boxed as
				// an int, as the runtime does, so that ints stay ints in what it
				// records and in the words it passes on)
				var bits = op1(FToBits, I64, v), t = op1(Trunc, I32, op1(F2I, I64, v));
				var isInt = cmp(CEq, op1(FToBits, I64, op1(I2F, F64, t)), bits);
				select(I64, isInt, op2(Or, I64, op1(ZExt, I64, t), i64(INT_TAG)),
					select(I64, cmp(FNe, v, v), i64(NAN_WORD), op2(Add, I64, bits, i64(DBL_OFF))));
			case K.NUM: select(I64, cmp(FNe, v, v), i64(NAN_WORD), op2(Add, I64, op1(FToBits, I64, v), i64(DBL_OFF)));
			case K.BOOL: select(I64, v, i64(TRUE), i64(FALSE));
			case _: v;
		}
	}

	function toF(k:Int, v:Int):Int return k == K.INT ? op1(I2F, F64, v) : v;

	// the value of slot s as kind k (one it fits)
	function coerce(s:Int, k:Int):Int {
		var have = kind[s];
		if (have == k || k == K.IDX) return val[s];
		if (k == K.NUM) return toF(have, val[s]);
		return box(have, val[s]);
	}

	inline function word(s:Int):Int return box(kind[s], val[s]);

	// ---- the state
	inline function top(n = 0):Int return nloc + sp - 1 - n;

	function push(k:Int, v:Int) {
		var s = nloc + sp++;
		set(s, k, v);
	}

	inline function set(s:Int, k:Int, v:Int) {
		kind[s] = k;
		val[s] = v;
		homed[s] = false;
		idx[s] = false;
	}

	function save():{kind:Array<Int>, val:Array<Int>, homed:Array<Bool>, idx:Array<Bool>, sp:Int, facts:Map<Int, I64>, fnFacts:Map<Int, I64>}
		return {kind: kind.copy(), val: val.copy(), homed: homed.copy(), idx: idx.copy(), sp: sp, facts: facts.copy(), fnFacts: fnFacts.copy()};

	function restore(st:{kind:Array<Int>, val:Array<Int>, homed:Array<Bool>, idx:Array<Bool>, sp:Int, facts:Map<Int, I64>, fnFacts:Map<Int, I64>}) {
		facts = st.facts.copy();
		fnFacts = st.fnFacts.copy();
		kind = st.kind.copy();
		val = st.val.copy();
		homed = st.homed.copy();
		idx = st.idx.copy();
		sp = st.sp;
	}

	// the version for pc of the state's kinds (dead locals dropped). New
	// incomparable versions (specializations) are made only at loop headers,
	// from hot edges, up to verCap a header; any other state goes to the join of
	// its kinds and an existing version's (widening: i+f = f, else w), made where
	// missing. Widening chains are bounded by the kinds' height (two steps a
	// slot), so they need no cap; the budget still bounds the whole.
	// (policy 0 is the earlier one: verCap at every pc, then the all-WORD version)
	function version(at:Int, cold:Bool, exact = false):Ver {
		var n = nloc + sp, want = [for (s in 0...n) s < nloc && !live[at][s] ? K.DEAD : kind[s] == K.INT && idx[s] && policy != 0 ? K.IDX : kind[s]];
		// (tiers: a value known no number is versioned as any value: both are
		// the same word, and what REF saves is small next to the copies)
		if (tiers && refWord && !exact) for (s in 0...n) if (want[s] == K.REF) want[s] = K.WORD;
		// (not a refinement's arm, exact: made generic, the op would refine again)
		if (overBudget() && !exact && !budgetJoin) for (s in 0...n) if (want[s] != K.DEAD && want[s] < K.MARK) want[s] = K.WORD;
		if (hdrNum && tiers && !baseline && !cheap && inl == null && headers[at]) for (s in 0...nloc) if (want[s] == K.INT && !idx[s]) {
			var c = fn.headerCells.get(at * 1024 + s);
			if (c != null && (Mem.getI64(rootAddr(c), 0) & (3 : I64)) == (3 : I64)) want[s] = K.NUM;
		}
		// (a generic baseline: one version a pc, every value a word)
		if (baseline && baseGeneric) {
			for (s in 0...n) if (want[s] != K.DEAD && want[s] < K.MARK) want[s] = K.WORD;
			exact = false;
		}
		var list = vers.get(at);
		if (list == null) vers.set(at, list = []);
		arrShapes = null;
		// (--budget-join: past the step budget, the existing version it fits
		// losing least, else the join with all of them: bounded by the
		// kinds' height, and ints and numbers join to numbers, not words)
		if (budgetJoin && overBudget() && !exact && list.length > 0) {
			var fit:Ver = null, fc = 1 << 30;
			for (v in list) if (v.kinds.length == n && fitsAll(want, v.kinds)) {
				var c = loss(want, v.kinds);
				if (c < fc) {
					fc = c;
					fit = v;
				}
			}
			if (fit != null) return hot(fit, cold);
			var best = want.copy();
			for (v in list) if (v.kinds.length == n) {
				var j = [for (s in 0...n) K.join(best[s], v.kinds[s])];
				if (j.indexOf(-1) < 0) best = j;
			}
			var v = made(at, best, list, cold);
			v.widened = true;
			return v;
		}
		if (single() && !(exact && at == pc) && (svHdr || !headers[at])) {
			var v = singleVer(at, want, list, cold);
			if (v != null) return v;
			arrShapes = null;
		}
		// (--single-version: an arm keeps the facts of the state it splits)
		if (single() && exact && at == pc) {
			var ws = inl == null ? slotShapes(want, headers[at], at) : null;
			var wa = inl == null && arrayVers == 3 && arrAlias ? aliases(want, at) : null;
			arrShapes = ws;
			for (v in list) if (v.exact && v.kinds.length == n && same(want, v.kinds) && sameShapes(v.shapes, ws) && sameAlias(v.alias, wa)) return hot(v, cold);
			var v = made(at, want, list, cold);
			v.exact = true;
			v.shapes = ws;
			v.alias = wa;
			return v;
		}
		// (at a loop header, the objects' shapes known: a version that has
		// no more of them; a specialization with them where hot, a back edge's
		// that kept them, so that the loop's accesses test none)
		// (cold edges too: refine's non-int arms are cold, and doubles' code would lose them)
		var ws = shapeVersions && inl == null && !(baseline && baseGeneric) && !(single() && (svHdr || !headers[at])) ? slotShapes(want, headers[at], at) : null;
		// (and a stack copy of a local kept the local's value, so that what a
		// test on the copy learns is known of the local)
		var wa = (aliasVers || arrayVers == 3 && arrAlias) && inl == null && !(baseline && baseGeneric) && !(single() && (svHdr || !headers[at])) ? aliases(want, at) : null;
		if (ws != null || wa != null) {
			var sl = svers.get(at);
			if (sl == null) svers.set(at, sl = []);
			for (v in sl) if (v.kinds.length == n && same(want, v.kinds) && sameShapes(v.shapes, ws) && sameAlias(v.alias, wa)) return hot(v, cold);
			if (sl.length < (headers[at] ? vcap : shapeCap) && nvers < budget) {
				var v = made(at, want, sl, cold);
				v.shapes = ws;
				v.alias = wa;
				shapeVers++;
				return v;
			}
		}
		for (v in list) if (v.kinds.length == n && same(want, v.kinds)) return hot(v, cold);
		if (policy == 0) {
			if (exact || list.length < vcap && nvers < budget) return made(at, want, list, cold);
			for (v in list) if (v.kinds.length == n && fitsAll(want, v.kinds)) return hot(v, cold);
			return made(at, [for (k in want) k == K.DEAD || k >= K.MARK ? k : K.WORD], list, cold);
		}
		if (exact && (exactCap == 0 || list.length < exactCap) || list.length == 0) {
			var v = made(at, want, list, cold);
			v.exact = exact;
			return v;
		}
		if (!cold && headers[at] && specs(list) < vcap && nvers < budget) return made(at, want, list, cold);
		if (policy == 1) {
			// (the version it fits; else the join changing that version's kinds least)
			var best:Array<Int> = null, cost = 1 << 30;
			for (v in list) if (v.kinds.length == n) {
				if (fitsAll(want, v.kinds)) return hot(v, cold);
				var j = [for (s in 0...n) K.join(want[s], v.kinds[s])];
				if (j.indexOf(-1) >= 0) continue;
				var c = loss(v.kinds, j);
				if (c < cost) {
					cost = c;
					best = j;
				}
			}
			if (best == null) best = want;
			// (cheap: past the cap, the join with all of them, so that a pc's
			// versions are bounded by the cap and the kinds' height)
			if (cheap && list.length >= vcap || optJoin && tiers && !cheap && (joinAll || !headers[at])) {
				best = want.copy();
				for (v in list) if (v.kinds.length == n) {
					var j = [for (s in 0...n) K.join(best[s], v.kinds[s])];
					if (j.indexOf(-1) < 0) best = j;
				}
			}
			if (nvers >= 2 * budget) best = [for (k in want) k == K.DEAD || k >= K.MARK ? k : K.WORD];
			for (v in list) if (v.kinds.length == n && same(best, v.kinds)) return hot(v, cold);
			var v = made(at, best, list, cold);
			v.widened = true;
			return v;
		}
		// policies 2 and 3 (2 with pcold): the join with the version losing least of the state's precision
		var best:Array<Int> = null, cost = 1 << 30;
		for (v in list) if (v.kinds.length == n) {
			var j = [for (s in 0...n) K.join(want[s], v.kinds[s])];
			if (j.indexOf(-1) >= 0) continue;
			var c = loss(want, j) * 2 + (v.block.cold ? 1 : 0);
			if (c < cost) {
				cost = c;
				best = j;
			}
		}
		if (best == null) best = want;
		for (v in list) if (v.kinds.length == n && same(best, v.kinds)) return hot(v, cold);
		if (list.length - specs(list) < vcap && nvers < 2 * budget) {
			var v = made(at, best, list, cold);
			v.widened = true;
			return v;
		}
		// (past the caps: the existing version it fits losing least, else the generic one)
		var fit:Ver = null, fc = 1 << 30;
		for (v in list) if (v.kinds.length == n && fitsAll(want, v.kinds)) {
			var c = loss(want, v.kinds);
			if (c < fc) {
				fc = c;
				fit = v;
			}
		}
		if (fit != null) return hot(fit, cold);
		var g = [for (k in want) k == K.DEAD || k >= K.MARK ? k : K.WORD];
		for (v in list) if (v.kinds.length == n && same(g, v.kinds)) return hot(v, cold);
		var v = made(at, g, list, cold);
		v.widened = true;
		return v;
	}

	// (--single-version, E24: optimized code with one version a pc. Its kinds
	// are the join of what arrives before it is compiled (drain() takes pcs in
	// order); a loop header's are what its back edges recorded in the
	// baseline. What arrives later and does not fit is checked by goto(),
	// exiting where the check fails; null where code cannot exit, for the
	// policy below. A refinement's arms stay versions of their op alone.)
	inline function single():Bool return singleVersion && tiers && !baseline && !cheap && (inl == null || svInline);
	public static var svInline = true;
	public static var svArms = false;
	public static var svHdr = true;
	public static var svIntFeedback = true;

	function singleVer(at:Int, want:Array<Int>, list:Array<Ver>, cold:Bool):Ver {
		var n = want.length, checks = inl == null && lz;
		// (in the last compile, where nothing would learn from a misfit's
		// exit, which every run would take: the BBV policy below)
		if (checks && lastOpt) checks = false;
		var tgt = headers[at] && inl == null ? [for (s in 0...n) fedKind(at, s, want[s], checks)] : want;
		// (the facts known of the slots: those all arrivals have, where they
		// arrive before; checked where they arrive later)
		var ws = inl == null && !(headers[at] && fn.noProof.exists(at)) ? slotShapes(want, headers[at], at) : null;
		var wa = inl == null && !headers[at] && arrayVers == 3 && arrAlias ? aliases(want, at) : null;
		arrShapes = ws;
		for (v in list) if (!v.exact && v.kinds.length == n) {
			var j = [for (s in 0...n) K.join(want[s], v.kinds[s])];
			if (j.indexOf(-1) >= 0) continue;
			if (!v.started && fitsAll(want, v.kinds)) {
				v.shapes = meetShapes(v.shapes, ws);
				v.alias = meetAlias(v.alias, wa);
				return hot(v, cold);
			}
			if (!v.started && !(headers[at] && checks)) {
				// (not compiled yet: replaced by the join, to which it jumps)
				var w = made(at, j, list, cold);
				w.widened = true;
				w.shapes = meetShapes(v.shapes, ws);
				w.alias = meetAlias(v.alias, wa);
				v.fwd = w;
				list.remove(v);
				return w;
			}
			if (v.alias != null) for (s in 0...n) if (v.alias[s] >= 0 && (wa == null || wa[s] != v.alias[s])) return null;
			if (v.shapes != null) for (i in n...2 * n) if (v.shapes[i] != 0 && (ws == null || ws[i] != v.shapes[i])) return null;
			if (fitsAll(want, v.kinds) && !lacks(v.shapes, ws)) return hot(v, cold);
			return checks ? hot(v, cold) : null;
		}
		var v = made(at, tgt, list, cold);
		v.shapes = ws;
		v.alias = wa;
		return v;
	}

	var arrShapes:Array<I64> = null; // (singleVer: the arrival's facts)

	static function meetShapes(a:Array<I64>, b:Array<I64>):Array<I64> {
		if (a == null || b == null) return null;
		var r = [for (i in 0...a.length) a[i] == b[i] ? a[i] : (0 : I64)];
		for (x in r) if (x != 0) return r;
		return null;
	}

	static function meetAlias(a:Array<Int>, b:Array<Int>):Array<Int> {
		if (a == null || b == null) return null;
		var r = [for (i in 0...a.length) a[i] == b[i] ? a[i] : -1];
		for (x in r) if (x >= 0) return r;
		return null;
	}

	// (facts the version has that the arrival lacks)
	static function lacks(v:Array<I64>, a:Array<I64>):Bool {
		if (v != null) for (i in 0...v.length) if (v[i] != 0 && (a == null || a[i] != v[i])) return true;
		return false;
	}

	// (a loop header's slot: the kind its back edges recorded, else k; joined
	// with k where code cannot check)
	function fedKind(at:Int, s:Int, k:Int, narrow:Bool):Int {
		if (k == K.DEAD || k >= K.MARK) return k;
		var c = fn.headerCells.get(at * 1024 + s);
		var bits = c == null ? 0 : Mem.getI64(rootAddr(c), 0).toInt() & 7;
		if (bits == 0) return k;
		var f = bits == 1 ? K.INT : bits & 4 == 0 ? K.NUM
			: bits == 4 && (k == K.BOOL || k == K.WORD) ? k : K.WORD;
		return narrow ? f : K.join(k, f);
	}

	// (--single-version: the state narrowed to version v's kinds by checks; one
	// that fails records the slot's kind at a header and exits. False where
	// one would always fail: the exit taken)
	function narrowTo(at:Int, v:Ver):Bool {
		var want = wanted(at), st = save(), fail:MBlock = null, bad:Array<Int> = [];
		for (s in 0...want.length) if (!K.fits(want[s], v.kinds[s])) {
			var k = v.kinds[s], h = kind[s], w = val[s];
			bad.push(s);
			var c = -1, nv = -1;
			if ((h == K.WORD || h == K.REF) && k == K.INT) {
				c = cmp(CUGe, w, i64(INT_TAG));
				nv = op1(Trunc, I32, w);
			} else if ((h == K.WORD || h == K.REF) && k == K.NUM) {
				c = cmp(CUGe, w, i64(DBL_OFF));
				nv = -2;
			} else if ((h == K.WORD || h == K.REF) && k == K.BOOL) {
				c = cmp(CEq, op2(Or, I64, w, i64(1)), i64(TRUE));
				nv = op1(Trunc, I32, op2(And, I64, w, i64(1)));
			} else if (h == K.NUM && k == K.INT) {
				nv = op1(Trunc, I32, op1(F2I, I64, w));
				c = cmp(CEq, op1(FToBits, I64, op1(I2F, F64, nv)), op1(FToBits, I64, w));
			} else if (h == K.INT && k == K.IDX) {
				c = cmp(CLt, w, i32(0x7FFFFFFF));
				nv = w;
			}
			if (c < 0) {
				fail = null;
				break;
			}
			if (fail == null) fail = block(true);
			var ok = block();
			br(c, ok, fail);
			cur = ok;
			if (nv == -2) {
				var ib = block(), db = block(), jb = block();
				br(cmp(CUGe, w, i64(INT_TAG)), ib, db);
				cur = ib;
				var a = op1(I2F, F64, op1(Trunc, I32, w));
				jmp(jb);
				cur = db;
				var d = op1(BitsToF, F64, op2(Sub, I64, w, i64(DBL_OFF)));
				jmp(jb);
				cur = jb;
				nv = phi(F64, [a, d]);
			}
			set(s, k == K.IDX ? K.INT : k, nv);
			idx[s] = k == K.IDX;
		}
		var always = bad.length > 0 && fail == null;
		// (facts: an object's shape or layout, a string, the epoch)
		var ffail:MBlock = null, n = want.length, sh = v.shapes;
		if (!always && sh != null) for (i in 0...n) if (sh[i] != 0 && (arrShapes == null || arrShapes[i] != sh[i])) {
			if (ffail == null) ffail = block(true);
			factTest(val[i], sh[i], ffail);
		}
		if (!always && sh != null && sh[2 * n] != 0 && (arrShapes == null || arrShapes[2 * n] != sh[2 * n])) {
			if (ffail == null) ffail = block(true);
			var ok = block();
			br(cmp(CEq, load(rtRoot(Obj.epochRoot), 0, Opt.MCallOnly), i64(sh[2 * n])), ok, ffail);
			cur = ok;
		}
		var after = save(), ok = cur;
		if (ffail != null) {
			restore(st);
			cur = ffail;
			narrowExits++;
			exitTo(at, wanted(at), false, 3);
		}
		if (bad.length > 0) {
			restore(st);
			if (fail != null) cur = fail;
			narrowExits++;
			if (headers[at] && inl == null) for (s in bad) recordKind(at, s);
			exitTo(at, wanted(at));
		}
		if (always) return false;
		restore(after);
		cur = ok;
		return true;
	}

	// (to fail unless ov has fact f: a shape, a layout or a string's shape)
	function factTest(ov:Int, f:I64, fail:MBlock) {
		if ((f >> 32) == (0x4C4159 : I64)) {
			var isObj = block(), ok = block();
			ifObject(ov, isObj, fail);
			cur = isObj;
			var id = op1(ZExt, I64, op2(And, I32, load(ov, 0, Opt.MField, I32, 4), i32(0xFFFFFF)));
			var l = load(op2(Add, I64, i64(Obj.Shape.layoutTable.toI64()), op2(Shl, I64, id, i64(2))), 0, Opt.MConst, I32, 4);
			br(cmp(CEq, l, i32((f & 0xFFFFFFFF).toInt())), ok, fail);
			cur = ok;
		} else if (f == Obj.strShape.word()) {
			var ref = block(), ok = block();
			br(cmp(CULt, op2(Sub, I64, ov, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, fail);
			cur = ref;
			br(cmp(CEq, op2(Or, I32, load(ov, -8, Opt.MConst, I32, 2), i32(1)), i32(17)), ok, fail);
			cur = ok;
		} else shapeTest(ov, f, fail);
		facts.set(ov, f);
	}

	// (the kind of slot s, recorded in loop header at's cell. --single-version:
	// in the baseline, which computes in doubles, an integral double as an int)
	function recordKind(at:Int, s:Int) {
		var cell = headerCell(at, s);
		if (kind[s] == K.NUM || kind[s] == K.INT) {
			record(cell, kind[s] == K.INT ? 1 : 2);
			return;
		}
		var w = coerce(s, K.WORD);
		var dbl = i64(INT_TAG | 2);
		if (baseline && singleVersion && svIntFeedback) {
			var d = op1(BitsToF, F64, op2(Sub, I64, w, i64(DBL_OFF)));
			var t = op1(I2F, F64, op1(Trunc, I32, op1(F2I, I64, d)));
			dbl = select(I64, cmp(CEq, op1(FToBits, I64, t), op1(FToBits, I64, d)), i64(INT_TAG | 1), dbl);
		}
		var bit = select(I64, cmp(CUGe, w, i64(INT_TAG)), i64(INT_TAG | 1), select(I64, cmp(CUGe, w, i64(DBL_OFF)), dbl, i64(INT_TAG | 4)));
		var c = rtRoot(cell);
		store(c, 0, op2(Or, I64, load(c, 0, Opt.MCallOnly), bit), Opt.MOther);
	}

	// (the shape words of the state's object slots known, then the W_FN words
	// of its function slots known (fnFacts), null if neither)
	function slotShapes(want:Array<Int>, header:Bool, at:Int):Array<I64> {
		var r:Array<I64> = null, n = want.length;
		for (s in 0...n) if (want[s] == K.WORD || want[s] == K.REF) {
			var f = facts.get(val[s]), w = fnFacts.get(val[s]);
			// (3: a loop's array locals, inside it)
			// (a double array's shape as an array's)
			var arr = f == Obj.arrayRoot.word() || Obj.dblArrays && f == Obj.arrayDblRoot.word();
			if (arr && arrayVers == 3 && !(s < nloc && arrayLoopAt(at, s))) f = null;
			if (arr && arrayVers == 0) f = null;
			// (arrays, everywhere, only at loop headers: a version each elsewhere cost more than it saved)
			if (arr && !header && arrayVers < 2) f = null;
			if (f != null || w != null) {
				if (r == null) r = [for (_ in 0...2 * n + 1) (0 : I64)];
				if (f != null) r[s] = f;
				if (w != null) r[n + s] = w;
			}
		}
		// (and the epoch, where tested since the last call)
		var e = epochFacts ? facts.get(EPOCH) : null;
		if (e != null) {
			if (r == null) r = [for (_ in 0...2 * n + 1) (0 : I64)];
			r[2 * n] = e;
		}
		return r;
	}

	// (all locals, or (arrAlias) a loop's array locals, inside it)
	function aliases(want:Array<Int>, at:Int):Array<Int> {
		var r:Array<Int> = null, n = want.length;
		for (s in nloc...n) if (want[s] == K.WORD || want[s] == K.REF)
			for (l in 0...nloc) if (want[l] == want[s] && val[l] == val[s] && (aliasVers || arrayLoopAt(at, l))) {
				if (r == null) r = [for (_ in 0...n) -1];
				r[s] = l;
				break;
			}
		return r;
	}

	static function sameAlias(a:Array<Int>, b:Array<Int>):Bool {
		if (a == null || b == null) return a == b;
		for (s in 0...a.length) if (a[s] != b[s]) return false;
		return true;
	}

	static function sameShapes(a:Array<I64>, b:Array<I64>):Bool {
		if (a == null || b == null) return a == b;
		for (s in 0...a.length) if (a[s] != b[s]) return false;
		return true;
	}

	// (the precision lost from kinds a to b, b a widening of a)
	static function loss(a:Array<Int>, b:Array<Int>):Int {
		var c = 0;
		for (s in 0...a.length) if (a[s] != b[s]) c += b[s] == K.WORD ? 4 : 1;
		return c;
	}

	static function specs(list:Array<Ver>):Int {
		var c = 0;
		for (v in list) if (!v.widened) c++;
		return c;
	}

	static function same(a:Array<Int>, b:Array<Int>):Bool {
		for (i in 0...a.length) if (a[i] != b[i]) return false;
		return true;
	}

	static function fitsAll(a:Array<Int>, b:Array<Int>):Bool {
		for (i in 0...a.length) if (!K.fits(a[i], b[i])) return false;
		return true;
	}

	function hot(v:Ver, cold:Bool):Ver {
		if (!cold) v.block.cold = false;
		return v;
	}

	function made(at:Int, kinds:Array<Int>, list:Array<Ver>, cold:Bool):Ver {
		var save = cur;
		var v = new Ver(at, kinds, block(cold));
		cur = v.block;
		v.home = baseline && baseGeneric && frameHome;
		v.phis = [for (k in kinds) if (k == K.DEAD || v.home && (k == K.WORD || k == K.REF)) -1 else ins(Phi, K.ty(k)).id];
		cur = save;
		list.push(v);
		nvers++;
		work.push(v);
		return v;
	}

	// jump to the version of the state at pc `at`, coercing the values to its kinds
	// (regionLoop: the pcs a region compiles, [regLo, regHi]; outside, an exit)
	var regLo = -1;
	var regHi = -1;

	function regionBounds() {
		var ends = new Map<Int, Int>(), p = 0;
		while (p < code.length) {
			for (t in succs(p)) if (t <= p && (!ends.exists(t) || ends.get(t) < p)) ends.set(t, p);
			p += 1 + B.SIZE[code[p]];
		}
		var at = osr.pc, lo = -1, hi = -1;
		for (h => e in ends) if (h <= at && at <= e && (lo < 0 || e - h < hi - lo)) {
			lo = h;
			hi = e;
		}
		if (lo < 0) {
			// (in no loop: to the next loop's header, which is a region of its own)
			lo = at;
			hi = code.length;
			for (h in ends.keys()) if (h > at && h - 1 < hi) hi = h - 1;
		}
		regLo = lo;
		regHi = hi;
	}

	function goto(at:Int, exact = false) {
		if (bridgeArmed && inl == null && headers[at]) {
			var want = wanted(at);
			for (s in 0...want.length) if (want[s] != K.DEAD && want[s] < K.MARK) want[s] = K.WORD;
			exitTo(at, want, false, 5);
			return;
		}
		if (baseline && inl == null && headers[at] && at <= pc && !fn.top) {
			var want = wanted(at);
			// (the generic baseline: the words its version has, ints boxed as ints)
			if (baseGeneric) for (s in 0...want.length) if (want[s] != K.DEAD && want[s] < K.MARK) want[s] = K.WORD;
			// (the kinds each slot had at the back edges: what OSR enters with)
			if (headerKinds) for (s in 0...want.length) if (want[s] == K.WORD || want[s] == K.NUM) recordKind(at, s);
			countHot(1, no -> {
				// (OSR only where the runtime finds it worth it now)
				var r = helper("jit2_hot", [i32(fn.id), i32(1)], [I32, I32], I64, false);
				var go = block(true);
				br(cmp(CNe, r, i64(0)), go, no);
				cur = go;
				exitTo(at, want, false, 4);
			});
		}
		if (regLo >= 0 && inl == null && !learn && (at < regLo || at > regHi) && at != osr.pc) {
			exitTo(at, wanted(at));
			return;
		}
		// (mode 2: only a refined value's outcomes wait until they run; the rest eagerly)
		// (not in inlined code: its exits would be the callee's, compiled for the
		// callee, and the caller's copy would take them every time)
		// (a learning region: back to its loop's header or out of the loop by an exit)
		if (learn && learnArmed && !learnBypass && inl == null) {
			if (at == learnHead && pc >= at) {
				if (!learnLoop) {
					exitTo(at, wanted(at), false, learnIters > 0 ? 1 : 2);
					return;
				}
				// (learnIters iterations, then what they learned compiled)
				var cnt = rtRoot(learnCount < 0 ? learnCount = root(W.of(INT_TAG)) : learnCount);
				var n = op2(Add, I64, load(cnt, 0, Opt.MCallOnly), i64(1));
				store(cnt, 0, n, Opt.MOther);
				var st = save(), more = block(), done = block(true);
				br(cmp(CULt, n, i64(INT_TAG | learnIters)), more, done);
				cur = done;
				exitTo(at, wanted(at), false, 2);
				restore(st);
				cur = more;
				learnBypass = true;
				goto(at, exact);
				learnBypass = false;
				return;
			}
			if (at < learnHead || at > learnEnd) {
				exitTo(at, wanted(at), false, 2);
				return;
			}
			// (an inner loop's back edge: not run generically to its end)
			if (at <= pc) {
				var cnt = rtRoot(innerCount < 0 ? innerCount = root(W.of(INT_TAG)) : innerCount);
				var n = op2(Add, I64, load(cnt, 0, Opt.MCallOnly), i64(1));
				store(cnt, 0, n, Opt.MOther);
				var st = save(), more = block(), done = block(true);
				br(cmp(CULt, n, i64(INT_TAG | learnInner)), more, done);
				cur = done;
				exitTo(at, wanted(at), false, 2);
				restore(st);
				cur = more;
				learnBypass = true;
				goto(at, exact);
				learnBypass = false;
				return;
			}
		}
		// (3: into a loop, its array locals tested once, so that only its body
		// knowing them is compiled; one not an array exits to the generic one.
		// With --dbl-arrays, not those met as double or new arrays: unproved)
		if (arrayVers == 3 && headers[at] && lz && inl == null && !learn && !fn.noProof.exists(at) && !fn.top)
			for (a in arrLoops) if (a.head == at) for (l in a.locs)
				if (live[at][l] && (kind[l] == K.WORD || kind[l] == K.REF) && facts.get(val[l]) != Obj.arrayRoot.word()
					&& !unproved(a, l)) {
					var st = save(), fail = block(true);
					var v = val[l];
					shapeTest(v, Obj.arrayRoot.word(), fail);
					var ok = cur, fs = facts;
					restore(st);
					cur = fail;
					var ss = a.sites.get(l);
					if (ss != null && ss.length > 0 && dblLearns()) {
						// (a double array: its element ops told so, all at once, by one
						// exit; the proof is left out for it at the next compile)
						var obj = block(true), isD = block(true), notD = block(true);
						ifObject(v, obj, notD);
						cur = obj;
						br(cmp(CEq, load(v, 0, Opt.MField), i64(Obj.arrayDblRoot.word())), isD, notD);
						cur = isD;
						var cells = [for (p in ss) for (k in [1018, 1019]) cellAt(p, k)];
						// (the first by the exit itself, which then finds it new)
						for (c in cells.slice(1)) {
							var r = rtRoot(c);
							store(r, 0, op2(Or, I64, load(r, 0, Opt.MCallOnly), i64(INT_TAG | 2)), Opt.MOther);
						}
						exitTo(at, wanted(at), false, 0, cells[0], 2);
						cur = notD;
					}
					if (dblLearns()) {
						// (a new empty array: not proved, by an exit for it alone; the
						// loop keeps its proof of the others)
						var obj = block(true), isN = block(true), notN = block(true);
						ifObject(v, obj, notN);
						cur = obj;
						br(cmp(CEq, load(v, 0, Opt.MField), i64(Obj.arrayNewRoot.word())), isN, notN);
						cur = isN;
						exitTo(at, wanted(at), false, 0, cellAt(at, 512 + (l & 511)), 4);
						cur = notN;
					}
					exitTo(at, wanted(at), false, 3);
					restore(st);
					facts = fs;
					cur = ok;
					entryProofs++;
				}
		if (stringProofs && headers[at] && lz && inl == null && !learn && !fn.noProof.exists(at) && !fn.top)
			for (a in arrLoops) if (a.head == at) for (l in a.strs)
				if (live[at][l] && (kind[l] == K.WORD || kind[l] == K.REF) && facts.get(val[l]) != Obj.strShape.word()) {
					var st = save(), fail = block(true), ref = block(), ok = block();
					var v = val[l];
					br(cmp(CULt, op2(Sub, I64, v, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, fail);
					cur = ref;
					br(cmp(CEq, op2(Or, I32, load(v, -8, Opt.MConst, I32, 2), i32(1)), i32(17)), ok, fail);
					cur = ok;
					facts.set(v, Obj.strShape.word());
					var fs = facts;
					restore(st);
					cur = fail;
					exitTo(at, wanted(at), false, 3);
					restore(st);
					facts = fs;
					cur = ok;
					entryProofs++;
				}
		// (the epoch, in a loop that calls a method: tested once on the way in,
		// which the loop's method reads then need not)
		if (epochFacts && headers[at] && lz && inl == null && !learn && !fn.noProof.exists(at) && !fn.top && facts.get(EPOCH) == null)
			for (a in arrLoops) if (a.head == at && a.proto) {
				var st = save(), fail = block(true), ok = block();
				var e = Mem.getI64(Obj.epochAddr, 0);
				br(cmp(CEq, load(rtRoot(Obj.epochRoot), 0, Opt.MCallOnly), i64(e)), ok, fail);
				cur = fail;
				exitTo(at, wanted(at), false, 3);
				restore(st);
				cur = ok;
				facts.set(EPOCH, e);
				entryProofs++;
				break;
			}
		if (lz && (inl == null || inlExits && tiers && refArm && outer().lz) && (lazyMode != 2 || refArm && !fn.top)) {
			var want = wanted(at), key = at + ":" + want.join(",");
			if (forced) fn.reach(key, at);
			forced = false;
			var list = vers.get(at);
			var have = false;
			if (list != null) for (v in list) if (v.kinds.length == want.length && same(want, v.kinds)) have = true;
			// (past the cap a pc's versions widen as eagerly)
			var n = fn.reachedAt.exists(at) ? fn.reachedAt.get(at) : 0;
			if (!have && !fn.reached.exists(key) && n < verCap) {
				exitTo(at, want);
				return;
			}
			if (fn.reached.exists(key)) exact = true;
		}
		var v = version(at, policy == 2 ? pcold : cur.cold, exact);
		if (single() && (!fitsAll(wanted(at), v.kinds) || lacks(v.shapes, arrShapes)) && !narrowTo(at, v)) return;
		arrShapes = null;
		jumpTo(v);
	}

	// (the jump to version v, the state's values coerced to its kinds)
	function jumpTo(v:Ver) {
		if (v.home) for (s in 0...v.kinds.length) if ((v.kinds[s] == K.WORD || v.kinds[s] == K.REF) && !homed[s])
			store(fp, (2 + s) * 8, coerce(s, K.WORD), Opt.MFrame);
		var args = [for (s in 0...v.kinds.length) v.kinds[s] == K.DEAD || v.phis[s] < 0 ? -1 : coerce(s, v.kinds[s])];
		var from = cur;
		jmp(v.block);
		for (s in 0...args.length) if (args[s] >= 0) mf.vals[v.phis[s]].addArg(args[s]);
		cur = from;
	}

	// the kinds of the state at pc `at` as a version's (dead locals dropped)
	function wanted(at:Int):Array<Int> {
		var n = nloc + sp;
		return [for (s in 0...n) s < nloc && !live[at][s] ? K.DEAD : kind[s] == K.INT && idx[s] && policy != 0 ? K.IDX : kind[s]];
	}

	// lazy versioning: a jump to a version not yet run. The state boxed home,
	// the runtime compiles the function again with the version and an entry
	// at this state, and runs it from here: its result is this code's
	// (Guards: an exit in block b with loop header version v's state, its
	// slots' values hs: a hoisted guard's, at the header's pc, learned 3)
	public static var guardPass = true;

	function loopHeads():Array<Guards.LoopHead> {
		var r:Array<Guards.LoopHead> = [];
		for (pc => list in vers)
			if (headers[pc] && !fn.noProof.exists(pc))
				for (v in list)
					if (v.fwd == null && v.started && !v.home && !v.exact)
						r.push({
							block: v.block,
							slots: [for (s in 0...v.kinds.length) v.alias != null && v.alias[s] >= 0 ? v.phis[v.alias[s]] : v.phis[s]],
							exit: (b, hs) -> hoistExit(v, b, hs),
							name: fn.code.name + " hdr " + pc
						});
		return r;
	}

	function hoistExit(v:Ver, b:MBlock, hs:Array<Int>) {
		cur = b;
		sp = v.kinds.length - nloc;
		for (s in 0...kind.length) {
			kind[s] = s < v.kinds.length ? v.kinds[s] : K.DEAD;
			if (kind[s] == K.IDX) kind[s] = K.INT;
			val[s] = s < v.kinds.length ? hs[s] : -1;
			if (kind[s] != K.DEAD && val[s] < 0) throw "Guards: a header slot without a value";
		}
		exitTo(v.pc, v.kinds.copy(), false, 3);
	}

	function exitTo(at:Int, want:Array<Int>, generic = false, learned = 0, cell = -1, bit = 1, slot = -1) {
		var ins0 = mf.vals.length;
		for (s in 0...want.length) {
			var k = want[s];
			if (k == K.DEAD) continue;
			store(fp, (2 + s) * 8, box(k == K.IDX ? K.INT : k, coerce(s, k)), Opt.MFrame);
		}
		var e = new Exit(fn.id, at, want, generic);
		e.learned = learned;
		e.gen = fn.gen;
		if (inl != null) {
			var o = outer();
			e.outer = o.fn.id;
			e.outerGen = o.fn.gen;
		}
		if (refArm && armCell >= 0 && learned == 0 && !generic) {
			e.cell = armCell;
			e.bit = armBit;
			e.known = Mem.getI64(rootAddr(armCell), 0);
		}
		if (cell >= 0) {
			e.cell = cell;
			e.bit = bit;
			e.known = Mem.getI64(rootAddr(cell), 0);
			if (slot >= 0 && slot < want.length && want[slot] == K.WORD) e.slot = slot;
			// (bit 0: only what the word is, where known)
			if (bit == 0 && e.slot < 0) e.cell = -1;
		}
		if (traceExits) Sys.stderr().writeString('mkexit f${fn.id}${inl != null ? "i" + outer().fn.id : ""} ${fn.code.name} at ${at} pc ${pc} op ${code[pc]} learned ${learned} cell ${cell} refArm ${refArm} last ${outer().lastOpt} id ${Exit.all.length}\n');
		Exit.all.push(e);
		store(rtVar("sp"), 0, op2(Add, I64, fp, i64(frameWords * 8)), Opt.MOther);
		var c0 = calls;
		var r = call(rtHelper("jit2_exit"), [fp, i32(Exit.all.length - 1)], [I64, I32], I64);
		// (an inlined body's exit that leaves the caller too (A5) is no call on
		// the way to the caller's code after the call: counted only where the
		// body's exits rejoin it after all, inlineBody)
		if (inl != null && graph && exitsOut && exitsQuiet && !c0) {
			calls = false;
			exitCalled = true;
		}
		if (inl != null) inlineReturn(K.WORD, r, true) else ret(r);
		exitIns += mf.vals.length - ins0;
	}

	// a boxed word as kind k (one the word is known to have)
	function unbox(k:Int, w:Int):Int {
		return switch k {
			case K.INT | K.IDX: op1(Trunc, I32, w);
			case K.NUM: op1(BitsToF, F64, op2(Sub, I64, w, i64(DBL_OFF)));
			case K.BOOL: cmp(CEq, w, i64(TRUE));
			case _: w;
		}
	}

	// two ways on, each from a copy of the state: f(true) on c != 0, f(false) else;
	// each ends with a goto (or a return)
	function split(c:Int, f:Bool->Void, coldT = false, coldF = false) {
		var st = save(), pc0 = pcold;
		var t = block(cur.cold || coldT), e = block(cur.cold || coldF);
		br(c, t, e);
		cur = t;
		pcold = pc0 || coldT;
		f(true);
		restore(st);
		cur = e;
		pcold = pc0 || coldF;
		f(false);
		pcold = pc0;
	}

	// whether the call_method at p is s.charCodeAt(x) by its bytecode: the
	// method read by name just before an argument pushed by one op (where
	// the inline built-in is worth its guard: other one-argument calls would
	// pay its versions for nothing)
	function charCodeAtAt(p:Int):Bool {
		var q = 0, prev = -1, prev2 = -1;
		while (q < p) {
			prev2 = prev;
			prev = q;
			q += 1 + B.SIZE[code[q]];
		}
		if (q != p || prev2 < 0) return false;
		var arg = code[prev];
		if (arg != B.get_loc && arg != B.get_loc_check && arg != B.push_num && arg != B.push_const) return false;
		var g = code[prev2];
		return (g == B.get_field2 || g == B.get_field) && key(code[prev2 + 1]) == "charCodeAt";
	}

	// ---- built-ins (--builtins). A call whose site last called a native in
	// this table: its code inline, for the arguments' kinds it has an emitter
	// for, behind a test that the callee is that native (its W_FN); else the
	// call. The emitter's result true: ints or numbers as it pushed them; an
	// emitter may also give up (false), where the call is made.
	public static var builtins = false;
	public static var builtinsInlined = 0;

	function builtinCall(op:Int, a:Int, site:Int, next:Int):Bool {
		var w = Mem.getI64(rootAddr(site), 0);
		if (Mem.ult(w, INT_TAG)) return false;
		var name = Lib.nativeOf((w & 0xFFFFFFFF).toInt());
		if (name == null) return false;
		var ar = [for (i in 0...a) top(a - 1 - i)];
		var emit:Null<Array<Int>->Void> = null;
		inline function num(s:Int):Int return toF(kind[s], val[s]);
		inline function allNum():Bool {
			var ok = true;
			for (s in ar) if (!isNumK(kind[s])) ok = false;
			return ok;
		}
		inline function allInt():Bool {
			var ok = true;
			for (s in ar) if (kind[s] != K.INT) ok = false;
			return ok;
		}
		switch name {
			case "jit2_math_sqrt" if (a == 1):
				for (s in ar) if (kind[s] == K.WORD && refine(s)) return true;
				if (allNum()) emit = _ -> push(K.NUM, op1(FSqrt, F64, num(ar[0])));
			case "jit2_math_abs" if (a == 1):
				for (s in ar) if (kind[s] == K.WORD && refine(s)) return true;
				if (kind[ar[0]] == K.NUM) emit = _ -> push(K.NUM, op1(FAbs, F64, val[ar[0]]));
				else if (kind[ar[0]] == K.INT) emit = _ -> {
					// (|INT_MIN| is no int: a number)
					var x = val[ar[0]];
					push(K.NUM, op1(FAbs, F64, op1(I2F, F64, x)));
				};
			case "jit2_math_floor" | "jit2_math_ceil" | "jit2_math_trunc" if (a == 1):
				for (s in ar) if (kind[s] == K.WORD && refine(s)) return true;
				if (kind[ar[0]] == K.INT) emit = _ -> push(K.INT, val[ar[0]]);
				else if (kind[ar[0]] == K.NUM) {
					// (an int where the result is one, else the call)
					var x = val[ar[0]];
					var t = op1(F2I, I64, x), back = op1(I2F, F64, t);
					var r = switch name {
						case "jit2_math_floor": op2(Sub, I64, t, op1(ZExt, I64, cmp(FGt, back, x)));
						case "jit2_math_ceil": op2(Add, I64, t, op1(ZExt, I64, cmp(FLt, back, x)));
						case _: t;
					}
					var r32 = op1(Trunc, I32, r);
					// (fits an int, and not a -0 result: -0, or ceil's (-1, 0), or trunc's)
					var fits = cmp(CEq, op1(SExt, I64, r32), r);
					var negZero = name == "jit2_math_floor" ? cmp(CEq, op1(FToBits, I64, x), i64((1 : I64) << 63))
						: op2(And, I32, cmp(CEq, r32, i32(0)), cmp(CNe, op2(Shr, I64, op1(FToBits, I64, x), i64(63)), i64(0)));
					return builtinGuarded(op, a, site, next, w, op2(And, I32, fits, op2(Xor, I32, negZero, i32(1))), _ -> push(K.INT, r32));
				}
			case "jit2_math_min" | "jit2_math_max" if (a == 2):
				for (s in ar) if (kind[s] == K.WORD && refine(s)) return true;
				if (allInt()) emit = _ -> {
					var x = val[ar[0]], y = val[ar[1]];
					push(K.INT, select(I32, cmp(name == "jit2_math_min" ? CLt : CGt, x, y), x, y));
				};
			case "jit2_array_push" if (a == 1 && op == B.call_method):
				// (an array with room: its element after the last, its length one more)
				var rv = word(top(a + 1)), xv = word(ar[0]), numeric = isNumK(kind[ar[0]]) || kind[ar[0]] == K.BOOL;
				return builtinGuarded(op, a, site, next, w, -1, fail -> {
					shapeTest(rv, Obj.arrayRoot.word(), fail);
					var len = load(rv, Obj.W_LEN * 8, Opt.MField, I32, 4), elems = load(rv, Obj.W_ELEMS * 8, Opt.MField);
					var room = block();
					br(cmp(CULt, len, load(elems, -4, Opt.MHdr, I32, 4)), room, fail);
					cur = room;
					var n1 = op2(Add, I32, len, i32(1));
					store(rv, Obj.W_LEN * 8, n1, Opt.MField, 4);
					storeRaw(op2(Add, I64, elems, op2(Shl, I64, op1(ZExt, I64, len), i64(3))), 0, xv, numeric);
					push(K.INT, n1);
				});
			case "jit2_array_pop" if (a == 0 && op == B.call_method):
				// (a non-empty array: its last element, a hole as undefined, its length one less)
				var rv = word(top(a + 1));
				return builtinGuarded(op, a, site, next, w, -1, fail -> {
					shapeTest(rv, Obj.arrayRoot.word(), fail);
					var len = load(rv, Obj.W_LEN * 8, Opt.MField, I32, 4), elems = load(rv, Obj.W_ELEMS * 8, Opt.MField);
					var some = block();
					br(cmp(CNe, len, i32(0)), some, fail);
					cur = some;
					var n1 = op2(Sub, I32, len, i32(1));
					var at = op2(Add, I64, elems, op2(Shl, I64, op1(ZExt, I64, n1), i64(3)));
					var v = load(at, 0, Opt.MElem);
					store(at, 0, i64(HOLE), Opt.MElem);
					store(rv, Obj.W_LEN * 8, n1, Opt.MField, 4);
					push(K.WORD, select(I64, cmp(CEq, v, i64(HOLE)), i64(UNDEF), v));
				});
			case _:
		}
		if (emit == null) return false;
		return builtinGuarded(op, a, site, next, w, -1, _ -> emit(ar));
	}

	// (the built-in's code where the callee is the native w and cond (-1: none)
	// holds, else the call: an exit where it was never needed)
	function builtinGuarded(op:Int, a:Int, site:Int, next:Int, w:I64, cond:Int, body:MBlock->Void):Bool {
		var fnSlot = top(a), f = word(fnSlot);
		var st = save();
		var known = fnFacts.get(f) == w;
		var ok = block(), generic = block(true);
		var mc = missCell(1020);
		if (known) {
			if (cond >= 0) br(cond, ok, generic) else jmp(ok);
		} else {
			var g1 = block(), g2 = block(), g3 = block();
			br(cmp(CULt, op2(Sub, I64, f, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), g1, generic);
			cur = g1;
			br(cmp(CEq, load(f, 3, Opt.MField, I32, 1), i32(Obj.FUNCTION)), g2, generic);
			cur = g2;
			if (cond >= 0) {
				br(cmp(CEq, load(f, Obj.W_FN * 8, Opt.MField), i64(w)), g3, generic);
				cur = g3;
				br(cond, ok, generic);
			} else br(cmp(CEq, load(f, Obj.W_FN * 8, Opt.MField), i64(w)), ok, generic);
		}
		cur = ok;
		builtinsInlined++;
		sp = fnSlot - nloc;
		if (op == B.call_method) sp--;
		body(generic);
		goto(next);
		restore(st);
		cur = generic;
		if (mc >= 0) {
			exitTo(pc, wanted(pc), false, 0, mc);
			return true;
		}
		var thisV = op == B.call ? i64(UNDEF) : word(top(a + 1));
		callJs(a, fnSlot, thisV, -1, site);
		if (op == B.call_method) {
			var t = top();
			sp--;
			set(top(), kind[t], val[t]);
		}
		armGoto(next);
		return true;
	}

	// ---- inlining. A call whose site last saw a small function's code: that
	// code compiled here, behind a test that the callee has it (its Fn index,
	// so closures of one function share it); the call as before where not,
	// its continuation compiled when first run.
	static var denied = [for (o in [B.fclosure, B.special_object, B.rest, B.check_ctor_return, B.init_ctor,
		B.return_async, B.catch_, B.gosub, B.ret, B.nip_catch, B.initial_yield, B.yield_, B.yield_star, B.async_yield_star,
		B.await_, B.eval, B.apply_eval, B.define_class, B.define_class_computed, B.define_method, B.define_method_computed,
		B.global_decl, B.define_func, B.define_var, B.get_super, B.get_super_value, B.put_super_value, B.for_in_start,
		B.for_of_start, B.for_await_of_start, B.close_loc]) o => true];

	// (ctor: inlined at a new, new.target the function: a class constructor's
	// check_ctor then passes, as in a call by new)
	static function inlinable(cf:Fn, j:Jit, ctor = false):Bool {
		if (cf.entry.isNull() || cf.code.code.length > 48 || j.frameWords > 48 || j.argsSlot >= 0 || j.ntSlot >= 0 && !ctor) return false;
		var c = cf.code.code, p = 0;
		while (p < c.length) {
			if (denied.exists(c[p])) return false;
			if (c[p] == B.check_ctor && !(ctor && classCtors)) return false;
			p += 1 + B.SIZE[c[p]];
		}
		return true;
	}

	function inlineCall(op:Int, a:Int, site:Int, next:Int):Bool {
		var w = Mem.getI64(rootAddr(site), 0);
		if (Mem.ult(w, INT_TAG)) return false;
		var fi = (w & 0xFFFFFFFF).toInt();
		if (fi < 0 || fi >= Fn.all.length || fi == fn.id) return false;
		var cf = Fn.all[fi], j = new Jit(cf);
		if (!inlinable(cf, j)) return false;
		inlined++;
		var fnSlot = top(a), f = word(fnSlot);
		var thisV = op == B.call ? i64(UNDEF) : word(top(a + 1));
		var st = save();
		// (the callee known: a method read where the epoch held)
		var known = fnFacts.get(f) == w;
		var body = block(), generic = known ? null : block(true);
		if (known) {
			jmp(body);
			specCalls++;
		} else {
			var g1 = block(), g2 = block();
			br(cmp(CULt, op2(Sub, I64, f, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), g1, generic);
			cur = g1;
			br(cmp(CEq, load(f, 3, Opt.MField, I32, 1), i32(Obj.FUNCTION)), g2, generic);
			cur = g2;
			br(cmp(CEq, load(f, Obj.W_FN * 8, Opt.MField), i64(w)), body, generic);
		}
		cur = body;
		fnFacts.set(f, w);
		var args = [for (i in 0...a) {k: kind[top(a - 1 - i)], v: val[top(a - 1 - i)]}];
		var consumed = nloc + sp - fnSlot;
		spill(consumed);
		// (the callee's frame where a call's would be: its homes, and the callee
		// and this, which its code and its exits' regions read there)
		var out = op2(Add, I64, fp, i64(frameWords * 8));
		store(out, 0, f, Opt.MFrame);
		store(out, 8, thisV, Opt.MFrame);
		j.inl = this;
		j.thisVal = thisV;
		j.thisFact = facts.get(thisV);
		j.epochIn = facts.get(EPOCH);
		var r = j.inlineBody(mf, cur, out, args, splitJoins);
		// (the caller's facts kept where the body neither called anything nor
		// changed a shape; its slots read back only where it called, which collects)
		afterInline(j);
		stackExtra = Std.int(Math.max(stackExtra, j.frameWords + j.stackExtra));
		if (r.exc != null) {
			cur = r.exc;
			raise();
		}
		var after = save();
		for (o in r.outs) {
			restore(after);
			cur = o.b;
			sp -= consumed;
			reload(0);
			push(K.WORD, o.v);
			if (op == B.call_method) {
				var t = top();
				sp--;
				set(top(), kind[t], val[t]);
			}
			exitTo(next, wanted(next), false, 5);
		}
		for (g in r.joins) {
			restore(after);
			cur = g.join;
			sp -= consumed;
			if (j.calls || !keepFacts) reload(0);
			push(g.k, g.v);
			if (op == B.call_method) {
				var t = top();
				sp--;
				set(top(), kind[t], val[t]);
			}
			goto(next);
		}
		restore(st);
		if (known) return true;
		cur = generic;
		callJs(a, fnSlot, thisV, -1, site);
		if (op == B.call_method) {
			var t = top();
			sp--;
			set(top(), kind[t], val[t]);
		}
		armGoto(next);
		return true;
	}

	// (the callee's side: its code from `from` on, the arguments' kinds and
	// values its parameters'; its result's join, kind and value, and the block
	// of its throws, if any)
	function inlineBody(m:MFunc, from:MBlock, fpV:Int, args:Array<{k:Int, v:Int}>, split = false):{join:MBlock, k:Int, v:Int, exc:MBlock,
		joins:Array<{join:MBlock, k:Int, v:Int}>, outs:Array<{b:MBlock, v:Int}>} {
		mf = m;
		cur = from;
		fp = fpV;
		argc = i32(args.length);
		prepare();
		for (s in 0...nloc)
			if (s < fn.code.argCount && s < args.length) set(s, args[s].k, args[s].v);
			else set(s, K.WORD, i64(UNDEF));
		if (ntSlot >= 0) set(ntSlot, K.WORD, ntVal >= 0 ? ntVal : i64(UNDEF));
		forced = true;
		goto(0);
		// (its entry version, if no loop comes back to it: this the caller's value)
		if (thisVal >= 0 && !headers[0]) entryVer = vers.get(0)[0];
		drain();
		var exc = excs.length > 0 || Lambda.exists(rets, r -> r.hole) ? block(true) : null;
		for (b in excs) {
			cur = b;
			jmp(exc);
		}
		// (--graph: the body's exits, its baseline's result, not joined: the
		// caller leaves for its own baseline after the call, so that its code
		// after the call, a loop's next round, is reached only past no call)
		var outs = [];
		if (exitCalled && !(graph && exitsOut && Lambda.exists(rets, r -> !r.hole))) calls = true;
		if (graph && exitsOut && Lambda.exists(rets, r -> !r.hole)) {
			for (r in rets) if (r.hole) {
				cur = r.b;
				var ok = block();
				br(cmp(CEq, r.v, i64(HOLE)), exc, ok);
				outs.push({b: ok, v: r.v});
			}
			rets = [for (r in rets) if (!r.hole) r];
		}
		var k = rets.length > 0 ? rets[0].k : K.WORD;
		for (r in rets) if (r.k != k || r.hole) k = K.WORD;
		// (a join for each kind returned, the caller's code after it a version
		// for each: a result unboxed where the body knew its kind)
		if (split && k == K.WORD && rets.length > 1) {
			var joins:Array<{join:MBlock, k:Int, vals:Array<Int>}> = [];
			for (r in rets) {
				cur = r.b;
				if (r.hole) {
					var ok = block();
					br(cmp(CEq, r.v, i64(HOLE)), exc, ok);
					cur = ok;
				}
				var g = null;
				for (x in joins) if (x.k == r.k) g = x;
				if (g == null) {
					g = {join: block(), k: r.k, vals: []};
					joins.push(g);
				}
				g.vals.push(r.v);
				jmp(g.join);
			}
			return {join: null, k: K.WORD, v: -1, exc: exc, outs: outs, joins: [for (g in joins) {
				cur = g.join;
				{join: g.join, k: g.k, v: phi(g.k == K.INT || g.k == K.BOOL ? I32 : g.k == K.NUM ? F64 : I64, g.vals)};
			}]};
		}
		var join = block(), vals = [];
		for (r in rets) {
			cur = r.b;
			var v = k == K.WORD ? box(r.k, r.v) : r.v;
			if (r.hole) {
				var ok = block();
				br(cmp(CEq, v, i64(HOLE)), exc, ok);
				cur = ok;
			}
			vals.push(v);
			jmp(join);
		}
		cur = join;
		var v = rets.length == 0 ? i64(UNDEF) : phi(k == K.INT || k == K.BOOL ? I32 : k == K.NUM ? F64 : I64, vals);
		return {join: join, k: k, v: v, exc: exc, outs: outs, joins: [{join: join, k: k, v: v}]};
	}

	function inlineReturn(k:Int, v:Int, hole:Bool) {
		var b = block();
		jmp(b);
		rets.push({b: b, k: k, v: v, hole: hole});
	}

	// ---- build
	function prepare() {
		budget = (cheap ? baseBudget : verBudget) * code.length + 16;
		if (cheap) vcap = baseVerCap;
		liveness();
		headers = [for (_ in 0...code.length + 1) false];
		var p = 0;
		while (p < code.length) {
			for (t in succs(p)) if (t <= p) headers[t] = true;
			p += 1 + B.SIZE[code[p]];
		}
		// (a learning region: the innermost loop around the exit, not yet learned)
		if (learnRegions && lz && region && osr != null && osr.learned == 1) {
			// (the loop from its header, generic, iterations counted)
			learn = true;
			learnLoop = true;
			learnHead = osr.pc;
			learnEnd = osr.pc;
			var q = 0;
			while (q < code.length) {
				for (t in succs(q)) if (t == learnHead && q > learnEnd) learnEnd = q;
				q += 1 + B.SIZE[code[q]];
			}
		} else if (learnRegions && lz && region && osr != null && !osr.generic && (osr.learned == 0 || osr.learned == 3) && !fn.top) {
			var q = 0;
			while (q < code.length) {
				for (t in succs(q)) if (t <= osr.pc && q >= osr.pc && t > learnHead) {
					learnHead = t;
					learnEnd = q;
				}
				q += 1 + B.SIZE[code[q]];
			}
			if (learnHead >= 0) {
				// (the loop's end: its last back edge to the header)
				q = 0;
				while (q < code.length) {
					for (t in succs(q)) if (t == learnHead && q > learnEnd) learnEnd = q;
					q += 1 + B.SIZE[code[q]];
				}
			}
			if (learnHead >= 0 && !fn.learned.exists(learnHead)) {
				learn = true;
				fn.learned.set(learnHead, true);
				learning++;
			}
		}
		if (arrayVers == 3) arrayLoops();
		var n = nloc + fn.code.maxStack;
		kind = [for (_ in 0...n) K.DEAD];
		val = [for (_ in 0...n) -1];
		homed = [for (_ in 0...n) false];
		idx = [for (_ in 0...n) false];
	}

	// (the locals each loop reads as arrays: length, elements by local)
	function arrayLoops() {
		arrLoops = [];
		var ends = new Map<Int, Int>(), p = 0;
		while (p < code.length) {
			for (t in succs(p)) if (t <= p && (!ends.exists(t) || ends.get(t) < p)) ends.set(t, p);
			p += 1 + B.SIZE[code[p]];
		}
		var targets = new Map<Int, Bool>();
		p = 0;
		while (p < code.length) {
			for (t in succs(p)) if (t != p + 1 + B.SIZE[code[p]]) targets.set(t, true);
			p += 1 + B.SIZE[code[p]];
		}
		for (h => e in ends) {
			// (a length alone, in a loop with no element access, is likely a string's)
			var locs = [], lens = [], strCalls = [], elems = false, proto = false, q = h;
			var sites = new Map<Int, Array<Int>>();
			inline function site(l:Int, at:Int) {
				if (!sites.exists(l)) sites.set(l, []);
				sites.get(l).push(at);
			}
			while (q <= e) {
				var op = code[q], nx = q + 1 + B.SIZE[op];
				switch op {
					case B.get_loc_array_el | B.put_array_el_loc_num:
						elems = true;
						if (locs.indexOf(code[q + 1]) < 0) locs.push(code[q + 1]);
						site(code[q + 1], q);
					case B.get_array_el | B.get_array_el2 | B.get_array_el3 | B.put_array_el:
						elems = true;
					case B.get_loc_length:
						lens.push(code[q + 1]);
					case B.get_field2:
						proto = true;
					case B.get_loc | B.get_loc_check if (nx < code.length && code[nx] == B.get_length):
						lens.push(code[q + 1]);
					case B.get_loc | B.get_loc_check if (nx < code.length && (code[nx] == B.get_field2 || code[nx] == B.get_field)
						&& (key(code[nx + 1]) == "charCodeAt" || key(code[nx + 1]) == "charAt")):
						strCalls.push(code[q + 1]);
					case _:
				}
				q = nx;
			}
			if (elems) for (l in lens) if (locs.indexOf(l) < 0) locs.push(l);
			// (and a local an element op's array operand was pushed by: the stack
			// followed by the ops' effects, unknown again at a jump's target)
			var prod = [for (_ in 0...fn.code.maxStack + 4) -1], d = 0;
			q = stackScan ? h : e + 1;
			while (q <= e) {
				var op = code[q], nx = q + 1 + B.SIZE[op];
				if (q != h && targets.exists(q)) for (k in 0...prod.length) prod[k] = -1;
				var arr = switch op {
					case B.get_array_el | B.get_array_el2: d - 2;
					case B.put_array_el: d - 3;
					case _: -1;
				};
				if (arr >= 0 && arr < prod.length && prod[arr] >= 0 && locs.indexOf(prod[arr]) < 0) locs.push(prod[arr]);
				if (arr >= 0 && arr < prod.length && prod[arr] >= 0) site(prod[arr], q);
				var nd = d + B.STACK[op];
				if (nd < 0 || nd >= prod.length) break;
				switch op {
					case B.get_loc | B.get_loc_check:
						prod[d] = code[q + 1];
					case B.swap | B.swap2 | B.rot3l | B.rot3r | B.rot4l | B.rot5l | B.perm3 | B.perm4 | B.perm5 | B.insert2 | B.insert3 | B.insert4 | B.nip | B.nip1:
						for (k in (d > 5 ? d - 5 : 0)...prod.length) prod[k] = -1;
					case _:
						for (k in (nd > d ? d : nd > 0 ? nd - 1 : 0)...prod.length) prod[k] = -1;
				}
				d = nd;
				q = nx;
			}
			// (strings: a length without element access, a string method's call)
			var strs = [];
			if (stringProofs) {
				if (!elems) for (l in lens) if (strs.indexOf(l) < 0) strs.push(l);
				for (l in strCalls) if (strs.indexOf(l) < 0 && locs.indexOf(l) < 0) strs.push(l);
			}
			// (the array locals the loop does not assign: once its entry has
			// proved them arrays, arrays everywhere in it, whatever its versions)
			var inv = locs.copy();
			q = h;
			while (q <= e) {
				var op = code[q];
				switch op {
					case B.put_loc | B.set_loc | B.put_loc_check | B.put_loc_check_init | B.set_loc_uninitialized | B.inc_loc | B.dec_loc
						| B.add_loc_loc | B.close_loc:
						inv.remove(code[q + 1]);
					case _:
				}
				q += 1 + B.SIZE[op];
			}
			if (locs.length > 0 || strs.length > 0 || proto) arrLoops.push({head: h, end: e, locs: locs, strs: strs, proto: proto, inv: inv, sites: sites});
		}
	}

	function arrayLoopAt(at:Int, l:Int):Bool {
		for (a in arrLoops) if (at >= a.head && at <= a.end && a.locs.indexOf(l) >= 0) return true;
		return false;
	}

	function drain() {
		while (work.length > 0) {
			// (hot versions first: they claim the loop headers' specializations)
			var k = 0;
			if (policy != 0) while (k < work.length && work[k].block.cold) k++;
			if (k == work.length) k = 0;
			// (--single-version: in pc order, so that what jumps forward to a
			// version arrives before it is compiled)
			if (single()) for (i in 0...work.length) if (work[i].pc < work[k].pc) k = i;
			var v = work.splice(k, 1)[0];
			enter(v);
		}
	}

	function build():MFunc {
		prepare();
		mf = new MFunc("js_" + fn.id + "_" + fn.code.name);
		mf.params = Vector.fromArrayCopy([MTy.I64, MTy.I32]);
		mf.ret = I64;
		mf.entry = cur = block();
		var p0 = ins(Param, I64);
		p0.imm = 0;
		fp = p0.id;
		var p1 = ins(Param, I32);
		p1.imm = 1;
		argc = p1.id;
		// (frames past the limit: RangeError; rt_sp_hw raised to the frame's extent)
		var lim = i64((frameWords + 64) * 8);
		entryCheck(op2(Add, I64, fp, lim));
		// (code a newer compilation replaced, reached through a function object
		// that still holds it: on to the newer. Not on a resume entry: a
		// resume is of this code's own exit state, which the newer may lack)
		var genCheck = () -> if (lazyVers && !region) {
			if (fn.genRoot < 0) fn.genRoot = root(W.of(HOLE));
			var stale = block(true), fresh = block();
			br(cmp(CNe, load(rtRoot(fn.genRoot), 0, Opt.MCallOnly), i64(fn.gen)), stale, fresh);
			cur = stale;
			ret(helper("jit2_redirect", [fp, argc], [I64, I32], I64, false));
			cur = fresh;
		};
		// (argc -2 - i: resumed at the i-th loop header, the frame holding the
		// words of its generic version; before the generation check, which is
		// the normal entry's. Filled once the code is compiled)
		var resumeDisp:MBlock = null;
		if (baseline && baseGeneric && baseResume && osr == null && !fn.top) {
			var normal = block();
			resumeDisp = block(true);
			br(cmp(CLt, argc, i32(0)), resumeDisp, normal);
			cur = normal;
		}
		if (osr == null) genCheck();
		if (baseline && !fn.top) countHot(1, no -> {
			helper("jit2_hot", [i32(fn.id), i32(0)], [I32, I32], I64, false);
			jmp(no);
		});
		if (osr != null && region && regionLoop && !learn) regionBounds();
		if (osr != null) {
			// (argc -1: the exit's state, boxed in the slots' homes)
			var resume = block(), normal = block();
			if (region) jmp(resume) else br(cmp(CLt, argc, i32(0)), resume, normal);
			cur = resume;
			var ks = osr.kinds;
			for (s in 0...ks.length) {
				var k = ks[s];
				if (k == K.DEAD) continue;
				var w = load(fp, (2 + s) * 8, Opt.MFrame);
				set(s, k == K.IDX ? K.INT : k, unbox(k, w));
				idx[s] = k == K.IDX;
				homed[s] = k == K.WORD || k == K.REF;
			}
			sp = ks.length - nloc;
			forced = true;
			goto(osr.pc, !single());
			learnArmed = true;
			bridgeArmed = bridge;
			sp = 0;
			for (s in 0...kind.length) kind[s] = K.DEAD;
			// (nothing the resume path learned holds on the normal one)
			clearFacts("L2491");
			fnFacts.clear();
			cur = normal;
			genCheck();
		}
		// (a region is entered only at its exit's state: the function's start
		// unreachable, not compiled)
		if (osr != null && region && skipNormal) ret(i64(UNDEF)) else {
			var args = argsSlot < 0 ? -1 : helper("jit2_args", [fp, argc], [I64, I32], I64, true);
			var undef = i64(UNDEF);
			// (every parameter passed: plain loads; fewer, cold)
			var params:Array<Int> = null;
			if (fn.code.argCount > 0) {
				var full = block(), part = block(true), join = block();
				br(cmp(CGe, argc, i32(fn.code.argCount)), full, part);
				cur = full;
				var l1 = [for (s in 0...fn.code.argCount) load(fp, (2 + s) * 8, Opt.MFrame)];
				jmp(join);
				cur = part;
				var l2 = [for (s in 0...fn.code.argCount) select(I64, cmp(CGt, argc, i32(s)), load(fp, (2 + s) * 8, Opt.MFrame), undef)];
				jmp(join);
				cur = join;
				params = [for (s in 0...fn.code.argCount) phi(I64, [l1[s], l2[s]])];
			}
			for (s in 0...nloc) {
				if (s < fn.code.argCount)
					set(s, K.WORD, params[s]);
				else set(s, K.WORD, undef);
				// (a parameter's home holds it only where it was passed: not so
				// where homes are what versions read)
				homed[s] = s < fn.code.argCount && !(baseline && baseGeneric && frameHome);
			}
			if (argsSlot >= 0) {
				check(args);
				set(argsSlot, K.REF, args);
			}
			if (ntSlot >= 0)
				set(ntSlot, K.WORD, load(op2(Add, I64, fp, op2(Shl, I64, op1(ZExt, I64, argc), i64(3))), 16, Opt.MFrame));
			forced = true;
			goto(0);
		}
		drain();
		if (resumeDisp != null) {
			fn.resumeOrder = [];
			cur = resumeDisp;
			var hs = [for (at in vers.keys()) if (headers[at]) at];
			hs.sort((a, b) -> a - b);
			fn.resumeKindsList = [];
			// (an entry per version: a header's versions differ in their try
			// marks and finally return addresses, which an exit must match)
			for (at in hs) for (v in vers.get(at).copy()) {
				var here = block(true), next = block(true);
				br(cmp(CEq, argc, i32(-2 - fn.resumeOrder.length)), here, next);
				fn.resumeOrder.push(at);
				fn.resumeKindsList.push(v.kinds);
				cur = here;
				for (s in 0...v.kinds.length) {
					var k = v.kinds[s];
					if (k == K.DEAD) continue;
					set(s, k, unbox(k, load(fp, (2 + s) * 8, Opt.MFrame)));
					idx[s] = false;
					homed[s] = k == K.WORD || k == K.REF;
				}
				sp = v.kinds.length - nloc;
				goto(at);
				sp = 0;
				for (s in 0...kind.length) kind[s] = K.DEAD;
				cur = next;
			}
			ret(i64(UNDEF));
			drain();
		}
		// (the margin: also what calls and inlined bodies write past the frame)
		mf.vals[lim].imm = (frameWords + 64 + stackExtra) * 8;
		for (b in mf.blocks) if (b.ins.length > 0 && b.ins[0].op == Phi && b.ins[0].args.length != b.preds.length) throw "phi arity";
		totalVers += nvers;
		if (traceVers) {
			var pcs = [for (k in vers.keys()) k];
			pcs.sort((a, b) -> a - b);
			var e = Sys.stderr();
			e.writeString('versions of ${fn.code.name}: $nvers (budget $budget)\n');
			for (at in pcs) for (v in vers.get(at))
				e.writeString('  ${at}: ${B.NAMES[code[at]]} ${[for (k in v.kinds) "-ifbwrx".charAt(k)].join("")}${v.block.cold ? " cold" : ""}\n');
		}
		return mf;
	}

	function enter(v:Ver) {
		cur = v.block;
		clearFacts("L2580");
		fnFacts.clear();
		if (v.shapes != null) {
			var n = v.kinds.length;
			for (s in 0...n) {
				if (v.shapes[s] != 0) facts.set(v.phis[s], v.shapes[s]);
				if (v.shapes[n + s] != 0) fnFacts.set(v.phis[s], v.shapes[n + s]);
			}
			if (v.shapes[2 * n] != 0) facts.set(EPOCH, v.shapes[2 * n]);
		}
		// (--loop-facts: in a loop whose entry proves its array locals, those
		// it does not assign are arrays in each of its versions: an array of
		// arrayRoot stays one, whatever a call does (--dbl-arrays: only a new
		// array becomes double). Not a loop an exit's state resumes inside,
		// past its header: that path never ran its entry's proof (an object not
		// an array was read as one there). Not a local the entry did not prove)
		if (loopFacts && arrayVers == 3 && lz && inl == null && !learn && !fn.top)
			for (a in arrLoops) if (v.pc >= a.head && v.pc <= a.end && !fn.noProof.exists(a.head)
				&& !(osr != null && osr.pc > a.head && osr.pc <= a.end))
				for (l in a.inv) if (l < v.kinds.length && live[a.head][l] && (v.kinds[l] == K.WORD || v.kinds[l] == K.REF) && v.phis[l] >= 0
					&& !unproved(a, l))
					facts.set(v.phis[l], Obj.arrayRoot.word());
		// (an inlined body's entry: this is the caller's receiver, with what is known
		// of it, until a call; else this from the frame, where collections update it)
		thisLive = v == entryVer;
		if (thisLive && thisFact != null) facts.set(thisVal, thisFact);
		if (thisLive && epochIn != null) facts.set(EPOCH, epochIn);
		// (cold for the versions' policy: not past a loop header, which a loop
		// entered once through a cold edge then reaches hot)
		pcold = v.block.cold && !headers[v.pc];
		sp = v.kinds.length - nloc;
		for (s in 0...kind.length) {
			kind[s] = s < v.kinds.length ? v.kinds[s] : K.DEAD;
			idx[s] = kind[s] == K.IDX;
			if (idx[s]) kind[s] = K.INT;
			val[s] = s < v.kinds.length ? v.phis[s] : -1;
			homed[s] = false;
			if (v.home && (kind[s] == K.WORD || kind[s] == K.REF)) {
				val[s] = load(fp, (2 + s) * 8, Opt.MFrame);
				homed[s] = true;
			}
		}
		if (v.alias != null) for (s in 0...v.alias.length) if (v.alias[s] >= 0) val[s] = v.phis[v.alias[s]];
		pc = v.pc;
		v.started = true;
		if (v.fwd != null) {
			var t = v.fwd;
			while (t.fwd != null) t = t.fwd;
			jumpTo(t);
			return;
		}
		armJoin = v.exact && single() && svArms;
		fresh = true;
		while (step()) {}
	}

	// ---- liveness of the locals, by pc
	function liveness() {
		var n = code.length;
		live = [for (_ in 0...n + 1) new Vector<Bool>(nloc)];
		// (with a try every local stays live: a throw reaches the handler from anywhere in it)
		var p = 0, hasTry = false;
		while (p < n) {
			if (code[p] == B.catch_) hasTry = true;
			p += 1 + B.SIZE[code[p]];
		}
		for (v in live) for (i in 0...nloc) v[i] = hasTry;
		if (hasTry) return;
		var pcs = [], p = 0;
		while (p < n) {
			pcs.push(p);
			p += 1 + B.SIZE[code[p]];
		}
		var changed = true;
		while (changed) {
			changed = false;
			var k = pcs.length;
			while (k-- > 0) {
				var at = pcs[k], op = code[at], out = new Vector<Bool>(nloc);
				for (i in 0...nloc) out[i] = false;
				for (s in succs(at)) for (i in 0...nloc) if (live[s][i]) out[i] = true;
				if (argsSlot >= 0) out[argsSlot] = true;
				if (ntSlot >= 0) out[ntSlot] = true;
				var a = code[at + 1], b = code[at + 2];
				switch op {
					case B.put_loc | B.set_loc | B.put_loc_check_init | B.set_loc_uninitialized | B.new_cell_uninit:
						out[a] = false;
					case B.get_loc | B.get_loc_check | B.put_loc_check | B.inc_loc | B.dec_loc | B.cmp_loc_num_jump
						| B.get_loc_sub_num | B.get_loc_add_num | B.get_loc_field | B.get_loc_length | B.new_cell | B.close_loc
						| B.get_cell | B.get_cell_check | B.put_cell | B.set_cell | B.put_cell_check:
						out[a] = true;
					case B.add_loc_loc | B.cmp_loc_loc_jump | B.get_loc_array_el | B.put_array_el_loc_num:
						out[a] = true;
						out[b] = true;
					// (a closure made here reads the cells of the locals it captures: envFor)
					case B.fclosure:
						captures(fn.code.consts[a], out);
					case B.define_class if (at >= 2 && code[at - 2] == B.push_const && Std.isOfType(fn.code.consts[code[at - 1]], Code)):
						captures(fn.code.consts[code[at - 1]], out);
					case _:
				}
				for (i in 0...nloc) if (out[i] != live[at][i]) {
					live[at][i] = out[i];
					changed = true;
				}
			}
		}
	}

	function captures(c:Code, out:Vector<Bool>) {
		if (c.closureVars != null) for (cv in c.closureVars) if (cv.isLocal) out[cv.isArg ? cv.varIdx : fn.code.argCount + cv.varIdx] = true;
	}

	function succs(at:Int):Array<Int> {
		var op = code[at], next = at + 1 + B.SIZE[op];
		return switch op {
			case B.goto_ | B.gosub: [code[at + 1]];
			case B.ret: [];
			case B.if_false | B.if_true: [next, code[at + 1]];
			case B.cmp_jump: [next, code[at + 3]];
			case B.cmp_loc_num_jump | B.cmp_loc_loc_jump: [next, code[at + 5]];
			case B.return_ | B.return_undef | B.throw_ | B.throw_error: [];
			case _: [next];
		}
	}

	// The collector's invariant (hxmc Gc.hx): each collection zeroes the shadow
	// stack's words in [rt_sp, rt_sp_hw), and a word above rt_sp holds 0 or a
	// reference stored since the last collection. hxmc's pushes keep it by
	// raising rt_sp_hw before they write (MirWriter.raiseHw); so must
	// compiled code, which writes its frame without a push: at every entry
	// (the normal one, OSR's and resume entries alike: they pass here) it
	// raises rt_sp_hw to its frame's whole extent, the stack-limit check's
	// (frameWords + the margin + stackExtra: its homes, the frames its calls
	// and inlined bodies write past it), before anything writes there. Every
	// later store of rt_sp (helper, exit, IC probe: fp + frameWords; callJs:
	// fp + frameWords + 3 + argc <= stackExtra's) is below that, so needs no
	// raise. Without it, words of frames popped since a collection kept
	// references the next collection moved, and a later frame there that
	// reached a helper before writing them had them scanned as roots
	// (EXPERIMENTS E32-A9). On a cold path: raised only after a collection.
	//
	// One test on the hot path: rt_sp_hw never exceeds the stack limit (it is
	// raised here only past the limit's test, and hxmc's own frames stay
	// within the shadow stack), so a frame within rt_sp_hw is within the
	// limit as well; past it, the cold path tests the limit (RangeError) and
	// raises rt_sp_hw.
	public function entryCheck(ext:Int) {
		var hwA = rtVar("sp_hw"), up = block(true), over = block(true), raise = block(true), ok = block();
		br(cmp(CUGt, ext, load(hwA, 0, Opt.MCallOnly)), up, ok);
		cur = up;
		br(cmp(CUGt, ext, rtVar("stack_limit")), over, raise);
		cur = over;
		helper("jit2_stack_overflow", [], [], I64, false);
		ret(i64(HOLE));
		cur = raise;
		store(hwA, 0, ext, Opt.MOther);
		jmp(ok);
		cur = ok;
	}

	// ---- helpers: calls to the runtime. One that may collect (gc) stores the
	// values that may be references home first and reads them back after.
	function helper(name:String, args:Array<Int>, tys:Array<MTy>, ret:MTy, gc:Bool, keep = 0):Int {
		if (gc) spill(keep);
		store(rtVar("sp"), 0, op2(Add, I64, fp, i64(frameWords * 8)), Opt.MOther);
		var r = call(rtHelper(name), args, tys, ret);
		if (gc) reload(keep);
		return r;
	}

	// (the stack's top `keep` values are the call's own: neither stored nor read back)
	function spill(keep:Int) {
		for (s in 0...nloc + sp - keep) if (!homed[s] && (kind[s] == K.WORD || kind[s] == K.REF)) {
			store(fp, (2 + s) * 8, val[s], Opt.MFrame);
			homed[s] = true;
		}
	}

	function reload(keep:Int) {
		for (s in 0...nloc + sp - keep) if (kind[s] == K.WORD || kind[s] == K.REF) {
			var old = val[s];
			val[s] = load(fp, (2 + s) * 8, Opt.MFrame);
			// (a function's code is its own wherever a collection moved it)
			var w = fnFacts.get(old);
			if (w != null) fnFacts.set(val[s], w);
			// (and its shape: a collection moves objects, their shapes stay)
			var f = facts.get(old);
			if (f != null && keepFacts) facts.set(val[s], f);
		}
	}

	// ToNumber of a slot's word, an exception passed on
	function toNumberChecked(t:Int, keep = 0):Int {
		var r = helper("jit2_to_number_w", [word(t)], [I64], I64, true, keep);
		check(r);
		return unbox(K.NUM, r);
	}

	// a helper's result HOLE: an exception, passed on to the caller
	function check(r:Int) {
		var t = block(true), ok = block();
		br(cmp(CEq, r, i64(HOLE)), t, ok);
		cur = t;
		raise();
		cur = ok;
	}

	// the pending exception (roots word 0) thrown here: to the innermost catch
	// mark on the stack, its handler given the stack below the mark and the
	// exception in the mark's place (the pending one cleared); else returned
	// to the caller as HOLE. The state is kept for the code after.
	// a helper that sets the pending exception (and may collect), then the
	// throw; the state after it unchanged (the throw path's spills its own)
	function throwing(name:String, args:Array<Int>, tys:Array<MTy>) {
		var st = save();
		helper(name, args, tys, I64, true);
		raise();
		restore(st);
	}

	function raise() {
		var m = -1;
		for (s in nloc...nloc + sp) if (K.isMark(kind[s])) m = s;
		if (m < 0) {
			if (inl != null) {
				// (to the caller's handling, past the inlined code)
				var b = block(true);
				jmp(b);
				excs.push(b);
			} else ret(i64(HOLE));
			return;
		}
		var st = save();
		// (values a collection may have moved: read again where stored home)
		for (s in 0...m) if (homed[s] && (kind[s] == K.WORD || kind[s] == K.REF)) val[s] = load(fp, (2 + s) * 8, Opt.MFrame);
		var e = load(rtRoot(0), 0, Opt.MOther);
		store(rtRoot(0), 0, i64(HOLE), Opt.MOther);
		var h = kind[m] - K.MARK;
		sp = m - nloc;
		push(K.WORD, e);
		goto(h);
		restore(st);
	}

	function rootConst(ci:Int):Int {
		var r = fn.constRoots.get(ci);
		if (r == null) {
			var c:Dynamic = fn.code.consts[ci];
			r = root(W.obj(c));
			fn.constRoots.set(ci, r);
		}
		return r;
	}

	inline function constWord(ci:Int):Int return load(rtRoot(rootConst(ci)), 0, Opt.MCallOnly);

	function key(ci:Int):String {
		var c:Dynamic = fn.code.consts[ci];
		if (Std.isOfType(c, String)) return c;
		if (Std.isOfType(c, helder.js.Sites.Site)) return (c : helder.js.Sites.Site).key;
		if (Std.isOfType(c, helder.js.eval.Resolve.GlobalCache)) return (c : helder.js.eval.Resolve.GlobalCache).name;
		throw "a name constant of an unknown kind";
	}

	function num(v:Float) {
		var i = Std.int(v);
		if (i == v && (i != 0 || 1 / v > 0)) push(K.INT, i32(i)) else push(K.NUM, f64(v));
	}

	// ---- refining: a WORD tested for an int, then a number; the op at pc again,
	// in the version of each outcome. False where the budget is spent.
	function refine(s:Int):Bool {
		// (the outcomes recorded at this refinement, INT_TAG | 1 int, 2 number, 4
		// other: allocated first, so that an op's caches are the same in its versions)
		var seen = (learnRegions && lz || tiers) && (inl == null || inlExits && tiers) && !fn.top ? (tiers ? outcomeCell(s) : ic(1)) : -1;
		if (kind[s] != K.WORD) return false;
		var bail = nvers + 3 > budget || baseline && baseGeneric || overBudget();
		if (!bail && policy != 0) {
			var list = vers.get(pc);
			bail = list != null && (cheap ? list.length : specs(list)) >= vcap;
		}
		if (learn || baseline && bail && seen >= 0) {
			if (seen < 0) throw "learning without a cell";
			var w = val[s];
			var isI = cmp(CUGe, w, i64(INT_TAG)), isN = cmp(CUGe, w, i64(DBL_OFF));
			var bit = select(I64, isI, i64(INT_TAG | 1), select(I64, isN, i64(INT_TAG | 2), i64(INT_TAG | 4)));
			var cell = rtRoot(seen);
			var old = load(cell, 0, Opt.MCallOnly);
			if (outcomeCounts) {
				var fm = select(I64, isI, i64(fieldMask(1)), select(I64, isN, i64(fieldMask(2)), i64(fieldMask(4))));
				var one = select(I64, isI, i64(fieldOne(1)), select(I64, isN, i64(fieldOne(2)), i64(fieldOne(4))));
				old = op2(Add, I64, old, select(I64, cmp(CNe, op2(And, I64, old, fm), fm), one, i64(0)));
			}
			store(cell, 0, op2(Or, I64, old, bit), Opt.MOther);
			// (the generic baseline: an int the op's int code, anything else its
			// generic code, both on to the next pc's version, where the frame
			// homes join them)
			if (baseline && baseGeneric && frameHome && fastInt && noFast != pc && !learn) {
				var p0 = pc;
				split(cmp(CUGe, w, i64(INT_TAG)), isInt -> {
					if (isInt) set(s, K.INT, op1(Trunc, I32, w)) else noFast = p0;
					pc = p0;
					if (step()) goto(pc);
					noFast = -1;
					pc = p0;
				}, false, true);
				return true;
			}
			return false;
		}
		// (not where this pc has its specializations already: the generic path;
		// --cap-num: where the profile saw only numbers, a check that leaves
		// otherwise, so that the result is a number and adds no versions after)
		var canCheck = seen >= 0 && tiers && lz && !baseline && !cheap && !learn && !fn.top && !fn.noSpec.exists(pc) && (inl == null || inlExits && outer().lz);
		// (--num-check: where the profile saw numbers and nothing but numbers, one
		// check to a number rather than an int arm and a number arm: one version)
		var numOnly = numCheck && canCheck && ((Mem.getI64(rootAddr(seen), 0) & (7 : I64)).toInt() & 6) == 2;
		// (--graph: one representation for the value, the one its feedback saw,
		// checked here and an exit otherwise: never arms of versions)
		if (graph && canCheck) {
			var m = (Mem.getI64(rootAddr(seen), 0) & (7 : I64)).toInt();
			// (never reached in the baseline: an exit to it, which records)
			// (in the last compile, which nothing compiles again: the op's
			// generic code, not an exit that would leave it at every run)
			if (m == 0 && graphCold && outer().lastOpt) {
				coldGeneric++;
				return false;
			}
			if (m == 0 && graphCold) {
				// (the exit records the word's outcome itself: the baseline may
				// not refine where this does, as at a strict compare with a number)
				exitTo(pc, wanted(pc), false, 0, seen, 0, s);
				coldExits++;
				return true;
			}
			if (m != 0 && (m == 4 || (m & 4) == 0)) {
				var w = val[s], ok = block(), ex = block(true), st = save();
				if (m == 4) br(cmp(CULt, w, i64(DBL_OFF)), ok, ex);
				else br(cmp(CUGe, w, i64(m == 1 ? INT_TAG : DBL_OFF)), ok, ex);
				cur = ex;
				exitTo(pc, wanted(pc), false, 0, seen, m == 1 ? 2 : m == 4 ? 3 : 4, s);
				restore(st);
				cur = ok;
				capNums++;
				if (m == 4) set(s, K.REF, w);
				else if (m == 1) set(s, K.INT, op1(Trunc, I32, w));
				else set(s, K.NUM, op1(BitsToF, F64, select(I64, cmp(CUGe, w, i64(INT_TAG)), op1(FToBits, I64, op1(I2F, F64, op1(Trunc, I32, w))), op2(Sub, I64, w, i64(DBL_OFF)))));
				return false;
			}
		}
		if (bail || numOnly) {
			if ((capNum || numOnly) && canCheck) {
				var m = (Mem.getI64(rootAddr(seen), 0) & (7 : I64)).toInt();
				if (m != 0 && (m & 4) == 0) {
					var w = val[s], ok = block(), ex = block(true), st = save();
					br(cmp(CUGe, w, i64(m == 1 ? INT_TAG : DBL_OFF)), ok, ex);
					cur = ex;
					exitTo(pc, wanted(pc), false, 0, seen, m == 1 ? 6 : 4);
					restore(st);
					cur = ok;
					capNums++;
					if (m == 1) set(s, K.INT, op1(Trunc, I32, w));
					else set(s, K.NUM, op1(BitsToF, F64, select(I64, cmp(CUGe, w, i64(INT_TAG)), op1(FToBits, I64, op1(I2F, F64, op1(Trunc, I32, w))), op2(Sub, I64, w, i64(DBL_OFF)))));
				}
			}
			return false;
		}
		var mask = seen >= 0 ? warmMask(Mem.getI64(rootAddr(seen), 0)) : 0;
		var rec = baseline && seen >= 0 ? seen : -1;
		var merge = numMerge && numOp && tiers && !cheap && (mask & 3) == 3;
		if (merge) numMerges++;
		var w = val[s];
		// (an int the likely outcome: the others cold, so that at loop headers they
		// widen the int version rather than take specializations of their own)
		// (--single-version: an outcome the baseline saw is not cold)
		var c = policy != 0 && !(single() && (mask & 6) != 0);
		split(cmp(CUGe, w, i64(INT_TAG)), isInt -> {
			if (isInt) {
				// (tiers: where ints and numbers both reached an arithmetic op,
				// the int as a number, so that both continue in one version
				// rather than one for each mix of the operands)
				if (merge) set(s, K.NUM, op1(I2F, F64, op1(Trunc, I32, w))) else
				set(s, K.INT, op1(Trunc, I32, w));
				if (rec >= 0) recordOutcome(rec, 1);
				if ((mask & 1) != 0) forced = true;
				armCell = seen;
				armBit = 1;
				armGoto(pc, true);
			} else {
				split(cmp(CUGe, w, i64(DBL_OFF)), isNum -> {
					if (isNum) set(s, K.NUM, op1(BitsToF, F64, op2(Sub, I64, w, i64(DBL_OFF))));
					else set(s, K.REF, w);
					if (rec >= 0) recordOutcome(rec, isNum ? 2 : 4);
					if ((mask & (isNum ? 2 : 4)) != 0) forced = true;
					armCell = seen;
					armBit = isNum ? 2 : 4;
					armGoto(pc, true);
				});
			}
		}, false, c);
		return true;
	}

	var refArm = false;

	// (tiers: a refinement's outcomes cell, by pc and slot: the same in every
	// version and compile of the op, whatever caches the op allocates first)
	function outcomeCell(s:Int):Int return cellAt(pc, s);

	// (the op at p's)
	function cellAt(p:Int, s:Int):Int {
		var key = -1 - (p * 1024 + s);
		var at = fn.sites.get(key);
		if (at == null) {
			fn.sites.set(key, at = root(W.of(HOLE)));
			fn.siteCells.push(at);
			fn.siteOutcome.push(true);
		}
		return at;
	}

	// (tiers: the kinds a slot had at a loop header's back edges, by header and slot)
	function headerCell(at:Int, s:Int):Int {
		var key = -1 - ((code.length + at) * 1024 + s);
		var c = fn.sites.get(key);
		if (c == null) {
			fn.sites.set(key, c = root(W.of(HOLE)));
			fn.siteCells.push(c);
			fn.siteOutcome.push(false);
			fn.headerCells.set(at * 1024 + s, c);
		}
		return c;
	}

	// (--outcome-counts: an outcome's count field in its cell, and its 1)
	static inline function fieldShift(bit:Int):Int
		return bit == 1 ? 3 : bit == 2 ? 18 : 33;

	static function fieldMask(bit:Int):I64
		return (0x7FFF : I64) << fieldShift(bit);

	static function fieldOne(bit:Int):I64
		return (1 : I64) << fieldShift(bit);

	// (a cell's word with the outcome counted once more, saturating)
	static function countOutcome(w:I64, bit:Int):I64 {
		if (!outcomeCounts) return w;
		var fm = fieldMask(bit);
		return (w & fm) == fm ? w : w + fieldOne(bit);
	}

	static function outcomeCount(w:I64, bit:Int):Int
		return ((w >> fieldShift(bit)) & (0x7FFF : I64)).toInt();

	// (the outcomes an optimized compile takes: those recorded, and with
	// counts, those not rare next to the cell's others)
	function warmMask(w:I64):Int {
		var bits = (w & (7 : I64)).toInt();
		if (!outcomeCounts || baseline || fn.allWarm || (w & (((1 : I64) << 48) - 8)) == 0) return bits;
		var c1 = outcomeCount(w, 1), c2 = outcomeCount(w, 2), c4 = outcomeCount(w, 4), total = c1 + c2 + c4;
		var m = 0;
		if (bits & 1 != 0 && c1 * coldRatio >= total) m |= 1;
		if (bits & 2 != 0 && c2 * coldRatio >= total) m |= 2;
		if (bits & 4 != 0 && c4 * coldRatio >= total) m |= 4;
		if (m != bits) coldArms++;
		return m;
	}

	public static var coldArms = 0;

	// (the baseline: an outcome of a refinement, recorded in its cell, counted)
	function recordOutcome(cell:Int, bit:Int) {
		if (!outcomeCounts) return record(cell, bit);
		var c = rtRoot(cell), fm = i64(fieldMask(bit));
		var old = load(c, 0, Opt.MCallOnly);
		old = op2(Add, I64, old, select(I64, cmp(CNe, op2(And, I64, old, fm), fm), i64(fieldOne(bit)), i64(0)));
		store(c, 0, op2(Or, I64, old, i64(INT_TAG | bit)), Opt.MOther);
	}

	// (the baseline: an outcome of a refinement, recorded in its cell)
	function record(cell:Int, bit:Int) {
		var c = rtRoot(cell);
		store(c, 0, op2(Or, I64, load(c, 0, Opt.MCallOnly), i64(INT_TAG | bit)), Opt.MOther);
	}

	// (the baseline: count n more, and where past its threshold, hot)
	function countHot(n:Int, hot:MBlock->Void) {
		if (fn.counterRoot < 0) fn.counterRoot = root(W.of(INT_TAG));
		var c = rtRoot(fn.counterRoot);
		var v = op2(Add, I64, load(c, 0, Opt.MCallOnly), i64(n));
		store(c, 0, v, Opt.MOther);
		var st = save(), yes = block(true), no = block();
		br(cmp(CUGt, v, i64(INT_TAG | (tierUp + tierPerOp * code.length))), yes, no);
		cur = yes;
		hot(no);
		restore(st);
		cur = no;
	}

	// (tiers: only a refinement's outcomes, which the baseline records, wait)
	var armCell = -1;
	var armBit = 0;

	function armGoto(at:Int, outcome = false) {
		refArm = outcome || !tiers;
		if (!outcome) armCell = -1;
		goto(at, true);
		refArm = false;
		armCell = -1;
	}

	inline function isNumK(k:Int):Bool return k == K.INT || k == K.NUM;

	// ---- arithmetic. a, b: slots; the result pushed after both are popped
	static inline var ADD = 0;
	static inline var SUB = 1;
	static inline var MUL = 2;
	static inline var DIV = 3;
	static inline var MOD = 4;
	static inline var AND = 5;
	static inline var OR = 6;
	static inline var XOR = 7;
	static inline var SHL = 8;
	static inline var SAR = 9;
	static inline var SHR = 10;
	static inline var LT = 11;
	static inline var LE = 12;
	static inline var GT = 13;
	static inline var GE = 14;
	static inline var SEQ = 15;
	static inline var SNE = 16;
	static inline var EQ = 17;
	static inline var NE = 18;

	// the operands' kinds made known where a test can (refine); true: refined,
	// the op compiled again in each outcome's version
	function needNums(a:Int, b:Int, op:Int):Bool {
		if ((op == SEQ || op == SNE) && !isNumK(kind[a]) && !isNumK(kind[b])) return false;
		numOp = op <= DIV || op >= LT && op <= GE;
		var r = refine(a) || refine(b);
		numOp = false;
		return r;
	}

	// a op b (slots); the operands popped (pop), the result pushed, then k() in
	// each way the result's kind went: true where it went one way and the code
	// goes on here, false where it split (each way then went on to next)
	function binary(op:Int, a:Int, b:Int, pop:Int, next:Int, k:Void->Void):Bool {
		var ka = kind[a], kb = kind[b], va = val[a], vb = val[b];
		// (an overflow's exit: its cell, by pc, records that it was taken, so
		// that the function compiled again has the double arm instead)
		inline function two(c:Int, f:Bool->Void, coldF = false) {
			var oc = coldF && ovfExit && tiers && lz && !baseline && !cheap && inl == null ? outcomeCell(1023) : -1;
			if (oc >= 0 && Mem.getI64(rootAddr(oc), 0) != HOLE) oc = -1;
			split(c, w -> {
				f(w);
				k();
				if (!ended()) {
					if (!w && oc >= 0) exitTo(next, wanted(next), false, 0, oc);
					else goto(next);
				}
			}, false, coldF);
		}
		sp -= pop;
		if (ka == K.INT && kb == K.INT && op <= MUL) {
			var t, ok;
			var cb = constOf(vb);
			if (op == MUL) {
				var w = op2(Mul, I64, op1(SExt, I64, va), op1(SExt, I64, vb));
				t = op1(Trunc, I32, w);
				ok = cmp(CEq, op1(SExt, I64, t), w);
				// (a product 0 of a negative factor is -0; not where the other is a positive constant)
				if (cb == null || cb <= 0) ok = op2(And, I32, ok, op2(Or, I32, cmp(CNe, t, i32(0)), cmp(CGe, op2(Or, I32, va, vb), i32(0))));
			} else {
				t = op2(op == ADD ? Add : Sub, I32, va, vb);
				if (truncated(next)) {
					// (only ever ToInt32'd: the wrapped 32-bit result is that already)
					push(K.INT, t);
					return true;
				}
				if (cb != null && cb != 0x80000000) {
					// (a constant: one comparison of the other operand)
					var c = op == ADD ? cb : -cb;
					ok = c > 0 ? cmp(CLe, va, i32(0x7FFFFFFF - c)) : cmp(CGe, va, i32(0x80000000 - c));
				} else {
					// (overflow: the result's sign differs from both operands' (add), from a's where b's differs (sub))
					var x = op == ADD ? op2(And, I32, op2(Xor, I32, va, t), op2(Xor, I32, vb, t)) : op2(And, I32, op2(Xor, I32, va, vb), op2(Xor, I32, va, t));
					ok = cmp(CGe, x, i32(0));
				}
			}
			two(ok, fits -> if (fits) push(K.INT, t) else push(K.NUM, fop(op, op1(I2F, F64, va), op1(I2F, F64, vb))), true);
			return false;
		}
		if (isNumK(ka) && isNumK(kb)) {
			// (as doubles where used: not on an int path that does not need them)
			inline function fa():Int return toF(ka, va);
			inline function fb():Int return toF(kb, vb);
			if (op <= DIV) push(K.NUM, fop(op, fa(), fb()));
			else if (op == MOD) {
				if (ka == K.INT && kb == K.INT) {
					// (a non-negative int modulo a positive one: an int; by a power
					// of two its low bits)
					var cb = constOf(vb);
					inline function rem():Int return cb != null && cb > 0 && cb & (cb - 1) == 0 ? op2(And, I32, va, i32(cb - 1)) : op2(Rem, I32, va, vb);
					var ok = cb != null && cb > 0 ? cmp(CGe, va, i32(0)) : op2(And, I32, cmp(CGe, va, i32(0)), cmp(CGt, vb, i32(0)));
					two(ok, ints -> if (ints) push(K.INT, rem()) else push(K.NUM, fmod(fa(), fb())));
					return false;
				}
				push(K.NUM, fmod(fa(), fb()));
			} else if (op <= SHR) {
				var ia = ka == K.INT ? va : int32(fa()), ib = kb == K.INT ? vb : int32(fb());
				switch op {
					case AND: push(K.INT, op2(And, I32, ia, ib));
					case OR: push(K.INT, op2(Or, I32, ia, ib));
					case XOR: push(K.INT, op2(Xor, I32, ia, ib));
					case SHL: push(K.INT, op2(Shl, I32, ia, ib));
					case SAR: push(K.INT, op2(Sar, I32, ia, ib));
					case _:
						var r = op2(Shr, I32, ia, ib);
						var cs = constOf(ib);
						if (cs != null && cs & 31 != 0) {
							// (a shift of at least 1: below 2^31)
							push(K.INT, r);
							return true;
						}
						two(cmp(CGe, r, i32(0)), small -> if (small) push(K.INT, r) else push(K.NUM, op1(I2F, F64, op1(ZExt, I64, r))));
						return false;
				}
			} else if (ka == K.INT && kb == K.INT) push(K.BOOL, cmp(icond(op), va, vb));
			else push(K.BOOL, cmp(fcond(op), fa(), fb()));
			return true;
		}
		if ((op == SEQ || op == SNE) && ka == K.BOOL && kb == K.BOOL) {
			push(K.BOOL, cmp(op == SEQ ? CEq : CNe, va, vb));
			return true;
		}
		var wa = box(ka, va), wb = box(kb, vb);
		// (a boolean, or a constant null, undefined or boolean: equal to the
		// other only as the same word)
		if ((op == SEQ || op == SNE) && (ka == K.BOOL || kb == K.BOOL || immWord(wa) || immWord(wb))) {
			push(K.BOOL, cmp(op == SEQ ? CEq : CNe, wa, wb));
			return true;
		}
		if (op == SEQ || op == SNE) {
			var r = helper("jit2_strict_eq", [wa, wb], [I64, I64], I32, false);
			push(K.BOOL, op == SEQ ? r : op2(Xor, I32, r, i32(1)));
			return true;
		}
		// (numbers of unknown kind, where refining could not tell them apart:
		// tested here, the runtime called for anything else)
		var numeric = (ka == K.WORD || isNumK(ka)) && (kb == K.WORD || isNumK(kb)) && op != MOD && op != SHR && op <= GE
			&& (policy != 0 || op <= DIV);
		function generic() {
			// (the operands are the call's: not stored home)
			sp += pop;
			var r = helper("jit2_binary", [i32(op), wa, wb], [I32, I64, I64], I64, true, pop);
			sp -= pop;
			check(r);
			// (whatever the operands: bitwise results are int32s, comparisons booleans)
			if (policy != 0 && op >= AND && op <= SAR) push(K.INT, op1(Trunc, I32, r));
			else if (policy != 0 && op >= LT && op != SHR) push(K.BOOL, cmp(CEq, r, i64(TRUE)));
			else push(K.WORD, r);
		}
		// (in a learning region: the runtime's, not a version per outcome)
		if (!numeric || learnLoop) {
			generic();
			return true;
		}
		var ok = -1;
		for (kv in [[ka, va], [kb, vb]])
			if (kv[0] == K.WORD) {
				var c = cmp(CUGe, kv[1], i64(DBL_OFF));
				ok = ok < 0 ? c : op2(And, I32, ok, c);
			}
		inline function num(k:Int, v:Int):Int {
			if (k != K.WORD) return toF(k, v);
			var asInt = op1(FToBits, I64, op1(I2F, F64, op1(Trunc, I32, v)));
			return op1(BitsToF, F64, select(I64, cmp(CUGe, v, i64(INT_TAG)), asInt, op2(Sub, I64, v, i64(DBL_OFF))));
		}
		two(ok, nums -> {
			if (!nums) return generic();
			var x = num(ka, va), y = num(kb, vb);
			if (op <= DIV) push(K.NUM, fop(op, x, y));
			else if (op <= SAR) {
				var ix = int32(x), iy = int32(y);
				push(K.INT, op2(switch op {
					case AND: And;
					case OR: Or;
					case XOR: Xor;
					case SHL: Shl;
					case _: Sar;
				}, I32, ix, iy));
			} else push(K.BOOL, cmp(fcond(op), x, y));
		}, true);
		return false;
	}

	// (an I32 constant's value, else null)
	// the result at next is only ToInt32'd: `| 0` follows (push_num 0, or). An
	// int32 sum or difference is exact in a double, so ToInt32 of the double is
	// the 32-bit wrapped result.
	function truncated(next:Int):Bool
		return next + 2 < code.length && code[next] == B.push_num && fn.code.numConsts[code[next + 1]] == 0 && code[next + 2] == B.or;

	// (a constant word that is only equal to itself: null, undefined, a boolean)
	function immWord(v:Int):Bool {
		var i = mf.vals[v];
		return i.op == Const && i.ty == I64 && i.imm2 == 0 && (i.imm == NULL || i.imm == UNDEF || i.imm == TRUE || i.imm == FALSE);
	}

	function constOf(v:Int):Null<Int> {
		var i = mf.vals[v];
		return i.op == Const && i.ty == I32 ? i.imm : null;
	}

	inline function ended():Bool return cur.ins.length > 0 && cur.ins[cur.ins.length - 1].isTerm();

	// binary, then k() where it did not split: true where the code goes on here
	function arith(op:Int, a:Int, b:Int, pop:Int, next:Int, k:Void->Void):Bool {
		if (!binary(op, a, b, pop, next, k)) return false;
		k();
		return !ended();
	}

	function fop(op:Int, a:Int, b:Int):Int return op2(op == ADD ? FAdd : op == SUB ? FSub : op == MUL ? FMul : FDiv, F64, a, b);

	// a % b of doubles. Integers below 2^63 both (b neither 0 nor -1): their
	// 64-bit remainder, exact, the sign the dividend's (a zero: the
	// dividend's sign bit, so -0 for -0 and negatives); else the runtime's fmod
	function fmod(a:Int, b:Int):Int {
		var ia = op1(F2I, I64, a), ib = op1(F2I, I64, b);
		var ok = op2(And, I32, cmp(FEq, op1(I2F, F64, ia), a), cmp(FEq, op1(I2F, F64, ib), b));
		ok = op2(And, I32, ok, cmp(CUGt, op2(Add, I64, ib, i64(1)), i64(1)));
		ok = op2(And, I32, ok, cmp(CNe, ia, i64((1 : I64) << 63)));
		var fast = block(), slow = block(true), done = block();
		br(ok, fast, slow);
		cur = fast;
		var r = op2(Rem, I64, ia, ib);
		// (chosen as bits: see select)
		var z = op2(And, I64, op1(FToBits, I64, a), i64((1 : I64) << 63)); // (0 of a's sign: -0 for -0 too)
		var v1 = op1(BitsToF, F64, select(I64, cmp(CEq, r, i64(0)), z, op1(FToBits, I64, op1(I2F, F64, r))));
		jmp(done);
		cur = slow;
		var v2 = helper("jit2_fmod", [a, b], [F64, F64], F64, false);
		jmp(done);
		cur = done;
		return phi(F64, [v1, v2]);
	}

	// ToInt32 of a double: truncated to 64 bits, its low half (exact below 2^63;
	// NaN, the infinities and the rest give 2^63's pattern: the runtime's)
	function int32(f:Int):Int {
		var t = op1(F2I, I64, f);
		var r = new MIns(Phi, I32);
		var fast = op1(Trunc, I32, t);
		var slow = block(true), done = block();
		br(cmp(CNe, t, i64((1 : I64) << 63)), done, slow);
		cur = slow;
		var s = helper("jit2_to_int32", [f], [F64], I32, false);
		jmp(done);
		cur = done;
		r.id = mf.vals.length;
		r.block = done;
		mf.vals.push(r);
		done.ins.push(r);
		r.args = Vector.fromArrayCopy([fast, s]);
		return r.id;
	}

	static function icond(op:Int):Cond return op == LT ? CLt : op == LE ? CLe : op == GT ? CGt : op == GE ? CGe : op == SEQ || op == EQ ? CEq : CNe;

	static function fcond(op:Int):Cond return op == LT ? FLt : op == LE ? FLe : op == GT ? FGt : op == GE ? FGe : op == SEQ || op == EQ ? FEq : FNe;

	// a value's truth, as an I32 (false: refined)
	function truth(s:Int):Int {
		var v = val[s];
		return switch kind[s] {
			case K.BOOL: v;
			case K.INT: cmp(CNe, v, i32(0));
			case K.NUM: op2(And, I32, cmp(FNe, v, f64(0)), cmp(FEq, v, v));
			case _: helper("jit2_truthy", [v], [I64], I32, false);
		}
	}

	// ---- calls: the callee's frame after this one's
	function callJs(argcN:Int, fnSlot:Int, thisV:Int, nt = -1, site = -1) {
		var out = op2(Add, I64, fp, i64(frameWords * 8));
		if (argcN + 3 > stackExtra) stackExtra = argcN + 3;
		var f = word(fnSlot);
		var args = [for (i in 0...argcN) word(top(argcN - 1 - i))];
		var consumed = nloc + sp - fnSlot;
		spill(consumed);
		store(out, 0, f, Opt.MFrame);
		store(out, 8, thisV, Opt.MFrame);
		for (i in 0...argcN) store(out, (2 + i) * 8, args[i], Opt.MFrame);
		// (new.target after the arguments: undefined but for [[Construct]])
		store(out, (2 + argcN) * 8, nt < 0 ? i64(UNDEF) : nt, Opt.MFrame);
		// (a function object: a reference to slots whose shape's class is FUNCTION)
		var notFn = block(true), isRef = block(), isFn = block();
		br(cmp(CULt, op2(Sub, I64, f, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), isRef, notFn);
		cur = isRef;
		// (byte 3 of word 0: a shape word's class; no string's, nor other object's: Obj.FUNCTION)
		br(cmp(CEq, load(f, 3, Opt.MField, I32, 1), i32(Obj.FUNCTION)), isFn, notFn);
		cur = notFn;
		throwing("jit2_not_callable", [f], [I64]);
		cur = isFn;
		// (the callee's code, for compilations to come: Jit.inlineCall)
		if (site >= 0) store(rtRoot(site), 0, load(f, Obj.W_FN * 8, Opt.MField), Opt.MOther);
		var entry = load(f, Obj.W_ENTRY * 8, Opt.MField);
		store(rtVar("sp"), 0, op2(Add, I64, out, i64((3 + argcN) * 8)), Opt.MOther);
		var r = call(entry, [out, i32(argcN)], [I64, I32], I64);
		check(r);
		sp -= consumed;
		reload(0);
		push(K.WORD, r);
	}

	// ---- one op; false at the end of the version
	// (JIT2_MIR_OPS: the MIR values each opcode's steps added, optimized
	// compiles only, printed at exit)
	public static var mirOps:Null<Map<Int, Array<Float>>> = Sys.getEnv("JIT2_MIR_OPS") == null ? null : new Map();
	var mirLast = -1;
	var mirLen = 0;

	function mirMark(op:Int) {
		if (mirLast >= 0) {
			var e = mirOps.get(mirLast);
			if (e == null) mirOps.set(mirLast, e = [0, 0]);
			e[0] += mf.vals.length - mirLen;
			e[1]++;
		}
		mirLast = op;
		mirLen = mf.vals.length;
	}

	function step():Bool {
		if (mirOps != null && !baseline && mf != null) mirMark(code[pc]);
		if (inl != null) inlSteps++;
		if (++allSteps == stepCap + 1 && overBudget()) overSteps++;
		if (clog != null) {
			cSteps++;
			if (inl != null) cInl++;
			var k = fn.id + ":" + pc;
			clogOps.set(k, (clogOps.exists(k) ? clogOps.get(k) : 0) + 1);
			var kk = k + ":" + kind.slice(0, nloc + sp).join(",");
			if (!clogKinds.exists(kk)) clogKinds.set(kk, true);
		}
		if (hdrJoin && !fresh && headers[pc] && tiers && !baseline && !region) {
			goto(pc);
			return false;
		}
		// (--single-version --sv-arms: a refinement's arm joins after its op)
		if (!fresh && armJoin) {
			armJoin = false;
			goto(pc);
			return false;
		}
		fresh = false;
		var op = code[pc], next = pc + 1 + B.SIZE[op];
		icOrd = 0;
		var a = code[pc + 1];
		switch op {
			case B.nop | B.line_num:
			case B.push_num:
				num(fn.code.numConsts[a]);
			case B.push_const:
				push(K.WORD, constWord(a));
			case B.undefined:
				push(K.WORD, i64(UNDEF));
			case B.null_:
				push(K.WORD, i64(NULL));
			case B.push_true:
				push(K.BOOL, i32(1));
			case B.push_false:
				push(K.BOOL, i32(0));
			case B.push_this:
				push(K.WORD, thisWord());
			case B.drop:
				sp--;
			case B.dup:
				push(kind[top()], val[top()]);
			case B.nip:
				var t = top();
				set(t - 1, kind[t], val[t]);
				sp--;
			case B.swap:
				var x = top(), y = top(1), k = kind[x], v = val[x];
				set(x, kind[y], val[y]);
				set(y, k, v);
			case B.get_loc | B.get_loc_check:
				if (op == B.get_loc_check && !uninitCheck(a)) return false;
				push(kind[a], val[a]);
			case B.put_loc | B.put_loc_check | B.put_loc_check_init:
				var t = top();
				set(a, kind[t], val[t]);
				sp--;
			case B.set_loc:
				var t = top();
				set(a, kind[t], val[t]);
			case B.set_loc_uninitialized:
				set(a, K.WORD, i64(HOLE));
			case B.inc_loc | B.dec_loc:
				if (op == B.inc_loc && kind[a] == K.INT && idx[a]) {
					set(a, K.INT, op2(Add, I32, val[a], i32(1)));
					pc = next;
					return true;
				}
				if (refine(a)) return false;
				if (!isNumK(kind[a])) set(a, K.NUM, toNumberChecked(a));
				push(kind[a], val[a]);
				num(op == B.inc_loc ? 1 : -1);
				if (!arith(ADD, top(1), top(), 2, next, () -> putLoc(a))) return false;
			case B.add_loc_loc:
				var b = code[pc + 2];
				if (needNums(a, b, ADD)) return false;
				push(kind[a], val[a]);
				push(kind[b], val[b]);
				if (!arith(ADD, top(1), top(), 2, next, () -> putLoc(a))) return false;
			case B.get_loc_sub_num | B.get_loc_add_num:
				if (refine(a)) return false;
				push(kind[a], val[a]);
				num(fn.code.numConsts[code[pc + 2]]);
				if (!arith(op == B.get_loc_sub_num ? SUB : ADD, top(1), top(), 2, next, () -> {})) return false;
			case B.add | B.sub | B.mul | B.div | B.mod | B.and | B.or | B.xor | B.shl | B.sar | B.shr | B.lt | B.lte
				| B.gt | B.gte | B.strict_eq | B.strict_neq | B.eq | B.neq:
				var o = switch op {
					case B.add: ADD;
					case B.sub: SUB;
					case B.mul: MUL;
					case B.div: DIV;
					case B.mod: MOD;
					case B.and: AND;
					case B.or: OR;
					case B.xor: XOR;
					case B.shl: SHL;
					case B.sar: SAR;
					case B.shr: SHR;
					case B.lt: LT;
					case B.lte: LE;
					case B.gt: GT;
					case B.gte: GE;
					case B.strict_eq: SEQ;
					case B.strict_neq: SNE;
					case B.eq: EQ;
					case _: NE;
				}
				if (o != EQ && o != NE && needNums(top(1), top(), o)) return false;
				if (!arith(o, top(1), top(), 2, next, () -> {})) return false;
			case B.pow:
				// (Number::exponentiate, 6.1.6.1.3: operands made numbers first)
				if (needNums(top(1), top(), MUL)) return false;
				for (t in [top(1), top()]) if (!isNumK(kind[t])) set(t, K.NUM, toNumberChecked(t));
				var r = helper("jit2_pow", [toF(kind[top(1)], val[top(1)]), toF(kind[top()], val[top()])], [F64, F64], F64, false);
				sp -= 2;
				push(K.NUM, r);
			case B.neg | B.plus:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, toNumberChecked(t, 1));
				if (op == B.neg) {
					if (kind[t] == K.INT) {
						// (-0 and -(-2^31) are no ints)
						var v = val[t];
						sp--;
						split(op2(And, I32, cmp(CNe, v, i32(0)), cmp(CNe, v, i32(0x80000000))), ok -> {
							if (ok) push(K.INT, op2(Sub, I32, i32(0), v)) else push(K.NUM, op1(FNeg, F64, op1(I2F, F64, v)));
							goto(next);
						});
						return false;
					}
					set(t, K.NUM, op1(FNeg, F64, val[t]));
				}
			case B.not:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, toNumberChecked(t, 1));
				set(t, K.INT, op2(Xor, I32, kind[t] == K.INT ? val[t] : int32(val[t]), i32(-1)));
			case B.lnot:
				var t = top();
				set(t, K.BOOL, op2(Xor, I32, truth(t), i32(1)));
			case B.inc | B.dec | B.post_inc | B.post_dec:
				var t = top();
				if (refine(t)) return false;
				if (!isNumK(kind[t])) set(t, K.NUM, toNumberChecked(t, 1));
				if (op == B.post_inc || op == B.post_dec) push(kind[t], val[t]);
				num(op == B.inc || op == B.post_inc ? 1 : -1);
				if (!arith(ADD, top(1), top(), 2, next, () -> {})) return false;
			case B.if_false | B.if_true:
				var t = top();
				if (kind[t] == K.WORD && refineBool(t)) return false;
				var c = truth(t);
				sp--;
				branch(c, op == B.if_true, a, next);
				return false;
			case B.goto_:
				goto(a);
				return false;
			case B.cmp_jump:
				if (needNums(top(1), top(), [LT, LE, GT, GE, SEQ, SNE][a])) return false;
				compare(a, top(1), top(), 2, code[pc + 2] != 0, code[pc + 3], next);
				return false;
			case B.cmp_loc_num_jump:
				if (refine(a)) return false;
				num(fn.code.numConsts[code[pc + 2]]);
				compare(code[pc + 3], a, top(), 1, code[pc + 4] != 0, code[pc + 5], next);
				return false;
			case B.cmp_loc_loc_jump:
				var b = code[pc + 2];
				if (needNums(a, b, [LT, LE, GT, GE, SEQ, SNE][code[pc + 3]])) return false;
				compare(code[pc + 3], a, b, 0, code[pc + 4] != 0, code[pc + 5], next);
				return false;
			case B.return_:
				if (inl != null) inlineReturn(kind[top()], val[top()], false) else ret(word(top()));
				return false;
			case B.return_undef:
				if (inl != null) inlineReturn(K.WORD, i64(UNDEF), false) else ret(i64(UNDEF));
				return false;
			case B.call_method if (a == 1 && kind[top()] == K.INT && charCodeAtAt(pc) && Lib.charCodeAtRoot >= 0):
				// (s.charCodeAt(i): the built-in's, of a string and an index in it, inline)
				var idx = val[top()], f = word(top(1)), recv = word(top(2));
				var st = save();
				var isRef = block(), ref = block(), isStr = block(), inRange = block(), one = block(), two = block(), done = block(),
					slow = block(true);
				var known = facts.get(recv) == Obj.strShape.word();
				// (the built-in, by the function's code where that is known)
				if (fnFacts.get(f) == Lib.charCodeAtFn) jmp(isRef);
				else br(cmp(CEq, f, load(rtRoot(Lib.charCodeAtRoot), 0, Opt.MCallOnly)), isRef, slow);
				cur = isRef;
				if (known) jmp(ref);
				else br(cmp(CULt, op2(Sub, I64, recv, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, slow);
				cur = ref;
				var t = load(recv, -8, Opt.MConst, I32, 2);
				if (known) jmp(isStr);
				else br(cmp(CEq, op2(Or, I32, t, i32(1)), i32(17)), isStr, slow);
				cur = isStr;
				br(cmp(CULt, idx, load(recv, 0, Opt.MConst, I32, 4)), inRange, slow);
				cur = inRange;
				var at = op2(Add, I64, recv, op1(ZExt, I64, idx));
				br(cmp(CEq, t, i32(17)), one, two);
				cur = one;
				var u1 = load(at, 4, Opt.MConst, I32, 1);
				jmp(done);
				cur = two;
				var u2 = load(op2(Add, I64, at, op1(ZExt, I64, idx)), 4, Opt.MConst, I32, 2);
				jmp(done);
				cur = done;
				var u = phi(I32, [u1, u2]);
				sp -= 3;
				push(K.INT, u);
				goto(next);
				restore(st);
				cur = slow;
				callJs(1, top(1), recv);
				var r = top();
				sp--;
				set(top(), kind[r], val[r]);
				goto(next);
				return false;
			case B.call | B.call_method:
				var site = inlining && inl == null ? ic(1) : -1;
				if (site >= 0 && builtins && builtinCall(op, a, site, next)) return false;
				if (site >= 0 && inlineRoom() && inlineCall(op, a, site, next)) return false;
				var fnSlot = top(a);
				var thisV = op == B.call ? i64(UNDEF) : word(top(a + 1));
				callJs(a, fnSlot, thisV, -1, site);
				if (op == B.call_method) {
					var t = top();
					sp--;
					var s = top();
					set(s, kind[t], val[t]);
				}
			case B.get_var | B.get_var_undef:
				var cell = rtRoot(global(key(a)));
				var v = load(cell, 0, Opt.MGlobal);
				if (op == B.get_var) {
					var bad = block(true), ok = block();
					br(cmp(CEq, v, i64(HOLE)), bad, ok);
					cur = bad;
					throwing("jit2_not_defined", [str(key(a))], [I64]);
					cur = ok;
				} else v = select(I64, cmp(CEq, v, i64(HOLE)), i64(UNDEF), v);
				push(K.WORD, v);
			case B.put_var | B.put_var_init:
				store(rtRoot(global(key(a))), 0, word(top()), Opt.MGlobal);
				sp--;
			case B.global_decl:
				// (once: at the function's first compilation, which runs it)
				if (!fn.declared) declare(fn.code.consts[a]);
				fn.declared = true;
			case B.fclosure:
				var c:Code = fn.code.consts[a];
				var f = Fn.of(c);
				push(K.WORD, envFor(c));
				var r = helper("jit2_new_fn", [i32(f.id), word(top())], [I32, I64], I64, true, 1);
				set(top(), K.WORD, r);
			case B.define_class:
				// [parent, code] -> [constructor, prototype]; the code a constant
				if (code[pc - 2] != B.push_const) throw "unsupported: a class whose code is not a constant";
				if (!Std.isOfType(fn.code.consts[code[pc - 1]], Code)) throw "unsupported: a class whose code is not a constant";
				var c:Code = fn.code.consts[code[pc - 1]];
				var f = Fn.of(c);
				push(K.WORD, envFor(c));
				var r = helper("jit2_define_class", [word(top(2)), i32(f.id), i32(code[pc + 2] & 1), word(top())], [I64, I32, I32, I64], I64, true, 1);
				check(r);
				sp--;
				set(top(1), K.REF, r);
				// (a cache of `ways` entries, as getIc fills: a second shape here overwrote the next site's)
				var p = helper("jit2_get_ic", [r, str("prototype"), i32(ic(4 * ways)), i32(0)], [I64, I64, I32, I32], I64, true);
				set(top(), K.REF, p);
			case B.define_method:
				// [obj, fn] -> [obj]
				if (code[pc + 2] & 3 != 0) throw "unsupported: getters and setters";
				var r = helper("jit2_define_method", [word(top(1)), str(key(a)), word(top()), i32(code[pc + 2])], [I64, I64, I64, I32], I64, true, 1);
				check(r);
				sp--;
			case B.special_object:
				switch a {
					case 1: push(K.REF, load(fp, 0, Opt.MFrame));
					case 2: push(K.WORD, word(ntSlot));
					case 3: push(K.WORD, load(load(fp, 0, Opt.MFrame), Obj.W_HOME * 8, Opt.MField));
					case _: throw "unsupported: arguments";
				}
			case B.rest:
				var r = helper("jit2_rest", [word(argsSlot), i32(a)], [I64, I32], I64, true);
				push(K.REF, r);
			case B.get_super:
				var t = top();
				set(t, K.WORD, helper("jit2_get_super", [word(t)], [I64], I64, false));
			case B.init_ctor:
				var r = helper("jit2_init_ctor", [fp, word(argsSlot), word(ntSlot)], [I64, I64, I64], I64, true);
				check(r);
				push(K.REF, r);
			case B.set_name:
			case B.new_cell:
				var r = helper("jit2_cell", [word(a)], [I64], I64, true);
				set(a, K.REF, r);
			case B.new_cell_uninit:
				set(a, K.REF, helper("jit2_cell", [i64(HOLE)], [I64], I64, true));
			case B.close_loc:
				var r = helper("jit2_cell", [load(val[a], 0, Opt.MField)], [I64], I64, true);
				set(a, K.REF, r);
			case B.get_cell | B.get_cell_check:
				var v = load(val[a], 0, Opt.MField);
				if (op == B.get_cell_check) holeCheck(v);
				push(K.WORD, v);
			case B.put_cell_check_init | B.put_var_ref_check_init:
				throw "unsupported: derived class constructors";
			case B.put_cell | B.set_cell | B.put_cell_check:
				if (op == B.put_cell_check) holeCheck(load(val[a], 0, Opt.MField));
				storeWord(val[a], 0, top());
				if (op != B.set_cell) sp--;
			case B.get_var_ref | B.get_var_ref_check:
				var v = load(load(envOf(), a * 8, Opt.MField), 0, Opt.MField);
				if (op == B.get_var_ref_check) holeCheck(v);
				push(K.WORD, v);
			case B.put_var_ref | B.set_var_ref | B.put_var_ref_check:
				var cell = load(envOf(), a * 8, Opt.MField);
				if (op == B.put_var_ref_check) holeCheck(load(cell, 0, Opt.MField));
				storeWord(cell, 0, top());
				if (op != B.set_var_ref) sp--;
			case B.inc_var_ref:
				var cell = load(envOf(), a * 8, Opt.MField);
				push(K.WORD, load(cell, 0, Opt.MField));
				num(1);
				var t = top(1);
				set(t, K.NUM, toNumberChecked(t));
				arith(ADD, top(1), top(), 2, next, () -> {
					storeWord(load(envOf(), a * 8, Opt.MField), 0, top());
					sp--;
				});
				if (ended()) return false;
			case B.object:
				push(K.REF, helper("jit2_new_object", [], [], I64, true));
			case B.array_from:
				var r = helper("jit2_array_of", [homes(a), i32(a)], [I64, I32], I64, true, a);
				r = helper("jit2_new_array", [r], [I64], I64, true, a);
				sp -= a;
				push(K.REF, r);
			case B.insert2:
				// obj a -> a obj a
				var x = top(), y = top(1), kx = kind[x], vx = val[x];
				push(kx, vx);
				set(x, kind[y], val[y]);
				set(y, kx, vx);
			case B.insert3:
				// obj prop a -> a obj prop a
				var x = top(), y = top(1), z = top(2), kx = kind[x], vx = val[x];
				push(kx, vx);
				set(x, kind[y], val[y]);
				set(y, kind[z], val[z]);
				set(z, kx, vx);
			case B.dup1:
				// a b -> a a b
				var x = top(), y = top(1);
				push(kind[x], val[x]);
				set(x, kind[y], val[y]);
			case B.dup2:
				// a b -> a b a b
				var x = top(1), y = top();
				push(kind[x], val[x]);
				push(kind[y], val[y]);
			case B.nip1:
				// a b c -> b c
				var x = top(1), y = top();
				set(top(2), kind[x], val[x]);
				set(x, kind[y], val[y]);
				sp--;
			case B.rot3l:
				// x a b -> a b x
				var x = top(2), y = top(1), z = top(), kx = kind[x], vx = val[x];
				set(x, kind[y], val[y]);
				set(y, kind[z], val[z]);
				set(z, kx, vx);
			case B.rot3r:
				// a b x -> x a b
				var x = top(2), y = top(1), z = top(), kz = kind[z], vz = val[z];
				set(z, kind[y], val[y]);
				set(y, kind[x], val[x]);
				set(x, kz, vz);
			case B.perm4 | B.perm5:
				// obj prop a b -> a obj prop b (perm5: one more below): the value under
				// the top moved down past the others
				var n = op == B.perm4 ? 3 : 4, y = top(1), ky = kind[y], vy = val[y];
				for (k in 1...n) set(top(k), kind[top(k + 1)], val[top(k + 1)]);
				set(top(n), ky, vy);
			case B.perm3:
				// obj a b -> a obj b
				var x = top(2), y = top(1), kx = kind[x], vx = val[x];
				set(x, kind[y], val[y]);
				set(y, kx, vx);
			case B.get_field | B.get_field2 | B.get_loc_field | B.get_this_field | B.get_length | B.get_loc_length:
				var ci = op == B.get_loc_field ? code[pc + 2] : a;
				var o = switch op {
					case B.get_loc_field | B.get_loc_length: a;
					case B.get_this_field: -1;
					case _: top();
				};
				var ov = o < 0 ? thisWord() : word(o);
				// (true: on from here, in this block)
				if (!getField(ov, op == B.get_loc_length ? "length" : key(ci), op == B.get_field || op == B.get_length, next)) return false;
			case B.put_field | B.define_field:
				if (!putField(top(1), top(), a, op == B.define_field, next)) return false;
			case B.get_array_el | B.get_array_el2 | B.get_loc_array_el:
				var arr = op == B.get_loc_array_el ? a : top(1), idx = op == B.get_loc_array_el ? code[pc + 2] : top();
				if (refine(idx)) return false;
				getElem(arr, idx, op == B.get_array_el ? 2 : op == B.get_array_el2 ? 1 : 0, next);
				return false;
			case B.get_array_el3:
				// [o, k] -> [o, k, o[k]] (a compound assignment's read): the key left
				// as it is, converted by the read and again by the write (GetValue and
				// PutValue each ToPropertyKey a Reference's value: ES2024 on)
				if (refine(top())) return false;
				getElem(top(1), top(), 0, next);
				return false;
			case B.put_array_el | B.put_array_el_loc_num:
				if (op == B.put_array_el_loc_num) {
					push(kind[a], val[a]);
					push(kind[code[pc + 2]], val[code[pc + 2]]);
					num(fn.code.numConsts[code[pc + 3]]);
					if (refine(top(1))) {
						sp -= 3;
						return false;
					}
				} else if (refine(top(1))) return false;
				putElem(top(2), top(1), top(), next);
				return false;
			case B.call_constructor:
				var fnSlot = top(a + 1);
				var thisV = newThis(word(fnSlot), word(fnSlot + 1));
				if (inlining && (inl == null || nestedOk()) && inlineRoom() && inlineCtor(a, fnSlot, thisV, newAt, next)) return false;
				callJs(a, fnSlot, thisV, word(fnSlot + 1));
				ctorResult();
			case B.typeof_:
				var t = top();
				set(t, K.WORD, helper("jit2_typeof", [word(t)], [I64], I64, false));
			case B.throw_:
				throwing("jit2_throw", [word(top())], [I64]);
				return false;
			case B.is_undefined_or_null:
				var t = top(), w = word(t);
				set(t, K.BOOL, op2(Or, I32, cmp(CEq, w, i64(UNDEF)), cmp(CEq, w, i64(NULL))));
			case B.is_undefined | B.is_null:
				var t = top();
				set(t, K.BOOL, cmp(CEq, word(t), i64(op == B.is_undefined ? UNDEF : NULL)));
			case B.for_in_start:
				var t = top();
				set(t, K.WORD, helper("jit2_forin_start", [word(t)], [I64], I64, true, 1));
			case B.for_in_next:
				var r = helper("jit2_forin_next", [word(top())], [I64], I64, true);
				var done = cmp(CEq, r, i64(NULL));
				push(K.WORD, select(I64, done, i64(UNDEF), r));
				push(K.BOOL, done);
			case B.instanceof_ | B.in_:
				// (a boolean, or HOLE: an exception)
				var r = helper(op == B.in_ ? "jit2_in" : "jit2_instanceof", [word(top(1)), word(top())], [I64, I64], I64, true, 2);
				check(r);
				sp -= 2;
				push(K.BOOL, cmp(CEq, r, i64(TRUE)));
			case B.to_string:
				var t = top();
				{
					var r = helper("jit2_to_string", [word(t)], [I64], I64, true, 1);
					check(r);
					set(t, K.REF, r);
				}
			case B.catch_:
				var mark:helder.js.eval.Resolve.CatchMark = fn.code.consts[a];
				if (mark.pos == 0) throw "unsupported: iterator marks";
				push(K.MARK + mark.pos, i64(0));
			case B.nip_catch:
				// (the top kept in the innermost mark's place, the rest above it dropped)
				var m = -1;
				for (s in nloc...nloc + sp) if (K.isMark(kind[s])) m = s;
				set(m, kind[top()], val[top()]);
				sp = m + 1 - nloc;
			case B.gosub:
				push(K.RET + next, i64(0));
				goto(a);
				return false;
			case B.ret:
				var k = kind[top()];
				if (k < K.RET) throw "jit2: ret without a return address";
				sp--;
				goto(k - K.RET);
				return false;
			case B.check_ctor:
				// (a class constructor called without new: TypeError; inlined at
				// a new, new.target the function: nothing to check)
				if (ntVal >= 0) {
					pc = next;
					return true;
				}
				var bad = block(true), ok = block();
				br(cmp(CEq, word(ntSlot), i64(UNDEF)), bad, ok);
				cur = bad;
				throwing("jit2_not_ctor", [load(fp, 0, Opt.MFrame)], [I64]);
				cur = ok;

			default:
				throw "unsupported op " + B.NAMES[op] + " in " + fn.code.name;
		}
		pc = next;
		return true;
	}

	// ---- objects

	// the captured cells of a closure of c (its own locals' cells, or its
	// captured ones), as an array of words; null where none
	function envFor(c:Code):Int {
		var vars = c.closureVars == null ? [] : c.closureVars;
		if (vars.length == 0) return i64(NULL);
		for (cv in vars)
			push(K.WORD, cv.isLocal ? val[cv.isArg ? cv.varIdx : fn.code.argCount + cv.varIdx] : load(envOf(), cv.varIdx * 8, Opt.MField));
		var env = helper("jit2_array_of", [homes(vars.length), i32(vars.length)], [I64, I32], I64, true, vars.length);
		sp -= vars.length;
		return env;
	}

	// (the callee's captured cells)
	function envOf():Int return load(load(fp, 0, Opt.MFrame), Obj.W_ENV * 8, Opt.MField);

	// the stack's top n values stored home as words: the address of the first
	function homes(n:Int):Int {
		for (i in 0...n) {
			var s = top(n - 1 - i);
			store(fp, (2 + s) * 8, word(s), Opt.MFrame);
			homed[s] = kind[s] == K.WORD || kind[s] == K.REF;
		}
		return op2(Add, I64, fp, i64((2 + top(n - 1)) * 8));
	}

	function holeCheck(v:Int) {
		var bad = block(true), ok = block();
		br(cmp(CEq, v, i64(HOLE)), bad, ok);
		cur = bad;
		throwing("jit2_uninit", [], []);
		cur = ok;
	}

	function phi(ty:MTy, args:Array<Int>):Int {
		var i = ins(Phi, ty);
		i.args = Vector.fromArrayCopy(args);
		return i.id;
	}

	// a word stored in a heap object, with the write barrier: a young reference
	// into an object that is not young, over a value that was not young either
	function storeRaw(o:Int, off:Int, v:Int, numeric:Bool) {
		var prev = numeric ? -1 : load(o, off, Opt.MField);
		store(o, off, v, Opt.MField);
		if (numeric) return;
		var ys = load(rtVar("young_start"), 0, Opt.MCallOnly);
		var size = op2(Sub, I64, load(rtVar("young_end"), 0, Opt.MCallOnly), ys);
		var b1 = block(true), b2 = block(true), b3 = block(true), done = block();
		br(cmp(CULt, op2(Sub, I64, v, ys), size), b1, done);
		cur = b1;
		br(cmp(CULt, op2(Sub, I64, o, ys), size), done, b2);
		cur = b2;
		br(cmp(CULt, op2(Sub, I64, prev, ys), size), done, b3);
		cur = b3;
		call(rtHelper("hxmc_barrier_slow"), [o, op2(Add, I64, o, i64(off)), v, prev], [I64, I64, I64, I64], Void);
		jmp(done);
		cur = done;
	}

	function storeWord(o:Int, off:Int, s:Int) storeRaw(o, off, word(s), isNumK(kind[s]) || kind[s] == K.BOOL);

	// An object's property word: at offset off of o, which is the object or its
	// overflow array (then off a byte offset into it). sw is the shape word the
	// code is guarded on where o is the object and it is known (null: not known,
	// as in generic code and overflow arrays). Every inline field access of
	// compiled code goes through these two, the representation's one place.
	// (the value as fieldKind(sw, off): a double field's as a number, an int
	// field's as an int32, under the guard on sw's layout, of which the
	// representation is part: Obj.Shape)
	// (ovf: o the overflow array of an object of shape word sw)
	// (a raw field's (--raw-fields): the slot its box, a reference loaded at
	// each access, never held across a call; the double in the box, as a
	// number, NaN canonical as every raw store leaves it)
	function fieldLoad(o:Int, off:Int, sw:Null<I64>, ovf = false):Int {
		var w = load(o, off, Opt.MField);
		return switch fieldRep(sw, off, ovf) {
			case Obj.Shape.RAW: load(w, 0, Opt.MElem, F64);
			case Obj.Shape.DBL: unbox(K.NUM, w);
			case Obj.Shape.SMI: unbox(K.INT, w);
			case _: w;
		}
	}

	// (a transition to shape word ns that adds the field at off: whether raw)
	public static function rawAdds(ns:I64, off:Int):Bool
		return fieldRep(ns, off, false) == Obj.Shape.RAW;

	function fieldKind(sw:Null<I64>, off:Int, ovf = false):Int
		return switch fieldRep(sw, off, ovf) {
			case Obj.Shape.DBL | Obj.Shape.RAW: K.NUM;
			case Obj.Shape.SMI: K.INT;
			case _: K.WORD;
		}

	// (the representation of the field at off of shape word sw's objects, or
	// of their overflow arrays)
	static function fieldRep(sw:Null<I64>, off:Int, ovf:Bool):Int {
		if (!Obj.Shape.fieldReps || sw == null) return Obj.Shape.TAGGED;
		var sh = Obj.Shape.all[(sw & 0xFFFFFF).toInt()];
		var j = ovf ? (off >> 3) + sh.cap : (off >> 3) - sh.base;
		return j >= 0 && (ovf || j < sh.cap) ? sh.rep(j) : Obj.Shape.TAGGED;
	}

	// (v the word to store, of a value of kind k on the stack: the barrier
	// skipped for numbers and booleans, and for a number field's)
	// (a raw field's: v the double's bits (fieldValue's), stored into the box
	// its slot holds; no barrier: no reference stored)
	function fieldStore(o:Int, off:Int, v:Int, k:Int, sw:Null<I64>, ovf = false) {
		var r = fieldRep(sw, off, ovf);
		if (r == Obj.Shape.RAW) store(load(o, off, Opt.MField), 0, v, Opt.MElem);
		else storeRaw(o, off, v, isNumK(k) || k == K.BOOL || r != Obj.Shape.TAGGED);
	}

	// the word to store in the field at off of an object of shape word sw (null:
	// not known) for a value of kind k, raw as that kind and v as a word; where
	// it does not fit the field, to slow (emitted before anything is stored)
	function fieldValue(v:Int, k:Int, raw:Int, sw:Null<I64>, off:Int, slow:MBlock, ovf = false):Int {
		switch fieldRep(sw, off, ovf) {
			case Obj.Shape.RAW:
				// (a raw field's: the double's bits, an int's converted; NaN
				// normalized to the canonical NaN's bits, as every raw store)
				if (k == K.NUM) return select(I64, cmp(FNe, raw, raw), i64(NAN_WORD - DBL_OFF), op1(FToBits, I64, raw));
				if (k == K.INT) return op1(FToBits, I64, op1(I2F, F64, raw));
				var ok = block();
				br(cmp(CULt, v, i64(DBL_OFF)), slow, ok);
				cur = ok;
				// (a word's double is canonical: its bits less DBL_OFF)
				var d = op1(FToBits, I64, op1(I2F, F64, op1(Trunc, I32, v)));
				return select(I64, cmp(CULt, v, i64(INT_TAG)), op2(Sub, I64, v, i64(DBL_OFF)), d);
			case Obj.Shape.DBL:
				// (a double's word, an int's converted; the canonical NaN's for any NaN)
				if (k == K.NUM) return select(I64, cmp(FNe, raw, raw), i64(NAN_WORD), op2(Add, I64, op1(FToBits, I64, raw), i64(DBL_OFF)));
				if (k == K.INT) return op2(Add, I64, op1(FToBits, I64, op1(I2F, F64, raw)), i64(DBL_OFF));
				var ok = block();
				br(cmp(CULt, v, i64(DBL_OFF)), slow, ok);
				cur = ok;
				var d = op2(Add, I64, op1(FToBits, I64, op1(I2F, F64, op1(Trunc, I32, v))), i64(DBL_OFF));
				return select(I64, cmp(CULt, v, i64(INT_TAG)), v, d);
			case Obj.Shape.SMI:
				if (k == K.INT) return v;
				var ok = block();
				br(cmp(CULt, v, i64(INT_TAG)), slow, ok);
				cur = ok;
				return v;
			case _:
				return v;
		}
	}

	// (generic code's write by a cache entry icp, which it has found o's: to
	// slow where the entry's field has a representation, whose check the
	// runtime makes)
	function fieldEntryCheck(icp:Int, slow:MBlock) {
		if (!Obj.Shape.fieldReps) return;
		var ok = block();
		br(cmp(CEq, load(icp, 24, Opt.MCallOnly), i64(0)), ok, slow);
		cur = ok;
	}

	// to `obj` where w is a reference to an object (an array of words), else to `no`
	function ifObject(w:Int, obj:MBlock, no:MBlock) {
		var ref = block();
		br(cmp(CULt, op2(Sub, I64, w, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, no);
		cur = ref;
		br(cmp(CEq, load(w, -8, Opt.MConst, I32, 2), i32(Obj.T_WORDS)), obj, no);
	}


	static var strRoots:Map<String, Int> = new Map();

	// a string constant's word, from its root
	function str(name:String):Int {
		var r = strRoots.get(name);
		if (r == null) strRoots.set(name, r = root(W.str(name)));
		return load(rtRoot(r), 0, Opt.MCallOnly);
	}

	// an inline cache: words in the roots area (index), filled by the runtime on a miss
	function ic(words:Int):Int {
		// (by pc, by order in the op and by size: the same at every version of the op)
		var key = ((pc * 8 + icOrd++) << 7) + words;
		var at = fn.sites.get(key);
		if (at != null) return at;
		at = root(W.of(HOLE));
		for (_ in 1...words) root(W.of(HOLE));
		fn.sites.set(key, at);
		fn.siteCells.push(at);
		fn.siteOutcome.push(false);
		return at;
	}

	// o.key: an own property or one of a prototype's where the cache has o's
	// shape; else the runtime's, which fills the cache. The object popped where
	// replace, the value pushed, then on to next.
	function getField(ov:Int, name:String, replace:Bool, next:Int):Bool {
		if (name == "length" && facts.get(ov) == Obj.arrayRoot.word()) {
			// (a known array's)
			if (replace) sp--;
			push(K.INT, load(ov, Obj.W_LEN * 8, Opt.MField, I32, 4));
			return true;
		}
		if (name == "length" && facts.get(ov) == Obj.strShape.word()) {
			// (a known string's: hxmc's, the length the first int32)
			if (replace) sp--;
			push(K.INT, load(ov, 0, Opt.MConst, I32, 4));
			return true;
		}
		if (name == "length") {
			// (an array's and a string's length inline: no cache, which never holds them)
			var st = save();
			var ref = block(), words = block(), arr = block(), notWords = block(), isStr = block(), other = block(), done = block();
			br(cmp(CULt, op2(Sub, I64, ov, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, other);
			cur = ref;
			var t = load(ov, -8, Opt.MConst, I32, 2);
			br(cmp(CEq, t, i32(Obj.T_WORDS)), words, notWords);
			cur = words;
			br(cmp(CEq, op2(And, I32, op2(Shr, I32, load(ov, 0, Opt.MField, I32, 4), i32(24)), i32(0xFF)), i32(Obj.ARRAY)), arr, other);
			cur = arr;
			var la = load(ov, Obj.W_LEN * 8, Opt.MField, I32, 4);
			jmp(done);
			cur = notWords;
			// (hxmc's strings: type 16 or 17, the length the first int32)
			br(cmp(CEq, op2(Or, I32, t, i32(1)), i32(17)), isStr, other);
			cur = isStr;
			var ls = load(ov, 0, Opt.MConst, I32, 4);
			jmp(done);
			cur = done;
			var len = phi(I32, [la, ls]);
			if (replace) sp--;
			push(K.INT, len);
			goto(next);
			restore(st);
			cur = other;
		}
		var at = ic(4 * ways), icp = rtRoot(at);
		readSites++;
		var e0 = Mem.getI64(rootAddr(at), 0);
		if (e0 == (HOLE : I64)) emptySites++ else if (ways >= 2 && Mem.getI64(rootAddr(at + 4), 0) != (HOLE : I64)) polySites++;
		if (traceFacts && e0 != (HOLE : I64) && ways >= 2 && Mem.getI64(rootAddr(at + 4), 0) != (HOLE : I64)) {
			var d = [];
			for (k in 0...ways) {
				var ek = Mem.getI64(rootAddr(at + 4 * k), 0);
				if (ek == (HOLE : I64)) break;
				var sk = Obj.Shape.all[(ek & 0xFFFFFF).toInt()];
				d.push('${sk.layout}${sk.deprecated ? "D" : ""}@${Mem.getI32(rootAddr(at + 4 * k), 8)}h${Mem.getI64(rootAddr(at + 4 * k), 16) == 0 ? 0 : 1}');
			}
			Sys.stderr().writeString('poly ${fn.code.name} pc ${pc} ${name} ${d.join(" ")}\n');
		}
		if (specializable()) {
			// (the entry specialized on: the first, or under --graph the first
			// whose shape is not deprecated, the others' objects migrating
			// when they next miss)
			var k0 = liveEntry(at), atk = at + 4 * k0;
			var e = Mem.getI64(rootAddr(atk), 0);
			var holder = Mem.getI64(rootAddr(atk), 16);
			// (a prototype hit loads its holder from entry 0, which one way may rewrite: not specialized)
			// (a string's method, String.prototype's, where the value is known a string)
			// (an own property past the inline words: in the object's overflow array)
			var own = Obj.ownHolder(holder);
			var strProto = e == Obj.strShape.word() && facts.get(ov) == e && !own;
			if (e != (HOLE : I64) && liveShape(e) && (e != Obj.strShape.word() || strProto) && (ways < 2 ? own : k0 == 0 && Mem.getI64(rootAddr(at + 4), 0) == (HOLE : I64) || oneLayout(at, k0, own))) {
				specialized++;
				var off = Mem.getI32(rootAddr(atk), 8), epoch = Mem.getI64(rootAddr(atk), 24);
				var st = save(), slow = block(true);
				if (own) layoutTest(ov, e, slow) else shapeTest(ov, e, slow);
				var v = if (holder == 0 || holder == Obj.RAW_OWN) fieldLoad(ov, off, e) else if (own) fieldLoad(load(ov, 8, Opt.MField), off, e, true) else {
					var ok = block();
					if (facts.get(EPOCH) == epoch) jmp(ok) else
						br(cmp(CEq, load(rtRoot(Obj.epochRoot), 0, Opt.MCallOnly), i64(epoch)), ok, slow);
					cur = ok;
					// (the epoch holds until a call: only the runtime changes it)
					if (epochFacts) facts.set(EPOCH, epoch);
					var pv = fieldLoad(load(rtRoot(atk + 2), 0, Opt.MCallOnly), off, null);
					// (a method: while the epoch holds, that function, whose code a
					// call compiled to it needs not test)
					// (the holder read again from its cache entry, which collections
					// update: compiling allocates, and a raw address held across
					// that may be stale)
					var m = W.of(Mem.getI64(Ptr.ofI64(Mem.getI64(rootAddr(atk), 16)), off));
					if (Obj.isFn(m)) fnFacts.set(pv, Mem.getI64(m.ptr(), Obj.W_FN * 8));
					pv;
				}
				var fs = facts, ffs = fnFacts;
				restore(st);
				facts = fs;
				fnFacts = ffs;
				if (replace) sp--;
				push(own ? fieldKind(e, off, holder == Obj.OVF_OWN) : K.WORD, v);
				var cont = cur, st2 = save();
				restore(st);
				cur = slow;
				// (a version compiled now changes the op being compiled: kept)
				var pc0 = pc, cold0 = pcold;
				missShape = e;
				if (slow.preds.length > 0) missed(st, () -> missCall ? slowRead(ov, name, replace, next, at) : genericRead(ov, name, replace, next, at, icp, true));
				restore(st2);
				pc = pc0;
				pcold = cold0;
				cur = cont;
				return true;
			}
			if (polyRead(ov, name, replace, next, at, icp)) return true;
		}
		if (firstSite(at)) {
			var top = outer();
			secondRun(icp);
			var r = helper("jit2_get_first", [ov, str(name), i32(at), i32(mega ? Obj.megaKey(name) : 0), i32(top.fn.id), i32(top.fn.gen)],
				[I64, I64, I32, I32, I32, I32], I64, true, replace ? 1 : 0);
			check(r);
			if (replace) sp--;
			push(K.WORD, r);
			goto(next);
			return false;
		}
		genericRead(ov, name, replace, next, at, icp, false);
		return false;
	}

	// [[Construct]]'s new object: by the site's cache where f is new.target, and
	// its shape, prototype and code those cached (the instance shape known)
	var newAt = -1;

	// (values known to be a function of the code W_FN: a method read where the
	// epoch held. A value's for good: a function's code does not change)
	var fnFacts:Map<Int, I64> = new Map();

	// (an inlined method's this: the caller's value while no call ran)
	var thisVal = -1;
	var thisFact:Null<I64> = null;
	var thisLive = false;
	// (the epoch, as tested where it holds: facts' entry under no value)
	static inline var EPOCH = -2;
	var epochIn:Null<I64> = null;
	var entryVer:Ver = null;

	// (what an inlined body did, as this code's: a call or a shape changed
	// anything known of objects here)
	var calls = false;
	var transitions = false;
	var exitCalled = false;

	function afterInline(j:Jit) {
		if (j.calls) calls = true;
		if (j.transitions) transitions = true;
		if (j.calls || j.transitions || !keepFacts) clearFacts("afterInline");
	}

	inline function thisWord():Int return thisLive ? thisVal : load(fp, 8, Opt.MFrame);

	function newThis(f:Int, nt:Int):Int {
		var at = newAt = ic(5), icp = rtRoot(at);
		var isObj = block(), s1 = block(), s2 = block(), s3 = block(), miss = block(), done = block();
		br(cmp(CEq, f, nt), s1, miss);
		cur = s1;
		ifObject(f, isObj, miss);
		cur = isObj;
		br(cmp(CEq, load(f, 0, Opt.MField), load(icp, 0, Opt.MCallOnly)), s2, miss);
		cur = s2;
		br(cmp(CEq, load(f, Obj.W_FN * 8, Opt.MField), load(icp, 16, Opt.MCallOnly)), s3, miss);
		cur = s3;
		var off = op1(ZExt, I64, load(icp, 32, Opt.MCallOnly, I32, 4));
		var hit = block();
		br(cmp(CEq, fieldLoad(op2(Add, I64, f, off), 0, null), load(icp, 8, Opt.MCallOnly)), hit, miss);
		cur = hit;
		var idx = load(icp, 24, Opt.MCallOnly, I32, 4);
		jmp(done);
		cur = miss;
		var none = i32(-1);
		jmp(done);
		cur = done;
		var i = phi(I32, [idx, none]);
		// (the instance shape the cache holds now: allocated here, from the
		// nursery, where the cache still holds it and the nursery has room)
		var cw = Mem.getI64(rootAddr(at), 24);
		var s0 = inlineAlloc && !Mem.ult(cw, INT_TAG) ? Obj.Shape.all[(cw & 0xFFFFFF).toInt()] : null;
		var newFact = newFacts && !fn.unspec.exists(pc) && lz && inl == null;
		if (s0 != null && s0.base + s0.cap <= 64) {
			var bytes = (s0.base + s0.cap + 1) * 8;
			var fast = block(), slow = block(true), room = block(), join = block(), other = block(true);
			// (another shape, or the cache missed: the op generically, from a
			// region; so the new object is known to have this one)
			// (by layout: a constructor declared again caches another instance
			// shape of the same size, which this code allocates as well)
			var byLayout = layoutGuards && !s0.isProto;
			var iw = byLayout ? op2(And, I32, i, i32(0xFFFFFF)) : -1;
			var same = byLayout
				? cmp(CEq, load(op2(Add, I64, i64(Obj.Shape.layoutTable.toI64()), op2(Shl, I64, op1(ZExt, I64, iw), i64(2))), 0, Opt.MConst, I32, 4), i32(s0.layout))
				: cmp(CEq, i, i32((cw & 0xFFFFFF).toInt()));
			if (newFact) {
				br(same, room, other);
				cur = other;
				exitTo(pc, wanted(pc), true);
				cur = room;
			}
			// (references homed before both ways, read back after them: the
			// slow way collects, and what follows must not depend on the way)
			spill(0);
			if (!newFact) {
				var r0 = block();
				br(same, r0, slow);
				cur = r0;
			}
			var yp = rtVar("young_ptr"), p = load(yp, 0, Opt.MOther);
			br(cmp(CULt, op2(Sub, I64, load(rtVar("young_limit"), 0, Opt.MOther), p), i64(bytes)), slow, fast);
			cur = fast;
			store(yp, 0, op2(Add, I64, p, i64(bytes)), Opt.MOther);
			store(p, 0, i64(allocHeaders[s0.base + s0.cap]), Opt.MOther);
			var o = op2(Add, I64, p, i64(8));
			store(o, 0, byLayout ? op2(Or, I64, i64(INT_TAG | ((s0.cls << 24 : I64) & 0xFFFFFFFF)), op1(ZExt, I64, iw)) : i64(s0.word()), Opt.MField);
			jmp(join);
			cur = slow;
			var r = helper("jit2_new_this_ic", [f, nt, i32(at), i], [I64, I64, I32, I32], I64, false);
			check(r);
			jmp(join);
			cur = join;
			allocs++;
			var res = phi(I64, [o, r]);
			reload(0);
			if (newFact) facts.set(res, byLayout ? layoutFact(s0.layout) : s0.word());
			return res;
		}
		var r = helper("jit2_new_this_ic", [f, nt, i32(at), i], [I64, I64, I32, I32], I64, true);
		check(r);
		return r;
	}

	// (an object's header words as hxmc's allocation writes them, for its
	// shape's size: read from one made now, young and unmarked)
	// (made before anything compiles: a collection while compiling would move
	// objects whose addresses the code being made holds)
	static var allocHeaders:Array<I64> = null;
	// (and a raw field's box's, a type-22 array of one double: Obj.addRaw)
	static var boxHeader:I64 = 0;
	public static function initAlloc() {
		allocHeaders = [for (n in 0...65) n == 0 ? (0 : I64) : Mem.getI64(Obj.words(n).ptr(), -8)];
		if (Obj.Shape.rawFields) boxHeader = Mem.getI64(W.obj(Mem.allocArray(Obj.T_F64S, 1, 1)).ptr(), -8);
	}

	// (an object the constructor returned, else the new one: in its frame,
	// where collections updated it)
	function ctorResult() {
		var t = top(), r = val[t];
		var obj = load(op2(Add, I64, fp, i64(frameWords * 8)), 8, Opt.MFrame);
		if (kind[t] != K.WORD && kind[t] != K.REF) {
			set(t, K.WORD, obj);
			return;
		}
		var yes = block(), no = block(), done = block();
		ifObject(r, yes, no);
		cur = yes;
		jmp(done);
		cur = no;
		jmp(done);
		cur = done;
		set(t, K.WORD, phi(I64, [r, obj]));
	}

	// new F(...) with F's code inlined: the code the site's cache saw (newThis),
	// a plain constructor small enough (inlinable)
	function inlineCtor(a:Int, fnSlot:Int, thisV:Int, at:Int, next:Int):Bool {
		var w = Mem.getI64(rootAddr(at), 16);
		if (Mem.ult(w, INT_TAG)) return false;
		var fi = (w & 0xFFFFFFFF).toInt();
		if (fi < 0 || fi >= Fn.all.length || fi == fn.id) return false;
		var cf = Fn.all[fi];
		if (cf.code.isDerivedClassConstructor) return false;
		var j = new Jit(cf);
		if (!inlinable(cf, j, true)) return false;
		inlined++;
		if (inl != null) nestedInlined++;
		var f = word(fnSlot);
		var st = save(), body = block(), generic = block(true);
		// (f a function object: newThis threw otherwise)
		br(cmp(CEq, load(f, Obj.W_FN * 8, Opt.MField), i64(w)), body, generic);
		cur = body;
		var args = [for (i in 0...a) {k: kind[top(a - 1 - i)], v: val[top(a - 1 - i)]}];
		var consumed = nloc + sp - fnSlot;
		spill(consumed);
		var out = op2(Add, I64, fp, i64(frameWords * 8));
		store(out, 0, f, Opt.MFrame);
		store(out, 8, thisV, Opt.MFrame);
		j.inl = this;
		// (this the new object, with what is known of it, as for an inlined method)
		j.thisVal = thisV;
		j.thisFact = facts.get(thisV);
		j.ntVal = f;
		var r = j.inlineBody(mf, cur, out, args);
		afterInline(j);
		stackExtra = Std.int(Math.max(stackExtra, j.frameWords + j.stackExtra));
		if (r.exc != null) {
			cur = r.exc;
			raise();
		}
		var after = save();
		for (o in r.outs) {
			restore(after);
			cur = o.b;
			sp -= consumed;
			reload(0);
			push(K.WORD, o.v);
			ctorResult();
			exitTo(next, wanted(next), false, 5);
		}
		restore(after);
		cur = r.join;
		sp -= consumed;
		reload(0);
		push(r.k, r.v);
		ctorResult();
		goto(next);
		restore(st);
		cur = generic;
		callJs(a, fnSlot, thisV, word(fnSlot + 1));
		ctorResult();
		armGoto(next);
		return true;
	}

	// (a site not yet run, in code compiled again once it has)
	function firstSite(at:Int):Bool
		return firstCall && outer().lz && shapes && !outer().fn.top && !outer().region && Mem.getI64(rootAddr(at), 0) == (HOLE : I64);

	// (a run once more: the cache filled by the first, so the code from here on
	// compiled with it, as a region, when lazy exits are taken here)
	function secondRun(icp:Int) {
		if (!(lz && inl == null && lazyMode == 2) || tiers) return;
		var st = save(), again = block(true), first = block();
		br(cmp(CNe, load(icp, 0, Opt.MCallOnly), i64(HOLE)), again, first);
		cur = again;
		exitTo(pc, wanted(pc));
		restore(st);
		cur = first;
	}

	function outer():Jit {
		var j = this;
		while (j.inl != null) j = j.inl;
		return j;
	}

	// a first run's cache miss: the function, if this code is its current, due again
	static function feedback(fid:Int, gen:Int) {
		var f = Fn.all[fid];
		if (f.gen == gen && ++f.firstRuns >= firstAfter && !f.dirty && f.genRoot >= 0 && f.compiles < recompileCap) {
			feedbackRecompiles++;
			f.firstRuns = 0;
			f.dirty = true;
			Mem.setI64(rootAddr(f.genRoot), 0, f.gen + 1);
		}
	}

	@:keep @:hxmc.export("jit2_get_first")
	static function getFirst(o:I64, key:I64, ic:Int, kid:Int, fid:Int, gen:Int):I64 {
		var r = @:privateAccess Lib.getIc(o, key, ic, kid);
		feedback(fid, gen);
		return r;
	}

	@:keep @:hxmc.export("jit2_put_first")
	static function putFirst(o:I64, key:I64, v:I64, ic:Int, define:Int, fid:Int, gen:Int):I64 {
		var r = @:privateAccess Lib.putIc(o, key, v, ic, define);
		feedback(fid, gen);
		return r;
	}

	// (not where a run once learns nothing, nor where the cache is empty)
	inline function specializable():Bool return shapes && !fn.top && !fn.unspec.exists(pc) && !(osr != null && osr.generic && pc == osr.pc)
		&& !(fn.unspecBy.exists(pc) && !Obj.Shape.all[(fn.unspecBy.get(pc) & 0xFFFFFF).toInt()].deprecated);

	// where a specialized access's test fails: the op again from its own state,
	// as its generic code, compiled when first run (else here, now)
	// (a specialized access's miss: the runtime's lookup, which fills the
	// cache, rather than the generic code inline)
	public static var missCall = true;

	function slowRead(ov:Int, name:String, replace:Bool, next:Int, at:Int) {
		var r = helper("jit2_ic_read", [ov, str(name), i32(at), i32(mega ? Obj.megaKey(name) : 0)], [I64, I64, I32, I32], I64, true, replace ? 1 : 0);
		check(r);
		if (replace) sp--;
		push(K.WORD, r);
		armGoto(next);
	}

	function slowWrite(ov:Int, vv:Int, name:String, define:Bool, next:Int, at:Int) {
		var r = helper("jit2_ic_write", [ov, str(name), vv, i32(at), i32(define ? 1 : 0)], [I64, I64, I64, I32, I32], I64, true, define ? 1 : 2);
		check(r);
		sp -= define ? 1 : 2;
		armGoto(next);
	}

	function missed(st:Dynamic, generic:Void->Void) {
		// (--miss-exits under --graph: a specialized access's miss, which its
		// monomorphic cache never saw, an exit that makes the op generic,
		// rather than a generic path whose join loses what the hit knew)
		var ex = tiers && graph && missExits && lz && !baseline && !cheap && !fn.top && !fn.noSpec.exists(pc)
			&& (inl == null || inlExits && outer().lz);
		if (ex || lz && inl == null && lazyMode == 2 && !tiers) {
			restore(st);
			exitTo(pc, wanted(pc), true);
			if (ex && polyLayouts) Exit.all[Exit.all.length - 1].spec = missShape;
		} else generic();
		missShape = 0;
	}

	static var traceFacts = Sys.getEnv("JIT2_TRACE_FACTS") != null;

	function clearFacts(tag:String) {
		if (traceFacts && facts.keys().hasNext())
			Sys.stderr().writeString('clear ${tag} ${fn.code.name} pc ${pc} cold ${cur.cold} n ${Lambda.count(facts)}${inl != null ? " inl" : ""} last ${outer().lastOpt}\n');
		facts.clear();
	}

	// (own properties by layout, not shape: objects whose shapes differ only by
	// prototype, a class declared again, take the same specialized code)
	public static var layoutGuards = true;
	public static var layoutTests = 0;

	static inline function layoutFact(l:Int):I64 return ((0x4C4159 : I64) << 32) | l;

	// (--graph: a read cache's first entry whose shape is not deprecated, 0 if
	// none; an entry's shape word is never rewritten but by the last's, when
	// all are full)
	public static var polyLayouts = true;
	var missShape:I64 = 0; // (the shape word the access missed() is called for was specialized on)
	public static var oneLayouts = 0;

	// (--graph: a read whose cache has own inline properties of 2 or more live
	// layouts: their layouts tested in turn, each read at its offset, the
	// word where their representations differ; a miss as a specialized
	// read's. Nothing is known of the object's layout after it)
	public static var polyReads = 0;

	function polyRead(ov:Int, name:String, replace:Bool, next:Int, at:Int, icp:Int):Bool {
		if (!polyLayouts || !graph || !layoutGuards || ways < 2) return false;
		var es:Array<I64> = [], offs = [], ls = [];
		for (k in 0...ways) {
			var ek = Mem.getI64(rootAddr(at + 4 * k), 0);
			if (ek == (HOLE : I64)) break;
			var hk = Mem.getI64(rootAddr(at + 4 * k), 16);
			if (ek == Obj.strShape.word() || hk != 0 && hk != Obj.RAW_OWN) return false;
			var sk = Obj.Shape.all[(ek & 0xFFFFFF).toInt()];
			if (sk.deprecated) continue;
			if (sk.isProto) return false;
			var off = Mem.getI32(rootAddr(at + 4 * k), 8), i = ls.indexOf(sk.layout);
			if (i >= 0) {
				if (offs[i] != off) return false;
				continue;
			}
			es.push(ek);
			offs.push(off);
			ls.push(sk.layout);
		}
		if (es.length < 2) return false;
		var kd = fieldKind(es[0], offs[0]);
		for (j in 1...es.length) if (fieldKind(es[j], offs[j]) != kd) kd = K.WORD;
		polyReads++;
		var st = save(), slow = block(true), done = block(), isObj = block();
		ifObject(ov, isObj, slow);
		cur = isObj;
		var id = op1(ZExt, I64, op2(And, I32, load(ov, 0, Opt.MField, I32, 4), i32(0xFFFFFF)));
		var l = load(op2(Add, I64, i64(Obj.Shape.layoutTable.toI64()), op2(Shl, I64, id, i64(2))), 0, Opt.MConst, I32, 4);
		var ws = [];
		for (j in 0...es.length) {
			var hit = block(), no = block();
			br(cmp(CEq, l, i32(ls[j])), hit, no);
			cur = hit;
			// (a field's word holds its value whatever its representation, but
			// a raw field's (RAW_OWN), whose box holds its double: as a number
			// where all are numbers, else as its word, NaN canonical)
			var r = fieldRep(es[j], offs[j], false);
			if (!Obj.Shape.rawFields) ws.push(load(ov, offs[j], Opt.MField));
			else if (kd == K.NUM) ws.push(r == Obj.Shape.RAW ? fieldLoad(ov, offs[j], es[j]) : unbox(K.NUM, load(ov, offs[j], Opt.MField)));
			else ws.push(r == Obj.Shape.RAW ? box(K.NUM, fieldLoad(ov, offs[j], es[j])) : load(ov, offs[j], Opt.MField));
			jmp(done);
			cur = no;
		}
		jmp(slow);
		cur = done;
		var numPhi = kd == K.NUM && Obj.Shape.rawFields;
		var w = phi(numPhi ? F64 : I64, ws);
		var v = kd == K.WORD || numPhi ? w : unbox(kd, w);
		restore(st);
		if (replace) sp--;
		push(kd, v);
		var cont = cur, st2 = save();
		restore(st);
		cur = slow;
		var pc0 = pc, cold0 = pcold;
		missShape = 0;
		missed(st, () -> missCall ? slowRead(ov, name, replace, next, at) : genericRead(ov, name, replace, next, at, icp, true));
		restore(st2);
		pc = pc0;
		pcold = cold0;
		cur = cont;
		return true;
	}

	// (--graph: not a deprecated shape's word: code specialized on one would
	// miss on every object, migrated; the generic op refills the cache)
	function liveShape(e:I64):Bool
		return !polyLayouts || !graph || e == Obj.strShape.word() || !Obj.Shape.all[(e & 0xFFFFFF).toInt()].deprecated;

	function liveEntry(at:Int):Int {
		if (!polyLayouts || !graph || ways < 2) return 0;
		for (k in 0...ways) {
			var ek = Mem.getI64(rootAddr(at + 4 * k), 0);
			if (ek == (HOLE : I64)) break;
			if (ek == Obj.strShape.word() || !Obj.Shape.all[(ek & 0xFFFFFF).toInt()].deprecated) return k;
		}
		return 0;
	}

	// (entry k0 the only one of a read cache but for deprecated shapes' or own
	// properties' at k0's offset of shapes with its layout: one test of k0's
	// covers them (a layout's, for an own property); a prototype hit's holder
	// is read from its entry, so not the last's, which others may rewrite)
	function oneLayout(at:Int, k0:Int, own:Bool):Bool {
		if (!polyLayouts || !graph) return false;
		if (!own && k0 == ways - 1) return false;
		var e = Mem.getI64(rootAddr(at + 4 * k0), 0);
		var s0 = Obj.Shape.all[(e & 0xFFFFFF).toInt()];
		var off = Mem.getI32(rootAddr(at + 4 * k0), 8), h0 = Mem.getI64(rootAddr(at + 4 * k0), 16);
		var others = false;
		for (k in 0...ways) {
			if (k == k0) continue;
			var ek = Mem.getI64(rootAddr(at + 4 * k), 0);
			if (ek == (HOLE : I64)) break;
			if (ek == Obj.strShape.word()) return false;
			var sk = Obj.Shape.all[(ek & 0xFFFFFF).toInt()];
			if (sk.deprecated) continue;
			if (!own || !layoutGuards || s0.isProto || sk.isProto || sk.layout != s0.layout
				|| Mem.getI32(rootAddr(at + 4 * k), 8) != off || Mem.getI64(rootAddr(at + 4 * k), 16) != h0) return false;
			others = true;
		}
		if (k0 > 0 || others) oneLayouts++;
		return true;
	}

	// to `fail` unless ov is an object whose shape has the layout of shape word
	// sw's (a prototype's layout is its own: then its shape)
	function layoutTest(ov:Int, sw:I64, fail:MBlock) {
		var sh = Obj.Shape.all[(sw & 0xFFFFFF).toInt()];
		if (!layoutGuards || sh.isProto) return shapeTest(ov, sw, fail);
		var lf = layoutFact(sh.layout);
		if (facts.get(ov) == sw || facts.get(ov) == lf) return;
		var isObj = block(), ok = block();
		ifObject(ov, isObj, fail);
		cur = isObj;
		var id = op1(ZExt, I64, op2(And, I32, load(ov, 0, Opt.MField, I32, 4), i32(0xFFFFFF)));
		var l = load(op2(Add, I64, i64(Obj.Shape.layoutTable.toI64()), op2(Shl, I64, id, i64(2))), 0, Opt.MConst, I32, 4);
		br(cmp(CEq, l, i32(sh.layout)), ok, fail);
		cur = ok;
		layoutTests++;
		if (traceFacts) Sys.stderr().writeString('ltest ${fn.code.name} pc ${pc} v ${ov} last ${outer().lastOpt}\n');
		facts.set(ov, lf);
	}

	// to `fail` unless ov is an object of shape word sw (nothing where known to be)
	function shapeTest(ov:Int, sw:I64, fail:MBlock) {
		if (facts.get(ov) == sw) return;
		var isObj = block(), ok = block();
		ifObject(ov, isObj, fail);
		cur = isObj;
		br(cmp(CEq, load(ov, 0, Opt.MField), i64(sw)), ok, fail);
		cur = ok;
		facts.set(ov, sw);
	}

	// a property read by the cache (lazily: its continuation compiled when first run)
	function genericRead(ov:Int, name:String, replace:Bool, next:Int, at:Int, icp:Int, lazily:Bool) {
		var slow = block(true), hit = block(), own = block(), proto = block(), proto2 = block(), isObj = block(), same = block();
		var st = save();
		// (an object's shape word; a string's, String.prototype's sentinel)
		var ref = block(), notWords = block(), strRecv = block(), lookup = block();
		br(cmp(CULt, op2(Sub, I64, ov, i64(UNDEF + 1)), i64(((1 : I64) << 48) - UNDEF - 1)), ref, slow);
		cur = ref;
		var t = load(ov, -8, Opt.MConst, I32, 2);
		br(cmp(CEq, t, i32(Obj.T_WORDS)), isObj, notWords);
		cur = notWords;
		br(cmp(CEq, op2(Or, I32, t, i32(1)), i32(17)), strRecv, slow);
		cur = isObj;
		var sw1 = load(ov, 0, Opt.MField);
		jmp(lookup);
		cur = strRecv;
		var sw2 = i64(Obj.strShape.word());
		jmp(lookup);
		cur = lookup;
		// (the entries in order: a hit's entry where they meet)
		var sw = phi(I64, [sw1, sw2]), entries = [];
		var inl = probe < ways ? probe : ways, kid = mega ? Obj.megaKey(name) : 0;
		if (inl > 0) {
			// (probe entries inline; the others and the megamorphic cache by a
			// runtime probe that neither allocates nor throws: an entry or 0)
			for (k in 0...inl) {
				entries.push(k == 0 ? icp : rtRoot(at + 4 * k));
				var miss = block(k == inl - 1);
				br(cmp(CEq, sw, load(entries[k], 0, Opt.MCallOnly)), same, miss);
				cur = miss;
			}
			var found = block();
			store(rtVar("sp"), 0, op2(Add, I64, fp, i64(frameWords * 8)), Opt.MOther);
			var pe = call(rtHelper("jit2_ic_probe"), [i32(at), sw, i32(kid), i32(inl)], [I32, I64, I32, I32], I64);
			br(cmp(CNe, pe, i64(0)), found, slow);
			cur = found;
			jmp(same);
			entries.push(pe);
		} else for (k in 0...ways) {
			var miss = k == ways - 1 && !mega ? slow : block();
			entries.push(k == 0 ? icp : rtRoot(at + 4 * k));
			br(cmp(CEq, sw, load(entries[k], 0, Opt.MCallOnly)), same, miss);
			cur = miss;
		}
		if (kid != 0 && inl == 0) {
			// (the megamorphic cache's entry for the shape and key)
			var keyOk = block();
			var h = op2(Shr, I32, op2(Add, I32, op2(Mul, I32, op1(Trunc, I32, sw), i32(0x9E3779B1)), i32(kid * 0x85EBCA77)), i32(22));
			var me = op2(Add, I64, rtRoot(Obj.megaRoot), op2(Shl, I64, op1(ZExt, I64, h), i64(5)));
			br(cmp(CEq, load(me, 12, Opt.MCallOnly, I32, 4), i32(Obj.KEY_TAG | kid)), keyOk, slow);
			cur = keyOk;
			entries.push(me);
			br(cmp(CEq, sw, load(me, 0, Opt.MCallOnly)), same, slow);
		}
		cur = same;
		var e = entries.length == 1 ? icp : phi(I64, entries);
		var holder = load(e, 16, Opt.MCallOnly);
		var off = op1(SExt, I64, load(e, 8, Opt.MCallOnly, I32, 4));
		br(cmp(CEq, holder, i64(0)), own, proto);
		cur = own;
		var v1 = fieldLoad(op2(Add, I64, ov, off), 0, null);
		jmp(hit);
		cur = proto;
		var v3 = -1;
		if (Obj.Shape.rawFields) {
			// (RAW_OWN, an own raw field of the entry's shape: its box's double,
			// as a word, NaN canonical)
			var raw = block(), proto1 = block();
			br(cmp(CEq, holder, i64(Obj.RAW_OWN)), raw, proto1);
			cur = raw;
			v3 = box(K.NUM, load(load(op2(Add, I64, ov, off), 0, Opt.MField), 0, Opt.MElem, F64));
			jmp(hit);
			cur = proto1;
		}
		br(cmp(CEq, load(e, 24, Opt.MCallOnly), load(rtRoot(Obj.epochRoot), 0, Opt.MCallOnly)), proto2, slow);
		cur = proto2;
		// (OVF_OWN's entries fail the epoch test: compiled only where specialized)
		var v2 = fieldLoad(op2(Add, I64, holder, off), 0, null);
		jmp(hit);
		cur = hit;
		var v = phi(I64, v3 < 0 ? [v1, v2] : [v1, v3, v2]);
		if (replace) sp--;
		push(K.WORD, v);
		if (lazily) armGoto(next) else goto(next);
		restore(st);
		cur = slow;
		var r = helper("jit2_get_ic", [ov, str(name), i32(at), i32(kid)], [I64, I64, I32, I32], I64, true, replace ? 1 : 0);
		check(r);
		if (replace) sp--;
		push(K.WORD, r);
		if (lazily) armGoto(next) else goto(next);
	}

	// o.key = v (define: o kept, a literal's field): where the cache has o's shape,
	// stored at the offset it has (after the new shape where it adds the property)
	function putField(oS:Int, vS:Int, ci:Int, define:Bool, next:Int):Bool {
		var at = ic(4), icp = rtRoot(at);
		var name = key(ci);
		var ov = word(oS), vv = word(vS), vk = kind[vS], vr = val[vS];
		if (Mem.getI64(rootAddr(at), 0) == (HOLE : I64)) emptySites++;
		if (specializable()) {
			var e = Mem.getI64(rootAddr(at), 0);
			if (e != (HOLE : I64) && liveShape(e)) {
				specialized++;
				var off = Mem.getI32(rootAddr(at), 8), ns = Mem.getI64(rootAddr(at), 16);
				var st = save(), slow = block(true);
				var ovfOwn = ns == Obj.OVF_OWN, post = null;
				if (ns == 0 || ovfOwn) layoutTest(ov, e, slow) else shapeTest(ov, e, slow);
				if (ovfOwn) fieldStore(load(ov, 8, Opt.MField), off, fieldValue(vv, vk, vr, e, off, slow, true), vk, e, true) else {
				// (the value as the field holds it, in the shape the object has after)
				var fv = fieldValue(vv, vk, vr, ns != 0 ? ns : e, off, slow);
				if (ns != 0 && rawAdds(ns, off)) {
					// (a transition adding a raw field: its box allocated by the
					// runtime, which collects: references homed and read back)
					var keep = define ? 1 : 2;
					// (as any transition: shapes known through other values no
					// longer are; this object's is ns, carried to its value read back)
					transitions = true;
					clearFacts("rawAdd");
					facts.set(ov, ns);
					if (!inlineAlloc) helper("jit2_raw_add", [ov, i64(ns), i32(off), fv], [I64, I64, I32, I64], I64, true, keep) else {
						// (the box from the nursery where it has room: its header as
						// hxmc writes it, the double, the slot (the barrier: a
						// reference stored), then the header; else the runtime's;
						// references homed before both ways, read back after them)
						spill(keep);
						var tl = thisLive, tv = thisVal;
						// (the barrier's call and the runtime's way change no shape
						// but this object's and no epoch: what is known of shapes
						// holds across both)
						var kf = facts.copy(), kff = fnFacts.copy();
						var yp = rtVar("young_ptr"), p = load(yp, 0, Opt.MOther);
						var fast = block(), slowA = block(true), join = block();
						br(cmp(CULt, op2(Sub, I64, load(rtVar("young_limit"), 0, Opt.MOther), p), i64(16)), slowA, fast);
						cur = fast;
						store(yp, 0, op2(Add, I64, p, i64(16)), Opt.MOther);
						store(p, 0, i64(boxHeader), Opt.MOther);
						var b = op2(Add, I64, p, i64(8));
						store(b, 0, fv, Opt.MElem);
						storeRaw(ov, off, b, false);
						store(ov, 0, i64(ns), Opt.MField);
						jmp(join);
						cur = slowA;
						helper("jit2_raw_add", [ov, i64(ns), i32(off), fv], [I64, I64, I32, I64], I64, false);
						jmp(join);
						cur = join;
						facts = kf;
						fnFacts = kff;
						allocs++;
						reload(keep);
						if (tl) {
							// (this, where it was known: read back from the frame,
							// where a collection updated it, with what was known)
							var tf = facts.get(tv);
							thisVal = load(fp, 8, Opt.MFrame);
							thisLive = true;
							if (tf != null) facts.set(thisVal, tf);
						}
					}
					// (the stack as read back after the call, not as before it)
					post = save();
				} else {
				if (ns != 0) {
					// (a transition: whatever else was known of shapes, through other
					// values that may be this object, no longer is)
					store(ov, 0, i64(ns), Opt.MField);
					transitions = true;
					clearFacts("L4483");
					facts.set(ov, ns);
				}
				fieldStore(ov, off, fv, vk, ns != 0 ? ns : e);
				}
				}
				var fs = facts, ffs = fnFacts;
				restore(post != null ? post : st);
				facts = fs;
				fnFacts = ffs;
				sp -= define ? 1 : 2;
				var cont = cur, st2 = save();
				restore(st);
				cur = slow;
				// (a version compiled now changes the op being compiled: kept)
				var pc0 = pc, cold0 = pcold;
				missShape = e;
				if (slow.preds.length > 0) missed(st, () -> missCall ? slowWrite(ov, vv, name, define, next, at) : genericWrite(ov, vv, vk, vr, name, define, next, at, icp, true));
				restore(st2);
				pc = pc0;
				pcold = cold0;
				cur = cont;
				return true;
			}
		}
		if (firstSite(at)) {
			var top = outer();
			secondRun(icp);
			var r = helper("jit2_put_first", [ov, str(name), vv, i32(at), i32(define ? 1 : 0), i32(top.fn.id), i32(top.fn.gen)],
				[I64, I64, I64, I32, I32, I32, I32], I64, true, define ? 1 : 2);
			check(r);
			sp -= define ? 1 : 2;
			goto(next);
			return false;
		}
		genericWrite(ov, vv, vk, vr, name, define, next, at, icp, false);
		return false;
	}

	function genericWrite(ov:Int, vv:Int, vk:Int, vr:Int, name:String, define:Bool, next:Int, at:Int, icp:Int, lazily:Bool) {
		var slow = block(true), isObj = block(), same = block(), add = block(), put = block();
		var st = save();
		ifObject(ov, isObj, slow);
		cur = isObj;
		br(cmp(CEq, load(ov, 0, Opt.MField), load(icp, 0, Opt.MCallOnly)), same, slow);
		cur = same;
		fieldEntryCheck(icp, slow);
		var ns = load(icp, 16, Opt.MCallOnly);
		br(cmp(CEq, ns, i64(0)), put, add);
		cur = add;
		// (OVF_OWN: a property there, in the object's overflow array)
		var trans = block(), ovf = block(), done = block();
		br(cmp(CEq, ns, i64(Obj.OVF_OWN)), ovf, trans);
		cur = ovf;
		var offO = op1(SExt, I64, load(icp, 8, Opt.MCallOnly, I32, 4));
		fieldStore(op2(Add, I64, load(ov, 8, Opt.MField), offO), 0, vv, vk, null);
		jmp(done);
		cur = trans;
		store(ov, 0, ns, Opt.MField);
		transitions = true;
		clearFacts("L4540");
		jmp(put);
		cur = put;
		var off = op1(SExt, I64, load(icp, 8, Opt.MCallOnly, I32, 4));
		fieldStore(op2(Add, I64, ov, off), 0, vv, vk, null);
		jmp(done);
		cur = done;
		clearFacts("L4547");
		sp -= define ? 1 : 2;
		if (lazily) armGoto(next) else goto(next);
		restore(st);
		cur = slow;
		var r = helper("jit2_put_ic", [ov, str(name), vv, i32(at), i32(define ? 1 : 0)], [I64, I64, I64, I32, I32], I64, true, define ? 1 : 2);
		check(r);
		sp -= define ? 1 : 2;
		if (lazily) armGoto(next) else goto(next);
	}

	// arr[idx] (mode 2: both popped; 1: idx popped; 0: neither, locals): an
	// array's element in its length and no hole, else the runtime's
	// (--miss-exits: the cell recording that the op at pc took a slow path
	// (pseudo-slot k: one per kind of miss), or -1 where that path is
	// compiled: taken already, or no exit possible here)
	function missCell(k:Int):Int {
		if (!missExits || !tiers || !lz || baseline || cheap || fn.top || fn.noSpec.exists(pc) || inl != null && !(inlExits && outer().lz)) return -1;
		var c = outcomeCell(k);
		return Mem.getI64(rootAddr(c), 0) == (HOLE : I64) ? c : -1;
	}

	// (--dbl-arrays: an element site's cell, where exits are possible: bit 2
	// it met a double array, bit 1 a double-only compile met another; the
	// cell's bits as compiled with, -1 none)
	function dblCell(k:Int):Int return dblLearns() ? outcomeCell(k) : -1;

	// (whether exits here learn into cells: tiers, the optimizing tier, miss
	// exits; elsewhere an exit does not record its cell, and one taken again
	// would only exit again)
	function dblLearns():Bool
		return Obj.dblArrays && missExits && tiers && lz && !baseline && !cheap && !fn.top && !fn.noSpec.exists(pc) && !(inl != null && !(inlExits && outer().lz));

	// (--dbl-arrays: an array local of loop a its entry does not prove: one
	// its element ops met as a double array, or met there as a new one)
	function unproved(a:{head:Int, sites:Map<Int, Array<Int>>}, l:Int):Bool {
		if (!Obj.dblArrays) return false;
		var c = fn.sites.get(-1 - (a.head * 1024 + 512 + (l & 511)));
		return c != null && cellBits(c) & 4 != 0 || metDbl(a.sites.get(l));
	}

	// (whether an element op at one of these pcs met a double array)
	function metDbl(pcs:Null<Array<Int>>):Bool {
		if (pcs != null) for (p in pcs) for (k in [1018, 1019]) {
			var at = fn.sites.get(-1 - (p * 1024 + k));
			if (at != null && cellBits(at) & 2 != 0) return true;
		}
		return false;
	}

	inline function cellBits(c:Int):Int return Mem.getI64(rootAddr(c), 0).toInt() & 7;

	// (a double array's element i, in its length (packed: no hole); the
	// storage hxmc's type 22, never read as words)
	function dblLoad(av:Int, iv:Int):Int {
		// (the operands first: an instruction goes where it is made)
		var base = load(av, Obj.W_ELEMS * 8, Opt.MField), ix = op1(ZExt, I64, iv);
		var el = ins(Load, F64);
		el.a = base;
		el.b = ix;
		el.imm2 = 8;
		el.size = 8;
		el.mem = Opt.MElem;
		return el.id;
	}

	function getElem(arrS:Int, idxS:Int, mode:Int, next:Int) {
		var av = word(arrS), slow = block(true), st = save();
		var mc = kind[idxS] == K.INT ? missCell(1021) : -1;
		var dc = kind[idxS] == K.INT ? dblCell(1019) : -1, seen = dc >= 0 ? cellBits(dc) : 0;
		if (seen & 2 != 0 && seen & 1 == 0) {
			// (only double arrays met: the element as a number; any other array
			// exits, and the site is compiled for both)
			var iv = val[idxS], inLen = block(), miss = slow;
			shapeTest(av, Obj.arrayDblRoot.word(), miss);
			br(cmp(CULt, iv, load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), inLen, miss);
			cur = inLen;
			var f = dblLoad(av, iv);
			sp -= mode;
			push(K.NUM, f);
			goto(next);
			restore(st);
			cur = miss;
			exitTo(pc, wanted(pc), false, 0, dc, 1);
			return;
		}
		if (kind[idxS] == K.INT) {
			var inLen = block(), hit = block();
			var iv = val[idxS];
			// (an array: its shape, a fact once tested)
			var notWords = seen & 2 != 0 ? block(true) : slow;
			shapeTest(av, Obj.arrayRoot.word(), notWords);
			br(cmp(CULt, iv, load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), inLen, slow);
			cur = inLen;
			var base = load(av, Obj.W_ELEMS * 8, Opt.MField), ix = op1(ZExt, I64, iv);
			var el = ins(Load, I64);
			el.a = base;
			el.b = ix;
			el.imm2 = 8;
			el.size = 8;
			el.mem = Opt.MElem;
			br(cmp(CNe, el.id, i64(HOLE)), hit, slow);
			cur = hit;
			sp -= mode;
			push(K.WORD, el.id);
			goto(next);
			restore(st);
			if (seen & 2 != 0) {
				// (both kinds met: a double array's element boxed, NaN canonical)
				cur = notWords;
				var dIn = block();
				shapeTest(av, Obj.arrayDblRoot.word(), slow);
				br(cmp(CULt, iv, load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), dIn, slow);
				cur = dIn;
				var w = box(K.NUM, dblLoad(av, iv));
				sp -= mode;
				push(K.WORD, w);
				goto(next);
				restore(st);
			}
		} else jmp(slow);
		cur = slow;
		if (dc >= 0 && seen & 2 == 0) {
			// (a double array not met yet: learned by an exit)
			var obj = block(true), isD = block(true), notD = block(true);
			ifObject(av, obj, notD);
			cur = obj;
			br(cmp(CEq, load(av, 0, Opt.MField), i64(Obj.arrayDblRoot.word())), isD, notD);
			cur = isD;
			exitTo(pc, wanted(pc), false, 0, dc, 2);
			cur = notD;
		}
		if (mc >= 0) {
			exitTo(pc, wanted(pc), false, 0, mc);
			return;
		}
		var r = helper("jit2_get_elem", [av, word(idxS)], [I64, I64], I64, true, mode);
		check(r);
		sp -= mode;
		push(K.WORD, r);
		goto(next);
	}

	// arr[idx] = v, the three popped: in an array's length, or at its end where its
	// storage has room; else the runtime's
	function putElem(arrS:Int, idxS:Int, vS:Int, next:Int) {
		var av = word(arrS), numeric = isNumK(kind[vS]) || kind[vS] == K.BOOL;
		var slow = block(true), st = save();
		// (--dbl-arrays: a number into a double array, where the site met one,
		// tested first; met by an exit otherwise)
		var dc = kind[idxS] == K.INT && isNumK(kind[vS]) ? dblCell(1018) : -1, seen = dc >= 0 ? cellBits(dc) : 0;
		// (the value's word: boxed on the paths that store one)
		var vv0 = seen & 2 == 0 ? word(vS) : -1;
		var notDbl = slow;
		if (seen & 2 != 0) {
			notDbl = block();
			dblStore(av, val[idxS], kind[vS], val[vS], notDbl, slow, next);
			restore(st);
			cur = notDbl;
		}
		if (kind[idxS] == K.INT) {
			var vv = vv0 >= 0 ? vv0 : word(vS);
			var inLen = block(), atEnd = block(), room = block(), put = block();
			var iv = val[idxS];
			shapeTest(av, Obj.arrayRoot.word(), slow);
			var len = load(av, Obj.W_LEN * 8, Opt.MField, I32, 4);
			var elems = load(av, Obj.W_ELEMS * 8, Opt.MField);
			br(cmp(CULt, iv, len), put, atEnd);
			cur = atEnd;
			br(cmp(CEq, iv, len), room, slow);
			cur = room;
			br(cmp(CULt, iv, load(elems, -4, Opt.MHdr, I32, 4)), inLen, slow);
			cur = inLen;
			store(av, Obj.W_LEN * 8, op2(Add, I32, len, i32(1)), Opt.MField, 4);
			jmp(put);
			cur = put;
			storeRaw(op2(Add, I64, elems, op2(Shl, I64, op1(ZExt, I64, iv), i64(3))), 0, vv, numeric);
			sp -= 3;
			goto(next);
			restore(st);
		} else jmp(slow);
		cur = slow;
		if (dc >= 0 && seen & 2 == 0) {
			// (a double array not met yet: stored into here, cold, and recorded
			// for the next compile, which tests it first; no exit, none needed)
			var isD = block(true), notD = block(true);
			ifObject(av, isD, notD);
			cur = isD;
			var c = rtRoot(dc);
			store(c, 0, op2(Or, I64, load(c, 0, Opt.MCallOnly), i64(INT_TAG | 2)), Opt.MOther);
			dblStore(av, val[idxS], kind[vS], val[vS], notD, notD, next);
			restore(st);
			cur = notD;
		}
		var r = helper("jit2_put_elem", [av, word(idxS), vv0 >= 0 ? vv0 : word(vS)], [I64, I64, I64], I64, true, 3);
		check(r);
		sp -= 3;
		goto(next);
	}

	// (a number of kind vk, value v, stored in a double array's element iv: in
	// its length, or at its end where the storage has room; NaN normalized,
	// as every store into raw storage; no barrier: no reference stored)
	function dblStore(av:Int, iv:Int, vk:Int, v:Int, notDbl:MBlock, slow:MBlock, next:Int) {
		var inLen = block(), atEnd = block(), room = block(), put = block();
		shapeTest(av, Obj.arrayDblRoot.word(), notDbl);
		var len = load(av, Obj.W_LEN * 8, Opt.MField, I32, 4);
		var elems = load(av, Obj.W_ELEMS * 8, Opt.MField);
		br(cmp(CULt, iv, len), put, atEnd);
		cur = atEnd;
		br(cmp(CEq, iv, len), room, slow);
		cur = room;
		br(cmp(CULt, iv, load(elems, -4, Opt.MHdr, I32, 4)), inLen, slow);
		cur = inLen;
		store(av, Obj.W_LEN * 8, op2(Add, I32, len, i32(1)), Opt.MField, 4);
		jmp(put);
		cur = put;
		var bits = vk == K.INT ? op1(FToBits, I64, op1(I2F, F64, v))
			: select(I64, cmp(FNe, v, v), i64(NAN_WORD - DBL_OFF), op1(FToBits, I64, v));
		store(op2(Add, I64, elems, op2(Shl, I64, op1(ZExt, I64, iv), i64(3))), 0, bits, Opt.MElem);
		sp -= 3;
		goto(next);
	}

	// (the top of the stack put in local l)
	function putLoc(l:Int) {
		var t = top();
		set(l, kind[t], val[t]);
		sp--;
	}

	function uninitCheck(l:Int):Bool {
		if (kind[l] != K.WORD) return true;
		var bad = block(true), ok = block();
		br(cmp(CEq, val[l], i64(HOLE)), bad, ok);
		cur = bad;
		throwing("jit2_uninit", [], []);
		cur = ok;
		return true;
	}

	// a WORD tested as a condition: true, false, else as a number (refine) or by the runtime
	function refineBool(s:Int):Bool {
		if (nvers + 2 > budget || baseline && baseGeneric) return false;
		if (cheap) {
			var list = vers.get(pc);
			if (list != null && list.length >= vcap) return false;
		}
		var w = val[s];
		split(cmp(CEq, op2(Or, I64, w, i64(1)), i64(TRUE)), isBool -> {
			if (isBool) set(s, K.BOOL, cmp(CEq, w, i64(TRUE)));
			else set(s, K.REF, w);
			goto(pc, true);
		});
		return true;
	}

	function branch(c:Int, jumpIf:Bool, target:Int, next:Int) {
		split(c, t -> goto(t == jumpIf ? target : next));
	}

	// a comparison of slots a and b, the operands popped (pop), then a branch
	function compare(kindOp:Int, a:Int, b:Int, pop:Int, jumpIf:Bool, target:Int, next:Int) {
		var o = [LT, LE, GT, GE, SEQ, SNE][kindOp];
		// (a local below an int32 where it holds: it can take 1 more. a < b, a <= c
		// for a constant c below the maximum, b > a)
		var lo = -1;
		if (policy != 0 && pop < 2 && kind[a] == K.INT && kind[b] == K.INT) {
			var cb = constOf(val[b]);
			if (o == LT || (o == LE && cb != null && cb < 0x7FFFFFFF)) lo = a;
			else if (o == GT && pop == 0) lo = b;
		}
		var k = () -> {
			var c = truth(top());
			sp--;
			split(c, t -> {
				if (t && lo >= 0) idx[lo] = true;
				goto(t == jumpIf ? target : next);
			});
		};
		arith(o, a, b, pop, next, k);
	}

	// ---- globals: a cell per name in the roots area
	public static var globals:Map<String, Int> = new Map();

	public static function global(name:String):Int {
		var r = globals.get(name);
		if (r == null) globals.set(name, r = root(W.of(HOLE)));
		return r;
	}

	function declare(d:GlobalDecl) {
		for (i in 0...d.names.length) {
			var cell = global(d.names[i]);
			switch d.kinds[i] {
				case 1:
					var f = Fn.of(fn.code.consts[d.pool[i]]);
					Mem.setI64(rootAddr(cell), 0, Obj.newFn(Lib.sym("jit2_lazy"), f.id, special(NULL)).bits());
				case 0:
					if (Mem.getI64(rootAddr(cell), 0) == (HOLE : I64)) Mem.setI64(rootAddr(cell), 0, UNDEF);
				case _:
			}
		}
	}
}
