package helder.web.fetch;

import haxe.Exception;
import haxe.crypto.Base64;
import haxe.crypto.Sha256;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.web.async.http.Client;
import helder.core.url.Url;
import helder.web.crypto.CryptoBackend.CryptoBackends;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Request.RequestInit;
import helder.web.file.MimeType;
import helder.web.file.ObjectUrl;

// The Fetch Standard's fetch() algorithm (fetch.spec.whatwg.org, 5.6), routed
// through helder.web.async.http.Client.request (so CDP Network observation and
// every platform HTTP stack / TLS fallback stay in one chokepoint).
@:typescript
class Fetch {
	static inline var MAX_REDIRECTS = 20;
	static inline var MAX_KEEPALIVE_BYTES = 65536;

	// Optional browser HTTP transport & cookie jar hooks (wired by ContentProcess; null in standalone/WPT)
	@:noCompletion public static var transport:Null<(url:String, opt:RequestOptions) -> Task<Reply>> = null;
	@:noCompletion public static var cookieHeader:Null<(url:String, method:String, sameOrigin:Bool) -> Task<String>> = null;
	@:noCompletion public static var cookieStore:Null<(url:String, setCookies:Array<String>) -> Void> = null;

	@:noCompletion @:coroutine public static function sendHttp(url:String, opt:RequestOptions):Reply {
		var t = transport;
		return t != null ? t(url, opt).await() : Client.request(url, opt);
	}

	public static function fetch(input:String, ?init:RequestInit):Task<Response> {
		var req:Request;
		try {
			req = new Request(input, init);
		} catch (e:Exception) {
			return Task.rejected(e);
		}
		return start(req);
	}

	public static function fetchRequest(input:Request, ?init:RequestInit):Task<Response> {
		var req:Request;
		try {
			req = init == null && !input.bodyUsed ? input : Request.from(input, init);
		} catch (e:Exception) {
			return Task.rejected(e);
		}
		return start(req);
	}

	static function start(req:Request):Task<Response> {
		var signal = req.signal;
		if (signal != null && signal.aborted) return Task.rejected(FetchError.abort(signal.reason));
		var peek = req.peekBody();
		if (req.keepalive && peek != null && peek.length > MAX_KEEPALIVE_BYTES)
			return Task.rejected(FetchError.typeError("Request body exceeds keepalive 64 KiB limit"));
		var parsed = Url.parse(req.url);
		if (parsed == null) return Task.rejected(FetchError.typeError('Invalid URL: ${req.url}'));
		if (parsed.scheme == "data") {
			try return Task.resolved(fetchData(parsed, req)) catch (e:Exception) return Task.rejected(e);
		}
		if (parsed.scheme == "blob") {
			try return Task.resolved(fetchBlob(parsed, req)) catch (e:Exception) return Task.rejected(e);
		}
		if (parsed.scheme != "http" && parsed.scheme != "https")
			return Task.rejected(FetchError.typeError('Unsupported URL scheme: ${parsed.scheme}:'));
		return Async.launch(task -> {
			if (signal != null && signal.aborted) throw FetchError.abort(signal.reason);
			var unsub:Null<() -> Void> = null;
			if (signal != null) unsub = signal.onAbort(() -> task.cancelChildren());
			try {
				var res = task.async(_ -> run(req)).await();
				if (unsub != null) unsub();
				if (signal != null && signal.aborted) throw FetchError.abort(signal.reason);
				res;
			} catch (e:Exception) {
				if (unsub != null) unsub();
				if (signal != null && signal.aborted) throw FetchError.abort(signal.reason);
				throw e;
			}
		});
	}

