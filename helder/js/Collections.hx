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
	public static function mapIndex(m:JsMap, k:Dynamic):Int {
		var i:Null<Int>;
		if (Std.isOfType(k, String)) return MapIndex.findStr(m, k);
		else if (integer(k)) return MapIndex.findInt(m, Std.int((k : Float)));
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
		if (Std.isOfType(k, String) || integer(k)) {
			if (slot == null) MapIndex.remove(m, k) else throw "MapIndex.add";
			return;
		}
		var id = mapKey(k);
		if (id != null) {
			if (slot == null) m.primitiveIndex.remove(id) else MapIndex.primitives(m).set(id, slot);
		}
		else if (slot == null) m.objectIndex.remove(k) else MapIndex.objects(m).set(k, slot);
	}

	public static function mapGetInt(m:JsMap, k:Int):Dynamic {
		var i = MapIndex.findInt(m, k);
		return i < 0 ? undef() : m.values[i];
	}

	public static inline function mapHasInt(m:JsMap, k:Int):Bool
		return MapIndex.findInt(m, k) >= 0;

	public static function mapPutInt(m:JsMap, k:Int, v:Dynamic):JsMap {
		var i = MapIndex.putInt(m, k);
		if (i >= 0) {
			if (!m.isSet) m.values[i] = v;
			return m;
		}
		var fk:Dynamic = (k : Float);
		m.keys.push(fk);
		m.values.push(m.isSet ? fk : v);
		m.active.push(true);
		m.count++;
		return m;
	}

	public static function mapGetStr(m:JsMap, k:String):Dynamic {
		var i = MapIndex.findStr(m, k);
		return i < 0 ? undef() : m.values[i];
	}

	public static inline function mapHasStr(m:JsMap, k:String):Bool
		return MapIndex.findStr(m, k) >= 0;

	public static function mapPutStr(m:JsMap, k:String, v:Dynamic):JsMap {
		var i = MapIndex.putStr(m, k);
		if (i >= 0) {
			if (!m.isSet) m.values[i] = v;
			return m;
		}
		m.keys.push(k);
		m.values.push(m.isSet ? (k : Dynamic) : v);
		m.active.push(true);
		m.count++;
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

	public static function mapDelete(m:JsMap, k:Dynamic):Bool {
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
// (strings and 32-bit integers: an index open-addressed by linear probing, pairs of the key's hash and its slot + 1, 0
// an empty pair and -1 a removed one's, grown and rebuilt from the entries when half its pairs are taken)
@:access(helder.js.Collections)
class MapIndex {
	static inline function mix(h:Int):Int {
		h *= 0x9E3779B1;
		return h ^ (h >>> 16);
	}

	static inline function strHash(k:String):Int
		return mix(hxmc.rt.Str.strHash(k));

	static inline function intHash(k:Int):Int
		return mix(k ^ 0x7F4A7C15);

	public static function findStr(m:JsMap, k:String):Int {
		var ix = m.index;
		if (ix == null) return -1;
		var h = strHash(k), mask = (ix.length >> 1) - 1, i = h & mask;
		while (true) {
			var e = ix[2 * i + 1];
			if (e == 0) return -1;
			if (e > 0 && ix[2 * i] == h) {
				var x:Dynamic = m.keys[e - 1];
				if (Kind.string(x) && (x : String) == k) return e - 1;
			}
			i = (i + 1) & mask;
		}
	}

	public static function findInt(m:JsMap, k:Int):Int {
		var ix = m.index;
		if (ix == null) return -1;
		var h = intHash(k), mask = (ix.length >> 1) - 1, i = h & mask;
		while (true) {
			var e = ix[2 * i + 1];
			if (e == 0) return -1;
			if (e > 0 && ix[2 * i] == h) {
				var x:Dynamic = m.keys[e - 1];
				if (Kind.number(x) && (x : Float) == k) return e - 1;
			}
			i = (i + 1) & mask;
		}
	}

	// (the key's slot, else -1 and the index names the slot it is appended at, m.keys.length)
	public static function putStr(m:JsMap, k:String):Int {
		if (m.index == null || 2 * (m.filled + 1) > m.index.length >> 1) grow(m);
		var ix = m.index, h = strHash(k), mask = (ix.length >> 1) - 1, i = h & mask;
		while (true) {
			var e = ix[2 * i + 1];
			if (e == 0) break;
			if (e > 0 && ix[2 * i] == h) {
				var x:Dynamic = m.keys[e - 1];
				if (Kind.string(x) && (x : String) == k) return e - 1;
			}
			i = (i + 1) & mask;
		}
		ix[2 * i] = h;
		ix[2 * i + 1] = m.keys.length + 1;
		m.filled++;
		return -1;
	}

	public static function putInt(m:JsMap, k:Int):Int {
		if (m.index == null || 2 * (m.filled + 1) > m.index.length >> 1) grow(m);
		var ix = m.index, h = intHash(k), mask = (ix.length >> 1) - 1, i = h & mask;
		while (true) {
			var e = ix[2 * i + 1];
			if (e == 0) break;
			if (e > 0 && ix[2 * i] == h) {
				var x:Dynamic = m.keys[e - 1];
				if (Kind.number(x) && (x : Float) == k) return e - 1;
			}
			i = (i + 1) & mask;
		}
		ix[2 * i] = h;
		ix[2 * i + 1] = m.keys.length + 1;
		m.filled++;
		return -1;
	}

	public static function remove(m:JsMap, k:Dynamic):Void {
		var ix = m.index;
		if (ix == null) return;
		var isStr = Kind.string(k);
		var h = isStr ? strHash(k) : intHash(Std.int((k : Float))), mask = (ix.length >> 1) - 1, i = h & mask;
		while (true) {
			var e = ix[2 * i + 1];
			if (e == 0) return;
			if (e > 0 && ix[2 * i] == h) {
				var x:Dynamic = m.keys[e - 1];
				if (isStr ? Kind.string(x) && (x : String) == (k : String) : Kind.number(x) && (x : Float) == (k : Float)) {
					ix[2 * i + 1] = -1;
					return;
				}
			}
			i = (i + 1) & mask;
		}
	}

	// (room for twice the live keys this index has, removed ones dropped)
	static function grow(m:JsMap):Void {
		var live = 0;
		var old = m.index;
		if (old != null) for (j in 0...old.length >> 1) if (old[2 * j + 1] > 0) live++;
		var cap = 8;
		while (cap < 4 * (live + 1)) cap <<= 1;
		var ix = new haxe.ds.Vector<Int>(2 * cap, 0);
		var mask = cap - 1;
		if (old != null) for (j in 0...old.length >> 1) {
			var e = old[2 * j + 1];
			if (e <= 0) continue;
			var h = old[2 * j], i = h & mask;
			while (ix[2 * i + 1] != 0) i = (i + 1) & mask;
			ix[2 * i] = h;
			ix[2 * i + 1] = e;
		}
		m.index = ix;
		m.filled = live;
	}

	public static function primitives(m:JsMap):Map<String, Int> {
		if (m.primitiveIndex == null) m.primitiveIndex = [];
		return m.primitiveIndex;
	}

	public static function objects(m:JsMap):haxe.ds.ObjectMap<Dynamic, Int> {
		if (m.objectIndex == null) m.objectIndex = new haxe.ds.ObjectMap();
		return m.objectIndex;
	}

	public static function clear(m:JsMap):Void {
		m.index = null;
		m.filled = 0;
		m.primitiveIndex = null;
		m.objectIndex = null;
	}
}
