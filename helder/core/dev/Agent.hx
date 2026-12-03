package helder.core.dev;

import haxe.Json;

// The program's side of the devtools protocol (README.md here): the Chrome
// DevTools Protocol, so Chrome's DevTools, Puppeteer, Playwright and
// chrome-devtools-mcp drive a helder program as they drive Chrome, with
// helder's own domains (Dev, Hot, Frame, Ui, Assets) beside CDP's.
//
// A connection is a client's WebSocket: through `helder dev` (Hot's
// connection to it carries every client's messages, each tagged with its
// connection's number, `c`) or straight to the program (DevtoolsServer,
// --remote-debugging-port). A connection's messages without a sessionId are
// its own session's: the browser's (/devtools/browser), or a target's
// (/devtools/page/<id>); Target.attachToTarget and setAutoAttach make
// sessions of a target on it (flat sessions: sessionId on each message).
// Targets are the program's windows (helder.app.ui.UiWindow); a program with
// none is one target of its own.
//
// Libraries add domains (Agent.method, Agent.handle) without this package
// depending on them: helder.js the Runtime, Debugger and Console domains,
// helder.web Network, helder.app Page, DOM, Input and Accessibility. A
// domain costs nothing until a session enables it: its library asks
// Agent.enabled before it builds an event. The agent is linked only where
// something names it: Hot in dev builds (-D hxmc.dev), DevtoolsServer where
// a program has -D helder.devtools.
class Agent {
	public static inline var PROTOCOL = "1.3";

	// a client connected
	public static var on(default, null) = false;
	// Frame enabled: Hot.framed calls frame
	public static var framing(default, null) = false;
	// the GC bytes the agent allocated itself (taken out of the frames' counts)
	public static var own = 0.0;

	static final methods = new Map<String, (Dynamic, Session) -> Dynamic>();
	static final connections:Array<Connection> = [];
	// the domains enabled, by how many sessions
	static final counts = new Map<String, Int>();
	public static final targets:Array<Target> = [];
	// a program of no window's target
	static var program:Null<Target> = null;
	// (the methods no domain has, said once each)
	static final missing = new Map<String, Bool>();
	static final entries:Array<Dynamic> = [];
	static var trace0:Null<(v:Dynamic, ?infos:Null<haxe.PosInfos>) -> Void> = null;
	static var nextTarget = 1;
	static var started = false;
	// the program's name, as the endpoints and Browser.getVersion say it
	public static var product = "helder";
	// what makes a new target (Target.createTarget: a window the program opens), its id
	public static var create:Null<String->Null<Target>> = null;

	// a method a library adds (params to result; throw an RpcError, or anything, for an error)
	public static function method(name:String, f:Dynamic->Dynamic)
		methods.set(name, (p, _) -> f(p));

	// a method that needs its session (the target it is on, the connection)
	public static function handle(name:String, f:(Dynamic, Session) -> Dynamic) {
		init();
		methods.set(name, f);
	}

	// whether a session has domain enabled: an event of it is worth making
	public static inline function enabled(domain:String):Bool
		return on && counts.exists(domain);

	// an event to every session that enabled its domain (target: only its sessions)
	public static function event(method:String, params:Dynamic, ?target:Target) {
		if (!on) return;
		var domain = method.substr(0, method.indexOf("."));
		for (c in connections) for (s in c.sessions)
			if (s.domains.exists(domain) && (target == null || s.target == target)) c.send(s, {method: method, params: params});
	}

	// an event whose params are JSON already (Frames: written without a value made)
	public static function raw(method:String, params:String) {
		if (!on) return;
		var domain = method.substr(0, method.indexOf("."));
		for (c in connections) for (s in c.sessions)
			if (s.domains.exists(domain)) c.sendRaw(s, '"method":"' + method + '","params":' + params);
	}

	// (the older name: an event)
	public static inline function notify(method:String, params:Dynamic)
		event(method, params);

	// a target (a window): told to the clients that discover targets, attached where they auto-attach
	public static function target(type:String, title:String, url:String, ?host:Dynamic):Target {
		init();
		var t = new Target("page-" + nextTarget++, type, title, url, host);
		targets.push(t);
		if (program != null) {
			var p = program;
			program = null;
			removed(p);
		}
		for (c in connections) c.created(t);
		return t;
	}

