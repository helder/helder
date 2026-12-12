package helder.js;

import helder.js.Values;
import helder.js.Shapes;
import helder.js.Symbols.JsSymbol;

// The JavaScript object model: property access through prototype chains,
// calls and construction, classes, and conversions. Built-in objects are set
// up in Builtins. Host Haxe arrays are argument lists; JS arrays are JsArrays.
class Lib {
	public static var hole:Dynamic = new Hole();
	// (an own property lookup that found nothing)
	static var absent:Dynamic = new Hole();
	// (Lib.iterate: the iterator is done)
	public static var finished:Dynamic = new Hole();
	public static inline function undef():Dynamic return Seed.undefinedValue;

	// (by reference: undefined, the hole, absent and finished are objects of
	// their own, so this is what == with one of them means, without Dynamic's comparison)
	public static inline function same(a:Dynamic, b:Dynamic):Bool return (cast a : Hole) == (cast b : Hole);

	public static function error(name:String, message:String):Dynamic throw Builtins.makeError(name, message);

	public static function isObject(v:Dynamic):Bool return Std.isOfType(v, JsObject);

	public static function isCallable(v:Dynamic):Bool return Std.isOfType(v, JsFunction);

	public static function isConstructor(v:Dynamic):Bool {
		if (!Std.isOfType(v, JsFunction)) return false;
		var f:JsFunction = cast v;
		return f.kind != JsFunction.METHOD;
	}

	// (a boxed Int is a Float to Std.isOfType)
	public static function isNumber(v:Dynamic):Bool return Kind.number(v);

	public static function arg(args:Array<Dynamic>, i:Int):Dynamic return i < args.length ? args[i] : undef();

	// (the least integers as keys, one string each: it keeps its hash)
	static inline var INTS = 1024;
	static final intKeys = new haxe.ds.Vector<Null<String>>(INTS);

	public static inline function intKey(i:Int):String
		return i >= 0 && i < INTS ? (intKeys[i] ?? (intKeys[i] = Std.string(i))) : Std.string(i);

	public static function key(v:Dynamic):String {
		if (Kind.string(v)) return v;
		if (Kind.number(v)) {
			var n = Kind.float(v), i = Std.int(n);
			return i == n && i >= 0 && i < INTS ? intKeys[i] ?? (intKeys[i] = Std.string(i)) : Seed.numberText(n);
		}
		if (Std.isOfType(v, JsSymbol)) return (v : JsSymbol).key;
		if (isObject(v)) {
			v = toPrimitive(v, "string");
			if (Std.isOfType(v, JsSymbol)) return (v : JsSymbol).key;
		}
		return Seed.text(v);
	}

	// (an array index is a canonical integer below 2^32 - 1: digits, no leading zero)
	public static function index(k:String):Float {
		var n = k.length;
		if (n == 0 || n > 10) return -1;
		var c = StringTools.fastCodeAt(k, 0);
		if (c < 48 || c > 57 || c == 48 && n > 1) return -1;
		var v = 0.0;
		for (i in 0...n) {
			c = StringTools.fastCodeAt(k, i);
			if (c < 48 || c > 57) return -1;
			v = v * 10 + (c - 48);
		}
		return v < 4294967295.0 ? v : -1;
	}

	// (an integral number usable as an array index, else -1)
	static inline function numericIndex(k:Dynamic):Float {
		var n:Float = k;
		return n >= 0 && n < 4294967295.0 && Math.ffloor(n) == n ? n : -1;
	}

	public static function describe(v:Dynamic):String {
		if (same(v, undef())) return "undefined";
		if (v == null) return "null";
		if (Std.isOfType(v, String)) return '"' + v + '"';
		if (Std.isOfType(v, JsFunction)) return (v : JsFunction).name == "" ? "function" : (v : JsFunction).name;
		if (isObject(v)) return "#<" + className(v) + ">";
		return Seed.text(v);
	}

	static function className(o:JsObject):String {
		var c = getKey(o, "constructor", o);
		return Std.isOfType(c, JsFunction) && (c : JsFunction).name != "" ? (c : JsFunction).name : "Object";
	}

	static function protoOf(v:Dynamic):JsObject {
		if (isObject(v)) return (v : JsObject).proto;
		if (Std.isOfType(v, String)) return Builtins.StringProto;
		if (Std.isOfType(v, Bool)) return Builtins.BooleanProto;
		if (Std.isOfType(v, JsSymbol)) return Builtins.SymbolProto;
		if (isNumber(v)) return Builtins.NumberProto;
		return Seed.isBigInt(v) ? Seed.bigIntProto : null;
	}

	// (hooks set by helder.js.eval.Run when the interpreter is linked: keeps eval tree-shakeable)
	public static var runCode:(JsFunction, Dynamic, Array<Dynamic>, Dynamic) -> Dynamic = null;
	public static var runCodeFixed:(JsFunction, Dynamic, Int, Dynamic, Dynamic, Dynamic) -> Dynamic = null;
	public static var runCodeFixed4:(JsFunction, Dynamic, Dynamic, Dynamic, Dynamic, Dynamic) -> Dynamic = null;

	public static var sloppy:JsFunction->Bool = _ -> false;

	public static function protoFrom(newTarget:Dynamic, fallback:JsObject):JsObject {
		if (!isObject(newTarget)) return fallback;
		var obj:JsObject = cast newTarget;
		if (obj.bits & JsObject.PROXY == 0) {
			var s = obj.shape;
			if (s.keys.length > 0 && s.keys[0] == "prototype" && s.attrs[0] & Attr.ACCESSOR == 0) {
				var p = obj.s0;
				return isObject(p) ? p : fallback;
			}
			var i = s.slotOf("prototype");
			if (i >= 0 && s.attrs[i] & Attr.ACCESSOR == 0) {
				var p = obj.getSlot(i);
				return isObject(p) ? p : fallback;
			}
		}
		var p = getKey(newTarget, "prototype", newTarget);
		return isObject(p) ? p : fallback;
	}

	// Properties.
	public static function get(o:Dynamic, k:Dynamic):Dynamic {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot read properties of " + Seed.text(o) + " (reading '" + key(k) + "')");
		if (isNumber(k) && isObject(o)) {
			var obj:JsObject = o;
			if (obj.form == Form.ARRAY) {
				var a:JsArray = cast o;
				var i = numericIndex(k);
				if (a.nums != null) {
					if (i >= 0 && i < a.nums.length) return a.nums[Std.int(i)];
				}
				else if (i >= 0 && i < a.items.length) {
					var v = a.items[Std.int(i)];
					if (!same(v, hole)) return v;
				}
			}
			else if (obj.form == Form.TYPED) return TypedArrays.elementGet(cast o, numericIndex(k));
			else if (obj.form == Form.INDEXED) {
				var i = numericIndex(k);
				if (i >= 0 && i < Indexed.length(obj) && i == Std.int(i)) return Indexed.item(obj, Std.int(i));
			}
		}
		return getKey(o, key(k), o);
	}

	// o.name, a name the compiler knows is one (never a symbol or a number)
	public static function getNamed(o:Dynamic, name:String):Dynamic {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot read properties of " + Seed.text(o) + " (reading '" + name + "')");
		return getKey(o, name, o);
	}

	public static function getKey(o:Dynamic, name:String, receiver:Dynamic):Dynamic {
		var obj:JsObject;
		if (isObject(o)) obj = o;
		else if (Std.isOfType(o, String)) {
			var s:String = o;
			if (name == "length") return s.length;
			var i = index(name);
			if (i >= 0 && i < s.length) return s.charAt(Std.int(i));
			obj = Builtins.StringProto;
		}
		else if (Std.isOfType(o, Seed.Undefined)) receiver = obj = (o : Seed.Undefined).like;
		else obj = protoOf(o);
		while (obj != null) {
			if (obj.bits & JsObject.PROXY != 0) return Exotics.read(obj, name, receiver);
			var v = ownGet(obj, name, receiver);
			if (!same(v, absent)) return v;
			obj = obj.proto;
		}
		return undef();
	}

