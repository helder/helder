package helder.js;

import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.I64;
import helder.js.Val.Heap;

// Array.prototype's iteration methods (ECMA-262 23.1.3), as the spec has them, ported from the old
// runtime's (Arrays.hx): this as an object, its length as LengthOfArrayLike, each index asked with
// HasProperty and read with Get (find* and includes read every index), results made with
// ArraySpeciesCreate and CreateDataPropertyOrThrow. A dense array's own elements are read directly;
// a hole, or an index past what the array now holds, goes the generic way (a hole shows its prototype's).
class ArrayRt {
	static inline var MAX_LENGTH = 9007199254740991.0; // 2^53 - 1
	static inline var MAX_ARRAY_LENGTH = 4294967295.0; // 2^32 - 1

	// the Array method's id for a %TypedArray% one
	public static function arrayIdOf(taBid:Int):Int {
		return switch taBid {
			case Rt.B_TA_IT_FOREACH: Rt.B_ARR_FOREACH;
			case Rt.B_TA_IT_MAP: Rt.B_ARR_MAP;
			case Rt.B_TA_IT_FILTER: Rt.B_ARR_FILTER;
			case Rt.B_TA_IT_SOME: Rt.B_ARR_SOME;
			case Rt.B_TA_IT_EVERY: Rt.B_ARR_EVERY;
			case Rt.B_TA_IT_FIND: Rt.B_ARR_FIND;
			case Rt.B_TA_IT_FINDIDX: Rt.B_ARR_FINDIDX;
			case Rt.B_TA_IT_FINDLAST: Rt.B_ARR_FINDLAST;
			case Rt.B_TA_IT_FINDLASTIDX: Rt.B_ARR_FINDLASTIDX;
			case Rt.B_TA_IT_REDUCE: Rt.B_ARR_REDUCE;
			case Rt.B_TA_IT_REDUCER: Rt.B_ARR_REDUCER;
			case Rt.B_TA_IT_INDEXOF: Rt.B_ARR_INDEXOF;
			case Rt.B_TA_IT_LASTIDX: Rt.B_ARR_LASTIDX;
			case Rt.B_TA_IT_INCLUDES: Rt.B_ARR_INCLUDES;
			case _: Rt.B_ARR_AT;
		}
	}

	public static inline function isTyped(v:I64):Bool
		return Val.isArr(v) && Mem.getI32(Val.asPtr(v), Val.ARR_KIND) >= Val.ELEM_U8;

