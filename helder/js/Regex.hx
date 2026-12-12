package helder.js;

import helder.js.RegexParser;
import helder.js.Shapes;
import helder.js.Values;
import helder.js.Lib.*;
#if (target.name == "hxmc")
import hxmc.ReadOnlySpan;
import hxmc.rt.StrView;
import hxmc.simd.U8x16;
import hxmc.unsafe.UInt8;
#end

class JsRegExp extends JsObject {
	public var source:String;
	public var flags:String;
	// (shared by the RegExps of one source and flags: Regex.compile)
	public var compiled:Compiled;
	override public function tag():String return "RegExp";
}

// A RegExp String Iterator: matchAll's matches, one a step.
class JsMatches extends JsObject {
	public final regexp:Dynamic;
	public final text:String;
	public final global:Bool;
	public final unicode:Bool;
	public var done = false;

	public function new(proto:JsObject, regexp:Dynamic, text:String, flags:String) {
		super(proto);
		this.regexp = regexp;
		this.text = text;
		global = flags.indexOf("g") >= 0;
		unicode = Regex.full(flags);
	}
}

// A pattern parsed, with what its matches need: the flags as bits, the code
// units a match can start with (inclusive pairs; null: any, or the empty
// string matches), whether it starts at a line's start.
class Compiled {
	public final matcher:RegexMatcher;
	public final groups:Int;
	public final names:Array<String>;
	public final bits:Int;
	public final flags:String;
	public final first:Null<Array<Int>>;
	// (a string of code units every match holds, starting reqMin to reqMax (-1: any number) code units after the
	// match's start: no match starts where it cannot be found that far on; null where there is none to rely on)
	// (where first is null: the code units a match can start with after all, its parts that can match nothing passed
	// over to the ones after them, and whether one can also start at 0 (a ^ first) or at the end (a $ after those
	// parts); null where a match can be empty anywhere)
	final edge:Null<helder.js.RegexMatcher.CharSet>;
	final edgeZero:Bool;
	final edgeEnd:Bool;
	final reqLit:Null<String>;
	final reqMin:Int;
	final reqMax:Int;
	// (reqLit's last search: in what, from where, found where)
	var reqText:Null<String> = null;
	var reqFrom = 0;
	var reqAt = -1;
	// (the code units at offsets 1, 2, ... of every match, while they are
	// known: a place first allows is passed over when one of them differs)
	public final lead:Null<Array<helder.js.RegexMatcher.CharSet>>;
	// (a pattern that starts with \b, its first code units all word ones: a match starts after none, these)
	public final boundary:Null<helder.js.RegexMatcher.CharSet>;
	// (first's ASCII code units, by code unit + SIMD nibble/256-byte LUT for Latin1 scan)
	public final ascii:Null<haxe.ds.Vector<Bool>>;
	#if (target.name == "hxmc")
	public final simdLut:Null<haxe.io.Bytes>;
	// 0 = no char in 128..255 matches, 1 = all chars in 128..255 match, 2 = some match
	public final highMode:Int;
	// (lead's first as simdLut is first's, when neither has a character past ASCII: both scanned at once)
	public final pairLut:Null<haxe.io.Bytes>;
	#end
	// (leading literal prefix for SIMD/SWAR indexOf scan; literalOnly when entire pattern is just prefix with 0 groups)
	public final prefix:Null<String>;
	public final literalOnly:Bool;
	// (0-group non-unicode single char-class or char-class+ fast matcher)
	public final fastSet:Null<helder.js.RegexMatcher.CharSet>;
	public final fastMin:Int;
	public final fastMax:Int;
	// (0-group non-unicode sequence of characters, sets and greedy repeats of them where a repeat's set meets none
	// after it: what it gives back no later step could take, so matching it greedily is what backtracking would)
	public final linear:Null<Array<helder.js.RegexMatcher.CharSet>>;
	public final linearMin:Null<Array<Int>>;
	public final linearMax:Null<Array<Int>>;
	// (and \b, its set the word characters and its max BOUNDARY, and literal alternatives, optional where their min is 0:
	// the one step tried each way, the steps after it from there; null where linear has neither)
	final linearAlts:Null<Array<Array<String>>>;
	// (each alternatives' step's alternatives by the code unit a match of theirs starts with, in their order: [0, 128)
	// an ASCII one's, 128 any other's, 129 the end's (the empty ones alone))
	final linearBuckets:Null<Array<Null<Array<Array<String>>>>>;
	// (linear's first steps where each is one character: compared as a string, not stepped through)
	final linearLead:String;
	static inline var BOUNDARY = -2;
	// (linear's pattern starts with ^ or ends with $, not multiline)
	final linearStart:Bool;
	final linearEnd:Bool;
	#if (target.name == "hxmc")
	// (fastSet's and linear's tables for spanKernel)
	final fastLut:Null<haxe.io.Bytes>;
	final linearLuts:Null<Array<haxe.io.Bytes>>;
	#end
	// (a match starts where the subject does, or a line if ANCHOR_LINE)
	public final anchor:Int;
	// (a group has a name: a match has groups)
	public final named:Bool;
	// (a match's groups': its names in order, when they are distinct)
	public final groupShape:Null<Shape>;

	public static inline var ANCHOR_NONE = 0;
	public static inline var ANCHOR_LINE = 1;
	public static inline var ANCHOR_START = 2;

	public function new(source:String, flags:String, bits:Int) {
		var parsed = RegexParser.parse(source, flags), unicode = bits & Regex.UNICODE != 0;
		matcher = new RegexMatcher(parsed.program, parsed.groups, unicode);
		groups = parsed.groups;
		names = parsed.names;
		this.bits = bits;
		this.flags = flags;
		first = firsts(parsed.program, unicode);
		if (first == null) {
			ascii = null;
			#if (target.name == "hxmc")
			simdLut = null;
			highMode = 0;
			#end
		} else {
			var av = new haxe.ds.Vector<Bool>(128);
			#if (target.name == "hxmc")
			var lut = haxe.io.Bytes.alloc(32 + 256);
			for (h in 0...8) lut.set(16 + h, 1 << h);
			#end
			for (c in 0...128) {
				var ok = starts(c);
				av[c] = ok;
				#if (target.name == "hxmc")
				if (ok) {
					var lo = c & 0x0F;
					lut.set(lo, lut.get(lo) | (1 << (c >> 4)));
					lut.set(32 + c, 1);
				}
				#end
			}
			#if (target.name == "hxmc")
			var hiCount = 0;
			for (c in 128...256) {
				if (starts(c)) {
					lut.set(32 + c, 1);
					hiCount++;
				}
			}
			simdLut = lut;
			highMode = hiCount == 0 ? 0 : (hiCount == 128 ? 1 : 2);
			#end
			ascii = av;
		}
		anchor = anchored(parsed.program);
		var e = first == null && anchor == ANCHOR_NONE ? starters(parsed.program, unicode) : null;
		edge = e == null || e.nullable ? null : new helder.js.RegexMatcher.CharSet(UnicodeProperties.normalize(e.set));
		edgeZero = edge != null && e.zero;
		edgeEnd = edge != null && e.end;
		var req = flags.indexOf("i") < 0 ? required(parsed.program, unicode) : null;
		reqLit = req == null ? null : req.lit;
		reqMin = req == null ? 0 : req.min;
		reqMax = req == null ? 0 : req.max;
		var leads = [];
		if (!unicode && first != null && anchor == ANCHOR_NONE) while (leads.length < 4) {
			var r = at(parsed.program, leads.length + 1);
			if (r == null) break;
			leads.push(new helder.js.RegexMatcher.CharSet(UnicodeProperties.normalize(r)));
		}
		lead = leads.length == 0 ? null : leads;
		var word = anchor == ANCHOR_NONE && first != null ? leadWord(parsed.program) : null;
		boundary = word != null && covers(word, first) ? new helder.js.RegexMatcher.CharSet(word) : null;
		#if (target.name == "hxmc")
		pairLut = lead != null && highMode == 0 && lead[0].ranges[lead[0].ranges.length - 1] < 128 ? nibbles(lead[0]) : null;
		#end
		var pbuf = new StringBuf();
		var exact = !unicode && anchor == ANCHOR_NONE && literalPrefix(parsed.program, pbuf);
		prefix = !unicode && anchor == ANCHOR_NONE && pbuf.length > 0 ? pbuf.toString() : null;
		literalOnly = exact && groups == 0 && prefix != null;
		if (!unicode && !literalOnly && groups == 0 && anchor == ANCHOR_NONE) {
			var sr = simpleRun(parsed.program);
			if (sr != null) {
				fastSet = new helder.js.RegexMatcher.CharSet(sr.ranges);
				fastMin = sr.min;
				fastMax = sr.max;
			} else {
				fastSet = null;
				fastMin = 0;
				fastMax = 0;
			}
		} else {
			fastSet = null;
			fastMin = 0;
			fastMax = 0;
		}
		var edges = [false, false];
		var steps = fastSet == null && !literalOnly && !unicode && groups == 0 && anchor != ANCHOR_LINE && flags.indexOf("i") < 0
			? linearSteps(parsed.program, edges) : null;
		linearStart = edges[0];
		linearEnd = edges[1];
		var lead = new StringBuf();
		if (steps != null && (steps.length > 1 || edges[0] || edges[1])) {
			while (steps.length > 0 && steps[0].alts == null && steps[0].min == 1 && steps[0].max == 1 && steps[0].ranges.length == 2
				&& steps[0].ranges[0] == steps[0].ranges[1])
				lead.addChar(steps.shift().ranges[0]);
			linear = [for (st in steps) new helder.js.RegexMatcher.CharSet(st.ranges)];
			linearMin = [for (st in steps) st.min];
			linearMax = [for (st in steps) st.max];
			linearAlts = Lambda.exists(steps, st -> st.alts != null || st.max == BOUNDARY) ? [for (st in steps) st.alts] : null;
			linearBuckets = linearAlts == null ? null : [for (alts in linearAlts) alts == null ? null : buckets(alts)];
		} else {
			linear = null;
			linearMin = null;
			linearMax = null;
			linearAlts = null;
			linearBuckets = null;
		}
		linearLead = lead.toString();
		#if (target.name == "hxmc")
		fastLut = fastSet != null ? nibbles(fastSet) : null;
		linearLuts = linear != null ? [for (set in linear) nibbles(set)] : null;
		#end
		var own = [for (n in names) if (n != null) n];
		named = own.length > 0;
		groupShape = named && Lambda.count([for (n in own) n => true]) == own.length ? Shapes.literal(own) : null;
	}

