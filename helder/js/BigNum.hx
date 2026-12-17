package helder.js;

import haxe.Int64;

// Integers of any size: a sign and a magnitude in limbs of 30 bits, the least first, none of them a leading
// zero (0 has none and is not negative). The engine's BigInt arithmetic (BigIntRt keeps the values in heap
// cells), ported from the old runtime's BigInts.hx. Pure: where an operation cannot give a result (a size
// past MAX_BITS, a division by zero, a negative exponent) it returns null, and lastError says what
// ("RangeError" and its message).
class BigNum {
	public final neg:Bool;
	public final mag:Array<Int>;

	public function new(neg:Bool, mag:Array<Int>) {
		while (mag.length > 0 && mag[mag.length - 1] == 0) mag.pop();
		this.mag = mag;
		this.neg = neg && mag.length > 0;
	}

	public static inline var BITS = 30;
	static inline var BASE = 1073741824;
	public static inline var MASK = 1073741823;
	// (V8's: a BigInt of more bits is a RangeError)
	public static inline var MAX_BITS = 1073741824.0;
	static inline var DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz";
	public static final ZERO = new BigNum(false, []);
	public static final ONE = new BigNum(false, [1]);
	// compare with a number that is NaN, or text that is no BigInt
	public static inline var UNORDERED = 2;

	public static var lastError:String = null;

	static function fail(message:String):Null<BigNum> {
		lastError = message;
		return null;
	}

	public inline function isZero():Bool return mag.length == 0;

	// ---- conversions

	// NumberToBigInt: null where the number is not an integer
	public static function ofNumber(n:Float):Null<BigNum> {
		if (!Math.isFinite(n) || Math.ffloor(n) != n) return null;
		var mag = [], a = Math.abs(n);
		while (a > 0) {
			var high = Math.ffloor(a / BASE);
			mag.push(Std.int(a - high * BASE));
			a = high;
		}
		return new BigNum(n < 0, mag);
	}

	public static function ofInt64(v:Int64, signed = true):BigNum {
		var neg = signed && v < 0, a = neg ? -v : v;
		return new BigNum(neg, [a.low & MASK, (a >>> 30).low & MASK, (a >>> 60).low & MASK]);
	}

	// (its low 64 bits, two's complement)
	public static function toInt64(b:BigNum):Int64 {
		var v = Int64.ofInt(0);
		for (i in 0...b.mag.length) if (i < 3) v |= Int64.ofInt(b.mag[i]) << (i * BITS);
		return b.neg ? -v : v;
	}

	// the nearest number to b, or to b * 2^-scale, halves to even
	public static function toFloat(b:BigNum, scale = 0):Float {
		var m = b.mag, cut = bits(m) - 53, v:Float;
		if (cut > 0) {
			var top = shiftDown(m, cut);
			v = plain(top);
			if (bitAt(m, cut - 1) && (top[0] & 1 != 0 || lowBits(m, cut - 1))) v++;
			scale -= cut;
		} else v = plain(m);
		// (2^-1074 and 2^1024 are no factors of their own)
		while (scale != 0 && v != 0 && Math.isFinite(v)) {
			var by = scale > 512 ? 512 : scale < -512 ? -512 : scale;
			v *= Math.pow(2, -by);
			scale -= by;
		}
		return b.neg ? -v : v;
	}

	static function plain(m:Array<Int>):Float {
		var v = 0.0, i = m.length;
		while (i-- > 0) v = v * BASE + m[i];
		return v;
	}

	// StringToBigInt: null where it is none (whitespace around it, a sign or a 0x/0o/0b prefix)
	public static function parse(raw:String):Null<BigNum> {
		var start = 0, end = raw.length;
		while (start < end && Numbers.isSpace(StringTools.fastCodeAt(raw, start))) start++;
		while (end > start && Numbers.isSpace(StringTools.fastCodeAt(raw, end - 1))) end--;
		if (start == end) return ZERO;
		var radix = 10, neg = false, first = StringTools.fastCodeAt(raw, start);
		if (first == "-".code || first == "+".code) {
			neg = first == "-".code;
			start++;
		} else if (first == "0".code && end - start > 1) {
			radix = switch StringTools.fastCodeAt(raw, start + 1) | 32 {
				case "x".code: 16;
				case "o".code: 8;
				case "b".code: 2;
				case _: 10;
			}
			if (radix != 10) start += 2;
		}
		if (start == end) return null;
		// (digits by the group whose power fits a limb)
		var mag = [], group = 0, scale = 1;
		for (i in start...end) {
			var c = StringTools.fastCodeAt(raw, i);
			var d = c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 90 ? c - 55 : c >= 97 && c <= 122 ? c - 87 : 99;
			if (d >= radix) return null;
			group = group * radix + d;
			scale *= radix;
			if (scale > 29826161 || i == end - 1) {
				scaleUp(mag, scale, group);
				group = 0;
				scale = 1;
			}
		}
		return new BigNum(neg, mag);
	}

