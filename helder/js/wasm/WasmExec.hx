package helder.js.wasm;

import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.FPHelper;
import helder.js.BigInts;
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Values;
import helder.js.wasm.WasmGc;
import helder.js.wasm.WasmIr;
import helder.js.wasm.WasmTypes;
import hxmc.I64;

// Where a function with tries last could throw, or goes on after a catch, and what each try caught
private class Mark {
	public var pc = 0;
	public final caught:Array<Dynamic> = [];

	public function new() {}
}

// WebAssembly instantiation, JS<->Wasm call marshaling, and flat-slot IR interpreter
// with hot-function JIT hook (WasmJit).
class WasmExec {
	static inline var MAX_CALL_DEPTH = 512;
	static inline var I32_MIN:Int = -2147483648;
	static inline var I32_MAX:Int = 2147483647;
	static inline var I64_ZERO:I64 = (0 : I64);
	static inline var I64_ONE:I64 = (1 : I64);
	static inline var I64_NEG1:I64 = (-1 : I64);
	static final I64_MIN:I64 = ((-2147483648 : I64) << 32);
	static final I64_MAX:I64 = ~((-2147483648 : I64) << 32);

	static var callDepth:Int = 0;

	// Hooks installed by WebAssembly.hx to wrap/unwrap JS WebAssembly objects cleanly
	public static var unwrapFunc:Dynamic->Null<WasmFuncRef> = null;
	public static var unwrapMemory:Dynamic->Null<WasmMemory> = null;
	public static var unwrapTable:Dynamic->Null<WasmTable> = null;
	public static var unwrapGlobal:Dynamic->Null<WasmGlobal> = null;
	public static var unwrapTag:Dynamic->Null<WasmTag> = null;
	public static var wrapFunc:WasmFuncRef->Dynamic = null;

	// ---- Bit & I64 conversion helpers

	public static inline function u32ToI64(v:Int):I64
		return ((v : I64) << 32) >>> 32;

	public static inline function makeI64(hi:Int, lo:Int):I64
		return ((hi : I64) << 32) | u32ToI64(lo);

	public static inline function i64Hi(v:I64):Int
		return (v >>> 32).toInt();

	public static inline function i64Lo(v:I64):Int
		return v.toInt();

	public static inline function f32ToSlot(f:Float):I64
		return u32ToI64(FPHelper.floatToI32(f));

	public static inline function slotToF32(s:I64):Float
		return FPHelper.i32ToFloat(s.toInt());

	public static inline function f64ToSlot(f:Float):I64 {
		var x = FPHelper.doubleToI64(f);
		return makeI64(x.high, x.low);
	}

	public static inline function slotToF64(s:I64):Float
		return FPHelper.i64ToDouble(i64Lo(s), i64Hi(s));

	static inline function haxeInt64ToI64(v:haxe.Int64):I64
		return makeI64(v.high, v.low);

	static inline function i64ToHaxeInt64(v:I64):haxe.Int64
		return haxe.Int64.make(i64Hi(v), i64Lo(v));

	static inline function u64Lt(a:I64, b:I64):Bool
		return (a ^ I64_MIN) < (b ^ I64_MIN);

	static inline function u64Le(a:I64, b:I64):Bool
		return (a ^ I64_MIN) <= (b ^ I64_MIN);

	static inline function u64Gt(a:I64, b:I64):Bool
		return (a ^ I64_MIN) > (b ^ I64_MIN);

	static inline function u64Ge(a:I64, b:I64):Bool
		return (a ^ I64_MIN) >= (b ^ I64_MIN);

	static function u64Div(n:I64, d:I64):I64 {
		if (d == I64_ZERO) throw new WasmError("runtime", "integer divide by zero");
		if (n >= I64_ZERO && d > I64_ZERO) return n / d;
		if (d < I64_ZERO) return u64Lt(n, d) ? I64_ZERO : I64_ONE;
		var q = ((n >>> 1) / d) << 1;
		var r = n - q * d;
		if (!u64Lt(r, d)) q = q + I64_ONE;
		return q;
	}

	static function u64Rem(n:I64, d:I64):I64 {
		if (d == I64_ZERO) throw new WasmError("runtime", "integer divide by zero");
		if (n >= I64_ZERO && d > I64_ZERO) return n % d;
		if (d < I64_ZERO) return u64Lt(n, d) ? n : n - d;
		var q = ((n >>> 1) / d) << 1;
		var r = n - q * d;
		if (!u64Lt(r, d)) r = r - d;
		return r;
	}

	static function clz32(x:Int):Int {
		if (x == 0) return 32;
		var n = 0;
		var v = x;
		if ((v & 0xFFFF0000) == 0) {
			n += 16;
			v <<= 16;
		}
		if ((v & 0xFF000000) == 0) {
			n += 8;
			v <<= 8;
		}
		if ((v & 0xF0000000) == 0) {
			n += 4;
			v <<= 4;
		}
		if ((v & 0xC0000000) == 0) {
			n += 2;
			v <<= 2;
		}
		if ((v & 0x80000000) == 0) n += 1;
		return n;
	}

	static function ctz32(x:Int):Int {
		if (x == 0) return 32;
		var n = 0;
		var v = x;
		if ((v & 0x0000FFFF) == 0) {
			n += 16;
			v >>>= 16;
		}
		if ((v & 0x000000FF) == 0) {
			n += 8;
			v >>>= 8;
		}
		if ((v & 0x0000000F) == 0) {
			n += 4;
			v >>>= 4;
		}
		if ((v & 0x00000003) == 0) {
			n += 2;
			v >>>= 2;
		}
		if ((v & 0x00000001) == 0) n += 1;
		return n;
	}

	static function popcnt32(x:Int):Int {
		var v = x;
		v = v - ((v >>> 1) & 0x55555555);
		v = (v & 0x33333333) + ((v >>> 2) & 0x33333333);
		v = (v + (v >>> 4)) & 0x0F0F0F0F;
		return (((v : I64) * (0x01010101 : I64)).toInt()) >>> 24;
	}

	static inline function clz64(x:I64):Int {
		var hi = i64Hi(x);
		return hi != 0 ? clz32(hi) : 32 + clz32(i64Lo(x));
	}

	static inline function ctz64(x:I64):Int {
		var lo = i64Lo(x);
		return lo != 0 ? ctz32(lo) : 32 + ctz32(i64Hi(x));
	}

	static inline function popcnt64(x:I64):Int
		return popcnt32(i64Hi(x)) + popcnt32(i64Lo(x));

	static inline function isNegZero(x:Float):Bool
		return x == 0.0 && (1.0 / x) < 0.0;

	static function truncF64(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		var r = x < 0.0 ? Math.fceil(x) : Math.ffloor(x);
		return (r == 0.0 && x < 0.0) ? -0.0 : r;
	}

	static function nearestF64(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		var f = Math.ffloor(x);
		var diff = x - f;
		var r:Float;
		if (diff < 0.5) r = f;
		else if (diff > 0.5) r = f + 1.0;
		else r = (f % 2.0 == 0.0) ? f : f + 1.0;
		return (r == 0.0 && x < 0.0) ? -0.0 : r;
	}

	static function minF64(a:Float, b:Float):Float {
		if (Math.isNaN(a) || Math.isNaN(b)) return Math.NaN;
		if (a == 0.0 && b == 0.0) return (isNegZero(a) || isNegZero(b)) ? -0.0 : 0.0;
		return a < b ? a : b;
	}

	static function maxF64(a:Float, b:Float):Float {
		if (Math.isNaN(a) || Math.isNaN(b)) return Math.NaN;
		if (a == 0.0 && b == 0.0) return (!isNegZero(a) || !isNegZero(b)) ? 0.0 : -0.0;
		return a > b ? a : b;
	}

	static function floatToI64Signed(x:Float):I64 {
		var t = truncF64(x);
		if (t == -9223372036854775808.0) return I64_MIN;
		var neg = t < 0.0;
		var a = neg ? -t : t;
		var hi = Math.ffloor(a / 4294967296.0);
		var lo = a - hi * 4294967296.0;
		var loI = lo >= 2147483648.0 ? Std.int(lo - 4294967296.0) : Std.int(lo);
		var hiI = Std.int(hi);
		var res = makeI64(hiI, loI);
		return neg ? -res : res;
	}

	static function floatToI64Unsigned(x:Float):I64 {
		var t = truncF64(x);
		if (t <= 0.0) return I64_ZERO;
		var hi = Math.ffloor(t / 4294967296.0);
		var lo = t - hi * 4294967296.0;
		var loI = lo >= 2147483648.0 ? Std.int(lo - 4294967296.0) : Std.int(lo);
		var hiI = hi >= 2147483648.0 ? Std.int(hi - 4294967296.0) : Std.int(hi);
		return makeI64(hiI, loI);
	}

	// Exact IEEE 754 round-to-nearest-even conversion from unsigned 64-bit integer to f64
	static function u64ToF64(v:I64):Float {
		if (v == I64_ZERO) return 0.0;
		var lz = clz64(v);
		var bits = 64 - lz;
		if (bits <= 53) {
			var hi = i64Hi(v);
			var lo = i64Lo(v);
			var hiF:Float = hi < 0 ? (hi : Float) + 4294967296.0 : (hi : Float);
			var loF:Float = lo < 0 ? (lo : Float) + 4294967296.0 : (lo : Float);
			return hiF * 4294967296.0 + loF;
		}
		// Shift right so 53 bits remain, keeping sticky bit for exact round-to-nearest-even
		var shift = bits - 53;
		var shifted = v >>> shift;
		var half = I64_ONE << (shift - 1);
		var rem = v & ((I64_ONE << shift) - I64_ONE);
		if (u64Gt(rem, half) || (rem == half && (shifted & I64_ONE) == I64_ONE)) {
			shifted = shifted + I64_ONE;
		}
		var hi = i64Hi(shifted);
		var lo = i64Lo(shifted);
		var hiF:Float = hi < 0 ? (hi : Float) + 4294967296.0 : (hi : Float);
		var loF:Float = lo < 0 ? (lo : Float) + 4294967296.0 : (lo : Float);
		return (hiF * 4294967296.0 + loF) * Math.pow(2.0, shift);
	}

