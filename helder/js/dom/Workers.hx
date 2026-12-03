package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.EventTarget;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.Dom.ScriptError;
import helder.js.dom.Messages.Channel;
import helder.js.dom.Messages.MessageEvent;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Modules.Module;
import helder.js.eval.Run;
import helder.js.eval.Run.Realm;
import helder.web.Worker;

// Base EventTarget for WorkerGlobalScope (non-constructible; WebBind).
class WorkerScope extends EventTarget {
	@:noCompletion public var owner:Null<ScriptWorker> = null;

	@:noCompletion public function new()
		super();
}

// DedicatedWorkerGlobalScope (HTML 10.2.2): its name, postMessage, close,
// importScripts and event handlers, isolated in its own Run.Realm.
class DedicatedWorkerScope extends WorkerScope {
	public final name:String;

	@:noCompletion public function new(owner:ScriptWorker) {
		super();
		this.owner = owner;
		this.name = owner.name;
	}

	@:noCompletion public function closeNow():Void
		if (owner != null) owner.closeFromWorker();
}

// A script-driven Web Worker (HTML 10.2.5): exposes `id`, `name` and
// `terminate()` via WebBind, reuses Messages.Channel / MessagePort /
// MessageEvent and Globals.cloneWithTransfer for messaging, and executes
// classic or module scripts inside an isolated Run.Realm.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class ScriptWorker extends EventTarget {
	public final id:Int;
	public final name:String;

	@:noCompletion public final url:String;
	@:noCompletion public final type:String;
	@:noCompletion public var terminated(default, null):Bool = false;
	@:noCompletion public var closing(default, null):Bool = false;
	@:noCompletion public final channel:Channel;
	@:noCompletion public final scope:DedicatedWorkerScope;
	@:noCompletion public final realm:Realm;
	@:noCompletion public final moduleRegistry:Map<String, Module> = new Map();
	@:noCompletion public final timers:Array<Dynamic> = [];
	@:noCompletion public final intervals:Array<Dynamic> = [];
	@:noCompletion public final immediates:Array<Dynamic> = [];
	@:noCompletion public var locationObj:Null<JsObject> = null;

	@:noCompletion public function new(url:String, type:String, name:String) {
		super();
		this.id = Worker.nextId();
		this.url = url;
		this.type = type;
		this.name = name;
		this.channel = new Channel();
		this.scope = new DedicatedWorkerScope(this);
		var globalObj = Workers.createGlobal(this, scope);
		scope.script = globalObj;
		this.realm = new Realm(globalObj);

		// Parent-facing port delivers messages onto this Worker target.
		channel.port1.onDeliver = (e:MessageEvent) -> {
			if (terminated) return;
			@:privateAccess dispatch(e);
		};
		// Worker-facing port delivers messages inside the worker's isolated realm.
		channel.port2.onDeliver = (e:MessageEvent) -> {
			if (terminated || closing) return;
			Run.withRealm(realm, () -> {
				try {
					@:privateAccess scope.dispatch(e);
				} catch (err:Dynamic) {
					reportError(err);
				}
			});
		};
		// Parent port starts enabled immediately; worker port stays queued until startup completes.
		Messages.start(channel.port1);

		Workers.registerWorker(this);
		// Start script execution asynchronously (HTML 10.2.5: constructor returns before running script).
		var setImm = Builtins.globals.get("setImmediate");
		call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
			start();
			return undef();
		})]);
	}

	public function terminate():Void {
		if (terminated) return;
		terminated = true;
		closing = true;
		Workers.unregisterWorker(this);
		channel.port1.held.resize(0);
		channel.port2.held.resize(0);
		Messages.close(channel.port1);
		cancelAll(timers, "clearTimeout");
		cancelAll(intervals, "clearInterval");
		cancelAll(immediates, "clearImmediate");
	}

	// HTML 10.1.3 close(): stop accepting new tasks/messages into the worker while
	// letting already-queued outgoing messages deliver to the parent in FIFO order.
	@:noCompletion public function closeFromWorker():Void {
		if (terminated || closing) return;
		closing = true;
		channel.port2.held.resize(0);
		channel.port1.other = null;
		cancelAll(timers, "clearTimeout");
		cancelAll(intervals, "clearInterval");
		cancelAll(immediates, "clearImmediate");
		var setImm = Builtins.globals.get("setImmediate");
		call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
			terminate();
			return undef();
		})]);
	}

	@:noCompletion function cancelAll(ids:Array<Dynamic>, fnName:String):Void {
		if (ids.length == 0) return;
		var clearFn = Builtins.globals.get(fnName);
		var list = ids.copy();
		ids.resize(0);
		if (clearFn != null) {
			for (tid in list) call(clearFn, undef(), [tid]);
		}
	}

	@:noCompletion function start():Void {
		if (terminated) return;
		var src = Workers.loadSource(url);
		if (src == null) {
			reportError(new DOMException("Failed to load worker script: " + url, "NetworkError"));
			return;
		}
		var asyncPromise:Null<Dynamic> = null;
		try {
			Run.withRealm(realm, () -> {
				if (type == "module") {
					var loader = (u:String) -> Workers.loadSource(u, url);
					Modules.withRegistry(moduleRegistry, loader, () -> {
						var m = Modules.compile(url, src);
						Modules.link(m);
						asyncPromise = Modules.evaluate(m);
					});
				} else {
					Eval.script(src, url);
				}
			});
		} catch (err:Dynamic) {
			reportError(err);
			return;
		}
		if (terminated) return;
		if (asyncPromise != null) {
			var onFulfilled = Builtins.nativeFunction("", 1, (_, _, _) -> {
				if (!terminated) Messages.start(channel.port2);
				return undef();
			});
			var onRejected = Builtins.nativeFunction("", 1, (_, a, _) -> {
				if (!terminated) reportError(arg(a, 0));
				return undef();
			});
			callNamed(asyncPromise, "then", [onFulfilled, onRejected]);
		} else {
			Messages.start(channel.port2);
		}
	}

	@:noCompletion public function reportError(err:Dynamic):Void {
		if (terminated) return;
		var jsErr:Dynamic = Std.isOfType(err, DOMException) ? wrap(err) : err;
		var msg = try Seed.text(isObject(jsErr) ? getNamed(jsErr, "message") : jsErr) catch (_:Dynamic) "Uncaught error";

		// 1. Fire error event on the worker global scope first (HTML 10.1.5).
		var scopeEv = new ScriptError(msg, jsErr, url, 0, 0);
		scopeEv.isTrusted = true;
		var notCanceled = true;
		Run.withRealm(realm, () -> {
			try {
				notCanceled = @:privateAccess scope.dispatch(scopeEv);
			} catch (_:Dynamic) {
				notCanceled = true;
			}
		});
		if (!notCanceled || terminated) return;

		// 2. Propagate cancelable ErrorEvent to parent Worker object in the parent realm.
		Run.withRealm(null, () -> {
			var workerEv = new ScriptError(msg, jsErr, url, 0, 0);
			workerEv.isTrusted = true;
			var bubbleToHost = @:privateAccess dispatch(workerEv);
			if (bubbleToHost) Dom.report(jsErr);
		});
	}
}

