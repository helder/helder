import Rt.*;
import Rt.W;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// A shape: an object's class, prototype and property layout. Objects hold its
// id in their first word (tagged as an int: id | cls << 24), never a pointer,
// so compiled code compares shapes by an immediate that no collection moves.
class Shape {
	public static var all:Array<Shape> = [];

	public var id:Int;
	public var cls:Int;
	public var proto:W; // (an object, or null)
	public var keys:Array<String>;
	public var index:Map<String, Int>;
	public var next:Map<String, Shape> = new Map();
	public var base:Int; // the first property's word
	public var cap:Int; // inline property words
	// (a prototype's own: no other object has it, and adding to it, or replacing
	// a function in it, changes the epoch, which prototype hits in inline caches
	// check; its writes all go by setProp)
	public var isProto(default, set):Bool = false;
	// (its layout: shapes of the same class, keys, base and capacity share one,
	// whatever their prototype, so an own property is at the same offset in
	// all of them; a prototype's is its own. Also in layoutTable, by id)
	public var layout = -1;
	// (a dictionary: one object's own, past DICT_AT keys, which adds keys in
	// place rather than through a new shape each, whose keys and index would
	// copy all the earlier ones: an object used as a map. Its keys' offsets
	// never change, so caches of its own slots stay right; absent keys are
	// not cached for it, nor are transitions)
	public var dict = false;
	// (by key index, true where not enumerable; null where all are)
	public var hidden:Array<Bool> = null;
	public static var DICT_AT = 32;

	// Field representations (--field-reps): per inline property, what its word
	// may hold, part of the layout. SMI: an int32 as an int word only; DBL: a
	// number, always as a double's word (ints converted); TAGGED: any value.
	// A representation only ever widens, and never in place: a store that does
	// not fit makes a replacement shape (and layout) for the shape that added
	// the property, the old one and its descendants deprecated, the parent's
	// transition redirected; the storing object migrates now, others when the
	// runtime next touches them (update, migrate). An object of a deprecated
	// shape still holds what its reps say, so code compiled against it stays
	// right (V8's map deprecation). Prototypes and dictionaries: all TAGGED.
	public static var fieldReps = false;
	public static inline var SMI = 1;
	public static inline var DBL = 2;
	public static inline var TAGGED = 3;
	// (--raw-fields: a DBL field held raw, its slot a reference to a box of its
	// own, a type-22 array of one double (notes/RAWFIELDS-E37.md); where a
	// layout's DBL would be: a plain object's inline property, not a
	// prototype's or a dictionary's. Class and capacity are part of the
	// layout, so a transition family agrees on where)
	public static inline var RAW = 4;
	public static var rawFields = false;
	public inline function rawAt(i:Int):Bool return rawFields && reps != null && i < reps.length && reps[i] == RAW;
	// (r for property i of a shape of class cls and capacity cap: a DBL made RAW where it may be)
	static inline function norm(r:Int, cls:Int, cap:Int, i:Int):Int
		return r == DBL && rawFields && cls == Obj.OBJECT && i < cap ? RAW : r;
	// (by key index, inline or in the overflow array; null: all TAGGED)
	public var reps:Array<Int> = null;
	// (the shape this one was added from, and its key in that one's next)
	public var parent:Shape = null;
	public var parentKey:String = null;
	public var deprecated = false;
	var replacement:Shape = null;
	// (Obj.arrayDblRoot's: its elements raw doubles, a layout of its own;
	// Obj.arrayNewRoot's: an empty array not yet of either kind)
	public var dblElems(default, null) = false;
	public var newElems(default, null) = false;

	public inline function rep(i:Int):Int return reps == null || i >= reps.length ? TAGGED : reps[i];

	public static var layoutTable:Ptr = Ptr.nil();
	static var layouts:Map<String, Int> = new Map();
	static var nLayouts = 1; // (0: no shape's, as the table's unwritten words read)
	public static inline var MAX_SHAPES = 1 << 24;

	function set_isProto(v:Bool):Bool {
		isProto = v;
		setLayout();
		return v;
	}

	function setLayout() {
		if (layoutTable.isNull()) layoutTable = helder.js.eval.jit.JitMem.allocOffHeap(4 * MAX_SHAPES);
		if (isProto || dict) layout = nLayouts++ else {
			var k = cls + "|" + base + "|" + cap + "|" + keys.join("\x00");
			if (reps != null) k += "|" + reps.join(",");
			if (dblElems) k += "|dbl";
			if (newElems) k += "|new";
			var l = layouts.get(k);
			if (l == null) layouts.set(k, l = nLayouts++);
			layout = l;
		}
		Mem.setI32(layoutTable, id * 4, layout);
	}
	// (the shape of objects constructed with this one, a prototype, as theirs)
	public var instRoot:Shape;
	// (the shape of functions with this one as their prototype: derived classes)
	public var fnRoot:Shape;
	// (an error's: objects of this shape have [[ErrorData]] (20.5.1.1), which
	// Object.prototype.toString reports; kept by every shape derived from it)
	public var errorData = false;
	// (the shape of errors constructed with this one, a prototype, as theirs)
	public var errRoot:Shape;
	// (a function shape's own "prototype" property index, -1 until looked up:
	// [[Construct]] reads it without a key lookup)
	public var ctorIdx = -1;

