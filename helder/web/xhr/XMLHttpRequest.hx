package helder.web.xhr;

import haxe.Exception;
import haxe.Json;
import haxe.crypto.Base64;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.engine.dom.Document;
import helder.engine.dom.Dom as DomParser;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.ParseError;
import helder.web.async.http.Client;
import helder.core.url.Url;
import helder.web.encoding.Encodings;
import helder.web.encoding.TextDecoder;
import helder.web.fetch.BodyCodec;
import helder.web.fetch.Fetch;
import helder.web.fetch.Headers;
import helder.web.fetch.Request;
import helder.web.fetch.Response;
import helder.web.file.Blob;
import helder.web.file.MimeType;
import helder.web.file.ObjectUrl;

@:structInit
private class HttpResult {
	public final status:Int;
	public final statusText:String;
	public final url:String;
	public final headers:Headers;
	public final body:Bytes;
	public final contentLength:Null<Int>;
}

@:structInit
private class BuiltReqHeaders {
	public final wire:Array<Array<String>>;
	public final corsCheck:Headers;
	public final userAgent:String;
	public final referer:Null<String>;
}

// The XMLHttpRequest Standard (xhr.spec.whatwg.org, 4), routed through
// helder.web.async.http.Client.request (same chokepoint as Fetch, so CDP
// Network observation and platform HTTP stacks apply automatically).
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
@:typescript
class XMLHttpRequest extends XMLHttpRequestEventTarget {
	public static inline var UNSENT = 0;
	public static inline var OPENED = 1;
	public static inline var HEADERS_RECEIVED = 2;
	public static inline var LOADING = 3;
	public static inline var DONE = 4;

	static inline var MAX_REDIRECTS = 20;

	// Optional global base URL resolver (hooked by helder.js.dom.Xhrs to read Document/Location URL).
	@:noCompletion public static var resolveBaseUrl:Null<Void->Null<String>> = null;
	// Optional hook invoked on every Event before dispatch (lets JS bindings attach ProgressEvent prototypes).
	@:noCompletion public static var prepareEvent:Null<Event->Void> = null;

	public var readyState(default, null):Int = UNSENT;
	public var status(default, null):Int = 0;
	public var statusText(default, null):String = "";
	public var responseURL(default, null):String = "";
	public var responseType(default, set):String = "";
	public var timeout(default, set):Int = 0;
	public var withCredentials(default, set):Bool = false;
	public final upload:XMLHttpRequestUpload;
	public var responseText(get, never):String;
	public var responseXML(get, never):Null<Document>;

	// Optional per-instance overrides (base URL, custom TLS CA, Window sync rules).
	@:noCompletion public var baseUrl:Null<String> = null;
	@:noCompletion public var ca:Null<String> = null;
	@:noCompletion public var windowContext:Bool = false;
	@:noCompletion public var responseBytes(default, null):Null<Bytes> = null;
	@:noCompletion public var responseVersion(default, null):Int = 0;

	var sendFlag:Bool = false;
	var synchronousFlag:Bool = false;
	var uploadListenerFlag:Bool = false;
	var uploadCompleteFlag:Bool = false;
	var timedOutFlag:Bool = false;
	var requestMethod:String = "GET";
	var requestUrl:Null<Url> = null;
	var requestBlobEntry:Null<Blob> = null;
	var authorHeaders:Array<Array<String>> = [];
	var responseHeaders:Null<Headers> = null;
	var overrideMimeObj:Null<MimeType> = null;
	var parsedDocument:Null<Document> = null;
	var documentAttempted:Bool = false;
	var generation:Int = 0;
	var activeTask:Null<Task<Dynamic>> = null;
	var timeoutTask:Null<Task<Dynamic>> = null;

	public function new() {
		super();
		upload = new XMLHttpRequestUpload();
	}

	function set_responseType(v:String):String {
		switch v {
			case "" | "arraybuffer" | "blob" | "document" | "json" | "text":
			case _:
				// WebIDL enum: ignore unknown values silently before state/sync checks.
				return responseType;
		}
		if (readyState == LOADING || readyState == DONE)
			throw XhrError.invalidState("Failed to set the 'responseType' property on 'XMLHttpRequest': The response type cannot be set if the object's state is LOADING or DONE.");
		if (windowContext && synchronousFlag)
			throw XhrError.invalidAccess("Failed to set the 'responseType' property on 'XMLHttpRequest': The response type cannot be changed for synchronous requests made from a document.");
		responseType = v;
		return responseType;
	}

	function set_timeout(v:Int):Int {
		if (windowContext && synchronousFlag)
			throw XhrError.invalidAccess("Failed to set the 'timeout' property on 'XMLHttpRequest': Timeouts cannot be set for synchronous requests made from a document.");
		timeout = v < 0 ? 0 : v;
		return timeout;
	}

	function set_withCredentials(v:Bool):Bool {
		if (readyState != UNSENT && readyState != OPENED)
			throw XhrError.invalidState("Failed to set the 'withCredentials' property on 'XMLHttpRequest': The value may only be set if the object's state is UNSENT or OPENED.");
		if (sendFlag)
			throw XhrError.invalidState("Failed to set the 'withCredentials' property on 'XMLHttpRequest': The value may only be set if the send() flag is unset.");
		withCredentials = v;
		return withCredentials;
	}

	public function open(method:String, url:String, async = true, ?username:Null<String>, ?password:Null<String>):Void {
		if (!isByteString(method))
			throw XhrError.typeError('Invalid HTTP method: "$method"');
		if (!Headers.isValidName(method))
			throw XhrError.syntax('Failed to execute \'open\' on \'XMLHttpRequest\': \'$method\' is not a valid HTTP method.');
		var upper = method.toUpperCase();
		if (upper == "CONNECT" || upper == "TRACE" || upper == "TRACK")
			throw XhrError.security('Failed to execute \'open\' on \'XMLHttpRequest\': \'$method\' HTTP method is unsupported.');
		var normalizedMethod = switch upper {
			case "DELETE" | "GET" | "HEAD" | "OPTIONS" | "POST" | "PUT": upper;
			case _: method;
		}

		var baseStr = baseUrl ?? (resolveBaseUrl != null ? resolveBaseUrl() : null);
		var base = baseStr != null ? Url.parse(baseStr) : null;
		var parsed = Url.parse(url, base);
		if (parsed == null)
			throw XhrError.syntax('Failed to execute \'open\' on \'XMLHttpRequest\': Invalid URL \'$url\'.');

		if (!parsed.cannotHaveCredentials()) {
			if (username != null) parsed.setUsername(username);
			if (password != null) parsed.setPassword(password);
		}

		if (!async && windowContext && (timeout != 0 || responseType != ""))
			throw XhrError.invalidAccess("Failed to execute 'open' on 'XMLHttpRequest': Synchronous requests from a document must not set a timeout or responseType.");

		cancelActive();
		sendFlag = false;
		uploadListenerFlag = false;
		uploadCompleteFlag = false;
		timedOutFlag = false;
		synchronousFlag = !async;
		requestMethod = normalizedMethod;
		requestUrl = parsed;
		requestBlobEntry = parsed.scheme == "blob" ? ObjectUrl.resolve(parsed.href(true)) : null;
		authorHeaders = [];
		resetResponse();

		if (readyState != OPENED) {
			readyState = OPENED;
			fireEvent(this, "readystatechange");
		}
	}

