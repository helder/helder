package helder.core.dev;

import helder.core.async.Errors;
#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
#end

// Fast refresh's primitives (hxmc's docs/plans/dev-loop.md): what a
// state library calls so that its state survives a reload under `helder dev`.
// A reload is a fresh start: the new build runs its own main, and what it
// gets from the old one is data, by key. hxmc's signals (helder.view) and any
// other library use the same calls:
//
//   Hot.reloading            true while this build starts from a snapshot
//                            (until its first frame); false on a cold start
//   Hot.onSnapshot(f)        f runs before the swap, to save values; returns
//                            a function that removes f (when what it saves
//                            is gone)
//   Hot.onDispose(f)         f runs after the snapshot, before the new build
//                            starts: release what this build owns (effects,
//                            timers, sockets, GPU buffers); returns a remover
//   Hot.save(key, v, type)   v kept for the next build (haxe.Serializer, or
//                            encode: T->String)
//   Hot.load(key, type)      the value the last build saved under key (once;
//                            Unserializer, or decode: String->T), null when
//                            there is none or its type changed (logged)
//   Hot.typeOf((_ : T))      T's shape hashed when compiling (its fields and
//                            their types, recursively: HotMacro.hash); "" for
//                            a type that is not data, which is never kept.
//                            Haxe has no explicit type arguments: `(_ : T)`
//                            names T, any other expression gives its type
//   Hot.here()               the static identity of the place it is written:
//                            Type.method.variable (the variable the
//                            expression is assigned to, else #n, its order)
//   Hot.scope(name, f)       runs f with name nested in the keys made in it
//                            (a component instance, a list item); a name
//                            given twice in one scope becomes name#1, ...
//   Hot.path(), Hot.at(p, f) the current scope, and f run in a scope taken
//                            earlier (code that runs later: an effect again)
//
// Keys are relative to the scope: save and load resolve them against it
// (load also numbers a key loaded twice in one scope: key#1). Functions given
// to onSnapshot and onDispose run in the scope, and with the keys, of where
// they were given, so that save(key) there reaches what load(key) read.
//
// A program keeps a value with keep(key, () -> initial) (helder.core.dev.Keep, a
// definition: TypeScript's helder/app/dev the same), which these make.
//
// Without -D hxmc.dev every call compiles to nothing (macros: no argument is
// evaluated; load is null, reloading false, here and typeOf ""; scope and at
// call their function), so a library can call them unconditionally.
class Hot {
	#if (!hxmc.dev || macro)
	// (without -D hxmc.dev; and in the macro context, where a library's macro class is compiled too)
	public static var reloading(get, never):Bool;

	static inline function get_reloading():Bool
		return false;

	public static macro function onSnapshot(f:Expr):Expr
		return macro(helder.core.dev.Hot.none : Void->Void);

	public static macro function onDispose(f:Expr):Expr
		return macro(helder.core.dev.Hot.none : Void->Void);

	public static macro function save(key:Expr, value:Expr, type:Expr, rest:Array<Expr>):Expr
		return macro {};

	public static macro function load(key:Expr, type:Expr, rest:Array<Expr>):Expr
		return macro null;

	#if !hxmc.dev
	public static macro function typeOf(e:Expr):Expr
		return macro "";

	public static macro function here():Expr
		return macro "";
	#end

	public static macro function path():Expr
		return macro "";

	public static macro function scope(name:Expr, f:Expr):Expr
		return body(f);

	public static macro function at(path:Expr, f:Expr):Expr
		return body(f);

	@:noCompletion public static function none() {}

	#if macro
	// f's body when f is a function literal without arguments, else f()
	static function body(f:Expr):Expr {
		return switch f.expr {
			case EFunction(_, {args: [], expr: e}) if (e != null):
				switch e.expr {
					case EMeta({name: ":implicitReturn"}, {expr: EReturn(r)}) | EReturn(r) if (r != null): r;
					case _: macro $f();
				}
			case _: macro $f();
		}
	}
	#end
	#end
	#if hxmc.dev
	public static macro function typeOf(e:Expr):Expr
		return macro $v{HotMacro.hash(HotMacro.typeOfExpr(e))};

	public static macro function here():Expr
		return macro $v{HotMacro.here(Context.currentPos())};

	#if !macro
	public static var reloading(get, never):Bool;

