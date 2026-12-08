package helder.platform.windows;

import helder.core.async.Async;
import helder.core.async.Lock;
import helder.core.async.Loop;
import helder.web.async.http.WebSocket;
import helder.web.async.http.Client;
#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
import haxe.Exception;
import haxe.io.Bytes;
import helder.core.async.*;
import helder.web.async.http.Client.Reply;
import helder.web.async.http.Client.RequestOptions;
import helder.web.async.http.Client.StreamReply;
import hxmc.unsafe.*;
import helder.core.async.Errors;

// Client.request on Windows: WinHTTP (the system's TLS, Schannel, its
// certificate store and proxies, HTTP/2), asynchronous: its callbacks come on
// the system's threads, without the GC, and only note each step's end (an
// event, a number, an error) in a context of malloc'ed memory; the
// coroutine here polls it on the loop's turns (held: at most every 10 ms on
// Windows) and takes the next step: send, receive the response, its status
// and headers, then the body as it comes.
@:hxmc.unsafe(gc)
class Http {
	static var session = Ptr.nil();

	// (the context: the last step's end, its number, its error, handle-closing flag, wake fd)
	static inline var EVENT = 0;
	static inline var INFO = 4;
	static inline var ERROR = 8;
	static inline var CLOSING = 12;
	static inline var WAKE = 16;
	static inline var SIZE = 24;
	static inline var READ_BUF_SIZE = 65536;

	// (WINHTTP_CALLBACK_STATUS_*)
	static inline var CLOSED = 0x00000800;
	static inline var SENT = 0x00400000;
	static inline var HEADERS = 0x00020000;
	static inline var DATA = 0x00040000;
	static inline var READ = 0x00080000;
	static inline var FAILED = 0x00200000;

	@:coroutine public static function request(url:String, options:Null<RequestOptions>):Reply {
		var chunks = new haxe.io.BytesBuffer();
		var r = stream(url, options, null, b -> chunks.add(b));
		return new Reply(r.status, r.headers, chunks.getBytes(), r.statusText, r.headerList, r.url, r.redirected);
	}

	@:coroutine public static function stream(url:String, options:Null<RequestOptions>,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		// (a connection the server closed as it was used again: asked for anew, as browsers do, where asking twice does
		// nothing and nothing came)
		var method = options?.method ?? "GET", left = method == "GET" || method == "HEAD" ? 2 : 0, begun = false;
		var host = Client.Url.parse(url).host;
		enter(host);
		while (true) {
			try {
				var r = once(url, options, (status, headers, list, at) -> {
					begun = true;
					if (onHead != null) onHead(status, headers, list, at);
				}, onChunk);
				leave(host);
				return r;
			} catch (e:Exception) {
				if (e is haxe.exceptions.CancellationException || begun || left-- == 0 || e.message.indexOf("(12030)") < 0) {
					leave(host);
					throw Errors.kept(e);
				}
			}
			try Async.delay(left == 1 ? 0.05 : 0.25) catch (e:Exception) {
				leave(host);
				throw Errors.kept(e);
			}
		}
	}

	// (a host's requests at once: a server's refusal of an HTTP/2 stream past its limit, WinHTTP reports as a connection
	// lost; the rest wait their turn)
	static inline var AT_ONCE = 32;
	static final hosts = new Map<String, {running:Int, waiting:Array<haxe.coro.IContinuation<Any>>}>();

	@:coroutine static function enter(host:String) {
		var h = hosts.get(host);
		if (h == null) hosts.set(host, h = {running: 0, waiting: []});
		if (h.running < AT_ONCE) {
			h.running++;
			return;
		}
		// (its place the one that left's)
		Async.suspendCancellable(cont -> {
			h.waiting.push(cont);
			return _ -> if (!h.waiting.remove(cont)) leave(host);
		});
	}

	static function leave(host:String) {
		var h = hosts.get(host);
		if (h == null) return;
		if (h.waiting.length > 0) Async.resumeLater(h.waiting.shift(), null, null) else if (--h.running == 0) hosts.remove(host);
	}