	// m = m * by + plus, in place
	static function scaleUp(m:Array<Int>, by:Int, plus:Int):Void {
		var carry = Int64.ofInt(plus), k = Int64.ofInt(by);
		for (i in 0...m.length) {
			carry += k * m[i];
			m[i] = carry.low & MASK;
			carry >>= BITS;
		}
		if (carry.low != 0) m.push(carry.low);
	}

	public static function format(b:BigNum, radix:Int):String {
		if (b.mag.length == 0) return "0";
		var scale = radix, digits = 1;
		while (scale <= 29826161) {
			scale *= radix;
			digits++;
		}
		var m = b.mag.copy(), out:Array<String> = [];
		while (m.length > 0) {
			var r = scaleDown(m, scale);
			while (m.length > 0 && m[m.length - 1] == 0) m.pop();
			for (_ in 0...digits) {
				if (r == 0 && m.length == 0) break;
				out.push(DIGITS.charAt(r % radix));
				r = Std.int(r / radix);
			}
		}
		if (b.neg) out.push("-");
		out.reverse();
		return out.join("");
	}

	// m = m / by in place; its remainder
	static function scaleDown(m:Array<Int>, by:Int):Int {
		var rest = Int64.ofInt(0), k = Int64.ofInt(by), i = m.length;
		while (i-- > 0) {
			var v = (rest << BITS) + m[i], q = v / k;
			m[i] = q.low;
			rest = v - q * k;
		}
		return rest.low;
	}

	// ---- magnitudes

	public static function bits(m:Array<Int>):Int {
		if (m.length == 0) return 0;
		var top = m[m.length - 1], n = 0;
		while (top > 0) {
			top >>= 1;
			n++;
		}
		return (m.length - 1) * BITS + n;
	}

	static function bitAt(m:Array<Int>, i:Int):Bool {
		var limb = Std.int(i / BITS);
		return limb < m.length && (m[limb] >> (i % BITS)) & 1 != 0;
	}

	// (whether any of the n lowest bits is set)
	static function lowBits(m:Array<Int>, n:Int):Bool {
		var limbs = Std.int(n / BITS);
		for (i in 0...limbs) if (i < m.length && m[i] != 0) return true;
		return limbs < m.length && m[limbs] & ((1 << (n % BITS)) - 1) != 0;
	}

	static function compareMag(a:Array<Int>, b:Array<Int>):Int {
		if (a.length != b.length) return a.length < b.length ? -1 : 1;
		var i = a.length;
		while (i-- > 0) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
		return 0;
	}

	static function addMag(a:Array<Int>, b:Array<Int>):Array<Int> {
		if (a.length < b.length) return addMag(b, a);
		var out = [], carry = 0;
		for (i in 0...a.length) {
			carry += a[i];
			if (i < b.length) {
				// (two limbs and a carry fit 31 bits unsigned: the top bit is the next carry's)
				var v = carry + b[i];
				out.push(v & MASK);
				carry = v >>> BITS;
			} else {
				out.push(carry & MASK);
				carry >>>= BITS;
			}
		}
		if (carry > 0) out.push(carry);
		return out;
	}

	// (a not less than b)
	static function subMag(a:Array<Int>, b:Array<Int>):Array<Int> {
		var out = [], borrow = 0;
		for (i in 0...a.length) {
			var v = a[i] - borrow - (i < b.length ? b[i] : 0);
			borrow = v < 0 ? 1 : 0;
			out.push(v & MASK);
		}
		return out;
	}

