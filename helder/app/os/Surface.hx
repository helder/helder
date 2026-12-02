package helder.app.os;

import hxmc.unsafe.*;

// What a GPU API renders to (helder.gfx's Device.create): the native handles
// of a window, or of a child of one, or nothing (headless: offscreen
// rendering at a fixed size).
enum abstract SurfaceKind(Int) {
	var Headless;
	var X11;
	// an NSView hosting a CAMetalLayer (iOS: a UIView backed by one)
	var Cocoa;
	// a window (HWND)
	var Win32;
	// a canvas element in the browser (WebAssembly)
	var Canvas;
	// an ANativeWindow (Android: the activity's window)
	var Android;
	// a wl_egl_window of a wl_surface (Linux on Wayland: helder.app.os.wayland)
	var Wayland;
}

@:hxmc.unsafe(gc)
@:typescript
class Surface {
	public final kind:SurfaceKind;
	// X11: the Display*; Wayland: the wl_display*; Cocoa: the CAMetalLayer*; Win32: the HINSTANCE (or nil)
	public final display:Ptr;
	// X11: the Window (an XID); Wayland: the wl_egl_window*; Cocoa: the NSView*; Win32: the HWND; Canvas:
	// the canvas's handle in the JavaScript side's table (helder/app/os/browser.mjs);
	// Android: the ANativeWindow* (nil while suspended, another after a Resume: reattach)
	public var handle(default, null):Ptr;
	// Android: what the GPU back end does when the system takes the window
	// (the app goes to the background): let go of everything made on it,
	// before the window goes (a Suspend event follows; the next frame after
	// Resume renders to the new handle)
	public var lost:Null<Void->Void> = null;
	// a frame was handed to the screen (Metal: its drawable presented): a
	// macOS window shows itself at its first, not empty before it
	public var onPresent:Null<Void->Void> = null;
	// a live resize (macOS: the window's edge dragged): its frames presented
	// on the main thread, in the transaction that gives the window its size
	@:noCompletion public var resizing = false;
	// its pixels see-through where their alpha is below 1, premultiplied
	// (Window's transparent, where the system composes it so)
	public var transparent(default, null) = false;
	// (X11: the visual of a transparent window, its EGL config's)
	@:noCompletion public var visual(default, null) = 0;
	// the size in pixels
	@:typescript public var width(default, null):Int;
	@:typescript public var height(default, null):Int;

	public function new(kind:SurfaceKind, display:Ptr, handle:Ptr, width:Int, height:Int) {
		this.kind = kind;
		this.display = display;
		this.handle = handle;
		this.width = width;
		this.height = height;
	}

	@:typescript public static function headless(width:Int, height:Int):Surface
		return new Surface(Headless, Ptr.nil(), Ptr.nil(), width, height);

	// a canvas of the page, by its element id (WebAssembly; a GPU view in
	// a page: not a Window, so no events, and its size is the one it has now)
	public static function canvas(id:String):Surface {
		#if (!helder.os || helder.os == "web")
		var c = Arena.scopedValue(a -> helder.platform.web.Dom.canvas(a.cstring(id)));
		if (c == 0) throw "helder.app.os: no canvas #" + id;
		return new Surface(Canvas, Ptr.nil(), Ptr.ofI64(c), helder.platform.web.Dom.width(c), helder.platform.web.Dom.height(c));
		#else
		throw "helder.app.os: a canvas in a browser only";
		#end
	}

	@:allow(helder.app.os, helder.platform) function resized(w:Int, h:Int) {
		width = w;
		height = h;
	}

	@:allow(helder.app.os, helder.gfx, helder.platform) function see(through:Bool, visual = 0) {
		transparent = through;
		this.visual = visual;
	}

	@:allow(helder.app.os, helder.platform) function reattach(h:Ptr, w:Int, ht:Int) {
		handle = h;
		width = w;
		height = ht;
	}
}
