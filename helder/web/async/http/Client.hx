package helder.web.async.http;

import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.*;
import helder.core.async.Errors;

// An HTTP/1.1 client on helder.core.async's TCP (one connection a request): the
// body read by Content-Length, chunked or until the server closes. No
// redirects, no compression asked for. Where the target has a platform HTTP
// stack, requests go to it (NSURLSession on macOS and iOS, WinHTTP on
// Windows, HttpURLConnection on Android, the page's fetch in the browser);
// elsewhere natively (or when a custom ca is given) this client runs over
// Socket / mbedtls's TlsSocket.
//
//   var res = Client.request("http://127.0.0.1:4983/", {method: "POST", body: '{"type":"init"}',
//     headers: ["content-type" => "application/json"]});
//   trace(res.status, res.text());
@:typescript
class Client {
	// who makes the requests where the program has no connections of its own (as helder.web.net.NetHost)
	@:noCompletion public static var host:Null<(url:String, options:Null<RequestOptions>) -> Task<Reply>> = null;

	@:coroutine public static function request(url:String, ?options:RequestOptions):Reply {
		options = helder.web.UserAgent.named(options);
		// (devtools: each request seen by the Network domain, a failure logged)
		#if (hxmc.dev || helder.devtools)
		return helder.web.devtools.NetworkAgent.observe(url, options);
		#else
		return send(url, options);
		#end
	}

