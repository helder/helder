package helder.js;

import helder.js.Values;
import helder.js.Lib.*;
import helder.js.Async.JsGenerator;

// A promise is how helder's graph sees async work (an Awaitable): a
// computation returning one is async, its answer the promise's value; an
// async function's promise, cancelled when the run that asked is
// superseded, stops the function at its pending await (Promises.async).
class JsPromise extends JsObject implements helder.core.graph.Awaitable<Dynamic> {
	public var state = 0; // 0 pending, 1 fulfilled, 2 rejected
	public var value:Dynamic = null;
	public var reactions:Array<Reaction> = [];
	public var handled = false;
	// (an async function's: stops it)
	public var canceller:Null<Void->Void> = null;
	// (the async function awaiting it: an error's async frames, Async.awaits)
	public var awaiter:Null<JsGenerator> = null;
	override public function tag():String return "Promise";

	public function onAnswer(ok:Dynamic->Void, fail:Dynamic->Void):Void Promises.observe(this, ok, fail);

	public function cancel():Void {
		var c = canceller;
		canceller = null;
		if (c != null) c();
	}
}

// Where the event loop's work goes when a host loop runs the program
// (helder.core.async's, under helder's API: Interop.hostLoop): a microtask
// checkpoint asked for, a timer, the loop run to its end.
interface EventHost {
	function checkpoint():Void;
	// f after ms; the function returned cancels it
	function timer(ms:Float, f:Void->Void):Void->Void;
	function run():Void;
}

// A then() registration (host callbacks are wrapped as native functions: see host).
class Reaction {
	public var onFulfilled:Dynamic;
	public var onRejected:Dynamic;
	public var child:JsPromise;
	// (the store then() was called in: its callbacks run there, helder.core.graph.Atoms;
	// dropped once it is cleared or let go)
	public final store = helder.core.graph.Atoms.current;
	public final generation = helder.core.graph.Atoms.current?.generation ?? 0;
	public function new(f:Dynamic, r:Dynamic, child:JsPromise) {
		onFulfilled = f;
		onRejected = r;
		this.child = child;
	}
}

class JsFromSync extends JsObject {
	public final steps:Steps;
	public function new(proto:JsObject, steps:Steps) {
		super(proto);
		this.steps = steps;
	}
}

class JsAsyncGenerator extends JsGenerator {
	public var requests:Array<{mode:Int, value:Dynamic, promise:JsPromise}> = [];
	public var busy = false;
	override public function tag():String return "AsyncGenerator";
}

class Timer {
	public var id:Int;
	public var due:Float;
	public var seq:Int;
	public var callback:Dynamic;
	public var args:Array<Dynamic>;
	public var interval:Float;
	public final store = helder.core.graph.Atoms.current;
	public final generation = helder.core.graph.Atoms.current?.generation ?? 0;

	// (its store still the one it was set in: else it is let go)
	public inline function live():Bool
		return helder.core.graph.Atoms.live(store, generation);
	public function new() {}
}

// Promises, async functions, the microtask queue, timers and the event loop
// (Node's order: microtasks after each callback, then due timers, then immediates).
class Promises {
	// helder's untyped async value as a promise: a task's (its result, its error an
	// Error, a cancellation an AbortError; the promise cancelled, the task), an awaitable's
	public static function fromHaxe(v:Dynamic):Dynamic {
		if (!Std.isOfType(v, helder.core.async.Task)) return ofAwaitable(v);
		var t:helder.core.async.Task<Dynamic> = v;
		var later = new helder.core.graph.Awaitable.Later<Dynamic>();
		t.onCompletion((r, e) -> if (e == null) later.resolve(r) else if (Std.isOfType(e, haxe.exceptions.CancellationException)) later.reject(abortError())
			else later.reject(Builtins.makeError("Error", e.message)));
		var p:JsPromise = ofAwaitable(later);
		p.canceller = () -> t.cancel();
		return p;
	}

