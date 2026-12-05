package helder.js;

import helder.js.Values;
import helder.js.Buffers;

// Values crossing between a TypeScript program and helder's Haxe API, where
// the compiled program calls it (helder.tools.tsc.lower.Haxe: the
// manifest's types say what each Haxe function takes and gives): a
// JavaScript value into what Haxe takes untyped (toHaxe: arrays, functions
// and plain objects made Haxe's), or checked into a type (int, string,
// instance, reader...); a Haxe value back (toJs). Haxe objects (a View, a
// node) pass as they are, opaque to the program; helder.core.graph's
// readers (a signal, a memo, a Read, an asset) as functions, the same value
// again when they come back. A call of a signal the program writes is
// chosen by its static type (signalRead, signalWrite, signalUpdate), never
// by testing the value: the function itself, called dynamically, reads with
// no argument and writes with one, a function written being a divergence.
class Interop {
	// (never true: the manifest's keep names its functions under it; dynamic,
	// so that no optimizer of Haxe's or hxmc's folds it)
	public static dynamic function keeping():Bool return false;

	// a Haxe value as JavaScript's: numbers Float, arrays, functions and
	// structures made JavaScript's, the rest as it is
	// (a host's objects as a script sees them, and back: the DOM's, helder.js.dom)
	public static var host:Null<Dynamic->Dynamic> = null;
	public static var unhost:Null<Dynamic->Dynamic> = null;

	// (untyped values as promises and typed arrays see them, once the program has them:
	// Builtins.installPromise's, installTypedArrays', a typed crossing's; before, they pass as they are)
	static var promise:Null<Dynamic->Dynamic> = null;
	static var typed:Null<Dynamic->Dynamic> = null;

	@:noCompletion public static function usePromises()
		promise = (v:Dynamic) -> Std.isOfType(v, helder.core.async.Task) ? taskPromise(v) : (Promises.ofAwaitable(v) : Dynamic);

	@:noCompletion public static function useTyped()
		typed ??= (v:Dynamic) -> Std.isOfType(v, haxe.io.Bytes) ? TypedArrays.ofBytes(v) : (TypedArrays.bytesOf(v) : Dynamic);

	public static function toJs(v:Dynamic):Dynamic {
		if (v == null) return null;
		if (Std.isOfType(v, JsObject) || Std.isOfType(v, String) || Std.isOfType(v, Bool)) return v;
		// (what a signal holds: the program's own objects and arrays, as written)
		if (shaped(v)) {
			var o = origins.get(v);
			if (o != null) return o;
		}
		if (Std.isOfType(v, helder.core.graph.Read.Reader)) return callable(v);
		if (Std.isOfType(v, Int)) {
			var i:Int = v;
			return (i : Float);
		}
		if (Std.isOfType(v, Float)) return v;
		if (Std.isOfType(v, Array)) return Lib.array([for (x in (v : Array<Dynamic>)) toJs(x)]);
		// (helder's async work, a task, an asset's load: a promise of its answer)
		if (promise != null && Std.isOfType(v, helder.core.async.Task)) return promise(v);
		// (an exception: what the program threw, or Haxe's as an Error)
		if (Std.isOfType(v, haxe.ValueException)) return toJs((v : haxe.ValueException).value);
		if (Std.isOfType(v, haxe.Exception)) return Builtins.makeError("Error", (v : haxe.Exception).message);
		if (promise != null && Std.isOfType(v, helder.core.graph.Awaitable)) return promise(v);
		// (helder's bytes: a Uint8Array sharing them)
		if (typed != null && Std.isOfType(v, haxe.io.Bytes)) return typed(v);
		// (helder.engine.dom's objects: their script objects, once the DOM is installed)
		if (host != null) {
			var w = host(v);
			if (w != null) return w;
		}
		if (Reflect.isFunction(v))
			return Builtins.nativeFunction("", 0, (_, args, _) -> toJs(Reflect.callMethod(null, v, [for (a in args) toHaxe(a)])));
		if (Type.typeof(v) == TObject) {
			var o = new JsObject(Builtins.ObjectProto);
			for (k in Reflect.fields(v)) o.setOwn(k, toJs(Reflect.field(v, k)));
			return o;
		}
		return v;
	}

