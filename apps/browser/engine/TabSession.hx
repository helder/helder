package engine;

import engine.Protocol.IframeInfo;
import engine.SiteProcess.PageCallbacks;
import helder.core.Bitmap;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.ui.box.ReplacedContent;

using StringTools;

typedef TabSessionOptions = {
	@:optional var width:Float;
	@:optional var height:Float;
	@:optional var scale:Float;
	@:optional var jsEnabled:Bool;
	@:optional var dark:Bool;
	@:optional var hangMs:Int;
}

typedef TabState = {
	var url:String;
	var siteKey:String;
	var topSite:String;
	var siteTrusted:Bool;
	var title:String;
	var iconUrl:String;
	var loading:Bool;
	var progress:Float;
	var stage:String;
	var jsEnabled:Bool;
	var canBack:Bool;
	var canForward:Bool;
	// how the page's process is confined ("": not)
	var sandbox:String;
	var loadMs:Int;
	var resources:Int;
	var missing:Int;
	var scripts:Int;
	var scriptErrors:Int;
	var elements:Int;
	var heapMb:Float;
	var activeScript:String;
	var pid:Int;
	var zoom:Float;
	var findActive:Int;
	var findTotal:Int;
}

@:structInit private class HistoryEntry {
	public var url:String;
	public var frames:Null<Map<String, String>> = null;
}

// TypeScript-facing controller for a single browser tab backed by site-isolated
// GPU SiteProcesses (SitePool) and a zero-copy SurfaceView (ReplacedContent).
@:typescript
class TabSession {
	static var nextTabId = 1;

	@:typescript public var onUpdate:Null<TabState->Void> = null;
	@:typescript public var onCrash:Null<TabCrash->Void> = null;
	@:typescript public var onNewTab:Null<String->Void> = null;

	final id:Int;
	final surface:SurfaceView;
	final devtools:DevtoolsLauncher;
	var relay:Null<DevtoolsRelay> = null;
	// (Ask an agent's link to this tab, DevtoolsRelay's scoped one)
	var fixRelay:Null<DevtoolsRelay> = null;
	// (the page's last uncaught errors, as it reported them: untrusted text)
	final errors:Array<String> = [];

	var hostEl:Null<Element> = null;
	var activeProc:Null<SiteProcess> = null;
	var activePageId:Int = 0;
	var retainedTopSite:String = "";
	var trustListener:Null<String->Bool->Void> = null;

	var pendingProc:Null<SiteProcess> = null;
	var pendingPageId:Int = 0;

	// Out-of-Process Iframes (OOPIFs) hosted in their own site-isolated SiteProcesses
	final iframes = new Map<Int, IframeSlot>();
	var focusedIframe:Int = 0;

	var viewW:Float = 1000;
	var viewH:Float = 700;
	var viewScale:Float = 1.0;
	var zoom:Float = 1.0;
	var jsEnabled:Bool = true;
	var dark:Bool = false;
	var hangMs:Int = 15000;
	var visible:Bool = true;
	var destroying:Bool = false;

	final history:Array<HistoryEntry> = [];
	var historyAt:Int = -1;
	var curUrl:String = "about:blank";
	var curTitle:String = "New Tab";
	var curIcon:String = "";
	var loading:Bool = false;
	var progress:Float = 0.0;
	var stage:String = "idle";
	var loadMs:Int = 0;
	var resources:Int = 0;
	var missing:Int = 0;
	var scripts:Int = 0;
	var scriptErrors:Int = 0;
	var elements:Int = 0;
	var heapMb:Float = 0.0;
	var activeScript:String = "";
	var lastCursor:String = "default";
	var lastCrash:Null<TabCrash> = null;
	var findActive:Int = 0;
	var findTotal:Int = 0;
	var prevUrlBeforeNav:String = "about:blank";

	var lastFrameSeq:Int = 0;
	var ackedFrameSeq:Int = 0;

	// Live resize backpressure: avoid queueing stale resizes while keeping 60Hz live redraw smooth.
	static inline var RESIZE_INTERVAL_S = 1.0 / 60.0;
	var sentResizeW:Float = 0.0;
	var sentResizeH:Float = 0.0;
	var sentResizeS:Float = 0.0;
	var lastResizeAt:Float = 0.0;
	var resizeInFlight:Bool = false;
	var resizeFlushTask:Null<Task<Void>> = null;

	// Suppress hover (pmove) while wheel/trackpad scrolling is active, then flush once settled.
	static inline var SCROLL_HOVER_QUIET_S = 0.14;
	var lastWheelAt:Float = 0.0;
	var pendingMoveX:Float = Math.NaN;
	var pendingMoveY:Float = Math.NaN;
	var scrollSettleTask:Null<Task<Void>> = null;

	var pointerInside:Bool = false;
	var pressedButtons:Int = 0; // bitmask of (1 << btn) where btn: 1=left, 2=middle, 3=right
	var downIframe:Int = 0;
	var lastMoveX:Float = 0.0;
	var lastMoveY:Float = 0.0;

	var listenerDoc:Null<helder.engine.dom.Document> = null;
	var onMove:Null<Event->Void> = null;
	var onDown:Null<Event->Void> = null;
	var onUp:Null<Event->Void> = null;
	var onCancel:Null<Event->Void> = null;
	var onBlur:Null<Event->Void> = null;
	var onLeave:Null<Event->Void> = null;
	var onKeyDown:Null<Event->Void> = null;
	var onKeyUp:Null<Event->Void> = null;
	var onInput:Null<Event->Void> = null;

	@:typescript public function new(?options:TabSessionOptions) {
		id = nextTabId++;
		surface = new SurfaceView();
		devtools = new DevtoolsLauncher();
		if (options != null) {
			if (options.width != null && options.width >= 64) viewW = options.width;
			if (options.height != null && options.height >= 64) viewH = options.height;
			if (options.scale != null && options.scale > 0) viewScale = options.scale;
			if (options.jsEnabled != null) jsEnabled = options.jsEnabled;
			if (options.dark != null) dark = options.dark;
			if (options.hangMs != null && options.hangMs > 0) hangMs = options.hangMs;
		}

		surface.onPaintFrame = () -> {
			if (activeProc != null && activePageId > 0 && lastFrameSeq > ackedFrameSeq) {
				ackedFrameSeq = lastFrameSeq;
				activeProc.send(Protocol.cmdAck(activePageId, ackedFrameSeq));
			}
			for (f in iframes) {
				if (f.lastSeq > f.ackedSeq) {
					f.ackedSeq = f.lastSeq;
					f.proc.send(Protocol.cmdAck(f.pageId, f.ackedSeq));
				}
			}
		};

		surface.onWheelEvent = (x, y, dx, dy, eased, mods, phase, momentum) -> {
			if (destroying) return false;
			lastWheelAt = haxe.Timer.stamp();
			scheduleScrollHoverFlush();
			var hit = surface.hitSubSurface(x, y);
			if (hit != null) {
				var f = iframes.get(hit.fid);
				if (f != null && !f.proc.dead) {
					f.proc.send(Protocol.cmdWheel(f.pageId, hit.x / zoom, hit.y / zoom, dx / zoom, dy / zoom, mods, eased, phase, momentum));
					return true;
				}
			}
			if (activeProc == null || activePageId <= 0) return false;
			activeProc.send(Protocol.cmdWheel(activePageId, x / zoom, y / zoom, dx / zoom, dy / zoom, mods, eased, phase, momentum));
			return true;
		};

		trustListener = (ts, _) -> {
			if (destroying) return;
			if (ts == SiteStore.topSiteOf(curUrl)) notifyUpdate();
		};
		SitePool.shared.onTrustListeners.push(trustListener);
	}

