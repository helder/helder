package helder.engine.ui.flow;

import haxe.ds.Vector;
import haxe.io.Bytes;
import helder.engine.ui.box.Box;
import helder.engine.text.Bidi;
import helder.engine.text.unicode.CaseData;
import helder.engine.ui.flow.InlineValues;

// One inline formatting context's content, what does not depend on the
// width it is laid out at: built from the box tree's items in order
// (addText, openBox, closeBox, addAtomic, addBreak, addFloat, addAbspos),
// then finish(): CSS Text 3's white-space processing (phase I: spaces
// collapsed across the items, segment breaks made spaces or removed, a
// line's leading spaces dropped at the start and after a forced break),
// text-transform, the bidi levels (UAX #9 over each paragraph, inline
// boxes as embeddings or isolates per unicode-bidi, a forced break a
// paragraph's end), the break opportunities (LineBreaks; white-space's
// wrapping by the item before each, as Blink's line breaker has it; soft
// hyphens per hyphens) and the pieces the line builder places: each word, run of
// spaces and tab shaped once (InlineShaper), each item that is not text a
// piece of its own. Laid out again at another width nothing is shaped again.
//
// The processed text is `text`; items index it (start to end), each from
// one source (a text box for text: sourceOffset maps each unit of the
// text back to its offset in that box's text).
class InlineContent {
	public final root:InlineStyle;
	public final fonts:InlineFonts;
	public final shaper:InlineShaper;
	// the processed text
	public var text(default, null) = "";
	// the root's direction: 0 left to right, 1 right to left (plaintext: paragraphDirection)
	public var direction(default, null) = 0;
	// whether bidi levels were resolved (something right to left, an embedding, an rtl root): else all 0
	public var bidi(default, null) = false;
	// (something right to left in it: text, the root, a box's direction)
	var rtl = false;
	public var items(default, null) = 0;
	public var pieces(default, null) = 0;
	public var finished(default, null) = false;
	// the block's space advance, tabs' least width's double (Blink's)
	public var tabSpace(default, null) = 0.0;
	// the styles of the items (styles[0]: the root's)
	public final styles:Array<InlineStyle> = [];

	// --- items ---
	// (I ints an item: its kind, start and end units, style, box (an Open's own, else the one around it), match
	// (an Open's Close and back), bidi level, font, parent box and depth (an Open's), its style's flags)
	var it = NO_INTS;
	// (F floats an item: an atomic's width, height and baseline, the letter and word spacing; null where every
	// one is 0, compact())
	var fl:Null<Vector<Float>> = NO_FLOATS;
	var iSource = NO_BOXES;
	// (the bidi paragraphs: each one's first unit and base level)
	final paragraphs:Array<Int> = [];
	// (each item's isolate initiator's or PDI's level: an Open's or Close's of an isolating box; -1 else)
	final isolates:Array<Int> = [];

	// --- units: each UTF-16 unit of the text ---
	// (each unit's offset in its item's source, as it is built; then, compact(), only where they don't go one
	// unit to the next (a space collapsed, an item's start, a transform's two units of one): unit, offset pairs)
	var offsets:Null<Vector<Int>> = NO_INTS;
	var jumps:Null<Vector<Int>> = null;
	var levels = NO_LEVELS;
	var breaks = NO_LEVELS;

	// --- pieces ---
	// (a byte each: a kind, an opportunity)
	// (empty until the first piece: a block of a word or two holds a few, its columns no larger)
	// (P ints a piece: its start and end units, item, shaped-word entry; 2 bytes: its kind, the opportunity before it)
	var pc = NO_INTS;
	var pb = NO_LEVELS;
	var pWidth = NO_FLOATS;
	var shapedIn = -1;

	// (what the builder was given, before finish processes it)
	var raw:Null<Raw> = null;

	public final startsBlock:Bool;

	public function new(root:InlineStyle, ?fonts:InlineFonts, ?shaper:InlineShaper, startsBlock = true) {
		this.root = root;
		this.startsBlock = startsBlock;
		this.fonts = fonts == null ? InlineFonts.shared : fonts;
		// (the fonts' own: the shaped-word cache is keyed by their sets' numbers)
		this.shaper = shaper == null ? this.fonts.shaper : shaper;
		styles.push(root);
	}

	// --- building ---

	// a text box's text (from sourceOffset in it): finish processes it
	public function addText(text:String, style:InlineStyle, ?source:Box, sourceOffset = 0)
		push(Text, text, style, source, sourceOffset);

	// an inline box's start (its margin, border and padding at its start: style's)
	public function openBox(style:InlineStyle, ?source:Box)
		push(Open, "", style, source, 0);

	// its end
	public function closeBox(?source:Box)
		push(Close, "", null, source, 0);

	// an inline-block, replaced element or inline flex or grid, laid out:
	// its border box's width and height, its baseline from its top (NaN: none,
	// its bottom margin edge then); style's margins around it
	public function addAtomic(width:Float, height:Float, baseline:Float, style:InlineStyle, ?source:Box) {
		var r = push(Atomic, "￼", style, source, 0);
		raw.sizes[3 * r] = width;
		raw.sizes[3 * r + 1] = height;
		raw.sizes[3 * r + 2] = baseline;
	}

	// a forced break (<br>; style: its own, else its box's)
	public function addBreak(?source:Box, ?style:InlineStyle)
		push(Break, "\n", style, source, 0);

	// a float's or absolutely positioned box's place (its static position)
	public function addFloat(?source:Box)
		push(Float, "", null, source, 0);

	public function addAbspos(?source:Box)
		push(Abspos, "", null, source, 0);

	function push(kind:InlineItem, text:String, style:Null<InlineStyle>, source:Null<Box>, offset:Int):Int {
		if (finished) throw new haxe.Exception("InlineContent: finished");
		return (raw ??= Raw.take()).push(kind, text, style == null ? -1 : styleIndex(style), source, offset);
	}

	function styleIndex(s:InlineStyle):Int {
		var n = styles.length;
		if (styles[n - 1] == s) return n - 1;
		for (i in 0...n)
			if (styles[i] == s) return i;
		styles.push(s);
		return n;
	}

	// --- items ---

	public inline function kind(i:Int):InlineItem
		return cast it[I * i + I_KIND];

	public inline function start(i:Int):Int
		return it[I * i + I_START];

	public inline function end(i:Int):Int
		return it[I * i + I_END];

	public inline function style(i:Int):InlineStyle
		return styles[it[I * i + I_STYLE]];

	public inline function styleOf(i:Int):Int
		return it[I * i + I_STYLE];

	public inline function source(i:Int):Null<Box>
		return iSource[i];

	// the Open item of the inline box an item is in (-1: the root; an Open's
	// and a Close's: their box's own Open); an Open's and a Close's each other
	public inline function box(i:Int):Int
		return it[I * i + I_BOX];

	public inline function match(i:Int):Int
		return it[I * i + I_MATCH];

	// A line without bidi reordering visits the physical left edge first.
	@:allow(helder.engine.ui.flow.LineBuilder)
	inline function opensAtStart(style:InlineStyle):Bool
		return bidi || style.direction() != Rtl;

	// An inline edge with any margin, border or padding keeps the line from being empty.
	@:allow(helder.engine.ui.flow.LineBuilder, helder.engine.ui.flow.BlockLines)
	inline function edged(item:Int):Bool {
		var open = kind(item) == Open, b = open ? item : box(item);
		if (b < 0) return false;
		var st = styles[styleOf(b)];
		return open == opensAtStart(st) ? st.marginStart() != 0 || st.borderStart() != 0 || st.paddingStart() != 0 : st.marginEnd() != 0 || st.borderEnd() != 0
			|| st.paddingEnd() != 0;
	}

	// an Open's: the box around it (-1: the root), its depth (1: in the root)
	public inline function parent(open:Int):Int
		return it[I * open + I_PARENT];

	public inline function depth(open:Int):Int
		return it[I * open + I_DEPTH];

	// its bidi level (a text item's units all have it)
	public inline function level(i:Int):Int
		return it[I * i + I_LEVEL];

	// an isolating box's Open or Close: its initiator's or PDI's level, at
	// which it parts the runs around it (UAX #9 keeps isolates where X9
	// removes embeddings); -1: none
	public inline function isolateLevel(i:Int):Int
		return i < isolates.length ? isolates[i] : -1;

