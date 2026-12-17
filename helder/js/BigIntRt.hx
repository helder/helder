package helder.js;

import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import helder.js.Val.Heap;
import helder.js.Ir;

// BigInt on the engine (ECMA-262 6.1.6.2, 21.2): a value is a T_SPEC pointer to a GC_BIGINT cell (Val:
// a sign and 30-bit limbs), its arithmetic BigNum's. The operators come here from Rt's numeric slow paths
// once both operands are BigInts; a BigInt mixed with a Number is a TypeError there.
class BigIntRt {
	public static inline var B_BIGINT_CTOR     = 320;
	public static inline var B_BIGINT_AS_INTN  = 321;
	public static inline var B_BIGINT_AS_UINTN = 322;
	public static inline var B_BIGINT_TOSTR    = 323;
	public static inline var B_BIGINT_VALUEOF  = 324;
	public static inline var B_BIGINT_TOLOCALE = 325;

	public static var bigIntProto:I64 = (0 : I64);

	public static function init() {
		bigIntProto = Val.ofObj(Heap.newObj(Rt.objProto));
		var ctor = Rt.nativeFn("BigInt", B_BIGINT_CTOR, 1);
		Rt.defineCtorProto(ctor, bigIntProto);
		Rt.defBuiltin(ctor, Heap.internHx("asIntN"), Rt.nativeFn("asIntN", B_BIGINT_AS_INTN, 2));
		Rt.defBuiltin(ctor, Heap.internHx("asUintN"), Rt.nativeFn("asUintN", B_BIGINT_AS_UINTN, 2));
		Rt.defBuiltin(bigIntProto, Heap.internHx("toString"), Rt.nativeFn("toString", B_BIGINT_TOSTR, 0));
		Rt.defBuiltin(bigIntProto, Heap.internHx("valueOf"), Rt.nativeFn("valueOf", B_BIGINT_VALUEOF, 0));
		Rt.defBuiltin(bigIntProto, Heap.internHx("toLocaleString"), Rt.nativeFn("toLocaleString", B_BIGINT_TOLOCALE, 0));
		Rt.defToStringTag(bigIntProto, "BigInt");
		Heap.markProto(bigIntProto);
		Ir.setGlobal("BigInt", ctor);
	}

	public static function traceRoots(markVal:I64->Void) markVal(bigIntProto);

	public static inline function make(n:BigNum):I64 return Val.ofSym(Heap.newBigInt(n));

	public static inline function num(v:I64):BigNum return Heap.bigIntOf(Val.asPtr(v));

	public static inline function isZero(v:I64):Bool return Mem.getI32(Val.asPtr(v), Val.BIG_COUNT) == 0;

	// (a RangeError for what BigNum could not compute)
	static function check(n:Null<BigNum>):I64 {
		if (n == null) return Rt.throwError("RangeError", BigNum.lastError);
		return make(n);
	}

	// two BigInts with the same value (their cells compared, nothing made)
	public static function equals(a:I64, b:I64):Bool {
		var pa = Val.asPtr(a), pb = Val.asPtr(b);
		var n = Mem.getI32(pa, Val.BIG_COUNT);
		if (n != Mem.getI32(pb, Val.BIG_COUNT) || Mem.getI32(pa, Val.BIG_NEG) != Mem.getI32(pb, Val.BIG_NEG)) return false;
		for (i in 0...n) if (Mem.getI32(pa, Val.BIG_LIMBS + i * 4) != Mem.getI32(pb, Val.BIG_LIMBS + i * 4)) return false;
		return true;
	}

	public static function toStrPtr(v:I64, radix:Int = 10):Ptr return Heap.fromHx(BigNum.format(num(v), radix));

	// ---- operators (both operands BigInts; op an IrOp)

	public static function binary(op:Int, a:I64, b:I64):I64 {
		var x = num(a), y = num(b);
		return switch op {
			case IrOp.ADD: make(BigNum.add(x, y));
			case IrOp.SUB: make(BigNum.sub(x, y));
			case IrOp.MUL: check(BigNum.mul(x, y));
			case IrOp.DIV: check(BigNum.div(x, y));
			case IrOp.MOD: check(BigNum.mod(x, y));
			case IrOp.POW: check(BigNum.pow(x, y));
			case IrOp.BAND: make(BigNum.bitwise(x, y, BigNum.AND));
			case IrOp.BOR: make(BigNum.bitwise(x, y, BigNum.OR));
			case IrOp.BXOR: make(BigNum.bitwise(x, y, BigNum.XOR));
			case IrOp.SHL: check(BigNum.shift(x, y, true));
			case IrOp.SAR: check(BigNum.shift(x, y, false));
			case IrOp.SHR: Rt.throwError("TypeError", "BigInts have no unsigned right shift, use >> instead");
			case _: Rt.throwError("TypeError", "Cannot apply this operator to a BigInt");
		}
	}

