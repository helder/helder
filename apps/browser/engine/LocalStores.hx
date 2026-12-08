package engine;

import haxe.DynamicAccess;
import haxe.Json;
import haxe.Timer;

private typedef LocalStore = {
	topSite:String,
	origin:String,
	values:Map<String, String>,
	size:Int,
	dirty:Bool
}

// Each origin's localStorage, kept by the browser: a content process has a
// copy and tells what it changes (Storage.hosted)
@:typescript
class LocalStores {
	// (characters, keys and values: twice what Chrome lets an origin have)
	static inline var LIMIT = 10 * 1024 * 1024;

	final siteStore:SiteStore;
	final stores = new Map<String, LocalStore>();
	var flushing = false;

	@:typescript public function new(siteStore:SiteStore)
		this.siteStore = siteStore;

	function open(topSite:String, origin:String):LocalStore {
		var key = '$topSite $origin', s = stores.get(key);
		if (s != null) return s;
		s = {topSite: topSite, origin: origin, values: new Map(), size: 0, dirty: false};
		try {
			var o:DynamicAccess<Dynamic> = Json.parse(sys.io.File.getContent(path(s)));
			for (k => v in o)
				if (Std.isOfType(v, String)) {
					s.values.set(k, v);
					s.size += k.length + (v : String).length;
				}
		} catch (_:Dynamic) {}
		stores.set(key, s);
		return s;
	}

	function path(s:LocalStore):String
		return siteStore.originDirPath(s.topSite, s.origin) + "/localStorage.json";

	public function list(topSite:String, origin:String):Array<Array<String>>
		return [for (k => v in open(topSite, origin).values) [k, v]];

	@:typescript public function get(topSite:String, origin:String, key:String):Null<String>
		return open(topSite, origin).values.get(key);

	// key null: all of it gone; value null: that one
	@:typescript public function set(topSite:String, origin:String, key:Null<String>, value:Null<String>):Void {
		var s = open(topSite, origin);
		if (key == null) {
			s.values.clear();
			s.size = 0;
		} else {
			var old = s.values.get(key);
			var size = s.size - (old == null ? 0 : key.length + old.length) + (value == null ? 0 : key.length + value.length);
			if (value != null && size > LIMIT) return;
			s.size = size;
			if (value == null) s.values.remove(key) else s.values.set(key, value);
		}
		s.dirty = true;
		if (flushing) return;
		flushing = true;
		Timer.delay(flush, 250);
	}

	@:typescript public function flush():Void {
		flushing = false;
		for (s in stores) {
			if (!s.dirty) continue;
			s.dirty = false;
			var o:DynamicAccess<String> = {};
			for (k => v in s.values)
				o.set(k, v);
			SiteStore.ensureDirRecursive(siteStore.originDir(s.topSite, s.origin));
			SiteStore.atomicWriteString(path(s), Json.stringify(o));
		}
	}

	// the site's files are gone
	@:typescript public function drop(topSite:String):Void
		for (key => s in stores.copy())
			if (s.topSite == topSite) stores.remove(key);
}
