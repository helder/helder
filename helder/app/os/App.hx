package helder.app.os;

import helder.app.os.Event;
import helder.core.async.OsThread;

import helder.core.async.Driven;
#if (!helder.os || helder.os == "android")
import helder.platform.android.AndroidWindow;
#end
#if (!helder.os || helder.os == "macos")
import helder.platform.apple.MacWindow;
#end
#if (!helder.os || helder.os == "macos" || helder.os == "ios")
import helder.platform.apple.objc.Runtime;
#end
#if (!helder.os || helder.os == "ios")
import helder.platform.apple.IosApp;
import helder.platform.apple.IosWindow;
#end
#if (!helder.os || helder.os == "web")
import helder.platform.web.CanvasWindow;
#end
#if (!helder.os || helder.os == "windows")
import helder.platform.windows.WinWindow;
#end
#if (!helder.os || helder.os == "linux")
import helder.platform.linux.x11.X11Window;
import helder.platform.linux.wayland.WaylandWindow;
#end
import hxmc.Platform;
import hxmc.unsafe.*;

// The app loop, callback driven (Cocoa, GTK and the browser own their
// loops): run calls onEvent for each pending event, then onFrame, until
// quit() or the last window closes. The loop is hxmc's own, polling the
// system's events without waiting (MacWindow on macOS, WinWindow on
// Windows, X11Window elsewhere); a frame's pace comes from the GPU's
// present (vsync), its time (App.frame) when it began. In the browser
// (WebAssembly) run returns at once, and main after it: each turn of the
// loop is then a frame of
// requestAnimationFrame (CanvasWindow). A frame with nothing to draw calls
// wait, so that an idle app sleeps until the system has an event for it.
// On Android the loop runs on the program's own thread (helder.platform.android:
// NativeActivity's callbacks reach it through the thread's looper), and a
// frame is drawn only while the activity has its window and is not paused
// (otherwise the loop sleeps in the looper). On iOS the program runs inside
// UIKit's loop (helder.platform.apple.IosApp): each turn runs the main run loop
// without waiting, and draws only while the app is active (not in the
// background, nor inactive: otherwise it sleeps in the run loop). On both
// the frames are the display's: a turn that may draw asks for the next
// vsync (Android's Choreographer, helder.platform.android.Vsync; iOS's
// CADisplayLink) and sleeps until it comes (or an event does), then the
// next turn draws the frame, App.frame its vsync's time. A frame that
// waits (App.wait: nothing to draw) asks for none until it has slept, so
// an idle app sleeps as elsewhere; the background, a window lost, pause
// them (App.frame.pause: the next delta a period). Each turn begins a
// frame of Pointers' (Pointers.step) before its events.
// On macOS, iOS, Windows and Linux the loop runs on a thread of its own,
// the main thread the system's (OsThread), which reads the input while the
// program runs on: each event goes to its window's compositor first
// (Window.route: scrolling while the program is busy), then to the
// program's next poll; on iOS it turns UIKit's run loop, its scroll views'
// offsets the compositor's as they move. beforeEvents run at each turn's
// start.
//
// helder.core.async's loop (the main thread's, once something made it: a task
// launched, a job run) runs on the app's: a turn of it in each turn of the
// app's, after the events and before the frame, and wait bounded by its next
// timer and woken by its I/O and by other threads' posts (a job's reply):
// X11's wait polls the loop's descriptors with the connection's, the others
// wait at most 10 ms while I/O or a post may come. While there are no frames
// (Android and iOS in the background) the loop still turns; in the browser
// the page turns it between frames too, and while a hidden tab has none.
@:hxmc.unsafe(gc)
@:typescript
class App {
	public static var windows(default, null):Array<Window> = [];
	static var running = false;
	// the frame onFrame draws: its time (the display's vsync on Android and
	// iOS: App.frame.vsync), the time since the last, the display's period
	public static final frame = new FrameClock();
	// errors out of run's frames and events, and tasks' nobody hears of
	// (helder.core.async.Errors): handled (true), the loop goes on; otherwise, or
	// with none, the program fails as before
	@:typescript public static var onError(get, set):Null<(error:haxe.Exception, source:String) -> Bool>;

