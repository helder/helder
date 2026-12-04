package helder.core.dev;

#if (hxmc.dev_host && !macro)
import hxmc.Platform;
import hxmc.unsafe.*;

// A program run by a dev host (helder dev natively, no reloads): built as a shared library (-D hxmc.shared -D hxmc.dev_host:
// .so, .dll or .dylib; helder dev adds them), loaded by the host (helder.tools.dev.DevHost) with a fresh
// name per build, the old one closed once it has handed over. The host
// writes its state block's address into the export hxmc_dev_state and calls
// hxmc_dev_run, which runs the program's main on a thread of its own (as an
// Android app's entry does) and returns when main has. The state block
// outlives every program: what must survive a swap (the window, the GPU
// context and surface, the display connection) is left there by the build
// handing over (instead of destroyed) and taken by the next one (instead of
// made): helder.app.os's windows and helder.gfx's back ends look here first. Only
// these handles and the snapshot cross: each build has its own runtime and
// heap.
@:hxmc.unsafe(gc)
class Hosted {
	// the state block's slots (8 bytes each)
	public static inline var X11_DISPLAY = 1;
	public static inline var X11_WINDOW = 2;
	public static inline var EGL_DISPLAY = 3;
	public static inline var EGL_CONFIG = 4;
	public static inline var EGL_CONTEXT = 5;
	public static inline var EGL_SURFACE = 6;
	// (the window's size when it was handed over)
	public static inline var WIDTH = 7;
	public static inline var HEIGHT = 8;
	// (Android) the app's files directory (a C string: ANativeActivity.internalDataPath)
	public static inline var FILES = 9;
	// (iOS) the UIWindow, its root view controller and its HxmcView (the
	// CAMetalLayer's); (macOS) the NSWindow, its text view, the layer's view,
	// the CAMetalLayer and the window's delegate
	public static inline var UI_WINDOW = 10;
	public static inline var UI_CONTROLLER = 11;
	public static inline var UI_VIEW = 12;
	public static inline var MAC_LAYER = 13;
	public static inline var MAC_DELEGATE = 14;
	// (Windows) the HWND is UI_WINDOW's; the D3D11 device, its immediate context, the window's swap chain
	public static inline var D3D_DEVICE = 20;
	public static inline var D3D_CONTEXT = 21;
	public static inline var D3D_SWAP_CHAIN = 22;
	// the statics kept for the activity's glue (HostedMacro.shared: its arguments, Activity's and AndroidWindow's, are these)
	public static inline var ACTIVITY = 16;
	public static inline var ACTIVITY_SLOTS = 24;
	public static inline var ANDROID_WINDOW = 40;
	public static inline var ANDROID_WINDOW_SLOTS = 8;
	// the program's argv (the host's, its library's path left out) and its count
	public static inline var ARGV = HostState.ARGV;
	public static inline var ARGC = HostState.ARGC;
	public static inline var LIBRARY = HostState.LIBRARY;
	// the next build's library (HostState's)
	static inline var NEXT = HostState.NEXT;
	static inline var NEXT_BYTES = HostState.NEXT_BYTES;
	static inline var BYTES = HostState.BYTES;

	// (the host writes it before a build runs: no initial value of its own)
	@:keep @:hxmc.export("hxmc_dev_state") @:nullSafety(Off) static var state:Ptr;

	// true while this build hands over: what the host keeps is left, not destroyed
	public static var handingOver(default, null) = false;

	public static inline function get(slot:Int):Ptr
		return Mem.getPtr(state, slot * 8);

	public static inline function set(slot:Int, v:Ptr)
		Mem.setPtr(state, slot * 8, v);

	// a slot's C string (the app's files' directory, Android's host)
	public static function text(slot:Int):String
		return (cast get(slot) : CString).toString();

	public static function hosted():Bool
		return !state.isNull();

	// the shared library the dev host loaded for this build (null if not hosted)
	public static function library():Null<String> {
		if (state.isNull()) return null;
		var p = get(LIBRARY);
		return p.isNull() ? null : (cast p : CString).toString();
	}

