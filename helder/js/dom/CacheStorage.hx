package helder.js.dom;

import haxe.Exception;
import haxe.Json;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.url.Url;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.fetch.Headers;
import helder.web.fetch.Headers.HeadersGuard;
import helder.web.fetch.Request;
import helder.web.fetch.Response;

typedef CacheQueryOptions = {
	var ignoreSearch:Bool;
	var ignoreMethod:Bool;
	var ignoreVary:Bool;
	var cacheName:Null<String>;
}

@:structInit
private class CacheEntry {
	public var url:String;
	public var method:String;
	public var reqHeaders:Array<Array<String>>;
	public var resType:String;
	public var resUrl:String;
	public var resRedirected:Bool;
	public var resStatus:Int;
	public var resStatusText:String;
	public var resHeaders:Array<Array<String>>;
	public var resBody:Null<Bytes>;
}

class CacheBucket {
	public final name:String;
	public final entries:Array<CacheEntry> = [];

	public function new(name:String) {
		this.name = name;
	}
}

class CacheStorageObj {
	public function new() {}
}

// W3C Service Workers Cache API: globalThis.caches (CacheStorage) and Cache.
// Supports in-memory storage by default and optional disk persistence via
// CacheStorage.setStorageDir(dir) (matching IndexedDb.setStorageDir).
@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.dom.Fetches)
class CacheStorage {
	static var storageDir:Null<String> = null;
	static var cacheOrder:Array<String> = [];
	static var cachesByName:Map<String, CacheBucket> = [];
	static var storageSingleton:Null<JsDom> = null;

	public static function setStorageDir(dir:Null<String>):Void {
		if (storageDir == dir) return;
		storageDir = dir;
		cacheOrder = [];
		cachesByName = [];
		if (dir != null) loadFromDisk(dir);
	}

	public static function reset():Void {
		cacheOrder = [];
		cachesByName = [];
		if (storageDir != null) persistToDisk();
	}

	public static function getGlobalObject():Null<JsDom>
		return storageSingleton;