	@:coroutine static function once(url:String, options:Null<RequestOptions>,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		var u = Client.Url.parse(url);
		var method = options?.method ?? "GET";
		var follow = options?.followRedirects != false;
		var conn = Arena.scopedValue(a -> WinHttpApi.WinHttpConnect(open(url), a.wstring(u.host), u.port, 0));
		if (conn.isNull()) throw new Exception('$url: WinHTTP did not connect (${Win32.GetLastError()})');
		// (WINHTTP_FLAG_SECURE)
		var req = Arena.scopedValue(a -> WinHttpApi.WinHttpOpenRequest(conn, a.wstring(method), a.wstring(u.path), Ptr.nil(), Ptr.nil(), Ptr.nil(), u.secure ? 0x00800000 : 0));
		if (req.isNull()) {
			var err = Win32.GetLastError();
			WinHttpApi.WinHttpCloseHandle(conn);
			throw new Exception('$url: WinHTTP did not open the request ($err)');
		}
		var ctx = LibC.malloc(SIZE);
		LibC.memset(ctx, 0, SIZE);
		Mem.setI32(ctx, WAKE, Loop.current().wakeFd());
		// (include CLOSED so ctx/buffers are only freed once WinHTTP finishes all callbacks)
		WinHttpApi.WinHttpSetStatusCallback(req, Callback.addr(callback), SENT | HEADERS | DATA | READ | FAILED | CLOSED, 0);
		if (!follow) {
			// (WINHTTP_OPTION_DISABLE_FEATURE = 63, WINHTTP_DISABLE_REDIRECTS = 2)
			var opt = LibC.malloc(4);
			Mem.setI32(opt, 0, 2);
			WinHttpApi.WinHttpSetOption(req, 63, opt, 4);
			LibC.free(opt);
		}
		var headers = new StringBuf();
		var hasContentType = false;
		if (options?.headerList != null) {
			for (pair in options.headerList) {
				if (pair[0].toLowerCase() == "content-type") hasContentType = true;
				headers.add('${pair[0]}: ${pair[1]}\r\n');
			}
		} else {
			var given = options?.headers ?? new Map();
			for (k => v in given) {
				if (k.toLowerCase() == "content-type") hasContentType = true;
				headers.add('$k: $v\r\n');
			}
		}
		if (options?.contentType != null && !hasContentType) headers.add('content-type: ${options.contentType}\r\n');
		var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : Bytes.alloc(0));
		// (the body WinHTTP's until the request ends: malloc'ed)
		var data = body.length > 0 ? LibC.malloc(body.length) : Ptr.nil();
		if (body.length > 0) LibC.memcpy(data, BytesPtr.of(body, 0, body.length), body.length);
		var readBuf = Ptr.nil();
		var asyncStarted = false;
		var status = 0, statusText = "", map = new Map<String, String>(), list:Array<Array<String>> = [], finalUrl = url;
		inline function close() {
			var rb = readBuf;
			readBuf = Ptr.nil();
			if (!asyncStarted) {
				WinHttpApi.WinHttpSetStatusCallback(req, Ptr.nil(), 0, 0);
				WinHttpApi.WinHttpCloseHandle(req);
				WinHttpApi.WinHttpCloseHandle(conn);
				if (!rb.isNull()) LibC.free(rb);
				if (!data.isNull()) LibC.free(data);
				LibC.free(ctx);
			} else {
				WinHttpApi.WinHttpCloseHandle(req);
				WinHttpApi.WinHttpCloseHandle(conn);
				if (Atomic.load32(ctx.add(CLOSING)) != 0) {
					if (!rb.isNull()) LibC.free(rb);
					if (!data.isNull()) LibC.free(data);
					LibC.free(ctx);
				} else {
					var loop = Loop.current();
					loop.hold();
					loop.check(() -> {
						if (Atomic.load32(ctx.add(CLOSING)) == 0) return false;
						if (!rb.isNull()) LibC.free(rb);
						if (!data.isNull()) LibC.free(data);
						LibC.free(ctx);
						loop.release();
						return true;
					});
				}
			}
		}
		try {
			var h = headers.toString();
			var sent = Arena.scopedValue(a -> WinHttpApi.WinHttpSendRequest(req, h == "" ? Ptr.nil() : a.wstring(h), -1, data, body.length, body.length, ctx));
			if (!sent) throw new Exception('$url: WinHTTP did not send (${Win32.GetLastError()})');
			asyncStarted = true;
			await(ctx, SENT, url);
			if (!WinHttpApi.WinHttpReceiveResponse(req, Ptr.nil())) throw new Exception('$url: WinHTTP did not receive (${Win32.GetLastError()})');
			await(ctx, HEADERS, url);
			status = statusOf(req);
			var parsed = headersOf(req);
			statusText = parsed.statusText;
			map = parsed.map;
			list = parsed.list;
			if (follow) finalUrl = urlOf(req, url);
			if (onHead != null) onHead(status, map, list, finalUrl);
			var readBufCap = 0, lgN = 0, lgB = 0, lgT = haxe.Timer.stamp();
			while (true) {
				if (!WinHttpApi.WinHttpQueryDataAvailable(req, Ptr.nil())) throw new Exception('$url: WinHTTP did not read (${Win32.GetLastError()})');
				await(ctx, DATA, url);
				var n = Mem.getI32(ctx, INFO);
				if (n <= 0) break;
				if (n > readBufCap) {
					if (!readBuf.isNull()) LibC.free(readBuf);
					readBufCap = n < READ_BUF_SIZE ? READ_BUF_SIZE : n;
					readBuf = LibC.malloc(readBufCap);
				}
				if (!WinHttpApi.WinHttpReadData(req, readBuf, n, Ptr.nil())) throw new Exception('$url: WinHTTP did not read (${Win32.GetLastError()})');
				await(ctx, READ, url);
				var got = Mem.getI32(ctx, INFO);
				if (got <= 0) break;
				var b = Bytes.alloc(got);
				BytesPtr.copyIn(b, 0, readBuf, got);
				if (onChunk != null) onChunk(b);
				lgN++;
				lgB += got;
				if (lgN % 20 == 0) sys.io.File.saveContent("bin/http.log", lgN + " chunks " + lgB + " bytes " + Math.round((haxe.Timer.stamp() - lgT) * 1000) + " ms");
			}
		} catch (e:Exception) {
			close();
			throw Errors.kept(e);
		}
		close();
		var hash = url.indexOf("#");
		var baseUrl = hash < 0 ? url : url.substr(0, hash);
		var redirected = follow && finalUrl != "" && finalUrl != baseUrl;
		return {
			status: status,
			statusText: statusText,
			headers: map,
			headerList: list,
			url: finalUrl,
			redirected: redirected,
			decoded: false
		};
	}

	static function open(url:String):Ptr {
		if (!session.isNull()) return session;
		// (WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, Windows 8.1; else the default's; WINHTTP_FLAG_ASYNC)
		session = Arena.scopedValue(a -> WinHttpApi.WinHttpOpen(a.wstring("helder"), 4, Ptr.nil(), Ptr.nil(), 0x10000000));
		if (session.isNull()) session = Arena.scopedValue(a -> WinHttpApi.WinHttpOpen(a.wstring("helder"), 0, Ptr.nil(), Ptr.nil(), 0x10000000));
		if (session.isNull()) throw new Exception('$url: WinHTTP did not open');
		// (WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL = 133, WINHTTP_PROTOCOL_FLAG_HTTP2 = 1; ignored on older Windows)
		var h2 = LibC.malloc(4);
		Mem.setI32(h2, 0, 1);
		WinHttpApi.WinHttpSetOption(session, 133, h2, 4);
		// (WINHTTP_OPTION_MAX_CONNS_PER_SERVER = 73, and HTTP/1.0's 74: six, as browsers; without a limit a page's first
		// hundred requests to a host are a hundred connections, which servers reset: ERROR_WINHTTP_CONNECTION_ERROR)
		Mem.setI32(h2, 0, 6);
		WinHttpApi.WinHttpSetOption(session, 73, h2, 4);
		WinHttpApi.WinHttpSetOption(session, 74, h2, 4);
		LibC.free(h2);
		return session;
	}

	// (WINHTTP_OPTION_URL = 34: final URL after redirects)
	static function urlOf(req:Ptr, fallback:String):String {
		var len = LibC.malloc(4);
		Mem.setI32(len, 0, 0);
		WinHttpApi.WinHttpQueryOption(req, 34, Ptr.nil(), len);
		var n = Mem.getI32(len, 0);
		var out = fallback;
		if (n > 0) {
			var buf:Ptr<UInt16> = LibC.malloc(n + 2);
			if (WinHttpApi.WinHttpQueryOption(req, 34, buf, len)) {
				var chars = Std.int(Mem.getI32(len, 0) / 2);
				while (chars > 0 && buf[chars - 1] == 0) chars--;
				if (chars > 0) {
					var sb = new StringBuf();
					for (i in 0...chars) sb.addChar(buf[i]);
					out = sb.toString();
				}
			}
			LibC.free(buf);
		}
		LibC.free(len);
		return out;
	}

	static var straight = 0;

	// (the step's end, polled on the loop's turns: its event taken; a failure thrown)
	@:coroutine static function await(ctx:Ptr, event:Int, url:String) {
		// (ended already, what WinHTTP has at hand: no turn waited for, but for one in 64)
		var at = Atomic.load32(ctx.add(EVENT));
		if (at == event && ++straight & 63 != 0) {
			Atomic.store32(ctx.add(EVENT), 0);
			return;
		}
		var loop = Loop.current();
		loop.hold();
		loop.submitted = haxe.Timer.stamp();
		var e = try Async.suspendCancellable(cont -> {
			var done = false;
			loop.check(() -> {
				if (done) return true;
				var got = Atomic.load32(ctx.add(EVENT));
				if (got == 0) return false;
				Atomic.store32(ctx.add(EVENT), 0);
				done = true;
				cont.resume(got, null);
				return true;
			});
			return _ -> done = true;
		}) catch (err:Exception) {
			loop.release();
			throw Errors.kept(err);
		}
		loop.release();
		if (e == FAILED) throw new Exception('$url: WinHTTP failed (${Mem.getI32(ctx, ERROR)})');
		if (e != event) throw new Exception('$url: WinHTTP said $e, not $event');
	}

	// (WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER)
	static function statusOf(req:Ptr):Int {
		var v = LibC.malloc(8);
		Mem.setI32(v, 0, 0);
		Mem.setI32(v, 4, 4);
		WinHttpApi.WinHttpQueryHeaders(req, 19 | 0x20000000, Ptr.nil(), v, v.add(4), Ptr.nil());
		var s = Mem.getI32(v, 0);
		LibC.free(v);
		return s;
	}

	// (WINHTTP_QUERY_RAW_HEADERS_CRLF: its length asked first; line 0 is the status line)
	static function headersOf(req:Ptr):{statusText:String, map:Map<String, String>, list:Array<Array<String>>} {
		var map = new Map<String, String>(), list:Array<Array<String>> = [], statusText = "", len = LibC.malloc(4);
		Mem.setI32(len, 0, 0);
		WinHttpApi.WinHttpQueryHeaders(req, 22, Ptr.nil(), Ptr.nil(), len, Ptr.nil());
		var n = Mem.getI32(len, 0);
		if (n > 0) {
			var buf:Ptr<UInt16> = LibC.malloc(n + 2);
			if (WinHttpApi.WinHttpQueryHeaders(req, 22, Ptr.nil(), buf, len, Ptr.nil())) {
				var text = new StringBuf(), chars = Std.int(Mem.getI32(len, 0) / 2);
				for (i in 0...chars)
					text.addChar(buf[i]);
				var lines = text.toString().split("\r\n");
				if (lines.length > 0) {
					var sp1 = lines[0].indexOf(" ");
					if (sp1 >= 0) {
						var after = lines[0].substr(sp1 + 1);
						var sp2 = after.indexOf(" ");
						if (sp2 >= 0) statusText = StringTools.trim(after.substr(sp2 + 1));
					}
				}
				for (i in 1...lines.length) {
					var colon = lines[i].indexOf(":");
					if (colon > 0) {
						var k = StringTools.trim(lines[i].substr(0, colon)).toLowerCase();
						var v = StringTools.trim(lines[i].substr(colon + 1));
						list.push([k, v]);
						map.set(k, map.exists(k) ? map.get(k) + ", " + v : v);
					}
				}
			}
			LibC.free(buf);
		}
		LibC.free(len);
		return {statusText: statusText, map: map, list: list};
	}

	// (the system's threads, no GC: the step's end noted, the event last)
	@:hxmc.callback @:hxmc.noGc static function callback(handle:Ptr, ctx:Ptr, status:Int, info:Ptr, infoLength:Int):Void {
		if (ctx.isNull()) return;
		var wakeFd = Mem.getI32(ctx, WAKE);
		if (status == CLOSED) {
			Atomic.store32(ctx.add(CLOSING), 1);
			if (wakeFd >= 0) Loop.signalWakeFd(wakeFd);
			return;
		}
		if (status == DATA) Mem.setI32(ctx, INFO, Mem.getI32(info, 0));
		else if (status == READ) Mem.setI32(ctx, INFO, infoLength);
		// (WINHTTP_ASYNC_RESULT: its dwError after the DWORD_PTR)
		else if (status == FAILED) Mem.setI32(ctx, ERROR, Mem.getI32(info, 8));
		Atomic.store32(ctx.add(EVENT), status);
		if (wakeFd >= 0) Loop.signalWakeFd(wakeFd);
	}
}

