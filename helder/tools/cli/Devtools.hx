package helder.tools.cli;

import haxe.Json;
import helder.web.async.http.Http;
import helder.web.async.http.WebSocket;
import helder.web.devtools.Endpoints;

// `helder dev` as the devtools' relay (helder/core/dev/README.md): clients
// (Chrome's DevTools, Puppeteer, Playwright, helder inspect) connect to its
// HTTP port as to Chrome's --remote-debugging-port, and their messages go to
// the program on its one connection, each tagged with the client's number
// (`c`), the program's back to that client. The relay is client 0 itself:
// the targets (for /json/list), the log (kept for a client that comes late
// or after a crash: the program's output and the builds' errors among it)
// and Dev.ready. A client's setup (each domain it enabled, the targets it
// attached) is sent again to each new build, and its requests in flight
// when a build ends are answered with an error, never left waiting. Dev is
// the relay's domain: the builds (Dev.built, buildError, reloaded,
// connected, exited, patched) to the clients that enable it.
class Devtools {
	static inline var LOG = 500;

	static final clients:Array<Client> = [];
	static final log:Array<Dynamic> = [];
	// the relay's own requests to the program (client 0), their answers
	static final pending = new Map<Int, Dynamic->Void>();
	static var nextId = 1;
	static var nextClient = 1;
	// the program's connection speaks the protocol (its hello came); what it said
	public static var connected(default, null) = false;
	static var program:Dynamic = null;
	static var targets:Array<Dynamic> = [];
	// what helder dev serves: its entry, target, and the last build
	public static var main = "";
	public static var target = "";
	static var build:Dynamic = null;

	// --- the program's side (DevCommand.connection)

	// a line of the protocol from the program
	@:coroutine public static function fromProgram(m:Dynamic, line:String) {
		if (m.method == "Dev.hello") {
			connected = true;
			program = m.params?.program;
			targets = [];
			request("Target.setDiscoverTargets", {discover: true});
			request("Target.getTargets", {}, r -> if (r.result != null) targets = r.result.targetInfos);
			request("Log.enable", {});
			request("Dev.enable", {});
			request("Hot.enable", {});
			for (c in clients) for (s in c.setup) DevCommand.sendLine(Json.stringify(tagged(c, s, -(nextId++))));
			broadcast("Dev.connected", {program: program});
			return;
		}
		var n:Int = m.c ?? 0;
		if (n == 0) {
			ours(m);
			return;
		}
		var c = Lambda.find(clients, x -> x.number == n);
		if (c == null) return;
		// (the answers to a setup sent again: the client had its own)
		if (m.id != null && m.method == null) {
			if (m.id < 0) return;
			c.waiting.remove(Std.int(m.id));
		}
		Reflect.deleteField(m, "c");
		c.send(Json.stringify(m));
	}

	// (client 0's: the relay's answers and events)
	@:coroutine static function ours(m:Dynamic) {
		if (m.method == null) {
			var f = pending.get(Std.int(m.id));
			pending.remove(Std.int(m.id));
			if (f != null) f(m);
			return;
		}
		switch (m.method : String) {
			case "Target.targetCreated":
				targets.push(m.params.targetInfo);
			case "Target.targetInfoChanged":
				targets = [for (t in targets) t.targetId == m.params.targetInfo.targetId ? m.params.targetInfo : t];
			case "Target.targetDestroyed":
				targets = [for (t in targets) if (t.targetId != m.params.targetId) t];
			case "Log.entryAdded":
				entry(m.params.entry);
			case "Hot.patched":
				DevCommand.patchFramed(m.params);
			case _:
		}
	}

	// the program's connection closed: what its clients wait for answered
	@:coroutine public static function programGone() {
		if (!connected) return;
		connected = false;
		targets = [];
		pending.clear();
		for (c in clients) {
			for (id => s in c.waiting) c.send(Json.stringify(withSession({id: id, error: {code: -32002, message: "the program's connection closed (a reload, or it ended)"}}, s)));
			c.waiting.clear();
			// (a target's session: its context gone with the build)
			if (c.has("Runtime")) c.send(Json.stringify({method: "Runtime.executionContextsCleared", params: {}}));
		}
	}

	// a request of ours (done: its answer, or nothing)
	@:coroutine public static function request(method:String, params:Dynamic, ?done:Dynamic->Void):Bool {
		if (!connected) return false;
		var id = nextId++;
		pending.set(id, done ?? (_ -> {}));
		DevCommand.sendLine(Json.stringify({c: 0, id: id, method: method, params: params ?? {}}));
		return true;
	}

	// a line of the program's output
	@:coroutine public static function output(line:String, err:Bool)
		entry({source: "other", level: err ? "error" : "info", text: line, timestamp: Sys.time() * 1000});

	// the CLI's events: a build, its errors, a reload, the program's end
	@:coroutine public static function built(ms:Int, size:String, ?phases:Dynamic) {
		build = {ok: true, ms: ms, size: size};
		if (phases != null) build.phases = phases;
		broadcast("Dev.built", build);
	}

	@:coroutine public static function buildError(ms:Int, message:String) {
		build = {ok: false, ms: ms, message: message};
		entry({source: "other", level: "error", text: message, timestamp: Sys.time() * 1000});
		broadcast("Dev.buildError", {ms: ms, message: message});
	}

	// live literals patched, nothing built: from the change seen to the frame that shows them
	@:coroutine public static function patched(params:Dynamic)
		broadcast("Dev.patched", params);

