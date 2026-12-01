package helder.typescript.js.dom;

import helder.dom.MutationObserver;
import helder.dom.MutationObserver.MutationRecord;
import helder.dom.MutationObserver.MutationObserverInit;
import helder.dom.Node;
import helder.typescript.js.Lib.*;
import helder.typescript.js.Values;
import helder.typescript.js.dom.Bind.*;
import helder.typescript.js.dom.Bind.JsDom;

// MutationObserver and MutationRecord as a script sees them (DOM 4.3),
// delivered in a microtask
@:access(helder.typescript.js.Builtins)
class Observers {
	public static function setup() {
		var mo = iface("MutationObserver", null, 1, (a, nt) -> {
			var cb = a[0];
			if (!isCallable(cb)) return error("TypeError", "Failed to construct 'MutationObserver': parameter 1 is not of type 'Function'.");
			var o:JsDom = null;
			var m = new MutationObserver((records, _) -> call2(cb, o, array([for (r in records) record(r)]), o));
			o = new JsDom(protoFor(nt, "MutationObserver"), m);
			// (set once the class is ready: its statics are made when it is first used)
			MutationObserver.schedule = schedule;
			m.script = o;
			return o;
		});
		inline function obs(t:Dynamic):MutationObserver
			return self(t, MutationObserver);
		op(mo, "observe", 1, (t, a) -> {
			var d = dict(arg(a, 1));
			var o:MutationObserverInit = {};
			if (has(d, "childList")) o.childList = memberBool(d, "childList");
			if (has(d, "attributes")) o.attributes = memberBool(d, "attributes");
			if (has(d, "characterData")) o.characterData = memberBool(d, "characterData");
			if (has(d, "subtree")) o.subtree = memberBool(d, "subtree");
			if (has(d, "attributeOldValue")) o.attributeOldValue = memberBool(d, "attributeOldValue");
			if (has(d, "characterDataOldValue")) o.characterDataOldValue = memberBool(d, "characterDataOldValue");
			if (has(d, "attributeFilter")) o.attributeFilter = [for (x in sequence(member(d, "attributeFilter"))) str(x)];
			obs(t).observe(of(a[0], Node, "Node"), o);
			return undef();
		});
		op(mo, "disconnect", 0, (t, _) -> {
			obs(t).disconnect();
			return undef();
		});
		op(mo, "takeRecords", 0, (t, _) -> array([for (r in obs(t).takeRecords()) record(r)]));

		var mr = iface("MutationRecord", null);
		inline function rec(t:Dynamic):MutationRecord
			return self(t, MutationRecord);
		attr(mr, "type", t -> rec(t).type);
		attr(mr, "target", t -> wrap(rec(t).target));
		attr(mr, "addedNodes", t -> wrap(rec(t).addedNodes));
		attr(mr, "removedNodes", t -> wrap(rec(t).removedNodes));
		attr(mr, "previousSibling", t -> wrap(rec(t).previousSibling));
		attr(mr, "nextSibling", t -> wrap(rec(t).nextSibling));
		attr(mr, "attributeName", t -> rec(t).attributeName);
		attr(mr, "attributeNamespace", t -> rec(t).attributeNamespace);
		attr(mr, "oldValue", t -> rec(t).oldValue);
	}

	static function schedule(f:() -> Void)
		call1(Builtins.globals.get("queueMicrotask"), undef(), Builtins.native("", 0, (_, _, _) -> {
			f();
			return undef();
		}));

	// (a dictionary member present: not undefined)
	static function has(d:Dynamic, name:String):Bool
		return d != null && !absent(getNamed(d, name));

	static function record(r:MutationRecord):Dynamic
		return r.script ?? (r.script = new JsDom(proto("MutationRecord"), r));
}
