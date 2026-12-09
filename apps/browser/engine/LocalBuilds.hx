package engine;

import haxe.Json;
import haxe.io.Path;
import helder.web.crypto.Entropy;
import sys.FileSystem;

using StringTools;

typedef LocalBuild = {
	var folder:String;
	var base:String;
	var head:String;
	var branch:String;
	var changes:Array<String>;
	var dirty:Bool;
	var builtAt:String;
	// (its base is older than the build that runs)
	var older:Bool;
	// the page it was asked from ("": none), to try again on
	var url:String;
}

typedef LocalState = {
	// a local build runs
	var running:Bool;
	var head:String;
	var branch:String;
	var base:String;
	var changes:Array<String>;
	// the official app is kept to go back to
	var canGoBack:Bool;
	// the last switch didn't start: this is the build from before it
	var failed:Bool;
	// the page the build was asked from ("": none)
	var url:String;
}

// Ask an agent (Settings' Developer mode): the folders this browser hands a
// coding agent to build into (`bun run browser:fix <folder>`, which writes a
// tested app there and build.json last), and the switch to such a build.
// Only folders it handed out are looked at, for two days. A build is copied
// out of the temporary folder into the browser's data (builds/) and put in
// the app's place by the updater's swap (UpdateChecker.swapApp): the
// official app kept as builds/official.app (a local build replaced by
// another, builds/previous.app), the new one put back where it doesn't say
// it started within a minute. Called from the browser's own chrome alone.
@:typescript
class LocalBuilds {
	static inline var KEEP_MS = 2 * 24 * 3600 * 1000.0;

	static var bootState:Null<LocalState> = null;

	// a new folder to build into, remembered with the page it is asked from
	@:typescript public static function begin(url:String):String {
		var dir = Path.join([UpdateChecker.stagingDir(), 'helder-build-${BuildInfo.sha()}-${Entropy.bytes(16).toHex()}']);
		FileSystem.createDirectory(dir);
		var list = folders();
		list.push({path: dir, at: Date.now().getTime(), seen: "", url: url});
		save(list);
		return dir;
	}

	@:typescript public static function copy(text:String):Bool {
		for (w in @:privateAccess helder.app.ui.UiWindow.windows) {
			helder.app.os.Clipboard.write(w.window, text);
			return true;
		}
		return false;
	}

	// a build finished in a handed-out folder since the last look, each once
	@:typescript public static function poll():Null<LocalBuild> {
		var list = folders(), found:Null<LocalBuild> = null;
		for (f in list) {
			var b = read(f.path);
			if (b == null) continue;
			var key = b.head + " " + b.builtAt;
			if (key == f.seen) continue;
			f.seen = key;
			found = b;
			found.url = f.url;
			break;
		}
		save(list);
		return found;
	}

	// copied out of the temporary folder, swapped in, opened: "" (this program is to end now), else why not
	@:typescript public static function restart(folder:String):String {
		if (Sys.systemName() != "Mac") return "Switching to a local build works on macOS for now";
		if (!Lambda.exists(folders(), f -> f.path == folder)) return "Not a folder this browser handed out";
		var b = read(folder), app = appIn(folder);
		if (b != null) for (f in folders()) if (f.path == folder) b.url = f.url;
		if (b == null || app == null) return "The build is incomplete";
		if (UpdateChecker.bundle() == null || !UpdateChecker.replaceable()) return "Only an installed Helder Browser.app can switch builds";
		var dir = buildsDir(), incoming = '$dir/incoming.app';
		remove(incoming);
		if (Sys.command("ditto", [app, incoming]) != 0) return "Could not copy the build";
		var keep = current().running ? '$dir/previous.app' : '$dir/official.app';
		return swap(incoming, keep, b);
	}

	// the kept official app put back
	@:typescript public static function backToOfficial():String {
		var dir = buildsDir(), official = '$dir/official.app';
		if (!FileSystem.exists(official)) return "No official build kept: download it from helder.io";
		var incoming = '$dir/incoming.app';
		remove(incoming);
		if (!rename(official, incoming)) return "Could not move the official build";
		var error = swap(incoming, '$dir/previous.app', null);
		if (error != "") rename(incoming, official);
		return error;
	}

