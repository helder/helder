package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.Window;
import helder.js.Builtins;
import helder.js.Globals;
import helder.js.Lib.*;
import helder.js.Objects;
import helder.js.Strings;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.file.Blob;
import helder.web.file.File;

typedef PortMessage = {
	var data:Dynamic;
	var ports:Array<Dynamic>;
}

@:structInit
class OwnerContext {
	public var runInRealm:Null<(Void -> Void) -> Void>;
	public var isClosed:() -> Bool;
	public var origin:() -> String;
}

// (a MessageEvent's: its data, origin, lastEventId, source, and frozen ports list)
class MessageEvent extends Event {
	public var data:Dynamic;
	public var origin:String;
	public var lastEventId:String;
	public var source:Dynamic;
	public var ports:Array<Dynamic>;
	@:noCompletion public var jsPorts:Null<JsArray> = null;

	public function new(type:String, data:Dynamic, ?init:helder.engine.dom.Event.EventInit, origin = "", lastEventId = "", ?source:Dynamic,
			?ports:Array<Dynamic>) {
		super(type, init);
		this.data = data;
		this.origin = origin;
		this.lastEventId = lastEventId;
		this.source = source;
		this.ports = ports ?? [];
	}

	public function getJsPorts():JsArray {
		if (jsPorts == null) {
			var a:JsArray = cast array(ports);
			var items = a.items;
			a.items = [];
			for (i in 0...items.length) a.setOwn(Std.string(i), items[i], Attr.LOCKED | Attr.READONLY);
			a.lockLength();
			a.extensible = false;
			jsPorts = a;
		}
		return jsPorts;
	}
}

// (a MessagePort's: the port it is entangled with, its port message queue,
// held until start() or onmessage enables it)
class Port extends EventTarget {
	public var other:Null<Port> = null;
	public var enabled = false;
	public var closed = false;
	public var neutered = false;
	public final held:Array<PortMessage> = [];
	// (optional delivery hook: Worker routes port messages to its Worker / WorkerGlobalScope target)
	public var onDeliver:Null<MessageEvent->Void> = null;
	public var runInRealm:Null<(Void -> Void) -> Void> = null;
	public var isOwnerClosed:Null<() -> Bool> = null;

	public function new()
		super();
}

// BroadcastChannel (HTML 9.5): named message bus scoped by origin across realms/workers.
class BroadcastChannelTarget extends EventTarget {
	public final name:String;
	public final origin:String;
	public var closed = false;
	public var runInRealm:Null<(Void -> Void) -> Void> = null;
	public var isOwnerClosed:Null<() -> Bool> = null;

	public function new(name:String, origin:String) {
		super();
		this.name = name;
		this.origin = origin;
	}
}