	public function setRequestHeader(name:String, value:String):Void {
		if (readyState != OPENED || sendFlag)
			throw XhrError.invalidState("Failed to execute 'setRequestHeader' on 'XMLHttpRequest': The object's state must be OPENED.");
		if (!isByteString(name))
			throw XhrError.typeError('Invalid header name: "$name"');
		if (!isByteString(value))
			throw XhrError.typeError("Invalid header value");
		if (!Headers.isValidName(name))
			throw XhrError.syntax('Failed to execute \'setRequestHeader\' on \'XMLHttpRequest\': \'$name\' is not a valid HTTP header field name.');
		var normalized = validateHeaderValue(value);
		if (normalized == null)
			throw XhrError.syntax('Failed to execute \'setRequestHeader\' on \'XMLHttpRequest\': \'$value\' is not a valid HTTP header field value.');
		if (isForbiddenRequestHeader(name, normalized)) return;

		var lower = name.toLowerCase();
		for (pair in authorHeaders) {
			if (pair[0].toLowerCase() == lower) {
				pair[1] = pair[1] + ", " + normalized;
				return;
			}
		}
		authorHeaders.push([name, normalized]);
	}

	public function overrideMimeType(mime:String):Void {
		if (readyState == LOADING || readyState == DONE)
			throw XhrError.invalidState("Failed to execute 'overrideMimeType' on 'XMLHttpRequest': XMLHttpRequest cannot be in LOADING or DONE state.");
		var parsed = MimeType.parse(mime);
		overrideMimeObj = parsed != null ? parsed : MimeType.parse("application/octet-stream");
	}

	public function getResponseHeader(name:String):Null<String> {
		if (!isByteString(name))
			throw XhrError.typeError('Invalid header name: "$name"');
		if (readyState < HEADERS_RECEIVED || responseHeaders == null) return null;
		if (!Headers.isValidName(name)) return null;
		var lower = name.toLowerCase();
		if (lower == "set-cookie" || lower == "set-cookie2") return null;
		return responseHeaders.get(lower);
	}

	public function getAllResponseHeaders():String {
		if (readyState < HEADERS_RECEIVED || responseHeaders == null) return "";
		var combined = new Map<String, String>();
		for (pair in responseHeaders.rawPairs()) {
			var k = pair[0].toLowerCase();
			if (k == "set-cookie" || k == "set-cookie2") continue;
			var cur = combined.get(k);
			combined.set(k, cur == null ? pair[1] : cur + ", " + pair[1]);
		}
		var names = [for (k in combined.keys()) k];
		names.sort(compareAsciiUpper);
		var buf = new StringBuf();
		for (n in names) {
			buf.add(n);
			buf.add(": ");
			buf.add(combined.get(n));
			buf.add("\r\n");
		}
		return buf.toString();
	}

	static function compareAsciiUpper(a:String, b:String):Int {
		var n = a.length < b.length ? a.length : b.length;
		for (i in 0...n) {
			var ca = a.charCodeAt(i);
			var cb = b.charCodeAt(i);
			if (ca >= 0x61 && ca <= 0x7A) ca -= 32;
			if (cb >= 0x61 && cb <= 0x7A) cb -= 32;
			if (ca != cb) return ca < cb ? -1 : 1;
		}
		return a.length - b.length;
	}

	public function send(?body:Bytes, ?bodyContentType:String, isStringBody = false):Void {
		if (readyState != OPENED || sendFlag)
			throw XhrError.invalidState("Failed to execute 'send' on 'XMLHttpRequest': The object's state must be OPENED.");

		var url = requestUrl;
		if (url == null)
			throw XhrError.invalidState("Failed to execute 'send' on 'XMLHttpRequest': Request URL is not set.");

		var reqBody:Null<Bytes> = (requestMethod == "GET" || requestMethod == "HEAD") ? null : (body == null ? null : Request.copyBytes(body));
		var built = buildRequestHeaders(url, reqBody, bodyContentType, isStringBody);

		var baseStr = baseUrl ?? ((windowContext || script != null) && resolveBaseUrl != null ? resolveBaseUrl() : null);
		var baseParsed = baseStr != null && baseStr != "" ? Url.parse(baseStr) : null;
		var clientOrigin = (baseParsed != null && (baseParsed.scheme == "http" || baseParsed.scheme == "https")) ? baseParsed.origin() : null;

		var hasBody = reqBody != null;
		var uploadTotal:Float = reqBody != null ? reqBody.length : 0.0;
		uploadCompleteFlag = !hasBody;
		uploadListenerFlag = upload.hasAnyListeners();
		var forcePreflight = hasBody && uploadListenerFlag;
		var creds = withCredentials;
		timedOutFlag = false;
		sendFlag = true;
		var gen = ++generation;

		if (synchronousFlag) {
			sendSync(gen, requestMethod, url, built, reqBody, clientOrigin, creds, forcePreflight);
			return;
		}

		fireProgress(this, "loadstart", false, 0.0, 0.0);
		if (!uploadCompleteFlag && uploadListenerFlag)
			fireProgress(upload, "loadstart", uploadTotal > 0, 0.0, uploadTotal);

		// A loadstart listener may have called abort() or open().
		if (gen != generation || readyState != OPENED || !sendFlag) return;

		if (timeout > 0) {
			var ms = timeout;
			timeoutTask = Async.launch(_ -> {
				Async.delay(ms / 1000.0);
				handleTimeout(gen);
			});
		}

		var method = requestMethod;
		var customCa = ca;
		var blobSnap = requestBlobEntry;
		var task = Async.launch(_ -> {
			if (url.scheme == "data") {
				fetchData(method, url);
			} else if (url.scheme == "blob") {
				fetchBlob(method, url, blobSnap, built.wire);
			} else if (url.scheme == "http" || url.scheme == "https") {
				runHttp(method, url, built, reqBody, customCa, clientOrigin, creds, forcePreflight);
			} else {
				throw XhrError.network('Unsupported URL scheme: ${url.scheme}:');
			}
		});
		activeTask = task;
		task.onCompletion((res, err) -> {
			if (gen != generation) return;
			cancelTimeout();
			activeTask = null;
			if (err != null) {
				if (Std.isOfType(err, CancellationException)) return;
				handleNetworkError(gen);
			} else if (res != null) {
				handleSuccess(gen, res, uploadTotal);
			} else {
				handleNetworkError(gen);
			}
		});
	}

