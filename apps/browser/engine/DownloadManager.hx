package engine;

import haxe.io.Path;
import helder.core.async.Async;

using StringTools;

typedef DownloadItem = {
	var id:Int;
	var url:String;
	var filename:String;
	var path:String;
	var bytes:Int;
	var status:String;
	var error:String;
}

// Browser-process file download manager saving to ~/Downloads with filename
// sanitization, conflict deduplication, and reactive subscriber notifications.
@:typescript
class DownloadManager {
	static var nextId:Int = 1;
	static var lastItem:Null<DownloadItem> = null;
	static final listeners:Array<DownloadItem->Void> = [];

	@:typescript public static function downloadsDir():String {
		var isWin = Sys.systemName() == "Windows";
		var home = isWin ? (Sys.getEnv("USERPROFILE") ?? Sys.getEnv("HOME") ?? ".") : (Sys.getEnv("HOME") ?? ".");
		home = trimTrailingSlashes(home);
		return isWin ? (home + "\\Downloads") : (home + "/Downloads");
	}

	@:typescript public static function latest():Null<DownloadItem> {
		return lastItem != null ? copyItem(lastItem) : null;
	}

	@:typescript public static function subscribe(cb:DownloadItem->Void):Void {
		if (cb != null) listeners.push(cb);
	}

	@:typescript public static function start(url:String, ?filename:String):Int {
		var id = nextId++;
		var dir = downloadsDir();
		SiteStore.ensureDirRecursive(dir);

		var cleanName = sanitizeFilename(filename, url);
		var resolved = deduplicatePath(dir, cleanName);

		var item:DownloadItem = {
			id: id,
			url: url,
			filename: resolved.filename,
			path: resolved.path,
			bytes: 0,
			status: "downloading",
			error: ""
		};
		lastItem = item;
		notify(item);

		Async.launch(_ -> {
			try {
				var res = SitePool.shared.network.fetchAsync(url, "download", true);
				if (res != null && res.ok && res.bytes != null) {
					SiteStore.ensureDirRecursive(dir);
					var finalTarget = deduplicatePath(dir, cleanName);
					sys.io.File.saveBytes(finalTarget.path, res.bytes);
					item.filename = finalTarget.filename;
					item.path = finalTarget.path;
					item.bytes = res.bytes.length;
					item.status = "done";
					item.error = "";
				} else {
					item.status = "error";
					item.error = (res != null && res.err != "") ? res.err : "Download failed";
				}
			} catch (e:Dynamic) {
				item.status = "error";
				item.error = Std.string(e);
			}
			lastItem = item;
			notify(item);
		});

		return id;
	}

	static function notify(item:DownloadItem):Void {
		var snap = copyItem(item);
		for (cb in listeners.copy()) {
			try cb(snap) catch (_:Dynamic) {}
		}
	}

	static inline function copyItem(item:DownloadItem):DownloadItem {
		return {
			id: item.id,
			url: item.url,
			filename: item.filename,
			path: item.path,
			bytes: item.bytes,
			status: item.status,
			error: item.error
		};
	}

	static function trimTrailingSlashes(p:String):String {
		var s = p;
		while (s.length > 1 && (s.endsWith("/") || s.endsWith("\\"))) {
			s = s.substr(0, s.length - 1);
		}
		return s;
	}

	static function deriveFilenameFromUrl(url:String):String {
		if (url == null || url == "") return "download";
		var s = url.trim();
		var hash = s.indexOf("#");
		if (hash >= 0) s = s.substr(0, hash);
		var query = s.indexOf("?");
		if (query >= 0) s = s.substr(0, query);
		while (s.endsWith("/")) s = s.substr(0, s.length - 1);
		var slash = s.lastIndexOf("/");
		var base = slash >= 0 ? s.substr(slash + 1) : s;
		base = try StringTools.urlDecode(base) catch (_:Dynamic) base;
		return base.trim();
	}

	static function sanitizeFilename(raw:Null<String>, url:String):String {
		var candidate = raw != null ? raw.trim() : "";
		if (candidate == "") candidate = deriveFilenameFromUrl(url);

		// Strip any directory components
		var lastFwd = candidate.lastIndexOf("/");
		if (lastFwd >= 0) candidate = candidate.substr(lastFwd + 1);
		var lastBack = candidate.lastIndexOf("\\");
		if (lastBack >= 0) candidate = candidate.substr(lastBack + 1);

		// Remove control characters and path-unsafe / Windows-illegal characters
		var buf = new StringBuf();
		for (i in 0...candidate.length) {
			var c = candidate.charCodeAt(i);
			if (c == null || c < 32 || c == 127) continue;
			if (c == '/'.code || c == '\\'.code || c == ':'.code || c == '*'.code || c == '?'.code
				|| c == '"'.code || c == '<'.code || c == '>'.code || c == '|'.code) {
				buf.addChar('_'.code);
			} else {
				buf.addChar(c);
			}
		}
		var clean = buf.toString().replace("..", "").trim();
		while (clean.startsWith(".")) clean = clean.substr(1).trim();
		if (clean == "" || clean == "." || clean == "..") return "download";
		return clean;
	}

	static function deduplicatePath(dir:String, filename:String):{filename:String, path:String} {
		var direct = Path.join([dir, filename]);
		if (!(try sys.FileSystem.exists(direct) catch (_:Dynamic) false)) {
			return {filename: filename, path: direct};
		}
		var dot = filename.lastIndexOf(".");
		var stem = dot > 0 ? filename.substr(0, dot) : filename;
		var ext = dot > 0 ? filename.substr(dot) : "";
		for (n in 1...10000) {
			var nextName = '$stem ($n)$ext';
			var nextPath = Path.join([dir, nextName]);
			if (!(try sys.FileSystem.exists(nextPath) catch (_:Dynamic) false)) {
				return {filename: nextName, path: nextPath};
			}
		}
		var fallback = '$stem (${Math.round(Date.now().getTime())})$ext';
		return {filename: fallback, path: Path.join([dir, fallback])};
	}
}
