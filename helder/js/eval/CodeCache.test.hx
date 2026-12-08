package helder.js.eval;

import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Values;
import helder.js.eval.Run;
import helder.tools.test.Test;

private function realm():Realm {
	Seed.libInit();
	Seed.libInstallAll();
	Modules.install();
	return new Realm(new JsObject(Builtins.globals.get("globalThis")));
}

private function run(r:Realm, src:String, url = "https://a.test/s.js"):String
	return Run.withRealm(r, () -> Seed.consoleText(Eval.script(src, url)));

function tests() {
	describe("CodeCache", () -> {
		test("a script run again in another frame: what it keeps its own", () -> {
			// (long enough for its functions to be parsed when called)
			var src = "/*" + StringTools.lpad("", "x", 20000) + "*/
				var n = (typeof n == 'undefined' ? 0 : n) + 1; let own = {n}
				function tag(s) { return s }
				function get(o) { return o.v }
				function strings() { return tag`a${n}b\\u{0}` }
				function count() { var c = 0; for (var i = 0; i < 100; i++) c += get({v: 1, i}); own.c = c; return own.c + n }
				[n, count(), strings() === strings(), strings().raw.length, strings().length, get.toString().length].join()";
			var a = realm(), b = realm();
			equals(run(a, src), "1,101,true,2,2,30");
			equals(run(b, src), "1,101,true,2,2,30");
			notEquals(Lib.get(a.global, "get"), Lib.get(b.global, "get"));
			equals(run(a, "n = 5; own.n + count()", "https://a.test/t.js"), "106");
			equals(run(b, "own.n + count()", "https://a.test/t.js"), "102");
			var template = r -> Run.withRealm(r, () -> Eval.run("strings()"));
			equals(template(a) == template(a), true);
			equals(template(a) == template(b), false);
		});
		test("another source at its URL", () -> {
			var r = realm();
			equals(run(r, "1 + 1"), "2");
			equals(run(r, "1 + 2"), "3");
			equals(run(r, "1 + 1"), "2");
		});
		test("modules", () -> {
			function load():String {
				var r = realm(), files = ["https://a.test/m.js" => "export let n = 0; export function next() { return ++n }",
					"https://a.test/main.js" => "import {n, next} from './m.js'; next(); next(); globalThis.out = n + import.meta.url"];
				return Run.withRealm(r, () -> Modules.withRegistry(new Map(), files.get, () -> {
					var m = Modules.load("https://a.test/main.js");
					Modules.link(m);
					Modules.evaluate(m);
					return Seed.text(Lib.get(Builtins.globals.get("globalThis"), "out"));
				}));
			}
			equals(load(), "2https://a.test/main.js");
			equals(load(), "2https://a.test/main.js");
		});
	});
}