	// Coroutine entry point for Haxe async callers already inside a coroutine.
	@:coroutine public static function run(request:Request):Response {
		var parsed = Url.parse(request.url);
		if (parsed == null) throw FetchError.typeError('Invalid URL: ${request.url}');
		var peek = request.peekBody();
		if (request.keepalive && peek != null && peek.length > MAX_KEEPALIVE_BYTES)
			throw FetchError.typeError("Request body exceeds keepalive 64 KiB limit");
		if (parsed.scheme == "data") return fetchData(parsed, request);
		if (parsed.scheme == "blob") return fetchBlob(parsed, request);
		if (parsed.scheme != "http" && parsed.scheme != "https")
			throw FetchError.typeError('Unsupported URL scheme: ${parsed.scheme}:');

		var baseUrl = request.baseUrl;
		var baseParsed = baseUrl != null && baseUrl != "" ? Url.parse(baseUrl) : null;
		var clientOrigin = baseParsed != null ? baseParsed.origin() : null;

		var method = request.method;
		var headers = request.headers.clone(None);

		var body:Null<Bytes> = request.hasBody() ? request.consumeBytes() : null;
		var current = parsed;
		var currentUrl = current.href(true);
		var currentReferrer = request.referrer;
		var currentPolicy = request.referrerPolicy;
		var redirected = false;
		var redirectCount = 0;
		var taintedOrigin = false;
		var everCrossOrigin = false;
		var corsMode = false;

		while (true) {
			if (request.signal != null && request.signal.aborted)
				throw FetchError.abort(request.signal.reason);

			var isCrossOrigin = clientOrigin != null && current.origin() != clientOrigin;
			if (isCrossOrigin) {
				everCrossOrigin = true;
				if (request.mode == "same-origin")
					throw FetchError.typeError('Cross-origin request blocked by same-origin mode: $currentUrl');
				if (request.mode == "no-cors" && request.redirect != "follow")
					throw FetchError.typeError('Cross-origin no-cors request requires redirect: "follow"');
				if (request.mode == "cors") corsMode = true;
			}

			// Compute default Accept/Accept-Language/User-Agent, Origin, and Referer per current hop.
			var sendHeaders = headers.clone(None);
			if (!sendHeaders.has("accept")) sendHeaders.appendUnchecked("Accept", "*/*");
			if (!sendHeaders.has("accept-language")) sendHeaders.appendUnchecked("Accept-Language", "*");
			if (sendHeaders.has("range") && !sendHeaders.has("accept-encoding"))
				sendHeaders.setUnchecked("Accept-Encoding", "identity");
			var userAgent = sendHeaders.get("user-agent");
			if (userAgent == null) {
				userAgent = helder.web.UserAgent.text();
				sendHeaders.setUnchecked("User-Agent", userAgent);
			}
			var referer = computeReferer(currentReferrer, currentPolicy, baseParsed, current);
			currentReferrer = referer ?? "";
			if (referer != null) sendHeaders.setUnchecked("Referer", referer);
			var effectiveOrigin = taintedOrigin ? "null" : (clientOrigin ?? "null");
			var sendOrigin = (request.mode != "cors" && referer == null) ? "null" : effectiveOrigin;
			if (clientOrigin != null && (isCrossOrigin || corsMode || (method != "GET" && method != "HEAD"))) {
				sendHeaders.setUnchecked("Origin", sendOrigin);
			}

			// CORS preflight (WHATWG Fetch §4.9) for cross-origin cors requests with
			// non-safelisted method or headers (including after cross-origin redirects).
			if ((isCrossOrigin || corsMode) && request.mode == "cors") {
				var unsafeHeaders = collectCorsUnsafeHeaderNames(headers);
				var needsPreflight = !isCorsSafelistedMethod(method) || unsafeHeaders.length > 0;
				if (needsPreflight) {
					runCorsPreflight(currentUrl, method, unsafeHeaders, effectiveOrigin, referer, request.credentials, request.ca, userAgent, "Fetch");
				}
			}

			var includeCookies = request.credentials == "include" || (request.credentials == "same-origin" && !isCrossOrigin);
			if (includeCookies && cookieHeader != null && sendHeaders.get("cookie") == null) {
				var ck = cookieHeader(currentUrl, method, !isCrossOrigin).await();
				if (ck != null && ck != "") sendHeaders.setUnchecked("Cookie", ck);
			}

			var reply:Reply;
			try {
				reply = sendHttp(currentUrl, {
					method: method,
					headerList: sendHeaders.wirePairs(),
					body: body,
					followRedirects: false,
					ca: request.ca,
					kind: "Fetch",
				});
			} catch (e:CancellationException) {
				throw e;
			} catch (e:FetchError) {
				throw e;
			} catch (e:Exception) {
				throw FetchError.typeError('fetch failed: ${e.message}');
			}

			// Ignore/reject raw 1xx interim responses (except 101 Switching Protocols) when no final response follows.
			if (reply.status >= 100 && reply.status < 200 && reply.status != 101)
				throw FetchError.typeError('Unexpected interim response status: ${reply.status}');

			// Reject responses containing NUL bytes in header values.
			for (pair in reply.headerList) {
				if (pair.length >= 2 && hasNulByte(pair[1]))
					throw FetchError.typeError("Response header value contains NUL byte");
			}

			if (includeCookies && cookieStore != null) {
				var setCookies:Array<String> = [];
				for (pair in reply.headerList) {
					if (pair.length >= 2 && pair[0].toLowerCase() == "set-cookie") setCookies.push(pair[1]);
				}
				if (setCookies.length > 0) cookieStore(currentUrl, setCookies);
			}

			// RFC 9112 §6.3: validate multiple / comma-separated Content-Length headers.
			var validContentLength = validateContentLength(reply.headerList);

			// CORS check on cross-origin / CORS-mode responses before redirect processing.
			if (corsMode && request.mode == "cors") {
				try {
					checkCorsResponse(reply, effectiveOrigin, request.credentials);
				} catch (e:Exception) {
					preflightCacheClear(effectiveOrigin, request.credentials == "include", currentUrl);
					throw e;
				}
			}

			// Cross-Origin-Resource-Policy check (WHATWG Fetch §3.3) on no-cors responses (including redirects).
			if (request.mode == "no-cors" && baseParsed != null) {
				checkCorp(reply, baseParsed, current);
			}

			if (Response.isRedirectStatus(reply.status)) {
				if (request.redirect == "error")
					throw FetchError.typeError('Redirect not allowed for $currentUrl');
				if (request.redirect == "manual")
					return Response.opaqueRedirect(currentUrl);
				var location = findHeaderValue(reply.headerList, "location");
				if (location != null) {
					if (location == "")
						throw FetchError.typeError('Empty redirect location for $currentUrl');
					redirectCount++;
					if (redirectCount > MAX_REDIRECTS)
						throw FetchError.typeError('Too many redirects for ${request.url}');
					var next = Url.parse(location, current);
					if (next == null || (next.scheme != "http" && next.scheme != "https"))
						throw FetchError.typeError('Invalid redirect location: $location');
					if (corsMode && next.hasCredentials())
						throw FetchError.typeError('Cross-origin redirect to URL with credentials is forbidden');
					var respPolicy = parseReferrerPolicyHeader(reply.headerList);
					if (respPolicy != null) currentPolicy = respPolicy;
					if (next.origin() != current.origin()) {
						if (isCrossOrigin) taintedOrigin = true;
						headers.deleteUnchecked("authorization");
						headers.deleteUnchecked("proxy-authorization");
						headers.deleteUnchecked("cookie");
					}
					if (((reply.status == 301 || reply.status == 302) && method == "POST")
						|| (reply.status == 303 && method != "GET" && method != "HEAD")) {
						method = "GET";
						body = null;
						headers.deleteUnchecked("content-encoding");
						headers.deleteUnchecked("content-language");
						headers.deleteUnchecked("content-location");
						headers.deleteUnchecked("content-type");
						headers.deleteUnchecked("content-length");
					}
					current = next;
					currentUrl = current.href(true);
					redirected = true;
					continue;
				}
			}

			var finalUrl = reply.url != "" ? reply.url : currentUrl;
			var wasRedirected = redirected || reply.redirected;
			var resBody = (method == "HEAD" || Response.isNullBodyStatus(reply.status)) ? null : reply.body;
			// an encoded body's length is what was sent, not what it decodes to
			var encoded = findHeaderValue(reply.headerList, "content-encoding") != null;
			if (resBody != null && !encoded && validContentLength != null && resBody.length > validContentLength) {
				var sliced = Bytes.alloc(validContentLength);
				if (validContentLength > 0) sliced.blit(0, resBody, 0, validContentLength);
				resBody = sliced;
			}

			// Handle opaque (no-cors cross-origin) responses.
			if (everCrossOrigin && request.mode == "no-cors") {
				if (request.integrity != "")
					throw FetchError.typeError("Subresource Integrity check failed for opaque response");
				return Response.opaque();
			}

			// Verify Subresource Integrity metadata if specified.
			if (request.integrity != "") {
				if (!verifyIntegrity(request.integrity, resBody ?? Bytes.alloc(0)))
					throw FetchError.typeError("Subresource Integrity check failed");
			}

			// Build filtered response headers & type.
			if (corsMode && request.mode == "cors") {
				var corsHeaders = filterCorsResponseHeaders(reply.headerList, request.credentials);
				return Response.make("cors", finalUrl, wasRedirected, reply.status, reply.statusText, corsHeaders, resBody, request.signal);
			}

			var basicHeaders = clientOrigin != null ? filterBasicResponseHeaders(reply.headerList) : Headers.fromPairs(reply.headerList, Immutable);
			return Response.make("basic", finalUrl, wasRedirected, reply.status, reply.statusText, basicHeaders, resBody, request.signal);
		}
	}