	public static function changed(t:Target)
		for (c in connections) c.changed(t);

	public static function removed(t:Target) {
		targets.remove(t);
		for (c in connections) c.destroyed(t);
	}

	// the targets as clients see them: the windows, else the program itself
	public static function list():Array<Target> {
		if (targets.length > 0) return targets;
		if (program == null) program = new Target("page-0", "page", product, "about:blank", null);
		return [program];
	}

	public static function find(id:String):Null<Target> {
		for (t in list()) if (t.id == id) return t;
		return null;
	}

	// a client's connection (target: the one its messages without a sessionId are on)
	public static function connect(send:String->Void, ?target:Target, ?tag:Int):Connection {
		init();
		var c = new Connection(send, target, tag);
		connections.push(c);
		on = true;
		return c;
	}

	@:allow(helder.core.dev.Connection) static function closed(c:Connection) {
		connections.remove(c);
		for (s in c.sessions) for (d in s.domains.keys()) disabled(d);
		c.sessions.resize(0);
		on = connections.length > 0;
	}

	// (the line to `helder dev`: Hot's connection)
	public static var relayOut:String->Void = _ -> {};

	// the clients `helder dev` relays: its connection numbers to connections
	static final relayed = new Map<Int, Connection>();

	// a message `helder dev` relayed (c: its client; Dev.closed {c}: that client gone)
	public static function relay(m:Dynamic) {
		var n:Int = m.c ?? 0;
		if (m.method == "Dev.closed") {
			var c = relayed.get(m.params?.c ?? -1);
			if (c != null) {
				relayed.remove(m.params.c);
				c.close();
			}
			return;
		}
		var c = relayed.get(n);
		if (c == null) {
			// (a client on a target's endpoint: helder dev names it)
			var t = m.target == null ? null : find(m.target);
			c = connect(relayOut, t, n);
			relayed.set(n, c);
		}
		c.receive(m);
	}

	// a helder warning (a fetch failed, a style sheet's error, a script refused) as Log.entryAdded
	// (level: verbose, info, warning, error; source: network, rendering, security, javascript, other)
	public static function log(level:String, source:String, text:String, ?url:String, ?line:Int) {
		if (!started) return;
		var e:Dynamic = {source: source, level: level, text: text, timestamp: Date.now().getTime()};
		if (url != null) e.url = url;
		if (line != null) e.lineNumber = line;
		entries.push(e);
		if (entries.length > 200) entries.shift();
		event("Log.entryAdded", {entry: e});
	}