	// a task of helder.core.async's as a promise: its result, its error as an
	// Error (a cancellation an AbortError); the promise cancelled, the task
	static function taskPromise(t:helder.core.async.Task<Dynamic>):Dynamic {
		var later = new helder.core.graph.Awaitable.Later<Dynamic>();
		t.onCompletion((r, e) -> if (e == null) later.resolve(r) else if (Std.isOfType(e, haxe.exceptions.CancellationException)) later.reject(Promises.abortError())
			else later.reject(Builtins.makeError("Error", e.message)));
		var p:Promises.JsPromise = Promises.ofAwaitable(later);
		p.canceller = () -> t.cancel();
		return p;
	}

	// a JavaScript value as Haxe code takes one untyped: arrays Haxe's,
	// functions closures (any arity), plain objects structures, undefined null
	public static function toHaxe(v:Dynamic):Dynamic {
		if (v == null || v == Seed.undefinedValue) return null;
		if (Std.isOfType(v, JsFunction) && (v : JsFunction).haxe != null) return (v : JsFunction).haxe;
		if (Std.isOfType(v, JsArray)) return [for (x in (v : JsArray).elements()) x == Lib.hole ? null : toHaxe(x)];
		// (a typed array, a DataView, an ArrayBuffer: its bytes, shared when it views all its buffer's)
		if (typed != null && (Std.isOfType(v, TypedArrays.JsTypedArray) || Std.isOfType(v, JsBuffer) || Std.isOfType(v, JsDataView))) return typed(v);
		if (Std.isOfType(v, JsFunction)) {
			var f = v;
			return Reflect.makeVarArgs(args -> toHaxe(call(f, [for (a in args) toJs(a)])));
		}
		if (unhost != null) {
			var x = unhost(v);
			if (x != null) return x;
		}
		if (Std.isOfType(v, JsObject) && (v : JsObject).proto == Builtins.ObjectProto && !Std.isOfType(v, JsFunction)) {
			var o:Dynamic = {};
			var names = (v : JsObject).ownNames();
			if (names != null) for (k in names) Reflect.setField(o, k, toHaxe(Lib.get(v, k)));
			return o;
		}
		return v;
	}

	public static function date(v:Dynamic, where:String):Date {
		if (!Std.isOfType(v, Dates.JsDate)) Seed.diverge("a Date", v, where);
		return Date.fromTime((v : Dates.JsDate).time);
	}

	// a typed array's, a DataView's or an ArrayBuffer's bytes, as Haxe's
	// Bytes takes them (shared when the view is all its buffer: TypedArrays.bytesOf)
	public static function bytes(v:Dynamic, where:String):haxe.io.Bytes {
		useTyped();
		if (v == null || v == Seed.undefinedValue) return null;
		var b = TypedArrays.bytesOf(v);
		if (b == null) Seed.diverge("a typed array, a DataView or an ArrayBuffer", v, where);
		return b;
	}

	// Haxe's Bytes as a typed array of kind sharing them
	public static function bytesToJs(v:Dynamic, kind:String):Dynamic {
		useTyped();
		if (v == null) return null;
		return TypedArrays.ofBytes(v, kind == "Uint8ClampedArray" ? TypedArrays.UINT8C : kind == "Int8Array" ? TypedArrays.INT8 : TypedArrays.UINT8);
	}

	// f called with args (JavaScript's values), this undefined
	public static function call(f:Dynamic, args:Array<Dynamic>):Dynamic return Lib.call(f, Seed.undefinedValue, args);

	// (the functions the program sees for nodes)
	static final callables = new haxe.ds.ObjectMap<Dynamic, JsFunction>();

	// a reader as JavaScript's function: read with no argument; a signal
	// written with one (a dynamic call: a static one is signalWrite or
	// signalUpdate, by the argument's type), a function a divergence
	static function callable(r:helder.core.graph.Read.Reader<Dynamic>):JsFunction {
		var f = callables.get(r);
		if (f != null) return f;
		f = Builtins.nativeFunction("", 0, (_, args, _) -> {
			if (args.length == 0) return held(r, r.read());
			if (!Std.isOfType(r, helder.core.graph.Node)) throw "helder.view: a memo or a Read is read only";
			var n:helder.core.graph.Node<Dynamic> = cast r, a:Dynamic = args[0];
			if (Std.isOfType(a, JsFunction) && (a : JsFunction).haxe == null) Seed.diverge("a value (a signal holds no function: update it where its type says so)", a, "a signal written");
			written(n, a);
			return Seed.undefinedValue;
		});
		f.setOwn("peek", Builtins.nativeFunction("peek", 0, (_, _, _) -> held(r, r.peek())));
		f.haxe = r;
		if (Std.isOfType(r, helder.core.graph.Node)) callables.set(r, f);
		return f;
	}