	// its font (InlineFonts' id: its style's)
	public inline function font(i:Int):Int
		return it[I * i + I_FONT];

	public inline function letterSpacing(i:Int):Float
		return fl == null ? 0 : fl[F * i + F_LETTER];

	public inline function wordSpacing(i:Int):Float
		return fl == null ? 0 : fl[F * i + F_WORD];

	public inline function atomicWidth(i:Int):Float
		return fl == null ? 0 : fl[F * i + F_WIDTH];

	public inline function atomicHeight(i:Int):Float
		return fl == null ? 0 : fl[F * i + F_HEIGHT];

	public inline function atomicBaseline(i:Int):Float
		return fl == null ? 0 : fl[F * i + F_BASELINE];

	// the item a unit of the text is in (not a zero-length one)
	public function itemAt(u:Int):Int {
		var lo = 0, hi = items - 1;
		while (lo < hi) {
			var mid = (lo + hi) >> 1;
			if (it[I * mid + I_END] <= u) lo = mid + 1 else hi = mid;
		}
		return lo;
	}

	// --- units ---

	// a position in the text (a unit, a caret's place before it) as one of
	// its sources': the box of the item it is in and the offset there (in a
	// text box's text, an atomic's or a break's 0 or 1: before or after
	// it); after the text, the end of its last text or atomic (not the
	// boxes closed after it: a caret's place is in the text)
	public function position(u:Int):{box:Null<Box>, offset:Int} {
		if (items == 0) return {box: null, offset: 0};
		if (u >= text.length) {
			var i = items - 1;
			while (i > 0 && (iSource[i] == null || kind(i) == Open || kind(i) == Close))
				i--;
			return kind(i) == Text ? {box: iSource[i], offset: it[I * i + I_END] > it[I * i + I_START] ? sourceOffset(it[I * i + I_END] - 1) + 1 : 0} : {box: iSource[i], offset: 1};
		}
		var i = itemAt(u);
		// (a text box's own break, a preserved newline: its place in the text)
		return kind(i) == Text || iSource[i] != null && iSource[i].kind == Text ? {box: iSource[i], offset: sourceOffset(u)} : {box: iSource[i], offset: 0};
	}

	// the unit of a position (a source box of the content and an offset in
	// it): in a text box, the first unit from that offset on (a collapsed
	// space's the next one kept); an atomic's place before it; -1: not in
	// the content
	public function unitOf(box:Box, offset:Int):Int {
		var found = -1;
		for (i in 0...items) {
			if (iSource[i] != box) continue;
			// (a text box's own break, a preserved newline: at its place in the text, as its characters are)
			if (kind(i) != Text && box.kind == Text && it[I * i + I_END] > it[I * i + I_START]) {
				if (sourceOffset(it[I * i + I_START]) >= offset) return it[I * i + I_START];
				found = it[I * i + I_END];
				continue;
			}
			if (kind(i) != Text) return offset > 0 ? it[I * i + I_END] : it[I * i + I_START];
			for (u in it[I * i + I_START]...it[I * i + I_END])
				if (sourceOffset(u) >= offset) return u;
			found = it[I * i + I_END];
		}
		return found;
	}

	// a unit's offset in its item's source (a text box's text)
	public function sourceOffset(u:Int):Int {
		if (offsets != null) return offsets[u];
		var j = jumps, lo = 0, hi = (j.length >> 1) - 1;
		while (lo < hi) {
			var m = (lo + hi + 1) >> 1;
			if (j[2 * m] <= u) lo = m else hi = m - 1;
		}
		return j[2 * lo + 1] + (u - j[2 * lo]);
	}

	public inline function unitLevel(u:Int):Int
		return bidi ? levels.get(u) : 0;

	// the opportunity before a unit (LineBreaks' status and CLUSTER; HYPHEN)
	public inline function breakAt(u:Int):Int
		return breaks.get(u);

	// a hyphen shown where a line breaks there (after a soft hyphen)
	public static inline var HYPHEN = 8;

	// a paragraph's base level at a unit (0, 1): the root's direction, or
	// with unicode-bidi: plaintext the paragraph's own
	public function paragraphDirection(u:Int):Int {
		var d = direction, k = 0;
		while (k < paragraphs.length && paragraphs[k] <= u) {
			d = paragraphs[k + 1];
			k += 2;
		}
		return d;
	}

	// --- pieces: what the line builder places, in logical order ---
	public static inline var WORD = 0;
	public static inline var SPACE = 1;
	public static inline var TAB = 2;
	// (an item that is not text: what it is, its item's kind)
	public static inline var ITEM = 3;

	public inline function pieceKind(p:Int):Int
		return pb.get(2 * p + 0);

	public inline function pieceStart(p:Int):Int
		return pc[P * p + P_START];

	public inline function pieceEnd(p:Int):Int
		return pc[P * p + P_END];

	public inline function pieceItem(p:Int):Int
		return pc[P * p + P_ITEM];

	// the opportunity before it (LineBreaks' NONE, ALLOWED, FORCED; HYPHEN)
	public inline function pieceBreak(p:Int):Int
		return pb.get(2 * p + 1);

	// its shaped word (InlineShaper's entry; -1: none)
	public inline function pieceEntry(p:Int):Int
		return pc[P * p + P_ENTRY];

	// its advance: a word's or spaces', an Open's start edges, a Close's end
	// ones, an atomic's margin box; a tab's, its stops' interval
	public inline function pieceWidth(p:Int):Float
		return pWidth[p];

	// shaped again where the cache was emptied since (InlineShaper.generation)
	public function ensureShaped() {
		if (shapedIn != shaper.generation) shape();
	}

	// --- finish ---

	public function finish() {
		if (finished) return;
		finished = true;
		// (its items and units about as many as what it was given: their columns that long at once)
		var units = 0, given = raw == null ? 0 : raw.length;
		for (j in 0...given) units += raw.texts[j].length;
		itemRoom(given + 4, true);
		room(units + 4, true);
		process();
		bidiLevels();
		opportunities();
		segment();
		shape();
		// (not kept: a long document's contents each held its source runs; the columns the next content's)
		if (raw != null) raw.give();
		raw = null;
	}

	// an item's style's flags (flags): wraps (text-wrap-mode), break-spaces,
	// hyphens: none, collapsible spaces (removed at a line's end), spaces
	// that hang there (collapsible or pre-wrap's), overflow-wrap's
	// emergency breaks (break-word, anywhere: also in the min-content size)
	public static inline var WRAPS = 1;
	public static inline var BREAK_SPACES = 2;
	public static inline var NO_HYPHENS = 4;
	public static inline var COLLAPSIBLE = 8;
	public static inline var HANGS = 16;
	public static inline var BREAK_WORD = 32;
	public static inline var ANYWHERE = 64;
	// (a box's: its unicode-bidi opens and closes controls, in the text as Blink has them)
	public static inline var CONTROLS = 128;
	// (a text item in an override: unicode-bidi: bidi-override's or isolate-override's, the innermost embedding)
	public static inline var OVERRIDE = 256;

	public inline function flags(i:Int):Int
		return it[I * i + I_FLAGS];

	// (the items in order with their processed text: white space, transforms)
	static final openScratch:Array<Int> = [];
	static final styleScratch:Array<Int> = [];
	static final chunkStr:Array<Null<String>> = [];
	static final chunkA:Array<Int> = [];
	static final chunkB:Array<Int> = [];
	static final jumpScratch:Array<Int> = [];
	static var optScratch = Bytes.alloc(0);

