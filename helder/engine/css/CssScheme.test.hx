package helder.engine.css;

import helder.engine.css.CssProperty;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// color-scheme, and what computes by it: light-dark(), the system colours, the text's initial colour
function tests() {
	describe("CssScheme", () -> {
		function styles(css:String, body:String, scheme = "light", head = ""):String->CssStyle {
			var doc = Dom.parse('<!doctype html>$head<style>$css</style><body>$body');
			var s = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600, scheme: scheme}});
			return q -> s.computed(q.charAt(0) == "#" ? doc.getElementById(q.substr(1)) : doc.getElementsByTagName(q).item(0));
		}
		function rgb(s:CssStyle, p:CssProperty):String {
			var c = s.color(p);
			return [c.r, c.g, c.b].map(v -> Math.round(v * 255)).join(" ");
		}

		test("light-dark() in border leaves its width", () -> {
			equals(styles("p { border: 1px solid light-dark(red, blue) }", "<p>")("p").px(BorderTopWidth), 1.0);
		});
		test("light-dark() is the element's scheme's, through var() and in other functions", () -> {
			var css = ":root { color-scheme: light dark; --c: light-dark(#010203, #040506) } p { color: light-dark(red, blue); background-color: var(--c) }"
				+ " .d { color-scheme: dark } .l { color-scheme: light } i { color: color-mix(in srgb, light-dark(red, blue) 100%, lime) }";
			var body = "<p id=a></p><div class=d><p id=b></p><i></i></div><div class=l><p id=c></p></div>";
			for (scheme in ["light", "dark"]) {
				var of = styles(css, body, scheme), dark = scheme == "dark";
				equals(rgb(of("#a"), Color), dark ? "0 0 255" : "255 0 0");
				equals(rgb(of("#a"), BackgroundColor), dark ? "4 5 6" : "1 2 3");
				equals(rgb(of("#b"), Color), "0 0 255");
				equals(rgb(of("#b"), BackgroundColor), "4 5 6");
				equals(rgb(of("i"), Color), "0 0 255");
				equals(rgb(of("#c"), Color), "255 0 0");
			}
		});

		test("normal is light, or the page's meta's; a dark page's text white", () -> {
			equals(rgb(styles("", "", "dark")("body"), Color), "0 0 0");
			equals(styles("", "", "dark")("html").dark(), false);
			var meta = "<meta name=color-scheme content='light dark'>";
			equals(rgb(styles("", "", "dark", meta)("body"), Color), "255 255 255");
			equals(rgb(styles("", "", "light", meta)("body"), Color), "0 0 0");
			equals(rgb(styles(":root { color-scheme: dark } p { background-color: canvas }", "<p>")("p"), BackgroundColor), "18 18 18");
		});
	});
}
