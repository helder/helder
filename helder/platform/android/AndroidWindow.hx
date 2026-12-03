package helder.platform.android;

import helder.app.os.App;
import helder.app.os.AppAudio;
import helder.core.input.EventKind;
import helder.core.input.Mods;
import helder.core.input.Pointer;
import helder.core.input.PointerType;
import helder.app.os.Pointers;
import helder.gfx.Surface;
import helder.core.input.TextKind;
import helder.app.os.Window;
import helder.core.input.Event;
import helder.platform.android.Native;
import hxmc.Platform;
import hxmc.unsafe.*;

// helder.app.os.Window on Android: the activity's one window (NativeActivity's
// ANativeWindow), full screen; its title and size are the system's. The
// program's thread (Activity: hxmc's runtime runs there) waits for the
// native window when the Window is made (one with a size), then App.run
// polls the looper: the commands of the activity's callbacks (Activity)
// and the input the UI thread read from the input queue (Activity.onInput:
// finished there at once, so the system's input never waits for a frame;
// routed there to the window's compositor too, routeRecord, so that it
// scrolls while the program is busy).
// Every finger and pen is a pointer (Pointers: Pointer* events, their
// history as samples, their times the events', a cancel when the system
// takes them), and nothing else: no mouse events or scrolls are made of
// them; keys come as X11 KeySyms like the
// other systems' (Back is Escape: the system still finishes the activity), with
// TextInput for the printable ones; with text input on and enabled
// (TextInput.enable: helder.engine.ui's UiWindow does), the soft keyboard and the
// input method's commits and compositions. When the system takes the window (the
// app goes to the background) the Surface is lost (Surface.lost: the GPU
// back end lets go of it before the callback returns) and a Suspend event
// comes; with a new window, once it has a size, Resume at that size. (At
// a launch a window can come without a size yet, or be replaced as soon
// as it came: nothing is made on one until it has a size. The activity
// itself can be destroyed and made again then (a relaunch: Activity), its
// window with it: only a finishing activity ends the wait.)
// While paused or without a window App.run sleeps in the looper; otherwise
// its frames are the display's (Vsync: Choreographer's on this thread).
// The safe area (Window.safeTop...: the system's bars and a display
// cutout over the window, Insets through JNI) is measured again when the
// window, its size, its content rect or the configuration changes: a
// Resize when it did; the density (Window.scale) when the configuration
// changes: ScaleChange when it did. Immersive (Window.immersive): the
// bars hidden (Insets.immerse).
// (hxmc dev's host: the window, the input queue and the pause are the
// host's, kept for the next build: helder.app.dev.HostedMacro)
#if hxmc.dev_host
@:build(helder.app.dev.HostedMacro.shared(40, 8))
#end
@:hxmc.android @:allow(helder.app.os, helder.platform, helder.web.Preferences)
@:hxmc.unsafe(gc)
class AndroidWindow {
	// what reads the activity's intent again when it is back (a notification's tap)
	public static final resumed:Array<Void->Void> = [];

	static var current:Null<AndroidWindow> = null;
	static var queue:Ptr = Ptr.nil();
	// (a motion event's record, copied out of Activity's)
	static var motionCopy:Ptr = Ptr.nil();
	static var window:Ptr = Ptr.nil();
	static var paused:Bool = false;
	static final event = new Event();
	// the pointers' times from this event's (ns)
	static var since:Int64 = 0;
	static var timed:Bool = false;
	// whether App.onBack took the back key's press (then its release too)
	static var backTaken = false;
	// text input (TextInput, in the programs that enable it): on or off, its
	// events waiting for this thread
	@:allow(helder.platform.android) static var textInputHook:Null<(on:Bool, x:Int, y:Int, width:Int, height:Int) -> Void> = null;
	@:allow(helder.platform.android) static var textKindHook:Null<TextKind->Void> = null;
	@:allow(helder.platform.android) static var textContextHook:Null<(text:String, start:Int, end:Int) -> Void> = null;
	@:allow(helder.platform.android) static var textEvents:Null<((kind:EventKind, text:String, a:Int, b:Int) -> Void)->Void> = null;
	// what else hands the program's thread its events at each pump (a web
	// view's, helder.engine.ui.platform.android.AndroidWebView: woken by MainThread.wake)
	public static final pumped:Array<Void->Void> = [];
	// a pad's keys and motion (Gamepads, once enabled: AndroidGamepads); a
	// key it takes is no UI key (true: handled)
	static var padKey:Null<Ptr->Bool> = null;
	static var padMotion:Null<Ptr->Void> = null;
	// a new activity in the running process (Glue: the content moves to it)
	@:allow(helder.platform.android) static var recreated:Null<Void->Void> = null;

