package engine;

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
import helder.core.url.Url;
import helder.engine.css.CssMedia.CssMediaPrefs;
import helder.engine.css.CssUrl;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Forms;
import helder.engine.media.MediaController;
import helder.engine.media.ui.Video;
import helder.engine.ui.Clock;
import helder.engine.ui.Page;
import helder.engine.ui.ScreenContext;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.draw.soft.SoftCanvas;
import helder.engine.dom.Policies;
import helder.web.csp.Csp.HeaderList;
import helder.web.host.FontUrl;
import helder.web.host.FrameView;
import helder.web.host.ModuleGraph;
import helder.web.host.Mount;
import helder.web.host.Preload;
import helder.web.host.Realm;
import helder.web.host.Remote;
import helder.web.host.Resources;
import helder.web.host.StreamPreload;
import helder.web.host.Submission;
import helder.web.host.WindowScript;
import helder.web.storage.Storage;
#if helder.eval
import helder.js.dom.Iframes;
import helder.js.dom.IndexedDb;
#end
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
	cd:String,
	url:String,
	bytes:Null<Bytes>,
	err:String,
	// (its Content Security Policy headers)
	?csp:HeaderList,
	?reply:Dynamic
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

	public var clip:PageClipboard;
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
	public var currentIcon = "";
	public var stage = "idle";
	public var activeScript = "";
	public var loading = false;
	public var progress = 0.0;
	public var loadMs = 0;
	public var found = 0;
	public var missing = 0;
	public var scriptsRun = 0;
	public var scriptErrors = 0;
	// (the exceptions its scripts threw, each told the browser once a load, the first 20)
	public final uncaught = new Map<String, Bool>();

	public final resources:Resources;
	public final inflight = new Map<String, Bool>();
	public final fontFallbackOf = new Map<String, String>();
	public final queuedFonts = new Map<String, Bool>();
	public var fontsDue = false;
	public var loadGen = 0;
	// (the browser's number for what it is navigated with: Protocol.CmdNav)
	public var nav = 0;
	public var loadTask:Null<Task<Void>> = null;
	public final pendingImages:Array<Task<Void>> = [];
	// (its iframes' pages on their way)
	public final frames:Array<Task<Void>> = [];
	public var pendingModules = 0;
	public var syncedCookies:String = "";
	// (the Content Security Policy headers of the documents its cache holds: a page shown again keeps its policies)
	public final policies = new Map<String, HeaderList>();
	// (whose storage it has, as the browser says: "", in memory)
	public var origin:String = "";
	public final storageScope = new Map<String, Storage>();
	public var lastDownMods:Int = 0;
	public var auxPressedLink:Null<Element> = null;
	public var lastCursor:String = "default";
	public var findQuery:String = "";
	public var findIndex:Int = -1;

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

	public function new(id:Int, page:Page, width:Float, height:Float, scale:Float, jsEnabled:Bool, dark:Bool, visible:Bool, resources:Resources) {
		this.id = id;
		this.page = page;
		this.resources = resources;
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
	// sandbox: shut in before anything is read. check: what that leaves is tried, not served (Sandbox.check:
	// "port:file")
	public static function start(frameDir:String, useNetProxy:Bool, sandbox:Bool, check:String):Void {
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (sandbox && WinSandbox.level() == "") Sys.exit(WinSandbox.run(frameDir));
		#end
		var confinement = "";
		if (sandbox) try confinement = Sandbox.enter(frameDir) catch (e:Dynamic) {
			Sys.stderr().writeString('helder: no sandbox: ${Std.string(e)}\n');
			Sys.exit(1);
		}
		if (check != "") {
			#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
			WinSandbox.ready();
			#end
			var colon = check.indexOf(":");
			Sys.println(haxe.Json.stringify({confinement: confinement, through: Sandbox.check(frameDir, check.substr(colon + 1), Std.parseInt(check) ?? 0)}));
			return;
		}
		#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos"))
		// (confined, it reaches no Dock)
		if (!sandbox) suppressMacDockIcon();
		#end
		var runner = new ContentProcess(frameDir, useNetProxy, JsonLineTransport.stdout());
		runner.confinement = confinement;
		runner.run();
	}

	#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos"))
	@:hxmc.unsafe(gc) static function suppressMacDockIcon():Void {
		var pool = helder.platform.apple.objc.Runtime.objc_autoreleasePoolPush();
		var cls = helder.platform.apple.objc.ObjC.cls("NSApplication");
		if (!cls.isNull()) {
			var app = helder.platform.apple.objc.Msg.id(cls, helder.platform.apple.objc.ObjC.sel("sharedApplication"));
			if (!app.isNull()) {
				// NSApplicationActivationPolicyProhibited (2): background helper process, never appears or bounces in the Dock
				helder.platform.apple.objc.Msg.iInt(app, helder.platform.apple.objc.ObjC.sel("setActivationPolicy:"), 2);
			}
		}
		helder.platform.apple.objc.Runtime.objc_autoreleasePoolPop(pool);
	}
	#end

	final frameDir:String;
	final useNetProxy:Bool;
	final transport:Transport;

	var confinement = "";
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
			// (a headless build's loop keeps the run's clock, Time)
			wakeTimer = Loop.current().at(#if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end + seconds, cont);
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

	// (a frame's deadline, to a fraction of a millisecond: FineTimer, else the loop's own timer)
	var turnAt = 0.0;

	#if helder.eval
	// (HELDER_JS_WATCH=seconds: where the script is while the loop has not turned for as long, on stderr each time)
	function watchScripts():Void {
		var limit = Std.parseFloat(Sys.getEnv("HELDER_JS_WATCH") ?? "");
		if (!(limit > 0)) return;
		turnAt = haxe.Timer.stamp();
		sys.thread.Thread.create(() -> while (running) {
			Sys.sleep(limit);
			if (haxe.Timer.stamp() - turnAt < limit) continue;
			var at = try helder.js.eval.Run.traceText(helder.js.eval.Run.trace(12)).join("
  ") catch (e:Dynamic) "?";
			Sys.stderr().writeString("helder: busy in
  " + at + "
");
		});
	}
	#end

	var pacer:Null<FineTimer> = null;
	var paceAt = 0.0;

	function paced(t:Float):Void
		if (t == paceAt && wakeCont != null) wake();

	var fineTimer = false;

	function setFineTimer(on:Bool):Void {
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (on == fineTimer) return;
		fineTimer = on;
		if (on) ContentWinmm.timeBeginPeriod(1) else ContentWinmm.timeEndPeriod(1);
		#end
	}

	function pageSlotOf(doc:Null<Document>):Null<PageSlot> {
		var cur = doc;
		while (cur != null) {
			for (p in pages) if (p.page.document == cur) return p;
			var fv = FrameView.ofDocument(cur);
			if (fv == null) break;
			cur = fv.element.ownerDocument;
		}
		return null;
	}

	function optionsForIframe(el:Element, doc:Document):DocumentViewOptions {
		var ps = pageSlotOf(el.ownerDocument);
		if (ps == null) {
			return {url: doc.baseUrl(), background: 0};
		}
		var po:Dynamic = @:privateAccess ps.page.view.options;
		return {
			url: doc.baseUrl(),
			load: po.load,
			image: po.image,
			imageLater: po.imageLater,
			font: po.font,
			resolution: ps.scale,
			scheme: ps.dark ? "dark" : "light",
			prefs: ps.page.prefs,
			background: 0
		};
	}

	function run():Void {
		BuildInfo.identify();
		helder.engine.ui.HtmlOpen.use();
		helder.engine.ui.box.CascadeStyles.CascadeBoxStyles.viewports = true;
		helder.engine.ui.controls.ControlPlatform.schemes = true;
		#if helder.eval
		helder.js.dom.Animations.asked = true;
		helder.web.host.Editable.use();
		#end
		DocumentView.mediaAttach = (el, box) -> {
			var wasQuiet = ReplacedContent.quiet;
			ReplacedContent.quiet = true;
			var v = Video.ensure(el);
			ReplacedContent.quiet = wasQuiet;
			v.setBox(box);
			return v;
		};
		DocumentView.mediaDispose = doc -> {
			MediaController.disposeDocument(doc);
			#if helder.eval
			helder.js.dom.WebGpu.release();
			#end
		};
		DocumentView.iframeAttach = el -> FrameView.ensure(el, optionsForIframe, () -> wake());
		Forms.onSubmit = handleFormSubmit;
		#if helder.eval
		Iframes.onDocument = (el, doc) -> FrameView.notifyDocument(el, doc, optionsForIframe, () -> wake());
		Iframes.onDisconnected = el -> FrameView.detach(el);
		Iframes.onAttributes = el -> FrameView.syncAttributes(el);
		Iframes.onNavigate = (el, url, prev) -> {
			var ps = pageSlotOf(el.ownerDocument);
			if (ps != null) {
				var key = Iframes.keyOf(el);
				if (key != "") emit(Protocol.evtFrameNav(ps.id, key, url, prev));
			}
		};
		Iframes.fetch = frameLater;
		#end
		if (useNetProxy) {
			net = new NetProxy(scriptPageId, msg -> emit(msg), msg -> Async.launch(_ -> {
				msg.rid = nextRid++;
				emit(msg);
				var r = reply(msg.rid);
				return {reply: r.reply ?? {ok: false, err: r.err}, body: r.bytes};
			}));
			helder.web.net.NetHost.NetHosts.current = net;
			helder.web.async.http.Client.host = net.request;
			#if helder.eval
			helder.web.storage.IdbBackend.IdbBackendTools.host = new RemoteIdb.RemoteIdbHost(askIdb);
			#end
		}
		MediaController.onWake = () -> wake();
		MediaController.fetchUrl = (doc, url, done) -> fetchMediaAsync(doc, url, done);

		#if !helder.soft
		device = try Device.create(Surface.headless(1024, 768), {antialias: true, thread: false}) catch (_:Dynamic) null;
		if (device != null && device.sharing != null) {
			renderer = new Renderer(device);
			renderer.groups = true;
			renderer.steps = true;
			renderer.tiles = true;
			// (a canvas drawn on before the first paint: on this device too)
			helder.engine.ui.box.UiPainter.lastDevice = device;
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
		headlessStart = haxe.Timer.stamp();
		helder.core.async.Time.now = 0.0;
		Loop.current().check(() -> {
			helder.core.async.Time.now = haxe.Timer.stamp() - headlessStart;
			return !running;
		});
		#end
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		// (no GPU with the least rights: the level below may have one)
		if (WinSandbox.level() == "restricted" && !hasGpu()) Sys.exit(3);
		WinSandbox.ready();
		#end
		if (useNetProxy) emit({t: "sandbox", how: confinement});
		#if !helder.soft
		if (confinement != "" && Sys.args().contains("--site=" + SiteProcess.SPARE)) try warm() catch (_:haxe.Exception) {}
		#end
		Async.run(_ -> mainLoop());
	}

	var net:Null<NetProxy> = null;

	function scriptPageId():Int
		return #if helder.eval activeJsPage != null ? activeJsPage.id : #end firstPageId();

	// ---- the browser's messages, read on a thread of their own: a script that waits for an answer (askIdb)
	// gets it while the loop stands still ----

	final answers = new sys.thread.Deque<Null<Dynamic>>();
	var nextAsk = 1;

	function readInput():Void {
		var loop = Loop.current();
		loop.hold();
		sys.thread.Thread.create(() -> {
			var input = new haxe.io.BufferInput(Sys.stdin(), Bytes.alloc(65536));
			try while (true) {
				var cmd = Protocol.decode(input.readLine());
				if (cmd == null) continue;
				var n:Int = cmd.binLen ?? 0, body = n > 0 ? Bytes.alloc(n) : null;
				if (body != null) input.readFullBytes(body, 0, n);
				if (cmd.t == "sync") answers.add(cmd) else loop.post(() -> receive(cmd, body));
			} catch (_:Dynamic) {}
			answers.add(null);
			loop.post(() -> {
				loop.release();
				running = false;
				wake();
				var c = inputEnd;
				inputEnd = null;
				if (c != null) c.resume(null, null);
			});
		});
	}

	var inputEnd:Null<IContinuation<Any>> = null;

	function askIdb(wait:Bool, origin:String, db:String, op:String, args:Array<Null<String>>):Dynamic {
		var id = wait ? nextAsk++ : 0;
		emit({t: "idb", pid: scriptPageId(), id: id, origin: origin, db: db, op: op, args: args});
		if (!wait) return null;
		while (true) {
			var r = answers.pop(true);
			// (no browser any more)
			if (r == null) Sys.exit(0);
			if (r.id != id) continue;
			if (r.err != null) throw new haxe.Exception(r.err);
			return r.value;
		}
	}

	inline function hasGpu():Bool {
		#if !helder.soft
		return device != null && renderer != null;
		#else
		return false;
		#end
	}

	#if helder.headless
	var headlessStart = 0.0;
	#end

	@:coroutine function mainLoop():Void {
		#if helder.devtools
		// (the browser's tabs: its devtools come over the pipe, DevtoolsRelay)
		var port = useNetProxy ? null : helder.web.devtools.DevtoolsServer.asked();
		if (port != null) {
			#if helder.eval
			Realm.inspect();
			#end
			devtoolsPort = try helder.web.devtools.DevtoolsServer.listen(port) catch (_:Dynamic) 0;
		}
		#end

		#if helder.eval
		watchScripts();
		#end
		pacer = FineTimer.open(paced);
		// Demand-driven, 60Hz VSync-paced render loop
		var renderTask = Async.launch(_ -> {
			while (running) {
				drainCommands();
				var now = turnAt = haxe.Timer.stamp();
				var onGrid = now >= nextFrameAt - SLACK;
				// (input drawn early from rest; amid frames, on the grid: a frame between two would shift what glides)
				var due = onGrid || inputPending && now - lastFrameAt >= interval * 1.5;
				if (due) inputPending = false;
				var active = renderTick(due, now);
				if (due && active) {
					// (on the grid: the next deadline a frame on; input drawn early, or a frame late by more than a
					// frame (a long one, the first after idle): the grid from now)
					nextFrameAt = onGrid ? nextFrameAt + interval : now + interval;
					if (nextFrameAt <= now) nextFrameAt = now + interval;
				}
				if (!running) break;
				setFineTimer(active);
				if (pendingCmds.length > 0) {
					Async.yield();
				} else if (active) {
					var wait = nextFrameAt - haxe.Timer.stamp();
					if (pacer != null && wait > 0.0003) {
						pacer.at(paceAt = nextFrameAt);
						wait += 0.02;
					}
					waitWake(Math.max(0, wait));
				} else {
					waitWake(0.05);
				}
			}
			setFineTimer(false);
		});

		// Heartbeat loop (400 ms) so parent watchdog detects any hang
		var hbTask = Async.launch(_ -> {
			while (running) {
				emit(Protocol.evtHb(aggregateStage(), pageCount()));
				Async.delay(0.4);
			}
		});

		readInput();
		Async.suspendCancellable(cont -> {
			inputEnd = cont;
			return _ -> inputEnd = null;
		});

		running = false;
		wake();

		// Cancel pending network waiters
		for (rid => cont in netWaiters) {
			Async.resumeLater(cont, {ok: false, status: 0, ct: "", cd: "", url: "", bytes: null, err: "shutdown"}, null);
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

	function receive(cmd:Dynamic, body:Null<Bytes>):Void {
		if (!running) return;
		// Handle latency-critical control messages immediately
		switch (cmd.t : String) {
			case "net_res":
				handleNetRes(cmd, body);
			case "chan":
				net?.event(cmd, body);
			case "cookie_sync":
				handleCookieSync(cmd);
			case "storage":
				handleStorage(cmd);
			case "ack":
				var ps = pages.get(cmd.pid);
				if (ps == null) return;
				var seq:Int = cmd.seq ?? 0;
				if (seq > ps.lastAckSeq) ps.lastAckSeq = seq;
				if (ps.blocked) wake();
			case _:
				pendingCmds.push(cmd);
				wake();
		}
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
				if (ps != null && u != "") {
					ps.nav = cmd.nav ?? 0;
					startLoad(ps, u, false);
				}
			case "frame_nav":
				var ps = pages.get(cmd.pid ?? 0);
				var key:String = cmd.key ?? "";
				var u:String = cmd.url ?? "";
				if (ps != null && key != "" && u != "") {
					#if helder.eval
					var el = Iframes.byKey(ps.page.document, key);
					if (el != null) {
						Iframes.navigateSilent(el, u);
						ps.dirty = true;
						wake();
					}
					#end
				}
			case "reload":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					ps.resources.clear();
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
				inputPending = true;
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
				if (ps != null) {
					bindPageStorage(ps);
					ps.page.pointerMove(cmd.x ?? 0.0, cmd.y ?? 0.0);
					syncCursor(ps);
				}
			case "pdown":
				inputPending = true;
				lastInputAt = haxe.Timer.stamp();
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					bindPageStorage(ps);
					var px:Float = cmd.x ?? 0.0;
					var py:Float = cmd.y ?? 0.0;
					var btn:Int = cmd.b ?? 1;
					var mods:Int = cmd.m ?? 0;
					ps.lastDownMods = mods;
					ps.auxPressedLink = btn == 2 ? findLinkAt(ps, px, py) : null;
					ps.page.pointerDown(px, py, btn, 0, Mouse, 1.0, -1.0, mods);
					syncCursor(ps);
				}
			case "pup":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					bindPageStorage(ps);
					var px:Float = cmd.x ?? 0.0;
					var py:Float = cmd.y ?? 0.0;
					var btn:Int = cmd.b ?? 1;
					ps.page.pointerUp(px, py, btn);
					syncCursor(ps);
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
			// (a right-click the browser saw: the page's contextmenu, then, unless it prevented it, what it was at)
			case "menu":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					bindPageStorage(ps);
					var el = ps.page.contextMenu(cmd.x ?? 0.0, cmd.y ?? 0.0);
					if (el != null) {
						var base:String = @:privateAccess ps.page.view.options.url ?? ps.currentUrl;
						var docBase = el.ownerDocument?.baseUrl() ?? "";
						var target:Dynamic = MenuTarget.MenuTargets.of(el, docBase != "" && docBase != "about:blank" ? docBase : base, ps.page.selectedText());
						target.t = "menu";
						target.pid = ps.id;
						emit(target);
					}
					wake();
				}
			// (the menu's Cut, Copy, Paste and Select All: clip, the clipboard's text with Paste)
			case "edit":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				var op:String = cmd.op ?? "";
				if (ps != null && (op == "cut" || op == "copy" || op == "paste" || op == "selectAll")) {
					bindPageStorage(ps);
					ps.clip.text = cmd.clip;
					ps.page.edit(op);
					ps.clip.text = null;
					wake();
				}
			case "wheel":
				inputPending = true;
				lastInputAt = haxe.Timer.stamp();
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					bindPageStorage(ps);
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
					bindPageStorage(ps);
					var mods:Int = cmd.m ?? 0;
					var k = @:privateAccess helder.app.ui.PageAgent.keyOf(cmd.key, cmd.code, null);
					ps.clip.text = cmd.clip;
					if (k != 0) ps.page.keyDown(k, mods);
					ps.clip.text = null;
					if ((mods & 14) == 0 && !isEditableFocused(ps) && ps.page.overflow(false) != "hidden") {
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
					bindPageStorage(ps);
					var k = @:privateAccess helder.app.ui.PageAgent.keyOf(cmd.key, cmd.code, null);
					if (k != 0) ps.page.keyUp(k, cmd.m ?? 0);
				}
			case "text":
				inputPending = true;
				var ps = pages.get(cmd.pid ?? 0);
				var txt:String = cmd.text ?? "";
				if (ps != null && txt != "") {
					bindPageStorage(ps);
					ps.page.textInput(txt);
				}
			case "find":
				var ps = pages.get(cmd.pid ?? 0);
				if (ps != null) {
					handleFind(ps, cmd.q ?? "", cmd.dir ?? 1, cmd.clear == true);
				}
			#if helder.devtools
			case "cdp":
				var client = devtools.get(cmd.cid), target = devtoolsTargets.get(cmd.pid);
				if (client == null) {
					if (target == null) return;
					#if helder.eval
					Realm.inspect();
					#end
					var pid:Int = cmd.pid, cid:Int = cmd.cid;
					client = helder.core.dev.Agent.connect(text -> emit({t: "cdp", pid: pid, cid: cid, text: text}), helder.core.dev.Agent.find(target));
					devtools.set(cid, client);
				}
				client.text(cmd.text);
			case "cdp_end":
				devtools.get(cmd.cid)?.close();
				devtools.remove(cmd.cid);
			#end
			case _:
		}
	}

	static function cursorCss(c:helder.core.input.Cursor):String {
		return switch c {
			case Pointer: "pointer";
			case Text: "text";
			case Crosshair: "crosshair";
			case Move: "move";
			case NotAllowed: "not-allowed";
			case ResizeEW: "ew-resize";
			case ResizeNS: "ns-resize";
			case Grab: "grab";
			case Grabbing: "grabbing";
			case Default | Auto | _: "default";
		}
	}

	function syncCursor(ps:PageSlot):Void {
		var cur = cursorCss(ps.page.cursor);
		if (cur != ps.lastCursor) {
			ps.lastCursor = cur;
			emit(Protocol.evtCursor(ps.id, cur));
		}
	}

	// ---- Page lifecycle ----

	#if helder.devtools
	final devtoolsTargets = new Map<Int, String>();
	final devtools = new Map<Int, helder.core.dev.Agent.Connection>();
	#end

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
		// (an NSScroller starts NSApplication, whose check-in with the window
		// server Seatbelt shuts: in an app bundle that aborts the process)
		if (Platform.os() == 1 && Platform.apple() < 1 && confinement == "") page.scrollbarArt = new helder.platform.apple.MacScrollbarArt();
		#end
		#if (!helder.os || helder.os == "windows")
		if (Platform.os() == 2) {
			page.scrollbarArt = new helder.platform.windows.WinScrollbarArt();
			page.alwaysShowScrollbars = true;
		}
		#end
		page.browsing = true;
		page.kinetic = Platform.os() == 0 && Platform.target() < 9;
		page.prefs = platformPrefs(js);

		var ps = new PageSlot(pid, page, w, h, s, js, dark, visible, new Resources((url, kind, fresh) -> fetchBytes(pid, url, kind, fresh)));
		page.clipboard = ps.clip = new PageClipboard(text -> emit({t: "copy", pid: pid, text: text}));
		// (made now: what the pointer selects is the document's selection)
		page.document.getSelection();
		#if helder.eval helder.js.dom.Editing.attachKeyboard(page.document); #end
		page.onLink = (url, a) -> {
			// (a script's, run where there are scripts: never an address, which would be searched for)
			if (url.toLowerCase().startsWith("javascript:")) return;
			if (a != null && a.hasAttribute("download")) {
				var dlName = a.getAttribute("download") ?? "";
				emit(Protocol.evtDownload(ps.id, url, dlName, ""));
				return;
			}
			var effTarget = a == null ? "" : ((a.getAttribute("target") ?? "") != "" ? a.getAttribute("target") : (a.ownerDocument?.baseTarget() ?? ""));
			var lowTarget = effTarget.toLowerCase();
			var newTab = a != null && ((ps.lastDownMods & 10) != 0 || lowTarget == "_blank"
				|| (lowTarget != "" && lowTarget != "_self" && lowTarget != "_parent" && lowTarget != "_top"));
			emit(Protocol.evtLink(ps.id, url, newTab, a?.ownerDocument?.url ?? ps.page.document.url));
		};
		pages.set(pid, ps);

		#if helder.devtools
		var targetId = helder.app.ui.PageAgent.addPage(
			page,
			url -> {
				// (the browser's to say where it goes)
				if (useNetProxy) return emit(Protocol.evtLink(ps.id, url));
				ps.nav = 0;
				startLoad(ps, url, false);
			},
			() -> {
				ps.resources.clear();
				startLoad(ps, ps.currentUrl, true);
			},
			() -> capturePage(ps),
			() -> closePage(ps.id)
		);
		devtoolsTargets.set(pid, targetId);
		if (devtoolsPort > 0) emit({t: "devtools", pid: pid, port: devtoolsPort, targetId: targetId});
		#end
	}

	function closePage(pid:Int):Void {
		var ps = pages.get(pid);
		if (ps == null) return;
		pages.remove(pid);
		#if helder.devtools
		devtoolsTargets.remove(pid);
		#end
		cancelLoad(ps);
		#if helder.eval
		if (activeJsPage == ps) {
			Realm.reset(false);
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
		ps.findQuery = "";
		ps.findIndex = -1;
		ps.lastSoftFrame = null;
		FrameView.disposeOwner(ps.page.document);
		MediaController.disposeDocument(ps.page.document);
		ps.page.dispose();
		maybeTrimGpu();
	}

	// ---- Rendering (GPU shared texture ring + SoftCanvas fallback) ----

	function renderTick(due:Bool, now:Float):Bool {
		#if helder.eval
		if (activeJsPage != null) bindPageStorage(activeJsPage);
		#end
		if (due) Clock.tick(now);

		var anyVisible = false;
		var anyActive = false;
		if (FrameView.tickAll()) anyActive = true;

		for (ps in pages) {
			if (!ps.visible) continue;
			anyVisible = true;
			var wantRender = due || ps.lastSentSeq == 0 || ps.blocked;
			// (a frame that fails is that frame's: the loop goes on, the next change tried again)
			var drawn = false;
			if (wantRender) try drawn = renderPage(ps, false, now) catch (e:haxe.Exception) {
				ps.dirty = false;
				emit({t: "err", pid: ps.id, msg: "render: " + e.message + "
" + e.stack.toString()});
			}
			if (drawn) {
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

	// (the canvas under a page is its color-scheme's, not the user's preference: a page that says nothing is a light one)
	static function canvasOf(ps:PageSlot):Color {
		var root = ps.page.document.documentElement, styles = ps.page.view.styles, s = root == null || styles == null ? null : styles.cached(root);
		return Color.rgb(s != null && s.css != null && s.css.dark() ? helder.engine.css.CssScheme.CANVAS : 0xFFFFFF);
	}

	#if !helder.soft
	// (true: there is more to draw)
	function drawInto(texture:Texture, page:Page, pw:Int, ph:Int, scale:Float, bg:Color):Bool {
		var a = bg.a / 255.0, again = false;
		device.frameInto(texture);
		var enc = device.beginFrame();
		if (enc != null) {
			ClearValue.set(pass.colors[0], bg.r / 255.0 * a, bg.g / 255.0 * a, bg.b / 255.0 * a, a);
			renderer.scale = scale;
			renderer.tiles = true;
			renderer.keep = false;
			renderer.background = bg;
			renderer.begin(pw, ph);
			page.paint(renderer);
			renderer.prepare(enc);
			enc.beginPass(pass);
			renderer.end(enc);
			enc.endPass();
			again = renderer.again;
			device.endFrame();
		}
		device.frameInto(null);
		return again;
	}

	// The spare draws once before it is asked: confined, it has no shader cache on disk (one another site's
	// process could write to), and would compile its shaders at a page's first paint
	function warm():Void {
		if (device == null || renderer == null) return;
		var page = Page.html(256, 256, helder.engine.dom.Dom.parse('<body style="background:linear-gradient(red,blue)"><p style="border:1px solid;border-radius:4px;box-shadow:0 1px 4px #0008">a</p><p style="filter:blur(2px)">a</p>'));
		var made = device.createShared(256, 256);
		if (made != null) {
			page.update();
			drawInto(made.texture, page, 256, 256, 1, Color.rgb(0xFFFFFF));
			device.destroyTexture(made.texture);
		}
		page.dispose();
	}
	#end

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
		var bg = canvasOf(ps);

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
				if (drawInto(slot.texture, ps.page, pw, ph, ps.scale, bg)) ps.dirty = true;

				var seq = ++ps.frameSeq;
				ps.lastSentSeq = seq;
				ps.lastSentAt = t;
				var cur = cursorCss(ps.page.cursor);
				ps.lastCursor = cur;
				emit(Protocol.evtFrame(ps.id, seq, pw, ph, ps.scale, slot.handle, (bg : Int), cur, null, Math.round(ps.page.scrollY), Math.round(@:privateAccess ps.page.docHeight)));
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
				var cur = cursorCss(ps.page.cursor);
				ps.lastCursor = cur;
				emit(Protocol.evtFrame(ps.id, seq, bmp.width, bmp.height, ps.scale, null, (bg : Int), cur, path));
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
		var bg = canvasOf(ps);
		soft.scale = ps.scale;
		soft.begin(pw, ph, bg);
		@:privateAccess ps.page.stale = true;
		ps.page.paint(soft);
		@:privateAccess ps.page.stale = true;
		return soft.frame;
	}

	// ---- Navigation & Fast Initial Load (FCP) ----

	static function extractIconUrl(doc:helder.engine.dom.Document, baseUrl:String):String {
		if (doc == null || baseUrl == "" || baseUrl == "about:blank") return "";
		var best = "";
		var bestScore = -1;
		try {
			var links = doc.getElementsByTagName("link");
			for (el in links) {
				var rel = el.getAttribute("rel");
				var href = el.getAttribute("href");
				if (rel == null || href == null) continue;
				href = href.trim();
				if (href == "") continue;
				var tokens = rel.toLowerCase().split(" ");
				var isIcon = false;
				var isApple = false;
				for (t in tokens) {
					var tt = t.trim();
					if (tt == "icon") isIcon = true;
					else if (tt == "apple-touch-icon" || tt == "apple-touch-icon-precomposed") isApple = true;
				}
				if (!isIcon && !isApple) continue;
				var media = el.getAttribute("media");
				if (media != null && !helder.engine.css.CssMedia.text(media).matches(helder.js.dom.Frames.context(doc))) continue;
				var score = isIcon ? 50 : 20;
				var type = el.getAttribute("type");
				var lowType = type != null ? type.toLowerCase() : "";
				var lowHref = href.toLowerCase();
				if (lowType.indexOf("svg") >= 0 || lowHref.endsWith(".svg")) score += 40;
				else if (lowType.indexOf("png") >= 0 || lowHref.endsWith(".png")) score += 30;
				else if (lowHref.endsWith(".ico")) score += 10;
				var sizes = el.getAttribute("sizes");
				if (sizes != null) {
					var s = sizes.toLowerCase().trim();
					if (s == "any") score += 35;
					else {
						var x = s.indexOf("x");
						var px = Std.parseInt(x > 0 ? s.substr(0, x) : s);
						if (px != null && px >= 24 && px <= 64) score += 20;
						else if (px != null && px >= 16) score += 10;
					}
				}
				if (score > bestScore) {
					bestScore = score;
					best = href.startsWith("data:") ? href : helder.engine.css.CssUrl.resolve(baseUrl, href);
				}
			}
		} catch (_:Dynamic) {}
		return best;
	}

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
			ps.found,
			ps.missing,
			ps.scriptsRun,
			ps.scriptErrors,
			els,
			heapMb,
			ps.activeScript,
			ps.loadMs,
			ps.currentIcon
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
		if (ps.loadTask != null) {
			var t = ps.loadTask;
			ps.loadTask = null;
			try t.cancel() catch (_:Dynamic) {}
		}
		while (ps.pendingImages.length > 0) {
			var t = ps.pendingImages.pop();
			try t.cancel() catch (_:Dynamic) {}
		}
		while (ps.frames.length > 0) {
			var t = ps.frames.pop();
			try t.cancel() catch (_:Dynamic) {}
		}
		ps.pendingModules = 0;
		ps.resources.cancel();
	}

	function pruneCache(ps:PageSlot):Void {
		ps.resources.prune(ps.pendingModules > 0);
	}

	function startLoad(ps:PageSlot, url:String, nocache:Bool):Void {
		cancelLoad(ps);
		#if helder.eval
		if (activeJsPage == ps) Realm.reset(false);
		#end
		var gen = ++ps.loadGen;
		ps.uncaught.clear();
		ps.resources.age();
		ps.iframeIds.clear();
		ps.cachedIframes.resize(0);
		ps.iframeDocVer = -1;
		FrameView.disposeOwner(ps.page.document);
		ps.stateElDocVer = -1;
		ps.auxPressedLink = null;
		ps.findQuery = "";
		ps.findIndex = -1;
		ps.lastSoftFrame = null;
		var prevUrl = ps.currentUrl;
		ps.currentUrl = url;
		ps.syncedCookies = "";
		ps.loadMs = 0;
		ps.found = 0;
		ps.missing = 0;
		ps.scriptsRun = 0;
		ps.scriptErrors = 0;
		ps.activeScript = "";
		setStage(ps, "fetch", 0.12);
		ps.loadTask = Async.launch(_ -> {
			try {
				loadAsync(ps, url, gen, nocache, prevUrl);
			} catch (e:CancellationException) {
				// Expected on stop or new navigation
			} catch (e:Dynamic) {
				emit(Protocol.evtErr(ps.id, 'load($url): ${Realm.describe(e)}'));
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

	@:coroutine function loadAsync(ps:PageSlot, url:String, gen:Int, nocache:Bool, prevUrl:String):Void {
		var pageUrl = url.split("#")[0];
		var isViewSource = pageUrl.toLowerCase().startsWith("view-source:");
		var fetchUrl = isViewSource ? pageUrl.substr(12) : pageUrl;
		var fragment = url.indexOf("#") >= 0 ? url.substr(url.indexOf("#") + 1) : null;
		var t0 = haxe.Timer.stamp();

		var html:String;
		var docBase = fetchUrl;
		// (the document's Content Security Policy headers)
		var csp:HeaderList = [];
		var speculative = new Map<String, Bool>();
		if (isViewSource) {
			var raw = try {
				if (!useNetProxy) ps.resources.text(fetchUrl, "Document", nocache) else {
					var b = fetchProxy(ps.id, fetchUrl, "Document", nocache, ps.nav).bytes;
					b == null ? null : Resources.decodeText(b, "Document");
				}
			} catch (_:Dynamic) null;
			if (gen != ps.loadGen) return;
			html = viewSourceHtml(fetchUrl, raw ?? '(Unable to load source for $fetchUrl)', ps.dark);
		} else if (pageUrl == "about:blank") {
			html = '<!doctype html><title>New Tab</title><body style="margin:0;background:${ps.dark ? "#14161a" : "#ffffff"}"></body>';
		} else if (!useNetProxy && (pageUrl.startsWith("http://") || pageUrl.startsWith("https://")) && (nocache || !ps.resources.has(pageUrl))) {
			var preloadStream = new StreamPreload(pageUrl, ps.jsEnabled, (resUrl, kind, _) -> {
				if (gen != ps.loadGen) return;
				if (Resources.inlined(resUrl) || speculative.exists(resUrl)) return;
				if (!nocache && (ps.resources.has(resUrl) || ps.resources.loading(resUrl))) return;
				speculative.set(resUrl, true);
				var t:Task<Void> = null;
				t = Async.launch(_ -> {
					try {
						var b = ps.resources.get(resUrl, kind, nocache);
						if (b != null && kind == "Stylesheet" && gen == ps.loadGen) {
							helder.engine.css.CssSheet.prewarmUrl(resUrl, Resources.decodeText(b, kind));
						}
					} catch (_:Dynamic) {}
					if (t != null) ps.pendingImages.remove(t);
				});
				ps.pendingImages.push(t);
			});
			var htmlTask = Async.launch(_ -> {
				var r = try Async.timeout(15.0, _ -> Remote.stream(pageUrl, "Document", true, (chunk, finalUrl) -> {
					if (gen != ps.loadGen) return;
					preloadStream.setBase(finalUrl);
					preloadStream.push(chunk);
				})) catch (e:CancellationException) {
					if (e is helder.core.async.Async.TimeoutException) null else throw e;
				} catch (_:Dynamic) null;
				if (r != null) {
					ps.resources.put(pageUrl, r.bytes);
					docBase = r.url.split("#")[0];
					csp = r.csp;
					ps.policies.set(pageUrl, csp);
					return Remote.decode(r.bytes, r.charset);
				}
				return null;
			});
			#if helder.eval
			if (ps.jsEnabled) ensureJsBooted();
			#end
			html = htmlTask.await() ?? errorHtml(pageUrl, ps.dark);
		} else if (useNetProxy && ~/^(https?|file):/i.match(pageUrl)) {
			var docReply:Null<NetProxyReply> = null;
			var htmlTask = Async.launch(_ -> {
				// (the headless build's clock where it is, before a timeout is counted from it: JavaScript's boot sets it back)
				#if helder.headless helder.core.async.Time.now = haxe.Timer.stamp() - headlessStart; #end
				var r = try Async.timeout(20.0, _ -> fetchProxy(ps.id, pageUrl, "Document", nocache, ps.nav)) catch (e:CancellationException) {
					if (e is helder.core.async.Async.TimeoutException) null else throw e;
				} catch (_:Dynamic) null;
				docReply = r;
				if (r == null || r.bytes == null || r.ok && isDownloadResponse(r.cd, r.ct)) return null;
				csp = r.csp ?? [];
				ps.resources.put(pageUrl, r.bytes);
				if (r.url != "") {
					var at = r.url.split("#");
					docBase = at[0];
					if (at.length > 1) fragment = at[1];
				}
				return Resources.decodeText(r.bytes, "Document");
			});
			#if helder.eval
			if (ps.jsEnabled) ensureJsBooted();
			#end
			var fetchedHtml = htmlTask.await();
			if (gen != ps.loadGen) return;
			if (docReply?.err == "cancelled") {
				// (another process's page now: this one's stays until it is there)
				ps.currentUrl = prevUrl;
				return;
			}
			if (docReply != null && docReply.ok && isDownloadResponse(docReply.cd, docReply.ct)) {
				var dlUrl = (docReply.url != null && docReply.url != "") ? docReply.url : pageUrl;
				var dlName = parseContentDispositionFilename(docReply.cd);
				ps.currentUrl = prevUrl;
				emit(Protocol.evtDownload(ps.id, dlUrl, dlName, docReply.ct));
				return;
			}
			html = fetchedHtml ?? errorHtml(pageUrl, ps.dark);
		} else {
			var htmlTask = Async.launch(_ -> ps.resources.text(pageUrl, "Document", nocache));
			#if helder.eval
			if (ps.jsEnabled) ensureJsBooted();
			#end
			html = htmlTask.await() ?? errorHtml(pageUrl, ps.dark);
			csp = ps.policies.get(pageUrl) ?? [];
		}
		if (gen != ps.loadGen) return;

		// (a redirect's page is where it led: its links, its cookies, and who it says it is)
		if (!isViewSource && docBase != fetchUrl) ps.currentUrl = url = fragment == null ? docBase : '$docBase#$fragment';
		var base = Preload.base(html, docBase);

		// Phase 1 (FCP critical path): fetch stylesheets in parallel while immediately
		// starting script + modulepreload downloads so they overlap with CSS, parse, and FCP.
		var scriptPrefetchTask:Null<Task<Void>> = null;
		ps.fontFallbackOf.clear();
		ps.queuedFonts.clear();
		var preload = new Preload(ps.fontFallbackOf);
		// (a document with a Content Security Policy: nothing fetched ahead of its checks)
		if (!isViewSource && pageUrl != "about:blank" && csp.length == 0 && !Preload.policied(html)) {
			setStage(ps, "prefetch", 0.35);
			scriptPrefetchTask = prefetchCriticalAsync(ps, html, base, gen, nocache, preload, speculative);
			if (gen != ps.loadGen) return;
			for (u in preload.fonts) {
				if (!ps.resources.has(u)) ps.queuedFonts.set(u, true);
			}
		}

		// Phase 2: Parse & mount DOM, then trigger IMMEDIATE first paint before scripts/images!
		setStage(ps, "parse", 0.65);
		var o:Dynamic = @:privateAccess ps.page.view.options;
		o.url = base;
		o.load = (u:String) -> textCachedOrAsync(ps, u, "Stylesheet", gen);
		o.image = (u:String) -> {
			var bytes = ps.resources.peek(u);
			bytes == null ? null : try helder.web.image.Image.decode(bytes).toBitmap() catch (_:Dynamic) null;
		};
		o.imageLater = (u:String, done:Null<Bitmap>->Void) -> {
			if (u.startsWith("data:")) return null;
			if (ps.resources.has(u)) {
				var bytes = ps.resources.peek(u);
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
				var bytes = try ps.resources.get(u, "Image") catch (_:Dynamic) null;
				if (t != null) ps.pendingImages.remove(t);
				if (imgGen != ps.loadGen) return;
				if (bytes == null) {
					done(null);
					return;
				}
				var started = helder.engine.ui.box.ImageDecodes.start(bytes, bmp -> {
					if (imgGen == ps.loadGen) {
						if (ps.stage == "idle") ps.resources.drop(u);
						done(bmp);
						if (bmp != null) Mount.relayout(ps.page);
						dispatchImageEvent(ps, u, bmp != null ? "load" : "error");
						ps.dirty = true;
						wake();
					}
				});
				if (started == null) {
					if (imgGen == ps.loadGen && ps.stage == "idle") ps.resources.drop(u);
					done(null);
				}
			});
			ps.pendingImages.push(t);
			return holder;
		};
		o.font = (u:String) -> {
			if (FontUrl.skipped(u)) return null;
			if (ps.resources.has(u)) return ps.resources.peek(u);
			var preferred = ps.fontFallbackOf.get(u);
			if (preferred != null && !(ps.resources.has(preferred) && ps.resources.peek(preferred) == null)) {
				return null;
			}
			if (ps.queuedFonts.exists(u)) return null;
			return getCachedOrAsync(ps, u, "Font", gen);
		};

		var parsed:Null<helder.engine.dom.Document> = helder.engine.dom.Dom.parse(html, null, true, ps.jsEnabled);
		html = "";
		if (gen != ps.loadGen) return;
		if (ps.page.prefs?.scripting != ps.jsEnabled) ps.page.prefs = platformPrefs(ps.jsEnabled);
		// (its policies before its content is there; its meta elements' as checks reach them)
		Policies.deliver(ps.page.document, docBase, isViewSource ? [] : csp);
		Policies.mount(ps.page.document, () -> Mount.swap(ps.page, parsed, url));
		Policies.parsed(ps.page.document);
		ps.findQuery = "";
		ps.findIndex = -1;
		seedCookies(ps);
		// (what was parsed is in the page's document now)
		parsed = null;
		var title = ps.page.document.title;
		var iconUrl = extractIconUrl(ps.page.document, url);
		ps.currentTitle = title != null && title != "" ? title : (pageUrl == "about:blank" ? "New Tab" : pageUrl);
		ps.currentIcon = iconUrl;
		ps.hasDocument = true;
		ps.dirty = true;

		#if helder.devtools
		helder.app.ui.PageAgent.pageNavigated(ps.page, url, ps.currentTitle);
		#end

		// Immediate First Contentful Paint as soon as HTML + CSS are mounted!
		if (ps.visible) renderPage(ps, true);
		if (ps.jsEnabled && !isViewSource && pageUrl != "about:blank") setStage(ps, "scripts", 0.8);
		emitState(ps);
		Async.yield();
		if (gen != ps.loadGen) return;

		// Phase 3: fonts in the background, there as they come (a script that measures text finds its size), then the scripts
		if (pageUrl != "about:blank" && preload.fonts.length > 0) {
			var fontGen = gen;
			var ft:Task<Void> = null;
			ft = Async.launch(_ -> {
				try {
					prefetchBatchAsync(ps, preload.fonts, "Font", fontGen, nocache);
					if (fontGen == ps.loadGen) {
						ps.queuedFonts.clear();
						Mount.fonts(ps.page);
						ps.dirty = true;
						wake();
					}
				} catch (_:Dynamic) {
					if (fontGen == ps.loadGen) ps.queuedFonts.clear();
				}
				if (ft != null) ps.pendingImages.remove(ft);
			});
			ps.pendingImages.push(ft);
		}

		if (scriptPrefetchTask != null) {
			try scriptPrefetchTask.await() catch (e:CancellationException) {
				ps.pendingImages.remove(scriptPrefetchTask);
				throw e;
			} catch (_:Dynamic) {}
			ps.pendingImages.remove(scriptPrefetchTask);
			if (gen != ps.loadGen) return;
		}
		#if helder.eval
		// (a CSP sandbox without allow-scripts: HTML's sandboxed scripts browsing context flag)
		var sandbox = ps.page.document.csp?.sandbox();
		if (ps.jsEnabled && !isViewSource && pageUrl != "about:blank" && (sandbox == null || sandbox.contains("allow-scripts"))) {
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
		var count = ps.resources.count();
		ps.found = count.there;
		ps.missing = count.missing;
		ps.resources.settle();
		// NetworkService already caches resources in the browser process; drop raw
		// HTML/image/JS bytes from the content process after load to cut RAM usage
		// (keep .js only while background dynamic import() / module prefetch tasks are active).
		pruneCache(ps);
		ps.stage = "idle";
		MediaController.scanDocument(ps.page.document);
		if (ps.visible && (ps.dirty || ps.page.needsFrame || ps.page.mutated())) {
			renderPage(ps, false);
		}
		wake();
		emitState(ps);
	}

	// Parallel stylesheet + @import wave fetcher; starts script/modulepreload downloads immediately
	// in parallel with CSS waves so they overlap with stylesheets, DOM parsing, and FCP.
	@:coroutine function prefetchCriticalAsync(ps:PageSlot, html:String, base:String, gen:Int, nocache:Bool, preload:Preload, ?speculative:Map<String, Bool>):Null<Task<Void>> {
		preload.html(html, base, ps.jsEnabled);

		var scriptPrefetchTask:Null<Task<Void>> = null;
		if (preload.scripts.length > 0) {
			scriptPrefetchTask = Async.launch(_ -> {
				try {
					prefetchBatchAsync(ps, preload.scripts, "Script", gen, nocache, speculative);
					// Kick off background transitive ES module prefetching right after wave 0
					// (only for actual ES module / modulepreload URLs, never classic scripts).
					#if helder.eval
					if (gen == ps.loadGen && preload.modules.length > 0) {
						ps.pendingModules++;
						var bgTask:Task<Void> = null;
						bgTask = Async.launch(_ -> {
							try prefetchModulesAsync(ps, new ModuleGraph(preload.modules), gen) catch (_:Dynamic) {}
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
			if (totalSheets >= 64 || gen != ps.loadGen) break;
			var batch = preload.sheets(64);
			if (batch.length == 0) break;
			if (totalSheets > 0) {
				yieldToUi();
				if (gen != ps.loadGen) break;
			}
			totalSheets += batch.length;
			var results = Async.all([for (u in batch) Async.launch(_ -> {
				var fresh = nocache && (speculative == null || !speculative.exists(u));
				var css = ps.resources.text(u, "Stylesheet", fresh);
				if (css != null && gen == ps.loadGen) {
					helder.engine.css.CssSheet.prewarmUrl(u, css);
				}
				return css;
			})]);
			if (gen != ps.loadGen) return scriptPrefetchTask;

			for (i => u in batch) if (results[i] != null) preload.css(results[i], u);
		}
		return scriptPrefetchTask;
	}

	@:coroutine function yieldToUi():Void {
		drainCommands();
		Async.yield();
	}

	@:coroutine function prefetchBatchAsync(ps:PageSlot, urls:Array<String>, kind:String, gen:Int, nocache:Bool, ?speculative:Map<String, Bool>):Void {
		var seen = new Map<String, Bool>();
		var todo:Array<String> = [];
		for (u in urls) {
			var fresh = nocache && (speculative == null || !speculative.exists(u));
			if ((fresh || !ps.resources.has(u)) && !seen.exists(u) && !Resources.inlined(u)) {
				seen.set(u, true);
				todo.push(u);
			}
		}
		while (todo.length > 0) {
			if (gen != ps.loadGen) return;
			var batch = todo.splice(0, 64);
			Async.all([for (u in batch) Async.launch(_ -> ps.resources.get(u, kind, nocache && (speculative == null || !speculative.exists(u))))]);
			if (gen != ps.loadGen) return;
			if (todo.length > 0) yieldToUi();
		}
	}

	// ---- JS execution (#if helder.eval) ----

	#if helder.eval
	function ensureJsBooted():Void {
		Realm.boot(0, () -> {
			Realm.cookies((doc, cookie) -> {
				if (activeJsPage != null && activeJsPage.page.document == doc) emit(Protocol.evtCookieSet(activeJsPage.id, activeJsPage.currentUrl, cookie));
			});
			Realm.imports(importLater);
			helder.js.dom.Dom.uncaught = line -> {
				var ps = activeJsPage;
				if (ps == null || ps.uncaught.exists(line) || Lambda.count(ps.uncaught) >= 20) return;
				ps.uncaught.set(line, true);
				emit(Protocol.evtErr(ps.id, line));
			};
			helder.js.eval.Scripts.linked = linkLater;
			helder.js.dom.Images.later = imageLater;
			WindowScript.install(url -> if (activeJsPage != null) emit(Protocol.evtLink(activeJsPage.id, url, true)));
		});
	}

	// A dynamic import()'s module and its static deps fetched in parallel on the event loop
	function importLater(url:String, run:Void->Void, fail:Dynamic->Void):Bool {
		var ps = activeJsPage;
		if (ps == null) return false;
		var gen = ps.loadGen;
		ps.pendingModules++;
		var task:Task<Void> = null;
		task = Async.launch(_ -> {
			try {
				var doc = helder.js.dom.Dom.here() ?? ps.page.document;
				prefetchModulesAsync(ps, new ModuleGraph([url], u -> helder.engine.dom.Policies.quiet(doc, "script", u)), gen);
				if (gen != ps.loadGen) return;
				run();
				ps.dirty = true;
				wake();
			} catch (e:Dynamic) {
				fail(e);
			}
			if (task != null) ps.pendingImages.remove(task);
			if (gen == ps.loadGen) {
				if (ps.pendingModules > 0) ps.pendingModules--;
				if (ps.pendingModules == 0 && ps.stage == "idle") pruneCache(ps);
			}
		});
		ps.pendingImages.push(task);
		return true;
	}

	function linkLater(el:Element, url:String, kind:String):Void {
		var ps = activeJsPage;
		if (ps == null) return;
		var gen = ps.loadGen;
		var task:Task<Void> = null;
		task = Async.launch(_ -> {
			var there = Resources.inlined(url);
			if (!there) {
				var late = !ps.resources.has(url);
				there = (try ps.resources.get(url, kind) catch (_:Dynamic) null) != null;
				// (its rules count when its listeners measure)
				if (late && there && kind == "Stylesheet" && gen == ps.loadGen) ps.page.document.bumpSheets();
			}
			if (task != null) ps.pendingImages.remove(task);
			if (gen != ps.loadGen) return;
			el.dispatchEvent(new helder.engine.dom.Event(there ? "load" : "error"));
			ps.dirty = true;
			wake();
		});
		ps.pendingImages.push(task);
	}

	// a script's new Image()'s file
	function imageLater(url:String, done:Null<Bytes>->Void):Void {
		var ps = activeJsPage;
		if (ps == null) return;
		var gen = ps.loadGen;
		var task:Task<Void> = null;
		task = Async.launch(_ -> {
			var b = try ps.resources.get(url, "Image") catch (_:Dynamic) null;
			if (task != null) ps.pendingImages.remove(task);
			if (gen != ps.loadGen) return;
			done(b);
			ps.dirty = true;
			wake();
		});
		ps.pendingImages.push(task);
	}

	// An iframe's page, then its sheets and scripts, all there when its document is made (blank where it
	// isn't there, or led to another origin)
	function frameLater(url:String, done:(String, HeaderList) -> Void):Void {
		var ps = activeJsPage;
		if (ps == null) return;
		var gen = ps.loadGen;
		ps.pendingModules++;
		var task:Task<Void> = null;
		task = Async.launch(_ -> {
			var html = "", csp:HeaderList = [];
			try {
				var at = url.split("#")[0], page = frameSource(ps, at);
				if (gen == ps.loadGen && page != null && Url.parse(page.url)?.origin() == Url.parse(at)?.origin()) {
					html = page.html;
					csp = page.csp;
					// (a frame with a Content Security Policy: nothing fetched ahead of its checks)
					if (csp.length == 0 && !Preload.policied(html)) {
						var preload = new Preload(ps.fontFallbackOf);
						var scripts = prefetchCriticalAsync(ps, html, Preload.base(html, at), gen, false, preload);
						if (scripts != null) {
							scripts.await();
							ps.pendingImages.remove(scripts);
						}
						if (preload.modules.length > 0) prefetchModulesAsync(ps, new ModuleGraph(preload.modules), gen);
					}
				}
			} catch (e:CancellationException) {
				if (!(e is helder.core.async.Async.TimeoutException)) throw e;
			} catch (_:Dynamic) {}
			ps.frames.remove(task);
			if (gen != ps.loadGen) return;
			try done(html, csp) catch (e:Dynamic) helder.js.dom.Dom.report(e);
			if (ps.pendingModules > 0) ps.pendingModules--;
			if (ps.pendingModules == 0 && ps.stage == "idle") pruneCache(ps);
			ps.dirty = true;
			wake();
		});
		ps.frames.push(task);
	}

	@:coroutine function frameSource(ps:PageSlot, url:String):Null<{html:String, url:String, csp:HeaderList}> {
		if (useNetProxy) {
			var r = Async.timeout(20.0, _ -> fetchProxy(ps.id, url, "Document", false));
			return r.ok && r.bytes != null && !isDownloadResponse(r.cd, r.ct) ? {html: Resources.decodeText(r.bytes, "Document"), url: r.url == "" ? url : r.url, csp: r.csp ?? []} : null;
		}
		var r = Async.timeout(20.0, _ -> Remote.load(url, "Document", true));
		return r == null ? null : {html: Remote.decode(r.bytes, r.charset), url: r.url, csp: r.csp};
	}

	@:coroutine function scriptsAsync(ps:PageSlot, base:String, gen:Int):Void {
		ps.scriptsRun = 0;
		ps.scriptErrors = 0;
		ensureJsBooted();
		helder.js.eval.Modules.fetch = u -> ps.resources.sync(u, "Script");
		activeJsPage = ps;
		bindPageStorage(ps);
		var doc = ps.page.document;
		helder.js.dom.Dom.adopt(doc);

		var els = Realm.elements(doc);
		var deferred:Array<Element> = [];
		var modules:Array<Element> = [];
		doc.ready("loading");

		@:coroutine function runEl(el:Element) {
			if (gen != ps.loadGen) return;
			var src = el.getAttribute("src");
			var url = src == null ? base + "#inline" : @:privateAccess helder.js.eval.Scripts.resolve(src, base);
			if (!helder.js.eval.Scripts.runs(el, src == null ? null : url, true)) return;
			var code = src == null ? el.textContent ?? "" : (try ps.resources.text(url, "Script") catch (_:Dynamic) null);
			if (gen != ps.loadGen) return;
			if (src != null && code != null && !helder.js.eval.Scripts.intact(el, code)) {
				el.dispatchEvent(new helder.engine.dom.Event("error"));
				return;
			}
			if (code == null || code.trim() == "") {
				if (src != null) el.dispatchEvent(new helder.engine.dom.Event(code == null ? "error" : "load"));
				return;
			}
			ps.scriptsRun++;
			ps.activeScript = url;
			emitState(ps);
			var was = helder.js.dom.Dom.currentScript;
			helder.js.dom.Dom.currentScript = el;
			try helder.js.eval.Eval.script(code, url) catch (e:Dynamic) {
				ps.scriptErrors++;
				helder.js.dom.Dom.report(e);
				emit(Protocol.evtErr(ps.id, 'script($url): ${Realm.describe(e)}'));
			}
			helder.js.dom.Dom.currentScript = was;
			ps.activeScript = "";
			if (src != null) el.dispatchEvent(new helder.engine.dom.Event("load"));
			yieldToUi();
		}

		for (el in els) {
			if (gen != ps.loadGen) return;
			if (el.localName != "script") continue;
			switch Realm.kind(el) {
				case null:
				case ImportMap:
					try helder.js.eval.Modules.importMap(el.textContent ?? "", base) catch (e:Dynamic) {
						ps.scriptErrors++;
						emit(Protocol.evtErr(ps.id, 'importmap: ${Realm.describe(e)}'));
					}
				case Module: modules.push(el);
				case Deferred: deferred.push(el);
				case Classic: runEl(el);
			}
		}
		if (gen != ps.loadGen) return;
		Realm.links(els);
		doc.ready("interactive");
		if (modules.length > 0) {
			var graph = new ModuleGraph(null, u -> helder.engine.dom.Policies.quiet(doc, "script", u));
			graph.scripts(modules, base);
			prefetchModulesAsync(ps, graph, gen);
			if (gen != ps.loadGen) return;
		}
		// (the deferred and the modules, in the document's order)
		var i = -1;
		for (el in els) {
			if (gen != ps.loadGen) return;
			if (deferred.indexOf(el) >= 0) {
				runEl(el);
				continue;
			}
			if (modules.indexOf(el) < 0) continue;
			i++;
			var mUrl = Realm.moduleUrl(el, base, i);
			ps.scriptsRun++;
			ps.activeScript = mUrl;
			emitState(ps);
			try {
				if (el.hasAttribute("src") && helder.engine.dom.Policies.quiet(doc, "script", mUrl)) ps.resources.get(mUrl, "Script");
				if (gen != ps.loadGen) return;
				Realm.module(el, mUrl);
			} catch (e:Dynamic) {
				ps.scriptErrors++;
				helder.js.Inspect.report(e, false);
				emit(Protocol.evtErr(ps.id, 'module($mUrl): ${Realm.describe(e)}'));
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
		// (its frames load first, those in them too: as deep as frames go, one that keeps loading itself not waited for)
		for (_ in 0...16) {
			if (ps.frames.length == 0 || gen != ps.loadGen) break;
			for (t in ps.frames.copy()) try t.await() catch (e:CancellationException) throw e catch (_:Dynamic) {}
		}
		if (gen != ps.loadGen) return;
		ps.activeScript = base + "#load";
		doc.ready("complete");
		helder.js.dom.Dom.window.dispatchEvent(new helder.engine.dom.Event("load"));
		ps.activeScript = "";
		if (ps.scriptsRun > 0) ps.dirty = true;
		#if helder.devtools
		helder.app.ui.PageAgent.pageLoaded(ps.page, ps.page.document.title);
		#end
	}

	// A module graph fetched wave by wave, so that Modules.load() finds each
	// module there and doesn't wait on the network for one at a time
	@:coroutine function prefetchModulesAsync(ps:PageSlot, graph:ModuleGraph, gen:Int):Void {
		var hops = 64;
		while (gen == ps.loadGen) {
			var wave = graph.next();
			if (wave.length == 0) return;
			if (Lambda.exists(wave, u -> !ps.resources.has(u))) {
				if (hops-- == 0) return;
				prefetchBatchAsync(ps, wave, "Script", gen, false);
				Async.yield();
				if (gen != ps.loadGen) return;
			}
			for (u in wave) {
				var b = ps.resources.peek(u);
				if (b != null) graph.scan(b.toString(), u);
			}
		}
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
			if (helder.js.dom.ImageLoad.of(el) == null && src != null && CssUrl.resolve(base, src) == resolvedUrl) {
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
			cd: cmd.cd ?? "",
			url: cmd.url ?? "",
			bytes: bytes,
			err: cmd.err ?? "",
			csp: policy(cmd.csp),
			reply: cmd
		};
		Async.resumeLater(cont, reply, null);
	}

	static function policy(list:Null<Array<Dynamic>>):HeaderList {
		var out:HeaderList = [];
		if (list != null) for (h in list) {
			var pair:Array<Dynamic> = h;
			out.push({name: Std.string(pair[0]), value: Std.string(pair[1])});
		}
		return out;
	}

	// Non-blocking cache lookup used by layout/paint callbacks (o.load / o.font):
	// never nests Async.run() during renderPage(), avoiding multi-second stalls.
	function textCachedOrAsync(ps:PageSlot, url:String, kind:String, gen:Int):Null<String> {
		var b = getCachedOrAsync(ps, url, kind, gen);
		return b == null ? null : Resources.decodeText(b, kind);
	}

	// (fonts come a few at a time: their text laid out again once for those that come together)
	function fontsLater(ps:PageSlot, gen:Int) {
		if (ps.fontsDue) return;
		ps.fontsDue = true;
		Async.launch(_ -> {
			Async.delay(0.06);
			ps.fontsDue = false;
			if (gen == ps.loadGen) {
				Mount.fonts(ps.page);
				FrameView.recascadeOwner(ps.page.document);
				ps.dirty = true;
				wake();
			}
		});
	}

	function getCachedOrAsync(ps:PageSlot, url:String, kind:String, gen:Int):Null<Bytes> {
		if (Resources.inlined(url)) return null;
		if (ps.resources.has(url)) return ps.resources.peek(url);
		var isSvg = url.split("#")[0].split("?")[0].toLowerCase().endsWith(".svg");
		// (an SVG image a preload or a script's Image asked for first: waited for here too, its boxes told by no one else)
		if (ps.inflight.exists(url) || !isSvg && ps.resources.loading(url)) return null;
		ps.inflight.set(url, true);
		var t:Task<Void> = null;
		t = Async.launch(_ -> {
			var b = try ps.resources.get(url, kind) catch (_:Dynamic) null;
			ps.inflight.remove(url);
			if (t != null) ps.pendingImages.remove(t);
			if (gen == ps.loadGen && b != null) {
				if (isSvg) {
					@:privateAccess ps.page.view.svgLoaded(url);
					Mount.relayout(ps.page);
					dispatchImageEvent(ps, url, "load");
				} else if (kind == "Stylesheet") {
					// (its rules put among the others, what they match styled again: not every element of a page that loads
					// its sheets as it is scrolled)
					ps.page.document.bumpSheets();
					ps.page.requestFrame();
					FrameView.recascadeOwner(ps.page.document);
				} else if (kind == "Font") fontsLater(ps, gen);
				ps.dirty = true;
				wake();
			}
		});
		ps.pendingImages.push(t);
		return null;
	}

	// what the page changed, until a copy of its storage has it
	final journal:Array<{n:Int, origin:String, key:Null<String>, value:Null<String>}> = [];
	var lastChange = 0;

	function handleStorage(cmd:Dynamic):Void {
		var ps = pages.get(cmd.pid ?? 0);
		if (ps == null) return;
		var origin:String = cmd.origin, list:Array<Array<String>> = cmd.list, seen:Int = cmd.n;
		ps.origin = origin;
		if (cmd.clear == true) {
			ps.storageScope.clear();
			journal.resize(0);
			#if helder.eval
			IndexedDb.closeAll();
			#end
		}
		while (journal.length > 0 && journal[0].n <= seen) journal.shift();
		var values = [for (p in list) p[0] => p[1]];
		for (c in journal) {
			if (c.origin != origin) continue;
			if (c.key == null) values.clear() else if (c.value == null) values.remove(c.key) else values.set(c.key, c.value);
		}
		if (origin == "") ps.storageScope.remove("localStorage") else ps.storageScope.set("localStorage", Storage.hosted(values, (key, value) -> {
			var n = ++lastChange;
			journal.push({n: n, origin: origin, key: key, value: value});
			if (journal.length > 64) journal.shift();
			emit({t: "storage_set", pid: ps.id, origin: origin, n: n, key: key, text: value});
		}));
		bindPageStorage(ps);
	}

	function bindPageStorage(ps:PageSlot):Void {
		Storage.scope = ps.storageScope;
		#if helder.eval
		IndexedDb.setStorageDir(ps.origin == "" ? null : ps.origin);
		#end
	}

	function handleCookieSync(cmd:Dynamic):Void {
		var ps = pages.get(cmd.pid ?? 0);
		if (ps == null) return;
		ps.syncedCookies = cmd.cookie ?? "";
		if (ps.hasDocument && ps.currentUrl != "about:blank") {
			#if helder.eval
			Realm.seedCookies(ps.page.document, ps.currentUrl, ps.syncedCookies);
			#end
		}
	}

	function seedCookies(ps:PageSlot):Void {
		#if helder.eval
		if (ps.syncedCookies != "") Realm.seedCookies(ps.page.document, ps.currentUrl, ps.syncedCookies);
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
			if ((el.localName == "a" || el.localName == "area") && el.hasAttribute("href")) return el;
			el = el.parentElement;
		}
		return null;
	}

	function handleFormSubmit(form:Element, submitter:Null<Element>):Void {
		var ownerDoc = form.ownerDocument;
		if (ownerDoc == null) return;
		var frameView = FrameView.ofDocument(ownerDoc);
		var ps = pageSlotOf(ownerDoc);
		if (ps == null) return;

		var sent = Submission.of(form, submitter, ownerDoc.baseUrl() != "" ? ownerDoc.baseUrl() : ps.currentUrl);
		if (sent == null) return;
		var from = ownerDoc.url.startsWith("http") ? ownerDoc.url : ps.page.document.url;
		var target = sent.target;
		if (target == "") target = ownerDoc.baseTarget();
		var lowTarget = target.toLowerCase(), url = sent.url;
		var targetView:Null<FrameView> = null;
		if (lowTarget == "" || lowTarget == "_self") {
			targetView = frameView;
		} else if (lowTarget == "_parent") {
			if (frameView != null) targetView = FrameView.ofDocument(frameView.element.ownerDocument);
		} else if (lowTarget != "_top" && lowTarget != "_blank") {
			#if helder.eval
			var named = Iframes.findNamed(target, Iframes.windowOf(ownerDoc));
			if (named != null) targetView = FrameView.byElement.get(named.element);
			#end
		}
		if (targetView == null) {
			var openNew = (lowTarget == "_blank" || (lowTarget != "" && lowTarget != "_self" && lowTarget != "_parent" && lowTarget != "_top")) && sent.body == null;
			emit(Protocol.evtLink(ps.id, url, openNew, from, sent.body, sent.contentType));
			return;
		}
		Async.launch(_ -> {
			var page = try frameAnswer(ps, sent, from) catch (_:Dynamic) null;
			if (page == null || !targetView.element.isConnected) return;
			targetView.loadHtml(page.url, page.html, page.csp);
			ps.dirty = true;
			wake();
		});
	}

	// What a form in a frame is answered: with the site's cookies where it is the page's own origin's, whose
	// scripts read it
	@:coroutine function frameAnswer(ps:PageSlot, sent:Submission, from:String):Null<{html:String, url:String, csp:HeaderList}> {
		var own = SiteStore.originOf(ps.currentUrl);
		if (useNetProxy && SiteStore.originOf(sent.url) == own) {
			if (sent.body == null) {
				// (frameSource is the frames' of scripts: without helder.eval there are none)
				#if helder.eval
				var page = frameSource(ps, sent.url);
				return page != null && SiteStore.originOf(page.url) == own ? page : null;
				#else
				return null;
				#end
			}
			var rid = nextRid++;
			emit({t: "net_req", rid: rid, pid: ps.id, url: sent.url, kind: "Document", nocache: true, from: from, body: Base64.encode(sent.body), ct: sent.contentType});
			var r = reply(rid);
			return r.bytes != null && SiteStore.originOf(r.url) == own ? {html: Resources.decodeText(r.bytes, "Document"), url: r.url, csp: r.csp ?? []} : null;
		}
		if (sent.body == null) {
			var r = Remote.load(sent.url, "Document", true);
			return r == null || useNetProxy && r.bytes.length == 0 ? null : {html: Remote.decode(r.bytes, r.charset), url: r.url, csp: r.csp};
		}
		var r = helder.web.async.http.Client.request(sent.url, {method: "POST", body: sent.body, contentType: sent.contentType, kind: "Document", followRedirects: true});
		var csp:HeaderList = [for (h in r.headerList) if (~/^content-security-policy(-report-only)?$/i.match(h[0])) {name: h[0], value: h[1]}];
		return useNetProxy && r.body.length == 0 ? null : {html: Remote.decode(r.body, null), url: sent.url, csp: csp};
	}

	function fetchMediaAsync(doc:Null<Document>, url:String, done:Null<Bytes>->Void):Void {
		var ps:Null<PageSlot> = null;
		for (slot in pages) {
			if (doc != null && slot.page.document == doc) {
				ps = slot;
				break;
			}
			if (ps == null) ps = slot;
		}
		if (ps == null) {
			done(null);
			return;
		}
		var myGen = ps.loadGen;
		var task:Task<Void> = null;
		task = Async.launch(_ -> {
			var bytes = try ps.resources.get(url, "Media") catch (_:Dynamic) null;
			if (task != null) ps.pendingImages.remove(task);
			if (myGen != ps.loadGen) return;
			ps.resources.drop(url);
			done(bytes);
			wake();
		});
		ps.pendingImages.push(task);
	}

	// ---- Find in page ----

	function handleFind(ps:PageSlot, query:String, dir:Int, clear:Bool):Void {
		var doc = ps.page.document;
		if (clear || query == "" || doc == null) {
			ps.findQuery = "";
			ps.findIndex = -1;
			if (doc != null) {
				try doc.getSelection().removeAllRanges() catch (_:Dynamic) {}
			}
			ps.dirty = true;
			wake();
			emit(Protocol.evtFind(ps.id, 0, 0));
			return;
		}

		var root:Null<helder.engine.dom.Node> = doc.body != null ? doc.body : doc.documentElement;
		var matches:Array<{node:helder.engine.dom.Node, start:Int, end:Int, parent:Null<Element>}> = [];
		if (root != null) {
			collectFindMatches(doc, root, query.toLowerCase(), matches);
		}

		var total = matches.length;
		if (total == 0) {
			ps.findQuery = query;
			ps.findIndex = -1;
			try doc.getSelection().removeAllRanges() catch (_:Dynamic) {}
			ps.dirty = true;
			wake();
			emit(Protocol.evtFind(ps.id, 0, 0));
			return;
		}

		var idx = 0;
		if (query == ps.findQuery && ps.findIndex >= 0) {
			if (dir != 0) {
				idx = ((ps.findIndex + dir) % total + total) % total;
			} else {
				idx = ps.findIndex % total;
			}
		} else {
			idx = dir < 0 ? total - 1 : 0;
		}
		ps.findQuery = query;
		ps.findIndex = idx;

		var m = matches[idx];
		try {
			doc.getSelection().setBaseAndExtent(m.node, m.start, m.node, m.end);
		} catch (_:Dynamic) {}
		if (m.parent != null) {
			try m.parent.scrollIntoView({block: "center", "inline": "nearest"}) catch (_:Dynamic) {}
		}
		ps.dirty = true;
		wake();
		emit(Protocol.evtFind(ps.id, idx + 1, total));
	}

	static function collectFindMatches(doc:Document, node:helder.engine.dom.Node, needle:String,
			out:Array<{node:helder.engine.dom.Node, start:Int, end:Int, parent:Null<Element>}>):Void {
		var nt = node.nodeType;
		if (nt == helder.engine.dom.Node.ELEMENT_NODE) {
			var el:Element = cast node;
			var tag = el.localName;
			if (tag == "script" || tag == "style" || tag == "noscript" || tag == "template" || tag == "head" || tag == "title") {
				return;
			}
			if (el.hasAttribute("hidden")) return;
			if (doc.host != null && !doc.host.rendered(el)) return;
		} else if (nt == helder.engine.dom.Node.TEXT_NODE) {
			var t:helder.engine.dom.Text = cast node;
			var data = t.data;
			if (data != null && data.length >= needle.length) {
				var hay = data.toLowerCase();
				var pos = hay.indexOf(needle, 0);
				while (pos >= 0) {
					var end = pos + needle.length;
					if (end <= data.length) {
						out.push({node: node, start: pos, end: end, parent: node.parentElement});
					}
					pos = hay.indexOf(needle, pos + needle.length);
				}
			}
			return;
		}
		var child = node.firstChild;
		while (child != null) {
			collectFindMatches(doc, child, needle, out);
			child = child.nextSibling;
		}
	}

	// ---- Download response detection ----

	static function isDownloadResponse(cd:String, ct:String):Bool {
		if (isAttachmentDisposition(cd)) return true;
		return isDownloadMime(ct);
	}

	static function isAttachmentDisposition(cd:String):Bool {
		if (cd == null || cd == "") return false;
		return cd.toLowerCase().indexOf("attachment") >= 0;
	}

	static function isDownloadMime(ct:String):Bool {
		if (ct == null || ct == "") return false;
		var semi = ct.indexOf(";");
		var mime = (semi >= 0 ? ct.substr(0, semi) : ct).trim().toLowerCase();
		return switch mime {
			case "application/octet-stream"
				| "application/zip"
				| "application/x-gzip"
				| "application/gzip"
				| "application/x-tar"
				| "application/x-apple-diskimage"
				| "application/x-msdownload"
				| "application/vnd.microsoft.portable-executable"
				| "application/x-7z-compressed"
				| "application/x-rar-compressed":
				true;
			case _:
				false;
		};
	}

	static function parseContentDispositionFilename(cd:String):String {
		if (cd == null || cd == "") return "";
		var starRe = ~/filename\*\s*=\s*(?:[^']*)'[^']*'(?:"([^"]+)"|([^;\s]+))/i;
		if (starRe.match(cd)) {
			var raw = starRe.matched(1);
			if (raw == null || raw == "") raw = starRe.matched(2);
			if (raw != null && raw != "") {
				return try StringTools.urlDecode(raw.trim()) catch (_:Dynamic) raw.trim();
			}
		}
		var quotedRe = ~/filename\s*=\s*"([^"]+)"/i;
		if (quotedRe.match(cd)) {
			var q = quotedRe.matched(1);
			if (q != null && q.trim() != "") return q.trim();
		}
		var plainRe = ~/filename\s*=\s*([^;\s"]+)/i;
		if (plainRe.match(cd)) {
			var p = plainRe.matched(1);
			if (p != null && p.trim() != "") return p.trim();
		}
		return "";
	}

	function firstPageId():Int {
		for (id in pages.keys()) return id;
		return 0;
	}

	@:coroutine function fetchProxy(pid:Int, url:String, kind:String, nocache:Bool, nav:Int = 0):NetProxyReply {
		var rid = nextRid++;
		emit(Protocol.evtNetReq(rid, pid, url, kind, nocache, nav));
		return reply(rid);
	}

	@:coroutine function reply(rid:Int):NetProxyReply {
		return Async.suspendCancellable(cont -> {
			netWaiters.set(rid, cont);
			return _ -> netWaiters.remove(rid);
		});
	}

	@:coroutine function fetchBytes(pid:Int, url:String, kind:String, nocache:Bool):Null<Bytes> {
		if (useNetProxy && !Resources.inlined(url)) {
			var reply = fetchProxy(pid, url, kind, nocache);
			return reply.ok ? reply.bytes : null;
		}
		// Standalone without a browser NetworkService
		return Remote.load(url, kind)?.bytes;
	}

	// ---- Platform media preferences (matching UiWindow.prefs) ----

	static function platformPrefs(scripting:Bool):CssMediaPrefs {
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
			invertedColors: s.invertedColors.peek(),
			scripting: scripting
		};
	}

	static function viewSourceHtml(targetUrl:String, raw:String, dark:Bool):String {
		var escUrl = StringTools.htmlEscape(targetUrl);
		var bg = dark ? "#181a1f" : "#ffffff";
		var fg = dark ? "#e5e7eb" : "#1f2937";
		var gutterBg = dark ? "#1e2128" : "#f6f8fa";
		var gutterFg = dark ? "#6b7280" : "#9ca3af";
		var border = dark ? "#2d323b" : "#e5e7eb";
		var lines = raw.replace("\r\n", "\n").replace("\r", "\n").split("\n");
		var sb = new StringBuf();
		sb.add('<!doctype html><html><head><meta charset="utf-8"><title>view-source:$escUrl</title><style>');
		sb.add('html,body{margin:0;padding:0;background:$bg;color:$fg;font:12.5px/1.55 Consolas,"Cascadia Mono","SF Mono",Menlo,monospace}');
		sb.add('table{border-collapse:collapse;width:100%;table-layout:fixed}');
		sb.add('td.ln{width:52px;padding:0 10px 0 8px;text-align:right;vertical-align:top;user-select:none;background:$gutterBg;color:$gutterFg;border-right:1px solid $border}');
		sb.add('td.code{padding:0 14px;white-space:pre-wrap;word-break:break-word}');
		sb.add('</style></head><body><table><tbody>');
		var maxLines = lines.length > 8000 ? 8000 : lines.length;
		for (i in 0...maxLines) {
			sb.add('<tr><td class="ln">');
			sb.add(Std.string(i + 1));
			sb.add('</td><td class="code">');
			sb.add(StringTools.htmlEscape(lines[i]));
			sb.add('</td></tr>');
		}
		if (lines.length > maxLines) {
			sb.add('<tr><td class="ln">…</td><td class="code">(');
			sb.add(Std.string(lines.length - maxLines));
			sb.add(' more lines truncated)</td></tr>');
		}
		sb.add('</tbody></table></body></html>');
		return sb.toString();
	}

	static function errorHtml(pageUrl:String, dark:Bool = false):String {
		var esc = StringTools.htmlEscape(pageUrl);
		var bg = dark ? "#1e1f22" : "#ededef";
		var fg = dark ? "#f3f4f6" : "#18191d";
		var muted = dark ? "#9ca3af" : "#6b7280";
		var chipBg = dark ? "rgba(255,255,255,0.06)" : "rgba(0,0,0,0.05)";
		var btnBg = dark ? "rgba(255,255,255,0.10)" : "#ffffff";
		var btnBd = dark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.10)";
		return '<!doctype html><title>Could not load</title>'
			+ '<body style="margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;font:14px/1.55 system-ui,-apple-system,sans-serif;color:$fg;background:$bg">'
			+ '<div style="text-align:center;max-width:420px;padding:24px 28px;margin-bottom:48px">'
			+ '<h2 style="margin:0 0 8px;font-size:18px;font-weight:600;letter-spacing:-0.01em">Could not load page</h2>'
			+ '<p style="margin:0 0 20px;color:$muted;word-break:break-all"><code style="background:$chipBg;padding:3px 8px;border-radius:6px;font-size:12.5px">$esc</code></p>'
			+ '<a href="$esc" style="display:inline-block;padding:7px 16px;border-radius:8px;background:$btnBg;border:1px solid $btnBd;color:$fg;text-decoration:none;font-size:13px;font-weight:500">Try again</a>'
			+ '</div></body>';
	}
	#end
}

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
@:hxmc.c @:hxmc.lib("winmm") extern class ContentWinmm {
	static function timeBeginPeriod(ms:Int):Int;
	static function timeEndPeriod(ms:Int):Int;
}
#end

// A page's clipboard: what it copies goes to the browser's process, and it
// reads the system's only as the user pastes (a script that asks reads "")
private class PageClipboard implements helder.engine.ui.ClipboardHost {
	public var text:Null<String> = null;

	final copied:String->Void;

	public function new(copied:String->Void)
		this.copied = copied;

	public function write(text:String)
		copied(text);

	public function read(callback:Null<String>->Void)
		callback(text);
}