	// (a signal's or a memo's node, when f is one's function)
	static function nodeOf(f:Dynamic):Null<helder.core.graph.Read.Reader<Dynamic>>
		return Std.isOfType(f, JsFunction) && Std.isOfType((f : JsFunction).haxe, helder.core.graph.Read.Reader) ? (f : JsFunction).haxe : null;

	// f() where f's type is a Signal or a Memo: its node read (else f called)
	public static function signalRead(f:Dynamic):Dynamic {
		var r = nodeOf(f);
		return r != null ? held(r, r.read()) : call(f, []);
	}

	// A value the program writes to a signal is made Haxe's (its arrays and
	// plain objects: Haxe code reads them), and read back as the program
	// wrote it: the same objects, nested ones too (signal(o)() === o). Kept
	// per signal, its last two values (a write lands a moment later: a read
	// in between gets the one before), so what is kept is what signals hold.
	static final origins = new haxe.ds.ObjectMap<Dynamic, Dynamic>();
	static final kept = new haxe.ds.ObjectMap<Dynamic, Array<Array<Dynamic>>>();

	// signal(v) from the program (Graph.signalValue's): read back as v
	public static function signal(v:Dynamic):Dynamic {
		var h = toHaxe(v);
		var n = helder.core.graph.Node.signal(h, null);
		remember(n, h, v);
		return toJs(n);
	}

	// (a value written: converted, and its origins kept)
	static function written(n:helder.core.graph.Node<Dynamic>, v:Dynamic) {
		var h = toHaxe(v);
		n.write(h);
		remember(n, h, v);
	}

	// (a value read: as it was written, else made JavaScript's once and kept so)
	static function held(r:helder.core.graph.Read.Reader<Dynamic>, h:Dynamic):Dynamic {
		if (!shaped(h)) return toJs(h);
		var o = origins.get(h);
		if (o != null) return o;
		var js = toJs(h);
		remember(r, h, js);
		return js;
	}

	static function remember(r:Dynamic, h:Dynamic, js:Dynamic) {
		if (!shaped(h)) return;
		var found = kept.get(r);
		var generations:Array<Array<Dynamic>> = found == null ? [] : found;
		if (found == null) kept.set(r, generations);
		var keys = [];
		link(h, js, keys);
		generations.push(keys);
		while (generations.length > 2) {
			var gone = generations.shift() ?? [];
			for (k in gone) if (!Lambda.exists(generations, g -> g.contains(k))) origins.remove(k);
		}
	}

	static function link(h:Dynamic, js:Dynamic, keys:Array<Dynamic>) {
		if (!shaped(h) || h == js) return;
		origins.set(h, js);
		keys.push(h);
		if (Std.isOfType(h, Array) && Std.isOfType(js, JsArray)) {
			var items:Array<Dynamic> = h, i = 0;
			for (x in (js : JsArray).elements()) if (i < items.length) link(items[i++], x, keys);
		} else if (Std.isOfType(js, JsObject))
			for (k in Reflect.fields(h)) link(Reflect.field(h, k), Lib.get(js, k), keys);
	}

	// (a Haxe array or structure: what conversion makes anew)
	static inline function shaped(h:Dynamic):Bool
		return h != null && (Std.isOfType(h, Array) || Type.typeof(h) == TObject);

	// f(v) where f's type is a Signal and v's no function: written, a function a divergence
	public static function signalWrite(f:Dynamic, v:Dynamic, where:String):Dynamic {
		var r = nodeOf(f);
		if (r == null) return call(f, [v]);
		if (!Std.isOfType(r, helder.core.graph.Node)) throw "helder.view: a memo or a Read is read only";
		if (Std.isOfType(v, JsFunction) && (v : JsFunction).haxe == null) Seed.diverge("a value (a signal holds no function)", v, where);
		written(cast r, v);
		return Seed.undefinedValue;
	}

	// f(update) where f's type is a Signal and update's a function: updated from the latest value
	public static function signalUpdate(f:Dynamic, update:Dynamic):Dynamic {
		var r = nodeOf(f);
		if (r == null) return call(f, [update]);
		if (!Std.isOfType(r, helder.core.graph.Node)) throw "helder.view: a memo or a Read is read only";
		var n:helder.core.graph.Node<Dynamic> = cast r;
		n.update(x -> {
			var js = call(update, [held(n, x)]);
			var h = toHaxe(js);
			remember(n, h, js);
			return h;
		});
		return Seed.undefinedValue;
	}

