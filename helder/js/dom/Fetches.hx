package helder.js.dom;

import haxe.Exception;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.async.Task;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Interop;
import helder.js.Json;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.fetch.Abortable;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.Fetch;
import helder.web.fetch.Headers;
import helder.web.fetch.Request;
import helder.web.fetch.Request.RequestInit;
import helder.web.fetch.Response;
import helder.web.fetch.Response.ResponseInit;

// The Fetch Standard as a script sees it: fetch(), Headers, Request, Response,
// bound from helder.web.fetch through WebBind and installed lazily by the
// "fetch" group (helder.js.Groups).
@:access(helder.js.Builtins)
@:access(helder.js.Json)
@:access(helder.js.Promises)
class Fetches {
	@:world.links("fetch")
	public static function setup() {
		Bind.guards.push(e -> {
			if (!Std.isOfType(e, FetchError)) return false;
			throw jsError(e);
		});

		var hp = WebBind.iface("Headers", null, Headers, 0, (a, nt) -> {
			var h = parseHeaders(arg(a, 0));
			return h.script = new JsDom(protoFor(nt, "Headers"), h);
		});
		var arrValues = getNamed(Builtins.ArrayProto, "values");
		op(hp, "entries", 0, (t, _) -> call(arrValues, array([for (e in self(t, Headers).sortedEntries()) array([(e[0] : Dynamic), (e[1] : Dynamic)])]), []));
		op(hp, "keys", 0, (t, _) -> call(arrValues, array([for (e in self(t, Headers).sortedEntries()) (e[0] : Dynamic)]), []));
		op(hp, "values", 0, (t, _) -> call(arrValues, array([for (e in self(t, Headers).sortedEntries()) (e[1] : Dynamic)]), []));
		hp.setOwn(Symbols.iterator, hp.getOwn("entries"), Attr.HIDDEN);
		op(hp, "forEach", 1, (t, a) -> {
			var h = self(t, Headers), fn = a[0];
			if (!isCallable(fn)) return error("TypeError", "Failed to execute 'forEach' on 'Headers': parameter 1 is not of type 'Function'.");
			var thisArg = arg(a, 1);
			for (e in h.sortedEntries())
				call(fn, thisArg, [e[1], e[0], t]);
			return undef();
		});

		var rp = WebBind.iface("Request", null, Request, 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'Request': 1 argument required, but only 0 present.");
			var req = buildRequest(a[0], arg(a, 1));
			return req.script = new JsDom(protoFor(nt, "Request"), req);
		});
		attr(rp, "body", t -> {
			self(t, Request);
			return null;
		});
		installBodyMethods(rp, Request, r -> r.consumeBytes());

		var sp = WebBind.iface("Response", null, Response, 0, (a, nt) -> {
			var res = buildResponse(arg(a, 0), arg(a, 1));
			return res.script = new JsDom(protoFor(nt, "Response"), res);
		});
		attr(sp, "body", t -> {
			self(t, Response);
			return null;
		});
		installBodyMethods(sp, Response, r -> r.consumeBytes());