	@:typescript public function state():TabState {
		var ts = SiteStore.topSiteOf(curUrl);
		return {
			url: curUrl,
			siteKey: activeProc != null ? activeProc.siteKey : SiteKey.ofUrl(curUrl),
			topSite: ts,
			siteTrusted: ts != "" && SitePool.shared.isTrusted(ts),
			title: curTitle,
			iconUrl: curIcon,
			loading: loading,
			progress: progress,
			stage: stage,
			jsEnabled: jsEnabled,
			canBack: historyAt > 0,
			canForward: historyAt >= 0 && historyAt < history.length - 1,
			sandbox: activeProc != null ? activeProc.confinement : "",
			loadMs: loadMs,
			resources: resources,
			missing: missing,
			scripts: scripts,
			scriptErrors: scriptErrors,
			elements: elements,
			heapMb: heapMb,
			activeScript: activeScript,
			pid: activeProc != null ? activeProc.pid : 0,
			zoom: zoom,
			findActive: findActive,
			findTotal: findTotal
		};
	}

	@:typescript public function crash():Null<TabCrash>
		return lastCrash;

	@:typescript public function attach(target:Dynamic):Void {
		var el:Null<Element> = target == null ? null : Std.downcast(target, Element);
		if (hostEl == el) {
			if (hostEl != null) {
				if (ReplacedContent.of(hostEl) != surface) ReplacedContent.set(hostEl, surface);
				surface.repaint();
			}
			return;
		}
		detachListeners();
		if (hostEl != null && ReplacedContent.of(hostEl) == surface) {
			ReplacedContent.set(hostEl, null);
		}
		hostEl = el;
		if (hostEl == null) return;
		ReplacedContent.set(hostEl, surface);
		attachListeners(hostEl);
		hostEl.setAttribute("style", 'cursor:$lastCursor');
		measureHost();
		surface.repaint();
	}

	@:typescript public function setVisible(on:Bool):Void {
		if (visible == on) return;
		visible = on;
		if (!on) {
			pointerInside = false;
			if (pressedButtons != 0) releasePressedButtons(pressedButtons, lastMoveX, lastMoveY);
		}
		if (activeProc != null && activePageId > 0) {
			activeProc.send(Protocol.cmdVis(activePageId, on));
		}
		if (pendingProc != null && pendingPageId > 0) {
			pendingProc.send(Protocol.cmdVis(pendingPageId, on));
		}
		for (f in iframes) {
			f.proc.send(Protocol.cmdVis(f.pageId, on));
		}
	}

	inline function pageWidth():Float
		return Math.max(64, viewW / zoom);

	inline function pageHeight():Float
		return Math.max(64, viewH / zoom);

	inline function pageScale():Float
		return viewScale * zoom;

	@:typescript public function getZoom():Float
		return zoom;

	@:typescript public function setZoom(z:Float):Void {
		var clamped = Math.max(0.25, Math.min(4.0, z));
		if (Math.abs(clamped - zoom) < 0.001) return;
		zoom = clamped;
		var pw = pageWidth();
		var ph = pageHeight();
		var ps = pageScale();
		if (activeProc != null && activePageId > 0) {
			activeProc.send(Protocol.cmdResize(activePageId, pw, ph, ps));
		}
		if (pendingProc != null && pendingPageId > 0) {
			pendingProc.send(Protocol.cmdResize(pendingPageId, pw, ph, ps));
		}
		for (f in iframes) {
			f.proc.send(Protocol.cmdResize(f.pageId, Math.max(64, f.w), Math.max(64, f.h), ps));
		}
		notifyUpdate();
	}

	@:typescript public function syncSize(width:Float, height:Float, scale:Float):Void {
		var w = Math.max(64, Math.floor(width));
		var h = Math.max(64, Math.floor(height));
		var s = scale > 0 ? scale : 1.0;
		if (Math.abs(w - viewW) < 1 && Math.abs(h - viewH) < 1 && Math.abs(s - viewScale) < 0.01) return;
		viewW = w;
		viewH = h;
		viewScale = s;
		maybeFlushResize();
	}

	function maybeFlushResize():Void {
		if (destroying) return;
		if (Math.abs(viewW - sentResizeW) < 1 && Math.abs(viewH - sentResizeH) < 1 && Math.abs(viewScale - sentResizeS) < 0.01) return;
		var now = haxe.Timer.stamp();
		if (resizeInFlight && (now - lastResizeAt) < RESIZE_INTERVAL_S) {
			if (resizeFlushTask == null) {
				var wait = Math.max(0.004, RESIZE_INTERVAL_S - (now - lastResizeAt));
				resizeFlushTask = Async.launch(_ -> {
					Async.delay(wait);
					resizeFlushTask = null;
					if (!destroying) maybeFlushResize();
				});
			}
			return;
		}
		if (resizeFlushTask != null) {
			try resizeFlushTask.cancel() catch (_:Dynamic) {}
			resizeFlushTask = null;
		}
		sentResizeW = viewW;
		sentResizeH = viewH;
		sentResizeS = viewScale;
		lastResizeAt = now;
		resizeInFlight = true;
		var pw = pageWidth();
		var ph = pageHeight();
		var ps = pageScale();
		if (activeProc != null && activePageId > 0) {
			activeProc.send(Protocol.cmdResize(activePageId, pw, ph, ps));
		}
		if (pendingProc != null && pendingPageId > 0) {
			pendingProc.send(Protocol.cmdResize(pendingPageId, pw, ph, ps));
		}
	}

	@:typescript public function navigate(raw:String):Void
		follow(raw, {});

	function follow(raw:String, nav:Navigation):Void {
		var url = SiteKey.normalizeAddress(raw);
		if (url == "") return;
		lastCrash = null;
		if (historyAt < 0 || history[historyAt].url != url || history[historyAt].frames != null) {
			history.splice(historyAt + 1, history.length);
			history.push({url: url});
			historyAt = history.length - 1;
		}
		startNavigation(url, nav);
	}

	@:typescript public function reload():Void {
		lastCrash = null;
		findActive = 0;
		findTotal = 0;
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();
		if (activeProc == null || activeProc.dead || activePageId <= 0) {
			startNavigation(curUrl != "" ? curUrl : "about:blank");
		} else {
			activeProc.send(Protocol.cmdReload(activePageId));
		}
	}

	@:typescript public function stop():Void {
		cancelPending();
		if (activeProc != null && activePageId > 0) {
			activeProc.send(Protocol.cmdStop(activePageId));
		}
		loading = false;
		progress = 0;
		stage = "idle";
		notifyUpdate();
	}

