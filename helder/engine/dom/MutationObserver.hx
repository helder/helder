package helder.engine.dom;

typedef MutationObserverInit = {
	var ?childList:Bool;
	var ?attributes:Bool;
	var ?characterData:Bool;
	var ?subtree:Bool;
	var ?attributeOldValue:Bool;
	var ?characterDataOldValue:Bool;
	var ?attributeFilter:Array<String>;
}

// The DOM's MutationRecord (dom.spec.whatwg.org, 4.3.3)
class MutationRecord {
	public final type:String;
	public final target:Node;
	public final addedNodes:NodeList;
	public final removedNodes:NodeList;
	public final previousSibling:Null<Node>;
	public final nextSibling:Null<Node>;
	public final attributeName:Null<String>;
	public final attributeNamespace:Null<String>;
	public var oldValue(default, null):Null<String>;
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	@:allow(helder.engine.dom) function new(type, target, added:Array<Node>, removed:Array<Node>, previousSibling, nextSibling, attributeName, attributeNamespace, oldValue) {
		this.type = type;
		this.target = target;
		this.addedNodes = @:privateAccess new NodeList(null, added);
		this.removedNodes = @:privateAccess new NodeList(null, removed);
		this.previousSibling = previousSibling;
		this.nextSibling = nextSibling;
		this.attributeName = attributeName;
		this.attributeNamespace = attributeNamespace;
		this.oldValue = oldValue;
	}
}

@:allow(helder.engine.dom)
private class Registered {
	public final observer:MutationObserver;
	public var options:MutationObserverInit;
	// (a transient one: kept on a removed node's subtree until the next delivery)
	public final source:Null<Registered>;

	public function new(observer, options, source) {
		this.observer = observer;
		this.options = options;
		this.source = source;
	}
}

// The DOM's MutationObserver (dom.spec.whatwg.org, 4.3): records of the
// changes under the nodes it observes, delivered together after the
// change (schedule: a script's microtask; with none, at notify())
@:allow(helder.engine.dom)
class MutationObserver {
	final callback:(Array<MutationRecord>, MutationObserver) -> Void;
	var records:Array<MutationRecord> = [];
	var nodes:Array<Node> = [];
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	// how the delivery is queued: a host's microtask (null: the host calls notify())
	public static var schedule:Null<(() -> Void)->Void> = null;
	static var pending:Array<MutationObserver> = [];
	static var queued = false;
	// (those observing, in the order they were made: the delivery's)
	static var live:Array<MutationObserver> = [];
	static var count = 0;

	final made = count++;

	public function new(callback:(Array<MutationRecord>, MutationObserver) -> Void) {
		this.callback = callback;
	}

	public function observe(target:Node, ?options:MutationObserverInit) {
		var o:MutationObserverInit = options ?? {};
		if (o.attributes == null && (o.attributeOldValue != null || o.attributeFilter != null)) o.attributes = true;
		if (o.characterData == null && o.characterDataOldValue != null) o.characterData = true;
		if (o.childList != true && o.attributes != true && o.characterData != true)
			throw new DOMException("The options object must set at least one of 'attributes', 'characterData', or 'childList' to true.", "TypeError");
		if (o.attributeOldValue == true && o.attributes != true)
			throw new DOMException("The options object may only set 'attributeOldValue' to true when 'attributes' is true or not present.", "TypeError");
		if (o.attributeFilter != null && o.attributes != true)
			throw new DOMException("The options object may only set 'attributeFilter' when 'attributes' is true or not present.", "TypeError");
		if (o.characterDataOldValue == true && o.characterData != true)
			throw new DOMException("The options object may only set 'characterDataOldValue' to true when 'characterData' is true or not present.", "TypeError");
		var list:Array<Registered> = cast(target.registered ?? (target.registered = []));
		for (r in list)
			if (r.observer == this && r.source == null) {
				for (n in nodes) if (n.registered != null) for (t in (cast n.registered : Array<Registered>).copy()) if (t.source == r) n.registered.remove(t);
				r.options = o;
				return;
			}
		list.push(new Registered(this, o, null));
		nodes.push(target);
		if (live.indexOf(this) >= 0) return;
		var i = live.length;
		while (i > 0 && live[i - 1].made > made) i--;
		live.insert(i, this);
		Node.record = queue;
		Node.leaving = leaving;
	}

