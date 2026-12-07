package helder.js.wasm;

import haxe.ds.Vector;
import haxe.io.FPHelper;
import helder.js.wasm.WasmTypes;
import hxmc.I64;

// Pure-Haxe Wasm 2.0 128-bit SIMD execution engine.
// Every v128 lives in parallel slots: slots[s] = low 64 bits, v128Hi[s] = high 64 bits.
class WasmSimd {
	static inline var I64_ZERO:I64 = (0 : I64);
	static inline var I64_ONE:I64 = (1 : I64);
	static inline var I64_NEG1:I64 = (-1 : I64);
	static final I64_MIN:I64 = ((-2147483648 : I64) << 32);
	static final I64_MAX:I64 = ~((-2147483648 : I64) << 32);

	static inline function u32ToI64(v:Int):I64
		return ((v : I64) << 32) >>> 32;

	static inline function makeI64(hi:Int, lo:Int):I64
		return ((hi : I64) << 32) | u32ToI64(lo);

	static inline function i64Hi(v:I64):Int
		return (v >>> 32).toInt();

	static inline function i64Lo(v:I64):Int
		return v.toInt();

	// ---- Lane accessors (little-endian: lane 0 in LSB of lo) ----

	static inline function getU8(lo:I64, hi:I64, idx:Int):Int {
		var w = idx < 8 ? lo : hi;
		var sh = (idx & 7) << 3;
		return (w >>> sh).toInt() & 0xFF;
	}

	static inline function getI8(lo:I64, hi:I64, idx:Int):Int {
		var v = getU8(lo, hi, idx);
		return v >= 128 ? v - 256 : v;
	}

	static inline function getU16(lo:I64, hi:I64, idx:Int):Int {
		var w = idx < 4 ? lo : hi;
		var sh = (idx & 3) << 4;
		return (w >>> sh).toInt() & 0xFFFF;
	}

	static inline function getI16(lo:I64, hi:I64, idx:Int):Int {
		var v = getU16(lo, hi, idx);
		return v >= 32768 ? v - 65536 : v;
	}

	static inline function getI32(lo:I64, hi:I64, idx:Int):Int {
		var w = idx < 2 ? lo : hi;
		return (idx & 1) == 0 ? i64Lo(w) : i64Hi(w);
	}

	static inline function getF32(lo:I64, hi:I64, idx:Int):Float
		return FPHelper.i32ToFloat(getI32(lo, hi, idx));

	static inline function getI64(lo:I64, hi:I64, idx:Int):I64
		return idx == 0 ? lo : hi;

	static inline function getF64(lo:I64, hi:I64, idx:Int):Float {
		var w = idx == 0 ? lo : hi;
		return FPHelper.i64ToDouble(i64Lo(w), i64Hi(w));
	}

	static inline function f64Bits(f:Float):I64 {
		var x = FPHelper.doubleToI64(f);
		return makeI64(x.high, x.low);
	}

	static inline function setU8(slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, idx:Int, val:Int):Void {
		var sh = (idx & 7) << 3;
		var mask = ~(u32ToI64(0xFF) << sh);
		var v = u32ToI64(val & 0xFF) << sh;
		if (idx < 8) slots[dst] = (slots[dst] & mask) | v else v128Hi[dst] = (v128Hi[dst] & mask) | v;
	}

	static inline function setU16(slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, idx:Int, val:Int):Void {
		var sh = (idx & 3) << 4;
		var mask = ~(u32ToI64(0xFFFF) << sh);
		var v = u32ToI64(val & 0xFFFF) << sh;
		if (idx < 4) slots[dst] = (slots[dst] & mask) | v else v128Hi[dst] = (v128Hi[dst] & mask) | v;
	}

	static inline function setI32(slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, idx:Int, val:Int):Void {
		var w = idx < 2 ? slots[dst] : v128Hi[dst];
		var nw = (idx & 1) == 0 ? makeI64(i64Hi(w), val) : makeI64(val, i64Lo(w));
		if (idx < 2) slots[dst] = nw else v128Hi[dst] = nw;
	}

	static inline function setI64(slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, idx:Int, val:I64):Void {
		if (idx == 0) slots[dst] = val else v128Hi[dst] = val;
	}

	// ---- Scalar helpers ----

	static inline function satI8(v:Int):Int return v < -128 ? -128 : (v > 127 ? 127 : v);
	static inline function satU8(v:Int):Int return v < 0 ? 0 : (v > 255 ? 255 : v);
	static inline function satI16(v:Int):Int return v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
	static inline function satU16(v:Int):Int return v < 0 ? 0 : (v > 65535 ? 65535 : v);

	static inline function u32Lt(a:Int, b:Int):Bool return (a ^ -2147483648) < (b ^ -2147483648);
	static inline function u32Gt(a:Int, b:Int):Bool return (a ^ -2147483648) > (b ^ -2147483648);
	static inline function u32Le(a:Int, b:Int):Bool return (a ^ -2147483648) <= (b ^ -2147483648);
	static inline function u32Ge(a:Int, b:Int):Bool return (a ^ -2147483648) >= (b ^ -2147483648);

	static inline function popcnt8(v:Int):Int {
		var x = v & 0xFF;
		var c = 0;
		while (x != 0) {
			x &= x - 1;
			c++;
		}
		return c;
	}

	static inline function isNegZero(x:Float):Bool return x == 0.0 && (1.0 / x) < 0.0;

	static inline function ceilF(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		var r = Math.fceil(x);
		return (r == 0.0 && x < 0.0) ? -0.0 : r;
	}

	static inline function floorF(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		return Math.ffloor(x);
	}

	static inline function truncF(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		var r = x < 0.0 ? Math.fceil(x) : Math.ffloor(x);
		return (r == 0.0 && x < 0.0) ? -0.0 : r;
	}

	static inline function nearestF(x:Float):Float {
		if (Math.isNaN(x)) return Math.NaN;
		if (!Math.isFinite(x) || x == 0.0) return x;
		var f = Math.ffloor(x);
		var diff = x - f;
		var r:Float;
		if (diff < 0.5) r = f
		else if (diff > 0.5) r = f + 1.0
		else r = (f % 2.0 == 0.0) ? f : f + 1.0;
		return (r == 0.0 && x < 0.0) ? -0.0 : r;
	}

	static inline function minF(a:Float, b:Float):Float {
		if (Math.isNaN(a) || Math.isNaN(b)) return Math.NaN;
		if (a == 0.0 && b == 0.0) return (isNegZero(a) || isNegZero(b)) ? -0.0 : 0.0;
		return a < b ? a : b;
	}

