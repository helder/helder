package helder.engine.ui.flow;

import helder.engine.canvas.ShapedRun;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxInline;
import helder.engine.ui.box.BoxKind;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.Len.Lens;
import helder.engine.ui.flow.InlineLayout;
import helder.engine.ui.flow.InlineValues;

// A block container's lines: its inline formatting context built from the
// box tree (InlineContent: text runs with their DOM text, inline boxes
// opened and closed, atomic inlines laid out first, forced breaks, floats'
// and absolutely positioned boxes' places), laid out by the inline lane's
// engine (InlineLayout, LineBuilder), and its output made fragments: a
// line each, its inline boxes' spans nested as the boxes are, text runs
// with their glyph runs, atomics, hyphens and ellipses. Floats met in the
// lines are placed at the top of the line they are in, and the lines laid
// out again around them until they stay; absolutely positioned boxes get
// their static place. Outside list markers sit before the first line.
class BlockLines {
	final flow:BlockFlow;
	// (one engine layout a nesting depth: an atomic inline's lines are laid out inside another's)
	final layouts:Array<InlineLayout> = [];
	var depth = 0;
	// (a block's leaders filled: built as they are)
	var filling = false;
	final markerLayout = new InlineLayout();
	static final NO_BOXES:Array<Box> = [];
	// (firstLineOf's, reused)
	static final lineChain:Array<Box> = [];
	static final NO_STATICS:Array<{x:Float, y:Float}> = [];
	static final NO_FRAGMENTS:Array<Int> = [];
	// (text's: each glyph's characters' end)
	final ends:Array<Int> = [];
	// (a line's spans and adoptions, fragments(): stamped per line, kept to grow)
	var lineStamp = 0;
	final spanStamp:Array<Int> = [];
	final spanOf:Array<Int> = [];
	final spanX:Array<Float> = [];
	final spanY:Array<Float> = [];
	final firstStamp:Array<Int> = [];
	final firstOf:Array<Int> = [];
	final aParent:Array<Int> = [];
	final aChild:Array<Int> = [];
	final aX:Array<Float> = [];
	// (a line's spans by depth and its adoptions in order, fragments(): kept to grow)
	final spansOrder:Array<Int> = [];
	final adoptOrder:Array<Int> = [];
	final aY:Array<Float> = [];

	// (each depth's lines' state, layout's)
	final lays:Array<Lay> = [];

	public function new(flow:BlockFlow)
		this.flow = flow;

	public function layout(block:Box, width:Float, space:Space, frag:Int, ox:Float, oy:Float, pct:Float):{height:Float, lines:Int, baseline:Float} {
		var built = build(block, space, width, pct, false);
		var c = built.content;
		var frags = space.fragments;
		if (layouts.length <= depth) layouts.push(new InlineLayout());
		var l = layouts[depth++];
		// (in a fragmentainer, resumed at a line: laid out from its break, the lines before it and their floats
		// were in the fragmentainers before)
		var fr = space.fragmentation;
		var resume = fr != null ? fr.resume(block) : null;
		var from = resume != null ? resume.from : null;
		// (resumed inside a line past the fragmentainer's end: the lines from it up by what the ones before showed of it,
		// clipped to the page)
		var shift = resume != null && resume.line == BreakToken.LINE ? resume.shift ?? 0.0 : 0.0;
		if (shift > 0) block.flags |= Box.SLICED;
		oy -= shift;
		// (the lines' state and the constraints' callbacks one a depth, reused: none made a block)
		if (lays.length < depth) lays.push(new Lay());
		var st = lays[depth - 1], constraints = st.constraints;
		st.begin(space.lineWidth, space.clearance, space.pin, ox, oy, width);
		constraints.exactMetrics = space.exact;
		constraints.quirks = space.quirks;
		constraints.lazyText = true;
		constraints.clamp = block.clamp;
		st.built = built;
		try {
			// (floats placed where their lines put them, the lines then laid out around them: until they stay)
			lay(st, l, from, space, oy);
			// (::first-line: the content up to the first line's end in its style, laid out again until that end stays)
			var line = from == null && l.lines > 0 ? firstLineOf(block) : null;
			if (line != null) {
				// (all of it in that style: where the first line ends; then that line's content alone in it, the line ending
				// there, as laid out alone, the rest after)
				for (pass in 0...2) {
					var split = pass == 0 ? null : l.lines > 1 ? c.position(l.breakAt(1).unit) : null;
					if (pass == 1 && split == null) break;
					if (st.placed > 0 && space.unplace != null) space.unplace(st.placed);
					st.placed = 0;
					st.tops.resize(0);
					built = st.built = build(block, space, width, pct, false, false, line, split);
					c = built.content;
					constraints.firstLineEnd = built.lineEnd;
					lay(st, l, from, space, oy);
				}
			}
			// (leaders: their fill repeated to their lines' room, the lines laid out again)
			if (built.leaders.length > 0 && fill(l, built)) {
				if (st.placed > 0 && space.unplace != null) space.unplace(st.placed);
				st.placed = 0;
				st.tops.resize(0);
				filling = true;
				built = st.built = build(block, space, width, pct, false);
				filling = false;
				c = built.content;
				lay(st, l, from, space, oy);
			}
			// (class B: between lines, from the second here, the floats of the lines before it before it too; a
			// break taken ends this fragment's lines)
			var last = l.lines, overflows = false;
			if (fr != null) {
				var top = space.reserve + space.pageTop - shift, next = 0;
				var floats = st.floats, tops = st.tops, bottoms = st.bottoms, placedTops = st.placedTops;
				var statics = floats.length > 0 ? floatStatics(l) : [];
				// (a break before line k past the floats leading it that it was pushed below, placed here: not placed again;
				// one carried to the next fragmentainer whole, none here, is)
				function breakAt(k:Int):InlineBreak {
					var at = l.breakAt(k), past = -1;
					for (j in 0...statics.length) {
						var s = statics[j];
						if (s.line == k && s.leading && j < placedTops.length && placedTops[j] + 0.01 < l.lineTop(k)
							&& bottoms[j] > placedTops[j] + 0.01) past = s.item;
					}
					if (past < 0) return at;
					var p = at.piece;
					while (p < c.pieces && c.pieceItem(p) <= past) p++;
					return InlineBreak.at(c, p, p < c.pieces ? c.pieceStart(p) : c.text.length, at.line, at.afterForced);
				}
				for (k in 0...l.lines) {
					while (next < bottoms.length && next < tops.length && tops[next] < l.lineTop(k)) fr.floated(top + bottoms[next++]);
					var bottom = top + (k == 0 ? 0 : l.lineTop(k - 1) + l.lineHeight(k - 1));
					if (fr.inLines(block, 0, k, l.lines, bottom, breakAt(k)) || fr.stopped) {
						last = k;
						break;
					}
					// (a line past the end at the fragmentainer's top, nothing before it here to break at, monolithic: a break
					// inside it, its overflow on the pages after; elsewhere it goes to the next whole)
					var lineTop = space.pageTop - shift + l.lineTop(k);
					if (lineTop <= 0.01 && lineTop + l.lineHeight(k) + space.reserve > fr.size + 0.01 && fr.overflowing(block, l.breakAt(k), lineTop)) {
						block.flags |= Box.SLICED;
						last = k + 1;
						overflows = true;
						break;
					}
				}
				if (last == l.lines) while (next < bottoms.length) fr.floated(top + bottoms[next++]);
			}
			var end = last < l.lines ? l.lineTop(last) : Math.POSITIVE_INFINITY;
			// (the floats of the lines from last on: the next fragmentainer's)
			if (last < l.lines && space.unplace != null) {
				var later = 0;
				for (k in 0...st.floats.length) if (k < st.tops.length && st.tops[k] >= end) later++;
				if (later > 0) space.unplace(later);
			}
			if (space.placeAbsolute != null) {
				var at = absoluteStatics(l, built.absolutes, width, block.style.rtl);
				for (k in 0...built.absolutes.length)
					if (k < at.length && at[k].y < end) space.placeAbsolute(built.absolutes[k], ox + at[k].x, oy + at[k].y);
			}
			var r = fragments(l, built, space, frag, ox, oy, constraints, 0, last);
			if (fr == null) {
				c.compact();
				// (a hit test's lines have their glyphs; no floats beside them: no callback kept, nor the layout's
				// space it reaches, which a long document's blocks would each hold till their next layout)
				// (kept with its callbacks where floats are beside it, its own: this state's are the next block's)
				var keep = st.narrowed || st.cleared;
				block.lines = new BlockText(c, keep ? st.kept() : constraints, keep, frag, ox, oy);
			}
			depth--;
			// (broken inside a line: its content to the fragmentainer's end, the rest of the line's overflow)
			var h = r.height - shift;
			if (overflows) h = Math.min(h, fr.size - space.reserve - space.pageTop);
			return h != r.height ? {height: Math.max(0, h), lines: r.lines, baseline: r.baseline - shift} : r;
		} catch (e:haxe.Exception) {
			depth--;
			throw e;
		}
	}

