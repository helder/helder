package helder.web.devtools;

import helder.core.async.Async;
import helder.core.async.Server;
import helder.core.dev.Agent;
import helder.web.async.http.Http;
import helder.web.async.http.WebSocket;

// A program's own devtools endpoint, as Chrome's --remote-debugging-port: for
// a program `helder dev` does not run (a release build of the browser), so
// Chrome's DevTools, Puppeteer, Playwright and chrome-devtools-mcp connect to
// it themselves. Asked for by --remote-debugging-port=<port> among the
// program's arguments or HELDER_REMOTE_DEBUGGING_PORT (0: a free port), in a
// program built with -D helder.devtools (helder.app's windows start it); its
// HTTP and WebSockets on the thread's loop (helder.core.async), which the
// app's loop turns. Chrome's line says where: `DevTools listening on ws://...`.
class DevtoolsServer {
	public static var port(default, null) = -1;
	static var server:Null<Server> = null;
	static var serving:Null<helder.core.async.Task<Void>> = null;

	// the port asked for, null for none
	public static function asked():Null<Int> {
		for (a in Sys.args()) if (StringTools.startsWith(a, "--remote-debugging-port=")) return Std.parseInt(a.substr(24));
		var v = Sys.getEnv("HELDER_REMOTE_DEBUGGING_PORT");
		return v == null || v == "" ? null : Std.parseInt(v);
	}

	// serving where asked, once (nothing asked: nothing done)
	public static function start() {
		if (port >= 0) return;
		var p = asked();
		if (p == null) return;
		listen(p);
	}

	public static function listen(at:Int, host = "127.0.0.1"):Int {
		var server = DevtoolsServer.server = Server.listen(host, at);
		port = server.port;
		Sys.stderr().writeString('\nDevTools listening on ws://$host:$port${Endpoints.BROWSER}\n');
		serving = Async.launch(_ -> Http.serve(server, serve));
		return port;
	}

	// the endpoint closed, its connections too: a client that keeps one for
	// its next request (libcurl's cache) would hold the loop open
	public static function close() {
		server?.close();
		serving?.cancel();
		server = null;
		serving = null;
		port = -1;
	}

	@:coroutine static function serve(req:Request):Null<Response> {
		var s = Endpoints.socket(req.path);
		if (s != null && WebSocket.wants(req)) {
			client(WebSocket.upgrade(req), s.target);
			return null;
		}
		return Endpoints.answer(req, Agent.product, [for (t in Agent.list()) t.info()]) ?? Response.text("not found", 404);
	}

	@:coroutine static function client(ws:WebSocket, target:Null<String>) {
		// (sent in order, one at a time: the agent's messages come from anywhere in a turn)
		var queue:Array<String> = [], sending = false;
		function send(text:String) {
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
		var c = Agent.connect(send, target == null ? null : Agent.find(target));
		var text;
		while ((text = try ws.receive() catch (_:haxe.Exception) null) != null) c.text(text);
		c.close();
	}
}