	// a Read from the program's value: a reader of helder's as it is, a function read by calling it, else a constant
	public static function reader(v:Dynamic):Dynamic {
		if (v == Seed.undefinedValue || v == null) return new helder.core.graph.Read.Const<Dynamic>(null);
		if (Std.isOfType(v, JsFunction)) {
			var f:JsFunction = v;
			if (f.haxe != null) return f.haxe;
			return new helder.core.graph.Read.Thunk<Dynamic>(() -> toHaxe(call(f, [])));
		}
		return new helder.core.graph.Read.Const<Dynamic>(toHaxe(v));
	}

	// a colour: its number, or a CSS string parsed (helder.core.Color)
	public static function color(v:Dynamic, where:String):Int {
		if (!Std.isOfType(v, String)) return int(v, where);
		var c = helder.core.Color.tryParse(v);
		if (c == null) Seed.diverge("a colour", v, where);
		return c;
	}

	// the modifier keys: their names (helder.core.input.Mods), or a number of their bits
	public static function mods(v:Dynamic, where:String):Int {
		if (Std.isOfType(v, Float)) return int(v, where);
		if (!Std.isOfType(v, JsArray)) Seed.diverge("an array of key names", v, where);
		return helder.core.input.Mods.ofNames([for (x in (v : JsArray).elements()) string(x, where)]);
	}

	public static function modsToJs(m:Int):Dynamic
		return toJs((m : helder.core.input.Mods).names());

	// a Read of colours (reader's), each value as color takes it
	public static function colorReader(v:Dynamic, where:String):helder.core.graph.Read<helder.core.Color> {
		if (!Std.isOfType(v, JsFunction)) return new helder.core.graph.Read.Const<helder.core.Color>(color(toHaxe(v), where));
		var r:helder.core.graph.Read<Dynamic> = reader(v);
		return new helder.core.graph.Read.Thunk<helder.core.Color>(() -> color(r(), where));
	}

	// a Read of values generic code only passes on: a function as reader's,
	// a constant's arrays Haxe's with their items the program's own
	public static function readerOf(v:Dynamic):Dynamic {
		if (Std.isOfType(v, JsFunction)) return reader(v);
		return new helder.core.graph.Read.Const<Dynamic>(shallow(v));
	}

	static function shallow(v:Dynamic):Dynamic {
		if (v == null || v == Seed.undefinedValue) return null;
		if (Std.isOfType(v, JsArray)) return [for (x in (v : JsArray).elements()) x == Lib.hole || x == Seed.undefinedValue ? null : x];
		return v;
	}

	// a program's component's Read prop: a function as it is (a signal's, a
	// bound hole's), another value one giving it (a constant's cell, as Haxe's @:from makes it)
	public static function readFunction(v:Dynamic):Dynamic {
		if (Std.isOfType(v, JsFunction)) return v;
		var value = v;
		return Builtins.nativeFunction("", 0, (_, _, _) -> value);
	}

	public static function isNullish(v:Dynamic):Bool return v == null || v == Seed.undefinedValue;

	public static function int(v:Dynamic, where:String):Int {
		if (!Std.isOfType(v, Float)) Seed.diverge("a number", v, where);
		var f:Float = v;
		return Std.int(f);
	}

	public static function float(v:Dynamic, where:String):Float {
		if (!Std.isOfType(v, Float)) Seed.diverge("a number", v, where);
		return v;
	}

	public static function bool(v:Dynamic, where:String):Bool {
		if (!Std.isOfType(v, Bool)) Seed.diverge("a boolean", v, where);
		return v;
	}

	public static function string(v:Dynamic, where:String):String {
		if (v == null || v == Seed.undefinedValue) return null;
		if (!Std.isOfType(v, String)) Seed.diverge("a string", v, where);
		return v;
	}

	// a value the program got from Haxe, as Haxe has it (a node's function its node; undefined null)
	public static function unwrap(v:Dynamic):Dynamic {
		if (v == Seed.undefinedValue) return null;
		if (Std.isOfType(v, JsFunction) && (v : JsFunction).haxe != null) return (v : JsFunction).haxe;
		// (a script object of helder's: a node's, a web interface's (WebBind), its Haxe object)
		if (unhost != null) {
			final x = unhost(v);
			if (x != null) return x;
		}
		return v;
	}

