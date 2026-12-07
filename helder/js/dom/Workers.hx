package helder.js.dom;

import haxe.io.Bytes;
import helder.core.async.Async;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Objects;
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
import helder.web.async.http.Client;
import helder.core.url.Url;
import helder.web.encoding.TextDecoder;
import helder.web.file.ObjectUrl;

typedef FetchScriptResult = {
	var source:Null<String>;
	var finalUrl:String;
	var failed:Bool;
}

// Backing object for WorkerLocation (HTML 10.1.7).
class WorkerLocationData {
	public var href(default, null):String;
	public var origin(default, null):String;
	public var protocol(default, null):String;
	public var host(default, null):String;
	public var hostname(default, null):String;
	public var port(default, null):String;
	public var pathname(default, null):String;
	public var search(default, null):String;
	public var hash(default, null):String;

	public function new(rawUrl:String) {
		setUrl(rawUrl);
	}

	public function setUrl(rawUrl:String):Void {
		var parsed = Url.parse(rawUrl);
		href = parsed != null ? parsed.href() : rawUrl;
		origin = Messages.originOfUrl(href);
		protocol = parsed != null ? parsed.scheme + ":" : "";
		hostname = parsed != null && parsed.host != null ? parsed.host : "";
		port = parsed != null && parsed.port != null ? Std.string(parsed.port) : "";
		host = hostname != "" ? (port != "" ? hostname + ":" + port : hostname) : "";
		pathname = parsed != null ? parsed.pathname() : rawUrl;
		search = parsed != null && parsed.query != null && parsed.query != "" ? "?" + parsed.query : "";
		hash = parsed != null && parsed.fragment != null && parsed.fragment != "" ? "#" + parsed.fragment : "";
	}
}

// Backing object for WorkerNavigator (HTML 10.1.7).
class WorkerNavigatorData {
	public var languagesObj:Null<JsArray> = null;

	public function new() {}
}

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

// SharedWorkerGlobalScope (HTML 10.2.3): its name, close and onconnect handler.
class SharedWorkerScope extends WorkerScope {
	public final name:String;

	@:noCompletion public function new(owner:ScriptWorker) {
		super();
		this.owner = owner;
		this.name = owner.name;
	}

	@:noCompletion public function closeNow():Void
		if (owner != null) owner.closeFromWorker();
}

// Client-side SharedWorker handle (HTML 10.2.6): exposes `port` and `onerror`.
class SharedWorkerHandle extends EventTarget {
	@:noCompletion public final port:Messages.Port;
	@:noCompletion public var worker:Null<ScriptWorker> = null;
	@:noCompletion public final parentWorker:Null<ScriptWorker>;

	@:noCompletion public function new(?parentWorker:ScriptWorker) {
		super();
		this.port = new Messages.Port();
		this.parentWorker = parentWorker;
	}
}

