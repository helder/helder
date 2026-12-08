package helder.engine.css;

import helder.engine.css.CssProperty;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// A registered custom property computes with its element's font size and line height, which may read it themselves
function tests() {
	describe("CssRegistered", () -> {
		test("read by line-height and font-size: computed, no cycle", () -> {
			var doc = Dom.parse('<!doctype html><style>@property --l { syntax: "<length>"; inherits: true; initial-value: 0px } @property --s { syntax: "<length>"; inherits: true; initial-value: 0px }'
				+ ' p { --l: 30px; --s: 20px; line-height: var(--l); font-size: var(--s) }</style><body><p id=a>a');
			var s = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600}}).computed(doc.getElementById("a"));
			equals(s.text("line-height"), "30px");
			equals(s.text("font-size"), "20px");
		});
		test("a colour's light-dark() is one of its two", () -> {
			var doc = Dom.parse('<!doctype html><style>@property --c { syntax: "<color>"; inherits: true; initial-value: red } p { color-scheme: dark; --c: light-dark(white, black) }</style><p id=a>');
			equals(CssCascade.styles(doc).computed(doc.getElementById("a")).text("--c"), "rgb(0, 0, 0)");
		});
	});
}
