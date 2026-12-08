package engine;

import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Path;
import helder.core.async.Async;

using StringTools;

typedef UpdateState = {
	var status:String;
	var currentVersion:String;
	var currentSha:String;
	var latestVersion:String;
	var latestSha:String;
	var downloadUrl:String;
	var notesUrl:String;
	var sha256:String;
	var downloadedPath:String;
	var error:String;
}

// Non-blocking boot & on-demand SHA update checker, downloader, and restarter.
@:typescript
class UpdateChecker {
	static inline var DEFAULT_MANIFEST_URL = "https://github.com/helder/helder/releases/download/alpha/latest.json";

	static var bootScheduled:Bool = false;
	static var checking:Bool = false;
	static final listeners:Array<UpdateState->Void> = [];

	static var currentState:UpdateState = {
		status: "idle",
		currentVersion: BuildInfo.version(),
		currentSha: BuildInfo.sha(),
		latestVersion: "",
		latestSha: "",
		downloadUrl: "",
		notesUrl: "",
		sha256: "",
		downloadedPath: "",
		error: ""
	};

	static function manifestUrl():String {
		var overrideUrl = Sys.getEnv("HELDER_UPDATE_URL");
		return (overrideUrl != null && overrideUrl.trim() != "") ? overrideUrl.trim() : DEFAULT_MANIFEST_URL;
	}

	@:typescript public static function state():UpdateState {
		return copyState(currentState);
	}

	@:typescript public static function subscribe(cb:UpdateState->Void):Void {
		if (cb != null) listeners.push(cb);
	}

	@:typescript public static function checkOnBoot():Void {
		if (BuildInfo.isHeadless()) return;
		if (bootScheduled) return;
		bootScheduled = true;
		// (the program an update took the place of)
		if (Sys.systemName() == "Windows") try sys.FileSystem.deleteFile(Sys.programPath() + ".old") catch (_:Dynamic) {}
		// (a checkout's build is mostly newer than the last release: asked in Settings alone)
		if (!BuildInfo.released() && Sys.getEnv("HELDER_UPDATE_URL") == null) return;
		Async.launch(_ -> {
			Async.delay(1.5);
			runCheck(true);
		});
	}

	@:typescript public static function checkNow():Void {
		if (checking || currentState.status == "downloading") return;
		currentState.status = "checking";
		currentState.downloadedPath = "";
		currentState.error = "";
		notify();
		Async.launch(_ -> {
			runCheck(false);
		});
	}

	@:typescript public static function downloadUpdate():Void {
		if (currentState.status != "available" || currentState.downloadUrl == "") return;
		var url = currentState.downloadUrl;
		var expectedSha256 = currentState.sha256;
		var tagSha = currentState.latestSha != "" ? currentState.latestSha : "latest";
		currentState.status = "downloading";
		currentState.error = "";
		notify();
		Async.launch(_ -> {
			runDownload(url, expectedSha256, tagSha);
		});
	}

	@:typescript public static function applyAndRestart():Bool {
		if (currentState.status != "ready" || currentState.downloadedPath == "") return false;
		var path = currentState.downloadedPath;
		if (!(try sys.FileSystem.exists(path) catch (_:Dynamic) false)) {
			currentState.status = "error";
			currentState.error = "Downloaded update file not found";
			notify();
			return false;
		}

		var os = Sys.systemName();
		if (os == "Mac") {
			var exe = try Sys.programPath() catch (_:Dynamic) "";
			var marker = ".app/Contents/MacOS/";
			var idx = exe.indexOf(marker);
			if (idx > 0) {
				var appPath = exe.substr(0, idx + 4);
				var script = '(sleep 0.5; '
					+ 'TMP_DIR="$$(mktemp -d /tmp/helder-upd.XXXXXX)"; '
					+ 'if ditto -xk "$$1" "$$TMP_DIR"; then '
					+ '  NEW_APP="$$(find "$$TMP_DIR" -maxdepth 2 -name "*.app" -type d | head -n 1)"; '
					+ '  if [ -n "$$NEW_APP" ]; then '
					+ '    rm -rf "$$2.old"; '
					+ '    mv "$$2" "$$2.old" && mv "$$NEW_APP" "$$2" && rm -rf "$$2.old"; '
					+ '    open -n "$$2"; '
					+ '  fi; '
					+ 'fi; '
					+ 'rm -rf "$$TMP_DIR" "$$1") </dev/null >/dev/null 2>&1 &';
				try {
					new sys.io.Process("/bin/sh", ["-c", script, "_", path, appPath]);
					return true;
				} catch (_:Dynamic) {
					return false;
				}
			}
		}

		if (os == "Windows" && path.toLowerCase().endsWith(".exe") && replaceExe(path)) return true;

		// Non-bundled dev run, or Linux: reveal the downloaded archive instead of replacing the running binary.
		revealArchive(path, os);
		return false;
	}