	// -a, ~a, a + 1, a - 1
	public static function unary(op:Int, a:I64):I64 {
		var x = num(a);
		return switch op {
			case IrOp.NEG: make(BigNum.negate(x));
			case IrOp.BNOT: make(BigNum.not(x));
			case IrOp.INC: make(BigNum.add(x, BigNum.ONE));
			case IrOp.DEC: make(BigNum.sub(x, BigNum.ONE));
			case _: a;
		}
	}

	// a BigInt compared with a primitive (a BigInt, a number or a string): -1, 0, 1, or BigNum.UNORDERED
	public static function compare(a:I64, other:I64):Int {
		var x = num(a);
		if (Val.isBigInt(other)) return BigNum.compare(x, num(other));
		if (Val.isStr(other)) {
			var y = BigNum.parse(Heap.toHx(Val.asPtr(other)));
			return y == null ? BigNum.UNORDERED : BigNum.compare(x, y);
		}
		return BigNum.compareNumber(x, Val.toNumFast(other));
	}

	// ---- conversions

	// ToBigInt (7.1.13)
	public static function toBigInt(v:I64):I64 {
		var p = Rt.toPrimitive(v, false);
		if (p == Val.EXC() || Rt.hasExc) return Val.EXC();
		if (Val.isBigInt(p)) return p;
		if (p == Val.TRUE()) return make(BigNum.ONE);
		if (p == Val.FALSE()) return make(BigNum.ZERO);
		if (Val.isStr(p)) {
			var s = Heap.toHx(Val.asPtr(p));
			var n = BigNum.parse(s);
			return n == null ? Rt.throwError("SyntaxError", "Cannot convert " + s + " to a BigInt") : make(n);
		}
		if (Val.isSym(p)) return Rt.throwError("TypeError", "Cannot convert a Symbol value to a BigInt");
		return Rt.throwError("TypeError", "Cannot convert " + Heap.toHx(Rt.toStrPtr(p)) + " to a BigInt");
	}

	// NumberToBigInt (21.2.1.1.1)
	public static function ofNumber(f:Float):I64 {
		var n = BigNum.ofNumber(f);
		if (n == null) return Rt.throwError("RangeError", "The number " + Heap.toHx(Rt.toStrPtr(Val.ofNum(f))) + " cannot be converted to a BigInt because it is not an integer");
		return make(n);
	}

	public static inline function toNumber(v:I64):Float return BigNum.toFloat(num(v));

	// thisBigIntValue: a BigInt (wrapper objects are to come)
	static function thisValue(self:I64, method:String):I64 {
		if (Val.isBigInt(self)) return self;
		return Rt.throwError("TypeError", "BigInt.prototype." + method + " requires that 'this' be a BigInt");
	}

	// ToIndex (7.1.22)
	static function toIndex(v:I64):Float {
		var n = ArrayRt.toIntegerOrInfinity(v);
		if (Rt.hasExc) return -1;
		if (n < 0 || n > 9007199254740991.0) {
			Rt.throwError("RangeError", "Invalid value: not (convertible to) a safe integer");
			return -1;
		}
		return n;
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		switch bid {
			case B_BIGINT_CTOR:
				// (not with new: a constructor all the same, as test262 asks of it)
				if (Rt.isCtorCall) return Rt.throwError("TypeError", "BigInt is not a constructor");
				var p = Rt.toPrimitive(argAt(0), false);
				if (p == Val.EXC() || Rt.hasExc) return Val.EXC();
				return Val.isNum(p) ? ofNumber(Val.toNumFast(p)) : toBigInt(p);
			case B_BIGINT_AS_INTN | B_BIGINT_AS_UINTN:
				var bits = toIndex(argAt(0));
				if (Rt.hasExc) return Val.EXC();
				var v = toBigInt(argAt(1));
				if (v == Val.EXC() || Rt.hasExc) return Val.EXC();
				return check(bid == B_BIGINT_AS_INTN ? BigNum.asIntN(bits, num(v)) : BigNum.asUintN(bits, num(v)));
			case B_BIGINT_TOSTR | B_BIGINT_TOLOCALE:
				var v = thisValue(self, bid == B_BIGINT_TOSTR ? "toString" : "toLocaleString");
				if (v == Val.EXC()) return v;
				var radix = 10.0;
				if (bid == B_BIGINT_TOSTR && argAt(0) != Val.UNDEF()) {
					radix = ArrayRt.toIntegerOrInfinity(argAt(0));
					if (Rt.hasExc) return Val.EXC();
					if (radix < 2 || radix > 36) return Rt.throwError("RangeError", "toString() radix must be between 2 and 36");
				}
				return Val.ofStr(toStrPtr(v, Std.int(radix)));
			case B_BIGINT_VALUEOF:
				return thisValue(self, "valueOf");
			case _:
				return Rt.throwError("Error", "unknown builtin " + bid);
		}
	}
}