	public function sendText(text:String):Void
		send(Bytes.ofString(text), "text/plain;charset=UTF-8", true);

	public function sendFormData(formData:FormData):Void {
		var encoded = formData.encodeMultipart();
		send(encoded.bytes, encoded.contentType, false);
	}

	public function abort():Void {
		cancelActive();
		var wasActive = (readyState == OPENED && sendFlag) || readyState == HEADERS_RECEIVED || readyState == LOADING;
		if (wasActive) {
			sendFlag = false;
			readyState = DONE;
			resetResponse();
			fireEvent(this, "readystatechange");
			if (!uploadCompleteFlag) {
				uploadCompleteFlag = true;
				if (uploadListenerFlag) {
					fireProgress(upload, "abort", false, 0.0, 0.0);
					fireProgress(upload, "loadend", false, 0.0, 0.0);
				}
			}
			fireProgress(this, "abort", false, 0.0, 0.0);
			fireProgress(this, "loadend", false, 0.0, 0.0);
		}
		if (readyState == DONE) {
			readyState = UNSENT;
			resetResponse();
		}
	}

	function get_responseText():String {
		if (responseType != "" && responseType != "text")
			throw XhrError.invalidState("Failed to read the 'responseText' property from 'XMLHttpRequest': The value is only accessible if the object's 'responseType' is '' or 'text'.");
		if (readyState != LOADING && readyState != DONE) return "";
		var bytes = responseBytes;
		if (bytes == null || bytes.length == 0) return "";
		return decodeResponseText(bytes);
	}

	function get_responseXML():Null<Document> {
		if (responseType != "" && responseType != "document")
			throw XhrError.invalidState("Failed to read the 'responseXML' property from 'XMLHttpRequest': The value is only accessible if the object's 'responseType' is '' or 'document'.");
		if (readyState != DONE) return null;
		if (documentAttempted) return parsedDocument;
		documentAttempted = true;
		var bytes = responseBytes;
		if (bytes == null) return null;
		var mime = finalMimeEssence();
		if (mime == "text/html") {
			if (responseType == "") return null;
			var doc = DomParser.parse(decodeResponseText(bytes, true));
			if (responseURL != "") doc.url = responseURL;
			return parsedDocument = doc;
		}
		if (mime == "" || mime == "text/xml" || mime == "application/xml" || StringTools.endsWith(mime, "+xml")) {
			var errors:Array<ParseError> = [];
			var doc = DomParser.parseXml(decodeResponseText(bytes, true), errors);
			if (errors.length > 0 || doc.documentElement == null) return null;
			if (responseURL != "") doc.url = responseURL;
			return parsedDocument = doc;
		}
		return null;
	}

	// Decodes response bytes as UTF-8 for JSON.parse, stripping an optional leading UTF-8 BOM.
	@:noCompletion public static function decodeUtf8ForJson(bytes:Bytes):String {
		var start = (bytes.length >= 3 && bytes.get(0) == 0xEF && bytes.get(1) == 0xBB && bytes.get(2) == 0xBF) ? 3 : 0;
		return decodeUtf8Lossy(bytes, start);
	}

	// Returns the response parsed as JSON (for Haxe callers; JS bindings use helder.js.Json).
	@:noCompletion public function responseJsonHaxe():Dynamic {
		if (readyState != DONE || responseBytes == null) return null;
		var raw = decodeUtf8ForJson(responseBytes);
		return try Json.parse(raw) catch (_:Dynamic) null;
	}

	// Returns the serialized final MIME type (WHATWG XHR §4.7.7).
	@:noCompletion public function finalMimeType():String {
		if (overrideMimeObj != null) return overrideMimeObj.serialize();
		if (responseHeaders != null) {
			var extracted = BodyCodec.extractMimeType(responseHeaders);
			if (extracted != null) return extracted.serialize();
		}
		return "text/xml";
	}

	function finalMimeEssence():String {
		if (overrideMimeObj != null) return overrideMimeObj.essence;
		if (responseHeaders != null) {
			var extracted = BodyCodec.extractMimeType(responseHeaders);
			if (extracted != null) return extracted.essence;
		}
		return "text/xml";
	}

	function finalCharset():Null<String> {
		if (overrideMimeObj != null) {
			var cs = overrideMimeObj.parameters.get("charset");
			if (cs != null) return cs;
		}
		if (responseHeaders != null) {
			var extracted = BodyCodec.extractMimeType(responseHeaders);
			if (extracted != null) return extracted.parameters.get("charset");
		}
		return null;
	}

	function sendSync(gen:Int, method:String, url:Url, built:BuiltReqHeaders, reqBody:Null<Bytes>, clientOrigin:Null<String>, creds:Bool,
			forcePreflight:Bool):Void {
		var result:Null<HttpResult> = null;
		var failed = false;
		try {
			if (url.scheme == "data") {
				result = fetchData(method, url);
			} else if (url.scheme == "blob") {
				result = fetchBlob(method, url, requestBlobEntry, built.wire);
			} else if (url.scheme == "http" || url.scheme == "https") {
				#if (hxmc.target != "wasm32-wasi")
				var customCa = ca;
				result = Async.run(_ -> runHttp(method, url, built, reqBody, customCa, clientOrigin, creds, forcePreflight));
				#else
				failed = true;
				#end
			} else {
				failed = true;
			}
		} catch (_:Exception) {
			failed = true;
		}
		if (gen != generation) return;
		sendFlag = false;
		if (failed || result == null) {
			resetResponse();
			readyState = DONE;
			fireEvent(this, "readystatechange");
			throw XhrError.network('Failed to execute \'send\' on \'XMLHttpRequest\': Failed to load \'${url.href(true)}\'.');
		}
		applyResult(result);
		readyState = DONE;
		fireEvent(this, "readystatechange");
		var loaded:Float = result.body.length;
		var computable = result.contentLength != null;
		var total:Float = result.contentLength != null ? (result.contentLength : Float) : 0.0;
		fireProgress(this, "load", computable, loaded, total);
		fireProgress(this, "loadend", computable, loaded, total);
	}

