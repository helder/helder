package helder.web.xhr;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Server;
import helder.tools.test.Test;
import helder.web.async.http.Http as HttpServer;
import helder.web.async.http.Http.Response as ServerResponse;

function tests() {
	describe("ProgressEvent", () -> {
		test("defaults and init values", () -> {
			var e1 = new ProgressEvent("progress");
			equals(e1.type, "progress");
			assert(!e1.lengthComputable);
			equals(e1.loaded, 0.0);
			equals(e1.total, 0.0);
			assert(!e1.bubbles);
			assert(!e1.cancelable);

			var e2 = new ProgressEvent("load", {bubbles: true, cancelable: true, lengthComputable: true, loaded: 42, total: 100});
			equals(e2.type, "load");
			assert(e2.bubbles);
			assert(e2.cancelable);
			assert(e2.lengthComputable);
			equals(e2.loaded, 42.0);
			equals(e2.total, 100.0);
		});
	});

	describe("FormData", () -> {
		test("append, set, get, getAll, has, delete, and multipart encoding", () -> {
			var fd = new FormData();
			fd.append("a", "1");
			fd.append("b", "2");
			fd.append("a", "3");
			assert(fd.has("a"));
			assert(!fd.has("missing"));
			equals(fd.get("a"), "1");
			equals(fd.get("missing"), null);
			var allA = fd.getAll("a");
			equals(allA.length, 2);
			equals(allA[0], "1");
			equals(allA[1], "3");

			fd.set("a", "only");
			equals(fd.getAll("a").length, 1);
			equals(fd.get("a"), "only");
			equals(fd.keys().join(","), "a,b");

			fd.delete("b");
			assert(!fd.has("b"));

			fd.appendBytes("file", Bytes.ofString("binary-data"), "test.bin", "application/octet-stream");
			var mp = fd.encodeMultipart();
			assert(StringTools.startsWith(mp.contentType, "multipart/form-data; boundary="));
			var body = mp.bytes.toString();
			assert(body.indexOf('name="a"') >= 0);
			assert(body.indexOf("only") >= 0);
			assert(body.indexOf('name="file"; filename="test.bin"') >= 0);
			assert(body.indexOf("Content-Type: application/octet-stream") >= 0);
			assert(body.indexOf("binary-data") >= 0);
		});
	});

	describe("XMLHttpRequest", () -> {
		test("constants, initial state, open() method and URL validation", () -> {
			equals(XMLHttpRequest.UNSENT, 0);
			equals(XMLHttpRequest.OPENED, 1);
			equals(XMLHttpRequest.HEADERS_RECEIVED, 2);
			equals(XMLHttpRequest.LOADING, 3);
			equals(XMLHttpRequest.DONE, 4);

			var x = new XMLHttpRequest();
			equals(x.readyState, XMLHttpRequest.UNSENT);
			equals(x.status, 0);
			equals(x.statusText, "");
			equals(x.responseText, "");
			equals(x.responseURL, "");
			equals(x.responseType, "");
			equals(x.timeout, 0);
			assert(!x.withCredentials);
			assert(x.upload != null);

			// Invalid method -> SyntaxError
			var errName = "";
			try x.open("BAD METHOD", "http://example.com/") catch (e:XhrError) errName = e.name;
			equals(errName, "SyntaxError");

			// Forbidden methods -> SecurityError (code 18)
			for (m in ["CONNECT", "connect", "TRACE", "trace", "TRACK", "trAck"]) {
				var name = "", code = 0;
				try x.open(m, "http://example.com/") catch (e:XhrError) {
					name = e.name;
					code = e.code;
				}
				equals(name, "SecurityError");
				equals(code, 18);
			}

			// Invalid URL -> SyntaxError
			errName = "";
			try x.open("GET", "http://[::1") catch (e:XhrError) errName = e.name;
			equals(errName, "SyntaxError");

			// Relative URL resolution with baseUrl
			var states:Array<Int> = [];
			x.addEventListener("readystatechange", _ -> states.push(x.readyState));
			x.baseUrl = "http://example.com/dir/page.html";
			x.open("get", "sub/data.json");
			equals(x.readyState, XMLHttpRequest.OPENED);
			equals(states.join(","), "1");
		});

		test("setRequestHeader validation, forbidden headers, and state guards", () -> {
			var x = new XMLHttpRequest();
			// Before open -> InvalidStateError
			var errName = "";
			try x.setRequestHeader("X-Test", "1") catch (e:XhrError) errName = e.name;
			equals(errName, "InvalidStateError");

			x.open("GET", "data:text/plain,ok");

			// Invalid header name -> SyntaxError
			errName = "";
			try x.setRequestHeader("Bad Name", "1") catch (e:XhrError) errName = e.name;
			equals(errName, "SyntaxError");

			// Invalid header value (CR/LF/NUL) -> SyntaxError
			for (bad in ["a\rb", "a\nb", "a\x00b"]) {
				errName = "";
				try x.setRequestHeader("X-Test", bad) catch (e:XhrError) errName = e.name;
				equals(errName, "SyntaxError");
			}

			// Forbidden request headers silently ignored
			x.setRequestHeader("Host", "evil.example");
			x.setRequestHeader("Cookie", "a=1");
			x.setRequestHeader("Sec-Fetch-Mode", "cors");
			x.setRequestHeader("Proxy-Authorization", "Basic abc");
			x.setRequestHeader("X-HTTP-Method-Override", "TRACE");

			// Valid headers combined
			x.setRequestHeader("X-Custom", "one");
			x.setRequestHeader("x-custom", " two ");
		});

		test("data: URLs (async, sync, base64, HEAD, XML, HTML, overrideMimeType)", () -> {
			// Sync data: URL
			var syncXhr = new XMLHttpRequest();
			syncXhr.open("GET", "data:text/plain;base64,SGVsbG8sIFdvcmxkIQ==", false);
			syncXhr.send();
			equals(syncXhr.readyState, XMLHttpRequest.DONE);
			equals(syncXhr.status, 200);
			equals(syncXhr.statusText, "OK");
			equals(syncXhr.responseText, "Hello, World!");
			equals(syncXhr.getResponseHeader("Content-Type"), "text/plain");
			assert(syncXhr.getAllResponseHeaders().indexOf("content-type: text/plain\r\n") >= 0);

			// Sync HEAD on data: URL -> empty body
			var headXhr = new XMLHttpRequest();
			headXhr.open("HEAD", "data:text/plain,Hello", false);
			headXhr.send();
			equals(headXhr.status, 200);
			equals(headXhr.responseText, "");

			// Sync XML document
			var xmlXhr = new XMLHttpRequest();
			xmlXhr.open("GET", "data:application/xml,<root><item>hi</item></root>", false);
			xmlXhr.send();
			assert(xmlXhr.responseXML != null);
			equals(xmlXhr.responseXML.documentElement.tagName, "root");
			equals(xmlXhr.responseXML.documentElement.textContent, "hi");

			// Sync HTML document with responseType = "document" vs ""
			var htmlDefault = new XMLHttpRequest();
			htmlDefault.open("GET", "data:text/html,<p>hello</p>", false);
			htmlDefault.send();
			equals(htmlDefault.responseXML, null);

			var htmlDoc = new XMLHttpRequest();
			htmlDoc.open("GET", "data:text/html,<p>hello</p>", false);
			htmlDoc.responseType = "document";
			htmlDoc.send();
			assert(htmlDoc.responseXML != null);
			equals(htmlDoc.responseXML.body.textContent, "hello");
			// responseText throws InvalidStateError when responseType is "document"
			var rtErr = "";
			try {
				var _ = htmlDoc.responseText;
			} catch (e:XhrError) rtErr = e.name;
			equals(rtErr, "InvalidStateError");

			// Async data: URL + event order
			var events = Async.run(_ -> {
				var log:Array<String> = [];
				var done = false;
				var x = new XMLHttpRequest();
				x.addEventListener("readystatechange", _ -> log.push('rs:${x.readyState}'));
				x.addEventListener("loadstart", _ -> log.push("loadstart"));
				x.addEventListener("progress", _ -> log.push("progress"));
				x.addEventListener("load", _ -> log.push("load"));
				x.addEventListener("loadend", _ -> {
					log.push("loadend");
					done = true;
				});
				x.open("GET", "data:text/plain,async-ok");
				x.send();
				while (!done) Async.yield();
				equals(x.status, 200);
				equals(x.responseText, "async-ok");
				log.join(",");
			});
			equals(events, "rs:1,loadstart,rs:2,rs:3,progress,rs:4,load,loadend");
		});

		#if (hxmc.target != "wasm32-wasi")
		test("HTTP async GET/POST/FormData/headers/redirects/auth/abort/timeout and sync GET", () -> {
			var summary = Async.run(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var base = 'http://127.0.0.1:${server.port}';
				var serving = task.async(_ -> HttpServer.serve(server, req -> {
					switch req.path {
						case "/hello":
							var res = ServerResponse.text("world");
							res.headers.set("x-reply", "yes");
							res.headers.set("set-cookie", "secret=1");
							res;
						case "/echo":
							var payload = haxe.Json.stringify({
								method: req.method,
								custom: req.header("x-custom") ?? "",
								hostOk: (req.header("host") ?? "").indexOf("127.0.0.1") >= 0,
								cookie: req.header("cookie") ?? "",
								auth: req.header("authorization") ?? "",
								ct: req.header("content-type") ?? "",
								body: req.body.toString(),
							});
							var res = new ServerResponse(201, Bytes.ofString(payload));
							res.headers.set("content-type", "application/json");
							res;
						case "/redir":
							var res = new ServerResponse(302, Bytes.alloc(0));
							res.headers.set("location", "/echo");
							res;
						case "/slow":
							Async.delay(2.0);
							ServerResponse.text("late");
						case _:
							ServerResponse.text("missing", 404);
					}
				}));

				// 1. Async GET + header filtering (set-cookie hidden)
				{
					var x = new XMLHttpRequest();
					var done = false;
					x.addEventListener("loadend", _ -> done = true);
					x.open("GET", '$base/hello#frag');
					x.send();
					while (!done) Async.yield();
					equals(x.readyState, XMLHttpRequest.DONE);
					equals(x.status, 200);
					equals(x.responseText, "world");
					equals(x.responseURL, '$base/hello');
					equals(x.getResponseHeader("X-Reply"), "yes");
					equals(x.getResponseHeader("Set-Cookie"), null);
					assert(x.getAllResponseHeaders().indexOf("set-cookie") < 0);
				}

				// 2. Async POST with combined headers, forbidden header ignored, Basic Auth, upload events
				{
					var x = new XMLHttpRequest();
					var done = false;
					var uploadLog:Array<String> = [];
					x.upload.addEventListener("loadstart", _ -> uploadLog.push("ul-start"));
					x.upload.addEventListener("progress", _ -> uploadLog.push("ul-prog"));
					x.upload.addEventListener("load", _ -> uploadLog.push("ul-load"));
					x.upload.addEventListener("loadend", _ -> uploadLog.push("ul-end"));
					x.addEventListener("loadend", _ -> done = true);
					x.open("post", '$base/echo', true, "alice", "secret");
					x.setRequestHeader("X-Custom", "a");
					x.setRequestHeader("x-custom", "b");
					x.setRequestHeader("Cookie", "forbidden=1");
					x.sendText("payload-text");
					while (!done) Async.yield();
					equals(x.status, 201);
					var j:Dynamic = x.responseJsonHaxe();
					equals(j.method, "POST");
					equals(j.custom, "a, b");
					assert(j.hostOk == true);
					equals(j.cookie, "");
					equals(j.auth, "Basic " + Base64.encode(Bytes.ofString("alice:secret")));
					equals(j.ct, "text/plain;charset=UTF-8");
					equals(j.body, "payload-text");
					equals(uploadLog.join(","), "ul-start,ul-prog,ul-load,ul-end");
				}

				// 3. Async POST FormData
				{
					var x = new XMLHttpRequest();
					var done = false;
					x.addEventListener("loadend", _ -> done = true);
					var fd = new FormData();
					fd.append("field", "val");
					x.open("POST", '$base/echo');
					x.sendFormData(fd);
					while (!done) Async.yield();
					var j:Dynamic = x.responseJsonHaxe();
					assert(StringTools.startsWith(j.ct, "multipart/form-data; boundary="));
					assert((j.body : String).indexOf('name="field"') >= 0);
					assert((j.body : String).indexOf("val") >= 0);
				}

				// 4. Redirect 302 POST -> GET updates responseURL
				{
					var x = new XMLHttpRequest();
					var done = false;
					x.addEventListener("loadend", _ -> done = true);
					x.open("POST", '$base/redir');
					x.sendText("drop");
					while (!done) Async.yield();
					equals(x.status, 201);
					equals(x.responseURL, '$base/echo');
					var j:Dynamic = x.responseJsonHaxe();
					equals(j.method, "GET");
					equals(j.body, "");
				}

				// 5. Abort in-flight request
				{
					var x = new XMLHttpRequest();
					var events:Array<String> = [];
					x.addEventListener("abort", _ -> events.push("abort"));
					x.addEventListener("loadend", _ -> events.push("loadend"));
					x.open("GET", '$base/slow');
					x.send();
					Async.delay(0.05);
					x.abort();
					equals(x.readyState, XMLHttpRequest.UNSENT);
					equals(x.status, 0);
					equals(events.join(","), "abort,loadend");
				}

				// 6. Timeout in-flight request
				{
					var x = new XMLHttpRequest();
					var events:Array<String> = [];
					var done = false;
					x.timeout = 80;
					x.addEventListener("timeout", _ -> events.push("timeout"));
					x.addEventListener("loadend", _ -> {
						events.push("loadend");
						done = true;
					});
					x.open("GET", '$base/slow');
					x.send();
					while (!done) Async.yield();
					equals(x.readyState, XMLHttpRequest.DONE);
					equals(x.status, 0);
					equals(events.join(","), "timeout,loadend");
				}

				// 7. Sync HTTP GET
				{
					var x = new XMLHttpRequest();
					x.open("GET", '$base/hello', false);
					x.send();
					equals(x.readyState, XMLHttpRequest.DONE);
					equals(x.status, 200);
					equals(x.responseText, "world");
				}

				serving.cancel();
				server.close();
				"ok";
			});
			equals(summary, "ok");
		});
		#end
	});
}
