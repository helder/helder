package engine;

import helder.core.async.Async;
import helder.core.async.Server;
import helder.web.async.http.Http;
import helder.web.async.http.WebSocket;
import helder.web.crypto.Entropy;
import helder.web.devtools.Endpoints;

// A tab's devtools, from when it is asked for until it is closed: served by
// the browser at an address no one else can guess, each message passed on to
// the content process, which has no port of its own. A scoped one (Change
// Helder's "Fix this": handed to a coding agent) reaches that one page alone:
// no sessions, no Target or Browser domain (the process may hold other tabs
// of the site), no inspector page.
class DevtoolsRelay {
	// (host:port/path: the WebSocket's)
	public final address:String;

	static var nextId = 1;

	// (what a scoped relay passes on: the page's own domains)
	static final PAGE_DOMAINS = [
		"Accessibility", "Animation", "CSS", "Console", "DOM", "DOMDebugger", "DOMSnapshot", "Debugger", "Emulation", "HeapProfiler", "Input",
		"Inspector", "LayerTree", "Log", "Memory", "Network", "Overlay", "Page", "Performance", "Profiler", "Runtime", "Schema"
	];

	final server:Server;
	final path:String;
	final proc:SiteProcess;
	final pageId:Int;
	final scoped:Bool;
	final clients = new Map<Int, String->Void>();
	final listener:(page:Int, client:Int, text:String) -> Void;

	public function new(proc:SiteProcess, pageId:Int, scoped = false) {
		this.proc = proc;
		this.pageId = pageId;
		this.scoped = scoped;
		path = "/devtools/page/" + Entropy.bytes(16).toHex();
		server = Server.listen("127.0.0.1", 0);
		address = '127.0.0.1:${server.port}$path';
		listener = (page, client, text) -> {
			var send = clients.get(client);
			if (page == pageId && send != null) send(text);
		}
		proc.onCdp.push(listener);
		Async.launch(_ -> Http.serve(server, serve));
	}

	public function close():Void {
		server.close();
		proc.onCdp.remove(listener);
		for (id in clients.keys())
			proc.send({t: "cdp_end", cid: id});
		clients.clear();
	}

	@:coroutine function serve(req:Request):Null<Response> {
		if (req.path == path && WebSocket.wants(req)) {
			client(WebSocket.upgrade(req));
			return null;
		}
		// (the inspector's page: it names no target, the address has it)
		return (!scoped && req.path == "/devtools/inspector.html" ? Endpoints.answer(req, "browser", []) : null) ?? Response.text("not found", 404);
	}

	@:coroutine function client(ws:WebSocket) {
		var id = nextId++, queue:Array<String> = [], sending = false;
		var send = text -> {
			queue.push(text);
			if (sending) return;
			sending = true;
			Async.launch(_ -> {
				while (queue.length > 0) {
					var t = queue.shift();
					try ws.send(t) catch (_:haxe.Exception) queue.resize(0);
				}
				sending = false;
			});
		}
		clients.set(id, send);
		var text;
		while ((text = try ws.receive() catch (_:haxe.Exception) null) != null && clients.exists(id)) {
			var refused = scoped ? refuse(text) : null;
			if (refused != null) send(refused) else proc.send({t: "cdp", pid: pageId, cid: id, text: text});
		}
		if (clients.remove(id)) proc.send({t: "cdp_end", cid: id});
	}

	// a scoped relay's answer to what it doesn't pass on, null for what it does
	public static function refuse(text:String):Null<String> {
		var msg:Dynamic = try haxe.Json.parse(text) catch (_:Dynamic) null;
		var method:Null<String> = msg == null ? null : Std.isOfType(msg.method, String) ? msg.method : null;
		var domain = method == null ? "" : method.split(".")[0];
		if (method != null && msg.sessionId == null && PAGE_DOMAINS.contains(domain)) return null;
		var id:Dynamic = msg == null || !Std.isOfType(msg.id, Int) ? 0 : msg.id;
		return haxe.Json.stringify({id: id, error: {code: -32601, message: '${method ?? "message"}: not available on this tab\'s link'}});
	}
}