	static function get_onError()
		return helder.core.async.Errors.handler;

	static function set_onError(f)
		return helder.core.async.Errors.handler = f;

	// whether the app is out of sight: Android's activity paused, iOS's app
	// in the background, the browser's tab hidden (visibilitychange); and
	// what is told when it goes and comes back (a game pauses itself, a
	// player saves): onBackground, onForeground, each once a change, on
	// the app's thread between frames
	public static var background(default, null) = false;
	public static var onBackground:Null<Void->Void> = null;
	public static var onForeground:Null<Void->Void> = null;

	@:allow(helder.app.os, helder.platform) static function lifecycle(away:Bool) {
		if (away == background) return;
		background = away;
		settingsAt = 0;
		helder.core.async.Errors.guard(() -> {
			var f = away ? onBackground : onForeground;
			if (f != null) f();
			helder.core.graph.Graph.flush();
		}, "event");
	}

	// the system wants memory back (iOS's memory warning, Android's
	// onLowMemory): onLowMemory drops what the app keeps and can make again
	// (its caches); then helder lets go of what was not drawn in the last
	// frame (the windows' image textures: trims) and collects. On the app's
	// thread between frames. An iOS app gone to the background lets go of
	// the same (trims) without telling onLowMemory: the system ends the
	// largest background apps first.
	public static var onLowMemory:Null<Void->Void> = null;
	@:noCompletion public static final trims:Array<Void->Void> = [];
	// run at each turn's start, before its events (helder.app.ui's compositor: the offsets it took drained)
	@:noCompletion public static final beforeEvents:Array<Void->Void> = [];
	// work done between turns, frames or none (a hidden window draws none):
	// each a piece of it at a time, saying whether more is left; a turn whose
	// frame was long gives it none, at most BUSY_TURNS in a row; while some
	// is left, the loop doesn't sleep (a long document laid out to its end)
	public static final tasks:Array<Void->Bool> = [];

	@:allow(helder.app.os, helder.platform) static function lowMemory() {
		helder.core.async.Errors.guard(() -> {
			if (onLowMemory != null) onLowMemory();
			helder.core.graph.Graph.flush();
			trim();
		}, "event");
	}

	@:allow(helder.app.os, helder.platform) static function trim() {
		for (t in trims)
			t();
		#if (target.name == "hxmc")
		hxmc.NativeGc.collect(true);
		#end
	}

	// the system's back (Android's back button and gesture, the browser's
	// history back while App.backDepth > 0): onBack goes a step up (a card
	// closed, a menu left) and says it did (true); false, or none set, and
	// the system's own back follows (Android's activity finished or sent to
	// the back, the browser's page left). Told on the app's thread between
	// frames, its writes landed (helder.core.graph) as an event's. On the
	// desktop and in the browser Escape is it too, when onBack is set and
	// no text is typed (Window.typing: a text field focused keeps its
	// Escape): taken, its KeyDown goes no further; not taken, the app gets
	// it as before. iOS has none.
	public static var onBack:Null<Void->Bool> = null;

	// files and links the system asks the app to open: a file's path
	// (macOS: Finder's "Open With", a document's double click, dropped on
	// the Dock's icon: application:openURLs:, at launch too; elsewhere they
	// are the command line's), a deep link's URL (the manifest's "links":
	// its schemes' URLs, its domains' https ones; Android's VIEW intents,
	// iOS's and macOS's URLs and universal links; at launch too). Those
	// that came before it was set are given to it when it is
	public static var onOpen(default, set):Null<Array<String>->Void> = null;

	static final opened:Array<String> = [];