	@:typescript public function back():Void {
		if (historyAt <= 0) return;
		var prev = history[historyAt];
		historyAt--;
		lastCrash = null;
		traverseHistory(prev, history[historyAt]);
	}

	@:typescript public function forward():Void {
		if (historyAt < 0 || historyAt >= history.length - 1) return;
		var prev = history[historyAt];
		historyAt++;
		lastCrash = null;
		traverseHistory(prev, history[historyAt]);
	}

	function traverseHistory(prev:HistoryEntry, next:HistoryEntry):Void {
		if (prev != null && next.url == prev.url && activeProc != null && !activeProc.dead && activePageId > 0 && next.frames != null) {
			for (k => u in next.frames) {
				if (prev.frames == null || prev.frames.get(k) != u) {
					activeProc.send(Protocol.cmdFrameNav(activePageId, k, u));
				}
			}
			notifyUpdate();
			return;
		}
		startNavigation(next.url);
	}

	@:typescript public function setJsEnabled(on:Bool):Void {
		jsEnabled = on;
		if (activeProc != null && activePageId > 0) activeProc.send(Protocol.cmdJs(activePageId, on));
		if (pendingProc != null && pendingPageId > 0) pendingProc.send(Protocol.cmdJs(pendingPageId, on));
		notifyUpdate();
	}

	@:typescript public function setDark(on:Bool):Void {
		dark = on;
		if (activeProc != null && activePageId > 0) activeProc.send(Protocol.cmdDark(activePageId, on));
		if (pendingProc != null && pendingPageId > 0) pendingProc.send(Protocol.cmdDark(pendingPageId, on));
	}

	@:typescript public function retry():Void {
		lastCrash = null;
		startNavigation(curUrl != "" ? curUrl : "about:blank");
	}

	@:typescript public function retryWithoutJs():Void {
		jsEnabled = false;
		lastCrash = null;
		startNavigation(curUrl != "" ? curUrl : "about:blank");
	}

	@:typescript public function dismissCrash():Void {
		lastCrash = null;
		notifyUpdate();
	}

	@:typescript public function findInPage(query:String, forward:Bool = true):Void {
		if (destroying) return;
		if (query == null || query == "") {
			clearFind();
			return;
		}
		if (activeProc == null || activeProc.dead || activePageId <= 0) {
			findActive = 0;
			findTotal = 0;
			notifyUpdate();
			return;
		}
		activeProc.send(Protocol.cmdFind(activePageId, query, forward ? 1 : -1, false));
	}

	@:typescript public function clearFind():Void {
		if (destroying) return;
		findActive = 0;
		findTotal = 0;
		if (activeProc != null && !activeProc.dead && activePageId > 0) {
			activeProc.send(Protocol.cmdFind(activePageId, "", 0, true));
		}
		notifyUpdate();
	}

	@:typescript public function openDevtools():Void {
		if (activeProc == null || activeProc.dead || activePageId <= 0) return;
		relay?.close();
		relay = new DevtoolsRelay(activeProc, activePageId);
		devtools.open(relay.address, id);
	}

	@:typescript public function recentErrors():Array<String>
		return errors.copy();

	// a WebSocket URL reaching this tab's page alone, while its content process lives ("" where it doesn't)
	@:typescript public function openFixRelay():String {
		closeFixRelay();
		if (activeProc == null || activeProc.dead || activePageId <= 0) return "";
		fixRelay = new DevtoolsRelay(activeProc, activePageId, true);
		return 'ws://${fixRelay.address}';
	}

	@:typescript public function closeFixRelay():Void {
		fixRelay?.close();
		fixRelay = null;
	}

	// (a page has no clipboard of its own: what it copies is taken while the user acts on it, what it
	// pastes comes with the key that pastes)
	static inline var COPY_WITHIN_S = 5.0;

	var lastActAt = -1.0;

	function acted():Bool
		return lastActAt >= 0 && haxe.Timer.stamp() - lastActAt <= COPY_WITHIN_S;

	function copied(text:String):Void {
		if (destroying || hostEl == null || text == "" || !acted()) return;
		var ui = resolveUiWindow();
		if (ui != null) helder.app.os.Clipboard.write(ui.window, text);
	}

	// the browser's own shortcuts (main.tsx's): a page doesn't see them
	static function ownShortcut(k:KeyboardEvent):Bool {
		var mac = hxmc.Platform.os() == 1;
		if (k.key == "F5" || !mac && k.altKey && k.key == "F4" || k.ctrlKey && k.key == "Tab" || !mac && k.altKey && !k.ctrlKey && (k.key == "ArrowLeft" || k.key == "ArrowRight")) return true;
		if (!(mac ? k.metaKey : k.ctrlKey) || k.key == null) return false;
		var key = k.key.toLowerCase();
		if (key == "i") return mac ? k.altKey : k.shiftKey;
		return key.length == 1 && (mac ? "qfklrtwbd,[].=+-_0" : "fklrtwbd,[].=+-_0").indexOf(key) >= 0;
	}

	function keyTarget():Null<{proc:SiteProcess, page:Int}> {
		var f = focusedIframe > 0 ? iframes.get(focusedIframe) : null;
		if (f != null && !f.proc.dead) return {proc: f.proc, page: f.pageId};
		return activeProc == null || activePageId <= 0 ? null : {proc: activeProc, page: activePageId};
	}

	// (Developer mode and the search engine's name: the page menu's Ask an agent… and Search …)
	var developer = false;
	var searchName = "";

	@:typescript public var onAskAgent:Null<Null<MenuTarget>->Void> = null;
	@:typescript public var onSearch:Null<String->Void> = null;

	@:typescript public function setMenu(developer:Bool, search:String):Void {
		this.developer = developer;
		searchName = search;
	}

	// (the right-click the browser saw, asked of the page it was in: that page's answer alone opens the menu)
	var menuAsk:Null<{proc:SiteProcess, page:Int, at:Float}> = null;

	static inline var MENU_WITHIN_S = 3.0;

	function askMenu(lx:Float, ly:Float):Void {
		menuAsk = null;
		var hit = surface.hitSubSurface(lx, ly);
		var f = hit == null ? null : iframes.get(hit.fid);
		if (hit != null && f != null && !f.proc.dead) {
			menuAsk = {proc: f.proc, page: f.pageId, at: haxe.Timer.stamp()};
			f.proc.send(Protocol.cmdMenu(f.pageId, hit.x / zoom, hit.y / zoom));
		} else if (activeProc != null && !activeProc.dead && activePageId > 0) {
			menuAsk = {proc: activeProc, page: activePageId, at: haxe.Timer.stamp()};
			activeProc.send(Protocol.cmdMenu(activePageId, lx / zoom, ly / zoom));
		} else {
			openPageContextMenu(null, null, 0);
		}
	}

	function answered(proc:SiteProcess, page:Int, target:MenuTarget):Void {
		var ask = menuAsk;
		if (destroying || ask == null || ask.proc != proc || ask.page != page || haxe.Timer.stamp() - ask.at > MENU_WITHIN_S) return;
		menuAsk = null;
		openPageContextMenu(target, proc, page);
	}

