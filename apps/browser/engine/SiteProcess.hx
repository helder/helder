package engine;

import engine.Protocol.IframeInfo;
import engine.TabSession.TabCrash;
import haxe.Json;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.Path;
import helder.core.async.Async;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.core.async.Task;

using StringTools;

typedef PageCallbacks = {
	var onFrame:(seq:Int, w:Int, h:Int, s:Float, handle:Null<String>, bg:Int, cursor:String, file:Null<String>) -> Void;
	var onCursor:(cursor:String) -> Void;
	var onCopy:(text:String) -> Void;
	var onState:(msg:Dynamic) -> Void;
	var onDevtools:(port:Int, targetId:String) -> Void;
	var onLink:(url:String, newTab:Bool, nav:Navigation) -> Void;
	@:optional var onFrameNav:(key:String, url:String, prev:String) -> Void;
	var onFind:(active:Int, total:Int) -> Void;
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
	public var siteKey:String;
	public final network:NetworkService;
	public var hangMs:Int = 15000;
	public var sandboxEnabled:Bool = true;
	public var sandboxed(default, null):Bool = false;
	public var dead(default, null):Bool = false;
	public var pid(get, never):Int;
	public var pageCount(get, never):Int;

	public var onDead:Null<SiteProcess->Void> = null;

	final pages = new Map<Int, PageCallbacks>();
	// (each page's last: a form's fields never go to the content process they are not from)
	final navigations = new Map<Int, {id:Int, nav:Navigation}>();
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

	public function new(siteKey:String, network:NetworkService, hangMs:Int = 15000, sandboxEnabled:Bool = true) {
		this.id = nextProcId++;
		this.siteKey = siteKey;
		this.network = network;
		this.hangMs = hangMs > 0 ? hangMs : 15000;
		this.sandboxEnabled = sandboxEnabled;
		this.frameDir = makeFrameDir(this.id);
		this.reportsDir = defaultReportsDir();
		this.lastHeartbeat = haxe.Timer.stamp();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		spawn();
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

	public function navigate(pageId:Int, url:String, nav:Navigation, ?storageDir:String) {
		var id = nextNav++;
		navigations.set(pageId, {id: id, nav: nav});
		send(Protocol.cmdNav(pageId, url, storageDir, id));
	}

	public function releasePage(pageId:Int) {
		navigations.remove(pageId);
		if (!pages.exists(pageId)) return;
		pages.remove(pageId);
		if (!dead && !destroying) send(Protocol.cmdClose(pageId));
	}

	public function notifySiteTrust(topSite:String, trusted:Bool, clear:Bool):Void {
		if (dead || destroying || topSite == null || topSite == "") return;
		for (pageId => cb in pages) {
			var u = cb.getUrl();
			var pageTs = SiteStore.topSiteOf(u);
			if (pageTs != topSite) continue;
			var origin = SiteStore.originOf(u);
			var sdir = origin != "" ? network.siteStore.originDir(topSite, origin) : "";
			if (clear) {
				send(Protocol.cmdCookieSync(pageId, ""));
				send(Protocol.cmdForgetSite(pageId, topSite, sdir));
			} else if (trusted) {
				send(Protocol.cmdTrustSite(pageId, topSite, sdir));
			} else {
				send(Protocol.cmdSiteTrustState(pageId, topSite, trusted, sdir, false));
			}
		}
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
	function stopWatchdog() {
		var t = watchdogTask;
		watchdogTask = null;
		if (t != null) try t.cancel() catch (_:Dynamic) {}
	}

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

		// Strip dev-server env vars so content children never connect to helder dev's reload socket
		var env = Process.environment();
		env.remove("HXMC_DEV");
		env.remove("HXMC_DEV_PROTOCOL");
		env.remove("HXMC_DEV_SNAPSHOT");
		env.remove("HXMC_DEV_NEXT");
		env.remove("HXMC_DEV_EXIT_WITH_SERVER");

		var extraWriteDirs = [
			network.siteStore.persistentSitesDir(),
			network.siteStore.ephemeralSitesDir()
		];
		var wrapped = Sandbox.wrap(Sys.programPath(), args, frameDir, sandboxEnabled, extraWriteDirs);
		sandboxed = wrapped.sandboxed;
		var p = new Process(wrapped.cmd, wrapped.args, {env: env});
		if (sandboxEnabled && !sandboxed && Sandbox.confinePid(p.pid)) sandboxed = true;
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
		var msg = Protocol.decode(line);
		if (msg == null) return;
		lastHeartbeat = haxe.Timer.stamp();
		var t:String = msg.t;
		switch t {
			case "hb":
				if (msg.stage != null) lastStage = Std.string(msg.stage);
			case "net_req":
				handleNetReq(msg);
			case "frame":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) {
					cb.onFrame(
						msg.seq ?? 0,
						msg.w ?? 0,
						msg.h ?? 0,
						msg.s ?? 1.0,
						msg.handle,
						msg.bg ?? 0xFFFFFFFF,
						msg.cursor ?? "default",
						msg.file
					);
				}
			case "cursor":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onCursor(msg.cursor ?? "default");
			case "copy":
				var cb = pages.get(msg.pid ?? 0);
				if (cb != null && msg.text != null) cb.onCopy(Std.string(msg.text));
			case "state":
				var pageId:Int = msg.pid ?? 0;
				if (msg.stage != null) lastStage = Std.string(msg.stage);
				var cb = pages.get(pageId);
				if (cb != null) cb.onState(msg);
			case "devtools":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onDevtools(msg.port ?? 0, msg.targetId ?? "");
			case "link":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onLink(msg.url ?? "", msg.newTab == true, submitted(msg));
			case "frame_nav":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null && cb.onFrameNav != null) cb.onFrameNav(msg.key ?? "", msg.url ?? "", msg.prev ?? "");
			case "find":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onFind(msg.active ?? 0, msg.total ?? 0);
			case "download":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onDownload(msg.url ?? "", msg.filename ?? "", msg.mime ?? "");
			case "iframes":
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null && msg.frames != null) cb.onIframes(msg.frames);
			case "cookie_set":
				var u:String = msg.url ?? "";
				var raw:String = msg.raw ?? "";
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				var pageTs = cb != null ? SiteStore.topSiteOf(cb.getUrl()) : null;
				if (u != "" && raw != "") network.setCookieFromScript(u, raw, pageTs);
			case "cookie_resp":
				var u:String = msg.url ?? "";
				var raw:String = msg.raw ?? "";
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				var pageUrl = cb != null ? cb.getUrl() : "";
				var pageTs = pageUrl != "" ? SiteStore.topSiteOf(pageUrl) : null;
				if (u != "" && raw != "") {
					network.storeResponseCookies(u, [["Set-Cookie", raw]], pageTs);
					if (cb != null && pageId > 0 && pageUrl != "" && SiteStore.originOf(u) == SiteStore.originOf(pageUrl)) {
						send(Protocol.cmdCookieSync(pageId, network.cookieHeaderFor(pageUrl, false, pageTs)));
					}
				}
			case "fetch_req":
				handleFetchReq(msg);
			case "err":
				var m:String = msg.msg ?? "";
				if (m != "") {
					recentErrors.push(m);
					if (recentErrors.length > 40) recentErrors.shift();
				}
				var pageId:Int = msg.pid ?? 0;
				var cb = pages.get(pageId);
				if (cb != null) cb.onErr(m);
			case _:
		}
	}

	static function submitted(msg:Dynamic):Navigation {
		var from:String = msg.from ?? "", body:Null<String> = msg.body;
		return {initiator: from == "" ? "about:blank" : from, body: body == null ? null : Base64.decode(body), contentType: msg.ct ?? ""};
	}

	function handleFetchReq(msg:Dynamic) {
		var rid:Int = msg.rid ?? 0;
		var url:String = msg.url ?? "";
		if (rid <= 0 || url == "") return;
		var method:String = msg.method ?? "GET";
		var headerList:Array<Array<String>> = msg.headers != null ? cast msg.headers : [];
		var bodyB64:Null<String> = msg.body;
		var body:Null<Bytes> = bodyB64 != null && bodyB64 != "" ? try Base64.decode(bodyB64) catch (_:Dynamic) null : null;
		var kind:String = msg.kind ?? "Fetch";
		Async.launch(_ -> {
			try {
				var r = helder.web.async.http.Client.request(url, {
					method: method,
					headerList: headerList,
					body: body,
					followRedirects: false,
					kind: kind
				});
				if (!dead && !destroying) {
					var b64 = r.body != null && r.body.length > 0 ? Base64.encode(r.body) : null;
					send(Protocol.cmdFetchRes(rid, true, r.status, r.statusText, r.url, r.redirected, r.headerList, b64, null));
				}
			} catch (e:Dynamic) {
				if (!dead && !destroying) {
					send(Protocol.cmdFetchRes(rid, false, 0, "", url, false, [], null, Std.string(e)));
				}
			}
		});
	}

	function handleNetReq(msg:Dynamic) {
		var rid:Int = msg.rid ?? 0;
		var pid:Int = msg.pid ?? 0;
		var url:String = msg.url ?? "";
		var kind:String = msg.kind ?? "Other";
		var nocache:Bool = msg.nocache == true;
		if (rid <= 0 || url == "") return;
		if (kind == "Cookie" || kind.startsWith("Cookie:")) {
			var cb = pid > 0 ? pages.get(pid) : null;
			var pageUrl = cb != null ? cb.getUrl() : "";
			var pageTs = pageUrl != "" ? SiteStore.topSiteOf(pageUrl) : null;
			var foreign = kind.startsWith("Cookie:") ? kind.substr(7) : "";
			var ck = network.cookieHeaderFor(url, true, pageTs, foreign);
			send(Protocol.cmdNetRes(rid, true, 200, "text/plain", url, Base64.encode(Bytes.ofString(ck)), null));
			return;
		}
		var nav:Null<Navigation> = null, id:Int = msg.nav ?? 0;
		if (id > 0) {
			var last = navigations.get(pid);
			// (one given up for a later one: its answer goes nowhere)
			if (last == null || last.id != id) return send(Protocol.cmdNetRes(rid, false, 0, "", url, null, "cancelled"));
			nav = last.nav;
			// (a form is sent once: a reload asks for the page)
			if (nav.body != null) navigations.set(pid, {id: id, nav: {initiator: nav.initiator, user: nav.user, embedded: nav.embedded}});
		} else if (msg.body != null) {
			// (its page reads the answer: its own origin's alone)
			if (SiteStore.originOf(url) != SiteStore.originOf(pages.get(pid)?.getUrl() ?? "")) return send(Protocol.cmdNetRes(rid, false, 0, "", url, null, "another origin"));
			nav = submitted(msg);
		}
		Async.launch(_ -> {
			var cb = pid > 0 ? pages.get(pid) : null;
			var initiator = cb != null ? cb.getUrl() : null;
			var res = network.fetchAsync(url, kind, nocache, initiator, nav);
			if (!dead && !destroying) {
				if (res.bytes != null && kind == "Document" && pid > 0) {
					var ts = SiteStore.topSiteOf(res.finalUrl);
					var origin = SiteStore.originOf(res.finalUrl);
					var sdir = (ts != "" && origin != "") ? network.siteStore.originDir(ts, origin) : "";
					send(Protocol.cmdSiteTrustState(pid, ts, network.siteStore.isTrusted(ts), sdir, false));
					send(Protocol.cmdCookieSync(pid, network.cookieHeaderFor(res.finalUrl, false, ts)));
				}
				var header:Dynamic = {
					t: "net_res",
					rid: rid,
					ok: res.ok,
					status: res.status,
					ct: res.ct,
					url: res.finalUrl,
					err: res.err != "" ? res.err : null,
					cd: res.cd != null && res.cd != "" ? res.cd : null
				};
				sendBinary(header, res.bytes);
			}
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
