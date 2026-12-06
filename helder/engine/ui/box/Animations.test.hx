package helder.engine.ui.box;

import helder.engine.dom.AnimationEvent;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.Clock;
import helder.engine.ui.ScreenContext;
import helder.tools.test.Test;

// CSS animations on a live view: running from the first style, what moves
// only opacity and transforms moved by the compositor alone (its layer in
// the paint order patched, nothing styled, laid out or ordered again),
// anything else restyled; fill-mode holding the last keyframe; events.
function tests() {
	describe("Animations", () -> {
		test("opacity fades in from the first frame, its layer alone, and stays", () -> on(() -> {
			var v = live('@keyframes in { from { opacity: 0 } to { opacity: 1 } } #a { animation: in 1s linear both }');
			var a = el(v, "a"), events = [];
			for (type in ["animationstart", "animationend"]) a.addEventListener(type, e -> events.push(e.type + " " + (cast e : AnimationEvent).animationName));
			// (shown from its first frame at 0: never a frame at 1 first)
			near(opacity(v, a), 0);
			at(0.25);
			v.update();
			equals(composited(v, a), true);
			var o = v.order, laid = v.layoutEpoch, s = layer(v, a);
			at(0.5);
			equals(v.update(), DocumentView.NOTHING);
			equals(v.order == o, true);
			near(o.alphas[s], 0.5);
			at(0.75);
			equals(v.update(), DocumentView.NOTHING);
			near(o.alphas[s], 0.75);
			equals(v.layoutEpoch, laid);
			assert(v.composited >= 2);
			at(1.5);
			v.update();
			at(1.6);
			v.update();
			equals(composited(v, a), false);
			near(opacity(v, a), 1);
			equals(events, ["animationstart in", "animationend in"]);
		}));
		test("fill-mode forwards keeps the last keyframe, none lets it go", () -> on(() -> {
			var v = live('@keyframes out { to { opacity: 0.25 } } #a { animation: out 1s forwards } #b { animation: out 1s }');
			at(2);
			v.update();
			at(2.1);
			v.update();
			near(opacity(v, el(v, "a")), 0.25);
			near(opacity(v, el(v, "b")), 1);
		}));
		test("a layout property restyles each tick, iterations alternate", () -> on(() -> {
			var v = live('@keyframes grow { from { width: 0 } to { width: 100px } } #a { animation: grow 1s linear 2 alternate }');
			var a = el(v, "a"), its = [];
			a.addEventListener("animationiteration", e -> its.push((cast e : AnimationEvent).elapsedTime));
			equals(width(v, a), 0);
			at(0.25);
			equals(v.update(), DocumentView.LAYOUT);
			near(width(v, a), 25);
			at(1.25);
			v.update();
			near(width(v, a), 75);
			at(1.3);
			v.update();
			equals(its, [1.0]);
			at(3);
			v.update();
			near(width(v, a), 50);
		}));
		test("a delay with backwards fill, paused, and a name taken away", () -> on(() -> {
			var v = live('@keyframes in { from { opacity: 0 } to { opacity: 0.5 } } #a { animation: in 1s linear 1s backwards } #b { animation: in 1s linear paused }');
			var a = el(v, "a"), cancels = 0;
			near(opacity(v, a), 0);
			near(opacity(v, el(v, "b")), 0);
			at(1.5);
			v.update();
			near(opacity(v, a), 0.25);
			near(opacity(v, el(v, "b")), 0);
			a.addEventListener("animationcancel", _ -> cancels++);
			a.setAttribute("style", "animation: none");
			v.update();
			near(opacity(v, a), 1);
			at(1.6);
			v.update();
			equals(cancels, 1);
		}));
		test("an inline svg's shape: its values and events, nothing styled or drawn again", () -> on(() -> {
			var v = live('@keyframes in { from { opacity: 0 } to { opacity: 1 } } #r { animation: in 1s linear 2 }', '<svg><rect id=r /></svg>');
			var r = el(v, "r"), o = v.order, events = [], changed = 0;
			for (type in ["animationstart", "animationiteration", "animationend"]) r.addEventListener(type, e -> events.push(e.type));
			v.restyleLater(r);
			v.update();
			v.onChange = _ -> changed++;
			o = v.order;
			for (t in [0.25, 0.5, 1.5]) {
				at(t);
				equals(v.update(), DocumentView.NOTHING);
				near(v.motion.shown(r).opacity, t % 1);
			}
			at(2.5);
			at(2.6);
			equals(v.update(), DocumentView.NOTHING);
			equals(v.motion.shown(r), null);
			equals(v.order == o, true);
			equals(changed, 0);
			equals(events, ["animationstart", "animationiteration", "animationend"]);
		}));
		test("no @keyframes of the name: nothing runs", () -> on(() -> {
			var v = live('#a { animation: missing 1s; opacity: 0.5 }');
			near(opacity(v, el(v, "a")), 0.5);
			at(0.5);
			equals(v.update(), DocumentView.NOTHING);
		}));
	});
}

// (the clock at t seconds from the test's start)
private function at(t:Float)
	Clock.tick(start + t);

private var start = 0.0;

// (f on a clock of its own, transitions and animations on)
private function on(f:Void->Void) {
	var was = DocumentView.motions;
	DocumentView.motions = v -> new Motions(v);
	try {
		new ScreenContext("animations").run(() -> {
			start = Clock.now;
			f();
		});
	} catch (e:haxe.Exception) {
		DocumentView.motions = was;
		throw e;
	}
	DocumentView.motions = was;
}

private function live(css:String, inside = ''):DocumentView {
	BoxPainter.useColours();
	var v = DocumentView.html(Dom.parse('<!doctype html><style>body { margin: 0 } div { width: 50px; height: 20px } $css</style><div id=a></div><div id=b></div>$inside'));
	v.layout(100, 50);
	v.watch();
	v.order;
	return v;
}

private function el(v:DocumentView, id:String):Element
	return v.document.getElementById(id);

private function opacity(v:DocumentView, el:Element):Float
	return v.boxesOf(el)[0].style.opacity;

private function width(v:DocumentView, el:Element):Float {
	var k = v.fragmentOf(v.boxesOf(el)[0]);
	return k < 0 ? Math.NaN : v.fragments.width(k);
}

// (the layer state of el's box in v's order, -1: none)
private function layer(v:DocumentView, el:Element):Int {
	var o = v.order, b = v.boxesOf(el)[0];
	for (s in 1...o.parents.length) if (o.kinds[s] == PaintOrder.LAYER && v.fragments.box(o.layerFragment[s]) == b) return s;
	return -1;
}

private function composited(v:DocumentView, el:Element):Bool
	return v.boxesOf(el)[0].flags & Box.COMPOSITED != 0;

private function near(a:Float, b:Float)
	equals(Math.abs(a - b) < 1e-6, true);
