package helder.js;

import helder.js.Shapes;
import helder.js.Values;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;
import helder.js.Builtins.*;
import helder.js.Arrays.*;
import helder.js.Strings.*;
import helder.js.Collections.*;
import helder.js.Globals.*;

// Object's built-ins: Object and its prototype, property descriptors and integrity, the primitives' wrappers.
@:access(helder.js.Builtins)
@:access(helder.js.Arrays)
@:access(helder.js.Strings)
@:access(helder.js.Collections)
@:access(helder.js.Globals)
class Objects {
	// (a wrapper's own key for the primitive it holds)
	public static inline var PRIMITIVE = "\x00@primitive";

	static var cleanObjProtoEpoch = -1;

	// an object whose enumerable own properties are its slots, each a value
	static function isPlainFast(o:JsObject):Bool
		return o.form == Form.PLAIN && o.bits & JsObject.PROXY == 0 && o.layout == null && copyShape(o.shape) != null;

	// (the last frozen or sealed objects' shapes, and their copies')
	static final frozenShapes = new haxe.ds.Vector<Shape>(16);
	static final thawedShapes = new haxe.ds.Vector<Shape>(16);

	// the shape of a copy of s's objects (its own, or a frozen one's keys
	// writable again), null where an accessor, a hidden key, a symbol or an
	// index makes a copy more than its slots. A dictionary's only if all its
	// keys are frozen (Object.freeze makes one once the root has many
	// children): it may have more, no other change
	static function copyShape(s:Shape):Null<Shape> {
		if (s.plain) return s.indexed() ? null : s;
		var i = s.id & 15, n = s.keys.length;
		if (frozenShapes[i] == s && thawedShapes[i].keys.length == n) return thawedShapes[i];
		var frozen = Attr.READONLY | Attr.LOCKED;
		for (j in 0...n) {
			var k = s.keys[j], a = s.attrs[j];
			if (a & ~frozen != 0 || s.dict && a != frozen || k == null || index(k) >= 0 || Symbols.isSymbolKey(k)) return null;
		}
		var copy = Shapes.replay(Shapes.object, s.keys, [for (_ in 0...n) 0]);
		if (copy == null) return null;
		frozenShapes[i] = s;
		return thawedShapes[i] = copy;
	}

	static function cleanObjProto():Bool {
		if (Shapes.epoch == cleanObjProtoEpoch) return true;
		var op = ObjectProto;
		if (op == null || op.proto != null || op.bits & JsObject.PROXY != 0) return false;
		var ks = op.shape.keys, attrs = op.shape.attrs;
		for (i in 0...ks.length) {
			var k = ks[i];
			if (k != null && k != "__proto__" && attrs[i] & (Attr.ACCESSOR | Attr.READONLY) != 0) return false;
		}
		Shapes.watch(op, null);
		cleanObjProtoEpoch = Shapes.epoch;
		return true;
	}

	// the shapes last seen to let an object below them have any own property
	// (a shape's attributes never change, a dictionary's do)
	static final openShapes = new haxe.ds.Vector<Shape>(16);

	static function openShape(s:Shape):Bool {
		if (s.plain) return true;
		if (s.dict) return false;
		var i = s.id & 15;
		if (openShapes[i] == s) return true;
		for (j in 0...s.keys.length) if (s.attrs[j] & (Attr.ACCESSOR | Attr.READONLY) != 0 && s.keys[j] != "__proto__") return false;
		openShapes[i] = s;
		return true;
	}

	// (an array of n to fill: no pushes growing it)
	static function sized(n:Int):Array<Dynamic> {
		var out:Array<Dynamic> = [];
		out.resize(n);
		return out;
	}

	// an ordinary object that takes any new key but __proto__ as its own: no
	// setter nor read-only property above it (Object.create(x), a class's instance)
	static function takesKeys(o:JsObject):Bool {
		if (o.form != Form.PLAIN || o.bits & (JsObject.PROXY | JsObject.NOT_EXTENSIBLE | JsObject.LOCKED) != 0 || o.layout != null) return false;
		var p = o.proto;
		while (p != null) {
			if (p == ObjectProto) return cleanObjProto();
			if (p.form != Form.PLAIN || p.bits & JsObject.PROXY != 0 || p.layout != null || !openShape(p.shape)) return false;
			p = p.proto;
		}
		return true;
	}

