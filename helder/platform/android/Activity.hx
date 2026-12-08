package helder.platform.android;

import helder.platform.android.Native;
import hxmc.unsafe.*;
import helder.app.os.VTable;
import hxmc.NativeThread;

// The NativeActivity glue (what the NDK's android_native_app_glue does in
// C, in no-GC Haxe): Android loads the app's lib<name>.so and calls its
// export ANativeActivity_onCreate on the activity's main (UI) thread, which
// sets the activity's callbacks, sends what the app prints (stdout,
// stderr) to logcat, and starts a thread of its own for the program: the
// runtime starts there (hxmc's generated main: rt_init, the program's main
// on its big stack), with a looper (ALooper) watching a pipe of commands
// from the callbacks. The callbacks run on the UI thread, which the runtime
// does not know: they write a command and, for the ones whose state the
// program must have taken (a window created or about to go, an input queue,
// pause, destroy), wait until the program's thread has handled it
// (AndroidWindow.command: Window, App). Everything here is plain memory
// and C calls: the collector is not involved.
// An activity can be destroyed and made again in the same process without
// finishing (a relaunch: ActivityThread's on an ApplicationInfo change,
// which the manifest's configChanges do not prevent): only a finishing
// one ends the program (destroyed); otherwise its window goes as any
// window does and the new activity's comes. Each callback is logged at the
// debug level under the tag helder.app.os (with the window's size, the content's
// rect), so logcat shows the order things came in.
// Under helder dev (-D hxmc.dev-host, no reloads) the APK's
// library is the dev host: its statics live in the host's state block
// (helder.app.dev.HostedMacro), shared with each build loaded into the process
// later, and once the program's main returns having handed over (the next
// build's library named, in the app's files), the program's thread loads
// that library and runs its program there, with the same looper, window,
// input queue and activity.
#if hxmc.dev_host
@:build(helder.app.dev.HostedMacro.shared(16, 24))
#end
// (kept, with its export, for Android only: @:hxmc.android leaves a class
// out of other targets only in hxmc's own packages)
@:hxmc.android #if (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64") @:keep #end
class Activity {
	// the commands (one byte each through the pipe)
	public static inline var WINDOW_CREATED = 1;
	public static inline var WINDOW_DESTROYED = 2;
	public static inline var INPUT_CREATED = 3;
	public static inline var INPUT_DESTROYED = 4;
	public static inline var RESIZED = 5;
	public static inline var REDRAW = 6;
	public static inline var CONTENT_RECT = 7;
	public static inline var CONFIG = 8;
	public static inline var PAUSE = 9;
	public static inline var RESUME = 10;
	public static inline var START = 11;
	public static inline var STOP = 12;
	public static inline var FOCUS_GAINED = 13;
	public static inline var FOCUS_LOST = 14;
	public static inline var LOW_MEMORY = 15;
	public static inline var DESTROY = 16;
	// the activity destroyed without finishing (recreated: a relaunch, such
	// as the one an app's first launch after its install can get when the
	// system updates its ApplicationInfo; a configuration change the manifest
	// does not take), and a new activity made in the running process
	public static inline var GONE = 17;
	public static inline var CREATED = 18;

	// the looper's identifiers of the pipe and of the input queue
	public static inline var LOOPER_COMMANDS = 1;
	public static inline var LOOPER_INPUT = 2;

	// (a program's main calls it so that this class, and so its
	// ANativeActivity_onCreate, is linked)
	public static function link() {}

	public static var activity:Ptr;
	// the native window and input queue the last command handed over
	// (under the lock; read by the program's thread when it handles it)
	public static var pendingWindow:Ptr;
	public static var pendingQueue:Ptr;
	public static var looper:Ptr;
	// the main thread's (MainThread)
	public static var mainLooper:Ptr;
	public static var commandRead:Int;
	static var commandWrite:Int;
	static var lock:Ptr;
	static var cond:Ptr;
	// commands sent, and handled by the program's thread
	static var sent:Int;
	static var handled:Int;
	// the program's thread runs (its looper is ready), its main has returned
	static var running:Int;
	static var done:Int;
	public static var destroyed:Int;
	static var logRead:Int;
	static var logWrite:Int;
	static var logThreadId:Int64;

	// ---- the UI thread

