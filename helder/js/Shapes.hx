package helder.js;

import helder.js.Values;

// An object's own properties beyond a typed class's fields: their keys in
// insertion order, each the slot of its value in the object's `slots`, and
// their attributes (Values.Attr). Objects given the same keys in the same
// order with the same attributes share a shape (V8's maps, JSC's
// structures), each made once from its parent by a transition, so a site
// that read a property of one reads it of the others by comparing shapes
// (Sites). A key is its string: hxmc's strings keep their hash, and ==
// compares their addresses and lengths first.
//
// A dictionary shape is an object's own, changed in place (an object of
// many keys, or one a key was deleted from, as V8's). Its deleted keys stay
// as null slots until they are many. Sites cache one whose keys have not
// changed for a while (settled: a class's static members, a prototype): the
// object gets another, of the same lists, before what they saw ends (moved).
class Shape {
	static var nextId = 0;
	public final id:Int = ++nextId;
	public final parent:Null<Shape>;
	// (the root it grew from: which kind of object it is a shape of)
	public final root:Shape;
	// (a dictionary's: the root of the shapes it came from)
	public var base:Null<Shape> = null;
	// (a typed class's instances': their fields, Layout.root's descendants')
	public final layout:Null<Layout>;
	public final keys:Array<Null<String>>;
	public final attrs:Array<Int>;
	public final dict:Bool;
	// (every property an enumerable, writable, configurable data property of a
	// string key: what a spread copies as it is)
	public final plain:Bool;
	// (1 where slot 0 is a data property `prototype`: a constructor's, where compiled `new` finds its prototype)
	public final ctorProto:Int;
	// (its keys the program does not see: Attr.PRIVATE's)
	var secret:Int;
	// (a lookup table: a shape of many keys, a dictionary's)
	var index:Null<Map<String, Int>> = null;
	var deleted = 0;
	// (a dictionary's: moved when a slot it has changes meaning, a key
	// deleted, its slots compacted, an attribute changed; adding one keeps
	// the others: a cache of a slot by this shape checks it)
	public var version = 0;
	// (a dictionary's: what sites have seen of it, SLOTS and what it has not)
	public var seen = 0;
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	// (its id among the last lookups, another once a dictionary's keys change, and the lookups since they did)
	public var lookup:Int;
	var quiet = 0;
	#end
	// (its keys quoted for JSON.stringify, with the colon: made at its first)
	public var json:Null<Array<String>> = null;
	// (an index among its keys, so its keys' order is not OwnPropertyKeys': 0 not known yet, 1 no, 2 yes)
	var indexes = 0;
	// (its children: the first inline, up to TRANS_ARRAY in flat arrays before a Map)
	var nextKey:Null<String> = null;
	var nextAttr = 0;
	var next:Null<Shape> = null;
	var transKeys:Null<Array<String>> = null;
	var transAttrs:Null<Array<Int>> = null;
	var transShapes:Null<Array<Shape>> = null;
	var nexts:Null<Map<String, Shape>> = null;
	var children = 0;

	public static inline var SLOTS = 1;
	public static inline var ABSENT = 2;
	static inline var SCAN = 8;
	static inline var TRANS_ARRAY = 6;

	public function new(parent:Null<Shape>, keys:Array<Null<String>>, attrs:Array<Int>, dict:Bool, plain:Bool, ?layout:Layout) {
		this.parent = parent;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		lookup = id;
		#end
		root = parent == null ? this : parent.root;
		this.layout = parent == null ? layout : parent.layout;
		this.keys = keys;
		this.attrs = attrs;
		this.dict = dict;
		this.plain = plain;
		ctorProto = !dict && keys.length > 0 && keys[0] == "prototype" && attrs[0] & Attr.ACCESSOR == 0 ? 1 : 0;
		secret = parent == null ? 0 : parent.secret;
		if (!dict && attrs.length > 0 && attrs[attrs.length - 1] & Attr.PRIVATE != 0) secret++;
	}

	public function indexed():Bool {
		if (indexes == 0) indexes = Lambda.exists(keys, k -> k != null && Lib.index(k) >= 0) ? 2 : 1;
		return indexes == 2;
	}

	// (the number of slots, deleted ones included)
	public inline function size():Int return keys.length;

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	// (the last lookups of all shapes, by shape and the key's hash, the keys a shape has not too)
	public static inline var LOOKUPS = 8192;
	// interleaved [lookup, slot] pairs so shape id and slot share one cache line
	public static final lookupMeta = new haxe.ds.Vector<Int>(LOOKUPS * 2);
	public static final lookupKeys = new haxe.ds.Vector<String>(LOOKUPS);

	// (a string keeps its hash in its header, 0 until asked for)
	@:hxmc.unsafe static inline function hashOf(k:String):Int
		return hxmc.unsafe.Mem.getI32(hxmc.unsafe.Mem.addr(k), -4);

