package helder.engine.ui.layers;

import helder.core.input.Event as OsEvent;
import helder.tools.test.Test;

// What the window shows while a wheel's glides scroll a long page (laid out
// in slices, relaid at another width midway): the compositor's frames, drawn
// when FramePace says so from the mirror, and the page's, each drained at its
// turn and again as its paint begins, painted for a few periods, then
// shown and adopted. In the order they are shown, the offset never goes back.
function tests() {
	describe("FramePace", () -> {
		test("frames shown during and after glides, across slices and a relayout: never back", () -> {
			var period = 1 / 120, t = 0.0, drained = -1.0, painting = false, paintEnd = -1.0, painted = 0.0;
			helder.engine.dom.EventTarget.wheels = 0;
			var page = new Page(400, 300, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
			page.document.body.innerHTML = [for (k in 0...30000) '<p>paragraph $k, words enough to wrap at another width</p>'].join("");
			var m = new ScrollMirror(), shown:Array<Float> = [], backs = [];
			function take() @:privateAccess {
				page.update();
				page.frame(page.top, 0, 0, page.width, page.height, page.docWidth, page.docHeight, page.scrollX, page.scrollY);
				var f = new CompositeFrame();
				f.frameOf(page.top, -1);
				// (the page's own offsets let go once the compositor's frame took them, as its paint does)
				page.owned.clear();
				m.adopt(f);
			}
			function drain() {
				drained = t;
				m.step(t);
				m.drain((l, x, y) -> @:privateAccess page.mirrored(l, x, y));
			}
			function show(y:Float) {
				if (shown.length > 0 && y < shown[shown.length - 1] - 0.01) backs.push('${shown[shown.length - 1]} -> $y at ${Math.round(t * 1000)} ms');
				shown.push(y);
			}
			take();
			for (k in 0...600) {
				t = k * period;
				// (a notch every 50 ms for a second, eased: glides one after another)
				if (k % 6 == 0 && k < 120) {
					var e = new OsEvent();
					e.kind = Scroll;
					e.x = 200;
					e.y = 150;
					e.deltaY = 120;
					e.eased = true;
					m.route(e);
				}
				if (k == 200) page.resize(300, 300);
				// (the page's frame painted: shown, adopted, the compositor's held no more)
				if (painting && t >= paintEnd) {
					take();
					show(painted);
					painting = false;
				}
				// (the compositor's own, where it may draw)
				if (FramePace.draws(t, drained, painting, period, true, -1)) {
					m.step(t);
					var o = m.offsets(@:privateAccess page.top);
					if (o != null) show(o.y);
				}
				// (the page's turn every third vsync: drained, updated, drained again as it paints, for 2.5 periods)
				if (!painting && k % 3 == 0) {
					drain();
					page.update();
					drain();
					painting = true;
					painted = page.scrollY;
					paintEnd = t + period * 2.5;
				}
			}
			equals([backs.length == 0 ? "" : backs.slice(0, 3).join("; "), Std.string(shown[shown.length - 1] > 1000)], ["", "true"]);
		});
	});
}