	// WHATWG Fetch §4.5: scheme fetch for blob: URLs.
	static function fetchBlob(parsed:Url, request:Request):Response {
		if (request.method != "GET")
			throw FetchError.typeError('Blob URL fetch only supports GET, got ${request.method}');
		var full = parsed.href(true);
		var blob = request.blobEntry != null ? request.blobEntry : ObjectUrl.resolve(full);
		if (blob == null) throw FetchError.typeError('Blob URL not found: $full');

		var ct = MimeType.parse(blob.type) != null ? blob.type : "";
		var fullLength = blob.size;
		var rangeHeader = request.headers.get("range");
		if (rangeHeader != null) {
			var parsedRange = ObjectUrl.parseSingleRange(rangeHeader, fullLength);
			if (parsedRange == null)
				throw FetchError.typeError('Invalid or unsatisfiable Range header for blob URL: $rangeHeader');
			var sliceLen = parsedRange.end - parsedRange.start + 1;
			var sliced = Bytes.alloc(sliceLen);
			if (sliceLen > 0) sliced.blit(0, blob.data, parsedRange.start, sliceLen);
			if (request.integrity != "" && !verifyIntegrity(request.integrity, sliced))
				throw FetchError.typeError("Subresource Integrity check failed");
			var headers = new Headers();
			headers.appendUnchecked("content-length", Std.string(sliceLen));
			headers.appendUnchecked("content-type", ct);
			headers.appendUnchecked("content-range", 'bytes ${parsedRange.start}-${parsedRange.end}/$fullLength');
			headers.guard = Immutable;
			return Response.make("basic", full, false, 206, "Partial Content", headers, sliced, request.signal);
		}

		var headers = new Headers();
		headers.appendUnchecked("content-length", Std.string(fullLength));
		headers.appendUnchecked("content-type", ct);
		headers.guard = Immutable;

		var bytes = blob.copyBytes();
		if (request.integrity != "" && !verifyIntegrity(request.integrity, bytes))
			throw FetchError.typeError("Subresource Integrity check failed");
		return Response.make("basic", full, false, 200, "OK", headers, bytes, request.signal);
	}

