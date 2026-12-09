package helder.js.dom;

import haxe.Exception;
import haxe.ds.ObjectMap;
import haxe.exceptions.CancellationException;
import haxe.io.Bytes;
import helder.core.async.Task;
import helder.engine.dom.AbortSignal;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Exotics;
import helder.js.Interop;
import helder.js.Json;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Strings;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.fetch.Abortable;
import helder.web.fetch.Abortable.FetchError;
import helder.web.fetch.BodyCodec;
import helder.web.fetch.Fetch;
import helder.web.fetch.Headers;
import helder.web.fetch.Request;
import helder.web.fetch.Request.RequestInit;
import helder.web.fetch.Response;
import helder.web.fetch.Response.ResponseInit;
import helder.web.file.Blob;
import helder.web.file.File;
import helder.web.file.MimeType;
import helder.web.xhr.FormData;

@:structInit
private class HeadersIterState {
	public var headers:Headers;
	public var kind:Int; // 0 = entries, 1 = keys, 2 = values
	public var index:Int;
}

// The Fetch Standard as a script sees it: fetch(), Headers, Request, Response,
// bound from helder.web.fetch through WebBind and installed lazily by the
// "fetch" group (helder.js.Groups).
@:access(helder.js.Builtins)
@:access(helder.js.Json)
@:access(helder.js.Promises)
@:access(helder.js.Strings)
class Fetches {
	static var HeadersIteratorProto:Null<JsObject> = null;
	static final headerIters = new ObjectMap<JsObject, HeadersIterState>();
	// Optional ServiceWorker fetch interceptor (wired by ServiceWorkers.setup() only when installed).
	public static var intercept:Null<Request->Null<Dynamic>> = null;

	@:world.links("fetch")
	public static function setup() {
		Bind.guards.push(e -> {
			if (!Std.isOfType(e, FetchError)) return false;
			throw jsError(e);
		});

		// Ensure FormData is installed and upgraded to work with helder.web.file.Blob / File.
		Builtins.installXhr();
		upgradeFormDataForFileApi();

		var hp = WebBind.iface("Headers", null, Headers, 0, (a, nt) -> {
			var h = parseHeaders(arg(a, 0));
			return h.script = new JsDom(protoFor(nt, "Headers"), h);
		});

		// Live Headers Iterator prototype (WHATWG WebIDL pair iterator).
		var iterProto = new JsObject(Builtins.IteratorProto ?? Builtins.ObjectProto);
		iterProto.setOwn(Symbols.toStringTag, "Headers Iterator", Attr.HIDDEN | Attr.READONLY);
		iterProto.setOwn("next", Builtins.native("next", 0, (t, _, _) -> {
			if (!isObject(t)) return error("TypeError", "Illegal invocation");
			var state = headerIters.get(cast t);
			if (state == null) return error("TypeError", "Illegal invocation");
			var entries = state.headers.sortedEntries();
			var res = new JsObject(Builtins.ObjectProto);
			if (state.index >= entries.length) {
				res.setOwn("value", undef(), 0);
				res.setOwn("done", true, 0);
				return res;
			}
			var e = entries[state.index++];
			var val:Dynamic = switch state.kind {
				case 1: (e[0] : Dynamic);
				case 2: (e[1] : Dynamic);
				case _: array([(e[0] : Dynamic), (e[1] : Dynamic)]);
			};
			res.setOwn("value", val, 0);
			res.setOwn("done", false, 0);
			return res;
		}), 0);
		HeadersIteratorProto = iterProto;

		op(hp, "entries", 0, (t, _) -> makeHeadersIterator(self(t, Headers), 0));
		op(hp, "keys", 0, (t, _) -> makeHeadersIterator(self(t, Headers), 1));
		op(hp, "values", 0, (t, _) -> makeHeadersIterator(self(t, Headers), 2));
		hp.setOwn(Symbols.iterator, hp.getOwn("entries"), Attr.HIDDEN);
		op(hp, "forEach", 1, (t, a) -> {
			var h = self(t, Headers), fn = a[0];
			if (!isCallable(fn)) return error("TypeError", "Failed to execute 'forEach' on 'Headers': parameter 1 is not of type 'Function'.");
			var thisArg = arg(a, 1);
			var i = 0;
			while (true) {
				var entries = h.sortedEntries();
				if (i >= entries.length) break;
				var e = entries[i++];
				call(fn, thisArg, [e[1], e[0], t]);
			}
			return undef();
		});

		var rp = WebBind.iface("Request", null, Request, 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'Request': 1 argument required, but only 0 present.");
			var req = buildRequest(a[0], arg(a, 1));
			return req.script = new JsDom(protoFor(nt, "Request"), req);
		});
		attr(rp, "body", t -> ensureRequestStream(self(t, Request)));
		attr(rp, "bodyUsed", t -> isRequestBodyUsed(self(t, Request)));
		op(rp, "clone", 0, (t, _) -> cloneRequest(self(t, Request)));
		installBodyMethods(rp, Request, ensureRequestStream, _ -> null, isRequestBodyUsed, r -> r.markBodyUsed(), r -> r.headers);