	final owner:Window;
	final surface:Surface;
	var suspended = false;
	// pixels per point (the density's), the safe area's insets in pixels
	var scale = 1.0;
	var safeTop = 0;
	var safeLeft = 0;
	var safeBottom = 0;
	var safeRight = 0;
	var immersive = false;
	// (Insets.take's: left, top, right, bottom, the keyboard's height)
	final insets = [0, 0, 0, 0, 0];
	var keyboard = 0;

	function new(owner:Window, title:String, width:Int, height:Int) {
		// (a constant test: Type.createInstance and reflection lower a class's
		// methods on every target, and libandroid stays out of the others' links)
		if (Platform.target() >= 9) {
			if (current != null) throw "helder.app.os: Android has one window, the activity's";
			this.owner = owner;
			// (the activity's window: the program waits for it, through the
			// activity's commands, until it has a size; current once there is a surface)
			log("Window: waiting for the activity's window", window);
			while (!ready() && Activity.destroyed == 0)
				pump(-1, null);
			if (!ready()) throw "helder.app.os: the activity finished before its window came";
			var w = Android.ANativeWindow_getWidth(window), h = Android.ANativeWindow_getHeight(window);
			log("Window: the activity's window, ready", window);
			surface = new Surface(Android, Ptr.nil(), window, w, h);
			scale = density();
			// (the first safe area before the first frame: the main thread asked and waited for)
			MainThread.run(Insets.measure);
			takeInsets(this);
			current = this;
			#if !hxmc.dev_host
			// (not a dev host's: a build gone would leave the UI thread calling into its library)
			Activity.router = Callback.addr(routeRecord);
			#end
			#if helder.fullscreen
			setImmersive(this, true);
			#end
		} else throw "helder.app.os: AndroidWindow is Android's";
	}

	// pixels per point: the screen's density over 160 dpi (the system's dp)
	static function density():Float {
		var a = Activity.activity;
		if (a.isNull()) return 1;
		var c = Android.AConfiguration_new();
		Android.AConfiguration_fromAssetManager(c, Mem.getPtr(a, 64)); // ANativeActivity.assetManager
		var d = Android.AConfiguration_getDensity(c);
		Android.AConfiguration_delete(c);
		return d <= 0 || d == 0xffff ? 1 : d / 160;
	}

	// the insets measured since the last (Insets): whether they changed
	// (statics, as what calls Insets and MainThread here: an instance method
	// is compiled on every target that has the class's type)
	static function takeInsets(w:AndroidWindow):Bool {
		var insets = w.insets;
		if (!Insets.take(insets)) return false;
		var changed = insets[0] != w.safeLeft || insets[1] != w.safeTop || insets[2] != w.safeRight || insets[3] != w.safeBottom || insets[4] != w.keyboard;
		w.safeLeft = insets[0];
		w.safeTop = insets[1];
		w.safeRight = insets[2];
		w.safeBottom = insets[3];
		w.keyboard = insets[4];
		w.owner.keyboardChanged(w.keyboard / w.scale, 0);
		return changed;
	}

	// Window.immersive: the system's bars hidden, or shown (the main thread's; the insets measured again)
	static function setImmersive(w:AndroidWindow, on:Bool) {
		w.immersive = on;
		MainThread.post(() -> Insets.immerse(on));
		Insets.ask();
	}

	// the system's night mode (Configuration.uiMode's night bits: 2 yes)
	static function night():Bool {
		var a = Activity.activity;
		if (a.isNull()) return false;
		var c = Android.AConfiguration_new();
		Android.AConfiguration_fromAssetManager(c, Mem.getPtr(a, 64));
		var n = Android.AConfiguration_getUiModeNight(c);
		Android.AConfiguration_delete(c);
		return n == 2;
	}