	// WHATWG Fetch §6: data: URL processor.
	static function fetchData(parsed:Url, request:Request):Response {
		var full = parsed.href(true);
		var rest = full.substr(5); // strip "data:"
		var comma = rest.indexOf(",");
		if (comma < 0) throw FetchError.typeError('Invalid data URL: $full');
		var meta = rest.substr(0, comma);
		var encoded = rest.substr(comma + 1);

		// Remove leading and trailing HTTP whitespace from mimeType.
		meta = BodyCodec.trimHttpWhitespace(meta);

		var isBase64 = false;
		// Check for ";" followed by zero or more 0x20 SPACE followed by ASCII case-insensitive "base64".
		if (meta.length >= 7) {
			var suffix = MimeType.asciiLower(meta.substr(meta.length - 6));
			if (suffix == "base64") {
				var idx = meta.length - 7;
				while (idx >= 0 && StringTools.fastCodeAt(meta, idx) == 0x20)
					idx--;
				if (idx >= 0 && StringTools.fastCodeAt(meta, idx) == ';'.code) {
					isBase64 = true;
					meta = meta.substr(0, idx);
				}
			}
		}

		if (StringTools.startsWith(meta, ";")) meta = "text/plain" + meta;
		var mimeRecord = MimeType.parse(meta);
		var contentType = mimeRecord != null ? mimeRecord.serialize() : "text/plain;charset=US-ASCII";

		var bytes = percentDecode(encoded);
		if (isBase64) {
			var decoded = BodyCodec.decodeForgivingBase64(bytes);
			if (decoded == null) throw FetchError.typeError("Invalid base64 in data URL");
			bytes = decoded;
		}

		if (request.integrity != "" && !verifyIntegrity(request.integrity, bytes))
			throw FetchError.typeError("Subresource Integrity check failed");

		var headers = new Headers();
		headers.appendUnchecked("content-type", contentType);
		headers.guard = Immutable;
		var resBody:Null<Bytes> = request.method == "HEAD" ? null : bytes;
		return Response.make("basic", full, false, 200, "OK", headers, resBody, request.signal);
	}

	static function computeReferer(referrer:String, policy:String, baseParsed:Null<Url>, target:Url):Null<String> {
		if (referrer == "") return null;
		var refUrl:Null<Url> = null;
		if (referrer == "about:client") {
			refUrl = baseParsed;
		} else {
			refUrl = Url.parse(referrer, baseParsed);
		}
		if (refUrl == null) return null;
		if (refUrl.scheme != "http" && refUrl.scheme != "https") return null;

		var effectivePolicy = policy == "" ? "strict-origin-when-cross-origin" : policy;
		var sameOrigin = refUrl.origin() == target.origin();
		var downgrade = refUrl.scheme == "https" && target.scheme == "http";

		var fullUrl = stripUrlForReferer(refUrl, false);
		var originUrl = stripUrlForReferer(refUrl, true);

		return switch effectivePolicy {
			case "no-referrer":
				null;
			case "no-referrer-when-downgrade":
				downgrade ? null : fullUrl;
			case "same-origin":
				sameOrigin ? fullUrl : null;
			case "origin":
				originUrl;
			case "strict-origin":
				downgrade ? null : originUrl;
			case "origin-when-cross-origin":
				sameOrigin ? fullUrl : originUrl;
			case "strict-origin-when-cross-origin":
				sameOrigin ? fullUrl : (downgrade ? null : originUrl);
			case "unsafe-url":
				fullUrl;
			case _:
				null;
		}
	}

