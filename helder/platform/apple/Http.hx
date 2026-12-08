package helder.platform.apple;

import helder.core.async.Async;
import helder.core.async.Loop;
import helder.web.async.http.WebSocket;

#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64" || (!hxmc.target && helder.os == "macos")))
// (Apple's targets only: a block is linked where it is compiled, a constant branch or not)
import haxe.Exception;
import haxe.io.Bytes;
import helder.core.async.*;
import helder.web.async.http.Client;
import helder.web.async.http.Client.Reply;
import helder.web.async.http.Client.RequestOptions;
import helder.web.async.http.Client.StreamReply;
import helder.platform.apple.objc.Msg;
import helder.platform.apple.objc.ObjC;
import helder.platform.apple.objc.Runtime;
import hxmc.objc.Id;
import hxmc.objc.Strings;
import hxmc.unsafe.*;

// Client.request on macOS and iOS: Foundation's NSURLSession (the system's
// TLS, HTTP/2, proxies, App Transport Security's rules), nothing linked that
// the system does not have. The completion handler is a block of a Haxe
// function (hxmc's: the session's queue's thread attached), which posts the
// reply to the loop of the request (held meanwhile: Loop.hold); a request
// cancelled is the task cancelled. When followRedirects is false, an ephemeral
// session with a no-redirect delegate stops redirects so Fetch drives them.
@:hxmc.unsafe(gc)
class Http {
	static var manualSession:Null<NSURLSession> = null;
	static var manualDelegate:Ptr = Ptr.nil();
	static var streamFollowSession:Ptr = Ptr.nil();
	static var streamFollowDelegate:Ptr = Ptr.nil();
	static var streamManualSession:Ptr = Ptr.nil();
	static var streamManualDelegate:Ptr = Ptr.nil();

	// (native task -> stream state registry, protected by regLock spinlock)
	static var regLock:Ptr = Ptr.nil();
	static var regPtr:Ptr = Ptr.nil();
	static var regLen:Int = 0;
	static var regCap:Int = 0;
	static var fnRetain:Ptr = Ptr.nil();
	static var fnRelease:Ptr = Ptr.nil();

	// (native per-stream state struct offsets, 64 bytes)
	static inline var ST_LOCK = 0;
	static inline var ST_FLAGS = 4;
	static inline var ST_WAKE_FD = 8;
	static inline var ST_WAKE_BYTE = 12;
	static inline var ST_RESPONSE = 16;
	static inline var ST_ERROR = 24;
	static inline var ST_CHUNKS = 32;
	static inline var ST_CHUNK_HEAD = 40;
	static inline var ST_CHUNK_TAIL = 44;
	static inline var ST_CHUNK_CAP = 48;
	static inline var ST_SIZE = 64;

	static inline var FL_HEAD = 1;
	static inline var FL_DONE = 2;
	static inline var FL_CANCELLED = 4;
	static inline var FL_WOKEN = 8;