	static function init() {
		if (started) return;
		started = true;
		var name = haxe.macro.Compiler.getDefine("helder.name");
		if (name != null && name != "" && name != "1") product = name;
		methods.set("Browser.getVersion", (_, _) -> {
			protocolVersion: PROTOCOL,
			product: "helder/" + product,
			revision: "",
			userAgent: "Mozilla/5.0 (helder) " + product,
			jsVersion: ""
		});
		methods.set("Browser.close", (_, _) -> {
			Sys.exit(0);
			return {};
		});
		for (m in ["Browser.setDownloadBehavior", "Browser.grantPermissions", "Browser.resetPermissions", "Runtime.runIfWaitingForDebugger",
			"Target.setRemoteLocations", "Log.startViolationsReport", "Log.stopViolationsReport", "Log.clear"])
			methods.set(m, (_, _) -> ok());
		methods.set("Browser.getWindowForTarget", (_, _) -> {windowId: 1, bounds: {left: 0, top: 0, width: 800, height: 600, windowState: "normal"}});
		methods.set("Target.getBrowserContexts", (_, _) -> {browserContextIds: []});
		methods.set("Target.getTargets", (_, _) -> {targetInfos: [for (t in list()) t.info()]});
		methods.set("Target.getTargetInfo", (p, s) -> {
			var t = p?.targetId != null ? find(p.targetId) : s.target;
			return t == null ? browserInfo() : t.info();
		});
		methods.set("Target.setDiscoverTargets", (p, s) -> {
			var was = s.conn.discover;
			s.conn.discover = p?.discover == true;
			if (s.conn.discover && !was) for (t in list()) s.conn.send(null, {method: "Target.targetCreated", params: {targetInfo: t.info()}});
			return {};
		});
		methods.set("Target.setAutoAttach", (p, s) -> {
			// (a target's own: its frames' and workers' targets, of which helder has none)
			if (s.target != null) return {};
			s.conn.autoAttach = p?.autoAttach == true;
			if (s.conn.autoAttach) for (t in list()) s.conn.attach(t, p?.waitForDebuggerOnStart == true);
			return {};
		});
		methods.set("Target.attachToTarget", (p, s) -> {
			var t = find(p?.targetId);
			if (t == null) throw new RpcError(-32602, "No target with given id found");
			return {sessionId: s.conn.attach(t, false).id};
		});
		methods.set("Target.attachToBrowserTarget", (_, s) -> {
			var b = new Session(s.conn, null, "browser-" + s.conn.number);
			s.conn.sessions.push(b);
			return {sessionId: b.id};
		});
		methods.set("Target.detachFromTarget", (p, s) -> {
			for (x in s.conn.sessions.copy()) if (x.id != null && x.id == p?.sessionId) s.conn.detach(x);
			return {};
		});
		methods.set("Target.activateTarget", (_, _) -> ok());
		methods.set("Target.createTarget", (p, _) -> {
			var t = create == null ? null : create(p?.url ?? "about:blank");
			if (t == null) throw new RpcError(-32000, "Target.createTarget: this program opens no window");
			return {targetId: t.id};
		});
		methods.set("Target.closeTarget", (p, _) -> {
			var t = find(p?.targetId);
			if (t == null) throw new RpcError(-32602, "No target with given id found");
			if (t.close == null) return {success: false};
			t.close();
			return {success: true};
		});
		methods.set("Log.enable", (_, s) -> {
			for (e in entries) s.conn.send(s, {method: "Log.entryAdded", params: {entry: e}});
			if (trace0 == null) {
				trace0 = haxe.Log.trace;
				haxe.Log.trace = logTrace;
			}
			return {};
		});
		methods.set("Log.disable", (_, _) -> {
			if (!counts.exists("Log") && trace0 != null) {
				haxe.Log.trace = trace0;
				trace0 = null;
			}
			return {};
		});
		#if (hxmc.dev && !macro)
		methods.set("Dev.state", (_, _) -> helder.core.dev.Hot.state());
		methods.set("Frame.enable", (p, _) -> Frames.enable(p == null || p.interval == null ? 100 : p.interval));
		methods.set("Frame.disable", (_, _) -> Frames.disable());
		#end
	}

	public static function ok():Dynamic
		return {};

	static function browserInfo():Dynamic
		return {targetId: "browser", type: "browser", title: product, url: "", attached: true, canAccessOpener: false};

	// (HELDER_DEVTOOLS_LOG=1: each method asked for, on stderr, and whether it was answered or failed)
	static final logged = Sys.getEnv("HELDER_DEVTOOLS_LOG") == "1";

	@:allow(helder.core.dev.Connection) static function call(s:Session, m:Dynamic) {
		var name:String = m.method;
		if (logged) Sys.stderr().writeString('devtools< $name ${s.id ?? ""}\n');
		var id:Dynamic = m.id;
		var dot = name.indexOf("."), domain = name.substr(0, dot), verb = name.substr(dot + 1);
		var f = methods.get(name);
		// (a domain's enable and disable kept here: what Agent.enabled answers)
		if (verb == "enable" && !s.domains.exists(domain) && (f != null || known(domain))) {
			s.domains.set(domain, true);
			counts.set(domain, (counts.get(domain) ?? 0) + 1);
		} else if (verb == "disable" && s.domains.exists(domain)) {
			s.domains.remove(domain);
			disabled(domain);
		}
		if (f == null) {
			if ((verb == "enable" || verb == "disable") && known(domain)) {
				s.conn.reply(s, id, {}, null);
				return;
			}
			if (!missing.exists(name)) {
				missing.set(name, true);
				Sys.stderr().writeString('devtools: $name is not implemented\n');
			}
			s.conn.reply(s, id, null, {code: -32601, message: '\'$name\' wasn\'t found'});
			return;
		}
		var result:Dynamic = null;
		var error:Dynamic = null;
		var b = begin();
		try result = f(m.params ?? {}, s) catch (e:RpcError) error = {code: e.code, message: e.message} catch (e:Dynamic) error = {code: -32000, message: Std.string(e)};
		end(b);
		if (Std.isOfType(result, Later)) (result : Later).bind(s, id);
		else s.conn.reply(s, id, result, error);
	}