	function destroy() {
		current = null;
		Activity.router = Ptr.nil();
		#if hxmc.dev_host
		// (handing over to the next build: the activity goes on)
		if (helder.core.dev.Hosted.handingOver) return;
		#end
		// (a constant test: kept by reflection, a method of this class is lowered
		// on the other targets too, and libandroid stays out of their links)
		if (Platform.target() >= 9)
			if (Activity.destroyed == 0 && !Activity.activity.isNull()) Android.ANativeActivity_finish(Activity.activity);
	}

	// the native window is there and has a size (the system's resize
	// callback comes when a 0x0 one gets one)
	static function ready():Bool
		return !window.isNull() && Android.ANativeWindow_getWidth(window) > 0 && Android.ANativeWindow_getHeight(window) > 0;

	// whether a frame can be drawn now
	static function drawable():Bool
		return current != null && !current.suspended && !window.isNull() && !paused;

	// the pending commands and input, without waiting
	static function poll(onEvent:Event->Void)
		pump(0, onEvent);

	// waits until the looper has something, at most seconds (< 0: no limit)
	static function wait(seconds:Float) {
		Looper.ALooper_pollOnce(seconds < 0 ? -1 : Std.int(seconds * 1000), Ptr.nil(), Ptr.nil(), Ptr.nil());
	}

	// handles what the looper has: once it waited timeout ms (-1: until
	// something comes), then whatever else is ready (a window's destroy
	// right after its create among it)
	static function pump(timeout:Int, onEvent:Null<Event->Void>) {
		var t = timeout;
		while (true) {
			var id = Looper.ALooper_pollOnce(t, Ptr.nil(), Ptr.nil(), Ptr.nil());
			t = 0;
			if (id == Activity.LOOPER_COMMANDS) {
				var cmd = Activity.next();
				if (cmd >= 0) command(cmd, onEvent);
			} else if (id < 0 && id != -1) break; // (ALOOPER_POLL_TIMEOUT, _ERROR; -1: woken)
		}
		// (the input the UI thread read: it wakes the looper)
		input(onEvent);
		if (textEvents != null) textEvents((kind, text, a, b) -> if (kind == KeyDown || kind == KeyUp) keyEvent(onEvent, kind, a, b) else dispatch(onEvent, kind, a, b, text));
		for (f in pumped)
			f();
		// (a new window with a size: Resume; a size the system changed, or its safe area: Resize)
		var w = current;
		if (w == null || !ready()) return;
		var nw = Android.ANativeWindow_getWidth(window), nh = Android.ANativeWindow_getHeight(window);
		var inset = takeInsets(w);
		if (w.suspended) {
			w.suspended = false;
			log("Window: Resume", window);
			w.surface.reattach(window, nw, nh);
			dispatch(onEvent, Resume, nw, nh);
		} else if (nw != w.surface.width || nh != w.surface.height || inset) {
			log("Window: Resize", window);
			w.surface.resized(nw, nh);
			dispatch(onEvent, Resize, nw, nh);
		}
	}

	static function dispatch(onEvent:Null<Event->Void>, kind:EventKind, x = 0, y = 0, text = "") {
		if (onEvent == null || current == null) return;
		var e = event;
		e.kind = kind;
		e.window = current.owner;
		e.x = x;
		e.y = y;
		e.button = 0;
		e.mods = 0;
		e.text = text;
		e.routed = e.gesture = 0;
		onEvent(e);
	}

	// a key the input method sent (TextInput: its KeySym, modifiers)
	static function keyEvent(onEvent:Null<Event->Void>, kind:EventKind, key:Int, mods:Int) {
		if (onEvent == null || current == null) return;
		var e = event;
		e.kind = kind;
		e.window = current.owner;
		e.key = key;
		e.mods = mods;
		e.text = "";
		Window.routed(e);
		onEvent(e);
	}

	// Window.startTextInput, stopTextInput: the keyboard and the input method
	// (TextInput, once enabled: otherwise only the input queue's keys)
	function textInput(on:Bool, x:Int, y:Int, width:Int, height:Int)
		if (textInputHook != null) textInputHook(on, x, y, width, height);