	@:coroutine public static function request(url:String, options:Null<RequestOptions>):Reply {
		var target = NSURL.URLWithString(ns(url));
		if (target == null) throw new Exception('not a url: $url');
		var req = NSMutableURLRequest.requestWithURL(target);
		var follow = options?.followRedirects != false;
		if (!follow) req.setCachePolicy(1);
		req.setHTTPMethod(ns(options?.method ?? "GET"));
		var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : null);
		if (body != null && body.length > 0) req.setHTTPBody(Arena.scopedValue(a -> NSData.dataWithBytes(a.copyBytes(body), body.length)));
		var hasContentType = false;
		if (options?.headerList != null) {
			for (pair in options.headerList) {
				if (pair[0].toLowerCase() == "content-type") hasContentType = true;
				req.addValue(ns(pair[1]), ns(pair[0]));
			}
		} else {
			var given = options?.headers ?? new Map();
			for (k => v in given) {
				if (k.toLowerCase() == "content-type") hasContentType = true;
				req.setValue(ns(v), ns(k));
			}
		}
		if (options?.contentType != null && !hasContentType) req.setValue(ns(options.contentType), ns("content-type"));
		var session = follow ? NSURLSession.sharedSession() : noRedirectSession();
		var loop = Loop.current();
		var out:{reply:Null<Reply>, error:Null<String>} = Async.suspendCancellable(cont -> {
			// (let go once answered: the task keeps its block, the block what it captured, the continuation the task; no
			// collector sees that cycle)
			var waiting:Null<haxe.coro.IContinuation<{reply:Null<Reply>, error:Null<String>}>> = cont;
			loop.hold();
			var task = session.dataTaskWithRequest(req, (data, response, error) -> {
				// (the session's thread: what is read of the reply, read here; the rest on the loop)
				var reply = error == null ? replyOf(data, response, url, follow) : null;
				var message = error == null ? null : str(error.localizedDescription()) ?? "request failed";
				loop.post(() -> {
					loop.release();
					var c = waiting;
					waiting = null;
					if (c != null) c.resume({reply: reply, error: message}, null);
				});
			});
			task.resume();
			return _ -> if (waiting != null) {
				waiting = null;
				task.cancel();
			};
		});
		if (out.error != null) throw new Exception('$url: ${out.error}');
		return out.reply;
	}

	@:coroutine public static function stream(url:String, options:Null<RequestOptions>,
			onHead:Null<(status:Int, headers:Map<String, String>, headerList:Array<Array<String>>, finalUrl:String) -> Void>,
			onChunk:Null<(chunk:Bytes) -> Void>):StreamReply {
		if (NSURL.URLWithString(ns(url)) == null) throw new Exception('not a url: $url');
		var follow = options?.followRedirects != false;
		var session = streamSession(follow);
		var pool = Runtime.objc_autoreleasePoolPush();
		var req = makeRequestPtr(url, options, follow);
		if (req.isNull()) {
			Runtime.objc_autoreleasePoolPop(pool);
			throw new Exception('not a url: $url');
		}
		var task = Msg.idPtr(session, ObjC.sel("dataTaskWithRequest:"), req);
		if (task.isNull()) {
			Runtime.objc_autoreleasePoolPop(pool);
			throw new Exception('$url: NSURLSession did not create task');
		}
		Runtime.objc_retain(task);
		Runtime.objc_autoreleasePoolPop(pool);

		var loop = Loop.current();
		loop.hold();
		var state = allocState(loop.wakeWrite);
		regAdd(task, state);

		var status = 200;
		var headers = new Map<String, String>();
		var headerList:Array<Array<String>> = [];
		var finalUrl = url;
		var decoded = false;
		var headSent = false;

		var out:{error:Null<String>} = Async.suspendCancellable(cont -> {
			var finished = false;
			Msg.v(task, ObjC.sel("resume"));
			loop.check(() -> {
				if (finished) return true;
				var respPtr = Ptr.nil();
				var errPtr = Ptr.nil();
				var chunks:Null<Array<Ptr>> = null;
				var isDone = false;
				var wasWoken = false;

				spinLock(state.add(ST_LOCK));
				var flags = Mem.getI32(state, ST_FLAGS);
				if ((flags & FL_CANCELLED) != 0) {
					spinUnlock(state.add(ST_LOCK));
					return true;
				}
				if ((flags & FL_WOKEN) != 0) {
					wasWoken = true;
					flags &= ~FL_WOKEN;
				}
				if ((flags & FL_HEAD) != 0) {
					respPtr = Mem.getPtr(state, ST_RESPONSE);
					Mem.setPtr(state, ST_RESPONSE, Ptr.nil());
					flags &= ~FL_HEAD;
				}
				Mem.setI32(state, ST_FLAGS, flags);
				var ch = Mem.getI32(state, ST_CHUNK_HEAD);
				var ct = Mem.getI32(state, ST_CHUNK_TAIL);
				if (ct > ch) {
					var arr = Mem.getPtr(state, ST_CHUNKS);
					chunks = [];
					for (i in ch...ct)
						chunks.push(Mem.getPtr(arr, i * 8));
					Mem.setI32(state, ST_CHUNK_HEAD, 0);
					Mem.setI32(state, ST_CHUNK_TAIL, 0);
				}
				if ((flags & FL_DONE) != 0) {
					isDone = true;
					errPtr = Mem.getPtr(state, ST_ERROR);
					Mem.setPtr(state, ST_ERROR, Ptr.nil());
				}
				spinUnlock(state.add(ST_LOCK));

				if (wasWoken && loop.wakeRead >= 0) drainWake(loop.wakeRead);

				var cbErr:Null<Exception> = null;
				if (!respPtr.isNull()) {
					var p = Runtime.objc_autoreleasePoolPush();
					var parsed = parseResponsePtr(respPtr, url);
					Runtime.objc_autoreleasePoolPop(p);
					Runtime.objc_release(respPtr);
					status = parsed.status;
					headers = parsed.headers;
					headerList = parsed.headerList;
					finalUrl = parsed.finalUrl;
					decoded = parsed.decoded;
					if (!headSent) {
						headSent = true;
						if (onHead != null) try onHead(status, headers, headerList, finalUrl) catch (e:Exception) cbErr = e;
					}
				}
				if (chunks != null) {
					if (cbErr == null && !headSent) {
						headSent = true;
						if (onHead != null) try onHead(status, headers, headerList, finalUrl) catch (e:Exception) cbErr = e;
					}
					var p = Runtime.objc_autoreleasePoolPush();
					for (d in chunks) {
						if (cbErr == null && onChunk != null) {
							var n = Msg.i(d, ObjC.sel("length")).toInt();
							if (n > 0) {
								var b = Bytes.alloc(n);
								BytesPtr.copyIn(b, 0, Msg.id(d, ObjC.sel("bytes")), n);
								try onChunk(b) catch (e:Exception) cbErr = e;
							}
						}
						Runtime.objc_release(d);
					}
					Runtime.objc_autoreleasePoolPop(p);
				}
				if (cbErr != null) {
					if (!errPtr.isNull()) Runtime.objc_release(errPtr);
					finished = true;
					spinLock(state.add(ST_LOCK));
					var f = Mem.getI32(state, ST_FLAGS);
					Mem.setI32(state, ST_FLAGS, f | FL_CANCELLED);
					var alreadyDone = (f & FL_DONE) != 0;
					spinUnlock(state.add(ST_LOCK));
					Msg.v(task, ObjC.sel("cancel"));
					if (alreadyDone) freeState(state);
					Runtime.objc_release(task);
					loop.release();
					cont.resume(null, cbErr);
					return true;
				}
				if (isDone) {
					var errMsg:Null<String> = null;
					if (!errPtr.isNull()) {
						var p = Runtime.objc_autoreleasePoolPush();
						errMsg = ObjC.string(Msg.id(errPtr, ObjC.sel("localizedDescription"))) ?? "request failed";
						Runtime.objc_autoreleasePoolPop(p);
						Runtime.objc_release(errPtr);
					} else if (!headSent) {
						headSent = true;
						if (onHead != null) try onHead(status, headers, headerList, finalUrl) catch (e:Exception) cbErr = e;
					}
					finished = true;
					freeState(state);
					Runtime.objc_release(task);
					loop.release();
					if (cbErr != null) cont.resume(null, cbErr) else cont.resume({error: errMsg}, null);
					return true;
				}
				return false;
			});
			return _ -> if (!finished) {
				finished = true;
				spinLock(state.add(ST_LOCK));
				var flags = Mem.getI32(state, ST_FLAGS);
				Mem.setI32(state, ST_FLAGS, flags | FL_CANCELLED);
				var alreadyDone = (flags & FL_DONE) != 0;
				spinUnlock(state.add(ST_LOCK));
				Msg.v(task, ObjC.sel("cancel"));
				if (alreadyDone) freeState(state);
				Runtime.objc_release(task);
				loop.release();
			};
		});
		if (out.error != null) throw new Exception('$url: ${out.error}');
		var hash = url.indexOf("#");
		var baseUrl = hash < 0 ? url : url.substr(0, hash);
		var redirected = follow && finalUrl != "" && finalUrl != baseUrl;
		return {
			status: status,
			statusText: Client.reasonPhrase(status),
			headers: headers,
			headerList: headerList,
			url: finalUrl,
			redirected: redirected,
			decoded: decoded
		};
	}

	static function makeRequestPtr(url:String, options:Null<RequestOptions>, follow:Bool):Ptr {
		var nsUrlStr = ObjC.str(url);
		var target = Msg.idPtr(ObjC.cls("NSURL"), ObjC.sel("URLWithString:"), nsUrlStr);
		ObjC.release(nsUrlStr);
		if (target.isNull()) return Ptr.nil();
		var req = Msg.idPtr(ObjC.cls("NSMutableURLRequest"), ObjC.sel("requestWithURL:"), target);
		if (!follow) Msg.vInt(req, ObjC.sel("setCachePolicy:"), 1);
		var m = ObjC.str(options?.method ?? "GET");
		Msg.vPtr(req, ObjC.sel("setHTTPMethod:"), m);
		ObjC.release(m);
		var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : null);
		if (body != null && body.length > 0) {
			var nsData = Arena.scopedValue(a -> Msg.idPtrInt(ObjC.cls("NSData"), ObjC.sel("dataWithBytes:length:"), a.copyBytes(body), body.length));
			Msg.vPtr(req, ObjC.sel("setHTTPBody:"), nsData);
		}
		var hasContentType = false;
		if (options?.headerList != null) {
			for (pair in options.headerList) {
				if (pair[0].toLowerCase() == "content-type") hasContentType = true;
				var k = ObjC.str(pair[0]), v = ObjC.str(pair[1]);
				Msg.vPtrPtr(req, ObjC.sel("addValue:forHTTPHeaderField:"), v, k);
				ObjC.release(k);
				ObjC.release(v);
			}
		} else {
			var given = options?.headers ?? new Map();
			for (k => v in given) {
				if (k.toLowerCase() == "content-type") hasContentType = true;
				var nk = ObjC.str(k), nv = ObjC.str(v);
				Msg.vPtrPtr(req, ObjC.sel("setValue:forHTTPHeaderField:"), nv, nk);
				ObjC.release(nk);
				ObjC.release(nv);
			}
		}
		if (options?.contentType != null && !hasContentType) {
			var nk = ObjC.str("content-type"), nv = ObjC.str(options.contentType);
			Msg.vPtrPtr(req, ObjC.sel("setValue:forHTTPHeaderField:"), nv, nk);
			ObjC.release(nk);
			ObjC.release(nv);
		}
		return req;
	}

	static function parseResponsePtr(response:Ptr, requestUrl:String):{
		status:Int,
		headers:Map<String, String>,
		headerList:Array<Array<String>>,
		finalUrl:String,
		decoded:Bool
	} {
		var headers = new Map<String, String>();
		var headerList:Array<Array<String>> = [];
		var status = 200;
		var finalUrl = requestUrl;
		var decoded = false;
		var u = Msg.id(response, ObjC.sel("URL"));
		if (!u.isNull()) {
			var us = ObjC.string(Msg.id(u, ObjC.sel("absoluteString")));
			if (us != null && us != "") finalUrl = us;
		}
		if (Msg.bPtr(response, ObjC.sel("isKindOfClass:"), ObjC.cls("NSHTTPURLResponse"))) {
			status = Msg.i(response, ObjC.sel("statusCode")).toInt();
			var all = Msg.id(response, ObjC.sel("allHeaderFields"));
			if (!all.isNull()) {
				var keys = Msg.id(all, ObjC.sel("allKeys"));
				var count = Msg.i(keys, ObjC.sel("count")).toInt();
				for (i in 0...count) {
					var k = Msg.idInt(keys, ObjC.sel("objectAtIndex:"), i);
					var v = Msg.idPtr(all, ObjC.sel("objectForKey:"), k);
					var name = ObjC.string(k), value = ObjC.string(v);
					if (name != null && value != null) {
						var kl = name.toLowerCase();
						// (NSURLSession transparently decodes gzip/deflate/br before didReceiveData:)
						if (kl == "content-encoding") {
							var enc = StringTools.trim(value).toLowerCase();
							if (enc == "gzip" || enc == "x-gzip" || enc == "deflate" || enc == "br") {
								decoded = true;
								continue;
							}
						}
						headers.set(kl, value);
						if (kl == "set-cookie") {
							for (cookie in splitSetCookie(value))
								headerList.push([kl, cookie]);
						} else {
							headerList.push([kl, value]);
						}
					}
				}
			}
		}
		return {status: status, headers: headers, headerList: headerList, finalUrl: finalUrl, decoded: decoded};
	}

	static function streamSession(follow:Bool):Ptr {
		ensureReg();
		if (follow) {
			if (!streamFollowSession.isNull()) return streamFollowSession;
			var cls = Runtime.objc_getClass(Mem.cstr("HxmcHttpStreamDelegate"));
			if (cls.isNull()) {
				cls = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HxmcHttpStreamDelegate"), 0);
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveResponse:completionHandler:"), Callback.addr(onResponse),
					Mem.cstr("v@:@@@@"));
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveData:"), Callback.addr(onData), Mem.cstr("v@:@@@"));
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:task:didCompleteWithError:"), Callback.addr(onComplete), Mem.cstr("v@:@@@"));
				Runtime.objc_registerClassPair(cls);
			} else {
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveResponse:completionHandler:"), Callback.addr(onResponse),
					Mem.cstr("v@:@@@@"));
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveData:"), Callback.addr(onData), Mem.cstr("v@:@@@"));
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:task:didCompleteWithError:"), Callback.addr(onComplete), Mem.cstr("v@:@@@"));
			}
			if (streamFollowDelegate.isNull()) streamFollowDelegate = Msg.id(Msg.id(cls, ObjC.sel("alloc")), ObjC.sel("init"));
			var pool = Runtime.objc_autoreleasePoolPush();
			var cfg = Msg.id(ObjC.cls("NSURLSessionConfiguration"), ObjC.sel("defaultSessionConfiguration"));
			streamFollowSession = Msg.idPtrPtrPtr(ObjC.cls("NSURLSession"), ObjC.sel("sessionWithConfiguration:delegate:delegateQueue:"), cfg,
				streamFollowDelegate, Ptr.nil());
			Runtime.objc_retain(streamFollowSession);
			Runtime.objc_autoreleasePoolPop(pool);
			return streamFollowSession;
		} else {
			if (!streamManualSession.isNull()) return streamManualSession;
			var cls = Runtime.objc_getClass(Mem.cstr("HxmcHttpStreamNoRedirectDelegate"));
			if (cls.isNull()) {
				cls = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HxmcHttpStreamNoRedirectDelegate"), 0);
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:"), Callback.addr(noRedirect),
					Mem.cstr("v@:@@@@@"));
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveResponse:completionHandler:"), Callback.addr(onResponse),
					Mem.cstr("v@:@@@@"));
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveData:"), Callback.addr(onData), Mem.cstr("v@:@@@"));
				Runtime.class_addMethod(cls, ObjC.sel("URLSession:task:didCompleteWithError:"), Callback.addr(onComplete), Mem.cstr("v@:@@@"));
				Runtime.objc_registerClassPair(cls);
			} else {
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:"),
					Callback.addr(noRedirect), Mem.cstr("v@:@@@@@"));
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveResponse:completionHandler:"), Callback.addr(onResponse),
					Mem.cstr("v@:@@@@"));
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:dataTask:didReceiveData:"), Callback.addr(onData), Mem.cstr("v@:@@@"));
				Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:task:didCompleteWithError:"), Callback.addr(onComplete), Mem.cstr("v@:@@@"));
			}
			if (streamManualDelegate.isNull()) streamManualDelegate = Msg.id(Msg.id(cls, ObjC.sel("alloc")), ObjC.sel("init"));
			var pool = Runtime.objc_autoreleasePoolPush();
			var cfg = Msg.id(ObjC.cls("NSURLSessionConfiguration"), ObjC.sel("ephemeralSessionConfiguration"));
			Msg.vBool(cfg, ObjC.sel("setHTTPShouldSetCookies:"), false);
			Msg.vInt(cfg, ObjC.sel("setHTTPCookieAcceptPolicy:"), 1);
			streamManualSession = Msg.idPtrPtrPtr(ObjC.cls("NSURLSession"), ObjC.sel("sessionWithConfiguration:delegate:delegateQueue:"), cfg,
				streamManualDelegate, Ptr.nil());
			Runtime.objc_retain(streamManualSession);
			Runtime.objc_autoreleasePoolPop(pool);
			return streamManualSession;
		}
	}

	static function ensureReg():Void {
		if (regLock.isNull()) {
			regLock = LibC.malloc(4);
			Mem.setI32(regLock, 0, 0);
			fnRetain = Posix.dlsym(Ptr.ofI64(-2), Mem.cstr("objc_retain"));
			fnRelease = Posix.dlsym(Ptr.ofI64(-2), Mem.cstr("objc_release"));
		}
	}

	static function allocState(wakeFd:Int):Ptr {
		var st = LibC.malloc(ST_SIZE);
		LibC.memset(st, 0, ST_SIZE);
		Mem.setI32(st, ST_WAKE_FD, wakeFd);
		Mem.setI8(st, ST_WAKE_BYTE, 1);
		return st;
	}

	@:hxmc.noGc static inline function spinLock(lock:Ptr):Void {
		while (Atomic.cas32(lock, 0, 1) != 0) {}
	}

	@:hxmc.noGc static inline function spinUnlock(lock:Ptr):Void {
		Atomic.store32(lock, 0);
	}

	@:hxmc.noGc static function wakeState(st:Ptr):Void {
		var fd = Mem.getI32(st, ST_WAKE_FD);
		if (fd >= 0) Posix.write(fd, st.add(ST_WAKE_BYTE), 1);
	}

	static function drainWake(fd:Int):Void {
		Arena.scoped(a -> {
			var b = a.alloc(64);
			while (Posix.read(fd, b, 64).toInt() > 0) {}
		});
	}

	@:hxmc.noGc static function freeState(st:Ptr):Void {
		var resp = Mem.getPtr(st, ST_RESPONSE);
		if (!resp.isNull()) FastObjC.release(fnRelease, resp);
		var err = Mem.getPtr(st, ST_ERROR);
		if (!err.isNull()) FastObjC.release(fnRelease, err);
		var chunks = Mem.getPtr(st, ST_CHUNKS);
		if (!chunks.isNull()) {
			var h = Mem.getI32(st, ST_CHUNK_HEAD);
			var t = Mem.getI32(st, ST_CHUNK_TAIL);
			for (i in h...t) {
				var d = Mem.getPtr(chunks, i * 8);
				if (!d.isNull()) FastObjC.release(fnRelease, d);
			}
			LibC.free(chunks);
		}
		LibC.free(st);
	}

	static function regAdd(task:Ptr, st:Ptr):Void {
		spinLock(regLock);
		if (regLen == regCap) {
			var nextCap = regCap == 0 ? 16 : regCap * 2;
			var next = LibC.malloc(nextCap * 16);
			if (!regPtr.isNull()) {
				LibC.memcpy(next, regPtr, regLen * 16);
				LibC.free(regPtr);
			}
			regPtr = next;
			regCap = nextCap;
		}
		Mem.setPtr(regPtr, regLen * 16, task);
		Mem.setPtr(regPtr, regLen * 16 + 8, st);
		regLen++;
		spinUnlock(regLock);
	}

	@:hxmc.noGc static function regFind(task:Ptr):Ptr {
		if (regLock.isNull()) return Ptr.nil();
		spinLock(regLock);
		var found = Ptr.nil();
		for (i in 0...regLen) {
			if (Mem.getPtr(regPtr, i * 16) == task) {
				found = Mem.getPtr(regPtr, i * 16 + 8);
				break;
			}
		}
		spinUnlock(regLock);
		return found;
	}

	@:hxmc.noGc static function regRemove(task:Ptr):Ptr {
		if (regLock.isNull()) return Ptr.nil();
		spinLock(regLock);
		var found = Ptr.nil();
		for (i in 0...regLen) {
			if (Mem.getPtr(regPtr, i * 16) == task) {
				found = Mem.getPtr(regPtr, i * 16 + 8);
				var last = regLen - 1;
				if (i != last) {
					Mem.setPtr(regPtr, i * 16, Mem.getPtr(regPtr, last * 16));
					Mem.setPtr(regPtr, i * 16 + 8, Mem.getPtr(regPtr, last * 16 + 8));
				}
				regLen = last;
				break;
			}
		}
		spinUnlock(regLock);
		return found;
	}

	@:hxmc.callback @:hxmc.noGc static function onResponse(self:Ptr, cmd:Ptr, session:Ptr, task:Ptr, response:Ptr, completionHandler:Ptr):Void {
		var st = regFind(task);
		var disposition:Int64 = 0; // NSURLSessionResponseCancel
		var shouldWake = false;
		if (!st.isNull()) {
			spinLock(st.add(ST_LOCK));
			var flags = Mem.getI32(st, ST_FLAGS);
			if ((flags & FL_CANCELLED) == 0) {
				var old = Mem.getPtr(st, ST_RESPONSE);
				if (!old.isNull()) FastObjC.release(fnRelease, old);
				if (!response.isNull()) FastObjC.retain(fnRetain, response);
				Mem.setPtr(st, ST_RESPONSE, response);
				shouldWake = (flags & FL_WOKEN) == 0;
				Mem.setI32(st, ST_FLAGS, flags | FL_HEAD | FL_WOKEN);
				disposition = 1; // NSURLSessionResponseAllow
			}
			spinUnlock(st.add(ST_LOCK));
			if (shouldWake) wakeState(st);
		}
		var invoke = Mem.getPtr(completionHandler, 16);
		BlockCall.int(invoke, completionHandler, disposition);
	}

	@:hxmc.callback @:hxmc.noGc static function onData(self:Ptr, cmd:Ptr, session:Ptr, task:Ptr, data:Ptr):Void {
		if (data.isNull()) return;
		var st = regFind(task);
		if (st.isNull()) return;
		var shouldWake = false;
		spinLock(st.add(ST_LOCK));
		var flags = Mem.getI32(st, ST_FLAGS);
		if ((flags & FL_CANCELLED) == 0) {
			var tail = Mem.getI32(st, ST_CHUNK_TAIL);
			var cap = Mem.getI32(st, ST_CHUNK_CAP);
			var arr = Mem.getPtr(st, ST_CHUNKS);
			if (tail == cap) {
				var head = Mem.getI32(st, ST_CHUNK_HEAD);
				var live = tail - head;
				var nextCap = cap == 0 ? 16 : (live * 2 > cap ? cap * 2 : cap);
				var next = LibC.malloc(nextCap * 8);
				if (live > 0 && !arr.isNull()) LibC.memcpy(next, arr.add(head * 8), live * 8);
				if (!arr.isNull()) LibC.free(arr);
				arr = next;
				Mem.setPtr(st, ST_CHUNKS, arr);
				Mem.setI32(st, ST_CHUNK_HEAD, 0);
				tail = live;
				Mem.setI32(st, ST_CHUNK_CAP, nextCap);
			}
			FastObjC.retain(fnRetain, data);
			Mem.setPtr(arr, tail * 8, data);
			Mem.setI32(st, ST_CHUNK_TAIL, tail + 1);
			shouldWake = (flags & FL_WOKEN) == 0;
			if (shouldWake) Mem.setI32(st, ST_FLAGS, flags | FL_WOKEN);
		}
		spinUnlock(st.add(ST_LOCK));
		if (shouldWake) wakeState(st);
	}

	@:hxmc.callback @:hxmc.noGc static function onComplete(self:Ptr, cmd:Ptr, session:Ptr, task:Ptr, error:Ptr):Void {
		var st = regRemove(task);
		if (st.isNull()) return;
		var shouldWake = false;
		spinLock(st.add(ST_LOCK));
		var flags = Mem.getI32(st, ST_FLAGS);
		if ((flags & FL_CANCELLED) != 0) {
			spinUnlock(st.add(ST_LOCK));
			freeState(st);
			return;
		}
		if (!error.isNull()) {
			FastObjC.retain(fnRetain, error);
			Mem.setPtr(st, ST_ERROR, error);
		}
		shouldWake = (flags & FL_WOKEN) == 0;
		Mem.setI32(st, ST_FLAGS, flags | FL_DONE | FL_WOKEN);
		spinUnlock(st.add(ST_LOCK));
		if (shouldWake) wakeState(st);
	}

	static function noRedirectSession():NSURLSession {
		if (manualSession != null) return manualSession;
		var cls = Runtime.objc_getClass(Mem.cstr("HxmcHttpNoRedirectDelegate"));
		if (cls.isNull()) {
			cls = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HxmcHttpNoRedirectDelegate"), 0);
			Runtime.class_addMethod(cls, ObjC.sel("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:"), Callback.addr(noRedirect),
				Mem.cstr("v@:@@@@@"));
			Runtime.objc_registerClassPair(cls);
		} else {
			Runtime.class_replaceMethod(cls, ObjC.sel("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:"), Callback.addr(noRedirect),
				Mem.cstr("v@:@@@@@"));
		}
		if (manualDelegate.isNull()) manualDelegate = Msg.id(Msg.id(cls, ObjC.sel("alloc")), ObjC.sel("init"));
		var cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration();
		cfg.setHTTPShouldSetCookies(false);
		cfg.setHTTPCookieAcceptPolicy(1);
		manualSession = NSURLSession.sessionWithConfiguration(cfg, manualDelegate, Ptr.nil());
		return manualSession;
	}

	@:hxmc.callback @:hxmc.noGc static function noRedirect(self:Ptr, cmd:Ptr, session:Ptr, task:Ptr, response:Ptr, newRequest:Ptr,
			completionHandler:Ptr):Void {
		// (ObjC block ABI on 64-bit Apple: invoke function pointer is at offset 16)
		var invoke = Mem.getPtr(completionHandler, 16);
		BlockCall.ptr(invoke, completionHandler, Ptr.nil());
	}

	static function replyOf(data:Null<NSData>, response:Null<NSURLResponse>, requestUrl:String, follow:Bool):Reply {
		var headers = new Map<String, String>();
		var headerList:Array<Array<String>> = [];
		var status = 200;
		var finalUrl = requestUrl;
		if (response != null) {
			var u = response.URL();
			var us = u == null ? null : str(u.absoluteString());
			if (us != null && us != "") finalUrl = us;
		}
		var http:Null<NSHTTPURLResponse> = response != null && Std.isOfType(response, NSHTTPURLResponse) ? cast response : null;
		if (http != null) {
			status = http.statusCode().toInt();
			var all = http.allHeaderFields(), keys = all.allKeys();
			for (i in 0...keys.count().toInt()) {
				var k:NSString = cast keys.objectAtIndex(i);
				var v:NSString = cast all.objectForKey(k);
				var name = str(k), value = str(v);
				if (name != null && value != null) {
					var kl = name.toLowerCase();
					headers.set(kl, value);
					if (kl == "set-cookie") {
						for (cookie in splitSetCookie(value))
							headerList.push([kl, cookie]);
					} else {
						headerList.push([kl, value]);
					}
				}
			}
		}
		var n = data == null ? 0 : data.length().toInt();
		var b = Bytes.alloc(n);
		if (n > 0) BytesPtr.copyIn(b, 0, data.bytes(), n);
		var hash = requestUrl.indexOf("#");
		var baseUrl = hash < 0 ? requestUrl : requestUrl.substr(0, hash);
		var redirected = follow && finalUrl != "" && finalUrl != baseUrl;
		return new Reply(status, headers, b, Client.reasonPhrase(status), headerList, finalUrl, redirected);
	}

	// (NSHTTPURLResponse joins multiple Set-Cookie headers with ", "; split them
	// without breaking commas inside Expires=Wed, ... dates or quoted values)
	static function splitSetCookie(raw:String):Array<String> {
		var out:Array<String> = [];
		var start = 0;
		var i = 0;
		var len = raw.length;
		var inQuotes = false;
		var expiresStart = -1;
		while (i < len) {
			var c = raw.charCodeAt(i);
			if (c == '"'.code) {
				inQuotes = !inQuotes;
			} else if (!inQuotes) {
				if (c == ';'.code) {
					expiresStart = -1;
					var j = i + 1;
					while (j < len && (raw.charCodeAt(j) == ' '.code || raw.charCodeAt(j) == '\t'.code))
						j++;
					if (j + 8 <= len && raw.substr(j, 8).toLowerCase() == "expires=") {
						expiresStart = j + 8;
						while (expiresStart < len && (raw.charCodeAt(expiresStart) == ' '.code || raw.charCodeAt(expiresStart) == '\t'.code))
							expiresStart++;
					}
				} else if (c == ','.code) {
					var isDateComma = false;
					if (expiresStart >= 0) {
						var dayLen = i - expiresStart;
						if (dayLen >= 3 && dayLen <= 9) {
							isDateComma = true;
							for (k in expiresStart...i) {
								var ch = raw.charCodeAt(k);
								if (!((ch >= 'A'.code && ch <= 'Z'.code) || (ch >= 'a'.code && ch <= 'z'.code))) {
									isDateComma = false;
									break;
								}
							}
						}
						expiresStart = -1;
					}
					if (!isDateComma) {
						out.push(StringTools.trim(raw.substr(start, i - start)));
						start = i + 1;
						while (start < len && (raw.charCodeAt(start) == ' '.code || raw.charCodeAt(start) == '\t'.code))
							start++;
						i = start;
						continue;
					}
				}
			}
			i++;
		}
		var tail = StringTools.trim(raw.substr(start));
		if (tail != "" || out.length == 0) out.push(tail);
		return out;
	}

	@:allow(helder.web.async.http, helder.platform) static inline function ns(s:String):NSString
		return cast Strings.toNSString(s);

	@:allow(helder.web.async.http, helder.platform) static inline function str(s:Null<NSString>):Null<String>
		return s == null ? null : Strings.ofNSString(cast s);
}