	// (the lines laid out and the floats beside them placed where they put them, then the lines again around them:
	// until they stay)
	function lay(st:Lay, l:InlineLayout, from:Null<InlineBreak>, space:Space, oy:Float) {
		var built = st.built, c = built.content, constraints = st.constraints;
		var skipped = 0;
		if (from != null) {
			var end = from.piece < c.pieces ? c.pieceItem(from.piece) : c.items;
			for (i in 0...end) if (c.kind(i) == Float) skipped++;
		}
		st.floats = skipped == 0 ? built.floats : built.floats.slice(skipped);
		var floats = st.floats, tops = st.tops;
		for (round in 0...(floats.length > 0 && space.placeFloat != null ? 4 : 1)) {
			l.layout(c, constraints, from);
			if (floats.length == 0 || space.placeFloat == null) break;
			var at = floatStatics(l);
			var nextTops = [for (k in 0...at.length) {
				var a = at[k];
				// (when a leading float pushes its line down, it stays at its earlier placement; one after content
				// on its line that was pushed below the line's top goes below the line, as LayoutNG places it)
				a.leading && k < tops.length ? Math.min(tops[k], a.y) : !a.leading && k < st.placedTops.length
					&& st.placedTops[k] > a.y + 0.01 ? Math.max(a.y, a.bottom) : a.y;
			}];
			var same = round > 0 && nextTops.length == tops.length;
			if (same) for (k in 0...nextTops.length) if (nextTops[k] != tops[k]) same = false;
			if (same) break;
			if (round > 0 && space.unplace != null) space.unplace(st.placed);
			tops.resize(0);
			for (t in nextTops)
				tops.push(t);
			st.bottoms.resize(0);
			st.placedTops.resize(0);
			st.placed = 0;
			for (k in 0...floats.length) {
				var b = space.placeFloat(floats[k], oy + (k < tops.length ? tops[k] : 0)) - oy, top = space.floatTop - oy;
				// (one after content on its line pushed down beside the line: below the line at once)
				if (k < at.length && !at[k].leading && top > at[k].y + 0.01 && top < at[k].bottom - 0.01 && space.unplace != null) {
					space.unplace(1);
					tops[k] = at[k].bottom;
					b = space.placeFloat(floats[k], oy + tops[k]) - oy;
					top = space.floatTop - oy;
				}
				st.bottoms.push(b);
				st.placedTops.push(top);
				st.placed++;
			}
		}
	}

	public function intrinsic(block:Box, space:Space):BlockFlow.ContentSizes {
		var bs = block.style.model();
		var bpy = BlockFlow.fixed(bs.padding[0]) + BlockFlow.fixed(bs.padding[2]) + bs.border[0] + bs.border[2];
		var bh = BlockFlow.size(bs.height, space.height, bs.borderBox, bpy);
		var sp = Math.isNaN(bh) ? space : space.child(space.width, bh);
		var built = build(block, sp, 0, Math.NaN, true, true);
		var min = built.content;
		// (atomics are as wide as their min-content in one, their max-content in the other: skip second build when all match)
		var sameAtomics = true;
		for (k in built.atomics) if (k.minContent != k.maxContent) {
			sameAtomics = false;
			break;
		}
		var max = !sameAtomics ? build(block, sp, 0, Math.NaN, true, false).content : min;
		var lo = InlineLayout.minContent(min), hi = InlineLayout.maxContent(max);
		// (floats: as wide as their own, beside the lines at most)
		var c = block.first;
		var floats = 0.0;
		while (c != null) {
			if (c.floating) {
				var m = c.style.model();
				var edges = BlockFlow.fixed(m.margin[1]) + BlockFlow.fixed(m.margin[3]);
				lo = Math.max(lo, c.minContent + edges);
				floats += c.maxContent + edges;
			}
			c = c.next;
		}
		return {min: lo, max: Math.max(lo, hi + floats)};
	}

	// (each leader's text its fill as often as its line's room takes, from
	// one fill's width there: whether one changed)
	static function fill(l:InlineLayout, built:Built):Bool {
		var c = built.content, changed = false;
		for (box in built.leaders) {
			for (k in 0...l.lines) {
				var w = 0.0;
				for (f in l.lineFragmentStart(k)...l.lineFragmentEnd(k))
					if (l.kind(f) == TextRun && (cast c.style(l.item(f)) : BoxInline).box == box) w += l.fragmentWidth(f);
				if (w <= 0) continue;
				var copies = Std.int(box.text.length / box.fill.length);
				var one = w / Math.max(1, copies);
				var n = copies + Std.int(Math.max(0, l.lineAvailable(k) - l.lineWidth(k)) / one);
				var text = [for (_ in 0...n) box.fill].join("");
				if (text != box.text) {
					box.text = text;
					changed = true;
				}
				break;
			}
		}
		return changed;
	}