	static inline function maxF(a:Float, b:Float):Float {
		if (Math.isNaN(a) || Math.isNaN(b)) return Math.NaN;
		if (a == 0.0 && b == 0.0) return (isNegZero(a) && isNegZero(b)) ? -0.0 : 0.0;
		return a > b ? a : b;
	}

	static inline function truncSatI32S(x:Float):Int {
		if (Math.isNaN(x)) return 0;
		if (x >= 2147483647.0) return 2147483647;
		if (x <= -2147483648.0) return -2147483648;
		return Std.int(truncF(x));
	}

	static inline function truncSatI32U(x:Float):Int {
		if (Math.isNaN(x) || x <= 0.0) return 0;
		if (x >= 4294967295.0) return -1;
		var t = truncF(x);
		return t >= 2147483648.0 ? Std.int(t - 4294967296.0) : Std.int(t);
	}

	static inline function f32Add(a:Float, b:Float):Int return FPHelper.floatToI32(a + b);
	static inline function f32Sub(a:Float, b:Float):Int return FPHelper.floatToI32(a - b);
	static inline function f32Mul(a:Float, b:Float):Int return FPHelper.floatToI32(a * b);
	static inline function f32Div(a:Float, b:Float):Int return FPHelper.floatToI32(a / b);

	static inline function u64Le(a:I64, b:I64):Bool
		return (a ^ I64_MIN) <= (b ^ I64_MIN);

	static inline function checkMem(mem:Null<WasmMemory>, addrSlot:I64, offset:I64, width:Int):Int {
		if (mem == null) throw new WasmError("runtime", "out of bounds memory access");
		var base:I64 = mem.is64 ? addrSlot : u32ToI64(addrSlot.toInt());
		var len:I64 = (mem.data.length : I64);
		if (!u64Le(base, len) || !u64Le(offset, len - base)) throw new WasmError("runtime", "out of bounds memory access");
		var ea:I64 = base + offset;
		if (!u64Le(ea, len) || !u64Le((width : I64), len - ea)) throw new WasmError("runtime", "out of bounds memory access");
		return ea.toInt();
	}

	// =========================================================================
	// Memory ops (OP_SIMD_MEM)
	// =========================================================================