	// Window.textKind: the input method's EditorInfo (TextInput)
	function textKind(k:TextKind)
		if (textKindHook != null) textKindHook(k);

	// Window.textContext: the text the input method reads and edits (TextInput)
	function textContext(text:String, start:Int, end:Int)
		if (textContextHook != null) textContextHook(text, start, end);

	// one command of the activity's callbacks (Activity), acknowledged once
	// its state is taken
	static function command(cmd:Int, onEvent:Null<Event->Void>) {
		var w = current;
		switch cmd {
			case Activity.WINDOW_CREATED:
				// (used once it has a size: pump)
				window = Activity.take(true);
				log("window created", window);
				Activity.acknowledge();
				if (w != null) Insets.ask();
			case Activity.WINDOW_DESTROYED:
				// (the GPU lets go of the window before the callback returns;
				// the Surface keeps no handle to it)
				log("window destroyed", window);
				var suspend = w != null && !w.suspended;
				// (the window's pointers let go: their cancels)
				if (w != null) Pointers.cancelAll(w.owner, event, onEvent);
				if (suspend) {
					w.suspended = true;
					var lost = w.surface.lost;
					if (lost != null) lost();
					w.surface.reattach(Ptr.nil(), w.surface.width, w.surface.height);
				}
				window = Ptr.nil();
				Activity.acknowledge();
				if (suspend) dispatch(onEvent, Suspend);
			// (the queue is read on the UI thread: Activity.onInput)
			case Activity.INPUT_CREATED:
				queue = Activity.take(false);
				Activity.acknowledge();
			case Activity.INPUT_DESTROYED:
				// (what it read, its keys finished, before the queue goes)
				input(onEvent);
				queue = Ptr.nil();
				Activity.acknowledge();
			case Activity.PAUSE:
				log("command: pause", window);
				paused = true;
				Activity.acknowledge();
				if (AppAudio.hold != null) AppAudio.hold(true);
				App.lifecycle(true);
			case Activity.RESUME:
				log("command: resume", window);
				paused = false;
				Activity.acknowledge();
				if (AppAudio.hold != null) AppAudio.hold(false);
				App.lifecycle(false);
				#if helder.links
				// (a deep link it was started or brought back with: org.hxmc.Main's intent)
				Links.check();
				#end
				for (f in resumed)
					f();
			case Activity.GONE:
				// (its window and input queue went before: commands of their own)
				log("command: activity gone, not finishing", window);
				Activity.acknowledge();
			case Activity.CREATED:
				log("command: a new activity", window);
				Activity.acknowledge();
				if (recreated != null) recreated();
			case Activity.DESTROY:
				log("command: destroy (finishing)", window);
				Activity.acknowledge();
				// (the window's close: the program decides, App ends without windows)
				dispatch(onEvent, Close);
				if (w != null) {
					w.owner.close();
					App.quit();
				}
			case Activity.REDRAW | Activity.CONTENT_RECT | Activity.CONFIG | Activity.RESIZED:
				if (cmd == Activity.RESIZED) log("command: window resized", window);
				Activity.acknowledge();
				// (the bars, the cutout, a rotation: the safe area again, a Resize once it came if it changed)
				if (cmd != Activity.REDRAW && w != null) Insets.ask();
				if (cmd == Activity.CONFIG && w != null) {
					var s = density();
					if (s != w.scale) {
						w.scale = s;
						dispatch(onEvent, ScaleChange);
					}
				}
				dispatch(onEvent, Redraw);
			case Activity.LOW_MEMORY:
				log("command: low memory", window);
				Activity.acknowledge();
				App.lowMemory();
			case _:
				Activity.acknowledge();
		}
	}

	// the window's lifecycle in logcat (debug level, tag helder.app.os: not the program's output)
	static function log(what:String, w:Ptr)
		Arena.scoped(a -> Log.__android_log_write(3, Mem.cstr("helder.os"),
			a.cstring(w.isNull() ? what : what + " " + Android.ANativeWindow_getWidth(w) + "x" + Android.ANativeWindow_getHeight(w))));

