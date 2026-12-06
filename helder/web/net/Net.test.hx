package helder.web.net;

import haxe.io.Bytes;
import helder.core.async.*;
import helder.core.url.Url;
import helder.tools.test.Test;
import helder.web.async.http.WebSocket as ServerSocket;
import helder.web.net.EventParser.ServerEvent;

private function parse(chunks:Array<Bytes>):{events:Array<String>, retry:Int, lastId:String} {
	var events = [], retry = -1;
	var p = new EventParser("0", e -> events.push('${e.type}[${e.data}]${e.id}'), ms -> retry = ms);
	for (c in chunks) p.push(c);
	return {events: events, retry: retry, lastId: p.lastId};
}

#if (hxmc.target != "wasm32-wasi")
// a server that upgrades one connection, then sends frames as given
@:coroutine private function raw(server:Server, frames:Array<Array<Int>>):Void {
	var s = server.accept();
	ServerSocket.accept(s, s, () -> s.close());
	for (f in frames) {
		var b = Bytes.alloc(f.length);
		for (i => v in f) b.set(i, v);
		s.write(b, 0, b.length);
	}
	new Reader(s).readAll();
	s.close();
}

@:coroutine private function received(c:WebSocketClient):String {
	var out = [];
	try {
		var m;
		while ((m = c.receive()) != null) out.push(switch m {
			case Text(s): 'text $s';
			case Binary(b): 'binary ${b.toHex()}';
		});
		out.push('closed ${c.code} ${c.reason}');
	} catch (e:haxe.Exception) out.push('failed ${e.message}');
	return out.join("|");
}
#end

function tests() {
	describe("EventParser", () -> {
		test("fields, comments, joined data, ids and retry", () -> {
			var r = parse([Bytes.ofString("\u{FEFF}: hi\nevent: add\ndata: a\ndata:  b\nid: 7\nretry: 250\n\ndata\n\nid: 8\n\ndata:x\nid\n\nretry: 1s\ndata: cut")]);
			equals(r.events.join(";"), "add[a\n b]7;message[]7;message[x]");
			equals(r.retry, 250);
			equals(r.lastId, "");
		});
		test("any line break, cut anywhere", () -> {
			var all = Bytes.ofString("data: é\r\ndata: 2\r\rdata: 3\n\r\nid: 1\r\n\r\n");
			var whole = parse([all]).events.join(";");
			equals(whole, "message[é\n2]0;message[3]0");
			for (i in 0...all.length + 1) equals(parse([all.sub(0, i), all.sub(i, all.length - i)]).events.join(";"), whole);
			equals(parse([for (i in 0...all.length) all.sub(i, 1)]).events.join(";"), whole);
		});
	});

	#if (hxmc.target != "wasm32-wasi")
	describe("WebSocketClient", () -> {
		test("text, fragments around a ping, binary, the close's code and reason", async(() -> {
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				task.async(_ -> raw(server, [
					[0x81, 2, 0x68, 0x69], [0x01, 1, 0x61], [0x89, 1, 0x70], [0x80, 1, 0x62], [0x82, 2, 0, 255], [0x88, 4, 0x0F, 0xA0, 0x6F, 0x6B]
				]));
				var r = received(WebSocketClient.open(Url.parse('ws://127.0.0.1:${server.port}/')));
				server.close();
				r;
			});
			equals(got, "text hi|text ab|binary 00ff|closed 4000 ok");
		})).timeout(5);

		test("what breaks the protocol fails the connection", async(() -> {
			var cases = [
				{frame: [0xC1, 0], error: "a reserved bit set"},
				{frame: [0x81, 0x80, 0, 0, 0, 0], error: "a masked frame"},
				{frame: [0x80, 0], error: "a frame out of order"},
				{frame: [0x83, 0], error: "an unknown opcode"},
				{frame: [0x09, 0], error: "a bad control frame"},
				{frame: [0x81, 1, 0xFF], error: "text that is not UTF-8"},
				{frame: [0x88, 2, 3, 0xED], error: "a bad close code"},
				{frame: [0x82, 127, 0, 0, 0, 1, 0, 0, 0, 0], error: "a message too long"}
			];
			for (c in cases) {
				var got = Async.scope(task -> {
					var server = Server.listen("127.0.0.1", 0);
					task.async(_ -> raw(server, [c.frame]));
					var r = received(WebSocketClient.open(Url.parse('ws://127.0.0.1:${server.port}/')));
					server.close();
					r;
				});
				equals(got, 'failed ${c.error}');
			}
		})).timeout(10);

		test("a wrong accept refused", async(() -> {
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				task.async(_ -> {
					var s = server.accept();
					var r = new Reader(s);
					var line;
					while ((line = r.readLine()) != null && line != "") {}
					s.writeString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: no\r\n\r\n");
					r.readAll();
					s.close();
				});
				var r = try {
					WebSocketClient.open(Url.parse('ws://127.0.0.1:${server.port}/'));
					"opened";
				} catch (e:haxe.Exception) e.message;
				server.close();
				r;
			});
			equals(got, "wrong Sec-WebSocket-Accept");
		})).timeout(5);

		test("wss, every length of frame both ways", async(() -> {
			var root = "tests/async/tls", pem = sys.io.File.getContent('$root/cert.pem');
			var cert = sys.ssl.Certificate.loadFile('$root/cert.pem'), key = sys.ssl.Key.loadFile('$root/key.pem');
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				task.async(_ -> {
					var t = TlsSocket.server(server.accept(), cert, key);
					var ws = ServerSocket.accept(t, t, () -> t.abort());
					var m;
					while ((m = ws.receive()) != null) ws.send(m);
				});
				var c = WebSocketClient.open(Url.parse('wss://localhost:${server.port}/'), {ca: pem});
				var same = [];
				for (n in [0, 125, 126, 65535, 65536, 300000]) {
					var text = StringTools.rpad("", "x", n);
					c.send(Text(text));
					same.push(c.receive().equals(Text(text)));
				}
				c.close(1000, "bye");
				var end = c.receive();
				server.close();
				same.join(",") + (end == null) + c.code;
			});
			equals(got, "true,true,true,true,true,truetrue1000");
		})).timeout(20);
	});
	#end
}
