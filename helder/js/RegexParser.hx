package helder.js;

// A pattern's parts. What its flags, or a (?ims-ims:...) group's, mean for a
// part is in it already: a set's characters have their other cases.
enum RxNode {
	RChar(c:Int);
	// (inclusive pairs, sorted and disjoint)
	RSet(ranges:Array<Int>);
	RStart(multiline:Bool);
	REnd(multiline:Bool);
	RWord(negated:Bool, word:Array<Int>);
	// (index -1: a group that captures nothing)
	RGroup(index:Int, node:RxNode);
	RLook(behind:Bool, negated:Bool, node:RxNode);
	// (a name's groups: at most one of them has matched)
	RBackref(groups:Array<Int>, fold:Bool);
	RNamedBackref(name:String, fold:Bool);
	RRepeat(node:RxNode, min:Int, max:Int, greedy:Bool, firstGroup:Int, lastGroup:Int);
	RSeq(items:Array<RxNode>);
	RAlt(options:Array<RxNode>);
}

// (a pattern's syntax error: a SyntaxError at run time, a diagnostic when
// the frontend checks a literal: Regex.check)
class RegexSyntax {
	public final message:String;

	public function new(message:String) this.message = message;
}

// (a v class's members: characters, and strings of none or several)
private typedef ClassSet = {ranges:Array<Int>, strings:Array<String>};

// JavaScript's pattern syntax: ECMA-262's grammar, with Annex B's where
// neither u nor v is a flag.
class RegexParser {
	// the code points of \p{name}: UnicodeProperties.lookup, which a program
	// whose patterns name properties installs (lower.Features)
	public static var properties:Null<String->Null<Array<Int>>> = null;

	static inline var MAX = 0x10ffff;
	static final DIGIT = [48, 57];
	static final WORD = [48, 57, 65, 90, 95, 95, 97, 122];
	static final WORD_FOLDED = [48, 57, 65, 90, 95, 95, 97, 122, 0x17f, 0x17f, 0x212a, 0x212a];
	static final SPACE = [9, 13, 32, 32, 160, 160, 0x1680, 0x1680, 0x2000, 0x200a, 0x2028, 0x2029, 0x202f, 0x202f, 0x205f, 0x205f, 0x3000, 0x3000, 0xfeff, 0xfeff];
	static final LINE = [10, 10, 13, 13, 0x2028, 0x2029];
	static final ANY = [0, MAX];

	public var groups = 0;
	// (by group: its name, or null)
	public final names:Array<Null<String>> = [];

	final p:String;
	final unicode:Bool;
	final sets:Bool;
	final named:Bool;
	final total:Int;
	var fold:Bool;
	var multiline:Bool;
	var dotAll:Bool;
	var i = 0;
	// (the names of the alternative being read, and of the ones it is in: one
	// name twice is an error unless only one of the two can match)
	var taken:Array<String> = [];

	function new(p:String, flags:String) {
		this.p = p;
		sets = flags.indexOf("v") >= 0;
		unicode = sets || flags.indexOf("u") >= 0;
		fold = flags.indexOf("i") >= 0;
		multiline = flags.indexOf("m") >= 0;
		dotAll = flags.indexOf("s") >= 0;
		// (the groups ahead: what \2 and \k are, before they are read)
		var count = 0, hasNamed = false, inClass = false, k = 0;
		while (k < p.length) {
			switch StringTools.fastCodeAt(p, k) {
				case "\\".code: k++;
				case "[".code: inClass = true;
				case "]".code: inClass = false;
				case "(".code if (!inClass):
					if (codeAt(k + 1) != "?".code) count++;
					else if (codeAt(k + 2) == "<".code && codeAt(k + 3) != "=".code && codeAt(k + 3) != "!".code) {
						count++;
						hasNamed = true;
					}
				case _:
			}
			k++;
		}
		total = count;
		named = unicode || hasNamed;
	}