	function process() {
		var n = 0, cps = codes, cn = 0, chunks = 0, cpMark = 0;
		// (the boxes open and their styles: arrays reused, as codes is)
		var stack = openScratch, styleStack = styleScratch;
		stack.resize(0);
		styleStack.resize(0);
		styleStack.push(0);
		var needCase = false;
		for (st in styles) if ((st.textTransform() : Int) & InlineTransform.CASE == 1) {
			needCase = true;
			break;
		}
		// (the collapsible white space in progress: its space's item, the
		// character before it, whether it has a segment break; a line's start)
		var pending = false, pendingItem = -1, before = -1, segment = false;
		var lineStart = true, letterBefore = false;
		inline function flushCps() {
			if (cn > cpMark) {
				chunkStr[chunks] = null;
				chunkA[chunks] = cpMark;
				chunkB[chunks] = cn;
				chunks++;
				cpMark = cn;
			}
		}
		inline function emit(c:Int, offset:Int) {
			var len = c >= 0x10000 ? 2 : 1;
			room(n + len);
			for (k in 0...len)
				offsets[n + k] = offset;
			cps[cn++] = c;
			n += len;
		}
		inline function newItem(kind:InlineItem, style:Int, source:Null<Box>):Int {
			var i = items++;
			itemRoom(items);
			it[I * i + I_KIND] = kind;
			it[I * i + I_START] = n;
			it[I * i + I_END] = n;
			it[I * i + I_STYLE] = style;
			it[I * i + I_BOX] = stack.length == 0 ? -1 : stack[stack.length - 1];
			it[I * i + I_MATCH] = -1;
			it[I * i + I_LEVEL] = 0;
			iSource[i] = source;
			it[I * i + I_PARENT] = -1;
			it[I * i + I_DEPTH] = 0;
			fl[F * i + F_WIDTH] = fl[F * i + F_HEIGHT] = fl[F * i + F_BASELINE] = 0;
			return i;
		}
		// (the run's space taken out: it is the last unit, the items after it empty)
		// (inline: a closure would hold the counters and flags it changes in cells, each content)
		inline function dropPending() {
			cn--;
			n--;
			for (j in pendingItem...items) {
				if (it[I * j + I_START] > n) it[I * j + I_START] = n;
				if (it[I * j + I_END] > n) it[I * j + I_END] = n;
			}
			pending = false;
		}
		for (j in 0...(raw == null ? 0 : raw.length)) {
			var rKind:InlineItem = cast raw.kinds[j], rStyle = raw.styles[j], rSource = raw.sources[j];
			switch rKind {
				case Open:
					var i = newItem(Open, rStyle, rSource);
					it[I * i + I_PARENT] = it[I * i + I_BOX];
					it[I * i + I_DEPTH] = stack.length + 1;
					it[I * i + I_BOX] = i;
					stack.push(i);
					styleStack.push(rStyle);
				case Close:
					var open = stack.length == 0 ? -1 : stack.pop();
					if (open >= 0) styleStack.pop();
					var i = newItem(Close, open < 0 ? 0 : it[I * open + I_STYLE], rSource);
					it[I * i + I_BOX] = open;
					it[I * i + I_MATCH] = open;
					if (open >= 0) it[I * open + I_MATCH] = i;
				case Float | Abspos:
					newItem(rKind, styleStack[styleStack.length - 1], rSource);
				case Atomic:
					pending = false;
					segment = false;
					lineStart = false;
					letterBefore = false;
					before = 0xFFFC;
					var i = newItem(Atomic, rStyle, rSource);
					emit(0xFFFC, 0);
					it[I * i + I_END] = n;
					fl[F * i + F_WIDTH] = raw.sizes[3 * j];
					fl[F * i + F_HEIGHT] = raw.sizes[3 * j + 1];
					fl[F * i + F_BASELINE] = raw.sizes[3 * j + 2];
				case Break:
					var i = newItem(Break, rStyle < 0 ? styleStack[styleStack.length - 1] : rStyle, rSource);
					emit(10, 0);
					it[I * i + I_END] = n;
					pending = false;
					segment = false;
					lineStart = true;
					letterBefore = false;
				case Text:
					var st = styles[rStyle], mode = st.whiteSpaceCollapse(), transform:Int = st.textTransform();
					var s = raw.texts[j], item = -1, k = 0;
					var collapse = mode == Collapse || mode == PreserveBreaks || mode == Discard;
					var slen = s.length;
					var fastAscii = transform == 0 && mode != Discard;
					var baseRawOff = raw.offsets[j];
					while (k < slen) {
						var c = StringTools.fastCodeAt(s, k);
						// (fast path for clean printable ASCII runs with no transform and no collapsing needed;
						// stops before any trailing collapsible space so pending is only ever the last cps entry)
						if (fastAscii && c >= 32 && c < 128 && !(c == 32 && (lineStart || pending))) {
							var clean = k, prevSp = false;
							while (clean < slen) {
								var cc = StringTools.fastCodeAt(s, clean);
								if (cc < 32 || cc >= 128) break;
								if (cc == 32) {
									if (collapse && prevSp) break;
									prevSp = true;
								} else prevSp = false;
								clean++;
							}
							if (collapse && clean > k && StringTools.fastCodeAt(s, clean - 1) == 32) clean--;
							var runLen = clean - k;
							if (runLen > 0) {
								if (pending && segment && before == 0x200B) dropPending();
								pending = false;
								segment = false;
								lineStart = false;
								if (item < 0) item = newItem(Text, rStyle, rSource);
								room(n + runLen);
								var baseOff = baseRawOff + k;
								var o = offsets;
								for (idx in 0...runLen) o[n + idx] = baseOff + idx;
								flushCps();
								chunkStr[chunks] = s;
								chunkA[chunks] = k;
								chunkB[chunks] = clean;
								chunks++;
								n += runLen;
								before = StringTools.fastCodeAt(s, clean - 1);
								if (needCase) letterBefore = isLetter(before);
								it[I * item + I_END] = n;
								k = clean;
								continue;
							}
						}
						var len = 1;
						if (c >= 0xD800 && c < 0xDC00 && k + 1 < slen) {
							var d = StringTools.fastCodeAt(s, k + 1);
							if (d >= 0xDC00 && d < 0xE000) {
								c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
								len = 2;
							}
						}
						var offset = baseRawOff + k;
						k += len;
						// (carriage returns are spaces; segment breaks too where they are not preserved)
						var space = c == 32 || c == 9 || c == 13;
						if (c == 10 && (mode == Collapse || mode == Discard || mode == PreserveSpaces)) space = true;
						if (space && collapse) {
							if (mode == Discard) continue;
							if (pending) {
								if (c == 10) segment = true;
								// (a nowrap item's space before a wrapping one's: Blink keeps the second, its break the wrapping one's)
								if (pendingItem == item || pendingItem >= 0 && item < 0 && iSource[pendingItem] == rSource && it[I * pendingItem + I_STYLE] == rStyle
									|| styles[it[I * pendingItem + I_STYLE]].textWrapMode() != NoWrap || st.textWrapMode() == NoWrap)
									continue;
								var seg = segment;
								dropPending();
								segment = seg;
							}
							if (lineStart) continue;
							if (item < 0) item = newItem(Text, rStyle, rSource);
							if (!segment) segment = c == 10;
							pending = true;
							pendingItem = item;
							emit(32, offset);
							it[I * item + I_END] = n;
							letterBefore = false;
							continue;
						}
						if (c == 10) {
							// (a preserved segment break: a forced break; preserve-breaks drops the spaces before it)
							if (pending && mode == PreserveBreaks) dropPending();
							pending = false;
							segment = false;
							var b = newItem(Break, rStyle, rSource);
							emit(10, offset);
							it[I * b + I_END] = n;
							item = -1;
							lineStart = true;
							letterBefore = false;
							continue;
						}
						if (pending && segment && removesBreak(before, c)) dropPending();
						pending = false;
						segment = false;
						lineStart = false;
						if (item < 0) item = newItem(Text, rStyle, rSource);
						if (space) {
							// (preserved: a tab stays a tab, the others are spaces)
							emit(c == 9 ? 9 : 32, offset);
							letterBefore = false;
						} else if (transform == 0) {
							emit(c, offset);
							if (needCase) letterBefore = isLetter(c);
						} else {
							var t = transformed(c, transform, letterBefore), tj = 0;
							while (tj < t.length) {
								var d = StringTools.fastCodeAt(t, tj);
								if (d >= 0xD800 && d < 0xDC00 && tj + 1 < t.length) {
									d = 0x10000 + ((d - 0xD800) << 10) + (StringTools.fastCodeAt(t, tj + 1) - 0xDC00);
									tj++;
								}
								emit(d, offset);
								tj++;
							}
							if (needCase) letterBefore = isLetter(c);
						}
						before = c;
						it[I * item + I_END] = n;
					}
			}
		}
		// (boxes left open: closed at the end)
		while (stack.length > 0) {
			var open = stack.pop();
			var i = newItem(Close, it[I * open + I_STYLE], null);
			it[I * i + I_BOX] = open;
			it[I * i + I_MATCH] = open;
			it[I * open + I_MATCH] = i;
		}
		flushCps();
		if (chunks == 0) {
			text = "";
		} else if (chunks == 1 && chunkStr[0] != null && chunkA[0] == 0 && chunkB[0] == chunkStr[0].length) {
			text = chunkStr[0];
			chunkStr[0] = null;
		} else {
			var buf = new StringBuf();
			for (ci in 0...chunks) {
				var cs = chunkStr[ci];
				if (cs != null) {
					buf.addSub(cs, chunkA[ci], chunkB[ci] - chunkA[ci]);
					chunkStr[ci] = null;
				} else {
					for (k in chunkA[ci]...chunkB[ci])
						buf.addChar(cps[k]);
				}
			}
			text = buf.toString();
		}
		// (what each item's style asks, read once a style)
		var last = -1, flags = 0, font = 0, letter = 0.0, word = 0.0;
		for (i in 0...items) {
			if (it[I * i + I_STYLE] != last) {
				last = it[I * i + I_STYLE];
				var st = styles[last];
				var ws = st.whiteSpaceCollapse(), wrap = st.textWrapMode() == Wrap;
				var collapsible = ws == Collapse || ws == PreserveBreaks || ws == Discard;
				flags = (wrap ? WRAPS : 0) | (ws == BreakSpaces ? BREAK_SPACES : 0) | (st.hyphens() == None ? NO_HYPHENS : 0)
					| (collapsible ? COLLAPSIBLE | HANGS : 0) | (wrap && (ws == Preserve || ws == PreserveSpaces) ? HANGS : 0)
					| (st.overflowWrap() == BreakWord ? BREAK_WORD : 0)
					| (st.overflowWrap() == Anywhere || st.wordBreak() == BreakWord ? BREAK_WORD | ANYWHERE : 0)
					| (last > 0 && st.unicodeBidi() != Normal ? CONTROLS : 0);
				font = fonts.idOf(st);
				letter = st.letterSpacing();
				word = st.wordSpacing();
			}
			it[I * i + I_FLAGS] = flags;
			// (an atomic: the line breaks beside it as its parent wraps)
			if (kind(i) == Atomic) {
				var open = it[I * i + I_BOX], parent = styles[open < 0 ? 0 : it[I * open + I_STYLE]];
				it[I * i + I_FLAGS] = flags & ~(WRAPS | BREAK_SPACES) | (parent.textWrapMode() == Wrap ? WRAPS : 0);
			}
			it[I * i + I_FONT] = font;
			fl[F * i + F_LETTER] = letter;
			fl[F * i + F_WORD] = word;
		}
	}

