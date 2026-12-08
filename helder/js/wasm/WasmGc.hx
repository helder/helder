package helder.js.wasm;

import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Proxies;
import helder.js.Values;
import helder.js.wasm.WasmTypes;
import hxmc.I64;

class WasmI31 {
	public final value:Int;

	public function new(value:Int)
		this.value = (value << 1) >> 1;
}

// A struct's fields, an array's elements or an exception's arguments: numbers
// in nums (a v128's high half in his), references in refs
class WasmObject {
	public final def:Null<FuncType>;
	public final length:Int;
	public final nums:Null<Vector<I64>>;
	public final his:Null<Vector<I64>>;
	public final refs:Null<Vector<Dynamic>>;
	public var js:Null<JsObject> = null;

	public function new(def:Null<FuncType>, length:Int, types:Array<Int>) {
		this.def = def;
		this.length = length;
		var num = false, hi = false, ref = false;
		for (t in types) if (WasmTypes.isRefType(t)) ref = true else {
			num = true;
			if (t == WasmTypes.V128) hi = true;
		}
		nums = num ? zeros(length) : null;
		his = hi ? zeros(length) : null;
		refs = ref ? new Vector<Dynamic>(length) : null;
	}

	static function zeros(n:Int):Vector<I64> {
		var v = new Vector<I64>(n);
		for (i in 0...n) v[i] = (0 : I64);
		return v;
	}

	public function type(i:Int):Int
		return def.kind == WasmTypes.ARRAY ? def.fields[0] : def.fields[i];

	public function put(i:Int, t:Int, frame:WasmFrame, slot:Int) {
		if (WasmTypes.isRefType(t)) {
			refs[i] = frame.refs[slot];
			return;
		}
		var v = frame.slots[slot];
		nums[i] = t == WasmTypes.I8 ? v & (0xFF : I64) : t == WasmTypes.I16 ? v & (0xFFFF : I64) : v;
		if (t == WasmTypes.V128) his[i] = frame.his[slot];
	}

	public function take(i:Int, t:Int, signed:Bool, frame:WasmFrame, slot:Int) {
		if (WasmTypes.isRefType(t)) {
			frame.refs[slot] = refs[i];
			return;
		}
		var v = nums[i];
		if (signed) {
			var shift = t == WasmTypes.I8 ? 24 : 16;
			v = ((v.toInt() << shift) >> shift : I64);
		}
		frame.slots[slot] = v;
		if (t == WasmTypes.V128) frame.his[slot] = his[i];
	}
}

// A WebAssembly.Exception: what a script catches is the object WebAssembly threw
class WasmException extends JsObject {
	public final of:WasmTag;
	public final args:WasmObject;
	public var stack:Dynamic = Lib.undef();

	public function new(proto:JsObject, of:WasmTag, args:WasmObject) {
		super(proto);
		this.of = of;
		this.args = args;
	}

	override public function tag():String return "WebAssembly.Exception";
}

// (an exnref: whatever was thrown)
class WasmExn {
	public final value:Dynamic;

	public function new(value:Dynamic)
		this.value = value;
}

// (what a WasmObject's proxy is of: a script sees an empty, frozen object that refuses every change)
private class Opaque extends JsObject {
	public final object:WasmObject;

	public function new(object:WasmObject) {
		super(null);
		this.object = object;
		extensible = false;
	}
}

// WebAssembly 3.0's types and garbage collected values. A module's types are
// made canonical as they are decoded, a recursive group at a time, so two are
// equal where their numbers (FuncType.id) are, in any module.
class WasmGc {
	static final defs:Array<FuncType> = [];
	static final groups = new Map<String, Int>();
	static var refuse:Null<JsObject> = null;

	// (the tag of what JavaScript throws, a WebAssembly.Exception aside)
	public static final jsTag = new WasmTag(func([WasmTypes.EXTERNREF], []));
	public static var exceptions:JsObject = null;

	static inline var MAX_LENGTH = 1 << 26;

	public static function def(id:Int):FuncType
		return defs[id];

	// (a group's own types are named by their place in it: WasmTypes.OWN)
	public static function canonical(group:Array<FuncType>):Array<FuncType> {
		var key = [for (t in group) '${t.kind},${t.open},${t.sup};${t.params};${t.results};${t.fields};${t.muts}'].join("|");
		var base = groups.get(key);
		if (base == null) {
			base = defs.length;
			groups.set(key, base);
			var first:Int = base;
			function real(t:Int):Int
				return t != -1 && t & 0xFF == WasmTypes.OWN ? (t & 0x300) | (first + (t >> 10)) << 10 : t;
			for (i in 0...group.length) {
				var t = group[i];
				t.sup = real(t.sup);
				t.params = t.params.map(real);
				t.results = t.results.map(real);
				t.fields = t.fields.map(real);
				t.id = first + i;
				defs.push(t);
			}
		}
		return [for (i in 0...group.length) defs[base + i]];
	}