	// (what a match of n can start with: the code units of its first part that takes one, where the parts before it can
	// take nothing (nullable: all can), and whether it can start only at 0 (zero, a ^ that is not multiline) or only at
	// the end (end, such a $); null where unknown: a multiline anchor, a backreference, a code unit past the BMP's
	// surrogates in unicode mode)
	static function starters(n:RxNode, unicode:Bool):Null<{set:Array<Int>, zero:Bool, end:Bool, nullable:Bool}> return switch n {
		case RChar(c): c >= 0xd800 ? null : {set: [c, c], zero: false, end: false, nullable: false};
		case RSet(ranges):
			ranges.length == 0 || ranges[ranges.length - 1] >= 0xd800 && unicode ? null : {set: ranges, zero: false, end: false, nullable: false};
		case RGroup(_, x): starters(x, unicode);
		case RStart(false): {set: [], zero: true, end: false, nullable: false};
		case REnd(false): {set: [], zero: false, end: true, nullable: false};
		case RWord(_, _) | RLook(_, _, _): {set: [], zero: false, end: false, nullable: true};
		case RRepeat(x, min, max, _, _, _):
			if (max == 0) {set: [], zero: false, end: false, nullable: true} else {
				var r = starters(x, unicode);
				r == null ? null : {set: r.set, zero: r.zero, end: r.end, nullable: min == 0 || r.nullable};
			}
		case RSeq(items):
			var set = [], zero = false, end = false;
			for (it in items) {
				var r = starters(it, unicode);
				if (r == null) return null;
				set = set.concat(r.set);
				zero = zero || r.zero;
				end = end || r.end;
				if (!r.nullable) return {set: set, zero: zero, end: end, nullable: false};
			}
			{set: set, zero: zero, end: end, nullable: true};
		case RAlt(options):
			var set = [], zero = false, end = false, nullable = false;
			for (o in options) {
				var r = starters(o, unicode);
				if (r == null) return null;
				set = set.concat(r.set);
				zero = zero || r.zero;
				end = end || r.end;
				nullable = nullable || r.nullable;
			}
			{set: set, zero: zero, end: end, nullable: nullable};
		case _: null;
	}

	// (the fewest and most code units a match of n takes, -1 for no most)
	static function widths(n:RxNode, unicode:Bool):{min:Int, max:Int} return switch n {
		case RChar(c): {min: c > 0xffff ? 2 : 1, max: c > 0xffff ? 2 : 1};
		case RSet(ranges): {min: 1, max: unicode && ranges[ranges.length - 1] > 0xffff ? 2 : 1};
		case RStart(_) | REnd(_) | RWord(_, _) | RLook(_, _, _): {min: 0, max: 0};
		case RGroup(_, x): widths(x, unicode);
		case RBackref(_, _) | RNamedBackref(_, _): {min: 0, max: -1};
		case RRepeat(x, min, max, _, _, _):
			var w = widths(x, unicode);
			{min: w.min * min, max: max < 0 || w.max < 0 ? (w.max == 0 ? 0 : -1) : w.max * max};
		case RSeq(items):
			var lo = 0, hi = 0;
			for (it in items) {
				var w = widths(it, unicode);
				lo += w.min;
				hi = hi < 0 || w.max < 0 ? -1 : hi + w.max;
			}
			{min: lo, max: hi};
		case RAlt(options):
			var lo = -1, hi = 0;
			for (o in options) {
				var w = widths(o, unicode);
				if (lo < 0 || w.min < lo) lo = w.min;
				hi = hi < 0 || w.max < 0 ? -1 : (w.max > hi ? w.max : hi);
			}
			{min: lo < 0 ? 0 : lo, max: hi};
	}

	// (the longest run of characters every match of n holds, from its sequence and the groups in it, and how far after
	// the match's start it can start; null where it has none)
	static function required(n:RxNode, unicode:Bool):Null<{lit:String, min:Int, max:Int}> {
		var best:Null<{lit:String, min:Int, max:Int}> = null;
		var run = new StringBuf(), runMin = 0, runMax = 0, lo = 0, hi = 0;
		function close() {
			if (run.length > 0 && (best == null || run.length > best.lit.length)) best = {lit: run.toString(), min: runMin, max: runMax};
			run = new StringBuf();
		}
		function walk(n:RxNode):Void switch n {
			// (a code unit no surrogate: the same in every mode)
			case RChar(c) if (c < 0xd800 || c > 0xdfff && c <= 0xffff):
				if (run.length == 0) {
					runMin = lo;
					runMax = hi;
				}
				run.addChar(c);
				lo++;
				if (hi >= 0) hi++;
			case RGroup(_, x): walk(x);
			case RSeq(items): for (it in items) walk(it);
			case _:
				var w = widths(n, unicode);
				// (one that takes nothing leaves the run whole: an anchor, a lookaround, \b)
				if (w.max != 0) close();
				lo += w.min;
				hi = hi < 0 || w.max < 0 ? -1 : hi + w.max;
		}
		walk(n);
		close();
		return best;
	}

	static function literalPrefix(n:RxNode, buf:StringBuf):Bool return switch n {
		case RChar(c) if (c < 0xd800):
			buf.addChar(c);
			true;
		case RGroup(_, x): literalPrefix(x, buf);
		case RSeq(items):
			for (it in items) if (!literalPrefix(it, buf)) return false;
			true;
		case _: false;
	}

	// (an alternation's options where each is a string of characters, its first characters as pairs in firsts)
	static function literals(n:RxNode, firsts:Array<Int>):Null<Array<String>> {
		var options = switch n {
			case RGroup(-1, RAlt(options)): options;
			case RGroup(-1, x): [x];
			case _: return null;
		}
		var out = [];
		for (o in options) {
			var buf = new StringBuf();
			if (!literalPrefix(o, buf)) return null;
			var t = buf.toString();
			if (t.length == 0) return null;
			out.push(t);
			firsts.push(t.charCodeAt(0));
			firsts.push(t.charCodeAt(0));
		}
		return out;
	}

	// (alternatives by the code unit that starts them, each list in their order: an empty one is in every list, as it
	// matches whatever follows; 128 holds those a code unit past ASCII can start, 129 those the end can)
	static function buckets(alts:Array<String>):Array<Array<String>> {
		// (the code units no alternative starts with share one list: the empty alternatives')
		var none = [for (a in alts) if (a.length == 0) a];
		return [for (c in 0...130) {
			var list = [for (a in alts) if (a.length == 0 || c < 128 && StringTools.fastCodeAt(a, 0) == c
				|| c == 128 && StringTools.fastCodeAt(a, 0) >= 128) a];
			list.length == none.length ? none : list;
		}];
	}

