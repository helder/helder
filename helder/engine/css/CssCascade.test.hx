package helder.engine.css;

import helder.core.Color;
import helder.core.css.Css;
import helder.core.css.CssColors;
import helder.core.css.CssValue;

import helder.engine.css.CssDisplay;
import helder.engine.css.CssKeywords;
import helder.engine.css.CssLength;
import helder.engine.css.CssProperty;
import helder.engine.css.CssSheet;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Gen;
import helder.tools.test.Test;

using Lambda;

// The cascade (Cascade 5) on helder.engine.dom's documents: origins and
// importance, the style attribute, layers, specificity and order, the
// CSS-wide keywords, inheritance, var(), @media, @supports, @import,
// pseudo-elements, hints, the at-rules' data, logical properties, the
// typed values and their sharing. Then properties: the result doesn't
// depend on the order sheets come in when their declarations' cascade
// order is the same, an unset inherited property is its parent's
// computed value, and equal groups of values are one object.
function tests() {
	describe("CssCascade", () -> {
		test("a theme's tokens: custom properties where no ancestor declares them; changed, its readers alone styled again", () -> {
			var s = styles('<div id=d><p id=a>a</p><p id=b>b</p></div><section id=own><p id=c>c</p></section>',
				"#a { color: var(--fg) } #d { background-color: var(--bg) } #b { color: blue } #own { --fg: green } #c { color: var(--fg) } @media (prefers-color-scheme: dark) { #b { color: white } }",
				{media: {type: "screen", width: 800, height: 600, scheme: "dark"}});
			function theme(m:Map<String, String>):Map<String, Array<CssValue>>
				return [for (k => v in m) k => Css.values(v)];
			equals(s.retheme(theme(["fg" => "#ff0000"])).length, 0);
			equals(text(s, "a", "color"), "rgb(255, 0, 0)");
			equals(text(s, "b", "color"), "rgb(255, 255, 255)");
			// (an ancestor's own declaration over the theme's)
			equals(text(s, "c", "color"), "rgb(0, 128, 0)");
			equals([for (el in s.retheme(theme(["fg" => "#00ff00"]))) el.id], ["a"]);
			s.forget([s.document.getElementById("a")]);
			equals(text(s, "a", "color"), "rgb(0, 255, 0)");
			// (the same value again: nothing to style)
			equals(s.retheme(theme(["fg" => "#00ff00"])).length, 0);
			// (a token read before the theme had one: given, its reader styled again)
			var d = s.computed(s.document.getElementById("d"));
			equals(d.text("background-color"), "rgba(0, 0, 0, 0)");
			equals([for (el in s.retheme(theme(["fg" => "#00ff00", "bg" => "#000"]))) el.id], ["d"]);
		});
		test("origins and importance", () -> {
			var ua = CssSheet.parse("p { color: red; margin-top: 1px !important } div { color: blue }", UserAgent);
			var user = CssSheet.parse("p { color: green; margin-left: 5px !important } div { color: yellow !important }", User);
			var s = styles('<p id=x>a</p><div id=y></div>', "p { color: purple !important; margin-top: 2px !important; margin-left: 6px !important } div { color: black !important }", {userAgent: ua, user: [user]});
			// (author important over author, user and UA normal; UA important over author important; user important over author important)
			equals(text(s, "x", "color"), "rgb(128, 0, 128)");
			equals(text(s, "x", "margin-top"), "1px");
			equals(text(s, "x", "margin-left"), "5px");
			equals(text(s, "y", "color"), "rgb(255, 255, 0)");
		});
		test("specificity, order, the style attribute", () -> {
			var s = styles('<p id=x class=c style="color: green; margin-top: 3px !important">a</p>', "#x { color: red; margin-top: 1px !important } .c { color: blue } p { color: black }");
			equals(text(s, "x", "color"), "rgb(0, 128, 0)");
			equals(text(s, "x", "margin-top"), "3px");
			var t = styles('<p id=x class="a b">a</p>', ".a { color: red } .b { color: blue } .a.b { margin-top: 1px } .b.a { margin-top: 2px }");
			equals(text(t, "x", "color"), "rgb(0, 0, 255)");
			equals(text(t, "x", "margin-top"), "2px");
			// (an author !important beats a style attribute's normal declaration)
			var u = styles('<p id=x style="color: green">a</p>', "p { color: red !important }");
			equals(text(u, "x", "color"), "rgb(255, 0, 0)");
		});
		test("layers", () -> {
			var s = styles('<p id=x>a</p>', "@layer b, a; @layer a { p { color: red; margin-top: 1px !important } } @layer b { #x { color: blue; margin-top: 2px !important } } p { color: green; margin-top: 3px !important }");
			// (normal: unlayered over the last layer over the first; important: the first layer over the rest)
			equals(text(s, "x", "color"), "rgb(0, 128, 0)");
			equals(text(s, "x", "margin-top"), "2px");
			var t = styles('<p id=x>a</p>', "@layer { p { color: red } } @layer { p { color: blue } }");
			equals(text(t, "x", "color"), "rgb(0, 0, 255)");
		});
		test("an element many rules match of one property: the best of them, what it reverts to under it", () -> {
			var rules = [for (i in 0...20) '${i % 3 == 0 ? "p.a" : "p"} { color: rgb($i, 0, 0); margin-left: ${i}px }'].join(" ");
			function look(css:String):String {
				var s = styles("<p id=x class=a></p>", '@layer b { $rules } $css');
				return text(s, "x", "color") + " " + text(s, "x", "margin-left");
			}
			equals(look(""), "rgb(18, 0, 0) 18px");
			equals(look("p { color: blue }"), "rgb(0, 0, 255) 18px");
			equals(look("p { color: blue } p.a { color: revert-layer }"), "rgb(18, 0, 0) 18px");
			equals(look("p { color: lime !important } p.a { color: blue }"), "rgb(0, 255, 0) 18px");
			equals(look("p { color: inherit }"), "rgb(0, 0, 0) 18px");
		});
		test("initial, inherit, unset, revert, revert-layer", () -> {
			var ua = CssSheet.parse("p { margin-top: 7px; color: gray }", UserAgent);
			var s = styles('<div id=d><p id=x>a</p></div>', "div { color: red; margin-top: 4px } p { color: initial; margin-top: revert } @layer a { p { margin-left: 9px } } p { margin-left: revert-layer; margin-bottom: inherit; padding-top: unset }", {userAgent: ua});
			equals(text(s, "x", "color"), "rgb(0, 0, 0)");
			equals(text(s, "x", "margin-top"), "7px");
			equals(text(s, "x", "margin-left"), "9px");
			equals(text(s, "x", "margin-bottom"), "0px");
			equals(text(s, "x", "padding-top"), "0px");
			var t = styles('<div id=d><p id=x>a</p></div>', "div { color: red } p { color: unset }", {userAgent: ua});
			equals(text(t, "x", "color"), "rgb(255, 0, 0)");
		});
		test("inheritance and em", () -> {
			var s = styles('<div id=d><p id=x><b id=b>a</b></p></div>', "div { color: red; font-size: 20px; padding-bottom: 10px } p { font-size: 1.5em; padding-top: 2em } b { width: 2em }");
			equals(text(s, "b", "color"), "rgb(255, 0, 0)");
			equals(text(s, "x", "padding-bottom"), "0px");
			equals(text(s, "x", "font-size"), "30px");
			equals(text(s, "x", "padding-top"), "60px");
			equals(text(s, "b", "width"), "60px");
			equals(text(s, "b", "font-size"), "30px");
		});
		test("var()", () -> {
			var s = styles('<div id=d style="--m: 3px; --c: blue"><p id=x>a</p><p id=y>b</p></div>',
				"p { margin: var(--m) 1px; color: var(--missing, var(--c)); --a: var(--b); --b: var(--a); padding-top: var(--a, 5px) } #y { color: var(--a); width: var(--nope) }");
			equals(text(s, "x", "margin"), "3px 1px");
			equals(text(s, "x", "color"), "rgb(0, 0, 255)");
			equals(text(s, "x", "--m"), "3px");
			// (a cycle: both invalid, so var(--a)'s fallback; a missing name without one: invalid at computed-value time, as unset)
			equals(text(s, "x", "--a"), "");
			equals(text(s, "x", "padding-top"), "5px");
			equals(text(s, "y", "color"), "rgb(0, 0, 0)");
			equals(text(s, "y", "width"), "auto");
		});
		test("@media, @supports, @import", () -> {
			var files = ["http://x/a.css" => "p { padding-right: 1px }", "http://x/c.css" => "p { margin-left: 2px }"];
			var s = styles('<p id=x>a</p>', "@import url(a.css) screen; @import 'c.css' print; @media print { p { color: red } } @media screen { p { color: blue } } @supports (display: grid) { p { padding-top: 1px } } @supports (display: nope) { p { padding-top: 2px } } @media (min-width: 500px) and (orientation: portrait) { p { padding-left: 3px } }",
				{load: url -> files.get(url), url: "http://x/page.html"});
			equals(text(s, "x", "padding-right"), "0px");
			equals(text(s, "x", "margin-left"), "2px");
			equals(text(s, "x", "color"), "rgb(255, 0, 0)");
			equals(text(s, "x", "padding-top"), "1px");
			equals(text(s, "x", "padding-left"), "3px");
		});
		test("widths without a style", () -> {
			// (Borders 4: a width under none or hidden is computed as it is; the used one is 0, layout's; inherit takes it)
			var s = styles('<div style="border-width: 7px"><p id=a>a</p><p id=b>b</p></div>',
				"p { border-width: 5px; outline-width: 4px } #b { border-top-width: inherit; border-top-style: solid }");
			equals(text(s, "a", "border-top-width"), "5px");
			equals(text(s, "a", "outline-width"), "4px");
			equals(text(s, "b", "border-top-width"), "7px");
			var t = styles('<p id=a>a</p>', "");
			equals(text(t, "a", "border-top-width"), "3px");
		});
		test("blockification", () -> {
			var s = styles('<span id=f>a</span><span id=p>b</span><div id=x style="display: inline-flex"><span id=i>c</span><b id=c style="display: contents"><i id=n>d</i></b><em id=t style="display: table-cell">e</em></div><div style="display: grid"><span id=g style="display: inline-table">f</span></div><span id=s style="display: inline list-item; float: left">g</span><span id=r style="position: relative">h</span>',
				"html { display: inline } #f { float: right; display: inline-block } #p { position: absolute; float: left } #x::before { content: 'x' }");
			equals(s.computed(s.document.documentElement).text("display"), "block");
			equals(text(s, "f", "display"), "block");
			equals(text(s, "p", "display"), "block");
			equals(text(s, "p", "float"), "none");
			equals(text(s, "x", "display"), "inline-flex");
			equals(text(s, "i", "display"), "block");
			equals(text(s, "c", "display"), "contents");
			equals(text(s, "n", "display"), "block");
			equals(text(s, "t", "display"), "block");
			equals(text(s, "g", "display"), "table");
			equals(text(s, "s", "display"), "list-item");
			equals(text(s, "r", "display"), "inline");
			equals(s.computed(s.document.getElementById("x"), "before").text("display"), "block");
			var t = styles('<p>a</p>', "html { display: contents }");
			equals(t.computed(t.document.documentElement).text("display"), "block");
		});
		test("larger, smaller, bolder, lighter", () -> {
			var s = styles('<div id=a><p id=b><i id=c>a</i></p></div><div style="font-size: 20px"><p id=d>b</p></div><div style="font-size: 9px"><p id=e>c</p></div><div style="font-size: 48px"><p id=f>d</p></div>',
				"#a { font-size: larger } #b { font-size: larger; width: 1em } #c { font-size: smaller } #d { font-size: larger } #e { font-size: smaller } #f { font-size: larger }");
			// (by 1.2, as Chromium's, not a step along the keyword table)
			equals(text(s, "a", "font-size"), "19.2px");
			equals(text(s, "b", "font-size"), "23.04px");
			equals(text(s, "b", "width"), "23.04px");
			equals(text(s, "c", "font-size"), "19.2px");
			equals(text(s, "d", "font-size"), "24px");
			equals(text(s, "e", "font-size"), "7.5px");
			equals(text(s, "f", "font-size"), "57.6px");
			var weights = [50 => ["400", "50"], 300 => ["400", "100"], 400 => ["700", "100"], 600 => ["900", "400"], 800 => ["900", "700"], 950 => ["950", "700"]];
			for (w => want in weights) {
				var t = styles('<div style="font-weight: $w"><b id=b>a</b><i id=l>b</i></div>', "#b { font-weight: bolder } #l { font-weight: lighter }");
				equals(text(t, "b", "font-weight"), want[0], 'bolder $w');
				equals(text(t, "l", "font-weight"), want[1], 'lighter $w');
			}
			var u = styles('<b id=b>a</b>', "#b { font-weight: bolder }");
			equals(text(u, "b", "font-weight"), "700");
		});
		test("lh, rlh, rem", () -> {
			var s = styles('<div id=d><p id=p>a</p><p id=c>b</p><p id=f>c</p><p id=n>d</p></div>',
				"html { line-height: 20px; font-size: 20px; margin-top: 1rem; padding-top: 1rlh } div { font-size: 10px; line-height: 1.5 } #p { margin-top: 2lh; margin-left: 1rlh; width: calc(1lh + 1px) } #c { line-height: 2lh } #f { font-size: 1lh } #n { line-height: normal; margin-top: 1lh; margin-left: 1rlh }");
			equals(text(s, "p", "margin-top"), "30px");
			equals(text(s, "p", "margin-left"), "20px");
			equals(text(s, "p", "width"), "16px");
			// (in line-height and font-size: the parent's)
			equals(text(s, "c", "line-height"), "30px");
			equals(text(s, "f", "font-size"), "15px");
			// (normal: the font's metrics, not known yet)
			equals(text(s, "n", "margin-top"), "1lh");
			equals(text(s, "n", "margin-left"), "20px");
			// (the root's rem and rlh: its own)
			equals(s.computed(s.document.documentElement).text("margin-top"), "20px");
			equals(s.computed(s.document.documentElement).text("padding-top"), "20px");
			var t = styles('<p>a</p>', "html { font-size: 2rem; line-height: 2rlh }");
			equals(t.computed(t.document.documentElement).text("font-size"), "32px");
			equals(t.computed(t.document.documentElement).text("line-height"), "2rlh");
		});
		test("logical properties", () -> {
			var s = styles('<div id=l><p id=a>a</p></div><div id=r dir=rtl><p id=b>b</p><p id=c style="direction: var(--d)">c</p></div>',
				"p { margin-inline-start: 5px; padding-inline: 1px 2px; inset-block-start: 3px; inline-size: 50%; border-inline-end: 2px solid red; --d: ltr } #a { margin-left: 7px } #b { margin-right: 9px; margin-inline-start: 4px }");
			// (ltr: start is left; a physical declaration after it, more specific, wins)
			equals(text(s, "a", "margin-left"), "7px");
			equals(text(s, "a", "padding-left"), "1px");
			equals(text(s, "a", "padding-right"), "2px");
			equals(text(s, "a", "top"), "3px");
			equals(text(s, "a", "width"), "50%");
			equals(text(s, "a", "border-right-width"), "2px");
			equals(text(s, "a", "margin-inline-start"), "7px");
			// (rtl, inherited: start is right; the logical one after the physical one in a rule wins)
			equals(text(s, "b", "margin-right"), "4px");
			equals(text(s, "b", "padding-right"), "1px");
			equals(text(s, "b", "border-left-width"), "2px");
			equals(text(s, "b", "margin-inline"), "4px 0px");
			// (direction from var(), then the mapping)
			equals(text(s, "c", "margin-left"), "5px");
		});
		test("relative colours of currentcolor: resolved when used, in color itself the inherited colour", () -> {
			var s = styles('<div id=d style="color: rgb(255, 0, 0)"><p id=p>a</p></div>', "p { color: rgb(from currentcolor calc(r / 2) g b); background-color: rgb(from currentcolor r g b / 0.5) }");
			var p = s.computed(s.document.getElementById("p"));
			equals(text(s, "p", "color"), "color(srgb 0.5 0 0)");
			equals(p.color(Color).r, 0.5);
			equals([p.color(BackgroundColor).r, p.color(BackgroundColor).a], [0.5, 0.5]);
		});
		test("typed values", () -> {
			var s = styles('<div id=d style="color: rgb(255, 0, 0); font: bold 20px/1.5 Georgia, serif"><p id=p>a</p><span id=s>b</span></div>',
				"p { position: absolute; width: 50%; margin-top: 2em; border-top: 3px solid; opacity: 0.5; z-index: 2; background: url(a.png) no-repeat, linear-gradient(red, blue); counter-reset: x 3 y; display: flex } p::before { content: 'a' counter(x, roman) attr(id) open-quote }");
			var p = s.computed(s.document.getElementById("p"));
			equals(p.position.position == Absolute, true);
			equals(p.length(Width).kind == Percent, true);
			equals(p.resolve(Width, 300), 150.0);
			equals(p.spacing.marginTop.value, 40.0);
			equals(p.px(BorderTopWidth), 3.0);
			equals(p.color(BorderTopColor).r, 1.0);
			equals(p.color(BorderTopColor).g, 0.0);
			equals(p.number(Opacity), 0.5);
			equals(p.position.zIndex, 2.0);
			equals(p.box.display.inner == Flex, true);
			equals(p.box.display.outer == Block, true);
			equals(p.font.fontWeight, 700.0);
			equals(p.fontSize(), 20.0);
			equals(p.lineHeight(), 30.0);
			equals(p.families().join(", "), "Georgia, serif");
			var layers = p.backgrounds();
			equals(layers.length, 2);
			equals(layers[0].repeat.join(" "), "no-repeat no-repeat");
			equals(layers[1].repeat.join(" "), "repeat repeat");
			equals([for (c in p.counters(CounterReset)) '${c.name} ${c.value}'].join(", "), "x 3, y 0");
			equals(Std.string(s.computed(s.document.getElementById("p"), "before").generated()), "[Text(a),Counter(x,roman),Attribute(id),Quote(open-quote)]");
			equals(s.computed(s.document.getElementById("s")).generated(), null);
		});
		test("impact", () -> {
			equals(CssProperties.impact(Width) == Layout, true);
			equals(CssProperties.impact(FontSize) == Text, true);
			equals(CssProperties.impact(LetterSpacing) == Text, true);
			equals(CssProperties.impact(Color) == Paint, true);
			equals(CssProperties.impact(BorderTopWidth) == Layout, true);
			equals(CssProperties.impact(BorderTopColor) == Paint, true);
			equals(CssProperties.impact(Opacity) == Composite, true);
			equals(CssProperties.impact(Translate) == Composite, true);
			equals(CssProperties.impact(Cursor) == None, true);
			// (a logical property's: its physical one's)
			equals(CssProperties.impact(MarginInlineStart) == Layout, true);
			equals(CssProperties.physical(MarginInlineStart, true) == MarginRight, true);
		});
		test("display before blockification", () -> {
			var s = styles('<span id=a style="position: absolute">a</span><span id=b style="float: left; display: inline-flex">b</span><div style="display: flex"><span id=c>c</span></div><span id=d>d</span><div id=e style="position: absolute">e</div><p id=f style="display: block; position: absolute">f</p>', "");
			function of(id:String)
				return s.computed(s.document.getElementById(id));
			var a = of("a"), b = of("b"), c = of("c"), d = of("d"), e = of("e"), f = of("f");
			equals(text(s, "a", "display"), "block");
			equals(a.originalDisplay.outer, Inline);
			equals(CssText.join(b.originalDisplay.terms, CssText.term), "inline-flex");
			equals(b.display.inner, Flex);
			equals(c.originalDisplay.outer, Inline);
			equals(c.display.outer, Block);
			// (nothing blockified, or blockified to itself: display)
			equals(d.originalDisplay == d.display, true);
			equals(e.originalDisplay == e.display, true);
			equals(a.originalDisplay.original == a.originalDisplay, true);
			// (block from inline and block declared: displays, groups and styles apart)
			equals(a.display == f.display, false);
			equals(a.box == f.box, false);
			equals(CssText.join(f.display.terms, CssText.term), "block");
			var root = styles('<p>a</p>', "html { display: contents }");
			var html = root.computed(root.document.documentElement);
			equals(CssText.join(html.display.terms, CssText.term), "block");
			equals(html.originalDisplay.outer, Contents);
		});
		test("whether a pseudo-element's rule matches", () -> {
			var s = styles('<p id=a class=x>a</p><p id=b>b</p><div id=c>c</div>', "p::first-letter { color: red } .x::before { content: 'x' }");
			function has(id:String, name:String)
				return s.hasPseudo(s.document.getElementById(id), name);
			equals(has("a", "first-letter"), true);
			equals(has("b", "first-letter"), true);
			equals(has("c", "first-letter"), false);
			equals(has("a", "before"), true);
			equals(has("b", "before"), false);
			// (a name no sheet has: none)
			equals(has("a", "first-line"), false);
			equals(has("a", "after"), false);
		});
		test("media queries see the medium, viewport units the first page's area", () -> {
			// (a 5in by 3in medium, as WPT's print tests have it; the page 10in square with 2in margins)
			var css = "@page { size: 10in; margin: 2in } div { width: 100vw; height: 50vh } @media (min-width: 4in) and (max-width: 5in) { div { color: green } }";
			var media:CssMedia.CssMediaContext = {type: "print", width: 480.0, height: 288.0, resolution: 1.0, color: 8};
			var s = styles('<div id=d></div>', css, {media: media});
			equals(text(s, "d", "color"), "rgb(0, 128, 0)");
			equals(text(s, "d", "width"), "576px");
			equals(text(s, "d", "height"), "288px");
			// (page-margin-001's: the page's own margins, 10px 20px 30px 40px, off its size: the UA's A4, WeasyPrint's)
			var m = styles('<div id=d></div>', "@page { margin: 10px 20px 30px 40px } div { width: 100vw; height: 100vh }", {media: media});
			equals(text(m, "d", "width"), "733.701px");
			equals(text(m, "d", "height"), "1082.52px");
			// (size: auto, the printer's: the print medium's page)
			var a = styles('<div id=d></div>', "@page { size: auto; margin: 0 } div { width: 100vw }", {media: media});
			equals(text(a, "d", "width"), "480px");
			// (the first page's, index 0, :first's margins, not the second's)
			var first = styles('<div id=d></div>', "@page { margin: 100px } @page :first { margin: 0 } div { width: 100vw }", {media: media});
			equals(text(first, "d", "width"), "793.701px");
			// (a viewport given, or a screen's: as it is)
			var g = styles('<div id=d></div>', css, {media: media, viewport: {width: 100, height: 40}});
			equals(text(g, "d", "width"), "100px");
			var screen = styles('<div id=d></div>', css, {media: {type: "screen", width: 300.0, height: 200.0, resolution: 1.0, color: 8}});
			equals(text(screen, "d", "width"), "300px");
		});
		test("attr() of a namespace prefix's attribute", () -> {
			var doc = Dom.parseXml('<html xmlns="http://www.w3.org/1999/xhtml" xmlns:c="urn:c"><style>@namespace c "urn:c"; @namespace C "urn:C"; p { background-color: attr(c|tint type(*), red); outline-color: attr(C|tint type(*), blue); color: attr(x|tint type(*), gray) }</style><p id="a" c:tint="green"/></html>');
			var s = CssCascade.styles(doc);
			equals(text(s, "a", "background-color"), "rgb(0, 128, 0)");
			equals(text(s, "a", "outline-color"), "rgb(0, 0, 255)");
			equals(text(s, "a", "color"), "rgb(128, 128, 128)");
		});

		test("color-mix(): specified as Color 5 writes it, computed in its space", () -> {
			var s = styles('<p id=a style="color: rgb(0 0 200); background-color: color-mix(in srgb, currentcolor, white); border-color: color-mix(in lch longer hue, lch(100 0 40deg) 25%, lch(100 0 60deg)); outline-color: color-mix(in srgb, red 60%, green, blue 50%)"></p>', "");
			var c = s.computed(s.document.getElementById("a"));
			equals(c.text("background-color"), "color(srgb 0.5 0.5 0.892157)");
			equals(c.text("border-top-color"), "lch(100 0 145)");
			equals(c.text("outline-color"), "color(srgb 0.545455 0 0.454545)");
			equals(CssColors.specified(CssColors.parse(Css.values("color-mix(in oklab, hsl(120deg 10% 20%) 25%, red)")[0])), "color-mix(rgb(46, 56, 46) 25%, red 75%)");
			equals(CssColors.parse(Css.values("color-mix(in srgb, red 150%, blue)")[0]), null);
		});

		test("color-mix() of currentcolor: computed as itself, used with each element's own colour", () -> {
			var mix = "color-mix(in srgb, currentcolor 50%, red)";
			var s = styles('<div id=p style="color: blue; border: 1px solid $mix; --c: $mix"><p id=c style="color: lime; border-top-color: inherit; background-color: var(--c)"></p></div>', "");
			inline function rgb(c:CssRgba):Array<Int>
				return [Math.round(c.r * 255), Math.round(c.g * 255), Math.round(c.b * 255)];
			var parent = s.computed(s.document.getElementById("p")), child = s.computed(s.document.getElementById("c"));
			equals(rgb(parent.color(BorderTopColor)), [128, 0, 128]);
			equals(rgb(child.color(BorderTopColor)), [128, 128, 0]);
			equals(rgb(child.color(BackgroundColor)), [128, 128, 0]);
			equals(child.text("border-top-color"), "color(srgb 0.5 0.5 0)");
		});

		test("@property: a registered custom property's syntax, inheritance and initial value", () -> {
			var css = "@property --len { syntax: '<length>'; inherits: false; initial-value: 10px } @property --c { syntax: '<color>'; inherits: true; initial-value: green } @property --bad { syntax: '<length>'; inherits: true; initial-value: 3em } @property --any { syntax: '*'; inherits: false }"
				+ " #a { font-size: 10px; --len: 2em; --c: 1px } #b { --len: red } #c { background-color: var(--c); margin-top: var(--len) } #d { --bad: 1px; --any: foo(){} }";
			var s = styles('<div id=a><p id=b></p><p id=c></p></div><p id=d></p>', css);
			equals(text(s, "a", "--len"), "20px");
			// (not inherited; one not of its syntax unset: its initial value)
			equals(text(s, "c", "--len"), "10px");
			equals(text(s, "b", "--len"), "10px");
			// (inherited, the parent's 1px invalid: the initial value)
			equals(text(s, "a", "--c"), "rgb(0, 128, 0)");
			equals(text(s, "c", "background-color"), "rgb(0, 128, 0)");
			equals(text(s, "c", "margin-top"), "10px");
			// (an initial value of the element's units: no rule, its value as written)
			equals(text(s, "d", "--bad"), "1px");
			equals(text(s, "d", "--any"), "foo(){}");
			equals(text(s, "a", "--any"), "");
		});

		test("palette-mix() as Fonts 4 serializes it", () -> {
			var s = styles('<p id=a style="font-palette: palette-mix(in oklab, 30% light, dark)"></p><p id=b style="font-palette: palette-mix(in hsl shorter hue, dark 50%, light, --foo)"></p><p id=c style="font-palette: palette-mix(in lch longer hue, dark calc(50%), light)"></p><p id=d style="font-palette: palette-mix(in srgb, dark 100%)"></p>', "");
			equals(text(s, "a", "font-palette"), "palette-mix(light 30%, dark 70%)");
			equals(text(s, "b", "font-palette"), "palette-mix(in hsl, dark 50%, light 25%, --foo 25%)");
			// (computed: its calc() resolved, then the two at 50% left out)
			equals(text(s, "c", "font-palette"), "palette-mix(in lch longer hue, dark, light)");
			equals(text(s, "d", "font-palette"), "palette-mix(in srgb, dark)");
		});
		test("the -helder- properties: parsed, computed, inherited", () -> {
			var s = styles('<div id=a><p id=b></p></div><p id=c></p><p id=d></p>',
				"#a { -helder-material: glass clear; -helder-material-tint: rgb(0 0 255 / 50%); -helder-material-spacing: 1em; -helder-scrollbar: overlay; -helder-backdrop: sidebar; text-overflow: -helder-middle }"
				+ "#c { -helder-material: glass; -helder-material-spacing: -1px; -helder-backdrop: mica; text-overflow: ellipsis -helder-middle }");
			equals(text(s, "a", "-helder-material"), "glass clear");
			equals(text(s, "a", "-helder-material-tint"), "rgba(0, 0, 255, 0.5)");
			equals(text(s, "a", "-helder-material-spacing"), "16px");
			equals(text(s, "a", "-helder-backdrop"), "sidebar");
			equals(text(s, "a", "text-overflow"), "-helder-middle");
			// (only the scrollbar inherits)
			equals(text(s, "b", "-helder-scrollbar"), "overlay");
			equals(text(s, "b", "-helder-material"), "none");
			equals(text(s, "b", "-helder-material-tint"), "rgba(0, 0, 0, 0)");
			equals(text(s, "b", "-helder-material-spacing"), "none");
			equals(text(s, "c", "-helder-material"), "glass");
			// (a negative spacing and a platform's name are invalid)
			equals(text(s, "c", "-helder-material-spacing"), "none");
			equals(text(s, "c", "-helder-backdrop"), "none");
			equals(text(s, "c", "text-overflow"), "ellipsis -helder-middle");
			equals(text(s, "d", "-helder-scrollbar"), "system");
		});
		test("values nested deeply kept apart", () -> {
			// (CssIntern's keys once were Std.string's, which elides deep nesting)
			var s = styles('<p id=a style="max-width: stretch(calc(0% + 100px))"></p><p id=b style="max-width: stretch(calc(10% + 50px))"></p>', "");
			equals(text(s, "a", "max-width"), "stretch(calc(0% + 100px))");
			equals(text(s, "b", "max-width"), "stretch(calc(10% + 50px))");
		});
		test("typed reads of values kept as terms", () -> {
			// (text-indent's grammar keeps it as terms: still a length to read, as the box lane does)
			var s = styles('<p id=p>a</p>', "p { text-indent: 2em; font-size: 10px; box-shadow-color: red }");
			var p = s.computed(s.document.getElementById("p"));
			equals(p.length(TextIndent).kind == Px, true);
			equals(p.length(TextIndent).value, 20.0);
			equals(p.resolve(TextIndent, 100), 20.0);
			equals(p.color(BoxShadowColor).r, 1.0);
		});
		test("typed reads by id don't allocate", () -> {
			var s = styles('<p id=p>a</p>', "p { width: 50%; position: absolute; color: red; opacity: 0.5; border-top: 2px solid; float: left }");
			var p = s.computed(s.document.getElementById("p"));
			var n = 0.0;
			// (once first: what a first read makes, lazily, isn't counted)
			function read() {
				n += p.length(Width).value + p.px(BorderTopWidth) + p.number(Opacity) + p.color(BorderTopColor).r;
				if (p.keyword(Position) == "absolute") n++;
				if (p.terms(Float).length == 1) n++;
				if (p.length(MarginInlineStart).kind == Px) n++;
			}
			read();
			var before = hxmc.GcStats.bytesAllocated();
			for (_ in 0...1000) read();
			var after = hxmc.GcStats.bytesAllocated();
			equals(after - before, 0.0, 'allocated ${after - before} bytes in 7,000 reads');
			equals(n > 0, true);
		});
		test("styles and groups shared", () -> {
			var s = styles('<div id=d><p id=a class=x>a</p><p id=b class=x>b</p><p id=c class=y>c</p></div>', ".x { margin-top: 1px } .y { margin-top: 2px } .y { color: red }");
			var a = s.computed(s.document.getElementById("a")), b = s.computed(s.document.getElementById("b")), c = s.computed(s.document.getElementById("c"));
			var d = s.computed(s.document.getElementById("d"));
			// (the same parent and cascade: one style; nothing inherited set: the parent's groups)
			equals(a == b, true);
			equals(a.font == d.font, true);
			equals(a.inheritedText == d.inheritedText, true);
			equals(c.inheritedText == d.inheritedText, false);
			equals(a.spacing == c.spacing, false);
			equals(a.border == c.border, true);
			equals(s.hits + s.shares >= 1, true);
		});
		test("pseudo-elements", () -> {
			var s = styles('<ul><li id=x>a</li></ul>', 'li::before { content: "> "; color: red } li::marker { color: blue } li { color: green }');
			var li = s.document.getElementById("x");
			equals(s.computed(li, "before").text("content"), "\"> \"");
			equals(s.computed(li, "before").text("color"), "rgb(255, 0, 0)");
			equals(s.computed(li, "marker").text("color"), "rgb(0, 0, 255)");
			equals(s.computed(li, "after").text("content"), "none");
			equals(s.computed(li, "marker").text("content"), "normal");
			equals(s.computed(li).text("content"), "normal");
			equals(s.computed(li).text("display"), "list-item");
		});
		test("layered custom properties: inheritance, shadowing, initial null, @property, and pseudo-element deltas", () -> {
			var cssText = ':root { --a: 10px; --b: 20px; --c: red; } '
				+ '@property --noninh { syntax: "<length>"; inherits: false; initial-value: 4px; } '
				+ '#p { --b: 30px; --noninh: 12px; } '
				+ '#c { --a: initial; --d: 5px; } '
				+ '#c::before { content: ""; --duration: 150ms; width: var(--b); height: var(--d); margin-left: var(--noninh); padding-top: var(--a, 7px); } '
				+ '#c::after { color: var(--c); }';
			var s = styles('<div id=p><span id=c>x</span></div>', cssText);
			var p = s.document.getElementById("p");
			var c = s.document.getElementById("c");
			var ps = s.computed(p);
			var cs = s.computed(c);
			var before = s.computed(c, "before");
			var after = s.computed(c, "after");
			equals(ps.text("--a"), "10px");
			equals(ps.text("--b"), "30px");
			equals(ps.text("--noninh"), "12px");
			// --a: initial shadows parent --a with guaranteed-invalid (null)
			equals(cs.customs.exists("--a"), true);
			equals(cs.customs.get("--a") == null, true);
			equals(cs.text("--a"), "");
			equals(cs.text("--b"), "30px");
			equals(cs.text("--noninh"), "4px");
			// ::before inherits --b, --d, --c, gets initial --noninh (4px), sees shadowed --a (fallback 7px), adds --duration
			equals(before.text("--duration"), "150ms");
			equals(before.text("width"), "30px");
			equals(before.text("height"), "5px");
			equals(before.text("margin-left"), "4px");
			equals(before.text("padding-top"), "7px");
			// ::after has no content declared, still computes color from inherited --c on demand
			equals(after.text("content"), "none");
			equals(after.text("color"), "rgb(255, 0, 0)");
			// keys() and keyValueIterator() yield each unique key once
			var seen = new Map<String, Int>();
			for (k => _ in before.customs) seen.set(k, (seen.get(k) ?? 0) + 1);
			for (k => count in seen) equals(count, 1, 'duplicate key $k');
			equals(seen.exists("--a"), true);
			equals(seen.exists("--b"), true);
			equals(seen.exists("--c"), true);
			equals(seen.exists("--d"), true);
			equals(seen.exists("--duration"), true);
			equals(seen.exists("--noninh"), true);
			// passesDown detects custom property differences accurately; ::after with no custom props shares parent's customs map
			equals(ps.passesDown(cs), true);
			equals(cs.passesDown(before), true);
			equals(cs.customs == after.customs, true);
		});
		test("the user agent's sheet and hints", () -> {
			var s = styles('<h1 id=h>a</h1><table><tr><td id=t bgcolor=red width=50>x</td></tr></table><p hidden id=p>a</p>', "");
			equals(text(s, "h", "font-size"), "32px");
			equals(text(s, "h", "display"), "block");
			equals(text(s, "p", "display"), "none");
			equals(text(s, "t", "background-color"), "rgba(0, 0, 0, 0)");
			var hinted = styles('<table><tr><td id=t bgcolor=red width=50>x</td></tr></table>', "td { width: 10px }", {hints: true});
			equals(text(hinted, "t", "background-color"), "rgb(255, 0, 0)");
			equals(text(hinted, "t", "width"), "10px");
			// (body's margins: its attributes', else 8px; an author's rule over both)
			var body = CssCascade.styles(Dom.parse('<!doctype html><body marginheight=3>'), {hints: true});
			equals(body.computed(body.document.body).text("margin"), "3px 8px");
			var zero = styles('<p>a</p>', "body { margin-top: 0 }", {hints: true});
			equals(zero.computed(zero.document.body).text("margin"), "0px 8px 8px");
			// (a hint written as CSS, an attribute selector's, under an author's rule of specificity zero)
			var star = styles('<table><tr><td id=t valign=bottom>x</td></tr></table>', "* { vertical-align: top }", {hints: true});
			equals(text(star, "t", "vertical-align"), "top");
			// (Cascade 5 §6.1 / §6.4.4: presentational hints sit at the start of the author origin, below all author @layers)
			var layeredBody = styles('<p>a</p>', "@layer base { body { margin: 0 } }", {hints: true});
			equals(layeredBody.computed(layeredBody.document.body).text("margin"), "0px");
			var layeredAttrs = styles('<body marginwidth=12 marginheight=14><p>a</p></body>', "@layer base { body { margin: 0 } }", {hints: true});
			equals(layeredAttrs.computed(layeredAttrs.document.body).text("margin"), "0px");
			var layeredTable = styles('<table><tr><td id=t bgcolor=red width=50 valign=bottom>x</td></tr></table><form id=f></form>',
				"@layer base { td { width: 10px; vertical-align: top } form { margin-block-end: 0 } }", {hints: true});
			equals(text(layeredTable, "t", "width"), "10px");
			equals(text(layeredTable, "t", "vertical-align"), "top");
			equals(text(layeredTable, "f", "margin-bottom"), "0px");
			// (presentational hints still beat UA defaults when no author rule sets the property)
			equals(text(layeredTable, "t", "background-color"), "rgb(255, 0, 0)");
			// (the body's margins are the user agent's: what revert goes back to too)
			var revertLayer = styles('<p>a</p>', "@layer base { body { margin-top: revert-layer; margin-bottom: revert } }", {hints: true});
			equals(revertLayer.computed(revertLayer.document.body).text("margin-top"), "8px");
			equals(revertLayer.computed(revertLayer.document.body).text("margin-bottom"), "8px");
		});
		test("revert-rule, a var()'s name in a var(), an empty custom property", () -> {
			var s = styles("<p id=x>a</p>", "p { color: green } #x { color: revert-rule; --e:; --n: --w; --w: 3px; width: var(var(--n)); height: var(--e) 4px }");
			equals(text(s, "x", "color"), "rgb(0, 128, 0)");
			equals(text(s, "x", "width"), "3px");
			equals(text(s, "x", "height"), "4px");
		});
		test("a URL made with attr() is invalid", () -> {
			var s = styles("<p id=x a='url(b.png)' b='c.png'>a</p>", "p { background-image: image-set(attr(b)); --u: attr(a type(*)) } #x { background-color: red; list-style-image: var(--u) }");
			equals(text(s, "x", "background-image"), "none");
			equals(text(s, "x", "list-style-image"), "none");
		});
		test("-webkit- aliases are their properties", () -> {
			var s = styles("<p id=x>a</p>", "p { -webkit-border-radius: 3px; -webkit-transform: none; -webkit-box-sizing: border-box; -webkit-animation: a 1s }");
			equals(text(s, "x", "border-top-left-radius"), "3px");
			equals(text(s, "x", "box-sizing"), "border-box");
			equals(text(s, "x", "animation-name"), "a");
		});
		test("@scope: a nested one relative, its end under its root, an adopted sheet's the document", () -> {
			var s = styles("<div id=a class='a b'><p id=p></p><div class=b><p id=q></p></div></div>",
				"@scope (.a) { @scope (> p) { :scope { width: 1px } } } @scope (.a) to (.b) { p { height: 2px } }");
			equals([for (id in ["p", "q"]) text(s, id, "width")], ["1px", "auto"]);
			equals([for (id in ["p", "q"]) text(s, id, "height")], ["2px", "auto"]);
			var doc = Dom.parse("<p id=p>");
			var own = CssCascade.styles(doc, {author: [CssSheet.parse("@scope { :scope p { width: 1px } > body { height: 1px } :scope { color: red } }", Author)]});
			equals(text(own, "p", "width"), "1px");
			equals(own.computed(doc.body).text("height"), "auto");
			equals(own.computed(doc.documentElement).text("color"), "rgb(0, 0, 0)");
		});
		test("a layer's name has no spaces; its @font-face before a higher one's", () -> {
			equals(CssSheet.layerNames(Css.values("a.b , c")), ["a.b", "c"]);
			equals(CssSheet.layerNames(Css.values("a . b")), null);
			var s = styles("", "@font-face { font-family: top } @layer a { @font-face { font-family: low } }");
			equals([for (f in s.fontFaces) StringTools.trim(Css.serialize(f.descriptors[0].value))], ["low", "top"]);
		});
		test("inline <style> cache does not retain elements across documents", () -> {
			CssCascade.clearInlineStyleCache();
			var countStatic = () -> {
				var n = 0;
				for (_ in @:privateAccess CssCascade.inlineStyleCache) n++;
				return n;
			};
			for (i in 0...70) {
				var doc = Dom.parse('<!doctype html><style>#a { margin-top: ${i}px }</style><div id=a>x</div>');
				var s = CssCascade.styles(doc);
				equals(text(s, "a", "margin-top"), '${i}px');
			}
			// (zero <style> Element references retained in global static inlineStyleCache)
			equals(countStatic(), 0);
			// (bounded text-hash cache stays within its cap and clearInlineStyleCache resets it)
			equals(@:privateAccess CssCascade.parsedInlineCacheCount <= 64, true);
			CssCascade.clearInlineStyleCache();
			equals(@:privateAccess CssCascade.parsedInlineCacheCount, 0);
		});
		test("at-rules' data", () -> {
			var s = styles('<p>a</p>', "@page :first { margin: 1in; size: A5; @top-center { content: 'x' } } @font-face { font-family: X; src: url(x.woff) } @counter-style thumbs { system: cyclic; symbols: '👍' }");
			var pages = s.pages.filter(p -> p.origin == Author);
			equals(pages.length, 1);
			equals(pages[0].selectors[0].pseudos, ["first"]);
			equals([for (d in pages[0].declarations) d.property].join(" "), "margin-top margin-right margin-bottom margin-left");
			equals(pages[0].descriptors[0].name, "size");
			equals(pages[0].margins.exists("top-center"), true);
			equals(s.fontFaces.length, 1);
			equals(s.counterStyles[0].name, "thumbs");
		});
		test("the result doesn't depend on the sheets' order, their cascade order the same", () -> property(RULES, rules -> {
			var doc = Dom.parse(DOC);
			var a = CssCascade.styles(doc, {author: [for (r in rules) CssSheet.parse(r, Author)]});
			var shuffled = rules.copy();
			shuffled.reverse();
			var b = CssCascade.styles(doc, {author: [for (r in shuffled) CssSheet.parse(r, Author)]});
			for (el in all(doc.documentElement)) for (p in PROPS) equals(b.computed(el).text(p), a.computed(el).text(p), '${el.localName} $p');
		}, {cases: 60}));
		test("equal groups of values are one object, and one object one set of values", () -> property(RULES, rules -> {
			var doc = Dom.parse(DOC);
			var s = CssCascade.styles(doc, {author: [for (r in rules) CssSheet.parse(r, Author)]});
			for (g in 0...CssGroups.COUNT) {
				var byValues = new Map<String, CssGroup>(), byObject = new Map<Int, String>();
				for (el in all(doc.documentElement)) for (pseudo in [null, "before"]) {
					var style = s.computed(el, pseudo);
					var group = @:privateAccess style.group(g);
					var key = [for (p in CssProperties.members[g]) CssIntern.key(group.terms(cast p))].join("|");
					if (byValues.exists(key)) equals(byValues[key] == group, true, '${CssProperties.groups[g]} made twice');
					byValues.set(key, group);
					if (byObject.exists(group.id)) equals(byObject[group.id], key, '${CssProperties.groups[g]} changed');
					byObject.set(group.id, key);
				}
			}
		}, {cases: 40}));
		test("an unset inherited property is its parent's computed value", () -> property(RULES, rules -> {
			var doc = Dom.parse(DOC);
			// (no user agent's sheet: what sets a property is the rules drawn)
			var s = CssCascade.styles(doc, {userAgent: CssSheet.parse("", UserAgent), author: [for (r in rules) CssSheet.parse(r, Author)]});
			for (el in all(doc.documentElement)) {
				var parent = el.parentElement;
				if (parent == null) continue;
				for (p in ["color", "font-size", "line-height", "text-align", "visibility", "letter-spacing"]) {
					var set = rules.exists(r -> r.indexOf('$p:') >= 0);
					if (!set) equals(s.computed(el).text(p), s.computed(parent).text(p), '${el.localName} $p');
				}
			}
		}, {cases: 60}));
	});
}

