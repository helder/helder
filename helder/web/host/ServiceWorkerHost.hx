package helder.web.host;

import haxe.io.Bytes;
import helder.js.Promises;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.ServiceWorkers;
import helder.js.dom.Streams;
import helder.web.fetch.Request;
import helder.web.fetch.Response;

typedef FetchInterceptResult = {
	var status:Int;
	var statusText:String;
	var headers:Map<String, String>;
	var headerPairs:Array<Array<String>>;
	var body:Bytes;
	var url:String;
}

// Host-side ServiceWorker fetch interception hook for apps/browser & apps/headless.
// Matches the longest active ServiceWorkerRegistration scope for `url`, dispatches a
// FetchEvent to the active worker, awaits `event.respondWith()`, and returns the
// intercepted response (or null to fall through to the network).
class ServiceWorkerHost {
	public static function intercept(url:String, method:String, headers:Null<Map<String, String>>, body:Null<Bytes>):Null<FetchInterceptResult> {
		if (ServiceWorkers.isInWorkerRealm()) return null;
		var reg = ServiceWorkers.matchActiveRegistration(url);
		if (reg == null || reg.active == null) return null;

		var normMethod = method != null && method != "" ? method.toUpperCase() : "GET";
		var init:RequestInit = {
			method: normMethod
		};
		if (headers != null) init.headerMap = headers;
		if (body != null && normMethod != "GET" && normMethod != "HEAD") init.body = body;

		var req:Request;
		try {
			req = new Request(url, init);
		} catch (_:Dynamic) {
			return null;
		}

		var promise = ServiceWorkers.dispatchFetchEvent(reg.active, req);
		if (promise == null) return null;

		var settled = false;
		var resolvedVal:Dynamic = null;
		var failed = false;

		Promises.observe(promise, v -> {
			settled = true;
			resolvedVal = v;
		}, _ -> {
			settled = true;
			failed = true;
		});

		Promises.drain();
		if (!settled) Promises.runEventLoop();

		if (!settled || failed || resolvedVal == null) return null;
		if (!Std.isOfType(resolvedVal, JsDom) || !Std.isOfType((resolvedVal : JsDom).target, Response)) return null;
		var res:Response = cast (resolvedVal : JsDom).target;

		var outBody:Bytes = Bytes.alloc(0);
		if (res.bodyStream != null) {
			var bodyDone = false;
			var bodyFailed = false;
			var bytesP = Streams.readAllBytes(res.bodyStream, res.abortSignal);
			res.markBodyUsed();
			Promises.observe(bytesP, b -> {
				bodyDone = true;
				if (b != null) outBody = cast b;
			}, _ -> {
				bodyDone = true;
				bodyFailed = true;
			});
			Promises.drain();
			if (!bodyDone) Promises.runEventLoop();
			if (bodyFailed) return null;
		} else if (res.hasBody()) {
			try {
				outBody = res.consumeBytes();
			} catch (_:Dynamic) {
				outBody = Bytes.alloc(0);
			}
		}

		var headerMap = new Map<String, String>();
		for (entry in res.headers.sortedEntries()) {
			headerMap.set(entry[0], entry[1]);
		}

		return {
			status: res.status,
			statusText: res.statusText,
			headers: headerMap,
			headerPairs: res.headers.rawPairs(),
			body: outBody,
			url: res.url != null && res.url != "" ? res.url : url
		};
	}
}