	public function new(cls:Int, proto:W, keys:Array<String>, base:Int, cap:Int, dict = false, reps:Array<Int> = null) {
		this.dict = dict;
		if (reps != null && !dict) {
			var typed = false;
			for (r in reps) if (r != TAGGED) typed = true;
			if (typed) this.reps = reps;
		}
		this.cls = cls;
		this.proto = proto;
		this.keys = keys;
		this.base = base;
		this.cap = cap;
		index = new Map();
		for (i in 0...keys.length) index.set(keys[i], i);
		id = all.length;
		all.push(this);
		if (id >= MAX_SHAPES) throw "jit2: too many shapes";
		setLayout();
	}

	// the shape of packed double arrays of prototype proto (no keys, never a
	// prototype, never added to: Obj.generalize first)
	public static function dblArray(proto:W):Shape {
		var s = new Shape(Obj.ARRAY, proto, [], 4, 2);
		s.dblElems = true;
		s.setLayout();
		return s;
	}

	// the shape of a new empty array (words, none yet), until its first
	// element or any other use (no keys, never a prototype: Obj.settle first)
	public static function newArray(proto:W):Shape {
		var s = new Shape(Obj.ARRAY, proto, [], 4, 2);
		s.newElems = true;
		s.setLayout();
		return s;
	}

	public inline function word():I64 return INT_TAG | ((cls << 24 | id : I64) & 0xFFFFFFFF);

	// (this shape's hidden flags with one more key's)
	function hiddenWith(hide:Bool):Array<Bool> {
		if (hidden == null && !hide) return null;
		var h = hidden == null ? [for (_ in keys) false] : hidden.copy();
		h.push(hide);
		return h;
	}

	public inline function enumerable(i:Int):Bool return hidden == null || !hidden[i];

	// (rep: the new property's, where this adds a shape for it; an existing
	// transition's is whatever it has: the caller widens it if need be)
	public function add(key:String, hide = false, rep = TAGGED):Shape {
		if (dblElems || newElems) throw "jit2: internal: a property added to a double or new array's shape";
		if (dict) {
			if (hide || hidden != null) {
				if (hidden == null) hidden = [for (_ in keys) false];
				hidden.push(hide);
			}
			index.set(key, keys.length);
			keys.push(key);
			return this;
		}
		if (!isProto && keys.length >= DICT_AT) {
			var d = new Shape(cls, proto, keys.concat([key]), base, cap, true);
			d.hidden = hiddenWith(hide);
			d.instRoot = instRoot;
			d.fnRoot = fnRoot;
			d.errRoot = errRoot;
			d.errorData = errorData;
			return d;
		}
		var nk = hide ? "\x01" + key : key;
		var s = next.get(nk);
		if (s == null) {
			var r = null;
			if (fieldReps && !isProto && (reps != null || rep != TAGGED)) {
				r = [for (i in 0...keys.length) this.rep(i)];
				r.push(norm(rep == RAW ? DBL : rep, cls, cap, keys.length));
			}
			s = new Shape(cls, proto, keys.concat([key]), base, cap, false, r);
			s.hidden = hiddenWith(hide);
			s.isProto = isProto;
			s.instRoot = instRoot;
			s.fnRoot = fnRoot;
			s.errRoot = errRoot;
			s.errorData = errorData;
			s.parent = this;
			s.parentKey = nk;
			next.set(nk, s);
		}
		return s;
	}

	// (the representation a value needs, the narrowest; and two's join)
	public static function repOf(w:W):Int return isInt(w) ? SMI : isNum(w) ? DBL : TAGGED;

	// (RAW as DBL: a DBL result where either was RAW is RAW, the same index
	// of the same family)
	public static inline function join(a:Int, b:Int):Int {
		var raw = a == RAW || b == RAW;
		if (a == RAW) a = DBL;
		if (b == RAW) b = DBL;
		var r = a == b ? a : a == TAGGED || b == TAGGED ? TAGGED : DBL;
		return raw && r == DBL ? RAW : r;
	}

	public static inline function fits(r:Int, w:W):Bool return r == TAGGED || (r == DBL || r == RAW ? isNum(w) : isInt(w));

