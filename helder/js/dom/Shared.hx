package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.engine.dom.EventTarget;
import helder.js.Shapes.Shape;
import helder.js.Values;
import helder.js.eval.Run.Realm;

// (a built-in as it was)
private class Seen {
	public final object:JsObject;
	final shape:Shape;
	final version:Int;
	final keys:Array<Null<String>>;
	final attrs:Array<Int>;
	final values:Array<Dynamic>;

	public function new(o:JsObject) {
		object = o;
		shape = o.shape;
		version = shape.version;
		// (a dictionary's change in place)
		keys = shape.dict ? shape.keys.copy() : shape.keys;
		attrs = shape.dict ? shape.attrs.copy() : shape.attrs;
		values = [for (i in 0...keys.length) o.getSlot(i)];
	}

	public function changes(out:Patches) {
		var o = object;
		if (o.shape == shape && shape.version == version && shape.keys.length == keys.length) {
			for (i in 0...keys.length) if (keys[i] != null && o.getSlot(i) != values[i]) out.values.push(new Change(o, keys[i], values[i], attrs[i]));
			return;
		}
		var was = new Map<String, Bool>();
		for (i in 0...keys.length) {
			var k = keys[i];
			if (k == null) continue;
			was.set(k, true);
			if (!o.hasOwn(k)) out.removed.push(new Change(o, k, values[i], attrs[i]));
			else if (o.getOwn(k) != values[i]) out.values.push(new Change(o, k, values[i], attrs[i]));
		}
		for (k in (o.ownNames() ?? [])) if (!was.exists(k)) out.added.push(new Change(o, k, o.getOwn(k), 0));
	}
}

private class Change {
	public final object:JsObject;
	public final key:String;
	public final attr:Int;
	// (one that stays there: the frame's value while other code runs, the page's while the frame's does)
	public var held:Dynamic;
	public var cachedShape:Null<Shape> = null;
	public var cachedVersion:Int = -1;
	public var cachedSlot:Int = -1;

	public function new(object, key, held:Dynamic, attr) {
		this.object = object;
		this.key = key;
		this.held = held;
		this.attr = attr & ~(Attr.ACCESSOR | Attr.PRIVATE);
	}
}

// (a frame document's)
private class Patches {
	public final scope:EventTarget;
	public final realm:Realm;
	public final values:Array<Change> = [];
	public final added:Array<Change> = [];
	public final removed:Array<Change> = [];
	var inside = true;

	public function new(scope, realm) {
		this.scope = scope;
		this.realm = realm;
	}

	public function swap() {
		inside = !inside;
		var list = values;
		var n = list.length;
		var k = 0;
		while (k < n) {
			var c = list[k++];
			var o = c.object;
			var s = o.shape;
			var i = (s == c.cachedShape && s.version == c.cachedVersion) ? c.cachedSlot : {
				c.cachedShape = s;
				c.cachedVersion = s.version;
				c.cachedSlot = s.slotOf(c.key);
			};
			if (i < 0) continue;
			if (i >= 4) {
				var sl = o.slots;
				var idx = i - 4;
				var now:Dynamic = sl[idx];
				sl[idx] = c.held;
				c.held = now;
			} else {
				var now:Dynamic = o.getSlot(i);
				o.setSlot(i, c.held);
				c.held = now;
			}
		}
	}

	public function undo() {
		if (inside) swap();
		for (c in values) if (c.object.hasOwn(c.key) && c.object.attr(c.key) != c.attr) c.object.setOwn(c.key, c.object.getOwn(c.key), c.attr);
		for (c in added) if (c.object.hasOwn(c.key) && c.object.getOwn(c.key) == c.held) c.object.removeOwn(c.key);
		for (c in removed) if (!c.object.hasOwn(c.key)) c.object.setOwn(c.key, c.held, c.attr);
	}
}

// What a frame's scripts change of the built-ins, which are every window's
// (Iframes), kept the frame's: its values there while its code runs (its
// realm entered: Run.withRealm), the page's while the page's does, and all of
// it undone when its document ends. Else zone.js in a frame has the page's
// own promises and handlers wait on a window that may be gone. What its
// scripts change as they first run, not later; the members they add are seen
// by every window while it is there.
class Shared {
	static final patches:Array<Patches> = [];
	static final NAMESPACES = "JSON Math Reflect Atomics Intl WebAssembly CSS navigator performance crypto console".split(" ");

	// f, a frame's scripts, run from outside it; alive: its document still there after them
	public static function during(scope:EventTarget, realm:Realm, f:() -> Void, alive:() -> Bool) {
		var seen = [for (o in objects()) new Seen(o)];
		f();
		var p = new Patches(scope, realm);
		for (s in seen) s.changes(p);
		if (p.values.length + p.added.length + p.removed.length == 0) return;
		if (!alive()) return p.undo();
		p.swap();
		patches.push(p);
		realm.swaps.push(p.swap);
	}

	public static function end(scope:Null<EventTarget>) {
		var i = patches.length;
		while (--i >= 0) {
			var p = patches[i];
			if (p.scope != scope) continue;
			patches.splice(i, 1);
			p.realm.swaps.resize(0);
			p.undo();
		}
	}

	static function objects():Array<JsObject> {
		var out = [], seen = new ObjectMap<JsObject, Bool>();
		function add(v:Dynamic) {
			if (!Std.isOfType(v, JsObject)) return;
			var o:JsObject = v;
			while (o != null && !seen.exists(o) && !o.locked && o.layout == null) {
				seen.set(o, true);
				out.push(o);
				if (o.form == Form.FUNCTION) add(o.getOwn("prototype"));
				o = o.proto;
			}
		}
		for (k => v in Builtins.globals) {
			if (Std.isOfType(v, JsFunction)) add(v);
			else if (NAMESPACES.contains(k) && Std.isOfType(v, JsObject)) {
				add(v);
				for (name in (v : JsObject).ownNames() ?? []) if (Std.isOfType((v : JsObject).getOwn(name), JsFunction)) add((v : JsObject).getOwn(name));
			}
		}
		return out;
	}
}
