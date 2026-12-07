package helder.js.dom;

import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Range.AbstractRange;
import helder.engine.dom.Range.StaticRange;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// AbstractRange, StaticRange and Range as a script sees them (DOM 5)
@:access(helder.js.Builtins)
class Ranges {
	static inline function range(t:Dynamic):Range
		return self(t, Range);

	static inline function nodeArg(v:Dynamic):Node
		return of(v, Node, "Node");

	public static function setup() {
		var ar = iface("AbstractRange", null);
		inline function abs(t:Dynamic):AbstractRange
			return self(t, AbstractRange);
		attr(ar, "startContainer", t -> wrap(abs(t).startContainer));
		attr(ar, "startOffset", t -> int(abs(t).startOffset));
		attr(ar, "endContainer", t -> wrap(abs(t).endContainer));
		attr(ar, "endOffset", t -> int(abs(t).endOffset));
		attr(ar, "collapsed", t -> abs(t).collapsed);

		iface("StaticRange", "AbstractRange", 1, (a, nt) -> {
			var d = dict(a[0]);
			for (k in ["startContainer", "startOffset", "endContainer", "endOffset"])
				if (absent(member(d, k))) return error("TypeError", "Failed to construct 'StaticRange': required member " + k + " is undefined.");
			var r = new StaticRange(nodeArg(member(d, "startContainer")), ulong(member(d, "startOffset")), nodeArg(member(d, "endContainer")),
				ulong(member(d, "endOffset")));
			var o = new JsDom(protoFor(nt, "StaticRange"), r);
			r.script = o;
			return o;
		});

		var r = iface("Range", "AbstractRange", 0, (_, nt) -> {
			var x = new Range(Dom.here());
			var o = new JsDom(protoFor(nt, "Range"), x);
			x.script = o;
			return o;
		});
		var hows = ["START_TO_START", "START_TO_END", "END_TO_END", "END_TO_START"];
		for (i in 0...hows.length) constant(r, hows[i], i);
		attr(r, "commonAncestorContainer", t -> wrap(range(t).commonAncestorContainer));
		op(r, "setStart", 2, (t, a) -> run(() -> range(t).setStart(nodeArg(a[0]), ulong(a[1]))));
		op(r, "setEnd", 2, (t, a) -> run(() -> range(t).setEnd(nodeArg(a[0]), ulong(a[1]))));
		op(r, "setStartBefore", 1, (t, a) -> run(() -> range(t).setStartBefore(nodeArg(a[0]))));
		op(r, "setStartAfter", 1, (t, a) -> run(() -> range(t).setStartAfter(nodeArg(a[0]))));
		op(r, "setEndBefore", 1, (t, a) -> run(() -> range(t).setEndBefore(nodeArg(a[0]))));
		op(r, "setEndAfter", 1, (t, a) -> run(() -> range(t).setEndAfter(nodeArg(a[0]))));
		op(r, "collapse", 0, (t, a) -> run(() -> range(t).collapse(bool(arg(a, 0)))));
		op(r, "selectNode", 1, (t, a) -> run(() -> range(t).selectNode(nodeArg(a[0]))));
		op(r, "selectNodeContents", 1, (t, a) -> run(() -> range(t).selectNodeContents(nodeArg(a[0]))));
		op(r, "compareBoundaryPoints", 2, (t, a) -> int(range(t).compareBoundaryPoints(Std.int(toUint32(a[0])) & 0xFFFF, of(a[1], Range, "Range"))));
		op(r, "deleteContents", 0, (t, _) -> run(() -> range(t).deleteContents()));
		op(r, "extractContents", 0, (t, _) -> wrap(range(t).extractContents()));
		op(r, "cloneContents", 0, (t, _) -> wrap(range(t).cloneContents()));
		op(r, "insertNode", 1, (t, a) -> run(() -> range(t).insertNode(nodeArg(a[0]))));
		op(r, "surroundContents", 1, (t, a) -> run(() -> range(t).surroundContents(nodeArg(a[0]))));
		op(r, "createContextualFragment", 1, (t, a) -> wrap(range(t).createContextualFragment(str(a[0]))));
		op(r, "cloneRange", 0, (t, _) -> {
			var c = range(t).cloneRange();
			return c.script = new JsDom(proto("Range"), c);
		});
		op(r, "detach", 0, (t, _) -> undef());
		op(r, "isPointInRange", 2, (t, a) -> range(t).isPointInRange(nodeArg(a[0]), ulong(a[1])));
		op(r, "comparePoint", 2, (t, a) -> int(range(t).comparePoint(nodeArg(a[0]), ulong(a[1]))));
		op(r, "intersectsNode", 1, (t, a) -> range(t).intersectsNode(nodeArg(a[0])));
		op(r, "toString", 0, (t, _) -> range(t).toString());
	}

	static inline function run(f:() -> Void):Dynamic {
		f();
		return undef();
	}

	public static function object(r:AbstractRange):Dynamic
		return r.script ?? (r.script = new JsDom(proto(Std.isOfType(r, Range) ? "Range" : "StaticRange"), r));
}