	static function floatStatics(l:InlineLayout):Array<FloatStatic> {
		var out:Array<FloatStatic> = [];
		for (line in 0...l.lines) {
			var start = l.lineFragmentStart(line), end = l.lineFragmentEnd(line);
			var first = l.content.items;
			for (f in start...end) {
				var item = l.item(f);
				if (item >= 0 && item < first) switch l.kind(f) {
					case TextRun | Atomic: first = item;
					case BoxStart | BoxEnd if (l.content.edged(item)): first = item;
					case _:
				}
			}
			for (f in start...end) if (l.kind(f) == Float) {
				var item = l.item(f);
				out.push({item: item, y: l.y(f), leading: item < first, bottom: l.lineTop(line) + l.lineHeight(line), line: line});
			}
		}
		out.sort((a, b) -> a.item - b.item);
		return out;
	}

	// (absolutely positioned boxes' static places: an inline-level one's
	// where the line has it; one block-level before blockification
	// (originalDisplay) as a block would be: at the content edge where its
	// line starts, or where the next one does when in-flow content comes
	// before it on its line, as LayoutNG has it)
	static function absoluteStatics(l:InlineLayout, boxes:Array<Box>, width:Float, rtl:Bool):Array<{x:Float, y:Float}> {
		if (boxes.length == 0) return NO_STATICS;
		var out = [], k = 0;
		for (line in 0...l.lines)
			for (f in l.lineFragmentStart(line)...l.lineFragmentEnd(line)) {
				if (l.kind(f) != InlineFragment.Abspos) continue;
				var box = k < boxes.length ? boxes[k] : null;
				k++;
				if (box == null || box.style.originalDisplayOuter != helder.engine.ui.box.BoxStyle.BLOCK) {
					out.push({x: l.x(f), y: l.y(f)});
					continue;
				}
				var before = false, c = l.content;
				for (g in l.lineFragmentStart(line)...l.lineFragmentEnd(line)) {
					var item = l.item(g);
					var prior = switch l.kind(g) {
						case TextRun | Atomic: item;
						case BoxStart if (item >= 0 && c.edged(item)): item;
						case BoxEnd if (item >= 0):
							var close = c.match(item);
							close >= 0 && c.edged(close) ? close : -1;
						case _: -1;
					}
					if (prior >= 0 && prior < l.item(f)) {
						before = true;
						break;
					}
				}
				out.push({x: rtl ? width : 0, y: before ? l.lineTop(line) + l.lineHeight(line) : l.lineTop(line)});
			}
		return out;
	}

	// ---- the content

	// (a text whose small caps its face lacks: its runs of letters to show small apart, BoxInline.smallCaps)
	function caps(c:InlineContent, k:Box, st:BoxInline, width:Float, text:String, base:Int, ?style:BoxStyle):Bool {
		var f = st.fontFeatures();
		if (f == null) return false;
		var lower = false, all = false;
		for (x in f) if (x.value != 0) {
			if (x.tag == "smcp") lower = true;
			if (x.tag == "c2sc") all = true;
		}
		if (!lower && !all || (st.fontSynthesis() : Int) & InlineSynthesis.SmallCaps == 0) return false;
		var fonts = c.fonts, face = fonts.set(fonts.idOf(st)).first;
		if (face.gsubLookups("latn", "smcp").length > 0) return false;
		var small = BoxInline.smallCaps(k, width, style), start = 0, was = false;
		for (i in 0...text.length) {
			var ch = text.charAt(i), up = ch.toUpperCase(), low = ch.toLowerCase(), code = text.charCodeAt(i);
			// (a combining mark its letter's: the cluster in one run)
			var mark = code >= 0x300 && code < 0x370 || code >= 0x1AB0 && code < 0x1B00 || code >= 0x1DC0 && code < 0x1E00 || code >= 0x20D0 && code < 0x2100
				|| code >= 0xFE20 && code < 0xFE30;
			var shown = mark ? was : up != low && (all || ch != up);
			if (i > start && shown != was) {
				c.addText(text.substring(start, i), was ? small : st, k, base + start);
				start = i;
			}
			was = shown;
		}
		c.addText(text.substring(start), was ? small : st, k, base + start);
		return true;
	}

	// (a block's first line's ::first-line style: its own, else its parent's where it is its parent's first content,
	// each block between's style under it, Pseudo-Elements 4 §2.5; null: none)
	static function firstLineOf(block:Box):Null<BoxStyle> {
		var chain = lineChain, b = block;
		chain.resize(0);
		while (b != null) {
			var own = b.firstLine;
			if (own != null) {
				var k = chain.length;
				while (--k >= 0) own = under(own, chain[k]);
				return own;
			}
			var p = b.parent;
			if (p == null) return null;
			var f = p.first;
			while (f != null && (f.floating || f.absolute)) f = f.next;
			if (f != b) return null;
			chain.push(b);
			b = p;
		}
		return null;
	}

	// (a box's style under a ::first-line's: its element's rules over that one's inherited values; an anonymous box's
	// that one's own; a pseudo-element's its own, ::first-letter's already the ::first-line's child)
	static function under(s:BoxStyle, b:Box):BoxStyle {
		if (b.pseudo != null) return b.style;
		var el = Std.downcast(b.source, helder.engine.dom.Element);
		return el == null ? s : s.under(el);
	}

