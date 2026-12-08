package helder.web.fetch;

import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Server;
import helder.core.compress.Deflate;
import helder.engine.dom.AbortController;
import helder.tools.test.Test;
import helder.web.async.http.Http as HttpServer;
import helder.web.async.http.Http.Response as ServerResponse;
import helder.web.fetch.Abortable.AbortSource;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Headers.HeadersGuard;

function tests() {
	describe("Headers", () -> {
		test("case-insensitive get/set/has/delete/append", () -> {
			var h = new Headers([["Content-Type", "text/plain"], ["X-Custom", " one "]]);
			equals(h.get("content-type"), "text/plain");
			equals(h.get("X-CUSTOM"), "one");
			assert(h.has("Content-Type"));
			assert(!h.has("x-missing"));
			h.append("x-custom", "two");
			equals(h.get("x-custom"), "one, two");
			h.set("X-Custom", "only");
			equals(h.get("x-custom"), "only");
			h.delete("CONTENT-TYPE");
			assert(!h.has("content-type"));
			equals(h.get("content-type"), null);
		});

		test("getSetCookie and sortedEntries", () -> {
			var h = new Headers();
			h.append("X-B", "b");
			h.append("Set-Cookie", "a=1; Path=/");
			h.append("x-a", "a1");
			h.append("set-cookie", "b=2; HttpOnly");
			h.append("X-A", "a2");
			var cookies = h.getSetCookie();
			equals(cookies.length, 2);
			equals(cookies[0], "a=1; Path=/");
			equals(cookies[1], "b=2; HttpOnly");
			var entries = h.entries();
			equals(entries.length, 4);
			equals(entries[0][0], "set-cookie");
			equals(entries[0][1], "a=1; Path=/");
			equals(entries[1][0], "set-cookie");
			equals(entries[1][1], "b=2; HttpOnly");
			equals(entries[2][0], "x-a");
			equals(entries[2][1], "a1, a2");
			equals(entries[3][0], "x-b");
			equals(entries[3][1], "b");
		});

		test("validates names, values, and immutability", () -> {
			var h = new Headers();
			throws(() -> h.append("", "v"));
			throws(() -> h.append("bad name", "v"));
			throws(() -> h.append("x-ok", "bad\nvalue"));
			throws(() -> h.append("x-ok", "bad\rvalue"));
			var imm = h.clone(Immutable);
			throws(() -> imm.append("x-a", "1"));
			throws(() -> imm.set("x-a", "1"));
			throws(() -> imm.delete("x-a"));
		});
	});

	describe("Request", () -> {
		test("method normalization, URL validation, and body rules", () -> {
			var r = new Request("http://example.com/a#frag", {method: "post", text: "hello"});
			equals(r.url, "http://example.com/a#frag");
			equals(r.method, "POST");
			equals(r.headers.get("content-type"), "text/plain;charset=UTF-8");
			equals(r.redirect, "follow");
			assert(!r.bodyUsed);

			var p = new Request("http://example.com/", {method: "patch"});
			equals(p.method, "patch");

			throws(() -> new Request("not a url"));
			throws(() -> new Request("http://user:pass@example.com/"));
			throws(() -> new Request("http://example.com/", {method: "CONNECT"}));
			throws(() -> new Request("http://example.com/", {method: "TRACE"}));
			throws(() -> new Request("http://example.com/", {method: "GET", text: "nope"}));
			throws(() -> new Request("http://example.com/", {method: "HEAD", body: Bytes.ofString("nope")}));
			throws(() -> new Request("http://example.com/", {redirect: "invalid"}));
		});

		test("clone and body consumption", () -> {
			var res = Async.run(_ -> {
				var r = new Request("http://example.com/data", {method: "POST", text: '{"n":42}'});
				var c = r.clone();
				assert(!r.bodyUsed);
				var txt = r.text().await();
				assert(r.bodyUsed);
				assert(!c.bodyUsed);
				throws(() -> r.clone());
				var secondFailed = false;
				try r.text().await() catch (_:FetchError) secondFailed = true;
				assert(secondFailed);
				var obj:Dynamic = c.json().await();
				assert(c.bodyUsed);
				txt + "|" + obj.n;
			});
			equals(res, '{"n":42}|42');
		});
	});

	describe("Response", () -> {
		test("constructors, status checks, and static helpers", () -> {
			var r = Response.textResponse("hi", {status: 201, statusText: "Created"});
			equals(r.status, 201);
			equals(r.statusText, "Created");
			assert(r.ok);
			equals(r.type, "default");
			equals(r.headers.get("content-type"), "text/plain;charset=UTF-8");

			var err = Response.error();
			equals(err.type, "error");
			equals(err.status, 0);
			assert(!err.ok);
			throws(() -> err.headers.set("x-a", "1"));

			var redir = Response.redirect("https://example.com/next", 301);
			equals(redir.status, 301);
			equals(redir.headers.get("location"), "https://example.com/next");
			throws(() -> Response.redirect("https://example.com/", 200));
			throws(() -> Response.redirect("not a url", 302));

			var j = Response.jsonResponse({ok: true, count: 3});
			equals(j.headers.get("content-type"), "application/json");
			var parsed:Dynamic = Async.run(_ -> j.json().await());
			assert(parsed.ok == true);
			equals(parsed.count, 3);

			throws(() -> new Response(null, {status: 199}));
			throws(() -> new Response(null, {status: 600}));
			throws(() -> new Response(Bytes.ofString("x"), {status: 204}));
		});

		test("clone, bytes, arrayBuffer, BOM stripping, and bad JSON", () -> {
			var out = Async.run(_ -> {
				var bom = Bytes.ofHex("EFBBBF6869");
				var r = new Response(bom);
				var c = r.clone();
				var text = r.text().await();
				var bytes = c.arrayBuffer().await();
				var bad = Response.textResponse("{bad");
				var syntax = false;
				try bad.json().await() catch (e:FetchError) syntax = e.kind == Syntax;
				assert(syntax);
				text + "|" + bytes.length;
			});
			equals(out, "hi|5");
		});
	});

	describe("Fetch", () -> {
		test("data: URLs and error rejections", () -> {
			var out = Async.run(_ -> {
				var a = Fetch.fetch("data:text/plain,hello%20world").await();
				var at = a.text().await();
				var b = Fetch.fetch("data:application/json;base64,eyJrIjoxMjN9").await();
				var bj:Dynamic = b.json().await();
				equals(a.status, 200);
				assert(a.ok);
				equals(a.headers.get("content-type"), "text/plain");
				equals(b.headers.get("content-type"), "application/json");

				var badUrl = false;
				try Fetch.fetch("not a url").await() catch (e:FetchError) badUrl = e.kind == Type;
				assert(badUrl);

				var badScheme = false;
				try Fetch.fetch("ftp://example.com/a").await() catch (e:FetchError) badScheme = e.kind == Type;
				assert(badScheme);

				var src = new AbortSource();
				src.abort("stop-now");
				var aborted = false;
				try Fetch.fetch("data:,ok", {signal: src}).await() catch (e:FetchError) aborted = e.kind == Abort && e.cause == "stop-now";
				assert(aborted);

				at + "|" + bj.k;
			});
			equals(out, "hello world|123");
		});

		test("data: URLs and immediate rejections settle without a blocking loop turn (host and wasm)", () -> {
			var okBody = "";
			var okStatus = 0;
			Fetch.fetch("data:text/plain,wasm-data").onCompletion((res, err) -> {
				assert(err == null);
				if (res != null) {
					okStatus = res.status;
					res.text().onCompletion((t, e2) -> {
						assert(e2 == null);
						if (t != null) okBody = t;
					});
				}
			});
			equals(okStatus, 200);
			equals(okBody, "wasm-data");

			var badErr:Null<haxe.Exception> = null;
			Fetch.fetch("ftp://example.com/nope").onCompletion((_, err) -> badErr = err);
			assert(badErr != null && Std.isOfType(badErr, FetchError));

			var src = new AbortSource();
			src.abort("sync-abort");
			var abortErr:Null<haxe.Exception> = null;
			Fetch.fetch("data:,never", {signal: src}).onCompletion((_, err) -> abortErr = err);
			assert(abortErr != null && Std.isOfType(abortErr, FetchError) && (cast abortErr : FetchError).kind == Abort);
		});

		#if (hxmc.target != "wasm32-wasi")
		test("HTTP GET, POST, custom headers, status codes, multi Set-Cookie, redirects, and AbortSignal", () -> {
			var summary = Async.run(task -> {
				var long = StringTools.lpad("", "helder ", 700);
				var server = Server.listen("127.0.0.1", 0);
				var base = 'http://127.0.0.1:${server.port}';
				var serving = task.async(_ -> HttpServer.serve(server, req -> {
					switch req.path {
						case "/hello":
							var res = ServerResponse.text("world");
							res.headers.set("x-reply", "yes");
							res;
						case "/echo":
							var custom = req.header("x-test") ?? "";
							var bodyText = req.body.toString();
							var payload = haxe.Json.stringify({
								method: req.method,
								query: req.query,
								custom: custom,
								body: bodyText
							});
							var res = new ServerResponse(201, Bytes.ofString(payload));
							res.headers.set("content-type", "application/json");
							res;
						case "/cookies":
							req.socket.writeString("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nSet-Cookie: a=1; Path=/\r\nSet-Cookie: b=2; Expires=Wed, 21 Oct 2015 07:28:00 GMT; HttpOnly\r\nConnection: close\r\n\r\nok");
							req.socket.close();
							null;
						case "/deflate":
							var res = new ServerResponse(200, Deflate.zlib(Bytes.ofString(long)));
							res.headers.set("content-encoding", "deflate");
							res;
						case "/not-found":
							ServerResponse.text("missing", 404);
						case "/redir-302":
							var res = new ServerResponse(302, Bytes.alloc(0));
							res.headers.set("location", "/echo?from=302");
							res;
						case "/redir-307":
							var res = new ServerResponse(307, Bytes.alloc(0));
							res.headers.set("location", "/echo?from=307");
							res;
						case "/slow":
							Async.delay(2.0);
							ServerResponse.text("too late");
						case _:
							ServerResponse.text("default");
					}
				}));

				// GET
				var r1 = Fetch.fetch('$base/hello').await();
				equals(r1.status, 200);
				assert(r1.ok);
				assert(!r1.redirected);
				equals(r1.headers.get("x-reply"), "yes");
				equals(r1.text().await(), "world");

				// POST + JSON + custom headers
				var r2 = Fetch.fetch('$base/echo?a=1', {
					method: "POST",
					text: "payload",
					headerMap: ["X-Test" => "abc"]
				}).await();
				equals(r2.status, 201);
				assert(r2.ok);
				var j2:Dynamic = r2.json().await();
				equals(j2.method, "POST");
				equals(j2.query, "a=1");
				equals(j2.custom, "abc");
				equals(j2.body, "payload");

				// Multi Set-Cookie (including comma inside Expires date)
				var rc = Fetch.fetch('$base/cookies').await();
				var cookies = rc.headers.getSetCookie();
				equals(cookies.length, 2);
				equals(cookies[0], "a=1; Path=/");
				equals(cookies[1], "b=2; Expires=Wed, 21 Oct 2015 07:28:00 GMT; HttpOnly");
				equals(rc.text().await(), "ok");

				// a compressed body is longer than its Content-Length
				equals(Fetch.fetch('$base/deflate').await().text().await(), long);

				// 404 is a resolved response with ok == false
				var r404 = Fetch.fetch('$base/not-found').await();
				equals(r404.status, 404);
				assert(!r404.ok);
				equals(r404.text().await(), "missing");

				// Redirect follow: 302 POST -> GET
				var r302 = Fetch.fetch('$base/redir-302', {method: "POST", text: "dropme"}).await();
				assert(r302.redirected);
				equals(r302.url, '$base/echo?from=302');
				var j302:Dynamic = r302.json().await();
				equals(j302.method, "GET");
				equals(j302.body, "");

				// Redirect follow: 307 preserves POST + body
				var r307 = Fetch.fetch('$base/redir-307', {method: "POST", text: "keepme"}).await();
				assert(r307.redirected);
				var j307:Dynamic = r307.json().await();
				equals(j307.method, "POST");
				equals(j307.body, "keepme");

				// Redirect manual returns opaqueredirect per WHATWG Fetch
				var rMan = Fetch.fetch('$base/redir-302', {redirect: "manual"}).await();
				equals(rMan.type, "opaqueredirect");
				equals(rMan.status, 0);
				assert(!rMan.redirected);
				equals(rMan.headers.get("location"), null);

				// Redirect error rejects with FetchError(Type)
				var redirErr = false;
				try Fetch.fetch('$base/redir-302', {redirect: "error"}).await() catch (e:FetchError) redirErr = e.kind == Type;
				assert(redirErr);

				// In-flight cancellation via DOM AbortController / AbortSignal
				var ctrl = new AbortController();
				var slowTask = Fetch.fetch('$base/slow', {signal: ctrl.signal});
				task.async(_ -> {
					Async.delay(0.05);
					ctrl.abort("cancelled");
				});
				var aborted = false;
				try slowTask.await() catch (e:FetchError) aborted = e.kind == Abort && e.cause == "cancelled";
				assert(aborted);

				serving.cancel();
				server.close();
				"ok";
			});
			equals(summary, "ok");
		});
		#end

		test("header guards, blob: URLs, data: URLs, blob(), and formData()", () -> {
			// Request & RequestNoCors & Response guards
			var req = new Request("http://example.com/", {
				headers: new Headers([["Host", "evil.com"], ["Sec-Fetch-Mode", "cors"], ["X-Ok", "1"]]),
			});
			assert(!req.headers.has("host"));
			assert(!req.headers.has("sec-fetch-mode"));
			equals(req.headers.get("x-ok"), "1");

			var nc = new Request("http://example.com/", {
				mode: "no-cors",
				headers: new Headers([["X-Custom", "1"], ["Accept", "text/plain"]]),
			});
			assert(!nc.headers.has("x-custom"));
			equals(nc.headers.get("accept"), "text/plain");

			var resG = new Response(null, {headers: new Headers([["Set-Cookie", "a=1"], ["X-Ok", "2"]])});
			assert(!resG.headers.has("set-cookie"));
			equals(resG.headers.get("x-ok"), "2");

			// Null-body response does not become bodyUsed
			var emptyRes = new Response();
			var resOut = Async.run(_ -> {
				var t1 = emptyRes.text().await();
				assert(!emptyRes.bodyUsed);
				var t2 = emptyRes.text().await();
				assert(!emptyRes.bodyUsed);

				// blob: URL fetch
				var srcBlob = new helder.web.file.Blob(["hello blob"], {type: "Text/Plain"});
				var blobUrl = helder.web.file.ObjectUrl.create(srcBlob);
				var br = Fetch.fetch(blobUrl).await();
				equals(br.status, 200);
				equals(br.headers.get("content-type"), "text/plain");
				equals(br.headers.get("content-length"), "10");
				var b2 = br.blob().await();
				equals(b2.type, "text/plain");
				var bt = b2.text().await();
				helder.web.file.ObjectUrl.revoke(blobUrl);

				// data: URL forgiving base64 + space before base64
				var dr = Fetch.fetch("data:text/plain;  BASE64,SGVsbG8=").await();
				equals(dr.headers.get("content-type"), "text/plain");
				var dt = dr.text().await();

				// formData() urlencoded & multipart
				var uRes = new Response(Bytes.ofString("a=1&b=hello+world"), {
					headerMap: ["Content-Type" => "application/x-www-form-urlencoded"],
				});
				var ufd = uRes.formData().await();
				equals(ufd.get("a"), "1");
				equals(ufd.get("b"), "hello world");

				var mfd = new helder.web.xhr.FormData();
				mfd.append("field", "val");
				mfd.appendBytes("file", Bytes.ofString("abc"), "f.txt", "text/plain");
				var enc = mfd.encodeMultipart();
				var mRes = new Response(enc.bytes, {headerMap: ["Content-Type" => enc.contentType]});
				var parsedFd = mRes.formData().await();
				equals(parsedFd.get("field"), "val");
				equals(parsedFd.get("file"), "abc");

				t1 + t2 + "|" + bt + "|" + dt;
			});
			equals(resOut, "|hello blob|Hello");
		});

		test("Request duplex/priority and CORS safelist Range + 1024-byte uncombined limit", () -> {
			var r = new Request("http://example.com/", {priority: "high"});
			equals(r.duplex, "half");
			var badPriority = false;
			try new Request("http://example.com/", {priority: "urgent"}) catch (e:FetchError) badPriority = e.kind == Type;
			assert(badPriority);

			assert(Headers.isSimpleRangeHeaderValue("bytes=0-10"));
			assert(Headers.isSimpleRangeHeaderValue("bytes=0-"));
			assert(!Headers.isSimpleRangeHeaderValue("bytes=10-9"));
			assert(!Headers.isSimpleRangeHeaderValue("bytes=-10"));
			assert(!Headers.isSimpleRangeHeaderValue("items=0-10"));

			var rangeH = new Headers([["Range", "bytes=0-10"]]);
			equals(Fetch.collectCorsUnsafeHeaderNames(rangeH).length, 0);

			var badRangeH = new Headers([["Range", "bytes=10-9"]]);
			equals(Fetch.collectCorsUnsafeHeaderNames(badRangeH).join(","), "range");

			// 8 x 128-byte Accept entries = 1024 bytes total -> safelisted (no preflight)
			var chunk = StringTools.lpad("", "a", 128);
			var ok1024 = new Headers();
			for (_ in 0...8)
				ok1024.append("Accept", chunk);
			equals(Fetch.collectCorsUnsafeHeaderNames(ok1024).length, 0);

			// 1025 bytes -> triggers preflight for "accept"
			ok1024.append("Accept", "a");
			equals(Fetch.collectCorsUnsafeHeaderNames(ok1024).join(","), "accept");
		});
	});
}