	// the input the UI thread read from the queue (Activity.onInput), in
	// order: a motion event's copy (taken out first, its slot free for the
	// next), a key's event (finished here: whether it was handled)
	static function input(onEvent:Null<Event->Void>) {
		while (true) {
			var r = Activity.peekInput();
			if (r.isNull()) break;
			var type = Mem.getI32(r, 0);
			if (type == 2) { // AINPUT_EVENT_TYPE_MOTION
				if (motionCopy.isNull()) motionCopy = LibC.malloc(Activity.INPUT_RECORD);
				LibC.memcpy(motionCopy, r, Activity.INPUT_RECORD);
				Activity.popInput();
				motion(motionCopy, onEvent);
			} else if (type == 3) {
				if (padMotion != null) padMotion(r);
				Activity.popInput();
			} else {
				var ev = Mem.getPtr(r, 32), q = Mem.getPtr(r, 40);
				Activity.popInput();
				Android.AInputQueue_finishEvent(q, ev, padKey != null && padKey(ev) ? 1 : key(ev, onEvent));
			}
		}
	}

	// a motion event (its copy, Activity's record): every pointer in it
	// (Pointers: their slots, their events; the history's samples)
	static function motion(r:Ptr, onEvent:Null<Event->Void>) {
		var raw = Mem.getI32(r, 4);
		var action = raw & 0xff, index = (raw >> 8) & 0xff;
		var time = ms(Mem.getI64(r, 16));
		var w = current, e = event;
		if (w == null) return;
		var count = Mem.getI32(r, 12);
		switch action {
			case 0 | 5 if (index < count): // AMOTION_EVENT_ACTION_DOWN, _POINTER_DOWN: the pointer at index
				var p = Pointers.press(w.owner, pointerId(r, index), tool(r, index), pointerX(r, index), pointerY(r, index), pressure(r, index), time);
				if (p != null) send(onEvent, PointerDown, p, 1, r, index);
			case 2: // AMOTION_EVENT_ACTION_MOVE: every pointer, its history first
				var history = Mem.getI32(r, 24);
				for (i in 0...count) {
					var p = Pointers.find(pointerId(r, i), tool(r, i));
					if (p != null) {
						var x = pointerX(r, i), y = pointerY(r, i);
						if (x != p.x || y != p.y) {
							for (h in 0...history) {
								var s = r.add(Activity.INPUT_SAMPLE + h * 88);
								@:privateAccess p.sample(Mem.getF32(s, 8 + i * 8), Mem.getF32(s, 12 + i * 8), ms(Mem.getI64(s, 0)));
							}
							@:privateAccess p.moveTo(x, y, pressure(r, i), time);
							send(onEvent, PointerMove, p, 0, r, i);
						}
					}
				}
			case 1 | 6 if (index < count): // AMOTION_EVENT_ACTION_UP, _POINTER_UP (FLAG_CANCELED: a palm, API 33)
				var p = Pointers.find(pointerId(r, index), tool(r, index));
				if (p != null) {
					var cancelled = Mem.getI32(r, 8) & 0x20 != 0;
					@:privateAccess p.moveTo(pointerX(r, index), pointerY(r, index), p.pressure, time);
					Pointers.lift(p, cancelled, time);
					send(onEvent, cancelled ? PointerCancel : PointerUp, p, cancelled ? 0 : 1, r, index);
				}
			case 3: // AMOTION_EVENT_ACTION_CANCEL: every one (the compositor's own told: routed)
				Pointers.cancelAll(w.owner, e, onEvent == null ? null : c -> {
					if (Mem.getI32(r, Activity.INPUT_ROUTED) == 1) c.routed = c.gesture = 0 else Window.routed(c);
					onEvent(c);
				});
			case _:
		}
	}

	// (a record's pointer i: its id, x, y)
	static inline function pointerId(r:Ptr, i:Int):Int
		return Mem.getI32(r, Activity.INPUT_POINTER + i * 20);

	static inline function pointerX(r:Ptr, i:Int):Float
		return Mem.getF32(r, Activity.INPUT_POINTER + i * 20 + 8);

	static inline function pointerY(r:Ptr, i:Int):Float
		return Mem.getF32(r, Activity.INPUT_POINTER + i * 20 + 12);

