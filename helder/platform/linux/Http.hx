package helder.platform.linux;

#if (target.name == "hxmc" && (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux")))
import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.*;
import helder.web.async.http.Client;
import helder.web.async.http.Client.Reply;
import helder.web.async.http.Client.RequestOptions;
import helder.web.async.http.Client.StreamReply;
import hxmc.unsafe.*;

// Client.request and Client.stream on Linux: system libcurl.so.4 loaded at run
// time via helder.app.os.Dl (zero static dependency; absent or on static musl
// builds, available() is false and Client falls back to pure-Haxe Socket/TlsSocket).
// Uses a shared CURLM multi handle driven non-blockingly on Loop.current() with
// CURL_HTTP_VERSION_2TLS for HTTP/2 multiplexing, system CA trust, and proxies.
@:hxmc.unsafe(gc)
class Http {
	static var ready = 0;
	static var multi = Ptr.nil();
	static var scratch = Ptr.nil();
	static final active:Array<CurlTask> = [];

	// (libcurl constants: ABI-stable across all libcurl.so.4 versions)
	static inline var CURL_GLOBAL_DEFAULT = 3;
	static inline var CURLOPT_WRITEDATA = 10001;
	static inline var CURLOPT_URL = 10002;
	static inline var CURLOPT_POSTFIELDS = 10015;
	static inline var CURLOPT_HTTPHEADER = 10023;
	static inline var CURLOPT_HEADERDATA = 10029;
	static inline var CURLOPT_CUSTOMREQUEST = 10036;
	static inline var CURLOPT_NOBODY = 44;
	static inline var CURLOPT_FOLLOWLOCATION = 52;
	static inline var CURLOPT_MAXREDIRS = 68;
	static inline var CURLOPT_HTTP_VERSION = 84;
	static inline var CURLOPT_NOSIGNAL = 99;
	static inline var CURLOPT_ACCEPT_ENCODING = 10102;
	static inline var CURLOPT_WRITEFUNCTION = 20011;
	static inline var CURLOPT_HEADERFUNCTION = 20079;
	static inline var CURLOPT_POSTFIELDSIZE_LARGE = 30120;
	static inline var CURLOPT_PIPEWAIT = 237;

	static inline var CURL_HTTP_VERSION_2TLS = 4;
	static inline var CURLINFO_EFFECTIVE_URL = 0x100001;
	static inline var CURLINFO_RESPONSE_CODE = 0x200002;
	static inline var CURLMSG_DONE = 1;

	// (native per-request callback buffer struct, 32 bytes)
	static inline var HDR_PTR = 0;
	static inline var HDR_LEN = 8;
	static inline var HDR_CAP = 12;
	static inline var BODY_PTR = 16;
	static inline var BODY_LEN = 24;
	static inline var BODY_CAP = 28;
	static inline var BUF_SIZE = 32;

	public static function available():Bool {
		if (ready == 0) {
			if (Curl.load("libcurl.so.4") == null) {
				Curl.curl_global_init(CURL_GLOBAL_DEFAULT);
				ready = 1;
			} else {
				ready = -1;
			}
		}
		return ready > 0;
	}

	@:coroutine public static function request(url:String, options:Null<RequestOptions>):Reply {
		var chunks = new BytesBuffer();
		var r = run(url, options, true, null, b -> chunks.add(b));
		return new Reply(r.status, r.headers, chunks.getBytes(), r.statusText, r.headerList, r.url, r.redirected);
	}

	@:coroutine public static function stream(url:String, options:Null<RequestOptions>,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		return run(url, options, false, onHead, onChunk);
	}

