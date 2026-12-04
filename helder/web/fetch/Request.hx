package helder.web.fetch;

import haxe.Json;
import haxe.io.Bytes;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.web.encoding.TextDecoder;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Headers.HeadersGuard;
import helder.web.file.Blob;
import helder.web.file.MimeType;
import helder.web.file.ObjectUrl;
import helder.web.xhr.FormData;

// Options for constructing a Request or calling Fetch.fetch.
@:typescript
typedef RequestInit = {
	?method:String,
	?headers:Headers,
	?headerMap:Map<String, String>,
	?headerPairs:Array<Array<String>>,
	?body:Bytes,
	?text:String,
	?bodyContentType:String,
	?referrer:String,
	?referrerPolicy:String,
	?mode:String,
	?credentials:String,
	?cache:String,
	?redirect:String,
	?integrity:String,
	?keepalive:Bool,
	?duplex:String,
	?priority:String,
	?signal:Null<Abortable>,
	?clearSignal:Bool,
	?clearBody:Bool,
	?hasStreamBody:Bool,
	?streamDuplexOptional:Bool,
	?isNonEmpty:Bool,
	?baseUrl:String,
	?signalFactory:(Null<Abortable>) -> Null<Abortable>,
	// PEM root certificate(s) for testing HTTPS against a local CA
	?ca:String,
}

// The Fetch Standard's Request interface (fetch.spec.whatwg.org, 5.4).
@:typescript
class Request {
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var bodyStream:Dynamic = null;
	@:noCompletion public var hasBodyFlag:Bool = false;

	public var url(default, null):String;
	public var method(default, null):String;
	public var headers(default, null):Headers;
	public var destination(default, null):String = "";
	public var referrer(default, null):String = "about:client";
	public var referrerPolicy(default, null):String = "";
	public var mode(default, null):String = "cors";
	public var credentials(default, null):String = "same-origin";
	public var cache(default, null):String = "default";
	public var redirect(default, null):String = "follow";
	public var integrity(default, null):String = "";
	public var keepalive(default, null):Bool = false;
	public var isReloadNavigation(default, null):Bool = false;
	public var isHistoryNavigation(default, null):Bool = false;
	public var duplex(default, null):String = "half";
	public var signal(default, null):Null<Abortable>;
	public var bodyUsed(default, null):Bool = false;

	@:noCompletion public var baseUrl(default, null):Null<String>;
	@:noCompletion var signalFactory:Null<(Null<Abortable>) -> Null<Abortable>>;
	@:noCompletion public var ca(default, null):Null<String>;
	@:noCompletion public var blobEntry(default, null):Null<Blob> = null;
	@:noCompletion public var sourceBytes:Null<Bytes> = null;
	@:noCompletion var data:Null<Bytes>;

