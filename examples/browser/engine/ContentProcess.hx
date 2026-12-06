package engine;

import haxe.CallStack;
import haxe.Timer;
import haxe.coro.IContinuation;
import haxe.coro.schedulers.ISchedulerHandle;
import haxe.crypto.Base64;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.Color;
import helder.core.async.Async;
import helder.core.async.Loop;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.core.async.Task;
import helder.core.math.Vec4;
import helder.engine.css.CssMedia.CssMediaPrefs;
import helder.engine.css.CssUrl;
import helder.engine.dom.Element;
import helder.engine.ui.Clock;
import helder.engine.ui.Page;
import helder.engine.ui.ScreenContext;
import helder.engine.ui.draw.soft.SoftCanvas;
import helder.web.async.http.Client;
import hxmc.Platform;
import engine.Protocol;

#if !helder.soft
import helder.engine.ui.draw.Renderer;
import helder.gfx.ColorTarget.ClearValue;
import helder.gfx.Device;
import helder.gfx.PassDesc;
import helder.gfx.Surface;
import helder.gfx.Texture;
#end

using StringTools;

#if !helder.soft
private typedef SharedTarget = {
	texture:Texture,
	handle:String,
	w:Int,
	h:Int
}
#end

private typedef NetProxyReply = {
	ok:Bool,
	status:Int,
	ct:String,
	url:String,
	bytes:Null<Bytes>,
	err:String
}

private class PageSlot {
	public final id:Int;
	public final page:Page;
	public var width:Float;
	public var height:Float;
	public var scale:Float;
	public var jsEnabled:Bool;
	public var dark:Bool;
	public var visible:Bool;

	public var dirty = true;
	public var hasDocument = false;
	public var frameSeq = 0;
	public var lastSentSeq = 0;
	public var lastAckSeq = 0;
	// (a frame held back by backpressure: drawn as soon as an ack frees a slot, not at the next deadline)
	public var blocked = false;
	public var lastSentAt = 0.0;

	public var currentUrl = "about:blank";
	public var currentTitle = "New Tab";
	public var stage = "idle";
	public var activeScript = "";
	public var loading = false;
	public var progress = 0.0;
	public var loadMs = 0;
	public var resources = 0;
	public var missing = 0;
	public var scriptsRun = 0;
	public var scriptErrors = 0;

	public final cache = new Map<String, Null<Bytes>>();
	// (the last navigation's resources: moved back into cache as the next one asks for them, the rest let go once
	// it has loaded; a renavigation's warm load fetches nothing again, another site's bytes aren't kept)
	public final previous = new Map<String, Null<Bytes>>();
	public final inflight = new Map<String, Bool>();
	public final inflightWaiters = new Map<String, Array<IContinuation<Null<Bytes>>>>();
	public final fontFallbackOf = new Map<String, String>();
	public final queuedFonts = new Map<String, Bool>();
	public var pendingFontRecascade = false;
	public var loadGen = 0;
	public var loadTask:Null<Task<Void>> = null;
	public final pendingImages:Array<Task<Void>> = [];
	public var pendingModules = 0;
	public var syncedCookies:String = "";
	public var lastDownMods:Int = 0;
	public var auxPressedLink:Null<Element> = null;

	#if !helder.soft
	public final targets:Array<Null<SharedTarget>> = [null, null];
	public var ringIdx = 0;
	#end

	public var lastSoftFrame:Null<Bitmap> = null;
	public var lastIframeSig:String = "";
	public final iframeIds = new haxe.ds.ObjectMap<Element, Int>();
	public final cachedIframes:Array<Element> = [];
	public var iframeDocVer = -1;
	public var stateElDocVer = -1;
	public var stateElCount = 0;
	public var nextIframeId = 1;

	public function has(url:String):Bool {
		if (cache.exists(url)) return true;
		if (!previous.exists(url)) return false;
		cache.set(url, previous.get(url));
		previous.remove(url);
		return true;
	}

	// (a navigation begins: what is cached now, the last one's, kept only where it asks for it again)
	public function age() {
		for (k => v in cache) previous.set(k, v);
		cache.clear();
	}

	public function new(id:Int, page:Page, width:Float, height:Float, scale:Float, jsEnabled:Bool, dark:Bool, visible:Bool) {
		this.id = id;
		this.page = page;
		this.width = width;
		this.height = height;
		this.scale = scale;
		this.jsEnabled = jsEnabled;
		this.dark = dark;
		this.visible = visible;
	}
}

// Multi-page, GPU-accelerated content process for site-isolated browser tabs.
// Hosts one headless GPU Device + Renderer shared across all Pages for a site,
// rendering each page into a 2-slot ring of OS-shared GPU textures (IOSurface /
// DXGI / dma-buf) with VSync backpressure, input/resize coalescing, parallel
// resource fetching via browser-process NetworkService, and Software fallback.
class ContentProcess {
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	public static function start(frameDir:String, useNetProxy:Bool = true):Void {
		var runner = new ContentProcess(frameDir, useNetProxy, JsonLineTransport.stdout());
		runner.run();
	}

	final frameDir:String;
	final useNetProxy:Bool;
	final transport:Transport;

	final pages = new Map<Int, PageSlot>();
	final pendingCmds:Array<Dynamic> = [];

	// Pending IPC network requests: rid -> awaiting continuation
	var nextRid = 1;
	final netWaiters = new Map<Int, IContinuation<NetProxyReply>>();

	#if !helder.soft
	var device:Null<Device> = null;
	var renderer:Null<Renderer> = null;
	final pass:PassDesc = {colors: [{load: Clear, clear: new Vec4(1, 1, 1, 1)}]};
	#end
	var soft:Null<SoftCanvas> = null;

	// (frames on a grid of deadlines at the display's rate, HELDER_HZ: 60 by default, 120 on ProMotion; each
	// deadline the last one plus a frame, not the wakeup plus a frame, which drifts late by the timer's slack)
	final interval = 1.0 / rate();
	// (woken this early for a deadline still counts as on it)
	static inline var SLACK = 0.001;
	// (haxe.Timer.stamp may be negative: none yet is minus infinity, not 0)
	var nextFrameAt = Math.NEGATIVE_INFINITY;
	var lastFrameAt = Math.NEGATIVE_INFINITY;
	// (input since the last frame: drawn at once when the last frame is this old, not at the next deadline)
	var inputPending = false;

	var running = true;
	var devtoolsPort = 0;
	var lastPaintAt = 0.0;
	var lastInputAt = 0.0;
	var lastYieldRenderAt = 0.0;
	var gcPending = false;
	var lastGcAlloc = 0.0;
	var trimmed = false;

	// Demand-driven render loop wakeup
	var wakeCont:Null<IContinuation<Any>> = null;
	var wakeTimer:Null<ISchedulerHandle> = null;
	var wakePending = false;

	#if helder.eval
	var jsBooted = false;
	var initialGlobals:Null<Map<String, Bool>> = null;
	var activeJsPage:Null<PageSlot> = null;
	#end

	function new(frameDir:String, useNetProxy:Bool, transport:Transport) {
		this.frameDir = frameDir;
		this.useNetProxy = useNetProxy;
		this.transport = transport;
	}

	static function rate():Float {
		var hz = Std.parseFloat(Sys.getEnv("HELDER_HZ") ?? "");
		return hz >= 24 && hz <= 240 ? hz : 60;
	}

	inline function emit(msg:Dynamic):Void {
		transport.send(msg);
	}

	function wake():Void {
		if (wakeCont != null) {
			var c = wakeCont;
			wakeCont = null;
			if (wakeTimer != null) {
				wakeTimer.close();
				wakeTimer = null;
			}
			Async.resumeLater(c, null, null);
		} else {
			wakePending = true;
		}
	}

	@:coroutine function waitWake(seconds:Float):Void {
		if (wakePending || pendingCmds.length > 0) {
			wakePending = false;
			Async.yield();
			return;
		}
		Async.suspendCancellable(cont -> {
			wakeCont = cont;
			wakeTimer = Loop.current().at(haxe.Timer.stamp() + seconds, cont);
			return _ -> {
				if (wakeTimer != null) {
					wakeTimer.close();
					wakeTimer = null;
				}
				if (wakeCont == cont) wakeCont = null;
			};
		});
		if (wakeTimer != null) {
			wakeTimer.close();
			wakeTimer = null;
		}
		wakeCont = null;
	}

	function run():Void {
		helder.engine.ui.HtmlOpen.use();

		#if !helder.soft
		device = try Device.create(Surface.headless(1024, 768), {antialias: true, thread: false}) catch (_:Dynamic) null;
		if (device != null && device.sharing != null) {
			renderer = new Renderer(device);
			renderer.groups = true;
			renderer.steps = true;
			renderer.tiles = true;
		} else {
			if (device != null) {
				try device.dispose() catch (_:Dynamic) {}
				device = null;
			}
		}
		#end

		if (!hasGpu()) {
			soft = new SoftCanvas();
			soft.groups = true;
			soft.steps = true;
		}

		#if helder.headless
		// ContentProcess runs its own event loop without Headless.hx's virtual frame clock;
		// keep Time.now synced to elapsed wall-clock seconds so Loop timers (rAF, setTimeout, heartbeat) fire.
		var headlessStart = haxe.Timer.stamp();
		helder.core.async.Time.now = 0.0;
		Loop.current().check(() -> {
			helder.core.async.Time.now = haxe.Timer.stamp() - headlessStart;
			return !running;
		});
		#end
		Async.run(_ -> mainLoop());
	}

	inline function hasGpu():Bool {
		#if !helder.soft
		return device != null && renderer != null;
		#else
		return false;
		#end
	}