	function openPageContextMenu(target:Null<MenuTarget>, proc:Null<SiteProcess>, page:Int):Void {
		var ui = resolveUiWindow();
		if (ui == null) return;
		var win = ui.window;
		var urlSnap = curUrl;
		var hasSource = urlSnap != "" && urlSnap != "about:blank";
		var items = PageMenu.of(target, historyAt > 0, historyAt >= 0 && historyAt < history.length - 1, hasSource, developer, searchName);
		Async.launch(_ -> {
			Async.yield();
			if (destroying) return;
			var pick = ContextMenu.popup(win, [for (i in items) i.label]);
			if (destroying || pick < 0) return;
			// (what the user chose: a copy it makes is theirs)
			lastActAt = haxe.Timer.stamp();
			var live = proc != null && !proc.dead && page > 0;
			switch items[pick].action {
				case "openLink" if (onNewTab != null): onNewTab(target.link);
				case "copyLink": helder.app.os.Clipboard.write(win, target.link);
				case "openImage" if (onNewTab != null): onNewTab(target.src);
				case "copyImage": helder.app.os.Clipboard.write(win, target.src);
				case "saveImage": DownloadManager.start(target.src, null);
				case "search" if (onSearch != null): onSearch(~/\s+/g.replace(target.sel, " ").trim());
				case "cut" | "copy" | "selectAll" if (live): proc.send(Protocol.cmdEdit(page, items[pick].action));
				case "paste" if (live): helder.app.os.Clipboard.read(win, text -> if (!proc.dead) proc.send(Protocol.cmdEdit(page, "paste", text ?? "")));
				case "back": back();
				case "forward": forward();
				case "reload": reload();
				case "source" if (onNewTab != null):
					onNewTab(urlSnap.toLowerCase().startsWith("view-source:") ? urlSnap : "view-source:" + urlSnap);
				case "inspect": openDevtools();
				case "ask" if (developer && onAskAgent != null): onAskAgent(target);
				case _:
			}
		});
	}

	@:typescript public function trustSite():Bool {
		var ts = SiteStore.topSiteOf(curUrl);
		if (ts == "") return false;
		return SitePool.shared.trustSite(ts);
	}

	@:typescript public function forgetSite():Bool {
		var ts = SiteStore.topSiteOf(curUrl);
		if (ts == "") return false;
		return SitePool.shared.forgetSite(ts);
	}

	@:typescript public function clearSiteData():Bool {
		var ts = SiteStore.topSiteOf(curUrl);
		if (ts == "") return false;
		return SitePool.shared.clearSiteData(ts);
	}

	@:typescript public function toggleSiteTrust():Bool {
		var ts = SiteStore.topSiteOf(curUrl);
		if (ts == "") return false;
		if (SitePool.shared.isTrusted(ts)) {
			SitePool.shared.forgetSite(ts);
			return false;
		} else {
			SitePool.shared.trustSite(ts);
			return true;
		}
	}

	@:typescript public function destroy():Void {
		if (destroying) return;
		destroying = true;
		if (trustListener != null) {
			SitePool.shared.onTrustListeners.remove(trustListener);
			trustListener = null;
		}
		if (scrollSettleTask != null) {
			try scrollSettleTask.cancel() catch (_:Dynamic) {}
			scrollSettleTask = null;
		}
		if (resizeFlushTask != null) {
			try resizeFlushTask.cancel() catch (_:Dynamic) {}
			resizeFlushTask = null;
		}
		detachListeners();
		if (hostEl != null && ReplacedContent.of(hostEl) == surface) {
			ReplacedContent.set(hostEl, null);
		}
		hostEl = null;
		devtools.close();
		relay?.close();
		relay = null;
		closeFixRelay();
		clearIframes();
		cancelPending();
		if (activeProc != null && activePageId > 0) {
			SitePool.shared.release(activeProc, activePageId);
		}
		activeProc = null;
		activePageId = 0;
		updateRetainedTopSite("");
		surface.clear();
	}

	function updateRetainedTopSite(nextTopSite:String):Void {
		var ts = nextTopSite != null ? nextTopSite.trim().toLowerCase() : "";
		if (ts == retainedTopSite) return;
		var prev = retainedTopSite;
		retainedTopSite = ts;
		if (ts != "") SitePool.shared.retainTab(ts);
		if (prev != "") SitePool.shared.releaseTab(prev);
	}

	// ---- Site-isolated navigation & atomic process swap ----

	function startNavigation(url:String, ?nav:Navigation) {
		if (nav == null) nav = {};
		prevUrlBeforeNav = curUrl;
		curUrl = url;
		findActive = 0;
		findTotal = 0;
		updateRetainedTopSite(SiteStore.topSiteOf(url));
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();

		var targetSite = SiteKey.ofUrl(url);

		// Same-site navigation in a live process: reuse the existing Page directly
		if (activeProc != null && !activeProc.dead && activePageId > 0 && activeProc.siteKey == targetSite) {
			cancelPending();
			activeProc.navigate(activePageId, url, nav);
			return;
		}

		// Cross-site navigation (or first navigation / recovering from crash):
		// allocate a page in the target SiteProcess and atomically swap on first frame.
		cancelPending();
		var proc = SitePool.shared.acquire(targetSite, hangMs);
		var isFirst = (activeProc == null || activeProc.dead || activePageId <= 0);
		var pageId = 0;

		var cb:PageCallbacks = {
			onFrame: (seq, w, h, s, handle, bg, cursor, file) -> {
				if (destroying) return;
				if (pendingProc == proc && pendingPageId == pageId) {
					promotePending();
				}
				if (activeProc == proc && activePageId == pageId) {
					handleFrame(seq, w, h, s, handle, bg, cursor, file);
				}
			},
			onCopy: text -> if (activeProc == proc && activePageId == pageId) copied(text),
			onMenu: target -> answered(proc, pageId, target),
			onCursor: cursor -> {
				if (destroying) return;
				if (activeProc == proc && activePageId == pageId) {
					applyCursor(cursor);
				}
			},
			onState: msg -> {
				if (destroying) return;
				var isTarget = (pendingProc == proc && pendingPageId == pageId) || (pendingProc == null && activeProc == proc && activePageId == pageId);
				if (!isTarget) return;
				applyState(msg);
				// If a pending cross-site load finishes without emitting a frame (e.g. blank), promote now
				if (pendingProc == proc && pendingPageId == pageId && msg.loading == false) {
					promotePending();
				}
			},
			onSwap: (to, swapped) -> {
				if (destroying) return;
				if (!(pendingProc == proc && pendingPageId == pageId) && !(activeProc == proc && activePageId == pageId)) return;
				var before = prevUrlBeforeNav;
				if (historyAt >= 0 && history[historyAt].url == curUrl) history[historyAt].url = to;
				startNavigation(to, swapped);
				prevUrlBeforeNav = before;
			},
			onLink: (linkUrl, newTab, linkNav) -> {
				if (destroying || linkUrl == "") return;
				if (activeProc == proc && activePageId == pageId) {
					linkNav.user = acted();
					if (newTab && onNewTab != null) onNewTab(linkUrl) else follow(linkUrl, linkNav);
				}
			},
			onFrameNav: (key, url, prev) -> {
				if (destroying || key == "" || url == "") return;
				if (activeProc == proc && activePageId == pageId && historyAt >= 0 && history[historyAt].url == curUrl) {
					var cur = history[historyAt];
					if (cur.frames == null) cur.frames = [key => prev] else if (!cur.frames.exists(key)) cur.frames.set(key, prev);
					var next = new Map<String, String>();
					for (k => v in cur.frames) next.set(k, v);
					next.set(key, url);
					history.splice(historyAt + 1, history.length);
					history.push({url: curUrl, frames: next});
					historyAt = history.length - 1;
					notifyUpdate();
				}
			},
			onFind: (active, total) -> {
				if (destroying) return;
				if (activeProc == proc && activePageId == pageId) {
					findActive = active;
					findTotal = total;
					notifyUpdate();
				}
			},
			onDownload: (dlUrl, filename, _) -> {
				if (destroying || dlUrl == "") return;
				var isPending = (pendingProc == proc && pendingPageId == pageId);
				var isActive = (activeProc == proc && activePageId == pageId);
				if (!isPending && !isActive) return;
				DownloadManager.start(dlUrl, filename != "" ? filename : null);
				if (isPending) {
					cancelPending();
					curUrl = prevUrlBeforeNav;
					updateRetainedTopSite(SiteStore.topSiteOf(curUrl));
					loading = false;
					progress = 0;
					stage = "idle";
					notifyUpdate();
				}
			},
			onIframes: frames -> {
				if (destroying) return;
				if (activeProc == proc && activePageId == pageId) reconcileIframes(frames);
			},
			onErr: msg -> {
				if (destroying || msg == "" || activeProc != proc || activePageId != pageId) return;
				errors.push(msg);
				if (errors.length > 20) errors.shift();
			},
			onCrash: crash -> {
				if (destroying) return;
				if (pendingProc == proc && pendingPageId == pageId) {
					pendingProc = null;
					pendingPageId = 0;
				}
				if (activeProc == proc && activePageId == pageId) {
					activeProc = null;
					activePageId = 0;
				}
				loading = false;
				progress = 0;
				stage = crash.kind == "hang" ? "hung" : "crashed";
				lastCrash = crash;
				notifyUpdate();
				if (onCrash != null) onCrash(crash);
			},
			getUrl: () -> curUrl
		};

		pageId = proc.allocPage(cb, pageWidth(), pageHeight(), pageScale(), jsEnabled, dark, visible);
		if (isFirst) {
			activeProc = proc;
			activePageId = pageId;
			lastFrameSeq = 0;
			ackedFrameSeq = 0;
		} else {
			pendingProc = proc;
			pendingPageId = pageId;
		}
		proc.navigate(pageId, url, nav);
	}

