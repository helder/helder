package helder.js.eval;

import helder.js.Lib;
import helder.js.Seed;
import helder.tools.test.Test;

private function errorName(f:() -> Void):String {
	try {
		f();
		return "ok";
	} catch (e:Dynamic) {
		return Lib.isObject(e) ? Seed.text(Lib.get(e, "name")) : Std.string(e);
	}
}

function tests() {
	describe("ImportMap", () -> {
		test("validates top-level JSON and section types", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			var base = "https://example.com/app/index.html";

			equals(errorName(() -> ImportMap.parse("{bad json", base)), "SyntaxError");
			equals(errorName(() -> ImportMap.parse("", base)), "SyntaxError");
			for (bad in ["null", "[]", "123", '"str"', "true"]) {
				equals(errorName(() -> ImportMap.parse(bad, base)), "TypeError");
			}
			for (bad in [
				'{"imports": null}',
				'{"imports": []}',
				'{"imports": "x"}',
				'{"scopes": null}',
				'{"scopes": []}',
				'{"scopes": {"/a/": null}}',
				'{"scopes": {"/a/": []}}',
				'{"scopes": {"/a/": "x"}}',
				'{"integrity": null}',
				'{"integrity": []}',
				'{"integrity": 42}'
			]) {
				equals(errorName(() -> ImportMap.parse(bad, base)), "TypeError");
			}

			// Unknown top-level keys are ignored
			var m = ImportMap.parse('{"imports": {"a": "/a.js"}, "unknownKey": [1, 2, 3]}', base);
			equals(m.resolve("a", base), "https://example.com/a.js");
		});

		test("normalizes keys, sorts in descending code-unit order, and enforces blocked null entries", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			var base = "https://example.com/app/index.html";
			var m = ImportMap.parse('{
				"imports": {
					"": "/ignored.js",
					"a/": "/a-short/",
					"a/b/": "/a-long/",
					"./rel.js": "/mapped-rel.js",
					"../up.js": "/mapped-up.js",
					"https://example.com/abs.js": "/mapped-abs.js",
					"blocked-null": null,
					"blocked-num": 42,
					"blocked-arr": ["/x.js"],
					"blocked-bare": "not-a-url",
					"bad-slash/": "/no-trailing-slash",
					"https://example.com/blocked-url.js": null
				}
			}', base);

			// Longest / reverse code-unit prefix wins
			equals(m.resolve("a/b/c.js", base), "https://example.com/a-long/c.js");
			equals(m.resolve("a/c.js", base), "https://example.com/a-short/c.js");

			// URL-like keys normalized against baseURL
			equals(m.resolve("./rel.js", base), "https://example.com/mapped-rel.js");
			equals(m.resolve("https://example.com/app/rel.js", base), "https://example.com/mapped-rel.js");
			equals(m.resolve("../up.js", base), "https://example.com/mapped-up.js");
			equals(m.resolve("https://example.com/abs.js", base), "https://example.com/mapped-abs.js");

			// Empty key was ignored -> bare "" fails to resolve
			equals(errorName(() -> m.resolve("", base)), "TypeError");

			// Invalid / non-string / non-URL-like / mismatched-slash values map to blocked null entries
			for (spec in ["blocked-null", "blocked-num", "blocked-arr", "blocked-bare", "bad-slash/", "bad-slash/x.js", "https://example.com/blocked-url.js", "/blocked-url.js"]) {
				equals(errorName(() -> m.resolve(spec, base)), "TypeError");
			}
		});

		test("matches scopes by exact URL or trailing-slash prefix in descending order", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			var base = "https://example.com/app/index.html";
			var m = ImportMap.parse('{
				"imports": {
					"lib": "/v1/lib.js",
					"only-top": "/top.js"
				},
				"scopes": {
					"sub/": { "lib": "/v2/lib.js" },
					"sub/deep/": { "lib": "/v3/lib.js" },
					"sub/deep/exact.js": { "lib": "/exact/lib.js" },
					"sub/blocked/": { "lib": null },
					"https://example.com/noslash": { "lib": "/noslash/lib.js" }
				}
			}', base);

			equals(m.resolve("lib", "https://example.com/app/main.js"), "https://example.com/v1/lib.js");
			equals(m.resolve("lib", "https://example.com/app/sub/a.js"), "https://example.com/v2/lib.js");
			equals(m.resolve("lib", "https://example.com/app/sub/deep/a.js"), "https://example.com/v3/lib.js");
			equals(m.resolve("lib", "https://example.com/app/sub/deep/exact.js"), "https://example.com/exact/lib.js");

			// Falls through scope to top-level when unmatched in scope
			equals(m.resolve("only-top", "https://example.com/app/sub/deep/a.js"), "https://example.com/top.js");

			// Blocked null entry in a matching scope stops resolution without falling back
			equals(errorName(() -> m.resolve("lib", "https://example.com/app/sub/blocked/a.js")), "TypeError");

			// Scope without trailing slash matches ONLY exact referrer URL, not prefix or sibling
			equals(m.resolve("lib", "https://example.com/noslash"), "https://example.com/noslash/lib.js");
			equals(m.resolve("lib", "https://example.com/noslash/a.js"), "https://example.com/v1/lib.js");
			equals(m.resolve("lib", "https://example.com/noslash-other/a.js"), "https://example.com/v1/lib.js");
		});

		test("blocks backtracking above prefix and skips prefix matching on non-special URLs", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			var base = "https://example.com/index.html";
			var m = ImportMap.parse('{
				"imports": {
					"pkg/": "https://cdn.example.com/pkg/",
					"std:foo/": "https://cdn.example.com/std/"
				}
			}', base);

			equals(m.resolve("pkg/sub/mod.js?v=1#h", base), "https://cdn.example.com/pkg/sub/mod.js?v=1#h");
			equals(m.resolve("pkg/a/../b.js", base), "https://cdn.example.com/pkg/b.js");

			// Backtracking attempts MUST throw TypeError
			for (bad in ["pkg/../secret.js", "pkg/a/../../secret.js", "pkg/%2e%2e/secret.js", "pkg///evil.com/x.js", "pkg/\\secret.js"]) {
				equals(errorName(() -> m.resolve(bad, base)), "TypeError");
			}

			// Non-special URL: exact match works, prefix match does NOT
			equals(m.resolve("std:foo/", base), "https://cdn.example.com/std/");
			equals(m.resolve("std:foo/bar", base), "std:foo/bar");
		});

		test("merges multiple import maps and respects already-resolved specifiers and integrity", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			var base = "https://example.com/app/index.html";
			var m = new ImportMap();
			m.merge(ImportMap.parse('{
				"imports": { "a": "/a1.js" },
				"scopes": { "/s/": { "x": "/x1.js" } },
				"integrity": {
					"./a1.js": "sha384-first",
					"bare-ignored": "sha384-nope",
					"/bad-val.js": 123
				}
			}', base));

			// Resolve a specifier before the second import map arrives
			equals(m.resolve("./early.js", base), "https://example.com/app/early.js");

			// Merge a second import map
			m.merge(ImportMap.parse('{
				"imports": {
					"a": "/a2.js",
					"b": "/b2.js",
					"./early.js": "/hijacked.js",
					"/app/": "/hijacked-prefix/"
				},
				"scopes": { "/s/": { "x": "/x2.js", "y": "/y2.js" } },
				"integrity": {
					"./a1.js": "sha384-second",
					"/b2.js": "sha384-b2"
				}
			}', base));

			// First import map wins on conflicts; new rules added
			equals(m.resolve("a", base), "https://example.com/a1.js");
			equals(m.resolve("b", base), "https://example.com/b2.js");
			equals(m.resolve("x", "https://example.com/s/m.js"), "https://example.com/x1.js");
			equals(m.resolve("y", "https://example.com/s/m.js"), "https://example.com/y2.js");

			// Already-resolved specifier cannot be hijacked by later import map (exact or prefix)
			equals(m.resolve("./early.js", base), "https://example.com/app/early.js");
			equals(m.resolve("./other.js", base), "https://example.com/app/other.js");

			// Integrity map: first wins, invalid entries ignored
			equals(m.integrityOf("https://example.com/app/a1.js"), "sha384-first");
			equals(m.integrityOf("https://example.com/b2.js"), "sha384-b2");
			equals(m.integrityOf("bare-ignored"), null);
			equals(m.integrityOf("https://example.com/bad-val.js"), null);
		});

		test("integrates with Modules and Scripts.load for multiple importmap scripts", () -> {
			var files = [
				"https://example.com/lib/v1.mjs" => "export const tag = 'v1';",
				"https://example.com/lib/v2.mjs" => "export const tag = 'v2';",
				"https://example.com/lib/extra.mjs" => "export const extra = 'ok';"
			];
			var html = '<!doctype html><html><body>
				<p id="out"></p>
				<script type="importmap">{
					"imports": { "pkg": "/lib/v1.mjs" },
					"integrity": { "/lib/v1.mjs": "sha256-MDgOIudw8lwH/3gKJaY62YmqrkZIbSmNFg1hn8HQ8wE=" }
				}</script>
				<script type="importmap">{
					"imports": { "pkg": "/lib/v2.mjs", "extra/": "/lib/" }
				}</script>
				<script type="module">
					import { tag } from "pkg";
					import { extra } from "extra/extra.mjs";
					document.getElementById("out").textContent = tag + ":" + extra;
				</script>
			</body></html>';
			Modules.reset();
			var doc = Scripts.load(html, "https://example.com/index.html", url -> files.get(url));
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("out").textContent, "v1:ok");
			equals(Modules.integrity("https://example.com/lib/v1.mjs"), "sha256-MDgOIudw8lwH/3gKJaY62YmqrkZIbSmNFg1hn8HQ8wE=");
		});
	});
}