	// (the box tree's inline content: atomics laid out first (measure: their min- or max-content as their
	// width), the boxes behind its items in the order they come)
	// (line: the ::first-line style the content before split takes (its text box and offset there; null: all of it))
	function build(block:Box, space:Space, width:Float, pct:Float, measure:Bool, min = false, ?line:BoxStyle, ?split:{box:Null<Box>, offset:Int}):Built {
		// (kept from a build before: text, inline boxes, breaks and atomics whose sizes stay, none of them a
		// percentage of the width; on pages none: a cross-reference's text changes between their passes)
		var kept:Null<Built> = space.exact || line != null ? null : cast block.inlineCache;
		if (kept != null) {
			if (kept.atomics.length == 0) return kept;
			if (!measure) {
				var frags = space.fragments, c = kept.content, ai = kept.atomicItems;
				if (ai != null && ai.length == kept.atomics.length) {
					var ok = true;
					for (j in 0...kept.atomics.length) {
						var k = kept.atomics[j];
						var f = flow.child(k, space.child(width, pct));
						var w = frags.width(f), h = frags.height(f);
						var base = k.kind != InlineReplaced && !(k.kind == InlineBlock && k.style.scrollContainer) ? frags.baseline(f) : Math.NaN;
						var item = ai[j];
						var cb = c.atomicBaseline(item);
						if (w != c.atomicWidth(item) || h != c.atomicHeight(item) || !(base == cb || Math.isNaN(base) && Math.isNaN(cb))) {
							ok = false;
							break;
						}
						kept.laid[j] = f;
					}
					if (ok) return kept;
				}
			}
		}
		var frags = space.fragments;
		var relative = widthRelative(block, true);
		var style = BoxInline.of(block, width), startsBlock = true;
		// (a later anonymous block's lines continue its parent's formatted lines for text-indent)
		var parent = block.parent;
		if (block.anonymous && parent != null && parent.style.inner != BoxStyle.FLEX && parent.style.inner != BoxStyle.GRID && style.textIndent() != 0) {
			var first = parent.first;
			while (first != block && (first.floating || first.absolute)) first = first.next;
			startsBlock = first == block;
		}
		var c = new InlineContent(style, space.fonts.inlines, startsBlock);
		var out = new Built(c);
		// (the lists shared empty until one is given a box: most blocks hold text alone)
		inline function put(a:Array<Box>, k:Box):Array<Box> {
			if (a == NO_BOXES) return [k];
			a.push(k);
			return a;
		}
		// (on the first line: each box's style under the ::first-line's, until the split)
		var first = line != null, lineStyles:Null<haxe.ds.ObjectMap<Box, BoxStyle>> = null;
		function lineStyle(b:Box):BoxStyle {
			if (b == block || b.parent == null) return line;
			var m = lineStyles ??= new haxe.ds.ObjectMap();
			var s = m.get(b);
			if (s == null) m.set(b, s = under(lineStyle(b.parent), b));
			return s;
		}
		function text(k:Box, t:String, st:BoxInline, base:Int, ?style:BoxStyle)
			if (!caps(c, k, st, width, t, base, style)) c.addText(t, st, k, base);
		function walk(b:Box) {
			var k = b.first;
			while (k != null) {
				switch k.kind {
					case Text:
						// (a leader: one fill, unless the lines just filled it)
						if (k.flags & Box.LEADER != 0) {
							if (!filling) k.text = k.fill;
							out.leaders = put(out.leaders, k);
						}
						var st = BoxInline.of(k, width);
						if (first) {
							var ls = lineStyle(k.parent), fs = BoxInline.styled(k, width, ls);
							if (split != null && split.box == k) {
								var at = split.offset < 0 ? 0 : split.offset > k.text.length ? k.text.length : split.offset;
								if (at > 0) text(k, k.text.substring(0, at), fs, 0, ls);
								first = false;
								if (at < k.text.length) text(k, k.text.substring(at), st, at);
							} else text(k, k.text, fs, 0, ls);
						} else text(k, k.text, st, 0);
					case Inline if (k.flags & Box.OUTSIDE != 0):
						out.markers = put(out.markers, k);
					case Inline:
						if (widthRelative(k, false)) relative = true;
						out.opened = put(out.opened, k);
						if (first && split != null && split.box == k) first = false;
						var style = first ? BoxInline.styled(k, width, lineStyle(k)) : !space.exact && k.markerPseudo() ? BoxInline.insideMarker(k, width,
							space.fonts.inlines) : BoxInline.of(k, width);
						c.openBox(style, k);
						walk(k);
						c.closeBox(k);
					case Break:
						if (first && split != null && split.box == k) first = false;
						c.addBreak(k, first ? BoxInline.styled(k, width, lineStyle(k.parent)) : BoxInline.of(k, width));
					case _ if (k.floating):
						if (measure) {
							if (k.context != null) k.context.intrinsic(k, space) else flow.intrinsic(k, space);
						}
						out.floats = put(out.floats, k);
						c.addFloat(k);
					case _ if (k.absolute):
						out.absolutes = put(out.absolutes, k);
						c.addAbspos(k);
					case _:
						if (widthRelative(k, false)) relative = true;
						if (first && split != null && split.box == k) first = false;
						var w = 0.0, h = 0.0, base = Math.NaN, f = -1;
						if (measure) {
							if (k.context != null) k.context.intrinsic(k, space) else flow.intrinsic(k, space);
							w = min ? k.minContent : k.maxContent;
						} else {
							f = flow.child(k, space.child(width, pct));
							w = frags.width(f);
							h = frags.height(f);
							if (k.kind != InlineReplaced && !(k.kind == InlineBlock && k.style.scrollContainer))
								base = frags.baseline(f);
						}
						out.atomics = put(out.atomics, k);
						if (out.laid == NO_FRAGMENTS) out.laid = [f] else out.laid.push(f);
						// (its border box, its baseline from its top: NaN its bottom margin edge; its margins its style's)
						c.addAtomic(w, h, base, BoxInline.of(k, width), k);
				}
				k = k.next;
			}
		}
		walk(block);
		c.finish();
		// (the piece the ::first-line's content ends at, where the rest starts)
		var u = split == null || split.box == null ? -1 : c.unitOf(split.box, split.offset);
		if (u >= 0) for (p in 0...c.pieces) if (c.pieceStart(p) >= u) {
			out.lineEnd = p;
			break;
		}
		// (each text item's box: its source)
		out.texts = new haxe.ds.Vector(c.items);
		for (i in 0...c.items) if (c.kind(i) == Text) out.texts[i] = c.source(i);
		// (what a later layout and the sizes' questions take again: the same at any width; a live
		// document's changes let it go, DocumentView.stale)
		// (absolutely positioned boxes too: their static places are worked out from the lines each layout;
		// atomics too when not measuring: reused while their laid-out sizes stay the same)
		if (!space.exact && !relative && line == null && out.floats.length == 0 && out.leaders.length == 0 && (out.atomics.length == 0 || !measure)) {
			// (a block each keeps one: the empty lists shared, the content cut to size)
			out.floats = out.leaders = NO_BOXES;
			if (out.atomics.length == 0) {
				out.atomics = NO_BOXES;
				out.laid = NO_FRAGMENTS;
			} else {
				var ai:Array<Int> = [];
				for (i in 0...c.items) if (c.kind(i) == Atomic) ai.push(i);
				out.atomicItems = ai;
			}
			if (out.absolutes.length == 0) out.absolutes = NO_BOXES;
			if (out.opened.length == 0) out.opened = NO_BOXES;
			if (out.markers.length == 0) out.markers = NO_BOXES;
			c.compact();
			block.inlineCache = out;
		}
		return out;
	}

	// (whether its inline edges or text-indent take a percentage of the width)
	static function widthRelative(b:Box, block:Bool):Bool {
		if (block) return Lens.relative(b.style.textIndent);
		var m = b.style.model();
		for (k in 0...4) if (Lens.relative(m.margin[k]) || Lens.relative(m.padding[k])) return true;
		return false;
	}

	// ---- fragments