	static function linearSteps(n:RxNode, edges:Array<Bool>):Null<Array<{ranges:Array<Int>, min:Int, max:Int, alts:Array<String>}>> {
		var items = switch n {
			case RSeq(items): items;
			case RGroup(-1, RSeq(items)): items;
			case _: return null;
		};
		var steps = [];
		for (i in 0...items.length) {
			var st = switch items[i] {
				case RStart(false) if (i == 0):
					edges[0] = true;
					continue;
				case REnd(false) if (i == items.length - 1):
					edges[1] = true;
					continue;
				case RChar(c) if (c < 0xd800): {ranges: [c, c], min: 1, max: 1, alts: null};
				case RSet(ranges) if (ranges.length > 0 && ranges[ranges.length - 1] < 0xd800): {ranges: ranges, min: 1, max: 1, alts: null};
				case RRepeat(RChar(c), min, max, greedy, _, _) if (c < 0xd800 && (greedy || min == max)): {ranges: [c, c], min: min, max: max, alts: null};
				case RRepeat(RSet(ranges), min, max, greedy, _, _) if (ranges.length > 0 && ranges[ranges.length - 1] < 0xd800
					&& (greedy || min == max)): {ranges: ranges, min: min, max: max, alts: null};
				case RWord(false, word) if (word.length > 0 && word[word.length - 1] < 0xd800): {ranges: word, min: 0, max: BOUNDARY, alts: null};
				case RRepeat(x, 0, 1, true, _, _):
					var firsts = [], alts = literals(x, firsts);
					alts == null ? null : {ranges: firsts, min: 0, max: 1, alts: alts};
				case RGroup(-1, _):
					var firsts = [], alts = literals(items[i], firsts);
					alts == null ? null : {ranges: firsts, min: 1, max: 1, alts: alts};
				case _: null;
			};
			if (st == null) return null;
			steps.push(st);
		}
		// (a \b after a repeat whose set's characters are all word ones or none: never between two of them)
		for (i in 0...steps.length)
			if (steps[i].min != steps[i].max && steps[i].alts == null && steps[i].max != BOUNDARY)
				for (j in i + 1...steps.length)
					if (steps[j].max == BOUNDARY ? meets(steps[i].ranges, steps[j].ranges) && !covers(steps[j].ranges, steps[i].ranges)
						: meets(steps[i].ranges, steps[j].ranges)) return null;
		return steps;
	}

	// (the word characters of a \b a match of n starts with)
	static function leadWord(n:RxNode):Null<Array<Int>> return switch n {
		case RWord(false, word): word;
		case RGroup(_, x): leadWord(x);
		case RSeq(items) if (items.length > 0): leadWord(items[0]);
		case _: null;
	}

	// (every code unit of b's pairs in a's)
	static function covers(a:Array<Int>, b:Array<Int>):Bool {
		var set = new helder.js.RegexMatcher.CharSet(a), i = 0;
		while (i < b.length) {
			if (b[i + 1] - b[i] > 256) return false;
			for (c in b[i]...b[i + 1] + 1) if (!set.has(c)) return false;
			i += 2;
		}
		return true;
	}

	static function meets(a:Array<Int>, b:Array<Int>):Bool {
		var i = 0, j = 0;
		while (i < a.length && j < b.length) {
			if (a[i + 1] < b[j]) i += 2
			else if (b[j + 1] < a[i]) j += 2
			else return true;
		}
		return false;
	}

	static function simpleRun(n:RxNode):Null<{ranges:Array<Int>, min:Int, max:Int}> return switch n {
		case RSet(ranges) if (ranges.length > 0): {ranges: ranges, min: 1, max: 1};
		case RRepeat(RSet(ranges), min, max, true, _, _) if (min >= 1 && ranges.length > 0): {ranges: ranges, min: min, max: max};
		case RGroup(-1, x): simpleRun(x);
		case RSeq(items) if (items.length == 1): simpleRun(items[0]);
		case _: null;
	}

	// (the code units a match of n starts with, as inclusive pairs; null when
	// any can, or n matches the empty string)
	static function firsts(n:RxNode, unicode:Bool):Null<Array<Int>> return switch n {
		case RChar(c): c >= 0xd800 ? null : [c, c];
		case RSet(ranges): ranges.length == 0 || ranges[ranges.length - 1] >= 0xd800 && unicode ? null : ranges;
		case RGroup(_, x): firsts(x, unicode);
		// (what a sequence's first consumes: its assertions before it consume nothing)
		case RSeq(items):
			var i = 0;
			while (i < items.length && items[i].match(RWord(_, _) | RStart(_) | REnd(_) | RLook(_, _, _))) i++;
			i < items.length ? firsts(items[i], unicode) : null;
		case RRepeat(x, min, _, _, _, _) if (min > 0): firsts(x, unicode);
		case RAlt(options):
			var out = [];
			for (o in options) {
				var f = firsts(o, unicode);
				if (f == null) return null;
				out = out.concat(f);
			}
			out;
		case _: null;
	}

	// (a node's width when every match of it has the same, else -1)
	static function width(n:RxNode):Int return switch n {
		case RChar(_) | RSet(_): 1;
		case RStart(_) | REnd(_) | RWord(_, _) | RLook(_, _, _): 0;
		case RGroup(_, x): width(x);
		case RSeq(items):
			var w = 0;
			for (it in items) {
				var k = width(it);
				if (k < 0) return -1;
				w += k;
			}
			w;
		case RAlt(options) if (options.length > 0):
			var w = width(options[0]);
			for (o in options) if (width(o) != w) return -1;
			w;
		case RRepeat(x, min, max, _, _, _) if (min == max):
			var k = width(x);
			k < 0 ? -1 : k * min;
		case _: -1;
	}

	// (the code units at offset i of every match of n, as pairs; null when
	// unknown, or a match can end before it)
	static function at(n:RxNode, i:Int):Null<Array<Int>> return switch n {
		case RChar(c): i == 0 && c < 0xd800 ? [c, c] : null;
		case RSet(ranges): i == 0 && ranges.length > 0 ? ranges : null;
		case RGroup(_, x): at(x, i);
		case RSeq(items):
			for (it in items) {
				var w = width(it);
				if (w < 0) return at(it, i);
				if (i < w) return at(it, i);
				i -= w;
			}
			null;
		case RAlt(options) if (options.length > 0):
			var out = [];
			for (o in options) {
				var r = at(o, i);
				if (r == null) return null;
				out = out.concat(r);
			}
			out;
		case RRepeat(x, min, _, _, _, _):
			var w = width(x);
			w > 0 && i < min * w ? at(x, i % w) : null;
		case _: null;
	}

	static function anchored(n:RxNode):Int return switch n {
		case RStart(multiline): multiline ? ANCHOR_LINE : ANCHOR_START;
		case RGroup(_, x): anchored(x);
		case RSeq(items): items.length > 0 ? anchored(items[0]) : ANCHOR_NONE;
		case RAlt(options):
			var least = ANCHOR_START;
			for (o in options) if (anchored(o) < least) least = anchored(o);
			least;
		case _: ANCHOR_NONE;
	}

	// (first's pairs are in no order: an alternative's after another's)
	function starts(c:Int):Bool {
		var i = 0;
		while (i < first.length) {
			if (c >= first[i] && c <= first[i + 1]) return true;
			i += 2;
		}
		return false;
	}

	#if (target.name == "hxmc")
	static function nibbles(set:helder.js.RegexMatcher.CharSet):haxe.io.Bytes {
		var lut = haxe.io.Bytes.alloc(32 + 256);
		for (h in 0...8) lut.set(16 + h, 1 << h);
		for (c in 0...128) if (set.has(c)) {
			lut.set(c & 0x0F, lut.get(c & 0x0F) | (1 << (c >> 4)));
			lut.set(32 + c, 1);
		}
		return lut;
	}

	// (a place where first's character is followed by one of pair's: both ASCII)
	@:hxmc.kernel static function scanPairKernel(s:String, k:Int, n:Int, lut:ReadOnlySpan<UInt8>, pair:ReadOnlySpan<UInt8>):Int {
		var u = StrView.units1(s);
		var i = k;
		if (i + 17 <= n) {
			var tLo = U8x16.loadSpan(lut, 0);
			var tHi = U8x16.loadSpan(lut, 16);
			var pLo = U8x16.loadSpan(pair, 0);
			var pHi = U8x16.loadSpan(pair, 16);
			var m0f = U8x16.splat(0x0F);
			var zero = U8x16.zero();
			while (i + 17 <= n) {
				var v = U8x16.loadSpan(u, i);
				var w = U8x16.loadSpan(u, i + 1);
				var m = ((tLo.swizzle(v & m0f) & tHi.swizzle(v >>> 4)).ne(zero) & (pLo.swizzle(w & m0f) & pHi.swizzle(w >>> 4)).ne(zero)).bitmask();
				if (m != 0) return i + lowBit(m);
				i += 16;
			}
		}
		while (i + 1 < n) {
			if (lut[32 + u[i]] != 0 && pair[32 + u[i + 1]] != 0) return i;
			i++;
		}
		return -1;
	}