// MessageChannel, MessagePort, MessageEvent, BroadcastChannel, and window.postMessage
// as a script sees them (HTML 9.4 & 9.5).
@:access(helder.js.Builtins)
@:access(helder.js.Globals)
@:access(helder.js.Objects)
@:access(helder.js.Strings)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class Messages {
	// Optional hook installed by Workers.setup() to report current worker realm/lifecycle/origin.
	public static var currentOwner:Null<() -> Null<OwnerContext>> = null;
	// Extensible hooks for host objects (e.g. Streams transferable objects) to participate in structuredClone/postMessage.
	public static final hostCloneHooks:Array<(Dynamic, haxe.ds.ObjectMap<Dynamic, Dynamic>, Null<haxe.ds.ObjectMap<Dynamic, Dynamic>>) -> Dynamic> = [];
	public static final hostTransferHooks:Array<(Dynamic, haxe.ds.ObjectMap<Dynamic, Dynamic>, Dynamic, Array<Dynamic>) -> Null<() -> Void>> = [];

	static final activeBroadcasts:Array<BroadcastChannelTarget> = [];

	// MessageEvent alone, where no document is (a WebSocket's, an EventSource's)
	public static function setupEvent() {
		if (protos.exists("MessageEvent")) return;
		var me = iface("MessageEvent", "Event", 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'MessageEvent': 1 argument required, but only 0 present.");
			var d = dict(arg(a, 1));
			var data = member(d, "data");
			var rawOrigin = member(d, "origin");
			var rawLastId = member(d, "lastEventId");
			var rawSource = member(d, "source");
			var rawPorts = member(d, "ports");
			var source:Dynamic = null;
			if (!absent(rawSource) && rawSource != null) {
				if (!isValidMessageSource(rawSource))
					return error("TypeError", "Failed to construct 'MessageEvent': Failed to read the 'source' property from 'MessageEventInit': The provided value is not of type '(MessagePort or ServiceWorker or WindowProxy)'.");
				source = rawSource;
			}
			var ports:Array<Dynamic> = [];
			if (!absent(rawPorts)) {
				for (p in sequence(rawPorts)) {
					if (!Std.isOfType(p, JsDom) || !Std.isOfType((cast p : JsDom).target, Port))
						return error("TypeError", "Failed to construct 'MessageEvent': Failed to read the 'ports' property from 'MessageEventInit': element is not of type 'MessagePort'.");
					ports.push(p);
				}
			}
			var e = new MessageEvent(str(a[0]), absent(data) ? null : data, {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed"),
			}, absent(rawOrigin) ? "" : usv(rawOrigin), absent(rawLastId) ? "" : str(rawLastId), source, ports);
			var o = Events.object(e, protoFor(nt, "MessageEvent"));
			e.script = o;
			return o;
		});
		attr(me, "data", t -> self(t, MessageEvent).data);
		attr(me, "origin", t -> self(t, MessageEvent).origin);
		attr(me, "lastEventId", t -> self(t, MessageEvent).lastEventId);
		attr(me, "source", t -> self(t, MessageEvent).source);
		attr(me, "ports", t -> self(t, MessageEvent).getJsPorts());
		op(me, "initMessageEvent", 1, (t, a) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'initMessageEvent' on 'MessageEvent': 1 argument required, but only 0 present.");
			var e = self(t, MessageEvent);
			if (e.dispatching) return undef();
			e.initEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)));
			var dataArg = arg(a, 3);
			e.data = absent(dataArg) ? null : dataArg;
			var origArg = arg(a, 4);
			e.origin = absent(origArg) ? "" : usv(origArg);
			var idArg = arg(a, 5);
			e.lastEventId = absent(idArg) ? "" : str(idArg);
			var srcArg = arg(a, 6);
			e.source = absent(srcArg) ? null : srcArg;
			var portsArg = arg(a, 7);
			if (!absent(portsArg)) {
				var list:Array<Dynamic> = [];
				for (p in sequence(portsArg)) {
					if (!Std.isOfType(p, JsDom) || !Std.isOfType((cast p : JsDom).target, Port))
						return error("TypeError", "Failed to execute 'initMessageEvent' on 'MessageEvent': element is not of type 'MessagePort'.");
					list.push(p);
				}
				e.ports = list;
			} else {
				e.ports = [];
			}
			e.jsPorts = null;
			return undef();
		});
	}

	// a trusted message event, as its interface shows it
	public static function event(type:String, data:Dynamic, origin = "", lastId = "", ?source:Dynamic, ?ports:Array<Dynamic>):MessageEvent {
		var e = new MessageEvent(type, data, null, origin, lastId, source, ports);
		e.isTrusted = true;
		e.script = Events.object(e, proto("MessageEvent"));
		return e;
	}

	public static function setup() {
		// Install DOM structuredClone & transferable hooks on Globals.
		Globals.makeDomError = (name:String, msg:String) -> wrap(new DOMException(msg, name));
		Globals.cloneHost = (v:Dynamic, seen:haxe.ds.ObjectMap<Dynamic, Dynamic>, transferMap:Null<haxe.ds.ObjectMap<Dynamic, Dynamic>>) -> {
			if (v == Builtins.global || v == Dom.global)
				throw wrap(new DOMException("The object could not be cloned.", "DataCloneError"));
			if (helder.js.Urls.isUrlObject(v) || helder.js.UrlPatterns.isUrlPattern(v))
				throw wrap(new DOMException("The object could not be cloned.", "DataCloneError"));
			for (hook in hostCloneHooks) {
				var r = hook(v, seen, transferMap);
				if (!same(r, undef())) return r;
			}
			if (!Std.isOfType(v, JsDom)) return undef();
			var target = (cast v : JsDom).target;
			if (Std.isOfType(target, File)) {
				var f:File = cast target;
				var copy = File.fromFileBytes(f.copyBytes(), f.name, f.type, f.lastModified, false);
				var wrapped = wrap(copy);
				seen.set(v, wrapped);
				return wrapped;
			}
			if (Std.isOfType(target, Blob)) {
				var b:Blob = cast target;
				var copy = Blob.fromBytes(b.copyBytes(), b.type, false);
				var wrapped = wrap(copy);
				seen.set(v, wrapped);
				return wrapped;
			}
			if (Std.isOfType(target, DOMException)) {
				var de:DOMException = cast target;
				var copy = new DOMException(de.message, de.name);
				var wrapped = wrap(copy);
				seen.set(v, wrapped);
				return wrapped;
			}
			var imgCtor = Builtins.globals.get("ImageData");
			if (imgCtor != null && getNamed(v, "constructor") == imgCtor) {
				var w = getNamed(v, "width");
				var h = getNamed(v, "height");
				var d = getNamed(v, "data");
				var u8c = Builtins.globals.get("Uint8ClampedArray");
				if (u8c != null) {
					var copiedData = construct(u8c, [d], u8c);
					var clonedImg = construct(imgCtor, [copiedData, w, h], imgCtor);
					seen.set(v, clonedImg);
					return clonedImg;
				}
			}
			throw wrap(new DOMException("The object could not be cloned.", "DataCloneError"));
		};
		Globals.prepareTransfer = (item:Dynamic, transferMap:haxe.ds.ObjectMap<Dynamic, Dynamic>, sourcePort:Dynamic, portsOut:Array<Dynamic>) -> {
			for (hook in hostTransferHooks) {
				var commit = hook(item, transferMap, sourcePort, portsOut);
				if (commit != null) return commit;
			}
			if (!Std.isOfType(item, JsDom)) return null;
			var target = (cast item : JsDom).target;
			if (!Std.isOfType(target, Port)) return null;
			var p:Port = cast target;
			if (p.neutered || p.closed) throw wrap(new DOMException("Cannot transfer a detached MessagePort.", "DataCloneError"));
			if (sourcePort != null && p == sourcePort)
				throw wrap(new DOMException("Cannot transfer source MessagePort.", "DataCloneError"));
			var newPort = new Port();
			newPort.closed = p.closed;
			var newWrapped = wrap(newPort);
			transferMap.set(item, newWrapped);
			portsOut.push(newWrapped);
			return () -> {
				p.neutered = true;
				for (m in p.held) newPort.held.push(m);
				p.held.resize(0);
				var remote = p.other;
				p.other = null;
				if (remote != null) {
					remote.other = newPort;
					newPort.other = remote;
				}
			};
		};

		var mp = iface("MessagePort", "EventTarget");
		inline function port(t:Dynamic):Port
			return self(t, Port);
		op(mp, "postMessage", 1, (t, a) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'postMessage' on 'MessagePort': 1 argument required, but only 0 present.");
			post(port(t), a[0], arg(a, 1));
			return undef();
		});
		op(mp, "start", 0, (t, _) -> {
			start(port(t));
			return undef();
		});
		op(mp, "close", 0, (t, _) -> {
			close(port(t));
			return undef();
		});
		Events.handler(mp, "onmessageerror", "messageerror");
		// (onmessage set: the port started, as start() does)
		Events.handler(mp, "onmessage", "message");
		var handler:Accessor = mp.getOwn("onmessage");
		var setter = handler.setter;
		mp.setOwn("onmessage", new Accessor(handler.getter, Builtins.native("set onmessage", 1, (t, a, _) -> {
			var r = call(setter, t, a);
			if (isCallable(arg(a, 0))) start(port(t));
			return r;
		})), 0);

		var mc = iface("MessageChannel", null, 0, (_, nt) -> {
			var c = new Channel();
			var owner = currentOwner != null ? currentOwner() : null;
			if (owner != null) {
				c.port1.runInRealm = owner.runInRealm;
				c.port1.isOwnerClosed = owner.isClosed;
				c.port2.runInRealm = owner.runInRealm;
				c.port2.isOwnerClosed = owner.isClosed;
			}
			return new JsDom(protoFor(nt, "MessageChannel"), c);
		});
		attr(mc, "port1", t -> wrap(self(t, Channel).port1));
		attr(mc, "port2", t -> wrap(self(t, Channel).port2));

		setupEvent();

		// BroadcastChannel (HTML 9.5)
		var bc = iface("BroadcastChannel", "EventTarget", 1, (a, nt) -> {
			if (a.length < 1) return error("TypeError", "Failed to construct 'BroadcastChannel': 1 argument required, but only 0 present.");
			var name = str(a[0]);
			var owner = currentOwner != null ? currentOwner() : null;
			var origin = owner != null ? owner.origin() : mainOrigin();
			var ch = new BroadcastChannelTarget(name, origin);
			if (owner != null) {
				ch.runInRealm = owner.runInRealm;
				ch.isOwnerClosed = owner.isClosed;
			}
			activeBroadcasts.push(ch);
			return ch.script = new JsDom(protoFor(nt, "BroadcastChannel"), ch);
		});
		attr(bc, "name", t -> self(t, BroadcastChannelTarget).name);
		op(bc, "postMessage", 1, (t, a) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'postMessage' on 'BroadcastChannel': 1 argument required, but only 0 present.");
			var ch = self(t, BroadcastChannelTarget);
			if (ch.closed) throw wrap(new DOMException("Failed to execute 'postMessage' on 'BroadcastChannel': Channel is closed", "InvalidStateError"));
			// Validate & clone upfront so uncloneable data throws DataCloneError synchronously.
			var cloned = Globals.cloneForMessage(a[0], null, null);
			if (ch.isOwnerClosed != null && ch.isOwnerClosed()) return undef();
			var recipients = [for (other in activeBroadcasts) if (other != ch && !other.closed && other.name == ch.name && other.origin == ch.origin) other];
			var srcOrigin = ch.origin;
			var setImm = Builtins.globals.get("setImmediate");
			for (dest in recipients) {
				if (dest.isOwnerClosed != null && dest.isOwnerClosed()) continue;
				var payload = Globals.cloneForMessage(cloned.value, null, null).value;
				call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
					if (dest.closed) return undef();
					if (dest.isOwnerClosed != null && dest.isOwnerClosed()) return undef();
					var e = new MessageEvent("message", payload, null, srcOrigin, "", null, []);
					e.isTrusted = true;
					e.script = Events.object(e, proto("MessageEvent"));
					if (dest.runInRealm != null) dest.runInRealm(() -> @:privateAccess dest.dispatch(e))
					else @:privateAccess dest.dispatch(e);
					return undef();
				})]);
			}
			return undef();
		});
		op(bc, "close", 0, (t, _) -> {
			var ch = self(t, BroadcastChannelTarget);
			ch.closed = true;
			activeBroadcasts.remove(ch);
			return undef();
		});
		Events.handler(bc, "onmessage", "message");
		Events.handler(bc, "onmessageerror", "messageerror");

		// Window.prototype.postMessage + onmessage / onmessageerror + global postMessage
		if (protos.exists("Window")) {
			var wp = proto("Window");
			if (!wp.hasOwn("onmessage")) Events.handler(wp, "onmessage", "message");
			if (!wp.hasOwn("onmessageerror")) Events.handler(wp, "onmessageerror", "messageerror");
			var winPost = Builtins.native("postMessage", 1, (t, a, _) -> {
				if (a.length < 1) return error("TypeError", "Failed to execute 'postMessage' on 'Window': 1 argument required, but only 0 present.");
				var message = a[0];
				var targetOrigin = "/";
				var transfer:Null<Array<Dynamic>> = null;
				if (a.length == 2) {
					var opt = a[1];
					if (absent(opt) || opt == null) {
						targetOrigin = "/";
					} else if (isObject(opt)) {
						var to = member(opt, "targetOrigin");
						targetOrigin = absent(to) ? "/" : usv(to);
						var tr = member(opt, "transfer");
						if (!absent(tr)) {
							if (tr == null || !isObject(tr) || !(Std.isOfType(tr, JsArray) || has(tr, Symbols.iterator)))
								return error("TypeError", "Failed to execute 'postMessage' on 'Window': Failed to read the 'transfer' property from 'WindowPostMessageOptions': Iterator getter is not callable.");
							transfer = sequence(tr);
						}
					} else {
						targetOrigin = usv(opt);
					}
				} else if (a.length >= 3) {
					targetOrigin = usv(a[1]);
					var rawTr = a[2];
					if (!absent(rawTr)) {
						if (rawTr == null || !isObject(rawTr) || !(Std.isOfType(rawTr, JsArray) || has(rawTr, Symbols.iterator)))
							return error("TypeError", "Failed to execute 'postMessage' on 'Window': parameter 3 is not iterable.");
						transfer = sequence(rawTr);
					}
				}
				var target = absent(t) || t == null ? Dom.view() : t == Dom.global ? Dom.window : self(t, Window);
				var source = Dom.view(), from = originOf(source);
				var wanted:Null<String> = null;
				if (targetOrigin != "*" && targetOrigin != "/") {
					var parsed = Url.parse(targetOrigin);
					if (parsed == null)
						throw wrap(new DOMException("Failed to execute 'postMessage' on 'Window': Invalid target origin '" + targetOrigin + "' in a call to 'postMessage'.",
							"SyntaxError"));
					wanted = parsed.origin();
				}
				var cloned = Globals.cloneForMessage(message, transfer, null);
				// (no script of another origin runs here to hear it: Iframes)
				var frame = Std.isOfType(target, FrameWindow) ? (cast target : FrameWindow) : null;
				if (frame != null && frame.foreign) return undef();
				if (wanted != null && (wanted == "null" || wanted != originOf(target))) return undef();
				var sender = wrap(source);
				call(Builtins.globals.get("setImmediate"), undef(), [Builtins.native("", 0, (_, _, _) -> {
					if (target == null || frame != null && (frame.closed || frame.foreign)) return undef();
					var e = event("message", cloned.value, from, "", sender, cloned.ports);
					Dom.within(target, () -> @:privateAccess target.dispatch(e));
					return undef();
				})]);
				return undef();
			});
			wp.setOwn("postMessage", winPost, 0);
			Builtins.globals.set("postMessage", winPost);
		}

		Dom.register((x:Dynamic) -> if (Std.isOfType(x, Port)) {
			var p:Port = x;
			p.script ?? (p.script = new JsDom(proto("MessagePort"), p));
		} else if (Std.isOfType(x, BroadcastChannelTarget)) {
			var b:BroadcastChannelTarget = x;
			b.script ?? (b.script = new JsDom(proto("BroadcastChannel"), b));
		} else null);

		Builtins.publish();
	}

	static function isValidMessageSource(v:Dynamic):Bool {
		if (v == Dom.global) return true;
		if (!Std.isOfType(v, JsDom)) return false;
		var target = (cast v : JsDom).target;
		return Std.isOfType(target, Port) || Std.isOfType(target, Window);
	}

	static function usv(v:Dynamic):String
		return (Strings.wellFormed(str(v), false) : String);

	// a window's origin: a frame's its parent's, unless it is another's
	public static function originOf(w:Null<Window>):String {
		while (Std.isOfType(w, FrameWindow)) {
			var f:FrameWindow = cast w;
			if (f.foreign) return f.origin;
			w = f.parent;
		}
		return mainOrigin();
	}

	public static function originOfUrl(rawUrl:Null<String>):String {
		if (rawUrl == null || rawUrl == "" || rawUrl == "about:blank") return "null";
		if (StringTools.startsWith(rawUrl, "blob:")) {
			var inner = rawUrl.substr(5);
			var slash = inner.indexOf("/");
			if (slash > 0 && inner.indexOf("://") > 0) {
				var parsed = Url.parse(inner);
				if (parsed != null) return parsed.origin();
			}
			return "null";
		}
		var parsed = Url.parse(rawUrl);
		return parsed != null ? parsed.origin() : "null";
	}

	public static function mainOrigin():String {
		var docUrl = Dom.document != null ? Dom.document.url : null;
		if (docUrl != null && docUrl != "" && docUrl != "about:blank") return originOfUrl(docUrl);
		var g = Builtins.globals.get("globalThis");
		if (g != null) {
			var overrideBase = getNamed(g, "__baseURI");
			if (Std.isOfType(overrideBase, String) && (overrideBase : String) != "") return originOfUrl(cast overrideBase);
			var loc = getNamed(g, "location");
			if (isObject(loc)) {
				var href = getNamed(loc, "href");
				if (Std.isOfType(href, String) && (href : String) != "" && (href : String) != "about:blank") return originOfUrl(cast href);
			}
		}
		return "null";
	}

	// Parse postMessage's second argument: a sequence of transferables, or { transfer: [...] }.
	public static function parseTransfer(opt:Dynamic):Null<Array<Dynamic>> {
		if (opt == null || absent(opt)) return null;
		if (!isObject(opt)) return error("TypeError", "The provided value is not an object.");
		if (Std.isOfType(opt, JsArray) || has(opt, Symbols.iterator)) return sequence(opt);
		var t = member(opt, "transfer");
		if (absent(t)) return null;
		if (t == null || !isObject(t) || !(Std.isOfType(t, JsArray) || has(t, Symbols.iterator)))
			return error("TypeError", "Failed to read the 'transfer' property: value is not iterable.");
		return sequence(t);
	}

	// Structured-clone `value` (with optional transfer list/options) and queue it on `p`'s entangled port.
	public static function post(p:Port, value:Dynamic, ?transferOpt:Dynamic) {
		var transfer = parseTransfer(transferOpt);
		var target = p.other;
		var cloned = Globals.cloneForMessage(value, transfer, p);
		if (p.closed || p.neutered) return;
		if (p.isOwnerClosed != null && p.isOwnerClosed()) return;
		if (target != null && !target.closed && !target.neutered) {
			if (target.isOwnerClosed != null && target.isOwnerClosed()) return;
			target.held.push({data: cloned.value, ports: cloned.ports});
			if (target.enabled) deliver(target);
		}
	}

	public static function start(p:Port) {
		if (p.enabled) return;
		p.enabled = true;
		for (_ in 0...p.held.length) deliver(p);
	}

	public static function close(p:Port) {
		p.closed = true;
		if (p.other != null) p.other.other = null;
		p.other = null;
	}

	// Reassign ownership of any MessagePorts transferred into a realm (e.g. a Worker or main window).
	public static function bindPortsOwner(ports:Array<Dynamic>, runInRealm:Null<(Void -> Void) -> Void>, isOwnerClosed:Null<() -> Bool>):Void {
		for (item in ports) {
			if (Std.isOfType(item, JsDom) && Std.isOfType((cast item : JsDom).target, Port)) {
				var p:Port = cast (cast item : JsDom).target;
				p.runInRealm = runInRealm;
				p.isOwnerClosed = isOwnerClosed;
			}
		}
	}

	// (a task for a message held: the first one's, in order)
	public static function deliver(p:Port) {
		var timer = Builtins.globals.get("setImmediate");
		call(timer, undef(), [Builtins.native("", 0, (_, _, _) -> {
			if (p.closed || p.neutered || p.held.length == 0) return undef();
			if (p.isOwnerClosed != null && p.isOwnerClosed()) return undef();
			var msg = p.held.shift();
			var e = new MessageEvent("message", msg.data, null, "", "", null, msg.ports);
			e.isTrusted = true;
			e.script = Events.object(e, proto("MessageEvent"));
			if (p.onDeliver != null) p.onDeliver(e)
			else if (p.runInRealm != null) p.runInRealm(() -> @:privateAccess p.dispatch(e))
			else @:privateAccess p.dispatch(e);
			return undef();
		})]);
	}
}

// (a MessageChannel's: its two entangled ports)
class Channel {
	public final port1 = new Port();
	public final port2 = new Port();

	public function new() {
		port1.other = port2;
		port2.other = port1;
	}
}
