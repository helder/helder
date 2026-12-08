package helder.platform.windows;

import helder.app.os.App;
import helder.gfx.Blit;
import helder.core.input.Cursor;
import helder.core.input.EventKind;
import helder.core.input.Mods;
import helder.core.async.OsThread;
import helder.core.geom.Rect;
import helder.gfx.Surface;
import helder.app.os.TitleBar.TitleBars;
import helder.app.os.TitleBar.TitleHit;
import helder.app.os.Window;
import helder.app.os.WindowBackdrop;
import helder.app.os.DragOperation;
import helder.core.input.Event;
import helder.app.os.TitleBar;
import helder.platform.windows.User32;
import hxmc.Platform;
import hxmc.unsafe.*;

// helder.app.os.Window on Windows: one window class for the process, registered
// with the first window, whose window procedure (a @:hxmc.callback) turns
// the close button into a Close event (the window stays open: no
// DefWindowProc), WM_SIZE into Resize, keys and the mouse into their
// events. The process is per-monitor DPI aware, so that sizes are pixels
// (a window's size in points times the system's scale, as on macOS). The
// loop stays App.run's: each frame drains the thread's queue without
// waiting (PeekMessage); the pace comes from the swap chain's Present.
// Characters come from WM_CHAR (TranslateMessage: UTF-16, surrogate pairs
// joined: TextInput), the wheels from WM_MOUSEWHEEL and WM_MOUSEHWHEEL; WM_DPICHANGED
// moves the window to the size Windows suggests and is a ScaleChange.
// While the user drags the window's edge or title bar, DispatchMessage runs
// Windows' own loop until the drag ends: a timer then draws the frames
// (onFrame from WM_TIMER), so that the content follows the size.
// An inset title bar (Window.titlebar Inset): WM_NCCALCSIZE takes the
// caption off (the frame's sides and bottom kept: their resize borders and
// shadow; maximised, the frame the monitor hides taken off too),
// WM_NCHITTEST answers the top edge, the app's drag regions (HTCAPTION:
// Windows moves, snaps and maximises on a double click) and its maximise
// button (HTMAXBUTTON: Windows 11's snap layouts over it, its presses
// taken here); the app draws the buttons (helder.engine.ui's WindowControls).
// Where the program has a thread of its own (helder.core.async.OsThread), the
// windows are the main thread's, as Win32 binds a window to the thread
// that made it: every call into them, TSF and the clipboard runs there
// (OsThread.run), and what the procedure tells comes back to the
// program's thread (OsThread.back). While the program runs on, the main
// thread takes the input messages from its queue (pump: PM_QS_INPUT, so
// no sent or posted message, nor a COM call into its apartment, is served
// behind the program's back), routes each to its window's compositor and
// keeps it, translated, for the program's next poll, which dispatches them
// first, in order. A press on the frame or a system key (a modal loop:
// moving, sizing, the menu) stops the reading until then, so that the
// loop gets the messages that follow it.
@:allow(helder.app.os, helder.platform)
@:hxmc.unsafe(gc)
class WinWindow {
	static var instance = Ptr.nil(); // the HINSTANCE
	static var className = Ptr.nil(); // UTF-16, kept for the process
	static var msg:Ptr<MSG> = Ptr.nil();
	static final event = new Event();
	static final open:Array<WinWindow> = [];
	// the App.run callbacks, for the window procedure's events and frames
	static var onEvent:Null<Event->Void>;
	// WM_GETOBJECT's answer (an accessibility provider: helder.engine.ui's UI
	// Automation adapter), given the window and the message's parameters;
	// 0: DefWindowProc's
	public static var getObject:Null<(hwnd:Ptr, wParam:Int64, lParam:Int64) -> Int64> = null;
	// WM_CTLCOLOREDIT's answer for a child edit control (helder.engine.ui's native
	// text editors over the window: their colours), given its DC and its
	// window: a brush; 0: DefWindowProc's
	public static var editColors:Null<(dc:Ptr, child:Ptr) -> Int64> = null;
	// WM_COMMAND of a menu (helder.engine.ui's native menu bar), given the window and
	// the command: true when handled
	public static var command:Null<(hwnd:Ptr, id:Int) -> Bool> = null;
	static var onFrame:Null<Void->Void>;
	static inline var SIZING_TIMER = 1;
	var buttonsDown = 0;
	var inSizing = false;
	var sizingTimerOn = false;
	var lastSizingFrame = 0.0;
	static var cachedWheelLines = 0;

	static function wheelScrollLines():Int {
		if (cachedWheelLines > 0) return cachedWheelLines;
		var lines = Arena.scopedValue(a -> {
			var v:Ptr<Int32> = a.alloc(4);
			v.value = 3;
			User32.SystemParametersInfoW(0x0068, 0, cast v, 0) != 0 ? v.value : 3;
		});
		// (WHEEL_PAGESCROLL = -1 / 0xFFFFFFFF -> 6 lines; clamp normal range 1..12)
		cachedWheelLines = lines < 0 ? 6 : lines < 1 ? 3 : lines > 12 ? 12 : lines;
		return cachedWheelLines;
	}
	#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
	static inline var FILE_DRAG_TIMER = 2;
	static inline var START_FILE_DRAG = 0x8001; // WM_APP + 1
	static var fileDrag:Null<FileDrag>;
	var leftDown = false;
	#end

	// (the child windows clipped out of its painting: native editors over it)
	static inline var STYLE = WM.WS_OVERLAPPEDWINDOW | 0x02000000;

	// (no title bar: WS_POPUP, no frame; WS_CLIPCHILDREN)
	inline function style():Int
		return owner.titlebar == None ? (0x80000000 : Int) | 0x02000000 : STYLE;

	final owner:Window;
	final hwnd:Ptr;
	final surface:Surface;
	var scale = 1.0;
	// the cursor over the client area (WM_SETCURSOR sets it)
	var cursor = Ptr.nil();

	// (made on the main thread, which then owns it: OsThread)
	static function make(owner:Window, title:String, width:Int, height:Int):WinWindow
		return OsThread.get(() -> new WinWindow(owner, title, width, height));