// Worker, WorkerGlobalScope and DedicatedWorkerGlobalScope as a script sees
// them (HTML 10.2), reusing helder.js.dom.Messages and Globals.cloneWithTransfer.
@:access(helder.js.Builtins)
@:access(helder.js.dom.ScriptWorker)
class Workers {
	// Optional script source resolver for Worker URLs and importScripts (e.g. a host or test loader).
	public static var fetch:Null<String->Null<String>> = null;

	static var ready = false;
	static final liveWorkers:Array<ScriptWorker> = [];

	// Currently active (non-terminated) script workers (each exposes `id`, `name`, `url`).
	public static function active():Array<ScriptWorker>
		return liveWorkers.copy();

	@:noCompletion public static function registerWorker(w:ScriptWorker):Void {
		if (liveWorkers.indexOf(w) < 0) liveWorkers.push(w);
	}

	@:noCompletion public static function unregisterWorker(w:ScriptWorker):Void {
		liveWorkers.remove(w);
	}

	// Install the worker group and its dependencies (called by Seed.libInstallDomWorker or Haxe hosts).
	public static function install():Void {
		if (ready) return;
		ready = true;
		Builtins.init();
		Builtins.installAll();
		Builtins.installDomMessaging();
		Eval.install();
		Modules.install();
		setup();
		Builtins.publish();
	}

