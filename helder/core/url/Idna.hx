package helder.core.url;

import helder.core.url.Hosts.Punycode;

// Unicode 18.0.0 UTS #46 IDNA compatibility processing (non-transitional,
// CheckBidi=true, CheckJoiners=true, CheckHyphens=false, UseSTD3ASCIIRules=false)
// for the WHATWG URL Standard's domain-to-ASCII. All Unicode tables are compact
// VLQ range/delta-encoded strings decoded lazily on first non-ASCII domain.
class Idna {
	static var ready = false;
	// sorted inclusive range pairs [lo0, hi0, lo1, hi1, ...]
	static var validRanges:Array<Int> = [];
	static var ignoredRanges:Array<Int> = [];
	static var markRanges:Array<Int> = [];
	// sorted triples [lo, hi, value, ...]
	static var cccRanges:Array<Int> = [];
	static var jtRanges:Array<Int> = [];
	static var bidiRanges:Array<Int> = [];
	// single-cp mapping runs [start, end, step, delta, ...]
	static var singleRuns:Array<Int> = [];
	// multi-cp mappings
	static var multiMap:Map<Int, Array<Int>> = [];
	// canonical decompositions & compositions (NFC)
	static var decompMap:Map<Int, Array<Int>> = [];
	static var compMap:Map<Int, Map<Int, Int>> = [];

	static function init():Void {
		if (ready) return;
		ready = true;
		validRanges = decodeBoolRanges(VALID);
		ignoredRanges = decodeBoolRanges(IGNORED);
		markRanges = decodeBoolRanges(MARKS);
		cccRanges = decodeValRanges(CCC);
		jtRanges = decodeValRanges(JT);
		bidiRanges = decodeValRanges(BIDI);
		decodeSingleRuns(SINGLE);
		decodeMulti(MULTI);
		decodeDecomps(DECOMP);
	}

	static inline function v6(c:Int):Int
		return c > 0x5C ? c - 0x24 : c - 0x23;

	static function readU(s:String, pos:Array<Int>):Int {
		var p = pos[0], v = 0, shift = 0;
		while (true) {
			var b = v6(StringTools.fastCodeAt(s, p++));
			v |= (b & 31) << shift;
			if ((b & 32) == 0) break;
			shift += 5;
		}
		pos[0] = p;
		return v;
	}

	static function readS(s:String, pos:Array<Int>):Int {
		var z = readU(s, pos);
		return (z & 1) != 0 ? -((z + 1) >> 1) : (z >> 1);
	}

	static function decodeBoolRanges(s:String):Array<Int> {
		var out:Array<Int> = [], pos = [0], cur = 0, n = s.length;
		while (pos[0] < n) {
			var lo = cur + readU(s, pos);
			var hi = lo + readU(s, pos);
			out.push(lo);
			out.push(hi);
			cur = hi + 1;
		}
		return out;
	}

	static function decodeValRanges(s:String):Array<Int> {
		var out:Array<Int> = [], pos = [0], cur = 0, n = s.length;
		while (pos[0] < n) {
			var lo = cur + readU(s, pos);
			var hi = lo + readU(s, pos);
			var val = readU(s, pos);
			out.push(lo);
			out.push(hi);
			out.push(val);
			cur = hi + 1;
		}
		return out;
	}

	static function decodeSingleRuns(s:String):Void {
		var pos = [0], cp = 0, n = s.length;
		while (pos[0] < n) {
			cp += readU(s, pos);
			var ks = readU(s, pos);
			var count = (ks >> 1) + 1;
			var step = (ks & 1) == 1 ? 2 : 1;
			var delta = readS(s, pos);
			singleRuns.push(cp);
			singleRuns.push(cp + (count - 1) * step);
			singleRuns.push(step);
			singleRuns.push(delta);
		}
	}

	static function decodeMulti(s:String):Void {
		var pos = [0], cp = 0, n = s.length;
		while (pos[0] < n) {
			cp += readU(s, pos);
			var len = readU(s, pos);
			var arr:Array<Int> = [];
			for (_ in 0...len) arr.push(readU(s, pos));
			multiMap.set(cp, arr);
		}
	}

	static function decodeDecomps(s:String):Void {
		var pos = [0], cp = 0, n = s.length;
		while (pos[0] < n) {
			cp += readU(s, pos);
			var tag = readU(s, pos);
			var a = readU(s, pos);
			if (tag == 0) {
				decompMap.set(cp, [a]);
			} else {
				var b = readU(s, pos);
				decompMap.set(cp, [a, b]);
				if (tag == 2) {
					var m = compMap.get(a);
					if (m == null) {
						m = new Map();
						compMap.set(a, m);
					}
					m.set(b, cp);
				}
			}
		}
	}

