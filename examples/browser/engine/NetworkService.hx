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

private typedef CookieEntry = {
	name:String,
	value:String,
	domain:String,
	hostOnly:Bool,
	path:String,
	secure:Bool,
	httpOnly:Bool,
	expiresAt:Float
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

// Centralized browser-process network, LRU cache, cookie store, HTML preload
// scanner, Sec-Fetch-* metadata headers, in-flight request deduplication, and
// concurrency limiter.
class NetworkService {
	static inline var PRELOAD_SCAN_BYTES = 65536;
	static inline var MAX_PRELOAD_IMAGES = 12;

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

	// Cookie jar: lowercase domain -> entries keyed uniquely by (domain, path, name)
	final cookies = new Map<String, Array<CookieEntry>>();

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
	@:coroutine public function fetchAsync(url:String, kind:String = "Other", nocache:Bool = false, ?initiatorSite:String):NetResponse {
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
			res = try Async.timeout(timeoutSecs, _ -> doFetch(key, kind, initiatorSite)) catch (e:CancellationException) {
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
			if (kind == "Document" && res.bytes.length > 0 && isHtmlDocument(res.ct, res.finalUrl)) {
				var scanLen = res.bytes.length > PRELOAD_SCAN_BYTES ? PRELOAD_SCAN_BYTES : res.bytes.length;
				var htmlStr = try res.bytes.getString(0, scanLen) catch (_:Dynamic) null;
				if (htmlStr != null && htmlStr.length > 0) {
					var docUrl = res.finalUrl;
					Async.launch(_ -> {
						try preloadScan(docUrl, htmlStr) catch (_:Dynamic) {}
					});
				}
			}
		}
		if (!nocache) finishInflight(key, res);
		return res;
	}

	// ---- HTML Preload Scanner ----

	function preloadScan(finalUrl:String, htmlStr:String):Void {
		var cleaned = stripHtmlComments(htmlStr);
		var baseUrl = finalUrl;

		// Respect <base href="..."> when present
		var baseRe = ~/<base\b[^>]*>/i;
		if (baseRe.match(cleaned)) {
			var baseHref = extractAttr(baseRe.matched(0), "href");
			if (baseHref != null && baseHref.trim() != "") {
				baseUrl = CssUrl.resolve(finalUrl, decodeHtmlUrl(baseHref));
			}
		}

		var docKey = normalizeCacheKey(finalUrl);
		var docIsFile = finalUrl.toLowerCase().startsWith("file://");
		var seen = new Map<String, Bool>();
		seen.set(docKey, true);

		var queue:Array<{url:String, kind:String}> = [];

		function enqueue(rawUrl:Null<String>, subKind:String):Bool {
			if (rawUrl == null) return false;
			var u = decodeHtmlUrl(rawUrl).trim();
			if (u == "" || u.startsWith("#")) return false;
			var lower = u.toLowerCase();
			if (lower.startsWith("data:") || lower.startsWith("blob:") || lower.startsWith("javascript:")
				|| lower.startsWith("mailto:") || lower.startsWith("about:")) {
				return false;
			}
			var resolved = CssUrl.resolve(baseUrl, u);
			var subKey = normalizeCacheKey(resolved);
			if (subKey == "" || seen.exists(subKey)) return false;
			var rLower = subKey.toLowerCase();
			var allowedScheme = rLower.startsWith("http://") || rLower.startsWith("https://")
				|| (docIsFile && rLower.startsWith("file://"));
			if (!allowedScheme) return false;

			seen.set(subKey, true);
			if (cacheMap.exists(subKey) || inflight.exists(subKey)) return true;
			queue.push({url: resolved, kind: subKind});
			return true;
		}

		// 1. <link rel="stylesheet" href="..."> and <link rel="preload" href="...">
		var linkRe = ~/<link\b[^>]*>/gi;
		var pos = 0;
		while (linkRe.matchSub(cleaned, pos)) {
			var tag = linkRe.matched(0);
			var p = linkRe.matchedPos();
			pos = p.pos + p.len;
			var rel = extractAttr(tag, "rel");
			var href = extractAttr(tag, "href");
			if (rel == null || href == null) continue;
			var tokens = ~/\s+/g.split(rel.trim().toLowerCase());
			if (tokens.indexOf("stylesheet") >= 0) {
				enqueue(href, "Stylesheet");
			} else if (tokens.indexOf("preload") >= 0) {
				enqueue(href, "Other");
			}
		}

		// 2. <script src="...">
		var scriptRe = ~/<script\b[^>]*>/gi;
		pos = 0;
		while (scriptRe.matchSub(cleaned, pos)) {
			var tag = scriptRe.matched(0);
			var p = scriptRe.matchedPos();
			pos = p.pos + p.len;
			var src = extractAttr(tag, "src");
			if (src != null) enqueue(src, "Script");
		}

		// 3. <img src="..."> (first 12 images)
		var imgRe = ~/<img\b[^>]*>/gi;
		pos = 0;
		var imgCount = 0;
		while (imgCount < MAX_PRELOAD_IMAGES && imgRe.matchSub(cleaned, pos)) {
			var tag = imgRe.matched(0);
			var p = imgRe.matchedPos();
			pos = p.pos + p.len;
			var src = extractAttr(tag, "src");
			if (src != null && enqueue(src, "Image")) {
				imgCount++;
			}
		}

		for (item in queue) {
			var subUrl = item.url;
			var subKind = item.kind;
			Async.launch(_ -> {
				try fetchAsync(subUrl, subKind, false, finalUrl) catch (_:Dynamic) {}
			});
		}
	}

	static function stripHtmlComments(html:String):String {
		var start = html.indexOf("<!--");
		if (start < 0) return html;
		var out = new StringBuf();
		var pos = 0;
		while (start >= 0) {
			out.addSub(html, pos, start - pos);
			var end = html.indexOf("-->", start + 4);
			if (end < 0) {
				pos = html.length;
				break;
			}
			pos = end + 3;
			start = html.indexOf("<!--", pos);
		}
		if (pos < html.length) out.addSub(html, pos, html.length - pos);
		return out.toString();
	}

	static function extractAttr(tag:String, attrName:String):Null<String> {
		var re = new EReg('(?:^|[\\s/])' + attrName + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s"\'=<>`]+))', 'i');
		if (!re.match(tag)) return null;
		var v = re.matched(1);
		if (v != null) return v;
		v = re.matched(2);
		if (v != null) return v;
		return re.matched(3);
	}

	static inline function decodeHtmlUrl(s:String):String {
		return s.replace("&amp;", "&");
	}

	static function isHtmlDocument(ct:String, url:String):Bool {
		if (ct != null && ct.toLowerCase().indexOf("html") >= 0) return true;
		if (url == null) return false;
		var u = normalizeCacheKey(url).toLowerCase();
		var q = u.indexOf("?");
		if (q >= 0) u = u.substr(0, q);
		return u.endsWith(".html") || u.endsWith(".htm");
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

	@:coroutine function doFetch(url:String, kind:String, initiatorSite:Null<String>):NetResponse {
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
		var curInitiator = initiatorSite;
		for (_ in 0...8) {
			var headers = new Map<String, String>();
			headers.set("Sec-Fetch-Dest", secFetchDest(kind));
			headers.set("Sec-Fetch-Mode", secFetchMode(kind));
			headers.set("Sec-Fetch-Site", secFetchSite(u, curInitiator));

			var cookieHdr = cookieHeaderFor(u, true);
			if (cookieHdr != "") headers.set("Cookie", cookieHdr);

			var r = Client.request(u, {
				kind: kind,
				headers: headers,
				followRedirects: false
			});

			storeCookies(u, r.headerList);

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

	// ---- Fetch Metadata headers (Sec-Fetch-*) ----

	static function secFetchDest(kind:String):String {
		if (kind == null) return "empty";
		return switch kind.toLowerCase() {
			case "document": "document";
			case "stylesheet", "style": "style";
			case "script": "script";
			case "image": "image";
			case "font": "font";
			case _: "empty";
		};
	}

	static function secFetchMode(kind:String):String {
		if (kind == null) return "no-cors";
		return switch kind.toLowerCase() {
			case "document": "navigate";
			case "font", "xhr", "fetch": "cors";
			case _: "no-cors";
		};
	}

	static function secFetchSite(targetUrl:String, initiatorSite:Null<String>):String {
		if (initiatorSite == null) return "none";
		var init = initiatorSite.trim();
		if (init == "") return "none";

		var targetOrigin = originOf(targetUrl);
		var initOrigin = originOf(init);
		if (targetOrigin != null && initOrigin != null && targetOrigin == initOrigin) {
			return "same-origin";
		}

		var targetSite = SiteKey.ofUrl(targetUrl);
		var initSite = SiteKey.ofUrl(init);
		if (!targetSite.startsWith("opaque:") && targetSite == initSite) {
			return "same-site";
		}
		return "cross-site";
	}

	static function originOf(url:String):Null<String> {
		if (url == null) return null;
		var s = url.trim();
		var sep = s.indexOf("://");
		if (sep <= 0) return null;
		var scheme = s.substr(0, sep).toLowerCase();
		if (scheme != "http" && scheme != "https") return null;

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
		if (authority == "") return null;

		var host:String;
		var portStr = "";
		if (authority.startsWith("[")) {
			var close = authority.indexOf("]");
			if (close < 0) return null;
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
		if (host == "") return null;
		if ((scheme == "http" && portStr == "80") || (scheme == "https" && portStr == "443")) {
			portStr = "";
		}
		return portStr != "" ? '$scheme://$host:$portStr' : '$scheme://$host';
	}

	// ---- Cookie store & JS document.cookie sync API ----

	public function cookieHeaderFor(url:String, includeHttpOnly:Bool = true):String {
		var host = SiteKey.hostOf(url);
		if (host == null || host == "") return "";

		var isSecure = url.trim().toLowerCase().startsWith("https://");
		var reqPath = pathOf(url);
		var now = nowSecs();
		var matched:Array<CookieEntry> = [];

		var cur:Null<String> = host;
		while (cur != null && cur != "") {
			var list = cookies.get(cur);
			if (list != null && list.length > 0) {
				var i = 0;
				while (i < list.length) {
					var c = list[i];
					if (c.expiresAt > 0 && now >= c.expiresAt) {
						list.splice(i, 1);
						continue;
					}
					var domainOk = c.hostOnly ? (host == c.domain) : (host == c.domain || host.endsWith("." + c.domain));
					if (domainOk && pathMatches(reqPath, c.path) && (!c.secure || isSecure) && (includeHttpOnly || !c.httpOnly)) {
						matched.push(c);
					}
					i++;
				}
				if (list.length == 0) cookies.remove(cur);
			}
			var dot = cur.indexOf(".");
			cur = dot >= 0 ? cur.substr(dot + 1) : null;
		}

		if (matched.length == 0) return "";
		// RFC 6265 §5.4: cookies with longer paths are listed before shorter paths
		matched.sort((a, b) -> b.path.length - a.path.length);

		var pairs:Array<String> = [];
		for (c in matched) {
			pairs.push('${c.name}=${c.value}');
		}
		return pairs.join("; ");
	}

	public function setCookieFromScript(url:String, raw:String):Void {
		storeCookie(url, raw, true);
	}

	function storeCookies(requestUrl:String, headerList:Array<Array<String>>):Void {
		if (headerList == null) return;
		for (pair in headerList) {
			if (pair.length < 2) continue;
			if (pair[0].toLowerCase() != "set-cookie") continue;
			storeCookie(requestUrl, pair[1], false);
		}
	}

	function storeCookie(requestUrl:String, raw:String, fromScript:Bool):Void {
		if (raw == null || raw == "") return;
		var requestHost = SiteKey.hostOf(requestUrl);
		if (requestHost == null || requestHost == "") return;

		var parts = raw.split(";");
		if (parts.length == 0) return;
		var nv = parts[0].trim();
		var eq = nv.indexOf("=");
		if (eq <= 0) return;
		var name = nv.substr(0, eq).trim();
		if (name == "") return;
		var value = nv.substr(eq + 1).trim();

		var targetDomain = requestHost;
		var hostOnly = true;
		var cookiePath = defaultCookiePath(requestUrl);
		var secure = false;
		var httpOnly = false;
		var expiresAt = 0.0;
		var remove = false;
		var now = nowSecs();

		for (i in 1...parts.length) {
			var attr = parts[i].trim();
			if (attr == "") continue;
			var aeq = attr.indexOf("=");
			var ak = (aeq >= 0 ? attr.substr(0, aeq) : attr).trim().toLowerCase();
			var av = aeq >= 0 ? attr.substr(aeq + 1).trim() : "";

			switch ak {
				case "domain":
					if (av != "") {
						var d = av.toLowerCase();
						while (d.startsWith(".")) d = d.substr(1);
						if (d == "" || (requestHost != d && !requestHost.endsWith("." + d))) {
							return; // Invalid domain attribute: reject cookie
						}
						targetDomain = d;
						hostOnly = false;
					}
				case "path":
					if (av != "" && av.startsWith("/")) {
						cookiePath = av;
					}
				case "secure":
					secure = true;
				case "httponly":
					if (!fromScript) httpOnly = true;
				case "max-age":
					var ma = Std.parseInt(av);
					if (ma != null) {
						if (ma <= 0) {
							remove = true;
						} else {
							expiresAt = now + ma;
						}
					}
				case _:
			}
		}

		var list = cookies.get(targetDomain);
		var existingIdx = -1;
		if (list != null) {
			for (i in 0...list.length) {
				var c = list[i];
				if (c.name == name && c.path == cookiePath) {
					existingIdx = i;
					break;
				}
			}
		}

		// Scripts cannot overwrite or delete an existing HttpOnly cookie (RFC 6265 §5.3)
		if (fromScript && existingIdx >= 0 && list[existingIdx].httpOnly) {
			return;
		}

		if (remove) {
			if (list != null && existingIdx >= 0) {
				list.splice(existingIdx, 1);
				if (list.length == 0) cookies.remove(targetDomain);
			}
			return;
		}

		var entry:CookieEntry = {
			name: name,
			value: value,
			domain: targetDomain,
			hostOnly: hostOnly,
			path: cookiePath,
			secure: secure,
			httpOnly: httpOnly,
			expiresAt: expiresAt
		};

		if (list == null) {
			list = [];
			cookies.set(targetDomain, list);
		}
		if (existingIdx >= 0) {
			list[existingIdx] = entry;
		} else {
			list.push(entry);
		}
	}

	static function pathOf(url:String):String {
		if (url == null) return "/";
		var s = url.trim();
		var sep = s.indexOf("://");
		var start = sep >= 0 ? sep + 3 : 0;
		var slash = s.indexOf("/", start);
		if (slash < 0) return "/";
		var q = s.indexOf("?", slash);
		var h = s.indexOf("#", slash);
		var end = s.length;
		if (q >= 0 && q < end) end = q;
		if (h >= 0 && h < end) end = h;
		var p = s.substr(slash, end - slash);
		return p == "" ? "/" : p;
	}

	static function defaultCookiePath(url:String):String {
		var p = pathOf(url);
		if (p == "" || !p.startsWith("/")) return "/";
		var lastSlash = p.lastIndexOf("/");
		if (lastSlash <= 0) return "/";
		return p.substr(0, lastSlash);
	}

	static function pathMatches(reqPath:String, cookiePath:String):Bool {
		if (reqPath == cookiePath) return true;
		if (!reqPath.startsWith(cookiePath)) return false;
		if (cookiePath.endsWith("/")) return true;
		return reqPath.length > cookiePath.length && reqPath.charCodeAt(cookiePath.length) == '/'.code;
	}

	static inline function nowSecs():Float {
		return Date.now().getTime() / 1000.0;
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