	function promotePending() {
		if (pendingProc == null || pendingPageId <= 0) return;
		clearIframes();
		var oldProc = activeProc;
		var oldPage = activePageId;
		activeProc = pendingProc;
		activePageId = pendingPageId;
		pendingProc = null;
		pendingPageId = 0;
		lastFrameSeq = 0;
		ackedFrameSeq = 0;
		if (oldProc != null && oldPage > 0) {
			SitePool.shared.release(oldProc, oldPage);
		}
		notifyUpdate();
	}

	function cancelPending() {
		if (pendingProc != null && pendingPageId > 0) {
			SitePool.shared.release(pendingProc, pendingPageId);
		}
		pendingProc = null;
		pendingPageId = 0;
	}

	function clearIframes() {
		focusedIframe = 0;
		for (fid in [for (k in iframes.keys()) k]) {
			var f = iframes.get(fid);
			iframes.remove(fid);
			if (f != null) SitePool.shared.release(f.proc, f.pageId);
		}
		surface.clearSubSurfaces();
	}

	function reconcileIframes(frames:Array<IframeInfo>) {
		var seen = new Map<Int, Bool>();
		for (info in frames) {
			if (info == null || info.fid <= 0 || info.url == "") continue;
			seen.set(info.fid, true);
			surface.upsertSubSurface(info.fid, info.x * zoom, info.y * zoom, info.w * zoom, info.h * zoom);
			var existing = iframes.get(info.fid);
			if (existing != null && !existing.proc.dead && (existing.url == info.url || existing.proc.siteKey == SiteKey.ofUrl(info.url))) {
				if (Math.abs(existing.w - info.w) >= 1 || Math.abs(existing.h - info.h) >= 1) {
					existing.w = info.w;
					existing.h = info.h;
					existing.proc.send(Protocol.cmdResize(existing.pageId, Math.max(64, info.w), Math.max(64, info.h), pageScale()));
				}
				if (existing.url != info.url) {
					existing.url = info.url;
					existing.proc.navigate(existing.pageId, info.url, embedded());
				}
				continue;
			}
			if (existing != null) {
				SitePool.shared.release(existing.proc, existing.pageId);
				iframes.remove(info.fid);
			}
			openFrame(info, info.url, embedded());
		}
		for (fid in [for (k in iframes.keys()) k]) {
			if (!seen.exists(fid)) {
				var old = iframes.get(fid);
				iframes.remove(fid);
				if (old != null) SitePool.shared.release(old.proc, old.pageId);
				surface.removeSubSurface(fid);
				if (focusedIframe == fid) focusedIframe = 0;
			}
		}
	}

	function embedded():Navigation
		return {initiator: curUrl, user: false, embedded: true};

	// info.url: its element's; url: where a redirect or a form led it since
	function openFrame(info:IframeInfo, url:String, nav:Navigation) {
		var fProc = SitePool.shared.acquire(SiteKey.ofUrl(url), hangMs, true);
		var fid = info.fid;
		var fPageId = 0;
		function swap(to:String, nav:Navigation) {
			var entry = iframes.get(fid);
			if (destroying || entry == null || entry.proc != fProc || entry.pageId != fPageId) return;
			iframes.remove(fid);
			openFrame({fid: fid, url: entry.url, x: info.x, y: info.y, w: entry.w, h: entry.h}, to, nav);
			SitePool.shared.release(fProc, fPageId);
		}
		var fCb:PageCallbacks = {
			onFrame: (seq, w, h, s, handle, bg, _, file) -> {
				if (destroying) return;
				var entry = iframes.get(fid);
				if (entry == null || entry.proc != fProc || entry.pageId != fPageId) return;
				entry.lastSeq = seq;
				if (handle != null && handle != "" && w > 0 && h > 0) {
					surface.presentSubShared(fid, handle, w, h, viewScale, bg);
				} else if (file != null && file != "" && w > 0 && h > 0 && sys.FileSystem.exists(file)) {
					try {
						var bytes = sys.io.File.getBytes(file);
						try sys.FileSystem.deleteFile(file) catch (_:Dynamic) {}
						if (bytes.length == w * h * 4) surface.presentSubBitmap(fid, new Bitmap(w, h, bytes), viewScale, bg);
					} catch (_:Dynamic) {}
				}
			},
			onCopy: copied,
			onMenu: target -> answered(fProc, fPageId, target),
			onCursor: cursor -> {
				if (destroying) return;
				if (focusedIframe == fid) applyCursor(cursor);
			},
			onState: _ -> {},
			onSwap: swap,
			onLink: (linkUrl, newTab, linkNav) -> {
				if (destroying || linkUrl == "") return;
				linkNav.user = acted();
				if (linkNav.body != null) {
					// (a form's answer stays in its frame: a bank's, in a shop's page)
					linkNav.embedded = true;
					if (SiteKey.ofUrl(linkUrl) == fProc.siteKey) fProc.navigate(fPageId, linkUrl, linkNav) else swap(linkUrl, linkNav);
				} else if (newTab && onNewTab != null) {
					onNewTab(linkUrl);
				} else {
					follow(linkUrl, linkNav);
				}
			},
			onFind: (_, _) -> {},
			onDownload: (dlUrl, filename, _) -> {
				if (!destroying && dlUrl != "") {
					DownloadManager.start(dlUrl, filename != "" ? filename : null);
				}
			},
			onIframes: _ -> {},
			onErr: _ -> {},
			onCrash: _ -> {
				iframes.remove(fid);
				surface.removeSubSurface(fid);
			},
			getUrl: () -> url
		};
		fPageId = fProc.allocPage(fCb, Math.max(64, info.w), Math.max(64, info.h), pageScale(), jsEnabled, dark, visible);
		iframes.set(fid, {proc: fProc, pageId: fPageId, url: info.url, w: info.w, h: info.h, lastSeq: 0, ackedSeq: 0});
		fProc.navigate(fPageId, url, nav);
	}

