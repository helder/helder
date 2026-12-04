package engine;

import haxe.coro.IContinuation;
import haxe.crypto.Base64;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.engine.css.CssUrl;
import helder.web.async.http.Client;
import helder.web.streams.Compression;
import engine.Protocol.CmdNetRes;

using StringTools;

typedef NetResponse = {
	ok:Bool,
	status:Int,
	ct:String,
	finalUrl:String,
	bytes:Null<Bytes>,
	err:String
}

private class CacheEntry {
	public final key:String;
	public final res:NetResponse;
	public final size:Int;
	public var prev:Null<CacheEntry> = null;
	public var next:Null<CacheEntry> = null;

	public function new(key:String, res:NetResponse, size:Int) {
		this.key = key;
		this.res = res;
		this.size = size;
	}
}

// Centralized browser-process network, LRU cache, cookie store, in-flight
// request deduplication, and concurrency limiter.
class NetworkService {
	public final maxCacheBytes:Int;
	public final maxCacheEntries:Int;
	public final maxConcurrent:Int;
	public final maxSingleEntryBytes:Int;

	// O(1) LRU cache (head = most recent, tail = least recent)
	final cacheMap = new Map<String, CacheEntry>();
	var lruHead:Null<CacheEntry> = null;
	var lruTail:Null<CacheEntry> = null;
	var cacheBytes = 0;
	var cacheCount = 0;

	// Cookie jar: lowercase host -> (cookie name -> cookie value)
	final cookies = new Map<String, Map<String, String>>();

	// In-flight deduplication: normalized URL -> awaiting continuations
	final inflight = new Map<String, Array<IContinuation<NetResponse>>>();

	// Concurrency semaphore
	var activeRequests = 0;
	final semWaiters:Array<IContinuation<Any>> = [];

	public function new(maxCacheBytes:Int = 67108864, maxCacheEntries:Int = 512, maxConcurrent:Int = 8) {
		this.maxCacheBytes = maxCacheBytes;
		this.maxCacheEntries = maxCacheEntries;
		this.maxConcurrent = maxConcurrent > 0 ? maxConcurrent : 8;
		this.maxSingleEntryBytes = Std.int(Math.min(16 * 1024 * 1024, maxCacheBytes));
	}

	public function clearCache():Void {
		cacheMap.clear();
		lruHead = null;
		lruTail = null;
		cacheBytes = 0;
		cacheCount = 0;
	}

	public function clearCookies():Void {
		cookies.clear();
	}

	public function stats():{entries:Int, bytes:Int, inflight:Int, active:Int} {
		var inf = 0;
		for (_ in inflight.keys()) inf++;
		return {
			entries: cacheCount,
			bytes: cacheBytes,
			inflight: inf,
			active: activeRequests
		};
	}

	// Converts a NetResponse into a Protocol `net_res` IPC command payload.
	public static function toNetRes(rid:Int, res:NetResponse):CmdNetRes {
		var b64:Null<String> = res.bytes != null ? Base64.encode(res.bytes) : null;
		return Protocol.cmdNetRes(rid, res.ok, res.status, res.ct, res.finalUrl, b64, res.err != "" ? res.err : null);
	}

	// Fetches a URL through the centralized cache, cookie store, deduplicator, and semaphore.
	@:coroutine public function fetchAsync(url:String, kind:String = "Other", nocache:Bool = false):NetResponse {
		var key = normalizeCacheKey(url);
		if (key == "") {
			return fail(url, "empty url");
		}

		// 1. Cache lookup (bypassed on nocache / reload)
		if (!nocache) {
			var hit = cacheGet(key);
			if (hit != null) return hit;

			// 2. In-flight request coalescing
			var waiters = inflight.get(key);
			if (waiters != null) {
				return Async.suspendCancellable(cont -> {
					waiters.push(cont);
					return _ -> waiters.remove(cont);
				});
			}
			inflight.set(key, []);
		}

		var res:NetResponse = null;
		var acquired = false;
		try {
			acquireSlot();
			acquired = true;
			var timeoutSecs = kind == "Document" ? 15.0 : 10.0;
			res = try Async.timeout(timeoutSecs, _ -> doFetch(key, kind)) catch (e:CancellationException) {
				if (e is helder.core.async.Async.TimeoutException) {
					fail(key, "request timeout");
				} else {
					throw e;
				}
			} catch (e:Dynamic) {
				fail(key, Std.string(e));
			};
		} catch (e:CancellationException) {
			if (acquired) releaseSlot();
			if (!nocache) finishInflight(key, fail(key, "cancelled"));
			throw e;
		} catch (e:Dynamic) {
			if (acquired) releaseSlot();
			res = fail(key, Std.string(e));
			if (!nocache) finishInflight(key, res);
			return res;
		}

		if (acquired) releaseSlot();

		if (res.ok && res.bytes != null && res.status >= 200 && res.status < 400) {
			cachePut(key, res);
		}
		if (!nocache) finishInflight(key, res);
		return res;
	}

