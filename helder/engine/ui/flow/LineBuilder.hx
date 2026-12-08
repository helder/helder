package helder.engine.ui.flow;

import haxe.ds.Vector;
import helder.engine.ui.flow.InlineContent;
import helder.engine.ui.flow.InlineLayout;
import helder.engine.ui.flow.InlineValues;

// Lines of an InlineContent, LayoutNG's line breaker and inline layout
// algorithm in one: each line's pieces taken greedily up to the last
// opportunity where they fit (spaces that hang at its end left out:
// collapsible ones removed, pre-wrap's hanging; a soft hyphen's break with
// its hyphen in), a run that fits nowhere cut where overflow-wrap lets it
// (between clusters) or left overflowing; then its line box (CSS 2.1
// §10.8): the root's strut and every inline box and atomic on it, each at
// its baseline shifted by vertical-align from its parent's, top and bottom
// aligned subtrees placed last; its fragments placed and its text runs'
// glyphs copied into the layout's InlineGlyphs. Floats narrow a line
// through the constraints' lineWidth: asked at the strut's height, asked
// again at the line's own when it is taller and the line built again
// where that is narrower.
@:allow(helder.engine.ui.flow.InlineLayout)
class LineBuilder {
	// a line's flags
	public static inline var FORCED = 1;
	public static inline var HYPHENATED = 2;
	// (an overflow-wrap cut ends it: where floats are, a line moves down before it cuts)
	public static inline var CUT = 4;
	static inline var FILLED = 8;
	static inline var EPSILON = 1e-4;
	// (a piece on the line being built: removed, hanging)
	static inline var REMOVED = 1;
	static inline var HANG = 2;

	var c:InlineContent;
	var out:InlineLayout;
	var dir = 0;
	// (the fonts' metrics and leading unrounded: InlineConstraints.exactMetrics)
	var exact = false;
	var quirks = false;
	// (this layout's plain text left without its glyphs: InlineConstraints.lazyText, no ellipsis to cut it)
	var lazy = false;
	// (the break found: the piece and unit the next line starts at, its flags, the width used)
	var endP = 0;
	var endU = 0;
	var endFlags = 0;
	var endUsed = 0.0;
	// (min-content: overflow-wrap: break-word's cuts not taken)
	var minimum = false;
	// (the line being built is line-clamp's last, more after it)
	var clamped = false;

	function new() {}

	inline function startOf(p:Int):Int
		return p < c.pieces ? c.pieceStart(p) : c.text.length;

	// --- the lines ---

	function layout(out:InlineLayout, content:InlineContent, cons:InlineConstraints, ?from:InlineBreak) {
		this.out = out;
		c = content;
		minimum = false;
		out.lines = 0;
		out.fragments = 0;
		out.glyphs.clear();
		out.height = 0;
		out.width = 0;
		var root = c.root;
		dir = cons.direction < 0 ? c.direction : cons.direction;
		exact = cons.exactMetrics;
		quirks = cons.quirks;
		var clamp = cons.clamp > 0 ? cons.clamp : root.lineClamp();
		lazy = cons.lazyText && root.textOverflow() != Ellipsis && clamp <= 0;
		stop = from == null ? cons.firstLineEnd : -1;
		var indent = root.textIndent(), eachLine = root.textIndentEachLine(), hanging = root.textIndentHanging();
		var strut = strutHeight();
		clamped = false;
		var p = 0, u = startOf(0), y = 0.0, first = c.startsBlock, afterForced = false;
		// (a continuation: from its token; line-clamp counting the lines before it)
		var before = 0;
		if (from != null) {
			p = from.piece;
			u = from.unit;
			first = c.startsBlock && from.line == 0;
			afterForced = from.afterForced;
			before = from.line;
		}
		// (balanced: its lines broken at the least width that takes no more of them, aligned in the whole)
		var narrow = root.balances() && from == null && stop < 0 && clamp <= 0 && whole(cons, strut) ? balanced(cons.width, indent) : Math.NaN;
		while (p < c.pieces) {
			var indented = first || eachLine && afterForced;
			var x0 = indented != hanging ? indent : 0.0;
			var off = 0.0, avail = cons.width;
			while (true) {
				if (cons.lineWidth != null) {
					var r = cons.lineWidth(y, strut);
					off = r.offset;
					avail = r.width;
				}
				breakLine(p, u, x0, Math.isNaN(narrow) ? avail : narrow);
				// (shortened by floats and its first piece not fitting, but by a cut: down to where the floats
				// change, until it fits or they end, CSS 2.1 §9.5)
				var narrowed = cons.lineWidth != null && (avail < cons.width - EPSILON || off != 0);
				if (!narrowed || endUsed <= EPSILON || endUsed <= avail + EPSILON && endFlags & CUT == 0) break;
				var next = cons.floatEdge != null ? cons.floatEdge(y) : y + 1;
				if (!(next > y) || next == Math.POSITIVE_INFINITY) break;
				y = next;
			}
			// (line-clamp: its last line, more after it, ends in an ellipsis)
			clamped = clamp > 0 && before + out.lines == clamp - 1 && endP < c.pieces;
			var h = build(p, u, y, x0, avail, off);
			if (cons.lineWidth != null && h > strut + EPSILON) {
				// (taller than the strut: the floats beside its whole height)
				var r = cons.lineWidth(y, h);
				if (r.width < avail - EPSILON || r.offset != off) {
					undo();
					breakLine(p, u, x0, r.width);
					// (its first piece not fitting beside them either: down to where the floats change, and again)
					if (endUsed > EPSILON && (endUsed > r.width + EPSILON || endFlags & CUT != 0)) {
						var next = cons.floatEdge != null ? cons.floatEdge(y) : y + 1;
						if (next > y && next != Math.POSITIVE_INFINITY) {
							y = next;
							continue;
						}
					}
					clamped = clamp > 0 && before + out.lines == clamp - 1 && endP < c.pieces;
					h = build(p, u, y, x0, r.width, r.offset);
				}
			}
			y += h;
			// (after a br that clears floats: the next line below them, CSS 2.1 §9.5.2)
			if (cons.clearance != null && endFlags & FORCED != 0) {
				var side = cleared(endP);
				if (side != null) y = Math.max(y, cons.clearance(side, y));
			}
			if (clamped) {
				clamped = false;
				p = c.pieces;
				break;
			}
			first = false;
			stop = -1;
			afterForced = endFlags & FORCED != 0;
			p = endP;
			u = endU;
		}
		out.height = y;
		out.nextPiece = p;
		out.nextUnit = u;
		out.nextForced = afterForced;
		release();
	}

	// (no float beside the lines it may have)
	static function whole(cons:InlineConstraints, strut:Float):Bool {
		if (cons.lineWidth == null) return true;
		var r = cons.lineWidth(0, strut * BALANCED);
		return r.offset == 0 && r.width >= cons.width - EPSILON;
	}

	// (the lines balanced, at most: Chromium's)
	static inline var BALANCED = 6;

	function balanced(width:Float, indent:Float):Float {
		var n = count(width, indent, BALANCED);
		if (n < 2 || n > BALANCED) return Math.NaN;
		var lo = width / n / 2, hi = width;
		while (hi - lo > 1) {
			var w = Math.fround((lo + hi) / 2);
			if (w <= lo || w >= hi) break;
			if (count(w, indent, n) <= n) hi = w else lo = w;
		}
		return hi;
	}

	// (the lines at a width, most + 1 where they are more or one overflows)
	function count(width:Float, indent:Float, most:Int):Int {
		var p = 0, u = startOf(0), n = 0;
		while (p < c.pieces) {
			if (n == most) return most + 1;
			breakLine(p, u, n == 0 ? indent : 0, width);
			if (endUsed > width + EPSILON || endFlags & CUT != 0) return most + 1;
			n++;
			if (endP == p && endU == u) return most + 1;
			p = endP;
			u = endU;
		}
		return n;
	}

	// (the clear of the br a line that ends before piece p ends with; null: none)
	function cleared(p:Int):Null<String> {
		var j = p - 1;
		while (j >= 0 && c.pieceKind(j) == InlineContent.ITEM) {
			var i = c.pieceItem(j);
			if (c.kind(i) == Break) {
				var s = c.source(i), side = s == null ? "none" : s.style.clearSide;
				return side == "left" || side == "right" || side == "both" ? side : null;
			}
			j--;
		}
		return null;
	}

	// (the content and layout let go: one builder for every layout, which would keep the last document whole)
	function release() {
		c = null;
		out = null;
	}

	// (the last line taken back)
	function undo() {
		var k = --out.lines;
		out.fragments = out.lFirst[k];
	}

