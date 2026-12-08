package helder.engine.css;

import helder.engine.css.CssAnimation.CssAnimationTiming;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;

// The animations a style names, their timing over time and their keyframes'
// values (Animations 1, Web Animations 1 §4).
function tests() {
	describe("CssAnimation", () -> {
		test("the shorthand's parts, the first time its duration", () -> {
			var a = timings('animation: fade 2s ease-in 1s infinite alternate both paused')[0];
			equals(a.name, "fade");
			equals(a.duration, 2);
			equals(a.delay, 1);
			equals(a.iterations, Math.POSITIVE_INFINITY);
			equals(a.direction, "alternate");
			equals(a.fill, "both");
			equals(a.paused, true);
			equals(a.easing.at(0.5) < 0.5, true);
			var b = timings('animation: spin 500ms')[0];
			equals(b.name, "spin");
			equals(b.duration, 0.5);
			equals(b.delay, 0);
			equals(b.iterations, 1);
			equals(b.fill, "none");
		});
		test("longhands, lists repeated, none left out", () -> {
			var t = timings('animation-name: a, none, b; animation-duration: 1s, 2s; animation-iteration-count: 3');
			equals([for (x in t) '${x.name} ${x.duration} ${x.iterations}'].join(", "), "a 1 3, b 1 3");
			equals(timings('animation: none').length, 0);
			equals(timings('color: red').length, 0);
		});
		test("the shorthand written back", () -> {
			equals(written('animation: fade 2s ease-in 1s infinite alternate both paused', "animation"), "2s ease-in 1s infinite alternate both paused fade");
			equals(written('animation: spin 1s linear infinite', "animation"), "1s linear infinite spin");
			// (a name that is another part's keyword: that part first)
			equals(written('animation: ease ease', "animation"), "ease ease");
			equals(written('animation: none forwards', "animation"), "none forwards");
		});
		test("a step taken at its keyframe, a font size the rest is relative to, !important over both", () -> {
			equals(values("@keyframes a { 0% { width: 10px; animation-timing-function: steps(2, start) } to { width: 20px } }", "", "a", 0).get(Width), "15px");
			var css = "@keyframes a { from { font-size: 10px; color: red } to { font-size: 20px; color: red } } p { color: blue !important }";
			var doc = Dom.parse('<!doctype html><style>$css</style><p style="width: 1em">');
			var s = CssCascade.styles(doc), p:Element = cast doc.getElementsByTagName("p").item(0), base = s.computed(p), out = new Map<Int, Array<CssTerm>>();
			CssAnimation.apply(s.keyframed(p, "a", base), base, 0.5, CssEasing.LINEAR, out);
			equals(base.with(out).text("width"), "15px");
			equals(base.with(out).text("color"), "rgb(0, 0, 255)");
		});
		test("a higher layer's @keyframes over a later one's; revert-layer in a keyframe", () -> {
			equals(values("@layer a, b; @layer b { @keyframes k { from { width: 1px } } } @layer a { @keyframes k { from { width: 2px } } }", "", "k", 0).get(Width), "1px");
			equals(values("@keyframes k { from { width: revert-layer } to { width: 0 } }", "width: 7px", "k", 0).get(Width), "7px");
		});
		test("phases, iterations and directions", () -> {
			var a = timing({duration: 2, delay: 1, iterations: 2, direction: "normal", fill: "none"});
			equals(CssAnimation.phase(a, 0.5), CssAnimation.BEFORE);
			equals(CssAnimation.progress(a, 0.5), null);
			equals(CssAnimation.progress(a, 2), 0.5);
			equals(CssAnimation.iteration(a, 3.5), 1);
			equals(CssAnimation.progress(a, 3.5), 0.25);
			equals(CssAnimation.phase(a, 5), CssAnimation.AFTER);
			equals(CssAnimation.progress(a, 5), null);
			var r = timing({duration: 2, delay: 0, iterations: 2, direction: "alternate", fill: "none"});
			equals(CssAnimation.progress(r, 0.5), 0.25);
			equals(CssAnimation.progress(r, 2.5), 0.75);
			equals(CssAnimation.progress(timing({duration: 2, delay: 0, iterations: 1, direction: "reverse", fill: "none"}), 0.5), 0.75);
			equals(CssAnimation.progress(timing({duration: 2, delay: 0, iterations: 2, direction: "alternate-reverse", fill: "none"}), 0.5), 0.75);
		});
		test("fill holds it before and after", () -> {
			var f = timing({duration: 1, delay: 1, iterations: 1, direction: "normal", fill: "forwards"});
			equals(CssAnimation.progress(f, 0), null);
			equals(CssAnimation.progress(f, 9), 1);
			var b = timing({duration: 1, delay: 1, iterations: 1.5, direction: "normal", fill: "both"});
			equals(CssAnimation.progress(b, 0), 0);
			equals(CssAnimation.progress(b, 9), 0.5);
			var r = timing({duration: 1, delay: 0, iterations: 2, direction: "alternate", fill: "forwards"});
			equals(CssAnimation.progress(r, 9), 0);
			var z = timing({duration: 0, delay: 0, iterations: 1, direction: "normal", fill: "forwards"});
			equals(CssAnimation.phase(z, 0), CssAnimation.AFTER);
			equals(CssAnimation.progress(z, 0), 1);
		});
		test("keyframes computed and interpolated", () -> {
			var v = values('@keyframes fade { from { opacity: 0 } to { opacity: 1 } }', 'opacity: 1', "fade", 0.25);
			equals(v.get(Opacity), "0.25");
			var w = values('@keyframes grow { 50% { width: 100px } }', 'width: 20px', "grow", 0.25);
			equals(w.get(Width), "60px");
			var w2 = values('@keyframes grow { 50% { width: 100px } }', 'width: 20px', "grow", 0.75);
			equals(w2.get(Width), "60px");
			var e = values('@keyframes em { to { margin-left: 2em } }', 'font-size: 10px', "em", 1);
			equals(e.get(MarginLeft), "20px");
		});
		test("a keyframe's own easing, offsets written twice, the last rule of a name", () -> {
			var v = values('@keyframes s { from { opacity: 0; animation-timing-function: steps(2) } to { opacity: 1 } }', '', "s", 0.4);
			equals(v.get(Opacity), "0");
			var d = values('@keyframes d { 0%, 100% { opacity: 0.5 } 50% { opacity: 0 } 50% { opacity: 1 } }', '', "d", 0.5);
			equals(d.get(Opacity), "1");
			var l = values('@keyframes x { to { opacity: 0 } } @keyframes x { to { opacity: 0.5 } }', 'opacity: 1', "x", 1);
			equals(l.get(Opacity), "0.5");
			equals(keyframed('', '', "missing") == null, true);
		});
		test("discrete properties flip halfway", () -> {
			var v = values('@keyframes f { from { visibility: hidden; float: left } to { visibility: visible; float: right } }', '', "f", 0.4);
			equals(v.get(Float), "left");
			equals(values('@keyframes f { from { float: left } to { float: right } }', '', "f", 0.6).get(Float), "right");
		});
		test("only opacity and transforms: the compositor's", () -> {
			equals(CssAnimation.composited(keyframed('@keyframes a { to { opacity: 0; transform: scale(2) } }', '', "a")), true);
			equals(CssAnimation.composited(keyframed('@keyframes a { to { opacity: 0; width: 10px } }', '', "a")), false);
		});
	});
}

