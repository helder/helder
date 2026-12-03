package helder.web.fetch;

import haxe.Exception;
import haxe.crypto.Base64;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.web.async.http.Client;
import helder.core.url.Url;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Headers.HeadersGuard;
import helder.web.fetch.Request.RequestInit;

// The Fetch Standard's fetch() algorithm (fetch.spec.whatwg.org, 5.6), routed
// through helder.web.async.http.Client.request (so CDP Network observation and
// every platform HTTP stack / TLS fallback stay in one chokepoint).
@:typescript
class Fetch {
	static inline var MAX_REDIRECTS = 20;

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
		var parsed = Url.parse(req.url);
		if (parsed == null) return Task.rejected(FetchError.typeError('Invalid URL: ${req.url}'));
		if (parsed.scheme == "data") {
			try return Task.resolved(fetchData(parsed)) catch (e:Exception) return Task.rejected(e);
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
		if (parsed.scheme == "data") return fetchData(parsed);
		if (parsed.scheme != "http" && parsed.scheme != "https")
			throw FetchError.typeError('Unsupported URL scheme: ${parsed.scheme}:');

		var method = request.method;
		var headers = request.headers.clone();
		var body:Null<Bytes> = request.hasBody() ? request.consumeBytes() : null;
		var current = parsed;
		var currentUrl = current.href(true);
		var redirected = false;
		var redirectCount = 0;

		while (true) {
			if (request.signal != null && request.signal.aborted)
				throw FetchError.abort(request.signal.reason);

			var reply:Reply;
			try {
				reply = Client.request(currentUrl, {
					method: method,
					headerList: headers.rawPairs(),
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

			if (Response.isRedirectStatus(reply.status)) {
				var location = reply.header("location");
				if (location != null) {
					if (request.redirect == "error")
						throw FetchError.typeError('Redirect not allowed for $currentUrl');
					if (request.redirect == "manual") {
						var resHeaders = Headers.fromPairs(reply.headerList, Immutable);
						var resBody = Response.isNullBodyStatus(reply.status) ? null : reply.body;
						return Response.make("default", currentUrl, redirected, reply.status, reply.statusText, resHeaders, resBody);
					}
					redirectCount++;
					if (redirectCount > MAX_REDIRECTS)
						throw FetchError.typeError('Too many redirects for ${request.url}');
					var next = Url.parse(location, current);
					if (next == null || (next.scheme != "http" && next.scheme != "https"))
						throw FetchError.typeError('Invalid redirect location: $location');
					if (next.origin() != current.origin()) {
						headers.delete("authorization");
						headers.delete("proxy-authorization");
						headers.delete("cookie");
					}
					if (((reply.status == 301 || reply.status == 302) && method == "POST")
						|| (reply.status == 303 && method != "GET" && method != "HEAD")) {
						method = "GET";
						body = null;
						headers.delete("content-encoding");
						headers.delete("content-language");
						headers.delete("content-location");
						headers.delete("content-type");
						headers.delete("content-length");
					}
					current = next;
					currentUrl = current.href(true);
					redirected = true;
					continue;
				}
			}

			var resHeaders = Headers.fromPairs(reply.headerList, Immutable);
			var finalUrl = reply.url != "" ? reply.url : currentUrl;
			var wasRedirected = redirected || reply.redirected;
			var resBody = (method == "HEAD" || Response.isNullBodyStatus(reply.status)) ? null : reply.body;
			return Response.make("basic", finalUrl, wasRedirected, reply.status, reply.statusText, resHeaders, resBody);
		}
	}

	// WHATWG Fetch data: URL processor (fetch.spec.whatwg.org, 6).
	static function fetchData(parsed:Url):Response {
		var full = parsed.href(true);
		var rest = full.substr(5); // strip "data:"
		var comma = rest.indexOf(",");
		if (comma < 0) throw FetchError.typeError('Invalid data URL: $full');
		var meta = rest.substr(0, comma);
		var encoded = rest.substr(comma + 1);

		var isBase64 = false;
		var trimmedMeta = StringTools.rtrim(meta);
		if (trimmedMeta.length >= 7 && trimmedMeta.substr(trimmedMeta.length - 7).toLowerCase() == ";base64") {
			isBase64 = true;
			meta = trimmedMeta.substr(0, trimmedMeta.length - 7);
		}
		meta = StringTools.trim(meta);
		var mime = if (meta == "") "text/plain;charset=US-ASCII" else if (StringTools.startsWith(meta, ";")) "text/plain" + meta else meta;

		var bytes:Bytes;
		if (isBase64) {
			var decodedStr = percentDecode(encoded).toString();
			var cleaned = new StringBuf();
			for (i in 0...decodedStr.length) {
				var c = decodedStr.charCodeAt(i);
				if (c != 0x09 && c != 0x0A && c != 0x0C && c != 0x0D && c != 0x20)
					cleaned.addChar(c);
			}
			var b64 = cleaned.toString();
			var rem = b64.length % 4;
			if (rem == 1) throw FetchError.typeError("Invalid base64 in data URL");
			if (rem == 2) b64 += "==";
			else if (rem == 3) b64 += "=";
			try {
				bytes = Base64.decode(b64);
			} catch (_:Dynamic) {
				throw FetchError.typeError("Invalid base64 in data URL");
			}
		} else {
			bytes = percentDecode(encoded);
		}

		var headers = Headers.fromPairs([["content-type", mime]], Immutable);
		return Response.make("basic", full, false, 200, "OK", headers, bytes);
	}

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