	static function parseCursor(name:Null<String>):helder.core.input.Cursor {
		if (name == null) return Default;
		return switch name.toLowerCase() {
			case "pointer": Pointer;
			case "text": Text;
			case "crosshair": Crosshair;
			case "move": Move;
			case "not-allowed": NotAllowed;
			case "ew-resize" | "col-resize": ResizeEW;
			case "ns-resize" | "row-resize": ResizeNS;
			case "grab": Grab;
			case "grabbing": Grabbing;
			case "default" | "auto" | _: Default;
		}
	}

	function resolveUiWindow():Null<helder.app.ui.UiWindow> {
		if (hostEl == null) return null;
		var doc = hostEl.ownerDocument;
		if (doc == null) return null;
		for (w in @:privateAccess helder.app.ui.UiWindow.windows) {
			if (w.document == doc) return w;
		}
		return null;
	}

	function applyCursor(raw:String) {
		var c = parseCursor(raw);
		var css:String = cast c;
		if (css != lastCursor) {
			lastCursor = css;
			if (hostEl != null) hostEl.setAttribute("style", 'cursor:$css');
		}
		if (pointerInside) {
			var ui = resolveUiWindow();
			if (ui != null) {
				@:privateAccess ui.page.cursor = c;
				ui.window.cursor = c;
			}
		}
	}

	function handleFrame(seq:Int, w:Int, h:Int, s:Float, handle:Null<String>, bg:Int, cursor:String, file:Null<String>) {
		lastFrameSeq = seq;
		resizeInFlight = false;
		var presentScale = viewScale > 0 ? viewScale : (s > 0 ? s : 1.0);
		if (handle != null && handle != "" && w > 0 && h > 0) {
			surface.presentShared(handle, w, h, presentScale, bg);
		} else if (file != null && file != "" && w > 0 && h > 0 && sys.FileSystem.exists(file)) {
			try {
				var bytes = sys.io.File.getBytes(file);
				try sys.FileSystem.deleteFile(file) catch (_:Dynamic) {}
				if (bytes.length == w * h * 4) {
					surface.presentBitmap(new Bitmap(w, h, bytes), presentScale, bg);
				}
			} catch (_:Dynamic) {}
		}
		applyCursor(cursor);
		maybeFlushResize();
	}

	static function hostWithPortOf(url:String):String {
		if (url == null || url == "" || url == "about:blank" || url.startsWith("file://")) return "";
		var scheme = url.indexOf("://");
		if (scheme < 0) return "";
		var rest = url.substr(scheme + 3);
		var cut = rest.length;
		for (ch in ["/", "?", "#"]) {
			var idx = rest.indexOf(ch);
			if (idx >= 0 && idx < cut) cut = idx;
		}
		var h = rest.substr(0, cut).toLowerCase();
		if (h.startsWith("www.")) h = h.substr(4);
		return h;
	}

	function applyState(msg:Dynamic) {
		var hostChanged = false;
		if (msg.url != null && msg.url != "") {
			if (msg.url != curUrl) hostChanged = true;
			// (where a redirect led: what back and forward return to, not a form's action)
			if (historyAt >= 0 && history[historyAt].url == curUrl) history[historyAt].url = msg.url;
			curUrl = msg.url;
			updateRetainedTopSite(SiteStore.topSiteOf(curUrl));
		}
		if (msg.title != null && msg.title != "") curTitle = msg.title;
		var iconChanged = false;
		if (msg.icon != null) {
			var nextIcon:String = Std.string(msg.icon);
			if (nextIcon != curIcon) {
				curIcon = nextIcon;
				iconChanged = true;
			}
		}
		if (hostChanged || iconChanged) {
			var h = hostWithPortOf(curUrl);
			if (h != "") FaviconStore.request(h, curIcon);
		}
		if (msg.stage != null) stage = msg.stage;
		if (msg.progress != null) progress = msg.progress;
		if (msg.loading != null) loading = msg.loading == true;
		if (msg.js != null) jsEnabled = msg.js == true;
		if (msg.loadMs != null) loadMs = msg.loadMs;
		if (msg.res != null) resources = msg.res;
		if (msg.miss != null) missing = msg.miss;
		if (msg.scripts != null) scripts = msg.scripts;
		if (msg.errs != null) scriptErrors = msg.errs;
		if (msg.els != null) elements = msg.els;
		if (msg.heapMb != null) heapMb = msg.heapMb;
		if (msg.script != null) activeScript = msg.script;
		notifyUpdate();
	}

	function notifyUpdate() {
		if (onUpdate != null) onUpdate(state());
	}

	function measureHost() {
		if (hostEl == null) return;
		var host = hostEl.ownerDocument?.host;
		if (host == null) return;
		var rs = host.rects(hostEl);
		if (rs.length == 0) return;
		var r = rs[0];
		var vp = host.viewport();
		if (r[2] >= 64 && r[3] >= 64) syncSize(r[2], r[3], vp.scale);
	}

	function hostOrigin():{x:Float, y:Float} {
		if (hostEl == null) return {x: 0.0, y: 0.0};
		var host = hostEl.ownerDocument?.host;
		if (host == null) return {x: 0.0, y: 0.0};
		var rs = host.rects(hostEl);
		if (rs.length == 0) return {x: 0.0, y: 0.0};
		return {x: rs[0][0], y: rs[0][1]};
	}

	static function eventMods(shift:Bool, ctrl:Bool, alt:Bool, meta:Bool):Int
		return (shift ? 1 : 0) | (ctrl ? 2 : 0) | (alt ? 4 : 0) | (meta ? 8 : 0);

