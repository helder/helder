package helder.js;

import haxe.io.Bytes;
import helder.js.Values;
import helder.js.Buffers;
import helder.js.Lib.*;

// A typed array: a view of an ArrayBuffer's bytes as elements of one kind
// (Int8Array... Float64Array), little-endian as every platform helder
// runs on. Its elements are integer-indexed (Lib's get and put come here
// for them): an index out of bounds reads undefined, a write there is
// dropped.
class JsTypedArray extends JsObject {
	public var buffer:JsBuffer;
	public var offset:Int;
	// (elements; -1: tracking a resizable buffer's length)
	public var count:Int;
	public final kind:Int;

	public function new(proto:JsObject, kind:Int, buffer:JsBuffer, offset:Int, count:Int) {
		super(proto);
		form = Form.TYPED;
		shape = Shapes.typed;
		this.kind = kind;
		this.buffer = buffer;
		this.offset = offset;
		this.count = count;
	}

	// (its buffer detached, or too short now for its offset or its elements)
	public function outside():Bool {
		var data = buffer.data;
		return data == null || offset + (count < 0 ? 0 : count * TypedArrays.WIDTHS[kind]) > data.length;
	}

	// its elements now (0 where it is outside its buffer)
	public function length():Int {
		var data = buffer.data;
		if (data == null || data.length < offset) return 0;
		var w = TypedArrays.WIDTHS[kind];
		return count < 0 ? Std.int((data.length - offset) / w) : offset + count * w > data.length ? 0 : count;
	}

	public inline function bytes():Bytes return buffer.data;

	override public function tag():String return TypedArrays.NAMES[kind];
}

@:access(helder.js.Builtins)
@:access(helder.js.Buffers)
class TypedArrays {
	// (helder's Bytes as a Uint8Array sharing them, a view's bytes as Haxe's: Interop's untyped values)
	public static function fromHaxe(v:Dynamic):Dynamic
		return Std.isOfType(v, haxe.io.Bytes) ? ofBytes(v) : (bytesOf(v) : Dynamic);

