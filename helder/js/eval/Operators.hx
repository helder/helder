package helder.js.eval;

import helder.js.BigInts;

// The arithmetic and bitwise operators on operands that are not both
// numbers already: each made a number or a BigInt (ToNumeric), the left
// one first, then the operation of their type. The interpreter's and the
// JIT's slow paths; what they do with two numbers is their own.
class Operators {
	public static function toNumeric(v:Dynamic):Dynamic {
		if (Std.isOfType(v, Float)) return v;
		if (Lib.isObject(v)) v = Lib.toPrimitive(v, "number");
		return BigInts.is(v) ? v : (Seed.numeric(v) : Dynamic);
	}

	public static function binary(op:Int, a:Dynamic, b:Dynamic):Dynamic {
		if (op == Op.add) return Seed.add(a, b);
		a = toNumeric(a);
		b = toNumeric(b);
		if (BigInts.is(a) && BigInts.is(b)) return big(op, a, b);
		if (BigInts.is(a) || BigInts.is(b)) return Lib.error("TypeError", "Cannot mix BigInt and other types, use explicit conversions");
		return number(op, a, b);
	}

	public static function number(op:Int, a:Float, b:Float):Float return switch op {
		case Op.sub: a - b;
		case Op.mul: a * b;
		case Op.div: a / b;
		case Op.mod: Seed.modulo(a, b);
		case Op.pow: Seed.power(a, b);
		case Op.and: Seed.numberInt32(a) & Seed.numberInt32(b);
		case Op.or: Seed.numberInt32(a) | Seed.numberInt32(b);
		case Op.xor: Seed.numberInt32(a) ^ Seed.numberInt32(b);
		case Op.shl: Seed.numberInt32(a) << (Seed.numberInt32(b) & 31);
		case Op.sar: Seed.numberInt32(a) >> (Seed.numberInt32(b) & 31);
		case _: Seed.libUnsigned(Seed.numberInt32(a) >>> (Seed.numberInt32(b) & 31));
	}

	static function big(op:Int, a:JsBigInt, b:JsBigInt):Dynamic return switch op {
		case Op.sub: BigInts.sub(a, b);
		case Op.mul: BigInts.mul(a, b);
		case Op.div: BigInts.div(a, b);
		case Op.mod: BigInts.mod(a, b);
		case Op.pow: BigInts.pow(a, b);
		case Op.and: BigInts.bitwise(a, b, (x, y) -> x & y);
		case Op.or: BigInts.bitwise(a, b, (x, y) -> x | y);
		case Op.xor: BigInts.bitwise(a, b, (x, y) -> x ^ y);
		case Op.shl: BigInts.shift(a, b, true);
		case Op.sar: BigInts.shift(a, b, false);
		case _: Lib.error("TypeError", "BigInts have no unsigned right shift, use >> instead");
	}

	// (neg, plus, not, inc, dec)
	public static function unary(op:Int, v:Dynamic):Dynamic {
		if (op == Op.plus) return Seed.numeric(v);
		v = toNumeric(v);
		if (BigInts.is(v)) return switch op {
			case Op.neg: BigInts.negate(v);
			case Op.not: BigInts.not(v);
			case _: BigInts.inc(v, op == Op.inc ? 1 : -1);
		}
		var n:Float = v;
		return switch op {
			case Op.neg: -n;
			case Op.not: (~Seed.numberInt32(n) : Float);
			case Op.inc: n + 1;
			case _: n - 1;
		}
	}
}