// WebSocket.open on Windows: WinHTTP's (the upgrade a request with
// WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, then its WebSocket calls: framing,
// pings and the close handshake are its own). Completions are noted as the
// request's are, in a slot of the context each for receive, send and
// shutdown, so a send runs while a receive waits; the context and the
// receive buffer, which WinHTTP may still write, are freed once the
// handle's closing has come.
@:hxmc.unsafe(gc)
@:access(helder.platform.windows.Http)
class WinWebSocket {
	// (the context: the upgrade request's steps (24 bytes), then a slot for each operation)
	static inline var RECEIVE = 24;
	static inline var SEND = 40;
	static inline var SHUTDOWN = 56;
	static inline var CLOSING = 72;
	static inline var SIZE = 88;
	// (within a slot, beside Http's EVENT, INFO and ERROR)
	static inline var TYPE = 12;
	static inline var BUFFER = 65536;

	// (WINHTTP_CALLBACK_STATUS_*)
	static inline var READ = 0x00080000;
	static inline var WRITE = 0x00100000;
	static inline var FAILED = 0x00200000;
	static inline var DOWN = 0x04000000;
	static inline var CLOSED = 0x00000800;

	public var closed(default, null) = false;
	final conn:Ptr;
	final ws:Ptr;
	final ctx:Ptr;
	final buf:Ptr;
	// (the last send's bytes, WinHTTP's until it completes)
	var sent = Ptr.nil();
	var reading = false;
	var freed = false;
	final lock = new Lock();

