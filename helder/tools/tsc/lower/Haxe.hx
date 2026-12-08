package helder.tools.tsc.lower;

import haxe.ds.Vector;
import hxmc.ir.Ir;
import helder.tools.tsc.ir.Builder;
import helder.tools.tsc.lower.Api;

// Calls from the compiled TypeScript program into helder's Haxe API,
// straight to the functions Haxe's typing lowered (their IR names: hxmc's,
// the manifest's classes' idents), each value converted by the type the
// manifest gives (typescript's README): a JavaScript value into a Haxe parameter
// (a number into an Int or a Float, a string, a Bool, a Read, an instance
// checked, an array's elements, a function as a closure of the parameter's
// signature, a structure field by field; else untyped, Interop.toHaxe), a
// Haxe result back (Interop.toJs, numbers as they are). The Interop
// functions it calls are where values cross.
@:access(helder.tools.tsc.lower.Frontend)
class Haxe {
	final f:Frontend;
	final p:Program;
	public final manifest:Manifest;
	final funcs:Map<String, FuncInfo> = [];
	final classInfos:Map<String, ClassInfo> = [];
	final globals:Map<String, Int> = [];
	final closures:Map<String, LambdaInfo> = [];
	var serial = 0;

	public function new(f:Frontend, p:Program, manifest:Manifest) {
		this.f = f;
		this.p = p;
		this.manifest = manifest;
		for (fn in p.funcs) funcs.set(fn.name, fn);
		for (c in p.classes) classInfos.set(c.name, c);
		for (i in 0...p.globals.length) globals.set(p.globals[i].name, i);
		for (li in p.lambdas) closures.set(li.fn.name, li);
	}

	var b(get, never):Builder;

	function get_b():Builder return f.b;

	// ---- the program's functions, classes and statics by name

	public function fn(name:String):FuncInfo {
		var x = funcs.get(name);
		if (x == null) throw "TSHX004: helder's " + name + " is not in the program (the manifest's keep names it: helder.tools.tsc.api.Manifest)";
		return x;
	}

	public function hasFn(name:String):Bool return funcs.exists(name);

	// a Haxe class path's (or a module's subtype's: TestRenderer.TestNode) hxmc class
	public function classInfo(path:String):Null<ClassInfo> {
		var c = classInfos.get(path);
		if (c != null) return c;
		var m = manifest.cls(path);
		return m == null ? null : classInfos.get(m.path);
	}

	// a static's global (its index), by its IR name
	public function global(name:String):Null<Int> return globals.get(name);

	// a static function as a closure (hxmc's: <name>__sclos, made when Haxe names it as a value)
	public function staticClosure(name:String):Ex {
		var li = closures.get(name + "__sclos");
		if (li == null) throw "TSHX004: helder's " + name + " as a value is not in the program";
		return ENewClos(li, new Vector(0));
	}

	public function interop(name:String):FuncInfo return fn("helder_js_Interop_" + name);

	// a call, its result a temp (undefined: Void)
	public function call(fi:FuncInfo, args:Array<Ex>):Ex {
		var xs = [for (i in 0...fi.args.length) i < args.length ? b.coerce(args[i], fi.args[i].ty) : zero(fi.args[i].ty)];
		if (fi.sret) xs[xs.length - 1] = resultSlot(fi);
		if (fi.ret == TVoid) {
			b.out.push(SExpr(ECall(fi, Vector.fromArrayCopy(xs))));
			return ENull(TRef(RAny));
		}
		return b.temp(ECall(fi, Vector.fromArrayCopy(xs)));
	}

	// (an argument not given: its default (an optional one's constant, as
	// hxmc's call sites give it), else null, 0, false)
	function missing(a:Null<HArg>, t:Ty):Ex {
		var v:Dynamic = a == null ? null : a.value;
		if (v == null) return zero(t);
		return switch t {
			case TI32: EInt(Std.int(v));
			case TF64: EF64(v);
			case TBool: ECast(TBool, EInt(v == true ? 1 : 0));
			case TRef(RStr): EStr(v);
			case _: b.coerce(Std.isOfType(v, String) ? EStr(v) : Std.isOfType(v, Bool) ? ECast(TBool, EInt(v ? 1 : 0)) : Std.isOfType(v, Int) ? EInt(v) : EF64(v), t);
		}
	}

	public static function zero(t:Ty):Ex return switch t {
		case TI32 | TU8: EInt(0);
		case TBool: ECast(TBool, EInt(0));
		case TF64: EF64(0);
		case TI64: EConv(I2L, EInt(0));
		case _: ENull(t);
	}

