package helder.js.dom;

import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a MessageEvent's: its data, structured-cloned)
class MessageEvent extends Event {
	public final data:Dynamic;
	public final origin:String;
	public final lastEventId:String;

	public function new(type:String, data:Dynamic, ?init:helder.engine.dom.Event.EventInit, origin = "", lastEventId = "") {
		super(type, init);
		this.data = data;
		this.origin = origin;
		this.lastEventId = lastEventId;
	}
}

// (a MessagePort's: the port it is entangled with, its port message queue,
// held until start() or onmessage enables it)
class Port extends EventTarget {
	public var other:Null<Port> = null;
	public var enabled = false;
	public final held:Array<Dynamic> = [];
	// (optional delivery hook: Worker routes port messages to its Worker / WorkerGlobalScope target)
	public var onDeliver:Null<MessageEvent->Void> = null;

	public function new()
		super();
}

// MessageChannel, MessagePort and MessageEvent as a script sees them (HTML
// 9.4): two entangled ports, a message posted on one structured-cloned and
// delivered at the other as a task of its own (setImmediate's, the loop's
// or a screen's), held in its queue until that port is started; close()
// disentangles both.
@:access(helder.js.Builtins)
@:access(helder.js.Globals)
@:access(helder.engine.dom.Event)
class Messages {
	public static function setup() {
		var mp = iface("MessagePort", "EventTarget");
		inline function port(t:Dynamic):Port
			return self(t, Port);
		op(mp, "postMessage", 1, (t, a) -> {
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
			return new JsDom(protoFor(nt, "MessageChannel"), c);
		});
		attr(mc, "port1", t -> wrap(self(t, Channel).port1));
		attr(mc, "port2", t -> wrap(self(t, Channel).port2));

		var me = iface("MessageEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var data = member(d, "data");
			var e = new MessageEvent(str(a[0]), absent(data) ? null : data, {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable")},
				absent(member(d, "origin")) ? "" : str(member(d, "origin")), absent(member(d, "lastEventId")) ? "" : str(member(d, "lastEventId")));
			var o = Events.object(e, protoFor(nt, "MessageEvent"));
			e.script = o;
			return o;
		});
		attr(me, "data", t -> self(t, MessageEvent).data);
		attr(me, "origin", t -> self(t, MessageEvent).origin);
		attr(me, "lastEventId", t -> self(t, MessageEvent).lastEventId);
		attr(me, "source", t -> null);
		attr(me, "ports", t -> array([]));

		Dom.register((x:Dynamic) -> if (Std.isOfType(x, Port)) {
			var p:Port = x;
			p.script ?? (p.script = new JsDom(proto("MessagePort"), p));
		} else null);
	}

	// Parse postMessage's second argument: a sequence of transferables, or { transfer: [...] }.
	public static function parseTransfer(opt:Dynamic):Null<Array<Dynamic>> {
		if (opt == null || absent(opt)) return null;
		if (!isObject(opt)) return error("TypeError", "The provided value is not an object.");
		if (Std.isOfType(opt, JsArray) || has(opt, Symbols.iterator)) return sequence(opt);
		var t = member(opt, "transfer");
		if (t == null || absent(t)) return null;
		return sequence(t);
	}

	// Structured-clone `value` (with optional transfer list/options) and queue it on `p`'s entangled port.
	public static function post(p:Port, value:Dynamic, ?transferOpt:Dynamic) {
		var data = Globals.cloneWithTransfer(value, parseTransfer(transferOpt));
		var to = p.other;
		if (to != null) {
			to.held.push(data);
			if (to.enabled) deliver(to);
		}
	}

	public static function start(p:Port) {
		if (p.enabled) return;
		p.enabled = true;
		for (_ in 0...p.held.length) deliver(p);
	}

	public static function close(p:Port) {
		if (p.other != null) p.other.other = null;
		p.other = null;
	}

	// (a task for a message held: the first one's, in order)
	public static function deliver(p:Port) {
		var timer = Builtins.globals.get("setImmediate");
		call(timer, undef(), [Builtins.native("", 0, (_, _, _) -> {
			if (p.held.length == 0) return undef();
			var data = p.held.shift();
			var e = new MessageEvent("message", data);
			e.isTrusted = true;
			e.script = Events.object(e, proto("MessageEvent"));
			if (p.onDeliver != null) p.onDeliver(e) else @:privateAccess p.dispatch(e);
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