// A script-driven Web Worker (HTML 10.2.5 & 10.2.6): exposes `id`, `name` and
// `terminate()` via WebBind, reuses Messages.Channel / MessagePort /
// MessageEvent and Globals.cloneForMessage for messaging, and executes
// classic or module scripts inside an isolated Run.Realm.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class ScriptWorker extends EventTarget {
	public final id:Int;
	public final name:String;

	@:noCompletion public var url(default, null):String;
	@:noCompletion public final type:String;
	@:noCompletion public final credentials:String;
	@:noCompletion public final isShared:Bool;
	@:noCompletion public final extendedLifetime:Bool;
	@:noCompletion public var loaded(default, null):Bool = false;
	@:noCompletion public var originStr(default, null):String;
	@:noCompletion public var isSecure(default, null):Bool;
	@:noCompletion public var terminated(default, null):Bool = false;
	@:noCompletion public var closing(default, null):Bool = false;
	@:noCompletion public final channel:Null<Channel>;
	@:noCompletion public final scope:WorkerScope;
	@:noCompletion public final realm:Realm;
	@:noCompletion public final parentWorker:Null<ScriptWorker>;
	@:noCompletion public final children:Array<ScriptWorker> = [];
	@:noCompletion public final sharedHandles:Array<SharedWorkerHandle> = [];
	@:noCompletion public final pendingConnects:Array<Messages.Port> = [];
	@:noCompletion public final moduleRegistry:Map<String, Module> = new Map();
	@:noCompletion public final timers:Array<Dynamic> = [];
	@:noCompletion public final intervals:Array<Dynamic> = [];
	@:noCompletion public final immediates:Array<Dynamic> = [];
	@:noCompletion public var closedTimerSeq:Int = 0;
	@:noCompletion public var reportingError:Bool = false;
	@:noCompletion public final locationData:WorkerLocationData;
	@:noCompletion public var locationObj:Null<JsObject> = null;
	@:noCompletion public final navigatorData:WorkerNavigatorData;
	@:noCompletion public var navigatorObj:Null<JsObject> = null;
	@:noCompletion final prefetchedBlob:Bool;
	@:noCompletion final prefetchedSource:Null<String>;
	@:noCompletion final prefetchedFailed:Bool;
	@:noCompletion final failOriginOnStart:Bool;

	@:noCompletion public function new(url:String, type:String, name:String, credentials = "same-origin", ?parentWorker:ScriptWorker,
			prefetchedBlob = false, ?prefetchedSource:String, prefetchedFailed = false, failOriginOnStart = false,
			isShared = false, extendedLifetime = false) {
		super();
		this.id = Worker.nextId();
		this.url = url;
		this.type = type;
		this.name = name;
		this.credentials = credentials;
		this.isShared = isShared;
		this.extendedLifetime = extendedLifetime;
		this.parentWorker = parentWorker;
		this.prefetchedBlob = prefetchedBlob;
		this.prefetchedSource = prefetchedSource;
		this.prefetchedFailed = prefetchedFailed;
		this.failOriginOnStart = failOriginOnStart;
		this.locationData = new WorkerLocationData(url);
		this.navigatorData = new WorkerNavigatorData();
		this.originStr = Workers.computeOrigin(url, parentWorker);
		this.isSecure = Workers.computeSecureContext(url);
		this.channel = isShared ? null : new Channel();
		this.scope = isShared ? new SharedWorkerScope(this) : new DedicatedWorkerScope(this);
		var globalObj = Workers.createGlobal(this, scope, isShared);
		scope.script = globalObj;
		this.realm = new Realm(globalObj);

		if (parentWorker != null && !isShared) parentWorker.children.push(this);

		if (!isShared) {
			var runInWorkerRealm = (fn:Void -> Void) -> {
				if (terminated || closing) return;
				Run.withRealm(realm, () -> {
					try fn() catch (err:Dynamic) reportError(err);
				});
			};
			var runInParentRealm = (fn:Void -> Void) -> {
				if (parentWorker != null) {
					if (parentWorker.terminated || parentWorker.closing) return;
					Run.withRealm(parentWorker.realm, () -> {
						try fn() catch (err:Dynamic) parentWorker.reportError(err);
					});
				} else {
					Run.withRealm(null, fn);
				}
			};

			// Parent-facing port delivers messages onto this Worker target in the parent realm.
			channel.port1.onDeliver = (e:MessageEvent) -> {
				if (terminated) return;
				if (parentWorker != null) {
					Messages.bindPortsOwner(e.ports, (fn:Void -> Void) -> {
						if (parentWorker.terminated || parentWorker.closing) return;
						Run.withRealm(parentWorker.realm, () -> {
							try fn() catch (err:Dynamic) parentWorker.reportError(err);
						});
					}, () -> parentWorker.terminated || parentWorker.closing);
				} else {
					Messages.bindPortsOwner(e.ports, null, null);
				}
				runInParentRealm(() -> @:privateAccess dispatch(e));
			};
			// Worker-facing port delivers messages inside the worker's isolated realm.
			channel.port2.onDeliver = (e:MessageEvent) -> {
				if (terminated || closing) return;
				Messages.bindPortsOwner(e.ports, runInWorkerRealm, () -> terminated || closing);
				runInWorkerRealm(() -> @:privateAccess scope.dispatch(e));
			};
			// Parent port starts enabled immediately; worker port stays queued until startup completes.
			Messages.start(channel.port1);
		}

		Workers.registerWorker(this);
		// Start script execution asynchronously (HTML 10.2.5: constructor returns before running script).
		var setImm = Builtins.globals.get("setImmediate");
		call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
			start();
			return undef();
		})]);
	}

	@:noCompletion public function connectShared(handle:SharedWorkerHandle):Void {
		handle.worker = this;
		var insidePort = new Messages.Port();
		handle.port.other = insidePort;
		insidePort.other = handle.port;
		var runInWorkerRealm = (fn:Void -> Void) -> {
			if (terminated || closing) return;
			Run.withRealm(realm, () -> {
				try fn() catch (err:Dynamic) reportError(err);
			});
		};
		insidePort.runInRealm = runInWorkerRealm;
		insidePort.isOwnerClosed = () -> terminated || closing;
		if (handle.parentWorker != null) {
			var pw = handle.parentWorker;
			handle.port.runInRealm = (fn:Void -> Void) -> {
				if (pw.terminated || pw.closing) return;
				Run.withRealm(pw.realm, () -> {
					try fn() catch (err:Dynamic) pw.reportError(err);
				});
			};
			handle.port.isOwnerClosed = () -> pw.terminated || pw.closing;
		}
		sharedHandles.push(handle);
		if (loaded) {
			var setImm = Builtins.globals.get("setImmediate");
			call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
				dispatchConnect(insidePort);
				return undef();
			})]);
		} else {
			pendingConnects.push(insidePort);
		}
	}

	@:noCompletion function dispatchConnect(insidePort:Messages.Port):Void {
		if (terminated || closing) return;
		Run.withRealm(realm, () -> {
			try {
				var wrappedPort = wrap(insidePort);
				var ev = new MessageEvent("connect", "", null, "", "", wrappedPort, [wrappedPort]);
				ev.isTrusted = true;
				ev.script = Events.object(ev, proto("MessageEvent"));
				@:privateAccess scope.dispatch(ev);
			} catch (err:Dynamic) {
				reportError(err);
			}
		});
	}

	public function terminate():Void {
		if (terminated) return;
		terminated = true;
		closing = true;
		if (parentWorker != null) parentWorker.children.remove(this);
		var kids = children.copy();
		children.resize(0);
		for (c in kids) c.terminate();
		Workers.unregisterWorker(this);
		Dom.unload(scope);
		if (channel != null) {
			channel.port1.held.resize(0);
			channel.port2.held.resize(0);
			Messages.close(channel.port1);
		}
		pendingConnects.resize(0);
		for (h in sharedHandles) {
			if (h.port.other != null) h.port.other.held.resize(0);
			h.port.held.resize(0);
			Messages.close(h.port);
		}
		sharedHandles.resize(0);
		cancelAll(timers, "clearTimeout");
		cancelAll(intervals, "clearInterval");
		cancelAll(immediates, "clearImmediate");
	}

	// HTML 10.1.3 close(): stop accepting new tasks/messages into the worker while
	// letting outgoing messages posted during the current turn deliver to the parent in FIFO order.
	@:noCompletion public function closeFromWorker():Void {
		if (terminated || closing) return;
		closing = true;
		if (parentWorker != null) parentWorker.children.remove(this);
		var kids = children.copy();
		children.resize(0);
		for (c in kids) c.terminate();
		Workers.unregisterWorker(this);
		Dom.unload(scope);
		if (channel != null) channel.port2.held.resize(0);
		pendingConnects.resize(0);
		for (h in sharedHandles) {
			if (h.port.other != null) h.port.other.held.resize(0);
		}
		cancelAll(timers, "clearTimeout");
		cancelAll(intervals, "clearInterval");
		cancelAll(immediates, "clearImmediate");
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
		if (failOriginOnStart) {
			reportLoadError();
			return;
		}
		if (prefetchedBlob) {
			if (prefetchedFailed || prefetchedSource == null) {
				reportLoadError();
				return;
			}
			executeLoaded(prefetchedSource, url);
			return;
		}
		var customSrc = Workers.tryCustomOrInlineScript(url);
		if (customSrc != null) {
			if (customSrc.failed || customSrc.source == null) {
				reportLoadError();
				return;
			}
			executeLoaded(customSrc.source, customSrc.finalUrl);
			return;
		}
		if (StringTools.startsWith(url, "http://") || StringTools.startsWith(url, "https://")) {
			if (Workers.fetchHttp != null) {
				var fetched = Workers.fetchHttp(url, false, null);
				if (fetched == null || fetched.failed || fetched.source == null) {
					reportLoadError();
					return;
				}
				executeLoaded(fetched.source, fetched.finalUrl);
				return;
			}
			Async.launch(_ -> Workers.fetchHttpScriptCoro(url, false)).onCompletion((fetched, err) -> {
				if (terminated) return;
				if (err != null || fetched == null || fetched.failed || fetched.source == null) {
					reportLoadError();
					return;
				}
				executeLoaded(fetched.source, fetched.finalUrl);
			});
			return;
		}
		var fetched = Workers.fetchScript(url, false);
		if (fetched.failed || fetched.source == null) {
			reportLoadError();
			return;
		}
		executeLoaded(fetched.source, fetched.finalUrl);
	}

	@:noCompletion function finishLoaded():Void {
		loaded = true;
		if (terminated || closing) return;
		if (isShared) {
			var list = pendingConnects.copy();
			pendingConnects.resize(0);
			for (p in list) dispatchConnect(p);
		} else if (channel != null) {
			Messages.start(channel.port2);
		}
	}

	@:noCompletion function executeLoaded(src:String, finalUrl:String):Void {
		if (terminated) return;
		Workers.ensureDynamicImportHook();
		if (finalUrl != url) {
			url = finalUrl;
			locationData.setUrl(finalUrl);
			originStr = Workers.computeOrigin(finalUrl, parentWorker);
			isSecure = Workers.computeSecureContext(finalUrl);
		}
		var asyncPromise:Null<Dynamic> = null;
		var parseFailed = false;
		try {
			Run.withRealm(realm, () -> {
				if (type == "module") {
					var loader = (u:String) -> Workers.loadSource(u, finalUrl);
					Modules.withRegistry(moduleRegistry, loader, () -> {
						var m:Module = null;
						try {
							m = Modules.compile(finalUrl, src);
							Modules.link(m);
						} catch (_:Dynamic) {
							parseFailed = true;
							return;
						}
						asyncPromise = Modules.evaluate(m);
					});
				} else {
					var compiled:JsFunction = null;
					try {
						compiled = Eval.compile(src, helder.js.eval.Parser.SCRIPT, finalUrl);
					} catch (_:Dynamic) {
						parseFailed = true;
						return;
					}
					Run.call(compiled, compiled.code, realm.global, [], undef());
				}
			});
		} catch (err:Dynamic) {
			reportError(err);
			// HTML 10.2.6: a runtime error during initial evaluation of a shared worker
			// is NOT a parse error — connect events are still dispatched once script runs.
			if (isShared && !terminated && !closing) finishLoaded();
			return;
		}
		if (parseFailed) {
			reportLoadError();
			return;
		}
		if (terminated) return;
		if (asyncPromise != null) {
			var onFulfilled = Builtins.nativeFunction("", 1, (_, _, _) -> {
				finishLoaded();
				return undef();
			});
			var onRejected = Builtins.nativeFunction("", 1, (_, a, _) -> {
				if (!terminated) {
					reportError(arg(a, 0));
					if (isShared && !terminated && !closing) finishLoaded();
				}
				return undef();
			});
			callNamed(asyncPromise, "then", [onFulfilled, onRejected]);
		} else if (!closing) {
			finishLoaded();
		}
	}

	// HTML 10.2.5 & 10.2.6: script fetch/network/MIME/parse failure fires a simple non-cancelable Event("error").
	@:noCompletion public function reportLoadError():Void {
		if (terminated) return;
		if (isShared) {
			var handles = sharedHandles.copy();
			for (h in handles) Workers.fireSharedHandleError(h);
			terminate();
			return;
		}
		var dispatchInParent = () -> {
			var ev = new Event("error", {bubbles: false, cancelable: false});
			ev.isTrusted = true;
			ev.script = Events.object(ev, proto("Event"));
			@:privateAccess dispatch(ev);
		};
		if (parentWorker != null) {
			if (!parentWorker.terminated && !parentWorker.closing) {
				Run.withRealm(parentWorker.realm, () -> {
					try dispatchInParent() catch (err:Dynamic) parentWorker.reportError(err);
				});
			}
		} else {
			Run.withRealm(null, dispatchInParent);
		}
		terminate();
	}

	static function formatErrorMessage(jsErr:Dynamic):String {
		if (isObject(jsErr)) {
			var rawName = try getNamed(jsErr, "name") catch (_:Dynamic) undef();
			var rawMsg = try getNamed(jsErr, "message") catch (_:Dynamic) undef();
			var nameStr = !same(rawName, undef()) && rawName != null ? (try Seed.text(rawName) catch (_:Dynamic) "") : "";
			var msgStr = !same(rawMsg, undef()) && rawMsg != null ? (try Seed.text(rawMsg) catch (_:Dynamic) "") : "";
			if (nameStr != "" && msgStr != "") return "Uncaught " + nameStr + ": " + msgStr;
			if (msgStr != "") return "Uncaught " + msgStr;
			if (nameStr != "") return "Uncaught " + nameStr;
			return try "Uncaught " + Seed.text(jsErr) catch (_:Dynamic) "Uncaught error";
		}
		return try "Uncaught " + Seed.text(jsErr) catch (_:Dynamic) "Uncaught error";
	}

	@:noCompletion public function reportError(err:Dynamic):Void {
		if (terminated) return;
		var jsErr:Dynamic = Std.isOfType(err, DOMException) ? wrap(err) : err;
		var msg = formatErrorMessage(jsErr);

		// 1. Fire cancelable ErrorEvent on the worker global scope first (HTML 10.1.5),
		// unless already inside error reporting mode (HTML 8.1.7.3.5 prevents infinite recursion).
		var notCanceled = true;
		if (!reportingError) {
			reportingError = true;
			var scopeEv = new ScriptError(msg, jsErr, url, 0, 0);
			scopeEv.isTrusted = true;
			Run.withRealm(realm, () -> {
				try {
					notCanceled = @:privateAccess scope.dispatch(scopeEv);
				} catch (nested:Dynamic) {
					// Report nested error directly to parent without re-entering scope.onerror.
					notCanceled = true;
					if (!isShared)
						propagateErrorToParent(formatErrorMessage(Std.isOfType(nested, DOMException) ? wrap(nested) : nested), nested);
				}
			});
			reportingError = false;
		}
		if (!notCanceled || terminated || isShared) return;

		// 2. Propagate cancelable ErrorEvent (with error = null per HTML 10.2.5) to parent Worker.
		propagateErrorToParent(msg, jsErr);
	}

	@:noCompletion function propagateErrorToParent(msg:String, jsErr:Dynamic):Void {
		if (terminated || isShared) return;
		if (parentWorker != null) {
			if (parentWorker.terminated || parentWorker.closing) return;
			Run.withRealm(parentWorker.realm, () -> {
				var workerEv = new ScriptError(msg, null, url, 0, 0);
				workerEv.isTrusted = true;
				var bubbleToParent = true;
				try {
					bubbleToParent = @:privateAccess dispatch(workerEv);
				} catch (e:Dynamic) {
					parentWorker.reportError(e);
					return;
				}
				if (bubbleToParent) parentWorker.reportError(jsErr);
			});
		} else {
			Run.withRealm(null, () -> {
				var workerEv = new ScriptError(msg, null, url, 0, 0);
				workerEv.isTrusted = true;
				var bubbleToHost = @:privateAccess dispatch(workerEv);
				if (bubbleToHost && Dom.window != null) {
					var winEv = new ScriptError(msg, null, url, 0, 0);
					winEv.isTrusted = true;
					@:privateAccess Dom.window.dispatch(winEv);
				}
			});
		}
	}
}

