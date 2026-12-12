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

	public function new(cls:Int, proto:W, keys:Array<String>, base:Int, cap:Int) {
		this.cls = cls;
		this.proto = proto;
		this.keys = keys;
		this.base = base;
		this.cap = cap;
		index = new Map();
		for (i in 0...keys.length) index.set(keys[i], i);
		id = all.length;
		all.push(this);
	}

	public inline function word():I64 return INT_TAG | ((cls << 24 | id : I64) & 0xFFFFFFFF);

	public function add(key:String):Shape {
		var s = next.get(key);
		if (s == null) {
			s = new Shape(cls, proto, keys.concat([key]), base, cap);
			next.set(key, s);
		}
		return s;
	}
}

// Objects: arrays of words (hxmc's type 25, every word scanned by the collector).
@:hxmc.unsafe(gc)
class Obj {
	public static inline var OBJECT = 0;
	public static inline var FUNCTION = 1;
	public static inline var ARRAY = 2;

	// words: 0 the shape, 1 the overflow properties (an array of words, or 0)
	public static inline var W_SHAPE = 0;
	public static inline var W_OVF = 1;
	// functions: 2 the entry (a code address), 3 the Fn's index (an int), 4 the captured variables
	public static inline var W_ENTRY = 2;
	public static inline var W_FN = 3;
	public static inline var W_ENV = 4;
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

	public static function init() {
		objectProto = alloc(new Shape(OBJECT, special(NULL), [], 2, 6));
		plainRoot = new Shape(OBJECT, objectProto, [], 2, 6);
		functionProto = alloc(plainRoot);
		fnRoot = new Shape(FUNCTION, functionProto, [], 5, 2);
		arrayProto = alloc(plainRoot);
		arrayRoot = new Shape(ARRAY, arrayProto, [], 4, 2);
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
		return o;
	}

	// ---- properties
	public static inline function length(a:W):Int return Mem.getI32(a.ptr(), -4);

	public static function getOwn(w:W, s:Shape, i:Int):W {
		if (i < s.cap) return W.of(Mem.getI64(w.ptr(), (s.base + i) * 8));
		return W.of(Mem.getI64(Ptr.ofI64(Mem.getI64(w.ptr(), 8)), (i - s.cap) * 8));
	}

	// (o's property i of shape s set to v; the shape already o's)
	static function putOwn(o:W, s:Shape, i:Int, v:W) {
		if (i < s.cap) return setWord(o, (s.base + i) * 8, v);
		var k = i - s.cap;
		var ovf = W.of(Mem.getI64(o.ptr(), 8));
		if (ovf.bits() == (0 : I64) || k >= length(ovf)) {
			var na = words(ovf.bits() == (0 : I64) ? 4 : length(ovf) * 2);
			if (ovf.bits() != (0 : I64)) for (j in 0...length(ovf)) Mem.setI64(na.ptr(), j * 8, Mem.getI64(ovf.ptr(), j * 8));
			setWord(o, 8, na);
			ovf = na;
		}
		setWord(ovf, k * 8, v);
	}

	// [[Get]] of a string key (no accessors yet): the value, or undefined
	public static function getProp(w:W, key:String):W {
		while (true) {
			if (!isObj(w)) return special(UNDEF);
			var s = shapeOf(w);
			var i = s.index.get(key);
			if (i != null) return getOwn(w, s, i);
			w = s.proto;
		}
	}

	// the own property key of o set to v (added where it has none)
	public static function setProp(o:W, key:String, v:W) {
		var s = shapeOf(o);
		var i = s.index.get(key);
		if (i == null) {
			s = s.add(key);
			i = s.keys.length - 1;
			Mem.setI64(o.ptr(), 0, s.word());
		}
		putOwn(o, s, i, v);
	}

	public static function toStr(w:W):String {
		if (isFn(w)) return "function () { [native code] }";
		if (isObj(w) && clsOf(w) == ARRAY) return "[array]";
		return "[object Object]";
	}
}
