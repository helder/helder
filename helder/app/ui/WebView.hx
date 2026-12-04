package helder.app.ui;

import haxe.Json;
import haxe.io.Bytes;
import haxe.io.Path;
import helder.core.Bitmap;
import helder.core.async.Async;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.core.async.Task;
import helder.engine.dom.Event;
import helder.engine.dom.HTMLCanvasElement;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.WheelEvent;
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import helder.web.async.http.Client;
import helder.web.async.http.WebSocket;
#end

using StringTools;

@:typescript
typedef WebViewOptions = {
	@:optional var jsEnabled:Bool;
	@:optional var hangMs:Int;
	@:optional var reportsDir:String;
	@:optional var width:Float;
	@:optional var height:Float;
	@:optional var scale:Float;
}

@:typescript
typedef WebViewState = {
	var url:String;
	var title:String;
	var loading:Bool;
	var progress:Float;
	var stage:String;
	var jsEnabled:Bool;
	var canBack:Bool;
	var canForward:Bool;
	var devtoolsPort:Int;
	var devtoolsUrl:String;
	var loadMs:Int;
	var resources:Int;
	var missing:Int;
	var scripts:Int;
	var scriptErrors:Int;
	var elements:Int;
	var heapMb:Float;
	var activeScript:String;
	var pid:Int;
}

@:typescript
typedef WebViewCrash = {
	var kind:String;
	var badge:String;
	var title:String;
	var reason:String;
	var url:String;
	var stage:String;
	var script:String;
	var reportPath:String;
}

// A process-separated web content view: renders web pages (HTML, CSS, JS,
// DevTools) in an isolated child process of the same executable and presents
// frames onto an HTMLCanvasElement in the parent UI process. Hangs and crashes
// stay contained in the child process, produce a .txt diagnostic report, and
// surface a structured WebViewCrash to the parent UI.
@:typescript
class WebView {
	static inline var CONTENT_FLAG = "--helder-web-content";
	static var nextId = 1;

	@:typescript public var onUpdate:Null<WebViewState->Void> = null;
	@:typescript public var onCrash:Null<WebViewCrash->Void> = null;

	final id:Int;
	final hangMs:Int;
	final reportsDir:String;
	var frameDir:String = "";
	var jsEnabled:Bool;
	var dark = false;

	var canvas:Null<HTMLCanvasElement> = null;
	var lastBitmap:Null<Bitmap> = null;
	var lastCursor = "default";
	var viewW = 1000.0;
	var viewH = 700.0;
	var viewScale = 1.0;

	var proc:Null<Process> = null;
	var devtoolsProc:Null<Process> = null;
	var devtoolsProfileDir:String = "";
	var writeQueue:Array<String> = [];
	var writing = false;
	var watchdogTask:Null<Task<Void>> = null;
	var destroying = false;
	var restarting = false;
	var childGen = 0;

	var curUrl = "about:blank";
	var curTitle = "New Tab";
	var loading = false;
	var progress = 0.0;
	var stage = "idle";
	var devtoolsPort = 0;
	var devtoolsTarget = "";
	var loadMs = 0;
	var resources = 0;
	var missing = 0;
	var scripts = 0;
	var scriptErrors = 0;
	var elements = 0;
	var heapMb = 0.0;
	var activeScript = "";

	final history:Array<String> = [];
	var historyAt = -1;

	var lastHeartbeat = 0.0;
	var lastCrash:Null<WebViewCrash> = null;
	final recentErrors:Array<String> = [];
	final recentStderr:Array<String> = [];

	// DOM listeners attached to the current canvas (removed on detach/reattach)
	var onMove:Null<Event->Void> = null;
	var onDown:Null<Event->Void> = null;
	var onUp:Null<Event->Void> = null;
	var onWheel:Null<Event->Void> = null;
	var onKeyDown:Null<Event->Void> = null;
	var onKeyUp:Null<Event->Void> = null;
	#if hxmc.dev
	var disposeHook:Null<Void->Void> = null;
	#end

	@:typescript public function new(?options:WebViewOptions) {
		id = nextId++;
		jsEnabled = options?.jsEnabled != false;
		hangMs = options?.hangMs ?? 8000;
		reportsDir = options?.reportsDir ?? defaultReportsDir();
		if (options?.width != null && options.width >= 64) viewW = Math.floor(options.width);
		if (options?.height != null && options.height >= 64) viewH = Math.floor(options.height);
		if (options?.scale != null && options.scale > 0) viewScale = options.scale;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		frameDir = makeFrameDir(id);
		#if hxmc.dev
		disposeHook = helder.core.dev.Hot.onDispose(() -> destroy());
		#end
		spawnChild();
		#end
	}

