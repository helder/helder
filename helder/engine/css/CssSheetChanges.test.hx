package helder.engine.css;

import helder.engine.css.CssProperty;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// A sheet that comes later (a <style> put in): what its rules match styled again where that is all it changes
function tests() {
	describe("CssStyles.updateSheets", () -> {
		function changed(first:String, then:String, before = false):String {
			var doc = Dom.parse('<!doctype html><style>$first</style><body><p id=a class=x>a<p id=b>b');
			var s = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600}});
			for (id in ["a", "b"]) s.computed(doc.getElementById(id));
			var style = doc.createElement("style");
			style.textContent = then;
			if (before) doc.head.insertBefore(style, doc.head.firstChild) else doc.head.appendChild(style);
			doc.bumpSheets();
			var els = s.updateSheets();
			if (els == null) return "-1 ";
			s.forget(els);
			var c = s.computed(doc.getElementById("a")).color(Color);
			return els.length + " " + [c.r, c.g, c.b].map(v -> Math.round(v * 255)).join(" ");
		}
		var known = "@layer one, two; @property --p { syntax: '*'; inherits: true } @layer two { .x { color: red } }";

		test("layers known and properties registered already: the matched elements alone", () -> {
			equals(changed(known, "@layer one, two; @property --p { syntax: '*'; inherits: true } @layer one { .x { color: blue } }"), "1 255 0 0");
			equals(changed(known, "@layer two { .x { color: blue } }"), "1 0 0 255");
		});

		test("a new layer is after the others; layers in another order, a new property: the whole cascade", () -> {
			equals(changed(known, "@layer three { .x { color: blue } }"), "1 0 0 255");
			equals(changed(known, "@layer two, one;", true), "-1 ");
			equals(changed(known, "@property --q { syntax: '*'; inherits: false }"), "-1 ");
		});
	});
}
