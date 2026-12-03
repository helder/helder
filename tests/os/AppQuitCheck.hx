import helder.app.os.App;
import helder.app.os.Window;

// A windowed program and its end (`bun run test app`; Linux: Xvfb). By default its last window closing while a
// repeating haxe.Timer runs ends the loop, main returns and the process exits, the timer let go (App.ended), as a
// closed app quits. With `stay`, the app goes on without windows (App.onLastWindowClosed), its loop turning on, a
// Dock click opens one again (App.onReopen), and Quit ends it all the same. The lane fails it when the process is
// still there after its deadline.
class AppQuitCheck {
	static function main() {
		if (Sys.args()[0] == "stay") stay() else plain();
	}

	static function plain() {
		var window = new Window({title: "AppQuitCheck", width: 64, height: 64});
		var ticks = 0;
		var timer = new haxe.Timer(50);
		timer.run = () -> ticks++;
		// (closed by the program, as by its close button: the last window)
		haxe.Timer.delay(() -> window.close(), 300);
		App.run(() -> App.wait(1), _ -> {});
		Sys.println('AppQuitCheck: the loop ended after $ticks ticks; main returns');
	}

	static function stay() {
		var first = new Window({title: "AppQuitCheck", width: 64, height: 64});
		var closed = 0, reopened = 0, alone = 0, quitting = false;
		// (its ticks without a window: the loop turning on)
		var timer = new haxe.Timer(50);
		timer.run = () -> if (App.windows.length == 0) alone++;
		App.onLastWindowClosed = () -> {
			closed++;
			// (a while without windows, then the Dock's icon clicked; closed again, Quit, as Cmd-Q or the Dock's sends it)
			if (closed == 1) haxe.Timer.delay(dock, 500);
			if (closed == 2) haxe.Timer.delay(() -> {
				quitting = true;
				quit();
			}, 300);
		};
		App.onReopen = () -> {
			reopened++;
			var again = new Window({title: "AppQuitCheck again", width: 64, height: 64});
			haxe.Timer.delay(() -> again.close(), 200);
		};
		haxe.Timer.delay(() -> first.close(), 300);
		haxe.Timer.delay(App.quit, 10000);
		App.run(() -> App.wait(1), _ -> {});
		Sys.println('AppQuitCheck: stayed without windows for $alone ticks, told $closed times, reopened $reopened, quit $quitting; main returns');
	}

	// (the system's message to the app's delegate: [delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:NO])
	static function dock() {
		#if (helder.os == "macos")
		helder.core.async.OsThread.run(() -> {
			var app = helder.platform.apple.objc.Msg.id(helder.platform.apple.objc.ObjC.cls("NSApplication"), helder.platform.apple.objc.ObjC.sel("sharedApplication"));
			var delegate = helder.platform.apple.objc.Msg.id(app, helder.platform.apple.objc.ObjC.sel("delegate"));
			helder.platform.apple.objc.Msg.idPtrBool(delegate, helder.platform.apple.objc.ObjC.sel("applicationShouldHandleReopen:hasVisibleWindows:"), app, false);
		});
		#else
		@:privateAccess App.reopened();
		#end
	}

	// ([NSApp terminate:nil]: what Cmd-Q and the Dock's Quit send)
	static function quit() {
		#if (helder.os == "macos")
		helder.core.async.OsThread.run(() -> {
			var app = helder.platform.apple.objc.Msg.id(helder.platform.apple.objc.ObjC.cls("NSApplication"), helder.platform.apple.objc.ObjC.sel("sharedApplication"));
			helder.platform.apple.objc.Msg.vPtr(app, helder.platform.apple.objc.ObjC.sel("terminate:"), hxmc.unsafe.Ptr.nil());
		});
		#else
		App.quit();
		#end
	}
}