	// the widest line at a width (0: min-content, infinity: max-content)
	function intrinsic(content:InlineContent, width:Float):Float {
		c = content;
		minimum = width == 0;
		stop = -1;
		var root = c.root, indent = root.textIndent(), eachLine = root.textIndentEachLine(), hanging = root.textIndentHanging();
		var p = 0, u = startOf(0), widest = 0.0, first = c.startsBlock, afterForced = false;
		while (p < c.pieces) {
			var indented = first || eachLine && afterForced;
			breakLine(p, u, indented != hanging ? indent : 0.0, width);
			if (endUsed > widest) widest = endUsed;
			first = false;
			afterForced = endFlags & FORCED != 0;
			p = endP;
			u = endU;
		}
		minimum = false;
		release();
		return widest;
	}

	// --- breaking ---

	// the advance of piece p's units from...to, at x on its line (a tab's to its stop)
	function advance(p:Int, from:Int, to:Int, x:Float):Float {
		var k = c.pieceKind(p);
		if (k == InlineContent.TAB) {
			var t = c.pieceWidth(p);
			if (t <= 0) return 0;
			var next = (Math.floor(x / t + EPSILON) + 1) * t;
			// (closer than half a space: the stop after it)
			if (next - x < c.tabSpace / 2) next += t;
			return next - x;
		}
		if (k == InlineContent.ITEM) return c.pieceWidth(p);
		var s = c.pieceStart(p);
		if (from == s && to == c.pieceEnd(p)) return c.pieceWidth(p);
		return c.shaper.advanceOf(c.pieceEntry(p), from - s, to - s);
	}

	// (a piece that is content: what ends a run of hanging spaces)
	inline function solid(p:Int):Bool {
		var k = c.pieceKind(p);
		if (k == InlineContent.WORD) return true;
		if (k == InlineContent.SPACE || k == InlineContent.TAB) return c.flags(c.pieceItem(p)) & InlineContent.HANGS == 0;
		return c.kind(c.pieceItem(p)) == Atomic;
	}

	// the line from piece p (its unit u) at x0 in avail: endP, endU, endFlags, endUsed
	// (the piece the line being broken must end at, the first line's under a ::first-line: -1 none)
	var stop = -1;

	function breakLine(p:Int, u:Int, x0:Float, avail:Float) {
		var n = c.pieces;
		var x = x0, trailing = 0.0;
		var fitP = -1, fitUsed = 0.0, fitFlags = 0;
		// (a soft hyphen's break that fits but for its hyphen: the break where all else overflows)
		var overP = -1, overUsed = 0.0;
		// (nothing on the line yet but boxes' edges and spaces removed at its start: no soft break)
		var content = false;
		var anyCuts = false;
		var cutFlag = minimum ? InlineContent.ANYWHERE : InlineContent.BREAK_WORD;
		inline function finishOverflow(limit:Int) {
			if (anyCuts) cut(p, u, x0, avail, limit)
			else {
				var forced = limit < n && c.pieceBreak(limit) & LineBreaks.STATUS == LineBreaks.FORCED;
				end(limit, startOf(limit), forced ? FORCED : 0, x - trailing);
			}
		}
		var i = p;
		while (i < n) {
			if (i > p) {
				var br = c.pieceBreak(i), s = br & LineBreaks.STATUS;
				if (s == LineBreaks.ALLOWED && !content) s = LineBreaks.NONE;
				if (i == stop && s != LineBreaks.FORCED) {
					// (the first line ends where its ::first-line content does, as if laid out alone)
					if (x - trailing <= avail + EPSILON) end(i, startOf(i), 0, x - trailing);
					else if (fitP >= 0) end(fitP, startOf(fitP), fitFlags, fitUsed);
					else finishOverflow(i);
					return;
				}
				if (s == LineBreaks.FORCED) {
					// (what is before it fits, else the last fit, else a cut)
					if (x - trailing <= avail + EPSILON) end(i, startOf(i), FORCED, x - trailing);
					else if (fitP >= 0) end(fitP, startOf(fitP), fitFlags, fitUsed);
					else if (overP >= 0 && overUsed < x - trailing) end(overP, startOf(overP), HYPHENATED, overUsed);
					else finishOverflow(i);
					return;
				}
				if (s == LineBreaks.ALLOWED) {
					var hy = br & InlineContent.HYPHEN != 0 ? hyphenWidth(c.pieceItem(i - 1)) : 0.0;
					var used = x - trailing + hy;
					if (used <= avail + EPSILON) {
						fitP = i;
						fitUsed = used;
						fitFlags = hy > 0 ? HYPHENATED : 0;
						// (min-content: every opportunity taken, though a negative indent leaves room)
						if (minimum) {
							end(fitP, startOf(fitP), fitFlags, fitUsed);
							return;
						}
					} else if (x - trailing <= avail + EPSILON) {
						overP = i;
						overUsed = used;
					} else if (fitP >= 0) {
						end(fitP, startOf(fitP), fitFlags, fitUsed);
						return;
					} else if (overP >= 0 && overUsed < x - trailing) {
						end(overP, startOf(overP), HYPHENATED, overUsed);
						return;
					} else {
						finishOverflow(i);
						return;
					}
				}
			}
			var k = c.pieceKind(i);
			var item = c.pieceItem(i);
			var fl = c.flags(item);
			if (!anyCuts && fl & InlineContent.WRAPS != 0 && fl & cutFlag != 0) anyCuts = true;
			var isLeading = !content && k == InlineContent.SPACE && fl & InlineContent.COLLAPSIBLE != 0;
			var w = isLeading ? 0.0 : (i > p && k != InlineContent.TAB) ? c.pieceWidth(i) : advance(i, i == p ? u : c.pieceStart(i), c.pieceEnd(i), x);
			var isSolid = k == InlineContent.WORD || ((k == InlineContent.SPACE || k == InlineContent.TAB) ? fl & InlineContent.HANGS == 0 : c.kind(item) == Atomic);
			if (!content && (isSolid || (k != InlineContent.ITEM && !isLeading))) content = true;
			if ((k == InlineContent.SPACE || k == InlineContent.TAB) && fl & InlineContent.HANGS != 0) trailing += w
			else if (isSolid) trailing = 0
			else if (trailing > 0 && k == InlineContent.ITEM && c.kind(item) == Close) trailing += w;
			x += w;
			i++;
		}
		var used = x - trailing;
		if (used <= avail + EPSILON) end(n, c.text.length, 0, used);
		else if (fitP >= 0) end(fitP, startOf(fitP), fitFlags, fitUsed);
		else if (overP >= 0 && overUsed < used) end(overP, startOf(overP), HYPHENATED, overUsed);
		else finishOverflow(n);
	}

	// (what is left out of a line's fit after piece i: the spaces that hang
	// at its end, and the boxes' end edges after them, as Blink leaves them out)
	inline function trail(i:Int, w:Float, trailing:Float):Float {
		var k = c.pieceKind(i);
		if ((k == InlineContent.SPACE || k == InlineContent.TAB) && c.flags(c.pieceItem(i)) & InlineContent.HANGS != 0) return trailing + w;
		if (solid(i)) return 0;
		if (trailing > 0 && k == InlineContent.ITEM && c.kind(c.pieceItem(i)) == Close) return trailing + w;
		return trailing;
	}

	// (a collapsible space at a line's start, before anything but edges: removed, CSS Text 3 §4.1.2)
	inline function leading(i:Int, content:Bool):Bool
		return !content && c.pieceKind(i) == InlineContent.SPACE && c.flags(c.pieceItem(i)) & InlineContent.COLLAPSIBLE != 0;

	inline function end(p:Int, u:Int, flags:Int, used:Float) {
		endP = p;
		endU = u;
		endFlags = flags;
		endUsed = used;
	}