	function room(n:Int, exact = false) {
		if (n <= offsets.length) return;
		offsets = ints(offsets, exact ? n : n * 2);
	}

	function itemRoom(n:Int, exact = false) {
		if (n * I <= it.length) return;
		var m = exact ? n : n * 2;
		it = ints(it, m * I);
		fl = floats(fl, m * F);
		var s = new Vector<Box>(m);
		Vector.blit(iSource, 0, s, 0, iSource.length);
		iSource = s;
	}

	// (a content's columns packed a record an item and a piece: a few arrays a block, not one a field, each an
	// object for the collector to trace)
	static inline var I = 11;
	static inline var I_KIND = 0;
	static inline var I_START = 1;
	static inline var I_END = 2;
	static inline var I_STYLE = 3;
	static inline var I_BOX = 4;
	static inline var I_MATCH = 5;
	static inline var I_LEVEL = 6;
	static inline var I_FONT = 7;
	static inline var I_PARENT = 8;
	static inline var I_DEPTH = 9;
	static inline var I_FLAGS = 10;
	static inline var F = 5;
	static inline var F_WIDTH = 0;
	static inline var F_HEIGHT = 1;
	static inline var F_BASELINE = 2;
	static inline var F_LETTER = 3;
	static inline var F_WORD = 4;
	static inline var P = 4;
	static inline var P_START = 0;
	static inline var P_END = 1;
	static inline var P_ITEM = 2;
	static inline var P_ENTRY = 3;

	static final NO_LEVELS = Bytes.alloc(0);
	// (process's code points, segment's pieces: scratch the next content takes again, its own columns copied
	// from them at their size once)
	static final codes:Array<Int> = [];
	static var sPc = new Vector<Int>(0);
	static var sPb = Bytes.alloc(0);
	static var sWidth = new Vector<Float>(0);
	// (columns before their first use: sized to what finish counts, not a guess each content makes and drops)
	static final NO_INTS = new Vector<Int>(0);
	static final NO_FLOATS = new Vector<Float>(0);
	static final NO_BOXES = new Vector<Box>(0);

	static function bytes(b:Bytes, n:Int):Bytes {
		var c = Bytes.alloc(n);
		c.blit(0, b, 0, b.length);
		return c;
	}

	function pieceRoom(n:Int) {
		if (n <= pWidth.length) return;
		var m = pWidth.length == 0 ? (n < 4 ? 4 : n) : n * 2;
		pc = ints(pc, m * P);
		pb = bytes(pb, m * 2);
		pWidth = floats(pWidth, m);
	}

	var compacted = false;

	// Its columns cut to what they hold (they grow by doubling, from 16 items
	// and 64 units): a long document keeps one a block, for its lines' hit
	// tests and its later layouts.
	public function compact() {
		// (once: a kept content is laid out again at each width)
		if (compacted) return;
		compacted = true;
		inline function slack(length:Int, used:Int):Bool
			return length > used + (used >> 2) + 8;
		if (slack(iSource.length, items)) {
			var m = items;
			it = fitInts(it, m * I);
			if (fl != null) fl = fitFloats(fl, m * F);
			iSource = fitBoxes(iSource, m);
		}
		if (slack(pWidth.length, pieces)) {
			var m = pieces;
			pc = fitInts(pc, m * P);
			pb = pb.sub(0, m * 2);
			pWidth = fitFloats(pWidth, m);
		}
		// (no atomics, no spacing: no floats)
		if (fl != null) {
			var zero = true;
			for (k in 0...items * F) if (fl[k] != 0) {
				zero = false;
				break;
			}
			if (zero) fl = null;
		}
		var n = text.length;
		var o = offsets, oLen = o.length, js = jumpScratch;
		js.resize(0);
		var prev = oLen > 0 ? o[0] : 0;
		js.push(0);
		js.push(prev);
		var lim = n < oLen ? n : oLen;
		for (u in 1...lim) {
			var cur = o[u];
			if (cur != prev + 1) {
				js.push(u);
				js.push(cur);
			}
			prev = cur;
		}
		for (u in lim...n + 1) {
			if (u == 0) continue;
			var cur = u < oLen ? o[u] : 0;
			if (u >= oLen || cur != prev + 1) {
				js.push(u);
				js.push(cur);
			}
			prev = cur;
		}
		var j = new Vector<Int>(js.length);
		for (k in 0...js.length) j[k] = js[k];
		jumps = j;
		offsets = null;
		// (all 0 without bidi: none kept)
		if (!bidi) levels = NO_LEVELS else if (slack(levels.length, n + 1)) levels = levels.sub(0, n + 1);
		if (slack(breaks.length, n + 1)) breaks = breaks.sub(0, n + 1);
	}

	static function fitInts(v:Vector<Int>, n:Int):Vector<Int> {
		var w = new Vector<Int>(n);
		Vector.blit(v, 0, w, 0, n);
		return w;
	}

	static function fitFloats(v:Vector<Float>, n:Int):Vector<Float> {
		var w = new Vector<Float>(n);
		Vector.blit(v, 0, w, 0, n);
		return w;
	}

	static function fitBoxes(v:Vector<Box>, n:Int):Vector<Box> {
		var w = new Vector<Box>(n);
		Vector.blit(v, 0, w, 0, n);
		return w;
	}

	static function ints(v:Vector<Int>, n:Int):Vector<Int> {
		var w = new Vector<Int>(n);
		Vector.blit(v, 0, w, 0, v.length);
		return w;
	}