	// (lines from...to: a fragmentainer's part of them)
	// (the first line's ::first-line box where it paints a background: its font's content area at the line's
	// baseline, across the line's content, a box of that style)
	function firstLineBox(space:Space, l:InlineLayout, k:Int, line:Int, root:Box) {
		var style = firstLineOf(root);
		if (style == null || style.backgroundColor >>> 24 == 0 && style.background == null) return;
		var x0 = Math.POSITIVE_INFINITY, x1 = Math.NEGATIVE_INFINITY;
		for (f in l.lineFragmentStart(k)...l.lineFragmentEnd(k)) {
			if (l.x(f) < x0) x0 = l.x(f);
			if (l.x(f) + l.fragmentWidth(f) > x1) x1 = l.x(f) + l.fragmentWidth(f);
		}
		if (x1 <= x0) return;
		var fonts = space.fonts.inlines, id = fonts.idOf(BoxInline.styled(root, 0, style));
		var ascent = fonts.ascent(id), descent = fonts.descent(id);
		var box = new Box(Inline, style), frags = space.fragments, span = frags.add(Fragments.SPAN, box, x1 - x0, ascent + descent);
		frags.adopt(line, span, x0, l.lineBaseline(k) - ascent);
	}

	function fragments(l:InlineLayout, built:Built, space:Space, frag:Int, ox:Float, oy:Float, constraints:InlineConstraints, from:Int,
			to:Int):{height:Float, lines:Int, baseline:Float} {
		var frags = space.fragments, c = built.content, glyphs = l.glyphs;
		// (an item's box: an inline box's by its Open item, an atomic's by order, text's by its DOM text)
		// (its place among the opened boxes or the atomics, by item; -1: neither)
		var slot = built.slots();
		inline function openBox(i:Int):Null<Box>
			return slot[i] >= 0 && slot[i] < built.opened.length ? built.opened[slot[i]] : null;
		inline function atomicFrag(i:Int):Int
			return slot[i] >= 0 && slot[i] < built.laid.length ? built.laid[slot[i]] : -1;
		function textBox(i:Int):Box {
			// (an ellipsis, of no item: the block's, in its style, CSS Overflow 3 §5.1)
			if (i < 0) return (cast c.root : BoxInline).box;
			var b = i < built.texts.length ? built.texts[i] : null;
			return b != null ? b : (cast c.style(i) : BoxInline).box;
		}
		var root = (cast c.root : BoxInline).box, rtl = root.style.rtl;
		var startAligned = false;
		if (built.leaders.length > 0) {
			var align = root.style.rare.textAlign;
			startAligned = align == "" || align == "start" || align == "justify" || align == (rtl ? "right" : "left");
		}
		var lines = 0, baseline = Math.NaN;
		var needsMarker = from == 0 && l.from == null && built.markers.length > 0;
		for (k in from...to) {
			var top = l.lineTop(k), h = l.lineHeight(k);
			// (a leader's line: the leader takes what the line leaves, its copies whole from the end, so
			// what follows it is at the line's end, GCPM 3 §1.1, as WeasyPrint's: the room before them)
			var gap = 0.0, lx = 0.0, lr = 0.0;
			if (built.leaders.length > 0 && startAligned)
				for (f in l.lineFragmentStart(k)...l.lineFragmentEnd(k))
					if (l.kind(f) == TextRun && textBox(l.item(f)).flags & Box.LEADER != 0) {
						gap = Math.max(0, l.lineAvailable(k) - l.lineWidth(k));
						lx = l.x(f);
						lr = lx + l.fragmentWidth(f);
						break;
					}
			// (a span around the leader, from before it: as much wider)
			inline function around(f:Int):Bool {
				var x = l.x(f), w = l.fragmentWidth(f);
				return gap > 0 && l.kind(f) == BoxSpan && (rtl ? x + w > lr + 1e-6 && x <= lx + 1e-6 : x < lx - 1e-6 && x + w >= lr - 1e-6);
			}
			inline function fx(f:Int):Float {
				var x = l.x(f), w = l.fragmentWidth(f);
				return gap == 0 ? x : rtl ? (x + w <= lr + 1e-6 || around(f) ? x - gap : x) : (x >= lx - 1e-6 ? x + gap : x);
			}
			var line = frags.add(Fragments.LINE, (cast c.root : BoxInline).box, l.lineAvailable(k), h);
			frags.adopt(frag, line, ox, oy + top);
			frags.setBaseline(line, l.lineBaseline(k));
			// (a line of zero height that holds content, text at font-size 0, is a line still: its block not empty)
			if (h > 0 || !l.lineEmpty(k)) {
				lines++;
				baseline = top + l.lineBaseline(k);
			}
			// (a ::first-line's background: an inline box of its font around the line's content, under it, Pseudo-Elements 4
			// §2.5)
			if (k == 0 && l.from == null && l.lineFragmentEnd(k) > l.lineFragmentStart(k)) firstLineBox(space, l, k, line, root);
			// (its marker first, the item's first child)
			if (needsMarker && !l.lineEmpty(k)) {
				markers(space, built.markers, line, l.lineBaseline(k), 0, rtl, constraints.width);
				needsMarker = false;
			}
			// (spans made first, outer ones before inner: the boxes' parts on this line, by their Open item;
			// then everything adopted in the line's order, a span where its first part on the line is, before
			// what it holds: the tree's order in a line of one direction, as paint and a PDF's text follow it;
			// a run of the other direction kept as shown, PdfWriter's ActualText giving its logical order)
			var start = l.lineFragmentStart(k), end = l.lineFragmentEnd(k);
			// (a line of text and atomics alone, no inline box's span on it: each in the line's order, into it)
			var spans = false;
			for (f in start...end) if (l.kind(f) == BoxSpan) spans = true;
			if (!spans) {
				for (f in start...end) switch l.kind(f) {
					case TextRun | Hyphen | Ellipsis:
						var item = l.item(f);
						text(space, l, f, textBox(item), c, line, fx(f), l.y(f) - top);
					case Atomic:
						var item = l.item(f), af = atomicFrag(item);
						if (af < 0) continue;
						var off = BlockFlow.offset(built.atomics[slot[item]], l.lineAvailable(k), Math.NaN);
						frags.adopt(line, af, fx(f) + off.x, l.y(f) - top + off.y);
					case _:
				}
				continue;
			}
			// (per item, stamped by the line: an Open's span and its place; a box's first fragment on the line)
			var stamp = ++lineStamp;
			if (spanStamp.length < c.items) {
				spanStamp.resize(c.items);
				spanOf.resize(c.items);
				spanX.resize(c.items);
				spanY.resize(c.items);
				firstStamp.resize(c.items);
				firstOf.resize(c.items);
				for (i in 0...c.items) spanStamp[i] = firstStamp[i] = 0;
			}
			inline function hasSpan(open:Int):Bool
				return spanStamp[open] == stamp;
			// (each fragment's adoption: its parent, the child (-1: a text run's, made then), its place)
			var n = end - start;
			if (aParent.length < n) {
				aParent.resize(n);
				aChild.resize(n);
				aX.resize(n);
				aY.resize(n);
			}
			for (k in 0...n) aParent[k] = -2;
			// (the spans outermost first: by depth, in place, few)
			var order = spansOrder;
			order.resize(0);
			for (f in start...end) if (l.kind(f) == BoxSpan) {
				var d = c.depth(l.item(f)), j = order.length;
				order.push(f);
				while (j > 0 && c.depth(l.item(order[j - 1])) > d) {
					order[j] = order[j - 1];
					j--;
				}
				order[j] = f;
			}
			for (f in order) {
				var open = l.item(f);
				var box = openBox(open);
				if (box == null) continue;
				var p = c.parent(open);
				while (p >= 0 && !hasSpan(p)) p = c.parent(p);
				var px = p >= 0 ? spanX[p] : 0.0, py = p >= 0 ? spanY[p] : top, pf = p >= 0 ? spanOf[p] : line;
				var sf = frags.add(Fragments.SPAN, box, l.fragmentWidth(f) + (around(f) ? gap : 0), l.fragmentHeight(f));
				var starts = false, ends = false;
				for (g in start...end) if (l.item(g) == open) switch l.kind(g) {
					case BoxStart: starts = true;
					case BoxEnd: ends = true;
					case _:
				}
				// (its edges on this line: where it starts and ends, and not where the box tree split it around a block)
				starts = starts && box.flags & Box.NO_START == 0;
				ends = ends && box.flags & Box.NO_END == 0;
				frags.setRange(sf, starts ? 0 : Box.NO_START, ends ? 0 : Box.NO_END);
				frags.setBaseline(sf, l.ascent(f));
				var off = BlockFlow.offset(box, l.lineAvailable(k), Math.NaN);
				var a = f - start;
				aParent[a] = pf;
				aChild[a] = sf;
				aX[a] = fx(f) - px + off.x;
				aY[a] = l.y(f) - py + off.y;
				spanStamp[open] = stamp;
				spanOf[open] = sf;
				spanX[open] = fx(f);
				spanY[open] = l.y(f);
			}
			// (an item's nearest box with a span on the line: its fragment and place, or the line's)
			inline function parentOf(item:Int):Int {
				var open = boxOf(c, item);
				while (open >= 0 && open < c.items && !hasSpan(open)) open = c.parent(open);
				return open >= c.items ? -1 : open;
			}
			for (f in start...end) switch l.kind(f) {
				case TextRun | Hyphen | Ellipsis:
					var o = parentOf(l.item(f)), a = f - start;
					aParent[a] = o >= 0 ? spanOf[o] : line;
					aChild[a] = -1;
					aX[a] = fx(f) - (o >= 0 ? spanX[o] : 0.0);
					aY[a] = l.y(f) - (o >= 0 ? spanY[o] : top);
				case Atomic:
					var item = l.item(f);
					var af = atomicFrag(item);
					if (af < 0) continue;
					var o = parentOf(item), a = f - start;
					var off = BlockFlow.offset(built.atomics[slot[item]], l.lineAvailable(k), Math.NaN);
					aParent[a] = o >= 0 ? spanOf[o] : line;
					aChild[a] = af;
					aX[a] = fx(f) - (o >= 0 ? spanX[o] : 0.0) + off.x;
					aY[a] = l.y(f) - (o >= 0 ? spanY[o] : top) + off.y;
				case _:
			}
			for (f in start...end) if (l.kind(f) != BoxSpan) {
				var open = boxOf(c, l.item(f));
				while (open >= 0 && open < c.items) {
					if (firstStamp[open] != stamp || firstOf[open] > f) {
						firstStamp[open] = stamp;
						firstOf[open] = f;
					}
					open = c.parent(open);
				}
			}
			inline function key(f:Int):Int {
				var i = l.item(f);
				return l.kind(f) == BoxSpan && firstStamp[i] == stamp ? firstOf[i] : f;
			}
			inline function rank(f:Int):Int
				return l.kind(f) == BoxSpan ? c.depth(l.item(f)) : 1 << 20;
			// (in place, few: by key, rank, then order)
			var all = adoptOrder;
			all.resize(0);
			for (f in start...end) if (aParent[f - start] != -2) {
				var j = all.length;
				all.push(f);
				while (j > 0) {
					var g = all[j - 1];
					if (key(g) < key(f) || key(g) == key(f) && (rank(g) < rank(f) || rank(g) == rank(f) && g < f)) break;
					all[j] = g;
					j--;
				}
				all[j] = f;
			}
			for (f in all) {
				var a = f - start;
				if (aChild[a] >= 0) frags.adopt(aParent[a], aChild[a], aX[a], aY[a]);
				else text(space, l, f, textBox(l.item(f)), c, aParent[a], aX[a], aY[a]);
			}
		}
		// (a list item with nothing else: a line for its marker, as tall as the marker's)
		if (needsMarker && to == l.lines) {
			var line = frags.add(Fragments.LINE, (cast c.root : BoxInline).box, 0, 0);
			frags.adopt(frag, line, ox, oy);
			var room = l.lines > 0 || constraints.lineWidth == null ? null : constraints.lineWidth(0, 1);
			var shift = room == null ? 0.0 : rtl ? room.offset + room.width - constraints.width : room.offset;
			var h = markers(space, built.markers, line, -1, shift, rtl, constraints.width);
			frags.resize(line, 0, h.height);
			frags.setBaseline(line, h.baseline);
			return {height: h.height, lines: 1, baseline: h.baseline};
		}
		return {height: to < l.lines ? l.lineTop(to) : l.height, lines: lines, baseline: baseline};
	}

