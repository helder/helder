package helder.engine.ui.box;

import haxe.io.Bytes;
import helder.engine.canvas.Canvas;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.TransitionEvent;
import helder.engine.ui.Clock;
import helder.engine.ui.ScreenContext;
import helder.tools.test.Test;

// CSS transitions on a live view: what runs only opacity and transforms
// moves its layer in the paint order in place each tick (a composited box's,
// DocumentView.composite), nothing styled, laid out or ordered again; its
// layer made as it starts and let go as it ends. Anything else restyles.
function tests() {
	describe("Transitions", () -> {
		test("opacity eases its layer alone, there and back", () -> on(() -> {
			var v = live('<style>#a { transition: opacity 1s linear } #a.f { opacity: 0.5 }</style><div id=a></div>');
			var a = el(v, "a"), ends = [];
			a.addEventListener("transitionend", e -> ends.push((cast e : TransitionEvent).propertyName));
			a.className = "f";
			equals(v.update(), DocumentView.ORDER);
			var o = v.order, s = layer(v, a), laid = v.layoutEpoch;
			equals(s > 0, true);
			equals(o.alphas[s], 1.0);
			at(0.5);
			equals(v.update(), DocumentView.NOTHING);
			equals(v.order == o, true);
			equals(layer(v, a), s);
			near(o.alphas[s], 0.75);
			at(0.75);
			equals(v.update(), DocumentView.NOTHING);
			near(o.alphas[s], 0.625);
			equals(v.composited, 2);
			equals(v.layoutEpoch, laid);
			// (its end: the layer an opacity's own, not composited)
			at(1.1);
			equals(v.update(), DocumentView.ORDER);
			equals(ends, ["opacity"]);
			equals(composited(v, a), false);
			near(v.order.alphas[layer(v, a)], 0.5);
			a.className = "";
			at(1.2);
			v.update();
			at(1.7);
			equals(v.update(), DocumentView.NOTHING);
			near(v.order.alphas[layer(v, a)], 0.75);
			at(2.3);
			v.update();
			// (at rest at 1: no layer)
			equals(layer(v, a), -1);
			equals(ends, ["opacity", "opacity"]);
			equals(v.composited, 3);
		}));
		test("a transform moves where it is hit, from none and back", () -> on(() -> {
			var v = live('<style>#a { transition: transform 1s linear } #a.f { transform: translateX(50px) }</style><div id=a></div>');
			var a = el(v, "a");
			equals(hits(v, 60, 10, a), false);
			a.className = "f";
			v.update();
			var o = v.order;
			at(0.5);
			equals(v.update(), DocumentView.NOTHING);
			equals(v.order == o, true);
			near(o.matrices[layer(v, a)].e, 25);
			equals(hits(v, 60, 10, a), true);
			at(1.1);
			v.update();
			equals(hits(v, 90, 10, a), true);
			a.className = "";
			at(1.2);
			v.update();
			at(1.7);
			equals(v.update(), DocumentView.NOTHING);
			near(v.order.matrices[layer(v, a)].e, 25);
			at(2.3);
			v.update();
			equals(layer(v, a), -1);
			equals(hits(v, 60, 10, a), false);
		}));
		test("opacity and a transform together paint as their values at rest do", () -> on(() -> {
			var css = 'div { background: #00f }';
			var v = live('<style>$css #a { transition: opacity 1s linear, transform 1s linear } #a.f { opacity: 0.5; transform: translateX(50px) }</style><div id=a></div>');
			var a = el(v, "a");
			a.className = "f";
			v.update();
			var o = v.order;
			at(0.5);
			equals(v.update(), DocumentView.NOTHING);
			equals(v.order == o, true);
			equals(v.composited, 1);
			var still = live('<style>$css #a { opacity: 0.75; transform: translateX(25px) }</style><div id=a></div>');
			equals(pixels(v), pixels(still));
		}));
		test("a colour's transition restyles each tick", () -> on(() -> {
			var v = live('<style>#a { background: #000; transition: background-color 1s linear } #a.f { background: #fff }</style><div id=a></div>');
			var a = el(v, "a");
			a.className = "f";
			v.update();
			at(0.5);
			equals(v.update(), DocumentView.PAINT);
			equals(v.composited, 0);
			equals(layer(v, a), -1);
		}));
		test("a transition cancelled lets its layer go", () -> on(() -> {
			var v = live('<style>#a { transition: opacity 1s linear } #a.f { opacity: 0.5 } #a.g { transition: none }</style><div id=a></div>');
			var a = el(v, "a"), cancels = 0;
			a.addEventListener("transitioncancel", _ -> cancels++);
			a.className = "f";
			v.update();
			at(0.5);
			v.update();
			equals(composited(v, a), true);
			a.className = "g";
			equals(v.update(), DocumentView.ORDER);
			equals(cancels, 1);
			equals(composited(v, a), false);
			equals(layer(v, a), -1);
		}));
	});
}

// (the clock at t seconds from the test's start)
private function at(t:Float)
	Clock.tick(start + t);

private var start = 0.0;

// (f on a clock of its own, transitions on)
private function on(f:Void->Void) {
	var was = DocumentView.motions;
	DocumentView.motions = v -> new Transitions(v);
	try {
		new ScreenContext("transitions").run(() -> {
			start = Clock.now;
			f();
		});
	} catch (e:haxe.Exception) {
		DocumentView.motions = was;
		throw e;
	}
	DocumentView.motions = was;
}

private function live(body:String):DocumentView {
	BoxPainter.useColours();
	var v = DocumentView.html(Dom.parse('<!doctype html><style>body { margin: 0 } div { width: 50px; height: 20px }</style>' + body), {fonts: ahem()});
	v.layout(100, 50);
	v.watch();
	v.order;
	return v;
}

private function el(v:DocumentView, id:String):Element
	return v.document.getElementById(id);

// (the layer state of el's box in v's order, -1: none)
private function layer(v:DocumentView, el:Element):Int {
	var o = v.order, b = v.boxesOf(el)[0];
	for (s in 1...o.parents.length) if (o.kinds[s] == PaintOrder.LAYER && v.fragments.box(o.layerFragment[s]) == b) return s;
	return -1;
}

private function composited(v:DocumentView, el:Element):Bool
	return v.boxesOf(el)[0].flags & Box.COMPOSITED != 0;

private function hits(v:DocumentView, x:Float, y:Float, el:Element):Bool {
	var h = v.hitBox(x, y);
	return h != null && BoxTree.nodeOf(h.box) == el;
}

private function near(a:Float, b:Float)
	equals(Math.abs(a - b) < 1e-6, true);

private function pixels(v:DocumentView):String {
	var c = new Canvas(100, 50);
	v.paint(c);
	var b = Bytes.alloc(100 * 50 * 4);
	c.readPixels(b, 0, 0, 100, 50);
	return b.toHex();
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}
