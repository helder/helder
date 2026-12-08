package helder.web.async.http;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.*;
import helder.tools.test.Test;

#if (hxmc.target != "wasm32-wasi")
@:coroutine private function writeChunk(s:helder.core.async.Stream.Sink, data:String):Void {
	var b = Bytes.ofString(data);
	var head = Bytes.ofString('${StringTools.hex(b.length)}\r\n');
	s.write(head, 0, head.length);
	s.write(b, 0, b.length);
	var tail = Bytes.ofString("\r\n");
	s.write(tail, 0, tail.length);
}

@:coroutine private function readRequest(r:Reader):{method:String, path:String, headers:Map<String, String>, body:Bytes} {
	var reqLine = r.readLine();
	var parts = reqLine != null ? reqLine.split(" ") : ["GET", "/"];
	var method = parts.length > 0 ? parts[0] : "GET";
	var path = parts.length > 1 ? parts[1] : "/";
	var headers = new Map<String, String>();
	var line;
	while ((line = r.readLine()) != null && line != "") {
		var i = line.indexOf(":");
		if (i > 0) headers.set(StringTools.trim(line.substr(0, i)).toLowerCase(), StringTools.trim(line.substr(i + 1)));
	}
	var cl = headers.get("content-length");
	var body = cl != null ? r.readBytes(Std.parseInt(cl) ?? 0) : Bytes.alloc(0);
	return {method: method, path: path, headers: headers, body: body};
}
#end