	public static inline var INT8 = 0;
	public static inline var UINT8 = 1;
	public static inline var UINT8C = 2;
	public static inline var INT16 = 3;
	public static inline var UINT16 = 4;
	public static inline var INT32 = 5;
	public static inline var UINT32 = 6;
	public static inline var FLOAT16 = 7;
	public static inline var FLOAT32 = 8;
	public static inline var FLOAT64 = 9;
	public static inline var BIGINT64 = 10;
	public static inline var BIGUINT64 = 11;
	public static final NAMES = ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "Float16Array", "Float32Array", "Float64Array", "BigInt64Array", "BigUint64Array"];
	public static final WIDTHS = [1, 1, 1, 2, 2, 4, 4, 2, 4, 8, 8, 8];

	public static inline function isBigInt(kind:Int):Bool return kind >= BIGINT64;

	// %TypedArray%.prototype, and each kind's prototype and constructor
	public static var Proto:JsObject;
	static var protos:Array<JsObject> = [];
	static var ctors:Array<JsFunction> = [];
	static var ready = false;

	// ---- elements

	// element i (in bounds: the caller checked) as a number
	public static function read(t:JsTypedArray, i:Int):Float {
		var b = t.buffer.data, p = t.offset + i * WIDTHS[t.kind];
		return switch t.kind {
			case INT8:
				var v = b.get(p);
				v >= 128 ? v - 256 : v;
			case UINT8 | UINT8C: b.get(p);
			case INT16:
				var v = b.getUInt16(p);
				v >= 32768 ? v - 65536 : v;
			case UINT16: b.getUInt16(p);
			case INT32: b.getInt32(p);
			case UINT32:
				var v = b.getInt32(p);
				v < 0 ? v + 4294967296.0 : v;
			case FLOAT16: Buffers.halfValue(b.getUInt16(p));
			case FLOAT32: b.getFloat(p);
			case _: b.getDouble(p);
		}
	}

	// element i (in bounds) set to the number v
	public static function write(t:JsTypedArray, i:Int, v:Float):Void {
		var b = t.buffer.data, p = t.offset + i * WIDTHS[t.kind];
		switch t.kind {
			case INT8 | UINT8: b.set(p, toInt32Float(v) & 255);
			case UINT8C: b.set(p, clamp(v));
			case INT16 | UINT16: b.setUInt16(p, toInt32Float(v) & 65535);
			case INT32 | UINT32: b.setInt32(p, toInt32Float(v));
			case FLOAT16: b.setUInt16(p, Buffers.halfBits(v));
			case FLOAT32: b.setFloat(p, v);
			case _: b.setDouble(p, v);
		}
	}

	// (Uint8ClampedArray's: 0 to 255, rounded half to even)
	static function clamp(v:Float):Int {
		if (!(v > 0)) return 0;
		if (v >= 255) return 255;
		var f = Math.floor(v), d = v - f;
		return Std.int(d > 0.5 ? f + 1 : d < 0.5 ? f : (f % 2 == 0 ? f : f + 1));
	}

	// (what Lib and Objects call for a typed array's elements: set when
	// installed, as only then there are typed arrays, so a program without
	// them links none of their code)
	public static var elementGet:(JsTypedArray, Float) -> Dynamic = null;
	public static var elementSet:(JsTypedArray, Float, Dynamic) -> Void = null;
	// (a key that is a number as text: an element's index, or -1 for one no
	// element has, "-0" or "1.5"; -2 for any other key, an ordinary property's)
	public static var elementKey:String->Float = null;
	// (its length for an iterator over it: a TypeError where it is outside its buffer)
	public static var elementCount:JsTypedArray->Int = null;

	static function keyIndex(k:String):Float {
		var i = index(k);
		if (i >= 0) return i;
		var c = k.length == 0 ? 0 : StringTools.fastCodeAt(k, 0);
		if (!(c >= "0".code && c <= "9".code || c == "-".code || c == "I".code || c == "N".code)) return -2;
		return k == "-0" || Seed.numberText(Seed.numeric(k)) == k ? -1 : -2;
	}

	// element i (in bounds) as a JS value: a number, or a BigInt64Array's or BigUint64Array's BigInt
	public static function readValue(t:JsTypedArray, i:Int):Dynamic {
		if (t.kind < BIGINT64) return read(t, i);
		Builtins.installBigInt();
		var b = t.buffer.data, p = t.offset + i * 8;
		return BigInts.ofInt64(haxe.Int64.make(b.getInt32(p + 4), b.getInt32(p)), t.kind == BIGINT64);
	}

	// v as an element of t's kind has it: a number, or a BigInt
	static function convert(t:JsTypedArray, v:Dynamic):Dynamic {
		if (t.kind < BIGINT64) return Seed.numeric(v);
		Builtins.installBigInt();
		return BigInts.toBigInt(v);
	}

	// element i (in bounds) set to a converted value
	static function store(t:JsTypedArray, i:Int, v:Dynamic):Void {
		if (t.kind < BIGINT64) {
			write(t, i, v);
			return;
		}
		var n = BigInts.toInt64(v), b = t.buffer.data, p = t.offset + i * 8;
		b.setInt32(p, n.low);
		b.setInt32(p + 4, n.high);
	}

	// Lib's get of an integer index: the element, or undefined
	public static function getIndex(t:JsTypedArray, i:Float):Dynamic {
		if (i < 0 || i >= t.length() || i != Math.ffloor(i)) return undef();
		return readValue(t, Std.int(i));
	}

	// Lib's put of an integer index: the element set when in bounds (the
	// value converted first, as the specification's order has it)
	public static function setIndex(t:JsTypedArray, i:Float, v:Dynamic):Void {
		if (t.kind < BIGINT64) {
			var n = Seed.numeric(v);
			if (i >= 0 && i < t.length() && i == Math.ffloor(i)) write(t, Std.int(i), n);
			return;
		}
		v = convert(t, v);
		if (i >= 0 && i < t.length() && i == Math.ffloor(i)) store(t, Std.int(i), v);
	}

	// ---- making them

	static function allocate(kind:Int, length:Float, proto:JsObject):JsTypedArray {
		var b = Buffers.allocate(length * WIDTHS[kind], length * WIDTHS[kind], false, Buffers.BufferProto);
		return new JsTypedArray(proto, kind, b, 0, Std.int(length));
	}

	// a new array of kind with values (numbers made of each)
	public static function of(kind:Int, values:Array<Dynamic>):JsTypedArray {
		install();
		var t = allocate(kind, values.length, protos[kind]);
		for (i in 0...values.length) write(t, i, Seed.numeric(values[i]));
		return t;
	}

	// a Uint8Array (or another kind of one byte) over bytes, sharing them:
	// how helder's Haxe Bytes come to the program (Interop)
	public static function ofBytes(bytes:Bytes, kind = UINT8):JsTypedArray {
		install();
		var b = new JsBuffer(Buffers.BufferProto, bytes, bytes.length, false);
		return new JsTypedArray(protos[kind], kind, b, 0, Std.int(bytes.length / WIDTHS[kind]));
	}

	// the bytes a typed array, a DataView or an ArrayBuffer views: its
	// buffer's own when it views all of it (writes are seen both ways),
	// else a copy of its part
	public static function bytesOf(v:Dynamic):Null<Bytes> {
		if (Std.isOfType(v, JsBuffer)) return (v : JsBuffer).data;
		var data:Bytes = null, start = 0, size = 0;
		if (Std.isOfType(v, JsTypedArray)) {
			var t:JsTypedArray = v;
			data = t.buffer.data;
			start = t.offset;
			size = t.length() * WIDTHS[t.kind];
		} else if (Std.isOfType(v, JsDataView)) {
			var d:JsDataView = v;
			data = d.buffer.data;
			start = d.offset;
			size = d.length();
		} else return null;
		if (data == null) return null;
		return start == 0 && size == data.length ? data : data.sub(start, size);
	}

	static function typed(v:Dynamic):JsTypedArray {
		if (!Std.isOfType(v, JsTypedArray)) return error("TypeError", "this is not a typed array.");
		return v;
	}

	// (a typed array its method works on: not detached nor out of bounds)
	static function valid(v:Dynamic):JsTypedArray {
		var t = typed(v);
		if (t.outside()) return error("TypeError", "Cannot perform %TypedArray%.prototype method on a detached or out-of-bounds ArrayBuffer");
		return t;
	}

	static function sameContent(a:JsTypedArray, b:JsTypedArray):Void
		if (isBigInt(a.kind) != isBigInt(b.kind)) error("TypeError", "Cannot mix BigInt and other types, use explicit conversions");

	// new T(...) for kind: a length, an array-like or iterable, another typed array, a buffer (offset, length)
	static function create(kind:Int, a:Array<Dynamic>, nt:Dynamic):Dynamic {
		if (nt == undef()) return error("TypeError", "Constructor " + NAMES[kind] + " requires 'new'");
		var first:Dynamic = arg(a, 0);
		if (!isObject(first)) {
			var length = Buffers.toIndex(first);
			return allocate(kind, length, protoFrom(nt, protos[kind]));
		}
		var proto = protoFrom(nt, protos[kind]);
		if (Std.isOfType(first, JsBuffer)) {
			var b:JsBuffer = first, w = WIDTHS[kind];
			var offset = Buffers.toIndex(arg(a, 1));
			if (offset % w != 0) return error("RangeError", "start offset of " + NAMES[kind] + " should be a multiple of " + w);
			var len = arg(a, 2), count:Float = -1;
			if (len != undef()) count = Buffers.toIndex(len);
			Buffers.attached(b);
			var size = b.length();
			if (count < 0) {
				if (!b.resizable && size % w != 0) return error("RangeError", "byte length of " + NAMES[kind] + " should be a multiple of " + w);
				if (offset > size) return error("RangeError", "Start offset " + offset + " is outside the bounds of the buffer");
				if (!b.resizable) count = (size - offset) / w;
			} else if (offset + count * w > size) return error("RangeError", "Invalid typed array length: " + count);
			return new JsTypedArray(proto, kind, b, Std.int(offset), Std.int(count));
		}
		if (Std.isOfType(first, JsTypedArray)) {
			var src:JsTypedArray = valid(first), t = allocate(kind, src.length(), proto);
			sameContent(src, t);
			copy(src, 0, t, 0, src.length());
			return t;
		}
		var iterate = methodOf(first, Symbols.iterator);
		if (iterate != undef()) {
			var values = Std.isOfType(first, JsArray) && arrayIteration(first) ? toList(first) : Steps.of(first, iterate).list();
			var t = allocate(kind, values.length, proto);
			for (i in 0...values.length) setIndex(t, i, values[i]);
			return t;
		}
		var t = allocate(kind, Arrays.lengthOf(first), proto);
		for (i in 0...t.count) setIndex(t, i, get(first, i));
		return t;
	}

	// count elements of src from `from` on, to t's from `to` on (one buffer's: as if copied aside first)
	static function copy(src:JsTypedArray, from:Int, t:JsTypedArray, to:Int, count:Int):Void {
		if (count <= 0) return;
		if (src.kind == t.kind) {
			var w = WIDTHS[t.kind];
			t.buffer.data.blit(t.offset + to * w, src.buffer.data, src.offset + from * w, count * w);
			return;
		}
		if (src.buffer.data == t.buffer.data) {
			var w = WIDTHS[src.kind];
			var aside = new JsBuffer(Buffers.BufferProto, src.buffer.data.sub(src.offset + from * w, count * w), count * w, false);
			src = new JsTypedArray(src.proto, src.kind, aside, 0, count);
			from = 0;
		}
		if (isBigInt(t.kind)) for (i in 0...count) store(t, to + i, readValue(src, from + i));
		else for (i in 0...count) write(t, to + i, read(src, from + i));
	}

	// what a constructor makes of a list of arguments: a typed array, of at least `length` elements where that is all it was given
	static function made(ctor:Dynamic, a:Array<Dynamic>):JsTypedArray {
		var r = valid(construct(ctor, a, ctor));
		if (a.length == 1 && isNumber(a[0]) && r.length() < (a[0] : Float)) return error("TypeError", "the constructor made a typed array too short");
		return r;
	}

	// a new typed array like t, through its constructor's species
	static function like(t:JsTypedArray, a:Array<Dynamic>):JsTypedArray {
		var r = made(species(t, ctors[t.kind]), a);
		sameContent(t, r);
		return r;
	}

	static function relative(v:Dynamic, length:Int, otherwise:Int):Int {
		if (v == undef()) return otherwise;
		var n = toIntegerOrInfinity(v);
		return Std.int(n < 0 ? Math.max(length + n, 0) : Math.min(n, length));
	}

	static function numberCompare(a:Float, b:Float):Int {
		if (Math.isNaN(a)) return Math.isNaN(b) ? 0 : 1;
		if (Math.isNaN(b)) return -1;
		if (a < b) return -1;
		if (a > b) return 1;
		// (-0 before +0)
		if (a == 0 && b == 0) {
			var na = 1 / a < 0, nb = 1 / b < 0;
			return na == nb ? 0 : na ? -1 : 1;
		}
		return 0;
	}

	static function sorted(t:JsTypedArray, cmp:Dynamic):Array<Dynamic> {
		var values:Array<Dynamic> = [for (i in 0...t.length()) readValue(t, i)];
		haxe.ds.ArraySort.sort(values, cmp != undef() ? (x, y) -> {
			var r = Seed.numeric(call(cmp, undef(), [x, y]));
			return r < 0 ? -1 : r > 0 ? 1 : 0;
		} : isBigInt(t.kind) ? (x, y) -> BigInts.compare(x, y) : (x, y) -> numberCompare(x, y));
		return values;
	}

	static function comparator(f:Dynamic):Dynamic return f == undef() ? f : Builtins.callback(f);

	// ---- the built-ins

	public static function install():Void {
		if (ready) return;
		ready = true;
		elementGet = getIndex;
		elementSet = setIndex;
		elementKey = keyIndex;
		elementCount = t -> valid(t).length();
		Builtins.installBuffers();
		Proto = new JsObject(Builtins.ObjectProto);
		var abstractCtor = Builtins.native("TypedArray", 0, (_, _, _) -> error("TypeError", "Abstract class TypedArray not directly constructable"), true);
		abstractCtor.setOwn("prototype", Proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		Proto.setOwn("constructor", abstractCtor, Attr.HIDDEN);
		Builtins.getter(abstractCtor, Symbols.species, t -> t);
		methods();
		function constructed(t:Dynamic):Dynamic return isConstructor(t) ? t : error("TypeError", describe(t) + " is not a constructor");
		Builtins.method(abstractCtor, "from", 1, (t, a, _) -> {
			var source = arg(a, 0), fn = arg(a, 1), self = arg(a, 2);
			constructed(t);
			if (fn != undef()) Builtins.callback(fn);
			var iterate = methodOf(source, Symbols.iterator);
			var values = iterate == undef() ? null : Steps.of(source, iterate).list();
			var from:Dynamic = values == null ? toObject(source) : null;
			var n = values == null ? Arrays.lengthOf(from) : values.length, r = made(t, [n]);
			for (i in 0...Std.int(n)) {
				var v = values == null ? get(from, i) : values[i];
				put(r, (i : Float), fn == undef() ? v : call(fn, self, [v, (i : Float)]));
			}
			return r;
		});
		Builtins.method(abstractCtor, "of", 0, (t, a, _) -> {
			var r = made(constructed(t), [(a.length : Float)]);
			for (i in 0...a.length) put(r, (i : Float), a[i]);
			return r;
		});
		var global:JsObject = Builtins.globals.get("globalThis");
		for (kind in 0...NAMES.length) {
			var k = kind;
			var proto = new JsObject(Proto);
			var c = Builtins.constructor(NAMES[k], 3, proto, (_, a, nt) -> create(k, a, nt));
			c.proto = abstractCtor;
			Builtins.constant(c, "BYTES_PER_ELEMENT", (WIDTHS[k] : Float));
			Builtins.constant(proto, "BYTES_PER_ELEMENT", (WIDTHS[k] : Float));
			protos[k] = proto;
			ctors[k] = c;
			if (global != null) global.setOwn(NAMES[k], c, Attr.HIDDEN);
		}
		Base64Arrays.setup(ctors[UINT8], protos[UINT8]);
	}

	static function methods() {
		var p = Proto;
		Builtins.getter(p, "length", t -> (typed(t).length() : Float));
		Builtins.getter(p, "byteLength", t -> {
			var x = typed(t);
			return (x.length() * WIDTHS[x.kind] : Float);
		});
		Builtins.getter(p, "byteOffset", t -> {
			var x = typed(t);
			return (x.outside() ? 0 : x.offset : Float);
		});
		Builtins.getter(p, "buffer", t -> typed(t).buffer);
		Builtins.getter(p, Symbols.toStringTag, t -> Std.isOfType(t, JsTypedArray) ? NAMES[(t : JsTypedArray).kind] : undef());
		function each(name:String, arity:Int, fn:(JsTypedArray, Array<Dynamic>) -> Dynamic)
			Builtins.method(p, name, arity, (t, a, _) -> fn(valid(t), a));
		each("at", 1, (t, a) -> {
			var n = t.length(), i = toIntegerOrInfinity(arg(a, 0));
			if (i < 0) i += n;
			return i < 0 || i >= n ? undef() : readValue(t, Std.int(i));
		});
		Builtins.method(p, "set", 1, (self, a, _) -> {
			var t = typed(self), source = arg(a, 0), offset = toIntegerOrInfinity(arg(a, 1));
			if (offset < 0) return error("RangeError", "offset is out of bounds");
			valid(t);
			var n = t.length();
			if (Std.isOfType(source, JsTypedArray)) {
				var s = valid(source);
				sameContent(s, t);
				if (offset + s.length() > n) return error("RangeError", "offset is out of bounds");
				copy(s, 0, t, Std.int(offset), s.length());
				return undef();
			}
			var from = toObject(source), count = Arrays.lengthOf(from);
			if (offset + count > n) return error("RangeError", "offset is out of bounds");
			for (i in 0...Std.int(count)) setIndex(t, offset + i, get(from, i));
			return undef();
		});
		Builtins.method(p, "subarray", 2, (self, a, _) -> {
			var t = typed(self), n = t.length(), start = relative(arg(a, 0), n, 0);
			var tracking = t.count < 0 && arg(a, 1) == undef(), end = relative(arg(a, 1), n, n);
			var at:Float = t.offset + start * WIDTHS[t.kind];
			return like(t, tracking ? [t.buffer, at] : [t.buffer, at, Math.max(end - start, 0)]);
		});
		each("slice", 2, (t, a) -> {
			var n = t.length(), start = relative(arg(a, 0), n, 0), end = relative(arg(a, 1), n, n);
			var count = end - start, r = like(t, [Math.max(count, 0)]);
			if (count <= 0) return r;
			// (the species may have shrunk it; one buffer's bytes are copied first to last, over themselves too)
			count = Std.int(Math.min(end, valid(t).length())) - start;
			if (r.buffer == t.buffer && r.kind == t.kind) for (i in 0...count) store(r, i, readValue(t, start + i));
			else copy(t, start, r, 0, count);
			return r;
		});
		each("fill", 1, (t, a) -> {
			var n = t.length(), v = convert(t, arg(a, 0)), start = relative(arg(a, 1), n, 0), end = relative(arg(a, 2), n, n);
			for (i in start...Std.int(Math.min(end, valid(t).length()))) store(t, i, v);
			return t;
		});
		each("copyWithin", 2, (t, a) -> {
			var n = t.length(), to = relative(arg(a, 0), n, 0), from = relative(arg(a, 1), n, 0), end = relative(arg(a, 2), n, n);
			if (end <= from || to >= n) return t;
			// (as many as the length it had gave, of those still there)
			var count = Math.min(end - from, n - to), now = valid(t).length();
			copy(t, from, t, to, Std.int(Math.min(count, Math.min(now - from, now - to))));
			return t;
		});
		each("reverse", 0, (t, a) -> {
			var n = t.length();
			for (i in 0...n >> 1) {
				var x = readValue(t, i);
				store(t, i, readValue(t, n - 1 - i));
				store(t, n - 1 - i, x);
			}
			return t;
		});
		each("toReversed", 0, (t, a) -> {
			var n = t.length(), r = allocate(t.kind, n, protos[t.kind]);
			for (i in 0...n) store(r, i, readValue(t, n - 1 - i));
			return r;
		});
		Builtins.method(p, "sort", 1, (self, a, _) -> {
			var cmp = comparator(arg(a, 0)), t = valid(self), values = sorted(t, cmp);
			for (i in 0...Std.int(Math.min(values.length, t.length()))) store(t, i, values[i]);
			return t;
		});
		Builtins.method(p, "toSorted", 1, (self, a, _) -> {
			var cmp = comparator(arg(a, 0)), t = valid(self), values = sorted(t, cmp), r = allocate(t.kind, values.length, protos[t.kind]);
			for (i in 0...values.length) store(r, i, values[i]);
			return r;
		});
		each("with", 2, (t, a) -> {
			var n = t.length(), i = toIntegerOrInfinity(arg(a, 0));
			if (i < 0) i += n;
			var v = convert(t, arg(a, 1));
			if (i < 0 || i >= t.length()) return error("RangeError", "Invalid typed array index");
			var r = allocate(t.kind, n, protos[t.kind]);
			for (j in 0...n) setIndex(r, j, j == i ? v : getIndex(t, j));
			return r;
		});
		// (an element gone while the separator was made, or by one's toLocaleString: nothing in its place)
		function joined(t:JsTypedArray, n:Int, separator:String, text:Dynamic->String):String return [
			for (i in 0...n) {
				var v = getIndex(t, i);
				v == undef() ? "" : text(v);
			}
		].join(separator);
		each("join", 1, (t, a) -> {
			var n = t.length();
			return joined(t, n, arg(a, 0) == undef() ? "," : Seed.text(arg(a, 0)), Seed.text);
		});
		// (Array's own toString: it calls join)
		p.setOwn("toString", Builtins.ArrayProto.getOwn("toString"), Attr.HIDDEN);
		each("toLocaleString", 0, (t, a) -> joined(t, t.length(), ",", v -> Seed.text(callMethod(v, "toLocaleString", []))));
		each("indexOf", 1, (t, a) -> {
			var n = t.length(), i = n == 0 ? 0 : relative(arg(a, 1), n, 0);
			while (i < t.length() && i < n) if (Seed.strictEq(readValue(t, i++), arg(a, 0))) return (i - 1 : Float);
			return -1.0;
		});
		each("lastIndexOf", 1, (t, a) -> {
			var n = t.length();
			if (n == 0) return -1.0;
			var from = a.length > 1 ? toIntegerOrInfinity(a[1]) : n - 1, i = Math.min(from < 0 ? n + from : from, Math.min(n, t.length()) - 1);
			while (i >= 0) {
				if (Seed.strictEq(readValue(t, Std.int(i)), arg(a, 0))) return i;
				i--;
			}
			return -1.0;
		});
		each("includes", 1, (t, a) -> {
			var n = t.length();
			for (i in (n == 0 ? 0 : relative(arg(a, 1), n, 0))...n) if (sameValueZero(getIndex(t, i), arg(a, 0))) return true;
			return false;
		});
		function visit(name:String, fn:(JsTypedArray, Dynamic, Dynamic) -> Dynamic)
			each(name, 1, (t, a) -> fn(t, Builtins.callback(arg(a, 0)), arg(a, 1)));
		visit("forEach", (t, f, self) -> {
			for (i in 0...t.length()) call(f, self, [getIndex(t, i), (i : Float), t]);
			return undef();
		});
		visit("map", (t, f, self) -> {
			var n = t.length(), r = like(t, [(n : Float)]);
			for (i in 0...n) put(r, (i : Float), call(f, self, [getIndex(t, i), (i : Float), t]));
			return r;
		});
		visit("filter", (t, f, self) -> {
			var kept:Array<Dynamic> = [];
			for (i in 0...t.length()) {
				var v = getIndex(t, i);
				if (Seed.truth(call(f, self, [v, (i : Float), t]))) kept.push(v);
			}
			var r = like(t, [(kept.length : Float)]);
			for (i in 0...kept.length) setIndex(r, i, kept[i]);
			return r;
		});
		visit("every", (t, f, self) -> {
			for (i in 0...t.length()) if (!Seed.truth(call(f, self, [getIndex(t, i), (i : Float), t]))) return false;
			return true;
		});
		visit("some", (t, f, self) -> {
			for (i in 0...t.length()) if (Seed.truth(call(f, self, [getIndex(t, i), (i : Float), t]))) return true;
			return false;
		});
		visit("find", (t, f, self) -> {
			for (i in 0...t.length()) {
				var v = getIndex(t, i);
				if (Seed.truth(call(f, self, [v, (i : Float), t]))) return v;
			}
			return undef();
		});
		visit("findIndex", (t, f, self) -> {
			for (i in 0...t.length()) if (Seed.truth(call(f, self, [getIndex(t, i), (i : Float), t]))) return (i : Float);
			return -1.0;
		});
		visit("findLast", (t, f, self) -> {
			var i = t.length() - 1;
			while (i >= 0) {
				var v = getIndex(t, i);
				if (Seed.truth(call(f, self, [v, (i : Float), t]))) return v;
				i--;
			}
			return undef();
		});
		visit("findLastIndex", (t, f, self) -> {
			var i = t.length() - 1;
			while (i >= 0) {
				if (Seed.truth(call(f, self, [getIndex(t, i), (i : Float), t]))) return (i : Float);
				i--;
			}
			return -1.0;
		});
		function fold(name:String, backwards:Bool)
			each(name, 1, (t, a) -> {
				var f = Builtins.callback(arg(a, 0)), n = t.length(), i = backwards ? n - 1 : 0, step = backwards ? -1 : 1;
				var acc:Dynamic;
				if (a.length > 1) acc = a[1] else {
					if (n == 0) return error("TypeError", "Reduce of empty array with no initial value");
					acc = getIndex(t, i);
					i += step;
				}
				while (i >= 0 && i < n) {
					acc = call(f, undef(), [acc, getIndex(t, i), (i : Float), t]);
					i += step;
				}
				return acc;
			});
		fold("reduce", false);
		fold("reduceRight", true);
		each("keys", 0, (t, a) -> new JsIterator(Builtins.ArrayIteratorProto, t, "keys"));
		each("entries", 0, (t, a) -> new JsIterator(Builtins.ArrayIteratorProto, t, "entries"));
		var values = Builtins.native("values", 0, (t, _, _) -> new JsIterator(Builtins.ArrayIteratorProto, valid(t), "values"));
		p.setOwn("values", values, Attr.HIDDEN);
		p.setOwn(Symbols.iterator, values, Attr.HIDDEN);
	}
}