private extern class BlockCall {
	@:hxmc.indirect @:hxmc.fast static function ptr(f:Ptr, block:Ptr, arg:Ptr):Void;
	@:hxmc.indirect @:hxmc.fast static function int(f:Ptr, block:Ptr, arg:Int64):Void;
}

private extern class FastObjC {
	@:hxmc.indirect @:hxmc.fast static function retain(f:Ptr, o:Ptr):Ptr;
	@:hxmc.indirect @:hxmc.fast static function release(f:Ptr, o:Ptr):Void;
}

// WebSocket.open's ws and wss on macOS and iOS: NSURLSession's
// NSURLSessionWebSocketTask (the system's TLS, proxies and App Transport
// Security's rules, as Http's requests). A ping after it opens tells
// whether it did (open throws when not); each message received, sent and
// the close are completion handlers posted to the loop, as Http's.
// Binary messages come as their bytes' string, as helder's own WebSocket's.
@:hxmc.unsafe(gc)
class AppleWebSocket {
	final task:NSURLSessionWebSocketTask;
	public var closed(default, null) = false;

	function new(task)
		this.task = task;

	@:coroutine public static function open(url:String):AppleWebSocket {
		var target = NSURL.URLWithString(Http.ns(url));
		if (target == null) throw new Exception('not a url: $url');
		var ws = new AppleWebSocket(NSURLSession.sharedSession().webSocketTaskWithURL(target));
		ws.task.resume();
		var error = ws.await((done:Null<String>->Void) -> ws.task.sendPingWithPongReceiveHandler(e -> done(e == null ? null : Http.str(e.localizedDescription()) ?? "failed")));
		if (error != null) {
			ws.task.cancel();
			throw new Exception('WebSocket to $url: $error');
		}
		return ws;
	}