	public static function func(params:Array<Int>, results:Array<Int>):FuncType
		return canonical([{params: params, results: results}])[0];

	// ---- subtyping

	// (the top of t's hierarchy: any, func, extern or exn)
	public static function top(t:Int):Int {
		if (t & WasmTypes.CONCRETE != 0) return defs[t >> 10].kind == WasmTypes.FUNC ? WasmTypes.FUNCREF : WasmTypes.ANYREF;
		return switch t & 0xFF {
			case WasmTypes.FUNCREF | WasmTypes.NOFUNC: WasmTypes.FUNCREF;
			case WasmTypes.EXTERNREF | WasmTypes.NOEXTERN: WasmTypes.EXTERNREF;
			case WasmTypes.EXN | WasmTypes.NOEXN: WasmTypes.EXN;
			case _: WasmTypes.ANYREF;
		}
	}

	static inline function isBottom(t:Int):Bool {
		var h = t & 0x3FF & ~WasmTypes.NONNULL;
		return h == WasmTypes.NONE || h == WasmTypes.NOFUNC || h == WasmTypes.NOEXTERN || h == WasmTypes.NOEXN;
	}

	public static function matches(a:Int, b:Int):Bool {
		if (a == b) return true;
		if (!WasmTypes.isRefType(a) || !WasmTypes.isRefType(b)) return false;
		if (b & WasmTypes.NONNULL != 0 && a & WasmTypes.NONNULL == 0) return false;
		var x = a & ~WasmTypes.NONNULL, y = b & ~WasmTypes.NONNULL;
		if (x == y) return true;
		var t = top(x);
		if (t != top(y)) return false;
		if (y == t || isBottom(x)) return true;
		if (x & WasmTypes.CONCRETE != 0) return under(defs[x >> 10], y);
		return y == WasmTypes.EQREF && (x == WasmTypes.I31 || x == WasmTypes.STRUCT || x == WasmTypes.ARRAYREF);
	}

	// (a defined type under heap type y)
	static function under(d:FuncType, y:Int):Bool {
		if (y & WasmTypes.CONCRETE != 0) return isSub(d, defs[y >> 10]);
		return y == WasmTypes.FUNCREF ? d.kind == WasmTypes.FUNC
			: d.kind != WasmTypes.FUNC && (y == WasmTypes.ANYREF || y == WasmTypes.EQREF
				|| y == (d.kind == WasmTypes.STRUCTURE ? WasmTypes.STRUCT : WasmTypes.ARRAYREF));
	}

	public static function isSub(a:FuncType, b:FuncType):Bool {
		while (a != b) {
			if (a.sup < 0) return false;
			a = defs[a.sup >> 10];
		}
		return true;
	}

	// (what a subtype may declare over its supertype)
	public static function extend(a:FuncType, b:FuncType):Bool {
		if (!b.open || a.kind != b.kind) return false;
		if (a.kind == WasmTypes.FUNC) return all(b.params, a.params) && all(a.results, b.results);
		if (a.fields.length < b.fields.length) return false;
		for (i in 0...b.fields.length)
			if (a.muts[i] != b.muts[i] || (b.muts[i] ? a.fields[i] != b.fields[i] : !matches(a.fields[i], b.fields[i]))) return false;
		return true;
	}

	public static function all(a:Array<Int>, b:Array<Int>):Bool {
		if (a.length != b.length) return false;
		for (i in 0...a.length) if (!matches(a[i], b[i])) return false;
		return true;
	}

	// ---- values

	// (whether a reference is of type t)
	public static function test(v:Dynamic, t:Int):Bool {
		if (v == null) return t & WasmTypes.NONNULL == 0;
		var y = t & ~WasmTypes.NONNULL;
		if (isBottom(y)) return false;
		if (y == top(y)) return true;
		if (Std.isOfType(v, WasmObject)) return under((cast v : WasmObject).def, y);
		if (Std.isOfType(v, WasmFuncRef)) return under((cast v : WasmFuncRef).type, y);
		return Std.isOfType(v, WasmI31) && (y == WasmTypes.EQREF || y == WasmTypes.I31);
	}