	@:coroutine public static function reloaded(ms:Int, build:Int)
		broadcast("Dev.reloaded", {ms: ms, build: build});

	@:coroutine public static function exited(code:Int) {
		entry({source: "other", level: "error", text: 'the program ended ($code)', timestamp: Sys.time() * 1000});
		broadcast("Dev.exited", {code: code});
	}

	// (an entry kept, and sent to the clients with Log on while no program sends its own)
	@:coroutine static function entry(e:Dynamic) {
		log.push(e);
		if (log.length > LOG) log.splice(0, log.length - LOG);
		if (e.source == "other" && e.url == null) for (c in clients) for (s in c.sessionsWith("Log"))
			c.send(Json.stringify(withSession({method: "Log.entryAdded", params: {entry: e}}, s)));
	}

	// --- the clients' side

	// what helder dev's HTTP port answers for the devtools (null: not theirs)
	@:coroutine public static function serve(req:Request):Null<Response> {
		var s = Endpoints.socket(req.path);
		if (s != null && WebSocket.wants(req)) {
			client(WebSocket.upgrade(req), s.target);
			return null;
		}
		return Endpoints.answer(req, program?.name ?? main, connected ? targets : []);
	}

	@:coroutine static function client(ws:WebSocket, target:Null<String>) {
		var c = new Client(ws, nextClient++, target);
		clients.push(c);
		var text;
		while ((text = try ws.receive() catch (_:haxe.Exception) null) != null) {
			var m:Dynamic = try Json.parse(text) catch (_:Dynamic) null;
			if (m == null || m.method == null) continue;
			fromClient(c, m);
		}
		clients.remove(c);
		if (connected) DevCommand.sendLine(Json.stringify({c: 0, method: "Dev.closed", params: {c: c.number}}));
	}

	@:coroutine static function fromClient(c:Client, m:Dynamic) {
		var method:String = m.method;
		var session:Null<String> = m.sessionId;
		switch method {
			case "Dev.hello":
				answer(c, m, {server: "helder dev", program: connected ? program : null, entry: main, target: target, build: build});
				return;
			case "Dev.enable":
				c.dev = true;
				answer(c, m, {});
				return;
			case "Dev.disable":
				c.dev = false;
				answer(c, m, {});
				return;
			case "Dev.reload":
				fail(c, m, -32601, "Dev.reload is helder dev's (a change to a source reloads)");
				return;
			case "Log.enable":
				// (the log helder dev kept: the program's output, the builds' errors)
				for (e in log) if (e.source == "other" && e.url == null) c.send(Json.stringify(withSession({method: "Log.entryAdded", params: {entry: e}}, session)));
			case _:
		}
		var setup = StringTools.endsWith(method, ".enable") || method == "Target.setDiscoverTargets" || method == "Target.setAutoAttach"
			|| method == "Target.attachToTarget";
		if (setup) c.setup.push(m);
		if (StringTools.endsWith(method, ".disable")) {
			var d = method.substr(0, method.indexOf(".") + 1);
			c.setup = [for (x in c.setup) if (!((x.method : String).indexOf(d) == 0 && x.sessionId == session)) x];
		}
		if (!connected) {
			if (setup) answer(c, m, {});
			else fail(c, m, -32001, "no program connected" + (target == "web" ? " (the page's agent is to come)" : ""));
			return;
		}
		if (m.id != null) c.waiting.set(Std.int(m.id), session);
		DevCommand.sendLine(Json.stringify(tagged(c, m, m.id)));
	}

	static function tagged(c:Client, m:Dynamic, id:Dynamic):Dynamic {
		var o:Dynamic = {c: c.number, id: id, method: m.method, params: m.params ?? {}};
		if (m.sessionId != null) o.sessionId = m.sessionId;
		if (c.target != null) o.target = c.target;
		return o;
	}

	static function withSession(o:Dynamic, session:Null<String>):Dynamic {
		if (session != null) o.sessionId = session;
		return o;
	}

	@:coroutine static function answer(c:Client, m:Dynamic, result:Dynamic)
		if (m.id != null) c.send(Json.stringify(withSession({id: m.id, result: result}, m.sessionId)));

	@:coroutine static function fail(c:Client, m:Dynamic, code:Int, message:String)
		if (m.id != null) c.send(Json.stringify(withSession({id: m.id, error: {code: code, message: message}}, m.sessionId)));

	@:coroutine static function broadcast(method:String, params:Dynamic)
		for (c in clients.copy()) if (c.dev) c.send(Json.stringify({method: method, params: params}));
}

private class Client {
	public final ws:WebSocket;
	public final number:Int;
	public final target:Null<String>;
	// the messages that set it up (each enable, auto-attach), sent again to each build
	public var setup:Array<Dynamic> = [];
	// its requests in flight, by id (their session)
	public final waiting = new Map<Int, Null<String>>();
	public var dev = false;

	public function new(ws, number, target) {
		this.ws = ws;
		this.number = number;
		this.target = target;
	}

	public function has(domain:String):Bool
		return Lambda.exists(setup, m -> m.method == domain + ".enable");

	// (the sessions that enabled domain: null its own)
	public function sessionsWith(domain:String):Array<Null<String>>
		return [for (m in setup) if (m.method == domain + ".enable") (m.sessionId : Null<String>)];

	@:coroutine public function send(text:String)
		try ws.send(text) catch (_:haxe.Exception) {};
}