	// (a domain some method is of)
	static function known(domain:String):Bool {
		if (["Log", "Target", "Browser", "Dev", "Hot", "Frame", "Headless", "Ui", "Assets"].contains(domain)) return true;
		for (k in methods.keys()) if (StringTools.startsWith(k, domain + ".")) return true;
		return false;
	}

	static function disabled(domain:String) {
		var n = (counts.get(domain) ?? 1) - 1;
		if (n > 0) counts.set(domain, n) else counts.remove(domain);
		if (n <= 0 && domain == "Log" && trace0 != null) {
			haxe.Log.trace = trace0;
			trace0 = null;
		}
	}

	// a node's id, the same in every domain (DOM's nodeId and backendNodeId, Accessibility's backendDOMNodeId)
	static final nodeIds = new haxe.ds.ObjectMap<{}, Int>();
	static final nodesById = new Map<Int, {}>();
	static var nextNode = 1;

	public static function nodeId(n:{}):Int {
		var i = nodeIds.get(n);
		if (i != null) return i;
		nodeIds.set(n, i = nextNode++);
		nodesById.set(i, n);
		return i;
	}

	public static function node(id:Int):Null<Dynamic>
		return nodesById.get(id);

	// a result a method gives later (a promise awaited, a navigation): return it, then answer it
	public static function later():Later
		return new Later();

	// (Log enabled) a trace as an entry too
	static function logTrace(v:Dynamic, ?pos:haxe.PosInfos) {
		trace0(v, pos);
		var s = Std.string(v);
		if (pos != null && pos.customParams != null) for (p in pos.customParams) s += ", " + Std.string(p);
		log("info", "other", s, pos?.fileName, pos == null ? null : pos.lineNumber - 1);
	}

	// Hot.dispose: the domains off (the GC's stats too: no report at exit)
	@:allow(helder.core.dev.Hot) static function dispose() {
		#if (hxmc.dev && !macro)
		if (framing) Frames.disable();
		#end
		if (trace0 != null) haxe.Log.trace = trace0;
		trace0 = null;
	}

	// seconds, for durations
	public static inline function now():Float
		return haxe.Timer.stamp();

	// around the agent's own work while Frame is on: its garbage counted apart
	public static inline function begin():Float
		return #if (hxmc.dev && !macro) framing ? GcCounters.bytes() : #end 0;

	public static inline function end(b:Float) {
		#if (hxmc.dev && !macro) if (framing) own += GcCounters.bytes() - b; #end
	}

	// Hot.poll, at the start of a turn (a frame's work from here to framed)
	public static inline function turn() {
		#if (hxmc.dev && !macro) if (framing) Frames.turn(); #end
	}

	// Hot.framed, after each frame
	public static inline function frame() {
		#if (hxmc.dev && !macro) if (framing) Frames.frame(); #end
	}

	@:allow(helder.core.dev.Frames) static function setFraming(v:Bool)
		framing = v;

	// a message as JSON
	public static function json(m:Dynamic):String
		return Json.stringify(m);
}

// A client's connection: its sessions (the first its own, sessionId null)
class Connection {
	static var count = 0;

	public final number = ++count;
	public final sessions:Array<Session> = [];
	public var discover = false;
	public var autoAttach = false;
	final out:String->Void;
	// (helder dev's number for it: on each message to it)
	final tag:Null<Int>;

	public function new(out:String->Void, target:Null<Target>, tag:Null<Int>) {
		this.out = out;
		this.tag = tag;
		sessions.push(new Session(this, target, null));
	}

	// a client's message
	public function receive(m:Dynamic) {
		if (m == null || m.method == null) return;
		var s = session(m.sessionId);
		if (s == null) {
			send(null, {id: m.id, error: {code: -32001, message: 'Session with given id not found.'}, sessionId: m.sessionId});
			return;
		}
		Agent.call(s, m);
	}

	public function text(t:String) {
		var m:Dynamic = try Json.parse(t) catch (_:Dynamic) null;
		receive(m);
	}

	public function close()
		Agent.closed(this);

	function session(id:Null<String>):Null<Session> {
		for (s in sessions) if (s.id == id) return s;
		return null;
	}

