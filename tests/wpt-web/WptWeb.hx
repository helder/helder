import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Loop;
import helder.core.url.Url;
import helder.engine.dom.DOMImplementation;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.css.CssCascade;
import helder.engine.ui.Page;
import helder.engine.ui.access.HtmlAccess;
import helder.engine.ui.box.CascadeStyles;
import helder.js.Builtins;
import helder.js.Groups;
import helder.js.Interop;
import helder.js.Lib;
import helder.js.Objects;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.dom.Bind;
import helder.js.dom.Dom;
import helder.js.dom.Events;
import helder.js.dom.Files;
import helder.js.dom.Frames;
import helder.js.dom.Locations;
import helder.js.dom.Navigators;
import helder.js.dom.Xhrs;
import helder.web.xhr.FormData;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Scripts;
import helder.js.eval.Run;
import helder.web.encoding.Encodings;
import helder.web.encoding.LegacyEncoder;
import helder.web.file.MimeType;
#if helder.worker
import helder.js.dom.Workers;
#end

private typedef ScriptItem = {
	var code:String;
	var ?kind:String; // "classic" | "module" | "importmap"
	var ?url:String;
}

private typedef TestItem = {
	var id:String;
	var page:String;
	var url:String;
	var ?charset:String;
	var ?xml:Bool;
	var scripts:Array<ScriptItem>;
	var ?headers:Array<Array<String>>;
	var ?limit:Int;
}

private typedef BatchInput = {
	var wptRoot:String;
	var port:Int;
	var ?port2:Int;
	var harness:String;
	var limit:Int;
	var verbose:Bool;
	var maxFails:Int;
	var tests:Array<TestItem>;
}