	public static function setup():Void {
		Builtins.installFetch();

		var csProto = iface("CacheStorage", null);
		op(csProto, "open", 1, (t, a) -> {
			self(t, CacheStorageObj);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'open' on 'CacheStorage': 1 argument required, but only 0 present."));
			var name = str(a[0]);
			var bucket = cachesByName.get(name);
			if (bucket == null) {
				bucket = new CacheBucket(name);
				cachesByName.set(name, bucket);
				cacheOrder.push(name);
				persistToDisk();
			}
			return Promises.resolved(new JsDom(proto("Cache"), bucket));
		});

		op(csProto, "has", 1, (t, a) -> {
			self(t, CacheStorageObj);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'has' on 'CacheStorage': 1 argument required, but only 0 present."));
			var name = str(a[0]);
			return Promises.resolved(cachesByName.exists(name));
		});

		op(csProto, "delete", 1, (t, a) -> {
			self(t, CacheStorageObj);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'delete' on 'CacheStorage': 1 argument required, but only 0 present."));
			var name = str(a[0]);
			var existed = cachesByName.remove(name);
			if (existed) {
				cacheOrder.remove(name);
				persistToDisk();
			}
			return Promises.resolved(existed);
		});

		op(csProto, "keys", 0, (t, _) -> {
			self(t, CacheStorageObj);
			return Promises.resolved(array([for (k in cacheOrder) (k : Dynamic)]));
		});

		op(csProto, "match", 1, (t, a) -> {
			self(t, CacheStorageObj);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'match' on 'CacheStorage': 1 argument required, but only 0 present."));
			var req:Request;
			var opts:CacheQueryOptions;
			try {
				req = toRequest(a[0]);
				opts = parseQueryOptions(arg(a, 1));
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			if (opts.cacheName != null) {
				var bucket = cachesByName.get(opts.cacheName);
				if (bucket == null) return Promises.resolved(undef());
				var hit = findFirstMatch(bucket, req, opts);
				return Promises.resolved(hit != null ? materializeResponse(hit) : undef());
			}
			for (name in cacheOrder) {
				var bucket = cachesByName.get(name);
				if (bucket == null) continue;
				var hit = findFirstMatch(bucket, req, opts);
				if (hit != null) return Promises.resolved(materializeResponse(hit));
			}
			return Promises.resolved(undef());
		});

		var cProto = iface("Cache", null);

		op(cProto, "match", 1, (t, a) -> {
			var bucket = self(t, CacheBucket);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'match' on 'Cache': 1 argument required, but only 0 present."));
			var req:Request;
			var opts:CacheQueryOptions;
			try {
				req = toRequest(a[0]);
				opts = parseQueryOptions(arg(a, 1));
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			var hit = findFirstMatch(bucket, req, opts);
			return Promises.resolved(hit != null ? materializeResponse(hit) : undef());
		});

		op(cProto, "matchAll", 0, (t, a) -> {
			var bucket = self(t, CacheBucket);
			var hasReq = a.length > 0 && !absent(a[0]);
			var req:Null<Request> = null;
			var opts:CacheQueryOptions;
			try {
				if (hasReq) req = toRequest(a[0]);
				opts = parseQueryOptions(arg(a, 1));
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			var out:Array<Dynamic> = [];
			if (req == null) {
				for (entry in bucket.entries) out.push(materializeResponse(entry));
			} else {
				for (entry in bucket.entries) {
					if (entryMatches(entry, req, opts)) out.push(materializeResponse(entry));
				}
			}
			return Promises.resolved(array(out));
		});

		op(cProto, "put", 2, (t, a) -> {
			var bucket = self(t, CacheBucket);
			if (a.length < 2)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'put' on 'Cache': 2 arguments required, but only " + a.length + " present."));
			return putEntry(bucket, a[0], a[1]);
		});

		op(cProto, "add", 1, (t, a) -> {
			var bucket = self(t, CacheBucket);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'add' on 'Cache': 1 argument required, but only 0 present."));
			return addEntries(bucket, [a[0]]);
		});

		op(cProto, "addAll", 1, (t, a) -> {
			var bucket = self(t, CacheBucket);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'addAll' on 'Cache': 1 argument required, but only 0 present."));
			var list:Array<Dynamic>;
			try {
				list = sequence(a[0]);
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			return addEntries(bucket, list);
		});

		op(cProto, "delete", 1, (t, a) -> {
			var bucket = self(t, CacheBucket);
			if (a.length < 1)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'delete' on 'Cache': 1 argument required, but only 0 present."));
			var req:Request;
			var opts:CacheQueryOptions;
			try {
				req = toRequest(a[0]);
				opts = parseQueryOptions(arg(a, 1));
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			var removed = false;
			var i = 0;
			while (i < bucket.entries.length) {
				if (entryMatches(bucket.entries[i], req, opts)) {
					bucket.entries.splice(i, 1);
					removed = true;
				} else {
					i++;
				}
			}
			if (removed) persistToDisk();
			return Promises.resolved(removed);
		});

		op(cProto, "keys", 0, (t, a) -> {
			var bucket = self(t, CacheBucket);
			var hasReq = a.length > 0 && !absent(a[0]);
			var req:Null<Request> = null;
			var opts:CacheQueryOptions;
			try {
				if (hasReq) req = toRequest(a[0]);
				opts = parseQueryOptions(arg(a, 1));
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
			var out:Array<Dynamic> = [];
			if (req == null) {
				for (entry in bucket.entries) out.push(materializeRequest(entry));
			} else {
				for (entry in bucket.entries) {
					if (entryMatches(entry, req, opts)) out.push(materializeRequest(entry));
				}
			}
			return Promises.resolved(array(out));
		});

		storageSingleton = new JsDom(csProto, new CacheStorageObj());
		Builtins.globals.set("caches", storageSingleton);
	}

	static function toRequest(input:Dynamic):Request {
		return Fetches.buildRequest(input, undef());
	}

	static function parseQueryOptions(raw:Dynamic):CacheQueryOptions {
		var d = dict(raw);
		var cacheName:Null<String> = null;
		if (d != null) {
			var cn = member(d, "cacheName");
			if (!absent(cn) && cn != null) cacheName = str(cn);
		}
		return {
			ignoreSearch: memberBool(d, "ignoreSearch"),
			ignoreMethod: memberBool(d, "ignoreMethod"),
			ignoreVary: memberBool(d, "ignoreVary"),
			cacheName: cacheName
		};
	}

	static function putEntry(bucket:CacheBucket, rawReq:Dynamic, rawRes:Dynamic):JsPromise {
		var req:Request;
		try {
			req = toRequest(rawReq);
		} catch (e:Exception) {
			return rejected(Fetches.jsError(e));
		} catch (e:Dynamic) {
			return rejected(e);
		}
		if (!Std.isOfType(rawRes, JsDom) || !Std.isOfType((rawRes : JsDom).target, Response))
			return rejected(Builtins.makeError("TypeError", "Failed to execute 'put' on 'Cache': parameter 2 is not of type 'Response'."));
		var res:Response = cast (rawRes : JsDom).target;

		var parsed = Url.parse(req.url);
		if (parsed == null || (parsed.scheme != "http" && parsed.scheme != "https"))
			return rejected(Builtins.makeError("TypeError", "Request scheme '" + (parsed != null ? parsed.scheme : "") + "' is unsupported"));
		if (req.method != "GET")
			return rejected(Builtins.makeError("TypeError", "Request method '" + req.method + "' is unsupported"));
		if (res.status == 206)
			return rejected(Builtins.makeError("TypeError", "Partial response (status code 206) is unsupported"));
		if (hasVaryStar(res.headers))
			return rejected(Builtins.makeError("TypeError", "Vary header contains *"));
		if (Fetches.isResponseBodyUsed(res))
			return rejected(Builtins.makeError("TypeError", "Response body is already used"));

		var finalize = (bodyBytes:Null<Bytes>) -> {
			var entry:CacheEntry = {
				url: normalizeUrl(req.url, false),
				method: req.method,
				reqHeaders: clonePairs(req.headers.rawPairs()),
				resType: res.type,
				resUrl: res.url,
				resRedirected: res.redirected,
				resStatus: res.status,
				resStatusText: res.statusText,
				resHeaders: clonePairs(res.headers.rawPairs()),
				resBody: bodyBytes == null ? null : Request.copyBytes(bodyBytes)
			};
			// Replace existing matching entry (exact URL, method, Vary).
			var matchOpts:CacheQueryOptions = {ignoreSearch: false, ignoreMethod: false, ignoreVary: false, cacheName: null};
			var replaced = false;
			for (i in 0...bucket.entries.length) {
				if (entryMatches(bucket.entries[i], req, matchOpts)) {
					bucket.entries[i] = entry;
					replaced = true;
					break;
				}
			}
			if (!replaced) bucket.entries.push(entry);
			persistToDisk();
		};

		if (res.bodyStream != null) {
			if (Streams.isUnusable(res.bodyStream))
				return rejected(Builtins.makeError("TypeError", "Response body is already used or locked"));
			var out = new JsPromise(Promises.PromiseProto);
			var bytesP = Streams.readAllBytes(res.bodyStream, res.abortSignal);
			res.markBodyUsed();
			Promises.observe(bytesP, rawBytes -> {
				finalize(cast rawBytes);
				Promises.resolve(out, undef());
			}, err -> Promises.reject(out, err));
			return out;
		}

		var bodyBytes:Null<Bytes> = null;
		if (res.hasBody()) {
			try {
				bodyBytes = res.consumeBytes();
			} catch (e:Exception) {
				return rejected(Fetches.jsError(e));
			} catch (e:Dynamic) {
				return rejected(e);
			}
		}
		finalize(bodyBytes);
		return Promises.resolved(undef());
	}

	static function addEntries(bucket:CacheBucket, rawReqs:Array<Dynamic>):JsPromise {
		if (rawReqs.length == 0) return Promises.resolved(undef());
		var reqs:Array<Request> = [];
		try {
			for (raw in rawReqs) {
				var req = toRequest(raw);
				var parsed = Url.parse(req.url);
				if (parsed == null || (parsed.scheme != "http" && parsed.scheme != "https"))
					return rejected(Builtins.makeError("TypeError", "Request scheme is unsupported"));
				if (req.method != "GET")
					return rejected(Builtins.makeError("TypeError", "Request method '" + req.method + "' is unsupported"));
				reqs.push(req);
			}
		} catch (e:Exception) {
			return rejected(Fetches.jsError(e));
		} catch (e:Dynamic) {
			return rejected(e);
		}

		var fetchFn = Builtins.globals.get("fetch");
		if (fetchFn == null)
			return rejected(Builtins.makeError("TypeError", "fetch is not available"));

		var out = new JsPromise(Promises.PromiseProto);
		var responses:Array<Dynamic> = [for (_ in 0...reqs.length) null];
		var remaining = reqs.length;
		var failed = false;

		function commitAll() {
			var putIdx = 0;
			function nextPut() {
				if (putIdx >= reqs.length) {
					Promises.resolve(out, undef());
					return;
				}
				var i = putIdx++;
				var p = putEntry(bucket, wrap(reqs[i]), responses[i]);
				Promises.observe(p, _ -> nextPut(), err -> Promises.reject(out, err));
			}
			nextPut();
		}

		for (i in 0...reqs.length) {
			var idx = i;
			var p:Dynamic;
			try {
				p = call(fetchFn, undef(), [wrap(reqs[idx])]);
			} catch (e:Dynamic) {
				failed = true;
				Promises.reject(out, e);
				return out;
			}
			Promises.observe(Promises.resolved(p), resVal -> {
				if (failed) return;
				if (!Std.isOfType(resVal, JsDom) || !Std.isOfType((resVal : JsDom).target, Response)) {
					failed = true;
					Promises.reject(out, Builtins.makeError("TypeError", "Cache.add failed: invalid response"));
					return;
				}
				var res:Response = cast (resVal : JsDom).target;
				if (!res.ok || res.status == 206) {
					failed = true;
					Promises.reject(out, Builtins.makeError("TypeError", "Request failed with status " + res.status));
					return;
				}
				responses[idx] = resVal;
				if (--remaining == 0) commitAll();
			}, err -> {
				if (failed) return;
				failed = true;
				Promises.reject(out, err);
			});
		}
		return out;
	}

	static function findFirstMatch(bucket:CacheBucket, req:Request, opts:CacheQueryOptions):Null<CacheEntry> {
		for (entry in bucket.entries) {
			if (entryMatches(entry, req, opts)) return entry;
		}
		return null;
	}

	static function entryMatches(entry:CacheEntry, req:Request, opts:CacheQueryOptions):Bool {
		if (!opts.ignoreMethod && req.method != "GET") return false;
		if (!opts.ignoreMethod && entry.method != req.method) return false;

		var entryUrl = normalizeUrl(entry.url, opts.ignoreSearch);
		var reqUrl = normalizeUrl(req.url, opts.ignoreSearch);
		if (entryUrl != reqUrl) return false;

		if (!opts.ignoreVary) {
			var resHeaders = Headers.fromPairs(entry.resHeaders, None);
			var vary = resHeaders.get("vary");
			if (vary != null && vary != "") {
				var storedReqHeaders = Headers.fromPairs(entry.reqHeaders, None);
				for (part in vary.split(",")) {
					var name = StringTools.trim(part);
					if (name == "") continue;
					if (name == "*") return false;
					var a = storedReqHeaders.get(name);
					var b = req.headers.get(name);
					if (a != b) return false;
				}
			}
		}
		return true;
	}

	static function hasVaryStar(headers:Headers):Bool {
		var vary = headers.get("vary");
		if (vary == null || vary == "") return false;
		for (part in vary.split(",")) {
			if (StringTools.trim(part) == "*") return true;
		}
		return false;
	}

	static function normalizeUrl(raw:String, ignoreSearch:Bool):String {
		var parsed = Url.parse(raw);
		var href = parsed != null ? parsed.href(true) : raw;
		if (!ignoreSearch) return href;
		var q = href.indexOf("?");
		return q >= 0 ? href.substr(0, q) : href;
	}

	static function materializeResponse(entry:CacheEntry):Dynamic {
		var headers = Headers.fromPairs(clonePairs(entry.resHeaders), ResponseGuard);
		var body = entry.resBody == null ? null : Request.copyBytes(entry.resBody);
		var res = Response.make(entry.resType, entry.resUrl, entry.resRedirected, entry.resStatus, entry.resStatusText, headers, body);
		return wrap(res);
	}

	static function materializeRequest(entry:CacheEntry):Dynamic {
		var req = new Request(entry.url, {
			method: entry.method,
			headerPairs: clonePairs(entry.reqHeaders)
		});
		return wrap(req);
	}

	static function clonePairs(pairs:Array<Array<String>>):Array<Array<String>> {
		return [for (p in pairs) [p[0], p[1]]];
	}

	static function rejected(err:Dynamic):JsPromise {
		var p = new JsPromise(Promises.PromiseProto);
		Promises.reject(p, err);
		return p;
	}

	// ---- Optional disk persistence ----

	static function storageFilePath(dir:String):String {
		var trimmed = StringTools.endsWith(dir, "/") ? dir.substr(0, dir.length - 1) : dir;
		return trimmed + "/cache-storage.json";
	}

	static function persistToDisk():Void {
		#if sys
		if (storageDir == null) return;
		try {
			if (!sys.FileSystem.exists(storageDir)) sys.FileSystem.createDirectory(storageDir);
			var serializedCaches:Array<Dynamic> = [];
			for (name in cacheOrder) {
				var bucket = cachesByName.get(name);
				if (bucket == null) continue;
				var serializedEntries:Array<Dynamic> = [];
				for (e in bucket.entries) {
					serializedEntries.push({
						url: e.url,
						method: e.method,
						reqHeaders: e.reqHeaders,
						resType: e.resType,
						resUrl: e.resUrl,
						resRedirected: e.resRedirected,
						resStatus: e.resStatus,
						resStatusText: e.resStatusText,
						resHeaders: e.resHeaders,
						resBodyB64: e.resBody != null ? Base64.encode(e.resBody) : null
					});
				}
				serializedCaches.push({
					name: name,
					entries: serializedEntries
				});
			}
			var payload = Json.stringify({version: 1, caches: serializedCaches});
			sys.io.File.saveContent(storageFilePath(storageDir), payload);
		} catch (_:Dynamic) {}
		#end
	}

	static function loadFromDisk(dir:String):Void {
		#if sys
		try {
			var path = storageFilePath(dir);
			if (!sys.FileSystem.exists(path)) return;
			var raw = sys.io.File.getContent(path);
			var parsed:Dynamic = Json.parse(raw);
			var list:Array<Dynamic> = parsed != null ? parsed.caches : null;
			if (list == null) return;
			for (c in list) {
				var name:String = c.name;
				if (name == null) continue;
				var bucket = new CacheBucket(name);
				var entries:Array<Dynamic> = c.entries;
				if (entries != null) {
					for (e in entries) {
						var b64:Null<String> = e.resBodyB64;
						var body:Null<Bytes> = b64 != null ? Base64.decode(b64) : null;
						bucket.entries.push({
							url: e.url,
							method: e.method,
							reqHeaders: parsePairs(e.reqHeaders),
							resType: e.resType ?? "default",
							resUrl: e.resUrl ?? "",
							resRedirected: e.resRedirected == true,
							resStatus: e.resStatus ?? 200,
							resStatusText: e.resStatusText ?? "",
							resHeaders: parsePairs(e.resHeaders),
							resBody: body
						});
					}
				}
				cachesByName.set(name, bucket);
				cacheOrder.push(name);
			}
		} catch (_:Dynamic) {}
		#end
	}

	static function parsePairs(raw:Dynamic):Array<Array<String>> {
		var out:Array<Array<String>> = [];
		if (raw == null || !Std.isOfType(raw, Array)) return out;
		var arr:Array<Dynamic> = cast raw;
		for (item in arr) {
			if (Std.isOfType(item, Array)) {
				var p:Array<Dynamic> = cast item;
				if (p.length >= 2) out.push([Std.string(p[0]), Std.string(p[1])]);
			}
		}
		return out;
	}
}