	static inline function lowBit(m:Int):Int {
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

	// (the first place from k before n whose code unit is not lut's: n where there is none)
	@:hxmc.kernel static function spanKernel(s:String, k:Int, n:Int, lut:ReadOnlySpan<UInt8>):Int {
		var u = StrView.units1(s);
		var i = k;
		if (i + 16 <= n) {
			var tLo = U8x16.loadSpan(lut, 0);
			var tHi = U8x16.loadSpan(lut, 16);
			var m0f = U8x16.splat(0x0F);
			var zero = U8x16.zero();
			while (i + 16 <= n) {
				var v = U8x16.loadSpan(u, i);
				var m = (tLo.swizzle(v & m0f) & tHi.swizzle(v >>> 4)).eq(zero).bitmask();
				if (m != 0) return i + lowBit(m);
				i += 16;
			}
		}
		while (i < n) {
			var c:Int = u[i];
			if (lut[32 + c] == 0) return i;
			i++;
		}
		return n;
	}

	@:hxmc.kernel static function scanOneKernel(s:String, k:Int, n:Int, lut:ReadOnlySpan<UInt8>, highMode:Int):Int {
		var u = StrView.units1(s);
		var i = k;
		if (i + 16 <= n) {
			var tLo = U8x16.loadSpan(lut, 0);
			var tHi = U8x16.loadSpan(lut, 16);
			var m0f = U8x16.splat(0x0F);
			var zero = U8x16.zero();
			if (highMode == 0) {
				while (i + 16 <= n) {
					var v = U8x16.loadSpan(u, i);
					var m = (tLo.swizzle(v & m0f) & tHi.swizzle(v >>> 4)).ne(zero).bitmask();
					if (m != 0) return i + lowBit(m);
					i += 16;
				}
			} else if (highMode == 1) {
				var v128 = U8x16.splat(128);
				while (i + 16 <= n) {
					var v = U8x16.loadSpan(u, i);
					var m = ((tLo.swizzle(v & m0f) & tHi.swizzle(v >>> 4)).ne(zero) | v.ge(v128)).bitmask();
					if (m != 0) return i + lowBit(m);
					i += 16;
				}
			} else {
				var v128 = U8x16.splat(128);
				while (i + 16 <= n) {
					var v = U8x16.loadSpan(u, i);
					var m = ((tLo.swizzle(v & m0f) & tHi.swizzle(v >>> 4)).ne(zero) | v.ge(v128)).bitmask();
					while (m != 0) {
						var bit = lowBit(m);
						var pos = i + bit;
						var c:Int = u[pos];
						if (lut[32 + c] != 0) return pos;
						m &= m - 1;
					}
					i += 16;
				}
			}
		}
		while (i < n) {
			var c:Int = u[i];
			if (lut[32 + c] != 0) return i;
			i++;
		}
		return -1;
	}
	#end

	// the first position from k on a match can start at, else -1
	public function scan(s:String, k:Int):Int {
		var n = s.length;
		if (prefix != null) return k <= n ? s.indexOf(prefix, k) : -1;
		if (reqLit != null) {
			// (where reqLit is next found from as near as a match at k could hold it: none, no match; a match from k on
			// holds it no more than reqMax on, so starts no sooner than reqMax before it)
			var from = k + reqMin;
			if (from > n) return -1;
			var p = s == reqText && reqFrom <= from && (reqAt < 0 || from <= reqAt) ? reqAt : s.indexOf(reqLit, from);
			reqText = s;
			reqFrom = from;
			reqAt = p;
			if (p < 0) return -1;
			if (reqMax >= 0 && p - reqMax > k) k = p - reqMax;
		}
		if (anchor != ANCHOR_NONE) {
			if (k == 0) return 0;
			if (anchor == ANCHOR_START) return -1;
			while (k <= n && !RegexMatcher.line(StringTools.fastCodeAt(s, k - 1))) k++;
			return k <= n ? k : -1;
		}
		if (first == null) {
			if (edge == null) return k;
			if (k == 0 && edgeZero) return 0;
			var asc = edge.ascii;
			while (k < n) {
				var c = StringTools.fastCodeAt(s, k);
				if (c < 128 ? asc[c] : edge.has(c)) return k;
				k++;
			}
			return edgeEnd ? n : -1;
		}
		while (true) {
			k = scanFirst(s, k, n);
			if (k < 0) return k;
			if ((boundary == null || k == 0 || !boundary.has(StringTools.fastCodeAt(s, k - 1))) && (lead == null || leads(s, k, n))) return k;
			k++;
		}
	}

	function scanFirst(s:String, k:Int, n:Int):Int {
		if (k >= n) return -1;
		#if (target.name == "hxmc")
		if (StrView.isOne(s)) return pairLut != null ? scanPairKernel(s, k, n, ReadOnlySpan.ofBytes(simdLut), ReadOnlySpan.ofBytes(pairLut)) : scanOneKernel(s, k, n, ReadOnlySpan.ofBytes(simdLut), highMode);
		#end
		var asc = ascii;
		while (k < n) {
			var c = StringTools.fastCodeAt(s, k);
			if (c < 128 ? asc[c] : starts(c)) return k;
			k++;
		}
		return -1;
	}

	function leads(s:String, k:Int, n:Int):Bool {
		for (set in lead) if (++k >= n || !set.has(StringTools.fastCodeAt(s, k))) return false;
		return true;
	}

	// (the first place from j before end whose code unit is not set's; lut its table, ASCII alone)
	static inline function span(s:String, j:Int, end:Int, set:helder.js.RegexMatcher.CharSet, lut:Null<haxe.io.Bytes>):Int {
		#if (target.name == "hxmc")
		if (lut != null && StrView.isOne(s)) {
			while (j < end) {
				j = spanKernel(s, j, end, ReadOnlySpan.ofBytes(lut));
				if (j >= end) break;
				var c = StringTools.fastCodeAt(s, j);
				if (c < 128 || !RegexCase.has(set.ranges, c)) break;
				j++;
			}
			return j;
		}
		#end
		var asc = set.ascii, rng = set.ranges;
		while (j < end) {
			var c = StringTools.fastCodeAt(s, j);
			if (!(c < 128 ? asc[c] : RegexCase.has(rng, c))) break;
			j++;
		}
		return j;
	}

	// Returns match end index (>= k) if matched at exactly k, else -1 (zero allocation!).
	public function matchEndAt(s:String, k:Int):Int {
		if (literalOnly) {
			var plen = prefix.length;
			if (k + plen > s.length) return -1;
			var i = 0;
			while (i < plen) {
				if (StringTools.fastCodeAt(s, k + i) != StringTools.fastCodeAt(prefix, i)) return -1;
				i++;
			}
			return k + plen;
		}
		if (fastSet != null) {
			var n = s.length, j = k, fs = fastSet, asc = fs.ascii, rng = fs.ranges, lim = fastMax;
			if (lim == 1) {
				if (j >= n) return -1;
				var c = StringTools.fastCodeAt(s, j);
				return (c < 128 ? asc[c] : RegexCase.has(rng, c)) ? j + 1 : -1;
			}
			var endLim = lim < 0 ? n : (k + lim < n ? k + lim : n);
			#if (target.name == "hxmc")
			j = span(s, j, endLim, fs, fastLut);
			#else
			j = span(s, j, endLim, fs, null);
			#end
			return j - k >= fastMin ? j : -1;
		}
		if (linear != null && (linearStart && k != 0 || !Strings.at(s, linearLead, k))) return -1;
		if (linearAlts != null) return linearFrom(s, 0, k + linearLead.length);
		if (linear != null) {
			var n = s.length, j = k + linearLead.length;
			for (i in 0...linear.length) {
				var set = linear[i], min = linearMin[i], max = linearMax[i];
				var end = max < 0 || j + max > n ? n : j + max, from = j;
				#if (target.name == "hxmc")
				j = max == 1 ? span(s, j, end, set, null) : span(s, j, end, set, linearLuts[i]);
				#else
				j = span(s, j, end, set, null);
				#end
				if (j - from < min) return -1;
			}
			return linearEnd && j != n ? -1 : j;
		}
		return matcher.matchInPlace(s, k) ? matcher.capEnd() : -1;
	}

	// (linear's steps from i on at j: where they end, -1 where they fail)
	function linearFrom(s:String, i:Int, j:Int):Int {
		var n = s.length;
		while (i < linear.length) {
			var set = linear[i], min = linearMin[i], max = linearMax[i], alts = linearAlts[i];
			if (alts != null) {
				// (only those the code unit at j can start; the last step before a $ only those that end at the end)
				var c = j < n ? StringTools.fastCodeAt(s, j) : -1;
				var bucket = linearBuckets[i][c < 0 ? 129 : c < 128 ? c : 128];
				var exact = linearEnd && i == linear.length - 1;
				for (a in bucket) {
					var m = a.length;
					if (exact ? j + m != n : j + m > n) continue;
					var q = 1;
					// (a's first code unit c where it has one: its bucket's)
					if (c >= 128 && m > 0 && StringTools.fastCodeAt(a, 0) != c) continue;
					while (q < m && StringTools.fastCodeAt(s, j + q) == StringTools.fastCodeAt(a, q)) q++;
					if (q < m) continue;
					var end = linearFrom(s, i + 1, j + m);
					if (end >= 0) return end;
				}
				if (min > 0) return -1;
			} else if (max == BOUNDARY) {
				var before = j > 0 && set.has(StringTools.fastCodeAt(s, j - 1)), after = j < n && set.has(StringTools.fastCodeAt(s, j));
				if (before == after) return -1;
			} else {
				var end = max < 0 || j + max > n ? n : j + max, from = j;
				#if (target.name == "hxmc")
				j = max == 1 ? span(s, j, end, set, null) : span(s, j, end, set, linearLuts[i]);
				#else
				j = span(s, j, end, set, null);
				#end
				if (j - from < min) return -1;
			}
			i++;
		}
		return linearEnd && j != n ? -1 : j;
	}

	public function attempt(s:String, k:Int):Null<Array<Int>> {
		if (literalOnly || fastSet != null || linear != null) {
			var end = matchEndAt(s, k);
			return end < 0 ? null : [k, end];
		}
		return matcher.match(s, k, groups);
	}
}

// RegExp: patterns compiled once (RegexParser, RegexMatcher), matching as
// its methods do it, and the built-ins.
@:access(helder.js.Builtins)
class Regex {
	public static var RegExpProto:JsObject;
	static var StringIteratorProto:JsObject;
	static var RegExpCtor:JsFunction;
	static var execFn:JsFunction;
	static var replaceFn:JsFunction;
	static var flagsOf:Accessor;
	// (a RegExp's shape with lastIndex alone: slot 0)
	static var plain:Shape = null;
	// (a match's array's: index, input and groups, slots 0 to 2)
	static var matched:Shape = null;