		var sp = WebBind.iface("Response", null, Response, 0, (a, nt) -> {
			var res = buildResponse(arg(a, 0), arg(a, 1));
			return res.script = new JsDom(protoFor(nt, "Response"), res);
		});
		attr(sp, "body", t -> ensureResponseStream(self(t, Response)));
		attr(sp, "bodyUsed", t -> isResponseBodyUsed(self(t, Response)));
		op(sp, "clone", 0, (t, _) -> cloneResponse(self(t, Response)));
		installBodyMethods(sp, Response, ensureResponseStream, r -> r.abortSignal, isResponseBodyUsed, r -> r.markBodyUsed(), r -> r.headers);

		var resCtor:JsObject = Builtins.globals.get("Response");
		resCtor.setOwn("error", Builtins.native("error", 0, (_, _, _) -> guard(() -> wrap(Response.error()))), 0);
		resCtor.setOwn("redirect", Builtins.native("redirect", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'redirect' on 'Response': 1 argument required, but only 0 present.");
			return guard(() -> {
				var status = absent(arg(a, 1)) ? 302 : long(a[1]);
				wrap(Response.redirect(str(a[0]), status, currentBaseUrl()));
			});
		}), 0);
		resCtor.setOwn("json", Builtins.native("json", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'json' on 'Response': 1 argument required, but only 0 present.");
			return guard(() -> {
				var encoded = Json.stringify(a[0], undef(), undef());
				if (absent(encoded) || !Std.isOfType(encoded, String))
					return error("TypeError", "Value is not JSON serializable");
				var init = parseResponseInit(arg(a, 1));
				init.bodyContentType = "application/json";
				var res = new Response(Bytes.ofString(cast encoded), init);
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
			// (connect-src and the rest: main fetch's request check, a network error where blocked)
			if (Csps.blocks(req.destination, req.url)) return rejected(Builtins.makeError("TypeError", "Failed to fetch"));
			if (req.bodyStream != null) {
				var out = new Promises.JsPromise(Promises.PromiseProto);
				var bytesP = Streams.readAllBytes(req.bodyStream, req.signal);
				Promises.observe(bytesP, rawBytes -> {
					req.setResolvedBody(cast rawBytes);
					if (intercept != null) {
						var swRes = intercept(req);
						if (swRes != null) {
							Promises.observe(Promises.resolved(swRes), v -> Promises.resolve(out, v), e -> Promises.reject(out, e));
							return;
						}
					}
					var task = Fetch.fetchRequest(req);
					out.canceller = () -> task.cancel();
					task.onCompletion((res, err) -> {
						if (err == null) Promises.resolve(out, wrap(res)) else Promises.reject(out, jsError(err));
					});
				}, err -> Promises.reject(out, err));
				return out;
			}
			if (intercept != null) {
				var swRes = intercept(req);
				if (swRes != null) return swRes;
			}
			return taskToPromise(Fetch.fetchRequest(req), res -> wrap(res));
		}));

		Builtins.publish();
	}

	static function ensureRequestStream(r:Request):Dynamic {
		if (r.bodyStream != null) return r.bodyStream;
		if (!r.hasBody()) return null;
		var d = r.takeData();
		if (d != null) return r.bodyStream = Streams.createBytesStream(d, null);
		return r.bodyStream = Streams.createUsedBytesStream();
	}

	static function ensureResponseStream(r:Response):Dynamic {
		if (r.bodyStream != null) return r.bodyStream;
		if (!r.hasBody()) return null;
		var d = r.takeData();
		if (d != null) return r.bodyStream = Streams.createBytesStream(d, r.abortSignal);
		return r.bodyStream = Streams.createUsedBytesStream();
	}

	static function isRequestBodyUsed(r:Request):Bool
		return r.bodyUsed || (r.bodyStream != null && Streams.isDisturbed(r.bodyStream));

	static function isResponseBodyUsed(r:Response):Bool
		return r.bodyUsed || (r.bodyStream != null && Streams.isDisturbed(r.bodyStream));

	static function cloneRequest(r:Request):Dynamic {
		if (isRequestBodyUsed(r) || (r.bodyStream != null && Streams.isUnusable(r.bodyStream)))
			return error("TypeError", "Request body is already used");
		if (r.bodyStream != null) {
			var branches = Streams.teeStream(r.bodyStream);
			var cloned = r.cloneWithoutBody();
			r.bodyStream = branches[0];
			r.hasBodyFlag = true;
			cloned.bodyStream = branches[1];
			cloned.hasBodyFlag = true;
			return wrap(cloned);
		}
		return wrap(r.clone());
	}

	static function cloneResponse(r:Response):Dynamic {
		if (isResponseBodyUsed(r) || (r.bodyStream != null && Streams.isUnusable(r.bodyStream)))
			return error("TypeError", "Response body is already used");
		if (r.bodyStream != null) {
			var branches = Streams.teeStream(r.bodyStream);
			var cloned = r.cloneWithoutBody();
			r.bodyStream = branches[0];
			r.hasBodyFlag = true;
			cloned.bodyStream = branches[1];
			cloned.hasBodyFlag = true;
			return wrap(cloned);
		}
		return wrap(r.clone());
	}

	static function makeHeadersIterator(h:Headers, kind:Int):JsObject {
		var it = new JsObject(HeadersIteratorProto ?? Builtins.ObjectProto);
		headerIters.set(it, {headers: h, kind: kind, index: 0});
		return it;
	}

	static function installBodyMethods<T>(proto:JsObject, cls:Class<T>, ensureStream:T->Dynamic, getSignal:T->Null<Abortable>, isUsed:T->Bool,
			markUsed:T->Void, getHeaders:T->Headers) {
		function run(t:Dynamic, f:(Bytes, Headers)->Dynamic):Dynamic {
			if (!Std.isOfType(t, JsDom) || !Std.isOfType((t : JsDom).target, cls))
				return rejected(Builtins.makeError("TypeError", "Illegal invocation"));
			var target:T = cast (t : JsDom).target;
			try {
				if (isUsed(target))
					return rejected(Builtins.makeError("TypeError", "Body has already been consumed"));
				var sig = getSignal(target);
				if (sig != null && sig.aborted)
					return rejected(jsError(FetchError.abort(sig.reason)));
				var stream = ensureStream(target);
				if (stream == null)
					return Promises.resolved(f(Bytes.alloc(0), getHeaders(target)));
				if (Streams.isUnusable(stream))
					return rejected(Builtins.makeError("TypeError", "Body has already been used or is locked"));
				var bytesP = Streams.readAllBytes(stream, sig);
				markUsed(target);
				var out = new Promises.JsPromise(Promises.PromiseProto);
				Promises.observe(bytesP, rawBytes -> {
					try {
						Promises.resolve(out, f(cast rawBytes, getHeaders(target)));
					} catch (e:Exception) {
						Promises.reject(out, jsError(e));
					} catch (e:Dynamic) {
						Promises.reject(out, e);
					}
				}, err -> Promises.reject(out, err));
				return out;
			} catch (e:Exception) {
				return rejected(jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
		}
		proto.setOwn("text", Builtins.native("text", 0, (t, _, _) -> run(t, (b, _) -> Request.decodeUtf8(b))), 0);
		proto.setOwn("bytes", Builtins.native("bytes", 0, (t, _, _) -> run(t, (b, _) -> TypedArrays.ofBytes(b))), 0);
		proto.setOwn("arrayBuffer", Builtins.native("arrayBuffer", 0, (t, _, _) -> run(t, (b, _) -> toArrayBuffer(b))), 0);
		proto.setOwn("json", Builtins.native("json", 0, (t, _, _) -> run(t, (b, _) -> new Json(Request.decodeUtf8(b)).document())), 0);
		proto.setOwn("blob", Builtins.native("blob", 0, (t, _, _) -> run(t, (b, h) -> {
			var mime = BodyCodec.extractMimeType(h);
			return wrap(Blob.fromBytes(b, mime != null ? MimeType.asciiLower(mime.serialize()) : "", false, false));
		})), 0);
		proto.setOwn("formData", Builtins.native("formData", 0, (t, _, _) -> run(t, (b, h) -> {
			return wrap(BodyCodec.parseFormData(b, h));
		})), 0);
		proto.setOwn("textStream", Builtins.native("textStream", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsDom) || !Std.isOfType((t : JsDom).target, cls))
				return error("TypeError", "Illegal invocation");
			var target:T = cast (t : JsDom).target;
			if (isUsed(target))
				return error("TypeError", "Body has already been consumed");
			var stream = ensureStream(target);
			if (Builtins.globals.get("TextDecoderStream") == null) Builtins.installStreams();
			if (stream == null)
				return Streams.createBytesStream(Bytes.alloc(0), null);
			if (Streams.isUnusable(stream))
				return error("TypeError", "Body has already been used or is locked");
			var tdsCtor = Builtins.globals.get("TextDecoderStream");
			var tds = construct(tdsCtor, [], tdsCtor);
			var pipeThrough = getNamed(stream, "pipeThrough");
			var result = call(pipeThrough, stream, [tds]);
			markUsed(target);
			return result;
		}), 0);
	}

	// Upgrades Xhrs's FormData prototype so FormData accepts helder.web.file.Blob / File
	// and returns real File instances (extending Blob) from get/getAll/entries/values/forEach.
	static function upgradeFormDataForFileApi():Void {
		if (!protos.exists("FormData")) return;
		var fp = proto("FormData");
		var origAppend = fp.getOwn("append");
		var origSet = fp.getOwn("set");

		op(fp, "append", 2, (t, a) -> {
			var fd = self(t, FormData);
			var blob = Files.extractBlob(a[1]);
			if (blob != null) {
				var name = str(a[0]);
				var isFile = Std.isOfType(blob, File);
				var hasFilename = !absent(arg(a, 2));
				var defaultName = isFile ? (cast blob : File).name : "blob";
				var fn = hasFilename ? str(a[2]) : defaultName;
				var jsFile:Dynamic = if (!hasFilename && isFile) a[1] else if (hasFilename && isFile) {
					var origFile:File = cast blob;
					wrap(File.fromFileBytes(blob.data, fn, blob.type, origFile.lastModified, false));
				} else null;
				fd.appendBytes(name, blob.data, fn, blob.type, jsFile);
				return undef();
			}
			return call(origAppend, t, a);
		});
		op(fp, "set", 2, (t, a) -> {
			var fd = self(t, FormData);
			var blob = Files.extractBlob(a[1]);
			if (blob != null) {
				var name = str(a[0]);
				var isFile = Std.isOfType(blob, File);
				var hasFilename = !absent(arg(a, 2));
				var defaultName = isFile ? (cast blob : File).name : "blob";
				var fn = hasFilename ? str(a[2]) : defaultName;
				var jsFile:Dynamic = if (!hasFilename && isFile) a[1] else if (hasFilename && isFile) {
					var origFile:File = cast blob;
					wrap(File.fromFileBytes(blob.data, fn, blob.type, origFile.lastModified, false));
				} else null;
				fd.setBytes(name, blob.data, fn, blob.type, jsFile);
				return undef();
			}
			return call(origSet, t, a);
		});
		op(fp, "get", 1, (t, a) -> {
			var e = self(t, FormData).getEntry(str(a[0]));
			return e == null ? null : wrapFormEntry(e);
		});
		op(fp, "getAll", 1, (t, a) -> array([for (e in self(t, FormData).getAllEntries(str(a[0]))) wrapFormEntry(e)]));
		op(fp, "entries", 0, (t, _) -> makeFormFileIterator(self(t, FormData), 0));
		op(fp, "keys", 0, (t, _) -> makeFormFileIterator(self(t, FormData), 1));
		op(fp, "values", 0, (t, _) -> makeFormFileIterator(self(t, FormData), 2));
		fp.setOwn(Symbols.iterator, fp.getOwn("entries"), Attr.HIDDEN);
		op(fp, "forEach", 1, (t, a) -> {
			var fd = self(t, FormData), fn = a[0];
			if (!isCallable(fn)) return error("TypeError", "Failed to execute 'forEach' on 'FormData': parameter 1 is not of type 'Function'.");
			var thisArg = arg(a, 1);
			var i = 0;
			var list = fd.liveEntries();
			while (i < list.length) {
				var e = list[i];
				i++;
				call(fn, thisArg, [wrapFormEntry(e), e.name, t]);
			}
			return undef();
		});
	}

	static function wrapFormEntry(e:FormDataEntry):Dynamic {
		if (!e.isFile) return e.value ?? "";
		if (e.jsFile != null) return e.jsFile;
		var bytes = e.bytes ?? Bytes.alloc(0);
		var f = File.fromFileBytes(bytes, e.filename ?? "blob", e.contentType ?? "", null, true);
		return e.jsFile = wrap(f);
	}

	static function makeFormFileIterator(fd:FormData, kind:Int):JsObject {
		var index = 0;
		var it = new JsObject(Builtins.IteratorProto ?? Builtins.ObjectProto);
		it.setOwn("next", Builtins.native("next", 0, (_, _, _) -> {
			var list = fd.liveEntries();
			var res = new JsObject(Builtins.ObjectProto);
			if (index >= list.length) {
				res.setOwn("value", undef(), 0);
				res.setOwn("done", true, 0);
				return res;
			}
			var e = list[index++];
			var val:Dynamic = switch kind {
				case 1: (e.name : Dynamic);
				case 2: wrapFormEntry(e);
				case _: array([(e.name : Dynamic), wrapFormEntry(e)]);
			};
			res.setOwn("value", val, 0);
			res.setOwn("done", false, 0);
			return res;
		}), 0);
		return it;
	}

	static function parseHeaders(init:Dynamic):Headers {
		var h = new Headers();
		if (absent(init)) return h;
		if (init == null || !isObject(init))
			return error("TypeError", "Failed to construct 'Headers': The provided value is not of type '(record<ByteString, ByteString> or sequence<sequence<ByteString>>)'.");

		// Check [Symbol.iterator] BEFORE fast-pathing Headers so overridden iterators work.
		var it = getNamed(init, Symbols.iterator);
		if (!absent(it) && it != null) {
			if (!isCallable(it))
				return error("TypeError", "Failed to construct 'Headers': Iterator is not callable.");
			for (entry in sequence(init)) {
				var pair = sequence(entry);
				if (pair.length != 2)
					return error("TypeError", "Failed to construct 'Headers': All headers must be name/value pairs.");
				h.append(str(pair[0]), str(pair[1]));
			}
			return h;
		}

		// WebIDL record<ByteString, ByteString> conversion: preserves Proxy trap
		// order (ownKeys -> getOwnPropertyDescriptor -> key ByteString check -> get -> value ByteString check)
		// and fills Headers only after converting the record.
		var obj:JsObject = cast init;
		var pairs:Array<Array<String>> = [];
		if (obj.bits & JsObject.PROXY != 0) {
			for (k in Exotics.keys(obj)) {
				var desc = Exotics.own(obj, k);
				if (absent(desc) || desc == null) continue;
				if (!bool(getNamed(desc, "enumerable"))) continue;
				if (Symbols.isSymbolKey(k))
					return error("TypeError", "Cannot convert a Symbol value to a string");
				if (!isByteString(k))
					return error("TypeError", "Cannot convert header name to ByteString");
				var val = getNamed(obj, k);
				var valStr = str(val);
				if (!isByteString(valStr))
					return error("TypeError", "Cannot convert header value to ByteString");
				pairs.push([k, valStr]);
			}
			h.fill(pairs);
			return h;
		}

		for (k in ownKeys(obj, true)) {
			if (!isByteString(k))
				return error("TypeError", "Cannot convert header name to ByteString");
			var val = getNamed(obj, k);
			var valStr = str(val);
			if (!isByteString(valStr))
				return error("TypeError", "Cannot convert header value to ByteString");
			pairs.push([k, valStr]);
		}
		var own = obj.ownNames();
		if (own != null) {
			for (n in own) {
				if (Symbols.isSymbolKey(n) && (obj.attr(n) & Attr.HIDDEN) == 0)
					return error("TypeError", "Cannot convert a Symbol value to a string");
			}
		}
		h.fill(pairs);
		return h;
	}

	static function isByteString(s:String):Bool {
		for (i in 0...s.length) {
			if (StringTools.fastCodeAt(s, i) > 0xFF) return false;
		}
		return true;
	}

	static function buildRequest(input:Dynamic, rawInit:Dynamic):Request {
		var d = dict(rawInit);
		var init:RequestInit = {};
		var hasAny = false;
		if (d != null) {
			var win = member(d, "window");
			if (!absent(win)) {
				hasAny = true;
				if (win != null)
					return error("TypeError", "Failed to construct 'Request': 'window' option must be null.");
			}
			var m = member(d, "method");
			if (!absent(m)) {
				hasAny = true;
				init.method = str(m);
			}
			var h = member(d, "headers");
			if (!absent(h)) {
				hasAny = true;
				init.headers = parseHeaders(h);
			}
			var ref = member(d, "referrer");
			if (!absent(ref)) {
				hasAny = true;
				init.referrer = usv(ref);
			}
			var refPol = member(d, "referrerPolicy");
			if (!absent(refPol)) {
				hasAny = true;
				init.referrerPolicy = str(refPol);
			}
			var mode = member(d, "mode");
			if (!absent(mode)) {
				hasAny = true;
				init.mode = str(mode);
			}
			var creds = member(d, "credentials");
			if (!absent(creds)) {
				hasAny = true;
				init.credentials = str(creds);
			}
			var cache = member(d, "cache");
			if (!absent(cache)) {
				hasAny = true;
				init.cache = str(cache);
			}
			var redir = member(d, "redirect");
			if (!absent(redir)) {
				hasAny = true;
				init.redirect = str(redir);
			}
			var integ = member(d, "integrity");
			if (!absent(integ)) {
				hasAny = true;
				init.integrity = str(integ);
			}
			var ka = member(d, "keepalive");
			if (!absent(ka)) {
				hasAny = true;
				init.keepalive = bool(ka);
			}
			var dup = member(d, "duplex");
			if (!absent(dup)) {
				hasAny = true;
				init.duplex = str(dup);
			}
			var prio = member(d, "priority");
			if (!absent(prio)) {
				hasAny = true;
				init.priority = str(prio);
			}
			var sig = member(d, "signal");
			if (!absent(sig)) {
				hasAny = true;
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
			var streamBody:Dynamic = null;
			var reqInitSource:Null<Request> = null;
			if (!absent(rawBody)) {
				hasAny = true;
				if (rawBody == null) {
					init.clearBody = true;
				} else if (Streams.isReadableStream(rawBody)) {
					if (Streams.isUnusable(rawBody))
						return error("TypeError", "Cannot construct a Request with a disturbed or locked ReadableStream.");
					init.hasStreamBody = true;
					streamBody = rawBody;
					if (Std.isOfType(d, JsDom) && Std.isOfType((d : JsDom).target, Request)) {
						reqInitSource = cast (d : JsDom).target;
						init.streamDuplexOptional = true;
					}
				} else {
					var ext = extractBody(rawBody);
					init.body = ext.bytes;
					init.bodyContentType = ext.contentType;
				}
			}
			if (hasAny) init.isNonEmpty = true;
			init.baseUrl = currentBaseUrl();
			init.signalFactory = makeDependentSignal;
			var result:Request;
			if (Std.isOfType(input, JsDom) && Std.isOfType((input : JsDom).target, Request)) {
				var inReq:Request = cast (input : JsDom).target;
				var overridesBody = init.clearBody == true || init.hasStreamBody == true || init.body != null || init.text != null;
				if (!overridesBody && (isRequestBodyUsed(inReq) || (inReq.bodyStream != null && Streams.isUnusable(inReq.bodyStream))))
					return error("TypeError", "Cannot construct a Request with a Request object that has already been used.");
				result = Request.from(inReq, init);
				if (!overridesBody && inReq.bodyStream != null) {
					transferRequestStream(inReq, result);
				}
			} else {
				result = new Request(usv(input), init);
			}
			if (streamBody != null) {
				if (reqInitSource != null && reqInitSource.bodyStream == streamBody) {
					transferRequestStream(reqInitSource, result);
				} else {
					result.bodyStream = streamBody;
				}
			}
			return result;
		}
		init.baseUrl = currentBaseUrl();
		init.signalFactory = makeDependentSignal;
		if (Std.isOfType(input, JsDom) && Std.isOfType((input : JsDom).target, Request)) {
			var inReq:Request = cast (input : JsDom).target;
			if (isRequestBodyUsed(inReq) || (inReq.bodyStream != null && Streams.isUnusable(inReq.bodyStream)))
				return error("TypeError", "Cannot construct a Request with a Request object that has already been used.");
			var result = Request.from(inReq, init);
			if (inReq.bodyStream != null) {
				transferRequestStream(inReq, result);
			}
			return result;
		}
		return new Request(usv(input), init);
	}

	static function transferRequestStream(src:Request, dst:Request):Void {
		if (src.sourceBytes != null) {
			var copy = Request.copyBytes(src.sourceBytes);
			Streams.proxyStream(src.bodyStream);
			dst.setResolvedBody(copy);
		} else {
			dst.bodyStream = Streams.proxyStream(src.bodyStream);
		}
		src.markBodyUsed();
	}

	static function makeDependentSignal(sig:Null<Abortable>):Null<Abortable> {
		if (sig != null && Std.isOfType(sig, AbortSignal))
			return AbortSignal.any([(cast sig : AbortSignal)]);
		return AbortSignal.any([]);
	}

	static function parseResponseInit(rawInit:Dynamic):ResponseInit {
		var d = dict(rawInit);
		var init:ResponseInit = {};
		if (d != null) {
			var st = member(d, "status");
			if (!absent(st)) init.status = ushort(st);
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
		var streamBody:Dynamic = null;
		if (!absent(rawBody) && rawBody != null) {
			if (Streams.isReadableStream(rawBody)) {
				if (Streams.isUnusable(rawBody))
					return error("TypeError", "Cannot construct a Response with a disturbed or locked ReadableStream.");
				init.hasStreamBody = true;
				streamBody = rawBody;
			} else {
				var ext = extractBody(rawBody);
				body = ext.bytes;
				init.bodyContentType = ext.contentType;
			}
		}
		var res = new Response(body, init);
		if (streamBody != null) res.bodyStream = streamBody;
		return res;
	}

	static function extractBody(v:Dynamic):{bytes:Bytes, contentType:Null<String>} {
		var blob = Files.extractBlob(v);
		if (blob != null) {
			return {bytes: blob.copyBytes(), contentType: blob.type != "" ? MimeType.asciiLower(blob.type) : null};
		}
		if (Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, FormData)) {
			var fd:FormData = cast (v : JsDom).target;
			var enc = fd.encodeMultipart();
			return {bytes: enc.bytes, contentType: enc.contentType};
		}
		if (Std.isOfType(v, Buffers.JsBuffer) || Std.isOfType(v, TypedArrays.JsTypedArray) || Std.isOfType(v, Buffers.JsDataView)) {
			var b = TypedArrays.bytesOf(v);
			return {bytes: b != null ? b : Bytes.alloc(0), contentType: null};
		}
		if (isObject(v) && getNamed(v, Symbols.toStringTag) == "URLSearchParams")
			return {bytes: Bytes.ofString(str(v)), contentType: "application/x-www-form-urlencoded;charset=UTF-8"};
		return {bytes: Bytes.ofString(usv(v)), contentType: "text/plain;charset=UTF-8"};
	}

	static function ushort(v:Dynamic):Int {
		var n = num(v);
		if (!Math.isFinite(n) || n == 0) return 0;
		var i = Math.ffloor(Math.abs(n)) * (n < 0 ? -1 : 1);
		var mod = i % 65536.0;
		if (mod < 0) mod += 65536.0;
		return Std.int(mod);
	}

	static function usv(v:Dynamic):String
		return (Strings.wellFormed(str(v), false) : String);

	public static function currentBaseUrl():Null<String> {
		if (Globals.realmBaseUrl != null) {
			var rb = Globals.realmBaseUrl();
			if (rb != null) return rb;
		}
		var docUrl = Dom.document != null ? Dom.document.baseUrl() : null;
		if (docUrl != null && docUrl != "" && docUrl != "about:blank") return docUrl;
		var g = Builtins.globals.get("globalThis");
		if (g != null) {
			var overrideBase = getNamed(g, "__baseURI");
			if (Std.isOfType(overrideBase, String) && (overrideBase : String) != "") return cast overrideBase;
			var loc = getNamed(g, "location");
			if (isObject(loc)) {
				var href = getNamed(loc, "href");
				if (Std.isOfType(href, String) && (href : String) != "" && (href : String) != "about:blank") return cast href;
			}
		}
		return null;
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
		if (Std.isOfType(e, haxe.ValueException)) return (cast e : haxe.ValueException).value;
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