	static function i64ToF64(v:I64):Float {
		if (v >= I64_ZERO) return u64ToF64(v);
		if (v == I64_MIN) return -9223372036854775808.0;
		return -u64ToF64(-v);
	}

	// Exact IEEE 754 round-to-nearest-even conversion from unsigned 64-bit integer to f32
	static function u64ToF32(v:I64):Float {
		if (v == I64_ZERO) return 0.0;
		var lz = clz64(v);
		var bits = 64 - lz;
		if (bits <= 24) return FPHelper.i32ToFloat(FPHelper.floatToI32(u64ToF64(v)));
		var shift = bits - 24;
		var shifted = v >>> shift;
		var half = I64_ONE << (shift - 1);
		var rem = v & ((I64_ONE << shift) - I64_ONE);
		if (u64Gt(rem, half) || (rem == half && (shifted & I64_ONE) == I64_ONE)) {
			shifted = shifted + I64_ONE;
		}
		return FPHelper.i32ToFloat(FPHelper.floatToI32((shifted.toInt() : Float) * Math.pow(2.0, shift)));
	}

	static function i64ToF32(v:I64):Float {
		if (v >= I64_ZERO) return u64ToF32(v);
		if (v == I64_MIN) return -9223372036854775808.0;
		return -u64ToF32(-v);
	}

	public static function resolveFunc(v:Dynamic):Null<WasmFuncRef> {
		if (Std.isOfType(v, WasmFuncRef)) return cast v;
		return unwrapFunc != null ? unwrapFunc(v) : null;
	}

	static function resolveMemory(v:Dynamic):Null<WasmMemory> {
		if (Std.isOfType(v, WasmMemory)) return cast v;
		return unwrapMemory != null ? unwrapMemory(v) : null;
	}

	static function resolveTable(v:Dynamic):Null<WasmTable> {
		if (Std.isOfType(v, WasmTable)) return cast v;
		return unwrapTable != null ? unwrapTable(v) : null;
	}

	static function resolveGlobal(v:Dynamic):Null<WasmGlobal> {
		if (Std.isOfType(v, WasmGlobal)) return cast v;
		return unwrapGlobal != null ? unwrapGlobal(v) : null;
	}

	// ---- JS <-> Wasm value conversion

	public static function jsToGlobal(g:WasmGlobal, v:Dynamic):Void {
		switch g.valType {
			case WasmTypes.I32:
				var n = Lib.toInt32(v);
				g.i64Val = (n : I64);
			case WasmTypes.I64:
				Builtins.installBigInt();
				var bi = BigInts.toBigInt(v);
				g.i64Val = haxeInt64ToI64(BigInts.toInt64(bi));
			case WasmTypes.F32:
				var f = Seed.numeric(v);
				var bits = FPHelper.floatToI32(f);
				g.i64Val = u32ToI64(bits);
				g.f64Val = FPHelper.i32ToFloat(bits);
			case WasmTypes.F64:
				var f = Seed.numeric(v);
				g.i64Val = f64ToSlot(f);
				g.f64Val = f;
			case WasmTypes.V128:
				Lib.error("TypeError", "v128 value cannot be converted from JS");
			case _:
				g.refVal = WasmGc.fromJs(g.valType, v);
		}
	}

	public static function globalToJs(g:WasmGlobal):Dynamic {
		return switch g.valType {
			case WasmTypes.I32: (g.i64Val.toInt() : Float);
			case WasmTypes.I64:
				Builtins.installBigInt();
				BigInts.ofInt64(i64ToHaxeInt64(g.i64Val), true);
			case WasmTypes.F32: slotToF32(g.i64Val);
			case WasmTypes.F64: slotToF64(g.i64Val);
			case WasmTypes.V128:
				Lib.error("TypeError", "v128 value cannot be converted to JS");
			case _: WasmGc.toJs(g.valType, g.refVal);
		};
	}

	public static function jsToSlot(valType:Int, v:Dynamic, slots:Vector<I64>, refs:Null<Vector<Dynamic>>, idx:Int):Void {
		switch valType {
			case WasmTypes.I32:
				slots[idx] = (Lib.toInt32(v) : I64);
			case WasmTypes.I64:
				Builtins.installBigInt();
				var bi = BigInts.toBigInt(v);
				slots[idx] = haxeInt64ToI64(BigInts.toInt64(bi));
			case WasmTypes.F32:
				slots[idx] = f32ToSlot(Seed.numeric(v));
			case WasmTypes.F64:
				slots[idx] = f64ToSlot(Seed.numeric(v));
			case WasmTypes.V128:
				Lib.error("TypeError", "v128 parameter cannot be called from JS");
			case _:
				var ref:Dynamic = WasmGc.fromJs(valType, v);
				if (refs != null) refs[idx] = ref;
		}
	}

	public static function slotToJs(valType:Int, slots:Vector<I64>, refs:Null<Vector<Dynamic>>, idx:Int):Dynamic {
		return switch valType {
			case WasmTypes.I32: (slots[idx].toInt() : Float);
			case WasmTypes.I64:
				Builtins.installBigInt();
				BigInts.ofInt64(i64ToHaxeInt64(slots[idx]), true);
			case WasmTypes.F32: slotToF32(slots[idx]);
			case WasmTypes.F64: slotToF64(slots[idx]);
			case WasmTypes.V128:
				Lib.error("TypeError", "v128 result cannot be returned to JS");
			case _: WasmGc.toJs(valType, refs != null ? refs[idx] : null);
		};
	}

	// ---- Constant expression evaluation

	static function evalConstAddr(inst:WasmInstance, expr:ConstExpr, is64:Bool):I64 {
		return switch expr.op {
			case 0: u32ToI64(expr.i64Val.toInt());
			case 1: expr.i64Val;
			case 4: is64 ? inst.globals[expr.index].i64Val : u32ToI64(inst.globals[expr.index].i64Val.toInt());
			case _:
				var v = evalConst(inst, expr, is64 ? WasmTypes.I64 : WasmTypes.I32).i64Val;
				is64 ? v : u32ToI64(v.toInt());
		};
	}

	static inline function addrOf(slot:I64, is64:Bool):I64
		return is64 ? slot : u32ToI64(slot.toInt());

	static inline function inRange(start:I64, len:I64, limit:I64):Bool
		return u64Le(start, limit) && u64Le(len, limit - start);

	static function evalConst(inst:WasmInstance, e:ConstExpr, type:Int, mutable = false):WasmGlobal {
		var g = new WasmGlobal(type, mutable);
		switch e.op {
			case 0: // i32.const
				g.i64Val = (e.i64Val.toInt() : I64);
			case 1: // i64.const
				g.i64Val = e.i64Val;
			case 2: // f32.const
				var bits = FPHelper.floatToI32(e.f64Val);
				g.i64Val = u32ToI64(bits);
				g.f64Val = FPHelper.i32ToFloat(bits);
			case 3: // f64.const
				g.i64Val = f64ToSlot(e.f64Val);
				g.f64Val = e.f64Val;
			case 4: // global.get
				var src = inst.globals[e.index];
				g.i64Val = src.i64Val;
				g.v128Hi = src.v128Hi;
				g.f64Val = src.f64Val;
				g.refVal = src.refVal;
			case 5: // ref.null
				g.refVal = null;
			case 6: // ref.func
				g.refVal = inst.funcs[e.index];
			case 7: // v128.const
				g.i64Val = e.i64Val;
				g.v128Hi = e.v128Hi != null ? e.v128Hi : I64_ZERO;
			case _: // code
				var frame = frameOf(e.code, 1);
				runLoop(inst, e.code.ir, frame.slots, frame.refs, frame.his, null);
				g.i64Val = frame.slots[0];
				if (frame.his != null) g.v128Hi = frame.his[0];
				if (frame.refs != null) g.refVal = frame.refs[0];
		}
		return g;
	}

	// ---- Instantiation

