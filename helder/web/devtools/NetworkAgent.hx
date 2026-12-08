package helder.web.devtools;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.dev.Agent;
import helder.web.async.http.Client;

// The devtools' Network domain: each request helder.web's client makes (a
// page's document, its scripts and modules, style sheets, images and fonts,
// whatever a host or a program fetches) as requestWillBeSent,
// responseReceived and loadingFinished, or loadingFailed; a body kept while
// Network is on, for getResponseBody. A request that fails, or comes back
// 4xx or 5xx, is a Log entry too, whether Network is on or not, as Chrome's
// "Failed to load resource". In programs with devtools (Client.request).
class NetworkAgent {
	static inline var BODIES = 64 * 1024 * 1024;

	static var installed = false;
	static var nextId = 1;
	static final bodies = new Map<String, Bytes>();
	static final order:Array<String> = [];
	static var kept = 0;

	public static function install() {
		if (installed) return;
		installed = true;
		Agent.handle("Network.getResponseBody", (p, _) -> {
			var b = bodies.get(p.requestId);
			if (b == null) throw new RpcError(-32000, "No resource with given identifier found");
			return text(b) ? {body: b.toString(), base64Encoded: false} : {body: Base64.encode(b), base64Encoded: true};
		});
		for (m in ("Network.setCacheDisabled Network.setExtraHTTPHeaders Network.setUserAgentOverride Network.setBypassServiceWorker"
			+ " Network.setAttachDebugStack Network.clearBrowserCache Network.clearBrowserCookies Network.emulateNetworkConditions"
			+ " Network.setBlockedURLs Network.setRequestInterception").split(" "))
			Agent.handle(m, (_, _) -> Agent.ok());
		Agent.handle("Network.getCookies", (_, _) -> {cookies: []});
		Agent.handle("Network.getAllCookies", (_, _) -> {cookies: []});
		Agent.handle("Network.disable", (_, _) -> {
			bodies.clear();
			order.resize(0);
			kept = 0;
			return Agent.ok();
		});
	}

	@:coroutine public static function observe(url:String, ?options:RequestOptions):Reply {
		install();
		var on = Agent.enabled("Network");
		var id = "helder." + nextId++, started = now();
		var method = options?.method ?? "GET";
		if (on) {
			var headers:Dynamic = {};
			if (options?.headerList != null) for (h in options.headerList) Reflect.setField(headers, h[0], h[1]);
			else for (k => v in options?.headers ?? new Map()) Reflect.setField(headers, k, v);
			Agent.event("Network.requestWillBeSent", {requestId: id, loaderId: id, documentURL: url,
				request: {url: url, method: method, headers: headers, initialPriority: "High", referrerPolicy: "strict-origin-when-cross-origin"},
				timestamp: started, wallTime: Date.now().getTime() / 1000, initiator: {type: "other"}, type: options?.kind ?? "Other", redirectHasExtraInfo: false});
		}
		var reply = try Client.send(url, options) catch (e:haxe.Exception) {
			Agent.log("error", "network", 'Failed to load resource: ${e.message}', url);
			if (Agent.enabled("Network")) Agent.event("Network.loadingFailed", {requestId: id, timestamp: now(), type: options?.kind ?? "Other",
				errorText: e.message, canceled: false});
			throw e;
		}
		if (reply.status >= 400) Agent.log("error", "network", 'Failed to load resource: the server responded with a status of ${reply.status}', url);
		if (Agent.enabled("Network")) {
			var headers:Dynamic = {};
			for (k => v in reply.headers) Reflect.setField(headers, k, v);
			var mime = (reply.headers.get("content-type") ?? "").split(";")[0];
			var kind = options?.kind ?? guess(mime, url);
			Agent.event("Network.responseReceived", {requestId: id, loaderId: id, timestamp: now(), type: kind,
				response: {url: url, status: reply.status, statusText: "", headers: headers, mimeType: mime, connectionReused: false, connectionId: 0,
					encodedDataLength: reply.body.length, securityState: StringTools.startsWith(url, "https:") ? "secure" : "insecure", protocol: "http/1.1"},
				hasExtraInfo: false});
			Agent.event("Network.dataReceived", {requestId: id, timestamp: now(), dataLength: reply.body.length, encodedDataLength: reply.body.length});
			keep(id, reply.body);
			Agent.event("Network.loadingFinished", {requestId: id, timestamp: now(), encodedDataLength: reply.body.length});
		}
		return reply;
	}

	// (the bodies kept up to BODIES bytes, the oldest let go)
	static function keep(id:String, b:Bytes) {
		bodies.set(id, b);
		order.push(id);
		kept += b.length;
		while (kept > BODIES && order.length > 1) {
			var old = order.shift();
			kept -= bodies.get(old)?.length ?? 0;
			bodies.remove(old);
		}
	}

	static function guess(mime:String, url:String):String {
		var m = mime.toLowerCase(), path = url.split("?")[0].toLowerCase();
		if (m == "text/html") return "Document";
		if (m == "text/css" || StringTools.endsWith(path, ".css")) return "Stylesheet";
		if (m.indexOf("javascript") >= 0 || ~/\.m?js$/.match(path)) return "Script";
		if (StringTools.startsWith(m, "image/")) return "Image";
		if (StringTools.startsWith(m, "font/") || ~/\.(woff2?|ttf|otf)$/.match(path)) return "Font";
		if (m == "application/json") return "Fetch";
		return "Other";
	}

	static function text(b:Bytes):Bool {
		var n = b.length < 512 ? b.length : 512;
		for (i in 0...n) if (b.get(i) == 0) return false;
		return true;
	}

	// (seconds, monotonic: CDP's MonotonicTime)
	static inline function now():Float
		return haxe.Timer.stamp();
}