	static function set_onOpen(f:Null<Array<String>->Void>) {
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1) for (u in IosApp.early()) opened.push(u); #end
		onOpen = f;
		if (f != null && opened.length > 0) {
			var paths = opened.copy();
			opened.resize(0);
			f(paths);
		}
		return f;
	}

	@:allow(helder.app.os, helder.platform) static function open(paths:Array<String>) {
		if (paths.length == 0) return;
		if (onOpen != null) onOpen(paths) else for (p in paths) opened.push(p);
	}

	// how far the app is from its root (a menu's screens, a card over them):
	// while above 0 the browser keeps one history entry of the page's own,
	// so that its back (Android Chrome's button and gesture, the desktop's
	// back) comes to onBack instead of leaving the page; at 0 it is gone
	// and the page's history is its own again. Elsewhere only a number.
	public static var backDepth(default, set):Int = 0;

	// (the browser's history: CanvasWindow's, told whether deep)
	@:allow(helder.app.os, helder.platform) static var backHistory:Null<Bool->Void> = null;

	static function set_backDepth(n:Int) {
		if (n < 0) n = 0;
		var was = backDepth > 0;
		backDepth = n;
		if ((n > 0) != was && backHistory != null) backHistory(n > 0);
		return n;
	}

	// the system's back, asked of onBack: whether the app took it
	@:allow(helder.app.os, helder.platform) static function back():Bool {
		var f = onBack;
		if (f == null) return false;
		var taken = false;
		helder.core.async.Errors.guard(() -> {
			taken = f();
			helder.core.graph.Graph.flush();
		}, "event");
		return taken;
	}

	// whether e is an Escape onBack took (the desktop's and the browser's:
	// Android's back is its own key, iOS has none; not while text is typed)
	static function escapeBack(e:Event):Bool {
		if (e.kind != KeyDown || e.key != 0xFF1B || onBack == null || Platform.target() >= 9 || Platform.apple() >= 1) return false;
		for (w in windows)
			if (w.typing) return false;
		return back();
	}

	@:typescript public static function run(onFrame:Void->Void, onEvent:Event->Void) {
		running = true;
		// (helder.core.graph's writes land at the end of each event and frame)
		var frame = onFrame, event = onEvent;
		onFrame = () -> helder.core.async.Errors.guard(() -> {
			frame();
			helder.core.graph.Graph.flush();
		}, "frame");
		onEvent = e -> helder.core.async.Errors.guard(() -> {
			event(e);
			helder.core.graph.Graph.flush();
		}, "event");
		// (Escape as the system's back, on the desktop and in the browser: onBack's)
		var inner = onEvent;
		onEvent = e -> if (!escapeBack(e)) inner(e);
		// (the mouse's pointer events after its own: Pointers)
		onEvent = Pointers.relay(onEvent);
		// (an input: the program not idle, no full collection for a while, collectIdle)
		var relayed = onEvent;
		onEvent = e -> {
			active();
			relayed(e);
		};
		#if (!helder.os || helder.os == "web")
		if (Platform.os() == 3) {
			CanvasWindow.start(onFrame, onEvent);
			return;
		}
		#end
		// (macOS, Linux: the loop on a thread of its own, the main thread the system's: OsThread)
		if (OsThread.wanted()) {
			OsThread.start(() -> {
				if (eventAdopt != null) eventAdopt(true);
				try while (turn(onFrame, onEvent)) {} catch (e:haxe.Exception) {
					if (eventAdopt != null) eventAdopt(false);
					throw helder.core.async.Errors.kept(e);
				}
				if (eventAdopt != null) eventAdopt(false);
			});
			ended();
			return;
		}
		while (turn(onFrame, onEvent)) {}
		ended();
	}

	// The loop ended (its last window closed, quit, the system's Quit: each window asked to close): what Haxe's event
	// loop has pending (a repeating haxe.Timer, a MainLoop event) let go, so that the program ends with main, as a
	// closed app quits, rather than waiting for it in Haxe's own loop after main, which reads none of the system's
	// events (macOS's beach ball, its Quit in vain); what main does after run still runs
	static function ended()
		if (eventEnd != null) eventEnd();

	// one turn of the loop: false once it has ended; the program idle, a full
	// collection after it (collectIdle)
	@:allow(helder.app.os, helder.platform) static function turn(onFrame:Void->Void, onEvent:Event->Void):Bool {
		var started = haxe.Timer.stamp();
		var going = turnOnce(onFrame, onEvent);
		if (going) {
			work(started);
			collectIdle();
		}
		return going;
	}

	static inline var BUSY = 0.008;
	static inline var BUSY_TURNS = 8;
	static var busyTurns = 0;

	static function work(started:Float) {
		if (tasks.length == 0) return;
		if (haxe.Timer.stamp() - started > BUSY && ++busyTurns < BUSY_TURNS) return;
		busyTurns = 0;
		for (f in tasks.copy()) {
			var more = false;
			helder.core.async.Errors.guard(() -> more = f(), "task");
			if (!more) tasks.remove(f);
		}
	}

	// (a full collection only when the program is idle: no input, no frame
	// drawn (UiWindow's: a scroll's, a glide's, an animation's) for IDLE, and
	// what was allocated since the last one at least IDLE_BYTES or a tenth of
	// what that one left live; its pause never in an interaction (the HTML
	// Standard's 200 to 300 ms, a drag's or a resize's frames waiting on it).
	// While the program is busy, the collector's own (the old space at three
	// times the live heap) is the only one; a wait is cut short where one is
	// due once the program has been quiet for IDLE, bounded)
	static inline var IDLE = 0.5;
	static inline var IDLE_BYTES = 32.0 * 1024 * 1024;
	static var allocatedAt = 0.0;
	static var leftLive = 0.0;
	static var activeAt = 0.0;

	// Something moved (an input, a frame drawn): a full collection waits
	// till the program is idle again.
	public static inline function active()
		activeAt = haxe.Timer.stamp();

	// (whether enough was allocated since the last full collection for another)
	static inline function collectionDue():Bool {
		#if (target.name == "hxmc")
		return hxmc.GcStats.bytesAllocated() - allocatedAt >= Math.max(IDLE_BYTES, leftLive * 0.1);
		#else
		return false;
		#end
	}

	static function collectIdle() {
		#if (target.name == "hxmc")
		if (haxe.Timer.stamp() - activeAt < IDLE || !collectionDue()) return;
		hxmc.NativeGc.collect(true);
		allocatedAt = hxmc.GcStats.bytesAllocated();
		leftLive = hxmc.GcStats.liveBytes();
		#end
	}

	static function turnOnce(onFrame:Void->Void, onEvent:Event->Void):Bool {
		#if hxmc.dev
		// (hxmc dev: the dev server's messages; a build that handed over ends here)
		if (!helder.core.dev.Hot.poll()) running = false;
		#end
		#if helder.headless
		// (a headless run: the script's events, then a frame at the run's virtual time, its outputs taken)
		if (!running || windows.length == 0) {
			running = false;
			helder.platform.headless.Headless.run.finish();
			return false;
		}
		Pointers.step();
		helder.platform.headless.Headless.run.events(onEvent);
		// (a run on the virtual clock: the jobs handed to the pool so far land
		// in this frame, whatever the machine's speed, not when their threads
		// happen to end; serve's frames are the machine's clock's)
		if (helder.platform.headless.Headless.run.serve == null) {
			var l = MainLoop.main;
			if (l != null) l.settle();
		}
		loopTurn();
		if (running && windows.length > 0) {
			frame.tick(helder.core.async.Time.now, false);
			onFrame();
			if (!helder.platform.headless.Headless.run.framed()) running = false;
		}
		#if hxmc.dev helder.core.dev.Hot.framed(); #end return true; // (a dev build's frame: helder.app.dev.Literals' patches)
		#end
		// (the last window closed, and the app said it goes on: told once, the loop turning on without windows, the
		// system's events read as ever)
		if (windows.length > 0) {
			hadWindow = true;
			told = false;
		} else if (running && hadWindow && !told && onLastWindowClosed != null) {
			told = true;
			helder.core.async.Errors.guard(onLastWindowClosed, "last window closed");
		}
		if (!running || windows.length == 0 && onLastWindowClosed == null) {
			running = false;
			// (Android: the vsync asked for comes first, its callback this build's code)
			#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) helder.platform.android.Vsync.drain(); #end
			return false;
		}
		// (the pointers' motion and presses from this turn's events on)
		Pointers.step();
		for (f in beforeEvents)
			f();
		// (macOS: what Cocoa autoreleases during a frame is freed after it; the
		// main thread's too, where the program has a thread of its own)
		var pool = #if (!helder.os || helder.os == "macos" || helder.os == "ios") Platform.os() == 1 ? Runtime.objc_autoreleasePoolPush() : #end Ptr.nil();
		#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
		if (Platform.os() == 1 && OsThread.program != 0) OsThread.run(pushMain);
		#end
		// (Android: a frame only with the window, otherwise a sleep in the looper)
		#if (!helder.os || helder.os == "android")
		if (Platform.target() >= 9) {
			AndroidWindow.poll(onEvent);
			loopTurn();
			if (running && windows.length > 0) {
				// (a frame at the display's vsync; until it comes, a sleep in the looper, woken by it)
				if (!AndroidWindow.drawable()) {
					frame.pause();
					AndroidWindow.wait(bounded(settingsWait(-1)));
				} else if (helder.platform.android.Vsync.ready()) {
					frame.tick(helder.platform.android.Vsync.take(), true);
					onFrame();
				} else {
					helder.platform.android.Vsync.request();
					AndroidWindow.wait(bounded(-1));
				}
			}
		} else
		#end
		#if (!helder.os || helder.os == "ios")
		if (Platform.apple() >= 1) {
			IosWindow.poll(onEvent);
			loopTurn();
			if (running && windows.length > 0) {
				// (a frame at the display link's; until it comes, the run loop, which it stops)
				switch IosWindow.next() {
					case 0:
						frame.pause();
						IosWindow.wait(bounded(settingsWait(-1)));
					case 1:
						frame.tick(IosWindow.vsyncTaken, true);
						onFrame();
					case _:
						IosWindow.requestVsync();
						IosWindow.wait(bounded(-1));
				}
			}
		} else
		#end
		{
			#if (!helder.os || helder.os == "macos") if (Platform.os() == 1) MacWindow.poll(onFrame, onEvent) else #end
			#if (!helder.os || helder.os == "windows") if (Platform.os() == 2) WinWindow.poll(onFrame, onEvent) else #end
			#if (!helder.os || helder.os == "web") if (Platform.os() == 3) CanvasWindow.poll(onEvent) else #end
			#if ((!helder.os || helder.os == "linux") && !helder.headless) if (WaylandWindow.chosen) WaylandWindow.poll(onEvent) else X11Window.poll(onEvent); #else {} #end
			loopTurn();
			if (running && windows.length > 0) {
				frame.tick(haxe.Timer.stamp(), false);
				onFrame();
			} else if (running) {
				// (no window, the app going on without one: asleep until the system or a timer has something)
				wait(-1);
			}
		}
		#if (!helder.os || helder.os == "macos" || helder.os == "ios") if (Platform.os() == 1) Runtime.objc_autoreleasePoolPop(pool); #end
		#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
		if (Platform.os() == 1 && OsThread.program != 0) OsThread.run(popMain);
		#end
		#if hxmc.dev
		helder.core.dev.Hot.framed();
		#end
		return true;
	}

	// (a static function is linked whether called or not: Apple's targets only)
	#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
	static var mainPool = Ptr.nil();

	// (the main thread's pool of a turn, pushed and popped outside any
	// callout: served from inside one (a WKWebView's run loop source while
	// the main thread reads input, OsThread.nested), a pop would take the
	// callout's own pool with it, so none is pushed there, and one pushed
	// outside is popped at the next turn's push)
	static function pushMain() {
		if (OsThread.nested()) return;
		if (!mainPool.isNull()) Runtime.objc_autoreleasePoolPop(mainPool);
		mainPool = Runtime.objc_autoreleasePoolPush();
	}

	static function popMain() {
		if (OsThread.nested() || mainPool.isNull()) return;
		Runtime.objc_autoreleasePoolPop(mainPool);
		mainPool = Ptr.nil();
	}
	#end

	// haxe.EventLoop's turn and the seconds to its next event (1e6: none,
	// below 0: one is due), with a haxe.Timer (HaxeLoop); its loop the
	// program's thread's too (eventAdopt)
	static var eventTurn:Null<Void->Void>;
	static var eventAdopt:Null<Bool->Void>;
	static var eventEnd:Null<Void->Void>;
	static var eventNext:Null<Void->Float>;
	@:ifFeature("haxe.Timer.new") static final events = HaxeLoop.install();

	static var settingsRefresh:Array<Void->Void> = [];
	static var settingsAt = 0.0;

	static function watchSettings(refresh:Void->Void)
		settingsRefresh.push(refresh);

	// Sample settings in a sleeping app, too, once it asks for them.
	static inline function settingsWait(seconds:Float):Float {
		if (settingsRefresh.length == 0 || background) return seconds;
		var next = Math.max(0, settingsAt - haxe.Timer.stamp());
		return seconds < 0 ? next : Math.min(seconds, next);
	}

	// (helder.core.async's loop, if made: what is ready, due timers; haxe.EventLoop's)
	static inline function loopTurn() {
		var l = MainLoop.main;
		if (l != null) l.turn(0);
		if (eventTurn != null) eventTurn();
		if (settingsRefresh.length != 0 && !background && haxe.Timer.stamp() >= settingsAt) {
			settingsAt = haxe.Timer.stamp() + 1;
			for (refresh in settingsRefresh) helder.core.async.Errors.guard(refresh, "settings");
		}
	}

	// (seconds bounded by the loops' timers and what they wait for)
	static inline function bounded(seconds:Float):Float {
		if (tasks.length > 0) return 0;
		// (a full collection due once the program has been quiet for IDLE: woken then, collectIdle)
		if (collectionDue()) {
			var quiet = Math.max(0, activeAt + IDLE - haxe.Timer.stamp());
			if (seconds < 0 || quiet < seconds) seconds = quiet;
		}
		var l = MainLoop.main;
		var s = l != null ? l.bound(seconds) : seconds;
		var next = eventNext != null ? eventNext() : 1e6;
		return next >= 1e6 || (s >= 0 && s <= next) ? s : Math.max(0, next);
	}

	// blocks until an event is pending or seconds pass, or helder.core.async's
	// loop has something to run (the browser: returns at once,
	// requestAnimationFrame paces the loop)
	public static function wait(seconds:Float) {
		#if helder.headless
		// (a headless run never sleeps: its clock is the frames')
		return;
		#end
		#if hxmc.dev
		// (hxmc dev: awake for the dev server's messages, which turn reads)
		if (seconds < 0 || seconds > 0.01) seconds = 0.01;
		#end
		// (iOS: the display link held while the app sleeps: no vsync wakes it; Android asks for none)
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1) IosWindow.pauseVsync(); #end
		seconds = settingsWait(seconds);
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1) IosWindow.wait(bounded(seconds)) else #end
		#if (!helder.os || helder.os == "macos") if (Platform.os() == 1) MacWindow.wait(bounded(seconds)) else #end
		#if (!helder.os || helder.os == "windows") if (Platform.os() == 2) WinWindow.wait(bounded(seconds)) else #end
		if (Platform.os() == 3) {} else
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) AndroidWindow.wait(bounded(seconds)) else #end
		#if ((!helder.os || helder.os == "linux") && !helder.headless) if (WaylandWindow.chosen) WaylandWindow.waitFor(seconds) else X11Window.waitFor(seconds); #else {} #end
	}

	public static function quit()
		running = false;

	// When the last window closes (Electron's window-all-closed). Not set, the app quits then; set, it goes on
	// without windows, macOS's way (its menu bar, its Dock icon; onReopen opens one again), until it quits (quit()).
	// Quit (Cmd-Q, the Dock's) quits either way. A window can hide rather than close in its own onClose.
	public static var onLastWindowClosed:Null<Void->Void> = null;

	// The app asked for with no window shown (macOS: its Dock icon clicked, applicationShouldHandleReopen;
	// Electron's activate): a window opened again
	public static var onReopen:Null<Void->Void> = null;

	static var hadWindow = false;
	static var told = false;

	@:allow(helder.platform) static function reopened()
		if (onReopen != null) helder.core.async.Errors.guard(onReopen, "reopen");

	// whether the system's appearance is dark: the browser's
	// prefers-color-scheme, macOS's AppleInterfaceStyle, iOS's trait collection, Windows'
	// AppsUseLightTheme (0), GTK's settings on Linux (GTK_THEME ending in
	// :dark, gtk-application-prefer-dark-theme or a dark theme's name in
	// settings.ini); cheap enough to ask now and then
	// whether the system shows scrollbars only while scrolling, over the
	// content (macOS's overlay scrollers; elsewhere, and on macOS's "Always",
	// false)
	public static function overlayScrollbars():Bool {
		#if helder.headless
		return false;
		#end
		#if (!helder.os || helder.os == "macos") if (Platform.os() == 1 && Platform.apple() < 1) return @:privateAccess MacWindow.overlayScrollbars(); #end
		return false;
	}

	// (Settings.dark's source: the system's appearance, asked now)
	@:noCompletion public static function prefersDark():Bool {
		#if helder.headless
		return helder.platform.headless.Headless.run.dark;
		#end
		#if (!helder.os || helder.os == "web") if (Platform.os() == 3) return helder.platform.web.Dom.prefers_dark() == 1; #end
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1) return IosWindow.dark(); #end
		#if (!helder.os || helder.os == "macos")
		if (Platform.os() == 1) {
			var key = helder.platform.apple.objc.ObjC.str("AppleInterfaceStyle");
			var v = helder.platform.apple.objc.Msg.idPtr(helder.platform.apple.objc.Msg.id(helder.platform.apple.objc.ObjC.cls("NSUserDefaults"), helder.platform.apple.objc.ObjC.sel("standardUserDefaults")),
				helder.platform.apple.objc.ObjC.sel("stringForKey:"), key);
			helder.platform.apple.objc.ObjC.release(key);
			var s = v.isNull() ? null : helder.platform.apple.objc.ObjC.string(v);
			return s != null && s.toLowerCase() == "dark";
		}
		#end
		#if (!helder.os || helder.os == "windows")
		if (Platform.os() == 2) return Arena.scopedValue(a -> {
			var data:Ptr<Int32> = a.alloc(4), size:Ptr<Int32> = a.alloc(4);
			size.value = 4;
			// (HKEY_CURRENT_USER, RRF_RT_REG_DWORD)
			var hkcu = Ptr.ofI64(haxe.Int64.make(0xFFFFFFFF, 0x80000001));
			var r = helder.platform.windows.User32.Advapi32.RegGetValueW(hkcu, a.wstring("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
				a.wstring("AppsUseLightTheme"), 0x10, Ptr.nil(), data, size);
			r == 0 && data.value == 0;
		});
		#end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) return AndroidWindow.night(); #end
		var gtk = Sys.getEnv("GTK_THEME");
		if (gtk != null) return StringTools.endsWith(gtk.toLowerCase(), ":dark") || gtk.toLowerCase().indexOf("dark") >= 0;
		var home = Sys.getEnv("HOME");
		var ini = try sys.io.File.getContent((Sys.getEnv("XDG_CONFIG_HOME") ?? home + "/.config") + "/gtk-3.0/settings.ini") catch (e:Dynamic) "";
		for (line in ini.split("\n")) {
			var l = StringTools.replace(StringTools.trim(line), " ", "").toLowerCase();
			if (l == "gtk-application-prefer-dark-theme=1" || l == "gtk-application-prefer-dark-theme=true") return true;
			if (StringTools.startsWith(l, "gtk-theme-name=") && l.indexOf("dark") >= 0) return true;
		}
		return false;
	}
}