	@:allow(helder.core.dev) function send(s:Null<Session>, m:Dynamic) {
		if (s != null && s.id != null) m.sessionId = s.id;
		if (tag != null) m.c = tag;
		out(Json.stringify(m));
	}

	@:allow(helder.core.dev) function sendRaw(s:Session, fields:String)
		out("{" + fields + (s.id != null ? ',"sessionId":' + Json.stringify(s.id) : "") + (tag != null ? ',"c":' + tag : "") + "}");

	@:allow(helder.core.dev) function reply(s:Session, id:Dynamic, result:Dynamic, error:Dynamic)
		send(s, error != null ? {id: id, error: error} : {id: id, result: result ?? {}});

	@:allow(helder.core.dev) function attach(t:Target, waiting:Bool):Session {
		for (s in sessions) if (s.target == t && s.id != null) return s;
		var s = new Session(this, t, t.id + "." + (tag ?? number));
		sessions.push(s);
		t.attached++;
		send(sessions[0], {method: "Target.attachedToTarget", params: {sessionId: s.id, targetInfo: t.info(), waitingForDebugger: waiting}});
		return s;
	}

	@:allow(helder.core.dev) function detach(s:Session) {
		sessions.remove(s);
		for (d in s.domains.keys()) @:privateAccess Agent.disabled(d);
		if (s.target != null) s.target.attached--;
		send(sessions[0], {method: "Target.detachedFromTarget", params: {sessionId: s.id, targetId: s.target?.id}});
	}

	@:allow(helder.core.dev) function created(t:Target) {
		if (discover) send(null, {method: "Target.targetCreated", params: {targetInfo: t.info()}});
		if (autoAttach) attach(t, false);
	}

	@:allow(helder.core.dev) function changed(t:Target)
		if (discover) send(null, {method: "Target.targetInfoChanged", params: {targetInfo: t.info()}});

	@:allow(helder.core.dev) function destroyed(t:Target) {
		for (s in sessions.copy()) if (s.target == t && s.id != null) detach(s);
		if (discover) send(null, {method: "Target.targetDestroyed", params: {targetId: t.id}});
	}
}

// A client's view of a target (or the browser, target null): the domains it enabled
class Session {
	public final conn:Connection;
	public final target:Null<Target>;
	public final id:Null<String>;
	public final domains = new Map<String, Bool>();

	public function new(conn, target, id) {
		this.conn = conn;
		this.target = target;
		this.id = id;
	}

	// an event to this session alone
	public function event(method:String, params:Dynamic)
		conn.send(this, {method: method, params: params});
}

// A window (or the program), as CDP's targets: a page
class Target {
	public final id:String;
	public final type:String;
	public var title:String;
	public var url:String;
	// what the target is (the library that made it knows: a UiWindow)
	public final host:Dynamic;
	public var attached = 0;
	// (its document, helder.engine.dom's, where it shows one: what its scripts run in)
	public var document:Dynamic = null;
	// (closing it: Target.closeTarget)
	public var close:Null<Void->Void> = null;

	public function new(id, type, title, url, host) {
		this.id = id;
		this.type = type;
		this.title = title;
		this.url = url;
		this.host = host;
	}

	public function info():Dynamic
		return {targetId: id, type: type, title: title, url: url, attached: attached > 0, canAccessOpener: false, browserContextId: "default"};
}

// A method's result to come: Agent.later(), returned, then resolve or fail
class Later {
	var session:Null<Session> = null;
	var id:Dynamic = null;
	var done = false;
	var result:Dynamic = null;
	var error:Dynamic = null;

	public function new() {}

	@:allow(helder.core.dev.Agent) function bind(s:Session, id:Dynamic) {
		session = s;
		this.id = id;
		if (done) s.conn.reply(s, id, result, error);
	}

	public function resolve(r:Dynamic) {
		if (done) return;
		done = true;
		result = r;
		if (session != null) session.conn.reply(session, id, r, null);
	}

	public function fail(message:String, code = -32000) {
		if (done) return;
		done = true;
		error = {code: code, message: message};
		if (session != null) session.conn.reply(session, id, null, error);
	}
}

class RpcError {
	public final code:Int;
	public final message:String;

	public function new(code:Int, message:String) {
		this.code = code;
		this.message = message;
	}
}