	// (Object.assign(target, ...sources) of `n` arguments runs no code and throws nothing: an ordinary object that takes
	// any key, whose own properties are data ones, and plain objects of data properties without __proto__, or nothing)
	public static function assignsQuietly(target:Dynamic, a:Dynamic, b:Dynamic, n:Int):Bool {
		if (n < 1 || !Std.isOfType(target, JsObject) || !(target : JsObject).shape.plain || !takesKeys(target)) return false;
		inline function quiet(s:Dynamic):Bool
			return s == null || same(s, undef()) || Std.isOfType(s, JsObject) && isPlainFast(s) && (s : JsObject).shape.slotOf("__proto__") < 0;
		return (n < 2 || quiet(a)) && (n < 3 || quiet(b));
	}

	// Object.assign's one source
	static function assign(target:JsObject, s:JsObject):Void {
		if (!isPlainFast(s)) {
			for (k in ownPropertyKeys(s)) if (liveOwn(s, k)) put(target, k, get(s, k));
			return;
		}
		var from = s.shape, ks = from.keys;
		if (ks.length == 0) return;
		var fast = takesKeys(target);
		if (fast && target.shape == Shapes.object && from.slotOf("__proto__") < 0) {
			target.shape = copyShape(from);
			target.copySlotsFrom(s);
			if (target.watched) Shapes.epoch++;
			return;
		}
		for (i in 0...ks.length) {
			var k = ks[i];
			// (a setter may have changed the source, or what is above the target)
			if (s.shape != from) {
				if (liveOwn(s, k)) put(target, k, get(s, k));
				continue;
			}
			var v:Dynamic = s.getSlot(i);
			if (!fast || k == "__proto__") {
				put(target, k, v);
				fast = false;
				continue;
			}
			var ts = target.shape, ti = ts.slotOf(k);
			if (ti < 0) target.add(k, v, 0, Shapes.KEYS, false);
			else if (ts.attrs[ti] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) target.setSlot(ti, v);
			else {
				put(target, k, v);
				fast = false;
			}
		}
	}

	static var hiddenEpoch = -1;

	// (Object.prototype has nothing for-in gives)
	static function hiddenProto():Bool {
		if (Shapes.epoch == hiddenEpoch) return true;
		var op = ObjectProto;
		if (op.proto != null || op.layout != null || op.bits & JsObject.PROXY != 0) return false;
		var keys = op.shape.keys, attrs = op.shape.attrs;
		for (i in 0...keys.length) if (keys[i] != null && attrs[i] & Attr.HIDDEN == 0 && !Symbols.isSymbolKey(keys[i])) return false;
		Shapes.watch(op, null);
		hiddenEpoch = Shapes.epoch;
		return true;
	}

	// (the last prototype chains found with nothing for-in gives, their objects watched: good while Shapes.epoch
	// is; an array among them, Array.prototype's, looked at each time: an element is no shape change)
	static final bareFrom = new haxe.ds.Vector<JsObject>(4);
	static final bareArray = new haxe.ds.Vector<JsArray>(4);
	static var bareEpoch = -1;
	static var bareNext = 0;

	// a prototype chain from p with nothing for-in gives (an instance's of a constructor or a class whose
	// prototype's methods are hidden, an array's): no enumerable string key, no element, no proxy
	public static function bareChain(p:Null<JsObject>):Bool {
		if (p == null) return true;
		if (Shapes.epoch != bareEpoch) {
			for (i in 0...4) bareFrom[i] = null;
			bareEpoch = Shapes.epoch;
		}
		for (i in 0...4) if (bareFrom[i] == p) return bareArray[i] == null || bareArray[i].length == 0;
		if (p == ObjectProto) return hiddenProto();
		var q = p, arr:Null<JsArray> = null;
		while (q != null) {
			if (q.bits & JsObject.PROXY != 0 || q.layout != null) return false;
			if (q.form == Form.ARRAY && arr == null && (cast q : JsArray).length == 0) arr = cast q;
			else if (q.form != Form.PLAIN) return false;
			var keys = q.shape.keys, attrs = q.shape.attrs;
			for (i in 0...keys.length) if (keys[i] != null && attrs[i] & (Attr.HIDDEN | Attr.PRIVATE) == 0 && !Symbols.isSymbolKey(keys[i])) return false;
			q = q.proto;
		}
		Shapes.watch(p, null);
		if (Shapes.epoch != bareEpoch) return true;
		var i = bareNext++ & 3;
		bareFrom[i] = p;
		bareArray[i] = arr;
		return true;
	}