	function handleSuccess(gen:Int, result:HttpResult, uploadTotal:Float):Void {
		if (gen != generation) return;
		if (!uploadCompleteFlag) {
			uploadCompleteFlag = true;
			if (uploadListenerFlag) {
				fireProgress(upload, "progress", uploadTotal > 0, uploadTotal, uploadTotal);
				if (gen != generation) return;
				fireProgress(upload, "load", uploadTotal > 0, uploadTotal, uploadTotal);
				if (gen != generation) return;
				fireProgress(upload, "loadend", uploadTotal > 0, uploadTotal, uploadTotal);
				if (gen != generation) return;
			}
		}

		status = result.status;
		statusText = result.statusText;
		responseURL = result.url;
		responseHeaders = result.headers;
		responseVersion++;
		readyState = HEADERS_RECEIVED;
		fireEvent(this, "readystatechange");
		if (gen != generation) return;

		responseBytes = result.body;
		responseVersion++;
		var loaded:Float = result.body.length;
		var computable = result.contentLength != null;
		var total:Float = result.contentLength != null ? (result.contentLength : Float) : 0.0;
		if (result.body.length > 0) {
			readyState = LOADING;
			fireEvent(this, "readystatechange");
			if (gen != generation) return;
			fireProgress(this, "progress", computable, loaded, total);
			if (gen != generation) return;
		}

		sendFlag = false;
		readyState = DONE;
		fireEvent(this, "readystatechange");
		if (gen != generation) return;
		fireProgress(this, "load", computable, loaded, total);
		if (gen != generation) return;
		fireProgress(this, "loadend", computable, loaded, total);
	}

	function handleNetworkError(gen:Int):Void {
		if (gen != generation) return;
		sendFlag = false;
		resetResponse();
		readyState = DONE;
		fireEvent(this, "readystatechange");
		if (gen != generation) return;
		if (!uploadCompleteFlag) {
			uploadCompleteFlag = true;
			if (uploadListenerFlag) {
				fireProgress(upload, "error", false, 0.0, 0.0);
				if (gen != generation) return;
				fireProgress(upload, "loadend", false, 0.0, 0.0);
				if (gen != generation) return;
			}
		}
		fireProgress(this, "error", false, 0.0, 0.0);
		if (gen != generation) return;
		fireProgress(this, "loadend", false, 0.0, 0.0);
	}

	function handleTimeout(gen:Int):Void {
		if (gen != generation) return;
		timeoutTask = null;
		var task = activeTask;
		activeTask = null;
		if (task != null) task.cancel();
		timedOutFlag = true;
		sendFlag = false;
		resetResponse();
		readyState = DONE;
		fireEvent(this, "readystatechange");
		if (gen != generation) return;
		if (!uploadCompleteFlag) {
			uploadCompleteFlag = true;
			if (uploadListenerFlag) {
				fireProgress(upload, "timeout", false, 0.0, 0.0);
				if (gen != generation) return;
				fireProgress(upload, "loadend", false, 0.0, 0.0);
				if (gen != generation) return;
			}
		}
		fireProgress(this, "timeout", false, 0.0, 0.0);
		if (gen != generation) return;
		fireProgress(this, "loadend", false, 0.0, 0.0);
	}

	function applyResult(result:HttpResult):Void {
		status = result.status;
		statusText = result.statusText;
		responseURL = result.url;
		responseHeaders = result.headers;
		responseBytes = result.body;
		parsedDocument = null;
		documentAttempted = false;
		responseVersion++;
	}

	function resetResponse():Void {
		status = 0;
		statusText = "";
		responseURL = "";
		responseHeaders = null;
		responseBytes = null;
		parsedDocument = null;
		documentAttempted = false;
		responseVersion++;
	}

	function cancelTimeout():Void {
		var t = timeoutTask;
		timeoutTask = null;
		if (t != null) t.cancel();
	}

	function cancelActive():Void {
		generation++;
		cancelTimeout();
		var t = activeTask;
		activeTask = null;
		if (t != null) t.cancel();
	}

	function fireEvent(target:EventTarget, type:String):Void {
		var e = new Event(type);
		e.isTrusted = true;
		if (prepareEvent != null) prepareEvent(e);
		target.dispatch(e);
	}

	function fireProgress(target:EventTarget, type:String, lengthComputable:Bool, loaded:Float, total:Float):Void {
		var e = new ProgressEvent(type, {lengthComputable: lengthComputable, loaded: loaded, total: total});
		e.isTrusted = true;
		if (prepareEvent != null) prepareEvent(e);
		target.dispatch(e);
	}

	function buildRequestHeaders(url:Url, body:Null<Bytes>, bodyContentType:Null<String>, isStringBody:Bool):BuiltReqHeaders {
		var out:Array<Array<String>> = [];
		var corsCheck = new Headers();
		var hasContentType = false;
		var hasAuthorization = false;
		var hasAccept = false;
		var hasAcceptLanguage = false;
		var hasReferer = false;
		var userAgent:Null<String> = null;
		var referer:Null<String> = null;
		for (pair in authorHeaders) {
			var k = pair[0];
			var v = pair[1];
			var kl = k.toLowerCase();
			if (kl == "content-type") {
				hasContentType = true;
				if (body != null && isStringBody) v = replaceCharsetUtf8(v);
			} else if (kl == "authorization") {
				hasAuthorization = true;
			} else if (kl == "accept") {
				hasAccept = true;
			} else if (kl == "accept-language") {
				hasAcceptLanguage = true;
			} else if (kl == "referer") {
				hasReferer = true;
				referer = v;
			} else if (kl == "user-agent") {
				userAgent = v;
			}
			out.push([k, v]);
			corsCheck.appendUnchecked(k, v);
		}
		if (body != null && bodyContentType != null && !hasContentType) {
			out.push(["Content-Type", bodyContentType]);
			corsCheck.appendUnchecked("Content-Type", bodyContentType);
		}
		if (!hasAccept)
			out.push(["Accept", "*/*"]);
		if (!hasAcceptLanguage)
			out.push(["Accept-Language", "en-US,en;q=0.9"]);
		if (userAgent == null) {
			userAgent = helder.web.UserAgent.text();
			out.push(["User-Agent", userAgent]);
		}
		if (!hasReferer) {
			var baseStr = baseUrl ?? (resolveBaseUrl != null ? resolveBaseUrl() : null);
			if (baseStr != null && (StringTools.startsWith(baseStr, "http://") || StringTools.startsWith(baseStr, "https://"))) {
				referer = stripFragment(baseStr);
				out.push(["Referer", referer]);
			}
		}
		if (!hasAuthorization && url.hasCredentials()) {
			var creds = percentDecodeString(url.username) + ":" + percentDecodeString(url.password);
			out.push(["Authorization", "Basic " + Base64.encode(Bytes.ofString(creds))]);
		}
		return {
			wire: out,
			corsCheck: corsCheck,
			userAgent: userAgent,
			referer: referer,
		};
	}

