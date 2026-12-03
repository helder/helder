import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Objects;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.js.eval.Modules;

// test262 through the interpreter (helder.js.eval): a batch of tests, each
// one's harness and source one eval of its own, a line a test as run.mjs
// reads them (`# i` when it starts, `P i` or `F i why`). The batch is a JSON
// file: the harness files by name, the tests (run.mjs's --interp writes it).
class Interp {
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
		Modules.fetch = url -> sys.FileSystem.exists(url) ? sys.io.File.getContent(url) : null;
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
		Seed.libInit();
		Seed.libInstallAll();
		Eval.install();
		Modules.install();
		// (test262 tests intentionally create unhandled rejected promises; never Sys.exit the batch)
		Promises.report = _ -> {};
		var batch:{harness:haxe.DynamicAccess<String>, tests:Array<{source:String, includes:Array<String>, negative:Null<{phase:String, type:String}>, async:Bool, flags:Array<String>, path:String}>} = haxe.Json.parse(sys.io.File.getContent(Sys.args()[0]));
		var g:helder.js.Values.JsObject = Builtins.globals.get("globalThis");
		g.setOwn("$DONE", Builtins.nativeFunction("$DONE", 1, (_, a, _) -> {
			done++;
			if (a.length > 0 && !Lib.same(a[0], Lib.undef())) doneError = a[0];
			return Lib.undef();
		}), helder.js.Values.Attr.HIDDEN);
		g.setOwn("print", Builtins.nativeFunction("print", 1, (_, a, _) -> Lib.undef()), helder.js.Values.Attr.HIDDEN);
		// (the built-ins as they were, put back after each test: propertyHelper's verifyProperty deletes what it checks)
		var restore = Eval.run(RESTORE);
		// (the global object's and Object.prototype's own names before any test: non-configurable ones can't be deleted by JS restore)
		var before = [for (k in Objects.ownPropertyKeys(g)) k => true];
		var beforeObj = [for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) k => true];
		for (i in 0...batch.tests.length) {
			var t = batch.tests[i];
			Sys.println("# " + i);
			// (a test that hangs is the one that started last: its line out before it runs)
			Sys.stdout().flush();
			var negative = t.negative;
			if (t.flags.indexOf("module") >= 0) {
				module(i, t.source, t.path, [for (inc in ["assert.js", "sta.js"].concat(t.includes)) batch.harness.get(inc)].join("\n"), negative, t.async);
				Promises.clearQueues();
				for (k in Objects.ownPropertyKeys(g)) if (!before.exists(k)) g.removeOwn(k);
				for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) if (!beforeObj.exists(k)) Builtins.ObjectProto.removeOwn(k);
				try Lib.call(restore, Lib.undef(), []) catch (e:Dynamic) Sys.println("! restore: " + describe(e));
				continue;
			}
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
			for (k in Objects.ownPropertyKeys(g)) if (!before.exists(k)) g.removeOwn(k);
			for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) if (!beforeObj.exists(k)) Builtins.ObjectProto.removeOwn(k);
			g.extensible = true;
			try Lib.call(restore, Lib.undef(), []) catch (e:Dynamic) Sys.println("! restore: " + describe(e));
		}
	}

	static final RESTORE = "(function () {
  // (what it calls held now: a test may replace the global object's Object or Reflect)
  var ownKeys = Reflect.ownKeys, describe = Object.getOwnPropertyDescriptor, define = Object.defineProperty, is = Object.is, protoOf = Object.getPrototypeOf;
  var iterator = Symbol.iterator, map = Array.prototype.map, indexOf = Array.prototype.indexOf, has = Set.prototype.has, addTo = Set.prototype.add;
  var roots = [], seen = new Set();
  function add(o) {
    if ((typeof o === 'object' || typeof o === 'function') && o !== null && !has.call(seen, o)) {
      addTo.call(seen, o);
      roots[roots.length] = o;
    }
  }
  add(globalThis);
  var keys = ownKeys(globalThis);
  for (var i = 0; i < keys.length; i++) {
    var d = describe(globalThis, keys[i]);
    if (d === undefined || !('value' in d)) continue;
    add(d.value);
    if (typeof d.value === 'function') add(d.value.prototype);
  }
  var arrayIterator = protoOf([][iterator]());
  add(arrayIterator);
  add(protoOf(arrayIterator));
  add(protoOf(''[iterator]()));
  add(protoOf(new Map()[iterator]()));
  add(protoOf(new Set()[iterator]()));
  var saved = map.call(roots, function (o) {
    var ks = ownKeys(o);
    return {keys: ks, descs: map.call(ks, function (k) { return describe(o, k); })};
  });
  function same(a, b) {
    return a.configurable === b.configurable && a.enumerable === b.enumerable && a.writable === b.writable
      && is(a.value, b.value) && a.get === b.get && a.set === b.set;
  }
  return function () {
    for (var i = 0; i < roots.length; i++) {
      var o = roots[i], s = saved[i], now = ownKeys(o);
      for (var j = 0; j < now.length; j++) if (indexOf.call(s.keys, now[j]) < 0) try { delete o[now[j]]; } catch (_) {}
      for (var j = 0; j < s.keys.length; j++) {
        var cur = describe(o, s.keys[j]);
        if (cur === undefined || !same(cur, s.descs[j])) try { define(o, s.keys[j], s.descs[j]); } catch (_) {}
      }
    }
  };
})()";
}
