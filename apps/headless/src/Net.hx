import haxe.io.Bytes;
import helder.core.async.Async;
import helder.web.encoding.TextDecoder;
import helder.web.host.Remote;

using StringTools;

private typedef Entry = {bytes:Null<Bytes>, charset:Null<String>, at:Float, stamp:String};

// What pages load, kept between renders: the same Bytes while a resource is
// the same, so that what is decoded from it (images, fonts) is kept by it.
class Net {
	static inline var MAX = 64 * 1024 * 1024;
	static inline var AGE = 300;
	static inline var TIMEOUT = 15.0;

	final entries = new Map<String, Entry>();
	var size = 0;

	public function new() {}

	// a document, never from the cache
	public function document(url:String):Loaded {
		var r = try Async.run(_ -> load(url, "Document")) catch (e:haxe.Exception) throw 'Could not load $url: ${e.message}';
		if (r == null) throw 'Could not load $url';
		return r;
	}

	public function has(url:String):Bool
		return kept(url) != null;

	// what is kept alone, nothing fetched
	public function peek(url:String):Null<Bytes>
		return kept(url)?.bytes;

	public function get(url:String, kind:String):Null<Bytes> {
		all([url], kind);
		return peek(url);
	}

	public function text(url:String, kind:String):Null<String> {
		var b = get(url, kind);
		return b == null ? null : decode(b, kept(url)?.charset);
	}

	// each url fetched, at once
	public function all(urls:Array<String>, kind:String) {
		var todo = [], seen = new Map<String, Bool>();
		for (u in urls) if (!seen.exists(u) && Remote.is(u) && !has(u)) {
			seen.set(u, true);
			todo.push(u);
		}
		if (todo.length == 0) return;
		Async.run(_ -> {
			Async.all([for (u in todo) Async.launch(_ -> fetch(u, kind))]);
			return;
		});
	}

	public static function decode(b:Bytes, charset:Null<String>):String {
		if (charset == null || charset == "utf-8") return new TextDecoder().decode(b);
		return try new TextDecoder(charset).decode(b) catch (_:Dynamic) b.toString();
	}

	function kept(url:String):Null<Entry> {
		var e = entries.get(url);
		if (e == null) return null;
		if (e.stamp == stamp(url) && haxe.Timer.stamp() - e.at < (e.bytes == null ? 10 : AGE)) return e;
		drop(url);
		return null;
	}

	function drop(url:String) {
		size -= entries.get(url)?.bytes?.length ?? 0;
		entries.remove(url);
	}

	// a render done: the oldest let go past MAX (not within one, which reads what it fetched before)
	public function trim() {
		if (size <= MAX) return;
		var urls = [for (u => _ in entries) u];
		urls.sort((a, b) -> Reflect.compare(entries.get(a).at, entries.get(b).at));
		for (u in urls) if (size > MAX / 2) drop(u);
	}

	@:coroutine function fetch(url:String, kind:String) {
		var r:Null<Loaded> = try load(url, kind) catch (_:Dynamic) null;
		drop(url);
		entries.set(url, {bytes: r?.bytes, charset: r?.charset, at: haxe.Timer.stamp(), stamp: stamp(url)});
		size += r?.bytes.length ?? 0;
	}

	// (an error's own page is a document too)
	@:coroutine function load(url:String, kind:String):Null<Loaded>
		return Async.timeout(TIMEOUT, _ -> Remote.load(url, kind, kind == "Document"));

	// (a file's time and size: another once it is written again)
	static function stamp(url:String):String {
		if (!url.startsWith("file://")) return "";
		return try {
			var s = sys.FileSystem.stat(Remote.path(url));
			s.mtime.getTime() + ":" + s.size;
		} catch (_:Dynamic) "";
	}
}