	// an object whose for-in keys are its shape's
	public static function forInPlain(o:JsObject):Bool
		return isPlainFast(o) && bareChain(o.proto);

	// Object
	static function setupObject():Void {
		var o = ObjectProto;
		Named.only("hasOwnProperty", fixed(o, "hasOwnProperty", 1, (t, a0:Dynamic, _, _) -> {
			var k = key(a0);
			return hasOwnKey(toObject(t), k);}));
		Named.only("isPrototypeOf", fixed(o, "isPrototypeOf", 1, (t, a0:Dynamic, _, _) -> {
			var v = a0;
			if (!isObject(v)) return false;
			t = toObject(t);
			var p = prototypeOf(v);
			while (p != null) {
				if (p == t) return true;
				p = prototypeOf(p);
			}
			return false;}));
		Named.only("propertyIsEnumerable", fixed(o, "propertyIsEnumerable", 1, (t, a0:Dynamic, _, _) -> {
			var k = key(a0), obj = toObject(t);
			return hasOwnKey(obj, k) && enumerableOwn(obj, k);}));
		fixed(o, "toString", 0, (t, _, _, _) -> objectToString(t));
		Named.only("toLocaleString", fixed(o, "toLocaleString", 0, (t, _, _, _) -> callMethod(t, "toString", [])));
		fixed(o, "valueOf", 0, (t, _, _, _) -> toObject(t));
		o.setOwn("__proto__", new Accessor(native("get __proto__", 0, (t, _, _) -> {
			return prototypeOf(toObject(t));}), native("set __proto__", 1, (t, a, _) -> {
					if (t == null || same(t, undef())) error("TypeError", "Object.prototype.__proto__ called on null or undefined");
					setPrototype(t, arg(a, 0));
					return undef();})), Attr.HIDDEN);
		// (Annex B's)
		Named.only(["__defineGetter__", "__defineSetter__"], for (name in ["get", "set"]) fixed(o, name == "get" ? "__defineGetter__" : "__defineSetter__", 2, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var obj = toObject(t);
			if (!isCallable(a1)) error("TypeError", describe(a1) + " is not a function");
			defineProperty(obj, key(a0), object([name, "enumerable", "configurable"], [a1, true, true]));
			return undef();}));
		Named.only(["__lookupGetter__", "__lookupSetter__"], for (name in ["get", "set"]) fixed(o, name == "get" ? "__lookupGetter__" : "__lookupSetter__", 1, (t, a0:Dynamic, _, _) -> {
			var obj = toObject(t), k = key(a0);
			while (obj != null) {
				var d = descriptor(obj, k);
				if (!same(d, undef())) return get(d, name);
				obj = prototypeOf(obj);
			}
			return undef();}));
		var c:JsFunction = null;
		c = constructor("Object", 1, o, (t, a, nt) -> {
			// (a subclass's super(): its own instance, whatever it is given)
			if (nt != undef() && nt != c) return new JsObject(protoFrom(nt, ObjectProto));
			var v = arg(a, 0);
			return v == null || v == undef() ? new JsObject(ObjectProto) : toObject(v);});
		Named.only("keys", fixed(c, "keys", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			if (isPlainFast(o)) {
				var ks = o.shape.keys, out = sized(ks.length);
				for (i in 0...ks.length) out[i] = ks[i];
				return array(out);
			}
			return array([for (k in keys(o)) k]);
		}));
		Named.only("values", fixed(c, "values", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			if (isPlainFast(o)) {
				var out = sized(o.shape.keys.length);
				for (i in 0...out.length) out[i] = o.getSlot(i);
				return array(out);
			}
			return array([for (k in ownKeys(o, false)) if (liveOwn(o, k)) get(o, k)]);
		}));
		Named.only("entries", fixed(c, "entries", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			if (isPlainFast(o)) {
				var ks = o.shape.keys, out = sized(ks.length);
				for (i in 0...ks.length) out[i] = array([ks[i], o.getSlot(i)]);
				return array(out);
			}
			return array([for (k in ownKeys(o, false)) if (liveOwn(o, k)) array([k, get(o, k)])]);
		}));
		Named.only("assign", method(c, "assign", 2, (_, a, _) -> {
			var target = toObject(arg(a, 0));
			for (i in 1...a.length) {
				var source:Dynamic = a[i];
				if (source != null && source != undef()) assign(target, toObject(source));
			}
			return target;
		}));
		Named.only("fromEntries", fixed(c, "fromEntries", 1, (_, a0:Dynamic, _, _) -> {
			var o = new JsObject(ObjectProto);
			if (a0 == null || same(a0, undef())) error("TypeError", Seed.text(a0) + " is not iterable");
			Steps.of(a0).each(entry -> {
				if (!isObject(entry)) error("TypeError", "Iterator value " + Seed.text(entry) + " is not an entry object");
				var k = get(entry, 0), v = get(entry, 1);
				defineOwn(o, key(k), v);
			});
			return o;}));
		Named.only("hasOwn", fixed(c, "hasOwn", 2, (_, a0:Dynamic, a1:Dynamic, _) -> hasOwnKey(toObject(a0), key(a1))));
		Named.only("is", fixed(c, "is", 2, (_, a0:Dynamic, a1:Dynamic, _) -> sameValue(a0, a1)));
		Named.only("getPrototypeOf", fixed(c, "getPrototypeOf", 1, (_, a0:Dynamic, _, _) -> prototypeOf(toObject(a0))));
		Named.only("setPrototypeOf", fixed(c, "setPrototypeOf", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var o = a0;
			var p = a1;
			if (p != null && !isObject(p)) error("TypeError", "Object prototype may only be an Object or null: " + Seed.text(p));
			setPrototype(o, p);
			return o;}));
		Named.only("create", fixed(c, "create", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var p = a0;
			if (p != null && !isObject(p)) error("TypeError", "Object prototype may only be an Object or null: " + Seed.text(p));
			var o = new JsObject(p);
			if (a1 != undef()) defineProperties(o, a1);
			return o;}));
		Named.only("defineProperty", fixed(c, "defineProperty", 3, (_, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			var o = a0;
			if (!isObject(o)) error("TypeError", "Object.defineProperty called on non-object");
			defineProperty(o, key(a1), a2);
			return o;}));
		Named.only("defineProperties", fixed(c, "defineProperties", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var o = a0;
			if (!isObject(o)) error("TypeError", "Object.defineProperties called on non-object");
			defineProperties(o, a1);
			return o;}));
		Named.only("getOwnPropertyNames", fixed(c, "getOwnPropertyNames", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			var names:Array<Dynamic> = [for (k in ownPropertyKeys(o)) if (!Symbols.isSymbolKey(k)) k];
			return array(names);}));
		Named.only("getOwnPropertySymbols", fixed(c, "getOwnPropertySymbols", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			var symbols:Array<Dynamic> = [for (k in ownPropertyKeys(o)) if (Symbols.isSymbolKey(k) && Symbols.fromKey(k) != null) Symbols.fromKey(k)];
			return array(symbols);}));
		Named.only("getOwnPropertyDescriptor", fixed(c, "getOwnPropertyDescriptor", 2, (_, a0:Dynamic, a1:Dynamic, _) -> descriptor(toObject(a0), key(a1))));
		Named.only("getOwnPropertyDescriptors", fixed(c, "getOwnPropertyDescriptors", 1, (_, a0:Dynamic, _, _) -> {
			var o = toObject(a0);
			var r = new JsObject(ObjectProto);
			for (k in ownPropertyKeys(o)) {
				var d = descriptor(o, k);
				if (!same(d, undef())) r.setOwn(k, d);
			}
			return r;}));
		Named.only("freeze", fixed(c, "freeze", 1, (_, a0:Dynamic, _, _) -> {
			integrity(a0, true);
			return a0;}));
		Named.only("seal", fixed(c, "seal", 1, (_, a0:Dynamic, _, _) -> {
			integrity(a0, false);
			return a0;}));
		Named.only("preventExtensions", fixed(c, "preventExtensions", 1, (_, a0:Dynamic, _, _) -> {
			if (isObject(a0) && !Exotics.preventExtensions(a0)) error("TypeError", "'preventExtensions' on proxy: trap returned falsish");
			return a0;}));
		Named.only("isFrozen", fixed(c, "isFrozen", 1, (_, a0:Dynamic, _, _) -> testIntegrity(a0, true)));
		Named.only("isSealed", fixed(c, "isSealed", 1, (_, a0:Dynamic, _, _) -> testIntegrity(a0, false)));
		Named.only("isExtensible", fixed(c, "isExtensible", 1, (_, a0:Dynamic, _, _) -> isObject(a0) && Exotics.isExtensible(a0)));
		Named.only("groupBy", fixed(c, "groupBy", 2, (_, a0:Dynamic, a1:Dynamic, _) -> groupBy(a0, a1, false)));
	}

	// (an own enumerable property now: reading another may have changed it)
	static function liveOwn(o:JsObject, k:String):Bool return Exotics.is(o) ? enumerableOwn(o, k) : hasOwnKey(o, k) && enumerableOwn(o, k);

	static function groupBy(items:Dynamic, fn:Dynamic, isMap:Bool):Dynamic {
		if (items == null || items == undef()) return error("TypeError", "Grouping requires an iterable");
		var f = callback(fn), i:Float = 0;
		var result:JsObject = isMap ? new JsMap(MapProto, false) : new JsObject(null);
		Steps.of(items).each(value -> {
			var k = call2(f, undef(), value, i++);
			var list:JsArray;
			if (isMap) {
				var map:JsMap = cast result;
				if (mapIndex(map, k) < 0) mapPut(map, k, array([]));
				list = map.values[mapIndex(map, k)];
			} else {
				var name = key(k);
				if (!result.hasOwn(name)) result.setOwn(name, array([]));
				list = result.getOwn(name);
			}
			setIndex(list, list.length, value);
		});
		return result;
	}

	public static function objectToString(t:Dynamic):String {
		if (t == undef()) return "[object Undefined]";
		if (t == null) return "[object Null]";
		var o = toObject(t), builtin = Exotics.isArray(o) ? "Array" : isCallable(o) ? "Function" : "Object";
		if (builtin == "Object" && !Exotics.is(o) || o.tag() == "Arguments") {
			var p:Dynamic = o.hasOwn(PRIMITIVE) ? o.getOwn(PRIMITIVE) : null;
			builtin = Std.isOfType(p, String) ? "String" : Std.isOfType(p, Bool) ? "Boolean" : isNumber(p) ? "Number" : switch o.tag() {
				case "Error" | "Date" | "RegExp" | "Arguments": o.tag();
				case _: "Object";
			}
		}
		var tag = getKey(o, Symbols.toStringTag, o);
		return "[object " + (Std.isOfType(tag, String) ? tag : builtin) + "]";
	}

	// All own keys (strings in order, then symbols), hidden ones included.
	public static function ownPropertyKeys(o:JsObject):Array<String> {
		if (o.bits & JsObject.PROXY != 0) return Exotics.keys(o);
		var symbols:Array<String> = [];
		var numeric:Array<String> = [];
		if (Std.isOfType(o, JsArray)) {
			var a:JsArray = cast o;
			if (a.nums != null) for (i in 0...a.nums.length) numeric.push(Std.string(i));
			else for (i in 0...a.items.length) if (!same(a.items[i], hole)) numeric.push(Std.string(i));
		}
		else if (o.form == Form.TYPED) for (i in 0...(cast o : TypedArrays.JsTypedArray).length()) numeric.push(Std.string(i));
		else if (o.form == Form.INDEXED) for (i in 0...Indexed.length(o)) numeric.push(Std.string(i));
		var dense = numeric.length;
		var other:Array<String> = [];
		if (o.ownNames() != null) for (n in o.ownNames()) if (Symbols.isSymbolKey(n)) symbols.push(n); else if (index(n) >= 0) numeric.push(n); else other.push(n);
		if (numeric.length > dense) numeric.sort((x, y) -> {
			var a = index(x), b = index(y);
			return a < b ? -1 : a > b ? 1 : 0;});
		var extra:Array<String> = o.form == Form.INDEXED ? Indexed.names(o) : [];
		if (Std.isOfType(o, JsArray)) extra.push("length");
		if (Std.isOfType(o, JsFunction)) {
			for (k in ["length", "name"]) if (!o.hasOwn(k) && hasOwnKey(o, k)) extra.push(k);
		}
		return numeric.concat(extra).concat(other).concat(symbols);
	}

	public static function descriptor(o:JsObject, k:String):Dynamic {
		if (o.bits & JsObject.PROXY != 0) return Exotics.own(o, k);
		if (!hasOwnKey(o, k)) return undef();
		var d = new JsObject(ObjectProto);
		var attribute = o.attr(k);
		var v:Dynamic = o.hasOwn(k) ? o.getOwn(k) : get(o, k);
		var virtual = !o.hasOwn(k);
		if (Std.isOfType(v, Accessor)) {
			var acc:Accessor = v;
			d.setOwn("get", acc.getter == null ? undef() : acc.getter);
			d.setOwn("set", acc.setter == null ? undef() : acc.setter);
		}
		else {
			d.setOwn("value", v);
			d.setOwn("writable", virtual ? (o.form == Form.TYPED || Std.isOfType(o, JsArray) && (k != "length" || (cast o : JsArray).lengthWritable) || k == "prototype") : attribute & (Attr.READONLY | Attr.FROZEN) == 0);
		}
		var indexed = virtual && (o.form == Form.INDEXED || o.form == Form.TYPED);
		var named = virtual && o.form == Form.INDEXED && index(k) < 0;
		d.setOwn("enumerable", virtual ? (Std.isOfType(o, JsArray) && k != "length" || indexed && !named) : attribute & Attr.HIDDEN == 0);
		d.setOwn("configurable", virtual ? (Std.isOfType(o, JsFunction) && k != "prototype" || Std.isOfType(o, JsArray) && k != "length" || indexed) : attribute & Attr.LOCKED == 0);
		return d;
	}

	static function defineProperties(o:JsObject, props:Dynamic):Void {
		var p = toObject(props);
		var entries = [for (k in ownPropertyKeys(p)) if (enumerableOwn(p, k)) {key: k, desc: propertyDescriptor(get(p, k))}];
		for (entry in entries) applyDescriptor(o, entry.key, entry.desc, true);
	}

	// ToPropertyDescriptor reads each present field once, in order, before
	// applying any part of the descriptor.
	static function propertyDescriptor(v:Dynamic):JsObject {
		if (!isObject(v)) return error("TypeError", "Property description must be an object: " + Seed.text(v));
		var d = new JsObject(ObjectProto);
		for (k in ["enumerable", "configurable", "value", "writable", "get", "set"]) if (has(v, k)) {
			var x:Dynamic = get(v, k);
			switch k {
				case "value": d.setOwn(k, x);
				case "get", "set":
					if (!same(x, undef()) && !isCallable(x)) error("TypeError", "Invalid descriptor " + k + "ter: " + Seed.text(x));
					d.setOwn(k, x);
				case _: d.setOwn(k, Seed.truth(x));
			}
		}
		if ((d.hasOwn("get") || d.hasOwn("set")) && (d.hasOwn("value") || d.hasOwn("writable")))
			error("TypeError", "Invalid property descriptor. Cannot both specify accessors and a value or writable attribute");
		return d;
	}

	public static function defineProperty(o:JsObject, k:String, desc:Dynamic):Void
		applyDescriptor(o, k, propertyDescriptor(desc), true);

	// [[DefineOwnProperty]] as Reflect.defineProperty and a proxy's target take it: whether it was done
	public static function defineResult(o:JsObject, k:String, desc:Dynamic):Bool
		return applyDescriptor(o, k, propertyDescriptor(desc), false);

	// CreateDataPropertyOrThrow: bypass setters and require all three attributes.
	public static function createDataProperty(o:JsObject, k:String, value:Dynamic):Void {
		var d = new JsObject(ObjectProto);
		d.setOwn("value", value);
		d.setOwn("writable", true);
		d.setOwn("enumerable", true);
		d.setOwn("configurable", true);
		applyDescriptor(o, k, d, true);
	}

	static function refused(strict:Bool, text:String):Bool {
		if (strict) error("TypeError", text);
		return false;
	}

	static function flag(d:JsObject, name:String, bit:Int, attribute:Int):Int {
		if (!d.hasOwn(name)) return attribute;
		return d.getOwn(name) ? attribute & ~bit : attribute | bit;
	}

	static function applyDescriptor(o:JsObject, k:String, d:JsObject, strict:Bool):Bool {
		if (o.bits & JsObject.PROXY != 0) {
			var ok = Exotics.define(o, k, d);
			if (!ok && strict) Exotics.fail("defineProperty", k);
			return ok;
		}
		if (o.form == Form.TYPED) {
			var i = TypedArrays.elementKey(k);
			if (i > -2) {
				// (an element is there, as it is, or it is not)
				if (!(i >= 0 && i < (cast o : TypedArrays.JsTypedArray).length()) || d.hasOwn("get") || d.hasOwn("set")
					|| Lambda.exists(["configurable", "enumerable", "writable"], n -> d.hasOwn(n) && !(d.getOwn(n) : Bool)))
					return refused(strict, "Cannot redefine property: " + k);
				if (d.hasOwn("value")) TypedArrays.elementSet(cast o, i, d.getOwn("value"));
				return true;
			}
		}
		var a:JsArray = o.form == Form.ARRAY ? cast o : null;
		var i = a == null ? -1 : index(k);
		if (a != null && k == "length") return defineLength(a, d, strict);
		if (o.form == Form.FUNCTION && !o.hasOwn(k) && hasOwnKey(o, k) && k != "prototype")
			o.setOwn(k, get(o, k), Attr.HIDDEN | Attr.READONLY);

		var shaped = o.hasOwn(k), exists = shaped || i >= 0 && hasOwnKey(o, k);
		var old = shaped ? o.attr(k) : exists ? 0 : Attr.HIDDEN | Attr.READONLY | Attr.LOCKED;
		var current = shaped ? o.getOwn(k) : exists ? get(o, i) : undef();
		var acc:Accessor = Std.isOfType(current, Accessor) ? current : null;
		var accessor = d.hasOwn("get") || d.hasOwn("set"), data = d.hasOwn("value") || d.hasOwn("writable");
		var attribute = flag(d, "enumerable", Attr.HIDDEN, old);
		attribute = flag(d, "configurable", Attr.LOCKED, attribute);
		attribute = flag(d, "writable", Attr.READONLY, attribute);

		if (old & Attr.FROZEN != 0 || exists && old & Attr.LOCKED != 0 && (
			(attribute ^ old) & (Attr.HIDDEN | Attr.LOCKED) != 0
			|| accessor && acc == null || data && acc != null
			|| acc != null && (d.hasOwn("get") && !sameValue(d.getOwn("get"), acc.getter == null ? undef() : acc.getter)
				|| d.hasOwn("set") && !sameValue(d.getOwn("set"), acc.setter == null ? undef() : acc.setter))
			|| acc == null && old & Attr.READONLY != 0 && (attribute & Attr.READONLY == 0
				|| d.hasOwn("value") && !sameValue(d.getOwn("value"), current))))
			return refused(strict, "Cannot redefine property: " + Symbols.functionName(k));
		if (!exists && !o.extensible) return refused(strict, "Cannot define property " + Symbols.functionName(k) + ", object is not extensible");
		if (i >= 0 && i >= a.length && !a.lengthWritable) return refused(strict, "Cannot extend array with a non-writable length");

		var value:Dynamic;
		if (accessor || acc != null && !data) {
			var g = d.hasOwn("get") ? d.getOwn("get") : acc == null ? null : acc.getter;
			var s = d.hasOwn("set") ? d.getOwn("set") : acc == null ? null : acc.setter;
			value = new Accessor(same(g, undef()) ? null : g, same(s, undef()) ? null : s);
			attribute &= ~Attr.READONLY;
		}
		else {
			value = d.hasOwn("value") ? d.getOwn("value") : acc != null ? undef() : current;
			if (acc != null && !d.hasOwn("writable")) attribute |= Attr.READONLY;
		}
		if (i >= 0) {
			if (!shaped && attribute == 0 && !accessor) {
				setIndex(a, i, value);
				return true;
			}
			if (exists && !shaped) a.items[Std.int(i)] = hole;
			if (i >= a.length) a.length = i + 1;
		}
		o.setOwn(k, value, attribute);
		return true;
	}

	static function defineLength(a:JsArray, d:JsObject, strict:Bool):Bool {
		var len = d.hasOwn("value") ? arrayLength(d.getOwn("value")) : a.length;
		var writable = d.hasOwn("writable") ? (d.getOwn("writable") : Bool) : a.lengthWritable;
		if (d.hasOwn("get") || d.hasOwn("set") || d.getOwn("configurable") == true || d.getOwn("enumerable") == true
			|| !a.lengthWritable && (writable || len != a.length))
			return refused(strict, "Cannot redefine property: length");
		var ok = resizeArray(a, len);
		if (!writable) a.lockLength();
		return ok || refused(strict, "Cannot truncate array with a non-configurable element");
	}

	static function integrity(v:Dynamic, freeze:Bool):Void {
		if (!isObject(v)) return;
		var o:JsObject = v;
		if (o.bits & JsObject.PROXY != 0) {
			// (SetIntegrityLevel's own way, through the traps)
			if (!Exotics.preventExtensions(o)) error("TypeError", "'preventExtensions' on proxy: trap returned falsish");
			for (k in Exotics.keys(o)) {
				var d = new JsObject(ObjectProto);
				d.setOwn("configurable", false);
				if (freeze) {
					var current = Exotics.own(o, k);
					if (same(current, undef())) continue;
					if (!has(current, "get") && !has(current, "set")) d.setOwn("writable", false);
				}
				defineProperty(o, k, d);
			}
			return;
		}
		if (!Exotics.preventExtensions(o) || o.form == Form.TYPED && (cast o : TypedArrays.JsTypedArray).length() > 0)
			error("TypeError", "Cannot " + (freeze ? "freeze" : "seal") + " array buffer views with elements");
		if (Std.isOfType(o, JsArray)) {
			// (elements move to ordinary properties, which carry attributes)
			var a:JsArray = cast o;
			var items = a.items;
			a.items = [];
			for (i in 0...items.length) if (!same(items[i], hole)) a.setOwn(Std.string(i), items[i]);
			if (freeze) a.lockLength();
		}
		materialize(o);
		if (o.ownNames() != null) for (k in o.ownNames().copy()) {
			var attribute = o.attr(k) | Attr.LOCKED;
			if (freeze && !Std.isOfType(o.getOwn(k), Accessor)) attribute |= Attr.READONLY;
			o.setOwn(k, o.getOwn(k), attribute);
		}
		o.extensible = false;
	}

	// (a function's name and length as properties of its own, to have attributes)
	static function materialize(o:JsObject):Void
		if (o.form == Form.FUNCTION) for (k in ["length", "name", "prototype"]) if (!o.hasOwn(k) && hasOwnKey(o, k) && !o.hasOwn(k)) o.setOwn(k, getNamed(o, k), Attr.HIDDEN | Attr.READONLY);

	static function testIntegrity(v:Dynamic, frozen:Bool):Bool {
		if (!isObject(v)) return true;
		var o:JsObject = v;
		if (o.bits & JsObject.PROXY != 0) {
			if (Exotics.isExtensible(o)) return false;
			for (k in Exotics.keys(o)) {
				var d = Exotics.own(o, k);
				if (same(d, undef())) continue;
				if (Seed.truth(get(d, "configurable"))) return false;
				if (frozen && !has(d, "get") && !has(d, "set") && Seed.truth(get(d, "writable"))) return false;
			}
			return true;
		}
		if (o.extensible || o.form == Form.TYPED && (cast o : TypedArrays.JsTypedArray).length() > 0) return false;
		if (Std.isOfType(o, JsArray)) {
			var a:JsArray = cast o;
			if ((a.nums != null ? a.nums.length > 0 : Lambda.exists(a.items, v -> !same(v, hole))) || frozen && a.lengthWritable) return false;
		}
		materialize(o);
		if (o.ownNames() != null) for (k in o.ownNames().copy()) {
			var attribute = o.attr(k);
			if (attribute & Attr.LOCKED == 0) return false;
			if (frozen && !Std.isOfType(o.getOwn(k), Accessor) && attribute & Attr.READONLY == 0) return false;
		}
		return true;
	}

	// Primitive wrapper objects (Object("x"), new Number(1)).
	public static function wrap(v:Dynamic):JsObject {
		var o = new JsObject(Std.isOfType(v, String) ? StringProto : Std.isOfType(v, Bool) ? BooleanProto : Std.isOfType(v, Symbols.JsSymbol) ? SymbolProto : isNumber(v) ? NumberProto : Seed.bigIntProto);
		o.setOwn(Objects.PRIMITIVE, v, Attr.HIDDEN);
		if (Std.isOfType(v, String)) {
			var s:String = v;
			for (i in 0...s.length) o.setOwn(Std.string(i), s.charAt(i), Attr.READONLY | Attr.LOCKED);
			o.setOwn("length", s.length, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		}
		return o;
	}

	// (this value of a String/Number/Boolean method: the primitive, or a wrapper's)
	public static function primitive(t:Dynamic, type:String):Dynamic {
		if (isObject(t) && (t : JsObject).hasOwn(Objects.PRIMITIVE)) t = (t : JsObject).getOwn(Objects.PRIMITIVE);
		if (Seed.typeOf(t) != type) error("TypeError", type.charAt(0).toUpperCase() + type.substr(1) + ".prototype method called on incompatible receiver " + describe(t));
		return t;
	}
}