	@:coroutine static function runHttp(method:String, initialUrl:Url, built:BuiltReqHeaders, body:Null<Bytes>, ca:Null<String>,
			clientOrigin:Null<String>, withCredentials:Bool, forcePreflight:Bool):HttpResult {
		var curMethod = method;
		var curBody = body;
		var headers = [for (p in built.wire) [p[0], p[1]]];
		var corsCheck = built.corsCheck.clone(None);
		var current = initialUrl;
		var redirectCount = 0;
		var taintedOrigin = false;
		var corsMode = false;
		var credsMode = withCredentials ? "include" : "same-origin";

		while (true) {
			var isCrossOrigin = clientOrigin != null && current.origin() != clientOrigin;
			if (isCrossOrigin) corsMode = true;

			var effectiveOrigin = taintedOrigin ? "null" : (clientOrigin ?? "null");
			var hopHeaders = [for (p in headers) [p[0], p[1]]];
			if (clientOrigin != null && (isCrossOrigin || corsMode || (curMethod != "GET" && curMethod != "HEAD"))) {
				var setOrig = false;
				for (p in hopHeaders) {
					if (p[0].toLowerCase() == "origin") {
						p[1] = effectiveOrigin;
						setOrig = true;
						break;
					}
				}
				if (!setOrig) hopHeaders.push(["Origin", effectiveOrigin]);
			}

			// Strip userinfo from the wire URL (already placed in Authorization header if any).
			var wireUrl = stripCredentials(current).href(true);

			// WHATWG Fetch §4.9 / XHR §4.7.5: CORS preflight on cross-origin requests.
			if (isCrossOrigin) {
				var unsafeHeaders = Fetch.collectCorsUnsafeHeaderNames(corsCheck);
				var needsPreflight = forcePreflight
					|| !Fetch.isCorsSafelistedMethod(curMethod)
					|| unsafeHeaders.length > 0
					|| Fetch.exceedsCorsSafelistValueLimit(corsCheck);
				if (needsPreflight) {
					Fetch.runCorsPreflight(wireUrl, curMethod, unsafeHeaders, effectiveOrigin, built.referer, credsMode, ca, built.userAgent, "XHR");
				}
			}

			var includeCookies = !isCrossOrigin || withCredentials;
			if (includeCookies && Fetch.cookieHeader != null) {
				var hasCookie = false;
				for (p in hopHeaders) if (p.length >= 1 && p[0].toLowerCase() == "cookie") { hasCookie = true; break; }
				if (!hasCookie) {
					var ck = Fetch.cookieHeader(wireUrl, curMethod, !isCrossOrigin).await();
					if (ck != null && ck != "") hopHeaders.push(["Cookie", ck]);
				}
			}

			var reply = Fetch.sendHttp(wireUrl, {
				method: curMethod,
				headerList: hopHeaders,
				body: curBody,
				followRedirects: false,
				ca: ca,
				kind: "XHR",
			});

			for (pair in reply.headerList) {
				var v = pair[1];
				for (i in 0...v.length) {
					if (v.charCodeAt(i) == 0)
						throw XhrError.network("Response header contains NUL byte");
				}
			}

			if (includeCookies && Fetch.cookieStore != null) {
				var setCookies:Array<String> = [];
				for (pair in reply.headerList) {
					if (pair.length >= 2 && pair[0].toLowerCase() == "set-cookie") setCookies.push(pair[1]);
				}
				if (setCookies.length > 0) Fetch.cookieStore(wireUrl, setCookies);
			}

			// CORS check on cross-origin responses before redirect processing.
			if (corsMode && isCrossOrigin) {
				Fetch.checkCorsResponse(reply, effectiveOrigin, credsMode);
			}

			if (Response.isRedirectStatus(reply.status)) {
				var location = reply.header("location");
				if (location != null) {
					redirectCount++;
					if (redirectCount > MAX_REDIRECTS)
						throw XhrError.network('Too many redirects for ${initialUrl.href(true)}');
					var next = Url.parse(location, current);
					if (next == null || (next.scheme != "http" && next.scheme != "https"))
						throw XhrError.network('Invalid redirect location: $location');
					if (corsMode && next.hasCredentials())
						throw XhrError.network('Cross-origin redirect to URL with credentials is forbidden');
					if (next.origin() != current.origin()) {
						if (isCrossOrigin) taintedOrigin = true;
						headers = headers.filter(p -> {
							var k = p[0].toLowerCase();
							k != "authorization" && k != "proxy-authorization" && k != "cookie";
						});
						corsCheck.deleteUnchecked("authorization");
						corsCheck.deleteUnchecked("proxy-authorization");
						corsCheck.deleteUnchecked("cookie");
					}
					if (((reply.status == 301 || reply.status == 302) && curMethod == "POST")
						|| (reply.status == 303 && curMethod != "GET" && curMethod != "HEAD")) {
						curMethod = "GET";
						curBody = null;
						headers = headers.filter(p -> {
							var k = p[0].toLowerCase();
							k != "content-encoding" && k != "content-language" && k != "content-location" && k != "content-type" && k != "content-length";
						});
						corsCheck.deleteUnchecked("content-encoding");
						corsCheck.deleteUnchecked("content-language");
						corsCheck.deleteUnchecked("content-location");
						corsCheck.deleteUnchecked("content-type");
						corsCheck.deleteUnchecked("content-length");
					}
					current = next;
					continue;
				}
			}

			var resHeaders = corsMode ? Fetch.filterCorsResponseHeaders(reply.headerList, credsMode) : Headers.fromPairs(reply.headerList, Immutable);
			var finalUrl = reply.url != "" ? stripFragment(reply.url) : stripCredentials(current).href(true);
			var resBody = (curMethod == "HEAD" || Response.isNullBodyStatus(reply.status)) ? Bytes.alloc(0) : reply.body;
			var encoded = [for (h in reply.headerList) if (h[0].toLowerCase() == "content-encoding") h].length > 0;
			var clHeader = encoded ? null : resHeaders.get("content-length");
			var contentLength:Null<Int> = null;
			if (clHeader != null) {
				var parsedCl = Std.parseInt(StringTools.trim(clHeader));
				if (parsedCl != null && parsedCl >= 0) contentLength = parsedCl;
			}
			return {
				status: reply.status,
				statusText: reply.statusText,
				url: finalUrl,
				headers: resHeaders,
				body: resBody,
				contentLength: contentLength,
			};
		}
	}