	static function get_reloading():Bool {
		init();
		return restored != null && !settled;
	}

	public static function onSnapshot(f:Void->Void):Void->Void {
		return snapshots.add(f, frame.capture());
	}

	public static function onDispose(f:Void->Void):Void->Void {
		return disposals.add(f, frame.capture());
	}

	public static function save<T>(key:String, value:T, type:String, ?encode:T->String) {
		var k = frame.saveKey(key);
		if (type == "") {
			notKept.push(k);
			return;
		}
		var data = try encode != null ? encode(value) : haxe.Serializer.run(value) catch (e:Dynamic) {
			log('$k not kept: ' + Std.string(e));
			return;
		}
		saved.set(k, {type: type, data: data});
	}

	public static function load<T>(key:String, type:String, ?decode:String->T):Null<T> {
		init();
		var k = frame.loadKey(key);
		var r = restored;
		if (r == null) return null;
		var e = r.get(k);
		if (e == null) return null;
		r.remove(k);
		if (e.type != type) {
			log('$k reset: its type changed');
			return null;
		}
		return try decode != null ? decode(e.data) : haxe.Unserializer.run(e.data) catch (x:Dynamic) {
			log('$k reset: its value could not be read back (' + Std.string(x) + ')');
			null;
		}
	}

	public static function scope<R>(name:String, f:Void->R):R {
		var saved = frame;
		frame = new Frame(saved.child(name));
		try {
			var r = f();
			frame = saved;
			return r;
		} catch (e:haxe.Exception) {
			frame = saved;
			throw Errors.kept(e);
		}
	}

	public static function path():String
		return frame.path;

	public static function at<R>(path:String, f:Void->R):R {
		var saved = frame;
		frame = new Frame(path);
		try {
			var r = f();
			frame = saved;
			return r;
		} catch (e:haxe.Exception) {
			frame = saved;
			throw Errors.kept(e);
		}
	}

	// (keep(key, init)'s slot: the value kept, boxed with its initial
	// value's source, unless that changed; else init())
	@:noCompletion public static function keepValue<T>(key:String, type:String, source:String, init:Void->T):T {
		var last:Null<{v:T, i:String}> = load(key, type);
		if (last != null && last.i != source) {
			log((frame.path == "" ? "" : frame.path + "/") + key + " reset: its initial value changed");
			last = null;
		}
		var value:T = last != null ? last.v : init();
		onSnapshot(() -> save(key, {v: value, i: source}, type));
		return value;
	}

	// --- the dev loop's side (the dev server, @hxmc/cli's hxmc/bootstrap/dev.mjs) ---

	// the values the last build saved, by key, until asked for (null: a cold start)
	static var restored:Null<Map<String, {type:String, data:String}>> = null;
	static final saved = new Map<String, {type:String, data:String}>();
	static final notKept:Array<String> = [];
	static final snapshots = new Hooks();
	static final disposals = new Hooks();
	static var frame = new Frame("");
	static var started = false;
	static var settled = false;
	// (this build has handed over: its loop ends)
	static var done = false;
	// natively, the dev server's connection (hxmc.NativeNet's descriptor; -1: none)
	static var socket = -1;
	static var input = "";
	static var inbuf:Null<haxe.io.Bytes> = null;
	// the keys the last reload restored and nothing asked for (Runtime.state)
	static var dropped:Array<String> = [];
	// a Dev.reload's id (helder dev's protocol), its answer the saved one
	static var reloadId:Dynamic = null;

	static function log(s:String)
		Sys.stderr().writeString("helder.app.dev: " + s + "\n");

	// (this build's start: Dev.ready's startedAt, wall clock seconds, and ms to its first frame)
	static var startedAt = 0.0;
	static var startStamp = 0.0;