	// typed: %TypedArray%.prototype's (this must be a typed array; map and filter make one of its species)
	public static function call(bid:Int, self:I64, args:Ptr, argc:Int, typed:Bool):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		var name = methodName(bid);
		var owner = typed ? "%TypedArray%.prototype." : "Array.prototype.";
		if (typed && !isTyped(self)) return Rt.throwError("TypeError", owner + name + ": this is not a typed array");
		if (self == Val.UNDEF() || self == Val.NULL())
			return Rt.throwError("TypeError", owner + name + " called on null or undefined");
		var o = self;
		var len = lengthOf(o);
		if (Rt.hasExc) return Val.EXC();
		switch bid {
			case Rt.B_ARR_FOREACH | Rt.B_ARR_SOME | Rt.B_ARR_EVERY | Rt.B_ARR_MAP | Rt.B_ARR_FILTER:
				var cb = argAt(0);
				if (!Val.isFn(cb)) return Rt.throwError("TypeError", "Array.prototype." + name + ": the callback is not a function");
				var thisArg = argAt(1);
				var out = Val.UNDEF();
				// (a plain array's map result is not seen until it is returned: it is filled packed, and given its
				// length, holes and all, at the end)
				var packedMap = bid == Rt.B_ARR_MAP && !typed && Val.isArr(o) && plainArraySpecies(Val.asPtr(o)) && len <= 2147483647.0;
				if (packedMap) out = Val.ofArr(Heap.newArr(0, len < 1024 ? Std.int(len) : 1024, Val.ELEM_INT, Rt.arrProto));
				else if (bid == Rt.B_ARR_MAP) out = typed ? typedSpeciesCreate(o, len) : speciesCreate(o, len);
				else if (bid == Rt.B_ARR_FILTER && !typed) {
					out = Val.isArr(o) && plainArraySpecies(Val.asPtr(o))
						? Val.ofArr(Heap.newArr(0, len < 8 ? Std.int(len) : 8, Val.ELEM_INT, Rt.arrProto)) : speciesCreate(o, 0);
				}
				if (Rt.hasExc) return Val.EXC();
				// (a typed array's filter keeps what it keeps, then makes the result at that length)
				var kept:Array<I64> = typed && bid == Rt.B_ARR_FILTER ? [] : null;
				var to = 0.0;
				var ca = Mem.stack(24);
				// (the index an Int below 2^31, a Float past it: an array-like's length can be 2^53 - 1)
				var big = len > 2147483647.0;
				var n = big ? 0 : Std.int(len);
				var isArr = Val.isArr(o);
				var ki = 0;
				var k = 0.0;
				while (big ? k < len : ki < n) {
					var v = !big && isArr && Heap.arrHasOwn(Val.asPtr(o), ki) ? Heap.arrGet(Val.asPtr(o), ki) : elemIfPresentSlow(o, big ? k : ki);
					if (v == Val.EXC()) return v;
					if (!big) k = ki;
					if (v != Val.HOLE()) {
						Mem.setI64(ca, 0, v);
						Mem.setI64(ca, 8, big ? Val.ofNum(k) : Val.ofInt(ki));
						Mem.setI64(ca, 16, o);
						var r = Rt.callJsFn(cb, thisArg, ca, 3);
						if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
						switch bid {
							case Rt.B_ARR_SOME: if (Rt.truthy(r)) return Val.TRUE();
							case Rt.B_ARR_EVERY: if (!Rt.truthy(r)) return Val.FALSE();
							case Rt.B_ARR_MAP:
								if (typed) {
									Rt.setElemSlow(out, keyOf(k), r, Ptr.nil());
									if (Rt.hasExc) return Val.EXC();
								} else if (!createDataProperty(out, k, r)) return Val.EXC();
							case Rt.B_ARR_FILTER:
								if (Rt.truthy(r)) {
									if (kept != null) kept.push(v);
									else if (!createDataProperty(out, to, v)) return Val.EXC();
									to++;
								}
							case _:
						}
					}
					if (big) k++ else ki++;
				}
				if (packedMap && Mem.getI32(Val.asPtr(out), Val.ARR_LEN) < len) Heap.arrExtendHoley(Val.asPtr(out), Std.int(len));
				if (kept != null) {
					out = typedSpeciesCreate(o, kept.length);
					if (Rt.hasExc) return Val.EXC();
					for (i in 0...kept.length) {
						Rt.setElemSlow(out, Val.ofInt(i), kept[i], Ptr.nil());
						if (Rt.hasExc) return Val.EXC();
					}
				}
				return switch bid {
					case Rt.B_ARR_SOME: Val.FALSE();
					case Rt.B_ARR_EVERY: Val.TRUE();
					case Rt.B_ARR_MAP | Rt.B_ARR_FILTER: out;
					case _: Val.UNDEF();
				}

			case Rt.B_ARR_FIND | Rt.B_ARR_FINDIDX | Rt.B_ARR_FINDLAST | Rt.B_ARR_FINDLASTIDX:
				var cb = argAt(0);
				if (!Val.isFn(cb)) return Rt.throwError("TypeError", "Array.prototype." + name + ": the callback is not a function");
				var thisArg = argAt(1);
				var fromEnd = bid == Rt.B_ARR_FINDLAST || bid == Rt.B_ARR_FINDLASTIDX;
				var wantIndex = bid == Rt.B_ARR_FINDIDX || bid == Rt.B_ARR_FINDLASTIDX;
				var ca = Mem.stack(24);
				var k = fromEnd ? len - 1 : 0.0;
				while (fromEnd ? k >= 0 : k < len) {
					var v = elemAt(o, k);
					if (v == Val.EXC()) return v;
					Mem.setI64(ca, 0, v);
					Mem.setI64(ca, 8, Val.ofNum(k));
					Mem.setI64(ca, 16, o);
					var r = Rt.callJsFn(cb, thisArg, ca, 3);
					if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
					if (Rt.truthy(r)) return wantIndex ? Val.ofNum(k) : v;
					k += fromEnd ? -1 : 1;
				}
				return wantIndex ? Val.ofInt(-1) : Val.UNDEF();

			case Rt.B_ARR_REDUCE | Rt.B_ARR_REDUCER:
				var cb = argAt(0);
				if (!Val.isFn(cb)) return Rt.throwError("TypeError", "Array.prototype." + name + ": the callback is not a function");
				var right = bid == Rt.B_ARR_REDUCER;
				var k = right ? len - 1 : 0.0;
				inline function inRange() return right ? k >= 0 : k < len;
				var acc = Val.HOLE();
				if (argc > 1) acc = argAt(1);
				else {
					while (inRange() && acc == Val.HOLE()) {
						acc = elemIfPresent(o, k);
						if (acc == Val.EXC()) return acc;
						k += right ? -1 : 1;
					}
					if (acc == Val.HOLE()) return Rt.throwError("TypeError", "Reduce of empty array with no initial value");
				}
				var ca = Mem.stack(32);
				while (inRange()) {
					var v = elemIfPresent(o, k);
					if (v == Val.EXC()) return v;
					if (v != Val.HOLE()) {
						Mem.setI64(ca, 0, acc);
						Mem.setI64(ca, 8, v);
						Mem.setI64(ca, 16, Val.ofNum(k));
						Mem.setI64(ca, 24, o);
						acc = Rt.callJsFn(cb, Val.UNDEF(), ca, 4);
						if (acc == Val.EXC() || Rt.hasExc) return Val.EXC();
					}
					k += right ? -1 : 1;
				}
				return acc;

			case Rt.B_ARR_INDEXOF | Rt.B_ARR_INCLUDES:
				var includes = bid == Rt.B_ARR_INCLUDES;
				if (len == 0) return includes ? Val.FALSE() : Val.ofInt(-1);
				var n = toIntegerOrInfinity(argAt(1));
				if (Rt.hasExc) return Val.EXC();
				if (n == Math.POSITIVE_INFINITY) return includes ? Val.FALSE() : Val.ofInt(-1);
				var k = n >= 0 ? n : Math.max(len + n, 0);
				var target = argAt(0);
				while (k < len) {
					// (includes reads every index, a hole as undefined; indexOf only what is there)
					var v = includes ? elemAt(o, k) : elemIfPresent(o, k);
					if (v == Val.EXC()) return v;
					if (includes ? Rt.sameValueZero(v, target) : v != Val.HOLE() && Rt.strictEq(v, target))
						return includes ? Val.TRUE() : Val.ofNum(k);
					k++;
				}
				return includes ? Val.FALSE() : Val.ofInt(-1);

			case Rt.B_ARR_LASTIDX:
				if (len == 0) return Val.ofInt(-1);
				var n = argc > 1 ? toIntegerOrInfinity(argAt(1)) : len - 1;
				if (Rt.hasExc) return Val.EXC();
				if (n == Math.NEGATIVE_INFINITY) return Val.ofInt(-1);
				var k = n >= 0 ? Math.min(n, len - 1) : len + n;
				var target = argAt(0);
				while (k >= 0) {
					var v = elemIfPresent(o, k);
					if (v == Val.EXC()) return v;
					if (v != Val.HOLE() && Rt.strictEq(v, target)) return Val.ofNum(k);
					k--;
				}
				return Val.ofInt(-1);

			case Rt.B_ARR_AT:
				var rel = toIntegerOrInfinity(argAt(0));
				if (Rt.hasExc) return Val.EXC();
				var k = rel >= 0 ? rel : len + rel;
				if (k < 0 || k >= len) return Val.UNDEF();
				return elemAt(o, k);

			case _:
				return Rt.throwError("Error", "ArrayRt: builtin " + bid);
		}
	}

	static function methodName(bid:Int):String {
		return switch bid {
			case Rt.B_ARR_FOREACH: "forEach";
			case Rt.B_ARR_SOME: "some";
			case Rt.B_ARR_EVERY: "every";
			case Rt.B_ARR_MAP: "map";
			case Rt.B_ARR_FILTER: "filter";
			case Rt.B_ARR_FIND: "find";
			case Rt.B_ARR_FINDIDX: "findIndex";
			case Rt.B_ARR_FINDLAST: "findLast";
			case Rt.B_ARR_FINDLASTIDX: "findLastIndex";
			case Rt.B_ARR_REDUCE: "reduce";
			case Rt.B_ARR_REDUCER: "reduceRight";
			case Rt.B_ARR_INDEXOF: "indexOf";
			case Rt.B_ARR_INCLUDES: "includes";
			case Rt.B_ARR_LASTIDX: "lastIndexOf";
			case Rt.B_ARR_AT: "at";
			case Rt.B_ARR_PUSH: "push";
			case Rt.B_ARR_POP: "pop";
			case Rt.B_ARR_SHIFT: "shift";
			case Rt.B_ARR_UNSHIFT: "unshift";
			case Rt.B_ARR_SPLICE: "splice";
			case Rt.B_ARR_REVERSE: "reverse";
			case Rt.B_ARR_FILL: "fill";
			case Rt.B_ARR_SORT: "sort";
			case _: "method";
		}
	}

	// ---- The abstract operations ----

	// an index as a property key
	static inline function keyOf(k:Float):I64 return Val.ofNum(k);

	// LengthOfArrayLike: ToLength(Get(o, "length"))
	public static function lengthOf(o:I64):Float {
		if (Val.isArr(o) && !(ProxyRt.hasAnyProxy && ProxyRt.isProxy(o))) return Mem.getI32(Val.asPtr(o), Val.ARR_LEN);
		var lv = Rt.getProp(o, Rt.sLength);
		if (Rt.hasExc) return 0;
		var n = toIntegerOrInfinity(lv);
		if (Rt.hasExc) return 0;
		return n <= 0 ? 0 : n > MAX_LENGTH ? MAX_LENGTH : n;
	}

	// ToIntegerOrInfinity
	public static function toIntegerOrInfinity(v:I64):Float {
		if (Val.isInt(v)) return Val.asInt(v);
		var n = Rt.toNum(v);
		if (Rt.hasExc || n != n) return 0;
		if (n == Math.POSITIVE_INFINITY || n == Math.NEGATIVE_INFINITY) return n;
		var t = n < 0 ? Math.fceil(n) : Math.ffloor(n);
		return t == 0 ? 0 : t;
	}

	// o[k] where HasProperty(o, k), else HOLE (EXC on an abrupt completion)
	static inline function elemIfPresent(o:I64, k:Float):I64 {
		var i = k < 2147483647.0 ? Std.int(k) : -1;
		return Val.isArr(o) && i >= 0 && Heap.arrHasOwn(Val.asPtr(o), i) ? Heap.arrGet(Val.asPtr(o), i) : elemIfPresentSlow(o, k);
	}

	static function elemIfPresentSlow(o:I64, k:Float):I64 {
		var key = keyOf(k);
		var has = Rt.hasProperty(o, key);
		if (Rt.hasExc) return Val.EXC();
		if (!has) return Val.HOLE();
		var v = Rt.getElemSlow(o, key, Ptr.nil());
		return Rt.hasExc ? Val.EXC() : v;
	}

	// Get(o, k)
	static function elemAt(o:I64, k:Float):I64 {
		if (Val.isArr(o) && k < 2147483647.0) {
			var a = Val.asPtr(o);
			if (Heap.arrHasOwn(a, Std.int(k))) return Heap.arrGet(a, Std.int(k));
		}
		var v = Rt.getElemSlow(o, keyOf(k), Ptr.nil());
		return Rt.hasExc ? Val.EXC() : v;
	}

	// IsArray: an array, or a proxy of one (a revoked proxy throws)
	public static function isArray(v:I64):Bool {
		var a = v;
		while (ProxyRt.hasAnyProxy && ProxyRt.isProxy(a)) {
			var st = ProxyRt.getState(a);
			if (st.isNull() || Heap.arrGet(st, 2) == Val.ofInt(1)) {
				Rt.throwError("TypeError", "Cannot perform 'IsArray' on a proxy that has been revoked");
				return false;
			}
			a = Heap.arrGet(st, 0);
		}
		return Val.isArr(a) && Mem.getI32(Val.asPtr(a), Val.ARR_KIND) < Val.ELEM_U8;
	}

	// TypedArraySpeciesCreate(exemplar, [len]): its SpeciesConstructor (default: its kind's constructor),
	// whose result must be a typed array at least that long
	static function typedSpeciesCreate(exemplar:I64, len:Float):I64 {
		var kind = Mem.getI32(Val.asPtr(exemplar), Val.ARR_KIND);
		var dflt = kind < Rt.typedKindCtors.length ? Rt.typedKindCtors[kind] : Val.UNDEF();
		var c = Rt.getProp(exemplar, Rt.sConstructor);
		if (Rt.hasExc) return Val.EXC();
		if (c == Val.UNDEF()) c = dflt;
		else if (!Val.isObj(c) && !Val.isArr(c) && !Val.isFn(c)) return Rt.throwError("TypeError", "object.constructor is not an object");
		else {
			var sp = Rt.getProp(c, Rt.symSpecies);
			if (Rt.hasExc) return Val.EXC();
			if (sp == Val.UNDEF() || sp == Val.NULL()) c = dflt;
			else if (!Rt.isConstructor(sp)) return Rt.throwError("TypeError", "object.constructor[Symbol.species] is not a constructor");
			else c = sp;
		}
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, Val.ofNum(len));
		var r = Vm.callNew(c, a1, 1);
		if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
		if (!isTyped(r)) return Rt.throwError("TypeError", "the species constructor did not make a typed array");
		if (Mem.getI32(Val.asPtr(r), Val.ARR_LEN) < len) return Rt.throwError("TypeError", "the species constructor made a typed array too short");
		return r;
	}

	// ArrayCreate(length)
	static function arrayCreate(len:Float):I64 {
		if (len > MAX_ARRAY_LENGTH) return Rt.throwError("RangeError", "Invalid array length");
		var a = Heap.newArr(0, len < 16 ? Std.int(len) : 16, Val.ELEM_INT, Rt.arrProto);
		if (len > 0) Heap.arrExtendHoley(a, Std.int(len));
		return Val.ofArr(a);
	}

	// ArraySpeciesCreate(original, length)
	public static function speciesCreate(original:I64, len:Float):I64 {
		if (Val.isArr(original) && plainArraySpecies(Val.asPtr(original))) return arrayCreate(len);
		var isArr = isArray(original);
		if (Rt.hasExc) return Val.EXC();
		if (!isArr) return arrayCreate(len);
		var c = Rt.getProp(original, Rt.sConstructor);
		if (Rt.hasExc) return Val.EXC();
		if (Val.isObj(c) || Val.isArr(c) || Val.isFn(c)) {
			c = Rt.getProp(c, Rt.symSpecies);
			if (Rt.hasExc) return Val.EXC();
			if (c == Val.NULL()) c = Val.UNDEF();
		}
		if (c == Val.UNDEF()) return arrayCreate(len);
		if (!Rt.isConstructor(c)) return Rt.throwError("TypeError", "object.constructor[Symbol.species] is not a constructor");
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, Val.ofNum(len));
		return Vm.callNew(c, a1, 1);
	}

	// a plain array (no own properties, inheriting Array.prototype) whose species is Array: Array.prototype's
	// constructor unchanged (checked once per prototype epoch) and Array's @@species the accessor it was made with
	static var speciesEpoch = -1;
	static var speciesCtorIntact = false;

	static function plainArraySpecies(a:Ptr):Bool {
		if (!Mem.getPtr(a, Val.ARR_PROPS).isNull() || Mem.getI64(a, Val.ARR_PROTO) != Rt.arrProto
			|| Mem.getI32(a, Val.ARR_KIND) >= Val.ELEM_U8) return false;
		if (speciesEpoch != Heap.protoEpoch) {
			speciesEpoch = Heap.protoEpoch;
			speciesCtorIntact = Rt.objGetOwnRaw(Val.asPtr(Rt.arrProto), Rt.sConstructor) == Rt.arrCtorVal;
		}
		if (!speciesCtorIntact) return false;
		var props = Mem.getPtr(Val.asPtr(Rt.arrCtorVal), Val.FN_PROPS);
		return !props.isNull() && Rt.objGetOwnRaw(props, Rt.symSpecies) == Rt.arrSpeciesPair;
	}

	// CreateDataPropertyOrThrow(o, k, v): false (with the TypeError thrown) where it cannot be made
	static inline function createDataProperty(o:I64, k:Float, v:I64):Bool {
		// (a plain array: its element made or replaced)
		return if (Val.isArr(o) && k < 2147483647.0 && !isTyped(o) && Mem.getPtr(Val.asPtr(o), Val.ARR_PROPS).isNull()) {
			var a = Val.asPtr(o);
			if (Std.int(k) == Mem.getI32(a, Val.ARR_LEN)) Heap.arrPush(a, v) else Heap.arrSet(a, Std.int(k), v);
			true;
		} else createDataPropertySlow(o, k, v);
	}

	static function createDataPropertySlow(o:I64, k:Float, v:I64):Bool {
		var key = Rt.toPropKey(keyOf(k));
		var d = new Rt.FullDesc();
		d.hasV = true; d.v = v;
		d.hasW = true; d.w = true;
		d.hasE = true; d.e = true;
		d.hasC = true; d.c = true;
		var r = Rt.defineOwnPropDesc(o, key, d);
		return r != Val.EXC() && !Rt.hasExc;
	}

	// ---- The methods that change their object, as the spec has them ----
	// For an object that is not a plain array: an array-like, a proxy, an array frozen, sealed or not
	// extensible, or with elements of other attributes (Val.ARR_FLAG_SLOW_ELEMS). Writes are Set(o, k, v, true),
	// deletes DeletePropertyOrThrow: what an array refuses is a TypeError. A plain array takes Rt's fast paths.

	// whether this array takes Rt's fast paths for push, pop, shift, unshift, splice, reverse, fill and sort
	// (not inlined: Rt.callBuiltin's frame, which every builtin call sets up, stays as it was)
	@:noInline
	public static function isFastArray(v:I64):Bool
		return Val.isArr(v) && (Mem.getI32(Val.asPtr(v), Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) == 0;

	static inline function isPlainArray(o:I64):Bool
		return Val.isArr(o) && Mem.getI32(Val.asPtr(o), Val.ARR_KIND) < Val.ELEM_U8;

	static function keyText(k:Float):String
		return k == Math.ffloor(k) && Math.abs(k) < 1e21 ? Std.string(haxe.Int64.fromFloat(k)) : Std.string(k);

	// Set(o, k, v, true)
	static function setAt(o:I64, k:Float, v:I64):Bool {
		if (isPlainArray(o) && k < 2147483647.0) {
			var a = Val.asPtr(o);
			var i = Std.int(k);
			var ok = (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_SLOW_ELEMS) != 0 ? Rt.arraySetIndex(a, i, v) : { Heap.arrSet(a, i, v); true; };
			if (Rt.hasExc) return false;
			if (!ok) {
				Rt.throwError("TypeError", "Cannot assign to read only property '" + i + "' of object '[object Array]'");
				return false;
			}
			return true;
		}
		Rt.setElemSlow(o, keyOf(k), v, Ptr.nil());
		return !Rt.hasExc;
	}

	// DeletePropertyOrThrow(o, k)
	static function deleteAt(o:I64, k:Float):Bool {
		var r = Rt.delElem(o, keyOf(k));
		if (r == Val.EXC() || Rt.hasExc) return false;
		if (r == Val.FALSE()) {
			Rt.throwError("TypeError", "Cannot delete property '" + keyText(k) + "' of [object Array]");
			return false;
		}
		return true;
	}

	// Set(o, "length", n, true)
	static function putLength(o:I64, n:Float):Bool {
		if (isPlainArray(o)) {
			var a = Val.asPtr(o);
			if (n > 2147483647.0) {
				Rt.throwError("RangeError", "Invalid array length");
				return false;
			}
			if (!Rt.arraySetLength(a, Std.int(n))) {
				Rt.throwError("TypeError", (Mem.getI32(a, Val.ARR_FLAGS) & Val.ARR_FLAG_LEN_RO) != 0
					? "Cannot assign to read only property 'length' of object '[object Array]'"
					: "Cannot delete property '" + Mem.getI32(a, Val.ARR_LEN) + "' of [object Array]");
				return false;
			}
			return true;
		}
		Rt.setProp(o, Rt.sLength, Val.ofNum(n));
		return !Rt.hasExc;
	}

	// HasProperty(o, k)
	static inline function hasAt(o:I64, k:Float):Bool return Rt.hasProperty(o, keyOf(k));

	// the relative index of an argument (start, end): clamped to [0, len]
	static function relativeIndex(v:I64, len:Float, dflt:Float):Float {
		if (v == Val.UNDEF()) return dflt;
		var r = toIntegerOrInfinity(v);
		if (Rt.hasExc) return 0;
		return r < 0 ? (len + r < 0 ? 0 : len + r) : (r > len ? len : r);
	}

	// moves len - from elements of o from index from to index to, an absent one deleted there (shift, unshift and
	// splice's move), upwards or downwards so that nothing is read after it was written
	static function moveElems(o:I64, from:Float, to:Float, count:Float):Bool {
		if (to < from) {
			var k = 0.0;
			while (k < count) {
				if (!moveOne(o, from + k, to + k)) return false;
				k++;
			}
		} else {
			var k = count - 1;
			while (k >= 0) {
				if (!moveOne(o, from + k, to + k)) return false;
				k--;
			}
		}
		return true;
	}

	static function moveOne(o:I64, from:Float, to:Float):Bool {
		var has = hasAt(o, from);
		if (Rt.hasExc) return false;
		if (has) {
			var v = elemAt(o, from);
			if (v == Val.EXC()) return false;
			return setAt(o, to, v);
		}
		return deleteAt(o, to);
	}

	public static function mutate(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		if (self == Val.UNDEF() || self == Val.NULL())
			return Rt.throwError("TypeError", "Array.prototype." + methodName(bid) + " called on null or undefined");
		var o = self;
		var len = lengthOf(o);
		if (Rt.hasExc) return Val.EXC();
		switch bid {
			case Rt.B_ARR_PUSH:
				if (len + argc > MAX_LENGTH) return Rt.throwError("TypeError", "Pushing " + argc + " elements on an array-like of length " + len + " is disallowed");
				for (i in 0...argc) {
					if (!setAt(o, len, argAt(i))) return Val.EXC();
					len++;
				}
				return putLength(o, len) ? Val.ofNum(len) : Val.EXC();
			case Rt.B_ARR_POP:
				if (len == 0) return putLength(o, 0) ? Val.UNDEF() : Val.EXC();
				var v = elemAt(o, len - 1);
				if (v == Val.EXC() || !deleteAt(o, len - 1) || !putLength(o, len - 1)) return Val.EXC();
				return v;
			case Rt.B_ARR_SHIFT:
				if (len == 0) return putLength(o, 0) ? Val.UNDEF() : Val.EXC();
				var first = elemAt(o, 0);
				if (first == Val.EXC() || !moveElems(o, 1, 0, len - 1) || !deleteAt(o, len - 1) || !putLength(o, len - 1)) return Val.EXC();
				return first;
			case Rt.B_ARR_UNSHIFT:
				if (argc > 0) {
					if (len + argc > MAX_LENGTH) return Rt.throwError("TypeError", "Invalid array length");
					if (!moveElems(o, 0, argc, len)) return Val.EXC();
					for (j in 0...argc) if (!setAt(o, j, argAt(j))) return Val.EXC();
				}
				return putLength(o, len + argc) ? Val.ofNum(len + argc) : Val.EXC();
			case Rt.B_ARR_SPLICE:
				var start = relativeIndex(argAt(0), len, 0);
				if (Rt.hasExc) return Val.EXC();
				var items = argc > 2 ? argc - 2 : 0;
				var dc = 0.0;
				if (argc == 1) dc = len - start;
				else if (argc > 1) {
					dc = toIntegerOrInfinity(argAt(1));
					if (Rt.hasExc) return Val.EXC();
					dc = dc < 0 ? 0 : (dc > len - start ? len - start : dc);
				}
				if (len + items - dc > MAX_LENGTH) return Rt.throwError("TypeError", "Invalid array length");
				var removed = speciesCreate(o, dc);
				if (removed == Val.EXC() || Rt.hasExc) return Val.EXC();
				var k = 0.0;
				while (k < dc) {
					var v = elemIfPresentSlow(o, start + k);
					if (v == Val.EXC()) return v;
					if (v != Val.HOLE() && !createDataProperty(removed, k, v)) return Val.EXC();
					k++;
				}
				Rt.setProp(removed, Rt.sLength, Val.ofNum(dc));
				if (Rt.hasExc) return Val.EXC();
				if (items < dc) {
					if (!moveElems(o, start + dc, start + items, len - start - dc)) return Val.EXC();
					var d = len;
					while (d > len - dc + items) {
						if (!deleteAt(o, d - 1)) return Val.EXC();
						d--;
					}
				} else if (items > dc) {
					if (!moveElems(o, start + dc, start + items, len - start - dc)) return Val.EXC();
				}
				for (i in 0...items) if (!setAt(o, start + i, argAt(i + 2))) return Val.EXC();
				return putLength(o, len - dc + items) ? removed : Val.EXC();
			case Rt.B_ARR_REVERSE:
				var lower = 0.0;
				var middle = Math.ffloor(len / 2);
				while (lower != middle) {
					var upper = len - lower - 1;
					var lowerExists = hasAt(o, lower);
					if (Rt.hasExc) return Val.EXC();
					var lowerVal = lowerExists ? elemAt(o, lower) : Val.UNDEF();
					if (lowerVal == Val.EXC()) return lowerVal;
					var upperExists = hasAt(o, upper);
					if (Rt.hasExc) return Val.EXC();
					var upperVal = upperExists ? elemAt(o, upper) : Val.UNDEF();
					if (upperVal == Val.EXC()) return upperVal;
					if (upperExists) { if (!setAt(o, lower, upperVal)) return Val.EXC(); }
					else if (lowerExists && !deleteAt(o, lower)) return Val.EXC();
					if (lowerExists) { if (!setAt(o, upper, lowerVal)) return Val.EXC(); }
					else if (upperExists && !deleteAt(o, upper)) return Val.EXC();
					lower++;
				}
				return o;
			case Rt.B_ARR_FILL:
				var v = argAt(0);
				var k = relativeIndex(argAt(1), len, 0);
				if (Rt.hasExc) return Val.EXC();
				var end = relativeIndex(argAt(2), len, len);
				if (Rt.hasExc) return Val.EXC();
				while (k < end) {
					if (!setAt(o, k, v)) return Val.EXC();
					k++;
				}
				return o;
			case Rt.B_ARR_SORT:
				// (SortIndexedProperties skipping holes: undefined after the rest, the holes deleted at the end)
				var cmp = argAt(0);
				if (cmp != Val.UNDEF() && !Val.isFn(cmp)) return Rt.throwError("TypeError", "The comparison function must be either a function or undefined");
				var vals:Array<I64> = [];
				var undefs = 0;
				var k = 0.0;
				while (k < len) {
					var v = elemIfPresentSlow(o, k);
					if (v == Val.EXC()) return v;
					if (v == Val.UNDEF()) undefs++;
					else if (v != Val.HOLE()) vals.push(v);
					k++;
				}
				var m = vals.length;
				var buf = hxmc.unsafe.LibC.malloc(((m > 0 ? m : 1) * 8 : I64));
				var tmp = hxmc.unsafe.LibC.malloc(((m > 0 ? m : 1) * 8 : I64));
				for (i in 0...m) Mem.setI64(buf, i * 8, vals[i]);
				var ok = Rt.mergeSort(buf, tmp, 0, m, cmp);
				for (i in 0...m) vals[i] = Mem.getI64(buf, i * 8);
				hxmc.unsafe.LibC.free(tmp);
				hxmc.unsafe.LibC.free(buf);
				if (!ok || Rt.hasExc) return Val.EXC();
				var j = 0.0;
				for (v in vals) { if (!setAt(o, j, v)) return Val.EXC(); j++; }
				for (_ in 0...undefs) { if (!setAt(o, j, Val.UNDEF())) return Val.EXC(); j++; }
				while (j < len) { if (!deleteAt(o, j)) return Val.EXC(); j++; }
				return o;
			case _:
				return Val.UNDEF();
		}
	}
}
