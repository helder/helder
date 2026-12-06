package helder.web.host;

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

	static function scanModuleKeyword(code:String, kw:String, out:Array<String>):Void {
		var n = code.length;
		var kwLen = kw.length;
		var pos = 0;
		while (pos < n) {
			var idx = code.indexOf(kw, pos);
			if (idx < 0) break;
			pos = idx + kwLen;
			if (idx > 0 && isIdentChar(code.fastCodeAt(idx - 1))) continue;
			var i = pos;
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
			if (ok && i > start) {
				out.push(code.substr(start, i - start));
				pos = i + 1;
			}
		}
	}

	// what an ES module's static `import ... from "..."`, `export ... from "..."` and `import "..."` name
	public static function specifiers(code:String):Array<String> {
		var out = [];
		scanModuleKeyword(code, "from", out);
		scanModuleKeyword(code, "import", out);
		return out;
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