	// (JavaScript's value as a reference of type t)
	public static function fromJs(t:Int, v:Dynamic):Dynamic {
		var r:Dynamic = v;
		if (top(t) == WasmTypes.EXN) return Lib.error("TypeError", "an exnref cannot come from JavaScript");
		if (v != null) switch top(t) {
			case WasmTypes.FUNCREF:
				r = WasmExec.resolveFunc(v);
				if (r == null) return Lib.error("TypeError", "value must be null or a WebAssembly function");
			case WasmTypes.ANYREF: r = inside(v);
			case _:
		}
		return test(r, t) ? r : Lib.error("TypeError", "value is not of type " + WasmTypes.valTypeName(t));
	}

	public static function toJs(t:Int, v:Dynamic):Dynamic {
		var y = top(t);
		if (y == WasmTypes.EXN) return Lib.error("TypeError", "an exnref cannot go to JavaScript");
		if (v == null || y == WasmTypes.EXTERNREF) return v;
		return y == WasmTypes.FUNCREF ? WasmExec.wrapFunc(v) : outside(v);
	}

	// (any.convert_extern and its inverse: an externref is the value JavaScript has)
	public static function inside(v:Dynamic):Dynamic {
		if (Lib.isNumber(v)) {
			var n:Float = v;
			return n >= -1073741824 && n < 1073741824 && n == Math.ffloor(n) ? new WasmI31(Std.int(n)) : v;
		}
		if (!Std.isOfType(v, JsProxy)) return v;
		var target:Dynamic = (cast v : JsProxy).parts.target;
		return Std.isOfType(target, Opaque) ? (cast target : Opaque).object : v;
	}

	static function outside(v:Dynamic):Dynamic {
		if (Std.isOfType(v, WasmI31)) return ((cast v : WasmI31).value : Float);
		if (!Std.isOfType(v, WasmObject)) return v;
		var o:WasmObject = cast v;
		if (o.js != null) return o.js;
		if (refuse == null) {
			refuse = new JsObject(null);
			for (name in ["set", "defineProperty", "deleteProperty", "setPrototypeOf", "preventExtensions"])
				refuse.setOwn(name, Builtins.nativeFunction(name, 0, (_, _, _) -> Lib.error("TypeError", "WebAssembly objects are opaque")));
		}
		return o.js = @:privateAccess Proxies.make(new Opaque(o), refuse);
	}

	// ---- instructions

	static function trap(message:String):Dynamic
		throw new WasmError("runtime", message);

	static function object(v:Dynamic):WasmObject
		return v == null ? trap("null reference") : cast v;

	static function within(start:Int, count:Int, length:Int, what = "array"):Void
		if (start < 0 || count < 0 || start > length - count) trap('out of bounds $what access');

	public static function raise(tag:WasmTag, frame:WasmFrame, at:Int):Void {
		if (tag == jsTag) throw frame.refs[at];
		var types = tag.type.params, args = new WasmObject(null, types.length, types);
		for (i in 0...types.length) args.put(i, types[i], frame, at + i);
		throw new WasmException(exceptions, tag, args);
	}

	public static function array(def:FuncType, n:Int):WasmObject
		return n < 0 || n > MAX_LENGTH ? trap("array is too large") : new WasmObject(def, n, def.fields);

