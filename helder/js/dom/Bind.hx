package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.js.Lib.*;
import helder.js.Values;

// A platform object: a script's view of a helder.engine.dom object (a node, an
// event, a collection), its interface's prototype above it
class JsDom extends JsObject {
	public final target:Dynamic;
	// (its event handler attributes: onabort...)
	public var handlers:Null<Map<String, Dom.Handler>> = null;
	// (an SVG element's animated attributes: Svgs')
	public var animated:Null<Map<String, JsObject>> = null;

	public function new(proto:JsObject, target:Dynamic, indexed = false) {
		super(proto);
		this.target = target;
		if (indexed) form = Form.INDEXED;
	}
}

// WebIDL's bindings, the few pieces every interface uses: interface
// objects, attributes and operations on prototypes, argument conversions,
// and helder.engine.dom's DOMExceptions thrown as a script's.
@:access(helder.js.Builtins)
class Bind {
	public static final protos = new Map<String, JsObject>();
	// HTML's elements' prototypes by Tags' number, while the interfaces stay as they are
	public static final tagged:Array<Null<JsObject>> = [];
	// (how many interfaces were made)
	public static var made = 0;

	// an interface: its prototype under parent's, its constructor a global
	// (none: Illegal constructor), the parent's constructor its constructor's prototype
	public static function iface(name:String, parent:Null<String>, arity = 0, ?make:(Array<Dynamic>, Dynamic) -> Dynamic):JsObject {
		var p = new JsObject(parent == null ? Builtins.ObjectProto : protos.get(parent));
		var c = Builtins.constructor(name, arity, p, (_, a, nt) -> {
			if (make == null) return error("TypeError", "Illegal constructor");
			if (same(nt, undef())) return error("TypeError", "Failed to construct '" + name + "': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
			if (a.length < arity) return error("TypeError", "Failed to construct '" + name + "': " + arity + " argument" + (arity > 1 ? "s" : "") + " required, but only " + a.length + " present.");
			return guard(() -> make(a, nt));
		});
		if (parent != null) c.reproto(Builtins.globals.get(parent));
		p.setOwn(Symbols.toStringTag, name, Attr.HIDDEN | Attr.READONLY);
		protos.set(name, p);
		made++;
		tagged.resize(0);
		return p;
	}

	public static function proto(name:String):JsObject
		return protos.get(name);

	// (a constructor's instance: its prototype from new.target)
	public static function protoFor(nt:Dynamic, name:String):JsObject
		return protoFrom(nt, protos.get(name));

	static function finishCatch(e:Dynamic):Dynamic {
		if (hasReactions && reactions != null) reactions();
		if (Std.isOfType(e, DOMException)) return throw toError(e);
		if (Std.isOfType(e, haxe.Exception)) {
			var ex:haxe.Exception = cast e;
			for (g in guards)
				if (g(ex)) return undef();
			for (m in errorMappers) {
				final err = m(ex);
				if (err != null) return throw err;
			}
		}
		return throw e;
	}

	public static function attr(p:JsObject, name:String, get:Dynamic->Dynamic, ?set:(Dynamic, Dynamic) -> Void) {
		var g = Builtins.native("get " + name, 0, (t, _, _) -> {
			var r:Dynamic = null;
			try {
				r = get(t);
			} catch (e:Dynamic) {
				return finishCatch(e);
			}
			if (hasReactions && reactions != null) reactions();
			return r;
		});
		var s = set == null ? null : Builtins.native("set " + name, 1, (t, a, _) -> {
			try {
				set(t, arg(a, 0));
			} catch (e:Dynamic) {
				return finishCatch(e);
			}
			if (hasReactions && reactions != null) reactions();
			return undef();
		});
		p.setOwn(name, new Accessor(g, s), 0);
	}

	// Non-throwing read-only getter (no DOMException/haxe.Exception and no [CEReactions]): skips try/catch + reactions
	public static function readAttr(p:JsObject, name:String, get:Dynamic->Dynamic):JsFunction {
		var g = Builtins.native("get " + name, 0, (t, _, _) -> get(t));
		p.setOwn(name, new Accessor(g, null), 0);
		return g;
	}

	// Fast getter (no try/catch) paired with a guarded setter
	public static function fastAttr(p:JsObject, name:String, get:Dynamic->Dynamic, set:(Dynamic, Dynamic) -> Void):JsFunction {
		var g = Builtins.native("get " + name, 0, (t, _, _) -> get(t));
		var s = Builtins.native("set " + name, 1, (t, a, _) -> {
			try {
				set(t, arg(a, 0));
			} catch (e:Dynamic) {
				return finishCatch(e);
			}
			if (hasReactions && reactions != null) reactions();
			return undef();
		});
		p.setOwn(name, new Accessor(g, s), 0);
		return g;
	}

	// Non-DOMException, non-[CEReactions] operation: skips try/catch + reactions
	public static function plainOp(p:JsObject, name:String, required:Int, f:(Dynamic, Array<Dynamic>) -> Dynamic) {
		var iface:String = p.getOwn(Symbols.toStringTag);
		p.setOwn(name, Builtins.native(name, required, (t, a, _) -> {
			if (a.length < required) return error("TypeError", "Failed to execute '" + name + "' on '" + iface + "': " + required + " argument" + (required > 1 ? "s" : "") + " required, but only " + a.length + " present.");
			return f(t, a);
		}), 0);
	}

	// an operation: required, the arguments it needs
	public static function op(p:JsObject, name:String, required:Int, f:(Dynamic, Array<Dynamic>) -> Dynamic) {
		var iface:String = p.getOwn(Symbols.toStringTag);
		p.setOwn(name, Builtins.native(name, required, (t, a, _) -> {
			if (a.length < required) return error("TypeError", "Failed to execute '" + name + "' on '" + iface + "': " + required + " argument" + (required > 1 ? "s" : "") + " required, but only " + a.length + " present.");
			var r:Dynamic = null;
			try {
				r = f(t, a);
			} catch (e:Dynamic) {
				return finishCatch(e);
			}
			if (hasReactions && reactions != null) reactions();
			return r;
		}), 0);
	}

	// a Promise-returning WebIDL operation: every failure rejects the returned Promise
	public static function promiseOp(p:JsObject, name:String, required:Int, f:(Dynamic, Array<Dynamic>) -> Dynamic) {
		var iface:String = p.getOwn(Symbols.toStringTag);
		p.setOwn(name, Builtins.native(name, required, (t, a, _) -> {
			Builtins.installPromise();
			var promise = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
			if (a.length < required) {
				helder.js.Promises.reject(promise,
					Builtins.makeError("TypeError", "Failed to execute '" + name + "' on '" + iface + "': " + required + " argument"
						+ (required > 1 ? "s" : "") + " required, but only " + a.length + " present."));
				return promise;
			}
			try {
				helder.js.Promises.resolve(promise, f(t, a));
			} catch (e:Dynamic) {
				helder.js.Promises.reject(promise, toError(e));
			}
			return promise;
		}), 0);
	}

	public static function constant(p:JsObject, name:String, v:Int) {
		p.setOwn(name, (v : Float), Attr.READONLY | Attr.LOCKED);
		var c:JsObject = p.getOwn("constructor");
		c.setOwn(name, (v : Float), Attr.READONLY | Attr.LOCKED);
	}

	// helder.engine.dom's exceptions as a script's DOMException; non-DOM web
	// interfaces (such as Fetch, WebCrypto) register their own mappers in guards / errorMappers
	public static final guards:Array<haxe.Exception->Bool> = [];
	public static final errorMappers:Array<Dynamic->Null<Dynamic>> = [];

	// Convert a caught Haxe/DOM/JS exception into a JS error object.
	public static function toError(e:Dynamic):Dynamic {
		if (Std.isOfType(e, DOMException)) {
			var d:DOMException = cast e;
			if (d.name == "TypeError") return Builtins.makeError("TypeError", d.message);
			if (protos.exists("DOMException")) return wrap(d);
			var err = Builtins.makeError("Error", d.message);
			put(err, "name", d.name);
			put(err, "code", (d.code : Float));
			return err;
		}
		for (m in errorMappers) {
			final err = m(e);
			if (err != null) return err;
		}
		if (Std.isOfType(e, JsObject)) return e;
		if (Std.isOfType(e, haxe.ValueException)) return toError((e : haxe.ValueException).value);
		if (Std.isOfType(e, haxe.Exception)) return Builtins.makeError("Error", (e : haxe.Exception).message);
		return Builtins.makeError("Error", Std.string(e));
	}

	// Wrap Bytes as an ArrayBuffer (WebCrypto / WebIDL ArrayBuffer return values),
	// falling back to Interop.toJs for non-Bytes values (e.g. exportKey("jwk")).
	public static function toArrayBuffer(v:Dynamic):Dynamic {
		if (Std.isOfType(v, haxe.io.Bytes)) {
			Builtins.installBuffers();
			var b:haxe.io.Bytes = cast v;
			return new helder.js.Buffers.JsBuffer(helder.js.Buffers.BufferProto, b, b.length, false);
		}
		return helder.js.Interop.toJs(v);
	}

	// helder.engine.dom's and web interfaces' exceptions as a script's error
	public static function guard(f:() -> Dynamic):Dynamic {
		var r:Dynamic = null;
		try {
			r = f();
		} catch (e:DOMException) {
			if (hasReactions && reactions != null) reactions();
			return throw toError(e);
		} catch (e:haxe.Exception) {
			if (hasReactions && reactions != null) reactions();
			for (g in guards)
				if (g(e)) return undef();
			for (m in errorMappers) {
				final err = m(e);
				if (err != null) return throw err;
			}
			throw e;
		} catch (e:Dynamic) {
			if (hasReactions && reactions != null) reactions();
			throw e;
		}
		if (hasReactions && reactions != null) reactions();
		return r;
	}

	// (the custom element reactions an operation queued, run as it ends: [CEReactions]; null where none can be)
	public static var reactions:Null<Void->Void> = null;
	// true only while elementStack has pending reactions (O(1) skip for Bind.attr/op/guard)
	public static var hasReactions = false;

	// the object a script sees for a host value (made once, then the same)
	public static var wrap:Dynamic->Dynamic = x -> x;

	// (the web interfaces installed by group, WebBind.iface's: an object's script object, null where it is not theirs)
	public static final registered:Array<Dynamic->Null<Dynamic>> = [];
	@:allow(helder.js.dom.Dom) static var domActive = false;

	public static function register(object:Dynamic->Null<Dynamic>) {
		registered.push(object);
		if (!domActive) {
			wrap = registeredObject;
			if (Interop.host == null) Interop.host = wrapRegistered;
			if (Interop.unhost == null) Interop.unhost = o -> Std.isOfType(o, JsDom) ? (o : JsDom).target : null;
		}
	}

	public static function wrapRegistered(x:Dynamic):Null<Dynamic> {
		if (x == null) return null;
		for (r in registered) {
			final o = r(x);
			if (o != null) return o;
		}
		return null;
	}

	public static function registeredObject(x:Dynamic):Dynamic
		return wrapRegistered(x) ?? x;

	// `this` as the class an attribute or operation is on
	public static function self<T>(t:Dynamic, c:Class<T>):T {
		if (Std.isOfType(t, JsDom)) {
			var x = (t : JsDom).target;
			if (Std.isOfType(x, c)) return x;
		}
		if (Std.isOfType(t, Seed.Undefined) && (t : Seed.Undefined).like != null) return self((t : Seed.Undefined).like, c);
		return error("TypeError", "Illegal invocation");
	}

	// an argument of an interface type
	public static function of<T>(v:Dynamic, c:Class<T>, what:String, nullable = false):T {
		if (nullable && (v == null || same(v, undef()))) return null;
		if (Std.isOfType(v, JsDom)) {
			var x = (v : JsDom).target;
			if (Std.isOfType(x, c)) return x;
		}
		return error("TypeError", "parameter is not of type '" + what + "'.");
	}

	public static inline function str(v:Dynamic):String
		return Seed.text(v);

	public static function strOrNull(v:Dynamic):Null<String>
		return v == null || same(v, undef()) ? null : Seed.text(v);

	public static inline function bool(v:Dynamic):Bool
		return Seed.truth(v);

	public static inline function num(v:Dynamic):Float
		return Seed.numeric(v);

	public static inline function long(v:Dynamic):Int
		return toInt32(v);

	public static function ulong(v:Dynamic):Int
		return Std.int(toUint32(v));

	public static inline function int(v:Int):Float
		return v;

	public static function absent(v:Dynamic):Bool
		return same(v, undef());

	// a dictionary argument: null for none
	public static function dict(v:Dynamic):Dynamic {
		if (v == null || same(v, undef())) return null;
		if (!isObject(v)) return error("TypeError", "The provided value is not of type 'Dictionary'.");
		return v;
	}

	// a dictionary member, undefined where absent
	public static function member(d:Dynamic, name:String):Dynamic
		return d == null ? undef() : getNamed(d, name);

	public static function memberBool(d:Dynamic, name:String):Bool
		return d != null && Seed.truth(getNamed(d, name));

	public static function list(items:Array<Dynamic>):Dynamic
		return array([for (x in items) wrap(x)]);

	// (sequences given as script arrays or iterables)
	public static function sequence(v:Dynamic):Array<Dynamic> {
		if (!isObject(v)) return error("TypeError", "The provided value cannot be converted to a sequence.");
		var out = [];
		var it = iterator(v);
		while (true) {
			var x = iterate(it);
			if (same(x, finished)) break;
			out.push(x);
		}
		return out;
	}
}