	public function new(input:String, ?init:RequestInit) {
		var baseUrl = init?.baseUrl;
		var baseParsed = baseUrl != null && baseUrl != "" ? Url.parse(baseUrl) : null;
		var parsed = Url.parse(input, baseParsed);
		if (parsed == null) throw FetchError.typeError('Failed to parse URL from $input');
		if (parsed.hasCredentials()) throw FetchError.typeError("Request cannot be constructed from a URL that includes credentials");

		var mode = validateMode(init?.mode ?? "cors", init?.mode != null);
		var credentials = validateCredentials(init?.credentials ?? "same-origin");
		var cache = validateCache(init?.cache ?? "default");
		if (cache == "only-if-cached" && mode != "same-origin")
			throw FetchError.typeError("'only-if-cached' can be set only with 'same-origin' mode");
		var redirect = validateRedirect(init?.redirect ?? "follow");
		var referrerPolicy = validateReferrerPolicy(init?.referrerPolicy ?? "");
		var referrer = resolveReferrer(init?.referrer, baseParsed, "about:client");
		var integrity = init?.integrity ?? "";
		var keepalive = init?.keepalive ?? false;
		if (init?.duplex != null && init.duplex != "half")
			throw FetchError.typeError('Invalid duplex value: "${init.duplex}"');
		if (init?.priority != null) validatePriority(init.priority);

		var method = normalizeMethod(init?.method ?? "GET");
		if (mode == "no-cors" && !isCorsSafelistedMethod(method))
			throw FetchError.typeError('\'$method\' is unsupported in no-cors mode.');

		var guard:HeadersGuard = mode == "no-cors" ? RequestNoCorsGuard : RequestGuard;
		var headers = buildHeaders(init, guard);
		var data:Null<Bytes> = null;
		var hasStream = init?.hasStreamBody == true;
		if (hasStream) {
			if (method == "GET" || method == "HEAD")
				throw FetchError.typeError("Request with GET/HEAD method cannot have body");
			if (init?.duplex != "half" && init?.streamDuplexOptional != true)
				throw FetchError.typeError("RequestInit: duplex option is required when sending a body.");
			if (keepalive)
				throw FetchError.typeError("Cannot construct a Request with keepalive and a ReadableStream body.");
		} else {
			data = resolveBody(method, headers, init);
		}
		var sigFactory = init?.signalFactory;
		var rawSig = init?.clearSignal == true ? null : init?.signal;

		this.url = parsed.href();
		this.method = method;
		this.headers = headers;
		this.destination = "";
		this.referrer = referrer;
		this.referrerPolicy = referrerPolicy;
		this.mode = mode;
		this.credentials = credentials;
		this.cache = cache;
		this.redirect = redirect;
		this.integrity = integrity;
		this.keepalive = keepalive;
		this.isReloadNavigation = false;
		this.isHistoryNavigation = false;
		this.signal = sigFactory != null ? sigFactory(rawSig) : rawSig;
		this.baseUrl = baseUrl;
		this.signalFactory = sigFactory;
		this.ca = init?.ca;
		this.blobEntry = parsed.scheme == "blob" ? ObjectUrl.resolve(parsed.href(true)) : null;
		this.duplex = "half";
		this.data = data;
		this.sourceBytes = data;
		this.bodyStream = null;
		this.hasBodyFlag = data != null || hasStream;
	}

