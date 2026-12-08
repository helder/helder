package helder.app.ui;

import helder.engine.ui.ClipboardHost;
import helder.engine.ui.Clock;
import helder.engine.ui.HtmlView;
import helder.engine.ui.Page;
import helder.engine.ui.PageEvents;
import helder.engine.ui.ScreenContext;

#if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi")
import helder.engine.ui.layers.Compositor;
#end

import helder.gfx.*;

import helder.core.*;
import helder.core.Color;
import helder.gfx.ColorTarget.ClearValue;
import helder.core.math.Vec4;
import helder.app.os.App;
import helder.core.input.Event as OsEvent;
import helder.core.graph.Graph;
import helder.view.Render;
import hxmc.Platform;
import hxmc.unsafe.*;

typedef UiWindowOptions = {
	> helder.app.os.Window.WindowOptions,
	@:optional var antialias:Bool;
}

// what run takes besides the content: plain values
typedef WindowProps = {
	?title:String,
	?width:Int,
	?height:Int,
	?background:Color,
	?dark:Bool,
	?onClose:Void->Void,
	?onDrop:(files:Array<String>, x:Float, y:Float) -> Void,
	?ref:UiWindow->Void,
	?antialias:Bool,
	?titlebar:helder.app.os.TitleBar
};

// A window showing a document (Page: its root, laid out at the window's
// size, scrolled as a page) drawn with the GPU: an helder.app.os Window, its
// gfx Device, a helder.engine.ui.draw.Renderer. The window's events become the
// document's (PageEvents: the pointer, the wheel, keys, text as DOM
// events); a frame updates the document and draws it, when there is
// something new to draw (the page asked for one, the window was resized or
// lost its pixels). run() opens one, its content rendered into the
// document's body, and is the app loop for every UiWindow open, which
// sleeps while none has a frame to draw. Each frame's accessibility tree
// goes to the platform's adapter (the browser's mirror, NSAccessibility,
// UIAccessibility, UI Automation, AT-SPI, Android's provider) and the
// actions asked for come back.
//
//   UiWindow.run(<Todo/>, {title: "Todo", width: 480, height: 560});
@:hxmc.unsafe(gc)
@:typescript
class UiWindow {
	@:typescript public final window:helder.app.os.Window;
	#if !helder.soft
	public var device(default, null):Device;
	public var renderer(default, null):helder.engine.ui.draw.Renderer;
	#end
	#if (helder.headless || helder.soft)
	// the CPU's canvas where it draws a headless run or a -D helder.soft
	// window, else null
	@:noCompletion public var soft(default, null):Null<helder.engine.ui.draw.soft.SoftCanvas> = null;
	#end
	// its pixels a point (the renderer's scale), from its first frame
	@:typescript public var scale(default, null) = 1.0;
	public final page:Page;
	public var background:Color = Color.rgb(0xFFFFFF);
	@:typescript public var onClose:Null<Void->Void>;
	// files dropped on the window: their paths, where (points)
	public var onDrop:Null<(files:Array<String>, x:Float, y:Float) -> Void>;
	// after each frame is drawn and presented
	@:typescript public var onFrame:Null<Void->Void>;
	// when set, the next frame's pixels are read into it before they are
	// presented (RGBA8, rows top to bottom: tests and screenshots)
	@:noCompletion public var capture:Null<haxe.io.Bytes>;

	// how long the loop sleeps at most with nothing to draw (seconds)
	@:noCompletion public static var idleWait = 0.1;

	static final windows:Array<UiWindow> = [];
	static var following = false;