	static function init() {
		if (started) return;
		started = true;
		startedAt = Sys.time();
		startStamp = haxe.Timer.stamp();
		var data:Null<String> = null;
		#if (target.name != "hxmc")
		// (another target: a snapshot file only, no dev server)
		#if sys
		var file = Sys.getEnv("HXMC_DEV_SNAPSHOT");
		if (file != null && file != "" && sys.FileSystem.exists(file)) data = sys.io.File.getContent(file);
		#end
		#else
		if (hxmc.Platform.os() == 3) {
			var n = DevWeb.restore_length();
			if (n >= 0) data = fromPage(n, false).toString();
			webCallbacks();
			// (the page's devtools messages: Hot.literals' answers to it)
			helder.core.dev.Agent.relayOut = sendLine;
		} else {
			var file = Sys.getEnv("HXMC_DEV_SNAPSHOT");
			if (file != null && file != "" && sys.FileSystem.exists(file)) data = sys.io.File.getContent(file);
			var at = Sys.getEnv("HXMC_DEV");
			#if hxmc.dev_host
			// (Android: the dev server the APK was built for, through adb reverse)
			if (at == null || at == "") at = haxe.macro.Compiler.getDefine("hxmc.dev-server");
			#end
			if (at != null && at.indexOf(":") > 0) {
				var fd = hxmc.NativeNet.socket();
				if (fd >= 0 && hxmc.NativeNet.connect(fd, new sys.net.Host(at.substr(0, at.lastIndexOf(":"))).ip, Std.parseInt(at.substr(at.lastIndexOf(":") + 1)) ?? 0) >= 0) {
					hxmc.NativeNet.setBlocking(fd, false);
					socket = fd;
					hello();
				} else log("no dev server at " + at);
			}
		}
		#end
		if (data != null) restored = parse(data);
	}

	// the snapshot's format: haxe.Serializer's of an array of strings: key, type, data, key, ...
	static function parse(data:String):Null<Map<String, {type:String, data:String}>> {
		var m = new Map<String, {type:String, data:String}>();
		var a:Array<String> = try haxe.Unserializer.run(data) catch (e:Dynamic) {
			log("the snapshot could not be read (" + Std.string(e) + "): a cold start");
			return null;
		}
		var i = 0;
		while (i + 2 < a.length) {
			m.set(a[i], {type: a[i + 1], data: a[i + 2]});
			i += 3;
		}
		return m;
	}

	// the values to hand to the next build: what each onSnapshot function saves
	@:noCompletion public static function snapshot():String {
		init();
		notKept.resize(0);
		for (s in snapshots.list()) {
			var savedFrame = frame;
			frame = s.frame;
			try s.f() catch (e:Dynamic) log("a snapshot function failed: " + Std.string(e));
			frame = savedFrame;
		}
		var a:Array<String> = [];
		var n = 0;
		for (k => e in saved) {
			a.push(k);
			a.push(e.type);
			a.push(e.data);
			n++;
		}
		if (notKept.length > 0) log('$n values kept, ${notKept.length} not (not data): ' + notKept.join(", "));
		return haxe.Serializer.run(a);
	}

	// releases what this build owns (the onDispose functions, last given first)
	@:noCompletion public static function dispose() {
		var fs = disposals.list();
		fs.reverse();
		for (d in fs) {
			var savedFrame = frame;
			frame = d.frame;
			try d.f() catch (e:Dynamic) log("a dispose function failed: " + Std.string(e));
			frame = savedFrame;
		}
		helder.core.dev.Agent.dispose();
		done = true;
	}

	#if (hxmc.dev_host && target.name == "hxmc")
	static var settledAt = -1.0;

	// this build hands over to the library at path (its snapshot written):
	// what the host keeps left to it, the dev server told, main returns
	static function handOverTo(path:String) {
		helder.core.dev.Hosted.handOver(path);
		dispose();
		answerSaved();
		if (socket >= 0) hxmc.NativeNet.close(socket);
		socket = -1;
		Sys.stdout().flush();
	}
	#end