	@:typescript public function state():WebViewState {
		return {
			url: curUrl,
			title: curTitle,
			loading: loading,
			progress: progress,
			stage: stage,
			jsEnabled: jsEnabled,
			canBack: historyAt > 0,
			canForward: historyAt >= 0 && historyAt < history.length - 1,
			devtoolsPort: devtoolsPort,
			devtoolsUrl: devtoolsInspectorUrl(),
			loadMs: loadMs,
			resources: resources,
			missing: missing,
			scripts: scripts,
			scriptErrors: scriptErrors,
			elements: elements,
			heapMb: heapMb,
			activeScript: activeScript,
			pid: proc != null ? proc.pid : 0
		};
	}

	@:typescript public function crash():Null<WebViewCrash>
		return lastCrash;

	@:typescript public function attach(target:Dynamic):Void {
		var el:Null<HTMLCanvasElement> = target == null ? null : Std.downcast(target, HTMLCanvasElement);
		if (canvas == el) {
			if (canvas != null && lastBitmap != null) canvas.presentBitmap(lastBitmap);
			return;
		}
		detachListeners();
		canvas = el;
		if (canvas == null) return;
		attachListeners(canvas);
		canvas.setAttribute("style", 'cursor:$lastCursor');
		if (lastBitmap != null) canvas.presentBitmap(lastBitmap);
		measureCanvas();
	}

	@:typescript public function syncSize(width:Float, height:Float, scale:Float):Void {
		var w = Math.max(64, Math.floor(width));
		var h = Math.max(64, Math.floor(height));
		var s = scale > 0 ? scale : 1.0;
		if (Math.abs(w - viewW) < 1 && Math.abs(h - viewH) < 1 && Math.abs(s - viewScale) < 0.01) return;
		viewW = w;
		viewH = h;
		viewScale = s;
		send({t: "resize", w: w, h: h, s: s});
	}

	@:typescript public function navigate(raw:String):Void {
		var url = normalizeAddress(raw);
		if (url == "") return;
		lastCrash = null;
		if (historyAt < 0 || history[historyAt] != url) {
			history.splice(historyAt + 1, history.length);
			history.push(url);
			historyAt = history.length - 1;
		}
		curUrl = url;
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();
		ensureChild();
		send({t: "nav", url: url});
	}

	@:typescript public function reload():Void {
		lastCrash = null;
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();
		if (proc == null) {
			ensureChild();
			if (curUrl != "" && curUrl != "about:blank") send({t: "nav", url: curUrl});
		} else {
			send({t: "reload"});
		}
	}

	@:typescript public function stop():Void {
		send({t: "stop"});
		loading = false;
		progress = 0;
		stage = "idle";
		notifyUpdate();
	}

	@:typescript public function back():Void {
		if (historyAt <= 0) return;
		historyAt--;
		var url = history[historyAt];
		lastCrash = null;
		curUrl = url;
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();
		ensureChild();
		send({t: "nav", url: url});
	}

	@:typescript public function forward():Void {
		if (historyAt < 0 || historyAt >= history.length - 1) return;
		historyAt++;
		var url = history[historyAt];
		lastCrash = null;
		curUrl = url;
		loading = true;
		progress = 0.08;
		stage = "fetch";
		notifyUpdate();
		ensureChild();
		send({t: "nav", url: url});
	}

	@:typescript public function setJsEnabled(enabled:Bool):Void {
		if (jsEnabled == enabled) return;
		jsEnabled = enabled;
		notifyUpdate();
		if (proc != null) {
			send({t: "js", on: enabled});
			if (curUrl != "" && curUrl != "about:blank") reload();
		}
	}

	@:typescript public function setDark(on:Bool):Void {
		if (dark == on) return;
		dark = on;
		send({t: "dark", on: on});
	}

	@:typescript public function openDevtools():Bool {
		if (devtoolsPort <= 0) return false;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		var chrome = findChromiumBinary();
		if (chrome != null) {
			launchChromeDevtools(chrome, devtoolsAppUrl());
			return true;
		}
		#end
		var u = devtoolsInspectorUrl();
		if (u == "") return false;
		helder.app.os.Script.openUrl(u);
		return true;
	}