	// Windows: a running program can be renamed, not written: the new one put in its place and started (by the shell,
	// so that it outlives this one); all as it was where it can't be
	static function replaceExe(path:String):Bool {
		var exe = Sys.programPath(), old = exe + ".old";
		try {
			if (sys.FileSystem.exists(old)) sys.FileSystem.deleteFile(old);
			sys.FileSystem.rename(exe, old);
		} catch (_:Dynamic) {
			return false;
		}
		try {
			sys.io.File.copy(path, exe);
			new sys.io.Process("explorer", [haxe.io.Path.normalize(exe).split("/").join(String.fromCharCode(92))]);
			try sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
			return true;
		} catch (_:Dynamic) {
			try sys.FileSystem.deleteFile(exe) catch (_:Dynamic) {}
			try sys.FileSystem.rename(old, exe) catch (_:Dynamic) {}
			return false;
		}
	}

	// (the system's: Haxe's own takes half a minute of a release, its garbage stopping every thread)
	static function sha256(b:haxe.io.Bytes):String {
		var c = helder.web.crypto.CryptoBackend.CryptoBackends.current();
		return (c.available() ? c.digest("SHA-256", b) : Sha256.make(b)).toHex().toLowerCase();
	}

	// f on a thread of its own, the window's frames going on
	@:coroutine static function aside(f:Void->String):String {
		var answers = new sys.thread.Deque<{value:Null<String>, error:Null<String>}>();
		sys.thread.Thread.create(() -> {
			var a = try {value: f(), error: null} catch (e:Dynamic) {value: null, error: Std.string(e)};
			answers.add(a);
		});
		var a = null;
		while ((a = answers.pop(false)) == null) Async.delay(0.03);
		if (a.error != null) throw a.error;
		return a.value;
	}

	static function revealArchive(path:String, os:String):Void {
		try {
			if (os == "Mac") {
				new sys.io.Process("open", ["-R", path]);
			} else if (os == "Windows") {
				new sys.io.Process("explorer", ["/select," + path]);
			} else {
				new sys.io.Process("xdg-open", [Path.directory(path)]);
			}
		} catch (_:Dynamic) {}
	}

	static function stagingDir():String {
		var isWin = Sys.systemName() == "Windows";
		var raw = if (isWin) {
			Sys.getEnv("TEMP") ?? Sys.getEnv("TMP") ?? DownloadManager.downloadsDir();
		} else {
			Sys.getEnv("TMPDIR") ?? "/tmp";
		};
		var dir = raw.trim();
		while (dir.length > 1 && (dir.endsWith("/") || dir.endsWith("\\"))) {
			dir = dir.substr(0, dir.length - 1);
		}
		return dir != "" ? dir : (isWin ? DownloadManager.downloadsDir() : "/tmp");
	}

	static function sanitizeTag(tag:String):String {
		var buf = new StringBuf();
		for (i in 0...tag.length) {
			var c = tag.charCodeAt(i);
			if (c == null) continue;
			if ((c >= '0'.code && c <= '9'.code)
				|| (c >= 'a'.code && c <= 'z'.code)
				|| (c >= 'A'.code && c <= 'Z'.code)
				|| c == '-'.code || c == '_'.code) {
				buf.addChar(c);
			}
		}
		var out = buf.toString();
		return out != "" ? out : "latest";
	}

	static function archiveExtension(url:String):String {
		var clean = url;
		var q = clean.indexOf("?");
		if (q >= 0) clean = clean.substr(0, q);
		var low = clean.toLowerCase();
		if (low.endsWith(".tar.gz")) return ".tar.gz";
		if (low.endsWith(".dmg")) return ".dmg";
		if (low.endsWith(".exe")) return ".exe";
		return ".zip";
	}

