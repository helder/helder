package helder.js;

import helder.js.Values;
import helder.js.Shapes;

// What a site found for a receiver of a shape (Bun's and JSC's inline
// caches, as records: no code is patched). What it found beyond the
// receiver holds while the receiver's prototype is the one it saw and
// Shapes.epoch has not moved (the objects it looked through are watched).
class Found {
	public static inline var OWN = 0; // a data property: slots[slot]
	public static inline var GETTER = 1; // an accessor: slots[slot]'s getter
	public static inline var FIELD = 2; // a typed class's field: layout's slot
	public static inline var PROTO = 3; // a data property of holder: its slots[slot]
	public static inline var INHERITED_GETTER = 4; // an accessor of holder
	public static inline var ABSENT = 5; // nowhere: undefined
	public static inline var SET = 6; // a write of a writable data property: slots[slot]
	public static inline var FIELD_SET = 7; // a write of a typed class's field
	public static inline var ADD = 8; // a new property: next, its value appended
	public static inline var SETTER = 9; // a write an accessor of holder takes

	public final kind:Int;
	public final shape:Shape;
	public final slot:Int;
	public final proto:Null<JsObject>;
	public final holder:Null<JsObject>;
	public final epoch:Int;
	public final next:Null<Shape>;
	public var hasNum:Bool = false;

	public function new(kind, shape, slot, proto, holder, next, hasNum = false) {
		this.kind = kind;
		this.shape = shape;
		this.slot = slot;
		this.proto = proto;
		this.holder = holder;
		this.next = next;
		this.hasNum = hasNum;
		epoch = Shapes.epoch;
	}
}

// A property's site in the program (`o.name`, `o.name = v`, `o.name(...)`):
// its key, the record compiled code checks itself (an own property's
// slot by shape: a read's own data property, a write's writable one), and
// the stub's (Sites: at most FOUND, by the receiver's shape).
class Site {
	public final key:String;
	// (AOT-compiled code in helder.tools.tsc.lower.Reps checks shape == obj.shape
	// and indexes obj.slots[slot] directly, so shape/slot is only populated for
	// overflow slots i >= JsObject.INLINE with slot = i - JsObject.INLINE.)
	public var shape:Shape = Shapes.none;
	public var slot = 0;
	// (interpreter / JIT monomorphic own-property cache for all slots, inline
	// and overflow, accessed via obj.getSlot(ownSlot) / obj.setSlot(ownSlot, v))
	public var ownShape:Shape = Shapes.none;
	public var ownSlot = 0;
	public var protoShape:Shape = Shapes.none;
	public var protoObj:Null<JsObject> = null;
	public var protoHolder:Null<JsObject> = null;
	public var protoSlot = 0;
	public var protoEpoch = -1;
	public final found:Array<Found> = [];
	public var polyEvictions = 0;

	public function new(key:String) this.key = key;
}

class Sites {
	static inline var FOUND = 8;

	// a receiver's shape for a site, else null (null, undefined, a symbol, a proxy: the runtime's way)
	static function shapeOf(o:Dynamic):Null<Shape> {
		if (Std.isOfType(o, JsObject)) return (o : JsObject).bits & JsObject.PROXY != 0 ? null : (o : JsObject).shape;
		if (Std.isOfType(o, String)) return Shapes.string;
		if (Std.isOfType(o, Float) || Std.isOfType(o, Int)) return Shapes.number;
		if (Std.isOfType(o, Bool)) return Shapes.boolean;
		return null;
	}

	static function protoOf(o:Dynamic, s:Shape):JsObject
		return s == Shapes.string ? Builtins.StringProto : s == Shapes.number ? Builtins.NumberProto : s == Shapes.boolean ? Builtins.BooleanProto : (o : JsObject).proto;

	public static function get(o:Dynamic, site:Site):Dynamic {
		var s = shapeOf(o);
		if (s == null) return Lib.get(o, site.key);
		for (f in site.found) if (f.shape == s) {
			switch f.kind {
				case Found.OWN | Found.SET: return (o : JsObject).getSlot(f.slot);
				case Found.GETTER: return getter((o : JsObject).getSlot(f.slot), o);
				case Found.FIELD:
					var obj:JsObject = o;
					return obj.layout.get(obj, f.slot);
				case _ if (f.epoch == Shapes.epoch && f.proto == protoOf(o, s)):
					switch f.kind {
						case Found.PROTO: return f.holder.getSlot(f.slot);
						case Found.INHERITED_GETTER: return getter(f.holder.getSlot(f.slot), o);
						case Found.ABSENT: return Lib.undef();
						case _:
					}
				case _:
			}
		}
		return fill(o, s, site);
	}