		var resCtor:JsObject = Builtins.globals.get("Response");
		resCtor.setOwn("error", Builtins.native("error", 0, (_, _, _) -> guard(() -> wrap(Response.error()))), 0);
		resCtor.setOwn("redirect", Builtins.native("redirect", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'redirect' on 'Response': 1 argument required, but only 0 present.");
			return guard(() -> {
				var status = absent(arg(a, 1)) ? 302 : long(a[1]);
				wrap(Response.redirect(str(a[0]), status));
			});
		}), 0);
		resCtor.setOwn("json", Builtins.native("json", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'json' on 'Response': 1 argument required, but only 0 present.");
			return guard(() -> {
				var encoded = Json.stringify(a[0], undef(), undef());
				if (absent(encoded) || !Std.isOfType(encoded, String))
					return error("TypeError", "Value is not JSON serializable");
				var init = parseResponseInit(arg(a, 1));
				var res = new Response(Bytes.ofString(cast encoded), init);
				if (!res.headers.has("content-type")) res.headers.set("content-type", "application/json");
				wrap(res);
			});
		}), 0);

		Builtins.globals.set("fetch", Builtins.native("fetch", 1, (_, a, _) -> {
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'fetch': 1 argument required, but only 0 present."));
			var req:Request;
			try {
				req = buildRequest(a[0], arg(a, 1));
			} catch (e:Exception) {
				return rejected(jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			return taskToPromise(Fetch.fetchRequest(req), res -> wrap(res));
		}));

		Builtins.publish();
	}

	static function installBodyMethods<T>(proto:JsObject, cls:Class<T>, consume:T->Bytes) {
		inline function run(t:Dynamic, f:Bytes->Dynamic):Dynamic {
			if (!Std.isOfType(t, JsDom) || !Std.isOfType((t : JsDom).target, cls))
				return rejected(Builtins.makeError("TypeError", "Illegal invocation"));
			var target:T = cast (t : JsDom).target;
			try {
				var bytes = consume(target);
				return Promises.resolved(f(bytes));
			} catch (e:Exception) {
				return rejected(jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
		}
		proto.setOwn("text", Builtins.native("text", 0, (t, _, _) -> run(t, b -> Request.decodeUtf8(b))), 0);
		proto.setOwn("bytes", Builtins.native("bytes", 0, (t, _, _) -> run(t, b -> TypedArrays.ofBytes(b))), 0);
		proto.setOwn("arrayBuffer", Builtins.native("arrayBuffer", 0, (t, _, _) -> run(t, b -> toArrayBuffer(b))), 0);
		proto.setOwn("json", Builtins.native("json", 0, (t, _, _) -> run(t, b -> new Json(Request.decodeUtf8(b)).document())), 0);
	}

	static function parseHeaders(init:Dynamic):Headers {
		var h = new Headers();
		if (absent(init) || init == null) return h;
		if (!isObject(init)) return error("TypeError", "Failed to construct 'Headers': The provided value is not of type '(record<ByteString, ByteString> or sequence<sequence<ByteString>>)'.");
		if (Std.isOfType(init, JsDom) && Std.isOfType((init : JsDom).target, Headers)) {
			var src:Headers = cast (init : JsDom).target;
			for (pair in src.rawPairs())
				h.append(pair[0], pair[1]);
			return h;
		}
		var it = getNamed(init, Symbols.iterator);
		if (!absent(it) && it != null) {
			for (entry in sequence(init)) {
				var pair = sequence(entry);
				if (pair.length != 2)
					return error("TypeError", "Failed to construct 'Headers': All headers must be name/value pairs.");
				h.append(str(pair[0]), str(pair[1]));
			}
			return h;
		}
		for (k in keys(init))
			h.append(str(k), str(get(init, k)));
		return h;
	}

	static function buildRequest(input:Dynamic, rawInit:Dynamic):Request {
		var d = dict(rawInit);
		var init:RequestInit = {};
		var extractedContentType:Null<String> = null;
		if (d != null) {
			var m = member(d, "method");
			if (!absent(m)) init.method = str(m);
			var redir = member(d, "redirect");
			if (!absent(redir)) init.redirect = str(redir);
			var h = member(d, "headers");
			if (!absent(h)) init.headers = parseHeaders(h);
			var sig = member(d, "signal");
			if (!absent(sig)) {
				if (sig == null) {
					init.signal = null;
					init.clearSignal = true;
				} else if (Std.isOfType(sig, JsDom) && Std.isOfType((sig : JsDom).target, Abortable)) {
					init.signal = cast (sig : JsDom).target;
				} else {
					return error("TypeError", "Failed to construct 'Request': member signal is not of type AbortSignal.");
				}
			}
			var rawBody = member(d, "body");
			if (!absent(rawBody) && rawBody != null) {
				var ext = extractBody(rawBody);
				init.body = ext.bytes;
				extractedContentType = ext.contentType;
			}
		}
		var req:Request;
		if (Std.isOfType(input, JsDom) && Std.isOfType((input : JsDom).target, Request)) {
			req = Request.from(cast (input : JsDom).target, d == null ? null : init);
		} else {
			req = new Request(str(input), d == null ? null : init);
		}
		if (extractedContentType != null && !req.headers.has("content-type"))
			req.headers.set("content-type", extractedContentType);
		return req;
	}

	static function parseResponseInit(rawInit:Dynamic):ResponseInit {
		var d = dict(rawInit);
		var init:ResponseInit = {};
		if (d != null) {
			var st = member(d, "status");
			if (!absent(st)) init.status = long(st);
			var stText = member(d, "statusText");
			if (!absent(stText)) init.statusText = str(stText);
			var h = member(d, "headers");
			if (!absent(h)) init.headers = parseHeaders(h);
		}
		return init;
	}

	static function buildResponse(rawBody:Dynamic, rawInit:Dynamic):Response {
		var init = parseResponseInit(rawInit);
		var body:Null<Bytes> = null;
		var contentType:Null<String> = null;
		if (!absent(rawBody) && rawBody != null) {
			var ext = extractBody(rawBody);
			body = ext.bytes;
			contentType = ext.contentType;
		}
		var res = new Response(body, init);
		if (contentType != null && !res.headers.has("content-type"))
			res.headers.set("content-type", contentType);
		return res;
	}

	static function extractBody(v:Dynamic):{bytes:Bytes, contentType:Null<String>} {
		var b = TypedArrays.bytesOf(v);
		if (b != null) return {bytes: b, contentType: null};
		if (isObject(v) && getNamed(v, Symbols.toStringTag) == "URLSearchParams")
			return {bytes: Bytes.ofString(str(v)), contentType: "application/x-www-form-urlencoded;charset=UTF-8"};
		return {bytes: Bytes.ofString(str(v)), contentType: "text/plain;charset=UTF-8"};
	}

	static function toArrayBuffer(bytes:Bytes):Dynamic {
		if (Buffers.BufferProto == null) Builtins.installBuffers();
		return new Buffers.JsBuffer(Buffers.BufferProto, bytes, bytes.length, false);
	}

	static function rejected(reason:Dynamic):Promises.JsPromise {
		var p = new Promises.JsPromise(Promises.PromiseProto);
		Promises.reject(p, reason);
		return p;
	}

	static function taskToPromise<T>(task:Task<T>, convert:T->Dynamic):Promises.JsPromise {
		var p = new Promises.JsPromise(Promises.PromiseProto);
		p.canceller = () -> task.cancel();
		task.onCompletion((res, err) -> {
			if (err == null) Promises.resolve(p, convert(res)) else Promises.reject(p, jsError(err));
		});
		return p;
	}

	static function jsError(e:Exception):Dynamic {
		if (Std.isOfType(e, FetchError)) {
			var fe:FetchError = cast e;
			return switch fe.kind {
				case Type: Builtins.makeError("TypeError", fe.message);
				case Range: Builtins.makeError("RangeError", fe.message);
				case Syntax: Builtins.makeError("SyntaxError", fe.message);
				case Abort:
					if (fe.cause != null) {
						if (Std.isOfType(fe.cause, JsObject)) fe.cause else if (Std.isOfType(fe.cause, helder.engine.dom.DOMException))
							wrap(fe.cause) else Interop.toJs(fe.cause);
					} else {
						Promises.abortError();
					}
			}
		}
		if (Std.isOfType(e, CancellationException)) return Promises.abortError();
		return Builtins.makeError("Error", e.message);
	}
}