	// (w as a field of representation r holds it, w fitting r)
	public static inline function encode(r:Int, w:W):W
		return r == DBL && isInt(w) ? W.of(Mem.f64Bits((w.bits().toInt() : Float)) + DBL_OFF) : w;

	// the shape that replaces this one with property i at least of rep r (this
	// one's own where it already is): the shape that added i replaced, its
	// descendants (this one among them) deprecated
	public function widen(i:Int, r:Int):Shape {
		if (join(rep(i), r) == rep(i)) return this;
		var o = this;
		while (o.keys.length > i + 1) o = o.parent;
		var p = o.parent;
		var nr = [for (j in 0...o.keys.length) o.rep(j)];
		nr[i] = norm(join(nr[i], r), o.cls, o.cap, i);
		var o2 = new Shape(o.cls, o.proto, o.keys, o.base, o.cap, false, nr);
		o2.hidden = o.hidden;
		o2.instRoot = o.instRoot;
		o2.fnRoot = o.fnRoot;
		o2.errRoot = o.errRoot;
		o2.errorData = o.errorData;
		o2.parent = p;
		o2.parentKey = o.parentKey;
		p.next.set(o.parentKey, o2);
		o.deprecate();
		return update();
	}

	function deprecate() {
		deprecated = true;
		for (c in next) c.deprecate();
	}

	// the shape an object of this one migrates to: this one where current,
	// else its keys, in order, from the nearest current ancestor, each at least
	// of the rep it has here
	public function update():Shape {
		if (!deprecated) return this;
		if (replacement != null && !replacement.deprecated) return replacement;
		var a = parent;
		while (a.deprecated) a = a.parent;
		var t = a;
		for (j in a.keys.length...keys.length) {
			var hide = !enumerable(j);
			t = t.add(keys[j], hide, rep(j)).widen(j, rep(j));
		}
		return replacement = t;
	}
}

// Objects: arrays of words (hxmc's type 25, every word scanned by the collector).
@:hxmc.unsafe(gc)
class Obj {
	public static inline var OBJECT = 0;
	// (above 0x7F: a shape word's byte 3, the class, can then never match a
	// string's, the top byte of its int32 length, so a reference whose byte 3 is
	// FUNCTION is a function without a test of its type: Jit.callJs)
	public static inline var FUNCTION = 0x81;
	public static inline var ARRAY = 2;

	// words: 0 the shape, 1 the overflow properties (an array of words, or 0)
	public static inline var W_SHAPE = 0;
	public static inline var W_OVF = 1;
	// functions: 2 the entry (a code address), 3 the Fn's index (an int), 4 the
	// captured variables (an array of cells)
	public static inline var W_ENTRY = 2;
	public static inline var W_FN = 3;
	public static inline var W_ENV = 4;
	public static inline var W_HOME = 5; // (the object a method's super refers from, or null)
	// arrays: 2 the elements (an array of words), 3 the length (an int)
	public static inline var W_ELEMS = 2;
	public static inline var W_LEN = 3;

	public static inline var T_WORDS = 25;

	public static var objectProto:W;
	public static var functionProto:W;
	public static var arrayProto:W;
	public static var plainRoot:Shape;
	public static var fnRoot:Shape;
	public static var arrayRoot:Shape;
	// (--dbl-arrays: packed arrays of raw doubles, their elements hxmc's
	// type 22, which the collector never scans; arrayRoot's otherwise)
	public static var arrayDblRoot:Shape;
	// (--dbl-arrays: an empty array made by a literal [] or a built-in, the
	// only kind that becomes double, at its first element: an array of
	// arrayRoot, which compiled code may have proved one, never does)
	public static var arrayNewRoot:Shape;
	public static var dblArrays = false;
	public static inline var T_F64S = 22; // (hxmc.rt.Types.naType(AK_F64))

	// (a word of the roots area: a count, changed where a prototype gains a property)
	public static var epochAddr:Ptr;
	public static var epochRoot:Int;

	// the megamorphic cache: MEGA entries of [shape word, offset | key id << 32,
	// holder or 0, epoch] (a read cache's entry layout) by hash of shape and key,
	// for reads whose sites saw more shapes than their entries
	public static inline var MEGA = 1024;
	public static var megaRoot:Int;
	// (a roots word holding a one-word object, undefined: absent properties' holder)
	public static var absentRoot:Int;
	static var keyIds:Map<String, Int> = new Map();
	static var nKeys = 0;
	// (an entry's offset word's high half: 0xFFFF then the key's number, so
	// the word reads as a tagged int to the collector, which scans the roots)
	public static inline var KEY_TAG = 0xFFFF0000;

	// a property name's number (1, 2, ...: in the order compiled code first
	// names them) where below 2^16, its key in the megamorphic table; else 0, none
	public static function megaKey(k:String):Int {
		var id = keyIds.get(k);
		if (id == null) keyIds.set(k, id = ++nKeys);
		return id < 0x10000 ? id : 0;
	}