	static function ownGet(obj:JsObject, name:String, receiver:Dynamic):Dynamic {
		// (a property of its shape: never an element, an array's length, a function's own until written)
		var s = obj.shape.slotOf(name);
		if (s >= 0) {
			var v = obj.getSlot(s);
			if (obj.shape.attrs[s] & Attr.ACCESSOR == 0) return v;
			var acc:Accessor = v;
			return acc.getter == null ? undef() : call0(acc.getter, receiver);
		}
		if (obj.layout != null) {
			var i = obj.layout.index.get(name);
			if (i != null) return obj.layout.get(obj, i);
		}
		switch (obj.form) {
			case Form.ARRAY:
				var a:JsArray = cast obj;
				if (name == "length") return a.length;
				var i = index(name);
				if (a.nums != null) {
					if (i >= 0 && i < a.nums.length) return a.nums[Std.int(i)];
				}
				else if (i >= 0 && i < a.items.length) {
					var v = a.items[Std.int(i)];
					return same(v, hole) ? absent : v;
				}
			case Form.TYPED:
				var i = TypedArrays.elementKey(name);
				if (i > -2) return TypedArrays.elementGet(cast obj, i);
			case Form.FUNCTION:
				return functionOwn(cast obj, name);
			case Form.INDEXED:
				var i = index(name);
				if (i >= 0) return i < Indexed.length(obj) ? Indexed.item(obj, Std.int(i)) : absent;
				return Indexed.named(obj, name) ?? absent;
			case _:
		}
		return absent;
	}

	// (a function's name, length and lazily created prototype)
	static function functionOwn(f:JsFunction, name:String):Dynamic {
		if (f.deletedSpecial != null && f.deletedSpecial.exists(name)) return absent;
		return switch (name) {
			case "name": f.name;
			case "length": f.rest ? f.arity - 1 : f.arity;
			case "caller" | "arguments" if (f.code != null && f.kind == JsFunction.PLAIN && sloppy(f)): null;
			case "prototype" if (f.kind == JsFunction.PLAIN && (f.native == null || f.code != null)):
				var p = new JsObject(Builtins.ObjectProto);
				p.setOwn("constructor", f, Attr.HIDDEN);
				f.setOwn("prototype", p, Attr.HIDDEN | Attr.LOCKED);
				p;
			case _: absent;
		};
	}

	public static function hasOwnKey(o:Dynamic, name:String):Bool {
		if (Std.isOfType(o, String)) {
			var s:String = o;
			var i = index(name);
			return name == "length" || i >= 0 && i < s.length;
		}
		if (!isObject(o)) return false;
		var obj:JsObject = o;
		if (obj.bits & JsObject.PROXY != 0) return !same(Exotics.own(obj, name), undef());
		if (obj.form == Form.ARRAY) {
			var a:JsArray = cast obj;
			if (name == "length") return true;
			var i = index(name);
			if (a.nums != null) {
				if (i >= 0 && i < a.nums.length) return true;
			}
			else if (i >= 0 && i < a.items.length && !same(a.items[Std.int(i)], hole)) return true;
		}
		else if (obj.form == Form.TYPED) {
			var i = TypedArrays.elementKey(name);
			if (i > -2) return i >= 0 && i < (cast obj : TypedArrays.JsTypedArray).length();
		}
		else if (obj.form == Form.INDEXED) {
			var i = index(name);
			if (i >= 0) return i < Indexed.length(obj);
			return obj.hasOwn(name) || Indexed.named(obj, name) != null;
		}
		if (obj.hasOwn(name)) return true;
		if (obj.form == Form.FUNCTION) return functionOwn(cast obj, name) != absent;
		return false;
	}

	// The `in` operator.
	public static function has(o:Dynamic, k:Dynamic):Bool {
		if (!isObject(o)) return error("TypeError", "Cannot use 'in' operator to search for '" + key(k) + "' in " + Seed.text(o));
		var name = key(k);
		var obj:JsObject = o;
		while (obj != null) {
			if (obj.bits & JsObject.PROXY != 0) return Exotics.contains(obj, name);
			if (hasOwnKey(obj, name)) return true;
			if (obj.form == Form.TYPED && TypedArrays.elementKey(name) > -2) return false;
			obj = obj.proto;
		}
		return false;
	}

	public static function put(o:Dynamic, k:Dynamic, v:Dynamic):Dynamic {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot set properties of " + Seed.text(o) + " (setting '" + key(k) + "')");
		if (isNumber(k) && isObject(o)) {
			var obj:JsObject = o;
			if (obj.form == Form.ARRAY) {
				var a:JsArray = cast o;
				var i = numericIndex(k);
				if (a.nums != null && isNumber(v)) {
					if (i >= 0 && i < a.nums.length) {
						a.nums[Std.int(i)] = v;
						return v;
					}
				}
				else if (i >= 0 && i < a.items.length && !same(a.items[Std.int(i)], hole)) {
					a.items[Std.int(i)] = v;
					return v;
				}
			}
			else if (obj.form == Form.TYPED) {
				TypedArrays.elementSet(cast o, numericIndex(k), v);
				return v;
			}
		}
		setKey(o, key(k), v, o, true);
		return v;
	}

	// o.name = v, a name the compiler knows is one
	public static function putNamed(o:Dynamic, name:String, v:Dynamic):Dynamic {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot set properties of " + Seed.text(o) + " (setting '" + name + "')");
		setKey(o, name, v, o);
		return v;
	}

