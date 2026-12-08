package helder.web.storage;

import helder.core.Seal;
import hxmc.Platform;
import hxmc.unsafe.*;

// The Web Storage interface (localStorage): strings by key kept between
// runs, an app's settings, a game's save. Storage.local is the app's own
// (TypeScript's localStorage), in its data folder (Paths.data():
// localStorage.json; the web: the page's localStorage, the item
// "helder.store/localStorage"); Storage.open(name) is a named one, read
// into memory when opened, written through at each change (setItem,
// removeItem, clear), where the platform keeps an app's data:
//
//   Linux     $XDG_DATA_HOME/<name>/store.json (~/.local/share/<name>/)
//   macOS     ~/Library/Application Support/<name>/store.json
//   Windows   RoamingAppData\<name>\store.json (%APPDATA%)
//   Android   the app's files directory (ANativeActivity's internalDataPath)/<name>.json
//   iOS       the app's Library/Application Support/<name>.json ($HOME is its container)
//   the web   localStorage, the item "helder.store/<name>" (an origin's: a
//             page of several programs names each its own)
//
//   var save = Storage.open("golf");
//   var best = save.getItem("best") ?? "";
//   save.setItem("best", "3,2,4");
//
// The file is JSON (an object of strings), written to a temporary file then
// renamed over the old one, so a crash mid-write leaves the last one whole.
// A store that cannot be read (none yet, damaged) opens empty; one that
// cannot be written (a read-only disk, a private window) keeps its values
// for the run (written false); HELDER_HOME moves every store of a run
// (Paths: a test's, the user's own left alone). dir puts the file elsewhere (tests; wasm32
// without localStorage, as under node's WASI: "." by default). In a
// headless run (-D helder.headless) a store without dir starts empty and
// stays in memory: what an earlier run, or the user's own app, kept does
// not change what the run shows, and the run keeps nothing.
@:hxmc.unsafe(gc)
@:typescript
class Storage {
	public final name:String;
	// the file (the web: "")
	public final path:String;
	// whether the last change reached the disk or localStorage
	public var written(default, null) = true;

	final values = new Map<String, String>();
	final web:Bool;
	// (a scope's: in memory, never read or written)
	var memory = false;

	// (a browser's, which keeps it for the page: each change told, its key null for a clear)
	var changed:Null<(key:Null<String>, value:Null<String>) -> Void> = null;

	@:noCompletion public static function hosted(values:Map<String, String>, changed:(key:Null<String>, value:Null<String>) -> Void):Storage {
		var s = new Storage(LOCAL, "", false, true);
		for (k => v in values)
			s.values.set(k, v);
		s.changed = changed;
		return s;
	}

	// the stores open() gives while set (null: the platform's): a screen's of
	// a story host (helder.engine.ui.ScreenContext, which sets it while current),
	// each name's store in memory, kept for the run
	@:noCompletion public static var scope:Null<Map<String, Storage>> = null;

	function new(name:String, path:String, web:Bool, memory = false) {
		this.name = name;
		this.path = path;
		this.web = web;
		this.memory = memory;
		if (memory) return;
		var text:Null<String> = null;
		#if helder.headless
		if (path == "") return;
		#end
		#if (hxmc.target == "wasm32-wasi")
		if (web) {
			var h = Arena.scopedValue(a -> helder.platform.web.Dom.store_get(a.cstring(item())));
			if (h != 0) text = @:privateAccess helder.platform.web.CanvasWindow.take(h);
		} else
		#end
			text = try sys.io.File.getContent(path) catch (_:Dynamic) null;
		if (text != null) try {
			var o:haxe.DynamicAccess<Dynamic> = haxe.Json.parse(text);
			for (k in o.keys())
				if (Std.isOfType(o.get(k), String)) values.set(k, o.get(k));
		} catch (_:Dynamic) {}
	}

	// the store of that name (letters, digits, '.', '-' and '_'), in the platform's place or in dir
	public static function open(name:String, ?dir:String):Storage {
		if (!~/^[A-Za-z0-9._-]+$/.match(name) || name.charAt(0) == ".") throw 'helder.web.storage.Storage: a name of letters, digits, ".", "-" and "_": $name';
		if (scope != null && dir == null) {
			var s = scope.get(name);
			if (s == null) {
				s = new Storage(name, "", false, true);
				scope.set(name, s);
			}
			return s;
		}
		// (past a screen's own stores: a file on the machine, or the page's localStorage)
		Seal.check('helder.web.storage.Storage.open("$name"${dir == null ? "" : ', "' + dir + '"'})');
		#if (hxmc.target == "wasm32-wasi")
		if (dir == null && helder.platform.web.Dom.store_available() != 0) return new Storage(name, "", true);
		#end
		#if helder.headless
		if (dir == null) return new Storage(name, "", false);
		#end
		return new Storage(name, dir != null ? dir + "/" + name + ".json" : place(name), false);
	}