	static function stripUrlForReferer(u:Url, originOnly:Bool):String {
		if (originOnly) return u.origin() + "/";
		var copy = u.copy();
		copy.setUsername("");
		copy.setPassword("");
		return copy.href(true);
	}

	static final preflightMethodCache = new Map<String, Float>();
	static final preflightHeaderCache = new Map<String, Float>();

	static function preflightCacheMatch(origin:String, creds:Bool, url:String, method:String, unsafeHeaders:Array<String>):Bool {
		var now = haxe.Timer.stamp();
		var prefix = origin + "\n" + (creds ? "1" : "0") + "\n" + url + "\n";
		var methodOk = unsafeHeaders.length > 0 && isCorsSafelistedMethod(method);
		if (!methodOk) {
			var exp = preflightMethodCache.get(prefix + method);
			if (exp != null && exp > now) {
				methodOk = true;
			} else if (!creds) {
				var starExp = preflightMethodCache.get(prefix + "*");
				if (starExp != null && starExp > now) methodOk = true;
			}
		}
		if (!methodOk) return false;
		for (h in unsafeHeaders) {
			var exp = preflightHeaderCache.get(prefix + h);
			if (exp != null && exp > now) continue;
			if (!creds && h != "authorization") {
				var starExp = preflightHeaderCache.get(prefix + "*");
				if (starExp != null && starExp > now) continue;
			}
			return false;
		}
		return true;
	}

	static function preflightCacheClear(origin:String, creds:Bool, url:String):Void {
		var prefix = origin + "\n" + (creds ? "1" : "0") + "\n" + url + "\n";
		for (k in [for (key in preflightMethodCache.keys()) if (StringTools.startsWith(key, prefix)) key])
			preflightMethodCache.remove(k);
		for (k in [for (key in preflightHeaderCache.keys()) if (StringTools.startsWith(key, prefix)) key])
			preflightHeaderCache.remove(k);
	}

	static function preflightCacheStore(origin:String, creds:Bool, url:String, maxAgeSec:Float, methods:Map<String, Bool>, allowAllMethods:Bool,
			headers:Map<String, Bool>, allowAllHeaders:Bool):Void {
		var prefix = origin + "\n" + (creds ? "1" : "0") + "\n" + url + "\n";
		if (maxAgeSec <= 0) {
			preflightCacheClear(origin, creds, url);
			return;
		}
		var capped = maxAgeSec > 600 ? 600.0 : maxAgeSec;
		var exp = haxe.Timer.stamp() + capped;
		for (m in methods.keys()) preflightMethodCache.set(prefix + m, exp);
		if (allowAllMethods && !creds) preflightMethodCache.set(prefix + "*", exp);
		for (h in headers.keys()) preflightHeaderCache.set(prefix + h, exp);
		if (allowAllHeaders && !creds) preflightHeaderCache.set(prefix + "*", exp);
	}

	// RFC 9112 §6.3: reject conflicting Content-Length values; return parsed integer length if valid.
	static function validateContentLength(pairs:Array<Array<String>>):Null<Int> {
		var first:Null<String> = null;
		var count = 0;
		for (pair in pairs) {
			if (pair.length < 2) continue;
			if (MimeType.asciiLower(pair[0]) != "content-length") continue;
			for (rawPart in pair[1].split(",")) {
				var v = BodyCodec.trimHttpWhitespace(rawPart);
				if (count == 0) {
					first = v;
				} else if (v != first) {
					throw FetchError.typeError('Conflicting Content-Length header values: "$first" vs "$v"');
				}
				count++;
			}
		}
		if (first == null || first.length == 0) return null;
		for (i in 0...first.length) {
			var c = StringTools.fastCodeAt(first, i);
			if (c < '0'.code || c > '9'.code) return null;
		}
		return Std.parseInt(first);
	}

	// WHATWG Fetch §3.3: cross-origin resource policy check.
	static function checkCorp(reply:Reply, base:Url, target:Url):Void {
		var raw:Null<String> = null;
		var count = 0;
		for (pair in reply.headerList) {
			if (pair.length < 2) continue;
			if (MimeType.asciiLower(pair[0]) == "cross-origin-resource-policy") {
				raw = BodyCodec.trimHttpWhitespace(pair[1]);
				count++;
			}
		}
		if (count != 1 || raw == null) return;
		if (raw == "same-origin") {
			if (base.origin() != target.origin())
				throw FetchError.typeError("Blocked by Cross-Origin-Resource-Policy: same-origin");
		} else if (raw == "same-site") {
			if (base.scheme != target.scheme || !isSameSiteHost(base.host, target.host))
				throw FetchError.typeError("Blocked by Cross-Origin-Resource-Policy: same-site");
		}
	}