	@:typescript public function dismissCrash():Void {
		if (lastCrash == null) return;
		lastCrash = null;
		notifyUpdate();
	}

	@:typescript public function retry():Void {
		lastCrash = null;
		ensureChild();
		if (curUrl != "" && curUrl != "about:blank") {
			loading = true;
			progress = 0.08;
			stage = "fetch";
			notifyUpdate();
			send({t: "nav", url: curUrl});
		} else {
			notifyUpdate();
		}
	}

	@:typescript public function retryWithoutJs():Void {
		jsEnabled = false;
		retry();
	}

	@:typescript public function destroy():Void {
		if (destroying) return;
		destroying = true;
		#if hxmc.dev
		if (disposeHook != null) {
			var h = disposeHook;
			disposeHook = null;
			h();
		}
		#end
		detachListeners();
		canvas = null;
		stopWatchdog();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		closeDevtools();
		var p = proc;
		proc = null;
		if (p != null) {
			try p.closeStdin() catch (_:Dynamic) {}
			try p.kill() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
		}
		cleanupFrameDir(frameDir);
		#end
	}

	function devtoolsAppUrl():String {
		if (devtoolsPort <= 0) return "";
		var host = '127.0.0.1:$devtoolsPort';
		var tid = devtoolsTarget != "" ? devtoolsTarget : "1";
		return 'devtools://devtools/bundled/devtools_app.html?ws=$host/devtools/page/$tid';
	}

	function devtoolsInspectorUrl():String {
		if (devtoolsPort <= 0) return "";
		var host = '127.0.0.1:$devtoolsPort';
		if (devtoolsTarget != "") return 'http://$host/devtools/inspector.html?ws=$host/devtools/page/$devtoolsTarget';
		return 'http://$host/devtools/inspector.html';
	}

	function notifyUpdate() {
		if (onUpdate != null) onUpdate(state());
	}

	function measureCanvas() {
		if (canvas == null) return;
		var host = canvas.ownerDocument?.host;
		if (host == null) return;
		var rs = host.rects(canvas);
		if (rs.length == 0) return;
		var r = rs[0];
		var vp = host.viewport();
		if (r[2] >= 64 && r[3] >= 64) syncSize(r[2], r[3], vp.scale);
	}

	function canvasOrigin():{x:Float, y:Float} {
		if (canvas == null) return {x: 0.0, y: 0.0};
		var host = canvas.ownerDocument?.host;
		if (host == null) return {x: 0.0, y: 0.0};
		var rs = host.rects(canvas);
		if (rs.length == 0) return {x: 0.0, y: 0.0};
		return {x: rs[0][0], y: rs[0][1]};
	}

	static function eventMods(shift:Bool, ctrl:Bool, alt:Bool, meta:Bool):Int
		return (shift ? 1 : 0) | (ctrl ? 2 : 0) | (alt ? 4 : 0) | (meta ? 8 : 0);

	function attachListeners(el:HTMLCanvasElement) {
		onMove = e -> {
			var m:MouseEvent = cast e;
			var o = canvasOrigin();
			send({t: "pmove", x: m.clientX - o.x, y: m.clientY - o.y});
		};
		onDown = e -> {
			var m:MouseEvent = cast e;
			el.focus();
			var o = canvasOrigin();
			var btn = m.button == 2 ? 3 : m.button == 1 ? 2 : 1;
			send({t: "pdown", x: m.clientX - o.x, y: m.clientY - o.y, b: btn, m: eventMods(m.shiftKey, m.ctrlKey, m.altKey, m.metaKey)});
		};
		onUp = e -> {
			var m:MouseEvent = cast e;
			var o = canvasOrigin();
			var btn = m.button == 2 ? 3 : m.button == 1 ? 2 : 1;
			send({t: "pup", x: m.clientX - o.x, y: m.clientY - o.y, b: btn});
		};
		onWheel = e -> {
			var w:WheelEvent = cast e;
			w.preventDefault();
			var o = canvasOrigin();
			send({
				t: "wheel",
				x: w.clientX - o.x,
				y: w.clientY - o.y,
				dx: w.deltaX,
				dy: w.deltaY,
				m: eventMods(w.shiftKey, w.ctrlKey, w.altKey, w.metaKey)
			});
		};
		onKeyDown = e -> {
			var k:KeyboardEvent = cast e;
			// Let browser-level shortcuts (Cmd/Ctrl+L/R/T/W/[/]) bubble to chrome
			if (k.metaKey || k.ctrlKey) return;
			var mods = eventMods(k.shiftKey, k.ctrlKey, k.altKey, k.metaKey);
			send({t: "kdown", key: k.key, code: k.code, m: mods});
			if (k.key != null && k.key.length == 1 && !k.altKey) send({t: "text", text: k.key});
		};
		onKeyUp = e -> {
			var k:KeyboardEvent = cast e;
			if (k.metaKey || k.ctrlKey) return;
			send({t: "kup", key: k.key, code: k.code, m: eventMods(k.shiftKey, k.ctrlKey, k.altKey, k.metaKey)});
		};
		el.addEventListener("pointermove", onMove);
		el.addEventListener("pointerdown", onDown);
		el.addEventListener("pointerup", onUp);
		el.addEventListener("wheel", onWheel);
		el.addEventListener("keydown", onKeyDown);
		el.addEventListener("keyup", onKeyUp);
	}

