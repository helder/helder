package helder.engine.css;

import helder.core.css.Css;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// CSS Nesting, @scope, nested layers and var()'s cycles, as elements take them
function tests() {
	function nested(css:String, parent:String)
		return [for (s in CssNesting.nested(CssNesting.parse(Css.values(css)), CssSelector.parse(parent))) s.toString()].join(", ");
	function color(css:String, html:String, id = "t"):String {
		var doc = Dom.parse('<style>$css</style>$html');
		return CssCascade.styles(doc).computed(doc.getElementById(id)).text("color");
	}

	describe("CssNesting", () -> {
		test("what a nested selector means", () -> {
			equals(nested("&:hover, .icon, > b", ".card"), ".card:hover, .card .icon, .card > b");
			equals(nested(".dark &", ".card"), ".dark :is(.card)");
			equals(nested("& p", ".a .b, #c"), ".a .b p, #c p");
			equals(CssNesting.parse(Css.values("&div")), null);
		});
		test("the list's specificity, whichever matched", () -> {
			var s = CssNesting.nested(CssNesting.parse(Css.values("& p")), CssSelector.parse(".a, #c"));
			equals([for (x in s) x.specificity.toString()], ["(1, 0, 1)", "(1, 0, 1)"]);
		});
		test("nested rules and the declarations after them, in order", () -> {
			equals(color('.a { color: red; .b { color: green } }', '<div class="a"><p class="b" id="t"></p></div>'), "rgb(0, 128, 0)");
			equals(color('.a { & { color: red } color: green }', '<p class="a" id="t"></p>'), "rgb(0, 128, 0)");
			equals(color('.a { @media all { color: green; &.b { color: blue } } }', '<p class="a b" id="t"></p>'), "rgb(0, 0, 255)");
		});
	});

	describe("@scope", () -> {
		final html = '<div class="a"><p id="t"></p><div class="end"><p id="u"></p></div></div>';
		test("its root's descendants, down to its end", () -> {
			var css = 'p { color: red } @scope (.a) to (.end) { p { color: green } }';
			equals(color(css, html), "rgb(0, 128, 0)");
			equals(color(css, html, "u"), "rgb(255, 0, 0)");
		});
		test("the nearest root's over a later rule's", () -> {
			var css = '@scope (.dark) { p { color: white } } @scope (.light) { p { color: black } }';
			equals(color(css, '<div class="light"><div class="dark"><p id="t"></p></div></div>'), "rgb(255, 255, 255)");
		});
		test("none but a <style>'s parent", () -> {
			equals(color("", '<div><style>@scope { p { color: green } }</style><p id="t"></p></div><p id="u"></p>'), "rgb(0, 128, 0)");
			equals(color("", '<div><style>@scope { p { color: green } }</style><p id="t"></p></div><p id="u"></p>', "u"), "rgb(0, 0, 0)");
		});
	});

	describe("cascade layers", () -> {
		test("a layer's own rules over those of the layers in it", () -> {
			equals(color('@layer a { p { color: green } @layer b { p { color: red } } }', '<p id="t"></p>'), "rgb(0, 128, 0)");
			equals(color('@layer { p { color: red } }</style><style>@layer { p { color: green } }', '<p id="t"></p>'), "rgb(0, 128, 0)");
		});
	});

	describe("var()", () -> {
		test("a cycle's fallback outside it", () -> {
			equals(color('p { --a: var(--b); --b: var(--a); --c: var(--b, green); color: var(--c) }', '<p id="t"></p>'), "rgb(0, 128, 0)");
		});
		test("values that double each other end", () -> {
			var css = '--v0: a;' + [for (i in 0...40) '--v${i + 1}: var(--v$i) var(--v$i);'].join("");
			equals(color('p { $css color: var(--v40, green) }', '<p id="t"></p>'), "rgb(0, 128, 0)");
		});
	});
}
