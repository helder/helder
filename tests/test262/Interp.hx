import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.Shapes;
import helder.js.Values;

// test262 through the interpreter (helder.js.eval): a batch of tests, each
// one's harness and source one eval of its own, a line a test as run.mjs
// reads them (`# i` when it starts, `P i` or `F i why`). The batch is a JSON
// file: the harness files by name, the tests (run.mjs's --interp writes it).
class Interp {
	static final LAZY = helder.js.eval.Parser.lazyFrom;
	static var done = 0;
	static var doneError:Dynamic = null;

	static function describe(e:Dynamic):String {
		var text = try {
			if (Lib.isObject(e)) Seed.text(Lib.get(Lib.get(e, "constructor"), "name")) + ": " + Seed.text(Lib.get(e, "message")) else Seed.text(e);
		} catch (_:Dynamic) "an error that does not describe itself";
		return StringTools.replace(text, "\n", " ").substr(0, 300);
	}

	static function name(e:Dynamic):String
		return try (Lib.isObject(e) ? Seed.text(Lib.get(Lib.get(e, "constructor"), "name")) : Seed.typeOf(e)) catch (_:Dynamic) "?";

	// a module test: its harness a script, then the test a module, its fixtures read from the checkout
	static function module(i:Int, source:String, path:String, harness:String, negative:Null<{phase:String, type:String}>, async:Bool) {
		helder.js.eval.Run.resetLexicals();
		Modules.reset();
		done = 0;
		doneError = null;
		var phase = "parse", error:Dynamic = null, threw = false, rejected:Dynamic = null;
		try {
			Eval.script(harness);
			var m = Modules.compile(path, source, false);
			// (an error in a module it imports is the test's resolution's)
			phase = "resolution";
			Modules.requests(m);
			Modules.link(m);
			phase = "runtime";
			var p = Modules.evaluate(m);
			if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
				rejected = Lib.arg(a, 0);
				return Lib.undef();
			})]);
			Promises.runEventLoop();
		} catch (e:Dynamic) {
			threw = true;
			error = e;
		}
		if (!threw && rejected != null) {
			threw = true;
			error = rejected;
		}
		if (negative != null) {
			if (!threw) Sys.println("F " + i + " expected a " + negative.type + " (" + negative.phase + ")");
			else if (name(error) == negative.type && (negative.phase == "runtime" || negative.phase == phase)) Sys.println("P " + i);
			else Sys.println("F " + i + " expected a " + negative.type + " (" + negative.phase + "), threw in " + phase + ": " + describe(error));
		} else if (threw) Sys.println("F " + i + " " + describe(error));
		else if (async && done != 1) Sys.println("F " + i + " $DONE called " + done + " times");
		else if (async && doneError != null) Sys.println("F " + i + " " + describe(doneError));
		else Sys.println("P " + i);
	}

	static function main() {
		// (as a page has them: the built-ins writable)
		Builtins.freezeBuiltins = false;
		// (JIT=0: the interpreter alone; JIT=1: without its tier 2)
		if (Sys.getEnv("JIT") == "0") helder.js.eval.jit.Jit.enabled = false;
		if (Sys.getEnv("JIT") == "1") helder.js.eval.jit.Jit.enableTier2 = false;
		Seed.libInit();
		Seed.libInstallAll();
		Eval.install();
		Modules.install();
		Modules.fetch = url -> sys.FileSystem.exists(url) ? sys.io.File.getContent(url) : null;
		// (test262 tests intentionally create unhandled rejected promises; never Sys.exit the batch)
		Promises.report = _ -> {};
		var batch:{harness:haxe.DynamicAccess<String>, tests:Array<{source:String, includes:Array<String>, negative:Null<{phase:String, type:String}>, async:Bool, flags:Array<String>, path:String}>} = haxe.Json.parse(sys.io.File.getContent(Sys.args()[0]));
		var g:JsObject = Builtins.globals.get("globalThis");
		g.setOwn("$DONE", Builtins.nativeFunction("$DONE", 1, (_, a, _) -> {
			done++;
			if (a.length > 0 && !Lib.same(a[0], Lib.undef())) doneError = a[0];
			return Lib.undef();
		}), Attr.HIDDEN);
		g.setOwn("print", Builtins.nativeFunction("print", 1, (_, a, _) -> Lib.undef()), Attr.HIDDEN);
		// (the host hooks of one realm: test262's INTERPRETING.md)
		var host = new JsObject(Builtins.ObjectProto);
		host.setOwn("global", g);
		host.setOwn("evalScript", Builtins.nativeFunction("evalScript", 1, (_, a, _) -> Eval.script(Seed.text(Lib.arg(a, 0)))));
		host.setOwn("detachArrayBuffer", Builtins.nativeFunction("detachArrayBuffer", 1, (_, a, _) -> helder.js.Buffers.detach(Lib.arg(a, 0))));
		g.setOwn("$262", host, Attr.HIDDEN);
		var realm = new Realm(g);
		for (i in 0...batch.tests.length) {
			var t = batch.tests[i];
			// (a small script is parsed whole; what a test runs takes the lazy path a page's bundles do)
			helder.js.eval.Parser.lazyFrom = t.negative == null ? 0 : LAZY;
			Sys.println("# " + i);
			// (a test that hangs is the one that started last: its line out before it runs)
			Sys.stdout().flush();
			var negative = t.negative;
			if (t.flags.indexOf("module") >= 0) {
				module(i, t.source, t.path, [for (inc in ["assert.js", "sta.js"].concat(t.includes)) batch.harness.get(inc)].join("\n"), negative, t.async);
				Promises.clearQueues();
				realm.restore();
				continue;
			}
			Modules.reset();
			// (each test a script of its own: a global scope without the last one's lexical names)
			helder.js.eval.Run.resetLexicals();
			// (onlyStrict: the test strict; raw: as it is, no harness; else sloppy)
			var prefix = t.flags.indexOf("onlyStrict") >= 0 ? "\"use strict\";\n" : "";
			var raw = t.flags.indexOf("raw") >= 0;
			if (negative != null && negative.phase != "runtime") {
				// (an early error: the source alone does not compile)
				var threw:Dynamic = null, ok = false;
				try Eval.compile(prefix + t.source, helder.js.eval.Parser.SCRIPT, t.path) catch (e:Dynamic) {
					threw = e;
					ok = true;
				}
				if (!ok) Sys.println("F " + i + " expected a " + negative.type + " when parsed");
				else if (name(threw) == negative.type) Sys.println("P " + i);
				else Sys.println("F " + i + " expected a " + negative.type + ", threw " + describe(threw));
				continue;
			}
			var b = new StringBuf();
			b.add(prefix);
			if (!raw) for (inc in ["assert.js", "sta.js"].concat(t.includes)) {
				b.add(batch.harness.get(inc));
				b.add("\n");
			}
			b.add(t.source);
			done = 0;
			doneError = null;
			var threw = false, error:Dynamic = null;
			try {
				Eval.script(b.toString(), t.path);
				if (t.async) Promises.runEventLoop();
			} catch (e:Dynamic) {
				threw = true;
				error = e;
			}
			if (negative != null) {
				if (!threw) Sys.println("F " + i + " expected a " + negative.type);
				else if (name(error) == negative.type) Sys.println("P " + i);
				else Sys.println("F " + i + " expected a " + negative.type + ", threw " + describe(error));
			} else if (threw) Sys.println("F " + i + " " + describe(error));
			else if (t.async && done != 1) Sys.println("F " + i + " $DONE called " + done + " times");
			else if (t.async && doneError != null) Sys.println("F " + i + " " + describe(doneError));
			else Sys.println("P " + i);
			Promises.clearQueues();
			realm.restore();
		}
	}
}

