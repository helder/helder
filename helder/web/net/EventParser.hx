package helder.web.net;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.web.encoding.TextDecoder;

typedef ServerEvent = {
	final type:String;
	final data:String;
	final id:String;
}

// A text/event-stream read as it comes (HTML 9.2.6): lines ended by LF, CR
// or CRLF, wherever the chunks are cut; an event at each blank line. One
// parser a connection, each given the last one's id.
class EventParser {
	// the last event ID, sent when reconnecting
	public var lastId(default, null):String;

	final onEvent:ServerEvent->Void;
	final onRetry:Int->Void;
	final decoder = new TextDecoder("utf-8", {ignoreBOM: true});
	var line = new BytesBuffer();
	var first = true;
	// (a CR ended the last line: an LF right after it is the same break)
	var cr = false;
	var id:String;
	var type = "";
	var data:Array<String> = [];

	public function new(lastId:String, onEvent:ServerEvent->Void, onRetry:Int->Void) {
		this.lastId = id = lastId;
		this.onEvent = onEvent;
		this.onRetry = onRetry;
	}

	public function push(b:Bytes):Void {
		var from = 0;
		for (i in 0...b.length) {
			var c = b.get(i);
			if (c != 10 && c != 13) {
				cr = false;
				continue;
			}
			if (c == 10 && cr) {
				cr = false;
				from = i + 1;
				continue;
			}
			cr = c == 13;
			line.addBytes(b, from, i - from);
			from = i + 1;
			var text = decoder.decode(line.getBytes());
			line = new BytesBuffer();
			if (first && text.charCodeAt(0) == 0xFEFF) text = text.substr(1);
			first = false;
			take(text);
		}
		line.addBytes(b, from, b.length - from);
	}

	function take(text:String) {
		if (text == "") return dispatch();
		var colon = text.indexOf(":");
		if (colon == 0) return;
		var field = colon < 0 ? text : text.substr(0, colon);
		var value = colon < 0 ? "" : text.substr(text.charAt(colon + 1) == " " ? colon + 2 : colon + 1);
		switch field {
			case "event": type = value;
			case "data": data.push(value);
			case "id": if (value.indexOf(String.fromCharCode(0)) < 0) id = value;
			case "retry": if (~/^[0-9]{1,9}$/.match(value)) onRetry(Std.parseInt(value));
			case _:
		}
	}

	function dispatch() {
		lastId = id;
		var event:ServerEvent = {type: type == "" ? "message" : type, data: data.join("\n"), id: id};
		var empty = data.length == 0;
		type = "";
		data = [];
		if (!empty) onEvent(event);
	}
}