	static function fetchData(method:String, parsed:Url):HttpResult {
		var full = parsed.href(true);
		var rest = full.substr(5);
		var comma = rest.indexOf(",");
		if (comma < 0) throw XhrError.network('Invalid data URL: $full');
		var meta = rest.substr(0, comma);
		var encoded = rest.substr(comma + 1);

		var isBase64 = false;
		var trimmedMeta = StringTools.rtrim(meta);
		if (trimmedMeta.length >= 7 && trimmedMeta.substr(trimmedMeta.length - 7).toLowerCase() == ";base64") {
			isBase64 = true;
			meta = trimmedMeta.substr(0, trimmedMeta.length - 7);
		}
		meta = StringTools.trim(meta);
		var mime = if (meta == "") "text/plain;charset=US-ASCII" else if (StringTools.startsWith(meta, ";")) "text/plain" + meta else meta;

		var bytes:Bytes;
		if (isBase64) {
			var decodedStr = percentDecodeBytes(encoded).toString();
			var cleaned = new StringBuf();
			for (i in 0...decodedStr.length) {
				var c = decodedStr.charCodeAt(i);
				if (c != 0x09 && c != 0x0A && c != 0x0C && c != 0x0D && c != 0x20)
					cleaned.addChar(c);
			}
			var b64 = cleaned.toString();
			var rem = b64.length % 4;
			if (rem == 1) throw XhrError.network("Invalid base64 in data URL");
			if (rem == 2) b64 += "==";
			else if (rem == 3) b64 += "=";
			try {
				bytes = Base64.decode(b64);
			} catch (_:Dynamic) {
				throw XhrError.network("Invalid base64 in data URL");
			}
		} else {
			bytes = percentDecodeBytes(encoded);
		}

		if (method == "HEAD") bytes = Bytes.alloc(0);
		var headers = Headers.fromPairs([["content-type", mime]], Immutable);
		return {
			status: 200,
			statusText: "OK",
			url: full,
			headers: headers,
			body: bytes,
			contentLength: bytes.length,
		};
	}

	static function fetchBlob(method:String, parsed:Url, blobSnap:Null<Blob>, reqHeaders:Array<Array<String>>):HttpResult {
		if (method != "GET")
			throw XhrError.network('Blob URL fetch only supports GET, got $method');
		var full = parsed.href(true);
		var blob = blobSnap != null ? blobSnap : ObjectUrl.resolve(full);
		if (blob == null) throw XhrError.network('Blob URL not found: $full');

		var ct = MimeType.parse(blob.type) != null ? blob.type : "";
		var fullLength = blob.size;
		var rangeVal:Null<String> = null;
		for (pair in reqHeaders) {
			if (pair[0].toLowerCase() == "range") {
				rangeVal = rangeVal == null ? pair[1] : rangeVal + ", " + pair[1];
			}
		}
		if (rangeVal != null) {
			var parsedRange = ObjectUrl.parseSingleRange(rangeVal, fullLength);
			if (parsedRange == null)
				throw XhrError.network('Invalid or unsatisfiable Range header: $rangeVal');
			var sliceLen = parsedRange.end - parsedRange.start + 1;
			var sliced = Bytes.alloc(sliceLen);
			if (sliceLen > 0) sliced.blit(0, blob.data, parsedRange.start, sliceLen);
			var headers = Headers.fromPairs([
				["content-length", Std.string(sliceLen)],
				["content-type", ct],
				["content-range", 'bytes ${parsedRange.start}-${parsedRange.end}/$fullLength'],
			], Immutable);
			return {
				status: 206,
				statusText: "Partial Content",
				url: full,
				headers: headers,
				body: sliced,
				contentLength: sliceLen,
			};
		}

		var bytes = blob.copyBytes();
		var headers = Headers.fromPairs([
			["content-length", Std.string(fullLength)],
			["content-type", ct],
		], Immutable);
		return {
			status: 200,
			statusText: "OK",
			url: full,
			headers: headers,
			body: bytes,
			contentLength: fullLength,
		};
	}

	function decodeResponseText(bytes:Bytes, forDocument = false):String {
		// BOM sniffing takes precedence per WHATWG Encoding / XHR spec.
		if (bytes.length >= 3 && bytes.get(0) == 0xEF && bytes.get(1) == 0xBB && bytes.get(2) == 0xBF)
			return decodeUtf8Lossy(bytes, 3);
		if (bytes.length >= 2 && bytes.get(0) == 0xFF && bytes.get(1) == 0xFE)
			return decodeUtf16(bytes, 2, true);
		if (bytes.length >= 2 && bytes.get(0) == 0xFE && bytes.get(1) == 0xFF)
			return decodeUtf16(bytes, 2, false);
		var cs = finalCharset();
		if (cs != null) {
			var enc = Encodings.fromLabel(cs);
			if (enc != null)
				return TextDecoder.forEncoding(enc, false, true).decode(bytes);
		}
		var mime = finalMimeEssence();
		if (forDocument && (mime == "text/xml" || mime == "application/xml" || StringTools.endsWith(mime, "+xml"))) {
			var xmlLabel = sniffXmlEncoding(bytes);
			if (xmlLabel != null) {
				var enc = Encodings.fromLabel(xmlLabel);
				if (enc != null)
					return TextDecoder.forEncoding(enc, false, true).decode(bytes);
			}
		} else if (forDocument && mime == "text/html") {
			var htmlLabel = sniffHtmlMetaCharset(bytes);
			if (htmlLabel != null) {
				var enc = Encodings.fromLabel(htmlLabel);
				if (enc != null)
					return TextDecoder.forEncoding(enc, false, true).decode(bytes);
			}
		}
		return decodeUtf8Lossy(bytes, 0);
	}