	// a run with no opportunity where it fits (pieces p, from u, to limit):
	// cut where overflow-wrap lets it, between clusters (one at least on the
	// line), else it overflows to limit
	function cut(p:Int, u:Int, x0:Float, avail:Float, limit:Int) {
		var x = x0, trailing = 0.0, any = false, content = false;
		for (i in p...limit) {
			var from = i == p ? u : c.pieceStart(i), to = c.pieceEnd(i);
			var w = leading(i, content) ? 0 : advance(i, from, to, x);
			if (!content && (solid(i) || c.pieceKind(i) != InlineContent.ITEM && !leading(i, false))) content = true;
			var f = c.flags(c.pieceItem(i));
			var cuts = f & InlineContent.WRAPS != 0 && f & (minimum ? InlineContent.ANYWHERE : InlineContent.BREAK_WORD) != 0;
			// (a tab or a space that does not hang, overflowing: before it)
			var k = c.pieceKind(i);
			if (cuts && any && (k == InlineContent.TAB || k == InlineContent.SPACE) && f & InlineContent.HANGS == 0 && x + w > avail + EPSILON) {
				end(i, from, CUT, x - trailing);
				return;
			}
			if (cuts && c.pieceKind(i) == InlineContent.WORD && x + w > avail + EPSILON) {
				var s = c.pieceStart(i), e = c.pieceEntry(i), best = -1, bestW = 0.0, firstCut = -1, firstW = 0.0;
				for (b in from + 1...to)
					if (c.breakAt(b) & LineBreaks.CLUSTER != 0) {
						var pw = c.shaper.advanceOf(e, from - s, b - s);
						if (firstCut < 0) {
							firstCut = b;
							firstW = pw;
						}
						if (x + pw <= avail + EPSILON) {
							best = b;
							bestW = pw;
						} else break;
					}
				if (best > 0) {
					end(i, best, CUT, x + bestW);
					return;
				}
				// (nothing of it fits: its first cluster, as Blink keeps it; one cluster: before it, if the line has something)
				if (firstCut > 0) {
					end(i, firstCut, CUT, x + firstW);
					return;
				}
				if (any) {
					end(i, from, CUT, x - trailing);
					return;
				}
			}
			trailing = trail(i, w, trailing);
			if (w > 0) any = true;
			x += w;
		}
		var forced = limit < c.pieces && c.pieceBreak(limit) & LineBreaks.STATUS == LineBreaks.FORCED;
		end(limit, startOf(limit), forced ? FORCED : 0, x - trailing);
	}

	// the hyphen a break after an item's soft hyphen shows (hyphenate-character
	// auto: U+2010 where its font has it, else "-")
	function hyphenWidth(item:Int):Float
		return c.shaper.width(hyphenEntry(item));

	function hyphenEntry(item:Int):Int {
		var f = c.font(item), set = c.fonts.set(f);
		var h = set.primary.glyph(0x2010) != 0 ? "‐" : "-";
		return c.shaper.shape(set, f, h, 0, 1, 0, c.letterSpacing(item), c.wordSpacing(item));
	}

	// --- the line box ---

	// (per line: each piece's state, REMOVED or HANG)
	var state = new Vector<Int>(64);
	// (the boxes on the line, slots: slot 0 the root; each its Open (-1 the
	// root), parent slot, whether it starts and ends here, its left and right,
	// its BoxSpan fragment, style, its baseline's shift up from its subtree's
	// root (sRoot: the slot whose top or bottom aligns it, 0 the line's), its
	// layout bounds above and below that baseline, its font's ascent and descent)
	var slots = 0;
	var sOpen = new Vector<Int>(16);
	var sParent = new Vector<Int>(16);
	var sEdges = new Vector<Int>(16);
	var sLeft = new Vector<Float>(16);
	var sRight = new Vector<Float>(16);
	var sSpan = new Vector<Int>(16);
	var sStyle = new Vector<Int>(16);
	var sRoot = new Vector<Int>(16);
	var sShift = new Vector<Float>(16);
	var sAbove = new Vector<Float>(16);
	var sBelow = new Vector<Float>(16);
	var sAscent = new Vector<Float>(16);
	var sDescent = new Vector<Float>(16);
	// (each subtree root's extent: the highest top and lowest bottom above its baseline)
	var sTop = new Vector<Float>(16);
	var sBottom = new Vector<Float>(16);
	var sBaseline = new Vector<Float>(16);
	// (each fragment of the line: its slot, and how far its top is above that slot's baseline)
	var fSlot = new Vector<Int>(64);
	var fRise = new Vector<Float>(64);
	static inline var STARTS = 1;
	static inline var ENDS = 2;
	static inline var ATOMIC = 4;
	static inline var TEXT = 8;

	// the root's strut: its line height
	function strutHeight():Float {
		var lh = c.root.lineHeight();
		return Math.isNaN(lh) ? c.fonts.normalLineHeight(fontOfStyle(0), exact) : lh;
	}

	inline function fontOfStyle(s:Int):Int
		return c.fonts.idOf(c.styles[s]);

	// a slot for a box (open: its Open item; -1 the root) or an atomic in parent
	function slot(open:Int, parent:Int, style:Int, edges:Int):Int {
		var s = slots++;
		if (s == sOpen.length) growSlots();
		sOpen[s] = open;
		sParent[s] = parent;
		sEdges[s] = edges;
		sLeft[s] = Math.POSITIVE_INFINITY;
		sRight[s] = Math.NEGATIVE_INFINITY;
		sSpan[s] = -1;
		sStyle[s] = style;
		return s;
	}

	// (a box's or an atomic's own metrics: its layout bounds above and below
	// its baseline, its font's ascent and descent; its subtree's extent, sTop
	// and sBottom, from them)
	function metrics(s:Int) {
		var st = c.styles[sStyle[s]], f = fontOfStyle(sStyle[s]);
		var a = c.fonts.ascent(f, exact), d = c.fonts.descent(f, exact);
		sAscent[s] = a;
		sDescent[s] = d;
		if (sEdges[s] & ATOMIC != 0) {
			// (an atomic: its margin box around its baseline; none: its bottom margin edge)
			var i = sOpen[s], h = c.atomicHeight(i), b = c.atomicBaseline(i);
			var mt = st.marginTop(), mb = st.marginBottom();
			if (Math.isNaN(b)) b = h + mb;
			sAbove[s] = mt + b;
			sBelow[s] = h + mb - b;
			sAscent[s] = b;
			sDescent[s] = h - b;
		} else {
			var lh = st.lineHeight();
			if (Math.isNaN(lh)) lh = c.fonts.normalLineHeight(f, exact);
			var leading = lu(lh) - (a + d), half = leadingAbove(leading);
			sAbove[s] = a + half;
			sBelow[s] = d + leading - half;
		}
		sTop[s] = sAbove[s];
		sBottom[s] = -sBelow[s];
	}

	// (the line height quirk, the Quirks Mode Standard §3.3: a box that has no text on line k, in it or in a box in
	// it, and no top or bottom border or padding, of line-height 0 there; the root's strut too, a line of images
	// alone as tall as they are)
	function quirk(k:Int) {
		var o = out;
		for (f in o.lFirst[k]...o.fragments)
			if (o.fKind[f] == TextRun) worded(fSlot[f]);
		for (s in 0...slots) {
			if (sEdges[s] & (TEXT | ATOMIC) != 0) continue;
			var st = c.styles[sStyle[s]];
			if (s > 0 && st.borderTop() + st.borderBottom() + st.paddingTop() + st.paddingBottom() != 0) continue;
			var a = sAscent[s], d = sDescent[s], leading = -(a + d), half = leadingAbove(leading);
			sTop[s] = sAbove[s] = a + half;
			sBelow[s] = d + leading - half;
			sBottom[s] = -sBelow[s];
		}
	}

	function worded(s:Int) {
		while (s >= 0 && sEdges[s] & TEXT == 0) {
			sEdges[s] |= TEXT;
			s = sParent[s];
		}
	}

	// (a forced break is text to the quirk but after an image in its box, as Blink's)
	function broken(box:Int) {
		for (s in box + 1...slots)
			if (sEdges[s] & ATOMIC != 0) {
				var b = sParent[s];
				while (b > box) b = sParent[b];
				if (b == box) return;
			}
		worded(box);
	}

	// (a box's baseline's shift up from its parent's by vertical-align: by its
	// subtree's extent, its children's in it, as Blink aligns a box when it
	// ends; top and bottom: 0, placed with the line box)
	function shiftOf(s:Int):Float {
		var st = c.styles[sStyle[s]], p = sParent[s];
		var ps = c.styles[sStyle[p]], pf = fontOfStyle(sStyle[p]);
		var size = ps.fontSize();
		return switch st.verticalAlign() {
			case Sub: -lu(size / 5 + 1);
			case Super: lu(size / 3 + 1);
			case TextTop: c.fonts.ascent(pf, exact) - sTop[s];
			case TextBottom: -sBottom[s] - c.fonts.descent(pf, exact);
			case Middle: (exact ? c.fonts.xHeight(pf) / 2 : Math.round(c.fonts.xHeight(pf) / 2 * 64) / 64) - half(sTop[s] + sBottom[s]);
			case Length: lu(st.verticalShift());
			case Percent:
				var lh = st.lineHeight();
				if (Math.isNaN(lh)) lh = c.fonts.normalLineHeight(fontOfStyle(sStyle[s]), exact);
				lu(st.verticalShift() * lh);
			case _: 0.0;
		}
	}