	// Constructs a new Request from an existing Request, optionally overriding fields via init.
	public static function from(input:Request, ?init:RequestInit):Request {
		var baseUrl = init?.baseUrl ?? input.baseUrl;
		var baseParsed = baseUrl != null && baseUrl != "" ? Url.parse(baseUrl) : null;
		var nonEmpty = isInitNonEmpty(init);

		var baseMode = input.mode;
		if (nonEmpty && baseMode == "navigate") baseMode = "same-origin";
		var mode = validateMode(init?.mode ?? baseMode, init?.mode != null);
		var credentials = validateCredentials(init?.credentials ?? input.credentials);
		var cache = validateCache(init?.cache ?? input.cache);
		if (cache == "only-if-cached" && mode != "same-origin")
			throw FetchError.typeError("'only-if-cached' can be set only with 'same-origin' mode");
		var redirect = validateRedirect(init?.redirect ?? input.redirect);
		var referrerPolicy = validateReferrerPolicy(init?.referrerPolicy ?? input.referrerPolicy);
		var referrer = resolveReferrer(init?.referrer, baseParsed, input.referrer);
		var integrity = init?.integrity ?? input.integrity;
		var keepalive = init?.keepalive ?? (nonEmpty ? false : input.keepalive);
		if (init?.duplex != null && init.duplex != "half")
			throw FetchError.typeError('Invalid duplex value: "${init.duplex}"');
		if (init?.priority != null) validatePriority(init.priority);

		var method = normalizeMethod(init?.method ?? input.method);
		if (mode == "no-cors" && !isCorsSafelistedMethod(method))
			throw FetchError.typeError('\'$method\' is unsupported in no-cors mode.');

		var sigFactory = init?.signalFactory ?? input.signalFactory;
		var parentSignal:Null<Abortable> = init?.clearSignal == true ? null : (init?.signal ?? input.signal);
		var signal = sigFactory != null ? sigFactory(parentSignal) : parentSignal;
		var ca = init?.ca ?? input.ca;

		var guard:HeadersGuard = mode == "no-cors" ? RequestNoCorsGuard : RequestGuard;
		var hasInitHeaders = init != null && (init.headers != null || init.headerMap != null || init.headerPairs != null);
		var headers:Headers;
		if (hasInitHeaders) {
			headers = buildHeaders(init, guard);
		} else {
			headers = new Headers();
			headers.guard = guard;
			headers.fill(input.headers.rawPairs());
		}

		var hasInitBody = init != null && (init.body != null || init.text != null || init.hasStreamBody == true || init.clearBody == true);
		var data:Null<Bytes> = null;
		var hasBodyFlag = false;
		if (hasInitBody) {
			if (init.clearBody == true) {
				data = null;
				hasBodyFlag = false;
			} else if (init.hasStreamBody == true) {
				if (method == "GET" || method == "HEAD")
					throw FetchError.typeError("Request with GET/HEAD method cannot have body");
				if (init.duplex != "half" && init.streamDuplexOptional != true)
					throw FetchError.typeError("RequestInit: duplex option is required when sending a body.");
				if (keepalive)
					throw FetchError.typeError("Cannot construct a Request with keepalive and a ReadableStream body.");
				data = null;
				hasBodyFlag = true;
			} else {
				data = resolveBody(method, headers, init);
				hasBodyFlag = data != null;
			}
		} else if (input.bodyUsed) {
			throw FetchError.typeError("Cannot construct a Request with a Request object that has already been used.");
		} else if (input.bodyStream != null) {
			if (method == "GET" || method == "HEAD")
				throw FetchError.typeError("Request with GET/HEAD method cannot have body");
			if (keepalive)
				throw FetchError.typeError("Cannot construct a Request with keepalive and a ReadableStream body.");
			data = null;
			hasBodyFlag = true;
		} else if (input.data != null) {
			if (method == "GET" || method == "HEAD")
				throw FetchError.typeError("Request with GET/HEAD method cannot have body");
			input.bodyUsed = true;
			data = copyBytes(input.data);
			input.data = null;
			hasBodyFlag = true;
		} else {
			data = null;
			hasBodyFlag = false;
		}
		var r = makeInternal(input.url, method, headers, data, input.destination, referrer, referrerPolicy, mode, credentials, cache, redirect, integrity,
			keepalive, input.isReloadNavigation, input.isHistoryNavigation, signal, baseUrl, sigFactory, ca, input.blobEntry);
		r.hasBodyFlag = hasBodyFlag;
		return r;
	}

	@:noCompletion static function makeInternal(url:String, method:String, headers:Headers, data:Null<Bytes>, destination:String, referrer:String,
			referrerPolicy:String, mode:String, credentials:String, cache:String, redirect:String, integrity:String, keepalive:Bool,
			isReloadNavigation:Bool, isHistoryNavigation:Bool, signal:Null<Abortable>, baseUrl:Null<String>,
			signalFactory:Null<(Null<Abortable>) -> Null<Abortable>>, ca:Null<String>, ?blobEntry:Null<Blob>):Request {
		var r:Request = Type.createEmptyInstance(Request);
		r.url = url;
		r.method = method;
		r.headers = headers;
		r.destination = destination;
		r.referrer = referrer;
		r.referrerPolicy = referrerPolicy;
		r.mode = mode;
		r.credentials = credentials;
		r.cache = cache;
		r.redirect = redirect;
		r.integrity = integrity;
		r.keepalive = keepalive;
		r.isReloadNavigation = isReloadNavigation;
		r.isHistoryNavigation = isHistoryNavigation;
		r.signal = signal;
		r.baseUrl = baseUrl;
		r.signalFactory = signalFactory;
		r.ca = ca;
		r.blobEntry = blobEntry;
		r.duplex = "half";
		r.data = data;
		r.sourceBytes = data;
		r.bodyStream = null;
		r.hasBodyFlag = data != null;
		r.bodyUsed = false;
		r.script = null;
		return r;
	}