	function new(conn, ws, ctx) {
		this.conn = conn;
		this.ws = ws;
		this.ctx = ctx;
		buf = LibC.malloc(BUFFER);
	}

	@:coroutine public static function open(url:String):WinWebSocket {
		var u = Client.Url.parse(url);
		var conn = Arena.scopedValue(a -> WinHttpApi.WinHttpConnect(Http.open(url), a.wstring(u.host), u.port, 0));
		if (conn.isNull()) throw new Exception('$url: WinHTTP did not connect');
		var req = Arena.scopedValue(a -> WinHttpApi.WinHttpOpenRequest(conn, a.wstring("GET"), a.wstring(u.path), Ptr.nil(), Ptr.nil(), Ptr.nil(), u.secure ? 0x00800000 : 0));
		if (req.isNull()) {
			WinHttpApi.WinHttpCloseHandle(conn);
			throw new Exception('$url: WinHTTP did not open the request');
		}
		var ctx = LibC.malloc(SIZE);
		LibC.memset(ctx, 0, SIZE);
		Mem.setI32(ctx, Http.WAKE, Loop.current().wakeFd());
		WinHttpApi.WinHttpSetStatusCallback(req, Callback.addr(Http.callback), Http.SENT | Http.HEADERS | FAILED, 0);
		var ws = Ptr.nil();
		try {
			if (!WinHttpApi.WinHttpSetOption(req, 114, Ptr.nil(), 0)) throw new Exception('$url: WinHTTP has no WebSockets (${Win32.GetLastError()})');
			if (!WinHttpApi.WinHttpSendRequest(req, Ptr.nil(), 0, Ptr.nil(), 0, 0, ctx)) throw new Exception('$url: WinHTTP did not send (${Win32.GetLastError()})');
			Http.await(ctx, Http.SENT, url);
			if (!WinHttpApi.WinHttpReceiveResponse(req, Ptr.nil())) throw new Exception('$url: WinHTTP did not receive (${Win32.GetLastError()})');
			Http.await(ctx, Http.HEADERS, url);
			var status = Http.statusOf(req);
			if (status != 101) throw new Exception('WebSocket to $url: $status');
			ws = WinHttpApi.WinHttpWebSocketCompleteUpgrade(req, ctx);
			if (ws.isNull()) throw new Exception('$url: WinHTTP did not upgrade (${Win32.GetLastError()})');
		} catch (e:Exception) {
			WinHttpApi.WinHttpSetStatusCallback(req, Ptr.nil(), 0, 0);
			WinHttpApi.WinHttpCloseHandle(req);
			WinHttpApi.WinHttpCloseHandle(conn);
			LibC.free(ctx);
			throw Errors.kept(e);
		}
		WinHttpApi.WinHttpSetStatusCallback(req, Ptr.nil(), 0, 0);
		WinHttpApi.WinHttpCloseHandle(req);
		WinHttpApi.WinHttpSetStatusCallback(ws, Callback.addr(callback), READ | WRITE | FAILED | DOWN | CLOSED, 0);
		return new WinWebSocket(conn, ws, ctx);
	}

