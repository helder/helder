package helder.js.dom;

import haxe.Exception;
import haxe.io.Bytes;
import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.Event.EventInit;
import helder.engine.dom.EventTarget;
import helder.js.Builtins;
import helder.js.Globals;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.Messages.MessageEvent;
import helder.js.dom.Navigators.Navigator;
import helder.web.encoding.TextDecoder;
import helder.web.fetch.Fetch;
import helder.web.fetch.Request;
import helder.web.fetch.Response;
import helder.web.file.ObjectUrl;

typedef ServiceWorkerRealmHost = {
	var createRealm:(global:JsObject) -> Dynamic;
	var withRealm:(realm:Dynamic, fn:Void->Void) -> Void;
	var currentGlobal:() -> Null<JsObject>;
	var evalScript:(realm:Dynamic, source:String, url:String, isModule:Bool, fetchSource:String->Null<String>) -> Null<Dynamic>;
}

class ExtendableEventObj extends Event {
	public final waitUntilPromises:Array<Dynamic> = [];

	public function new(type:String, ?init:EventInit) {
		super(type, init);
	}
}

class FetchEventObj extends ExtendableEventObj {
	public final request:Request;
	public final clientId:String;
	public final resultingClientId:String;
	public var respondWithEntered:Bool = false;
	public var responsePromise:Null<JsPromise> = null;

	public function new(type:String, request:Request, clientId = "", resultingClientId = "", ?init:EventInit) {
		super(type, init);
		this.request = request;
		this.clientId = clientId;
		this.resultingClientId = resultingClientId;
	}
}

class SwLocationData {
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
		var parsed = Url.parse(rawUrl);
		href = parsed != null ? parsed.href() : rawUrl;
		origin = ServiceWorkers.originOf(href);
		protocol = parsed != null ? parsed.scheme + ":" : "";
		hostname = parsed != null && parsed.host != null ? parsed.host : "";
		port = parsed != null && parsed.port != null ? Std.string(parsed.port) : "";
		host = hostname != "" ? (port != "" ? hostname + ":" + port : hostname) : "";
		pathname = parsed != null ? parsed.pathname() : rawUrl;
		search = parsed != null && parsed.query != null && parsed.query != "" ? "?" + parsed.query : "";
		hash = parsed != null && parsed.fragment != null && parsed.fragment != "" ? "#" + parsed.fragment : "";
	}
}

class ServiceWorkerClientObj {
	public final id:String;
	public final url:String;
	public final type:String;
	public final frameType:String;
	public final worker:ServiceWorkerObj;

	public function new(id:String, url:String, worker:ServiceWorkerObj) {
		this.id = id;
		this.url = url;
		this.type = "window";
		this.frameType = "top-level";
		this.worker = worker;
	}
}

class ServiceWorkerClientsObj {
	public final worker:ServiceWorkerObj;

	public function new(worker:ServiceWorkerObj) {
		this.worker = worker;
	}
}

class ServiceWorkerScope extends EventTarget {
	public final worker:ServiceWorkerObj;
	public var globalObj:Null<JsDom> = null;
	public var realm:Null<Dynamic> = null;
	public var locationObj:Null<JsObject> = null;
	public var clientsObj:Null<JsDom> = null;

	public function new(worker:ServiceWorkerObj) {
		super();
		this.worker = worker;
	}
}

@:access(helder.engine.dom.Event)
class ServiceWorkerObj extends EventTarget {
	public final scriptURL:String;
	public final scriptType:String;
	public final registration:ServiceWorkerRegistrationObj;
	public var state:String = "parsed";
	public var skipWaitingCalled:Bool = false;
	public var scope:Null<ServiceWorkerScope> = null;
	public var jsObj:Null<JsDom> = null;
	public var sourceHash:Null<String> = null;

	public function new(scriptURL:String, scriptType:String, registration:ServiceWorkerRegistrationObj) {
		super();
		this.scriptURL = scriptURL;
		this.scriptType = scriptType;
		this.registration = registration;
	}

	public function setState(next:String):Void {
		if (state == next) return;
		state = next;
		var ev = new Event("statechange");
		ev.isTrusted = true;
		dispatch(ev);
	}
}

class ServiceWorkerRegistrationObj extends EventTarget {
	public final scope:String;
	public final updateViaCache:String;
	public var installing:Null<ServiceWorkerObj> = null;
	public var waiting:Null<ServiceWorkerObj> = null;
	public var active:Null<ServiceWorkerObj> = null;
	public var unregistered:Bool = false;
	public var scriptURL:String = "";
	public var scriptType:String = "classic";
	public var jsObj:Null<JsDom> = null;

	public function new(scope:String, updateViaCache = "imports") {
		super();
		this.scope = scope;
		this.updateViaCache = updateViaCache;
	}
}

class ServiceWorkerContainerObj extends EventTarget {
	public var controller:Null<ServiceWorkerObj> = null;
	public var messagesStarted:Bool = false;
	public final queuedMessages:Array<MessageEvent> = [];
	public final pendingReady:Array<JsPromise> = [];
	public var jsObj:Null<JsDom> = null;

	public function new() {
		super();
	}
}