	public static function parse(source:String, flags:String):{program:RxNode, groups:Int, names:Array<String>} {
		var parser = new RegexParser(source, flags);
		var program = parser.disjunction();
		if (parser.i < source.length) parser.fail("Unmatched ')'");
		return {program: parser.resolve(program), groups: parser.groups, names: parser.names};
	}

	function fail(message:String):Dynamic throw new RegexSyntax(message);

	inline function codeAt(k:Int):Int return k < p.length ? StringTools.fastCodeAt(p, k) : -1;

	// (a pair of surrogates as its character, where `pairs`)
	function pointAt(k:Int, pairs:Bool):Int {
		var c = codeAt(k);
		if (pairs && c >= 0xd800 && c <= 0xdbff) {
			var d = codeAt(k + 1);
			if (d >= 0xdc00 && d <= 0xdfff) return ((c - 0xd800) << 10) + (d - 0xdc00) + 0x10000;
		}
		return c;
	}

	inline function peek():Int return codeAt(i);

	function next():Int {
		var c = pointAt(i, unicode);
		i += c > 0xffff ? 2 : 1;
		return c;
	}

	function eat(c:Int):Bool {
		if (peek() != c) return false;
		i++;
		return true;
	}

	function eatText(s:String):Bool {
		if (p.substr(i, s.length) != s) return false;
		i += s.length;
		return true;
	}

	// ---- the structure

	function disjunction():RxNode {
		var before = taken, all = before;
		var options = [];
		do {
			taken = before.copy();
			options.push(sequence());
			all = all.concat(taken.slice(before.length));
		} while (eat("|".code));
		taken = all;
		return options.length == 1 ? options[0] : RAlt(options);
	}

	function sequence():RxNode {
		var items:Array<RxNode> = [];
		while (i < p.length && peek() != "|".code && peek() != ")".code) {
			var from = groups, atom = term();
			items.push(quantified(atom, from));
		}
		return items.length == 1 ? items[0] : RSeq(items);
	}

	function quantified(atom:RxNode, from:Int):RxNode {
		var min = 0, max = -1;
		switch peek() {
			case "*".code: i++;
			case "+".code:
				i++;
				min = 1;
			case "?".code:
				i++;
				max = 1;
			case "{".code:
				var at = i++;
				min = max = number();
				if (min >= 0 && eat(",".code)) max = number();
				if (min < 0 || !eat("}".code)) {
					if (unicode) fail("Incomplete quantifier");
					i = at;
					return atom;
				}
				if (max >= 0 && max < min) fail("numbers out of order in {} quantifier");
			case _: return atom;
		}
		switch atom {
			case RStart(_) | REnd(_) | RWord(_, _): fail("Nothing to repeat");
			case RLook(behind, _, _) if (behind || unicode): fail("Invalid quantifier");
			case _:
		}
		return RRepeat(atom, min, max, !eat("?".code), from + 1, groups);
	}

	function number():Int {
		var start = i, n = 0.0;
		while (peek() >= 48 && peek() <= 57) n = Math.min(n * 10 + codeAt(i++) - 48, 2147483647);
		return i == start ? -1 : Std.int(n);
	}

	function body():RxNode {
		var n = disjunction();
		if (!eat(")".code)) fail("Unterminated group");
		return n;
	}

	function capture(name:Null<String>):RxNode {
		var index = ++groups;
		names.push(name);
		if (name != null) {
			if (taken.indexOf(name) >= 0) fail("Duplicate capture group name");
			taken.push(name);
		}
		return RGroup(index, body());
	}

