package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Event;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Selection;
import helder.engine.dom.ShadowRoot;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// Selection as a script sees it (the Selection API): the document's one,
// window.getSelection's and document.getSelection's (helder.engine.dom's,
// the one its Page shows and a pointer's drag sets); its anchor and focus,
// its range, collapse, extend, setBaseAndExtent and the rest.
@:access(helder.js.Builtins)
class Selections {
	static final pendingChange = new haxe.ds.ObjectMap<Document, Bool>();

	static inline function sel(t:Dynamic):Selection
		return self(t, Selection);

	static inline function nodeArg(v:Dynamic):Node
		return of(v, Node, "Node");

	public static function setup() {
		Selection.onChange = scheduleChange;
		var s = iface("Selection", null);
		attr(s, "anchorNode", t -> wrap(sel(t).anchorNode));
		attr(s, "anchorOffset", t -> int(sel(t).anchorOffset));
		attr(s, "focusNode", t -> wrap(sel(t).focusNode));
		attr(s, "focusOffset", t -> int(sel(t).focusOffset));
		attr(s, "isCollapsed", t -> sel(t).isCollapsed);
		attr(s, "rangeCount", t -> int(sel(t).rangeCount));
		attr(s, "type", t -> sel(t).type);
		attr(s, "direction", t -> sel(t).direction);
		op(s, "getRangeAt", 1, (t, a) -> wrap(sel(t).getRangeAt(ulong(a[0]))));
		op(s, "getComposedRanges", 0, (t, a) -> {
			var opts = dict(arg(a, 0));
			var srOpt = member(opts, "shadowRoots");
			var roots:Array<ShadowRoot> = absent(srOpt) ? [] : [for (x in sequence(srOpt)) of(x, ShadowRoot, "ShadowRoot")];
			return list(cast sel(t).getComposedRanges(roots));
		});
		op(s, "addRange", 1, (t, a) -> run(() -> sel(t).addRange(of(a[0], Range, "Range"))));
		op(s, "removeRange", 1, (t, a) -> run(() -> sel(t).removeRange(of(a[0], Range, "Range"))));
		op(s, "removeAllRanges", 0, (t, _) -> run(() -> sel(t).removeAllRanges()));
		op(s, "empty", 0, (t, _) -> run(() -> sel(t).removeAllRanges()));
		for (name in ["collapse", "setPosition"]) op(s, name, 1, (t, a) -> run(() -> sel(t).collapse(of(a[0], Node, "Node", true), ulong(arg(a, 1)))));
		op(s, "collapseToStart", 0, (t, _) -> run(() -> sel(t).collapseToStart()));
		op(s, "collapseToEnd", 0, (t, _) -> run(() -> sel(t).collapseToEnd()));
		op(s, "extend", 1, (t, a) -> run(() -> sel(t).extend(nodeArg(a[0]), ulong(arg(a, 1)))));
		op(s, "setBaseAndExtent", 4, (t, a) -> run(() -> sel(t).setBaseAndExtent(nodeArg(a[0]), ulong(a[1]), nodeArg(a[2]), ulong(a[3]))));
		op(s, "selectAllChildren", 1, (t, a) -> run(() -> sel(t).selectAllChildren(nodeArg(a[0]))));
		op(s, "deleteFromDocument", 0, (t, _) -> run(() -> sel(t).deleteFromDocument()));
		op(s, "containsNode", 1, (t, a) -> sel(t).containsNode(nodeArg(a[0]), bool(arg(a, 1))));
		op(s, "modify", 0, (t, a) -> run(() -> sel(t).modify(
			absent(arg(a, 0)) ? "" : str(a[0]),
			absent(arg(a, 1)) ? "" : str(a[1]),
			absent(arg(a, 2)) ? "" : str(a[2])
		)));
		op(s, "toString", 0, (t, _) -> sel(t).toString());
		var get = Builtins.native("getSelection", 0, (_, _, _) -> object(Dom.document.getSelection()));
		Builtins.globals.set("getSelection", get);
		op(proto("Document"), "getSelection", 0, (t, _) -> object(self(t, Document).getSelection()));
		Events.handler(proto("Document"), "onselectionchange", "selectionchange");
		Events.handler(proto("HTMLElement"), "onselectionchange", "selectionchange");
		Events.handler(Dom.global, "onselectionchange", "selectionchange");
	}

	static function scheduleChange(doc:Document) {
		if (pendingChange.exists(doc)) return;
		var st = Builtins.globals.get("setTimeout");
		if (!isCallable(st)) return;
		pendingChange.set(doc, true);
		call(st, undef(), [Builtins.native("", 0, (_, _, _) -> {
			pendingChange.remove(doc);
			doc.dispatchEvent(new Event("selectionchange"));
			return undef();
		}), (0 : Float)]);
	}

	static function object(s:Selection):Dynamic
		return s.script ?? (s.script = new JsDom(proto("Selection"), s));

	static inline function run(f:() -> Void):Dynamic {
		f();
		return undef();
	}
}
