package helder.js;

import helder.js.Values;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;
import helder.js.Builtins.*;
import helder.js.Objects.*;
import helder.js.Arrays.*;
import helder.js.Strings.*;
import helder.js.Globals.*;

// Map, Set, WeakMap and WeakSet: their prototypes and the lookup indexes behind them.
@:access(helder.js.Builtins)
@:access(helder.js.Objects)
@:access(helder.js.Arrays)
@:access(helder.js.Strings)
@:access(helder.js.Globals)
class Collections {
	// (forEach with a compiled callback: SlotsJit.mapEach)
	public static var fastEach:Null<(JsMap, JsFunction, Dynamic) -> Bool> = null;

	// Map and Set
	static function thisMap(t:Dynamic, isSet:Bool, name:String, weak = false):JsMap {
		if (!Std.isOfType(t, JsMap) || (t : JsMap).isSet != isSet || (t : JsMap).weak != weak) error("TypeError", "Method " + (weak ? "Weak" : "") + (isSet ? "Set" : "Map") + ".prototype." + name + " called on incompatible receiver " + Inspect.inspect(t));
		return t;
	}

	// (keys are compared with SameValueZero; an index maps each key to its
	// slot: strings by themselves, other primitives by an encoding, objects
	// and symbols by identity)
	static function mapIndex(m:JsMap, k:Dynamic):Int {
		var i:Null<Int>;
		if (Std.isOfType(k, String)) i = m.stringIndex == null ? null : m.stringIndex.get(k);
		else if (integer(k)) i = m.intIndex == null ? null : m.intIndex.get(Std.int((k : Float)));
		else {
			var id = mapKey(k);
			if (id != null) i = m.primitiveIndex == null ? null : m.primitiveIndex.get(id);
			else i = m.objectIndex == null ? null : m.objectIndex.get(k);
		}
		return i == null ? -1 : i;
	}

	// (a number of 32 bits without a fraction, -0 as 0: SameValueZero's)
	static inline function integer(k:Dynamic):Bool {
		if (!isNumber(k)) return false;
		var n:Float = k;
		return n >= -2147483648.0 && n <= 2147483647.0 && Std.int(n) == n;
	}

	static function mapKey(k:Dynamic):String {
		if (isNumber(k)) {
			var n:Float = k;
			return Math.isNaN(n) ? "NaN" : "n" + Seed.numberText(n == 0 ? 0 : n);
		}
		if (k == undef()) return "u";
		if (k == null) return "l";
		if (Std.isOfType(k, Bool)) return k ? "t" : "f";
		return null;
	}

	static function mapIndexSet(m:JsMap, k:Dynamic, slot:Null<Int>):Void {
		if (Std.isOfType(k, String)) {
			if (slot == null) m.stringIndex.remove(k) else MapIndex.strings(m).set(k, slot);
			return;
		}
		if (integer(k)) {
			if (slot == null) m.intIndex.remove(Std.int((k : Float))) else MapIndex.ints(m).set(Std.int((k : Float)), slot);
			return;
		}
		var id = mapKey(k);
		if (id != null) {
			if (slot == null) m.primitiveIndex.remove(id) else MapIndex.primitives(m).set(id, slot);
		}
		else if (slot == null) m.objectIndex.remove(k) else MapIndex.objects(m).set(k, slot);
	}

	public static function mapGetInt(m:JsMap, k:Int):Dynamic {
		if (m.intIndex == null) return undef();
		var i = m.intIndex.get(k);
		return i == null ? undef() : m.values[i];
	}

	public static inline function mapHasInt(m:JsMap, k:Int):Bool {
		return m.intIndex != null && m.intIndex.exists(k);
	}

	public static function mapPutInt(m:JsMap, k:Int, v:Dynamic):JsMap {
		var idx = MapIndex.ints(m);
		var i = idx.get(k);
		if (i != null) {
			if (!m.isSet) m.values[i] = v;
			return m;
		}
		var slot = m.keys.length;
		var fk:Dynamic = (k : Float);
		m.keys.push(fk);
		m.values.push(m.isSet ? fk : v);
		m.active.push(true);
		m.count++;
		idx.set(k, slot);
		return m;
	}

	public static function mapGetStr(m:JsMap, k:String):Dynamic {
		if (m.stringIndex == null) return undef();
		var i = m.stringIndex.get(k);
		return i == null ? undef() : m.values[i];
	}

	public static inline function mapHasStr(m:JsMap, k:String):Bool {
		return m.stringIndex != null && m.stringIndex.exists(k);
	}