	function finishInflight(key:String, res:NetResponse):Void {
		var waiters = inflight.get(key);
		if (waiters == null) return;
		inflight.remove(key);
		for (w in waiters) {
			Async.resumeLater(w, res, null);
		}
	}

	@:coroutine function acquireSlot():Void {
		if (activeRequests < maxConcurrent) {
			activeRequests++;
			return;
		}
		var waiters = semWaiters;
		Async.suspendCancellable(cont -> {
			waiters.push(cont);
			return _ -> waiters.remove(cont);
		});
	}

	function releaseSlot():Void {
		var next = semWaiters.shift();
		if (next != null) {
			next.resume(null, null);
		} else if (activeRequests > 0) {
			activeRequests--;
		}
	}

	@:coroutine function doFetch(url:String, kind:String):NetResponse {
		if (url.startsWith("file://")) {
			var path = StringTools.urlDecode(url.substr(7));
			return try {
				var bytes = sys.io.File.getBytes(path);
				{
					ok: true,
					status: 200,
					ct: guessContentType(path),
					finalUrl: url,
					bytes: bytes,
					err: ""
				};
			} catch (e:Dynamic) {
				fail(url, Std.string(e));
			};
		}

		var u = url;
		for (_ in 0...8) {
			var headers = new Map<String, String>();
			var host = SiteKey.hostOf(u);
			if (host != null) {
				var cookieHdr = buildCookieHeader(host);
				if (cookieHdr != null) headers.set("Cookie", cookieHdr);
			}

			var r = Client.request(u, {
				kind: kind,
				headers: headers,
				followRedirects: false
			});

			if (host != null) storeCookies(host, r.headerList);

			var loc = r.header("location");
			if (r.status >= 300 && r.status < 400 && loc != null && loc != "") {
				u = CssUrl.resolve(u, loc);
				continue;
			}

			var body = r.body;
			var ce = r.header("content-encoding");
			if (ce != null && body != null && body.length > 0) {
				body = maybeDecompress(ce.toLowerCase(), body);
			}

			var ct = r.header("content-type") ?? "";
			var finalUrl = (r.url != null && r.url != "") ? r.url : u;
			var ok = r.status >= 200 && r.status < 400;
			return {
				ok: ok,
				status: r.status,
				ct: ct,
				finalUrl: finalUrl,
				bytes: ok ? body : null,
				err: ok ? "" : 'HTTP ${r.status}'
			};
		}
		return fail(u, "too many redirects");
	}

	static function maybeDecompress(encoding:String, body:Bytes):Bytes {
		// Guard against double-decompression on platforms (e.g. NSURLSession) that
		// auto-decompress while preserving the Content-Encoding header.
		if (encoding.indexOf("gzip") >= 0) {
			if (body.length >= 2 && body.get(0) == 0x1F && body.get(1) == 0x8B) {
				return try Compression.decompress(Gzip, body) catch (_:Dynamic) body;
			}
			return body;
		}
		return body;
	}

	// ---- Cookie store ----

	function storeCookies(requestHost:String, headerList:Array<Array<String>>):Void {
		if (headerList == null) return;
		for (pair in headerList) {
			if (pair.length < 2) continue;
			if (pair[0].toLowerCase() != "set-cookie") continue;
			var raw = pair[1];
			var parts = raw.split(";");
			if (parts.length == 0) continue;
			var nv = parts[0].trim();
			var eq = nv.indexOf("=");
			if (eq <= 0) continue;
			var name = nv.substr(0, eq).trim();
			var value = nv.substr(eq + 1).trim();
			var targetHost = requestHost;
			var remove = false;

			for (i in 1...parts.length) {
				var attr = parts[i].trim();
				var aeq = attr.indexOf("=");
				var ak = (aeq >= 0 ? attr.substr(0, aeq) : attr).trim().toLowerCase();
				var av = aeq >= 0 ? attr.substr(aeq + 1).trim() : "";
				if (ak == "domain" && av != "") {
					var d = av.toLowerCase();
					while (d.startsWith(".")) d = d.substr(1);
					if (d != "" && (requestHost == d || requestHost.endsWith("." + d))) {
						targetHost = d;
					}
				} else if (ak == "max-age") {
					var ma = Std.parseInt(av);
					if (ma != null && ma <= 0) remove = true;
				}
			}

			var jar = cookies.get(targetHost);
			if (remove) {
				if (jar != null) jar.remove(name);
			} else {
				if (jar == null) {
					jar = new Map();
					cookies.set(targetHost, jar);
				}
				jar.set(name, value);
			}
		}
	}