	@:world.links("worker")
	public static function setup():Void {
		Dom.defaultTarget = () -> {
			var r = Run.currentRealm;
			if (r != null && Std.isOfType(r.global, JsDom)) return Std.downcast((cast r.global : JsDom).target, EventTarget);
			return null;
		};
		var prevReport = EventTarget.report;
		EventTarget.report = (e:Dynamic) -> {
			var r = Run.currentRealm;
			if (r != null && Std.isOfType(r.global, JsDom)) {
				var sc = Std.downcast((cast r.global : JsDom).target, WorkerScope);
				if (sc != null && sc.owner != null) {
					sc.owner.reportError(e);
					return;
				}
			}
			prevReport(e);
		};

		var wgs = WebBind.iface("WorkerGlobalScope", "EventTarget", WorkerScope);
		attr(wgs, "self", t -> wrap(scopeOf(t)));
		attr(wgs, "location", t -> {
			var owner = scopeOf(t).owner;
			return owner != null ? owner.locationObj : null;
		});
		op(wgs, "importScripts", 0, (t, a) -> {
			var sc = scopeOf(t);
			var owner = sc.owner;
			if (owner == null || owner.terminated) return undef();
			if (owner.type == "module") return error("TypeError", "Module scripts don't support importScripts().");
			var urls = [for (v in a) resolveUrl(str(v), owner.url)];
			for (u in urls) {
				var src = loadSource(u, owner.url);
				if (src == null) throw new DOMException("Failed to execute 'importScripts': The script at '" + u + "' failed to load.", "NetworkError");
				Run.withRealm(owner.realm, () -> Eval.script(src, u));
			}
			return undef();
		});
		Events.handler(wgs, "onerror", "error");

		var dwgs = WebBind.iface("DedicatedWorkerGlobalScope", "WorkerGlobalScope", DedicatedWorkerScope);
		op(dwgs, "postMessage", 1, (t, a) -> {
			var sc = scopeOf(t);
			var owner = sc.owner;
			if (owner != null && !owner.terminated && !owner.closing) Messages.post(owner.channel.port2, a[0], arg(a, 1));
			return undef();
		});
		op(dwgs, "close", 0, (t, _) -> {
			scopeOf(t).closeNow();
			return undef();
		});
		Events.handler(dwgs, "onmessage", "message");
		Events.handler(dwgs, "onmessageerror", "messageerror");

		var wp = iface("Worker", "EventTarget", 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'Worker': 1 argument required, but only 0 present.");
			var url = str(a[0]);
			var d = dict(arg(a, 1));
			var typeVal = member(d, "type");
			var type = absent(typeVal) ? "classic" : str(typeVal);
			if (type != "classic" && type != "module")
				return error("TypeError", "Failed to construct 'Worker': The provided value '" + type + "' is not a valid enum value of type WorkerType.");
			var nameVal = member(d, "name");
			var name = absent(nameVal) ? "" : str(nameVal);
			var w = new ScriptWorker(url, type, name);
			return w.script = new JsDom(protoFor(nt, "Worker"), w);
		});
		WebBind.members(wp, ScriptWorker);
		op(wp, "postMessage", 1, (t, a) -> {
			var w = self(t, ScriptWorker);
			Messages.post(w.channel.port1, a[0], arg(a, 1));
			return undef();
		});
		Events.handler(wp, "onmessage", "message");
		Events.handler(wp, "onerror", "error");
		Events.handler(wp, "onmessageerror", "messageerror");

