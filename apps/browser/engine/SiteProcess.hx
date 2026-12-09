package engine;

import engine.Protocol.IframeInfo;
import haxe.Json;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.Path;
import helder.core.async.Async;
import helder.core.async.Loop;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.core.async.Task;

using StringTools;

typedef PageCallbacks = {
	var onFrame:(seq:Int, w:Int, h:Int, s:Float, handle:Null<String>, bg:Int, cursor:String, file:Null<String>) -> Void;
	var onCursor:(cursor:String) -> Void;
	var onCopy:(text:String) -> Void;
	var onState:(msg:Dynamic) -> Void;
	// a redirect led the page to a site that is not this process's: its document, for another's
	var onSwap:(url:String, nav:Navigation) -> Void;
	var onLink:(url:String, newTab:Bool, nav:Navigation) -> Void;
	@:optional var onFrameNav:(key:String, url:String, prev:String) -> Void;
	var onFind:(active:Int, total:Int) -> Void;
	// what a right-click the browser asked about was at (none: the page prevented its menu)
	@:optional var onMenu:(target:MenuTarget) -> Void;
	var onDownload:(url:String, filename:String, mime:String) -> Void;
	var onIframes:(frames:Array<IframeInfo>) -> Void;
	var onErr:(msg:String) -> Void;
	var onCrash:(crash:TabCrash) -> Void;
	var getUrl:Void->String;
}

// Parent-side manager for one isolated child process keyed by SiteKey.
// A single SiteProcess hosts 1..N Pages for that site over one headless GPU Device.
class SiteProcess {
	public static inline var CONTENT_FLAG = "--helder-web-content";

	static var nextProcId = 1;
	static var nextPageId = 1;
	static var nextNav = 1;

	public final id:Int;
	// the site it is locked to: what it asks for is checked against this, never what it says it shows
	public var siteKey(default, null):String;
	public final network:NetworkService;
	public var hangMs:Int = 15000;
	public var sandboxEnabled:Bool = true;
	// how it is confined, as it says once it is ("": not)
	public var confinement(default, null):String = "";
	public var dead(default, null):Bool = false;
	public var pid(get, never):Int;
	public var pageCount(get, never):Int;

	public var onDead:Null<SiteProcess->Void> = null;
	public var onKey:Null<(old:String) -> Void> = null;

	final pages = new Map<Int, PageCallbacks>();
	// (each page's last: a form's fields never go to the content process they are not from)
	final navigations = new Map<Int, {id:Int, url:String, nav:Navigation}>();
	// (each page's document, as it was given)
	final documents = new Map<Int, String>();
	// (it has been given one: a page may have it)
	var used = false;
	// (the last of its localStorage changes)
	var changes = 0;
	final net:PageNet;
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	var databases:Null<IdbServer> = null;
	#end
	// what the tabs' devtools are sent (each relay its own clients')
	public final onCdp:Array<(pageId:Int, client:Int, text:String) -> Void> = [];
	final frameDir:String;
	final reportsDir:String;
	final writeQueue:Array<Outgoing> = [];
	final recentErrors:Array<String> = [];
	final recentStderr:Array<String> = [];

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	var proc:Null<Process> = null;
	var watchdogTask:Null<Task<Void>> = null;
	#end
	var writing = false;
	var destroying = false;
	var lastHeartbeat:Float = 0;
	var lastStage:String = "idle";

	public function new(siteKey:String, network:NetworkService, hangMs:Int = 15000, sandboxEnabled:Bool = true, launch:Bool = true) {
		this.id = nextProcId++;
		this.siteKey = siteKey;
		this.network = network;
		this.net = new PageNet(network, (msg, body) -> if (body == null) this.send(msg) else sendBinary(msg, body));
		this.hangMs = hangMs > 0 ? hangMs : 15000;
		this.sandboxEnabled = sandboxEnabled;
		this.frameDir = makeFrameDir(this.id);
		this.reportsDir = defaultReportsDir();
		this.lastHeartbeat = haxe.Timer.stamp();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (launch) spawn();
		#end
	}

	function get_pid():Int {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		return proc != null ? proc.pid : 0;
		#else
		return 0;
		#end
	}

	function get_pageCount():Int {
		var n = 0;
		for (_ in pages.keys()) n++;
		return n;
	}