	// helder.app.os.App, at each turn of its loop: the dev server's messages (natively)
	@:noCompletion public static function poll():Bool {
		init();
		#if (hxmc.dev_host && target.name == "hxmc")
		// (tests, without a dev server: a build hands over to the next of the
		// libraries HXMC_DEV_NEXT lists (separated by ';') a second after its
		// first frame, its snapshot in HXMC_DEV_SNAPSHOT)
		if (settled && !done && helder.core.dev.Hosted.hosted()) {
			var next = Sys.getEnv("HXMC_DEV_NEXT");
			if (next != null && next != "") {
				if (settledAt < 0) settledAt = haxe.Timer.stamp();
				if (haxe.Timer.stamp() - settledAt > 1) {
					var k = next.indexOf(";");
					var lib = k < 0 ? next : next.substr(0, k);
					Sys.putEnv("HXMC_DEV_NEXT", k < 0 ? "" : next.substr(k + 1));
					var file = Sys.getEnv("HXMC_DEV_SNAPSHOT");
					if (file != null && file != "") sys.io.File.saveContent(file, snapshot());
					handOverTo(lib);
					return false;
				}
			}
		}
		#end
		#if (target.name == "hxmc")
		// (what the program printed, in the terminal as it prints it: its output is a pipe)
		if (hxmc.Platform.os() != 3) Sys.stdout().flush();
		if (socket < 0) return !done;
		helder.core.dev.Agent.turn();
		if (inbuf == null) inbuf = haxe.io.Bytes.alloc(4096);
		var buf = inbuf, own = helder.core.dev.Agent.begin();
		while (true) {
			var n = hxmc.NativeNet.recv(socket, buf, 0, buf.length);
			if (n == 0 || (n < 0 && !hxmc.NativeNet.blocked())) {
				// (the dev server is gone; HXMC_DEV_EXIT_WITH_SERVER=1: the program
				// with it, as the studio's previews are, never orphans)
				hxmc.NativeNet.close(socket);
				socket = -1;
				if (Sys.getEnv("HXMC_DEV_EXIT_WITH_SERVER") == "1") Sys.exit(0);
				helder.core.dev.Agent.end(own);
				return !done;
			}
			if (n < 0) break;
			input += buf.getString(0, n);
		}
		var nl;
		while ((nl = input.indexOf("\n")) >= 0) {
			var line = input.substr(0, nl);
			input = input.substr(nl + 1);
			var m:Dynamic = try haxe.Json.parse(line) catch (_:Dynamic) null;
			// (helder dev's protocol: a reload is Dev.reload, the rest its clients' for the agent)
			if (m != null && m.c != null) {
				if (m.method != "Dev.reload") {
					helder.core.dev.Agent.relay(m);
					continue;
				}
				reloadId = m.id;
				m = m.params;
			}
			if (m != null && (m.type == "reload" || reloadId != null)) {
				var data = snapshot();
				#if hxmc.dev_host
				// (Android: the library fetched from the dev server into the app's files, the snapshot there too)
				if (helder.core.dev.Hosted.hosted() && m.fetch != null) {
					var files = helder.core.dev.Hosted.text(helder.core.dev.Hosted.FILES);
					var lib = files + "/hxmc-dev-" + m.fetch + ".so";
					fetch(Std.string(m.fetch), lib);
					m.snapshot = files + "/hxmc-dev.snapshot";
					m.library = lib;
					Sys.putEnv("HXMC_DEV_SNAPSHOT", m.snapshot);
				}
				#end
				sys.io.File.saveContent(m.snapshot, data);
				#if hxmc.dev_host
				// (a dev host's program: the next build named, what the host keeps left to it, main returns)
				if (helder.core.dev.Hosted.hosted() && m.library != null) {
					handOverTo(m.library);
					return false;
				}
				#end
				dispose();
				answerSaved();
				Sys.exit(0);
			}
		}
		helder.core.dev.Agent.end(own);
		#end
		return !done;
	}

	#if (target.name == "hxmc")
	// speaking the devtools protocol: helder dev asked for it (HXMC_DEV_PROTOCOL=cdp), else @hxmc/cli's {"type"} lines
	static var speaks = false;

	// (connected) the hello: the program, for helder dev and its clients
	static function hello() {
		if (Sys.getEnv("HXMC_DEV_PROTOCOL") != "cdp") return;
		speaks = true;
		helder.core.dev.Agent.relayOut = sendLine;
		send(haxe.Json.stringify({method: "Dev.hello", params: {
			program: {
				name: haxe.macro.Compiler.getDefine("helder.name"),
				target: haxe.macro.Compiler.getDefine("hxmc.target"),
				#if hxmc.dev_host
				hosted: helder.core.dev.Hosted.hosted(),
				#else
				hosted: false,
				#end
				reloaded: reloading,
			}
		}}));
	}

	// the snapshot written: the dev server told
	static function answerSaved()
		send(reloadId == null ? '{"type":"saved"}' : haxe.Json.stringify({c: 0, id: reloadId, result: {saved: true}}));
	#else
	@:noCompletion public static function sendLine(line:String) {}
	#end