	function term():RxNode {
		var c = next();
		return switch c {
			case "^".code: RStart(multiline);
			case "$".code: REnd(multiline);
			case ".".code: RSet(dotAll ? ANY : invert(LINE));
			case "(".code:
				if (!eat("?".code)) capture(null);
				else if (eat(":".code)) RGroup(-1, body());
				else if (eat("=".code)) RLook(false, false, body());
				else if (eat("!".code)) RLook(false, true, body());
				else if (eatText("<=")) RLook(true, false, body());
				else if (eatText("<!")) RLook(true, true, body());
				else if (eat("<".code)) capture(groupName());
				else modified();
			case ")".code: fail("Unmatched ')'");
			case "[".code: characterClass();
			case "*".code | "+".code | "?".code: fail("Nothing to repeat");
			case "{".code:
				if (unicode) fail("Nothing to repeat");
				// (a brace that is a quantifier of nothing)
				var at = i;
				if (number() >= 0 && (!eat(",".code) || number() >= -1) && eat("}".code)) fail("Nothing to repeat");
				i = at;
				RChar(c);
			case "}".code | "]".code if (unicode): fail("Lone quantifier brackets");
			case "\\".code: atomEscape();
			case _: char(c);
		}
	}

	// (?ims-ims:...)
	function modified():RxNode {
		var on = modifiers(), off = eat("-".code) ? modifiers() : null;
		if (!eat(":".code) || on == "" && (off == null || off == "")) fail("Invalid group");
		if (off != null) for (k in 0...off.length) if (on.indexOf(off.charAt(k)) >= 0) fail("Repeated flag in modifiers");
		var f = fold, m = multiline, s = dotAll;
		function value(flag:String, was:Bool):Bool return on.indexOf(flag) >= 0 || was && (off == null || off.indexOf(flag) < 0);
		fold = value("i", f);
		multiline = value("m", m);
		dotAll = value("s", s);
		var n = body();
		fold = f;
		multiline = m;
		dotAll = s;
		return RGroup(-1, n);
	}

	function modifiers():String {
		var out = "";
		while (peek() == "i".code || peek() == "m".code || peek() == "s".code) {
			var flag = p.charAt(i++);
			if (out.indexOf(flag) >= 0) fail("Repeated flag in modifiers");
			out += flag;
		}
		return out;
	}

	// (after its <: an identifier, its escapes read, to its >)
	function groupName():String {
		var out = new StringBuf(), first = true;
		while (!eat(">".code)) {
			var c = pointAt(i, true);
			if (c < 0) fail("Invalid capture group name");
			i += c > 0xffff ? 2 : 1;
			if (c == "\\".code) {
				if (!eat("u".code)) fail("Invalid Unicode escape");
				c = unicodeEscape(true);
				if (c < 0) fail("Invalid Unicode escape");
			}
			if (!identifier(c, first)) fail("Invalid capture group name");
			first = false;
			add(out, c);
		}
		return first ? fail("Invalid capture group name") : out.toString();
	}

	static function identifier(c:Int, first:Bool):Bool {
		if (c < 128) return c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 36 || c == 95 || !first && c >= 48 && c <= 57;
		if (!first && (c == 0x200c || c == 0x200d)) return true;
		// (every letter, where the tables are not there)
		return properties == null || RegexCase.has(properties(first ? "ID_Start" : "ID_Continue"), c);
	}

	static function add(out:StringBuf, c:Int):Void {
		if (c > 0xffff) {
			out.addChar(0xd800 + ((c - 0x10000) >> 10));
			c = 0xdc00 + (c & 1023);
		}
		out.addChar(c);
	}

	function resolve(n:RxNode):RxNode return switch n {
		case RNamedBackref(name, f):
			var at = [for (k in 0...names.length) if (names[k] == name) k + 1];
			if (at.length == 0) fail("Invalid named capture referenced");
			RBackref(at, f);
		case RGroup(k, x): RGroup(k, resolve(x));
		case RLook(b, neg, x): RLook(b, neg, resolve(x));
		case RRepeat(x, min, max, g, a, z): RRepeat(resolve(x), min, max, g, a, z);
		case RSeq(xs): RSeq(xs.map(resolve));
		case RAlt(xs): RAlt(xs.map(resolve));
		case _: n;
	}

	// ---- characters

	function char(c:Int):RxNode {
		if (!fold) return RChar(c);
		var all = RegexCase.close([c, c], unicode);
		return all.length == 2 && all[0] == all[1] ? RChar(c) : RSet(all);
	}