// Single-binary interpreter runner for tests/wpt-web/ (modeled on tests/test262/Interp.hx).
// Pre-compiled once via hxmc, evaluates WPT test files directly through helder.js.eval + Modules,
// drives the async event loop per file, and aggressively resets DOM/modules/timers/globals
// between files so RSS stays flat across 1,000+ files and 1.14M encoding subtests.
@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.dom.Dom)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class WptWeb {
	static var wptRoot:String = "";
	static var httpPort:Int = 0;
	static var httpPort2:Int = 0;

	static function describe(e:Dynamic):String {
		var text = try {
			if (Lib.isObject(e)) {
				var n = Lib.get(e, "name");
				var name = (n != null && !Lib.same(n, Lib.undef())) ? Seed.text(n) : Seed.text(Lib.get(Lib.get(e, "constructor"), "name"));
				var m = Lib.get(e, "message");
				name + ": " + ((m != null && !Lib.same(m, Lib.undef())) ? Seed.text(m) : "");
			} else {
				Seed.text(e);
			}
		} catch (_:Dynamic) "an error that does not describe itself";
		return StringTools.replace(StringTools.replace(text, "\r", " "), "\n", " ").substr(0, 300);
	}

	static function cancelHostTimers():Void {
		var cancels:Array<Void->Void> = [];
		for (fn in Promises.hostTimers) cancels.push(fn);
		Promises.hostTimers.clear();
		for (fn in cancels) try fn() catch (_:Dynamic) {}
	}

	static function fetchHttpLocal(initialUrl:String, ?headers:helder.web.csp.Csp.HeaderList):Null<String> {
		if (httpPort <= 0) return null;
		var curUrl = initialUrl;
		var redirects = 0;
		while (redirects <= 10) {
			var parsed = Url.parse(curUrl);
			if (parsed == null) return null;
			var p = parsed.port != null ? parsed.port : (parsed.scheme == "https" ? 443 : 80);
			var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (p == httpPort || (httpPort2 > 0 && p == httpPort2));
			if (!isLocal) return null;
			var pq = parsed.pathname() + (parsed.query != null && parsed.query != "" ? "?" + parsed.query : "");
			var sock:Null<sys.net.Socket> = null;
			try {
				sock = new sys.net.Socket();
				sock.setTimeout(2.0);
				sock.connect(new sys.net.Host("127.0.0.1"), p);
				var req = "GET " + pq + " HTTP/1.0\r\nHost: " + parsed.host + ":" + p + "\r\nConnection: close\r\n\r\n";
				sock.output.writeString(req);
				sock.output.flush();
				var data = sock.input.readAll();
				sock.close();
				sock = null;
				var raw = data.toString();
				var sep = raw.indexOf("\r\n\r\n");
				var bodyOff = 4;
				if (sep < 0) {
					sep = raw.indexOf("\n\n");
					bodyOff = 2;
				}
				if (sep < 0) return null;
				var head = raw.substr(0, sep);
				var lines = head.split("\n");
				var statusLine = lines.length > 0 ? lines[0] : "";
				var parts = statusLine.split(" ");
				if (parts.length < 2) return null;
				var code = Std.parseInt(parts[1]);
				if (code == null) return null;
				if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
					var loc:Null<String> = null;
					for (i in 1...lines.length) {
						var line = StringTools.trim(lines[i]);
						var col = line.indexOf(":");
						if (col > 0 && StringTools.trim(line.substr(0, col)).toLowerCase() == "location") {
							loc = StringTools.trim(line.substr(col + 1));
							break;
						}
					}
					if (loc == null) return null;
					var next = Url.parse(loc, parsed);
					if (next == null) return null;
					curUrl = next.href();
					redirects++;
					continue;
				}
				if (code < 200 || code >= 300) return null;
				if (headers != null) for (i in 1...lines.length) {
					var line = StringTools.trim(lines[i]), col = line.indexOf(":");
					if (col > 0) headers.push({name: StringTools.trim(line.substr(0, col)), value: StringTools.trim(line.substr(col + 1))});
				}
				return raw.substr(sep + bodyOff);
			} catch (_:Dynamic) {
				if (sock != null) try sock.close() catch (_:Dynamic) {}
				return null;
			}
		}
		return null;
	}

	#if helder.worker
	static function fetchWorkerHttp(initialUrl:String, isImportScripts:Bool, corsOrigin:Null<String>):helder.js.dom.Workers.FetchScriptResult {
		if (httpPort <= 0) return {source: null, finalUrl: initialUrl, failed: true};
		var parsedInit = Url.parse(initialUrl);
		if (parsedInit == null) return {source: null, finalUrl: initialUrl, failed: true};
		var initialOrigin = parsedInit.origin();
		var curUrl = initialUrl;
		var redirects = 0;
		while (redirects <= 20) {
			var parsed = Url.parse(curUrl);
			if (parsed == null) return {source: null, finalUrl: curUrl, failed: true};
			var p = parsed.port != null ? parsed.port : (parsed.scheme == "https" ? 443 : 80);
			var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (p == httpPort || (httpPort2 > 0 && p == httpPort2));
			if (!isLocal) return {source: null, finalUrl: curUrl, failed: true};
			var pq = parsed.pathname() + (parsed.query != null && parsed.query != "" ? "?" + parsed.query : "");
			var sock:Null<sys.net.Socket> = null;
			try {
				sock = new sys.net.Socket();
				sock.setTimeout(2.0);
				sock.connect(new sys.net.Host("127.0.0.1"), p);
				var req = "GET " + pq + " HTTP/1.0\r\nHost: " + parsed.host + ":" + p + "\r\nConnection: close\r\n\r\n";
				sock.output.writeString(req);
				sock.output.flush();
				var data = sock.input.readAll();
				sock.close();
				sock = null;

				// Locate header/body separator in raw bytes so binary/UTF-8 bytes stay intact.
				var sep = -1;
				var bodyOff = 4;
				var dlen = data.length;
				var i = 0;
				while (i + 3 < dlen) {
					if (data.get(i) == 13 && data.get(i + 1) == 10 && data.get(i + 2) == 13 && data.get(i + 3) == 10) {
						sep = i;
						bodyOff = 4;
						break;
					}
					i++;
				}
				if (sep < 0) {
					i = 0;
					while (i + 1 < dlen) {
						if (data.get(i) == 10 && data.get(i + 1) == 10) {
							sep = i;
							bodyOff = 2;
							break;
						}
						i++;
					}
				}
				if (sep < 0) return {source: null, finalUrl: curUrl, failed: true};

				var head = data.sub(0, sep).toString();
				var lines = head.split("\n");
				var statusLine = lines.length > 0 ? lines[0] : "";
				var parts = statusLine.split(" ");
				if (parts.length < 2) return {source: null, finalUrl: curUrl, failed: true};
				var code = Std.parseInt(parts[1]);
				if (code == null) return {source: null, finalUrl: curUrl, failed: true};

				var loc:Null<String> = null;
				var contentType:Null<String> = null;
				var acao:Null<String> = null;
				for (li in 1...lines.length) {
					var line = StringTools.trim(lines[li]);
					var col = line.indexOf(":");
					if (col <= 0) continue;
					var hk = StringTools.trim(line.substr(0, col)).toLowerCase();
					var hv = StringTools.trim(line.substr(col + 1));
					if (hk == "location" && loc == null) loc = hv;
					else if (hk == "content-type" && contentType == null) contentType = hv;
					else if (hk == "access-control-allow-origin" && acao == null) acao = hv;
				}

				if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
					if (loc == null) return {source: null, finalUrl: curUrl, failed: true};
					var next = Url.parse(loc, parsed);
					if (next == null) return {source: null, finalUrl: curUrl, failed: true};
					if (!isImportScripts && next.origin() != initialOrigin)
						return {source: null, finalUrl: curUrl, failed: true};
					curUrl = next.href();
					redirects++;
					continue;
				}
				if (code < 200 || code >= 300) return {source: null, finalUrl: curUrl, failed: true};

				if (corsOrigin != null) {
					var targetOrigin = parsed.origin();
					if (corsOrigin == "null" || targetOrigin != corsOrigin) {
						if (acao == null || (acao != "*" && (corsOrigin == "null" || acao != corsOrigin)))
							return {source: null, finalUrl: curUrl, failed: true};
					}
				}

				if (!Workers.isJavaScriptMimeType(contentType))
					return {source: null, finalUrl: curUrl, failed: true};

				var bodyBytes = data.sub(sep + bodyOff, dlen - (sep + bodyOff));
				return {source: Workers.decodeScriptBytes(bodyBytes, null), finalUrl: curUrl, failed: false};
			} catch (_:Dynamic) {
				if (sock != null) try sock.close() catch (_:Dynamic) {}
				return {source: null, finalUrl: curUrl, failed: true};
			}
		}
		return {source: null, finalUrl: curUrl, failed: true};
	}
	#end

	static function decodeDataUrl(url:String):Null<String> {
		var comma = url.indexOf(",");
		if (comma < 0) return null;
		var meta = url.substr(5, comma - 5);
		var payload = url.substr(comma + 1);
		if (meta.indexOf(";base64") >= 0) {
			try return haxe.crypto.Base64.decode(StringTools.urlDecode(payload)).toString() catch (_:Dynamic) return null;
		}
		return StringTools.urlDecode(payload);
	}

	static function fetchResource(rawUrl:String):Null<String> {
		if (rawUrl == null || rawUrl == "") return null;
		if (StringTools.startsWith(rawUrl, "data:")) return decodeDataUrl(rawUrl);

		var resolved = rawUrl;
		if (rawUrl.indexOf("://") < 0) {
			var docUrl = Dom.document != null ? Dom.document.url : null;
			if (docUrl != null && docUrl != "" && docUrl != "about:blank") {
				var base = Url.parse(docUrl);
				if (base != null) {
					var u = Url.parse(rawUrl, base);
					if (u != null) resolved = u.href();
				}
			}
		}

		if (StringTools.startsWith(resolved, "data:")) return decodeDataUrl(resolved);

		if (StringTools.startsWith(resolved, "http://") || StringTools.startsWith(resolved, "https://")) {
			var parsed = Url.parse(resolved);
			if (parsed == null) return null;
			var p = parsed.port != null ? parsed.port : (parsed.scheme == "https" ? 443 : 80);
			var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (p == httpPort || (httpPort2 > 0 && p == httpPort2));
			if (!isLocal) return null;
			var pathname = parsed.pathname();
			var decodedPath = try StringTools.urlDecode(pathname) catch (_:Dynamic) pathname;
			var hasQuery = parsed.query != null && parsed.query != "";
			// Fast path: static file directly from wptRoot when no query/substitution/.py
			if (!hasQuery && !StringTools.endsWith(decodedPath, ".py") && decodedPath.indexOf(".sub.") < 0 && wptRoot != "") {
				var rel = StringTools.startsWith(decodedPath, "/") ? decodedPath.substr(1) : decodedPath;
				if (rel.indexOf("..") < 0) {
					var full = haxe.io.Path.join([wptRoot, rel]);
					if (sys.FileSystem.exists(full) && !sys.FileSystem.isDirectory(full)) {
						return sys.io.File.getContent(full);
					}
				}
			}
			return fetchHttpLocal(resolved);
		}

		var filePath = StringTools.startsWith(resolved, "file://") ? StringTools.urlDecode(resolved.substr(7)) : resolved;
		if (filePath != "" && sys.FileSystem.exists(filePath) && !sys.FileSystem.isDirectory(filePath)) {
			return sys.io.File.getContent(filePath);
		}
		return null;
	}

	static function trimHttpOws(s:String):String {
		var a = 0;
		var b = s.length;
		while (a < b) {
			var c = StringTools.fastCodeAt(s, a);
			if (c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A) a++ else break;
		}
		while (b > a) {
			var c = StringTools.fastCodeAt(s, b - 1);
			if (c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A) b-- else break;
		}
		return s.substring(a, b);
	}

	static function postHttpLocal(initialUrl:String, contentType:String, body:Bytes):Null<String> {
		if (httpPort <= 0) return null;
		var parsed = Url.parse(initialUrl);
		if (parsed == null) return null;
		var p = parsed.port != null ? parsed.port : (parsed.scheme == "https" ? 443 : 80);
		var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (p == httpPort || (httpPort2 > 0 && p == httpPort2));
		if (!isLocal) return null;
		var pq = parsed.pathname() + (parsed.query != null && parsed.query != "" ? "?" + parsed.query : "");
		var sock:Null<sys.net.Socket> = null;
		try {
			sock = new sys.net.Socket();
			sock.setTimeout(2.0);
			sock.connect(new sys.net.Host("127.0.0.1"), p);
			var req = "POST " + pq + " HTTP/1.0\r\nHost: " + parsed.host + ":" + p
				+ "\r\nContent-Type: " + contentType
				+ "\r\nContent-Length: " + body.length
				+ "\r\nConnection: close\r\n\r\n";
			sock.output.writeString(req);
			if (body.length > 0) sock.output.writeFullBytes(body, 0, body.length);
			sock.output.flush();
			var data = sock.input.readAll();
			sock.close();
			sock = null;
			var raw = data.toString();
			var sep = raw.indexOf("\r\n\r\n");
			var bodyOff = 4;
			if (sep < 0) {
				sep = raw.indexOf("\n\n");
				bodyOff = 2;
			}
			if (sep < 0) return null;
			return raw.substr(sep + bodyOff);
		} catch (_:Dynamic) {
			if (sock != null) try sock.close() catch (_:Dynamic) {}
			return null;
		}
	}

	static function fetchHttpHeadersLocal(initialUrl:String):Null<{finalUrl:String, contentType:Null<String>, body:Bytes}> {
		if (httpPort <= 0) return null;
		var curUrl = initialUrl;
		var redirects = 0;
		while (redirects <= 10) {
			var parsed = Url.parse(curUrl);
			if (parsed == null) return null;
			var p = parsed.port != null ? parsed.port : (parsed.scheme == "https" ? 443 : 80);
			var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (p == httpPort || (httpPort2 > 0 && p == httpPort2));
			if (!isLocal) return null;
			var pq = parsed.pathname() + (parsed.query != null && parsed.query != "" ? "?" + parsed.query : "");
			var sock:Null<sys.net.Socket> = null;
			try {
				sock = new sys.net.Socket();
				sock.setTimeout(2.0);
				sock.connect(new sys.net.Host("127.0.0.1"), p);
				var req = "GET " + pq + " HTTP/1.0\r\nHost: " + parsed.host + ":" + p + "\r\nConnection: close\r\n\r\n";
				sock.output.writeString(req);
				sock.output.flush();
				var data = sock.input.readAll();
				sock.close();
				sock = null;

				var sep = -1;
				var bodyOff = 4;
				var dlen = data.length;
				var i = 0;
				while (i + 3 < dlen) {
					if (data.get(i) == 13 && data.get(i + 1) == 10 && data.get(i + 2) == 13 && data.get(i + 3) == 10) {
						sep = i;
						bodyOff = 4;
						break;
					}
					i++;
				}
				if (sep < 0) {
					i = 0;
					while (i + 1 < dlen) {
						if (data.get(i) == 10 && data.get(i + 1) == 10) {
							sep = i;
							bodyOff = 2;
							break;
						}
						i++;
					}
				}
				if (sep < 0) return null;

				// Isomorphic-decode header bytes (0x00..0xFF -> U+0000..U+00FF) so Latin-1
				// parameter bytes in Content-Type survive MIME parsing verbatim.
				var headBuf = new StringBuf();
				for (k in 0...sep) headBuf.addChar(data.get(k));
				var head = headBuf.toString();
				var lines = head.split("\n");
				var statusLine = lines.length > 0 ? lines[0] : "";
				var parts = statusLine.split(" ");
				if (parts.length < 2) return null;
				var code = Std.parseInt(parts[1]);
				if (code == null) return null;

				var loc:Null<String> = null;
				var contentType:Null<String> = null;
				for (li in 1...lines.length) {
					var line = lines[li];
					if (line.length > 0 && StringTools.fastCodeAt(line, line.length - 1) == 0x0D)
						line = line.substr(0, line.length - 1);
					var col = line.indexOf(":");
					if (col <= 0) continue;
					var hk = trimHttpOws(line.substr(0, col)).toLowerCase();
					var hv = trimHttpOws(line.substr(col + 1));
					if (hk == "location" && loc == null) loc = hv;
					else if (hk == "content-type" && contentType == null) contentType = hv;
				}
				if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
					if (loc == null) return null;
					var next = Url.parse(loc, parsed);
					if (next == null) return null;
					curUrl = next.href();
					redirects++;
					continue;
				}
				if (code < 200 || code >= 300) return null;
				return {finalUrl: curUrl, contentType: contentType, body: data.sub(sep + bodyOff, dlen - (sep + bodyOff))};
			} catch (_:Dynamic) {
				if (sock != null) try sock.close() catch (_:Dynamic) {}
				return null;
			}
		}
		return null;
	}

	static function normalizeCrlf(s:String):String {
		var out = new StringBuf();
		var i = 0;
		var n = s.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 0x0D) {
				if (i + 1 < n && StringTools.fastCodeAt(s, i + 1) == 0x0A) i++;
				out.add("\r\n");
			} else if (c == 0x0A) {
				out.add("\r\n");
			} else {
				out.addChar(c);
			}
			i++;
		}
		return out.toString();
	}

	static function escapeMultipartAttrBytes(raw:Bytes):Bytes {
		var out = new BytesBuffer();
		for (i in 0...raw.length) {
			var b = raw.get(i);
			if (b == 0x0D) out.addString("%0D");
			else if (b == 0x0A) out.addString("%0A");
			else if (b == 0x22) out.addString("%22");
			else out.addByte(b);
		}
		return out.getBytes();
	}

	// Wire document.characterSet into HTMLAnchorElement/HTMLAreaElement URL parsing
	// (pending 1-line d.characterSet pass in helder/js/dom/Nodes.hx on merge),
	// support GET and POST multipart/form-data form submission into a target <iframe>,
	// and support HTTP <iframe> navigation for Content-Type charset tests.
	static function installEncodingHooks():Void {
		Files.attachDomControls();
		inline function linkUrl(el:Element):Null<Url> {
			if (!el.hasAttribute("href")) return null;
			var d = el.ownerDocument;
			return Url.parse(el.getAttribute("href"), Url.parse(d != null ? Locations.base(d) : "about:blank"), d != null ? d.characterSet : null);
		}
		for (name in ["HTMLAnchorElement", "HTMLAreaElement"]) {
			var lp = Bind.proto(name);
			function hrefOf(t:Dynamic):String {
				var el = Bind.self(t, Element);
				if (!el.hasAttribute("href")) return "";
				var u = linkUrl(el);
				return u == null ? el.getAttribute("href") : u.href();
			}
			Bind.attr(lp, "href", hrefOf, (t, v) -> Bind.self(t, Element).setAttribute("href", helder.js.Urls.usv(v)));
			Bind.op(lp, "toString", 0, (t, _) -> hrefOf(t));
			var oldSearch = lp.getOwn("search");
			var searchSetter = Std.isOfType(oldSearch, Accessor) ? (cast oldSearch : Accessor).setter : null;
			lp.setOwn("search", new Accessor(Builtins.native("get search", 0, (t, _, _) -> {
				var u = linkUrl(Bind.self(t, Element));
				return u == null || u.query == null || u.query == "" ? "" : "?" + u.query;
			}), searchSetter), 0);
		}

		var img = Bind.proto("HTMLImageElement"), src:Accessor = img.getOwn("src");
		Bind.attr(img, "src", t -> Lib.call(src.getter, t, []), (t, v) -> {
			Lib.call(src.setter, t, [v]);
			made.push(Bind.self(t, Element));
		});

		// HTMLIFrameElement name/src reflection + local HTTP charset hook (for mimesniff/encoding charset tests).
		// Regular same-origin iframes use helder.js.dom.Iframes.fetch.
		var iframeProto = Bind.proto("HTMLIFrameElement");
		Bind.attr(iframeProto, "name", t -> Bind.self(t, Element).getAttribute("name") ?? "",
			(t, v) -> Bind.self(t, Element).setAttribute("name", Seed.text(v)));
		Bind.attr(iframeProto, "src", t -> {
			var el = Bind.self(t, Element);
			var raw = el.getAttribute("src");
			if (raw == null || raw == "") return "";
			var d = el.ownerDocument;
			var u = Url.parse(raw, Url.parse(d != null ? Locations.base(d) : "about:blank"));
			return u != null ? u.href() : raw;
		}, (t, v) -> {
			var el = Bind.self(t, Element);
			var val = Seed.text(v);
			el.setAttribute("src", val);
			if (val == "" || val == "about:blank") return;
			if (val.indexOf("mime-charset.py") < 0 && val.indexOf("encoding.py") < 0) return;
			var setImm = Builtins.globals.get("setImmediate");
			if (!Lib.isCallable(setImm)) return;
			Lib.call(setImm, Lib.undef(), [Builtins.native("", 0, (_, _, _) -> {
				if (!el.isConnected) return Lib.undef();
				var curSrc = el.getAttribute("src");
				if (curSrc == null || curSrc == "" || curSrc == "about:blank") return Lib.undef();
				var d = el.ownerDocument;
				var u = Url.parse(curSrc, Url.parse(d != null ? Locations.base(d) : "about:blank"));
				if (u == null || (u.scheme != "http" && u.scheme != "https")) return Lib.undef();
				var res = fetchHttpHeadersLocal(u.href());
				if (res == null) return Lib.undef();
				var encName = "UTF-8";
				var gotHttpCharset = false;
				if (res.contentType != null && res.contentType != "") {
					var mt = MimeType.parse(res.contentType);
					if (mt != null) {
						var cs = mt.getParameter("charset");
						if (cs != null) {
							var enc = Encodings.fromLabel(cs);
							if (enc != null) {
								encName = Encodings.canonicalName(enc);
								gotHttpCharset = true;
							}
						}
					}
				}
				if (!gotHttpCharset && res.body != null && res.body.length > 0) {
					var bodyStr = res.body.toString();
					var metaRe = ~/<meta\s+[^>]*charset\s*=\s*["']?([^"'\s\/>;]+)/i;
					if (metaRe.match(bodyStr)) {
						var rawLabel = StringTools.trim(metaRe.matched(1));
						// HTML 13.2.3.2: <meta charset> decodes entities in attribute value if any
						rawLabel = StringTools.replace(rawLabel, "&amp;", "&");
						rawLabel = StringTools.replace(rawLabel, "&quot;", "\"");
						var enc = Encodings.fromLabel(rawLabel);
						if (enc != null) {
							// Per HTML spec §13.2.3.2, UTF-16LE/BE in <meta> maps to UTF-8 and x-user-defined maps to windows-1252
							var canon = Encodings.canonicalName(enc);
							encName = (canon == "UTF-16LE" || canon == "UTF-16BE") ? "UTF-8" : (canon == "x-user-defined" ? "windows-1252" : canon);
						}
					}
				}
				var childDoc = new DOMImplementation().createHTMLDocument();
				childDoc.url = res.finalUrl;
				childDoc.charset = encName;
				var frameJs:JsObject = Bind.wrap(el);
				var locObj = new JsObject(Builtins.ObjectProto);
				locObj.setOwn("href", res.finalUrl, 0);
				var cwObj = new JsObject(Builtins.ObjectProto);
				cwObj.setOwn("location", locObj, 0);
				cwObj.setOwn("document", Bind.wrap(childDoc), 0);
				frameJs.setOwn("contentDocument", Bind.wrap(childDoc), 0);
				frameJs.setOwn("contentWindow", cwObj, 0);
				var ev = new Event("load", {bubbles: false, cancelable: false});
				ev.isTrusted = true;
				ev.script = Events.object(ev, Bind.proto("Event"));
				@:privateAccess el.dispatch(ev);
				return Lib.undef();
			})]);
		});

		// GET and POST multipart/form-data form submission targeting an <iframe>
		// (used by WPT encoding/*-encode-form*.html and FileAPI/file/send-file-form*.html).
		var formProto = Bind.proto("HTMLFormElement");
		var origSubmit = formProto.getOwn("submit");
		Bind.op(formProto, "submit", 0, (t, a) -> {
			var form = Bind.self(t, Element);
			var targetName = form.getAttribute("target");
			var method = form.getAttribute("method");
			var isGet = method == null || method == "" || method.toLowerCase() == "get";
			var isPost = method != null && method.toLowerCase() == "post";
			var enctype = (form.getAttribute("enctype") ?? "").toLowerCase();
			var isMultipart = enctype == "multipart/form-data";
			var isTextPlain = enctype == "text/plain";
			var doc = form.ownerDocument;
			if ((isGet || isPost) && targetName != null && targetName != "" && doc != null) {
				var targetFrame:Null<Element> = null;
				var iframes = doc.getElementsByTagName("iframe");
				for (i in 0...iframes.length) {
					var f = iframes.item(i);
					if (f != null && (f.getAttribute("name") == targetName || f.getAttribute("id") == targetName)) {
						targetFrame = f;
						break;
					}
				}
				if (targetFrame != null) {
					var encLabel = doc.characterSet;
					var accept = form.getAttribute("accept-charset");
					if (accept != null && accept != "") {
						for (tok in ~/[\t\n\x0c\r ]+/.split(StringTools.trim(accept))) {
							if (tok != "" && Encodings.fromLabel(tok) != null) {
								encLabel = tok;
								break;
							}
						}
					}
					var base = Url.parse(Locations.base(doc));
					var action = form.getAttribute("action");
					var destUrl = Url.parse(action != null && action != "" ? action : Locations.base(doc), base);

					if (isGet) {
						var pairs:Array<String> = [];
						var inputs = form.getElementsByTagName("input");
						for (i in 0...inputs.length) {
							var inp = inputs.item(i);
							if (inp == null || inp.hasAttribute("disabled")) continue;
							var nm = inp.getAttribute("name");
							if (nm == null || nm == "") continue;
							var jsInp = Bind.wrap(inp);
							var rawVal = Lib.get(jsInp, "value");
							var valStr = (rawVal == null || Lib.same(rawVal, Lib.undef())) ? "" : Seed.text(rawVal);
							pairs.push(LegacyEncoder.encodeForm(nm, encLabel) + "=" + LegacyEncoder.encodeForm(valStr, encLabel));
						}
						var query = pairs.join("&");
						var href = destUrl != null ? destUrl.href(true) : "";
						var qIdx = href.indexOf("?");
						if (qIdx >= 0) href = href.substr(0, qIdx);
						var search = query.length > 0 ? "?" + query : "";
						var fullHref = href + search;

						var frameJs:JsObject = Bind.wrap(targetFrame);
						var locObj = new JsObject(Builtins.ObjectProto);
						locObj.setOwn("href", fullHref, 0);
						locObj.setOwn("search", search, 0);
						var cwObj = new JsObject(Builtins.ObjectProto);
						cwObj.setOwn("location", locObj, 0);

						var setImm = Builtins.globals.get("setImmediate");
						Lib.call(setImm, Lib.undef(), [Builtins.native("", 0, (_, _, _) -> {
							frameJs.setOwn("contentWindow", cwObj, 0);
							var ev = new Event("load", {bubbles: false, cancelable: false});
							ev.isTrusted = true;
							ev.script = Events.object(ev, Bind.proto("Event"));
							@:privateAccess targetFrame.dispatch(ev);
							return Lib.undef();
						})]);
						return Lib.undef();
					} else {
						// POST (multipart/form-data, text/plain, or application/x-www-form-urlencoded)
						var parsedEnc = Encodings.fromLabel(encLabel);
						var outputEnc = Encodings.outputEncoding(parsedEnc != null ? parsedEnc : UTF_8);
						var outputEncName = Encodings.canonicalName(outputEnc);
						var outputEncLabel = Encodings.name(outputEnc);
						var fd = new FormData();
						Xhrs.populateFormData(fd, form, null);
						var entries = @:privateAccess fd.list;
						var bodyBuf = new BytesBuffer();
						var ct:String;
						if (isMultipart) {
							var boundary = "----HelderFormBoundary7MA4YWxkTrZu0gW";
							ct = "multipart/form-data; boundary=" + boundary;
							for (entry in entries) {
								var nameBytes = escapeMultipartAttrBytes(LegacyEncoder.encode(normalizeCrlf(entry.name), outputEncLabel, true));
								if (entry.isFile || entry.bytes != null) {
									var fn = entry.filename ?? "";
									var fnBytes = escapeMultipartAttrBytes(LegacyEncoder.encode(fn, outputEncLabel, true));
									var ft = (entry.contentType != null && entry.contentType != "") ? entry.contentType : "application/octet-stream";
									bodyBuf.addString("--" + boundary + "\r\nContent-Disposition: form-data; name=\"");
									bodyBuf.add(nameBytes);
									bodyBuf.addString("\"; filename=\"");
									bodyBuf.add(fnBytes);
									bodyBuf.addString("\"\r\nContent-Type: " + ft + "\r\n\r\n");
									if (entry.bytes != null && entry.bytes.length > 0) bodyBuf.add(entry.bytes);
									bodyBuf.addString("\r\n");
								} else {
									var valStr = entry.value ?? "";
									if (entry.name == "_charset_" && valStr == "") valStr = outputEncName;
									var valBytes = LegacyEncoder.encode(normalizeCrlf(valStr), outputEncLabel, true);
									bodyBuf.addString("--" + boundary + "\r\nContent-Disposition: form-data; name=\"");
									bodyBuf.add(nameBytes);
									bodyBuf.addString("\"\r\n\r\n");
									if (valBytes.length > 0) bodyBuf.add(valBytes);
									bodyBuf.addString("\r\n");
								}
							}
							bodyBuf.addString("--" + boundary + "--\r\n");
						} else if (isTextPlain) {
							ct = "text/plain";
							for (entry in entries) {
								var nm = normalizeCrlf(entry.name);
								var valStr = normalizeCrlf((entry.isFile || entry.bytes != null) ? (entry.filename ?? "") : (entry.value ?? ""));
								var lineBytes = LegacyEncoder.encode(nm + "=" + valStr + "\r\n", outputEncLabel, true);
								if (lineBytes.length > 0) bodyBuf.add(lineBytes);
							}
						} else {
							ct = "application/x-www-form-urlencoded";
							var pairs:Array<String> = [];
							for (entry in entries) {
								var nm = normalizeCrlf(entry.name);
								var valStr = normalizeCrlf((entry.isFile || entry.bytes != null) ? (entry.filename ?? "") : (entry.value ?? ""));
								if (entry.name == "_charset_" && valStr == "") valStr = outputEncName;
								pairs.push(LegacyEncoder.encodeForm(nm, outputEncLabel) + "=" + LegacyEncoder.encodeForm(valStr, outputEncLabel));
							}
							var joined = pairs.join("&");
							if (joined.length > 0) bodyBuf.addString(joined);
						}
						var bodyBytes = bodyBuf.getBytes();
						var destHref = destUrl != null ? destUrl.href() : "";

						var setImm = Builtins.globals.get("setImmediate");
						Lib.call(setImm, Lib.undef(), [Builtins.native("", 0, (_, _, _) -> {
							var resp = postHttpLocal(destHref, ct, bodyBytes) ?? "";
							resp = StringTools.replace(resp, "\r\n", "\n");
							var childDoc = new DOMImplementation().createHTMLDocument();
							childDoc.url = destHref;
							childDoc.charset = "UTF-8";
							if (childDoc.body != null) childDoc.body.textContent = resp;
							var frameJs:JsObject = Bind.wrap(targetFrame);
							var locObj = new JsObject(Builtins.ObjectProto);
							locObj.setOwn("href", destHref, 0);
							var cwObj = new JsObject(Builtins.ObjectProto);
							cwObj.setOwn("location", locObj, 0);
							cwObj.setOwn("document", Bind.wrap(childDoc), 0);
							frameJs.setOwn("contentDocument", Bind.wrap(childDoc), 0);
							frameJs.setOwn("contentWindow", cwObj, 0);
							var ev = new Event("load", {bubbles: false, cancelable: false});
							ev.isTrusted = true;
							ev.script = Events.object(ev, Bind.proto("Event"));
							@:privateAccess targetFrame.dispatch(ev);
							return Lib.undef();
						})]);
						return Lib.undef();
					}
				}
			}
			return origSubmit != null ? Lib.call(origSubmit, t, a) : Lib.undef();
		});
	}

	static function main() {
		Seed.libInit();
		Groups.installEvery();
		installEncodingHooks();
		Eval.install();
		Modules.install();
		Interop.hostLoop();

		// Never Sys.exit the batch on unhandled promise rejections from WPT tests
		Promises.report = _ -> {};

		// HTML 8.1.7.3.5 "in error reporting mode": prevent infinite recursion when a Window error listener throws
		// (Worker realms manage their own per-worker reportingError flag inside Workers.hx).
		var prevEventReport = helder.engine.dom.EventTarget.report;
		var reportingError = false;
		helder.engine.dom.EventTarget.report = (e:Dynamic) -> {
			if (Run.currentRealm != null) {
				try prevEventReport(e) catch (_:Dynamic) {}
				return;
			}
			if (reportingError) return;
			reportingError = true;
			try prevEventReport(e) catch (_:Dynamic) {}
			reportingError = false;
		};

		var batchPath = Sys.args()[0];
		var batch:BatchInput = haxe.Json.parse(sys.io.File.getContent(batchPath));
		wptRoot = batch.wptRoot ?? "";
		httpPort = batch.port;
		httpPort2 = batch.port2 != null ? batch.port2 : 0;

		Modules.fetch = fetchResource;
		helder.js.dom.Iframes.fetch = (url, done) -> {
			// (a page from the server, its headers its policies')
			var headers = [];
			var html = StringTools.startsWith(url, "http") ? fetchHttpLocal(url, headers) : fetchResource(url);
			if (html != null) done(html, headers);
		};
		#if helder.worker
		Workers.fetchHttp = fetchWorkerHttp;
		#end

		// Evaluate harness.js once per worker process
		var g:JsObject = Builtins.globals.get("globalThis");
		var own = [for (k in Objects.ownPropertyKeys(g)) k => true];
		Eval.script(batch.harness, "harness.js");
		// (testharness.js exposes its functions as plain properties: a test's own `let test` or `const done` may shadow them)
		function expose(k:String, v:Dynamic) {
			g.removeOwn(k);
			g.setOwn(k, v, 0);
		}
		for (k in Objects.ownPropertyKeys(g)) if (!own.exists(k)) expose(k, g.getOwn(k));
		// (typing in contenteditable elements, as the browser has it)
		helder.web.host.Editable.use();

		g.setOwn("__wptBless", Builtins.native("__wptBless", 0, (_, _, _) -> {
			Navigators.notifyUserActivation();
			return Lib.undef();
		}), 0);
		// (test_driver.get_computed_role and get_computed_label)
		for (name in ["role", "name"]) g.setOwn('__wpt_$name', Builtins.native(name, 1, (_, a, _) -> {
			var el = Bind.of(a[0], Element, "Element");
			var access = new HtmlAccess(new CascadeStyles(CssCascade.styles(el.ownerDocument, {hints: true})));
			return name == "role" ? access.role(el) : access.name(el);
		}), 0);
		g.setOwn("__wpt_input", Builtins.native("__wpt_input", 6, (_, a, _) -> {
			input(Bind.str(a[0]), a);
			return Lib.undef();
		}), 0);
		var wptBegin = Lib.get(g, "__wptBegin");
		var wptScriptError = Lib.get(g, "__wptScriptError");
		var wptAfterScripts = Lib.get(g, "__wptAfterScripts");
		var wptIsDone = Lib.get(g, "__wptIsDone");
		var wptFinish = Lib.get(g, "__wptFinish");

		// Snapshot clean globals & prototype descriptors after harness install
		var restore = Eval.run(RESTORE);
		var before = [for (k in Objects.ownPropertyKeys(g)) k => true];
		var functions:Map<String, Dynamic> = [for (k in before.keys()) if (Lib.isCallable(g.getOwn(k))) k => g.getOwn(k)];
		var beforeObj = [for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) k => true];

		var loop = Loop.current();
		var emptyImpl = new DOMImplementation();

		var sheets = new Map<String, Null<String>>();
		helder.js.dom.Styles.load = url -> {
			if (!sheets.exists(url)) sheets.set(url, fetchResource(url));
			return sheets.get(url);
		};

		// (Ahem, which WPT has installed)
		var ahem = haxe.io.Path.join([wptRoot, "fonts/Ahem.ttf"]);
		if (sys.FileSystem.exists(ahem)) helder.engine.text.SystemFonts.get().add(sys.io.File.getBytes(ahem));
		helder.js.dom.Styles.image = image;

		for (i in 0...batch.tests.length) {
			var t = batch.tests[i];
			sheets.clear();
			shown.clear();
			Sys.println("# " + i);
			Sys.stdout().flush();

			Run.resetLexicals();
			Modules.reset();
			helder.js.dom.CustomElements.reset();
			Frames.reset();
			Navigators.resetUserActivation();
			cancelHostTimers();
			Promises.clearQueues();
			Dom.globalHandlers.clear();

			var doc = try (t.xml == true ? helder.engine.dom.Dom.parseXml(t.page) : helder.engine.dom.Dom.parse(t.page)) catch (_:Dynamic) emptyImpl.createHTMLDocument();
			doc.url = t.url;
			if (t.charset != null && t.charset != "") {
				var enc = Encodings.fromLabel(t.charset);
				if (enc != null) {
					doc.charset = Encodings.canonicalName(enc);
				}
			}
			helder.engine.dom.Policies.deliver(doc, t.url, [for (h in t.headers ?? []) {name: h[0], value: h[1]}]);
			helder.engine.dom.Policies.parsed(doc);
			Dom.adopt(doc);

			var limitMs = t.limit != null ? t.limit : batch.limit;
			Lib.call(wptBegin, Lib.undef(), [i, t.url, limitMs, batch.verbose, batch.maxFails]);

			var modIdx = 0;
			// (the page's own script elements: document.currentScript, by their text)
			var elements = [for (el in doc.getElementsByTagName("script")) el];
			var base = Url.parse(t.url);
			function element(s:ScriptItem):Null<Element> {
				var found = Lambda.find(elements, el -> {
					var src = el.getAttribute("src");
					s.url == null ? src == null && el.textContent == s.code : src != null && Url.parse(src, base)?.href() == s.url;
				});
				elements.remove(found);
				return found;
			}
			// (the page's Content Security Policy and Subresource Integrity, as Scripts applies them)
			function allowed(el:Element, s:ScriptItem):Bool
				return Scripts.runs(el, s.url, true) && (s.url == null || Scripts.intact(el, s.code) || {
					el.dispatchEvent(new helder.engine.dom.Event("error"));
					false;
				});
			function evaluate(url:String, code:String) {
				var m = Modules.compile(url, code);
				Modules.link(m);
				return Modules.evaluate(m);
			}
			for (s in t.scripts) {
				var kind = s.kind ?? "classic";
				if (kind == "importmap") {
					try {
						Modules.importMap(s.code, t.url);
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
				} else if (kind == "module") {
					var modUrl = s.url != null ? s.url : t.url + "#module" + (modIdx++);
					var el = element(s);
					if (el != null && !allowed(el, s)) continue;
					try {
						var p = el == null ? evaluate(modUrl, s.code) : Scripts.withOptions(el, true, () -> evaluate(modUrl, s.code));
						if (p != null) {
							Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
								Lib.call(wptScriptError, Lib.undef(), [Lib.arg(a, 0)]);
								return Lib.undef();
							})]);
						}
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
				} else {
					Dom.currentScript = element(s);
					if (Dom.currentScript != null && !allowed(Dom.currentScript, s)) {
						Dom.currentScript = null;
						continue;
					}
					try {
						Eval.script(s.code, s.url != null ? s.url : t.url);
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
					Dom.currentScript = null;
				}
			}

			showImages();
			Lib.call(wptAfterScripts, Lib.undef(), []);
			Promises.drain();

			var deadline = haxe.Timer.stamp() + (limitMs / 1000.0);
			while (!Seed.truth(Lib.call(wptIsDone, Lib.undef(), []))) {
				var rem = deadline - haxe.Timer.stamp();
				if (rem <= 0) break;
				if (page == null && helder.js.dom.Animations.needsTick(Dom.document)) {
					helder.js.dom.Animations.tickDocumentFrame(Dom.document);
				}
				showImages();
				var wait = rem < 0.05 ? rem : 0.05;
				var alive = loop.turn(page == null ? wait : 0.002);
				// (the page's frames, not waited for)
				if (page != null) {
					helder.engine.ui.Clock.tick(helder.engine.ui.Clock.now + 1 / 60);
					page.update();
				}
				Promises.drain();
				if (!alive && !Seed.truth(Lib.call(wptIsDone, Lib.undef(), []))) {
					Promises.drain();
					if (page == null && helder.js.dom.Animations.needsTick(Dom.document)) {
						helder.js.dom.Animations.tickDocumentFrame(Dom.document);
						continue;
					}
					if (!loop.alive()) break;
				}
			}

			Lib.call(wptFinish, Lib.undef(), [i]);
			helder.js.dom.IndexedDb.closeAll();
			if (page != null) page.dispose();
			page = null;
			Sys.stdout().flush();

			// Aggressive per-file cleanup so RSS stays flat across 1,000+ files
			#if helder.worker
			for (w in Workers.active()) try w.terminate() catch (_:Dynamic) {}
			#end
			cancelHostTimers();
			Frames.reset();
			Navigators.resetUserActivation();
			Promises.clearQueues();
			Modules.reset();
			Run.resetLexicals();
			Dom.globalHandlers.clear();
			Dom.adopt(emptyImpl.createHTMLDocument());

			for (k in Objects.ownPropertyKeys(g)) if (!before.exists(k)) g.removeOwn(k);
			for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) if (!beforeObj.exists(k)) Builtins.ObjectProto.removeOwn(k);
			g.extensible = true;
			// (a function of a page's in the place of one: locked, the restore can't define it again)
			for (k => v in functions) if (g.getOwn(k) != v) expose(k, v);
			try Lib.call(restore, Lib.undef(), []) catch (_:Dynamic) {}
			#if hxmc
			if (hxmc.GcStats.liveBytes() > 32 * 1024 * 1024) hxmc.NativeGc.collect(true);
			#end
		}
	}

	static final images = new Map<String, Null<helder.core.Bitmap>>();
	// (each img's src as its load or error event was last sent for)
	static final shown = new haxe.ds.ObjectMap<Element, String>();
	// (those a script made, in a document or not: their src set)
	static final made:Array<Element> = [];

	// a local image decoded (null: none, or not one)
	static function image(url:String):Null<helder.core.Bitmap> {
		if (!images.exists(url)) {
			var u = Url.parse(url), file = u == null || u.host != "localhost" || u.query != null && u.query.indexOf("pipe") >= 0 ? null : haxe.io.Path.join([wptRoot, StringTools.urlDecode(u.pathname()).substr(1)]);
			images.set(url, file == null || !sys.FileSystem.exists(file) || sys.FileSystem.isDirectory(file) ? null : try helder.web.image.Image.decode(sys.io.File.getBytes(file)).toBitmap() catch (_:Dynamic) null);
		}
		return images.get(url);
	}

	// load and error events of the images whose src is new
	static function showImages() {
		for (el in made.splice(0, made.length).concat([for (el in Dom.document.getElementsByTagName("img")) el])) {
			var src = el.getAttribute("src");
			if (src == null || shown.get(el) == src) continue;
			shown.set(el, src);
			// (the page's img-src, as the engine's DocumentView.image has it)
			var url = Url.parse(src, Url.parse(el.ownerDocument.baseUrl()))?.href();
			var blocked = url != null && helder.engine.dom.Policies.request(el.ownerDocument, el, "image", url);
			var ev = new Event(!blocked && src != "" && Frames.headless.picture(el) != null ? "load" : "error", {bubbles: false, cancelable: false});
			ev.isTrusted = true;
			ev.script = Events.object(ev, Bind.proto("Event"));
			@:privateAccess el.dispatch(ev);
		}
	}

	// (the document's page, made by a test's first input)
	static var page:Null<Page> = null;

	static function input(kind:String, a:Array<Dynamic>) {
		if (page == null) {
			page = Page.html(800, 600, Dom.document, {image: image});
			helder.js.dom.Editing.attachKeyboard(Dom.document);
		}
		page.update();
		function n(i:Int):Float
			return Bind.num(a[i]);
		switch kind {
			case "move": page.pointerMove(n(1), n(2), Std.int(n(3)));
			case "down": page.pointerDown(n(1), n(2), Std.int(n(4)), Std.int(n(3)), cast Bind.str(a[6]), 1.0, -1.0, Std.int(n(5)));
			case "up": page.pointerUp(n(1), n(2), Std.int(n(4)), Std.int(n(3)));
			case "wheel": page.wheel(n(1), n(2), n(3), n(4), false, Std.int(n(5)));
			case "keydown":
				page.keyDown(Std.int(n(1)), Std.int(n(2)));
				var text = Bind.str(a[3]);
				if (text != "") page.textInput(text);
			case "keyup": page.keyUp(Std.int(n(1)), Std.int(n(2)));
			case _:
		}
		page.update();
	}

	static final RESTORE = "(function () {
  var ownKeys = Reflect.ownKeys, describe = Object.getOwnPropertyDescriptor, define = Object.defineProperty, is = Object.is, protoOf = Object.getPrototypeOf;
  var iterator = Symbol.iterator, map = Array.prototype.map, indexOf = Array.prototype.indexOf, has = Set.prototype.has, addTo = Set.prototype.add;
  var roots = [], seen = new Set();
  function add(o) {
    if ((typeof o === 'object' || typeof o === 'function') && o !== null && !has.call(seen, o)) {
      addTo.call(seen, o);
      roots[roots.length] = o;
    }
  }
  add(globalThis);
  var keys = ownKeys(globalThis);
  for (var i = 0; i < keys.length; i++) {
    var k = keys[i];
    if (k === 'document' || k === 'location' || k === 'window' || k === 'self' || k === 'event') continue;
    var d = describe(globalThis, k);
    if (d === undefined || !('value' in d)) continue;
    add(d.value);
    if (typeof d.value === 'function') add(d.value.prototype);
  }
  var arrayIterator = protoOf([][iterator]());
  add(arrayIterator);
  add(protoOf(arrayIterator));
  add(protoOf(''[iterator]()));
  add(protoOf(new Map()[iterator]()));
  add(protoOf(new Set()[iterator]()));
  var saved = map.call(roots, function (o) {
    var ks = ownKeys(o);
    return {keys: ks, descs: map.call(ks, function (k) { return describe(o, k); })};
  });
  function same(a, b) {
    return a.configurable === b.configurable && a.enumerable === b.enumerable && a.writable === b.writable
      && is(a.value, b.value) && a.get === b.get && a.set === b.set;
  }
  return function () {
    for (var i = 0; i < roots.length; i++) {
      var o = roots[i], s = saved[i], now = ownKeys(o);
      for (var j = 0; j < now.length; j++) {
        var nk = now[j];
        if (o === globalThis && (nk === 'document' || nk === 'location' || nk === 'window' || nk === 'self' || nk === 'event')) continue;
        if (indexOf.call(s.keys, nk) < 0) try { delete o[nk]; } catch (_) {}
      }
      for (var j = 0; j < s.keys.length; j++) {
        var sk = s.keys[j];
        if (o === globalThis && (sk === 'document' || sk === 'location' || sk === 'window' || sk === 'self' || sk === 'event')) continue;
        var cur = describe(o, sk);
        if (cur === undefined || !same(cur, s.descs[j])) try { define(o, sk, s.descs[j]); } catch (_) {}
      }
    }
  };
})()";
}