	// a JavaScript array's elements (undefined where it has holes)
	public static function items(v:Dynamic, where:String):Array<Dynamic> {
		if (!Std.isOfType(v, JsArray)) Seed.diverge("an array", v, where);
		return [for (x in (v : JsArray).elements()) x == Lib.hole ? Seed.undefinedValue : x];
	}

	// a property of an object (undefined on null and undefined)
	public static function field(o:Dynamic, name:String):Dynamic return isNullish(o) ? Seed.undefinedValue : Lib.get(o, name);

	// (markup: a function of Haxe's called with one value, a ref; fast refresh's scope of a keyed component)
	public static function apply1(f:Dynamic, v:Dynamic):Void
		if (f != null) Reflect.callMethod(null, f, [v]);

	public static function keyScope(name:String, key:Dynamic):String return name + "[" + Std.string(key) + "]";

	// (what a renderer cannot do: an agnostic literal's code for it, a component it has no version of)
	public static function fail(message:String):Dynamic throw message;

	// (markup whose code no part of the program has: its key)
	public static function noMarkup(key:Int):Dynamic throw "helder.view: no code for this markup (" + key + ")";

	// (helder dev) the signal f, its value the last build's signal's of this
	// key (Hot's, in its scope) when its initial value's source is the same;
	// saved on each snapshot when it is data (helder.core.graph.Refresh's, for a
	// program's values: undefined, numbers, strings, booleans, null, arrays
	// and plain objects of them)
	public static function hotSignal(f:Dynamic, key:String, type:String, init:String):Dynamic {
		#if hxmc.dev
		var s:helder.core.graph.Signal<Dynamic> = cast unwrap(f);
		var last:Null<{v:Dynamic, i:String}> = helder.core.dev.Hot.load(key, type);
		if (last != null && last.i != init) {
			Sys.stderr().writeString("helder.app.dev: " + helder.core.dev.Hot.path() + (helder.core.dev.Hot.path() == "" ? "" : "/") + key + " reset: its initial value changed\n");
			last = null;
		}
		if (last != null) @:privateAccess s.node().value = toHaxe(fromTree(last.v));
		helder.core.graph.Graph.onCleanup(helder.core.dev.Hot.onSnapshot(() -> {
			var tree:Dynamic = try toTree(toJs(s.peek())) catch (e:Dynamic) {
				Sys.stderr().writeString("helder.app.dev: " + key + " not kept: " + Std.string(e) + "\n");
				return;
			}
			helder.core.dev.Hot.save(key, {v: tree, i: init}, type);
		}));
		// (its other stores' nodes kept too, under its key in the store's scope)
		@:privateAccess s.node().copied = (n, store) -> helder.core.dev.Hot.at(store.name, () -> {
			var last:Null<{v:Dynamic, i:String}> = helder.core.dev.Hot.load(key, type);
			if (last != null && last.i == init) n.value = toHaxe(fromTree(last.v));
			helder.core.dev.Hot.onSnapshot(() -> {
				var tree:Dynamic = try toTree(toJs(n.peek())) catch (_:Dynamic) return;
				helder.core.dev.Hot.save(key, {v: tree, i: init}, type);
			});
		});
		#end
		return f;
	}

	// (keep(key, init), a definition: helder.tools.tsc.lower's Definitions)
	// the value the last build kept under key (in Hot's scope) when its
	// initial value's source is the same, else init()'s; saved on each
	// snapshot when it is data (as hotSignal's). Without -D hxmc.dev, init()'s.
	public static function hotKeep(init:Dynamic, key:String, type:String, source:String):Dynamic {
		#if hxmc.dev
		var last:Null<{v:Dynamic, i:String}> = helder.core.dev.Hot.load(key, type);
		if (last != null && last.i != source) {
			Sys.stderr().writeString("helder.app.dev: " + helder.core.dev.Hot.path() + (helder.core.dev.Hot.path() == "" ? "" : "/") + key + " reset: its initial value changed\n");
			last = null;
		}
		var value:Dynamic = last != null ? fromTree(last.v) : Lib.call(init, Seed.undefinedValue, []);
		helder.core.dev.Hot.onSnapshot(() -> {
			var tree:Dynamic = try toTree(value) catch (e:Dynamic) {
				Sys.stderr().writeString("helder.app.dev: " + key + " not kept: " + Std.string(e) + "\n");
				return;
			}
			helder.core.dev.Hot.save(key, {v: tree, i: source}, type);
		});
		return value;
		#else
		return Lib.call(init, Seed.undefinedValue, []);
		#end
	}