	public static var PromiseProto:JsObject;
	static var PromiseCtor:JsFunction;
	static var jobs:Array<() -> Void> = [];
	static var timers:Array<Timer> = [];
	static var immediates:Array<Timer> = [];
	static var timerSeq = 0;
	static var unhandled:Array<JsPromise> = [];
	static var start:Float = 0;
	// An embedding host can request a microtask checkpoint on its own loop.
	// The standalone JS runner leaves this unset and keeps its existing loop.
	public static var requestCheckpoint:(() -> Void) = null;
	// (the host loop the jobs and timers run on, when one does: EventHost)
	public static var eventHost:Null<EventHost> = null;
	static var hostTimers:Map<Int, Void->Void> = [];
	static var draining = false;
	// (a timer's string handler: whether it may be compiled, asked as the timer is set, and its run; Eval's)
	public static var strings:Null<{allows:String->Bool, run:String->Dynamic}> = null;

	public static function enqueue(job:() -> Void):Void {
		jobs.push(job);
		if (requestCheckpoint != null) requestCheckpoint();
		if (eventHost != null && !draining) eventHost.checkpoint();
	}

	public static function clearQueues():Void {
		jobs = [];
		timers = [];
		immediates = [];
		unhandled = [];
	}

	// ok or fail p's outcome (helder's graph waiting for it: Awaitable)
	public static function observe(p:JsPromise, ok:Dynamic->Void, fail:Dynamic->Void):Void
		then(p, host(v -> ok(v)), host(e -> fail(e)), null);

