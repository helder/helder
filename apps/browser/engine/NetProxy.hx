package engine;

import haxe.Exception;
import haxe.coro.IContinuation;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Task;
import helder.core.url.Url;
import helder.web.async.http.Client.Reply;
import helder.web.async.http.Client.RequestOptions;
import helder.web.net.HttpStream;
import helder.web.net.NetHost;
import helder.web.net.WebSocketClient;

typedef ChannelEvent = {ev:String, status:Int, code:Null<Int>, text:String, err:Null<String>, list:Array<Array<String>>, body:Bytes}

// The content process's end of PageNet: every connection a page's scripts
// make, asked of the browser
class NetProxy implements NetHost {
	final page:Void->Int;
	final emit:Dynamic->Void;
	final ask:(msg:Dynamic) -> Task<{reply:Dynamic, body:Null<Bytes>}>;
	final channels = new Map<Int, PageChannel>();
	var nextId = 1;

	public function new(page:Void->Int, emit:Dynamic->Void, ask:(msg:Dynamic) -> Task<{reply:Dynamic, body:Null<Bytes>}>) {
		this.page = page;
		this.emit = emit;
		this.ask = ask;
	}

	public function request(url:String, options:Null<RequestOptions>):Task<Reply> {
		var list = options?.headerList?.copy() ?? [for (k => v in options?.headers ?? new Map<String, String>()) [k, v]];
		if (options?.contentType != null && !Lambda.exists(list, h -> h[0].toLowerCase() == "content-type")) list.push(["Content-Type", options.contentType]);
		var body = options?.body ?? (options?.text != null ? Bytes.ofString(options.text) : null);
		var task = ask({
			t: "http",
			pid: page(),
			url: url,
			method: options?.method ?? "GET",
			list: list,
			body: body == null ? null : Base64.encode(body),
			kind: options?.kind ?? "Other",
			cred: options?.credentials == true
		});
		return Async.launch(_ -> {
			var got = task.await(), r = got.reply;
			if (r.ok != true) throw new Exception(r.err ?? "failed");
			var headers = new Map<String, String>(), list:Array<Array<String>> = r.list;
			for (h in list) {
				var name = h[0].toLowerCase();
				headers.set(name, headers.exists(name) ? headers.get(name) + ", " + h[1] : h[1]);
			}
			return new Reply(r.status, headers, got.body ?? Bytes.alloc(0), r.text ?? "", list, r.url ?? url, false);
		});
	}

	function open(kind:String, url:Url, list:Array<Array<String>>):PageChannel {
		var id = nextId++;
		var c = new PageChannel(msg -> {
			msg.t = "chan";
			msg.cid = id;
			emit(msg);
		}, () -> channels.remove(id));
		channels.set(id, c);
		emit({t: "chan_open", pid: page(), cid: id, kind: kind, url: url.href(), list: list});
		return c;
	}

	public function events(url:Url, headers:Array<Array<String>>):Task<HttpStream> {
		var c = open("events", url, headers);
		return Async.launch(_ -> {
			var e = c.first();
			return (new ProxyStream(c, e.status, [for (h in e.list) h[0].toLowerCase() => h[1]]) : HttpStream);
		});
	}

	public function socket(url:Url, ?options:WebSocketOptions):Task<WebSocketClient> {
		var list = [for (p in options?.protocols ?? []) ["protocol", p]];
		if (options?.origin != null) list.push(["Origin", options.origin]);
		var c = open("socket", url, list);
		return Async.launch(_ -> {
			var e = c.first();
			return (new ProxySocket(c, e.text) : WebSocketClient);
		});
	}

	public function event(cmd:Dynamic, body:Null<Bytes>):Void
		channels.get(cmd.cid)?.push({ev: cmd.ev, status: cmd.status ?? 0, code: cmd.code, text: cmd.text ?? "", err: cmd.err, list: (cmd.list : Null<Array<Array<String>>>) ?? [], body: body ?? Bytes.alloc(0)});
}

private class PageChannel {
	public final send:Dynamic->Void;

	final events:Array<ChannelEvent> = [];
	var waiting:Null<IContinuation<ChannelEvent>> = null;
	final gone:Void->Void;
	var ended = false;

	public function new(send:Dynamic->Void, gone:Void->Void) {
		this.send = send;
		this.gone = gone;
	}

	public function push(e:ChannelEvent):Void {
		var w = waiting;
		waiting = null;
		if (w != null) Async.resumeLater(w, e, null) else events.push(e);
		if (e.ev != "end") return;
		ended = true;
		gone();
	}

	@:coroutine public function next():ChannelEvent {
		var e = events.shift() ?? Async.suspendCancellable(cont -> {
			waiting = cont;
			// (its reader cancelled: the page went, or closed it)
			return _ -> {
				waiting = null;
				drop();
			}
		});
		if (e.err != null) throw new Exception(e.err);
		return e;
	}

	@:coroutine public function first():ChannelEvent {
		var e = next();
		if (e.ev == "end") throw new Exception("closed");
		return e;
	}

	public function drop():Void {
		if (ended) return;
		ended = true;
		send({kind: "drop"});
		gone();
	}
}

private class ProxyStream extends HttpStream {
	final channel:PageChannel;

	public function new(channel:PageChannel, status:Int, headers:Map<String, String>) {
		super(null, status, headers);
		this.channel = channel;
	}

	@:coroutine override public function read():Null<Bytes> {
		var e = channel.next();
		return e.ev == "end" ? null : e.body;
	}

	override public function close():Void
		channel.drop();
}

private class ProxySocket extends WebSocketClient {
	final channel:PageChannel;

	public function new(channel:PageChannel, protocol:String) {
		super(null, protocol);
		this.channel = channel;
	}

	@:coroutine override public function receive():Null<WebSocketMessage> {
		var e = channel.next();
		switch e.ev {
			case "text":
				return Text(e.body.toString());
			case "data":
				return Binary(e.body);
			case _:
				code = e.code ?? 1005;
				reason = e.text;
				return null;
		}
	}

	@:coroutine override public function send(m:WebSocketMessage):Void
		switch m {
			case Text(s): channel.send({kind: "text", body: Base64.encode(Bytes.ofString(s))});
			case Binary(b): channel.send({kind: "data", body: Base64.encode(b)});
		}

	@:coroutine override public function close(?code:Int, reason = ""):Void {
		if (closing) return;
		closing = true;
		channel.send({kind: "close", code: code, reason: reason});
	}
}
