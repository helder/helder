package helder.js;

import haxe.ds.Vector;
import helder.js.RegexParser.RxNode;
#if (target.name == "hxmc")
import hxmc.ReadOnlySpan;
import hxmc.rt.StrView;
#end

// A pattern as code, and the machine that runs it: a backtracking matcher
// whose choices are a stack of its own, so a long subject takes memory and
// not the thread's stack. Its registers are the captures (a start and an
// end each, group 0 the match) and the loops' counts and positions; a
// write to one is logged, and undone when a choice before it is taken.
@:allow(RegexJit)
class RegexMatcher {
	// (each with its operands; CHAR and SET read backwards in a lookbehind)
	static inline var CHAR = 0; // c
	static inline var SET = 1; // set
	static inline var CHAR_BACK = 2; // c
	static inline var SET_BACK = 3; // set
	static inline var SPLIT = 4; // other: go on here, else there
	static inline var JUMP = 5; // to
	static inline var SAVE = 6; // register: the position
	static inline var RESET = 7; // first, last: those captures empty
	static inline var START = 8; // multiline
	static inline var END = 9; // multiline
	static inline var WORD = 10; // negated, set
	static inline var BACKREF = 11; // list, fold, back
	static inline var LOOK = 12; // negated, end: its code follows, to a MATCH
	static inline var MATCH = 13;
	static inline var ZERO = 14; // register
	static inline var LOOP = 15; // register, min, max, greedy, out
	static inline var NEXT = 16; // count's register, min, position's register, loop
	static inline var PROGRESS = 17; // position's register, loop: on only if it moved
	static inline var RUN = 18; // min, max, greedy, back, set: one character's repeats

	// (choices: CHOICE a place to go on from; the others a RUN's, which has more to give)
	static inline var CHOICE = 0;
	static inline var GREEDY = 1;
	static inline var LAZY = 2;
	static inline var FRAME = 5;

	static inline var LIMIT = 100000000;

	final code:Array<Int> = [];
	var codeVec:Vector<Int>;
	final sets:Array<CharSet> = [];
	final lists:Array<Array<Int>> = [];
	final unicode:Bool;
	var registers:Int;

	public function new(program:RxNode, groups:Int, unicode:Bool) {
		this.unicode = unicode;
		registers = 2 * (groups + 1);
		emit(program, false);
		code.push(SAVE);
		code.push(1);
		code.push(MATCH);
		codeVec = Vector.fromArrayCopy(code);
		caps = new Vector<Int>(registers);
		stack = new Vector<Int>(128);
		log = new Vector<Int>(128);
	}

	// ---- to code

	function op(list:Array<Int>):Int {
		var at = code.length;
		for (x in list) code.push(x);
		return at;
	}

	function set(ranges:Array<Int>):Int {
		for (k in 0...sets.length) if (sets[k].ranges == ranges) return k;
		return sets.push(new CharSet(ranges)) - 1;
	}

	function emit(n:RxNode, back:Bool):Void switch n {
		case RChar(c): op([back ? CHAR_BACK : CHAR, c]);
		case RSet(ranges): op([back ? SET_BACK : SET, set(ranges)]);
		case RStart(m): op([START, m ? 1 : 0]);
		case REnd(m): op([END, m ? 1 : 0]);
		case RWord(negated, word): op([WORD, negated ? 1 : 0, set(word)]);
		case RGroup(-1, x): emit(x, back);
		case RGroup(g, x):
			op([SAVE, 2 * g + (back ? 1 : 0)]);
			emit(x, back);
			op([SAVE, 2 * g + (back ? 0 : 1)]);
		case RLook(behind, negated, x):
			var at = op([LOOK, negated ? 1 : 0, 0]);
			emit(x, behind);
			op([MATCH]);
			code[at + 2] = code.length;
		case RBackref(groups, fold): op([BACKREF, lists.push(groups) - 1, fold ? 1 : 0, back ? 1 : 0]);
		case RNamedBackref(_, _):
		case RSeq(items): for (k in 0...items.length) emit(items[back ? items.length - 1 - k : k], back);
		case RAlt(options):
			var ends = [];
			for (k in 0...options.length) {
				if (k == options.length - 1) emit(options[k], back);
				else {
					var split = op([SPLIT, 0]);
					emit(options[k], back);
					ends.push(op([JUMP, 0]));
					code[split + 1] = code.length;
				}
			}
			for (e in ends) code[e + 1] = code.length;
		case RRepeat(_, _, 0, _, _, _):
		case RRepeat(x, min, max, greedy, first, last):
			var single = one(x);
			if (single >= 0) {
				op([RUN, min, max, greedy ? 1 : 0, back ? 1 : 0, single]);
				return;
			}
			var position = registers++;
			if (min == 0 && max < 0 && greedy) {
				var loop = op([SPLIT, 0]);
				start(position, first, last);
				emit(x, back);
				op([PROGRESS, position, loop]);
				code[loop + 1] = code.length;
				return;
			}
			var count = registers++;
			op([ZERO, count]);
			var loop = op([LOOP, count, min, max, greedy ? 1 : 0, 0]);
			start(position, first, last);
			emit(x, back);
			op([NEXT, count, min, position, loop]);
			code[loop + 5] = code.length;
	}

