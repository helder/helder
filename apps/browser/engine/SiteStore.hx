package engine;

import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Path;
import helder.web.storage.Paths;

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.Platform;
import hxmc.unsafe.*;
#end

using StringTools;

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
@:hxmc.c @:hxmc.fast extern class SiteStorePosix {
	static function getpid():Int;
	static function kill(pid:Int, sig:Int):Int;
}

@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") extern class SiteStoreWin {
	static function GetCurrentProcessId():Int;
	static function OpenProcess(access:Int, inheritHandle:Int, pid:Int):Ptr;
	static function GetExitCodeProcess(handle:Ptr, exitCode:Ptr):Int;
	static function CloseHandle(handle:Ptr):Int;
	static function GetLastError():Int;
}
#end

// Unified per-top-level-site (eTLD+1) storage manager for cookies, localStorage,
// and future IndexedDB data. Every site starts ephemeral (stored under a session
// temp directory and wiped when its last tab closes or the browser exits) and
// can be live-promoted to persistent storage ("Save site") or revoked & wiped
// ("Forget site").
@:typescript
class SiteStore {
	static inline var SESSION_PREFIX = "helder-browser-";

	public static var shared(get, never):SiteStore;
	static var _shared:Null<SiteStore> = null;

	static function get_shared():SiteStore {
		if (_shared == null) _shared = new SiteStore();
		return _shared;
	}

	@:typescript public final persistentRoot:String;
	@:typescript public final ephemeralRoot:String;
	@:typescript public var clearOnClose:Bool = true;

	final trusted = new Map<String, Bool>();
	final tabCounts = new Map<String, Int>();

	@:typescript public function new(?persistentRoot:String, ?ephemeralRoot:String) {
		var customEphemeral = ephemeralRoot != null && ephemeralRoot.trim() != "";
		var tmpBase = resolveTmpDir();
		this.ephemeralRoot = customEphemeral
			? trimTrailingSlashes(ephemeralRoot.trim())
			: Path.join([tmpBase, SESSION_PREFIX + Std.string(currentPid())]);

		if (persistentRoot != null && persistentRoot.trim() != "") {
			this.persistentRoot = trimTrailingSlashes(persistentRoot.trim());
		} else {
			this.persistentRoot = resolveDefaultPersistentRoot(this.ephemeralRoot);
		}

		if (!customEphemeral) {
			sweepDeadSessions(tmpBase);
		}
		loadTrusted();
	}

	// ---- Site & Origin Extraction ----

	// Extracts the normalized top-level site (eTLD+1) for a URL:
	//   https://auth.linear.app/x -> "linear.app"
	//   https://sub.bbc.co.uk/a   -> "bbc.co.uk"
	//   http://localhost:3000/a   -> "localhost"
	//   http://127.0.0.1:8080/a   -> "127.0.0.1"
	//   file:///path/to/a.html    -> "local"
	//   about:blank / data: / ""  -> ""
	@:typescript public static function topSiteOf(url:String):String {
		if (url == null) return "";
		var s = url.trim();
		if (s == "") return "";
		var sk = SiteKey.ofUrl(s);
		if (sk == "file:") return "local";
		if (sk == "about:blank" || sk.startsWith("opaque:")) return "";
		var sep = sk.indexOf("://");
		if (sep < 0) return "";
		return sk.substr(sep + 3).toLowerCase();
	}

