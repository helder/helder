/*
 * A function while it is compiled, after QuickJS's JSFunctionDef, JSVarDef,
 * JSVarScope, JSClosureVar and BlockEnv (quickjs.c), and the bytecode it
 * becomes (JSFunctionBytecode).
 *
 * QuickJS Javascript Engine
 *
 * Copyright (c) 2017-2025 Fabrice Bellard
 * Copyright (c) 2017-2025 Charlie Gordon
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
package helder.js.eval;

class CodeUninit {
	public function new() {}
}

class VarKind {
	public static inline var NORMAL = 0;
	// (a function declared in a block: lexical)
	public static inline var FUNCTION_DECL = 1;
	public static inline var NEW_FUNCTION_DECL = 9;
	public static inline var CATCH = 2;
	// (a function expression's own name)
	public static inline var FUNCTION_NAME = 3;
	public static inline var PRIVATE_FIELD = 4;
	public static inline var PRIVATE_METHOD = 5;
	public static inline var PRIVATE_GETTER = 6;
	public static inline var PRIVATE_SETTER = 7;
	public static inline var PRIVATE_GETTER_SETTER = 8;
}

class VarDef {
	public var name:String;
	// (0: a function's own, `var` and what the compiler adds)
	public var scopeLevel = 0;
	// the next variable of the same or an enclosing scope; for a `var`, the
	// scope it was declared in
	public var scopeNext = -1;
	public var isConst = false;
	public var isLexical = false;
	public var isCaptured = false;
	public var isStaticPrivate = false;
	public var kind = VarKind.NORMAL;
	// (a function declaration's place in the constants: made where its scope is entered)
	public var funcPoolIdx = -1;
	public function new(name:String) this.name = name;
}

// A declaration of global code that is not a local: a script's var,
// function and lexical names, a sloppy eval's vars and functions (made on
// the global object, the caller's variable object or a variable of the
// caller when it runs: Run.instantiate, after QuickJS's js_closure2 and
// instantiate_hoisted_definitions).
class GlobalVar {
	public var name:String;
	public var isLexical = false;
	public var isConst = false;
	public var funcPoolIdx = -1;
	public var scopeLevel = 0;
	// (declared by a block's function alone: FunctionDef.hoisted)
	public var hoisted = false;
	public function new(name:String) this.name = name;
}

// (what Run.instantiate is given)
class GlobalDecl {
	public var names:Array<String>;
	// (0 a var, 1 a function, 2 a let or class, 3 a const)
	public var kinds:Array<Int>;
	public var pool:Array<Int>;
	public var isEval:Bool;
	public function new(names:Array<String>, kinds:Array<Int>, pool:Array<Int>, isEval:Bool) {
		this.names = names;
		this.kinds = kinds;
		this.pool = pool;
		this.isEval = isEval;
	}
}

// What a direct eval at one place of a function sees of it (QuickJS's
// add_closure_variables from the caller's vardefs): its variables in
// scope there, innermost first, then its arguments and own variables,
// then its closure variables; each a local cell or a closure variable.
class EvalScope {
	public var names:Array<String>;
	public var isConst:Array<Bool>;
	public var isLexical:Array<Bool>;
	public var kinds:Array<Int>;
	// (>= 0 a local's slot, else -1 - the closure variable's index)
	public var sources:Array<Int>;
	public var strict:Bool;
	public var newTargetAllowed:Bool;
	public var superCallAllowed:Bool;
	public var superAllowed:Bool;
	public var argumentsAllowed:Bool;
	public var inWith:Bool;
	// (in a function's parameter expressions: no var arguments there)
	public var inParameters = false;
	public function new() {}
}

// A module's requests, imports and exports, as its source declares them
// (QuickJS's JSModuleDef entries): Modules links them.
typedef ImportEntry = {local:String, name:String, request:Int};
typedef ExportEntry = {local:String, name:String};
typedef IndirectExport = {name:String, imported:String, request:Int};

class ModuleDef {
	public var requests:Array<String> = [];
	// (an import's name "*": the module's namespace)
	public var imports:Array<ImportEntry> = [];
	public var exports:Array<ExportEntry> = [];
	public var indirect:Array<IndirectExport> = [];
	public var stars:Array<Int> = [];
	public function new() {}

	// (linking drops its lists, it changes none)
	public function copy():ModuleDef {
		var d = new ModuleDef();
		d.requests = requests;
		d.imports = imports;
		d.exports = exports;
		d.indirect = indirect;
		d.stars = stars;
		return d;
	}

	public function request(spec:String):Int {
		var i = requests.indexOf(spec);
		if (i >= 0) return i;
		requests.push(spec);
		return requests.length - 1;
	}
}

class Scope {
	public var parent:Int;
	public var first:Int;
	public function new(parent:Int, first:Int) {
		this.parent = parent;
		this.first = first;
	}
}

// A variable of an enclosing function: where the function that makes the
// closure finds it (its own local or argument, or one of its own closure
// variables).
class ClosureVar {
	public var isLocal:Bool;
	public var isArg:Bool;
	public var isConst:Bool;
	public var isLexical:Bool;
	public var kind:Int;
	public var varIdx:Int;
	public var name:String;
	public function new(isLocal:Bool, isArg:Bool, varIdx:Int, name:String, isConst:Bool, isLexical:Bool, kind:Int) {
		this.isLocal = isLocal;
		this.isArg = isArg;
		this.varIdx = varIdx;
		this.name = name;
		this.isConst = isConst;
		this.isLexical = isLexical;
		this.kind = kind;
	}
}

// What break, continue and return leave on their way out: a statement with a
// label, a loop, a switch, a try with a finally.
class BlockEnv {
	public var prev:BlockEnv;
	public var labelName:String = null;
	public var labelBreak = -1;
	public var labelCont = -1;
	// (values on the stack to drop when leaving)
	public var dropCount = 0;
	public var labelFinally = -1;
	public var scopeLevel = 0;
	public var hasIterator = false;
	public var isAsyncIterator = false;
	// (a labelled statement that is no loop or switch: break needs its label)
	public var isRegularStmt = false;
	public function new(prev:BlockEnv) this.prev = prev;
}

class FuncKind {
	public static inline var NORMAL = 0;
	public static inline var GENERATOR = 1;
	public static inline var ASYNC = 2;
	public static inline var ASYNC_GENERATOR = 3;
}

class FuncType {
	public static inline var STATEMENT = 0;
	public static inline var VAR = 1;
	public static inline var EXPR = 2;
	public static inline var ARROW = 3;
	public static inline var GETTER = 4;
	public static inline var SETTER = 5;
	public static inline var METHOD = 6;
	public static inline var CLASS_STATIC_INIT = 7;
	public static inline var CLASS_CONSTRUCTOR = 8;
	public static inline var DERIVED_CLASS_CONSTRUCTOR = 9;
}

class Special {
	public static inline var ARGUMENTS = 0;
	public static inline var THIS_FUNC = 1;
	public static inline var NEW_TARGET = 2;
	public static inline var HOME_OBJECT = 3;
	// (a sloppy function's arguments, its elements its parameters' cells)
	public static inline var MAPPED_ARGUMENTS = 4;
	// (a sloppy function's object its direct evals' vars are made on)
	public static inline var VAR_OBJECT = 5;
	// (one whose code never writes its parameters: only a write of an element is seen by the other)
	public static inline var GIVEN_ARGUMENTS = 6;
}

class FunctionDef {
	public static inline var ARG_OFFSET = 0x20000000;
	// (the scope of a function's arguments where they have expressions, and
	// the end of its chain: variables are not seen from it)
	public static inline var ARG_SCOPE_INDEX = 1;
	public static inline var ARG_SCOPE_END = -2;

	public var parent:FunctionDef;
	public var parentScopeLevel = 0;
	public var parentCpoolIdx = -1;
	public var children:Array<FunctionDef> = [];

	public var isEval = false;
	public var isFuncExpr = false;
	public var hasHomeObject = false;
	public var hasPrototype = false;
	public var hasSimpleParameterList = true;
	public var hasParameterExpressions = false;
	public var hasUseStrict = false;
	public var isDerivedClassConstructor = false;
	public var inFunctionBody = false;
	public var funcKind = FuncKind.NORMAL;
	public var funcType = FuncType.STATEMENT;
	// (sloppy unless "use strict", a class, a module or strict code around it)
	public var strict = false;
	public var funcName:String = "";
	// global code: its vars and functions not locals (a script, a sloppy
	// eval), a script's lexical names too
	public var isGlobalVar = false;
	public var isScript = false;
	// (a module: its imports, declarations and import.meta its closure variables, Modules gives them)
	public var module:ModuleDef = null;
	public var globalVars:Array<GlobalVar> = [];
	public var globalVarMap:Map<String, GlobalVar> = null;
	public var moduleClosureMap:Map<String, Int> = null;
	// (a direct eval in it: every variable it sees captured, Resolve.evalVariables)
	public var hasEvalCall = false;
	// (a sloppy function with a direct eval: the object its eval's vars are made on)
	public var varObjectIdx = -1;
	// (a sloppy function of simple parameters whose arguments object aliases them)
	public var mappedArguments = false;
	// (its parameters written only where its own code says so: none in a function inside it, no eval, no with)
	public var ownParameters = false;
	// (inside a with statement: a call by a name may have the with's object as its this)
	public var inWith = 0;
	// a direct eval's code: how many of its closure variables are its caller's (Run gives them)
	public var evalClosureCount = 0;
	public var evalScope:EvalScope = null;

	public var hasArgumentsBinding = false;
	public var hasThisBinding = false;
	public var newTargetAllowed = false;
	public var superCallAllowed = false;
	public var superAllowed = false;
	public var argumentsAllowed = false;

	public var vars:Array<VarDef> = [];
	public var args:Array<VarDef> = [];
	public var definedArgCount = 0;
	public var argumentsVarIdx = -1;
	public var funcVarIdx = -1;
	public var evalRetIdx = -1;
	public var thisVarIdx = -1;
	public var newTargetVarIdx = -1;
	public var thisActiveFuncVarIdx = -1;
	public var homeObjectVarIdx = -1;

	public var scopeLevel = 0;
	public var scopeFirst = -1;
	public var scopes:Array<Scope> = [new Scope(-1, -1)];
	public var bodyScope = 0;

	public var code:Array<Int> = [];
	public var lastOpcodePos = -1;
	public var consts:Array<Dynamic> = [];
	public var numConsts:Array<Float> = [];
	public var atoms:Map<String, Int> = new Map();
	// (a label's place in the code while it is written, -1 before)
	public var labels:Array<Int> = [];
	public var topBreak:BlockEnv = null;
	public var closureVars:Array<ClosureVar> = [];
	// (the source, for Function.prototype.toString)
	public var sourceStart = 0;
	public var sourceEnd = 0;
	// (temporary callee source spans during parse: [start, end, ...], turned into [pc, start, end, ...] in Resolve.labels)
	public var calleeSpans:Array<Int> = null;
	// (where the last line_num was emitted: a place right after it replaces it)
	public var lastPosAt = -1;
	public var url:String = null;
	// (lazy pre-parse: >= 0 when body was skipped; lazyIdents holds free identifier names seen in body)
	public var lazyBodyPos = -1;
	// (blocks' functions that are the function's vars too, Annex B.3.3: each name's assignments, by where they are)
	public var hoisted:Null<Map<String, Array<Int>>> = null;
	public var lazyIdents:Array<String> = null;

	public function new(parent:FunctionDef, isEval:Bool, isFuncExpr:Bool) {
		this.parent = parent;
		this.isEval = isEval;
		this.isFuncExpr = isFuncExpr;
		if (parent != null) {
			parent.children.push(this);
			parentScopeLevel = parent.scopeLevel;
			strict = parent.strict;
			if (parent.inWith > 0) inWith = 1;
		}
	}
}

// Deferred compilation metadata for a lazily skipped inner function body.
// Freed (Code.lazy = null) as soon as the function is first invoked and compiled.
class LazyFunc {
	public var bodyPos:Int;
	public var argNames:Array<String>;
	public var funcType:Int;
	public var isFuncExpr:Bool;
	public var hasArgumentsBinding:Bool;
	public var hasThisBinding:Bool;
	public var newTargetAllowed:Bool;
	public var superCallAllowed:Bool;
	public var superAllowed:Bool;
	public var argumentsAllowed:Bool;
	public var hasUseStrict:Bool;
	public var inModule:Bool;
	public function new(bodyPos:Int, argNames:Array<String>, funcType:Int, isFuncExpr:Bool, hasArgumentsBinding:Bool, hasThisBinding:Bool, newTargetAllowed:Bool, superCallAllowed:Bool, superAllowed:Bool, argumentsAllowed:Bool, hasUseStrict:Bool, inModule:Bool) {
		this.bodyPos = bodyPos;
		this.argNames = argNames;
		this.funcType = funcType;
		this.isFuncExpr = isFuncExpr;
		this.hasArgumentsBinding = hasArgumentsBinding;
		this.hasThisBinding = hasThisBinding;
		this.newTargetAllowed = newTargetAllowed;
		this.superCallAllowed = superCallAllowed;
		this.superAllowed = superAllowed;
		this.argumentsAllowed = argumentsAllowed;
		this.hasUseStrict = hasUseStrict;
		this.inModule = inModule;
	}
}

// A compiled function: what Run executes.
class Code {
	public var code:haxe.ds.Vector<Int>;
	// (MirJit's deopt feedback: reads whose guess of number or ref bailed, guessed the other way when it recompiles)
	public var mirFlips:Null<Array<Int>> = null;
	public var mirRecompiles = 0;
	// (MirTier's: compiled whatever its calls out cost, once it ran as often as the cost said)
	public var mirUngated = false;
	// (the ways each branch went in the interpreter, by its pc: 1 its jump, 2 on past it; Run.seenBranch)
	public var branchSeen:Null<haxe.io.Bytes> = null;
	#if helder_op_counts
	// (-D helder_op_counts: the bytecodes the interpreter ran of it, for jitdb)
	public var opCount = 0.0;
	#end
	// (the element reads its last compile guessed refs)
	public var mirRefEls:Null<Array<Int>> = null;
	// (the jumps and joins its last compile unboxed a join's references at)
	public var mirUnboxAt:Null<Array<Int>> = null;
	public var consts:haxe.ds.Vector<Dynamic>;
	public var numConsts:haxe.ds.Vector<Float>;
	public var argCount = 0;
	// (arguments, then variables)
	public var localCount = 0;
	public var definedArgCount = 0;
	public var closureVars:Array<ClosureVar>;
	public var name:String;
	public var funcKind = FuncKind.NORMAL;
	public var strict = false;
	// (its operand stack's deepest, Resolve.depth; whether it keeps its arguments as given)
	public var maxStack = 0;
	public var needArgs = false;
	public var hasPrototype = false;
	public var isConstructor = false;
	public var isClassConstructor = false;
	public var isDerivedClassConstructor = false;
	public var isArrow = false;
	public var needHomeObject = false;
	// (locals by slot, for errors: a variable read before it is initialized; null when no lexical locals)
	public var names:Array<String> = null;
	public var sourceStart = 0;
	public var sourceEnd = 0;
	// (the script's or module's: what import() resolves against)
	public var url:String = null;
	// (a module's function declarations: their names' constants, made when it is linked)
	public var functions:Map<String, Int> = null;
	// (its operations' places: pc, offset in text's source, pairs in pc order)
	public var positions:haxe.ds.Vector<Int> = null;
	public var text:Source = null;
	// (each call's callee span in text.src: [pc, start, end, ...] triples in pc order, for TypeError messages)
	public var callees:haxe.ds.Vector<Int> = null;
	// Baseline JIT state: 0 = uncompiled, 1 = numeric Tier 1A, 5 = SlotsJit, 6 = needs recompile, 7 = MirTier (MirJit
	// alone, x86-64), -1 = ineligible, -2 = interpreted, its MirTier leaf for compiled callers only
	public var jitState(default, set) = 0;
	public var jitHits = 0;
	public var jitEntry(default, set):Dynamic = null;
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && !helder_jit3)
	// (jitEntry's SlotsJit info while jitState is 5, else nil: a call stub's one load for the three)
	public var jitInfo = hxmc.unsafe.Ptr.nil();
	public static var infoOf:Null<Dynamic->hxmc.unsafe.Ptr> = null;
	#end

	function set_jitState(v:Int):Int {
		jitState = v;
		sync();
		return v;
	}

	function set_jitEntry(v:Dynamic):Dynamic {
		jitEntry = v;
		sync();
		return v;
	}

	inline function sync():Void {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && !helder_jit3)
		jitInfo = jitState == 5 && jitEntry != null && infoOf != null ? infoOf(jitEntry) : hxmc.unsafe.Ptr.nil();
		#end
	}
	public static final UNINIT:Dynamic = new CodeUninit();
	// Monomorphic callee feedback (call pc -> callee Code, or POLY_CALLEE) + GC-safe numeric ID for MIR inlining
	public static final POLY_CALLEE = new Code();
	static var nextMirId = 1;
	@:keep public var mirId = 0;
	// (its slot in MirJit's table of the code its direct callers call: -1 none)
	@:keep public var dnlSlot = -1;
	public var callTargets:Null<Map<Int, Code>> = null;
	public inline function ensureMirId():Int return mirId != 0 ? mirId : (mirId = nextMirId++);
	// OSR (On-Stack Replacement) state: 0 = active, -1 = ineligible
	public var osrState = 0;
	public var osrHits = 0;
	public var osrEntries:Dynamic = null;
	// (MirTier's entry into its loops)
	public var mirOsr:Dynamic = null;
	// Deferred compilation metadata; non-null iff code == null
	public var lazy:Null<LazyFunc> = null;
	// (what it is a copy of, never run itself: CodeCache. Its jitEntry is the copies' machine code, SlotsJit's template)
	public var origin:Null<Code> = null;
	// Cached immutable Closure for zero-capture functions (closureVars.length == 0).
	public var emptyClosure:Dynamic = null;
	// (SlotsJit's: what compiled code copies to make a function of it)
	public var jitFn:Dynamic = null;
	public function new() {}

	public function sourceText():Null<String>
		return text != null && sourceEnd > sourceStart ? text.src.substring(sourceStart, sourceEnd) : null;

	public function calleeAt(pc:Int):Null<String> {
		var cs = callees;
		if (cs == null || text == null) return null;
		var lo = 0, hi = Std.int(cs.length / 3);
		while (lo < hi) {
			var mid = (lo + hi) >> 1;
			var p = cs[mid * 3];
			if (p == pc) return text.src.substring(cs[mid * 3 + 1], cs[mid * 3 + 2]);
			if (p < pc) lo = mid + 1 else hi = mid;
		}
		return null;
	}

	// the source offset of the operation before pc (-1: none known)
	public function offset(pc:Int):Int {
		var p = positions, lo = 0, hi = p == null ? 0 : p.length >> 1, at = -1;
		while (lo < hi) {
			var mid = (lo + hi) >> 1;
			if (p[mid << 1] < pc) {
				at = p[(mid << 1) + 1];
				lo = mid + 1;
			} else hi = mid;
		}
		return at;
	}
}

// A script's, module's or eval's source as compiled: what devtools name it by
// (its id, Debugger.scriptParsed's) and its offsets' lines and columns (0-based)
class Source {
	static var count = 0;

	public final id = Std.string(++count);
	public final src:String;
	public final url:Null<String>;
	var starts:Array<Int> = null;

	public function new(src, url) {
		this.src = src;
		this.url = url;
	}

	public function line(offset:Int):Int {
		var s = lines(), lo = 0, hi = s.length;
		while (lo + 1 < hi) {
			var mid = (lo + hi) >> 1;
			if (s[mid] <= offset) lo = mid else hi = mid;
		}
		return lo;
	}

	public inline function column(offset:Int):Int
		return offset - lines()[line(offset)];

	public function lines():Array<Int> {
		if (starts != null) return starts;
		starts = [0];
		for (i in 0...src.length) if (src.charCodeAt(i) == 10) starts.push(i + 1);
		return starts;
	}
}
