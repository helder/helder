package helder.js;

import helder.js.Values;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;
import helder.js.Builtins.*;
import helder.js.Objects.*;
import helder.js.Strings.*;
import helder.js.Collections.*;
import helder.js.Globals.*;
import helder.core.async.Errors;
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.I64;
import hxmc.rt.Str;
import hxmc.unsafe.LibC;
#end

// Array's built-ins: Array and its prototype, and the array-likes its generic methods take.
@:access(helder.js.Builtins)
@:access(helder.js.Objects)
@:access(helder.js.Strings)
@:access(helder.js.Collections)
@:access(helder.js.Globals)
class Arrays {
	// (no element above an array's own, as of this epoch; the shapes and sizes it was seen with: most epochs change neither)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_clean_array_epoch")
	#end
	public static var cleanArrayEpoch = -1;
	static var cleanArray:Shapes.Shape = null;
	static var cleanObject:Shapes.Shape = null;
	static var cleanSize = 0;

	// (as of now, by the epoch it was last seen in)
	public static inline function cleanProto():Bool
		return Shapes.epoch == cleanArrayEpoch || checkCleanArrayProto();

	static function checkCleanArrayProto():Bool {
		var ap = ArrayProto, op = ObjectProto;
		if (ap == null || op == null || ap.proto != op || op.proto != null) return false;
		var a = ap.shape, o = op.shape, size = a.size() + o.size();
		if (a != cleanArray || o != cleanObject || size != cleanSize) {
			for (k in a.keys) if (k != null && Lib.index(k) >= 0) return false;
			for (k in o.keys) if (k != null && Lib.index(k) >= 0) return false;
			cleanArray = a;
			cleanObject = o;
			cleanSize = size;
		}
		Shapes.watch(ap, null);
		cleanArrayEpoch = Shapes.epoch;
		return true;
	}

	// Direct SlotsJit sort hooks registered by eval.Run when SlotsJit is active
	// (%Array.prototype.values%: an arguments object's @@iterator)
	public static var arrayValues:JsFunction = null;
	public static var fastSortNums:Null<(Array<Float>, JsFunction) -> Bool> = null;
	public static var fastSortItems:Null<(Array<Dynamic>, JsFunction) -> Bool> = null;

	public static function arrayLikeList(o:Dynamic):Array<Dynamic> {
		if (!isObject(o)) return error("TypeError", "CreateListFromArrayLike called on non-object");
		var n = Std.int(Math.min(lengthOf(o), 1e7));
		return [for (i in 0...n) get(o, i)];
	}

	public static function lengthOf(o:Dynamic):Float {
		if (Std.isOfType(o, JsArray)) return (o : JsArray).length;
		var n = toIntegerOrInfinity(get(o, "length"));
		return Math.max(0, Math.min(n, 9007199254740991.0));
	}

	// Array
	static function hasAt(o:Dynamic, i:Float):Bool {
		if (Std.isOfType(o, JsArray)) {
			var a:JsArray = cast o;
			if (a.nums != null) {
				if (i < a.nums.length) return true;
			}
			else if (i < a.items.length && !same(a.items[Std.int(i)], hole)) return true;
		}
		if (Std.isOfType(o, JsObject)) {
			var obj:JsObject = cast o;
			if (obj.form == Form.INDEXED && i >= 0 && i == Std.int(i) && i < Indexed.length(obj)) return true;
		}
		return has(o, Seed.numberText(i));
	}

	static function setAt(o:Dynamic, i:Float, v:Dynamic):Void put(o, i, v);

	static function deleteAt(o:Dynamic, i:Float):Void remove(o, Seed.numberText(i));

	// ArraySpeciesCreate's custom constructor, or null for an ordinary array.
	static function species(o:JsObject, length:Float):JsObject {
		if (o.form == Form.ARRAY && o.shape == Shapes.array && o.proto == ArrayProto || !Exotics.isArray(o)) return null;
		var ctor = getNamed(o, "constructor");
		if (isObject(ctor)) {
			ctor = getNamed(ctor, Symbols.species);
			if (ctor == null) return null;
		}
		if (same(ctor, undef()) || ctor == ArrayCtor) return null;
		if (!isConstructor(ctor)) return error("TypeError", "Array species is not a constructor");
		return construct(ctor, [length == 0 ? 0.0 : length], ctor);
	}

	static var ArrayCtor:JsFunction;

	// (a plain object with no element of its own or on its prototype: each one undefined, checked as it is read)
	static function bare(o:JsObject):Bool {
		var p = ObjectProto;
		return o.form == Form.PLAIN && o.bits & JsObject.PROXY == 0 && o.layout == null && !o.shape.dict && !o.shape.indexed()
			&& o.proto == p && p.proto == null && !p.shape.dict && !p.shape.indexed();
	}

	static function resultArray(length:Float):JsArray {
		if (length > 4294967295.0) return error("RangeError", "Invalid array length");
		var a = new JsArray(ArrayProto);
		a.length = length;
		return a;
	}

	static inline function writeResult(out:JsObject, plain:Bool, i:Float, value:Dynamic):Void {
		if (plain && i < 4294967295.0) setIndex(cast out, i, value);
		else Objects.createDataProperty(out, Seed.numberText(i), value);
	}

	static function resultLength(out:JsObject, plain:Bool, length:Float):Void {
		if (plain) (cast out : JsArray).length = arrayLength(length);
		else putNamed(out, "length", length);
	}