	// (an iteration's: where it starts, its captures empty)
	function start(position:Int, first:Int, last:Int):Void {
		op([SAVE, position]);
		if (last >= first) op([RESET, 2 * first, 2 * last + 1]);
	}

	// (a node that is one character: its set, else -1)
	function one(n:RxNode):Int return switch n {
		case RChar(c): set([c, c]);
		case RSet(ranges): set(ranges);
		case RGroup(-1, x): one(x);
		case _: -1;
	}

	// ---- running it

	var s:String;
	var caps:Vector<Int>;
	// (choices: kind, pc, position, limit, the log's length)
	var stack:Vector<Int>;
	var stackLen = 0;
	var log:Vector<Int>;
	var logLen = 0;
	var steps = 0;

	static function growVec(v:Vector<Int>, need:Int):Vector<Int> {
		var nc = v.length << 1;
		while (nc < need) nc <<= 1;
		var nv = new Vector<Int>(nc);
		Vector.blit(v, 0, nv, 0, v.length);
		return nv;
	}

	// a match starting exactly at k: its captures (start and end, group 0 first), or null
	public function match(s:String, k:Int, groups:Int):Null<Array<Int>> {
		if (!matchInPlace(s, k)) return null;
		return copyCaps(groups);
	}

	// Matches starting at k without allocating a result slice; results live in `caps[0 .. 2*groups+1]`.
	public function matchInPlace(s:String, k:Int):Bool {
		this.s = s;
		var c = caps, reg = registers;
		c[0] = k;
		var i = 1;
		while (i < reg) c[i++] = -1;
		logLen = 0;
		stackLen = 0;
		steps = 0;
		return run(0, k);
	}

	public inline function capStart():Int return caps[0];
	public inline function capEnd():Int return caps[1];
	public inline function capAt(i:Int):Int return caps[i];
	public function copyCaps(groups:Int):Array<Int> {
		var n = 2 * groups + 2;
		var out = new Array<Int>();
		out.resize(n);
		var c = caps;
		for (i in 0...n) out[i] = c[i];
		return out;
	}

	inline function write(r:Int, v:Int):Void {
		var ll = logLen;
		var lg = log;
		if (ll + 2 > lg.length) lg = log = growVec(lg, ll + 2);
		lg[ll] = r;
		lg[ll + 1] = caps[r];
		logLen = ll + 2;
		caps[r] = v;
	}

	function undo(to:Int):Void {
		var n = logLen;
		var lg = log, c = caps;
		while (n > to) {
			n -= 2;
			c[lg[n]] = lg[n + 1];
		}
		logLen = to;
	}

	inline function choose(kind:Int, pc:Int, at:Int, limit:Int):Void {
		var sl = stackLen;
		var st = stack;
		if (sl + 5 > st.length) st = stack = growVec(st, sl + 5);
		st[sl] = kind;
		st[sl + 1] = pc;
		st[sl + 2] = at;
		st[sl + 3] = limit;
		st[sl + 4] = logLen;
		stackLen = sl + 5;
	}

	static inline function high(c:Int):Bool return c >= 0xd800 && c <= 0xdbff;

	static inline function low(c:Int):Bool return c >= 0xdc00 && c <= 0xdfff;

	// (the character at k, and the one before k: its width by its value)
	inline function ahead(k:Int):Int {
		var c = StringTools.fastCodeAt(s, k);
		return unicode && high(c) && k + 1 < s.length && low(StringTools.fastCodeAt(s, k + 1)) ? pair(c, StringTools.fastCodeAt(s, k + 1)) : c;
	}

