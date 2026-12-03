package helder.web.fetch;

import haxe.Json;
import haxe.io.Bytes;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Headers.HeadersGuard;

// Options for constructing a Response.
@:typescript
typedef ResponseInit = {
	?status:Int,
	?statusText:String,
	?headers:Headers,
	?headerMap:Map<String, String>,
	?headerPairs:Array<Array<String>>,
}

// The Fetch Standard's Response interface (fetch.spec.whatwg.org, 5.5).
@:typescript
class Response {
	@:noCompletion public var script:Dynamic = null;

	public var type(default, null):String;
	public var url(default, null):String;
	public var redirected(default, null):Bool;
	public var status(default, null):Int;
	public var ok(get, never):Bool;
	public var statusText(default, null):String;
	public var headers(default, null):Headers;
	public var bodyUsed(default, null):Bool = false;

	@:noCompletion var data:Null<Bytes>;

	public function new(?body:Bytes, ?init:ResponseInit) {
		var status = init?.status ?? 200;
		if (status < 200 || status > 599) throw FetchError.rangeError('Invalid status code: $status');
		var statusText = init?.statusText ?? "";
		validateStatusText(statusText);
		if (body != null && isNullBodyStatus(status))
			throw FetchError.typeError('Response with null body status ($status) cannot have body');
		this.type = "default";
		this.url = "";
		this.redirected = false;
		this.status = status;
		this.statusText = statusText;
		this.headers = buildHeaders(init);
		this.data = body == null ? null : Request.copyBytes(body);
	}

	public static function textResponse(body:String, ?init:ResponseInit):Response {
		var res = new Response(Bytes.ofString(body), init);
		if (!res.headers.has("content-type")) res.headers.set("content-type", "text/plain;charset=UTF-8");
		return res;
	}

	public static function error():Response {
		var h = new Headers();
		h.guard = Immutable;
		return make("error", "", false, 0, "", h, null);
	}

	public static function redirect(url:String, status:Int = 302):Response {
		var parsed = Url.parse(url);
		if (parsed == null) throw FetchError.typeError('Invalid redirect URL: $url');
		if (!isRedirectStatus(status)) throw FetchError.rangeError('Invalid redirect status: $status');
		var h = new Headers();
		h.append("location", parsed.href());
		h.guard = Immutable;
		return make("default", "", false, status, "", h, null);
	}

	public static function jsonResponse(data:Dynamic, ?init:ResponseInit):Response {
		var encoded = Json.stringify(data);
		var res = new Response(Bytes.ofString(encoded), init);
		if (!res.headers.has("content-type")) res.headers.set("content-type", "application/json");
		return res;
	}

	@:noCompletion public static function make(type:String, url:String, redirected:Bool, status:Int, statusText:String, headers:Headers,
			data:Null<Bytes>):Response {
		var r:Response = Type.createEmptyInstance(Response);
		r.type = type;
		r.url = url;
		r.redirected = redirected;
		r.status = status;
		r.statusText = statusText;
		r.headers = headers;
		r.data = data;
		r.bodyUsed = false;
		r.script = null;
		return r;
	}

	function get_ok():Bool
		return status >= 200 && status <= 299;

	public function clone():Response {
		if (bodyUsed) throw FetchError.typeError("Response body is already used");
		return make(type, url, redirected, status, statusText, headers.clone(headers.guard), data == null ? null : Request.copyBytes(data));
	}

	public function bytes():Task<Bytes> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		return Task.resolved(consumeBytes());
	}

	public function arrayBuffer():Task<Bytes>
		return bytes();

	public function text():Task<String> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		return Task.resolved(Request.decodeUtf8(consumeBytes()));
	}

	public function json():Task<Dynamic> {
		if (bodyUsed) return Task.rejected(FetchError.typeError("Body has already been consumed"));
		var raw = Request.decodeUtf8(consumeBytes());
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
		var out = data == null ? Bytes.alloc(0) : Request.copyBytes(data);
		data = null;
		return out;
	}

	@:noCompletion public static inline function isNullBodyStatus(status:Int):Bool
		return status == 101 || status == 204 || status == 205 || status == 304;

	@:noCompletion public static inline function isRedirectStatus(status:Int):Bool
		return status == 301 || status == 302 || status == 303 || status == 307 || status == 308;

	static function validateStatusText(text:String):Void {
		for (i in 0...text.length) {
			var c = text.charCodeAt(i);
			if (!(c == 0x09 || (c >= 0x20 && c <= 0x7E) || (c >= 0x80 && c <= 0xFF)))
				throw FetchError.typeError("Invalid statusText");
		}
	}

	static function buildHeaders(init:Null<ResponseInit>):Headers {
		if (init == null) return new Headers();
		if (init.headers != null) return init.headers.clone();
		if (init.headerPairs != null) return new Headers(init.headerPairs);
		if (init.headerMap != null) return Headers.ofMap(init.headerMap);
		return new Headers();
	}
}