	static function isSameSiteHost(a:String, b:String):Bool {
		var la = MimeType.asciiLower(a);
		var lb = MimeType.asciiLower(b);
		if (la == lb) return true;
		if (la == "" || lb == "") return false;
		// IP addresses / localhost are never same-site with different hosts.
		if (isIpOrLocalhost(la) || isIpOrLocalhost(lb)) return false;
		var pa = la.split(".");
		var pb = lb.split(".");
		if (pa.length < 2 || pb.length < 2) return false;
		return pa[pa.length - 1] == pb[pb.length - 1] && pa[pa.length - 2] == pb[pb.length - 2];
	}

	static function isIpOrLocalhost(h:String):Bool {
		if (h == "localhost" || StringTools.startsWith(h, "[")) return true;
		var allIp = true;
		for (i in 0...h.length) {
			var c = StringTools.fastCodeAt(h, i);
			if (!((c >= '0'.code && c <= '9'.code) || c == '.'.code)) { allIp = false; break; }
		}
		return allIp;
	}

	@:noCompletion public static function checkCorsResponse(reply:Reply, origin:String, credentials:String):Void {
		var acao = findHeaderValue(reply.headerList, "access-control-allow-origin");
		if (acao == null) throw FetchError.typeError("CORS error: missing Access-Control-Allow-Origin");
		if (credentials == "include") {
			if (acao != origin) throw FetchError.typeError("CORS error: Access-Control-Allow-Origin mismatch with credentials");
			var acac = findHeaderValue(reply.headerList, "access-control-allow-credentials");
			if (acac != "true") throw FetchError.typeError("CORS error: missing Access-Control-Allow-Credentials: true");
		} else {
			if (acao != "*" && acao != origin)
				throw FetchError.typeError("CORS error: Access-Control-Allow-Origin mismatch");
		}
	}

	@:noCompletion public static inline function isCorsSafelistedMethod(method:String):Bool
		return method == "GET" || method == "HEAD" || method == "POST";

	// WHATWG Fetch §2.2.2: CORS-unsafe request-header names (including 1024-byte total safelist value limit).
	@:noCompletion public static function collectCorsUnsafeHeaderNames(headers:Headers):Array<String> {
		var out:Array<String> = [];
		var seen = new Map<String, Bool>();
		var potentiallyUnsafe:Array<String> = [];
		var safelistTotal = 0;
		for (pair in headers.rawPairs()) {
			var lower = MimeType.asciiLower(pair[0]);
			if (Headers.isCorsSafelistedRequestHeader(lower, pair[1])) {
				potentiallyUnsafe.push(lower);
				safelistTotal += pair[1].length;
			} else if (!seen.exists(lower)) {
				seen.set(lower, true);
				out.push(lower);
			}
		}
		if (safelistTotal > 1024) {
			for (h in potentiallyUnsafe) {
				if (!seen.exists(h)) {
					seen.set(h, true);
					out.push(h);
				}
			}
		}
		out.sort(Reflect.compare);
		return out;
	}

	@:noCompletion public static function exceedsCorsSafelistValueLimit(headers:Headers):Bool {
		var total = 0;
		for (pair in headers.rawPairs()) {
			var lower = MimeType.asciiLower(pair[0]);
			if (Headers.isCorsSafelistedRequestHeader(lower, pair[1])) {
				total += pair[1].length;
				if (total > 1024) return true;
			}
		}
		return false;
	}

