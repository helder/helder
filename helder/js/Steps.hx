package helder.js;

import helder.js.Values;
import helder.js.Lib.*;
import helder.core.async.Errors;

// An iterator as the built-ins step it (the specification's Iterator
// Record): its next method read once. A built-in iterator whose next is the
// built-in one is stepped without calls.
class Steps {
	public final target:Dynamic;
	public var done = false;
	var next:Dynamic;

	public function new(target:Dynamic, next:Dynamic) {
		this.target = target;
		this.next = Std.isOfType(target, JsIterator) && builtin(next) ? null : next;
	}

	static function builtin(next:Dynamic):Bool {
		for (f in Builtins.stepping) if (same(f, next)) return true;
		return false;
	}

	// (GetIteratorDirect: an iterator as it is)
	public static function direct(target:Dynamic):Steps {
		if (!isObject(target)) error("TypeError", Seed.text(target) + " is not an object");
		return new Steps(target, getNamed(target, "next"));
	}

	// (GetIterator, or GetIteratorFromMethod where its Symbol.iterator method was read)
	public static function of(o:Dynamic, ?method:Dynamic):Steps {
		var it = method == null ? iterator(o) : call(method, o, []);
		if (!isObject(it)) error("TypeError", "Result of the Symbol.iterator method is not an object");
		return new Steps(it, getNamed(it, "next"));
	}

	// the result as next gave it, for who passes it on
	public function result(?sent:Dynamic):Dynamic return next == null ? Builtins.iteratorNext(target) : call(next, target, sent == null ? [] : [sent]);

	// the next value, or Lib.finished
	public function value():Dynamic {
		if (done) return finished;
		if (next == null) {
			var v = iterate(target);
			if (same(v, finished)) done = true;
			return v;
		}
		try {
			var r = call(next, target, []);
			if (!isObject(r)) error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
			done = Seed.truth(getNamed(r, "done"));
			return done ? finished : getNamed(r, "value");
		} catch (e:haxe.Exception) {
			done = true;
			throw Errors.kept(e);
		}
	}

	// the rest of them
	public function list():Array<Dynamic> {
		var out = [];
		while (true) {
			var v = value();
			if (same(v, finished)) return out;
			out.push(v);
		}
	}

	// (IteratorClose: left before its end)
	public function close():Void {
		if (done) return;
		done = true;
		Lib.close(target, false);
	}

	// (closed by a throw: that error stands, whatever return does)
	public function fail(e:Dynamic):Dynamic {
		if (!done) {
			done = true;
			Lib.close(target, true);
		}
		throw e;
	}

	// each value given to fn, the iterator closed where fn throws
	public function each(fn:Dynamic->Void):Void {
		while (true) {
			var v = value();
			if (same(v, finished)) return;
			try fn(v) catch (e:Dynamic) fail(e);
		}
	}
}