	public static inline function megaIndex(sw:Int, key:Int):Int return (sw * 0x9E3779B1 + key * 0x85EBCA77) >>> 22;

	// (no object's: the shape word inline caches key a string receiver by,
	// whose properties are String.prototype's)
	public static var strShape:Shape;

	public static function init() {
		// (a tagged int: the collector scans the roots and every cache entry's copy)
		epochRoot = root(W.of(INT_TAG | 1));
		epochAddr = rootAddr(epochRoot);
		absentRoot = root(W.of(HOLE));
		megaRoot = root(W.of(HOLE));
		for (_ in 1...MEGA * 4) root(W.of(HOLE));
		var absent = words(1);
		Mem.setI64(absent.ptr(), 0, UNDEF);
		Mem.setI64(rootAddr(absentRoot), 0, absent.bits());
		objectProto = alloc(new Shape(OBJECT, special(NULL), [], 2, 6));
		makeProto(objectProto);
		strShape = new Shape(OBJECT, special(NULL), [], 2, 0);
		plainRoot = new Shape(OBJECT, objectProto, [], 2, 6);
		shapeOf(objectProto).instRoot = plainRoot;
		functionProto = alloc(plainRoot);
		makeProto(functionProto);
		fnRoot = new Shape(FUNCTION, functionProto, [], 6, 3);
		arrayProto = alloc(plainRoot);
		makeProto(arrayProto);
		arrayRoot = new Shape(ARRAY, arrayProto, [], 4, 2);
		arrayDblRoot = Shape.dblArray(arrayProto);
		arrayNewRoot = Shape.newArray(arrayProto);
		if (dblArrays) dblWord = arrayDblRoot.word();
		if (dblArrays) newWord = arrayNewRoot.word();
	}

	// o, used as a prototype, given a shape of its own (the same layout)
	public static function makeProto(o:W) {
		settle(o);
		var s = shapeOf(o);
		if (s.isProto) return;
		var n = new Shape(s.cls, s.proto, s.keys, s.base, s.cap);
		n.hidden = s.hidden;
		n.errorData = s.errorData;
		n.isProto = true;
		if (Shape.rawFields) retag(o, s, n);
		Mem.setI64(o.ptr(), 0, n.word());
		bumpEpoch();
	}

	public static inline function bumpEpoch() Mem.setI64(epochAddr, 0, Mem.getI64(epochAddr, 0) + 1);

	// the shape of a function whose prototype is proto (an object: a derived
	// class's constructor, its parent class)
	public static function fnRootFor(proto:W):Shape {
		makeProto(proto);
		var ps = shapeOf(proto);
		if (ps.fnRoot == null) ps.fnRoot = new Shape(FUNCTION, proto, [], 6, 3);
		return ps.fnRoot;
	}

	// a plain object of prototype proto (an object or null)
	public static function newWithProto(proto:W):W {
		if (Obj.isObj(proto)) return alloc(rootFor(proto));
		if (nullRoot == null) nullRoot = new Shape(OBJECT, special(NULL), [], 2, 6);
		return alloc(nullRoot);
	}

	static var nullRoot:Null<Shape>;
	public static var instCap = 6; // a plain object's inline words (--inst-cap)
	// (a read cache entry's holder for an own property in the overflow array:
	// no reference, the offset is into the object's word 1's array)
	public static inline var OVF_OWN:I64 = 1;
	// (a read cache entry's holder for an own raw field (--raw-fields): no
	// reference; its epoch never current, so generic reads take it to the
	// runtime, and only reads specialized to its layout read the box in place)
	public static inline var RAW_OWN:I64 = 2;
	// (an entry's holder for an own property: in the object's words, its box, or its overflow array)
	public static inline function ownHolder(h:I64):Bool return h == (0 : I64) || h == OVF_OWN || h == RAW_OWN;

	// the shape of a plain object whose prototype is proto (an object)
	public static function rootFor(proto:W):Shape {
		makeProto(proto);
		var ps = shapeOf(proto);
		if (ps.instRoot == null) ps.instRoot = new Shape(OBJECT, proto, [], 2, instCap);
		return ps.instRoot;
	}

	// (an error's, with [[ErrorData]]: the Error constructors' objects, 20.5.1.1)
	public static function errorRootFor(proto:W):Shape {
		makeProto(proto);
		var ps = shapeOf(proto);
		if (ps.errRoot == null) {
			ps.errRoot = new Shape(OBJECT, proto, [], 2, instCap);
			ps.errRoot.errorData = true;
		}
		return ps.errRoot;
	}

	public static inline function words(n:Int):W return W.obj(Mem.alloc(n, T_WORDS, 1));

