package helder.js;

// String's case mappings where a character's is not one character of
// the BMP, which hxmc's strings do: SpecialCasing.txt's, the letters of the
// supplementary planes, and a final sigma's.
class Cases {
	// (the characters whose upper case is several, each with them: Unicode 17.0)
	static inline var SEVERAL = "\u00df\u0053\u0053 \u0149\u02bc\u004e \u01f0\u004a\u030c \u0390\u0399\u0308\u0301 \u03b0\u03a5\u0308\u0301 \u0587\u0535\u0552 \u1e96\u0048\u0331 \u1e97\u0054\u0308 "
		+ "\u1e98\u0057\u030a \u1e99\u0059\u030a \u1e9a\u0041\u02be \u1f50\u03a5\u0313 \u1f52\u03a5\u0313\u0300 \u1f54\u03a5\u0313\u0301 \u1f56\u03a5\u0313\u0342 \u1f80\u1f08\u0399 "
		+ "\u1f81\u1f09\u0399 \u1f82\u1f0a\u0399 \u1f83\u1f0b\u0399 \u1f84\u1f0c\u0399 \u1f85\u1f0d\u0399 \u1f86\u1f0e\u0399 \u1f87\u1f0f\u0399 \u1f88\u1f08\u0399 "
		+ "\u1f89\u1f09\u0399 \u1f8a\u1f0a\u0399 \u1f8b\u1f0b\u0399 \u1f8c\u1f0c\u0399 \u1f8d\u1f0d\u0399 \u1f8e\u1f0e\u0399 \u1f8f\u1f0f\u0399 \u1f90\u1f28\u0399 "
		+ "\u1f91\u1f29\u0399 \u1f92\u1f2a\u0399 \u1f93\u1f2b\u0399 \u1f94\u1f2c\u0399 \u1f95\u1f2d\u0399 \u1f96\u1f2e\u0399 \u1f97\u1f2f\u0399 \u1f98\u1f28\u0399 "
		+ "\u1f99\u1f29\u0399 \u1f9a\u1f2a\u0399 \u1f9b\u1f2b\u0399 \u1f9c\u1f2c\u0399 \u1f9d\u1f2d\u0399 \u1f9e\u1f2e\u0399 \u1f9f\u1f2f\u0399 \u1fa0\u1f68\u0399 "
		+ "\u1fa1\u1f69\u0399 \u1fa2\u1f6a\u0399 \u1fa3\u1f6b\u0399 \u1fa4\u1f6c\u0399 \u1fa5\u1f6d\u0399 \u1fa6\u1f6e\u0399 \u1fa7\u1f6f\u0399 \u1fa8\u1f68\u0399 "
		+ "\u1fa9\u1f69\u0399 \u1faa\u1f6a\u0399 \u1fab\u1f6b\u0399 \u1fac\u1f6c\u0399 \u1fad\u1f6d\u0399 \u1fae\u1f6e\u0399 \u1faf\u1f6f\u0399 \u1fb2\u1fba\u0399 "
		+ "\u1fb3\u0391\u0399 \u1fb4\u0386\u0399 \u1fb6\u0391\u0342 \u1fb7\u0391\u0342\u0399 \u1fbc\u0391\u0399 \u1fc2\u1fca\u0399 \u1fc3\u0397\u0399 \u1fc4\u0389\u0399 "
		+ "\u1fc6\u0397\u0342 \u1fc7\u0397\u0342\u0399 \u1fcc\u0397\u0399 \u1fd2\u0399\u0308\u0300 \u1fd3\u0399\u0308\u0301 \u1fd6\u0399\u0342 \u1fd7\u0399\u0308\u0342 "
		+ "\u1fe2\u03a5\u0308\u0300 \u1fe3\u03a5\u0308\u0301 \u1fe4\u03a1\u0313 \u1fe6\u03a5\u0342 \u1fe7\u03a5\u0308\u0342 \u1ff2\u1ffa\u0399 \u1ff3\u03a9\u0399 \u1ff4\u038f\u0399 "
		+ "\u1ff6\u03a9\u0342 \u1ff7\u03a9\u0342\u0399 \u1ffc\u03a9\u0399 \ufb00\u0046\u0046 \ufb01\u0046\u0049 \ufb02\u0046\u004c \ufb03\u0046\u0046\u0049 \ufb04\u0046\u0046\u004c "
		+ "\ufb05\u0053\u0054 \ufb06\u0053\u0054 \ufb13\u0544\u0546 \ufb14\u0544\u0535 \ufb15\u0544\u053b \ufb16\u054e\u0546 \ufb17\u0544\u053d";
	// (runs of capitals beyond the BMP: first, last, the distance to their lower case)
	static final RUNS = [0x10400, 0x10427, 40, 0x104b0, 0x104d3, 40, 0x10570, 0x1057a, 39, 0x1057c, 0x1058a, 39, 0x1058c, 0x10592, 39, 0x10594, 0x10595, 39, 0x10c80, 0x10cb2, 64, 0x10d50, 0x10d65, 32, 0x118a0, 0x118bf, 32, 0x16e40, 0x16e5f, 32, 0x16ea0, 0x16eb8, 27, 0x1e900, 0x1e921, 34];
	static var several:Null<Map<Int, String>> = null;