	// the app's own (localStorage): a screen's in memory while one is
	// current, else the app's data folder's localStorage.json
	public static var local(get, never):Storage;
	static var own:Null<Storage> = null;

	static function get_local():Storage {
		if (scope != null) {
			var s = scope.get(LOCAL);
			if (s == null) scope.set(LOCAL, s = new Storage(LOCAL, "", false, true));
			return s;
		}
		if (own != null) return own;
		Seal.check("helder.web.storage.Storage.local");
		#if (hxmc.target == "wasm32-wasi")
		if (helder.platform.web.Dom.store_available() != 0) return own = new Storage(LOCAL, "", true);
		#end
		#if helder.headless
		return own = new Storage(LOCAL, "", false);
		#else
		var d = Platform.os() == 3 ? "." : @:privateAccess Paths.find(14) ?? ".";
		try if (!sys.FileSystem.exists(d)) sys.FileSystem.createDirectory(d) catch (_:Dynamic) {}
		return own = new Storage(LOCAL, d + "/" + LOCAL + ".json", false);
		#end
	}

	static inline var LOCAL = "localStorage";

	// the run's (sessionStorage): in memory, a screen's its own
	public static var session(get, never):Storage;
	static var run:Null<Storage> = null;

	static function get_session():Storage {
		if (scope != null) {
			var s = scope.get(SESSION);
			if (s == null) scope.set(SESSION, s = new Storage(SESSION, "", false, true));
			return s;
		}
		return run ??= new Storage(SESSION, "", false, true);
	}

	static inline var SESSION = "sessionStorage";

	// (the platform's file for the app's data, its directory made when missing)
	// (Paths' data: the app's own on a phone, the desktop's under the store's name)
	static function place(name:String):String {
		var phone = Platform.apple() >= 1 || Platform.target() >= 9;
		var d = Platform.os() == 3 ? "." : @:privateAccess Paths.find(14, phone ? null : name) ?? ".";
		try if (!sys.FileSystem.exists(d)) sys.FileSystem.createDirectory(d) catch (_:Dynamic) {}
		return d + "/" + (phone ? name + ".json" : "store.json");
	}

	inline function item():String
		return "helder.store/" + name;

	// the number of keys
	public var length(get, never):Int;

	function get_length():Int {
		var n = 0;
		for (_ in values.keys()) n++;
		return n;
	}

	// the nth key, in order (null past the last)
	public function key(index:Int):Null<String>
		return keys()[index];

	public function getItem(key:String):Null<String>
		return values.get(key);

	public function setItem(key:String, value:String) {
		if (values.get(key) == value) return;
		values.set(key, value);
		if (changed != null) changed(key, value);
		write();
	}

	public function removeItem(key:String) {
		if (!values.remove(key)) return;
		if (changed != null) changed(key, null);
		write();
	}

	// (the keys in order)
	@:noCompletion public function keys():Array<String> {
		var out = [for (k in values.keys()) k];
		out.sort(Reflect.compare);
		return out;
	}

	public function clear() {
		values.clear();
		if (changed != null) changed(null, null);
		write();
	}

	// (the whole store, its keys in order)
	function text():String {
		var o:haxe.DynamicAccess<String> = {};
		for (k in keys())
			o.set(k, values.get(k));
		return haxe.Json.stringify(o);
	}

	function write() {
		if (memory) return;
		#if helder.headless
		if (path == "" && !web) return;
		#end
		#if (hxmc.target == "wasm32-wasi")
		if (web) {
			var t = text();
			Arena.scoped(a -> helder.platform.web.Dom.store_set(a.cstring(item()), a.cstring(t)));
			written = true;
			return;
		}
		#end
		written = try {
			var tmp = path + ".tmp";
			sys.io.File.saveContent(tmp, text());
			// (Windows' rename does not replace)
			if (Platform.os() == 2 && sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path);
			sys.FileSystem.rename(tmp, path);
			true;
		} catch (_:Dynamic) false;
	}
}