	public static function alloc(s:Shape):W {
		var o = words(s.base + s.cap);
		Mem.setI64(o.ptr(), 0, s.word());
		return o;
	}

	public static inline function shapeOf(w:W):Shape return Shape.all[Mem.getI32(w.ptr(), 0) & 0xFFFFFF];

	public static inline function clsOf(w:W):Int return (Mem.getI32(w.ptr(), 0) >> 24) & 0xFF;

	public static function newPlain():W return alloc(plainRoot);

	public static inline function isObj(w:W):Bool return isRef(w) && typeOf(w) == T_WORDS;

	public static inline function isFn(w:W):Bool return isObj(w) && clsOf(w) == FUNCTION;

	// a function object of entry e (a code address) and Fn index fn
	public static function newFn(entry:Ptr, fn:Int, env:W):W {
		var o = alloc(fnRoot);
		Mem.setI64(o.ptr(), W_ENTRY * 8, entry.toI64());
		Mem.setI64(o.ptr(), W_FN * 8, ofInt(fn).bits());
		setWord(o, W_ENV * 8, env);
		Mem.setI64(o.ptr(), W_HOME * 8, NULL);
		return o;
	}

	// ---- properties
	public static inline function length(a:W):Int return Mem.getI32(a.ptr(), -4);

	public static function getOwn(w:W, s:Shape, i:Int):W {
		// (a raw field: its box's double, as a word: NaN canonical)
		if (s.rawAt(i)) return ofNum(Mem.getF64(Ptr.ofI64(Mem.getI64(w.ptr(), (s.base + i) * 8)), 0));
		if (i < s.cap) return W.of(Mem.getI64(w.ptr(), (s.base + i) * 8));
		return W.of(Mem.getI64(Ptr.ofI64(Mem.getI64(w.ptr(), 8)), (i - s.cap) * 8));
	}

	// (o's property i of shape s set to v; the shape already o's)
	static function putOwn(o:W, s:Shape, i:Int, v:W) {
		// (a raw field, its box there: the double stored in it, NaN normalized;
		// no reference stored)
		if (s.rawAt(i)) return Mem.setF64(Ptr.ofI64(Mem.getI64(o.ptr(), (s.base + i) * 8)), 0, rawOf(v));
		if (i < s.cap) return setWord(o, (s.base + i) * 8, v);
		var k = i - s.cap;
		var ovf = W.of(Mem.getI64(o.ptr(), 8));
		if (ovf.bits() == (0 : I64) || k >= length(ovf)) {
			var na = words(ovf.bits() == (0 : I64) ? 4 : length(ovf) * 2);
			if (ovf.bits() != (0 : I64)) for (j in 0...length(ovf)) setWord(na, j * 8, W.of(Mem.getI64(ovf.ptr(), j * 8)));
			setWord(o, 8, na);
			ovf = na;
		}
		setWord(ovf, k * 8, v);
	}

	// [[Get]] of a string key (no accessors yet): the value, or undefined
	public static function getProp(w:W, key:String):W {
		if (key == "prototype") ensurePrototype(w);
		while (true) {
			if (!isObj(w)) return special(UNDEF);
			// (an array's length is no slot, and an array may be a prototype)
			if (key == "length" && clsOf(w) == ARRAY) return ofInt(arrayLength(w));
			var s = shapeOf(w);
			var i = s.index.get(key);
			if (i != null) return getOwn(w, s, i);
			w = s.proto;
		}
	}

	// a function's prototype property, made where it is read first (10.2.5 MakeConstructor)
	public static function ensurePrototype(f:W) {
		if (!isFn(f) || shapeOf(f).index.exists("prototype")) return;
		var fi = Mem.getI32(f.ptr(), W_FN * 8);
		if (fi < 0 || !Jit.Fn.all[fi].code.hasPrototype) return;
		var p = newPlain();
		setProp(p, "constructor", f, true);
		setProp(f, "prototype", p, true);
	}

	// the own property key of o set to v (added where it has none)
	// (hide: added not enumerable, as built-ins' are while hideAll)
	public static var hideAll = false;

	// o's shape where current; else o migrated to its replacement (every
	// property the replacement holds as a double converted) and that
	public static function current(o:W):Shape {
		var s = shapeOf(o);
		if (!s.deprecated) return s;
		var t = s.update();
		if (s.reps != null) for (j in 0...s.reps.length)
			if (s.reps[j] == Shape.SMI && t.rep(j) == Shape.DBL) {
				var p = j < s.cap ? o.ptr() : Ptr.ofI64(Mem.getI64(o.ptr(), 8));
				var off = j < s.cap ? (s.base + j) * 8 : (j - s.cap) * 8;
				Mem.setI64(p, off, Shape.encode(Shape.DBL, W.of(Mem.getI64(p, off))).bits());
			}
		if (Shape.rawFields) retag(o, s, t);
		Mem.setI64(o.ptr(), 0, t.word());
		if (checkDbl) checkRaw(o);
		return t;
	}