	public static function isRegExp(v:Dynamic):Bool return Std.isOfType(v, JsRegExp);

	// (IsRegExp: what its Symbol.match says, else whether it is one)
	public static function regExpLike(v:Dynamic):Bool {
		if (!isObject(v)) return false;
		var m = getKey(v, Symbols.match, v);
		return same(m, undef()) ? isRegExp(v) : Seed.truth(m);
	}

	// flags as bits
	static inline var GLOBAL = 1;
	public static inline var UNICODE = 2; // u or v
	static inline var STICKY = 4;
	static inline var INDICES = 8;

	// (u or v among the flags: a match moves by characters)
	public static function full(flags:String):Bool return flags.indexOf("u") >= 0 || flags.indexOf("v") >= 0;

	// A literal's pattern as the runtime would parse it: its syntax error, else
	// null (helder's compiler, for a diagnostic at the literal's line)
	public static function check(source:String, flags:String):Null<String> {
		if (RegexParser.properties == null) RegexParser.properties = UnicodeProperties.lookup;
		return try {
			RegexParser.parse(source, flags);
			null;
		} catch (e:RegexSyntax) e.message;
	}

	// (patterns are parsed once per source and flags: by flags, then source)
	static var cache:Map<String, Map<String, Compiled>> = [];

	static function compiled(source:String, flags:String):Compiled {
		var sources = cache.get(flags);
		if (sources == null) {
			for (k in 0...flags.length) {
				var f = flags.charAt(k);
				if ("dgimsuvy".indexOf(f) < 0 || flags.indexOf(f) != k || f == "v" && flags.indexOf("u") >= 0)
					error("SyntaxError", "Invalid flags supplied to RegExp constructor '" + flags + "'");
			}
			cache.set(flags, sources = []);
		}
		var found = sources.get(source);
		if (found != null) return found;
		var bits = 0, text = "";
		for (f in ["d", "g", "i", "m", "s", "u", "v", "y"]) if (flags.indexOf(f) >= 0) {
			text += f;
			bits |= switch f {
				case "d": INDICES;
				case "g": GLOBAL;
				case "u" | "v": UNICODE;
				case "y": STICKY;
				case _: 0;
			}
		}
		found = try new Compiled(source, text, bits) catch (e:RegexSyntax) error("SyntaxError", "Invalid regular expression: /" + source + "/" + flags + ": " + e.message);
		sources.set(source, found);
		return found;
	}

	public static function compile(source:String, flags:String):JsRegExp return initialize(allocate(RegExpProto), source, flags);

	static function allocate(proto:JsObject):JsRegExp {
		var r = new JsRegExp(proto);
		if (plain == null) {
			r.setOwn("lastIndex", 0.0, Attr.HIDDEN | Attr.LOCKED);
			plain = r.shape;
		}
		else {
			r.shape = plain;
			r.s0 = 0.0;
		}
		return r;
	}

	static function initialize(r:JsRegExp, source:String, flags:String):JsRegExp {
		r.compiled = compiled(source, flags);
		r.source = source == "" ? "(?:)" : source;
		r.flags = r.compiled.flags;
		return r;
	}

	// RegExpBuiltinExec: the match object (array with index, input, groups), or null.
	public static function exec(r:JsRegExp, s:String):Dynamic {
		// (no groups: the match's ends alone, no captures made)
		if (r.compiled.groups == 0 && r.compiled.bits & INDICES == 0) return execFast(r, s) ? whole(r, s) : null;
		var caps = execCaps(r, s);
		return caps == null ? null : result(r, s, caps);
	}

	// (RegExpBuiltinExec's captures, lastIndex read and written as it does)
	public static function execCaps(r:JsRegExp, s:String):Null<Array<Int>> {
		var c = r.compiled, bits = c.bits;
		var moves = bits & (GLOBAL | STICKY) != 0, sticky = bits & STICKY != 0, unicode = bits & UNICODE != 0;
		// (lastIndex read as the spec reads it, and ToLength'd where it may run code: a number's is only needed where it moves)
		var li:Dynamic = getLastIndex(r);
		var lastIndex = moves || !Kind.number(li) ? toLength(li) : 0.0;
		if (!moves) lastIndex = 0;
		var caps:Array<Int> = null;
		if (lastIndex <= s.length) {
			var k = Std.int(lastIndex);
			// (unicode: an index inside a surrogate pair is the pair's, the code point holding it)
			if (unicode && k > 0 && advance(s, k - 1, true) == k + 1) k--;
			if (sticky) caps = c.attempt(s, k);
			else while (k <= s.length && (k = c.scan(s, k)) >= 0) {
				caps = c.attempt(s, k);
				if (caps != null) break;
				k = advance(s, k, unicode);
			}
		}
		if (caps == null) {
			if (moves) setLastIndex(r, 0);
			return null;
		}
		if (moves) setLastIndex(r, caps[1]);
		last = r;
		lastText = s;
		lastCaps = caps;
		lastStart = caps[0];
		lastEnd = caps[1];
		return caps;
	}

	// Zero-allocation match for RegExp.prototype.test and single-pass literal replace.
	// Populates lastStart/lastEnd (and lastCaps if groups > 0) and updates lastIndex.
	static function execFast(r:JsRegExp, s:String):Bool {
		var c = r.compiled, bits = c.bits;
		var moves = bits & (GLOBAL | STICKY) != 0, sticky = bits & STICKY != 0, unicode = bits & UNICODE != 0;
		// (lastIndex read as the spec reads it, and ToLength'd where it may run code: a number's is only needed where it moves)
		var li:Dynamic = getLastIndex(r);
		var lastIndex = moves || !Kind.number(li) ? toLength(li) : 0.0;
		if (!moves) lastIndex = 0;
		var ms = -1, me = -1;
		if (lastIndex <= s.length) {
			var k = Std.int(lastIndex);
			if (unicode && k > 0 && advance(s, k - 1, true) == k + 1) k--;
			if (sticky) {
				me = c.matchEndAt(s, k);
				if (me >= 0) ms = k;
			} else if (c.literalOnly) {
				ms = s.indexOf(c.prefix, k);
				if (ms >= 0) me = ms + c.prefix.length;
			} else {
				while (k <= s.length && (k = c.scan(s, k)) >= 0) {
					me = c.matchEndAt(s, k);
					if (me >= 0) {
						ms = k;
						break;
					}
					k = advance(s, k, unicode);
				}
			}
		}
		if (ms < 0) {
			if (moves) setLastIndex(r, 0);
			return false;
		}
		if (moves) setLastIndex(r, me);
		last = r;
		lastText = s;
		lastStart = ms;
		lastEnd = me;
		lastCaps = c.groups > 0 ? c.matcher.copyCaps(c.groups) : null;
		return true;
	}