	inline function before(k:Int):Int {
		var c = StringTools.fastCodeAt(s, k - 1);
		return unicode && low(c) && k > 1 && high(StringTools.fastCodeAt(s, k - 2)) ? pair(StringTools.fastCodeAt(s, k - 2), c) : c;
	}

	static inline function pair(h:Int, l:Int):Int return ((h - 0xd800) << 10) + (l - 0xdc00) + 0x10000;

	static inline function width(c:Int):Int return c > 0xffff ? 2 : 1;

	// (the position after one character of the set, or -1)
	inline function step(set:CharSet, k:Int, back:Bool):Int {
		if (back ? k == 0 : k >= s.length) return -1;
		var c = back ? before(k) : ahead(k);
		return set.has(c) ? (back ? k - width(c) : k + width(c)) : -1;
	}

	public static function line(c:Int):Bool return c == 10 || c == 13 || c == 0x2028 || c == 0x2029;

	inline function wordAt(set:CharSet, k:Int):Bool return k >= 0 && k < s.length && set.has(StringTools.fastCodeAt(s, k));

	function backref(list:Array<Int>, fold:Bool, back:Bool, k:Int):Int {
		for (g in list) {
			var from = caps[2 * g], to = caps[2 * g + 1];
			if (from < 0 || to < 0) continue;
			var n = to - from, at = back ? k - n : k;
			if (at < 0 || at + n > s.length) return -1;
			var i = 0;
			while (i < n) {
				var a = StringTools.fastCodeAt(s, from + i), b = StringTools.fastCodeAt(s, at + i);
				if (a != b || fold && unicode && high(a)) {
					if (!fold) return -1;
					a = ahead(from + i);
					b = ahead(at + i);
					if (width(a) != width(b) || RegexCase.canonical(a, unicode) != RegexCase.canonical(b, unicode)) return -1;
					i += width(a) - 1;
				}
				i++;
			}
			return back ? at : at + n;
		}
		return k;
	}