	// (o's slots, held as shape s says, made as shape t, of the same keys
	// (or more), holds them, before o's header becomes t's: a raw field that t
	// does not hold raw becomes its word (NaN canonical), an inline number
	// field that t holds raw gets a box (allocating: only where the runtime
	// may collect; o is held))
	static function retag(o:W, s:Shape, t:Shape) {
		if (!Shape.rawFields || s.reps == null && t.reps == null) return;
		for (j in 0...s.keys.length) {
			if (j >= s.cap) break;
			var off = (s.base + j) * 8;
			if (s.rawAt(j) && !t.rawAt(j)) setWord(o, off, ofNum(Mem.getF64(Ptr.ofI64(Mem.getI64(o.ptr(), off)), 0)));
			else if (!s.rawAt(j) && t.rawAt(j)) newBox(o, off, W.of(Mem.getI64(o.ptr(), off)));
		}
	}

	// (o, of the shape a transition to shape word ns starts from, given the raw
	// field at off that ns adds: its box, holding the double of bits (NaN
	// already normalized), placed, then the header; allocating: compiled
	// code's transition (jit2_raw_add) and jit2_ic_write's)
	public static function addRaw(o:W, ns:I64, off:Int, bits:I64) {
		var b = W.obj(Mem.allocArray(T_F64S, 1, 1));
		Mem.setI64(b.ptr(), 0, bits);
		setWord(o, off, b);
		Mem.setI64(o.ptr(), 0, ns);
		if (checkDbl && Shape.rawFields) checkRaw(o);
	}

	// (a box holding v, a number, placed in o's slot at off: the barrier, as for any reference)
	static function newBox(o:W, off:Int, v:W) {
		if (!isNum(v)) throw "jit2: internal: a raw field of no number";
		var b = W.obj(Mem.allocArray(T_F64S, 1, 1));
		Mem.setF64(b.ptr(), 0, rawOf(v));
		setWord(o, off, b);
	}

	// (JIT2_CHECK_DBL: a raw field's slot a box, no other inline slot one)
	static function checkRaw(o:W) {
		var s = shapeOf(o);
		for (j in 0...s.keys.length) {
			if (j >= s.cap) break;
			var w = W.of(Mem.getI64(o.ptr(), (s.base + j) * 8));
			var box = isRef(w) && typeOf(w) == T_F64S;
			if (box != s.rawAt(j) || box && length(w) < 1) throw "jit2: internal: raw field " + j + " of shape " + s.id + (box ? " a box" : " no box");
		}
	}

	public static function setProp(o:W, key:String, v:W, hide = false) {
		settle(o);
		var s = current(o);
		var i = s.index.get(key);
		if (i == null) {
			if (s.isProto) bumpEpoch();
			// (--raw-fields: a new property's raw box, the earlier keys retagged)
			if (Shape.rawFields) return addRawAware(o, s, key, v, hide);
			s = s.add(key, hide || hideAll, Shape.fieldReps ? Shape.repOf(v) : Shape.TAGGED);
			i = s.keys.length - 1;
			if (!Shape.fits(s.rep(i), v)) s = s.widen(i, Shape.repOf(v));
			Mem.setI64(o.ptr(), 0, s.word());
		} else if (!Shape.fits(s.rep(i), v)) {
			// (the property widened: o's shape now deprecated, o migrated)
			s.widen(i, Shape.repOf(v));
			s = current(o);
		} else if (s.isProto && isFn(getOwn(o, s, i))) {
			// (a prototype's method replaced: code that read it, and compiled its
			// call to that function, reads again; Jit.inlineCall)
			bumpEpoch();
		}
		putOwn(o, s, i, Shape.encode(s.rep(i), v));
	}

	// (setProp's new property under --raw-fields: the earlier keys as the new
	// shape holds them (a dictionary holds none raw); a new raw field's box
	// made before the header says it is there)
	static function addRawAware(o:W, s0:Shape, key:String, v:W, hide:Bool) {
		var s = s0.add(key, hide || hideAll, Shape.fieldReps ? Shape.repOf(v) : Shape.TAGGED);
		var i = s.keys.length - 1;
		if (!Shape.fits(s.rep(i), v)) s = s.widen(i, Shape.repOf(v));
		retag(o, s0, s);
		if (s.rawAt(i)) newBox(o, (s.base + i) * 8, v);
		Mem.setI64(o.ptr(), 0, s.word());
		if (!s.rawAt(i)) putOwn(o, s, i, Shape.encode(s.rep(i), v));
		if (checkDbl) checkRaw(o);
	}