	// (the last match, as RegExp.$1 and the others read it)
	static var last:JsRegExp = null;
	static var lastText = "";
	static var lastCaps:Null<Array<Int>> = null;
	static var lastStart = 0;
	static var lastEnd = 0;

	// (lastIndex as a RegExp of lastIndex alone has it, its slot, else read and written as a property)
	static inline function getLastIndex(r:JsRegExp):Dynamic return r.shape == plain ? r.s0 : get(r, "lastIndex");

	// a call of fn on t with a0 that is the built-in exec of a RegExp whose lastIndex is a number, of a flat string: its
	// match (or null) in Slots at dst, as it runs no code; false where it is not one
	public static function quietExec(fn:Dynamic, t:Dynamic, a0:Dynamic, dst:Int):Bool {
		if (fn != execFn || !Std.isOfType(t, JsRegExp) || !Std.isOfType(a0, String)) return false;
		var r:JsRegExp = t;
		if (r.shape != plain || !Kind.number(r.s0)) return false;
		helder.js.eval.Slots.tags[dst] = false;
		helder.js.eval.Slots.refs[dst] = exec(r, a0);
		return true;
	}

	static inline function setLastIndex(r:JsRegExp, v:Int):Void if (r.shape == plain) r.s0 = v; else put(r, "lastIndex", v);

	// (r a RegExp of RegExp.prototype's, its own properties lastIndex alone,
	// the prototype's exec and flags the built-in ones: its methods skip
	// reading them, and its matches are read as captures where no one sees
	// their arrays)
	public static function pristine(r:Dynamic):Bool
		return Std.isOfType(r, JsRegExp) && (r : JsRegExp).shape == plain && (r : JsRegExp).proto == RegExpProto && untouched();

	static function untouched():Bool {
		var p = RegExpProto;
		if (!slotsKnown(p)) return same(p.getOwn("exec"), execFn) && same(p.getOwn("flags"), flagsOf);
		return execSlot >= 0 && flagsSlot >= 0 && same(p.getSlot(execSlot), execFn) && same(p.getSlot(flagsSlot), flagsOf);
	}

	// (its Symbol.replace the built-in one: String's replace goes straight to it)
	public static function replaces():Bool {
		var p = RegExpProto;
		if (!slotsKnown(p)) return same(p.getOwn(Symbols.replace), replaceFn);
		return replaceSlot >= 0 && same(p.getSlot(replaceSlot), replaceFn);
	}

	// (the prototype's slots of exec, flags and Symbol.replace, found again
	// when its shape or a dictionary's version changes: each call one read)
	static var protoShape:Shape = null;
	static var protoVersion = -1;
	static var execSlot = -1;
	static var flagsSlot = -1;
	static var replaceSlot = -1;

	static function slotsKnown(p:JsObject):Bool {
		if (p.layout != null) return false;
		var sh = p.shape;
		if (sh == protoShape && sh.version == protoVersion) return true;
		protoShape = sh;
		protoVersion = sh.version;
		execSlot = sh.slotOf("exec");
		flagsSlot = sh.slotOf("flags");
		replaceSlot = sh.slotOf(Symbols.replace);
		return true;
	}

	static function captures(r:JsRegExp, s:String, caps:Array<Int>):Array<Dynamic>
		return [for (g in 0...r.compiled.groups + 1) caps[2 * g] < 0 ? undef() : s.substring(caps[2 * g], caps[2 * g + 1])];

	// (values by group, 0 the match: the named ones; of a name's several groups the one that matched)
	static function groupsOf(c:Compiled, values:Array<Dynamic>):Dynamic {
		if (!c.named) return undef();
		var g = new JsObject(null);
		if (c.groupShape != null) {
			g.shape = c.groupShape;
			var j = 0;
			for (k in 0...c.names.length) if (c.names[k] != null) g.pushSlot(j++, values[k + 1]);
			return g;
		}
		for (k in 0...c.names.length) if (c.names[k] != null && (!g.hasOwn(c.names[k]) || !same(values[k + 1], undef()))) g.setOwn(c.names[k], values[k + 1]);
		return g;
	}

	static function whole(r:JsRegExp, s:String):Dynamic {
		var a = new JsArray(Builtins.ArrayProto, [s.substring(lastStart, lastEnd)]);
		a.length = 1;
		if (matched == null) matched = Shapes.array.with("index", 0, Shapes.KEYS, false).with("input", 0, Shapes.KEYS, false).with("groups", 0, Shapes.KEYS, false);
		a.shape = matched;
		a.s0 = lastStart;
		a.s1 = s;
		a.s2 = undef();
		return a;
	}

	static function result(r:JsRegExp, s:String, caps:Array<Int>):Dynamic {
		var items = captures(r, s, caps);
		var a = new JsArray(Builtins.ArrayProto, items);
		a.length = items.length;
		if (matched == null) matched = Shapes.array.with("index", 0, Shapes.KEYS, false).with("input", 0, Shapes.KEYS, false).with("groups", 0, Shapes.KEYS, false);
		a.shape = matched;
		a.s0 = caps[0];
		a.s1 = s;
		a.s2 = groupsOf(r.compiled, items);
		if (r.compiled.bits & INDICES != 0) {
			var pairs:Array<Dynamic> = [for (g in 0...items.length) caps[2 * g] < 0 ? undef() : array([caps[2 * g], caps[2 * g + 1]])];
			var indices:JsArray = cast array(pairs);
			indices.setOwn("groups", groupsOf(r.compiled, pairs));
			a.setOwn("indices", indices);
		}
		return a;
	}

	static function toLength(v:Dynamic):Float {
		var n = toIntegerOrInfinity(v);
		return n < 0 ? 0 : Math.min(n, 9007199254740991.0);
	}

	// AdvanceStringIndex
	static function advance(s:String, k:Int, unicode:Bool):Int {
		if (unicode && k + 1 < s.length) {
			var c = StringTools.fastCodeAt(s, k);
			if (c >= 0xd800 && c <= 0xdbff) {
				var d = StringTools.fastCodeAt(s, k + 1);
				if (d >= 0xdc00 && d <= 0xdfff) return k + 2;
			}
		}
		return k + 1;
	}

	// (after an empty match: lastIndex one on, so the next one is another)
	static function step(r:Dynamic, s:String, unicode:Bool):Void {
		var k = toLength(get(r, "lastIndex"));
		put(r, "lastIndex", k < s.length ? advance(s, Std.int(k), unicode) : k + 1);
	}

	// RegExpExec: by its exec method, which may be its own
	static function regExpExec(r:Dynamic, s:String):Dynamic {
		if (pristine(r)) return exec(r, s);
		var f = get(r, "exec");
		if (same(f, execFn) && isRegExp(r)) return exec(r, s);
		if (!isCallable(f)) return exec(thisRegExp(r, "exec"), s);
		var v = call(f, r, [s]);
		return v == null || isObject(v) ? v : error("TypeError", "exec result must be an object or null");
	}

	static function thisRegExp(t:Dynamic, name:String):JsRegExp {
		if (!isRegExp(t)) error("TypeError", "RegExp.prototype." + name + " requires that 'this' be a RegExp object");
		return t;
	}

	static function thisObject(t:Dynamic, name:String):Dynamic
		return isObject(t) ? t : error("TypeError", "RegExp.prototype." + name + " called on non-object");

	public static function create(source:String, flags:String):Dynamic return compile(source, flags);

