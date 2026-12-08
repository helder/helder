package helder.core.url;

import helder.tools.test.Test;

// The URL Standard's parser on cases of each kind (WPT's url/ has them all:
// tests/dom-api)
function tests() {
	inline function href(input:String, ?base:String):Null<String> {
		var b = base == null ? null : Url.parse(base);
		var u = Url.parse(input, b);
		return u == null ? null : u.href();
	}
	test("parsed and serialized", () -> {
		equals(href("HTTP://User:Pa ss@EXAMPLE.com:80/a/./b/../c?q=1 2#f g"), "http://User:Pa%20ss@example.com/a/c?q=1%202#f%20g");
		equals(href("  https://x.org  "), "https://x.org/");
		equals(href("mailto:Ann@x.org"), "mailto:Ann@x.org");
		equals(href("http://[::1]:8080/"), "http://[::1]:8080/");
		equals(href("http://0x7f.1/"), "http://127.0.0.1/");
		equals(href("http://bücher.de/"), "http://xn--bcher-kva.de/");
		equals(href("file:///C|/a"), "file:///C:/a");
		equals(href("http://a b/"), null);
		equals(href("http://1.2.3.256/"), null);
		equals(href("non-special://h%20x/p"), "non-special://h%20x/p");
		equals(href("http://h/%C3%BC/ü?ü#ü"), "http://h/%C3%BC/%C3%BC?%C3%BC#%C3%BC");
		// Special query encodes single quote while non-special does not
		equals(href("https://example.com/?a='b'"), "https://example.com/?a=%27b%27");
		equals(href("foo://example.com/?a='b'"), "foo://example.com/?a='b'");
	});
	test("relative to a base", () -> {
		equals(href("../d?x", "http://h/a/b/c"), "http://h/a/d?x");
		equals(href("//other/p", "https://h/a"), "https://other/p");
		equals(href("#top", "http://h/a?q"), "http://h/a?q#top");
		equals(href("?n", "http://h/a?q#f"), "http://h/a?n");
		equals(href("x", "mailto:a"), null);
		equals(href("#x", "about:blank"), "about:blank#x");
		equals(href("#x", "about:blank#y"), "about:blank#x");
		equals(href("/docs/svelte/overview", "https://svelte.dev/playground/hello-world"), "https://svelte.dev/docs/svelte/overview");
		equals(href("./sub/../page?tab=1#s", "https://svelte.dev/docs/kit/"), "https://svelte.dev/docs/kit/page?tab=1#s");
		equals(href("file:///D:/work/index.html", "file:///C:/Users/me/"), "file:///D:/work/index.html");
		equals(href("sub/app.js", "file:///C:/Users/me/index.html"), "file:///C:/Users/me/sub/app.js");
	});
	test("IPv4 and IPv6 host parsing", () -> {
		equals(href("http://[1:0:0:2:0:0:0:3]/"), "http://[1:0:0:2::3]/");
		equals(href("http://[::ffff:1.2.3.4]/"), "http://[::ffff:102:304]/");
		equals(href("http://0177.0.0.1/"), "http://127.0.0.1/");
		equals(href("http://127.0.0.1./"), "http://127.0.0.1/");
		equals(href("http://0x7f000001/"), "http://127.0.0.1/");
		equals(href("http://[::1"), null);
		equals(href("http://[1:2:3:4:5:6:7:8:9]/"), null);
	});
	test("IDNA UTS #46 domain-to-ASCII and Punycode", () -> {
		// Fullwidth & ideographic dots, case folding, sharp-s non-transitional
		equals(href("https://BÜCHER。DE/"), "https://xn--bcher-kva.de/");
		equals(href("https://faß.de/"), "https://xn--fa-hia.de/");
		// Ignored code points (soft hyphen U+00AD)
		equals(href("https://ex\u00ADample.com/"), "https://example.com/");
		// NFC normalization (e + combining acute -> é)
		equals(href("https://cafe\u0301.example/"), "https://xn--caf-dma.example/");
		// Leading hyphen in Punycode label
		equals(href("https://-ü.example/"), "https://xn----eha.example/");
		// Invalid Punycode label fails when UTS #46 runs (non-ASCII domain per WHATWG PR #837)
		equals(href("https://xn--invalid---.ü/"), null);
		equals(href("https://xn--a.ü/"), null);
		// Combining mark at start of label fails (V5)
		equals(href("https://\u0301abc.com/"), null);
		// ASCII fast path allows non-xn-- ASCII labels with underscores/hyphens
		equals(href("https://_dmarc.example.com/"), "https://_dmarc.example.com/");
		equals(href("https://ab--cd.example.com/"), "https://ab--cd.example.com/");
		// Fullwidth digits map to IPv4
		equals(href("http://\uFF11\uFF12\uFF17\uFF0E\uFF10\uFF0E\uFF10\uFF0E\uFF11/"), "http://127.0.0.1/");
	});
	test("origin and setters' state overrides", () -> {
		var u = Url.parse("https://h:8443/p?q#f");
		equals(u.origin(), "https://h:8443");
		u.set("8080", Port);
		u.set("x.org", Hostname);
		u.set("http:", SchemeStart);
		equals(u.href(), "http://x.org:8080/p?q#f");
		equals(Url.parse("data:text/plain,x").origin(), "null");
		equals(Url.parse("blob:https://svelte.dev/1234-5678").origin(), "https://svelte.dev");
		equals(Url.parse("blob:ftp://example.com/1234").origin(), "null");
	});
}