	// get's where a record of site's answers it without code (an own or inherited data property, or none): its value
	// in Slots at dst, either kind; false where it has none or a getter would run
	public static function quietGet(o:Dynamic, site:Site, dst:Int):Bool {
		var s = shapeOf(o);
		if (s == null) return false;
		for (f in site.found) if (f.shape == s) {
			// (another prototype's record of the shape: the next one)
			if (byProto(f.kind) && (f.epoch != Shapes.epoch || f.proto != protoOf(o, s))) continue;
			var v:Dynamic = switch f.kind {
				case Found.OWN | Found.SET: (o : JsObject).getSlot(f.slot);
				case Found.PROTO if (f.epoch == Shapes.epoch && f.proto == protoOf(o, s)): f.holder.getSlot(f.slot);
				case Found.ABSENT if (f.epoch == Shapes.epoch && f.proto == protoOf(o, s)): Lib.undef();
				case _: return false;
			}
			if (helder.js.Kind.number(v)) {
				helder.js.eval.Slots.tags[dst] = true;
				helder.js.eval.Slots.nums[dst] = helder.js.Kind.float(v);
			} else {
				helder.js.eval.Slots.tags[dst] = false;
				helder.js.eval.Slots.refs[dst] = v;
			}
			return true;
		}
		return false;
	}

	static function getter(acc:Accessor, receiver:Dynamic):Dynamic return acc.getter == null ? Lib.undef() : Lib.call0(acc.getter, receiver);

	// (a site's reads and writes by shape; elements of different tags have one, without keys: theirs by prototype too.
	// Not any object's: a class made again and again would leave its records before the last one's)
	// (a read found on a prototype, or found on none, and a write that adds or calls a setter, is a record of the shape
	// and that prototype: objects of one shape made by different constructors (a method called on each, a superclass's
	// constructor adding to each) keep one each)
	static function record(site:Site, f:Found):Void {
		var found = site.found, i = found.length, all = (f.shape.size() > 0 || f.kind == Found.ADD) && !byProto(f.kind);
		while (i-- > 0) {
			var g = found[i];
			if (g.shape == f.shape && (g.kind < Found.SET) == (f.kind < Found.SET) && (all || !byProto(g.kind) || g.proto == f.proto)) {
				found[i] = f;
				return;
			}
		}
		// (one of many shapes keeps those it has, for a while)
		if (found.length >= FOUND) {
			if (++site.polyEvictions > 16 && site.polyEvictions & 63 != 0) return;
			found.shift();
		}
		found.push(f);
	}

	static inline function byProto(kind:Int):Bool
		return kind == Found.PROTO || kind == Found.INHERITED_GETTER || kind == Found.ABSENT || kind == Found.ADD || kind == Found.SETTER;

	static inline function see(s:Shape, what:Int):Void if (s.dict) s.seen |= what;

	// (own properties of its own kind: an array's length, a function's name,
	// length and prototype, a string's length; elements are never a site's)
	static function exotic(o:Dynamic, key:String):Bool {
		if (!Std.isOfType(o, JsObject)) return Std.isOfType(o, String) && key == "length";
		return switch (o : JsObject).form {
			case Form.ARRAY: key == "length";
			case Form.FUNCTION: key == "name" || key == "length" || key == "prototype" || key == "caller" || key == "arguments";
			case _: false;
		}
	}