	// (what hover, pointer and the preference queries match: the platform's input devices, a phone's a finger, a
	// desktop's a mouse or trackpad; the system's accessibility settings)
	static function prefs():helder.engine.css.CssMedia.CssMediaPrefs {
		var touch = Platform.os() == 1 && Platform.apple() >= 1 || Platform.target() >= 9;
		var s = helder.web.Preferences;
		return {
			pointer: touch ? "coarse" : "fine",
			anyPointer: touch ? "coarse" : "fine",
			hover: touch ? "none" : "hover",
			anyHover: touch ? "none" : "hover",
			reducedMotion: s.reducedMotion.peek(),
			contrast: switch s.contrast.peek() {
				case More: "more";
				case Less: "less";
				case Custom: "custom";
				case _: "no-preference";
			},
			forcedColors: s.forcedColors.peek(),
			invertedColors: s.invertedColors.peek()
		};
	}
	var redraw = true;
	var drawnW = 0;
	var drawnH = 0;
	var drawnScale = 0.0;
	var accessSent = -1;
	// the tree sent to the browser's mirror last
	var access:Null<helder.engine.ui.access.AccessTree>;
	// the platform's accessibility adapter (one of helder.engine.ui.access's; Any: the other targets never reach its type)
	var adapter:Any = null;
	final pass:PassDesc = {colors: [{load: Clear, clear: new Vec4(1, 1, 1, 1)}]};

