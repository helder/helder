package helder.web.host;

import helder.tools.test.Test;

// What a page's source names, found without parsing it
function tests() {
	final base = "https://a.test/dir/page";
	test("a page's sheets, scripts and modules, each once", () -> {
		var p = new Preload([]);
		p.html('<LINK rel="Stylesheet" href=a.css?x=1&amp;y=2><link href="a.css?x=1&y=2" rel=stylesheet><link rel=icon href=i.png>'
			+ '<script src="/s.js"></script><script type="module" src="m.js"></script><link rel=modulepreload href=m.js><script>1</script>', base, true);
		equals(p.sheets(64).join(" "), "https://a.test/dir/a.css?x=1&y=2");
		equals(p.sheets(64).length, 0);
		equals(p.scripts.join(" "), "https://a.test/s.js https://a.test/dir/m.js");
		equals(p.modules.join(" "), "https://a.test/dir/m.js");
	});
	test("no scripts where they don't run", () -> {
		var p = new Preload([]);
		p.html('<script src="s.js"></script><link rel=modulepreload href=m.js><link rel=stylesheet href=a.css>', base, false);
		equals(p.scripts.length, 0);
		equals(p.sheets(64).length, 1);
	});
	test("a sheet's imports the next wave", () -> {
		var p = new Preload([]);
		p.css('@import "b.css"; @import url(c.css) print; @import url( \'b.css\' ); @import "data:text/css,";', "https://a.test/css/a.css");
		equals(p.sheets(1).join(" "), "https://a.test/css/b.css");
		equals(p.sheets(64).join(" "), "https://a.test/css/c.css");
	});
	test("a @font-face rule's best file", () -> {
		var better = new Map<String, String>(), p = new Preload(better);
		p.html('<style>/* } */@font-face{font-family:x;src:url(x.eot?#iefix),url("x.woff") format("woff"),url(x.woff2)}</style>', base, false);
		equals(p.fonts.join(" "), "https://a.test/dir/x.woff2");
		equals(better.get("https://a.test/dir/x.woff"), "https://a.test/dir/x.woff2");
		equals(FontUrl.skipped("x.eot?#iefix"), true);
		equals(FontUrl.skipped("font?kit=1"), false);
	});
	test("a <base> before the page's URL", () -> {
		equals(Preload.base('<head><base href="/b/">', base), "https://a.test/b/");
		equals(Preload.base("<head>", base), base);
	});
	test("a module's imports", () ->
		equals(Scan.specifiers('import a from "./a.js";export*from\'./b.js\';import "./c.js";import("./d.js");xfrom "no"').join(" "), "./a.js ./b.js ./c.js"));
	test("a file URL's path", () -> {
		equals(Remote.path("file:///a%20b/c.html?x#y"), "/a b/c.html");
		equals(Remote.path("file:///C:/c.html"), "C:/c.html");
	});
}