	// the next message; null once closed
	@:coroutine public function receive():Null<String> {
		var parts:Null<haxe.io.BytesBuffer> = null;
		while (!closed) {
			// (a receive left waiting by a cancel is still WinHTTP's: its end taken here)
			if (!reading) {
				if (WinHttpApi.WinHttpWebSocketReceive(ws, buf, BUFFER, Ptr.nil(), Ptr.nil()) != 0) break;
				reading = true;
			}
			var e = wait(RECEIVE);
			reading = false;
			if (closed || e != READ) break;
			// (WINHTTP_WEB_SOCKET_BUFFER_TYPE: 4 a close; 0, 2 a message's end, 1, 3 a fragment)
			var type = Mem.getI32(ctx, RECEIVE + TYPE);
			if (type == 4) break;
			var n = Mem.getI32(ctx, RECEIVE + Http.INFO), b = Bytes.alloc(n);
			if (n > 0) BytesPtr.copyIn(b, 0, buf, n);
			if ((type == 0 || type == 2) && parts == null) return b.toString();
			parts ??= new haxe.io.BytesBuffer();
			parts.add(b);
			if (type == 0 || type == 2) return parts.getBytes().toString();
		}
		close();
		return null;
	}

	@:coroutine public function send(text:String):Void {
		lock.acquire();
		try {
			if (closed) throw new Exception("WebSocket closed");
			var b = Bytes.ofString(text);
			if (!sent.isNull()) LibC.free(sent);
			sent = LibC.malloc(b.length + 1);
			if (b.length > 0) LibC.memcpy(sent, BytesPtr.of(b, 0, b.length), b.length);
			// (WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE)
			var r = WinHttpApi.WinHttpWebSocketSend(ws, 2, sent, b.length);
			if (r != 0) throw new Exception('WebSocket: WinHTTP did not send ($r)');
			var e = wait(SEND);
			if (closed) throw new Exception("WebSocket closed");
			if (e != WRITE) throw new Exception('WebSocket: WinHTTP failed (${Mem.getI32(ctx, SEND + Http.ERROR)})');
		} catch (e:Exception) {
			lock.release();
			throw Errors.kept(e);
		}
		lock.release();
	}