	// (top or bottom aligned: a subtree of its own)
	inline function pending(s:Int):Bool {
		var va = c.styles[sStyle[s]].verticalAlign();
		return s > 0 && (va == Top || va == Bottom);
	}

	// (Blink's LayoutUnit: a float to 1/64 of a pixel, toward zero; halved, its raw value halved toward zero; exact: as it is)
	inline function lu(v:Float):Float
		return exact ? v : (v >= 0 ? Math.floor(v * 64) : Math.ceil(v * 64)) / 64;

	inline function half(v:Float):Float {
		if (exact) return v / 2;
		var raw = Std.int(lu(v) * 64);
		return Std.int(raw / 2) / 64;
	}

	// (the leading's part above: half of it, floored to a pixel, as Blink's CalculateLeadingSpace)
	inline function leadingAbove(leading:Float):Float
		return exact ? leading / 2 : Math.floor(half(leading));

	// (line-height: normal's layout bounds of each face a run's glyphs are in
	// other than its first available font, its own ascent, descent and line
	// gap, as Blink's AccumulateUsedFonts: CSS 2.1 §10.8.1, CSS Inline 3 §4.3)
	function usedFonts(s:Int, r:Int) {
		var g = out.glyphs, set = g.runFonts(r), last = set.first;
		for (i in g.runStart(r)...g.runStart(r) + g.runCount(r)) {
			var face = g.face(i);
			if (face == last || face == set.first) continue;
			last = face;
			var k = set.scale(face);
			var a = face.ascender * k, d = -face.descender * k, gap = face.lineGap * k;
			if (!exact) {
				a = Math.round(a);
				d = Math.round(d);
				gap = Math.round(gap);
				a += helder.engine.ui.box.FontMatch.taller(face, a, d);
			}
			var above = leadingAbove(gap);
			contribute(s, a + above, d + gap - above);
		}
	}

	// (bounds above and below a slot's baseline into its subtree's extent)
	inline function contribute(s:Int, above:Float, below:Float) {
		if (above > sTop[s]) sTop[s] = above;
		if (-below < sBottom[s]) sBottom[s] = -below;
	}

	function growSlots() {
		var n = sOpen.length * 2;
		sOpen = ints(sOpen, n);
		sParent = ints(sParent, n);
		sEdges = ints(sEdges, n);
		sSpan = ints(sSpan, n);
		sStyle = ints(sStyle, n);
		sRoot = ints(sRoot, n);
		sLeft = floats(sLeft, n);
		sRight = floats(sRight, n);
		sShift = floats(sShift, n);
		sAbove = floats(sAbove, n);
		sBelow = floats(sBelow, n);
		sAscent = floats(sAscent, n);
		sDescent = floats(sDescent, n);
		sTop = floats(sTop, n);
		sBottom = floats(sBottom, n);
		sBaseline = floats(sBaseline, n);
	}

	// (a fragment of the line, its slot and rise; its kind, item, x, width)
	function fragment(kind:InlineFragment, item:Int, x:Float, w:Float, slot:Int):Int {
		var o = out, f = o.fragments++;
		if (f == o.fKind.length) growFragments();
		if (f >= fSlot.length) {
			fSlot = ints(fSlot, f * 2 + 2);
			fRise = floats(fRise, f * 2 + 2);
		}
		o.fKind[f] = kind;
		o.fItem[f] = item;
		o.fX[f] = x;
		o.fWidth[f] = w;
		o.fY[f] = 0;
		o.fHeight[f] = 0;
		o.fAscent[f] = 0;
		o.fDescent[f] = 0;
		o.fLevel[f] = item >= 0 ? c.level(item) : dir;
		o.fStart[f] = o.fEnd[f] = item >= 0 ? c.start(item) : 0;
		o.fRun[f] = -1;
		o.fPlain[f] = 0;
		fSlot[f] = slot;
		fRise[f] = 0;
		return f;
	}


	// (what placeLogical and placeVisual leave: whether the line has content, its hanging width)
	var lineFilled = false;
	var lineTrailing = 0.0;

	// (the slots of the boxes a line starting at piece p continues, outermost
	// first, each spanning from x0; the innermost's)
	function continued(p:Int, x0:Float):Int {
		var chain:Array<Int> = [];
		if (p < c.pieces) {
			var fi = c.pieceItem(p);
			var b = c.kind(fi) == Open ? c.parent(fi) : c.box(fi);
			while (b >= 0) {
				chain.unshift(b);
				b = c.parent(b);
			}
		}
		var cur = 0;
		for (b in chain) {
			var s = slot(b, cur, c.styleOf(b), 0);
			sSpan[s] = fragment(BoxSpan, b, x0, 0, s);
			sLeft[s] = x0;
			cur = s;
		}
		return cur;
	}

	// (the line's pieces placed in logical order, left to right: what has no
	// right-to-left level; its fragments and boxes' slots; lineFilled, lineTrailing)
	function placeLogical(p:Int, u:Int, last:Int, x0:Float, lastText:Int):Float {
		var o = out;
		var cur = continued(p, x0);
		var filled = endFlags & FORCED != 0;
		var x = x0, trailing = 0.0, textFragment = -1, textItem = -1;
		for (i in p...last + 1) {
			var st = state[i - p];
			if (st == REMOVED) continue;
			var item = c.pieceItem(i), kind = c.pieceKind(i);
			var from = i == p ? u : c.pieceStart(i), to = i == endP ? endU : c.pieceEnd(i);
			var w = advance(i, from, to, x) + (st == HANG ? 0 : expansion * opportunities(i, from, to));
			if (kind != InlineContent.ITEM) {
				// (a tab: a fragment of its own, as Blink's control items)
				if (textItem != item || kind == InlineContent.TAB || i > 0 && c.pieceKind(i - 1) == InlineContent.TAB) {
					textFragment = fragment(TextRun, item, x, 0, cur);
					textItem = item;
					o.fStart[textFragment] = from;
					var f = c.font(item);
					o.fAscent[textFragment] = c.fonts.ascent(f, exact);
					o.fDescent[textFragment] = c.fonts.descent(f, exact);
					fRise[textFragment] = o.fAscent[textFragment];
					o.fRun[textFragment] = o.glyphs.begin(c.fonts.set(f));
					o.fPlain[textFragment] = lazy && plainFrom(p, i, last) ? 1 : 0;
				}
				// (preserved white space too: only removed spaces leave a line empty)
				filled = true;
				if (o.fPlain[textFragment] == 0 || BlockLines.check) glyphsOf(i, from, to, x - o.fX[textFragment], st == HANG ? 0 : expansion);
				o.fWidth[textFragment] = x + w - o.fX[textFragment];
				o.fEnd[textFragment] = to;
				if (i == lastText) {
					x += w;
					hyphen(i, x, cur);
					w = 0;
					x = o.fX[o.fragments - 1] + o.fWidth[o.fragments - 1];
				}
			} else {
				textItem = -1;
				var s = c.styles[c.styleOf(item)];
				switch c.kind(item) {
					case Open:
						var b = slot(item, cur, c.styleOf(item), STARTS);
						sSpan[b] = fragment(BoxSpan, item, x, 0, b);
						fragment(BoxStart, item, x, w, b);
						sLeft[b] = x + (c.opensAtStart(s) ? s.marginStart() : s.marginEnd());
						cur = b;
						if (c.edged(item)) filled = true;
					case Close:
						var b = cur;
						while (b > 0 && sOpen[b] != c.box(item))
							b = sParent[b];
						if (b > 0) {
							fragment(BoxEnd, c.box(item), x, w, b);
							sEdges[b] |= ENDS;
							var style = c.styles[c.styleOf(c.box(item))];
							sRight[b] = x + w - (c.opensAtStart(style) ? style.marginEnd() : style.marginStart());
							cur = sParent[b];
						}
						if (c.edged(item)) filled = true;
					case Atomic:
						var a = slot(item, cur, c.styleOf(item), ATOMIC);
						var f = fragment(Atomic, item, x + s.marginStart(), c.atomicWidth(item), a);
						o.fEnd[f] = c.end(item);
						filled = true;
					case Float:
						fragment(Float, item, x, 0, -1);
					case Abspos:
						fragment(Abspos, item, x, 0, -1);
					case Break:
						// (a line a forced break ends is not empty: its strut)
						filled = true;
						if (quirks) broken(cur);
					case _:
				}
			}
			if ((kind == InlineContent.SPACE || kind == InlineContent.TAB) && st == HANG) trailing += w;
			else if (solid(i)) trailing = 0;
			x += w;
		}
		// (the boxes still open: to the line's end, its hanging spaces in)
		var b = cur;
		while (b > 0) {
			sRight[b] = x;
			b = sParent[b];
		}
		lineFilled = filled;
		lineTrailing = trailing;
		return x;
	}