	// (a call whose completion handler gives a result: awaited on the loop)
	@:coroutine function await<T>(start:(T->Void)->Void):T {
		var loop = Loop.current();
		return Async.suspendCancellable(cont -> {
			// (let go once answered, as request's)
			var waiting:Null<haxe.coro.IContinuation<T>> = cont;
			loop.hold();
			start(r -> loop.post(() -> {
				loop.release();
				var c = waiting;
				waiting = null;
				if (c != null) c.resume(r, null);
			}));
			return _ -> if (waiting != null) {
				waiting = null;
				task.cancel();
			};
		});
	}

	// the next message; null once closed
	@:coroutine public function receive():Null<String> {
		if (closed) return null;
		var got:{text:Null<String>, error:Bool} = await((done:{text:Null<String>, error:Bool}->Void) -> task.receiveMessageWithCompletionHandler((m, e) -> {
			if (e != null || m == null) return done({text: null, error: true});
			if (m.type() == 1) return done({text: Http.str(m.string()) ?? "", error: false});
			var d = m.data(), n = d == null ? 0 : d.length().toInt(), b = Bytes.alloc(n);
			if (n > 0) BytesPtr.copyIn(b, 0, d.bytes(), n);
			done({text: b.toString(), error: false});
		}));
		if (got.error) {
			closed = true;
			return null;
		}
		return got.text;
	}