	// (a set's characters as the flags have them)
	function folded(ranges:Array<Int>):Array<Int> return fold ? RegexCase.close(ranges, unicode) : ranges;

	static function invert(ranges:Array<Int>):Array<Int> {
		var out = [], from = 0, k = 0;
		while (k < ranges.length) {
			if (ranges[k] > from) {
				out.push(from);
				out.push(ranges[k] - 1);
			}
			from = ranges[k + 1] + 1;
			k += 2;
		}
		if (from <= MAX) {
			out.push(from);
			out.push(MAX);
		}
		return out;
	}

	function word():Array<Int> return unicode && fold ? WORD_FOLDED : WORD;

	function atomEscape():RxNode {
		if (i >= p.length) fail("\\ at end of pattern");
		var c = peek();
		if (c == "b".code || c == "B".code) {
			i++;
			return RWord(c == "B".code, word());
		}
		if (c >= "1".code && c <= "9".code) {
			var at = i, n = number();
			if (n <= total) return RBackref([n], fold);
			if (unicode) fail("Invalid escape");
			i = at;
		}
		if (c == "k".code && named) {
			i++;
			if (!eat("<".code)) fail("Invalid named reference");
			return RNamedBackref(groupName(), fold);
		}
		var set = classEscape();
		return set != null ? RSet(folded(set)) : char(characterEscape(false));
	}

	// (\d \D \w \W \s \S \p{...}: their characters, else null)
	function classEscape():Null<Array<Int>> {
		var c = peek();
		var set = switch c {
			case "d".code | "D".code: DIGIT;
			case "w".code | "W".code: word();
			case "s".code | "S".code: SPACE;
			case "p".code | "P".code if (unicode):
				i++;
				var close = p.indexOf("}", i);
				if (!eat("{".code) || close < 0) fail("Invalid property name");
				var name = p.substring(i, close), found = properties == null ? null : properties(name);
				i = close;
				if (found == null) fail("Invalid property name");
				// (v's complement is of the characters with their cases)
				sets ? folded(found) : found;
			case _: return null;
		}
		i++;
		return c < 97 ? invert(set) : set;
	}

	function characterEscape(inClass:Bool):Int {
		var c = next();
		switch c {
			case "n".code: return 10;
			case "r".code: return 13;
			case "t".code: return 9;
			case "v".code: return 11;
			case "f".code: return 12;
			case "c".code:
				var l = peek();
				if (l >= 65 && l <= 90 || l >= 97 && l <= 122 || inClass && !unicode && (l >= 48 && l <= 57 || l == 95)) {
					i++;
					return l & 31;
				}
				if (unicode) fail("Invalid unicode escape");
				i--;
				return "\\".code;
			case "x".code:
				var h = hex(2);
				if (h >= 0) return h;
				if (unicode) fail("Invalid escape");
			case "u".code:
				var h = unicodeEscape(unicode);
				if (h >= 0) return h;
				if (unicode) fail("Invalid Unicode escape");
			case _ if (c >= 48 && c <= 57):
				if (c == 48 && !(peek() >= 48 && peek() <= 57)) return 0;
				if (unicode) fail("Invalid decimal escape");
				// (Annex B's octal: up to three digits, below 256)
				if (c < 56) {
					var v = c - 48, most = c < 52 ? 2 : 1;
					while (most-- > 0 && peek() >= 48 && peek() < 56) v = v * 8 + codeAt(i++) - 48;
					return v;
				}
			case "k".code if (named && !unicode): fail("Invalid escape");
			case _:
				if (unicode && "^$\\.*+?()[]{}|/".indexOf(String.fromCharCode(c)) < 0 && !(c == "-".code && inClass)) fail("Invalid escape");
		}
		return c;
	}