	@:coroutine static function runDownload(url:String, expectedSha256:String, tagSha:String):Void {
		try {
			var res = SitePool.shared.network.fetchAsync(url, "update", true);
			if (res == null || !res.ok || res.bytes == null || res.bytes.length == 0) {
				currentState.status = "error";
				currentState.error = (res != null && res.err != "") ? res.err : "Download failed";
				notify();
				return;
			}

			if (expectedSha256 != "" && expectedSha256.length == 64) {
				var bytes = res.bytes;
				var actual = aside(() -> sha256(bytes));
				if (actual != expectedSha256.toLowerCase()) {
					currentState.status = "error";
					currentState.error = "Checksum mismatch";
					notify();
					return;
				}
			}

			var dir = stagingDir();
			SiteStore.ensureDirRecursive(dir);
			var filename = 'helder-update-${sanitizeTag(tagSha)}${archiveExtension(url)}';
			var destPath = Path.join([dir, filename]);
			var all = res.bytes;
			aside(() -> {
				sys.io.File.saveBytes(destPath, all);
				destPath;
			});

			currentState.downloadedPath = destPath;
			currentState.status = "ready";
			currentState.error = "";
		} catch (e:Dynamic) {
			currentState.status = "error";
			currentState.error = Std.string(e);
		}
		notify();
	}

	@:coroutine static function runCheck(silent:Bool):Void {
		if (checking) return;
		checking = true;
		try {
			var url = manifestUrl();
			var res = SitePool.shared.network.fetchAsync(url, "update", true);
			if (res == null || !res.ok || res.bytes == null || res.bytes.length == 0) {
				if (silent) {
					currentState.status = "idle";
					currentState.error = "";
				} else {
					currentState.status = "error";
					currentState.error = (res != null && res.err != "") ? res.err : "Could not reach update server";
				}
				checking = false;
				notify();
				return;
			}

			var parsed:Dynamic = try Json.parse(res.bytes.toString()) catch (_:Dynamic) null;
			if (parsed == null) {
				if (silent) {
					currentState.status = "idle";
					currentState.error = "";
				} else {
					currentState.status = "error";
					currentState.error = "Invalid update manifest";
				}
				checking = false;
				notify();
				return;
			}

			var latestVer:String = parsed.version != null ? Std.string(parsed.version).trim() : "";
			var latestSha:String = parsed.sha != null ? Std.string(parsed.sha).trim() : "";
			var notesUrl:String = parsed.notesUrl != null ? Std.string(parsed.notesUrl).trim() : "";
			var downloadUrl = "";
			var sha256 = "";

			var assets:Dynamic = parsed.assets;
			if (assets != null) {
				var plat = BuildInfo.platform();
				var asset:Dynamic = Reflect.field(assets, plat);
				if (asset != null) {
					if (asset.url != null) downloadUrl = Std.string(asset.url).trim();
					if (asset.sha256 != null) sha256 = Std.string(asset.sha256).trim();
				}
			}

			currentState.currentVersion = BuildInfo.version();
			currentState.currentSha = BuildInfo.sha();
			currentState.latestVersion = latestVer;
			currentState.latestSha = latestSha;
			currentState.downloadUrl = downloadUrl;
			currentState.notesUrl = notesUrl;
			currentState.sha256 = sha256;
			currentState.downloadedPath = "";
			currentState.error = "";

			var curSha = BuildInfo.sha();
			var hasUpdate = if (silent) {
				latestSha != "" && curSha != "dev" && latestSha != curSha;
			} else {
				latestSha != "" && latestSha != curSha;
			};

			currentState.status = hasUpdate ? "available" : "up-to-date";
		} catch (e:Dynamic) {
			if (silent) {
				currentState.status = "idle";
				currentState.error = "";
			} else {
				currentState.status = "error";
				currentState.error = Std.string(e);
			}
		}
		checking = false;
		notify();
	}

	static function notify():Void {
		var snap = copyState(currentState);
		for (cb in listeners.copy()) {
			try cb(snap) catch (_:Dynamic) {}
		}
	}

	static inline function copyState(s:UpdateState):UpdateState {
		return {
			status: s.status,
			currentVersion: s.currentVersion,
			currentSha: s.currentSha,
			latestVersion: s.latestVersion,
			latestSha: s.latestSha,
			downloadUrl: s.downloadUrl,
			notesUrl: s.notesUrl,
			sha256: s.sha256,
			downloadedPath: s.downloadedPath,
			error: s.error
		};
	}
}