	// (keyed: by a computed name, Shapes.KEYED; strict: a refused write
	// throws, else it is false: Reflect.set's, a proxy's target's)
	static function setKey(o:Dynamic, name:String, v:Dynamic, receiver:Dynamic, keyed = false, strict = true):Bool {
		if (!isObject(o)) {
			// (a primitive: only an inherited setter can accept the write)
			var acc = findAccessor(protoOf(o), name);
			if (acc != null && acc.setter != null) {
				call(acc.setter, receiver, [v]);
				return true;
			}
			return refuse(strict, "Cannot create property '" + name + "' on " + Seed.typeOf(o) + " '" + Seed.text(o) + "'");
		}
		var obj:JsObject = o;
		if (obj.bits & JsObject.PROXY != 0) return Exotics.write(obj, name, v, receiver) || refuse(strict, null, () -> Exotics.fail("set", name));
		if (obj.form == Form.ARRAY) {
			var a:JsArray = cast obj;
			if (name == "length") {
				if (!a.lengthWritable) return refuse(strict, readOnlyText(name, obj));
				if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
				var length = arrayLength(v);
				if (!a.lengthWritable) return refuse(strict, readOnlyText(name, obj));
				return resizeArray(a, length) || refuse(strict, "Cannot truncate array with a non-configurable element");
			}
			var i = index(name);
			if (i >= 0 && !obj.hasOwn(name)) {
				if (hasOwnKey(obj, name)) {
					if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
					setIndex(a, i, v);
					return true;
				}
				if (inherited(obj.proto, name) == null && same(receiver, obj)) {
					if (i >= a.length && !a.lengthWritable) return refuse(strict, readOnlyText("length", obj));
					if (!obj.extensible) return refuse(strict, "Cannot add property " + name + ", object is not extensible");
					setIndex(a, i, v);
					return true;
				}
			}
		}
		else if (obj.form == Form.TYPED) {
			var i = TypedArrays.elementKey(name);
			if (i > -2) {
				if (same(receiver, obj)) TypedArrays.elementSet(cast obj, i, v);
				else if (i >= 0 && i < (cast obj : TypedArrays.JsTypedArray).length()) return setOn(receiver, name, v, strict);
				return true;
			}
		}
		else if (obj.form == Form.INDEXED) {
			var i = index(name);
			if (i >= 0) return Indexed.put(obj, Std.int(i), v) || refuse(strict, "Index property setter is not supported");
			if (!obj.hasOwn(name) && Indexed.named(obj, name) != null) return refuse(strict, readOnlyText(name, obj));
		}
		var slot = obj.shape.slotOf(name);
		if (slot >= 0) {
			var a = obj.shape.attrs[slot];
			if (a & Attr.ACCESSOR != 0) {
				var acc:Accessor = obj.getSlot(slot);
				if (acc.setter == null) return refuse(strict, readOnlyText(name, obj));
				call(acc.setter, receiver, [v]);
				return true;
			}
			if (a & (Attr.READONLY | Attr.FROZEN) != 0) return refuse(strict, readOnlyText(name, obj));
			if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
			if (obj.locked) Seed.diverge("changeable", obj, "a typed class's prototype (" + name + ")");
			if (obj == Builtins.ArrayProto) Builtins.arrayProtoChanged(name);
			if (obj.form == Form.ARGUMENTS) obj.writeOwn(name, v) else obj.setSlot(slot, v);
			return true;
		}
		if (obj.layout != null && obj.layout.index.exists(name)) {
			if (obj.attr(name) & (Attr.READONLY | Attr.FROZEN) != 0) return refuse(strict, readOnlyText(name, obj));
			if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
			obj.writeOwn(name, v);
			return true;
		}
		if (obj.form == Form.FUNCTION && functionOwn(cast obj, name) != absent) {
			if (name != "prototype") return refuse(strict, readOnlyText(name, obj));
			// functionOwn just installed the lazy prototype. Update that slot.
			if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
			obj.writeOwn(name, v);
			return true;
		}
		// (a proxy above it before any object that has the property: the proxy's [[Set]])
		if (Exotics.made || TypedArrays.elementKey != null) {
			var p = obj.proto;
			while (p != null && p.bits & JsObject.PROXY == 0 && p.form != Form.TYPED && !p.hasOwn(name)) p = p.proto;
			// (a typed array above it: a number as text is its element's, never added below it)
			if (p != null && p.form == Form.TYPED && TypedArrays.elementKey(name) > -2) return setKey(p, name, v, receiver, keyed, strict);
			if (p != null && p.bits & JsObject.PROXY != 0) return Exotics.write(p, name, v, receiver) || refuse(strict, null, () -> Exotics.fail("set", name));
		}
		var found = inherited(obj.proto, name);
		if (found != null) {
			if (Std.isOfType(found, Accessor)) {
				var acc:Accessor = found;
				if (acc.setter == null) return refuse(strict, readOnlyText(name, obj));
				call(acc.setter, receiver, [v]);
				return true;
			}
			return refuse(strict, readOnlyText(name, obj));
		}
		if (!same(receiver, obj)) return setOn(receiver, name, v, strict);
		if (!obj.extensible) return refuse(strict, "Cannot add property " + name + ", object is not extensible");
		if (keyed && !obj.locked && !Std.isOfType(obj, JsArray)) obj.add(name, v, Std.isOfType(v, Accessor) ? Attr.ACCESSOR : 0, Shapes.KEYED, true);
		else obj.setOwn(name, v);
		return true;
	}

	// (a data write for another receiver than the object written through,
	// OrdinarySetWithOwnDescriptor's: its own property's value, or a new one)
	static function setOn(receiver:Dynamic, name:String, v:Dynamic, strict:Bool):Bool {
		if (!isObject(receiver)) return refuse(strict, "Cannot create property '" + name + "' on " + Seed.typeOf(receiver) + " '" + Seed.text(receiver) + "'");
		var r:JsObject = receiver;
		var current = Objects.descriptor(r, name);
		var d = new JsObject(Builtins.ObjectProto);
		d.setOwn("value", v);
		if (!same(current, undef())) {
			if (has(current, "get") || has(current, "set") || !Seed.truth(get(current, "writable"))) return refuse(strict, readOnlyText(name, r));
		}
		else {
			d.setOwn("writable", true);
			d.setOwn("enumerable", true);
			d.setOwn("configurable", true);
		}
		return Objects.defineResult(r, name, d) || refuse(strict, "Cannot redefine property: " + Symbols.functionName(name));
	}

	// (a refused write: thrown where strict, else false; text made only when thrown)
	static function refuse(strict:Bool, text:Null<String>, ?thrown:() -> Dynamic):Bool {
		if (!strict) return false;
		if (thrown != null) thrown();
		error("TypeError", text);
		return false;
	}

	// [[Set]] as Reflect.set and a proxy's target take it: whether it was done
	public static function setResult(o:Dynamic, name:String, v:Dynamic, receiver:Dynamic):Bool return setKey(o, name, v, receiver, false, false);

	static function readOnlyText(name:String, obj:JsObject):String return "Cannot assign to read only property '" + name + "' of " + (obj.form == Form.FUNCTION ? "function" : "object") + " '" + describe(obj) + "'";

	// (an inherited accessor or read-only data property that governs a write; null when a plain write may proceed)
	public static function inherited(obj:JsObject, name:String):Dynamic {
		while (obj != null) {
			var slot = obj.shape.slotOf(name);
			if (slot >= 0) {
				var a = obj.shape.attrs[slot];
				if (a & Attr.ACCESSOR != 0) return obj.getSlot(slot);
				return a & Attr.READONLY != 0 ? obj.getSlot(slot) : null;
			}
			if (obj.layout != null) {
				var i = obj.layout.index.get(name);
				if (i != null) return obj.attr(name) & Attr.READONLY != 0 ? obj.layout.get(obj, i) : null;
			}
			obj = obj.proto;
		}
		return null;
	}

	static function findAccessor(obj:JsObject, name:String):Accessor {
		while (obj != null) {
			if (obj.hasOwn(name)) {
				var v = obj.getOwn(name);
				return Std.isOfType(v, Accessor) ? v : null;
			}
			obj = obj.proto;
		}
		return null;
	}

	public static function setIndex(a:JsArray, i:Float, v:Dynamic):Void {
		if (a.nums != null && isNumber(v) && i <= a.nums.length) {
			if (i == a.nums.length) {
				a.nums.push(v);
				a.length = a.nums.length;
			}
			else a.nums[Std.int(i)] = v;
			return;
		}
		var n = a.items.length;
		if (i < n) {
			a.items[Std.int(i)] = v;
		}
		// (holes up to 1024 past the end rather than properties: an array filled from its last element down, a big
		// number's digits, stays one of elements)
		else if (i < n * 2 + 1024 && i < 16777216) {
			// (an element kept as a property before: only with properties beyond the elements)
			if (a.shape.size() > 0) {
				var name = Seed.numberText(i);
				if (a.hasOwn(name)) a.removeOwn(name);
			}
			while (a.items.length < i) a.items.push(hole);
			a.items.push(v);
		}
		else a.setOwn(Seed.numberText(i), v);
		if (i >= a.length) a.length = i + 1;
	}

	public static function arrayLength(v:Dynamic):Float {
		var len = toUint32(v);
		if (len != Seed.numeric(v)) return error("RangeError", "Invalid array length");
		return len;
	}

	public static function setLength(a:JsArray, v:Dynamic):Void putNamed(a, "length", v);

	public static function resizeArray(a:JsArray, len:Float):Bool {
		var end = len;
		var names = len < a.length ? a.names : null;
		if (names != null) {
			for (n in names) {
				var i = index(n);
				if (i >= end && a.attr(n) & Attr.LOCKED != 0) end = i + 1;
			}
			for (n in names.copy()) if (index(n) >= end) a.removeOwn(n);
		}
		// Growing past the dense numbers materializes the generic storage.
		if (a.nums != null && end <= a.nums.length) a.nums.resize(Std.int(end));
		else if (end < a.items.length) a.items.resize(Std.int(end));
		a.length = end;
		return end == len;
	}

	public static function remove(o:Dynamic, k:Dynamic):Bool {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot convert undefined or null to object");
		if (!isObject(o)) return true;
		return removeKey(o, key(k), true);
	}

	// [[Delete]] as Reflect.deleteProperty and a proxy's target take it: whether it was done
	public static function removeResult(o:JsObject, name:String):Bool return removeKey(o, name, false);

