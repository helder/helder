package helder.core.url;

using StringTools;

// The URL Standard's hosts (3): the host parser (an IPv6 address in
// brackets, an opaque host for a scheme that is not special, else a
// domain: percent-decoded, to ASCII, an IPv4 address when its last label
// is a number) and the serializers. Domain to ASCII is UTS #46's
// processing without its mapping table: lowercased, the ideographic full
// stops a dot, non-ASCII labels Punycode, xn-- labels checked.
class Hosts {
	// a host's serialization (null: failure); opaque: a URL whose scheme is not special
	public static function parse(input:String, opaque:Bool):Null<String> {
		if (input.startsWith("[")) {
			if (!input.endsWith("]")) return null;
			var a = ipv6(input.substring(1, input.length - 1));
			return a == null ? null : "[" + ipv6Text(a) + "]";
		}
		if (opaque) {
			for (c in Encode.codePoints(input)) if (forbiddenHost(c)) return null;
			return Encode.utf8(input, Encode.C0);
		}
		var ascii = toAscii(Encode.decode(input));
		if (ascii == null || ascii == "") return null;
		for (c in Encode.codePoints(ascii)) if (forbiddenHost(c) || c <= 0x1F || c == "%".code || c == 0x7F) return null;
		if (endsInNumber(ascii)) {
			var v4 = ipv4(ascii);
			return v4 == null ? null : ipv4Text(v4);
		}
		return ascii;
	}

	static function forbiddenHost(c:Int):Bool
		return switch c {
			case 0 | 0x09 | 0x0A | 0x0D | " ".code | "#".code | "/".code | ":".code | "<".code | ">".code | "?".code | "@".code | "[".code | "\\".code | "]".code
				| "^".code | "|".code: true;
			case _: false;
		}

	// (domain to ASCII: null on failure)
	public static function toAscii(domain:String):Null<String> {
		var b = new StringBuf();
		for (c in Encode.codePoints(domain)) b.addChar(c == 0x3002 || c == 0xFF0E || c == 0xFF61 ? ".".code : c);
		var labels = b.toString().toLowerCase().split(".");
		var out = [];
		for (label in labels) {
			var cps = Encode.codePoints(label), ascii = true;
			for (c in cps) if (c > 0x7F) ascii = false;
			if (ascii) {
				if (label.startsWith("xn--")) {
					var d = Punycode.decode(label.substr(4));
					if (d == null || d == "" || d.toLowerCase() != d) return null;
					for (c in Encode.codePoints(d)) if (c < 0x80) {
						var ok = c >= "a".code && c <= "z".code || c >= "0".code && c <= "9".code || c == "-".code;
						if (!ok) return null;
					}
				}
				out.push(label);
			} else {
				var e = Punycode.encode(cps);
				if (e == null) return null;
				out.push("xn--" + e);
			}
		}
		return out.join(".");
	}

	static function endsInNumber(s:String):Bool {
		var parts = s.split(".");
		if (parts[parts.length - 1] == "") {
			if (parts.length == 1) return false;
			parts.pop();
		}
		var last = parts[parts.length - 1];
		if (last != "" && ~/^[0-9]+$/.match(last)) return true;
		return number(last) != null;
	}