	function buildCookieHeader(host:String):Null<String> {
		var pairs:Array<String> = [];
		var seen = new Map<String, Bool>();
		var cur = host;
		while (cur != null && cur != "") {
			var jar = cookies.get(cur);
			if (jar != null) {
				for (k => v in jar) {
					if (!seen.exists(k)) {
						seen.set(k, true);
						pairs.push('$k=$v');
					}
				}
			}
			var dot = cur.indexOf(".");
			cur = dot >= 0 ? cur.substr(dot + 1) : null;
		}
		return pairs.length > 0 ? pairs.join("; ") : null;
	}

	// ---- O(1) LRU Cache ----

	function cacheGet(key:String):Null<NetResponse> {
		var entry = cacheMap.get(key);
		if (entry == null) return null;
		moveToFront(entry);
		return entry.res;
	}

	function cachePut(key:String, res:NetResponse):Void {
		var size = res.bytes != null ? res.bytes.length : 0;
		if (size > maxSingleEntryBytes) return;

		var existing = cacheMap.get(key);
		if (existing != null) removeEntry(existing);

		var entry = new CacheEntry(key, res, size);
		cacheMap.set(key, entry);
		addToFront(entry);
		cacheBytes += size;
		cacheCount++;

		while ((cacheBytes > maxCacheBytes || cacheCount > maxCacheEntries) && lruTail != null) {
			removeEntry(lruTail);
		}
	}

	function addToFront(e:CacheEntry):Void {
		e.prev = null;
		e.next = lruHead;
		if (lruHead != null) lruHead.prev = e else lruTail = e;
		lruHead = e;
	}

	function moveToFront(e:CacheEntry):Void {
		if (e == lruHead) return;
		if (e.prev != null) e.prev.next = e.next;
		if (e.next != null) e.next.prev = e.prev else lruTail = e.prev;
		e.prev = null;
		e.next = lruHead;
		if (lruHead != null) lruHead.prev = e else lruTail = e;
		lruHead = e;
	}

	function removeEntry(e:CacheEntry):Void {
		cacheMap.remove(e.key);
		if (e.prev != null) e.prev.next = e.next else lruHead = e.next;
		if (e.next != null) e.next.prev = e.prev else lruTail = e.prev;
		e.prev = null;
		e.next = null;
		cacheBytes -= e.size;
		cacheCount--;
	}

	// ---- Helpers ----

	static function normalizeCacheKey(url:String):String {
		if (url == null) return "";
		var s = url.trim();
		var hash = s.indexOf("#");
		return hash >= 0 ? s.substr(0, hash) : s;
	}

	static inline function fail(url:String, err:String):NetResponse {
		return {
			ok: false,
			status: 0,
			ct: "",
			finalUrl: url,
			bytes: null,
			err: err
		};
	}

	static function guessContentType(path:String):String {
		var p = path.toLowerCase();
		if (p.endsWith(".html") || p.endsWith(".htm")) return "text/html; charset=utf-8";
		if (p.endsWith(".css")) return "text/css; charset=utf-8";
		if (p.endsWith(".js") || p.endsWith(".mjs")) return "application/javascript; charset=utf-8";
		if (p.endsWith(".json")) return "application/json; charset=utf-8";
		if (p.endsWith(".svg")) return "image/svg+xml";
		if (p.endsWith(".png")) return "image/png";
		if (p.endsWith(".jpg") || p.endsWith(".jpeg")) return "image/jpeg";
		if (p.endsWith(".webp")) return "image/webp";
		if (p.endsWith(".gif")) return "image/gif";
		if (p.endsWith(".woff2")) return "font/woff2";
		if (p.endsWith(".woff")) return "font/woff";
		if (p.endsWith(".ttf")) return "font/ttf";
		return "application/octet-stream";
	}
}
