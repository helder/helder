package helder.js.dom;

import helder.engine.ui.Clock;
import helder.engine.ui.Page;
import helder.js.Builtins;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;

// a page showing html: what it shows of #x's property, so many seconds on
private function shown(html:String, script:String, after:Page->Void) {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomFrames();
	Builtins.installDomStyle();
	Builtins.installDomShadow();
	Dom.adopt(helder.engine.dom.Dom.parse('<!doctype html>$html'));
	var page = Page.html(800, 600, Dom.document);
	page.update();
	Eval.run('var log = []; var x = document.getElementById("x"); $script');
	after(page);
	page.dispose();
	Frames.reset();
	for (n in ["log", "x", "a"]) (Builtins.globals.get("globalThis") : helder.js.Values.JsObject).removeOwn(n);
	Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument());
}

private function pass(page:Page, seconds:Float) {
	var n = Math.round(seconds * 20);
	for (_ in 0...n) {
		Clock.tick(Clock.now + 1 / 20);
		page.update();
		Promises.drain();
	}
}

private function value(page:Page, property:String):String {
	var b = page.view.boxesOf(Dom.document.getElementById("x"))[0];
	return b.style.css.text(property);
}

function tests() {
	describe("requestAnimationFrame", () -> {
		test("a callback's microtasks run before the next callback", () -> {
			shown("", "requestAnimationFrame(() => { log.push('a'); Promise.resolve().then(() => log.push('b')) }); requestAnimationFrame(() => log.push('c'))", _ -> {
				Clock.tick(Clock.now + 1 / 60);
				equals(Eval.run("log.join()"), "a,b,c");
			});
		});
	});

	describe("animations a page shows", () -> {
		test("Element.animate: each frame's values, its fill after it, the style's once cancelled", () -> {
			shown("<div id=x style='opacity: 0; width: 10px'></div>", "var a = x.animate([{opacity: 0, width: '0px'}, {opacity: 1, width: '100px'}], {duration: 1000, fill: 'forwards'})", page -> {
				pass(page, 0.55);
				var w = Std.parseFloat(value(page, "width"));
				equals(w > 30 && w < 70, true);
				pass(page, 1);
				equals(value(page, "opacity"), "1");
				equals(page.view.boxesOf(Dom.document.getElementById("x")).length, 1);
				Eval.run("a.cancel()");
				pass(page, 0.1);
				equals(value(page, "opacity"), "0");
				equals(value(page, "width"), "10px");
			});
		});

		test("opacity and transform alone move by the compositor, and end at the style's", () -> {
			shown("<div id=x>a</div>", "x.animate({opacity: [0, 0.5], transform: ['none', 'translateX(10px)']}, 1000).finished.then(() => log.push('done'))", page -> {
				pass(page, 0.2);
				var n = page.view.composited;
				pass(page, 0.5);
				equals(page.view.composited > n + 5, true);
				pass(page, 0.5);
				equals(value(page, "opacity"), "1");
				equals(Eval.run("log.join()"), "done");
			});
		});

		test("seeked while paused", () -> {
			shown("<div id=x></div>", "var a = x.animate({width: ['0px', '100px']}, 1000); a.pause(); a.currentTime = 250", page -> {
				pass(page, 0.1);
				equals(value(page, "width"), "25px");
				Eval.run("a.currentTime = 750");
				pass(page, 0.1);
				equals(value(page, "width"), "75px");
			});
		});

		test("CSS's own: each event once, getAnimations has what runs", () -> {
			shown("<style>@keyframes k { from { width: 0px } } .k { animation: k 1s } #x { transition: opacity 0.5s } .t { opacity: 0 }</style><div id=x></div>", "
				for (var t of ['animationstart', 'animationend', 'transitionrun', 'transitionend']) x.addEventListener(t, e => log.push(e.type));
				x.animate({color: ['red', 'blue']}, 100);
				document.getAnimations();
				x.className = 'k t'", page -> {
				pass(page, 0.2);
				equals(Eval.run("x.getAnimations().map(a => a.constructor.name + (a.animationName || a.transitionProperty) + (a.currentTime > 50 && a.currentTime < 300)).join()"),
					"CSSTransitionopacitytrue,CSSAnimationktrue");
				Eval.run("Promise.all(x.getAnimations().map(a => a.finished)).then(() => log.push('finished'))");
				pass(page, 1.2);
				equals(Eval.run("log.sort().join()"), "animationend,animationstart,finished,transitionend,transitionrun");
			});
		});

		test("a script's scroll timelines: an animation moved as the page scrolls, its times in percents, its range", () -> {
			shown("<style>body { margin: 0; height: 1600px } #x { width: 10px; height: 100px; position: absolute; top: 800px }</style><div id=x></div>",
				"var a = x.animate({width: ['0px', '100px']}, {timeline: new ScrollTimeline({source: document.documentElement}), fill: 'both'})", page -> {
				function at(y:Float):String {
					Eval.run('scrollTo(0, $y)');
					pass(page, 0.1);
					return value(page, "width");
				}
				equals(at(500), "50px");
				equals(Eval.run("[a.currentTime.value, a.currentTime.unit, a.timeline.currentTime + '', a.playState].join()"), "50,percent,50%,running");
				equals(at(750), "75px");
				Eval.run("a.timeline = new ViewTimeline({subject: x})");
				equals(at(550), "50px");
				Eval.run("a.rangeStart = 'entry 0%'; a.rangeEnd = {rangeName: 'entry', offset: CSS.percent(100)}");
				equals(at(225), "25px");
			});
		});

		test("keyframes in a view timeline's ranges, and the animation getAnimations() gives for a style's", () -> {
			shown("<style>@keyframes w { entry 0% { width: 0px } entry 100% { width: 100px } exit 0% { width: 100px } exit 100% { width: 200px } }
				body { margin: 0; height: 1600px } #x { height: 100px; position: absolute; top: 800px; animation: w linear both; animation-timeline: view() }</style><div id=x></div>", "", page -> {
				function at(y:Float):String {
					Eval.run('scrollTo(0, $y)');
					pass(page, 0.1);
					return value(page, "width");
				}
				equals(at(250), "50px");
				equals(at(500), "100px");
				equals(at(850), "150px");
				equals(Eval.run("var a = x.getAnimations()[0]; [a.animationName, a.timeline instanceof ViewTimeline, a.timeline.subject === x, Math.round(a.currentTime.value)].join()"), "w,true,true,93");
			});
		});

		test("a scroll timeline's: where the viewport is, an element's view, a name's", () -> {
			shown("<style>@keyframes w { from { width: 0px } to { width: 100px } } body { margin: 0; height: 1600px }
				#x { animation: w linear both; animation-timeline: scroll() }
				.view { position: absolute; top: 800px; height: 100px; animation-timeline: view() !important }
				.range { animation-range: entry !important }
				.named { animation-timeline: --s !important } .scope { scroll-timeline: --s; height: 100px; overflow: auto } p { margin: 0 } .scope p { height: 300px }
				</style><div class=scope id=s><div id=x></div><p></div>", "", page -> {
				function at(y:Float):String {
					Eval.run('scrollTo(0, $y)');
					pass(page, 0.1);
					return value(page, "width");
				}
				// (the nearest scroller is #s)
				Eval.run("s.className = ''");
				equals(at(0), "0px");
				equals(at(500), "50px");
				Eval.run("x.className = 'view'");
				equals(at(200), "0px");
				equals(at(550), "50px");
				Eval.run("x.className = 'view range'");
				equals(at(225), "25px");
				equals(at(700), "100px");
				Eval.run("s.className = 'scope'; x.className = 'named'");
				pass(page, 0.1);
				Eval.run("s.scrollTop = 50");
				var full = Std.parseFloat(Std.string(Eval.run("s.scrollHeight - s.clientHeight")));
				pass(page, 0.1);
				equals(Math.abs(Std.parseFloat(value(page, "width")) - 5000 / full) < 0.1, true);
			});
		});

		test("a keyframe's inherit is its parent's, and past a missing one's end", () -> {
			shown("<div style='width: 200px'><div id=x style='width: 40px'></div></div>", "var a = x.animate({width: ['inherit', '0px']}, 1000); a.pause(); a.currentTime = 250", page -> {
				pass(page, 0.1);
				equals(value(page, "width"), "150px");
				Eval.run("a.cancel(); a = x.animate([{width: '60px'}], {duration: 1000, fill: 'both', easing: 'cubic-bezier(0, 2, 1, 2)'}); a.pause(); a.currentTime = 500");
				pass(page, 0.1);
				equals(Std.parseFloat(value(page, "width")) > 70, true);
			});
		});

		test("animation-composition: added to the style under it", () -> {
			shown("<style>@keyframes w { from, to { width: 100px } } #x { width: 50px; animation: w 1s; animation-composition: add }</style><div id=x></div>", "", page -> {
				pass(page, 0.2);
				equals(value(page, "width"), "150px");
			});
		});
	});
}
