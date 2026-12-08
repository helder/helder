package helder.web.net;

import haxe.Exception;
import haxe.crypto.Base64;
import haxe.crypto.Sha1;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Errors;
import helder.core.async.Lock;
import helder.core.url.Url;
import helder.web.crypto.Entropy;
import helder.web.encoding.TextDecoder;

typedef WebSocketOptions = {
	?protocols:Array<String>,
	?origin:String,
	// the roots trusted instead of the system's (PEM)
	?ca:String
}

enum WebSocketMessage {
	Text(text:String);
	Binary(data:Bytes);
}

// (what broke the protocol, and the code the server is told)
private class Failure extends Exception {
	public final code:Int;

	public function new(code:Int, message:String) {
		super(message);
		this.code = code;
	}
}

// RFC 6455's client, as a page's WebSocket needs it: the handshake checked,
// subprotocols, text and binary apart, the server's close code and reason.
// One task receives (and closes the connection when that ends or is
// cancelled), another may send.
class WebSocketClient {
	static inline var GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
	// (a longer message fails the connection: its length is the server's word)
	static inline var LIMIT = 128 * 1024 * 1024;

	static inline var CONTINUATION = 0;
	static inline var TEXT = 1;
	static inline var BINARY = 2;
	static inline var CLOSE = 8;
	static inline var PING = 9;
	static inline var PONG = 10;

	// the subprotocol the server chose
	public final protocol:String;
	// the server's close, once receive gave null (1005: it gave no code)
	public var code(default, null) = 1005;
	public var reason(default, null) = "";

	final connection:Null<Connection>;
	final lock = new Lock();
	final decoder = new TextDecoder("utf-8", {fatal: true, ignoreBOM: true});
	var closing = false;

	function new(connection:Null<Connection>, protocol:String) {
		this.connection = connection;
		this.protocol = protocol;
	}

	@:coroutine public static function open(url:Url, ?options:WebSocketOptions):WebSocketClient {
		var host = NetHost.NetHosts.current;
		if (host != null) return host.socket(url, options).await();
		var protocols = options?.protocols ?? [];
		var key = Base64.encode(Entropy.bytes(16));
		var headers = [
			["Connection", "Upgrade"],
			["Upgrade", "websocket"],
			["Sec-WebSocket-Version", "13"],
			["Sec-WebSocket-Key", key]
		];
		if (options?.origin != null) headers.push(["Origin", options.origin]);
		if (protocols.length > 0) headers.push(["Sec-WebSocket-Protocol", protocols.join(", ")]);
		var c = Connection.open(url, options?.ca);
		try {
			c.get(url, headers);
			var head = c.head();
			// (not in the return: hxmc's coroutines lose an error thrown there)
			var protocol = check(head.status, head.headers, key, protocols);
			return new WebSocketClient(c, protocol);
		} catch (e:Exception) {
			c.close();
			throw Errors.kept(e);
		}
	}

	// (RFC 6455 4.1: the server's answer, its subprotocol)
	static function check(status:Int, headers:Map<String, String>, key:String, protocols:Array<String>):String {
		function has(name:String, token:String):Bool
			return [for (t in (headers.get(name) ?? "").split(",")) StringTools.trim(t).toLowerCase()].contains(token);
		if (status != 101) throw new Exception('unexpected response code: $status');
		if (!has("upgrade", "websocket") || !has("connection", "upgrade")) throw new Exception("not upgraded");
		if (headers.get("sec-websocket-accept") != accept(key)) throw new Exception("wrong Sec-WebSocket-Accept");
		if ((headers.get("sec-websocket-extensions") ?? "") != "") throw new Exception("an extension not asked for");
		var protocol = headers.get("sec-websocket-protocol");
		if (protocol != null && !protocols.contains(protocol)) throw new Exception("a subprotocol not asked for");
		return protocol ?? "";
	}

	static function accept(key:String):String
		return Base64.encode(Sha1.make(Bytes.ofString(key + GUID)));

	// the next message, pings answered; null once the server closed. An error:
	// the connection failed
	@:coroutine public function receive():Null<WebSocketMessage> {
		try {
			var m = message();
			if (m == null) connection.close();
			return m;
		} catch (e:Failure) {
			try close(e.code) catch (_:Exception) {}
			connection.close();
			throw Errors.kept(e);
		} catch (e:Exception) {
			connection.close();
			throw Errors.kept(e);
		}
	}

