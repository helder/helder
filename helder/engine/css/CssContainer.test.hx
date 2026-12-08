package helder.engine.css;

import helder.core.css.Css;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;

// @container rules against their query containers' laid-out sizes, and
// container units (Conditional 5).
function tests() {
	describe("CssContainer", () -> {
		test("a name and the axes its query reads", () -> {
			var c = CssContainer.parse(Css.values("card (width >= 400px)"));
			equals(c.name, "card");
			equals(c.axes, CssContainer.INLINE);
			equals(CssContainer.parse(Css.values("(height > 1px) and (orientation: portrait)")).name, null);
			equals(CssContainer.parse(Css.values("(block-size > 1px)")).axes, CssContainer.BLOCK);
			equals(CssContainer.parse(Css.values("not (aspect-ratio > 1)")).axes, CssContainer.INLINE | CssContainer.BLOCK);
		});
		test("container computes its longhands", () -> {
			var s = styles('.c { container: card / inline-size }', '<div class="c" id="a"></div>');
			equals(s.computed(byId(s, "a")).text("container-name"), "card");
			equals(s.computed(byId(s, "a")).text("container-type"), "inline-size");
			equals(s.computed(byId(s, "a")).containment().has(InlineSize), true);
		});
		test("rules match against the container's size", () -> {
			var s = styles('.c { container: card / inline-size } p, span { color: red }
				@container card (width >= 400px) { p { color: green } }
				@container (400px <= inline-size <= 800px) { span { color: blue } }
				@container other (width > 0px) { p { color: black } }', CARDS);
			s.sizeOf = sized(["a" => [500, 100], "b" => [300, 100]]);
			equals(color(s, "pa"), "rgb(0, 128, 0)");
			equals(color(s, "pb"), "rgb(255, 0, 0)");
			equals(color(s, "sa"), "rgb(0, 0, 255)");
			equals(color(s, "sb"), "rgb(255, 0, 0)");
		});
		test("a height query needs a size container", () -> {
			var s = styles('.c { container-type: inline-size } .d { container-type: size } p { color: red }
				@container (height > 50px) { p { color: green } }', '<div class="d" id="a"><div class="c" id="b"><p id="p"></p></div></div>');
			s.sizeOf = sized(["a" => [500, 100], "b" => [300, 10]]);
			equals(color(s, "p"), "rgb(0, 128, 0)");
		});
		test("not laid out yet: no match, then the readers to style again", () -> {
			var s = styles('.c { container-type: inline-size } p { color: red } @container (width > 400px) { p { color: green } }', CARDS);
			for (id in ["pa", "pb", "sa", "sb"]) color(s, id);
			equals(color(s, "pa"), "rgb(255, 0, 0)");
			equals(s.containers(), true);
			s.sizeOf = sized(["a" => [500, 100], "b" => [300, 100]]);
			var again = [for (el in s.requery()) el.id];
			again.sort(Reflect.compare);
			equals(again.join(" "), "pa pb");
			s.forget([byId(s, "pa")]);
			equals(color(s, "pa"), "rgb(0, 128, 0)");
			equals(s.requery().length, 0);
		});
		test("queries between commas, a var() and an attr() the container's", () -> {
			var s = styles('#a { --tone: dark; --is: dark } p, span { color: red } @container other (width > 0px), style(--tone: var(--is)) { p { color: green } }
				@container style(--tone: attr(id type(*), x)), style(--tone) { span { color: blue } }', CARDS);
			equals([for (id in ["pa", "sa", "pb", "sb"]) color(s, id)], ["rgb(0, 128, 0)", "rgb(0, 0, 255)", "rgb(255, 0, 0)", "rgb(255, 0, 0)"]);
		});
		test("style() asks the container's custom properties", () -> {
			var s = styles('#a { --tone: dark; --n: 3 } p, span { color: red } @container style(--tone: dark) { p { color: green } }
				@container style(--n > 2) and (not style(--tone: light)) { span { color: blue } }', CARDS);
			equals([for (id in ["pa", "sa", "pb", "sb"]) color(s, id)], ["rgb(0, 128, 0)", "rgb(0, 0, 255)", "rgb(255, 0, 0)", "rgb(255, 0, 0)"]);
		});
		test("a feature no container has: none asked", () -> {
			var s = styles('.c { container-type: inline-size } p { color: red } @container (width > 0px) or (color) { p { color: green } }', CARDS);
			s.sizeOf = sized(["a" => [500, 100], "b" => [300, 100]]);
			equals(color(s, "pa"), "rgb(255, 0, 0)");
			equals(CssMedia.containerRule(Css.values("screen and (width > 1px)")), false);
		});
		test("no container rules or units: nothing measured", () -> {
			var s = styles('.c { container-type: inline-size } p { color: red }', CARDS);
			equals(s.containers(), false);
			equals(color(s, "pa"), "rgb(255, 0, 0)");
		});
		test("container units read the nearest container of each axis", () -> {
			var s = styles('.c { container-type: inline-size } .d { container-type: size } p { width: 10cqw; height: 10cqh; margin-left: 10cqmin }',
				'<div class="d" id="a"><div class="c" id="b"><p id="p"></p></div></div>');
			s.sizeOf = sized(["a" => [800, 600], "b" => [300, 10]]);
			equals(s.computed(byId(s, "p")).text("width"), "30px");
			equals(s.computed(byId(s, "p")).text("height"), "60px");
			equals(s.computed(byId(s, "p")).text("margin-left"), "30px");
		});
		test("like elements in containers of other sizes style apart", () -> {
			var s = styles('.c { container-type: inline-size } p { font-size: 10cqi }', CARDS);
			s.sizeOf = sized(["a" => [500, 100], "b" => [300, 100]]);
			equals(s.computed(byId(s, "pa")).text("font-size"), "50px");
			equals(s.computed(byId(s, "pb")).text("font-size"), "30px");
		});
	});
}

private final CARDS = '<div class="c" id="a"><p id="pa"></p><span id="sa"></span></div><div class="c" id="b"><p id="pb"></p><span id="sb"></span></div>';

private function styles(css:String, body:String):CssStyles
	return CssCascade.styles(Dom.parse('<!doctype html><style>$css</style>$body'));

private function byId(s:CssStyles, id:String):Element
	return s.document.getElementById(id);

private function color(s:CssStyles, id:String):String
	return s.computed(byId(s, id)).text("color");

private function sized(sizes:Map<String, Array<Float>>):Element->Null<Array<Float>>
	return el -> sizes.get(el.id);