	function sendPointerMoveAt(lx:Float, ly:Float) {
		var hit = surface.hitSubSurface(lx, ly);
		if (hit != null) {
			var f = iframes.get(hit.fid);
			if (f != null && !f.proc.dead) {
				f.proc.send(Protocol.cmdPointerMove(f.pageId, hit.x / zoom, hit.y / zoom));
				return;
			}
		}
		if (activeProc == null || activePageId <= 0) return;
		activeProc.send(Protocol.cmdPointerMove(activePageId, lx / zoom, ly / zoom));
	}

	function scheduleScrollHoverFlush() {
		if (scrollSettleTask != null) return;
		scrollSettleTask = Async.launch(_ -> {
			while (!destroying) {
				var wait = SCROLL_HOVER_QUIET_S - (haxe.Timer.stamp() - lastWheelAt);
				if (wait > 0.005) {
					Async.delay(wait);
					continue;
				}
				break;
			}
			scrollSettleTask = null;
			if (!destroying && !Math.isNaN(pendingMoveX) && !Math.isNaN(pendingMoveY)) {
				var px = pendingMoveX, py = pendingMoveY;
				pendingMoveX = Math.NaN;
				pendingMoveY = Math.NaN;
				sendPointerMoveAt(px, py);
			}
		});
	}

	function releasePressedButtons(mask:Int, lx:Float, ly:Float) {
		var toRelease = pressedButtons & mask;
		if (toRelease == 0) return;
		pressedButtons &= ~toRelease;
		var targetIframe = downIframe;
		if (pressedButtons == 0) downIframe = 0;
		for (btn in [1, 2, 3]) {
			if ((toRelease & (1 << btn)) == 0) continue;
			if (targetIframe > 0) {
				var f = iframes.get(targetIframe);
				if (f != null && !f.proc.dead) {
					var hit = surface.hitSubSurface(lx, ly);
					var fx = (hit != null && hit.fid == targetIframe) ? hit.x : lx;
					var fy = (hit != null && hit.fid == targetIframe) ? hit.y : ly;
					f.proc.send(Protocol.cmdPointerUp(f.pageId, fx / zoom, fy / zoom, btn));
					continue;
				}
			}
			if (activeProc != null && activePageId > 0) {
				activeProc.send(Protocol.cmdPointerUp(activePageId, lx / zoom, ly / zoom, btn));
			}
		}
	}

	function attachListeners(el:Element) {
		listenerDoc = el.ownerDocument;
		onMove = e -> {
			var m:MouseEvent = cast e;
			pointerInside = true;
			var ui = resolveUiWindow();
			if (ui != null) {
				var c = parseCursor(lastCursor);
				@:privateAccess ui.page.cursor = c;
				ui.window.cursor = c;
			}
			var o = hostOrigin();
			var lx = m.clientX - o.x;
			var ly = m.clientY - o.y;
			lastMoveX = lx;
			lastMoveY = ly;
			if (pressedButtons != 0) {
				// Reconcile against OS mouse button state: if a button was released outside the window
				// without delivering pointerup, synthesize cmdPointerUp immediately before moving.
				var osBtns = helder.app.os.Pointers.get(0).buttons;
				var heldMask = ((osBtns & 1) != 0 ? (1 << 1) : 0) | ((osBtns & 4) != 0 ? (1 << 2) : 0) | ((osBtns & 2) != 0 ? (1 << 3) : 0);
				var released = pressedButtons & ~heldMask;
				if (released != 0) releasePressedButtons(released, lx, ly);
			}
			if (lastWheelAt > 0 && haxe.Timer.stamp() - lastWheelAt < SCROLL_HOVER_QUIET_S) {
				pendingMoveX = lx;
				pendingMoveY = ly;
				scheduleScrollHoverFlush();
				return;
			}
			pendingMoveX = Math.NaN;
			pendingMoveY = Math.NaN;
			sendPointerMoveAt(lx, ly);
		};
		onDown = e -> {
			var m:MouseEvent = cast e;
			el.focus();
			lastActAt = haxe.Timer.stamp();
			var o = hostOrigin();
			var lx = m.clientX - o.x;
			var ly = m.clientY - o.y;
			lastMoveX = lx;
			lastMoveY = ly;
			var btn = m.button == 2 ? 3 : m.button == 1 ? 2 : 1;
			var mods = eventMods(m.shiftKey, m.ctrlKey, m.altKey, m.metaKey);
			pressedButtons |= (1 << btn);
			var hit = surface.hitSubSurface(lx, ly);
			if (hit != null) {
				var f = iframes.get(hit.fid);
				if (f != null && !f.proc.dead) {
					focusedIframe = hit.fid;
					downIframe = hit.fid;
					f.proc.send(Protocol.cmdPointerDown(f.pageId, hit.x / zoom, hit.y / zoom, btn, mods));
					return;
				}
			}
			focusedIframe = 0;
			downIframe = 0;
			if (activeProc == null || activePageId <= 0) return;
			activeProc.send(Protocol.cmdPointerDown(activePageId, lx / zoom, ly / zoom, btn, mods));
		};
		onUp = e -> {
			if (pressedButtons == 0) return;
			var m:MouseEvent = cast e;
			var o = hostOrigin();
			var lx = m.clientX - o.x;
			var ly = m.clientY - o.y;
			lastMoveX = lx;
			lastMoveY = ly;
			var btn = m.button == 2 ? 3 : m.button == 1 ? 2 : 1;
			var wasRightDown = (pressedButtons & (1 << 3)) != 0;
			lastActAt = haxe.Timer.stamp();
			releasePressedButtons(1 << btn, lx, ly);
			if (btn == 3 && wasRightDown && lastCrash == null && lx >= 0 && ly >= 0 && lx <= viewW && ly <= viewH) {
				askMenu(lx, ly);
			}
		};
		onCancel = e -> {
			if (pressedButtons == 0) return;
			releasePressedButtons(pressedButtons, lastMoveX, lastMoveY);
		};
		onBlur = _ -> {
			if (pressedButtons != 0) releasePressedButtons(pressedButtons, lastMoveX, lastMoveY);
		};
		onLeave = _ -> {
			pointerInside = false;
		};
		onKeyDown = e -> {
			var k:KeyboardEvent = cast e;
			var t = keyTarget();
			if (t == null) return;
			// (AltGr, Windows' Ctrl+Alt: a character's, no command)
			var typed = k.ctrlKey && k.altKey;
			if (!typed && ownShortcut(k)) return;
			lastActAt = haxe.Timer.stamp();
			var mods = typed ? eventMods(k.shiftKey, false, false, k.metaKey) : eventMods(k.shiftKey, k.ctrlKey, k.altKey, k.metaKey);
			var command = !typed && (k.ctrlKey || k.metaKey);
			if (command && k.key != null && k.key.toLowerCase() == "v") {
				var ui = resolveUiWindow();
				if (ui != null) helder.app.os.Clipboard.read(ui.window, text -> t.proc.send(Protocol.cmdKeyDown(t.page, k.key, k.code, mods, text)));
				e.preventDefault();
				return;
			}
			t.proc.send(Protocol.cmdKeyDown(t.page, k.key, k.code, mods));
			// (macOS: no text without a text field of the window's own)
			if (hxmc.Platform.os() == 1 && k.key != null && k.key.length == 1 && !k.altKey && !command) t.proc.send(Protocol.cmdText(t.page, k.key));
			if (command) e.preventDefault();
		};
		// (what the keyboard's layout makes of the keys: digits on AZERTY, AltGr's, an accent and its letter)
		onInput = e -> {
			var text = (cast e : helder.engine.dom.InputEvent).data, t = keyTarget();
			if (hxmc.Platform.os() == 1 || (cast e : helder.engine.dom.InputEvent).inputType != "insertText" || t == null || text == null || text == ""
				|| text.charCodeAt(0) < 32 || text.charCodeAt(0) == 127) return;
			t.proc.send(Protocol.cmdText(t.page, text));
		};
		onKeyUp = e -> {
			var k:KeyboardEvent = cast e;
			var t = keyTarget();
			if (t != null && !ownShortcut(k)) t.proc.send(Protocol.cmdKeyUp(t.page, k.key, k.code, eventMods(k.shiftKey, k.ctrlKey, k.altKey, k.metaKey)));
		};
		el.addEventListener("beforeinput", onInput);
		el.addEventListener("pointermove", onMove);
		el.addEventListener("pointerdown", onDown);
		el.addEventListener("pointerleave", onLeave);
		el.addEventListener("blur", onBlur);
		el.addEventListener("keydown", onKeyDown);
		el.addEventListener("keyup", onKeyUp);
		if (listenerDoc != null) {
			listenerDoc.addEventListener("pointerup", onUp, true);
			listenerDoc.addEventListener("pointercancel", onCancel, true);
		} else {
			el.addEventListener("pointerup", onUp);
			el.addEventListener("pointercancel", onCancel);
		}
	}

