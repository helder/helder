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
	});
	test("relative to a base", () -> {
		equals(href("../d?x", "http://h/a/b/c"), "http://h/a/d?x");
		equals(href("//other/p", "https://h/a"), "https://other/p");
		equals(href("#top", "http://h/a?q"), "http://h/a?q#top");
		equals(href("?n", "http://h/a?q#f"), "http://h/a?n");
		equals(href("x", "mailto:a"), null);
		equals(href("#x", "about:blank"), "about:blank#x");
		equals(href("#x", "about:blank#y"), "about:blank#x");
	});
	test("IPv6 compressed at its longest run of zeros", () -> {
		equals(href("http://[1:0:0:2:0:0:0:3]/"), "http://[1:0:0:2::3]/");
		equals(href("http://[::ffff:1.2.3.4]/"), "http://[::ffff:102:304]/");
	});
	test("origin and setters' state overrides", () -> {
		var u = Url.parse("https://h:8443/p?q#f");
		equals(u.origin(), "https://h:8443");
		u.set("8080", Port);
		u.set("x.org", Hostname);
		u.set("http:", SchemeStart);
		equals(u.href(), "http://x.org:8080/p?q#f");
		equals(Url.parse("data:text/plain,x").origin(), "null");
	});
}