	static function floats(v:Vector<Float>, n:Int):Vector<Float> {
		var w = new Vector<Float>(n);
		Vector.blit(v, 0, w, 0, v.length);
		return w;
	}

	// a segment break between two characters removed (CSS Text 3 §4.1.2):
	// next to a zero width space, or between two East Asian wide ones, not
	// Hangul and not emoji (as Firefox: emoji are wide, yet words of their own)
	static function removesBreak(before:Int, after:Int):Bool {
		if (before == 0x200B || after == 0x200B) return true;
		return before >= 0 && joins(before) && joins(after);
	}

	static inline function joins(c:Int):Bool
		return LineBreaks.wide(c) && !hangul(c) && !helder.engine.text.Emoji.presentation(c);

	static inline function hangul(c:Int):Bool
		return c >= 0x1100 && c <= 0x11FF || c >= 0x3130 && c <= 0x318F || c >= 0xAC00 && c <= 0xD7FF || c >= 0xA960 && c <= 0xA97F;

	// (a letter or digit, what capitalize's words are made of)
	static function isLetter(c:Int):Bool {
		if (c < 0x80) return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c >= "0".code && c <= "9".code;
		var k = LineBreaks.classOf(c);
		return k == LineBreaks.AL || k == LineBreaks.HL || k == LineBreaks.NU || k == LineBreaks.ID || k == LineBreaks.SA || k == LineBreaks.CM
			|| k == LineBreaks.H2 || k == LineBreaks.H3 || k == LineBreaks.JL || k == LineBreaks.JV || k == LineBreaks.JT || k == LineBreaks.AK
			|| k == LineBreaks.AS || k == LineBreaks.CJ;
	}

	// text-transform's form of a character (its case's, full-width, full-size kana)
	static function transformed(c:Int, t:Int, letterBefore:Bool):String {
		var s = String.fromCharCode(c);
		switch t & InlineTransform.CASE {
			case 1:
				if (!letterBefore) s = CaseData.title(c) ?? CaseData.upper(c) ?? s.toUpperCase();
			case 2:
				s = CaseData.upper(c) ?? s.toUpperCase();
			case 3:
				s = CaseData.lower(c) ?? s.toLowerCase();
			case _:
		}
		if (t & (InlineTransform.FullWidth : Int) != 0) {
			var buf = new StringBuf();
			for (i in 0...s.length) {
				var d = StringTools.fastCodeAt(s, i);
				buf.addChar(d == 32 ? 0x3000 : d >= 0x21 && d <= 0x7E ? d - 0x21 + 0xFF01 : d);
			}
			s = buf.toString();
		}
		if (t & (InlineTransform.FullSizeKana : Int) != 0 && s.length == 1) s = String.fromCharCode(fullSizeKana(StringTools.fastCodeAt(s, 0)));
		return s;
	}

	// (the small kana and their full sizes: CSS Text 3's table)
	static function fullSizeKana(c:Int):Int {
		var small = "ぁぃぅぇぉゕゖっゃゅょゎァィゥェォヵㇰヶㇱㇲッㇳㇴㇵㇶㇷㇸㇹㇺャュョㇻㇼㇽㇾㇿヮｧｨｩｪｫｯｬｭｮ";
		var full = "あいうえおかけつやゆよわアイウエオカクケシスツトヌハヒフヘホムヤユヨラリルレロワｱｲｳｴｵﾂﾔﾕﾖ";
		var k = small.indexOf(String.fromCharCode(c));
		return k < 0 ? c : StringTools.fastCodeAt(full, k);
	}

	// --- bidi ---

	// every unit's level: UAX #9 on each paragraph (between forced breaks),
	// the inline boxes' embeddings and isolates as their controls (opened
	// again after a break inside them), atomics as U+FFFC; then each text
	// item cut where its level changes
	function bidiLevels() {
		var n = text.length;
		if (levels.length < n + 1) levels = Bytes.alloc(n + 1);
		levels.fill(0, n + 1, 0);
		var base = root.direction() == Rtl ? 1 : 0;
		direction = base;
		var plaintext = root.unicodeBidi() == Plaintext;
		rtl = base == 1;
		paragraphs.resize(0);
		isolates.resize(0);
		var explicit = false;
		if (!rtl) {
			var i = 0;
			while (i < n) {
				var c = StringTools.fastCodeAt(text, i++);
				if (c < 0x590) continue;
				if (c >= 0xD800 && c < 0xDC00 && i < n) c = 0x10000 + ((c - 0xD800) << 10) + (StringTools.fastCodeAt(text, i++) - 0xDC00);
				var k = Bidi.classOf(c);
				if (k == Bidi.R || k == Bidi.AL || k == Bidi.RLE || k == Bidi.RLO || k == Bidi.RLI || k == Bidi.FSI) {
					rtl = true;
					break;
				}
				if (k >= Bidi.LRE && k <= Bidi.PDI) explicit = true;
			}
		}
		// (a block container's bidi-override: its inline content's, each paragraph in an override, CSS Writing Modes 3 §2.2)
		var rootBidi = root.unicodeBidi();
		var forced = rootBidi == BidiOverride || rootBidi == IsolateOverride ? (base == 1 ? 0x202E : 0x202D) : -1;
		var any = rtl || explicit || plaintext || forced >= 0;
		for (k in 1...styles.length)
			if (styles[k].direction() == Rtl) rtl = true;
		// (an override or embedding asked for: the algorithm, even on left-to-right text)
		if (!any)
			for (k in 1...styles.length)
				if (styles[k].unicodeBidi() != Normal) any = true;
		bidi = any;
		if (!any) {
			for (i in 0...items)
				it[I * i + I_LEVEL] = 0;
			return;
		}
		// (the code points of a paragraph, the controls among them, the unit each is: -1 a control's)
		var cps:Array<Int> = [], at:Array<Int> = [], open:Array<Int> = [];
		// (the isolates' levels in item order, and where each one's control is in the paragraph)
		var marks:Array<Int> = [], pending:Array<Int> = [];
		var first = 0;
		function paragraph() {
			if (cps.length == 0) return;
			var r = Bidi.levels(cps, plaintext ? -1 : base);
			paragraphs.push(first);
			paragraphs.push(r.base);
			var k = 0;
			while (k < pending.length) {
				marks[pending[k]] = r.levels[pending[k + 1]];
				k += 2;
			}
			pending.resize(0);
			for (k in 0...cps.length) {
				var u = at[k];
				if (u < 0) continue;
				levels.set(u, r.levels[k]);
				if (cps[k] >= 0x10000) levels.set(u + 1, r.levels[k]);
			}
			cps.resize(0);
			at.resize(0);
		}
		inline function control(c:Int) {
			cps.push(c);
			at.push(-1);
		}
		if (forced >= 0) control(forced);
		// (whether the innermost embedding is an override, the root's at the bottom)
		var overrides = [forced >= 0];
		for (i in 0...items) {
			switch kind(i) {
				case Open:
					open.push(i);
					var ub = styles[it[I * i + I_STYLE]].unicodeBidi();
					if (ub != Normal) overrides.push(ub == BidiOverride || ub == IsolateOverride);
					var cs = opening(styles[it[I * i + I_STYLE]]);
					if (cs.length > 0 && cs[0] >= 0x2066 && cs[0] <= 0x2068) {
						pending.push(marks.length);
						pending.push(cps.length);
						marks.push(-1);
					}
					for (c in cs)
						control(c);
				case Close:
					if (open.length > 0) {
						var o = open.pop();
						if (styles[it[I * o + I_STYLE]].unicodeBidi() != Normal && overrides.length > 1) overrides.pop();
						var cs = closing(styles[it[I * o + I_STYLE]]);
						if (cs.length > 0 && cs[cs.length - 1] == 0x2069) {
							pending.push(marks.length);
							pending.push(cps.length + cs.length - 1);
							marks.push(-1);
						}
						for (c in cs)
							control(c);
					}
				case Break:
					// (its paragraph ends here; the boxes still open, opened again after it)
					cps.push(10);
					at.push(it[I * i + I_START]);
					paragraph();
					first = it[I * i + I_END];
					if (forced >= 0) control(forced);
					for (o in open)
						for (c in opening(styles[it[I * o + I_STYLE]]))
							control(c);
				case _:
					it[I * i + I_FLAGS] = overrides[overrides.length - 1] ? it[I * i + I_FLAGS] | OVERRIDE : it[I * i + I_FLAGS] & ~OVERRIDE;
					var u = it[I * i + I_START];
					while (u < it[I * i + I_END]) {
						var c = StringTools.fastCodeAt(text, u), len = 1;
						if (c >= 0xD800 && c < 0xDC00 && u + 1 < it[I * i + I_END]) {
							c = 0x10000 + ((c - 0xD800) << 10) + (StringTools.fastCodeAt(text, u + 1) - 0xDC00);
							len = 2;
						}
						cps.push(c);
						at.push(u);
						u += len;
					}
			}
		}
		paragraph();
		splitLevels();
		// (zero-length items: the level of what is before them)
		for (j in 0...items)
			if (it[I * j + I_END] == it[I * j + I_START]) it[I * j + I_LEVEL] = j > 0 ? it[I * (j - 1) + I_LEVEL] : base;
		if (marks.length == 0) return;
		// (the isolating boxes' Opens and Closes, met in the same order)
		var m = 0, opened:Array<Int> = [];
		isolates.resize(items);
		for (j in 0...items) {
			isolates[j] = -1;
			switch kind(j) {
				case Open:
					var cs = opening(styles[it[I * j + I_STYLE]]);
					var iso = cs.length > 0 && cs[0] >= 0x2066 && cs[0] <= 0x2068;
					opened.push(iso ? 1 : 0);
					if (iso) isolates[j] = marks[m++];
				case Close:
					if (opened.length > 0 && opened.pop() == 1) isolates[j] = marks[m++];
				case _:
			}
		}
	}