	@:noCompletion @:coroutine public static function runCorsPreflight(url:String, method:String, unsafeHeaders:Array<String>, origin:String,
			referer:Null<String>, credentials:String, ca:Null<String>, ?userAgent:Null<String>, kind:String = "Fetch"):Void {
		var creds = credentials == "include";
		if (preflightCacheMatch(origin, creds, url, method, unsafeHeaders)) return;

		var preHeaders:Array<Array<String>> = [
			["Accept", "*/*"],
			["Origin", origin],
			["Access-Control-Request-Method", method],
			["User-Agent", userAgent ?? helder.web.UserAgent.text()],
		];
		if (unsafeHeaders.length > 0) {
			preHeaders.push(["Access-Control-Request-Headers", unsafeHeaders.join(",")]);
		}
		if (referer != null) preHeaders.push(["Referer", referer]);

		var pre:Reply;
		try {
			pre = sendHttp(url, {
				method: "OPTIONS",
				headerList: preHeaders,
				body: null,
				followRedirects: false,
				ca: ca,
				kind: kind,
			});
		} catch (e:CancellationException) {
			throw e;
		} catch (e:FetchError) {
			throw e;
		} catch (e:Exception) {
			throw FetchError.typeError('CORS preflight failed: ${e.message}');
		}

		if (pre.status < 200 || pre.status > 299)
			throw FetchError.typeError('CORS preflight failed with status ${pre.status}');
		checkCorsResponse(pre, origin, credentials);

		// Validate Access-Control-Allow-Methods.
		var acamRaw = findHeaderValue(pre.headerList, "access-control-allow-methods");
		var methodsAllowed = new Map<String, Bool>();
		var allowAllMethods = false;
		if (acamRaw != null && acamRaw.length > 0) {
			for (rawTok in acamRaw.split(",")) {
				var tok = BodyCodec.trimHttpWhitespace(rawTok);
				if (tok.length == 0) continue;
				if (!Headers.isValidName(tok))
					throw FetchError.typeError('Invalid Access-Control-Allow-Methods token: $tok');
				if (tok == "*" && !creds) allowAllMethods = true;
				methodsAllowed.set(tok, true);
			}
		}
		if (!allowAllMethods && !methodsAllowed.exists(method) && !isCorsSafelistedMethod(method))
			throw FetchError.typeError('Method $method not allowed by CORS preflight');

		// Validate Access-Control-Allow-Headers.
		var headersAllowed = new Map<String, Bool>();
		var allowAllHeaders = false;
		var acahRaw = findHeaderValue(pre.headerList, "access-control-allow-headers");
		if (acahRaw != null && acahRaw.length > 0) {
			for (rawTok in acahRaw.split(",")) {
				var tok = MimeType.asciiLower(BodyCodec.trimHttpWhitespace(rawTok));
				if (tok.length == 0) continue;
				if (!Headers.isValidName(tok))
					throw FetchError.typeError('Invalid Access-Control-Allow-Headers token: $tok');
				if (tok == "*" && !creds) allowAllHeaders = true;
				headersAllowed.set(tok, true);
			}
		}
		if (unsafeHeaders.length > 0) {
			for (h in unsafeHeaders) {
				if (headersAllowed.exists(h)) continue;
				if (allowAllHeaders && h != "authorization") continue;
				throw FetchError.typeError('Header $h not allowed by CORS preflight');
			}
		}

		// Store in CORS-preflight cache per Access-Control-Max-Age.
		var maxAgeRaw = findHeaderValue(pre.headerList, "access-control-max-age");
		var maxAgeSec = 5.0; // Default cache duration per Fetch §4.9 (5 seconds)
		if (maxAgeRaw != null) {
			var trimmed = BodyCodec.trimHttpWhitespace(maxAgeRaw);
			var allDigits = trimmed.length > 0;
			for (i in 0...trimmed.length) {
				var c = StringTools.fastCodeAt(trimmed, i);
				if (c < '0'.code || c > '9'.code) { allDigits = false; break; }
			}
			if (allDigits) {
				var parsed = Std.parseFloat(trimmed);
				if (!Math.isNaN(parsed)) maxAgeSec = parsed;
			}
		}
		preflightCacheStore(origin, creds, url, maxAgeSec, methodsAllowed, allowAllMethods, headersAllowed, allowAllHeaders);
	}

	static function filterBasicResponseHeaders(pairs:Array<Array<String>>):Headers {
		var filtered:Array<Array<String>> = [];
		for (pair in pairs) {
			if (pair.length < 2) continue;
			var lower = MimeType.asciiLower(pair[0]);
			if (Headers.isForbiddenResponseHeader(lower)) continue;
			filtered.push(pair);
		}
		return Headers.fromPairs(filtered, Immutable);
	}

	@:noCompletion public static function filterCorsResponseHeaders(pairs:Array<Array<String>>, credentials:String):Headers {
		var exposeAll = false;
		var exposed = new Map<String, Bool>();
		for (pair in pairs) {
			if (pair.length < 2) continue;
			if (MimeType.asciiLower(pair[0]) == "access-control-expose-headers") {
				for (item in BodyCodec.splitHeaderValue(pair[1])) {
					var name = MimeType.asciiLower(item);
					if (name == "*" && credentials != "include") exposeAll = true;
					else if (name.length > 0) exposed.set(name, true);
				}
			}
		}
		var filtered:Array<Array<String>> = [];
		for (pair in pairs) {
			if (pair.length < 2) continue;
			var lower = MimeType.asciiLower(pair[0]);
			if (Headers.isForbiddenResponseHeader(lower)) continue;
			if (exposeAll || Headers.isCorsSafelistedResponseHeader(lower) || exposed.exists(lower))
				filtered.push(pair);
		}
		return Headers.fromPairs(filtered, Immutable);
	}

	static function findHeaderValue(pairs:Array<Array<String>>, lowerName:String):Null<String> {
		var first:Null<String> = null;
		var buf:Null<StringBuf> = null;
		for (pair in pairs) {
			if (pair.length < 2) continue;
			if (MimeType.asciiLower(pair[0]) != lowerName) continue;
			var v = BodyCodec.trimHttpWhitespace(pair[1]);
			if (first == null) {
				first = v;
			} else {
				if (buf == null) {
					buf = new StringBuf();
					buf.add(first);
				}
				buf.add(", ");
				buf.add(v);
			}
		}
		return buf != null ? buf.toString() : first;
	}