function tests() {
	#if (hxmc.target != "wasm32-wasi")
	describe("Client.stream", () -> {
		test("chunked transfer encoding delivers chunk 1 before delayed chunk 2", async(() -> {
			var chunk2Sent = false;
			var chunk1BeforeChunk2 = false;
			var headCalls = 0;
			var headStatus = 0;
			var headHeader = "";
			var received:Array<String> = [];

			var reply = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				task.async(_ -> {
					var s = server.accept();
					try {
						readRequest(new Reader(s));
						s.writeString("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nX-Stream: yes\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
						writeChunk(s, "first-part|");
						Async.delay(0.15);
						chunk2Sent = true;
						writeChunk(s, "second-part");
						s.writeString("0\r\n\r\n");
					} catch (_:Dynamic) {}
					try s.close() catch (_:Dynamic) {}
				});

				var r = Client.stream('$origin/chunked', {followRedirects: false}, (st, headers, _, _) -> {
					headCalls++;
					headStatus = st;
					headHeader = headers.get("x-stream") ?? "";
				}, chunk -> {
					var s = chunk.toString();
					if (s.indexOf("first-part") >= 0 && !chunk2Sent) chunk1BeforeChunk2 = true;
					received.push(s);
				});
				server.close();
				r;
			});

			equals(headCalls, 1);
			equals(headStatus, 200);
			equals(headHeader, "yes");
			equals(reply.status, 200);
			equals(chunk1BeforeChunk2, true);
			equals(received.join(""), "first-part|second-part");
		})).timeout(10);

		test("Content-Length streams incrementally with headers and POST body", async(() -> {
			var echoedBody = "";
			var echoedCustom = "";
			var headStatus = 0;
			var cookies:Array<String> = [];
			var out = new BytesBuffer();

			var reply = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				task.async(_ -> {
					var s = server.accept();
					try {
						var req = readRequest(new Reader(s));
						echoedBody = req.body.toString();
						echoedCustom = req.headers.get("x-test") ?? "";
						var part1 = "hello-";
						var part2 = "streaming-world";
						var total = part1.length + part2.length;
						s.writeString('HTTP/1.1 201 Created\r\nContent-Length: $total\r\nSet-Cookie: a=1; Path=/\r\nSet-Cookie: b=2; Path=/\r\nConnection: close\r\n\r\n');
						s.writeString(part1);
						Async.delay(0.05);
						s.writeString(part2);
					} catch (_:Dynamic) {}
					try s.close() catch (_:Dynamic) {}
				});

				var r = Client.stream('$origin/post', {
					method: "POST",
					text: "ping-payload",
					contentType: "text/plain",
					headers: ["X-Test" => "abc123"],
					followRedirects: false
				}, (st, _, list, _) -> {
					headStatus = st;
					for (pair in list) if (pair[0] == "set-cookie") cookies.push(pair[1]);
				}, chunk -> out.add(chunk));
				server.close();
				r;
			});

			equals(headStatus, 201);
			equals(reply.status, 201);
			equals(echoedBody, "ping-payload");
			equals(echoedCustom, "abc123");
			equals(cookies.length, 2);
			equals(out.getBytes().toString(), "hello-streaming-world");
		})).timeout(10);

		test("redirects respect followRedirects false and true", async(() -> {
			var result = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				var serving = true;
				var seenPaths:Array<String> = [];
				var acceptTask = task.async(_ -> {
					while (serving) {
						var s = try server.accept() catch (_:Dynamic) break;
						task.async(_ -> {
							try {
								var req = readRequest(new Reader(s));
								seenPaths.push(req.path);
								if (req.path == "/go") {
									s.writeString("HTTP/1.1 302 Found\r\nLocation: /dest\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
								} else if (req.path == "/dest") {
									s.writeString("HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\narrived");
								}
							} catch (_:Dynamic) {}
							try s.close() catch (_:Dynamic) {}
						});
					}
				});

				var noFollowLoc = "";
				var r1 = Client.stream('$origin/go', {followRedirects: false}, (_, h, _, _) -> noFollowLoc = h.get("location") ?? "", _ -> {});

				var followedBody = new BytesBuffer();
				var followedUrl = "";
				var r2 = Client.stream('$origin/go', {followRedirects: true}, (_, _, _, u) -> followedUrl = u, c -> followedBody.add(c));

				serving = false;
				server.close();
				try acceptTask.cancel() catch (_:Dynamic) {}
				{
					s1: r1.status,
					loc1: noFollowLoc,
					redir1: r1.redirected,
					s2: r2.status,
					url2: followedUrl,
					redir2: r2.redirected,
					body2: followedBody.getBytes().toString(),
					seen: seenPaths.join(",")
				};
			});

			equals(result.s1, 302);
			equals(result.loc1, "/dest");
			equals(result.redir1, false);
			equals(result.seen, "/go,/go,/dest");
			equals(result.s2, 200);
			equals(StringTools.endsWith(result.url2, "/dest"), true);
			equals(result.redir2, true);
			equals(result.body2, "arrived");
		})).timeout(10);

		test("cancellation mid-stream stops cleanly and leaves session usable", async(() -> {
			var result = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				var serving = true;
				var acceptTask = task.async(_ -> {
					while (serving) {
						var s = try server.accept() catch (_:Dynamic) break;
						task.async(_ -> {
							try {
								var req = readRequest(new Reader(s));
								if (req.path == "/slow") {
									s.writeString("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
									writeChunk(s, "start");
									var waited = 0;
									while (serving && waited < 50) {
										Async.delay(0.02);
										waited++;
									}
									if (serving) {
										writeChunk(s, "never");
										s.writeString("0\r\n\r\n");
									}
								} else if (req.path == "/after") {
									s.writeString("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
								}
							} catch (_:Dynamic) {}
							try s.close() catch (_:Dynamic) {}
						});
					}
				});

				var gotStart = false;
				var streamTask = task.async(_ -> {
					Client.stream('$origin/slow', {followRedirects: false}, null, c -> {
						if (c.toString().indexOf("start") >= 0) gotStart = true;
					});
				});
				var t0 = haxe.Timer.stamp();
				while (!gotStart && haxe.Timer.stamp() - t0 < 2.0) Async.delay(0.01);
				streamTask.cancel();
				var cancelled = try {
					streamTask.await();
					false;
				} catch (_:haxe.exceptions.CancellationException) true;

				var afterBuf = new BytesBuffer();
				var afterReply = Client.stream('$origin/after', {followRedirects: false}, null, c -> afterBuf.add(c));

				serving = false;
				server.close();
				try acceptTask.cancel() catch (_:Dynamic) {}
				{gotStart: gotStart, cancelled: cancelled, status: afterReply.status, body: afterBuf.getBytes().toString()};
			});

			equals(result.gotStart, true);
			equals(result.cancelled, true);
			equals(result.status, 200);
			equals(result.body, "ok");
		})).timeout(10);

		test("pure-Haxe TLS fallback streams chunked response with custom CA", async(() -> {
			var root = "tests/async/tls", pem = sys.io.File.getContent('$root/cert.pem');
			var cert = sys.ssl.Certificate.loadFile('$root/cert.pem'), key = sys.ssl.Key.loadFile('$root/key.pem');
			var chunk2Sent = false;
			var chunk1BeforeChunk2 = false;
			var out = new BytesBuffer();

			var reply = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				task.async(_ -> {
					var t = TlsSocket.server(server.accept(), cert, key);
					try {
						readRequest(new Reader(t));
						var head = Bytes.ofString("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
						t.write(head, 0, head.length);
						writeChunk(t, "tls-a|");
						Async.delay(0.1);
						chunk2Sent = true;
						writeChunk(t, "tls-b");
						var end = Bytes.ofString("0\r\n\r\n");
						t.write(end, 0, end.length);
					} catch (_:Dynamic) {}
					try t.close() catch (_:Dynamic) {}
				});

				var r = Client.stream('https://localhost:${server.port}/tls', {ca: pem}, null, c -> {
					if (c.toString().indexOf("tls-a") >= 0 && !chunk2Sent) chunk1BeforeChunk2 = true;
					out.add(c);
				});
				server.close();
				r;
			});

			equals(reply.status, 200);
			equals(reply.decoded, false);
			equals(chunk1BeforeChunk2, true);
			equals(out.getBytes().toString(), "tls-a|tls-b");
		})).timeout(15);
	});
	#end
}