	public function disconnect() {
		for (n in nodes) if (n.registered != null) n.registered = (cast n.registered : Array<Registered>).filter(r -> r.observer != this);
		nodes = [];
		records = [];
		live.remove(this);
		if (live.length == 0) {
			Node.record = null;
			Node.leaving = null;
		}
	}

	// a document let go (a frame's): what observes it alone disconnected
	public static function forget(doc:Document)
		for (mo in live.copy()) if (Lambda.foreach(mo.nodes, n -> n == doc || n.ownerDocument == doc)) mo.disconnect();

	public function takeRecords():Array<MutationRecord> {
		var r = records;
		records = [];
		return r;
	}

	// delivers every observer's records, then each signalled slot's slotchange (the spec's "notify mutation observers")
	public static function notify() {
		queued = false;
		var all = live.copy(), slots = signals;
		pending = [];
		signals = [];
		for (mo in all) {
			var kept:Array<Node> = [];
			for (n in mo.nodes) {
				var still = false;
				if (n.registered != null) {
					var list = (cast n.registered : Array<Registered>).filter(r -> r.source == null || r.observer != mo);
					n.registered = list;
					for (r in list) if (r.observer == mo) {
						still = true;
						break;
					}
				}
				if (still && kept.indexOf(n) < 0) kept.push(n);
			}
			mo.nodes = kept;
			var r = mo.takeRecords();
			if (r.length > 0) mo.callback(r, mo);
		}
		for (slot in slots) {
			var e = new Event("slotchange", {bubbles: true});
			e.isTrusted = true;
			slot.dispatch(e);
		}
	}

	// (the slots whose assigned nodes changed: Slots')
	static var signals:Array<Element> = [];

	// the spec's "signal a slot change"
	static function signal(slot:Element) {
		if (!signals.contains(slot)) signals.push(slot);
		if (!queued && schedule != null) {
			queued = true;
			schedule(notify);
		}
	}

	// (the spec's "queue a mutation record")
	static function queue(type:String, target:Node, name:Null<String>, namespace:Null<String>, oldValue:Null<String>, added:Array<Node>, removed:Array<Node>,
			previous:Null<Node>, next:Null<Node>) {
		var interested:Null<Array<MutationObserver>> = null, olds:Null<Array<Null<String>>> = null;
		var node:Null<Node> = target;
		while (node != null) {
			if (node.registered != null) for (r in (cast node.registered : Array<Registered>)) {
				var o = r.options;
				if (node != target && o.subtree != true) continue;
				if (type == "attributes" && (o.attributes != true || o.attributeFilter != null && (namespace != null || o.attributeFilter.indexOf(name) < 0))) continue;
				if (type == "characterData" && o.characterData != true) continue;
				if (type == "childList" && o.childList != true) continue;
				if (interested == null) {
					interested = [];
					olds = [];
				}
				var i = interested.indexOf(r.observer);
				if (i < 0) {
					interested.push(r.observer);
					olds.push(null);
					i = interested.length - 1;
				}
				if (type == "attributes" && o.attributeOldValue == true || type == "characterData" && o.characterDataOldValue == true) olds[i] = oldValue;
			}
			node = node.parentNode;
		}
		if (interested == null) return;
		for (i in 0...interested.length) {
			var mo = interested[i];
			mo.records.push(new MutationRecord(type, target, added, removed, previous, next, name, namespace, olds[i]));
			if (pending.indexOf(mo) < 0) {
				pending.push(mo);
				pending.sort((a, b) -> live.indexOf(a) - live.indexOf(b));
			}
		}
		if (!queued && schedule != null) {
			queued = true;
			schedule(notify);
		}
	}

	// (a node leaving parent: its parent's subtree observers kept on it, transient)
	static function leaving(parent:Node, node:Node) {
		var added = false;
		var at:Null<Node> = parent;
		while (at != null) {
			if (at.registered != null) for (r in (cast at.registered : Array<Registered>))
				if (r.options.subtree == true) {
					var list = node.registered ?? (node.registered = []);
					list.push(new Registered(r.observer, r.options, r.source ?? r));
					r.observer.nodes.push(node);
					added = true;
				}
			at = at.parentNode;
		}
		if (added && !queued && schedule != null) {
			queued = true;
			schedule(notify);
		}
	}

	// (whether anything observes: each step's cheap check)
	static inline function any():Bool
		return live.length > 0;
}