	// a close sent, the handle closed (the other side's answer not waited for)
	@:coroutine public function close(code = 1000):Void {
		if (closed) return;
		closed = true;
		// (ERROR_IO_PENDING: the close frame's sending completes later)
		var r = WinHttpApi.WinHttpWebSocketShutdown(ws, code, Ptr.nil(), 0);
		// (a cancel here still closes the handle)
		if (r == 0 || r == 997) try wait(SHUTDOWN) catch (_:Exception) {}
		WinHttpApi.WinHttpCloseHandle(ws);
		WinHttpApi.WinHttpCloseHandle(conn);
		var loop = Loop.current(), sent = sent;
		loop.hold();
		loop.check(() -> {
			if (Atomic.load32(ctx.add(CLOSING)) == 0) return false;
			freed = true;
			LibC.free(buf);
			if (!sent.isNull()) LibC.free(sent);
			LibC.free(ctx);
			loop.release();
			return true;
		});
	}

	// (an operation's end in its slot, as Http.await's; 0 once the context is
	// freed: a wait from before the close, checked before the free, after it ends)
	@:coroutine function wait(at:Int):Int {
		var loop = Loop.current();
		loop.hold();
		var e = try Async.suspendCancellable(cont -> {
			var done = false;
			loop.check(() -> {
				if (done) return true;
				var got = freed ? 0 : Atomic.load32(ctx.add(at));
				if (got == 0 && !freed) return false;
				if (got != 0) Atomic.store32(ctx.add(at), 0);
				done = true;
				cont.resume(got, null);
				return true;
			});
			return _ -> done = true;
		}) catch (err:Exception) {
			loop.release();
			throw Errors.kept(err);
		}
		loop.release();
		return e;
	}