	public function new(options:UiWindowOptions) {
		var width = options.width, height = options.height, antialias = options.antialias != false;
		window = new helder.app.os.Window({title: options.title, width: width, height: height, titlebar: options.titlebar, transparent: options.transparent});
		// (Android: text fields get the soft keyboard and the input method; dropped with the node window, 6a53ff984)
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) helder.platform.android.TextInput.enable(); #end
		#if (helder.headless || helder.soft)
		if (helder.engine.ui.draw.soft.SoftCanvas.wanted() #if !helder.soft || (device = gpu(window.surface, antialias)) == null #end) {
			soft = new helder.engine.ui.draw.soft.SoftCanvas();
			soft.groups = true;
			soft.steps = true;
		} else
		#end
		{
			#if !helder.soft
			#if !helder.headless device = Device.create(window.surface, {antialias: antialias, thread: true}); #end
			renderer = new helder.engine.ui.draw.Renderer(device);
			renderer.groups = true;
			renderer.steps = true;
			#if (!helder.headless && hxmc.target != "wasm32-wasi")
			// (the compositor: scrolling at the display's rate while the program is busy)
			if (Compositor.wanted(device)) {
				var c = new Compositor(device);
				if (c.start()) {
					compositor = c;
					window.route = c.route;
					if (helder.app.os.App.beforeEvents.indexOf(drainAll) < 0) helder.app.os.App.beforeEvents.push(drainAll);
				}
			}
			#end
			#end
		}
		if (windows.length == 0 && helder.app.os.App.trims.indexOf(trimAll) < 0) helder.app.os.App.trims.push(trimAll);
		page = new Page(width, height);
		#if !helder.headless
		// (macOS: its trackpad's gestures and momentum as its own views take them, Trackpad's; Linux's
		// touchpads, Wayland's: GTK's kinetic glide)
		page.elastic = Platform.os() == 1 && Platform.apple() < 1;
		// (macOS's overlay scrollers drawn by AppKit, for every appearance: their sizes, their hover's track and wider thumb)
		#if (!helder.os || helder.os == "macos")
		if (Platform.os() == 1 && Platform.apple() < 1) page.scrollbarArt = new helder.platform.apple.MacScrollbarArt();
		#end
		#if (!helder.os || helder.os == "windows")
		if (Platform.os() == 2) {
			page.scrollbarArt = new helder.platform.windows.WinScrollbarArt();
			page.alwaysShowScrollbars = true;
		}
		#end
		page.kinetic = Platform.os() == 0 && Platform.target() < 9;
		#end
		#if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi")
		if (compositor != null) {
			compositor.mirror.elastic = page.elastic;
			compositor.mirror.kinetic = page.kinetic;
		}
		#end
		page.clipboard = new SystemClipboard(window);
		window.dark = page.dark = helder.web.Preferences.dark.peek();
		page.prefs = prefs();
		// (the settings followed: each window's media queries asked again when they change)
		if (windows.length == 0 && !following) {
			following = true;
			helder.web.Preferences.changed.push(() -> for (w in windows) w.page.prefs = prefs());
		}
		windows.push(this);
		#if (hxmc.dev || helder.devtools)
		// (devtools: the window a target; a release build's own endpoint where asked, DevtoolsServer)
		PageAgent.add(this);
		#if helder.devtools helder.web.devtools.DevtoolsServer.start(); #end
		#end
		#if (hxmc.dev && !helder.headless)
		// (the devtools' Ui.capture {file}: the first window's pixels as shown, RGBA8 after its width and height, u32 LE each)
		if (windows.length == 1) helder.core.dev.Agent.method("Ui.capture", p -> {
			var w = windows.length == 0 ? null : windows[0];
			var c = w == null ? null : #if !helder.soft w.device != null ? w.device.readShown() : #end null;
			if (c == null) return null;
			var head = haxe.io.Bytes.alloc(8);
			head.setInt32(0, c.width);
			head.setInt32(4, c.height);
			var b = new haxe.io.BytesBuffer();
			b.add(head);
			b.add(c.pixels);
			sys.io.File.saveBytes(p.file, b.getBytes());
			return {width: c.width, height: c.height};
		});
		#end
		#if helder.headless
		// (a headless run: the events and clock the run's virtual time)
		Page.now = () -> helder.core.async.Time.now;
		var run = helder.platform.headless.Headless.run;
		Clock.reducedMotion = run.reducedMotion;
		if (run.inspector == null) run.inspector = new helder.engine.ui.draw.PageInspector(page);
		#end
	}

	#if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi")
	// the window's compositor (null: none, scrolling the program's alone)
	@:noCompletion public var compositor(default, null):Null<Compositor> = null;

	// (at each turn's start, a window's last frame presented: until its next
	// is taken without queueing (Device.waitFrame), then what the compositors
	// scrolled taken, the input after it the frame's)
	static function drainAll()
		for (w in windows) {
			if (w.presents) {
				w.presents = false;
				w.device.waitFrame();
			}
			if (w.compositor != null) w.compositor.drain(w.page);
		}

	var presents = false;
	#end

	// the window's HTML document
	public var document(get, never):helder.engine.dom.Document;

	inline function get_document():helder.engine.dom.Document
		return page.document;

	// (a test's clock: frames of the same steps the same in two runs)
	@:noCompletion public static var clock:Null<Void->Float> = null;

	// there is something new to draw
	public function needsFrame():Bool {
		var now = #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end;
		return redraw || page.needsFrame || page.mutated() || Clock.active || ScreenContext.main.nextTimer() <= now || capture != null || window.width != drawnW
			|| window.height != drawnH || window.scale != drawnScale || (Page.accessEpoch != accessSent && accessListening()) #if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi") || compositor != null && compositor.moving() #end;
	}

	// draws a frame (the loop calls it when needsFrame), the clock ticked first
	public function frame() {
		Clock.tick(clock != null ? clock() : #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end);
		var s = window.scale, w = window.width, h = window.height;
		scale = w / Math.max(1, Math.round(w / s));
		#if !helder.soft if (renderer != null) renderer.scale = scale; #end
		page.resize(w / scale, h / scale);
		page.scale = scale;
		page.update();
		window.cursor = page.cursor;
		// (the compositor gliding: the program busy too, a full collection would stop its frames with the program's)
		#if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi")
		if (compositor != null && compositor.moving()) helder.app.os.App.active();
		#end
		if (!redraw && !page.needsFrame && capture == null && w == drawnW && h == drawnH && s == drawnScale) {
			if (Page.accessEpoch != accessSent && accessListening()) sendAccess();
			return;
		}
		// (a frame drawn: the program busy, its full collections later, helder.app.os.App's)
		helder.app.os.App.active();
		#if (helder.headless || helder.soft)
		if (soft != null) return softFrame(w, h, s);
		#end
		#if !helder.soft
		var enc = device.beginFrame();
		if (enc == null) return;
		redraw = false;
		drawnW = w;
		drawnH = h;
		drawnScale = s;
		var bg = shown(), a = bg.a / 255;
		// (the same behind the window's frames: a live resize's late frame shows it beside its last, not the system's)
		if (!window.transparent && (bg : Int) != filled) window.fill(filled = (bg : Int));
		ClearValue.set(pass.colors[0], bg.r / 255 * a, bg.g / 255 * a, bg.b / 255 * a, a);
		// (the document's layer drawn from tiles kept between frames: a scroll draws nothing anew)
		renderer.tiles = true;
		renderer.keep = false;
		renderer.background = bg;
		renderer.begin(device.width, device.height);
		#if (!helder.headless && hxmc.target != "wasm32-wasi")
		var c = capture == null ? compositor : null;
		if (c != null) c.begin(renderer, page);
		#end
		page.paint(renderer);
		renderer.prepare(enc);
		enc.beginPass(pass);
		renderer.end(enc);
		enc.endPass();
		#if (!helder.headless && hxmc.target != "wasm32-wasi")
		if (c != null) c.end(renderer);
		#end
		if (renderer.again) redraw = true;
		if (capture != null) {
			device.readPixels(capture);
			capture = null;
		}
		device.endFrame();
		#if (!helder.headless && hxmc.target != "wasm32-wasi")
		presents = true;
		#end
		// (the tree sent where what it reads changed: Page.accessEpoch)
		if (Page.accessEpoch != accessSent) sendAccess();
		textInput();
		syncScroll();
		if (onFrame != null) {
			device.settle();
			onFrame();
		}
		#end
	}

	// (the platform's own scroll views kept in step after a frame, their scrolls taken: helder.engine.ui.scroll's)
	function syncScroll() {
		if (scrolls == null && !scrollsMade) {
			scrollsMade = true;
			scrolls = NativeScrolls.make(window, page);
		}
		if (scrolls != null) scrolls.update();
	}

	var scrolls:Null<helder.engine.ui.scroll.NativeScroll> = null;
	var scrollsMade = false;

	// (the focused text field's text input to the window: helder.engine.ui.text's)
	inline function textInput()
		texts.send(window, page, scale);

	final texts = new helder.app.ui.TextInput();

	var filled = 0;

	function shown():Color
		return window.transparent ? background : Color.rgb((background : Int) & 0xFFFFFF);

	#if (helder.headless || helder.soft)
	#if !helder.soft
	static function gpu(surface:helder.gfx.Surface, antialias:Bool):Null<Device>
		return try Device.create(surface, {antialias: antialias, thread: true}) catch (e:Dynamic) {
			Sys.println('helder: no GPU device ($e): drawn on the CPU');
			null;
		}
	#end

	// (a frame on the CPU: the page painted into the soft canvas, its pixels the headless run's)
	function softFrame(w:Int, h:Int, s:Float) {
		redraw = false;
		drawnW = w;
		drawnH = h;
		drawnScale = s;
		var c = soft;
		c.scale = scale;
		c.begin(w, h, shown());
		page.paint(c);
		if (c.again) redraw = true;
		if (capture != null) {
			c.readPixels(capture);
			capture = null;
		}
		#if helder.headless
		helder.platform.headless.Headless.run.present(window.surface, w, h, c.readPixels);
		#else
		c.present(window.surface);
		#end
		// (the tree sent where what it reads changed: Page.accessEpoch)
		if (Page.accessEpoch != accessSent) sendAccess();
		textInput();
		syncScroll();
		window.cursor = page.cursor;
		if (onFrame != null) onFrame();
	}
	#end

	function accessListening():Bool {
		if (Platform.os() == 3) return access != null;
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1) return adapter != null && (cast adapter : helder.platform.apple.IosAccess).listening(); #end
		#if (!helder.os || helder.os == "macos") if (Platform.os() == 1) return adapter != null && (cast adapter : helder.platform.apple.MacAccess).listening(); #end
		#if (!helder.os || helder.os == "windows") if (Platform.os() == 2) return adapter != null && (cast adapter : helder.platform.windows.Access).listening(); #end
		#if ((!helder.os || helder.os == "linux") && !helder.soft) if (Platform.os() == 0 && Platform.target() < 9) return adapter != null && helder.platform.linux.Access.listening(); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) return adapter != null && (cast adapter : helder.platform.android.Access).listening(); #end
		return false;
	}

	// (the tree's changes to the platform's adapter; the guards inside: each target's imports its own)
	function sendAccess() {
		accessSent = Page.accessEpoch;
		#if (!helder.os || helder.os == "web")
		if (Platform.os() == 3) {
			var t = page.accessTree();
			var json = t.changesJson(access);
			access = t;
			if (json != null) WebMirror.send(window.surface.handle.toI64().toInt(), json);
		}
		#end
		#if (!helder.os || helder.os == "ios")
		if (Platform.apple() >= 1) {
			if (adapter == null) adapter = new helder.platform.apple.IosAccess(window, page);
			(cast adapter : helder.platform.apple.IosAccess).update();
		}
		#end
		#if (!helder.os || helder.os == "macos")
		if (Platform.os() == 1 && Platform.apple() < 1) {
			if (adapter == null) adapter = new helder.platform.apple.MacAccess(window, page);
			(cast adapter : helder.platform.apple.MacAccess).update();
		}
		#end
		#if (!helder.os || helder.os == "windows")
		if (Platform.os() == 2) {
			if (adapter == null) adapter = new helder.platform.windows.Access(window, page);
			(cast adapter : helder.platform.windows.Access).update();
		}
		#end
		#if ((!helder.os || helder.os == "linux") && !helder.soft)
		if (Platform.os() == 0 && Platform.target() < 9) {
			if (adapter == null) adapter = new helder.platform.linux.Access(window, page);
			(cast adapter : helder.platform.linux.Access).update();
		}
		#end
		#if (!helder.os || helder.os == "android")
		if (Platform.target() >= 9) {
			if (adapter == null) adapter = new helder.platform.android.Access(window, page);
			(cast adapter : helder.platform.android.Access).update();
		}
		#end
	}

	// the actions assistive technology asked for (the browser's, Linux's, Android's), done
	function pollAccess() {
		// (the platform's scroll views' scrolls: helder.engine.ui.scroll.NativeScroll's)
		if (scrolls != null) scrolls.poll();
		#if (!helder.os || helder.os == "web") if (Platform.os() == 3 && access != null) WebMirror.poll(page); #end
		#if ((!helder.os || helder.os == "linux") && !helder.soft) if (Platform.os() == 0 && Platform.target() < 9 && adapter != null) helder.platform.linux.Access.dispatch(); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9 && adapter != null) helder.platform.android.Access.dispatch(); #end
	}

	// one of the window's events
	public function handle(e:OsEvent) {
		// (an input: the program busy, its full collections later, helder.app.os.App's; a scripted one's too)
		helder.app.os.App.active();
		var k = scale;
		switch e.kind {
			case Close:
				if (onClose != null) onClose() else close();
			case Resize | Redraw:
				redraw = true;
			case Drop:
				if (onDrop != null) {
					onDrop(e.files.copy(), e.x / k, e.y / k);
					Graph.flush();
				}
			case _:
				PageEvents.deliver(page, e, k);
		}
		window.cursor = page.cursor;
	}

	// (the system wants memory back: every window's)
	static function trimAll() {
		#if !helder.soft
		for (w in windows)
			if (w.renderer != null) w.renderer.trim();
		#end
	}

	@:typescript public function close() {
		if (windows.indexOf(this) < 0) return;
		#if (hxmc.dev || helder.devtools) PageAgent.remove(this); #end
		#if (!helder.os || helder.os == "ios") if (Platform.apple() >= 1 && adapter != null) (cast adapter : helder.platform.apple.IosAccess).dispose(); #end
		#if (!helder.os || helder.os == "macos") if (Platform.os() == 1 && Platform.apple() < 1 && adapter != null) (cast adapter : helder.platform.apple.MacAccess).dispose(); #end
		#if (!helder.os || helder.os == "windows") if (Platform.os() == 2 && adapter != null) (cast adapter : helder.platform.windows.Access).dispose(); #end
		#if ((!helder.os || helder.os == "linux") && !helder.soft) if (Platform.os() == 0 && Platform.target() < 9 && adapter != null) (cast adapter : helder.platform.linux.Access).dispose(); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9 && adapter != null) (cast adapter : helder.platform.android.Access).dispose(); #end
		#if (!helder.headless && !helder.soft && hxmc.target != "wasm32-wasi")
		if (compositor != null) compositor.dispose();
		compositor = null;
		#end
		if (scrolls != null) scrolls.dispose();
		scrolls = null;
		#if !helder.soft if (device != null) device.dispose(); #end
		page.dispose();
		window.close();
		windows.remove(this);
	}

	// A window of content (HTML) opened (options: its title, size...), then the app loop: every window's
	// frames and events until the last closes (on the web it returns, the frames going on).
	@:typescript public static function run(?content:HtmlView, ?options:WindowProps) {
		var o:WindowProps = options ?? {};
		open(content, o);
		loop();
	}

	// a window of content opened, not the loop
	@:typescript public static function open(?content:HtmlView, ?options:WindowProps):UiWindow {
		var o:WindowProps = options ?? {};
		var web = Platform.os() == 3;
		var w = new UiWindow({
			title: o.title ?? "helder",
			width: o.width ?? (web ? 0 : 800),
			height: o.height ?? (web ? 0 : 600),
			antialias: o.antialias != false,
			titlebar: o.titlebar ?? Standard,
			transparent: o.background != null && o.background.a < 255
		});
		if (o.background != null) w.background = o.background;
		if (o.dark != null) w.window.dark = w.page.dark = o.dark;
		w.onClose = o.onClose;
		w.onDrop = o.onDrop;
		if (content != null) Graph.untrack(() -> Render.insert(content, w.document.body, null));
		if (o.ref != null) o.ref(w);
		return w;
	}

	// the app loop: every window's frames and events until the last closes
	@:typescript public static function loop() {
		App.run(() -> {
			var drew = false;
			for (w in windows.copy())
				w.pollAccess();
			for (w in windows.copy())
				if (w.needsFrame()) {
					w.frame();
					drew = true;
				}
			#if !helder.soft
			for (w in windows)
				if (w.device != null) w.device.settle();
			#end
			// (dev builds: whether this turn presented a frame, settled above: a patch is shown at one, Literals)
			#if hxmc.dev helder.core.dev.Hot.drawn = drew; #end
			if (!drew) App.wait(idleWait);
		}, e -> for (w in windows.copy()) if (w.window == e.window) w.handle(e));
	}
}

class SystemClipboard implements ClipboardHost {
	final window:helder.app.os.Window;

	public function new(window:helder.app.os.Window)
		this.window = window;

	public function write(text:String)
		helder.app.os.Clipboard.write(window, text);

	public function read(callback:Null<String>->Void)
		helder.app.os.Clipboard.read(window, callback);
}

#if (!helder.os || helder.os == "web")
@:hxmc.unsafe(gc)
@:noCompletion
class WebMirror {
	public static function send(canvas:Int, json:String)
		Arena.scoped(a -> helder.platform.web.Access.access_update(canvas, a.cstring(json)));

	public static function poll(page:Page)
		Arena.scoped(a -> {
			var p:Ptr<Int32> = a.alloc(8);
			while (helder.platform.web.Access.access_action(p) != 0)
				page.accessAction(p[0], p[1]);
		});
}
#end