	// what runs, as the browser started
	@:typescript public static function current():LocalState {
		if (bootState != null) return bootState;
		var switching:Dynamic = parse(BrowserStore.getItem("switching"));
		var marker:String = switching?.marker ?? "";
		// (the swap's fallback marks it: UpdateChecker.swapApp)
		var failed = marker != "" && FileSystem.exists('$marker.failed');
		if (failed) BrowserStore.setItem("localBuild", switching.before ?? "");
		var local:Dynamic = parse(BrowserStore.getItem("localBuild"));
		var head:String = local?.head ?? "";
		var running = head != "" && BuildInfo.sha() != "dev" && head.startsWith(BuildInfo.sha());
		return bootState = {
			running: running,
			head: running ? head : "",
			branch: running ? local.branch ?? "" : "",
			base: running ? local.base ?? "" : "",
			changes: running && Std.isOfType(local.changes, Array) ? [for (c in (local.changes : Array<Dynamic>)) Std.string(c)] : [],
			canGoBack: running && FileSystem.exists('${buildsDir()}/official.app'),
			failed: failed,
			url: running && Std.isOfType(local.url, String) ? local.url : ""
		};
	}

	// the browser is up (its window, a page's process): a switch that waits for that is done
	@:typescript public static function started():Void {
		var state = current();
		var switching:Dynamic = parse(BrowserStore.getItem("switching"));
		if (switching == null) return;
		BrowserStore.setItem("switching", "");
		if (!state.running) BrowserStore.setItem("localBuild", "");
		var marker:String = switching.marker ?? "";
		if (!state.failed && marker != "") try sys.io.File.saveContent(marker, "") catch (_:Dynamic) {}
	}

	static function swap(incoming:String, keep:String, b:Null<LocalBuild>):String {
		remove(keep);
		var dir = buildsDir(), marker = '$dir/started-${Entropy.bytes(8).toHex()}';
		for (f in FileSystem.readDirectory(dir))
			if (f.startsWith("started-")) remove('$dir/$f');
		var before = BrowserStore.getItem("localBuild") ?? "";
		BrowserStore.setItem("switching", Json.stringify({marker: marker, before: before}));
		BrowserStore.setItem("localBuild", b == null ? "" : Json.stringify(b));
		BrowserStore.setItem("restoreOnce", "1");
		if (UpdateChecker.swapApp(incoming, keep, marker)) return "";
		BrowserStore.setItem("switching", "");
		BrowserStore.setItem("localBuild", before);
		BrowserStore.setItem("restoreOnce", "");
		return "Could not put the build in place";
	}

	static function read(folder:String):Null<LocalBuild> {
		var j:Dynamic = parse(try sys.io.File.getContent('$folder/build.json') catch (_:Dynamic) null);
		if (j == null || !Std.isOfType(j.head, String) || !Std.isOfType(j.base, String) || appIn(folder) == null) return null;
		var changes:Array<String> = Std.isOfType(j.changes, Array) ? [for (c in (j.changes : Array<Dynamic>)) Std.string(c)] : [];
		var baseTime:Float = Std.isOfType(j.baseTime, Float) ? j.baseTime : 0;
		return {
			folder: folder,
			base: j.base,
			head: j.head,
			branch: Std.isOfType(j.branch, String) ? j.branch : "",
			changes: changes,
			dirty: j.dirty == true,
			builtAt: Std.isOfType(j.builtAt, String) ? j.builtAt : "",
			older: baseTime > 0 && BuildInfo.commitTime() > 0 && baseTime < BuildInfo.commitTime(),
			url: ""
		};
	}

	static function appIn(folder:String):Null<String> {
		for (f in try FileSystem.readDirectory(folder) catch (_:Dynamic) [])
			if (f.endsWith(".app") && FileSystem.isDirectory('$folder/$f')) return '$folder/$f';
		return null;
	}

	// the remembered folders, those older than two days forgotten
	static function folders():Array<{path:String, at:Float, seen:String, url:String}> {
		var list:Array<Dynamic> = parse(BrowserStore.getItem("buildFolders")) ?? [];
		var now = Date.now().getTime();
		return [
			for (f in list)
				if (Std.isOfType(f.path, String) && Std.isOfType(f.at, Float) && now - f.at < KEEP_MS)
					{path: f.path, at: f.at, seen: Std.isOfType(f.seen, String) ? f.seen : "", url: Std.isOfType(f.url, String) ? f.url : ""}
		];
	}

	static function save(list:Array<{path:String, at:Float, seen:String, url:String}>)
		BrowserStore.setItem("buildFolders", Json.stringify(list));

	static function buildsDir():String {
		var dir = Path.join([helder.web.storage.Paths.data() ?? UpdateChecker.stagingDir(), "builds"]);
		SiteStore.ensureDirRecursive(dir);
		return dir;
	}

	static function parse(text:Null<String>):Dynamic
		return text == null || text == "" ? null : try Json.parse(text) catch (_:Dynamic) null;

	static function rename(from:String, to:String):Bool
		return try {
			FileSystem.rename(from, to);
			true;
		} catch (_:Dynamic) false;

	static function remove(path:String)
		if (FileSystem.exists(path)) Sys.command("rm", ["-rf", path]);
}