private function timings(style:String):Array<CssAnimationTiming> {
	var doc = Dom.parse('<!doctype html><p style="$style"></p>');
	return CssAnimation.of(CssCascade.styles(doc).computed(cast doc.getElementsByTagName("p").item(0)));
}

private function written(style:String, property:String):String {
	var doc = Dom.parse('<!doctype html><p style="$style"></p>');
	return CssCascade.styles(doc).computed(cast doc.getElementsByTagName("p").item(0)).text(property);
}

private function timing(t:{duration:Float, delay:Float, iterations:Float, direction:String, fill:String}):CssAnimationTiming
	return {
		name: "a",
		duration: t.duration,
		auto: false,
		delay: t.delay,
		iterations: t.iterations,
		direction: t.direction,
		fill: t.fill,
		paused: false,
		easing: CssEasing.LINEAR,
		composite: "replace",
		timeline: null,
		start: [],
		end: []
	};

private function keyframed(css:String, style:String, name:String):Null<CssAnimation.CssAnimationFrames> {
	var doc = Dom.parse('<!doctype html><style>$css</style><p style="$style"></p>');
	var s = CssCascade.styles(doc), p:Element = cast doc.getElementsByTagName("p").item(0);
	return s.keyframed(p, name, s.computed(p));
}

// (the keyframes' values at a progress, linear, written by property)
private function values(css:String, style:String, name:String, progress:Float):Map<CssProperty, String> {
	var doc = Dom.parse('<!doctype html><style>$css</style><p style="$style"></p>');
	var s = CssCascade.styles(doc), p:Element = cast doc.getElementsByTagName("p").item(0);
	var base = s.computed(p), out = new Map<Int, Array<CssTerm>>();
	CssAnimation.apply(s.keyframed(p, name, base), base, progress, CssEasing.LINEAR, out);
	var shown = base.with(out);
	return [for (k in out.keys()) (cast k : CssProperty) => shown.written(cast k)];
}