	// (whether a line's pieces are reordered: bidi resolved, a right-to-left
	// level on it or a right-to-left paragraph)
	function reorders(p:Int, last:Int):Bool {
		if (!c.bidi) return false;
		if (c.paragraphDirection(c.pieceStart(p < c.pieces ? p : c.pieces - 1)) == 1) return true;
		for (i in p...last + 1)
			if (c.level(c.pieceItem(i)) != 0) return true;
		return false;
	}

	// (the visual pass's leaves: each a piece and its units, or a hyphen after
	// one (HYPHEN_LEAF), or a box with nothing else on the line (BOX_LEAF);
	// its bidi level, advance, slot; vOrder: the leaves in visual order)
	static inline var HYPHEN_LEAF = 1;
	static inline var BOX_LEAF = 2;
	static inline var REMOVED_LEAF = 3;
	// (an isolating box's initiator or PDI: nothing, at its own level, parting the runs around the box)
	static inline var CONTROL_LEAF = 4;
	var leaves = 0;
	var vPiece = new Vector<Int>(64);
	var vKind = new Vector<Int>(64);
	var vFrom = new Vector<Int>(64);
	var vTo = new Vector<Int>(64);
	var vLevel = new Vector<Int>(64);
	var vSlot = new Vector<Int>(64);
	var vWidth = new Vector<Float>(64);
	var vOrder = new Vector<Int>(64);
	var vHang = new Vector<Bool>(64);
	// (per slot: its first and last leaf in visual order, the leaves before its Open)
	var sFirst = new Vector<Int>(16);
	var sLast = new Vector<Int>(16);
	var sLeaves = new Vector<Int>(16);

	function leaf(kind:Int, piece:Int, from:Int, to:Int, level:Int, w:Float, slot:Int, hang:Bool) {
		if (leaves == vPiece.length) {
			var n = leaves * 2;
			vPiece = ints(vPiece, n);
			vKind = ints(vKind, n);
			vFrom = ints(vFrom, n);
			vTo = ints(vTo, n);
			vLevel = ints(vLevel, n);
			vSlot = ints(vSlot, n);
			vOrder = ints(vOrder, n);
			vWidth = floats(vWidth, n);
			var h = new Vector<Bool>(n);
			Vector.blit(vHang, 0, h, 0, vHang.length);
			vHang = h;
		}
		var v = leaves++;
		vKind[v] = kind;
		vPiece[v] = piece;
		vFrom[v] = from;
		vTo[v] = to;
		vLevel[v] = level;
		vWidth[v] = w;
		vSlot[v] = slot;
		vHang[v] = hang;
	}

	// (the line's pieces in visual order, UAX #9's L1 and L2 per line: its
	// trailing white space at the paragraph's level, then runs reversed from
	// the highest level down; each box's edges on its first and last leaf
	// there (its line-left one its start's or its end's by its own
	// direction); hanging spaces of a right-to-left paragraph hung past its
	// left; lineFilled, lineTrailing)
	function placeVisual(p:Int, u:Int, last:Int, x0:Float, lastText:Int):Float {
		var o = out;
		var base = c.paragraphDirection(u);
		leaves = 0;
		var cur = continued(p, x0);
		if (sLeaves.length < sOpen.length) {
			sFirst = new Vector<Int>(sOpen.length);
			sLast = new Vector<Int>(sOpen.length);
			sLeaves = new Vector<Int>(sOpen.length);
		}
		for (s in 0...slots)
			sLeaves[s] = 0;
		var filled = endFlags & FORCED != 0;
		var x = x0, trailing = 0.0, sawSolid = false;
		// (logical order: the boxes' slots, the leaves and their advances)
		inline function closeEmpty(b:Int)
			if (sLeaves[b] == leaves) leaf(BOX_LEAF, -1, 0, 0, c.level(sOpen[b]), 0, b, false);
		for (i in p...last + 1) {
			var st = state[i - p];
			if (st == REMOVED) {
				// (a collapsed space at the line's end: no width, but where it is a box's run ends)
				if (c.pieceKind(i) == InlineContent.SPACE && sawSolid && endP < c.pieces && endFlags & FORCED == 0) leaf(REMOVED_LEAF, i, c.pieceStart(i), c.pieceEnd(i), base, 0, cur, false);
				continue;
			}
			var item = c.pieceItem(i), kind = c.pieceKind(i);
			var from = i == p ? u : c.pieceStart(i), to = i == endP ? endU : c.pieceEnd(i);
			var w = advance(i, from, to, x) + (st == HANG ? 0 : expansion * opportunities(i, from, to));
			if (solid(i)) sawSolid = true;
			if (kind != InlineContent.ITEM) {
				leaf(0, i, from, to, c.level(item), w, cur, st == HANG);
				filled = true;
				if (i == lastText) {
					var h = hyphenWidth(item);
					leaf(HYPHEN_LEAF, i, to, to, c.level(item), h, cur, false);
					w += h;
				}
			} else
				switch c.kind(item) {
					case Open:
						if (slots == sLeaves.length) {
							sFirst = ints(sFirst, slots * 2);
							sLast = ints(sLast, slots * 2);
							sLeaves = ints(sLeaves, slots * 2);
						}
						var iso = c.isolateLevel(item);
						if (iso >= 0) leaf(CONTROL_LEAF, -1, 0, 0, iso, 0, cur, false);
						var b = slot(item, cur, c.styleOf(item), STARTS);
						sSpan[b] = fragment(BoxSpan, item, x, 0, b);
						sLeaves[b] = leaves;
						cur = b;
						if (c.edged(item)) filled = true;
					case Close:
						var b = cur;
						while (b > 0 && sOpen[b] != c.box(item))
							b = sParent[b];
						if (b > 0) {
							sEdges[b] |= ENDS;
							closeEmpty(b);
							cur = sParent[b];
						}
						var iso = c.isolateLevel(item);
						if (iso >= 0) leaf(CONTROL_LEAF, -1, 0, 0, iso, 0, cur, false);
						if (c.edged(item)) filled = true;
					case Atomic:
						if (slots == sLeaves.length) {
							sFirst = ints(sFirst, slots * 2);
							sLast = ints(sLast, slots * 2);
							sLeaves = ints(sLeaves, slots * 2);
						}
						var a = slot(item, cur, c.styleOf(item), ATOMIC);
						leaf(0, i, from, to, c.level(item), w, a, false);
						filled = true;
					case Float | Abspos:
						leaf(0, i, from, to, c.level(item), 0, cur, false);
					case Break:
						filled = true;
						if (quirks) broken(cur);
					case _:
				}
			x += w;
		}
		// (the boxes still open with nothing on the line)
		var b = cur;
		while (b > 0) {
			closeEmpty(b);
			b = sParent[b];
		}
		// L1: the white space at the line's end, and what has no width after it, at the paragraph's level
		var v = leaves - 1;
		while (v >= 0) {
			var k = vKind[v] == 0 || vKind[v] == REMOVED_LEAF ? c.pieceKind(vPiece[v]) : -1;
			if (k == InlineContent.SPACE || k == InlineContent.TAB || vWidth[v] == 0 && k != InlineContent.WORD) vLevel[v] = base;
			else break;
			v--;
		}
		// L2: the runs reversed, from the highest level down to the lowest odd one
		var high = 0, low = 255;
		for (v in 0...leaves) {
			vOrder[v] = v;
			if (vLevel[v] > high) high = vLevel[v];
			if (vLevel[v] & 1 == 1 && vLevel[v] < low) low = vLevel[v];
		}
		var lv = high;
		while (lv >= low && lv > 0) {
			var q = 0;
			while (q < leaves) {
				if (vLevel[vOrder[q]] >= lv) {
					var e = q;
					while (e < leaves && vLevel[vOrder[e]] >= lv)
						e++;
					var a = q, z = e - 1;
					while (a < z) {
						var t = vOrder[a];
						vOrder[a] = vOrder[z];
						vOrder[z] = t;
						a++;
						z--;
					}
					q = e;
				} else q++;
			}
			lv--;
		}
		// (each box's first and last leaf in visual order)
		if (sRun.length < slots) {
			sRun = floats(sRun, slots * 2);
			sRuns = ints(sRuns, slots * 2);
		}
		for (s in 0...slots) {
			sFirst[s] = -1;
			sLast[s] = -1;
			sRuns[s] = 0;
		}
		for (q in 0...leaves) {
			var s = vSlot[vOrder[q]];
			if (sEdges[s] & ATOMIC != 0) s = sParent[s];
			while (s > 0) {
				if (sFirst[s] < 0) sFirst[s] = q;
				sLast[s] = q;
				s = sParent[s];
			}
		}
		// (the sweep: edges, leaves, edges)
		x = x0;
		var textFragment = -1, textItem = -1, textSlot = -1;
		var chain:Array<Int> = [];
		for (q in 0...leaves) {
			var v = vOrder[q], s = vSlot[v];
			chain.resize(0);
			var b = sEdges[s] & ATOMIC != 0 ? sParent[s] : s;
			while (b > 0) {
				chain.push(b);
				b = sParent[b];
			}
			var j = chain.length - 1;
			while (j >= 0) {
				var b = chain[j--];
				if (sFirst[b] == q) {
					x = edge(b, x, true);
					sRun[b] = sLeft[b];
					textItem = -1;
				} else if (!inBox(q - 1, b)) sRun[b] = x;
			}
			var w = vWidth[v];
			switch vKind[v] {
				case BOX_LEAF | REMOVED_LEAF | CONTROL_LEAF:
				case HYPHEN_LEAF:
					hyphen(vPiece[v], x, s);
					textItem = -1;
				case _:
					var i = vPiece[v], item = c.pieceItem(i), kind = c.pieceKind(i);
					if (kind != InlineContent.ITEM) {
						if (textItem != item || textSlot != s || kind == InlineContent.TAB || i > 0 && c.pieceKind(i - 1) == InlineContent.TAB) {
							textFragment = fragment(TextRun, item, x, 0, s);
							textItem = item;
							textSlot = s;
							o.fStart[textFragment] = vFrom[v];
							o.fEnd[textFragment] = vTo[v];
							var f = c.font(item);
							o.fAscent[textFragment] = c.fonts.ascent(f, exact);
							o.fDescent[textFragment] = c.fonts.descent(f, exact);
							fRise[textFragment] = o.fAscent[textFragment];
							o.fRun[textFragment] = o.glyphs.begin(c.fonts.set(f));
						}
						glyphsOf(i, vFrom[v], vTo[v], x - o.fX[textFragment], vHang[v] ? 0 : expansion);
						o.fWidth[textFragment] = x + w - o.fX[textFragment];
						if (vFrom[v] < o.fStart[textFragment]) o.fStart[textFragment] = vFrom[v];
						if (vTo[v] > o.fEnd[textFragment]) o.fEnd[textFragment] = vTo[v];
						if (vHang[v]) trailing += w;
					} else {
						textItem = -1;
						var st = c.styles[c.styleOf(item)];
						switch c.kind(item) {
							case Atomic:
								var left = st.direction() == Rtl ? st.marginEnd() : st.marginStart();
								var f = fragment(Atomic, item, x + left, c.atomicWidth(item), s);
								o.fEnd[f] = c.end(item);
							case Float:
								fragment(Float, item, x, 0, -1);
							case Abspos:
								fragment(Abspos, item, x, 0, -1);
							case _:
						}
					}
			}
			x += w;
			for (b in chain)
				if (sLast[b] == q) {
					x = edge(b, x, false);
					span(b, sRun[b], sRight[b]);
					textItem = -1;
				} else if (!inBox(q + 1, b)) span(b, sRun[b], x);
		}
		for (s in 1...slots)
			if (sFirst[s] < 0 && sEdges[s] & ATOMIC == 0) span(s, x0, x0);
		// (the spans placed: the build keeps their x and width)
		for (s in 1...slots)
			if (sEdges[s] & ATOMIC == 0) sSpan[s] = -1;
		lineFilled = filled;
		lineTrailing = trailing;
		return x;
	}