	static function mulMag(a:Array<Int>, b:Array<Int>):Array<Int> {
		var out = [for (_ in 0...a.length + b.length) 0];
		for (i in 0...a.length) {
			var x = Int64.ofInt(a[i]), carry = Int64.ofInt(0);
			if (a[i] == 0) continue;
			for (j in 0...b.length) {
				carry += x * b[j] + out[i + j];
				out[i + j] = carry.low & MASK;
				carry >>= BITS;
			}
			out[i + b.length] = carry.low;
		}
		return out;
	}

	// (Knuth's algorithm D: b not zero)
	static function divMag(a:Array<Int>, b:Array<Int>):{quotient:Array<Int>, rest:Array<Int>} {
		if (compareMag(a, b) < 0) return {quotient: [], rest: a.copy()};
		if (b.length == 1) {
			var q = a.copy();
			return {rest: [scaleDown(q, b[0])], quotient: q};
		}
		var shift = b.length * BITS - bits(b), n = b.length;
		var v = shiftUp(b, shift), u = shiftUp(a, shift);
		while (u.length <= a.length) u.push(0);
		var q = [for (_ in 0...a.length - n + 1) 0];
		var top = Int64.ofInt(v[n - 1]), second = Int64.ofInt(v[n - 2]), j = q.length;
		while (j-- > 0) {
			var head = (Int64.ofInt(u[j + n]) << BITS) + u[j + n - 1];
			var guess = head / top, left = head - guess * top;
			while (guess >= BASE || guess * second > (left << BITS) + u[j + n - 2]) {
				guess--;
				left += top;
				if (left >= BASE) break;
			}
			var borrow = Int64.ofInt(0);
			for (i in 0...n) {
				var t = Int64.ofInt(u[i + j]) - borrow - guess * v[i];
				u[i + j] = t.low & MASK;
				borrow = -(t >> BITS);
			}
			var t = Int64.ofInt(u[j + n]) - borrow;
			u[j + n] = t.low & MASK;
			if (t < 0) {
				guess--;
				var carry = 0;
				for (i in 0...n) {
					var s = u[i + j] + v[i] + carry;
					u[i + j] = s & MASK;
					carry = s >>> BITS;
				}
				u[j + n] = (u[j + n] + carry) & MASK;
			}
			q[j] = guess.low;
		}
		u.resize(n);
		return {quotient: q, rest: shiftDown(u, shift)};
	}

	static function shiftUp(m:Array<Int>, n:Int):Array<Int> {
		var out = [for (_ in 0...Std.int(n / BITS)) 0], by = n % BITS, carry = 0;
		for (x in m) {
			out.push((x << by) & MASK | carry);
			carry = x >> (BITS - by);
		}
		if (carry > 0) out.push(carry);
		return out;
	}

	static function shiftDown(m:Array<Int>, n:Int):Array<Int> {
		var out = [], from = Std.int(n / BITS), by = n % BITS;
		for (i in from...m.length) out.push(m[i] >> by | (i + 1 < m.length ? (m[i + 1] << (BITS - by)) & MASK : 0));
		return out;
	}

	// ---- the operators

	public static function compare(a:BigNum, b:BigNum):Int {
		if (a.neg != b.neg) return a.neg ? -1 : 1;
		return a.neg ? compareMag(b.mag, a.mag) : compareMag(a.mag, b.mag);
	}

	// a compared with a number: -1, 0, 1, or UNORDERED (NaN)
	public static function compareNumber(a:BigNum, n:Float):Int {
		if (n != n) return UNORDERED;
		if (!Math.isFinite(n)) return n > 0 ? -1 : 1;
		var whole = Math.ffloor(n), c = compare(a, ofNumber(whole));
		return c == 0 && whole < n ? -1 : c;
	}

	public static function add(a:BigNum, b:BigNum):BigNum {
		if (a.neg == b.neg) return new BigNum(a.neg, addMag(a.mag, b.mag));
		return compareMag(a.mag, b.mag) >= 0 ? new BigNum(a.neg, subMag(a.mag, b.mag)) : new BigNum(b.neg, subMag(b.mag, a.mag));
	}

	// (copied: a BigNum trims the limbs it is given)
	public static function negate(a:BigNum):BigNum return new BigNum(!a.neg, a.mag.copy());

	public static function sub(a:BigNum, b:BigNum):BigNum return add(a, negate(b));

	static inline function tooBig(bits:Float):Bool return bits > MAX_BITS;