	static function fill(o:Dynamic, s:Shape, site:Site):Dynamic {
		var key = site.key;
		if (!s.settled() || Lib.index(key) >= 0) return Lib.getKey(o, key, o);
		var platform = Std.isOfType(o, JsObject) && (o : JsObject).form == Form.INDEXED;
		if (platform && Indexed.overrides(o)) return Lib.getKey(o, key, o);
		if (Std.isOfType(o, JsObject)) {
			var obj:JsObject = o;
			var i = s.slotOf(key);
			if (i >= 0) {
				var accessor = s.attrs[i] & Attr.ACCESSOR != 0;
				var val:Dynamic = obj.getSlot(i);
				see(s, Shape.SLOTS);
				record(site, new Found(accessor ? Found.GETTER : Found.OWN, s, i, null, null, null, !accessor && Std.isOfType(val, Float)));
				if (!accessor) {
					// (a write of the same name may be this site's too)
					if (s.attrs[i] & (Attr.READONLY | Attr.FROZEN) == 0 && !obj.locked && obj != Builtins.ArrayProto) {
						site.ownShape = s;
						site.ownSlot = i;
					}
					if (i >= JsObject.INLINE && !s.dict) {
						site.shape = s;
						site.slot = i - JsObject.INLINE;
					}
					return val;
				}
				return getter(val, o);
			}
			if (obj.layout != null && obj.layout.index.exists(key)) {
				var j = obj.layout.index.get(key);
				record(site, new Found(Found.FIELD, s, j, null, null, null));
				return obj.layout.get(obj, j);
			}
		}
		if (exotic(o, key)) return Lib.getKey(o, key, o);
		var proto = protoOf(o, s);
		var h = proto;
		while (h != null) {
			if (exotic(h, key) || h.bits & JsObject.PROXY != 0 || h.layout != null && h.layout.index.exists(key)) return Lib.getKey(o, key, o);
			var j = h.shape.slotOf(key);
			if (j >= 0) {
				Shapes.watch(proto, h);
				see(s, Shape.ABSENT);
				var accessor = h.shape.attrs[j] & Attr.ACCESSOR != 0;
				record(site, new Found(accessor ? Found.INHERITED_GETTER : Found.PROTO, s, j, proto, h, null));
				if (!accessor && (s == Shapes.string || Std.isOfType(o, JsObject))) {
					site.protoShape = s;
					site.protoObj = proto;
					site.protoHolder = h;
					site.protoSlot = j;
					site.protoEpoch = Shapes.epoch;
				}
				return accessor ? getter(h.getSlot(j), o) : h.getSlot(j);
			}
			h = h.proto;
		}
		// (a platform object's named properties come and go)
		if (platform) return Lib.getKey(o, key, o);
		Shapes.watch(proto, null);
		see(s, Shape.ABSENT);
		record(site, new Found(Found.ABSENT, s, 0, proto, null, null));
		return Lib.undef();
	}

	// (sloppy: a write that is refused is dropped, not thrown: helder.js.eval's sloppy code)
	public static function put(o:Dynamic, site:Site, v:Dynamic, sloppy = false):Dynamic {
		if (!Std.isOfType(o, JsObject)) return sloppy && o != null && !Lib.same(o, Lib.undef()) ? v : Lib.put(o, site.key, v);
		if ((o : JsObject).bits & JsObject.PROXY != 0) return write(o, site.key, v, sloppy);
		var obj:JsObject = o;
		var s = obj.shape;
		for (f in site.found) if (f.shape == s) {
			switch f.kind {
				case Found.SET:
					obj.setSlot(f.slot, v);
					return v;
				case Found.FIELD_SET:
					obj.layout.set(obj, f.slot, v);
					return v;
				case Found.ADD if (f.epoch == Shapes.epoch && f.proto == obj.proto && obj.extensible):
					obj.pushSlot(f.slot, v);
					obj.shape = f.next;
					if (obj.watched) Shapes.epoch++;
					return v;
				case Found.SETTER if (f.epoch == Shapes.epoch && f.proto == obj.proto):
					Lib.call1((f.holder.getSlot(f.slot) : Accessor).setter, obj, v);
					return v;
				case _:
			}
		}
		return fillPut(obj, s, site, v, sloppy);
	}

	// put's write where the site saw it, of a writable data property or a new one appended, which runs no code and
	// throws nothing: false where it is not one
	public static function quietPut(o:Dynamic, site:Site, v:Dynamic):Bool {
		if (!Std.isOfType(o, JsObject) || (o : JsObject).bits & JsObject.PROXY != 0) return false;
		var obj:JsObject = o;
		var s = obj.shape;
		for (f in site.found) if (f.shape == s) {
			switch f.kind {
				case Found.SET:
					obj.setSlot(f.slot, v);
					return true;
				case Found.ADD if (f.epoch == Shapes.epoch && f.proto == obj.proto && obj.extensible):
					obj.pushSlot(f.slot, v);
					obj.shape = f.next;
					if (obj.watched) Shapes.epoch++;
					return true;
				case _:
			}
		}
		return false;
	}