	@:coroutine function mainLoop():Void {
		#if helder.devtools
		#if helder.eval
		helder.js.dom.DomAgent.install();
		helder.js.eval.Inspector.install();
		#end
		devtoolsPort = try helder.web.devtools.DevtoolsServer.listen(0) catch (_:Dynamic) 0;
		#end

		// Demand-driven, 60Hz VSync-paced render loop
		var renderTask = Async.launch(_ -> {
			while (running) {
				drainCommands();
				var now = haxe.Timer.stamp();
				var onGrid = now >= nextFrameAt - SLACK;
				var due = onGrid || inputPending && now - lastFrameAt >= interval / 8;
				if (due) inputPending = false;
				var active = renderTick(due, now);
				if (due && active) {
					// (on the grid: the next deadline a frame on; input drawn early, or a frame late by more than a
					// frame (a long one, the first after idle): the grid from now)
					nextFrameAt = onGrid ? nextFrameAt + interval : now + interval;
					if (nextFrameAt <= now) nextFrameAt = now + interval;
				}
				if (!running) break;
				if (pendingCmds.length > 0) {
					Async.yield();
				} else if (active) {
					waitWake(Math.max(0, nextFrameAt - haxe.Timer.stamp()));
				} else {
					waitWake(0.05);
				}
			}
		});

		// Heartbeat loop (400 ms) so parent watchdog detects any hang
		var hbTask = Async.launch(_ -> {
			while (running) {
				emit(Protocol.evtHb(aggregateStage(), pageCount()));
				Async.delay(0.4);
			}
		});

		// Stdin command reader: exits cleanly when parent closes stdin
		var reader = new Reader(Process.input());
		var line:Null<String>;
		while (running && (line = try reader.readLine() catch (_:Dynamic) null) != null) {
			var cmd = Protocol.decode(line);
			if (cmd == null) continue;
			var binLen:Int = cmd.binLen ?? 0;
			var binBody:Null<Bytes> = binLen > 0 ? (try reader.readBytes(binLen) catch (_:Dynamic) null) : null;
			var t:String = cmd.t;
			// Handle latency-critical control messages immediately
			if (t == "net_res") {
				handleNetRes(cmd, binBody);
				continue;
			}
			if (t == "cookie_sync") {
				handleCookieSync(cmd);
				continue;
			}
			if (t == "ack") {
				var ps = pages.get(cmd.pid);
				if (ps != null) {
					var seq:Int = cmd.seq ?? 0;
					if (seq > ps.lastAckSeq) ps.lastAckSeq = seq;
					if (ps.blocked) wake();
				}
				continue;
			}
			if (t == "quit") {
				running = false;
				wake();
				break;
			}
			pendingCmds.push(cmd);
			wake();
		}

		running = false;
		wake();

		// Cancel pending network waiters
		for (rid => cont in netWaiters) {
			Async.resumeLater(cont, {ok: false, status: 0, ct: "", url: "", bytes: null, err: "shutdown"}, null);
		}
		netWaiters.clear();

		// Close all pages & release GPU targets
		var ids = [for (id in pages.keys()) id];
		for (id in ids) closePage(id);

		try renderTask.cancel() catch (_:Dynamic) {}
		try hbTask.cancel() catch (_:Dynamic) {}

		#if helder.devtools
		try helder.web.devtools.DevtoolsServer.close() catch (_:Dynamic) {}
		#end
		#if !helder.soft
		if (device != null) {
			try device.dispose() catch (_:Dynamic) {}
			device = null;
			renderer = null;
		}
		#end
		transport.close();
	}

	function pageCount():Int {
		var n = 0;
		for (_ in pages.keys()) n++;
		return n;
	}

	function aggregateStage():String {
		for (ps in pages) {
			if (ps.stage != "idle") return ps.stage;
		}
		return "idle";
	}

	// ---- Input & resize coalescing ----

	function drainCommands():Void {
		if (pendingCmds.length == 0) return;
		var raw = pendingCmds.splice(0, pendingCmds.length);
		var coalesced:Array<Dynamic> = [];

		for (cmd in raw) {
			var t:String = cmd.t;
			if (coalesced.length > 0) {
				var prev = coalesced[coalesced.length - 1];
				if (prev.t == t && prev.pid == cmd.pid) {
					if (t == "pmove") {
						prev.x = cmd.x;
						prev.y = cmd.y;
						continue;
					} else if (t == "resize") {
						prev.w = cmd.w;
						prev.h = cmd.h;
						prev.s = cmd.s;
						continue;
					} else if (t == "wheel"
						&& (prev.m ?? 0) == (cmd.m ?? 0)
						&& (prev.eased == true) == (cmd.eased == true)
						&& (prev.phase ?? 0) == (cmd.phase ?? 0)
						&& (prev.momentum ?? 0) == (cmd.momentum ?? 0)) {
						prev.x = cmd.x;
						prev.y = cmd.y;
						prev.dx = (prev.dx ?? 0.0) + (cmd.dx ?? 0.0);
						prev.dy = (prev.dy ?? 0.0) + (cmd.dy ?? 0.0);
						continue;
					}
				}
			}
			coalesced.push(cmd);
		}

		for (cmd in coalesced) {
			executeCommand(cmd);
		}
	}