	public static function instantiate(module:WasmModule, importObj:Dynamic):WasmInstance {
		var inst = new WasmInstance(module);

		// 1. Resolve imports
		if (Lambda.exists(module.imports, imp -> imp.builtin == null)) {
			if (importObj == null || Lib.same(importObj, Lib.undef()) || !Lib.isObject(importObj)) {
				Lib.error("TypeError", "Imports argument must be present and must be an object");
			}
		}

		for (imp in module.imports) {
			if (imp.builtin != null) {
				if (imp.kind == 0) inst.funcs.push(cast imp.builtin);
				else {
					var g = new WasmGlobal(imp.globalType.valType, false);
					g.refVal = imp.builtin;
					inst.globals.push(g);
				}
				continue;
			}
			var modVal:Dynamic = Lib.get(importObj, imp.module);
			if (modVal == null || Lib.same(modVal, Lib.undef()) || !Lib.isObject(modVal)) {
				Lib.error("TypeError", 'Import module "${imp.module}" not found or not an object');
			}
			var val:Dynamic = Lib.get(modVal, imp.name);
			switch imp.kind {
				case 0: // func
					var expectedType = module.types[imp.typeIdx];
					var existing = resolveFunc(val);
					if (existing != null) {
						if (!WasmGc.isSub(existing.type, expectedType)) {
							throw new WasmError("link", 'Imported function "${imp.module}.${imp.name}" signature mismatch');
						}
						inst.funcs.push(existing);
					} else if (Lib.isCallable(val)) {
						inst.funcs.push(new WasmFuncRef(expectedType, null, null, val, inst.funcs.length));
					} else {
						throw new WasmError("link", 'Import "${imp.module}.${imp.name}" is not a function');
					}
				case 1: // table
					var tbl = resolveTable(val);
					if (tbl == null) throw new WasmError("link", 'Import "${imp.module}.${imp.name}" is not a WebAssembly.Table');
					var tt = imp.tableType;
					if (tbl.elemType != tt.elemType) {
						throw new WasmError("link", 'Imported table "${imp.module}.${imp.name}" element type mismatch');
					}
					if (tbl.is64 != (tt.limits.is64 == true)) {
						throw new WasmError("link", 'Imported table "${imp.module}.${imp.name}" address type mismatch');
					}
					if (tbl.size() < tt.limits.min) {
						throw new WasmError("link", 'Imported table "${imp.module}.${imp.name}" is smaller than declared minimum');
					}
					if (tt.limits.max != null && (tbl.max == null || tbl.max > tt.limits.max)) {
						throw new WasmError("link", 'Imported table "${imp.module}.${imp.name}" maximum exceeds declared maximum');
					}
					inst.tables.push(tbl);
				case 2: // memory
					var mem = resolveMemory(val);
					if (mem == null) throw new WasmError("link", 'Import "${imp.module}.${imp.name}" is not a WebAssembly.Memory');
					var lim = imp.memLimits;
					if (mem.is64 != (lim.is64 == true)) {
						throw new WasmError("link", 'Imported memory "${imp.module}.${imp.name}" address type mismatch');
					}
					if (mem.pages < lim.min) {
						throw new WasmError("link", 'Imported memory "${imp.module}.${imp.name}" is smaller than declared minimum');
					}
					if (lim.max != null && (mem.maxPages == null || mem.maxPages > lim.max)) {
						throw new WasmError("link", 'Imported memory "${imp.module}.${imp.name}" maximum exceeds declared maximum');
					}
					inst.memories.push(mem);
				case 3: // global
					var gt = imp.globalType;
					var glob = resolveGlobal(val);
					if (glob != null) {
						if (glob.mutable != gt.mutable || (gt.mutable ? glob.valType != gt.valType : !WasmGc.matches(glob.valType, gt.valType))) {
							throw new WasmError("link", 'Imported global "${imp.module}.${imp.name}" type or mutability mismatch');
						}
						inst.globals.push(glob);
					} else if (!gt.mutable) {
						// Immutable global imports may be plain JS primitives/refs
						var g = new WasmGlobal(gt.valType, false);
						switch gt.valType {
							case WasmTypes.I32 | WasmTypes.F32 | WasmTypes.F64:
								if (!Lib.isNumber(val)) throw new WasmError("link", 'Imported global "${imp.module}.${imp.name}" must be a number');
								jsToGlobal(g, val);
							case WasmTypes.I64:
								if (!BigInts.is(val)) throw new WasmError("link", 'Imported global "${imp.module}.${imp.name}" must be a BigInt');
								jsToGlobal(g, val);
							case WasmTypes.V128:
								throw new WasmError("link", 'Imported global "${imp.module}.${imp.name}" must be a WebAssembly.Global');
							case _:
								try {
									jsToGlobal(g, val);
								} catch (_:Dynamic) {
									throw new WasmError("link", 'Imported global "${imp.module}.${imp.name}" must be of type ${WasmTypes.valTypeName(gt.valType)}');
								}
						}
						inst.globals.push(g);
					} else {
						throw new WasmError("link", 'Mutable global import "${imp.module}.${imp.name}" must be a WebAssembly.Global');
					}
				case _: // tag
					var tag = unwrapTag != null ? unwrapTag(val) : null;
					if (tag == null || tag.type != module.tags[imp.typeIdx]) {
						throw new WasmError("link", 'Import "${imp.module}.${imp.name}" is not a WebAssembly.Tag of its type');
					}
					inst.tags.push(tag);
			}
		}

		// 2. Define functions
		for (i in 0...module.funcs.length) {
			var fn = module.funcs[i];
			inst.funcs.push(new WasmFuncRef(fn.type, inst, fn, null, inst.funcs.length));
		}
		for (i in inst.tags.length...module.tags.length) inst.tags.push(new WasmTag(module.tags[i]));

		// 4. Define memories
		for (lim in module.memories) {
			inst.memories.push(new WasmMemory(lim.min, lim.max, lim.is64 == true));
		}

		// 5. Define globals
		for (gd in module.globals) {
			inst.globals.push(evalConst(inst, gd.init, gd.type.valType, gd.type.mutable));
		}

		// 5b. Define tables and element segments, whose values may read globals
		for (tt in module.tables) {
			var fill:Dynamic = tt.init == null ? null : evalConst(inst, tt.init, tt.elemType).refVal;
			inst.tables.push(new WasmTable(tt.elemType, tt.limits.min, tt.limits.max, fill, tt.limits.is64 == true));
		}
		for (seg in module.elems) inst.elems.push([for (e in seg.init) evalConst(inst, e, seg.elemType).refVal]);

		// 6. Check active element & data segment bounds before mutating (atomic instantiation)
		var elemOffsets:Array<Int> = [];
		for (i in 0...module.elems.length) {
			var seg = module.elems[i];
			if (seg.mode == 0) {
				var tbl = inst.tables[seg.tableIdx];
				var off = evalConstAddr(inst, seg.offset, tbl.is64);
				if (!inRange(off, (seg.init.length : I64), (tbl.elems.length : I64))) {
					throw new WasmError("runtime", "elements segment does not fit");
				}
				elemOffsets.push(off.toInt());
			} else {
				elemOffsets.push(0);
			}
		}

		var dataOffsets:Array<Int> = [];
		for (i in 0...module.datas.length) {
			var seg = module.datas[i];
			if (seg.mode == 0) {
				var mem = inst.memories[seg.memIdx];
				var off = evalConstAddr(inst, seg.offset, mem.is64);
				if (!inRange(off, (seg.bytes.length : I64), (mem.data.length : I64))) {
					throw new WasmError("runtime", "data segment does not fit");
				}
				dataOffsets.push(off.toInt());
			} else {
				dataOffsets.push(0);
			}
		}

		// 7. Apply active element segments and drop active/declarative segments
		for (i in 0...module.elems.length) {
			var seg = module.elems[i];
			if (seg.mode == 0) {
				var tbl = inst.tables[seg.tableIdx];
				var off = elemOffsets[i];
				for (k in 0...seg.init.length) {
					tbl.elems[off + k] = inst.elems[i][k];
				}
			}
			if (seg.mode != 1) inst.elems[i] = [];
		}

		// 8. Apply active data segments and drop active segments
		for (i in 0...module.datas.length) {
			var seg = module.datas[i];
			if (seg.mode == 0) {
				var mem = inst.memories[seg.memIdx];
				var off = dataOffsets[i];
				if (seg.bytes.length > 0) mem.data.blit(off, seg.bytes, 0, seg.bytes.length);
				inst.droppedDatas[i] = true;
			}
		}

		// 9. Run start function if present
		if (module.startFunc >= 0) {
			callFunc(inst.funcs[module.startFunc], []);
		}

		return inst;
	}

	// ---- Function invocation (JS entry point)

	static function zeros(n:Int):Vector<I64> {
		var v = new Vector<I64>(n);
		for (i in 0...n) v[i] = I64_ZERO;
		return v;
	}

	static function frameOf(fn:WasmFunc, results:Int):WasmFrame {
		var ir = fn.ir;
		if (ir == null) throw new WasmError("runtime", "function body not compiled to IR");
		var n = ir.maxSlots < results ? results : ir.maxSlots;
		if (n < fn.localCount) n = fn.localCount;
		if (n < 1) n = 1;
		return new WasmFrame(zeros(n), ir.hasRefs ? new Vector<Dynamic>(n) : null, ir.hasSimd ? zeros(n) : null);
	}

	// (v128 and exnref never cross into JavaScript)
	static function checkJs(types:Array<Int>):Void
		for (t in types) if (t == WasmTypes.V128 || WasmTypes.isRefType(t) && WasmGc.top(t) == WasmTypes.EXN)
			Lib.error("TypeError", WasmTypes.valTypeName(t) + " cannot go between WebAssembly and JavaScript");

	public static function callFunc(ref:WasmFuncRef, args:Array<Dynamic>):Dynamic {
		var type = ref.type, nParams = type.params.length, nRes = type.results.length;
		checkJs(type.params);
		checkJs(type.results);
		var host = ref.func == null, n = nParams > nRes ? nParams : nRes;
		var frame = host ? new WasmFrame(zeros(n), new Vector<Dynamic>(n), null) : frameOf(ref.func, nRes);
		var slots = frame.slots, refs = frame.refs;
		for (i in 0...nParams) {
			var a:Dynamic = i < args.length ? args[i] : Lib.undef();
			jsToSlot(type.params[i], a, slots, refs, i);
		}

		if (host) invokeDirect(ref, slots, refs, null, 0, 0);
		else execIr(ref.instance, ref.func, ref.func.ir, slots, refs, frame.his);

		if (nRes == 0) return Lib.undef();
		if (nRes == 1) return slotToJs(type.results[0], slots, refs, 0);
		var out:Array<Dynamic> = [];
		for (i in 0...nRes) out.push(slotToJs(type.results[i], slots, refs, i));
		return Lib.array(out);
	}