	// (the controls an inline box's unicode-bidi opens and closes)
	static function opening(s:InlineStyle):Array<Int> {
		var rtl = s.direction() == Rtl;
		return switch s.unicodeBidi() {
			case Embed: [rtl ? 0x202B : 0x202A];
			case Isolate: [rtl ? 0x2067 : 0x2066];
			case BidiOverride: [rtl ? 0x202E : 0x202D];
			case IsolateOverride: [rtl ? 0x2067 : 0x2066, rtl ? 0x202E : 0x202D];
			case Plaintext: [0x2068];
			case _: [];
		}
	}

	static function closing(s:InlineStyle):Array<Int>
		return switch s.unicodeBidi() {
			case Embed | BidiOverride: [0x202C];
			case Isolate | Plaintext: [0x2069];
			case IsolateOverride: [0x202C, 0x2069];
			case _: [];
		}

	// (each text item of one level: cut where it changes, the items made again in one pass)
	function splitLevels() {
		var cuts = 0;
		for (i in 0...items) {
			if (it[I * i + I_END] > it[I * i + I_START]) it[I * i + I_LEVEL] = levels.get(it[I * i + I_START]);
			if (kind(i) == Text)
				for (u in it[I * i + I_START] + 1...it[I * i + I_END])
					if (levels.get(u) != levels.get(u - 1)) cuts++;
		}
		if (cuts == 0) return;
		var old = items, moved = new Vector<Int>(old);
		var from = new InlineContent(root, fonts, shaper);
		from.itemRoom(old);
		for (i in 0...old)
			from.copyFrom(this, i, i);
		items = 0;
		itemRoom(old + cuts);
		for (i in 0...old) {
			moved[i] = items;
			copyFrom(from, i, items);
			items++;
			if (from.kind(i) == Text)
				for (u in from.it[I * i + I_START] + 1...from.it[I * i + I_END])
					if (levels.get(u) != levels.get(u - 1)) {
						it[I * (items - 1) + I_END] = u;
						copyFrom(from, i, items);
						it[I * items + I_START] = u;
						it[I * items + I_LEVEL] = levels.get(u);
						items++;
					}
		}
		for (i in 0...items) {
			if (it[I * i + I_BOX] >= 0) it[I * i + I_BOX] = moved[it[I * i + I_BOX]];
			if (it[I * i + I_MATCH] >= 0) it[I * i + I_MATCH] = moved[it[I * i + I_MATCH]];
			if (it[I * i + I_PARENT] >= 0) it[I * i + I_PARENT] = moved[it[I * i + I_PARENT]];
		}
	}

	function copyFrom(o:InlineContent, from:Int, to:Int) {
		it[I * to + I_KIND] = o.it[I * from + I_KIND];
		it[I * to + I_START] = o.it[I * from + I_START];
		it[I * to + I_END] = o.it[I * from + I_END];
		it[I * to + I_STYLE] = o.it[I * from + I_STYLE];
		it[I * to + I_BOX] = o.it[I * from + I_BOX];
		it[I * to + I_MATCH] = o.it[I * from + I_MATCH];
		it[I * to + I_LEVEL] = o.it[I * from + I_LEVEL];
		it[I * to + I_FONT] = o.it[I * from + I_FONT];
		fl[F * to + F_WIDTH] = o.atomicWidth(from);
		fl[F * to + F_HEIGHT] = o.atomicHeight(from);
		fl[F * to + F_BASELINE] = o.atomicBaseline(from);
		iSource[to] = o.iSource[from];
		it[I * to + I_PARENT] = o.it[I * from + I_PARENT];
		it[I * to + I_DEPTH] = o.it[I * from + I_DEPTH];
		it[I * to + I_FLAGS] = o.it[I * from + I_FLAGS];
		fl[F * to + F_LETTER] = o.letterSpacing(from);
		fl[F * to + F_WORD] = o.wordSpacing(from);
	}

	// --- break opportunities ---

	static final analyzer = new LineBreaks();

	function opportunities() {
		var n = text.length;
		if (breaks.length < n + 1) breaks = Bytes.alloc(n + 1);
		var opts:Null<Bytes> = null;
		for (i in 0...items) {
			if (it[I * i + I_END] == it[I * i + I_START]) continue;
			var s = styles[it[I * i + I_STYLE]], o = 0;
			switch s.lineBreak() {
				case Strict: o |= LineBreaks.STRICT;
				case Loose: o |= LineBreaks.LOOSE;
				case Anywhere: o |= LineBreaks.ANYWHERE;
				case _:
			}
			switch s.wordBreak() {
				case BreakAll: o |= LineBreaks.BREAK_ALL;
				case KeepAll: o |= LineBreaks.KEEP_ALL;
				case _:
			}
			if (kind(i) == Atomic) o |= LineBreaks.ATOMIC;
			if (o != 0) {
				if (opts == null) {
					if (optScratch.length < n + 1) optScratch = Bytes.alloc(n + 1);
					opts = optScratch;
					opts.fill(0, n + 1, 0);
				}
				opts.fill(it[I * i + I_START], it[I * i + I_END] - it[I * i + I_START], o);
			}
		}
		analyzer.analyze(text, 0, n, breaks, opts);
		// (white-space's wrapping, hyphens, break-spaces' spaces: each boundary by the items on its sides)
		var txt = text, br = breaks, itA = it;
		for (a in 0...items) {
			var aStart = itA[I * a + I_START], aEnd = itA[I * a + I_END];
			if (aEnd <= aStart) continue;
			var from = aStart + 1;
			var to = aEnd < n ? aEnd + 1 : n;
			if (from >= to) continue;
			var fa = itA[I * a + I_FLAGS];
			if (fa & WRAPS != 0 && fa & BREAK_SPACES == 0) {
				var noHy = fa & NO_HYPHENS != 0;
				for (u in from...to) {
					var s = br.get(u), status = s & LineBreaks.STATUS;
					if (status == LineBreaks.NONE) {
						if (u == aEnd) {
							var before = StringTools.fastCodeAt(txt, u - 1);
							if ((before == 32 || before == 9) && StringTools.fastCodeAt(txt, u) != 10)
								br.set(u, s & ~LineBreaks.STATUS | LineBreaks.ALLOWED);
						}
						continue;
					}
					if (status == LineBreaks.FORCED) continue;
					var before = StringTools.fastCodeAt(txt, u - 1);
					if (before == "|".code && (opts == null || (opts.get(u - 1) | opts.get(u)) == 0)) {
						// Blink keeps a pipe inside printable ASCII text together at normal breaks.
						var after = StringTools.fastCodeAt(txt, u);
						if (after > 0x20 && after < 0x7F) br.set(u, s & ~LineBreaks.STATUS | LineBreaks.NONE);
					} else if (before == 0xAD) {
						if (noHy) br.set(u, s & ~LineBreaks.STATUS | LineBreaks.NONE) else br.set(u, s | HYPHEN);
					}
				}
			} else {
				var wraps = fa & WRAPS != 0, breakSpaces = fa & BREAK_SPACES != 0, noHy = fa & NO_HYPHENS != 0;
				for (u in from...to) {
					var s = br.get(u), status = s & LineBreaks.STATUS;
					if (status == LineBreaks.FORCED) continue;
					var before = StringTools.fastCodeAt(txt, u - 1);
					if (status == LineBreaks.NONE) {
						if ((before == 32 || before == 9) && StringTools.fastCodeAt(txt, u) != 10
							&& (breakSpaces || (wraps && u == aEnd))) {
							br.set(u, s & ~LineBreaks.STATUS | LineBreaks.ALLOWED);
						}
						continue;
					}
					if (!wraps) {
						br.set(u, s & ~LineBreaks.STATUS | LineBreaks.NONE);
					} else if (before == "|".code && (opts == null || (opts.get(u - 1) | opts.get(u)) == 0)) {
						var after = StringTools.fastCodeAt(txt, u);
						if (after > 0x20 && after < 0x7F) br.set(u, s & ~LineBreaks.STATUS | LineBreaks.NONE);
					} else if (before == 0xAD) {
						if (noHy) br.set(u, s & ~LineBreaks.STATUS | LineBreaks.NONE) else br.set(u, s | HYPHEN);
					}
				}
			}
		}
		hyphenate();
	}

