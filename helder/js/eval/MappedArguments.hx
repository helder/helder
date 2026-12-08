/*
 * A sloppy function's arguments object, its elements its parameters while
 * they stay data properties, after QuickJS's js_build_mapped_arguments and
 * JS_CLASS_MAPPED_ARGUMENTS (quickjs.c).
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
import helder.js.eval.Run.Ref;

// Its own properties are an ordinary object's (`inner`); an index whose
// parameter it still maps reads and writes the parameter's cell. The
// runtime asks it through its exotic hooks (Exotics, a proxy's), which
// install() wraps.
class MappedArguments extends JsObject {
	public var inner:JsObject;
	public var refs:Array<Ref>;

	public function new(inner:JsObject, refs:Array<Ref>) {
		super(inner.proto);
		this.inner = inner;
		this.refs = refs;
		// (no site records it: a proxy's)
		shape = shape.dictionary();
		bits |= JsObject.PROXY;
	}

	override public function tag():String return "Arguments";

	// (the parameter an index still maps)
	function ref(k:String):Ref {
		var i = Lib.index(k);
		return i >= 0 && i < refs.length ? refs[Std.int(i)] : null;
	}

	function unmap(k:String) refs[Std.int(Lib.index(k))] = null;

	static var installed = false;

	public static function install() {
		if (installed) return;
		installed = true;
		Builtins.installProxy();
		inline function is(o:JsObject):Bool return Std.isOfType(o, MappedArguments);
		var read = Exotics.read, write = Exotics.write, contains = Exotics.contains, own = Exotics.own, define = Exotics.define,
			remove = Exotics.remove, keys = Exotics.keys, protoOf = Exotics.protoOf, setProto = Exotics.setProto, extensibleOf = Exotics.extensibleOf,
			prevent = Exotics.prevent, arrayOf = Exotics.arrayOf, target = Exotics.target;
		Exotics.read = (o, k, receiver) -> {
			if (!is(o)) return read(o, k, receiver);
			var a:MappedArguments = cast o, r = a.ref(k);
			return r != null ? r.box() : Lib.getKey(a.inner, k, receiver == o ? a.inner : receiver);
		};
		Exotics.write = (o, k, v, receiver) -> {
			if (!is(o)) return write(o, k, v, receiver);
			var a:MappedArguments = cast o, r = a.ref(k);
			if (receiver != o) return Lib.setResult(a.inner, k, v, receiver);
			var ok = Lib.setResult(a.inner, k, v, a.inner);
			if (ok && r != null) r.setBoxed(v);
			return ok;
		};
		Exotics.contains = (o, k) -> is(o) ? Lib.has((cast o : MappedArguments).inner, k) : contains(o, k);
		Exotics.own = (o, k) -> {
			if (!is(o)) return own(o, k);
			var a:MappedArguments = cast o, d:Dynamic = Objects.descriptor(a.inner, k), r = a.ref(k);
			if (r != null && Lib.isObject(d)) (d : JsObject).setOwn("value", r.box());
			return d;
		};
		Exotics.define = (o, k, d) -> {
			if (!is(o)) return define(o, k, d);
			// (ArgumentsDefineOwnProperty)
			var a:MappedArguments = cast o, r = a.ref(k);
			var desc:JsObject = d;
			if (r != null && !Lib.has(desc, "get") && !Lib.has(desc, "set") && !Lib.has(desc, "value") && Lib.has(desc, "writable")
				&& !Seed.truth(Lib.get(desc, "writable"))) {
				// (made read-only without a value: the parameter's value kept)
				var d2 = new JsObject(Builtins.ObjectProto);
				for (key in Lib.keys(desc)) d2.setOwn(key, Lib.get(desc, key));
				d2.setOwn("value", r.box());
				desc = d2;
			}
			if (!Objects.defineResult(a.inner, k, desc)) return false;
			if (r != null) {
				if (Lib.has(desc, "get") || Lib.has(desc, "set")) a.unmap(k);
				else {
					if (Lib.has(desc, "value")) r.setBoxed(Lib.get(desc, "value"));
					if (Lib.has(desc, "writable") && !Seed.truth(Lib.get(desc, "writable"))) a.unmap(k);
				}
			}
			return true;
		};
		Exotics.remove = (o, k) -> {
			if (!is(o)) return remove(o, k);
			var a:MappedArguments = cast o;
			var ok = Lib.removeResult(a.inner, k);
			if (ok && a.ref(k) != null) a.unmap(k);
			return ok;
		};
		Exotics.keys = o -> is(o) ? Objects.ownPropertyKeys((cast o : MappedArguments).inner) : keys(o);
		Exotics.protoOf = o -> is(o) ? (cast o : MappedArguments).inner.proto : protoOf(o);
		Exotics.setProto = (o, p) -> is(o) ? Lib.setPrototypeResult((cast o : MappedArguments).inner, p) : setProto(o, p);
		Exotics.extensibleOf = o -> is(o) ? (cast o : MappedArguments).inner.extensible : extensibleOf(o);
		Exotics.prevent = o -> {
			if (!is(o)) return prevent(o);
			(cast o : MappedArguments).inner.extensible = false;
			return true;
		};
		Exotics.arrayOf = o -> is(o) ? false : arrayOf(o);
		Exotics.target = o -> is(o) ? null : target(o);
	}
}
