package helder.engine.css;

import helder.core.css.Css;

import helder.engine.css.CssSupport;
import helder.tools.test.Test;

// The registry's statuses, and a sheet checked against it: the program's
// own CSS an error at each use, a package's a warning per feature with
// its count, prefixed and compat names quiet.
function tests() {
	describe("CssSupport", () -> {
		CssSupport.load(sys.io.File.getContent("helder/engine/css/support.json"));
		inline function check(css:String, thirdParty = false)
			return [for (d in CssSupport.check(Css.sheet(css), "a.css", css, thirdParty)) '${d.line}:${d.column} ${d.severity} ${d.message}'];

		test("statuses", () -> {
			equals(CssSupport.status("property", "margin").status, Supported);
			equals(CssSupport.status("property", "clip-path").status, Supported);
			equals(CssSupport.status("property", "mask-border").status, Planned);
			equals(CssSupport.status("property", "speak").status, Out);
			equals(CssSupport.status("property", "-webkit-text-size-adjust").status, Compat);
			equals(CssSupport.status("property", "colr").status, Unknown);
			equals(CssSupport.status("atRule", "@keyframes").status, Supported);
			equals(CssSupport.status("atRule", "@scope").status, Planned);
			equals(CssSupport.status("selector", ":hover").status, Supported);
			equals(CssSupport.status("selector", "::slotted()").status, Planned);
			equals(CssSupport.status("function", "oklch()").status, Supported);
			equals(CssSupport.status("function", "color-mix()").status, Supported);
			equals(CssSupport.status("function", "contrast-color()").status, Planned);
		});

		test("the program's own CSS: an error at each use", () -> {
			equals(check(".a { margin: 1px; -webkit-appearance: none }"), []);
			var said = check(".a:hover { mask-border: path(); colr: red }\n@scope (.k) { p { opacity: 0 } }\n.b::slotted(p) { color: contrast-color(red) }");
			equals(said.length, 6);
			equals(said[0].substr(0, 33), "1:12 error mask-border: planned, ");
			equals(said[1].substr(0, 24), "1:25 error path(): plann");
			equals(said[2], "1:33 error colr: no such property");
			equals(said[3].substr(0, 22), "2:1 error @scope: plan");
			equals(said[4].substr(0, 26), "3:3 error ::slotted(): pla");
			equals(said[5].substr(0, 28), "3:25 error contrast-color():");
		});

		test("a package's CSS: a warning per feature, with its count", () -> {
			var said = check("/*! lib */ .a { mask-type: alpha } .b { mask-type: alpha } .c { mask-type: alpha }", true);
			equals(said.length, 1);
			equals(StringTools.startsWith(said[0], "1:17 warning mask-type: planned"), true);
			equals(StringTools.endsWith(said[0], "(3 uses)"), true);
			equals(CssSupport.thirdParty("x/node_modules/lib/a.css", ""), true);
			equals(CssSupport.thirdParty("app.css", "/*! tailwindcss v4 */"), true);
			equals(CssSupport.thirdParty("app.css", ".a {}"), false);
		});

		test("media features", () -> {
			equals(check("@media (min-width: 400px) and (orientation: landscape), (400px < height < 800px) { .a { color: red } }"), []);
			var said = check("@media (prefers-reduced-data: reduce) and (wdth > 2px) { .a { color: red } }");
			equals(said.length, 2);
			equals(said[0].substr(0, 46), "1:9 error (prefers-reduced-data): planned, not");
			equals(said[1], "1:44 error (wdth): no such media feature");
		});

		test("descriptors and custom properties not checked", () -> {
			equals(check("@font-face { font-family: x; src: local(x) } .a { --x: anything(1) } @media (width > 1px) { .b { color: red } }"), []);
		});
	});
}