	// (after its u: \u{...}, \uXXXX and, with u, a pair of them as one; -1 for none)
	function unicodeEscape(full:Bool):Int {
		if (full && eat("{".code)) {
			var v = 0.0, from = i;
			while (digit(peek()) >= 0 && v <= MAX) v = v * 16 + digit(codeAt(i++));
			return i == from || v > MAX || !eat("}".code) ? -1 : Std.int(v);
		}
		var h = hex(4);
		if (full && h >= 0xd800 && h <= 0xdbff) {
			var at = i;
			if (eatText("\\u")) {
				var l = hex(4);
				if (l >= 0xdc00 && l <= 0xdfff) return ((h - 0xd800) << 10) + (l - 0xdc00) + 0x10000;
				i = at;
			}
		}
		return h;
	}

	static function digit(c:Int):Int return c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;

	function hex(n:Int):Int {
		var v = 0;
		for (k in 0...n) {
			var d = digit(codeAt(i + k));
			if (d < 0) return -1;
			v = v * 16 + d;
		}
		i += n;
		return v;
	}

	// ---- classes

	function characterClass():RxNode {
		if (sets) return classOf(setClass());
		var negated = eat("^".code), ranges:Array<Int> = [];
		function one(c:Int) {
			ranges.push(c);
			ranges.push(c);
		}
		while (!eat("]".code)) {
			if (i >= p.length) fail("Unterminated character class");
			var lo = classAtom(ranges);
			if (peek() != "-".code || codeAt(i + 1) == "]".code || i + 1 >= p.length) {
				if (lo >= 0) one(lo);
				continue;
			}
			i++;
			var hi = classAtom(ranges);
			if (lo < 0 || hi < 0) {
				// (a class escape is no end of a range: Annex B takes the dash as itself)
				if (unicode) fail("Invalid character class");
				if (lo >= 0) one(lo);
				if (hi >= 0) one(hi);
				one("-".code);
				continue;
			}
			if (hi < lo) fail("Range out of order in character class");
			ranges.push(lo);
			ranges.push(hi);
		}
		var all = folded(UnicodeProperties.normalize(ranges));
		return RSet(negated ? invert(all) : all);
	}

	// (a member: a character, or -1 after adding an escape's characters)
	function classAtom(ranges:Array<Int>):Int {
		var c = next();
		if (c != "\\".code) return c;
		if (i >= p.length) fail("\\ at end of pattern");
		if (eat("b".code)) return 8;
		var set = classEscape();
		if (set == null) return characterEscape(true);
		for (r in set) ranges.push(r);
		return -1;
	}

	// (a v class as a node: its strings, the longest first, then its characters)
	function classOf(set:ClassSet):RxNode {
		if (set.strings.length == 0) return RSet(set.ranges);
		var strings = set.strings.copy();
		strings.sort((a, b) -> b.length - a.length);
		var options = [for (s in strings) if (s != "") textNode(s)];
		options.push(RSet(set.ranges));
		if (strings.indexOf("") >= 0) options.push(RSeq([]));
		return RGroup(-1, RAlt(options));
	}

	function textNode(s:String):RxNode return RSeq([for (c in points(s)) char(c)]);

	static function points(s:String):Array<Int> {
		var out = [], k = 0;
		while (k < s.length) {
			var c = StringTools.fastCodeAt(s, k++);
			if (c >= 0xd800 && c <= 0xdbff && k < s.length) {
				var d = StringTools.fastCodeAt(s, k);
				if (d >= 0xdc00 && d <= 0xdfff) {
					c = ((c - 0xd800) << 10) + (d - 0xdc00) + 0x10000;
					k++;
				}
			}
			out.push(c);
		}
		return out;
	}

	// (strings equal but for case are one)
	function keyOf(s:String):String return fold ? [for (c in points(s)) RegexCase.canonical(c, true)].join(",") : s;

