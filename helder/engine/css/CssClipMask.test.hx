package helder.engine.css;

import helder.engine.dom.Dom;
import helder.tools.test.Test;

// clip-path's shapes and masks' lists: what parses, how it is written and
// computed, between two shapes, mask's shorthand, WebKit's names.
function tests() {
	describe("CssClipMask", () -> {
		test("shapes as specified, in their shortest form", () -> {
			equals(written("none"), "none");
			equals(written("inset(1px 2px 1px 2px round 0)"), "inset(1px 2px)");
			equals(written("inset(10% round 4px 4px / 8px)"), "inset(10% round 4px / 8px)");
			equals(written("circle(closest-side at left)"), "circle(at left center)");
			equals(written("circle(farthest-side)"), "circle(farthest-side)");
			equals(written("ellipse(1px)"), "ellipse(1px)");
			equals(written("ellipse(10px 20% at 1px 2px)"), "ellipse(10px 20% at 1px 2px)");
			equals(written("polygon(nonzero, 0 0, 100% 0, 50% 100%)"), "polygon(0px 0px, 100% 0px, 50% 100%)");
			equals(written("polygon(evenodd, 0 0, 1px 1px)"), "polygon(evenodd, 0px 0px, 1px 1px)");
			equals(written("xywh(1px 2px 3px 4px round 5px)"), "xywh(1px 2px 3px 4px round 5px)");
			equals(written("rect(1px auto 10% 0)"), "rect(1px auto 10% 0px)");
			equals(written("border-box circle(1px)"), "circle(1px)");
			equals(written("content-box circle(1px)"), "circle(1px) content-box");
			equals(written("padding-box"), "padding-box");
		});
		test("not shapes, or not drawn", () -> {
			for (v in ["circle(1px 2px)", "circle(-1px)", "ellipse(1px 2px 3px)", "polygon()", "xywh(0 0 -1px 1px)", "inset()", "url(#a)", "path('M0 0')", "inset(1px) none"])
				equals(CssValues.parse("clip-path", v), null);
		});
		test("computed: rect() and xywh() as inset(), lengths in px", () -> {
			equals(computed("clip-path: rect(0 100% 100% 0)", "clip-path"), "inset(0px 0% 0% 0px)");
			equals(computed("clip-path: rect(auto auto auto auto round 3px)", "clip-path"), "inset(0% round 3px)");
			equals(computed("clip-path: xywh(10% 20% 30% 40%)", "clip-path"), "inset(20% 60% 40% 10%)");
			equals(computed("clip-path: rect(1px 20px 30px 4px)", "clip-path"), "inset(1px calc(100% - 20px) calc(100% - 30px) 4px)");
			equals(computed("font-size: 10px; clip-path: circle(2em at right 1em top 0)", "clip-path"), "circle(20px at calc(100% - 10px) 0px)");
		});
		test("between two shapes of a kind", () -> {
			equals(between("inset(0px)", "inset(10px 20px round 8px)"), "inset(5px 10px round 4px)");
			equals(between("circle(0px)", "circle(100px at 0% 0%)"), "circle(50px at 25% 25%)");
			equals(between("polygon(0px 0px, 10px 0px)", "polygon(0px 10px, 20px 0px)"), "polygon(0px 5px, 15px 0px)");
			equals(between("polygon(0px 0px)", "polygon(0px 0px, 1px 1px)"), null);
			equals(between("inset(0px)", "circle(1px)"), null);
			equals(between("none", "circle(1px)"), null);
		});
		test("mask, its longhands and back", () -> {
			var m = "mask: url(a.png) center / 10px no-repeat content-box exclude luminance, linear-gradient(red, transparent) padding-box no-clip";
			equals(computed(m, "mask-size"), "10px auto, auto");
			equals(computed(m, "mask-position"), "50% 50%, 0% 0%");
			equals(computed(m, "mask-position-x"), "50%, 0%");
			equals(computed(m, "mask-repeat"), "no-repeat, repeat");
			equals(computed(m, "mask-origin"), "content-box, padding-box");
			equals(computed(m, "mask-clip"), "content-box, no-clip");
			equals(computed(m, "mask-composite"), "exclude, add");
			equals(computed(m, "mask-mode"), "luminance, match-source");
			equals(computed("mask: none", "mask"), "none");
			equals(computed("mask: linear-gradient(red, blue) 0 0 / cover padding-box content-box", "mask"),
				"linear-gradient(rgb(255, 0, 0), rgb(0, 0, 255)) 0px 0px / cover padding-box content-box");
			equals(computed("mask: linear-gradient(red, blue) no-clip", "mask"), "linear-gradient(rgb(255, 0, 0), rgb(0, 0, 255)) no-clip");
			equals(computed("mask-size: 10px; mask: none", "mask-size"), "auto");
		});
		test("WebKit's names and operators", () -> {
			equals(computed("-webkit-mask: linear-gradient(red, blue) center", "mask-position"), "50% 50%");
			equals(computed("-webkit-mask-image: none; -webkit-mask-size: 1px 2px", "mask-size"), "1px 2px");
			equals(computed("-webkit-mask-position-x: right", "mask-position-x"), "100%");
			equals(computed("-webkit-mask-composite: xor, source-in", "mask-composite"), "exclude, intersect");
			equals(computed("-webkit-clip-path: circle(1px)", "clip-path"), "circle(1px)");
			equals(CssValues.parse("mask-composite", "xor"), null);
		});
	});
}

private function written(v:String):String
	return CssValues.serialize("clip-path", CssValues.parse("clip-path", v));

private function computed(css:String, property:String):String {
	var d = Dom.parse('<!doctype html><p id=a style="$css">');
	return CssCascade.styles(d, {}).computed(d.getElementById("a")).text(property);
}

private function between(a:String, b:String):Null<String> {
	inline function terms(v:String)
		return switch CssValues.parse("clip-path", v) {
			case Terms(t): CssComputed.terms("clip-path", t, CssValues.DEFAULT);
			case _: [];
		}
	var t = CssInterpolate.values(ClipPath, terms(a), terms(b), 0.5);
	return t == null ? null : CssText.join(t, CssText.term);
}