	#if hxmc.dev
	// (a program's value as Haxe's serializer takes it, and back)
	static function toTree(v:Dynamic):Dynamic {
		if (v == Seed.undefinedValue) return {u: true};
		if (v == null || Std.isOfType(v, Float) || Std.isOfType(v, String) || Std.isOfType(v, Bool)) return v;
		if (Std.isOfType(v, JsArray)) return {a: [for (x in (v : JsArray).elements()) x == Lib.hole ? {u: true} : toTree(x)]};
		if (Std.isOfType(v, JsObject) && (v : JsObject).proto == Builtins.ObjectProto && !Std.isOfType(v, JsFunction)) {
			var o:JsObject = v, kv:Array<Dynamic> = [];
			for (k in Lib.keys(o)) {
				kv.push(k);
				kv.push(toTree(Lib.get(o, k)));
			}
			return {o: kv};
		}
		throw "not data (" + Seed.typeOf(v) + ")";
	}

	static function fromTree(t:Dynamic):Dynamic {
		if (t == null || Std.isOfType(t, Float) || Std.isOfType(t, String) || Std.isOfType(t, Bool)) return t;
		if (Reflect.hasField(t, "u")) return Seed.undefinedValue;
		if (Reflect.hasField(t, "a")) return Lib.array([for (x in (t.a : Array<Dynamic>)) fromTree(x)]);
		var kv:Array<Dynamic> = t.o;
		var o = new JsObject(Builtins.ObjectProto);
		var i = 0;
		while (i < kv.length) {
			o.setOwn(kv[i], fromTree(kv[i + 1]));
			i += 2;
		}
		return o;
	}
	#end

	// (a program of helder's API with promises or timers: its event loop
	// on helder.core.async's, which helder.app.os's App turns between its frames, and
	// which commits helder.view's writes at the end of each of its turns)
	public static function hostLoop():Void
		if (Promises.eventHost == null) Promises.eventHost = new LoopHost();

	#if hxmc.dev
	// a TSX literal's slot (live literals, dev builds: helder.view.Literals; Tsx's MLive)
	public static function liveString(id:String, value:String, anchor:String):String return helder.view.Literals.string(id, value, anchor);

	public static function liveFloat(id:String, value:Float, anchor:String):Float return helder.view.Literals.float(id, value, anchor);

	public static function liveBool(id:String, value:Bool, anchor:String):Bool return helder.view.Literals.bool(id, value, anchor);
	#end
}

// The JavaScript event loop's work on helder.core.async's loop (Promises.EventHost).
private class LoopHost implements Promises.EventHost {
	final loop = helder.core.async.Loop.current();
	final turn:Checkpoint;

	public function new()
		turn = new Checkpoint();

	public function checkpoint()
		if (!turn.queued) {
			turn.queued = true;
			loop.dispatch(turn);
		}

	public function timer(ms:Float, f:Void->Void):Void->Void {
		// (the loop's clock: a headless run's is its frames')
		var t = loop.at(#if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end + ms / 1000, new TimerCall(loop.context(), f));
		return () -> t.close();
	}

	// (under helder dev, the dev server heard each turn: its reload ends it;
	// in the browser it returns, the page turning the loop)
	public function run() {
		#if (hxmc.target == "wasm32-wasi")
		loop.run();
		#else
		while (Promises.devTurn() && loop.turn(#if hxmc.dev 0.05 #else -1 #end)) {}
		#end
	}
}

private class Checkpoint implements haxe.coro.dispatchers.IDispatchObject {
	public var queued = false;

	public function new() {}

	public function onDispatch() {
		queued = false;
		Promises.drain();
	}
}

private class TimerCall implements haxe.coro.IContinuation<Any> {
	public var context(get, never):haxe.coro.context.Context;

	final ctx:haxe.coro.context.Context;
	final f:Void->Void;

	public function new(ctx, f) {
		this.ctx = ctx;
		this.f = f;
	}

	inline function get_context()
		return ctx;

	public function resume(_:Any, _:haxe.Exception)
		f();
}
