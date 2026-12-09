package helder.web.csp;

import haxe.io.Bytes;
import helder.core.url.Url;
import helder.tools.test.Test;
import helder.web.fetch.Integrity;

function tests() {
	function url(s:String):Url
		return Url.parse(s) ?? throw 'bad URL $s';
	final self = Sources.origin(url("https://site.test/a/page"));
	function matches(e:String, to:String, redirects = 0)
		return Sources.matches(url(to), Sources.split(e), self, redirects);
	function request(destination:String, to:String, ?nonce:String, ?parserInserted:Bool):Directives.CspRequest
		return {destination: destination, url: url(to), current: url(to), redirects: 0, nonce: nonce, parserInserted: parserInserted};
	function sha(algorithm:String, s:String)
		return haxe.crypto.Base64.encode(Integrity.digest(algorithm, Bytes.ofString(s)));
	describe("Policy", () -> {
		test("parsed", () -> {
			var p = Policy.parse(" Script-SRC  'self' https: ;;img-src *; script-src 'none'; badé x;", Header, Enforce);
			equals(p.directives.length, 2);
			equals(p.get("script-src").value.join(" "), "'self' https:");
			equals(p.get("img-src").value.join(" "), "*");
			equals(p.toString(), "script-src 'self' https:; img-src *");
		});
		test("from headers", () -> {
			var csp = Csp.fromHeaders([
				{name: "Content-Security-Policy", value: "script-src 'none', img-src 'self'"},
				{name: "content-security-policy-report-only", value: "style-src 'none'"},
				{name: "Content-Security-Policy", value: " ; "}
			], url("https://site.test/"));
			equals(csp.policies.length, 3);
			equals(csp.policies[1].toString(), "img-src 'self'");
			equals(csp.policies[2].disposition, Report);
		});
		test("a meta element's", () -> {
			var p = Policy.parse("sandbox; frame-ancestors 'none'; report-uri /r; img-src 'none'", Meta, Enforce).meta();
			equals(p.toString(), "img-src 'none'");
		});
	});
	describe("Sources", () -> {
		test("grammar", () -> {
			equals(Sources.schemeSource("https:"), "https");
			equals(Sources.schemeSource("1x:"), null);
			equals(Sources.hostSource("*.a.test:*/p/").host, "*.a.test");
			equals(Sources.hostSource("https://a.test.:8080").port, "8080");
			equals(Sources.hostSource("a..test"), null);
			equals(Sources.hostSource("*a.test"), null);
			equals(Sources.hostSource("a.test//p"), null);
			equals(Sources.hostSource("a.test/p;x"), null);
			equals(Sources.nonce("'NONCE-abc+/_-=='"), "abc+/_-==");
			equals(Sources.nonce("'nonce-a==='"), null);
			equals(Sources.hash("'SHA384-x'").algorithm, "sha384");
			equals(Sources.hash("'sha1-x'"), null);
		});
		test("schemes and hosts", () -> {
			equals(matches("http:", "https://x.test/"), true);
			equals(matches("https:", "http://x.test/"), false);
			equals(matches("ws:", "https://x.test/"), true);
			equals(matches("*", "http://x.test/"), true);
			equals(matches("*", "data:text/plain,x"), false);
			equals(matches("*.a.test", "https://b.c.a.test/"), true);
			equals(matches("*.a.test", "https://a.test/"), false);
			equals(matches("a.test", "http://a.test/"), false);
			equals(matches("http://a.test", "https://a.test/"), true);
			equals(matches("*", "https://127.0.0.1/") && matches("127.0.0.1", "https://127.0.0.1/"), false);
			equals(matches("'none'", "https://site.test/"), false);
			equals(matches("", "https://site.test/"), false);
			equals(matches("'none' https:", "https://site.test/"), true);
		});
		test("ports", () -> {
			equals(matches("a.test:443", "https://a.test/"), true);
			equals(matches("a.test", "https://a.test:8443/"), false);
			equals(matches("a.test:*", "https://a.test:8443/"), true);
			equals(matches("a.test:8443", "https://a.test:8443/"), true);
		});
		test("paths", () -> {
			equals(matches("a.test/js/", "https://a.test/js/x.js"), true);
			equals(matches("a.test/js", "https://a.test/js/x.js"), false);
			equals(matches("a.test/js/x.js", "https://a.test/js/x.js"), true);
			equals(matches("a.test/j%73/", "https://a.test/js/x.js"), true);
			equals(matches("a.test/js/x.js", "https://a.test/other.js"), false);
			equals(matches("a.test/js/x.js", "https://a.test/other.js", 1), true);
		});
		test("self", () -> {
			equals(matches("'self'", "https://site.test/x"), true);
			equals(matches("'SELF'", "wss://site.test/x"), true);
			equals(matches("'self'", "http://site.test/x"), false);
			equals(matches("'self'", "https://other.test/"), false);
			equals(matches("'self'", "blob:https://site.test/1"), false);
			equals(Sources.matches(url("https://h.test/"), ["'self'"], Sources.origin(url("http://h.test/")), 0), true);
			equals(Sources.matches(url("https://h.test:8443/"), ["'self'"], Sources.origin(url("http://h.test/")), 0), false);
		});
		test("inline", () -> {
			var el = {nonce: "abc", nonceable: true, parserInserted: true};
			equals(Sources.inlineMatches(el, ["'unsafe-inline'"], "script", "x"), true);
			equals(Sources.inlineMatches(el, ["'unsafe-inline'", "'nonce-zzz'"], "script", "x"), false);
			equals(Sources.inlineMatches(el, ["'nonce-abc'"], "script", "x"), true);
			equals(Sources.inlineMatches({nonce: "abc", nonceable: false, parserInserted: true}, ["'nonce-abc'"], "script", "x"), false);
			equals(Sources.inlineMatches(el, ["'nonce-abc'"], "script attribute", "x"), false);
			equals(Sources.inlineMatches(el, ['\'sha256-${sha("sha256", "alert(1)")}\''], "script", "alert(1)"), true);
			equals(Sources.inlineMatches(el, ['\'sha256-${sha("sha256", "alert(1)")}\''], "script attribute", "alert(1)"), false);
			equals(Sources.inlineMatches(el, ["'unsafe-hashes'", '\'sha512-${sha("sha512", "f()")}\''], "script attribute", "f()"), true);
			var url = StringTools.replace(StringTools.replace(sha("sha384", "a"), "+", "-"), "/", "_");
			equals(Sources.inlineMatches(el, ['\'sha384-$url\''], "style", "a"), true);
			equals(Sources.inlineMatches(el, ["'unsafe-inline'", "'strict-dynamic'"], "script", "x"), false);
			equals(Sources.inlineMatches(el, ["'unsafe-inline'", "'strict-dynamic'"], "style", "x"), true);
			equals(Sources.inlineMatches({nonce: "", nonceable: false, parserInserted: false}, ["'strict-dynamic'"], "script", "x"), true);
		});
	});
	describe("Csp", () -> {
		function csp(text:String, ?disposition:Policy.Disposition)
			return new Csp([Policy.parse(text, Header, disposition ?? Enforce)], self);
		test("fetch directives fall back", () -> {
			var c = csp("default-src 'self'; img-src https:; child-src 'none'");
			equals(c.request(request("image", "https://x.test/a.png")).blocked, false);
			equals(c.request(request("font", "https://x.test/a.woff")).blocked, true);
			equals(c.request(request("font", "https://site.test/a.woff")).blocked, false);
			equals(c.request(request("worker", "https://site.test/w.js")).blocked, true);
			equals(c.request(request("iframe", "https://site.test/")).blocked, true);
			equals(c.request(request("", "https://x.test/")).violations[0].directive, "connect-src");
		});
		test("scripts' nonces and strict-dynamic", () -> {
			var c = csp("script-src 'nonce-n' 'strict-dynamic' https://cdn.test");
			equals(c.request(request("script", "https://x.test/a.js", "n", true)).blocked, false);
			equals(c.request(request("script", "https://cdn.test/a.js", null, true)).blocked, true);
			equals(c.request(request("script", "https://x.test/a.js", null, false)).blocked, false);
		});
		test("report-only reports", () -> {
			var c = csp("img-src 'none'", Report);
			var check = c.request(request("image", "https://site.test/a.png"));
			equals(check.blocked, false);
			equals(check.violations[0].resource, "https://site.test/a.png");
		});
		test("eval and wasm", () -> {
			equals(csp("default-src 'self'").eval("1").blocked, true);
			equals(csp("script-src 'unsafe-eval'").eval("1").blocked, false);
			equals(csp("img-src 'none'").eval("1").blocked, false);
			equals(csp("script-src 'self'").wasm().blocked, true);
			equals(csp("script-src 'wasm-unsafe-eval'").wasm().blocked, false);
			equals(csp("script-src 'report-sample'").eval(StringTools.lpad("x", "y", 50)).violations[0].sample.length, 40);
		});
		test("inline types", () -> {
			var c = csp("script-src 'self'; script-src-attr 'unsafe-inline'; style-src 'none'");
			var el = {nonce: "", nonceable: false, parserInserted: true};
			equals(c.behavior(el, "script", "x").blocked, true);
			equals(c.behavior(el, "script attribute", "x").blocked, false);
			equals(c.behavior(el, "style attribute", "x").violations[0].directive, "style-src-attr");
		});
		test("base, form-action and frame-ancestors", () -> {
			var c = csp("base-uri 'self'; form-action https://f.test; frame-ancestors 'self'");
			equals(c.base(url("https://site.test/b/")).blocked, false);
			equals(c.base(url("https://x.test/")).blocked, true);
			equals(c.navigation(request("document", "https://x.test/"), "form-submission").blocked, true);
			equals(c.navigation(request("document", "https://x.test/"), "other").blocked, false);
			equals(c.ancestors(url("https://site.test/f"), [url("https://site.test")]).blocked, false);
			equals(c.ancestors(url("https://site.test/f"), [url("https://site.test"), url("https://evil.test")]).blocked, true);
			equals(c.ancestors(url("https://site.test/f"), [null]).blocked, true);
		});
		test("javascript: navigations are inline script", () -> {
			equals(csp("script-src 'self'").navigation(request("document", "javascript:void(0)"), "other").blocked, true);
			equals(csp("script-src 'unsafe-inline'").navigation(request("document", "javascript:void(0)"), "other").blocked, false);
		});
	});
	describe("Integrity", () -> {
		test("parsed", () -> {
			var m = Integrity.parse(" SHA256-abc?opt sha1-x md5 sha512-d-e ");
			equals(m.length, 2);
			equals(m[0].alg, "SHA256");
			equals(m[1].val, "d");
			equals(Integrity.strongest(Integrity.parse("sha256-a sha512-b sha384-c sha512-d")).map(x -> x.val).join(","), "b,d");
		});
		test("bytes match", () -> {
			var body = Bytes.ofString("alert(1)");
			equals(Integrity.matches(body, ""), true);
			equals(Integrity.matches(body, "md5-x"), true);
			equals(Integrity.matches(body, 'sha256-${sha("sha256", "alert(1)")}'), true);
			equals(Integrity.matches(body, 'sha256-${sha("sha256", "alert(1)")} sha384-x'), false);
			equals(Integrity.matches(body, 'sha384-x sha384-${sha("sha384", "alert(1)")}'), true);
		});
	});
}