	// (whether the leaf at visual position q is in box slot b)
	function inBox(q:Int, b:Int):Bool {
		if (q < 0 || q >= leaves) return false;
		var s = vSlot[vOrder[q]];
		if (sEdges[s] & ATOMIC != 0) s = sParent[s];
		while (s > 0) {
			if (s == b) return true;
			s = sParent[s];
		}
		return false;
	}

	// (a run of box slot b from left to right: its first run its BoxSpan's, the others BoxSpans of their own)
	var sRun = new Vector<Float>(16);
	var sRuns = new Vector<Int>(16);

	function span(b:Int, left:Float, right:Float) {
		var f = sRuns[b]++ == 0 ? sSpan[b] : fragment(BoxSpan, sOpen[b], left, 0, b);
		out.fX[f] = left;
		out.fWidth[f] = Math.max(0, right - left);
	}

	// (a box's edge on the line's left or right: its start's or end's by its
	// direction, where it starts or ends on the line; its left or right there)
	function edge(b:Int, x:Float, left:Bool):Float {
		var st = c.styles[sStyle[b]], rtl = st.direction() == Rtl;
		var start = left != rtl;
		var has = sEdges[b] & (start ? STARTS : ENDS) != 0;
		var margin = start ? st.marginStart() : st.marginEnd();
		var w = has ? margin + (start ? st.borderStart() + st.paddingStart() : st.borderEnd() + st.paddingEnd()) : 0.0;
		if (has) fragment(start ? BoxStart : BoxEnd, sOpen[b], x, w, b);
		if (left) sLeft[b] = x + (has ? margin : 0) else sRight[b] = x + w - (has ? margin : 0);
		return x + w;
	}