	// a pointer's event (Pointers), pointer i of record r: as the UI thread
	// routed it (routeRecord), else routed now
	static function send(onEvent:Null<Event->Void>, kind:EventKind, p:Pointer, button:Int, r:Ptr, i:Int) {
		if (onEvent == null) return;
		var e = event;
		Pointers.fill(e, kind, p, button);
		if (Mem.getI32(r, Activity.INPUT_ROUTED) == 1) {
			e.routed = Mem.getI32(r, Activity.INPUT_ROUTED + 4 + i * 8);
			e.gesture = Mem.getI32(r, Activity.INPUT_ROUTED + 8 + i * 8);
		} else
			Window.routed(e);
		onEvent(e);
	}

	// (the UI thread's, as Activity.onInput copied record r: its pointers
	// routed to the window's compositor at once, so that scrolling goes on
	// while the program is busy (helder.engine.ui.layers.Compositor), the answers
	// kept in the record for the program's events of it (send). Pointers of
	// its own, by the system's ids: Pointers' slots are the program's,
	// filled as it takes each record)
	@:hxmc.callback static function routeRecord(r:Ptr):Void {
		var w = current;
		if (w == null || w.owner.route == null) return;
		var route = w.owner.route, e = routing, raw = Mem.getI32(r, 4), count = Mem.getI32(r, 12);
		var action = raw & 0xff, index = (raw >> 8) & 0xff;
		e.window = w.owner;
		inline function one(i:Int, kind:EventKind, x:Float, y:Float, ns:Int64) {
			var id = pointerId(r, i), p = routePointers.get(id);
			if (p == null) routePointers.set(id, p = @:privateAccess new Pointer(id + 1));
			@:privateAccess {
				p.type = tool(r, i);
				p.window = w.owner;
				p.x = x;
				p.y = y;
				p.time = ms(ns);
			}
			Pointers.fill(e, kind, p);
			route(e);
			Mem.setI32(r, Activity.INPUT_ROUTED + 4 + i * 8, e.routed);
			Mem.setI32(r, Activity.INPUT_ROUTED + 8 + i * 8, e.gesture);
		}
		var time = Mem.getI64(r, 16);
		switch action {
			case 0 | 5 if (index < count):
				one(index, PointerDown, pointerX(r, index), pointerY(r, index), time);
			case 2:
				// (its history first, each sample a move: a fling's speed)
				var history = Mem.getI32(r, 24);
				for (i in 0...count) {
					for (h in 0...history) {
						var s = r.add(Activity.INPUT_SAMPLE + h * 88);
						one(i, PointerMove, Mem.getF32(s, 8 + i * 8), Mem.getF32(s, 12 + i * 8), Mem.getI64(s, 0));
					}
					one(i, PointerMove, pointerX(r, i), pointerY(r, i), time);
				}
			case 1 | 6 if (index < count):
				one(index, Mem.getI32(r, 8) & 0x20 != 0 ? PointerCancel : PointerUp, pointerX(r, index), pointerY(r, index), time);
			case 3:
				for (i in 0...count)
					one(i, PointerCancel, pointerX(r, i), pointerY(r, i), time);
			case _:
		}
		Mem.setI32(r, Activity.INPUT_ROUTED, 1);
	}

	static final routing = new Event();
	static final routePointers = new Map<Int, Pointer>();

	// AMOTION_EVENT_TOOL_TYPE_STYLUS, _ERASER: a pen; _MOUSE the mouse; else a finger
	static function tool(r:Ptr, i:Int):PointerType
		return switch Mem.getI32(r, Activity.INPUT_POINTER + i * 20 + 4) {
			case 2 | 4: Pen;
			case 3: Mouse;
			case _: Touch;
		}

	// (a finger's force, 0 to 1: the screen's estimate where it has none)
	static inline function pressure(r:Ptr, i:Int):Float
		return Math.min(1, Mem.getF32(r, Activity.INPUT_POINTER + i * 20 + 16));

	// an event's time in ms since the first one's (a drag's speed, even when a frame read several)
	static function ms(ns:Int64):Float {
		if (!timed) {
			since = ns;
			timed = true;
		}
		var d = ns - since;
		return ((d >> 20).toInt() * 1048576.0 + (d & 0xFFFFF).toInt()) / 1e6;
	}