	// Internal Wasm->Wasm or Wasm->Host call
	static function invokeDirect(ref:WasmFuncRef, callerSlots:Vector<I64>, callerRefs:Null<Vector<Dynamic>>, callerV128Hi:Null<Vector<I64>>, argBase:Int,
			resBase:Int):Void {
		var type = ref.type;
		var nParams = type.params.length;
		var nRes = type.results.length;
		if (ref.func == null) {
			// Call imported JS host function
			checkJs(type.params);
			checkJs(type.results);
			var jsArgs:Array<Dynamic> = [];
			for (i in 0...nParams) {
				jsArgs.push(slotToJs(type.params[i], callerSlots, callerRefs, argBase + i));
			}
			var ret:Dynamic = Lib.call(ref.hostFn, Lib.undef(), jsArgs);
			if (nRes == 0) return;
			if (nRes == 1) {
				jsToSlot(type.results[0], ret, callerSlots, callerRefs, resBase);
				return;
			}
			var list = Lib.toList(ret);
			if (list.length != nRes) Lib.error("TypeError", "multi-value host return length mismatch");
			for (i in 0...nRes) {
				jsToSlot(type.results[i], list[i], callerSlots, callerRefs, resBase + i);
			}
			return;
		}

		var fn = ref.func;
		var frame = frameOf(fn, nRes);
		var calleeSlots = frame.slots, calleeRefs = frame.refs, calleeV128Hi = frame.his;
		for (i in 0...nParams) {
			calleeSlots[i] = callerSlots[argBase + i];
			if (calleeRefs != null && callerRefs != null) calleeRefs[i] = callerRefs[argBase + i];
			if (calleeV128Hi != null && callerV128Hi != null) calleeV128Hi[i] = callerV128Hi[argBase + i];
		}

		execIr(ref.instance, fn, fn.ir, calleeSlots, calleeRefs, calleeV128Hi);

		for (i in 0...nRes) {
			callerSlots[resBase + i] = calleeSlots[i];
			if (callerRefs != null && calleeRefs != null) callerRefs[resBase + i] = calleeRefs[i];
			if (callerV128Hi != null && calleeV128Hi != null) callerV128Hi[resBase + i] = calleeV128Hi[i];
		}
	}

	static function trapError(code:Int):WasmError {
		var c = code < 0 ? -code : code;
		var msg = switch c {
			case 1: "unreachable";
			case 2: "integer divide by zero";
			case 3: "integer overflow";
			case 4: "out of bounds memory access";
			case 5: "invalid conversion to integer";
			case 6: "call stack exhausted";
			case 7: "indirect call type mismatch";
			case 8: "out of bounds table access";
			case _: 'wasm trap ($code)';
		};
		return new WasmError("runtime", msg);
	}

	// ---- Flat-slot IR Interpreter + JIT dispatch

	public static function execIr(inst:WasmInstance, fn:WasmFunc, ir:WasmIr, slots:Vector<I64>, refs:Vector<Dynamic>,
			v128Hi:Null<Vector<I64>> = null):Void {
		if (callDepth >= MAX_CALL_DEPTH) Lib.error("RangeError", "Maximum call stack size exceeded");
		callDepth++;
		try {
			fn.callCount++;
			if (fn.jitCode == null && !fn.jitFailed && fn.callCount >= 4) {
				var compiled = WasmJit.tryCompile(inst.module, fn, ir);
				if (compiled != null) fn.jitCode = compiled;
			}
			if (fn.jitCode != null) {
				var trap:Int = WasmJit.invoke(cast fn.jitCode, inst, fn, ir, slots);
				if (trap != 0) throw trapError(trap < 0 ? -trap : trap);
				callDepth--;
				return;
			}
			if (ir.tries.length == 0) runLoop(inst, ir, slots, refs, v128Hi, null);
			else runTries(inst, ir, new WasmFrame(slots, refs, v128Hi));
			callDepth--;
		} catch (e:Dynamic) {
			callDepth--;
			throw e;
		}
	}

	static function runTries(inst:WasmInstance, ir:WasmIr, frame:WasmFrame):Void {
		var mark = new Mark();
		while (true) {
			try {
				runLoop(inst, ir, frame.slots, frame.refs, frame.his, mark);
				return;
			} catch (e:WasmError) {
				throw e;
			} catch (e:Dynamic) {
				if (!handle(inst, ir, frame, mark, e)) throw e;
			}
		}
	}

	// (whether a try around the mark catches it: its values are put, and the mark is where to go on)
	static function handle(inst:WasmInstance, ir:WasmIr, frame:WasmFrame, mark:Mark, e:Dynamic):Bool {
		var depth = 0x7FFFFFFF;
		var thrown:Null<WasmException> = Std.isOfType(e, WasmException) ? cast e : null;
		for (t in ir.tries) if (mark.pc >= t.start && mark.pc < t.end && t.depth <= depth) {
			if (t.delegate >= 0) {
				depth = t.delegate;
				continue;
			}
			for (c in t.catches) {
				var tag = c.tag < 0 ? null : inst.tags[c.tag], count = 0;
				if (tag != null) {
					if (tag != (thrown != null ? thrown.of : WasmGc.jsTag)) continue;
					count = tag.type.params.length;
					if (thrown == null) frame.refs[c.dst] = e;
					else for (i in 0...count) thrown.args.take(i, tag.type.params[i], false, frame, c.dst + i);
				}
				if (c.ref) frame.refs[c.dst + count] = new WasmExn(e);
				mark.caught[t.id] = e;
				mark.pc = c.pc;
				return true;
			}
		}
		return false;
	}

