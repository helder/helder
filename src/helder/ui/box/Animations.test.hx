package helder.ui.box;

import helder.test.Test;
import helder.ui.Clock;

// CSS animations on the motion clock, ticked by hand: a keyframes rule's
// values over the cascade's, its timing (delay, iterations, direction,
// fill), a keyframe's own easing, the events fired at the element.
function tests() {
	describe("Animations", () -> {
		test("keyframes over the cascade's style, as their timing says", () -> {
			DocumentView.motions = v -> new Animations(v, new Transitions(v));
			Clock.tick(0);
			var page = new Page(200, 100, null, null, (d, media, _) -> new CascadeStyles(helder.css.CssCascade.styles(d, {media: media})));
			var doc = page.document;
			var style = doc.createElement("style");
			style.textContent = "@keyframes fade { from { opacity: 0.2 } 50% { opacity: 0.6; animation-timing-function: steps(1, end) } to { opacity: 1 } }"
				+ " @keyframes grow { to { width: 10em } } p { font-size: 10px; width: 50px; opacity: 0.5 }"
				+ " #a { animation: fade 1s linear } #b { animation: grow 2s linear 1s 2 alternate both } #c { animation: fade 1s linear paused }";
			doc.head.append(style);
			var events = [];
			var ps = [for (id in ["a", "b", "c"]) {
				var p = doc.createElement("p");
				p.id = id;
				for (type in ["animationstart", "animationiteration", "animationend"])
					p.addEventListener(type, e -> events.push('$id ${e.type} ${(cast e : helder.dom.AnimationEvent).elapsedTime}'));
				doc.body.append(p);
				p;
			}];
			page.update();
			inline function text(k:Int, property:String):String {
				var s = page.view.motion.shown(ps[k]);
				return s == null ? "-" : s.css.text(property);
			}
			var seen = [];
			for (t in [0.0, 0.25, 0.75, 1.5, 2.5, 3.5, 5.5]) {
				Clock.tick(t);
				page.update();
				seen.push('$t ${text(0, "opacity")} ${text(1, "width")} ${text(2, "opacity")}');
			}
			equals(seen, [
				"0 0.2 50px 0.2",
				"0.25 0.4 50px 0.2",
				// (from 50% a step: the keyframe's own easing)
				"0.75 0.6 50px 0.2",
				// (a done, filling nothing: its style; b a quarter through its first iteration from 50px, a delay of 1s)
				"1.5 - 62.5px 0.2",
				"2.5 - 87.5px 0.2",
				// (b's second iteration alternate: back)
				"3.5 - 87.5px 0.2",
				// (b ended, both: its last iteration's end, 50px)
				"5.5 - 50px 0.2"
			]);
			equals(events, ["a animationstart 0", "c animationstart 0", "a animationend 1", "b animationstart 0", "b animationiteration 2", "b animationend 4"]);
		});

		test("a transform and opacity animation repaints alone: no layout after its first frame", () -> {
			DocumentView.motions = v -> new Animations(v, new Transitions(v));
			Clock.tick(0);
			var page = new Page(200, 100, null, null, (d, media, _) -> new CascadeStyles(helder.css.CssCascade.styles(d, {media: media})));
			var doc = page.document;
			var style = doc.createElement("style");
			style.textContent = "@keyframes turn { from { transform: rotate(0deg); opacity: 1 } to { transform: rotate(90deg); opacity: 0.5 } }"
				+ " div { width: 50px; height: 20px; animation: turn 1s linear infinite } span { color: red }";
			doc.head.append(style);
			var div = doc.createElement("div"), span = doc.createElement("span");
			span.textContent = "text";
			div.append(span);
			doc.body.append(div);
			page.update();
			Clock.tick(0.1);
			page.update();
			var layouts = page.stats.layouts, redone = [];
			for (k in 2...8) {
				Clock.tick(k / 10);
				page.update();
				redone.push(page.stats.lastRedo <= DocumentView.PAINT);
			}
			// (the layers as patched: those of an order made afresh)
			inline function layers(o:PaintOrder):String
				return [for (k in 0...o.kinds.length) if (o.layerFragment[k] >= 0 && o.alphas[k] < 1) '${o.alphas[k]} ${o.matrices[k]}'].join("; ");
			var patched = layers(page.view.order);
			@:privateAccess page.view.orderFresh = true;
			@:privateAccess page.view.orderDue = true;
			equals(patched, layers(page.view.order));
			equals(page.stats.layouts - layouts, 0);
			equals(redone, [true, true, true, true, true, true]);
			equals(page.view.motion.shown(div).css.text("opacity"), "0.65");
		});
	});
}
