package helder.core.url;

import helder.core.url.UrlPattern.UrlPatternError;
import helder.tools.test.Test;

// WHATWG URLPattern Standard unit tests: constructor string parsing,
// URLPatternInit dictionary & baseURL inheritance, named/regex/wildcard groups,
// modifiers (? * +), explicit {...} delimiters, escapes, ignoreCase,
// canonicalization, and error handling.
function tests() {
	inline function throwsPattern(fn:Void->Void) {
		var threw = false;
		try {
			fn();
		} catch (_:UrlPatternError) {
			threw = true;
		}
		equals(threw, true);
	}

	test("constructor string component parsing and defaults", () -> {
		var p = UrlPattern.fromString("https://example.com");
		equals(p.protocol, "https");
		equals(p.username, "*");
		equals(p.password, "*");
		equals(p.hostname, "example.com");
		equals(p.port, "");
		equals(p.pathname, "*");
		equals(p.search, "*");
		equals(p.hash, "*");
		equals(p.hasRegExpGroups, false);

		var pSlash = UrlPattern.fromString("https://example.com/");
		equals(pSlash.pathname, "/");
		equals(pSlash.port, "");

		var pDefPort = UrlPattern.fromString("https://EXAMPLE.COM:443/foo");
		equals(pDefPort.hostname, "example.com");
		equals(pDefPort.port, "");
		equals(pDefPort.pathname, "/foo");

		var pPort = UrlPattern.fromString("https://example.com:8080");
		equals(pPort.port, "8080");
		equals(pPort.pathname, "*");

		var pQuery = UrlPattern.fromString("https://example.com?a=1");
		equals(pQuery.pathname, "/");
		equals(pQuery.search, "a=1");
		equals(pQuery.hash, "*");

		var pHash = UrlPattern.fromString("https://example.com#top");
		equals(pHash.pathname, "/");
		equals(pHash.search, "");
		equals(pHash.hash, "top");

		var pFile = UrlPattern.fromString("file:///foo/bar");
		equals(pFile.protocol, "file");
		equals(pFile.hostname, "");
		equals(pFile.port, "");
		equals(pFile.pathname, "/foo/bar");

		var pCred = UrlPattern.fromString("https://user\\:pass@example.com/foo");
		equals(pCred.username, "user");
		equals(pCred.password, "pass");
		equals(pCred.hostname, "example.com");

		var pDots = UrlPattern.fromString("http://example.com/a/../b/./c");
		equals(pDots.pathname, "/b/c");

		var pIdna = UrlPattern.fromString("https://bücher.de/foo");
		equals(pIdna.hostname, "xn--bcher-kva.de");
	});

	test("baseURL inheritance for strings and dicts", () -> {
		var p1 = UrlPattern.fromString("/foo/:id", "https://example.com:8080/a/b?q=1#h");
		equals(p1.protocol, "https");
		equals(p1.hostname, "example.com");
		equals(p1.port, "8080");
		equals(p1.pathname, "/foo/:id");
		equals(p1.search, "*");
		equals(p1.hash, "*");

		var p2 = UrlPattern.fromString("foo/:id", "https://example.com/a/b?q=1#h");
		equals(p2.pathname, "/a/foo/:id");

		var p3 = UrlPattern.fromString("?a=:a", "https://example.com/a/b?q=1#h");
		equals(p3.pathname, "/a/b");
		equals(p3.search, "a=:a");
		equals(p3.hash, "*");

		var p4 = UrlPattern.fromString("#sec-:s", "https://example.com/a/b?q=1#h");
		equals(p4.pathname, "/a/b");
		equals(p4.search, "q=1");
		equals(p4.hash, "sec-:s");

		var p5 = UrlPattern.fromInit({pathname: "books/:id", baseURL: "https://example.com/app/index.html"});
		equals(p5.protocol, "https");
		equals(p5.hostname, "example.com");
		equals(p5.port, "");
		equals(p5.pathname, "/app/books/:id");

		var p6 = UrlPattern.fromInit({hostname: "other.org", baseURL: "https://sub.example.com:8080/a/b?q=1#h"});
		equals(p6.protocol, "https");
		equals(p6.hostname, "other.org");
		equals(p6.port, "*");
		equals(p6.pathname, "*");
		equals(p6.search, "*");
		equals(p6.hash, "*");
	});

	test("named groups, wildcards, regex groups, and modifiers", () -> {
		var p = UrlPattern.fromString("https://:sub.example.com/books/:id(\\d+)/:slug?");
		equals(p.hasRegExpGroups, true);

		var r1 = p.execString("https://api.example.com/books/42/hello-world");
		equals(r1 != null, true);
		if (r1 != null) {
			equals(r1.hostname.groups.get("sub"), "api");
			equals(r1.pathname.groups.get("id"), "42");
			equals(r1.pathname.groups.get("slug"), "hello-world");
		}

		var r2 = p.execString("https://api.example.com/books/42");
		equals(r2 != null, true);
		if (r2 != null) {
			equals(r2.pathname.groups.get("id"), "42");
			equals(r2.pathname.groups.exists("slug"), true);
			equals(r2.pathname.groups.get("slug"), null);
		}

		equals(p.testString("https://api.example.com/books/abc"), false);

		// Unnamed wildcards & regex groups get numeric group names "0", "1", ...
		var pw = UrlPattern.fromString("https://example.com/files/*/*.(\\w+)");
		equals(pw.hasRegExpGroups, true);
		var rw = pw.execString("https://example.com/files/a/b/photo.png");
		equals(rw != null, true);
		if (rw != null) {
			equals(rw.pathname.groups.get("0"), "a/b");
			equals(rw.pathname.groups.get("1"), "photo");
			equals(rw.pathname.groups.get("2"), "png");
		}

		// Repeating modifiers (+ and *)
		var pr = UrlPattern.fromInit({pathname: "/files/:path+"});
		var rr = pr.execString("https://example.com/files/a/b/c");
		equals(rr != null, true);
		if (rr != null) equals(rr.pathname.groups.get("path"), "a/b/c");
		equals(pr.testString("https://example.com/files"), false);

		var pz = UrlPattern.fromInit({pathname: "/files/:path*"});
		var rz0 = pz.execString("https://example.com/files");
		equals(rz0 != null, true);
		if (rz0 != null) equals(rz0.pathname.groups.get("path"), null);
		var rz1 = pz.execString("https://example.com/files/x/y");
		equals(rz1 != null, true);
		if (rz1 != null) equals(rz1.pathname.groups.get("path"), "x/y");
	});

	test("explicit {...} group delimiters and optional prefixes/suffixes", () -> {
		var p = UrlPattern.fromInit({pathname: "/books{/old}?/:id"});
		equals(p.testString("https://example.com/books/old/123"), true);
		var r = p.execString("https://example.com/books/123");
		equals(r != null, true);
		if (r != null) equals(r.pathname.groups.get("id"), "123");

		var p2 = UrlPattern.fromString("http{s}?://example.com/item-:id(\\d+){.json}?");
		equals(p2.testString("http://example.com/item-7"), true);
		equals(p2.testString("https://example.com/item-7.json"), true);
		equals(p2.testString("ftp://example.com/item-7"), false);

		var p3 = UrlPattern.fromString("https://example.com/foo/:bar?/*?a=:a");
		equals(p3.pathname, "/foo/:bar?/*?a=:a");
		equals(p3.search, "*");
	});

	test("ignoreCase option", () -> {
		var cs = UrlPattern.fromInit({pathname: "/Users/:Name", search: "q=:Val", hash: "Top"});
		equals(cs.testString("https://example.com/users/alice?q=hi#top"), false);
		equals(cs.testString("https://example.com/Users/alice?q=hi#Top"), true);

		var ci = UrlPattern.fromInit({pathname: "/Users/:Name", search: "q=:Val", hash: "Top"}, {ignoreCase: true});
		var r = ci.execString("https://example.com/users/Alice?Q=Hi#TOP");
		equals(r != null, true);
		if (r != null) {
			equals(r.pathname.groups.get("Name"), "Alice");
			equals(r.search.groups.get("Val"), "Hi");
		}
	});

	test("dict input matching and invalid input returns null", () -> {
		var p = UrlPattern.fromInit({protocol: "https", hostname: "example.com", pathname: "/users/:id"});
		var r = p.execInit({protocol: "HTTPS:", hostname: "EXAMPLE.COM", pathname: "/users/99"});
		equals(r != null, true);
		if (r != null) equals(r.pathname.groups.get("id"), "99");

		// Invalid URL string in exec returns null instead of throwing
		equals(p.execString("not a valid url"), null);
		equals(p.testString("not a valid url"), false);
		var rel = p.execString("/users/99", "https://example.com");
		equals(rel != null, true);
		if (rel != null) equals(rel.pathname.groups.get("id"), "99");
	});

	test("invalid patterns throw UrlPatternError", () -> {
		// Relative constructor string without baseURL
		throwsPattern(() -> UrlPattern.fromString("/books/:id"));
		// Invalid baseURL
		throwsPattern(() -> UrlPattern.fromString("/books/:id", "not a url"));
		// Duplicate group name
		throwsPattern(() -> UrlPattern.fromInit({pathname: "/:id/:id"}));
		// Capturing group inside custom regexp group
		throwsPattern(() -> UrlPattern.fromInit({pathname: "/(a(b))"}));
		// Unclosed group
		throwsPattern(() -> UrlPattern.fromInit({pathname: "/{abc"}));
		// Invalid protocol
		throwsPattern(() -> UrlPattern.fromInit({protocol: "123"}));
		// Invalid port
		throwsPattern(() -> UrlPattern.fromInit({port: "99999"}));
	});
}