	public static function setup():Void {
		var p = RegExpProto = new JsObject(Builtins.ObjectProto);
		RegExpCtor = Builtins.constructor("RegExp", 2, p, (_, a, nt) -> {
			var pattern:Dynamic = arg(a, 0), flags:Dynamic = arg(a, 1), like = regExpLike(pattern);
			if (nt == undef()) {
				if (like && flags == undef() && same(get(pattern, "constructor"), RegExpCtor)) return pattern;
				nt = RegExpCtor;
			}
			if (isRegExp(pattern)) {
				if (flags == undef()) flags = (pattern : JsRegExp).flags;
				pattern = (pattern : JsRegExp).source;
			} else if (like) {
				var source = get(pattern, "source");
				if (flags == undef()) flags = get(pattern, "flags");
				pattern = source;
			}
			return from(allocate(protoFrom(nt, p)), pattern, flags);
		});
		function method(name:String, arity:Int, fn:(Dynamic, Array<Dynamic>) -> Dynamic) Builtins.method(p, name, arity, (t, a, _) -> fn(t, a));
		Builtins.fixed(p, "exec", 1, (t, a0:Dynamic, _, _) -> exec(thisRegExp(t, "exec"), Seed.text(a0)));
		execFn = p.getOwn("exec");
		var flags = [["hasIndices", "d"], ["global", "g"], ["ignoreCase", "i"], ["multiline", "m"], ["dotAll", "s"], ["unicode", "u"], ["unicodeSets", "v"], ["sticky", "y"]];
		Builtins.getter(p, "source", t -> same(t, p) ? "(?:)" : escapeSource(thisRegExp(t, "source").source));
		for (f in flags) Builtins.getter(p, f[0], t -> same(t, p) ? undef() : (thisRegExp(t, f[0]).flags.indexOf(f[1]) >= 0 : Dynamic));
		Builtins.getter(p, "flags", t -> [for (f in flags) if (Seed.truth(get(thisObject(t, "flags"), f[0]))) f[1]].join(""));
		flagsOf = p.getOwn("flags");
		Builtins.fixed(p, "test", 1, (t, a0:Dynamic, _, _) -> {
			thisObject(t, "test");
			var s = Seed.text(a0);
			return pristine(t) ? execFast(t, s) : regExpExec(t, s) != null;
		});
		method("toString", 0, (t, _) -> "/" + Seed.text(get(thisObject(t, "toString"), "source")) + "/" + Seed.text(get(t, "flags")));
		method("compile", 2, (t, a) -> {
			var r = thisRegExp(t, "compile"), pattern = arg(a, 0), flags = arg(a, 1);
			if (r.proto != p) error("TypeError", "RegExp.prototype.compile called on a subclass's instance");
			if (!isRegExp(pattern)) return from(r, pattern, flags);
			if (flags != undef()) error("TypeError", "Invalid flags");
			return from(r, (pattern : JsRegExp).source, (pattern : JsRegExp).flags);
		});
		method(Symbols.match, 1, (t, a) -> {
			thisObject(t, "@@match");
			var s = Seed.text(arg(a, 0));
			if (pristine(t)) return matches(t, s);
			var flags = Seed.text(get(t, "flags"));
			if (flags.indexOf("g") < 0) return regExpExec(t, s);
			put(t, "lastIndex", 0);
			var out:Array<Dynamic> = [];
			while (true) {
				var m = regExpExec(t, s);
				if (m == null) break;
				var text = Seed.text(get(m, 0));
				out.push(text);
				if (text == "") step(t, s, full(flags));
			}
			return out.length == 0 ? null : array(out);
		});
		method(Symbols.matchAll, 1, (t, a) -> {
			thisObject(t, "@@matchAll");
			var s = Seed.text(arg(a, 0)), ctor = species(t, RegExpCtor), flags = Seed.text(get(t, "flags"));
			var r = construct(ctor, [t, flags], ctor);
			put(r, "lastIndex", toLength(get(t, "lastIndex")));
			return new JsMatches(StringIteratorProto, r, s, flags);
		});
		StringIteratorProto = new JsObject(Builtins.IteratorProto);
		Builtins.fixed(StringIteratorProto, "next", 0, (t, _, _, _) -> {
			if (!Std.isOfType(t, JsMatches)) error("TypeError", "next method called on incompatible receiver");
			var it:JsMatches = t, m = it.done ? null : regExpExec(it.regexp, it.text);
			if (m == null) {
				it.done = true;
				return iterResult(undef(), true);
			}
			if (!it.global) it.done = true;
			else if (Seed.text(get(m, 0)) == "") step(it.regexp, it.text, it.unicode);
			return iterResult(m, false);
		});
		StringIteratorProto.setOwn(Symbols.toStringTag, "RegExp String Iterator", Attr.HIDDEN | Attr.READONLY);
		method(Symbols.search, 1, (t, a) -> {
			thisObject(t, "@@search");
			var s = Seed.text(arg(a, 0)), previous = get(t, "lastIndex");
			if (!sameValue(previous, 0)) put(t, "lastIndex", 0);
			var m = regExpExec(t, s);
			if (!sameValue(get(t, "lastIndex"), previous)) put(t, "lastIndex", previous);
			return m == null ? (-1 : Dynamic) : get(m, "index");
		});
		method(Symbols.split, 2, (t, a) -> {
			thisObject(t, "@@split");
			return split(t, Seed.text(arg(a, 0)), arg(a, 1));
		});
		method(Symbols.replace, 2, (t, a) -> {
			thisObject(t, "@@replace");
			return replace(t, Seed.text(arg(a, 0)), arg(a, 1));
		});
		replaceFn = p.getOwn(Symbols.replace);
		Named.only(["$1", "$2", "$3", "$4", "$5", "$6", "$7", "$8", "$9", "input", "$_", "lastMatch", "$&", "lastParen", "$+", "leftContext", "$`", "rightContext", "$'"], legacy());
	}

	// RegExpInitialize
	static function from(r:JsRegExp, pattern:Dynamic, flags:Dynamic):JsRegExp {
		var source = pattern == undef() ? "" : Seed.text(pattern);
		initialize(r, source, flags == undef() ? "" : Seed.text(flags));
		put(r, "lastIndex", 0);
		return r;
	}

	// RegExp.$1 and the others of the last match (Annex B's, the legacy features proposal)
	static function legacy():Void {
		function add(names:Array<String>, read:Void->String, ?write:Dynamic->Void) for (name in names) {
			function own(t:Dynamic):Void if (!same(t, RegExpCtor)) error("TypeError", "RegExp." + name + " called on another receiver");
			RegExpCtor.setOwn(name, new Accessor(Builtins.native("get " + name, 0, (t, _, _) -> {
				own(t);
				if (last != null && last.proto != RegExpProto) error("TypeError", "RegExp." + name + " after a subclass's match");
				return read();
			}), write == null ? null : Builtins.native("set " + name, 1, (t, a, _) -> {
				own(t);
				write(arg(a, 0));
				return undef();
			})), Attr.HIDDEN);
		}
		function group(g:Int):String {
			if (g == 0) return lastCaps == null ? lastText.substring(lastStart, lastEnd) : lastCaps[0] < 0 ? "" : lastText.substring(lastCaps[0], lastCaps[1]);
			if (lastCaps == null) return "";
			var from = 2 * g < lastCaps.length ? lastCaps[2 * g] : -1;
			return from < 0 ? "" : lastText.substring(from, lastCaps[2 * g + 1]);
		}
		for (g in 1...10) add(["$" + g], () -> group(g));
		add(["input", "$_"], () -> lastText, v -> lastText = Seed.text(v));
		add(["lastMatch", "$&"], () -> group(0));
		add(["lastParen", "$+"], () -> lastCaps != null && lastCaps.length > 2 ? group((lastCaps.length >> 1) - 1) : "");
		add(["leftContext", "$`"], () -> lastText.substr(0, lastCaps == null ? lastStart : lastCaps[0]));
		add(["rightContext", "$'"], () -> lastText.substr(lastCaps == null ? lastEnd : lastCaps[1]));
	}

	static function split(t:Dynamic, s:String, limited:Dynamic):Dynamic {
		var out:Array<Dynamic> = [], p = 0, q = 0;
		if (pristine(t) && same(get(t, "constructor"), RegExpCtor)) {
			var c = (t : JsRegExp).compiled, unicode = c.bits & UNICODE != 0, limit = limited == undef() ? 4294967295.0 : toUint32(limited);
			if (limit == 0) return array(out);
			if (s.length == 0) return array(c.attempt(s, 0) != null ? [] : [s]);
			while ((q = c.scan(s, q)) >= 0 && q < s.length) {
				var caps = c.attempt(s, q);
				if (caps == null || caps[1] == p) {
					q = advance(s, q, unicode);
					continue;
				}
				out.push(s.substring(p, q));
				for (g in 1...c.groups + 1) if (out.length < limit) out.push(caps[2 * g] < 0 ? undef() : s.substring(caps[2 * g], caps[2 * g + 1]));
				if (out.length >= limit) return array(out);
				p = q = caps[1];
			}
			out.push(s.substr(p));
			return array(out);
		}
		var ctor = species(t, RegExpCtor), flags = Seed.text(get(t, "flags")), unicode = full(flags);
		var r = construct(ctor, [t, flags.indexOf("y") >= 0 ? flags : flags + "y"], ctor);
		var limit = limited == undef() ? 4294967295.0 : toUint32(limited);
		if (limit == 0) return array(out);
		if (s.length == 0) return array(regExpExec(r, s) != null ? [] : [s]);
		while (q < s.length) {
			put(r, "lastIndex", q);
			var m = regExpExec(r, s), e = m == null ? p : Std.int(Math.min(toLength(get(r, "lastIndex")), s.length));
			if (m == null || e == p) {
				q = advance(s, q, unicode);
				continue;
			}
			out.push(s.substring(p, q));
			if (out.length >= limit) return array(out);
			p = q = e;
			for (g in 1...Std.int(Arrays.lengthOf(m))) {
				out.push(get(m, g));
				if (out.length >= limit) return array(out);
			}
		}
		out.push(s.substr(p));
		return array(out);
	}