// The built-ins as they were before any test, put back after each one
// (propertyHelper's verifyProperty deletes what it checks): every object
// the global one reaches, its own properties, prototype and extensibility.
private class Realm {
	final saved:Array<Saved> = [];
	final seen = new haxe.ds.ObjectMap<JsObject, Bool>();

	public function new(global:JsObject) {
		visit(global);
		// (the prototypes only syntax or a method's result reaches)
		visit(Eval.run("[[].values(), new Map().keys(), new Set().keys(), ''[Symbol.iterator](), 'a'.matchAll(/a/g), [].values().map(x => x), Iterator.from({next() {}}), function* () {}, async function* () {}, async function () {}, (function* () {})(), (async function* () {})()]"));
	}

	function visit(v:Dynamic) {
		if (!Std.isOfType(v, JsObject) || seen.exists(v)) return;
		var o:JsObject = v;
		seen.set(o, true);
		// (a function's prototype is made when first read)
		if (Std.isOfType(o, JsFunction)) Lib.get(o, "prototype");
		var names = o.ownNames();
		var s = {object: o, shape: o.shape, version: o.shape.version, proto: o.proto, bits: o.bits & JsObject.NOT_EXTENSIBLE, names: names == null ? [] : names.copy(), values: [], attrs: []};
		for (k in s.names) {
			s.values.push(o.getOwn(k));
			s.attrs.push(o.attr(k));
		}
		saved.push(s);
		visit(o.proto);
		if (Std.isOfType(o, JsArray)) for (x in (cast o : JsArray).items) visit(x);
		for (x in s.values) if (Std.isOfType(x, Accessor)) {
			visit((x : Accessor).getter);
			visit((x : Accessor).setter);
		} else visit(x);
	}

	static function same(s:Saved):Bool {
		var o = s.object;
		if (o.shape != s.shape || o.shape.version != s.version || o.shape.dict && (o.ownNames() ?? []).length != s.names.length) return false;
		for (i in 0...s.names.length) if (!Lib.same(o.getOwn(s.names[i]), s.values[i]) && !(Lib.isNumber(s.values[i]) && Lib.sameValue(o.getOwn(s.names[i]), s.values[i]))) return false;
		return true;
	}

	public function restore() {
		for (s in saved) {
			var o = s.object;
			if (o.proto != s.proto) o.reproto(s.proto);
			o.bits = o.bits & ~JsObject.NOT_EXTENSIBLE | s.bits;
			if (Std.isOfType(o, JsFunction)) (cast o : JsFunction).deletedSpecial = null;
			if (Std.isOfType(o, JsArray) && o == Builtins.ArrayProto) {
				(cast o : JsArray).items = [];
				(cast o : JsArray).length = 0;
			}
			if (same(s)) continue;
			for (k in (o.ownNames() ?? []).copy()) o.removeOwn(k);
			for (i in 0...s.names.length) o.setOwn(s.names[i], s.values[i], s.attrs[i]);
			s.shape = o.shape;
			s.version = o.shape.version;
		}
		Builtins.arrayIterationChanged = false;
		Builtins.arrayMethodsChanged = false;
	}
}

private typedef Saved = {object:JsObject, shape:Shape, version:Int, proto:JsObject, bits:Int, names:Array<String>, values:Array<Dynamic>, attrs:Array<Int>};