	function detachListeners() {
		pointerInside = false;
		if (pressedButtons != 0) releasePressedButtons(pressedButtons, lastMoveX, lastMoveY);
		if (hostEl != null) {
			if (onMove != null) hostEl.removeEventListener("pointermove", onMove);
			if (onDown != null) hostEl.removeEventListener("pointerdown", onDown);
			if (onLeave != null) hostEl.removeEventListener("pointerleave", onLeave);
			if (onBlur != null) hostEl.removeEventListener("blur", onBlur);
			if (onKeyDown != null) hostEl.removeEventListener("keydown", onKeyDown);
			if (onKeyUp != null) hostEl.removeEventListener("keyup", onKeyUp);
			if (onInput != null) hostEl.removeEventListener("beforeinput", onInput);
			if (listenerDoc == null) {
				if (onUp != null) hostEl.removeEventListener("pointerup", onUp);
				if (onCancel != null) hostEl.removeEventListener("pointercancel", onCancel);
			}
		}
		if (listenerDoc != null) {
			if (onUp != null) listenerDoc.removeEventListener("pointerup", onUp, true);
			if (onCancel != null) listenerDoc.removeEventListener("pointercancel", onCancel, true);
			listenerDoc = null;
		}
		onMove = onDown = onUp = onCancel = onBlur = onLeave = onKeyDown = onKeyUp = onInput = null;
	}

	// ---- Process-level entrypoints ----

	@:typescript public static function setSandboxEnabled(on:Bool):Void {
		SitePool.shared.sandboxEnabled = on;
	}

	@:typescript public static function listTrustedSites():Array<String> {
		return SitePool.shared.listTrusted();
	}

	@:typescript public static function forgetTrustedSite(topSite:String):Bool {
		return SitePool.shared.forgetSite(topSite);
	}

	@:typescript public static function clearSiteDataFor(topSite:String):Bool {
		return SitePool.shared.clearSiteData(topSite);
	}

	@:typescript public static function siteDataSizeBytes(topSite:String):Int {
		return SitePool.shared.siteDataSizeBytes(topSite);
	}

	@:typescript public static function setClearOnClose(on:Bool):Void {
		SitePool.shared.setClearOnClose(on);
	}

	@:typescript public static function getClearOnClose():Bool {
		return SitePool.shared.getClearOnClose();
	}

	@:typescript public static function onTrustChange(cb:String->Bool->Void):Void {
		SitePool.shared.onTrustListeners.push(cb);
	}

	@:typescript public static function systemDark():Bool {
		return helder.web.Preferences.dark.peek();
	}

	@:typescript public static function onSystemDarkChange(cb:Bool->Void):Void {
		helder.web.Preferences.changed.push(() -> cb(helder.web.Preferences.dark.peek()));
	}

	@:typescript public static function setWindowDark(on:Bool):Void {
		#if (target.name == "hxmc")
		@:privateAccess for (w in helder.app.ui.UiWindow.windows) {
			w.window.dark = w.page.dark = on;
		}
		#end
	}

	// the window's background: clear on macOS and Windows, for what useBackdrop puts behind it
	@:typescript public static function windowBackground():helder.core.Color {
		var os = hxmc.Platform.os();
		return (os == 1 || os == 2) && !BuildInfo.isHeadless() ? 0 : 0xFFFFFFFF;
	}

	// Native glass/vibrancy behind the first window (macOS NSVisualEffectView/NSGlassEffectView,
	// Windows 11 Acrylic/Mica; HELDER_BACKDROP: blur, mica, glass, sidebar, none)
	@:typescript public static function useBackdrop():Bool {
		#if (target.name == "hxmc" && !helder.headless)
		var os = hxmc.Platform.os();
		if ((os != 1 && os != 2) || BuildInfo.isHeadless()) return false;
		var ui = @:privateAccess helder.app.ui.UiWindow.windows[0], w = ui.window;
		// (the canvas under the document clear too, not white)
		@:privateAccess ui.page.options.background = 0;
		switch Sys.getEnv("HELDER_BACKDROP") {
			case "none":
			case "mica": w.backdrop = Mica;
			case "glass": w.backdrop = Glass;
			case "sidebar": w.backdrop = Sidebar;
			case _: w.backdrop = Blur;
		}
		return w.backdrop != None;
		#else
		return false;
		#end
	}

	@:typescript public static function warmSpare():Void {
		SitePool.shared.warmSpare();
	}

	@:typescript public static function shutdownAll():Void {
		SitePool.shared.shutdownAll();
	}

	@:typescript public static function runContentProcessIfAsked():Bool {
		var isContent = false;
		var useNetProxy = true;
		var sandbox = true;
		var frameDir = "";
		var check = "";
		for (a in Sys.args()) {
			if (a == SiteProcess.CONTENT_FLAG) isContent = true;
			else if (a == "--no-net-proxy") useNetProxy = false;
			else if (a == "--no-sandbox") sandbox = false;
			else if (a.startsWith("--helder-sandbox-check=")) check = a.substr("--helder-sandbox-check=".length);
			else if (a.startsWith("--frame-dir=")) frameDir = a.substr("--frame-dir=".length);
		}
		if (!isContent) return false;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		ContentProcess.start(frameDir, useNetProxy, sandbox && useNetProxy, check);
		Sys.exit(0);
		#end
		return true;
	}
}

@:structInit
private class IframeSlot {
	public var proc:SiteProcess;
	public var pageId:Int;
	public var url:String;
	public var w:Float;
	public var h:Float;
	public var lastSeq:Int;
	public var ackedSeq:Int;
}