	static function inBoolRanges(r:Array<Int>, cp:Int):Bool {
		var lo = 0, hi = (r.length >> 1) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var idx = mid << 1;
			var a = r[idx];
			if (cp < a) hi = mid - 1;
			else if (cp > r[idx + 1]) lo = mid + 1;
			else return true;
		}
		return false;
	}

	static function lookupVal(r:Array<Int>, cp:Int):Int {
		var lo = 0, hi = Std.int(r.length / 3) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var idx = mid * 3;
			var a = r[idx];
			if (cp < a) hi = mid - 1;
			else if (cp > r[idx + 1]) lo = mid + 1;
			else return r[idx + 2];
		}
		return 0;
	}

	static function lookupSingle(cp:Int):Int {
		var lo = 0, hi = (singleRuns.length >> 2) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var idx = mid << 2;
			var a = singleRuns[idx];
			if (cp < a) hi = mid - 1;
			else if (cp > singleRuns[idx + 1]) lo = mid + 1;
			else {
				var step = singleRuns[idx + 2];
				if (step == 2 && ((cp - a) & 1) != 0) return -1;
				return cp + singleRuns[idx + 3];
			}
		}
		return -1;
	}

	static inline function getCcc(cp:Int):Int
		return lookupVal(cccRanges, cp);

	static function appendOrdered(cp:Int, out:Array<Int>):Void {
		var order = getCcc(cp);
		out.push(cp);
		if (order == 0) return;
		var i = out.length - 1;
		while (i > 0 && getCcc(out[i - 1]) > order) {
			out[i] = out[i - 1];
			i--;
		}
		out[i] = cp;
	}

	static function decompose(cp:Int, out:Array<Int>):Void {
		var s = cp - 0xAC00;
		if (s >= 0 && s < 11172) {
			appendOrdered(0x1100 + Std.int(s / 588), out);
			appendOrdered(0x1161 + Std.int((s % 588) / 28), out);
			var t = s % 28;
			if (t != 0) appendOrdered(0x11A7 + t, out);
			return;
		}
		var d = decompMap.get(cp);
		if (d != null) {
			for (p in d) decompose(p, out);
			return;
		}
		appendOrdered(cp, out);
	}

	static function composePair(a:Int, b:Int):Int {
		var l = a - 0x1100, v = b - 0x1161;
		if (l >= 0 && l < 19 && v >= 0 && v < 21) return 0xAC00 + (l * 21 + v) * 28;
		var s = a - 0xAC00, t = b - 0x11A7;
		if (s >= 0 && s < 11172 && s % 28 == 0 && t > 0 && t < 28) return a + t;
		var m = compMap.get(a);
		if (m != null) {
			var r = m.get(b);
			if (r != null) return r;
		}
		return -1;
	}

	static function nfc(cps:Array<Int>):Array<Int> {
		var dec:Array<Int> = [];
		for (cp in cps) decompose(cp, dec);
		if (dec.length == 0) return dec;
		var out = [dec[0]];
		var starter = dec[0], at = 0, last = getCcc(dec[0]);
		for (i in 1...dec.length) {
			var cp = dec[i], order = getCcc(cp);
			var comp = composePair(starter, cp);
			if (comp >= 0 && (last == 0 || last < order)) {
				out[at] = comp;
				starter = comp;
			} else {
				if (order == 0) {
					at = out.length;
					starter = cp;
				}
				out.push(cp);
				last = order;
			}
		}
		return out;
	}

	static function eqArr(a:Array<Int>, b:Array<Int>):Bool {
		if (a.length != b.length) return false;
		for (i in 0...a.length) if (a[i] != b[i]) return false;
		return true;
	}

	static function checkContextJ(label:Array<Int>):Bool {
		for (i in 0...label.length) {
			var c = label[i];
			if (c == 0x200C) {
				if (i > 0 && getCcc(label[i - 1]) == 9) continue;
				var j = i - 1;
				while (j >= 0 && lookupVal(jtRanges, label[j]) == 4) j--;
				if (j < 0) return false;
				var jl = lookupVal(jtRanges, label[j]);
				if (jl != 1 && jl != 3) return false;
				var k = i + 1;
				while (k < label.length && lookupVal(jtRanges, label[k]) == 4) k++;
				if (k >= label.length) return false;
				var kr = lookupVal(jtRanges, label[k]);
				if (kr != 2 && kr != 3) return false;
			} else if (c == 0x200D) {
				if (!(i > 0 && getCcc(label[i - 1]) == 9)) return false;
			}
		}
		return true;
	}

	static function isBidiDomain(labels:Array<Array<Int>>):Bool {
		for (label in labels) {
			for (c in label) {
				var bc = lookupVal(bidiRanges, c);
				if (bc == 2 || bc == 3 || bc == 4) return true;
			}
		}
		return false;
	}

	static function checkBidiLabel(label:Array<Int>):Bool {
		if (label.length == 0) return true;
		var first = lookupVal(bidiRanges, label[0]);
		if (first != 1 && first != 2 && first != 3) return false;
		if (first == 2 || first == 3) {
			var hasEN = false, hasAN = false;
			for (c in label) {
				var bc = lookupVal(bidiRanges, c);
				if (bc < 2 || bc > 11) return false;
				if (bc == 5) hasEN = true;
				if (bc == 4) hasAN = true;
			}
			if (hasEN && hasAN) return false;
			var last = label.length - 1;
			while (last >= 0 && lookupVal(bidiRanges, label[last]) == 11) last--;
			if (last < 0) return false;
			var lc = lookupVal(bidiRanges, label[last]);
			if (lc != 2 && lc != 3 && lc != 4 && lc != 5) return false;
		} else {
			for (c in label) {
				var bc = lookupVal(bidiRanges, c);
				if (bc != 1 && (bc < 5 || bc > 11)) return false;
			}
			var last = label.length - 1;
			while (last >= 0 && lookupVal(bidiRanges, label[last]) == 11) last--;
			if (last < 0) return false;
			var lc = lookupVal(bidiRanges, label[last]);
			if (lc != 1 && lc != 5) return false;
		}
		return true;
	}

	static function validateLabel(label:Array<Int>):Bool {
		if (label.length == 0) return true;
		if (!eqArr(label, nfc(label))) return false;
		for (c in label) if (c == 0x2E) return false;
		if (inBoolRanges(markRanges, label[0])) return false;
		for (c in label) if (!inBoolRanges(validRanges, c)) return false;
		if (!checkContextJ(label)) return false;
		return true;
	}

	static inline function isXn(label:Array<Int>):Bool
		return label.length >= 4 && label[0] == 0x78 && label[1] == 0x6E && label[2] == 0x2D && label[3] == 0x2D;

	static function asciiString(cps:Array<Int>, start = 0):String {
		var b = new StringBuf();
		for (i in start...cps.length) b.addChar(cps[i]);
		return b.toString();
	}

	// WHATWG domain-to-ASCII (beStrict = false): null on failure
	public static function toAscii(domain:String):Null<String> {
		var cps = Encode.codePoints(domain);
		var allAscii = true;
		for (c in cps) if (c > 0x7F) {
			allAscii = false;
			break;
		}
		if (allAscii) return domain.toLowerCase();

		init();

		// Step 1: Map
		var mapped:Array<Int> = [];
		for (c in cps) {
			if (inBoolRanges(validRanges, c)) {
				mapped.push(c);
			} else if (inBoolRanges(ignoredRanges, c)) {
				continue;
			} else {
				var single = lookupSingle(c);
				if (single >= 0) {
					mapped.push(single);
				} else {
					var multi = multiMap.get(c);
					if (multi != null) {
						for (x in multi) mapped.push(x);
					} else return null;
				}
			}
		}

		// Step 2: Normalize NFC
		var norm = nfc(mapped);

		// Step 3: Split on '.'
		var labels:Array<Array<Int>> = [];
		var cur:Array<Int> = [];
		for (c in norm) {
			if (c == 0x2E) {
				labels.push(cur);
				cur = [];
			} else cur.push(c);
		}
		labels.push(cur);

		// Step 4: Convert/Validate each label
		var uniLabels:Array<Array<Int>> = [];
		var origXn:Array<Null<String>> = [];
		for (label in labels) {
			var isAscii = true;
			for (c in label) if (c > 0x7F) {
				isAscii = false;
				break;
			}
			if (isXn(label)) {
				if (!isAscii) return null;
				var decoded = Punycode.decodePoints(asciiString(label, 4));
				if (decoded == null) return null;
				var hasNonAscii = false;
				for (c in decoded) if (c > 0x7F) {
					hasNonAscii = true;
					break;
				}
				if (!hasNonAscii) return null;
				if (isXn(decoded)) return null;
				if (!validateLabel(decoded)) return null;
				uniLabels.push(decoded);
				origXn.push(asciiString(label));
			} else {
				if (!validateLabel(label)) return null;
				uniLabels.push(label);
				origXn.push(null);
			}
		}

		if (isBidiDomain(uniLabels)) {
			for (ul in uniLabels) if (!checkBidiLabel(ul)) return null;
		}

		var outLabels:Array<String> = [];
		for (i in 0...uniLabels.length) {
			var xn = origXn[i];
			if (xn != null) {
				outLabels.push(xn);
			} else {
				var ul = uniLabels[i];
				var isAscii = true;
				for (c in ul) if (c > 0x7F) {
					isAscii = false;
					break;
				}
				if (isAscii) outLabels.push(asciiString(ul));
				else {
					var enc = Punycode.encode(ul);
					if (enc == null) return null;
					outLabels.push("xn--" + enc);
				}
			}
		}
		return outLabels.join(".");
	}

	static inline final VALID =
		"#C%=G$D$)$#$$$#$$'$&#&#:#*C$$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#&#$$$#$#$#&#$#$#$#%#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#%#$#$#$#%#$#%#&$'#%#&%%#%#$#$#%#$$$#%#&#$#%%$)-#$#$#$#$#$#$#$$$#$#$#$#$#$#$#$#$$'#&#$#$#$#$#$#$#$#"
		+ "$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$)%#%$$#'#$#$#$#$C&,A)$(^%%#&+$B$#$#$#$#&%5#>E$+#$#$#$#$#$#$#$#$#$#$#$#$#&#%#$#%$V$R$$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$+$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#%#$#$#$#$#$#$$$#$#$#$#$#$"
		+ "#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#L$P$$%%%$[$)='(48$Z%'F&$R$%^$%G&1^$%S$%1$>%#$-(B*M%$W&+F$$*%$%8$)$#&&%+%$%&+#+&%;%%$('$%8$)$#%#%$%#$''$%%&#-#,3-%$+$%$8$)$$$'%,$%$%%#2&%.*)$%$*%$%8$)$$$'%+"
		+ "%$%%('*'%4-$$(&%$&&$$#$$&$&%&.''&%$&%#)#17(/$%$9$2%+$%$&*$$%$$%&%,*8$%$9$,$'%+$%$&*$(%$&%,$%//$%$U$$%$('2%<$%$4&:$+$#%)&#'($#$*),%%/T$$)'?H$$$#$'$:$#$.$,%'$#$)$,'$C$.$X$$&$&$&$&$&$.$%'$$#()$3$&$&$&$&$&$.$%$1$/H$c'S$N$$D&%J*$&%)$#$&%K$$&%C$$"
		+ "&%)$#$&%1$[$$&%E%%B&<)X%-c6$>&[%*8,:,6//$%$$/V$%J$%,),)-(,)[%*M$(H%-A$.'.'#&L$%'.N$'<)-&a$%C%$?%-),)0%C%2O%$H(+_$&1&U$-#X$*+M$(N$&#.#5#?/$D$H$c$$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#"
		+ "$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$'%$$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$++(-*+*+(-*+*+#$#$#$#$#$#$#V$$'#2#,%&$+%$&1#8$%#$'$.&#+%%#%&$#$*&/$)S$#3*$>.C$6#&#.#%$("
		+ "$&#$#$#$#'#.#)&((S$%$'$$'_'%#%Z*%b*9-C(CL$$I&&G&$Y'%L'S$R$$#&$$#$#$#'#$$$((#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$*$#$&$#(O$$#(#%Z$+#1:,)$)$)$)$)$)$)$)$a&%&?<$&$U%Q+#$U$$#&'$X%%$%$$"
		+ "b%)M$C&$1H%-2K%*R$#C/OG?&Y$,_-8#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$5$#$#$#$#$#$#$#$#$#$#$#$#$#$#%]%+D$$#$#$#$#$#$#$%$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$#$*$#$#%#$#$#$#$&$#$$$#$%$#$#$#$#$#$#$#$#$#$#(#(#$#$#$#"
		+ "$#$#$#$#'#$#%#$#$#$#$#$#$#$#=$%U$&,)Z$+H%+.)V&.@&P%$-'C$$Y$,0%,%I&;>-(%(%(,)$)$N$'+$$W%P$%,)Fa-/9'S$US+$$#$$-#$#$$%%W*#V'C$N.4C%$Y$*P$%C$28$O$#O/.$<$5$$$1%0E$^&(%'O$&Z%$/&#R$P$E'?&S$2>'F$,@(M$(@$G$'0U%X&%,Q$F$'J$+V$.#J$-$1$)$$&V$/Y,,8-*;#c&"
		+ "(%#$N$$$&#%9$J%++S$5$$(C$&=(=I$Z$'6%T$$$(*$%$?%%',*+*c$C$I$'.,X$&?%=(<*&/)S%K%Z&U$*P$+,)2<?+$S)A$L$$%%$3($H$$Z$+L$9<I$>79,P%'F$,a$$'0;*,)W$$4+I$,c%$6.4$Q$b$)$#$&$1$-)^$(,)&$*%$%8$)$$$'$,%$%%%#)#()%)&'.,$#%#$H$$,$#%#$&$,$$+$@_%$'AJ%+,I(X$%H$"
		+ "E$G%.,)/6]$),)6?=%1'9](_$G'U$/*%#%*$$$@$$%.,,I%*%P$%->J%+U%0K%*-X%*[%D$1,)+$O$$0-?&B%8$0L%)$$$N$&#$$$++,)($$$G$$$$(*,)N$',)$Q*;*3$K$&?X%#2T$0^?I&F-/Y,LK%E&0RD$38-^`&(I5]X)]$IY$[4*A$,'S%$,)@%(-H%-,$)$7(5S0]$I*^$C$;O$M%'[$*3C%'.),^I*G$D$c%U&0"
		+ "T?1U$aS*&$)$$$E,'$,#@%%#1'*N/GK%M&(/&+*,%&C_&X)G$%&V0)9$%+C$%P$%9,V&`$X*-a%*0+c$)G'-T$b$6/6/Y%,;JG$N72'$1S%?FBc$$)$#$$$%$8$#$#$#$%$#$#$#$#$#$#$%1'$#L&)$3%)$$$'G&#S&O$&0%,'$C-A4]$(#S1L$Y)M$'#C)A$8+$C*)$&$$$1$G)%2N%L$','$T;F%O%`$U0$Q+N$'F&/1%"
		+ "1$1$G$8'B#C$<&E$$@Z$<C&(^']A%3&/&_)'.'>'Z$+,)J$+@%.'$1+J$Z-+0%/&I%$#&4$/&.(U'$_%-#HC$cYL$C$bK'$PW(%SL*2P6EP'M^'(LL+I`I$cD.";

	static inline final IGNORED =
		"P(#D8#RS&$VU$$X%'_c$#W%'((WJ'#_GV$2R*#C(#cJR$&RI(*H`N;R*";

	static inline final MARKS =
		"C;R&V+)J+O$$#$$$$$%I%-S$73#H&)%(%$$&F$#A=_%-^$+,#;&$+$%$'N$%_$+M$:$C$Y$%$4$)-$@%[$#$)%$%%,#-$=#%%[$#$''$%%&#A$&#.%[$#$*$%$%7$9($%[$#$)%$%%('-$A#_$'&%$&,#K$'Z$#$)$%$&*$.$@%[$#$)$%$&*$.$2#/&Z$$$)$%$&,#-$@%I%#'($#$*5$a$#%)/*E&#%+.)L%$>#$#$#'$T"
		+ "$6$$(-$F$,#G&6:&'%$%%)&&0.$#-&c8%U@&?%@$A$C%B,#P$%$#X&$E$#Y&.'._)']$,$?%#S$C%2'R$3I$+/%A/[$0S$6['%$7'#)#%%I)c$S9C$bc%%P'#C&BM4(L&$WQ@&$,C$$S%$S+#&#'#:''#V%$U$4=40#I$*</O$&R$0G$#F%0/#+$P$%U$#$%%$($$#L$'($O**$$S]6#D:232PA#E*#X''IW$%$$(&K$%'#H"
		+ "($a4&D%'a,$A'C$2I%-T$&^&%X$1L$#%$-&P$-*#a$%G$03$O$#/%S$0+&$$`%.)#%#a'.8&Z$$$)%$%%,#-$%)&'F%+$#%#$&$'$#1$U%4:#T%6N*)%+>$U%3M&/H&1C+1X*($$%&$#$$P')%)&#?,K$)$&+#,-Q$2I)*J)*$*U%8$0^&(&#$$$)$#E%'$$$'[%#E+&,$$#S$)&':#HJ(#)1KI.4CQ%'_$)[C$#$Y$*&T%#"
		+ ".$NH6$DV'P$%9C2$`$'&(+*%)A&W'%.%+$%#C$$b_$Y$'T$+#1#9'$1SM$)$3%)$$$'G&#C()Z.#a$&`2&b*$V*#%#*$(#^1)P&)XaH;R*";

	static inline final CCC =
		"C;7I*##K*#&`)##K*##[)#'`)#$M)#&`)#$M)#-`)#'$#&`)#*I*##S*##I*#%`)#%I*#$`)$%I*#&`)##I*##K*#$`)##I*##L*#$M*##L*#$M*##L*#/I*V+'I*L+#`)#&I*##`)#%I*##b)##`)#(I*#(`)#$I*##`)#$I*##b)##G*##I*##-##.##/##0##1##2##3##4##5#$6##7##8##9$#:$#;##<$#I*##`)$#"
		+ "5##-##8I%*I*##A##B##C$S$#>##?##@##A##B##C$##D$##E$#$I*#$`)#'I*##`)#$I*##`)3#F$H&)I*%&I*##`)##I*%$I*$#`)#$I*##`)F$#G$A#I*##`)#$I*##`)#$I*#%`)##I*#$`)##I*##`)#%I*##`)##I*##`)##I*##`)##I*##`)#$I*C()I*##`)##I*,#`);&I*$+I*$%I*$'I*N$%`)_$$I*#%`)#"
		+ "&I*M$'I*#'`)#0I*$#`)#$I*##`)#$I*##`)#%I*#%`)##>##?##@#%I*##`)#$I*#$`)#'I*`$#*3#,&#I*##`)#$I*J&#*3#,S$#I*a$#*3#,Q&#*3#,Q&#*3#,c&#,Q&#*3#,*#W%##_%H&#*3#,P&$,3#,`&#,P&$J&##,0&N&O&$Y&##,0&^&O%$`)>#`)$#`)$#[)Z$#D'##E'$#G'(&E'%#E'$$I*##,$$I*b$#`)"
		+ "S&#*$$,U%#`)R9%I*W@$,A#,a'#,-#I*N)#G*R'#b)##I*##`)_)#I*##`)J%#,7*I*%#`)S$'I*#(`)#$I*##`)$$`)#$I*#$`)#'I*##`)#4I*##`)#*I*##`)#&I*##M*#$I*#$`)##I*F%#*2#,I$#I*##`)#)I*Y$$,^$#*.$,F%#*['%I*$#$#'`)#$I*#&`)##I*$)$'#`))#I*&$I*I)$I*##`)#)I*##`)#$I*#"
		+ "#M*##Y)##`)##M)#G$I*##K*#$G*##`)##^)##I*##L*##`)##I*##`)S9$I*#$$#&I*#%$#$I*'#I*&$$##I*##`)##I*#$$#&`)##I*bc%%I*P'#,C&BI*M4#^)##G*##K*##b)#$C*L&$+WQ@#I*',I*C$$I*S%$I*W+#,H$#,Z'#,>4I*]$%`)H$#,c%#*/#,R*#I*$$I*##`)%$I*($I*$#I*W$#,Y*#,S]6#=D;)I*"
		+ "#)`)#$I*PA#`)E*#`)X''I*UW$#`)$#I*K$#I*##$##`)'#,H(#I*##`)a4&I*D%'I*a,$I*A#I*#$`)#$I*C$%`)##I*##`)##I*##`)#%I*#$`)$%`)I%$`)#%I*##`)##I*#&`)T$#I*##`)##I*##`)C)#,L$#,1#,]$#,##*H%%I*S$$,b$#*O%#,,#*M&#,##*U(#*##,S%$*3#,;)I*&'I*]%%,T&#,&#*:#I*F&#"
		+ ",##*_*#,##*b&#,Y&#,##*V&#,P+#,##*E+$,'#*`'#,V%#,5#,T%#,H0#,E+#*$$,T%#,L0$,OR3#,CQ%'$_$)I*]H$$)OH6#$KG($`)`$$[)#%$&#E*#'[)+*`)%'I*#$`)A&I*W'%I*.%[)+$$%#[)C$$[)bN&)I*$3I*%)I*$$I*$'I*G&#I*C()I*Z.#I*a$&I*`2$K*##`)##I*b*#I*##`)V*#I*%#I**$I*(#I*^"
		+ "1)`)P&(I*##*";

	static inline final JT =
		"P(#'U5R&'V+)'J+O$'$#'$$'$$'$%'I%-'$#'&#&$&%##&##%##&##%#'&#&%#/&$)&##%#$&#7'1$&##'#%%$%%#2&#4%#H$&##%#$&#+%##&##%##&##%#$&#$%$#%#)'%('%$'$&'#$%-%&%#&2#'##%##'#%&#'%#&&##%#+&##%##&##%##&##%#$&##%#='%#%#-&#%%#1&#$%#&&##%##&#$%#%&#$%#(&I$-'<C$"
		+ "&#+',#';&'$+'$%'$''5#%#'&#$%##&##%#,&##%##&#%%#%''#&$&&$#%##&#$%(5%&#&%'&##%##&*+'#,&#%%$#%#$&#$%#(&##%#1&$:'$B'Z$#'$#''*''#'&)'-$'@#'^$#''&'+#'7$'=#'%$']$#''$''$'%%'&#'A$'&#'.$']$#''''$$''#'7$'9('$#'^$#'%#'$&'+#'(&'.$'A#'a$#'/#'U$#'&#'Z$#'"
		+ "$%'(%'$&'*$'.$'@#'^$#'%#')#'($'7$'?$']$$''&'+#'7$'@#'K%#'*%'$#'^%#'%)'/*'E&#'%+'.)'L%$'>#'$#'$#'Z$0'$''$$'(-'$F$',#'I&&'$('$$'%$'<$''%'3&'0#'%$')#'2#'c8%'U@%'@$'A$'A$'C%$'$)'+#'%-',#'L$#&&%'$#'3[%&/$'#D$&##'##&X&%''$',#')%'_)$'%#'^$#'$)'$#'"
		+ "$#'%*'),'%#'S$C%'2&'S$#'$''$#'(#'K$+'/$'C$&'%$'$%'[$#'$$'&#'$%'^$*'%$'['%'$/'$)''#')#'&$'I)c$'N3#'%$'=''T$''(('C&C$'bc%%'P'#'C&B'M4&'N&$'WQ@&'$,'C$$'S%$'S+#'&#''#'<$'(#'6T$&##$T%$'=4'0#'I$*'<-'Q$%'S$#'%&'%$'J$#'F%('%$'%$'/#'+#'R$#'V$#'$%'%$"
		+ "'($'$#'M$$'+#'Q*#'%#''#'S]6#'D:2'32'R)#']*%'D3#'E*#'X'''IW$%'$$'(&'K$%''#'C''&##%$#%$$%%#$#'%#&&##$#'&##%#%&##%%#%#$''&&##%S'#&##%##&#%%#%&##%#$&##%##&#$%##&##%:&%#$&T-#$#C$&##%##&#&'D%''a,$'8#%#$&$$&&'',8$$2'S$%&##%#3&$-'#%&##%>&&#$%#.&#&'"
		+ "M$#&$$&#%%$#&#$%#$&##%#$&$#&#$%##&'#%##&##$X$#'Y$1'L$#'%$'-%'T$&'%$'*#'a$%'G$''$*'b$#'/$'W$+'-&'%#'c%%'%#'$$')#'%#'a'#'&*'8$']$$'&#'H$)'&''I%('0#'$#'$#'1$'X%*'%%'$#':#'W%('$#''$'$$'Q*&')$'$$'>$'X%*'%#'$$'M&#'$#'%('$#'H&#'$#'%&'$''F++'$$'C+$"
		+ "'$#''#'S'&'%$''#'C$,'K$('%&'+#',('%%'Q$/'$$'I)#'$%'$#'L))'$('$#'U%8'%)'$$'$$'^&('&#'$$'$)'$#'K%$'&#'$#'[%#'E+$'.$'W$''(#'$#':#'XI(3')1'KI..'&%'CQ%''_$)'[C$#'c$&'T%#'[H6$'$&'`U'P$'%9'C2$'b$%',2'%)'A&'W'%'9$'Fa$Y$''T$'+#'1#'9''$1'SM$)'$3'%)'$"
		+ "$'$''G&#'C()'Z.#'a$&'`2&'b*$'V*#'%#'*$'(#'^1)'L$F%&#*'XXH;#'Ac%'C'R*'";

	static inline final BIDI =
		"#+-(0-($,#%+#',##)##*##)#$*#,(##*#(,#<$#(,#<$#&,#(-$<-##*##,#&+#&,##$#$,##-#$,#$+#$(##,##$#%,##(##$#',#9$##,#A$##,#C1$#$,#)$#0,#$$#0,#'$#+,##$#3,#R&.#&$#$,#$$%&$##,##$'$,##$##,#%$$#$$6$$U%$##,#N'$#).#H($$H$$$T$$##,#$$#$,##+$O$.##%##.##%#$.#"
		+ "#%#$.##%#%.)=%'(%.('#$,##&#$+##&##*##&#$,#-.#R$&#7.#,'##+#$'#%&##.#G&&#).##'##,#(.#$&#$.##,#&.#$&#,(#6&$$&##.#@&#=.%[%&#-.##&1M$%#+.#$%#&,##%%#.#:%#&.##%#+.##%#%.##%#'.%1%$;%#%.%#%$-&(B&#$'(+.#L$&#:.##'#B.#Y$$##.##$##.#&$#*.#&$##.#%$#).#,$#"
		+ "$.#?$##.#$$$*$%$$%8$$)$$#$&&$%#.#&$#&.%$$%$$##.##$+#$'$$$%$#$.%.$#$+#)$##+#$$##.%$.##$$($'$$%8$$)$$$$$$$$$$%#.$%$#$.'$.%%.&#.*&$$#$*,$#$.#%$##.##$-$.##$$+$$%$$8$$)$$$$$'$%#.#&$#'.$$.##$$$$##.%#$2$$#$.%-$##+*#$#(.$#.#$$$*$%$$%8$$)$$$$$'$%#.#"
		+ "$$##.##$#&.%$$%$$##.(&.##$'$$$%$#$.%4$-#.##$$($&%$$&$&$$$#$$$$&$$&%$&.$'$$##.#$$&%$$%$##.%#$)#$1/$#(,##+##,(#.#%$##.#*$$%$$9$$2$%#.##$#%.#&$$%.$&.*$.$%$$$$%$$#$.%,$*#$#),#$$##.#-$$%$$9$$,$$'$%#.#*$$%$$$$#$.*$$(%$$$$#$.%,$$%$/$.#-$$%$$K$$#$."
		+ "#&$#&.$%$$%$##.#$$'0$#$.%<$$#.#$$$4$&:$$+$$#$%)$&#.'%$#%.$#.$*$),$%%$/R$$##.#$$#).'#+#)$#*.#/$H$$$$#$$'$$:$$#$$,$##.#$$#+.##$%'$$#$$).$,$%&$C$:$#$.#=$##.##$##.##$##.#&,#,$$F$$'0.##$#'.##$#$.#'$#-.$F$.$*$##.#($$/$H$O$$#&.##$#(.##$#$.#$$#$.#;"
		+ "$#$.#&$#%.#2$#&.#/$##.#$$#$.#($##.#1$##.#J$$$#$(#$%[.$$&$%)$$#$$&$%K$$$&$%C$$$&$%)$$#$$&$%1$$[$$$&$%E%$%%.#?$&2$#,,)X%$%($%#,#b6$$<$#$,&[%$*4$#%.##$,5$#$.#%$,4$#$.//$$%$$$./V$$#$.##$#).#*$##.#$$#-.#)$##+##$##.%,$),,)-,#%.##-##.#,$)[%$*'$#$."
		+ "#D$$##.##$(H%$-A$$%.#&$#$.#%$'$$##.#($#%.'#,&$,#J$$%'$.N$$'<$)-$&D$,#9$#$.#$$##.%Z$$##.##$#).$#.##$##.#$$#*.#($#,.%#.#,$),$)0$%C%.2&.#R$$##.##$#&.#5$$?$#+.#.$#$.#B$#&.#$$#$.##$#%.#Z$$##.##$#$.#%$##.##$#%.#$$+R$$#*.#$$#$.&1$&a$$(M$$%-$+%.##$"
		+ "#/.##$#).#&$##.#($##.#%$#$.##$(c($#c$.#X+$%($%H$$%($%*$$#$$#$$#$$A$%W$$$)$##,##$#%,#%$$)$#%,#&$%($$%,#/$#%,%%$$)$#$,/%-##$##%#:,*#*#'+#1,##*#<,$(-'(-##(##$%((#$)#%,##$#,(#$)#&,#2$#G$+.C$.2$,##$#&,##$#$,#,$##,##$#%,#'$#(,##$##,##$##,##$##,#&"
		+ "$##+#-$#$,#&$#',#'$#&,#$$#2,#K$$#%,'D',##)##+#D,,#G%$#<,##$#V',9-,8J$,#6(#P%$#D1,##$#U-,#c*$#V6,%L',#G*$#(,#&$#%.#$$(),#H$$$#$(#$%Z$$*$$1#.#9$,)$$)$$)$$)$$)$$)$$)$$)$$B.#a%,%&,?<,$[%,/X),=2,$&,#%$#;,#+$#&.#$$##,#'$#$,#'$#%,$X%$%$.#$,#%$##,#"
		+ "]%$##,#&$(M$$$a%$$R$$#H$,,#,#O$$#$,$R$$#2,#>$#%,#T$$#1,#.$#&,#I($#&,#E&$#$,#A$##,#cP)$#c$,#OW8$&Y$,,`,$#%,#>$7Q$$#&.##,#,.#$,#@$#$.#R%$#$.#($+D$,#H&$##,#W%$'#$13$##.#%$##.#&$##.#;$#$.##$#&,##.&*$#$+)V$$#&,+F%$#$.+.$)4.#/$##.#H$$#*.#;$#-.#$$"
		+ ".@$&%.#R$$##.#$$#&.#$$#$.#2$$-$')$##.#;$$K$$#(.#$$#$.#$$#$.,%$##.#*$##.##$%,$%B$##.#U$$##.##$#%.#$$#$.#'$#$.##$##.##$;3$#$.#*$##.-($%($%($,)$$)$$]$$#$,#$$%W&$##.#$$##.#&$##.%,$)Fa-$/9$'S$$GC%PV)$%L&$I$)$/'$(#%##.#,%##)#/%$'%$#%$$%$$%$,%#U&&"
		+ "#2,#M.&#4,#c$&#$,#X$&#*,#B-#/&#%,#2.#,,)2.#B,##*##,##*$#,##*#+,##+#$,#$)#%,$#,#$+##,''&$I'&%#-$$,#%+#',##)##*##)#$*#,(##*#(,#<$#(,#<$#-,#[%$&($%($%($%%$&$+#%,#$+$),$+-#',#$-#.$$<$$5$$$$$1$%0$E$^&$(#$##,##$'O$$&+$#O%,#$$$/,&#,R$O$$##.E'?$&S$"
		+ "$2#.#=('F$$,@$(H$$#'.(@$$G$$'0$M$a'$%,$)F$$'F$$'J$$+V$$..$$1$$)$$$$$-$$1$$)$$$$&V$$/Y,$,8$-*$;($$L$$$0$C%(%%#%$N$%$$%&#%%9%$J%%++%S$5%$$%(C$%&#,#<%(=%I$Z$%'6%%Q$%#%.$$.(&.#&%$%%$?%%%.'#.#+%*+%*c$%C$G$%#$.'.%,X$%&),#8%%=%(<%*&%/)%S%K%%Z$U$%0"
		+ "U$%*(%#F$&#&.+,'),'#>%&'.##,#9%+$%S)A'$L$%$$.##%%$%3(&$$&#'.#+,#8&$2.#J$%+8&#-.#+&94%#&.#&%I$>%79%,#$##.#X$$#1.#)$'6,#,$##.#$$#$.##$,%.#S$$#&.#$$#$.#)$##.-#$%;$*,$)%.#F$$#'.##$#*.$4$+E$$##.#%$,$.#V$$#+.#,$#&.#$$##.#2$$6$.4$$>$#%.#$$##.##$#$"
		+ ".#($##.#$$##.b$)$$#$$&$$1$$-$)Q$$##.#%$#*.(,$)$.#$$$*$%$$%8$$)$$$$$'$$$.#%$##.#&$%$$%%$%#$)#$()$%).&'..,$$#$%#$$H$$$&$#(.$#$%#$$&$$$$##.##$##.##$##.#%$$$$+$.@Z$$#*.#$$#%.##$##.#7$$#$##.#%$AU$$#(.##$##.#&$#$.##$#$.#&$+,$I(T$$#&.%&$#$.##$#$.#"
		+ "=$#$.E$U$$#*.#$$##.##$#$.#&$.,$)/,6M$$##.##$##.#$$#(.##$##.#$$),$)6$?=$%#.##$##.#$$#&.##$#'.'9$](Q$$#+.##$#$.##$G&U%$/*$%#$%*$$$$$@$$$$%$.##$##.#&$##.#%$,,$I%*$%L$$#&.%$.#&$##.#&$>#$#(.#$$#$.#J$$#(.#$$#&.#*$##.+#$#(.#$$#%.#P$$#/.##$#$.#+$0K"
		+ "%$*-$X%#.##$#%.##$##.##$[%D$$1,$)+$$H$$#).$(.#*$-?$&B$%8.$#$#).##$#$.##$#$.L%)$$$$$H$$#(.&#.$$.$).##$##.+,$)($$$$$G$$$$.$$$##.##$##.##$*,$)N$$',$)#.##$Q*5$#$.#&$*$.#1$$F$$#'.&$$##.##$##.#9$##.X%#$27$#*,#&+#3,0^?$I&F-$/Y,$LK%E&$0cD$$##.#($#1"
		+ ".-^`&$(I5$]X)@$#..#%$#%.#,$IY$[4$*A$$,$'S%$$,$)@$%'.##$-R$$#).#1$-,$$)$$7$(5$S0]$$I)^%$(;$%;$O$M%$'#.#Z$$*&.#/$C%$$##,##$##..)$,^I*$G$D$$c%U&$0T?$1U$$aS*&$$)$$$$$K,$,#$@%$%#$1'$*N/$GK%M&$(/$&+$*,$%#$#$.##$#&-`^&X),#<$#,(#%,&V0,)9,$%,+C$,%P$"
		+ ".%9.,V&$`$X*$-I$$#$.#a$$#%.#+$#*-#*.#$$#).#@$#&.#^$$#$,#7$#D%,#%.##,--$#$.#G$$b$6$/6$/Y%,,;$J'W%$$I%$$$$%#$%$$%&$$.$$#$$)$$C%$$&$%*$$)$$>$$&$$'$$#$&)$$W-$$;$##,#;$##,#A$##,#;$##,#A$##,#;$##,#A$##,#;$##,#A$##,#;$##,#*$%T$(#c2$#Y$.#&$#T$.#*$#"
		+ "#.#0$##.#)$2'.$1.S%?,FBD'$1)$Y$U$$#).$3.%).$$.$'.(a$$D$#.S&O$$&).#)$%,$'$$C-@$##.4N$$#&.#,$(#+S1>$#&.#,$Y)@$#$.#-$'#$C)A$$%$##.#$$##.#)$#$.#'$##.+$$C*)$$&$$$$$1$$G)%%+%#).L$F%%#).##%',%'$%T;F%&O%`$&E)&&$=&$$&$#&%#&$,&$&&$#&$#&)#&'#&$#&$#&$%"
		+ "&$$&$#&%#&$#&$#&$#&$#&$$&$#&%&&$)&$&&$&&$#&$,&$3&(%&$'&$3&W$$,Q+N$,'F&,/1,%1,$1,$G$,--(#',#A$##,#]$$#(,#`$$##,##$Z$?$0N$$'+$*$$1(,^']A,%3,&/,&]),##$##,'.,'>,'Z$,+,,)J$,+@,%.,'$,1+,J$Z-,+0,%/,&I%,$#,&4,$/,&.,(U',$_%,#,(##,FC$$-#cYL$$C$bK'$$P"
		+ "W($%SL*$2P6$EP%a3$CR$$-#M^'$(LL+$I`I$cD.$b@$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$$-bcc$D+-#R*.#RS&-bc_$$-#acc$$#$-#acc$$#$-";

	static inline final SINGLE =
		"D%U$C%c%#c*-#T'+%c*&#QS$'#R+$#X')O$C%;/C%K$R$%W$&%((%+*%,P$%Q$#T*$(%)#Z3%#G0$&%'#`/$#%%%^/%#%&#b'$#W/$#Y/$#%%#^/$#b/%#I0$#E0$#%'#I0$#M0%#O0$(%)#W0$#%%#W0&#%%#W0$#%%%U0%&%'#Y0$#%'#%42%44%9#%%#D)$#R&$J$%K$#F+%4%;#YE8$#%%#H-$#SE8&#%%#H/$#M'$#Q"
		+ "'$,%M&#RG$$#X'$#RG$$#DG$$#X&$#V&$#L&$#cF$$#aF$K$#]*$#LJ$$#aI$$#XI$$#a'`%%c&&#c%%#K*N$&%'#X.%#%+#HW$$#K**#O%$#cO$$'M%'#C'%%b&&C$C%53C%O$#3$#_$$#T$$#<$#.$#4$#@$#N$%:%;#N&$#c%$#a%%#Z&$#c&%#%%#N&$#%&'F+&AC(3b$C%S%D$%M$X$%Y$#A$0%2c%%D&M%C&J$#AV$"
		+ "#c$$#P$CO%#$W/M%CI1J$#CI1)#CI1R$#c$`:-2KG%#_G/$#]G/$#JG/$%FG/%#HG/$#ZF/$#JE/$#I`G%$#%*W%c_(P$'c_(R&#XO1$#PG1$&ZO1&#ZO1$#LX0$1ZO1,#]O1$#VT0$#_O1$#]O1$%ZO1%#XO1$#FQ1$%JR0%#J'$#LQ1$%JQ1%#DR0$%cQ0%#NQ1%#JQ1$#HQ1$#NC1$#HQ1$#aR0$%_&%#NQ1$%HQ1%#Z&"
		+ "$#XQ0$#LQ1$#P&$'X^/&%V]/%#TR1$#DR1$%aQ1%%J_/%#P^/$%H^/2#XV/F$#TW0$#TV1$#RW0$#_M1$#HW0$#VV1$#FW0$#DW0$#_V0$'ZV0&#Z%$#XS0$#ZV0$#L%$#ZS0$#XV0$#]V0$)ZV0'#VV0$%DV0%#VC1$%]U0%#Z,$%_U0%#DW1$'ZU0&#PC0D%X'%_'#V&&#a_1%c%%K&123-23123123-24*2212,#L`0%#"
		+ "N`0%#P`0%#R`0%#]^0%#_^0%#a^0_$%2%#V'$#aC1&#LC1-#N($#ZD1$#N($#]D1+#HG1(%2%#J)$#ZE1+#HF1(%2%#c)$#_D1$#0&#a[2,#c*$#]E1$#_*$#]E1(#ca2$#Db2$#Fb2$#Hb2$#Jb2$#Lb2$#Nb2$#Pb2$#Rb2$#Tb2$#Vb2*#$A#aC3S$#aF34#cF3$#RC3&-cF3)#aG3$#Q<$#aF3$%LH3%#DD3$5cG3-#a"
		+ "H3$#Q;$#aG3$%LI3&#aE3$#ZE3$#HE3$#XD3$#XF2$#]E3$)XE3'#VE3$%RE3%#NE3$%LE3G&#aL3(#ZM2&%HM3%#JM3$#LM3$#NM3$#Rb2$#PM3$#RM3$#NM3$&PM3)'TM3&#VM3$#XM3*#VM3%#]X1%#_M3%#aN3$#NG3$%VO3&#VO3$%XO3%#[$$#NO3$#LO3$)LY0'#cO3&#ZZ1$#V[1$#X[1$#aZ1$#E0(#DQ3$%FQ3"
		+ "%%aP3;#PR3'#_Q3(#DR3&#cR3$%VS3%#FS3$#PS3'#_R3(#DS3&#cS3$%VT3%#FT3'#%I0%bP)Z,3aE5Y%U$LH5=U$aI5=#VN5Y[$b%C&C&#%%#Pc7$#NQ*$#Pb7&(%)#ZD8$#]c7$#aD8$#_D8%#%&#%*#FD9$#PC9$%aF8%F&%N&&%*#%a&#>S,#`UAW%#[M[$0#CS2$#QU2$#KV2$#[V2$#MX2$#C[2$#O[2$#U]2$#G_"
		+ "2$#OF4$#YH4$#CI4$#OJ4$#UK4$#^L4$#EP4$#MQ4$#bQ4$#U[4$#Ob4$#EC5$#MC5$#GE5$#WE5$#KG5$#CH5$#SI5$#YL5$#[M5$#OO5$#U_6$#CC7$#Y`7$#Eb7$#Sb7$#Gc7$#IC8$#`G8$#WE9$#UH9$#CP9$#OQ9$#SR9$#^S9$#GW9$#KW9$#^M:$#ON:$#EO:$#^O:$#CW:$#QW:$#YW:$#b_:$#S`:$#Ka:$#Ya"
		+ ":$#QD;$#QE;$#SF;$#QK;$#YO<$#SR<$#[S<$#bb=$#Ic=$#MG>$#KH>$#CI>$#KJ>$#WL>$#`L>$#S^>$#b_>$#`a>$#Ma@$#ODA$#[EA$#MIA$#[JA$#KKA$#WKA$#^NA$#EOA$#CQA$#OTC$$#KPD$$#bPD$$#IQD$$#OQD$$#^QD$$#`RD$$#bRD$$#bWD$$#OEE$$#WEE$$#[ZE$$#M[E$$#O_E$$#[_E$$#K`E$$#Y"
		+ "`E$$#MEF$$#YEF$$#`SF$$#KTF$$#KWF$$#KXF$$#G[F$$#`IG$$#KJG$$#KKG$$#W`G$$#QGH$$#[GH$$#ESH$$#QXH$$#K[H$$#^RI$$#E[I$$#`_J$$#SaJ$$#CDK$$#GGK$$#MKK$$#bKK$$#KLK$$#KNK$$#bRK$$#SSK$$#EIL$$#QIL$$#bIL$$#QJL$$#OKL$$#KLL$$#QLL$$#MQL$$#SQL$$#^QL$$#EON$$#`"
		+ "PN$$#GNO$$#^NO$$#IPO$$#^bO$$#UcO$$#bFP$$#[IP$$#GMQ$$#CNQ$$#`NQ$$#CQQ$$#KSQ$$#W`Q$$#MaQ$$#QDR$$#`SR$$#[UR$$#[cR$$#CDS$$#KDS$$#bQS$$#O^S$$#GET$$#QET$$#YET$$#CaU$$#SaU$$#IJV$$#[SV$$#`SV$$#[VV$$#K^V$$#C_V$$#I_V$$#U_V$$#WDW$$#YFW$$#CGW$$#^GW$$#I"
		+ "RW$$#MUW$$#SUW$$#`aW$$#CbW$$#GcW$$#^QX$$#[TX$$#GUX$$#QYX$$#CZX$$#GZX$$#YZX$$#S]X$$#GUY$$#ENZ$$#WNZ$$#bPZ$$#KRZ$$#YRZ$$#KSZ$$#QSZ$$#`UZ$$#EVZ$$#EWZ$$#MWZ$$#EXZ$$#YYZ$$#UZZ$$#C[Z$$#W_Z$$#S`Z$$#Y`Z$N$#ca:%#Ja:W$#J%%#US4$%YS4[*%DF3%#T[2$#FF3$%T"
		+ "[2%'JF3&-V[2)#NE3$'XF3&#HE3$5ZF3-K$_b29%DH3%%c]2%#]]2$#Z]2$#R]2$#L]2$#J]2$#FH3$#F]2$#D]2$%JH3%#HH3$%FH3%#aG3$#_G3$+]G3(#XG3$#RG3$#aF3$#TF3$#LF3$%D]2%']E3&%HC3%#DC3$%Tc2%#Rc2$#ab2$#]b2'#`I1$#UR1$#MJ1$#OW5$#KJ1$#OL1$#IJ1$#U]D$$#bN1$#`J1$#MI1$"
		+ "#[[6$#G]5$#YT1H(#YS4$#QF9$#EW<$#SWG$<#cX3$%aX3%'_X3&#]X3$%ZX3%+XX3(#G]`$$#UEc$$#KJC%$#YSE%$#OXF%$#E^G%$#SFJ%$#bOL%$#WTM%$#E_O%$#[cP%$#QGR%$#GLS%$#^PT%&#GFM%%#C[0$#YC1$#Q[0$#SH5$#CD1$#SQ2$#^Z0$#KQ2$#Ma0$#SN3$#`J=$#CbA$#S^?$#YL=$#IWR$$#CL5$#M"
		+ "X<$#U]=$#QJ=$#YMF$$#UZ3$#KbB$#YCP$$#OOF$$#[D3$#bVF$$#^LD$$#SP6$#^`Q$$#^K2$#GP3$#UG@$#MYU$$#CJ1$#QR2$#CO?$#OY0$#S[0$#MY0$#bV8$#YW3$#GL3$#^Q7$#YN7$#QFE$$#KH1$#UDP$$#MM3$#[I6C$#_E$$#]E$$#ZE$$#XE$$%VE$%#TE$$#RE$$#PE$$#NE$$#LE$$#JE$$#HE$$#FE$$#D"
		+ "E$$#cD$$#aD$$#]D$$#ZD$$#XD$$-VD$)#RD$$#ND$$#JD$$#FD$$+cC$(#aC$$#_C$$-]C$))ZC$H^?P$%C%>%?#FHT%$#DHT%H'0%3a$%b$#$,&%'#JCH%$,%0#%%#RUU%&&%)6%7#JWU%$#aWU%$#XWU%$#DWU%$#JWU%%#FTU%$#VUU%$#LTU%$#C^$$2%3#c%$#HWU%$#RFH%$&%'#PYU%$2%3#DGV%$#NYU%(#NYU%"
		+ "2#_ZV%$#a[V%$#][V%$#H[V%$#%&#DPV%$#NMV%F>#LF%$#N%$#HRW%$#<-#ZPW%&%D%'b'c`N%SO6#RNY$$#]CL%$#RFX$$#XFY$$#HFH%$#HPX%$#DUU%$#XYO$$#ZYO$$#R_R%$#TVV$$#J[T%$#J`R%$#PTN%$#LMD%$#V[`$$#DP]$$#PX[$$#VD[$$#JKW$$#FTJ%$#VcH%$#]FG%$#TVE%$#XP^$$#a^V$$#TUR$$"
		+ "#TLX%$#P^U%$#TDJ%$#HSF%$#FR]$$#FSP$$#DaP%$#PVG%$#NX]$$#c_Z$$#ZHN%$#_W_$$#RS[$$#_HP%$#FDL%$#c_H%$#aEF%$#_HW$$#P^W%$#PZV%$#DHV%$#ZIM%$#_HJ%$#FUF%$#ZGD%$#HV`$$#aU]$$#VP]$$#RWX$$#NCT$$#V`Q$$#cVP$$#aMC%$#]_c$$#]]a$$#LZ^$$#XFV$$#DOP$$#XIZ$$#HIS%$"
		+ "#aFP%$#JQb$$#PO`$$#JQF%$#]JC%$#NKY$$#FHT$$#FJS%$#TQQ%$#TVJ%$#HZH%$#aFH%$#cDb$$#TTa$$#NST$$#cJV%$#RO`$$#RZV%$#T[V%$#VVc$$#T]a$$#PY^$$#JQT$$#VaY$$#ZKN%$#VXJ%$#aHZ$$#LUX%$#RZQ%$#_WO%$#VaE%$#FcD%$#ZGV%$#TIC%$#N^W%$#]_O%$#VXX%$#ZLI%$#DcL%$#RGb$$"
		+ "#R^U%$#_SS%$#ZID%$#LU^$$#LOZ$$#N_I%$#D`W$$#VQI%$#LJN%$#aK_$$#LaM%$#DDE%$#TOX%$#aCW%$#c^V%$#TRK%$#JLb$$#]S_$$#XMZ$$#a^V$$#VKV%$#_VU%$#_CS%$#NLP%$#__L%$#N[G%$#XHC%$#TaT$$#]TR$$#DRP$$#XNP$$#aQV%$#LOL%$#LDJ%$#XEX$$#VTP%$#acN%$#c[N%$#PRM%$#aIH%$"
		+ "#VGG%$#XSE%$#X`c$$#F^a$$#RU`$$#FJX$$#XM^$$#PZW$$#DHV$$#L[V%$#VRV%$#DQU%$#PPG%$#_P[$$#PRZ$$#TPP%$#_^O%$#TEN%$#PcI%$#RYb$$#FFF%$#JOX%$#cMT%$#H`Q%$#DcP%$#c[O%$#XcE%$#LWE%$#LDa$$#VY`$$#]ZV$$#ZNT$$#XIT$$#Z]S$$#VEX%$#RCC%$#HCW$$#cRT$$#RPO%$#JVX%$"
		+ "#DQW%$#_`Q%$#_ZQ%$#LEM%$#]_J%$#FcF%$#aZD%$#NO^$$#PWW$$#PFP$$#]VL%$#R]T$$#_VV%$#]GL%$#NaK%$#TKI%$#aUH%$#H`E%$#JJE%$#HYC%$#aNb$$#FZS$$#JIW%$#J^N%$#XXT$$#T^W%$#ZNQ%$#ZbH%$#]MX$$#]GP%$#LLO%$#H`K%$#JHF%$#NXT$$#J_V%$#a`U%$#VZQ%$#]`L%$#HLL%$#VVK%$"
		+ "#_RI%$#_aE%$#HCE%$#]Ia$$#RT[$$#PS[$$#]DW$$#RST$$#ZMV%$#FVH%$#c`U%$#_DG%$#PXE%$#Nc]$$#_WT$$#X]Q$$#JXP$$#]HL%$#VEI%$#_C`$$#ZUc$$#RPc$$#PYb$$#VVF%$#FYG%$#JMZ$$#]VX%$#RO_$$#L`V%$#TcV%$#XXP%$#aUN%$#]Ub$$#aJR%$#PQI%$#FXL%$#ZOX$$#Z_[$$#Z_T$$#aJ[$$"
		+ "#RVP%$#ZOW%$#]GU%&#N_S%%#_]L%&#PFW%$#ZQF%$#]WD%$#ZPC%$#XNC%$#LNC%$#ZKC%$#NOT$$#aXb$$#DIa$%#_C^$%#VUZ$&#]bW$$#TUW$'#XVS$$#aUS$$#JSS$$#TJQ$$#cWW$$#RZT$$#FKX%$#VWW%$#LQW%$#VYV%$#cWV%$#JQV%$#TLU%$#DFU%$#c`T%$#TcS%$#F]S%$#PaQ%$#_`Q%$#T^O%$#NPO%$"
		+ "#DNO%$#_GO%$#FRM%$#cHM%$#F_L%$#a_K%$#_OI%$#ZEI%$#LUH%$#VPG%$#_DG%$#REF%$#V_C%$#_SC%$#JSC%$#NSC%$#aRC%$#VRC%$#JRC%$%LOC%%#JDC%$#Jac$$#NLc$$#HIb$$#aGb$$#RDb$$#RQa$$#NHa$$#aI`$$#Jb_$$#Lb_$$#RC_$$#cW[$$#XO[$$#DYZ$$#VUZ$$#D]Y$$#]XY$$#cMX$$#aEX$$"
		+ "#L[T$$#VIT$$#aET$$#NcO%$#GKG($#LH`$&#VGY%$#ZNW%$#VSW%$#HRX%$#aUW%$#LRW%$#a^V%$#]ZV%$#XPU%$#JUU%$#DQU%$#TLU%$#FET%$#V`S%$#VVS%$#XUS%$#_DS%$#TXR%$#c^P%$#V^P%$#XTP%$#RPP%$#_^O%$#TVO%$#cZO%$#XRO%$#VUO%$#TLO%$#RHO%$#TON%$#FJN%$#]FN%$#VVM%$#]DM%$"
		+ "#XZL%$#RZL%$#_VL%$#ZTJ%$#ZPJ%$#NXI%$#]_H%$#_`H%$#RZH%$#]JH%$#_UG%$#NRD%$#TIG%$#cbF%$#NZF%$#cEF%$#Z]E%$#RYE%$#PKE%$#NKE%$#ZaD%$#Z`D%$#J_D%$#aXD%$#VYD%$#aaC%$#Xcc$$#]Qc$$#HFc$$#JXb$$#ZNb$$#HZa$$#]Ma$$#DY_$$#LO_$$#ZV]$$#LZ[$$#DV[$$#FU[$$#VcZ$$"
		+ "#F`Z$$#cbZ$$#X_Z$$#a_Z$$#DaZ$$#N[Z$$#NVZ$$#T_Y$$#V[X$$#DHX$$#XUW$$#aGW$$#VGU$$#JbT$$#FZT$$#_QT$$#XOT$$#cNT$$#DLT$$#X_R$$#FVP$$#YZY'$#KZY'$#KS`'$#LVc%$#XNa%$#XLa%$#KZN($#WcS($#[cD)$#L]P$$#XWP$J%#_V^&$#DX^&$%aW^&%'TW^&&#aV^&$#_V^&$#_Ra&J$#aP^"
		+ "&$#cP^&$#PP^&$#RP^&$#TP^&$#VP^&$#RP^&$#TP^&$#VP^&$#XP^&$#VP^&$#XP^&$#ZP^&$#]P^&$#JQ^&$#LQ^&$#NQ^&$#PQ^&$#HQ^&$#JQ^&$#LQ^&$#NQ^&$#]Q^&$#_Q^&$#aQ^&$#cQ^&$#NO^&$#PO^&$#RO^&$#TO^&$#RO^&$#TO^&$#VO^&$#XO^&$#_Q^&$#aQ^&$#cQ^&$#DR^&$#HR^&$#JR^&$#LR^"
		+ "&$#NR^&$#JR^&$#LR^&$#NR^&$%PR^&%#RR^&$#TR^&$#VR^&$#LR^&$#NR^&$#RR^&$#TR^&$#RR^&$#TR^&$#cR^&$#DS^&$#FR^&$#HR^&$#XR^&$#ZR^&$#LQ^&$#NQ^&$#PQ^&$#RQ^&$#HQ^&$#JQ^&$#LQ^&$#NQ^&$#HQ^&$#JQ^&$#LQ^&$#NQ^&$#TQ^&$#VQ^&$#XQ^&$#ZQ^&$#JQ^&$%LQ^&%#NQ^&$#PQ^"
		+ "&$#RQ^&$#JQ^&$%LQ^&%#NQ^&$#PQ^&$#RQ^&$#ZQ^&$#]Q^&$#_Q^&$#aQ^&$#ZP^&$%]P^&%#_P^&E$#NU^&$#PU^&$#RU^&$#TU^&$#cS^&$#DT^&$#HT^&$#JT^&$#HT^&$#JT^&%#HT^&$#JT^&$#XT^&$#ZT^&$#TT^&$#VT^&$#JT^&$#LT^&$#NT^&$#PT^&$#a]^&$#c]^&6#cU^&$#DV^&$#FV^&$#HV^&T3#J"
		+ "bb&$#cCJ&%%Tab&%#Jcb&$#Pab&$%DCJ&=#]DR&$#aDR&$#Jab&$#Lab&$%]Cc&%#Z_b&$#X_b&$%LEJ&%%XEJ&%%HFJ&%%PFJ&%)LFJ&)#Zbb&$#Xbb&(#_bb&$#abb&$#cbb&$#JEc&$#cGJ&&#TDc&$#XDc&$#PDc&$#NFc&$#JGR&$%DFc&%#cab&$#aab&$%TGJ&%#ZFc&$#VFc&$%PFc&%#NFc&$#REc&$#PEc&$#T"
		+ "Ec&%#ZCc&$%LGc&%#XEc&8%aH`&%%cH`&%%DI`&%%FI`&%%HI`&%#JI`&$#LI`&$%NI`&%%PI`&%#RI`&$#TI`&$%VI`&%%XI`&%#ZI`&$#]I`&$%_I`&%#aI`&$#cI`&$%DJ`&%#FJ`&$#HJ`&$%JJ`&%#LJ`&$#NJ`&$%PJ`&%#RJ`&$#TJ`&$%VJ`&%%XJ`&%%ZJ`&%%]J`&%%_J`&%#aJ`&$#cJ`&$%DK`&%#FK`&$#H"
		+ "K`&$%JK`&%#LK`&$#NK`&$%PK`&%#RK`&$#TK`&$%VK`&%#XK`&$#ZK`&$%]K`&%#_K`&$#aK`&$%cK`&%#DL`&$#FL`&$%HL`&%#JL`&$#LL`&$#NL`&$#cK`&$#DL`&$#FL`&$%HL`&%#JL`&$#LL`&$%NL`&%#PL`&$#RL`&$%TL`&%#VL`&$#XL`&$%ZL`&%#]L`&$#_L`&$%aL`&%#cL`&$#DM`&$%FM`&%#HM`&$#J"
		+ "M`&$%LM`&%%NM`&%%PM`&%#RM`&$#TM`&$#VM`&0b$cPc&C$U$cNc&=I%cPc&G$%VaM&%#HVc&$%NXJ&%#HYJ&$#VIJ&$#JJJ&$#NOJ&$#LOJ&$#JOJ&$#HOJ&$#FOJ&$#TKJ&$#RKJ&$#PKJ&$#ZMJ&$#JJJ&$#aOJ&$#_OJ&$#]OJ&$#ZOJ&$%XOJ&%#VOJ&$#TOJ&$#ROJ&$#POJ&$#NOJ&$#LOJ&$#JOJ&$#HOJ&$#FO"
		+ "J&$#DOJ&$#cNJ&$#_NJ&$#]NJ&$#ZNJ&$-XNJ&)#TNJ&$#PNJ&$#LNJ&$#HNJ&$+DNJ&(#cMJ&$#aMJ&$-_MJ&)#]MJ&$#VMJ&$%LSJ&&%DMZ&%#TcY&$#FMZ&$%TcY&%'JMZ&&-VcY&)#NLZ&$'XMZ&&#HLZ&$5ZMZ&0-DIZ&+-HIZ&+-LIZ&+'PIZ&)%_Vc&%#NVc&%#_Vc&$#cVc&$#]VR&%#NQP&$)THR&'#]GP&$#HE"
		+ "P&UC$Q%S%S(I%S%C)7Q%/?Q%3/Q%+%Q%P2%DNE'%#]LF'$#XQE'$#FVE'%#JQE'$#FEQ$$#JQE'$#NQE'$%LVE'%#ZcW&$#NVE'$#DVE'$#PQE'$#]UE'$#cUE'$#HVE'$#TRE'$#_IF'$#VRE'$#cUE'$#JTE'$%aQE'%#aUE'$#SYN&$#aCS$$#cUE'$#OYN&$#FTE'$#MYN&$#VMF'$%]UE'%#JVF'$#ZUE'$#EYN&$%X"
		+ "UE'%#VUE'$#HSE'$#NSE'$#NGQ$$#PSE'$#PUE'$#aVP&%#HUE'$%FTE'%#]TE'$'NcE'&#EXN&$#KYN&$#JVE'$%NUE'%#cTE'$#[WN&DI$G&C'S)M$C%S^%b$C%CP8b$C%C&S$Y$YT:U$LJI*=5cNI*S[$U$a]L*=U$T_L*=U$HaL*=/]bL*+E$]bL*5U$PCM*=U$DEM*=&XFM*&#XFM*&#XFM*&%XFM*')XFM*(1XFM*+"
		+ ")LHM*(&LHM*&-LHM**7LHM*.U$aIM*=U$TKM*=%HMM*&)HMM*)1HMM*,/HMM*+U$]NM*=%PPM*&)PPM*(+PPM*)#PPM*'/PPM*+U$DRM*=U$XSM*=U$LUM*=U$aVM*=U$TXM*=U$HZM*=U$][M*=U$P^M*=U$D`M*=U$XaM*=U$LcM*=U$aCN*=U$TEN*=#HZM*$#_IM*&C$PRL*4#DSL*$/PRL**#VN^)$C$DTL*4#cSL*$"
		+ "/DTL**#TP^)$#PUL*$#LUL*$#JUL*$#TTL*$#aTL*$#DUL*$C$DVL*4#XVL*$/DVL**#JR^)$C$XWL*4#VWL*$/XWL**#HT^)$#DYL*$#aXL*$#_XL*$#HXL*$#TXL*$#XXL*$C$XYL*4#LZL*$/XYL**#_U^)$C$L[L*4#J[L*$/L[L**#]W^)$#X]L*$#T]L*$#R]L*$#][L*$#H]L*$#L]L*$C$L^L*4#a^L*$/L^L**#"
		+ "RY^)$C$a_L*4#__L*$/a_L**#P[^)$#LaL*$#HaL*$#FaL*$#P`L*$#]`L*$#a`L*$C$aaL*4#TbL*$/aaL**#F^^)$C$TcL*4#RcL*$/TcL**#D`^)$#aCM*$#]CM*$#ZCM*$#DCM*$#PCM*$#TCM*$#]bL*$#_bL*&5_]N*-5R^N*-5F_N*-5Z_N*-5N`N*M^$#%+&%(#%'#%:*%-0%_%'N*&#]YQ*$#TND*$#FHR*$#FO"
		+ "R*$#abQ*$#HLR*$#ZFR*$#P+$#V,$#c[Q*$#XHD*$#Z,$#_FR*$#DYQ*$%N^Q*%#L.$#R/$#ZXQ*$#XGD*$#R.$#T/$#HXQ*$#]GD*$#HQD*$#TQD*$#HQD*$#ZYQ*$#PYQ*$%aVQ*%#_`Q*$'Z_Q*&%XEQ*%#JJD*$#DI`'$#cID*$#_ID*$#XID*$#FJR*$#FIR*$#PHR*$#]XQ*$#DHR*$#N2T$3ccP*,'acP*&7_cP*."
		+ "#ZcP*$%XcP*%#D``'$#FZP*$#NcP*$#LcP*$#LYP*$#c]P*$#D[P*$3DEQ*,%cDQ*%%_DQ*%#]DQ*$-ZDQ*)%XDQ*%#NaP*$#FDQ*$#JDQ*$#XCQ*$#c_P*$#XDa'$#Z_P*VG%E%G%CK$%TaV*%#NaV*$#JaV*%#]_V*$#JaV*$#VaV*$#DaV*$#a_V*$)P`V*'#XaV*$#NaV*$#a`V*$#ZaV*$#c`V*$#FbV*$#caV*$%Xb"
		+ "V*%#TbV*$#RbV*$#HbV*$#FbV*$#DbV*$#_^V*$#HYV*$#]ZV*$#c^V*%#TcV*$#NcV*%#]aV*&#VcV*%#aaV*$)PbV*'#XcV*$#NcV*$#abV*$#ZcV*$#cbV*%#ccV*$%XCW*%#TCW*%#HCW*%#DCW**#NDW*(#VDW*%#acV*%&PCW*&#XDW*$#NDW*%#ZDW*$#cCW*%#cDW*&#TEW*%#HEW*%#DEW*%#H^V*%#cbV*%#TF"
		+ "W*$#NFW*%#]DW*&#VFW*$#DFW*$#aDW*$&PEW*&#PEW*$#XFW*$#NFW*$#aEW*$#ZFW*$#cEW*%#cFW*$%XGW*%#TGW*%#HGW*$#FGW*$#DGW*$#_CW*%#]aV*%%THW*%#NHW*$#JHW*$%]FW*%#JHW*$#VHW*$#DHW*$#aFW*%'PGW*&#XHW*$#NHW*$#aGW*$#ZHW*$#cGW*$#FIW*$#cHW*$%XIW*%#TIW*$#RIW*$#HI"
		+ "W*$#FIW*$#DIW*)#TJW*$#NJW*$#JJW*%#]HW*$#JJW*$#VJW*$#DJW*$#aHW*%'PIW*&#XJW*$#NJW*$#aIW*$#ZJW*$#cIW*$#FKW*$#cJW*$%XKW*%#TKW*$#RKW*$#HKW*$#FKW*$#DKW*S6#RO[*$#VN[*'U$aO[*U)#]WC*1#L`J)$#VNN)$#NGR)$#ZWC*$#R[T)$#XRO)$#HFW($#_QO)$#JZT)$#TcH)$#TRC)$"
		+ "#FKI)$#a`R)$#DLL)$#DLS)$#aII)$#HCS)$#aP^($#HSb($#VZU($#JVO)$#ZbQ)$#FTD)$#F]J)$#HPJ)$#TEU)$#DEU)$#DbS($#NGM)$#ccT)$#XFR)$#RUJ)$#cNU($#_aJ)$#DN`($#T__($#ZER)$#L_D)$#]UH)$#aUH)$#LSb($#P`R)$#JKQ)$#_QS(8#TNL)$#FIR)cO%5c_a*SCc$#H`W-$#T`W-$#D`W-$#"
		+ "DQ_&$#JMW-$#PHW-$#XGW-$#LCW-$#_[V-$#cYV-$#HUV-$#ZVV-$#_YD.$#Ha[&$#DOV-$#XNV-$#ZMV-$#VLV-$#NR]&$#VXD.$#]MV-$#RKV-$#XO]&$#cJV-$#JJV-$#]WW-$#_IV-$#NIV-$#]FV$$#REV-$#XDV-$#cVD.$#LbU-$#XaU-$#c^U-$#Z^U-$#aSD.$#_XU-$#]XU-$#HWU-$#_UU-$%JUU-%#JTU-$#"
		+ "HQU-$#ZPU-$#JPU-$#ZNU-$#HNU-$#FNU-$#HNU-$#JNU-$#RCZ&$#L`F-$#ZIU-$#RHU-$#LPY&$#_GU-$#TGU-$#LFU-$#_]T-$#LCU-$#NcT-$#PaT-$#_]T-$#XWT-$#FVT-$#cQT-$#DQT-$#DOT-$#FOT-$#_MT-$#]LT-$#NLT-$#RKT-$#LVS-$#NGT-$#NVS-$#]cS-$#XaS-$#TGV-$#HYR-$#JKS-$#aHS-$#"
		+ "PGS-$#VOS-$#JES-$#NES-$#Z^R-$#LZT&$#RYR-$#JYR-$#NXR-$#HWR-$#ZVR-$#]RR-$#R_S&$#PZS&$#NJR-$#RGR-$#]FR-$#]KR-$#ccQ-$#TZC.$#ZYC.$#DYQ-$#ZUQ-$#]UQ-$#JMR&$#VMQ-$#NLQ-$#RKQ-$#]JQ-$#TXQ&$#HJQ-$#]IQ-$#DUO-$#HHQ-$#LRC.$#PDQ-$#VCQ-$#T_P-$#]bP-$#PLP&$#"
		+ "TVP-$#PLP&$#cSP-$#JTP-$#JSP-$%cLP-%#JHC.$#PKP-$#]HP-$#TGP-$#_DP-$#NEC.$#NSN&$#_CC.$#XaO-$#TaO-$#PaO-$#J`O-$#]RM$$#F]O-$#cXM&$#DYM&$#FL_,$#FZO-$#HZO-$#a`c-$#aaE&$#_NN%$#PVO-$#aUO-$#R_c-$#FSO-$#cOO-$#POO-$#NMO-$#aDO-$#PYc-$#N[c-$#aCO-$#c`K&$#"
		+ "_aN-$#_XN-$#XXN-$#VXN-$#]XN-$#cUN-$#]TN-$#VRN-$#TSN-$#aRN-$#DPN-$#_NN-$#XNN-$#FMN-$#RLN-$#PHN-$#JCN-$#FbM-$#PYM-$#Z^I&$#ZZM-$#__M-$#HXM-$#TVM-$#TPM-$#]OI&$#]LM-$#XRM-$#RTM-$#JLc-$#VHM-$#NGM-$#REM-$#aGM-$#XHc-$#TZL-$#]XL-$#cNG&$#RQL-$#JaK-$#"
		+ "JKL-$#L_b-$#_FL-$#R`b-$#]bb-$#cVV-$#_VV-$#JaK-$#TFL-$#TE`,$#_R^-$#D`K-$#__K-$#T_K-$#]ZK-$#T[K-$#VTE&$#L]b-$#LQK-$#XXK-$#aKK-$#]HK-$#NJE&$#NHK-$#NOK-$#FaJ-$#VWb-$#N^J-$#NWJ-$#cRJ-$#HGJ-$#TGD&$#FDJ-$#NPb-$#_`I-$#TGC&$#]]I-$#JMb-$#D[I-$#LXI-$%"
		+ "XVI-%#VIc%$#]bP&$#acb%$#ZMI-$#aFb%$#]FI-$#cEI-$#PLI-$#TbH-$#F`H-$#V[H-$#D`H-$#V]H-$#Z[H-$#cZH-$#Rba%$#HaH-$#TPH-$#XLH-$#Paa-$#cFH-$#LGH-$#ZFa%$#LTH-$#D^G-$#F_`%$#H[`%$#ZWG-$#VPG-$#NRG-$#VRG-$#cZa-$#]OG-$#XLG-$#FMG-$#]IG-$#Nc]&$#PaF-$#VN_%$#"
		+ "F[F-$#JZ^%$#RRF-$#ZQF-$#FPF-$#XT]%$#JMF-$#cKF-$#Dc[%$#HT[%$#_^E-$#_]E-$#_Ja-$#N[E-$#JJa-$#LJa-$#PQE-$#HPE-$#aNE-$#ZME-$#RIE-$#RDa-$#cCE-$#aRY%$#RcD-$#LMY%$#R`D-$#V]N&$#VUD-$#V]W%$#J[W%$#TRW%$#FW`-$#PV`-$#ZGD-$#_GW%$#cGW%$#VEW%$#DDW%$%PED-%#"
		+ "RED-$#_cC-$#cS`-$#a_C-$#LS`-$#NN`-$#cUU%$#cRC-$#HOC-$#JKC-$#_I`-$#ZUT%$#]cc,$#VNT%$#cKT%$#P`c,$#ZYc,$#TE`-$#TTc,$#cSc,$#ZSc,$#caR%$#NNR%$#PNR%$#DJc,$#_X_-$#N_Q%$#Z]b,$#V]b,$#]V_-$#LQQ%$#JLb,$#PO_-$#cJb,$#NKb,$#VIb,$#LbO%$#TCb,$#ZI_-$#P^a,$#"
		+ "]Ya,$#XUa,$#]F_-$#VWN%$#ZUN%$#XD_-$#ZLN%$#Zc`,$#TFN%$#Hb`,$#aZ`,$#LZ`,$#DMM%$#THM%$#]T`,$#NaL%$#aS`,$#DEF&$#Z^^-$#cO`,$#cJ`,$#TZ^-$#PG`,$#DPR-$#caK%$#HaK%$#NcE&$#_bE&$#V[_,$#R[_,$#abW,$#HU^-$#_R_,$#LS_,$#JR_,$#aPV-$#FQ_,$#DQ_,$#RP_,$#cM_,$#"
		+ "XHJ%$#HN_,$#ZJ_,$#PF_,$#_b^,$#TJ_,$#ca^,$#P_^,$#RW^,$#]G_,$#Pa^,$#Na^,$#P`^,$#_YI%$#VFI%$#DPI%$#ZJ^-$#PN^,$#NN^,$#JL^,$#DbE%$#RG^,$#DKH%$#DH^-$#_G^-$#acG%$#aPG%$#PG^-$#HY],$#RX],$#_W],$#]W],$#_S],$#cU],$#XM],$#RP],$#FG],$#JL],$#FH],$#RF],$#"
		+ "Rb]-$#aa[,$#c_[,$#T`]-$#HY[,$#DY[,$#_XD%$#aQ[,$#TQ[,$#H]]-$#aO[,$#aSE.$#]TC%$#NIC%$#aS]-$#PS]-$#aUZ,$#HQZ,$#PGZ,$#]ZY,$#XUb$$#TUY,$#JTY,$#XNY,$#cHY,$#TMa$$#La[&$#aCY,$#aDY,$#ZbX,$#aR[&$#VSX,$#PMX,$#_C^$$#Jc]$$#_WW,$#FRW,$#HPW,$#PN]$$#XOW,$#"
		+ "a^V,$%DTV,%#_YV,$#FcU,$#PaU,$#HcY$$#HIU,$#VH[-$#TFU,$#VJY$$#ZC[-$#cUT,$#FGQ-$#FPT,$#DNW$$#]aV$$#V[Z-$#H[Z-$#VDT,$#DcU$$#VWZ-$#PYU$$#HcS,$#JcS,$#PaS,$#XGU$$#cTS,$#cOZ-$#XPS,$#_HS,$#JGS,$#TCS,$#VFZ-$#TPR$$#RRR,$#X`Q,$#aSQ,$#aVY-$#DUY-$#RMQ,$#"
		+ "FWO$$#TTY-$#]SO$$#LCO$$#H[N$$#VXP,$#cNY-$#_TP,$#VTP,$#JTP,$#XSP,$#LSP,$#DQP,$#]DM$";

	static inline final MULTI =
		"K(%C$K;*%C$G;(%C$D;'%C$J<'&T$GE+W$$&T$GE+U$$&V$GE+W$U&%L&J;%%L&M&$%L&M&/%O&Z($%O&Z(,%`8Q&_&%G&b.$%G&b.$%G&b.$%O&M&$%O&M&$%O&M&$%Q&M&$%Q&M&$%Q&M&H$%G&^&$%G&^&$%G&^&H*%C$I;$%C$J;$%C$M;$%C$K<$%C$F;$%C$N;J&%K;D;Y$%C$]@-%C$D;$&C$K;D;E3%HN$EO$Q*%"
		+ "JT$WV$$%KU$WV$$%JY$WV$$%MU$WV$C:%XK%`L%$%YK%`L%$%ZK%`L%$%`K%`L%$%DL%`L%$%EL%`L%$%NL%`L%$%RL%`L%a&%DP%`P%$%EP%`P%%%RP%`P%W%%UT%`T%&%[T%`T%F$%YS%`T%$%ZS%`T%$%`S%`T%&%NT%`T%b*%D]%`]%$%E]%`]%Y9%PU&UT&C'%PY&UX&L$%NX&]W&$%NX&DX&I&%E^&Za&-%O^&Za&("
		+ "%T^&Za&(%Y^&Za&(%_^&Za&0%C^&Xa&-%T_&U_&%%T_&W_&$%Ua&C`&$&Ua&T_&C`&$%Va&C`&$&Va&T_&C`&+%T_&C`&5%U`&Za&-%``&Za&(%Da&Za&(%Ia&Za&(%Na&Za&0%S`&Xa&DZ&%D&b8I*%C[*]@$%D[*]@$%E[*]@$%F[*]@$%G[*]@$%H[*]@$%I[*]@$%J[*]@$%C[*]@$%D[*]@$%E[*]@$%F[*]@$%G[*]"
		+ "@$%H[*]@$%I[*]@$%J[*]@$%C]*]@$%D]*]@$%E]*]@$%F]*]@$%G]*]@$%H]*]@$%I]*]@$%J]*]@$%C]*]@$%D]*]@$%E]*]@$%F]*]@$%G]*]@$%H]*]@$%I]*]@$%J]*]@$%C_*]@$%D_*]@$%E_*]@$%F_*]@$%G_*]@$%H_*]@$%I_*]@$%J_*]@$%C_*]@$%D_*]@$%E_*]@$%F_*]@$%G_*]@$%H_*]@$%I_*]@$"
		+ "%J_*]@&%S_*]@$%T@]@$%O@]@&%Ya*]@(%T@]@$%C$V;%%C$V;$%C$E=$&C$K;E=$%W_*]@$%Z@]@$%Q@]@&%Ib*]@(%Z@]@$&C$V;C;$&C$V;D;$&C$V;E=1&C$W;C;$&C$W;D;$&C$W;E=1&C$K;C;$&C$K;D;'%`_*]@$%LA]@$%QA]@&%Yc*]@(%LA]@$%C$D;$%C$W;<%C$V<?%UD+UD+$&UD+UD+UD+%%XD+XD+$&X"
		+ "D+XD+XD+(%D$D$%%C$H;,%c$c$$%c$D$$%D$c$1'UD+UD+UD+UD+T%%U&V&[%&D&R$F&$&D&R$V&%%S(F&%&F&R$R&$&F&R$X&&%S(I&0%Q&R&-%V&P&$&W&H&O&$%W&P&<&I&D&[&8&T$GE+Z$$&T$GE+]$$'T$GE+T$S$$&T$GE+V$$&U$GE+V$$&T$GE+X$$&U$GE+X$$&V$GE+X$$&W$GE+X$$&T$GE+Y$$&X$GE+Y$$"
		+ "&T$GE+[$$&V$GE+[$$&X$GE+[$$&Z$GE+[$$%T$GE+%%L&L&$&L&L&L&$%L&Y&%%Y&L&$&Y&L&L&$'Y&L&L&L&$%L&[&%%[&L&$&[&L&L&)%L&L&$&L&L&L&$%L&Y&%%Y&L&$&Y&L&L&$'Y&L&L&L&$%L&[&%%[&L&$&[&L&L&1&S$GE+V$F(%NT+NT+$&NT+NT+NT+%%QT+QT+$&QT+QT+QT+]4%T$S$$%T$T$$%T$U$$%T"
		+ "$V$$%T$W$$%T$X$$%T$Y$$%T$Z$$%T$[$$%T$]$$%U$S$$&K$T$L$$&K$U$L$$&K$V$L$$&K$W$L$$&K$X$L$$&K$Y$L$$&K$Z$L$$&K$[$L$$&K$]$L$$'K$T$S$L$$'K$T$T$L$$'K$T$U$L$$'K$T$V$L$$'K$T$W$L$$'K$T$X$L$$'K$T$Y$L$$'K$T$Z$L$$'K$T$[$L$$'K$T$]$L$$'K$U$S$L$8&K$D&L$$&K$E"
		+ "&L$$&K$F&L$$&K$G&L$$&K$H&L$$&K$I&L$$&K$J&L$$&K$K&L$$&K$L&L$$&K$M&L$$&K$N&L$$&K$O&L$$&K$P&L$$&K$Q&L$$&K$R&L$$&K$S&L$$&K$T&L$$&K$U&L$$&K$V&L$$&K$W&L$$&K$X&L$$&K$Y&L$$&K$Z&L$$&K$[&L$$&K$]&L$$&K$^&L$ZM$'NT+NT+NT+NT+K&&^$^$a$$%a$a$$&a$a$a$I&%aY-"
		+ "[<cP$%C$]G/$%C$^G/&%KG/MG/C&%VH/KI/D+&K$CK'L$$&K$EK'L$$&K$FK'L$$&K$HK'L$$&K$IK'L$$&K$JK'L$$&K$LK'L$$&K$NK'L$$&K$OK'L$$&K$QK'L$$&K$RK'L$$&K$SK'L$$&K$TK'L$$&K$UK'L$$&K$CCN$L$$&K$[GO$L$$&K$GZO$L$$&K$`_P$L$$&K$KQQ$L$$&K$WCR$L$$&K$OHS$L$$&K$GMT$"
		+ "L$$&K$S`T$L$$&K$KDV$L$$&K$WVV$L$$&K$CIW$L$$&K$O[W$L$$&K$[MX$L$$&K$`JU$L$$'K$GTT$GCU$L$$'K$GTT$GYX$L$%&K$CS6L$$&K$OW6L$$&K$LS6L$$&K$_Y8L$$&K$WW6L$$&K$PN7L$$&K$FS6L$$&K$NN7L$$&K$aU6L$$&K$D^7L$$&K$K[<L$$&K$NF?L$$&K$WD>L$$&K$K]<L$$&K$TQG$L$$&K$"
		+ "c[8L$$&K$HR<L$$&K$MD=L$$&K$L[<L$$&K$bLAL$$&K$PC8L$$&K$]V?L$$&K$DHF$L$$&K$aMAL$$&K$WX7L$$&K$FZ6L$$&K$`F8L$$&K$I_9L$$&K$FZ@L$$&K$D[6L$$&K$JIF$L$$&K$W^7L$$&K$PNAL$$&K$T[6L$$&K$MRC$L$$&K$VRC$L$0&S&W&H&$%U$T$$%U$U$$%U$V$$%U$W$$%U$X$$%U$Y$$%U$Z$$"
		+ "%U$[$$%U$]$$%V$S$$%V$T$$%V$U$$%V$V$$%V$W$$%V$X$@%[DV$CJN$$%`JU$[^T$W$%V$Y$$%V$Z$$%V$[$$%V$]$$%W$S$$%W$T$$%W$U$$%W$V$$%W$W$$%W$X$$%W$Y$$%W$Z$$%W$[$$%W$]$$%X$S$$%T$K[<$%U$K[<$%V$K[<$%W$K[<$%X$K[<$%Y$K[<$%Z$K[<$%[$K[<$%]$K[<$&T$S$K[<$&T$T$K[<$"
		+ "&T$U$K[<$%K&J&$&H&U&J&$%H&Y&$&O&W&G&S$%GZ6OG8$'EH/TI/`J/KI/$'EH/NJ/XI/DH/$'EH/VJ/^I/EH/$&EH/`J/NJ/$'GH/NI/VJ/SH/$&GH/VJ/DI/$&IH/LH/VJ/$(KH/]H/RH/`J/LI/$'KH/`J/NH/`J/$&MH/VJ/]H/$&MH/`J/CJ/$&NH/GH/MJ/$'NH/LJ/FI/KI/$'NH/PJ/MJ/`J/$&OH/PJ/VJ/$&O"
		+ "H/VJ/bI/$%QH/OH/$&QH/NI/`J/$'PH/HJ/MJ/`J/$'QH/NJ/CI/`J/$%PH/PJ/$(PH/PJ/SH/LJ/CJ/$)PH/PJ/DJ/`J/KI/NJ/$(PH/PJ/RJ/FI/KI/$&SH/LJ/CJ/$(SH/LJ/CJ/KI/VJ/$(RH/NJ/`H/GH/PJ/$'RH/PJ/`J/PI/$&TH/`J/]H/$&VH/NJ/MI/$&VH/`J/aI/$'XH/GH/RH/NJ/$(XH/VJ/DI/`J/CJ/"
		+ "$'ZH/MJ/VJ/SH/$&_H/VJ/DI/$&_H/VJ/KI/$&CI/`J/]H/$%JI/ZH/$%LI/NJ/$%KI/VJ/$%MI/QI/$&QI/FI/KI/$&RI/GH/GI/$(TI/`J/_H/VJ/KI/$&TI/`J/GI/$'SI/`J/OJ/NJ/$(WI/EH/]H/KI/NJ/$&WI/RH/NJ/$%WI/VH/$%VI/NJ/$(XI/DH/LJ/FI/LI/$'XI/FH/`J/KI/$(YI/FI/ZH/JH/NJ/$&XI/"
		+ "LJ/VJ/$([I/RH/cH/`J/NJ/$%^I/aH/$&^I/NI/UI/$&[I/NJ/GI/$&^I/VJ/]H/$&^I/`J/[H/$&]I/`J/cH/$'aI/GH/VJ/KI/$&`I/NJ/KI/$%_I/VJ/$&aI/VJ/LI/$&_I/`J/NJ/$&_I/`J/VJ/$'bI/GH/RH/PJ/$&bI/GH/NJ/$&bI/FI/RI/$&bI/NJ/RH/$(bI/VJ/ZH/JJ/VJ/$'cI/RH/PJ/VJ/$%cI/MJ/$("
		+ "cI/MJ/SI/`J/NJ/$%DJ/OH/$'DJ/OH/KI/VJ/$'DJ/`J/KI/NJ/$&GJ/`J/LI/$&GJ/`J/NJ/$&IJ/EH/VJ/$'MJ/FI/KI/NJ/$%MJ/LJ/$&NJ/WI/`J/$'NJ/`J/YI/NJ/$%OJ/CJ/$(OJ/VJ/KI/UH/VJ/$&RJ/FI/KI/$%S$]H?$%T$]H?$%U$]H?$%V$]H?$%W$]H?$%X$]H?$%Y$]H?$%Z$]H?$%[$]H?$%]$]H?$&T"
		+ "$S$]H?$&T$T$]H?$&T$U$]H?$&T$V$]H?$&T$W$]H?$&T$X$]H?$&T$Y$]H?$&T$Z$]H?$&T$[$]H?$&T$]$]H?$&U$S$]H?$&U$T$]H?$&U$U$]H?$&U$V$]H?$&U$W$]H?$&K&S&D&$%G&D&$%D&X&$&E&D&U&$%R&Y&$%S&F&$%G&P&$&G&P&U$$&G&P&V$$%L&X&$%VV:SS;$%PT<OG8$%JL9F_=$%QS<_H>$'MD=R[:"
		+ "^[6bLA$%S&D&$%Q&D&$%`@D&$%P&D&$%N&D&$%N&E&$%P&E&$%J&E&$&F&D&O&$'N&F&D&O&$%S&I&$%Q&I&$%`@I&$%`@J&$%P&J&$%N&J&$%K&^&$&N&K&^&$&P&K&^&$&J&K&^&$&W&K&^&$%`@O&$%P&O&$%G&O&$%N&O&$%I&P&$%Q&P&$%`@P&$%P&P&$%F&P&$%N&P&$&P&P&U$$&F&P&U$$%P&U$$&N&P&U$$&P&"
		+ "P&V$$&F&P&V$$%P&V$$&N&P&V$$&P&XS+V&$'P&XS+V&U$$%S&D&$&N&S&D&$&P&S&D&$&J&S&D&$&U&D&G&$(U&D&G&XS+V&$)U&D&G&XS+V&U$$%S&V&$%Q&V&$%`@V&$%P&V&$%S&Y&$%Q&Y&$%`@Y&$%P&Y&$%N&Y&$%P&Y&$%S&Z&$%Q&Z&$%`@Z&$%P&Z&$%N&Z&$%P&Z&$%N&LA$%P&LA%%E&T&$%F&F&$%F&G&$'"
		+ "F&XS+N&J&%%G&E&$%J&]&$%K&D&$%K&S&$%L&Q&$%N&N&$%N&P&$%N&W&$%O&P&$%O&Q&$&O&R&J&$%O&[&$%P&E&$&P&L&O&$&P&R&O&$%S&K&%&S&S&P&$%S&U&$%V&U&$%V&Y&$%Z&E&$&Y&XS+P&$&D&XS+P&$%T$HR<$%U$HR<$%V$HR<$%W$HR<$%X$HR<$%Y$HR<$%Z$HR<$%[$HR<$%]$HR<$&T$S$HR<$&T$T$H"
		+ "R<$&T$U$HR<$&T$V$HR<$&T$W$HR<$&T$X$HR<$&T$Y$HR<$&T$Z$HR<$&T$[$HR<$&T$]$HR<$&U$S$HR<$&U$T$HR<$&U$U$HR<$&U$V$HR<$&U$W$HR<$&U$X$HR<$&U$Y$HR<$&U$Z$HR<$&U$[$HR<$&U$]$HR<$&V$S$HR<$&V$T$HR<$&J&D&O&D[T$%I&I&$%I&L&$%I&O&$&I&I&L&$&I&I&O&$%V&W&$%V&W&0"
		+ "%WN$YN$$%WN$HN$$%WN$NN$$%bN$YN$$%WN$PN$)%]Q$WP$%%UR$ZP$.%LR$DQ$$%LR$EQ$$&LR$`P$DQ$$&LR$`P$EQ$$%SQ$ZP$$%SQ$[P$$%SQ$`P$$%TQ$`P$$%UQ$`P$$%VQ$`P$$%WQ$`P$$%XQ$`P$$%YQ$`P$%%[Q$`P$$%]Q$`P$$%^Q$`P$$%_Q$`P$$%`Q$`P$%%bQ$`P$%%CR$`P$$%DR$`P$%%FR$`P$$%G"
		+ "R$`P$%%IR$`P$$%JR$`P$$%KR$`P$$%LR$`P$$%MR$`P$$%XQ$]P$$%TQ$cP$$%_Q$cP$$%GR$cP$$%SQ$`Q$Q'%JY$WV$0%IT$JT$$%IT$JT$$%IT$XY$$%IT$XY$$%IT$KU$$%IT$KU$$%IT$JY$$%IT$JY$$%IT$IY$$%IT$IY$$%IT$KY$$%IT$KY$$%IT$SY$$%IT$SY$$%IT$SY$$%IT$LU$$%IT$LU$$%IT$LU$(%"
		+ "IT$OT$$%IT$PT$$%IT$HU$$%IT$LU$$%IT$MU$$%KT$OT$$%KT$PT$$%KT$QT$$%KT$HU$$%KT$LU$$%KT$MU$$%MT$OT$$%MT$PT$$%MT$QT$$%MT$HU$$%MT$LU$$%MT$MU$$%NT$OT$$%NT$HU$$%NT$LU$$%NT$MU$$%OT$PT$$%OT$HU$$%PT$OT$$%PT$HU$$%QT$OT$$%QT$PT$$%QT$HU$$%VT$OT$$%VT$PT$$%"
		+ "VT$QT$$%VT$HU$$%XT$PT$$%XT$HU$$%YT$OT$$%YT$PT$$%YT$QT$$%YT$HU$$%ZT$PT$$%ZT$HU$$%[T$HU$$%]T$OT$$%]T$HU$$%^T$OT$$%^T$HU$$%DU$OT$$%DU$PT$$%DU$QT$$%DU$HU$$%DU$LU$$%DU$MU$$%EU$PT$$%EU$HU$$%EU$LU$$%EU$MU$$%FU$JT$$%FU$OT$$%FU$PT$$%FU$QT$$%FU$GU$$%"
		+ "FU$HU$$%FU$LU$$%FU$MU$$%GU$OT$$%GU$PT$$%GU$QT$$%GU$HU$$%GU$LU$$%GU$MU$$%HU$OT$$%HU$PT$$%HU$QT$$%HU$HU$$%HU$LU$$%HU$MU$$%IU$OT$$%IU$PT$$%IU$QT$$%IU$HU$$%IU$LU$$%IU$MU$$%JU$OT$$%JU$HU$$%JU$LU$$%JU$MU$$%MU$OT$$%MU$PT$$%MU$QT$$%MU$HU$$%MU$LU$$%"
		+ "MU$MU$$%ST$SV$$%TT$SV$$%LU$SV$$&C$OU$TU$$&C$PU$TU$$&C$QU$TU$$&C$RU$TU$$&C$SU$TU$$&C$TU$SV$$%IT$TT$$%IT$UT$$%IT$HU$$%IT$IU$$%IT$LU$$%IT$MU$$%KT$TT$$%KT$UT$$%KT$HU$$%KT$IU$$%KT$LU$$%KT$MU$$%MT$TT$$%MT$UT$$%MT$HU$$%MT$IU$$%MT$LU$$%MT$MU$$%NT$T"
		+ "T$$%NT$UT$$%NT$HU$$%NT$IU$$%NT$LU$$%NT$MU$$%DU$LU$$%DU$MU$$%EU$LU$$%EU$MU$$%FU$JT$$%FU$GU$$%FU$HU$$%FU$LU$$%FU$MU$$%GU$HU$$%GU$LU$$%GU$MU$$%HU$JT$$%HU$HU$$%IU$TT$$%IU$UT$$%IU$HU$$%IU$IU$$%IU$LU$$%IU$MU$$%LU$SV$$%MU$TT$$%MU$UT$$%MU$HU$$%MU$I"
		+ "U$$%MU$LU$$%MU$MU$$%IT$OT$$%IT$PT$$%IT$QT$$%IT$HU$$%IT$JU$$%KT$OT$$%KT$PT$$%KT$QT$$%KT$HU$$%KT$JU$$%MT$OT$$%MT$PT$$%MT$QT$$%MT$HU$$%MT$JU$$%NT$HU$$%OT$PT$$%OT$HU$$%PT$OT$$%PT$HU$$%QT$OT$$%QT$HU$$%VT$OT$$%VT$PT$$%VT$QT$$%VT$HU$$%XT$PT$$%XT$Q"
		+ "T$$%XT$HU$$%YT$OT$$%YT$PT$$%YT$QT$$%YT$HU$$%ZT$PT$$%[T$HU$$%]T$OT$$%]T$HU$$%^T$OT$$%^T$HU$$%DU$OT$$%DU$PT$$%DU$QT$$%DU$HU$$%EU$PT$$%EU$HU$$%FU$OT$$%FU$PT$$%FU$QT$$%FU$GU$$%FU$HU$$%GU$OT$$%GU$PT$$%GU$QT$$%GU$HU$$%GU$JU$$%HU$OT$$%HU$PT$$%HU$Q"
		+ "T$$%HU$HU$$%IU$OT$$%IU$PT$$%IU$QT$$%IU$HU$$%IU$JU$$%JU$OT$$%JU$HU$$%JU$SV$$%MU$OT$$%MU$PT$$%MU$QT$$%MU$HU$$%MU$JU$$%IT$HU$$%IT$JU$$%KT$HU$$%KT$JU$$%MT$HU$$%MT$JU$$%NT$HU$$%NT$JU$$%VT$HU$$%VT$JU$$%WT$HU$$%WT$JU$$%FU$GU$$%FU$HU$$%GU$HU$$%IU$H"
		+ "U$$%IU$JU$$%MU$HU$$%MU$JU$$&CU$QU$TU$$&CU$RU$TU$$&CU$SU$TU$$%ZT$LU$$%ZT$MU$$%]T$LU$$%]T$MU$$%^T$LU$$%^T$MU$$%VT$LU$$%VT$MU$$%WT$LU$$%WT$MU$$%PT$LU$$%PT$MU$$%OT$LU$$%OT$MU$$%QT$LU$$%QT$MU$$%XT$LU$$%XT$MU$$%YT$LU$$%YT$MU$$%WT$OT$$%WT$PT$$%WT$"
		+ "QT$$%WT$HU$$%WT$TT$$%VT$TT$$%XT$TT$$%YT$TT$$%ZT$LU$$%ZT$MU$$%]T$LU$$%]T$MU$$%^T$LU$$%^T$MU$$%VT$LU$$%VT$MU$$%WT$LU$$%WT$MU$$%PT$LU$$%PT$MU$$%OT$LU$$%OT$MU$$%QT$LU$$%QT$MU$$%XT$LU$$%XT$MU$$%YT$LU$$%YT$MU$$%WT$OT$$%WT$PT$$%WT$QT$$%WT$HU$$%WT$"
		+ "TT$$%VT$TT$$%XT$TT$$%YT$TT$$%WT$OT$$%WT$PT$$%WT$QT$$%WT$HU$$%VT$JU$$%WT$JU$$%ZT$HU$$%VT$OT$$%VT$PT$$%VT$QT$$%WT$OT$$%WT$PT$$%WT$QT$$%ZT$HU$$%[T$HU$$%JT$NU$$%JT$NU$6&MT$OT$HU$$&MT$PT$OT$$&MT$PT$OT$$&MT$PT$HU$$&MT$QT$HU$$&MT$HU$OT$$&MT$HU$PT$"
		+ "$&MT$HU$QT$$&OT$HU$PT$$&OT$HU$PT$$&PT$HU$MU$$&PT$HU$LU$$&VT$PT$OT$$&VT$OT$PT$$&VT$OT$LU$$&VT$HU$PT$$&VT$HU$PT$$&VT$HU$OT$$&VT$HU$HU$$&VT$HU$HU$$&XT$PT$PT$$&XT$PT$PT$$&XT$HU$HU$$&WT$PT$HU$$&WT$PT$HU$$&WT$OT$MU$$&WT$HU$QT$$&WT$HU$QT$$&WT$HU$H"
		+ "U$$&WT$HU$HU$$&YT$PT$LU$$&YT$QT$HU$$&YT$QT$HU$$&ZT$HU$PT$$&ZT$HU$PT$$&ZT$HU$HU$$&ZT$HU$MU$$&]T$OT$HU$$&]T$HU$HU$$&]T$HU$HU$$&]T$HU$LU$$&^T$HU$HU$$&^T$HU$MU$$&^T$HU$LU$$&DU$QT$HU$$&DU$QT$HU$$&EU$HU$PT$$&EU$HU$HU$$&GU$PT$HU$$&GU$PT$MU$$&GU$PT"
		+ "$LU$$&GU$OT$OT$$&GU$OT$OT$$&GU$QT$HU$$&GU$QT$HU$$&GU$HU$PT$$&GU$HU$PT$$&HU$PT$OT$$&HU$PT$HU$$&HU$PT$MU$$&HU$OT$PT$$&HU$OT$HU$$&HU$QT$OT$$&HU$QT$HU$&&HU$OT$QT$$&JU$HU$OT$$&JU$HU$HU$$&IU$PT$HU$$&IU$PT$LU$$&IU$OT$HU$$&IU$OT$HU$$&IU$OT$LU$$&IU$"
		+ "HU$MU$$&IU$HU$LU$$&MU$HU$HU$$&MU$HU$HU$$&KT$QT$MU$$&MT$OT$MU$$&MT$OT$LU$$&MT$QT$MU$$&MT$QT$LU$$&MT$HU$MU$$&MT$HU$LU$$&OT$HU$MU$$&OT$PT$LU$$&OT$HU$LU$$&VT$QT$LU$$&XT$PT$MU$$&WT$PT$MU$$&YT$PT$MU$$&GU$OT$MU$$&GU$HU$MU$$&MU$PT$MU$$&MU$OT$MU$$&M"
		+ "U$HU$MU$$&HU$HU$MU$$&EU$HU$MU$$&IU$PT$MU$$&EU$HU$PT$$&GU$PT$HU$$&]T$HU$MU$$&FU$HU$MU$$&IU$OT$PT$$&HU$QT$MU$$&GU$OT$HU$$&FU$HU$HU$$&GU$OT$HU$$&IU$OT$PT$$&OT$PT$MU$$&PT$OT$MU$$&HU$OT$MU$$&DU$HU$MU$$&KT$PT$MU$$&FU$HU$HU$$&]T$OT$HU$$&XT$HU$HU$$"
		+ "&VT$QT$MU$$&IU$OT$MU$L$&XT$GU$UY$$&EU$GU$UY$$'JT$GU$GU$JU$$'JT$FU$KT$TT$$'HU$PT$HU$RT$$'XT$GU$]T$HU$$'TT$VT$KU$GU$$']T$GU$MU$JU$$'KU$VT$GU$HU$$&XT$GU$LU$$5XT$GU$LU$C$JT$GU$GU$JU$C$]T$GU$MU$JU$C$KU$VT$GU$HU$$+OT$GU$C$OT$GU$JT$GU$JU$$'TT$OY$J"
		+ "T$GU$P%%C$H;$%C$H;$%C$H;$%C$H;G$%C$NU$$%CU$NU$$%C$OU$%%C$PU$%%C$QU$$%CU$QU$$%C$RU$$%CU$RU$$%C$SU$$%CU$SU$$%C$TU$$%CU$TU$$%C$UU$$%CU$UU$Y&%GU$ET$$%GU$ET$$%GU$FT$$%GU$FT$$%GU$HT$$%GU$HT$$%GU$JT$$%GU$JT$J*%C$G;CMO$%VE/KF/$%KI/PH/$%KI/II/$%KJ/M"
		+ "J/[D+%ZMW&HNW&$%[MW&HNW&$&[MW&HNW&QNW&$&[MW&HNW&RNW&$&[MW&HNW&SNW&$&[MW&HNW&TNW&$&[MW&HNW&UNW&Z%%]PW&HNW&$%^PW&HNW&$&]PW&HNW&QNW&$&^PW&HNW&QNW&$&]PW&HNW&RNW&$&^PW&HNW&RNW&IJ$%V&V&RJ%%V&V&ON'%S$O$$%T$O$$%U$O$$%V$O$$%W$O$$%X$O$$%Y$O$$%Z$O$$%["
		+ "$O$$%]$O$)&K$D&L$$&K$E&L$$&K$F&L$$&K$G&L$$&K$H&L$$&K$I&L$$&K$J&L$$&K$K&L$$&K$L&L$$&K$M&L$$&K$N&L$$&K$O&L$$&K$P&L$$&K$Q&L$$&K$R&L$$&K$S&L$$&K$T&L$$&K$U&L$$&K$V&L$$&K$W&L$$&K$X&L$$&K$Y&L$$&K$Z&L$$&K$[&L$$&K$]&L$$&K$^&L$$&WC/V&XC/&%F&G&$%Z&^&?"
		+ "%K&Y&$%P&Y&$%V&G&$%V&V&$&S&S&Y&$%Z&F&>%P&F&$%P&G&$%P&U&G$%G&M&S&%_F/NE/$%VH/VH/c$&WC/O]<XC/$&WC/LS6XC/$&WC/OW6XC/$&WC/L`9XC/$&WC/]H?XC/$&WC/VU;XC/$&WC/ZY@XC/$&WC/aY7XC/$&WC/ZM<XC/";

	static inline final DECOMP =
		"C)%D%C;$%D%D;$%D%E;$%D%F;$%D%K;$%D%M;%%F%J<$%H%C;$%H%D;$%H%E;$%H%K;$%L%C;$%L%D;$%L%E;$%L%K;%%Q%F;$%R%C;$%R%D;$%R%E;$%R%F;$%R%K;&%X%C;$%X%D;$%X%E;$%X%K;$%]%D;&%D&C;$%D&D;$%D&E;$%D&F;$%D&K;$%D&M;%%F&J<$%H&C;$%H&D;$%H&E;$%H&K;$%L&C;$%L&D;$%L&E"
		+ ";$%L&K;%%Q&F;$%R&C;$%R&D;$%R&E;$%R&F;$%R&K;&%X&C;$%X&D;$%X&E;$%X&K;$%]&D;%%]&K;$%D%G;$%D&G;$%D%I;$%D&I;$%D%K<$%D&K<$%F%D;$%F&D;$%F%E;$%F&E;$%F%J;$%F&J;$%F%O;$%F&O;$%G%O;$%G&O;&%H%G;$%H&G;$%H%I;$%H&I;$%H%J;$%H&J;$%H%K<$%H&K<$%H%O;$%H&O;$%J%E"
		+ ";$%J&E;$%J%I;$%J&I;$%J%J;$%J&J;$%J%J<$%J&J<$%K%E;$%K&E;&%L%F;$%L&F;$%L%G;$%L&G;$%L%I;$%L&I;$%L%K<$%L&K<$%L%J;'%M%E;$%M&E;$%N%J<$%N&J<%%O%D;$%O&D;$%O%J<$%O&J<$%O%O;$%O&O;(%Q%D;$%Q&D;$%Q%J<$%Q&J<$%Q%O;$%Q&O;'%R%G;$%R&G;$%R%I;$%R&I;$%R%N;$%R&N"
		+ ";&%U%D;$%U&D;$%U%J<$%U&J<$%U%O;$%U&O;$%V%D;$%V&D;$%V%E;$%V&E;$%V%J<$%V&J<$%V%O;$%V&O;$%W%J<$%W&J<$%W%O;$%W&O;&%X%F;$%X&F;$%X%G;$%X&G;$%X%I;$%X&I;$%X%M;$%X&M;$%X%N;$%X&N;$%X%K<$%X&K<$%Z%E;$%Z&E;$%]%E;$%]&E;$%]%K;$%^%D;$%^&D;$%^%J;$%^&J;$%^%O"
		+ ";$%^&O;E$%R%_;$%R&_;1%X%_;$%X&_;@%D%O;$%D&O;$%L%O;$%L&O;$%R%O;$%R&O;$%X%O;$%X&O;$%`)G;$%`*G;$%`)D;$%`*D;$%`)O;$%`*O;$%`)C;$%`*C;%%G)G;$%G*G;$%I4G;$%J4G;$%I)G;$%I*G;&%J%O;$%J&O;$%N%O;$%N&O;$%R%K<$%R&K<$%M2G;$%N2G;$%Z0O;$%U7O;$%M&O;'%J%D;$%J&"
		+ "D;&%Q%C;$%Q&C;$%H)D;$%H*D;$%I)D;$%I*D;$%[)D;$%[*D;$%D%R;$%D&R;$%D%T;$%D&T;$%H%R;$%H&R;$%H%T;$%H&T;$%L%R;$%L&R;$%L%T;$%L&T;$%R%R;$%R&R;$%R%T;$%R&T;$%U%R;$%U&R;$%U%T;$%U&T;$%X%R;$%X&R;$%X%T;$%X&T;$%V%I<$%V&I<$%W%I<$%W&I<&%K%O;$%K&O;*%D%J;$%D&"
		+ "J;$%H%J<$%H&J<$%Y)G;$%Y*G;$%X)G;$%X*G;$%R%J;$%R&J;$%Q4G;$%R4G;$%]%G;$%]&G;P+#C;$#D;%#V;$$K;D;S$#]8-#_$*%K(D;$%T?D;$#Z($%X?D;$%Z?D;$%]?D;%%c?D;%%H@D;$%L@D;$%MAD;=%]?K;$%H@K;$%T@D;$%X@D;$%Z@D;$%]@D;$%NAD;=%]@K;$%HAK;$%c@D;$%HAD;$%LAD;(%UAD;$%"
		+ "UAK;O$%XC$C;$%XC$K;%%VC$D;'%IC$K;(%^C$D;$%[C$C;$%FD$I;.%[C$I;C$%[D$I;:%XD$C;$%XD$K;%%VD$D;'%YE$K;(%^D$D;$%[D$C;$%FE$I;;%WF$R;$%XF$R;M%%YC$I;$%YD$I;1%SC$I;$%SD$I;$%SC$K;$%SD$K;&%XC$I;$%XD$I;&%[I$K;$%]I$K;$%YC$K;$%YD$K;$%ZC$K;$%ZD$K;&%[C$G;$%"
		+ "[D$G;$%[C$K;$%[D$K;$%bC$K;$%bD$K;&%KJ$K;$%LJ$K;$%PD$K;$%PE$K;$%FD$G;$%FE$G;$%FD$K;$%FE$K;$%FD$N;$%FE$N;$%JD$K;$%JE$K;&%ND$K;$%NE$K;L,%JT$VU$$%JT$WU$$%KU$WU$$%JT$XU$$%MU$WU$^'%XY$WU$%%DY$WU$4%UY$WU$Y5%KL%`L%+%SL%`L%&%VL%`L%G$$XK%`L%$$YK%`L%$"
		+ "$ZK%`L%$$`K%`L%$$DL%`L%$$EL%`L%$$NL%`L%$$RL%`L%O&%JQ%bP%$%JQ%ZQ%3$DP%`P%$$EP%`P%%$RP%`P%W%$UT%`T%&$[T%`T%F$$YS%`T%$$ZS%`T%$$`S%`T%&$NT%`T%M*%J^%Y^%&%J^%b]%$%J^%Z^%3$D]%`]%$$E]%`]%Z$%U`%Zb%Y$%Ib%ba%$%Jb%ba%$%Ib%Zb%`&%IE&YE&[&%cH&XI&*%II&XI&$"
		+ "%II&YI&%%II&EI&$%MI&XI&c&%IM&bL&$%JM&bL&$%IM&ZM&Q'%]Q&MQ&%%]Q&RQ&$%`Q&MQ&$%]Q&cQ&H.$E^&Za&-$O^&Za&($T^&Za&($Y^&Za&($_^&Za&0$C^&Xa&-$T_&U_&%$T_&W_&$$Ua&C`&%$Va&C`&,$T_&C`&5$U`&Za&-$``&Za&($Da&Za&($Ia&Za&($Na&Za&0$S`&Xa&P&%HD'QD'CZ%%H[)X])%%J"
		+ "[)X])%%L[)X])%%N[)X])%%P[)X])'%T[)X])L$%^])X])%%`])X])&%b])X])$%c])X])%%E^)X])a8%D%H<$%D&H<$%E%J;$%E&J;$%E%F<$%E&F<$%E%T<$%E&T<$%J)D;$%J*D;$%G%J;$%G&J;$%G%F<$%G&F<$%G%T<$%G&T<$%G%J<$%G&J<$%G%P<$%G&P<$%U+C;$%V+C;$%U+D;$%V+D;$%H%P<$%H&P<$%H%S"
		+ "<$%H&S<$%K4I;$%L4I;$%I%J;$%I&J;$%J%G;$%J&G;$%K%J;$%K&J;$%K%F<$%K&F<$%K%K;$%K&K;$%K%J<$%K&J<$%K%Q<$%K&Q<$%L%S<$%L&S<$%R)D;$%R*D;$%N%D;$%N&D;$%N%F<$%N&F<$%N%T<$%N&T<$%O%F<$%O&F<$%YT*G;$%ZT*G;$%O%T<$%O&T<$%O%P<$%O&P<$%P%D;$%P&D;$%P%J;$%P&J;$%P"
		+ "%F<$%P&F<$%Q%J;$%Q&J;$%Q%F<$%Q&F<$%Q%T<$%Q&T<$%Q%P<$%Q&P<$%X)D;$%X*D;$%X)K;$%X*K;$%O-C;$%P-C;$%O-D;$%P-D;$%S%D;$%S&D;$%S%J;$%S&J;$%U%J;$%U&J;$%U%F<$%U&F<$%^U*G;$%_U*G;$%U%T<$%U&T<$%V%J;$%V&J;$%V%F<$%V&F<$%^-J;$%_-J;$%C.J;$%D.J;$%EV*J;$%FV*J"
		+ ";$%W%J;$%W&J;$%W%F<$%W&F<$%W%T<$%W&T<$%W%P<$%W&P<$%X%G<$%X&G<$%X%S<$%X&S<$%X%P<$%X&P<$%K.D;$%L.D;$%M.K;$%N.K;$%Y%F;$%Y&F;$%Y%F<$%Y&F<$%Z%C;$%Z&C;$%Z%D;$%Z&D;$%Z%K;$%Z&K;$%Z%J;$%Z&J;$%Z%F<$%Z&F<$%[%J;$%[&J;$%[%K;$%[&K;$%]%J;$%]&J;$%^%E;$%^&E"
		+ ";$%^%F<$%^&F<$%^%T<$%^&T<$%K&T<$%W&K;$%Z&M;$%]&M;%%c.J;(%D%F<$%D&F<$%D%L;$%D&L;$%E)D;$%E*D;$%E)C;$%E*C;$%E)L;$%E*L;$%E)F;$%E*F;$%CX*E;$%DX*E;$%E+D;$%F+D;$%E+C;$%F+C;$%E+L;$%F+L;$%E+F;$%F+F;$%CX*I;$%DX*I;$%H%F<$%H&F<$%H%L;$%H&L;$%H%F;$%H&F;$"
		+ "%M)D;$%M*D;$%M)C;$%M*C;$%M)L;$%M*L;$%M)F;$%M*F;$%[X*E;$%]X*E;$%L%L;$%L&L;$%L%F<$%L&F<$%R%F<$%R&F<$%R%L;$%R&L;$%W)D;$%W*D;$%W)C;$%W*C;$%W)L;$%W*L;$%W)F;$%W*F;$%OY*E;$%PY*E;$%C0D;$%D0D;$%C0C;$%D0C;$%C0L;$%D0L;$%C0F;$%D0F;$%C0F<$%D0F<$%X%F<$%X"
		+ "&F<$%X%L;$%X&L;$%R0D;$%S0D;$%R0C;$%S0C;$%R0L;$%S0L;$%R0F;$%S0F;$%R0F<$%S0F<$%]%C;$%]&C;$%]%F<$%]&F<$%]%L;$%]&L;$%]%F;$%]&F;*%T@V;$%T@W;$%C[*C;$%D[*C;$%C[*D;$%D[*D;$%C[*E=$%D[*E=$%T?V;$%T?W;$%K[*C;$%L[*C;$%K[*D;$%L[*D;$%K[*E=$%L[*E=$%X@V;$%X"
		+ "@W;$%S[*C;$%T[*C;$%S[*D;$%T[*D;&%X?V;$%X?W;$%[[*C;$%][*C;$%[[*D;$%][*D;&%Z@V;$%Z@W;$%C]*C;$%D]*C;$%C]*D;$%D]*D;$%C]*E=$%D]*E=$%Z?V;$%Z?W;$%K]*C;$%L]*C;$%K]*D;$%L]*D;$%K]*E=$%L]*E=$%]@V;$%]@W;$%S]*C;$%T]*C;$%S]*D;$%T]*D;$%S]*E=$%T]*E=$%]?V;$"
		+ "%]?W;$%[]*C;$%]]*C;$%[]*D;$%]]*D;$%[]*E=$%]]*E=$%c@V;$%c@W;$%C^*C;$%D^*C;$%C^*D;$%D^*D;&%c?V;$%c?W;$%K^*C;$%L^*C;$%K^*D;$%L^*D;&%HAV;$%HAW;$%S^*C;$%T^*C;$%S^*D;$%T^*D;$%S^*E=$%T^*E=%%H@W;%%]^*C;%%]^*D;%%]^*E=$%LAV;$%LAW;$%C_*C;$%D_*C;$%C_*D"
		+ ";$%D_*D;$%C_*E=$%D_*E=$%L@V;$%L@W;$%K_*C;$%L_*C;$%K_*D;$%L_*D;$%K_*E=$%L_*E=$%T@C;$#O@$%X@C;$#P@$%Z@C;$#Q@$%]@C;$#R@$%c@C;$#OA$%HAC;$#PA$%LAC;$#QA&%C[*H=$%D[*H=$%E[*H=$%F[*H=$%G[*H=$%H[*H=$%I[*H=$%J[*H=$%K[*H=$%L[*H=$%M[*H=$%N[*H=$%O[*H=$%P"
		+ "[*H=$%Q[*H=$%R[*H=$%C]*H=$%D]*H=$%E]*H=$%F]*H=$%G]*H=$%H]*H=$%I]*H=$%J]*H=$%K]*H=$%L]*H=$%M]*H=$%N]*H=$%O]*H=$%P]*H=$%Q]*H=$%R]*H=$%C_*H=$%D_*H=$%E_*H=$%F_*H=$%G_*H=$%H_*H=$%I_*H=$%J_*H=$%K_*H=$%L_*H=$%M_*H=$%N_*H=$%O_*H=$%P_*H=$%Q_*H=$%R_*"
		+ "H=$%T@I;$%T@G;$%S_*H=$%T@H=$%O@H=%%T@E=$%Ya*H=$%T?I;$%T?G;$%T?C;$#I?$%T?H=%#]@&%K(E=$%W_*H=$%Z@H=$%Q@H=%%Z@E=$%Ib*H=$%X?C;$#K?$%Z?C;$#L?$%Z?H=$%ca*C;$%ca*D;$%ca*E=$%]@I;$%]@G;$%MAC;$#S?&%]@E=$%MAE=$%]?I;$%]?G;$%]?C;$#M?%%bc*C;$%bc*D;$%bc*E="
		+ "$%HAI;$%HAG;$%NAC;$#S@$%DAV;$%DAW;$%HAE=$%NAE=$%H@I;$%H@G;$%H@C;$#Q?$%D@W;$%K(C;$#H?$#C&&%`_*H=$%LAH=$%QAH=%%LAE=$%Yc*H=$%c?C;$#O?$%L@C;$#R?$%L@H=$#W(&#EC+$#FC+H,#L@'#N%$#H)R&%SO+[<$%UO+[<6%WO+[<B%SQ+[<$%WQ+[<$%UQ+[<X$%FS+[<(%KS+[<&%NS+[<;%"
		+ "FT+[<%%HT+[<>%`T+[<&%FU+[<&%HU+[<%%KU+[<:%a$[<%%DV+[<.%PU+[<$%`$[<$%b$[<$%GV+[<$%HV+[<&%UV+[<$%VV+[<&%YV+[<$%ZV+[<*%^V+[<$%_V+[<&%EW+[<$%FW+[<&%IW+[<$%JW+[<F$%EX+[<$%KX+[<$%LX+[<$%NX+[<T$%`V+[<$%aV+[<$%TW+[<$%UW+[<*%UX+[<$%VX+[<$%WX+[<$%XX+"
		+ "[<`$#KC/$#LC/Ua$$aY-[<SN$%NE/]G/%%PE/]G/%%RE/]G/%%TE/]G/%%VE/]G/%%XE/]G/%%ZE/]G/%%]E/]G/%%_E/]G/%%aE/]G/%%cE/]G/%%DF/]G/&%GF/]G/%%IF/]G/%%KF/]G/*%RF/]G/$%RF/^G/%%UF/]G/$%UF/^G/%%XF/]G/$%XF/^G/%%[F/]G/$%[F/^G/%%_F/]G/$%_F/^G/:%IE/]G/-%aG/]G/"
		+ "1%NH/]G/%%PH/]G/%%RH/]G/%%TH/]G/%%VH/]G/%%XH/]G/%%ZH/]G/%%]H/]G/%%_H/]G/%%aH/]G/%%cH/]G/%%DI/]G/&%GI/]G/%%II/]G/%%KI/]G/*%RI/]G/$%RI/^G/%%UI/]G/$%UI/^G/%%XI/]G/$%XI/^G/%%[I/]G/$%[I/^G/%%_I/]G/$%_I/^G/:%IH/]G/&%RJ/]G/$%SJ/]G/$%TJ/]G/$%UJ/]G/"
		+ "'%aJ/]G/ECU$#KEF$$#WZ<$#MYF$$#KIF$$#TY>$#UT6$#Hc7$#``J$$#``J$$#TM9$#TQG$$#JO8$#KM9$#YR;$#LV@$#H`B$#cTD$$#^aD$$#[JE$$#RGG$$#ES=$#_K>$#]I?$#bb?$#aDD$$#MNG$$#TRI$$#EW6$#X_7$#G[=$#_S?$#PTD$$#bSJ$$#SM:$#Nc>$#PQD$$#GNE$$#LY;$#[QC$$#cCE$$#MY:$#Z[<"
		+ "$#MN>$#`Z?$#QIG$$#I`6$#ZP7$#bY7$#GI<$#VY=$#SS?$#JZ@$#DCC$$#ISD$$#`UD$$#RRF$$#U]H$$#R_I$$#^RJ$$#OGA$#cNA$#CPB$#LbC$$#G[G$$#cVJ$$#YYE$$#cI9$#G[:$#CFB$#bFC$$#EV?$#MIA$#EIF$$#ZZH$$#[I9$#EF:$#VS=$#^Q>$#R[>$#RLB$#ZTB$#NUH$$#UY7$#NGC$$#`Q7$#OQ7$#`"
		+ "SA$#bPB$#TcC$$#XVH$$#C`E$$#RY;$#ES=$#bZE$$#]T6$#Jc9$#UC;$#J`?$#SN@$#Z[7$#_JA$#ca6$#La:$#PS6$#OI>$#[N<$#ELB$#Fb7$#bE9$#D[@$#LED$$#MXE$$#^a=$#SaF$$#KG>$#bZ;$#HZC$$#Ca;$#HN@$#QX6$#LN7$#LQ7$#DG=$#JJB$#RVC$$#UYE$$#RQG$$#XZ7$#EE8$#VN9$#OZ:$#HQ<$#"
		+ "bc>$#MLA$#PPH$$#MVI$$#ZWJ$$#QYJ$$#_W7$#IY<$#Z_=$#E_F$$#WV:$#SO;$#CS;$#^G<$#F]>$#LM?$#LG@$#MQA$#WRB$#RFC$$#I]F$$#QJD$$#FDG$$#M^G$$#ZS7$#FX7$#aH8$#KI?$#EIE$$#MXE$$#LY:$#Xc:$#__;$#Qa=$#bDB$#X_?$#GZ6$#]Z8$#Jc9$#^P:$#`C;$#Ua?$#LF@$#^`B$#IEC$$#WT"
		+ "G$$#YZH$$#K^H$$#[CI$$#N`6$#QPA$#WPG$$#[XH$$#DJ;$#IW6$#^I7$#Qc9$#cD:$#]O<$#ES=$#QQ?$#EU@$#`JD$$#`FG$$#P`J$$#KW<$#QTH$$#LW7$#__<$#Vc<$#DM>$#`W>$#LC@$#]M@$#NFA$#SKB$#bEI$$#PN7$#QT;$#[VH$$#ND7$#]K:$#MR>$#M]F$$#N`:$#GM;$#ZC=$#J`?$#IWH$$#LT7$#RC8"
		+ "$#HF:$#VS<$#Q^<$#KH=$#HJ>$#IC@$#ER@$#]_B$#RIE$$#DJE$$#OQG$$#EZH$$#c]7$#^X>$#aC8$#SQ?$#[G@$#^RD$$#FXH$$#ZEJ$$#cWJ$$#Z`<$#NQ>$#KRC$$#NYA$#C]A$#UGB$#CY?$#]G?$#[^E$$#CY6$#Y]C$$#^T7$#JS7$#IX:$#VY;$#YIB$#H`9$#bK>$#WX<$#_]F$$#OEE$$#PUH$$#NOE$$#VY:"
		+ "$#CM7$#CQ8&#^E9%#WV<&#bQ7$#M]?$#MY@$#`LA$#bMA$#HNA$#ROA$#Y^H$$#bHB$#aaB%#USD$%#[ZE$&#[DG$$#aJG$'#RJI$$#`JI$$#KLI$$#WPJ$$#bIG$$#ZXH$$#Qa6$#JJ7$#PM7$#LY7$#GZ7$#T^7$#aO8$#IS8$#KV8$#CE9$#KH9$#GF:$#QF:$#WG;$#KN;$#QO;$#UR;$#RM<$#ER<$#TW<$#HG=$#ZN"
		+ ">$#^S>$#E]>$#QN?$#NT?$#ED@$#TGA$#bLA$#LMA$#KMA$#SMA$#YMA$#aMA$#POA$#QOA$#CUA$#DWA$#CbA$#WRB$#LSB$#DUB$#U_B$#HCC$$#PRC$$#]VC$$#]VC$$#ZED$$#SKE$$#YOE$$#D[E$$#]]E$$#VIF$$#KKF$$#YaF$$#[DG$$#FZH$$#ccH$$#_DI$$#XF;$#QZS'$#[SC$&#IT6$#XP7$#KN7$#C`6$"
		+ "#HM7$#CO7$#JY7$#^Z7$#aO8$#XM8$#]O8$#ER8$#^E9$#VH9$#GM9$#WM9$#EV9$#K]9$#UY:$#]Y:$#L_:$#Pa:$#[I;$#QM;$#KK;$#QO;$#CN;$#UR;$#WT;$#Gb;$#`C<$#UE<$#YM<$#WV<$#Z[<$#_[<$#Y^<$#]_=$#^a=$#DM>$#_Y>$#NY>$#E]>$#bC?$#QN?$#Ja@$#XT?$#RX?$#M]?$#TF@$#IK@$#_L@$"
		+ "#aS@$#cS@$#MY@$#_Y@$#WZ@$#M^@$#C^@$#OIA$#TXA$#CbA$#_FB$#_MB$#WRB$#b]B$#HCC$$#U^C$$#RcC$$#]_D$$#DME$$#IOE$$#YOE$$#cXE$$#[ZE$$#NYE$$#D[E$$#bZE$$#PZE$$#]]E$$#M`E$$#KKF$$#[]F$$#UFG$$#]OG$$#YVG$$#`VH$$#FZH$$#Y^H$$#_bH$$#ccH$$#NCI$$#_DI$$#U[I$$#`"
		+ "`J$$#MEM'$#GEM'$#XbO'$#a`1$#[C3$#]D3$#LUW'$#SIZ'$#VYc'$#F^J$$#Q`J$G%$]Q$WP$%$UR$ZP$.$LR$DQ$$$LR$EQ$$$L^b$DQ$$$L^b$EQ$$$SQ$ZP$$$SQ$[P$$$SQ$`P$$$TQ$`P$$$UQ$`P$$$VQ$`P$$$WQ$`P$$$XQ$`P$$$YQ$`P$%$[Q$`P$$$]Q$`P$$$^Q$`P$$$_Q$`P$$$`Q$`P$%$bQ$`P$%$C"
		+ "R$`P$$$DR$`P$%$FR$`P$$$GR$`P$%$IR$`P$$$JR$`P$$$KR$`P$$$LR$`P$$$MR$`P$$$XQ$]P$$$TQ$cP$$$_Q$cP$$$GR$cP$_V%%UQD%J;>%^QD%J;YX%%]GG%^HG%%%_GG%^HG%2%HHG%^HG%F'%TLG%JLG%$%ULG%JLG%`3%J^G%b]G%$%J^G%Z^G%Z$%E`G%LbG%%%G`G%_aG%,%N`G%EbG%&%S`G%LbG%W$%EbG"
		+ "%EbG%%%EbG%[aG%$%EbG%LbG%V*%]HH%^HH%$%]HH%SHH%%%]HH%aHH%`*%[PH%RPH%$%]PH%RPH%a>%XLI%SLI%Lc4%bK[%bK[%$%bK[%LL[%$%bK[%cK[%$%LL[%cK[%$%bK[%CL[%$%DL[%cK[%$%EL[%cK[%$%DL[%CL[%CE&%JN_%JN_%$%FN_%JN_%$%LN_%JN_%Wc;$ZMW&HNW&$$[MW&HNW&$$cMW&QNW&$$cMW&"
		+ "RNW&$$cMW&SNW&$$cMW&TNW&$$cMW&UNW&Z%$]PW&HNW&$$^PW&HNW&$$_PW&QNW&$$`PW&QNW&$$_PW&RNW&$$`PW&RNW&CUL%#aT6$#[T6$#DU6$#ELC'$#C_6$#Qa6$#_a6$#EC7$#^F7$#]G7$#JJ7$#RI7$#bG0$#^TD'$#PM7$#WM7$#GN7$#ZN7$#`KD'$#]H0$#JN7$#PO7$#NMD'$#ZO7$#GP7$#OY6$#OP7$#X"
		+ "P7$#cQG($#XR7$#FS7$#cI0$#_T7$#IU7$#UV7$#ZV7$#XK0$#JY7$#LY7$#GZ7$#^Z7$#H[7$#I[7$#Z[7$#L^7$#T^7$#^^7$#V_7$#a_7$#c_7$#c_7$#c_7$#OTE'$#SF?$#Mb7$#cb7$#F_E'$#Nc7$#Tc7$#IC8$#bG8$#[D8$#KE8$#KF8$#EH8$#YJ8$#SK8$#VM8$#FN8$#GO8$#GO8$#]O8$#NP8$#VP8$#EQ8"
		+ "$#Y[8$#IS8$#Z[8$#TU8$#WV8$#JS7$#QJ9$#Qb8$#Wc8$#PC9$#N`8$#UD9$#TD9$#OH9$#GJH'$#UJ9$#ZJ9$#IK9$#^K9$#EL9$#EN9$#KXH'$#MZH'$#OR9$#_S9$#JT9$#[Q9$#IV9$#QZ0$#`Z0$#K[9$#b]9$#b]9$#KQI'$#Fb9$#[b9$#Jc9$#Vc9$#[[I'$#cc9$#IC:$#V^:$#ED:$#D`0$#CF:$#QF:$#CI:"
		+ "$#PG:$#GRJ'$#FM:$#IRJ'$#QN:$#NN:$#`N:$#DR:$#ER:$#RD1$#aR:$#KT:$#aT:$#LV:$#EF1$#FOK'$#`F1$#SX:$#VX:$#YX:$#MY:$#U`K($#bZ:$#T]K'$#T]K'$#DSC$$#E]:$#E]:$#JI1$#[XO'$#^Q['$#E_:$#N_:$#FJ1$#^`:$#Pb:$#Zb:$#]c:$#DG;$#^L1$#`K1$#WG;$#WYL'$#JI;$#KM;$#OM;"
		+ "$#QM;$#OM;$#^N;$#QO;$#UP;$#GP;$#RP;$#bQ;$#UR;$#YR;$#SS;$#_S;$#aU;$#TX;$#WY;$#S^;$#O[M'$#a];$#`Z;$#K_;$#F`;$#Gc;$#TcM'$#ED<$#Hb;$#La;$#QT1$#LF<$#bF<$#aG<$#ZF<$#OV1$#RM<$#ON<$#MCO'$#FR<$#[Z<$#LU<$#][1$#TW<$#K[1$#GZ1$#UO7$#XO7$#C[<$#`W<$#PHC$$"
		+ "#]b3$#Z[<$#_[<$#D]<$#b^<$#V^<$#FbO'$#L^1$#^c<$#H`<$#UE=$#HG=$#PFP'$#QG=$#cC=$#WK=$#a`1$#EM=$#FP=$#MR=$#KX=$#FXP'$#_Y=$#[C2$#D]=$#JHQ'$#W^=$#QE2$#U_=$#c`=$#^a=$#_a=$#PWQ'$#NKJ'$#^ZQ'$#QE>$#`HR'$#cH>$#PI>$#JF>$#YK>$#bL>$#ZN>$#DM>$#LN>$#[N>$#H"
		+ "O>$#bKR'$#WL>$#RT>$#QV>$#VL2$#NY>$#JY>$#TYR'$#]R>$#Q_>$#b^R'$#Q`R'$#Ib>$#]D?$#bC?$#_C?$#YO2$#ME?$#aF?$#ZF?$#PH?$#HLD'$#HM?$#FVS'$#`O?$#NaS'$#KT?$#XT?$#SU?$#KST'$#CW?$#XW?$#X]T'$#WCU'$#^_?$#N`?$#OX2$#Ha?$#[X2$#[X2$#JE@$#`E@$#TF@$#HG@$#MI@$#_"
		+ "[2$#GL@$#YDV'$#bL@$#UGV'$#SN@$#cOK'$#SS@$#DaV'$#[aV'$#GEW'$#`c2$#KC3$#WZ@$#VJW'$#UJW'$#]KW'$#VLW'$#b[@$#c[@$#c[@$#M^@$#]D3$#N`@$#IE3$#YG3$#aCX'$#QEA$#OGA$#OIA$#FJ3$#ITX'$#YMA$#^WX'$#HYX'$#ROA$#NRA$#RL3$#CUA$#MUA$#RUA$#`NY'$#JXY'$#JXY'$#QZA$"
		+ "#ES3$#NaY'$#IbA$#LbA$#JT3$#CGZ'$#UIB$#CX3$#KJB$#FJB$#CKB$#I`Z'$#FNB$#D[3$#JQB$#ESB$#HUB$#W]3$#KT['$#JU['$#]^3$#]Y['$#^_B$#b]['$#X`B$#^cB$#HCC$$#^I]'$#FL]'$#CFC$$#KP]'$#SFC$$#c^O'$#Xb3$#UHC$$#FKC$$#NC4$#bLC$$#XX9$#Ja]'$#Xa]'$#V`O'$#``O'$#DSC"
		+ "$$#GSC$$#b`F$$#NF4$#TWC$$#NWC$$#aWC$$#VX7$#TXC$$#VXC$$#aXC$$#IZC$$#`]^'$#HZC$$#a[C$$#F_C$$#PaC$$#F]C$$#aaC$$#JcC$$#ZED$$#V^C$$#MbC$$#ObC$$#`bC$$#YD_'$#NN_'$#XI_'$#NL4$#TJD$$#VJD$$#YKD$$#Mb`'$#GND$$#O]_'$#aM4$#DN4$#Ta_'$#UI`'$#NN4$#SUD$$#`UD"
		+ "$$#JVD$$#LVD$$#LXD$$#KWD$$#Q[D$$#EZD$$#]_D$$#K]D$$#N_D$$#I`D$$#ZQ4$#DcD$$#DCE$$#]R4$#CFE$$#FFE$$#JVa'$#ZIE$$#bIE$$#XT4$#^JE$$#_H0$#QHb'$#INb'$#bX4$#JY4$#CXE$$#PZE$$#M`E$$#XEF$$#KHc'$#NHF$$#DIF$$#_KF$$#ZNF$$#R]c'$#GCE'$#NQF$$#`PF$$#SRF$$#bIE"
		+ "'$#WYF$$#[]F$$#UQD($#PRD($#WGG$$#TJG$$#TKG$$#Q]D($#_KG$$#[TG$$#ZYG$$#[YG$$#`VG$$#]cG$$#XCH$$#^cE($#NOH$$#XO5$#ZPH$$#ZNF($#IR5$#FYH$$#UP:$#F]H$$#HMG($#^SG($#QV5$#YV5$#CcH$$#MCH($#UX5$#YGH($#NCI$$#NCI$$#LDI$$#YPH($#EJI$$#V]5$#LLI$$#JPI$$#EQI$"
		+ "$#bRI$$#Qb5$#S]I($#U[I$$#CEJ$$#aJJ$$#QI6$#PJ6$#JNJ$$#QIK($#[J6$#HKK($#QSK($#TWK($#_XJ$$#YM6$#]ZJ$$#bZJ$$#H[J$$#R[J$$#Y[J$$#_]J$$#CSL(";
}