	// (for-in: the enumeration's next key that o still has, else null; no allocation)
	public static function forInNext(e:I64):I64 {
		var ew = W.of(e);
		while (true) {
			var at = Mem.getI32(ew.ptr(), 0), n = Mem.getI32(ew.ptr(), 8);
			if (at >= n) return NULL;
			Mem.setI64(ew.ptr(), 0, ofInt(at + 1).bits());
			var k = W.of(Mem.getI64(ew.ptr(), (3 + at) * 8));
			var o = W.of(Mem.getI64(ew.ptr(), 16));
			if (!isObj(o) || hasProperty(o, k.dyn())) return k.bits();
		}
	}

	// HasProperty of a string key (no exotic objects but arrays)
	static function hasProperty(o:W, k:String):Bool {
		var h = o;
		while (isObj(h)) {
			if (clsOf(h) == ARRAY) {
				if (k == "length") return true;
				var i = Lib.keyIndex(k);
				if (i >= 0 && i < arrayLength(h) && !is(W.of(Mem.getI64(elems(h).ptr(), Std.int(i) * 8)), HOLE)) return true;
			}
			var s = shapeOf(h);
			if (s.index.exists(k)) return true;
			h = s.proto;
		}
		return false;
	}

	public static function toStr(w:W):String {
		if (isFn(w)) return "function () { [native code] }";
		if (isObj(w) && clsOf(w) == ARRAY) {
			var n = arrayLength(w), parts = [];
			for (i in 0...n) {
				var e = elem(w, i);
				parts.push(is(e, UNDEF) || is(e, NULL) ? "" : Rt.toStr(e));
			}
			return parts.join(",");
		}
		return "[object Object]";
	}

	// ---- arrays: the elements (an array of words, its length the capacity; the
	// hole where none) and the length (an int32 in word 3's low half)
	public static function newArray(elems:W, n:Int):W {
		var a = alloc(arrayRoot);
		setWord(a, W_ELEMS * 8, elems);
		Mem.setI64(a.ptr(), W_LEN * 8, n);
		return a;
	}

	// an array literal's: of doubles where its first element is a double's
	// word and all are numbers (the rule of setElem's first store), else of
	// the words given
	public static function literal(e:W, n:Int):W {
		if (dblWord != (0 : I64) && n > 0) {
			var first = W.of(Mem.getI64(e.ptr(), 0)), ok = isNum(first) && !isInt(first);
			for (j in 1...n) if (ok && !isNum(W.of(Mem.getI64(e.ptr(), j * 8)))) ok = false;
			if (ok) {
				var na = W.obj(Mem.allocArray(T_F64S, n < 4 ? 4 : n, n < 4 ? 4 : n));
				var a = alloc(arrayDblRoot);
				for (j in 0...n) Mem.setF64(na.ptr(), j * 8, rawOf(W.of(Mem.getI64(e.ptr(), j * 8))));
				setWord(a, W_ELEMS * 8, na);
				Mem.setI64(a.ptr(), W_LEN * 8, n);
				Mem.setI64(a.ptr(), 0, dblWord);
				if (checkDbl) check(a);
				return a;
			}
		}
		if (n == 0 && newWord != (0 : I64)) return newEmpty(0);
		return newArray(e, n);
	}

	public static inline function arrayLength(a:W):Int return Mem.getI32(a.ptr(), W_LEN * 8);

	// the elements, as words: a double array's generalized first (the only
	// way the runtime reads an array's storage word but elem, setElem and
	// setLength, which know both kinds)
	public static inline function elems(a:W):W {
		settle(a);
		return W.of(Mem.getI64(a.ptr(), W_ELEMS * 8));
	}

	// o of arrayRoot where it is a double or new array (any object: its
	// shape word read): before a use that knows neither
	public static inline function settle(o:W) {
		var w = Mem.getI64(o.ptr(), 0);
		if (w == dblWord) generalize(o) else if (w == newWord) Mem.setI64(o.ptr(), 0, arrayRoot.word());
	}

	// a new empty array of storage for cap words: of arrayNewRoot where
	// --dbl-arrays
	public static function newEmpty(cap:Int):W {
		var a = newArray(words(cap < 4 ? 4 : cap), 0);
		if (newWord != (0 : I64)) Mem.setI64(a.ptr(), 0, newWord);
		return a;
	}

	// (a packed double array's: shape and storage agree, checked where
	// JIT2_CHECK_DBL is set)
	public static inline function isDbl(a:W):Bool return Mem.getI64(a.ptr(), 0) == dblWord;

	// (arrayDblRoot's word where --dbl-arrays, else 0, no shape's: no array is
	// then ever double)
	static var dblWord:I64 = 0;
	static var newWord:I64 = 0;