	function run(pc:Int, k:Int):Bool {
		var base = stackLen, code = codeVec, n = s.length, uni = unicode;
		while (true) {
			var ok = true;
			switch code[pc] {
				case CHAR:
					var expected = code[pc + 1];
					if (!uni) {
						if (k < n && StringTools.fastCodeAt(s, k) == expected) {
							k++;
							pc += 2;
						} else ok = false;
					} else if (k < n && ahead(k) == expected) {
						k += width(expected);
						pc += 2;
					} else ok = false;
				case SET:
					var cs = sets[code[pc + 1]];
					if (!uni) {
						if (k < n && cs.has(StringTools.fastCodeAt(s, k))) {
							k++;
							pc += 2;
						} else ok = false;
					} else {
						k = step(cs, k, false);
						pc += 2;
						ok = k >= 0;
					}
				case CHAR_BACK:
					if (k > 0 && before(k) == code[pc + 1]) {
						k -= width(code[pc + 1]);
						pc += 2;
					} else ok = false;
				case SET_BACK:
					k = step(sets[code[pc + 1]], k, true);
					pc += 2;
					ok = k >= 0;
				case SPLIT:
					choose(CHOICE, code[pc + 1], k, 0);
					pc += 2;
				case JUMP: pc = code[pc + 1];
				case SAVE:
					write(code[pc + 1], k);
					pc += 2;
				case RESET:
					for (r in code[pc + 1]...code[pc + 2] + 1) if (caps[r] != -1) write(r, -1);
					pc += 3;
				case START:
					ok = k == 0 || code[pc + 1] != 0 && line(StringTools.fastCodeAt(s, k - 1));
					pc += 2;
				case END:
					ok = k == n || code[pc + 1] != 0 && line(StringTools.fastCodeAt(s, k));
					pc += 2;
				case WORD:
					var set = sets[code[pc + 2]];
					ok = (wordAt(set, k - 1) != wordAt(set, k)) != (code[pc + 1] != 0);
					pc += 3;
				case BACKREF:
					k = backref(lists[code[pc + 1]], code[pc + 2] != 0, code[pc + 3] != 0, k);
					pc += 4;
					ok = k >= 0;
				case LOOK:
					// (what it captured stays, its choices do not; nothing of a negative one's)
					var negated = code[pc + 1] != 0, was = logLen, found = run(pc + 3, k);
					if (negated || !found) undo(was);
					ok = found != negated;
					pc = code[pc + 2];
				case MATCH:
					stackLen = base;
					return true;
				case ZERO:
					write(code[pc + 1], 0);
					pc += 2;
				case LOOP:
					var count = caps[code[pc + 1]], out = code[pc + 5];
					if (count < code[pc + 2]) pc += 6;
					else if (count == code[pc + 3]) pc = out;
					else if (code[pc + 4] != 0) {
						choose(CHOICE, out, k, 0);
						pc += 6;
					} else {
						choose(CHOICE, pc + 6, k, 0);
						pc = out;
					}
				case NEXT:
					var count = caps[code[pc + 1]];
					if (k == caps[code[pc + 3]] && count >= code[pc + 2]) ok = false;
					else {
						// (an empty iteration still owed: as many more of them are the same)
						write(code[pc + 1], k == caps[code[pc + 3]] ? code[pc + 2] : count + 1);
						pc = code[pc + 4];
					}
				case PROGRESS:
					ok = k != caps[code[pc + 1]];
					pc = code[pc + 2];
				case _:
					// RUN
					var min = code[pc + 1], max = code[pc + 2], greedy = code[pc + 3] != 0, back = code[pc + 4] != 0, set = sets[code[pc + 5]];
					var most = greedy ? max : min, count = 0, least = k;
					if (!uni && !back) {
						#if (target.name == "hxmc")
						var endLim = most < 0 || k + most > n ? n : k + most;
						if (endLim - k >= 24 && StrView.isOne(s)) {
							var k0 = k;
							k = helder.js.Regex.Compiled.spanKernel(s, k, endLim, ReadOnlySpan.ofBytes(set.lut));
							count = k - k0;
							if (count >= min) least = k0 + min;
						}
						#end
						var asc = set.ascii, rng = set.ranges;
						while (count != most && k < n) {
							var c = StringTools.fastCodeAt(s, k);
							if (!(c < 128 ? asc[c] : RegexCase.has(rng, c))) break;
							k++;
							if (++count == min) least = k;
						}
					} else {
						while (count != most) {
							var to = step(set, k, back);
							if (to < 0) break;
							k = to;
							if (++count == min) least = k;
						}
					}
					pc += 6;
					if (count < min) ok = false;
					else if (greedy) {
						if (k != least) choose(GREEDY + (back ? 2 : 0), pc, k, least);
					} else if (count != max) choose(LAZY + (back ? 2 : 0), pc, k, max < 0 ? -1 : max - count);
			}
			while (!ok) {
				var top = stackLen - FRAME;
				if (top < base) return false;
				if (++steps > LIMIT) #if helder_jit3 throw "RangeError: Maximum regular expression backtracking exceeded" #else Lib.error("RangeError", "Maximum regular expression backtracking exceeded") #end;
				undo(stack[top + 4]);
				pc = stack[top + 1];
				k = stack[top + 2];
				var kind = stack[top];
				if (kind == CHOICE) {
					stackLen = top;
					break;
				}
				var limit = stack[top + 3], back = kind > LAZY;
				if (back) kind -= 2;
				if (kind == GREEDY) {
					// (one character given up; a literal next: to where it is)
					var c = !back && code[pc] == CHAR && code[pc + 1] < 0xd800 ? code[pc + 1] : -1;
					if (!uni && !back) {
						do k-- while (c >= 0 && k > limit && StringTools.fastCodeAt(s, k) != c);
					} else {
						do k += back ? width(ahead(k)) : -width(before(k)) while (c >= 0 && k > limit && StringTools.fastCodeAt(s, k) != c);
					}
					if (k == limit) stackLen = top;
					else stack[top + 2] = k;
					break;
				}
				// (one more taken)
				k = step(sets[code[pc - 1]], k, back);
				if (k < 0 || limit == 1) stackLen = top;
				else {
					stack[top + 2] = k;
					if (limit > 0) stack[top + 3] = limit - 1;
				}
				if (k >= 0) break;
			}
		}
	}
}

// A set of characters: ASCII's by a table, the rest by its ranges.
class CharSet {
	public final ranges:Array<Int>;
	public final ascii:haxe.ds.Vector<Bool>;
	#if (target.name == "hxmc")
	public final lut:haxe.io.Bytes;
	#end

	public function new(ranges:Array<Int>) {
		this.ranges = ranges;
		ascii = new haxe.ds.Vector(128);
		for (c in 0...128) ascii[c] = RegexCase.has(ranges, c);
		#if (target.name == "hxmc")
		lut = helder.js.Regex.Compiled.nibbles(this);
		#end
	}

	public inline function has(c:Int):Bool return c < 128 ? ascii[c] : RegexCase.has(ranges, c);
}
