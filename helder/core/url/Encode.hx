package helder.core.url;

// The URL Standard's percent-encoding (1.3): its sets, a code point or a
// string UTF-8 encoded and escaped by one, percent-decoding to bytes, and
// strings as code points.
class Encode {
	public static inline var C0 = 0;
	public static inline var FRAGMENT = 1;
	public static inline var QUERY = 2;
	public static inline var SPECIAL_QUERY = 3;
	public static inline var PATH = 4;
	public static inline var USERINFO = 5;
	public static inline var COMPONENT = 6;
	public static inline var FORM = 7;

	// (whether a code point is in a set: each set the one before's and its own)
	public static function inSet(c:Int, set:Int):Bool {
		if (c < 0x20 || c > 0x7E) return true;
		if (set == C0) return false;
		if (set == FORM) return !(c == "*".code || c == "-".code || c == ".".code || c == "_".code || alnum(c));
		if (set == FRAGMENT) return c == " ".code || c == "\"".code || c == "<".code || c == ">".code || c == "`".code;
		var query = c == " ".code || c == "\"".code || c == "#".code || c == "<".code || c == ">".code;
		if (set == QUERY) return query;
		if (set == SPECIAL_QUERY) return query || c == "'".code;
		var path = query || c == "?".code || c == "^".code || c == "`".code || c == "{".code || c == "}".code;
		if (set == PATH) return path;
		var userinfo = path || c == "/".code || c == ":".code || c == ";".code || c == "=".code || c == "@".code || (c >= "[".code && c <= "]".code)
			|| c == "|".code;
		if (set == USERINFO) return userinfo;
		return userinfo || (c >= "$".code && c <= "&".code) || c == "+".code || c == ",".code;
	}

	static inline function alnum(c:Int):Bool
		return c >= "0".code && c <= "9".code || c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code;

	// a code point, percent-encoded after UTF-8 where the set has it
	public static function point(c:Int, set:Int):String {
		if (!inSet(c, set)) return String.fromCharCode(c);
		var b = new StringBuf();
		for (byte in utf8Bytes(c)) b.add("%" + StringTools.hex(byte, 2));
		return b.toString();
	}

	// the same, added to b
	public static inline function into(b:StringBuf, c:Int, set:Int)
		if (inSet(c, set)) b.add(point(c, set)) else b.addChar(c);

	// a string, each code point encoded by the set (form's: a space a +)
	public static function utf8(s:String, set:Int):String {
		var b = new StringBuf();
		for (c in codePoints(s)) if (set == FORM && c == " ".code) b.addChar("+".code) else into(b, c, set);
		return b.toString();
	}

	// (a code point's UTF-8 bytes; a lone surrogate U+FFFD's)
	public static function utf8Bytes(c:Int):Array<Int> {
		if (c >= 0xD800 && c <= 0xDFFF) c = 0xFFFD;
		if (c < 0x80) return [c];
		if (c < 0x800) return [0xC0 | (c >> 6), 0x80 | (c & 0x3F)];
		if (c < 0x10000) return [0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F)];
		return [0xF0 | (c >> 18), 0x80 | ((c >> 12) & 0x3F), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F)];
	}

	// percent-decoding: each %XX its byte, then the bytes as UTF-8 (malformed: U+FFFD)
	public static function decode(s:String):String {
		var bytes = [];
		var cps = codePoints(s), i = 0;
		while (i < cps.length) {
			var c = cps[i];
			if (c == "%".code && i + 2 < cps.length && hexValue(cps[i + 1]) >= 0 && hexValue(cps[i + 2]) >= 0) {
				bytes.push(hexValue(cps[i + 1]) * 16 + hexValue(cps[i + 2]));
				i += 3;
				continue;
			}
			for (b in utf8Bytes(c)) bytes.push(b);
			i++;
		}
		return fromUtf8(bytes);
	}

	static function hexValue(c:Int):Int
		return c >= "0".code && c <= "9".code ? c - "0".code : c >= "a".code && c <= "f".code ? c - "a".code + 10 : c >= "A".code && c <= "F".code ? c - "A".code + 10 : -1;

	// (UTF-8 decode without BOM, each malformed sequence U+FFFD)
	public static function fromUtf8(bytes:Array<Int>):String {
		var out = [], i = 0, n = bytes.length;
		while (i < n) {
			var b = bytes[i];
			var need = b < 0x80 ? 0 : b >= 0xC2 && b <= 0xDF ? 1 : b >= 0xE0 && b <= 0xEF ? 2 : b >= 0xF0 && b <= 0xF4 ? 3 : -1;
			if (need < 0) {
				out.push(0xFFFD);
				i++;
				continue;
			}
			var c = need == 0 ? b : (b & (0x3F >> need)), ok = true, j = 1;
			var lo = 0x80, hi = 0xBF;
			if (b == 0xE0) lo = 0xA0 else if (b == 0xED) hi = 0x9F else if (b == 0xF0) lo = 0x90 else if (b == 0xF4) hi = 0x8F;
			while (j <= need) {
				var x = i + j < n ? bytes[i + j] : -1;
				if (x < (j == 1 ? lo : 0x80) || x > (j == 1 ? hi : 0xBF)) {
					ok = false;
					break;
				}
				c = (c << 6) | (x & 0x3F);
				j++;
			}
			if (!ok) {
				out.push(0xFFFD);
				i += j;
				continue;
			}
			out.push(c);
			i += need + 1;
		}
		return fromCodePoints(out);
	}

	// (a string's code points: a surrogate pair one, a lone surrogate itself)
	public static function codePoints(s:String):Array<Int> {
		var out = [], i = 0;
		while (i < s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
				var d = StringTools.fastCodeAt(s, i + 1);
				if (d >= 0xDC00 && d <= 0xDFFF) {
					out.push(((c - 0xD800) << 10) + (d - 0xDC00) + 0x10000);
					i += 2;
					continue;
				}
			}
			out.push(c);
			i++;
		}
		return out;
	}

	public static function fromCodePoints(cps:Array<Int>):String {
		var b = new StringBuf();
		for (c in cps) b.addChar(c);
		return b.toString();
	}
}