	// Extracts the normalized origin (scheme://host[:port], stripping default ports).
	@:typescript public static function originOf(url:String):String {
		if (url == null) return "";
		var s = url.trim();
		if (s == "") return "";
		var lower = s.toLowerCase();
		if (lower.startsWith("file:")) return "file://local";
		var sep = s.indexOf("://");
		if (sep <= 0) return "";
		var scheme = s.substr(0, sep).toLowerCase();
		if (scheme != "http" && scheme != "https" && scheme != "ws" && scheme != "wss") return "";

		var start = sep + 3;
		var end = s.length;
		for (i in start...s.length) {
			var c = s.charCodeAt(i);
			if (c == '/'.code || c == '?'.code || c == '#'.code) {
				end = i;
				break;
			}
		}
		var authority = s.substr(start, end - start);
		var at = authority.lastIndexOf("@");
		if (at >= 0) authority = authority.substr(at + 1);
		if (authority == "") return "";

		var host:String;
		var portStr = "";
		if (authority.startsWith("[")) {
			var close = authority.indexOf("]");
			if (close < 0) return "";
			host = authority.substr(0, close + 1).toLowerCase();
			if (close + 1 < authority.length && authority.charCodeAt(close + 1) == ':'.code) {
				portStr = authority.substr(close + 2);
			}
		} else {
			var colon = authority.lastIndexOf(":");
			if (colon >= 0) {
				host = authority.substr(0, colon).toLowerCase();
				portStr = authority.substr(colon + 1);
			} else {
				host = authority.toLowerCase();
			}
		}
		while (host.endsWith(".")) host = host.substr(0, host.length - 1);
		if (host == "") return "";
		if (((scheme == "http" || scheme == "ws") && portStr == "80")
			|| ((scheme == "https" || scheme == "wss") && portStr == "443")) {
			portStr = "";
		}
		return portStr != "" ? '$scheme://$host:$portStr' : '$scheme://$host';
	}

	public static inline function hashKey(key:String):String {
		return Sha256.encode(key).substr(0, 32);
	}

	// ---- Directory Paths ----

	public inline function persistentSitesDir():String {
		return Path.join([persistentRoot, "sites"]);
	}

	public inline function ephemeralSitesDir():String {
		return Path.join([ephemeralRoot, "sites"]);
	}

	@:typescript public inline function persistentSiteDir(topSite:String):String {
		return Path.join([persistentSitesDir(), hashKey(normalizeTopSite(topSite))]);
	}

	@:typescript public inline function ephemeralSiteDir(topSite:String):String {
		return Path.join([ephemeralSitesDir(), hashKey(normalizeTopSite(topSite))]);
	}

	@:typescript public function siteDir(topSite:String):String {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return "";
		return isTrusted(ts) ? persistentSiteDir(ts) : ephemeralSiteDir(ts);
	}

	@:typescript public function originDirPath(topSite:String, origin:String):String {
		var sdir = siteDir(topSite);
		if (sdir == "" || origin == null || origin.trim() == "") return "";
		return Path.join([sdir, hashKey(origin.trim().toLowerCase())]);
	}

	@:typescript public function originDir(topSite:String, origin:String):String {
		var dir = originDirPath(topSite, origin);
		if (dir != "") ensureDirRecursive(dir);
		return dir;
	}

	@:typescript public function idbDir(topSite:String, origin:String):String {
		var odir = originDir(topSite, origin);
		if (odir == "") return "";
		var dir = Path.join([odir, "idb"]);
		ensureDirRecursive(dir);
		return dir;
	}

	// ---- Trust & Lifecycle API ----

	@:typescript public function isTrusted(topSite:String):Bool {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return false;
		return trusted.exists(ts);
	}

	@:typescript public function listTrusted():Array<String> {
		var out = [for (k in trusted.keys()) k];
		out.sort(Reflect.compare);
		return out;
	}

	@:typescript public function trustSite(topSite:String):Bool {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return false;
		#if sys
		var src = ephemeralSiteDir(ts);
		var dst = persistentSiteDir(ts);
		ensureDirRecursive(persistentSitesDir());
		if (safeExists(src)) {
			if (!safeExists(dst)) {
				var moved = try {
					sys.FileSystem.rename(src, dst);
					true;
				} catch (_:Dynamic) {
					false;
				};
				if (!moved) {
					copyDirRecursive(src, dst);
					deleteDirRecursive(src);
				}
			} else {
				copyDirRecursive(src, dst);
				deleteDirRecursive(src);
			}
		} else {
			ensureDirRecursive(dst);
		}
		#end
		trusted.set(ts, true);
		saveTrusted();
		return true;
	}