	static function removeKey(obj:JsObject, name:String, strict:Bool):Bool {
		if (obj.bits & JsObject.PROXY != 0) return Exotics.remove(obj, name) || refuse(strict, null, () -> Exotics.fail("deleteProperty", name));
		if (obj.form == Form.ARRAY) {
			var a:JsArray = cast obj;
			var i = index(name);
			if (i >= 0 && i < a.items.length && !same(a.items[Std.int(i)], hole)) {
				a.items[Std.int(i)] = hole;
				return true;
			}
			if (name == "length") return refuse(strict, "Cannot delete property 'length' of [object Array]");
		}
		else if (obj.form == Form.TYPED) {
			var i = TypedArrays.elementKey(name);
			if (i >= 0 && i < (cast obj : TypedArrays.JsTypedArray).length()) return refuse(strict, "Cannot delete property '" + name + "' of " + describe(obj));
			if (i > -2) return true;
		}
		else if (obj.form == Form.INDEXED && !obj.hasOwn(name) && hasOwnKey(obj, name)) return refuse(strict, "Cannot delete property '" + name + "' of " + describe(obj));
		if (obj.attr(name) & Attr.LOCKED != 0) return refuse(strict, "Cannot delete property '" + name + "' of " + describe(obj));
		if (obj.form == Form.FUNCTION && (name == "name" || name == "length")) {
			var f:JsFunction = cast obj;
			if (f.deletedSpecial == null) f.deletedSpecial = [];
			f.deletedSpecial.set(name, true);
		}
		obj.removeOwn(name);
		return true;
	}

	// Own string keys: integer indices ascending, then others in insertion order.
	public static function ownKeys(o:Dynamic, enumerableOnly:Bool):Array<String> {
		if (o == null || same(o, undef())) return error("TypeError", "Cannot convert undefined or null to object");
		if (Std.isOfType(o, String)) {
			var s:String = o;
			return [for (i in 0...s.length) Std.string(i)];
		}
		if (!isObject(o)) return [];
		var obj:JsObject = o;
		if (obj.bits & JsObject.PROXY != 0) return [
			for (k in Exotics.keys(obj))
				if (!Symbols.isSymbolKey(k) && (!enumerableOnly || enumerableOwn(obj, k))) k
		];
		var out:Array<String> = [];
		if (obj.form == Form.ARRAY) {
			var a:JsArray = cast obj;
			if (a.nums != null) for (i in 0...a.nums.length) out.push(Std.string(i));
			else for (i in 0...a.items.length) if (!same(a.items[i], hole)) out.push(Std.string(i));
		}
		else if (obj.form == Form.TYPED) for (i in 0...(cast obj : TypedArrays.JsTypedArray).length()) out.push(Std.string(i));
		else if (obj.form == Form.INDEXED) {
			for (i in 0...Indexed.length(obj)) out.push(Std.string(i));
			if (!enumerableOnly) out = out.concat(Indexed.names(obj));
		}
		var own = obj.ownNames();
		if (own == null) return out;
		var numeric:Array<String> = [];
		var other:Array<String> = [];
		for (n in own) {
			if (enumerableOnly && obj.attr(n) & Attr.HIDDEN != 0) continue;
			if (Symbols.isSymbolKey(n)) continue;
			if (index(n) >= 0) numeric.push(n); else other.push(n);
		}
		if (numeric.length > 0) {
			numeric = out.concat(numeric);
			numeric.sort((x, y) -> {
				var a = index(x), b = index(y);
				return a < b ? -1 : a > b ? 1 : 0;});
			out = numeric;
		}
		return out.concat(other);
	}

	public static function keys(o:Dynamic):Array<String> return ownKeys(o, true);

	public static function defineOwn(o:JsObject, name:String, v:Dynamic, attribute:Int = 0):Void {
		if (Std.isOfType(o, JsArray)) {
			var i = index(name);
			if (i >= 0 && attribute == 0) {
				setIndex(cast o, i, v);
				return;
			}
		}
		o.setOwn(name, v, attribute);
	}

	// Calls and construction.
	// (the arguments after `lead` slots the caller fills: one array, sized once)
	static function positional(f:JsFunction, args:Array<Dynamic>, lead:Int):Array<Dynamic> {
		var fixed = f.rest ? f.arity - 1 : f.arity;
		var passed:Array<Dynamic> = [];
		passed.resize(lead + fixed + (f.rest ? 1 : 0));
		for (i in 0...fixed) passed[lead + i] = i < args.length ? args[i] : undef();
		if (f.rest) passed[lead + fixed] = array(args.slice(fixed));
		return passed;
	}

	// (a compiled function's impl takes `this` and its parameters, each a
	// value of the runtime's: at up to four, it is called as the closure it
	// is (JsFunction.impl0...4, made when the function is), the arguments it
	// is not given undefined, those beyond it dropped; a built-in reading at
	// most three by their places, by its fixed entry)
	public static function call(f:Dynamic, thisArg:Dynamic, args:Array<Dynamic>):Dynamic {
		if (!Std.isOfType(f, JsFunction)) return error("TypeError", describe(f) + " is not a function");
		var fn:JsFunction = f;
		if (fn.boundFn != null && fn.boundArgs == null && fn.bits & JsObject.PROXY == 0) {
			thisArg = fn.boundSelf;
			fn = fn.boundFn;
		}
		if (fn.code != null) return runCode(fn, thisArg, args, undef());
		if (fn.native != null) return fn.native(thisArg, args, undef());
		if (fn.kind >= JsFunction.BASE) return error("TypeError", "Class constructor " + fn.name + " cannot be invoked without 'new'");
		if (!fn.rest && fn.aot != null) switch fn.arity {
			case 0: return fn.aot.f0(thisArg);
			case 1: return fn.aot.f1(thisArg, arg(args, 0));
			case 2: return fn.aot.f2(thisArg, arg(args, 0), arg(args, 1));
			case 3: return fn.aot.f3(thisArg, arg(args, 0), arg(args, 1), arg(args, 2));
			case 4: return fn.aot.f4(thisArg, arg(args, 0), arg(args, 1), arg(args, 2), arg(args, 3));
			case _:
		}
		var passed = positional(fn, args, 1);
		passed[0] = thisArg;
		return Reflect.callMethod(null, fn.impl, passed);
	}

	// a call of up to three arguments: no list where the function is compiled code, interpreted or a fixed built-in
	public static function call0(f:Dynamic, thisArg:Dynamic):Dynamic {
		var fn:JsFunction = Std.isOfType(f, JsFunction) ? f : null;
		if (fn != null) {
			if (fn.boundFn != null && fn.bits & JsObject.PROXY == 0) {
				var ba = fn.boundArgs;
				if (ba == null) {
					thisArg = fn.boundSelf;
					fn = fn.boundFn;
				} else if (ba.length == 1) return call1(fn.boundFn, fn.boundSelf, ba[0]);
				else if (ba.length == 2) return call2(fn.boundFn, fn.boundSelf, ba[0], ba[1]);
			}
			if (fn.code != null) return runCodeFixed(fn, thisArg, 0, undef(), undef(), undef());
			if (fn.fixed != null) return fn.fixed(thisArg, undef(), undef(), undef());
		}
		if (fn == null || fn.native != null || fn.kind >= JsFunction.BASE || fn.rest || fn.arity > 4 || fn.aot == null) return call(fn != null ? fn : f, thisArg, []);
		return switch fn.arity {
			case 0: fn.aot.f0(thisArg);
			case 1: fn.aot.f1(thisArg, undef());
			case 2: fn.aot.f2(thisArg, undef(), undef());
			case 3: fn.aot.f3(thisArg, undef(), undef(), undef());
			case _: fn.aot.f4(thisArg, undef(), undef(), undef(), undef());
		}
	}