	// this process's id
	public static function pid():Int
		return Platform.os() == 2 ? HostK32.GetCurrentProcessId() : HostThreads.getpid();

	// the state block; made (zeroed) by the first build when no host gave one
	// (Android: the APK's own library is the host, its activity glue the
	// first to run, before the runtime)
	@:hxmc.noGc public static function block():Ptr {
		if (state.isNull()) {
			var b = LibC.malloc((BYTES : Int64));
			LibC.memset(b, 0, (BYTES : Int64));
			state = b;
		}
		return state;
	}

	// the program's Sys.args(): the runtime's argv set here, not main's
	// (Windows' runtime takes the process's command line, the host's, instead;
	// Android, iOS: no host's argv, main's kept)
	static function __init__() {
		if (state.isNull() || get(ARGV).isNull()) return;
		Mem.setPtr(Mem.sym("rt_argv"), 0, get(ARGV));
		Mem.setI32(Mem.sym("rt_argc"), 0, Mem.getI32(state, ARGC * 8));
	}

	// this build hands over to the library at path (Hot, at a reload)
	public static function handOver(path:String) {
		handingOver = true;
		var b = haxe.io.Bytes.ofString(path);
		var n = b.length < NEXT_BYTES - 1 ? b.length : NEXT_BYTES - 1;
		for (i in 0...n)
			Mem.setI8(state, NEXT + i, b.get(i));
		Mem.setI8(state, NEXT + n, 0);
	}

	// the host's call: main on a thread of its own (a large stack, as the
	// runtime's main thread has), joined
	@:keep @:hxmc.export("hxmc_dev_run") @:hxmc.noGc static function run(arg:Int):Int {
		// (the state block read here, so that its export is there in a program
		// that never asks for it: one without a window, a TypeScript one)
		if (state.isNull() && arg < 0) return -1;
		// (Android: on the calling thread, the program's, whose looper the
		// activity's glue watches; iOS: the main thread, UIKit's)
		// (Windows: the thread that made the window, whose messages it gets)
		if (Platform.target() >= 9 || Platform.os() == 1 || Platform.os() == 2) {
			thread(Ptr.nil());
			return 0;
		}
		var attr = Mem.stack(128), t = Mem.stack(16);
		HostThreads.pthread_attr_init(attr);
		HostThreads.pthread_attr_setstacksize(attr, (256 : Int64) << 20);
		if (HostThreads.pthread_create(t, attr, Callback.addr(thread), Ptr.nil()) != 0) return -1;
		HostThreads.pthread_join(Mem.getI64(t, 0), Ptr.nil());
		return 0;
	}

	@:hxmc.callback @:hxmc.noGc static function thread(arg:Ptr):Ptr {
		var argv = Mem.stack(16);
		Mem.setPtr(argv, 0, Mem.cstr("app"));
		Mem.setPtr(argv, 8, Ptr.nil());
		HostThreads.main(1, argv);
		// (the heap given back: the host closes the library next; on Android
		// the library stays loaded and its heap kept: callbacks it gave the
		// system's UI thread, a looper's or a frame's, may still come once)
		if (Platform.target() < 9 && Platform.apple() == 0) hxmc.rt.Gc.releaseHeap();
		return Ptr.nil();
	}
}

@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") extern class HostK32 {
	static function GetCurrentProcessId():Int;
}

@:hxmc.c @:hxmc.fast extern class HostThreads {
	static function pthread_attr_init(a:Ptr):Int;
	static function pthread_attr_setstacksize(a:Ptr, n:Int64):Int;
	static function pthread_create(t:Ptr, attr:Ptr, entry:Ptr, arg:Ptr):Int;
	static function pthread_join(t:Int64, ret:Ptr):Int;
	static function getpid():Int;
	// the program's main (hxmc's generated one, C's convention)
	static function main(argc:Int, argv:Ptr):Int;
}
#end
