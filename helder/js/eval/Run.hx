/*
 * The interpreter's loop, after QuickJS's JS_CallInternal (quickjs.c): a
 * stack of values a frame, the operations Op lists. Values, objects, calls
 * and the built-ins are helder.js's (Lib, Seed, Builtins): what an operation
 * does to an object is what compiled TypeScript's call does.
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

import haxe.ds.Vector;
import helder.js.Collections;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Resolve.CatchMark;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Slots;

// (read without testing which kind of storage a Vector<Dynamic> is)
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
private abstract Consts(Vector<Dynamic>) from Vector<Dynamic> {
	@:hxmc.unsafe @:arrayAccess inline function get(i:Int):Dynamic
		return hxmc.unsafe.Mem.getRefAt(hxmc.unsafe.Mem.addr(this), 0, i);
}
#else
private typedef Consts = Vector<Dynamic>;
#end

// A captured variable.
class Ref {
	public var v:Dynamic;
	public var n:Float;
	public var isNum:Bool;
	public function new(v:Dynamic, n:Float = 0, isNum:Bool = false) {
		this.v = v;
		this.n = n;
		this.isNum = isNum;
	}

	public inline function box():Dynamic
		return isNum ? (n : Dynamic) : v;

	public inline function setBoxed(x:Dynamic):Void {
		if (Kind.number(x)) {
			isNum = true;
			n = Kind.float(x);
		} else {
			isNum = false;
			v = x;
		}
	}
}

// A global let, const or class: a script's, in the global scope beside the
// global object's properties (QuickJS's global_var_obj).
class LexRef extends Ref {
	public var isConst:Bool;
	public function new(v:Dynamic, isConst:Bool) {
		super(v);
		this.isConst = isConst;
	}
}

// (a let, const or class before its declaration ran; a derived constructor's this before super)
class Uninit {
	public function new() {}
}

// An isolated global environment (a Worker's): its global object and its own
// top-level lexical bindings (let, const, class).
class Realm {
	public final global:JsObject;
	public final lexicals:Map<String, LexRef> = new Map();
	// (called as it is entered and left: dom.Shared, a frame's changes of the built-ins)
	public final swaps:Array<() -> Void> = [];

	public function new(global:JsObject)
		this.global = global;
}

// An interpreted function's own: its code, the variables it captured, the
// object its methods' super starts from, and the realm it was created in (null: main).
class Closure {
	public var code:Code;
	public var refs:Vector<Ref>;
	public var home:Dynamic = null;
	public var realm:Null<Realm> = null;
	public function new(code:Code, refs:Vector<Ref>) {
		this.code = code;
		this.refs = refs;
		this.realm = Run.currentRealm;
	}
}

class JsArguments extends JsObject {
	override public function tag():String return "Arguments";
}

// (for-in: the keys when it started, each given if it is still there)
class ForIn {
	public var obj:Dynamic;
	public var keys:Array<Dynamic>;
	public var i = 0;
	// (an ordinary object's: no key is gone while it has this shape)
	public var shape:Null<Shapes.Shape>;
	public function new(obj:Dynamic, keys:Array<Dynamic>) {
		this.obj = obj;
		this.keys = keys;
		shape = Std.isOfType(obj, JsObject) && Objects.forInPlain(obj) ? (obj : JsObject).shape : null;
	}
}

// A call's frame: its locals then its operand stack, in the values' stack
// all calls share (Slots) from `base`. A generator's or an async function's
// are put there for each turn and kept in `saved` between them.
@:hxmc.unsafe(gc)
class Frame {
	public var fn:JsFunction;
	public var c:Closure;
	public var self:Dynamic;
	// (its segment's references: Slots.with)
	public var S:Refs;
	public var N(get, never):Nums;
	public var T(get, never):Tags;
	inline function get_N() return Slots.nums;
	inline function get_T() return Slots.tags;
	public var base:Int;
	// (where its operand stack starts: a catch is looked for down to it)
	public var stackBase:Int;
	public var sp:Int;
	public var pc = 0;
	public var newTarget:Dynamic;
	// (the arguments as given, where the function keeps them: Code.needArgs)
	public var args:Array<Dynamic>;
	// a generator's or an async function's: its object, and how it stopped last
	public var gen:Dynamic = null;
	public var started = false;
	public var saved:Vector<Dynamic> = null;
	// (0 an await, 1 a yield, 2 a yield*)
	public var stopped = 0;
	// (a pooled frame's place in Run.frames, -1 a generator's own)
	public var depth = -1;
	// (caller's Run.top saved when this frame was pushed in-place)
	public var savedTop = 0;
	// (the frame running when this one was entered: an error's frames, Run.trace)
	public var caller:Null<Frame> = null;
	public function new() {}

	// (a reference that stays is not stored again: the write barrier)
	public inline function set(fn:JsFunction, c:Closure, base:Int, self:Dynamic, newTarget:Dynamic, args:Array<Dynamic>) {
		pc = 0;
		if (this.fn != fn) this.fn = fn;
		if (this.c != c) this.c = c;
		S = Slots.refs;
		this.base = base;
		if (!Lib.same(this.self, self)) this.self = self;
		if (!Lib.same(this.newTarget, newTarget)) this.newTarget = newTarget;
		if (this.args != args) this.args = args;
		stackBase = sp = base + c.code.localCount;
	}
}

@:hxmc.unsafe(gc)
class Run {
	public static final UNINIT:Dynamic = new Uninit();
	public static final EMPTY_REFS = new Vector<Ref>(0);
	static final ITER_MARK:Dynamic = new CatchMark(0);
	// (what exec returns where a generator stops before its body)
	static final INITIAL:Dynamic = new Uninit();
	static inline var MAX_DEPTH = 4096;

	static inline function boxAt(stack:Refs, nums:Nums, tags:Tags, i:Int):Dynamic
		return tags[i] ? (nums[i] : Dynamic) : stack[i];

	static inline function storeVal(stack:Refs, nums:Nums, tags:Tags, i:Int, v:Dynamic):Void {
		var idx = i;
		if (Kind.number(v)) {
			tags[idx] = true;
			nums[idx] = Kind.float(v);
		} else {
			tags[idx] = false;
			stack[idx] = v;
		}
	}

	static inline function pushVal(stack:Refs, nums:Nums, tags:Tags, i:Int, v:Dynamic):Int {
		if (Kind.number(v)) {
			tags[i] = true;
			nums[i] = Kind.float(v);
		} else {
			tags[i] = false;
			stack[i] = v;
		}
		return i + 1;
	}

	static inline function copySlot(stack:Refs, nums:Nums, tags:Tags, dst:Int, src:Int):Void {
		if (tags[src]) {
			tags[dst] = true;
			nums[dst] = nums[src];
		} else {
			tags[dst] = false;
			stack[dst] = stack[src];
		}
	}

	static inline function toNum(stack:Refs, nums:Nums, tags:Tags, i:Int):Float
		return tags[i] ? nums[i] : Seed.numeric(stack[i]);

	static inline function toInt32At(stack:Refs, nums:Nums, tags:Tags, i:Int):Int {
		if (tags[i]) return Lib.toInt32Float(nums[i]);
		return Lib.toInt32(stack[i]);
	}

	static inline function truthAt(stack:Refs, nums:Nums, tags:Tags, i:Int, u:Dynamic):Bool {
		if (tags[i]) {
			var x = nums[i];
			return x != 0 && x == x;
		}
		var v:Dynamic = stack[i];
		if (v == null || Lib.same(v, u)) return false;
		if (Kind.bool(v)) return v;
		return Seed.truth(v);
	}

	static var arrProtoCached:JsObject = null;
	static var arrPush:JsFunction = null;
	static var arrPop:JsFunction = null;
	static var mapProtoCached:JsObject = null;
	static var mapGetFn:JsFunction = null;
	static var mapHasFn:JsFunction = null;
	static var mapSetFn:JsFunction = null;
	static var setHasFn:JsFunction = null;
	static var setAddFn:JsFunction = null;
	static var mathObjCached:JsObject = null;
	static var mathSqrtFn:JsFunction = null;
	static var mathAbsFn:JsFunction = null;
	static var mathFloorFn:JsFunction = null;
	static var mathCeilFn:JsFunction = null;
	static var mathRoundFn:JsFunction = null;
	static var mathSinFn:JsFunction = null;
	static var mathCosFn:JsFunction = null;

	static function initArrayFast():Void {
		var ap = Builtins.ArrayProto;
		arrProtoCached = ap;
		arrPush = null;
		arrPop = null;
		if (ap == null) return;
		var p:Dynamic = ap.lookup("push", null);
		if (Std.isOfType(p, JsFunction)) arrPush = cast p;
		var q:Dynamic = ap.lookup("pop", null);
		if (Std.isOfType(q, JsFunction)) arrPop = cast q;
	}

	static function initCollFast():Void {
		var mp = Builtins.MapProto;
		var sp = Builtins.SetProto;
		mapProtoCached = mp;
		mapGetFn = null;
		mapHasFn = null;
		mapSetFn = null;
		setHasFn = null;
		setAddFn = null;
		if (mp != null) {
			var g:Dynamic = mp.lookup("get", null);
			if (Std.isOfType(g, JsFunction)) mapGetFn = cast g;
			var h:Dynamic = mp.lookup("has", null);
			if (Std.isOfType(h, JsFunction)) mapHasFn = cast h;
			var s:Dynamic = mp.lookup("set", null);
			if (Std.isOfType(s, JsFunction)) mapSetFn = cast s;
		}
		if (sp != null) {
			var sh:Dynamic = sp.lookup("has", null);
			if (Std.isOfType(sh, JsFunction)) setHasFn = cast sh;
			var sa:Dynamic = sp.lookup("add", null);
			if (Std.isOfType(sa, JsFunction)) setAddFn = cast sa;
		}
	}

	static function initMathFast():Void {
		var mo:Dynamic = Builtins.globals != null ? Builtins.globals.get("Math") : null;
		mathObjCached = Std.isOfType(mo, JsObject) ? cast mo : null;
		mathSqrtFn = null;
		mathAbsFn = null;
		mathFloorFn = null;
		mathCeilFn = null;
		mathRoundFn = null;
		mathSinFn = null;
		mathCosFn = null;
		if (mathObjCached == null) return;
		var f:Dynamic;
		f = mathObjCached.lookup("sqrt", null); if (Std.isOfType(f, JsFunction)) mathSqrtFn = cast f;
		f = mathObjCached.lookup("abs", null); if (Std.isOfType(f, JsFunction)) mathAbsFn = cast f;
		f = mathObjCached.lookup("floor", null); if (Std.isOfType(f, JsFunction)) mathFloorFn = cast f;
		f = mathObjCached.lookup("ceil", null); if (Std.isOfType(f, JsFunction)) mathCeilFn = cast f;
		f = mathObjCached.lookup("round", null); if (Std.isOfType(f, JsFunction)) mathRoundFn = cast f;
		f = mathObjCached.lookup("sin", null); if (Std.isOfType(f, JsFunction)) mathSinFn = cast f;
		f = mathObjCached.lookup("cos", null); if (Std.isOfType(f, JsFunction)) mathCosFn = cast f;
	}

	static var cleanArrayEpoch = -1;
	static function checkCleanArrayProto():Bool {
		if (Builtins.arrayMethodsChanged) return false;
		var ap = Builtins.ArrayProto, op = Builtins.ObjectProto;
		if (ap == null || op == null || ap.proto != op || op.proto != null) return false;
		for (k in ap.shape.keys) if (k != null && Lib.index(k) >= 0) return false;
		for (k in op.shape.keys) if (k != null && Lib.index(k) >= 0) return false;
		Shapes.watch(ap, null);
		cleanArrayEpoch = Shapes.epoch;
		return true;
	}

	static function callFromLib(fn:JsFunction, self:Dynamic, args:Array<Dynamic>, target:Dynamic):Dynamic
		return call(fn, fn.code, self, args, target);

	static function callFixedFromLib(fn:JsFunction, self:Dynamic, argc:Int, a0:Dynamic, a1:Dynamic, a2:Dynamic):Dynamic
		return callFixed(fn, self, argc, a0, a1, a2, null);

	static function callFixed4FromLib(fn:JsFunction, self:Dynamic, a0:Dynamic, a1:Dynamic, a2:Dynamic, a3:Dynamic):Dynamic
		return callFixed(fn, self, 4, a0, a1, a2, a3);

	static function callFixed(fn:JsFunction, self:Dynamic, argc:Int, a0:Dynamic, a1:Dynamic, a2:Dynamic, a3:Dynamic):Dynamic {
		var c:Closure = fn.code;
		var b = c.code;
		if (b.code == null) Resolve.ensureCompiled(b);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 0 || b.jitState == 4 || b.jitState == 6) helder.js.eval.jit.Jit.tryCompile(b);
		#end
		if (c.realm != currentRealm || b.funcKind != FuncKind.NORMAL || b.needArgs || top + size(b) > Slots.end) {
			var args = [a0, a1, a2, a3];
			args.resize(argc);
			return call(fn, c, self, args, Lib.undef());
		}
		if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
		self = thisOf(b, self);
		var given = argc < b.argCount ? argc : b.argCount, base = top;
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		if (given > 0) storeVal(S, N, T, base, a0);
		if (given > 1) storeVal(S, N, T, base + 1, a1);
		if (given > 2) storeVal(S, N, T, base + 2, a2);
		if (given > 3) storeVal(S, N, T, base + 3, a3);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 1 && helder.js.eval.jit.Jit.tryRun(b, N, T, base, argc, c.refs)) {
			return helder.js.eval.jit.Jit.outUndef ? Lib.undef() : (helder.js.eval.jit.Jit.outNum : Dynamic);
		}
		#end
		return run(enter(fn, c, b, base, argc, self, Lib.undef(), null));
	}

	public static function make(b:Code, refs:Vector<Ref>):JsFunction {
		if (Lib.runCode == null) {
			Lib.runCode = callFromLib;
			Lib.runCodeFixed = callFixedFromLib;
			Lib.runCodeFixed4 = callFixed4FromLib;
			Lib.sloppy = f -> {
				var c:Closure = f.code;
				return !c.code.strict;
			};
			Builtins.sourceOf = f -> f.code == null ? null : (f.code : Closure).code.sourceText();
		}
		var kind = b.isClassConstructor ? (b.isDerivedClassConstructor ? JsFunction.DERIVED : JsFunction.BASE) : b.isConstructor ? JsFunction.PLAIN : JsFunction.METHOD;
		var fn = new JsFunction(b.funcKind == FuncKind.NORMAL ? Builtins.FunctionProto : Functions.proto(b.funcKind), kind, b.name, b.definedArgCount);
		fn.code = new Closure(b, refs);
		return fn;
	}

	static inline function closure(b:Code, f:Frame):JsFunction
		return closureOf(b, f.c, f.S, f.base);

	static function closureOf(b:Code, c:Closure, S:Refs, base:Int):JsFunction {
		var cvs = b.closureVars, n = cvs.length;
		var refs = n == 0 ? EMPTY_REFS : new Vector<Ref>(n);
		if (n > 0) {
			var argCount = c.code.argCount, parentRefs = c.refs;
			for (i in 0...n) {
				var cv = cvs[i];
				refs[i] = cv.isLocal ? cast S[base + (cv.isArg ? cv.varIdx : argCount + cv.varIdx)] : parentRefs[cv.varIdx];
			}
		}
		var fn = make(b, refs);
		if (b.funcKind == FuncKind.GENERATOR || b.funcKind == FuncKind.ASYNC_GENERATOR) {
			// (a generator function's prototype: what its generators inherit from)
			var p = new JsObject(b.funcKind == FuncKind.GENERATOR ? Async.GeneratorProto : Promises.AsyncGeneratorProto);
			fn.setOwn("prototype", p, Attr.HIDDEN | Attr.LOCKED);
		}
		return fn;
	}

	// (the first slot no frame holds)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_top")
	#end
	static var top = 0;

	static inline function size(b:Code):Int return b.localCount + b.maxStack;

	// f with room for n more slots: the first call's, and one deep in others
	static function room(n:Int, f:() -> Dynamic):Dynamic {
		if (Slots.end > 0) return Slots.with(top, n, f);
		var r:Dynamic = Slots.with(top, n, f);
		// (no frame keeps what the code that ended used)
		for (i in 0...highDepth) {
			var fr = frames[i];
			if (fr.c != null) Slots.clear(fr.base, size(fr.c.code));
			fr.fn = null;
			fr.c = null;
			fr.self = null;
			fr.newTarget = null;
			fr.args = null;
			fr.caller = null;
		}
		highDepth = 0;
		return r;
	}

	// (frames by call depth, reused: no object per call)
	static var frames:Vector<Frame> = new Vector<Frame>(MAX_DEPTH + 16);
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_depth")
	#end
	static var depth = 0;
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_high_depth")
	#end
	static var highDepth = 0;

	public static inline function jitFrames():Vector<Frame> return frames;

	public static function jitEnsureFrames(n:Int):Void {
		for (i in 0...n) {
			if (frames[i] == null) {
				var fr = new Frame();
				fr.depth = i;
				frames[i] = fr;
			}
		}
	}

	// a call's frame from `base`, where its `argc` arguments are
	static inline function enter(fn:JsFunction, c:Closure, b:Code, base:Int, argc:Int, self:Dynamic, target:Dynamic, args:Array<Dynamic>):Frame {
		var n = b.localCount, S = Slots.refs, T = Slots.tags, u = Lib.undef();
		for (i in (argc < b.argCount ? argc : b.argCount)...n) {
			T[base + i] = false;
			S[base + i] = u;
		}
		var d = depth++;
		if (depth > highDepth) highDepth = depth;
		var f = frames[d];
		if (f == null) {
			frames[d] = f = new Frame();
			f.depth = d;
		}
		f.set(fn, c, base, self, target, args);
		f.savedTop = top;
		top = base + n + b.maxStack;
		return f;
	}

	// (thrown, exec has put back top, depth and current)
	static inline function run(f:Frame):Dynamic {
		var r:Dynamic = exec(f, false, null);
		top = f.savedTop;
		depth = f.depth;
		return r;
	}

	// (a sloppy function's this: the global object for none, an object for a primitive)
	static inline function thisOf(b:Code, self:Dynamic):Dynamic
		return b.strict || b.isArrow ? self : self == null || Lib.same(self, Lib.undef()) ? global() : Lib.isObject(self) ? self : Lib.toObject(self);

	static inline function receiver(b:Code, self:Dynamic, target:Dynamic, constructing:Bool):Dynamic
		return !constructing || b.isDerivedClassConstructor ? thisOf(b, self)
			: b.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto))
			: new JsObject(Lib.protoFrom(target, Builtins.ObjectProto));

	// a call from outside the loop (a built-in's, compiled code's): its arguments as a list
	public static function call(fn:JsFunction, c:Closure, self:Dynamic, args:Array<Dynamic>, target:Dynamic):Dynamic {
		if (c.realm != currentRealm) return withRealm(c.realm, () -> call(fn, c, self, args, target));
		var b = c.code, u = Lib.undef();
		if (b.code == null) Resolve.ensureCompiled(b);
		if (top + size(b) > Slots.end) return room(size(b), () -> call(fn, c, self, args, target));
		var constructing = !Lib.same(target, u);
		self = receiver(b, self, target, constructing);
		var n = b.localCount, given = args.length < b.argCount ? args.length : b.argCount;
		if (b.funcKind == FuncKind.NORMAL) {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (b.jitState == 0 || b.jitState == 4 || b.jitState == 6) helder.js.eval.jit.Jit.tryCompile(b);
			#end
			if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
			var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags;
			for (i in 0...given) storeVal(S, N, T, base + i, args[i]);
			var r:Dynamic = run(enter(fn, c, b, base, args.length, self, target, b.needArgs ? args : null));
			return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
		}
		// (a generator or an async function: a frame of its own, kept between its turns)
		var f = new Frame();
		f.set(fn, c, 0, self, target, args);
		f.saved = new Vector<Dynamic>(n);
		for (i in 0...n) f.saved[i] = i < given ? args[i] : u;
		var step = Builtins.nativeFunction("", 3, (_, a, _) -> resume(f, a[0], a[1], Std.int(Seed.numeric(a[2]))));
		if (b.funcKind == FuncKind.ASYNC) return Promises.async(step);
		// (a generator's parameters are evaluated by the call)
		turn(f, () -> exec(f, false, null));
		var g:JsObject = b.funcKind == FuncKind.GENERATOR ? Async.generator(step) : Promises.asyncGenerator(step);
		var p = Lib.get(fn, "prototype");
		if (Lib.isObject(p)) g.proto = p;
		return g;
	}

	// (an interpreted function the loop calls itself: an ordinary one's, its
	// arguments copied from the caller's stack into its frame, no list made)
	static inline function interpreted(v:Dynamic):Bool
		return Std.isOfType(v, JsFunction) && (v : JsFunction).code != null && ((v : JsFunction).code : Closure).code.funcKind == FuncKind.NORMAL;

	static function invoke(fn:JsFunction, self:Dynamic, from:Refs, fromN:Nums, fromT:Tags, at:Int, argc:Int, target:Dynamic):Dynamic {
		var c:Closure = fn.code;
		if (c.realm != currentRealm) return withRealm(c.realm, () -> invoke(fn, self, from, fromN, fromT, at, argc, target));
		if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
		var b = c.code, u = Lib.undef();
		if (b.code == null) Resolve.ensureCompiled(b);
		if (top + size(b) > Slots.end) return room(size(b), () -> invoke(fn, self, from, fromN, fromT, at, argc, target));
		var constructing = !Lib.same(target, u);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (!constructing && b.jitState >= 0 && b.jitState != 2 && b.jitState != 5 && helder.js.eval.jit.Jit.tryRun(b, fromN, fromT, at, argc, c.refs)) {
			return helder.js.eval.jit.Jit.outUndef ? u : (helder.js.eval.jit.Jit.outNum : Dynamic);
		}
		#end
		self = receiver(b, self, target, constructing);
		var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags;
		for (i in 0...(argc < b.argCount ? argc : b.argCount)) {
			if (T[base + i] = fromT[at + i]) N[base + i] = fromN[at + i];
			else S[base + i] = from[at + i];
		}
		var r:Dynamic = run(enter(fn, c, b, base, argc, self, target, b.needArgs ? slice(from, fromN, fromT, at, argc) : null));
		return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
	}

	// a generator's next, throw (mode 1) or return (2); an async function's turn after an await
	static function resume(f:Frame, g:Dynamic, sent:Dynamic, mode:Int):Dynamic {
		if (f.c.realm != currentRealm) return withRealm(f.c.realm, () -> resume(f, g, sent, mode));
		return turn(f, () -> {
			f.gen = g;
			if (!f.started) {
				f.started = true;
				return mode == 1 ? exec(f, true, sent) : exec(f, false, null);
			}
			if (f.stopped == 2) {
				// (a yield*'s: the code after it gives next, return and throw to the inner iterator)
				storeVal(f.S, f.N, f.T, f.sp - 1, sent);
				f.T[f.sp] = true;
				f.N[f.sp++] = mode == 0 ? 0.0 : mode == 2 ? 1.0 : 2.0;
				return exec(f, false, null);
			}
			if (mode == 1) return exec(f, true, sent);
			storeVal(f.S, f.N, f.T, f.sp - 1, sent);
			if (f.stopped == 1) {
				f.T[f.sp] = false;
				f.S[f.sp++] = mode == 2;
			}
			return exec(f, false, null);
		});
	}

	// a generator's or an async function's frame on the stack for as long as `run` takes
	static function turn(f:Frame, run:() -> Dynamic):Dynamic {
		var b = f.c.code;
		if (top + size(b) > Slots.end) return room(size(b), () -> turn(f, run));
		var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags, saved = f.saved;
		for (i in 0...saved.length) storeVal(S, N, T, base + i, saved[i]);
		f.S = S;
		f.base = base;
		f.stackBase = base + b.localCount;
		f.sp = base + saved.length;
		f.savedTop = base;
		top = base + size(b);
		var r:Dynamic = run();
		f.saved = new Vector<Dynamic>(f.sp - base);
		for (i in 0...f.saved.length) f.saved[i] = boxAt(S, N, T, base + i);
		top = base;
		return r;
	}

	// a function's arguments object: a strict one's (callee a thrower), or
	// a sloppy one's mapping its parameters' cells (callee the function)
	static function arguments(args:Array<Dynamic>, cells:Null<Array<Dynamic>>, fn:JsFunction):Dynamic {
		var o = new JsArguments(Builtins.ObjectProto);
		for (i in 0...args.length) o.setOwn(Std.string(i), args[i]);
		o.setOwn("length", (args.length : Float), Attr.HIDDEN);
		o.setOwn(Symbols.iterator, Lib.getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);
		if (cells == null) {
			o.setOwn("callee", new Accessor(Builtins.thrower, Builtins.thrower), Attr.HIDDEN | Attr.LOCKED);
			return o;
		}
		o.setOwn("callee", fn, Attr.HIDDEN);
		// (the parameters given: those not passed are not mapped)
		var refs:Array<Ref> = [for (i in 0...(args.length < cells.length ? args.length : cells.length)) cells[i]];
		MappedArguments.install();
		return new MappedArguments(o, refs);
	}

	static function uninitialized(b:Code, slot:Int):Dynamic {
		var name = b.names[slot];
		return Lib.error("ReferenceError", name == "this" ? "Must call super constructor in derived class before accessing 'this' or returning from derived constructor"
			: "Cannot access '" + name + "' before initialization");
	}

	static function uninitializedRef(b:Code, i:Int):Dynamic {
		var name = b.closureVars[i].name;
		return Lib.error("ReferenceError", name == "this" ? "Must call super constructor in derived class before accessing 'this' or returning from derived constructor"
			: "Cannot access '" + name + "' before initialization");
	}

	static function throwError(name:String, type:Int):Dynamic return switch type {
		case 0: Lib.error("TypeError", "Assignment to constant variable '" + name + "'");
		case 2: Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
		case 3: Lib.error("ReferenceError", "Unsupported reference to 'super'");
		case 4: Lib.error("TypeError", "The iterator does not provide a 'throw' method");
		case _: Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
	}

	// ---- the global scope: its lexical names, then the global object's properties

	public static var lexicals:Map<String, LexRef> = new Map();
	static var mainLexicals:Map<String, LexRef> = lexicals;
	// (the active worker realm, or null for the main realm)
	public static var currentRealm:Null<Realm> = null;
	// (moved when a global lexical name is made or realm changes: GlobalCache's records checked against it)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_lex_epoch")
	#end
	static var lexEpoch = 0;

	// (a fresh global scope's lexical names: a test's, a page's)
	public static function resetLexicals() {
		mainLexicals = new Map();
		if (currentRealm == null) lexicals = mainLexicals;
		lexEpoch++;
	}

	// Execute `f` inside `realm` (or the main realm if null), restoring the previous realm afterwards.
	public static function withRealm<T>(realm:Null<Realm>, f:() -> T):T {
		if (realm == currentRealm) return f();
		var prevRealm = currentRealm, prevGlobal = globalObject, prevLex = lexicals;
		currentRealm = realm;
		swap(prevRealm);
		swap(realm);
		if (realm != null) {
			globalObject = realm.global;
			lexicals = realm.lexicals;
		} else {
			globalObject = Builtins.globals.get("globalThis");
			lexicals = mainLexicals;
		}
		lexEpoch++;
		try {
			var r = f();
			currentRealm = prevRealm;
			swap(realm);
			swap(prevRealm);
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			return r;
		} catch (e:Dynamic) {
			currentRealm = prevRealm;
			swap(realm);
			swap(prevRealm);
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			throw e;
		}
	}
	static inline function swap(r:Null<Realm>)
		if (r != null && r.swaps.length > 0) for (f in r.swaps) f();


	public static inline function currentGlobal():JsObject return global();

	static function globalGet(gc:GlobalCache, undef:Bool):Dynamic {
		if (gc.epoch == lexEpoch) {
			var r = gc.lex;
			if (r != null) {
				if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
				return r.box();
			}
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version) return g.getSlot(gc.slot);
		}
		var v = getVar(gc.name, undef);
		refill(gc);
		return v;
	}

	static function globalPut(gc:GlobalCache, v:Dynamic, strict:Bool, init:Bool) {
		if (gc.epoch == lexEpoch && gc.lex == null && !init) {
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0) {
				g.setSlot(gc.slot, v);
				return;
			}
		}
		putVar(gc.name, v, strict, init);
		refill(gc);
	}

	// (where a global name is now: a lexical cell, a data property's slot, or neither cached)
	static function refill(gc:GlobalCache) {
		gc.epoch = lexEpoch;
		gc.lex = lexicals.get(gc.name);
		gc.shape = null;
		if (gc.lex != null) return;
		var g = global(), s = g.shape, i = s.slotOf(gc.name);
		if (i < 0 || g.layout != null || s.attrs[i] & Attr.ACCESSOR != 0) return;
		gc.shape = s;
		gc.slot = i;
		gc.attr = s.attrs[i];
		gc.version = s.version;
	}

	// (the global object, held: not looked up by name at each global read)
	static var globalObject:JsObject = null;
	static inline function global():JsObject return globalObject != null ? globalObject : globalObject = Builtins.globals.get("globalThis");

	static function getVar(name:String, undef:Bool):Dynamic {
		var r = lexicals.get(name);
		if (r != null) {
			if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
			return r.box();
		}
		var g = global();
		if (Lib.has(g, name)) return Lib.getKey(g, name, g);
		var n = Builtins.named == null ? null : Builtins.named(name);
		if (n != null) return n;
		return undef ? Lib.undef() : Lib.error("ReferenceError", name + " is not defined");
	}

	static function putVar(name:String, v:Dynamic, strict:Bool, init:Bool) {
		var r = lexicals.get(name);
		if (r != null) {
			if (!init) {
				if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
				if (r.isConst) Lib.error("TypeError", "Assignment to constant variable '" + name + "'");
			}
			r.setBoxed(v);
			return;
		}
		var g = global();
		// (sloppy code makes an undeclared name the global object's property)
		if (strict && !Lib.has(g, name)) Lib.error("ReferenceError", name + " is not defined");
		if (!Lib.setResult(g, name, v, g) && strict) Lib.error("TypeError", "Cannot assign to read only property '" + name + "' of object");
	}

	static function deleteVar(name:String):Bool {
		if (lexicals.exists(name)) return false;
		var g = global();
		return !Lib.has(g, name) || Lib.removeResult(g, name);
	}

	// global code's declarations, before it runs (GlobalDeclarationInstantiation,
	// EvalDeclarationInstantiation; QuickJS's js_closure2 checks and
	// instantiate_hoisted_definitions): a sloppy direct eval's vars are its
	// caller's (a variable of the same name, else its variable object)
	static function instantiate(f:Frame, d:GlobalDecl) {
		var g = global(), refs = f.c.refs, n = d.names.length;
		// (where a sloppy direct eval's var goes: a caller's variable, its variable object, or the global object)
		function target(name:String):Dynamic {
			var cvs = f.c.code.closureVars;
			for (i in 0...cvs.length) {
				// (a catch's parameter hides it, and is not it)
				if (cvs[i].name == name && cvs[i].kind != VarKind.CATCH) return refs[i];
				if (cvs[i].name == Emitter.VAR_OBJECT) return refs[i].v;
			}
			return g;
		}
		for (i in 0...n) {
			var name = d.names[i], kind = d.kinds[i];
			if (kind >= 2) {
				if (lexicals.exists(name)) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
				var desc = g.hasOwn(name) ? Objects.descriptor(g, name) : null;
				if (desc != null && !Seed.truth(Lib.get(desc, "configurable"))) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
				continue;
			}
			var t = target(name);
			if (t != g) continue;
			if (lexicals.exists(name)) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
			var desc = g.hasOwn(name) ? Objects.descriptor(g, name) : null;
			if (kind == 1) {
				// (CanDeclareGlobalFunction)
				if (desc == null ? !g.extensible : !Seed.truth(Lib.get(desc, "configurable"))
					&& (Lib.has(desc, "get") || !Seed.truth(Lib.get(desc, "writable")) || !Seed.truth(Lib.get(desc, "enumerable"))))
					Lib.error("TypeError", "Cannot define global function '" + name + "'");
			} else if (desc == null && !g.extensible) Lib.error("TypeError", "Cannot define global variable '" + name + "'");
		}
		for (i in 0...n) {
			var name = d.names[i], kind = d.kinds[i];
			if (kind >= 2) {
				lexicals.set(name, new LexRef(UNINIT, kind == 3));
				lexEpoch++;
				continue;
			}
			var t:Dynamic = target(name), v:Dynamic = kind == 1 ? closure(f.c.code.consts[d.pool[i]], f) : Lib.undef();
			if (Std.isOfType(t, Ref)) {
				if (kind == 1) {
					var tr:Ref = cast t;
					tr.isNum = false;
					tr.v = v;
				}
				continue;
			}
			var o:JsObject = t, own = o.hasOwn(name);
			if (kind == 1) {
				var configurable = !own || Seed.truth(Lib.get(Objects.descriptor(o, name), "configurable"));
				// (CreateGlobalFunctionBinding: an eval's are configurable)
				if (configurable) Lib.defineOwn(o, name, v, d.isEval ? 0 : Attr.LOCKED);
				else Lib.setResult(o, name, v, o);
			} else if (!own && o.extensible) Lib.defineOwn(o, name, v, d.isEval ? 0 : Attr.LOCKED);
		}
	}

	// ---- with, and a sloppy function's variables made by eval

	// (a with's object: a name it has unless Symbol.unscopables hides it)
	static function withHas(o:Dynamic, name:String, isWith:Bool):Bool {
		if (!Lib.has(o, name)) return false;
		if (!isWith) return true;
		var u = Lib.get(o, Symbols.wellKnown("unscopables").key);
		return !(Lib.isObject(u) && Seed.truth(Lib.get(u, name)));
	}

	// ---- direct eval: eval named so, the intrinsic one, given a string

	public static var intrinsicEval:Dynamic = null;
	public static var dynamicImport:(Dynamic, String) -> Dynamic = null;

	// a module's function declaration, its closure the module's cells (Modules)
	public static function moduleFunction(b:Code, module:Closure):JsFunction
		return closureOf(b, module, Slots.refs, 0);

	public static var direct:(String, EvalScope, Vector<Ref>) -> Dynamic = null;

	static function evalCall(f:Frame, fn:Dynamic, args:Array<Dynamic>, scope:EvalScope):Dynamic {
		if (fn != intrinsicEval || intrinsicEval == null) return Lib.call(fn, Lib.undef(), args);
		var src = Lib.arg(args, 0);
		if (!Kind.string(src)) return src;
		var n = scope.sources.length;
		var refs = new Vector<Ref>(n);
		for (i in 0...n) {
			var s = scope.sources[i];
			refs[i] = s >= 0 ? f.S[f.base + s] : f.c.refs[-1 - s];
		}
		return direct(src, scope, refs);
	}

	static function propKey(v:Dynamic):Dynamic return Lib.isNumber(v) || Kind.string(v) ? v : Lib.key(v);

	static function setName(f:Dynamic, name:String) {
		if (!Std.isOfType(f, JsFunction)) return;
		var fn:JsFunction = f;
		if (!fn.hasOwn("name")) fn.name = name;
	}

	static function defineMethod(f:Frame, obj:Dynamic, k:Dynamic, fn:Dynamic, flags:Int) {
		if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null) {
			var c:Closure = (fn : JsFunction).code;
			if (c.code.needHomeObject) c.home = obj;
		}
		Lib.defineMethod(obj, k, fn, flags & 3, flags & 4 != 0);
	}

	static function append(arr:Dynamic, idx:Dynamic, source:Dynamic):Float {
		var i:Float = idx;
		for (v in Lib.toList(source)) {
			Lib.defineOwn(arr, Seed.numberText(i), v);
			i++;
		}
		return i;
	}

	static function copyDataProperties(target:Dynamic, source:Dynamic, excluded:Dynamic) {
		if (excluded == null || Lib.same(excluded, Lib.undef())) {
			Lib.assignSpread(target, source);
			return;
		}
		if (source == null || Lib.same(source, Lib.undef())) return;
		var o = Lib.toObject(source);
		for (k in Objects.ownPropertyKeys(o)) if (!Lib.hasOwnKey(excluded, k) && Lib.enumerableOwn(o, k)) Lib.defineOwn(target, k, Lib.getKey(o, k, o));
	}

	// (strict code throws where sloppy code's delete answers false)
	static function deleteProperty(o:Dynamic, k:Dynamic, strict:Bool):Bool {
		if (o == null || Lib.same(o, Lib.undef())) Lib.error("TypeError", "Cannot convert undefined or null to object");
		if (!Lib.isObject(o)) return true;
		var key = Lib.key(k);
		if (Lib.removeResult(o, key)) return true;
		return strict ? Lib.error("TypeError", "Cannot delete property '" + key + "' of " + Lib.describe(o)) : false;
	}

	// a sloppy assignment to a property: nothing where it can't be written,
	// a primitive's dropped (strict code's is Lib.put's, which throws)
	static function sloppyPut(o:Dynamic, k:Dynamic, v:Dynamic) {
		if (o == null || Lib.same(o, Lib.undef())) Lib.put(o, k, v);
		if (!Lib.isObject(o)) return;
		var obj:JsObject = o;
		if (Lib.isNumber(k) && obj.form == Form.ARRAY) {
			var a:JsArray = cast o, i:Float = k;
			if (i >= 0 && i < a.length && i == Std.int(i) && obj.extensible && !Lib.same(Lib.get(a, i), Lib.hole) && a.attr(Seed.numberText(i)) == 0) {
				Lib.put(o, k, v);
				return;
			}
		}
		Lib.setResult(obj, Lib.key(k), v, obj);
	}

	static function forInNext(e:ForIn):Dynamic {
		while (e.i < e.keys.length) {
			var k = e.keys[e.i++];
			if (e.shape != null && (e.obj : JsObject).shape == e.shape || Lib.has(e.obj, k)) return k;
		}
		return UNINIT;
	}

	// an iterator's next value, or UNINIT where it is over; an iterator that
	// ended or threw is undefined on the stack from then on: not closed again
	static function iterNext(stack:Refs, at:Int):Dynamic {
		var it = stack[at];
		// (over already: no more next calls)
		if (Lib.same(it, Lib.undef())) return UNINIT;
		try {
			var r = Lib.call(stack[at + 1], it, []);
			if (!Lib.isObject(r)) Lib.error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
			if (Seed.truth(Lib.getNamed(r, "done"))) {
				stack[at] = Lib.undef();
				return UNINIT;
			}
			return Lib.getNamed(r, "value");
		} catch (e:Dynamic) {
			stack[at] = Lib.undef();
			throw e;
		}
	}

	static var brands = 0;
	static inline var BRAND = "\x00#brand@";

	static function privateSymbol(name:String):String return "\x00" + name + "@" + (brands++);

	// a class's brand, kept on the object its private methods are defined with (its prototype, or itself)
	static function brandOf(home:Dynamic, make:Bool):String {
		if (Lib.isObject(home) && Lib.privateHas(home, BRAND)) return Lib.privateGet(home, BRAND);
		if (!make) return null;
		var key = privateSymbol("#brand");
		Lib.privateDefine(home, BRAND, key, 3);
		return key;
	}

	static function addBrand(obj:Dynamic, home:Dynamic) {
		var key = brandOf(home, true);
		if (obj == null) return;
		if (Lib.privateHas(obj, key)) Lib.error("TypeError", "Cannot initialize private methods of class twice on the same object");
		Lib.privateDefine(obj, key, true, 3);
	}

	static function hasBrand(obj:Dynamic, fn:Dynamic):Bool {
		var c:Closure = (fn : JsFunction).code;
		var key = brandOf(c.home, false);
		return key != null && Lib.isObject(obj) && Lib.privateHas(obj, key);
	}

	static function defineClass(f:Frame, parent:Dynamic, b:Code, name:String, heritage:Bool):JsFunction {
		var protoParent:JsObject = Builtins.ObjectProto, ctorParent:JsObject = Builtins.FunctionProto;
		if (heritage) {
			if (parent == null) protoParent = null;
			else {
				if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Class extends value " + Lib.describe(parent) + " is not a constructor or null");
				var pp:Dynamic = Lib.get(parent, "prototype");
				if (pp != null && !Lib.isObject(pp)) Lib.error("TypeError", "Class extends value does not have valid prototype property " + Seed.text(pp));
				protoParent = pp;
				ctorParent = parent;
			}
		}
		var ctor = closure(b, f);
		ctor.proto = ctorParent;
		ctor.name = name;
		ctor.parent = heritage && parent != null ? parent : null;
		var proto = new JsObject(protoParent);
		proto.setOwn("constructor", ctor, Attr.HIDDEN);
		ctor.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		(ctor.code : Closure).home = proto;
		return ctor;
	}

	// (a call of a function the loop does not run itself: no list for up to three arguments, Lib's fixed entries)
	static function callOut(fn:Dynamic, self:Dynamic, S:Refs, N:Nums, T:Tags, at:Int, n:Int):Dynamic return switch n {
		case 0: Lib.call0(fn, self);
		case 1: Lib.call1(fn, self, boxAt(S, N, T, at));
		case 2: Lib.call2(fn, self, boxAt(S, N, T, at), boxAt(S, N, T, at + 1));
		case 3: Lib.call3(fn, self, boxAt(S, N, T, at), boxAt(S, N, T, at + 1), boxAt(S, N, T, at + 2));
		case _: Lib.call(fn, self, slice(S, N, T, at, n));
	}

	static function slice(stack:Refs, nums:Nums, tags:Tags, from:Int, n:Int):Array<Dynamic> {
		if (n == 0) return [];
		if (n == 1) return [boxAt(stack, nums, tags, from)];
		if (n == 2) return [boxAt(stack, nums, tags, from), boxAt(stack, nums, tags, from + 1)];
		if (n == 3) return [boxAt(stack, nums, tags, from), boxAt(stack, nums, tags, from + 1), boxAt(stack, nums, tags, from + 2)];
		var out = new Array<Dynamic>();
		out.resize(n);
		for (i in 0...n) out[i] = boxAt(stack, nums, tags, from + i);
		return out;
	}

	// the frame running (its callers by caller): what an error made now was made in
	// (when activeDepth >= 0, frames[activeDepth] is the active pooled frame — avoids
	// object-reference write barriers on every in-place call/return)
	static var current:Null<Frame> = null;
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_active_depth")
	#end
	static var activeDepth:Int = -1;

	static inline function activeFrame():Null<Frame>
		return activeDepth >= 0 ? frames[activeDepth] : current;

	// the frames running, innermost first: each one's code and where it is (its pc), pairs
	public static function trace(limit:Int):Array<Dynamic> {
		var out:Array<Dynamic> = [], f = activeFrame();
		while (f != null && limit-- > 0) {
			out.push(f.c.code);
			out.push(f.pc);
			f = f.caller;
		}
		return out;
	}

	// a trace's frames as V8 writes them (`f (url:line:column)`, 1-based)
	public static function traceText(t:Array<Dynamic>):Array<String> {
		var out = [], i = 0;
		while (i < t.length) {
			var b:Code = t[i], pc:Int = t[i + 1];
			i += 2;
			var at = b.offset(pc), x = b.text;
			if (x == null) continue;
			var place = (x.url ?? "<anonymous>") + (at < 0 ? "" : ":" + (x.line(at) + 1) + ":" + (x.column(at) + 1));
			out.push(b.name == null || b.name == "" || b.name.charAt(0) == "<" ? place : b.name + " (" + place + ")");
		}
		return out;
	}

	static function slowCmpNum(f:Frame, li:Int, q:Float, kind:Int):Bool {
		if (kind >= 4) return kind != 4;
		var bx = f.S[li], by:Dynamic = q;
		return if (kind == 0) Lib.relation(bx, by, "<")
			else if (kind == 1) Lib.relation(bx, by, "<=")
			else if (kind == 2) Lib.relation(bx, by, ">")
			else Lib.relation(bx, by, ">=");
	}

	static function slowCmpLocs(f:Frame, la:Int, lb:Int, kind:Int):Bool {
		var stack = f.S, nums = f.N, tags = f.T;
		if (kind >= 4) {
			if (tags[la] != tags[lb]) return kind != 4;
			var x:Dynamic = stack[la], y:Dynamic = stack[lb];
			if (x == null || y == null) return (kind == 4) == (x == null && y == null);
			return kind == 4 ? Seed.strictEq(x, y) : !Seed.strictEq(x, y);
		}
		var bx = boxAt(stack, nums, tags, la), by = boxAt(stack, nums, tags, lb);
		return if (kind == 0) Lib.relation(bx, by, "<")
			else if (kind == 1) Lib.relation(bx, by, "<=")
			else if (kind == 2) Lib.relation(bx, by, ">")
			else Lib.relation(bx, by, ">=");
	}

	static function slowIncLoc(f:Frame, i:Int, delta:Float):Void {
		var r = Operators.unary(delta > 0 ? Op.inc : Op.dec, f.S[i]);
		storeVal(f.S, f.N, f.T, i, r);
	}

	public static function slowIncRef(r:Ref):Void {
		var v:Dynamic = Operators.unary(Op.inc, r.v);
		r.isNum = Kind.number(v);
		if (r.isNum) r.n = v;
		else r.v = v;
	}

	static function slowAddLocLoc(f:Frame, d:Int, s:Int):Void {
		var ar = Seed.add(boxAt(f.S, f.N, f.T, d), boxAt(f.S, f.N, f.T, s));
		storeVal(f.S, f.N, f.T, d, ar);
	}

	static function slowLocSubNum(f:Frame, li:Int, q:Float, sp:Int):Void {
		var r = Operators.binary(Op.sub, f.S[li], q);
		storeVal(f.S, f.N, f.T, sp, r);
	}

	static function slowLocAddNum(f:Frame, li:Int, q:Float, sp:Int):Void {
		var ar = Seed.add(f.S[li], q);
		storeVal(f.S, f.N, f.T, sp, ar);
	}

	static function slowLocArrayEl(f:Frame, al:Int, il:Int, sp:Int):Void {
		var av = Lib.get(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il));
		storeVal(f.S, f.N, f.T, sp, av);
	}

	static function slowPutArrayElLocNum(f:Frame, al:Int, il:Int, nv:Float, strict:Bool):Void {
		if (strict) Lib.put(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il), nv);
		else sloppyPut(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il), nv);
	}

	static function icGetFound(site:Sites.Site, obj:JsObject, s:Shapes.Shape, stack:Refs, nums:Nums, tags:Tags, dst:Int, u:Dynamic):Bool {
		var fs = site.found;
		var fi = 0, fl = fs.length;
		var hit = false;
		while (fi < fl) {
			var fd = fs[fi++];
			if (fd.shape == s) {
				var fk = fd.kind;
				if (fk == Sites.Found.OWN) {
					storeVal(stack, nums, tags, dst, obj.getSlot(fd.slot));
					hit = true;
				} else if (fk == Sites.Found.ABSENT && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
					tags[dst] = false;
					stack[dst] = u;
					hit = true;
				} else if (fk == Sites.Found.PROTO && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
					storeVal(stack, nums, tags, dst, fd.holder.getSlot(fd.slot));
					hit = true;
				}
				break;
			}
		}
		return hit;
	}

	// (a property's constant: its name until the first use makes it a Site)
	static inline function sited(raw:Dynamic):Bool
		return !Kind.string(raw);

	static inline function ensureSite(consts:Vector<Dynamic>, ci:Int):Sites.Site {
		var raw:Dynamic = consts[ci];
		if (sited(raw)) return cast raw;
		var site = new Sites.Site(cast raw);
		consts[ci] = site;
		return site;
	}

	static function slowLocField(f:Frame, li:Int, site:Sites.Site, sp:Int):Void {
		var fv = Sites.get(boxAt(f.S, f.N, f.T, li), site);
		storeVal(f.S, f.N, f.T, sp, fv);
	}

	static function slowThisField(f:Frame, o:Dynamic, site:Sites.Site, sp:Int):Void {
		var fv = Sites.get(o, site);
		storeVal(f.S, f.N, f.T, sp, fv);
	}

	static function exec(root:Frame, thrown:Bool, error:Dynamic):Dynamic {
		#if (!helder.release && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (!thrown && root.pc == 0 && root.c.code.jitState == 2 && !root.c.code.isClassConstructor && !root.c.code.isDerivedClassConstructor) {
			var prevCurrent = current, prevActive = activeDepth;
			var caller = prevActive >= 0 ? frames[prevActive] : prevCurrent;
			if (root.caller != caller) root.caller = caller;
			current = root;
			activeDepth = root.depth;
			var ran = false;
			try {
				ran = helder.js.eval.jit.Jit.runGeneral(root);
			} catch (e:Dynamic) {
				current = prevCurrent;
				activeDepth = prevActive;
				top = root.savedTop;
				depth = root.depth;
				throw e;
			}
			current = prevCurrent;
			activeDepth = prevActive;
			if (ran) {
				return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
			}
		}
		#end
		var f = root;
		var prevCurrent = current, prevActive = activeDepth;
		var caller = prevActive >= 0 ? frames[prevActive] : prevCurrent;
		if (f.caller != caller) f.caller = caller;
		current = f;
		activeDepth = f.depth;
		while (true) {
			try {
				if (thrown) {
					thrown = false;
					throw error;
				}
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (f == root && f.pc == 0 && f.c.code.jitState == 5 && helder.js.eval.jit.SlotsJit.run(f)) {
					current = prevCurrent;
					activeDepth = prevActive;
					return helder.js.eval.jit.SlotsJit.outIsNum ? (helder.js.eval.jit.SlotsJit.outNum : Dynamic) : helder.js.eval.jit.SlotsJit.outVal;
				}
				#end
				var r = execLoop(root, f);
				current = prevCurrent;
				activeDepth = prevActive;
				return r;
			} catch (e:Dynamic) {
				// the nearest catch on the stack; unwind in-place frames down to root, closing for-of iterators on the way
				f = activeFrame();
				var handled = false;
				while (true) {
					activeDepth = f.depth;
					if (f.depth < 0) current = f;
					var b = f.c.code, stack = f.S, nums = f.N, tags = f.T, sp = f.sp;
					// (the catches of this frame only: below its stack are its locals and its callers')
					var bottom = f.stackBase;
					top = f.base + b.localCount + b.maxStack;
					if (f.depth >= 0) depth = f.depth + 1;
					while (sp > bottom) {
						sp--;
						if (tags[sp]) continue;
						var v:Dynamic = stack[sp];
						if (!Std.isOfType(v, CatchMark)) continue;
						var m:CatchMark = v;
						if (m.pos == 0) {
							sp -= 2;
							f.sp = sp;
							try Lib.close(stack[sp], true) catch (ce:Dynamic) {
								current = prevCurrent;
								activeDepth = prevActive;
								top = root.savedTop;
								if (root.depth >= 0) depth = root.depth;
								throw ce;
							}
						} else {
							sp = pushVal(stack, nums, tags, sp, e);
							f.sp = sp;
							f.pc = m.pos;
							handled = true;
							break;
						}
					}
					if (handled) break;
					if (f == root) {
						current = prevCurrent;
						activeDepth = prevActive;
						top = f.savedTop;
						if (f.depth >= 0) depth = f.depth;
						throw e;
					}
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
				}
			}
		}
	}

	static function execLoop(root:Frame, f:Frame):Dynamic {
		var c = f.c, b = c.code, code = b.code, consts:Consts = b.consts, numConsts = b.numConsts;
		var stack = f.S, nums = f.N, tags = f.T, L = f.base, refs = c.refs;
		var pc = f.pc, sp = f.sp;
		var u:Dynamic = Lib.undef();
		while (true) {
			switch code[pc++] {
				case Op.push_num:
					nums[sp] = numConsts[code[pc++]];
					tags[sp++] = true;
				case Op.push_const:
					stack[sp] = consts[code[pc++]];
					tags[sp++] = false;
				case Op.fclosure:
					stack[sp] = closure(consts[code[pc++]], f);
					tags[sp++] = false;
				case Op.undefined:
					stack[sp] = u;
					tags[sp++] = false;
				case Op.null_:
					stack[sp] = null;
					tags[sp++] = false;
				case Op.push_this:
					sp = pushVal(stack, nums, tags, sp, f.self);
				case Op.push_false:
					stack[sp] = false;
					tags[sp++] = false;
				case Op.push_true:
					stack[sp] = true;
					tags[sp++] = false;
				case Op.object:
					stack[sp] = new JsObject(Builtins.ObjectProto);
					tags[sp++] = false;
				case Op.special_object:
					f.pc = pc;
					f.sp = sp;
					stack[sp] = switch code[pc++] {
						case Special.ARGUMENTS: arguments(f.args, null, f.fn);
						case Special.MAPPED_ARGUMENTS: arguments(f.args, [for (i in 0...b.argCount) stack[L + i]], f.fn);
						case Special.VAR_OBJECT: new JsObject(null);
						case Special.THIS_FUNC: f.fn;
						case Special.NEW_TARGET: f.newTarget;
						case _: c.home;
					}
					tags[sp++] = false;
				case Op.rest:
					var first = code[pc++];
					stack[sp] = Lib.array(first < f.args.length ? f.args.slice(first) : []);
					tags[sp++] = false;
				case Op.drop:
					sp--;
				case Op.nip:
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					sp--;
				case Op.nip1:
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					sp--;
				case Op.dup:
					copySlot(stack, nums, tags, sp, sp - 1);
					sp++;
				case Op.dup1:
					// a b -> a a b
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					sp++;
				case Op.dup2:
					copySlot(stack, nums, tags, sp, sp - 2);
					copySlot(stack, nums, tags, sp + 1, sp - 1);
					sp += 2;
				case Op.dup3:
					copySlot(stack, nums, tags, sp, sp - 3);
					copySlot(stack, nums, tags, sp + 1, sp - 2);
					copySlot(stack, nums, tags, sp + 2, sp - 1);
					sp += 3;
				case Op.insert2:
					// obj a -> a obj a
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp);
					sp++;
				case Op.insert3:
					// obj prop a -> a obj prop a
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp);
					sp++;
				case Op.insert4:
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp);
					sp++;
				case Op.perm3:
					// obj a b -> a obj b
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					tags[sp - 3] = tt;
					if (tt) nums[sp - 3] = tn else stack[sp - 3] = t;
				case Op.perm4:
					// obj prop a b -> a obj prop b
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					tags[sp - 4] = tt;
					if (tt) nums[sp - 4] = tn else stack[sp - 4] = t;
				case Op.perm5:
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp - 5);
					tags[sp - 5] = tt;
					if (tt) nums[sp - 5] = tn else stack[sp - 5] = t;
				case Op.swap:
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				case Op.swap2:
					var tt1 = tags[sp - 4], t1 = tt1 ? null : stack[sp - 4], tn1 = tt1 ? nums[sp - 4] : 0;
					var tt2 = tags[sp - 3], t2 = tt2 ? null : stack[sp - 3], tn2 = tt2 ? nums[sp - 3] : 0;
					copySlot(stack, nums, tags, sp - 4, sp - 2);
					copySlot(stack, nums, tags, sp - 3, sp - 1);
					tags[sp - 2] = tt1;
					if (tt1) nums[sp - 2] = tn1 else stack[sp - 2] = t1;
					tags[sp - 1] = tt2;
					if (tt2) nums[sp - 1] = tn2 else stack[sp - 1] = t2;
				case Op.rot3l:
					// x a b -> a b x
					var tt = tags[sp - 3], t = tt ? null : stack[sp - 3], tn = tt ? nums[sp - 3] : 0;
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				case Op.rot3r:
					// a b x -> x a b
					var tt = tags[sp - 1], t = tt ? null : stack[sp - 1], tn = tt ? nums[sp - 1] : 0;
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					tags[sp - 3] = tt;
					if (tt) nums[sp - 3] = tn else stack[sp - 3] = t;
				case Op.rot4l:
					var tt = tags[sp - 4], t = tt ? null : stack[sp - 4], tn = tt ? nums[sp - 4] : 0;
					copySlot(stack, nums, tags, sp - 4, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				case Op.rot5l:
					var tt = tags[sp - 5], t = tt ? null : stack[sp - 5], tn = tt ? nums[sp - 5] : 0;
					copySlot(stack, nums, tags, sp - 5, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;

				case Op.call:
					var n = code[pc++];
					var argStart = sp - n;
					var fnIsNum = tags[argStart - 1];
					var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
					if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
						var jfn:JsFunction = cast fn;
						var cc:Closure = jfn.code;
						if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							#if !helder.release
							if (b.jitState == 4) helder.js.eval.jit.Jit.recordCallFeedback(b, pc - 2, cb);
							#end
							if (cb.jitState >= 0 && cb.jitState != 2 && cb.jitState != 5 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, n, cc.refs)) {
								if (helder.js.eval.jit.Jit.outUndef) {
									tags[argStart - 1] = false;
									stack[argStart - 1] = u;
								} else {
									tags[argStart - 1] = true;
									nums[argStart - 1] = helder.js.eval.jit.Jit.outNum;
								}
								sp = argStart;
								continue;
							}
							#end
							f.pc = pc;
							f.sp = argStart - 1;
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 1, invoke(jfn, u, stack, nums, tags, argStart, n, u));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cb.strict || cb.isArrow ? u : global(), u, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 5) {
								var prevActive = activeDepth;
								activeDepth = nf.depth;
								if (helder.js.eval.jit.SlotsJit.run(nf)) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									if (helder.js.eval.jit.SlotsJit.outIsNum) {
										tags[argStart - 1] = true;
										nums[argStart - 1] = helder.js.eval.jit.SlotsJit.outNum;
									} else {
										tags[argStart - 1] = false;
										var rv:Dynamic = helder.js.eval.jit.SlotsJit.outVal;
										stack[argStart - 1] = rv;
									}
									sp = argStart;
									continue;
								}
								activeDepth = prevActive;
							}
							#end
							#if (!helder.release && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 2) {
								var prevActive = activeDepth;
								activeDepth = nf.depth;
								var ran = false;
								try {
									ran = helder.js.eval.jit.Jit.runGeneral(nf);
								} catch (e:Dynamic) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									throw e;
								}
								if (ran) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									if (helder.js.eval.jit.Jit.outIsNum) {
										tags[argStart - 1] = true;
										nums[argStart - 1] = helder.js.eval.jit.Jit.outNum;
									} else {
										tags[argStart - 1] = false;
										var rv = helder.js.eval.jit.Jit.outVal;
										stack[argStart - 1] = rv;
									}
									sp = argStart;
									continue;
								}
								activeDepth = prevActive;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
						if (cc == null && jfn.fixed != null && n <= 3) {
							f.pc = pc;
							f.sp = sp;
							var r = switch n {
								case 0: jfn.fixed(u, u, u, u);
								case 1: jfn.fixed(u, boxAt(stack, nums, tags, argStart), u, u);
								case 2: jfn.fixed(u, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), u);
								case _: jfn.fixed(u, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), boxAt(stack, nums, tags, argStart + 2));
							};
							sp = pushVal(stack, nums, tags, argStart - 1, r);
							continue;
						}
						if (cc == null && jfn.native != null) {
							f.pc = pc;
							f.sp = sp;
							var r = jfn.native(u, n == 0 ? [] : slice(stack, nums, tags, argStart, n), u);
							sp = pushVal(stack, nums, tags, argStart - 1, r);
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var r = !fnIsNum && interpreted(fn) ? invoke(fn, u, stack, nums, tags, argStart, n, u) : !fnIsNum && callable(fn) ? callOut(fn, u, stack, nums, tags, argStart, n) : notFunction(b, pc - 2, boxAt(stack, nums, tags, argStart - 1));
					sp = pushVal(stack, nums, tags, argStart - 1, r);
				case Op.call_method:
					var n = code[pc++];
					var argStart = sp - n;
					var fnIsNum = tags[argStart - 1];
					var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
					if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
						var jfn:JsFunction = cast fn;
						var cc:Closure = jfn.code;
						if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							#if !helder.release
							if (b.jitState == 4) helder.js.eval.jit.Jit.recordCallFeedback(b, pc - 2, cb);
							#end
							if (cb.jitState >= 0 && cb.jitState != 2 && cb.jitState != 5 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, n, cc.refs)) {
								if (helder.js.eval.jit.Jit.outUndef) {
									tags[argStart - 2] = false;
									stack[argStart - 2] = u;
								} else {
									tags[argStart - 2] = true;
									nums[argStart - 2] = helder.js.eval.jit.Jit.outNum;
								}
								sp = argStart - 1;
								continue;
							}
							#end
							f.pc = pc;
							f.sp = argStart - 2;
							var rawSelf = boxAt(stack, nums, tags, argStart - 2);
							var cself = thisOf(cb, rawSelf);
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 2, invoke(jfn, rawSelf, stack, nums, tags, argStart, n, u));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cself, u, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 5) {
								var prevActive = activeDepth;
								activeDepth = nf.depth;
								if (helder.js.eval.jit.SlotsJit.run(nf)) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									if (helder.js.eval.jit.SlotsJit.outIsNum) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = helder.js.eval.jit.SlotsJit.outNum;
									} else {
										tags[argStart - 2] = false;
										var rv:Dynamic = helder.js.eval.jit.SlotsJit.outVal;
										stack[argStart - 2] = rv;
									}
									sp = argStart - 1;
									continue;
								}
								activeDepth = prevActive;
							}
							#end
							#if (!helder.release && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 2) {
								var prevActive = activeDepth;
								activeDepth = nf.depth;
								var ran = false;
								try {
									ran = helder.js.eval.jit.Jit.runGeneral(nf);
								} catch (e:Dynamic) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									throw e;
								}
								if (ran) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									if (helder.js.eval.jit.Jit.outIsNum) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = helder.js.eval.jit.Jit.outNum;
									} else {
										tags[argStart - 2] = false;
										var rv = helder.js.eval.jit.Jit.outVal;
										stack[argStart - 2] = rv;
									}
									sp = argStart - 1;
									continue;
								}
								activeDepth = prevActive;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
						if (cc == null && jfn.fixed != null && n <= 3) {
							if (!tags[argStart - 2]) {
								var recv:Dynamic = stack[argStart - 2];
								if (n == 0 && Std.isOfType(recv, JsArray)) {
									if (arrProtoCached != Builtins.ArrayProto) initArrayFast();
									if (jfn == arrPop) {
										var a:JsArray = cast recv;
										if (a.bits == 0 && a.shape == Shapes.array && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
											if (a.nums != null) {
												if (a.nums.length > 0) {
													var pv = a.nums.pop();
													a.length = a.nums.length;
													tags[argStart - 2] = true;
													nums[argStart - 2] = pv;
													sp = argStart - 1;
													continue;
												} else {
													tags[argStart - 2] = false;
													stack[argStart - 2] = u;
													sp = argStart - 1;
													continue;
												}
											} else if (a.items.length == a.length) {
												if (a.items.length == 0) {
													tags[argStart - 2] = false;
													stack[argStart - 2] = u;
													sp = argStart - 1;
													continue;
												}
												var pv:Dynamic = a.items[a.items.length - 1];
												if (!Lib.same(pv, Lib.hole)) {
													a.items.pop();
													a.length = a.items.length;
													sp = pushVal(stack, nums, tags, argStart - 2, pv);
													continue;
												}
											}
										}
									}
								} else if (Std.isOfType(recv, JsMap)) {
									if (mapProtoCached != Builtins.MapProto) initCollFast();
									var m:JsMap = cast recv;
									if (!m.weak) {
										if (!m.isSet) {
											if (jfn == mapGetFn && n == 1) {
												if (tags[argStart]) {
													var fk = nums[argStart];
													if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
														sp = pushVal(stack, nums, tags, argStart - 2, Collections.mapGetInt(m, Std.int(fk)));
														continue;
													}
												} else if (Kind.string(stack[argStart])) {
													sp = pushVal(stack, nums, tags, argStart - 2, Collections.mapGetStr(m, cast stack[argStart]));
													continue;
												}
											} else if (jfn == mapHasFn && n == 1) {
												if (tags[argStart]) {
													var fk = nums[argStart];
													if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
														tags[argStart - 2] = false;
														stack[argStart - 2] = Collections.mapHasInt(m, Std.int(fk));
														sp = argStart - 1;
														continue;
													}
												} else if (Kind.string(stack[argStart])) {
													tags[argStart - 2] = false;
													stack[argStart - 2] = Collections.mapHasStr(m, cast stack[argStart]);
													sp = argStart - 1;
													continue;
												}
											} else if (jfn == mapSetFn && n == 2) {
												if (tags[argStart]) {
													var fk = nums[argStart];
													if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
														Collections.mapPutInt(m, Std.int(fk), boxAt(stack, nums, tags, argStart + 1));
														tags[argStart - 2] = false;
														stack[argStart - 2] = m;
														sp = argStart - 1;
														continue;
													}
												} else if (Kind.string(stack[argStart])) {
													Collections.mapPutStr(m, cast stack[argStart], boxAt(stack, nums, tags, argStart + 1));
													tags[argStart - 2] = false;
													stack[argStart - 2] = m;
													sp = argStart - 1;
													continue;
												}
											}
										} else {
											if (jfn == setHasFn && n == 1) {
												if (tags[argStart]) {
													var fk = nums[argStart];
													if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
														tags[argStart - 2] = false;
														stack[argStart - 2] = Collections.mapHasInt(m, Std.int(fk));
														sp = argStart - 1;
														continue;
													}
												} else if (Kind.string(stack[argStart])) {
													tags[argStart - 2] = false;
													stack[argStart - 2] = Collections.mapHasStr(m, cast stack[argStart]);
													sp = argStart - 1;
													continue;
												}
											} else if (jfn == setAddFn && n == 1) {
												if (tags[argStart]) {
													var fk = nums[argStart];
													if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
														Collections.mapPutInt(m, Std.int(fk), u);
														tags[argStart - 2] = false;
														stack[argStart - 2] = m;
														sp = argStart - 1;
														continue;
													}
												} else if (Kind.string(stack[argStart])) {
													Collections.mapPutStr(m, cast stack[argStart], u);
													tags[argStart - 2] = false;
													stack[argStart - 2] = m;
													sp = argStart - 1;
													continue;
												}
											}
										}
									}
								} else if (n == 1 && tags[argStart]) {
									if (mathObjCached == null && Builtins.globals != null) initMathFast();
									if (jfn == mathSqrtFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.sqrt(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathAbsFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.abs(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathFloorFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.ffloor(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathCeilFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.fceil(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathRoundFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = helder.js.Numbers.round(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathSinFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.sin(nums[argStart]);
										sp = argStart - 1;
										continue;
									} else if (jfn == mathCosFn) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = Math.cos(nums[argStart]);
										sp = argStart - 1;
										continue;
									}
								}
							}
							f.pc = pc;
							f.sp = sp;
							var mself = boxAt(stack, nums, tags, argStart - 2);
							var r = switch n {
								case 0: jfn.fixed(mself, u, u, u);
								case 1: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), u, u);
								case 2: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), u);
								case _: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), boxAt(stack, nums, tags, argStart + 2));
							};
							sp = pushVal(stack, nums, tags, argStart - 2, r);
							continue;
						}
						if (cc == null && jfn.native != null) {
							if (arrProtoCached != Builtins.ArrayProto) initArrayFast();
							if (jfn == arrPush && n == 1 && !tags[argStart - 2] && Std.isOfType(stack[argStart - 2], JsArray)) {
								var a:JsArray = cast stack[argStart - 2];
								if (a.bits == 0 && a.shape == Shapes.array && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
									if (a.nums != null) {
										if (tags[argStart]) {
											a.nums.push(nums[argStart]);
											a.length = a.nums.length;
											tags[argStart - 2] = true;
											nums[argStart - 2] = a.length;
											sp = argStart - 1;
											continue;
										} else if (a.nums.length == 0 && a.length == 0) {
											a.items = [stack[argStart]];
											a.length = 1;
											tags[argStart - 2] = true;
											nums[argStart - 2] = 1;
											sp = argStart - 1;
											continue;
										}
									} else if (a.items.length == a.length) {
										a.items.push(boxAt(stack, nums, tags, argStart));
										a.length = a.items.length;
										tags[argStart - 2] = true;
										nums[argStart - 2] = a.length;
										sp = argStart - 1;
										continue;
									}
								}
							} else if (jfn == arrPop && n == 0 && !tags[argStart - 2] && Std.isOfType(stack[argStart - 2], JsArray)) {
								var a:JsArray = cast stack[argStart - 2];
								if (a.bits == 0 && a.shape == Shapes.array && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
									if (a.nums != null) {
										if (a.nums.length > 0) {
											var pv = a.nums.pop();
											a.length = a.nums.length;
											tags[argStart - 2] = true;
											nums[argStart - 2] = pv;
											sp = argStart - 1;
											continue;
										} else {
											tags[argStart - 2] = false;
											stack[argStart - 2] = u;
											sp = argStart - 1;
											continue;
										}
									} else if (a.items.length == a.length) {
										if (a.items.length == 0) {
											tags[argStart - 2] = false;
											stack[argStart - 2] = u;
											sp = argStart - 1;
											continue;
										}
										var pv = a.items[a.items.length - 1];
										if (!Lib.same(pv, Lib.hole)) {
											a.items.pop();
											a.length = a.items.length;
											sp = pushVal(stack, nums, tags, argStart - 2, pv);
											continue;
										}
									}
								}
							}
							f.pc = pc;
							f.sp = sp;
							var mself = boxAt(stack, nums, tags, argStart - 2);
							var r = jfn.native(mself, n == 0 ? [] : slice(stack, nums, tags, argStart, n), u);
							sp = pushVal(stack, nums, tags, argStart - 2, r);
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var mself = boxAt(stack, nums, tags, argStart - 2);
					var r = !fnIsNum && interpreted(fn) ? invoke(fn, mself, stack, nums, tags, argStart, n, u) : !fnIsNum && callable(fn) ? callOut(fn, mself, stack, nums, tags, argStart, n) : notFunction(b, pc - 2, boxAt(stack, nums, tags, argStart - 1));
					sp = pushVal(stack, nums, tags, argStart - 2, r);
				case Op.call_constructor:
					var n = code[pc++];
					var argStart = sp - n;
					if (!tags[argStart - 2] && !tags[argStart - 1] && Std.isOfType(stack[argStart - 2], JsFunction)) {
						var jfn:JsFunction = cast stack[argStart - 2];
						var target:Dynamic = stack[argStart - 1];
						var cc:Closure = jfn.code;
						if (cc != null && jfn == target && jfn.kind >= JsFunction.PLAIN && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 0 || cb.jitState == 6) helder.js.eval.jit.Jit.tryCompile(cb);
							#end
							f.pc = pc;
							f.sp = argStart - 2;
							var cself:Dynamic = !cb.isDerivedClassConstructor
								? (cb.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto)))
								: thisOf(cb, u);
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 2, invoke(jfn, u, stack, nums, tags, argStart, n, target));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cself, target, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 5) {
								var prevActive = activeDepth;
								activeDepth = nf.depth;
								if (helder.js.eval.jit.SlotsJit.run(nf)) {
									top = nf.savedTop;
									depth = nf.depth;
									activeDepth = prevActive;
									var rv:Dynamic = helder.js.eval.jit.SlotsJit.outIsNum ? null : helder.js.eval.jit.SlotsJit.outVal;
									if (!cb.isDerivedClassConstructor && (helder.js.eval.jit.SlotsJit.outIsNum || !Lib.isObject(rv))) {
										tags[argStart - 2] = false;
										stack[argStart - 2] = nf.self;
									} else if (helder.js.eval.jit.SlotsJit.outIsNum) {
										tags[argStart - 2] = true;
										nums[argStart - 2] = helder.js.eval.jit.SlotsJit.outNum;
									} else {
										tags[argStart - 2] = false;
										stack[argStart - 2] = rv;
									}
									sp = argStart - 1;
									continue;
								}
								activeDepth = prevActive;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fn:Dynamic = boxAt(stack, nums, tags, argStart - 2), target:Dynamic = boxAt(stack, nums, tags, argStart - 1);
					var r = interpreted(fn) && fn == target && (fn : JsFunction).kind >= JsFunction.PLAIN && (fn : JsFunction).bits & JsObject.PROXY == 0 ? invoke(fn, u, stack, nums, tags, argStart, n, target)
						: Lib.construct(fn, slice(stack, nums, tags, argStart, n), target);
					sp = pushVal(stack, nums, tags, argStart - 2, r);
				case Op.array_from:
					var n = code[pc++];
					sp -= n;
					if (n == 0) {
						stack[sp] = new JsArray(Builtins.ArrayProto, null, []);
						tags[sp++] = false;
					} else {
						var allNum = true;
						for (i in 0...n) if (!tags[sp + i]) {
							allNum = false;
							break;
						}
						if (allNum) {
							var an = new Array<Float>();
							an.resize(n);
							for (i in 0...n) an[i] = nums[sp + i];
							var a = new JsArray(Builtins.ArrayProto, null, an);
							a.length = n;
							stack[sp] = a;
							tags[sp++] = false;
						} else {
							stack[sp] = Lib.array(slice(stack, nums, tags, sp, n));
							tags[sp++] = false;
						}
					}
				case Op.apply:
					f.pc = pc;
					f.sp = sp;
					var magic = code[pc++];
					sp -= 3;
					var args = Lib.toList(boxAt(stack, nums, tags, sp + 2));
					var r = magic == 0 ? Lib.call(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), args) : Lib.construct(boxAt(stack, nums, tags, sp), args, boxAt(stack, nums, tags, sp + 1));
					sp = pushVal(stack, nums, tags, sp, r);
				case Op.eval:
					f.pc = pc;
					f.sp = sp;
					var n = code[pc++];
					var scope:EvalScope = consts[code[pc++]];
					var args = slice(stack, nums, tags, sp - n, n);
					sp -= n + 1;
					var r = evalCall(f, boxAt(stack, nums, tags, sp), args, scope);
					sp = pushVal(stack, nums, tags, sp, r);
				case Op.apply_eval:
					f.pc = pc;
					f.sp = sp;
					var scope:EvalScope = consts[code[pc++]];
					sp -= 2;
					var r = evalCall(f, boxAt(stack, nums, tags, sp), Lib.toList(boxAt(stack, nums, tags, sp + 1)), scope);
					sp = pushVal(stack, nums, tags, sp, r);
				case Op.global_decl:
					f.pc = pc;
					f.sp = sp;
					instantiate(f, consts[code[pc++]]);
				case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
					// (an object on the stack: the name done on it if it has it, else the object dropped)
					f.pc = pc;
					f.sp = sp;
					var op = code[pc - 1], name:String = consts[code[pc]], target = code[pc + 1], isWith = code[pc + 2] != 0;
					pc += 3;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					if (!withHas(o, name, isWith)) sp--;
					else {
						pc = target;
						switch op {
							case Op.with_get_var:
								var rv = Lib.has(o, name) ? Lib.getKey(o, name, o) : (b.strict ? Lib.error("ReferenceError", name + " is not defined") : u);
								storeVal(stack, nums, tags, sp - 1, rv);
							case Op.with_put_var:
								if (!Lib.has(o, name) && b.strict) Lib.error("ReferenceError", name + " is not defined");
								if (!Lib.setResult(o, name, boxAt(stack, nums, tags, sp - 2), o) && b.strict) Lib.error("TypeError", "Cannot assign to read only property '" + name + "'");
								sp -= 2;
							case Op.with_delete_var:
								var ok = Lib.removeResult(o, name);
								tags[sp - 1] = false;
								stack[sp - 1] = ok;
							case _:
								// (obj -> obj func: the object the call's this)
								var rv = Lib.has(o, name) ? Lib.getKey(o, name, o) : u;
								sp = pushVal(stack, nums, tags, sp, rv);
						}
					}
				case Op.return_:
					if (f == root) return boxAt(stack, nums, tags, sp - 1);
					var rt = tags[sp - 1], rv = rt ? null : stack[sp - 1], rn = rt ? nums[sp - 1] : 0;
					if (!Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor && (rt || !Lib.isObject(rv))) {
						rt = false;
						rv = f.self;
					}
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
					activeDepth = f.depth;
					c = f.c;
					b = c.code;
					code = b.code;
					consts = b.consts;
					numConsts = b.numConsts;
					L = f.base;
					refs = c.refs;
					pc = f.pc;
					sp = f.sp;
					tags[sp] = rt;
					if (rt) nums[sp++] = rn else {
						stack[sp] = rv;
						sp++;
					}
				case Op.return_async:
					return boxAt(stack, nums, tags, sp - 1);
				case Op.return_undef:
					if (f == root) return u;
					var retVal:Dynamic = !Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor ? f.self : u;
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
					activeDepth = f.depth;
					c = f.c;
					b = c.code;
					code = b.code;
					consts = b.consts;
					numConsts = b.numConsts;
					L = f.base;
					refs = c.refs;
					pc = f.pc;
					sp = f.sp;
					tags[sp] = false;
					stack[sp] = retVal;
					sp++;
				case Op.check_ctor_return:
					var isObj = !tags[sp - 1] && Lib.isObject(stack[sp - 1]);
					if (isObj) {
						tags[sp] = false;
						stack[sp++] = false;
					} else if (tags[sp - 1] || !Lib.same(stack[sp - 1], u)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Derived constructors may only return object or undefined");
					} else {
						tags[sp] = false;
						stack[sp++] = true;
					}
				case Op.check_ctor:
					if (Lib.same(f.newTarget, u)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Class constructor " + b.name + " cannot be invoked without 'new'");
					}
				case Op.init_ctor:
					f.pc = pc;
					f.sp = sp;
					var parent = Lib.prototypeOf(f.fn);
					if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Super constructor " + Seed.text(parent) + " of anonymous class is not a constructor");
					var cr = Lib.construct(parent, f.args, f.newTarget);
					tags[sp] = false;
					stack[sp++] = cr;
				case Op.throw_:
					f.pc = pc;
					f.sp = sp - 1;
					throw Frames.throwing(boxAt(stack, nums, tags, sp - 1));
				case Op.throw_error:
					f.pc = pc;
					f.sp = sp;
					throwError(consts[code[pc]], code[pc + 1]);
				case Op.regexp:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var re = Seed.libRegExp(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = false;
					stack[sp - 1] = re;
				case Op.get_super:
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					tags[sp - 1] = false;
					stack[sp - 1] = Lib.isObject(o) ? Lib.prototypeOf(o) : null;

				case Op.get_var:
					// (the cache's hit in line: lexical cell or global object's slot by its shape and key)
					var gc:GlobalCache = consts[code[pc++]];
					if (gc.epoch == lexEpoch) {
						var lr = gc.lex;
						if (lr != null) {
							if (lr.isNum) {
								tags[sp] = true;
								nums[sp++] = lr.n;
								continue;
							}
							if (Lib.same(lr.v, UNINIT)) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
							}
							tags[sp] = false;
							stack[sp++] = lr.v;
							continue;
						}
						var g = globalObject, s = g == null ? null : g.shape;
						if (s == gc.shape && s != null && s.version == gc.version) {
							sp = pushVal(stack, nums, tags, sp, g.getSlot(gc.slot));
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var gv = globalGet(gc, false);
					sp = pushVal(stack, nums, tags, sp, gv);
				case Op.get_var_undef:
					f.pc = pc;
					f.sp = sp;
					var gv = globalGet(consts[code[pc++]], true);
					sp = pushVal(stack, nums, tags, sp, gv);
				case Op.put_var:
					var gc:GlobalCache = consts[code[pc++]];
					sp--;
					if (gc.epoch == lexEpoch) {
						var lr = gc.lex;
						if (lr != null) {
							if (!lr.isNum && Lib.same(lr.v, UNINIT)) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
							}
							if (lr.isConst) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("TypeError", "Assignment to constant variable '" + gc.name + "'");
							}
							if (tags[sp]) {
								lr.isNum = true;
								lr.n = nums[sp];
							} else {
								lr.isNum = false;
								lr.v = stack[sp];
							}
							continue;
						}
						var g = globalObject, s = g == null ? null : g.shape;
						if (s == gc.shape && s != null && s.version == gc.version && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0) {
							g.setSlot(gc.slot, boxAt(stack, nums, tags, sp));
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					globalPut(gc, boxAt(stack, nums, tags, sp), b.strict, false);
				case Op.put_var_init:
					f.pc = pc;
					f.sp = sp - 1;
					sp--;
					globalPut(consts[code[pc++]], boxAt(stack, nums, tags, sp), b.strict, true);
				case Op.delete_var:
					f.pc = pc;
					f.sp = sp;
					var dr = deleteVar(consts[code[pc++]]);
					tags[sp] = false;
					stack[sp++] = dr;

				case Op.get_field:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp - 1] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								storeVal(stack, nums, tags, sp - 1, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								storeVal(stack, nums, tags, sp - 1, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp - 1, u)) continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, ci));
					storeVal(stack, nums, tags, sp - 1, fv);
				case Op.get_length:
					if (!tags[sp - 1]) {
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsArray)) {
							pc++;
							tags[sp - 1] = true;
							nums[sp - 1] = (o : JsArray).length;
							continue;
						}
						if (Kind.string(o)) {
							pc++;
							tags[sp - 1] = true;
							nums[sp - 1] = (o : String).length;
							continue;
						}
						if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							if (ta.shape == Shapes.typed && ta.proto != null && Shapes.epoch == cleanArrayEpoch) {
								pc++;
								tags[sp - 1] = true;
								nums[sp - 1] = ta.length();
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var lv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, code[pc++]));
					storeVal(stack, nums, tags, sp - 1, lv);
				case Op.get_field2:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp - 1] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
								sp++;
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, ci));
					sp = pushVal(stack, nums, tags, sp, fv);
				case Op.put_field:
					sp -= 2;
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								obj.setSlot(site.ownSlot, boxAt(stack, nums, tags, sp + 1));
								continue;
							}
							var fs = site.found;
							var fi = 0, fl = fs.length, hit = false;
							while (fi < fl) {
								var fd = fs[fi++];
								if (fd.shape == s) {
									var fk = fd.kind;
									if (fk == Sites.Found.SET) {
										obj.setSlot(fd.slot, boxAt(stack, nums, tags, sp + 1));
										hit = true;
									} else if (fk == Sites.Found.ADD && fd.epoch == Shapes.epoch && fd.proto == obj.proto && obj.bits & JsObject.NOT_EXTENSIBLE == 0) {
										obj.pushSlot(fd.slot, boxAt(stack, nums, tags, sp + 1));
										obj.shape = fd.next;
										if (obj.bits & JsObject.WATCHED != 0) Shapes.epoch++;
										hit = true;
									}
									break;
								}
							}
							if (hit) continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					Sites.put(boxAt(stack, nums, tags, sp), ensureSite(b.consts, ci), boxAt(stack, nums, tags, sp + 1), !b.strict);
				case Op.get_array_el:
					sp--;
					if (!tags[sp - 1]) {
						if (tags[sp]) {
							var o:Dynamic = stack[sp - 1];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[sp];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx) {
									if (a.nums != null && idx < a.nums.length) {
										tags[sp - 1] = true;
										nums[sp - 1] = a.nums[idx];
										continue;
									}
									if (a.nums == null && idx < a.items.length) {
										var el:Dynamic = a.items[idx];
										if (!Lib.same(el, Lib.hole)) {
											storeVal(stack, nums, tags, sp - 1, el);
											continue;
										}
									}
								}
							} else if (Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[sp];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										tags[sp - 1] = true;
										nums[sp - 1] = TypedArrays.read(ta, idx);
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[sp - 1], JsObject) && Kind.string(stack[sp])) {
							var obj:JsObject = cast stack[sp - 1];
							if (obj.bits & JsObject.PROXY == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[sp]);
								if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
									storeVal(stack, nums, tags, sp - 1, obj.getSlot(slot));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var av = Lib.get(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					storeVal(stack, nums, tags, sp - 1, av);
				case Op.get_array_el2:
					if (tags[sp - 1] && !tags[sp - 2]) {
						var o:Dynamic = stack[sp - 2];
						if (Std.isOfType(o, JsArray)) {
							var a:JsArray = cast o;
							var fi = nums[sp - 1];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx) {
								if (a.nums != null && idx < a.nums.length) {
									tags[sp - 1] = true;
									nums[sp - 1] = a.nums[idx];
									continue;
								}
								if (a.nums == null && idx < a.items.length) {
									var el:Dynamic = a.items[idx];
									if (!Lib.same(el, Lib.hole)) {
										storeVal(stack, nums, tags, sp - 1, el);
										continue;
									}
								}
							}
						} else if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							var fi = nums[sp - 1];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
								var data = ta.buffer.data;
								var len = ta.count;
								if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
									tags[sp - 1] = true;
									nums[sp - 1] = TypedArrays.read(ta, idx);
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var av = Lib.get(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1));
					storeVal(stack, nums, tags, sp - 1, av);
				case Op.get_array_el3:
					// obj prop -> obj key value
					f.pc = pc;
					f.sp = sp;
					var o = boxAt(stack, nums, tags, sp - 2);
					var rawK = boxAt(stack, nums, tags, sp - 1);
					if (o == null || Lib.same(o, u)) Lib.get(o, rawK);
					var k = propKey(rawK);
					storeVal(stack, nums, tags, sp - 1, k);
					var av = Lib.get(o, k);
					sp = pushVal(stack, nums, tags, sp, av);
				case Op.put_array_el:
					sp -= 3;
					if (!tags[sp]) {
						if (tags[sp + 1]) {
							var o:Dynamic = stack[sp];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[sp + 1];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
									if (a.nums != null) {
										if (tags[sp + 2]) {
											var nv = nums[sp + 2];
											if (idx < a.nums.length) {
												a.nums[idx] = nv;
												continue;
											}
											if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
												a.nums.push(nv);
												a.length = a.nums.length;
												continue;
											}
										} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
											a.items = [stack[sp + 2]];
											a.length = 1;
											continue;
										}
									} else {
										if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
											a.items[idx] = boxAt(stack, nums, tags, sp + 2);
											continue;
										}
										if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
											a.items.push(boxAt(stack, nums, tags, sp + 2));
											if (idx >= a.length) a.length = idx + 1;
											continue;
										}
									}
								}
							} else if (tags[sp + 2] && Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[sp + 1];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										TypedArrays.write(ta, idx, nums[sp + 2]);
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[sp], JsObject) && Kind.string(stack[sp + 1])) {
							var obj:JsObject = cast stack[sp];
							if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[sp + 1]);
								if (slot >= 0 && s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
									obj.setSlot(slot, boxAt(stack, nums, tags, sp + 2));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					if (b.strict) Lib.put(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), boxAt(stack, nums, tags, sp + 2));
					else sloppyPut(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), boxAt(stack, nums, tags, sp + 2));
				case Op.get_super_value:
					// this proto key -> value
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					var p:Dynamic = boxAt(stack, nums, tags, sp);
					var sv = p == null ? u : Lib.getKey(p, Lib.key(boxAt(stack, nums, tags, sp + 1)), boxAt(stack, nums, tags, sp - 1));
					storeVal(stack, nums, tags, sp - 1, sv);
				case Op.put_super_value:
					// this proto key value ->
					f.pc = pc;
					f.sp = sp;
					sp -= 4;
					var p:Dynamic = boxAt(stack, nums, tags, sp + 1), k = Lib.key(boxAt(stack, nums, tags, sp + 2));
					var selfVal = boxAt(stack, nums, tags, sp);
					if (!Lib.setResult(p == null ? selfVal : p, k, boxAt(stack, nums, tags, sp + 3), selfVal)) Lib.error("TypeError", "Cannot assign to read only property '" + k + "'");
				case Op.define_field:
					var name:String = consts[code[pc++]];
					sp--;
					if (!tags[sp - 1] && Std.isOfType(stack[sp - 1], JsObject)) {
						var obj:JsObject = cast stack[sp - 1];
						if (obj.form == Form.PLAIN && obj.bits == 0 && !obj.shape.dict && obj.layout == null) {
							var s = obj.shape;
							var slot = s.keys.length == 0 ? -1 : s.slotOf(name);
							if (slot < 0) {
								var next = s.with(name, 0, Shapes.KEYS, false);
								if (next != null) {
									obj.pushSlot(s.keys.length, boxAt(stack, nums, tags, sp));
									obj.shape = next;
									continue;
								}
							} else if (s.attrs[slot] == 0) {
								obj.setSlot(slot, boxAt(stack, nums, tags, sp));
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp + 1;
					Lib.defineOwn(boxAt(stack, nums, tags, sp - 1), name, boxAt(stack, nums, tags, sp));
				case Op.set_name:
					setName(boxAt(stack, nums, tags, sp - 1), consts[code[pc++]]);
				case Op.set_name_computed:
					f.pc = pc;
					f.sp = sp;
					setName(boxAt(stack, nums, tags, sp - 1), Symbols.functionName(Lib.key(boxAt(stack, nums, tags, sp - 2))));
				case Op.set_proto:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var p:Dynamic = boxAt(stack, nums, tags, sp);
					if (p == null || Lib.isObject(p)) Lib.setPrototype(boxAt(stack, nums, tags, sp - 1), p);
				case Op.set_home_object:
					if (!tags[sp - 1]) {
						var fn:Dynamic = stack[sp - 1];
						if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null) ((fn : JsFunction).code : Closure).home = stack[sp - 2];
					}
				case Op.define_array_el:
					f.pc = pc;
					f.sp = sp;
					sp--;
					Lib.defineOwn(boxAt(stack, nums, tags, sp - 2), Lib.key(boxAt(stack, nums, tags, sp - 1)), boxAt(stack, nums, tags, sp));
				case Op.append:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var ai = append(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = true;
					nums[sp - 1] = ai;
				case Op.copy_data_properties:
					f.pc = pc;
					f.sp = sp;
					var mask = code[pc++];
					copyDataProperties(boxAt(stack, nums, tags, sp - 1 - (mask & 3)), boxAt(stack, nums, tags, sp - 1 - (mask >> 2 & 7)), boxAt(stack, nums, tags, sp - 1 - (mask >> 5 & 7)));
				case Op.define_method:
					f.pc = pc;
					f.sp = sp;
					sp--;
					defineMethod(f, boxAt(stack, nums, tags, sp - 1), consts[code[pc]], boxAt(stack, nums, tags, sp), code[pc + 1]);
					pc += 2;
				case Op.define_method_computed:
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					defineMethod(f, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), code[pc++]);

				case Op.get_loc:
					var i = L + code[pc++];
					if (tags[i]) {
						tags[sp] = true;
						nums[sp++] = nums[i];
					} else {
						tags[sp] = false;
						var v = stack[i];
						stack[sp] = v;
						sp++;
					}
				case Op.put_loc:
					var i = L + code[pc++];
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.set_loc:
					var i = L + code[pc++];
					if (tags[sp - 1]) {
						tags[i] = true;
						nums[i] = nums[sp - 1];
					} else {
						tags[i] = false;
						stack[i] = stack[sp - 1];
					}
				case Op.set_loc_uninitialized:
					var i = L + code[pc++];
					tags[i] = false;
					stack[i] = UNINIT;
				case Op.get_loc_check:
					var idx = code[pc++];
					var i = L + idx;
					if (tags[i]) {
						tags[sp] = true;
						nums[sp++] = nums[i];
					} else {
						var v = stack[i];
						if (Lib.same(v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitialized(b, idx);
						}
						tags[sp] = false;
						stack[sp++] = v;
					}
				case Op.put_loc_check:
					var idx = code[pc++];
					var i = L + idx;
					if (!tags[i] && Lib.same(stack[i], UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitialized(b, idx);
					}
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.put_loc_check_init:
					var idx = code[pc++];
					var i = L + idx;
					if (tags[i] || !Lib.same(stack[i], UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.get_cell:
					var r:Ref = stack[L + code[pc++]];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						tags[sp] = false;
						stack[sp++] = r.v;
					}
				case Op.put_cell:
					sp--;
					var r:Ref = stack[L + code[pc++]];
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.set_cell:
					var r:Ref = stack[L + code[pc++]];
					if (tags[sp - 1]) {
						r.isNum = true;
						r.n = nums[sp - 1];
					} else {
						r.isNum = false;
						r.v = stack[sp - 1];
					}
				case Op.get_cell_check:
					var idx = code[pc++];
					var r:Ref = stack[L + idx];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						if (Lib.same(r.v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitialized(b, idx);
						}
						tags[sp] = false;
						stack[sp++] = r.v;
					}
				case Op.put_cell_check:
					var idx = code[pc++];
					var r:Ref = stack[L + idx];
					if (!r.isNum && Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitialized(b, idx);
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.put_cell_check_init:
					var r:Ref = stack[L + code[pc++]];
					if (r.isNum || !Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.new_cell:
					var i = L + code[pc++];
					var isN = tags[i];
					tags[i] = false;
					stack[i] = new Ref(isN ? null : stack[i], isN ? nums[i] : 0, isN);
				case Op.close_loc:
					var i = L + code[pc++];
					var r:Ref = stack[i];
					stack[i] = new Ref(r.v, r.n, r.isNum);
				case Op.get_var_ref:
					var r = refs[code[pc++]];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						tags[sp] = false;
						var v = r.v;
						stack[sp] = v;
						sp++;
					}
				case Op.put_var_ref:
					sp--;
					var r = refs[code[pc++]];
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.set_var_ref:
					var r = refs[code[pc++]];
					if (tags[sp - 1]) {
						r.isNum = true;
						r.n = nums[sp - 1];
					} else {
						r.isNum = false;
						r.v = stack[sp - 1];
					}
				case Op.get_var_ref_check:
					var idx = code[pc++];
					var r = refs[idx];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						if (Lib.same(r.v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitializedRef(b, idx);
						}
						tags[sp] = false;
						var v = r.v;
						stack[sp] = v;
						sp++;
					}
				case Op.put_var_ref_check:
					var idx = code[pc++];
					var r = refs[idx];
					if (!r.isNum && Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitializedRef(b, idx);
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.put_var_ref_check_init:
					var r = refs[code[pc++]];
					if (r.isNum || !Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}

				case Op.cmp_jump:
					sp -= 2;
					var kind = code[pc], r:Bool;
					if (tags[sp] && tags[sp + 1]) {
						var p = nums[sp], q = nums[sp + 1];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpLocs(f, sp, sp + 1, kind);
					}
					if (r == (code[pc + 1] != 0)) {
						var t = code[pc + 2];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							f.sp = sp;
							var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
							if (osrRes == 1) {
								if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
								f = finishOsrReturn(f, b, u);
								c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
								L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
								continue;
							} else if (osrRes == 2) {
								pc = f.pc; sp = f.sp;
								continue;
							}
						}
						#end
						pc = t;
					} else pc += 3;
				case Op.if_false:
					if (truthAt(stack, nums, tags, --sp, u)) pc++;
					else {
						var t = code[pc];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							f.sp = sp;
							var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
							if (osrRes == 1) {
								if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
								f = finishOsrReturn(f, b, u);
								c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
								L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
								continue;
							} else if (osrRes == 2) {
								pc = f.pc; sp = f.sp;
								continue;
							}
						}
						#end
						pc = t;
					}
				case Op.if_true:
					if (truthAt(stack, nums, tags, --sp, u)) {
						var t = code[pc];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							f.sp = sp;
							var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
							if (osrRes == 1) {
								if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
								f = finishOsrReturn(f, b, u);
								c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
								L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
								continue;
							} else if (osrRes == 2) {
								pc = f.pc; sp = f.sp;
								continue;
							}
						}
						#end
						pc = t;
					} else pc++;
				case Op.goto_:
					var t = code[pc];
					#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
					if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
						f.pc = t;
						f.sp = sp;
						var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
						if (osrRes == 1) {
							if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
							f = finishOsrReturn(f, b, u);
							c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
							L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
							continue;
						} else if (osrRes == 2) {
							pc = f.pc; sp = f.sp;
							continue;
						}
					}
					#end
					pc = t;
				case Op.catch_:
					tags[sp] = false;
					stack[sp++] = consts[code[pc++]];
				case Op.gosub:
					tags[sp] = true;
					nums[sp++] = pc + 1;
					pc = code[pc];
				case Op.ret:
					pc = Std.int(nums[--sp]);
				case Op.nip_catch:
					var i = sp - 2;
					while (i >= 0 && (tags[i] || !Std.isOfType(stack[i], CatchMark))) i--;
					copySlot(stack, nums, tags, i, sp - 1);
					sp = i + 1;

				case Op.to_object:
					f.pc = pc;
					f.sp = sp;
					var o = Lib.toObject(boxAt(stack, nums, tags, sp - 1));
					tags[sp - 1] = false;
					stack[sp - 1] = o;
				case Op.to_propkey:
					if (!tags[sp - 1] && !Kind.string(stack[sp - 1])) {
						f.pc = pc;
						f.sp = sp;
						var k = Lib.key(stack[sp - 1]);
						tags[sp - 1] = false;
						stack[sp - 1] = k;
					}

				case Op.for_in_start:
					f.pc = pc;
					f.sp = sp;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					var keys:JsArray = Lib.forInKeys(o);
					tags[sp - 1] = false;
					stack[sp - 1] = new ForIn(o == null || Lib.same(o, u) ? o : Lib.toObject(o), keys.nums == null ? keys.items : Lib.toList(keys));
				case Op.for_in_next:
					f.pc = pc;
					f.sp = sp;
					var k = forInNext(stack[sp - 1]);
					if (Lib.same(k, UNINIT)) {
						tags[sp] = false;
						stack[sp++] = u;
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						sp = pushVal(stack, nums, tags, sp, k);
						tags[sp] = false;
						stack[sp++] = false;
					}
				case Op.for_of_start:
					f.pc = pc;
					f.sp = sp;
					var it = Lib.iterator(boxAt(stack, nums, tags, sp - 1));
					var nextFn = Lib.getNamed(it, "next");
					tags[sp - 1] = false;
					stack[sp - 1] = it;
					tags[sp] = false;
					stack[sp++] = nextFn;
					tags[sp] = false;
					stack[sp++] = ITER_MARK;
				case Op.for_of_next:
					f.pc = pc;
					f.sp = sp;
					var v = iterNext(stack, sp - 3 - code[pc++]);
					if (Lib.same(v, UNINIT)) {
						tags[sp] = false;
						stack[sp++] = u;
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						sp = pushVal(stack, nums, tags, sp, v);
						tags[sp] = false;
						stack[sp++] = false;
					}
				case Op.for_await_of_start:
					f.pc = pc;
					f.sp = sp;
					var it = Promises.asyncIterator(boxAt(stack, nums, tags, sp - 1));
					var nextFn = Lib.getNamed(it, "next");
					tags[sp - 1] = false;
					stack[sp - 1] = it;
					tags[sp] = false;
					stack[sp++] = nextFn;
					tags[sp] = false;
					stack[sp++] = ITER_MARK;
				case Op.for_await_of_next:
					f.pc = pc;
					f.sp = sp;
					var nr = Lib.call(stack[sp - 2], stack[sp - 3], []);
					sp = pushVal(stack, nums, tags, sp, nr);
				case Op.iterator_get_value_done:
					f.pc = pc;
					f.sp = sp;
					var r:Dynamic = boxAt(stack, nums, tags, sp - 1);
					if (!Lib.isObject(r)) Lib.error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
					var done = Seed.truth(Lib.getNamed(r, "done"));
					var val = done ? u : Lib.getNamed(r, "value");
					storeVal(stack, nums, tags, sp - 1, val);
					// (an iterator that is over is not closed: undefined in its place, iter next catch value)
					if (done) {
						tags[sp - 4] = false;
						stack[sp - 4] = u;
					}
					tags[sp] = false;
					stack[sp++] = done;
				case Op.iterator_next:
					// iter next _ value -> iter next _ result
					f.pc = pc;
					f.sp = sp;
					var nr = Lib.call(stack[sp - 3], stack[sp - 4], [boxAt(stack, nums, tags, sp - 1)]);
					storeVal(stack, nums, tags, sp - 1, nr);
				case Op.iterator_call:
					// iter next _ value -> iter next _ result, whether there was no such method
					f.pc = pc;
					f.sp = sp;
					var flags = code[pc++];
					var method:Dynamic = Lib.getNamed(stack[sp - 4], flags & 1 != 0 ? "throw" : "return");
					if (method == null || Lib.same(method, u)) {
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						var nr = Lib.call(method, stack[sp - 4], flags & 2 != 0 ? [] : [boxAt(stack, nums, tags, sp - 1)]);
						storeVal(stack, nums, tags, sp - 1, nr);
						tags[sp] = false;
						stack[sp++] = false;
					}
				case Op.yield_star:
					// (the inner result's value: the generator makes its own result of it)
					f.pc = pc;
					f.sp = sp;
					var v = Lib.getNamed(boxAt(stack, nums, tags, sp - 1), "value");
					f.stopped = 2;
					Async.suspend(f.gen, 0, 0, "");
					return v;
				case Op.async_yield_star:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 2;
					Async.suspend(f.gen, 0, 0, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.to_string:
					if (tags[sp - 1]) {
						tags[sp - 1] = false;
						stack[sp - 1] = Seed.numberText(nums[sp - 1]);
					} else {
						var v:Dynamic = stack[sp - 1];
						if (!Kind.string(v)) {
							f.pc = pc;
							f.sp = sp;
							var sv = Seed.text(v);
							stack[sp - 1] = sv;
						}
					}
				case Op.private_symbol:
					tags[sp] = false;
					stack[sp++] = privateSymbol(consts[code[pc++]]);
				case Op.get_private_field:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var pv = Lib.privateGet(boxAt(stack, nums, tags, sp - 1), stack[sp]);
					storeVal(stack, nums, tags, sp - 1, pv);
				case Op.put_private_field:
					// obj value key ->
					f.pc = pc;
					f.sp = sp;
					sp -= 3;
					Lib.privateSet(boxAt(stack, nums, tags, sp), stack[sp + 2], boxAt(stack, nums, tags, sp + 1));
				case Op.define_private_field:
					// obj key value -> obj
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					Lib.privateDefine(boxAt(stack, nums, tags, sp - 1), stack[sp], boxAt(stack, nums, tags, sp + 1), 0);
				case Op.private_in:
					// obj key -> whether it has it (a method or an accessor: its class's brand)
					f.pc = pc;
					f.sp = sp;
					sp--;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1), k:Dynamic = stack[sp];
					if (!Lib.isObject(o)) Lib.error("TypeError", "Cannot use 'in' operator to search for a private member in " + Seed.text(o));
					tags[sp - 1] = false;
					stack[sp - 1] = Std.isOfType(k, JsFunction) ? hasBrand(o, k) : Lib.privateHas(o, k);
				case Op.add_brand:
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					addBrand(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1));
				case Op.check_brand:
					if (!hasBrand(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1))) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Receiver must be an instance of the class that declares the private member");
					}
				case Op.define_class | Op.define_class_computed:
					// parent code -> constructor prototype (computed: the name's key under them)
					f.pc = pc;
					f.sp = sp;
					var computed = code[pc - 1] == Op.define_class_computed;
					var name:String = computed ? Symbols.functionName(Lib.key(boxAt(stack, nums, tags, sp - 3))) : consts[code[pc]];
					var ctor = defineClass(f, boxAt(stack, nums, tags, sp - 2), stack[sp - 1], name, code[pc + 1] & 1 != 0);
					pc += 2;
					tags[sp - 2] = false;
					stack[sp - 2] = ctor;
					tags[sp - 1] = false;
					stack[sp - 1] = ctor.getOwn("prototype");
				case Op.iterator_check_object:
					var v = boxAt(stack, nums, tags, sp - 1);
					if (!Lib.isObject(v)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Iterator result " + Seed.text(v) + " is not an object");
					}
				case Op.iterator_close:
					f.pc = pc;
					f.sp = sp - 3;
					sp -= 3;
					Lib.close(stack[sp], false);

				case Op.neg:
					if (tags[sp - 1]) {
						nums[sp - 1] = -nums[sp - 1];
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.neg, stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.plus:
					if (!tags[sp - 1]) {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.plus, stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.dec:
					if (tags[sp - 1]) {
						nums[sp - 1] = nums[sp - 1] - 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.dec, stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.inc:
					if (tags[sp - 1]) {
						nums[sp - 1] = nums[sp - 1] + 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.inc, stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.post_dec:
					if (tags[sp - 1]) {
						tags[sp] = true;
						nums[sp] = nums[sp - 1] - 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var v = Operators.toNumeric(stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, v);
						storeVal(stack, nums, tags, sp, Operators.unary(Op.dec, v));
					}
					sp++;
				case Op.post_inc:
					if (tags[sp - 1]) {
						tags[sp] = true;
						nums[sp] = nums[sp - 1] + 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var v = Operators.toNumeric(stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, v);
						storeVal(stack, nums, tags, sp, Operators.unary(Op.inc, v));
					}
					sp++;
				case Op.not:
					if (tags[sp - 1]) {
						nums[sp - 1] = ~toInt32At(stack, nums, tags, sp - 1);
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.not, stack[sp - 1]);
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.lnot:
					var res = !truthAt(stack, nums, tags, sp - 1, u);
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.typeof_:
					var tstr = tags[sp - 1] ? "number" : Seed.typeOf(stack[sp - 1]);
					tags[sp - 1] = false;
					stack[sp - 1] = tstr;
				case Op.delete_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var ok = deleteProperty(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), b.strict);
					tags[sp - 1] = false;
					stack[sp - 1] = ok;

				case Op.add:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] + nums[sp];
					} else if (!tags[sp - 1] && !tags[sp] && Kind.string(stack[sp - 1]) && Kind.string(stack[sp])) {
						stack[sp - 1] = (stack[sp - 1] : String) + (stack[sp] : String);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var ar = Seed.add(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, ar);
					}
				case Op.sub:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] - nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.sub, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.mul:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] * nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.mul, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.div:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] / nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.div, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.mod:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						var x = nums[sp - 1], y = nums[sp];
						// (two small non-negative integers: an integer remainder, no fmod)
						if (x > 0 && y > 0 && x < 2147483648.0 && y < 2147483648.0 && x == Math.ffloor(x) && y == Math.ffloor(y)) {
							nums[sp - 1] = Std.int(x) % Std.int(y);
						} else nums[sp - 1] = Seed.modulo(x, y);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.mod, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.pow:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = Seed.power(nums[sp - 1], nums[sp]);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.pow, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.shl:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) << (toInt32At(stack, nums, tags, sp) & 31);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.shl, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.sar:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) >> (toInt32At(stack, nums, tags, sp) & 31);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.sar, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.shr:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						var u32 = toInt32At(stack, nums, tags, sp - 1) >>> (toInt32At(stack, nums, tags, sp) & 31);
						nums[sp - 1] = u32 < 0 ? u32 + 4294967296.0 : u32;
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.shr, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.lt:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] < nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), "<");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.lte:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] <= nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), "<=");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.gt:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] > nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), ">");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.gte:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] >= nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), ">=");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.instanceof_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var res = Lib.instanceOf(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.in_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var rObj = boxAt(stack, nums, tags, sp);
					if (!Lib.isObject(rObj)) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(Lib.key(boxAt(stack, nums, tags, sp - 1))) + "' in " + Seed.text(rObj));
					var res = Lib.has(rObj, boxAt(stack, nums, tags, sp - 1));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.eq:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] == nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Seed.looseEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.neq:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] != nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = !Seed.looseEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.strict_eq:
					sp--;
					var res = tags[sp - 1] && tags[sp] ? nums[sp - 1] == nums[sp] : (tags[sp - 1] != tags[sp] ? false : Seed.strictEq(stack[sp - 1], stack[sp]));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.strict_neq:
					sp--;
					var res = tags[sp - 1] && tags[sp] ? nums[sp - 1] != nums[sp] : (tags[sp - 1] != tags[sp] ? true : !Seed.strictEq(stack[sp - 1], stack[sp]));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.and:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) & toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.and, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.xor:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) ^ toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.xor, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.or:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) | toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.or, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.is_undefined_or_null:
					var res = !tags[sp - 1] && (stack[sp - 1] == null || Lib.same(stack[sp - 1], u));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.is_undefined:
					var res = !tags[sp - 1] && Lib.same(stack[sp - 1], u);
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.is_null:
					var res = !tags[sp - 1] && stack[sp - 1] == null;
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.nop:

				case Op.import_:
					// (import(): Modules' when it is there, a rejection where it is not)
					f.pc = pc;
					f.sp = sp;
					var spec = boxAt(stack, nums, tags, sp - 1);
					var pr = dynamicImport != null ? dynamicImport(spec, b.url)
						: Lib.callNamed(Builtins.global("Promise"), "reject", [Builtins.makeError("TypeError", "import() is not supported here")]);
					tags[sp - 1] = false;
					stack[sp - 1] = pr;
				case Op.initial_yield:
					f.pc = pc;
					f.sp = sp;
					return INITIAL;
				case Op.yield_:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 1;
					Async.suspend(f.gen, 0, 0, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.await_:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 0;
					Async.suspend(f.gen, 0, 1, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.inc_loc:
					var i = L + code[pc++];
					if (tags[i]) nums[i] = nums[i] + 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncLoc(f, i, 1);
					}
				case Op.dec_loc:
					var i = L + code[pc++];
					if (tags[i]) nums[i] = nums[i] - 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncLoc(f, i, -1);
					}
				case Op.inc_var_ref:
					var r = refs[code[pc++]];
					if (r.isNum) r.n = r.n + 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncRef(r);
					}
				case Op.add_loc_loc:
					var d = L + code[pc], s = L + code[pc + 1];
					pc += 2;
					if (tags[d] && tags[s]) {
						nums[d] = nums[d] + nums[s];
					} else if (!tags[d] && !tags[s] && Kind.string(stack[d]) && Kind.string(stack[s])) {
						stack[d] = (stack[d] : String) + (stack[s] : String);
					} else {
						f.pc = pc;
						f.sp = sp;
						slowAddLocLoc(f, d, s);
					}
				case Op.cmp_loc_num_jump:
					var li = L + code[pc], ni = code[pc + 1], kind = code[pc + 2];
					var r:Bool;
					if (tags[li]) {
						var p = nums[li], q = numConsts[ni];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpNum(f, li, numConsts[ni], kind);
					}
					if (r == (code[pc + 3] != 0)) {
						var t = code[pc + 4];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							f.sp = sp;
							var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
							if (osrRes == 1) {
								if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
								f = finishOsrReturn(f, b, u);
								c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
								L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
								continue;
							} else if (osrRes == 2) {
								pc = f.pc; sp = f.sp;
								continue;
							}
						}
						#end
						pc = t;
					} else pc += 5;
				case Op.cmp_loc_loc_jump:
					var la = L + code[pc], lb = L + code[pc + 1], kind = code[pc + 2];
					var r:Bool;
					if (tags[la] && tags[lb]) {
						var p = nums[la], q = nums[lb];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpLocs(f, la, lb, kind);
					}
					if (r == (code[pc + 3] != 0)) {
						var t = code[pc + 4];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							f.sp = sp;
							var osrRes = helder.js.eval.jit.Jit.tryOsr(f, t, sp);
							if (osrRes == 1) {
								if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
								f = finishOsrReturn(f, b, u);
								c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
								L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
								continue;
							} else if (osrRes == 2) {
								pc = f.pc; sp = f.sp;
								continue;
							}
						}
						#end
						pc = t;
					} else pc += 5;
				case Op.get_loc_sub_num:
					var li = L + code[pc], q = numConsts[code[pc + 1]];
					pc += 2;
					if (tags[li]) {
						nums[sp] = nums[li] - q;
						tags[sp++] = true;
					} else {
						f.pc = pc;
						f.sp = sp;
						slowLocSubNum(f, li, q, sp);
						sp++;
					}
				case Op.get_loc_add_num:
					var li = L + code[pc], q = numConsts[code[pc + 1]];
					pc += 2;
					if (tags[li]) {
						nums[sp] = nums[li] + q;
						tags[sp++] = true;
					} else {
						f.pc = pc;
						f.sp = sp;
						slowLocAddNum(f, li, q, sp);
						sp++;
					}
				case Op.get_loc_array_el:
					var al = L + code[pc], il = L + code[pc + 1];
					pc += 2;
					if (!tags[al]) {
						if (tags[il]) {
							var o:Dynamic = stack[al];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[il];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx) {
									if (a.nums != null && idx < a.nums.length) {
										nums[sp] = a.nums[idx];
										tags[sp++] = true;
										continue;
									}
									if (a.nums == null && idx < a.items.length) {
										var el:Dynamic = a.items[idx];
										if (!Lib.same(el, Lib.hole)) {
											sp = pushVal(stack, nums, tags, sp, el);
											continue;
										}
									}
								}
							} else if (Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[il];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										nums[sp] = TypedArrays.read(ta, idx);
										tags[sp++] = true;
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[al], JsObject) && Kind.string(stack[il])) {
							var obj:JsObject = cast stack[al];
							if (obj.bits & JsObject.PROXY == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[il]);
								if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
									sp = pushVal(stack, nums, tags, sp, obj.getSlot(slot));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocArrayEl(f, al, il, sp);
					sp++;
				case Op.put_array_el_loc_num:
					var al = L + code[pc], il = L + code[pc + 1], nv = numConsts[code[pc + 2]];
					pc += 3;
					if (tags[il] && !tags[al]) {
						var o:Dynamic = stack[al];
						if (Std.isOfType(o, JsArray)) {
							var a:JsArray = cast o;
							var fi = nums[il];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
								if (a.nums != null) {
									if (idx < a.nums.length) {
										a.nums[idx] = nv;
										continue;
									}
									if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
										a.nums.push(nv);
										a.length = a.nums.length;
										continue;
									}
								} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
									a.items[idx] = (nv : Dynamic);
									continue;
								}
							}
						} else if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							var fi = nums[il];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
								var data = ta.buffer.data;
								var len = ta.count;
								if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
									TypedArrays.write(ta, idx, nv);
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowPutArrayElLocNum(f, al, il, nv, b.strict);
				case Op.get_loc_field:
					var li = L + code[pc], ci = code[pc + 1];
					pc += 2;
					var raw:Dynamic = consts[ci];
					if (!tags[li] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[li];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
								sp++;
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocField(f, li, ensureSite(b.consts, ci), sp);
					sp++;
				case Op.get_loc_length:
					var li = L + code[pc], si = code[pc + 1];
					pc += 2;
					if (!tags[li]) {
						var o:Dynamic = stack[li];
						if (Std.isOfType(o, JsArray)) {
							nums[sp] = (o : JsArray).length;
							tags[sp++] = true;
							continue;
						}
						if (Kind.string(o)) {
							nums[sp] = (o : String).length;
							tags[sp++] = true;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocField(f, li, ensureSite(b.consts, si), sp);
					sp++;
				case Op.get_this_field:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					var o:Dynamic = f.self;
					if (sited(raw) && Std.isOfType(o, JsObject)) {
						var site:Sites.Site = cast raw;
						var obj:JsObject = cast o;
						var s = obj.shape;
						if (s == site.ownShape) {
							sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
							continue;
						}
						if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
							sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
							continue;
						}
						if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
							sp++;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowThisField(f, o, ensureSite(b.consts, ci), sp);
					sp++;
				case var op:
					f.pc = pc;
					f.sp = sp;
					return more(f, op);
			}
		}
	}

	// (no function for sure: undefined, null, an object that is none; the rest Lib's call judges)
	static inline function callable(fn:Dynamic):Bool
		return !(fn == null || Lib.same(fn, Lib.undef()) || Std.isOfType(fn, JsObject) && !Std.isOfType(fn, JsFunction));

	// (a call of what is no function: its callee named as its source says it, as V8's message)
	static function notFunction(b:Code, at:Int, fn:Dynamic):Dynamic {
		var name = b.calleeAt(at);
		return Lib.error("TypeError", (name ?? (Lib.same(fn, Lib.undef()) ? "undefined" : Seed.typeOf(fn) == "object" && fn != null ? "object" : Inspect.inspect(fn))) + " is not a function");
	}

	// (the operations that come with the rest of the syntax)
	static function more(f:Frame, op:Int):Dynamic return Lib.error("SyntaxError", "eval: an operation not supported yet (" + op + ")");

	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	public static inline function jitEnsureSite(consts:Vector<Dynamic>, ci:Int):Sites.Site
		return ensureSite(consts, ci);

	public static inline function jitSloppyPut(o:Dynamic, k:Dynamic, v:Dynamic):Void
		sloppyPut(o, k, v);

	public static inline function jitUninitialized(b:Code, slot:Int):Dynamic
		return uninitialized(b, slot);

	public static inline function jitUninitializedRef(b:Code, i:Int):Dynamic
		return uninitializedRef(b, i);

	public static inline function jitGlobalGet(gc:GlobalCache, undef:Bool):Dynamic
		return globalGet(gc, undef);

	// (a slot or lexical binding read as it is: no getter runs)
	public static function jitGlobalCached(gc:GlobalCache):Bool {
		if (gc.epoch != lexEpoch) return false;
		if (gc.lex != null) return true;
		var s = global().shape;
		return s == gc.shape && s.version == gc.version;
	}

	public static inline function jitGlobalPut(gc:GlobalCache, v:Dynamic, strict:Bool):Void
		globalPut(gc, v, strict, false);

	public static inline function jitGlobalPutInit(gc:GlobalCache, v:Dynamic, strict:Bool):Void
		globalPut(gc, v, strict, true);

	public static inline function jitDeleteVar(name:String):Bool
		return deleteVar(name);

	public static inline function jitClosure(b:Code, f:Frame):JsFunction
		return closure(b, f);

	public static inline function jitArguments(args:Array<Dynamic>, cells:Null<Array<Dynamic>>, fn:JsFunction):Dynamic
		return arguments(args, cells, fn);

	public static inline function jitThrowError(name:String, type:Int):Dynamic
		return throwError(name, type);

	public static inline function jitDeleteProperty(o:Dynamic, k:Dynamic, strict:Bool):Bool
		return deleteProperty(o, k, strict);

	public static inline function jitDefineMethod(f:Frame, obj:Dynamic, k:Dynamic, fn:Dynamic, flags:Int):Void
		defineMethod(f, obj, k, fn, flags);

	public static inline function jitSetName(f:Dynamic, name:String):Void
		setName(f, name);

	public static inline function jitAppend(arr:Dynamic, idx:Dynamic, source:Dynamic):Float
		return append(arr, idx, source);

	public static inline function jitCopyDataProperties(target:Dynamic, source:Dynamic, excluded:Dynamic):Void
		copyDataProperties(target, source, excluded);

	public static inline function jitPropKey(v:Dynamic):Dynamic
		return propKey(v);

	public static function jitForInStart(f:Frame, slot:Int):Void {
		var i = f.base + slot, u = Lib.undef();
		var o:Dynamic = boxAt(f.S, Slots.nums, Slots.tags, i);
		var keys:JsArray = Lib.forInKeys(o);
		Slots.tags[i] = false;
		f.S[i] = new ForIn(o == null || Lib.same(o, u) ? o : Lib.toObject(o), keys.nums == null ? keys.items : Lib.toList(keys));
	}

	public static function jitForInNext(f:Frame, slot:Int):Void {
		var i = f.base + slot, u = Lib.undef();
		var k:Dynamic = forInNext(f.S[i - 1]);
		if (Lib.same(k, UNINIT)) {
			Slots.tags[i] = false;
			f.S[i] = u;
			Slots.tags[i + 1] = false;
			f.S[i + 1] = true;
		} else {
			storeVal(f.S, Slots.nums, Slots.tags, i, k);
			Slots.tags[i + 1] = false;
			f.S[i + 1] = false;
		}
	}

	// Zero-copy call bridge for SlotsJit: arguments are already at Slots[argStart .. argStart + argc - 1].
	// Writes result directly into Slots[isMethod ? argStart - 2 : argStart - 1].
	public static function jitSlotsCall(f:Frame, argc:Int, argStart:Int, pc:Int, isMethod:Bool):Void {
		var u = Lib.undef();
		var stack = f.S, nums = Slots.nums, tags = Slots.tags;
		var dst = isMethod ? argStart - 2 : argStart - 1;
		var fnIsNum = tags[argStart - 1];
		var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
		if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
			var jfn:JsFunction = cast fn;
			var cc:Closure = jfn.code;
			if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
				if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
				var cb = cc.code;
				if (cb.code == null) Resolve.ensureCompiled(cb);
				if (cb.jitState >= 0 && cb.jitState != 2 && cb.jitState != 5 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, argc, cc.refs)) {
					if (helder.js.eval.jit.Jit.outUndef) {
						tags[dst] = false;
						stack[dst] = u;
					} else {
						tags[dst] = true;
						nums[dst] = helder.js.eval.jit.Jit.outNum;
					}
					return;
				}
				var rawSelf:Dynamic = isMethod ? boxAt(stack, nums, tags, argStart - 2) : u;
				var cself:Dynamic = isMethod ? thisOf(cb, rawSelf) : (cb.strict || cb.isArrow ? u : global());
				var cn = cb.localCount, cbase = argStart;
				if (cbase + cn + cb.maxStack > Slots.end) {
					storeVal(stack, nums, tags, dst, invoke(jfn, rawSelf, stack, nums, tags, argStart, argc, u));
					return;
				}
				var nf = enter(jfn, cc, cb, cbase, argc, cself, u, cb.needArgs ? slice(stack, nums, tags, argStart, argc) : null);
				if (nf.caller != f) nf.caller = f;
				if (cb.jitState == 5) {
					var prevActive = activeDepth;
					activeDepth = nf.depth;
					if (helder.js.eval.jit.SlotsJit.runAlways(nf)) {
						top = nf.savedTop;
						depth = nf.depth;
						activeDepth = prevActive;
						if (helder.js.eval.jit.SlotsJit.outIsNum) {
							tags[dst] = true;
							nums[dst] = helder.js.eval.jit.SlotsJit.outNum;
						} else {
							tags[dst] = false;
							var rv:Dynamic = helder.js.eval.jit.SlotsJit.outVal;
							stack[dst] = rv;
						}
						return;
					}
					activeDepth = prevActive;
				}
				var r:Dynamic = run(nf);
				storeVal(stack, nums, tags, dst, r);
				return;
			}
			if (cc == null && jfn.fixed != null && argc <= 3) {
				if (isMethod && !tags[argStart - 2]) {
					var recv:Dynamic = stack[argStart - 2];
					if (argc == 1 && tags[argStart]) {
						if (mathObjCached == null && Builtins.globals != null) initMathFast();
						if (jfn == mathSqrtFn) { tags[dst] = true; nums[dst] = Math.sqrt(nums[argStart]); return; }
						if (jfn == mathAbsFn) { tags[dst] = true; nums[dst] = Math.abs(nums[argStart]); return; }
						if (jfn == mathFloorFn) { tags[dst] = true; nums[dst] = Math.ffloor(nums[argStart]); return; }
						if (jfn == mathCeilFn) { tags[dst] = true; nums[dst] = Math.fceil(nums[argStart]); return; }
						if (jfn == mathRoundFn) { tags[dst] = true; nums[dst] = helder.js.Numbers.round(nums[argStart]); return; }
						if (jfn == mathSinFn) { tags[dst] = true; nums[dst] = Math.sin(nums[argStart]); return; }
						if (jfn == mathCosFn) { tags[dst] = true; nums[dst] = Math.cos(nums[argStart]); return; }
					}
					if (Std.isOfType(recv, JsMap)) {
						if (mapProtoCached != Builtins.MapProto) initCollFast();
						var m:JsMap = cast recv;
						if (!m.weak) {
							if (!m.isSet) {
								if (jfn == mapGetFn && argc == 1) {
									if (tags[argStart]) {
										var fk = nums[argStart];
										if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
											storeVal(stack, nums, tags, dst, Collections.mapGetInt(m, Std.int(fk)));
											return;
										}
									} else if (Kind.string(stack[argStart])) {
										storeVal(stack, nums, tags, dst, Collections.mapGetStr(m, cast stack[argStart]));
										return;
									}
								} else if (jfn == mapHasFn && argc == 1) {
									if (tags[argStart]) {
										var fk = nums[argStart];
										if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
											tags[dst] = false; stack[dst] = Collections.mapHasInt(m, Std.int(fk));
											return;
										}
									} else if (Kind.string(stack[argStart])) {
										tags[dst] = false; stack[dst] = Collections.mapHasStr(m, cast stack[argStart]);
										return;
									}
								} else if (jfn == mapSetFn && argc == 2) {
									if (tags[argStart]) {
										var fk = nums[argStart];
										if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
											Collections.mapPutInt(m, Std.int(fk), boxAt(stack, nums, tags, argStart + 1));
											tags[dst] = false; stack[dst] = m;
											return;
										}
									} else if (Kind.string(stack[argStart])) {
										Collections.mapPutStr(m, cast stack[argStart], boxAt(stack, nums, tags, argStart + 1));
										tags[dst] = false; stack[dst] = m;
										return;
									}
								}
							} else {
								if (jfn == setHasFn && argc == 1) {
									if (tags[argStart]) {
										var fk = nums[argStart];
										if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
											tags[dst] = false; stack[dst] = Collections.mapHasInt(m, Std.int(fk));
											return;
										}
									} else if (Kind.string(stack[argStart])) {
										tags[dst] = false; stack[dst] = Collections.mapHasStr(m, cast stack[argStart]);
										return;
									}
								} else if (jfn == setAddFn && argc == 1) {
									if (tags[argStart]) {
										var fk = nums[argStart];
										if (fk >= -2147483648.0 && fk <= 2147483647.0 && Std.int(fk) == fk) {
											Collections.mapPutInt(m, Std.int(fk), u);
											tags[dst] = false; stack[dst] = m;
											return;
										}
									} else if (Kind.string(stack[argStart])) {
										Collections.mapPutStr(m, cast stack[argStart], u);
										tags[dst] = false; stack[dst] = m;
										return;
									}
								}
							}
						}
					}
				}
				var mself:Dynamic = isMethod ? boxAt(stack, nums, tags, argStart - 2) : u;
				var r:Dynamic = switch argc {
					case 0: jfn.fixed(mself, u, u, u);
					case 1: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), u, u);
					case 2: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), u);
					case _: jfn.fixed(mself, boxAt(stack, nums, tags, argStart), boxAt(stack, nums, tags, argStart + 1), boxAt(stack, nums, tags, argStart + 2));
				};
				storeVal(stack, nums, tags, dst, r);
				return;
			}
			if (cc == null && jfn.native != null) {
				if (isMethod && !tags[argStart - 2] && Std.isOfType(stack[argStart - 2], JsArray)) {
					if (arrProtoCached != Builtins.ArrayProto) initArrayFast();
					var a:JsArray = cast stack[argStart - 2];
					if (a.bits == 0 && a.shape == Shapes.array && a.lengthWritable && a.proto == Builtins.ArrayProto && (Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto())) {
						if (jfn == arrPush && argc == 1) {
							if (a.nums != null) {
								if (tags[argStart]) {
									a.nums.push(nums[argStart]);
									a.length = a.nums.length;
									tags[dst] = true; nums[dst] = a.length;
									return;
								} else if (a.nums.length == 0 && a.length == 0) {
									a.items = [stack[argStart]];
									a.length = 1;
									tags[dst] = true; nums[dst] = 1;
									return;
								}
							} else if (a.items.length == a.length) {
								a.items.push(boxAt(stack, nums, tags, argStart));
								a.length = a.items.length;
								tags[dst] = true; nums[dst] = a.length;
								return;
							}
						} else if (jfn == arrPop && argc == 0) {
							if (a.nums != null) {
								if (a.nums.length > 0) {
									var pv = a.nums.pop();
									a.length = a.nums.length;
									tags[dst] = true; nums[dst] = pv;
									return;
								} else {
									tags[dst] = false; stack[dst] = u;
									return;
								}
							} else if (a.items.length == a.length) {
								if (a.items.length == 0) {
									tags[dst] = false; stack[dst] = u;
									return;
								}
								var pv:Dynamic = a.items[a.items.length - 1];
								if (!Lib.same(pv, Lib.hole)) {
									a.items.pop();
									a.length = a.items.length;
									storeVal(stack, nums, tags, dst, pv);
									return;
								}
							}
						}
					}
				}
				var mself:Dynamic = isMethod ? boxAt(stack, nums, tags, argStart - 2) : u;
				var r:Dynamic = jfn.native(mself, argc == 0 ? [] : slice(stack, nums, tags, argStart, argc), u);
				storeVal(stack, nums, tags, dst, r);
				return;
			}
		}
		var mself:Dynamic = isMethod ? boxAt(stack, nums, tags, argStart - 2) : u;
		var r:Dynamic = !fnIsNum && interpreted(fn) ? invoke(fn, mself, stack, nums, tags, argStart, argc, u)
			: !fnIsNum && callable(fn) ? callOut(fn, mself, stack, nums, tags, argStart, argc)
			: notFunction(f.c.code, pc - 2, boxAt(stack, nums, tags, argStart - 1));
		storeVal(stack, nums, tags, dst, r);
	}

	public static function jitSlotsCallCtor(f:Frame, argc:Int, argStart:Int, pc:Int):Void {
		var u = Lib.undef();
		var stack = f.S, nums = Slots.nums, tags = Slots.tags;
		var dst = argStart - 2;
		if (!tags[argStart - 2] && !tags[argStart - 1] && Std.isOfType(stack[argStart - 2], JsFunction)) {
			var jfn:JsFunction = cast stack[argStart - 2];
			var target:Dynamic = stack[argStart - 1];
			var cc:Closure = jfn.code;
			if (cc != null && jfn == target && jfn.kind >= JsFunction.PLAIN && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
				if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
				var cb = cc.code;
				if (cb.code == null) Resolve.ensureCompiled(cb);
				if (cb.jitState == 0 || cb.jitState == 6) helder.js.eval.jit.Jit.tryCompile(cb);
				var cself:Dynamic = !cb.isDerivedClassConstructor
					? (cb.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto)))
					: thisOf(cb, u);
				var cn = cb.localCount, cbase = argStart;
				if (cbase + cn + cb.maxStack > Slots.end) {
					storeVal(stack, nums, tags, dst, invoke(jfn, u, stack, nums, tags, argStart, argc, target));
					return;
				}
				var nf = enter(jfn, cc, cb, cbase, argc, cself, target, cb.needArgs ? slice(stack, nums, tags, argStart, argc) : null);
				if (nf.caller != f) nf.caller = f;
				if (cb.jitState == 5) {
					var prevActive = activeDepth;
					activeDepth = nf.depth;
					if (helder.js.eval.jit.SlotsJit.runAlways(nf)) {
						top = nf.savedTop;
						depth = nf.depth;
						activeDepth = prevActive;
						var rv:Dynamic = helder.js.eval.jit.SlotsJit.outIsNum ? null : helder.js.eval.jit.SlotsJit.outVal;
						if (!cb.isDerivedClassConstructor && (helder.js.eval.jit.SlotsJit.outIsNum || !Lib.isObject(rv))) {
							tags[dst] = false;
							stack[dst] = nf.self;
						} else if (helder.js.eval.jit.SlotsJit.outIsNum) {
							tags[dst] = true;
							nums[dst] = helder.js.eval.jit.SlotsJit.outNum;
						} else {
							tags[dst] = false;
							stack[dst] = rv;
						}
						return;
					}
					activeDepth = prevActive;
				}
				var r:Dynamic = run(nf);
				var res:Dynamic = !cb.isDerivedClassConstructor && !Lib.isObject(r) ? nf.self : r;
				storeVal(stack, nums, tags, dst, res);
				return;
			}
		}
		var fn:Dynamic = boxAt(stack, nums, tags, argStart - 2), target:Dynamic = boxAt(stack, nums, tags, argStart - 1);
		var r:Dynamic = interpreted(fn) && fn == target && (fn : JsFunction).kind >= JsFunction.PLAIN && (fn : JsFunction).bits & JsObject.PROXY == 0
			? invoke(fn, u, stack, nums, tags, argStart, argc, target)
			: Lib.construct(fn, slice(stack, nums, tags, argStart, argc), target);
		storeVal(stack, nums, tags, dst, r);
	}

	public static inline function jitCleanArrayProto():Bool
		return Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto();

	static function finishOsrReturn(f:Frame, b:Code, u:Dynamic):Frame {
		var rt = helder.js.eval.jit.Jit.outIsNum;
		var rn = rt ? helder.js.eval.jit.Jit.outNum : 0.0;
		var rv:Dynamic = rt ? null : helder.js.eval.jit.Jit.outVal;
		if (!Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor && (rt || !Lib.isObject(rv))) {
			rt = false;
			rv = f.self;
		}
		top = f.savedTop;
		depth = f.depth;
		var caller = f.caller;
		activeDepth = caller.depth;
		var cstack = caller.S, cnums = caller.N, ctags = caller.T, csp = caller.sp;
		ctags[csp] = rt;
		if (rt) cnums[csp] = rn else cstack[csp] = rv;
		caller.sp = csp + 1;
		return caller;
	}

	static function jitOut(r:Dynamic):Void {
		if (helder.js.eval.jit.Jit.outIsNum = Kind.number(r)) helder.js.eval.jit.Jit.outNum = (r : Float);
		else helder.js.eval.jit.Jit.outVal = r;
	}

	// Minimal JS call bridge for Tier 1B JIT callbacks.
	// Arguments are already in f.S/f.N/f.T at [at .. at + argc - 1].
	// Returns result via Jit.outIsNum / Jit.outNum / Jit.outVal to avoid boxing numbers.
	public static function jitCallFromStack(f:Frame, fn:Dynamic, fnIsNum:Bool, selfVal:Dynamic, at:Int, argc:Int, pc:Int):Void {
		var u = Lib.undef();
		var stack = f.S, nums = f.N, tags = f.T;
		if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
			var jfn:JsFunction = cast fn;
			var cc:Closure = jfn.code;
			if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
				if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
				var cb = cc.code;
				if (cb.code == null) Resolve.ensureCompiled(cb);
				if (cb.jitState >= 0 && cb.jitState != 2 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, at, argc, cc.refs)) {
					if (helder.js.eval.jit.Jit.outUndef) {
						helder.js.eval.jit.Jit.outIsNum = false;
						helder.js.eval.jit.Jit.outVal = u;
					} else {
						helder.js.eval.jit.Jit.outIsNum = true;
					}
					return;
				}
				var base = top;
				if (top + size(cb) > Slots.end) {
					jitOut(invoke(jfn, selfVal, stack, nums, tags, at, argc, u));
					return;
				}
				for (i in 0...(argc < cb.argCount ? argc : cb.argCount)) copySlot(stack, nums, tags, base + i, at + i);
				var nf = enter(jfn, cc, cb, base, argc, thisOf(cb, selfVal), u, cb.needArgs ? slice(stack, nums, tags, at, argc) : null);
				if (nf.caller != f) nf.caller = f;
				var was = current, wasActive = activeDepth;
				if (cb.jitState == 2) {
					current = nf;
					activeDepth = nf.depth;
					var ran = false;
					try {
						ran = helder.js.eval.jit.Jit.runGeneral(nf);
					} catch (e:Dynamic) {
						top = nf.savedTop;
						depth = nf.depth;
						current = was;
						activeDepth = wasActive;
						throw e;
					}
					if (ran) {
						top = nf.savedTop;
						depth = nf.depth;
						current = was;
						activeDepth = wasActive;
						return;
					}
					current = was;
					activeDepth = wasActive;
				}
				var r:Dynamic = run(nf);
				jitOut(r);
				return;
			}
			if (cc == null && jfn.fixed != null && argc <= 3) {
				var r:Dynamic = switch argc {
					case 0: jfn.fixed(selfVal, u, u, u);
					case 1: jfn.fixed(selfVal, boxAt(stack, nums, tags, at), u, u);
					case 2: jfn.fixed(selfVal, boxAt(stack, nums, tags, at), boxAt(stack, nums, tags, at + 1), u);
					case _: jfn.fixed(selfVal, boxAt(stack, nums, tags, at), boxAt(stack, nums, tags, at + 1), boxAt(stack, nums, tags, at + 2));
				};
				jitOut(r);
				return;
			}
			if (cc == null && jfn.native != null) {
				var r:Dynamic = jfn.native(selfVal, argc == 0 ? [] : slice(stack, nums, tags, at, argc), u);
				jitOut(r);
				return;
			}
		}
		var r:Dynamic = !fnIsNum && interpreted(fn) ? invoke(fn, selfVal, stack, nums, tags, at, argc, u) : !fnIsNum && callable(fn) ? callOut(fn, selfVal, stack, nums, tags, at, argc) : notFunction(f.c.code, pc - 2, fn);
		jitOut(r);
	}
	#end
}
