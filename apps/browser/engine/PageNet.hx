package engine;

import haxe.Exception;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.web.async.http.Client;
import helder.web.net.HttpStream;
import helder.web.net.WebSocketClient;
import helder.core.url.Url;

using StringTools;

// The requests a page's scripts make, made by the browser for a content
// process that has no sockets. The process runs Fetch's algorithm, but is not
// believed: its site's cookies are put on here and never handed to it, and
// another origin's answer is its to read only where that origin says so.
@:typescript
class PageNet {
	static inline var MAX_CHANNELS = 256;

	final network:NetworkService;
	final send:(msg:Dynamic, body:Null<Bytes>) -> Void;
	final channels = new Map<Int, {task:Task<Void>, ?socket:WebSocketClient}>();

	public function new(network:NetworkService, send:(msg:Dynamic, body:Null<Bytes>) -> Void) {
		this.network = network;
		this.send = send;
	}

	// page: the address of the document the request is from; siteKey: the process's
	@:coroutine public function http(msg:Dynamic, page:String, siteKey:String):Void {
		var rid:Int = msg.rid ?? 0, url:String = msg.url ?? "", method:String = msg.method ?? "GET", cred = msg.cred == true, kind = kindOf(msg.kind);
		try {
			if (!~/^https?:\/\//i.match(url) || !methodOk(method)) throw new Exception("not allowed");
			var top = SiteStore.topSiteOf(page), own = SiteStore.originOf(page), at = SiteStore.originOf(url);
			if (own == "" || at == "") throw new Exception("not allowed");
			var headers = wire((msg.list : Null<Array<Array<String>>>) ?? [], own, siteKey), origin = header(headers, "origin") ?? own;
			if (cred) {
				var cookies = network.cookieHeaderFor(url, true, top, NetworkService.foreignTo(url, page));
				if (cookies != "") headers.push(["Cookie", cookies]);
			}
			var body:Null<String> = msg.body;
			var r = Client.request(url.split("#")[0], {
				method: method,
				headerList: headers,
				body: body == null ? null : Base64.decode(body),
				followRedirects: false,
				kind: kind
			});
			if (cred) {
				network.storeResponseCookies(url, r.headerList, top);
				if (at == own && Lambda.exists(r.headerList, h -> h[0].toLowerCase() == "set-cookie"))
					send(Protocol.cmdCookieSync(msg.pid ?? 0, network.cookieHeaderFor(page, false, top)), null);
			}
			// (what a worker's script or a frame's form asked for, without cookies: what anyone would be given)
			var open = at == own || shared(r, origin, cred) || !cred && (kind == "Script" || kind == "Document") && (!isPrivate(url) || isPrivate(page));
			send({t: "net_res", rid: rid, ok: true, status: r.status, err: null, text: r.statusText, url: r.url, list: readable(r.headerList, open)}, open ? r.body : null);
		} catch (e:Exception) {
			send({t: "net_res", rid: rid, ok: false, status: 0, err: e.message, url: url}, null);
		}
	}

	@:typescript public static function methodOk(method:String):Bool
		return ~/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.match(method) && !~/^(connect|trace|track)$/i.match(method);

	// What a page may say about itself: an origin and a referrer of the process's own site, nothing that is
	// the browser's or the connection's to say
	@:typescript public static function wire(list:Array<Array<String>>, own:String, siteKey:String):Array<Array<String>> {
		var out = [];
		for (h in list) {
			var name = h[0].toLowerCase(), value = h[1];
			if (!~/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.match(name) || ~/[\r\n\x00]/.match(value)) continue;
			if (~/^(cookie2?|host|connection|keep-alive|content-length|transfer-encoding|te|trailer|upgrade|expect|via|proxy-.*|sec-.*)$/.match(name)) continue;
			if (name == "origin" && value != "null" && (SiteStore.originOf(value) == "" || SiteKey.ofUrl(value) != siteKey)) value = own;
			if (name == "referer" && SiteKey.ofUrl(value) != siteKey) continue;
			out.push([h[0], value]);
		}
		return out;
	}

	static function header(list:Array<Array<String>>, name:String):Null<String> {
		for (h in list)
			if (h[0].toLowerCase() == name) return h[1];
		return null;
	}

	// CORS's check, the server's word for it
	static function shared(r:Reply, origin:String, cred:Bool):Bool
		return mayRead(r.header("access-control-allow-origin"), r.header("access-control-allow-credentials"), origin, cred);

	@:typescript public static function mayRead(allowed:Null<String>, credentials:Null<String>, origin:String, cred:Bool):Bool {
		if (allowed == null) return false;
		return cred ? allowed.trim() == origin && credentials != null && credentials.trim() == "true" : allowed.trim() == "*" || allowed.trim() == origin;
	}

	// (closed: what Fetch's algorithm goes on with, to say itself that it is)
	static function readable(list:Array<Array<String>>, open:Bool):Array<Array<String>>
		return list.filter(h -> {
			var name = h[0].toLowerCase();
			return !~/^set-cookie2?$/.match(name) && (open || ~/^(location|access-control-.*|cross-origin-resource-policy|referrer-policy)$/.match(name));
		});

	@:typescript public static function kindOf(kind:Null<String>):String
		return switch kind {
			case "Document" | "Stylesheet" | "Script" | "Image" | "Font" | "Media" | "Fetch" | "XHR": kind;
			case _: "Other";
		}

	// this machine or its network, by its address or its name
	@:typescript public static function isPrivate(url:String):Bool {
		var host = SiteKey.hostOf(url) ?? "";
		if (host.startsWith("[")) return true;
		return host.indexOf(".") < 0 || ~/(^|\.)(localhost|local|internal|lan|home|test)\.?$/.match(host)
			|| ~/^(0|10|127|169\.254|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\./.match(host) || ~/^[0-9.]+$/.match(host);
	}

	// Another site's page or data, asked for as an image or a script: not given (ORB, what a page taken over
	// would read it by). Its type alone is not enough: servers are wrong about scripts'
	@:typescript public static function blocked(ct:String, start:String):Bool {
		var type = ct.split(";")[0].trim().toLowerCase(), text = start.ltrim();
		return switch type {
			case "text/html" | "application/xhtml+xml" | "text/xml" | "application/xml": text.startsWith("<") && !~/<svg[\s>]/i.match(text);
			case "application/json" | "text/json": text.startsWith("{") || text.startsWith("[");
			case _: type.endsWith("+json");
		}
	}

	// ---- EventSource and WebSocket: a channel each, numbered by the process ----

	public function open(msg:Dynamic, page:String, siteKey:String):Void {
		var cid:Int = msg.cid ?? 0, url = Url.parse(msg.url ?? ""), list:Array<Array<String>> = (msg.list : Null<Array<Array<String>>>) ?? [];
		if (cid <= 0 || channels.exists(cid)) return;
		var own = SiteStore.originOf(page), socket = msg.kind == "socket";
		var fits = url != null && own != "" && (socket ? url.scheme == "ws" || url.scheme == "wss" : url.scheme == "http" || url.scheme == "https");
		if (!fits || Lambda.count(channels) >= MAX_CHANNELS) return send({t: "chan", cid: cid, ev: "end", err: "not allowed"}, null);
		var channel = {task: null, socket: null};
		channels.set(cid, channel);
		var headers = wire(list, own, siteKey), origin = header(headers, "origin") ?? own;
		channel.task = Async.launch(_ -> {
			if (socket) {
				// (as it was asked for: its Origin is who may connect)
				var ws = WebSocketClient.open(url, {origin: origin, protocols: [for (h in list) if (h[0] == "protocol") h[1]]});
				channel.socket = ws;
				send({t: "chan", cid: cid, ev: "open", text: ws.protocol}, null);
				while (true) {
					var m = ws.receive();
					if (m == null) break;
					switch m {
						case Text(s): send({t: "chan", cid: cid, ev: "text"}, Bytes.ofString(s));
						case Binary(b): send({t: "chan", cid: cid, ev: "data"}, b);
					}
				}
				send({t: "chan", cid: cid, ev: "end", code: ws.code, text: ws.reason}, null);
				return;
			}
			var stream = HttpStream.get(url, headers);
			try {
				var pairs = [for (k => v in stream.headers) [k, v]];
				var open = SiteStore.originOf(url.href()) == own
					|| mayRead(stream.headers.get("access-control-allow-origin"), stream.headers.get("access-control-allow-credentials"), origin, false);
				send({t: "chan", cid: cid, ev: "open", status: stream.status, list: readable(pairs, open)}, null);
				while (open) {
					var b = stream.read();
					if (b == null) break;
					send({t: "chan", cid: cid, ev: "data"}, b);
				}
			} catch (e:Exception) {
				stream.close();
				throw e;
			}
			stream.close();
			send({t: "chan", cid: cid, ev: "end"}, null);
		});
		channel.task.onCompletion((_, e) -> {
			channels.remove(cid);
			if (e != null) send({t: "chan", cid: cid, ev: "end", err: e.message}, null);
		});
	}

	// What the page sends, in its order; a close after what is before it. None of it: the page is gone
	public function pass(msg:Dynamic):Void {
		var channel = channels.get(msg.cid ?? 0), kind:String = msg.kind ?? "";
		if (channel == null) return;
		var ws = channel.socket;
		if (kind == "drop" || ws == null) {
			channel.task.cancel();
			return;
		}
		var body = Base64.decode(msg.body ?? ""), code:Null<Int> = msg.code, reason:String = msg.reason ?? "";
		Async.launch(_ -> try switch kind {
			case "text": ws.send(Text(body.toString()));
			case "data": ws.send(Binary(body));
			case "close": ws.close(code, reason);
			case _:
		} catch (_:Exception) {});
	}

	public function close():Void
		for (c in [for (c in channels) c])
			c.task.cancel();
}