	// the library's entry: NativeActivity calls it with the activity (its
	// saved state is not kept: a restarted activity starts afresh), again
	// for each new activity while the process lives
	#if (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64") @:hxmc.export("ANativeActivity_onCreate") #end
	@:hxmc.noGc static function onCreate(a:Ptr, saved:Ptr, savedSize:Int64):Void {
		lifecycle(lock.isNull() ? Mem.cstr("onCreate") : Mem.cstr("onCreate: a new activity in the running process"));
		var cb = Mem.getPtr(a, 0); // ANativeActivity.callbacks
		// (ANativeActivityCallbacks: onStart, onResume, onSaveInstanceState,
		// onPause, onStop, onDestroy, onWindowFocusChanged,
		// onNativeWindowCreated, onNativeWindowResized,
		// onNativeWindowRedrawNeeded, onNativeWindowDestroyed,
		// onInputQueueCreated, onInputQueueDestroyed, onContentRectChanged,
		// onConfigurationChanged, onLowMemory)
		Mem.setPtr(cb, 0, Callback.addr(onStart));
		Mem.setPtr(cb, 8, Callback.addr(onResume));
		Mem.setPtr(cb, 16, Callback.addr(onSaveInstanceState));
		Mem.setPtr(cb, 24, Callback.addr(onPause));
		Mem.setPtr(cb, 32, Callback.addr(onStop));
		Mem.setPtr(cb, 40, Callback.addr(onDestroy));
		Mem.setPtr(cb, 48, Callback.addr(onWindowFocusChanged));
		Mem.setPtr(cb, 56, Callback.addr(onNativeWindowCreated));
		Mem.setPtr(cb, 64, Callback.addr(onNativeWindowResized));
		Mem.setPtr(cb, 72, Callback.addr(onNativeWindowRedrawNeeded));
		Mem.setPtr(cb, 80, Callback.addr(onNativeWindowDestroyed));
		Mem.setPtr(cb, 88, Callback.addr(onInputQueueCreated));
		Mem.setPtr(cb, 96, Callback.addr(onInputQueueDestroyed));
		Mem.setPtr(cb, 104, Callback.addr(onContentRectChanged));
		Mem.setPtr(cb, 112, Callback.addr(onConfigurationChanged));
		Mem.setPtr(cb, 120, Callback.addr(onLowMemory));
		activity = a;
		#if hxmc.dev_host
		// (the app's files directory: where the dev server's builds are written, and the snapshot)
		var files = Mem.getPtr(a, 32);
		if (!files.isNull()) helder.core.dev.Hosted.set(helder.core.dev.Hosted.FILES, files);
		#end
		if (lock.isNull()) {
			// (once per process: the runtime starts once; the manifest keeps
			// configuration changes from recreating the activity)
			lock = LibC.malloc(64);
			mainLooper = Android.ALooper_forThread();
			Android.ALooper_acquire(mainLooper);
			cond = LibC.malloc(64);
			Threads.pthread_mutex_init(lock, Ptr.nil());
			Threads.pthread_cond_init(cond, Ptr.nil());
			var fds = Mem.stack(8);
			Posix.pipe(fds);
			commandRead = Mem.getI32(fds, 0);
			commandWrite = Mem.getI32(fds, 4);
			// stdout and stderr: lines to logcat, from a thread of their own
			Posix.pipe(fds);
			logRead = Mem.getI32(fds, 0);
			logWrite = Mem.getI32(fds, 4);
			Posix.dup2(logWrite, 1);
			Posix.dup2(logWrite, 2);
			var t = Mem.stack(16);
			Threads.pthread_create(t, Ptr.nil(), Callback.addr(logThread), Ptr.nil());
			logThreadId = Mem.getI64(t, 0);
			// (the program on this thread's own stack, 64 MB: hxmc's main would
			// switch to a stack of its own (RT_STACK_MB), where every call into
			// Java (JNI: the system's callbacks too, the buffer queue's in
			// eglSwapBuffers) is a StackOverflowError to ART, which checks the
			// stack pointer against the thread's)
			var attr = Mem.stack(128);
			Threads.pthread_attr_init(attr);
			Threads.pthread_attr_setstacksize(attr, 64 << 20);
			Threads.setenv(Mem.cstr("RT_STACK_MB"), Mem.cstr("0"), 0);
			Threads.pthread_create(t, attr, Callback.addr(programThread), Ptr.nil());
			// (until its looper is ready: the commands below have a reader)
			Threads.pthread_mutex_lock(lock);
			while (running == 0)
				Threads.pthread_cond_wait(cond, lock);
			Threads.pthread_mutex_unlock(lock);
		} else {
			destroyed = 0;
			send(CREATED, false);
		}
	}