	static function fillPut(obj:JsObject, s:Shape, site:Site, v:Dynamic, sloppy:Bool):Dynamic {
		var key = site.key;
		if (!s.settled() || obj.locked || obj.form == Form.INDEXED || exotic(obj, key) || Lib.index(key) >= 0) return write(obj, key, v, sloppy);
		var i = s.slotOf(key);
		if (i >= 0) {
			if (s.attrs[i] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) != 0) return write(obj, key, v, sloppy);
			if (obj == Builtins.ArrayProto) return write(obj, key, v, sloppy);
			see(s, Shape.SLOTS);
			record(site, new Found(Found.SET, s, i, null, null, null));
			site.ownShape = s;
			site.ownSlot = i;
			if (i >= JsObject.INLINE && !s.dict) {
				site.shape = s;
				site.slot = i - JsObject.INLINE;
			}
			obj.setSlot(i, v);
			return v;
		}
		if (obj.layout != null) {
			if (obj.layout.index.exists(key)) {
				var j = obj.layout.index.get(key);
				record(site, new Found(Found.FIELD_SET, s, j, null, null, null));
				obj.layout.set(obj, j, v);
				return v;
			}
			return write(obj, key, v, sloppy);
		}
		// (an accessor's on the chain: a DOM property)
		var holder = obj.proto;
		while (holder != null && !exotic(holder, key) && holder.layout == null && holder.form != Form.INDEXED && holder.bits & JsObject.PROXY == 0) {
			var j = holder.shape.slotOf(key);
			if (j < 0) {
				holder = holder.proto;
				continue;
			}
			if (holder.shape.attrs[j] & Attr.ACCESSOR == 0) break;
			var setter:Dynamic = (holder.getSlot(j) : Accessor).setter;
			if (setter == null || Lib.same(setter, Lib.undef())) break;
			Shapes.watch(obj.proto, holder);
			see(s, Shape.ABSENT);
			record(site, new Found(Found.SETTER, s, j, obj.proto, holder, null));
			Lib.call1(setter, obj, v);
			return v;
		}
		// (a new property: nothing on the chain takes the write, a setter or a read-only one)
		if (s.dict || !obj.extensible || Lib.inherited(obj.proto, key) != null || Std.isOfType(v, Accessor)) return write(obj, key, v, sloppy);
		var h = obj.proto;
		while (h != null) {
			if (exotic(h, key) || h.layout != null || h.bits & JsObject.PROXY != 0) return write(obj, key, v, sloppy);
			h = h.proto;
		}
		var next = s.with(key, 0, Shapes.KEYS, false);
		if (next == null) return write(obj, key, v, sloppy);
		Shapes.watch(obj.proto, null);
		record(site, new Found(Found.ADD, s, s.size(), obj.proto, null, next));
		obj.add(key, v, 0, Shapes.KEYS, false);
		return v;
	}

	static function write(obj:JsObject, key:String, v:Dynamic, sloppy:Bool):Dynamic {
		if (!sloppy) return Lib.put(obj, key, v);
		Lib.setResult(obj, key, v, obj);
		return v;
	}

	// (each its lookup, its refusal and its call in itself, too big for hxmc's
	// inliner: a small function holding a reference across a call, inlined
	// twice into one caller, loses the second copy's shadow-stack frame
	// natively, its argument then read back as another value)
	public static function call(o:Dynamic, site:Site, args:Array<Dynamic>):Dynamic return dispatch(o, site, args.length, args, null, null, null, true);

	public static function call0(o:Dynamic, site:Site):Dynamic return dispatch(o, site, 0, null, null, null, null, false);

	public static function call1(o:Dynamic, site:Site, a:Dynamic):Dynamic return dispatch(o, site, 1, null, a, null, null, false);

	public static function call2(o:Dynamic, site:Site, a:Dynamic, b:Dynamic):Dynamic return dispatch(o, site, 2, null, a, b, null, false);

	public static function call3(o:Dynamic, site:Site, a:Dynamic, b:Dynamic, c:Dynamic):Dynamic return dispatch(o, site, 3, null, a, b, c, false);

	static inline function dispatch(o:Dynamic, site:Site, n:Int, list:Null<Array<Dynamic>>, a:Dynamic, b:Dynamic, c:Dynamic, listed:Bool):Dynamic {
		var f = get(o, site);
		if (!Std.isOfType(f, JsFunction))
			return Lib.error("TypeError", (Lib.isObject(o) ? Lib.describe(o) : Seed.typeOf(o)) + "." + site.key + " is not a function");
		if (listed) return Lib.call(f, o, list);
		return n == 0 ? Lib.call0(f, o) : n == 1 ? Lib.call1(f, o, a) : n == 2 ? Lib.call2(f, o, a, b) : Lib.call3(f, o, a, b, c);
	}
}