	@:coroutine static function run(url:String, options:Null<RequestOptions>, autoDecompress:Bool,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		if (!available()) throw new Exception('$url: libcurl.so.4 not available');
		if (multi.isNull()) {
			multi = Curl.curl_multi_init();
			if (multi.isNull()) throw new Exception('$url: curl_multi_init failed');
		}
		if (scratch.isNull()) scratch = LibC.malloc(16);

		var easy = Curl.curl_easy_init();
		if (easy.isNull()) throw new Exception('$url: curl_easy_init failed');

		var buf = LibC.malloc(BUF_SIZE);
		LibC.memset(buf, 0, BUF_SIZE);

		var follow = options?.followRedirects != false;
		var method = options?.method ?? "GET";
		var slist = Ptr.nil();
		var bodyPtr = Ptr.nil();
		var hasAcceptEncoding = false;
		var cleaned = false;
		var task:Null<CurlTask> = null;

		function cleanup() {
			if (cleaned) return;
			cleaned = true;
			if (task != null) {
				active.remove(task);
				Curl.curl_multi_remove_handle(multi, easy);
			}
			Curl.curl_easy_cleanup(easy);
			if (!slist.isNull()) Curl.curl_slist_free_all(slist);
			if (!bodyPtr.isNull()) LibC.free(bodyPtr);
			var hp = Mem.getPtr(buf, HDR_PTR);
			if (!hp.isNull()) LibC.free(hp);
			var bp = Mem.getPtr(buf, BODY_PTR);
			if (!bp.isNull()) LibC.free(bp);
			LibC.free(buf);
		}

		try {
			Arena.scoped(a -> {
				Curl.curl_easy_setopt(easy, CURLOPT_URL, a.cstring(url));
				if (method == "HEAD") {
					Curl.setoptLong(easy, CURLOPT_NOBODY, 1);
				} else if (method != "GET") {
					Curl.curl_easy_setopt(easy, CURLOPT_CUSTOMREQUEST, a.cstring(method));
				}
			});
			Curl.setoptLong(easy, CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_2TLS);
			Curl.setoptLong(easy, CURLOPT_PIPEWAIT, 1);
			Curl.setoptLong(easy, CURLOPT_NOSIGNAL, 1);
			Curl.setoptLong(easy, CURLOPT_FOLLOWLOCATION, follow ? 1 : 0);
			Curl.setoptLong(easy, CURLOPT_MAXREDIRS, 10);
			Curl.curl_easy_setopt(easy, CURLOPT_HEADERFUNCTION, Callback.addr(onHeader));
			Curl.curl_easy_setopt(easy, CURLOPT_HEADERDATA, buf);
			Curl.curl_easy_setopt(easy, CURLOPT_WRITEFUNCTION, Callback.addr(onWrite));
			Curl.curl_easy_setopt(easy, CURLOPT_WRITEDATA, buf);

			var hasContentType = false;
			if (options?.headerList != null) {
				for (pair in options.headerList) {
					var kl = pair[0].toLowerCase();
					if (kl == "content-type") hasContentType = true;
					if (kl == "accept-encoding") hasAcceptEncoding = true;
					var line = '${pair[0]}: ${pair[1]}';
					slist = Arena.scopedValue(a -> Curl.curl_slist_append(slist, a.cstring(line)));
				}
			} else if (options?.headers != null) {
				for (k => v in options.headers) {
					var kl = k.toLowerCase();
					if (kl == "content-type") hasContentType = true;
					if (kl == "accept-encoding") hasAcceptEncoding = true;
					var line = '$k: $v';
					slist = Arena.scopedValue(a -> Curl.curl_slist_append(slist, a.cstring(line)));
				}
			}
			if (options?.contentType != null && !hasContentType) {
				var line = 'content-type: ${options.contentType}';
				slist = Arena.scopedValue(a -> Curl.curl_slist_append(slist, a.cstring(line)));
			}
			if (!slist.isNull()) Curl.curl_easy_setopt(easy, CURLOPT_HTTPHEADER, slist);

			var decoded = false;
			if (autoDecompress && !hasAcceptEncoding) {
				Arena.scoped(a -> Curl.curl_easy_setopt(easy, CURLOPT_ACCEPT_ENCODING, a.cstring("")));
				decoded = true;
			}

			var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : null);
			if (body != null && body.length > 0) {
				bodyPtr = LibC.malloc(body.length);
				LibC.memcpy(bodyPtr, BytesPtr.of(body, 0, body.length), body.length);
				Curl.curl_easy_setopt(easy, CURLOPT_POSTFIELDS, bodyPtr);
				Curl.setoptLong(easy, CURLOPT_POSTFIELDSIZE_LARGE, body.length);
			}

			var curlTask = new CurlTask(easy);
			task = curlTask;
			active.push(curlTask);
			Curl.curl_multi_add_handle(multi, easy);

			var status = 200;
			var statusText = "";
			var headers = new Map<String, String>();
			var headerList:Array<Array<String>> = [];
			var finalUrl = url;
			var headSent = false;
			var hdrPartial = "";

			function emitHead() {
				if (headSent) return;
				headSent = true;
				var eff = effectiveUrl(easy);
				if (eff != null && eff != "") finalUrl = eff;
				if (status == 0) status = responseCode(easy);
				if (statusText == "") statusText = Client.reasonPhrase(status);
				if (onHead != null) onHead(status, headers, headerList, finalUrl);
			}

			function drainHeaders() {
				var hlen = Mem.getI32(buf, HDR_LEN);
				if (hlen <= 0) return;
				var hp = Mem.getPtr(buf, HDR_PTR);
				var b = Bytes.alloc(hlen);
				BytesPtr.copyIn(b, 0, hp, hlen);
				Mem.setI32(buf, HDR_LEN, 0);
				var text = hdrPartial + b.toString();
				var pos = 0;
				while (true) {
					var nl = text.indexOf("\n", pos);
					if (nl < 0) {
						hdrPartial = text.substr(pos);
						break;
					}
					var end = nl > pos && text.charCodeAt(nl - 1) == 13 ? nl - 1 : nl;
					var line = text.substr(pos, end - pos);
					pos = nl + 1;
					if (line == "") {
						if (status >= 100 && status < 200) continue;
						if (follow && status >= 300 && status < 400 && headers.exists("location")) continue;
						emitHead();
					} else if (StringTools.startsWith(line, "HTTP/")) {
						headers = new Map<String, String>();
						headerList = [];
						statusText = "";
						var sp1 = line.indexOf(" ");
						if (sp1 >= 0) {
							var after = line.substr(sp1 + 1);
							var sp2 = after.indexOf(" ");
							var parsedStatus = Std.parseInt(sp2 < 0 ? after : after.substr(0, sp2));
							if (parsedStatus != null) status = parsedStatus;
							statusText = sp2 < 0 ? "" : StringTools.trim(after.substr(sp2 + 1));
						}
					} else {
						var colon = line.indexOf(":");
						if (colon > 0) {
							var k = StringTools.trim(line.substr(0, colon)).toLowerCase();
							var v = StringTools.trim(line.substr(colon + 1));
							headerList.push([k, v]);
							headers.set(k, headers.exists(k) ? headers.get(k) + ", " + v : v);
						}
					}
				}
			}

			function drainBody() {
				var blen = Mem.getI32(buf, BODY_LEN);
				if (blen <= 0) return;
				var bp = Mem.getPtr(buf, BODY_PTR);
				var b = Bytes.alloc(blen);
				BytesPtr.copyIn(b, 0, bp, blen);
				Mem.setI32(buf, BODY_LEN, 0);
				emitHead();
				if (onChunk != null) onChunk(b);
			}

			var loop = Loop.current();
			loop.hold();
			var res:{error:Null<String>} = Async.suspendCancellable(cont -> {
				var done = false;
				loop.check(() -> {
					if (done) return true;
					pump();
					try {
						drainHeaders();
						drainBody();
					} catch (e:Exception) {
						done = true;
						cleanup();
						loop.release();
						cont.resume(null, e);
						return true;
					}
					if (!curlTask.finished) return false;
					var errMsg:Null<String> = null;
					if (curlTask.code != 0) {
						var s:Ptr<UInt8> = Curl.curl_easy_strerror(curlTask.code);
						errMsg = !s.isNull() ? (s : CString).toString() : 'curl error ${curlTask.code}';
					} else {
						try {
							emitHead();
						} catch (e:Exception) {
							done = true;
							cleanup();
							loop.release();
							cont.resume(null, e);
							return true;
						}
					}
					done = true;
					cleanup();
					loop.release();
					cont.resume({error: errMsg}, null);
					return true;
				});
				return _ -> if (!done) {
					done = true;
					cleanup();
					loop.release();
				};
			});
			if (res.error != null) throw new Exception('$url: ${res.error}');
			var hash = url.indexOf("#");
			var baseUrl = hash < 0 ? url : url.substr(0, hash);
			var redirected = follow && finalUrl != "" && finalUrl != baseUrl;
			return {
				status: status,
				statusText: statusText,
				headers: headers,
				headerList: headerList,
				url: finalUrl,
				redirected: redirected,
				decoded: decoded
			};
		} catch (e:Exception) {
			cleanup();
			throw Errors.kept(e);
		}
	}

	static function pump():Void {
		Curl.curl_multi_perform(multi, scratch);
		while (true) {
			var msg = Curl.curl_multi_info_read(multi, scratch.add(8));
			if (msg.isNull()) break;
			if (Mem.getI32(msg, 0) == CURLMSG_DONE) {
				var easy = Mem.getPtr(msg, 8);
				var code = Mem.getI32(msg, 16);
				for (t in active) {
					if (t.easy == easy) {
						t.finished = true;
						t.code = code;
						break;
					}
				}
			}
		}
	}

	static function effectiveUrl(easy:Ptr):Null<String> {
		var out = scratch;
		Mem.setPtr(out, 0, Ptr.nil());
		if (Curl.curl_easy_getinfo(easy, CURLINFO_EFFECTIVE_URL, out) != 0) return null;
		var p:Ptr<UInt8> = Mem.getPtr(out, 0);
		return p.isNull() ? null : (p : CString).toString();
	}

	static function responseCode(easy:Ptr):Int {
		var out = scratch;
		Mem.setI64(out, 0, 0);
		if (Curl.curl_easy_getinfo(easy, CURLINFO_RESPONSE_CODE, out) != 0) return 0;
		return Mem.getI64(out, 0).toInt();
	}

	@:hxmc.noGc static function appendBuf(buf:Ptr, ptrOff:Int, lenOff:Int, capOff:Int, src:Ptr, n:Int):Bool {
		var len = Mem.getI32(buf, lenOff);
		var cap = Mem.getI32(buf, capOff);
		var dst = Mem.getPtr(buf, ptrOff);
		if (len + n > cap) {
			var nextCap = cap == 0 ? 4096 : cap * 2;
			while (nextCap < len + n) nextCap *= 2;
			var next = LibC.malloc(nextCap);
			if (next.isNull()) return false;
			if (len > 0 && !dst.isNull()) LibC.memcpy(next, dst, len);
			if (!dst.isNull()) LibC.free(dst);
			dst = next;
			Mem.setPtr(buf, ptrOff, dst);
			Mem.setI32(buf, capOff, nextCap);
		}
		LibC.memcpy(dst.add(len), src, n);
		Mem.setI32(buf, lenOff, len + n);
		return true;
	}

	@:hxmc.callback @:hxmc.noGc static function onHeader(ptr:Ptr, size:Int64, nmemb:Int64, userdata:Ptr):Int64 {
		var total = size * nmemb;
		var n = total.toInt();
		if (n <= 0 || userdata.isNull()) return total;
		return appendBuf(userdata, HDR_PTR, HDR_LEN, HDR_CAP, ptr, n) ? total : 0;
	}

	@:hxmc.callback @:hxmc.noGc static function onWrite(ptr:Ptr, size:Int64, nmemb:Int64, userdata:Ptr):Int64 {
		var total = size * nmemb;
		var n = total.toInt();
		if (n <= 0 || userdata.isNull()) return total;
		return appendBuf(userdata, BODY_PTR, BODY_LEN, BODY_CAP, ptr, n) ? total : 0;
	}
}