	// (a text fragment: its content area, its glyph runs, one a face)
	function text(space:Space, l:InlineLayout, f:Int, box:Box, c:InlineContent, parent:Int, x:Float, y:Float) {
		var frags = space.fragments, glyphs = l.glyphs;
		var r = l.glyphRun(f);
		var ascent = l.ascent(f), descent = l.descent(f);
		var t0 = l.textStart(f), t1 = l.textEnd(f);
		var from = t0 < t1 ? c.sourceOffset(t0) : 0, to = t0 < t1 ? c.sourceOffset(t1 - 1) + 1 : from;
		if (r < 0) return;
		var fonts = glyphs.runFonts(r);
		// (plain text: its run made when first asked for, from the content, nothing placed now)
		var lazy = l.kind(f) == TextRun && l.plain(f);
		if (lazy && !check) {
			var tf = frags.add(Fragments.TEXT, box, l.fragmentWidth(f), ascent + descent);
			frags.setRange(tf, from, to);
			frags.setBaseline(tf, ascent);
			frags.later(tf, c, l.item(f), t0, t1, fonts, space.fonts);
			frags.adopt(parent, tf, x, y);
			return;
		}
		var made = lazy ? LazyText.make(c, l.item(f), t0, t1, fonts, box, space.fonts) : null, madeAt = 0;
		var g0 = glyphs.runStart(r), n = glyphs.runCount(r);
		var run:Null<ShapedRun> = null, runX = 0.0;
		function flush(endX:Float) {
			if (run == null || run.count == 0) return;
			// (the content's whole text, each glyph's characters in it: a line's runs
			// one text to a painter that keeps text, a PDF's ActualText then giving a
			// run of the other direction in logical order)
			run.text = c.text;
			if (made != null) {
				checked++;
				for (i in 0...run.count) {
					var k = madeAt + i;
					if (k >= made.count || made.id(k) != run.id(i) || Math.abs(made.x(k) - (runX + run.x(i))) > 1e-6 || made.y(k) != run.y(i) || made.start(k) != run.start(i) || made.end(k) != run.end(i)) {
						#if sys if (differed++ < 20) Sys.println('BlockLines: a lazy run differs at glyph $i: ${k < made.count ? made.id(k) + " " + made.x(k) + " " + made.start(k) + "-" + made.end(k) : "none"} against ${run.id(i)} ${runX + run.x(i)} ${run.start(i)}-${run.end(i)} in "${c.text.substring(t0, t1)}"'); #end
						break;
					}
				}
				madeAt += run.count;
			}
			var tf = frags.add(Fragments.TEXT, box, endX - runX, ascent + descent);
			frags.setRange(tf, from, to);
			frags.setBaseline(tf, ascent);
			frags.setRun(tf, frags.runs.length);
			frags.runs.push(run);
			frags.adopt(parent, tf, x + runX, y);
			run = null;
		}
		// (each glyph's characters: its cluster up to the next one above it, the
		// fragment's end after the last; a ligature's several, a pair's both units;
		// clusters in order, as left to right text has them, at a pass from the end)
		var ordered = true;
		for (g in g0 + 1...g0 + n) if (glyphs.cluster(g) < glyphs.cluster(g - 1)) ordered = false;
		var next:Null<Map<Int, Int>> = null, ends = this.ends;
		if (ordered) {
			if (ends.length < n) ends.resize(n);
			var e = t1, k = n;
			while (--k >= 0) {
				var cl = glyphs.cluster(g0 + k);
				ends[k] = e;
				// (the next one above: past the glyphs of the same cluster)
				if (k == 0 || glyphs.cluster(g0 + k - 1) != cl) e = cl;
			}
		} else {
			var bounds = [for (g in g0...g0 + n) glyphs.cluster(g)];
			bounds.sort((a, b) -> a - b);
			next = new Map<Int, Int>();
			var e = t1, k = bounds.length;
			while (--k >= 0) {
				if (!next.exists(bounds[k])) next.set(bounds[k], e);
				e = bounds[k];
			}
		}
		for (g in g0...g0 + n) {
			var face = glyphs.face(g);
			if (run == null || run.face != face) {
				flush(glyphs.x(g));
				run = new ShapedRun(face, fonts.sizeOf(face));
				// (its columns their size at once: grown a glyph at a time, each push copies)
				var left = g0 + n - g;
				run.reserve(left);
				// (per face: a fallback found at the weight or style asked for is not synthesized again)
				run.skew = fonts.oblique && (face == fonts.primary || !face.italic) ? 0.25 : 0;
				run.bold = fonts.bold && (face == fonts.primary || face.weight < 600) ? embolden(fonts.sizeOf(face)) : 0;
				if (face.hasColor) run.palette = space.fonts.palette(face, box.style);
				runX = glyphs.x(g);
			}
			var cl = glyphs.cluster(g), unit = cl < t0 ? t0 : cl, end:Int = next == null ? ends[g - g0] : next.get(cl);
			run.push(glyphs.id(g), glyphs.x(g) - runX, glyphs.y(g), unit, end > unit ? end : unit + 1);
		}
		flush(n > 0 ? Math.max(l.fragmentWidth(f), glyphs.x(g0 + n - 1) + glyphs.advance(g0 + n - 1)) : l.fragmentWidth(f));
		#if sys if (made != null && madeAt != made.count && differed++ < 20) Sys.println('BlockLines: a lazy run has ${made.count} glyphs against $madeAt in "${c.text.substring(t0, t1)}"'); #end
	}