	public static function setup():Void {
		start = Sys.time();
		setupAsyncGenerators();
		PromiseProto = new JsObject(Builtins.ObjectProto);
		PromiseProto.setOwn(Symbols.toStringTag, "Promise", Attr.HIDDEN | Attr.READONLY);
		PromiseCtor = Builtins.nativeFunction("Promise", 1, (_, a, nt) -> {
			if (same(nt, undef())) error("TypeError", "Promise constructor cannot be invoked without 'new'");
			var executor = arg(a, 0);
			if (!isCallable(executor)) error("TypeError", "Promise resolver " + Inspect.inspect(executor) + " is not a function");
			var p = create(protoFrom(nt, PromiseProto));
			var fns = resolvingFunctions(p);
			try call(executor, undef(), fns) catch (e:Dynamic) call(fns[1], undef(), [e]);
			return p;
		}, true);
		PromiseCtor.setOwn("prototype", PromiseProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		PromiseProto.setOwn("constructor", PromiseCtor, Attr.HIDDEN);
		Builtins.globals.set("Promise", PromiseCtor);
		function method(target:JsObject, name:String, arity:Int, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic) target.setOwn(name, Builtins.nativeFunction(name, arity, fn), Attr.HIDDEN);
		method(PromiseProto, "then", 2, (t, a, _) -> chain(thisPromise(t, "then"), arg(a, 0), arg(a, 1), species(t, PromiseCtor)));
		method(PromiseProto, "catch", 1, (t, a, _) -> callMethod(t, "then", [undef(), arg(a, 0)]));
		method(PromiseProto, "finally", 1, (t, a, _) -> {
			if (!isObject(t)) return error("TypeError", "Promise.finally receiver must be an object");
			var ctor = species(t, PromiseCtor), f = arg(a, 0);
			if (!isCallable(f)) return callMethod(t, "then", [f, f]);
			var onF = Builtins.nativeFunction("", 1, (_, v, _) -> {
				var r = call(f, undef(), []);
				return callMethod(resolveFor(ctor, r), "then", [Builtins.nativeFunction("", 0, (_, _, _) -> arg(v, 0))]);});
			var onR = Builtins.nativeFunction("", 1, (_, v, _) -> {
				var r = call(f, undef(), []);
				return callMethod(resolveFor(ctor, r), "then", [Builtins.nativeFunction("", 0, (_, _, _) -> throw arg(v, 0))]);});
			return callMethod(t, "then", [onF, onR]);
		});
		method(PromiseCtor, "resolve", 1, (t, a, _) -> resolveFor(t, arg(a, 0)));
		method(PromiseCtor, "reject", 1, (t, a, _) -> {
			var cap = capability(t);
			call(cap.reject, undef(), [arg(a, 0)]);
			return cap.promise;});
		method(PromiseCtor, "withResolvers", 0, (t, _, _) -> {
			var cap = capability(t);
			return object(["promise", "resolve", "reject"], [cap.promise, cap.resolve, cap.reject]);});
		method(PromiseCtor, "try", 1, (t, a, _) -> {
			if (!isObject(t)) return error("TypeError", "Promise.try receiver must be an object");
			var value:Dynamic;
			try value = call(arg(a, 0), undef(), a.slice(1)) catch (e:Dynamic) {
				var cap = capability(t);
				call(cap.reject, undef(), [e]);
				return cap.promise;
			}
			return resolveFor(t, value);
		});
		PromiseCtor.setOwn(Symbols.species, new Accessor(Builtins.nativeFunction("get [Symbol.species]", 0, (t, _, _) -> t), null), Attr.HIDDEN);
		for (name in ["all", "allSettled", "any", "race"]) method(PromiseCtor, name, 1, (t, a, _) -> combinator(name, t, arg(a, 0)));
		method(Builtins.globals.get("globalThis"), "queueMicrotask", 1, (_, a, _) -> {
			var f = arg(a, 0);
			if (!isCallable(f)) error("TypeError", "The \"callback\" argument must be of type function. Received " + Inspect.inspect(f));
			enqueue(() -> call(f, undef(), []));
			return undef();});
		var global:JsObject = Builtins.globals.get("globalThis");
		Builtins.globals.set("queueMicrotask", global.getOwn("queueMicrotask"));
		function timerFunction(name:String, repeat:Bool, immediate:Bool) {
			var f = Builtins.nativeFunction(name, immediate ? 1 : 2, (_, a, _) -> {
				var cb = arg(a, 0);
				// (HTML's string handler, where an interpreter is there to compile it when the timer runs)
				if (!isCallable(cb) && strings != null && !immediate) {
					var src = Seed.text(cb), s = strings;
					// (HTML's timer initialization steps: refused, no timer and 0)
					if (!s.allows(src)) return 0;
					cb = Builtins.nativeFunction("", 0, (_, _, _) -> s.run(src));
				}
				if (!isCallable(cb)) error("TypeError", "The \"callback\" argument must be of type function. Received " + Inspect.inspect(cb));
				var t = new Timer();
				t.id = ++timerSeq;
				t.seq = t.id;
				t.callback = cb;
				t.args = a.slice(immediate ? 1 : 2);
				var delay = immediate ? 0 : Seed.numeric(arg(a, 1));
				if (!(delay >= 1 && delay <= 2147483647)) delay = 1;
				t.interval = repeat ? delay : -1;
				t.due = now() + delay;
				var at = helder.core.Now.after;
				if (at != null) screenTimer(t, at, delay);
				else if (eventHost != null) hostTimer(t);
				else if (immediate) immediates.push(t); else timers.push(t);
				return t.id;
			});
			Builtins.globals.set(name, f);
			global.setOwn(name, f, Attr.HIDDEN);
		}
		timerFunction("setTimeout", false, false);
		timerFunction("setInterval", true, false);
		timerFunction("setImmediate", false, true);
		for (name in ["clearTimeout", "clearInterval", "clearImmediate"]) {
			var f = Builtins.nativeFunction(name, 1, (_, a, _) -> {
				var id = Seed.numeric(arg(a, 0));
				var cancel = hostTimers.get(Std.int(id));
				if (cancel != null && id == Std.int(id)) {
					hostTimers.remove(Std.int(id));
					cancel();
				}
				timers = timers.filter(t -> t.id != id);
				immediates = immediates.filter(t -> t.id != id);
				return undef();
			});
			Builtins.globals.set(name, f);
			global.setOwn(name, f, Attr.HIDDEN);
		}
	}

	// (a timer set in a screen (a preview host's): on its virtual clock, not
	// the host's loop, so that a still or a loop is the same each time; its
	// callback, then the microtasks; an interval set again first)
	static function screenTimer(t:Timer, after:(Float, Void->Void)->(Void->Void), delay:Float):Void {
		hostTimers.set(t.id, after(delay, () -> {
			if (!hostTimers.exists(t.id)) return;
			if (!t.live()) {
				hostTimers.remove(t.id);
				return;
			}
			if (t.interval >= 0) screenTimer(t, after, t.interval) else hostTimers.remove(t.id);
			inStore(t);
			drain();
		}));
	}

	// (a timer on the host's loop: its callback, then the microtasks; an
	// interval set again first; clamp setInterval to 4ms minimum per HTML §8.6)
	static function hostTimer(t:Timer):Void {
		var delay = t.interval >= 0 ? Math.max(0.004, t.interval) : Math.max(0.0, t.due - now());
		hostTimers.set(t.id, eventHost.timer(delay, () -> {
			if (!hostTimers.exists(t.id)) return;
			if (!t.live()) {
				hostTimers.remove(t.id);
				return;
			}
			if (t.interval >= 0) hostTimer(t) else hostTimers.remove(t.id);
			inStore(t);
			drain();
		}));
	}

	static function capability(ctor:Dynamic):{promise:Dynamic, resolve:Dynamic, reject:Dynamic} {
		if (!isConstructor(ctor)) return error("TypeError", "Promise constructor is not a constructor");
		var resolveFn:Dynamic = undef(), rejectFn:Dynamic = undef();
		var executor = Builtins.nativeFunction("", 2, (_, a, _) -> {
			if (!same(resolveFn, undef()) || !same(rejectFn, undef())) return error("TypeError", "Promise executor called twice");
			resolveFn = arg(a, 0);
			rejectFn = arg(a, 1);
			return undef();
		});
		var promise = construct(ctor, [executor], ctor);
		if (!isCallable(resolveFn) || !isCallable(rejectFn)) return error("TypeError", "Promise resolve/reject must be callable");
		return {promise: promise, resolve: resolveFn, reject: rejectFn};
	}

	static function resolveFor(ctor:Dynamic, v:Dynamic):Dynamic {
		if (!isObject(ctor)) return error("TypeError", "Promise.resolve receiver must be an object");
		if (Std.isOfType(v, JsPromise) && same(get(v, "constructor"), ctor)) return v;
		var cap = capability(ctor);
		call(cap.resolve, undef(), [v]);
		return cap.promise;
	}

	static function chain(p:JsPromise, f:Dynamic, r:Dynamic, ctor:Dynamic):Dynamic {
		var cap = capability(ctor);
		function handle(handler:Dynamic, rejected:Bool, v:Dynamic):Void {
			if (!isCallable(handler)) {
				call(rejected ? cap.reject : cap.resolve, undef(), [v]);
				return;
			}
			var result:Dynamic;
			try result = call(handler, undef(), [v]) catch (e:Dynamic) {
				call(cap.reject, undef(), [e]);
				return;
			}
			call(cap.resolve, undef(), [result]);
		}
		then(p, host(v -> handle(f, false, v)), host(v -> handle(r, true, v)), null);
		return cap.promise;
	}

	public static function now():Float return (Sys.time() - start) * 1000;

	static function create(proto:JsObject):JsPromise return new JsPromise(proto);

	static function thisPromise(t:Dynamic, name:String):JsPromise {
		if (!Std.isOfType(t, JsPromise)) error("TypeError", "Method Promise.prototype." + name + " called on incompatible receiver " + Inspect.inspect(t));
		return t;
	}

	public static function resolved(v:Dynamic):JsPromise {
		if (Std.isOfType(v, JsPromise) && same(getNamed(v, "constructor"), PromiseCtor)) return v;
		var p = create(PromiseProto);
		resolve(p, v);
		return p;
	}

	static function resolvingFunctions(p:JsPromise):Array<Dynamic> {
		var done = false;
		return [
			Builtins.nativeFunction("", 1, (_, a, _) -> {
				if (!done) {
					done = true;
					resolve(p, arg(a, 0));
				}
				return undef();}),
			Builtins.nativeFunction("", 1, (_, a, _) -> {
				if (!done) {
					done = true;
					reject(p, arg(a, 0));
				}
				return undef();})
		];
	}

	// The promise resolution procedure: thenables are adopted in a job.
	public static function resolve(p:JsPromise, v:Dynamic):Void {
		if (v == p) {
			reject(p, Builtins.makeError("TypeError", "Chaining cycle detected for promise #<Promise>"));
			return;
		}
		if (!isObject(v)) {
			settle(p, 1, v);
			return;
		}
		var thenFn:Dynamic;
		try thenFn = get(v, "then") catch (e:Dynamic) {
			reject(p, e);
			return;
		}
		if (!isCallable(thenFn)) {
			settle(p, 1, v);
			return;
		}
		enqueue(() -> {
			var fns = resolvingFunctions(p);
			try call(thenFn, v, fns) catch (e:Dynamic) call(fns[1], undef(), [e]);
		});
	}

	public static function reject(p:JsPromise, e:Dynamic):Void {
		settle(p, 2, e);
		if (!p.handled) unhandled.push(p);
		if (requestCheckpoint != null) requestCheckpoint();
		if (eventHost != null && !draining) eventHost.checkpoint();
	}

	static function settle(p:JsPromise, state:Int, v:Dynamic):Void {
		if (p.state != 0) return;
		p.state = state;
		p.value = v;
		for (r in p.reactions) schedule(p, r);
		p.reactions = [];
	}

	static function then(p:JsPromise, onFulfilled:Dynamic, onRejected:Dynamic, child:JsPromise):JsPromise {
		var r = new Reaction(onFulfilled, onRejected, child);
		if (p.state == 0) p.reactions.push(r); else schedule(p, r);
		if (!p.handled) {
			p.handled = true;
			unhandled.remove(p);
		}
		return child;
	}

	// (a timer's callback in the store that set it)
	// (a host that reports what a task throws, as a browser does, rather than ending: the DOM's window)
	public static var report:Null<Dynamic->Void> = null;

	static function inStore(t:Timer):Void {
		if (!t.live()) return;
		var was = helder.core.graph.Atoms.current;
		helder.core.graph.Atoms.current = t.store;
		try call(t.callback, undef(), t.args) catch (e:haxe.Exception) {
			helder.core.graph.Atoms.current = was;
			if (report != null) {
				report(Std.isOfType(e, haxe.ValueException) ? (cast e : haxe.ValueException).value : e);
				return;
			}
			throw helder.core.async.Errors.kept(e);
		}
		helder.core.graph.Atoms.current = was;
	}

	static function schedule(p:JsPromise, r:Reaction):Void {
		var state = p.state, value = p.value;
		enqueue(() -> {
			if (!helder.core.graph.Atoms.live(r.store, r.generation)) return;
			var handler = state == 1 ? r.onFulfilled : r.onRejected;
			if (handler == null) {
				if (r.child != null) {
					if (state == 1) resolve(r.child, value); else reject(r.child, value);
				}
				return;
			}
			var was = helder.core.graph.Atoms.current;
			helder.core.graph.Atoms.current = r.store;
			try {
				var result = call(handler, undef(), [value]);
				helder.core.graph.Atoms.current = was;
				if (r.child != null) resolve(r.child, result);
			}
			catch (e:haxe.Exception) {
				helder.core.graph.Atoms.current = was;
				if (r.child == null) throw helder.core.async.Errors.kept(e);
				reject(r.child, Frames.value(e));
			}
		});
	}

	static function host(f:Dynamic->Void):Dynamic return Builtins.nativeFunction("", 1, (_, a, _) -> {
		f(arg(a, 0));
		return undef();});

	static function combinator(name:String, ctor:Dynamic, iterable:Dynamic):Dynamic {
		var cap = capability(ctor);
		var promiseResolve:Dynamic;
		try {
			promiseResolve = get(ctor, "resolve");
			if (!isCallable(promiseResolve)) error("TypeError", "Promise resolve is not a function");
		} catch (e:Dynamic) {
			call(cap.reject, undef(), [e]);
			return cap.promise;
		}
		var it:Dynamic;
		var nextMethod:Dynamic;
		try {
			it = iterator(iterable);
			nextMethod = get(it, "next");
		} catch (e:Dynamic) {
			call(cap.reject, undef(), [e]);
			return cap.promise;
		}
		var values:Array<Dynamic> = [];
		var remaining = 1;
		var index = 0;
		var iteratorDone = false;
		var emptyAny = false;
		try {
			while (true) {
				iteratorDone = true;
				var r = call(nextMethod, it, []);
				if (!isObject(r)) error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
				if (Seed.truth(get(r, "done"))) break;
				var nextValue = get(r, "value");
				iteratorDone = false;
				if (name == "race") {
					var nextPromise = call(promiseResolve, ctor, [nextValue]);
					callMethod(nextPromise, "then", [cap.resolve, cap.reject]);
				} else {
					values.push(undef());
					var nextPromise = call(promiseResolve, ctor, [nextValue]);
					var idx = index;
					var called = false;
					switch (name) {
						case "all":
							var onFulfilled = Builtins.nativeFunction("", 1, (_, a, _) -> {
								if (called) return undef();
								called = true;
								values[idx] = arg(a, 0);
								if (--remaining == 0) call(cap.resolve, undef(), [array(values)]);
								return undef();
							});
							remaining++;
							callMethod(nextPromise, "then", [onFulfilled, cap.reject]);
						case "allSettled":
							var onFulfilled = Builtins.nativeFunction("", 1, (_, a, _) -> {
								if (called) return undef();
								called = true;
								values[idx] = object(["status", "value"], ["fulfilled", arg(a, 0)]);
								if (--remaining == 0) call(cap.resolve, undef(), [array(values)]);
								return undef();
							});
							var onRejected = Builtins.nativeFunction("", 1, (_, a, _) -> {
								if (called) return undef();
								called = true;
								values[idx] = object(["status", "reason"], ["rejected", arg(a, 0)]);
								if (--remaining == 0) call(cap.resolve, undef(), [array(values)]);
								return undef();
							});
							remaining++;
							callMethod(nextPromise, "then", [onFulfilled, onRejected]);
						case "any":
							var onRejected = Builtins.nativeFunction("", 1, (_, a, _) -> {
								if (called) return undef();
								called = true;
								values[idx] = arg(a, 0);
								if (--remaining == 0) call(cap.reject, undef(), [aggregate(values)]);
								return undef();
							});
							remaining++;
							callMethod(nextPromise, "then", [cap.resolve, onRejected]);
						case _:
					}
					index++;
				}
			}
			if (name != "race" && --remaining == 0) {
				if (name == "any") emptyAny = true;
				else call(cap.resolve, undef(), [array(values)]);
			}
		} catch (e:Dynamic) {
			if (!iteratorDone) close(it, true);
			call(cap.reject, undef(), [e]);
			return cap.promise;
		}
		if (emptyAny) call(cap.reject, undef(), [aggregate(values)]);
		return cap.promise;
	}

	static function aggregate(errors:Array<Dynamic>):Dynamic {
		var c = Builtins.global("AggregateError");
		return construct(c, [array(errors), "All promises were rejected"], c);
	}
	// Async generators: requests (next/throw/return) queue up; each runs the
	// body through its awaits until a yield or the end settles its promise.
	public static var AsyncGeneratorProto:JsObject;
	static var FromSyncProto:JsObject;
	static function setupAsyncGenerators():Void {
		var asyncIteratorProto = new JsObject(Builtins.ObjectProto);
		asyncIteratorProto.setOwn(Symbols.asyncIterator, Builtins.nativeFunction("[Symbol.asyncIterator]", 0, (t, _, _) -> t), Attr.HIDDEN);
		AsyncGeneratorProto = new JsObject(asyncIteratorProto);
		FromSyncProto = new JsObject(asyncIteratorProto);
		for (name in ["next", "return", "throw"]) FromSyncProto.setOwn(name, Builtins.nativeFunction(name, 1, (t, a, _) -> fromSync(t, name, a)), Attr.HIDDEN);
		AsyncGeneratorProto.setOwn(Symbols.toStringTag, "AsyncGenerator", Attr.HIDDEN | Attr.READONLY);
		for (name in ["next", "throw", "return"]) {
			var mode = name == "next" ? 0 : name == "throw" ? 1 : 2;
			AsyncGeneratorProto.setOwn(name, Builtins.nativeFunction(name, 1, (t, a, _) -> {
				var p = create(PromiseProto);
				if (!Std.isOfType(t, JsAsyncGenerator)) {
					reject(p, Builtins.makeError("TypeError", name + " method called on incompatible receiver " + describe(t)));
					return p;
				}
				var g:JsAsyncGenerator = t;
				g.requests.push({mode: mode, value: arg(a, 0), promise: p});
				if (!g.busy) serve(g);
				return p;
			}), Attr.HIDDEN);
		}
	}

	public static function asyncGenerator(step:Dynamic):Dynamic return new JsAsyncGenerator(AsyncGeneratorProto, step);

	static function serve(g:JsAsyncGenerator):Void {
		if (g.requests.length == 0) {
			g.busy = false;
			return;
		}
		g.busy = true;
		var request = g.requests[0];
		function finish(settle:JsPromise->Void) {
			g.requests.shift();
			settle(request.promise);
			serve(g);
		}
		function run(sent:Dynamic, mode:Int):Void {
			var r:Dynamic;
			try r = Async.resume(g, sent, mode) catch (e:Dynamic) {
				finish(p -> reject(p, e));
				return;
			}
			var v = get(r, "value");
			if (!Seed.truth(get(r, "done")) && g.awaiting) {
				var value:JsPromise;
				try value = resolved(v) catch (e:Dynamic) {
					run(e, 1);
					return;
				}
				then(value, host(x -> run(x, 0)), host(e -> run(e, 1)), null);
				return;
			}
			finish(p -> resolve(p, r));
		}
		// (return() on a generator that is over, or never started, awaits its value)
		if ((g.finished || !g.started) && request.mode == 2) {
			g.finished = true;
			var value:JsPromise;
			try value = resolved(request.value) catch (e:Dynamic) {
				finish(p -> reject(p, e));
				return;
			}
			then(value, host(x -> finish(p -> resolve(p, iterResult(x, true)))), host(e -> finish(p -> reject(p, e))), null);
			return;
		}
		run(request.value, request.mode);
	}

	// for await and an async generator's yield*: an async iterator, or a sync one whose values are awaited.
	public static function asyncIterator(o:Dynamic):Dynamic {
		var method = o == null || o == undef() ? undef() : methodOf(o, Symbols.asyncIterator);
		if (method == undef()) return new JsFromSync(FromSyncProto, Steps.of(o));
		var it = call(method, o, []);
		return isObject(it) ? it : error("TypeError", "Result of the Symbol.asyncIterator method is not an object");
	}

	// %AsyncFromSyncIteratorPrototype%'s methods
	static function fromSync(t:JsFromSync, name:String, a:Array<Dynamic>):JsPromise {
		var p = create(PromiseProto), steps = t.steps, it = steps.target;
		try {
			var r:Dynamic;
			if (name == "next") r = a.length == 0 ? steps.result() : steps.result(a[0]);
			else {
				var method = methodOf(it, name);
				if (method == undef()) {
					if (name == "return") {
						resolve(p, iterResult(arg(a, 0), true));
						return p;
					}
					close(it, false);
					return error("TypeError", "The iterator does not provide a 'throw' method");
				}
				r = call(method, it, a);
			}
			if (!isObject(r)) error("TypeError", "Iterator result " + describe(r) + " is not an object");
			var done = Seed.truth(getNamed(r, "done")), value = getNamed(r, "value");
			// (a value that rejects ends the iteration: the sync iterator is told)
			var closes = !done && name != "return", awaited:JsPromise;
			try awaited = resolved(value) catch (e:Dynamic) {
				if (closes) close(it, true);
				throw e;
			}
			then(awaited, host(v -> resolve(p, iterResult(v, done))), host(e -> {
				if (closes) close(it, true);
				reject(p, e);
			}), null);
		} catch (e:Dynamic) reject(p, e);
		return p;
	}

	// An async function call: runs its body to the first await synchronously.
	// Its promise cancelled (helder's graph superseding the run that asked:
	// Awaitable's cancel) resumes it at its pending await with an
	// AbortError, so that its finally blocks run, the answer it awaited
	// dropped and the async call it awaited cancelled with it; its
	// rejection then is nobody's to handle.
	public static function async(step:Dynamic):Dynamic {
		var p = create(PromiseProto);
		var g:JsGenerator = cast Async.generator(step);
		g.promise = p;
		// (the resumption current: an answer for an earlier one is dropped)
		var turn = 0;
		var awaited:Null<JsPromise> = null;
		var cancelled = false;
		function run(sent:Dynamic, mode:Int):Void {
			var r:Dynamic;
			awaited = null;
			// (the first async function of the stack: where its awaiters' frames go on)
			var outer = Async.running;
			if (outer == null) Async.running = g;
			try r = Async.resume(g, sent, mode) catch (e:Dynamic) {
				Async.running = outer;
				reject(p, e);
				return;
			}
			Async.running = outer;
			var v = get(r, "value");
			if (Seed.truth(get(r, "done"))) {
				resolve(p, v);
				return;
			}
			var q:JsPromise;
			try q = resolved(v) catch (e:Dynamic) {
				run(e, 1);
				return;
			}
			var t = ++turn;
			awaited = q;
			q.awaiter = g;
			then(q, host(x -> if (t == turn) run(x, 0)), host(e -> if (t == turn) run(e, 1)), null);
		}
		p.canceller = () -> {
			if (cancelled || g.finished) return;
			cancelled = true;
			p.handled = true;
			turn++;
			var q = awaited;
			if (q != null) q.cancel();
			enqueue(() -> if (!g.finished) run(abortError(), 1));
		};
		run(undef(), 0);
		return p;
	}

	// a promise of an Awaitable's answer (how the program sees helder's async work)
	public static function ofAwaitable(a:helder.core.graph.Awaitable<Dynamic>):Dynamic {
		Builtins.installPromise();
		var p = create(PromiseProto);
		a.onAnswer(v -> resolve(p, Interop.toJs(v)), e -> reject(p, e));
		p.canceller = () -> a.cancel();
		return p;
	}

	// (what a cancelled async function's pending await throws, as node's AbortController's)
	public static function abortError():Dynamic {
		var e = Builtins.makeError("Error", "This operation was aborted");
		Lib.put(e, "name", "AbortError");
		return e;
	}

	public static function drain():Void {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && helder.eval)
		if (helder.js.Bridge.booted) helder.js.PromiseRt.drainMicrotasks();
		#end
		if (draining) return;
		draining = true;
		var i = 0;
		while (i < jobs.length) {
			var job = jobs[i++];
			try job() catch (e:haxe.Exception) {
				// (what is left stays queued; drain again from there)
				jobs = jobs.slice(i);
				draining = false;
				throw helder.core.async.Errors.kept(e);
			}
			if (i > 4096) {
				jobs = jobs.slice(i);
				i = 0;
			}
		}
		jobs = [];
		draining = false;
		if (unhandled.length > 0 && report != null) {
			var all = unhandled;
			unhandled = [];
			for (p in all) {
				Inspect.report(p.value, true);
				report(p.value);
			}
		}
		if (unhandled.length > 0) {
			var e = unhandled[0].value;
			Inspect.report(e, true);
			var text = Std.isOfType(e, JsError) ? Builtins.uncaughtText(e) : "[UnhandledPromiseRejection: This error originated either by throwing inside of an async function without a catch block, or by rejecting a promise which was not handled with .catch(). The promise rejected with the reason \"" + Inspect.inspect(e) + "\".] {\n  code: 'ERR_UNHANDLED_REJECTION'\n}";
			Sys.stderr().writeString("Uncaught " + text + "\n");
			Sys.exit(1);
		}
	}