	@:typescript public function forgetSite(topSite:String):Bool {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return false;
		var existed = trusted.remove(ts);
		if (existed) saveTrusted();
		#if sys
		deleteDirRecursive(persistentSiteDir(ts));
		deleteDirRecursive(ephemeralSiteDir(ts));
		#end
		return true;
	}

	@:typescript public function clearSiteData(topSite:String):Bool {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return false;
		#if sys
		deleteDirRecursive(persistentSiteDir(ts));
		deleteDirRecursive(ephemeralSiteDir(ts));
		if (isTrusted(ts)) ensureDirRecursive(persistentSiteDir(ts));
		#end
		return true;
	}

	@:typescript public function siteDataSizeBytes(topSite:String):Int {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return 0;
		#if sys
		var dir = siteDir(ts);
		if (dir == "" || !safeExists(dir)) return 0;
		return dirSizeRecursive(dir);
		#else
		return 0;
		#end
	}

	#if sys
	static function dirSizeRecursive(dir:String):Int {
		var total = 0;
		var entries = try sys.FileSystem.readDirectory(dir) catch (_:Dynamic) null;
		if (entries == null) return 0;
		for (name in entries) {
			var p = Path.join([dir, name]);
			var isDir = try sys.FileSystem.isDirectory(p) catch (_:Dynamic) false;
			if (isDir) {
				total += dirSizeRecursive(p);
			} else {
				var st = try sys.FileSystem.stat(p) catch (_:Dynamic) null;
				if (st != null && st.size > 0) total += st.size;
			}
		}
		return total;
	}
	#end

	@:typescript public function retainTab(topSite:String):Void {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return;
		var cur = tabCounts.get(ts) ?? 0;
		tabCounts.set(ts, cur + 1);
	}

	// Decrements active tab count for topSite. When the last tab for an untrusted
	// site closes, wipes its ephemeral directory and returns true (signaling
	// NetworkService to purge in-memory cookies for that site).
	@:typescript public function releaseTab(topSite:String):Bool {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return false;
		var cur = tabCounts.get(ts) ?? 0;
		if (cur <= 1) {
			tabCounts.remove(ts);
			if (clearOnClose && !isTrusted(ts)) {
				#if sys
				deleteDirRecursive(ephemeralSiteDir(ts));
				#end
				return true;
			}
			return false;
		}
		tabCounts.set(ts, cur - 1);
		return false;
	}

	public function tabCount(topSite:String):Int {
		var ts = normalizeTopSite(topSite);
		if (ts == "") return 0;
		return tabCounts.get(ts) ?? 0;
	}

	// Wipes the entire ephemeral session root on browser shutdown.
	@:typescript public function cleanup():Void {
		tabCounts.clear();
		#if sys
		deleteDirRecursive(ephemeralRoot);
		#end
	}

	// ---- Persistence of trusted.json ----

	function trustedFilePath():String {
		return Path.join([persistentRoot, "trusted.json"]);
	}

	function loadTrusted():Void {
		#if sys
		var path = trustedFilePath();
		if (!safeExists(path)) return;
		var text = try sys.io.File.getContent(path) catch (_:Dynamic) null;
		if (text == null || text.trim() == "") return;
		try {
			var parsed:Dynamic = Json.parse(text);
			var list:Null<Array<Dynamic>> = null;
			if (Std.isOfType(parsed, Array)) {
				list = cast parsed;
			} else if (parsed != null && Std.isOfType(parsed.sites, Array)) {
				list = cast parsed.sites;
			}
			if (list != null) {
				for (item in list) {
					if (Std.isOfType(item, String)) {
						var ts = normalizeTopSite(cast item);
						if (ts != "") trusted.set(ts, true);
					}
				}
			}
		} catch (_:Dynamic) {}
		#end
	}