// W3C Service Workers API: navigator.serviceWorker (ServiceWorkerContainer),
// ServiceWorkerRegistration, ServiceWorker, ServiceWorkerGlobalScope,
// ExtendableEvent, and FetchEvent.
// Isolated realm execution is hooked by FrameScripts.install() via `realmHost`
// so closed-world TypeScript builds never pull in helder.js.eval.
@:access(helder.js.Builtins)
@:access(helder.js.Globals)
@:access(helder.js.Promises)
@:access(helder.js.dom.Fetches)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class ServiceWorkers {
	// Optional host/test script loader (analogous to Workers.fetch / Iframes.fetch).
	public static var fetch:Null<String->Null<String>> = null;
	// Isolated realm runner wired by FrameScripts.install() when helder.js.eval is present.
	public static var realmHost:Null<ServiceWorkerRealmHost> = null;

	static var registrations:Map<String, ServiceWorkerRegistrationObj> = [];
	static var registrationOrder:Array<String> = [];
	static var container:Null<ServiceWorkerContainerObj> = null;
	static var activeWorkerDepth:Int = 0;
	static var clientIdCounter:Int = 1;
	static final currentClientId:String = "client-1";

	public static function reset():Void {
		for (_ => reg in registrations) {
			reg.unregistered = true;
			if (reg.installing != null) reg.installing.state = "redundant";
			if (reg.waiting != null) reg.waiting.state = "redundant";
			if (reg.active != null) reg.active.state = "redundant";
			reg.installing = null;
			reg.waiting = null;
			reg.active = null;
		}
		registrations = [];
		registrationOrder = [];
		activeWorkerDepth = 0;
		if (container != null) {
			container.controller = null;
			container.messagesStarted = false;
			container.queuedMessages.resize(0);
			container.pendingReady.resize(0);
			container.listeners = null;
		}
	}

	public static function setup():Void {
		Builtins.installNavigator();
		Builtins.installFetch();
		Builtins.installEvents();

		// ExtendableEvent
		var extProto = iface("ExtendableEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var ev = new ExtendableEventObj(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			});
			var o = Events.object(ev, protoFor(nt, "ExtendableEvent"));
			ev.script = o;
			return o;
		});
		op(extProto, "waitUntil", 1, (t, a) -> {
			var ev = self(t, ExtendableEventObj);
			ev.waitUntilPromises.push(a[0]);
			return undef();
		});

		// FetchEvent
		var feProto = iface("FetchEvent", "ExtendableEvent", 2, (a, nt) -> {
			var d = dict(arg(a, 1));
			if (d == null) return error("TypeError", "Failed to construct 'FetchEvent': parameter 2 is not an object.");
			var rawReq = member(d, "request");
			if (!Std.isOfType(rawReq, JsDom) || !Std.isOfType((rawReq : JsDom).target, Request))
				return error("TypeError", "Failed to construct 'FetchEvent': member request is not of type Request.");
			var req:Request = cast (rawReq : JsDom).target;
			var cid = member(d, "clientId");
			var rcid = member(d, "resultingClientId");
			var ev = new FetchEventObj(
				str(a[0]),
				req,
				absent(cid) ? "" : str(cid),
				absent(rcid) ? "" : str(rcid),
				{
					bubbles: memberBool(d, "bubbles"),
					cancelable: memberBool(d, "cancelable"),
					composed: memberBool(d, "composed")
				}
			);
			var o = Events.object(ev, protoFor(nt, "FetchEvent"));
			ev.script = o;
			return o;
		});
		attr(feProto, "request", t -> wrap(self(t, FetchEventObj).request));
		attr(feProto, "clientId", t -> self(t, FetchEventObj).clientId);
		attr(feProto, "resultingClientId", t -> self(t, FetchEventObj).resultingClientId);
		op(feProto, "respondWith", 1, (t, a) -> {
			var ev = self(t, FetchEventObj);
			if (ev.respondWithEntered)
				throw new DOMException("Failed to execute 'respondWith' on 'FetchEvent': The event has already been responded to.", "InvalidStateError");
			ev.respondWithEntered = true;
			ev.responsePromise = Promises.resolved(a[0]);
			ev.waitUntilPromises.push(ev.responsePromise);
			return undef();
		});

		// ServiceWorker
		var swProto = iface("ServiceWorker", "EventTarget");
		attr(swProto, "scriptURL", t -> self(t, ServiceWorkerObj).scriptURL);
		attr(swProto, "state", t -> self(t, ServiceWorkerObj).state);
		op(swProto, "postMessage", 1, (t, a) -> {
			var sw = self(t, ServiceWorkerObj);
			if (sw.state == "redundant" || sw.scope == null) return undef();
			var transfer = extractTransfer(arg(a, 1));
			var cloned = Globals.cloneWithTransfer(a[0], transfer);
			var clientOrigin = originOf(currentDocumentUrl());
			var clientObj = new ServiceWorkerClientObj(currentClientId, currentDocumentUrl(), sw);
			var jsClient = new JsDom(proto("Client"), clientObj);
			Promises.enqueue(() -> {
				if (sw.state == "redundant" || sw.scope == null) return;
				var ev = new MessageEvent("message", cloned, null, clientOrigin, "", jsClient, []);
				ev.isTrusted = true;
				ev.script = wrapMessageEvent(ev);
				inWorkerRealm(sw, () -> sw.scope.dispatch(ev));
			});
			return undef();
		});
		Events.handler(swProto, "onstatechange", "statechange");
		Events.handler(swProto, "onerror", "error");

		// ServiceWorkerRegistration
		var regProto = iface("ServiceWorkerRegistration", "EventTarget");
		attr(regProto, "scope", t -> self(t, ServiceWorkerRegistrationObj).scope);
		attr(regProto, "updateViaCache", t -> self(t, ServiceWorkerRegistrationObj).updateViaCache);
		attr(regProto, "installing", t -> wrapWorker(self(t, ServiceWorkerRegistrationObj).installing));
		attr(regProto, "waiting", t -> wrapWorker(self(t, ServiceWorkerRegistrationObj).waiting));
		attr(regProto, "active", t -> wrapWorker(self(t, ServiceWorkerRegistrationObj).active));
		op(regProto, "update", 0, (t, _) -> {
			var reg = self(t, ServiceWorkerRegistrationObj);
			if (reg.unregistered)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'update' on 'ServiceWorkerRegistration': Registration has been unregistered."));
			var out = new JsPromise(Promises.PromiseProto);
			runRegistrationUpdate(reg, reg.scriptURL, reg.scriptType, out, true);
			return out;
		});
		op(regProto, "unregister", 0, (t, _) -> {
			var reg = self(t, ServiceWorkerRegistrationObj);
			if (reg.unregistered || !registrations.exists(reg.scope)) return Promises.resolved(false);
			reg.unregistered = true;
			registrations.remove(reg.scope);
			registrationOrder.remove(reg.scope);
			if (container != null && container.controller != null && container.controller.registration == reg) {
				container.controller = null;
			}
			if (reg.installing != null) {
				reg.installing.setState("redundant");
				reg.installing = null;
			}
			if (reg.waiting != null) {
				reg.waiting.setState("redundant");
				reg.waiting = null;
			}
			if (reg.active != null) {
				reg.active.setState("redundant");
				reg.active = null;
			}
			return Promises.resolved(true);
		});
		Events.handler(regProto, "onupdatefound", "updatefound");

		// Client & Clients (inside ServiceWorkerGlobalScope)
		var clientProto = iface("Client", null);
		attr(clientProto, "id", t -> self(t, ServiceWorkerClientObj).id);
		attr(clientProto, "url", t -> self(t, ServiceWorkerClientObj).url);
		attr(clientProto, "type", t -> self(t, ServiceWorkerClientObj).type);
		attr(clientProto, "frameType", t -> self(t, ServiceWorkerClientObj).frameType);
		op(clientProto, "postMessage", 1, (t, a) -> {
			var client = self(t, ServiceWorkerClientObj);
			var transfer = extractTransfer(arg(a, 1));
			var cloned = Globals.cloneWithTransfer(a[0], transfer);
			var sw = client.worker;
			var swOrigin = originOf(sw.scriptURL);
			var jsSw = wrapWorker(sw);
			Promises.enqueue(() -> {
				if (container == null) return;
				var ev = new MessageEvent("message", cloned, null, swOrigin, "", jsSw, []);
				ev.isTrusted = true;
				ev.script = wrapMessageEvent(ev);
				deliverClientMessage(container, ev);
			});
			return undef();
		});

		var clientsProto = iface("Clients", null);
		op(clientsProto, "claim", 0, (t, _) -> {
			var cs = self(t, ServiceWorkerClientsObj);
			var sw = cs.worker;
			if (sw.state != "activating" && sw.state != "activated") {
				return rejected(wrap(new DOMException("Only the active worker can claim clients.", "InvalidStateError")));
			}
			if (container != null && !sw.registration.unregistered) {
				var docUrl = currentDocumentUrl();
				if (scopeMatches(sw.registration.scope, docUrl)) {
					if (container.controller != sw) {
						container.controller = sw;
						var ev = new Event("controllerchange");
						ev.isTrusted = true;
						container.dispatch(ev);
					}
				}
			}
			return Promises.resolved(undef());
		});
		op(clientsProto, "matchAll", 0, (t, a) -> {
			var cs = self(t, ServiceWorkerClientsObj);
			var sw = cs.worker;
			var opts = dict(arg(a, 0));
			var includeUncontrolled = memberBool(opts, "includeUncontrolled");
			var typeFilter = opts != null && !absent(member(opts, "type")) ? str(member(opts, "type")) : "window";
			var out:Array<Dynamic> = [];
			if (typeFilter == "window" || typeFilter == "all") {
				var docUrl = currentDocumentUrl();
				var controlled = container != null && container.controller == sw;
				if (controlled || (includeUncontrolled && originOf(docUrl) == originOf(sw.scriptURL))) {
					out.push(new JsDom(proto("Client"), new ServiceWorkerClientObj(currentClientId, docUrl, sw)));
				}
			}
			return Promises.resolved(array(out));
		});
		op(clientsProto, "get", 1, (t, a) -> {
			var cs = self(t, ServiceWorkerClientsObj);
			var id = str(a[0]);
			if (id == currentClientId) {
				var docUrl = currentDocumentUrl();
				if (originOf(docUrl) == originOf(cs.worker.scriptURL))
					return Promises.resolved(new JsDom(proto("Client"), new ServiceWorkerClientObj(currentClientId, docUrl, cs.worker)));
			}
			return Promises.resolved(undef());
		});

		// SwLocation (WorkerLocation inside SW)
		var locProto = iface("ServiceWorkerLocation", null);
		attr(locProto, "href", t -> self(t, SwLocationData).href);
		attr(locProto, "origin", t -> self(t, SwLocationData).origin);
		attr(locProto, "protocol", t -> self(t, SwLocationData).protocol);
		attr(locProto, "host", t -> self(t, SwLocationData).host);
		attr(locProto, "hostname", t -> self(t, SwLocationData).hostname);
		attr(locProto, "port", t -> self(t, SwLocationData).port);
		attr(locProto, "pathname", t -> self(t, SwLocationData).pathname);
		attr(locProto, "search", t -> self(t, SwLocationData).search);
		attr(locProto, "hash", t -> self(t, SwLocationData).hash);
		op(locProto, "toString", 0, (t, _) -> self(t, SwLocationData).href);

		// ServiceWorkerGlobalScope
		var swgsProto = iface("ServiceWorkerGlobalScope", "EventTarget");
		attr(swgsProto, "self", t -> scopeOf(t).globalObj);
		attr(swgsProto, "registration", t -> wrapReg(scopeOf(t).worker.registration));
		attr(swgsProto, "serviceWorker", t -> wrapWorker(scopeOf(t).worker));
		attr(swgsProto, "clients", t -> scopeOf(t).clientsObj);
		attr(swgsProto, "caches", t -> CacheStorage.getGlobalObject());
		attr(swgsProto, "location", t -> scopeOf(t).locationObj);
		attr(swgsProto, "origin", t -> originOf(scopeOf(t).worker.scriptURL));
		attr(swgsProto, "isSecureContext", t -> isSecureUrl(scopeOf(t).worker.scriptURL));
		op(swgsProto, "skipWaiting", 0, (t, _) -> {
			var sc = scopeOf(t);
			var sw = sc.worker;
			sw.skipWaitingCalled = true;
			if (sw.state == "installed" && sw.registration.waiting == sw && !sw.registration.unregistered) {
				Promises.enqueue(() -> {
					if (sw.state == "installed" && sw.registration.waiting == sw && !sw.registration.unregistered) {
						activateWorker(sw.registration, sw);
					}
				});
			}
			return Promises.resolved(undef());
		});
		op(swgsProto, "importScripts", 0, (t, a) -> {
			var sc = scopeOf(t);
			var sw = sc.worker;
			if (sw.scriptType == "module")
				return error("TypeError", "Module scripts don't support importScripts().");
			if (realmHost == null) return undef();
			var base = Url.parse(sw.scriptURL);
			for (v in a) {
				var raw = str(v);
				var parsed = Url.parse(raw, base);
				if (parsed == null)
					throw new DOMException("Failed to execute 'importScripts': Invalid URL '" + raw + "'", "SyntaxError");
				var resolved = parsed.href();
				var src = loadScriptSync(resolved);
				if (src == null)
					throw new DOMException("Failed to execute 'importScripts': Failed to load '" + resolved + "'", "NetworkError");
				realmHost.evalScript(sc.realm, src, resolved, false, loadScriptSync);
			}
			return undef();
		});
		Events.handler(swgsProto, "oninstall", "install");
		Events.handler(swgsProto, "onactivate", "activate");
		Events.handler(swgsProto, "onfetch", "fetch");
		Events.handler(swgsProto, "onmessage", "message");
		Events.handler(swgsProto, "onmessageerror", "messageerror");

		// ServiceWorkerContainer
		var contProto = iface("ServiceWorkerContainer", "EventTarget");
		attr(contProto, "controller", t -> {
			var c = self(t, ServiceWorkerContainerObj);
			return wrapWorker(c.controller);
		});
		attr(contProto, "ready", t -> {
			var c = self(t, ServiceWorkerContainerObj);
			var docUrl = currentDocumentUrl();
			var activeReg = matchActiveRegistration(docUrl);
			if (activeReg != null) return Promises.resolved(wrapReg(activeReg));
			var p = new JsPromise(Promises.PromiseProto);
			c.pendingReady.push(p);
			return p;
		});
		op(contProto, "register", 1, (t, a) -> {
			self(t, ServiceWorkerContainerObj);
			return registerWorker(str(a[0]), arg(a, 1));
		});
		op(contProto, "getRegistration", 0, (t, a) -> {
			self(t, ServiceWorkerContainerObj);
			var docUrl = currentDocumentUrl();
			var targetUrl = a.length > 0 && !absent(a[0]) ? resolveUrl(str(a[0]), docUrl) : docUrl;
			if (targetUrl == null)
				return rejected(Builtins.makeError("TypeError", "Failed to execute 'getRegistration': Invalid URL"));
			var reg = matchRegistration(targetUrl);
			return Promises.resolved(reg != null ? wrapReg(reg) : undef());
		});
		op(contProto, "getRegistrations", 0, (t, _) -> {
			self(t, ServiceWorkerContainerObj);
			var docOrigin = originOf(currentDocumentUrl());
			var list:Array<Dynamic> = [];
			for (scope in registrationOrder) {
				var reg = registrations.get(scope);
				if (reg != null && !reg.unregistered) {
					if (docOrigin == "null" || originOf(reg.scope) == docOrigin) list.push(wrapReg(reg));
				}
			}
			return Promises.resolved(array(list));
		});
		op(contProto, "startMessages", 0, (t, _) -> {
			var c = self(t, ServiceWorkerContainerObj);
			startClientMessages(c);
			return undef();
		});
		Events.handler(contProto, "oncontrollerchange", "controllerchange");
		Events.handler(contProto, "onmessageerror", "messageerror");
		// Setting onmessage also implicitly starts message delivery (W3C Service Workers 4.3).
		Events.handler(contProto, "onmessage", "message");
		var msgDesc = contProto.getOwn("onmessage");
		if (Std.isOfType(msgDesc, Accessor)) {
			var acc:Accessor = cast msgDesc;
			var origSet = acc.setter;
			contProto.setOwn("onmessage", new Accessor(acc.getter, Builtins.native("set onmessage", 1, (t, a, _) -> {
				var res = origSet != null ? call(origSet, t, a) : undef();
				if (Std.isOfType(t, JsDom) && Std.isOfType((t : JsDom).target, ServiceWorkerContainerObj)) {
					startClientMessages(cast (t : JsDom).target);
				}
				return res;
			})), 0);
		}

		// Register event wrapper mappings for ExtendableEvent & FetchEvent.
		register(x -> {
			if (Std.isOfType(x, FetchEventObj)) {
				var ev:FetchEventObj = cast x;
				return ev.script ?? (ev.script = Events.object(ev, proto("FetchEvent")));
			}
			if (Std.isOfType(x, ExtendableEventObj)) {
				var ev:ExtendableEventObj = cast x;
				return ev.script ?? (ev.script = Events.object(ev, proto("ExtendableEvent")));
			}
			if (Std.isOfType(x, MessageEvent)) {
				var ev:MessageEvent = cast x;
				if (ev.script != null) return ev.script;
				var p = proto("MessageEvent");
				if (p != null) {
					var o = Events.object(ev, p);
					ev.script = o;
					return o;
				}
				var o = Events.object(ev, proto("Event"));
				o.setOwn("data", ev.data, Attr.READONLY);
				o.setOwn("origin", ev.origin, Attr.READONLY);
				o.setOwn("lastEventId", ev.lastEventId, Attr.READONLY);
				o.setOwn("source", ev.source, Attr.READONLY);
				o.setOwn("ports", ev.getJsPorts(), Attr.READONLY);
				ev.script = o;
				return o;
			}
			if (Std.isOfType(x, ServiceWorkerObj)) return wrapWorker(cast x);
			if (Std.isOfType(x, ServiceWorkerRegistrationObj)) return wrapReg(cast x);
			if (Std.isOfType(x, ServiceWorkerContainerObj)) return (cast x : ServiceWorkerContainerObj).jsObj;
			if (Std.isOfType(x, ServiceWorkerScope)) return (cast x : ServiceWorkerScope).globalObj;
			return null;
		});

		container = new ServiceWorkerContainerObj();
		container.jsObj = new JsDom(contProto, container);
		attr(proto("Navigator"), "serviceWorker", t -> {
			self(t, Navigator);
			return container.jsObj;
		});

		// Wire in-page fetch() interception cleanly without hard-coupling Fetches.hx.
		Fetches.intercept = interceptFetch;
	}

	// ---- Registration & Lifecycle ----

	static function registerWorker(rawScriptUrl:String, rawOpts:Dynamic):JsPromise {
		var docUrl = currentDocumentUrl();
		var scriptUrl = resolveUrl(rawScriptUrl, docUrl);
		if (scriptUrl == null)
			return rejected(Builtins.makeError("TypeError", "Failed to execute 'register' on 'ServiceWorkerContainer': Invalid script URL '" + rawScriptUrl + "'"));

		var d = dict(rawOpts);
		var rawScope = d != null ? member(d, "scope") : undef();
		var scopeUrl:Null<String> = if (!absent(rawScope) && rawScope != null) {
			resolveUrl(str(rawScope), docUrl);
		} else {
			defaultScopeFor(scriptUrl);
		};
		if (scopeUrl == null)
			return rejected(Builtins.makeError("TypeError", "Failed to execute 'register' on 'ServiceWorkerContainer': Invalid scope URL"));

		var rawType = d != null ? member(d, "type") : undef();
		var scriptType = absent(rawType) ? "classic" : str(rawType);
		if (scriptType != "classic" && scriptType != "module")
			return rejected(Builtins.makeError("TypeError", "Failed to execute 'register' on 'ServiceWorkerContainer': Invalid worker type '" + scriptType + "'"));

		// (worker-src: the script's fetch blocked, a network error)
		if (Csps.blocks("serviceworker", scriptUrl))
			return rejected(Builtins.makeError("TypeError", "Failed to register a ServiceWorker: the script's fetch was blocked by the Content Security Policy."));

		var rawUpdateVia = d != null ? member(d, "updateViaCache") : undef();
		var updateViaCache = absent(rawUpdateVia) ? "imports" : str(rawUpdateVia);

		// Same-origin check when document has an HTTP(S) origin.
		var docOrigin = originOf(docUrl);
		var scriptOrigin = originOf(scriptUrl);
		var scopeOrigin = originOf(scopeUrl);
		if (docOrigin != "null" && (scriptOrigin != docOrigin || scopeOrigin != docOrigin)) {
			return rejected(wrap(new DOMException(
				"Failed to register a ServiceWorker: The origin of the provided scriptURL/scope does not match the current origin.",
				"SecurityError"
			)));
		}

		var reg = registrations.get(scopeUrl);
		if (reg == null || reg.unregistered) {
			reg = new ServiceWorkerRegistrationObj(scopeUrl, updateViaCache);
			registrations.set(scopeUrl, reg);
			if (registrationOrder.indexOf(scopeUrl) < 0) registrationOrder.push(scopeUrl);
		}
		reg.scriptURL = scriptUrl;
		reg.scriptType = scriptType;

		var out = new JsPromise(Promises.PromiseProto);
		runRegistrationUpdate(reg, scriptUrl, scriptType, out, false);
		return out;
	}

	static function runRegistrationUpdate(reg:ServiceWorkerRegistrationObj, scriptUrl:String, scriptType:String, out:JsPromise, isExplicitUpdate:Bool):Void {
		loadScriptAsync(scriptUrl, (src, err) -> {
			if (err != null || src == null) {
				Promises.reject(out, Builtins.makeError("TypeError", err ?? ("Failed to fetch ServiceWorker script: " + scriptUrl)));
				return;
			}
			if (reg.unregistered) {
				Promises.resolve(out, wrapReg(reg));
				return;
			}
			// If explicit update and script bytes are identical to active worker, nothing to install.
			if (isExplicitUpdate && reg.active != null && reg.active.scriptURL == scriptUrl && reg.active.sourceHash == src) {
				Promises.resolve(out, wrapReg(reg));
				return;
			}

			var sw = new ServiceWorkerObj(scriptUrl, scriptType, reg);
			sw.sourceHash = src;
			initWorkerScope(sw);

			// Evaluate the service worker script inside its isolated realm.
			var evalPromise:Null<Dynamic> = null;
			if (realmHost != null && sw.scope != null && sw.scope.realm != null) {
				try {
					activeWorkerDepth++;
					try {
						evalPromise = realmHost.evalScript(sw.scope.realm, src, scriptUrl, scriptType == "module", loadScriptSync);
					} catch (e:Dynamic) {
						activeWorkerDepth--;
						sw.state = "redundant";
						Promises.reject(out, e);
						return;
					}
					activeWorkerDepth--;
				} catch (e:Dynamic) {
					sw.state = "redundant";
					Promises.reject(out, e);
					return;
				}
			}

			var beginInstall = () -> {
				if (reg.unregistered) {
					Promises.resolve(out, wrapReg(reg));
					return;
				}
				reg.installing = sw;
				sw.setState("installing");
				var uf = new Event("updatefound");
				uf.isTrusted = true;
				reg.dispatch(uf);

				Promises.resolve(out, wrapReg(reg));

				// Run install lifecycle asynchronously via microtask.
				Promises.enqueue(() -> {
					if (reg.unregistered || sw.state == "redundant") return;
					var installEv = new ExtendableEventObj("install");
					installEv.isTrusted = true;
					installEv.script = Events.object(installEv, proto("ExtendableEvent"));
					var threw = false;
					inWorkerRealm(sw, () -> {
						try {
							sw.scope.dispatch(installEv);
						} catch (_:Dynamic) {
							threw = true;
						}
					});
					if (threw) {
						if (reg.installing == sw) reg.installing = null;
						sw.setState("redundant");
						return;
					}
					awaitAll(installEv.waitUntilPromises, () -> {
						if (reg.unregistered || sw.state == "redundant") return;
						if (reg.installing == sw) reg.installing = null;
						reg.waiting = sw;
						sw.setState("installed");
						if (reg.active == null || sw.skipWaitingCalled) {
							activateWorker(reg, sw);
						}
					}, _ -> {
						if (reg.installing == sw) reg.installing = null;
						sw.setState("redundant");
					});
				});
			};

			if (evalPromise != null) {
				Promises.observe(Promises.resolved(evalPromise), _ -> beginInstall(), e -> {
					sw.state = "redundant";
					Promises.reject(out, e);
				});
			} else {
				beginInstall();
			}
		});
	}

	static function activateWorker(reg:ServiceWorkerRegistrationObj, sw:ServiceWorkerObj):Void {
		if (reg.unregistered || sw.state == "redundant") return;
		var prev = reg.active;
		if (prev != null && prev != sw) {
			prev.setState("redundant");
			if (container != null && container.controller == prev) {
				container.controller = null;
			}
		}
		if (reg.waiting == sw) reg.waiting = null;
		reg.active = sw;
		sw.setState("activating");

		var actEv = new ExtendableEventObj("activate");
		actEv.isTrusted = true;
		actEv.script = Events.object(actEv, proto("ExtendableEvent"));
		inWorkerRealm(sw, () -> {
			try {
				sw.scope.dispatch(actEv);
			} catch (_:Dynamic) {}
		});

		var finishActivate = () -> {
			if (reg.unregistered || sw.state == "redundant") return;
			sw.setState("activated");
			resolvePendingReady(reg);
		};

		awaitAll(actEv.waitUntilPromises, finishActivate, _ -> finishActivate());
	}

	static function resolvePendingReady(reg:ServiceWorkerRegistrationObj):Void {
		if (container == null || reg.unregistered || reg.active == null) return;
		var docUrl = currentDocumentUrl();
		if (!scopeMatches(reg.scope, docUrl)) return;
		if (container.pendingReady.length == 0) return;
		var pending = container.pendingReady.copy();
		container.pendingReady.resize(0);
		var jsReg = wrapReg(reg);
		for (p in pending) Promises.resolve(p, jsReg);
	}

	// ---- Fetch Interception (In-Page & Host) ----

	public static function matchRegistration(url:String):Null<ServiceWorkerRegistrationObj> {
		var normalized = stripFragment(url);
		var best:Null<ServiceWorkerRegistrationObj> = null;
		var bestLen = -1;
		for (scope in registrationOrder) {
			var reg = registrations.get(scope);
			if (reg == null || reg.unregistered) continue;
			if (scopeMatches(reg.scope, normalized) && reg.scope.length > bestLen) {
				best = reg;
				bestLen = reg.scope.length;
			}
		}
		return best;
	}

	public static function matchActiveRegistration(url:String):Null<ServiceWorkerRegistrationObj> {
		var normalized = stripFragment(url);
		var best:Null<ServiceWorkerRegistrationObj> = null;
		var bestLen = -1;
		for (scope in registrationOrder) {
			var reg = registrations.get(scope);
			if (reg == null || reg.unregistered || reg.active == null) continue;
			if (reg.active.state != "activated" && reg.active.state != "activating") continue;
			if (scopeMatches(reg.scope, normalized) && reg.scope.length > bestLen) {
				best = reg;
				bestLen = reg.scope.length;
			}
		}
		return best;
	}

	public static function isInWorkerRealm():Bool {
		if (activeWorkerDepth > 0) return true;
		if (realmHost != null) {
			var g = realmHost.currentGlobal();
			if (g != null && Std.isOfType(g, JsDom) && Std.isOfType((cast g : JsDom).target, ServiceWorkerScope)) return true;
		}
		return false;
	}

	// Dispatches a FetchEvent to `sw` for `req`. Returns a JsPromise resolving to a
	// wrapped Response if the worker called `event.respondWith(...)`, or null to fall
	// through to the network.
	public static function dispatchFetchEvent(sw:ServiceWorkerObj, req:Request, ?clientId:String):Null<JsPromise> {
		if (sw == null || sw.scope == null || sw.state == "redundant") return null;
		var ev = new FetchEventObj("fetch", req, clientId ?? currentClientId, "");
		ev.isTrusted = true;
		ev.script = Events.object(ev, proto("FetchEvent"));
		inWorkerRealm(sw, () -> {
			try {
				sw.scope.dispatch(ev);
			} catch (_:Dynamic) {}
		});
		if (!ev.respondWithEntered || ev.responsePromise == null) return null;

		var out = new JsPromise(Promises.PromiseProto);
		Promises.observe(ev.responsePromise, val -> {
			if (!Std.isOfType(val, JsDom) || !Std.isOfType((val : JsDom).target, Response)) {
				Promises.reject(out, Builtins.makeError("TypeError", "FetchEvent.respondWith received a non-Response value"));
				return;
			}
			Promises.resolve(out, val);
		}, err -> {
			Promises.reject(out, err);
		});
		return out;
	}

	// Hook called by Fetches.hx for in-page fetch().
	static function interceptFetch(req:Request):Null<Dynamic> {
		// Fetches initiated by a ServiceWorker itself bypass ServiceWorker interception.
		if (isInWorkerRealm()) return null;
		if (container == null || container.controller == null) return null;
		var sw = container.controller;
		if (sw.state != "activated" && sw.state != "activating") return null;
		return dispatchFetchEvent(sw, req, currentClientId);
	}

	// ---- Isolated ServiceWorkerGlobalScope Realm ----

	static function initWorkerScope(sw:ServiceWorkerObj):Void {
		var scope = new ServiceWorkerScope(sw);
		sw.scope = scope;
		var g = new JsDom(proto("ServiceWorkerGlobalScope"), scope);
		scope.globalObj = g;
		scope.locationObj = new JsDom(proto("ServiceWorkerLocation"), new SwLocationData(sw.scriptURL));
		scope.clientsObj = new JsDom(proto("Clients"), new ServiceWorkerClientsObj(sw));

		for (k => v in Builtins.globals) {
			if (isWindowOnlyGlobal(k)) continue;
			g.setOwn(k, v, Attr.HIDDEN);
		}
		g.setOwn("undefined", undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("NaN", Math.NaN, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("Infinity", Math.POSITIVE_INFINITY, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		g.setOwn("globalThis", g, Attr.HIDDEN);
		g.setOwn("self", g, Attr.HIDDEN);
		g.setOwn("caches", CacheStorage.getGlobalObject(), Attr.HIDDEN);
		g.setOwn("registration", wrapReg(sw.registration), Attr.HIDDEN);
		g.setOwn("serviceWorker", wrapWorker(sw), Attr.HIDDEN);
		g.setOwn("clients", scope.clientsObj, Attr.HIDDEN);
		g.setOwn("location", scope.locationObj, Attr.HIDDEN);

		if (realmHost != null) {
			scope.realm = realmHost.createRealm(g);
		}
	}

	static function inWorkerRealm(sw:ServiceWorkerObj, fn:Void->Void):Void {
		if (sw.scope == null) return;
		activeWorkerDepth++;
		try {
			if (realmHost != null && sw.scope.realm != null) {
				realmHost.withRealm(sw.scope.realm, fn);
			} else {
				fn();
			}
		} catch (e:Dynamic) {
			activeWorkerDepth--;
			throw e;
		}
		activeWorkerDepth--;
	}

	static function isWindowOnlyGlobal(name:String):Bool {
		return switch name {
			case "window", "document", "parent", "top", "frames", "frameElement", "opener",
				"localStorage", "sessionStorage", "alert", "confirm", "prompt",
				"innerWidth", "innerHeight", "devicePixelRatio", "matchMedia",
				"getComputedStyle", "getSelection", "requestAnimationFrame", "cancelAnimationFrame",
				"navigator":
				true;
			case _: false;
		}
	}

	// ---- Helpers ----

	static function hasMessageListener(c:ServiceWorkerContainerObj):Bool {
		if (c.listeners == null) return false;
		for (l in c.listeners) if (!l.removed && l.type == "message") return true;
		return false;
	}

	static function deliverClientMessage(c:ServiceWorkerContainerObj, ev:MessageEvent):Void {
		if (c.messagesStarted || hasMessageListener(c)) {
			c.dispatch(ev);
		} else {
			c.queuedMessages.push(ev);
		}
	}

	static function startClientMessages(c:ServiceWorkerContainerObj):Void {
		if (c.messagesStarted) return;
		c.messagesStarted = true;
		if (c.queuedMessages.length == 0) return;
		var pending = c.queuedMessages.copy();
		c.queuedMessages.resize(0);
		Promises.enqueue(() -> {
			for (ev in pending) c.dispatch(ev);
		});
	}

	static function awaitAll(items:Array<Dynamic>, onOk:Void->Void, onFail:Dynamic->Void):Void {
		if (items.length == 0) {
			onOk();
			return;
		}
		var remaining = items.length;
		var failed = false;
		for (item in items) {
			var p = Promises.resolved(item);
			Promises.observe(p, _ -> {
				if (failed) return;
				if (--remaining == 0) onOk();
			}, err -> {
				if (failed) return;
				failed = true;
				onFail(err);
			});
		}
	}

	static function scopeOf(t:Dynamic):ServiceWorkerScope {
		if (same(t, undef()) || t == null) {
			if (realmHost != null) {
				var g = realmHost.currentGlobal();
				if (g != null && Std.isOfType(g, JsDom) && Std.isOfType((cast g : JsDom).target, ServiceWorkerScope))
					return cast (cast g : JsDom).target;
			}
		}
		return self(t, ServiceWorkerScope);
	}

	static function wrapMessageEvent(ev:MessageEvent):JsObject {
		if (ev.script != null) return ev.script;
		var p = proto("MessageEvent");
		if (p != null) {
			var o = Events.object(ev, p);
			ev.script = o;
			return o;
		}
		var o = Events.object(ev, proto("Event"));
		o.setOwn("data", ev.data, Attr.READONLY);
		o.setOwn("origin", ev.origin, Attr.READONLY);
		o.setOwn("lastEventId", ev.lastEventId, Attr.READONLY);
		o.setOwn("source", ev.source, Attr.READONLY);
		o.setOwn("ports", ev.getJsPorts(), Attr.READONLY);
		ev.script = o;
		return o;
	}

	static function wrapWorker(sw:Null<ServiceWorkerObj>):Dynamic {
		if (sw == null) return null;
		if (sw.jsObj == null) sw.jsObj = new JsDom(proto("ServiceWorker"), sw);
		return sw.jsObj;
	}

	static function wrapReg(reg:Null<ServiceWorkerRegistrationObj>):Dynamic {
		if (reg == null) return null;
		if (reg.jsObj == null) reg.jsObj = new JsDom(proto("ServiceWorkerRegistration"), reg);
		return reg.jsObj;
	}

	static function extractTransfer(opt:Dynamic):Null<Array<Dynamic>> {
		if (opt == null || absent(opt)) return null;
		if (Std.isOfType(opt, JsArray)) return toList(opt);
		if (isObject(opt)) {
			var t = getNamed(opt, "transfer");
			if (t != null && !absent(t)) return toList(t);
		}
		return null;
	}

	static function currentDocumentUrl():String {
		if (Globals.realmBaseUrl != null) {
			var u = Globals.realmBaseUrl();
			if (u != null && u != "") return u;
		}
		if (Dom.document != null && Dom.document.url != null && Dom.document.url != "") return Dom.document.url;
		return "about:blank";
	}

	static function resolveUrl(raw:String, base:String):Null<String> {
		var baseParsed = base != null && base != "" && base != "about:blank" ? Url.parse(base) : null;
		var parsed = Url.parse(raw, baseParsed);
		return parsed != null ? parsed.href(true) : null;
	}

	static function defaultScopeFor(scriptUrl:String):String {
		var clean = stripFragment(scriptUrl);
		var q = clean.indexOf("?");
		if (q >= 0) clean = clean.substr(0, q);
		var slash = clean.lastIndexOf("/");
		return slash >= 0 ? clean.substr(0, slash + 1) : clean + "/";
	}

	static function stripFragment(url:String):String {
		var h = url.indexOf("#");
		return h >= 0 ? url.substr(0, h) : url;
	}

	public static function scopeMatches(scope:String, url:String):Bool {
		if (scope == null || url == null) return false;
		return StringTools.startsWith(stripFragment(url), stripFragment(scope));
	}

	public static function originOf(url:String):String {
		if (url == null || url == "" || StringTools.startsWith(url, "about:") || StringTools.startsWith(url, "data:"))
			return "null";
		var parsed = Url.parse(url);
		if (parsed == null || (parsed.scheme != "http" && parsed.scheme != "https")) return "null";
		var host = parsed.host ?? "";
		var port = parsed.port != null ? ":" + Std.string(parsed.port) : "";
		return parsed.scheme + "://" + host + port;
	}

	static function isSecureUrl(url:String):Bool {
		var parsed = Url.parse(url);
		if (parsed == null) return false;
		if (parsed.scheme == "https") return true;
		var h = parsed.host != null ? parsed.host.toLowerCase() : "";
		return h == "localhost" || h == "127.0.0.1" || h == "[::1]" || StringTools.endsWith(h, ".localhost");
	}

	static function loadScriptSync(url:String):Null<String> {
		if (fetch != null) {
			var s = fetch(url);
			if (s != null) return s;
		}
		if (StringTools.startsWith(url, "blob:")) {
			var blob = ObjectUrl.resolve(url);
			if (blob != null) return new TextDecoder().decode(blob.data);
		}
		return null;
	}

	static function loadScriptAsync(url:String, done:(Null<String>, Null<String>) -> Void):Void {
		var local = loadScriptSync(url);
		if (local != null) {
			done(local, null);
			return;
		}
		try {
			var req = new Request(url);
			var task = Fetch.fetchRequest(req);
			task.onCompletion((res, err) -> {
				if (err != null || res == null) {
					done(null, err != null ? err.message : "Failed to fetch ServiceWorker script");
					return;
				}
				if (!res.ok) {
					done(null, "ServiceWorker script HTTP status " + res.status);
					return;
				}
				try {
					var text = Request.decodeUtf8(res.consumeBytes());
					done(text, null);
				} catch (e:Exception) {
					done(null, e.message);
				}
			});
		} catch (e:Exception) {
			done(null, e.message);
		}
	}

	static function rejected(err:Dynamic):JsPromise {
		var p = new JsPromise(Promises.PromiseProto);
		Promises.reject(p, err);
		return p;
	}
}