	public static function call1(f:Dynamic, thisArg:Dynamic, a:Dynamic):Dynamic {
		var fn:JsFunction = Std.isOfType(f, JsFunction) ? f : null;
		if (fn != null) {
			if (fn.boundFn != null && fn.bits & JsObject.PROXY == 0) {
				var ba = fn.boundArgs;
				if (ba == null) {
					thisArg = fn.boundSelf;
					fn = fn.boundFn;
				} else if (ba.length == 1) return call2(fn.boundFn, fn.boundSelf, ba[0], a);
				else if (ba.length == 2) return call3(fn.boundFn, fn.boundSelf, ba[0], ba[1], a);
			}
			if (fn.code != null) return runCodeFixed(fn, thisArg, 1, a, undef(), undef());
			if (fn.fixed != null) return fn.fixed(thisArg, a, undef(), undef());
		}
		if (fn == null || fn.native != null || fn.kind >= JsFunction.BASE || fn.rest || fn.arity > 4 || fn.aot == null) return call(fn != null ? fn : f, thisArg, [a]);
		return switch fn.arity {
			case 0: fn.aot.f0(thisArg);
			case 1: fn.aot.f1(thisArg, a);
			case 2: fn.aot.f2(thisArg, a, undef());
			case 3: fn.aot.f3(thisArg, a, undef(), undef());
			case _: fn.aot.f4(thisArg, a, undef(), undef(), undef());
		}
	}

	public static function call2(f:Dynamic, thisArg:Dynamic, a:Dynamic, b:Dynamic):Dynamic {
		var fn:JsFunction = Std.isOfType(f, JsFunction) ? f : null;
		if (fn != null) {
			if (fn.boundFn != null && fn.bits & JsObject.PROXY == 0) {
				var ba = fn.boundArgs;
				if (ba == null) {
					thisArg = fn.boundSelf;
					fn = fn.boundFn;
				} else if (ba.length == 1) return call3(fn.boundFn, fn.boundSelf, ba[0], a, b);
				else if (ba.length == 2) return call4(fn.boundFn, fn.boundSelf, ba[0], ba[1], a, b);
			}
			if (fn.code != null) return runCodeFixed(fn, thisArg, 2, a, b, undef());
			if (fn.fixed != null) return fn.fixed(thisArg, a, b, undef());
		}
		if (fn == null || fn.native != null || fn.kind >= JsFunction.BASE || fn.rest || fn.arity > 4 || fn.aot == null) return call(fn != null ? fn : f, thisArg, [a, b]);
		return switch fn.arity {
			case 0: fn.aot.f0(thisArg);
			case 1: fn.aot.f1(thisArg, a);
			case 2: fn.aot.f2(thisArg, a, b);
			case 3: fn.aot.f3(thisArg, a, b, undef());
			case _: fn.aot.f4(thisArg, a, b, undef(), undef());
		}
	}

	public static function call3(f:Dynamic, thisArg:Dynamic, a:Dynamic, b:Dynamic, c:Dynamic):Dynamic {
		var fn:JsFunction = Std.isOfType(f, JsFunction) ? f : null;
		if (fn != null) {
			if (fn.boundFn != null && fn.boundArgs == null && fn.bits & JsObject.PROXY == 0) {
				thisArg = fn.boundSelf;
				fn = fn.boundFn;
			}
			if (fn.code != null) return runCodeFixed(fn, thisArg, 3, a, b, c);
			if (fn.fixed != null) return fn.fixed(thisArg, a, b, c);
		}
		if (fn == null || fn.native != null || fn.kind >= JsFunction.BASE || fn.rest || fn.arity > 4 || fn.aot == null) return call(fn != null ? fn : f, thisArg, [a, b, c]);
		return switch fn.arity {
			case 0: fn.aot.f0(thisArg);
			case 1: fn.aot.f1(thisArg, a);
			case 2: fn.aot.f2(thisArg, a, b);
			case 3: fn.aot.f3(thisArg, a, b, c);
			case _: fn.aot.f4(thisArg, a, b, c, undef());
		}
	}

	public static function call4(f:Dynamic, thisArg:Dynamic, a:Dynamic, b:Dynamic, c:Dynamic, d:Dynamic):Dynamic {
		var fn:JsFunction = Std.isOfType(f, JsFunction) ? f : null;
		if (fn != null && fn.boundFn != null && fn.boundArgs == null && fn.bits & JsObject.PROXY == 0) {
			thisArg = fn.boundSelf;
			fn = fn.boundFn;
		}
		if (fn != null && fn.code != null && runCodeFixed4 != null) return runCodeFixed4(fn, thisArg, a, b, c, d);
		if (fn == null || fn.native != null || fn.kind >= JsFunction.BASE || fn.rest || fn.arity > 4 || fn.aot == null) return call(fn != null ? fn : f, thisArg, [a, b, c, d]);
		return switch fn.arity {
			case 0: fn.aot.f0(thisArg);
			case 1: fn.aot.f1(thisArg, a);
			case 2: fn.aot.f2(thisArg, a, b);
			case 3: fn.aot.f3(thisArg, a, b, c);
			case _: fn.aot.f4(thisArg, a, b, c, d);
		}
	}

	public static function callMethod(o:Dynamic, k:Dynamic, args:Array<Dynamic>):Dynamic {
		var f = get(o, k);
		if (!Std.isOfType(f, JsFunction)) return error("TypeError", (isObject(o) ? describe(o) : Seed.typeOf(o)) + "." + key(k) + " is not a function");
		return call(f, o, args);
	}

	public static function callNamed(o:Dynamic, name:String, args:Array<Dynamic>):Dynamic {
		var f = getNamed(o, name);
		if (!Std.isOfType(f, JsFunction)) return error("TypeError", (isObject(o) ? describe(o) : Seed.typeOf(o)) + "." + name + " is not a function");
		return call(f, o, args);
	}

	public static function construct(f:Dynamic, args:Array<Dynamic>, newTarget:Dynamic):Dynamic {
		if (!isConstructor(f)) return error("TypeError", describe(f) + " is not a constructor");
		if (!isConstructor(newTarget)) return error("TypeError", "newTarget is not a constructor");
		var fn:JsFunction = f;
		if (fn.code != null) return runCode(fn, undef(), args, newTarget);
		if (fn.native != null) return fn.native(undef(), args, newTarget);
		var passed = positional(fn, args, fn.kind == JsFunction.PLAIN ? 1 : 2);
		switch (fn.kind) {
			case JsFunction.PLAIN:
				var obj = new JsObject(protoFrom(newTarget, Builtins.ObjectProto));
				passed[0] = obj;
				var r = Reflect.callMethod(null, fn.impl, passed);
				return isObject(r) ? r : obj;
			case JsFunction.BASE:
				var obj = allocate(newTarget, protoFrom(newTarget, Builtins.ObjectProto));
				initFields(fn, obj);
				passed[0] = obj;
				passed[1] = newTarget;
				var r = Reflect.callMethod(null, fn.impl, passed);
				return isObject(r) ? r : obj;
			case _:
				passed[0] = undef();
				passed[1] = newTarget;
				var r = Reflect.callMethod(null, fn.impl, passed);
				if (!isObject(r)) return error("ReferenceError", "Must call super constructor in derived class before accessing 'this' or returning from derived constructor");
				return r;
		}
	}

	// a class's new instance: the typed class's nearest newTarget (itself or
	// a superclass) lays it out, else it is a plain object
	public static function allocate(newTarget:Dynamic, proto:JsObject):JsObject {
		var f:Dynamic = newTarget;
		while (Std.isOfType(f, JsFunction)) {
			var fn:JsFunction = f;
			// (a proxy of a class: its target's instances)
			if (fn.bits & JsObject.PROXY != 0) {
				f = Exotics.target(fn);
				continue;
			}
			if (fn.alloc != null) {
				var obj = fn.alloc(proto);
				obj.setLayout(fn.instanceLayout);
				return obj;
			}
			f = fn.parent;
		}
		return new JsObject(proto);
	}

	// super(...) in a derived class constructor: the parent builds `this`, then this class's fields are set.
	public static function superConstruct(cls:Dynamic, args:Array<Dynamic>, newTarget:Dynamic):Dynamic {
		var fn:JsFunction = cls;
		if (!isConstructor(fn.parent)) return error("TypeError", "Super constructor " + Seed.text(fn.parent) + " of anonymous class is not a constructor");
		var obj = construct(fn.parent, args, newTarget);
		initFields(fn, obj);
		return obj;
	}