	// hyphens: auto: each word's hyphenation points (helder.engine.text's
	// Hyphenation, its language's by the item's lang) as opportunities that
	// show a hyphen. As TextLayout and browsers leave them: words shorter than
	// HYPHEN_WORD letters, with a soft hyphen, in capitals, and the words of a
	// token (between spaces) with a digit, an @, /, \ or _, or a . or : inside
	// it; at least HYPHEN_SIDE letters on each side of a point
	public static inline var HYPHEN_WORD = 5;
	public static inline var HYPHEN_SIDE = 2;

	function hyphenate() {
		for (i in 0...items) {
			if (kind(i) != Text || it[I * i + I_FLAGS] & WRAPS == 0) continue;
			var st = styles[it[I * i + I_STYLE]];
			if (st.hyphens() != Auto) continue;
			var h = helder.engine.text.Hyphenation.get(st.lang());
			if (h == null) continue;
			var u = it[I * i + I_START], e = it[I * i + I_END];
			inline function at(k:Int):Int
				return StringTools.fastCodeAt(text, k);
			while (u < e) {
				if (at(u) == 32 || at(u) == 9 || at(u) == 10) {
					u++;
					continue;
				}
				// (a token: up to a space)
				var t = u, skip = false;
				while (u < e && at(u) != 32 && at(u) != 9 && at(u) != 10) {
					var c = at(u);
					if (c >= "0".code && c <= "9".code || c == "@".code || c == "/".code || c == "\\".code || c == "_".code
						|| (c == ".".code || c == ":".code) && u + 1 < e && isLetter(at(u + 1)))
						skip = true;
					u++;
				}
				if (skip) continue;
				var j = t;
				while (j < u) {
					while (j < u && !isLetter(at(j)))
						j++;
					var w = j, shy = false, lower = false;
					while (j < u && (isLetter(at(j)) || at(j) == 0xAD)) {
						var c = at(j);
						if (c == 0xAD) shy = true;
						else if (String.fromCharCode(c).toUpperCase() != String.fromCharCode(c)) lower = true;
						j++;
					}
					if (j - w < HYPHEN_WORD || shy || !lower) continue;
					for (p in h.points(text.substring(w, j))) {
						if (p < HYPHEN_SIDE || p > j - w - HYPHEN_SIDE) continue;
						var b = breaks.get(w + p);
						// (not inside a cluster: a mark, a joiner)
						if (b & LineBreaks.STATUS == LineBreaks.NONE && b & LineBreaks.CLUSTER != 0) breaks.set(w + p, b | LineBreaks.ALLOWED | HYPHEN);
					}
				}
			}
		}
	}

	// --- pieces ---

	function segment() {
		pieces = 0;
		pc = sPc;
		pb = sPb;
		pWidth = sWidth;
		split();
		// (kept grown for the next; this one's own at its size)
		sPc = pc;
		sPb = pb;
		sWidth = pWidth;
		var m = pieces;
		pc = fitInts(pc, m * P);
		pb = pb.sub(0, m * 2);
		pWidth = fitFloats(pWidth, m);
	}

	function split() {
		var txt = text, br = breaks, itA = it;
		for (i in 0...items) {
			var k:InlineItem = cast itA[I * i + I_KIND];
			var iStart = itA[I * i + I_START], e = itA[I * i + I_END];
			if (k != Text) {
				var p = addPiece(ITEM, iStart, e, i);
				// (a Close ends what is before it: no break before it; but a box's closing control is text: after a forced break, on the next line)
				pb.set(2 * p + 1, k == Close && !takesBreak(i) ? LineBreaks.NONE : breakBefore(i));
				continue;
			}
			var u = iStart;
			while (u < e) {
				var c = StringTools.fastCodeAt(txt, u);
				var kindOf:Int;
				var v = u + 1;
				if (c == 32) {
					kindOf = SPACE;
					while (v < e && StringTools.fastCodeAt(txt, v) == 32 && (br.get(v) & LineBreaks.STATUS) == LineBreaks.NONE)
						v++;
				} else if (c == 9) {
					kindOf = TAB;
				} else {
					kindOf = WORD;
					while (v < e) {
						var d = StringTools.fastCodeAt(txt, v);
						if (d == 32 || d == 9 || (br.get(v) & LineBreaks.STATUS) != LineBreaks.NONE) break;
						v++;
					}
				}
				var p = pieces++;
				if (pieces * P > pc.length) pieceRoom(pieces);
				var pb2 = p << 1, po = P * p;
				pb.set(pb2, kindOf);
				pb.set(pb2 + 1, u == iStart ? breakBefore(i) : br.get(u) & (LineBreaks.STATUS | HYPHEN));
				pc[po + P_START] = u;
				pc[po + P_END] = v;
				pc[po + P_ITEM] = i;
				pc[po + P_ENTRY] = -1;
				pWidth[p] = 0;
				u = v;
			}
		}
	}

	// (the opportunity before item i: the boundary at its start, taken by
	// the first item there after any Close (they end what is before them))
	function breakBefore(i:Int):Int {
		var at = it[I * i + I_START];
		if (at == 0) return LineBreaks.NONE;
		var s = breaks.get(at) & (LineBreaks.STATUS | HYPHEN);
		if (s == LineBreaks.NONE) return s;
		var j = i - 1;
		while (j >= 0 && it[I * j + I_START] == at && it[I * j + I_END] == at && kind(j) != Close)
			j--;
		if (j >= 0 && kind(j) == Close && it[I * j + I_START] == at && takesBreak(j)) return LineBreaks.NONE;
		return j == i - 1 ? s : LineBreaks.NONE;
	}

	// (a Close whose box's unicode-bidi closes a control after a forced break:
	// the control is text, Blink's, so the box ends on the next line; the
	// forced break is before it. Only in content with something right to
	// left: HTML's isolate on div, p and the like would otherwise move a
	// left-to-right box's end, which neither Chromium, whose sheet doesn't
	// have it, nor Firefox does)
	function takesBreak(close:Int):Bool {
		var b = it[I * close + I_BOX], at = it[I * close + I_START];
		if (!rtl || b < 0 || it[I * b + I_FLAGS] & CONTROLS == 0 || at == 0 || breaks.get(at) & LineBreaks.STATUS != LineBreaks.FORCED) return false;
		// (the first such Close there takes it)
		var j = close - 1;
		while (j >= 0 && it[I * j + I_START] == at && it[I * j + I_END] == at) {
			if (kind(j) == Close && it[I * j + I_BOX] >= 0 && it[I * (it[I * j + I_BOX]) + I_FLAGS] & CONTROLS != 0) return false;
			j--;
		}
		return true;
	}