	// a command to the program's thread; wait: until it has handled it
	// (or its main has returned)
	@:hxmc.noGc static function send(cmd:Int, wait:Bool) {
		Threads.pthread_mutex_lock(lock);
		sent++;
		var mine = sent;
		var b = Mem.stack(8);
		Mem.setI8(b, 0, cmd);
		Posix.write(commandWrite, b, 1);
		if (wait)
			while (handled < mine && done == 0)
				Threads.pthread_cond_wait(cond, lock);
		Threads.pthread_mutex_unlock(lock);
	}

	@:hxmc.callback @:hxmc.noGc static function onStart(a:Ptr):Void {
		lifecycle(Mem.cstr("onStart"));
		send(START, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onResume(a:Ptr):Void {
		lifecycle(Mem.cstr("onResume"));
		send(RESUME, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onSaveInstanceState(a:Ptr, outSize:Ptr):Ptr {
		Mem.setI64(outSize, 0, 0);
		return Ptr.nil();
	}

	@:hxmc.callback @:hxmc.noGc static function onPause(a:Ptr):Void {
		lifecycle(Mem.cstr("onPause"));
		send(PAUSE, true);
	}

	@:hxmc.callback @:hxmc.noGc static function onStop(a:Ptr):Void {
		lifecycle(Mem.cstr("onStop"));
		send(STOP, false);
	}

	// (finishing: the program's end; otherwise a new activity comes, or none
	// until the app is started again, and the program waits for its window)
	@:hxmc.callback @:hxmc.noGc static function onDestroy(a:Ptr):Void {
		if (finishing(a)) {
			lifecycle(Mem.cstr("onDestroy: finishing"));
			destroyed = 1;
			send(DESTROY, true);
		} else {
			lifecycle(Mem.cstr("onDestroy: not finishing (recreated: the program goes on)"));
			send(GONE, true);
		}
		// (NativeActivity frees it once this returns)
		if (activity == a) activity = Ptr.nil();
	}

	@:hxmc.callback @:hxmc.noGc static function onWindowFocusChanged(a:Ptr, focused:Int):Void {
		lifecycle(focused != 0 ? Mem.cstr("onWindowFocusChanged: gained") : Mem.cstr("onWindowFocusChanged: lost"));
		send(focused != 0 ? FOCUS_GAINED : FOCUS_LOST, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onNativeWindowCreated(a:Ptr, w:Ptr):Void {
		lifecycleSize(Mem.cstr("onNativeWindowCreated"), w.isNull() ? -1 : Android.ANativeWindow_getWidth(w),
			w.isNull() ? -1 : Android.ANativeWindow_getHeight(w));
		Threads.pthread_mutex_lock(lock);
		pendingWindow = w;
		Threads.pthread_mutex_unlock(lock);
		send(WINDOW_CREATED, true);
	}

	@:hxmc.callback @:hxmc.noGc static function onNativeWindowResized(a:Ptr, w:Ptr):Void {
		lifecycleSize(Mem.cstr("onNativeWindowResized"), w.isNull() ? -1 : Android.ANativeWindow_getWidth(w),
			w.isNull() ? -1 : Android.ANativeWindow_getHeight(w));
		send(RESIZED, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onNativeWindowRedrawNeeded(a:Ptr, w:Ptr):Void {
		lifecycleSize(Mem.cstr("onNativeWindowRedrawNeeded"), w.isNull() ? -1 : Android.ANativeWindow_getWidth(w),
			w.isNull() ? -1 : Android.ANativeWindow_getHeight(w));
		send(REDRAW, false);
	}

	// (the window stays valid until this returns: the program lets go of it first)
	@:hxmc.callback @:hxmc.noGc static function onNativeWindowDestroyed(a:Ptr, w:Ptr):Void {
		lifecycleSize(Mem.cstr("onNativeWindowDestroyed"), w.isNull() ? -1 : Android.ANativeWindow_getWidth(w),
			w.isNull() ? -1 : Android.ANativeWindow_getHeight(w));
		send(WINDOW_DESTROYED, true);
	}

	// (the queue is read here, on the UI thread: onInput)
	@:hxmc.callback @:hxmc.noGc static function onInputQueueCreated(a:Ptr, q:Ptr):Void {
		lifecycle(Mem.cstr("onInputQueueCreated"));
		if (inputLock.isNull()) {
			inputLock = LibC.malloc(64);
			Threads.pthread_mutex_init(inputLock, Ptr.nil());
			inputRing = LibC.malloc(INPUT_RECORDS * INPUT_RECORD);
		}
		if (!inputQueue.isNull()) Android.AInputQueue_detachLooper(inputQueue);
		inputQueue = q;
		Android.AInputQueue_attachLooper(q, mainLooper, LOOPER_INPUT, Callback.addr(onInput), Ptr.nil());
		Threads.pthread_mutex_lock(lock);
		pendingQueue = q;
		Threads.pthread_mutex_unlock(lock);
		send(INPUT_CREATED, true);
	}

	// (no more read; the program's thread takes what is left, finishing its keys, before the queue goes)
	@:hxmc.callback @:hxmc.noGc static function onInputQueueDestroyed(a:Ptr, q:Ptr):Void {
		lifecycle(Mem.cstr("onInputQueueDestroyed"));
		if (inputQueue == q) {
			Android.AInputQueue_detachLooper(q);
			inputQueue = Ptr.nil();
		}
		send(INPUT_DESTROYED, true);
	}

	// ---- input

	// The input queue read on the UI thread, as Android's own views read
	// theirs: each motion event copied (INPUT_RECORD bytes: its action,
	// flags, time, pointers and their history) and finished at once, so the
	// system's input never waits for the program's frames (an event
	// unfinished holds the window's input: adb's input swipe, which waits
	// for each of its events to be finished, came out as a few moves a frame
	// apart on CI's emulator, whose frames took 100 ms; and five seconds
	// unfinished is an ANR); a key passed on unfinished (whether the program
	// takes it, Back, is the program's: AndroidWindow finishes it). The
	// program's thread is woken and takes them in order (peekInput,
	// popInput). Full (INPUT_RECORDS waiting: the program stalled for
	// seconds), an event goes back to the system unhandled.
	public static inline var INPUT_RECORDS = 512;
	public static inline var INPUT_RECORD = 2048;
	public static inline var INPUT_POINTERS = 10;
	public static inline var INPUT_HISTORY = 16;
	// (a record: 0 its type (AINPUT_EVENT_TYPE_KEY 1, _MOTION 2; 3 a pad's
	// motion: copyPad), 4 the action, 8 the flags, 12 the pointers, 16 the
	// time (ns), 24 the history's samples, 32 a key's event, 40 its queue;
	// from 48 each pointer's id, tool type, x, y, pressure (20 bytes); from
	// 248 each sample's time (ns), then each pointer's x, y (88 bytes))
	public static inline var INPUT_POINTER = 48;
	public static inline var INPUT_SAMPLE = 248;
	// (1656: 1 once routed on this thread (router), then each pointer's
	// Event.routed and Event.gesture, 8 bytes)
	public static inline var INPUT_ROUTED = 1656;

	public static var inputQueue:Ptr;
	static var inputLock:Ptr;
	static var inputRing:Ptr;
	static var inputHead:Int;
	static var inputCount:Int;
	// (what routes a motion record to the window's compositor on this thread
	// as it is copied, before the program has it: AndroidWindow's; nil: none)
	public static var router:Ptr;

	// (the UI thread's looper: the queue has events)
	@:hxmc.callback @:hxmc.noGc static function onInput(fd:Int, events:Int, data:Ptr):Int {
		var q = inputQueue;
		if (q.isNull()) return 1;
		var out = Mem.stack(8);
		var any = false;
		while (Android.AInputQueue_getEvent(q, out) >= 0) {
			var ev = Mem.getPtr(out, 0);
			if (Android.AInputQueue_preDispatchEvent(q, ev) != 0) continue;
			var type = Android.AInputEvent_getType(ev);
			Threads.pthread_mutex_lock(inputLock);
			var r = inputCount < INPUT_RECORDS ? inputRing.add(((inputHead + inputCount) % INPUT_RECORDS) * INPUT_RECORD) : Ptr.nil();
			Threads.pthread_mutex_unlock(inputLock);
			if (r.isNull() || (type != 1 && type != 2)) {
				Android.AInputQueue_finishEvent(q, ev, 0);
				continue;
			}
			Mem.setI32(r, 0, type);
			Mem.setPtr(r, 32, ev);
			Mem.setPtr(r, 40, q);
			if (type == 2) {
				if (pad(Android.AInputEvent_getSource(ev))) copyPad(ev, r) else copyMotion(ev, r);
				Mem.setPtr(r, 32, Ptr.nil());
				Android.AInputQueue_finishEvent(q, ev, 1);
				// (the compositor scrolls while the program is busy: routed now, its answers in the record)
				Mem.setI32(r, INPUT_ROUTED, 0);
				var route = router;
				if (Mem.getI32(r, 0) == 2 && !route.isNull()) {
					NativeThread.attach();
					Indirect.call1(route, r);
				}
			}
			Threads.pthread_mutex_lock(inputLock);
			inputCount++;
			Threads.pthread_mutex_unlock(inputLock);
			any = true;
		}
		if (any) Android.ALooper_wake(looper);
		return 1;
	}

	// a motion event into record r (its first INPUT_POINTERS pointers, its last INPUT_HISTORY samples)
	@:hxmc.noGc static function copyMotion(ev:Ptr, r:Ptr) {
		Mem.setI32(r, 4, Android.AMotionEvent_getAction(ev));
		Mem.setI32(r, 8, Android.AMotionEvent_getFlags(ev));
		Mem.setI64(r, 16, Android.AMotionEvent_getEventTime(ev));
		var n = Android.AMotionEvent_getPointerCount(ev).toInt();
		if (n > INPUT_POINTERS) n = INPUT_POINTERS;
		Mem.setI32(r, 12, n);
		var i = 0;
		while (i < n) {
			var p = r.add(INPUT_POINTER + i * 20);
			Mem.setI32(p, 0, Android.AMotionEvent_getPointerId(ev, i));
			Mem.setI32(p, 4, Android.AMotionEvent_getToolType(ev, i));
			Mem.setF32(p, 8, Android.AMotionEvent_getX(ev, i));
			Mem.setF32(p, 12, Android.AMotionEvent_getY(ev, i));
			Mem.setF32(p, 16, Android.AMotionEvent_getPressure(ev, i));
			i++;
		}
		var size = Android.AMotionEvent_getHistorySize(ev).toInt();
		var from = size > INPUT_HISTORY ? size - INPUT_HISTORY : 0;
		Mem.setI32(r, 24, size - from);
		var h = from;
		while (h < size) {
			var s = r.add(INPUT_SAMPLE + (h - from) * 88);
			Mem.setI64(s, 0, Android.AMotionEvent_getHistoricalEventTime(ev, h));
			i = 0;
			while (i < n) {
				Mem.setF32(s, 8 + i * 8, Android.AMotionEvent_getHistoricalX(ev, i, h));
				Mem.setF32(s, 12 + i * 8, Android.AMotionEvent_getHistoricalY(ev, i, h));
				i++;
			}
			h++;
		}
	}

	// AINPUT_SOURCE_GAMEPAD or _JOYSTICK: Gamepads' (a source is a class's bit and its own)
	@:hxmc.noGc public static inline function pad(source:Int):Bool
		return source & 0x401 == 0x401 || source & 0x1000010 == 0x1000010;

	// a pad's motion into record r (type 3: 4 its device, from 48 its axes:
	// X, Y, Z, RZ, LTRIGGER, RTRIGGER, BRAKE, GAS, HAT_X, HAT_Y)
	@:hxmc.noGc static function copyPad(ev:Ptr, r:Ptr) {
		Mem.setI32(r, 0, 3);
		Mem.setI32(r, 4, Android.AInputEvent_getDeviceId(ev));
		var i = 0;
		while (i < PAD_AXES) {
			Mem.setF32(r, INPUT_POINTER + i * 4, Android.AMotionEvent_getAxisValue(ev, padAxis(i), 0));
			i++;
		}
	}

	public static inline var PAD_AXES = 10;

	@:hxmc.noGc static inline function padAxis(i:Int):Int
		return switch i {
			case 2: 11;
			case 3: 14;
			case 4: 17;
			case 5: 18;
			case 6: 23;
			case 7: 22;
			case 8: 15;
			case 9: 16;
			case _: i;
		}

	// (the program's thread) the next event's record (nil: none), there until popInput
	@:hxmc.noGc public static function peekInput():Ptr {
		if (inputLock.isNull()) return Ptr.nil();
		Threads.pthread_mutex_lock(inputLock);
		var r = inputCount > 0 ? inputRing.add(inputHead * INPUT_RECORD) : Ptr.nil();
		Threads.pthread_mutex_unlock(inputLock);
		return r;
	}

	@:hxmc.noGc public static function popInput() {
		Threads.pthread_mutex_lock(inputLock);
		inputHead = (inputHead + 1) % INPUT_RECORDS;
		inputCount--;
		Threads.pthread_mutex_unlock(inputLock);
	}

	// (ARect: left, top, right, bottom)
	@:hxmc.callback @:hxmc.noGc static function onContentRectChanged(a:Ptr, rect:Ptr):Void {
		lifecycleSize(Mem.cstr("onContentRectChanged"), Mem.getI32(rect, 8) - Mem.getI32(rect, 0), Mem.getI32(rect, 12) - Mem.getI32(rect, 4));
		send(CONTENT_RECT, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onConfigurationChanged(a:Ptr):Void {
		lifecycle(Mem.cstr("onConfigurationChanged"));
		send(CONFIG, false);
	}

	@:hxmc.callback @:hxmc.noGc static function onLowMemory(a:Ptr):Void
		send(LOW_MEMORY, false);

	// whether the activity is finishing (Activity.isFinishing, through JNI:
	// the callbacks run inside NativeActivity's calls from Java, with its env)
	@:hxmc.noGc static function finishing(a:Ptr):Bool {
		var env = Mem.getPtr(a, 16), obj = Mem.getPtr(a, 24); // ANativeActivity.env, .clazz
		var cls = JniFast.call1(VTable.method(env, 31), env, obj); // GetObjectClass
		var m = JniFast.call3(VTable.method(env, 33), env, cls, Mem.cstr("isFinishing"), Mem.cstr("()Z")); // GetMethodID
		var r = 1;
		if (m.isNull()) JniFast.call1(VTable.method(env, 17), env, Ptr.nil()); // ExceptionClear (then: finishing, as before)
		else r = JniFast.callInt3(VTable.method(env, 39), env, obj, m, Ptr.nil()) & 0xff; // CallBooleanMethodA
		JniFast.call1(VTable.method(env, 23), env, cls); // DeleteLocalRef
		return r != 0;
	}

	// a line of the lifecycle in logcat (debug, tag helder.app.os; logcat stamps it)
	@:hxmc.noGc static function lifecycle(text:Ptr)
		Log.__android_log_write(3, Mem.cstr("helder.os"), text);

	// text, then " <w>x<h>" (-1: no window)
	@:hxmc.noGc static function lifecycleSize(text:Ptr, w:Int, h:Int) {
		var b = Mem.stack(160);
		var n = 0;
		while (n < 120 && Mem.getU8(text, n) != 0) {
			Mem.setI8(b, n, Mem.getU8(text, n));
			n++;
		}
		if (w < 0) {
			Mem.setI8(b, n++, " ".code);
			Mem.setI8(b, n++, "-".code);
		} else {
			Mem.setI8(b, n++, " ".code);
			n = digits(b, n, w);
			Mem.setI8(b, n++, "x".code);
			n = digits(b, n, h);
		}
		Mem.setI8(b, n, 0);
		lifecycle(b);
	}

	// v's decimal digits at b + n (v >= 0); the index after them
	@:hxmc.noGc static function digits(b:Ptr, n:Int, v:Int):Int {
		if (v < 0) v = 0;
		var k = 1, p = 10;
		while (p <= v && k < 10) {
			k++;
			p *= 10;
		}
		var i = n + k;
		while (i > n) {
			i--;
			Mem.setI8(b, i, "0".code + v % 10);
			v = Std.int(v / 10);
		}
		return n + k;
	}

	// ---- the program's thread

	// its first function: the looper, then the runtime and the program
	@:hxmc.callback @:hxmc.noGc static function programThread(arg:Ptr):Ptr {
		// (attached to the VM once, for good: the system's callbacks into
		// Java on this thread (Android 15's buffer queue, waiting for a buffer
		// in eglSwapBuffers) find it attached instead of attaching it each
		// time)
		var vm = Mem.getPtr(activity, 8), env = Mem.stack(8); // (ANativeActivity.vm)
		if (!vm.isNull()) JniFast.call2(VTable.method(vm, 7), vm, env, Ptr.nil()); // (JavaVM's AttachCurrentThreadAsDaemon)
		looper = Android.ALooper_prepare(1); // ALOOPER_PREPARE_ALLOW_NON_CALLBACKS
		Android.ALooper_addFd(looper, commandRead, LOOPER_COMMANDS, 1, Ptr.nil(), Ptr.nil()); // ALOOPER_EVENT_INPUT
		Threads.pthread_mutex_lock(lock);
		running = 1;
		Threads.pthread_cond_broadcast(cond);
		Threads.pthread_mutex_unlock(lock);
		var argv = Mem.stack(16);
		Mem.setPtr(argv, 0, Mem.cstr("app"));
		Mem.setPtr(argv, 8, Ptr.nil());
		Threads.main(1, argv);
		#if hxmc.dev_host
		// (hxmc dev: handed over: the next build's library, from the app's files, run on this thread)
		while (Mem.getU8(helder.core.dev.Hosted.block(), helder.core.dev.HostState.NEXT) != 0) {
			var path = LibC.malloc(helder.core.dev.HostState.NEXT_BYTES);
			LibC.memcpy(path, helder.core.dev.Hosted.block().add(helder.core.dev.HostState.NEXT), helder.core.dev.HostState.NEXT_BYTES);
			Mem.setI8(helder.core.dev.Hosted.block(), helder.core.dev.HostState.NEXT, 0);
			var lib = Posix.dlopen(path, 2); // (RTLD_NOW)
			LibC.free(path);
			if (lib.isNull()) {
				Log.__android_log_write(6, Mem.cstr("hxmc"), Posix.dlerror());
				break;
			}
			var slot = Posix.dlsym(lib, Mem.cstr("hxmc_dev_state")), run = Posix.dlsym(lib, Mem.cstr("hxmc_dev_run"));
			if (slot.isNull() || run.isNull()) break;
			Mem.setPtr(slot, 0, helder.core.dev.Hosted.block());
			HostedRun.run(run, 1);
		}
		#end
		// main returned: the waits end, the activity finishes, the process with it
		Threads.pthread_mutex_lock(lock);
		done = 1;
		Threads.pthread_cond_broadcast(cond);
		Threads.pthread_mutex_unlock(lock);
		if (destroyed == 0 && !activity.isNull()) Android.ANativeActivity_finish(activity);
		// (what it printed reaches logcat first: the pipe's writers closed, its reader to the end)
		Posix.close(1);
		Posix.close(2);
		Posix.close(logWrite);
		Threads.pthread_join(logThreadId, Ptr.nil());
		Posix._exit(0); // (not exit: the system's libraries' destructors, with their threads still running)
		return Ptr.nil();
	}

	// the program's thread has handled command number `handled + 1`
	@:hxmc.noGc public static function acknowledge() {
		Threads.pthread_mutex_lock(lock);
		handled++;
		Threads.pthread_cond_broadcast(cond);
		Threads.pthread_mutex_unlock(lock);
	}

	// the next command (-1: none ready), and what it hands over, taken under the lock
	@:hxmc.noGc public static function next():Int {
		var b = Mem.stack(8);
		if (Posix.read(commandRead, b, 1).toInt() != 1) return -1;
		return Mem.getU8(b, 0);
	}

	@:hxmc.noGc public static function take(window:Bool):Ptr {
		Threads.pthread_mutex_lock(lock);
		var p = window ? pendingWindow : pendingQueue;
		Threads.pthread_mutex_unlock(lock);
		return p;
	}

	// ---- logcat

	// stdout and stderr, a line at a time (or 1000 bytes), at the info level under the tag "hxmc"
	@:hxmc.callback @:hxmc.noGc static function logThread(arg:Ptr):Ptr {
		var buf = Mem.stack(1024);
		var n = 0;
		while (true) {
			var r = Posix.read(logRead, buf.add(n), 1).toInt();
			if (r <= 0) return Ptr.nil();
			var c = Mem.getU8(buf, n);
			if (c == "\n".code || n == 1000) {
				Mem.setI8(buf, c == "\n".code ? n : n + 1, 0);
				Log.__android_log_write(4, Mem.cstr("hxmc"), buf);
				n = 0;
			} else n++;
		}
	}
}

#if hxmc.dev_host
// (fast: this runtime has ended, its main returned; the call runs the next build's)
@:hxmc.c @:hxmc.fast extern class HostedRun {
	@:hxmc.indirect static function run(f:Ptr, arg:Int):Int;
}
#end