	static function sliceSpecies(o:JsObject, out:JsObject, start:Float, end:Float):JsObject {
		var i = start, k:Float = 0;
		while (i < end) {
			if (hasAt(o, i)) Objects.createDataProperty(out, Seed.numberText(k), get(o, i));
			k++;
			i++;
		}
		putNamed(out, "length", k);
		return out;
	}

	static function relative(v:Dynamic, len:Float):Float {
		var n = toIntegerOrInfinity(v);
		return n < 0 ? Math.max(len + n, 0) : Math.min(n, len);
	}

	// some (when true) and every
	static function test(t:Dynamic, a:Array<Dynamic>, when:Bool):Bool {
		var o = toObject(t), n = lengthOf(o), f = callback(arg(a, 0)), self = arg(a, 1);
		var i:Float = 0;
		while (i < n) {
			if (hasAt(o, i)) {
				var v = get(o, i);
				if (Seed.truth(call3(f, self, v, i, o)) == when) return when;
			}
			i++;
		}
		return !when;
	}

	// find, findIndex, findLast, findLastIndex: every index, holes too
	static function find(t:Dynamic, a:Array<Dynamic>, last:Bool, index:Bool):Dynamic {
		var o = toObject(t), n = lengthOf(o), f = callback(arg(a, 0)), self = arg(a, 1);
		var i:Float = last ? n - 1 : 0;
		while (i >= 0 && i < n) {
			var v = get(o, i);
			if (Seed.truth(call3(f, self, v, i, o))) return index ? (i : Dynamic) : v;
			i += last ? -1 : 1;
		}
		return index ? (-1 : Dynamic) : undef();
	}

	// IsConcatSpreadable
	static function spreads(v:Dynamic):Bool {
		if (!isObject(v)) return false;
		var said:Dynamic = getKey(v, Symbols.isConcatSpreadable, v);
		return same(said, undef()) ? Exotics.isArray(v) : Seed.truth(said);
	}