	// Dev.state: the keys kept (each onSnapshot function run, as before a
	// reload), those not kept (not data), those the last reload dropped
	@:noCompletion public static function state():Dynamic {
		snapshot();
		var kept = [for (k => e in saved) {key: k, type: e.type, bytes: e.data.length}];
		kept.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
		return {kept: kept, notKept: notKept.copy(), dropped: dropped, reloading: reloading};
	}

	// helder.app.os.App, after each frame: the first one tells the dev server
	// (the reload's time, save to pixels) and ends the start: a value the
	// last build saved and nothing asked for is dropped (logged)
	// (each frame's end: helder.view.Literals' patches told their frame)
	@:noCompletion public static var afterFrame:Null<Void->Void> = null;
	// (whether the turn presented a frame: a window's loop says, after its
	// present; null where none does, a program without windows)
	@:noCompletion public static var drawn:Null<Bool> = null;

	@:noCompletion public static function framed() {
		helder.core.dev.Agent.frame();
		if (afterFrame != null) afterFrame();
		drawn = null;
		if (settled) return;
		init();
		settled = true;
		if (restored != null) {
			var left = [for (k in restored.keys()) k];
			if (left.length > 0) {
				left.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
				log("not restored (nothing asked for it): " + left.join(", "));
			}
			dropped = left;
			restored = new Map();
		}
		#if (target.name == "hxmc")
		if (hxmc.Platform.os() == 3) DevWeb.frame() else if (speaks) send(haxe.Json.stringify({c: 0, method: "Dev.ready", params: {startedAt: startedAt, ms: Math.round((haxe.Timer.stamp() - startStamp) * 10000) / 10}})) else send('{"type":"frame"}');
		#end
	}

	#if (target.name == "hxmc")
	#if hxmc.dev_host
	// (Android) a build's library from the dev server, on a connection of its
	// own ("lib <n>": the bytes, then the end), into the file at path
	static function fetch(n:String, path:String) {
		var at = Sys.getEnv("HXMC_DEV") ?? "";
		if (at == "") at = haxe.macro.Compiler.getDefine("hxmc.dev-server") ?? "";
		var fd = hxmc.NativeNet.socket();
		var port = Std.parseInt(at.substr(at.lastIndexOf(":") + 1)) ?? 0;
		if (fd < 0 || hxmc.NativeNet.connect(fd, new sys.net.Host(at.substr(0, at.lastIndexOf(":"))).ip, port) < 0)
			throw "helder.app.dev: no dev server at " + at + " for the library";
		hxmc.NativeNet.setBlocking(fd, true);
		var req = haxe.io.Bytes.ofString("lib " + n + "\n");
		hxmc.NativeNet.send(fd, req, 0, req.length);
		var out = sys.io.File.write(path, true);
		var buf = haxe.io.Bytes.alloc(1 << 16);
		while (true) {
			var k = hxmc.NativeNet.recv(fd, buf, 0, buf.length);
			if (k <= 0) break;
			out.writeBytes(buf, 0, k);
		}
		out.close();
		hxmc.NativeNet.close(fd);
	}
	#end

	// a line to the dev server (helder.core.dev.Agent's messages)
	@:noCompletion public static function sendLine(line:String)
		if (hxmc.Platform.os() == 3) sendDevtools(haxe.io.Bytes.ofString(line)) else send(line);

	// a devtools message from the page (n bytes of JSON-RPC, DevWeb.devtools_take):
	// the agent's, its answer through DevWeb.devtools_send
	@:hxmc.callback static function webDevtools(n:Int):Int {
		var m:Dynamic = try haxe.Json.parse(fromPage(n, true).toString()) catch (_:Dynamic) null;
		if (m != null) helder.core.dev.Agent.relay(m);
		return 0;
	}

	// (n bytes the page hands over: the snapshot it was given, or a devtools message)
	@:hxmc.unsafe(gc) static function fromPage(n:Int, devtools:Bool):haxe.io.Bytes {
		var b = haxe.io.Bytes.alloc(n);
		hxmc.unsafe.Arena.scoped(a -> {
			var p = a.alloc(n + 1, 1);
			if (devtools) DevWeb.devtools_take(p) else DevWeb.restore_take(p);
			hxmc.unsafe.BytesPtr.copyIn(b, 0, p, n);
		});
		return b;
	}

	// (the page's calls: before it loads the new build; the devtools protocol, helder.tools.compiler.web's preview, Hot.literals)
	@:hxmc.unsafe(gc) static function webCallbacks() {
		DevWeb.register(hxmc.unsafe.Callback.addr(webReload));
		DevWeb.devtools(hxmc.unsafe.Callback.addr(webDevtools));
	}

