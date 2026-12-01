package helder.typescript.js.dom;

import helder.dom.ClipboardEvent;
import helder.dom.DataTransfer;
import helder.dom.EventTarget;
import helder.typescript.js.Lib.*;
import helder.typescript.js.Promises;
import helder.typescript.js.Promises.JsPromise;
import helder.typescript.js.Values;
import helder.typescript.js.dom.Bind.*;
import helder.typescript.js.dom.Bind.JsDom;

// (a ClipboardItem's: its representations by type, each a string or a promise of one)
class Item {
	public final types:Array<String>;
	public final values:Array<Dynamic>;

	public function new(types, values) {
		this.types = types;
		this.values = values;
	}
}

// The Clipboard API as a script sees it: navigator.clipboard's readText,
// writeText, read and write (text: the system clipboard's, through the
// document's host, the window; with none, the program's own), ClipboardItem,
// ClipboardEvent and DataTransfer
@:access(helder.typescript.js.Builtins)
class Clipboards {
	// (no window: the program's own clipboard)
	static var own:Null<String> = null;

	public static function setup() {
		var nav = iface("Navigator", null);
		var clip = iface("Clipboard", "EventTarget");
		var clipboard = new JsDom(clip, new EventTarget());
		attr(nav, "clipboard", t -> clipboard);
		attr(nav, "userAgent", t -> "Mozilla/5.0 (helder)");
		attr(nav, "language", t -> "en-US");
		attr(nav, "languages", t -> array(["en-US"]));
		attr(nav, "platform", t -> "");
		attr(nav, "onLine", t -> true);
		Builtins.globals.set("navigator", new JsDom(nav, new Navigator()));

		op(clip, "readText", 0, (t, _) -> {
			var p = made();
			read(text -> Promises.resolve(p, text ?? ""));
			return p;
		});
		op(clip, "writeText", 1, (t, a) -> {
			write(str(a[0]));
			var p = made();
			Promises.resolve(p, undef());
			return p;
		});
		op(clip, "read", 0, (t, _) -> {
			var p = made();
			read(text -> Promises.resolve(p, array(text == null ? [] : [new JsDom(proto("ClipboardItem"), new Item(["text/plain"], [text]))])));
			return p;
		});
		op(clip, "write", 1, (t, a) -> {
			var items = sequence(a[0]);
			var p = made();
			var text:Null<Dynamic> = null;
			for (i in items) {
				var x = of(i, Item, "ClipboardItem");
				var k = x.types.indexOf("text/plain");
				if (k >= 0) text = x.values[k];
			}
			if (text == null) Promises.resolve(p, undef());
			else Promises.observe(Promises.resolved(text), v -> {
				write(isObject(v) && Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, Blob) ? (cast (v : JsDom).target : Blob).text : str(v));
				Promises.resolve(p, undef());
			}, e -> Promises.reject(p, e));
			return p;
		});

		var item = iface("ClipboardItem", null, 1, (a, nt) -> {
			var d = dict(a[0]);
			var types = keys(d);
			return new JsDom(protoFor(nt, "ClipboardItem"), new Item(types, [for (k in types) get(d, k)]));
		});
		attr(item, "types", t -> array(cast self(t, Item).types));
		op(item, "getType", 1, (t, a) -> {
			var x = self(t, Item), type = str(a[0]);
			var k = x.types.indexOf(type);
			var p = made();
			if (k < 0) Promises.reject(p, wrap(new helder.dom.DOMException("The type '" + type + "' was not found", "NotFoundError")));
			else Promises.observe(Promises.resolved(x.values[k]), v -> Promises.resolve(p, new JsDom(proto("Blob"), new Blob(type, str(v)))),
				e -> Promises.reject(p, e));
			return p;
		});

		var blob = iface("Blob", null);
		attr(blob, "type", t -> self(t, Blob).type);
		attr(blob, "size", t -> (haxe.io.Bytes.ofString(self(t, Blob).text).length : Float));
		op(blob, "text", 0, (t, _) -> {
			var p = made();
			Promises.resolve(p, self(t, Blob).text);
			return p;
		});

		var dt = iface("DataTransfer", null, 0, (_, nt) -> new JsDom(protoFor(nt, "DataTransfer"), new DataTransfer()));
		inline function data(t:Dynamic):DataTransfer
			return self(t, DataTransfer);
		attr(dt, "dropEffect", t -> data(t).dropEffect, (t, v) -> data(t).dropEffect = str(v));
		attr(dt, "effectAllowed", t -> data(t).effectAllowed, (t, v) -> data(t).effectAllowed = str(v));
		attr(dt, "types", t -> array(cast data(t).types));
		op(dt, "getData", 1, (t, a) -> data(t).getData(str(a[0])));
		op(dt, "setData", 2, (t, a) -> {
			data(t).setData(str(a[0]), str(a[1]));
			return undef();
		});
		op(dt, "clearData", 0, (t, a) -> {
			data(t).clearData(absent(arg(a, 0)) ? null : str(a[0]));
			return undef();
		});

		var ce = iface("ClipboardEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var c = member(d, "clipboardData");
			var e = new ClipboardEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed"),
				clipboardData: c == null || absent(c) ? null : of(c, DataTransfer, "DataTransfer")
			});
			var o = Events.object(e, protoFor(nt, "ClipboardEvent"));
			e.script = o;
			return o;
		});
		attr(ce, "clipboardData", t -> {
			var d = self(t, ClipboardEvent).clipboardData;
			return d == null ? null : d.script ?? (d.script = new JsDom(proto("DataTransfer"), d));
		});
	}

	static function made():JsPromise
		return new JsPromise(Promises.PromiseProto);

	static function write(text:String) {
		var h = Dom.document.host;
		if (h == null) own = text else h.writeText(text);
	}

	static function read(answer:Null<String>->Void) {
		var h = Dom.document.host;
		if (h == null) answer(own) else h.readText(answer);
	}
}

// (navigator's: no state)
class Navigator {
	public function new() {}
}

// (a ClipboardItem's representation: its type and text)
class Blob {
	public final type:String;
	public final text:String;

	public function new(type, text) {
		this.type = type;
		this.text = text;
	}
}