// Worker, SharedWorker, WorkerGlobalScope, DedicatedWorkerGlobalScope,
// SharedWorkerGlobalScope, WorkerLocation, and WorkerNavigator (HTML 10.1 & 10.2).
@:access(helder.js.Builtins)
@:access(helder.js.Objects)
@:access(helder.js.dom.ScriptWorker)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class Workers {
	// Optional script source resolver for Worker URLs and importScripts (e.g. a host or test loader).
	public static var fetch:Null<String->Null<String>> = null;
	// Optional HTTP script resolver that returns full status/redirect/MIME-checked FetchScriptResult.
	public static var fetchHttp:Null<(url:String, isImportScripts:Bool, corsOrigin:Null<String>) -> Null<FetchScriptResult>> = null;

	static var ready = false;
	static var ctorDepth = 0;
	static final liveWorkers:Array<ScriptWorker> = [];
	static final liveSharedWorkers:Array<ScriptWorker> = [];
	static var wrappedDynamicImport:Null<(Dynamic, Null<String>) -> Dynamic> = null;

	// Currently active (non-terminated) script workers (each exposes `id`, `name`, `url`).
	public static function active():Array<ScriptWorker>
		return liveWorkers.copy();

	@:noCompletion public static function registerWorker(w:ScriptWorker):Void {
		if (liveWorkers.indexOf(w) < 0) liveWorkers.push(w);
		if (w.isShared && liveSharedWorkers.indexOf(w) < 0) liveSharedWorkers.push(w);
	}

	@:noCompletion public static function unregisterWorker(w:ScriptWorker):Void {
		liveWorkers.remove(w);
		if (w.isShared) liveSharedWorkers.remove(w);
	}

	@:noCompletion public static function ensureDynamicImportHook():Void {
		var cur = Run.dynamicImport;
		if (cur == null || cur == wrappedDynamicImport) return;
		var prev = cur;
		var hook = (spec:Dynamic, referrer:Null<String>) -> {
			var w = currentWorker();
			if (w == null) return prev(spec, referrer);
			var ref = (referrer != null && referrer != "") ? referrer : w.url;
			var loader = (u:String) -> Workers.loadSource(u, ref, w.originStr);
			return Modules.withRegistry(w.moduleRegistry, loader, () -> prev(spec, ref));
		};
		wrappedDynamicImport = hook;
		Run.dynamicImport = hook;
	}

	@:noCompletion public static function fireSharedHandleError(h:SharedWorkerHandle):Void {
		var dispatchEv = () -> {
			var ev = new Event("error", {bubbles: false, cancelable: false});
			ev.isTrusted = true;
			ev.script = Events.object(ev, proto("Event"));
			@:privateAccess h.dispatch(ev);
		};
		if (h.parentWorker != null) {
			var pw = h.parentWorker;
			if (!pw.terminated && !pw.closing) {
				Run.withRealm(pw.realm, () -> {
					try dispatchEv() catch (err:Dynamic) pw.reportError(err);
				});
			}
		} else {
			Run.withRealm(null, dispatchEv);
		}
	}

	static function findMatchingSharedWorker(origin:String, resolvedUrl:String, name:String):Null<ScriptWorker> {
		if (origin == "null" || StringTools.startsWith(resolvedUrl, "data:")) return null;
		for (sw in liveSharedWorkers) {
			if (!sw.terminated && !sw.closing && sw.originStr == origin && sw.url == resolvedUrl && sw.name == name)
				return sw;
		}
		return null;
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
		var enter = Dom.enter;
		Dom.enter = (scope, f) -> {
			var owner = Std.isOfType(scope, WorkerScope) ? (cast scope : WorkerScope).owner : null;
			if (owner != null) Run.withRealm(owner.realm, f) else if (enter != null) enter(scope, f) else f();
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
		Globals.realmBaseUrl = () -> {
			var w = currentWorker();
			return w != null ? w.url : null;
		};
		Messages.currentOwner = () -> {
			var w = currentWorker();
			if (w == null) return null;
			return {
				runInRealm: (fn:Void -> Void) -> {
					if (w.terminated || w.closing) return;
					Run.withRealm(w.realm, () -> {
						try fn() catch (err:Dynamic) w.reportError(err);
					});
				},
				isClosed: () -> w.terminated || w.closing,
				origin: () -> w.originStr,
			};
		};

		// WorkerLocation (HTML 10.1.7)
		var wl = iface("WorkerLocation", null);
		attr(wl, "href", t -> self(t, WorkerLocationData).href);
		attr(wl, "origin", t -> self(t, WorkerLocationData).origin);
		attr(wl, "protocol", t -> self(t, WorkerLocationData).protocol);
		attr(wl, "host", t -> self(t, WorkerLocationData).host);
		attr(wl, "hostname", t -> self(t, WorkerLocationData).hostname);
		attr(wl, "port", t -> self(t, WorkerLocationData).port);
		attr(wl, "pathname", t -> self(t, WorkerLocationData).pathname);
		attr(wl, "search", t -> self(t, WorkerLocationData).search);
		attr(wl, "hash", t -> self(t, WorkerLocationData).hash);
		op(wl, "toString", 0, (t, _) -> self(t, WorkerLocationData).href);

		// WorkerNavigator (HTML 10.1.7)
		var wn = iface("WorkerNavigator", null);
		attr(wn, "userAgent", t -> {
			self(t, WorkerNavigatorData);
			return "Mozilla/5.0 (helder)";
		});
		attr(wn, "appCodeName", t -> {
			self(t, WorkerNavigatorData);
			return "Mozilla";
		});
		attr(wn, "appName", t -> {
			self(t, WorkerNavigatorData);
			return "Netscape";
		});
		attr(wn, "appVersion", t -> {
			self(t, WorkerNavigatorData);
			return "5.0";
		});
		attr(wn, "platform", t -> {
			self(t, WorkerNavigatorData);
			return "";
		});
		attr(wn, "product", t -> {
			self(t, WorkerNavigatorData);
			return "Gecko";
		});
		attr(wn, "language", t -> {
			self(t, WorkerNavigatorData);
			return helder.web.Navigator.language.peek();
		});
		attr(wn, "languages", t -> {
			var nav = self(t, WorkerNavigatorData);
			if (nav.languagesObj == null) {
				var arr:JsArray = cast array(cast helder.web.Navigator.languages());
				Objects.integrity(arr, true);
				nav.languagesObj = arr;
			}
			return nav.languagesObj;
		});
		attr(wn, "onLine", t -> {
			self(t, WorkerNavigatorData);
			return true;
		});
		attr(wn, "hardwareConcurrency", t -> {
			self(t, WorkerNavigatorData);
			return (4 : Float);
		});

		var wgs = WebBind.iface("WorkerGlobalScope", "EventTarget", WorkerScope);
		attr(wgs, "self", t -> wrap(scopeOf(t)));
		attr(wgs, "location", t -> {
			var owner = scopeOf(t).owner;
			return owner != null ? owner.locationObj : null;
		});
		attr(wgs, "navigator", t -> {
			var owner = scopeOf(t).owner;
			return owner != null ? owner.navigatorObj : null;
		});
		attr(wgs, "origin", t -> {
			var owner = scopeOf(t).owner;
			return owner != null ? owner.originStr : "null";
		});
		attr(wgs, "isSecureContext", t -> {
			var owner = scopeOf(t).owner;
			return owner != null && owner.isSecure;
		});
		op(wgs, "importScripts", 0, (t, a) -> {
			var sc = scopeOf(t);
			var owner = sc.owner;
			if (owner == null || owner.terminated) return undef();
			if (owner.type == "module") return error("TypeError", "Module scripts don't support importScripts().");
			if (a.length == 0) return undef();
			// Step 1: Parse ALL URLs up front before fetching any script (HTML 10.1.6).
			var parsedUrls:Array<String> = [];
			for (v in a) {
				var raw = str(v);
				var resolved = parseWorkerUrl(raw, owner.url);
				if (resolved == null)
					throw new DOMException("Failed to execute 'importScripts': The URL '" + raw + "' is invalid.", "SyntaxError");
				parsedUrls.push(resolved);
			}
			// Step 2: Fetch and evaluate each script synchronously in order.
			for (u in parsedUrls) {
				var fetched = fetchScript(u, true, owner.url);
				if (fetched.failed || fetched.source == null)
					throw new DOMException("Failed to execute 'importScripts': The script at '" + u + "' failed to load.", "NetworkError");
				Run.withRealm(owner.realm, () -> Eval.script(fetched.source, fetched.finalUrl));
			}
			return undef();
		});
		// HTML 10.1.5: WorkerGlobalScope.onerror is an OnErrorEventHandler (5 arguments, returning true cancels).
		installWorkerOnError(wgs);

		var dwgs = WebBind.iface("DedicatedWorkerGlobalScope", "WorkerGlobalScope", DedicatedWorkerScope);
		op(dwgs, "postMessage", 1, (t, a) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'postMessage' on 'DedicatedWorkerGlobalScope': 1 argument required, but only 0 present.");
			var sc = dedicatedScopeOf(t);
			var owner = sc.owner;
			if (owner != null && !owner.terminated && owner.channel != null) Messages.post(owner.channel.port2, a[0], arg(a, 1));
			return undef();
		});
		op(dwgs, "close", 0, (t, _) -> {
			dedicatedScopeOf(t).closeNow();
			return undef();
		});
		Events.handler(dwgs, "onmessage", "message");
		Events.handler(dwgs, "onmessageerror", "messageerror");

		var swgs = WebBind.iface("SharedWorkerGlobalScope", "WorkerGlobalScope", SharedWorkerScope);
		op(swgs, "close", 0, (t, _) -> {
			sharedScopeOf(t).closeNow();
			return undef();
		});
		Events.handler(swgs, "onconnect", "connect");

		var wp = iface("Worker", "EventTarget", 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'Worker': 1 argument required, but only 0 present.");
			if (ctorDepth >= 64) return error("RangeError", "Maximum call stack size exceeded");
			ctorDepth++;
			try {
				var rawUrl = str(a[0]);
				var d = dict(arg(a, 1));
				var typeVal = member(d, "type");
				var type = absent(typeVal) ? "classic" : str(typeVal);
				if (type != "classic" && type != "module") {
					ctorDepth--;
					return error("TypeError", "Failed to construct 'Worker': The provided value '" + type + "' is not a valid enum value of type WorkerType.");
				}
				var credVal = member(d, "credentials");
				var credentials = absent(credVal) ? "same-origin" : str(credVal);
				if (credentials != "omit" && credentials != "same-origin" && credentials != "include") {
					ctorDepth--;
					return error("TypeError", "Failed to construct 'Worker': The provided value '" + credentials + "' is not a valid enum value of type RequestCredentials.");
				}
				var nameVal = member(d, "name");
				var name = absent(nameVal) ? "" : str(nameVal);

				var parent = currentWorker();
				var baseUrl = parent != null ? parent.url : currentBaseUrl();
				var resolvedUrl = parseWorkerUrl(rawUrl, baseUrl);
				if (resolvedUrl == null) {
					ctorDepth--;
					throw new DOMException("Failed to construct 'Worker': Failed to parse URL '" + rawUrl + "'.", "SyntaxError");
				}

				var failOriginOnStart = shouldFailOrigin(resolvedUrl, baseUrl);

				// Snapshot blob: URLs synchronously so immediate URL.revokeObjectURL() still works.
				var prefetchedBlob = false;
				var prefetchedSource:Null<String> = null;
				var prefetchedFailed = false;
				if (StringTools.startsWith(resolvedUrl, "blob:")) {
					prefetchedBlob = true;
					var blob = ObjectUrl.resolve(resolvedUrl);
					if (blob != null) {
						prefetchedSource = decodeScriptBytes(blob.data, null);
					} else {
						prefetchedFailed = true;
					}
				}

				var w = new ScriptWorker(resolvedUrl, type, name, credentials, parent, prefetchedBlob, prefetchedSource, prefetchedFailed, failOriginOnStart);
				ctorDepth--;
				return w.script = new JsDom(protoFor(nt, "Worker"), w);
			} catch (e:Dynamic) {
				ctorDepth--;
				throw e;
			}
		});
		WebBind.members(wp, ScriptWorker);
		op(wp, "postMessage", 1, (t, a) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'postMessage' on 'Worker': 1 argument required, but only 0 present.");
			var w = self(t, ScriptWorker);
			if (w.channel != null) Messages.post(w.channel.port1, a[0], arg(a, 1));
			return undef();
		});
		Events.handler(wp, "onmessage", "message");
		Events.handler(wp, "onerror", "error");
		Events.handler(wp, "onmessageerror", "messageerror");

		// SharedWorker (HTML 10.2.6)
		var swp = iface("SharedWorker", "EventTarget", 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'SharedWorker': 1 argument required, but only 0 present.");
			if (ctorDepth >= 64) return error("RangeError", "Maximum call stack size exceeded");
			ctorDepth++;
			try {
				var rawUrl = str(a[0]);
				var opt = arg(a, 1);
				var type = "classic";
				var credentials = "same-origin";
				var name = "";
				var extendedLifetime = false;
				if (!absent(opt) && opt != null) {
					if (isObject(opt)) {
						var typeVal = member(opt, "type");
						if (!absent(typeVal)) type = str(typeVal);
						if (type != "classic" && type != "module") {
							ctorDepth--;
							return error("TypeError", "Failed to construct 'SharedWorker': The provided value '" + type + "' is not a valid enum value of type WorkerType.");
						}
						var credVal = member(opt, "credentials");
						if (!absent(credVal)) credentials = str(credVal);
						if (credentials != "omit" && credentials != "same-origin" && credentials != "include") {
							ctorDepth--;
							return error("TypeError", "Failed to construct 'SharedWorker': The provided value '" + credentials + "' is not a valid enum value of type RequestCredentials.");
						}
						var nameVal = member(opt, "name");
						if (!absent(nameVal)) name = str(nameVal);
						var extVal = member(opt, "extendedLifetime");
						if (!absent(extVal)) extendedLifetime = bool(extVal);
					} else {
						name = str(opt);
					}
				}

				var parent = currentWorker();
				var baseUrl = parent != null ? parent.url : currentBaseUrl();
				var resolvedUrl = parseWorkerUrl(rawUrl, baseUrl);
				if (resolvedUrl == null) {
					ctorDepth--;
					throw new DOMException("Failed to construct 'SharedWorker': Failed to parse URL '" + rawUrl + "'.", "SyntaxError");
				}

				var failOriginOnStart = shouldFailOrigin(resolvedUrl, baseUrl);
				var handle = new SharedWorkerHandle(parent);
				var jsHandle = handle.script = new JsDom(protoFor(nt, "SharedWorker"), handle);

				if (failOriginOnStart) {
					var setImm = Builtins.globals.get("setImmediate");
					call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
						fireSharedHandleError(handle);
						return undef();
					})]);
				} else {
					var workerOrigin = computeOrigin(resolvedUrl, parent);
					var existing = findMatchingSharedWorker(workerOrigin, resolvedUrl, name);
					if (existing != null) {
						if (existing.type != type || existing.credentials != credentials || existing.extendedLifetime != extendedLifetime) {
							var setImm = Builtins.globals.get("setImmediate");
							call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
								fireSharedHandleError(handle);
								return undef();
							})]);
						} else {
							existing.connectShared(handle);
						}
					} else {
						var prefetchedBlob = false;
						var prefetchedSource:Null<String> = null;
						var prefetchedFailed = false;
						if (StringTools.startsWith(resolvedUrl, "blob:")) {
							prefetchedBlob = true;
							var blob = ObjectUrl.resolve(resolvedUrl);
							if (blob != null) {
								prefetchedSource = decodeScriptBytes(blob.data, null);
							} else {
								prefetchedFailed = true;
							}
						}
						var sw = new ScriptWorker(resolvedUrl, type, name, credentials, parent, prefetchedBlob, prefetchedSource, prefetchedFailed, false, true, extendedLifetime);
						sw.connectShared(handle);
					}
				}
				ctorDepth--;
				return jsHandle;
			} catch (e:Dynamic) {
				ctorDepth--;
				throw e;
			}
		});
		attr(swp, "port", t -> wrap(self(t, SharedWorkerHandle).port));
		Events.handler(swp, "onerror", "error");

		ensureDynamicImportHook();

		Dom.register((x:Dynamic) -> if (Std.isOfType(x, ScriptWorker)) {
			var w:ScriptWorker = cast x;
			w.script ?? (w.script = new JsDom(wp, w));
		} else if (Std.isOfType(x, SharedWorkerHandle)) {
			var h:SharedWorkerHandle = cast x;
			h.script ?? (h.script = new JsDom(swp, h));
		} else null);
	}

	static function shouldFailOrigin(resolvedUrl:String, baseUrl:Null<String>):Bool {
		if (StringTools.startsWith(resolvedUrl, "data:") || StringTools.startsWith(resolvedUrl, "blob:")) return false;
		var targetParsed = Url.parse(resolvedUrl);
		if (targetParsed != null && targetParsed.scheme != "http" && targetParsed.scheme != "https" && targetParsed.scheme != "file")
			return true;
		if (baseUrl != null && baseUrl != "") {
			var baseParsed = Url.parse(baseUrl);
			if (baseParsed != null && (baseParsed.scheme == "http" || baseParsed.scheme == "https") && targetParsed != null) {
				var baseOrigin = baseParsed.origin();
				var targetOrigin = targetParsed.origin();
				if (baseOrigin != "null" && targetOrigin != baseOrigin) return true;
			}
		}
		return false;
	}

	static function installWorkerOnError(wgs:JsObject):Void {
		attr(wgs, "onerror", t -> {
			var h = Dom.handlers(t).get("onerror");
			return h == null ? null : h.fn;
		}, (t, v) -> {
			var et:EventTarget = same(t, undef()) ? (Dom.defaultTarget != null ? Dom.defaultTarget() : Dom.window) : self(t, EventTarget);
			var all = Dom.handlers(t);
			var h = all.get("onerror");
			var fn = isCallable(v) ? v : null;
			if (h == null) {
				if (fn == null) return;
				h = {fn: fn, key: null};
				all.set("onerror", h);
				var key = new JsObject(Builtins.ObjectProto);
				h.key = key;
				var cell = h;
				et.listen("error", e -> {
					if (cell.fn == null) return;
					var evObj = wrap(e);
					var was = Dom.current;
					Dom.current = evObj;
					try {
						if (Std.isOfType(e, ScriptError)) {
							var x:ScriptError = cast e;
							var r = call(cell.fn, wrap(e.currentTarget), [x.message, x.filename, (x.lineno : Float), (x.colno : Float), x.error]);
							if (r == true && e.cancelable) e.preventDefault();
						} else {
							var r = call1(cell.fn, wrap(e.currentTarget), evObj);
							if (r == false && e.cancelable) e.preventDefault();
						}
					} catch (x:Dynamic) {
						Dom.current = was;
						throw x;
					}
					Dom.current = was;
				}, key);
			} else if (fn == null) {
				et.unlisten("error", h.key);
				all.remove("onerror");
			} else {
				h.fn = fn;
			}
		});
	}

	static function currentWorker():Null<ScriptWorker> {
		var r = Run.currentRealm;
		if (r != null && Std.isOfType(r.global, JsDom)) {
			var sc = Std.downcast((cast r.global : JsDom).target, WorkerScope);
			if (sc != null) return sc.owner;
		}
		return null;
	}

	static function currentBaseUrl():Null<String> {
		var docUrl = Dom.document != null ? Dom.document.url : null;
		var base:Null<String> = docUrl != null && docUrl != "" && docUrl != "about:blank" ? docUrl : null;
		if (base == null) {
			var g = Builtins.globals.get("globalThis");
			if (g != null) {
				var overrideBase = getNamed(g, "__baseURI");
				if (Std.isOfType(overrideBase, String) && (overrideBase : String) != "") base = cast overrideBase;
				if (base == null) {
					var loc = getNamed(g, "location");
					if (isObject(loc)) {
						var href = getNamed(loc, "href");
						if (Std.isOfType(href, String) && (href : String) != "" && (href : String) != "about:blank") base = cast href;
					}
				}
			}
		}
		if (Dom.document != null) {
			var bases = Dom.document.getElementsByTagName("base");
			for (i in 0...bases.length) {
				var el = bases.item(i);
				if (el != null && el.hasAttribute("href")) {
					var rawHref = el.getAttribute("href");
					if (rawHref != null) {
						var baseParsed = base != null ? Url.parse(base) : null;
						var resolved = Url.parse(rawHref, baseParsed);
						if (resolved != null) return resolved.href();
					}
					break;
				}
			}
		}
		return base ?? docUrl;
	}

	static function scopeOf(t:Dynamic):WorkerScope {
		if (same(t, undef()) || t == null) {
			var r = Run.currentRealm;
			if (r != null) return self(r.global, WorkerScope);
		}
		return self(t, WorkerScope);
	}

	static function dedicatedScopeOf(t:Dynamic):DedicatedWorkerScope {
		if (same(t, undef()) || t == null) {
			var r = Run.currentRealm;
			if (r != null) return self(r.global, DedicatedWorkerScope);
		}
		return self(t, DedicatedWorkerScope);
	}

	static function sharedScopeOf(t:Dynamic):SharedWorkerScope {
		if (same(t, undef()) || t == null) {
			var r = Run.currentRealm;
			if (r != null) return self(r.global, SharedWorkerScope);
		}
		return self(t, SharedWorkerScope);
	}

	@:noCompletion public static function computeOrigin(url:String, ?parent:ScriptWorker):String {
		if (StringTools.startsWith(url, "data:")) return "null";
		if (StringTools.startsWith(url, "blob:")) {
			var o = Messages.originOfUrl(url);
			if (o != "null") return o;
			return parent != null ? parent.originStr : Messages.mainOrigin();
		}
		return Messages.originOfUrl(url);
	}

	@:noCompletion public static function computeSecureContext(url:String):Bool {
		var check = StringTools.startsWith(url, "blob:") ? url.substr(5) : url;
		var parsed = Url.parse(check);
		if (parsed == null) return false;
		if (parsed.scheme == "https" || parsed.scheme == "wss") return true;
		var h = parsed.host != null ? parsed.host.toLowerCase() : "";
		return h == "localhost" || h == "127.0.0.1" || h == "[::1]" || StringTools.endsWith(h, ".localhost");
	}

	// Build an isolated DedicatedWorkerGlobalScope / SharedWorkerGlobalScope global object:
	// standard JS and worker-safe Web APIs without Window/Document DOM interfaces.
	@:noCompletion public static function createGlobal(w:ScriptWorker, scope:WorkerScope, isShared = false):JsDom {
		var g = new JsDom(proto(isShared ? "SharedWorkerGlobalScope" : "DedicatedWorkerGlobalScope"), scope);
		for (k => v in Builtins.globals) {
			if (isWindowOnly(k)) continue;
			if (isShared && k == "DedicatedWorkerGlobalScope") continue;
			if (!isShared && k == "SharedWorkerGlobalScope") continue;
			g.setOwn(k, v, Attr.HIDDEN);
		}
		g.setOwn("undefined", undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("NaN", Math.NaN, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("Infinity", Math.POSITIVE_INFINITY, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("globalThis", g, Attr.HIDDEN);

		w.locationObj = new JsDom(proto("WorkerLocation"), w.locationData);
		w.navigatorObj = new JsDom(proto("WorkerNavigator"), w.navigatorData);

		// Worker-scoped timers: run in worker realm, route errors to worker.onerror, and cancel on terminate().
		installTimers(g, w);
		return g;
	}

	static function installTimers(g:JsDom, w:ScriptWorker):Void {
		function wrapTimer(baseName:String, clearName:String, bucket:Array<Dynamic>, repeat:Bool, hasDelay:Bool):Dynamic {
			var hostFn = Builtins.globals.get(baseName);
			return Builtins.nativeFunction(baseName, 1, (_, a, _) -> {
				if (w.terminated || hostFn == null) return (0 : Float);
				if (w.closing) return ((++w.closedTimerSeq) : Float);
				var cb = arg(a, 0);
				var extra = hasDelay ? (a.length > 2 ? a.slice(2) : []) : (a.length > 1 ? a.slice(1) : []);
				var idCell:Array<Dynamic> = [null];
				var wrapped = Builtins.native("", 0, (_, _, _) -> {
					if (w.terminated || w.closing) return undef();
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
				if (!w.terminated && !w.closing) bucket.push(id);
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

	static function platformName():String {
		#if sys
		return switch Sys.systemName() {
			case "Mac": "MacIntel";
			case "Windows": "Win32";
			case _: "Linux x86_64";
		};
		#else
		return "";
		#end
	}

	static function isWindowOnly(name:String):Bool {
		if (StringTools.startsWith(name, "HTML") || StringTools.startsWith(name, "SVG") || StringTools.startsWith(name, "MathML")) return true;
		return switch name {
			case "window" | "document" | "globalThis" | "self" | "event" | "location" | "navigator" | "origin" | "isSecureContext" | "postMessage" |
				"localStorage" | "sessionStorage" | "history" | "screen" | "frames" | "parent" | "top" | "opener" | "Window" | "Navigator" | "Document" |
				"XMLDocument" | "DocumentFragment" | "DocumentType" | "DOMImplementation" | "DOMParser" | "Node" | "Element" | "Attr" | "CharacterData" |
				"Text" | "CDATASection" | "Comment" | "ProcessingInstruction" | "NodeList" | "NamedNodeMap" | "DOMTokenList" | "Range" | "StaticRange" |
				"AbstractRange" | "MutationObserver" | "MutationRecord" | "NodeFilter" | "NodeIterator" | "TreeWalker" | "ResizeObserver" |
				"IntersectionObserver" | "MediaQueryList" | "CSSStyleDeclaration" | "Selection" | "Location" | "requestAnimationFrame" |
				"cancelAnimationFrame" | "matchMedia" | "getComputedStyle" | "getSelection" | "innerWidth" | "innerHeight" | "devicePixelRatio" |
				"setTimeout" | "clearTimeout" | "setInterval" | "clearInterval" | "setImmediate" | "clearImmediate" | "DOMMatrix" | "Path2D" |
				"ImageData" | "CanvasGradient" | "CanvasPattern" | "TextMetrics" | "CanvasRenderingContext2D" | "clipboard" | "ClipboardItem" |
				"ClipboardEvent" | "DataTransfer" | "SharedWorker":
				true;
			case _:
				false;
		}
	}

	// Parse a URL for Worker / importScripts against baseUrl; returns null if invalid.
	static function parseWorkerUrl(spec:String, ?base:String):Null<String> {
		if (StringTools.startsWith(spec, "data:")) {
			var p = Url.parse(spec);
			return p != null ? p.href() : spec;
		}
		if (StringTools.startsWith(spec, "blob:")) {
			var p = Url.parse(spec);
			return p != null ? p.href() : null;
		}
		var baseParsed = base != null && base != "" && base != "about:blank" && !StringTools.startsWith(base, "data:")
			&& !StringTools.startsWith(base, "blob:") ? Url.parse(base) : null;
		if (baseParsed != null) {
			var parsed = Url.parse(spec, baseParsed);
			return parsed != null ? parsed.href() : null;
		}
		var absParsed = Url.parse(spec);
		if (absParsed != null) return absParsed.href();
		// If it has a scheme prefix (like "http://[::1") but failed Url.parse, reject it.
		var colon = spec.indexOf(":");
		if (colon > 0) {
			var scheme = spec.substr(0, colon);
			var looksScheme = true;
			for (i in 0...scheme.length) {
				var c = scheme.charCodeAt(i);
				var ok = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (i > 0 && ((c >= 48 && c <= 57) || c == 43 || c == 45 || c == 46));
				if (!ok) {
					looksScheme = false;
					break;
				}
			}
			if (looksScheme) return null;
		}
		// Relative path without a valid HTTP base URL (e.g. local file or custom Workers.fetch tests).
		return resolveUrl(spec, base);
	}

	// Resolve a relative worker script URL against a base URL or filesystem path.
	public static function resolveUrl(spec:String, ?base:String):String {
		if (StringTools.startsWith(spec, "data:") || StringTools.startsWith(spec, "blob:") || spec.indexOf("://") > 0) return spec;
		if (base == null || base == "" || StringTools.startsWith(base, "data:") || StringTools.startsWith(base, "blob:")) return spec;
		var baseUrl = Url.parse(base);
		if (baseUrl != null) {
			var parsed = Url.parse(spec, baseUrl);
			if (parsed != null) return parsed.href();
		}
		var dir = haxe.io.Path.directory(base);
		return dir == "" ? haxe.io.Path.normalize(spec) : haxe.io.Path.normalize(haxe.io.Path.join([dir, spec]));
	}

	@:noCompletion public static function isJavaScriptMimeType(rawContentType:Null<String>):Bool {
		if (rawContentType == null) return false;
		var semi = rawContentType.indexOf(";");
		var essence = StringTools.trim(semi >= 0 ? rawContentType.substr(0, semi) : rawContentType).toLowerCase();
		return switch essence {
			case "application/ecmascript" | "application/javascript" | "application/x-ecmascript" | "application/x-javascript" | "text/ecmascript" |
				"text/javascript" | "text/javascript1.0" | "text/javascript1.1" | "text/javascript1.2" | "text/javascript1.3" | "text/javascript1.4" |
				"text/javascript1.5" | "text/jscript" | "text/livescript" | "text/x-ecmascript" | "text/x-javascript":
				true;
			case _:
				false;
		}
	}

	static function extractCharset(rawContentType:Null<String>):Null<String> {
		if (rawContentType == null) return null;
		var parts = rawContentType.split(";");
		for (i in 1...parts.length) {
			var kv = StringTools.trim(parts[i]);
			var eq = kv.indexOf("=");
			if (eq > 0 && StringTools.trim(kv.substr(0, eq)).toLowerCase() == "charset") {
				var val = StringTools.trim(kv.substr(eq + 1));
				if (val.length >= 2 && ((val.charAt(0) == '"' && val.charAt(val.length - 1) == '"')
					|| (val.charAt(0) == "'" && val.charAt(val.length - 1) == "'"))) {
					val = val.substr(1, val.length - 2);
				}
				return val;
			}
		}
		return null;
	}

	@:noCompletion public static function decodeScriptBytes(bytes:Bytes, ?charset:Null<String>):String {
		if (bytes == null || bytes.length == 0) return "";
		// HTML 10.2.5 / Fetch "UTF-8 decode": worker scripts are always decoded as UTF-8
		// (stripping a leading UTF-8 BOM only; UTF-16 BOMs and charset params are ignored).
		return new TextDecoder("utf-8").decode(bytes);
	}

	@:noCompletion public static function tryCustomOrInlineScript(resolved:String):Null<FetchScriptResult> {
		if (StringTools.startsWith(resolved, "data:")) {
			var decoded = Worker.decodeDataUrl(resolved);
			return {source: decoded, finalUrl: resolved, failed: decoded == null};
		}
		if (StringTools.startsWith(resolved, "blob:")) {
			var blob = ObjectUrl.resolve(resolved);
			if (blob == null) return {source: null, finalUrl: resolved, failed: true};
			return {source: decodeScriptBytes(blob.data, null), finalUrl: resolved, failed: false};
		}
		if (fetch != null) {
			var s = fetch(resolved);
			if (s != null) return {source: s, finalUrl: resolved, failed: false};
		}
		var isHttp = StringTools.startsWith(resolved, "http://") || StringTools.startsWith(resolved, "https://");
		if (!isHttp && Modules.fetch != null) {
			var s = Modules.fetch(resolved);
			if (s != null) return {source: s, finalUrl: resolved, failed: false};
		}
		return null;
	}

	@:noCompletion public static function fetchScript(url:String, isImportScripts:Bool, ?base:String, ?corsOrigin:Null<String>):FetchScriptResult {
		var resolved = resolveUrl(url, base);
		var inlineRes = tryCustomOrInlineScript(resolved);
		if (inlineRes != null) return inlineRes;
		if (StringTools.startsWith(resolved, "http://") || StringTools.startsWith(resolved, "https://")) {
			if (fetchHttp != null) {
				var r = fetchHttp(resolved, isImportScripts, corsOrigin);
				if (r != null) return r;
				return {source: null, finalUrl: resolved, failed: true};
			}
			return fetchHttpScriptSync(resolved, isImportScripts, corsOrigin);
		}
		#if sys
		var path = StringTools.startsWith(resolved, "file://") ? StringTools.urlDecode(resolved.substr(7)) : resolved;
		if (path != "" && sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path)) {
			return {source: sys.io.File.getContent(path), finalUrl: resolved, failed: false};
		}
		#end
		return {source: null, finalUrl: resolved, failed: true};
	}

	static function fetchHttpScriptSync(initialUrl:String, isImportScripts:Bool, ?corsOrigin:Null<String>):FetchScriptResult {
		#if (hxmc.target != "wasm32-wasi")
		// (the loop turned meanwhile: the page's tasks, in the page's realm, not the worker's that asks)
		return try Run.withRealm(null, () -> Async.run(_ -> fetchHttpScriptCoro(initialUrl, isImportScripts, corsOrigin)))
			catch (_:Dynamic) {source: null, finalUrl: initialUrl, failed: true};
		#else
		return {source: null, finalUrl: initialUrl, failed: true};
		#end
	}

	@:noCompletion @:coroutine public static function fetchHttpScriptCoro(initialUrl:String, isImportScripts:Bool, ?corsOrigin:Null<String>):FetchScriptResult {
		var parsedInit = Url.parse(initialUrl);
		if (parsedInit == null) return {source: null, finalUrl: initialUrl, failed: true};
		var initialOrigin = parsedInit.origin();
		var curUrl = initialUrl;
		var redirects = 0;
		while (true) {
			var reply = try Client.request(curUrl, {
				method: "GET",
				followRedirects: false,
				kind: "Script",
			}) catch (_:Dynamic) return {source: null, finalUrl: curUrl, failed: true};

			var status = reply.status;
			if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
				if (++redirects > 20) return {source: null, finalUrl: curUrl, failed: true};
				var loc:Null<String> = null;
				for (pair in reply.headerList) {
					if (pair[0].toLowerCase() == "location") {
						loc = pair[1];
						break;
					}
				}
				if (loc == null) return {source: null, finalUrl: curUrl, failed: true};
				var curParsed = Url.parse(curUrl);
				var nextParsed = Url.parse(loc, curParsed);
				if (nextParsed == null) return {source: null, finalUrl: curUrl, failed: true};
				if (!isImportScripts && nextParsed.origin() != initialOrigin)
					return {source: null, finalUrl: curUrl, failed: true};
				curUrl = nextParsed.href();
				continue;
			}
			if (status < 200 || status > 299)
				return {source: null, finalUrl: curUrl, failed: true};

			if (corsOrigin != null) {
				var curParsed = Url.parse(curUrl);
				var targetOrigin = curParsed != null ? curParsed.origin() : "null";
				if (corsOrigin == "null" || targetOrigin != corsOrigin) {
					var acao:Null<String> = null;
					for (pair in reply.headerList) {
						if (pair[0].toLowerCase() == "access-control-allow-origin") {
							acao = StringTools.trim(pair[1]);
							break;
						}
					}
					if (acao == null || (acao != "*" && (corsOrigin == "null" || acao != corsOrigin)))
						return {source: null, finalUrl: curUrl, failed: true};
				}
			}

			var contentType:Null<String> = null;
			for (pair in reply.headerList) {
				if (pair[0].toLowerCase() == "content-type") {
					contentType = pair[1];
					break;
				}
			}
			if (!isJavaScriptMimeType(contentType))
				return {source: null, finalUrl: curUrl, failed: true};

			var charset = extractCharset(contentType);
			return {source: decodeScriptBytes(reply.body, charset), finalUrl: curUrl, failed: false};
		}
	}

	// Load worker source from a data: URL, blob: URL, custom fetch hook, Modules.fetch, HTTP(S), or local file.
	public static function loadSource(url:String, ?base:String, ?corsOrigin:Null<String>):Null<String> {
		var r = fetchScript(url, true, base, corsOrigin);
		return r.failed ? null : r.source;
	}
}