		Dom.register((x:Dynamic) -> if (Std.isOfType(x, ScriptWorker)) {
			var w:ScriptWorker = cast x;
			w.script ?? (w.script = new JsDom(wp, w));
		} else null);
	}

	static function scopeOf(t:Dynamic):DedicatedWorkerScope {
		if (same(t, undef()) || t == null) {
			var r = Run.currentRealm;
			if (r != null) return self(r.global, DedicatedWorkerScope);
		}
		return self(t, DedicatedWorkerScope);
	}

	// Build an isolated DedicatedWorkerGlobalScope global object: standard JS and
	// worker-safe Web APIs without Window/Document DOM interfaces.
	@:noCompletion public static function createGlobal(w:ScriptWorker, scope:DedicatedWorkerScope):JsDom {
		var g = new JsDom(proto("DedicatedWorkerGlobalScope"), scope);
		for (k => v in Builtins.globals) {
			if (isWindowOnly(k)) continue;
			g.setOwn(k, v, Attr.HIDDEN);
		}
		g.setOwn("undefined", undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("NaN", Math.NaN, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("Infinity", Math.POSITIVE_INFINITY, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("self", g, Attr.HIDDEN);
		g.setOwn("globalThis", g, Attr.HIDDEN);

		var loc = makeLocation(w.url);
		w.locationObj = loc;

		// Worker-scoped timers: run in worker realm, route errors to worker.onerror, and cancel on terminate().
		installTimers(g, w);
		return g;
	}

	static function installTimers(g:JsDom, w:ScriptWorker):Void {
		function wrapTimer(baseName:String, clearName:String, bucket:Array<Dynamic>, repeat:Bool, hasDelay:Bool):Dynamic {
			var hostFn = Builtins.globals.get(baseName);
			return Builtins.nativeFunction(baseName, 1, (_, a, _) -> {
				if (w.terminated || hostFn == null) return (0 : Float);
				var cb = arg(a, 0);
				var extra = hasDelay ? (a.length > 2 ? a.slice(2) : []) : (a.length > 1 ? a.slice(1) : []);
				var idCell:Array<Dynamic> = [null];
				var wrapped = Builtins.native("", 0, (_, _, _) -> {
					if (w.terminated) return undef();
					if (!repeat && idCell[0] != null) bucket.remove(idCell[0]);
					Run.withRealm(w.realm, () -> {
						try {
							if (isCallable(cb)) call(cb, g, extra)
							else Eval.run(Seed.text(cb));
						} catch (err:Dynamic) {
							w.reportError(err);
						}
					});
					return undef();
				});
				var callArgs:Array<Dynamic> = hasDelay ? [wrapped, arg(a, 1)] : [wrapped];
				var id = call(hostFn, undef(), callArgs);
				idCell[0] = id;
				if (!w.terminated) bucket.push(id);
				return id;
			});
		}

		function wrapClear(clearName:String, bucket:Array<Dynamic>):Dynamic {
			var hostClear = Builtins.globals.get(clearName);
			return Builtins.nativeFunction(clearName, 1, (_, a, _) -> {
				var id = arg(a, 0);
				bucket.remove(id);
				if (hostClear != null) call(hostClear, undef(), [id]);
				return undef();
			});
		}

		g.setOwn("setTimeout", wrapTimer("setTimeout", "clearTimeout", w.timers, false, true), Attr.HIDDEN);
		g.setOwn("clearTimeout", wrapClear("clearTimeout", w.timers), Attr.HIDDEN);
		g.setOwn("setInterval", wrapTimer("setInterval", "clearInterval", w.intervals, true, true), Attr.HIDDEN);
		g.setOwn("clearInterval", wrapClear("clearInterval", w.intervals), Attr.HIDDEN);
		g.setOwn("setImmediate", wrapTimer("setImmediate", "clearImmediate", w.immediates, false, false), Attr.HIDDEN);
		g.setOwn("clearImmediate", wrapClear("clearImmediate", w.immediates), Attr.HIDDEN);
	}

	static function makeLocation(rawUrl:String):JsObject {
		var loc = new JsObject(Builtins.ObjectProto);
		var parsed = Url.parse(rawUrl);
		var href = parsed != null ? parsed.href() : rawUrl;
		var host = parsed != null && parsed.host != null ? parsed.host + (parsed.port != null ? ":" + parsed.port : "") : "";
		var hostname = parsed != null && parsed.host != null ? parsed.host : "";
		var port = parsed != null && parsed.port != null ? Std.string(parsed.port) : "";
		var search = parsed != null && parsed.query != null && parsed.query != "" ? "?" + parsed.query : "";
		var hash = parsed != null && parsed.fragment != null && parsed.fragment != "" ? "#" + parsed.fragment : "";
		loc.setOwn("href", href, 0);
		loc.setOwn("origin", parsed != null ? parsed.origin() : "null", 0);
		loc.setOwn("protocol", parsed != null ? parsed.scheme + ":" : "", 0);
		loc.setOwn("host", host, 0);
		loc.setOwn("hostname", hostname, 0);
		loc.setOwn("port", port, 0);
		loc.setOwn("pathname", parsed != null ? parsed.pathname() : rawUrl, 0);
		loc.setOwn("search", search, 0);
		loc.setOwn("hash", hash, 0);
		loc.setOwn("toString", Builtins.nativeFunction("toString", 0, (_, _, _) -> href), Attr.HIDDEN);
		return loc;
	}

	static function isWindowOnly(name:String):Bool {
		if (StringTools.startsWith(name, "HTML") || StringTools.startsWith(name, "SVG") || StringTools.startsWith(name, "MathML")) return true;
		return switch name {
			case "window" | "document" | "globalThis" | "self" | "event" | "location" | "localStorage" | "sessionStorage" | "history" | "screen" | "frames" |
				"parent" | "top" | "opener" | "Window" | "Document" | "XMLDocument" | "DocumentFragment" | "DocumentType" | "DOMImplementation" |
				"DOMParser" | "Node" | "Element" | "Attr" | "CharacterData" | "Text" | "CDATASection" | "Comment" | "ProcessingInstruction" | "NodeList" |
				"NamedNodeMap" | "DOMTokenList" | "Range" | "StaticRange" | "AbstractRange" | "MutationObserver" | "MutationRecord" | "NodeFilter" |
				"NodeIterator" | "TreeWalker" | "ResizeObserver" | "IntersectionObserver" | "MediaQueryList" | "CSSStyleDeclaration" | "Selection" |
				"Location" | "requestAnimationFrame" | "cancelAnimationFrame" | "matchMedia" | "getComputedStyle" | "getSelection" | "innerWidth" |
				"innerHeight" | "devicePixelRatio" | "setTimeout" | "clearTimeout" | "setInterval" | "clearInterval" | "setImmediate" | "clearImmediate" |
				"DOMMatrix" | "Path2D" | "ImageData" | "CanvasGradient" | "CanvasPattern" | "TextMetrics" | "CanvasRenderingContext2D" | "clipboard" |
				"ClipboardItem" | "ClipboardEvent" | "DataTransfer":
				true;
			case _:
				false;
		}
	}

	// Resolve a relative worker script URL against a base URL or filesystem path.
	public static function resolveUrl(spec:String, ?base:String):String {
		if (StringTools.startsWith(spec, "data:") || spec.indexOf("://") > 0) return spec;
		if (base == null || base == "" || StringTools.startsWith(base, "data:")) return spec;
		var baseUrl = Url.parse(base);
		if (baseUrl != null) {
			var parsed = Url.parse(spec, baseUrl);
			if (parsed != null) return parsed.href();
		}
		var dir = haxe.io.Path.directory(base);
		return dir == "" ? haxe.io.Path.normalize(spec) : haxe.io.Path.normalize(haxe.io.Path.join([dir, spec]));
	}

	// Load worker source from a data: URL, custom fetch hook, Modules.fetch, or local file.
	public static function loadSource(url:String, ?base:String):Null<String> {
		var resolved = resolveUrl(url, base);
		if (StringTools.startsWith(resolved, "data:")) return Worker.decodeDataUrl(resolved);
		if (fetch != null) {
			var s = fetch(resolved);
			if (s != null) return s;
		}
		if (Modules.fetch != null) {
			var s = Modules.fetch(resolved);
			if (s != null) return s;
		}
		#if sys
		var path = StringTools.startsWith(resolved, "file://") ? StringTools.urlDecode(resolved.substr(7)) : resolved;
		if (path != "" && sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path)) {
			return sys.io.File.getContent(path);
		}
		#end
		return null;
	}
}