	public function allocPage(cb:PageCallbacks, w:Float, h:Float, s:Float, js:Bool, dark:Bool, visible:Bool):Int {
		var pageId = nextPageId++;
		pages.set(pageId, cb);
		send(Protocol.cmdCreate(pageId, w, h, s, js, dark, visible));
		return pageId;
	}

	public function navigate(pageId:Int, url:String, nav:Navigation) {
		var id = nextNav++;
		navigations.set(pageId, {id: id, url: url, nav: nav});
		// (no document to wait for, no storage of its own)
		if (!~/^(view-source:)?(https?|file):/i.match(url)) {
			used = true;
			documents.set(pageId, url);
			send(Protocol.cmdStorage(pageId, "", [], changes, false));
		}
		send(Protocol.cmdNav(pageId, url, id));
	}

	// The spare's, once: then only the redirects of the first document it asks for, before it is given one
	public function assign(key:String) {
		if (used || siteKey != SPARE) throw "a site process is one site's";
		siteKey = key;
	}

	public static inline var SPARE = "__spare__";

	public function releasePage(pageId:Int) {
		navigations.remove(pageId);
		documents.remove(pageId);
		if (!pages.exists(pageId)) return;
		pages.remove(pageId);
		if (!dead && !destroying) send(Protocol.cmdClose(pageId));
	}

	// The site's data moved or gone: the databases closed before, the pages told after
	public function releaseData(topSite:String):Void {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (databases != null && SiteStore.topSiteOf(siteKey) == topSite) databases.release();
		#end
	}

	public function cleared(topSite:String):Void {
		for (pageId => url in documents) {
			if (SiteStore.topSiteOf(url) != topSite) continue;
			send(Protocol.cmdCookieSync(pageId, ""));
			share(pageId, url, true);
		}
	}

	function share(pageId:Int, url:String, clear:Bool):Void {
		var origin = SiteStore.originOf(url), top = SiteStore.topSiteOf(url);
		send(Protocol.cmdStorage(pageId, origin, origin == "" ? [] : network.local.list(top, origin), changes, clear));
	}