	@:hxmc.unsafe static inline function sameRef(a:String, b:String):Bool
		return hxmc.unsafe.Mem.addr(a) == hxmc.unsafe.Mem.addr(b);

	public function slotOf(k:String):Int {
		var n = keys.length;
		if (n == 0 || k == null) return -1;
		if (n == 1) {
			var k0 = keys[0];
			return k0 != null && (sameRef(k0, k) || k0 == k) ? 0 : -1;
		}
		var h = hashOf(k);
		if (h == 0) h = hxmc.rt.Str.strHash(k);
		// (a prototype of many members changes no more; an object used as a map does)
		if (dict && quiet < 16) {
			quiet++;
			if (quiet < 2) return findHash(k, h);
		}
		var i = (h ^ (lookup * 31) ^ (h >>> 13)) & (LOOKUPS - 1);
		var i2 = i << 1;
		if (lookupMeta[i2] == lookup) {
			var lk = lookupKeys[i];
			if (sameRef(lk, k) || (hashOf(lk) == h && lk == k)) return lookupMeta[i2 | 1];
		}
		var slot = findHash(k, h);
		lookupMeta[i2] = lookup;
		lookupKeys[i] = k;
		lookupMeta[i2 | 1] = slot;
		return slot;
	}

	function findHash(k:String, h:Int):Int {
		if (index != null) {
			var i = index.get(k);
			return i == null ? -1 : i;
		}
		var ks = keys, n = ks.length;
		if (n > SCAN) {
			var m = new Map<String, Int>();
			for (i in 0...n) {
				var ki = ks[i];
				if (ki != null) m.set(ki, i);
			}
			index = m;
			var hit = m.get(k);
			return hit == null ? -1 : hit;
		}
		var i = 0;
		while (i < n) {
			var ki = ks[i];
			if (ki != null) {
				if (sameRef(ki, k)) return i;
				var kh = hashOf(ki);
				if ((kh == 0 || kh == h) && ki == k) return i;
			}
			i++;
		}
		return -1;
	}

	inline function changed():Void {
		if (quiet == 0) return;
		quiet = 0;
		lookup = ++nextId;
	}

	public inline function settled():Bool return !dict || quiet >= 16;
	#else
	public inline function slotOf(k:String):Int return find(k);

	inline function changed():Void {}

	public inline function settled():Bool return !dict;
	#end

	function find(k:String):Int {
		if (index != null) {
			var i = index.get(k);
			return i == null ? -1 : i;
		}
		var ks = keys, n = ks.length;
		if (n > SCAN) {
			var m = new Map<String, Int>();
			for (i in 0...n) {
				var ki = ks[i];
				if (ki != null) m.set(ki, i);
			}
			index = m;
			var hit = m.get(k);
			return hit == null ? -1 : hit;
		}
		var i = 0;
		while (i < n) {
			if (ks[i] == k) return i;
			i++;
		}
		return -1;
	}

	static inline function transTag(k:String, attr:Int):String
		return attr == 0 ? k : k + "\x00" + attr;

	// the shape with one more key, or null where an object goes to a
	// dictionary (bounded: a key the program's text does not name, whose
	// shapes are bounded by their number of children)
	public function with(k:String, attr:Int, limit:Int, bounded:Bool):Null<Shape> {
		if (next != null) {
			if (nextKey == k && nextAttr == attr) return next;
			if (transKeys != null) {
				var i = 0, n = transKeys.length;
				while (i < n) {
					if (transKeys[i] == k && transAttrs[i] == attr) return transShapes[i];
					i++;
				}
			}
			else if (nexts != null) {
				var hit = nexts.get(transTag(k, attr));
				if (hit != null) return hit;
			}
		}
		if (keys.length >= limit || bounded && children >= (parent == null ? Shapes.ROOT_CHILDREN : Shapes.CHILDREN)) return null;
		var s = new Shape(this, keys.concat([k]), attrs.concat([attr]), false, plain && attr == 0 && !Symbols.isSymbolKey(k));
		children++;
		if (next == null) {
			nextKey = k;
			nextAttr = attr;
			next = s;
		}
		else if (nexts != null) {
			nexts.set(transTag(k, attr), s);
		}
		else if (transKeys == null) {
			transKeys = [k];
			transAttrs = [attr];
			transShapes = [s];
		}
		else if (transKeys.length < TRANS_ARRAY) {
			transKeys.push(k);
			transAttrs.push(attr);
			transShapes.push(s);
		}
		else {
			var m:Map<String, Shape> = [];
			for (i in 0...transKeys.length) m.set(transTag(transKeys[i], transAttrs[i]), transShapes[i]);
			m.set(transTag(k, attr), s);
			nexts = m;
			transKeys = null;
			transAttrs = null;
			transShapes = null;
		}
		return s;
	}

