package helder.js.dom;

import haxe.Exception;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.net.EventParser;
import helder.web.net.HttpStream;

// A script's EventSource: one task that connects, reads events until the
// stream ends, waits and connects again, until closed or refused.
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class Source extends EventTarget {
	public static inline var CONNECTING = 0;
	public static inline var OPEN = 1;
	public static inline var CLOSED = 2;

	static inline var REDIRECTS = 20;
	static final live:Array<Source> = [];

	public final url:Url;
	public final credentials:Bool;
	public var state(default, null) = CONNECTING;

	final scope = Dom.scope();
	final origin:String;
	final task:Task<Void>;
	var lastId = "";
	var retry = 3000;

	public function new(url:Url, credentials:Bool, origin:String, refused = false) {
		super();
		this.url = url;
		this.credentials = credentials;
		this.origin = origin;
		live.push(this);
		task = Async.launch(_ -> {
			while (state != CLOSED) {
				// (a connection lost, or none made: tried again)
				var again = !refused && try connect() catch (_:Exception) true;
				if (state == CLOSED) break;
				state = again ? CONNECTING : CLOSED;
				fire("error");
				if (state != CLOSED) Async.delay(retry / 1000);
			}
		});
		task.onCompletion((_, _) -> live.remove(this));
	}

	public static function unload(scope:EventTarget)
		for (s in live.copy()) if (s.scope == scope) s.close();

	public function close() {
		state = CLOSED;
		task.cancel();
	}

	// one connection, to its end: whether to make another (false: the server's answer is no event stream)
	@:coroutine function connect():Bool {
		var at = url, stream:Null<HttpStream> = null, redirects = 0, tainted = false;
		try {
			while (true) {
				if (at.scheme != "http" && at.scheme != "https") return false;
				var cross = tainted || at.origin() != origin;
				var headers = [["Accept", "text/event-stream"], ["Cache-Control", "no-store"], ["Connection", "close"]];
				if (lastId != "") headers.push(["Last-Event-ID", lastId]);
				if (cross) headers.push(["Origin", origin]);
				stream = HttpStream.get(at, headers);
				if (cross && !shared(stream.headers)) break;
				var to = switch stream.status {
					case 301 | 302 | 303 | 307 | 308: stream.headers.get("location");
					case _: null;
				}
				if (to == null) break;
				stream.close();
				var next = Url.parse(to, at);
				if (next == null || ++redirects > REDIRECTS) return false;
				tainted = cross;
				at = next;
			}
			var type = (stream.headers.get("content-type") ?? "").split(";")[0];
			var refused = stream.status != 200 || StringTools.trim(type).toLowerCase() != "text/event-stream"
				|| (tainted || at.origin() != origin) && !shared(stream.headers);
			if (refused) {
				stream.close();
				return false;
			}
			state = OPEN;
			fire("open");
			var parser = new EventParser(lastId, e -> if (state != CLOSED) event(e, at.origin()), ms -> retry = ms);
			while (state != CLOSED) {
				var b = stream.read();
				if (b == null) break;
				parser.push(b);
				lastId = parser.lastId;
			}
			stream.close();
		} catch (e:Exception) {
			stream?.close();
			throw e;
		}
		return true;
	}

	// (CORS: another origin's server lets this page read it)
	function shared(headers:Map<String, String>):Bool {
		var allowed = headers.get("access-control-allow-origin");
		return credentials ? allowed == origin && headers.get("access-control-allow-credentials") == "true" : allowed == "*" || allowed == origin;
	}

	function event(e:ServerEvent, from:String) {
		var m = Messages.event(e.type, e.data, from, e.id);
		Dom.within(scope, () -> dispatch(m));
	}

	function fire(type:String) {
		var e = new Event(type);
		e.isTrusted = true;
		Dom.within(scope, () -> dispatch(e));
	}
}

// EventSource as a script sees it (HTML 9.2)
class EventSources {
	@:world.links("eventsource")
	public static function setup() {
		Messages.setupEvent();
		Dom.unloads.push(Source.unload);
		var p = iface("EventSource", "EventTarget", 1, (a, nt) -> {
			var text = str(a[0]), base = Fetches.currentBaseUrl();
			var url = Url.parse(text, base == null ? null : Url.parse(base));
			if (url == null) throw new DOMException("Cannot open an EventSource to '" + text + "'. The URL is invalid.", "SyntaxError");
			// (connect-src: blocked, a network error it is futile to try again)
			var refused = Csps.blocks("", url.href());
			var s = new Source(url, memberBool(dict(arg(a, 1)), "withCredentials"), WebSockets.origin(), refused);
			return s.script = new JsDom(protoFor(nt, "EventSource"), s);
		});
		constant(p, "CONNECTING", Source.CONNECTING);
		constant(p, "OPEN", Source.OPEN);
		constant(p, "CLOSED", Source.CLOSED);
		attr(p, "url", t -> self(t, Source).url.href());
		attr(p, "readyState", t -> int(self(t, Source).state));
		attr(p, "withCredentials", t -> self(t, Source).credentials);
		for (type in ["open", "message", "error"]) Events.handler(p, "on" + type, type);
		op(p, "close", 0, (t, _) -> {
			self(t, Source).close();
			return undef();
		});
	}
}
