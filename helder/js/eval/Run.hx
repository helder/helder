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

import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Resolve.CatchMark;
import helder.js.eval.Resolve.GlobalCache;

// A captured variable.
class Ref {
	public var v:Dynamic;
	public function new(v:Dynamic) this.v = v;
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

	public function new(global:JsObject)
		this.global = global;
}

// An interpreted function's own: its code, the variables it captured, the
// object its methods' super starts from, and the realm it was created in (null: main).
class Closure {
	public var code:Code;
	public var refs:Array<Ref>;
	public var home:Dynamic = null;
	public var realm:Null<Realm> = null;
	public function new(code:Code, refs:Array<Ref>) {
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
	public function new(obj:Dynamic, keys:Array<Dynamic>) {
		this.obj = obj;
		this.keys = keys;
	}
}

// A call's frame: its locals then its operand stack, in the values' stack
// all calls share (Run.values) from `base`, or a generator's or an async
// function's own array, which outlives its turns.
class Frame {
	public var fn:JsFunction;
	public var c:Closure;
	public var S:Array<Dynamic>;
	public var base:Int;
	// (where its operand stack starts: a catch is looked for down to it)
	public var stackBase:Int;
	public var sp:Int;
	public var pc = 0;
	public var self:Dynamic;
	public var newTarget:Dynamic;
	// (the arguments as given, where the function keeps them: Code.needArgs)
	public var args:Array<Dynamic>;
	// a generator's or an async function's: its object, and how it stopped last
	public var gen:Dynamic = null;
	public var started = false;
	// (0 an await, 1 a yield, 2 a yield*)
	public var stopped = 0;
	// (a pooled frame's place in Run.frames, -1 a generator's own)
	public var depth = -1;
	// (the frame running when this one was entered: an error's frames, Run.trace)
	public var caller:Null<Frame> = null;
	public function new(fn:JsFunction, c:Closure, S:Array<Dynamic>, base:Int, self:Dynamic, newTarget:Dynamic, args:Array<Dynamic>) {
		set(fn, c, S, base, self, newTarget, args);
	}

	public inline function set(fn:JsFunction, c:Closure, S:Array<Dynamic>, base:Int, self:Dynamic, newTarget:Dynamic, args:Array<Dynamic>) {
		pc = 0;
		this.fn = fn;
		this.c = c;
		this.S = S;
		this.base = base;
		this.self = self;
		this.newTarget = newTarget;
		this.args = args;
		stackBase = sp = base + c.code.localCount;
	}
}

class Run {
	public static final UNINIT:Dynamic = new Uninit();
	static final ITER_MARK:Dynamic = new CatchMark(0);
	// (what exec returns where a generator stops before its body)
	static final INITIAL:Dynamic = new Uninit();

	public static function make(b:Code, refs:Array<Ref>):JsFunction {
		var kind = b.isClassConstructor ? (b.isDerivedClassConstructor ? JsFunction.DERIVED : JsFunction.BASE) : b.isConstructor ? JsFunction.PLAIN : JsFunction.METHOD;
		var fn = new JsFunction(Builtins.FunctionProto, kind, b.name, b.definedArgCount);
		var c = new Closure(b, refs);
		fn.code = c;
		fn.native = (self, args, target) -> call(fn, c, self, args, target);
		return fn;
	}

	static function closure(b:Code, f:Frame):JsFunction {
		var refs:Array<Ref> = [], argCount = f.c.code.argCount;
		for (cv in b.closureVars) refs.push(cv.isLocal ? cast f.S[f.base + (cv.isArg ? cv.varIdx : argCount + cv.varIdx)] : f.c.refs[cv.varIdx]);
		var fn = make(b, refs);
		if (b.funcKind == FuncKind.GENERATOR || b.funcKind == FuncKind.ASYNC_GENERATOR) {
			// (a generator function's prototype: what its generators inherit from)
			var p = new JsObject(b.funcKind == FuncKind.GENERATOR ? Async.GeneratorProto : Promises.AsyncGeneratorProto);
			fn.setOwn("prototype", p, Attr.HIDDEN | Attr.LOCKED);
		}
		return fn;
	}

	// ---- the values' stack every frame not a generator's is in

	static var values:Array<Dynamic> = [];
	// (the first slot no frame holds)
	static var top = 0;

	static inline function reserve(n:Int) if (values.length < n) values.resize(n + (n >> 1) + 1024);

	// (frames by call depth, reused: no object per call)
	static var frames:Array<Frame> = [];
	static var depth = 0;

	static inline function frame(fn:JsFunction, c:Closure, S:Array<Dynamic>, base:Int, self:Dynamic, target:Dynamic, args:Array<Dynamic>):Frame {
		var f:Frame;
		if (depth < frames.length) {
			f = frames[depth];
			f.set(fn, c, S, base, self, target, args);
		} else {
			f = new Frame(fn, c, S, base, self, target, args);
			frames.push(f);
		}
		f.depth = depth++;
		return f;
	}

	// (a sloppy function's this: the global object for none, an object for a primitive)
	static inline function thisOf(b:Code, self:Dynamic):Dynamic
		return b.strict || b.isArrow ? self : self == null || Lib.same(self, Lib.undef()) ? global() : Lib.isObject(self) ? self : Lib.toObject(self);