	function saveTrusted():Void {
		#if sys
		var list = listTrusted();
		atomicWriteString(trustedFilePath(), Json.stringify(list));
		#end
	}

	// ---- Stale Ephemeral Session Sweep ----

	public static function sweepDeadSessions(?tmpBase:String):Void {
		#if sys
		var base = (tmpBase != null && tmpBase != "") ? tmpBase : resolveTmpDir();
		if (!safeExists(base)) return;
		var myPid = currentPid();
		var entries = try sys.FileSystem.readDirectory(base) catch (_:Dynamic) return;
		for (name in entries) {
			if (!name.startsWith(SESSION_PREFIX)) continue;
			var pidStr = name.substr(SESSION_PREFIX.length);
			var pid = parsePositiveInt(pidStr);
			if (pid <= 0 || pid == myPid) continue;
			if (!isPidAlive(pid)) {
				deleteDirRecursive(Path.join([base, name]));
			}
		}
		#end
	}

	// ---- Filesystem & Platform Helpers ----

	@:typescript public static function atomicWriteString(path:String, content:String):Bool {
		#if sys
		if (path == null || path == "") return false;
		var dir = Path.directory(path);
		if (dir != null && dir != "") ensureDirRecursive(dir);
		var tmp = path + ".tmp";
		return try {
			sys.io.File.saveContent(tmp, content);
			#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
			if (Platform.os() == 2 && safeExists(path)) {
				try sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
			}
			#end
			sys.FileSystem.rename(tmp, path);
			true;
		} catch (_:Dynamic) {
			try if (safeExists(tmp)) sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
			false;
		};
		#else
		return false;
		#end
	}

	@:typescript public static function ensureDirRecursive(dir:String):Void {
		#if sys
		if (dir == null || dir == "") return;
		var clean = trimTrailingSlashes(dir);
		if (clean == "" || safeExists(clean)) return;
		var parent = Path.directory(clean);
		if (parent != null && parent != "" && parent != clean) {
			ensureDirRecursive(parent);
		}
		try {
			if (!sys.FileSystem.exists(clean)) sys.FileSystem.createDirectory(clean);
		} catch (_:Dynamic) {}
		#end
	}

	public static function copyDirRecursive(src:String, dst:String):Void {
		#if sys
		if (!safeExists(src)) return;
		ensureDirRecursive(dst);
		var entries = try sys.FileSystem.readDirectory(src) catch (_:Dynamic) return;
		for (name in entries) {
			var s = Path.join([src, name]);
			var d = Path.join([dst, name]);
			if (safeIsDir(s)) {
				copyDirRecursive(s, d);
			} else {
				try {
					var bytes = sys.io.File.getBytes(s);
					sys.io.File.saveBytes(d, bytes);
				} catch (_:Dynamic) {}
			}
		}
		#end
	}

	@:typescript public static function deleteDirRecursive(dir:String):Void {
		#if sys
		if (dir == null || dir == "" || dir == "/" || !safeExists(dir)) return;
		if (!safeIsDir(dir)) {
			try sys.FileSystem.deleteFile(dir) catch (_:Dynamic) {}
			return;
		}
		var entries = try sys.FileSystem.readDirectory(dir) catch (_:Dynamic) [];
		for (name in entries) {
			var full = Path.join([dir, name]);
			if (safeIsDir(full)) {
				deleteDirRecursive(full);
			} else {
				try sys.FileSystem.deleteFile(full) catch (_:Dynamic) {}
			}
		}
		try sys.FileSystem.deleteDirectory(dir) catch (_:Dynamic) {}
		#end
	}

	static inline function normalizeTopSite(topSite:String):String {
		return topSite == null ? "" : topSite.trim().toLowerCase();
	}

