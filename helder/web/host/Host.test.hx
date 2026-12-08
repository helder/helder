package helder.web.host;

import haxe.io.Bytes;
import helder.core.async.*;
import helder.tools.test.Test;
import helder.web.streams.Compression;

using StringTools;

private function scanStream(chunks:Array<String>, url:String, js:Bool):Array<String> {
	var out = [];
	var sp = new StreamPreload(url, js, (u, kind, mod) -> out.push('$kind${mod ? ":m" : ""}=$u'));
	for (c in chunks) sp.push(c);
	return out;
}

#if (hxmc.target != "wasm32-wasi")
@:coroutine private function writeChunk(s:Socket, data:String):Void {
	var b = Bytes.ofString(data);
	s.writeString('${StringTools.hex(b.length)}\r\n');
	s.write(b, 0, b.length);
	s.writeString("\r\n");
}
#end

// What a page's source names, found without parsing it
function tests() {
	final base = "https://a.test/dir/page";
	test("a page's sheets, scripts and modules, each once", () -> {
		var p = new Preload([]);
		p.html('<LINK rel="Stylesheet" href=a.css?x=1&amp;y=2><link href="a.css?x=1&y=2" rel=stylesheet><link rel=icon href=i.png>'
			+ '<script src="/s.js"></script><script type="module" src="m.js"></script><link rel=modulepreload href=m.js><script>1</script>', base, true);
		equals(p.sheets(64).join(" "), "https://a.test/dir/a.css?x=1&y=2");
		equals(p.sheets(64).length, 0);
		equals(p.scripts.join(" "), "https://a.test/s.js https://a.test/dir/m.js");
		equals(p.modules.join(" "), "https://a.test/dir/m.js");
	});
	test("no scripts where they don't run", () -> {
		var p = new Preload([]);
		p.html('<script src="s.js"></script><link rel=modulepreload href=m.js><link rel=stylesheet href=a.css>', base, false);
		equals(p.scripts.length, 0);
		equals(p.sheets(64).length, 1);
	});
	test("a sheet's imports the next wave", () -> {
		var p = new Preload([]);
		p.css('@import "b.css"; @import url(c.css) print; @import url( \'b.css\' ); @import "data:text/css,";', "https://a.test/css/a.css");
		equals(p.sheets(1).join(" "), "https://a.test/css/b.css");
		equals(p.sheets(64).join(" "), "https://a.test/css/c.css");
	});
	test("a @font-face rule's best file", () -> {
		var better = new Map<String, String>(), p = new Preload(better);
		p.html('<style>/* } */@font-face{font-family:x;src:url(x.eot?#iefix),url("x.woff") format("woff"),url(x.woff2)}</style>', base, false);
		equals(p.fonts.join(" "), "https://a.test/dir/x.woff2");
		equals(better.get("https://a.test/dir/x.woff"), "https://a.test/dir/x.woff2");
		equals(FontUrl.skipped("x.eot?#iefix"), true);
		equals(FontUrl.skipped("font?kit=1"), false);
	});
	test("a <base> before the page's URL", () -> {
		equals(Preload.base('<head><base href="/b/">', base), "https://a.test/b/");
		equals(Preload.base("<head>", base), base);
	});
	test("a module's imports", () ->
		equals(Scan.specifiers('import a from "./a.js";export*from\'./b.js\';import "./c.js";import("./d.js");xfrom "no"\n\t// comes from "./e.js"\n * import "./f.js"').join(" "), "./a.js ./b.js ./c.js"));
	test("a file URL's path", () -> {
		equals(Remote.path("file:///a%20b/c.html?x#y"), "/a b/c.html");
		equals(Remote.path("file:///C:/c.html"), "C:/c.html");
	});

	describe("Submission", () -> {
		function sent(html:String, button = true) {
			var doc = helder.engine.dom.Dom.parse(html);
			doc.url = "https://a.test/login?x=1#y";
			var form = doc.getElementsByTagName("form").item(0);
			var all = form.getElementsByTagName("*"), commit = [for (i in 0...all.length) all.item(i)].filter(e -> e.getAttribute("name") == "commit")[0];
			return Submission.of(form, button ? commit : null, doc.url);
		}
		final fields = '<input type=hidden name=authenticity_token value="a+b/c=="><input type=hidden name=add_account><input name=login value="é~(x) y">'
			+ '<input type=password name=password value="p&amp;q"><input type=text name=required_field_1b68 hidden><input name=off value=1 disabled>'
			+ '<fieldset disabled><input name=out value=1></fieldset><input type=checkbox name=no><input type=checkbox name=yes checked>'
			+ '<input type=submit name=other value=Other><input type=submit name=commit value="Sign in">';
		final encoded = "authenticity_token=a%2Bb%2Fc%3D%3D&add_account=&login=%C3%A9%7E%28x%29+y&password=p%26q&required_field_1b68=&yes=on";
		test("a POST's fields in its body, the button pressed among them", () -> {
			var s = sent('<form action="/session" accept-charset="UTF-8" method="POST">$fields</form>');
			equals(s.url, "https://a.test/session");
			equals(s.contentType, "application/x-www-form-urlencoded");
			equals(s.body.toString(), '$encoded&commit=Sign+in');
			equals(sent('<form method=post>$fields</form>', false).body.toString(), encoded);
		});
		test("no action: the document's own URL, whatever its base", () ->
			equals(sent('<base href="/b/"><form method=post>$fields</form>').url, "https://a.test/login?x=1#y"));
		test("a GET's fields for its query", () -> {
			var s = sent('<form action="find?old=1#top"><input name=q value="a b"></form>');
			equals(s.url, "https://a.test/find?q=a+b#top");
			equals(s.body, null);
		});
		test("a button's own action and encoding, lines ended as the web has them", () -> {
			var s = sent('<form action=/a><textarea name=t>1&#10;2</textarea><button name=commit formaction=/b formmethod=post formenctype="multipart/form-data"></form>');
			equals(s.url, "https://a.test/b");
			assert(s.contentType.startsWith("multipart/form-data; boundary="));
			assert(s.body.toString().indexOf('name="t"\r\n\r\n1\r\n2\r\n') > 0);
			equals(sent('<form method=post><textarea name=t>1&#10;2</textarea></form>').body.toString(), "t=1%0D%0A2");
		});
	});

	describe("StreamPreload", () -> {
		test("what is in <noscript> only where scripts are off", () -> {
			var doc = '<noscript><link rel=stylesheet href=n.css><img src=n.png></noscript><link rel=stylesheet href=a.css>';
			for (js in [true, false]) {
				var out = [], sp = new StreamPreload("http://a/", js, (u, _, _) -> out.push(u));
				sp.push(doc);
				equals(out.join(" "), js ? "http://a/a.css" : "http://a/n.css http://a/n.png http://a/a.css");
			}
		});
		test("tags, preloads, scripts, images and dedup across arbitrary chunk splits", () -> {
			var doc = '<!doctype html><head>'
				+ '<LINK rel="Stylesheet" href=a.css?x=1&amp;y=2>'
				+ '<link rel="alternate stylesheet" href="alt.css">'
				+ '<link rel="stylesheet" href="a.css?x=1&y=2">'
				+ '<link rel="preload" as="font" href="/f.woff2">'
				+ '<link rel="preload" as="style" href="p.css">'
				+ '<link rel="preload" as="image" href="pre.png">'
				+ '<link rel="modulepreload" href="m.js">'
				+ '<script src="/s.js"></script>'
				+ '<script type="module" src="m2.js"></script>'
				+ '<script type="application/json" src="data.json"></script>'
				+ '</head><body>'
				+ '<img alt="1 > 0" src="hero.png">'
				+ '<img src="lazy.png" loading="lazy">'
				+ '<img src="fallback.png" srcset="hi.png 2x">'
				+ '<img src="data:image/png;base64,AA==">'
				+ '</body>';
			var expected = [
				"Stylesheet=https://a.test/dir/a.css?x=1&y=2",
				"Font=https://a.test/f.woff2",
				"Stylesheet=https://a.test/dir/p.css",
				"Image=https://a.test/dir/pre.png",
				"Script:m=https://a.test/dir/m.js",
				"Script=https://a.test/s.js",
				"Script:m=https://a.test/dir/m2.js",
				"Image=https://a.test/dir/hero.png"
			].join("|");
			equals(scanStream([doc], base, true).join("|"), expected);
			// 1-character chunks: every tag, quote, attribute, and boundary split
			var singles = [for (i in 0...doc.length) doc.charAt(i)];
			equals(scanStream(singles, base, true).join("|"), expected);
			// 7-character chunks
			var sevens = [];
			var i = 0;
			while (i < doc.length) {
				sevens.push(doc.substr(i, 7));
				i += 7;
			}
			equals(scanStream(sevens, base, true).join("|"), expected);
		});

		test("respects first <base href> even when split across chunks", () -> {
			var chunks = [
				'<head><ba',
				'se href="/cdn/',
				'v2/"><base href="/ignored/"><lin',
				'k rel="stylesheet" href="app.css"><img src="pic.png">'
			];
			equals(scanStream(chunks, base, true).join("|"), "Stylesheet=https://a.test/cdn/v2/app.css|Image=https://a.test/cdn/v2/pic.png");
		});

		test("skips comments, script, style, and textarea bodies across chunk splits", () -> {
			var doc = '<!-- <link rel=stylesheet href=c1.css> -->'
				+ '<script>var h = "<link rel=stylesheet href=s1.css><img src=s2.png>";</script>'
				+ '<style>/* <link rel=stylesheet href=st1.css> */ body { background: url(x); }</style>'
				+ '<textarea><img src=ta1.png></textarea>'
				+ '<link rel=stylesheet href=real.css>';
			var expected = "Stylesheet=https://a.test/dir/real.css";
			equals(scanStream([doc], base, true).join("|"), expected);
			var singles = [for (i in 0...doc.length) doc.charAt(i)];
			equals(scanStream(singles, base, true).join("|"), expected);
		});

		test("no scripts when js=false and blocks file:// from http(s)", () -> {
			var doc = '<script src="s.js"></script><link rel="preload" as="script" href="p.js"><link rel="stylesheet" href="file:///etc/passwd"><link rel="stylesheet" href="ok.css">';
			equals(scanStream([doc], base, false).join("|"), "Stylesheet=https://a.test/dir/ok.css");
		});
	});

	#if (hxmc.target != "wasm32-wasi")
	describe("Streaming HTTP prefetch", () -> {
		test("chunk 1 stylesheet starts fetching before delayed chunk 2 arrives, with zero duplicate fetches", async(() -> {
			var cssRequestedBeforeChunk2 = false;
			var chunk2Sent = false;
			var cssHits = 0;
			var imgHits = 0;

			var result = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				var serving = true;
				var acceptTask = task.async(_ -> {
					while (serving) {
						var s = try server.accept() catch (_:Dynamic) break;
						task.async(_ -> {
							try {
								var r = new Reader(s);
								var reqLine = r.readLine();
								var line;
								while ((line = r.readLine()) != null && line != "") {}
								if (reqLine == null) {
									s.close();
									return;
								}
								var parts = reqLine.split(" ");
								var path = parts.length > 1 ? parts[1] : "/";
								if (path == "/page") {
									s.writeString("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
									writeChunk(s, '<!doctype html><head><link rel="stylesheet" href="/style.css"><img src="/hero.png"></head>');
									Async.delay(0.18);
									chunk2Sent = true;
									writeChunk(s, "<body><h1>Streamed</h1></body>");
									s.writeString("0\r\n\r\n");
								} else if (path == "/style.css") {
									cssHits++;
									if (!chunk2Sent) cssRequestedBeforeChunk2 = true;
									Async.delay(0.12);
									var body = "body{color:red}";
									s.writeString('HTTP/1.1 200 OK\r\nContent-Type: text/css\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body');
								} else if (path == "/hero.png") {
									imgHits++;
									var body = "PNGDATA";
									s.writeString('HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body');
								} else {
									s.writeString("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
								}
							} catch (_:Dynamic) {}
							try s.close() catch (_:Dynamic) {}
						});
					}
				});

				var resources = new Resources((u, kind, _) -> Remote.load(u, kind)?.bytes);
				var pageUrl = '$origin/page';
				var t0 = haxe.Timer.stamp();
				var sp = new StreamPreload(pageUrl, true, (u, kind, _) -> {
					if (!resources.has(u) && !resources.loading(u)) {
						Async.launch(_ -> resources.get(u, kind, false));
					}
				});
				var loaded = Remote.stream(pageUrl, "Document", true, (chunk, finalUrl) -> {
					sp.setBase(finalUrl);
					sp.push(chunk);
				});
				// Post-parse phase awaits/reuses the speculatively fetched resources
				var css = resources.text('$origin/style.css', "Stylesheet", false);
				var img = resources.text('$origin/hero.png', "Image", false);
				var elapsedMs = Math.round((haxe.Timer.stamp() - t0) * 1000);

				serving = false;
				server.close();
				try acceptTask.cancel() catch (_:Dynamic) {}
				{
					html: loaded != null ? Remote.decode(loaded.bytes, loaded.charset) : "",
					css: css,
					img: img,
					elapsedMs: elapsedMs
				};
			});

			equals(cssRequestedBeforeChunk2, true);
			equals(cssHits, 1);
			equals(imgHits, 1);
			equals(result.css, "body{color:red}");
			equals(result.img, "PNGDATA");
			equals(result.html.indexOf("<h1>Streamed</h1>") >= 0, true);
			// Sequential would be >= 180 + 120 = 300ms; overlapped streaming finishes in ~180-250ms
			equals(result.elapsedMs < 280, true);
		})).timeout(10);

		test("a sheet and a font are kept once loaded, whatever their URLs end in", async(() -> {
			var resources = new Resources((u, _, _) -> Bytes.ofString(u));
			for (kind in ["Stylesheet", "Font", "Script", "Image"]) resources.get("https://a.test/" + kind, kind);
			resources.prune(true);
			resources.settle();
			equals([for (kind in ["Stylesheet", "Font", "Script", "Image"]) resources.has("https://a.test/" + kind)].join(","), "true,true,true,false");
			resources.prune(false);
			equals(resources.has("https://a.test/Script"), false);
		}));

		test("gzip chunked stream and redirect resolution via Remote.stream", async(() -> {
			var result = Async.scope(task -> {
				var server = Server.listen("127.0.0.1", 0);
				var origin = 'http://127.0.0.1:${server.port}';
				var serving = true;
				var acceptTask = task.async(_ -> {
					while (serving) {
						var s = try server.accept() catch (_:Dynamic) break;
						task.async(_ -> {
							try {
								var r = new Reader(s);
								var reqLine = r.readLine();
								var line;
								while ((line = r.readLine()) != null && line != "") {}
								var path = reqLine != null && reqLine.split(" ").length > 1 ? reqLine.split(" ")[1] : "/";
								if (path == "/old") {
									s.writeString("HTTP/1.1 302 Found\r\nLocation: /new/index.html\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
								} else if (path == "/new/index.html") {
									var html = '<!doctype html><link rel="stylesheet" href="app.css"><p>café</p>';
									var gz = Compression.compress(Gzip, Bytes.ofString(html));
									s.writeString("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
									var mid = Std.int(gz.length / 2);
									var c1 = gz.sub(0, mid);
									var c2 = gz.sub(mid, gz.length - mid);
									s.writeString('${StringTools.hex(c1.length)}\r\n');
									s.write(c1, 0, c1.length);
									s.writeString("\r\n");
									s.writeString('${StringTools.hex(c2.length)}\r\n');
									s.write(c2, 0, c2.length);
									s.writeString("\r\n0\r\n\r\n");
								}
							} catch (_:Dynamic) {}
							try s.close() catch (_:Dynamic) {}
						});
					}
				});

				var discovered = [];
				var sp = new StreamPreload('$origin/old', true, (u, kind, _) -> discovered.push('$kind=$u'));
				var loaded = Remote.stream('$origin/old', "Document", true, (chunk, finalUrl) -> {
					sp.setBase(finalUrl);
					sp.push(chunk);
				});

				serving = false;
				server.close();
				try acceptTask.cancel() catch (_:Dynamic) {}
				{
					url: loaded?.url ?? "",
					html: loaded != null ? Remote.decode(loaded.bytes, loaded.charset) : "",
					discovered: discovered.join("|")
				};
			});

			equals(result.url.endsWith("/new/index.html"), true);
			equals(result.html.indexOf("café") >= 0, true);
			equals(result.discovered.endsWith("/new/app.css"), true);
		})).timeout(10);
	});
	#end
}
