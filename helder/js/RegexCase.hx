package helder.js;

// Which characters a pattern that ignores case takes for one another: those
// whose Canonicalize is one, by simple case folding (u and v) or by their
// upper case (without). The cased letters' classes are made once, from the
// strings' own case mappings, when a pattern has a letter beyond ASCII's.
class RegexCase {
	// (the blocks that have cased letters, as inclusive pairs)
	static final CASED = [0x41, 0x5a, 0x61, 0x7a, 0xb5, 0xb5, 0xc0, 0x587, 0x10a0, 0x10ff, 0x13a0, 0x13ff, 0x1c80, 0x1cbf, 0x1d79, 0x1d8e, 0x1e00, 0x1fff,
		0x2126, 0x2188, 0x24b6, 0x24e9, 0x2c00, 0x2d2d, 0xa640, 0xa69b, 0xa722, 0xa7ff, 0xab53, 0xabbf, 0xfb05, 0xfb06, 0xff21, 0xff5a,
		0x10400, 0x104fb, 0x10570, 0x105bc, 0x10c80, 0x10cf2, 0x10d50, 0x10d85, 0x118a0, 0x118df, 0x16e40, 0x16e7f, 0x16ea0, 0x16ed3, 0x1e900, 0x1e943];
	// (by unicode: each cased letter's others, the letters in order)
	static final classes:Array<Null<Map<Int, Array<Int>>>> = [null, null];
	static final letters:Array<Array<Int>> = [[], []];

	static function text(c:Int):String {
		if (c < 0x10000) return String.fromCharCode(c);
		return String.fromCharCode(0xd800 + ((c - 0x10000) >> 10)) + String.fromCharCode(0xdc00 + (c & 1023));
	}

	// (a mapping to one character, else the character itself)
	static function one(s:String, c:Int):Int {
		if (s.length == 1) return StringTools.fastCodeAt(s, 0);
		if (s.length != 2 || c < 0x10000) return c;
		return ((StringTools.fastCodeAt(s, 0) - 0xd800) << 10) + (StringTools.fastCodeAt(s, 1) - 0xdc00) + 0x10000;
	}

	public static function canonical(c:Int, unicode:Bool):Int {
		if (c < 128) return c >= 97 && c <= 122 ? c - 32 : c;
		if (!unicode) {
			if (c > 0xffff) return c;
			var u = one(text(c).toUpperCase(), c);
			return u < 128 ? c : u;
		}
		// (CaseFolding.txt's simple foldings the case mappings do not give)
		switch c {
			case 0x130 | 0x131: return c;
			case 0x1fd3: return canonical(0x390, true);
			case 0x1fe3: return canonical(0x3b0, true);
			case 0xfb05: return 0xfb06;
			case _:
		}
		var u = one(text(c).toUpperCase(), c), l = one(text(u).toLowerCase(), u);
		return l < 128 ? canonical(l, true) : l;
	}

	static function build(unicode:Bool):Map<Int, Array<Int>> {
		var at = unicode ? 1 : 0;
		if (classes[at] != null) return classes[at];
		var by = new Map<Int, Array<Int>>(), out = new Map<Int, Array<Int>>(), k = 0;
		while (k < CASED.length) {
			if (unicode || CASED[k] < 0x10000) for (c in CASED[k]...CASED[k + 1] + 1) {
				var id = canonical(c, unicode), list = by.get(id);
				if (list == null) by.set(id, [c]);
				else {
					list.push(c);
					for (m in list) out.set(m, list);
				}
			}
			k += 2;
		}
		letters[at] = [for (c in out.keys()) c];
		letters[at].sort((a, b) -> a - b);
		return classes[at] = out;
	}

	// the ranges with every character that is one of theirs but for its case
	public static function close(ranges:Array<Int>, unicode:Bool):Array<Int> {
		var out = ranges.copy(), k = 0, ascii = !unicode;
		while (k < ranges.length) {
			if (ranges[k + 1] >= 128) ascii = false;
			k += 2;
		}
		if (ascii) {
			// (without u an ASCII letter's other case is ASCII's)
			for (c in 65...91) {
				var up = has(ranges, c), low = has(ranges, c + 32);
				if (up != low) {
					out.push(c + (up ? 32 : 0));
					out.push(c + (up ? 32 : 0));
				}
			}
			return out.length == ranges.length ? ranges : UnicodeProperties.normalize(out);
		}
		var all = build(unicode), from = letters[unicode ? 1 : 0], i = 0;
		k = 0;
		// (both in order: each letter in a range gives its others)
		while (k < ranges.length && i < from.length) {
			if (from[i] < ranges[k]) i++;
			else if (from[i] > ranges[k + 1]) k += 2;
			else for (m in all.get(from[i++])) {
				out.push(m);
				out.push(m);
			}
		}
		return out.length == ranges.length ? ranges : UnicodeProperties.normalize(out);
	}

	// (ranges sorted and disjoint)
	public static function has(ranges:Array<Int>, c:Int):Bool {
		var lo = 0, hi = (ranges.length >> 1) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			if (c < ranges[2 * mid]) hi = mid - 1;
			else if (c > ranges[2 * mid + 1]) lo = mid + 1;
			else return true;
		}
		return false;
	}
}