	// (an IPv4 number: 0x hex, a leading 0 octal, else decimal)
	static function number(s:String):Null<Float> {
		if (s == "") return null;
		var radix = 10;
		if (s.length >= 2 && (s.startsWith("0x") || s.startsWith("0X"))) {
			s = s.substr(2);
			radix = 16;
		} else if (s.length >= 2 && s.startsWith("0")) {
			s = s.substr(1);
			radix = 8;
		}
		if (s == "") return 0;
		var v = 0.0;
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			var d = c >= "0".code && c <= "9".code ? c - "0".code : c >= "a".code && c <= "f".code ? c - "a".code + 10 : c >= "A".code && c <= "F".code ? c - "A".code + 10 : 99;
			if (d >= radix) return null;
			v = v * radix + d;
		}
		return v;
	}

	static function ipv4(s:String):Null<Float> {
		var parts = s.split(".");
		if (parts[parts.length - 1] == "" && parts.length > 1) parts.pop();
		if (parts.length > 4) return null;
		var numbers = [];
		for (p in parts) {
			var n = number(p);
			if (n == null) return null;
			numbers.push(n);
		}
		for (i in 0...numbers.length - 1) if (numbers[i] > 255) return null;
		var last = numbers[numbers.length - 1];
		if (last >= Math.pow(256, 5 - numbers.length)) return null;
		var v = last;
		for (i in 0...numbers.length - 1) v += numbers[i] * Math.pow(256, 3 - i);
		return v;
	}

	static function ipv4Text(v:Float):String {
		var out = [];
		for (_ in 0...4) {
			out.unshift(Std.string(Std.int(v % 256)));
			v = Math.ffloor(v / 256);
		}
		return out.join(".");
	}

	// (the IPv6 parser: eight pieces, null on failure)
	static function ipv6(s:String):Null<Array<Int>> {
		var a = [for (_ in 0...8) 0], piece = 0, compress = -1, p = 0;
		var input = Encode.codePoints(s);
		inline function c(i:Int):Int
			return i < input.length ? input[i] : -1;
		inline function hex(x:Int):Int
			return x >= "0".code && x <= "9".code ? x - "0".code : x >= "a".code && x <= "f".code ? x - "a".code + 10 : x >= "A".code && x <= "F".code ? x - "A".code + 10 : -1;
		if (c(p) == ":".code) {
			if (c(p + 1) != ":".code) return null;
			p += 2;
			piece++;
			compress = piece;
		}
		while (c(p) != -1) {
			if (piece == 8) return null;
			if (c(p) == ":".code) {
				if (compress != -1) return null;
				p++;
				piece++;
				compress = piece;
				continue;
			}
			var value = 0, length = 0;
			while (length < 4 && hex(c(p)) >= 0) {
				value = value * 16 + hex(c(p));
				p++;
				length++;
			}
			if (c(p) == ".".code) {
				if (length == 0) return null;
				p -= length;
				if (piece > 6) return null;
				var seen = 0;
				while (c(p) != -1) {
					var v4:Null<Int> = null;
					if (seen > 0) {
						if (c(p) == ".".code && seen < 4) p++ else return null;
					}
					if (!(c(p) >= "0".code && c(p) <= "9".code)) return null;
					while (c(p) >= "0".code && c(p) <= "9".code) {
						var n = c(p) - "0".code;
						if (v4 == null) v4 = n else if (v4 == 0) return null else v4 = v4 * 10 + n;
						if (v4 > 255) return null;
						p++;
					}
					a[piece] = a[piece] * 0x100 + v4;
					seen++;
					if (seen == 2 || seen == 4) piece++;
				}
				if (seen != 4) return null;
				break;
			} else if (c(p) == ":".code) {
				p++;
				if (c(p) == -1) return null;
			} else if (c(p) != -1) return null;
			a[piece] = value;
			piece++;
		}
		if (compress != -1) {
			var swaps = piece - compress;
			piece = 7;
			while (piece != 0 && swaps > 0) {
				var t = a[piece];
				a[piece] = a[compress + swaps - 1];
				a[compress + swaps - 1] = t;
				piece--;
				swaps--;
			}
		} else if (piece != 8) return null;
		return a;
	}

	static function ipv6Text(a:Array<Int>):String {
		// (the first longest run of more than one zero piece: ::)
		var best = -1, bestLen = 1, i = 0;
		while (i < 8) {
			if (a[i] == 0) {
				var j = i;
				while (j < 8 && a[j] == 0) j++;
				if (j - i > bestLen) {
					best = i;
					bestLen = j - i;
				}
				i = j;
			} else i++;
		}
		var out = new StringBuf(), ignore = false;
		for (k in 0...8) {
			if (ignore && a[k] == 0) continue;
			ignore = false;
			if (best == k) {
				out.add(k == 0 ? "::" : ":");
				ignore = true;
				continue;
			}
			out.add(StringTools.hex(a[k]).toLowerCase());
			if (k != 7) out.add(":");
		}
		return out.toString();
	}
}

