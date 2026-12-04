package helder.js;

import haxe.Int64;
import helder.js.Values;
import helder.js.Lib.*;

class JsBigInt extends JsObject {
	public var value:Int64;

	public function new(value:Int64) {
		super(BigInts.Proto);
		this.value = value;
	}

	override public function tag():String return "BigInt";

	public function toString():String return BigInts.format(value, 10);
}

// BigInt: 64-bit signed integer values, BigInt(), asIntN/asUintN and prototype methods.
@:access(helder.js.Builtins)
class BigInts {
	public static var Proto:JsObject;
	static inline var DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz";

	public static function setup():Void {
		Proto = new JsObject(Builtins.ObjectProto);
		var c = Builtins.constructor("BigInt", 1, Proto, (_, a, nt) -> {
			if (nt != undef()) error("TypeError", "BigInt is not a constructor");
			return new JsBigInt(toBigInt(arg(a, 0), true));
		});
		Builtins.fixed(c, "asIntN", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var bits = toBits(a0);
			var v = toBigInt(a1, false);
			if (bits == 0) return new JsBigInt(Int64.ofInt(0));
			if (bits >= 64) return new JsBigInt(v);
			var shift = 64 - bits;
			return new JsBigInt((v << shift) >> shift);
		});
		Builtins.fixed(c, "asUintN", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var bits = toBits(a0);
			var v = toBigInt(a1, false);
			if (bits == 0) return new JsBigInt(Int64.ofInt(0));
			if (bits >= 64) return new JsBigInt(v);
			var shift = 64 - bits;
			return new JsBigInt(Int64.ushr(v << shift, shift));
		});
		Builtins.fixed(Proto, "toString", 0, (t, a0:Dynamic, _, _) -> {
			var b = thisBigInt(t, "toString");
			var radix = 10;
			if (!same(a0, undef())) {
				var r = toIntegerOrInfinity(a0);
				if (r < 2 || r > 36) error("RangeError", "toString() radix argument must be between 2 and 36");
				radix = Std.int(r);
			}
			return format(b.value, radix);
		});
		Builtins.fixed(Proto, "valueOf", 0, (t, _, _, _) -> thisBigInt(t, "valueOf"));
		Builtins.fixed(Proto, "toLocaleString", 0, (t, _, _, _) -> format(thisBigInt(t, "toLocaleString").value, 10));
		Proto.setOwn(Symbols.toStringTag, "BigInt", Attr.HIDDEN | Attr.READONLY);

		Seed.bigIntCheck = v -> Std.isOfType(v, JsBigInt);
		Seed.bigIntEq = (a, b) -> Std.isOfType(a, JsBigInt) && Std.isOfType(b, JsBigInt) && (a : JsBigInt).value == (b : JsBigInt).value;
		Seed.bigIntTruth = v -> (v : JsBigInt).value != 0;
	}

	static function thisBigInt(t:Dynamic, method:String):JsBigInt {
		if (Std.isOfType(t, JsBigInt)) return t;
		return error("TypeError", 'BigInt.prototype.$method requires that \'this\' be a BigInt');
	}

	static function toBits(v:Dynamic):Int {
		if (same(v, undef())) return 0;
		var n = toIntegerOrInfinity(v);
		if (n < 0 || n > 9007199254740991.0) error("RangeError", "Invalid bits");
		return n >= 64 ? 64 : Std.int(n);
	}

	public static function toBigInt(v:Dynamic, allowNumber:Bool):Int64 {
		if (Std.isOfType(v, JsBigInt)) return (v : JsBigInt).value;
		if (isObject(v)) {
			v = toPrimitive(v, "number");
			if (Std.isOfType(v, JsBigInt)) return (v : JsBigInt).value;
		}
		if (same(v, undef()) || v == null) {
			error("TypeError", "Cannot convert " + Seed.text(v) + " to a BigInt");
			return Int64.ofInt(0);
		}
		if (Std.isOfType(v, Symbols.JsSymbol)) {
			error("TypeError", "Cannot convert a Symbol value to a BigInt");
			return Int64.ofInt(0);
		}
		if (Std.isOfType(v, Bool)) return (v : Bool) ? Int64.ofInt(1) : Int64.ofInt(0);
		if (isNumber(v)) {
			if (!allowNumber) {
				error("TypeError", "Cannot convert " + Seed.text(v) + " to a BigInt");
				return Int64.ofInt(0);
			}
			var n:Float = v;
			if (!Math.isFinite(n) || Math.ffloor(n) != n) {
				error("RangeError", "The number " + Seed.numberText(n) + " cannot be converted to a BigInt because it is not an integer");
				return Int64.ofInt(0);
			}
			if (n == 0) return Int64.ofInt(0);
			return Int64.fromFloat(n);
		}
		if (Std.isOfType(v, String)) return parseString(v);
		error("TypeError", "Cannot convert " + Seed.text(v) + " to a BigInt");
		return Int64.ofInt(0);
	}

	public static function parseString(raw:String):Int64 {
		var start = 0;
		var end = raw.length;
		while (start < end && Seed.whitespace(raw.charCodeAt(start))) start++;
		while (end > start && Seed.whitespace(raw.charCodeAt(end - 1))) end--;
		if (start == end) return Int64.ofInt(0);

		var neg = false;
		var signed = false;
		var first = raw.charCodeAt(start);
		if (first == 45) { // '-'
			neg = true;
			signed = true;
			start++;
		} else if (first == 43) { // '+'
			signed = true;
			start++;
		}
		if (start == end) {
			error("SyntaxError", "Cannot convert " + raw + " to a BigInt");
			return Int64.ofInt(0);
		}

		var radix = 10;
		if (!signed && end - start >= 2 && raw.charCodeAt(start) == 48) {
			var p = raw.charCodeAt(start + 1) | 32;
			if (p == 120) { // 'x'
				radix = 16;
				start += 2;
			} else if (p == 111) { // 'o'
				radix = 8;
				start += 2;
			} else if (p == 98) { // 'b'
				radix = 2;
				start += 2;
			}
		}
		if (start == end) {
			error("SyntaxError", "Cannot convert " + raw + " to a BigInt");
			return Int64.ofInt(0);
		}

		var base = Int64.ofInt(radix);
		var acc = Int64.ofInt(0);
		for (i in start...end) {
			var c = raw.charCodeAt(i);
			var d = c >= 48 && c <= 57 ? c - 48
				: c >= 65 && c <= 90 ? c - 55
				: c >= 97 && c <= 122 ? c - 87
				: -1;
			if (d < 0 || d >= radix) {
				error("SyntaxError", "Cannot convert " + raw + " to a BigInt");
				return Int64.ofInt(0);
			}
			acc = acc * base + Int64.ofInt(d);
		}
		return neg ? -acc : acc;
	}

	public static function format(v:Int64, radix:Int):String {
		if (radix == 10) return Int64.toStr(v);
		if (v == 0) return "0";
		var base = Int64.ofInt(radix);
		var neg = v < 0;
		var chars:Array<String> = [];
		var cur = v;
		if (neg) {
			// Handle Int64.MIN_VALUE safely with one signed divMod step before negating
			var dm = Int64.divMod(cur, base);
			chars.push(DIGITS.charAt(-Int64.toInt(dm.modulus)));
			cur = -dm.quotient;
		}
		while (cur > 0) {
			var dm = Int64.divMod(cur, base);
			chars.push(DIGITS.charAt(Int64.toInt(dm.modulus)));
			cur = dm.quotient;
		}
		if (neg) chars.push("-");
		chars.reverse();
		return chars.join("");
	}
}