	// (0xFB's instructions: their operands from slot `at` on, where the result goes; x and b their immediates)
	public static function exec(inst:WasmInstance, op:Int, x:Int, b:Int, frame:WasmFrame, at:Int):Void {
		var slots = frame.slots, refs = frame.refs;
		inline function int(i:Int):Int return slots[at + i].toInt();
		switch op {
			case 0: // struct.new
				var d = defs[b], o = new WasmObject(d, d.fields.length, d.fields);
				for (i in 0...o.length) o.put(i, d.fields[i], frame, at + i);
				refs[at] = o;
			case 1: // struct.new_default
				refs[at] = new WasmObject(defs[b], defs[b].fields.length, defs[b].fields);
			case 2 | 3 | 4: // struct.get
				var o = object(refs[at]);
				o.take(x, o.type(x), op == 3, frame, at);
			case 5: // struct.set
				var o = object(refs[at]);
				o.put(x, o.type(x), frame, at + 1);
			case 6: // array.new
				var o = array(defs[b], int(1));
				for (i in 0...o.length) o.put(i, o.def.fields[0], frame, at);
				refs[at] = o;
			case 7: // array.new_default
				refs[at] = array(defs[b], int(0));
			case 8: // array.new_fixed
				var o = array(defs[b], x);
				for (i in 0...x) o.put(i, o.def.fields[0], frame, at + i);
				refs[at] = o;
			case 9: // array.new_data
				checkData(inst, x, int(0), int(1), defs[b].fields[0]);
				var o = array(defs[b], int(1));
				data(inst, x, o, 0, int(0), o.length);
				refs[at] = o;
			case 10: // array.new_elem
				within(int(0), int(1), inst.elems[x].length, "table");
				var o = array(defs[b], int(1));
				elems(inst, x, o, 0, int(0), o.length);
				refs[at] = o;
			case 11 | 12 | 13: // array.get
				var o = object(refs[at]), i = int(1);
				within(i, 1, o.length);
				o.take(i, o.def.fields[0], op == 12, frame, at);
			case 14: // array.set
				var o = object(refs[at]), i = int(1);
				within(i, 1, o.length);
				o.put(i, o.def.fields[0], frame, at + 2);
			case 15: // array.len
				slots[at] = (object(refs[at]).length : I64);
			case 16: // array.fill
				var o = object(refs[at]), from = int(1), n = int(3);
				within(from, n, o.length);
				for (i in from...from + n) o.put(i, o.def.fields[0], frame, at + 2);
			case 17: // array.copy
				var o = object(refs[at]), to = int(1), src = object(refs[at + 2]), from = int(3), n = int(4);
				within(to, n, o.length);
				within(from, n, src.length);
				if (o.refs != null) Vector.blit(src.refs, from, o.refs, to, n);
				if (o.nums != null) Vector.blit(src.nums, from, o.nums, to, n);
				if (o.his != null) Vector.blit(src.his, from, o.his, to, n);
			case 18: // array.init_data
				var o = object(refs[at]);
				within(int(1), int(3), o.length);
				checkData(inst, x, int(2), int(3), o.def.fields[0]);
				data(inst, x, o, int(1), int(2), int(3));
			case 19: // array.init_elem
				var o = object(refs[at]);
				within(int(1), int(3), o.length);
				within(int(2), int(3), inst.elems[x].length, "table");
				elems(inst, x, o, int(1), int(2), int(3));
			case 20: // ref.test
				slots[at] = ((test(refs[at], b) ? 1 : 0) : I64);
			case 22: // ref.cast
				if (!test(refs[at], b)) trap("cast failure");
			case 26: // any.convert_extern
				refs[at] = refs[at] == null ? null : inside(refs[at]);
			case 27: // extern.convert_any
				refs[at] = refs[at] == null ? null : outside(refs[at]);
			case 28: // ref.i31
				refs[at] = new WasmI31(int(0));
			case 29 | 30: // i31.get
				var v:Dynamic = refs[at];
				if (v == null) trap("null i31 reference");
				var n = (cast v : WasmI31).value;
				slots[at] = ((op == 29 ? n : n & 0x7FFFFFFF) : I64);
			case WasmTypes.REF_EQ:
				var p:Dynamic = refs[at], q:Dynamic = refs[at + 1];
				var same = Lib.same(p, q) || Std.isOfType(p, WasmI31) && Std.isOfType(q, WasmI31) && (cast p : WasmI31).value == (cast q : WasmI31).value;
				slots[at] = ((same ? 1 : 0) : I64);
			case _: // ref.as_non_null
				if (refs[at] == null) trap("null reference");
		}
	}

	static function elems(inst:WasmInstance, seg:Int, o:WasmObject, to:Int, from:Int, n:Int):Void
		for (i in 0...n) o.refs[to + i] = inst.elems[seg][from + i];

	static function width(t:Int):Int
		return switch t {
			case WasmTypes.I8: 1;
			case WasmTypes.I16: 2;
			case WasmTypes.I32 | WasmTypes.F32: 4;
			case WasmTypes.V128: 16;
			case _: 8;
		}

	static function checkData(inst:WasmInstance, seg:Int, from:Int, n:Int, t:Int):Void {
		var length = inst.droppedDatas[seg] ? 0 : inst.module.datas[seg].bytes.length;
		if (from < 0 || n < 0 || (from : Float) + (n : Float) * width(t) > length) trap("out of bounds memory access");
	}

	static function data(inst:WasmInstance, seg:Int, o:WasmObject, to:Int, from:Int, n:Int):Void {
		var bytes = inst.module.datas[seg].bytes, t = o.def.fields[0], w = width(t);
		inline function long(at:Int):I64 return WasmExec.makeI64(bytes.getInt32(at + 4), bytes.getInt32(at));
		for (i in 0...n) {
			var at = from + i * w;
			o.nums[to + i] = switch w {
				case 1: (bytes.get(at) : I64);
				case 2: (bytes.getUInt16(at) : I64);
				case 4: t == WasmTypes.F32 ? WasmExec.u32ToI64(bytes.getInt32(at)) : (bytes.getInt32(at) : I64);
				case _: long(at);
			}
			if (w == 16) o.his[to + i] = long(at + 8);
		}
	}
}
