package helder.web.host;

import haxe.coro.Coroutine;
import haxe.coro.IContinuation;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.async.Async;

using StringTools;

// null: not there; fresh: past any cache
typedef Fetch = Coroutine<(url:String, kind:String, fresh:Bool) -> Null<Bytes>>;

// What one live page loads, each URL fetched once however many ask for it
class Resources {
	final fetch:Fetch;
	// (null: asked for and not there)
	final cache = new Map<String, Null<Bytes>>();
	// (the last navigation's: moved back into cache as the next one asks for them, the rest let go once it has
	// loaded; a renavigation's warm load fetches nothing again, another site's bytes aren't kept)
	final previous = new Map<String, Null<Bytes>>();
	// (a URL's end doesn't say what it is: YouTube's sheets have no .css)
	final kinds = new Map<String, String>();
	final waiting = new Map<String, Array<IContinuation<Null<Bytes>>>>();

	public function new(fetch:Fetch)
		this.fetch = fetch;

	// (inline and blob URLs are the engine's)
	public static function inlined(url:String):Bool {
		var low = url.substr(0, 5).toLowerCase();
		return low == "data:" || low == "blob:";
	}

	// asked for before, there or not
	public function has(url:String):Bool {
		if (cache.exists(url)) return true;
		if (!previous.exists(url)) return false;
		cache.set(url, previous.get(url));
		previous.remove(url);
		return true;
	}

	public function peek(url:String):Null<Bytes>
		return has(url) ? cache.get(url) : null;

	public function loading(url:String):Bool
		return waiting.exists(url);

	public function put(url:String, b:Null<Bytes>) {
		previous.remove(url);
		cache.set(url, b);
	}

	@:coroutine public function get(url:String, kind:String, fresh = false):Null<Bytes> {
		if (inlined(url)) return null;
		kinds.set(url, kind);
		var owned = false;
		if (!fresh) {
			if (has(url)) return cache.get(url);
			var others = waiting.get(url);
			if (others != null) return Async.suspendCancellable(cont -> {
				others.push(cont);
				return _ -> others.remove(cont);
			});
			waiting.set(url, []);
			owned = true;
		} else if (!waiting.exists(url)) {
			waiting.set(url, []);
			owned = true;
		}
		var b:Null<Bytes> = null;
		try {
			b = within(url, kind, fresh, kind == "Document" || kind == "Media" ? 20.0 : 10.0);
		} catch (e:CancellationException) {
			if (owned) finish(url, null);
			throw e;
		}
		cache.set(url, b);
		if (owned) finish(url, b);
		return b;
	}

	// Decode raw bytes as text: CSS stylesheets follow CSS Syntax 3 §3.2 (BOM + @charset + UTF-8),
	// while other text resources strip any leading UTF-8 BOM (EF BB BF).
	public static function decodeText(b:Bytes, kind:String):String {
		if (kind == "Stylesheet") return helder.core.css.Css.decode(b).text;
		if (b.length >= 3 && b.get(0) == 0xEF && b.get(1) == 0xBB && b.get(2) == 0xBF) {
			return b.getString(3, b.length - 3);
		}
		return b.toString();
	}

	@:coroutine public function text(url:String, kind:String, fresh = false):Null<String> {
		var b = get(url, kind, fresh);
		return b == null ? null : decodeText(b, kind);
	}

	// waited for here, shortly: what a script can't go on without
	public function sync(url:String, kind:String):Null<String> {
		if (inlined(url)) return null;
		kinds.set(url, kind);
		if (!has(url)) cache.set(url, try Async.run(_ -> within(url, kind, false, 2.0)) catch (_:Dynamic) null);
		var b = cache.get(url);
		return b == null ? null : decodeText(b, kind);
	}

	@:coroutine function within(url:String, kind:String, fresh:Bool, seconds:Float):Null<Bytes>
		return try Async.timeout(seconds, _ -> fetch(url, kind, fresh)) catch (e:CancellationException) {
			if (e is helder.core.async.Async.TimeoutException) {
				log(url, 'none in $seconds s');
				null;
			} else throw e;
		} catch (e:Dynamic) {
			log(url, Std.string(e));
			null;
		}

	// (HELDER_NET_LOG: why what a page asked for did not come, on stderr)
	static function log(url:String, why:String)
		if (Sys.getEnv("HELDER_NET_LOG") != null) Sys.stderr().writeString('helder: $url: $why
');

	function finish(url:String, b:Null<Bytes>) {
		var all = waiting.get(url);
		if (all == null) return;
		waiting.remove(url);
		for (w in all) Async.resumeLater(w, b, null);
	}

	// a load given up: those waiting told there is nothing
	public function cancel()
		for (url in [for (u in waiting.keys()) u]) finish(url, null);

	// a navigation begins
	public function age() {
		for (k => v in cache) previous.set(k, v);
		cache.clear();
	}

	// it has loaded
	public function settle() {
		previous.clear();
		for (url in [for (u in kinds.keys()) u]) if (!cache.exists(url) && !waiting.exists(url)) kinds.remove(url);
	}

	public function count():{there:Int, missing:Int} {
		var there = 0, missing = 0;
		for (b in cache) if (b == null) missing++ else there++;
		return {there: there, missing: missing};
	}

	public function drop(url:String)
		cache.remove(url);

	public function clear() {
		cache.clear();
		previous.clear();
		kinds.clear();
	}

	// only fonts and sheets kept, which a later cascade asks for again (and scripts, while modules load)
	public function prune(scripts:Bool)
		for (url in [for (u in cache.keys()) u]) switch kinds.get(url) {
			case "Stylesheet" | "Font":
			case "Script" if (scripts):
			case _: cache.remove(url);
		}
}