	function executeCommand(cmd:Dynamic):Void {
		var t:String = cmd.t;
		switch t {
			case "create":
				createPage(cmd);
			case "close":
				closePage(cmd.pid ?? 0);
			case "vis":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var on = cmd.on == true;
					if (ps.visible != on) {
						ps.visible = on;
						if (on) {
							ps.dirty = true;
							trimmed = false;
						} else {
							maybeTrimGpu();
						}
					}
				}
			case "nav":
				var ps = pages.get(cmd.pid ?? 0);
				var u:String = cmd.url ?? "";
				if (ps != null && u != "") startLoad(ps, u, false);
			case "reload":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					ps.cache.clear();
					ps.previous.clear();
					if (ps.currentUrl != "") startLoad(ps, ps.currentUrl, true);
				}
			case "stop":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					cancelLoad(ps);
					setStage(ps, "idle", 0);
				}
			case "js":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					ps.jsEnabled = cmd.on == true;
					emitState(ps);
				}
			case "dark":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					ps.dark = cmd.on == true;
					ps.page.dark = ps.dark;
					ps.dirty = true;
				}
			case "resize":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var w:Float = cmd.w ?? ps.width;
					var h:Float = cmd.h ?? ps.height;
					var s:Float = cmd.s ?? ps.scale;
					if (w >= 64 && h >= 64) {
						ps.width = w;
						ps.height = h;
						ps.scale = s > 0 ? s : 1.0;
						ps.page.resize(ps.width, ps.height);
						ps.page.scale = ps.scale;
						ps.dirty = true;
					}
				}
			case "pmove":
				inputPending = true;
				lastInputAt = haxe.Timer.stamp();
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) ps.page.pointerMove(cmd.x ?? 0.0, cmd.y ?? 0.0);
			case "pdown":
				inputPending = true;
				lastInputAt = haxe.Timer.stamp();
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var px:Float = cmd.x ?? 0.0;
					var py:Float = cmd.y ?? 0.0;
					var btn:Int = cmd.b ?? 1;
					var mods:Int = cmd.m ?? 0;
					ps.lastDownMods = mods;
					ps.auxPressedLink = btn == 2 ? findLinkAt(ps, px, py) : null;
					ps.page.pointerDown(px, py, btn, 0, Mouse, 1.0, -1.0, mods);
				}
			case "pup":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var px:Float = cmd.x ?? 0.0;
					var py:Float = cmd.y ?? 0.0;
					var btn:Int = cmd.b ?? 1;
					ps.page.pointerUp(px, py, btn);
					if (btn == 2 && ps.auxPressedLink != null) {
						var upLink = findLinkAt(ps, px, py);
						if (upLink == ps.auxPressedLink) {
							var href = upLink.getAttribute("href");
							if (href != null && href != "") {
								var baseUrl:String = @:privateAccess ps.page.view.options.url ?? ps.currentUrl;
								var resolved = CssUrl.resolve(baseUrl, href);
								emit(Protocol.evtLink(ps.id, resolved, true));
							}
						}
					}
					ps.auxPressedLink = null;
					ps.lastDownMods = 0;
				}
			case "wheel":
				inputPending = true;
				lastInputAt = haxe.Timer.stamp();
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					ps.page.wheel(
						cmd.x ?? 0.0,
						cmd.y ?? 0.0,
						cmd.dx ?? 0.0,
						cmd.dy ?? 0.0,
						cmd.eased == true,
						cmd.m ?? -1,
						cmd.phase ?? 0,
						cmd.momentum ?? 0
					);
					if (ps.page.needsFrame || Clock.active) wake();
				}
			case "kdown":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var mods:Int = cmd.m ?? 0;
					var k = @:privateAccess helder.app.ui.PageAgent.keyOf(cmd.key, cmd.code, null);
					if (k != 0) ps.page.keyDown(k, mods);
					if ((mods & 14) == 0 && !isEditableFocused(ps)) {
						var keyStr:String = cmd.key ?? "";
						var codeStr:String = cmd.code ?? "";
						var shift = (mods & 1) != 0;
						var scrolled = false;
						if (keyStr == "PageDown" || codeStr == "PageDown" || ((keyStr == " " || keyStr == "Space" || codeStr == "Space") && !shift)) {
							ps.page.scrollTo(ps.page.scrollX, ps.page.scrollY + Math.round(ps.height * 0.85));
							scrolled = true;
						} else if (keyStr == "PageUp" || codeStr == "PageUp" || ((keyStr == " " || keyStr == "Space" || codeStr == "Space") && shift)) {
							ps.page.scrollTo(ps.page.scrollX, ps.page.scrollY - Math.round(ps.height * 0.85));
							scrolled = true;
						} else if (keyStr == "ArrowDown" || codeStr == "ArrowDown") {
							ps.page.scrollTo(ps.page.scrollX, ps.page.scrollY + 60);
							scrolled = true;
						} else if (keyStr == "ArrowUp" || codeStr == "ArrowUp") {
							ps.page.scrollTo(ps.page.scrollX, ps.page.scrollY - 60);
							scrolled = true;
						} else if (keyStr == "Home" || codeStr == "Home") {
							ps.page.scrollTo(ps.page.scrollX, 0);
							scrolled = true;
						} else if (keyStr == "End" || codeStr == "End") {
							ps.page.scrollTo(ps.page.scrollX, @:privateAccess ps.page.docHeight);
							scrolled = true;
						}
						if (scrolled) {
							ps.dirty = true;
							wake();
						}
					}
				}
			case "kup":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					var k = @:privateAccess helder.app.ui.PageAgent.keyOf(cmd.key, cmd.code, null);
					if (k != 0) ps.page.keyUp(k, cmd.m ?? 0);
				}
			case "text":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				var txt:String = cmd.text ?? "";
				if (ps != null && txt != "") ps.page.textInput(txt);
			case "cookie_sync":
				handleCookieSync(cmd);
			case "quit":
				running = false;
			case _:
		}
	}

	// ---- Page lifecycle ----

	function createPage(cmd:Dynamic):Void {
		var pid:Int = cmd.pid ?? 0;
		if (pages.exists(pid)) closePage(pid);

		var w:Float = Math.max(64, cmd.w ?? 1024.0);
		var h:Float = Math.max(64, cmd.h ?? 768.0);
		var s:Float = (cmd.s ?? 1.0) > 0 ? cmd.s : 1.0;
		var js:Bool = cmd.js != false;
		var dark:Bool = cmd.dark == true;
		var visible:Bool = cmd.visible != false;

		var page = new Page(w, h);
		page.scale = s;
		page.dark = dark;
		// Native platform scroll physics & overlay scrollbars (matching UiWindow)
		page.elastic = Platform.os() == 1 && Platform.apple() < 1;
		#if (!helder.os || helder.os == "macos")
		if (Platform.os() == 1 && Platform.apple() < 1) page.scrollbarArt = new helder.platform.apple.MacScrollbarArt();
		#end
		page.kinetic = Platform.os() == 0 && Platform.target() < 9;
		page.prefs = platformPrefs();

		var ps = new PageSlot(pid, page, w, h, s, js, dark, visible);
		page.onLink = (url, a) -> {
			var newTab = a != null && ((ps.lastDownMods & 10) != 0 || a.getAttribute("target") == "_blank");
			emit(Protocol.evtLink(ps.id, url, newTab));
		};
		pages.set(pid, ps);

		#if helder.devtools
		var targetId = helder.app.ui.PageAgent.addPage(
			page,
			url -> startLoad(ps, url, false),
			() -> {
				ps.cache.clear();
				ps.previous.clear();
				startLoad(ps, ps.currentUrl, true);
			},
			() -> capturePage(ps),
			() -> closePage(ps.id)
		);
		if (devtoolsPort > 0) {
			emit(Protocol.evtDevtools(ps.id, devtoolsPort, targetId));
		}
		#end
	}

	function closePage(pid:Int):Void {
		var ps = pages.get(pid);
		if (ps == null) return;
		pages.remove(pid);
		cancelLoad(ps);
		#if helder.eval
		if (activeJsPage == ps) {
			resetJsPageState();
			activeJsPage = null;
		}
		#end
		#if helder.devtools
		try helder.app.ui.PageAgent.removePage(ps.page) catch (_:Dynamic) {}
		#end
		#if !helder.soft
		if (device != null) {
			for (i in 0...ps.targets.length) {
				var slot = ps.targets[i];
				if (slot != null) {
					try device.destroyTexture(slot.texture) catch (_:Dynamic) {}
					ps.targets[i] = null;
				}
			}
		}
		#end
		ps.iframeIds.clear();
		ps.cachedIframes.resize(0);
		ps.iframeDocVer = -1;
		ps.stateElDocVer = -1;
		ps.auxPressedLink = null;
		ps.lastSoftFrame = null;
		ps.page.dispose();
		maybeTrimGpu();
	}

	// ---- Rendering (GPU shared texture ring + SoftCanvas fallback) ----

	function renderTick(due:Bool, now:Float):Bool {
		if (due) Clock.tick(now);

		var anyVisible = false;
		var anyActive = false;

		for (ps in pages) {
			if (!ps.visible) continue;
			anyVisible = true;
			var wantRender = due || ps.lastSentSeq == 0 || ps.blocked;
			if (wantRender && renderPage(ps, false, now)) {
				lastPaintAt = lastFrameAt = now;
				trimmed = false;
				anyActive = true;
			} else if (ps.dirty || ps.page.needsFrame || ps.page.mutated() || Clock.active || ScreenContext.main.nextTimer() <= now) {
				anyActive = true;
			}
		}

		if (!anyVisible || (!trimmed && lastPaintAt > 0 && now - lastPaintAt > 2.0)) {
			maybeTrimGpu();
		}
		// Defer full GC until the tab is briefly idle (no active frames, input, or paint for >= 0.4s)
		// so active scrolling/hovering never stalls while post-load & post-nav garbage is reclaimed promptly.
		if (!gcPending && hxmc.GcStats.bytesAllocated() - lastGcAlloc > 32 * 1024 * 1024) {
			gcPending = true;
		}
		if (gcPending && !anyActive && now - lastInputAt > 0.4 && (lastPaintAt <= 0 || now - lastPaintAt > 0.4)) {
			gcPending = false;
			hxmc.NativeGc.collect(true);
			lastGcAlloc = hxmc.GcStats.bytesAllocated();
		}
		return anyActive;
	}

	function maybeTrimGpu():Void {
		#if !helder.soft
		if (renderer != null && !trimmed) {
			var anyVis = false;
			for (ps in pages) {
				if (ps.visible) {
					anyVis = true;
					break;
				}
			}
			if (!anyVis || (lastPaintAt > 0 && haxe.Timer.stamp() - lastPaintAt > 2.0)) {
				renderer.trim();
				trimmed = true;
			}
		}
		#end
	}

	function renderPage(ps:PageSlot, force:Bool, ?now:Float):Bool {
		if (!force && !ps.visible) return false;
		// Don't emit blank placeholder frames while initial navigation is still fetching HTML/CSS
		if (!force && !ps.hasDocument && (ps.stage == "fetch" || ps.stage == "prefetch")) return false;

		var t = now != null ? now : haxe.Timer.stamp();

		// During active initial script execution (after FCP has already painted), avoid burning CPU/GPU
		// on redundant intermediate full-page relayouts; allow a 1.5s safety heartbeat for very slow loads.
		if (!force && ps.stage == "scripts" && ps.lastSentSeq > 0 && (t - ps.lastSentAt) < 1.5) return false;

		// VSync backpressure: allow at most 2 in-flight frames (matching our 2-slot texture ring),
		// with a 50 ms safety timeout so a dropped ack never deadlocks rendering.
		if (!force && (ps.lastSentSeq - ps.lastAckSeq) >= 2 && (t - ps.lastSentAt) < 0.05) {
			ps.blocked = true;
			return false;
		}
		ps.blocked = false;

		ps.page.resize(ps.width, ps.height);
		ps.page.scale = ps.scale;
		ps.page.update();

		if (!force && !ps.dirty && !ps.page.needsFrame) return false;
		ps.dirty = false;

		var pw = Std.int(Math.max(1, Math.round(ps.width * ps.scale)));
		var ph = Std.int(Math.max(1, Math.round(ps.height * ps.scale)));
		var bg = ps.dark ? Color.rgb(0x14161A) : Color.rgb(0xFFFFFF);

		#if !helder.soft
		if (device != null && renderer != null) {
			var idx = ps.ringIdx;
			var slot = ps.targets[idx];
			if (slot == null || slot.w != pw || slot.h != ph) {
				var oldSlot = slot;
				var made = device.createShared(pw, ph);
				if (made != null) {
					slot = {texture: made.texture, handle: made.handle, w: pw, h: ph};
					ps.targets[idx] = slot;
				} else {
					slot = null;
					ps.targets[idx] = null;
				}
				// Destroy old target AFTER creating the new one so macOS does not recycle
				// the same IOSurface global ID while the parent may still be compositing it.
				if (oldSlot != null) {
					try device.destroyTexture(oldSlot.texture) catch (_:Dynamic) {}
				}
			}
			if (slot != null) {
				ps.ringIdx = (idx + 1) & 1;
				var a = bg.a / 255.0;
				device.frameInto(slot.texture);
				var enc = device.beginFrame();
				if (enc != null) {
					ClearValue.set(pass.colors[0], bg.r / 255.0 * a, bg.g / 255.0 * a, bg.b / 255.0 * a, a);
					renderer.scale = ps.scale;
					renderer.tiles = true;
					renderer.keep = false;
					renderer.background = bg;
					renderer.begin(pw, ph);
					ps.page.paint(renderer);
					renderer.prepare(enc);
					enc.beginPass(pass);
					renderer.end(enc);
					enc.endPass();
					if (renderer.again) ps.dirty = true;
					device.endFrame();
				}
				device.frameInto(null);

				var seq = ++ps.frameSeq;
				ps.lastSentSeq = seq;
				ps.lastSentAt = t;
				emit(Protocol.evtFrame(ps.id, seq, pw, ph, ps.scale, slot.handle, (bg : Int), Std.string(ps.page.cursor), null, Math.round(ps.page.scrollY), Math.round(@:privateAccess ps.page.docHeight)));
				syncIframes(ps);
				return true;
			}
		}
		#end

		// Software fallback (only if GPU device or texture sharing is unavailable)
		if (soft == null) {
			soft = new SoftCanvas();
			soft.groups = true;
			soft.steps = true;
		}
		soft.scale = ps.scale;
		soft.begin(pw, ph, bg);
		ps.page.paint(soft);
		if (soft.again) ps.dirty = true;
		var bmp = soft.frame;
		ps.lastSoftFrame = bmp;
		if (frameDir != "" && bmp.width > 0 && bmp.height > 0) {
			var seq = ++ps.frameSeq;
			var tmp = '$frameDir/frame-${ps.id}-$seq.tmp';
			var path = '$frameDir/frame-${ps.id}-$seq.rgba';
			try {
				sys.io.File.saveBytes(tmp, bmp.pixels);
				sys.FileSystem.rename(tmp, path);
				ps.lastSentSeq = seq;
				ps.lastSentAt = t;
				emit(Protocol.evtFrame(ps.id, seq, bmp.width, bmp.height, ps.scale, null, (bg : Int), Std.string(ps.page.cursor), path));
				return true;
			} catch (_:Dynamic) {
				try sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
			}
		}
		return false;
	}

	// On-demand bitmap capture for DevTools Page.captureScreenshot
	function capturePage(ps:PageSlot):Null<Bitmap> {
		if (soft == null) {
			soft = new SoftCanvas();
			soft.groups = true;
			soft.steps = true;
		}
		ps.page.resize(ps.width, ps.height);
		ps.page.scale = ps.scale;
		ps.page.update();
		var pw = Std.int(Math.max(1, Math.round(ps.width * ps.scale)));
		var ph = Std.int(Math.max(1, Math.round(ps.height * ps.scale)));
		var bg = ps.dark ? Color.rgb(0x14161A) : Color.rgb(0xFFFFFF);
		soft.scale = ps.scale;
		soft.begin(pw, ph, bg);
		ps.page.paint(soft);
		return soft.frame;
	}

	// ---- Navigation & Fast Initial Load (FCP) ----

	function emitState(ps:PageSlot):Void {
		var doc = ps.page.document;
		var ver = @:privateAccess doc.version;
		if (ver != ps.stateElDocVer) {
			ps.stateElDocVer = ver;
			ps.stateElCount = try doc.getElementsByTagName("*").length catch (_:Dynamic) 0;
		}
		var els = ps.stateElCount;
		var heapMb = Math.round(hxmc.GcStats.liveBytes() / 1e5) / 10.0;
		emit(Protocol.evtState(
			ps.id,
			ps.currentUrl,
			ps.currentTitle,
			ps.stage,
			ps.progress,
			ps.loading,
			ps.jsEnabled,
			ps.resources,
			ps.missing,
			ps.scriptsRun,
			ps.scriptErrors,
			els,
			heapMb,
			ps.activeScript,
			ps.loadMs
		));
	}

	function setStage(ps:PageSlot, s:String, p:Float):Void {
		ps.stage = s;
		ps.progress = p;
		ps.loading = s != "idle";
		emitState(ps);
	}

	function cancelLoad(ps:PageSlot):Void {
		ps.loadGen++;
		ps.inflight.clear();
		ps.fontFallbackOf.clear();
		ps.queuedFonts.clear();
		ps.pendingFontRecascade = false;
		if (ps.loadTask != null) {
			var t = ps.loadTask;
			ps.loadTask = null;
			try t.cancel() catch (_:Dynamic) {}
		}
		while (ps.pendingImages.length > 0) {
			var t = ps.pendingImages.pop();
			try t.cancel() catch (_:Dynamic) {}
		}
		ps.pendingModules = 0;
		for (_ => waiters in ps.inflightWaiters) {
			for (w in waiters) Async.resumeLater(w, null, null);
		}
		ps.inflightWaiters.clear();
	}

	function pruneCache(ps:PageSlot):Void {
		var keepJs = ps.pendingModules > 0;
		var drop:Array<String> = [];
		for (k in ps.cache.keys()) {
			var low = k.toLowerCase();
			if (low.indexOf(".woff") < 0 && low.indexOf(".ttf") < 0 && low.indexOf(".otf") < 0 && low.indexOf(".css") < 0 && (!keepJs || low.indexOf(".js") < 0)) {
				drop.push(k);
			}
		}
		for (k in drop) ps.cache.remove(k);
	}

	function startLoad(ps:PageSlot, url:String, nocache:Bool):Void {
		cancelLoad(ps);
		#if helder.eval
		if (activeJsPage == ps) resetJsPageState();
		#end
		var gen = ++ps.loadGen;
		ps.age();
		ps.iframeIds.clear();
		ps.cachedIframes.resize(0);
		ps.iframeDocVer = -1;
		ps.stateElDocVer = -1;
		ps.auxPressedLink = null;
		ps.lastSoftFrame = null;
		ps.currentUrl = url;
		ps.syncedCookies = "";
		ps.loadMs = 0;
		ps.resources = 0;
		ps.missing = 0;
		ps.scriptsRun = 0;
		ps.scriptErrors = 0;
		ps.activeScript = "";
		setStage(ps, "fetch", 0.12);
		ps.loadTask = Async.launch(_ -> {
			try {
				loadAsync(ps, url, gen, nocache);
			} catch (e:CancellationException) {
				// Expected on stop or new navigation
			} catch (e:Dynamic) {
				emit(Protocol.evtErr(ps.id, 'load($url): ${formatError(e)}'));
			}
			if (gen == ps.loadGen) {
				ps.loadTask = null;
				setStage(ps, "idle", 1.0);
				var live = hxmc.GcStats.liveBytes();
				if (live > 160 * 1024 * 1024) {
					// Compact large dead parse/script heaps immediately after load so initial scroll avoids major GC stalls.
					hxmc.NativeGc.collect(true);
					lastGcAlloc = hxmc.GcStats.bytesAllocated();
					gcPending = false;
				} else if (ps.scriptsRun > 0 || live > 48 * 1024 * 1024) {
					gcPending = true;
				}
			}
		});
	}

	@:coroutine function loadAsync(ps:PageSlot, url:String, gen:Int, nocache:Bool):Void {
		var pageUrl = url.split("#")[0];
		var fragment = url.indexOf("#") >= 0 ? url.substr(url.indexOf("#") + 1) : null;
		var t0 = haxe.Timer.stamp();

		var html:String;
		if (pageUrl == "about:blank") {
			html = '<!doctype html><title>New Tab</title><body style="margin:0;background:${ps.dark ? "#14161a" : "#ffffff"}"></body>';
		} else {
			var htmlTask = Async.launch(_ -> textAsync(ps, pageUrl, "Document", nocache));
			#if helder.eval
			if (ps.jsEnabled && !jsBooted) ensureJsBooted();
			#end
			html = htmlTask.await() ?? errorHtml(pageUrl);
		}
		if (gen != ps.loadGen) return;

		var base = pageUrl;
		var b = ~/<base\s[^>]*href=["']?([^"' >]+)/i;
		if (b.match(html)) base = CssUrl.resolve(pageUrl, b.matched(1));

		// Phase 1 (FCP critical path): fetch stylesheets in parallel while immediately
		// starting script + modulepreload downloads so they overlap with CSS, parse, and FCP.
		var scriptUrls:Array<String> = [];
		var fontUrls:Array<String> = [];
		var scriptPrefetchTask:Null<Task<Void>> = null;
		ps.fontFallbackOf.clear();
		ps.queuedFonts.clear();
		ps.pendingFontRecascade = false;
		if (pageUrl != "about:blank") {
			setStage(ps, "prefetch", 0.35);
			scriptPrefetchTask = prefetchCriticalAsync(ps, html, base, gen, nocache, scriptUrls, fontUrls);
			if (gen != ps.loadGen) return;
			for (u in fontUrls) {
				if (!ps.has(u)) ps.queuedFonts.set(u, true);
			}
		}

		// Phase 2: Parse & mount DOM, then trigger IMMEDIATE first paint before scripts/images!
		setStage(ps, "parse", 0.65);
		var o:Dynamic = @:privateAccess ps.page.view.options;
		o.url = base;
		o.load = (u:String) -> textCachedOrAsync(ps, u, "Stylesheet", gen);
		o.image = (u:String) -> {
			var bytes = ps.has(u) ? ps.cache.get(u) : null;
			bytes == null ? null : try helder.web.image.Image.decode(bytes).toBitmap() catch (_:Dynamic) null;
		};
		o.imageLater = (u:String, done:Null<Bitmap>->Void) -> {
			if (u.startsWith("data:")) return null;
			if (ps.has(u)) {
				var bytes = ps.cache.get(u);
				return bytes == null ? null : helder.engine.ui.box.ImageDecodes.start(bytes, bmp -> {
					ps.dirty = true;
					wake();
					done(bmp);
				});
			}
			var holder = new Bitmap(1, 1, Bytes.alloc(0));
			var imgGen = gen;
			var t:Task<Void> = null;
			t = Async.launch(_ -> {
				var bytes = try getAsync(ps, u, "Image", false) catch (_:Dynamic) null;
				if (t != null) ps.pendingImages.remove(t);
				if (imgGen != ps.loadGen) return;
				if (bytes == null) {
					done(null);
					return;
				}
				var started = helder.engine.ui.box.ImageDecodes.start(bytes, bmp -> {
					if (imgGen == ps.loadGen) {
						if (ps.stage == "idle") ps.cache.remove(u);
						done(bmp);
						if (bmp != null) {
							@:privateAccess {
								ps.page.laidWidth = Math.NaN;
								ps.page.stale = true;
							}
						}
						dispatchImageEvent(ps, u, bmp != null ? "load" : "error");
						ps.dirty = true;
						wake();
					}
				});
				if (started == null) {
					if (imgGen == ps.loadGen && ps.stage == "idle") ps.cache.remove(u);
					done(null);
				}
			});
			ps.pendingImages.push(t);
			return holder;
		};
		o.font = (u:String) -> {
			if (isSkippedFontUrl(u)) return null;
			if (ps.has(u)) return ps.cache.get(u);
			var preferred = ps.fontFallbackOf.get(u);
			if (preferred != null && !(ps.has(preferred) && ps.cache.get(preferred) == null)) {
				return null;
			}
			if (ps.queuedFonts.exists(u)) return null;
			return getCachedOrAsync(ps, u, "Font", gen);
		};

		var doc = ps.page.document;
		var parsed:Null<helder.engine.dom.Document> = helder.engine.dom.Dom.parse(html);
		html = "";
		if (gen != ps.loadGen) return;
		@:privateAccess doc.mode = parsed.mode;
		@:privateAccess doc.url = url;
		seedCookies(ps);
		// (the last document's layout, styles, images and scroll offsets let go before the new one is in: its
		// replacement not followed as a change of the old)
		@:privateAccess ps.page.view.navigated();
		doc.documentElement.replaceWith(doc.adoptNode(parsed.documentElement));
		@:privateAccess {
			ps.page.laidWidth = Math.NaN;
			ps.page.laidHeight = Math.NaN;
			ps.page.stale = true;
			ps.page.pending = null;
		}
		var title = parsed.title;
		parsed = null;
		ps.currentTitle = title != null && title != "" ? title : (pageUrl == "about:blank" ? "New Tab" : pageUrl);
		ps.page.scrollTo(0, 0);
		ps.hasDocument = true;
		ps.dirty = true;

		#if helder.devtools
		helder.app.ui.PageAgent.pageNavigated(ps.page, url, ps.currentTitle);
		#end

		// Immediate First Contentful Paint as soon as HTML + CSS are mounted!
		if (ps.visible) renderPage(ps, true);
		if (ps.jsEnabled && pageUrl != "about:blank") setStage(ps, "scripts", 0.8);
		emitState(ps);
		Async.yield();
		if (gen != ps.loadGen) return;

		// Phase 3: Finish script prefetch first, then kick off fonts in the background (non-blocking)
		if (scriptPrefetchTask != null) {
			try scriptPrefetchTask.await() catch (e:CancellationException) {
				ps.pendingImages.remove(scriptPrefetchTask);
				throw e;
			} catch (_:Dynamic) {}
			ps.pendingImages.remove(scriptPrefetchTask);
			if (gen != ps.loadGen) return;
		}
		if (pageUrl != "about:blank" && fontUrls.length > 0) {
			var fontGen = gen;
			var ft:Task<Void> = null;
			ft = Async.launch(_ -> {
				try {
					prefetchBatchAsync(ps, fontUrls, "Font", fontGen, nocache);
					if (fontGen == ps.loadGen) {
						ps.queuedFonts.clear();
						if (ps.stage == "scripts") {
							ps.pendingFontRecascade = true;
						} else {
							@:privateAccess {
								ps.page.view.reloadFonts();
								ps.page.laidWidth = Math.NaN;
								ps.page.laidHeight = Math.NaN;
								ps.page.stale = true;
							}
							ps.dirty = true;
							wake();
						}
					}
				} catch (_:Dynamic) {
					if (fontGen == ps.loadGen) ps.queuedFonts.clear();
				}
				if (ft != null) ps.pendingImages.remove(ft);
			});
			ps.pendingImages.push(ft);
		}

		#if helder.eval
		if (ps.jsEnabled && pageUrl != "about:blank") {
			scriptsAsync(ps, base, gen);
			if (gen != ps.loadGen) return;
		} else {
			ps.scriptsRun = 0;
			ps.scriptErrors = 0;
			#if helder.devtools
			helder.app.ui.PageAgent.pageContentLoaded(ps.page);
			helder.app.ui.PageAgent.pageLoaded(ps.page, ps.currentTitle);
			#end
		}
		#else
		ps.scriptsRun = 0;
		ps.scriptErrors = 0;
		#if helder.devtools
		helder.app.ui.PageAgent.pageContentLoaded(ps.page);
		helder.app.ui.PageAgent.pageLoaded(ps.page, ps.currentTitle);
		#end
		#end

		if (fragment != null) {
			var target = ps.page.document.getElementById(fragment);
			if (target != null) {
				target.scrollIntoView();
				ps.dirty = true;
			}
		}
		var newTitle = ps.page.document.title;
		if (newTitle != null && newTitle != "") ps.currentTitle = newTitle;
		ps.loadMs = Math.round((haxe.Timer.stamp() - t0) * 1000);
		ps.resources = [for (k => v in ps.cache) if (v != null) k].length;
		ps.missing = [for (k => v in ps.cache) if (v == null) k].length;
		ps.previous.clear();
		// NetworkService already caches resources in the browser process; drop raw
		// HTML/image/JS bytes from the content process after load to cut RAM usage
		// (keep .js only while background dynamic import() / module prefetch tasks are active).
		pruneCache(ps);
		ps.stage = "idle";
		if (ps.pendingFontRecascade) {
			ps.pendingFontRecascade = false;
			@:privateAccess {
				ps.page.view.reloadFonts();
				ps.page.laidWidth = Math.NaN;
				ps.page.laidHeight = Math.NaN;
				ps.page.stale = true;
			}
			ps.dirty = true;
		}
		if (ps.visible && (ps.dirty || ps.page.needsFrame || ps.page.mutated())) {
			renderPage(ps, false);
		}
		wake();
		emitState(ps);
	}

	// Parallel stylesheet + @import wave fetcher; starts script/modulepreload downloads immediately
	// in parallel with CSS waves so they overlap with stylesheets, DOM parsing, and FCP.
	@:coroutine function prefetchCriticalAsync(ps:PageSlot, html:String, base:String, gen:Int, nocache:Bool, scriptUrls:Array<String>, fontUrls:Array<String>):Null<Task<Void>> {
		var seenSheets = new Map<String, Bool>();
		var seenScripts = new Map<String, Bool>();
		var seenModules = new Map<String, Bool>();
		var moduleSeedUrls:Array<String> = [];
		var seenFonts = new Map<String, Bool>();
		var wave:Array<String> = [];

		// Linear scan over HTML for <link ...>, <script ... src=...>, and inline <style> blocks
		// (avoids expensive EReg.map backtracking and full-string StringBuf copies).
		var hlen = html.length;
		var pos = 0;
		while (pos < hlen) {
			var lt = html.indexOf("<", pos);
			if (lt < 0 || lt + 5 >= hlen) break;
			var c1 = html.fastCodeAt(lt + 1);
			if (c1 >= 65 && c1 <= 90) c1 += 32;
			if (c1 == "l".code && startsWithAsciiCI(html, lt + 1, "link") && isTagBoundary(html, lt + 5)) {
				var gt = html.indexOf(">", lt + 5);
				if (gt < 0) break;
				var hrefVal = extractAttrCI(html, lt + 5, gt, "href");
				if (hrefVal != null && hrefVal.length > 0) {
					var u = CssUrl.resolve(base, StringTools.htmlUnescape(hrefVal));
					if (!u.startsWith("data:")) {
						var relVal = extractAttrCI(html, lt + 5, gt, "rel");
						if (relVal != null) {
							if (indexOfAsciiCI(relVal, "stylesheet", 0) >= 0) {
								if (!seenSheets.exists(u)) {
									seenSheets.set(u, true);
									wave.push(u);
								}
							} else if (ps.jsEnabled && indexOfAsciiCI(relVal, "modulepreload", 0) >= 0) {
								if (!seenScripts.exists(u)) {
									seenScripts.set(u, true);
									scriptUrls.push(u);
								}
								if (!seenModules.exists(u)) {
									seenModules.set(u, true);
									moduleSeedUrls.push(u);
								}
							}
						}
					}
				}
				pos = gt + 1;
			} else if (ps.jsEnabled && c1 == "s".code && startsWithAsciiCI(html, lt + 1, "script") && isTagBoundary(html, lt + 7)) {
				var gt = html.indexOf(">", lt + 7);
				if (gt < 0) break;
				var srcVal = extractAttrCI(html, lt + 7, gt, "src");
				if (srcVal != null && srcVal.length > 0) {
					var u = CssUrl.resolve(base, StringTools.htmlUnescape(srcVal));
					if (!u.startsWith("data:")) {
						if (!seenScripts.exists(u)) {
							seenScripts.set(u, true);
							scriptUrls.push(u);
						}
						var typeVal = extractAttrCI(html, lt + 7, gt, "type");
						if (typeVal != null && typeVal.trim().toLowerCase() == "module" && !seenModules.exists(u)) {
							seenModules.set(u, true);
							moduleSeedUrls.push(u);
						}
					}
				}
				pos = gt + 1;
			} else if (c1 == "s".code && startsWithAsciiCI(html, lt + 1, "style") && isTagBoundary(html, lt + 6)) {
				var gt = html.indexOf(">", lt + 6);
				if (gt < 0) break;
				var close = indexOfAsciiCI(html, "</style>", gt + 1);
				if (close < 0) break;
				if (close > gt + 1) {
					var inlineCss = html.substr(gt + 1, close - (gt + 1));
					extractFontFaceUrls(inlineCss, base, seenFonts, fontUrls, ps.fontFallbackOf);
				}
				pos = close + 8;
			} else {
				pos = lt + 1;
			}
		}

		var scriptPrefetchTask:Null<Task<Void>> = null;
		if (ps.jsEnabled && scriptUrls.length > 0) {
			var seedUrls = scriptUrls.copy();
			scriptPrefetchTask = Async.launch(_ -> {
				try {
					prefetchBatchAsync(ps, seedUrls, "Script", gen, nocache);
					// Kick off background transitive ES module prefetching right after wave 0
					// (only for actual ES module / modulepreload URLs, never classic scripts).
					#if helder.eval
					if (gen == ps.loadGen && moduleSeedUrls.length > 0) {
						ps.pendingModules++;
						var bgTask:Task<Void> = null;
						bgTask = Async.launch(_ -> {
							try prefetchModuleUrlsAsync(ps, moduleSeedUrls, gen) catch (_:Dynamic) {}
							if (bgTask != null) ps.pendingImages.remove(bgTask);
							if (gen == ps.loadGen) {
								if (ps.pendingModules > 0) ps.pendingModules--;
								if (ps.pendingModules == 0 && ps.stage == "idle") pruneCache(ps);
							}
						});
						ps.pendingImages.push(bgTask);
					}
					#end
				} catch (_:Dynamic) {}
			});
			ps.pendingImages.push(scriptPrefetchTask);
		}

		// Fetch stylesheet waves in parallel (up to 4 nested @import levels, max 64 sheets)
		// and pre-parse each sheet as soon as it arrives while slower sheets are still in flight.
		var totalSheets = 0;
		for (_ in 0...4) {
			if (wave.length == 0 || totalSheets >= 64 || gen != ps.loadGen) break;
			var batch = wave.length > 64 ? wave.splice(0, 64) : wave.splice(0, wave.length);
			totalSheets += batch.length;
			var results = Async.all([for (u in batch) Async.launch(_ -> {
				var css = textAsync(ps, u, "Stylesheet", nocache);
				if (css != null && gen == ps.loadGen) {
					helder.engine.css.CssSheet.prewarmUrl(u, css);
				}
				return css;
			})]);
			if (gen != ps.loadGen) return scriptPrefetchTask;

			for (i in 0...batch.length) {
				var u = batch[i];
				var css = results[i];
				if (css == null) continue;
				scanCssImports(css, u, seenSheets, wave);
				extractFontFaceUrls(css, u, seenFonts, fontUrls, ps.fontFallbackOf);
			}
			if (wave.length > 0) yieldToUi();
		}
		return scriptPrefetchTask;
	}

	static inline function isAsciiSpace(c:Int):Bool {
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 12;
	}

	static inline function isIdentChar(c:Int):Bool {
		return (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95 || c == 36;
	}

	static inline function isTagBoundary(s:String, idx:Int):Bool {
		if (idx >= s.length) return true;
		var c = s.fastCodeAt(idx);
		return isAsciiSpace(c) || c == ">".code || c == "/".code;
	}

	static function startsWithAsciiCI(s:String, pos:Int, lowerNeedle:String):Bool {
		var m = lowerNeedle.length;
		if (pos + m > s.length) return false;
		for (i in 0...m) {
			var c = s.fastCodeAt(pos + i);
			if (c >= 65 && c <= 90) c += 32;
			if (c != lowerNeedle.fastCodeAt(i)) return false;
		}
		return true;
	}

	static function indexOfAsciiCI(s:String, lowerNeedle:String, start:Int):Int {
		var n = s.length, m = lowerNeedle.length;
		if (m == 0) return start;
		if (start + m > n) return -1;
		var firstLower = lowerNeedle.fastCodeAt(0);
		var firstUpper = (firstLower >= 97 && firstLower <= 122) ? firstLower - 32 : firstLower;
		var limit = n - m;
		var i = start;
		while (i <= limit) {
			var c = s.fastCodeAt(i);
			if (c == firstLower || c == firstUpper) {
				var ok = true;
				for (j in 1...m) {
					var d = s.fastCodeAt(i + j);
					if (d >= 65 && d <= 90) d += 32;
					if (d != lowerNeedle.fastCodeAt(j)) { ok = false; break; }
				}
				if (ok) return i;
			}
			i++;
		}
		return -1;
	}

	static function extractAttrCI(html:String, start:Int, end:Int, lowerName:String):Null<String> {
		var m = lowerName.length;
		var i = start;
		while (i + m < end) {
			while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
			if (i >= end) break;
			var nameStart = i;
			while (i < end) {
				var c = html.fastCodeAt(i);
				if (isAsciiSpace(c) || c == "=".code || c == "/".code || c == ">".code) break;
				i++;
			}
			var nameLen = i - nameStart;
			while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
			var hasEq = (i < end && html.fastCodeAt(i) == "=".code);
			var valStart = -1;
			var valEnd = -1;
			if (hasEq) {
				i++;
				while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
				if (i < end) {
					var q = html.fastCodeAt(i);
					if (q == 34 || q == 39) {
						i++;
						valStart = i;
						while (i < end && html.fastCodeAt(i) != q) i++;
						valEnd = i;
						if (i < end) i++;
					} else {
						valStart = i;
						while (i < end && !isAsciiSpace(html.fastCodeAt(i)) && html.fastCodeAt(i) != ">".code) i++;
						valEnd = i;
					}
				}
			}
			if (nameLen == m && valStart >= 0 && startsWithAsciiCI(html, nameStart, lowerName)) {
				return html.substr(valStart, valEnd - valStart);
			}
		}
		return null;
	}

	static function scanCssImports(css:String, baseUrl:String, seenSheets:Map<String, Bool>, wave:Array<String>):Void {
		var n = css.length;
		var pos = 0;
		while (pos < n) {
			var idx = indexOfAsciiCI(css, "@import", pos);
			if (idx < 0) break;
			var i = idx + 7;
			if (i >= n || !isAsciiSpace(css.fastCodeAt(i))) { pos = i; continue; }
			while (i < n && isAsciiSpace(css.fastCodeAt(i))) i++;
			if (startsWithAsciiCI(css, i, "url(")) {
				i += 4;
				while (i < n && isAsciiSpace(css.fastCodeAt(i))) i++;
			}
			var q = 0;
			if (i < n && (css.fastCodeAt(i) == 34 || css.fastCodeAt(i) == 39)) {
				q = css.fastCodeAt(i);
				i++;
			}
			var start = i;
			while (i < n) {
				var c = css.fastCodeAt(i);
				if (q != 0 ? c == q : (c == ")".code || c == ";".code || isAsciiSpace(c) || c == 34 || c == 39)) break;
				i++;
			}
			if (i > start) {
				var sub = CssUrl.resolve(baseUrl, css.substr(start, i - start));
				if (!seenSheets.exists(sub) && !sub.startsWith("data:")) {
					seenSheets.set(sub, true);
					wave.push(sub);
				}
			}
			pos = i + 1;
		}
	}

	static function stripCssComments(css:String):String {
		var start = css.indexOf("/*");
		if (start < 0) return css;
		var out = new StringBuf();
		var pos = 0;
		while (start >= 0) {
			out.addSub(css, pos, start - pos);
			var end = css.indexOf("*/", start + 2);
			if (end < 0) {
				pos = css.length;
				break;
			}
			pos = end + 2;
			start = css.indexOf("/*", pos);
		}
		if (pos < css.length) out.addSub(css, pos, css.length - pos);
		return out.toString();
	}

	static function isSkippedFontUrl(url:String):Bool {
		var low = url.trim().toLowerCase();
		if (low.indexOf("#iefix") >= 0) return true;
		var h = low.indexOf("#");
		if (h >= 0) low = low.substr(0, h);
		var q = low.indexOf("?");
		if (q >= 0) low = low.substr(0, q);
		return low.endsWith(".eot") || low.endsWith(".svg") || low.endsWith(".svgz");
	}

	static function fontFormatPriority(rawUrl:String):Int {
		var low = rawUrl.trim().toLowerCase();
		if (low == "" || low.startsWith("data:") || low.startsWith("blob:")) return 0;
		if (low.indexOf("#iefix") >= 0) return 0;
		var h = low.indexOf("#");
		if (h >= 0) low = low.substr(0, h);
		var q = low.indexOf("?");
		if (q >= 0) low = low.substr(0, q);
		if (low.endsWith(".eot") || low.endsWith(".svg") || low.endsWith(".svgz")) return 0;
		if (low.endsWith(".woff2")) return 4;
		if (low.endsWith(".woff")) return 3;
		if (low.endsWith(".ttf")) return 2;
		if (low.endsWith(".otf")) return 1;
		return 0;
	}

	// Parse @font-face blocks and pick ONLY the single best font URL per block
	// (.woff2 > .woff > .ttf > .otf, skipping .eot / #iefix / .svg), deduplicated.
	static function extractFontFaceUrls(
		css:String,
		baseUrl:String,
		seenFonts:Map<String, Bool>,
		fontUrls:Array<String>,
		fontFallbackOf:Map<String, String>
	):Void {
		if (indexOfAsciiCI(css, "@font-face", 0) < 0) return;
		var cleaned = stripCssComments(css);
		var ffRe = ~/@font-face\s*\{([^}]*)\}/gi;
		var urlRe = ~/url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s'"]+))\s*\)/gi;
		var pos = 0;
		while (ffRe.matchSub(cleaned, pos)) {
			var block = ffRe.matched(1);
			var p = ffRe.matchedPos();
			pos = p.pos + p.len;
			if (block == null || block == "") continue;

			var bestUrl:Null<String> = null;
			var bestPrio = 0;
			var blockUrls:Array<String> = [];
			var upos = 0;
			while (urlRe.matchSub(block, upos)) {
				var up = urlRe.matchedPos();
				upos = up.pos + up.len;
				var raw = urlRe.matched(1);
				if (raw == null || raw == "") raw = urlRe.matched(2);
				if (raw == null || raw == "") raw = urlRe.matched(3);
				if (raw == null) continue;
				var prio = fontFormatPriority(raw);
				if (prio == 0) continue;
				var resolved = CssUrl.resolve(baseUrl, raw.trim());
				blockUrls.push(resolved);
				if (prio > bestPrio) {
					bestPrio = prio;
					bestUrl = resolved;
				}
			}

			if (bestUrl != null) {
				fontFallbackOf.remove(bestUrl);
				if (!seenFonts.exists(bestUrl)) {
					seenFonts.set(bestUrl, true);
					fontUrls.push(bestUrl);
				}
				for (other in blockUrls) {
					if (other != bestUrl && !seenFonts.exists(other) && !fontFallbackOf.exists(other)) {
						fontFallbackOf.set(other, bestUrl);
					}
				}
			}
		}
	}

	@:coroutine function yieldToUi():Void {
		drainCommands();
		Async.yield();
	}

	@:coroutine function prefetchBatchAsync(ps:PageSlot, urls:Array<String>, kind:String, gen:Int, nocache:Bool):Void {
		var seen = new Map<String, Bool>();
		var todo:Array<String> = [];
		for (u in urls) {
			var low = u.toLowerCase();
			if ((nocache || !ps.has(u)) && !seen.exists(u) && !low.startsWith("data:") && !low.startsWith("blob:")) {
				seen.set(u, true);
				todo.push(u);
			}
		}
		while (todo.length > 0) {
			if (gen != ps.loadGen) return;
			var batch = todo.splice(0, 64);
			Async.all([for (u in batch) Async.launch(_ -> getAsync(ps, u, kind, nocache))]);
			if (gen != ps.loadGen) return;
			if (todo.length > 0) yieldToUi();
		}
	}

	// ---- JS execution (#if helder.eval) ----

	#if helder.eval
	function resetJsPageState():Void {
		if (!jsBooted) return;
		@:privateAccess {
			for (id => cancel in helder.js.Promises.hostTimers) {
				try cancel() catch (_:Dynamic) {}
			}
			helder.js.Promises.hostTimers.clear();
			helder.js.Promises.timers = [];
			helder.js.Promises.immediates = [];
		}
		helder.js.eval.Run.resetLexicals();
		helder.js.eval.Modules.reset();
		@:privateAccess {
			var reg = helder.js.dom.CustomElements.globalRegistry;
			if (reg != null) {
				reg.byName.clear();
				reg.byCtor.clear();
				reg.waiting.clear();
			}
		}
		if (initialGlobals != null) {
			var g = helder.js.dom.Dom.global;
			if (g != null) {
				var keys = helder.js.Objects.ownPropertyKeys(g);
				for (k in keys) {
					if (!initialGlobals.exists(k)) {
						try g.removeOwn(k) catch (_:Dynamic) {}
					}
				}
			}
		}
	}

	function ensureJsBooted():Void {
		if (jsBooted) return;
		jsBooted = true;
		helder.js.Builtins.freezeBuiltins = false;
		helder.js.Seed.libInit();
		helder.js.Builtins.unfreeze();
			helder.js.Interop.hostLoop();
			helder.js.Groups.installEvery();
			helder.js.dom.Bind.attr(
				helder.js.dom.Bind.proto("Document"),
				"cookie",
				t -> @:privateAccess helder.js.dom.Cookies.read(helder.js.dom.Bind.self(t, helder.engine.dom.Document)),
				(t, v) -> {
					var doc = helder.js.dom.Bind.self(t, helder.engine.dom.Document);
					var raw = helder.js.dom.Bind.str(v);
					@:privateAccess helder.js.dom.Cookies.write(doc, raw);
					if (activeJsPage != null && activeJsPage.page.document == doc) {
						emit(Protocol.evtCookieSet(activeJsPage.id, activeJsPage.currentUrl, raw));
					}
				}
			);
			helder.js.eval.Eval.install();
			helder.js.eval.Modules.install();
			helder.js.eval.Modules.defaultReferrer = () -> helder.js.dom.Dom.document != null ? helder.js.dom.Dom.document.url : null;
			// Non-blocking async dynamic import(): fetches uncached modules + their static deps
			// in parallel on the event loop instead of stalling JS execution on serial textSync().
			helder.js.eval.Run.dynamicImport = (spec, referrer) -> {
				var ps = activeJsPage;
				var p = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
				try {
					var M = helder.js.eval.Modules;
					var base = (referrer != null && referrer != "" && referrer != "<anonymous>") ? referrer : (M.defaultReferrer != null ? M.defaultReferrer() : null);
					var url = M.resolve(helder.js.Seed.text(spec), base);
					if (ps == null || @:privateAccess M.registry.exists(url)) {
						var m = M.load(url);
						M.link(m);
						var ev = M.evaluate(m);
						var ns = M.namespace(m);
						if (ev == null) {
							helder.js.Promises.resolve(p, ns);
						} else {
							helder.js.Lib.callNamed(ev, "then", [
								helder.js.Builtins.nativeFunction("", 1, (_, _, _) -> {
									helder.js.Promises.resolve(p, ns);
									return helder.js.Lib.undef();
								}),
								helder.js.Builtins.nativeFunction("", 1, (_, a, _) -> {
									helder.js.Promises.reject(p, a.length > 0 ? a[0] : helder.js.Lib.undef());
									return helder.js.Lib.undef();
								})
							]);
						}
						return p;
					}
					var impGen = ps.loadGen;
					ps.pendingModules++;
					var impTask:Task<Void> = null;
					impTask = Async.launch(_ -> {
						try {
							if (!ps.has(url)) textAsync(ps, url, "Script", false);
							if (impGen != ps.loadGen) return;
							prefetchModuleUrlsAsync(ps, [url], impGen);
							if (impGen != ps.loadGen) return;
							var m = M.load(url);
							M.link(m);
							var ev = M.evaluate(m);
							var ns = M.namespace(m);
							if (ev == null) {
								helder.js.Promises.resolve(p, ns);
							} else {
								helder.js.Lib.callNamed(ev, "then", [
									helder.js.Builtins.nativeFunction("", 1, (_, _, _) -> {
										helder.js.Promises.resolve(p, ns);
										return helder.js.Lib.undef();
									}),
									helder.js.Builtins.nativeFunction("", 1, (_, a, _) -> {
										helder.js.Promises.reject(p, a.length > 0 ? a[0] : helder.js.Lib.undef());
										return helder.js.Lib.undef();
									})
								]);
							}
							ps.dirty = true;
							wake();
						} catch (e:Dynamic) {
							helder.js.Promises.reject(p, e);
						}
						if (impTask != null) ps.pendingImages.remove(impTask);
						if (impGen == ps.loadGen) {
							if (ps.pendingModules > 0) ps.pendingModules--;
							if (ps.pendingModules == 0 && ps.stage == "idle") pruneCache(ps);
						}
					});
					ps.pendingImages.push(impTask);
				} catch (e:Dynamic) {
					helder.js.Promises.reject(p, e);
				}
				return p;
			};
			@:privateAccess helder.engine.dom.Document.pending = null;
			initialGlobals = new Map();
			var g = helder.js.dom.Dom.global;
			if (g != null) {
				for (k in helder.js.Objects.ownPropertyKeys(g)) initialGlobals.set(k, true);
			}
	}

	@:coroutine function scriptsAsync(ps:PageSlot, base:String, gen:Int):Void {
		ps.scriptsRun = 0;
		ps.scriptErrors = 0;
		ensureJsBooted();
		helder.js.eval.Modules.fetch = u -> try textSync(ps, u, "Script") catch (_:Dynamic) null;
		activeJsPage = ps;
		var doc = ps.page.document;
		helder.js.dom.Dom.adopt(doc);

		var els = [];
		@:privateAccess helder.js.eval.Scripts.walk(doc, els);
		for (el in els) @:privateAccess helder.js.eval.Scripts.handlers(doc, el);
		var deferred:Array<Element> = [];
		var modules:Array<Element> = [];

		@:coroutine function runEl(el:Element) {
			if (gen != ps.loadGen) return;
			var src = el.getAttribute("src");
			var url = src == null ? base + "#inline" : @:privateAccess helder.js.eval.Scripts.resolve(src, base);
			var code = src == null ? el.textContent ?? "" : (try textAsync(ps, url, "Script", false) catch (_:Dynamic) null);
			if (gen != ps.loadGen) return;
			if (code == null || code.trim() == "") return;
			ps.scriptsRun++;
			ps.activeScript = url;
			emitState(ps);
			var was = helder.js.dom.Dom.currentScript;
			helder.js.dom.Dom.currentScript = el;
			try helder.js.eval.Eval.script(code, url) catch (e:Dynamic) {
				ps.scriptErrors++;
				helder.js.dom.Dom.report(e);
				emit(Protocol.evtErr(ps.id, 'script($url): ${formatError(e)}'));
			}
			helder.js.dom.Dom.currentScript = was;
			ps.activeScript = "";
			if (src != null) el.dispatchEvent(new helder.engine.dom.Event("load"));
			yieldToUi();
		}

		for (el in els) {
			if (gen != ps.loadGen) return;
			if (el.localName != "script") continue;
			var type = (el.getAttribute("type") ?? "").trim().toLowerCase();
			if (type == "importmap") {
				try helder.js.eval.Modules.importMap(el.textContent ?? "", base) catch (e:Dynamic) {
					ps.scriptErrors++;
					emit(Protocol.evtErr(ps.id, 'importmap: ${formatError(e)}'));
				}
			} else if (type == "module") {
				modules.push(el);
			} else if (!@:privateAccess helder.js.eval.Scripts.classic(type) || el.hasAttribute("nomodule")) {
				continue;
			} else if (el.getAttribute("src") != null && (el.hasAttribute("defer") || el.hasAttribute("async"))) {
				deferred.push(el);
			} else {
				runEl(el);
			}
		}
		for (el in deferred) {
			if (gen != ps.loadGen) return;
			runEl(el);
		}
		if (modules.length > 0) {
			prefetchModuleGraphAsync(ps, modules, base, gen);
			if (gen != ps.loadGen) return;
		}
		var n = 0;
		for (el in modules) {
			if (gen != ps.loadGen) return;
			var src = el.getAttribute("src");
			var mUrl = src != null ? @:privateAccess helder.js.eval.Scripts.resolve(src, base) : base + "#module" + n++;
			ps.scriptsRun++;
			ps.activeScript = mUrl;
			emitState(ps);
			try {
				var M = helder.js.eval.Modules;
				if (src != null && !ps.has(mUrl)) textAsync(ps, mUrl, "Script", false);
				if (gen != ps.loadGen) return;
				var m = src != null ? M.load(mUrl) : M.compile(mUrl, el.textContent ?? "");
				M.link(m);
				M.evaluate(m);
			} catch (e:Dynamic) {
				ps.scriptErrors++;
				helder.js.Inspect.report(e, false);
				emit(Protocol.evtErr(ps.id, 'module($mUrl): ${formatError(e)}'));
			}
			ps.activeScript = "";
			yieldToUi();
		}
		if (gen != ps.loadGen) return;
		ps.activeScript = base + "#DOMContentLoaded";
		doc.dispatchEvent(new helder.engine.dom.Event("DOMContentLoaded", {bubbles: true}));
		#if helder.devtools
		helder.app.ui.PageAgent.pageContentLoaded(ps.page);
		#end
		yieldToUi();
		if (gen != ps.loadGen) return;
		ps.activeScript = base + "#load";
		helder.js.dom.Dom.window.dispatchEvent(new helder.engine.dom.Event("load"));
		ps.activeScript = "";
		if (ps.scriptsRun > 0) ps.dirty = true;
		#if helder.devtools
		helder.app.ui.PageAgent.pageLoaded(ps.page, ps.page.document.title);
		#end
	}

	// Parallel static ES module graph prefetcher: discovers import/export specifiers
	// wave by wave (up to 5 hops, max 160 modules) so Modules.load() hits ps.cache
	// instead of stalling on serial synchronous network round-trips.
	@:coroutine function prefetchModuleGraphAsync(ps:PageSlot, modules:Array<Element>, base:String, gen:Int):Void {
		final MAX_MODULES = 160;
		final MAX_HOPS = 5;
		var seen = new Map<String, Bool>();
		var pendingUrls:Array<String> = [];
		var nextWave:Array<String> = [];
		var totalQueued = 0;
		var specs:Array<String> = [];

		inline function enqueueCode(modUrl:String, code:String):Void {
			specs.resize(0);
			extractModuleSpecifiers(code, specs);
			for (spec in specs) {
				if (totalQueued >= MAX_MODULES) break;
				var resolved = try helder.js.eval.Modules.resolve(spec, modUrl) catch (_:Dynamic) null;
				if (resolved == null || resolved == "") continue;
				if (!resolved.startsWith("http://") && !resolved.startsWith("https://") && !resolved.startsWith("file://")) continue;
				if (seen.exists(resolved)) continue;
				seen.set(resolved, true);
				if (@:privateAccess helder.js.eval.Modules.registry.exists(resolved)) continue;
				totalQueued++;
				if (ps.has(resolved)) {
					pendingUrls.push(resolved);
				} else {
					nextWave.push(resolved);
				}
			}
		}

		for (el in modules) {
			if (gen != ps.loadGen) return;
			var src = el.getAttribute("src");
			if (src != null) {
				var mUrl = try @:privateAccess helder.js.eval.Scripts.resolve(src, base) catch (_:Dynamic) CssUrl.resolve(base, src);
				if (mUrl.startsWith("data:") || seen.exists(mUrl) || totalQueued >= MAX_MODULES) continue;
				seen.set(mUrl, true);
				totalQueued++;
				if (ps.has(mUrl)) {
					pendingUrls.push(mUrl);
				} else {
					nextWave.push(mUrl);
				}
			} else {
				var code = el.textContent ?? "";
				if (code.trim() != "") enqueueCode(base, code);
			}
		}

		for (_ in 0...MAX_HOPS) {
			if (gen != ps.loadGen) return;
			var scanIdx = 0;
			while (scanIdx < pendingUrls.length) {
				var u = pendingUrls[scanIdx++];
				var b = ps.cache.get(u);
				if (b != null) enqueueCode(u, b.toString());
			}
			pendingUrls.resize(0);

			if (nextWave.length == 0) break;
			var wave = nextWave;
			nextWave = [];
			prefetchBatchAsync(ps, wave, "Script", gen, false);
			if (gen != ps.loadGen) return;
			yieldToUi();
			if (gen != ps.loadGen) return;

			for (u in wave) {
				if (ps.cache.get(u) != null) pendingUrls.push(u);
			}
		}
	}

	#if helder.eval
	// Background transitive static module prefetcher seeded from <script type="module" src>/<link rel="modulepreload"> URLs.
	@:coroutine function prefetchModuleUrlsAsync(ps:PageSlot, seedUrls:Array<String>, gen:Int):Void {
		final MAX_MODULES = 160;
		final MAX_HOPS = 4;
		var seen = new Map<String, Bool>();
		var pendingUrls:Array<String> = [];
		var nextWave:Array<String> = [];
		var totalQueued = 0;
		for (u in seedUrls) {
			if (seen.exists(u) || totalQueued >= MAX_MODULES) continue;
			seen.set(u, true);
			totalQueued++;
			if (ps.has(u) && ps.cache.get(u) != null) pendingUrls.push(u);
		}
		var specs:Array<String> = [];
		for (_ in 0...MAX_HOPS) {
			if (gen != ps.loadGen) return;
			var scanIdx = 0;
			while (scanIdx < pendingUrls.length) {
				var u = pendingUrls[scanIdx++];
				var b = ps.cache.get(u);
				if (b == null) continue;
				specs.resize(0);
				extractModuleSpecifiers(b.toString(), specs);
				for (spec in specs) {
					if (totalQueued >= MAX_MODULES) break;
					var resolved = try helder.js.eval.Modules.resolve(spec, u) catch (_:Dynamic) null;
					if (resolved == null || resolved == "") continue;
					if (!resolved.startsWith("http://") && !resolved.startsWith("https://") && !resolved.startsWith("file://")) continue;
					if (seen.exists(resolved)) continue;
					seen.set(resolved, true);
					if (@:privateAccess helder.js.eval.Modules.registry.exists(resolved)) continue;
					totalQueued++;
					if (ps.has(resolved)) {
						if (ps.cache.get(resolved) != null) pendingUrls.push(resolved);
					} else {
						nextWave.push(resolved);
					}
				}
			}
			pendingUrls.resize(0);
			if (nextWave.length == 0) break;
			var wave = nextWave;
			nextWave = [];
			var wi = 0;
			while (wi < wave.length) {
				if (gen != ps.loadGen) return;
				var endIdx = wi + 64;
				if (endIdx > wave.length) endIdx = wave.length;
				var batch = wave.slice(wi, endIdx);
				wi = endIdx;
				var fetched = Async.all([for (u in batch) Async.launch(_ -> getAsync(ps, u, "Script", false))]);
				if (gen != ps.loadGen) return;
				for (k in 0...batch.length) {
					if (fetched[k] != null) pendingUrls.push(batch[k]);
				}
			}
		}
	}
	#end

	static function scanModuleKeyword(code:String, kw:String, out:Array<String>):Void {
		var n = code.length;
		var kwLen = kw.length;
		var pos = 0;
		while (pos < n) {
			var idx = code.indexOf(kw, pos);
			if (idx < 0) break;
			pos = idx + kwLen;
			if (idx > 0 && isIdentChar(code.fastCodeAt(idx - 1))) continue;
			var i = pos;
			while (i < n && isAsciiSpace(code.fastCodeAt(i))) i++;
			if (i >= n) break;
			var q = code.fastCodeAt(i);
			if (q != 34 && q != 39) continue;
			i++;
			var start = i;
			var ok = false;
			while (i < n) {
				var c = code.fastCodeAt(i);
				if (c == q) { ok = true; break; }
				if (c == 92 || c == 10 || c == 13) break;
				i++;
			}
			if (ok && i > start) {
				out.push(code.substr(start, i - start));
				pos = i + 1;
			}
		}
	}

	static function extractModuleSpecifiers(code:String, out:Array<String>):Void {
		// Static `import ... from "..."`, `export ... from "..."`, and side-effect `import "..."`
		scanModuleKeyword(code, "from", out);
		scanModuleKeyword(code, "import", out);
	}
	#end

	function dispatchImageEvent(ps:PageSlot, resolvedUrl:String, type:String):Void {
		if (!ps.jsEnabled || !ps.hasDocument) return;
		var doc = ps.page.document;
		var imgs = try doc.getElementsByTagName("img") catch (_:Dynamic) null;
		if (imgs == null || imgs.length == 0) return;
		var base = doc.url;
		for (i in 0...imgs.length) {
			var el = imgs.item(i);
			if (el == null) continue;
			var src = el.getAttribute("src");
			if (src != null && CssUrl.resolve(base, src) == resolvedUrl) {
				try el.dispatchEvent(new helder.engine.dom.Event(type)) catch (_:Dynamic) {}
			}
		}
	}

	function syncIframes(ps:PageSlot):Void {
		var doc = ps.page.document;
		var ver = @:privateAccess doc.version;
		if (ver != ps.iframeDocVer) {
			ps.iframeDocVer = ver;
			ps.cachedIframes.resize(0);
			var list = try doc.getElementsByTagName("iframe") catch (_:Dynamic) null;
			if (list != null) {
				for (i in 0...list.length) {
					var el = list.item(i);
					if (el != null) ps.cachedIframes.push(el);
				}
			}
		}
		if (ps.cachedIframes.length == 0) {
			if (ps.lastIframeSig != "") {
				ps.lastIframeSig = "";
				emit(Protocol.evtIframes(ps.id, []));
			}
			return;
		}
		var host = doc.host;
		if (host == null) return;
		var ownSite = SiteKey.ofUrl(ps.currentUrl);
		var frames:Array<IframeInfo> = [];
		var sigBuf = new StringBuf();
		for (el in ps.cachedIframes) {
			var rawSrc = el.getAttribute("src");
			if (rawSrc == null || rawSrc.trim() == "") continue;
			var abs = CssUrl.resolve(ps.currentUrl, rawSrc.trim());
			if (!abs.startsWith("http://") && !abs.startsWith("https://")) continue;
			if (SiteKey.ofUrl(abs) == ownSite) continue;
			var rs = host.rects(el);
			if (rs.length == 0) continue;
			var r = rs[0];
			if (r[2] < 4 || r[3] < 4) continue;
			var fid = ps.iframeIds.get(el);
			if (fid == null) {
				fid = ps.nextIframeId++;
				ps.iframeIds.set(el, fid);
			}
			var rx = Math.round(r[0]);
			var ry = Math.round(r[1]);
			var rw = Math.round(r[2]);
			var rh = Math.round(r[3]);
			frames.push({fid: fid, url: abs, x: rx, y: ry, w: rw, h: rh});
			sigBuf.add('$fid:$abs:$rx,$ry,$rw,$rh;');
		}
		var sig = sigBuf.toString();
		if (sig != ps.lastIframeSig) {
			ps.lastIframeSig = sig;
			emit(Protocol.evtIframes(ps.id, frames));
		}
	}

	// ---- Network fetching (IPC NetworkService proxy with direct Client fallback) ----

	function handleNetRes(cmd:Dynamic, ?binBody:Null<Bytes>):Void {
		var rid:Int = cmd.rid ?? 0;
		var cont = netWaiters.get(rid);
		if (cont == null) return;
		netWaiters.remove(rid);
		var bytes:Null<Bytes> = binBody;
		if (bytes == null) {
			var b64:Null<String> = cmd.b64;
			if (b64 != null && b64 != "") bytes = try Base64.decode(b64) catch (_:Dynamic) null;
		}
		var reply:NetProxyReply = {
			ok: cmd.ok == true,
			status: cmd.status ?? 0,
			ct: cmd.ct ?? "",
			url: cmd.url ?? "",
			bytes: bytes,
			err: cmd.err ?? ""
		};
		Async.resumeLater(cont, reply, null);
	}

	@:coroutine function textAsync(ps:PageSlot, url:String, kind:String, nocache:Bool):Null<String> {
		var b = getAsync(ps, url, kind, nocache);
		return b == null ? null : b.toString();
	}

	@:coroutine function getAsync(ps:PageSlot, url:String, kind:String, nocache:Bool):Null<Bytes> {
		var low = url.toLowerCase();
		if (low.startsWith("data:") || low.startsWith("blob:")) return null;
		if (!nocache) {
			if (ps.has(url)) return ps.cache.get(url);
			var waiters = ps.inflightWaiters.get(url);
			if (waiters != null) {
				return Async.suspendCancellable(cont -> {
					waiters.push(cont);
					return _ -> waiters.remove(cont);
				});
			}
			ps.inflightWaiters.set(url, []);
		}
		var timeoutSecs = kind == "Document" ? 15.0 : 10.0;
		var b:Null<Bytes> = null;
		try {
			b = fetchWithTimeout(ps.id, url, kind, nocache, timeoutSecs);
		} catch (e:CancellationException) {
			if (!nocache) finishInflight(ps, url, null);
			throw e;
		} catch (_:Dynamic) {
			b = null;
		}
		ps.cache.set(url, b);
		if (!nocache) finishInflight(ps, url, b);
		return b;
	}

	function finishInflight(ps:PageSlot, url:String, b:Null<Bytes>):Void {
		var waiters = ps.inflightWaiters.get(url);
		if (waiters == null) return;
		ps.inflightWaiters.remove(url);
		for (w in waiters) {
			Async.resumeLater(w, b, null);
		}
	}

	// Non-blocking cache lookup used by layout/paint callbacks (o.load / o.font):
	// never nests Async.run() during renderPage(), avoiding multi-second stalls.
	function textCachedOrAsync(ps:PageSlot, url:String, kind:String, gen:Int):Null<String> {
		var b = getCachedOrAsync(ps, url, kind, gen);
		return b == null ? null : b.toString();
	}

	function getCachedOrAsync(ps:PageSlot, url:String, kind:String, gen:Int):Null<Bytes> {
		var low = url.toLowerCase();
		if (low.startsWith("data:") || low.startsWith("blob:")) return null;
		if (ps.has(url)) return ps.cache.get(url);
		if (ps.inflight.exists(url) || ps.inflightWaiters.exists(url)) return null;
		ps.inflight.set(url, true);
		var t:Task<Void> = null;
		t = Async.launch(_ -> {
			var b = try getAsync(ps, url, kind, false) catch (_:Dynamic) null;
			ps.inflight.remove(url);
			if (t != null) ps.pendingImages.remove(t);
			if (gen == ps.loadGen && b != null) {
				var isSvg = url.split("#")[0].split("?")[0].toLowerCase().endsWith(".svg");
				if (isSvg) {
					@:privateAccess {
						ps.page.view.svgLoaded(url);
						ps.page.laidWidth = Math.NaN;
						ps.page.laidHeight = Math.NaN;
						ps.page.stale = true;
					}
					dispatchImageEvent(ps, url, "load");
				} else if (kind == "Font" || kind == "Stylesheet") {
					@:privateAccess {
						ps.page.view.recascade(ps.page.view.cascade);
						ps.page.laidWidth = Math.NaN;
						ps.page.laidHeight = Math.NaN;
						ps.page.stale = true;
					}
				}
				ps.dirty = true;
				wake();
			}
		});
		ps.pendingImages.push(t);
		return null;
	}

	function textSync(ps:PageSlot, url:String, kind:String):Null<String> {
		var b = getSync(ps, url, kind);
		return b == null ? null : b.toString();
	}

	function getSync(ps:PageSlot, url:String, kind:String):Null<Bytes> {
		var low = url.toLowerCase();
		if (low.startsWith("data:") || low.startsWith("blob:")) return null;
		if (ps.has(url)) return ps.cache.get(url);
		var b = try Async.run(_ -> fetchWithTimeout(ps.id, url, kind, false, 2.0)) catch (_:Dynamic) null;
		ps.cache.set(url, b);
		return b;
	}

	function handleCookieSync(cmd:Dynamic):Void {
		var ps = pages.get(cmd.pid ?? 0);
		if (ps == null) return;
		ps.syncedCookies = cmd.cookie ?? "";
		if (ps.hasDocument && ps.currentUrl != "about:blank") {
			seedCookies(ps);
		}
	}

	function seedCookies(ps:PageSlot):Void {
		#if helder.eval
		var raw = ps.syncedCookies;
		if (raw == null || raw == "") return;
		var doc = ps.page.document;
		var isHttps = ps.currentUrl.toLowerCase().startsWith("https://");
		@:privateAccess {
			var j = helder.js.dom.Cookies.jar(doc);
			j.resize(0);
			for (pair in raw.split(";")) {
				var p = pair.trim();
				if (p == "") continue;
				var low = p.toLowerCase();
				if (isHttps && (low.startsWith("__host-") || low.startsWith("__secure-"))) {
					helder.js.dom.Cookies.write(doc, p + "; Path=/; Secure");
				} else {
					helder.js.dom.Cookies.write(doc, p);
				}
			}
		}
		#end
	}

	static function isEditableFocused(ps:PageSlot):Bool {
		var ae = ps.page.document.activeElement;
		if (ae == null) return false;
		if (ae.localName != "body" && ae.localName != "html") return true;
		var ce = ae.getAttribute("contenteditable");
		if (ce != null) {
			var low = ce.toLowerCase();
			if (low == "" || low == "true" || low == "plaintext-only") return true;
		}
		return false;
	}

	static function findLinkAt(ps:PageSlot, x:Float, y:Float):Null<Element> {
		var hit = @:privateAccess ps.page.at(x, y);
		if (hit == null || hit.node == null) return null;
		var n:Null<helder.engine.dom.Node> = hit.node;
		var el:Null<Element> = n.nodeType == helder.engine.dom.Node.ELEMENT_NODE ? cast n : n.parentElement;
		while (el != null) {
			if (el.localName == "a" && el.hasAttribute("href")) return el;
			el = el.parentElement;
		}
		return null;
	}

	@:coroutine function fetchWithTimeout(pid:Int, url:String, kind:String, nocache:Bool, secs:Float):Null<Bytes> {
		return try Async.timeout(secs, _ -> fetchBytes(pid, url, kind, nocache)) catch (e:CancellationException) {
			if (e is helder.core.async.Async.TimeoutException) null else throw e;
		} catch (_:Dynamic) {
			null;
		}
	}

	@:coroutine function fetchBytes(pid:Int, url:String, kind:String, nocache:Bool):Null<Bytes> {
		if (url.startsWith("file://")) {
			return try sys.io.File.getBytes(StringTools.urlDecode(url.substr(7))) catch (_:Dynamic) null;
		}
		if (useNetProxy) {
			var rid = nextRid++;
			emit(Protocol.evtNetReq(rid, pid, url, kind, nocache));
			var reply:NetProxyReply = Async.suspendCancellable(cont -> {
				netWaiters.set(rid, cont);
				return _ -> netWaiters.remove(rid);
			});
			return reply.ok ? reply.bytes : null;
		}
		// Direct fallback when running standalone without a browser NetworkService
		var u = url;
		for (_ in 0...6) {
			var r = Client.request(u, {kind: kind, followRedirects: false});
			var loc = r.header("location");
			if (r.status >= 300 && r.status < 400 && loc != null) {
				u = CssUrl.resolve(u, loc);
				continue;
			}
			return r.status < 400 ? r.body : null;
		}
		return null;
	}

	// ---- Platform media preferences (matching UiWindow.prefs) ----

	static function platformPrefs():CssMediaPrefs {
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

	static function errorHtml(pageUrl:String):String {
		var esc = StringTools.htmlEscape(pageUrl);
		return '<!doctype html><title>Could not load</title><body style="margin:0;padding:48px 36px;font:15px/1.55 system-ui,-apple-system,sans-serif;color:#1f2937;background:#fafafa">'
			+ '<h2 style="margin:0 0 8px;font-weight:600">Could not load page</h2>'
			+ '<p style="margin:0 0 18px;color:#6b7280"><code style="background:#f3f4f6;padding:2px 6px;border-radius:4px">$esc</code></p>'
			+ '<p><a href="$esc" style="color:#2563eb;text-decoration:none;font-weight:500">Try again</a></p></body>';
	}

	static function formatError(e:Dynamic):String {
		if (e == null) return "null";
		#if helder.eval
		try {
			if (helder.js.Lib.isObject(e)) {
				var name = try helder.js.Seed.text(helder.js.Lib.get(e, "name")) catch (_:Dynamic) "";
				var msg = try helder.js.Seed.text(helder.js.Lib.get(e, "message")) catch (_:Dynamic) "";
				var stack = try helder.js.Seed.text(helder.js.Lib.get(e, "stack")) catch (_:Dynamic) "";
				var head = (name != "" && name != "undefined") ? (msg != "" && msg != "undefined" ? '$name: $msg' : name) : "";
				if (stack != "" && stack != "undefined") {
					if (head != "" && !stack.startsWith(head)) return head + "\n" + stack;
					return stack;
				}
				if (head != "") return head;
				return helder.js.Inspect.inspect(e, 2);
			}
		} catch (_:Dynamic) {}
		#end
		var st = CallStack.toString(CallStack.exceptionStack());
		return Std.string(e) + (st != "" ? "\n" + st : "");
	}
	#end
}