	// (a test's, HELDER_CHECK_TEXT: each lazy run made at once and compared with the line's glyphs, glyph for
	// glyph; those compared and those that differed)
	@:noCompletion public static var check = #if sys Sys.getEnv("HELDER_CHECK_TEXT") != null #else false #end;
	@:noCompletion public static var checked = 0;
	@:noCompletion public static var differed = 0;

	// (outside markers: on the first line's baseline, at the block edge even when floats narrow the line)
	// (baseline -1: the line is the marker's own; its height and baseline given back)
	function markers(space:Space, list:Array<Box>, line:Int, baseline:Float, shift:Float, rtl:Bool, avail:Float):{height:Float, baseline:Float} {
		var frags = space.fragments;
		var host = frags.parent(line), item = frags.box(host);
		var itemMarker = item.pseudo == null ? "marker" : item.pseudo + "::marker";
		var own = baseline < 0, height = 0.0;
		for (mk in list) {
			// (text alone: its content kept for the layouts after, as a block's inline content is)
			var kept:Null<InlineContent> = space.exact ? null : cast mk.inlineCache;
			var mc = kept ?? new InlineContent(BoxInline.of(mk, avail), space.fonts.inlines);
			var t = kept != null ? null : mk.first, laid = [];
			while (t != null) {
				if (t.kind == Text) mc.addText(t.text, BoxInline.of(t, avail), t);
				// (list-style-image's image: laid out as a line's atomic is)
				else if (t.kind == InlineReplaced) {
					var f = flow.child(t, space.child(avail, avail));
					laid.push(f);
					mc.addAtomic(frags.width(f), frags.height(f), Math.NaN, BoxInline.of(t, avail), t);
				}
				t = t.next;
			}
			if (kept == null) {
				mc.finish();
				if (laid.length == 0 && !space.exact) {
					mc.compact();
					mk.inlineCache = mc;
				}
			}
			mc.ensureShaped();
			// (its width with its trailing space, which a line's end would hang: "1. ", "\u2022 "; laid out
			// in just that, its item's text-align then moving nothing)
			var w = 0.0;
			for (p in 0...mc.pieces) w += mc.pieceWidth(p);
			var mcons = new InlineConstraints(w);
			mcons.exactMetrics = space.exact;
			mcons.quirks = space.quirks;
			mcons.lazyText = true;
			var ml = markerLayout.layout(mc, mcons);
			if (ml.lines == 0) continue;
			var mb = ml.lineBaseline(0);
			if (own) {
				baseline = Math.max(baseline, mb);
				height = Math.max(height, ml.lineHeight(0));
			}
			// (an image's: 7 before the line, as Chromium's marker padding; a text's own space does that)
			var gap = laid.length > 0 ? 7 : 0;
			var start = rtl ? avail : 0.0;
			// (a marker in its item's own formatting context sits outside its border box)
			if (item.style.listItem && mk.source == item.source && mk.pseudo == itemMarker)
				start = (rtl ? frags.width(host) : 0) - frags.x(line);
			else if (!Math.isNaN(space.outsideMarkerOffset))
				start = (rtl ? frags.width(host) : 0) + space.outsideMarkerOffset - frags.x(line);
			var x = rtl ? start + gap : start - w - gap;
			var shape = !space.exact && mk.markerSymbol() != null;
			// (a painted bullet's bounds: its shape and the gap before the item)
			if (shape) {
				var fonts = space.fonts.inlines;
				var offset = Std.int(fonts.ascent(fonts.idOf(BoxInline.of(mk, avail))) * 2 / 3);
				w = Std.int((offset + 1) / 2) + 2;
				x = rtl ? start + offset + 8 - w : start - offset - 8;
			}
			var span = frags.add(Fragments.SPAN, mk, w, ml.lineHeight(0));
			frags.adopt(line, span, shift + x, own ? 0 : baseline - mb);
			frags.setBaseline(span, mb);
			var atomic = 0;
			for (f in ml.lineFragmentStart(0)...ml.lineFragmentEnd(0)) switch ml.kind(f) {
				case TextRun: text(space, ml, f, mk.first ?? mk, mc, span, shape ? 0 : ml.x(f), ml.y(f));
				case Atomic if (atomic < laid.length): frags.adopt(span, laid[atomic++], ml.x(f), ml.y(f));
				case _:
			}
			var glyph = frags.first(span);
			if (shape && glyph >= 0 && frags.next(glyph) < 0) frags.resize(glyph, w, frags.height(glyph));
		}
		return {height: height, baseline: baseline};
	}

