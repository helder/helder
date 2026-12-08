package helder.engine.ui.layers;

import helder.core.input.Event as OsEvent;
import helder.tools.test.Gen;
import helder.tools.test.Test;

// The compositor's mirror of the page's scrollers (ScrollMirror) against
// the page's frames in any order (a stateful property, headless; main's
// ScrollMirror.test on Page): a wheel's notches the mirror takes while the
// page is busy, the page's turns (the mirror's offsets drained, the events,
// its frame taken), frames taken before a drain (drawn from older offsets),
// the page's own scrolls. After each step the mirror is where the page last
// put the document and the notches since took it, and after a turn the page
// is there too.
function tests() {
	describe("ScrollMirror against the page's frames", () -> {
		test("the mirror's offsets against the page's frames, in any order", () -> stateful({
			setup: () -> new Fixture(),
			steps: [
				{name: "wheel", run: (f, c) -> f.wheel(c.draw(int(1, 4)))},
				{name: "turn", run: (f, _) -> f.turn()},
				{name: "frame before a drain", run: (f, _) -> f.frame()},
				{name: "the page's scroll", run: (f, c) -> f.scroll(c.draw(int(0, 40)) * 20)}
			],
			check: f -> f.check()
		}, {cases: 150, steps: 30}));
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		test("the page's own scroll in its painted frame: the mirror takes it", () -> {
			// (a paint's two walks, its own and the compositor's, read the same: the second once found it taken)
			var device = helder.gfx.Device.create(helder.gfx.Surface.headless(400, 300)), r = new helder.engine.ui.draw.Renderer(device);
			var page = new Page(400, 300, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade), m = new ScrollMirror();
			page.document.body.innerHTML = [for (k in 0...300) '<p>paragraph $k</p>'].join("");
			function paint() {
				var enc = device.beginFrame(), f = new CompositeFrame();
				enc.beginPass(({colors: [{load: Clear, clear: new helder.core.math.Vec4(1, 1, 1, 1)}]} : helder.gfx.PassDesc));
				r.composite = f;
				r.begin(400, 300);
				page.update();
				page.paint(r);
				r.end(enc);
				enc.endPass();
				r.composite = null;
				device.endFrame();
				m.adopt(f);
			}
			paint();
			var out = [];
			for (y in [500.0, 1200, 300]) {
				page.scrollTo(0, y);
				paint();
				out.push(m.offsets(@:privateAccess page.top).y);
			}
			device.dispose();
			equals(out, [500.0, 1200, 300]);
		});
		#end
		test("a frame taken before a drain: the compositor's offset kept", () -> {
			var f = new Fixture();
			f.wheel(3);
			f.frame();
			f.check();
			f.turn();
			f.check();
		});
		test("a wheel's glide over frames taken meanwhile: not stopped, there in the end", () -> {
			var f = new Fixture();
			f.glide(3);
			for (_ in 0...40) {
				f.tick();
				f.frame();
			}
			f.turn();
			f.check();
		});
	});
}

private class Fixture {
	static inline var ROWS = 200;
	static inline var ROW = 20;
	static inline var H = 200;

	final page:Page;
	final m = new ScrollMirror();
	final waiting:Array<OsEvent> = [];
	var now = 0.0;
	// (where the page last put the document, moved by the notches since: the mirror's offset)
	var expected = 0.0;
	var turned = true;

	public function new() {
		// (no wheel listener that may cancel a scroll: those other tests' documents keep are counted, EventTarget.wheels)
		helder.engine.dom.EventTarget.wheels = 0;
		page = new Page(300, H, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
		page.document.body.setAttribute("style", "margin: 0");
		page.document.body.innerHTML = [for (_ in 0...ROWS) '<div style="height: ${ROW}px"></div>'].join("");
		take();
	}

	// (the page's frame: laid out, its viewport's to the mirror, as its walk for the compositor has it)
	function take() {
		page.update();
		@:privateAccess {
			page.frame(page.top, 0, 0, page.width, page.height, page.docWidth, page.docHeight, page.scrollX, page.scrollY);
			var f = new CompositeFrame();
			f.frameOf(page.top, -1);
			// (the page's own offsets let go once the compositor's frame took them, as its paint does)
			page.owned.clear();
			m.adopt(f);
		}
	}

	// (a turn's start: the mirror's offsets to the page, the events read meanwhile)
	function drain() {
		m.step(now);
		m.drain((l, x, y) -> @:privateAccess page.mirrored(l, x, y));
		for (e in waiting)
			PageEvents.deliver(page, e, 1);
		waiting.resize(0);
	}

	function notch(eased:Bool) {
		var e = new OsEvent();
		e.kind = Scroll;
		e.x = 150;
		e.y = 100;
		e.deltaY = 40;
		e.eased = eased;
		m.route(e);
		waiting.push(e);
		expected = Math.min(ROWS * ROW - H, expected + 40);
	}

	// n of a wheel's notches, 40 points down each, routed to the mirror as read
	public function wheel(n:Int) {
		for (_ in 0...n) {
			notch(false);
			// (the compositor's frame at the next vsync: the mirror stepped)
			m.step(now);
		}
		turned = false;
	}

	// n notches of a mouse's wheel, glided (as macOS's views and browsers glide one)
	public function glide(n:Int) {
		for (_ in 0...n)
			notch(true);
		turned = false;
	}

	// (a vsync: the mirror's glides stepped)
	public function tick() {
		now += 1 / 60;
		m.step(now);
	}

	public function turn() {
		drain();
		take();
		turned = true;
	}

	public function frame() {
		take();
		turned = false;
	}

	// a turn whose page puts the document at y
	public function scroll(y:Float) {
		drain();
		page.scrollTo(0, y);
		take();
		expected = y;
		turned = true;
	}

	public function check() {
		var o = m.offsets(@:privateAccess page.top);
		equals(o == null ? -1.0 : o.y, expected, "the mirror's offset");
		if (turned) equals(page.scrollY, expected, "the page's, after its turn");
	}
}
