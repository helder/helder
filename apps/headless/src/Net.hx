import haxe.coro.IContinuation;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.web.encoding.TextDecoder;
import helder.web.host.Remote;
import helder.web.host.StreamPreload;

using StringTools;

private typedef Entry = {bytes:Null<Bytes>, charset:Null<String>, at:Float, stamp:String};

// What pages load, kept between renders: the same Bytes while a resource is
// the same, so that what is decoded from it (images, fonts) is kept by it.
class Net {
	static inline var MAX = 64 * 1024 * 1024;
	static inline var AGE = 300;
	static inline var TIMEOUT = 15.0;

	final entries = new Map<String, Entry>();
	final inflight = new Map<String, Array<IContinuation<Any>>>();
	final speculative:Array<Task<Void>> = [];
	var size = 0;

	public function new() {}

	// a document, never from the cache; streams HTTP(S) HTML and speculatively prefetches
	// stylesheets, preloads, scripts, and hero images as chunks arrive.
	public function document(url:String):Loaded {
		var r = if (url.startsWith("http://") || url.startsWith("https://")) {
			try Async.run(_ -> {
				var preload = new StreamPreload(url, true, (resUrl, kind, _) -> {
					if (!Remote.is(resUrl) || resUrl.startsWith("file:") || has(resUrl) || inflight.exists(resUrl)) return;
					inflight.set(resUrl, []);
					var t:Task<Void> = null;
					t = Async.launch(_ -> {
						try fetchInflight(resUrl, kind) catch (_:Dynamic) {}
						if (t != null) speculative.remove(t);
					});
					speculative.push(t);
				});
				Async.timeout(TIMEOUT, _ -> Remote.stream(url, "Document", true, (chunk, finalUrl) -> {
					preload.setBase(finalUrl);
					preload.push(chunk);
				}));
			}) catch (e:haxe.Exception) throw 'Could not load $url: ${e.message}';
		} else {
			try Async.run(_ -> load(url, "Document")) catch (e:haxe.Exception) throw 'Could not load $url: ${e.message}';
		};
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

	// each url fetched, at once (reusing any in-flight speculative fetches with zero duplicates)
	public function all(urls:Array<String>, kind:String) {
		var todo = [], waitUrls = [], seen = new Map<String, Bool>();
		for (u in urls) if (!seen.exists(u) && Remote.is(u) && !has(u)) {
			seen.set(u, true);
			if (inflight.exists(u)) {
				waitUrls.push(u);
			} else {
				inflight.set(u, []);
				todo.push(u);
			}
		}
		if (todo.length == 0 && waitUrls.length == 0) return;
		Async.run(_ -> {
			var tasks:Array<Task<Void>> = [];
			for (u in todo) tasks.push(Async.launch(_ -> fetchInflight(u, kind)));
			for (u in waitUrls) tasks.push(Async.launch(_ -> awaitInflight(u)));
			Async.all(tasks);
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

	// a render done: cancel any unawaited speculative fetches and let go oldest past MAX
	public function trim() {
		while (speculative.length > 0) {
			var t = speculative.pop();
			try t.cancel() catch (_:Dynamic) {}
		}
		if (size <= MAX) return;
		var urls = [for (u => _ in entries) u];
		urls.sort((a, b) -> Reflect.compare(entries.get(a).at, entries.get(b).at));
		for (u in urls) if (size > MAX / 2) drop(u);
	}

	@:coroutine function awaitInflight(url:String) {
		var waiters = inflight.get(url);
		if (waiters == null) return;
		Async.suspendCancellable(cont -> {
			waiters.push(cont);
			return _ -> waiters.remove(cont);
		});
	}

	function finishInflight(url:String) {
		var waiters = inflight.get(url);
		if (waiters == null) return;
		inflight.remove(url);
		for (w in waiters) Async.resumeLater(w, null, null);
	}

	@:coroutine function fetchInflight(url:String, kind:String) {
		var r:Null<Loaded> = null;
		try {
			r = load(url, kind);
		} catch (e:CancellationException) {
			finishInflight(url);
			throw e;
		} catch (_:Dynamic) {
			r = null;
		}
		drop(url);
		entries.set(url, {bytes: r?.bytes, charset: r?.charset, at: haxe.Timer.stamp(), stamp: stamp(url)});
		size += r?.bytes.length ?? 0;
		finishInflight(url);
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