	// W3C Subresource Integrity §3.3 metadata matching.
	static function verifyIntegrity(metadata:String, body:Bytes):Bool {
		var tokens:Array<{alg:String, strength:Int, digest:String}> = [];
		var pos = 0;
		var len = metadata.length;
		while (pos < len) {
			while (pos < len && isAsciiWhitespace(StringTools.fastCodeAt(metadata, pos)))
				pos++;
			if (pos >= len) break;
			var start = pos;
			while (pos < len && !isAsciiWhitespace(StringTools.fastCodeAt(metadata, pos)))
				pos++;
			var tok = metadata.substr(start, pos - start);
			var dash = tok.indexOf("-");
			if (dash <= 0) continue;
			var alg = MimeType.asciiLower(tok.substr(0, dash));
			var rest = tok.substr(dash + 1);
			var q = rest.indexOf("?");
			if (q >= 0) rest = rest.substr(0, q);
			var strength = switch alg {
				case "sha256": 1;
				case "sha384": 2;
				case "sha512": 3;
				case _: 0;
			};
			if (strength > 0 && rest.length > 0) {
				tokens.push({alg: alg, strength: strength, digest: rest});
			}
		}
		if (tokens.length == 0) return true;

		var maxStrength = 0;
		for (t in tokens)
			if (t.strength > maxStrength) maxStrength = t.strength;

		var cache = new Map<String, Null<String>>();
		for (t in tokens) {
			if (t.strength != maxStrength) continue;
			var actual:Null<String>;
			if (cache.exists(t.alg)) {
				actual = cache.get(t.alg);
			} else {
				actual = computeSriDigest(t.alg, body);
				cache.set(t.alg, actual);
			}
			if (actual == null) continue;
			if (stripBase64Padding(actual) == stripBase64Padding(normalizeBase64(t.digest))) return true;
		}
		return false;
	}

	static function parseReferrerPolicyHeader(pairs:Array<Array<String>>):Null<String> {
		var result:Null<String> = null;
		for (pair in pairs) {
			if (pair.length < 2) continue;
			if (MimeType.asciiLower(pair[0]) != "referrer-policy") continue;
			for (rawTok in pair[1].split(",")) {
				var tok = MimeType.asciiLower(BodyCodec.trimHttpWhitespace(rawTok));
				switch tok {
					case "no-referrer" | "no-referrer-when-downgrade" | "same-origin" | "origin" | "strict-origin" | "origin-when-cross-origin" |
						"strict-origin-when-cross-origin" | "unsafe-url":
						result = tok;
					case _:
				}
			}
		}
		return result;
	}

	static function hasNulByte(s:String):Bool {
		for (i in 0...s.length) {
			if (StringTools.fastCodeAt(s, i) == 0) return true;
		}
		return false;
	}

	static function computeSriDigest(alg:String, body:Bytes):Null<String> {
		var hashName = switch alg {
			case "sha256": "SHA-256";
			case "sha384": "SHA-384";
			case "sha512": "SHA-512";
			case _: return null;
		};
		var backend = CryptoBackends.current();
		if (backend.available()) {
			try {
				return Base64.encode(backend.digest(hashName, body));
			} catch (_:Dynamic) {}
		}
		if (alg == "sha256") return Base64.encode(Sha256.make(body));
		return null;
	}

	static function normalizeBase64(s:String):String {
		var buf = new StringBuf();
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == '-'.code) buf.addChar('+'.code);
			else if (c == '_'.code) buf.addChar('/'.code);
			else buf.addChar(c);
		}
		return buf.toString();
	}

	static function stripBase64Padding(s:String):String {
		var end = s.length;
		while (end > 0 && StringTools.fastCodeAt(s, end - 1) == '='.code)
			end--;
		return end == s.length ? s : s.substr(0, end);
	}

	static inline function isAsciiWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20;

	static function percentDecode(s:String):Bytes {
		var raw = Bytes.ofString(s);
		var out = new BytesBuffer();
		var i = 0;
		while (i < raw.length) {
			var b = raw.get(i);
			if (b == '%'.code && i + 2 < raw.length) {
				var hi = hexVal(raw.get(i + 1));
				var lo = hexVal(raw.get(i + 2));
				if (hi >= 0 && lo >= 0) {
					out.addByte((hi << 4) | lo);
					i += 3;
					continue;
				}
			}
			out.addByte(b);
			i++;
		}
		return out.getBytes();
	}

	static inline function hexVal(c:Int):Int {
		if (c >= '0'.code && c <= '9'.code) return c - '0'.code;
		if (c >= 'A'.code && c <= 'F'.code) return c - 'A'.code + 10;
		if (c >= 'a'.code && c <= 'f'.code) return c - 'a'.code + 10;
		return -1;
	}
}