	public static function execMem(mem:WasmMemory, offset:I64, sub:Int, lane:Int, slots:Vector<I64>, v128Hi:Vector<I64>, valSlot:Int, addrSlot:Int):Void {
		var addr = slots[addrSlot];
		var data = mem.data;
		switch sub {
			case 0: // v128.load
				var p = checkMem(mem, addr, offset, 16);
				slots[valSlot] = makeI64(data.getInt32(p + 4), data.getInt32(p));
				v128Hi[valSlot] = makeI64(data.getInt32(p + 12), data.getInt32(p + 8));
			case 1: // v128.load8x8_s
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = I64_ZERO;
				v128Hi[valSlot] = I64_ZERO;
				for (i in 0...8) {
					var b = data.get(p + i);
					setU16(slots, v128Hi, valSlot, i, b >= 128 ? b - 256 : b);
				}
			case 2: // v128.load8x8_u
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = I64_ZERO;
				v128Hi[valSlot] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, valSlot, i, data.get(p + i));
			case 3: // v128.load16x4_s
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = I64_ZERO;
				v128Hi[valSlot] = I64_ZERO;
				for (i in 0...4) {
					var v = data.getUInt16(p + (i << 1));
					setI32(slots, v128Hi, valSlot, i, v >= 32768 ? v - 65536 : v);
				}
			case 4: // v128.load16x4_u
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = I64_ZERO;
				v128Hi[valSlot] = I64_ZERO;
				for (i in 0...4) setI32(slots, v128Hi, valSlot, i, data.getUInt16(p + (i << 1)));
			case 5: // v128.load32x2_s
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = (data.getInt32(p) : I64);
				v128Hi[valSlot] = (data.getInt32(p + 4) : I64);
			case 6: // v128.load32x2_u
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = u32ToI64(data.getInt32(p));
				v128Hi[valSlot] = u32ToI64(data.getInt32(p + 4));
			case 7: // v128.load8_splat
				var p = checkMem(mem, addr, offset, 1);
				var b = data.get(p);
				var w32 = b | (b << 8) | (b << 16) | (b << 24);
				var w64 = makeI64(w32, w32);
				slots[valSlot] = w64;
				v128Hi[valSlot] = w64;
			case 8: // v128.load16_splat
				var p = checkMem(mem, addr, offset, 2);
				var h = data.getUInt16(p);
				var w32 = h | (h << 16);
				var w64 = makeI64(w32, w32);
				slots[valSlot] = w64;
				v128Hi[valSlot] = w64;
			case 9: // v128.load32_splat
				var p = checkMem(mem, addr, offset, 4);
				var w32 = data.getInt32(p);
				var w64 = makeI64(w32, w32);
				slots[valSlot] = w64;
				v128Hi[valSlot] = w64;
			case 10: // v128.load64_splat
				var p = checkMem(mem, addr, offset, 8);
				var w64 = makeI64(data.getInt32(p + 4), data.getInt32(p));
				slots[valSlot] = w64;
				v128Hi[valSlot] = w64;
			case 11: // v128.store
				var p = checkMem(mem, addr, offset, 16);
				var lo = slots[valSlot];
				var hi = v128Hi[valSlot];
				data.setInt32(p, i64Lo(lo));
				data.setInt32(p + 4, i64Hi(lo));
				data.setInt32(p + 8, i64Lo(hi));
				data.setInt32(p + 12, i64Hi(hi));
			case 84: // v128.load8_lane
				var p = checkMem(mem, addr, offset, 1);
				var outSlot = valSlot >>> 16;
				var vecSlot = valSlot & 0xFFFF;
				slots[outSlot] = slots[vecSlot];
				v128Hi[outSlot] = v128Hi[vecSlot];
				setU8(slots, v128Hi, outSlot, lane, data.get(p));
			case 85: // v128.load16_lane
				var p = checkMem(mem, addr, offset, 2);
				var outSlot = valSlot >>> 16;
				var vecSlot = valSlot & 0xFFFF;
				slots[outSlot] = slots[vecSlot];
				v128Hi[outSlot] = v128Hi[vecSlot];
				setU16(slots, v128Hi, outSlot, lane, data.getUInt16(p));
			case 86: // v128.load32_lane
				var p = checkMem(mem, addr, offset, 4);
				var outSlot = valSlot >>> 16;
				var vecSlot = valSlot & 0xFFFF;
				slots[outSlot] = slots[vecSlot];
				v128Hi[outSlot] = v128Hi[vecSlot];
				setI32(slots, v128Hi, outSlot, lane, data.getInt32(p));
			case 87: // v128.load64_lane
				var p = checkMem(mem, addr, offset, 8);
				var outSlot = valSlot >>> 16;
				var vecSlot = valSlot & 0xFFFF;
				slots[outSlot] = slots[vecSlot];
				v128Hi[outSlot] = v128Hi[vecSlot];
				setI64(slots, v128Hi, outSlot, lane, makeI64(data.getInt32(p + 4), data.getInt32(p)));
			case 88: // v128.store8_lane
				var p = checkMem(mem, addr, offset, 1);
				data.set(p, getU8(slots[valSlot], v128Hi[valSlot], lane));
			case 89: // v128.store16_lane
				var p = checkMem(mem, addr, offset, 2);
				data.setUInt16(p, getU16(slots[valSlot], v128Hi[valSlot], lane));
			case 90: // v128.store32_lane
				var p = checkMem(mem, addr, offset, 4);
				data.setInt32(p, getI32(slots[valSlot], v128Hi[valSlot], lane));
			case 91: // v128.store64_lane
				var p = checkMem(mem, addr, offset, 8);
				var w = getI64(slots[valSlot], v128Hi[valSlot], lane);
				data.setInt32(p, i64Lo(w));
				data.setInt32(p + 4, i64Hi(w));
			case 92: // v128.load32_zero
				var p = checkMem(mem, addr, offset, 4);
				slots[valSlot] = u32ToI64(data.getInt32(p));
				v128Hi[valSlot] = I64_ZERO;
			case 93: // v128.load64_zero
				var p = checkMem(mem, addr, offset, 8);
				slots[valSlot] = makeI64(data.getInt32(p + 4), data.getInt32(p));
				v128Hi[valSlot] = I64_ZERO;
			case _:
				throw new WasmError("runtime", "unsupported SIMD mem op: " + sub);
		}
	}

	// =========================================================================
	// Extract / Replace lane ops (OP_SIMD_LANE)
	// =========================================================================

	public static function execLane(sub:Int, lane:Int, slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, srcA:Int, srcB:Int):Void {
		var alo = slots[srcA];
		var ahi = v128Hi[srcA];
		switch sub {
			case 21: slots[dst] = (getI8(alo, ahi, lane) : I64);
			case 22: slots[dst] = (getU8(alo, ahi, lane) : I64);
			case 23:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setU8(slots, v128Hi, dst, lane, slots[srcB].toInt());
			case 24: slots[dst] = (getI16(alo, ahi, lane) : I64);
			case 25: slots[dst] = (getU16(alo, ahi, lane) : I64);
			case 26:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setU16(slots, v128Hi, dst, lane, slots[srcB].toInt());
			case 27: slots[dst] = (getI32(alo, ahi, lane) : I64);
			case 28:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setI32(slots, v128Hi, dst, lane, slots[srcB].toInt());
			case 29: slots[dst] = getI64(alo, ahi, lane);
			case 30:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setI64(slots, v128Hi, dst, lane, slots[srcB]);
			case 31: slots[dst] = u32ToI64(getI32(alo, ahi, lane));
			case 32:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setI32(slots, v128Hi, dst, lane, slots[srcB].toInt());
			case 33: slots[dst] = getI64(alo, ahi, lane);
			case 34:
				slots[dst] = alo;
				v128Hi[dst] = ahi;
				setI64(slots, v128Hi, dst, lane, slots[srcB]);
			case _:
				throw new WasmError("runtime", "unsupported SIMD lane op: " + sub);
		}
	}

	// =========================================================================
	// Unary ops & splats (OP_SIMD_UN)
	// =========================================================================

	public static function execUn(sub:Int, slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, src:Int):Void {
		var alo = slots[src];
		var ahi = v128Hi[src];
		switch sub {
			// Splats
			case 15: // i8x16.splat
				var b = alo.toInt() & 0xFF;
				var w32 = b | (b << 8) | (b << 16) | (b << 24);
				var w64 = makeI64(w32, w32);
				slots[dst] = w64;
				v128Hi[dst] = w64;
			case 16: // i16x8.splat
				var h = alo.toInt() & 0xFFFF;
				var w32 = h | (h << 16);
				var w64 = makeI64(w32, w32);
				slots[dst] = w64;
				v128Hi[dst] = w64;
			case 17 | 19: // i32x4.splat | f32x4.splat
				var w32 = alo.toInt();
				var w64 = makeI64(w32, w32);
				slots[dst] = w64;
				v128Hi[dst] = w64;
			case 18 | 20: // i64x2.splat | f64x2.splat
				slots[dst] = alo;
				v128Hi[dst] = alo;

			// Bitwise / any_true
			case 77: // v128.not
				slots[dst] = ~alo;
				v128Hi[dst] = ~ahi;
			case 83: // v128.any_true
				slots[dst] = (alo != I64_ZERO || ahi != I64_ZERO) ? I64_ONE : I64_ZERO;

			// f32x4 <-> f64x2
			case 94: // f32x4.demote_f64x2_zero
				var f0 = getF64(alo, ahi, 0);
				var f1 = getF64(alo, ahi, 1);
				slots[dst] = makeI64(FPHelper.floatToI32(f1), FPHelper.floatToI32(f0));
				v128Hi[dst] = I64_ZERO;
			case 95: // f64x2.promote_low_f32x4
				var f0 = getF32(alo, ahi, 0);
				var f1 = getF32(alo, ahi, 1);
				slots[dst] = f64Bits(Math.isNaN(f0) ? Math.NaN : f0);
				v128Hi[dst] = f64Bits(Math.isNaN(f1) ? Math.NaN : f1);

			// i8x16 unary
			case 96: // i8x16.abs
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var v = getI8(alo, ahi, i);
					setU8(slots, v128Hi, dst, i, v < 0 ? -v : v);
				}
			case 97: // i8x16.neg
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, -getI8(alo, ahi, i));
			case 98: // i8x16.popcnt
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, popcnt8(getU8(alo, ahi, i)));
			case 99: // i8x16.all_true
				var ok = true;
				for (i in 0...16) if (getU8(alo, ahi, i) == 0) { ok = false; break; }
				slots[dst] = ok ? I64_ONE : I64_ZERO;
			case 100: // i8x16.bitmask
				var m = 0;
				for (i in 0...16) if ((getU8(alo, ahi, i) & 0x80) != 0) m |= (1 << i);
				slots[dst] = (m : I64);

			// f32x4 rounding
			case 103: // f32x4.ceil
				for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(ceilF(getF32(alo, ahi, i))));
			case 104: // f32x4.floor
				for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(floorF(getF32(alo, ahi, i))));
			case 105: // f32x4.trunc
				for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(truncF(getF32(alo, ahi, i))));
			case 106: // f32x4.nearest
				for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(nearestF(getF32(alo, ahi, i))));

			// f64x2 rounding
			case 116: // f64x2.ceil (0x74)
				slots[dst] = f64Bits(ceilF(getF64(alo, ahi, 0)));
				v128Hi[dst] = f64Bits(ceilF(getF64(alo, ahi, 1)));
			case 117: // f64x2.floor (0x75)
				slots[dst] = f64Bits(floorF(getF64(alo, ahi, 0)));
				v128Hi[dst] = f64Bits(floorF(getF64(alo, ahi, 1)));
			case 122: // f64x2.trunc (0x7A)
				slots[dst] = f64Bits(truncF(getF64(alo, ahi, 0)));
				v128Hi[dst] = f64Bits(truncF(getF64(alo, ahi, 1)));
			case 148: // f64x2.nearest (0x94)
				slots[dst] = f64Bits(nearestF(getF64(alo, ahi, 0)));
				v128Hi[dst] = f64Bits(nearestF(getF64(alo, ahi, 1)));

			// extadd_pairwise (0x7C..0x7F)
			case 124: // i16x8.extadd_pairwise_i8x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI8(alo, ahi, i * 2) + getI8(alo, ahi, i * 2 + 1));
			case 125: // i16x8.extadd_pairwise_i8x16_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU8(alo, ahi, i * 2) + getU8(alo, ahi, i * 2 + 1));
			case 126: // i32x4.extadd_pairwise_i16x8_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI16(alo, ahi, i * 2) + getI16(alo, ahi, i * 2 + 1));
			case 127: // i32x4.extadd_pairwise_i16x8_u
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getU16(alo, ahi, i * 2) + getU16(alo, ahi, i * 2 + 1));

			// i16x8 unary (0x80..0x8A)
			case 128: // i16x8.abs
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var v = getI16(alo, ahi, i);
					setU16(slots, v128Hi, dst, i, v < 0 ? -v : v);
				}
			case 129: // i16x8.neg
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, -getI16(alo, ahi, i));
			case 131: // i16x8.all_true
				var ok = true;
				for (i in 0...8) if (getU16(alo, ahi, i) == 0) { ok = false; break; }
				slots[dst] = ok ? I64_ONE : I64_ZERO;
			case 132: // i16x8.bitmask
				var m = 0;
				for (i in 0...8) if ((getU16(alo, ahi, i) & 0x8000) != 0) m |= (1 << i);
				slots[dst] = (m : I64);
			case 135: // i16x8.extend_low_i8x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI8(alo, ahi, i));
			case 136: // i16x8.extend_high_i8x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI8(alo, ahi, i + 8));
			case 137: // i16x8.extend_low_i8x16_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU8(alo, ahi, i));
			case 138: // i16x8.extend_high_i8x16_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU8(alo, ahi, i + 8));

			// i32x4 unary (0xA0..0xAA)
			case 160: // i32x4.abs
				for (i in 0...4) {
					var v = getI32(alo, ahi, i);
					setI32(slots, v128Hi, dst, i, v < 0 ? -v : v);
				}
			case 161: // i32x4.neg
				for (i in 0...4) setI32(slots, v128Hi, dst, i, -getI32(alo, ahi, i));
			case 163: // i32x4.all_true
				var ok = true;
				for (i in 0...4) if (getI32(alo, ahi, i) == 0) { ok = false; break; }
				slots[dst] = ok ? I64_ONE : I64_ZERO;
			case 164: // i32x4.bitmask
				var m = 0;
				for (i in 0...4) if (getI32(alo, ahi, i) < 0) m |= (1 << i);
				slots[dst] = (m : I64);
			case 167: // i32x4.extend_low_i16x8_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI16(alo, ahi, i));
			case 168: // i32x4.extend_high_i16x8_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI16(alo, ahi, i + 4));
			case 169: // i32x4.extend_low_i16x8_u
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getU16(alo, ahi, i));
			case 170: // i32x4.extend_high_i16x8_u
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getU16(alo, ahi, i + 4));

			// i64x2 unary
			case 192: // i64x2.abs
				slots[dst] = alo < I64_ZERO ? -alo : alo;
				v128Hi[dst] = ahi < I64_ZERO ? -ahi : ahi;
			case 193: // i64x2.neg
				slots[dst] = -alo;
				v128Hi[dst] = -ahi;
			case 195: // i64x2.all_true
				slots[dst] = (alo != I64_ZERO && ahi != I64_ZERO) ? I64_ONE : I64_ZERO;
			case 196: // i64x2.bitmask
				var m = (alo < I64_ZERO ? 1 : 0) | (ahi < I64_ZERO ? 2 : 0);
				slots[dst] = (m : I64);
			case 199: // i64x2.extend_low_i32x4_s
				slots[dst] = (getI32(alo, ahi, 0) : I64);
				v128Hi[dst] = (getI32(alo, ahi, 1) : I64);
			case 200: // i64x2.extend_high_i32x4_s
				slots[dst] = (getI32(alo, ahi, 2) : I64);
				v128Hi[dst] = (getI32(alo, ahi, 3) : I64);
			case 201: // i64x2.extend_low_i32x4_u
				slots[dst] = u32ToI64(getI32(alo, ahi, 0));
				v128Hi[dst] = u32ToI64(getI32(alo, ahi, 1));
			case 202: // i64x2.extend_high_i32x4_u
				slots[dst] = u32ToI64(getI32(alo, ahi, 2));
				v128Hi[dst] = u32ToI64(getI32(alo, ahi, 3));

			// f32x4 unary
			case 224: // f32x4.abs
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) & 0x7FFFFFFF);
			case 225: // f32x4.neg
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) ^ 0x80000000);
			case 227: // f32x4.sqrt
				for (i in 0...4) {
					var x = getF32(alo, ahi, i);
					setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(x == 0.0 ? x : Math.sqrt(x)));
				}

			// f64x2 unary
			case 236: // f64x2.abs
				slots[dst] = alo & I64_MAX;
				v128Hi[dst] = ahi & I64_MAX;
			case 237: // f64x2.neg
				slots[dst] = alo ^ I64_MIN;
				v128Hi[dst] = ahi ^ I64_MIN;
			case 239: // f64x2.sqrt
				var x0 = getF64(alo, ahi, 0);
				var x1 = getF64(alo, ahi, 1);
				slots[dst] = f64Bits(x0 == 0.0 ? x0 : Math.sqrt(x0));
				v128Hi[dst] = f64Bits(x1 == 0.0 ? x1 : Math.sqrt(x1));

			// Conversions (+ relaxed-simd truncs 257..260)
			case 248 | 257: // i32x4.trunc_sat_f32x4_s | relaxed
				for (i in 0...4) setI32(slots, v128Hi, dst, i, truncSatI32S(getF32(alo, ahi, i)));
			case 249 | 258: // i32x4.trunc_sat_f32x4_u | relaxed
				for (i in 0...4) setI32(slots, v128Hi, dst, i, truncSatI32U(getF32(alo, ahi, i)));
			case 250: // f32x4.convert_i32x4_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32((getI32(alo, ahi, i) : Float)));
			case 251: // f32x4.convert_i32x4_u
				for (i in 0...4) {
					var u = getI32(alo, ahi, i);
					var f:Float = u < 0 ? (u : Float) + 4294967296.0 : (u : Float);
					setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(f));
				}
			case 252 | 259: // i32x4.trunc_sat_f64x2_s_zero | relaxed
				var r0 = truncSatI32S(getF64(alo, ahi, 0));
				var r1 = truncSatI32S(getF64(alo, ahi, 1));
				slots[dst] = makeI64(r1, r0);
				v128Hi[dst] = I64_ZERO;
			case 253 | 260: // i32x4.trunc_sat_f64x2_u_zero | relaxed
				var r0 = truncSatI32U(getF64(alo, ahi, 0));
				var r1 = truncSatI32U(getF64(alo, ahi, 1));
				slots[dst] = makeI64(r1, r0);
				v128Hi[dst] = I64_ZERO;
			case 254: // f64x2.convert_low_i32x4_s
				slots[dst] = f64Bits((getI32(alo, ahi, 0) : Float));
				v128Hi[dst] = f64Bits((getI32(alo, ahi, 1) : Float));
			case 255: // f64x2.convert_low_i32x4_u
				var u0 = getI32(alo, ahi, 0);
				var u1 = getI32(alo, ahi, 1);
				slots[dst] = f64Bits(u0 < 0 ? (u0 : Float) + 4294967296.0 : (u0 : Float));
				v128Hi[dst] = f64Bits(u1 < 0 ? (u1 : Float) + 4294967296.0 : (u1 : Float));

			case _:
				throw new WasmError("runtime", "unsupported SIMD unary op: " + sub);
		}
	}

	// =========================================================================
	// Binary ops (OP_SIMD_BIN)
	// =========================================================================

	public static function execBin(sub:Int, slots:Vector<I64>, v128Hi:Vector<I64>, dst:Int, srcA:Int, srcB:Int):Void {
		var alo = slots[srcA];
		var ahi = v128Hi[srcA];
		var blo = slots[srcB];
		var bhi = v128Hi[srcB];
		switch sub {
			case 14 | 256: // i8x16.swizzle | relaxed_swizzle
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var idx = getU8(blo, bhi, i);
					setU8(slots, v128Hi, dst, i, idx < 16 ? getU8(alo, ahi, idx) : 0);
				}

			// i8x16 comparisons (35..44)
			case 35 | 36 | 37 | 38 | 39 | 40 | 41 | 42 | 43 | 44:
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var res = switch sub {
						case 35: getU8(alo, ahi, i) == getU8(blo, bhi, i);
						case 36: getU8(alo, ahi, i) != getU8(blo, bhi, i);
						case 37: getI8(alo, ahi, i) < getI8(blo, bhi, i);
						case 38: getU8(alo, ahi, i) < getU8(blo, bhi, i);
						case 39: getI8(alo, ahi, i) > getI8(blo, bhi, i);
						case 40: getU8(alo, ahi, i) > getU8(blo, bhi, i);
						case 41: getI8(alo, ahi, i) <= getI8(blo, bhi, i);
						case 42: getU8(alo, ahi, i) <= getU8(blo, bhi, i);
						case 43: getI8(alo, ahi, i) >= getI8(blo, bhi, i);
						default: getU8(alo, ahi, i) >= getU8(blo, bhi, i);
					};
					if (res) setU8(slots, v128Hi, dst, i, 0xFF);
				}

			// i16x8 comparisons (45..54)
			case 45 | 46 | 47 | 48 | 49 | 50 | 51 | 52 | 53 | 54:
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var res = switch sub {
						case 45: getU16(alo, ahi, i) == getU16(blo, bhi, i);
						case 46: getU16(alo, ahi, i) != getU16(blo, bhi, i);
						case 47: getI16(alo, ahi, i) < getI16(blo, bhi, i);
						case 48: getU16(alo, ahi, i) < getU16(blo, bhi, i);
						case 49: getI16(alo, ahi, i) > getI16(blo, bhi, i);
						case 50: getU16(alo, ahi, i) > getU16(blo, bhi, i);
						case 51: getI16(alo, ahi, i) <= getI16(blo, bhi, i);
						case 52: getU16(alo, ahi, i) <= getU16(blo, bhi, i);
						case 53: getI16(alo, ahi, i) >= getI16(blo, bhi, i);
						default: getU16(alo, ahi, i) >= getU16(blo, bhi, i);
					};
					if (res) setU16(slots, v128Hi, dst, i, 0xFFFF);
				}

			// i32x4 comparisons (55..64)
			case 55 | 56 | 57 | 58 | 59 | 60 | 61 | 62 | 63 | 64:
				for (i in 0...4) {
					var x = getI32(alo, ahi, i);
					var y = getI32(blo, bhi, i);
					var res = switch sub {
						case 55: x == y;
						case 56: x != y;
						case 57: x < y;
						case 58: u32Lt(x, y);
						case 59: x > y;
						case 60: u32Gt(x, y);
						case 61: x <= y;
						case 62: u32Le(x, y);
						case 63: x >= y;
						default: u32Ge(x, y);
					};
					setI32(slots, v128Hi, dst, i, res ? -1 : 0);
				}

			// f32x4 comparisons (65..70)
			case 65 | 66 | 67 | 68 | 69 | 70:
				for (i in 0...4) {
					var x = getF32(alo, ahi, i);
					var y = getF32(blo, bhi, i);
					var res = switch sub {
						case 65: x == y;
						case 66: x != y;
						case 67: x < y;
						case 68: x > y;
						case 69: x <= y;
						default: x >= y;
					};
					setI32(slots, v128Hi, dst, i, res ? -1 : 0);
				}

			// f64x2 comparisons (71..76)
			case 71 | 72 | 73 | 74 | 75 | 76:
				for (i in 0...2) {
					var x = getF64(alo, ahi, i);
					var y = getF64(blo, bhi, i);
					var res = switch sub {
						case 71: x == y;
						case 72: x != y;
						case 73: x < y;
						case 74: x > y;
						case 75: x <= y;
						default: x >= y;
					};
					setI64(slots, v128Hi, dst, i, res ? I64_NEG1 : I64_ZERO);
				}

			// Bitwise
			case 78: // v128.and
				slots[dst] = alo & blo;
				v128Hi[dst] = ahi & bhi;
			case 79: // v128.andnot
				slots[dst] = alo & ~blo;
				v128Hi[dst] = ahi & ~bhi;
			case 80: // v128.or
				slots[dst] = alo | blo;
				v128Hi[dst] = ahi | bhi;
			case 81: // v128.xor
				slots[dst] = alo ^ blo;
				v128Hi[dst] = ahi ^ bhi;

			// i8x16 narrow, shifts, arith, min/max, avgr
			case 101: // i8x16.narrow_i16x8_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU8(slots, v128Hi, dst, i, satI8(getI16(alo, ahi, i)));
				for (i in 0...8) setU8(slots, v128Hi, dst, i + 8, satI8(getI16(blo, bhi, i)));
			case 102: // i8x16.narrow_i16x8_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU8(slots, v128Hi, dst, i, satU8(getI16(alo, ahi, i)));
				for (i in 0...8) setU8(slots, v128Hi, dst, i + 8, satU8(getI16(blo, bhi, i)));
			case 107: // i8x16.shl
				var sh = blo.toInt() & 7;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, getU8(alo, ahi, i) << sh);
			case 108: // i8x16.shr_s
				var sh = blo.toInt() & 7;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, getI8(alo, ahi, i) >> sh);
			case 109: // i8x16.shr_u
				var sh = blo.toInt() & 7;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, getU8(alo, ahi, i) >>> sh);
			case 110: // i8x16.add
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, getU8(alo, ahi, i) + getU8(blo, bhi, i));
			case 111: // i8x16.add_sat_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, satI8(getI8(alo, ahi, i) + getI8(blo, bhi, i)));
			case 112: // i8x16.add_sat_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, satU8(getU8(alo, ahi, i) + getU8(blo, bhi, i)));
			case 113: // i8x16.sub
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, getU8(alo, ahi, i) - getU8(blo, bhi, i));
			case 114: // i8x16.sub_sat_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, satI8(getI8(alo, ahi, i) - getI8(blo, bhi, i)));
			case 115: // i8x16.sub_sat_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, satU8(getU8(alo, ahi, i) - getU8(blo, bhi, i)));
			case 118: // i8x16.min_s (0x76)
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var x = getI8(alo, ahi, i); var y = getI8(blo, bhi, i);
					setU8(slots, v128Hi, dst, i, x < y ? x : y);
				}
			case 119: // i8x16.min_u (0x77)
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var x = getU8(alo, ahi, i); var y = getU8(blo, bhi, i);
					setU8(slots, v128Hi, dst, i, x < y ? x : y);
				}
			case 120: // i8x16.max_s (0x78)
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var x = getI8(alo, ahi, i); var y = getI8(blo, bhi, i);
					setU8(slots, v128Hi, dst, i, x > y ? x : y);
				}
			case 121: // i8x16.max_u (0x79)
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) {
					var x = getU8(alo, ahi, i); var y = getU8(blo, bhi, i);
					setU8(slots, v128Hi, dst, i, x > y ? x : y);
				}
			case 123: // i8x16.avgr_u (0x7B)
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...16) setU8(slots, v128Hi, dst, i, (getU8(alo, ahi, i) + getU8(blo, bhi, i) + 1) >>> 1);

			// i16x8 ops (0x82..0x9F)
			case 130 | 273: // i16x8.q15mulr_sat_s | relaxed_q15mulr_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var p = getI16(alo, ahi, i) * getI16(blo, bhi, i) + 0x4000;
					setU16(slots, v128Hi, dst, i, satI16(p >> 15));
				}
			case 133: // i16x8.narrow_i32x4_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...4) setU16(slots, v128Hi, dst, i, satI16(getI32(alo, ahi, i)));
				for (i in 0...4) setU16(slots, v128Hi, dst, i + 4, satI16(getI32(blo, bhi, i)));
			case 134: // i16x8.narrow_i32x4_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...4) setU16(slots, v128Hi, dst, i, satU16(getI32(alo, ahi, i)));
				for (i in 0...4) setU16(slots, v128Hi, dst, i + 4, satU16(getI32(blo, bhi, i)));
			case 139: // i16x8.shl
				var sh = blo.toInt() & 15;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU16(alo, ahi, i) << sh);
			case 140: // i16x8.shr_s
				var sh = blo.toInt() & 15;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI16(alo, ahi, i) >> sh);
			case 141: // i16x8.shr_u
				var sh = blo.toInt() & 15;
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU16(alo, ahi, i) >>> sh);
			case 142: // i16x8.add
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU16(alo, ahi, i) + getU16(blo, bhi, i));
			case 143: // i16x8.add_sat_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, satI16(getI16(alo, ahi, i) + getI16(blo, bhi, i)));
			case 144: // i16x8.add_sat_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, satU16(getU16(alo, ahi, i) + getU16(blo, bhi, i)));
			case 145: // i16x8.sub
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU16(alo, ahi, i) - getU16(blo, bhi, i));
			case 146: // i16x8.sub_sat_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, satI16(getI16(alo, ahi, i) - getI16(blo, bhi, i)));
			case 147: // i16x8.sub_sat_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, satU16(getU16(alo, ahi, i) - getU16(blo, bhi, i)));
			case 149: // i16x8.mul
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI16(alo, ahi, i) * getI16(blo, bhi, i));
			case 150: // i16x8.min_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var x = getI16(alo, ahi, i); var y = getI16(blo, bhi, i);
					setU16(slots, v128Hi, dst, i, x < y ? x : y);
				}
			case 151: // i16x8.min_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var x = getU16(alo, ahi, i); var y = getU16(blo, bhi, i);
					setU16(slots, v128Hi, dst, i, x < y ? x : y);
				}
			case 152: // i16x8.max_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var x = getI16(alo, ahi, i); var y = getI16(blo, bhi, i);
					setU16(slots, v128Hi, dst, i, x > y ? x : y);
				}
			case 153: // i16x8.max_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var x = getU16(alo, ahi, i); var y = getU16(blo, bhi, i);
					setU16(slots, v128Hi, dst, i, x > y ? x : y);
				}
			case 155: // i16x8.avgr_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, (getU16(alo, ahi, i) + getU16(blo, bhi, i) + 1) >>> 1);
			case 156: // i16x8.extmul_low_i8x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI8(alo, ahi, i) * getI8(blo, bhi, i));
			case 157: // i16x8.extmul_high_i8x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getI8(alo, ahi, i + 8) * getI8(blo, bhi, i + 8));
			case 158: // i16x8.extmul_low_i8x16_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU8(alo, ahi, i) * getU8(blo, bhi, i));
			case 159: // i16x8.extmul_high_i8x16_u
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) setU16(slots, v128Hi, dst, i, getU8(alo, ahi, i + 8) * getU8(blo, bhi, i + 8));

			// i32x4 ops (0xAB..0xBF)
			case 171: // i32x4.shl
				var sh = blo.toInt() & 31;
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) << sh);
			case 172: // i32x4.shr_s
				var sh = blo.toInt() & 31;
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) >> sh);
			case 173: // i32x4.shr_u
				var sh = blo.toInt() & 31;
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) >>> sh);
			case 174: // i32x4.add
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) + getI32(blo, bhi, i));
			case 177: // i32x4.sub
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) - getI32(blo, bhi, i));
			case 181: // i32x4.mul
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI32(alo, ahi, i) * getI32(blo, bhi, i));
			case 182: // i32x4.min_s
				for (i in 0...4) {
					var x = getI32(alo, ahi, i); var y = getI32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, x < y ? x : y);
				}
			case 183: // i32x4.min_u
				for (i in 0...4) {
					var x = getI32(alo, ahi, i); var y = getI32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, u32Lt(x, y) ? x : y);
				}
			case 184: // i32x4.max_s
				for (i in 0...4) {
					var x = getI32(alo, ahi, i); var y = getI32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, x > y ? x : y);
				}
			case 185: // i32x4.max_u
				for (i in 0...4) {
					var x = getI32(alo, ahi, i); var y = getI32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, u32Gt(x, y) ? x : y);
				}
			case 186: // i32x4.dot_i16x8_s
				for (i in 0...4) {
					var p0 = getI16(alo, ahi, i * 2) * getI16(blo, bhi, i * 2);
					var p1 = getI16(alo, ahi, i * 2 + 1) * getI16(blo, bhi, i * 2 + 1);
					setI32(slots, v128Hi, dst, i, p0 + p1);
				}
			case 188: // i32x4.extmul_low_i16x8_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI16(alo, ahi, i) * getI16(blo, bhi, i));
			case 189: // i32x4.extmul_high_i16x8_s
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getI16(alo, ahi, i + 4) * getI16(blo, bhi, i + 4));
			case 190: // i32x4.extmul_low_i16x8_u
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getU16(alo, ahi, i) * getU16(blo, bhi, i));
			case 191: // i32x4.extmul_high_i16x8_u
				for (i in 0...4) setI32(slots, v128Hi, dst, i, getU16(alo, ahi, i + 4) * getU16(blo, bhi, i + 4));

			// i64x2 ops
			case 203: // i64x2.shl
				var sh = blo.toInt() & 63;
				slots[dst] = alo << sh;
				v128Hi[dst] = ahi << sh;
			case 204: // i64x2.shr_s
				var sh = blo.toInt() & 63;
				slots[dst] = alo >> sh;
				v128Hi[dst] = ahi >> sh;
			case 205: // i64x2.shr_u
				var sh = blo.toInt() & 63;
				slots[dst] = alo >>> sh;
				v128Hi[dst] = ahi >>> sh;
			case 206: // i64x2.add
				slots[dst] = alo + blo;
				v128Hi[dst] = ahi + bhi;
			case 209: // i64x2.sub
				slots[dst] = alo - blo;
				v128Hi[dst] = ahi - bhi;
			case 213: // i64x2.mul (0xD5)
				slots[dst] = alo * blo;
				v128Hi[dst] = ahi * bhi;
			case 214: // i64x2.eq
				slots[dst] = alo == blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi == bhi ? I64_NEG1 : I64_ZERO;
			case 215: // i64x2.ne
				slots[dst] = alo != blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi != bhi ? I64_NEG1 : I64_ZERO;
			case 216: // i64x2.lt_s
				slots[dst] = alo < blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi < bhi ? I64_NEG1 : I64_ZERO;
			case 217: // i64x2.gt_s
				slots[dst] = alo > blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi > bhi ? I64_NEG1 : I64_ZERO;
			case 218: // i64x2.le_s
				slots[dst] = alo <= blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi <= bhi ? I64_NEG1 : I64_ZERO;
			case 219: // i64x2.ge_s
				slots[dst] = alo >= blo ? I64_NEG1 : I64_ZERO;
				v128Hi[dst] = ahi >= bhi ? I64_NEG1 : I64_ZERO;
			case 220: // i64x2.extmul_low_i32x4_s
				slots[dst] = (getI32(alo, ahi, 0) : I64) * (getI32(blo, bhi, 0) : I64);
				v128Hi[dst] = (getI32(alo, ahi, 1) : I64) * (getI32(blo, bhi, 1) : I64);
			case 221: // i64x2.extmul_high_i32x4_s
				slots[dst] = (getI32(alo, ahi, 2) : I64) * (getI32(blo, bhi, 2) : I64);
				v128Hi[dst] = (getI32(alo, ahi, 3) : I64) * (getI32(blo, bhi, 3) : I64);
			case 222: // i64x2.extmul_low_i32x4_u
				slots[dst] = u32ToI64(getI32(alo, ahi, 0)) * u32ToI64(getI32(blo, bhi, 0));
				v128Hi[dst] = u32ToI64(getI32(alo, ahi, 1)) * u32ToI64(getI32(blo, bhi, 1));
			case 223: // i64x2.extmul_high_i32x4_u
				slots[dst] = u32ToI64(getI32(alo, ahi, 2)) * u32ToI64(getI32(blo, bhi, 2));
				v128Hi[dst] = u32ToI64(getI32(alo, ahi, 3)) * u32ToI64(getI32(blo, bhi, 3));

			// f32x4 binary
			case 228: for (i in 0...4) setI32(slots, v128Hi, dst, i, f32Add(getF32(alo, ahi, i), getF32(blo, bhi, i)));
			case 229: for (i in 0...4) setI32(slots, v128Hi, dst, i, f32Sub(getF32(alo, ahi, i), getF32(blo, bhi, i)));
			case 230: for (i in 0...4) setI32(slots, v128Hi, dst, i, f32Mul(getF32(alo, ahi, i), getF32(blo, bhi, i)));
			case 231: for (i in 0...4) setI32(slots, v128Hi, dst, i, f32Div(getF32(alo, ahi, i), getF32(blo, bhi, i)));
			case 232: for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(minF(getF32(alo, ahi, i), getF32(blo, bhi, i))));
			case 233: for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(maxF(getF32(alo, ahi, i), getF32(blo, bhi, i))));
			case 234 | 269: // f32x4.pmin | relaxed_min
				for (i in 0...4) {
					var x = getF32(alo, ahi, i); var y = getF32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, (y < x) ? getI32(blo, bhi, i) : getI32(alo, ahi, i));
				}
			case 235 | 270: // f32x4.pmax | relaxed_max
				for (i in 0...4) {
					var x = getF32(alo, ahi, i); var y = getF32(blo, bhi, i);
					setI32(slots, v128Hi, dst, i, (x < y) ? getI32(blo, bhi, i) : getI32(alo, ahi, i));
				}

			// f64x2 binary
			case 240:
				slots[dst] = f64Bits(getF64(alo, ahi, 0) + getF64(blo, bhi, 0));
				v128Hi[dst] = f64Bits(getF64(alo, ahi, 1) + getF64(blo, bhi, 1));
			case 241:
				slots[dst] = f64Bits(getF64(alo, ahi, 0) - getF64(blo, bhi, 0));
				v128Hi[dst] = f64Bits(getF64(alo, ahi, 1) - getF64(blo, bhi, 1));
			case 242:
				slots[dst] = f64Bits(getF64(alo, ahi, 0) * getF64(blo, bhi, 0));
				v128Hi[dst] = f64Bits(getF64(alo, ahi, 1) * getF64(blo, bhi, 1));
			case 243:
				slots[dst] = f64Bits(getF64(alo, ahi, 0) / getF64(blo, bhi, 0));
				v128Hi[dst] = f64Bits(getF64(alo, ahi, 1) / getF64(blo, bhi, 1));
			case 244:
				slots[dst] = f64Bits(minF(getF64(alo, ahi, 0), getF64(blo, bhi, 0)));
				v128Hi[dst] = f64Bits(minF(getF64(alo, ahi, 1), getF64(blo, bhi, 1)));
			case 245:
				slots[dst] = f64Bits(maxF(getF64(alo, ahi, 0), getF64(blo, bhi, 0)));
				v128Hi[dst] = f64Bits(maxF(getF64(alo, ahi, 1), getF64(blo, bhi, 1)));
			case 246 | 271: // f64x2.pmin | relaxed_min
				slots[dst] = (getF64(blo, bhi, 0) < getF64(alo, ahi, 0)) ? blo : alo;
				v128Hi[dst] = (getF64(blo, bhi, 1) < getF64(alo, ahi, 1)) ? bhi : ahi;
			case 247 | 272: // f64x2.pmax | relaxed_max
				slots[dst] = (getF64(alo, ahi, 0) < getF64(blo, bhi, 0)) ? blo : alo;
				v128Hi[dst] = (getF64(alo, ahi, 1) < getF64(blo, bhi, 1)) ? bhi : ahi;
			case 274: // i16x8.relaxed_dot_i8x16_i7x16_s
				slots[dst] = I64_ZERO; v128Hi[dst] = I64_ZERO;
				for (i in 0...8) {
					var p0 = getI8(alo, ahi, i * 2) * getI8(blo, bhi, i * 2);
					var p1 = getI8(alo, ahi, i * 2 + 1) * getI8(blo, bhi, i * 2 + 1);
					setU16(slots, v128Hi, dst, i, p0 + p1);
				}

			case _:
				throw new WasmError("runtime", "unsupported SIMD binary op: " + sub);
		}
	}

	// =========================================================================
	// Ternary ops: i8x16.shuffle (13) and v128.bitselect (82)
	// =========================================================================

	public static function execTern(sub:Int, slots:Vector<I64>, v128Hi:Vector<I64>, v128Consts:Vector<I64>, dst:Int, srcA:Int, srcB:Int, srcC:Int):Void {
		var alo = slots[srcA];
		var ahi = v128Hi[srcA];
		var blo = slots[srcB];
		var bhi = v128Hi[srcB];
		if (sub == 82 || sub == 265 || sub == 266 || sub == 267 || sub == 268) { // v128.bitselect | relaxed_laneselect
			var clo = slots[srcC];
			var chi = v128Hi[srcC];
			slots[dst] = (alo & clo) | (blo & ~clo);
			v128Hi[dst] = (ahi & chi) | (bhi & ~chi);
		} else if (sub == 13) { // i8x16.shuffle (srcC is v128ConstIdx of 16 lane bytes)
			var mlo = v128Consts[srcC << 1];
			var mhi = v128Consts[(srcC << 1) + 1];
			slots[dst] = I64_ZERO;
			v128Hi[dst] = I64_ZERO;
			for (i in 0...16) {
				var lane = getU8(mlo, mhi, i);
				var byteVal = lane < 16 ? getU8(alo, ahi, lane) : getU8(blo, bhi, lane - 16);
				setU8(slots, v128Hi, dst, i, byteVal);
			}
		} else if (sub == 261) { // f32x4.relaxed_madd
			var clo = slots[srcC]; var chi = v128Hi[srcC];
			for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(getF32(alo, ahi, i) * getF32(blo, bhi, i) + getF32(clo, chi, i)));
		} else if (sub == 262) { // f32x4.relaxed_nmadd
			var clo = slots[srcC]; var chi = v128Hi[srcC];
			for (i in 0...4) setI32(slots, v128Hi, dst, i, FPHelper.floatToI32(-(getF32(alo, ahi, i) * getF32(blo, bhi, i)) + getF32(clo, chi, i)));
		} else if (sub == 263) { // f64x2.relaxed_madd
			var clo = slots[srcC]; var chi = v128Hi[srcC];
			slots[dst] = f64Bits(getF64(alo, ahi, 0) * getF64(blo, bhi, 0) + getF64(clo, chi, 0));
			v128Hi[dst] = f64Bits(getF64(alo, ahi, 1) * getF64(blo, bhi, 1) + getF64(clo, chi, 1));
		} else if (sub == 264) { // f64x2.relaxed_nmadd
			var clo = slots[srcC]; var chi = v128Hi[srcC];
			slots[dst] = f64Bits(-(getF64(alo, ahi, 0) * getF64(blo, bhi, 0)) + getF64(clo, chi, 0));
			v128Hi[dst] = f64Bits(-(getF64(alo, ahi, 1) * getF64(blo, bhi, 1)) + getF64(clo, chi, 1));
		} else if (sub == 275) { // i32x4.relaxed_dot_i8x16_i7x16_add_s
			var clo = slots[srcC]; var chi = v128Hi[srcC];
			for (i in 0...4) {
				var base = i * 4;
				var sum = getI8(alo, ahi, base) * getI8(blo, bhi, base)
					+ getI8(alo, ahi, base + 1) * getI8(blo, bhi, base + 1)
					+ getI8(alo, ahi, base + 2) * getI8(blo, bhi, base + 2)
					+ getI8(alo, ahi, base + 3) * getI8(blo, bhi, base + 3);
				setI32(slots, v128Hi, dst, i, sum + getI32(clo, chi, i));
			}
		} else {
			throw new WasmError("runtime", "unsupported SIMD ternary op: " + sub);
		}
	}
}