	static function initFields(fn:JsFunction, obj:Dynamic):Void if (fn.fields != null) Reflect.callMethod(null, fn.fields, [obj]);

	// A compiled function or arrow (kind METHOD) as a value.
	public static function makeFunction(impl:Dynamic, arity:Int, rest:Bool, kind:Int, name:String):Dynamic {
		var f = new JsFunction(Builtins.FunctionProto, kind, name, arity);
		f.impl = impl;
		f.rest = rest;
		if (!rest && arity <= 4) {
			var aot = new JsAot();
			switch arity {
				case 0: aot.f0 = impl;
				case 1: aot.f1 = impl;
				case 2: aot.f2 = impl;
				case 3: aot.f3 = impl;
				case 4: aot.f4 = impl;
				case _:
			}
			f.aot = aot;
		}
		return f;
	}

	// A class: its constructor function and prototype object. parent is hole without extends.
	public static function makeClass(name:String, parent:Dynamic, impl:Dynamic, arity:Int, rest:Bool, fields:Dynamic):Dynamic {
		var derived = !same(parent, hole);
		var protoParent = Builtins.ObjectProto;
		var ctorProto = Builtins.FunctionProto;
		if (derived) {
			if (parent == null) protoParent = null;
			else {
				if (!isConstructor(parent)) return error("TypeError", "Class extends value " + describe(parent) + " is not a constructor or null");
				var pp = get(parent, "prototype");
				if (pp != null && !isObject(pp)) return error("TypeError", "Class extends value does not have valid prototype property " + Seed.text(pp));
				protoParent = pp;
				ctorProto = parent;
			}
		}
		var c = new JsFunction(ctorProto, derived ? JsFunction.DERIVED : JsFunction.BASE, name, arity);
		c.impl = impl;
		c.rest = rest;
		c.fields = fields;
		c.parent = derived ? parent : null;
		var proto = new JsObject(protoParent);
		proto.setOwn("constructor", c, Attr.HIDDEN);
		c.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		return c;
	}

	// Methods (kind 0), getters (1) and setters (2) on a prototype, class or object literal.
	public static function defineMethod(target:Dynamic, k:Dynamic, fn:Dynamic, kind:Int, enumerable:Bool):Void {
		var obj:JsObject = target;
		var name = key(k);
		var attribute = enumerable ? 0 : Attr.HIDDEN;
		if (Std.isOfType(fn, JsFunction)) {
			var f:JsFunction = fn;
			f.name = (kind == 1 ? "get " : kind == 2 ? "set " : "") + Symbols.functionName(name);
		}
		if (kind == 0) {
			obj.setOwn(name, fn, attribute);
			return;
		}
		var current = obj.hasOwn(name) ? obj.getOwn(name) : null;
		var acc = Std.isOfType(current, Accessor) ? (current : Accessor) : new Accessor(null, null);
		if (kind == 1) acc.getter = fn; else acc.setter = fn;
		obj.setOwn(name, acc, attribute);
	}

	// Class fields and object literal properties: own data properties, defined (setters are not called).
	public static function defineField(target:Dynamic, k:Dynamic, v:Dynamic):Void {
		var obj:JsObject = target;
		var name = key(k);
		if (Std.isOfType(v, JsFunction) && (v : JsFunction).name == "" && (v : JsFunction).native == null) (v : JsFunction).name = Symbols.functionName(name);
		defineOwn(obj, name, v);
	}

	public static function setPrototype(o:Dynamic, proto:Dynamic):Void {
		if (!isObject(o) || proto != null && !isObject(proto)) return;
		if (!setPrototypeResult(o, proto)) error("TypeError", Exotics.is(o) ? "'setPrototypeOf' on proxy: trap returned falsish" : (o : JsObject).extensible ? "Cyclic __proto__ value" : describe(o) + " is not extensible");
	}

	// [[SetPrototypeOf]]: whether it was done (not where it is not extensible, or would make a cycle)
	public static function setPrototypeResult(o:JsObject, proto:Dynamic):Bool {
		if (o.bits & JsObject.PROXY != 0) return Exotics.setProto(o, proto);
		if (proto == o.proto) return true;
		// (Object.prototype's is null for good)
		if (!o.extensible || o == Builtins.ObjectProto) return false;
		var p:JsObject = proto;
		while (p != null && p.bits & JsObject.PROXY == 0) {
			if (p == o) return false;
			p = p.proto;
		}
		o.reproto(proto);
		return true;
	}

	// [[GetPrototypeOf]]
	public static function prototypeOf(o:JsObject):JsObject return o.bits & JsObject.PROXY != 0 ? Exotics.protoOf(o) : o.proto;

	// (an own property enumerable: a proxy's by its descriptor)
	public static function enumerableOwn(o:JsObject, k:String):Bool {
		if (o.bits & JsObject.PROXY == 0) return !(o.form == Form.ARRAY && k == "length") && !(o.form == Form.FUNCTION && !o.hasOwn(k)) && o.attr(k) & Attr.HIDDEN == 0
			&& (o.form != Form.INDEXED || index(k) >= 0 || o.hasOwn(k));
		var d = Exotics.own(o, k);
		return !same(d, undef()) && Seed.truth(get(d, "enumerable"));
	}

	// Private class elements: own properties of their brand's key
	// ("\x00#name@class"), never listed (Attr.PRIVATE).
	static function privateName(brand:String):String return brand.substr(1).split("@")[0];

	static function privateSlot(o:Dynamic, brand:String):Int {
		if (!isObject(o)) return -1;
		var s = (o : JsObject).shape, i = s.slotOf(brand);
		return i >= 0 && s.attrs[i] & Attr.PRIVATE != 0 ? i : -1;
	}

	public static function privateGet(o:Dynamic, brand:String):Dynamic {
		var i = privateSlot(o, brand);
		if (i < 0) return error("TypeError", "Cannot read private member " + privateName(brand) + " from an object whose class did not declare it");
		var obj:JsObject = o;
		var v = obj.getSlot(i);
		if (obj.shape.attrs[i] & Attr.ACCESSOR != 0) {
			var acc:Accessor = v;
			return acc.getter == null ? error("TypeError", "'" + privateName(brand) + "' was defined without a getter") : call(acc.getter, o, []);
		}
		return v;
	}

	public static function privateSet(o:Dynamic, brand:String, v:Dynamic):Dynamic {
		var i = privateSlot(o, brand);
		if (i < 0) return error("TypeError", "Cannot write private member " + privateName(brand) + " to an object whose class did not declare it");
		var obj:JsObject = o;
		var a = obj.shape.attrs[i];
		if (a & Attr.ACCESSOR != 0) {
			var acc:Accessor = obj.getSlot(i);
			if (acc.setter == null) return error("TypeError", "'" + privateName(brand) + "' was defined without a setter");
			call(acc.setter, o, [v]);
			return v;
		}
		if (a & Attr.READONLY != 0) return error("TypeError", "Private method is not writable");
		obj.setSlot(i, v);
		return v;
	}

	public static function privateDefine(o:Dynamic, brand:String, v:Dynamic, kind:Int):Void {
		var obj:JsObject = o;
		var i = privateSlot(o, brand);
		if (kind == 0 || kind == 3) {
			if (i >= 0 && kind == 0) error("TypeError", "Cannot initialize " + privateName(brand) + " twice on the same object");
			if (i >= 0) obj.setSlot(i, v);
			else obj.add(brand, v, kind == 3 ? Attr.PRIVATE | Attr.READONLY : Attr.PRIVATE, Shapes.KEYS, false);
			return;
		}
		var current = i >= 0 ? obj.getSlot(i) : null;
		var acc = Std.isOfType(current, Accessor) ? (current : Accessor) : new Accessor(null, null);
		if (kind == 1) acc.getter = v; else acc.setter = v;
		if (i < 0) obj.add(brand, acc, Attr.PRIVATE | Attr.ACCESSOR, Shapes.KEYS, false);
		else obj.setSlot(i, acc);
	}