	// the line endP and endU end, from p (unit u) at top: its fragments, its
	// box; its height
	function build(p:Int, u:Int, top:Float, x0:Float, avail:Float, offset:Float):Float {
		var o = out, k = o.lines++;
		if (k == o.lTop.length) growLines();
		o.lFirst[k] = o.fragments;
		var last = endU > startOf(endP) ? endP : endP - 1;
		var count = last - p + 1;
		if (count > state.length) state = new Vector<Int>(count * 2);
		for (j in 0...(count > 0 ? count : 0))
			state[j] = 0;
		// (the spaces at its end: collapsible ones removed, others hanging)
		var j = last;
		while (j >= p) {
			var kind = c.pieceKind(j);
			if (kind == InlineContent.ITEM) {
				var ik = c.kind(c.pieceItem(j));
				if (ik == Close || ik == Open || ik == Float || ik == Abspos || ik == Break) {
					j--;
					continue;
				}
				break;
			}
			if (kind == InlineContent.WORD) break;
			var f = c.flags(c.pieceItem(j));
			if (f & InlineContent.COLLAPSIBLE != 0) state[j - p] = REMOVED else if (f & InlineContent.HANGS != 0) state[j - p] = HANG else break;
			j--;
		}
		// (and those at its start)
		var j = p;
		while (j <= last) {
			if (leading(j, false)) state[j - p] = REMOVED;
			else if (solid(j) || c.pieceKind(j) == InlineContent.SPACE) break;
			j++;
		}
		var lastText = -1;
		if (endFlags & HYPHENATED != 0)
			for (i in p...last + 1)
				if (c.pieceKind(i) == InlineContent.WORD) lastText = i;
		// (the boxes it continues from the line before, outermost first; then its pieces, in visual order where bidi reorders them)
		var firstRun = out.glyphs.runs;
		slots = 0;
		slot(-1, -1, 0, 0);
		expansion = 0;
		var visual = reorders(p, last);
		var x = visual ? placeVisual(p, u, last, x0, lastText) : placeLogical(p, u, last, x0, lastText);
		var trailing = lineTrailing, filled = lineFilled;
		var used = x - trailing;
		// (before a forced break or at the end, preserved spaces hang only
		// where they overflow: conditionally, CSS Text 3 §4.1.3)
		if (trailing > 0 && (endFlags & FORCED != 0 || endP >= c.pieces)) used = Math.min(x, Math.max(used, avail));
		// (justified: the room left shared among its opportunities, the line placed again)
		var root = c.root;
		var align = endFlags & FORCED != 0 || endP >= c.pieces ? root.textAlignLast() : root.textAlign();
		if (align == Auto) align = root.textAlign() == Justify ? Start : root.textAlign();
		var justify = root.textJustify();
		if (align == Justify && justify != None && avail - used > EPSILON) {
			interCharacter = justify == InterCharacter;
			var n = countOpportunities(p, u, last);
			if (n > 0) {
				expansion = (avail - used) / n;
				out.fragments = out.lFirst[k];
				out.glyphs.truncate(firstRun);
				slots = 0;
				slot(-1, -1, 0, 0);
				x = visual ? placeVisual(p, u, last, x0, lastText) : placeLogical(p, u, last, x0, lastText);
				trailing = lineTrailing;
				filled = lineFilled;
				used = x - trailing;
				if (trailing > 0 && (endFlags & FORCED != 0 || endP >= c.pieces)) used = Math.min(x, Math.max(used, avail));
				expansion = 0;
				lastOpportunity = -1;
			}
		}
		// --- vertical: every box's metrics, its children's in it, then the line box ---
		var height = 0.0, baseline = 0.0;
		for (s in 0...slots)
			metrics(s);
		if (quirks) quirk(k);
		// (text in its own style where it differs from its box's; at
		// line-height: normal, each fallback face its glyphs are in too)
		for (f in o.lFirst[k]...o.fragments)
			if (o.fKind[f] == TextRun) {
				var item = o.fItem[f], s = fSlot[f], st = c.styles[c.styleOf(item)];
				var caps = Std.downcast(st, helder.engine.ui.box.BoxInline);
				if (c.styleOf(item) != sStyle[s] && (caps == null || !caps.synthesized)) {
					var fi = c.font(item);
					var a = c.fonts.ascent(fi, exact), d = c.fonts.descent(fi, exact), lh = st.lineHeight();
					if (Math.isNaN(lh)) lh = c.fonts.normalLineHeight(fi, exact);
					var leading = lu(lh) - (a + d), above = leadingAbove(leading);
					contribute(s, a + above, d + leading - above);
				}
				var r = o.fRun[f];
				if (r >= 0 && o.glyphs.runFallback(r) && Math.isNaN(st.lineHeight())) usedFonts(s, r);
			}
		// (innermost first: each one's shift from its subtree, its subtree into its parent's)
		var s = slots - 1;
		while (s > 0) {
			if (pending(s)) sShift[s] = 0 else {
				var r = shiftOf(s), p = sParent[s];
				sShift[s] = r;
				if (sTop[s] + r > sTop[p]) sTop[p] = sTop[s] + r;
				if (sBottom[s] + r < sBottom[p]) sBottom[p] = sBottom[s] + r;
			}
			s--;
		}
		// (outermost first: each one's shift from its subtree root's baseline)
		sRoot[0] = 0;
		sShift[0] = 0;
		for (s in 1...slots)
			if (pending(s)) {
				sRoot[s] = s;
				sShift[s] = 0;
			} else {
				var p = sParent[s];
				sRoot[s] = sRoot[p];
				sShift[s] += sShift[p];
			}
		if (filled) {
			height = sTop[0] - sBottom[0];
			baseline = sTop[0];
			// (top and bottom aligned subtrees: the line grows to hold them)
			for (s in 1...slots)
				if (sRoot[s] == s) {
					var h = sTop[s] - sBottom[s];
					if (h > height) {
						if (c.styles[sStyle[s]].verticalAlign() == Bottom) baseline += h - height;
						height = h;
					}
				}
			for (s in 1...slots)
				if (sRoot[s] == s) sBaseline[s] = c.styles[sStyle[s]].verticalAlign() == Top ? sTop[s] : height + sBottom[s];
			sBaseline[0] = baseline;
		} else
			for (s in 0...slots)
				sBaseline[s] = 0;
		// --- alignment ---
		// (the paragraph's direction: a right-to-left one's start and indent on the right; overflowing, start aligned)
		var rtl = (c.bidi ? c.paragraphDirection(u) : dir) == 1;
		var free = avail - used;
		var right = switch align {
			case Center: false;
			case Right: true;
			case Left: false;
			case End: !rtl;
			case _: rtl;
		}
		if (free < 0) right = rtl;
		var shift = (right ? free : align == Center && free > 0 ? free / 2 : 0.0) - (rtl ? x0 : 0);
		// (a right-to-left paragraph's hanging spaces, visually first: past the line's left)
		if (rtl) shift -= x - used;
		// --- the fragments placed ---
		for (f in o.lFirst[k]...o.fragments) {
			o.fX[f] += offset + shift;
			var s = fSlot[f];
			if (s < 0) {
				o.fY[f] = top;
				continue;
			}
			var base = top + sBaseline[sRoot[s]] - sShift[s];
			// (an empty line: zero high, its boxes too)
			if (!filled && o.fKind[f] != Atomic) {
				o.fY[f] = top;
				if (o.fKind[f] == BoxSpan && sSpan[s] == f) {
					o.fX[f] = sLeft[s] + offset + shift;
					o.fWidth[f] = sRight[s] - sLeft[s];
				}
				continue;
			}
			switch o.fKind[f] {
				case BoxSpan | BoxStart | BoxEnd:
					var st = c.styles[sStyle[s]];
					var up = sAscent[s] + st.paddingTop() + st.borderTop();
					o.fY[f] = base - up;
					o.fHeight[f] = up + sDescent[s] + st.paddingBottom() + st.borderBottom();
					o.fAscent[f] = sAscent[s];
					o.fDescent[f] = sDescent[s];
					if (o.fKind[f] == BoxSpan && sSpan[s] == f) {
						o.fX[f] = sLeft[s] + offset + shift;
						o.fWidth[f] = Math.max(0, sRight[s] - sLeft[s]);
					}
				case Atomic:
					o.fY[f] = base - sAscent[s];
					o.fHeight[f] = c.atomicHeight(o.fItem[f]);
					o.fAscent[f] = sAbove[s];
					o.fDescent[f] = sBelow[s];
				case _:
					o.fY[f] = base - fRise[f];
					o.fHeight[f] = o.fAscent[f] + o.fDescent[f];
			}
		}
		// (text-overflow: ellipsis on a line that overflows; line-clamp's last line)
		if (clamped || used > avail + EPSILON && root.textOverflow() == Ellipsis) {
			var end = ellipsis(k, top + baseline, offset, avail, rtl);
			if (!rtl && end - offset > used) used = end - offset;
		}
		o.lTop[k] = top;
		o.lHeight[k] = height;
		o.lBaseline[k] = baseline;
		o.lWidth[k] = used;
		o.lLeft[k] = offset + shift;
		o.lAvail[k] = avail;
		o.lStart[k] = u;
		o.lPiece[k] = p;
		o.lEnd[k] = endU;
		o.lLast[k] = o.fragments;
		o.lFlags[k] = endFlags | (filled ? FILLED : 0);
		if (offset + shift + used > o.width) o.width = offset + shift + used;
		return height;
	}

	// --- ellipsis ---

