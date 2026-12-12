/*
 * The interpreter's loop, after QuickJS's JS_CallInternal (quickjs.c): a
 * stack of values a frame, the operations Op lists. Values, objects, calls
 * and the built-ins are helder.js's (Lib, Seed, Builtins): what an operation
 * does to an object is what compiled TypeScript's call does.
 *
 * QuickJS Javascript Engine
 *
 * Copyright (c) 2017-2025 Fabrice Bellard
 * Copyright (c) 2017-2025 Charlie Gordon
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
package helder.js.eval;

import haxe.ds.Vector;
import helder.js.Collections;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Resolve.CatchMark;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Slots;

// (read without testing which kind of storage a Vector<Dynamic> is)
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
private abstract Consts(Vector<Dynamic>) from Vector<Dynamic> {
	@:hxmc.unsafe @:arrayAccess inline function get(i:Int):Dynamic
		return hxmc.unsafe.Mem.getRefAt(hxmc.unsafe.Mem.addr(this), 0, i);
}
#else
private typedef Consts = Vector<Dynamic>;
#end

// A captured variable.
class Ref {
	public var v:Dynamic;
	public var n:Float;
	public var isNum:Bool;
	public function new(v:Dynamic, n:Float = 0, isNum:Bool = false) {
		this.v = v;
		this.n = n;
		this.isNum = isNum;
	}

	public inline function box():Dynamic {
		if (isNum) return (n : Dynamic);
		if (Std.isOfType(v, StrRope)) v = (cast v : StrRope).flatten();
		return v;
	}

	public inline function setBoxed(x:Dynamic):Void {
		if (Kind.number(x)) {
			isNum = true;
			n = Kind.float(x);
		} else {
			isNum = false;
			v = x;
		}
	}
}

// A global let, const or class: a script's, in the global scope beside the
// global object's properties (QuickJS's global_var_obj).
class LexRef extends Ref {
	public var isConst:Bool;
	public function new(v:Dynamic, isConst:Bool) {
		super(v);
		this.isConst = isConst;
	}
}

// (a let, const or class before its declaration ran; a derived constructor's this before super)
class Uninit {
	public function new() {}
}

// An isolated global environment (a Worker's): its global object and its own
// top-level lexical bindings (let, const, class).
class Realm {
	public final global:JsObject;
	public final lexicals:Map<String, LexRef> = new Map();
	// (called as it is entered and left: dom.Shared, a frame's changes of the built-ins)
	public final swaps:Array<() -> Void> = [];

	public function new(global:JsObject)
		this.global = global;
}

// An interpreted function's own: its code, the variables it captured, the
// object its methods' super starts from, and the realm it was created in (null: main).
class Closure {
	public var code:Code;
	public var refs:Vector<Ref>;
	public var home:Dynamic = null;
	public var realm:Null<Realm> = null;
	public function new(code:Code, refs:Vector<Ref>) {
		this.code = code;
		this.refs = refs;
		this.realm = Run.currentRealm;
	}
}

class JsArguments extends JsObject {
	// (how many it was made with, its first slots, while it has the shape it was made with)
	public final count:Int;
	public final made:Shapes.Shape;
	// (the parameters its elements are, Special.GIVEN_ARGUMENTS)
	final refs:Null<Array<Ref>>;
	static final shapes:Array<Shapes.Shape> = [];

	public function new(args:Array<Dynamic>, refs:Null<Array<Ref>>, callee:Dynamic) {
		super(Builtins.ObjectProto);
		form = Form.ARGUMENTS;
		this.refs = refs;
		var n = count = args.length, accessor = Std.isOfType(callee, Accessor), id = n * 2 + (accessor ? 1 : 0);
		var s = n < 16 ? shapes[id] : null;
		if (s == null) {
			s = Shapes.object;
			for (i in 0...n) s = s.with(Lib.key(i), 0, 1 << 30, false);
			s = s.with("length", Attr.HIDDEN, 1 << 30, false).with(Symbols.iterator, Attr.HIDDEN, 1 << 30, false);
			s = s.with("callee", accessor ? Attr.HIDDEN | Attr.LOCKED | Attr.ACCESSOR : Attr.HIDDEN, 1 << 30, false);
			if (n < 16) shapes[id] = s;
		}
		made = shape = s;
		if (n + 3 > JsObject.INLINE) {
			#if helder_value
			slots = new helder.js.Word.WordSlots(n + 3 - JsObject.INLINE);
			#else
			var rest:Array<Dynamic> = [];
			rest.resize(n + 3 - JsObject.INLINE);
			slots = rest;
			#end
		}
		for (i in 0...n) setSlot(i, args[i]);
		setSlot(n, (n : Float));
		setSlot(n + 1, Arrays.arrayValues);
		setSlot(n + 2, callee);
	}


	override public function tag():String return "Arguments";

	function ref(k:String):Null<Ref> {
		var i = refs == null ? -1 : Lib.index(k);
		return i >= 0 && i < refs.length ? refs[Std.int(i)] : null;
	}

	override public function writeOwn(k:String, v:Dynamic):Void {
		super.writeOwn(k, v);
		var r = ref(k);
		if (r != null) r.setBoxed(v);
	}

	override public function setOwn(k:String, v:Dynamic, attribute:Int = 0):Void {
		super.setOwn(k, v, attribute);
		var r = ref(k);
		if (r == null) return;
		var accessor = Std.isOfType(v, Accessor);
		if (!accessor) r.setBoxed(v);
		if (accessor || attribute & Attr.READONLY != 0) refs[Std.int(Lib.index(k))] = null;
	}

	override public function removeOwn(k:String):Void {
		super.removeOwn(k);
		if (ref(k) != null) refs[Std.int(Lib.index(k))] = null;
	}
}

// (for-in: the keys when it started, each given if it is still there)
class ForIn {
	public var obj:Dynamic;
	public var keys:Array<Dynamic>;
	public var i = 0;
	// (an ordinary object's: no key is gone while it has this shape)
	public var shape:Null<Shapes.Shape>;
	public function new(obj:Dynamic, keys:Array<Dynamic>) {
		this.obj = obj;
		this.keys = keys;
		shape = Std.isOfType(obj, JsObject) && Objects.forInPlain(obj) ? (obj : JsObject).shape : null;
	}
}

// A call's frame: its locals then its operand stack, in the values' stack
// all calls share (Slots) from `base`. A generator's or an async function's
// are put there for each turn and kept in `saved` between them.
@:hxmc.unsafe(gc)
class Frame {
	public var fn:JsFunction;
	public var c:Closure;
	public var self:Dynamic;
	// (its segment's references: Slots.with)
	public var S:Refs;
	public var N(get, never):Nums;
	public var T(get, never):Tags;
	inline function get_N() return Slots.nums;
	inline function get_T() return Slots.tags;
	public var base:Int;
	// (where its operand stack starts: a catch is looked for down to it)
	public var stackBase:Int;
	public var sp:Int;
	public var pc = 0;
	public var newTarget:Dynamic;
	// (the arguments as given, where the function keeps them: Code.needArgs)
	public var args:Array<Dynamic>;
	// a generator's or an async function's: its object, and how it stopped last
	public var gen:Dynamic = null;
	public var started = false;
	public var saved:Vector<Dynamic> = null;
	// (0 an await, 1 a yield, 2 a yield*)
	public var stopped = 0;
	// (a pooled frame's place in Run.frames, -1 a generator's own)
	public var depth = -1;
	// (caller's Run.top saved when this frame was pushed in-place)
	public var savedTop = 0;
	// (the frame running when this one was entered: an error's frames, Run.trace)
	public var caller:Null<Frame> = null;
	public function new() {}

	// (a reference that stays is not stored again: the write barrier)
	public inline function set(fn:JsFunction, c:Closure, base:Int, self:Dynamic, newTarget:Dynamic, args:Array<Dynamic>) {
		pc = 0;
		if (this.fn != fn) this.fn = fn;
		if (this.c != c) this.c = c;
		S = Slots.refs;
		this.base = base;
		if (!Lib.same(this.self, self)) this.self = self;
		if (!Lib.same(this.newTarget, newTarget)) this.newTarget = newTarget;
		if (this.args != args) this.args = args;
		stackBase = sp = base + c.code.localCount;
	}
}

@:hxmc.unsafe(gc)
class Run {
	public static final UNINIT:Dynamic = new Uninit();
	static final OSR_CODE = Vector.fromArrayCopy([Op.invalid]);
	public static final EMPTY_REFS = new Vector<Ref>(0);
	public static final ITER_MARK:Dynamic = new CatchMark(0);
	// (what exec returns where a generator stops before its body)
	static final INITIAL:Dynamic = new Uninit();
	static inline var MAX_DEPTH = 4096;

	static inline function boxAt(stack:Refs, nums:Nums, tags:Tags, i:Int):Dynamic {
		if (tags[i]) return (nums[i] : Dynamic);
		var v:Dynamic = stack[i];
		if (Std.isOfType(v, StrRope)) {
			var s = (cast v : StrRope).flatten();
			stack[i] = s;
			return s;
		}
		return v;
	}

	static inline function storeVal(stack:Refs, nums:Nums, tags:Tags, i:Int, v:Dynamic):Void {
		var idx = i;
		if (Kind.number(v)) {
			tags[idx] = true;
			nums[idx] = Kind.float(v);
		} else {
			tags[idx] = false;
			stack[idx] = v;
		}
	}

	static inline function pushVal(stack:Refs, nums:Nums, tags:Tags, i:Int, v:Dynamic):Int {
		if (Kind.number(v)) {
			tags[i] = true;
			nums[i] = Kind.float(v);
		} else {
			tags[i] = false;
			stack[i] = v;
		}
		return i + 1;
	}

	static inline function copySlot(stack:Refs, nums:Nums, tags:Tags, dst:Int, src:Int):Void {
		if (tags[src]) {
			tags[dst] = true;
			nums[dst] = nums[src];
		} else {
			tags[dst] = false;
			stack[dst] = stack[src];
		}
	}

	static inline function toNum(stack:Refs, nums:Nums, tags:Tags, i:Int):Float
		return tags[i] ? nums[i] : Seed.numeric(stack[i]);

	static inline function toInt32At(stack:Refs, nums:Nums, tags:Tags, i:Int):Int {
		if (tags[i]) return Lib.toInt32Float(nums[i]);
		return Lib.toInt32(stack[i]);
	}

	static inline function truthAt(stack:Refs, nums:Nums, tags:Tags, i:Int, u:Dynamic):Bool {
		if (tags[i]) {
			var x = nums[i];
			return x != 0 && x == x;
		}
		var v:Dynamic = stack[i];
		if (v == null || Lib.same(v, u)) return false;
		if (Kind.bool(v)) return v;
		if (Std.isOfType(v, StrRope)) return (cast v : StrRope).len > 0;
		return Seed.truth(v);
	}

	// the built-ins called most, run without a list of arguments or boxes (runFast): JsFunction.fast their number
	static var fastFor:JsObject = null;
	public static var numberFn:Dynamic = null;
	static var fromCodePointFn:Dynamic = null;

	static function initFast():Void {
		fastFor = Builtins.ArrayProto;
		var id = 0;
		function add(o:Dynamic, names:String) for (name in names.split(" ")) {
			id++;
			var f:Dynamic = Std.isOfType(o, JsObject) ? (o : JsObject).lookup(name, null) : null;
			if (Std.isOfType(f, JsFunction)) (f : JsFunction).fast = id;
		}
		var g = Builtins.globals;
		numberFn = g.get("Number");
		add(Builtins.FunctionProto, "call apply");
		add(Builtins.ArrayProto, "push pop");
		add(Builtins.StringProto, "charCodeAt");
		add(Builtins.MapProto, "get has set");
		add(Builtins.SetProto, "has add");
		add(Builtins.ObjectProto, "hasOwnProperty");
		add(g.get("Object"), "is");
		add(g.get("Array"), "isArray");
		add(g.get("Math"), "max min pow sqrt abs floor ceil round sin cos log");
		for (name in ["isNaN", "isFinite"]) {
			id++;
			var f:Dynamic = g.get(name);
			if (Std.isOfType(f, JsFunction)) (f : JsFunction).fast = id;
		}
		add(Builtins.ArrayProto, "forEach map filter some every reduce find findIndex");
		function leaf(o:Dynamic, id:Int, names:String) for (name in names.split(" ")) {
			var f:Dynamic = o == g ? g.get(name) : Std.isOfType(o, JsObject) ? (o : JsObject).lookup(name, null) : null;
			if (Std.isOfType(f, JsFunction) && (f : JsFunction).fast == 0) (f : JsFunction).fast = id;
		}
		leaf(g.get("Math"), PRIMS, "log10 log2 log1p exp expm1 trunc sign atan atan2 tan asin acos sinh cosh tanh asinh acosh atanh cbrt hypot fround clz32 imul random");
		leaf(g.get("Number"), PRIMS, "isNaN isInteger isFinite isSafeInteger parseFloat parseInt");
		leaf(g, PRIMS, "parseFloat parseInt Number String Boolean");
		leaf(g.get("String"), PRIMS, "fromCharCode fromCodePoint");
		fromCodePointFn = (g.get("String") : JsObject).lookup("fromCodePoint", null);
		leaf(Builtins.StringProto, STR_SLICE, "slice");
		leaf(Builtins.StringProto, STR_SUBSTRING, "substring");
		leaf(Builtins.StringProto, STR_PRIMS, "slice substring substr charAt at codePointAt indexOf lastIndexOf includes startsWith endsWith toLowerCase toUpperCase trim trimStart trimEnd");
		leaf(g.get("Object"), KEYS, "keys");
		leaf(Builtins.ArrayProto, ARR_SEARCH, "indexOf lastIndexOf includes");
		leaf(g.get("Object"), ASSIGN, "assign");
		leaf(Regex.RegExpProto, TEST, "test");
		leaf(Builtins.MapProto, MAP_DELETE, "delete");
		leaf(Builtins.SetProto, SET_DELETE, "delete");
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		Arrays.fastSortNums = helder.js.eval.jit.SlotsJit.sortNums;
		Arrays.fastSortItems = helder.js.eval.jit.SlotsJit.sortItems;
		Collections.fastEach = helder.js.eval.jit.SlotsJit.mapEach;
		#end
	}

	public static inline var CALL = 1;
	public static inline var APPLY = 2;
	public static inline var PUSH = 3;
	public static inline var POP = 4;
	public static inline var CHAR_CODE_AT = 5;
	public static inline var MAP_GET = 6;
	static inline var MAP_HAS = 7;
	static inline var MAP_SET = 8;
	static inline var SET_HAS = 9;
	public static inline var SET_ADD = 10;
	public static inline var HAS_OWN = 11;
	public static inline var IS = 12;
	public static inline var IS_ARRAY = 13;
	public static inline var MAX = 14;
	public static inline var MIN = 15;
	static inline var POW = 16;
	public static inline var SQRT = 17;
	public static inline var ABS = 18;
	public static inline var FLOOR = 19;
	public static inline var CEIL = 20;
	public static inline var ROUND = 21;
	static inline var SIN = 22;
	static inline var COS = 23;
	static inline var LOG = 24;
	public static inline var IS_NAN = 25;
	public static inline var IS_FINITE = 26;
	public static inline var FOR_EACH = 27;
	public static inline var MAP = 28;
	public static inline var FILTER = 29;
	public static inline var SOME = 30;
	public static inline var EVERY = 31;
	public static inline var REDUCE = 32;
	public static inline var FIND = 33;
	public static inline var FIND_INDEX = 34;
	// (built-ins that neither throw nor run code where their arguments are primitives, and their receiver a string for
	// STR_PRIMS; and Object.keys, Object.assign and RegExp's test on what they only read and write: runLeaf)
	static inline var PRIMS = 40;
	static inline var STR_PRIMS = 41;
	static inline var KEYS = 42;
	static inline var ASSIGN = 43;
	static inline var TEST = 44;
	public static inline var MAP_DELETE = 45;
	static inline var SET_DELETE = 46;
	static inline var STR_SLICE = 47;
	static inline var STR_SUBSTRING = 48;
	static inline var ARR_SEARCH = 49;

	static inline function strOp(id:Int):Bool
		return id == STR_SLICE || id == STR_SUBSTRING;

	// (slice and substring of a flat string by numbers: no boxes and no list of arguments, which cost them more than
	// the copy)
	static function runSlice(id:Int, stack:Refs, argc:Int, argStart:Int, dst:Int, isMethod:Bool):Bool {
		var nums = Slots.nums, tags = Slots.tags;
		if (!isMethod || tags[argStart - 2] || argc < 1 || argc > 2 || !tags[argStart] || argc == 2 && !tags[argStart + 1]) return false;
		var self:Dynamic = stack[argStart - 2];
		if (!Std.isOfType(self, String)) return false;
		var s:String = self, n:Float = s.length;
		inline function int(v:Float):Float return v != v ? 0 : v < 0 ? Math.fceil(v) : Math.ffloor(v);
		var a = int(nums[argStart]), b = argc == 2 ? int(nums[argStart + 1]) : n;
		var from = 0.0, to = 0.0;
		if (id == STR_SLICE) {
			from = a < 0 ? Math.max(n + a, 0) : Math.min(a, n);
			to = b < 0 ? Math.max(n + b, 0) : Math.min(b, n);
			if (to < from) to = from;
		} else {
			a = Math.max(0, Math.min(a, n));
			b = Math.max(0, Math.min(b, n));
			from = Math.min(a, b);
			to = Math.max(a, b);
		}
		tags[dst] = false;
		stack[dst] = s.substring(Std.int(from), Std.int(to));
		return true;
	}

	static inline function mapOp(id:Int):Bool
		return id >= MAP_GET && id <= SET_ADD || id == MAP_DELETE || id == SET_DELETE;

	// one of them called, its arguments from argStart on and its value put at dst: false where it is not for these
	static function runFast(f:Frame, id:Int, argc:Int, argStart:Int, pc:Int, dst:Int, isMethod:Bool):Bool {
		var stack = f == null ? Slots.refs : f.S, nums = Slots.nums, tags = Slots.tags;
		var isNum = argc > 0 && tags[argStart], n = isNum ? nums[argStart] : 0.0;
		inline function num(v:Float):Bool {
			tags[dst] = true;
			nums[dst] = v;
			return true;
		}
		inline function ref(v:Dynamic):Bool {
			tags[dst] = false;
			stack[dst] = v;
			return true;
		}
		if (id > FIND_INDEX) return false;
		if (id >= FOR_EACH) {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!isMethod || tags[argStart - 2]) return false;
			var arrObj:Dynamic = stack[argStart - 2];
			if (!Std.isOfType(arrObj, JsArray)) return false;
			return helder.js.eval.jit.SlotsJit.runArrayHof(f, id, cast arrObj, argc, argStart, dst);
			#else
			return false;
			#end
		}
		if (id >= IS) {
			if (id >= SQRT) {
				if (argc != 1 || !isNum) return false;
				return switch id {
					case SQRT: num(Math.sqrt(n));
					case ABS: num(Math.abs(n));
					case FLOOR: num(Math.ffloor(n));
					case CEIL: num(Math.fceil(n));
					case ROUND: num(helder.js.Numbers.round(n));
					case SIN: num(Math.sin(n));
					case COS: num(Math.cos(n));
					case LOG: num(Math.log(n));
					case IS_NAN: ref(n != n);
					case _: ref(n - n == 0);
				}
			}
			if (id == IS_ARRAY) {
				var v:Dynamic = argc == 0 || isNum ? null : stack[argStart];
				if (Std.isOfType(v, JsObject) && (v : JsObject).bits & JsObject.PROXY != 0) return false;
				return ref(Std.isOfType(v, JsArray));
			}
			if ((id == MAX || id == MIN) && argc != 2) {
				var r = id == MAX ? Math.NEGATIVE_INFINITY : Math.POSITIVE_INFINITY, nan = false;
				for (i in argStart...argStart + argc) {
					if (!tags[i]) return false;
					var m = nums[i];
					if (m != m) nan = true;
					else if (m == r ? m == 0 && (id == MAX) == (1 / m > 0) : (m > r) == (id == MAX)) r = m;
				}
				return num(nan ? Math.NaN : r);
			}
			if (argc != 2) return false;
			var bothNum = isNum && tags[argStart + 1], m = bothNum ? nums[argStart + 1] : 0.0;
			if (id == IS) {
				if (!bothNum) {
					if (isNum != tags[argStart + 1]) return ref(false);
					var a:Dynamic = boxAt(stack, nums, tags, argStart), b:Dynamic = boxAt(stack, nums, tags, argStart + 1);
					return ref(Lib.same(a, b) || Seed.strictEq(a, b));
				}
				return ref(n == m ? n != 0 || 1 / n == 1 / m : n != n && m != m);
			}
			if (!bothNum) return false;
			// (a zero's sign: 0 is more than -0)
			return num(id == POW ? Seed.power(n, m) : n == m ? (n != 0 ? n : id == MAX ? n + m : -(-n - m)) : n != n || m != m ? Math.NaN : (n > m) == (id == MAX) ? n : m);
		}
		if (!isMethod || tags[argStart - 2]) return false;
		var self:Dynamic = stack[argStart - 2];
		switch id {
			case CALL | APPLY:
				// fn.call(self, ...args): fn, call, self, args... as self, fn, args...
				if (!Std.isOfType(self, JsFunction)) return false;
				if (id == CALL && argc == 2 && (self : JsFunction).fast == HAS_OWN && !isNum && !tags[argStart + 1]) {
					var has = hasOwn(stack[argStart], stack[argStart + 1]);
					if (has >= 0) return ref(has == 1);
				}
				var count = argc - 1;
				if (id == APPLY) {
					count = argc < 2 ? 0 : spread(stack, nums, tags, argStart + 1, argc > 2);
					if (count < 0) return false;
				}
				if (argc == 0) {
					tags[argStart - 1] = false;
					stack[argStart - 1] = Lib.undef();
					count = 0;
				} else copySlot(stack, nums, tags, argStart - 1, argStart);
				tags[argStart] = false;
				stack[argStart] = self;
				// (a list's elements may be past the frame's end: a call that moves them starts after)
				var was = top, end = argStart + 1 + count;
				if (end > top) top = end;
				jitSlotsCall(f, count, argStart + 1, pc, true);
				top = was;
				copySlot(stack, nums, tags, dst, argStart - 1);
				return true;
			case HAS_OWN:
				var has = argc == 0 || isNum ? -1 : hasOwn(self, stack[argStart]);
				return has >= 0 && ref(has == 1);
			case CHAR_CODE_AT:
				if (!isNum || !Kind.string(self)) return false;
				var i = Std.int(n), s:String = cast self;
				return i == n && i >= 0 && i < s.length && num(StringTools.fastCodeAt(s, i));
			case PUSH | POP:
				if (!Std.isOfType(self, JsArray)) return false;
				var a:JsArray = cast self, push = id == PUSH;
				if (argc != (push ? 1 : 0) || a.bits != 0 || a.shape != Shapes.array || !a.lengthWritable || a.proto != Builtins.ArrayProto || !jitCleanArrayProto()) return false;
				// (a small array's storage made room for 8 at once, not 2, then 4, then 8: compiled code pushes into the
				// room without leaving, this path taken once a growth, not once a doubling)
				inline function room<T>(xs:Array<T>):Void {
					var k = xs.length;
					if (k < 8) {
						xs.resize(8);
						xs.resize(k);
					}
				}
				if (a.nums != null) {
					if (push) {
						if (isNum) {
							room(a.nums);
							a.nums.push(n);
						}
						else if (a.nums.length == 0 && a.length == 0) {
							a.items = [boxAt(stack, nums, tags, argStart)];
							a.length = 1;
							return num(1);
						} else return false;
						return num(a.length = a.nums.length);
					}
					if (a.nums.length > 0) {
						var last = a.nums.pop();
						a.length = a.nums.length;
						return num(last);
					}
				} else {
					if (a.items.length != a.length) return false;
					if (push) {
						room(a.items);
						a.items.push(boxAt(stack, nums, tags, argStart));
						return num(a.length = a.items.length);
					}
					if (a.items.length > 0) {
						var last:Dynamic = a.items[a.items.length - 1];
						if (Lib.same(last, Lib.hole)) return false;
						a.items.pop();
						a.length = a.items.length;
						storeVal(stack, nums, tags, dst, last);
						return true;
					}
				}
				return ref(Lib.undef());
			case _:
				return false;
		}
	}

	// a call compiled code makes without a Frame of one of them that neither throws nor runs code (not call, apply and
	// the arrays' with a callback): false where it is not one, or where it might
	public static function jitCallFrameless(argc:Int, argStart:Int, isMethod:Bool):Bool {
		var S = Slots.refs;
		if (Slots.tags[argStart - 1] || fastFor != Builtins.ArrayProto) return false;
		var fn:Dynamic = S[argStart - 1];
		if (!Std.isOfType(fn, JsFunction)) return false;
		var jfn:JsFunction = fn, id = jfn.fast;
		if (id <= APPLY || id >= FOR_EACH && id <= FIND_INDEX || jfn.code != null || jfn.boundFn != null || jfn.bits & JsObject.PROXY != 0) return false;
		var dst = isMethod ? argStart - 2 : argStart - 1;
		if (mapOp(id)) return runMap(id, S, argc, argStart, dst, isMethod);
		if (strOp(id)) {
			if (runSlice(id, S, argc, argStart, dst, isMethod)) return true;
			id = STR_PRIMS;
		}
		if (id < FOR_EACH && runFast(null, id, argc, argStart, 0, dst, isMethod)) return true;
		return runLeaf(jfn, id >= MAX && id <= IS_FINITE ? PRIMS : id == CHAR_CODE_AT ? STR_PRIMS : id, argc, argStart, dst, isMethod);
	}

	// (a value ToNumber and ToString take without running code or throwing)
	static inline function primitive(v:Dynamic):Bool
		return v == null || Kind.string(v) || Kind.number(v) || Kind.bool(v) || Std.isOfType(v, StrRope) || Lib.same(v, Lib.undef());

	// one of the built-ins of PRIMS and on, called with what it takes without running code or throwing: false where not
	static function runLeaf(jfn:JsFunction, id:Int, argc:Int, argStart:Int, dst:Int, isMethod:Bool):Bool {
		if (id < PRIMS || argc > 3) return false;
		var S = Slots.refs, N = Slots.nums, T = Slots.tags, u = Lib.undef();
		var self:Dynamic = isMethod ? boxAt(S, N, T, argStart - 2) : u;
		inline function arg(i:Int):Dynamic return i < argc ? boxAt(S, N, T, argStart + i) : u;
		switch id {
			case PRIMS | STR_PRIMS:
				if (id == STR_PRIMS && !Kind.string(self)) return false;
				for (i in 0...argc) if (!T[argStart + i] && !primitive(S[argStart + i])) return false;
				// (String.fromCodePoint's RangeError: its code points whole numbers up to 0x10ffff, or the Frame's way)
				if (Lib.same(jfn, fromCodePointFn)) for (k in 0...argc) {
					var x = N[argStart + k];
					if (!T[argStart + k] || x != Math.ffloor(x) || !(x >= 0 && x <= 0x10ffff)) return false;
				}
				// (Number(x), parse5's Number(cp > 0xffff): no list of its arguments, no box)
				if (argc == 1 && Lib.same(jfn, numberFn)) {
					var x = T[argStart] ? N[argStart] : Seed.numeric(S[argStart]);
					T[dst] = true;
					N[dst] = x;
					return true;
				}
			// (an array's search by === or SameValueZero: no code of its runs where Array.prototype and Object.prototype
			// have no elements for its holes and its start is a number)
			case ARR_SEARCH:
				if (!isMethod || !Std.isOfType(self, JsArray) || (self : JsObject).bits & JsObject.PROXY != 0 || argc > 2 || argc == 2 && !T[argStart + 1] || !jitCleanArrayProto()) return false;
			case KEYS:
				var o:Dynamic = arg(0);
				if (!Std.isOfType(o, JsObject)) return false;
				var obj:JsObject = o;
				if (obj.bits & JsObject.PROXY != 0 || obj.form != Form.PLAIN && obj.form != Form.ARRAY || obj.layout != null) return false;
			case ASSIGN:
				if (!Objects.assignsQuietly(arg(0), arg(1), arg(2), argc)) return false;
			case TEST:
				if (!Regex.pristine(self) || !Kind.number((self : JsObject).s0) || argc > 0 && !T[argStart] && !primitive(S[argStart])) return false;
			case _:
				return false;
		}
		inline function call():Dynamic return jfn.fixed != null ? jfn.fixed(self, arg(0), arg(1), arg(2)) : jfn.native(self, [for (i in 0...argc) arg(i)], u);
		// (test's backtracking RangeError: a match that throws changes nothing, so the frame path runs it again and throws)
		var r:Dynamic = if (id == TEST) try call() catch (_:Dynamic) return false else call();
		storeVal(S, N, T, dst, r);
		return true;
	}

	// (SlotsJit's call stub's for a method whose fast number is a Map's or a Set's)
	public static function jitMap(argc:Int, argStart:Int):Bool {
		if (fastFor != Builtins.ArrayProto) return false;
		var jfn:JsFunction = cast Slots.refs[argStart - 1];
		return runMap(jfn.fast, Slots.refs, argc, argStart, argStart - 2, true);
	}

	// (a Map's or a Set's, by a string or an integer)
	static function runMap(id:Int, stack:Refs, argc:Int, argStart:Int, dst:Int, isMethod:Bool):Bool {
		var nums = Slots.nums, tags = Slots.tags;
		if (!isMethod || tags[argStart - 2] || !Std.isOfType(stack[argStart - 2], JsMap)) return false;
		var m:JsMap = cast stack[argStart - 2], isInt = argc > 0 && tags[argStart], n = isInt ? nums[argStart] : 0.0, i = Std.int(n);
		// (an object its own key: parse5's formattingSlots and its elements)
		var obj = argc > 0 && !isInt && Std.isOfType(stack[argStart], JsObject);
		if (m.weak || m.isSet != (id == SET_HAS || id == SET_ADD || id == SET_DELETE) || argc != (id == MAP_SET ? 2 : 1) || (isInt ? n < -2147483648.0 || n > 2147483647.0 || i != n : !obj && !Kind.string(stack[argStart]))) return false;
		if (obj) {
			var k:Dynamic = stack[argStart];
			if (id == MAP_GET) {
				var at = Collections.mapIndex(m, k);
				storeVal(stack, nums, tags, dst, at < 0 ? Lib.undef() : m.values[at]);
				return true;
			}
			tags[dst] = false;
			var r:Dynamic = switch id {
				case MAP_DELETE | SET_DELETE: (Collections.mapDelete(m, k) : Dynamic);
				case MAP_HAS | SET_HAS: (Collections.mapIndex(m, k) >= 0 : Dynamic);
				case _: (Collections.mapPut(m, k, id == SET_ADD ? k : boxAt(stack, nums, tags, argStart + 1)) : Dynamic);
			}
			stack[dst] = r;
			return true;
		}
		var s:String = isInt ? null : cast stack[argStart];
		if (id == MAP_GET) {
			var v:Dynamic = isInt ? Collections.mapGetInt(m, i) : Collections.mapGetStr(m, s);
			storeVal(stack, nums, tags, dst, v);
			return true;
		}
		tags[dst] = false;
		if (id == MAP_DELETE || id == SET_DELETE) {
			stack[dst] = Collections.mapDelete(m, isInt ? (i : Float) : (s : Dynamic));
			return true;
		}
		if (id == MAP_HAS || id == SET_HAS) {
			stack[dst] = isInt ? Collections.mapHasInt(m, i) : Collections.mapHasStr(m, s);
			return true;
		}
		var v:Dynamic = id == SET_ADD ? Lib.undef() : boxAt(stack, nums, tags, argStart + 1);
		if (isInt) Collections.mapPutInt(m, i, v) else Collections.mapPutStr(m, s, v);
		stack[dst] = m;
		return true;
	}

	// (-1: not an ordinary object and a string)
	// (a built-in compiled code calls straight, its values as they are: its fast number, -1 where it is not one or is
	// bound, a proxy, another realm's)
	static inline function pureFast(fn:Dynamic):Int {
		if (fastFor != Builtins.ArrayProto || !Std.isOfType(fn, JsFunction)) return -1;
		var j:JsFunction = fn;
		return j.code != null || j.boundFn != null || j.bits & JsObject.PROXY != 0 ? -1 : j.fast;
	}

	// o.hasOwnProperty(k) (argc 1: fn the function, self o) or hasOwnProperty.call(o, k) (argc 2: self the function):
	// 0 or 1, -1 where it is another call or might run code
	public static function jitHasOwn(fn:Dynamic, self:Dynamic, a0:Dynamic, a1:Dynamic, argc:Int):Int {
		var id = pureFast(fn);
		if (argc == 2 && id == CALL) return pureFast(self) == HAS_OWN ? hasOwn(a0, a1) : -1;
		return argc == 1 && id == HAS_OWN ? hasOwn(self, a0) : -1;
	}

	// m.get(k) of a Map and a string: the value (a number Lib.hole, the call's way, which keeps it a number), Lib.hole
	// where it is another call
	public static function jitMapGet(fn:Dynamic, m:Dynamic, k:Dynamic):Dynamic {
		if (pureFast(fn) != MAP_GET || !Std.isOfType(m, JsMap) || !Kind.string(k)) return Lib.hole;
		var map:JsMap = m;
		if (map.weak || map.isSet) return Lib.hole;
		var v:Dynamic = Collections.mapGetStr(map, k);
		return Kind.number(v) ? Lib.hole : v;
	}

	static function hasOwn(self:Dynamic, k:Dynamic):Int {
		if (!Std.isOfType(self, JsObject) || !Kind.string(k)) return -1;
		var o:JsObject = cast self;
		if (o.form != Form.PLAIN || o.bits & JsObject.PROXY != 0 || o.layout != null) return -1;
		return o.shape.slotOf(cast k) >= 0 ? 1 : 0;
	}

	// an apply's list at `at`, its elements there instead: how many, -1 where it is not a plain one
	static function spread(stack:Refs, nums:Nums, tags:Tags, at:Int, more:Bool):Int {
		if (more || tags[at]) return -1;
		var list:Dynamic = stack[at];
		if (list == null || Lib.same(list, Lib.undef())) return 0;
		if (Std.isOfType(list, JsArguments)) {
			var a:JsArguments = cast list, n = a.count;
			if (a.shape != a.made || a.getSlot(n) != n || at + n > Slots.end) return -1;
			for (i in 0...n) storeVal(stack, nums, tags, at + i, a.getSlot(i));
			return n;
		}
		if (!Std.isOfType(list, JsArray)) return -1;
		var a:JsArray = cast list;
		if (a.bits & JsObject.PROXY != 0 || a.length > 1024 || at + a.length > Slots.end) return -1;
		var n = Std.int(a.length);
		if (a.nums != null) {
			if (a.nums.length != n) return -1;
			for (i in 0...n) {
				tags[at + i] = true;
				nums[at + i] = a.nums[i];
			}
			return n;
		}
		var items = a.items;
		if (items.length != n) return -1;
		for (x in items) if (Lib.same(x, Lib.hole)) return -1;
		for (i in 0...n) storeVal(stack, nums, tags, at + i, items[i]);
		return n;
	}


	static function callFromLib(fn:JsFunction, self:Dynamic, args:Array<Dynamic>, target:Dynamic):Dynamic
		return call(fn, fn.code, self, args, target);

	static function callFixedFromLib(fn:JsFunction, self:Dynamic, argc:Int, a0:Dynamic, a1:Dynamic, a2:Dynamic):Dynamic
		return callFixed(fn, self, argc, a0, a1, a2, null);

	static function callFixed4FromLib(fn:JsFunction, self:Dynamic, a0:Dynamic, a1:Dynamic, a2:Dynamic, a3:Dynamic):Dynamic
		return callFixed(fn, self, 4, a0, a1, a2, a3);

	static function callFixed(fn:JsFunction, self:Dynamic, argc:Int, a0:Dynamic, a1:Dynamic, a2:Dynamic, a3:Dynamic):Dynamic {
		var c:Closure = fn.code;
		var b = c.code;
		if (b.code == null) Resolve.ensureCompiled(b);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 0 || b.jitState == 4 || b.jitState == 6) helder.js.eval.jit.Jit.tryCompile(b);
		#end
		if (c.realm != currentRealm || b.funcKind != FuncKind.NORMAL || b.needArgs || top + size(b) > Slots.end) {
			var args = [a0, a1, a2, a3];
			args.resize(argc);
			return call(fn, c, self, args, Lib.undef());
		}
		if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
		self = thisOf(b, self);
		var given = argc < b.argCount ? argc : b.argCount, base = top;
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		if (given > 0) storeVal(S, N, T, base, a0);
		if (given > 1) storeVal(S, N, T, base + 1, a1);
		if (given > 2) storeVal(S, N, T, base + 2, a2);
		if (given > 3) storeVal(S, N, T, base + 3, a3);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 1 && helder.js.eval.jit.Jit.tryRun(b, N, T, base, argc, c.refs)) {
			return helder.js.eval.jit.Jit.outUndef ? Lib.undef() : (helder.js.eval.jit.Jit.outNum : Dynamic);
		}
		// (its value at base, past the caller's)
		if (ranLeaf(b, c, self, base, argc, base)) return T[base] ? (N[base] : Dynamic) : S[base];
		#end
		var nf = enter(fn, c, b, base, argc, self, Lib.undef(), null);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 5 || b.jitState == 7) {
			var prevActive = activeDepth;
			var caller = prevActive >= 0 ? frames[prevActive] : current;
			if (nf.caller != caller) nf.caller = caller;
			activeDepth = nf.depth;
			try {
				if (helder.js.eval.jit.SlotsJit.runAlways(nf)) {
					activeDepth = prevActive;
					top = nf.savedTop;
					depth = nf.depth;
					return helder.js.eval.jit.SlotsJit.outIsNum ? (helder.js.eval.jit.SlotsJit.outNum : Dynamic) : helder.js.eval.jit.SlotsJit.outVal;
				}
			} catch (e:Dynamic) {
				// (what threw may be in a function it called, whose catches come first)
				var at = activeDepth;
				activeDepth = prevActive;
				var r:Dynamic = exec(nf, true, e, at);
				top = nf.savedTop;
				depth = nf.depth;
				return r;
			}
			activeDepth = prevActive;
		}
		#end
		return run(nf);
	}

	public static function make(b:Code, refs:Vector<Ref>):JsFunction {
		if (Lib.runCode == null) {
			Lib.runCode = callFromLib;
			Lib.runCodeFixed = callFixedFromLib;
			Lib.runCodeFixed4 = callFixed4FromLib;
			Lib.sloppy = f -> {
				var c:Closure = f.code;
				return !c.code.strict;
			};
			Builtins.sourceOf = f -> f.code == null ? null : (f.code : Closure).code.sourceText();
		}
		var kind = b.isClassConstructor ? (b.isDerivedClassConstructor ? JsFunction.DERIVED : JsFunction.BASE) : b.isConstructor ? JsFunction.PLAIN : JsFunction.METHOD;
		var fn = new JsFunction(b.funcKind == FuncKind.NORMAL ? Builtins.FunctionProto : Functions.proto(b.funcKind), kind, b.name, b.definedArgCount);
		fn.code = new Closure(b, refs);
		return fn;
	}

	static inline function closure(b:Code, f:Frame):JsFunction
		return closureOf(b, f.c, f.S, f.base);

	static function closureOf(b:Code, c:Closure, S:Refs, base:Int):JsFunction {
		var cvs = b.closureVars, n = cvs.length;
		var refs = n == 0 ? EMPTY_REFS : new Vector<Ref>(n);
		if (n > 0) {
			var argCount = c.code.argCount, parentRefs = c.refs;
			var i = 0;
			while (i < n) {
				var cv = cvs[i];
				refs[i] = cv.isLocal ? cast S[base + (cv.isArg ? cv.varIdx : argCount + cv.varIdx)] : parentRefs[cv.varIdx];
				i++;
			}
		}
		if (b.funcKind == FuncKind.NORMAL && Lib.runCode != null) {
			var kind = b.isClassConstructor ? (b.isDerivedClassConstructor ? JsFunction.DERIVED : JsFunction.BASE) : b.isConstructor ? JsFunction.PLAIN : JsFunction.METHOD;
			var fn = new JsFunction(Builtins.FunctionProto, kind, b.name, b.definedArgCount);
			if (n == 0) {
				var ec:Closure = cast b.emptyClosure;
				if (ec == null || ec.realm != currentRealm) {
					ec = new Closure(b, EMPTY_REFS);
					b.emptyClosure = ec;
				}
				fn.code = ec;
			} else {
				fn.code = new Closure(b, refs);
			}
			return fn;
		}
		var fn = make(b, refs);
		if (b.funcKind == FuncKind.GENERATOR || b.funcKind == FuncKind.ASYNC_GENERATOR) {
			// (a generator function's prototype: what its generators inherit from)
			var p = new JsObject(b.funcKind == FuncKind.GENERATOR ? Async.GeneratorProto : Promises.AsyncGeneratorProto);
			fn.setOwn("prototype", p, Attr.HIDDEN | Attr.LOCKED);
		}
		return fn;
	}

	// (the first slot no frame holds)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_top")
	#end
	static var top = 0;

	static inline function size(b:Code):Int return b.localCount + b.maxStack;

	// f with room for n more slots: the first call's, and one deep in others
	static function room(n:Int, f:() -> Dynamic):Dynamic {
		if (Slots.end > 0) return Slots.with(top, n, f);
		var r:Dynamic = Slots.with(top, n, f);
		// (no frame keeps what the code that ended used)
		for (i in 0...frames.length) {
			var fr = frames[i];
			if (fr == null) break;
			if (fr.c != null) Slots.clear(fr.base, size(fr.c.code));
			else if (fr.fn == null && fr.self == null && fr.caller == null) continue;
			fr.fn = null;
			fr.c = null;
			fr.self = null;
			fr.newTarget = null;
			fr.args = null;
			fr.caller = null;
		}
		highDepth = 0;
		return r;
	}

	// (frames by call depth, reused: no object per call)
	static var frames:Vector<Frame> = new Vector<Frame>(MAX_DEPTH + 16);
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_depth")
	#end
	static var depth = 0;
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_high_depth")
	#end
	static var highDepth = 0;

	public static inline function jitFrames():Vector<Frame> return frames;

	public static function jitEnsureFrames(n:Int):Void {
		for (i in 0...n) {
			if (frames[i] == null) {
				var fr = new Frame();
				fr.depth = i;
				frames[i] = fr;
			}
		}
	}

	// a call's frame from `base`, where its `argc` arguments are
	static inline function enter(fn:JsFunction, c:Closure, b:Code, base:Int, argc:Int, self:Dynamic, target:Dynamic, args:Array<Dynamic>):Frame {
		var n = b.localCount, S = Slots.refs, T = Slots.tags, u = Lib.undef();
		for (i in (argc < b.argCount ? argc : b.argCount)...n) {
			T[base + i] = false;
			S[base + i] = u;
		}
		var d = depth++;
		if (depth > highDepth) highDepth = depth;
		var f = frames[d];
		if (f == null) {
			frames[d] = f = new Frame();
			f.depth = d;
		}
		f.set(fn, c, base, self, target, args);
		f.savedTop = top;
		top = base + n + b.maxStack;
		return f;
	}

	// (thrown, exec has put back top, depth and current)
	static inline function run(f:Frame):Dynamic {
		var r:Dynamic = exec(f, false, null);
		top = f.savedTop;
		depth = f.depth;
		return r;
	}

	// (a sloppy function's this: the global object for none, an object for a primitive)
	static inline function thisOf(b:Code, self:Dynamic):Dynamic
		return b.strict || b.isArrow ? self : self == null || Lib.same(self, Lib.undef()) ? global() : Lib.isObject(self) ? self : Lib.toObject(self);

	static inline function receiver(b:Code, self:Dynamic, target:Dynamic, constructing:Bool):Dynamic
		return !constructing || b.isDerivedClassConstructor ? thisOf(b, self)
			: b.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto))
			: new JsObject(Lib.protoFrom(target, Builtins.ObjectProto));

	// a call from outside the loop (a built-in's, compiled code's): its arguments as a list
	public static function call(fn:JsFunction, c:Closure, self:Dynamic, args:Array<Dynamic>, target:Dynamic):Dynamic {
		if (c.realm != currentRealm) return withRealm(c.realm, () -> call(fn, c, self, args, target));
		var b = c.code, u = Lib.undef();
		if (b.code == null) Resolve.ensureCompiled(b);
		if (top + size(b) > Slots.end) return room(size(b), () -> call(fn, c, self, args, target));
		var constructing = !Lib.same(target, u);
		self = receiver(b, self, target, constructing);
		var n = b.localCount, given = args.length < b.argCount ? args.length : b.argCount;
		if (b.funcKind == FuncKind.NORMAL) {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (b.jitState == 0 || b.jitState == 4 || b.jitState == 6) helder.js.eval.jit.Jit.tryCompile(b);
			#end
			if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
			var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags;
			for (i in 0...given) storeVal(S, N, T, base + i, args[i]);
			var r:Dynamic = run(enter(fn, c, b, base, args.length, self, target, b.needArgs ? args : null));
			return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
		}
		// (a generator or an async function: a frame of its own, kept between its turns)
		var f = new Frame();
		f.set(fn, c, 0, self, target, args);
		f.saved = new Vector<Dynamic>(n);
		for (i in 0...n) f.saved[i] = i < given ? args[i] : u;
		var step = Builtins.nativeFunction("", 3, (_, a, _) -> resume(f, a[0], a[1], Std.int(Seed.numeric(a[2]))));
		if (b.funcKind == FuncKind.ASYNC) return Promises.async(step);
		// (a generator's parameters are evaluated by the call)
		turn(f, () -> exec(f, false, null));
		var g:JsObject = b.funcKind == FuncKind.GENERATOR ? Async.generator(step) : Promises.asyncGenerator(step);
		var p = Lib.get(fn, "prototype");
		if (Lib.isObject(p)) g.proto = p;
		return g;
	}

	// (an interpreted function the loop calls itself: an ordinary one's, its
	// arguments copied from the caller's stack into its frame, no list made)
	static inline function interpreted(v:Dynamic):Bool
		return Std.isOfType(v, JsFunction) && (v : JsFunction).code != null && ((v : JsFunction).code : Closure).code.funcKind == FuncKind.NORMAL;

	static function invoke(fn:JsFunction, self:Dynamic, from:Refs, fromN:Nums, fromT:Tags, at:Int, argc:Int, target:Dynamic):Dynamic {
		var c:Closure = fn.code;
		if (c.realm != currentRealm) return withRealm(c.realm, () -> invoke(fn, self, from, fromN, fromT, at, argc, target));
		if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
		var b = c.code, u = Lib.undef();
		if (b.code == null) Resolve.ensureCompiled(b);
		if (top + size(b) > Slots.end) return room(size(b), () -> invoke(fn, self, from, fromN, fromT, at, argc, target));
		var constructing = !Lib.same(target, u);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (!constructing && b.jitState >= 0 && b.jitState != 2 && b.jitState != 5 && b.jitState != 7 && helder.js.eval.jit.Jit.tryRun(b, fromN, fromT, at, argc, c.refs)) {
			return helder.js.eval.jit.Jit.outUndef ? u : (helder.js.eval.jit.Jit.outNum : Dynamic);
		}
		#end
		self = receiver(b, self, target, constructing);
		var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags;
		for (i in 0...(argc < b.argCount ? argc : b.argCount)) {
			if (T[base + i] = fromT[at + i]) N[base + i] = fromN[at + i];
			else S[base + i] = from[at + i];
		}
		var r:Dynamic = run(enter(fn, c, b, base, argc, self, target, b.needArgs ? slice(from, fromN, fromT, at, argc) : null));
		return constructing && !b.isDerivedClassConstructor && !Lib.isObject(r) ? self : r;
	}

	// a generator's next, throw (mode 1) or return (2); an async function's turn after an await
	static function resume(f:Frame, g:Dynamic, sent:Dynamic, mode:Int):Dynamic {
		if (f.c.realm != currentRealm) return withRealm(f.c.realm, () -> resume(f, g, sent, mode));
		return turn(f, () -> {
			f.gen = g;
			if (!f.started) {
				f.started = true;
				return mode == 1 ? exec(f, true, sent) : exec(f, false, null);
			}
			if (f.stopped == 2) {
				// (a yield*'s: the code after it gives next, return and throw to the inner iterator)
				storeVal(f.S, f.N, f.T, f.sp - 1, sent);
				f.T[f.sp] = true;
				f.N[f.sp++] = mode == 0 ? 0.0 : mode == 2 ? 1.0 : 2.0;
				return exec(f, false, null);
			}
			if (mode == 1) return exec(f, true, sent);
			storeVal(f.S, f.N, f.T, f.sp - 1, sent);
			if (f.stopped == 1) {
				f.T[f.sp] = false;
				f.S[f.sp++] = mode == 2;
			}
			return exec(f, false, null);
		});
	}

	// a generator's or an async function's frame on the stack for as long as `run` takes
	static function turn(f:Frame, run:() -> Dynamic):Dynamic {
		var b = f.c.code;
		if (top + size(b) > Slots.end) return room(size(b), () -> turn(f, run));
		var base = top, S = Slots.refs, N = Slots.nums, T = Slots.tags, saved = f.saved;
		for (i in 0...saved.length) storeVal(S, N, T, base + i, saved[i]);
		f.S = S;
		f.base = base;
		f.stackBase = base + b.localCount;
		f.sp = base + saved.length;
		f.savedTop = base;
		top = base + size(b);
		var r:Dynamic = run();
		f.saved = new Vector<Dynamic>(f.sp - base);
		for (i in 0...f.saved.length) f.saved[i] = boxAt(S, N, T, base + i);
		top = base;
		return r;
	}

	// a function's arguments object: a strict one's (callee a thrower), or
	// a sloppy one's mapping its parameters' cells (callee the function)
	static function arguments(f:Frame, kind:Int):Dynamic {
		var args = f.args;
		if (kind == Special.ARGUMENTS) return new JsArguments(args, null, new Accessor(Builtins.thrower, Builtins.thrower));
		// (the parameters given: those not passed are not mapped)
		var n = f.c.code.argCount;
		var m = args.length < n ? args.length : n, refs = new Array<Ref>();
		refs.resize(m);
		for (i in 0...m) refs[i] = cast f.S[f.base + i];
		if (kind == Special.GIVEN_ARGUMENTS) return new JsArguments(args, refs, f.fn);
		MappedArguments.install();
		return new MappedArguments(new JsArguments(args, null, f.fn), refs);
	}

	static function uninitialized(b:Code, slot:Int):Dynamic {
		var name = b.names[slot];
		return Lib.error("ReferenceError", name == "this" ? "Must call super constructor in derived class before accessing 'this' or returning from derived constructor"
			: "Cannot access '" + name + "' before initialization");
	}

	static function uninitializedRef(b:Code, i:Int):Dynamic {
		var name = b.closureVars[i].name;
		return Lib.error("ReferenceError", name == "this" ? "Must call super constructor in derived class before accessing 'this' or returning from derived constructor"
			: "Cannot access '" + name + "' before initialization");
	}

	static function throwError(name:String, type:Int):Dynamic return switch type {
		case 0: Lib.error("TypeError", "Assignment to constant variable '" + name + "'");
		case 2: Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
		case 3: Lib.error("ReferenceError", "Unsupported reference to 'super'");
		case 4: Lib.error("TypeError", "The iterator does not provide a 'throw' method");
		case _: Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
	}

	// ---- the global scope: its lexical names, then the global object's properties

	public static var lexicals:Map<String, LexRef> = new Map();
	static var mainLexicals:Map<String, LexRef> = lexicals;
	// (the active worker realm, or null for the main realm)
	public static var currentRealm:Null<Realm> = null;
	// (moved when a global lexical name is made or realm changes: GlobalCache's records checked against it)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_lex_epoch")
	#end
	static var lexEpoch = 0;

	// (a fresh global scope's lexical names: a test's, a page's)
	public static function resetLexicals() {
		mainLexicals = new Map();
		if (currentRealm == null) lexicals = mainLexicals;
		lexEpoch++;
	}

	// Execute `f` inside `realm` (or the main realm if null), restoring the previous realm afterwards.
	public static function withRealm<T>(realm:Null<Realm>, f:() -> T):T {
		if (realm == currentRealm) return f();
		var prevRealm = currentRealm, prevGlobal = globalObject, prevLex = lexicals;
		currentRealm = realm;
		swap(prevRealm);
		swap(realm);
		if (realm != null) {
			globalObject = realm.global;
			lexicals = realm.lexicals;
		} else {
			globalObject = Builtins.globals.get("globalThis");
			lexicals = mainLexicals;
		}
		lexEpoch++;
		try {
			var r = f();
			currentRealm = prevRealm;
			swap(realm);
			swap(prevRealm);
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			return r;
		} catch (e:Dynamic) {
			currentRealm = prevRealm;
			swap(realm);
			swap(prevRealm);
			globalObject = prevGlobal;
			lexicals = prevLex;
			lexEpoch++;
			throw e;
		}
	}
	static inline function swap(r:Null<Realm>)
		if (r != null && r.swaps.length > 0) for (f in r.swaps) f();


	public static inline function currentGlobal():JsObject return global();

	static function globalGet(gc:GlobalCache, undef:Bool):Dynamic {
		if (gc.epoch == lexEpoch) {
			var r = gc.lex;
			if (r != null) {
				if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
				return r.box();
			}
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version) return g.getSlot(gc.slot);
		}
		var v = getVar(gc.name, undef);
		refill(gc);
		return v;
	}

	static function globalPut(gc:GlobalCache, v:Dynamic, strict:Bool, init:Bool) {
		var r = gc.lex;
		if (gc.epoch == lexEpoch && r != null && !init && !r.isConst && (r.isNum || !Lib.same(r.v, UNINIT))) {
			r.setBoxed(v);
			return;
		}
		if (gc.epoch == lexEpoch && gc.lex == null && !init) {
			var g = global(), s = g.shape;
			if (s == gc.shape && s.version == gc.version && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0) {
				g.setSlot(gc.slot, v);
				return;
			}
		}
		putVar(gc.name, v, strict, init);
		refill(gc);
	}

	// (where a global name is now: a lexical cell, a data property's slot, or neither cached)
	static function refill(gc:GlobalCache) {
		gc.epoch = lexEpoch;
		gc.lex = lexicals.get(gc.name);
		gc.shape = null;
		if (gc.lex != null) return;
		var g = global(), s = g.shape, i = s.slotOf(gc.name);
		if (i < 0 || g.layout != null || s.attrs[i] & Attr.ACCESSOR != 0) return;
		gc.shape = s;
		gc.obj = g;
		gc.slot = i;
		gc.attr = s.attrs[i];
		gc.version = s.version;
	}

	// (the global object, held: not looked up by name at each global read)
	static var globalObject:JsObject = null;
	static inline function global():JsObject return globalObject != null ? globalObject : globalObject = Builtins.globals.get("globalThis");

	static function getVar(name:String, undef:Bool):Dynamic {
		var r = lexicals.get(name);
		if (r != null) {
			if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
			return r.box();
		}
		var g = global();
		if (Lib.has(g, name)) return Lib.getKey(g, name, g);
		var n = Builtins.named == null ? null : Builtins.named(name);
		if (n != null) return n;
		return undef ? Lib.undef() : Lib.error("ReferenceError", name + " is not defined");
	}

	static function putVar(name:String, v:Dynamic, strict:Bool, init:Bool) {
		var r = lexicals.get(name);
		if (r != null) {
			if (!init) {
				if (!r.isNum && Lib.same(r.v, UNINIT)) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
				if (r.isConst) Lib.error("TypeError", "Assignment to constant variable '" + name + "'");
			}
			r.setBoxed(v);
			return;
		}
		var g = global();
		// (sloppy code makes an undeclared name the global object's property)
		if (strict && !Lib.has(g, name)) Lib.error("ReferenceError", name + " is not defined");
		if (!Lib.setResult(g, name, v, g) && strict) Lib.error("TypeError", "Cannot assign to read only property '" + name + "' of object");
	}

	static function deleteVar(name:String):Bool {
		if (lexicals.exists(name)) return false;
		var g = global();
		return !Lib.has(g, name) || Lib.removeResult(g, name);
	}

	// global code's declarations, before it runs (GlobalDeclarationInstantiation,
	// EvalDeclarationInstantiation; QuickJS's js_closure2 checks and
	// instantiate_hoisted_definitions): a sloppy direct eval's vars are its
	// caller's (a variable of the same name, else its variable object)
	static function instantiate(f:Frame, d:GlobalDecl) {
		var g = global(), refs = f.c.refs, n = d.names.length;
		// (where a sloppy direct eval's var goes: a caller's variable, its variable object, or the global object)
		function target(name:String):Dynamic {
			var cvs = f.c.code.closureVars;
			for (i in 0...cvs.length) {
				// (a catch's parameter hides it, and is not it)
				if (cvs[i].name == name && cvs[i].kind != VarKind.CATCH) return refs[i];
				if (cvs[i].name == Emitter.VAR_OBJECT) return refs[i].v;
			}
			return g;
		}
		for (i in 0...n) {
			var name = d.names[i], kind = d.kinds[i];
			if (kind >= 2) {
				if (lexicals.exists(name)) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
				var desc = g.hasOwn(name) ? Objects.descriptor(g, name) : null;
				if (desc != null && !Seed.truth(Lib.get(desc, "configurable"))) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
				continue;
			}
			var t = target(name);
			if (t != g) continue;
			if (lexicals.exists(name)) Lib.error("SyntaxError", "Identifier '" + name + "' has already been declared");
			var desc = g.hasOwn(name) ? Objects.descriptor(g, name) : null;
			if (kind == 1) {
				// (CanDeclareGlobalFunction)
				if (desc == null ? !g.extensible : !Seed.truth(Lib.get(desc, "configurable"))
					&& (Lib.has(desc, "get") || !Seed.truth(Lib.get(desc, "writable")) || !Seed.truth(Lib.get(desc, "enumerable"))))
					Lib.error("TypeError", "Cannot define global function '" + name + "'");
			} else if (desc == null && !g.extensible) Lib.error("TypeError", "Cannot define global variable '" + name + "'");
		}
		for (i in 0...n) {
			var name = d.names[i], kind = d.kinds[i];
			if (kind >= 2) {
				lexicals.set(name, new LexRef(UNINIT, kind == 3));
				lexEpoch++;
				continue;
			}
			var t:Dynamic = target(name), v:Dynamic = kind == 1 ? closure(f.c.code.consts[d.pool[i]], f) : Lib.undef();
			if (Std.isOfType(t, Ref)) {
				if (kind == 1) {
					var tr:Ref = cast t;
					tr.isNum = false;
					tr.v = v;
				}
				continue;
			}
			var o:JsObject = t, own = o.hasOwn(name);
			if (kind == 1) {
				var configurable = !own || Seed.truth(Lib.get(Objects.descriptor(o, name), "configurable"));
				// (CreateGlobalFunctionBinding: an eval's are configurable)
				if (configurable) Lib.defineOwn(o, name, v, d.isEval ? 0 : Attr.LOCKED);
				else Lib.setResult(o, name, v, o);
			} else if (!own && o.extensible) Lib.defineOwn(o, name, v, d.isEval ? 0 : Attr.LOCKED);
		}
	}

	// ---- with, and a sloppy function's variables made by eval

	// (a with's object: a name it has unless Symbol.unscopables hides it)
	static function withHas(o:Dynamic, name:String, isWith:Bool):Bool {
		if (!Lib.has(o, name)) return false;
		if (!isWith) return true;
		var u = Lib.get(o, Symbols.wellKnown("unscopables").key);
		return !(Lib.isObject(u) && Seed.truth(Lib.get(u, name)));
	}

	// ---- direct eval: eval named so, the intrinsic one, given a string

	public static var intrinsicEval:Dynamic = null;
	public static var dynamicImport:(Dynamic, String) -> Dynamic = null;

	// a module's function declaration, its closure the module's cells (Modules)
	public static function moduleFunction(b:Code, module:Closure):JsFunction
		return closureOf(b, module, Slots.refs, 0);

	public static var direct:(String, EvalScope, Vector<Ref>) -> Dynamic = null;

	static function evalCall(f:Frame, fn:Dynamic, args:Array<Dynamic>, scope:EvalScope):Dynamic {
		if (fn != intrinsicEval || intrinsicEval == null) return Lib.call(fn, Lib.undef(), args);
		var src = Lib.arg(args, 0);
		if (!Kind.string(src)) return src;
		var n = scope.sources.length;
		var refs = new Vector<Ref>(n);
		for (i in 0...n) {
			var s = scope.sources[i];
			refs[i] = s >= 0 ? f.S[f.base + s] : f.c.refs[-1 - s];
		}
		return direct(src, scope, refs);
	}

	static function propKey(v:Dynamic):Dynamic return Lib.isNumber(v) || Kind.string(v) ? v : Lib.key(v);

	public static function setName(f:Dynamic, name:String) {
		if (!Std.isOfType(f, JsFunction)) return;
		var fn:JsFunction = f;
		if (!fn.hasOwn("name")) fn.name = name;
	}

	static function defineMethod(f:Frame, obj:Dynamic, k:Dynamic, fn:Dynamic, flags:Int) {
		if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null && ((fn : JsFunction).code : Closure).code.needHomeObject) setHome(fn, obj);
		Lib.defineMethod(obj, k, fn, flags & 3, flags & 4 != 0);
	}

	// (a function of no captures shares its code's closure: one evaluation's
	// home, a private method's brand, is not another's)
	static function setHome(fn:JsFunction, home:Dynamic) {
		var c:Closure = fn.code;
		if (c == c.code.emptyClosure) fn.code = c = new Closure(c.code, EMPTY_REFS);
		c.home = home;
	}

	static function append(arr:Dynamic, idx:Dynamic, source:Dynamic):Float {
		var i:Float = idx;
		// (a plain array's elements, iterated as they are, onto an array literal's plain ones without holes up to i:
		// its storage copied)
		if (Std.isOfType(arr, JsArray) && Std.isOfType(source, JsArray) && Lib.arrayIteration(source)) {
			var a:JsArray = arr, from:JsArray = source;
			if (a.shape == Shapes.array && a.bits == 0 && a.extensible && a.length == i) {
				var an = a.nums, fn = from.nums;
				if (fn != null && fn.length == from.length && an != null && an.length == i) {
					a.nums = an.length == 0 ? fn.copy() : an.concat(fn);
					a.length = a.nums.length;
					return a.length;
				}
				if (fn == null && from.items.length == from.length && (an != null ? an.length == 0 && i == 0 : a.items.length == i)) {
					var fi = from.items, dense = true;
					for (x in fi) if (Lib.same(x, Lib.hole)) {
						dense = false;
						break;
					}
					if (dense) {
						a.items = an != null ? fi.copy() : a.items.concat(fi);
						a.length = a.items.length;
						return a.length;
					}
				}
			}
		}
		var list = Lib.toList(source);
		if (Std.isOfType(arr, JsArray)) {
			var a:JsArray = arr;
			if (a.shape == Shapes.array && a.bits == 0 && a.extensible && a.length == i && a.nums == null && a.items.length == i) {
				for (v in list) a.items.push(v);
				a.length = a.items.length;
				return a.length;
			}
		}
		for (v in list) {
			Lib.defineOwn(arr, Seed.numberText(i), v);
			i++;
		}
		return i;
	}

	public static function copyDataProperties(target:Dynamic, source:Dynamic, excluded:Dynamic) {
		if (excluded == null || Lib.same(excluded, Lib.undef())) {
			Lib.assignSpread(target, source);
			return;
		}
		if (source == null || Lib.same(source, Lib.undef())) return;
		var o = Lib.toObject(source);
		for (k in Objects.ownPropertyKeys(o)) if (!Lib.hasOwnKey(excluded, k) && Lib.enumerableOwn(o, k)) Lib.defineOwn(target, k, Lib.getKey(o, k, o));
	}

	// (strict code throws where sloppy code's delete answers false)
	static function deleteProperty(o:Dynamic, k:Dynamic, strict:Bool):Bool {
		if (o == null || Lib.same(o, Lib.undef())) Lib.error("TypeError", "Cannot convert undefined or null to object");
		if (!Lib.isObject(o)) return true;
		var key = Lib.key(k);
		if (Lib.removeResult(o, key)) return true;
		return strict ? Lib.error("TypeError", "Cannot delete property '" + key + "' of " + Lib.describe(o)) : false;
	}

	// a sloppy assignment to a property: nothing where it can't be written,
	// a primitive's dropped (strict code's is Lib.put's, which throws)
	static function sloppyPut(o:Dynamic, k:Dynamic, v:Dynamic) {
		if (o == null || Lib.same(o, Lib.undef())) Lib.put(o, k, v);
		if (!Lib.isObject(o)) return;
		var obj:JsObject = o;
		if (Lib.isNumber(k) && obj.form == Form.ARRAY) {
			var a:JsArray = cast o, i:Float = k;
			if (i >= 0 && i < a.length && i == Std.int(i) && obj.extensible && !Lib.same(Lib.get(a, i), Lib.hole) && a.attr(Seed.numberText(i)) == 0) {
				Lib.put(o, k, v);
				return;
			}
		}
		Lib.setResult(obj, Lib.key(k), v, obj);
	}

	static function forInNext(e:ForIn):Dynamic {
		while (e.i < e.keys.length) {
			var k = e.keys[e.i++];
			if (e.shape != null && (e.obj : JsObject).shape == e.shape || Lib.has(e.obj, k)) return k;
		}
		return UNINIT;
	}

	static function steps(next:Dynamic):Bool {
		for (f in Builtins.stepping) if (Lib.same(f, next)) return true;
		return false;
	}

	// an iterator's next value, or UNINIT where it is over; an iterator that
	// ended or threw is undefined on the stack from then on: not closed again
	static function iterNext(stack:Refs, at:Int):Dynamic {
		var it = stack[at];
		// (over already: no more next calls)
		if (Lib.same(it, Lib.undef())) return UNINIT;
		try {
			// (a built-in's own next: no result object)
			if (Std.isOfType(it, JsIterator) && steps(stack[at + 1])) {
				var i:JsIterator = cast it;
				var v:Dynamic = i.finished ? Lib.finished : Builtins.iteratorStep(i);
				if (!Lib.same(v, Lib.finished)) return v;
				i.finished = true;
				stack[at] = Lib.undef();
				return UNINIT;
			}
			var r = Lib.call(stack[at + 1], it, []);
			if (!Lib.isObject(r)) Lib.error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
			if (Seed.truth(Lib.getNamed(r, "done"))) {
				stack[at] = Lib.undef();
				return UNINIT;
			}
			return Lib.getNamed(r, "value");
		} catch (e:Dynamic) {
			stack[at] = Lib.undef();
			throw e;
		}
	}

	static var brands = 0;
	static inline var BRAND = "\x00#brand@";

	static function privateSymbol(name:String):String return "\x00" + name + "@" + (brands++);

	// a class's brand, kept on the object its private methods are defined with (its prototype, or itself)
	static function brandOf(home:Dynamic, make:Bool):String {
		if (Lib.isObject(home) && Lib.privateHas(home, BRAND)) return Lib.privateGet(home, BRAND);
		if (!make) return null;
		var key = privateSymbol("#brand");
		Lib.privateDefine(home, BRAND, key, 3);
		return key;
	}

	static function addBrand(obj:Dynamic, home:Dynamic) {
		var key = brandOf(home, true);
		if (obj == null) return;
		if (Lib.privateHas(obj, key)) Lib.error("TypeError", "Cannot initialize private methods of class twice on the same object");
		Lib.privateDefine(obj, key, true, 3);
	}

	static function hasBrand(obj:Dynamic, fn:Dynamic):Bool {
		var c:Closure = (fn : JsFunction).code;
		var key = brandOf(c.home, false);
		return key != null && Lib.isObject(obj) && Lib.privateHas(obj, key);
	}

	static function defineClass(f:Frame, parent:Dynamic, b:Code, name:String, heritage:Bool):JsFunction {
		var protoParent:JsObject = Builtins.ObjectProto, ctorParent:JsObject = Builtins.FunctionProto;
		if (heritage) {
			if (parent == null) protoParent = null;
			else {
				if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Class extends value " + Lib.describe(parent) + " is not a constructor or null");
				var pp:Dynamic = Lib.get(parent, "prototype");
				if (pp != null && !Lib.isObject(pp)) Lib.error("TypeError", "Class extends value does not have valid prototype property " + Seed.text(pp));
				protoParent = pp;
				ctorParent = parent;
			}
		}
		var ctor = closure(b, f);
		ctor.proto = ctorParent;
		ctor.name = name;
		ctor.parent = heritage && parent != null ? parent : null;
		var proto = new JsObject(protoParent);
		proto.setOwn("constructor", ctor, Attr.HIDDEN);
		ctor.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		(ctor.code : Closure).home = proto;
		return ctor;
	}

	// (a call of a function the loop does not run itself: no list for up to three arguments, Lib's fixed entries)
	static function callOut(fn:Dynamic, self:Dynamic, S:Refs, N:Nums, T:Tags, at:Int, n:Int):Dynamic return switch n {
		case 0: Lib.call0(fn, self);
		case 1: Lib.call1(fn, self, boxAt(S, N, T, at));
		case 2: Lib.call2(fn, self, boxAt(S, N, T, at), boxAt(S, N, T, at + 1));
		case 3: Lib.call3(fn, self, boxAt(S, N, T, at), boxAt(S, N, T, at + 1), boxAt(S, N, T, at + 2));
		case _: Lib.call(fn, self, slice(S, N, T, at, n));
	}

	static function slice(stack:Refs, nums:Nums, tags:Tags, from:Int, n:Int):Array<Dynamic> {
		if (n == 0) return [];
		if (n == 1) return [boxAt(stack, nums, tags, from)];
		if (n == 2) return [boxAt(stack, nums, tags, from), boxAt(stack, nums, tags, from + 1)];
		if (n == 3) return [boxAt(stack, nums, tags, from), boxAt(stack, nums, tags, from + 1), boxAt(stack, nums, tags, from + 2)];
		var out = new Array<Dynamic>();
		out.resize(n);
		for (i in 0...n) out[i] = boxAt(stack, nums, tags, from + i);
		return out;
	}

	// the frame running (its callers by caller): what an error made now was made in
	// (when activeDepth >= 0, frames[activeDepth] is the active pooled frame — avoids
	// object-reference write barriers on every in-place call/return)
	static var current:Null<Frame> = null;
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_run_active_depth")
	#end
	static var activeDepth:Int = -1;

	static inline function activeFrame():Null<Frame>
		return activeDepth >= 0 ? frames[activeDepth] : current;

	// the frames running, innermost first: each one's code and where it is (its pc), pairs
	public static function trace(limit:Int):Array<Dynamic> {
		var out:Array<Dynamic> = [], f = activeFrame();
		while (f != null && limit-- > 0) {
			out.push(f.c.code);
			out.push(f.pc);
			f = f.caller;
		}
		return out;
	}

	// a trace's frames as V8 writes them (`f (url:line:column)`, 1-based)
	public static function traceText(t:Array<Dynamic>):Array<String> {
		var out = [], i = 0;
		while (i < t.length) {
			var b:Code = t[i], pc:Int = t[i + 1];
			i += 2;
			var at = b.offset(pc), x = b.text;
			if (x == null) continue;
			var place = (x.url ?? "<anonymous>") + (at < 0 ? "" : ":" + (x.line(at) + 1) + ":" + (x.column(at) + 1));
			out.push(b.name == null || b.name == "" || b.name.charAt(0) == "<" ? place : b.name + " (" + place + ")");
		}
		return out;
	}

	static function slowCmpNum(f:Frame, li:Int, q:Float, kind:Int):Bool {
		if (kind >= 4) return kind != 4;
		var bx:Dynamic = boxAt(f.S, f.N, f.T, li), by:Dynamic = q;
		return if (kind == 0) Lib.relation(bx, by, "<")
			else if (kind == 1) Lib.relation(bx, by, "<=")
			else if (kind == 2) Lib.relation(bx, by, ">")
			else Lib.relation(bx, by, ">=");
	}

	// (a branch's way, as MirJit compiles only the ways the interpreter took: 1 its jump, 2 on past it)
	static inline function seenBranch(b:Code, at:Int, jumped:Bool):Void {
		var s = b.branchSeen;
		if (s == null) {
			s = b.branchSeen = haxe.io.Bytes.alloc(b.code.length);
			s.fill(0, s.length, 0);
		}
		s.set(at, s.get(at) | (jumped ? 1 : 2));
	}

	static function slowCmpLocs(f:Frame, la:Int, lb:Int, kind:Int):Bool {
		var stack = f.S, nums = f.N, tags = f.T;
		if (kind >= 4) {
			if (tags[la] != tags[lb]) return kind != 4;
			// (two strings, a switch's cases: by value at once)
			var sx:Dynamic = stack[la], sy:Dynamic = stack[lb];
			if (!tags[la] && Kind.string(sx) && Kind.string(sy)) return (kind == 4) == ((sx : String) == (sy : String));
			var x:Dynamic = boxAt(stack, nums, tags, la), y:Dynamic = boxAt(stack, nums, tags, lb);
			if (x == null || y == null) return (kind == 4) == (x == null && y == null);
			return kind == 4 ? Seed.strictEq(x, y) : !Seed.strictEq(x, y);
		}
		var bx = boxAt(stack, nums, tags, la), by = boxAt(stack, nums, tags, lb);
		return if (kind == 0) Lib.relation(bx, by, "<")
			else if (kind == 1) Lib.relation(bx, by, "<=")
			else if (kind == 2) Lib.relation(bx, by, ">")
			else Lib.relation(bx, by, ">=");
	}

	static function slowIncLoc(f:Frame, i:Int, delta:Float):Void {
		var r = Operators.unary(delta > 0 ? Op.inc : Op.dec, boxAt(f.S, f.N, f.T, i));
		storeVal(f.S, f.N, f.T, i, r);
	}

	public static function slowIncRef(r:Ref):Void {
		var v:Dynamic = Operators.unary(Op.inc, StrRope.flattenIf(r.v));
		r.isNum = Kind.number(v);
		if (r.isNum) r.n = v;
		else r.v = v;
	}

	static function slowAddLocLoc(f:Frame, d:Int, s:Int):Void {
		var ar:Dynamic = StrRope.addSlots(f.S[d], f.T[d], f.N[d], f.S[s], f.T[s], f.N[s]);
		if (ar == null) ar = Seed.add(boxAt(f.S, f.N, f.T, d), boxAt(f.S, f.N, f.T, s));
		storeVal(f.S, f.N, f.T, d, ar);
	}

	static function slowLocSubNum(f:Frame, li:Int, q:Float, sp:Int):Void {
		var r = Operators.binary(Op.sub, boxAt(f.S, f.N, f.T, li), q);
		storeVal(f.S, f.N, f.T, sp, r);
	}

	static function slowLocAddNum(f:Frame, li:Int, q:Float, sp:Int):Void {
		var ar:Dynamic = StrRope.addSlots(f.S[li], f.T[li], f.N[li], null, true, q);
		if (ar == null) ar = Seed.add(boxAt(f.S, f.N, f.T, li), q);
		storeVal(f.S, f.N, f.T, sp, ar);
	}

	static function slowLocArrayEl(f:Frame, al:Int, il:Int, sp:Int):Void {
		var av = Lib.get(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il));
		storeVal(f.S, f.N, f.T, sp, av);
	}

	static function slowPutArrayElLocNum(f:Frame, al:Int, il:Int, nv:Float, strict:Bool):Void {
		if (strict) Lib.put(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il), nv);
		else sloppyPut(boxAt(f.S, f.N, f.T, al), boxAt(f.S, f.N, f.T, il), nv);
	}

	static function icGetFound(site:Sites.Site, obj:JsObject, s:Shapes.Shape, stack:Refs, nums:Nums, tags:Tags, dst:Int, u:Dynamic):Bool {
		var fs = site.found;
		var fi = 0, fl = fs.length;
		var hit = false;
		while (fi < fl) {
			var fd = fs[fi++];
			if (fd.shape == s) {
				var fk = fd.kind;
				if (fk == Sites.Found.OWN || fk == Sites.Found.SET) {
					storeVal(stack, nums, tags, dst, obj.getSlot(fd.slot));
					hit = true;
				} else if (fk == Sites.Found.ABSENT && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
					tags[dst] = false;
					stack[dst] = u;
					hit = true;
				} else if (fk == Sites.Found.PROTO && fd.epoch == Shapes.epoch && fd.proto == obj.proto) {
					storeVal(stack, nums, tags, dst, fd.holder.getSlot(fd.slot));
					hit = true;
				}
				if (hit) break;
			}
		}
		return hit;
	}

	// (a property's constant: its name until the first use makes it a Site)
	static inline function sited(raw:Dynamic):Bool
		return !Kind.string(raw);

	// define_field from compiled code (MirJit's bridge): the value at slot `at` defined on the object below it, as the
	// interpreter defines it, its site fed alike
	public static function jitDefineField(consts:Vector<Dynamic>, ci:Int, at:Int):Void {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		var raw:Dynamic = consts[ci];
		var name:String = sited(raw) ? (cast raw : Sites.Site).key : raw;
		if (!T[at - 1] && Std.isOfType(S[at - 1], JsObject)) {
			var obj:JsObject = cast S[at - 1];
			if (obj.form == Form.PLAIN && obj.bits == 0 && !obj.shape.dict && obj.layout == null) {
				var s = obj.shape;
				var slot = s.keys.length == 0 ? -1 : s.slotOf(name);
				if (slot < 0) {
					if (addField(consts, ci, obj, boxAt(S, N, T, at))) return;
				} else if (s.attrs[slot] == 0) {
					obj.setSlot(slot, boxAt(S, N, T, at));
					return;
				}
			}
		}
		Lib.defineOwn(boxAt(S, N, T, at - 1), name, boxAt(S, N, T, at));
	}

	// define_field's new key on a plain object (out of execLoop, whose code it would make worse): false where its shape
	// takes none; the shapes before and after kept on the op's site, as SlotsJit's stub keeps them, for compiled code
	static function addField(consts:Vector<Dynamic>, ci:Int, obj:JsObject, v:Dynamic):Bool {
		var raw:Dynamic = consts[ci], s = obj.shape;
		if (sited(raw) && s == (cast raw : Sites.Site).ownShape) {
			var site:Sites.Site = cast raw;
			obj.pushSlot(site.ownSlot, v);
			obj.shape = site.protoShape;
			return true;
		}
		var site = ensureSite(consts, ci);
		var next = s.with(site.key, 0, Shapes.KEYS, false);
		if (next == null) return false;
		site.ownShape = s;
		site.ownSlot = s.keys.length;
		site.protoShape = next;
		obj.pushSlot(s.keys.length, v);
		obj.shape = next;
		return true;
	}

	public static inline function ensureSite(consts:Vector<Dynamic>, ci:Int):Sites.Site {
		var raw:Dynamic = consts[ci];
		if (sited(raw)) return cast raw;
		var site = new Sites.Site(cast raw);
		consts[ci] = site;
		return site;
	}

	static function slowLocField(f:Frame, li:Int, site:Sites.Site, sp:Int):Void {
		var fv = Sites.get(boxAt(f.S, f.N, f.T, li), site);
		storeVal(f.S, f.N, f.T, sp, fv);
	}

	static function slowThisField(f:Frame, o:Dynamic, site:Sites.Site, sp:Int):Void {
		var fv = Sites.get(StrRope.flattenIf(o), site);
		storeVal(f.S, f.N, f.T, sp, fv);
	}

	static function exec(root:Frame, thrown:Bool, error:Dynamic, at = -1):Dynamic {
		var f = root;
		var prevCurrent = current, prevActive = activeDepth;
		var caller = prevActive >= 0 ? frames[prevActive] : prevCurrent;
		if (f.caller != caller) f.caller = caller;
		current = f;
		activeDepth = at < 0 ? f.depth : at;
		while (true) {
			try {
				if (thrown) {
					thrown = false;
					throw error;
				}
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (f == root && f.pc == 0 && (f.c.code.jitState == 5 || f.c.code.jitState == 7) && helder.js.eval.jit.SlotsJit.run(f)) {
					current = prevCurrent;
					activeDepth = prevActive;
					return helder.js.eval.jit.SlotsJit.outIsNum ? (helder.js.eval.jit.SlotsJit.outNum : Dynamic) : helder.js.eval.jit.SlotsJit.outVal;
				}
				#end
				var r = execLoop(root, f);
				current = prevCurrent;
				activeDepth = prevActive;
				return r;
			} catch (e:Dynamic) {
				// the nearest catch on the stack; unwind in-place frames down to root, closing for-of iterators on the way
				f = activeFrame();
				var handled = false;
				while (true) {
					activeDepth = f.depth;
					if (f.depth < 0) current = f;
					var b = f.c.code, stack = f.S, nums = f.N, tags = f.T, sp = f.sp;
					// (the catches of this frame only: below its stack are its locals and its callers')
					var bottom = f.stackBase;
					top = f.base + b.localCount + b.maxStack;
					if (f.depth >= 0) depth = f.depth + 1;
					while (sp > bottom) {
						sp--;
						if (tags[sp]) continue;
						var v:Dynamic = stack[sp];
						if (!Std.isOfType(v, CatchMark)) continue;
						var m:CatchMark = v;
						if (m.pos == 0) {
							sp -= 2;
							f.sp = sp;
							try Lib.close(stack[sp], true) catch (ce:Dynamic) {
								current = prevCurrent;
								activeDepth = prevActive;
								top = root.savedTop;
								if (root.depth >= 0) depth = root.depth;
								throw ce;
							}
						} else {
							sp = pushVal(stack, nums, tags, sp, e);
							f.sp = sp;
							f.pc = m.pos;
							handled = true;
							break;
						}
					}
					if (handled) break;
					if (f == root) {
						current = prevCurrent;
						activeDepth = prevActive;
						top = f.savedTop;
						if (f.depth >= 0) depth = f.depth;
						throw e;
					}
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
				}
			}
		}
	}

	static function execLoop(root:Frame, f:Frame):Dynamic {
		var c = f.c, b = c.code, code = b.code, consts:Consts = b.consts, numConsts = b.numConsts;
		var stack = f.S, nums = f.N, tags = f.T, L = f.base, refs = c.refs;
		var pc = f.pc, sp = f.sp;
		var u:Dynamic = Lib.undef();
		while (true) {
			#if helder_op_counts
			if (b.opCount++ == 0) helder.js.eval.jit.JitStats.counted(b);
			#end
			switch code[pc++] {
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				// (OSR_CODE's: a hot loop's next turn, at f.pc, in compiled code)
				case Op.invalid:
					code = b.code;
					pc = f.pc;
					f.sp = sp;
					var osrRes = helder.js.eval.jit.Jit.tryOsr(f, pc, sp);
					if (osrRes == 1) {
						if (f == root) return helder.js.eval.jit.Jit.outIsNum ? (helder.js.eval.jit.Jit.outNum : Dynamic) : helder.js.eval.jit.Jit.outVal;
						f = finishOsrReturn(f, b, u);
						c = f.c; b = c.code; code = b.code; consts = b.consts; numConsts = b.numConsts;
						L = f.base; refs = c.refs; pc = f.pc; sp = f.sp;
					} else if (osrRes == 2) {
						pc = f.pc; sp = f.sp;
					}
				#end
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				// (seldom run by the interpreter: compiled code's)
				case Op.array_from | Op.define_array_el | Op.append | Op.copy_data_properties | Op.set_name | Op.set_name_computed | Op.set_proto |
					Op.define_method | Op.define_method_computed | Op.regexp | Op.special_object | Op.rest | Op.apply | Op.close_loc | Op.get_array_el2 |
					Op.get_array_el3 | Op.put_array_el_loc_num | Op.for_in_start | Op.for_in_next | Op.perm4 | Op.perm5 | Op.insert4 | Op.swap2 | Op.rot4l |
					Op.rot5l | Op.dup3 | Op.for_of_start | Op.for_of_next | Op.iterator_close | Op.check_ctor | Op.check_ctor_return | Op.init_ctor |
					Op.get_super | Op.get_super_value | Op.set_home_object | Op.get_private_field | Op.put_private_field | Op.define_private_field |
					Op.add_brand | Op.check_brand | Op.define_class | Op.define_class_computed | Op.private_symbol:
					var op = code[pc - 1];
					sp = L + helder.js.eval.SlowOps.step(f, op, pc, sp - L);
					pc += Op.SIZE[op];
				#end
				case Op.push_num:
					nums[sp] = numConsts[code[pc++]];
					tags[sp++] = true;
				case Op.push_const:
					stack[sp] = consts[code[pc++]];
					tags[sp++] = false;
				case Op.fclosure:
					stack[sp] = closure(consts[code[pc++]], f);
					tags[sp++] = false;
				case Op.undefined:
					stack[sp] = u;
					tags[sp++] = false;
				case Op.null_:
					stack[sp] = null;
					tags[sp++] = false;
				case Op.push_this:
					sp = pushVal(stack, nums, tags, sp, f.self);
				case Op.push_false:
					stack[sp] = false;
					tags[sp++] = false;
				case Op.push_true:
					stack[sp] = true;
					tags[sp++] = false;
				case Op.object:
					stack[sp] = new JsObject(Builtins.ObjectProto);
					tags[sp++] = false;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.special_object:
					f.pc = pc;
					f.sp = sp;
					stack[sp] = switch code[pc++] {
						case Special.ARGUMENTS: arguments(f, Special.ARGUMENTS);
						case Special.MAPPED_ARGUMENTS | Special.GIVEN_ARGUMENTS: arguments(f, code[pc - 1]);
						case Special.VAR_OBJECT: new JsObject(null);
						case Special.THIS_FUNC: f.fn;
						case Special.NEW_TARGET: f.newTarget;
						case _: c.home;
					}
					tags[sp++] = false;
				case Op.rest:
					var first = code[pc++];
					stack[sp] = Lib.array(first < f.args.length ? f.args.slice(first) : []);
					tags[sp++] = false;
				#end
				case Op.drop:
					sp--;
				case Op.nip:
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					sp--;
				case Op.nip1:
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					sp--;
				case Op.dup:
					copySlot(stack, nums, tags, sp, sp - 1);
					sp++;
				case Op.dup1:
					// a b -> a a b
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					sp++;
				case Op.dup2:
					copySlot(stack, nums, tags, sp, sp - 2);
					copySlot(stack, nums, tags, sp + 1, sp - 1);
					sp += 2;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.dup3:
					copySlot(stack, nums, tags, sp, sp - 3);
					copySlot(stack, nums, tags, sp + 1, sp - 2);
					copySlot(stack, nums, tags, sp + 2, sp - 1);
					sp += 3;
				#end
				case Op.insert2:
					// obj a -> a obj a
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp);
					sp++;
				case Op.insert3:
					// obj prop a -> a obj prop a
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp);
					sp++;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.insert4:
					copySlot(stack, nums, tags, sp, sp - 1);
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp);
					sp++;
				#end
				case Op.perm3:
					// obj a b -> a obj b
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					tags[sp - 3] = tt;
					if (tt) nums[sp - 3] = tn else stack[sp - 3] = t;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.perm4:
					// obj prop a b -> a obj prop b
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					tags[sp - 4] = tt;
					if (tt) nums[sp - 4] = tn else stack[sp - 4] = t;
				case Op.perm5:
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp - 5);
					tags[sp - 5] = tt;
					if (tt) nums[sp - 5] = tn else stack[sp - 5] = t;
				#end
				case Op.swap:
					var tt = tags[sp - 2], t = tt ? null : stack[sp - 2], tn = tt ? nums[sp - 2] : 0;
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.swap2:
					var tt1 = tags[sp - 4], t1 = tt1 ? null : stack[sp - 4], tn1 = tt1 ? nums[sp - 4] : 0;
					var tt2 = tags[sp - 3], t2 = tt2 ? null : stack[sp - 3], tn2 = tt2 ? nums[sp - 3] : 0;
					copySlot(stack, nums, tags, sp - 4, sp - 2);
					copySlot(stack, nums, tags, sp - 3, sp - 1);
					tags[sp - 2] = tt1;
					if (tt1) nums[sp - 2] = tn1 else stack[sp - 2] = t1;
					tags[sp - 1] = tt2;
					if (tt2) nums[sp - 1] = tn2 else stack[sp - 1] = t2;
				#end
				case Op.rot3l:
					// x a b -> a b x
					var tt = tags[sp - 3], t = tt ? null : stack[sp - 3], tn = tt ? nums[sp - 3] : 0;
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				case Op.rot3r:
					// a b x -> x a b
					var tt = tags[sp - 1], t = tt ? null : stack[sp - 1], tn = tt ? nums[sp - 1] : 0;
					copySlot(stack, nums, tags, sp - 1, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 3);
					tags[sp - 3] = tt;
					if (tt) nums[sp - 3] = tn else stack[sp - 3] = t;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.rot4l:
					var tt = tags[sp - 4], t = tt ? null : stack[sp - 4], tn = tt ? nums[sp - 4] : 0;
					copySlot(stack, nums, tags, sp - 4, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				case Op.rot5l:
					var tt = tags[sp - 5], t = tt ? null : stack[sp - 5], tn = tt ? nums[sp - 5] : 0;
					copySlot(stack, nums, tags, sp - 5, sp - 4);
					copySlot(stack, nums, tags, sp - 4, sp - 3);
					copySlot(stack, nums, tags, sp - 3, sp - 2);
					copySlot(stack, nums, tags, sp - 2, sp - 1);
					tags[sp - 1] = tt;
					if (tt) nums[sp - 1] = tn else stack[sp - 1] = t;
				#end
				case Op.call:
					var n = code[pc++];
					var argStart = sp - n;
					var fnIsNum = tags[argStart - 1];
					var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
					if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
						var jfn:JsFunction = cast fn;
						var cc:Closure = jfn.code;
						if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
							recordCallee(b, pc - 2, cb);
							#end
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState >= 0 && cb.jitState != 5 && cb.jitState != 7 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, n, cc.refs)) {
								if (helder.js.eval.jit.Jit.outUndef) {
									tags[argStart - 1] = false;
									stack[argStart - 1] = u;
								} else {
									tags[argStart - 1] = true;
									nums[argStart - 1] = helder.js.eval.jit.Jit.outNum;
								}
								sp = argStart;
								continue;
							}
							if (ranLeaf(cb, cc, cb.strict || cb.isArrow ? u : global(), argStart, n, argStart - 1)) {
								sp = argStart;
								continue;
							}
							#end
							f.pc = pc;
							f.sp = argStart - 1;
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 1, invoke(jfn, u, stack, nums, tags, argStart, n, u));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cb.strict || cb.isArrow ? u : global(), u, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if ((cb.jitState == 5 || cb.jitState == 7) && ranSlots(nf, argStart - 1, false)) {
								sp = argStart;
								continue;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
					}
					f.pc = pc;
					f.sp = argStart - 1;
					jitSlotsCall(f, n, argStart, pc, false);
					sp = argStart;
				case Op.call_method:
					var n = code[pc++];
					var argStart = sp - n;
					var fnIsNum = tags[argStart - 1];
					var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
					if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
						var jfn:JsFunction = cast fn;
						var cc:Closure = jfn.code;
						if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
							recordCallee(b, pc - 2, cb);
							#end
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState >= 0 && cb.jitState != 5 && cb.jitState != 7 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, n, cc.refs)) {
								if (helder.js.eval.jit.Jit.outUndef) {
									tags[argStart - 2] = false;
									stack[argStart - 2] = u;
								} else {
									tags[argStart - 2] = true;
									nums[argStart - 2] = helder.js.eval.jit.Jit.outNum;
								}
								sp = argStart - 1;
								continue;
							}
							#end
							f.pc = pc;
							f.sp = argStart - 2;
							var rawSelf = boxAt(stack, nums, tags, argStart - 2);
							var cself = thisOf(cb, rawSelf);
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (ranLeaf(cb, cc, cself, argStart, n, argStart - 2)) {
								sp = argStart - 1;
								continue;
							}
							#end
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 2, invoke(jfn, rawSelf, stack, nums, tags, argStart, n, u));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cself, u, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if ((cb.jitState == 5 || cb.jitState == 7) && ranSlots(nf, argStart - 2, false)) {
								sp = argStart - 1;
								continue;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
					}
					f.pc = pc;
					f.sp = argStart - 2;
					jitSlotsCall(f, n, argStart, pc, true);
					sp = argStart - 1;
				case Op.call_constructor:
					var n = code[pc++];
					var argStart = sp - n;
					if (!tags[argStart - 2] && !tags[argStart - 1] && Std.isOfType(stack[argStart - 2], JsFunction)) {
						var jfn:JsFunction = cast stack[argStart - 2];
						var target:Dynamic = stack[argStart - 1];
						var cc:Closure = jfn.code;
						if (cc != null && jfn == target && jfn.kind != JsFunction.METHOD && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
							if (depth >= MAX_DEPTH) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("RangeError", "Maximum call stack size exceeded");
							}
							var cb = cc.code;
							if (cb.code == null) {
								f.pc = pc;
								f.sp = sp;
								Resolve.ensureCompiled(cb);
							}
							#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
							recordCallee(b, pc - 2, cb);
							#end
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 0 || cb.jitState == 6) helder.js.eval.jit.Jit.tryCompile(cb);
							#end
							f.pc = pc;
							f.sp = argStart - 2;
							var cself:Dynamic = !cb.isDerivedClassConstructor
								? (cb.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto)))
								: thisOf(cb, u);
							var cn = cb.localCount, cbase = argStart;
							if (cbase + cn + cb.maxStack > Slots.end) {
								f.sp = sp;
								sp = pushVal(stack, nums, tags, argStart - 2, invoke(jfn, u, stack, nums, tags, argStart, n, target));
								continue;
							}
							var nf = enter(jfn, cc, cb, cbase, n, cself, target, cb.needArgs ? slice(stack, nums, tags, argStart, n) : null);
							if (nf.caller != f) nf.caller = f;
							#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
							if (cb.jitState == 5 && ranSlots(nf, argStart - 2, false)) {
								sp = argStart - 1;
								continue;
							}
							#end
							f = nf;
							activeDepth = f.depth;
							c = cc;
							b = cb;
							code = cb.code;
							consts = cb.consts;
							numConsts = cb.numConsts;
							L = cbase;
							refs = cc.refs;
							pc = 0;
							sp = cbase + cn;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fn:Dynamic = boxAt(stack, nums, tags, argStart - 2), target:Dynamic = boxAt(stack, nums, tags, argStart - 1);
					var r = interpreted(fn) && fn == target && (fn : JsFunction).kind != JsFunction.METHOD && (fn : JsFunction).bits & JsObject.PROXY == 0 ? invoke(fn, u, stack, nums, tags, argStart, n, target)
						: Lib.construct(fn, slice(stack, nums, tags, argStart, n), target);
					sp = pushVal(stack, nums, tags, argStart - 2, r);
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.array_from:
					var n = code[pc++];
					sp -= n;
					if (n == 0) {
						stack[sp] = new JsArray(Builtins.ArrayProto, null, []);
						tags[sp++] = false;
					} else {
						var allNum = true;
						for (i in 0...n) if (!tags[sp + i]) {
							allNum = false;
							break;
						}
						if (allNum) {
							var an = new Array<Float>();
							an.resize(n);
							for (i in 0...n) an[i] = nums[sp + i];
							var a = new JsArray(Builtins.ArrayProto, null, an);
							a.length = n;
							stack[sp] = a;
							tags[sp++] = false;
						} else {
							stack[sp] = Lib.array(slice(stack, nums, tags, sp, n));
							tags[sp++] = false;
						}
					}
				case Op.apply:
					f.pc = pc;
					f.sp = sp;
					var magic = code[pc++];
					sp -= 3;
					var args = Lib.toList(boxAt(stack, nums, tags, sp + 2));
					var r = magic == 0 ? Lib.call(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), args) : Lib.construct(boxAt(stack, nums, tags, sp), args, boxAt(stack, nums, tags, sp + 1));
					sp = pushVal(stack, nums, tags, sp, r);
				#end
				case Op.eval:
					f.pc = pc;
					f.sp = sp;
					var n = code[pc++];
					var scope:EvalScope = consts[code[pc++]];
					var args = slice(stack, nums, tags, sp - n, n);
					sp -= n + 1;
					var r = evalCall(f, boxAt(stack, nums, tags, sp), args, scope);
					sp = pushVal(stack, nums, tags, sp, r);
				case Op.apply_eval:
					f.pc = pc;
					f.sp = sp;
					var scope:EvalScope = consts[code[pc++]];
					sp -= 2;
					var r = evalCall(f, boxAt(stack, nums, tags, sp), Lib.toList(boxAt(stack, nums, tags, sp + 1)), scope);
					sp = pushVal(stack, nums, tags, sp, r);
				case Op.global_decl:
					f.pc = pc;
					f.sp = sp;
					instantiate(f, consts[code[pc++]]);
				case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
					// (an object on the stack: the name done on it if it has it, else the object dropped)
					f.pc = pc;
					f.sp = sp;
					var op = code[pc - 1], name:String = consts[code[pc]], target = code[pc + 1], isWith = code[pc + 2] != 0;
					pc += 3;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					if (!withHas(o, name, isWith)) sp--;
					else {
						pc = target;
						switch op {
							case Op.with_get_var:
								var rv = Lib.has(o, name) ? Lib.getKey(o, name, o) : (b.strict ? Lib.error("ReferenceError", name + " is not defined") : u);
								storeVal(stack, nums, tags, sp - 1, rv);
							case Op.with_put_var:
								if (!Lib.has(o, name) && b.strict) Lib.error("ReferenceError", name + " is not defined");
								if (!Lib.setResult(o, name, boxAt(stack, nums, tags, sp - 2), o) && b.strict) Lib.error("TypeError", "Cannot assign to read only property '" + name + "'");
								sp -= 2;
							case Op.with_delete_var:
								var ok = Lib.removeResult(o, name);
								tags[sp - 1] = false;
								stack[sp - 1] = ok;
							case _:
								// (obj -> obj func: the object the call's this)
								var rv = Lib.has(o, name) ? Lib.getKey(o, name, o) : u;
								sp = pushVal(stack, nums, tags, sp, rv);
						}
					}
				case Op.return_:
					if (f == root) return boxAt(stack, nums, tags, sp - 1);
					var rt = tags[sp - 1], rv = rt ? null : stack[sp - 1], rn = rt ? nums[sp - 1] : 0;
					if (!Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor && (rt || !Lib.isObject(rv))) {
						rt = false;
						rv = f.self;
					}
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
					activeDepth = f.depth;
					c = f.c;
					b = c.code;
					code = b.code;
					consts = b.consts;
					numConsts = b.numConsts;
					L = f.base;
					refs = c.refs;
					pc = f.pc;
					sp = f.sp;
					tags[sp] = rt;
					if (rt) nums[sp++] = rn else {
						stack[sp] = rv;
						sp++;
					}
				case Op.return_async:
					return boxAt(stack, nums, tags, sp - 1);
				case Op.return_undef:
					if (f == root) return u;
					var retVal:Dynamic = !Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor ? f.self : u;
					top = f.savedTop;
					depth = f.depth;
					f = f.caller;
					activeDepth = f.depth;
					c = f.c;
					b = c.code;
					code = b.code;
					consts = b.consts;
					numConsts = b.numConsts;
					L = f.base;
					refs = c.refs;
					pc = f.pc;
					sp = f.sp;
					tags[sp] = false;
					stack[sp] = retVal;
					sp++;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.check_ctor_return:
					var isObj = !tags[sp - 1] && Lib.isObject(stack[sp - 1]);
					if (isObj) {
						tags[sp] = false;
						stack[sp++] = false;
					} else if (tags[sp - 1] || !Lib.same(stack[sp - 1], u)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Derived constructors may only return object or undefined");
					} else {
						tags[sp] = false;
						stack[sp++] = true;
					}
				case Op.check_ctor:
					if (Lib.same(f.newTarget, u)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Class constructor " + b.name + " cannot be invoked without 'new'");
					}
				case Op.init_ctor:
					f.pc = pc;
					f.sp = sp;
					var parent = Lib.prototypeOf(f.fn);
					if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Super constructor " + Seed.text(parent) + " of anonymous class is not a constructor");
					var cr = Lib.construct(parent, f.args, f.newTarget);
					tags[sp] = false;
					stack[sp++] = cr;
				#end
				case Op.throw_:
					f.pc = pc;
					f.sp = sp - 1;
					throw Frames.throwing(boxAt(stack, nums, tags, sp - 1));
				case Op.throw_error:
					f.pc = pc;
					f.sp = sp;
					throwError(consts[code[pc]], code[pc + 1]);
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.regexp:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var re = Seed.libRegExp(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = false;
					stack[sp - 1] = re;
				case Op.get_super:
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					tags[sp - 1] = false;
					stack[sp - 1] = Lib.isObject(o) ? Lib.prototypeOf(o) : null;
				#end
				case Op.get_var:
					// (the cache's hit in line: lexical cell or global object's slot by its shape and key)
					var gc:GlobalCache = consts[code[pc++]];
					if (gc.epoch == lexEpoch) {
						var lr = gc.lex;
						if (lr != null) {
							if (lr.isNum) {
								tags[sp] = true;
								nums[sp++] = lr.n;
								continue;
							}
							if (Lib.same(lr.v, UNINIT)) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
							}
							tags[sp] = false;
							stack[sp++] = lr.v;
							continue;
						}
						var g = globalObject, s = g == null ? null : g.shape;
						if (s == gc.shape && s != null && s.version == gc.version) {
							sp = pushVal(stack, nums, tags, sp, g.getSlot(gc.slot));
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var gv = globalGet(gc, false);
					sp = pushVal(stack, nums, tags, sp, gv);
				case Op.get_var_undef:
					f.pc = pc;
					f.sp = sp;
					var gv = globalGet(consts[code[pc++]], true);
					sp = pushVal(stack, nums, tags, sp, gv);
				case Op.put_var:
					var gc:GlobalCache = consts[code[pc++]];
					sp--;
					if (gc.epoch == lexEpoch) {
						var lr = gc.lex;
						if (lr != null) {
							if (!lr.isNum && Lib.same(lr.v, UNINIT)) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("ReferenceError", "Cannot access '" + gc.name + "' before initialization");
							}
							if (lr.isConst) {
								f.pc = pc;
								f.sp = sp;
								Lib.error("TypeError", "Assignment to constant variable '" + gc.name + "'");
							}
							if (tags[sp]) {
								lr.isNum = true;
								lr.n = nums[sp];
							} else {
								lr.isNum = false;
								lr.v = stack[sp];
							}
							continue;
						}
						var g = globalObject, s = g == null ? null : g.shape;
						if (s == gc.shape && s != null && s.version == gc.version && gc.attr & (Attr.READONLY | Attr.FROZEN) == 0) {
							g.setSlot(gc.slot, boxAt(stack, nums, tags, sp));
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					globalPut(gc, boxAt(stack, nums, tags, sp), b.strict, false);
				case Op.put_var_init:
					f.pc = pc;
					f.sp = sp - 1;
					sp--;
					globalPut(consts[code[pc++]], boxAt(stack, nums, tags, sp), b.strict, true);
				case Op.delete_var:
					f.pc = pc;
					f.sp = sp;
					var dr = deleteVar(consts[code[pc++]]);
					tags[sp] = false;
					stack[sp++] = dr;

				case Op.get_field:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp - 1] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								storeVal(stack, nums, tags, sp - 1, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								storeVal(stack, nums, tags, sp - 1, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp - 1, u)) continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, ci));
					storeVal(stack, nums, tags, sp - 1, fv);
				case Op.get_length:
					if (!tags[sp - 1]) {
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsArray)) {
							pc++;
							tags[sp - 1] = true;
							nums[sp - 1] = (o : JsArray).length;
							continue;
						}
						if (Kind.string(o)) {
							pc++;
							tags[sp - 1] = true;
							nums[sp - 1] = (o : String).length;
							continue;
						}
						if (Std.isOfType(o, StrRope)) {
							pc++;
							tags[sp - 1] = true;
							nums[sp - 1] = (cast o : StrRope).len;
							continue;
						}
						if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							if (ta.shape == Shapes.typed && ta.proto != null && Shapes.epoch == Arrays.cleanArrayEpoch) {
								pc++;
								tags[sp - 1] = true;
								nums[sp - 1] = ta.length();
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var lv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, code[pc++]));
					storeVal(stack, nums, tags, sp - 1, lv);
				case Op.get_field2:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp - 1] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp - 1];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
								sp++;
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var fv = Sites.get(boxAt(stack, nums, tags, sp - 1), ensureSite(b.consts, ci));
					sp = pushVal(stack, nums, tags, sp, fv);
				case Op.put_field:
					sp -= 2;
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					if (!tags[sp] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[sp];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								obj.setSlot(site.ownSlot, boxAt(stack, nums, tags, sp + 1));
								continue;
							}
							var fs = site.found;
							var fi = 0, fl = fs.length, hit = false;
							while (fi < fl) {
								var fd = fs[fi++];
								if (fd.shape == s) {
									var fk = fd.kind;
									if (fk == Sites.Found.SET) {
										obj.setSlot(fd.slot, boxAt(stack, nums, tags, sp + 1));
										hit = true;
										break;
									} else if (fk == Sites.Found.ADD && fd.epoch == Shapes.epoch && fd.proto == obj.proto && obj.bits & JsObject.NOT_EXTENSIBLE == 0) {
										obj.pushSlot(fd.slot, boxAt(stack, nums, tags, sp + 1));
										obj.shape = fd.next;
										if (obj.bits & JsObject.WATCHED != 0) Shapes.epoch++;
										hit = true;
										break;
									}
								}
							}
							if (hit) continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					Sites.put(boxAt(stack, nums, tags, sp), ensureSite(b.consts, ci), boxAt(stack, nums, tags, sp + 1), !b.strict);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.get_array_el:
					sp--;
					helder.js.eval.SlowOps.hjGetArrayEl(f, sp - 1 - L, sp - L, sp - 1 - L, pc);
				#else
				case Op.get_array_el:
					sp--;
					if (!tags[sp - 1]) {
						if (tags[sp]) {
							var o:Dynamic = stack[sp - 1];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[sp];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx) {
									if (a.nums != null && idx < a.nums.length) {
										tags[sp - 1] = true;
										nums[sp - 1] = a.nums[idx];
										continue;
									}
									if (a.nums == null && idx < a.items.length) {
										var el:Dynamic = a.items[idx];
										if (!Lib.same(el, Lib.hole)) {
											storeVal(stack, nums, tags, sp - 1, el);
											continue;
										}
									}
								}
							} else if (Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[sp];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										tags[sp - 1] = true;
										nums[sp - 1] = TypedArrays.read(ta, idx);
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[sp - 1], JsObject) && Kind.string(stack[sp])) {
							var obj:JsObject = cast stack[sp - 1];
							if (obj.bits & JsObject.PROXY == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[sp]);
								if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
									storeVal(stack, nums, tags, sp - 1, obj.getSlot(slot));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var av = Lib.get(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					storeVal(stack, nums, tags, sp - 1, av);
				#end
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.get_array_el2:
					if (tags[sp - 1] && !tags[sp - 2]) {
						var o:Dynamic = stack[sp - 2];
						if (Std.isOfType(o, JsArray)) {
							var a:JsArray = cast o;
							var fi = nums[sp - 1];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx) {
								if (a.nums != null && idx < a.nums.length) {
									tags[sp - 1] = true;
									nums[sp - 1] = a.nums[idx];
									continue;
								}
								if (a.nums == null && idx < a.items.length) {
									var el:Dynamic = a.items[idx];
									if (!Lib.same(el, Lib.hole)) {
										storeVal(stack, nums, tags, sp - 1, el);
										continue;
									}
								}
							}
						} else if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							var fi = nums[sp - 1];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
								var data = ta.buffer.data;
								var len = ta.count;
								if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
									tags[sp - 1] = true;
									nums[sp - 1] = TypedArrays.read(ta, idx);
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					var av = Lib.get(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1));
					storeVal(stack, nums, tags, sp - 1, av);
				case Op.get_array_el3:
					// obj prop -> obj key value
					f.pc = pc;
					f.sp = sp;
					var o = boxAt(stack, nums, tags, sp - 2);
					var rawK = boxAt(stack, nums, tags, sp - 1);
					if (o == null || Lib.same(o, u)) Lib.get(o, rawK);
					var k = propKey(rawK);
					storeVal(stack, nums, tags, sp - 1, k);
					var av = Lib.get(o, k);
					sp = pushVal(stack, nums, tags, sp, av);
				#end
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.put_array_el:
					sp -= 3;
					helder.js.eval.SlowOps.hjPutArrayEl(f, sp - L, sp + 1 - L, sp + 2 - L, pc);
				#else
				case Op.put_array_el:
					sp -= 3;
					if (!tags[sp]) {
						if (tags[sp + 1]) {
							var o:Dynamic = stack[sp];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[sp + 1];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
									if (a.nums != null) {
										if (tags[sp + 2]) {
											var nv = nums[sp + 2];
											if (idx < a.nums.length) {
												a.nums[idx] = nv;
												continue;
											}
											if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Arrays.cleanProto()) {
												a.nums.push(nv);
												a.length = a.nums.length;
												continue;
											}
										} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && Arrays.cleanProto()) {
											a.items = [boxAt(stack, nums, tags, sp + 2)];
											a.length = 1;
											continue;
										}
									} else {
										if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
											a.items[idx] = boxAt(stack, nums, tags, sp + 2);
											continue;
										}
										if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Arrays.cleanProto()) {
											a.items.push(boxAt(stack, nums, tags, sp + 2));
											if (idx >= a.length) a.length = idx + 1;
											continue;
										}
									}
								}
							} else if (tags[sp + 2] && Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[sp + 1];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										TypedArrays.write(ta, idx, nums[sp + 2]);
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[sp], JsObject) && Kind.string(stack[sp + 1])) {
							var obj:JsObject = cast stack[sp];
							if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[sp + 1]);
								if (slot >= 0 && s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
									obj.setSlot(slot, boxAt(stack, nums, tags, sp + 2));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					if (b.strict) Lib.put(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), boxAt(stack, nums, tags, sp + 2));
					else sloppyPut(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), boxAt(stack, nums, tags, sp + 2));
				#end
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.get_super_value:
					// this proto key -> value
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					var p:Dynamic = boxAt(stack, nums, tags, sp);
					var sv = p == null ? u : Lib.getKey(p, Lib.key(boxAt(stack, nums, tags, sp + 1)), boxAt(stack, nums, tags, sp - 1));
					storeVal(stack, nums, tags, sp - 1, sv);
				#end
				case Op.put_super_value:
					// this proto key value ->
					f.pc = pc;
					f.sp = sp;
					sp -= 4;
					var p:Dynamic = boxAt(stack, nums, tags, sp + 1), k = Lib.key(boxAt(stack, nums, tags, sp + 2));
					var selfVal = boxAt(stack, nums, tags, sp);
					if (!Lib.setResult(p == null ? selfVal : p, k, boxAt(stack, nums, tags, sp + 3), selfVal)) Lib.error("TypeError", "Cannot assign to read only property '" + k + "'");
				case Op.define_field:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					var name:String = sited(raw) ? (cast raw : Sites.Site).key : raw;
					sp--;
					if (!tags[sp - 1] && Std.isOfType(stack[sp - 1], JsObject)) {
						var obj:JsObject = cast stack[sp - 1];
						if (obj.form == Form.PLAIN && obj.bits == 0 && !obj.shape.dict && obj.layout == null) {
							var s = obj.shape;
							var slot = s.keys.length == 0 ? -1 : s.slotOf(name);
							if (slot < 0) {
								if (addField(b.consts, ci, obj, boxAt(stack, nums, tags, sp))) continue;
							} else if (s.attrs[slot] == 0) {
								obj.setSlot(slot, boxAt(stack, nums, tags, sp));
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp + 1;
					Lib.defineOwn(boxAt(stack, nums, tags, sp - 1), name, boxAt(stack, nums, tags, sp));
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.set_name:
					setName(boxAt(stack, nums, tags, sp - 1), consts[code[pc++]]);
				case Op.set_name_computed:
					f.pc = pc;
					f.sp = sp;
					setName(boxAt(stack, nums, tags, sp - 1), Symbols.functionName(Lib.key(boxAt(stack, nums, tags, sp - 2))));
				case Op.set_proto:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var p:Dynamic = boxAt(stack, nums, tags, sp);
					if (p == null || Lib.isObject(p)) Lib.setPrototype(boxAt(stack, nums, tags, sp - 1), p);
				case Op.set_home_object:
					if (!tags[sp - 1]) {
						var fn:Dynamic = stack[sp - 1];
						if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null) setHome(fn, stack[sp - 2]);
					}
				case Op.define_array_el:
					f.pc = pc;
					f.sp = sp;
					sp--;
					Lib.defineOwn(boxAt(stack, nums, tags, sp - 2), Lib.key(boxAt(stack, nums, tags, sp - 1)), boxAt(stack, nums, tags, sp));
				case Op.append:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var ai = append(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = true;
					nums[sp - 1] = ai;
				case Op.copy_data_properties:
					f.pc = pc;
					f.sp = sp;
					var mask = code[pc++];
					copyDataProperties(boxAt(stack, nums, tags, sp - 1 - (mask & 3)), boxAt(stack, nums, tags, sp - 1 - (mask >> 2 & 7)), boxAt(stack, nums, tags, sp - 1 - (mask >> 5 & 7)));
				case Op.define_method:
					f.pc = pc;
					f.sp = sp;
					sp--;
					defineMethod(f, boxAt(stack, nums, tags, sp - 1), consts[code[pc]], boxAt(stack, nums, tags, sp), code[pc + 1]);
					pc += 2;
				case Op.define_method_computed:
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					defineMethod(f, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1), code[pc++]);
				#end
				case Op.get_loc:
					var i = L + code[pc++];
					if (tags[i]) {
						tags[sp] = true;
						nums[sp++] = nums[i];
					} else {
						tags[sp] = false;
						var v = stack[i];
						stack[sp] = v;
						sp++;
					}
				case Op.put_loc:
					var i = L + code[pc++];
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.set_loc:
					var i = L + code[pc++];
					if (tags[sp - 1]) {
						tags[i] = true;
						nums[i] = nums[sp - 1];
					} else {
						tags[i] = false;
						stack[i] = stack[sp - 1];
					}
				case Op.set_loc_uninitialized:
					var i = L + code[pc++];
					tags[i] = false;
					stack[i] = UNINIT;
				case Op.get_loc_check:
					var idx = code[pc++];
					var i = L + idx;
					if (tags[i]) {
						tags[sp] = true;
						nums[sp++] = nums[i];
					} else {
						var v = stack[i];
						if (Lib.same(v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitialized(b, idx);
						}
						tags[sp] = false;
						stack[sp++] = v;
					}
				case Op.put_loc_check:
					var idx = code[pc++];
					var i = L + idx;
					if (!tags[i] && Lib.same(stack[i], UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitialized(b, idx);
					}
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.put_loc_check_init:
					var idx = code[pc++];
					var i = L + idx;
					if (tags[i] || !Lib.same(stack[i], UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						tags[i] = true;
						nums[i] = nums[sp];
					} else {
						tags[i] = false;
						stack[i] = stack[sp];
					}
				case Op.get_cell:
					var r:Ref = stack[L + code[pc++]];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						tags[sp] = false;
						stack[sp++] = r.v;
					}
				case Op.put_cell:
					sp--;
					var r:Ref = stack[L + code[pc++]];
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.set_cell:
					var r:Ref = stack[L + code[pc++]];
					if (tags[sp - 1]) {
						r.isNum = true;
						r.n = nums[sp - 1];
					} else {
						r.isNum = false;
						r.v = stack[sp - 1];
					}
				case Op.get_cell_check:
					var idx = code[pc++];
					var r:Ref = stack[L + idx];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						if (Lib.same(r.v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitialized(b, idx);
						}
						tags[sp] = false;
						stack[sp++] = r.v;
					}
				case Op.put_cell_check:
					var idx = code[pc++];
					var r:Ref = stack[L + idx];
					if (!r.isNum && Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitialized(b, idx);
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.put_cell_check_init:
					var r:Ref = stack[L + code[pc++]];
					if (r.isNum || !Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.new_cell:
					var i = L + code[pc++];
					var isN = tags[i];
					tags[i] = false;
					stack[i] = new Ref(isN ? null : stack[i], isN ? nums[i] : 0, isN);
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.close_loc:
					var i = L + code[pc++];
					var r:Ref = stack[i];
					stack[i] = new Ref(r.v, r.n, r.isNum);
				#end
				case Op.get_var_ref:
					var r = refs[code[pc++]];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						tags[sp] = false;
						var v = r.v;
						stack[sp] = v;
						sp++;
					}
				case Op.put_var_ref:
					sp--;
					var r = refs[code[pc++]];
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.set_var_ref:
					var r = refs[code[pc++]];
					if (tags[sp - 1]) {
						r.isNum = true;
						r.n = nums[sp - 1];
					} else {
						r.isNum = false;
						r.v = stack[sp - 1];
					}
				case Op.get_var_ref_check:
					var idx = code[pc++];
					var r = refs[idx];
					if (r.isNum) {
						tags[sp] = true;
						nums[sp++] = r.n;
					} else {
						if (Lib.same(r.v, UNINIT)) {
							f.pc = pc;
							f.sp = sp;
							uninitializedRef(b, idx);
						}
						tags[sp] = false;
						var v = r.v;
						stack[sp] = v;
						sp++;
					}
				case Op.put_var_ref_check:
					var idx = code[pc++];
					var r = refs[idx];
					if (!r.isNum && Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						uninitializedRef(b, idx);
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}
				case Op.put_var_ref_check_init:
					var r = refs[code[pc++]];
					if (r.isNum || !Lib.same(r.v, UNINIT)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("ReferenceError", "Super constructor may only be called once");
					}
					sp--;
					if (tags[sp]) {
						r.isNum = true;
						r.n = nums[sp];
					} else {
						r.isNum = false;
						r.v = stack[sp];
					}

				case Op.cmp_jump:
					sp -= 2;
					var kind = code[pc], r:Bool;
					if (tags[sp] && tags[sp + 1]) {
						var p = nums[sp], q = nums[sp + 1];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpLocs(f, sp, sp + 1, kind);
					}
					seenBranch(b, pc - 1, r == (code[pc + 1] != 0));
					if (r == (code[pc + 1] != 0)) {
						var t = code[pc + 2];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							code = OSR_CODE;
							pc = 0;
							continue;
						}
						#end
						pc = t;
					} else pc += 3;
				case Op.if_false:
					if (truthAt(stack, nums, tags, --sp, u)) {
						seenBranch(b, pc - 1, false);
						pc++;
					} else {
						seenBranch(b, pc - 1, true);
						var t = code[pc];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							code = OSR_CODE;
							pc = 0;
							continue;
						}
						#end
						pc = t;
					}
				case Op.if_true:
					if (truthAt(stack, nums, tags, --sp, u)) {
						seenBranch(b, pc - 1, true);
						var t = code[pc];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							code = OSR_CODE;
							pc = 0;
							continue;
						}
						#end
						pc = t;
					} else {
						seenBranch(b, pc - 1, false);
						pc++;
					}
				case Op.goto_:
					var t = code[pc];
					#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
					if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
						f.pc = t;
						code = OSR_CODE;
						pc = 0;
						continue;
					}
					#end
					pc = t;
				case Op.catch_:
					tags[sp] = false;
					stack[sp++] = consts[code[pc++]];
				case Op.gosub:
					tags[sp] = true;
					nums[sp++] = pc + 1;
					pc = code[pc];
				case Op.ret:
					pc = Std.int(nums[--sp]);
				case Op.nip_catch:
					var i = sp - 2;
					while (i >= 0 && (tags[i] || !Std.isOfType(stack[i], CatchMark))) i--;
					copySlot(stack, nums, tags, i, sp - 1);
					sp = i + 1;

				case Op.to_object:
					f.pc = pc;
					f.sp = sp;
					var o = Lib.toObject(boxAt(stack, nums, tags, sp - 1));
					tags[sp - 1] = false;
					stack[sp - 1] = o;
				case Op.to_propkey:
					if (!tags[sp - 1] && !Kind.string(stack[sp - 1])) {
						f.pc = pc;
						f.sp = sp;
						var k = Lib.key(StrRope.flattenIf(stack[sp - 1]));
						tags[sp - 1] = false;
						stack[sp - 1] = k;
					}

				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.for_in_start:
					f.pc = pc;
					f.sp = sp;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					var keys:JsArray = Lib.forInKeys(o);
					tags[sp - 1] = false;
					stack[sp - 1] = new ForIn(o == null || Lib.same(o, u) ? o : Lib.toObject(o), keys.nums == null ? keys.items : Lib.toList(keys));
				case Op.for_in_next:
					f.pc = pc;
					f.sp = sp;
					var k = forInNext(stack[sp - 1]);
					if (Lib.same(k, UNINIT)) {
						tags[sp] = false;
						stack[sp++] = u;
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						sp = pushVal(stack, nums, tags, sp, k);
						tags[sp] = false;
						stack[sp++] = false;
					}
				case Op.for_of_start:
					f.pc = pc;
					f.sp = sp;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1);
					var it:Dynamic = Lib.arrayIterator(o), nextFn:Dynamic = it == null ? null : Lib.arrayIteratorNext();
					if (nextFn == null) {
						it = Lib.iterator(o);
						nextFn = Lib.getNamed(it, "next");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = it;
					tags[sp] = false;
					stack[sp++] = nextFn;
					tags[sp] = false;
					stack[sp++] = ITER_MARK;
				case Op.for_of_next:
					f.pc = pc;
					f.sp = sp;
					var v = iterNext(stack, sp - 3 - code[pc++]);
					if (Lib.same(v, UNINIT)) {
						tags[sp] = false;
						stack[sp++] = u;
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						sp = pushVal(stack, nums, tags, sp, v);
						tags[sp] = false;
						stack[sp++] = false;
					}
				#end
				case Op.for_await_of_start:
					f.pc = pc;
					f.sp = sp;
					var it = Promises.asyncIterator(boxAt(stack, nums, tags, sp - 1));
					var nextFn = Lib.getNamed(it, "next");
					tags[sp - 1] = false;
					stack[sp - 1] = it;
					tags[sp] = false;
					stack[sp++] = nextFn;
					tags[sp] = false;
					stack[sp++] = ITER_MARK;
				case Op.for_await_of_next:
					f.pc = pc;
					f.sp = sp;
					var nr = Lib.call(stack[sp - 2], stack[sp - 3], []);
					sp = pushVal(stack, nums, tags, sp, nr);
				case Op.iterator_get_value_done:
					f.pc = pc;
					f.sp = sp;
					var r:Dynamic = boxAt(stack, nums, tags, sp - 1);
					if (!Lib.isObject(r)) Lib.error("TypeError", "Iterator result " + Seed.text(r) + " is not an object");
					var done = Seed.truth(Lib.getNamed(r, "done"));
					var val = done ? u : Lib.getNamed(r, "value");
					storeVal(stack, nums, tags, sp - 1, val);
					// (an iterator that is over is not closed: undefined in its place, iter next catch value)
					if (done) {
						tags[sp - 4] = false;
						stack[sp - 4] = u;
					}
					tags[sp] = false;
					stack[sp++] = done;
				case Op.iterator_next:
					// iter next _ value -> iter next _ result
					f.pc = pc;
					f.sp = sp;
					var nr = Lib.call(stack[sp - 3], stack[sp - 4], [boxAt(stack, nums, tags, sp - 1)]);
					storeVal(stack, nums, tags, sp - 1, nr);
				case Op.iterator_call:
					// iter next _ value -> iter next _ result, whether there was no such method
					f.pc = pc;
					f.sp = sp;
					var flags = code[pc++];
					var method:Dynamic = Lib.getNamed(stack[sp - 4], flags & 1 != 0 ? "throw" : "return");
					if (method == null || Lib.same(method, u)) {
						tags[sp] = false;
						stack[sp++] = true;
					} else {
						var nr = Lib.call(method, stack[sp - 4], flags & 2 != 0 ? [] : [boxAt(stack, nums, tags, sp - 1)]);
						storeVal(stack, nums, tags, sp - 1, nr);
						tags[sp] = false;
						stack[sp++] = false;
					}
				case Op.yield_star:
					// (the inner result's value: the generator makes its own result of it)
					f.pc = pc;
					f.sp = sp;
					var v = Lib.getNamed(boxAt(stack, nums, tags, sp - 1), "value");
					f.stopped = 2;
					Async.suspend(f.gen, 0, 0, "");
					return v;
				case Op.async_yield_star:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 2;
					Async.suspend(f.gen, 0, 0, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.to_string:
					if (tags[sp - 1]) {
						tags[sp - 1] = false;
						stack[sp - 1] = Seed.numberText(nums[sp - 1]);
					} else {
						var v:Dynamic = stack[sp - 1];
						if (!Kind.string(v) && !Std.isOfType(v, StrRope)) {
							f.pc = pc;
							f.sp = sp;
							var sv = Seed.text(v);
							stack[sp - 1] = sv;
						}
					}
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.private_symbol:
					tags[sp] = false;
					stack[sp++] = privateSymbol(consts[code[pc++]]);
				case Op.get_private_field:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var pv = Lib.privateGet(boxAt(stack, nums, tags, sp - 1), stack[sp]);
					storeVal(stack, nums, tags, sp - 1, pv);
				case Op.put_private_field:
					// obj value key ->
					f.pc = pc;
					f.sp = sp;
					sp -= 3;
					Lib.privateSet(boxAt(stack, nums, tags, sp), stack[sp + 2], boxAt(stack, nums, tags, sp + 1));
				case Op.define_private_field:
					// obj key value -> obj
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					Lib.privateDefine(boxAt(stack, nums, tags, sp - 1), stack[sp], boxAt(stack, nums, tags, sp + 1), 0);
				#end
				case Op.private_in:
					// obj key -> whether it has it (a method or an accessor: its class's brand)
					f.pc = pc;
					f.sp = sp;
					sp--;
					var o:Dynamic = boxAt(stack, nums, tags, sp - 1), k:Dynamic = stack[sp];
					if (!Lib.isObject(o)) Lib.error("TypeError", "Cannot use 'in' operator to search for a private member in " + Seed.text(o));
					tags[sp - 1] = false;
					stack[sp - 1] = Std.isOfType(k, JsFunction) ? hasBrand(o, k) : Lib.privateHas(o, k);
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.add_brand:
					f.pc = pc;
					f.sp = sp;
					sp -= 2;
					addBrand(boxAt(stack, nums, tags, sp), boxAt(stack, nums, tags, sp + 1));
				case Op.check_brand:
					if (!hasBrand(boxAt(stack, nums, tags, sp - 2), boxAt(stack, nums, tags, sp - 1))) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Receiver must be an instance of the class that declares the private member");
					}
				case Op.define_class | Op.define_class_computed:
					// parent code -> constructor prototype (computed: the name's key under them)
					f.pc = pc;
					f.sp = sp;
					var computed = code[pc - 1] == Op.define_class_computed;
					var name:String = computed ? Symbols.functionName(Lib.key(boxAt(stack, nums, tags, sp - 3))) : consts[code[pc]];
					var ctor = defineClass(f, boxAt(stack, nums, tags, sp - 2), stack[sp - 1], name, code[pc + 1] & 1 != 0);
					pc += 2;
					tags[sp - 2] = false;
					stack[sp - 2] = ctor;
					tags[sp - 1] = false;
					stack[sp - 1] = ctor.getOwn("prototype");
				#end
				case Op.iterator_check_object:
					var v = boxAt(stack, nums, tags, sp - 1);
					if (!Lib.isObject(v)) {
						f.pc = pc;
						f.sp = sp;
						Lib.error("TypeError", "Iterator result " + Seed.text(v) + " is not an object");
					}
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.iterator_close:
					f.pc = pc;
					f.sp = sp - 3;
					sp -= 3;
					Lib.close(stack[sp], false);
				#end
				case Op.neg:
					if (tags[sp - 1]) {
						nums[sp - 1] = -nums[sp - 1];
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.neg, boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.plus:
					if (!tags[sp - 1]) {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.plus, boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.dec:
					if (tags[sp - 1]) {
						nums[sp - 1] = nums[sp - 1] - 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.dec, boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.inc:
					if (tags[sp - 1]) {
						nums[sp - 1] = nums[sp - 1] + 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.inc, boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.post_dec:
					if (tags[sp - 1]) {
						tags[sp] = true;
						nums[sp] = nums[sp - 1] - 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var v = Operators.toNumeric(boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, v);
						storeVal(stack, nums, tags, sp, Operators.unary(Op.dec, v));
					}
					sp++;
				case Op.post_inc:
					if (tags[sp - 1]) {
						tags[sp] = true;
						nums[sp] = nums[sp - 1] + 1;
					} else {
						f.pc = pc;
						f.sp = sp;
						var v = Operators.toNumeric(boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, v);
						storeVal(stack, nums, tags, sp, Operators.unary(Op.inc, v));
					}
					sp++;
				case Op.not:
					if (tags[sp - 1]) {
						nums[sp - 1] = ~toInt32At(stack, nums, tags, sp - 1);
					} else {
						f.pc = pc;
						f.sp = sp;
						var r = Operators.unary(Op.not, boxAt(stack, nums, tags, sp - 1));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.lnot:
					var res = !truthAt(stack, nums, tags, sp - 1, u);
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.typeof_:
					var tstr = tags[sp - 1] ? Seed.TYPEOF[Seed.NUMBER] : (Std.isOfType(stack[sp - 1], StrRope) ? Seed.TYPEOF[Seed.STRING] : Seed.typeOf(stack[sp - 1]));
					tags[sp - 1] = false;
					stack[sp - 1] = tstr;
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.delete_:
					helder.js.eval.SlowOps.hjBinOp(f, Op.delete_, sp - 2 - L, pc);
					sp--;
				#else
				case Op.delete_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var ok = deleteProperty(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), b.strict);
					tags[sp - 1] = false;
					stack[sp - 1] = ok;
				#end
				case Op.add:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] + nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var ar:Dynamic = StrRope.addSlots(stack[sp - 1], tags[sp - 1], nums[sp - 1], stack[sp], tags[sp], nums[sp]);
						if (ar != null) {
							tags[sp - 1] = false;
							stack[sp - 1] = ar;
						} else {
							ar = Seed.add(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
							storeVal(stack, nums, tags, sp - 1, ar);
						}
					}
				case Op.sub:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] - nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.sub, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.mul:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] * nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.mul, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.div:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = nums[sp - 1] / nums[sp];
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.div, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.mod:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						var x = nums[sp - 1], y = nums[sp];
						// (two small non-negative integers: an integer remainder, no fmod)
						if (x > 0 && y > 0 && x < 2147483648.0 && y < 2147483648.0 && x == Math.ffloor(x) && y == Math.ffloor(y)) {
							nums[sp - 1] = Std.int(x) % Std.int(y);
						} else nums[sp - 1] = Seed.modulo(x, y);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.mod, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.pow:
					helder.js.eval.SlowOps.hjBinOp(f, Op.pow, sp - 2 - L, pc);
					sp--;
				#else
				case Op.pow:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = Seed.power(nums[sp - 1], nums[sp]);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.pow, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				#end
				case Op.shl:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) << (toInt32At(stack, nums, tags, sp) & 31);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.shl, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.sar:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) >> (toInt32At(stack, nums, tags, sp) & 31);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.sar, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.shr:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						var u32 = toInt32At(stack, nums, tags, sp - 1) >>> (toInt32At(stack, nums, tags, sp) & 31);
						nums[sp - 1] = u32 < 0 ? u32 + 4294967296.0 : u32;
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.shr, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.lt:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] < nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), "<");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.lte:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] <= nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), "<=");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.gt:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] > nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), ">");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.gte:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] >= nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Lib.relation(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp), ">=");
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.instanceof_:
					helder.js.eval.SlowOps.hjBinOp(f, Op.instanceof_, sp - 2 - L, pc);
					sp--;
				#else
				case Op.instanceof_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var res = Lib.instanceOf(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				#end
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.in_:
					helder.js.eval.SlowOps.hjBinOp(f, Op.in_, sp - 2 - L, pc);
					sp--;
				#else
				case Op.in_:
					f.pc = pc;
					f.sp = sp;
					sp--;
					var rObj = boxAt(stack, nums, tags, sp);
					if (!Lib.isObject(rObj)) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(Lib.key(boxAt(stack, nums, tags, sp - 1))) + "' in " + Seed.text(rObj));
					var res = Lib.has(rObj, boxAt(stack, nums, tags, sp - 1));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				#end
				case Op.eq:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] == nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = Seed.looseEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.neq:
					sp--;
					var res:Bool;
					if (tags[sp - 1] && tags[sp]) res = nums[sp - 1] != nums[sp];
					else {
						f.pc = pc;
						f.sp = sp + 1;
						res = !Seed.looseEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
					}
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.strict_eq:
					sp--;
					var res = tags[sp - 1] && tags[sp] ? nums[sp - 1] == nums[sp] : (tags[sp - 1] != tags[sp] ? false : Seed.strictEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp)));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.strict_neq:
					sp--;
					var res = tags[sp - 1] && tags[sp] ? nums[sp - 1] != nums[sp] : (tags[sp - 1] != tags[sp] ? true : !Seed.strictEq(boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp)));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.and:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) & toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.and, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.xor:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) ^ toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.xor, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.or:
					sp--;
					if (tags[sp - 1] && tags[sp]) {
						nums[sp - 1] = toInt32At(stack, nums, tags, sp - 1) | toInt32At(stack, nums, tags, sp);
					} else {
						f.pc = pc;
						f.sp = sp + 1;
						var r = Operators.binary(Op.or, boxAt(stack, nums, tags, sp - 1), boxAt(stack, nums, tags, sp));
						storeVal(stack, nums, tags, sp - 1, r);
					}
				case Op.is_undefined_or_null:
					var res = !tags[sp - 1] && (stack[sp - 1] == null || Lib.same(stack[sp - 1], u));
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.is_undefined:
					var res = !tags[sp - 1] && Lib.same(stack[sp - 1], u);
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.is_null:
					var res = !tags[sp - 1] && stack[sp - 1] == null;
					tags[sp - 1] = false;
					stack[sp - 1] = res;
				case Op.nop:

				case Op.import_:
					// (import(): Modules' when it is there, a rejection where it is not)
					f.pc = pc;
					f.sp = sp;
					var spec = boxAt(stack, nums, tags, sp - 1);
					var pr = dynamicImport != null ? dynamicImport(spec, b.url)
						: Lib.callNamed(Builtins.global("Promise"), "reject", [Builtins.makeError("TypeError", "import() is not supported here")]);
					tags[sp - 1] = false;
					stack[sp - 1] = pr;
				case Op.initial_yield:
					f.pc = pc;
					f.sp = sp;
					return INITIAL;
				case Op.yield_:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 1;
					Async.suspend(f.gen, 0, 0, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.await_:
					f.pc = pc;
					f.sp = sp;
					f.stopped = 0;
					Async.suspend(f.gen, 0, 1, "");
					return boxAt(stack, nums, tags, sp - 1);
				case Op.inc_loc:
					var i = L + code[pc++];
					if (tags[i]) nums[i] = nums[i] + 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncLoc(f, i, 1);
					}
				case Op.dec_loc:
					var i = L + code[pc++];
					if (tags[i]) nums[i] = nums[i] - 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncLoc(f, i, -1);
					}
				case Op.inc_var_ref:
					var r = refs[code[pc++]];
					if (r.isNum) r.n = r.n + 1;
					else {
						f.pc = pc;
						f.sp = sp;
						slowIncRef(r);
					}
				case Op.add_loc_loc:
					var d = L + code[pc], s = L + code[pc + 1];
					pc += 2;
					if (tags[d] && tags[s]) {
						nums[d] = nums[d] + nums[s];
					} else {
						f.pc = pc;
						f.sp = sp;
						slowAddLocLoc(f, d, s);
					}
				case Op.cmp_loc_num_jump:
					var li = L + code[pc], ni = code[pc + 1], kind = code[pc + 2];
					var r:Bool;
					if (tags[li]) {
						var p = nums[li], q = numConsts[ni];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpNum(f, li, numConsts[ni], kind);
					}
					seenBranch(b, pc - 1, r == (code[pc + 3] != 0));
					if (r == (code[pc + 3] != 0)) {
						var t = code[pc + 4];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							code = OSR_CODE;
							pc = 0;
							continue;
						}
						#end
						pc = t;
					} else pc += 5;
				case Op.cmp_loc_loc_jump:
					var la = L + code[pc], lb = L + code[pc + 1], kind = code[pc + 2];
					var r:Bool;
					if (tags[la] && tags[lb]) {
						var p = nums[la], q = nums[lb];
						r = if (kind == 0) p < q
							else if (kind == 1) p <= q
							else if (kind == 2) p > q
							else if (kind == 3) p >= q
							else if (kind == 4) p == q
							else p != q;
					} else {
						f.pc = pc;
						f.sp = sp;
						r = slowCmpLocs(f, la, lb, kind);
					}
					seenBranch(b, pc - 1, r == (code[pc + 3] != 0));
					if (r == (code[pc + 3] != 0)) {
						var t = code[pc + 4];
						#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
						if (t <= pc && b.osrState >= 0 && ++b.osrHits >= helder.js.eval.jit.Jit.osrThreshold) {
							f.pc = t;
							code = OSR_CODE;
							pc = 0;
							continue;
						}
						#end
						pc = t;
					} else pc += 5;
				case Op.get_loc_sub_num:
					var li = L + code[pc], q = numConsts[code[pc + 1]];
					pc += 2;
					if (tags[li]) {
						nums[sp] = nums[li] - q;
						tags[sp++] = true;
					} else {
						f.pc = pc;
						f.sp = sp;
						slowLocSubNum(f, li, q, sp);
						sp++;
					}
				case Op.get_loc_add_num:
					var li = L + code[pc], q = numConsts[code[pc + 1]];
					pc += 2;
					if (tags[li]) {
						nums[sp] = nums[li] + q;
						tags[sp++] = true;
					} else {
						f.pc = pc;
						f.sp = sp;
						slowLocAddNum(f, li, q, sp);
						sp++;
					}
				case Op.get_loc_array_el:
					var al = L + code[pc], il = L + code[pc + 1];
					pc += 2;
					if (!tags[al]) {
						if (tags[il]) {
							var o:Dynamic = stack[al];
							if (Std.isOfType(o, JsArray)) {
								var a:JsArray = cast o;
								var fi = nums[il];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx) {
									if (a.nums != null && idx < a.nums.length) {
										nums[sp] = a.nums[idx];
										tags[sp++] = true;
										continue;
									}
									if (a.nums == null && idx < a.items.length) {
										var el:Dynamic = a.items[idx];
										if (!Lib.same(el, Lib.hole)) {
											sp = pushVal(stack, nums, tags, sp, el);
											continue;
										}
									}
								}
							} else if (Std.isOfType(o, JsTypedArray)) {
								var ta:JsTypedArray = cast o;
								var fi = nums[il];
								var idx = Std.int(fi);
								if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
									var data = ta.buffer.data;
									var len = ta.count;
									if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
										nums[sp] = TypedArrays.read(ta, idx);
										tags[sp++] = true;
										continue;
									}
								}
							}
						} else if (Std.isOfType(stack[al], JsObject) && Kind.string(stack[il])) {
							var obj:JsObject = cast stack[al];
							if (obj.bits & JsObject.PROXY == 0) {
								var s = obj.shape;
								var slot = s.slotOf(cast stack[il]);
								if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
									sp = pushVal(stack, nums, tags, sp, obj.getSlot(slot));
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocArrayEl(f, al, il, sp);
					sp++;
				#if !(target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				case Op.put_array_el_loc_num:
					var al = L + code[pc], il = L + code[pc + 1], nv = numConsts[code[pc + 2]];
					pc += 3;
					if (tags[il] && !tags[al]) {
						var o:Dynamic = stack[al];
						if (Std.isOfType(o, JsArray)) {
							var a:JsArray = cast o;
							var fi = nums[il];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
								if (a.nums != null) {
									if (idx < a.nums.length) {
										a.nums[idx] = nv;
										continue;
									}
									if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Arrays.cleanProto()) {
										a.nums.push(nv);
										a.length = a.nums.length;
										continue;
									}
								} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
									a.items[idx] = (nv : Dynamic);
									continue;
								}
							}
						} else if (Std.isOfType(o, JsTypedArray)) {
							var ta:JsTypedArray = cast o;
							var fi = nums[il];
							var idx = Std.int(fi);
							if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
								var data = ta.buffer.data;
								var len = ta.count;
								if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
									TypedArrays.write(ta, idx, nv);
									continue;
								}
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowPutArrayElLocNum(f, al, il, nv, b.strict);
				#end
				case Op.get_loc_field:
					var li = L + code[pc], ci = code[pc + 1];
					pc += 2;
					var raw:Dynamic = consts[ci];
					if (!tags[li] && sited(raw)) {
						var site:Sites.Site = cast raw;
						var o:Dynamic = stack[li];
						if (Std.isOfType(o, JsObject)) {
							var obj:JsObject = cast o;
							var s = obj.shape;
							if (s == site.ownShape) {
								sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
								continue;
							}
							if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
								sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
								continue;
							}
							if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
								sp++;
								continue;
							}
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocField(f, li, ensureSite(b.consts, ci), sp);
					sp++;
				case Op.get_loc_length:
					var li = L + code[pc], si = code[pc + 1];
					pc += 2;
					if (!tags[li]) {
						var o:Dynamic = stack[li];
						if (Std.isOfType(o, JsArray)) {
							nums[sp] = (o : JsArray).length;
							tags[sp++] = true;
							continue;
						}
						if (Kind.string(o)) {
							nums[sp] = (o : String).length;
							tags[sp++] = true;
							continue;
						}
						if (Std.isOfType(o, StrRope)) {
							nums[sp] = (cast o : StrRope).len;
							tags[sp++] = true;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowLocField(f, li, ensureSite(b.consts, si), sp);
					sp++;
				case Op.get_this_field:
					var ci = code[pc++];
					var raw:Dynamic = consts[ci];
					var o:Dynamic = f.self;
					if (sited(raw) && Std.isOfType(o, JsObject)) {
						var site:Sites.Site = cast raw;
						var obj:JsObject = cast o;
						var s = obj.shape;
						if (s == site.ownShape) {
							sp = pushVal(stack, nums, tags, sp, obj.getSlot(site.ownSlot));
							continue;
						}
						if (s == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch) {
							sp = pushVal(stack, nums, tags, sp, site.protoHolder.getSlot(site.protoSlot));
							continue;
						}
						if (icGetFound(site, obj, s, stack, nums, tags, sp, u)) {
							sp++;
							continue;
						}
					}
					f.pc = pc;
					f.sp = sp;
					slowThisField(f, o, ensureSite(b.consts, ci), sp);
					sp++;
				case var op:
					f.pc = pc;
					f.sp = sp;
					return more(f, op);
			}
		}
	}

	// (no function for sure: undefined, null, an object that is none; the rest Lib's call judges)
	static inline function callable(fn:Dynamic):Bool
		return !(fn == null || Lib.same(fn, Lib.undef()) || Std.isOfType(fn, JsObject) && !Std.isOfType(fn, JsFunction));

	// (a call of what is no function: its callee named as its source says it, as V8's message)
	static function notFunction(b:Code, at:Int, fn:Dynamic):Dynamic {
		var name = b.calleeAt(at);
		return Lib.error("TypeError", (name ?? (Lib.same(fn, Lib.undef()) ? "undefined" : Seed.typeOf(fn) == "object" && fn != null ? "object" : Inspect.inspect(fn))) + " is not a function");
	}

	// (the operations that come with the rest of the syntax)
	static function more(f:Frame, op:Int):Dynamic return Lib.error("SyntaxError", "eval: an operation not supported yet (" + op + ")");

	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	public static inline function jitEnsureSite(consts:Vector<Dynamic>, ci:Int):Sites.Site
		return ensureSite(consts, ci);

	public static inline function jitSloppyPut(o:Dynamic, k:Dynamic, v:Dynamic):Void
		sloppyPut(o, k, v);

	public static inline function jitUninitialized(b:Code, slot:Int):Dynamic
		return uninitialized(b, slot);

	public static inline function jitUninitializedRef(b:Code, i:Int):Dynamic
		return uninitializedRef(b, i);

	public static inline function jitGlobalGet(gc:GlobalCache, undef:Bool):Dynamic
		return globalGet(gc, undef);

	// (a slot or lexical binding read as it is: no getter runs)
	public static function jitGlobalCached(gc:GlobalCache):Bool {
		if (gc.epoch != lexEpoch) return false;
		if (gc.lex != null) return true;
		var s = global().shape;
		return s == gc.shape && s.version == gc.version;
	}

	public static inline function jitGlobalPut(gc:GlobalCache, v:Dynamic, strict:Bool):Void
		globalPut(gc, v, strict, false);

	// a compiled function's call in a frame made for it, its value put at dst: false where its code is not entered from
	// here (`always`: from compiled code)
	static inline function recordCallee(caller:Code, callPc:Int, callee:Code):Void {
		// (none for a caller no tier compiles again: what it calls is read only when it is compiled)
		if (caller.jitState < 0) return;
		var m = caller.callTargets;
		if (m == null) {
			m = new Map<Int, Code>();
			caller.callTargets = m;
		}
		var prev = m.get(callPc);
		if (prev == null) m.set(callPc, callee)
		else if (prev != callee && prev != Code.POLY_CALLEE) m.set(callPc, Code.POLY_CALLEE);
	}

	static function ranSlots(nf:Frame, dst:Int, always:Bool):Bool {
		var prevActive = activeDepth;
		activeDepth = nf.depth;
		var ran = always ? helder.js.eval.jit.SlotsJit.runAlways(nf) : helder.js.eval.jit.SlotsJit.run(nf);
		activeDepth = prevActive;
		if (!ran) return false;
		top = nf.savedTop;
		depth = nf.depth;
		var isNum = helder.js.eval.jit.SlotsJit.outIsNum, v:Dynamic = isNum ? null : helder.js.eval.jit.SlotsJit.outVal;
		if (!Lib.same(nf.newTarget, Lib.undef()) && !nf.c.code.isDerivedClassConstructor && (isNum || !Lib.isObject(v))) {
			isNum = false;
			v = nf.self;
		}
		Slots.tags[dst] = isNum;
		if (isNum) Slots.nums[dst] = helder.js.eval.jit.SlotsJit.outNum;
		else Slots.refs[dst] = v;
		return true;
	}

	// (a call of cb run by its leaf code, where it has some (MirTier's, jitState 7 or -2), its arguments from `at` on, its
	// value put at dst: false where the call is made as before)
	static inline function ranLeaf(cb:Code, cc:Closure, self:Dynamic, at:Int, argc:Int, dst:Int):Bool {
		return (cb.jitState == 7 || cb.jitState == -2) && leafAt(cb, cc, self, at, argc, dst);
	}

	static function leafAt(cb:Code, cc:Closure, self:Dynamic, at:Int, argc:Int, dst:Int):Bool {
		var st = helder.js.eval.jit.MirTier.callLeaf(cb, cc, self, at, argc);
		if (st < 0) return false;
		if (st == 0) {
			Slots.nums[dst] = Slots.nums[at];
			Slots.tags[dst] = true;
		} else {
			Slots.tags[dst] = false;
			Slots.refs[dst] = st == 1 ? Lib.undef() : st == 2 ? null : hxmc.unsafe.Mem.obj(hxmc.unsafe.Ptr.ofI64(st));
		}
		return true;
	}

	// (a Frame for code compiled code called without one, made where it calls out or bails: its slots from base on as
	// that code left them, on top of Run's frames as the interpreter's call would make it; jitLeave takes it off again)
	public static function jitFrameAt(fn:JsFunction, c:Closure, base:Int, self:Dynamic, caller:Frame):Frame {
		var b = c.code, d = depth++;
		if (depth > highDepth) highDepth = depth;
		var f = frames[d];
		if (f == null) {
			frames[d] = f = new Frame();
			f.depth = d;
		}
		// (its arguments, which only a run from its start reads: jitResetLocals)
		f.set(fn, c, base, self, Lib.undef(), null);
		f.savedTop = top;
		top = base + b.localCount + b.maxStack;
		if (f.caller != caller) f.caller = caller;
		return f;
	}

	public static inline function jitDepth():Int return depth;

	public static inline function jitTop():Int return top;

	public static inline function jitLeave(d:Int, t:Int):Void {
		depth = d;
		top = t;
	}

	public static inline function jitActive(d:Int):Int {
		var a = activeDepth;
		activeDepth = d;
		return a;
	}

	// (its locals past its arguments undefined, as a call's frame has them: code that bailed before any effect
	// run again from the start. One that keeps its arguments is called directly only with as many as it takes
	// (MirJit's DNL_EXACT) and makes its arguments object first, from the Frame's: they are its first slots, as the
	// call left them)
	public static function jitResetLocals(f:Frame):Void {
		var b = f.c.code, u = Lib.undef();
		if (b.needArgs && f.args == null) f.args = [for (i in 0...b.argCount) boxAt(Slots.refs, Slots.nums, Slots.tags, f.base + i)];
		for (i in b.argCount...b.localCount) {
			Slots.tags[f.base + i] = false;
			Slots.refs[f.base + i] = u;
		}
		f.pc = 0;
		f.sp = f.stackBase;
	}

	// the rest of a function compiled code came to an operation of it does not have, from f.pc on
	public static function jitResume(f:Frame):Dynamic {
		var active = activeDepth, cur = current, caller = f.caller;
		activeDepth = caller == null ? -1 : caller.depth;
		if (activeDepth < 0) current = caller;
		// (thrown out of f: put back as well, or the catch that takes it would look for a handler in f's caller)
		var r:Dynamic = try exec(f, false, null) catch (e:Dynamic) {
			activeDepth = active;
			current = cur;
			throw e;
		}
		activeDepth = active;
		current = cur;
		return r;
	}

	// the operations of iterators, classes and private names, `at` the top value's slot
	public static function jitRareOp(f:Frame, op:Int, a0:Int, at:Int):Void {
		var S = f.S, N = Slots.nums, T = Slots.tags, i = f.base + at, u = Lib.undef();
		inline function at_(d:Int):Dynamic return boxAt(S, N, T, i - d);
		f.sp = i + 1;
		switch op {
			case Op.for_of_start:
				var it:Dynamic = Lib.arrayIterator(at_(0)), next:Dynamic = it == null ? null : Lib.arrayIteratorNext();
				if (next == null) {
					it = Lib.iterator(at_(0));
					next = Lib.getNamed(it, "next");
				}
				T[i] = T[i + 1] = T[i + 2] = false;
				S[i] = it;
				S[i + 1] = next;
				S[i + 2] = ITER_MARK;
			case Op.for_of_next:
				var v:Dynamic = iterNext(S, i - 2 - a0);
				var done = Lib.same(v, UNINIT);
				storeVal(S, N, T, i + 1, done ? u : v);
				T[i + 2] = false;
				S[i + 2] = done;
			case Op.iterator_close:
				f.sp = i - 2;
				Lib.close(S[i - 2], false);
			case Op.check_ctor:
				if (Lib.same(f.newTarget, u)) Lib.error("TypeError", "Class constructor " + f.c.code.name + " cannot be invoked without 'new'");
			case Op.check_ctor_return:
				var isObj = !T[i] && Lib.isObject(S[i]);
				if (!isObj && (T[i] || !Lib.same(S[i], u))) Lib.error("TypeError", "Derived constructors may only return object or undefined");
				T[i + 1] = false;
				S[i + 1] = !isObj;
			case Op.init_ctor:
				var parent = Lib.prototypeOf(f.fn);
				if (!Lib.isConstructor(parent)) Lib.error("TypeError", "Super constructor " + Seed.text(parent) + " of anonymous class is not a constructor");
				var made:Dynamic = Lib.construct(parent, f.args, f.newTarget);
				T[i + 1] = false;
				S[i + 1] = made;
			case Op.get_super:
				var o:Dynamic = at_(0);
				T[i] = false;
				S[i] = Lib.isObject(o) ? Lib.prototypeOf(o) : null;
			case Op.get_super_value:
				var p:Dynamic = at_(1);
				var v:Dynamic = p == null ? u : Lib.getKey(p, Lib.key(at_(0)), at_(2));
				storeVal(S, N, T, i - 2, v);
			case Op.set_home_object:
				var fn:Dynamic = at_(0);
				if (Std.isOfType(fn, JsFunction) && (fn : JsFunction).code != null) setHome(fn, S[i - 1]);
			case Op.define_class | Op.define_class_computed:
				// (a0: the name's constant, and whether it has a parent)
				var name:String = op == Op.define_class_computed ? Symbols.functionName(Lib.key(at_(2))) : f.c.code.consts[a0 >> 1];
				var ctor = defineClass(f, at_(1), S[i], name, a0 & 1 != 0);
				T[i - 1] = T[i] = false;
				S[i - 1] = ctor;
				S[i] = ctor.getOwn("prototype");
			case Op.private_symbol:
				T[i + 1] = false;
				S[i + 1] = privateSymbol(f.c.code.consts[a0]);
			case Op.get_private_field:
				var v:Dynamic = Lib.privateGet(at_(1), S[i]);
				storeVal(S, N, T, i - 1, v);
			case Op.put_private_field:
				Lib.privateSet(at_(2), S[i], at_(1));
			case Op.define_private_field:
				Lib.privateDefine(at_(2), S[i - 1], at_(0), 0);
			case Op.add_brand:
				addBrand(at_(1), at_(0));
			case _: // check_brand
				if (!hasBrand(at_(1), at_(0))) Lib.error("TypeError", "Receiver must be an instance of the class that declares the private member");
		}
	}

	public static inline function jitGlobalPutInit(gc:GlobalCache, v:Dynamic, strict:Bool):Void
		globalPut(gc, v, strict, true);

	public static inline function jitDeleteVar(name:String):Bool
		return deleteVar(name);

	public static inline function jitClosure(b:Code, f:Frame):JsFunction
		return closure(b, f);

	public static inline function jitResumeThrow(nf:Frame, e:Dynamic, at:Int):Dynamic
		return exec(nf, true, e, at);

	public static inline function jitArguments(f:Frame, kind:Int):Dynamic
		return arguments(f, kind);

	// (a strict function's arguments object, made at its start from its n slots at base: what a direct call, which passes
	// as many as it takes, gave it)
	public static function jitArgumentsAt(base:Int, n:Int):Dynamic {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags;
		return new JsArguments([for (i in 0...n) boxAt(S, N, T, base + i)], null, new Accessor(Builtins.thrower, Builtins.thrower));
	}

	public static inline function jitThrowError(name:String, type:Int):Dynamic
		return throwError(name, type);

	public static inline function jitDeleteProperty(o:Dynamic, k:Dynamic, strict:Bool):Bool
		return deleteProperty(o, k, strict);

	public static inline function jitDefineMethod(f:Frame, obj:Dynamic, k:Dynamic, fn:Dynamic, flags:Int):Void
		defineMethod(f, obj, k, fn, flags);

	public static inline function jitSetName(f:Dynamic, name:String):Void
		setName(f, name);

	public static inline function jitAppend(arr:Dynamic, idx:Dynamic, source:Dynamic):Float
		return append(arr, idx, source);

	public static inline function jitCopyDataProperties(target:Dynamic, source:Dynamic, excluded:Dynamic):Void
		copyDataProperties(target, source, excluded);

	public static inline function jitPropKey(v:Dynamic):Dynamic
		return propKey(v);

	static var cleanForInEpoch = -1;
	static var cleanForInObjProto:Shapes.Shape = null;

	static function checkCleanObjProtoForIn():Bool {
		var op = Builtins.ObjectProto;
		if (op == null || op.proto != null) return false;
		var s = op.shape;
		if (s != cleanForInObjProto) {
			var attrs = s.attrs, keys = s.keys;
			for (i in 0...keys.length) if (keys[i] != null && attrs[i] & (Attr.HIDDEN | Attr.PRIVATE) == 0 && !Symbols.isSymbolKey(keys[i])) return false;
			cleanForInObjProto = s;
		}
		Shapes.watch(op, null);
		cleanForInEpoch = Shapes.epoch;
		return true;
	}

	// Math.max or min applied to a plain array of numbers (fn, self, list at base): its result at base, false where it
	// is not one
	static function fold(stack:Refs, tags:Tags, base:Int):Bool {
		if (tags[base] || tags[base + 2] || fastFor != Builtins.ArrayProto) return false;
		var fn:Dynamic = stack[base], list:Dynamic = stack[base + 2];
		if (!Std.isOfType(fn, JsFunction) || !Std.isOfType(list, JsArray)) return false;
		var id = (fn : JsFunction).fast, a:JsArray = list, ns = a.nums;
		if (id != MAX && id != MIN || a.bits & JsObject.PROXY != 0 || !Lib.arrayIteration(a)) return false;
		var max = id == MAX, r = max ? Math.NEGATIVE_INFINITY : Math.POSITIVE_INFINITY, nan = false;
		inline function see(m:Float) {
			if (m != m) nan = true;
			else if (m == r ? m == 0 && max == (1 / m > 0) : (m > r) == max) r = m;
		}
		if (ns != null) {
			if (ns.length != a.length) return false;
			for (m in ns) see(m);
		} else {
			var items = a.items;
			if (items.length != a.length) return false;
			for (x in items) if (!Kind.number(x)) return false;
			for (x in items) see(x);
		}
		tags[base] = true;
		Slots.nums[base] = nan ? Math.NaN : r;
		return true;
	}

	public static function jitApply(f:Frame, slot:Int, pc:Int):Bool {
		var stack = f.S, nums = Slots.nums, tags = Slots.tags;
		var base = f.base + slot;
		if (fold(stack, tags, base)) return true;
		var count = spread(stack, nums, tags, base + 2, false);
		if (count < 0) return false;
		// Swap [fn, self] at [base, base + 1] to [self, fn] for jitSlotsCall(..., isMethod=true)
		var ft = tags[base], fn = ft ? nums[base] : 0.0, fv:Dynamic = ft ? null : stack[base];
		copySlot(stack, nums, tags, base, base + 1);
		tags[base + 1] = ft;
		if (ft) nums[base + 1] = fn else stack[base + 1] = fv;
		var was = top, end = base + 2 + count;
		if (end > top) top = end;
		try {
			jitSlotsCall(f, count, base + 2, pc, true);
		} catch (e:Dynamic) {
			top = was;
			throw e;
		}
		top = was;
		return true;
	}

	public static function jitForInStart(f:Frame, slot:Int):Void {
		var i = f.base + slot, u = Lib.undef();
		if (forInPlain(f.S, i)) return;
		var o:Dynamic = boxAt(f.S, Slots.nums, Slots.tags, i);
		var keys:JsArray = Lib.forInKeys(o);
		Slots.tags[i] = false;
		f.S[i] = new ForIn(o == null || Lib.same(o, u) ? o : Lib.toObject(o), keys.nums == null ? keys.items : Lib.toList(keys));
	}

	// for_in_start's over a plain object (whose prototype has no keys to list) at i: false where it is not one
	static function forInPlain(S:Refs, i:Int):Bool {
		if (Slots.tags[i]) return false;
		var raw:Dynamic = S[i];
		if (!Std.isOfType(raw, JsObject)) return false;
		var obj:JsObject = cast raw;
		var s = obj.shape;
		if (obj.form != Form.PLAIN || obj.bits & JsObject.PROXY != 0 || s.layout != null || s.dict || !s.plain || s.indexed()) return false;
		var p = obj.proto;
		if (p != null && (p != Builtins.ObjectProto || Shapes.epoch != cleanForInEpoch && !checkCleanObjProtoForIn()) && !Objects.bareChain(p)) return false;
		S[i] = new ForIn(obj, cast s.keys);
		return true;
	}

	public static inline function jitForInPlain(i:Int):Bool
		return forInPlain(Slots.refs, i);

	// for_in_next's (i its key's slot, the ForIn below it) where it runs no code: the object's shape as the list was
	// made, or the list over; false where a key might be gone (a has, which a proxy in its chain answers)
	public static function jitForInNextQuiet(i:Int):Bool {
		if (Slots.tags[i - 1] || !Std.isOfType(Slots.refs[i - 1], ForIn)) return false;
		var e:ForIn = cast Slots.refs[i - 1];
		var over = e.i >= e.keys.length;
		if (!over && (e.shape == null || (e.obj : JsObject).shape != e.shape)) return false;
		Slots.tags[i] = false;
		Slots.refs[i] = over ? Lib.undef() : e.keys[e.i++];
		Slots.tags[i + 1] = false;
		Slots.refs[i + 1] = over;
		return true;
	}

	// a call of a built-in at argStart (its function below its arguments, its this below that for a method) that runs no
	// code: Function.prototype.call of hasOwnProperty, hasOwnProperty, charCodeAt, push; false where it is none or might
	public static function jitQuietFast(argc:Int, argStart:Int, isMethod:Bool):Bool {
		var tags = Slots.tags, stack = Slots.refs;
		if (tags[argStart - 1] || !Std.isOfType(stack[argStart - 1], JsFunction)) return false;
		var id = (stack[argStart - 1] : JsFunction).fast;
		if (id == 0 && isMethod && argc >= 1 && !tags[argStart - 2] && !tags[argStart])
			return helder.js.Regex.quietExec(stack[argStart - 1], stack[argStart - 2], stack[argStart], argStart - 2);
		switch id {
			case CALL:
				if (!isMethod || argc != 2 || tags[argStart - 2] || !Std.isOfType(stack[argStart - 2], JsFunction)
					|| (stack[argStart - 2] : JsFunction).fast != HAS_OWN) return false;
			case HAS_OWN | CHAR_CODE_AT | PUSH:
			case _:
				return false;
		}
		return runFast(null, id, argc, argStart, -1, isMethod ? argStart - 2 : argStart - 1, isMethod);
	}

	// for_of_next's (`i` the top value's slot) of an array's, a Map's, a Set's or a string's own iterator, where it runs
	// no code: false where it might
	public static function jitForOfNext(i:Int, a0:Int):Bool {
		var S = Slots.refs, N = Slots.nums, T = Slots.tags, at = i - 2 - a0;
		if (T[at] || T[at + 1] || !Std.isOfType(S[at], JsIterator) || !steps(S[at + 1])) return false;
		var it:JsIterator = cast S[at];
		var t:Dynamic = it.target;
		if (it.finished) return false;
		if (Std.isOfType(t, JsArray)) {
			// (an element past the array's own: its prototype's, which may be a getter)
			var a:JsArray = cast t, k = it.index;
			if (a.bits & JsObject.PROXY != 0) return false;
			if (k < a.length) {
				var n = Std.int(k);
				if (n != k || (a.nums != null ? n >= a.nums.length : n >= a.items.length || Lib.same(a.items[n], Lib.hole))) return false;
			}
		} else if (!Std.isOfType(t, JsMap) && !Kind.string(t)) return false;
		var v:Dynamic = Builtins.iteratorStep(it);
		var done = Lib.same(v, Lib.finished);
		if (done) {
			it.finished = true;
			S[at] = Lib.undef();
		}
		storeVal(S, N, T, i + 1, done ? Lib.undef() : v);
		T[i + 2] = false;
		S[i + 2] = done;
		return true;
	}

	// (an iterator Lib.close does nothing for)
	public static function jitClosesNothing(it:Dynamic):Bool
		return it == null || Lib.same(it, Lib.undef()) || Std.isOfType(it, JsIterator) && !(it : JsObject).hasOwn("return");

	public static inline function jitClosureOf(b:Code, c:Closure, S:Refs, base:Int):JsFunction
		return closureOf(b, c, S, base);

	public static function jitForInNext(f:Frame, slot:Int):Void {
		var i = f.base + slot, u = Lib.undef();
		var k:Dynamic = forInNext(f.S[i - 1]);
		if (Lib.same(k, UNINIT)) {
			Slots.tags[i] = false;
			f.S[i] = u;
			Slots.tags[i + 1] = false;
			f.S[i + 1] = true;
		} else {
			storeVal(f.S, Slots.nums, Slots.tags, i, k);
			Slots.tags[i + 1] = false;
			f.S[i + 1] = false;
		}
	}

	#end

	public static inline function jitCleanArrayProto():Bool
		return Arrays.cleanProto();

	// Zero-copy call bridge for SlotsJit and the interpreter: arguments are already at Slots[argStart .. argStart + argc - 1].
	// Writes result directly into Slots[isMethod ? argStart - 2 : argStart - 1].
	public static function jitSlotsCall(f:Frame, argc:Int, argStart:Int, pc:Int, isMethod:Bool):Void {
		var u = Lib.undef();
		var stack = f.S, nums = Slots.nums, tags = Slots.tags;
		var dst = isMethod ? argStart - 2 : argStart - 1;
		var fnIsNum = tags[argStart - 1];
		var fn:Dynamic = fnIsNum ? null : stack[argStart - 1];
		if (!fnIsNum && Std.isOfType(fn, JsFunction)) {
			var jfn:JsFunction = cast fn;
			var hasBoundSelf = false;
			var boundSelfVal:Dynamic = u;
			if (jfn.boundFn != null && jfn.bits & JsObject.PROXY == 0) {
				var ba = jfn.boundArgs;
				var bf = jfn.boundFn;
				if (ba == null) {
					boundSelfVal = jfn.boundSelf;
					jfn = bf;
					hasBoundSelf = true;
				} else if (ba.length <= 4 && bf.bits & JsObject.PROXY == 0 && bf.kind < JsFunction.BASE && (bf.code != null || bf.fixed != null || bf.native != null)) {
					var bn = ba.length;
					var newStart = top > argStart + argc ? top : argStart + argc;
					if (newStart + bn + argc <= Slots.end) {
						for (bi in 0...bn) storeVal(stack, nums, tags, newStart + bi, ba[bi]);
						for (ai in 0...argc) copySlot(stack, nums, tags, newStart + bn + ai, argStart + ai);
						boundSelfVal = jfn.boundSelf;
						jfn = bf;
						hasBoundSelf = true;
						argStart = newStart;
						argc += bn;
					}
				}
			}
			var cc:Closure = jfn.code;
			if (cc != null && jfn.kind < JsFunction.BASE && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
				if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
				var cb = cc.code;
				if (cb.code == null) Resolve.ensureCompiled(cb);
				#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
				recordCallee(f.c.code, pc - 2, cb);
				#end
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (cb.jitState >= 0 && cb.jitState != 2 && cb.jitState != 5 && cb.jitState != 7 && helder.js.eval.jit.Jit.tryRun(cb, nums, tags, argStart, argc, cc.refs)) {
					if (helder.js.eval.jit.Jit.outUndef) {
						tags[dst] = false;
						stack[dst] = u;
					} else {
						tags[dst] = true;
						nums[dst] = helder.js.eval.jit.Jit.outNum;
					}
					return;
				}
				#end
				var rawSelf:Dynamic = hasBoundSelf ? boundSelfVal : (isMethod ? boxAt(stack, nums, tags, argStart - 2) : u);
				var cself:Dynamic = hasBoundSelf || isMethod ? thisOf(cb, rawSelf) : (cb.strict || cb.isArrow ? u : global());
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (ranLeaf(cb, cc, cself, argStart, argc, dst)) return;
				#end
				var cn = cb.localCount, cbase = argStart;
				if (cbase + cn + cb.maxStack > Slots.end) {
					storeVal(stack, nums, tags, dst, invoke(jfn, rawSelf, stack, nums, tags, argStart, argc, u));
					return;
				}
				var nf = enter(jfn, cc, cb, cbase, argc, cself, u, cb.needArgs ? slice(stack, nums, tags, argStart, argc) : null);
				if (nf.caller != f) nf.caller = f;
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (cb.jitState == 5) {
					helder.js.eval.jit.SlotsJit.maybeSpecialize(cb);
					if (ranSlots(nf, dst, true)) return;
				}
				// (MirTier's code entered here as at a call the interpreter makes, not through another exec)
				if (cb.jitState == 7 && ranSlots(nf, dst, true)) return;
				#end
				var r:Dynamic = run(nf);
				storeVal(stack, nums, tags, dst, r);
				return;
			}
			if (cc == null && (jfn.fixed != null || jfn.native != null)) {
				if (!hasBoundSelf) {
					if (fastFor != Builtins.ArrayProto) initFast();
					var fast = jfn.fast;
					if (fast != 0 && (mapOp(fast) ? runMap(fast, stack, argc, argStart, dst, isMethod) : strOp(fast) ? runSlice(fast, stack, argc, argStart, dst, isMethod) : runFast(f, fast, argc, argStart, pc, dst, isMethod))) return;
				}
				var mself:Dynamic = hasBoundSelf ? boundSelfVal : (isMethod ? boxAt(stack, nums, tags, argStart - 2) : u);
				inline function arg(i:Int):Dynamic return i < argc ? boxAt(stack, nums, tags, argStart + i) : u;
				var r:Dynamic = jfn.fixed != null && argc <= 3 ? jfn.fixed(mself, arg(0), arg(1), arg(2))
					: jfn.native(mself, argc == 0 ? [] : slice(stack, nums, tags, argStart, argc), u);
				storeVal(stack, nums, tags, dst, r);
				return;
			}
		}
		var mself:Dynamic = isMethod ? boxAt(stack, nums, tags, argStart - 2) : u;
		var r:Dynamic = !fnIsNum && interpreted(fn) ? invoke(fn, mself, stack, nums, tags, argStart, argc, u)
			: !fnIsNum && callable(fn) ? callOut(fn, mself, stack, nums, tags, argStart, argc)
			: notFunction(f.c.code, pc - 2, boxAt(stack, nums, tags, argStart - 1));
		storeVal(stack, nums, tags, dst, r);
	}

	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	public static function jitSlotsCallCtor(f:Frame, argc:Int, argStart:Int, pc:Int):Void {
		var u = Lib.undef();
		var stack = f.S, nums = Slots.nums, tags = Slots.tags;
		var dst = argStart - 2;
		if (!tags[argStart - 2] && !tags[argStart - 1] && Std.isOfType(stack[argStart - 2], JsFunction)) {
			var jfn:JsFunction = cast stack[argStart - 2];
			var target:Dynamic = stack[argStart - 1];
			var cc:Closure = jfn.code;
			if (cc != null && jfn == target && jfn.kind != JsFunction.METHOD && jfn.bits & JsObject.PROXY == 0 && cc.code.funcKind == FuncKind.NORMAL && cc.realm == currentRealm) {
				if (depth >= MAX_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
				var cb = cc.code;
				if (cb.code == null) Resolve.ensureCompiled(cb);
				#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
				recordCallee(f.c.code, pc - 2, cb);
				#end
				if (cb.jitState == 0 || cb.jitState == 6) helder.js.eval.jit.Jit.tryCompile(cb);
				var cself:Dynamic = !cb.isDerivedClassConstructor
					? (cb.isClassConstructor ? Lib.allocate(target, Lib.protoFrom(target, Builtins.ObjectProto)) : new JsObject(Lib.protoFrom(target, Builtins.ObjectProto)))
					: thisOf(cb, u);
				var cn = cb.localCount, cbase = argStart;
				if (cbase + cn + cb.maxStack > Slots.end) {
					storeVal(stack, nums, tags, dst, invoke(jfn, u, stack, nums, tags, argStart, argc, target));
					return;
				}
				var nf = enter(jfn, cc, cb, cbase, argc, cself, target, cb.needArgs ? slice(stack, nums, tags, argStart, argc) : null);
				if (nf.caller != f) nf.caller = f;
				if (cb.jitState == 5 && ranSlots(nf, dst, true)) return;
				var r:Dynamic = run(nf);
				var res:Dynamic = !cb.isDerivedClassConstructor && !Lib.isObject(r) ? nf.self : r;
				storeVal(stack, nums, tags, dst, res);
				return;
			}
		}
		var fn:Dynamic = boxAt(stack, nums, tags, argStart - 2), target:Dynamic = boxAt(stack, nums, tags, argStart - 1);
		var r:Dynamic = interpreted(fn) && fn == target && (fn : JsFunction).kind != JsFunction.METHOD && (fn : JsFunction).bits & JsObject.PROXY == 0
			? invoke(fn, u, stack, nums, tags, argStart, argc, target)
			: Lib.construct(fn, slice(stack, nums, tags, argStart, argc), target);
		storeVal(stack, nums, tags, dst, r);
	}

	static function finishOsrReturn(f:Frame, b:Code, u:Dynamic):Frame {
		var rt = helder.js.eval.jit.Jit.outIsNum;
		var rn = rt ? helder.js.eval.jit.Jit.outNum : 0.0;
		var rv:Dynamic = rt ? null : helder.js.eval.jit.Jit.outVal;
		if (!Lib.same(f.newTarget, u) && !b.isDerivedClassConstructor && (rt || !Lib.isObject(rv))) {
			rt = false;
			rv = f.self;
		}
		top = f.savedTop;
		depth = f.depth;
		var caller = f.caller;
		activeDepth = caller.depth;
		var cstack = caller.S, cnums = caller.N, ctags = caller.T, csp = caller.sp;
		ctags[csp] = rt;
		if (rt) cnums[csp] = rn else cstack[csp] = rv;
		caller.sp = csp + 1;
		return caller;
	}
	#end
}
