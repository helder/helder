package helder.js.dom;

#if (hxmc.target != "wasm32-wasi")
import helder.core.async.*;
import helder.js.Builtins;
import helder.js.Groups;
import helder.js.Interop;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;
import helder.web.async.http.Http;
import helder.web.async.http.WebSocket as ServerSocket;

private function boot(origin:String) {
	Seed.libInit();
	Groups.installEvery();
	Interop.hostLoop();
	Eval.install();
	Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument());
	Dom.document.url = origin + "/";
}

// a script's log, once it says it is done
@:coroutine private function log(script:String):String {
	Eval.run("var done = false, log = []; " + script);
	while (!Seed.truth(Eval.run("done"))) Async.delay(0.005);
	return Eval.run("log.join('|')");
}

// a connection for each reply, their paths and Last-Event-IDs noted
@:coroutine private function streams(server:Server, replies:Array<String>, seen:Array<String>):Void
	for (reply in replies) {
		var s = server.accept();
		var r = new Reader(s), line, id = "-";
		var path = r.readLine().split(" ")[1];
		while ((line = r.readLine()) != null && line != "") if (StringTools.startsWith(line, "Last-Event-ID: ")) id = line.substr(15);
		seen.push(path + " " + id);
		s.writeString(reply);
		s.close();
	}

private inline var STREAM = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n";
#end

