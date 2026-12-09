package helder.js.dom;

import haxe.Exception;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.file.Blob;
import helder.web.net.WebSocketClient;

class CloseEvent extends Event {
	public final wasClean:Bool;
	public final code:Int;
	public final reason:String;

	public function new(type:String, ?init:helder.engine.dom.Event.EventInit, wasClean = false, code = 0, reason = "") {
		super(type, init);
		this.wasClean = wasClean;
		this.code = code;
		this.reason = reason;
	}
}

// A script's WebSocket: its state and events over helder.web.net's client.
// One task receives for as long as it is open, another sends what is queued.
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class Socket extends EventTarget {
	public static inline var CONNECTING = 0;
	public static inline var OPEN = 1;
	public static inline var CLOSING = 2;
	public static inline var CLOSED = 3;

	// (how long a server has to answer a close)
	static inline var PATIENCE = 10.0;
	static final live:Array<Socket> = [];

	public final url:Url;
	public var state(default, null) = CONNECTING;
	public var protocol(default, null) = "";
	public var buffered(default, null) = 0.0;
	public var binaryType = "blob";

	final scope = Dom.scope();
	final receiving:Task<Void>;
	var client:Null<WebSocketClient> = null;
	final queue:Array<WebSocketMessage> = [];
	var sending = false;
	// (close()'s, sent after what is queued)
	var closing:Null<{code:Null<Int>, reason:String}> = null;
	var patience:Null<Task<Void>> = null;

	public function new(url:Url, options:WebSocketOptions, allowed:Bool) {
		super();
		this.url = url;
		live.push(this);
		receiving = Async.launch(_ -> {
			if (!allowed) throw new Exception("an insecure WebSocket from a secure page");
			client = WebSocketClient.open(url, options);
			protocol = client.protocol;
			state = OPEN;
			fire(new Event("open"), "Event");
			while (true) {
				var m = client.receive();
				if (m == null) break;
				message(m);
			}
		});
		receiving.onCompletion((_, e) -> ended(e != null));
	}

	// what a page or a frame left open when it went
	public static function unload(scope:EventTarget)
		for (s in live.copy()) if (s.scope == scope) {
			live.remove(s);
			s.state = CLOSED;
			s.patience?.cancel();
			s.receiving.cancel();
		}

	public function send(m:WebSocketMessage, size:Int) {
		buffered += size;
		if (state != OPEN) return;
		queue.push(m);
		pump();
	}

	public function close(code:Null<Int>, reason:String) {
		if (state >= CLOSING) return;
		var open = state == OPEN;
		state = CLOSING;
		if (!open) {
			receiving.cancel();
			return;
		}
		closing = {code: code, reason: reason};
		pump();
		patience = Async.launch(_ -> {
			Async.delay(PATIENCE);
			receiving.cancel();
		});
	}

	function pump() {
		if (sending) return;
		sending = true;
		Async.launch(_ -> {
			while (queue.length > 0) {
				var m = queue.shift();
				client.send(m);
				buffered -= size(m);
			}
			if (closing != null) client.close(closing.code, closing.reason);
		}).onCompletion((_, e) -> {
			sending = false;
			// (a failed write: the receiving task sees the connection's end)
			if (e == null && state != CLOSED && queue.length > 0) pump();
		});
	}

	static function size(m:WebSocketMessage):Int
		return switch m {
			case Text(s): Bytes.ofString(s).length;
			case Binary(b): b.length;
		}

	function message(m:WebSocketMessage) {
		if (state != OPEN) return;
		var data:Dynamic = switch m {
			case Text(s): s;
			case Binary(b): binaryType == "blob" ? wrap(Blob.fromBytes(b, "", false)) : toArrayBuffer(b);
		}
		var e = Messages.event("message", data, url.origin());
		Dom.within(scope, () -> dispatch(e));
	}

	function ended(failed:Bool) {
		if (!live.remove(this)) return;
		patience?.cancel();
		state = CLOSED;
		if (failed) fire(new Event("error"), "Event");
		fire(failed ? new CloseEvent("close", null, false, 1006) : new CloseEvent("close", null, true, client.code, client.reason), "CloseEvent");
	}

	function fire(e:Event, type:String) {
		e.isTrusted = true;
		e.script = Events.object(e, proto(type));
		Dom.within(scope, () -> dispatch(e));
	}
}

// WebSocket and CloseEvent as a script sees them (websockets.spec.whatwg.org)
@:access(helder.js.Strings)
class WebSockets {
	static final TOKEN = ~/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/;