	// a dictionary of the same keys, its own
	public function dictionary():Shape {
		var d = new Shape(null, keys.copy(), attrs.copy(), true, false, layout);
		d.base = root;
		d.deleted = deleted;
		d.secret = secret;
		return d;
	}

	// what a dictionary's object has before a change that ends what sites saw
	public function moved(ends:Int):Shape {
		if (seen & ends == 0) return this;
		var d = new Shape(null, keys, attrs, true, false, layout);
		d.base = base;
		d.index = index;
		d.deleted = deleted;
		d.secret = secret;
		d.version = version;
		return d;
	}

	// (a dictionary's changes, in place)
	public function add(k:String, attr:Int):Void {
		changed();
		if (index != null) index.set(k, keys.length);
		keys.push(k);
		attrs.push(attr);
		if (attr & Attr.PRIVATE != 0) secret++;
	}

	public function delete(i:Int):Void {
		version++;
		changed();
		if (index != null) index.remove(keys[i]);
		keys[i] = null;
		if (attrs[i] & Attr.PRIVATE != 0) secret--;
		deleted++;
	}

	// (a dictionary's slots, deleted ones dropped, when they are half: the values' order with them)
	public function compact(obj:JsObject):Bool {
		if (deleted < 8 || deleted * 2 < keys.length) return false;
		version++;
		changed();
		var j = 0;
		var oldLen = keys.length;
		for (i in 0...oldLen) if (keys[i] != null) {
			if (j != i) {
				keys[j] = keys[i];
				attrs[j] = attrs[i];
				obj.setSlot(j, obj.getSlot(i));
			}
			j++;
		}
		var clearEnd = oldLen < JsObject.INLINE ? oldLen : JsObject.INLINE;
		for (k in j...clearEnd) obj.setSlot(k, null);
		keys.resize(j);
		attrs.resize(j);
		if (j <= JsObject.INLINE) obj.slots = null;
		else obj.slots.resize(j - JsObject.INLINE);
		deleted = 0;
		index = null;
		return true;
	}

	// its keys in order (null without any)
	public function names():Null<Array<String>> {
		if (keys.length == 0) return null;
		if (deleted == 0 && secret == 0) return cast keys;
		var out = [for (i in 0...keys.length) if (keys[i] != null && attrs[i] & Attr.PRIVATE == 0) keys[i]];
		return out.length == 0 ? null : out;
	}
}

class Shapes {
	// (a site's shape before it has one: no object's)
	public static final none = new Shape(null, [], [], false, true);
	// the roots: ordinary objects, and those with own properties of their
	// own (an array's elements and length, a function's name, length and
	// prototype, a typed array's elements), so a shape says which an object is
	public static final object = root();
	public static final array = root();
	public static final func = root();
	public static final typed = root();
	// (a primitive receiver's, at a site: no object's)
	public static final string = root();
	public static final number = root();
	public static final boolean = root();
	// (changed whenever an object a site read through, a prototype, changes
	// its keys or its prototype: the sites' records of what they found
	// beyond the receiver hold while it is the same)
	// (kept: SlotsJit finds it by its symbol, which no DCE sees; on every
	// native target, since a module typed for the host (SlotsJit's) can link
	// into a build that names its target)
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	@:keep @:hxmc.export("helder_shapes_epoch")
	#end
	public static var epoch = 0;

	// (an object of more keys is a dictionary; one given keys by computed
	// names sooner: an object used as a map, V8's limit for keyed stores)
	public static inline var KEYS = 128;
	public static inline var KEYED = 32;
	// (a shape with more children: objects built from it in many ways, a map's keys)
	public static inline var CHILDREN = 64;
	public static inline var ROOT_CHILDREN = 1024;

	public static function root(?layout:Layout):Shape return new Shape(null, [], [], false, true, layout);

	// an object literal's final shape: its keys in order (distinct, from ordinary objects' root)
	public static function literal(keys:Array<String>):Shape {
		var s = object;
		for (k in keys) {
			var n = s.with(k, 0, KEYS, false);
			if (n == null) return null;
			s = n;
		}
		return s;
	}

	// the shape of these keys with these attributes from a root, else null
	public static function replay(root:Shape, keys:Array<Null<String>>, attrs:Array<Int>):Null<Shape> {
		var s = root;
		for (i in 0...keys.length) {
			s = s.with(keys[i], attrs[i], KEYS, true);
			if (s == null) return null;
		}
		return s;
	}

	// (from x's prototype to holder, or to the end: x's lookups through them recorded)
	public static function watch(from:Null<JsObject>, holder:Null<JsObject>):Void {
		var p = from;
		while (p != null) {
			p.watched = true;
			if (p == holder) return;
			p = p.proto;
		}
	}
}