	public static function runEventLoop():Void {
		drain();
		if (eventHost != null) {
			eventHost.run();
			drain();
			return;
		}
		// (the first turn starts at least a millisecond after startup, as node's does)
		var first = true;
		while (timers.length > 0 || immediates.length > 0) {
			if (!devTurn()) return;
			// (timers phase: those due, in order)
			var t = now() + (first ? 1 : 0);
			first = false;
			var due = [for (x in timers) if (x.due <= t) x];
			due.sort((a, b) -> a.due < b.due ? -1 : a.due > b.due ? 1 : a.seq - b.seq);
			for (x in due) {
				if (timers.indexOf(x) < 0) continue;
				timers.remove(x);
				if (!x.live()) continue;
				if (x.interval >= 0) {
					x.due = Math.max(now(), x.due) + x.interval;
					x.seq = ++timerSeq;
					timers.push(x);
				}
				inStore(x);
				drain();
			}
			// (check phase: immediates queued before it started)
			var batch = immediates;
			immediates = [];
			for (x in batch) {
				inStore(x);
				drain();
			}
			if (immediates.length == 0 && timers.length > 0 && due.length == 0) {
				var next = timers[0].due;
				for (x in timers) if (x.due < next) next = x.due;
				var wait = next - now();
				// (under helder dev the dev server is heard while waiting)
				#if hxmc.dev
				while (wait > 50 && devTurn()) {
					Sys.sleep(0.05);
					wait = next - now();
				}
				#end
				if (wait > 0) Sys.sleep(wait / 1000);
			}
		}
	}

	// A turn's word with helder dev (helder.core.dev.Hot, as helder.app.os.App's loop
	// has it): false once a reload asked this build to end.
	public static inline function devTurn():Bool {
		#if (hxmc.dev && target.name == "hxmc") return helder.core.dev.Hot.poll(); #else return true; #end
	}
}
