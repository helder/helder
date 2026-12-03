package helder.web.fetch;

import haxe.Json;
import haxe.io.Bytes;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.web.fetch.Abortable.FetchError;

// Options for constructing a Request or calling Fetch.fetch.
@:typescript
typedef RequestInit = {
	?method:String,
	?headers:Headers,
	?headerMap:Map<String, String>,
	?headerPairs:Array<Array<String>>,
	?body:Bytes,
	?text:String,
	?redirect:String,
	?signal:Null<Abortable>,
	?clearSignal:Bool,
	// PEM root certificate(s) for testing HTTPS against a local CA
	?ca:String,
}

// The Fetch Standard's Request interface (fetch.spec.whatwg.org, 5.4).
@:typescript
class Request {
	@:noCompletion public var script:Dynamic = null;

	public var url(default, null):String;
	public var method(default, null):String;
	public var headers(default, null):Headers;
	public var redirect(default, null):String;
	public var signal(default, null):Null<Abortable>;
	public var bodyUsed(default, null):Bool = false;

	@:noCompletion public var ca(default, null):Null<String>;
	@:noCompletion var data:Null<Bytes>;

	public function new(input:String, ?init:RequestInit) {
		var parsed = Url.parse(input);
		if (parsed == null) throw FetchError.typeError('Failed to parse URL from $input');
		if (parsed.hasCredentials()) throw FetchError.typeError("Request cannot be constructed from a URL that includes credentials");
		this.url = parsed.href();
		this.method = normalizeMethod(init?.method ?? "GET");
		this.redirect = validateRedirect(init?.redirect ?? "follow");
		this.signal = init?.signal;
		this.ca = init?.ca;
		this.headers = buildHeaders(init);
		this.data = resolveBody(this.method, this.headers, init);
	}

	// Constructs a new Request from an existing Request, optionally overriding fields via init.
	public static function from(input:Request, ?init:RequestInit):Request {
		var method = normalizeMethod(init?.method ?? input.method);
		var redirect = validateRedirect(init?.redirect ?? input.redirect);
		var signal:Null<Abortable> = init?.clearSignal == true ? null : (init?.signal ?? input.signal);
		var ca = init?.ca ?? input.ca;
		var hasInitHeaders = init != null && (init.headers != null || init.headerMap != null || init.headerPairs != null);
		var headers = hasInitHeaders ? buildHeaders(init) : input.headers.clone();
		var hasInitBody = init != null && (init.body != null || init.text != null);
		var data:Null<Bytes>;
		if (hasInitBody) {
			data = resolveBody(method, headers, init);
		} else if (input.data != null) {
			if (input.bodyUsed) throw FetchError.typeError("Cannot construct a Request with a Request object that has already been used.");
			if (method == "GET" || method == "HEAD") {
				data = null;
			} else {
				input.bodyUsed = true;
				data = copyBytes(input.data);
			}
		} else {
			data = null;
		}
		return makeInternal(input.url, method, headers, data, redirect, signal, ca);
	}

	@:noCompletion static function makeInternal(url:String, method:String, headers:Headers, data:Null<Bytes>, redirect:String, signal:Null<Abortable>,
			ca:Null<String>):Request {
		var r:Request = Type.createEmptyInstance(Request);
		r.url = url;
		r.method = method;
		r.headers = headers;
		r.redirect = redirect;
		r.signal = signal;
		r.ca = ca;
		r.data = data;
		r.bodyUsed = false;
		r.script = null;
		return r;
	}

	public function clone():Request {
		if (bodyUsed) throw FetchError.typeError("Request body is already used");
		return makeInternal(url, method, headers.clone(), data == null ? null : copyBytes(data), redirect, signal, ca);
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
		return data != null;

	@:noCompletion public function consumeBytes():Bytes {
		if (bodyUsed) throw FetchError.typeError("Body has already been consumed");
		bodyUsed = true;
		var out = data == null ? Bytes.alloc(0) : copyBytes(data);
		data = null;
		return out;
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

	static function validateRedirect(redirect:String):String {
		return switch redirect {
			case "follow" | "error" | "manual": redirect;
			case _: throw FetchError.typeError('Invalid redirect mode: "$redirect"');
		}
	}

	static function buildHeaders(init:Null<RequestInit>):Headers {
		if (init == null) return new Headers();
		if (init.headers != null) return init.headers.clone();
		if (init.headerPairs != null) return new Headers(init.headerPairs);
		if (init.headerMap != null) return Headers.ofMap(init.headerMap);
		return new Headers();
	}

	static function resolveBody(method:String, headers:Headers, init:Null<RequestInit>):Null<Bytes> {
		if (init == null || (init.body == null && init.text == null)) return null;
		if (method == "GET" || method == "HEAD")
			throw FetchError.typeError("Request with GET/HEAD method cannot have body");
		if (init.body != null) return copyBytes(init.body);
		if (!headers.has("content-type")) headers.set("content-type", "text/plain;charset=UTF-8");
		return Bytes.ofString(init.text);
	}

	@:noCompletion public static function copyBytes(src:Bytes):Bytes {
		var dst = Bytes.alloc(src.length);
		if (src.length > 0) dst.blit(0, src, 0, src.length);
		return dst;
	}

	// WHATWG Encoding "UTF-8 decode": strip leading UTF-8 BOM (0xEF 0xBB 0xBF) if present.
	@:noCompletion public static function decodeUtf8(b:Bytes):String {
		if (b.length >= 3 && b.get(0) == 0xEF && b.get(1) == 0xBB && b.get(2) == 0xBF)
			return b.getString(3, b.length - 3);
		return b.toString();
	}
}