	public static function privateHas(o:Dynamic, brand:String):Bool {
		if (!isObject(o)) return error("TypeError", "Cannot use 'in' operator to search for '" + privateName(brand) + "' in " + Seed.text(o));
		return privateSlot(o, brand) >= 0;
	}

	// super.x and super.m(...): lookups start above the method's home object.
	public static function superGet(home:Dynamic, thisArg:Dynamic, k:Dynamic):Dynamic {
		var h:JsObject = home;
		return h.proto == null ? undef() : getKey(h.proto, key(k), thisArg);
	}

	public static function superSet(home:Dynamic, thisArg:Dynamic, k:Dynamic, v:Dynamic):Dynamic {
		var h:JsObject = home;
		var name = key(k);
		var acc = findAccessor(h.proto, name);
		if (acc != null) {
			if (acc.setter != null) call(acc.setter, thisArg, [v]);
			return v;
		}
		setKey(thisArg, name, v, thisArg);
		return v;
	}

	public static function instanceOf(v:Dynamic, c:Dynamic):Bool {
		if (!isObject(c)) return error("TypeError", "Right-hand side of 'instanceof' is not " + (isObject(c) ? "callable" : "an object"));
		// (Function.prototype's @@hasInstance can't change: non-writable, non-configurable)
		if (Std.isOfType(c, JsFunction)) {
			var f:JsFunction = c;
			if (f.proto == Builtins.FunctionProto && f.native == null && f.shape.slotOf(Symbols.hasInstance) < 0) return ordinaryInstance(v, f);
		}
		var custom = getKey(c, Symbols.hasInstance, c);
		if (!same(custom, undef()) && custom != null) return Seed.truth(call(custom, c, [v]));
		if (!Std.isOfType(c, JsFunction)) return error("TypeError", "Right-hand side of 'instanceof' is not callable");
		return ordinaryInstance(v, c);
	}

	// OrdinaryHasInstance
	public static function ordinaryInstance(v:Dynamic, f:JsFunction):Bool {
		if (f.native != null && f.hasOwn(Builtins.boundTarget)) return instanceOf(v, f.getOwn(Builtins.boundTarget));
		if (!isObject(v)) return false;
		var p:Dynamic = f.layout == null ? f.getOwn("prototype") : null;
		if (p == null || Std.isOfType(p, Accessor)) p = get(f, "prototype");
		if (!isObject(p)) return error("TypeError", "Function has non-object prototype '" + describe(p) + "' in instanceof check");
		var o:JsObject = prototypeOf(v);
		while (o != null) {
			if (o == p) return true;
			o = prototypeOf(o);
		}
		return false;
	}

	// Conversions.
	public static function toPrimitive(o:Dynamic, hint:String):Dynamic {
		if (!isObject(o)) return o;
		var exotic = getKey(o, Symbols.toPrimitive, o);
		if (!same(exotic, undef()) && exotic != null) {
			var r = call(exotic, o, [hint]);
			if (!isObject(r)) return r;
			return error("TypeError", "Cannot convert object to primitive value");
		}
		var order = hint == "string" ? ["toString", "valueOf"] : ["valueOf", "toString"];
		for (m in order) {
			var f = getKey(o, m, o);
			if (isCallable(f)) {
				var r = call(f, o, []);
				if (!isObject(r)) return r;
			}
		}
		return error("TypeError", "Cannot convert object to primitive value");
	}

	public static function toObject(v:Dynamic):JsObject {
		if (v == null || same(v, undef())) return error("TypeError", "Cannot convert undefined or null to object");
		return isObject(v) ? v : Objects.wrap(v);
	}

	// Arrays, objects and iteration.
	public static function array(items:Array<Dynamic>):Dynamic {
		var a = new JsArray(Builtins.ArrayProto, items);
		a.length = items.length;
		return a;
	}

	static var stepShape:Shape = null;

	// an iterator's result, {value, done}: its shape made once
	public static function iterResult(value:Dynamic, done:Bool):Dynamic {
		var o = new JsObject(Builtins.ObjectProto);
		if (stepShape == null) stepShape = Shapes.literal(["value", "done"]);
		o.shape = stepShape;
		o.s0 = value;
		o.s1 = done;
		return o;
	}

	public static function object(keys:Array<Dynamic>, values:Array<Dynamic>):Dynamic {
		var o = new JsObject(Builtins.ObjectProto);
		for (i in 0...keys.length) defineOwn(o, key(keys[i]), values[i]);
		return o;
	}

	public static function iterator(o:Dynamic):Dynamic {
		var it = arrayIterator(o);
		if (it != null) return it;
		var method = o == null || same(o, undef()) ? undef() : getKey(o, Symbols.iterator, o);
		if (!isCallable(method)) return error("TypeError", (isObject(o) ? "object" : Seed.text(o)) + " is not iterable");
		var it = call(method, o, []);
		if (!isObject(it)) return error("TypeError", "Result of the Symbol.iterator method is not an object");
		return it;
	}

	public static function next(it:Dynamic):Dynamic {
		if (Std.isOfType(it, JsIterator)) return Builtins.iteratorNext(it);
		var r = callMethod(it, "next", []);
		if (!isObject(r)) return error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
		return r;
	}

	// The next value of an iterator, or `finished`.
	public static function iterate(it:Dynamic):Dynamic {
		if (Std.isOfType(it, JsIterator)) {
			var i:JsIterator = it;
			if (i.finished) return finished;
			var v = Builtins.iteratorStep(i);
			if (same(v, finished)) i.finished = true;
			return v;
		}
		var r = next(it);
		return Seed.truth(get(r, "done")) ? finished : get(r, "value");
	}

	// Destructuring: the next value (undefined once done), and the rest as an array.
	public static function step(it:Dynamic):Dynamic {
		var v = iterate(it);
		return same(v, finished) ? undef() : v;
	}

	// IteratorClose: an iterator left before its end (a for-of left by a
	// break, return or throw; a pattern that took what it needed) told by its
	// return method; after a throw that error stands, not return's
	public static function close(it:Dynamic, threw:Bool):Void {
		// (the built-in iterators have no return unless one is put on them)
		if (it == null || same(it, undef())) return;
		if (Std.isOfType(it, JsIterator) && !(cast it : JsObject).hasOwn("return")) return;
		if (!threw) {
			closeNow(it);
			return;
		}
		try closeNow(it) catch (_:Dynamic) {}
	}

	static function closeNow(it:Dynamic):Void {
		var method = get(it, "return");
		if (method == null || same(method, undef())) return;
		var r = call(method, it, []);
		if (!isObject(r)) error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
	}

	public static function restArray(it:Dynamic):Dynamic {
		var values = [];
		while (true) {
			var v = iterate(it);
			if (same(v, finished)) break;
			values.push(v);
		}
		return array(values);
	}

	// (an array iterated as Array.prototype's iterator does, by index: its
	// prototype's, frozen, and no iterator of its own)
	public static function arrayIteration(a:JsArray):Bool
		return a.proto == Builtins.ArrayProto && !Builtins.arrayIterationChanged && (a.shape == Shapes.array || !a.hasOwn(Symbols.iterator));

	// (for-of's and destructuring's iterator of a plain array, as its @@iterator, the built-in one, makes it: null
	// where that is not so)
	public static function arrayIterator(o:Dynamic):Null<JsIterator>
		return Std.isOfType(o, JsArray) && arrayIteration(o) ? new JsIterator(Builtins.ArrayIteratorProto, o, "values") : null;

	// (%ArrayIteratorPrototype%.next as it is now, a data property: its slot found again when its shape changes)
	public static function arrayIteratorNext():Dynamic {
		var p = Builtins.ArrayIteratorProto, sh = p.shape;
		if (sh != nextShape || sh.version != nextVersion) {
			nextShape = sh;
			nextVersion = sh.version;
			nextSlot = p.layout == null ? sh.slotOf("next") : -1;
		}
		if (nextSlot < 0) return null;
		var v:Dynamic = p.getSlot(nextSlot);
		return v == null || Std.isOfType(v, Accessor) ? null : v;
	}