	function addPiece(kind:Int, start:Int, end:Int, item:Int):Int {
		var p = pieces++;
		pieceRoom(pieces);
		pb.set(2 * p + 0, kind);
		pc[P * p + P_START] = start;
		pc[P * p + P_END] = end;
		pc[P * p + P_ITEM] = item;
		pb.set(2 * p + 1, LineBreaks.NONE);
		pc[P * p + P_ENTRY] = -1;
		pWidth[p] = 0;
		return p;
	}

	// each piece's advance: words and spaces shaped, boxes' edges, atomics' margin boxes
	function shape() {
		shapedIn = shaper.generation;
		if (pieces >= InlineShaper.PARALLEL_MISS_THRESHOLD && helder.engine.text.TextShaper.workerCount() > 1) {
			var batch:Array<InlineShaper.InlineShapeRequest> = [];
			for (p in 0...pieces) {
				var k = pb.get(2 * p + 0);
				if (k != WORD && k != SPACE) continue;
				var i = pc[P * p + P_ITEM];
				var f = it[I * i + I_FONT];
				var rtl = k != WORD ? 0 : (it[I * i + I_LEVEL] & 1 == 1 ? InlineShaper.RTL : 0) | (it[I * i + I_FLAGS] & OVERRIDE != 0 ? InlineShaper.OVERRIDE : 0);
				batch.push(new InlineShaper.InlineShapeRequest(fonts.set(f), f, text, pc[P * p + P_START], pc[P * p + P_END], rtl, letterSpacing(i), wordSpacing(i)));
			}
			shaper.preShapeBatch(batch);
			shapedIn = shaper.generation;
		}
		var lastF = -1, lastSet:Null<helder.engine.text.FontSet> = null;
		var spEntry = -1, spF = -1, spGen = -1, spLetter = 0.0, spWord = 0.0, spWidth = 0.0;
		for (p in 0...pieces) {
			var po = P * p;
			var i = pc[po + P_ITEM];
			var k = pb.get(2 * p + 0);
			switch k {
				case WORD | SPACE:
					var f = it[I * i + I_FONT];
					var ps = pc[po + P_START], pe = pc[po + P_END];
					var ls = letterSpacing(i), ws = wordSpacing(i);
					if (k == SPACE && pe - ps == 1) {
						if (spEntry >= 0 && spF == f && spLetter == ls && spWord == ws && spGen == shaper.generation) {
							pc[po + P_ENTRY] = spEntry;
							pWidth[p] = spWidth;
							continue;
						}
						if (f != lastF) {
							lastF = f;
							lastSet = fonts.set(f);
						}
						var e = shaper.shape(lastSet, f, text, ps, pe, 0, ls, ws);
						spGen = shaper.generation;
						spEntry = e;
						spF = f;
						spLetter = ls;
						spWord = ws;
						spWidth = shaper.width(e);
						pc[po + P_ENTRY] = e;
						pWidth[p] = spWidth;
						continue;
					}
					if (f != lastF) {
						lastF = f;
						lastSet = fonts.set(f);
					}
					var rtl = k != WORD ? 0 : (it[I * i + I_LEVEL] & 1 == 1 ? InlineShaper.RTL : 0) | (it[I * i + I_FLAGS] & OVERRIDE != 0 ? InlineShaper.OVERRIDE : 0);
					var e = shaper.shape(lastSet, f, text, ps, pe, rtl, ls, ws);
					pc[po + P_ENTRY] = e;
					pWidth[p] = shaper.width(e);
				case TAB:
					// (tab-size: spaces of the block container's font, each with its spacing, as Blink measures it; or a length)
					var t = root.tabSize(), f = fonts.idOf(root);
					tabSpace = shaper.width(shaper.shape(fonts.set(f), f, " ", 0, 1, 0, 0, 0));
					if (t > 0) {
						var e = shaper.shape(fonts.set(f), f, " ", 0, 1, 0, root.letterSpacing(), root.wordSpacing());
						pWidth[p] = t * shaper.width(e);
					} else pWidth[p] = -t;
				case _:
					var s = styles[it[I * i + I_STYLE]];
					pWidth[p] = switch kind(i) {
						case Open | Close:
							if ((kind(i) == Open) == opensAtStart(s)) s.marginStart() + s.borderStart() + s.paddingStart()
							else s.marginEnd() + s.borderEnd() + s.paddingEnd();
						case Atomic: s.marginStart() + atomicWidth(i) + s.marginEnd();
						case _: 0;
					}
			}
		}
		kernAcross();
	}

	// (a word's last glyph kerned with the next word's or space's first, across inline boxes' edges too, as Blink
	// shapes text in one font as one: but for an edge with margin, border or padding, which breaks its shaping)
	function kernAcross() {
		var lastSt = -1, noKern = false;
		var lastF = -1, lastSet:Null<helder.engine.text.FontSet> = null;
		var sh = shaper;
		for (p in 0...pieces) {
			var k = pb.get(2 * p + 0);
			if (k != WORD && k != SPACE) continue;
			var i = pc[P * p + P_ITEM], q = p + 1;
			while (q < pieces && pWidth[q] == 0 && (kind(pc[P * q + P_ITEM]) == Open || kind(pc[P * q + P_ITEM]) == Close)) q++;
			if (q >= pieces) continue;
			var kq = pb.get(2 * q + 0), j = pc[P * q + P_ITEM];
			var fi = it[I * i + I_FONT];
			if (kq != WORD && kq != SPACE || it[I * j + I_FONT] != fi || it[I * i + I_LEVEL] & 1 == 1 || it[I * j + I_LEVEL] & 1 == 1) continue;
			if (fl != null && letterSpacing(i) != letterSpacing(j)) continue;
			var si = it[I * i + I_STYLE];
			if (si != lastSt) {
				lastSt = si;
				noKern = styles[si].fontKerning() == None;
			}
			if (noKern) continue;
			var a = pc[P * p + P_ENTRY], b = pc[P * q + P_ENTRY];
			var ac = sh.glyphCount(a);
			if (ac == 0 || sh.glyphCount(b) == 0) continue;
			var g = sh.glyphStart(a) + ac - 1, h = sh.glyphStart(b);
			var faceIdx = sh.faceIndex(g);
			if (sh.faceIndex(h) != faceIdx) continue;
			var kern = sh.kerning(faceIdx, sh.id(g), sh.id(h));
			if (kern != 0) {
				if (fi != lastF) {
					lastF = fi;
					lastSet = fonts.set(fi);
				}
				pWidth[p] += kern * lastSet.scale(sh.faces[faceIdx]);
			}
		}
	}
}

// What an item of InlineContent is (what the box tree gives the IFC)
enum abstract InlineItem(Int) to Int {
	// text in one style, from one text box
	var Text;
	// an inline box's start and end
	var Open;
	var Close;
	// an inline-block, replaced element, inline flex or grid
	var Atomic;
	// a forced break (<br>, a preserved segment break)
	var Break;
	// a float's and an absolutely positioned box's place
	var Float;
	var Abspos;
}

// (what the builder was given, finish's to process: columns, a set a
// content being built (an inline-block's is built inside its parent's),
// given back by finish for the next)
private class Raw {
	static final free:Array<Raw> = [];

	public var length(default, null) = 0;
	public final kinds:Array<Int> = [];
	public final texts:Array<String> = [];
	public final styles:Array<Int> = [];
	public final sources:Array<Null<Box>> = [];
	public final offsets:Array<Int> = [];
	// (an atomic's width, height and baseline, 3 an item)
	public final sizes:Array<Float> = [];

	function new() {}

	public static function take():Raw
		return free.length > 0 ? free.pop() : new Raw();

	public function push(kind:InlineItem, text:String, style:Int, source:Null<Box>, offset:Int):Int {
		var i = length++;
		kinds[i] = cast kind;
		texts[i] = text;
		styles[i] = style;
		sources[i] = source;
		offsets[i] = offset;
		return i;
	}

	// (its boxes and texts let go: a closed document's not held)
	public function give() {
		for (i in 0...length) {
			texts[i] = null;
			sources[i] = null;
		}
		length = 0;
		free.push(this);
	}
}