// RFC 3492's Punycode: a label's code points to its ASCII and back
class Punycode {
	static inline var BASE = 36;
	static inline var TMIN = 1;
	static inline var TMAX = 26;
	static inline var SKEW = 38;
	static inline var DAMP = 700;

	static function adapt(delta:Int, points:Int, first:Bool):Int {
		delta = first ? Std.int(delta / DAMP) : delta >> 1;
		delta += Std.int(delta / points);
		var k = 0;
		while (delta > ((BASE - TMIN) * TMAX) >> 1) {
			delta = Std.int(delta / (BASE - TMIN));
			k += BASE;
		}
		return k + Std.int((BASE - TMIN + 1) * delta / (delta + SKEW));
	}

	static inline function digit(d:Int):Int
		return d < 26 ? "a".code + d : "0".code + d - 26;

	public static function encode(input:Array<Int>):Null<String> {
		var out = new StringBuf();
		var n = 128, delta = 0, bias = 72, basic = 0;
		for (c in input) if (c < 0x80) {
			out.addChar(c);
			basic++;
		}
		var h = basic;
		if (basic > 0) out.add("-");
		while (h < input.length) {
			var m = 0x7FFFFFFF;
			for (c in input) if (c >= n && c < m) m = c;
			if ((m - n) > Std.int((0x7FFFFFFF - delta) / (h + 1))) return null;
			delta += (m - n) * (h + 1);
			n = m;
			for (c in input) {
				if (c < n) delta++;
				if (c == n) {
					var q = delta, k = BASE;
					while (true) {
						var t = k <= bias ? TMIN : k >= bias + TMAX ? TMAX : k - bias;
						if (q < t) break;
						out.addChar(digit(t + (q - t) % (BASE - t)));
						q = Std.int((q - t) / (BASE - t));
						k += BASE;
					}
					out.addChar(digit(q));
					bias = adapt(delta, h + 1, h == basic);
					delta = 0;
					h++;
				}
			}
			delta++;
			n++;
		}
		return out.toString();
	}

	public static function decode(input:String):Null<String> {
		var out:Array<Int> = [];
		var n = 128, i = 0, bias = 72;
		var b = input.lastIndexOf("-");
		if (b > 0) for (j in 0...b) {
			var c = input.charCodeAt(j);
			if (c >= 0x80) return null;
			out.push(c);
		}
		var p = b > 0 ? b + 1 : 0;
		while (p < input.length) {
			var old = i, w = 1, k = BASE;
			while (true) {
				if (p >= input.length) return null;
				var c = input.charCodeAt(p++);
				var d = c >= "0".code && c <= "9".code ? c - 22 : c >= "a".code && c <= "z".code ? c - "a".code : c >= "A".code && c <= "Z".code ? c - "A".code : BASE;
				if (d >= BASE || d > Std.int((0x7FFFFFFF - i) / w)) return null;
				i += d * w;
				var t = k <= bias ? TMIN : k >= bias + TMAX ? TMAX : k - bias;
				if (d < t) break;
				if (w > Std.int(0x7FFFFFFF / (BASE - t))) return null;
				w *= BASE - t;
				k += BASE;
			}
			bias = adapt(i - old, out.length + 1, old == 0);
			if (Std.int(i / (out.length + 1)) > 0x7FFFFFFF - n) return null;
			n += Std.int(i / (out.length + 1));
			i %= out.length + 1;
			if (n > 0x10FFFF || n >= 0xD800 && n <= 0xDFFF) return null;
			out.insert(i, n);
			i++;
		}
		return Encode.fromCodePoints(out);
	}
}