	@:coroutine function message():Null<WebSocketMessage> {
		var kind = CONTINUATION, parts = new BytesBuffer();
		while (true) {
			var head = connection.reader.readBytes(2), b0 = head.get(0), b1 = head.get(1);
			var fin = b0 & 0x80 != 0, op = b0 & 15;
			if (b0 & 0x70 != 0) throw new Failure(1002, "a reserved bit set");
			if (b1 & 0x80 != 0) throw new Failure(1002, "a masked frame");
			var n = length(b1);
			if (op >= CLOSE) {
				if (!fin || n > 125) throw new Failure(1002, "a bad control frame");
				var data = connection.reader.readBytes(n);
				switch op {
					case CLOSE:
						closed(data);
						return null;
					case PING: if (!closing) frame(PONG, data);
					case PONG:
					case _: throw new Failure(1002, "an unknown opcode");
				}
				continue;
			}
			if (op > BINARY) throw new Failure(1002, "an unknown opcode");
			if ((op == CONTINUATION) != (kind != CONTINUATION)) throw new Failure(1002, "a frame out of order");
			if (op != CONTINUATION) kind = op;
			if (n > LIMIT - parts.length) throw new Failure(1009, "a message too long");
			parts.add(connection.reader.readBytes(n));
			if (!fin) continue;
			var data = parts.getBytes();
			return kind == TEXT ? Text(text(data)) : Binary(data);
		}
	}

	@:coroutine function length(b1:Int):Int {
		var n = b1 & 127;
		if (n < 126) return n;
		var b = connection.reader.readBytes(n == 126 ? 2 : 8);
		if (n == 126) return b.get(0) << 8 | b.get(1);
		for (i in 0...4) if (b.get(i) != 0) throw new Failure(1009, "a message too long");
		if (b.get(4) >= 0x80) throw new Failure(1009, "a message too long");
		return b.get(4) << 24 | b.get(5) << 16 | b.get(6) << 8 | b.get(7);
	}

	function text(b:Bytes):String
		return try decoder.decode(b) catch (_:Dynamic) throw new Failure(1007, "text that is not UTF-8");

	@:coroutine function closed(data:Bytes):Void {
		if (data.length == 1) throw new Failure(1002, "a bad close frame");
		if (data.length > 1) {
			var given = data.get(0) << 8 | data.get(1);
			var known = given >= 1000 && given <= 1014 && given != 1004 && given != 1005 && given != 1006;
			if (!known && (given < 3000 || given > 4999)) throw new Failure(1002, "a bad close code");
			reason = text(data.sub(2, data.length - 2));
			code = given;
		}
		// (the server's close answered: it may be gone already)
		if (!closing) try close(code == 1005 ? null : code) catch (_:Exception) {}
	}

	@:coroutine public function send(m:WebSocketMessage):Void
		switch m {
			case Text(s): frame(TEXT, Bytes.ofString(s));
			case Binary(b): frame(BINARY, b);
		}

	// a close sent: receive gives null once the server answered it
	@:coroutine public function close(?code:Int, reason = ""):Void {
		if (closing) return;
		closing = true;
		var text = Bytes.ofString(reason), b = Bytes.alloc(code == null ? 0 : 2 + text.length);
		if (code != null) {
			b.set(0, code >> 8);
			b.set(1, code & 255);
			b.blit(2, text, 0, text.length);
		}
		frame(CLOSE, b);
	}

	@:coroutine function frame(op:Int, data:Bytes):Void {
		var n = data.length, ext = n < 126 ? 0 : n < 65536 ? 2 : 8, at = 6 + ext;
		var b = Bytes.alloc(at + n), mask = Entropy.bytes(4);
		b.set(0, 0x80 | op);
		b.set(1, 0x80 | (ext == 0 ? n : ext == 2 ? 126 : 127));
		for (i in 0...(ext < 4 ? ext : 4)) b.set(1 + ext - i, n >>> 8 * i);
		b.blit(at - 4, mask, 0, 4);
		for (i in 0...n) b.set(at + i, data.get(i) ^ mask.get(i & 3));
		lock.acquire();
		try connection.write(b) catch (e:Exception) {
			lock.release();
			throw Errors.kept(e);
		}
		lock.release();
	}
}