	static function resolveDefaultPersistentRoot(ephemeralFallback:String):String {
		#if sys
		var helderHome = Sys.getEnv("HELDER_HOME");
		var hasHelderHome = helderHome != null && helderHome.trim() != "";
		var isHeadlessEnv = Sys.getEnv("HELDER_HEADLESS") != null && Sys.getEnv("HELDER_HEADLESS") != "";
		#if helder.headless
		isHeadlessEnv = true;
		#end
		if (isHeadlessEnv && !hasHelderHome) {
			return Path.join([ephemeralFallback, "persistent"]);
		}
		var dataDir = Paths.data();
		if (dataDir != null && dataDir.trim() != "") {
			return Path.join([trimTrailingSlashes(dataDir.trim()), "browser"]);
		}
		#end
		return Path.join([ephemeralFallback, "persistent"]);
	}

	static function resolveTmpDir():String {
		#if sys
		var tmp = Sys.getEnv("TMPDIR");
		if (tmp == null || tmp == "") tmp = Sys.getEnv("TEMP");
		if (tmp == null || tmp == "") tmp = Sys.getEnv("TMP");
		if (tmp == null || tmp == "") tmp = "/tmp";
		return trimTrailingSlashes(tmp);
		#else
		return "/tmp";
		#end
	}

	static function trimTrailingSlashes(p:String):String {
		var s = p;
		while (s.length > 1 && (s.endsWith("/") || s.endsWith("\\"))) {
			if (s.length == 3 && s.charCodeAt(1) == ':'.code) break;
			s = s.substr(0, s.length - 1);
		}
		return s;
	}

	static function safeExists(p:String):Bool {
		#if sys
		return try sys.FileSystem.exists(p) catch (_:Dynamic) false;
		#else
		return false;
		#end
	}

	static function safeIsDir(p:String):Bool {
		#if sys
		return try sys.FileSystem.isDirectory(p) catch (_:Dynamic) false;
		#else
		return false;
		#end
	}

	static function parsePositiveInt(s:String):Int {
		if (s == null || s.length == 0) return -1;
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c < '0'.code || c > '9'.code) return -1;
		}
		var n = Std.parseInt(s);
		return n != null && n > 0 ? n : -1;
	}

	@:typescript public static function pathExists(p:String):Bool {
		return safeExists(p);
	}

	@:typescript public static function readText(p:String):String {
		#if sys
		return try sys.io.File.getContent(p) catch (_:Dynamic) "";
		#else
		return "";
		#end
	}

	@:typescript public static function tempTestDir(tag:String):String {
		// wasm sees only its working directory (preopened), not /tmp
		var tmp = #if (hxmc.target == "wasm32-wasi") "bin/test" #else resolveTmpDir() #end;
		var dir = Path.join([tmp, 'helder-sitestore-test-$tag-${currentPid()}-${Math.round(haxe.Timer.stamp() * 1000000)}']);
		ensureDirRecursive(dir);
		return dir;
	}

	@:typescript public static function currentPid():Int {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		return Platform.os() == Platform.WINDOWS ? SiteStoreWin.GetCurrentProcessId() : SiteStorePosix.getpid();
		#else
		return 1;
		#end
	}

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	@:hxmc.unsafe(gc)
	static function winPidAlive(pid:Int):Bool {
		// PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
		var h = SiteStoreWin.OpenProcess(0x1000, 0, pid);
		if (h.isNull()) {
			// ERROR_ACCESS_DENIED (5) means the process exists with higher privilege
			return SiteStoreWin.GetLastError() == 5;
		}
		var alive = Arena.scopedValue(a -> {
			var code = a.alloc(4, 4);
			Mem.setI32(code, 0, 0);
			var ok = SiteStoreWin.GetExitCodeProcess(h, code) != 0;
			// STILL_ACTIVE = 259
			ok && Mem.getI32(code, 0) == 259;
		});
		SiteStoreWin.CloseHandle(h);
		return alive;
	}
	#end

	static function isPidAlive(pid:Int):Bool {
		if (pid <= 0) return false;
		if (pid == currentPid()) return true;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		return Platform.os() == Platform.WINDOWS ? winPidAlive(pid) : SiteStorePosix.kill(pid, 0) == 0;
		#else
		return true;
		#end
	}
}