	function new(owner:Window, title:String, width:Int, height:Int) {
		this.owner = owner;
		if (instance.isNull()) start();
		scale = User32.GetDpiForSystem() / 96;
		var w = Math.round(width * scale), h = Math.round(height * scale);
		#if hxmc.dev_host
		// (hxmc dev's host: the first window as the last build left it, its procedure and its class's this build's)
		var kept = helder.core.dev.Hosted.hosted() && open.length == 0 ? helder.core.dev.Hosted.get(helder.core.dev.Hosted.UI_WINDOW) : Ptr.nil();
		if (!kept.isNull()) {
			hwnd = kept;
			User32.SetWindowLongPtrW(hwnd, -4, Callback.addr(wndProc)); // GWLP_WNDPROC
			User32.SetClassLongPtrW(hwnd, -24, Callback.addr(wndProc)); // GCLP_WNDPROC
			Arena.scoped(a -> User32.SetWindowTextW(hwnd, a.wstring(title)));
			surface = new Surface(Win32, instance, hwnd, w, h);
			open.push(this);
			Shell32.DragAcceptFiles(hwnd, 1);
			hostWindow();
			measure();
			return;
		}
		#end
		hwnd = Arena.scopedValue(a -> {
			// (the outer size of a client area of w x h at the monitor's DPI)
			var r = a.make(RECT);
			r.value.right = w;
			r.value.bottom = h;
			User32.AdjustWindowRectExForDpi(r, style(), 0, 0, Math.round(scale * 96));
			// (inset: no caption above the client area)
			if (owner.titlebar == Inset) r.value.top = 0;
			// (transparent: no redirection surface, its pixels DirectComposition's alone)
			User32.CreateWindowExW(owner.clear ? 0x00200000 : 0, className, a.wstring(title), style(), WM.CW_USEDEFAULT, WM.CW_USEDEFAULT, r.value.right - r.value.left,
				r.value.bottom - r.value.top, Ptr.nil(), Ptr.nil(), instance, Ptr.nil());
		});
		if (hwnd.isNull()) throw "helder.app.os: CreateWindowExW failed (error " + Kernel32.GetLastError() + ")";
		Shell32.DragAcceptFiles(hwnd, 1);
		surface = new Surface(Win32, instance, hwnd, w, h);
		// (its swap chain one for composition, premultiplied: D3D11Backend)
		surface.see(owner.clear);
		open.push(this);
		// (the frame computed again, without the caption: SWP_FRAMECHANGED, NOMOVE, NOSIZE, NOZORDER, NOACTIVATE; once the
		// window is open's, so that the procedure's WM_NCCALCSIZE is ours: CreateWindowExW's went to DefWindowProc, a caption)
		if (owner.titlebar == Inset) User32.SetWindowPos(hwnd, Ptr.nil(), 0, 0, 0, 0, 0x20 | 0x1 | 0x2 | 0x4 | 0x10);
		#if hxmc.dev_host
		if (helder.core.dev.Hosted.hosted() && open.length == 1) {
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.UI_WINDOW, hwnd);
			hostWindow();
		} else if (helder.core.dev.Hosted.hosted()) helder.core.dev.Hot.onDispose(() -> if (open.indexOf(this) >= 0) destroy());
		#end
		// (shown at the poll after its first frame: Windows' white until the swap chain's first Present not seen)
		hidden = true;
		measure();
	}

	// not shown yet: its first frame not drawn (poll shows it at the one
	// after a frame: polled once, a frame, then shown)
	var hidden = false;
	var polled = false;

	#if hxmc.dev_host
	// (the host's window, this build's: told, as X11Window tells its; at the
	// hand-over its procedure and its class's DefWindowProcW's, so that no
	// message reaches this build's code once the host has unloaded it, until
	// the next build takes the window; the program's other windows closed)
	function hostWindow() {
		Sys.stderr().writeString("helder.app.dev: the host's window 0x" + StringTools.hex(haxe.Int64.toInt(hwnd.toI64())) + " (process " + helder.core.dev.Hosted.pid() + ")\n");
		helder.core.dev.Hot.onDispose(() -> if (open.indexOf(this) >= 0) {
			open.remove(this);
			User32.KillTimer(hwnd, SIZING_TIMER);
			var def = Arena.scopedValue(a -> Kernel32.GetProcAddress(Kernel32.GetModuleHandleW(a.wstring("user32.dll")), a.cstring("DefWindowProcW")));
			if (!def.isNull()) {
				User32.SetWindowLongPtrW(hwnd, -4, def); // GWLP_WNDPROC
				User32.SetClassLongPtrW(hwnd, -24, def); // GCLP_WNDPROC
			}
		});
	}
	#end

	static function start() {
		User32.SetProcessDpiAwarenessContext(Ptr.ofI64(WM.DPI_PER_MONITOR_AWARE_V2));
		wakeHandle = LibC.malloc(8);
		wakeHandle.value = Kernel32.CreateEventW(Ptr.nil(), 0, 0, Ptr.nil());
		OsThread.waitMain = pump;
		OsThread.wakeMain = () -> Kernel32.SetEvent(wakeHandle.value);
		helder.core.async.Loop.windowEvent = wakeHandle.value;
		instance = Kernel32.GetModuleHandleW(Ptr.nil());
		msg = LibC.malloc(48);
		var name = "HxmcWindow", p:Ptr<UInt16> = LibC.malloc(2 * name.length + 2);
		for (i in 0...name.length)
			p[i] = name.charCodeAt(i);
		p[name.length] = 0;
		className = p;
		#if hxmc.dev_host
		// (the class an earlier build registered: kept, its procedure set when its window is taken)
		if (helder.core.dev.Hosted.hosted() && !helder.core.dev.Hosted.get(helder.core.dev.Hosted.UI_WINDOW).isNull()) return;
		#end
		Arena.scoped(a -> {
			var wc = a.make(WNDCLASSEXW);
			wc.value.cbSize = 80;
			wc.value.style = WM.CS_HREDRAW | WM.CS_VREDRAW | WM.CS_OWNDC;
			wc.value.lpfnWndProc = Callback.addr(wndProc);
			wc.value.hInstance = instance;
			wc.value.hCursor = User32.LoadCursorW(Ptr.nil(), Ptr.ofI64(WM.IDC_ARROW));
			wc.value.lpszClassName = className;
			if (User32.RegisterClassExW(wc) == 0) throw "helder.app.os: RegisterClassExW failed (error " + Kernel32.GetLastError() + ")";
		});
	}

	// the client area's size in pixels; true when it changed
	function measure():Bool {
		var changed = Arena.scopedValue(a -> {
			var r = a.make(RECT);
			User32.GetClientRect(hwnd, r);
			var w = r.value.right - r.value.left, h = r.value.bottom - r.value.top;
			// (minimized: a size of 0, kept as it was)
			if (w == 0 || h == 0 || (w == surface.width && h == surface.height)) false else {
				surface.resized(w, h);
				true;
			}
		});
		scale = User32.GetDpiForWindow(hwnd) / 96;
		return changed;
	}

	function destroy()
		OsThread.run(destroyNow);

	function destroyNow() {
		open.remove(this);
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		var cancelled = fileDrag != null && fileDrag.hwnd == hwnd && !fileDrag.cancel() ? fileDrag : null;
		if (cancelled != null) fileDrag = null;
		#end
		if (Platform.os() == 2 && tsf != null) {
			(cast tsf : Tsf).dispose();
			tsf = null;
		}
		#if hxmc.dev_host
		// (handing over: the window left to the next build)
		if (helder.core.dev.Hosted.handingOver && helder.core.dev.Hosted.get(helder.core.dev.Hosted.UI_WINDOW) == hwnd) return;
		#end
		User32.DestroyWindow(hwnd);
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (cancelled != null) OsThread.back(() -> cancelled.done(DragOperation.None));
		#end
	}

	#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
	function dragFiles(paths:Array<String>, image:Null<helder.web.image.Image>, x:Float, y:Float, allowed:Array<DragOperation>,
		done:DragOperation->Void):Bool
		return OsThread.get(() -> {
			if (!leftDown || User32.GetAsyncKeyState(1) >= 0 || fileDrag != null) return false;
			var drag = FileDrag.prepare(hwnd, paths, image, scale, x, y, allowed, done);
			if (drag == null) return false;
			// Start from the message loop, after this pointer handler returns
			// and the program has let go of its press.
			if (User32.PostMessageW(hwnd, START_FILE_DRAG, 0, 0) == 0) {
				drag.cancel();
				return false;
			}
			fileDrag = drag;
			leftDown = false;
			if (buttonsDown != 0) {
				buttonsDown = 0;
				User32.ReleaseCapture();
			}
			return true;
		});

	function runFileDrag() {
		var drag = fileDrag;
		if (drag == null || drag.hwnd != hwnd) return;
		var operation:DragOperation = None;
		if (User32.GetAsyncKeyState(1) < 0) {
			User32.SetTimer(hwnd, FILE_DRAG_TIMER, 10, Ptr.nil());
			operation = drag.run();
			User32.KillTimer(hwnd, FILE_DRAG_TIMER);
		} else drag.cancel();
		fileDrag = null;
		OsThread.back(() -> drag.done(operation));
	}
	#end

	function setTitle(t:String)
		OsThread.run(() -> Arena.scoped(a -> User32.SetWindowTextW(hwnd, a.wstring(t))));

	// (the outer size of a client area of w x h points)
	function outer(w:Int, h:Int):{w:Int, h:Int}
		return Arena.scopedValue(a -> {
			var r = a.make(RECT);
			r.value.right = Math.round(w * scale);
			r.value.bottom = Math.round(h * scale);
			User32.AdjustWindowRectExForDpi(r, style(), 0, 0, Math.round(scale * 96));
			// (inset: no caption above the client area)
			if (owner.titlebar == Inset) r.value.top = 0;
			{w: r.value.right - r.value.left, h: r.value.bottom - r.value.top};
		});

	// (SWP_NOMOVE, SWP_NOZORDER, SWP_NOACTIVATE)
	function resize(w:Int, h:Int)
		OsThread.run(() -> {
			var o = outer(w, h);
			User32.SetWindowPos(hwnd, Ptr.nil(), 0, 0, o.w, o.h, 0x2 | 0x4 | 0x10);
		});

	// on the whole monitor: borderless over it, its style and frame before kept
	var fullscreen = false;
	var savedStyle = Ptr.nil();
	final saved = [0, 0, 0, 0];

	// (GWL_STYLE -16; MONITOR_DEFAULTTONEAREST 2; SWP_FRAMECHANGED 0x20,
	// SWP_NOOWNERZORDER 0x200, SWP_NOZORDER 4, SWP_NOACTIVATE 0x10)
	function setFullscreen(on:Bool) {
		if (on == fullscreen) return;
		fullscreen = on;
		OsThread.run(() -> Arena.scoped(a -> {
			if (on) {
				savedStyle = User32.GetWindowLongPtrW(hwnd, -16);
				var r = a.make(RECT);
				User32.GetWindowRect(hwnd, r);
				saved[0] = r.value.left;
				saved[1] = r.value.top;
				saved[2] = r.value.right;
				saved[3] = r.value.bottom;
				var info:Ptr<Int32> = a.alloc(40);
				info[0] = 40;
				User32.GetMonitorInfoW(User32.MonitorFromWindow(hwnd, 2), info);
				// (WS_POPUP, WS_VISIBLE and WS_CLIPCHILDREN: no frame)
				User32.SetWindowLongPtrW(hwnd, -16, Ptr.ofI64((0x80000000 : Int64) | 0x10000000 | 0x02000000));
				User32.SetWindowPos(hwnd, Ptr.nil(), info[1], info[2], info[3] - info[1], info[4] - info[2], 0x20 | 0x200);
			} else {
				User32.SetWindowLongPtrW(hwnd, -16, savedStyle);
				User32.SetWindowPos(hwnd, Ptr.nil(), saved[0], saved[1], saved[2] - saved[0], saved[3] - saved[1], 0x20 | 0x200 | 0x4 | 0x10);
			}
		}));
	}

	// where it takes the pointer (Window.input: x, y, width, height in
	// pixels; null: everywhere). Elsewhere WM_NCHITTEST answers HTTRANSPARENT,
	// which passes a press to this thread's windows alone; for other apps'
	// the window is WS_EX_LAYERED | WS_EX_TRANSPARENT while the pointer is
	// there (as found at each poll)
	var taking:Null<Array<Int>> = null;
	var passing = false;

	function setInput(rects:Null<Array<Int>>)
		OsThread.run(() -> {
			taking = rects;
			track();
		});

	function takes(x:Int, y:Int):Bool {
		var r = taking;
		if (r == null) return true;
		var i = 0;
		while (i + 3 < r.length) {
			if (x >= r[i] && y >= r[i + 1] && x < r[i] + r[i + 2] && y < r[i + 1] + r[i + 3]) return true;
			i += 4;
		}
		return false;
	}

	function track() {
		var pass = taking != null && Arena.scopedValue(a -> {
			var p = a.make(POINT);
			User32.GetCursorPos(p);
			User32.ScreenToClient(hwnd, p);
			!takes(p.value.x, p.value.y);
		});
		if (pass == passing) return;
		passing = pass;
		// (GWL_EXSTYLE; WS_EX_LAYERED 0x80000, WS_EX_TRANSPARENT 0x20; LWA_ALPHA, all of it: its pixels as they are)
		var ex = User32.GetWindowLongPtrW(hwnd, -20).toI64();
		User32.SetWindowLongPtrW(hwnd, -20, Ptr.ofI64(pass ? ex | 0x80020 : ex & ~(0x80020 : Int64)));
		if (pass) User32.SetLayeredWindowAttributes(hwnd, 0, 255, 2);
	}

	// (Window.backdrop: DWMWA_SYSTEMBACKDROP_TYPE 38, Windows 11 22H2 on:
	// DWMSBT_NONE 1, MAINWINDOW 2 (Mica: mica and sidebar), TRANSIENTWINDOW 3 (Acrylic); the
	// frame extended over the client area (MARGINS -1), the backdrop behind
	// it all; no glass)
	function setBackdrop(b:WindowBackdrop):Bool {
		if (b == Glass) return false;
		return OsThread.get(() -> Arena.scopedValue(a -> {
			var m:Ptr<Int32> = a.alloc(16), v:Ptr<Int32> = a.alloc(4);
			for (i in 0...4)
				m[i] = b == None ? 0 : -1;
			v.value = b == None ? 1 : b == Blur ? 3 : 2;
			var ok = Dwmapi.DwmSetWindowAttribute(hwnd, 38, v, 4) >= 0;
			if (ok) Dwmapi.DwmExtendFrameIntoClientArea(hwnd, m);
			// (an inset title bar's buttons are the app's: DWM draws its own in an extended frame, under them, while
			// the window has a system menu: WS_SYSMENU 0x80000 off; GWL_STYLE, SWP_FRAMECHANGED and nothing else)
			if (ok && owner.titlebar == Inset) {
				var s = User32.GetWindowLongPtrW(hwnd, -16).toI64();
				User32.SetWindowLongPtrW(hwnd, -16, Ptr.ofI64(b == None ? s | 0x80000 : s & ~(0x80000 : Int64)));
				User32.SetWindowPos(hwnd, Ptr.nil(), 0, 0, 0, 0, 0x20 | 0x1 | 0x2 | 0x4 | 0x10);
			}
			ok;
		}));
	}

	// (Window.dark: DWMWA_USE_IMMERSIVE_DARK_MODE 20, Windows 10 20H1 on; before, nothing)
	function setDark(on:Bool)
		OsThread.run(() -> Arena.scoped(a -> {
			var v:Ptr<Int32> = a.alloc(4);
			v.value = on ? 1 : 0;
			Dwmapi.DwmSetWindowAttribute(hwnd, 20, v, 4);
		}));

	// (Window.onTop: HWND_TOPMOST -1, HWND_NOTOPMOST -2; SWP_NOMOVE, NOSIZE, NOACTIVATE)
	function setOnTop(on:Bool)
		OsThread.run(() -> User32.SetWindowPos(hwnd, Ptr.ofI64(on ? -1 : -2), 0, 0, 0, 0, 0x2 | 0x1 | 0x10));

	// (Window.taskbar false: WS_EX_TOOLWINDOW 0x80, out of the task bar and
	// Alt+Tab; hidden and shown again, as the task bar reads it when shown)
	function setTaskbar(on:Bool)
		OsThread.run(() -> {
			var ex = User32.GetWindowLongPtrW(hwnd, -20).toI64(), shown = User32.IsWindowVisible(hwnd) != 0;
			if (shown) User32.ShowWindow(hwnd, 0);
			User32.SetWindowLongPtrW(hwnd, -20, Ptr.ofI64(on ? ex & ~(0x80 : Int64) : ex | 0x80));
			if (shown) User32.ShowWindow(hwnd, 4); // (SW_SHOWNOACTIVATE)
		});

	// (Window.workArea: the monitor's rcWork, clear of the task bar)
	function workArea():Rect
		return OsThread.get(() -> Arena.scopedValue(a -> {
			var info:Ptr<Int32> = a.alloc(40);
			info[0] = 40;
			User32.GetMonitorInfoW(User32.MonitorFromWindow(hwnd, 2), info);
			var k = scale;
			({x: Math.ceil(info[5] / k), y: Math.ceil(info[6] / k), width: Math.floor((info[7] - info[5]) / k), height: Math.floor((info[8] - info[6]) / k)} : Rect);
		}));

	// the frame's shadow (DWMWA_NCRENDERING_POLICY: DWMNCRP_DISABLED 1, its frame not drawn by DWM: no shadow; DWMNCRP_ENABLED 2)
	var shadow = true;

	function setShadow(on:Bool) {
		if (on == shadow) return;
		shadow = on;
		OsThread.run(() -> Arena.scoped(a -> {
			var v:Ptr<Int32> = a.alloc(4);
			v.value = on ? 2 : 1;
			Dwmapi.DwmSetWindowAttribute(hwnd, 2, v, 4);
		}));
	}

	// (SW_MINIMIZE 6, SW_MAXIMIZE 3, SW_RESTORE 9)
	function minimize()
		OsThread.run(() -> User32.ShowWindow(hwnd, 6));

	function maximized():Bool
		return OsThread.get(() -> User32.IsZoomed(hwnd) != 0);

	function maximize(on:Bool)
		OsThread.run(() -> User32.ShowWindow(hwnd, on ? 3 : 9));

	// the frame's thickness at the window's DPI (SM_CXFRAME 32, SM_CYFRAME 33, SM_CXPADDEDBORDER 92)
	function frame(y:Bool):Int {
		var dpi = User32.GetDpiForWindow(hwnd);
		return User32.GetSystemMetricsForDpi(y ? 33 : 32, dpi) + User32.GetSystemMetricsForDpi(92, dpi);
	}

	// an inset title bar's answer at a point of the screen: the window's edges, the app's regions and buttons
	// (a message's screen point, in the client area's pixels)
	function client(lParam:Int64):{x:Int, y:Int}
		return Arena.scopedValue(a -> {
			var p = a.make(POINT);
			p.value.x = lParam.toInt() << 16 >> 16;
			p.value.y = lParam.toInt() >> 16;
			User32.ScreenToClient(hwnd, p);
			{x: p.value.x, y: p.value.y};
		});

	function titleHit(lParam:Int64):TitleHit
		return Arena.scopedValue(a -> {
			var p = a.make(POINT);
			p.value.x = lParam.toInt() << 16 >> 16;
			p.value.y = lParam.toInt() >> 16;
			User32.ScreenToClient(hwnd, p);
			// (the app's answer from its own thread: asked while the main thread reads input, OsThread.hold)
			var at = owner.titlebarAt, x = p.value.x, y = p.value.y;
			var app = at == null ? Content : OsThread.hold(() -> at(x, y));
			var edges = !maximized() && !fullscreen;
			if (owner.titlebar == Inset) {
				// (Left, right, and bottom resize borders are handled outside the client rect by DefWindowProcW
				// via WM_NCCALCSIZE; only the top resize edge sits inside the client rect so scrollbars at the
				// right and bottom edges are never stolen by HTLEFT/HTRIGHT/HTBOTTOM.)
				var b = frame(true);
				if (edges && b > 0 && y < b) {
					var corner = b * 2;
					if (x < corner) TopLeft else if (x >= surface.width - corner) TopRight else Top;
				} else app;
			} else {
				TitleBars.hit(x, y, surface.width, surface.height, frame(true), edges, app);
			}
		});

	function raise()
		OsThread.run(() -> {
			User32.ShowWindow(hwnd, 9); // (SW_RESTORE)
			User32.SetForegroundWindow(hwnd);
		});

	// the client area's top left on the screen, in points
	function position():{x:Int, y:Int}
		return OsThread.get(() -> Arena.scopedValue(a -> {
			var p = a.make(POINT);
			User32.ClientToScreen(hwnd, p);
			{x: Math.round(p.value.x / scale), y: Math.round(p.value.y / scale)};
		}));

	// (the frame's offset from the client area: AdjustWindowRectExForDpi's; SWP_NOSIZE 1)
	function moveTo(x:Int, y:Int)
		OsThread.run(() -> Arena.scoped(a -> {
			var r = a.make(RECT);
			User32.AdjustWindowRectExForDpi(r, style(), 0, 0, Math.round(scale * 96));
			if (owner.titlebar == Inset) r.value.top = 0;
			User32.SetWindowPos(hwnd, Ptr.nil(), Math.round(x * scale) + r.value.left, Math.round(y * scale) + r.value.top, 0, 0, 0x1 | 0x4 | 0x10);
		}));

	// a Resize not told yet (before the loop)
	var pending = false;

	// (answered at WM_GETMINMAXINFO)
	var minW = 0;
	var minH = 0;

	function setMinSize(w:Int, h:Int) {
		minW = w;
		minH = h;
	}

	// (IDC_ARROW, IDC_HAND, IDC_IBEAM, IDC_CROSS, IDC_SIZEALL, IDC_NO, IDC_SIZEWE, IDC_SIZENS;
	// no open or closed hand: IDC_HAND and IDC_SIZEALL)
	function setCursor(c:Cursor)
		OsThread.run(() -> {
			cursor = User32.LoadCursorW(Ptr.nil(), Ptr.ofI64([32512, 32649, 32513, 32515, 32646, 32648, 32644, 32645, 32649, 32646][c.index()]));
			User32.SetCursor(cursor);
		});

	// text input through TSF (null: not made yet, or TSF not there)
	// (a Tsf; Any, and each use under Platform.os() == 2: the other targets never
	// reach its type, nor link its libraries)
	var tsf:Any = null;

	function textInputTsf(x:Int, y:Int, width:Int, height:Int):Bool {
		if (Platform.os() == 2) {
			if (tsf == null && Tsf.available()) tsf = new Tsf(hwnd, tsfEvent);
			if (tsf != null) {
				(cast tsf : Tsf).area(x, y, width, height);
				return true;
			}
		}
		return false;
	}

	// (TSF's edits as the window's events)
	function tsfEvent(kind:EventKind, text:String, x:Int, y:Int) {
		var e = event;
		e.kind = kind;
		e.window = owner;
		e.text = text;
		e.x = x;
		e.y = y;
		e.mods = 0;
		dispatch(e);
	}

	// text input on at the caret: TSF's document manager the window's focus,
	// else (no TSF) the IME's composition at the caret, its candidates below
	// it (CFS_POINT; CFS_EXCLUDE: not over the caret's area)
	function textInputArea(x:Int, y:Int, width:Int, height:Int)
		OsThread.run(() -> textInputNow(x, y, width, height));

	function textInputNow(x:Int, y:Int, width:Int, height:Int) {
		if (textInputTsf(x, y, width, height)) return;
		var imc = Imm32.ImmGetContext(hwnd);
		if (imc.isNull()) return;
		Arena.scoped(a -> {
			var f:Ptr<Int32> = a.alloc(32);
			f[0] = 2;
			f[1] = x;
			f[2] = y;
			f[3] = x;
			f[4] = y;
			f[5] = x + width;
			f[6] = y + height;
			Imm32.ImmSetCompositionWindow(imc, f);
			f[0] = 0;
			f[1] = 0x80;
			f[2] = x;
			f[3] = y + height;
			f[4] = x;
			f[5] = y;
			f[6] = x + width;
			f[7] = y + height;
			Imm32.ImmSetCandidateWindow(imc, f);
		});
		Imm32.ImmReleaseContext(hwnd, imc);
	}

	function stopTextInput()
		OsThread.run(() -> if (Platform.os() == 2 && tsf != null) (cast tsf : Tsf).focus(false));

	function textContext(text:String, start:Int, end:Int)
		OsThread.run(() -> if (Platform.os() == 2 && tsf != null) (cast tsf : Tsf).textContext(text, start, end));

	// the clipboard's text: UTF-16 in movable global memory (CF_UNICODETEXT),
	// which the clipboard owns once set
	function writeClipboard(text:String)
		OsThread.run(() -> writeClipboardNow(text));

	function writeClipboardNow(text:String) {
		if (!openClipboard()) return;
		User32.EmptyClipboard();
		var n = text.length;
		var mem = Kernel32.GlobalAlloc(2, (2 * n + 2 : Int64)); // GMEM_MOVEABLE
		if (mem.isNull()) {
			User32.CloseClipboard();
			throw "helder.app.os: GlobalAlloc failed";
		}
		var p:Ptr<UInt16> = Kernel32.GlobalLock(mem);
		for (i in 0...n)
			p[i] = StringTools.fastCodeAt(text, i);
		p[n] = 0;
		Kernel32.GlobalUnlock(mem);
		if (User32.SetClipboardData(13, mem).isNull()) Kernel32.GlobalFree(mem);
		User32.CloseClipboard();
	}

	// (another program may hold it a moment, as Chromium finds: tried again
	// five times 5 ms apart, then the copy or paste is not done, no error)
	function openClipboard():Bool {
		for (i in 0...5) {
			if (User32.OpenClipboard(hwnd) != 0) return true;
			Kernel32.Sleep(5);
		}
		return false;
	}

	function readClipboard():Null<String>
		return OsThread.get(readClipboardNow);

	function readClipboardNow():Null<String> {
		if (!openClipboard()) return null;
		var mem = User32.GetClipboardData(13);
		var text:Null<String> = null;
		if (!mem.isNull()) {
			var p:Ptr<UInt16> = Kernel32.GlobalLock(mem);
			if (!p.isNull()) {
				var max = Kernel32.GlobalSize(mem).toInt() >> 1, b = new StringBuf(), i = 0;
				while (i < max && p[i] != 0) {
					b.addChar(p[i]);
					i++;
				}
				text = b.toString();
				Kernel32.GlobalUnlock(mem);
			}
		}
		User32.CloseClipboard();
		return text;
	}

	static function find(hwnd:Ptr):Null<WinWindow> {
		for (w in open)
			if (w.hwnd == hwnd) return w;
		return null;
	}

	// dispatches the pending events (through the window procedure)
	static function poll(onFrame:Void->Void, onEvent:Event->Void)
		OsThread.run(() -> pollNow(onFrame, onEvent));

	static function pollNow(onFrame:Void->Void, onEvent:Event->Void) {
		WinWindow.onFrame = onFrame;
		WinWindow.onEvent = onEvent;
		for (w in open)
			w.track();
		// (the windows polled before the last frame: drawn by it, shown now)
		for (w in open)
			if (w.hidden) {
				if (w.polled) {
					w.hidden = false;
					User32.ShowWindow(w.hwnd, WM.SW_SHOW);
				} else w.polled = true;
			}
		for (w in open.copy())
			if (w.pending) {
				w.pending = false;
				var e = event;
				e.kind = Resize;
				e.window = w.owner;
				e.x = w.surface.width;
				e.y = w.surface.height;
				dispatch(e);
			}
		// (what the main thread read while the program ran on first, translated then, as routed then)
		var k = 0;
		while (k < pumped.length) {
			var m = pumped[k];
			preRouted = pumpedRoutes[3 * k];
			preGesture = pumpedRoutes[3 * k + 1];
			preMods = pumpedRoutes[3 * k + 2];
			k++;
			User32.DispatchMessageW(m);
			preRouted = preMods = -1;
		}
		for (m in pumped)
			LibC.free(m);
		pumped.resize(0);
		pumpedRoutes.resize(0);
		held = false;
		while (User32.PeekMessageW(msg, Ptr.nil(), 0, 0, WM.PM_REMOVE) != 0) {
			User32.TranslateMessage(msg);
			User32.DispatchMessageW(msg);
		}
	}

	// waits for a message in the main thread's queue (or one it read), or seconds
	static function wait(seconds:Float)
		OsThread.run(() -> if (pumped.length == 0) {
			if (wakeHandle.isNull()) User32.MsgWaitForMultipleObjects(0, Ptr.nil(), 0, Std.int(seconds * 1000), WM.QS_ALLINPUT)
			else User32.MsgWaitForMultipleObjects(1, wakeHandle, 0, Std.int(seconds * 1000), WM.QS_ALLINPUT);
		});

	// --- the input read while the program runs on (OsThread.waitMain: Layers' compositor)

	// (the messages the main thread took and kept for the program's next poll; their routes, gestures and modifiers)
	static final pumped:Array<Ptr<MSG>> = [];
	static final pumpedRoutes:Array<Int> = [];
	static var preRouted = -1;
	static var preGesture = 0;
	static var preMods = -1;
	// (a modal loop's start read: no more until the program's poll has dispatched it)
	static var held = false;
	static var wakeHandle:Ptr<Ptr> = Ptr.nil();
	static final peeked = new Event();
	// (QS_KEY | QS_MOUSE | QS_RAWINPUT; as PeekMessage's PM_QS_INPUT; PM_QS_POSTMESSAGE)
	static inline var QS_INPUT = 0x407;
	static inline var PM_QS_INPUT = 0x04070000;
	static inline var PM_QS_POSTMESSAGE = 0x00980000;

	// (whether a window's compositor takes the input as it is read)
	static function routing():Bool {
		for (w in open)
			if (w.owner.route != null) return true;
		return false;
	}

	// the main thread's wait while the program runs on: the input messages
	// taken from its queue, each routed to its window's compositor at once,
	// translated (its characters kept after it) and kept for the program's
	// poll; false where no window has a compositor, or a modal loop's start
	// waits for the program
	static function pump():Bool {
		if (held || !routing()) return false;
		User32.MsgWaitForMultipleObjects(1, wakeHandle, 0, 1000, QS_INPUT);
		while (!held) {
			var m:Ptr<MSG> = LibC.malloc(48);
			if (User32.PeekMessageW(m, Ptr.nil(), 0, 0, WM.PM_REMOVE | PM_QS_INPUT) == 0) {
				LibC.free(m);
				break;
			}
			var k:Int = m.value.message;
			keep(m, true);
			if (k >= WM.KEYDOWN && k <= WM.SYSKEYUP) {
				User32.TranslateMessage(m);
				while (true) {
					var c:Ptr<MSG> = LibC.malloc(48);
					// (WM_CHAR to WM_UNICHAR, posted by TranslateMessage)
					if (User32.PeekMessageW(c, Ptr.nil(), 0x102, 0x109, WM.PM_REMOVE | PM_QS_POSTMESSAGE) == 0) {
						LibC.free(c);
						break;
					}
					keep(c, false);
				}
			}
			// (a press on the frame, a system key: moving, sizing or the menu's loop, which reads what follows)
			if ((k >= 0xA1 && k <= 0xAD && k != 0xA2 && k != 0xA5 && k != 0xA8) || k == WM.SYSKEYDOWN || k == WM.SYSKEYUP) held = true;
		}
		return true;
	}

	static function keep(m:Ptr<MSG>, route:Bool) {
		var r = 0, g = 0;
		var w = route ? find(m.value.hwnd) : null;
		if (w != null) {
			var e = peeked;
			e.kind = None;
			e.window = w.owner;
			if (w.input(e, m.value.message, m.value.wParam, m.value.lParam)) {
				Window.routed(e);
				r = e.routed;
				g = e.gesture;
			}
		}
		pumped.push(m);
		pumpedRoutes.push(r);
		pumpedRoutes.push(g);
		pumpedRoutes.push(mods());
	}

	// a key, a mouse's move, press or wheel as e (false: none)
	function input(e:Event, message:Int, wParam:Int64, lParam:Int64):Bool {
		e.phase = e.momentum = 0;
		e.eased = false;
		switch message {
			case WM.KEYDOWN | WM.KEYUP | WM.SYSKEYDOWN | WM.SYSKEYUP:
				e.kind = message == WM.KEYDOWN || message == WM.SYSKEYDOWN ? KeyDown : KeyUp;
				e.key = keySym(wParam.toInt());
				e.mods = mods();
			case WM.MOUSEMOVE | WM.LBUTTONDOWN | WM.LBUTTONUP | WM.RBUTTONDOWN | WM.RBUTTONUP | WM.MBUTTONDOWN | WM.MBUTTONUP:
				e.kind = switch message {
					case WM.MOUSEMOVE: MouseMove;
					case WM.LBUTTONDOWN | WM.RBUTTONDOWN | WM.MBUTTONDOWN: MouseDown;
					case _: MouseUp;
				}
				e.button = switch message {
					case WM.LBUTTONDOWN | WM.LBUTTONUP: 1;
					case WM.MBUTTONDOWN | WM.MBUTTONUP: 2;
					case WM.RBUTTONDOWN | WM.RBUTTONUP: 3;
					case _: 0;
				}
				e.mods = mods();
				// (signed 16-bit client coordinates)
				e.x = lParam.toInt() << 16 >> 16;
				e.y = lParam.toInt() >> 16;
			case WM.MOUSEWHEEL | WM.MOUSEHWHEEL:
				// (WHEEL_DELTA, 120, a notch: SPI_GETWHEELSCROLLLINES * ~33.33 CSS px
				// = 100 CSS px at Windows' default 3 lines, matching Edge/Chrome;
				// discrete detents smooth-glide, precision touchpad fractional deltas stay 1:1)
				var delta = wParam.toInt() >> 16;
				if (delta == 0) return false;
				Arena.scoped(a -> {
					var p = a.make(POINT);
					p.value.x = lParam.toInt() << 16 >> 16;
					p.value.y = lParam.toInt() >> 16;
					User32.ScreenToClient(hwnd, p);
					e.x = p.value.x;
					e.y = p.value.y;
				});
				e.kind = Scroll;
				e.mods = mods();
				e.eased = (delta % 120) == 0;
				var px = delta / 120.0 * (wheelScrollLines() * 33.3333) * scale;
				// (the vertical wheel up is positive, the horizontal one right)
				e.deltaX = message == WM.MOUSEHWHEEL ? px : 0;
				e.deltaY = message == WM.MOUSEWHEEL ? -px : 0;
			case _:
				return false;
		}
		return true;
	}

	static var highSurrogate = 0;

	// the modifiers held (VK_SHIFT, VK_CONTROL, VK_MENU: Alt, VK_LWIN, VK_RWIN)
	static function mods():Int
		return preMods >= 0 ? preMods : ((User32.GetKeyState(0x10) & 0x8000) != 0 ? Mods.SHIFT : 0) | ((User32.GetKeyState(0x11) & 0x8000) != 0 ? Mods.CONTROL : 0)
			| ((User32.GetKeyState(0x12) & 0x8000) != 0 ? Mods.ALT : 0)
			| ((User32.GetKeyState(0x5B) & 0x8000) != 0 || (User32.GetKeyState(0x5C) & 0x8000) != 0 ? Mods.META : 0);

	@:hxmc.callback static function wndProc(hwnd:Ptr, message:Int, wParam:Int64, lParam:Int64):Int64 {
		var w = find(hwnd);
		if (w == null) return User32.DefWindowProcW(hwnd, message, wParam, lParam);
		var e = event;
		e.kind = None;
		e.window = w.owner;
		switch message {
			#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
			case START_FILE_DRAG:
				w.runFileDrag();
				return 0;
			case WM.TIMER if (wParam == FILE_DRAG_TIMER):
				if (onFrame != null && App.windows.length > 0) OsThread.back(onFrame);
				return 0;
			#end
			case WM.GETOBJECT if (getObject != null):
				var f = getObject;
				var r = OsThread.hold(() -> f(hwnd, wParam, lParam));
				var none:Int64 = 0;
				if (r != none) return r;
			case 0x0111 if (command != null && lParam.toInt() == 0 && (wParam.toInt() >>> 16) == 0): // WM_COMMAND, a menu's
				var f = command, id = wParam.toInt() & 0xFFFF;
				if (OsThread.hold(() -> f(hwnd, id))) return 0;
			case 0x0133 if (editColors != null): // WM_CTLCOLOREDIT
				var f = editColors;
				var r = OsThread.hold(() -> f(Ptr.ofI64(wParam), Ptr.ofI64(lParam)));
				var none:Int64 = 0;
				if (r != none) return r;
			case 0x0083 if (w.owner.titlebar == Inset && wParam.toInt() != 0 && !w.fullscreen): // WM_NCCALCSIZE
				// (NCCALCSIZE_PARAMS' first RECT: the window's, made the client area's)
				var r:Ptr<RECT> = Ptr.ofI64(lParam), fx = w.frame(false), fy = w.frame(true);
				r.value.left += fx;
				r.value.right -= fx;
				r.value.bottom -= fy;
				if (User32.IsZoomed(hwnd) != 0) r.value.top += fy;
				return 0;
			case 0x0084 if (w.taking != null && !w.takes(w.client(lParam).x, w.client(lParam).y)): // WM_NCHITTEST outside its input
				return -1; // (HTTRANSPARENT)
			case 0x0084 if (w.owner.titlebar != Standard && !w.fullscreen): // WM_NCHITTEST
				var d = User32.DefWindowProcW(hwnd, message, wParam, lParam);
				if (d.toInt() != WM.HTCLIENT) return d;
				return TitleBars.win32(w.titleHit(lParam));
			case 0x00A0 if (w.owner.titlebar == Inset && (wParam.toInt() == 9 || wParam.toInt() == 2)): // WM_NCMOUSEMOVE over HTMAXBUTTON / HTCAPTION
				Arena.scoped(a -> {
					var p = a.make(POINT);
					p.value.x = lParam.toInt() << 16 >> 16;
					p.value.y = lParam.toInt() >> 16;
					User32.ScreenToClient(hwnd, p);
					e.kind = MouseMove;
					e.x = p.value.x;
					e.y = p.value.y;
				});
				dispatch(e);
				if (wParam.toInt() == 9) return 0;
			case 0x00A1 if (w.owner.titlebar == Inset && wParam.toInt() == 9): // WM_NCLBUTTONDOWN: not Windows' own button
				return 0;
			case 0x00A2 if (w.owner.titlebar == Inset && wParam.toInt() == 9): // WM_NCLBUTTONUP: maximised or back
				w.maximize(!w.maximized());
				return 0;
			case WM.GETMINMAXINFO if (w.minW > 0 || w.minH > 0):
				// (MINMAXINFO's ptMinTrackSize, at 24: the outer size)
				var o = w.outer(w.minW, w.minH), p:Ptr = Ptr.ofI64(lParam);
				(p.add(24) : Ptr<Int32>).value = o.w;
				(p.add(28) : Ptr<Int32>).value = o.h;
				return 0;
			case WM.SETCURSOR if (lParam.toInt() & 0xFFFF == WM.HTCLIENT && !w.cursor.isNull()):
				User32.SetCursor(w.cursor);
				return 1;
			case WM.CLOSE:
				e.kind = Close;
				dispatch(e);
				return 0;
			case 0x0014: // WM_ERASEBKGND: the swap chain / blit frame covers it (no white flash during resize)
				return 1;
			#if helder.soft
			// (a frame drawn on the CPU: GDI keeps none, so the window's last
			// frame painted again where Windows asks, PrintWindow's too)
			case WM.PAINT:
				Arena.scoped(a -> {
					var ps = a.alloc(72);
					var dc = User32.BeginPaint(hwnd, ps);
					Blit.repaint(w.surface, dc);
					User32.EndPaint(hwnd, ps);
				});
				return 0;
			case 0x0318: // WM_PRINTCLIENT
				Blit.repaint(w.surface, Ptr.ofI64(wParam));
				return 0;
			#else
			case WM.PAINT:
				// (DefWindowProc validates the window)
				e.kind = Redraw;
			#end
			case WM.SIZE:
				// (no loop yet, a size set before App.run: told at its first poll)
				if (w.measure()) {
					if (onEvent == null) w.pending = true else {
						e.kind = Resize;
						e.x = w.surface.width;
						e.y = w.surface.height;
						dispatch(e);
						e.kind = None;
						if (w.inSizing && onFrame != null && App.windows.length > 0) {
							w.lastSizingFrame = haxe.Timer.stamp();
							OsThread.back(onFrame);
						}
					}
				}
			case WM.KEYDOWN | WM.KEYUP | WM.SYSKEYDOWN | WM.SYSKEYUP | WM.MOUSEMOVE | WM.LBUTTONDOWN | WM.LBUTTONUP | WM.RBUTTONDOWN | WM.RBUTTONUP | WM.MBUTTONDOWN | WM.MBUTTONUP:
				var btnBit = switch message {
					case WM.LBUTTONDOWN | WM.LBUTTONUP: 1;
					case WM.MBUTTONDOWN | WM.MBUTTONUP: 2;
					case WM.RBUTTONDOWN | WM.RBUTTONUP: 4;
					case _: 0;
				}
				if (btnBit != 0) {
					if (message == WM.LBUTTONDOWN || message == WM.MBUTTONDOWN || message == WM.RBUTTONDOWN) {
						if (w.buttonsDown == 0) User32.SetCapture(hwnd);
						w.buttonsDown |= btnBit;
					} else {
						w.buttonsDown &= ~btnBit;
						if (w.buttonsDown == 0) User32.ReleaseCapture();
					}
				}
				#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
				if (message == WM.LBUTTONDOWN) w.leftDown = true;
				if (message == WM.LBUTTONUP) w.leftDown = false;
				#end
				w.input(e, message, wParam, lParam);
			case WM.CAPTURECHANGED:
				if (w.buttonsDown != 0) {
					var heldButtons = w.buttonsDown;
					w.buttonsDown = 0;
					#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
					w.leftDown = false;
					#end
					var cx = 0, cy = 0;
					Arena.scoped(a -> {
						var p = a.make(POINT);
						User32.GetCursorPos(p);
						User32.ScreenToClient(hwnd, p);
						cx = p.value.x;
						cy = p.value.y;
					});
					for (idx in 0...3) {
						if ((heldButtons & (1 << idx)) != 0) {
							e.kind = MouseUp;
							e.button = idx + 1;
							e.mods = mods();
							e.x = cx;
							e.y = cy;
							e.phase = e.momentum = 0;
							e.eased = false;
							dispatch(e);
						}
					}
					e.kind = None;
				}
				return 0;
			case WM.MOUSEWHEEL | WM.MOUSEHWHEEL:
				if (w.input(e, message, wParam, lParam)) {
					dispatch(e);
					return 0;
				}
			case WM.CHAR:
				// (UTF-16: a surrogate pair comes as two messages)
				var c = wParam.toInt() & 0xFFFF;
				if (c >= 0xD800 && c < 0xDC00) {
					highSurrogate = c;
					return 0;
				}
				if (c >= 0xDC00 && c < 0xE000 && highSurrogate != 0) c = 0x10000 + ((highSurrogate - 0xD800) << 10) + (c - 0xDC00);
				highSurrogate = 0;
				if (c >= 0x20 && c != 0x7F) {
					e.kind = TextInput;
					e.text = String.fromCharCode(c);
					e.mods = mods();
					dispatch(e);
				}
				return 0;
			case WM.DPICHANGED:
				// (the new DPI, then the size Windows suggests for it: a Resize from WM_SIZE)
				w.scale = (wParam.toInt() & 0xFFFF) / 96;
				e.kind = ScaleChange;
				dispatch(e);
				var r:Ptr<RECT> = Ptr.ofI64(lParam);
				User32.SetWindowPos(hwnd, Ptr.nil(), r.value.left, r.value.top, r.value.right - r.value.left, r.value.bottom - r.value.top,
					WM.SWP_NOZORDER | WM.SWP_NOACTIVATE);
				return 0;
			case 0x0233: // WM_DROPFILES: the paths (UTF-16), where they were dropped
				var drop = Ptr.ofI64(wParam), files = [];
				var n = Shell32.DragQueryFileW(drop, -1, Ptr.nil(), 0);
				for (i in 0...n) {
					var len = Shell32.DragQueryFileW(drop, i, Ptr.nil(), 0);
					var buf:Ptr<UInt16> = LibC.malloc((2 * len + 2 : Int64));
					Shell32.DragQueryFileW(drop, i, buf, len + 1);
					var b = new StringBuf(), k = 0;
					while (k < len && buf[k] != 0) {
						var c:Int = buf[k++];
						// (a surrogate pair: one code point)
						if (c >= 0xD800 && c < 0xDC00 && k < len) c = 0x10000 + ((c - 0xD800) << 10) + ((buf[k++] : Int) - 0xDC00);
						b.addChar(c);
					}
					LibC.free(buf);
					files.push(b.toString());
				}
				Arena.scoped(a -> {
					var p = a.make(POINT);
					Shell32.DragQueryPoint(drop, p);
					e.x = p.value.x;
					e.y = p.value.y;
				});
				Shell32.DragFinish(drop);
				if (files.length > 0) {
					e.kind = Drop;
					e.files = files;
					dispatch(e);
				}
				return 0;
			case WM.ENTERSIZEMOVE:
				w.inSizing = false;
				w.lastSizingFrame = 0.0;
			case WM.SIZING:
				// (Only start the live-redraw timer when actually resizing, NOT when dragging
				// the window by its titlebar — during pure moves DWM moves the window natively
				// without stalling the Win32 message thread on OsThread.back(onFrame).)
				if (!w.inSizing) {
					w.inSizing = true;
					if (!w.sizingTimerOn) {
						w.sizingTimerOn = true;
						User32.SetTimer(hwnd, SIZING_TIMER, 16, Ptr.nil());
					}
				}
			case WM.EXITSIZEMOVE:
				w.inSizing = false;
				if (w.sizingTimerOn) {
					w.sizingTimerOn = false;
					User32.KillTimer(hwnd, SIZING_TIMER);
				}
			case WM.TIMER if (wParam == SIZING_TIMER):
				// (a frame inside Windows' modal resize loop so async content/animations keep painting)
				if (w.inSizing && onFrame != null && App.windows.length > 0) {
					var now = haxe.Timer.stamp();
					if (now - w.lastSizingFrame >= 0.014) {
						w.lastSizingFrame = now;
						OsThread.back(onFrame);
					}
				}
				return 0;
			case _:
		}
		if (e.kind != None) dispatch(e);
		return User32.DefWindowProcW(hwnd, message, wParam, lParam);
	}

	// (on the program's thread: OsThread; routed by the window's compositor
	// first, unless it was as it was read: pumped)
	static function dispatch(e:Event) {
		if (preRouted >= 0) {
			e.routed = preRouted;
			e.gesture = preGesture;
			preRouted = -1;
		} else
			Window.routed(e);
		var f = onEvent;
		if (f != null) OsThread.back(() -> f(e));
	}

	// a virtual-key code as an X11 KeySym (Event.key): letters lower case,
	// digits and space as they are, the others by table
	static function keySym(vk:Int):Int {
		if (vk >= "A".code && vk <= "Z".code) return vk + 32;
		if ((vk >= "0".code && vk <= "9".code) || vk == " ".code) return vk;
		return switch vk {
			case 0x1B: 0xFF1B; // Escape
			case 0x0D: 0xFF0D; // Return
			case 0x09: 0xFF09; // Tab
			case 0x08: 0xFF08; // BackSpace
			case 0x2E: 0xFFFF; // Delete
			case 0x25: 0xFF51; // Left
			case 0x26: 0xFF52; // Up
			case 0x27: 0xFF53; // Right
			case 0x28: 0xFF54; // Down
			case 0x10: 0xFFE1; // Shift_L
			case 0x11: 0xFFE3; // Control_L
			case 0x12: 0xFFE9; // Alt_L
			case 0x24: 0xFF50; // Home
			case 0x23: 0xFF57; // End
			case 0x21: 0xFF55; // Prior (Page Up)
			case 0x22: 0xFF56; // Next (Page Down)
			case 0x2D: 0xFF63; // Insert
			case 0x5D: 0xFF67; // Menu (VK_APPS)
			case v if (v >= 0x70 && v <= 0x7B): 0xFFBE + v - 0x70; // F1 to F12
			case _: 0;
		}
	}
}