	// ---- representations of Haxe types

	// the IR type a Haxe type's values have (in a structure's field, a closure's signature)
	public function ty(t:HType):Ty return switch t {
		case HInt: TI32;
		case HFloat: TF64;
		case HBool: TBool;
		case HVoid: TVoid;
		case HString: TRef(RStr);
		case HNull(x): switch ty(x) {
				case TI32 | TF64 | TBool: TRef(RAny);
				case r: r;
			}
		case HFn(args, ret): TRef(RClos(p.sig([for (a in args) ty(a.t)], ty(ret))));
		case HAbstract(_, _, under, null): ty(under);
		case HAbstract(_, _, under, _): ty(under);
		case _: TRef(RAny);
	}

	// ---- JavaScript into Haxe

	// e (a JavaScript value, or a typed one: a number, a string, a Bool) as
	// Haxe's t, into a slot of IR type to
	public function toHaxe(e:Ex, t:HType, to:Ty, where:String):Ex {
		var from = Ir.typeOf(e);
		// (a structure made Haxe's already: ApiCalls.apiArguments' of an object literal)
		if (from.match(TRef(RAnon)) && HTypes.bare(t).match(HAnon(_))) return b.coerce(e, to);
		return switch t {
			case HInt:
				from == TF64 ? EConv(F2I, e) : from == TI32 ? e : call(interop("int"), [any(e), EStr(where)]);
			case HFloat:
				from == TF64 ? e : call(interop("float"), [any(e), EStr(where)]);
			case HBool:
				from == TBool ? e : call(interop("bool"), [any(e), EStr(where)]);
			case HString:
				from.match(TRef(RStr)) ? e : call(interop("string"), [any(e), EStr(where)]);
			case HNull(x) if (x.match(HInt | HFloat | HBool) || isNode(x)):
				// (a scalar or null, boxed)
				var v = b.temp(any(e));
				var l = b.local("nullable", to);
				b.out.push(SIf(nullish(v), b.block(() -> b.out.push(SSet(l, ENull(to)))), b.block(() -> {
					var s = toHaxe(v, x, ty(x), where);
					b.out.push(SSet(l, b.coerce(b.temp(EBox(Ir.typeOf(s), s)), to)));
				})));
				ELocal(l);
			case HAbstract(path, _, _, _) if (path == NODE):
				nodeToHaxe(e, where);
			case HAbstract(path, _, _, _) if (path == MODS):
				// (their names, or the bits as a number)
				from == TF64 ? EConv(F2I, e) : from == TI32 ? e : call(interop("mods"), [any(e), EStr(where)]);
			case HAbstract(path, _, _, _) if (path == COLOR):
				// (a number as it is, a CSS string parsed)
				from == TF64 ? EConv(F2I, e) : from == TI32 ? e : call(interop("color"), [any(e), EStr(where)]);
			case HNull(x) if (mathOf(x) != null && to.match(TRef(RObj(_)))):
				// (an optional math value: its struct's box, or null)
				var box = switch to {
					case TRef(RObj(ci)): ci;
					case _: throw "unreachable";
				}
				var v = b.temp(any(e));
				var l = b.local("nullable", to);
				b.out.push(SIf(nullish(v), b.block(() -> b.out.push(SSet(l, ENull(to)))), b.block(() -> {
					var values = mathValues(v, mathOf(x), where);
					var o = b.temp(ENewObj(box));
					var at = b.temp(EFieldAddr(box, 0, o));
					for (k in 0...values.length)
						b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([at, EInt(8 * k), values[k]]), TVoid)));
					b.out.push(SSet(l, o));
				})));
				ELocal(l);
			case HAbstract(path, _, _, _) if (MATH.exists(path) && to.match(TStruct(_))):
				ECast(to, mathToHaxe(e, MATH.get(path), where));
			case HAbstract(path, _, _, _) if (MATH.exists(path) && to.match(TRef(RObj(_)))):
				// (a math value stored as its struct's box: an array's element, a structure's field)
				var box = switch to {
					case TRef(RObj(ci)): ci;
					case _: throw "unreachable";
				}
				var values = mathValues(e, MATH.get(path), where);
				var o = b.temp(ENewObj(box));
				var at = b.temp(EFieldAddr(box, 0, o));
				for (k in 0...values.length)
					b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([at, EInt(8 * k), values[k]]), TVoid)));
				o;
			case HNull(x) if (to.match(TRef(_))):
				// (null or undefined: null, the rest converted)
				var v = b.temp(any(e));
				var l = b.local("nullable", to);
				b.out.push(SIf(nullish(v), b.block(() -> b.out.push(SSet(l, ENull(to)))), b.block(() -> b.out.push(SSet(l, b.coerce(toHaxe(v, x, to, where), to))))));
				ELocal(l);
			case HNull(x) | HAbstract(_, _, x, _):
				toHaxe(e, x, to, where);
			// (a Read of a type parameter's values, or of an array of them: generic
			// code only passes them on, so they stay the program's: a For's items
			// given back as they are)
			case HRead(x) if (opaque(x)):
				b.coerce(call(interop("readerOf"), [any(e)]), to);
			case HRead(HAbstract(path, _, _, _)) if (path == COLOR):
				b.coerce(call(interop("colorReader"), [any(e), EStr(where)]), to);
			case HRead(_):
				b.coerce(call(interop("reader"), [any(e)]), to);
			case HBytes(_):
				b.coerce(call(interop("bytes"), [any(e), EStr(where)]), to);
			case HClass("Date", _):
				b.coerce(call(interop("date"), [any(e), EStr(where)]), to);
			case HClass(path, _):
				var ci = classInfo(path);
				if (ci == null) b.coerce(call(interop("toHaxe"), [any(e)]), to) else b.coerce(checked(ci, e, where), to);
			case HArray(x):
				var items = call(interop("items"), [any(e), EStr(where)]);
				var elem = switch to {
					case TRef(RArr(t)): t;
					case _: TRef(RAny);
				}
				var out = b.local("items", TRef(RArr(elem)));
				b.out.push(SSet(out, ENewArr(elem, new Vector(0))));
				var i = b.local("i", TI32);
				b.out.push(SSet(i, EInt(0)));
				var list = b.temp(items);
				b.out.push(SLoop(b.block(() -> {
					b.out.push(SIf(EBin(Ge, ELocal(i), EArrLen(list)), Vector.fromArrayCopy([SBreak]), new Vector(0)));
					var v = b.temp(EArrGet(TRef(RAny), list, ELocal(i)));
					b.out.push(SArrPush(elem, out, b.coerce(toHaxe(v, x, elem, where), elem)));
					b.out.push(SSet(i, EBin(Add, ELocal(i), EInt(1))));
				})));
				b.coerce(ELocal(out), to);
			case HFn(args, ret):
				switch to {
					case TRef(RClos(s)): adapter(e, s, args, ret, where);
					case _: b.coerce(call(interop("toHaxe"), [any(e)]), to);
				}
			case HAnon(fields):
				var o = b.temp(any(e));
				b.coerce(structure(o, fields, where), to);
			case HView(_) | HDynamic | HParam(_) | HEnum(_) | HVoid:
				b.coerce(call(interop("toHaxe"), [any(e)]), to);
		}
	}

	static function opaque(t:HType):Bool
		return switch t {
			case HParam(_): true;
			case HNull(x) | HArray(x): opaque(x);
			case _: false;
		}

	// the IR type a structure's field of Haxe type t has: ty's, a math
	// value's its struct's box (as hxmc stores a struct in a structure's
	// field, Null<Vec4> or Vec4 alike)
	public function fieldTy(t:HType):Ty {
		var box = mathBox(t);
		return box != null ? TRef(RObj(box)) : ty(t);
	}

	// (a math type's struct's box, null when the program boxes none: hxmc's
	// box of a struct class, named by its class, its native name's __box)
	function mathBox(t:HType):Null<ClassInfo>
		return switch t {
			case HNull(x): mathBox(x);
			case HAbstract(path, _, under, _) if (MATH.exists(path)):
				switch under {
					case HClass(data, _):
						var direct = classInfos.get(data);
						if (direct != null && StringTools.endsWith(direct.ident, "__box")) return direct;
						var name = data.split(".").pop();
						for (ci in classInfos)
							if (StringTools.endsWith(ci.ident, "__box") && (ci.name == name || StringTools.endsWith(ci.name, "." + name))) return ci;
						null;
					case _: null;
				}
			case _: null;
		}

	// a structure of fields from a JavaScript object's properties (each converted by its type)
	function structure(o:Ex, fields:Array<HArg>, where:String):Ex {
		var shape = [for (x in fields) {name: x.name, ty: fieldTy(x.t)}];
		var values = [for (x in fields) {
			var v = b.temp(call(interop("field"), [o, EStr(x.name)]));
			fieldValue(v, x, where);
		}];
		var s = p.shape(shape);
		var sorted = [for (k in 0...s.fields.length) values[shape.indexOf(Lambda.find(shape, x -> x.name == s.fields[k].name))]];
		return b.temp(ENewAnon(s, Vector.fromArrayCopy(sorted)));
	}

	// (a field's value: undefined, when optional, its type's null)
	public function fieldValue(v:Ex, x:HArg, where:String):Ex {
		var t = fieldTy(x.t);
		if (!x.opt) return b.coerce(toHaxe(v, x.t, t, where), t);
		var l = b.local("field", t);
		b.out.push(SIf(nullish(v), b.block(() -> b.out.push(SSet(l, zero(t)))), b.block(() -> b.out.push(SSet(l, b.coerce(toHaxe(v, x.t, t, where), t))))));
		return ELocal(l);
	}

	// a structure from values given by name (a component's props: the
	// JavaScript values of those given, converted; the others null)
	public function props(fields:Array<HArg>, given:Map<String, Ex>, where:String):Ex {
		var shape = [for (x in fields) {name: x.name, ty: fieldTy(x.t)}];
		var values = new Map<String, Ex>();
		for (x in fields) {
			var v = given.get(x.name);
			values.set(x.name, v == null ? zero(fieldTy(x.t)) : fieldValue(b.temp(any(v)), x, where));
		}
		var s = p.shape(shape);
		return b.temp(ENewAnon(s, Vector.fromArrayCopy([for (k in 0...s.fields.length) values.get(s.fields[k].name)])));
	}

	function nullish(v:Ex):Ex return b.temp(ECall(interop("isNullish"), Vector.fromArrayCopy([any(v)])));

	function any(e:Ex):Ex return b.coerce(e, TRef(RAny));

	// a JavaScript function as a closure of signature s (args and ret: the
	// Haxe function type's), null for null or undefined: its arguments made
	// JavaScript's, its result Haxe's
	// (pass: the arguments given the program's function, its first ones; -1, all)
	public function adapter(e:Ex, s:SigInfo, args:Array<HArg>, ret:HType, where:String, pass = -1):Ex {
		var js = b.local("function", TRef(RAny));
		b.out.push(SSet(js, any(e)));
		var fi = Builder.func(p, "adapter" + serial++, s.ret);
		fi.args = [new Local(0, "closure", TRef(RAny))].concat([for (i in 0...s.args.length) new Local(i + 1, "a" + i, s.args[i])]);
		// (a struct result, a math value: written to the caller's memory, the
		// address its last argument, and that address returned, as hxmc's
		// closures of a struct return it (FuncInfo.sret); a slot of this
		// frame would be gone when the caller reads it: zeros natively, a
		// trap as wasm32)
		var sret = switch s.ret {
			case TStruct(_, size):
				fi.sret = true;
				var a = new Local(s.args.length + 1, "sret", TI64);
				fi.args.push(a);
				{local: a, size: size};
			case _: null;
		}
		var li = new LambdaInfo(p.lambdas.length, s, Vector.fromArrayCopy([js]), fi);
		p.lambdas.push(li);
		fi.lambda = li;
		var outer = f.b;
		f.b = new Builder(p, fi);
		var target = b.temp(ECapture(li, 0, ELocal(fi.args[0])));
		var given = pass < 0 ? s.args.length : pass < s.args.length ? pass : s.args.length;
		var list = b.temp(ENewArr(TRef(RAny), Vector.fromArrayCopy([for (i in 0...given) any(toJs(ELocal(fi.args[i + 1]), i < args.length ? args[i].t : HDynamic))])));
		var r = b.temp(ECall(interop("call"), Vector.fromArrayCopy([target, list])));
		if (s.ret == TVoid) b.out.push(SReturn(null));
		else if (sret != null) {
			var to = ELocal(sret.local);
			var math = mathOf(ret);
			if (math != null) {
				// (the components written straight there)
				var values = mathValues(r, math, where);
				for (k in 0...values.length)
					b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([to, EInt(8 * k), values[k]]), TVoid)));
			} else {
				// (another struct: made here, then copied there word by word)
				var from = b.temp(ECast(TI64, toHaxe(r, ret, s.ret, where)));
				for (k in 0...(sret.size >> 3))
					b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([to, EInt(8 * k), ECallHost("hxmc_unsafe_Mem_getF64", Vector.fromArrayCopy([from, EInt(8 * k)]), TF64)]), TVoid)));
			}
			b.out.push(SReturn(ECast(s.ret, to)));
		} else b.out.push(SReturn(b.coerce(toHaxe(r, ret, s.ret, where), s.ret)));
		b.finish();
		f.b = outer;
		var l = b.local("closure", TRef(RClos(s)));
		b.out.push(SIf(nullish(ELocal(js)), b.block(() -> b.out.push(SSet(l, ENull(TRef(RClos(s)))))), b.block(() -> b.out.push(SSet(l, ENewClos(li, Vector.fromArrayCopy([ELocal(js)])))))));
		return ELocal(l);
	}

	// ---- Haxe into JavaScript

	// a Haxe value of type t as the program's
	public function toJs(e:Ex, t:HType):Ex {
		var from = Ir.typeOf(e);
		return switch [from, HTypes.bare(t)] {
			case [TVoid, _]: b.runtime("getUndefined", []);
			case [TStruct(_), _] if (mathOf(t) != null): mathToJs(e, mathOf(t));
			case [TI32, _] if (isNode(t)): nodeToJs(e);
			case [TI32, _] if (is(t, MODS)):
				call(interop("modsToJs"), [e]);
			case [TI32, _] if (is(t, COLOR)):
				// (unsigned, as a program writes one: 0xff3366ff)
				var v = b.temp(e), l = b.local("color", TF64);
				b.out.push(SSet(l, EConv(I2F, v)));
				b.out.push(SIf(EBin(Lt, v, EInt(0)), b.block(() -> b.out.push(SSet(l, EBin(FAdd, ELocal(l), EF64(4294967296.0))))), b.block(() -> {})));
				ELocal(l);
			case [TI32, _]: EConv(I2F, e);
			case [TF64 | TBool, _]: e;
			case [TRef(RStr), _]: e;
			case [_, HBytes(kind)]: call(interop("bytesToJs"), [any(e), EStr(kind)]);
			case _: call(interop("toJs"), [any(e)]);
		}
	}

	// ---- the math types: Haxe's struct values, helder/core/math's classes

	// helder.core.math's vectors, matrix and quaternion (abstracts over
	// @:hxmc.struct classes: immutable values) as helder/core/math's
	// classes (helder/core/math/index.ts, the program's: immutable too), by
	// value both ways: the components copied, so neither side sees the
	// other's (Declarations names them so)
	public static final MATH = [
		"helder.core.math.Vec2" => "Vec2",
		"helder.core.math.Vec3" => "Vec3",
		"helder.core.math.Vec4" => "Vec4",
		"helder.core.math.Mat4" => "Mat4",
		"helder.core.math.Quat" => "Quat"
	];

	static final COMPONENTS = ["Vec2" => ["x", "y"], "Vec3" => ["x", "y", "z"], "Vec4" => ["x", "y", "z", "w"], "Quat" => ["x", "y", "z", "w"]];

	// (helder/core/math's class of that name, the program's)
	function mathClass(name:String):Null<helder.tools.tsc.lower.Classes.ClassLayout> {
		f.wanted.set("helder/core/math/index.ts", true);
		for (c in f.classes.all)
			if (c.name == name && StringTools.endsWith(StringTools.replace(c.node.file.path, "\\", "/"), "helder/core/math/index.ts")) return c;
		return null;
	}

	// (a math type's name, its HNull's too)
	static function mathOf(t:HType):Null<String>
		return switch t {
			case HNull(x): mathOf(x);
			case HAbstract(path, _, _, _): MATH.get(path);
			case _: null;
		}

	// (the memory a struct result is written to: a slot of the caller's frame)
	function resultSlot(fi:FuncInfo):Ex {
		var size = switch fi.ret {
			case TStruct(_, n): n;
			case _: 8;
		}
		return b.temp(ECallHost("hxmc_unsafe_Mem_structSlot", Vector.fromArrayCopy([EInt((size + 7) & ~7), EInt(8)]), TI64));
	}

	function components(name:String):Array<String>
		return name == "Mat4" ? [for (c in ["c0", "c1", "c2", "c3"]) for (k in ["x", "y", "z", "w"]) c + "." + k] : COMPONENTS.get(name);

	// a value of helder/core/math's class as Haxe's struct (its components copied into a slot of this frame)
	function mathToHaxe(e:Ex, name:String, where:String):Ex {
		var values = mathValues(e, name, where);
		var slot = b.temp(ECallHost("hxmc_unsafe_Mem_structSlot", Vector.fromArrayCopy([EInt(8 * values.length), EInt(8)]), TI64));
		for (k in 0...values.length)
			b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([slot, EInt(8 * k), values[k]]), TVoid)));
		return slot;
	}

	// a value of helder/core/math's class's components, in the struct's order (checked an instance)
	function mathValues(e:Ex, name:String, where:String):Array<Ex> {
		var c = mathClass(name);
		if (c == null) throw where + ": TSHX001: a " + name + " of helder/core/math is needed here: import helder/core/math";
		var o = b.temp(f.reps.store(b, e, TRef(RObj(c.info)), where));
		var values:Array<Ex> = [];
		if (name == "Mat4") {
			var v4 = mathClass("Vec4");
			for (col in ["c0", "c1", "c2", "c3"]) {
				var v = b.temp(f.reps.store(b, f.reps.fieldGet(b, c, o, col, where), TRef(RObj(v4.info)), where));
				for (k in ["x", "y", "z", "w"]) values.push(b.temp(f.reps.fieldGet(b, v4, v, k, where)));
			}
		} else
			for (k in COMPONENTS.get(name)) values.push(b.temp(f.reps.fieldGet(b, c, o, k, where)));
		return values;
	}

	// a Haxe struct value (its address) as a new instance of helder/core/math's class
	function mathToJs(e:Ex, name:String):Ex {
		var c = mathClass(name);
		if (c == null) throw "TSHX004: helder/core/math's " + name + " is not in the program (import helder/core/math)";
		var at = b.temp(ECast(TI64, e));
		// (the components read first: the instances' allocations may move nothing, but a field's address is raw)
		var n = name == "Mat4" ? 16 : COMPONENTS.get(name).length;
		var values = [for (k in 0...n) b.temp(ECallHost("hxmc_unsafe_Mem_getF64", Vector.fromArrayCopy([at, EInt(8 * k)]), TF64))];
		function make(c:helder.tools.tsc.lower.Classes.ClassLayout, fields:Array<Ex>):Ex {
			var o = b.temp(f.reps.allocate(b, c, EGlobal(c.prototype, TRef(RAny))));
			var names = c.fields();
			for (k in 0...names.length)
				b.out.push(SSetField(c.info, f.reps.slot(c, names[k]), o, b.coerce(fields[k], c.info.fields[f.reps.slot(c, names[k])].ty)));
			return o;
		}
		if (name != "Mat4") return make(c, values);
		var v4 = mathClass("Vec4");
		return make(c, [for (col in 0...4) make(v4, values.slice(4 * col, 4 * col + 4))]);
	}

	// ---- helder.scene's Node: a handle (an abstract over Int), helder/scene's class

	// helder.scene.Node as helder/scene's Node (helder/scene/index.ts, the
	// program's: an object of its id, the handle), both ways by its id
	// (Declarations names it so); Node.NONE is a Node of id 0
	public static inline var NODE = "helder.scene.Node";
	// helder.core.Color: a number or a CSS string (Interop.color)
	public static inline var COLOR = "helder.core.Color";
	// helder.core.input.Mods: the names of the keys (Interop.mods, modsToJs)
	public static inline var MODS = "helder.core.input.Mods";

	static function is(t:HType, abstractPath:String):Bool
		return switch t {
			case HNull(x): is(x, abstractPath);
			case HAbstract(path, _, _, _): path == abstractPath;
			case _: false;
		}

	static function isNode(t:HType):Bool
		return switch t {
			case HNull(x): isNode(x);
			case HAbstract(path, _, _, _): path == NODE;
			case _: false;
		}

	// (helder/scene's class Node, the program's)
	function nodeClass():Null<helder.tools.tsc.lower.Classes.ClassLayout> {
		f.wanted.set("helder/scene/index.ts", true);
		for (c in f.classes.all)
			if (c.name == "Node" && StringTools.endsWith(StringTools.replace(c.node.file.path, "\\", "/"), "helder/scene/index.ts")) return c;
		return null;
	}

	// a Node of helder/scene's as its handle (checked an instance: TSHX100 where it is not)
	function nodeToHaxe(e:Ex, where:String):Ex {
		var c = nodeClass();
		if (c == null) throw where + ": TSHX001: a Node of helder/scene is needed here: import helder/scene";
		var o = b.temp(f.reps.store(b, e, TRef(RObj(c.info)), where));
		var id = b.temp(b.coerce(f.reps.fieldGet(b, c, o, "id", where), TF64));
		return b.temp(EConv(F2I, id));
	}

	// a handle as a new Node of helder/scene's
	function nodeToJs(e:Ex):Ex {
		var c = nodeClass();
		if (c == null) throw "TSHX004: helder/scene's Node is not in the program (import helder/scene)";
		var id = b.temp(EConv(I2F, e));
		var o = b.temp(f.reps.allocate(b, c, EGlobal(c.prototype, TRef(RAny))));
		b.out.push(SSetField(c.info, f.reps.slot(c, "id"), o, b.coerce(id, c.info.fields[f.reps.slot(c, "id")].ty)));
		return o;
	}

	// ---- calls

	// a static of class c called with the program's values (null: not given)
	// (converted: the arguments are Haxe's values already)
	public function callStatic(c:MClass, m:MMember, args:Array<Null<Ex>>, where:String, converted = false):Ex {
		var fi = fn(m.via ?? m.owner + "_" + m.name);
		return invoke(fi, null, m.type, args, where, converted);
	}

	// a method of the instance obj (a Haxe value)
	public function callMethod(c:MClass, m:MMember, obj:Ex, args:Array<Null<Ex>>, where:String):Ex {
		// (a coroutine's wrapper: a static, the instance its first argument)
		var fi = fn(m.via ?? m.owner + "_" + m.name);
		return invoke(fi, obj, m.type, args, where);
	}

	function invoke(fi:FuncInfo, self:Null<Ex>, t:HType, args:Array<Null<Ex>>, where:String, converted = false):Ex {
		var params = switch t {
			case HFn(a, _): a;
			case _: [];
		}
		var ret = switch t {
			case HFn(_, r): r;
			case _: HDynamic;
		}
		var skip = self == null ? 0 : 1;
		var xs:Array<Ex> = self == null ? [] : [b.coerce(self, fi.args[0].ty)];
		for (i in skip...fi.args.length) {
			var k = i - skip;
			var to = fi.args[i].ty;
			var a = k < args.length ? args[k] : null;
			var h = k < params.length ? params[k].t : HDynamic;
			xs.push(a == null ? missing(k < params.length ? params[k] : null, to) : b.coerce(converted ? a : toHaxe(a, h, to, where), to));
		}
		if (fi.sret) xs[xs.length - 1] = resultSlot(fi);
		var call:Ex = self != null && fi.selfClass != null && dispatched(fi) ? ECallDispatch(fi.dispatchSel, p.selectors[fi.dispatchSel].sig, Vector.fromArrayCopy(xs)) : ECall(fi,
			Vector.fromArrayCopy(xs));
		if (fi.ret == TVoid) {
			b.out.push(SExpr(call));
			return b.runtime("getUndefined", []);
		}
		return toJs(b.temp(call), ret);
	}

	// (a method a subclass of its class overrides: called through its selector)
	function dispatched(fi:FuncInfo):Bool {
		if (fi.dispatchSel < 0) return false;
		var name = p.selectors[fi.dispatchSel].name;
		for (c in p.classes) if (c != fi.selfClass && c.methods.exists(name)) {
			var k = c.sup;
			while (k != null && k != fi.selfClass) k = k.sup;
			if (k != null) return true;
		}
		return false;
	}

	// a new instance of class c
	public function construct(c:MClass, args:Array<Null<Ex>>, where:String):Ex {
		var ci = classInfo(c.path);
		if (ci == null) throw "TSHX004: helder's class " + c.path + " is not in the program";
		var o = b.temp(ENewObj(ci));
		var fi = fn(c.ident + "_new");
		var params = switch c.ctor {
			case HFn(a, _): a;
			case _: [];
		}
		var xs:Array<Ex> = [b.coerce(o, fi.args[0].ty)];
		for (i in 1...fi.args.length) {
			var a = i - 1 < args.length ? args[i - 1] : null;
			var h = i - 1 < params.length ? params[i - 1].t : HDynamic;
			xs.push(a == null ? missing(i - 1 < params.length ? params[i - 1] : null, fi.args[i].ty) : b.coerce(toHaxe(a, h, fi.args[i].ty, where), fi.args[i].ty));
		}
		b.out.push(SExpr(ECall(fi, Vector.fromArrayCopy(xs))));
		return call(interop("toJs"), [any(o)]);
	}

	// the program's value as an instance of class c (checked), or null
	public function instance(c:MClass, v:Ex, where:String):Ex {
		var ci = classInfo(c.path);
		if (ci == null) throw "TSHX004: helder's class " + c.path + " is not in the program";
		return checked(ci, v, where);
	}

	// (the program's value as an instance of the class at path, checked)
	public function instanceOfPath(path:String, v:Ex, where:String):Ex {
		var ci = classInfo(path);
		if (ci == null) throw "TSHX004: helder's class " + path + " is not in the program";
		return checked(ci, v, where);
	}

	// (the program's value, unwrapped, as an instance of ci: null, or checked)
	function checked(ci:ClassInfo, e:Ex, where:String):Ex {
		var v = b.temp(call(interop("unwrap"), [any(e)]));
		b.out.push(SIf(EBin(RefNe, v, ENull(TRef(RAny))), b.block(() -> b.out.push(SIf(ENot(EInstOf(ci, v)),
			b.block(() -> b.runtime("diverge", [EStr("a " + ci.name), v, EStr(where)])), new Vector(0)))), new Vector(0)));
		return b.temp(ECast(TRef(RObj(ci)), v));
	}

	// a member read: a field, a property's getter, a constant, a method as a function
	public function getMember(c:MClass, m:MMember, obj:Null<Ex>, where:String):Ex {
		if (m.kind == "const") return constant(m);
		if (m.get != null) {
			var g = fn(m.getVia ?? m.owner + "_" + m.get);
			return toJs(obj == null ? call(g, []) : call(g, [instance(c, obj, where)]), m.type);
		}
		if (m.kind == "method") return call(interop("toJs"), [obj == null ? staticClosure(m.via ?? m.owner + "_" + m.name) : fail(where, "a method of helder's read as a value: call it")]);
		if (obj == null) {
			var g = global(c.ident + "_" + m.name);
			if (g == null) throw "TSHX004: helder's " + c.path + "." + m.name + " is not in the program";
			return toJs(b.temp(EGlobal(g, p.globals[g].ty)), m.type);
		}
		var ci = classInfo(c.path);
		var o = b.temp(instance(c, obj, where));
		var i = ci.fieldIndex(m.name);
		// (a struct stored in the object: read where it is, before anything allocates)
		if (ci.fields[i].ty.match(TStruct(_))) return toJs(b.temp(EFieldAddr(ci, i, o)), m.type);
		return toJs(b.temp(EField(ci, i, o)), m.type);
	}

	// a member written
	public function setMember(c:MClass, m:MMember, obj:Null<Ex>, v:Ex, where:String) {
		if (m.kind != "var" || m.readonly) fail(where, c.path + "." + m.name + " is read only");
		if (m.set != null) {
			var s = fn(m.owner + "_" + m.set);
			var to = s.args[s.args.length - (s.sret ? 2 : 1)].ty;
			call(s, obj == null ? [toHaxe(v, m.type, to, where)] : [instance(c, obj, where), toHaxe(v, m.type, to, where)]);
			return;
		}
		if (obj == null) {
			var g = global(c.ident + "_" + m.name);
			if (g == null) throw "TSHX004: helder's " + c.path + "." + m.name + " is not in the program";
			b.out.push(SSetGlobal(g, b.coerce(toHaxe(v, m.type, p.globals[g].ty, where), p.globals[g].ty)));
			return;
		}
		var ci = classInfo(c.path);
		var o = b.temp(instance(c, obj, where));
		var i = ci.fieldIndex(m.name);
		switch ci.fields[i].ty {
			case TStruct(_, size):
				// (a struct stored in the object: the value made, then copied in, word by word)
				var from = b.temp(toHaxe(v, m.type, ci.fields[i].ty, where));
				var to = b.temp(EFieldAddr(ci, i, o));
				for (k in 0...(size >> 3))
					b.out.push(SExpr(ECallHost("hxmc_unsafe_Mem_setF64", Vector.fromArrayCopy([to, EInt(8 * k), ECallHost("hxmc_unsafe_Mem_getF64", Vector.fromArrayCopy([ECast(TI64, from), EInt(8 * k)]), TF64)]), TVoid)));
				return;
			case _:
		}
		b.out.push(SSetField(ci, i, o, b.coerce(toHaxe(v, m.type, ci.fields[i].ty, where), ci.fields[i].ty)));
	}

	function constant(m:MMember):Ex
		return Std.isOfType(m.value, String) ? EStr(m.value) : Std.isOfType(m.value, Bool) ? ECast(TBool, EInt(m.value ? 1 : 0)) : EF64(m.value);

	static function fail(where:String, message:String):Dynamic throw where + ": TSHX001: " + message;
}