	static function key(ev:Ptr, onEvent:Null<Event->Void>):Int {
		var down = Android.AKeyEvent_getAction(ev) == 0; // AKEY_EVENT_ACTION_DOWN (1: up, 2: multiple)
		var code = Android.AKeyEvent_getKeyCode(ev);
		var meta = Android.AKeyEvent_getMetaState(ev);
		// (Back with App.onBack: asked on its press, not an Escape; taken, its
		// release too; otherwise both the system's, which tracks the press
		// and on the release finishes the activity or sends the task back.
		// The gesture's back is this key while the manifest does not opt in
		// to predictive back: enableOnBackInvokedCallback, targetSdk 35)
		if (code == 4 && App.onBack != null) {
			if (down) {
				if (Android.AKeyEvent_getRepeatCount(ev) == 0) backTaken = App.back();
				return backTaken ? 1 : 0;
			}
			var taken = backTaken;
			backTaken = false;
			return taken ? 1 : 0;
		}
		var sym = keySym(code);
		if (sym == 0 || onEvent == null || current == null) return 0;
		var e = event;
		e.kind = down ? KeyDown : KeyUp;
		e.window = current.owner;
		e.key = sym;
		e.mods = modsOf(meta);
		e.text = "";
		Window.routed(e);
		onEvent(e);
		e.routed = e.gesture = 0;
		if (down && sym < 0x100 && e.mods & (Mods.CONTROL | Mods.ALT | Mods.META) == 0) {
			var c = (e.mods & Mods.SHIFT) != 0 && sym >= "a".code && sym <= "z".code ? sym - 32 : sym;
			e.kind = TextInput;
			e.text = String.fromCharCode(c);
			onEvent(e);
		}
		// (Back: also the system's, which finishes the activity)
		return code == 4 ? 0 : 1;
	}

	// a key event's meta state as Mods (META_SHIFT_ON 1, META_ALT_ON 2, META_CTRL_ON 0x1000, META_META_ON 0x10000)
	static function modsOf(meta:Int):Int
		return ((meta & 0x1) != 0 ? Mods.SHIFT : 0) | ((meta & 0x1000) != 0 ? Mods.CONTROL : 0) | ((meta & 0x2) != 0 ? Mods.ALT : 0)
			| ((meta & 0x10000) != 0 ? Mods.META : 0);

	// an Android key code as the X11 KeySym the other systems report (0: none)
	static function keySym(code:Int):Int {
		if (code >= 29 && code <= 54) return "a".code + code - 29; // AKEYCODE_A..Z
		if (code >= 7 && code <= 16) return "0".code + code - 7; // AKEYCODE_0..9
		return switch code {
			case 4 | 111: 0xFF1B; // BACK, ESCAPE
			case 66 | 160: 0xFF0D; // ENTER, NUMPAD_ENTER
			case 67: 0xFF08; // DEL (backspace)
			case 112: 0xFFFF; // FORWARD_DEL
			case 61: 0xFF09; // TAB
			case 62: " ".code;
			case 21: 0xFF51; // DPAD_LEFT
			case 19: 0xFF52; // DPAD_UP
			case 22: 0xFF53; // DPAD_RIGHT
			case 20: 0xFF54; // DPAD_DOWN
			case 122: 0xFF50; // MOVE_HOME
			case 123: 0xFF57; // MOVE_END
			case 92: 0xFF55; // PAGE_UP
			case 93: 0xFF56; // PAGE_DOWN
			case 55: ",".code;
			case 56: ".".code;
			case 69: "-".code;
			case 70: "=".code;
			case 71: "[".code;
			case 72: "]".code;
			case 73: "\\".code;
			case 74: ";".code;
			case 75: "'".code;
			case 76: "/".code;
			case 68: "`".code;
			case 59: 0xFFE1; // SHIFT_LEFT
			case 60: 0xFFE2;
			case 113: 0xFFE3; // CTRL_LEFT
			case 114: 0xFFE4;
			case 57: 0xFFE9; // ALT_LEFT
			case 58: 0xFFEA;
			case _: 0;
		}
	}
}