	// (the system's threads, no GC: a slot by the operation; WINHTTP_WEB_SOCKET_STATUS's
	// count and type, or WINHTTP_WEB_SOCKET_ASYNC_RESULT's error and operation)
	@:hxmc.callback @:hxmc.noGc static function callback(handle:Ptr, ctx:Ptr, status:Int, info:Ptr, infoLength:Int):Void {
		if (ctx.isNull()) return;
		var at = 0;
		if (status == READ) at = RECEIVE;
		else if (status == WRITE) at = SEND;
		else if (status == DOWN) at = SHUTDOWN;
		else if (status == CLOSED) at = CLOSING;
		else if (status == FAILED) {
			var op = Mem.getI32(info, 16);
			at = op == 0 ? SEND : op == 1 ? RECEIVE : SHUTDOWN;
			Mem.setI32(ctx, at + Http.ERROR, Mem.getI32(info, 8));
		} else return;
		if (status == READ || status == WRITE) {
			Mem.setI32(ctx, at + Http.INFO, Mem.getI32(info, 0));
			Mem.setI32(ctx, at + TYPE, Mem.getI32(info, 4));
		}
		Atomic.store32(ctx.add(at), status);
		var wakeFd = Mem.getI32(ctx, Http.WAKE);
		if (wakeFd >= 0) Loop.signalWakeFd(wakeFd);
	}
}

@:hxmc.c @:hxmc.lib("winhttp") private extern class WinHttpApi {
	static function WinHttpOpen(agent:Ptr, access:Int, proxy:Ptr, bypass:Ptr, flags:Int):Ptr;
	static function WinHttpConnect(session:Ptr, host:Ptr, port:Int, reserved:Int):Ptr;
	static function WinHttpOpenRequest(conn:Ptr, verb:Ptr, path:Ptr, version:Ptr, referrer:Ptr, accept:Ptr, flags:Int):Ptr;
	static function WinHttpSetStatusCallback(h:Ptr, cb:Ptr, flags:Int, reserved:Int64):Ptr;
	static function WinHttpSendRequest(req:Ptr, headers:Ptr, headersLength:Int, optional:Ptr, optionalLength:Int, total:Int, ctx:Ptr):Bool;
	static function WinHttpReceiveResponse(req:Ptr, reserved:Ptr):Bool;
	static function WinHttpQueryHeaders(req:Ptr, info:Int, name:Ptr, buf:Ptr, len:Ptr, index:Ptr):Bool;
	static function WinHttpQueryDataAvailable(req:Ptr, n:Ptr):Bool;
	static function WinHttpReadData(req:Ptr, buf:Ptr, n:Int, read:Ptr):Bool;
	static function WinHttpCloseHandle(h:Ptr):Bool;
	static function WinHttpSetOption(h:Ptr, option:Int, buf:Ptr, len:Int):Bool;
	static function WinHttpQueryOption(h:Ptr, option:Int, buf:Ptr, len:Ptr):Bool;
	static function WinHttpWebSocketCompleteUpgrade(req:Ptr, ctx:Ptr):Ptr;
	static function WinHttpWebSocketSend(ws:Ptr, type:Int, buf:Ptr, len:Int):Int;
	static function WinHttpWebSocketReceive(ws:Ptr, buf:Ptr, len:Int, read:Ptr, type:Ptr):Int;
	static function WinHttpWebSocketShutdown(ws:Ptr, status:Int, reason:Ptr, len:Int):Int;
}
#end
