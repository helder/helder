package helder.web.host;

import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.url.Url as CoreUrl;
import helder.engine.css.CssUrl;
import helder.web.async.http.Client;
import helder.web.encoding.TextDecoder;
import helder.web.net.HttpStream;
import helder.web.streams.Compression.Decompressor;

using StringTools;

typedef Loaded = {bytes:Bytes, charset:Null<String>, url:String};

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

	static function hasProxy(url:String):Bool {
		#if (hxmc.target == "wasm32-wasi")
		return true;
		#else
		var u = CoreUrl.parse(url);
		if (u == null) return false;
		var h = u.host.toLowerCase();
		if (h == "localhost" || h == "127.0.0.1" || h == "[::1]" || h == "::1") return false;
		var p = u.scheme == "https" ? (Sys.getEnv("HTTPS_PROXY") ?? Sys.getEnv("https_proxy")) : (Sys.getEnv("HTTP_PROXY") ?? Sys.getEnv("http_proxy"));
		return p != null && p.trim() != "";
		#end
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
			return {bytes: r.body, charset: parseCharset(r.header("content-type")), url: at};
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

	// Stream an HTTP(S) HTML document chunk-by-chunk (with redirects, streaming gzip/deflate/brotli
	// decompression, and stateful charset decoding), falling back cleanly to buffered load() if
	// a proxy, unsupported Content-Encoding, or transport issue requires it.
	@:coroutine public static function stream(url:String, kind:String, errors = false, ?onChunk:(text:String, url:String) -> Void):Null<Loaded> {
		if (url.startsWith("file://")) {
			var bytes = sys.io.File.getBytes(path(url));
			if (onChunk != null) {
				var text = decode(bytes, null);
				if (text.length > 0) onChunk(text, url);
			}
			return {bytes: bytes, charset: null, url: url};
		}
		if (hasProxy(url)) return loadAndEmit(url, kind, errors, onChunk);

		var at = url;
		var reqHeaders = [
			["Connection", "close"],
			["Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"],
			["Accept-Encoding", "gzip, deflate, br"]
		];
		for (_ in 0...10) {
			var u = CoreUrl.parse(at);
			if (u == null) return loadAndEmit(at, kind, errors, onChunk);
			var s = try HttpStream.get(u, reqHeaders) catch (e:CancellationException) {
				throw e;
			} catch (_:Dynamic) {
				return loadAndEmit(at, kind, errors, onChunk);
			};

			var to = s.headers.get("location");
			if (s.status >= 300 && s.status < 400 && to != null) {
				s.close();
				at = CssUrl.resolve(at, to);
				if (at.startsWith("file:")) return null;
				continue;
			}
			if (s.status >= 400 && !errors) {
				s.close();
				return null;
			}

			var enc = (s.headers.get("content-encoding") ?? "").trim().toLowerCase();
			var decomp:Null<Decompressor> = switch enc {
				case "", "identity": null;
				case "gzip", "x-gzip": new Decompressor(Gzip);
				case "deflate": new Decompressor(Deflate);
				case "br": new Decompressor(Brotli);
				case _:
					s.close();
					return loadAndEmit(at, kind, errors, onChunk);
			};

			var charset = parseCharset(s.headers.get("content-type"));
			var decoder = onChunk != null ? makeDecoder(charset) : null;
			var out = new BytesBuffer();
			var emitted = false;
			try {
				var chunk:Null<Bytes>;
				while ((chunk = s.read()) != null) {
					var plain = decomp != null ? decomp.write(chunk) : chunk;
					if (plain.length == 0) continue;
					out.addBytes(plain, 0, plain.length);
					if (onChunk != null && decoder != null) {
						var text = decoder.decode(plain, {stream: true});
						if (text.length > 0) {
							emitted = true;
							onChunk(text, at);
						}
					}
				}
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
				s.close();
			} catch (e:CancellationException) {
				s.close();
				throw e;
			} catch (_:Dynamic) {
				s.close();
				if (!emitted) return loadAndEmit(at, kind, errors, onChunk);
				return null;
			}

			var bytes = out.getBytes();
			if (s.status >= 400 && (!errors || bytes.length == 0)) return null;
			return {bytes: bytes, charset: charset, url: at};
		}
		return null;
	}

	public static function path(url:String):String {
		var p = url.substr(7).split("#")[0].split("?")[0].urlDecode();
		// (file:///C:/...)
		return ~/^\/[a-z]:/i.match(p) ? p.substr(1) : p;
	}
}