	// a call from outside the loop (a built-in's, compiled code's): its arguments as a list
	public static function call(fn:JsFunction, c:Closure, self:Dynamic, args:Array<Dynamic>, target:Dynamic):Dynamic {
		if (c.realm != currentRealm) return withRealm(c.realm, () -> call(fn, c, self, args, target));
		var b = c.code, u = Lib.undef();
		var constructing = !Lib.same(target, u);
		if (constructing && !b.isDerivedClassConstructor)
			self = b.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto));
		else self = thisOf(b, self);
		var n = b.localCount, given = args.length < b.argCount ? args.length : b.argCount;
		if (b.funcKind == FuncKind.NORMAL) {
			var base = top, saved = top, d = depth;
			reserve(base + n + b.maxStack);
			var S = values;
			for (i in 0...given) S[base + i] = args[i];
			for (i in given...n) S[base + i] = u;
			top = base + n + b.maxStack;
			var f = frame(fn, c, S, base, self, target, b.needArgs ? args : null);
			// (a built-in may catch what this throws: the stack's top and depth put back either way)
			var r:Dynamic, was = current;
			try r = exec(f, false, null) catch (e:Dynamic) {
				top = saved;
				depth = d;
				current = was;
				throw e;
			}
			top = saved;
			depth = d;
			current = was;
			return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
		}
		// (a generator or an async function: a frame of its own, kept between its turns)
		var S:Array<Dynamic> = [];
		S.resize(n + b.maxStack);
		for (i in 0...given) S[i] = args[i];
		for (i in given...n) S[i] = u;
		var f = new Frame(fn, c, S, 0, self, target, args);
		var step = Builtins.nativeFunction("", 3, (_, a, _) -> resume(f, a[0], a[1], Std.int(Seed.numeric(a[2]))));
		if (b.funcKind == FuncKind.ASYNC) return Promises.async(step);
		// (a generator's parameters are evaluated by the call)
		var was = current;
		try exec(f, false, null) catch (e:Dynamic) {
			current = was;
			throw e;
		}
		current = was;
		var g:JsObject = b.funcKind == FuncKind.GENERATOR ? Async.generator(step) : Promises.asyncGenerator(step);
		var p = Lib.get(fn, "prototype");
		if (Lib.isObject(p)) g.proto = p;
		return g;
	}

	// (an interpreted function the loop calls itself: an ordinary one's, its
	// arguments copied from the caller's stack into its frame, no list made)
	static inline function interpreted(v:Dynamic):Bool
		return Std.isOfType(v, JsFunction) && (v : JsFunction).code != null && ((v : JsFunction).code : Closure).code.funcKind == FuncKind.NORMAL;

	static function invoke(fn:JsFunction, self:Dynamic, from:Array<Dynamic>, at:Int, argc:Int, target:Dynamic):Dynamic {
		var c:Closure = fn.code;
		if (c.realm != currentRealm) return withRealm(c.realm, () -> invoke(fn, self, from, at, argc, target));
		var b = c.code, u = Lib.undef();
		var constructing = !Lib.same(target, u);
		if (constructing && !b.isDerivedClassConstructor)
			self = b.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto));
		else self = thisOf(b, self);
		var n = b.localCount, given = argc < b.argCount ? argc : b.argCount;
		var base = top, saved = top, d = depth;
		reserve(base + n + b.maxStack);
		var S = values;
		for (i in 0...given) S[base + i] = from[at + i];
		for (i in given...n) S[base + i] = u;
		top = base + n + b.maxStack;
		var f = frame(fn, c, S, base, self, target, b.needArgs ? [for (i in 0...argc) from[at + i]] : null);
		var r = exec(f, false, null);
		top = saved;
		depth = d;
		current = f.caller;
		return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
	}

	// a generator's next, throw (mode 1) or return (2); an async function's turn after an await
	static function resume(f:Frame, g:Dynamic, sent:Dynamic, mode:Int):Dynamic {
		if (f.c.realm != currentRealm) return withRealm(f.c.realm, () -> resume(f, g, sent, mode));
		var was = current;
		try {
			var r = turn(f, g, sent, mode);
			current = was;
			return r;
		} catch (e:Dynamic) {
			current = was;
			throw e;
		}
	}

	static function turn(f:Frame, g:Dynamic, sent:Dynamic, mode:Int):Dynamic {
		f.gen = g;
		if (!f.started) {
			f.started = true;
			return mode == 1 ? exec(f, true, sent) : exec(f, false, null);
		}
		if (f.stopped == 2) {
			// (a yield*'s: the code after it gives next, return and throw to the inner iterator)
			f.S[f.sp - 1] = sent;
			f.S[f.sp++] = (mode == 0 ? 0.0 : mode == 2 ? 1.0 : 2.0);
			return exec(f, false, null);
		}
		if (mode == 1) return exec(f, true, sent);
		f.S[f.sp - 1] = sent;
		if (f.stopped == 1) f.S[f.sp++] = mode == 2;
		return exec(f, false, null);
	}

	// a function's arguments object: a strict one's (callee a thrower), or
	// a sloppy one's mapping its parameters' cells (callee the function)
	static var thrower:JsFunction = null;
	static function arguments(args:Array<Dynamic>, cells:Null<Array<Dynamic>>, fn:JsFunction):Dynamic {
		var o = new JsArguments(Builtins.ObjectProto);
		for (i in 0...args.length) o.setOwn(Std.string(i), args[i]);
		o.setOwn("length", (args.length : Float), Attr.HIDDEN);
		o.setOwn(Symbols.iterator, Lib.getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);
		if (cells == null) {
			if (thrower == null) {
				thrower = Builtins.nativeFunction("", 0, (_, _, _) -> Lib.error("TypeError", "'callee' may not be accessed in strict mode"));
				thrower.extensible = false;
			}
			o.setOwn("callee", new Accessor(thrower, thrower), Attr.HIDDEN | Attr.LOCKED);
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
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			return r;
		} catch (e:Dynamic) {
			currentRealm = prevRealm;
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			throw e;
		}
	}

	public static inline function currentGlobal():JsObject return global();

	static function globalGet(gc:GlobalCache, undef:Bool):Dynamic {
		if (gc.epoch == lexEpoch) {
			var r = gc.lex;
			if (r != null) {
				if (r.v == UNINIT) Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
				return r.v;
			}
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version) return g.slots[gc.slot];
		}
		var v = getVar(gc.name, undef);
		refill(gc);
		return v;
	}

	static function globalPut(gc:GlobalCache, v:Dynamic, strict:Bool, init:Bool) {
		if (gc.epoch == lexEpoch && gc.lex == null && !init) {
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0) {
				g.slots[gc.slot] = v;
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
			if (r.v == UNINIT) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
			return r.v;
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
				if (r.v == UNINIT) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
				if (r.isConst) Lib.error("TypeError", "Assignment to constant variable '" + name + "'");
			}
			r.v = v;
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
				if (cvs[i].name == name) return refs[i];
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
				if (kind == 1) (t : Ref).v = v;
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
		return closure(b, new Frame(null, module, [], 0, Lib.undef(), Lib.undef(), []));
	public static var direct:(String, EvalScope, Array<Ref>) -> Dynamic = null;

	static function evalCall(f:Frame, fn:Dynamic, args:Array<Dynamic>, scope:EvalScope):Dynamic {
		if (fn != intrinsicEval || intrinsicEval == null) return Lib.call(fn, Lib.undef(), args);
		var src = Lib.arg(args, 0);
		if (!Std.isOfType(src, String)) return src;
		var refs:Array<Ref> = [for (s in scope.sources) s >= 0 ? f.S[f.base + s] : f.c.refs[-1 - s]];
		return direct(src, scope, refs);
	}

	static function propKey(v:Dynamic):Dynamic return Lib.isNumber(v) || Std.isOfType(v, String) ? v : Lib.key(v);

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
			if (Lib.has(e.obj, k)) return k;
		}
		return UNINIT;
	}

	// an iterator's next value, or UNINIT where it is over; an iterator that
	// ended or threw is undefined on the stack from then on: not closed again
	static function iterNext(stack:Array<Dynamic>, at:Int):Dynamic {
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
	static function callOut(fn:Dynamic, self:Dynamic, S:Array<Dynamic>, at:Int, n:Int):Dynamic return switch n {
		case 0: Lib.call0(fn, self);
		case 1: Lib.call1(fn, self, S[at]);
		case 2: Lib.call2(fn, self, S[at], S[at + 1]);
		case 3: Lib.call3(fn, self, S[at], S[at + 1], S[at + 2]);
		case _: Lib.call(fn, self, slice(S, at, n));
	}

	static function slice(stack:Array<Dynamic>, from:Int, n:Int):Array<Dynamic> return [for (i in from...from + n) stack[i]];

	// the frame running (its callers by caller): what an error made now was made in
	static var current:Null<Frame> = null;

	// the frames running, innermost first: each one's code and where it is (its pc), pairs
	public static function trace(limit:Int):Array<Dynamic> {
		var out:Array<Dynamic> = [], f = current;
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

	static function exec(f:Frame, thrown:Bool, error:Dynamic):Dynamic {
		f.caller = current;
		current = f;
		var c = f.c, b = c.code, code = b.code, consts = b.consts, stack = f.S, L = f.base, refs = c.refs;
		var pc = f.pc, sp = f.sp;
		var u:Dynamic = Lib.undef();
		while (true) {
			try {
				if (thrown) {
					thrown = false;
					throw error;
				}
				while (true) {
					switch code[pc++] {
						case Op.push_const:
							stack[sp++] = consts[code[pc++]];
						case Op.fclosure:
							stack[sp++] = closure(consts[code[pc++]], f);
						case Op.undefined:
							stack[sp++] = u;
						case Op.null_:
							stack[sp++] = null;
						case Op.push_this:
							stack[sp++] = f.self;
						case Op.push_false:
							stack[sp++] = false;
						case Op.push_true:
							stack[sp++] = true;
						case Op.object:
							stack[sp++] = new JsObject(Builtins.ObjectProto);
						case Op.special_object:
							stack[sp++] = switch code[pc++] {
								case Special.ARGUMENTS: arguments(f.args, null, f.fn);
								case Special.MAPPED_ARGUMENTS: arguments(f.args, [for (i in 0...b.argCount) stack[L + i]], f.fn);
								case Special.VAR_OBJECT: new JsObject(null);
								case Special.THIS_FUNC: f.fn;
								case Special.NEW_TARGET: f.newTarget;
								case _: c.home;
							}
						case Op.rest:
							var first = code[pc++];
							stack[sp++] = Lib.array(first < f.args.length ? f.args.slice(first) : []);
						case Op.drop:
							sp--;
						case Op.nip:
							stack[sp - 2] = stack[sp - 1];
							sp--;
						case Op.nip1:
							stack[sp - 3] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 1];
							sp--;
						case Op.dup:
							stack[sp] = stack[sp - 1];
							sp++;
						case Op.dup1:
							// a b -> a a b
							stack[sp] = stack[sp - 1];
							stack[sp - 1] = stack[sp - 2];
							sp++;
						case Op.dup2:
							stack[sp] = stack[sp - 2];
							stack[sp + 1] = stack[sp - 1];
							sp += 2;
						case Op.dup3:
							stack[sp] = stack[sp - 3];
							stack[sp + 1] = stack[sp - 2];
							stack[sp + 2] = stack[sp - 1];
							sp += 3;
						case Op.insert2:
							// obj a -> a obj a
							stack[sp] = stack[sp - 1];
							stack[sp - 1] = stack[sp - 2];
							stack[sp - 2] = stack[sp];
							sp++;
						case Op.insert3:
							// obj prop a -> a obj prop a
							stack[sp] = stack[sp - 1];
							stack[sp - 1] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = stack[sp];
							sp++;
						case Op.insert4:
							stack[sp] = stack[sp - 1];
							stack[sp - 1] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = stack[sp - 4];
							stack[sp - 4] = stack[sp];
							sp++;
						case Op.perm3:
							// obj a b -> a obj b
							var t = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = t;
						case Op.perm4:
							// obj prop a b -> a obj prop b
							var t = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = stack[sp - 4];
							stack[sp - 4] = t;
						case Op.perm5:
							var t = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = stack[sp - 4];
							stack[sp - 4] = stack[sp - 5];
							stack[sp - 5] = t;
						case Op.swap:
							var t = stack[sp - 2];
							stack[sp - 2] = stack[sp - 1];
							stack[sp - 1] = t;
						case Op.swap2:
							var t1 = stack[sp - 4], t2 = stack[sp - 3];
							stack[sp - 4] = stack[sp - 2];
							stack[sp - 3] = stack[sp - 1];
							stack[sp - 2] = t1;
							stack[sp - 1] = t2;
						case Op.rot3l:
							// x a b -> a b x
							var t = stack[sp - 3];
							stack[sp - 3] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 1];
							stack[sp - 1] = t;
						case Op.rot3r:
							// a b x -> x a b
							var t = stack[sp - 1];
							stack[sp - 1] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 3];
							stack[sp - 3] = t;
						case Op.rot4l:
							var t = stack[sp - 4];
							stack[sp - 4] = stack[sp - 3];
							stack[sp - 3] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 1];
							stack[sp - 1] = t;
						case Op.rot5l:
							var t = stack[sp - 5];
							stack[sp - 5] = stack[sp - 4];
							stack[sp - 4] = stack[sp - 3];
							stack[sp - 3] = stack[sp - 2];
							stack[sp - 2] = stack[sp - 1];
							stack[sp - 1] = t;

						case Op.call:
							f.pc = pc;
							var n = code[pc++];
							var fn:Dynamic = stack[sp - n - 1];
							var r = interpreted(fn) ? invoke(fn, u, stack, sp - n, n, u) : callable(fn) ? callOut(fn, u, stack, sp - n, n) : notFunction(b, pc - 2, fn);
							sp -= n + 1;
							stack[sp++] = r;
						case Op.call_method:
							f.pc = pc;
							var n = code[pc++];
							var fn:Dynamic = stack[sp - n - 1];
							var r = interpreted(fn) ? invoke(fn, stack[sp - n - 2], stack, sp - n, n, u) : callable(fn) ? callOut(fn, stack[sp - n - 2], stack, sp - n, n) : notFunction(b, pc - 2, fn);
							sp -= n + 2;
							stack[sp++] = r;
						case Op.call_constructor:
							f.pc = pc;
							var n = code[pc++];
							var fn:Dynamic = stack[sp - n - 2], target:Dynamic = stack[sp - n - 1];
							var r = interpreted(fn) && fn == target && (fn : JsFunction).kind == JsFunction.PLAIN ? invoke(fn, u, stack, sp - n, n, target)
								: Lib.construct(fn, slice(stack, sp - n, n), target);
							sp -= n + 2;
							stack[sp++] = r;
						case Op.array_from:
							var n = code[pc++];
							sp -= n;
							stack[sp] = Lib.array(slice(stack, sp, n));
							sp++;
						case Op.apply:
							f.pc = pc;
							var magic = code[pc++];
							sp -= 3;
							var args = Lib.toList(stack[sp + 2]);
							var r = magic == 0 ? Lib.call(stack[sp], stack[sp + 1], args) : Lib.construct(stack[sp], args, stack[sp + 1]);
							stack[sp++] = r;
						case Op.eval:
							f.pc = pc;
							var n = code[pc++];
							var scope:EvalScope = consts[code[pc++]];
							var args = slice(stack, sp - n, n);
							sp -= n + 1;
							var r = evalCall(f, stack[sp], args, scope);
							stack[sp++] = r;
						case Op.apply_eval:
							f.pc = pc;
							var scope:EvalScope = consts[code[pc++]];
							sp -= 2;
							var r = evalCall(f, stack[sp], Lib.toList(stack[sp + 1]), scope);
							stack[sp++] = r;
						case Op.global_decl:
							instantiate(f, consts[code[pc++]]);
						case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
							// (an object on the stack: the name done on it if it has it, else the object dropped)
							var op = code[pc - 1], name:String = consts[code[pc]], target = code[pc + 1], isWith = code[pc + 2] != 0;
							pc += 3;
							var o:Dynamic = stack[sp - 1];
							if (!withHas(o, name, isWith)) sp--;
							else {
								pc = target;
								switch op {
									case Op.with_get_var:
										stack[sp - 1] = Lib.has(o, name) ? Lib.getKey(o, name, o) : (b.strict ? Lib.error("ReferenceError", name + " is not defined") : u);
									case Op.with_put_var:
										if (!Lib.has(o, name) && b.strict) Lib.error("ReferenceError", name + " is not defined");
										if (!Lib.setResult(o, name, stack[sp - 2], o) && b.strict) Lib.error("TypeError", "Cannot assign to read only property '" + name + "'");
										sp -= 2;
									case Op.with_delete_var:
										stack[sp - 1] = Lib.removeResult(o, name);
									case _:
										// (obj -> obj func: the object the call's this)
										stack[sp++] = Lib.has(o, name) ? Lib.getKey(o, name, o) : u;
								}
							}
						case Op.return_ | Op.return_async:
							return stack[sp - 1];
						case Op.return_undef:
							return u;
						case Op.check_ctor_return:
							var v = stack[sp - 1];
							if (Lib.isObject(v)) stack[sp++] = false;
							else if (!Lib.same(v, u)) Lib.error("TypeError", "Derived constructors may only return object or undefined");
							else stack[sp++] = true;
						case Op.check_ctor:
							if (Lib.same(f.newTarget, u)) Lib.error("TypeError", "Class constructor " + b.name + " cannot be invoked without 'new'");
						case Op.init_ctor:
							var parent = Lib.prototypeOf(f.fn);
							if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Super constructor " + Seed.text(parent) + " of anonymous class is not a constructor");
							stack[sp++] = Lib.construct(parent, f.args, f.newTarget);
						case Op.throw_:
							throw Frames.throwing(stack[--sp]);
						case Op.throw_error:
							throwError(consts[code[pc]], code[pc + 1]);
						case Op.regexp:
							sp--;
							stack[sp - 1] = Seed.libRegExp(stack[sp - 1], stack[sp]);
						case Op.get_super:
							var o:Dynamic = stack[sp - 1];
							stack[sp - 1] = Lib.isObject(o) ? Lib.prototypeOf(o) : null;

						case Op.get_var:
							// (the cache's hit in line: the global object's slot by its shape and key)
							var gc:GlobalCache = consts[code[pc++]];
							var g = globalObject, s = g == null ? null : g.shape, i = gc.slot;
							stack[sp++] = s == gc.shape && s != null && s.version == gc.version && gc.epoch == lexEpoch ? g.slots[i] : globalGet(gc, false);
						case Op.get_var_undef:
							stack[sp++] = globalGet(consts[code[pc++]], true);
						case Op.put_var:
							var gc:GlobalCache = consts[code[pc++]];
							var g = globalObject, s = g == null ? null : g.shape, i = gc.slot;
							if (s == gc.shape && s != null && s.version == gc.version && gc.epoch == lexEpoch && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0)
								g.slots[i] = stack[--sp];
							else globalPut(gc, stack[--sp], b.strict, false);
						case Op.put_var_init:
							globalPut(consts[code[pc++]], stack[--sp], b.strict, true);
						case Op.delete_var:
							stack[sp++] = deleteVar(consts[code[pc++]]);

						case Op.get_field:
							stack[sp - 1] = Sites.get(stack[sp - 1], consts[code[pc++]]);
						case Op.get_length:
							var o:Dynamic = stack[sp - 1];
							if (Std.isOfType(o, JsArray)) {
								pc++;
								var n:Float = (o : JsArray).length;
								stack[sp - 1] = n;
							} else if (Std.isOfType(o, String)) {
								pc++;
								var n:Float = (o : String).length;
								stack[sp - 1] = n;
							} else stack[sp - 1] = Sites.get(o, consts[code[pc++]]);
						case Op.get_field2:
							stack[sp] = Sites.get(stack[sp - 1], consts[code[pc++]]);
							sp++;
						case Op.put_field:
							sp -= 2;
							Sites.put(stack[sp], consts[code[pc++]], stack[sp + 1], !b.strict);
						case Op.get_array_el:
							sp--;
							stack[sp - 1] = Lib.get(stack[sp - 1], stack[sp]);
						case Op.get_array_el2:
							stack[sp - 1] = Lib.get(stack[sp - 2], stack[sp - 1]);
						case Op.get_array_el3:
							// obj prop -> obj key value
							var o = stack[sp - 2];
							if (o == null || Lib.same(o, u)) Lib.get(o, stack[sp - 1]);
							var k = propKey(stack[sp - 1]);
							stack[sp - 1] = k;
							stack[sp++] = Lib.get(o, k);
						case Op.put_array_el:
							sp -= 3;
							if (b.strict) Lib.put(stack[sp], stack[sp + 1], stack[sp + 2]);
							else sloppyPut(stack[sp], stack[sp + 1], stack[sp + 2]);
						case Op.get_super_value:
							// this proto key -> value
							sp -= 2;
							var p:Dynamic = stack[sp];
							stack[sp - 1] = p == null ? u : Lib.getKey(p, Lib.key(stack[sp + 1]), stack[sp - 1]);
						case Op.put_super_value:
							// this proto key value ->
							sp -= 4;
							var p:Dynamic = stack[sp + 1], k = Lib.key(stack[sp + 2]);
							if (!Lib.setResult(p == null ? stack[sp] : p, k, stack[sp + 3], stack[sp])) Lib.error("TypeError", "Cannot assign to read only property '" + k + "'");
						case Op.define_field:
							sp--;
							Lib.defineOwn(stack[sp - 1], consts[code[pc++]], stack[sp]);
						case Op.set_name:
							setName(stack[sp - 1], consts[code[pc++]]);
						case Op.set_name_computed:
							setName(stack[sp - 1], Symbols.functionName(Lib.key(stack[sp - 2])));
						case Op.set_proto:
							sp--;
							var p:Dynamic = stack[sp];
							if (p == null || Lib.isObject(p)) Lib.setPrototype(stack[sp - 1], p);
						case Op.set_home_object:
							var fn:Dynamic = stack[sp - 1];
							if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null) ((fn : JsFunction).code : Closure).home = stack[sp - 2];
						case Op.define_array_el:
							sp--;
							Lib.defineOwn(stack[sp - 2], Lib.key(stack[sp - 1]), stack[sp]);
						case Op.append:
							sp--;
							stack[sp - 1] = append(stack[sp - 2], stack[sp - 1], stack[sp]);
						case Op.copy_data_properties:
							var mask = code[pc++];
							copyDataProperties(stack[sp - 1 - (mask & 3)], stack[sp - 1 - (mask >> 2 & 7)], stack[sp - 1 - (mask >> 5 & 7)]);
						case Op.define_method:
							sp--;
							defineMethod(f, stack[sp - 1], consts[code[pc]], stack[sp], code[pc + 1]);
							pc += 2;
						case Op.define_method_computed:
							sp -= 2;
							defineMethod(f, stack[sp - 1], stack[sp], stack[sp + 1], code[pc++]);

						case Op.get_loc:
							stack[sp++] = stack[L + code[pc++]];
						case Op.put_loc:
							stack[L + code[pc++]] = stack[--sp];
						case Op.set_loc:
							stack[L + code[pc++]] = stack[sp - 1];
						case Op.set_loc_uninitialized:
							stack[L + code[pc++]] = UNINIT;
						case Op.get_loc_check:
							var v = stack[L + code[pc++]];
							if (v == UNINIT) uninitialized(b, code[pc - 1]);
							stack[sp++] = v;
						case Op.put_loc_check:
							var i = code[pc++];
							if (stack[L + i] == UNINIT) uninitialized(b, i);
							stack[L + i] = stack[--sp];
						case Op.put_loc_check_init:
							var i = code[pc++];
							if (stack[L + i] != UNINIT) Lib.error("ReferenceError", "Super constructor may only be called once");
							stack[L + i] = stack[--sp];
						case Op.get_cell:
							stack[sp++] = (stack[L + code[pc++]] : Ref).v;
						case Op.put_cell:
							(stack[L + code[pc++]] : Ref).v = stack[--sp];
						case Op.set_cell:
							(stack[L + code[pc++]] : Ref).v = stack[sp - 1];
						case Op.get_cell_check:
							var v = (stack[L + code[pc++]] : Ref).v;
							if (v == UNINIT) uninitialized(b, code[pc - 1]);
							stack[sp++] = v;
						case Op.put_cell_check:
							var r:Ref = stack[L + code[pc++]];
							if (r.v == UNINIT) uninitialized(b, code[pc - 1]);
							r.v = stack[--sp];
						case Op.put_cell_check_init:
							var r:Ref = stack[L + code[pc++]];
							if (r.v != UNINIT) Lib.error("ReferenceError", "Super constructor may only be called once");
							r.v = stack[--sp];
						case Op.new_cell:
							var i = code[pc++];
							stack[L + i] = new Ref(stack[L + i]);
						case Op.close_loc:
							var i = code[pc++];
							stack[L + i] = new Ref((stack[L + i] : Ref).v);
						case Op.get_var_ref:
							stack[sp++] = refs[code[pc++]].v;
						case Op.put_var_ref:
							refs[code[pc++]].v = stack[--sp];
						case Op.set_var_ref:
							refs[code[pc++]].v = stack[sp - 1];
						case Op.get_var_ref_check:
							var v = refs[code[pc++]].v;
							if (v == UNINIT) uninitializedRef(b, code[pc - 1]);
							stack[sp++] = v;
						case Op.put_var_ref_check:
							var r = refs[code[pc++]];
							if (r.v == UNINIT) uninitializedRef(b, code[pc - 1]);
							r.v = stack[--sp];
						case Op.put_var_ref_check_init:
							var r = refs[code[pc++]];
							if (r.v != UNINIT) Lib.error("ReferenceError", "Super constructor may only be called once");
							r.v = stack[--sp];

						case Op.cmp_jump:
							sp -= 2;
							var x:Dynamic = stack[sp], y:Dynamic = stack[sp + 1], r:Bool;
							var kind = code[pc];
							if (Lib.isNumber(x) && Lib.isNumber(y)) {
								var p:Float = x, q:Float = y;
								r = switch kind {
									case 0: p < q;
									case 1: p <= q;
									case 2: p > q;
									case 3: p >= q;
									case 4: p == q;
									case _: p != q;
								}
							} else r = switch kind {
								case 0: Lib.relation(x, y, "<");
								case 1: Lib.relation(x, y, "<=");
								case 2: Lib.relation(x, y, ">");
								case 3: Lib.relation(x, y, ">=");
								case 4: Seed.strictEq(x, y);
								case _: !Seed.strictEq(x, y);
							}
							pc = r == (code[pc + 1] != 0) ? code[pc + 2] : pc + 3;
						case Op.if_false:
							if (Seed.truth(stack[--sp])) pc++;
							else pc = code[pc];
						case Op.if_true:
							if (Seed.truth(stack[--sp])) pc = code[pc];
							else pc++;
						case Op.goto_:
							pc = code[pc];
						case Op.catch_:
							stack[sp++] = consts[code[pc++]];
						case Op.gosub:
							stack[sp++] = pc + 1;
							pc = code[pc];
						case Op.ret:
							pc = stack[--sp];
						case Op.nip_catch:
							var v = stack[sp - 1], i = sp - 2;
							while (i >= 0 && !Std.isOfType(stack[i], CatchMark)) i--;
							stack[i] = v;
							sp = i + 1;

						case Op.to_object:
							stack[sp - 1] = Lib.toObject(stack[sp - 1]);
						case Op.to_propkey:
							stack[sp - 1] = propKey(stack[sp - 1]);

						case Op.for_in_start:
							var o:Dynamic = stack[sp - 1];
							var keys:JsArray = Lib.forInKeys(o);
							stack[sp - 1] = new ForIn(o, Lib.toList(keys));
						case Op.for_in_next:
							var k = forInNext(stack[sp - 1]);
							if (k == UNINIT) {
								stack[sp++] = u;
								stack[sp++] = true;
							} else {
								stack[sp++] = k;
								stack[sp++] = false;
							}
						case Op.for_of_start:
							var it = Lib.iterator(stack[sp - 1]);
							stack[sp - 1] = it;
							stack[sp++] = Lib.getNamed(it, "next");
							stack[sp++] = ITER_MARK;
						case Op.for_of_next:
							var v = iterNext(stack, sp - 3 - code[pc++]);
							if (v == UNINIT) {
								stack[sp++] = u;
								stack[sp++] = true;
							} else {
								stack[sp++] = v;
								stack[sp++] = false;
							}
						case Op.for_await_of_start:
							var it = Promises.asyncIterator(stack[sp - 1]);
							stack[sp - 1] = it;
							stack[sp++] = Lib.getNamed(it, "next");
							stack[sp++] = ITER_MARK;
						case Op.for_await_of_next:
							stack[sp] = Lib.call(stack[sp - 2], stack[sp - 3], []);
							sp++;
						case Op.iterator_get_value_done:
							var r:Dynamic = stack[sp - 1];
							if (!Lib.isObject(r)) Lib.error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
							var done = Seed.truth(Lib.getNamed(r, "done"));
							stack[sp - 1] = done ? u : Lib.getNamed(r, "value");
							// (an iterator that is over is not closed: undefined in its place, iter next catch value)
							if (done) stack[sp - 4] = u;
							stack[sp++] = done;
						case Op.iterator_next:
							// iter next _ value -> iter next _ result
							stack[sp - 1] = Lib.call(stack[sp - 3], stack[sp - 4], [stack[sp - 1]]);
						case Op.iterator_call:
							// iter next _ value -> iter next _ result, whether there was no such method
							var flags = code[pc++];
							var method:Dynamic = Lib.getNamed(stack[sp - 4], flags & 1 != 0 ? "throw" : "return");
							if (method == null || Lib.same(method, u)) stack[sp++] = true;
							else {
								stack[sp - 1] = Lib.call(method, stack[sp - 4], flags & 2 != 0 ? [] : [stack[sp - 1]]);
								stack[sp++] = false;
							}
						case Op.yield_star:
							// (the inner result's value: the generator makes its own result of it)
							var v = Lib.getNamed(stack[sp - 1], "value");
							f.pc = pc;
							f.sp = sp;
							f.stopped = 2;
							Async.suspend(f.gen, 0, 0, "");
							return v;
						case Op.async_yield_star:
							f.pc = pc;
							f.sp = sp;
							f.stopped = 2;
							Async.suspend(f.gen, 0, 0, "");
							return stack[sp - 1];
						case Op.to_string:
							var v:Dynamic = stack[sp - 1];
							if (!Std.isOfType(v, String)) stack[sp - 1] = Seed.text(v);
						case Op.private_symbol:
							stack[sp++] = privateSymbol(consts[code[pc++]]);
						case Op.get_private_field:
							sp--;
							stack[sp - 1] = Lib.privateGet(stack[sp - 1], stack[sp]);
						case Op.put_private_field:
							// obj value key ->
							sp -= 3;
							Lib.privateSet(stack[sp], stack[sp + 2], stack[sp + 1]);
						case Op.define_private_field:
							// obj key value -> obj
							sp -= 2;
							Lib.privateDefine(stack[sp - 1], stack[sp], stack[sp + 1], 0);
						case Op.private_in:
							// obj key -> whether it has it (a method or an accessor: its class's brand)
							sp--;
							var o:Dynamic = stack[sp - 1], k:Dynamic = stack[sp];
							if (!Lib.isObject(o)) Lib.error("TypeError", "Cannot use 'in' operator to search for a private member in " + Seed.text(o));
							stack[sp - 1] = Std.isOfType(k, JsFunction) ? hasBrand(o, k) : Lib.privateHas(o, k);
						case Op.add_brand:
							sp -= 2;
							addBrand(stack[sp], stack[sp + 1]);
						case Op.check_brand:
							if (!hasBrand(stack[sp - 2], stack[sp - 1])) Lib.error("TypeError", "Receiver must be an instance of the class that declares the private member");
						case Op.define_class | Op.define_class_computed:
							// parent code -> constructor prototype (computed: the name's key under them)
							var computed = code[pc - 1] == Op.define_class_computed;
							var name:String = computed ? Symbols.functionName(Lib.key(stack[sp - 3])) : consts[code[pc]];
							var ctor = defineClass(f, stack[sp - 2], stack[sp - 1], name, code[pc + 1] & 1 != 0);
							pc += 2;
							stack[sp - 2] = ctor;
							stack[sp - 1] = ctor.getOwn("prototype");
						case Op.iterator_check_object:
							if (!Lib.isObject(stack[sp - 1])) Lib.error("TypeError", "Iterator result " + Seed.text(stack[sp - 1]) + " is not an object");
						case Op.iterator_close:
							sp -= 3;
							Lib.close(stack[sp], false);

						case Op.neg:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = -v;
						case Op.plus:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = v;
						case Op.dec:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = v - 1;
						case Op.inc:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = v + 1;
						case Op.post_dec:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = v;
							stack[sp++] = v - 1;
						case Op.post_inc:
							var v:Float = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = v;
							stack[sp++] = v + 1;
						case Op.not:
							var v:Float = ~Lib.toInt32(stack[sp - 1]);
							stack[sp - 1] = v;
						case Op.lnot:
							stack[sp - 1] = !Seed.truth(stack[sp - 1]);
						case Op.typeof_:
							stack[sp - 1] = Seed.typeOf(stack[sp - 1]);
						case Op.delete_:
							sp--;
							stack[sp - 1] = deleteProperty(stack[sp - 1], stack[sp], b.strict);

						case Op.add:
							sp--;
							var x:Dynamic = stack[sp - 1], y:Dynamic = stack[sp];
							if (Lib.isNumber(x) && Lib.isNumber(y)) {
								var r:Float = (x : Float) + (y : Float);
								stack[sp - 1] = r;
							} else stack[sp - 1] = Seed.add(x, y);
						case Op.sub:
							sp--;
							var r:Float = Seed.numeric(stack[sp - 1]) - Seed.numeric(stack[sp]);
							stack[sp - 1] = r;
						case Op.mul:
							sp--;
							var r:Float = Seed.numeric(stack[sp - 1]) * Seed.numeric(stack[sp]);
							stack[sp - 1] = r;
						case Op.div:
							sp--;
							var r:Float = Seed.numeric(stack[sp - 1]) / Seed.numeric(stack[sp]);
							stack[sp - 1] = r;
						case Op.mod:
							sp--;
							var x = Seed.numeric(stack[sp - 1]), y = Seed.numeric(stack[sp]);
							// (two small non-negative integers: an integer remainder, no fmod)
							if (x > 0 && y > 0 && x < 2147483648.0 && y < 2147483648.0 && x == Math.ffloor(x) && y == Math.ffloor(y)) {
								var r:Float = Std.int(x) % Std.int(y);
								stack[sp - 1] = r;
							} else stack[sp - 1] = Seed.modulo(x, y);
						case Op.pow:
							sp--;
							var x = Seed.numeric(stack[sp - 1]);
							stack[sp - 1] = Seed.power(x, Seed.numeric(stack[sp]));
						case Op.shl:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							var r:Float = x << (Lib.toInt32(stack[sp]) & 31);
							stack[sp - 1] = r;
						case Op.sar:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							var r:Float = x >> (Lib.toInt32(stack[sp]) & 31);
							stack[sp - 1] = r;
						case Op.shr:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							stack[sp - 1] = Seed.libUnsigned(x >>> (Lib.toInt32(stack[sp]) & 31));
						case Op.lt:
							sp--;
							var x:Dynamic = stack[sp - 1], y:Dynamic = stack[sp];
							stack[sp - 1] = Lib.isNumber(x) && Lib.isNumber(y) ? (x : Float) < (y : Float) : Lib.relation(x, y, "<");
						case Op.lte:
							sp--;
							var x:Dynamic = stack[sp - 1], y:Dynamic = stack[sp];
							stack[sp - 1] = Lib.isNumber(x) && Lib.isNumber(y) ? (x : Float) <= (y : Float) : Lib.relation(x, y, "<=");
						case Op.gt:
							sp--;
							var x:Dynamic = stack[sp - 1], y:Dynamic = stack[sp];
							stack[sp - 1] = Lib.isNumber(x) && Lib.isNumber(y) ? (x : Float) > (y : Float) : Lib.relation(x, y, ">");
						case Op.gte:
							sp--;
							var x:Dynamic = stack[sp - 1], y:Dynamic = stack[sp];
							stack[sp - 1] = Lib.isNumber(x) && Lib.isNumber(y) ? (x : Float) >= (y : Float) : Lib.relation(x, y, ">=");
						case Op.instanceof_:
							sp--;
							stack[sp - 1] = Lib.instanceOf(stack[sp - 1], stack[sp]);
						case Op.in_:
							sp--;
							if (!Lib.isObject(stack[sp])) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(Lib.key(stack[sp - 1])) + "' in " + Seed.text(stack[sp]));
							stack[sp - 1] = Lib.has(stack[sp], stack[sp - 1]);
						case Op.eq:
							sp--;
							stack[sp - 1] = Seed.looseEq(stack[sp - 1], stack[sp]);
						case Op.neq:
							sp--;
							stack[sp - 1] = !Seed.looseEq(stack[sp - 1], stack[sp]);
						case Op.strict_eq:
							sp--;
							stack[sp - 1] = Seed.strictEq(stack[sp - 1], stack[sp]);
						case Op.strict_neq:
							sp--;
							stack[sp - 1] = !Seed.strictEq(stack[sp - 1], stack[sp]);
						case Op.and:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							var r:Float = x & Lib.toInt32(stack[sp]);
							stack[sp - 1] = r;
						case Op.xor:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							var r:Float = x ^ Lib.toInt32(stack[sp]);
							stack[sp - 1] = r;
						case Op.or:
							sp--;
							var x = Lib.toInt32(stack[sp - 1]);
							var r:Float = x | Lib.toInt32(stack[sp]);
							stack[sp - 1] = r;
						case Op.is_undefined_or_null:
							var v:Dynamic = stack[sp - 1];
							stack[sp - 1] = v == null || Lib.same(v, u);
						case Op.is_undefined:
							stack[sp - 1] = Lib.same(stack[sp - 1], u);
						case Op.is_null:
							var v:Dynamic = stack[sp - 1];
							stack[sp - 1] = v == null;
						case Op.nop:

						case Op.import_:
							// (import(): Modules' when it is there, a rejection where it is not)
							var spec = stack[sp - 1];
							stack[sp - 1] = dynamicImport != null ? dynamicImport(spec, b.url)
								: Lib.callNamed(Builtins.global("Promise"), "reject", [Builtins.makeError("TypeError", "import() is not supported here")]);
						case Op.initial_yield:
							f.pc = pc;
							f.sp = sp;
							return INITIAL;
						case Op.yield_:
							f.pc = pc;
							f.sp = sp;
							f.stopped = 1;
							Async.suspend(f.gen, 0, 0, "");
							return stack[sp - 1];
						case Op.await_:
							f.pc = pc;
							f.sp = sp;
							f.stopped = 0;
							Async.suspend(f.gen, 0, 1, "");
							return stack[sp - 1];
						case var op:
							return more(f, op);
					}
				}
			} catch (e:Dynamic) {
				// the nearest catch on the stack; a for-of's iterator on the way is closed
				var handled = false;
				current = f;
				// (the catches of this frame only: below its stack are its locals and its callers')
				var bottom = f.stackBase;
				if (f.S == values) top = L + b.localCount + b.maxStack;
				if (f.depth >= 0) depth = f.depth + 1;
				while (sp > bottom) {
					var v:Dynamic = stack[--sp];
					if (!Std.isOfType(v, CatchMark)) continue;
					var m:CatchMark = v;
					if (m.pos == 0) {
						sp -= 2;
						Lib.close(stack[sp], true);
					} else {
						stack[sp++] = e;
						pc = m.pos;
						handled = true;
						break;
					}
				}
				if (!handled) throw e;
			}
		}
	}

	// (no function for sure: undefined, null, an object that is none; the rest Lib's call judges)
	static inline function callable(fn:Dynamic):Bool
		return !(fn == null || Lib.same(fn, Lib.undef()) || Std.isOfType(fn, JsObject) && !Std.isOfType(fn, JsFunction));

	// (a call of what is no function: its callee named as its source says it, as V8's message)
	static function notFunction(b:Code, at:Int, fn:Dynamic):Dynamic {
		var name = b.callees?.get(at);
		return Lib.error("TypeError", (name ?? (Lib.same(fn, Lib.undef()) ? "undefined" : Seed.typeOf(fn) == "object" && fn != null ? "object" : Inspect.inspect(fn))) + " is not a function");
	}

	// (the operations that come with the rest of the syntax)
	static function more(f:Frame, op:Int):Dynamic return Lib.error("SyntaxError", "eval: an operation not supported yet (" + op + ")");
}