	@:world.links("websocket")
	public static function setup() {
		Messages.setupEvent();
		Dom.unloads.push(Socket.unload);
		var ce = iface("CloseEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), code = member(d, "code"), reason = member(d, "reason");
			var e = new CloseEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, memberBool(d, "wasClean"), absent(code) ? 0 : long(code) & 0xFFFF, absent(reason) ? "" : usv(reason));
			return e.script = Events.object(e, protoFor(nt, "CloseEvent"));
		});
		attr(ce, "wasClean", t -> self(t, CloseEvent).wasClean);
		attr(ce, "code", t -> int(self(t, CloseEvent).code));
		attr(ce, "reason", t -> self(t, CloseEvent).reason);

		var p = iface("WebSocket", "EventTarget", 1, (a, nt) -> {
			var s = make(usv(a[0]), arg(a, 1));
			return s.script = new JsDom(protoFor(nt, "WebSocket"), s);
		});
		constant(p, "CONNECTING", Socket.CONNECTING);
		constant(p, "OPEN", Socket.OPEN);
		constant(p, "CLOSING", Socket.CLOSING);
		constant(p, "CLOSED", Socket.CLOSED);
		attr(p, "url", t -> self(t, Socket).url.href());
		attr(p, "readyState", t -> int(self(t, Socket).state));
		attr(p, "bufferedAmount", t -> self(t, Socket).buffered);
		attr(p, "extensions", t -> {
			self(t, Socket);
			return "";
		});
		attr(p, "protocol", t -> self(t, Socket).protocol);
		attr(p, "binaryType", t -> self(t, Socket).binaryType, (t, v) -> {
			var type = str(v);
			if (type == "blob" || type == "arraybuffer") self(t, Socket).binaryType = type;
		});
		for (type in "open message error close".split(" ")) Events.handler(p, "on" + type, type);
		op(p, "send", 1, (t, a) -> {
			var s = self(t, Socket), v = a[0];
			if (s.state == Socket.CONNECTING) throw new DOMException("Still in CONNECTING state.", "InvalidStateError");
			var bytes = Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, Blob) ? (cast (v : JsDom).target : Blob).copyBytes() : TypedArrays.bytesOf(v);
			if (bytes != null) s.send(Binary(bytes.sub(0, bytes.length)), bytes.length) else {
				var text = usv(v);
				s.send(Text(text), Bytes.ofString(text).length);
			}
			return undef();
		});
		op(p, "close", 0, (t, a) -> {
			var s = self(t, Socket), code:Null<Int> = absent(arg(a, 0)) ? null : clamp(num(a[0]));
			var reason = absent(arg(a, 1)) ? "" : usv(a[1]);
			if (code != null && code != 1000 && (code < 3000 || code > 4999))
				throw new DOMException("The close code must be either 1000, or between 3000 and 4999. " + code + " is neither.", "InvalidAccessError");
			if (Bytes.ofString(reason).length > 123) throw new DOMException("The close reason must not be greater than 123 UTF-8 bytes.", "SyntaxError");
			// (a reason needs a code)
			s.close(code == null && reason != "" ? 1000 : code, reason);
			return undef();
		});
	}

	static function make(text:String, given:Dynamic):Socket {
		var base = Fetches.currentBaseUrl(), page = base == null ? null : Url.parse(base), url = Url.parse(text, page);
		if (url == null) throw new DOMException("The URL '" + text + "' is invalid.", "SyntaxError");
		if (url.scheme == "http" || url.scheme == "https") url = Url.parse("ws" + url.href().substr(4));
		if (url.scheme != "ws" && url.scheme != "wss")
			throw new DOMException("The URL's scheme must be either 'http', 'https', 'ws', or 'wss'. '" + url.scheme + "' is not allowed.", "SyntaxError");
		if (url.fragment != null) throw new DOMException("The URL contains a fragment identifier ('" + url.fragment + "').", "SyntaxError");
		var protocols = absent(given) ? [] : isObject(given) ? [for (p in sequence(given)) str(p)] : [str(given)];
		for (i => p in protocols) if (!TOKEN.match(p) || protocols.indexOf(p) != i)
			throw new DOMException("The subprotocol '" + p + "' is invalid or duplicated.", "SyntaxError");
		var local = url.host == "localhost" || url.host == "[::1]" || StringTools.startsWith(url.host, "127.") || StringTools.endsWith(url.host, ".localhost");
		var origin = origin();
		var secure = url.scheme == "wss" || local || !StringTools.startsWith(origin, "https:");
		// (connect-src: blocked, the connection fails as a network error's does)
		return new Socket(url, {protocols: protocols, origin: origin}, secure && !Csps.blocks("", url.href()));
	}

	// the origin of what runs now
	public static function origin():String {
		var owner = Messages.currentOwner == null ? null : Messages.currentOwner();
		return owner == null ? Messages.originOf(Dom.view()) : owner.origin();
	}

	static function usv(v:Dynamic):String
		return (Strings.wellFormed(str(v), false) : String);

	// (WebIDL's [Clamp] unsigned short)
	static function clamp(n:Float):Int
		return Math.isNaN(n) ? 0 : Math.round(Math.min(Math.max(n, 0), 65535));
}