	static function runLoop(inst:WasmInstance, ir:WasmIr, slots:Vector<I64>, refs:Null<Vector<Dynamic>>, v128Hi:Null<Vector<I64>>, mark:Null<Mark>):Void {
		var code = ir.code;
		var opCount = ir.opCount;
		var i64Consts = ir.i64Consts;
		var f64Consts = ir.f64Consts;
		var memOffsets = ir.memOffsets;
		var memIdxs = ir.memIdxs;
		var v128Consts = ir.v128Consts;
		var brTables = ir.brTables;
		var memories = inst.memories;
		var pc = mark == null ? 0 : mark.pc;
		var frame:Null<WasmFrame> = null;

		while (pc < opCount) {
			var off = pc << 2;
			var op = code[off];
			var dst = code[off + 1];
			var a = code[off + 2];
			var b = code[off + 3];
			pc++;

			switch op {
				// ---- Control & Misc
				case WasmIr.OP_NOP:
				case WasmIr.OP_UNREACHABLE:
					throw new WasmError("runtime", "unreachable");
				case WasmIr.OP_JMP:
					pc = a;
				case WasmIr.OP_BR_IF:
					if (slots[dst].toInt() != 0) pc = a;
				case WasmIr.OP_BR_IF_Z:
					if (slots[dst].toInt() == 0) pc = a;
				case WasmIr.OP_BR_TABLE:
					var info = brTables[a];
					var rawIdx = slots[dst].toInt();
					var targetPc:Int;
					var cDst:Int;
					var cSrc:Int;
					var cCnt:Int;
					if (rawIdx >= 0 && rawIdx < info.targets.length) {
						targetPc = info.targets[rawIdx];
						cDst = info.copyDsts[rawIdx];
						cSrc = info.copySrcs[rawIdx];
						cCnt = info.copyCounts[rawIdx];
					} else {
						targetPc = info.defaultTarget;
						cDst = info.defaultDst;
						cSrc = info.defaultSrc;
						cCnt = info.defaultCount;
					}
					if (cCnt > 0 && cDst >= 0 && cDst != cSrc) {
						if (cDst > cSrc) {
							var k = cCnt - 1;
							while (k >= 0) {
								slots[cDst + k] = slots[cSrc + k];
								if (refs != null) refs[cDst + k] = refs[cSrc + k];
								if (v128Hi != null) v128Hi[cDst + k] = v128Hi[cSrc + k];
								k--;
							}
						} else {
							for (k in 0...cCnt) {
								slots[cDst + k] = slots[cSrc + k];
								if (refs != null) refs[cDst + k] = refs[cSrc + k];
								if (v128Hi != null) v128Hi[cDst + k] = v128Hi[cSrc + k];
							}
						}
					}
					pc = targetPc;
				case WasmIr.OP_RETURN:
					if (a > 0 && dst != 0) {
						for (k in 0...a) {
							slots[k] = slots[dst + k];
							if (refs != null) refs[k] = refs[dst + k];
							if (v128Hi != null) v128Hi[k] = v128Hi[dst + k];
						}
					}
					return;
				case WasmIr.OP_CALL:
					invokeDirect(inst.funcs[a], slots, refs, v128Hi, dst, b);
				case WasmIr.OP_CALL_INDIRECT:
					var tableIdx = b >>> 16;
					var idxSlot = b & 0xFFFF;
					var tbl = inst.tables[tableIdx];
					var elemIdx = addrOf(slots[idxSlot], tbl.is64);
					if (!u64Lt(elemIdx, (tbl.elems.length : I64))) throw new WasmError("runtime", "undefined element");
					var entry:Dynamic = tbl.elems[elemIdx.toInt()];
					if (entry == null || !Std.isOfType(entry, WasmFuncRef)) throw new WasmError("runtime", "uninitialized element");
					var target:WasmFuncRef = cast entry;
					if (!WasmGc.isSub(target.type, inst.module.types[a])) {
						throw new WasmError("runtime", "indirect call type mismatch");
					}
					invokeDirect(target, slots, refs, v128Hi, dst, dst);
				case WasmIr.OP_CALL_REF:
					var target:Dynamic = refs[a];
					if (target == null) throw new WasmError("runtime", "null function reference");
					invokeDirect(cast target, slots, refs, v128Hi, dst, dst);
				case WasmIr.OP_GC:
					WasmGc.exec(inst, a & 0xFF, a >>> 8, b, frame ??= new WasmFrame(slots, refs, v128Hi), dst);
				case WasmIr.OP_MARK:
					mark.pc = pc;
				case WasmIr.OP_THROW:
					WasmGc.raise(inst.tags[a], frame ??= new WasmFrame(slots, refs, v128Hi), dst);
				case WasmIr.OP_THROW_REF:
					var exn:Dynamic = refs[dst];
					if (exn == null) throw new WasmError("runtime", "null exception reference");
					throw (cast exn : WasmExn).value;
				case WasmIr.OP_RETHROW:
					throw mark.caught[a];
				case WasmIr.OP_MOV:
					slots[dst] = slots[a];
					if (refs != null) refs[dst] = refs[a];
					if (v128Hi != null) v128Hi[dst] = v128Hi[a];
				case WasmIr.OP_MOV_RANGE:
					if (b > 0 && dst != a) {
						if (dst > a) {
							var k = b - 1;
							while (k >= 0) {
								slots[dst + k] = slots[a + k];
								if (refs != null) refs[dst + k] = refs[a + k];
								if (v128Hi != null) v128Hi[dst + k] = v128Hi[a + k];
								k--;
							}
						} else {
							for (k in 0...b) {
								slots[dst + k] = slots[a + k];
								if (refs != null) refs[dst + k] = refs[a + k];
								if (v128Hi != null) v128Hi[dst + k] = v128Hi[a + k];
							}
						}
					}
				case WasmIr.OP_SELECT:
					var s1 = a >>> 16;
					var s2 = a & 0xFFFF;
					var src = slots[b].toInt() != 0 ? s1 : s2;
					slots[dst] = slots[src];
					if (refs != null) refs[dst] = refs[src];
					if (v128Hi != null) v128Hi[dst] = v128Hi[src];

				// ---- Constants & Refs
				case WasmIr.OP_I32_CONST:
					slots[dst] = (a : I64);
				case WasmIr.OP_I64_CONST:
					slots[dst] = i64Consts[a];
				case WasmIr.OP_F32_CONST:
					slots[dst] = u32ToI64(a);
				case WasmIr.OP_F64_CONST:
					slots[dst] = f64ToSlot(f64Consts[a]);
				case WasmIr.OP_V128_CONST:
					slots[dst] = v128Consts[a << 1];
					v128Hi[dst] = v128Consts[(a << 1) + 1];
				case WasmIr.OP_SIMD_UN:
					WasmSimd.execUn(b, slots, v128Hi, dst, a);
				case WasmIr.OP_SIMD_BIN:
					WasmSimd.execBin(b, slots, v128Hi, dst, a >>> 16, a & 0xFFFF);
				case WasmIr.OP_SIMD_TERN:
					WasmSimd.execTern(b >>> 16, slots, v128Hi, v128Consts, dst, a >>> 16, a & 0xFFFF, b & 0xFFFF);
				case WasmIr.OP_SIMD_MEM:
					var memArgIdx = a & 0xFFFF;
					WasmSimd.execMem(memories[memIdxs[memArgIdx]], memOffsets[memArgIdx], b >>> 8, b & 0xFF, slots, v128Hi, dst, a >>> 16);
				case WasmIr.OP_SIMD_LANE:
					WasmSimd.execLane(b >>> 8, b & 0xFF, slots, v128Hi, dst, a >>> 16, a & 0xFFFF);
				case WasmIr.OP_REF_NULL:
					if (refs != null) refs[dst] = null;
					slots[dst] = I64_ZERO;
				case WasmIr.OP_REF_FUNC:
					if (refs != null) refs[dst] = inst.funcs[a];
					slots[dst] = I64_ONE;
				case WasmIr.OP_REF_IS_NULL:
					slots[dst] = (refs == null || refs[a] == null) ? I64_ONE : I64_ZERO;

				// ---- Globals
				case WasmIr.OP_GLOBAL_GET:
					var g = inst.globals[a];
					if (WasmTypes.isRefType(g.valType)) {
						if (refs != null) refs[dst] = g.refVal;
						slots[dst] = g.refVal == null ? I64_ZERO : I64_ONE;
					} else {
						slots[dst] = g.i64Val;
						if (g.valType == WasmTypes.V128 && v128Hi != null) v128Hi[dst] = g.v128Hi;
					}
				case WasmIr.OP_GLOBAL_SET:
					var g = inst.globals[a];
					if (WasmTypes.isRefType(g.valType)) {
						g.refVal = refs != null ? refs[dst] : null;
					} else {
						var v = slots[dst];
						g.i64Val = v;
						if (g.valType == WasmTypes.V128 && v128Hi != null) g.v128Hi = v128Hi[dst];
						else if (g.valType == WasmTypes.F32) g.f64Val = slotToF32(v);
						else if (g.valType == WasmTypes.F64) g.f64Val = slotToF64(v);
					}

				// ---- Memory Loads
				case WasmIr.OP_I32_LOAD:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					slots[dst] = (m.data.getInt32(p) : I64);
				case WasmIr.OP_I64_LOAD:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 8);
					slots[dst] = makeI64(m.data.getInt32(p + 4), m.data.getInt32(p));
				case WasmIr.OP_F32_LOAD:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					slots[dst] = u32ToI64(m.data.getInt32(p));
				case WasmIr.OP_F64_LOAD:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 8);
					slots[dst] = makeI64(m.data.getInt32(p + 4), m.data.getInt32(p));
				case WasmIr.OP_I32_LOAD8_S:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 1);
					var v = m.data.get(p);
					slots[dst] = ((v >= 128 ? v - 256 : v) : I64);
				case WasmIr.OP_I32_LOAD8_U:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 1);
					slots[dst] = (m.data.get(p) : I64);
				case WasmIr.OP_I32_LOAD16_S:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 2);
					var v = m.data.getUInt16(p);
					slots[dst] = ((v >= 32768 ? v - 65536 : v) : I64);
				case WasmIr.OP_I32_LOAD16_U:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 2);
					slots[dst] = (m.data.getUInt16(p) : I64);
				case WasmIr.OP_I64_LOAD8_S:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 1);
					var v = m.data.get(p);
					slots[dst] = ((v >= 128 ? v - 256 : v) : I64);
				case WasmIr.OP_I64_LOAD8_U:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 1);
					slots[dst] = (m.data.get(p) : I64);
				case WasmIr.OP_I64_LOAD16_S:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 2);
					var v = m.data.getUInt16(p);
					slots[dst] = ((v >= 32768 ? v - 65536 : v) : I64);
				case WasmIr.OP_I64_LOAD16_U:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 2);
					slots[dst] = (m.data.getUInt16(p) : I64);
				case WasmIr.OP_I64_LOAD32_S:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					slots[dst] = (m.data.getInt32(p) : I64);
				case WasmIr.OP_I64_LOAD32_U:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					slots[dst] = u32ToI64(m.data.getInt32(p));

				// ---- Memory Stores
				case WasmIr.OP_I32_STORE | WasmIr.OP_F32_STORE:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					m.data.setInt32(p, slots[dst].toInt());
				case WasmIr.OP_I64_STORE | WasmIr.OP_F64_STORE:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 8);
					var v = slots[dst];
					m.data.setInt32(p, i64Lo(v));
					m.data.setInt32(p + 4, i64Hi(v));
				case WasmIr.OP_I32_STORE8 | WasmIr.OP_I64_STORE8:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 1);
					m.data.set(p, slots[dst].toInt() & 0xFF);
				case WasmIr.OP_I32_STORE16 | WasmIr.OP_I64_STORE16:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 2);
					m.data.setUInt16(p, slots[dst].toInt() & 0xFFFF);
				case WasmIr.OP_I64_STORE32:
					var m = memories[memIdxs[b]];
					var p = checkMem(m, slots[a], memOffsets[b], 4);
					m.data.setInt32(p, slots[dst].toInt());

				// ---- Memory Size / Grow / Bulk
				case WasmIr.OP_MEM_SIZE:
					slots[dst] = (memories[a].pages : I64);
				case WasmIr.OP_MEM_GROW:
					var mem = memories[b];
					var delta64 = addrOf(slots[a], mem.is64);
					if (u64Gt(delta64, (WasmTypes.MAX_MEM_PAGES : I64))) {
						slots[dst] = I64_NEG1;
					} else {
						slots[dst] = (mem.grow(delta64.toInt()) : I64);
					}
				case WasmIr.OP_MEM_COPY:
					var dstMem = memories[dst >>> 16];
					var srcMem = memories[dst & 0xFFFF];
					var dSlot = a >>> 16;
					var sSlot = a & 0xFFFF;
					var d = addrOf(slots[dSlot], dstMem.is64);
					var s = addrOf(slots[sSlot], srcMem.is64);
					var n = addrOf(slots[b], dstMem.is64 && srcMem.is64);
					if (!inRange(d, n, (dstMem.data.length : I64)) || !inRange(s, n, (srcMem.data.length : I64))) {
						throw new WasmError("runtime", "out of bounds memory access");
					}
					if (n > I64_ZERO) dstMem.data.blit(d.toInt(), srcMem.data, s.toInt(), n.toInt());
				case WasmIr.OP_MEM_FILL:
					var m = memories[dst];
					var dSlot = a >>> 16;
					var vSlot = a & 0xFFFF;
					var d = addrOf(slots[dSlot], m.is64);
					var v = slots[vSlot].toInt() & 0xFF;
					var n = addrOf(slots[b], m.is64);
					if (!inRange(d, n, (m.data.length : I64))) throw new WasmError("runtime", "out of bounds memory access");
					if (n > I64_ZERO) m.data.fill(d.toInt(), n.toInt(), v);
				case WasmIr.OP_MEM_INIT:
					var m = memories[dst >>> 16];
					var dataIdx = dst & 0xFFFF;
					var dSlot = a >>> 16;
					var sSlot = a & 0xFFFF;
					var d = addrOf(slots[dSlot], m.is64);
					var s = u32ToI64(slots[sSlot].toInt());
					var n = u32ToI64(slots[b].toInt());
					var segLen:I64 = inst.droppedDatas[dataIdx] ? I64_ZERO : (inst.module.datas[dataIdx].bytes.length : I64);
					if (!inRange(d, n, (m.data.length : I64)) || !inRange(s, n, segLen)) throw new WasmError("runtime", "out of bounds memory access");
					if (n > I64_ZERO) m.data.blit(d.toInt(), inst.module.datas[dataIdx].bytes, s.toInt(), n.toInt());
				case WasmIr.OP_DATA_DROP:
					inst.droppedDatas[a] = true;

				// ---- Table Ops
				case WasmIr.OP_TABLE_GET:
					var tbl = inst.tables[b];
					var idx = addrOf(slots[a], tbl.is64);
					if (!u64Lt(idx, (tbl.elems.length : I64))) throw new WasmError("runtime", "out of bounds table access");
					var v:Dynamic = tbl.elems[idx.toInt()];
					if (refs != null) refs[dst] = v;
					slots[dst] = v == null ? I64_ZERO : I64_ONE;
				case WasmIr.OP_TABLE_SET:
					var tbl = inst.tables[b];
					var idx = addrOf(slots[dst], tbl.is64);
					if (!u64Lt(idx, (tbl.elems.length : I64))) throw new WasmError("runtime", "out of bounds table access");
					tbl.elems[idx.toInt()] = refs != null ? refs[a] : null;
				case WasmIr.OP_TABLE_SIZE:
					slots[dst] = (inst.tables[a].elems.length : I64);
				case WasmIr.OP_TABLE_GROW:
					var valSlot = a >>> 16;
					var deltaSlot = a & 0xFFFF;
					var tbl = inst.tables[b];
					var initV:Dynamic = refs != null ? refs[valSlot] : null;
					var delta64 = addrOf(slots[deltaSlot], tbl.is64);
					if (u64Gt(delta64, (10000000 : I64))) {
						slots[dst] = I64_NEG1;
					} else {
						slots[dst] = (tbl.grow(delta64.toInt(), initV) : I64);
					}
				case WasmIr.OP_TABLE_FILL:
					var iSlot = a >>> 16;
					var valSlot = a & 0xFFFF;
					var tbl = inst.tables[dst];
					var idx = addrOf(slots[iSlot], tbl.is64);
					var n = addrOf(slots[b], tbl.is64);
					if (!inRange(idx, n, (tbl.elems.length : I64))) throw new WasmError("runtime", "out of bounds table access");
					var val:Dynamic = refs != null ? refs[valSlot] : null;
					var base = idx.toInt();
					var cnt = n.toInt();
					for (k in 0...cnt) tbl.elems[base + k] = val;
				case WasmIr.OP_TABLE_COPY:
					var dstTblIdx = dst >>> 16;
					var srcTblIdx = dst & 0xFFFF;
					var dSlot = a >>> 16;
					var sSlot = a & 0xFFFF;
					var dstTbl = inst.tables[dstTblIdx];
					var srcTbl = inst.tables[srcTblIdx];
					var d = addrOf(slots[dSlot], dstTbl.is64);
					var s = addrOf(slots[sSlot], srcTbl.is64);
					var n = addrOf(slots[b], dstTbl.is64 && srcTbl.is64);
					if (!inRange(d, n, (dstTbl.elems.length : I64)) || !inRange(s, n, (srcTbl.elems.length : I64))) {
						throw new WasmError("runtime", "out of bounds table access");
					}
					var di = d.toInt();
					var si = s.toInt();
					var cnt = n.toInt();
					if (dstTbl == srcTbl && di > si) {
						var k = cnt - 1;
						while (k >= 0) {
							dstTbl.elems[di + k] = srcTbl.elems[si + k];
							k--;
						}
					} else {
						for (k in 0...cnt) dstTbl.elems[di + k] = srcTbl.elems[si + k];
					}
				case WasmIr.OP_TABLE_INIT:
					var tblIdx = dst >>> 16;
					var elemIdx = dst & 0xFFFF;
					var dSlot = a >>> 16;
					var sSlot = a & 0xFFFF;
					var tbl = inst.tables[tblIdx];
					var d = addrOf(slots[dSlot], tbl.is64);
					var s = u32ToI64(slots[sSlot].toInt());
					var n = u32ToI64(slots[b].toInt());
					var segLen:I64 = (inst.elems[elemIdx].length : I64);
					if (!inRange(d, n, (tbl.elems.length : I64)) || !inRange(s, n, segLen)) {
						throw new WasmError("runtime", "out of bounds table access");
					}
					var di = d.toInt();
					var si = s.toInt();
					var cnt = n.toInt();
					for (k in 0...cnt) tbl.elems[di + k] = inst.elems[elemIdx][si + k];
				case WasmIr.OP_ELEM_DROP:
					inst.elems[a] = [];

				// ---- i32 Ops
				case WasmIr.OP_I32_EQZ:
					slots[dst] = slots[a].toInt() == 0 ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_EQ:
					slots[dst] = slots[a].toInt() == slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_NE:
					slots[dst] = slots[a].toInt() != slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_LT_S:
					slots[dst] = slots[a].toInt() < slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_LT_U:
					slots[dst] = u32ToI64(slots[a].toInt()) < u32ToI64(slots[b].toInt()) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_GT_S:
					slots[dst] = slots[a].toInt() > slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_GT_U:
					slots[dst] = u32ToI64(slots[a].toInt()) > u32ToI64(slots[b].toInt()) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_LE_S:
					slots[dst] = slots[a].toInt() <= slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_LE_U:
					slots[dst] = u32ToI64(slots[a].toInt()) <= u32ToI64(slots[b].toInt()) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_GE_S:
					slots[dst] = slots[a].toInt() >= slots[b].toInt() ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_GE_U:
					slots[dst] = u32ToI64(slots[a].toInt()) >= u32ToI64(slots[b].toInt()) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I32_CLZ:
					slots[dst] = (clz32(slots[a].toInt()) : I64);
				case WasmIr.OP_I32_CTZ:
					slots[dst] = (ctz32(slots[a].toInt()) : I64);
				case WasmIr.OP_I32_POPCNT:
					slots[dst] = (popcnt32(slots[a].toInt()) : I64);
				case WasmIr.OP_I32_ADD:
					slots[dst] = (((slots[a].toInt() + slots[b].toInt()) | 0) : I64);
				case WasmIr.OP_I32_SUB:
					slots[dst] = (((slots[a].toInt() - slots[b].toInt()) | 0) : I64);
				case WasmIr.OP_I32_MUL:
					slots[dst] = ((((slots[a].toInt() : I64) * (slots[b].toInt() : I64)).toInt()) : I64);
				case WasmIr.OP_I32_DIV_S:
					var lhs = slots[a].toInt();
					var rhs = slots[b].toInt();
					if (rhs == 0) throw new WasmError("runtime", "integer divide by zero");
					if (lhs == I32_MIN && rhs == -1) throw new WasmError("runtime", "integer overflow");
					slots[dst] = ((((lhs : I64) / (rhs : I64)).toInt()) : I64);
				case WasmIr.OP_I32_DIV_U:
					var rhs = slots[b].toInt();
					if (rhs == 0) throw new WasmError("runtime", "integer divide by zero");
					slots[dst] = (((u32ToI64(slots[a].toInt()) / u32ToI64(rhs)).toInt()) : I64);
				case WasmIr.OP_I32_REM_S:
					var lhs = slots[a].toInt();
					var rhs = slots[b].toInt();
					if (rhs == 0) throw new WasmError("runtime", "integer divide by zero");
					slots[dst] = (lhs == I32_MIN && rhs == -1) ? I64_ZERO : ((((lhs : I64) % (rhs : I64)).toInt()) : I64);
				case WasmIr.OP_I32_REM_U:
					var rhs = slots[b].toInt();
					if (rhs == 0) throw new WasmError("runtime", "integer divide by zero");
					slots[dst] = (((u32ToI64(slots[a].toInt()) % u32ToI64(rhs)).toInt()) : I64);
				case WasmIr.OP_I32_AND:
					slots[dst] = ((slots[a].toInt() & slots[b].toInt()) : I64);
				case WasmIr.OP_I32_OR:
					slots[dst] = ((slots[a].toInt() | slots[b].toInt()) : I64);
				case WasmIr.OP_I32_XOR:
					slots[dst] = ((slots[a].toInt() ^ slots[b].toInt()) : I64);
				case WasmIr.OP_I32_SHL:
					slots[dst] = ((slots[a].toInt() << (slots[b].toInt() & 31)) : I64);
				case WasmIr.OP_I32_SHR_S:
					slots[dst] = ((slots[a].toInt() >> (slots[b].toInt() & 31)) : I64);
				case WasmIr.OP_I32_SHR_U:
					slots[dst] = ((slots[a].toInt() >>> (slots[b].toInt() & 31)) : I64);
				case WasmIr.OP_I32_ROTL:
					var v = slots[a].toInt();
					var k = slots[b].toInt() & 31;
					slots[dst] = ((k == 0 ? v : ((v << k) | (v >>> (32 - k)))) : I64);
				case WasmIr.OP_I32_ROTR:
					var v = slots[a].toInt();
					var k = slots[b].toInt() & 31;
					slots[dst] = ((k == 0 ? v : ((v >>> k) | (v << (32 - k)))) : I64);
				case WasmIr.OP_I32_ADD_IMM:
					slots[dst] = (((slots[a].toInt() + b) | 0) : I64);
				case WasmIr.OP_I32_SUB_IMM:
					slots[dst] = (((slots[a].toInt() - b) | 0) : I64);
				case WasmIr.OP_I32_LT_S_IMM:
					slots[dst] = slots[a].toInt() < b ? I64_ONE : I64_ZERO;

				// ---- i64 Ops
				case WasmIr.OP_I64_EQZ:
					slots[dst] = slots[a] == I64_ZERO ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_EQ:
					slots[dst] = slots[a] == slots[b] ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_NE:
					slots[dst] = !(slots[a] == slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_LT_S:
					slots[dst] = slots[a] < slots[b] ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_LT_U:
					slots[dst] = u64Lt(slots[a], slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_GT_S:
					slots[dst] = slots[a] > slots[b] ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_GT_U:
					slots[dst] = u64Gt(slots[a], slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_LE_S:
					slots[dst] = slots[a] <= slots[b] ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_LE_U:
					slots[dst] = u64Le(slots[a], slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_GE_S:
					slots[dst] = slots[a] >= slots[b] ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_GE_U:
					slots[dst] = u64Ge(slots[a], slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_I64_CLZ:
					slots[dst] = (clz64(slots[a]) : I64);
				case WasmIr.OP_I64_CTZ:
					slots[dst] = (ctz64(slots[a]) : I64);
				case WasmIr.OP_I64_POPCNT:
					slots[dst] = (popcnt64(slots[a]) : I64);
				case WasmIr.OP_I64_ADD:
					slots[dst] = slots[a] + slots[b];
				case WasmIr.OP_I64_SUB:
					slots[dst] = slots[a] - slots[b];
				case WasmIr.OP_I64_MUL:
					slots[dst] = slots[a] * slots[b];
				case WasmIr.OP_I64_DIV_S:
					var lhs = slots[a];
					var rhs = slots[b];
					if (rhs == I64_ZERO) throw new WasmError("runtime", "integer divide by zero");
					if (lhs == I64_MIN && rhs == I64_NEG1) throw new WasmError("runtime", "integer overflow");
					slots[dst] = lhs / rhs;
				case WasmIr.OP_I64_DIV_U:
					slots[dst] = u64Div(slots[a], slots[b]);
				case WasmIr.OP_I64_REM_S:
					var lhs = slots[a];
					var rhs = slots[b];
					if (rhs == I64_ZERO) throw new WasmError("runtime", "integer divide by zero");
					slots[dst] = (lhs == I64_MIN && rhs == I64_NEG1) ? I64_ZERO : (lhs % rhs);
				case WasmIr.OP_I64_REM_U:
					slots[dst] = u64Rem(slots[a], slots[b]);
				case WasmIr.OP_I64_AND:
					slots[dst] = slots[a] & slots[b];
				case WasmIr.OP_I64_OR:
					slots[dst] = slots[a] | slots[b];
				case WasmIr.OP_I64_XOR:
					slots[dst] = slots[a] ^ slots[b];
				case WasmIr.OP_I64_SHL:
					slots[dst] = slots[a] << (slots[b].toInt() & 63);
				case WasmIr.OP_I64_SHR_S:
					slots[dst] = slots[a] >> (slots[b].toInt() & 63);
				case WasmIr.OP_I64_SHR_U:
					slots[dst] = slots[a] >>> (slots[b].toInt() & 63);
				case WasmIr.OP_I64_ROTL:
					var v = slots[a];
					var k = slots[b].toInt() & 63;
					slots[dst] = k == 0 ? v : ((v << k) | (v >>> (64 - k)));
				case WasmIr.OP_I64_ROTR:
					var v = slots[a];
					var k = slots[b].toInt() & 63;
					slots[dst] = k == 0 ? v : ((v >>> k) | (v << (64 - k)));

				// ---- f32 Ops
				case WasmIr.OP_F32_EQ:
					slots[dst] = slotToF32(slots[a]) == slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_NE:
					slots[dst] = slotToF32(slots[a]) != slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_LT:
					slots[dst] = slotToF32(slots[a]) < slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_GT:
					slots[dst] = slotToF32(slots[a]) > slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_LE:
					slots[dst] = slotToF32(slots[a]) <= slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_GE:
					slots[dst] = slotToF32(slots[a]) >= slotToF32(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F32_ABS:
					slots[dst] = u32ToI64(slots[a].toInt() & 0x7FFFFFFF);
				case WasmIr.OP_F32_NEG:
					slots[dst] = u32ToI64(slots[a].toInt() ^ 0x80000000);
				case WasmIr.OP_F32_CEIL:
					var x = slotToF32(slots[a]);
					var r = Math.isNaN(x) ? Math.NaN : (!Math.isFinite(x) || x == 0.0 ? x : Math.fceil(x));
					if (r == 0.0 && x < 0.0) r = -0.0;
					slots[dst] = f32ToSlot(r);
				case WasmIr.OP_F32_FLOOR:
					var x = slotToF32(slots[a]);
					var r = Math.isNaN(x) ? Math.NaN : (!Math.isFinite(x) || x == 0.0 ? x : Math.ffloor(x));
					slots[dst] = f32ToSlot(r);
				case WasmIr.OP_F32_TRUNC:
					slots[dst] = f32ToSlot(truncF64(slotToF32(slots[a])));
				case WasmIr.OP_F32_NEAREST:
					slots[dst] = f32ToSlot(nearestF64(slotToF32(slots[a])));
				case WasmIr.OP_F32_SQRT:
					var x = slotToF32(slots[a]);
					slots[dst] = f32ToSlot(x == 0.0 ? x : Math.sqrt(x));
				case WasmIr.OP_F32_ADD:
					slots[dst] = f32ToSlot(slotToF32(slots[a]) + slotToF32(slots[b]));
				case WasmIr.OP_F32_SUB:
					slots[dst] = f32ToSlot(slotToF32(slots[a]) - slotToF32(slots[b]));
				case WasmIr.OP_F32_MUL:
					slots[dst] = f32ToSlot(slotToF32(slots[a]) * slotToF32(slots[b]));
				case WasmIr.OP_F32_DIV:
					slots[dst] = f32ToSlot(slotToF32(slots[a]) / slotToF32(slots[b]));
				case WasmIr.OP_F32_MIN:
					slots[dst] = f32ToSlot(minF64(slotToF32(slots[a]), slotToF32(slots[b])));
				case WasmIr.OP_F32_MAX:
					slots[dst] = f32ToSlot(maxF64(slotToF32(slots[a]), slotToF32(slots[b])));
				case WasmIr.OP_F32_COPYSIGN:
					slots[dst] = u32ToI64((slots[a].toInt() & 0x7FFFFFFF) | (slots[b].toInt() & 0x80000000));

				// ---- f64 Ops
				case WasmIr.OP_F64_EQ:
					slots[dst] = slotToF64(slots[a]) == slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_NE:
					slots[dst] = slotToF64(slots[a]) != slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_LT:
					slots[dst] = slotToF64(slots[a]) < slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_GT:
					slots[dst] = slotToF64(slots[a]) > slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_LE:
					slots[dst] = slotToF64(slots[a]) <= slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_GE:
					slots[dst] = slotToF64(slots[a]) >= slotToF64(slots[b]) ? I64_ONE : I64_ZERO;
				case WasmIr.OP_F64_ABS:
					slots[dst] = slots[a] & I64_MAX;
				case WasmIr.OP_F64_NEG:
					slots[dst] = slots[a] ^ I64_MIN;
				case WasmIr.OP_F64_CEIL:
					var x = slotToF64(slots[a]);
					var r = Math.isNaN(x) ? Math.NaN : (!Math.isFinite(x) || x == 0.0 ? x : Math.fceil(x));
					if (r == 0.0 && x < 0.0) r = -0.0;
					slots[dst] = f64ToSlot(r);
				case WasmIr.OP_F64_FLOOR:
					var x = slotToF64(slots[a]);
					var r = Math.isNaN(x) ? Math.NaN : (!Math.isFinite(x) || x == 0.0 ? x : Math.ffloor(x));
					slots[dst] = f64ToSlot(r);
				case WasmIr.OP_F64_TRUNC:
					slots[dst] = f64ToSlot(truncF64(slotToF64(slots[a])));
				case WasmIr.OP_F64_NEAREST:
					slots[dst] = f64ToSlot(nearestF64(slotToF64(slots[a])));
				case WasmIr.OP_F64_SQRT:
					var x = slotToF64(slots[a]);
					slots[dst] = f64ToSlot(x == 0.0 ? x : Math.sqrt(x));
				case WasmIr.OP_F64_ADD:
					slots[dst] = f64ToSlot(slotToF64(slots[a]) + slotToF64(slots[b]));
				case WasmIr.OP_F64_SUB:
					slots[dst] = f64ToSlot(slotToF64(slots[a]) - slotToF64(slots[b]));
				case WasmIr.OP_F64_MUL:
					slots[dst] = f64ToSlot(slotToF64(slots[a]) * slotToF64(slots[b]));
				case WasmIr.OP_F64_DIV:
					slots[dst] = f64ToSlot(slotToF64(slots[a]) / slotToF64(slots[b]));
				case WasmIr.OP_F64_MIN:
					slots[dst] = f64ToSlot(minF64(slotToF64(slots[a]), slotToF64(slots[b])));
				case WasmIr.OP_F64_MAX:
					slots[dst] = f64ToSlot(maxF64(slotToF64(slots[a]), slotToF64(slots[b])));
				case WasmIr.OP_F64_COPYSIGN:
					slots[dst] = (slots[a] & I64_MAX) | (slots[b] & I64_MIN);

				// ---- Conversions, Reinterprets, Sign-Extensions, Saturating Truncs
				case WasmIr.OP_I32_WRAP_I64:
					slots[dst] = (slots[a].toInt() : I64);
				case WasmIr.OP_I32_TRUNC_F32_S:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x < -2147483648.0 || x >= 2147483648.0) throw new WasmError("runtime", "integer overflow");
					var t = truncF64(x);
					slots[dst] = ((t == -2147483648.0 ? I32_MIN : Std.int(t)) : I64);
				case WasmIr.OP_I32_TRUNC_F32_U:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x <= -1.0 || x >= 4294967296.0) throw new WasmError("runtime", "integer overflow");
					var t = truncF64(x);
					slots[dst] = ((t >= 2147483648.0 ? Std.int(t - 4294967296.0) : Std.int(t)) : I64);
				case WasmIr.OP_I32_TRUNC_F64_S:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x <= -2147483649.0 || x >= 2147483648.0) throw new WasmError("runtime", "integer overflow");
					var t = truncF64(x);
					slots[dst] = ((t == -2147483648.0 ? I32_MIN : Std.int(t)) : I64);
				case WasmIr.OP_I32_TRUNC_F64_U:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x <= -1.0 || x >= 4294967296.0) throw new WasmError("runtime", "integer overflow");
					var t = truncF64(x);
					slots[dst] = ((t >= 2147483648.0 ? Std.int(t - 4294967296.0) : Std.int(t)) : I64);
				case WasmIr.OP_I64_EXTEND_I32_S:
					slots[dst] = (slots[a].toInt() : I64);
				case WasmIr.OP_I64_EXTEND_I32_U:
					slots[dst] = u32ToI64(slots[a].toInt());
				case WasmIr.OP_I64_TRUNC_F32_S:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x < -9223372036854775808.0 || x >= 9223372036854775808.0) throw new WasmError("runtime", "integer overflow");
					slots[dst] = floatToI64Signed(x);
				case WasmIr.OP_I64_TRUNC_F32_U:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x <= -1.0 || x >= 18446744073709551616.0) throw new WasmError("runtime", "integer overflow");
					slots[dst] = floatToI64Unsigned(x);
				case WasmIr.OP_I64_TRUNC_F64_S:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x < -9223372036854775808.0 || x >= 9223372036854775808.0) throw new WasmError("runtime", "integer overflow");
					slots[dst] = floatToI64Signed(x);
				case WasmIr.OP_I64_TRUNC_F64_U:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) throw new WasmError("runtime", "invalid conversion to integer");
					if (x <= -1.0 || x >= 18446744073709551616.0) throw new WasmError("runtime", "integer overflow");
					slots[dst] = floatToI64Unsigned(x);
				case WasmIr.OP_F32_CONVERT_I32_S:
					slots[dst] = f32ToSlot((slots[a].toInt() : Float));
				case WasmIr.OP_F32_CONVERT_I32_U:
					var v = slots[a].toInt();
					slots[dst] = f32ToSlot(v < 0 ? (v : Float) + 4294967296.0 : (v : Float));
				case WasmIr.OP_F32_CONVERT_I64_S:
					slots[dst] = f32ToSlot(i64ToF32(slots[a]));
				case WasmIr.OP_F32_CONVERT_I64_U:
					slots[dst] = f32ToSlot(u64ToF32(slots[a]));
				case WasmIr.OP_F32_DEMOTE_F64:
					slots[dst] = f32ToSlot(slotToF64(slots[a]));
				case WasmIr.OP_F64_CONVERT_I32_S:
					slots[dst] = f64ToSlot((slots[a].toInt() : Float));
				case WasmIr.OP_F64_CONVERT_I32_U:
					var v = slots[a].toInt();
					slots[dst] = f64ToSlot(v < 0 ? (v : Float) + 4294967296.0 : (v : Float));
				case WasmIr.OP_F64_CONVERT_I64_S:
					slots[dst] = f64ToSlot(i64ToF64(slots[a]));
				case WasmIr.OP_F64_CONVERT_I64_U:
					slots[dst] = f64ToSlot(u64ToF64(slots[a]));
				case WasmIr.OP_F64_PROMOTE_F32:
					slots[dst] = f64ToSlot(slotToF32(slots[a]));
				case WasmIr.OP_I32_REINTERPRET_F32:
					slots[dst] = (slots[a].toInt() : I64);
				case WasmIr.OP_I64_REINTERPRET_F64:
					slots[dst] = slots[a];
				case WasmIr.OP_F32_REINTERPRET_I32:
					slots[dst] = u32ToI64(slots[a].toInt());
				case WasmIr.OP_F64_REINTERPRET_I64:
					slots[dst] = slots[a];
				case WasmIr.OP_I32_EXTEND8_S:
					slots[dst] = (((slots[a].toInt() << 24) >> 24) : I64);
				case WasmIr.OP_I32_EXTEND16_S:
					slots[dst] = (((slots[a].toInt() << 16) >> 16) : I64);
				case WasmIr.OP_I64_EXTEND8_S:
					slots[dst] = (slots[a] << 56) >> 56;
				case WasmIr.OP_I64_EXTEND16_S:
					slots[dst] = (slots[a] << 48) >> 48;
				case WasmIr.OP_I64_EXTEND32_S:
					slots[dst] = (slots[a] << 32) >> 32;
				case WasmIr.OP_I32_TRUNC_SAT_F32_S:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) slots[dst] = I64_ZERO;
					else if (x <= -2147483648.0) slots[dst] = (I32_MIN : I64);
					else if (x >= 2147483648.0) slots[dst] = (I32_MAX : I64);
					else slots[dst] = (Std.int(truncF64(x)) : I64);
				case WasmIr.OP_I32_TRUNC_SAT_F32_U:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x) || x <= 0.0) slots[dst] = I64_ZERO;
					else if (x >= 4294967296.0) slots[dst] = (-1 : I64);
					else {
						var t = truncF64(x);
						slots[dst] = ((t >= 2147483648.0 ? Std.int(t - 4294967296.0) : Std.int(t)) : I64);
					}
				case WasmIr.OP_I32_TRUNC_SAT_F64_S:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) slots[dst] = I64_ZERO;
					else if (x <= -2147483648.0) slots[dst] = (I32_MIN : I64);
					else if (x >= 2147483648.0) slots[dst] = (I32_MAX : I64);
					else slots[dst] = (Std.int(truncF64(x)) : I64);
				case WasmIr.OP_I32_TRUNC_SAT_F64_U:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x) || x <= 0.0) slots[dst] = I64_ZERO;
					else if (x >= 4294967296.0) slots[dst] = (-1 : I64);
					else {
						var t = truncF64(x);
						slots[dst] = ((t >= 2147483648.0 ? Std.int(t - 4294967296.0) : Std.int(t)) : I64);
					}
				case WasmIr.OP_I64_TRUNC_SAT_F32_S:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x)) slots[dst] = I64_ZERO;
					else if (x <= -9223372036854775808.0) slots[dst] = I64_MIN;
					else if (x >= 9223372036854775808.0) slots[dst] = I64_MAX;
					else slots[dst] = floatToI64Signed(x);
				case WasmIr.OP_I64_TRUNC_SAT_F32_U:
					var x = slotToF32(slots[a]);
					if (Math.isNaN(x) || x <= 0.0) slots[dst] = I64_ZERO;
					else if (x >= 18446744073709551616.0) slots[dst] = I64_NEG1;
					else slots[dst] = floatToI64Unsigned(x);
				case WasmIr.OP_I64_TRUNC_SAT_F64_S:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x)) slots[dst] = I64_ZERO;
					else if (x <= -9223372036854775808.0) slots[dst] = I64_MIN;
					else if (x >= 9223372036854775808.0) slots[dst] = I64_MAX;
					else slots[dst] = floatToI64Signed(x);
				case WasmIr.OP_I64_TRUNC_SAT_F64_U:
					var x = slotToF64(slots[a]);
					if (Math.isNaN(x) || x <= 0.0) slots[dst] = I64_ZERO;
					else if (x >= 18446744073709551616.0) slots[dst] = I64_NEG1;
					else slots[dst] = floatToI64Unsigned(x);
				case _:
					throw new WasmError("runtime", 'Unknown Wasm IR opcode $op');
			}
		}
	}

	static inline function checkMem(mem:Null<WasmMemory>, addrSlot:I64, offset:I64, width:Int):Int {
		if (mem == null) throw new WasmError("runtime", "out of bounds memory access");
		var base:I64 = mem.is64 ? addrSlot : u32ToI64(addrSlot.toInt());
		var len:I64 = (mem.data.length : I64);
		if (!inRange(base, offset, len)) throw new WasmError("runtime", "out of bounds memory access");
		var ea:I64 = base + offset;
		if (!inRange(ea, (width : I64), len)) throw new WasmError("runtime", "out of bounds memory access");
		return ea.toInt();
	}
}
