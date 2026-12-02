package helder.app.os;

import helder.tools.test.Test;

// App's lifecycle (App.background, onBackground, onForeground): told once a
// change, whatever reports it (Android's activity paused and resumed, iOS's
// app in the background, the browser's tab hidden: those calls are their
// targets', a device's or a browser's)
function tests() {
	describe("App's loop's end", () -> {
		test("a repeating timer let go as the loop ends: the program ends with main, as a closed app quits", () -> {
			var timer = new haxe.Timer(50);
			timer.run = () -> {};
			haxe.Timer.delay(() -> {}, 60000);
			assert(haxe.EventLoop.main.hasEvents(true));
			// (its last window closed, quit, or the system's Quit)
			@:privateAccess App.ended();
			equals(haxe.EventLoop.main.hasEvents(true), false);
		});
	});
	describe("App's lifecycle", () -> {
		test("out of sight and back, each told once", () -> {
			var away = 0, back = 0;
			App.onBackground = () -> away++;
			App.onForeground = () -> back++;
			App.lifecycle(true);
			App.lifecycle(true);
			assert(App.background);
			App.lifecycle(false);
			App.lifecycle(false);
			assert(!App.background);
			equals(away, 1);
			equals(back, 1);
			App.onBackground = null;
			App.onForeground = null;
		});
	});
	describe("App's low memory", () -> {
		test("the app's caches dropped first, then helder's trims", () -> {
			var said = [];
			App.onLowMemory = () -> said.push("app");
			var trim = () -> said.push("helder");
			App.trims.push(trim);
			App.lowMemory();
			App.trims.remove(trim);
			App.onLowMemory = null;
			equals(said.join(","), "app,helder");
		});
	});
	describe("App's back", () -> {
		test("onBack's answer: taken, not, none set", () -> {
			equals(App.back(), false);
			var asked = 0, take = true;
			App.onBack = () -> {
				asked++;
				take;
			};
			equals(App.back(), true);
			take = false;
			equals(App.back(), false);
			equals(asked, 2);
			App.onBack = null;
		});
		test("backDepth: never below 0, the history told when it starts and stops being deep", () -> {
			var told = [];
			App.backHistory = deep -> told.push(deep);
			App.backDepth = 1;
			App.backDepth = 2;
			App.backDepth = 1;
			App.backDepth = 0;
			App.backDepth = -1;
			equals(App.backDepth, 0);
			equals(told.join(","), "true,false");
			App.backHistory = null;
		});
	});
}