	@:coroutine public function send(text:String):Void {
		if (closed) throw new Exception("WebSocket closed");
		var m = NSURLSessionWebSocketMessage.alloc().initWithString(Http.ns(text));
		var error = await((done:Null<String>->Void) -> task.sendMessage(m, e -> done(e == null ? null : Http.str(e.localizedDescription()) ?? "failed")));
		if (error != null) throw new Exception('WebSocket: $error');
	}

	@:coroutine public function ping():Void {
		var error = await((done:Null<String>->Void) -> task.sendPingWithPongReceiveHandler(e -> done(e == null ? null : "failed")));
		if (error != null) throw new Exception('WebSocket: $error');
	}

	public function close(code = 1000):Void {
		if (closed) return;
		closed = true;
		task.cancelWithCloseCode(code, null);
	}
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSObject implements Id {}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSString extends NSObject {}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURL extends NSObject {
	static function URLWithString(s:NSString):Null<NSURL>;
	function absoluteString():Null<NSString>;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSData extends NSObject {
	static function dataWithBytes(bytes:Ptr, length:Int64):NSData;
	function bytes():Ptr;
	function length():Int64;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSArray extends NSObject {
	function count():Int64;
	function objectAtIndex(i:Int64):Id;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSDictionary extends NSObject {
	function allKeys():NSArray;
	function objectForKey(k:Id):Null<Id>;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSError extends NSObject {
	function localizedDescription():NSString;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLRequest extends NSObject {}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSMutableURLRequest extends NSURLRequest {
	static function requestWithURL(url:NSURL):NSMutableURLRequest;
	function setHTTPMethod(m:NSString):Void;
	function setHTTPBody(d:NSData):Void;
	function setValue(v:NSString, forHTTPHeaderField:NSString):Void;
	function addValue(v:NSString, forHTTPHeaderField:NSString):Void;
	function setCachePolicy(p:Int64):Void;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLResponse extends NSObject {
	function URL():Null<NSURL>;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSHTTPURLResponse extends NSURLResponse {
	function statusCode():Int64;
	function allHeaderFields():NSDictionary;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLSessionConfiguration extends NSObject {
	static function ephemeralSessionConfiguration():NSURLSessionConfiguration;
	function setHTTPShouldSetCookies(v:Bool):Void;
	function setHTTPCookieAcceptPolicy(v:Int64):Void;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLSessionDataTask extends NSObject {
	function resume():Void;
	function cancel():Void;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLSession extends NSObject {
	static function sharedSession():NSURLSession;
	static function sessionWithConfiguration(c:NSURLSessionConfiguration, delegate:Ptr, delegateQueue:Ptr):NSURLSession;
	function dataTaskWithRequest(r:NSURLRequest, completionHandler:(Null<NSData>, Null<NSURLResponse>, Null<NSError>) -> Void):NSURLSessionDataTask;
	function webSocketTaskWithURL(url:NSURL):NSURLSessionWebSocketTask;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLSessionWebSocketMessage extends NSObject {
	static function alloc():NSURLSessionWebSocketMessage;
	function initWithString(s:NSString):NSURLSessionWebSocketMessage;
	// (NSURLSessionWebSocketMessageTypeData 0, String 1)
	function type():Int64;
	function string():Null<NSString>;
	function data():Null<NSData>;
}

@:hxmc.objc @:hxmc.framework("Foundation") private extern class NSURLSessionWebSocketTask extends NSObject {
	function resume():Void;
	function cancel():Void;
	function sendMessage(m:NSURLSessionWebSocketMessage, completionHandler:Null<NSError>->Void):Void;
	function receiveMessageWithCompletionHandler(h:(Null<NSURLSessionWebSocketMessage>, Null<NSError>) -> Void):Void;
	function sendPingWithPongReceiveHandler(h:Null<NSError>->Void):Void;
	function cancelWithCloseCode(code:Int64, reason:Null<NSData>):Void;
}
#end