	public function send(msg:Dynamic) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (proc == null || dead || destroying) return;
		var t:String = msg.t;
		if (writeQueue.length > 0 && (t == "pmove" || t == "resize" || t == "wheel")) {
			var last = writeQueue[writeQueue.length - 1];
			if (last.msg != null && last.msg.t == t && last.msg.pid == msg.pid) {
				if (t == "pmove") {
					last.msg.x = msg.x;
					last.msg.y = msg.y;
					return;
				} else if (t == "resize") {
					last.msg.w = msg.w;
					last.msg.h = msg.h;
					last.msg.s = msg.s;
					return;
				} else if (t == "wheel"
					&& (last.msg.m ?? 0) == (msg.m ?? 0)
					&& (last.msg.eased == true) == (msg.eased == true)
					&& (last.msg.phase ?? 0) == (msg.phase ?? 0)
					&& (last.msg.momentum ?? 0) == (msg.momentum ?? 0)) {
					last.msg.x = msg.x;
					last.msg.y = msg.y;
					last.msg.dx = (last.msg.dx ?? 0.0) + (msg.dx ?? 0.0);
					last.msg.dy = (last.msg.dy ?? 0.0) + (msg.dy ?? 0.0);
					return;
				}
			}
		}
		writeQueue.push({msg: msg, bytes: null});
		flushWrites();
		#end
	}

	public function sendBinary(msg:Dynamic, body:Null<Bytes>) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (proc == null || dead || destroying) return;
		writeQueue.push({msg: null, bytes: Protocol.encodeBinary(msg, body)});
		flushWrites();
		#end
	}

	function flushWrites() {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (writing || proc == null || dead || destroying) return;
		writing = true;
		var p = proc;
		Async.launch(_ -> {
			while (writeQueue.length > 0 && proc == p && !dead && !destroying) {
				// Batch all currently queued messages into a single pipe write to avoid
				// per-message coroutine yield latency during 120Hz mouse moves and scrolls.
				var batch = writeQueue.splice(0, writeQueue.length);
				var buf = new haxe.io.BytesBuffer();
				for (item in batch) {
					var b = item.bytes != null ? item.bytes : Bytes.ofString(Protocol.encode(item.msg));
					buf.addBytes(b, 0, b.length);
				}
				var out = buf.getBytes();
				if (out.length == 0) continue;
				try p.stdin.write(out, 0, out.length) catch (_:Dynamic) {
					writeQueue.resize(0);
					break;
				}
			}
			writing = false;
		});
		#end
	}

	public function destroy() {
		if (destroying) return;
		destroying = true;
		dead = true;
		pages.clear();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		letGo();
		stopWatchdog();
		var p = proc;
		proc = null;
		if (p != null) {
			try p.closeStdin() catch (_:Dynamic) {}
			try p.kill() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
		}
		#end
		cleanupDir(frameDir);
	}

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	function letGo() {
		net.close();
		databases?.close();
		databases = null;
	}

	function stopWatchdog() {
		var t = watchdogTask;
		watchdogTask = null;
		if (t != null) try t.cancel() catch (_:Dynamic) {}
	}

	static final INHERITED = ~/^((HXMC|HELDER|LC|LIBGL|MESA|EGL|GALLIUM|VK|LP|DYLD|LD|XDG|FONTCONFIG)_.*|LANG|TZ|HOME|PATH|TMPDIR|TEMP|TMP|SYSTEMROOT|SYSTEMDRIVE|WINDIR|USERPROFILE|LOCALAPPDATA|APPDATA|PROGRAMDATA|PROGRAMFILES.*|COMSPEC|NUMBER_OF_PROCESSORS|PROCESSOR_.*)$/i;

	function spawn() {
		var args = [
			CONTENT_FLAG,
			"--frame-dir=" + frameDir,
			"--site=" + siteKey
		];

		#if hxmc.dev_host
		var hostedLib = helder.core.dev.Hosted.library();
		if (hostedLib != null && hostedLib != "") args.unshift(hostedLib);
		#end

		// Only what it draws and runs by: the user's tokens are often in the rest, and dev's and the headless run's are the browser's
		var env = [for (name => value in Process.environment()) if (INHERITED.match(name) && !~/^(HXMC_DEV|HELDER_HEADLESS)/i.match(name)) name => value];

		if (!sandboxEnabled) args.push("--no-sandbox");
		var p = new Process(Sys.programPath(), args, {env: env});
		Sandbox.tie(p.pid);
		proc = p;
		lastHeartbeat = haxe.Timer.stamp();

		Async.launch(_ -> {
			var reader = new Reader(p.stdout);
			var line:Null<String>;
			while ((line = try reader.readLine() catch (_:Dynamic) null) != null) {
				if (dead || destroying || proc != p) break;
				handleMessage(line);
			}
		});

		var stderrDone = false;
		Async.launch(_ -> {
			var reader = new Reader(p.stderr);
			var line:Null<String>;
			while ((line = try reader.readLine() catch (_:Dynamic) null) != null) {
				if (dead || destroying || proc != p) break;
				recentStderr.push(line);
				if (recentStderr.length > 80) recentStderr.shift();
			}
			stderrDone = true;
		});

		Async.launch(_ -> {
			var code = try p.wait() catch (_:Dynamic) -1;
			try p.close() catch (_:Dynamic) {}
			if (destroying || dead || proc != p) return;
			dead = true;
			proc = null;
			stopWatchdog();
			var waitMs = 0;
			while (!stderrDone && waitMs < 200) {
				Async.delay(0.02);
				waitMs += 20;
			}
			var reason = describeExit(code);
			var ips = findLatestMacCrashLog();
			notifyAllCrashed("crash", "Process Crashed", "This site's content process crashed", reason, null, ips);
		});

		watchdogTask = Async.launch(_ -> {
			while (!dead && !destroying && proc == p) {
				Async.delay(0.5);
				if (dead || destroying || proc != p) break;
				var silentMs = (haxe.Timer.stamp() - lastHeartbeat) * 1000.0;
				if (silentMs > hangMs) {
					dead = true;
					proc = null;
					var hungPid = p.pid;
					var reason = 'Site process ($siteKey) unresponsive for ${Math.round(silentMs / 100) / 10}s during [$lastStage]';
					var sampleOut = captureMacSample(hungPid);
					try p.kill() catch (_:Dynamic) {}
					try p.close() catch (_:Dynamic) {}
					if (destroying) break;
					notifyAllCrashed("hang", "Process Hung", "This site stopped responding", reason, sampleOut, null);
					break;
				}
			}
		});
	}

	function notifyAllCrashed(kind:String, badge:String, title:String, reason:String, sample:Null<String>, ips:Null<String>) {
		var snapshot = [for (pid in pages.keys()) {pid: pid, cb: pages.get(pid)}];
		pages.clear();
		letGo();
		var firstUrl = snapshot.length > 0 ? snapshot[0].cb.getUrl() : siteKey;
		var reportPath = writeDiagnosticReport(kind, reason, firstUrl, sample, ips);
		for (item in snapshot) {
			var crash:TabCrash = {
				kind: kind,
				badge: badge,
				title: title,
				reason: reason,
				url: item.cb.getUrl(),
				stage: lastStage,
				script: "",
				reportPath: reportPath
			};
			item.cb.onCrash(crash);
		}
		if (onDead != null) onDead(this);
	}

	function handleMessage(line:String) {
		var msg = Untrusted.message(line);
		if (msg == null) return;
		lastHeartbeat = haxe.Timer.stamp();
		var t:String = msg.t, pageId:Int = msg.pid ?? 0, cb = pages.get(pageId), url:String = msg.url ?? "";
		switch t {
			case "hb":
				if (msg.stage != null) lastStage = msg.stage;
				return;
			case "sandbox":
				confinement = msg.how ?? "";
				return;
			case "chan":
				return net.pass(msg);
			// (the site's, not a page's: one closed meanwhile still has its last words kept, its question answered)
			case "storage_set":
				var origin:String = msg.origin ?? "";
				changes = msg.n ?? changes;
				if (owns(origin) && SiteStore.originOf(origin) == origin) network.local.set(SiteStore.topSiteOf(origin), origin, msg.key, msg.text);
				return;
			case "idb":
				return handleIdb(msg);
			case _:
		}
		// (the rest is a page's: one it was given, and has not lost)
		if (cb == null) return;
		switch t {
			case "net_req":
				handleNetReq(msg, pageId, cb);
			case "http":
				Async.launch(_ -> net.http(msg, documents.get(pageId) ?? "", siteKey));
			case "chan_open":
				net.open(msg, documents.get(pageId) ?? "", siteKey);
			case "frame":
				var w = Std.int(msg.w ?? 0.0), h = Std.int(msg.h ?? 0.0), handle:Null<String> = msg.handle, file:Null<String> = msg.file;
				if (w <= 0 || h <= 0 || w > MAX_SIDE || h > MAX_SIDE) return;
				if (handle != null && !Untrusted.texture(handle, pid)) return;
				if (file != null && !Untrusted.frameFile(file, frameDir)) return;
				cb.onFrame(msg.seq ?? 0, w, h, msg.s ?? 1.0, handle, msg.bg ?? 0xFFFFFFFF, msg.cursor ?? "default", file);
			case "cursor":
				cb.onCursor(msg.cursor ?? "default");
			case "copy":
				if (msg.text != null) cb.onCopy(msg.text);
			case "state":
				if (msg.stage != null) lastStage = msg.stage;
				// (where it is, or on its way to: another site's address is not its to show)
				if (url != "" && SiteKey.ofUrl(url) != siteKey && url != navigations.get(pageId)?.url) Reflect.deleteField(msg, "url");
				cb.onState(msg);
			case "cdp":
				if (msg.text != null) for (f in onCdp.copy()) f(pageId, msg.cid ?? 0, msg.text);
			case "link":
				if (Untrusted.opens(url, siteKey)) cb.onLink(url, msg.newTab == true, submitted(msg, pageId));
			case "frame_nav":
				if (cb.onFrameNav != null) cb.onFrameNav(msg.key ?? "", url, msg.prev ?? "");
			case "find":
				cb.onFind(msg.active ?? 0, msg.total ?? 0);
			case "menu":
				if (cb.onMenu != null) cb.onMenu(Untrusted.target(msg, siteKey));
			case "download":
				if (Untrusted.opens(url, siteKey)) cb.onDownload(url, msg.filename ?? "", msg.mime ?? "");
			case "iframes":
				var frames:Null<Array<IframeInfo>> = msg.frames;
				if (frames != null) cb.onIframes([for (f in frames) if (Untrusted.opens(f.url, siteKey)) f]);
			case "cookie_set":
				var raw:String = msg.raw ?? "";
				if (raw != "" && owns(url)) network.setCookieFromScript(url, raw, SiteStore.topSiteOf(siteKey));
			case "err":
				var m:String = msg.msg ?? "";
				if (m != "") {
					recentErrors.push(m);
					if (recentErrors.length > 40) recentErrors.shift();
				}
				cb.onErr(m);
			case _:
		}
	}

	// (a bitmap's bytes stay within an Int)
	static inline var MAX_SIDE = 16384;

	// of the site it is locked to: its cookies and storage, no other's
	function owns(url:String):Bool
		return SiteStore.topSiteOf(url) != "" && (siteKey == "file:" ? url == "file://local" || SiteKey.ofUrl(url) == siteKey : SiteKey.ofUrl(url) == siteKey);

	function submitted(msg:Dynamic, pageId:Int):Navigation {
		var from:String = msg.from ?? "", body:Null<String> = msg.body;
		if (SiteKey.ofUrl(from) != siteKey) from = documents.get(pageId) ?? "";
		return {initiator: from == "" ? "about:blank" : from, body: body == null ? null : try Base64.decode(body) catch (_:Dynamic) null, contentType: ~/[\r\n]/g.replace(msg.ct ?? "", "")};
	}

	function handleIdb(msg:Dynamic) {
		var id:Int = msg.id ?? 0, origin:String = msg.origin ?? "";
		if (!owns(origin) || SiteStore.originOf(origin) != origin) {
			if (id > 0) send({t: "sync", id: id, err: "another site's"});
			return;
		}
		var loop = Loop.current();
		databases ??= new IdbServer((id, value, err) -> loop.post(() -> send({t: "sync", id: id, value: value, err: err})));
		databases.request(id, network.siteStore.idbDir(SiteStore.topSiteOf(origin), origin), msg.db ?? "", msg.op ?? "", (msg.args : Null<Array<Null<String>>>) ?? []);
	}

	function refuse(rid:Int, url:String, err:String)
		send(Protocol.cmdNetRes(rid, false, 0, "", url, null, err));

	function handleNetReq(msg:Dynamic, pid:Int, cb:PageCallbacks) {
		var rid:Int = msg.rid ?? 0, url:String = msg.url ?? "", id:Int = msg.nav ?? 0, kind = PageNet.kindOf(msg.kind);
		if (rid <= 0 || url == "") return;
		if (~/^file:/i.match(url) && siteKey != "file:") return refuse(rid, url, "not allowed");
		var nav:Null<Navigation> = null, page = documents.get(pid) ?? "";
		if (id > 0) {
			var last = navigations.get(pid);
			// (one given up for a later one: its answer goes nowhere)
			if (last == null || last.id != id) return refuse(rid, url, "cancelled");
			kind = "Document";
			nav = last.nav;
			// (a reload's is where the page is by then)
			if (!owns(url)) url = ~/^view-source:/i.replace(last.url, "");
			// (a form is sent once: a reload asks for the page)
			if (nav.body != null || nav.answer != null)
				navigations.set(pid, {id: id, url: nav.answer?.finalUrl ?? last.url, nav: {initiator: nav.initiator, user: nav.user, embedded: nav.embedded}});
		} else if (kind == "Document") {
			// (its page reads the answer)
			if (!owns(url)) return refuse(rid, url, "another site's");
			if (msg.body != null) {
				if (SiteStore.originOf(url) != SiteStore.originOf(page)) return refuse(rid, url, "another origin");
				nav = submitted(msg, pid);
			}
		}
		Async.launch(_ -> {
			var res = nav?.answer ?? network.fetchAsync(url, kind, msg.nocache == true, page, nav);
			if (dead || destroying || pages.get(pid) != cb) return;
			var key = SiteKey.ofUrl(res.finalUrl);
			if (id > 0) {
				if (navigations.get(pid)?.id != id) return refuse(rid, url, "cancelled");
				if (key != siteKey && res.bytes != null) {
					if (used) {
						refuse(rid, url, "cancelled");
						nav.answer = res;
						return cb.onSwap(res.finalUrl, nav);
					}
					var old = siteKey;
					siteKey = key;
					if (onKey != null) onKey(old);
				}
				used = true;
				// (no answer from the end of a redirect: the page is still where it was asked for)
				var at = SiteKey.ofUrl(res.finalUrl) == siteKey ? res.finalUrl : url;
				documents.set(pid, at);
				share(pid, at, false);
				send(Protocol.cmdCookieSync(pid, network.cookieHeaderFor(at, false, SiteStore.topSiteOf(at))));
			} else if (key != siteKey && res.bytes != null) {
				var bytes = res.bytes;
				if (kind == "Document" || PageNet.blocked(res.ct, bytes.getString(0, bytes.length < 512 ? bytes.length : 512, RawNative)))
					return refuse(rid, url, "another site's");
			}
			var header:Dynamic = {
				t: "net_res",
				rid: rid,
				ok: res.ok,
				status: res.status,
				ct: res.ct,
				url: res.finalUrl,
				err: res.err != "" ? res.err : null,
				cd: res.cd != null && res.cd != "" ? res.cd : null,
				csp: res.csp != null && res.csp.length > 0 ? res.csp : null
			};
			sendBinary(header, res.bytes);
		});
	}

	@:coroutine function captureMacSample(targetPid:Int):Null<String> {
		if (hxmc.Platform.os() != 1 || targetPid <= 0) return null;
		try {
			var p = new Process("/usr/bin/sample", [Std.string(targetPid), "1", "1"]);
			var buf = new StringBuf();
			var r = new Reader(p.stdout);
			var line:Null<String>;
			while ((line = try r.readLine() catch (_:Dynamic) null) != null) {
				buf.add(line);
				buf.addChar('\n'.code);
			}
			try p.wait() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
			return buf.toString();
		} catch (_:Dynamic) {
			return null;
		}
	}

	function findLatestMacCrashLog():Null<String> {
		if (hxmc.Platform.os() != 1) return null;
		var home = Sys.getEnv("HOME");
		if (home == null || home == "") return null;
		var dir = Path.join([home, "Library", "Logs", "DiagnosticReports"]);
		if (!sys.FileSystem.exists(dir)) return null;
		try {
			var now = Date.now().getTime();
			var best:Null<String> = null;
			var bestTime = 0.0;
			for (name in sys.FileSystem.readDirectory(dir)) {
				if (!name.endsWith(".ips") && !name.endsWith(".crash")) continue;
				var full = Path.join([dir, name]);
				var st = try sys.FileSystem.stat(full) catch (_:Dynamic) null;
				if (st == null) continue;
				var mt = st.mtime.getTime();
				if (now - mt < 15000 && mt > bestTime) {
					bestTime = mt;
					best = full;
				}
			}
			if (best != null) return '--- macOS .ips ($best) ---\n' + sys.io.File.getContent(best);
		} catch (_:Dynamic) {}
		return null;
	}

	function writeDiagnosticReport(kind:String, reason:String, url:String, sample:Null<String>, ips:Null<String>):String {
		ensureDir(reportsDir);
		var stamp = DateTools.format(Date.now(), "%Y%m%d-%H%M%S");
		var path = '$reportsDir/browser-$kind-$stamp.txt';
		var lines:Array<String> = [
			'Helder Browser Diagnostic Report',
			'================================',
			'Timestamp: ' + Date.now().toString(),
			'Kind:      ' + kind.toUpperCase(),
			'Site:      ' + siteKey,
			'URL:       ' + url,
			'Stage:     ' + lastStage,
			'Reason:    ' + reason,
			''
		];
		if (recentErrors.length > 0) {
			lines.push('--- Recent Errors (${recentErrors.length}) ---');
			for (e in recentErrors) lines.push('  ' + e);
			lines.push('');
		}
		if (recentStderr.length > 0) {
			lines.push('--- Content Process stderr (${recentStderr.length}) ---');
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

	static function defaultReportsDir():String
		return Path.join([Sys.getCwd(), "bin", "crash-reports"]);

	static function makeFrameDir(id:Int):String {
		var tmp = Sys.getEnv("TMPDIR") ?? Sys.getEnv("TEMP") ?? Sys.getEnv("TMP") ?? "/tmp";
		var dir = Path.join([tmp, 'helder-site-${Math.round(Date.now().getTime())}-$id']);
		ensureDir(dir);
		return dir;
	}

	static function ensureDir(dir:String) {
		try if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir) catch (_:Dynamic) {}
	}

	static function cleanupDir(dir:String) {
		if (dir == "" || !(try sys.FileSystem.exists(dir) catch (_:Dynamic) false)) return;
		try {
			for (f in sys.FileSystem.readDirectory(dir)) {
				try sys.FileSystem.deleteFile(Path.join([dir, f])) catch (_:Dynamic) {}
			}
			sys.FileSystem.deleteDirectory(dir);
		} catch (_:Dynamic) {}
	}
}

@:structInit
private class Outgoing {
	public var msg:Null<Dynamic>;
	public var bytes:Null<Bytes>;
}