	// after its [: a union of members, or an intersection or a difference of operands
	function setClass():ClassSet {
		var negated = eat("^".code), out:ClassSet = {ranges: [], strings: []}, op = "", first = true;
		while (!eat("]".code)) {
			if (i >= p.length) fail("Unterminated character class");
			var sign = p.substr(i, 2);
			if (sign == "&&" || sign == "--") {
				if (first || op != "" && op != sign) fail("Invalid set operation in character class");
				op = sign;
				i += 2;
				if (peek() == "&".code) fail("Invalid character in character class");
				var right = setOperand();
				if (right.char >= 0 && peek() == "-".code && codeAt(i + 1) != "-".code) fail("Invalid set operation in character class");
				out = combine(out, right, op == "&&");
				continue;
			}
			if (op != "") fail("Invalid set operation in character class");
			var member = setOperand();
			if (member.char >= 0 && peek() == "-".code && codeAt(i + 1) != "-".code) {
				i++;
				var to = setOperand();
				if (to.char < 0) fail("Invalid character class");
				if (to.char < member.char) fail("Range out of order in character class");
				member = {ranges: folded([member.char, to.char]), strings: [], char: -1};
				if (op == "" && isOperator()) fail("Invalid set operation in character class");
			}
			// (an operator's left side is one operand)
			if (!first && isOperator()) fail("Invalid set operation in character class");
			first = false;
			out = {
				ranges: UnicodeProperties.normalize(out.ranges.concat(member.ranges)),
				strings: out.strings.concat([for (s in member.strings) if (!holds(out.strings, s)) s])
			};
		}
		if (!negated) return out;
		if (out.strings.length > 0) fail("Negated character class may contain strings");
		return {ranges: invert(out.ranges), strings: []};
	}

	function isOperator():Bool return p.substr(i, 2) == "&&" || p.substr(i, 2) == "--";

	function holds(strings:Array<String>, s:String):Bool return Lambda.exists(strings, x -> keyOf(x) == keyOf(s));

	function combine(a:ClassSet, b:ClassSet, both:Bool):ClassSet {
		// (a and b: neither outside a nor outside b; a without b: neither outside a nor in b)
		var out = UnicodeProperties.normalize(invert(a.ranges).concat(both ? invert(b.ranges) : b.ranges));
		return {ranges: invert(out), strings: [for (s in a.strings) if (holds(b.strings, s) == both) s]};
	}

	// (char: the operand is that one character, else -1)
	function setOperand():{ranges:Array<Int>, strings:Array<String>, char:Int} {
		if (i >= p.length) fail("Unterminated character class");
		if (eat("[".code)) {
			var inner = setClass();
			return {ranges: inner.ranges, strings: inner.strings, char: -1};
		}
		if (eatText("\\q{")) {
			var ranges = [], strings = [];
			do {
				var s = new StringBuf(), n = 0, c = -1;
				while (peek() != "|".code && peek() != "}".code) {
					add(s, c = setCharacter());
					n++;
				}
				if (n == 1) {
					ranges.push(c);
					ranges.push(c);
				} else strings.push(s.toString());
			} while (eat("|".code));
			if (!eat("}".code)) fail("Invalid escape");
			return {ranges: folded(UnicodeProperties.normalize(ranges)), strings: strings, char: -1};
		}
		if (peek() == "\\".code) {
			i++;
			var set = classEscape();
			if (set != null) return {ranges: folded(set), strings: [], char: -1};
			i--;
		}
		var c = setCharacter();
		return {ranges: folded([c, c]), strings: [], char: c};
	}

	function setCharacter():Int {
		if (i >= p.length) fail("Unterminated character class");
		var c = next();
		if (c == "\\".code) {
			if (i >= p.length) fail("\\ at end of pattern");
			if (eat("b".code)) return 8;
			if (peek() >= 0 && "&-!#%,:;<=>@`~".indexOf(p.charAt(i)) >= 0) return next();
			return characterEscape(true);
		}
		if (c < 128) {
			var text = String.fromCharCode(c);
			if ("()[]{}/-|".indexOf(text) >= 0 || peek() == c && "&!#$%*+,.:;<=>?@^`~".indexOf(text) >= 0) fail("Invalid character in character class");
		}
		return c;
	}
}