	public static function mapPutStr(m:JsMap, k:String, v:Dynamic):JsMap {
		var idx = MapIndex.strings(m);
		var i = idx.get(k);
		if (i != null) {
			if (!m.isSet) m.values[i] = v;
			return m;
		}
		var slot = m.keys.length;
		m.keys.push(k);
		m.values.push(m.isSet ? (k : Dynamic) : v);
		m.active.push(true);
		m.count++;
		idx.set(k, slot);
		return m;
	}

	public static function mapPut(m:JsMap, k:Dynamic, v:Dynamic):JsMap {
		if (Std.isOfType(k, String)) return mapPutStr(m, cast k, v);
		if (integer(k)) return mapPutInt(m, Std.int((k : Float)), v);
		if (isNumber(k) && Seed.numeric(k) == 0) k = 0.0;
		if (m.isSet) v = k;
		var i = mapIndex(m, k);
		if (i >= 0) {
			m.values[i] = v;
			return m;
		}
		var slot = m.keys.length;
		m.keys.push(k);
		m.values.push(v);
		m.active.push(true);
		m.count++;
		mapIndexSet(m, k, slot);
		return m;
	}

	static function mapDelete(m:JsMap, k:Dynamic):Bool {
		var i = mapIndex(m, k);
		if (i < 0) return false;
		m.active[i] = false;
		m.keys[i] = undef();
		m.values[i] = undef();
		m.count--;
		mapIndexSet(m, k, null);
		return true;
	}

	// getOrInsert and getOrInsertComputed
	static function upsert(p:JsObject, weak:Bool):Void {
		Named.only("getOrInsert", fixed(p, "getOrInsert", 2, (t, k:Dynamic, v:Dynamic, _) -> {
			var m = thisMap(t, false, "getOrInsert", weak);
			if (weak && !Weaks.holdable(k)) error("TypeError", "Invalid value used as weak map key");
			var i = mapIndex(m, k);
			if (i >= 0) return m.values[i];
			mapPut(m, k, v);
			return v;}));
		Named.only("getOrInsertComputed", fixed(p, "getOrInsertComputed", 2, (t, k:Dynamic, f:Dynamic, _) -> {
			var m = thisMap(t, false, "getOrInsertComputed", weak);
			if (weak && !Weaks.holdable(k)) error("TypeError", "Invalid value used as weak map key");
			callback(f);
			if (isNumber(k) && Seed.numeric(k) == 0) k = 0.0;
			var i = mapIndex(m, k);
			if (i >= 0) return m.values[i];
			// (put after the call: its own insertion of the key is replaced)
			var v = call1(f, undef(), k);
			mapPut(m, k, v);
			return v;}));
	}

	// a new collection's values, each given to its adder
	static function fill(m:JsMap, adder:Dynamic, source:Dynamic):Void {
		callback(adder);
		Steps.of(source).each(v -> {
			if (m.isSet) {
				call1(adder, m, v);
				return;
			}
			if (!isObject(v)) error("TypeError", "Iterator value " + Seed.text(v) + " is not an entry object");
			var k = get(v, 0);
			call2(adder, m, k, get(v, 1));
		});
	}