	function detachListeners() {
		if (canvas == null) return;
		if (onMove != null) canvas.removeEventListener("pointermove", onMove);
		if (onDown != null) canvas.removeEventListener("pointerdown", onDown);
		if (onUp != null) canvas.removeEventListener("pointerup", onUp);
		if (onWheel != null) canvas.removeEventListener("wheel", onWheel);
		if (onKeyDown != null) canvas.removeEventListener("keydown", onKeyDown);
		if (onKeyUp != null) canvas.removeEventListener("keyup", onKeyUp);
		onMove = onDown = onUp = onWheel = onKeyDown = onKeyUp = null;
	}

	function ensureChild() {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (proc == null && !destroying) spawnChild();
		#end
	}

	function send(msg:Dynamic) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (proc == null || destroying) return;
		writeQueue.push(Json.stringify(msg) + "\n");
		if (writing) return;
		writing = true;
		var p = proc;
		Async.launch(_ -> {
			while (writeQueue.length > 0 && proc == p && !destroying) {
				var line = writeQueue.shift();
				var bytes = Bytes.ofString(line);
				try p.stdin.write(bytes, 0, bytes.length) catch (_:Dynamic) {
					writeQueue.resize(0);
					break;
				}
			}
			writing = false;
		});
		#end
	}

	function stopWatchdog() {
		if (watchdogTask != null) {
			var t = watchdogTask;
			watchdogTask = null;
			try t.cancel() catch (_:Dynamic) {}
		}
	}

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	function spawnChild() {
		if (destroying) return;
		stopWatchdog();
		childGen++;
		var gen = childGen;
		recentErrors.resize(0);
		recentStderr.resize(0);
		writeQueue.resize(0);
		writing = false;
		devtoolsPort = 0;
		devtoolsTarget = "";
		lastHeartbeat = haxe.Timer.stamp();

		var args = [
			CONTENT_FLAG,
			"--frame-dir=" + frameDir,
			"--w=" + Std.int(viewW),
			"--h=" + Std.int(viewH),
			"--s=" + viewScale,
			jsEnabled ? "--js=1" : "--js=0"
		];
		if (dark) args.push("--dark=1");

		#if hxmc.dev_host
		var hostedLib = helder.core.dev.Hosted.library();
		if (hostedLib != null && hostedLib != "") args.unshift(hostedLib);
		#end

		// Strip dev-server env vars so content children never connect to helder dev's CDP reload socket
		var env = Process.environment();
		env.remove("HXMC_DEV");
		env.remove("HXMC_DEV_PROTOCOL");
		env.remove("HXMC_DEV_SNAPSHOT");
		env.remove("HXMC_DEV_NEXT");
		env.remove("HXMC_DEV_EXIT_WITH_SERVER");

		var p = new Process(Sys.programPath(), args, {env: env});
		proc = p;

		// Read structured JSON lines from child stdout
		Async.launch(_ -> {
			var reader = new Reader(p.stdout);
			var line:Null<String>;
			while ((line = try reader.readLine() catch (_:Dynamic) null) != null) {
				if (gen != childGen || destroying) break;
				handleChildMessage(line);
			}
		});

		// Collect stderr lines for crash/hang diagnostics
		var stderrDone = false;
		Async.launch(_ -> {
			var reader = new Reader(p.stderr);
			var line:Null<String>;
			while ((line = try reader.readLine() catch (_:Dynamic) null) != null) {
				if (gen != childGen || destroying) break;
				recentStderr.push(line);
				if (recentStderr.length > 80) recentStderr.shift();
			}
			stderrDone = true;
		});

		// Wait for child exit (detect crashes)
		Async.launch(_ -> {
			var code = try p.wait() catch (_:Dynamic) -1;
			// Wait briefly for stderr pipe to drain so diagnostics are never lost on fast exits
			var waitUntil = haxe.Timer.stamp() + 0.25;
			while (!stderrDone && haxe.Timer.stamp() < waitUntil) Async.delay(0.01);
			try p.close() catch (_:Dynamic) {}
			if (gen != childGen || destroying || restarting) return;
			proc = null;
			stopWatchdog();
			loading = false;
			progress = 0;
			stage = "crashed";
			var reason = describeExit(code);
			var ips = findRecentIps(Path.withoutDirectory(Sys.programPath()));
			var reportPath = writeDiagnosticReport("crash", reason, null, ips);
			lastCrash = {
				kind: "crash",
				badge: "Process Crashed",
				title: "This tab's content process crashed",
				reason: reason,
				url: curUrl,
				stage: stage,
				script: activeScript,
				reportPath: reportPath
			};
			notifyUpdate();
			if (onCrash != null) onCrash(lastCrash);
		});

		// Watchdog: detect hangs if heartbeat stalls for > hangMs
		watchdogTask = Async.launch(_ -> {
			while (gen == childGen && !destroying && proc == p) {
				Async.delay(0.5);
				if (gen != childGen || destroying || proc != p) break;
				var silentMs = (haxe.Timer.stamp() - lastHeartbeat) * 1000.0;
				if (silentMs > hangMs) {
					var hangGen = ++childGen;
					proc = null;
					var hungPid = p.pid;
					var reason = 'Content process unresponsive for ${Math.round(silentMs / 100) / 10}s during [$stage]'
						+ (activeScript != "" ? ' in $activeScript' : '');
					var sampleOut = captureMacSample(hungPid);
					try p.kill() catch (_:Dynamic) {}
					try p.close() catch (_:Dynamic) {}
					if (hangGen != childGen || destroying) break;
					loading = false;
					progress = 0;
					var reportPath = writeDiagnosticReport("hang", reason, sampleOut, null);
					lastCrash = {
						kind: "hang",
						badge: "Process Hung",
						title: "This tab stopped responding",
						reason: reason,
						url: curUrl,
						stage: stage,
						script: activeScript,
						reportPath: reportPath
					};
					stage = "hung";
					notifyUpdate();
					if (onCrash != null) onCrash(lastCrash);
					break;
				}
			}
		});
	}

	function handleChildMessage(line:String) {
		if (!line.startsWith("{")) return;
		var msg:Dynamic = try Json.parse(line) catch (_:Dynamic) return;
		var t:String = msg.t;
		lastHeartbeat = haxe.Timer.stamp();
		switch t {
			case "hb":
				if (msg.stage != null) stage = msg.stage;
			case "devtools":
				devtoolsPort = msg.port ?? 0;
				devtoolsTarget = msg.targetId ?? "";
				notifyUpdate();
			case "frame":
				var w:Int = msg.w ?? 0;
				var h:Int = msg.h ?? 0;
				var cursor:String = msg.cursor ?? "default";
				var path = msg.seq != null ? '$frameDir/frame-${msg.seq}.rgba' : '$frameDir/slot${msg.slot ?? 0}.rgba';
				if (w > 0 && h > 0 && sys.FileSystem.exists(path)) {
					try {
						var bytes = sys.io.File.getBytes(path);
						if (msg.seq != null) try sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
						if (bytes.length == w * h * 4) {
							var bmp = lastBitmap;
							if (bmp != null && bmp.width == w && bmp.height == h) {
								bmp.pixels.blit(0, bytes, 0, bytes.length);
							} else {
								bmp = new Bitmap(w, h, bytes);
								lastBitmap = bmp;
							}
							if (canvas != null) canvas.presentBitmap(bmp);
						}
					} catch (_:Dynamic) {}
				}
				if (cursor != lastCursor) {
					lastCursor = cursor;
					if (canvas != null) canvas.setAttribute("style", 'cursor:$cursor');
				}
			case "state":
				if (msg.url != null) curUrl = msg.url;
				if (msg.title != null && msg.title != "") curTitle = msg.title;
				if (msg.loading != null) loading = msg.loading;
				if (msg.progress != null) progress = msg.progress;
				if (msg.stage != null) stage = msg.stage;
				if (msg.js != null) jsEnabled = msg.js;
				if (msg.loadMs != null) loadMs = msg.loadMs;
				if (msg.res != null) resources = msg.res;
				if (msg.miss != null) missing = msg.miss;
				if (msg.scripts != null) scripts = msg.scripts;
				if (msg.errs != null) scriptErrors = msg.errs;
				if (msg.els != null) elements = msg.els;
				if (msg.heapMb != null) heapMb = msg.heapMb;
				if (msg.script != null) activeScript = msg.script;
				notifyUpdate();
			case "link":
				var url:String = msg.url ?? "";
				if (url != "") navigate(url);
			case "err":
				var m:String = msg.msg ?? "";
				if (m != "") {
					recentErrors.push(m);
					if (recentErrors.length > 40) recentErrors.shift();
				}
			case _:
		}
	}

	@:coroutine static function captureMacSample(pid:Int):Null<String> {
		if (hxmc.Platform.os() != 1) return null;
		try {
			var sp = new Process("/usr/bin/sample", [Std.string(pid), "1", "10"]);
			sp.closeStdin();
			var reader = new Reader(sp.stdout);
			var out = try Async.timeout(3.0, _ -> reader.readAll().toString()) catch (_:Dynamic) null;
			try sp.kill() catch (_:Dynamic) {}
			try sp.close() catch (_:Dynamic) {}
			return out;
		} catch (_:Dynamic) {
			return null;
		}
	}

	static function findRecentIps(exeName:String):Null<String> {
		if (hxmc.Platform.os() != 1) return null;
		var home = Sys.getEnv("HOME");
		if (home == null || home == "") return null;
		var dir = '$home/Library/Logs/DiagnosticReports';
		if (!sys.FileSystem.exists(dir)) return null;
		var now = Date.now().getTime();
		var best:Null<String> = null;
		var bestTime = 0.0;
		try {
			for (f in sys.FileSystem.readDirectory(dir)) {
				if (!f.endsWith(".ips") || !f.startsWith(exeName)) continue;
				var full = '$dir/$f';
				var mtime = sys.FileSystem.stat(full).mtime.getTime();
				if (now - mtime < 15000 && mtime > bestTime) {
					bestTime = mtime;
					best = full;
				}
			}
			if (best != null) return '--- macOS .ips ($best) ---\n' + sys.io.File.getContent(best);
		} catch (_:Dynamic) {}
		return null;
	}

	function writeDiagnosticReport(kind:String, reason:String, sample:Null<String>, ips:Null<String>):String {
		ensureDir(reportsDir);
		var stamp = DateTools.format(Date.now(), "%Y%m%d-%H%M%S");
		var path = '$reportsDir/browser-$kind-$stamp.txt';
		var lines:Array<String> = [
			'Helder Browser Diagnostic Report',
			'================================',
			'Timestamp:    ' + Date.now().toString(),
			'Kind:         ' + kind.toUpperCase(),
			'Reason:       ' + reason,
			'URL:          ' + curUrl,
			'Stage:        ' + stage,
			'JS Enabled:   ' + (jsEnabled ? 'ON' : 'OFF'),
			'ActiveScript: ' + (activeScript != "" ? activeScript : '(none)'),
			'Stats:        resources=$resources missing=$missing scripts=$scripts errors=$scriptErrors elements=$elements heap=${heapMb}MB',
			''
		];
		if (recentErrors.length > 0) {
			lines.push('--- Recent JS / Load Errors (${recentErrors.length}) ---');
			for (e in recentErrors) lines.push('  ' + e);
			lines.push('');
		}
		if (recentStderr.length > 0) {
			lines.push('--- Content Process stderr (${recentStderr.length} lines) ---');
			for (s in recentStderr) lines.push('  ' + s);
			lines.push('');
		}
		if (sample != null && sample.trim() != "") {
			lines.push('--- Native Stack Sample ---');
			lines.push(sample);
			lines.push('');
		}
		if (ips != null && ips.trim() != "") {
			lines.push(ips);
			lines.push('');
		}
		try sys.io.File.saveContent(path, lines.join("\n")) catch (_:Dynamic) {}
		return path;
	}

	function closeDevtools() {
		var dp = devtoolsProc;
		devtoolsProc = null;
		var dir = devtoolsProfileDir;
		devtoolsProfileDir = "";
		if (dp != null) {
			try dp.kill() catch (_:Dynamic) {}
			try dp.close() catch (_:Dynamic) {}
		}
		if (dir != "") deleteTree(dir);
	}

	function launchChromeDevtools(chromeBin:String, devtoolsUrl:String) {
		closeDevtools();
		var tmp = Sys.getEnv("TMPDIR") ?? Sys.getEnv("TEMP") ?? Sys.getEnv("TMP") ?? "/tmp";
		var profileDir = Path.join([tmp, 'helder-devtools-${Math.round(Date.now().getTime())}-$id']);
		ensureDir(profileDir);
		devtoolsProfileDir = profileDir;

		var args = [
			'--user-data-dir=' + profileDir,
			'--no-first-run',
			'--no-default-browser-check',
			'--disable-session-crashed-bubble',
			'--window-size=1080,740',
			'--remote-debugging-port=0',
			'--app=data:text/html,<title>DevTools</title>'
		];
		var p = try new Process(chromeBin, args) catch (_:Dynamic) {
			deleteTree(profileDir);
			devtoolsProfileDir = "";
			var u = devtoolsInspectorUrl();
			if (u != "") helder.app.os.Script.openUrl(u);
			return;
		};
		devtoolsProc = p;
		try p.closeStdin() catch (_:Dynamic) {}

		// Drain stdout so the browser process never stalls on a full pipe
		Async.launch(_ -> {
			var r = new Reader(p.stdout);
			while ((try r.readLine() catch (_:Dynamic) null) != null) {}
		});

		// Read stderr for Chrome's ephemeral remote debugging port, then navigate the app window to devtools://
		Async.launch(_ -> {
			var r = new Reader(p.stderr);
			var re = ~/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//;
			var navigated = false;
			var line:Null<String>;
			while ((line = try r.readLine() catch (_:Dynamic) null) != null) {
				if (!navigated && re.match(line)) {
					navigated = true;
					var cport = Std.parseInt(re.matched(1));
					if (cport != null && cport > 0) {
						Async.launch(_ -> navigateChromeDevtools(cport, devtoolsUrl, p));
					}
				}
			}
		});

		// Clean up the ephemeral profile directory when the DevTools window closes
		Async.launch(_ -> {
			try p.wait() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
			if (devtoolsProc == p) {
				devtoolsProc = null;
				devtoolsProfileDir = "";
			}
			deleteTree(profileDir);
		});
	}

	@:coroutine function navigateChromeDevtools(cport:Int, devtoolsUrl:String, p:Process) {
		for (_ in 0...25) {
			if (destroying || devtoolsProc != p) return;
			try {
				var reply = Client.request('http://127.0.0.1:$cport/json/list');
				if (reply.status >= 200 && reply.status < 300) {
					var list:Array<Dynamic> = Json.parse(reply.text());
					var wsUrl:Null<String> = null;
					for (item in list) {
						if (item != null && item.type == "page" && item.webSocketDebuggerUrl != null) {
							wsUrl = Std.string(item.webSocketDebuggerUrl);
							break;
						}
					}
					if (wsUrl != null && wsUrl != "") {
						var ws = WebSocket.open(wsUrl);
						ws.send(Json.stringify({id: 1, method: "Page.navigate", params: {url: devtoolsUrl}}));
						try Async.timeout(2.0, _ -> ws.receive()) catch (_:Dynamic) null;
						try ws.close() catch (_:Dynamic) {}
						return;
					}
				}
			} catch (_:Dynamic) {}
			Async.delay(0.1);
		}
	}

	static function findChromiumBinary():Null<String> {
		var candidates:Array<String> = switch hxmc.Platform.os() {
			case 1: // macOS
				[
					"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
					"/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
					"/Applications/Chromium.app/Contents/MacOS/Chromium",
					"/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
					"/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
					"/Applications/Arc.app/Contents/MacOS/Arc"
				];
			case 2: // Linux
				[
					"/usr/bin/google-chrome",
					"/usr/bin/google-chrome-stable",
					"/usr/bin/chromium",
					"/usr/bin/chromium-browser",
					"/usr/bin/brave-browser",
					"/usr/bin/microsoft-edge"
				];
			case 3: // Windows
				[
					"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe",
					"C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe",
					"C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe",
					"C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe"
				];
			case _:
				[];
		};
		for (c in candidates) {
			if (try sys.FileSystem.exists(c) catch (_:Dynamic) false) return c;
		}
		return null;
	}

	static function deleteTree(path:String) {
		if (path == "" || !(try sys.FileSystem.exists(path) catch (_:Dynamic) false)) return;
		try {
			if (sys.FileSystem.isDirectory(path)) {
				for (entry in sys.FileSystem.readDirectory(path)) {
					deleteTree(Path.join([path, entry]));
				}
				sys.FileSystem.deleteDirectory(path);
			} else {
				sys.FileSystem.deleteFile(path);
			}
		} catch (_:Dynamic) {}
	}
	#end

	static function describeExit(code:Int):String {
		if (code > 128) {
			var sig = code - 128;
			var name = switch sig {
				case 4: "SIGILL (illegal instruction)";
				case 5: "SIGTRAP (trace trap)";
				case 6: "SIGABRT (abort)";
				case 8: "SIGFPE (floating-point exception)";
				case 9: "SIGKILL (killed)";
				case 10: "SIGBUS (bus error)";
				case 11: "SIGSEGV (segmentation fault)";
				case 15: "SIGTERM (terminated)";
				case _: 'signal $sig';
			};
			return 'Terminated by $name (exit $code)';
		}
		return 'Exited unexpectedly with code $code';
	}

	static function normalizeAddress(s:String):String {
		s = s.trim();
		if (s == "") return "";
		if (~/^[a-z][a-z0-9+.-]*:/i.match(s)) return s;
		if (s.startsWith("/") || s.startsWith(".") || sys.FileSystem.exists(s))
			return "file://" + sys.FileSystem.absolutePath(s);
		return "https://" + s;
	}

	static function defaultReportsDir():String {
		var base = Sys.getCwd();
		return Path.join([base, "bin", "crash-reports"]);
	}

	static function makeFrameDir(id:Int):String {
		var tmp = Sys.getEnv("TMPDIR") ?? Sys.getEnv("TEMP") ?? Sys.getEnv("TMP") ?? "/tmp";
		var dir = Path.join([tmp, 'helder-webview-${Math.round(Date.now().getTime())}-$id']);
		ensureDir(dir);
		return dir;
	}

	static function ensureDir(dir:String) {
		try {
			if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
		} catch (_:Dynamic) {}
	}

	static function cleanupFrameDir(dir:String) {
		if (dir == "" || !sys.FileSystem.exists(dir)) return;
		try {
			for (f in sys.FileSystem.readDirectory(dir)) {
				try sys.FileSystem.deleteFile(Path.join([dir, f])) catch (_:Dynamic) {}
			}
			sys.FileSystem.deleteDirectory(dir);
		} catch (_:Dynamic) {}
	}

	// =========================================================================
	// Content Child Process Mode (--helder-web-content)
	// =========================================================================

	@:typescript public static function runContentProcessIfAsked():Bool {
		var isContent = false;
		var frameDir = "";
		var w = 1000.0;
		var h = 700.0;
		var scale = 1.0;
		var jsEnabled = true;
		var dark = false;
		for (a in Sys.args()) {
			if (a == CONTENT_FLAG) isContent = true;
			else if (a.startsWith("--frame-dir=")) frameDir = a.substr("--frame-dir=".length);
			else if (a.startsWith("--w=")) w = Std.parseFloat(a.substr(4));
			else if (a.startsWith("--h=")) h = Std.parseFloat(a.substr(4));
			else if (a.startsWith("--s=")) scale = Std.parseFloat(a.substr(4));
			else if (a == "--js=0") jsEnabled = false;
			else if (a == "--dark=1") dark = true;
		}
		if (!isContent) return false;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		WebViewContent.start(frameDir, w > 0 ? w : 1000, h > 0 ? h : 700, scale > 0 ? scale : 1, jsEnabled, dark);
		Sys.exit(0);
		#end
		return true;
	}
}