	static function sniffXmlEncoding(bytes:Bytes):Null<String> {
		var limit = bytes.length < 512 ? bytes.length : 512;
		if (limit < 6) return null;
		var buf = new StringBuf();
		for (i in 0...limit) {
			var b = bytes.get(i);
			buf.addChar(b < 0x80 ? b : 0x20);
		}
		var head = buf.toString();
		if (!StringTools.startsWith(head, "<?xml")) return null;
		var end = head.indexOf("?>");
		if (end < 0) return null;
		var decl = head.substr(5, end - 5);
		var re = ~/\bencoding\s*=\s*(?:"([^"]+)"|'([^']+)')/;
		if (re.match(decl)) {
			var g1 = re.matched(1);
			return g1 != null && g1.length > 0 ? g1 : re.matched(2);
		}
		return null;
	}

	static function sniffHtmlMetaCharset(bytes:Bytes):Null<String> {
		var limit = bytes.length < 1024 ? bytes.length : 1024;
		var buf = new StringBuf();
		for (i in 0...limit) {
			var b = bytes.get(i);
			buf.addChar(b < 0x80 ? b : 0x20);
		}
		var head = buf.toString();
		var re1 = ~/<meta\b[^>]*\bcharset\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'>;]+))/i;
		if (re1.match(head)) {
			var g1 = re1.matched(1);
			if (g1 != null && g1.length > 0) return g1;
			var g2 = re1.matched(2);
			if (g2 != null && g2.length > 0) return g2;
			return re1.matched(3);
		}
		return null;
	}

	static function decodeUtf8Lossy(bytes:Bytes, start:Int):String {
		var len = bytes.length;
		// Fast path: verify valid UTF-8, return directly if valid.
		var valid = true;
		var i = start;
		while (i < len) {
			var b0 = bytes.get(i);
			if (b0 < 0x80) {
				i++;
			} else if (b0 >= 0xC2 && b0 <= 0xDF && i + 1 < len && (bytes.get(i + 1) & 0xC0) == 0x80) {
				i += 2;
			} else if (b0 >= 0xE0 && b0 <= 0xEF && i + 2 < len) {
				var b1 = bytes.get(i + 1), b2 = bytes.get(i + 2);
				if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80
					&& !(b0 == 0xE0 && b1 < 0xA0)
					&& !(b0 == 0xED && b1 >= 0xA0)) {
					i += 3;
				} else {
					valid = false;
					break;
				}
			} else if (b0 >= 0xF0 && b0 <= 0xF4 && i + 3 < len) {
				var b1 = bytes.get(i + 1), b2 = bytes.get(i + 2), b3 = bytes.get(i + 3);
				if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80
					&& !(b0 == 0xF0 && b1 < 0x90)
					&& !(b0 == 0xF4 && b1 >= 0x90)) {
					i += 4;
				} else {
					valid = false;
					break;
				}
			} else {
				valid = false;
				break;
			}
		}
		if (valid) return bytes.getString(start, len - start);

		// Replacement decoding for invalid UTF-8 sequences.
		var out = new BytesBuffer();
		i = start;
		while (i < len) {
			var b0 = bytes.get(i);
			if (b0 < 0x80) {
				out.addByte(b0);
				i++;
			} else if (b0 >= 0xC2 && b0 <= 0xDF && i + 1 < len && (bytes.get(i + 1) & 0xC0) == 0x80) {
				out.addByte(b0);
				out.addByte(bytes.get(i + 1));
				i += 2;
			} else if (b0 >= 0xE0 && b0 <= 0xEF && i + 2 < len) {
				var b1 = bytes.get(i + 1), b2 = bytes.get(i + 2);
				if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && !(b0 == 0xE0 && b1 < 0xA0) && !(b0 == 0xED && b1 >= 0xA0)) {
					out.addByte(b0);
					out.addByte(b1);
					out.addByte(b2);
					i += 3;
				} else {
					out.addByte(0xEF);
					out.addByte(0xBF);
					out.addByte(0xBD);
					i++;
				}
			} else if (b0 >= 0xF0 && b0 <= 0xF4 && i + 3 < len) {
				var b1 = bytes.get(i + 1), b2 = bytes.get(i + 2), b3 = bytes.get(i + 3);
				if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 && !(b0 == 0xF0 && b1 < 0x90) && !(b0 == 0xF4 && b1 >= 0x90)) {
					out.addByte(b0);
					out.addByte(b1);
					out.addByte(b2);
					out.addByte(b3);
					i += 4;
				} else {
					out.addByte(0xEF);
					out.addByte(0xBF);
					out.addByte(0xBD);
					i++;
				}
			} else {
				out.addByte(0xEF);
				out.addByte(0xBF);
				out.addByte(0xBD);
				i++;
			}
		}
		return out.getBytes().toString();
	}

	static function decodeUtf16(bytes:Bytes, start:Int, littleEndian:Bool):String {
		var out = new StringBuf();
		var i = start;
		while (i + 1 < bytes.length) {
			var cu = littleEndian ? (bytes.get(i) | (bytes.get(i + 1) << 8)) : ((bytes.get(i) << 8) | bytes.get(i + 1));
			i += 2;
			if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < bytes.length) {
				var lo = littleEndian ? (bytes.get(i) | (bytes.get(i + 1) << 8)) : ((bytes.get(i) << 8) | bytes.get(i + 1));
				if (lo >= 0xDC00 && lo <= 0xDFFF) {
					i += 2;
					var cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00);
					out.addChar(cp);
					continue;
				}
				out.addChar(0xFFFD);
			} else if (cu >= 0xDC00 && cu <= 0xDFFF) {
				out.addChar(0xFFFD);
			} else {
				out.addChar(cu);
			}
		}
		if (i < bytes.length) out.addChar(0xFFFD);
		return out.toString();
	}

	static final WIN1252_EXTRA = [
		0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
		0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
		0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
		0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
	];

	static function decodeWin1252(bytes:Bytes):String {
		var out = new StringBuf();
		for (i in 0...bytes.length) {
			var b = bytes.get(i);
			if (b >= 0x80 && b <= 0x9F) out.addChar(WIN1252_EXTRA[b - 0x80]) else out.addChar(b);
		}
		return out.toString();
	}

	static function stripCredentials(u:Url):Url {
		if (!u.hasCredentials()) return u;
		var copy = u.copy();
		copy.username = "";
		copy.password = "";
		return copy;
	}

	static function stripFragment(url:String):String {
		var hash = url.indexOf("#");
		return hash < 0 ? url : url.substr(0, hash);
	}

	static function isByteString(s:String):Bool {
		for (i in 0...s.length)
			if (s.charCodeAt(i) > 0xFF) return false;
		return true;
	}

	static function validateHeaderValue(value:String):Null<String> {
		for (i in 0...value.length) {
			var c = value.charCodeAt(i);
			if (c == 0 || c == 0x0A || c == 0x0D || c > 0xFF) return null;
		}
		var start = 0;
		var end = value.length;
		while (start < end && (value.charCodeAt(start) == 0x09 || value.charCodeAt(start) == 0x20))
			start++;
		while (end > start && (value.charCodeAt(end - 1) == 0x09 || value.charCodeAt(end - 1) == 0x20))
			end--;
		return value.substr(start, end - start);
	}

	static function isForbiddenRequestHeader(name:String, value:String):Bool {
		var lower = name.toLowerCase();
		if (StringTools.startsWith(lower, "proxy-") || StringTools.startsWith(lower, "sec-")) return true;
		switch lower {
			case "accept-charset" | "accept-encoding" | "access-control-request-headers" | "access-control-request-method"
				| "connection" | "content-length" | "cookie" | "cookie2" | "date" | "dnt" | "expect" | "host"
				| "keep-alive" | "origin" | "referer" | "set-cookie" | "te" | "trailer" | "transfer-encoding"
				| "upgrade" | "via":
				return true;
			case "x-http-method" | "x-http-method-override" | "x-method-override":
				for (part in value.split(",")) {
					var m = StringTools.trim(part).toUpperCase();
					if (m == "CONNECT" || m == "TRACE" || m == "TRACK") return true;
				}
				return false;
			case _:
				return false;
		}
	}

	static function parseMimeFull(raw:String):Null<MimeParts> {
		var trimmed = trimHttpWhitespace(raw);
		var slash = trimmed.indexOf("/");
		if (slash <= 0) return null;
		var type = trimmed.substr(0, slash);
		if (!Headers.isValidName(type)) return null;
		var semi = trimmed.indexOf(";", slash + 1);
		var subtypeRaw = semi < 0 ? trimmed.substr(slash + 1) : trimmed.substr(slash + 1, semi - slash - 1);
		var subtype = rtrimHttpWhitespace(subtypeRaw);
		if (subtype.length == 0 || !Headers.isValidName(subtype)) return null;

		var params:Array<MimeParam> = [];
		var seen = new Map<String, Bool>();
		if (semi >= 0) {
			var pos = semi;
			var len = trimmed.length;
			while (pos < len) {
				// Skip ';' and leading HTTP whitespace.
				pos++;
				while (pos < len && isHttpWhitespace(trimmed.charCodeAt(pos))) pos++;
				if (pos >= len) break;
				var nameStart = pos;
				while (pos < len && trimmed.charCodeAt(pos) != ';'.code && trimmed.charCodeAt(pos) != '='.code) pos++;
				var pname = trimmed.substr(nameStart, pos - nameStart).toLowerCase();
				if (pos >= len || trimmed.charCodeAt(pos) == ';'.code) continue;
				// Consume '='.
				pos++;
				if (pos >= len) continue;
				var pval:String;
				if (trimmed.charCodeAt(pos) == '"'.code) {
					pos++;
					var buf = new StringBuf();
					while (pos < len) {
						var c = trimmed.charCodeAt(pos);
						if (c == '\\'.code && pos + 1 < len) {
							buf.addChar(trimmed.charCodeAt(pos + 1));
							pos += 2;
						} else if (c == '"'.code) {
							pos++;
							break;
						} else {
							buf.addChar(c);
							pos++;
						}
					}
					pval = buf.toString();
					while (pos < len && trimmed.charCodeAt(pos) != ';'.code) pos++;
				} else {
					var valStart = pos;
					while (pos < len && trimmed.charCodeAt(pos) != ';'.code) pos++;
					pval = rtrimHttpWhitespace(trimmed.substr(valStart, pos - valStart));
				}
				if (pname.length > 0 && Headers.isValidName(pname) && pval.length > 0 && isValidMimeParamValue(pval) && !seen.exists(pname)) {
					seen.set(pname, true);
					params.push({name: pname, value: pval});
				}
			}
		}
		return {essence: type.toLowerCase() + "/" + subtype.toLowerCase(), params: params};
	}

	static function parseMimeType(raw:String):Null<{essence:String, charset:Null<String>}> {
		var full = parseMimeFull(raw);
		if (full == null) return null;
		var charset:Null<String> = null;
		for (p in full.params) {
			if (p.name == "charset") {
				charset = p.value;
				break;
			}
		}
		return {essence: full.essence, charset: charset};
	}

	static function replaceCharsetUtf8(contentType:String):String {
		var full = parseMimeFull(contentType);
		if (full == null) return contentType;
		var charsetIdx = -1;
		for (i in 0...full.params.length) {
			if (full.params[i].name == "charset") {
				charsetIdx = i;
				break;
			}
		}
		if (charsetIdx < 0) return contentType;
		if (full.params[charsetIdx].value.toLowerCase() == "utf-8") return contentType;
		full.params[charsetIdx].value = "UTF-8";
		var buf = new StringBuf();
		buf.add(full.essence);
		for (p in full.params) {
			buf.add(";");
			buf.add(p.name);
			buf.add("=");
			if (Headers.isValidName(p.value)) {
				buf.add(p.value);
			} else {
				buf.add('"');
				for (i in 0...p.value.length) {
					var c = p.value.charCodeAt(i);
					if (c == '"'.code || c == '\\'.code) buf.addChar('\\'.code);
					buf.addChar(c);
				}
				buf.add('"');
			}
		}
		return buf.toString();
	}

	static inline function isHttpWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0D || c == 0x20;

	static function trimHttpWhitespace(s:String):String {
		var a = 0, b = s.length;
		while (a < b && isHttpWhitespace(s.charCodeAt(a))) a++;
		while (b > a && isHttpWhitespace(s.charCodeAt(b - 1))) b--;
		return s.substr(a, b - a);
	}

	static function rtrimHttpWhitespace(s:String):String {
		var b = s.length;
		while (b > 0 && isHttpWhitespace(s.charCodeAt(b - 1))) b--;
		return s.substr(0, b);
	}

	static function isValidMimeParamValue(s:String):Bool {
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c != 0x09 && (c < 0x20 || c > 0x7E) && (c < 0x80 || c > 0xFF)) return false;
		}
		return true;
	}

	static function percentDecodeBytes(s:String):Bytes {
		var raw = Bytes.ofString(s);
		var out = new BytesBuffer();
		var i = 0;
		while (i < raw.length) {
			var b = raw.get(i);
			if (b == '%'.code && i + 2 < raw.length) {
				var hi = hexVal(raw.get(i + 1));
				var lo = hexVal(raw.get(i + 2));
				if (hi >= 0 && lo >= 0) {
					out.addByte((hi << 4) | lo);
					i += 3;
					continue;
				}
			}
			out.addByte(b);
			i++;
		}
		return out.getBytes();
	}

	static function percentDecodeString(s:String):String
		return percentDecodeBytes(s).toString();

	static inline function hexVal(c:Int):Int {
		if (c >= '0'.code && c <= '9'.code) return c - '0'.code;
		if (c >= 'A'.code && c <= 'F'.code) return c - 'A'.code + 10;
		if (c >= 'a'.code && c <= 'f'.code) return c - 'a'.code + 10;
		return -1;
	}
}

@:structInit
private class MimeParam {
	public var name:String;
	public var value:String;
}

@:structInit private class MimeParts {
	public var essence:String;
	public var params:Array<MimeParam>;
}