	// (nothing beyond ASCII: the strings' own)
	static function ascii(s:String):Bool {
		for (i in 0...s.length) if (StringTools.fastCodeAt(s, i) >= 128) return false;
		return true;
	}

	public static function upper(s:String):String {
		if (ascii(s)) return s.toUpperCase();
		if (several == null) several = [for (x in SEVERAL.split(" ")) StringTools.fastCodeAt(x, 0) => x.substr(1)];
		return map(s, false, (c, out, _) -> {
			var to = several.get(c);
			if (to == null) return false;
			out.add(to);
			return true;
		});
	}

	public static function lower(s:String):String {
		if (ascii(s)) return s.toLowerCase();
		return map(s, true, (c, out, i) -> {
			if (c == 0x130) out.add("i\u0307");
			else if (c == 0x3a3) out.addChar(cased(s, i, -1) && !cased(s, i, 1) ? 0x3c2 : 0x3c3);
			else return false;
			return true;
		});
	}

	static function map(s:String, down:Bool, special:(Int, StringBuf, Int) -> Bool):String {
		var simple = down ? s.toLowerCase() : s.toUpperCase(), out = new StringBuf(), i = 0;
		while (i < s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length && StringTools.fastCodeAt(s, i + 1) >> 10 == 0x37) {
				var p = one(point(s, i), down) - 0x10000;
				out.addChar(0xd800 + (p >> 10));
				out.addChar(0xdc00 + (p & 1023));
				i += 2;
				continue;
			}
			if (c < 128 || !special(c, out, i)) out.addChar(StringTools.fastCodeAt(simple, i));
			i++;
		}
		return out.toString();
	}

	static function point(s:String, i:Int):Int {
		var c = StringTools.fastCodeAt(s, i);
		return c >= 0xd800 && c <= 0xdbff && i + 1 < s.length ? ((c - 0xd800) << 10) + (StringTools.fastCodeAt(s, i + 1) - 0xdc00) + 0x10000 : c;
	}

	// a character beyond the BMP in its other case, else itself
	public static function one(c:Int, down:Bool):Int {
		var k = 0;
		while (k < RUNS.length) {
			var by = down ? 0 : RUNS[k + 2];
			if (c >= RUNS[k] + by && c <= RUNS[k + 1] + by) return down ? c + RUNS[k + 2] : c - by;
			k += 3;
		}
		return c;
	}

	// (Final_Sigma's: a cased letter next on that side, what ignores case skipped)
	static function cased(s:String, i:Int, by:Int):Bool {
		i += by;
		while (i >= 0 && i < s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c >= 0xdc00 && c <= 0xdfff && i > 0 && by < 0) c = point(s, --i);
			else if (c >= 0xd800 && c <= 0xdbff) {
				c = point(s, i);
				if (c > 0xffff) i++;
			}
			if (!ignorable(c)) {
				if (c > 0xffff) return one(c, true) != c || one(c, false) != c || c >= 0x1d400 && c <= 0x1d7cb;
				var t = String.fromCharCode(c);
				return t.toUpperCase() != t || t.toLowerCase() != t || SEVERAL.indexOf(t) >= 0 && c >= 128;
			}
			i += by;
		}
		return false;
	}

	// (Case_Ignorable's common ones: marks, modifiers, formats, and the punctuation within words)
	static function ignorable(c:Int):Bool
		return c == 0x27 || c == 0x2e || c == 0x3a || c == 0x5e || c == 0x60 || c == 0xa8 || c == 0xad || c == 0xaf || c == 0xb4 || c == 0xb7 || c == 0xb8
			|| c >= 0x2b0 && c <= 0x36f || c == 0x387 || c >= 0x483 && c <= 0x489 || c >= 0x591 && c <= 0x5bd || c == 0x180e || c >= 0x1ab0 && c <= 0x1aff || c >= 0x1dc0 && c <= 0x1dff
			|| c >= 0x200b && c <= 0x200f || c == 0x2018 || c == 0x2019 || c == 0x2024 || c == 0x2027 || c >= 0x202a && c <= 0x202e || c >= 0x2060 && c <= 0x206f
			|| c >= 0x20d0 && c <= 0x20f0 || c >= 0xfe00 && c <= 0xfe0f || c >= 0xfe20 && c <= 0xfe2f || c == 0xfeff || c >= 0x1d165 && c <= 0x1d1ad || c >= 0x1d242 && c <= 0x1d244 || c >= 0xe0001 && c <= 0xe01ef;
}
