package helder.engine.ui.box;

import haxe.io.Bytes;
import helder.engine.canvas.Canvas;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.TransitionEvent;
import helder.engine.ui.Clock;
import helder.engine.ui.HtmlOpen;
import helder.engine.ui.Page;
import helder.engine.ui.PageHost;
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
			// (its event at the next tick)
			equals(ends, []);
			at(1.11);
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
			at(2.31);
			// (at rest at 1: no layer)
			equals(layer(v, a), -1);
			equals(ends, ["opacity", "opacity"]);
			equals(v.composited, 3);
		}));
		test("translate3d eases from none and ends", () -> on(() -> {
			var v = live('<style>.p.h .q { transition: transform .3s } .p.g .q { transform: translate3d(-100%, 0, 0) }</style><div id=p class=p><div id=a class=q></div></div>');
			var ends = [];
			el(v, "a").addEventListener("transitionend", e -> ends.push((cast e : TransitionEvent).propertyName));
			el(v, "p").className = "p h g";
			v.update();
			at(0.5);
			v.update();
			at(0.51);
			equals(ends, ["transform"]);
		}));
		test("what a transitionend listener changes is laid out (Google's sign-in: the view slid from removed)", () -> on(() -> {
			var p = new Page(100, 50, null, null, @:privateAccess HtmlOpen.cascade);
			p.document.body.innerHTML = '<style>body { margin: 0 } .p { width: 50px } .p.h .q { transition: transform .3s linear }'
				+ ' .p.g .q { transform: translateX(-100%) } .q { display: flex } .x { flex-shrink: 0; width: 100%; height: 20px }</style>'
				+ '<div id=p class="p h"><div id=q class=q><div id=a class=x></div><div id=b class=x></div></div></div>';
			shown(p);
			var d = p.document, host:PageHost = cast d.host;
			var box = d.getElementById("p"), q = d.getElementById("q"), b = d.getElementById("b"), ends = 0;
			box.addEventListener("transitionend", _ -> {
				ends++;
				box.className = "p";
				d.getElementById("a").remove();
			});
			box.className = "p h g";
			shown(p);
			at(0.4);
			shown(p);
			at(0.45);
			shown(p);
			equals(ends, 1);
			equals(host.rects(q)[0][0], 0.0);
			equals(host.rects(b)[0][0], 0.0);
		}));
		test("a ::before changes as its element's own transition starts, there and back", () -> on(() -> {
			var p = page('#a { transition: all 1s linear; color: #111 } #a.f { color: #f00 }' +
				' #a::before { content: ""; position: absolute; left: 0; top: 0; width: 8px; height: 8px; background: #00f; transform: scaleX(0) } #a.f::before { transform: scaleX(1) }');
			var a = p.document.getElementById("a");
			function shape():Float {
				var b = [for (b in p.view.boxesOf(a)) if (b.pseudo == "before") b][0], o = p.view.order;
				for (st in 1...o.parents.length) if (o.kinds[st] == PaintOrder.LAYER && p.view.fragments.box(o.layerFragment[st]) == b) return o.matrices[st] == null ? 1 : o.matrices[st].a;
				return -1;
			}
			shown(p);
			equals(shape(), 0.0);
			a.className = "f";
			shown(p);
			equals(shape(), 1.0);
			for (t in [0.5, 1.1]) {
				at(t);
				shown(p);
			}
			equals(shape(), 1.0);
			a.className = "";
			shown(p);
			equals(shape(), 0.0);
			for (t in [1.6, 2.3]) {
				at(t);
				shown(p);
				equals(shape(), 0.0);
			}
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
		test("a page draws a composited layer moved, nothing recorded again", () -> on(() -> {
			var p = page('#a { transition: opacity 1s linear, transform 1s linear } #a.f { opacity: 0.5; transform: translateX(50px) }');
			var a = p.document.getElementById("a");
			a.className = "f";
			shown(p);
			var o = p.view.order, recorded = p.recorded, laid = p.view.layoutEpoch;
			for (t in [0.25, 0.5, 0.75]) {
				at(t);
				shown(p);
			}
			equals(p.view.composited, 3);
			equals(p.recorded, recorded);
			equals(p.view.layoutEpoch, laid);
			equals(p.view.order == o, true);
			// (its end: the layer let go, recorded again)
			at(1.1);
			shown(p);
			equals(p.recorded > recorded, true);
		}));
		test("a page's composited layer moved past its reach is recorded again", () -> on(() -> {
			var p = page('#a { transition: transform 1s linear } #a.f { transform: translateX(400px) }');
			p.document.getElementById("a").className = "f";
			shown(p);
			var recorded = p.recorded;
			at(0.05);
			shown(p);
			equals(p.recorded, recorded);
			at(0.5);
			var moving = shown(p);
			equals(p.recorded, recorded + 1);
			equals(moving, shown(page('#a { transform: translateX(200px) }')));
		}));
		test("a page's composited layer's group is its own size, not the window's", () -> on(() -> {
			var p = page('#a { transition: opacity 1s linear } #a.f { opacity: 0.5 }');
			p.document.getElementById("a").className = "f";
			shown(p);
			at(0.5);
			p.update();
			var spy = new Groups();
			p.paint(spy);
			equals(spy.sizes, [52.0, 22.0]);
		}));
		test("a non-composited opacity layer's group is its own size, not the window's", () -> on(() -> {
			var p = page('#a { margin: 8px 0 0 10px; width: 30px; height: 14px; opacity: 0.5 }');
			var spy = new Groups();
			p.paint(spy);
			equals(spy.sizes, [34.0, 18.0]);
			// with a transform too: still sized tightly to the transformed box, not the full window
			var pt = page('#a { margin: 8px 0 0 10px; width: 30px; height: 14px; opacity: 0.5; transform: translateX(20px) }');
			var spyt = new Groups();
			pt.paint(spyt);
			equals(spyt.sizes, [34.0, 18.0]);
			// pixel parity between tight group bounds and full-window group bounds for overlapping children
			var po = page('#a { margin: 8px 0 0 10px; width: 30px; height: 14px; opacity: 0.5; background: #c00 } #b { width: 16px; height: 10px; background: #00c }');
			var b = po.document.createElement("div");
			b.id = "b";
			po.document.getElementById("a").appendChild(b);
			var tight = new Groups();
			po.paint(tight);
			equals(tight.sizes, [34.0, 18.0]);
			var full = new FullGroups(100, 50);
			po.paint(full);
			var s1 = new helder.engine.ui.draw.soft.SoftCanvas();
			s1.begin(100, 50, helder.core.Color.WHITE);
			tight.replay(s1);
			var s2 = new helder.engine.ui.draw.soft.SoftCanvas();
			s2.begin(100, 50, helder.core.Color.WHITE);
			full.replay(s2);
			equals(s1.frame.pixels.toHex(), s2.frame.pixels.toHex());
		}));
		test("a page's composited layers paint as their values at rest do", () -> on(() -> {
			var cases = [
				['opacity', 'opacity: 0.5', 'opacity: 0.75'],
				['transform', 'transform: translateX(50px)', 'transform: translateX(25px)'],
				['opacity, transform', 'opacity: 0.5; transform: translateX(50px) rotate(90deg)', 'opacity: 0.75; transform: translateX(25px) rotate(45deg)']
			];
			for (c in cases) {
				var p = page('#a { transition-property: ${c[0]}; transition-duration: 1s; transition-timing-function: linear } #a.f { ${c[1]} }');
				p.document.getElementById("a").className = "f";
				shown(p);
				var recorded = p.recorded;
				at(0.5);
				var moving = shown(p);
				equals(p.recorded, recorded);
				equals(moving, shown(page('#a { ${c[2]} }')));
				at(0);
			}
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
			at(0.51);
			equals(cancels, 1);
			equals(composited(v, a), false);
			equals(layer(v, a), -1);
		}));
		test("JS-driven transform on position: fixed element uses zero-rerecord compositor fast path", () -> on(() -> {
			Page.useMovers();
			var p = new Page(100, 50, null, null, @:privateAccess HtmlOpen.cascade);
			p.document.body.innerHTML = '<style>body{margin:0;height:600px}#fx{position:fixed;top:10px;right:0;width:40px;height:40px;background:#00f}</style><div id=fx></div>';
			shown(p);
			var fx = p.document.getElementById("fx");
			// First JS style.transform mutation promotes fx to a held composited layer
			fx.setAttribute("style", "position:fixed;transform:translate3d(0, -10px, 0)");
			shown(p);
			equals(composited(p.view, fx), true);
			var recorded = p.recorded;
			var compBefore = p.view.composited;
			// Subsequent scroll-linked transform updates (even far past initial reach) do NOT re-record
			for (d in [-25, -80, -240, -400]) {
				fx.setAttribute("style", 'position:fixed;transform:translate3d(0, ${d}px, 0)');
				shown(p);
			}
			equals(p.recorded, recorded);
			equals(p.view.composited, compBefore + 4);
		}));
		test("initial opacity: 0 hero stays hidden until transition eases in", () -> on(() -> {
			var p = page('#a { opacity: 0; transform: translateY(10px); transition: opacity 0.5s ease-out, transform 0.5s ease-out } #a.vis { opacity: 1; transform: translateY(0) }');
			var a = p.document.getElementById("a");
			equals(p.view.boxesOf(a)[0].style.opacity, 0.0);
			var beforeHex = shown(p);
			// Adding .vis starts at opacity 0 (no flash to 1) and eases smoothly
			a.className = "vis";
			var atStartHex = shown(p);
			equals(p.view.boxesOf(a)[0].style.opacity, 0.0);
			equals(atStartHex, beforeHex);
			at(0.5);
			var atEndHex = shown(p);
			equals(atEndHex != beforeHex, true);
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

// (a page of a blue box over a red one, a composited layer's pixels seen against what is under it)
private function page(css:String):Page {
	var p = new Page(100, 50, null, null, @:privateAccess HtmlOpen.cascade);
	p.document.body.innerHTML = '<style>body { margin: 0 } div { width: 50px; height: 20px; background: #00f } #b { position: absolute; top: 10px; left: 30px; background: #f00 } $css</style><div id=b></div><div id=a><div style="width: 20px; height: 10px; background: #0f0"></div></div>';
	shown(p);
	return p;
}

// (a page's frame: updated, painted and drawn on the CPU, its pixels)
private function shown(p:Page):String {
	p.update();
	var list = new helder.engine.ui.draw.DisplayList();
	p.paint(list);
	var soft = new helder.engine.ui.draw.soft.SoftCanvas();
	soft.begin(100, 50, helder.core.Color.WHITE);
	list.replay(soft);
	return soft.frame.pixels.toHex();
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

// (the sizes of the groups pushed onto it)
private class Groups extends helder.engine.ui.draw.DisplayList {
	public final sizes:Array<Float> = [];

	override public function pushGroup(alpha:Float, x:Float, y:Float, w:Float, h:Float) {
		sizes.push(w);
		sizes.push(h);
		super.pushGroup(alpha, x, y, w, h);
	}
}

// (rewrites every pushGroup to full-window bounds as a pixel-parity reference)
private class FullGroups extends helder.engine.ui.draw.DisplayList {
	final fw:Float;
	final fh:Float;

	public function new(w:Float, h:Float) {
		super();
		fw = w;
		fh = h;
	}

	override public function pushGroup(alpha:Float, x:Float, y:Float, w:Float, h:Float)
		super.pushGroup(alpha, 0, 0, fw, fh);
}