	public function clone():Request {
		if (bodyUsed) throw FetchError.typeError("Request body is already used");
		var clonedSignal = signalFactory != null ? signalFactory(signal) : signal;
		return makeInternal(url, method, headers.clone(headers.guard), data == null ? null : copyBytes(data), destination, referrer, referrerPolicy, mode,
			credentials, cache, redirect, integrity, keepalive, isReloadNavigation, isHistoryNavigation, clonedSignal, baseUrl, signalFactory, ca, blobEntry);
	}

	@:noCompletion public function cloneWithoutBody():Request {
		var clonedSignal = signalFactory != null ? signalFactory(signal) : signal;
		return makeInternal(url, method, headers.clone(headers.guard), null, destination, referrer, referrerPolicy, mode, credentials, cache, redirect,
			integrity, keepalive, isReloadNavigation, isHistoryNavigation, clonedSignal, baseUrl, signalFactory, ca, blobEntry);
	}

	public function bytes():Task<Bytes> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		return Task.resolved(consumeBytes());
	}

	public function arrayBuffer():Task<Bytes>
		return bytes();

	public function text():Task<String> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		return Task.resolved(decodeUtf8(consumeBytes()));
	}

	public function blob():Task<Blob> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		var b = consumeBytes();
		var mime = BodyCodec.extractMimeType(headers);
		return Task.resolved(Blob.fromBytes(b, mime != null ? MimeType.asciiLower(mime.serialize()) : "", false));
	}

	public function formData():Task<FormData> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		var b = consumeBytes();
		try {
			return Task.resolved(BodyCodec.parseFormData(b, headers));
		} catch (e:haxe.Exception) {
			return Task.rejected(e);
		}
	}

	public function json():Task<Dynamic> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		var raw = decodeUtf8(consumeBytes());
		try {
			return Task.resolved(Json.parse(raw));
		} catch (e:Dynamic) {
			return Task.rejected(FetchError.syntaxError(Std.string(e)));
		}
	}

	@:noCompletion public function hasBody():Bool
		return hasBodyFlag || data != null || bodyStream != null;

	@:noCompletion public function consumeBytes():Bytes {
		if (bodyUsed) throw FetchError.typeError("Body has already been consumed");
		if (data == null) return Bytes.alloc(0);
		bodyUsed = true;
		var out = copyBytes(data);
		data = null;
		sourceBytes = null;
		return out;
	}

	@:noCompletion public function takeData():Null<Bytes> {
		var d = data;
		data = null;
		return d;
	}

	@:noCompletion public function setResolvedBody(b:Bytes):Void {
		data = b;
		sourceBytes = b;
		bodyStream = null;
		hasBodyFlag = true;
	}

	@:noCompletion public function markBodyUsed():Void {
		bodyUsed = true;
		sourceBytes = null;
	}

	@:noCompletion public function peekBody():Null<Bytes>
		return data;

	@:noCompletion public static function normalizeMethod(method:String):String {
		if (!Headers.isValidName(method)) throw FetchError.typeError('Invalid HTTP method: "$method"');
		var upper = method.toUpperCase();
		if (upper == "CONNECT" || upper == "TRACE" || upper == "TRACK")
			throw FetchError.typeError('Forbidden HTTP method: "$method"');
		return switch upper {
			case "DELETE" | "GET" | "HEAD" | "OPTIONS" | "POST" | "PUT": upper;
			case _: method;
		}
	}

	static inline function isCorsSafelistedMethod(method:String):Bool
		return method == "GET" || method == "HEAD" || method == "POST";

	static function validateMode(mode:String, fromInit:Bool):String {
		if (fromInit && mode == "navigate")
			throw FetchError.typeError("Cannot construct a Request with a RequestMode of 'navigate'.");
		return switch mode {
			case "same-origin" | "no-cors" | "cors" | "navigate": mode;
			case _: throw FetchError.typeError('Invalid request mode: "$mode"');
		}
	}

	static function validateCredentials(credentials:String):String {
		return switch credentials {
			case "omit" | "same-origin" | "include": credentials;
			case _: throw FetchError.typeError('Invalid credentials mode: "$credentials"');
		}
	}

	static function validateCache(cache:String):String {
		return switch cache {
			case "default" | "no-store" | "reload" | "no-cache" | "force-cache" | "only-if-cached": cache;
			case _: throw FetchError.typeError('Invalid cache mode: "$cache"');
		}
	}

	static function validateRedirect(redirect:String):String {
		return switch redirect {
			case "follow" | "error" | "manual": redirect;
			case _: throw FetchError.typeError('Invalid redirect mode: "$redirect"');
		}
	}

	static function validatePriority(priority:String):String {
		return switch priority {
			case "high" | "low" | "auto": priority;
			case _: throw FetchError.typeError('Invalid request priority: "$priority"');
		}
	}

	static function validateReferrerPolicy(policy:String):String {
		return switch policy {
			case "" | "no-referrer" | "no-referrer-when-downgrade" | "same-origin" | "origin" | "strict-origin" | "origin-when-cross-origin" |
				"strict-origin-when-cross-origin" | "unsafe-url":
				policy;
			case _:
				throw FetchError.typeError('Invalid referrerPolicy: "$policy"');
		}
	}

	static function resolveReferrer(raw:Null<String>, baseParsed:Null<Url>, fallback:String):String {
		if (raw == null) return fallback;
		if (raw == "") return "";
		var parsed = Url.parse(raw, baseParsed);
		if (parsed == null) throw FetchError.typeError('Invalid referrer URL: "$raw"');
		if (parsed.scheme == "about" && parsed.pathname() == "client") return "about:client";
		if (baseParsed != null && parsed.origin() != baseParsed.origin()) return "about:client";
		return parsed.href();
	}

	static function isInitNonEmpty(init:Null<RequestInit>):Bool {
		if (init == null) return false;
		if (init.isNonEmpty == true) return true;
		return init.method != null || init.headers != null || init.headerMap != null || init.headerPairs != null || init.body != null || init.text != null
			|| init.referrer != null || init.referrerPolicy != null || init.mode != null || init.credentials != null || init.cache != null
			|| init.redirect != null || init.integrity != null || init.keepalive != null || init.duplex != null || init.priority != null
			|| init.signal != null || init.clearSignal == true || init.clearBody == true || init.hasStreamBody == true;
	}

	static function buildHeaders(init:Null<RequestInit>, guard:HeadersGuard):Headers {
		var h = new Headers();
		h.guard = guard;
		if (init == null) return h;
		if (init.headers != null) {
			h.fill(init.headers.rawPairs());
		} else if (init.headerPairs != null) {
			h.fill(init.headerPairs);
		} else if (init.headerMap != null) {
			for (k => v in init.headerMap)
				h.append(k, v);
		}
		return h;
	}

	static function resolveBody(method:String, headers:Headers, init:Null<RequestInit>):Null<Bytes> {
		if (init == null || (init.body == null && init.text == null)) return null;
		if (method == "GET" || method == "HEAD")
			throw FetchError.typeError("Request with GET/HEAD method cannot have body");
		if (init.body != null) {
			if (init.bodyContentType != null && !headers.has("content-type"))
				headers.append("content-type", init.bodyContentType);
			return copyBytes(init.body);
		}
		var ct = init.bodyContentType ?? "text/plain;charset=UTF-8";
		if (!headers.has("content-type")) headers.append("content-type", ct);
		return Bytes.ofString(init.text ?? "");
	}

	@:noCompletion public static function copyBytes(src:Bytes):Bytes {
		var dst = Bytes.alloc(src.length);
		if (src.length > 0) dst.blit(0, src, 0, src.length);
		return dst;
	}

	// WHATWG Encoding "UTF-8 decode": strip leading UTF-8 BOM and replace invalid
	// byte sequences with U+FFFD.
	@:noCompletion public static function decodeUtf8(b:Bytes):String
		return new TextDecoder("utf-8").decode(b);
}
