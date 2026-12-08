package helder.web.host;

#if (target.name == "hxmc")
import hxmc.rt.StrView;
import hxmc.simd.U16x8;
import hxmc.simd.U8x16;
#end

using StringTools;

// Text looked through for what it names, before (or without) a parser
class Scan {
	public static inline function isAsciiSpace(c:Int):Bool {
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 12;
	}

	public static inline function isIdentChar(c:Int):Bool {
		return (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95 || c == 36;
	}

	public static inline function isTagBoundary(s:String, idx:Int):Bool {
		if (idx >= s.length) return true;
		var c = s.fastCodeAt(idx);
		return isAsciiSpace(c) || c == ">".code || c == "/".code;
	}

	public static function startsWithAsciiCI(s:String, pos:Int, lowerNeedle:String):Bool {
		var m = lowerNeedle.length;
		if (pos + m > s.length) return false;
		for (i in 0...m) {
			var c = s.fastCodeAt(pos + i);
			if (c >= 65 && c <= 90) c += 32;
			if (c != lowerNeedle.fastCodeAt(i)) return false;
		}
		return true;
	}

	public static function indexOfAsciiCI(s:String, lowerNeedle:String, start:Int):Int {
		var n = s.length, m = lowerNeedle.length;
		if (m == 0) return start;
		if (start + m > n) return -1;
		var firstLower = lowerNeedle.fastCodeAt(0);
		var firstUpper = (firstLower >= 97 && firstLower <= 122) ? firstLower - 32 : firstLower;
		var limit = n - m;
		var i = start;
		while (i <= limit) {
			var c = s.fastCodeAt(i);
			if (c == firstLower || c == firstUpper) {
				var ok = true;
				for (j in 1...m) {
					var d = s.fastCodeAt(i + j);
					if (d >= 65 && d <= 90) d += 32;
					if (d != lowerNeedle.fastCodeAt(j)) { ok = false; break; }
				}
				if (ok) return i;
			}
			i++;
		}
		return -1;
	}

	public static function extractAttrCI(html:String, start:Int, end:Int, lowerName:String):Null<String> {
		var m = lowerName.length;
		var i = start;
		while (i + m < end) {
			while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
			if (i >= end) break;
			var nameStart = i;
			while (i < end) {
				var c = html.fastCodeAt(i);
				if (isAsciiSpace(c) || c == "=".code || c == "/".code || c == ">".code) break;
				i++;
			}
			var nameLen = i - nameStart;
			while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
			var hasEq = (i < end && html.fastCodeAt(i) == "=".code);
			var valStart = -1;
			var valEnd = -1;
			if (hasEq) {
				i++;
				while (i < end && isAsciiSpace(html.fastCodeAt(i))) i++;
				if (i < end) {
					var q = html.fastCodeAt(i);
					if (q == 34 || q == 39) {
						i++;
						valStart = i;
						while (i < end && html.fastCodeAt(i) != q) i++;
						valEnd = i;
						if (i < end) i++;
					} else {
						valStart = i;
						while (i < end && !isAsciiSpace(html.fastCodeAt(i)) && html.fastCodeAt(i) != ">".code) i++;
						valEnd = i;
					}
				}
			}
			if (nameLen == m && valStart >= 0 && startsWithAsciiCI(html, nameStart, lowerName)) {
				return html.substr(valStart, valEnd - valStart);
			}
		}
		return null;
	}

	#if (target.name == "hxmc")
	@:hxmc.kernel static function nextModuleKw(s:String, from:Int, limit:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var vf = U8x16.splat("f".code), vr = U8x16.splat("r".code);
			var vi = U8x16.splat("i".code), vm = U8x16.splat("m".code);
			while (i + 16 <= limit) {
				var v0 = U8x16.loadSpan(u, i);
				var v1 = U8x16.loadSpan(u, i + 1);
				var m = ((v0.eq(vf) & v1.eq(vr)) | (v0.eq(vi) & v1.eq(vm))).bitmask();
				if (m != 0) return i + ctz16(m);
				i += 16;
			}
			while (i < limit) {
				var c:Int = u[i];
				if ((c == "f".code && u[i + 1] == "r".code) || (c == "i".code && u[i + 1] == "m".code)) return i;
				i++;
			}
			return -1;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var vf = U16x8.splat("f".code), vr = U16x8.splat("r".code);
		var vi = U16x8.splat("i".code), vm = U16x8.splat("m".code);
		while (i + 8 <= limit) {
			var v0 = U16x8.loadSpan(bytes, 2 * i);
			var v1 = U16x8.loadSpan(bytes, 2 * (i + 1));
			var m = ((v0.eq(vf) & v1.eq(vr)) | (v0.eq(vi) & v1.eq(vm))).asI8x16().bitmask();
			if (m != 0) return i + (ctz16(m) >> 1);
			i += 8;
		}
		while (i < limit) {
			var c:Int = w[i];
			if ((c == "f".code && w[i + 1] == "r".code) || (c == "i".code && w[i + 1] == "m".code)) return i;
			i++;
		}
		return -1;
	}

	static inline function ctz16(m:Int):Int {
		var k = 0;
		if ((m & 0xFF) == 0) {
			m >>>= 8;
			k += 8;
		}
		if ((m & 0x0F) == 0) {
			m >>>= 4;
			k += 4;
		}
		if ((m & 0x03) == 0) {
			m >>>= 2;
			k += 2;
		}
		if ((m & 0x01) == 0) k += 1;
		return k;
	}
	#else
	static function nextModuleKw(s:String, from:Int, limit:Int):Int {
		var i = from;
		while (i < limit) {
			var c = s.fastCodeAt(i);
			if ((c == "f".code && s.fastCodeAt(i + 1) == "r".code) || (c == "i".code && s.fastCodeAt(i + 1) == "m".code)) return i;
			i++;
		}
		return -1;
	}
	#end

	// what an ES module's static `import ... from "..."`, `export ... from "..."` and `import "..."` name
	public static function specifiers(code:String):Array<String> {
		var out:Array<String> = [];
		var n = code.length;
		// minimum match is `from"a"` (7 chars)
		if (n < 7) return out;
		var limit = n - 6;
		var pos = 0;
		while (pos < limit) {
			var idx = nextModuleKw(code, pos, limit);
			if (idx < 0) break;
			var c0 = code.fastCodeAt(idx);
			var kwEnd:Int;
			if (c0 == "f".code) {
				if (code.fastCodeAt(idx + 2) != "o".code || code.fastCodeAt(idx + 3) != "m".code) {
					pos = idx + 2;
					continue;
				}
				kwEnd = idx + 4;
			} else {
				if (idx + 6 >= n || code.fastCodeAt(idx + 2) != "p".code || code.fastCodeAt(idx + 3) != "o".code
					|| code.fastCodeAt(idx + 4) != "r".code || code.fastCodeAt(idx + 5) != "t".code) {
					pos = idx + 2;
					continue;
				}
				kwEnd = idx + 6;
			}
			pos = kwEnd;
			if (idx > 0 && isIdentChar(code.fastCodeAt(idx - 1))) continue;
			var i = kwEnd;
			while (i < n && isAsciiSpace(code.fastCodeAt(i))) i++;
			if (i >= n) break;
			var q = code.fastCodeAt(i);
			if (q != 34 && q != 39) continue;
			i++;
			var start = i;
			var ok = false;
			while (i < n) {
				var c = code.fastCodeAt(i);
				if (c == q) { ok = true; break; }
				if (c == 92 || c == 10 || c == 13) break;
				i++;
			}
			if (ok && i > start && !inComment(code, idx)) {
				out.push(code.substr(start, i - start));
				pos = i + 1;
			}
		}
		return out;
	}

	// (a line that starts as a comment's: "loaded from 'https://...'")
	static function inComment(code:String, at:Int):Bool {
		var i = at, first = at;
		while (--i >= 0 && at - i < 400) {
			var c = code.fastCodeAt(i);
			if (c == "\n".code) break;
			if (!isAsciiSpace(c)) first = i;
		}
		var c = code.fastCodeAt(first);
		return c == "*".code || c == "/".code && code.fastCodeAt(first + 1) == "/".code;
	}

	public static function stripCssComments(css:String):String {
		var start = css.indexOf("/*");
		if (start < 0) return css;
		var out = new StringBuf();
		var pos = 0;
		while (start >= 0) {
			out.addSub(css, pos, start - pos);
			var end = css.indexOf("*/", start + 2);
			if (end < 0) {
				pos = css.length;
				break;
			}
			pos = end + 2;
			start = css.indexOf("/*", pos);
		}
		if (pos < css.length) out.addSub(css, pos, css.length - pos);
		return out.toString();
	}

	// each url(...) as it is written, unquoted
	public static function cssUrls(css:String):Array<String> {
		var url = ~/url\(\s*(?:"([^"]+)"|'([^']+)'|([^)\s'"]+))\s*\)/gi, out = [], pos = 0;
		while (url.matchSub(css, pos)) {
			var p = url.matchedPos();
			pos = p.pos + p.len;
			for (i in 1...4) {
				var u = url.matched(i);
				if (u != null && u != "") {
					out.push(u);
					break;
				}
			}
		}
		return out;
	}
}