	public static function mul(a:BigNum, b:BigNum):Null<BigNum> {
		if (tooBig(bits(a.mag) + (bits(b.mag) : Float) - 1)) return fail("Maximum BigInt size exceeded");
		return new BigNum(a.neg != b.neg, mulMag(a.mag, b.mag));
	}

	public static function div(a:BigNum, b:BigNum):Null<BigNum> {
		if (b.isZero()) return fail("Division by zero");
		return new BigNum(a.neg != b.neg, divMag(a.mag, b.mag).quotient);
	}

	public static function mod(a:BigNum, b:BigNum):Null<BigNum> {
		if (b.isZero()) return fail("Division by zero");
		return new BigNum(a.neg, divMag(a.mag, b.mag).rest);
	}

	public static function pow(a:BigNum, b:BigNum):Null<BigNum> {
		if (b.neg) return fail("Exponent must be non-negative");
		if (b.mag.length == 0) return ONE;
		var odd = b.mag[0] & 1 != 0;
		if (a.mag.length == 0 || a.mag.length == 1 && a.mag[0] == 1) return a.neg && !odd ? ONE : a;
		if (tooBig((bits(a.mag) - 1) * toFloat(b))) return fail("Maximum BigInt size exceeded");
		var out = ONE, n = b.mag[0], base = a;
		while (true) {
			if (n & 1 != 0) out = mul(out, base);
			n >>= 1;
			if (n == 0) return out;
			base = mul(base, base);
		}
	}

	// a << b (b negative: a >> -b, towards negative infinity); left false: a >> b
	public static function shift(a:BigNum, b:BigNum, left:Bool):Null<BigNum> {
		if (a.mag.length == 0 || b.mag.length == 0) return a;
		if (left != b.neg) {
			if (b.mag.length > 1 || tooBig(bits(a.mag) + toFloat(b.neg ? negate(b) : b))) return fail("Maximum BigInt size exceeded");
			return new BigNum(a.neg, shiftUp(a.mag, b.mag[0]));
		}
		if (b.mag.length > 1 || b.mag[0] >= bits(a.mag)) return a.neg ? new BigNum(true, [1]) : ZERO;
		var down = shiftDown(a.mag, b.mag[0]);
		return new BigNum(a.neg, a.neg && lowBits(a.mag, b.mag[0]) ? addMag(down, [1]) : down);
	}

	// (two's complement, n limbs)
	static function complement(b:BigNum, n:Int):Array<Int> {
		var out = [], carry = 1;
		for (i in 0...n) {
			var x = i < b.mag.length ? b.mag[i] : 0;
			if (b.neg) {
				x = (~x & MASK) + carry;
				carry = x >>> BITS;
				x &= MASK;
			}
			out.push(x);
		}
		return out;
	}

	public static inline var AND = 0;
	public static inline var OR = 1;
	public static inline var XOR = 2;

	public static function bitwise(a:BigNum, b:BigNum, op:Int):BigNum {
		var n = (a.mag.length > b.mag.length ? a.mag.length : b.mag.length) + 1;
		var x = complement(a, n), y = complement(b, n);
		var out = [for (i in 0...n) (op == AND ? x[i] & y[i] : op == OR ? x[i] | y[i] : x[i] ^ y[i]) & MASK];
		var neg = out[n - 1] >> (BITS - 1) != 0;
		return new BigNum(neg, neg ? complement(new BigNum(true, out), n) : out);
	}

	public static function not(a:BigNum):BigNum return sub(negate(a), ONE);

	public static function asUintN(n:Float, v:BigNum):Null<BigNum> {
		if (n == 0) return ZERO;
		if (!v.neg && bits(v.mag) <= n) return v;
		if (tooBig(n)) return fail("Maximum BigInt size exceeded");
		var limbs = Math.ceil(n / BITS), m = complement(v, limbs), extra = Std.int(limbs * BITS - n);
		m[limbs - 1] &= MASK >> extra;
		return new BigNum(false, m);
	}

	public static function asIntN(n:Float, v:BigNum):Null<BigNum> {
		if (n == 0) return ZERO;
		if (bits(v.mag) < n) return v;
		var u = asUintN(n, v);
		if (u == null) return null;
		return bits(u.mag) < n ? u : sub(u, new BigNum(false, shiftUp([1], Std.int(n))));
	}
}