	@:noCompletion @:coroutine public static function send(url:String, ?options:RequestOptions):Reply {
		if (host != null) return host(url, options).await();
		// (the browser: its fetch, for every url: no sockets there)
		#if (hxmc.target == "wasm32-wasi")
		return helder.platform.web.Http.request(url, options);
		#end
		// (Windows: WinHTTP, http and https, the system's proxies and certificates; a ca given: helder's own TLS)
		#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
		if (options?.ca == null) return helder.platform.windows.Http.request(url, options);
		#end
		// (Android: HttpURLConnection, the app's network security config; a ca given: helder's own TLS)
		#if (target.name == "hxmc" && (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64"))
		if (options?.ca == null) return helder.platform.android.Http.request(url, options);
		#end
		// (Linux: libcurl.so.4 when present, HTTP/2 over TLS and system CA/proxies; else helder's own TLS)
		#if (target.name == "hxmc" && (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux")))
		if (options?.ca == null && helder.platform.linux.Http.available()) return helder.platform.linux.Http.request(url, options);
		#end
		// (macOS and iOS: NSURLSession, http and https, the system's TLS, proxies and HTTP/2; a ca given: helder's own TLS)
		#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64" || (!hxmc.target && helder.os == "macos")))
		if (options?.ca == null) return helder.platform.apple.Http.request(url, options);
		#elseif (target.name != "hxmc" || hxmc.target == "wasm32-wasi")
		if (StringTools.startsWith(url, "https://")) throw new Exception('https needs a native target here: $url');
		#end
		var u = Url.parse(url);
		var method = options?.method ?? "GET";
		var all = buildWireRequest(u, method, options);
		var s = Socket.connect(u.host, u.port);
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		// (https: TLS on the connection, mbedtls's)
		var tls:Null<TlsSocket> = null;
		if (u.secure) {
			try {
				tls = TlsSocket.client(s, u.host, options?.ca == null ? null : sys.ssl.Certificate.fromString(options.ca));
			} catch (e:Exception) {
				s.close();
				throw Errors.kept(e);
			}
		}
		var io:helder.core.async.Stream.Source = tls ?? s, out:helder.core.async.Stream.Sink = tls ?? s;
		#else
		var io:helder.core.async.Stream.Source = s, out:helder.core.async.Stream.Sink = s;
		#end
		try {
			out.write(all, 0, all.length);
			var reply = read(new Reader(io), method == "HEAD", url);
			close(s #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi"), tls #end);
			return reply;
		} catch (e:Exception) {
			close(s #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi"), tls #end);
			throw Errors.kept(e);
		}
	}

	// Stream an HTTP(S) response chunk-by-chunk using the platform's native HTTP/2 stack
	// (NSURLSession on Apple, WinHTTP on Windows, libcurl on Linux) when available,
	// falling back to pure-Haxe HTTP/1.1 streaming over Socket/TlsSocket.
	@:coroutine public static function stream(url:String, ?options:RequestOptions,
			?onHead:(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void,
			?onChunk:(chunk:Bytes) -> Void):StreamReply {
		options = helder.web.UserAgent.named(options);
		if (host != null) return emitReply(host(url, options).await(), onHead, onChunk, false);
		#if (hxmc.target == "wasm32-wasi")
		return emitReply(helder.platform.web.Http.request(url, options), onHead, onChunk, true);
		#end
		#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
		if (options?.ca == null) return helder.platform.windows.Http.stream(url, options, onHead, onChunk);
		#end
		#if (target.name == "hxmc" && (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64"))
		if (options?.ca == null) return emitReply(helder.platform.android.Http.request(url, options), onHead, onChunk, false);
		#end
		#if (target.name == "hxmc" && (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux")))
		if (options?.ca == null && helder.platform.linux.Http.available()) return helder.platform.linux.Http.stream(url, options, onHead, onChunk);
		#end
		#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64" || (!hxmc.target && helder.os == "macos")))
		if (options?.ca == null) return helder.platform.apple.Http.stream(url, options, onHead, onChunk);
		#elseif (target.name != "hxmc" || hxmc.target == "wasm32-wasi")
		if (StringTools.startsWith(url, "https://")) throw new Exception('https needs a native target here: $url');
		#end
		var u = Url.parse(url);
		var method = options?.method ?? "GET";
		var all = buildWireRequest(u, method, options);
		var s = Socket.connect(u.host, u.port);
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		var tls:Null<TlsSocket> = null;
		if (u.secure) {
			try {
				tls = TlsSocket.client(s, u.host, options?.ca == null ? null : sys.ssl.Certificate.fromString(options.ca));
			} catch (e:Exception) {
				s.close();
				throw Errors.kept(e);
			}
		}
		var io:helder.core.async.Stream.Source = tls ?? s, out:helder.core.async.Stream.Sink = tls ?? s;
		#else
		var io:helder.core.async.Stream.Source = s, out:helder.core.async.Stream.Sink = s;
		#end
		try {
			out.write(all, 0, all.length);
			var reply = readStream(new Reader(io), method == "HEAD", url, onHead, onChunk);
			close(s #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi"), tls #end);
			return reply;
		} catch (e:Exception) {
			close(s #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi"), tls #end);
			throw Errors.kept(e);
		}
	}

	static function emitReply(r:Reply,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>, decoded:Bool):StreamReply {
		if (onHead != null) onHead(r.status, r.headers, r.headerList, r.url);
		if (onChunk != null && r.body.length > 0) onChunk(r.body);
		return {
			status: r.status,
			statusText: r.statusText,
			headers: r.headers,
			headerList: r.headerList,
			url: r.url,
			redirected: r.redirected,
			decoded: decoded
		};
	}

	static function buildWireRequest(u:Url, method:String, options:Null<RequestOptions>):Bytes {
		var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : Bytes.alloc(0));
		var head = new StringBuf();
		var hostHeader = u.host.indexOf(":") >= 0 ? '[${u.host}]' : u.host;
		head.add('$method ${u.path} HTTP/1.1\r\nhost: $hostHeader${u.port == (u.secure ? 443 : 80) ? "" : ":" + u.port}\r\nconnection: close\r\n');
		var hasContentType = false;
		var hasContentLength = false;
		if (options?.headerList != null) {
			for (pair in options.headerList) {
				var k = pair[0], v = pair[1];
				var kl = k.toLowerCase();
				if (kl == "content-type") hasContentType = true;
				if (kl == "content-length") hasContentLength = true;
				if (kl == "connection" || kl == "host") continue;
				head.add('$k: $v\r\n');
			}
		} else {
			final given = options?.headers ?? new Map();
			for (k => v in given) {
				var kl = k.toLowerCase();
				if (kl == "content-type") hasContentType = true;
				if (kl == "content-length") hasContentLength = true;
				if (kl == "connection" || kl == "host") continue;
				head.add('$k: $v\r\n');
			}
		}
		if (options?.contentType != null && !hasContentType) head.add('content-type: ${options.contentType}\r\n');
		if (!hasContentLength && (body.length > 0 || (method != "GET" && method != "HEAD"))) head.add('content-length: ${body.length}\r\n');
		head.add("\r\n");
		var h = Bytes.ofString(head.toString());
		if (body.length == 0) return h;
		var all = Bytes.alloc(h.length + body.length);
		all.blit(0, h, 0, h.length);
		all.blit(h.length, body, 0, body.length);
		return all;
	}

	@:coroutine static function close(s:Socket #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi"), tls:Null<TlsSocket> #end) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (tls != null) {
			tls.close();
			return;
		}
		#end
		s.close();
	}

	@:coroutine static function readHead(r:Reader):Head {
		var line = r.readLine();
		if (line == null) throw new Exception("no response");
		var sp1 = line.indexOf(" ");
		if (sp1 < 0) throw new Exception("bad status line");
		var after = line.substr(sp1 + 1);
		var sp2 = after.indexOf(" ");
		var status = Std.parseInt(sp2 < 0 ? after : after.substr(0, sp2));
		if (status == null) throw new Exception("bad status line");
		var statusText = sp2 < 0 ? "" : StringTools.trim(after.substr(sp2 + 1));
		var headers = new Map<String, String>();
		var headerList:Array<Array<String>> = [];
		while (true) {
			var h = r.readLine();
			if (h == null) throw new Exception("end of headers missing");
			if (h == "") break;
			var i = h.indexOf(":");
			if (i <= 0) continue;
			var k = h.substr(0, i).toLowerCase(), v = StringTools.trim(h.substr(i + 1));
			headerList.push([k, v]);
			headers.set(k, headers.exists(k) ? headers.get(k) + ", " + v : v);
		}
		return {status: status, statusText: statusText, headers: headers, headerList: headerList};
	}

	@:coroutine static function read(r:Reader, head:Bool, url:String):Reply {
		var h = readHead(r);
		if (head || h.status == 204 || h.status == 205 || h.status == 304) return new Reply(h.status, h.headers, Bytes.alloc(0), h.statusText, h.headerList, url, false);
		var length = h.headers.get("content-length");
		if (length != null) return new Reply(h.status, h.headers, r.readBytes(Std.parseInt(length) ?? 0), h.statusText, h.headerList, url, false);
		if ((h.headers.get("transfer-encoding") ?? "").toLowerCase().indexOf("chunked") >= 0) return new Reply(h.status, h.headers, chunked(r), h.statusText, h.headerList, url, false);
		return new Reply(h.status, h.headers, r.readAll(), h.statusText, h.headerList, url, false);
	}

	@:coroutine static function readStream(r:Reader, head:Bool, url:String,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		var h = readHead(r);
		if (onHead != null) onHead(h.status, h.headers, h.headerList, url);
		if (!head && h.status != 204 && h.status != 205 && h.status != 304) {
			var buf = Bytes.alloc(16384);
			var length = h.headers.get("content-length");
			if (length != null) {
				var left = Std.parseInt(length) ?? 0;
				while (left > 0) {
					var n = r.read(buf, 0, left < buf.length ? left : buf.length);
					if (n == 0) throw new haxe.io.Eof();
					left -= n;
					if (onChunk != null) onChunk(buf.sub(0, n));
				}
			} else if ((h.headers.get("transfer-encoding") ?? "").toLowerCase().indexOf("chunked") >= 0) {
				while (true) {
					var size = r.readLine();
					if (size == null) throw new Exception("chunk missing");
					var semi = size.indexOf(";");
					var left = Std.parseInt("0x" + StringTools.trim(semi < 0 ? size : size.substr(0, semi)));
					if (left == null || left < 0) throw new Exception("bad chunk size");
					if (left == 0) {
						while (true) {
							var t = r.readLine();
							if (t == null || t == "") break;
						}
						break;
					}
					while (left > 0) {
						var n = r.read(buf, 0, left < buf.length ? left : buf.length);
						if (n == 0) throw new haxe.io.Eof();
						left -= n;
						if (onChunk != null) onChunk(buf.sub(0, n));
					}
					r.readLine();
				}
			} else {
				while (true) {
					var n = r.read(buf, 0, buf.length);
					if (n == 0) break;
					if (onChunk != null) onChunk(buf.sub(0, n));
				}
			}
		}
		return {
			status: h.status,
			statusText: h.statusText,
			headers: h.headers,
			headerList: h.headerList,
			url: url,
			redirected: false,
			decoded: false
		};
	}

	@:coroutine static function chunked(r:Reader):Bytes {
		var out = new BytesBuffer();
		while (true) {
			var size = r.readLine();
			if (size == null) throw new Exception("chunk missing");
			var semi = size.indexOf(";");
			var n = Std.parseInt("0x" + StringTools.trim(semi < 0 ? size : size.substr(0, semi)));
			if (n == null) throw new Exception("bad chunk size");
			if (n == 0) {
				// (trailers until the blank line)
				while (true) {
					var t = r.readLine();
					if (t == null || t == "") break;
				}
				return out.getBytes();
			}
			out.add(r.readBytes(n));
			r.readLine();
		}
	}

	// standard HTTP reason phrase when a platform stack does not expose the wire status line
	@:noCompletion public static function reasonPhrase(status:Int):String
		return switch status {
			case 100: "Continue";
			case 101: "Switching Protocols";
			case 200: "OK";
			case 201: "Created";
			case 202: "Accepted";
			case 204: "No Content";
			case 205: "Reset Content";
			case 206: "Partial Content";
			case 301: "Moved Permanently";
			case 302: "Found";
			case 303: "See Other";
			case 304: "Not Modified";
			case 307: "Temporary Redirect";
			case 308: "Permanent Redirect";
			case 400: "Bad Request";
			case 401: "Unauthorized";
			case 403: "Forbidden";
			case 404: "Not Found";
			case 405: "Method Not Allowed";
			case 408: "Request Timeout";
			case 409: "Conflict";
			case 410: "Gone";
			case 413: "Content Too Large";
			case 415: "Unsupported Media Type";
			case 422: "Unprocessable Content";
			case 429: "Too Many Requests";
			case 500: "Internal Server Error";
			case 501: "Not Implemented";
			case 502: "Bad Gateway";
			case 503: "Service Unavailable";
			case 504: "Gateway Timeout";
			case _: "";
		}
}

@:typescript
typedef RequestOptions = {
	?method:String,
	// names as given, sent as they are
	?headers:Map<String, String>,
	// ordered [name, value] header pairs (preserves repeated headers; takes precedence over headers)
	?headerList:Array<Array<String>>,
	?body:Bytes,
	// the body as text (UTF-8), when body is not given
	?text:String,
	// its content-type header ("application/json")
	?contentType:String,
	// whether the platform stack follows redirects automatically (default true; false for Fetch's redirect loop)
	?followRedirects:Bool,
	// https: the roots trusted instead of the system's (PEM): a test's own
	// certificate; helder's own TLS then, also where the system has a stack
	?ca:String,
	// what it is for, as devtools' Network.ResourceType names it (Document,
	// Stylesheet, Script, Image, Font, Fetch...): else guessed from the reply
	?kind:String,
	// with the site's cookies, which a browser keeps (Client.host)
	?credentials:Bool
}

@:typescript
typedef StreamReply = {
	status:Int,
	statusText:String,
	headers:Map<String, String>,
	headerList:Array<Array<String>>,
	url:String,
	redirected:Bool,
	decoded:Bool
}

@:typescript
class Reply {
	public final status:Int;
	public final statusText:String;
	// names in lower case
	public final headers:Map<String, String>;
	// raw [name, value] pairs in order (preserves repeated headers such as set-cookie)
	public final headerList:Array<Array<String>>;
	public final body:Bytes;
	// final URL when known by the platform stack
	public final url:String;
	public final redirected:Bool;

	public function new(status:Int, headers:Map<String, String>, body:Bytes, statusText = "", ?headerList:Array<Array<String>>, url = "", redirected = false) {
		this.status = status;
		this.statusText = statusText;
		this.headers = headers;
		this.headerList = headerList ?? [for (k => v in headers) [k, v]];
		this.body = body;
		this.url = url;
		this.redirected = redirected;
	}

	public inline function header(name:String):Null<String>
		return headers.get(name.toLowerCase());

	public function text():String
		return body.toString();
}

@:typescript
class Url {
	public final host:String;
	public final port:Int;
	public final path:String;
	public final secure:Bool;

	function new(host, port, path, secure) {
		this.host = host;
		this.port = port;
		this.path = path;
		this.secure = secure;
	}

	// an http, https, ws or wss url (ws: http's, wss: https's)
	public static function parse(url:String):Url {
		var hash = url.indexOf("#");
		var clean = hash < 0 ? url : url.substr(0, hash);
		var scheme = clean.indexOf("://");
		var secure = switch scheme < 0 ? "" : clean.substr(0, scheme).toLowerCase() {
			case "http" | "ws": false;
			case "https" | "wss": true;
			case _: throw new Exception('only http, https, ws and wss urls: $url');
		}
		var rest = clean.substr(scheme + 3);
		var slash = rest.indexOf("/");
		var q = rest.indexOf("?");
		var cut = slash < 0 ? q : (q >= 0 && q < slash ? q : slash);
		var authority = cut < 0 ? rest : rest.substr(0, cut);
		var path = cut < 0 ? "/" : (rest.charAt(cut) == "?" ? "/" + rest.substr(cut) : rest.substr(cut));
		if (StringTools.startsWith(authority, "[")) {
			var close = authority.indexOf("]");
			if (close < 0) throw new Exception('bad host: $url');
			var host = authority.substr(1, close - 1);
			var tail = authority.substr(close + 1);
			if (tail == "") return new Url(host, secure ? 443 : 80, path, secure);
			if (!StringTools.startsWith(tail, ":")) throw new Exception('bad port: $url');
			var port = Std.parseInt(tail.substr(1));
			if (port == null) throw new Exception('bad port: $url');
			return new Url(host, port, path, secure);
		}
		var colon = authority.lastIndexOf(":");
		if (colon < 0) return new Url(authority, secure ? 443 : 80, path, secure);
		var port = Std.parseInt(authority.substr(colon + 1));
		if (port == null) throw new Exception('bad port: $url');
		return new Url(authority.substr(0, colon), port, path, secure);
	}
}

@:structInit
private class Head {
	public var status:Int;
	public var statusText:String;
	public var headers:Map<String, String>;
	public var headerList:Array<Array<String>>;
}