	// the line k's end side (its right, or left in a right-to-left
	// paragraph) given up at whole glyphs until an ellipsis in the block's
	// font fits within offset to offset + avail, after what is left (atomics
	// past it hidden, as Blink hides them); the ellipsis' far edge
	function ellipsis(k:Int, baseline:Float, offset:Float, avail:Float, rtl:Bool):Float {
		var o = out, sh = c.shaper, f = c.fonts.idOf(c.root), set = c.fonts.set(f);
		var e = sh.shape(set, f, set.primary.glyph(0x2026) != 0 ? "\u2026" : "...", 0, set.primary.glyph(0x2026) != 0 ? 1 : 3, 0, 0, 0);
		var ew = sh.width(e), limit = rtl ? offset + ew : offset + avail - ew;
		// (what is left: its far edge)
		var edge = rtl ? Math.POSITIVE_INFINITY : Math.NEGATIVE_INFINITY;
		for (fr in o.lFirst[k]...o.fragments) {
			var kind = o.fKind[fr];
			var x0 = o.fX[fr], x1 = x0 + o.fWidth[fr];
			switch kind {
				case TextRun | Hyphen:
					var r = o.fRun[fr], g = o.glyphs;
					if (r < 0) continue;
					var lo = Math.POSITIVE_INFINITY, hi = Math.NEGATIVE_INFINITY;
					var start = Math.POSITIVE_INFINITY, stop = Math.NEGATIVE_INFINITY;
					for (i in g.runStart(r)...g.runStart(r) + g.runCount(r)) {
						var a = x0 + g.x(i), b = a + g.advance(i);
						if (rtl ? a < limit - EPSILON : b > limit + EPSILON) g.hide(i) else {
							if (a < lo) lo = a;
							if (b > hi) hi = b;
							if (g.cluster(i) < start) start = g.cluster(i);
							if (g.cluster(i) > stop) stop = g.cluster(i);
						}
					}
					if (hi < lo) {
						o.fWidth[fr] = 0;
						o.fEnd[fr] = o.fStart[fr];
						continue;
					}
					// (the fragment trimmed to its glyphs left, its text to their clusters)
					if (rtl) {
						o.fWidth[fr] = x1 - Math.max(x0, lo);
						o.fX[fr] = Math.max(x0, lo);
					} else o.fWidth[fr] = Math.min(x1, hi) - x0;
					if (o.fStart[fr] < start && rtl == (o.fLevel[fr] & 1 == 0)) o.fStart[fr] = Std.int(start);
					if (o.fEnd[fr] > stop + 1 && rtl != (o.fLevel[fr] & 1 == 0)) o.fEnd[fr] = Std.int(stop) + 1;
					if (rtl) edge = Math.min(edge, o.fX[fr]) else edge = Math.max(edge, o.fX[fr] + o.fWidth[fr]);
				case Atomic:
					if (rtl ? x0 < limit - EPSILON : x1 > limit + EPSILON) {
						o.fWidth[fr] = 0;
						o.fHeight[fr] = 0;
					} else if (rtl) edge = Math.min(edge, x0) else edge = Math.max(edge, x1);
				case BoxEnd | BoxStart:
					if (rtl ? x0 < limit - EPSILON : x1 > limit + EPSILON) o.fWidth[fr] = 0;
				case _:
			}
		}
		if (rtl ? edge == Math.POSITIVE_INFINITY : edge == Math.NEGATIVE_INFINITY) edge = rtl ? offset + avail : offset;
		// (the boxes' spans no further than what is left)
		for (fr in o.lFirst[k]...o.fragments)
			if (o.fKind[fr] == BoxSpan) {
				var x0 = o.fX[fr], x1 = x0 + o.fWidth[fr];
				if (rtl && x0 < edge) {
					o.fX[fr] = Math.min(edge, x1);
					o.fWidth[fr] = x1 - o.fX[fr];
				} else if (!rtl && x1 > edge) o.fWidth[fr] = Math.max(0, edge - x0);
			}
		var x = rtl ? edge - ew : edge;
		var h = fragment(Ellipsis, -1, x, ew, -1);
		var a = c.fonts.ascent(f, exact);
		o.fY[h] = baseline - a;
		o.fHeight[h] = a + c.fonts.descent(f, exact);
		o.fAscent[h] = a;
		o.fDescent[h] = c.fonts.descent(f, exact);
		o.fStart[h] = o.fEnd[h] = o.lFirst[k] < h ? o.fEnd[h - 1] : 0;
		o.fRun[h] = o.glyphs.begin(set);
		var gx = 0.0;
		for (g in sh.glyphStart(e)...sh.glyphStart(e) + sh.glyphCount(e)) {
			o.glyphs.add(sh.face(g), sh.id(g), gx + sh.dx(g), sh.dy(g), sh.advance(g), o.fStart[h]);
			gx += sh.advance(g);
		}
		return rtl ? x : x + ew;
	}

	// (piece p's glyphs from...to into the current run, from x in it)
	function glyphsOf(p:Int, from:Int, to:Int, x:Float, expand:Float) {
		var e = c.pieceEntry(p);
		if (e < 0) return;
		var sh = c.shaper, g0 = sh.glyphStart(e), s = c.pieceStart(p), whole = from == s && to == c.pieceEnd(p);
		var glyphs = out.glyphs, each = expand != 0 && justifies(p), rtl = sh.rtl(e);
		for (g in g0...g0 + sh.glyphCount(e)) {
			var cl = s + sh.cluster(g);
			if (!whole && (cl < from || cl >= to)) continue;
			// (justification's share: after each opportunity, before it in a right-to-left word)
			var extra = each && opportunity(cl) ? expand : 0.0;
			if (rtl) x += extra;
			if (sh.id(g) >= 0) glyphs.add(sh.face(g), sh.id(g), x + sh.dx(g), sh.dy(g), sh.advance(g), cl);
			x += sh.advance(g);
			if (!rtl) x += extra;
		}
	}

	// (whether the text of piece i's item on the line, from i to at most last, is plain: words its set's
	// first face shaped in order, no tab, no justification's share)
	function plainFrom(p:Int, i:Int, last:Int):Bool {
		var item = c.pieceItem(i), sh = c.shaper;
		for (k in i...last + 1) {
			var kind = c.pieceKind(k);
			if (c.pieceItem(k) != item || kind == InlineContent.ITEM) break;
			var st = state[k - p];
			if (st == REMOVED) continue;
			var e = c.pieceEntry(k);
			if (kind == InlineContent.TAB || e >= 0 && !sh.plain(e) || st != HANG && expansion != 0 && justifies(k)) return false;
		}
		return true;
	}

	// --- justification ---

	// (the space each justification opportunity is given; its kind: text-justify's)
	var expansion = 0.0;
	var interCharacter = false;
	// (the line's last opportunity, inter-character's: none after it)
	var lastOpportunity = -1;

	// (whether piece p's units take a share)
	inline function justifies(p:Int):Bool {
		var k = c.pieceKind(p);
		return interCharacter ? k == InlineContent.WORD || k == InlineContent.SPACE : k == InlineContent.SPACE;
	}

	// (a unit that takes a share: a space, or with inter-character any cluster's start)
	inline function opportunity(u:Int):Bool
		return u != lastOpportunity && (interCharacter ? c.breakAt(u) & LineBreaks.CLUSTER != 0 : c.text.charCodeAt(u) == 32);

	// (the opportunities among piece p's units from...to)
	function opportunities(p:Int, from:Int, to:Int):Int {
		if (expansion == 0 || !justifies(p)) return 0;
		var n = 0;
		for (u in from...to)
			if (opportunity(u)) n++;
		return n;
	}

	// (a line's opportunities: its pieces' but those that hang, and with
	// inter-character its last cluster's)
	function countOpportunities(p:Int, u:Int, last:Int):Int {
		var e = expansion, n = 0;
		expansion = 1;
		lastOpportunity = -1;
		for (i in p...last + 1) {
			var st = state[i - p];
			if (st == REMOVED || st == HANG || !justifies(i)) continue;
			var from = i == p ? u : c.pieceStart(i), to = i == endP ? endU : c.pieceEnd(i);
			for (v in from...to)
				if (opportunity(v)) {
					n++;
					lastOpportunity = v;
				}
		}
		expansion = e;
		if (!interCharacter) lastOpportunity = -1 else if (n > 0) n--;
		return n;
	}

	// (the hyphen a break after piece p's soft hyphen shows, at x)
	function hyphen(p:Int, x:Float, slot:Int) {
		var item = c.pieceItem(p), e = hyphenEntry(item), f = c.font(item), sh = c.shaper;
		var h = fragment(Hyphen, item, x, sh.width(e), slot);
		out.fStart[h] = out.fEnd[h] = c.pieceEnd(p);
		out.fAscent[h] = c.fonts.ascent(f, exact);
		out.fDescent[h] = c.fonts.descent(f, exact);
		fRise[h] = out.fAscent[h];
		out.fRun[h] = out.glyphs.begin(c.fonts.set(f));
		var gx = 0.0;
		for (g in sh.glyphStart(e)...sh.glyphStart(e) + sh.glyphCount(e)) {
			out.glyphs.add(sh.face(g), sh.id(g), gx + sh.dx(g), sh.dy(g), sh.advance(g), c.pieceEnd(p));
			gx += sh.advance(g);
		}
	}

	function growLines() {
		var o = out, n = o.lTop.length * 2;
		o.lTop = floats(o.lTop, n);
		o.lHeight = floats(o.lHeight, n);
		o.lBaseline = floats(o.lBaseline, n);
		o.lWidth = floats(o.lWidth, n);
		o.lLeft = floats(o.lLeft, n);
		o.lAvail = floats(o.lAvail, n);
		o.lStart = ints(o.lStart, n);
		o.lEnd = ints(o.lEnd, n);
		o.lFirst = ints(o.lFirst, n);
		o.lLast = ints(o.lLast, n);
		o.lFlags = ints(o.lFlags, n);
		o.lPiece = ints(o.lPiece, n);
	}

	function growFragments() {
		var o = out, n = o.fKind.length * 2;
		o.fKind = ints(o.fKind, n);
		o.fX = floats(o.fX, n);
		o.fY = floats(o.fY, n);
		o.fWidth = floats(o.fWidth, n);
		o.fHeight = floats(o.fHeight, n);
		o.fAscent = floats(o.fAscent, n);
		o.fDescent = floats(o.fDescent, n);
		o.fLevel = ints(o.fLevel, n);
		o.fItem = ints(o.fItem, n);
		o.fStart = ints(o.fStart, n);
		o.fEnd = ints(o.fEnd, n);
		o.fRun = ints(o.fRun, n);
		o.fPlain = ints(o.fPlain, n);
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
}