	// (an item's box; -1 for a line's own fragments, an ellipsis' or a hyphen's, whose item may be none)
	static inline function boxOf(c:InlineContent, item:Int):Int
		return item >= 0 && item < c.items ? c.box(item) : -1;

	// (synthesized bold's stroke, as Skia's: 1/24 of the size at 9px to 1/32 at 36px)
	@:allow(helder.engine.ui.flow) static function embolden(size:Float):Float {
		var t = size <= 9 ? 0 : size >= 36 ? 1 : (size - 9) / 27;
		return size * (1 / 24 + (1 / 32 - 1 / 24) * t);
	}
}

private class Built {
	public final content:InlineContent;
	public var opened:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	public var atomics:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	public var atomicItems:Null<Array<Int>> = null;
	public var laid:Array<Int> = @:privateAccess BlockLines.NO_FRAGMENTS;
	public var floats:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	public var absolutes:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	public var markers:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	public var leaders:Array<Box> = @:privateAccess BlockLines.NO_BOXES;
	// (each item's text run: null for the items not text, and generated text's)
	public var texts = NO_TEXTS;
	// (the piece a ::first-line's content ends at: -1 none)
	public var lineEnd = -1;

	static final NO_TEXTS = new haxe.ds.Vector<Null<Box>>(0);
	var slotted:Null<haxe.ds.Vector<Int>> = null;

	public function new(content:InlineContent)
		this.content = content;

	// (each item's place among the opened boxes or the atomics; -1: neither): made once
	public function slots():haxe.ds.Vector<Int> {
		if (slotted != null) return slotted;
		var c = content, out = new haxe.ds.Vector<Int>(c.items), open = 0, atomic = 0;
		for (i in 0...c.items) out[i] = switch c.kind(i) {
			case Open: open++;
			case Atomic: atomic++;
			case _: -1;
		}
		return slotted = out;
	}
}

// A block's lines' layout state, BlockLines.layout's at a depth, reused block
// after block: the floats placed beside its lines, and its constraints with
// their callbacks bound once (the room the floats leave a line, their next
// edge, clearance), which read where the block is and note what they met.
private class Lay {
	public final constraints = new InlineConstraints(0);
	public var built:Null<Built> = null;
	public var floats:Array<Box> = [];
	public final tops:Array<Float> = [];
	public final bottoms:Array<Float> = [];
	public final placedTops:Array<Float> = [];
	public var placed = 0;
	// (lines beside floats, or below them after a clearance)
	public var narrowed = false;
	public var cleared = false;
	var lineWidth:Null<(y:Float, h:Float) -> Null<{offset:Float, width:Float, next:Float}>> = null;
	var clearance:Null<(side:String, before:Float) -> Float> = null;
	var pin:Null<() -> {lineWidth:Null<(y:Float, h:Float) -> Null<{offset:Float, width:Float, next:Float}>>, clearance:Null<(side:String, before:Float) -> Float>}> = null;
	var ox = 0.0;
	var oy = 0.0;
	var width = 0.0;
	var nextFloatEdge = Math.POSITIVE_INFINITY;
	final room:(y:Float, h:Float) -> {offset:Float, width:Float};
	final edge:(y:Float) -> Float;
	final clear:(side:String, before:Float) -> Float;

	public function new() {
		room = roomAt;
		edge = edgeAt;
		clear = clearAt;
	}

	// (a block's: its space's functions, where its lines' origin is in it, their width)
	public function begin(lineWidth, clearance, pin, ox:Float, oy:Float, width:Float) {
		this.lineWidth = lineWidth;
		this.clearance = clearance;
		this.pin = pin;
		this.ox = ox;
		this.oy = oy;
		this.width = width;
		narrowed = cleared = false;
		nextFloatEdge = Math.POSITIVE_INFINITY;
		placed = 0;
		tops.resize(0);
		bottoms.resize(0);
		placedTops.resize(0);
		floats = @:privateAccess BlockLines.NO_BOXES;
		var c = constraints;
		c.width = width;
		c.direction = -1;
		c.firstLineEnd = -1;
		c.lineWidth = lineWidth == null ? null : room;
		c.floatEdge = lineWidth == null ? null : edge;
		c.clearance = clearance == null ? null : clear;
	}

	function roomAt(y:Float, h:Float):{offset:Float, width:Float} {
		var lw = lineWidth(oy + y, h);
		nextFloatEdge = lw == null ? Math.POSITIVE_INFINITY : lw.next - oy;
		if (lw != null) narrowed = true;
		return lw == null ? {offset: 0.0, width: width} : {offset: lw.offset - ox, width: lw.width};
	}

	function edgeAt(_:Float):Float
		return nextFloatEdge;

	function clearAt(side:String, before:Float):Float {
		var below = clearance(side, oy + before) - oy;
		if (below > before) cleared = true;
		return below;
	}

	// constraints of their own for lines kept to be laid out again (hit testing, beside floats): callbacks on this
	// block's functions and place, not this state's, the next block's
	public function kept():InlineConstraints {
		// (a state of their own, on the space's functions, pinned where they are a reused state's)
		var own = pin != null ? pin() : null, k = new Lay();
		k.begin(!narrowed ? null : own != null ? own.lineWidth : lineWidth, own != null ? own.clearance : clearance, null, ox, oy, width);
		var c = k.constraints, from = constraints;
		c.direction = from.direction;
		c.firstLineEnd = from.firstLineEnd;
		c.exactMetrics = from.exactMetrics;
		c.quirks = from.quirks;
		c.clamp = from.clamp;
		return c;
	}
}

@:structInit
private class FloatStatic {
	public var item:Int;
	public var y:Float;
	public var leading:Bool;
	public var bottom:Float;
	public var line:Int;
}