	static var nextShape:Shape = null;
	static var nextVersion = -1;
	static var nextSlot = -1;

	public static function toList(o:Dynamic):Array<Dynamic> {
		if (Std.isOfType(o, JsArray) && arrayIteration(o)) {
			var a:JsArray = cast o;
			var values = a.elements();
			var out = [for (i in 0...values.length) same(values[i], hole) ? get(a, i) : values[i]];
			while (out.length < a.length) out.push(get(a, out.length));
			return out;
		}
		return Steps.of(o).list();
	}

	// GetMethod: undefined where it is null too, a TypeError where it is no function
	public static function methodOf(o:Dynamic, k:String):Dynamic {
		var f = getKey(o, k, o);
		if (f == null || same(f, undef())) return undef();
		return isCallable(f) ? f : error("TypeError", describe(f) + " is not a function");
	}

	// SpeciesConstructor
	public static function species(o:Dynamic, otherwise:Dynamic):Dynamic {
		var c = getNamed(o, "constructor");
		if (same(c, undef())) return otherwise;
		if (!isObject(c)) return error("TypeError", "The constructor property is not an object");
		var s = getKey(c, Symbols.species, c);
		if (s == null || same(s, undef())) return otherwise;
		return isConstructor(s) ? s : error("TypeError", "The species is not a constructor");
	}

	// for-in: enumerable string keys of the object and its prototypes, each once.
	public static function forInKeys(o:Dynamic):Dynamic {
		if (o == null || same(o, undef())) return array([]);
		var obj = toObject(o);
		if (Objects.forInPlain(obj)) return array([for (k in obj.shape.keys) k]);
		// (nothing for-in gives up its prototypes, an array's or a constructor's instance: Object.keys')
		if ((obj.form == Form.PLAIN || obj.form == Form.ARRAY) && obj.bits & JsObject.PROXY == 0 && Objects.bareChain(obj.proto)) return array(cast keys(obj));
		var seen:Map<String, Bool> = [];
		var out:Array<Dynamic> = [];
		while (obj != null) {
			var proxy = obj.bits & JsObject.PROXY != 0;
			// (a proxy's keys, then its prototype, then which keys are enumerable: V8's order)
			var keys = Objects.ownPropertyKeys(obj), next = prototypeOf(obj);
			for (k in keys) {
				if (Symbols.isSymbolKey(k) || seen.exists(k)) continue;
				seen.set(k, true);
				if (proxy ? enumerableOwn(obj, k) : obj.attr(k) & Attr.HIDDEN == 0 && hasOwnKey(obj, k) && !(obj.form == Form.ARRAY && k == "length") && !(obj.form == Form.FUNCTION && !obj.hasOwn(k))) out.push(k);
			}
			obj = next;
		}
		return array(out);
	}

	public static function requireObject(o:Dynamic):Void if (o == null || same(o, undef())) error("TypeError", "Cannot destructure '" + Seed.text(o) + "' as it is " + Seed.text(o) + ".");

	public static function objectRest(o:Dynamic, used:Array<Dynamic>):Dynamic {
		var excluded = [for (k in used) key(k)];
		var r = new JsObject(Builtins.ObjectProto);
		for (k in keys(o)) if (excluded.indexOf(k) < 0) r.setOwn(k, get(o, k));
		return r;
	}

	// (object spread: own enumerable properties; null and undefined add nothing)
	public static function assignSpread(target:Dynamic, source:Dynamic):Void {
		if (source == null || same(source, undef())) return;
		// (an empty object given an ordinary one's plain properties: its shape and their values)
		if (Std.isOfType(target, JsObject) && Std.isOfType(source, JsObject)) {
			var t:JsObject = target, s:JsObject = source;
			if (t.shape == Shapes.object && t.extensible && s.layout == null && s.shape.root == Shapes.object && s.shape.plain && s.shape.size() > 0) {
				t.shape = s.shape;
				t.copySlotsFrom(s);
				return;
			}
			// (an object type's instance of nothing beyond its slots: its names' shape)
			if (t.shape == Shapes.object && t.extensible && s.layout != null && s.layout.plain && s.shape == s.layout.root && s.layout.ordinary() != null) {
				var l = s.layout;
				t.shape = l.ordinary();
				for (i in 0...l.names.length) t.pushSlot(i, l.get(s, i));
				return;
			}
		}
		// (a proxy's, CopyDataProperties': each key's descriptor, then its value)
		if (Exotics.is(source)) {
			for (k in Exotics.keys(source)) if (enumerableOwn(source, k)) defineOwn(target, k, getKey(source, k, source));
			return;
		}
		for (k in keys(source)) defineOwn(target, k, get(source, k));
	}

	public static function appendAll(list:Array<Dynamic>, source:Dynamic):Void for (v in toList(source)) list.push(v);

	public static function relation(a:Dynamic, b:Dynamic, op:String):Bool {
		a = toPrimitive(a, "number");
		b = toPrimitive(b, "number");
		if (Std.isOfType(a, String) && Std.isOfType(b, String)) {
			var c = compareStrings(a, b);
			return op == "<" ? c < 0 : op == "<=" ? c <= 0 : op == ">" ? c > 0 : c >= 0;
		}
		if (Seed.isBigInt(a) || Seed.isBigInt(b)) {
			var o = Seed.bigIntOrder(a, b);
			return o < 2 && (op == "<" ? o < 0 : op == "<=" ? o <= 0 : op == ">" ? o > 0 : o >= 0);
		}
		var x = Seed.numeric(a), y = Seed.numeric(b);
		return op == "<" ? x < y : op == "<=" ? x <= y : op == ">" ? x > y : x >= y;
	}

	public static function compareStrings(a:String, b:String):Int {
		var n = a.length < b.length ? a.length : b.length;
		for (i in 0...n) {
			var x = StringTools.fastCodeAt(a, i), y = StringTools.fastCodeAt(b, i);
			if (x < y) return -1;
			if (x > y) return 1;
		}
		return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
	}

	public static function toIntegerOrInfinity(v:Dynamic):Float {
		var n = Seed.numeric(v);
		return Math.isNaN(n) || n == 0 ? 0 : !Math.isFinite(n) ? n : n < 0 ? Math.fceil(n) : Math.ffloor(n);
	}

	public static function toUint32(v:Dynamic):Float {
		var n = toIntegerOrInfinity(v);
		if (!Math.isFinite(n)) return 0;
		n = n % 4294967296.0;
		return n < 0 ? n + 4294967296.0 : n;
	}

	public static inline function toInt32Float(x:Float):Int {
		if (x > -2147483649.0 && x < 2147483648.0) return Std.int(x);
		if (x >= 2147483648.0 && x < 4294967296.0) return Std.int(Math.ffloor(x) - 4294967296.0);
		if (x > -4503599627370496.0 && x < 4503599627370496.0) {
			var t = x >= 0 ? Math.ffloor(x) : Math.fceil(x);
			var r = t - Math.ffloor(t / 4294967296.0) * 4294967296.0;
			return r >= 2147483648.0 ? Std.int(r - 4294967296.0) : Std.int(r);
		}
		return toInt32(x);
	}

	public static function toInt32(v:Dynamic):Int {
		var n = toUint32(v);
		return Std.int(n >= 2147483648.0 ? n - 4294967296.0 : n);
	}

	public static function sameValueZero(a:Dynamic, b:Dynamic):Bool return Seed.strictEq(a, b) || isNumber(a) && isNumber(b) && Math.isNaN(a) && Math.isNaN(b);

	public static function sameValue(a:Dynamic, b:Dynamic):Bool {
		if (isNumber(a) && isNumber(b)) {
			var x:Float = a, y:Float = b;
			if (Math.isNaN(x)) return Math.isNaN(y);
			if (x == 0 && y == 0) return 1 / x == 1 / y;
			return x == y;
		}
		return Seed.strictEq(a, b);
	}
}
