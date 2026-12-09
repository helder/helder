package helder.web.host;

import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.engine.css.CssUrl;
import helder.web.async.http.Client;
import helder.web.csp.Csp.HeaderList;
import helder.web.encoding.TextDecoder;
import helder.web.streams.Compression.Decompressor;

using StringTools;

@:structInit
class Loaded {
	public var bytes:Bytes;
	public var charset:Null<String>;
	public var url:String;
	// (its Content Security Policy headers)
	public var csp:HeaderList = [];
}

// What a page names by URL, over HTTP or from a file
class Remote {
	public static function is(url:String):Bool
		return url.startsWith("http://") || url.startsWith("https://") || url.startsWith("file://");

	public static function decode(b:Bytes, charset:Null<String>):String {
		if (charset == null || charset == "" || charset == "utf-8") return new TextDecoder().decode(b);
		return try new TextDecoder(charset).decode(b) catch (_:Dynamic) b.toString();
	}

	static function makeDecoder(charset:Null<String>):TextDecoder {
		if (charset == null || charset == "" || charset == "utf-8") return new TextDecoder();
		return try new TextDecoder(charset) catch (_:Dynamic) new TextDecoder();
	}

	static function parseCharset(contentType:Null<String>):Null<String> {
		if (contentType == null || contentType == "") return null;
		var c = ~/charset\s*=\s*"?([^\s;"]+)/i;
		return c.match(contentType) ? c.matched(1).toLowerCase() : null;
	}

	// null: not there (a document's error page is one where errors is set)
	@:coroutine public static function load(url:String, kind:String, errors = false):Null<Loaded> {
		if (url.startsWith("file://")) return {bytes: sys.io.File.getBytes(path(url)), charset: null, url: url};
		var at = url;
		for (_ in 0...10) {
			var r = Client.request(at, {kind: kind, followRedirects: false});
			var to = r.header("location");
			if (r.status >= 300 && r.status < 400 && to != null) {
				at = CssUrl.resolve(at, to);
				// (a server never sends a page to this machine's files)
				if (at.startsWith("file:")) return null;
				continue;
			}
			if (r.status >= 400 && (!errors || r.body.length == 0)) return null;
			return {bytes: r.body, charset: parseCharset(r.header("content-type")), url: at, csp: [for (h in r.headerList) if (policy(h[0])) {name: h[0], value: h[1]}]};
		}
		return null;
	}

	@:coroutine static function loadAndEmit(url:String, kind:String, errors:Bool, onChunk:Null<(text:String, url:String) -> Void>):Null<Loaded> {
		var r = load(url, kind, errors);
		if (r != null && onChunk != null) {
			var text = decode(r.bytes, r.charset);
			if (text.length > 0) onChunk(text, r.url);
		}
		return r;
	}

	// Stream an HTTP(S) HTML document chunk-by-chunk via Client.stream() (OS HTTP/2 & HTTP/3
	// stacks on Apple/Windows/Linux, with pure-Haxe fallback), handling redirects up to 10 hops,
	// streaming gzip/deflate/brotli decompression (without double-decompressing when the OS
	// stack already decoded Content-Encoding), and stateful charset decoding.
	@:coroutine public static function stream(url:String, kind:String, errors = false, ?onChunk:(text:String, url:String) -> Void):Null<Loaded> {
		if (url.startsWith("file://")) {
			var bytes = sys.io.File.getBytes(path(url));
			if (onChunk != null) {
				var text = decode(bytes, null);
				if (text.length > 0) onChunk(text, url);
			}
			return {bytes: bytes, charset: null, url: url};
		}

		var at = url;
		var reqHeaders = [
			["Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"],
			["Accept-Encoding", "gzip, deflate, br"]
		];
		for (_ in 0...10) {
			var status = 0;
			var location:Null<String> = null;
			var skipBody = false;
			var unsupportedEncoding = false;
			var decomp:Null<Decompressor> = null;
			var charset:Null<String> = null;
			var csp:HeaderList = [];
			var decoder:Null<TextDecoder> = null;
			var out = new BytesBuffer();
			var emitted = false;

			try {
				Client.stream(at, {kind: kind, followRedirects: false, headerList: reqHeaders}, (st, headers, list, _) -> {
					status = st;
					location = headers.get("location");
					if (st >= 300 && st < 400 && location != null) {
						skipBody = true;
						return;
					}
					if (st >= 400 && !errors) {
						skipBody = true;
						return;
					}
					var enc = (headers.get("content-encoding") ?? "").trim().toLowerCase();
					decomp = switch enc {
						case "", "identity": null;
						case "gzip", "x-gzip": new Decompressor(Gzip);
						case "deflate": new Decompressor(Deflate);
						case "br": new Decompressor(Brotli);
						case _:
							unsupportedEncoding = true;
							skipBody = true;
							null;
					};
					charset = parseCharset(headers.get("content-type"));
					csp = [for (h in list) if (policy(h[0])) {name: h[0], value: h[1]}];
					// (a document with a Content Security Policy: no chunks, so nothing in it is fetched ahead of its checks)
					decoder = onChunk != null && csp.length == 0 ? makeDecoder(charset) : null;
					if (csp.length > 0) emitted = true;
				}, chunk -> {
					if (skipBody || chunk.length == 0) return;
					var plain = decomp != null ? decomp.write(chunk) : chunk;
					if (plain.length == 0) return;
					out.addBytes(plain, 0, plain.length);
					if (onChunk != null && decoder != null) {
						var text = decoder.decode(plain, {stream: true});
						if (text.length > 0) {
							emitted = true;
							onChunk(text, at);
						}
					}
				});

				if (status >= 300 && status < 400 && location != null) {
					at = CssUrl.resolve(at, location);
					// (a server never sends a page to this machine's files)
					if (at.startsWith("file:")) return null;
					continue;
				}
				if (unsupportedEncoding) return loadAndEmit(at, kind, errors, onChunk);
				if (status >= 400 && !errors) return null;

				if (decomp != null) {
					var tail = decomp.finish();
					if (tail.length > 0) {
						out.addBytes(tail, 0, tail.length);
						if (onChunk != null && decoder != null) {
							var text = decoder.decode(tail, {stream: true});
							if (text.length > 0) {
								emitted = true;
								onChunk(text, at);
							}
						}
					}
				}
				if (onChunk != null && decoder != null) {
					var flush = decoder.decode(null, {stream: false});
					if (flush.length > 0) {
						emitted = true;
						onChunk(flush, at);
					}
				}
			} catch (e:CancellationException) {
				throw e;
			} catch (_:Dynamic) {
				if (!emitted) return loadAndEmit(at, kind, errors, onChunk);
				return null;
			}

			var bytes = out.getBytes();
			if (status >= 400 && (!errors || bytes.length == 0)) return null;
			return {bytes: bytes, charset: charset, url: at, csp: csp};
		}
		return null;
	}

	static function policy(name:String):Bool {
		var n = name.toLowerCase();
		return n == "content-security-policy" || n == "content-security-policy-report-only";
	}

	public static function path(url:String):String {
		var p = url.substr(7).split("#")[0].split("?")[0].urlDecode();
		// (file:///C:/...)
		return ~/^\/[a-z]:/i.match(p) ? p.substr(1) : p;
	}
}