	static function setupCollections():Void {
		Named.only(["Map", "Set"], for (isSet in [false, true]) {
			var p = isSet ? SetProto : MapProto;
			var name = isSet ? "Set" : "Map";
			var c = constructor(name, 0, p, (_, a, nt) -> {
				if (nt == undef()) error("TypeError", "Constructor " + name + " requires 'new'");
				var m = new JsMap(protoFrom(nt, p), isSet);
				var source = arg(a, 0);
				if (source != undef() && source != null) {
					var adder = get(m, isSet ? "add" : "set");
					fill(m, adder, source);
				}
				return m;
			});
			getter(c, Symbols.species, t -> t);
			Named.only("get", fixed(p, "get", 1, (t, a0:Dynamic, _, _) -> {
				var m = thisMap(t, isSet, "get");
				var i = mapIndex(m, a0);
				return i < 0 ? undef() : m.values[i];}));
			if (!isSet) upsert(p, false);
			Named.only("has", fixed(p, "has", 1, (t, a0:Dynamic, _, _) -> mapIndex(thisMap(t, isSet, "has"), a0) >= 0));
			if (isSet) fixed(p, "add", 1, (t, a0:Dynamic, _, _) -> mapPut(thisMap(t, true, "add"), a0, a0));
			else Named.only("set", fixed(p, "set", 2, (t, a0:Dynamic, a1:Dynamic, _) -> mapPut(thisMap(t, false, "set"), a0, a1)));
			Named.only("delete", fixed(p, "delete", 1, (t, a0:Dynamic, _, _) -> mapDelete(thisMap(t, isSet, "delete"), a0)));
			Named.only("clear", fixed(p, "clear", 0, (t, _, _, _) -> {
				var m = thisMap(t, isSet, "clear");
				for (i in 0...m.active.length) m.active[i] = false;
				m.count = 0;
				MapIndex.clear(m);
				return undef();}));
			Named.only("forEach", fixed(p, "forEach", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
				var m = thisMap(t, isSet, "forEach");
				var f = callback(a0);
				if (fastEach != null && Std.isOfType(f, JsFunction) && fastEach(m, f, a1)) return undef();
				var i = 0;
				while (i < m.keys.length) {
					if (m.active[i]) call3(f, a1, m.values[i], m.keys[i], m);
					i++;
				}
				return undef();}));
			getter(p, "size", t -> {
				return thisMap(t, isSet, "size").count;});
			var iteratorProto = isSet ? SetIteratorProto : MapIteratorProto;
			Named.only("keys", fixed(p, "keys", 0, (t, _, _, _) -> new JsIterator(iteratorProto, thisMap(t, isSet, "keys"), isSet ? "values" : "keys")));
			Named.only("entries", fixed(p, "entries", 0, (t, _, _, _) -> new JsIterator(iteratorProto, thisMap(t, isSet, "entries"), "entries")));
			var values = native("values", 0, (t, _, _) -> new JsIterator(iteratorProto, thisMap(t, isSet, "values"), "values"));
			p.setOwn("values", values, Attr.HIDDEN);
			if (isSet) p.setOwn("keys", values, Attr.HIDDEN);
			p.setOwn(Symbols.iterator, isSet ? values : p.getOwn("entries"), Attr.HIDDEN);
			p.setOwn(Symbols.toStringTag, name, Attr.HIDDEN | Attr.READONLY);
			if (!isSet) fixed(c, "groupBy", 2, (_, a0:Dynamic, a1:Dynamic, _) -> groupBy(a0, a1, true));
		});
		// (weak collections hold their keys strongly)
		Named.only(["WeakMap", "WeakSet"], for (name in ["WeakMap", "WeakSet"]) {
			var isSet = name == "WeakSet";
			var p = new JsObject(ObjectProto);
			function key(k:Dynamic):Dynamic {
				if (!Weaks.holdable(k)) error("TypeError", "Invalid value used " + (isSet ? "in weak set" : "as weak map key"));
				return k;
			}
			Named.only("has", fixed(p, "has", 1, (t, a0:Dynamic, _, _) -> {
				var m = thisMap(t, isSet, "has", true);
				return mapIndex(m, a0) >= 0;}));
			Named.only("delete", fixed(p, "delete", 1, (t, a0:Dynamic, _, _) -> {
				var m = thisMap(t, isSet, "delete", true);
				return mapDelete(m, a0);}));
			if (isSet) fixed(p, "add", 1, (t, a0:Dynamic, _, _) -> mapPut(thisMap(t, true, "add", true), key(a0), a0));
			else {
				upsert(p, true);
				Named.only("get", fixed(p, "get", 1, (t, a0:Dynamic, _, _) -> {
					var m = thisMap(t, false, "get", true);
					var i = mapIndex(m, a0);
					return i < 0 ? undef() : m.values[i];}));
				Named.only("set", fixed(p, "set", 2, (t, a0:Dynamic, a1:Dynamic, _) -> mapPut(thisMap(t, false, "set", true), key(a0), a1)));
			}
			p.setOwn(Symbols.toStringTag, name, Attr.HIDDEN | Attr.READONLY);
			constructor(name, 0, p, (_, a, nt) -> {
				if (nt == undef()) error("TypeError", "Constructor " + name + " requires 'new'");
				var m = new JsMap(protoFrom(nt, p), isSet);
				m.weak = true;
				if (arg(a, 0) != undef() && arg(a, 0) != null) fill(m, get(m, isSet ? "add" : "set"), a[0]);
				return m;
			});
		});
	}
}

// (Map and Set lookup indexes, created on first use)
class MapIndex {
	public static function strings(m:JsMap):Map<String, Int> {
		if (m.stringIndex == null) m.stringIndex = [];
		return m.stringIndex;
	}

	public static function primitives(m:JsMap):Map<String, Int> {
		if (m.primitiveIndex == null) m.primitiveIndex = [];
		return m.primitiveIndex;
	}

	public static function ints(m:JsMap):haxe.ds.IntMap<Int> {
		if (m.intIndex == null) m.intIndex = new haxe.ds.IntMap();
		return m.intIndex;
	}

	public static function objects(m:JsMap):haxe.ds.ObjectMap<Dynamic, Int> {
		if (m.objectIndex == null) m.objectIndex = new haxe.ds.ObjectMap();
		return m.objectIndex;
	}

	public static function clear(m:JsMap):Void {
		m.stringIndex = null;
		m.primitiveIndex = null;
		m.intIndex = null;
		m.objectIndex = null;
	}
}
