package helder.engine.ui;

import helder.app.ui.SafeArea;

import helder.tools.test.Test;

// ScreenContext: each screen's clock, timers, keymap, safe area and
// settings apart from the program's (main) and from each other's; run()
// makes one current and puts the last back, also when its function throws.
function tests() {
	describe("ScreenContext", () -> {
		test("the globals read the current screen's, the program's again after", () -> {
			var a = new ScreenContext("a"), b = new ScreenContext("b");
			var main = ScreenContext.main;
			equals(ScreenContext.current, main);
			a.run(() -> {
				equals(ScreenContext.current, a);
				b.run(() -> equals(ScreenContext.current, b));
				equals(ScreenContext.current, a);
			});
			equals(ScreenContext.current, main);
		});
		test("a screen's animations and timers tick on its clock alone", () -> {
			var a = new ScreenContext("a"), b = new ScreenContext("b");
			var aSteps = 0, bSteps = 0, fired = [];
			a.run(() -> {
				Clock.add(t -> ++aSteps < 3);
				Clock.after(0.5, () -> fired.push("a"));
			});
			b.run(() -> Clock.add(t -> ++bSteps < 3));
			assert(a.animating && b.animating);
			equals(Clock.active, false);
			a.run(() -> {
				Clock.tick(a.now + 0.1);
				Clock.tick(a.now + 0.1);
			});
			equals(aSteps, 2);
			equals(bSteps, 0);
			equals(fired, []);
			a.run(() -> Clock.tick(a.now + 0.4));
			equals(fired, ["a"]);
			equals(a.animating, false);
			assert(b.animating);
			equals(a.nextTimer(), Math.POSITIVE_INFINITY);
		});
		test("a timer cancelled does not run", () -> {
			var a = new ScreenContext("a"), ran = false;
			var t = a.run(() -> Clock.after(0.1, () -> ran = true));
			t.cancel();
			a.run(() -> Clock.tick(a.now + 1));
			equals(ran, false);
		});
		test("settings and the safe area are each screen's", () -> {
			var a = new ScreenContext("a"), b = new ScreenContext("b");
			a.run(() -> helder.web.storage.Storage.open("prefs").setItem("theme", "dark"));
			equals(b.run(() -> helder.web.storage.Storage.open("prefs").getItem("theme")), null);
			equals(a.run(() -> helder.web.storage.Storage.open("prefs").getItem("theme")), "dark");
			a.run(() -> helder.web.storage.Storage.local.setItem("seen", "1"));
			equals(b.run(() -> helder.web.storage.Storage.local.getItem("seen")), null);
			equals(a.run(() -> helder.web.storage.Storage.local.getItem("seen")), "1");
			equals(helder.web.storage.Storage.scope, null);
			a.run(() -> SafeArea.set(44, 0, 34, 0));
			helder.core.graph.Graph.flush();
			equals(a.safeArea.peek().top, 44);
			equals(b.safeArea.peek().top, 0);
			equals(SafeArea.insets.peek().top, ScreenContext.main.safeArea.peek().top);
		});
		test("a screen's language, preferences and session storage over the system's", () -> {
			var a = new ScreenContext("a"), b = new ScreenContext("b");
			a.locale = "nl-BE";
			a.settings = {reducedMotion: true, textScale: 1.5, contrast: More};
			equals(a.run(() -> helder.web.Navigator.language.peek()), "nl-BE");
			equals(a.run(() -> helder.web.Navigator.languages()), ["nl-BE"]);
			equals(b.run(() -> helder.web.Navigator.language.peek()), helder.web.Navigator.language.peek());
			equals(a.run(() -> helder.web.Preferences.reducedMotion.peek()), true);
			equals(a.run(() -> helder.web.Preferences.textScale.peek()), 1.5);
			equals(a.run(() -> (helder.web.Preferences.contrast.peek() : String)), "more");
			equals(b.run(() -> helder.web.Preferences.textScale.peek()), helder.web.Preferences.textScale.peek());
			equals(helder.web.Navigator.screen, null);
			equals(helder.web.Preferences.screen, null);
			a.run(() -> helder.web.storage.Storage.session.setItem("tab", "2"));
			equals(b.run(() -> helder.web.storage.Storage.session.getItem("tab")), null);
			equals(a.run(() -> helder.web.storage.Storage.session.getItem("tab")), "2");
		});
		test("run puts the last one back when its function throws", () -> {
			var a = new ScreenContext("a");
			var caught = try {
				a.run(function():Int throw "boom");
				false;
			} catch (_:Dynamic) true;
			assert(caught);
			equals(ScreenContext.current, ScreenContext.main);
		});
		test("Clock.tick does not invoke steps added during the same tick", () -> {
			var a = new ScreenContext("a");
			var calls = 0;
			function schedule() {
				Clock.add(_ -> {
					calls++;
					schedule();
					return false;
				});
			}
			a.run(() -> {
				schedule();
				Clock.tick(0.016);
				equals(calls, 1);
				Clock.tick(0.032);
				equals(calls, 2);
			});
		});
	});
}