@:hxmc.unsafe(gc)
private class CurlTask {
	public final easy:Ptr;
	public var finished = false;
	public var code = 0;

	public function new(easy:Ptr)
		this.easy = easy;
}

@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
private class Curl {
	static function curl_global_init(flags:Int64):Int;
	static function curl_easy_init():Ptr;
	static function curl_easy_cleanup(handle:Ptr):Void;
	static function curl_easy_setopt(handle:Ptr, option:Int, val:Ptr):Int;
	static function curl_easy_getinfo(handle:Ptr, info:Int, out:Ptr):Int;
	static function curl_easy_strerror(code:Int):Ptr<UInt8>;
	static function curl_multi_init():Ptr;
	static function curl_multi_cleanup(multi:Ptr):Int;
	static function curl_multi_add_handle(multi:Ptr, easy:Ptr):Int;
	static function curl_multi_remove_handle(multi:Ptr, easy:Ptr):Int;
	static function curl_multi_perform(multi:Ptr, running:Ptr):Int;
	static function curl_multi_info_read(multi:Ptr, msgsInQueue:Ptr):Ptr;
	static function curl_slist_append(list:Ptr, str:Ptr):Ptr;
	static function curl_slist_free_all(list:Ptr):Void;

	public static inline function setoptLong(handle:Ptr, option:Int, val:Int64):Int
		return curl_easy_setopt(handle, option, Ptr.ofI64(val));
}
#end