	static var checkDbl = Sys.getEnv("JIT2_CHECK_DBL") != null;

	static function check(a:W) {
		var d = isDbl(a), t = typeOf(W.of(Mem.getI64(a.ptr(), W_ELEMS * 8)));
		if (d != (t == T_F64S) || !d && t != T_WORDS) throw "jit2: internal: array storage " + t + " under shape " + shapeOf(a).id;
	}

	// (the raw double a word, a number, is held as: NaN normalized)
	static inline function rawOf(v:W):Float {
		var f = toNum(v);
		return f != f ? Mem.bitsF64(NAN_WORD - DBL_OFF) : f;
	}

	// a double array made one of words (each element boxed, NaN canonical): one
	// way, never back
	public static function generalize(a:W) {
		var n = arrayLength(a), cap = length(W.of(Mem.getI64(a.ptr(), W_ELEMS * 8)));
		var na = words(cap < 4 ? 4 : cap);
		var el = W.of(Mem.getI64(a.ptr(), W_ELEMS * 8));
		for (j in 0...n) setWord(na, j * 8, ofNum(Mem.getF64(el.ptr(), j * 8)));
		setWord(a, W_ELEMS * 8, na);
		Mem.setI64(a.ptr(), 0, arrayRoot.word());
		if (checkDbl) check(a);
	}

	// element i (in the length): undefined for a hole
	public static function elem(a:W, i:Int):W {
		if (isDbl(a)) return ofNum(Mem.getF64(Ptr.ofI64(Mem.getI64(a.ptr(), W_ELEMS * 8)), i * 8));
		var e = W.of(Mem.getI64(elems(a).ptr(), i * 8));
		return is(e, HOLE) ? special(UNDEF) : e;
	}

	public static function setElem(a:W, i:Int, v:W) {
		var n = arrayLength(a);
		if (isDbl(a)) {
			// (a number in the length or at its end: stays double; else words)
			if (isNum(v) && i <= n) {
				var el = W.of(Mem.getI64(a.ptr(), W_ELEMS * 8)), cap = length(el);
				if (i >= cap) {
					var nc = cap * 2;
					if (nc < 4) nc = 4;
					var na = W.obj(Mem.allocArray(T_F64S, nc, nc));
					el = W.of(Mem.getI64(a.ptr(), W_ELEMS * 8));
					for (j in 0...n) Mem.setF64(na.ptr(), j * 8, Mem.getF64(el.ptr(), j * 8));
					setWord(a, W_ELEMS * 8, na);
					el = na;
				}
				Mem.setF64(el.ptr(), i * 8, rawOf(v));
				if (i >= n) Mem.setI64(a.ptr(), W_LEN * 8, i + 1);
				if (checkDbl) check(a);
				return;
			}
			generalize(a);
		} else if (newWord != (0 : I64) && Mem.getI64(a.ptr(), 0) == newWord && n == 0 && i == 0 && isNum(v) && !isInt(v)) {
			// (a new array's first element a double's word: a double array)
			var cap = length(W.of(Mem.getI64(a.ptr(), W_ELEMS * 8)));
			if (cap < 4) cap = 4;
			var na = W.obj(Mem.allocArray(T_F64S, cap, cap));
			Mem.setF64(na.ptr(), 0, rawOf(v));
			setWord(a, W_ELEMS * 8, na);
			Mem.setI64(a.ptr(), W_LEN * 8, 1);
			Mem.setI64(a.ptr(), 0, arrayDblRoot.word());
			if (checkDbl) check(a);
			return;
		}
		var el = elems(a), cap = length(el);
		if (i >= cap) {
			var nc = cap * 2;
			if (nc < 4) nc = 4;
			if (nc <= i) nc = i + 1;
			var na = words(nc);
			el = elems(a);
			for (j in 0...n) setWord(na, j * 8, W.of(Mem.getI64(el.ptr(), j * 8)));
			setWord(a, W_ELEMS * 8, na);
			el = na;
		}
		setWord(el, i * 8, v);
		if (i >= n) Mem.setI64(a.ptr(), W_LEN * 8, i + 1);
		if (checkDbl) check(a);
	}

	public static function setLength(a:W, n:Int) {
		if (Mem.getI64(a.ptr(), 0) == newWord) settle(a);
		var old = arrayLength(a);
		if (n < old && isDbl(a)) {
			Mem.setI64(a.ptr(), W_LEN * 8, n);
		} else if (n < old) {
			var el = elems(a);
			for (j in n...old) Mem.setI64(el.ptr(), j * 8, HOLE);
			Mem.setI64(a.ptr(), W_LEN * 8, n);
		} else if (n > old) {
			setElem(a, n - 1, special(HOLE));
		}
	}
}