	public static function replace(t:Dynamic, s:String, replaceValue:Dynamic):String {
		var functional = isCallable(replaceValue);
		var template = functional ? "" : Seed.text(replaceValue);
		if (pristine(t)) return replaceAll(t, s, functional ? replaceValue : null, template);
		var flags = Seed.text(get(t, "flags"));
		var global = flags.indexOf("g") >= 0;
		if (global) put(t, "lastIndex", 0);
		var results:Array<Dynamic> = [];
		while (true) {
			var m = regExpExec(t, s);
			if (m == null) break;
			results.push(m);
			if (!global) break;
			if (Seed.text(get(m, 0)) == "") step(t, s, full(flags));
		}
		var out = new StringBuf();
		var next = 0;
		for (m in results) {
			var n = Std.int(Arrays.lengthOf(m)), matched = Seed.text(get(m, 0));
			var position = Std.int(Math.max(Math.min(toIntegerOrInfinity(get(m, "index")), s.length), 0));
			var captures:Array<Dynamic> = [for (k in 1...n) {
				var c = get(m, k);
				c == undef() ? c : Seed.text(c);
			}];
			var groups = get(m, "groups");
			var replacement = functional ? Seed.text(call(replaceValue, undef(), ([matched] : Array<Dynamic>).concat(captures).concat([position, s]).concat(groups == undef() ? [] : [groups]))) : expand(template, matched, s, position, captures, groups == undef() ? null : toObject(groups));
			if (position >= next) {
				out.add(s.substring(next, position));
				out.add(replacement);
				next = position + matched.length;
			}
		}
		if (next < s.length) out.add(s.substr(next));
		return out.toString();
	}

	// (@@match of a pristine RegExp: its matches' captures, no arrays for them)
	static function matches(r:JsRegExp, s:String):Dynamic {
		var bits = r.compiled.bits;
		if (bits & GLOBAL == 0) return exec(r, s);
		setLastIndex(r, 0);
		var out:Array<Dynamic> = [];
		var unicode = bits & UNICODE != 0;
		while (execFast(r, s)) {
			out.push(s.substring(lastStart, lastEnd));
			if (lastStart == lastEnd) setLastIndex(r, advance(s, lastEnd, unicode));
		}
		return out.length == 0 ? null : array(out);
	}

	// (@@replace of a pristine RegExp, by a function or a template: every
	// match found first, as the method does, then each replaced)
	static function replaceAll(r:JsRegExp, s:String, fn:Dynamic, template:String):String {
		var bits = r.compiled.bits, global = bits & GLOBAL != 0;
		if (global) setLastIndex(r, 0);
		var literal = fn == null && template.indexOf("$") < 0;
		if (literal) {
			if (!execFast(r, s)) return s;
			var out = new StringBuf();
			var next = 0, unicode = bits & UNICODE != 0;
			while (true) {
				var position = lastStart, end = lastEnd;
				if (position >= next) {
					out.addSub(s, next, position - next);
					out.add(template);
					next = end;
				}
				if (!global) break;
				if (position == end) setLastIndex(r, advance(s, end, unicode));
				if (!execFast(r, s)) break;
			}
			out.addSub(s, next);
			return out.toString();
		}
		if (fn != null && r.compiled.groups == 0 && !r.compiled.named) {
			if (!execFast(r, s)) return s;
			var spans:Array<Int> = [lastStart, lastEnd];
			if (global) {
				var unicode = bits & UNICODE != 0;
				if (lastStart == lastEnd) setLastIndex(r, advance(s, lastEnd, unicode));
				while (execFast(r, s)) {
					spans.push(lastStart);
					spans.push(lastEnd);
					if (lastStart == lastEnd) setLastIndex(r, advance(s, lastEnd, unicode));
				}
			}
			var out = new StringBuf();
			var next = 0, i = 0, len = spans.length;
			while (i < len) {
				var position = spans[i], end = spans[i + 1];
				var replacement = Seed.text(call3(fn, undef(), s.substring(position, end), position, s));
				if (position >= next) {
					out.addSub(s, next, position - next);
					out.add(replacement);
					next = end;
				}
				i += 2;
			}
			out.addSub(s, next);
			return out.toString();
		}
		var first = execCaps(r, s);
		if (first == null) return s;
		var found:Array<Array<Int>> = [first];
		if (global) {
			if (first[0] == first[1]) setLastIndex(r, advance(s, first[1], bits & UNICODE != 0));
			while (true) {
				var caps = execCaps(r, s);
				if (caps == null) break;
				found.push(caps);
				if (caps[0] == caps[1]) setLastIndex(r, advance(s, caps[1], bits & UNICODE != 0));
			}
		}
		var out = new StringBuf();
		var next = 0;
		for (caps in found) {
			var position = caps[0];
			var items = captures(r, s, caps);
			var groups = groupsOf(r.compiled, items);
			var matched:String = items.shift();
			var replacement = if (fn == null) expand(template, matched, s, position, items, Lib.same(groups, undef()) ? null : groups);
			else {
				items.unshift(matched);
				items.push(position);
				items.push(s);
				if (!Lib.same(groups, undef())) items.push(groups);
				Seed.text(call(fn, undef(), items));
			}
			if (position >= next) {
				out.addSub(s, next, position - next);
				out.add(replacement);
				next = caps[1];
			}
		}
		out.addSub(s, next);
		return out.toString();
	}

	static function escapeSource(source:String):String {
		var out = new StringBuf();
		var inClass = false;
		var k = 0;
		while (k < source.length) {
			var c = source.charAt(k);
			if (c == "\\") {
				out.add(c);
				if (k + 1 < source.length) out.add(source.charAt(k + 1));
				k += 2;
				continue;
			}
			if (c == "[") inClass = true; else if (c == "]") inClass = false;
			if (c == "/" && !inClass) out.add("\\/"); else if (c == "\n") out.add("\\n"); else if (c == "\r") out.add("\\r"); else if (c == "\u2028") out.add("\\u2028"); else if (c == "\u2029") out.add("\\u2029"); else out.add(c);
			k++;
		}
		return out.toString();
	}

	// GetSubstitution: $$, $&, $`, $', $n, $nn and $<name> in a replacement string.
	public static function expand(replacement:String, matched:String, str:String, position:Int, captures:Array<Dynamic>, named:Dynamic):String {
		if (replacement.indexOf("$") < 0) return replacement;
		var out = new StringBuf();
		var i = 0;
		var m = captures.length;
		while (i < replacement.length) {
			var c = replacement.charAt(i);
			if (c != "$" || i + 1 >= replacement.length) {
				out.add(c);
				i++;
				continue;
			}
			var next = replacement.charAt(i + 1);
			switch (next) {
				case "$":
					out.add("$");
					i += 2;
				case "&":
					out.add(matched);
					i += 2;
				case "`":
					out.add(str.substr(0, position));
					i += 2;
				case "'":
					out.add(str.substr(Std.int(Math.min(position + matched.length, str.length))));
					i += 2;
				case "<":
					if (named == null || named == undef()) {
						out.add("$<");
						i += 2;
						continue;
					}
					var close = replacement.indexOf(">", i + 2);
					if (close < 0) {
						out.add("$<");
						i += 2;
						continue;
					}
					var v = get(named, replacement.substring(i + 2, close));
					if (v != undef()) out.add(Seed.text(v));
					i = close + 1;
				case _:
					var d1 = next.charCodeAt(0) - 48;
					if (d1 < 0 || d1 > 9) {
						out.add("$");
						i++;
						continue;
					}
					var d2 = i + 2 < replacement.length ? replacement.charCodeAt(i + 2) - 48 : -1;
					if (d2 >= 0 && d2 <= 9 && d1 * 10 + d2 >= 1 && d1 * 10 + d2 <= m) {
						var v = captures[d1 * 10 + d2 - 1];
						if (v != undef()) out.add(Seed.text(v));
						i += 3;
						continue;
					}
					if (d1 >= 1 && d1 <= m) {
						var v = captures[d1 - 1];
						if (v != undef()) out.add(Seed.text(v));
						i += 2;
						continue;
					}
					out.add("$");
					i++;
			}
		}
		return out.toString();
	}
}