private final DOC = '<!doctype html><div class="a b" id=d><p class=a id=p><b class=b>x</b><i>y</i></p><ul><li class=b>z</li></ul></div>';
private final PROPS = ["color", "font-size", "margin-top", "padding-left", "width", "text-align", "border-top-width"];

// (rules each of its own specificity, :is() of a selector of that many
// classes, so no two tie: their order can't matter)
private final RULES:Gen<Array<String>> = c -> {
	var n = c.draw(int(1, 6));
	var used = new Map<Int, Bool>();
	[for (k in 0...n) {
		var spec = 0;
		do spec = c.draw(int(0, 30)) while (used.exists(spec));
		used.set(spec, true);
		var target = c.draw(pick(["div", "p", "b", "li", "*", ".a", ".b"]));
		var classes = [for (_ in 0...spec) ".q"].join("");
		var prop = c.draw(pick(["color: red", "color: blue", "font-size: 20px", "font-size: 1.5em", "margin-top: 2em", "padding-left: 3px", "width: 50%", "text-align: center",
			"border-top-width: thick", "font-size: inherit", "color: unset", "margin-top: initial"]));
		var important = c.draw(bool()) ? " !important" : "";
		'$target:not($classes.never-${k}x), $target:where(.zz) { $prop$important }';
	}];
}

private function all(root:Element):Array<Element> {
	var out = [root];
	for (k in 0...root.children.length) for (e in all(root.children.item(k))) out.push(e);
	return out;
}

private function styles(body:String, css:String, ?options:CssCascade.CssCascadeOptions):CssStyles {
	var doc = Dom.parse('<!doctype html><style>$css</style>$body');
	return CssCascade.styles(doc, options);
}

private function text(s:CssStyles, id:String, property:String):String
	return s.computed(s.document.getElementById(id)).text(property);