function tests() {
	#if (hxmc.target != "wasm32-wasi")
	afterEach(() -> if (Dom.document != null) Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument()));

	describe("WebSocket", () -> {
		test("text and binary echoed, the origin sent, states, a clean close", async(() -> {
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0), base = 'http://127.0.0.1:${server.port}';
				boot(base);
				var serving = task.async(_ -> Http.serve(server, req -> {
					if (!ServerSocket.wants(req)) return Response.text("no", 404);
					var ws = ServerSocket.upgrade(req);
					ws.send("from " + req.header("origin"));
					var m;
					while ((m = ws.receive()) != null) ws.send("echo " + m);
					null;
				}));
				var out = log("
					var ws = new WebSocket('/ws');
					log.push(ws.url === location.href.replace('http', 'ws') + 'ws', ws.readyState, ws.binaryType, ws instanceof EventTarget);
					try { ws.send('x') } catch (e) { log.push(e.name) }
					ws.onopen = e => {
						log.push('open' + ws.readyState + ws.protocol + ws.extensions);
						ws.send('é');
						ws.send(new Uint8Array([65, 66, 67]).subarray(1));
						ws.send(new Blob(['blob']));
						ws.send(new Uint8Array([68]).buffer);
						log.push(ws.bufferedAmount);
					};
					var n = 0;
					ws.addEventListener('message', e => {
						log.push(e.data === 'from ' + location.origin ? 'origin' : e.data);
						if (++n < 5) return;
						log.push(e.origin === location.origin.replace('http', 'ws'), ws.bufferedAmount);
						try { ws.close(1001) } catch (e) { log.push(e.name) }
						try { ws.close(1000, 'x'.repeat(124)) } catch (e) { log.push(e.name) }
						ws.close(3001, 'bye');
						log.push(ws.readyState);
					});
					ws.onerror = () => log.push('error');
					ws.onclose = e => {
						log.push(e instanceof CloseEvent, e.wasClean, e.code, e.reason, ws.readyState);
						var no = new WebSocket(location.href + 'none');
						no.onerror = () => log.push('error' + no.readyState);
						no.onclose = e => { log.push(e.wasClean, e.code); done = true };
						no.close();
						log.push(no.readyState);
					};
				");
				serving.cancel();
				server.close();
				out;
			});
			equals(got,
				"true|0|blob|true|InvalidStateError|open1|9|origin|echo é|echo BC|echo blob|echo D|true|0|InvalidAccessError|SyntaxError|2|true|true|3001|bye|3|2|error3|false|1006");
		})).timeout(10);

		test("binaryType, a server's subprotocol, close and reason", async(() -> {
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				boot('http://127.0.0.1:${server.port}');
				task.async(_ -> {
					var s = server.accept();
					var r = new Reader(s), line, key = "", asked = "";
					while ((line = r.readLine()) != null && line != "") {
						var i = line.indexOf(": ");
						if (line.substr(0, i) == "Sec-WebSocket-Key") key = line.substr(i + 2);
						if (line.substr(0, i) == "Sec-WebSocket-Protocol") asked = line.substr(i + 2);
					}
					var accept = haxe.crypto.Base64.encode(haxe.crypto.Sha1.make(haxe.io.Bytes.ofString(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
					s.writeString('HTTP/1.1 101 OK\r\nUpgrade: WebSocket\r\nConnection: keep-alive, Upgrade\r\nSec-WebSocket-Protocol: ${asked.split(", ")[1]}\r\nSec-WebSocket-Accept: $accept\r\n\r\n');
					var b = haxe.io.Bytes.ofHex("8202010282010788040fa06f6b");
					s.write(b, 0, b.length);
					r.readAll();
					s.close();
				});
				var out = log("
					for (const p of [['a', 'a'], 'a b', '']) try { new WebSocket('/', p) } catch (e) { log.push(e.name) }
					for (const u of ['ftp://x/', '/#f', 'ws://[']) try { new WebSocket(u) } catch (e) { log.push(e.name) }
					var ws = new WebSocket('/', ['one', 'two']);
					ws.binaryType = 'nope';
					ws.onmessage = async e => {
						if (e.data instanceof Blob) {
							ws.binaryType = 'arraybuffer';
							log.push(ws.protocol, 'blob' + e.data.size);
						} else log.push(e.data instanceof ArrayBuffer, new Uint8Array(e.data).join());
					};
					ws.onclose = e => { log.push(e.code, e.reason, e.wasClean); done = true };
				");
				server.close();
				out;
			});
			equals(got, "SyntaxError|SyntaxError|SyntaxError|SyntaxError|SyntaxError|SyntaxError|two|blob2|true|7|4000|ok|true");
		})).timeout(10);

		test("a page left closes its connections", async(() -> {
			var ended = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				boot('http://127.0.0.1:${server.port}');
				var serving = task.async(_ -> {
					var s = server.accept();
					var ws = ServerSocket.accept(s, s, () -> s.close());
					ws.receive() == null;
				});
				log("var ws = new WebSocket('/'); ws.onopen = () => done = true; ws.onclose = () => log.push('closed')");
				Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument());
				var r = serving.await();
				server.close();
				r;
			});
			assert(ended);
			equals(Eval.run("log.length + ',' + ws.readyState"), "0,3");
		})).timeout(5);
	});

	describe("EventSource", () -> {
		test("events, a reconnect with the last id, a refusal", async(() -> {
			var seen = [];
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				boot('http://127.0.0.1:${server.port}');
				task.async(_ -> streams(server, [
					"HTTP/1.1 302 Found\r\nLocation: /moved\r\nContent-Length: 0\r\n\r\n",
					STREAM + "Transfer-Encoding: chunked\r\n\r\n13\r\nretry: 10\nid: 4\ndat\r\n9\r\na: a\ndata\r\n6\r\n: b\n\n:\r\n0\r\n\r\n",
					STREAM + "\r\nevent: add\r\ndata: {}\r\n\r\ndata: lost",
					"HTTP/1.1 204 No Content\r\n\r\n"
				], seen));
				var out = log("
					var es = new EventSource('/events');
					log.push(es.readyState, es.withCredentials, es.url === location.href + 'events', EventSource.CLOSED);
					es.onopen = () => log.push('open' + es.readyState);
					es.onmessage = e => log.push(e.data.replace('\\n', '+'), e.lastEventId, e.origin === location.origin);
					es.addEventListener('add', e => log.push(e.type + e.data + e.lastEventId));
					es.onerror = () => { log.push('error' + es.readyState); if (es.readyState === 2) done = true };
				");
				server.close();
				out;
			});
			equals(got, "0|false|true|2|open1|a+b|4|true|error0|open1|add{}4|error0|error2");
			equals(seen.join(","), "/events -,/moved -,/events 4,/events 4");
		})).timeout(10);

		test("another origin's only where it allows it; close() ends it", async(() -> {
			var got = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				boot("http://page.test");
				var event = "\r\ndata: x\n\n";
				task.async(_ -> streams(server, [
					STREAM + event,
					STREAM + "Access-Control-Allow-Origin: *\r\n" + event,
					STREAM + "Access-Control-Allow-Origin: http://page.test\r\n" + event
				], []));
				var out = log('
					var tries = [{}, {withCredentials: true}, {}];
					function next() {
						if (!tries.length) return done = true;
						var es = new EventSource("http://127.0.0.1:${server.port}/", tries.shift());
						es.onmessage = e => { log.push(e.data); es.close(); log.push(es.readyState); next() };
						es.onerror = () => { log.push("error" + es.readyState); next() };
					}
					next();
				');
				server.close();
				out;
			});
			equals(got, "error2|error2|x|2");
		})).timeout(10);
	});
	#end
}