	static function setupArray():Void {
		var p = ArrayProto;
		var c = constructor("Array", 1, p, (_, a, nt) -> {
			var r:JsArray = cast array(a.length == 1 && isNumber(a[0]) ? [] : a.copy());
			if (a.length == 1 && isNumber(a[0])) setLength(r, a[0]);
			r.proto = protoFrom(nt, ArrayProto);
			return r;
		});
		ArrayCtor = c;
		getter(c, Symbols.species, t -> t);
		var unscopables = new JsObject(null);
		for (name in ["at", "copyWithin", "entries", "fill", "find", "findIndex", "findLast", "findLastIndex", "flat", "flatMap", "includes", "keys", "toReversed", "toSorted", "toSpliced", "values"]) unscopables.setOwn(name, true);
		p.setOwn(Symbols.unscopables, unscopables, Attr.HIDDEN | Attr.READONLY);
		Named.only("isArray", fixed(c, "isArray", 1, (_, a0:Dynamic, _, _) -> Exotics.isArray(a0)));
		Named.only("of", method(c, "of", 0, (t, a, _) -> {
			if (t == ArrayCtor || !isConstructor(t)) return array(a.copy());
			var out:JsObject = construct(t, [(a.length : Float)], t);
			for (i in 0...a.length) Objects.createDataProperty(out, Std.string(i), a[i]);
			putNamed(out, "length", (a.length : Float));
			return out;}));
		Named.only("from", fixed(c, "from", 1, (t, source:Dynamic, f:Dynamic, self:Dynamic) -> {
			var mapped = !same(f, undef()), plain = t == ArrayCtor || !isConstructor(t);
			if (mapped) callback(f);
			if (source == null || same(source, undef())) error("TypeError", Seed.text(source) + " is not iterable");
			var method = methodOf(source, Symbols.iterator), out:JsObject = null, n:Float = 0;
			function store(v:Dynamic):Void {
				writeResult(out, plain, n, mapped ? call2(f, self, v, n) : v);
				n++;
			}
			if (!same(method, undef())) {
				out = plain ? new JsArray(ArrayProto, null, []) : construct(t, [], t);
				Steps.of(source, method).each(store);
			} else {
				var o = toObject(source), count = lengthOf(o);
				// (numbers kept as numbers, as they come)
				out = plain ? new JsArray(ArrayProto, null, []) : construct(t, [count], t);
				while (n < count) store(bare(o) ? undef() : get(o, n));
			}
			resultLength(out, plain, n);
			return out;
		}));
		Named.only("push", method(p, "push", 1, (t, a, _) -> {
			// (the list's own: no element above it where Set would find one, a setter of Array.prototype's)
			if (Std.isOfType(t, JsArray) && (t : JsArray).proto == ArrayProto && cleanProto()) {
				var arr:JsArray = cast t;
				if (arr.nums != null && arr.extensible && arr.lengthWritable && Lambda.foreach(a, isNumber)) {
					for (v in a) arr.nums.push(v);
					arr.length = arr.nums.length;
					return arr.length;
				}
				if (arr.items.length == arr.length && arr.extensible && arr.lengthWritable) {
					for (v in a) arr.items.push(v);
					arr.length = arr.items.length;
					return arr.length;
				}
			}
			var o = toObject(t);
			var n = lengthOf(o);
			if (n + a.length > 9007199254740991.0) error("TypeError", "Pushing " + a.length + " elements on an array-like of length " + n + " is disallowed");
			for (v in a) setAt(o, n++, v);
			put(o, "length", n);
			return n;
		}));
		Named.only("pop", fixed(p, "pop", 0, (t, _, _, _) -> {
			if (Std.isOfType(t, JsArray)) {
				var arr:JsArray = cast t;
				if (arr.shape == Shapes.array && arr.lengthWritable) {
					if (arr.nums != null && arr.nums.length > 0 && arr.nums.length == arr.length) {
						arr.length--;
						return arr.nums.pop();
					}
					if (arr.nums == null && arr.items.length > 0 && arr.items.length == arr.length) {
						var last:Dynamic = arr.items[arr.items.length - 1];
						if (!same(last, hole)) {
							arr.items.pop();
							arr.length--;
							return last;
						}
					}
				}
			}
			var o = toObject(t);
			var n = lengthOf(o);
			if (n == 0) {
				put(o, "length", 0);
				return undef();
			}
			var v = get(o, n - 1);
			deleteAt(o, n - 1);
			put(o, "length", n - 1);
			return v;}));
		Named.only("shift", fixed(p, "shift", 0, (t, _, _, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			if (n == 0) {
				put(o, "length", 0);
				return undef();
			}
			if (Std.isOfType(o, JsArray)) {
				var arr:JsArray = cast o;
				if (arr.nums != null && arr.extensible && arr.lengthWritable) {
					arr.length--;
					return arr.nums.shift();
				}
				if (arr.items.length == n && arr.extensible && arr.lengthWritable) {
					var v = arr.items.shift();
					arr.length--;
					return same(v, hole) ? undef() : v;
				}
			}
			var v = get(o, 0);
			var i:Float = 1;
			while (i < n) {
				if (hasAt(o, i)) setAt(o, i - 1, get(o, i)); else deleteAt(o, i - 1);
				i++;
			}
			deleteAt(o, n - 1);
			put(o, "length", n - 1);
			return v;
		}));
		Named.only("unshift", method(p, "unshift", 1, (t, a, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var count = a.length;
			if (count > 0 && n + count > 9007199254740991.0) error("TypeError", "Invalid array length");
			var i = count == 0 ? 0 : n;
			while (i > 0) {
				i--;
				if (hasAt(o, i)) setAt(o, i + count, get(o, i)); else deleteAt(o, i + count);
			}
			for (j in 0...count) setAt(o, j, a[j]);
			put(o, "length", n + count);
			return n + count;}));
		Named.only("join", fixed(p, "join", 1, (t, a0:Dynamic, _, _) -> join(toObject(t), a0)));
		fixed(p, "toString", 0, (t, _, _, _) -> {
			var o = toObject(t);
			var j = get(o, "join");
			return isCallable(j) ? call(j, o, []) : objectToString(o);});
		Named.only("toLocaleString", fixed(p, "toLocaleString", 0, (t, _, _, _) -> join(toObject(t), undef(), true)));
		Named.only("slice", fixed(p, "slice", 2, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var start = relative(a0, n);
			var end = same(a1, undef()) ? n : relative(a1, n);
			var count = Math.max(end - start, 0);
			var custom = species(o, count);
			if (custom != null) return sliceSpecies(o, custom, start, end);
			if (count > 4294967295.0) return error("RangeError", "Invalid array length");
			if (Std.isOfType(o, JsArray) && o.shape == Shapes.array && end <= 2147483647.0) {
				var arr:JsArray = cast o;
				var s = Std.int(start), e = Std.int(end);
				if (arr.nums != null && e <= arr.nums.length) {
					var outNums = arr.nums.slice(s, e);
					var out = new JsArray(ArrayProto, null, outNums);
					out.length = outNums.length;
					return out;
				}
				if (arr.nums == null && e <= arr.items.length) {
					var src = arr.items;
					var outItems:Array<Dynamic> = [];
					var dense = true;
					var j = s;
					while (j < e) {
						var v:Dynamic = src[j];
						if (same(v, hole)) {
							dense = false;
							break;
						}
						outItems.push(v);
						j++;
					}
					if (dense) {
						var out = new JsArray(ArrayProto, outItems, null);
						out.length = outItems.length;
						return out;
					}
				}
			}
			var out = new JsArray(ArrayProto);
			var i = start;
			var k:Float = 0;
			while (i < end) {
				if (hasAt(o, i)) setIndex(out, k, get(o, i));
				k++;
				i++;
			}
			out.length = k;
			return out;}));
		Named.only("at", fixed(p, "at", 1, (t, a0:Dynamic, _, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = toIntegerOrInfinity(a0);
			if (i < 0) i += n;
			return i < 0 || i >= n ? undef() : get(o, i);}));
		Named.only("indexOf", fixed(p, "indexOf", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = n == 0 || same(a1, undef()) ? 0 : toIntegerOrInfinity(a1);
			if (i < 0) i = Math.max(i + n, 0);
			var x:Dynamic = a0;
			if (Std.isOfType(o, JsArray) && o.shape == Shapes.array && i == Std.int(i) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var ii = Std.int(i), nn = Std.int(n);
				if (arr.nums != null) {
					if (!isNumber(x)) return (-1.0 : Float);
					var xn:Float = x;
					if (xn != xn) return (-1.0 : Float);
					var lim = nn < arr.nums.length ? nn : arr.nums.length;
					while (ii < lim) {
						if (arr.nums[ii] == xn) return (ii : Float);
						ii++;
					}
					i = ii;
				} else {
					var src = arr.items;
					var lim = nn < src.length ? nn : src.length;
					while (ii < lim) {
						var v:Dynamic = src[ii];
						if (!same(v, hole)) {
							if (Seed.strictEq(v, x)) return (ii : Float);
						} else if (hasAt(o, ii) && Seed.strictEq(get(o, ii), x)) return (ii : Float);
						ii++;
					}
					i = ii;
				}
			} else if (Std.isOfType(o, JsObject)) {
				var obj:JsObject = cast o;
				if (obj.form == Form.INDEXED && i == Std.int(i)) {
					var ii = Std.int(i);
					var lim = n < Indexed.length(obj) ? Std.int(n) : Indexed.length(obj);
					while (ii < lim) {
						if (Seed.strictEq(Indexed.item(obj, ii), x)) return (ii : Float);
						ii++;
					}
					i = ii;
				}
			}
			while (i < n) {
				if (hasAt(o, i) && Seed.strictEq(get(o, i), x)) return i;
				i++;
			}
			return -1;}));
		Named.only("lastIndexOf", method(p, "lastIndexOf", 1, (t, a, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = n == 0 || a.length < 2 ? n - 1 : toIntegerOrInfinity(arg(a, 1));
			if (i < 0) i += n; else i = Math.min(i, n - 1);
			var x = arg(a, 0);
			while (i >= 0) {
				if (hasAt(o, i) && Seed.strictEq(get(o, i), x)) return i;
				i--;
			}
			return -1;}));
		Named.only("includes", fixed(p, "includes", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = n == 0 || same(a1, undef()) ? 0 : toIntegerOrInfinity(a1);
			if (i < 0) i = Math.max(i + n, 0);
			var x:Dynamic = a0;
			if (Std.isOfType(o, JsArray) && o.shape == Shapes.array && i == Std.int(i) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var ii = Std.int(i), nn = Std.int(n);
				if (arr.nums != null && nn <= arr.nums.length) {
					if (isNumber(x)) {
						var xn:Float = x;
						var isNan = xn != xn;
						while (ii < nn) {
							var v = arr.nums[ii];
							if (isNan ? (v != v) : (v == xn)) return true;
							ii++;
						}
					}
					return false;
				}
				if (arr.nums == null && nn <= arr.items.length) {
					var src = arr.items;
					while (ii < nn) {
						var v:Dynamic = src[ii];
						if (!same(v, hole)) {
							if (sameValueZero(v, x)) return true;
						} else if (sameValueZero(get(o, ii), x)) return true;
						ii++;
					}
					return false;
				}
			}
			while (i < n) {
				if (sameValueZero(get(o, i), x)) return true;
				i++;
			}
			return false;}));
		// (each its own function: the loop runs per element)
		Named.only("map", fixed(p, "map", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t), n = lengthOf(o), f = callback(a0), self:Dynamic = a1;
			var custom = species(o, n), plain = custom == null;
			if (plain && Std.isOfType(o, JsArray) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var len = Std.int(n);
				var outItems:Array<Dynamic> = [];
				var out = new JsArray(ArrayProto, outItems, null);
				out.length = len;
				var k = 0;
				while (k < len) {
					var present = false;
					var v:Dynamic = null;
					if (arr.shape == Shapes.array) {
						if (arr.nums != null) {
							if (k < arr.nums.length) {
								v = arr.nums[k];
								present = true;
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						} else {
							var src = arr.items;
							if (k < src.length) {
								v = src[k];
								if (!same(v, hole)) present = true;
								else if (hasAt(o, k)) {
									v = get(o, k);
									present = true;
								}
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						}
					} else if (hasAt(o, k)) {
						v = get(o, k);
						present = true;
					}
					if (present) {
						var res:Dynamic = call3(f, self, v, (k : Float), o);
						while (outItems.length < k) outItems.push(hole);
						outItems.push(res);
					}
					k++;
				}
				// (numbers kept as numbers: compiled code reads them so)
				if (outItems.length == len) {
					var ns = new Array<Float>();
					ns.resize(len);
					var all = true;
					for (i in 0...len) {
						var x:Dynamic = outItems[i];
						if (!Kind.number(x)) {
							all = false;
							break;
						}
						ns[i] = x;
					}
					if (all) {
						var r = new JsArray(ArrayProto, null, ns);
						r.length = len;
						return (r : JsObject);
					}
				}
				return (out : JsObject);
			}
			var out = plain ? resultArray(n) : custom;
			var i:Float = 0;
			while (i < n) {
				if (hasAt(o, i)) {
					var v:Dynamic = get(o, i);
					writeResult(out, plain, i, call3(f, self, v, i, o));
				}
				i++;
			}
			return out;}));
		Named.only("filter", fixed(p, "filter", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t), n = lengthOf(o), f = callback(a0), self:Dynamic = a1;
			var custom = species(o, 0), plain = custom == null;
			if (plain && Std.isOfType(o, JsArray) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var len = Std.int(n);
				var outItems:Array<Dynamic> = [];
				var k = 0;
				while (k < len) {
					var present = false;
					var v:Dynamic = null;
					if (arr.shape == Shapes.array) {
						if (arr.nums != null) {
							if (k < arr.nums.length) {
								v = arr.nums[k];
								present = true;
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						} else {
							var src = arr.items;
							if (k < src.length) {
								v = src[k];
								if (!same(v, hole)) present = true;
								else if (hasAt(o, k)) {
									v = get(o, k);
									present = true;
								}
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						}
					} else if (hasAt(o, k)) {
						v = get(o, k);
						present = true;
					}
					if (present && Seed.truth(call3(f, self, v, (k : Float), o))) outItems.push(v);
					k++;
				}
				var out = new JsArray(ArrayProto, outItems, null);
				out.length = outItems.length;
				return (out : JsObject);
			}
			var out = plain ? resultArray(0) : custom;
			var i:Float = 0, to:Float = 0;
			while (i < n) {
				if (hasAt(o, i)) {
					var v:Dynamic = get(o, i);
					if (Seed.truth(call3(f, self, v, i, o))) writeResult(out, plain, to++, v);
				}
				i++;
			}
			return out;}));
		Named.only("forEach", fixed(p, "forEach", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t), n = lengthOf(o), f = callback(a0), self:Dynamic = a1;
			if (Std.isOfType(o, JsArray) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var len = Std.int(n);
				var k = 0;
				while (k < len) {
					var present = false;
					var v:Dynamic = null;
					if (arr.shape == Shapes.array) {
						if (arr.nums != null) {
							if (k < arr.nums.length) {
								v = arr.nums[k];
								present = true;
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						} else {
							var src = arr.items;
							if (k < src.length) {
								v = src[k];
								if (!same(v, hole)) present = true;
								else if (hasAt(o, k)) {
									v = get(o, k);
									present = true;
								}
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						}
					} else if (hasAt(o, k)) {
						v = get(o, k);
						present = true;
					}
					if (present) call3(f, self, v, (k : Float), o);
					k++;
				}
				return undef();
			}
			var i:Float = 0;
			while (i < n) {
				if (hasAt(o, i)) {
					var v:Dynamic = get(o, i);
					call3(f, self, v, i, o);
				}
				i++;
			}
			return undef();}));
		Named.only("some", method(p, "some", 1, (t, a, _) -> test(t, a, true)));
		Named.only("every", method(p, "every", 1, (t, a, _) -> test(t, a, false)));
		Named.only("find", method(p, "find", 1, (t, a, _) -> find(t, a, false, false)));
		Named.only("findIndex", method(p, "findIndex", 1, (t, a, _) -> find(t, a, false, true)));
		Named.only("findLast", method(p, "findLast", 1, (t, a, _) -> find(t, a, true, false)));
		Named.only("findLastIndex", method(p, "findLastIndex", 1, (t, a, _) -> find(t, a, true, true)));
		Named.only(["reduce", "reduceRight"], for (name in ["reduce", "reduceRight"]) method(p, name, 1, (t, a, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var f = callback(arg(a, 0));
			var reverse = name == "reduceRight";
			var acc:Dynamic = arg(a, 1);
			var ready = a.length >= 2;
			if (Std.isOfType(o, JsArray) && n <= 2147483647.0) {
				var arr:JsArray = cast o;
				var len = Std.int(n);
				var k = reverse ? len - 1 : 0;
				var step = reverse ? -1 : 1;
				while (k >= 0 && k < len) {
					var present = false;
					var v:Dynamic = null;
					if (arr.shape == Shapes.array) {
						if (arr.nums != null) {
							if (k < arr.nums.length) {
								v = arr.nums[k];
								present = true;
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						} else {
							var src = arr.items;
							if (k < src.length) {
								v = src[k];
								if (!same(v, hole)) present = true;
								else if (hasAt(o, k)) {
									v = get(o, k);
									present = true;
								}
							} else if (hasAt(o, k)) {
								v = get(o, k);
								present = true;
							}
						}
					} else if (hasAt(o, k)) {
						v = get(o, k);
						present = true;
					}
					if (present) {
						if (!ready) {
							acc = v;
							ready = true;
						} else acc = call4(f, undef(), acc, v, (k : Float), o);
					}
					k += step;
				}
				if (!ready) error("TypeError", "Reduce of empty array with no initial value");
				return acc;
			}
			var i:Float = reverse ? n - 1 : 0;
			while (i >= 0 && i < n) {
				if (hasAt(o, i)) {
					if (!ready) {
						acc = get(o, i);
						ready = true;
					} else acc = call4(f, undef(), acc, get(o, i), i, o);
				}
				i += reverse ? -1 : 1;
			}
			if (!ready) error("TypeError", "Reduce of empty array with no initial value");
			return acc;
		}));
		Named.only("reverse", fixed(p, "reverse", 0, (t, _, _, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var left:Float = 0;
			while (left < Math.ffloor(n / 2)) {
				var right = n - left - 1;
				// (each looked for, then read, in turn)
				var l = hasAt(o, left), lv = l ? get(o, left) : null, r = hasAt(o, right), rv = r ? get(o, right) : null;
				if (r) setAt(o, left, rv); else if (l) deleteAt(o, left);
				if (l) setAt(o, right, lv); else if (r) deleteAt(o, right);
				left++;
			}
			return o;}));
		Named.only("toReversed", fixed(p, "toReversed", 0, (t, _, _, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			return array([for (i in 0...copied(n)) get(o, n - 1 - i)]);}));
		Named.only("fill", fixed(p, "fill", 1, (t, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = relative(a1, n);
			var end = same(a2, undef()) ? n : relative(a2, n);
			while (i < end) setAt(o, i++, a0);
			return o;}));
		Named.only("concat", method(p, "concat", 1, (t, a, _) -> {
			var o = toObject(t);
			var custom = species(o, 0), plain = custom == null, out = plain ? resultArray(0) : custom;
			var to:Float = 0;
			for (item in ([o] : Array<Dynamic>).concat(a)) {
				if (spreads(item)) {
					var n = lengthOf(item);
					if (to + n > 9007199254740991.0) error("TypeError", "Array result is too large");
					var i:Float = 0;
					while (i < n) {
						if (hasAt(item, i)) writeResult(out, plain, to + i, get(item, i));
						i++;
					}
					to += n;
				}
				else {
					if (to >= 9007199254740991.0) error("TypeError", "Array result is too large");
					writeResult(out, plain, to++, item);
				}
			}
			resultLength(out, plain, to);
			return out;
		}));
		Named.only("keys", fixed(p, "keys", 0, (t, _, _, _) -> new JsIterator(ArrayIteratorProto, toObject(t), "keys")));
		Named.only("entries", fixed(p, "entries", 0, (t, _, _, _) -> new JsIterator(ArrayIteratorProto, toObject(t), "entries")));
		var values = arrayValues = native("values", 0, (t, _, _) -> new JsIterator(ArrayIteratorProto, toObject(t), "values"));
		p.setOwn("values", values, Attr.HIDDEN);
		p.setOwn(Symbols.iterator, values, Attr.HIDDEN);
		Named.only(["splice", "toSpliced"], for (name in ["splice", "toSpliced"]) method(p, name, 2, (t, a, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var start = relative(arg(a, 0), n);
			var count = a.length == 0 ? 0 : a.length == 1 ? n - start : Math.min(Math.max(toIntegerOrInfinity(arg(a, 1)), 0), n - start);
			var inserted = a.slice(2);
			if (n + inserted.length - count > 9007199254740991.0) error("TypeError", "Invalid array length");
			if (name == "toSpliced") {
				copied(n + inserted.length - count);
				var out = [];
				var i:Float = 0;
				while (i < start) out.push(get(o, i++));
				for (v in inserted) out.push(v);
				i = start + count;
				while (i < n) out.push(get(o, i++));
				return array(out);
			}
			var custom = species(o, count), plain = custom == null, removed = plain ? resultArray(count) : custom;
			var k:Float = 0;
			while (k < count) {
				if (hasAt(o, start + k)) writeResult(removed, plain, k, get(o, start + k));
				k++;
			}
			resultLength(removed, plain, count);
			var delta = inserted.length - count;
			if (delta < 0) {
				var i = start;
				while (i < n - count) {
					var from = i + count, to = i + inserted.length;
					if (hasAt(o, from)) setAt(o, to, get(o, from)); else deleteAt(o, to);
					i++;
				}
				var j = n;
				while (j > n + delta) {
					deleteAt(o, j - 1);
					j--;
				}
			}
			else if (delta > 0) {
				var i = n - count;
				while (i > start) {
					var from = i + count - 1, to = i + inserted.length - 1;
					if (hasAt(o, from)) setAt(o, to, get(o, from)); else deleteAt(o, to);
					i--;
				}
			}
			for (j in 0...inserted.length) setAt(o, start + j, inserted[j]);
			put(o, "length", n + delta);
			return removed;
		}));
		Named.only(["sort", "toSorted"], for (name in ["sort", "toSorted"]) fixed(p, name, 1, (t, a0:Dynamic, _, _) -> {
			var cmp = a0;
			if (!same(cmp, undef())) callback(cmp);
			var o = toObject(t);
			var n = lengthOf(o);
			if (name == "toSorted") copied(n);
			var present:Array<Dynamic> = [];
			var undefineds = 0;
			// (an array without own properties or holes: its elements read and, sorted, written as they are)
			var plain:JsArray = Std.isOfType(o, JsArray) ? cast o : null;
			if (plain != null && (plain.shape != Shapes.array || plain.length != (plain.nums != null ? plain.nums.length : plain.items.length))) plain = null;
			if (plain != null && plain.nums != null && !same(cmp, undef()) && fastSortNums != null && Std.isOfType(cmp, JsFunction)) {
				var cfn:JsFunction = cast cmp;
				if (cfn.bits & JsObject.PROXY == 0 && (cfn.code != null || (cfn.boundFn != null && cfn.boundArgs == null && cfn.boundFn.code != null))) {
					var nums = plain.nums.copy();
					if (fastSortNums(nums, cfn)) {
						if (name == "sort" && plain.shape == Shapes.array && plain.extensible && plain.length == n) {
							plain.nums = nums;
							return (plain : JsObject);
						}
						if (name == "toSorted") {
							var out = new JsArray(Builtins.ArrayProto, null, nums);
							out.length = nums.length;
							return (out : JsObject);
						}
						var k:Float = 0;
						for (x in nums) setAt(o, k++, (x : Dynamic));
						return o;
					}
				}
			}
			if (plain != null && plain.nums != null) present = [for (x in plain.nums) (x : Dynamic)];
			else if (plain != null) {
				var src = plain.items;
				var dense = true;
				for (i in 0...src.length) {
					var v:Dynamic = src[i];
					if (same(v, hole)) {
						dense = false;
						break;
					}
					if (same(v, undef())) undefineds++;
					else present.push(v);
				}
				if (!dense) {
					plain = null;
					present = [];
					undefineds = 0;
				}
			}
			if (plain == null) {
				var i:Float = 0;
				while (i < n) {
					if (name == "toSorted" || hasAt(o, i)) {
						var v:Dynamic = get(o, i);
						if (same(v, undef())) undefineds++; else present.push(v);
					}
					i++;
				}
			}
			if (!same(cmp, undef())) {
				var cfn:JsFunction = Std.isOfType(cmp, JsFunction) && (cast cmp : JsFunction).bits & JsObject.PROXY == 0 ? cast cmp : null;
				var fastSorted = cfn != null && fastSortItems != null
					&& (cfn.code != null || (cfn.boundFn != null && cfn.boundArgs == null && cfn.boundFn.code != null))
					&& fastSortItems(present, cfn);
				if (!fastSorted) {
					var cmpJs:JsFunction = cfn != null && cfn.code != null && Lib.runCodeFixed != null ? cfn : null;
					var u = undef();
					if (cmpJs != null) {
						sortList(present, (x, y) -> {
							var rv:Dynamic = Lib.runCodeFixed(cmpJs, u, 2, x, y, u);
							var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
							return r > 0 ? 1 : r < 0 ? -1 : 0;
						});
					} else {
						sortList(present, (x, y) -> {
							var rv:Dynamic = call2(cmp, u, x, y);
							var r:Float = Std.isOfType(rv, Float) ? (rv : Float) : Seed.numeric(rv);
							return r > 0 ? 1 : r < 0 ? -1 : 0;
						});
					}
				}
			}
			else if (Lambda.exists(present, v -> isObject(v))) sortList(present, (x, y) -> compareStrings(Seed.text(x), Seed.text(y)));
			// (primitives' text has no side effects: each made once)
			else {
				var texts = [for (v in present) Seed.text(v)];
				var order = [for (j in 0...present.length) j];
				sortList(order, (x, y) -> compareStrings(texts[x], texts[y]));
				present = [for (j in order) present[j]];
			}
			if (name == "sort" && plain != null && plain.shape == Shapes.array && plain.extensible && plain.length == n) {
				if (undefineds == 0 && plain.nums != null) plain.nums = [for (v in present) (v : Float)];
				else {
					for (_ in 0...undefineds) present.push(undef());
					plain.items = present;
				}
				return plain;
			}
			if (name == "toSorted") {
				for (_ in 0...undefineds) present.push(undef());
				return array(present);
			}
			var k:Float = 0;
			for (v in present) setAt(o, k++, v);
			for (_ in 0...undefineds) setAt(o, k++, undef());
			while (k < n) deleteAt(o, k++);
			return o;
		}));
		Named.only("copyWithin", fixed(p, "copyWithin", 2, (t, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var target = relative(a0, n), start = relative(a1, n), end = same(a2, undef()) ? n : relative(a2, n);
			var count = Math.min(end - start, n - target);
			var direction:Float = 1;
			if (start < target && target < start + count) {
				direction = -1;
				start += count - 1;
				target += count - 1;
			}
			while (count > 0) {
				if (hasAt(o, start)) setAt(o, target, get(o, start)); else deleteAt(o, target);
				start += direction;
				target += direction;
				count--;
			}
			return o;}));
		Named.only("flat", fixed(p, "flat", 0, (t, a0:Dynamic, _, _) -> {
			var o = toObject(t), n = lengthOf(o);
			var depth = same(a0, undef()) ? 1 : Math.max(toIntegerOrInfinity(a0), 0);
			var custom = species(o, 0), plain = custom == null, out = plain ? resultArray(0) : custom;
			var i:Float = 0, to:Float = 0;
			while (i < n) {
				if (hasAt(o, i)) to = flatten(out, plain, to, get(o, i), depth);
				i++;
			}
			return out;}));
		Named.only("flatMap", fixed(p, "flatMap", 1, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t), n = lengthOf(o), f = callback(a0);
			var custom = species(o, 0), plain = custom == null, out = plain ? resultArray(0) : custom;
			var i:Float = 0, to:Float = 0;
			while (i < n) {
				if (hasAt(o, i)) to = flatten(out, plain, to, call3(f, a1, get(o, i), i, o), 1);
				i++;
			}
			return out;}));
		Named.only("with", fixed(p, "with", 2, (t, a0:Dynamic, a1:Dynamic, _) -> {
			var o = toObject(t);
			var n = lengthOf(o);
			var i = toIntegerOrInfinity(a0);
			if (i < 0) i += n;
			if (i < 0 || i >= n) error("RangeError", "Invalid index : " + Seed.text(a0));
			return array([for (j in 0...copied(n)) j == i ? a1 : get(o, j)]);}));
	}

	// (a copy's length: an array's)
	static function copied(n:Float):Int return n > 4294967295.0 ? error("RangeError", "Invalid array length") : Std.int(n);

	static function join(o:Dynamic, separator:Dynamic, locale = false):String {
		var n = lengthOf(o), sep = same(separator, undef()) ? "," : Seed.text(separator);
		var b = new StringBuf();
		var i:Float = 0;
		if (cycle.indexOf(o) >= 0) return "";
		// (an array without own properties' elements read as they are, a hole
		// or one past them by get: a property of its shape is an accessor's)
		var a:JsArray = Std.isOfType(o, JsArray) && (o : JsArray).shape == Shapes.array ? o : null;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		// (one of strings, undefined and null: no code runs, none of it joined again)
		if (a != null && !locale && a.nums == null && n == a.items.length) {
			var s = joinFlat(a.items, a.items.length, sep);
			if (s != null) return s;
		}
		#end
		cycle.push(o);
		try {
			while (i < n) {
				if (i > 0) b.add(sep);
				var k = Std.int(i);
				var v:Dynamic = a == null ? hole : a.nums != null ? (k < a.nums.length ? a.nums[k] : hole) : k < a.items.length ? a.items[k] : hole;
				if (same(v, hole)) v = get(o, i);
				i++;
				if (v != null && !same(v, undef())) b.add(Seed.text(locale ? callMethod(v, "toLocaleString", []) : v));
			}
		}
		catch (e:haxe.Exception) {
			cycle.pop();
			throw Errors.kept(e);
		}
		cycle.pop();
		return b.toString();
	}
	static var cycle:Array<Dynamic> = [];

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	// (a list of strings, undefined and null joined by sep: their length summed, the string made that long once and each
	// copied in; null where one is anything else, which runs code or is a hole)
	static function joinFlat(items:Array<Dynamic>, n:Int, sep:String):Null<String> {
		var total = 0.0, wide = !Str.isOne(sep);
		for (i in 0...n) {
			var v:Dynamic = items[i];
			if (Kind.string(v)) {
				var s:String = v;
				total += s.length;
				if (!Str.isOne(s)) wide = true;
			} else if (v != null && !same(v, undef())) return null;
		}
		if (n > 1) total += (n - 1) * sep.length;
		if (total > Strings.MAX_LENGTH) error("RangeError", "Invalid string length");
		var out = wide ? Str.make2(Std.int(total)) : Str.make1(Std.int(total));
		var off = 0, sl = sep.length;
		for (i in 0...n) {
			if (i > 0 && sl > 0) off = copyAt(out, off, sep, wide);
			var v:Dynamic = items[i];
			if (Kind.string(v)) off = copyAt(out, off, v, wide);
		}
		return out;
	}

	// (s written into out at off, out two bytes a unit where wide; no allocation, the units' addresses taken here: the
	// offset after it)
	@:hxmc.unsafe(gc) static function copyAt(out:String, off:Int, s:String, wide:Bool):Int {
		var k = s.length;
		if (k == 0) return off;
		var dst = Str.unitsAddr(out), src = Str.unitsAddr(s);
		if (!wide) LibC.memcpy(dst.add(off), src, (k : I64));
		else if (!Str.isOne(s)) LibC.memcpy(dst.add(off << 1), src, ((k << 1) : I64));
		else {
			var d = dst.add(off << 1);
			for (j in 0...k) hxmc.unsafe.Mem.setU16At(d, 0, j, hxmc.unsafe.Mem.getU8At(src, 0, j));
		}
		return off + k;
	}
	#end
	static function flatten(out:JsObject, plain:Bool, to:Float, v:Dynamic, depth:Float):Float {
		if (depth > 0 && Exotics.isArray(v)) {
			var n = lengthOf(v);
			var i:Float = 0;
			while (i < n) {
				if (hasAt(v, i)) to = flatten(out, plain, to, get(v, i), depth - 1);
				i++;
			}
			return to;
		}
		if (to >= 9007199254740991.0) return error("TypeError", "Array result is too large");
		writeResult(out, plain, to, v);
		return to + 1;
	}

	static inline var RUN = 32;

	// a stable sort in place, as TimSort goes without its galloping: the
	// runs found as they are (a strictly descending one reversed), a short
	// one lengthened to RUN by binary insertion, the runs merged in pairs
	// through one scratch list (a pair already in order not merged)
	public static function sortList<T>(a:Array<T>, cmp:(T, T) -> Int):Void {
		var n = a.length;
		if (n < 2) return;
		var bounds = [0];
		var lo = 0;
		while (lo < n) {
			var hi = lo + 1;
			if (hi < n) {
				if (cmp(a[hi], a[lo]) < 0) {
					while (hi + 1 < n && cmp(a[hi + 1], a[hi]) < 0) hi++;
					var i = lo, j = hi;
					while (i < j) {
						var x = a[i];
						a[i++] = a[j];
						a[j--] = x;
					}
				}
				else while (hi + 1 < n && cmp(a[hi + 1], a[hi]) >= 0) hi++;
				hi++;
			}
			var end = lo + RUN < n ? lo + RUN : n;
			if (hi < end) {
				insertion(a, lo, hi, end, cmp);
				hi = end;
			}
			bounds.push(hi);
			lo = hi;
		}
		var scratch:Array<T> = [];
		while (bounds.length > 2) {
			var next = [0], k = 0;
			while (k + 2 < bounds.length) {
				merge(a, bounds[k], bounds[k + 1], bounds[k + 2], scratch, cmp);
				next.push(bounds[k + 2]);
				k += 2;
			}
			if (k + 1 < bounds.length) next.push(bounds[k + 1]);
			bounds = next;
		}
	}

	// (a[start...end] inserted into the sorted a[lo...start], each after its equals)
	static function insertion<T>(a:Array<T>, lo:Int, start:Int, end:Int, cmp:(T, T) -> Int):Void {
		for (i in start...end) {
			var x = a[i];
			var l = lo, r = i;
			while (l < r) {
				var m = (l + r) >> 1;
				if (cmp(x, a[m]) < 0) r = m; else l = m + 1;
			}
			var j = i;
			while (j > l) {
				a[j] = a[j - 1];
				j--;
			}
			a[l] = x;
		}
	}

	static function merge<T>(a:Array<T>, lo:Int, mid:Int, hi:Int, scratch:Array<T>, cmp:(T, T) -> Int):Void {
		if (cmp(a[mid - 1], a[mid]) <= 0) return;
		var n = mid - lo;
		for (x in 0...n) scratch[x] = a[lo + x];
		var i = 0, j = mid, k = lo;
		while (i < n && j < hi) a[k++] = cmp(scratch[i], a[j]) <= 0 ? scratch[i++] : a[j++];
		while (i < n) a[k++] = scratch[i++];
	}
}
