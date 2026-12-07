package helder.js;

import haxe.Int64;
import helder.js.Values;
import helder.js.Lib.*;

// A BigInt: its sign and its magnitude, limbs of 30 bits, the least first,
// none of them a leading zero (0n has none and is not negative).
class JsBigInt {
	public final neg:Bool;
	public final mag:Array<Int>;

	public function new(neg:Bool, mag:Array<Int>) {
		while (mag.length > 0 && mag[mag.length - 1] == 0) mag.pop();
		this.mag = mag;
		this.neg = neg && mag.length > 0;
	}

	public function toString():String return BigInts.format(this, 10);
}

// BigInt: integers of any size, their operators (Operators calls them),
// BigInt(), asIntN/asUintN and the prototype's methods.
@:access(helder.js.Builtins)
class BigInts {
	public static var Proto:JsObject;
	static inline var BITS = 30;
	static inline var BASE = 1073741824;
	static inline var MASK = 1073741823;
	// (V8's: a BigInt of more bits is a RangeError)
	static inline var MAX_BITS = 1073741824.0;
	static inline var DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz";
	static final zero = new JsBigInt(false, []);
	static final one = new JsBigInt(false, [1]);

	public static function setup():Void {
		Proto = new JsObject(Builtins.ObjectProto);
		Seed.bigIntProto = Proto;
		Seed.bigIntCheck = is;
		Seed.bigIntEq = (a, b) -> is(a) && is(b) && compare(a, b) == 0;
		Seed.bigIntLoose = (a, b) -> is(a) ? order(a, b) == 0 : order(b, a) == 0;
		Seed.bigIntTruth = v -> (v : JsBigInt).mag.length > 0;
		Seed.bigIntAdd = (a, b) -> is(a) && is(b) ? add(a, b) : mixed();
		Seed.bigIntOrder = (a, b) -> is(a) ? order(a, b) : flip(order(b, a));
		Seed.bigIntNumber = v -> toFloat(v);
		var c = Builtins.constructor("BigInt", 1, Proto, (_, a, nt) -> {
			if (nt != undef()) error("TypeError", "BigInt is not a constructor");
			var v = toPrimitive(arg(a, 0), "number");
			return isNumber(v) ? ofNumber(v) : toBigInt(v);
		});
		Builtins.fixed(c, "asIntN", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var bits = Buffers.toIndex(a0), v = toBigInt(a1);
			return asIntN(bits, v);
		});
		Builtins.fixed(c, "asUintN", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var bits = Buffers.toIndex(a0), v = toBigInt(a1);
			return asUintN(bits, v);
		});
		Builtins.fixed(Proto, "toString", 0, (t, a0:Dynamic, _, _) -> {
			var b = self(t, "toString"), radix = same(a0, undef()) ? 10 : toIntegerOrInfinity(a0);
			if (radix < 2 || radix > 36) error("RangeError", "toString() radix argument must be between 2 and 36");
			return format(b, Std.int(radix));
		});
		Builtins.fixed(Proto, "valueOf", 0, (t, _, _, _) -> self(t, "valueOf"));
		Builtins.fixed(Proto, "toLocaleString", 0, (t, _, _, _) -> format(self(t, "toLocaleString"), 10));
		Proto.setOwn(Symbols.toStringTag, "BigInt", Attr.HIDDEN | Attr.READONLY);
	}

	public static function is(v:Dynamic):Bool return Std.isOfType(v, JsBigInt);

	static function mixed():Dynamic return error("TypeError", "Cannot mix BigInt and other types, use explicit conversions");

	// (a method's this: a BigInt, or its wrapper)
	static function self(t:Dynamic, method:String):JsBigInt {
		if (isObject(t) && (t : JsObject).hasOwn(Objects.PRIMITIVE)) t = (t : JsObject).getOwn(Objects.PRIMITIVE);
		return is(t) ? t : error("TypeError", "BigInt.prototype." + method + " requires that 'this' be a BigInt");
	}

	// ---- conversions

	// ToBigInt
	public static function toBigInt(v:Dynamic):JsBigInt {
		v = toPrimitive(v, "number");
		if (is(v)) return v;
		if (Std.isOfType(v, Bool)) return v ? one : zero;
		if (Std.isOfType(v, String)) return parse(v) ?? error("SyntaxError", "Cannot convert " + v + " to a BigInt");
		return error("TypeError", "Cannot convert " + (Std.isOfType(v, Symbols.JsSymbol) ? "a Symbol value" : Seed.text(v)) + " to a BigInt");
	}

	public static function ofNumber(n:Float):JsBigInt {
		if (!Math.isFinite(n) || Math.ffloor(n) != n)
			error("RangeError", "The number " + Seed.numberText(n) + " cannot be converted to a BigInt because it is not an integer");
		var mag = [], a = Math.abs(n);
		while (a > 0) {
			var high = Math.ffloor(a / BASE);
			mag.push(Std.int(a - high * BASE));
			a = high;
		}
		return new JsBigInt(n < 0, mag);
	}

	public static function ofInt64(v:Int64, signed = true):JsBigInt {
		var neg = signed && v < 0, a = neg ? -v : v;
		return new JsBigInt(neg, [a.low & MASK, (a >>> 30).low & MASK, (a >>> 60).low & MASK]);
	}

	// (its low 64 bits, two's complement)
	public static function toInt64(b:JsBigInt):Int64 {
		var v = Int64.ofInt(0);
		for (i in 0...b.mag.length) if (i < 3) v |= Int64.ofInt(b.mag[i]) << (i * BITS);
		return b.neg ? -v : v;
	}

	// the nearest number, halves to even
	public static function toFloat(b:JsBigInt):Float {
		var size = bits(b.mag), drop = size - 64;
		if (size > 1024) return b.neg ? Math.NEGATIVE_INFINITY : Math.POSITIVE_INFINITY;
		var m = b.mag;
		if (drop > 0) {
			// (64 bits, the last one set where any dropped one is: rounded once, below)
			m = shiftDown(b.mag, drop);
			if (lowBits(b.mag, drop)) m[0] |= 1;
		} else drop = 0;
		// (the top 53 bits exact, then what is below them)
		var cut = bits(m) - 53, v = 0.0;
		if (cut > 0) {
			var top = shiftDown(m, cut), half = bitAt(m, cut - 1), rest = lowBits(m, cut - 1);
			v = plain(top);
			if (half && (rest || top[0] & 1 != 0)) v++;
			drop += cut;
		} else v = plain(m);
		while (drop > 0) {
			var step = drop > 512 ? 512 : drop;
			v *= Math.pow(2, step);
			drop -= step;
		}
		return b.neg ? -v : v;
	}

	static function plain(m:Array<Int>):Float {
		var v = 0.0, i = m.length;
		while (i-- > 0) v = v * BASE + m[i];
		return v;
	}

	// StringToBigInt: null where it is none
	public static function parse(raw:String):Null<JsBigInt> {
		var start = 0, end = raw.length;
		while (start < end && Seed.whitespace(StringTools.fastCodeAt(raw, start))) start++;
		while (end > start && Seed.whitespace(StringTools.fastCodeAt(raw, end - 1))) end--;
		if (start == end) return zero;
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
		return new JsBigInt(neg, mag);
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

	public static function format(b:JsBigInt, radix:Int):String {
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

	static function bits(m:Array<Int>):Int {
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

	public static function compare(a:JsBigInt, b:JsBigInt):Int {
		if (a.neg != b.neg) return a.neg ? -1 : 1;
		return a.neg ? compareMag(b.mag, a.mag) : compareMag(a.mag, b.mag);
	}

	static inline var UNORDERED = 2;

	static function flip(order:Int):Int return order == UNORDERED ? order : -order;

	// a BigInt compared with another primitive: -1, 0, 1, or UNORDERED (NaN, text that is no BigInt)
	static function order(a:JsBigInt, v:Dynamic):Int {
		if (is(v)) return compare(a, v);
		if (Std.isOfType(v, String)) {
			var b = parse(v);
			return b == null ? UNORDERED : compare(a, b);
		}
		var n = Seed.numeric(v);
		if (Math.isNaN(n)) return UNORDERED;
		if (!Math.isFinite(n)) return n > 0 ? -1 : 1;
		var whole = Math.ffloor(n), c = compare(a, ofNumber(whole));
		return c == 0 && whole < n ? -1 : c;
	}

	public static function add(a:JsBigInt, b:JsBigInt):JsBigInt {
		if (a.neg == b.neg) return new JsBigInt(a.neg, addMag(a.mag, b.mag));
		return compareMag(a.mag, b.mag) >= 0 ? new JsBigInt(a.neg, subMag(a.mag, b.mag)) : new JsBigInt(b.neg, subMag(b.mag, a.mag));
	}

	// (copied: a JsBigInt trims the limbs it is given)
	public static function negate(a:JsBigInt):JsBigInt return new JsBigInt(!a.neg, a.mag.copy());

	public static function sub(a:JsBigInt, b:JsBigInt):JsBigInt return add(a, negate(b));

	public static function mul(a:JsBigInt, b:JsBigInt):JsBigInt {
		sized(bits(a.mag) + (bits(b.mag) : Float) - 1);
		return new JsBigInt(a.neg != b.neg, mulMag(a.mag, b.mag));
	}

	static function sized(bits:Float):Void if (bits > MAX_BITS) error("RangeError", "Maximum BigInt size exceeded");

	static function nonZero(b:JsBigInt):Void if (b.mag.length == 0) error("RangeError", "Division by zero");

	public static function div(a:JsBigInt, b:JsBigInt):JsBigInt {
		nonZero(b);
		return new JsBigInt(a.neg != b.neg, divMag(a.mag, b.mag).quotient);
	}

	public static function mod(a:JsBigInt, b:JsBigInt):JsBigInt {
		nonZero(b);
		return new JsBigInt(a.neg, divMag(a.mag, b.mag).rest);
	}

	public static function pow(a:JsBigInt, b:JsBigInt):JsBigInt {
		if (b.neg) error("RangeError", "Exponent must be non-negative");
		if (b.mag.length == 0) return one;
		var odd = b.mag[0] & 1 != 0;
		if (a.mag.length == 0 || a.mag.length == 1 && a.mag[0] == 1) return a.neg && !odd ? one : a;
		sized((bits(a.mag) - 1) * toFloat(b));
		var out = one, n = b.mag[0], base = a;
		while (true) {
			if (n & 1 != 0) out = mul(out, base);
			n >>= 1;
			if (n == 0) return out;
			base = mul(base, base);
		}
	}

	// a << b (b negative: a >> -b, towards negative infinity)
	public static function shift(a:JsBigInt, b:JsBigInt, left:Bool):JsBigInt {
		if (a.mag.length == 0 || b.mag.length == 0) return a;
		if (left != b.neg) {
			sized(bits(a.mag) + toFloat(b.neg ? negate(b) : b));
			return new JsBigInt(a.neg, shiftUp(a.mag, b.mag[0]));
		}
		if (b.mag.length > 1 || b.mag[0] >= bits(a.mag)) return a.neg ? new JsBigInt(true, [1]) : zero;
		var down = shiftDown(a.mag, b.mag[0]);
		return new JsBigInt(a.neg, a.neg && lowBits(a.mag, b.mag[0]) ? addMag(down, [1]) : down);
	}

	// (two's complement, n limbs)
	static function complement(b:JsBigInt, n:Int):Array<Int> {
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

	public static function bitwise(a:JsBigInt, b:JsBigInt, op:(Int, Int) -> Int):JsBigInt {
		var n = (a.mag.length > b.mag.length ? a.mag.length : b.mag.length) + 1;
		var x = complement(a, n), y = complement(b, n);
		var out = [for (i in 0...n) op(x[i], y[i]) & MASK], neg = out[n - 1] >> (BITS - 1) != 0;
		return new JsBigInt(neg, neg ? complement(new JsBigInt(true, out), n) : out);
	}

	public static function not(a:JsBigInt):JsBigInt return sub(negate(a), one);

	public static function inc(a:JsBigInt, by:Int):JsBigInt return by > 0 ? add(a, one) : sub(a, one);

	static function asUintN(n:Float, v:JsBigInt):JsBigInt {
		if (n == 0) return zero;
		if (!v.neg && bits(v.mag) <= n) return v;
		sized(n);
		var limbs = Math.ceil(n / BITS), m = complement(v, limbs), extra = Std.int(limbs * BITS - n);
		m[limbs - 1] &= MASK >> extra;
		return new JsBigInt(false, m);
	}

	static function asIntN(n:Float, v:JsBigInt):JsBigInt {
		if (n == 0) return zero;
		if (bits(v.mag) < n) return v;
		var u = asUintN(n, v);
		return bits(u.mag) < n ? u : sub(u, new JsBigInt(false, shiftUp([1], Std.int(n))));
	}
}
