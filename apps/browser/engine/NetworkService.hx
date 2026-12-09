package engine;

import haxe.Json;
import haxe.coro.IContinuation;
import haxe.crypto.Base64;
import haxe.crypto.Sha256;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.Path;
import helder.core.async.Async;
import helder.engine.css.CssUrl;
import helder.web.async.http.Client;
import helder.web.streams.Compression;

using StringTools;

@:structInit
class NetResponse {
	public var ok:Bool;
	public var status:Int;
	public var ct:String;
	public var finalUrl:String;
	public var bytes:Null<Bytes>;
	public var err:String;
	public var cd:Null<String> = null;
	// (its Content-Security-Policy and Content-Security-Policy-Report-Only headers, [name, value] each)
	public var csp:Null<Array<Array<String>>> = null;
}

private typedef CookieEntry = {
	name:String,
	value:String,
	domain:String,
	hostOnly:Bool,
	path:String,
	secure:Bool,
	httpOnly:Bool,
	expiresAt:Float,
	// (lax, strict or none; "": it said nothing)
	?sameSite:String,
	?origin:String,
	?createdAt:Float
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

@:structInit
private class FetchOutcome {
	public var res:NetResponse;
	public var noStore:Bool;
	public var maxAge:Float;
	public var etag:String;
	// (a document's: whether another visit may see it again)
	public var shared = true;
}

private typedef DiskCacheMeta = {
	url:String,
	status:Int,
	ct:String,
	finalUrl:String,
	etag:String,
	savedAt:Float,
	?maxAge:Float,
	?cd:String,
	?csp:Array<Array<String>>
}

// Centralized browser-process network, LRU + persistent disk cache, cookie store,
// HTML/CSS preload scanner, Sec-Fetch-* metadata headers, Brotli/gzip/deflate
// decoding, in-flight request deduplication, and concurrency limiter.
@:typescript
class NetworkService {
	static inline var PRELOAD_SCAN_BYTES = 65536;
	static inline var PRELOAD_SCAN_CSS_BYTES = 262144;
	static inline var MAX_PRELOAD_IMAGES = 12;
	static inline var MAX_PRELOAD_FONTS = 16;
	static inline var MAX_PRELOAD_IMPORTS = 8;

	static inline var MAX_DISK_ENTRY_BYTES = 4 * 1024 * 1024;
	static inline var MAX_DISK_CACHE_ENTRIES = 500;
	static inline var DISK_CACHE_PRUNE_TARGET = 400;
	static inline var DISK_PRUNE_INTERVAL = 32;
	static inline var DEFAULT_DISK_TTL_SECS = 3600.0;
	static inline var MAX_DISK_TTL_SECS = 30.0 * 86400.0;
	// (Chrome's: how long a cookie that names no SameSite goes with another site's POST, for sign-ins)
	static inline var LAX_POST_MS = 120000.0;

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

	// Persistent disk cache state
	final diskCacheDir:String;
	var diskCacheDirReady = false;
	var diskCachePrunedOnce = false;
	var diskWritesSincePrune = 0;

	// Per-top-level-site storage & partitioned cookie jar:
	// topSite -> (lowercase domain -> entries keyed uniquely by (domain, path, name))
	public final siteStore:SiteStore;
	public final local:LocalStores;
	final cookiesBySite = new Map<String, Map<String, Array<CookieEntry>>>();
	final loadedSites = new Map<String, Bool>();
	var lastCookieCreated:Float = 0.0;

	// In-flight deduplication: cache key -> awaiting continuations
	final inflight = new Map<String, Array<IContinuation<NetResponse>>>();

	// Concurrency semaphore (high-priority queue for Document/Stylesheet/Script)
	var activeRequests = 0;
	final highSemWaiters:Array<IContinuation<Any>> = [];
	final semWaiters:Array<IContinuation<Any>> = [];

	@:typescript public function new(maxCacheBytes:Int = 67108864, maxCacheEntries:Int = 512, maxConcurrent:Int = 12, ?siteStore:SiteStore) {
		this.maxCacheBytes = maxCacheBytes;
		this.maxCacheEntries = maxCacheEntries;
		this.maxConcurrent = maxConcurrent > 0 ? maxConcurrent : 12;
		this.maxSingleEntryBytes = Std.int(Math.min(16 * 1024 * 1024, maxCacheBytes));
		this.diskCacheDir = resolveDiskCacheDir();
		this.siteStore = siteStore != null ? siteStore : SiteStore.shared;
		this.local = new LocalStores(this.siteStore);
	}

	public function clearCache():Void {
		cacheMap.clear();
		lruHead = null;
		lruTail = null;
		cacheBytes = 0;
		cacheCount = 0;
		clearDiskCache();
	}

	public function clearCookies():Void {
		cookiesBySite.clear();
		loadedSites.clear();
	}

	@:typescript public function purgeSiteCookies(topSite:String):Void {
		var ts = topSite != null ? topSite.trim().toLowerCase() : "";
		if (ts == "") return;
		cookiesBySite.remove(ts);
		loadedSites.remove(ts);
	}

	// Flushes all in-memory cookies for topSite to its current ephemeral origin dirs
	// before SiteStore.trustSite() moves the site directory to persistent storage.
	@:typescript public function promoteSiteCookies(topSite:String):Void {
		var ts = topSite != null ? topSite.trim().toLowerCase() : "";
		if (ts == "") return;
		var siteJar = cookiesBySite.get(ts);
		if (siteJar == null) return;
		var origins = new Map<String, Bool>();
		for (list in siteJar) {
			for (c in list) {
				var o = c.origin != null && c.origin != "" ? c.origin : ('https://' + c.domain);
				origins.set(o, true);
			}
		}
		for (o in origins.keys()) {
			persistOriginCookies(ts, o);
		}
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

	// Fetches a URL through the centralized cache, cookie store, deduplicator, and semaphore.
	@:coroutine public function fetchAsync(url:String, kind:String = "Other", nocache:Bool = false, ?initiatorSite:String, ?nav:Navigation, ?top:String):NetResponse {
		// (a form's POST is its own: never another's answer)
		if (nav?.body != null) nocache = true;
		var at = normalizeCacheKey(url);
		if (at == "") {
			return fail(url, "empty url");
		}
		if (kind == "Font" && isSkippedFontUrl(url)) {
			return fail(at, "unsupported font format");
		}
		// (each top site its own cache, as its cookies: another's answers are not found there)
		if (top == null) top = kind == "Document" || initiatorSite == null ? "" : SiteStore.topSiteOf(initiatorSite);
		if (top == "") top = SiteStore.topSiteOf(at);
		var key = partitioned(top, at);

		// 1. Cache lookup (bypassed on nocache / reload): RAM LRU -> persistent disk cache
		if (!nocache) {
			var hit = cacheGet(key);
			if (hit != null) return hit;

			var diskHit = diskCacheGet(key);
			if (diskHit != null) {
				cachePut(key, diskHit);
				maybePreloadFromResponse(kind, diskHit, top);
				return diskHit;
			}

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

		var outcome:FetchOutcome = null;
		var acquired = false;
		try {
			acquireSlot(isHighPriorityKind(kind));
			acquired = true;
			// (all of it, its body too: a slow line's, a release's or a file's)
			var timeoutSecs = kind == "update" || kind == "download" ? 1800.0 : 60.0;
			outcome = try Async.timeout(timeoutSecs, _ -> doFetch(at, kind, initiatorSite, nav, top)) catch (e:CancellationException) {
				if (e is helder.core.async.Async.TimeoutException) {
					failOutcome(at, "request timeout");
				} else {
					throw e;
				}
			} catch (e:Dynamic) {
				failOutcome(at, Std.string(e));
			};
		} catch (e:CancellationException) {
			if (acquired) releaseSlot();
			if (!nocache) finishInflight(key, fail(at, "cancelled"));
			throw e;
		} catch (e:Dynamic) {
			if (acquired) releaseSlot();
			var errRes = fail(at, Std.string(e));
			if (!nocache) finishInflight(key, errRes);
			return errRes;
		}

		if (acquired) releaseSlot();

		var res = outcome.res;
		if (res.ok && res.bytes != null && res.status >= 200 && res.status < 400) {
			if (!outcome.noStore && outcome.shared && nav?.body == null) {
				cachePut(key, res);
				if (res.status == 200 && outcome.maxAge > 0) {
					diskCachePut(key, res, outcome.etag, outcome.maxAge);
				}
			}
			maybePreloadFromResponse(kind, res, top);
		}
		if (!nocache) finishInflight(key, res);
		return res;
	}

	static inline function partitioned(top:String, key:String):String
		return key == "" ? "" : '$top $key';

	function maybePreloadFromResponse(kind:String, res:NetResponse, top:String):Void {
		if (!res.ok || res.bytes == null || res.bytes.length == 0) return;
		if (kind == "Document" && isHtmlDocument(res.ct, res.finalUrl)) {
			var scanLen = res.bytes.length > PRELOAD_SCAN_BYTES ? PRELOAD_SCAN_BYTES : res.bytes.length;
			var htmlStr = try res.bytes.getString(0, scanLen) catch (_:Dynamic) null;
			if (htmlStr != null && htmlStr.length > 0) {
				var docUrl = res.finalUrl;
				Async.launch(_ -> {
					try preloadScan(docUrl, htmlStr) catch (_:Dynamic) {}
				});
			}
		} else if (kind == "Stylesheet" || isCssStylesheet(res.ct, res.finalUrl)) {
			var scanLen = res.bytes.length > PRELOAD_SCAN_CSS_BYTES ? PRELOAD_SCAN_CSS_BYTES : res.bytes.length;
			var cssStr = try res.bytes.getString(0, scanLen) catch (_:Dynamic) null;
			if (cssStr != null && cssStr.length > 0) {
				var cssUrl = res.finalUrl;
				Async.launch(_ -> {
					try preloadScanCss(cssUrl, cssStr, top) catch (_:Dynamic) {}
				});
			}
		}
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

		var docKey = normalizeCacheKey(finalUrl), top = SiteStore.topSiteOf(finalUrl);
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
			if (cacheMap.exists(partitioned(top, subKey)) || inflight.exists(partitioned(top, subKey))) return true;
			queue.push({url: resolved, kind: subKind});
			return true;
		}

		// 1. <link rel="stylesheet" href="...">, <link rel="modulepreload" href="...">, and <link rel="preload" href="...">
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
			} else if (tokens.indexOf("modulepreload") >= 0) {
				enqueue(href, "Script");
			} else if (tokens.indexOf("preload") >= 0) {
				var asAttr = extractAttr(tag, "as");
				var preloadKind = switch (asAttr != null ? asAttr.trim().toLowerCase() : "") {
					case "style": "Stylesheet";
					case "script": "Script";
					case "font": "Font";
					case "image": "Image";
					case _: "Other";
				};
				enqueue(href, preloadKind);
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

	// ---- CSS Preload Scanner (@import + @font-face) ----

	function preloadScanCss(cssUrl:String, cssStr:String, top:String):Void {
		var cleaned = stripCssComments(cssStr);
		var cssKey = normalizeCacheKey(cssUrl);
		var cssIsFile = cssUrl.toLowerCase().startsWith("file://");
		var seen = new Map<String, Bool>();
		seen.set(cssKey, true);

		var queue:Array<{url:String, kind:String}> = [];

		function enqueue(rawUrl:Null<String>, subKind:String):Bool {
			if (rawUrl == null) return false;
			var u = rawUrl.trim();
			if (u == "" || u.startsWith("#")) return false;
			var lower = u.toLowerCase();
			if (lower.startsWith("data:") || lower.startsWith("blob:") || lower.startsWith("javascript:")
				|| lower.startsWith("mailto:") || lower.startsWith("about:")) {
				return false;
			}
			var resolved = CssUrl.resolve(cssUrl, u);
			var subKey = normalizeCacheKey(resolved);
			if (subKey == "" || seen.exists(subKey)) return false;
			var rLower = subKey.toLowerCase();
			var allowedScheme = rLower.startsWith("http://") || rLower.startsWith("https://")
				|| (cssIsFile && rLower.startsWith("file://"));
			if (!allowedScheme) return false;

			seen.set(subKey, true);
			if (cacheMap.exists(partitioned(top, subKey)) || inflight.exists(partitioned(top, subKey))) return true;
			queue.push({url: resolved, kind: subKind});
			return true;
		}

		// 1. @import rules
		var importRe = ~/@import\s+(?:url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s'"]+))\s*\)|"([^"]+)"|'([^']+)')/gi;
		var pos = 0;
		var importCount = 0;
		while (importCount < MAX_PRELOAD_IMPORTS && importRe.matchSub(cleaned, pos)) {
			var p = importRe.matchedPos();
			pos = p.pos + p.len;
			var raw:Null<String> = null;
			for (g in 1...6) {
				var v = importRe.matched(g);
				if (v != null && v != "") {
					raw = v;
					break;
				}
			}
			if (raw != null && enqueue(raw, "Stylesheet")) {
				importCount++;
			}
		}

		// 2. @font-face { ... } — pick ONLY the single best font URL per block (.woff2 > .woff > .ttf > .otf)
		var ffRe = ~/@font-face\s*\{([^}]*)\}/gi;
		var urlRe = ~/url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s'"]+))\s*\)/gi;
		pos = 0;
		var fontCount = 0;
		while (fontCount < MAX_PRELOAD_FONTS && ffRe.matchSub(cleaned, pos)) {
			var block = ffRe.matched(1);
			var p = ffRe.matchedPos();
			pos = p.pos + p.len;
			if (block == null || block == "") continue;

			var bestUrl:Null<String> = null;
			var bestPrio = 0;
			var upos = 0;
			while (urlRe.matchSub(block, upos)) {
				var up = urlRe.matchedPos();
				upos = up.pos + up.len;
				var raw = urlRe.matched(1);
				if (raw == null || raw == "") raw = urlRe.matched(2);
				if (raw == null || raw == "") raw = urlRe.matched(3);
				if (raw == null) continue;
				var prio = fontFormatPriority(raw);
				if (prio > bestPrio) {
					bestPrio = prio;
					bestUrl = raw;
					if (bestPrio == 4) break;
				}
			}

			if (bestUrl != null && enqueue(bestUrl, "Font")) {
				fontCount++;
			}
		}

		for (item in queue) {
			var subUrl = item.url;
			var subKind = item.kind;
			Async.launch(_ -> {
				try fetchAsync(subUrl, subKind, false, cssUrl, null, top) catch (_:Dynamic) {}
			});
		}
	}

	static function stripCssComments(css:String):String {
		var start = css.indexOf("/*");
		if (start < 0) return css;
		var out = new StringBuf();
		var pos = 0;
		while (start >= 0) {
			out.addSub(css, pos, start - pos);
			var end = css.indexOf("*/", start + 2);
			if (end < 0) {
				pos = css.length;
				break;
			}
			pos = end + 2;
			start = css.indexOf("/*", pos);
		}
		if (pos < css.length) out.addSub(css, pos, css.length - pos);
		return out.toString();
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

	static function isCssStylesheet(ct:String, url:String):Bool {
		if (ct != null && ct.toLowerCase().indexOf("text/css") >= 0) return true;
		if (url == null) return false;
		var u = normalizeCacheKey(url).toLowerCase();
		var q = u.indexOf("?");
		if (q >= 0) u = u.substr(0, q);
		return u.endsWith(".css");
	}

	function finishInflight(key:String, res:NetResponse):Void {
		var waiters = inflight.get(key);
		if (waiters == null) return;
		inflight.remove(key);
		for (w in waiters) {
			Async.resumeLater(w, res, null);
		}
	}

	static function isSkippedFontUrl(rawUrl:String):Bool {
		var low = rawUrl.trim().toLowerCase();
		if (low.indexOf("#iefix") >= 0) return true;
		var h = low.indexOf("#");
		if (h >= 0) low = low.substr(0, h);
		var q = low.indexOf("?");
		if (q >= 0) low = low.substr(0, q);
		return low.endsWith(".eot") || low.endsWith(".svg") || low.endsWith(".svgz");
	}

	static function fontFormatPriority(rawUrl:String):Int {
		var low = rawUrl.trim().toLowerCase();
		if (low == "" || low.startsWith("data:") || low.startsWith("blob:")) return 0;
		if (low.indexOf("#iefix") >= 0) return 0;
		var h = low.indexOf("#");
		if (h >= 0) low = low.substr(0, h);
		var q = low.indexOf("?");
		if (q >= 0) low = low.substr(0, q);
		if (low.endsWith(".eot") || low.endsWith(".svg") || low.endsWith(".svgz")) return 0;
		if (low.endsWith(".woff2")) return 4;
		if (low.endsWith(".woff")) return 3;
		if (low.endsWith(".ttf")) return 2;
		if (low.endsWith(".otf")) return 1;
		return 0;
	}

	static inline function isHighPriorityKind(kind:String):Bool {
		return kind == "Document" || kind == "Stylesheet" || kind == "Script";
	}

	@:coroutine function acquireSlot(highPriority:Bool = false):Void {
		if (activeRequests < maxConcurrent) {
			activeRequests++;
			return;
		}
		var waiters = highPriority ? highSemWaiters : semWaiters;
		Async.suspendCancellable(cont -> {
			waiters.push(cont);
			return _ -> waiters.remove(cont);
		});
	}

	function releaseSlot():Void {
		var next = highSemWaiters.length > 0 ? highSemWaiters.shift() : semWaiters.shift();
		if (next != null) {
			next.resume(null, null);
		} else if (activeRequests > 0) {
			activeRequests--;
		}
	}

	@:coroutine function doFetch(url:String, kind:String, initiatorSite:Null<String>, nav:Null<Navigation>, top:String):FetchOutcome {
		if (url.startsWith("file://")) {
			var path = helder.web.host.Remote.path(url);
			return try {
				var bytes = sys.io.File.getBytes(path);
				{
					res: {
						ok: true,
						status: 200,
						ct: guessContentType(path),
						finalUrl: url,
						bytes: bytes,
						err: ""
					},
					noStore: true,
					maxAge: 0.0,
					etag: ""
				};
			} catch (e:Dynamic) {
				failOutcome(url, Std.string(e));
			};
		}

		var u = url;
		var curInitiator = nav != null ? nav.initiator : initiatorSite;
		var body = nav?.body, site = "", tainted = false;
		for (_ in 0...20) {
			var headers = new Map<String, String>();
			headers.set("Accept-Encoding", "gzip, deflate, br");
			headers.set("Sec-Fetch-Dest", nav?.embedded == true ? "iframe" : secFetchDest(kind));
			headers.set("Sec-Fetch-Mode", secFetchMode(kind));
			// (the farthest the redirects have been)
			site = farther(site, secFetchSite(u, curInitiator));
			headers.set("Sec-Fetch-Site", site);
			if (nav != null) {
				headers.set("Upgrade-Insecure-Requests", "1");
				if (nav.user) headers.set("Sec-Fetch-User", "?1");
				var referrer = nav.referrer(u);
				if (referrer != "") headers.set("Referer", referrer);
				if (body != null) {
					headers.set("Origin", nav.origin(tainted));
					headers.set("Content-Type", nav.contentType);
				}
			}

			// (a page goes where its redirects lead, what is in it stays with it)
			var reqTopSite = kind == "Document" ? SiteStore.topSiteOf(u) : top;

			var foreign = nav != null ? (!nav.foreign(u) ? "" : body != null || nav.embedded ? "POST" : "GET") : foreignTo(u, initiatorSite);
			var cookieHdr = cookieHeaderFor(u, true, reqTopSite, foreign);
			if (cookieHdr != "") headers.set("Cookie", cookieHdr);

			var r = Client.request(u.split("#")[0], {
				kind: kind,
				method: body != null ? "POST" : "GET",
				body: body,
				headers: headers,
				followRedirects: false
			});

			storeResponseCookies(u, r.headerList, reqTopSite);

			var loc = r.header("location");
			if (r.status >= 300 && r.status < 400 && loc != null && loc != "") {
				// (307 and 308 send the form again, the others ask for a page)
				if (r.status != 307 && r.status != 308) body = null;
				var next = CssUrl.resolve(u, loc);
				if (!~/^https?:\/\//i.match(next)) return failOutcome(u, "a redirect out of the web");
				if (nav != null && originOf(next) != originOf(u) && originOf(u) != originOf(nav.initiator)) tainted = true;
				u = next;
				continue;
			}

			var bytes = r.body;
			var ce = r.header("content-encoding");
			if (ce != null && bytes != null && bytes.length > 0) {
				bytes = maybeDecompress(ce.toLowerCase(), bytes);
			}

			var ct = r.header("content-type") ?? "";
			var cd = r.header("content-disposition") ?? "";
			var ok = r.status >= 200 && r.status < 400;
			var cc = parseCacheControl(r.header("cache-control"));
			var document = kind == "Document";
			var etag = r.header("etag") ?? "";
			return {
				res: {
					ok: ok,
					status: r.status,
					ct: ct,
					finalUrl: u,
					// (a site's own error page is shown)
					bytes: ok || document && bytes != null && bytes.length > 0 ? bytes : null,
					err: ok ? "" : 'HTTP ${r.status}',
					cd: cd,
					csp: [for (h in r.headerList) if (policy(h[0])) [h[0], h[1]]]
				},
				noStore: cc.noStore,
				maxAge: cc.maxAge,
				etag: etag,
				// (a page as it was before signing in, or with a form's token of a session since gone, is no page to show)
				shared: !document || cc.fresh && r.header("set-cookie") == null && (r.header("vary") ?? "").toLowerCase().indexOf("cookie") < 0
			};
		}
		return failOutcome(u, "too many redirects");
	}

	static function maybeDecompress(encoding:String, body:Bytes):Bytes {
		// Guard against double-decompression on platforms (e.g. NSURLSession) that
		// auto-decompress gzip/deflate/br while preserving the Content-Encoding header.
		var parts = encoding.split(",");
		var cur = body;
		var i = parts.length - 1;
		while (i >= 0) {
			var enc = parts[i].trim().toLowerCase();
			i--;
			if (enc == "" || enc == "identity") continue;
			if (enc == "gzip" || enc == "x-gzip") {
				if (cur.length >= 2 && cur.get(0) == 0x1F && cur.get(1) == 0x8B) {
					cur = try Compression.decompress(Gzip, cur) catch (_:Dynamic) cur;
				}
			} else if (enc == "deflate") {
				if (cur.length >= 2 && (cur.get(0) & 0x0F) == 8 && (((cur.get(0) << 8) | cur.get(1)) % 31) == 0) {
					cur = try Compression.decompress(Deflate, cur) catch (_:Dynamic) cur;
				} else if (!looksUncompressed(cur)) {
					cur = try Compression.decompress(DeflateRaw, cur) catch (_:Dynamic) cur;
				}
			} else if (enc == "br") {
				if (!looksUncompressed(cur)) {
					cur = try Compression.decompress(Brotli, cur) catch (_:Dynamic) cur;
				}
			}
		}
		return cur;
	}

	static function looksUncompressed(body:Bytes):Bool {
		var len = body.length;
		if (len == 0) return true;
		// Check common uncompressed binary magic signatures (images, fonts, UTF-8 BOM)
		if (len >= 4) {
			var b0 = body.get(0);
			var b1 = body.get(1);
			var b2 = body.get(2);
			var b3 = body.get(3);
			if (b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) return true; // PNG
			if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return true; // JPEG
			if (b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38) return true; // GIF8
			if (b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46) return true; // RIFF (WebP)
			if (b0 == 0x77 && b1 == 0x4F && b2 == 0x46 && (b3 == 0x32 || b3 == 0x46)) return true; // wOF2 / wOFF
			if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return true; // TTF
			if (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) return true; // OTTO
		}
		if (len >= 3 && body.get(0) == 0xEF && body.get(1) == 0xBB && body.get(2) == 0xBF) return true; // UTF-8 BOM
		// Plain printable ASCII / whitespace text (HTML, CSS, JS, JSON, SVG)
		if (len >= 2) {
			var sample = len < 64 ? len : 64;
			var allText = true;
			for (i in 0...sample) {
				var c = body.get(i);
				if (!((c >= 0x20 && c <= 0x7E) || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C)) {
					allText = false;
					break;
				}
			}
			if (allText) return true;
		}
		return false;
	}

	static function parseCacheControl(raw:Null<String>):{noStore:Bool, maxAge:Float, fresh:Bool} {
		// (it names a time itself)
		var fresh = false;
		var noStore = false;
		var noCache = false;
		var maxAge = DEFAULT_DISK_TTL_SECS;
		if (raw != null && raw != "") {
			for (part in raw.split(",")) {
				var p = part.trim().toLowerCase();
				if (p == "no-store") {
					noStore = true;
				} else if (p == "no-cache") {
					noCache = true;
				} else if (p.startsWith("max-age=")) {
					var valStr = p.substr(8).trim();
					if (valStr.startsWith("\"") && valStr.endsWith("\"") && valStr.length >= 2) {
						valStr = valStr.substr(1, valStr.length - 2);
					}
					var secs = Std.parseInt(valStr);
					if (secs != null) {
						fresh = secs > 0;
						if (secs <= 0) {
							maxAge = 0.0;
						} else {
							maxAge = secs > MAX_DISK_TTL_SECS ? MAX_DISK_TTL_SECS : secs;
						}
					}
				}
			}
		}
		if (noStore) return {noStore: true, maxAge: 0.0, fresh: false};
		if (noCache) return {noStore: false, maxAge: 0.0, fresh: false};
		return {noStore: false, maxAge: maxAge, fresh: fresh};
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

	static function farther(a:String, b:String):String
		return a == "cross-site" || a == "same-site" && b == "same-origin" ? a : b;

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

	// foreign: the method another site's page navigates here with ("": not another's; FETCH: asks for what is in it)
	@:typescript public function cookieHeaderFor(url:String, includeHttpOnly:Bool = true, ?topSite:String, foreign:String = ""):String {
		var host = SiteKey.hostOf(url);
		if (host == null || host == "") return "";
		var ts = resolveTopSite(url, topSite);
		if (ts == "") return "";

		ensureSiteCookiesLoaded(ts);
		var siteJar = cookiesBySite.get(ts);
		if (siteJar == null) return "";

		var isSecure = secureUrl(url);
		var reqPath = pathOf(url);
		var now = nowSecs();
		var matched:Array<CookieEntry> = [];
		var dirtyOrigins:Null<Map<String, Bool>> = null;

		var cur:Null<String> = host;
		while (cur != null && cur != "") {
			var list = siteJar.get(cur);
			if (list != null && list.length > 0) {
				var i = 0;
				while (i < list.length) {
					var c = list[i];
					if (c.expiresAt > 0 && now >= c.expiresAt) {
						var co = c.origin != null && c.origin != "" ? c.origin : "";
						if (co != "") {
							if (dirtyOrigins == null) dirtyOrigins = new Map<String, Bool>();
							dirtyOrigins.set(co, true);
						}
						list.splice(i, 1);
						continue;
					}
					var domainOk = c.hostOnly ? (host == c.domain) : (host == c.domain || host.endsWith("." + c.domain));
					if (domainOk && pathMatches(reqPath, c.path) && (!c.secure || isSecure) && (includeHttpOnly || !c.httpOnly)
						&& (foreign == "" || goesForeign(c, foreign, now))) {
						matched.push(c);
					}
					i++;
				}
				if (list.length == 0) siteJar.remove(cur);
			}
			var dot = cur.indexOf(".");
			cur = dot >= 0 ? cur.substr(dot + 1) : null;
		}

		if (dirtyOrigins != null) {
			for (o in dirtyOrigins.keys()) persistOriginCookies(ts, o);
		}

		if (matched.length == 0) return "";
		// RFC 6265 §5.4: cookies with longer paths first, then earlier creation-times
		matched.sort((a, b) -> {
			var dp = b.path.length - a.path.length;
			if (dp != 0) return dp;
			var ca = a.createdAt ?? 0.0;
			var cb = b.createdAt ?? 0.0;
			return ca < cb ? -1 : (ca > cb ? 1 : 0);
		});

		var pairs:Array<String> = [];
		for (c in matched) {
			pairs.push('${c.name}=${c.value}');
		}
		return pairs.join("; ");
	}

	// (in another site's page: SameSite=None alone)
	public static function foreignTo(url:String, initiator:Null<String>):String
		return initiator == null || initiator == "" || SiteKey.ofUrl(initiator) == SiteKey.ofUrl(url) ? "" : "FETCH";

	static function goesForeign(c:CookieEntry, method:String, now:Float):Bool
		return switch c.sameSite ?? "" {
			case "none": true;
			case "strict": false;
			case "lax": method == "GET";
			case _: method == "GET" || method == "POST" && now * 1000.0 - (c.createdAt ?? 0.0) < LAX_POST_MS;
		}

	// (a program on this machine is as good as https, as browsers have it)
	static function secureUrl(url:String):Bool {
		if (url.trim().toLowerCase().startsWith("https://")) return true;
		var host = SiteKey.hostOf(url) ?? "";
		return host == "localhost" || host.endsWith(".localhost") || host == "[::1]" || ~/^127(\.[0-9]+){3}$/.match(host);
	}

	@:typescript public function setCookieFromScript(url:String, raw:String, ?topSite:String):Void {
		storeCookie(url, raw, true, topSite);
	}

	// (a Content Security Policy header: what a document's policies come from)
	static function policy(name:String):Bool {
		var n = name.toLowerCase();
		return n == "content-security-policy" || n == "content-security-policy-report-only";
	}

	@:typescript public function storeResponseCookies(requestUrl:String, headerList:Array<Array<String>>, ?topSite:String):Void {
		if (headerList == null) return;
		for (pair in headerList) {
			if (pair.length < 2) continue;
			if (pair[0].toLowerCase() != "set-cookie") continue;
			storeCookie(requestUrl, pair[1], false, topSite);
		}
	}

	function storeCookie(requestUrl:String, raw:String, fromScript:Bool, ?topSite:String):Void {
		if (raw == null || raw == "") return;
		var requestHost = SiteKey.hostOf(requestUrl);
		if (requestHost == null || requestHost == "") return;
		var ts = resolveTopSite(requestUrl, topSite);
		if (ts == "") return;
		var reqOrigin = SiteStore.originOf(requestUrl);
		if (reqOrigin == "") reqOrigin = 'https://$requestHost';

		ensureSiteCookiesLoaded(ts);
		var siteJar = cookiesBySite.get(ts);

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
		var rootPath = false;
		var secure = false;
		var httpOnly = false;
		var expiresAt = 0.0;
		var sameSite = "";
		var maxAge:Null<Int> = null;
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
					rootPath = av == "/";
				case "secure":
					secure = true;
				case "httponly":
					if (!fromScript) httpOnly = true;
				case "max-age":
					maxAge = Std.parseInt(av) ?? maxAge;
				case "expires":
					var at = @:privateAccess helder.js.dom.Cookies.date(av);
					// (0 is a session's)
					if (at != null) expiresAt = Math.max(1.0, at / 1000.0);
				case "samesite":
					var v = av.toLowerCase();
					sameSite = v == "lax" || v == "strict" || v == "none" ? v : "";
				case _:
			}
		}
		if (maxAge != null) expiresAt = maxAge <= 0 ? 1.0 : now + maxAge;
		var remove = expiresAt > 0 && expiresAt <= now;
		var prefix = name.toLowerCase();
		if (secure && !secureUrl(requestUrl)) return;
		if (sameSite == "none" && !secure) return;
		if (!secure && (prefix.startsWith("__secure-") || prefix.startsWith("__host-"))) return;
		if (prefix.startsWith("__host-") && (!hostOnly || !rootPath)) return;

		var list = siteJar != null ? siteJar.get(targetDomain) : null;
		var existingIdx = -1;
		var oldOrigin = "";
		if (list != null) {
			for (i in 0...list.length) {
				var c = list[i];
				if (c.name == name && c.path == cookiePath) {
					existingIdx = i;
					oldOrigin = c.origin != null ? c.origin : "";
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
				if (list.length == 0 && siteJar != null) siteJar.remove(targetDomain);
				if (oldOrigin != "" && oldOrigin != reqOrigin) persistOriginCookies(ts, oldOrigin);
				persistOriginCookies(ts, reqOrigin);
			}
			return;
		}

		// (another value is a new cookie, for LAX_POST_MS)
		var existingCreated = (list != null && existingIdx >= 0 && list[existingIdx].value == value && list[existingIdx].createdAt != null) ? list[existingIdx].createdAt : 0.0;
		var createdAt = existingCreated > 0.0 ? existingCreated : nextCookieCreated(now);

		var entry:CookieEntry = {
			name: name,
			value: value,
			domain: targetDomain,
			hostOnly: hostOnly,
			path: cookiePath,
			secure: secure,
			httpOnly: httpOnly,
			expiresAt: expiresAt,
			sameSite: sameSite,
			origin: reqOrigin,
			createdAt: createdAt
		};

		if (siteJar == null) {
			siteJar = new Map<String, Array<CookieEntry>>();
			cookiesBySite.set(ts, siteJar);
		}
		if (list == null) {
			list = [];
			siteJar.set(targetDomain, list);
		}
		if (existingIdx >= 0) {
			list[existingIdx] = entry;
		} else {
			list.push(entry);
		}
		if (oldOrigin != "" && oldOrigin != reqOrigin) persistOriginCookies(ts, oldOrigin);
		persistOriginCookies(ts, reqOrigin);
	}

	function nextCookieCreated(nowSec:Float):Float {
		var t = nowSec * 1000.0;
		if (t <= lastCookieCreated) t = lastCookieCreated + 0.001;
		lastCookieCreated = t;
		return t;
	}

	static inline function resolveTopSite(url:String, ?topSite:String):String {
		if (topSite != null && topSite.trim() != "") return topSite.trim().toLowerCase();
		return SiteStore.topSiteOf(url);
	}

	function ensureSiteCookiesLoaded(topSite:String):Void {
		if (topSite == "" || loadedSites.exists(topSite)) return;
		loadedSites.set(topSite, true);
		#if sys
		var sdir = siteStore.siteDir(topSite);
		if (sdir == "" || !(try sys.FileSystem.exists(sdir) catch (_:Dynamic) false)) return;
		var subdirs = try sys.FileSystem.readDirectory(sdir) catch (_:Dynamic) return;
		var now = nowSecs();
		var siteJar = cookiesBySite.get(topSite);
		for (sub in subdirs) {
			var cpath = Path.join([sdir, sub, "cookies.json"]);
			if (!(try sys.FileSystem.exists(cpath) catch (_:Dynamic) false)) continue;
			var rawText = try sys.io.File.getContent(cpath) catch (_:Dynamic) null;
			if (rawText == null || rawText.trim() == "") continue;
			try {
				var parsed:Dynamic = Json.parse(rawText);
				var originLabel:String = "";
				var arr:Null<Array<Dynamic>> = null;
				if (Std.isOfType(parsed, Array)) {
					arr = cast parsed;
				} else if (parsed != null && Std.isOfType(parsed.cookies, Array)) {
					if (Std.isOfType(parsed.origin, String)) originLabel = parsed.origin;
					arr = cast parsed.cookies;
				}
				if (arr == null) continue;
				for (item in arr) {
					if (item == null || !Std.isOfType(item.name, String) || !Std.isOfType(item.domain, String)) continue;
					var exp:Float = item.expiresAt != null ? (item.expiresAt : Float) : 0.0;
					if (exp > 0 && now >= exp) continue;
					var dom:String = (item.domain : String).toLowerCase();
					var created:Float = item.createdAt != null ? (item.createdAt : Float) : 0.0;
					if (created > lastCookieCreated) lastCookieCreated = created;
					var entry:CookieEntry = {
						name: item.name,
						value: item.value != null ? Std.string(item.value) : "",
						domain: dom,
						hostOnly: item.hostOnly == true,
						path: (item.path != null && Std.isOfType(item.path, String)) ? item.path : "/",
						secure: item.secure == true,
						httpOnly: item.httpOnly == true,
						expiresAt: exp,
						sameSite: Std.isOfType(item.sameSite, String) ? item.sameSite : "",
						origin: (item.origin != null && Std.isOfType(item.origin, String)) ? item.origin : (originLabel != "" ? originLabel : 'https://$dom'),
						createdAt: created
					};
					if (siteJar == null) {
						siteJar = new Map<String, Array<CookieEntry>>();
						cookiesBySite.set(topSite, siteJar);
					}
					var list = siteJar.get(dom);
					if (list == null) {
						list = [];
						siteJar.set(dom, list);
					}
					var replaced = false;
					for (i in 0...list.length) {
						if (list[i].name == entry.name && list[i].path == entry.path) {
							list[i] = entry;
							replaced = true;
							break;
						}
					}
					if (!replaced) list.push(entry);
				}
			} catch (_:Dynamic) {}
		}
		#end
	}

	function persistOriginCookies(topSite:String, origin:String):Void {
		#if sys
		if (topSite == "" || origin == "") return;
		var siteJar = cookiesBySite.get(topSite);
		var now = nowSecs();
		var out:Array<CookieEntry> = [];
		if (siteJar != null) {
			for (list in siteJar) {
				for (c in list) {
					if (c.expiresAt > 0 && now >= c.expiresAt) continue;
					var co = c.origin != null && c.origin != "" ? c.origin : ('https://' + c.domain);
					if (co == origin) out.push(c);
				}
			}
		}
		if (out.length == 0) {
			var p = Path.join([siteStore.originDirPath(topSite, origin), "cookies.json"]);
			if (p != "" && (try sys.FileSystem.exists(p) catch (_:Dynamic) false)) {
				try sys.FileSystem.deleteFile(p) catch (_:Dynamic) {}
			}
			return;
		}
		var odir = siteStore.originDir(topSite, origin);
		if (odir == "") return;
		var path = Path.join([odir, "cookies.json"]);
		SiteStore.atomicWriteString(path, Json.stringify({origin: origin, cookies: out}));
		#end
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

	// ---- Persistent Disk Cache ----

	static function resolveDiskCacheDir():String {
		#if sys
		var tmp = Sys.getEnv("TMPDIR");
		if (tmp == null || tmp == "") tmp = Sys.getEnv("TEMP");
		if (tmp == null || tmp == "") tmp = Sys.getEnv("TMP");
		if (tmp == null || tmp == "") tmp = "/tmp";
		while (tmp.length > 1 && (tmp.endsWith("/") || tmp.endsWith("\\"))) {
			tmp = tmp.substr(0, tmp.length - 1);
		}
		return tmp + "/helder-browser-http-cache";
		#else
		return "";
		#end
	}

	static inline function isHttpUrl(url:String):Bool {
		var lower = url.toLowerCase();
		return lower.startsWith("http://") || lower.startsWith("https://");
	}

	function ensureDiskCacheDir():Bool {
		#if sys
		if (diskCacheDir == "") return false;
		if (diskCacheDirReady) return true;
		try {
			if (!sys.FileSystem.exists(diskCacheDir)) {
				sys.FileSystem.createDirectory(diskCacheDir);
			}
			diskCacheDirReady = true;
			return true;
		} catch (_:Dynamic) {
			return false;
		}
		#else
		return false;
		#end
	}

	function diskCacheGet(key:String):Null<NetResponse> {
		#if sys
		if (diskCacheDir == "" || !isHttpUrl(key.substr(key.indexOf(" ") + 1))) return null;
		try {
			var hash = Sha256.encode(key);
			var metaPath = '$diskCacheDir/$hash.meta';
			var bodyPath = '$diskCacheDir/$hash.body';
			if (!sys.FileSystem.exists(metaPath) || !sys.FileSystem.exists(bodyPath)) return null;

			var meta:DiskCacheMeta = Json.parse(sys.io.File.getContent(metaPath));
			if (meta == null || meta.url != key || meta.status != 200) return null;

			var savedAt:Float = meta.savedAt;
			var maxAge:Float = meta.maxAge != null ? meta.maxAge : DEFAULT_DISK_TTL_SECS;
			if (savedAt <= 0 || maxAge <= 0 || (nowSecs() - savedAt) > maxAge) {
				try sys.FileSystem.deleteFile(metaPath) catch (_:Dynamic) {}
				try sys.FileSystem.deleteFile(bodyPath) catch (_:Dynamic) {}
				return null;
			}

			var bytes = sys.io.File.getBytes(bodyPath);
			if (bytes == null) return null;
			return {
				ok: true,
				status: 200,
				ct: meta.ct != null ? meta.ct : "",
				finalUrl: (meta.finalUrl != null && meta.finalUrl != "") ? meta.finalUrl : key,
				bytes: bytes,
				err: "",
				cd: meta.cd != null ? meta.cd : "",
				csp: meta.csp
			};
		} catch (_:Dynamic) {
			return null;
		}
		#else
		return null;
		#end
	}

	function diskCachePut(key:String, res:NetResponse, etag:String, maxAge:Float):Void {
		#if sys
		if (!res.ok || res.status != 200 || res.bytes == null || res.bytes.length > MAX_DISK_ENTRY_BYTES) return;
		if (maxAge <= 0 || !isHttpUrl(key.substr(key.indexOf(" ") + 1))) return;
		if (!ensureDiskCacheDir()) return;
		try {
			var hash = Sha256.encode(key);
			var metaPath = '$diskCacheDir/$hash.meta';
			var bodyPath = '$diskCacheDir/$hash.body';
			var meta:DiskCacheMeta = {
				url: key,
				status: res.status,
				ct: res.ct,
				finalUrl: res.finalUrl,
				etag: etag,
				savedAt: nowSecs(),
				maxAge: maxAge,
				cd: res.cd != null ? res.cd : "",
				csp: res.csp
			};
			sys.io.File.saveBytes(bodyPath, res.bytes);
			sys.io.File.saveContent(metaPath, Json.stringify(meta));
			diskWritesSincePrune++;
			if (!diskCachePrunedOnce || diskWritesSincePrune >= DISK_PRUNE_INTERVAL) {
				diskCachePrunedOnce = true;
				diskWritesSincePrune = 0;
				pruneDiskCache();
			}
		} catch (_:Dynamic) {}
		#end
	}

	function pruneDiskCache():Void {
		#if sys
		if (diskCacheDir == "") return;
		try {
			if (!sys.FileSystem.exists(diskCacheDir)) return;
			var files = sys.FileSystem.readDirectory(diskCacheDir);
			var metas:Array<{base:String, mtime:Float}> = [];
			for (f in files) {
				if (!f.endsWith(".meta")) continue;
				var full = '$diskCacheDir/$f';
				var mtime = try sys.FileSystem.stat(full).mtime.getTime() catch (_:Dynamic) 0.0;
				metas.push({base: f.substr(0, f.length - 5), mtime: mtime});
			}
			if (metas.length <= MAX_DISK_CACHE_ENTRIES) return;
			metas.sort((a, b) -> a.mtime < b.mtime ? -1 : (a.mtime > b.mtime ? 1 : 0));
			var toRemove = metas.length - DISK_CACHE_PRUNE_TARGET;
			for (i in 0...toRemove) {
				var base = metas[i].base;
				try sys.FileSystem.deleteFile('$diskCacheDir/$base.meta') catch (_:Dynamic) {}
				try sys.FileSystem.deleteFile('$diskCacheDir/$base.body') catch (_:Dynamic) {}
			}
		} catch (_:Dynamic) {}
		#end
	}

	function clearDiskCache():Void {
		#if sys
		if (diskCacheDir == "") return;
		try {
			if (!sys.FileSystem.exists(diskCacheDir)) return;
			for (f in sys.FileSystem.readDirectory(diskCacheDir)) {
				if (f.endsWith(".meta") || f.endsWith(".body")) {
					try sys.FileSystem.deleteFile('$diskCacheDir/$f') catch (_:Dynamic) {}
				}
			}
		} catch (_:Dynamic) {}
		#end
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

	static inline function failOutcome(url:String, err:String):FetchOutcome {
		return {
			res: fail(url, err),
			noStore: true,
			maxAge: 0.0,
			etag: ""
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