	@:hxmc.noGc static function sendDevtools(b:haxe.io.Bytes)
		DevWeb.devtools_send(hxmc.unsafe.BytesPtr.of(b, 0, b.length), b.length);

	static function send(line:String) {
		if (socket < 0) return;
		var b = haxe.io.Bytes.ofString(line + "\n");
		hxmc.NativeNet.setBlocking(socket, true);
		var at = 0;
		while (at < b.length) {
			var n = hxmc.NativeNet.send(socket, b, at, b.length - at);
			if (n <= 0) break;
			at += n;
		}
		hxmc.NativeNet.setBlocking(socket, false);
	}

	// the page asks for the snapshot (it then loads the new build)
	@:hxmc.callback static function webReload():Int {
		sendWeb(haxe.io.Bytes.ofString(snapshot()));
		dispose();
		return 0;
	}

	@:hxmc.noGc static function sendWeb(b:haxe.io.Bytes)
		DevWeb.send(hxmc.unsafe.BytesPtr.of(b, 0, b.length), b.length);
	#end
	#end
	#end
}

#if (hxmc.dev && !macro)
// a scope: its path, the names claimed in it (a name given again is name#n),
// and the keys load resolved there (for save)
private class Frame {
	public final path:String;

	var counts:Null<Map<String, Int>> = null;
	var names:Null<Map<String, String>> = null;

	public function new(path:String)
		this.path = path;

	function under(name:String):String
		return path == "" ? name : path + "/" + name;

	function claim(name:String):String {
		var cs = counts;
		if (cs == null) counts = cs = new Map();
		var c = cs.get(name) ?? 0;
		cs.set(name, c + 1);
		return c == 0 ? name : name + "#" + c;
	}

	// a nested scope's path
	public function child(name:String):String
		return under(claim(name));

	public function loadKey(key:String):String {
		var k = under(claim(key));
		if (names == null) names = new Map();
		names.set(key, k);
		return k;
	}

	public function saveKey(key:String):String {
		var k = names == null ? null : names.get(key);
		return k != null ? k : under(key);
	}

	// for a function run later in this scope (its own claims, the keys as they are now)
	public function capture():Frame {
		var f = new Frame(path);
		if (names != null) f.names = names.copy();
		return f;
	}
}

// functions given to onSnapshot or onDispose, in order, with their scopes
private class Hooks {
	var hooks:Array<{f:Void->Void, frame:Frame, on:Bool}> = [];
	var off = 0;

	public function new() {}

	public function add(f:Void->Void, frame:Frame):Void->Void {
		var h = {f: f, frame: frame, on: true};
		hooks.push(h);
		return () -> if (h.on) {
			h.on = false;
			// (the removed ones dropped once they are half)
			if (++off > 32 && off * 2 > hooks.length) {
				hooks = [for (x in hooks) if (x.on) x];
				off = 0;
			}
		}
	}

	public function list():Array<{f:Void->Void, frame:Frame, on:Bool}>
		return [for (h in hooks) if (h.on) h];
}

#if (target.name == "hxmc")
// the page's side in the browser (the dev server's page gives these imports)
@:hxmc.c @:hxmc.fast @:hxmc.lib("hxmc_dev") extern class DevWeb {
	// the snapshot the page was given: its UTF-8 length (-1: none), its bytes into p
	static function restore_length():Int;
	static function restore_take(p:hxmc.unsafe.Ptr):Void;
	// the function the page calls before it loads the new build (a @:hxmc.callback ():Int)
	static function register(f:hxmc.unsafe.Ptr):Void;
	// the snapshot (UTF-8), for the next build
	static function send(p:hxmc.unsafe.Ptr, n:Int):Void;
	// the first frame is drawn
	static function frame():Void;
	// the function the page calls with a devtools message (a @:hxmc.callback (n:Int):Int: n bytes of JSON)
	static function devtools(f:hxmc.unsafe.Ptr):Void;
	// that message's bytes into p
	static function devtools_take(p:hxmc.unsafe.Ptr):Void;
	// a devtools message to the page (a response, a notification; UTF-8 JSON)
	static function devtools_send(p:hxmc.unsafe.Ptr, n:Int):Void;
}
#end
#end
