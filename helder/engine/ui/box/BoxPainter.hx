package helder.engine.ui.box;

import helder.engine.ui.box.Len.Lens;

import helder.core.Bitmap;
import helder.engine.canvas.GlyphText;
import helder.engine.canvas.Glyphs;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.canvas.ShapedRun;
import helder.engine.css.CssTerm;

// Fragments painted on a helder.engine.canvas Painter, in PaintOrder's order:
// backgrounds, shadows and borders of boxes and inline boxes, text and
// its decorations (Text Decoration 3: drawn by every decorating box
// around the text, in its own colour), replaced images, outlines; inside
// the opacity layers, transforms and overflow clips their states say.
class BoxPainter {
	final f:Fragments;
	final order:PaintOrder;
	final image:String->Null<Bitmap>;
	final svg:Null<String->Null<helder.engine.ui.svg.Svg>>;
	final glyphs = new Glyphs();
	// (the states pushed now, innermost last)
	final stack:Array<Int> = [];
	// each glyph's origin on a quarter pixel across and a whole one down, as
	// Skia quantizes subpixel-positioned text (Chromium's), collapsed borders
	// on whole pixels; off for a PDF, whose text and borders keep layout's
	// places (a tie rounds up, float noise aside)
	public var snap = true;
	// a list marker's disc, circle or square drawn as Chromium's shape; off:
	// as its text, the counter style's symbol and suffix (print's, as WeasyPrint's)
	public var shapes = true;
	// the canvas's background: the area it covers (null: the painter's
	// whole) and the box it is positioned in (null: the root's fragment);
	// a page's: its page area, the root's box over all the pages
	public var canvasArea:Null<Array<Float>> = null;
	// whether the root's background is the canvas's (CSS 2.1 §14.2); off: a
	// box of its own (a page's margin box)
	public var propagate = true;
	public var canvasBox:Null<Array<Float>> = null;
	// what is seen (x0, y0, x1, y1 in the painter's units; null: the
	// painter's whole): what is outside it is skipped, as outside the
	// painter (a window's view of a long document)
	public var area:Null<Array<Float>> = null;
	// the glyph runs placed, kept by the fragments' run each was placed from
	// (a view's, for the painters that keep what they are given: UiPainter); null: none kept
	public var placedRuns:Null<PlacedRuns> = null;
	// scroll containers' offsets (x, y) by their element: what they hold
	// moved back by them (PaintOrder.scroller); null: none scrolled
	public var scrolls:Null<haxe.ds.ObjectMap<{}, Array<Float>>> = null;
	// a fixed or sticky box's move (a PaintOrder.MOVER state's), as its scroller is scrolled; null: none moved
	public var moved:Null<Int->Array<Float>> = null;
	// what it paints into layers (a window's): the scroller state whose
	// content alone it paints (0: the document), its scrollers' content met
	// in it handed to held (once a run of their steps, their clip entered)
	// in place of being painted; null: everything here
	public var held:Null<Int->Void> = null;
	public var scope = 0;
	// (inline SVG mutation/restyle epoch when watched by a live DocumentView; -1: unwatched, inline SVGs not cached in ClipMask)
	public var svgEpoch = -1;
	public var svgEpochs:Null<haxe.ds.ObjectMap<helder.engine.dom.Element, Int>> = null;
	// (an element's style as styled now, an inline SVG's shapes': what ClipMask tells their drawing by)
	public var styleOf:Null<helder.engine.dom.Element->Null<BoxStyle>> = null;
	// (each state's scroller: itself or its nearest ancestor that is one, 0 none)
	var owners:Array<Int> = [];
	// (each state's offset from its scrollers, x and y: culling where things are drawn)
	final shifts:Array<Float> = [];

	public function new(fragments:Fragments, order:PaintOrder, image:String->Null<Bitmap>, ?svg:String->Null<helder.engine.ui.svg.Svg>) {
		f = fragments;
		this.order = order;
		this.image = image;
		this.svg = svg;
	}

	public function paint(p:Painter) {
		if (propagate) canvas(p);
		// (what is outside the painter is skipped, but under a transform, or with a shadow or an outline that may reach in;
		// a run of steps whose bounds miss it at once)
		var cull = p.matrix.isIdentity();
		var a = area;
		var ax0 = (a == null ? 0 : a[0]) - MARGIN, ay0 = (a == null ? 0 : a[1]) - MARGIN;
		var ax1 = (a == null ? p.width : a[2]) + MARGIN, ay1 = (a == null ? p.height : a[3]) + MARGIN;
		var shifted = scrolls != null && shift();
		// (into a display list: each flat context's calls a span, copied from the paint before where it is the same)
		var list = spans == null || PaintSpans.off ? null : listOf(p);
		if (list != null) {
			var sum = 0.0;
			if (shifted) for (v in shifts) sum = sum * 31 + v;
			spans.begin(order, list, area, sum, f);
			starts.resize(order.count);
			for (k in 0...order.count) starts[k] = -1;
			var r = order.contexts;
			while (r-- > 0) if (order.contextFlat(r) && order.contextEnd(r) > order.contextStart(r)) starts[order.contextStart(r)] = r;
			open.resize(0);
		} else if (spans != null) spans.none();
		// (runs of steps whose bounds miss what is seen passed over at once: chunks; with spans, a flat context
		// moved by its scrolls (a list's rows out of view))
		var runs = cull && list == null && held == null ? order.chunks() : null;
		var k = 0, run = -1;
		if (held != null) owners = order.ownedStates();
		var alone = held != null && scope != 0 && order.kinds[scope] == PaintOrder.LAYER && order.rects[scope] != null;
		if (scope != 0) {
			// (its scroller's clip and those around it entered where it is held)
			var s = scope;
			while (s != 0) {
				stack.push(s);
				s = order.parents[s];
			}
			stack.reverse();
		}
		cut = clipMask != null && order.hasShaped && cuts(p);
		// (a composited layer's own clip-path: its layer's space is here)
		if (alone) {
			p.save();
			clipTo(p, scope);
		}
		var count = order.count;
		if (to >= 0) {
			k = from;
			count = to;
		} else if (held != null && scope != 0 && order.lifted(scope)) {
			var r = order.contextOf(order.layerFragment[scope]);
			if (r >= 0) {
				k = order.contextStart(r);
				count = order.contextEnd(r);
			}
		}
		// (runs of steps copied from the paint before where they paint the same: PaintSpans; one painted, open to end)
		var caching = list != null && held == null && scope == 0 && to < 0 && !f.hasFirstLine;
		var runStart = -1, runEnd = -1, runI0 = 0, runF0 = 0, runR0 = 0, runWhole = true, runEntered = false;
		while (k < count) {
			if (k == runEnd) {
				spans.keepRun(order, runStart, runEnd, runI0, runF0, runR0, runWhole, runEntered);
				runEnd = -1;
			}
			if (held != null) {
				var c = inner(order.stateOf[k]);
				if (c != scope) {
					k++;
					if (c > 0 && c != run) {
						enter(p, c);
						held(c);
					}
					run = c;
					continue;
				}
				run = -1;
			}
			if (list != null) {
				// (the spans ending here kept; one starting here copied, else begun)
				while (open.length > 0 && open[open.length - 1] <= k) close();
				var r = starts[k];
				// (under a transform its bounds are not where it paints: never culled, its span whole)
				if (r >= 0 && cull && !order.transformed[order.stateOf[k]]) {
					var st = order.stateOf[k];
					if (order.contextMisses(r, shifted ? shifts[2 * st] : 0, shifted ? shifts[2 * st + 1] : 0, ax0, ay0, ax1, ay1)) {
						culled();
						k = order.contextEnd(r);
						continue;
					}
				}
				if (r >= 0) {
					enter(p, order.stateOf[k]);
					var q = spans.before(order, r);
					if (q >= 0 && spans.copy(r, q)) {
						k = order.contextEnd(r);
						continue;
					}
					spans.mark();
					open.push(r);
					open.push(list.markInts());
					open.push(list.markFloats());
					open.push(list.markResources());
					open.push(1);
					open.push(order.contextEnd(r));
				}
			}
			// (a context masked, or clipped to a shape p has no clip for: drawn apart, whole; clipped to nothing: none)
			if (cut && roots[order.stateOf[k]] != 0) {
				var s = roots[order.stateOf[k]], first = k;
				while (first > 0 && roots[order.stateOf[first - 1]] == s) first--;
				while (k < count && roots[order.stateOf[k]] == s) k++;
				if (list != null) culled();
				if (s > 0 && !unseen(s)) {
					enter(p, s);
					clipMask.draw(this, p, s, first, k);
				}
				continue;
			}
			if (caching && runEnd < 0 && copied(k)) {
				var e = runFrom(k, count), q = spans.match(order, k, e);
				// (its state entered where the paint before entered it: a run all culled enters none)
				if (q >= 0 && spans.entered(q)) enter(p, order.stateOf[k]);
				if (q >= 0 && spans.copyRun(q, order, k, e)) {
					k = e;
					continue;
				}
				spans.markRun();
				runStart = k;
				runEnd = e;
				runI0 = list.markInts();
				runF0 = list.markFloats();
				runR0 = list.markResources();
				runWhole = true;
				runEntered = false;
			}
			if (runs != null && k % PaintOrder.CHUNK == 0) {
				var r = Std.int(k / PaintOrder.CHUNK) * 4;
				if (runs[r] > ax1 || runs[r + 1] > ay1 || runs[r + 2] < ax0 || runs[r + 3] < ay0) {
					// (an open run's steps passed over culled, it ended where the chunk goes past it)
					if (runEnd >= 0) {
						runWhole = false;
						if (k + PaintOrder.CHUNK >= runEnd) {
							spans.keepRun(order, runStart, runEnd, runI0, runF0, runR0, false, runEntered);
							runEnd = -1;
						}
					}
					k += PaintOrder.CHUNK;
					continue;
				}
			}
			var id = order.fragments[k], x = order.xs[k], y = order.ys[k];
			k++;
			if (shifted) {
				var st = order.stateOf[k - 1];
				x -= shifts[2 * st];
				y -= shifts[2 * st + 1];
			}
			if (cull && !order.transformed[order.stateOf[k - 1]] && (y > ay1 || x > ax1 || y + f.height(id) < ay0 || x + f.width(id) < ax0)) {
				var st = f.box(id).style, r = st.reach;
				if (r != r) r = st.reach = reach(st);
				if (r == 0 || y - r > ay1 || x - r > ax1 || y + f.height(id) + r < ay0 || x + f.width(id) + r < ax0) {
					if (list != null) culled();
					runWhole = false;
					continue;
				}
			}
			if (shifted) {
				x = order.xs[k - 1];
				y = order.ys[k - 1];
			}
			runEntered = true;
			enter(p, order.stateOf[k - 1]);
			var b = f.box(id), s = b.style;
			switch order.steps[k - 1] {
				case PaintOrder.BACKGROUND:
					if (!s.visible) continue;
					if (f.kind(id) == Fragments.SPAN) span(p, id, x, y) else box(p, id, b, x, y);
				case PaintOrder.TEXT:
					if (s.visible) text(p, id, b, x, y);
				case PaintOrder.BORDERS:
					if (s.visible) collapsed(p, id, b, x, y);
				case PaintOrder.REPLACED:
					if (s.visible && (b.image != null || b.svg != null || b.content != null)) replaced(p, id, b, x, y);
				case PaintOrder.OUTLINE:
					if (s.visible && !(b.kind == Container && (s.part == BoxStyle.COLUMN || s.part == BoxStyle.COLUMN_GROUP))) {
						var w = f.width(id), h = f.height(id);
						if (f.kind(id) == Fragments.SPAN) spanOutline(p, id, b, s, x, y) else Borders.outline(p, s, x, y, w, h);
					}
			}
		}
		if (runEnd >= 0) spans.keepRun(order, runStart, runEnd, runI0, runF0, runR0, runWhole, runEntered);
		if (list != null) while (open.length > 0) close();
		if (spans != null) spans.fresh = false;
		enter(p, scope);
		if (scope != 0) stack.resize(0);
		if (alone) p.restore();
	}

	// clip-path and masks, where a program can show one (ClipMask.use: what links them); null: none drawn
	public static var clipMask:Null<ClipMasks> = null;

	// (each state's context drawn apart: its layer's state; minus it: clipped to nothing; 0: none)
	final roots:Array<Int> = [];
	var cut = false;
	// (the steps it paints, a part of its order's: all below 0)
	var from = 0;
	var to = -1;

	// (a painter of a layer's steps alone, in its space, its scrollers and movers painted in place)
	@:allow(helder.engine.ui.box.ClipMask) function part(st:Int, from:Int, to:Int):BoxPainter {
		var p = new BoxPainter(f, order, image, svg);
		p.snap = snap;
		p.shapes = shapes;
		p.propagate = false;
		p.scrolls = scrolls;
		p.moved = moved;
		p.scope = st;
		p.from = from;
		p.to = to;
		p.svgEpoch = svgEpoch;
		p.svgEpochs = svgEpochs;
		p.styleOf = styleOf;
		return p;
	}

	function shapeOf(st:Int):Null<ClipMasks.ClipShape> {
		var r = order.rects[st];
		return r == null ? null : clipMask.shape(f.box(order.layerFragment[st]).style, r);
	}

	// (a layer at opacity 0, or in one: nothing of it to draw apart; not a composited one's, whose opacity moves
	// with nothing recorded again)
	function unseen(st:Int):Bool {
		while (st != 0) {
			if (order.kinds[st] == PaintOrder.LAYER && order.alphas[st] <= 0 && !order.lifted(st)) return true;
			st = order.parents[st];
		}
		return false;
	}

	// (one drawn apart is clipped there; a GPU-masked layer pushes its mask group here)
	function clipTo(p:Painter, st:Int) {
		if (cut && roots[st] == st) return;
		var ui = Std.downcast(p, UiPainter);
		var gpuMask = clipMask != null && ui != null && ui.canGpuMask() && clipMask.masked(f.box(order.layerFragment[st]).style);
		var c = clipMask == null ? null : shapeOf(st);
		if (c != null && (!gpuMask || clipped(ui, st, c))) p.clip(c.path, c.evenOdd);
		if (gpuMask && !unseen(st)) clipMask.pushMask(this, ui, st);
	}

	// (whether a rounded rectangle b with circular corner radii cr lies wholly inside rounded clip r:
	// its box inside r's, and at each corner either inset past r's corner arc on one axis or rounded at least as much)
	static function insideRounded(r:Array<Float>, b:Array<Float>, cr:Array<Float>):Bool {
		var rx1 = r[0] + r[2], ry1 = r[1] + r[3];
		if (b[0] < r[0] || b[1] < r[1] || b[2] > rx1 || b[3] > ry1) return false;
		var dl = b[0] - r[0], dt = b[1] - r[1], dr = rx1 - b[2], db = ry1 - b[3];
		inline function ok(dx:Float, dy:Float, rx:Float, ry:Float, br:Float):Bool
			return dx >= rx || dy >= ry || (br >= rx && br >= ry);
		return ok(dl, dt, r[4], r[5], cr[0])
			&& ok(dr, dt, r[6], r[7], cr[1])
			&& ok(dr, db, r[8], r[9], cr[2])
			&& ok(dl, db, r[10], r[11], cr[3]);
	}

	// (whether a window's clips cut to a layer's shape: a rectangle or one rounded, not turned; with a rounded clip
	// in it or around it, which a window keeps one of, where one is clear of the other's corners)
	function clipped(ui:UiPainter, st:Int, c:ClipMasks.ClipShape):Bool {
		if (!ui.clipsTo(c)) return false;
		var cr = UiPainter.radiiOf(c.path);
		if (cr == null) return false;
		var b = c.bounds, s = st, moved = false;
		inline function turned(s:Int):Bool
			return order.matrices[s] != null && (Math.abs(order.matrices[s].b) > 1e-6 || Math.abs(order.matrices[s].c) > 1e-6);
		while (s != 0) {
			if (turned(s)) return false;
			if (order.matrices[s] != null) moved = true;
			s = order.parents[s];
			var r = order.rects[s];
			if (order.kinds[s] != PaintOrder.CLIP || r.length <= 4) continue;
			if (moved || order.scrolled[st] || !insideRounded(r, b, cr)) return false;
		}
		var plain = cr[0] == 0 && cr[1] == 0 && cr[2] == 0 && cr[3] == 0;
		for (t in st + 1...order.parents.length) {
			var r = order.rects[t];
			if (order.kinds[t] != PaintOrder.CLIP || r.length <= 4) continue;
			var up = order.parents[t], moved = false;
			while (up > st) {
				if (order.matrices[up] != null || order.scroller[up]) moved = true;
				up = order.parents[up];
			}
			if (up != st) continue;
			if (moved) return false;
			// (either r is wholly inside square b, or b is wholly inside r: Renderer.pushClip keeps the tighter one)
			if (insideRounded(r, b, cr)) continue;
			if (!plain || r[0] < b[0] || r[1] < b[1] || r[0] + r[2] > b[2] || r[1] + r[3] > b[3]) return false;
		}
		return true;
	}

	// (the contexts to draw apart, into roots; false: none. One that holds what a window's host draws itself, a
	// scroller's, mover's or composited layer, a program's content, can't be: clipped to its shape's bounds, its
	// mask left out)
	function cuts(p:Painter):Bool {
		if (!order.hasShaped) return false;
		var n = order.parents.length, any = false;
		for (s in 1...n) if (order.kinds[s] == PaintOrder.LAYER && order.rects[s] != null) any = true;
		if (!any) return false;
		roots.resize(n);
		for (s in 0...n) roots[s] = 0;
		var ui = Std.downcast(p, UiPainter), hosted = [for (_ in 0...n) false];
		function host(s:Int)
			while (s != 0 && !hosted[s]) {
				hosted[s] = true;
				s = order.parents[s];
			}
		if (held != null) for (s in 1...n) if (order.scroller[s] || order.kinds[s] == PaintOrder.MOVER || order.lifted(s)) host(order.parents[s]);
		if (ui != null) for (k in 0...order.count) if (order.steps[k] == PaintOrder.REPLACED && f.box(order.fragments[k]).content != null) host(order.stateOf[k]);
		var gpuMask = ui != null && ui.canGpuMask();
		any = false;
		for (s in 1...n) {
			roots[s] = roots[order.parents[s]];
			// (around what it paints, a part's own or a layer's: applied there)
			if (stack.contains(s) && !(held != null && s == scope)) roots[s] = 0;
			else if (roots[s] == 0 && order.kinds[s] == PaintOrder.LAYER && order.rects[s] != null && !(held != null && s != scope && order.lifted(s))) {
				var c = shapeOf(s);
				if (c != null && (c.bounds[2] <= c.bounds[0] || c.bounds[3] <= c.bounds[1])) roots[s] = -s;
				else {
					var layerBox = f.box(order.layerFragment[s]), layerStyle = layerBox.style;
					var isBlurred = layerStyle.filtered && layerStyle.rare.blur > 0 && !Borders.fastBlur(layerBox, layerStyle);
					var isMasked = clipMask.masked(layerStyle);
					if (!hosted[s] && (isBlurred || !(isMasked && gpuMask) && (isMasked || c != null && ui != null && !clipped(ui, s, c)))) roots[s] = s;
				}
			}
			if (roots[s] != 0) any = true;
		}
		return any;
	}

	// (the scroller held in scope that a state is in: scope, its content's
	// own; -1: not in scope)
	function inner(st:Int):Int {
		var c = owners[st];
		while (c != scope) {
			if (c == 0) return -1;
			var up = owners[order.parents[c]];
			if (up == scope) return c;
			c = up;
		}
		return scope;
	}

	// (an inline box split over lines: one outline around all its fragments in its block, as Chromium draws it, by
	// the first; a solid one's the union of their rectangles' rings)
	function spanOutline(p:Painter, id:Int, b:Box, s:BoxStyle, x:Float, y:Float) {
		var st = s.outlineStyle;
		if (st == "none" || st == "" || s.outlineWidth <= 0) return;
		var block = f.parent(id);
		while (block >= 0 && f.kind(block) != Fragments.BOX) block = f.parent(block);
		var parts:Array<Int> = [];
		function find(n:Int) {
			var k = f.first(n);
			while (k >= 0) {
				if (f.box(k) == b && f.kind(k) == Fragments.SPAN) parts.push(k) else if (f.kind(k) != Fragments.BOX) find(k);
				k = f.next(k);
			}
		}
		if (block >= 0) find(block);
		if (parts.length < 2 || st != "solid" && st != "auto") {
			Borders.outline(p, s, x, y, f.width(id), f.height(id));
			return;
		}
		if (parts[0] != id) return;
		var at = f.absolute(id), dx = x - at.x, dy = y - at.y, ow = s.outlineWidth, off = s.outlineOffset;
		var k = Borders.grid(p), outer = new Path(), inner = new Path();
		for (q in parts) {
			var a = f.absolute(q);
			var x0 = Borders.at(a.x + dx, k), y0 = Borders.at(a.y + dy, k), x1 = Borders.at(a.x + dx + f.width(q), k), y1 = Borders.at(a.y + dy + f.height(q), k);
			outer.rect(x0 - off - ow, y0 - off - ow, x1 - x0 + 2 * (off + ow), y1 - y0 + 2 * (off + ow));
			inner.rect(x0 - off, y0 - off, x1 - x0 + 2 * off, y1 - y0 + 2 * off);
		}
		var ring = helder.engine.canvas.PathOps.difference(helder.engine.canvas.PathOps.simplify(outer), helder.engine.canvas.PathOps.simplify(inner));
		p.fill(ring, Paint.solid(s.outlineColor));
	}

	static inline var MARGIN = 64;

	// the spans of what it paints into a display list, kept for the next paint (null: none)
	public var spans:Null<PaintSpans> = null;
	// (each step's flat context starting there, -1 none; the spans open: record, ints, floats, resources, whether
	// no step was culled, end)
	final starts:Array<Int> = [];
	final open:Array<Int> = [];

	// (whether step k's paint may be copied: not replaced content, whose pixels change with no style changed, nor a
	// table's collapsed borders or a track's background, its cells' places', nor what a clip mask cuts)
	inline function copied(k:Int):Bool {
		var s = order.steps[k], part = f.box(order.fragments[k]).style.part;
		return s != PaintOrder.REPLACED && s != PaintOrder.BORDERS && !(cut && roots[order.stateOf[k]] != 0)
			&& part != BoxStyle.ROW && part != BoxStyle.ROW_GROUP && part != BoxStyle.COLUMN && part != BoxStyle.COLUMN_GROUP;
	}

	// (where the run from k ends: at another state, a flat context's start or end, a step never copied, or after a
	// fragment whose id says so, one in sixteen: the same cuts where a part before them changed)
	function runFrom(k:Int, count:Int):Int {
		var st = order.stateOf[k], stop = open.length > 0 ? open[open.length - 1] : count, e = k + 1;
		if (stop > count) stop = count;
		while (e < stop && e - k < 256 && order.stateOf[e] == st && starts[e] < 0 && copied(e)) {
			var id = order.fragments[e - 1];
			// (Fibonacci hashing's top four bits: ids a step's kind apart cut as often as any)
			if ((id * -1640531535) >>> 28 == 0) break;
			e++;
		}
		return e;
	}

	// (the innermost open span kept)
	function close() {
		var n = open.length;
		spans.keep(open[n - 6], open[n - 5], open[n - 4], open[n - 3], open[n - 2] == 1);
		open.resize(n - 6);
	}

	// (a step culled: the spans open hold less than their steps)
	inline function culled() {
		var k = open.length - 2;
		while (k >= 0) {
			open[k] = 0;
			k -= 6;
		}
	}

	// (the display list a painter records into: helder.engine.ui's)
	static function listOf(p:Painter):Null<helder.engine.ui.draw.DisplayList> {
		if (!Std.isOfType(p, UiPainter)) return null;
		var c = @:privateAccess (cast p : UiPainter).canvas;
		return Std.isOfType(c, helder.engine.ui.draw.DisplayList) ? cast c : null;
	}

	// (each state's offset from the scrollers around it; false: none scrolled)
	function shift():Bool {
		var any = false, n = order.parents.length;
		shifts.resize(2 * n);
		shifts[0] = shifts[1] = 0;
		for (s in 1...n) {
			var p = order.parents[s], dx = shifts[2 * p], dy = shifts[2 * p + 1];
			if (order.scroller[s]) {
				var o = scrolls.get(Box.scrollKey(f.box(order.layerFragment[s])));
				if (o != null) {
					dx += o[0];
					dy += o[1];
					any = true;
				}
			}
			if (order.kinds[s] == PaintOrder.MOVER && moved != null) {
				var o = moved(s);
				dx -= o[0];
				dy -= o[1];
				any = true;
			}
			shifts[2 * s] = dx;
			shifts[2 * s + 1] = dy;
		}
		return any;
	}

	// (how far past its border box a box paints: its shadows' and its outline's reach)
	@:allow(helder.engine.ui.box.PaintOrder, helder.engine.ui.box.Fragments) static function reach(s:BoxStyle):Float {
		var r = 0.0;
		var st = s.outlineStyle;
		if (st != "none" && st != "") r = s.outlineWidth + Math.abs(s.outlineOffset);
		var list = s.shadows;
		if (list != null) for (one in list) {
			var sum = 0.0;
			for (v in one.lengths) sum += Math.abs(v);
			r = Math.max(r, sum * 2);
		}
		if (s.filtered) r = Math.max(r, s.rare.blur * 3);
		return r;
	}

	// (the painter's state made the step's: layers and clips left and entered)
	final path:Array<Int> = [];
	final layerBox:Array<Float> = [0, 0, 0, 0];

	function enter(p:Painter, st:Int) {
		if (st == (stack.length == 0 ? 0 : stack[stack.length - 1])) return;
		var path = path;
		path.resize(0);
		var s = st;
		while (s != 0) {
			path.push(s);
			s = order.parents[s];
		}
		path.reverse();
		var common = 0;
		while (common < stack.length && common < path.length && stack[common] == path[common]) common++;
		while (stack.length > common) {
			stack.pop();
			p.restore();
		}
		for (k in common...path.length) {
			var s = path[k];
			stack.push(s);
			switch order.kinds[s] {
				case PaintOrder.LAYER if (held != null && order.lifted(s)):
					// (a composited layer held: the host draws its layer at its opacity and transform now)
					p.save();
				case PaintOrder.LAYER:
					var m = order.matrices[s];
					var lf = order.layerFragment[s];
					var lb = lf >= 0 ? f.box(lf) : null;
					var blendMode = lb != null && lb.style.blends ? helder.engine.ui.draw.BackdropFilterPass.blendCodeOf(lb.style.rare.mixBlendMode) : -1;
					var isolated = lb != null && lb.style.isolated;
					if (blendMode >= 0 || isolated) {
						if (Std.isOfType(p, UiPainter)) {
							var x0 = 0.0, y0 = 0.0, x1 = 0.0, y1 = 0.0;
							if (order.liftedBounds(s, layerBox)) {
								x0 = layerBox[0];
								y0 = layerBox[1];
								x1 = layerBox[2];
								y1 = layerBox[3];
								if (m != null) {
									var bx0 = Math.POSITIVE_INFINITY, by0 = bx0, bx1 = Math.NEGATIVE_INFINITY, by1 = bx1;
									for (c in 0...4) {
										var cx = c & 1 == 0 ? x0 : x1, cy = c < 2 ? y0 : y1;
										var px = m.a * cx + m.c * cy + m.e, py = m.b * cx + m.d * cy + m.f;
										if (px < bx0) bx0 = px;
										if (py < by0) by0 = py;
										if (px > bx1) bx1 = px;
										if (py > by1) by1 = py;
									}
									x0 = bx0;
									y0 = by0;
									x1 = bx1;
									y1 = by1;
								}
							}
							(cast p : UiPainter).saveBlendLayer(blendMode, order.alphas[s], x0, y0, x1, y1);
						} else {
							p.saveLayer(order.alphas[s], blendMode >= 0 ? helder.engine.ui.draw.BackdropFilterPass.blenderOf(blendMode) : null);
						}
					} else if (order.alphas[s] < 1) {
						if (Std.isOfType(p, UiPainter) && order.liftedBounds(s, layerBox)) {
							var x0 = layerBox[0], y0 = layerBox[1], x1 = layerBox[2], y1 = layerBox[3];
							if (m != null) {
								var bx0 = Math.POSITIVE_INFINITY, by0 = bx0, bx1 = Math.NEGATIVE_INFINITY, by1 = bx1;
								for (c in 0...4) {
									var cx = c & 1 == 0 ? x0 : x1, cy = c < 2 ? y0 : y1;
									var px = m.a * cx + m.c * cy + m.e, py = m.b * cx + m.d * cy + m.f;
									if (px < bx0) bx0 = px;
									if (py < by0) by0 = py;
									if (px > bx1) bx1 = px;
									if (py > by1) by1 = py;
								}
								x0 = bx0;
								y0 = by0;
								x1 = bx1;
								y1 = by1;
							}
							(cast p : UiPainter).saveLayerBounds(order.alphas[s], x0, y0, x1, y1);
						} else
							p.saveLayer(order.alphas[s]);
					} else p.save();
					if (m != null) p.transform(m.a, m.b, m.c, m.d, m.e, m.f);
					if (order.rects[s] != null) clipTo(p, s);
				case PaintOrder.MOVER:
					// (a fixed or sticky box moved by its scroller's offset; held, the host draws its layer moved)
					p.save();
					if (moved != null) {
						var o = moved(s);
						p.translate(o[0], o[1]);
					}
				case _:
					p.save();
					var r = order.rects[s];
					var clip = new Path();
					var k = Borders.grid(p), cx = Borders.at(r[0], k), cy = Borders.at(r[1], k);
					Borders.rect(clip, cx, cy, Borders.at(r[0] + r[2], k) - cx, Borders.at(r[1] + r[3], k) - cy, r.length > 4 ? r.slice(4) : null);
					p.clip(clip);
					if (order.scroller[s] && scrolls != null) {
						var o = scrolls.get(Box.scrollKey(f.box(order.layerFragment[s])));
						if (o != null) p.translate(-o[0], -o[1]);
					}
			}
		}
	}

	function box(p:Painter, id:Int, b:Box, x:Float, y:Float) {
		if (b.kind == TableWrapper) return;
		var s = b.style, w = f.width(id), h = f.height(id);
		// (an empty cell's, under empty-cells: hide in the separated borders model: nothing, §17.6.1.1)
		if (b.flags & (Box.EMPTY | Box.COLLAPSED) == Box.EMPTY && s.rare.emptyCells == "hide") return;
		var part = s.part;
		// (a plain colour blurred takes the fast SDF path; elements with children/borders/backgrounds blur offscreen via ClipMask)
		if (Borders.fastBlur(b, s) && Borders.blur(p, s, x, y, w, h)) return;
		Borders.shadows(p, s, x, y, w, h, false);
		var track = part == BoxStyle.ROW || part == BoxStyle.ROW_GROUP || part == BoxStyle.COLUMN || part == BoxStyle.COLUMN_GROUP;
		var cells = track ? gridCells(id, b, x, y, w, h, Borders.grid(p)) : null;
		// (the cells that start in it and span out of it: its background over all of each, placed as in it)
		var spans = track ? spanning(id, b, x, y, w, h, part == BoxStyle.ROW || part == BoxStyle.ROW_GROUP) : null;
		var area:Null<Array<Float>> = null;
		if (spans != null) {
			if (cells == null) (cells = new Path()).rect(x, y, w, h);
			area = [x, y, w, h];
			for (c in spans) {
				cells.rect(c[0], c[1], c[2], c[3]);
				var x1 = Math.max(area[0] + area[2], c[0] + c[2]), y1 = Math.max(area[1] + area[3], c[1] + c[3]);
				area[0] = Math.min(area[0], c[0]);
				area[1] = Math.min(area[1], c[1]);
				area[2] = x1 - area[0];
				area[3] = y1 - area[1];
			}
		}
		if (cells != null) {
			p.save();
			p.clip(cells);
		}
		// (a block's fragment in a fragmentainer: its start or end in another, box-decoration-break: slice)
		var noTop = f.start(id) == Box.NO_START, noBottom = f.end(id) == Box.NO_END;
		if (s.hasBackdrop && s.rare.backdropFilter != null) {
			var radii = Borders.radii(s, w, h);
			// (a static musl Linux build links no GPU: GL needs glibc's libEGL)
			#if !(helder.os == "linux" && hxmc.libc != "glibc")
			if (Std.isOfType(p, UiPainter)) {
				var ui:UiPainter = cast p;
				var corners = radii != null ? new helder.engine.ui.Corners(radii[0], radii[2], radii[4], radii[6]) : null;
				helder.engine.ui.draw.BackdropFilterPass.of(b).draw(ui.canvas, s.rare.backdropFilter, x, y, w, h, 0, corners);
			} else
			#end
			{
				helder.engine.ui.draw.BackdropFilterPass.paintCpu(p, s.rare.backdropFilter, x, y, w, h, radii);
			}
		}
		if (b != order.canvas || !propagate)
			Backgrounds.paint(p, s, x, y, w, h, image, area, false, false, noTop, noBottom, svg, b.cellBorders, b.cellBorders == null || part != 0);
		if (cells != null) p.restore();
		Borders.shadows(p, s, x, y, w, h, true);
		// (rows, columns and their groups have no borders of their own but collapsed; collapsed ones are the table's)
		if (b.flags & Box.COLLAPSED == 0 && (part == 0 || part == BoxStyle.CELL || part == BoxStyle.CAPTION))
			Borders.paint(p, s, x, y, w, h, false, false, noTop, noBottom);
		if (s.multicol) paintColumnRules(p, b, s, x, y);
		if (framesetBorders != null && b.flags & Box.FRAMESET != 0) framesetBorders(p, b, x, y, w, h);
	}

	static function paintColumnRules(p:Painter, b:Box, s:BoxStyle, x:Float, y:Float) {
		var rules = helder.engine.ui.flow.MulticolFlow.rulesOf(b);
		if (rules == null || rules.length == 0) return;
		var r = s.rare;
		var rw = r.columnRuleWidth;
		var col = r.columnRuleColor;
		if (rw <= 0 || ((col >>> 24) & 255) == 0) return;
		var style = r.columnRuleStyle;
		var paint = new Paint();
		paint.color = col;
		var i = 0;
		while (i + 2 < rules.length) {
			var rx = x + rules[i], ry0 = y + rules[i + 1], ry1 = y + rules[i + 2];
			var rh = ry1 - ry0;
			if (rh > 0) {
				switch style {
					case "double" if (rw >= 3):
						var third = rw / 3;
						var p1 = new Path();
						p1.rect(rx - rw * 0.5, ry0, third, rh);
						p.fill(p1, paint);
						var p2 = new Path();
						p2.rect(rx + rw * 0.5 - third, ry0, third, rh);
						p.fill(p2, paint);
					case "dashed" | "dotted":
						var dash = style == "dotted" ? rw : rw * 3;
						var gap = style == "dotted" ? rw : rw * 2;
						var cy = ry0;
						var path = new Path();
						while (cy < ry1) {
							var seg = Math.min(dash, ry1 - cy);
							path.rect(rx - rw * 0.5, cy, rw, seg);
							cy += dash + gap;
						}
						p.fill(path, paint);
					case _:
						var path = new Path();
						path.rect(rx - rw * 0.5, ry0, rw, rh);
						p.fill(path, paint);
				}
			}
			i += 3;
		}
	}

	// (the table's cells that start in a row's, column's or group's rectangle (a row's: down; a column's: across,
	// from the right in a right-to-left table) and reach out of it: their rectangles; null: none)
	function spanning(id:Int, b:Box, x:Float, y:Float, w:Float, h:Float, row:Bool):Null<Array<Array<Float>>> {
		var t = b.parent;
		while (t != null && !(t.kind == Container && t.style.inner == BoxStyle.TABLE)) t = t.parent;
		var k = id;
		while (k >= 0 && f.box(k) != t) k = f.parent(k);
		if (t == null || k < 0) return null;
		var out:Null<Array<Array<Float>>> = null, rtl = t.style.rtl, e = 0.01;
		function walk(n:Int) {
			var c = f.first(n);
			while (c >= 0) {
				if (f.box(c).style.part == BoxStyle.CELL) {
					var a = f.absolute(c), cw = f.width(c), ch = f.height(c);
					var starts = row ? a.y >= y - e && a.y < y + h - e && a.x < x + w && a.x + cw > x
						: (rtl ? a.x + cw > x + e && a.x + cw <= x + w + e : a.x >= x - e && a.x < x + w - e) && a.y < y + h && a.y + ch > y;
					var out_ = row ? a.y + ch > y + h + e : a.x < x - e || a.x + cw > x + w + e;
					if (starts && out_) (out ??= []).push([a.x, a.y, cw, ch]);
				} else
					walk(c);
				c = f.next(c);
			}
		}
		walk(k);
		return out;
	}

	// (a row's, column's or group's background shows in its cells, not in the spacing between them, §17.5.1:
	// the grid's cells under its rectangle; null where there is no spacing)
	function gridCells(id:Int, b:Box, x:Float, y:Float, w:Float, h:Float, unit:Float):Null<Path> {
		var t = b.parent;
		while (t != null && !(t.kind == Container && t.style.inner == BoxStyle.TABLE)) t = t.parent;
		// (the table's fragment around this one: its grid)
		var k = id;
		while (k >= 0 && f.box(k) != t) k = f.parent(k);
		var g = t == null ? null : TableGrid.of(t.table, k);
		if (g == null || g.spacing == 0 || g.fragment < 0) return null;
		var o = f.absolute(g.fragment);
		var path = new Path();
		for (r in 0...g.rows) for (c in 0...g.columns) {
			if (g.hides(r)) continue;
			var cx = o.x + g.x[c], cy = o.y + g.y[r];
			if (cx + g.widths[c] <= x || cx >= x + w || cy + g.heights[r] <= y || cy >= y + h) continue;
			var x0 = Borders.at(cx, unit), y0 = Borders.at(cy, unit);
			path.rect(x0, y0, Borders.at(cx + g.widths[c], unit) - x0, Borders.at(cy + g.heights[r], unit) - y0);
		}
		return path;
	}

	function collapsed(p:Painter, id:Int, b:Box, x:Float, y:Float) {
		if (collapsedBorders == null) return;
		var g = TableGrid.of(b.table, id);
		if (g != null && g.collapse) collapsedBorders(p, g, x, y, snap);
	}

	// (a table's collapsed borders: CollapsedBorders', set where tables are laid out, TableFlow's)
	@:noCompletion public static var collapsedBorders:Null<(Painter, TableGrid, Float, Float, Bool) -> Void> = null;
	// (a frameset's dividers: FramesetFlow's, installed by HtmlOpen.use() and Contexts.all())
	@:noCompletion public static var framesetBorders:Null<(Painter, Box, Float, Float, Float, Float) -> Void> = null;
	// (GPU-accelerated page <canvas> painter, installed lazily by CanvasGpu.enable())
	@:noCompletion public static var paintCanvas:Null<(Painter, Box, Float, Float, Float, Float) -> Bool> = null;

	// (the canvas's background, the root's or body's, CSS 2.1 §14.2: under everything, over the whole canvas)
	function canvas(p:Painter) {
		var b = order.canvas;
		if (b == null || !b.style.visible) return;
		for (k in 0...order.count) if (f.box(order.fragments[k]) == b && order.steps[k] == PaintOrder.BACKGROUND) {
			var id = order.fragments[k];
			// (the body's placed as if it were the root's, Backgrounds 3 §2.11.2)
			var r = order.root, body = r >= 0 && f.box(r) != b;
			var at = canvasBox ?? (body ? [order.rootX, order.rootY, f.width(r), f.height(r)] : [order.xs[k], order.ys[k], f.width(id), f.height(id)]);
			// (the root's padding box its positioning area: the body's borders, which painting takes off, the root's instead)
			if (body && canvasBox == null) {
				var rb = f.box(r).style.model().border, bb = b.style.model().border;
				at[0] += rb[3] - bb[3];
				at[1] += rb[0] - bb[0];
				at[2] -= rb[1] + rb[3] - bb[1] - bb[3];
				at[3] -= rb[0] + rb[2] - bb[0] - bb[2];
			}
			Backgrounds.paint(p, b.style, at[0], at[1], at[2], at[3], image, canvasArea ?? [0.0, 0.0, p.width * 1.0, p.height * 1.0], false, false, false, false, svg);
			return;
		}
	}

	function span(p:Painter, id:Int, x:Float, y:Float) {
		var b = f.box(id), s = b.style, w = f.width(id), h = f.height(id);
		// (a split span's missing start and end edges: its right and left in right-to-left text)
		var noStart = f.start(id) == Box.NO_START, noEnd = f.end(id) == Box.NO_END;
		var noLeft = s.rtl ? noEnd : noStart, noRight = s.rtl ? noStart : noEnd;
		Backgrounds.paint(p, s, x, y, w, h, image, null, noLeft, noRight, false, false, svg);
		Borders.paint(p, s, x, y, w, h, noLeft, noRight);
	}

	function replaced(p:Painter, id:Int, b:Box, x:Float, y:Float) {
		var s = b.style.model();
		var cw = f.width(id);
		var pl = Lens.resolve(s.padding[3], cw, 0), pt = Lens.resolve(s.padding[0], cw, 0);
		var pr = Lens.resolve(s.padding[1], cw, 0), pb = Lens.resolve(s.padding[2], cw, 0);
		var dx = x + s.border[3] + pl, dy = y + s.border[0] + pt;
		var dw = f.width(id) - s.border[1] - s.border[3] - pl - pr, dh = f.height(id) - s.border[0] - s.border[2] - pt - pb;
		if (dw <= 0 || dh <= 0) return;
		var k = Borders.grid(p), x0 = Borders.at(dx, k), y0 = Borders.at(dy, k), x1 = Borders.at(dx + dw, k), y1 = Borders.at(dy + dh, k);
		if (b.content != null) {
			b.content.paint(p, x0, y0, x1 - x0, y1 - y0);
			return;
		}
		// (an SVG as its paths, on whole pixels as an image is: an image's in black, its own document's colour; an inline one's paint is the cascade's)
		if (b.svg != null) {
			var own = b.flags & Box.INLINE_SVG != 0;
			BoxImages.draw(b.svg, p, x0, y0, x1 - x0, y1 - y0, own ? b.style.text.colour : 0xFF000000);
			return;
		}
		if (paintCanvas != null && paintCanvas(p, b, x0, y0, x1 - x0, y1 - y0)) return;
		var img = b.image;
		// (not decoded yet: its box empty till it is, ImageDecodes)
		if (img == null || ImageDecodes.pending(img)) return;
		var bw = x1 - x0, bh = y1 - y0;
		var fit = b.style.objectFit;
		if (fit == "fill" || fit == "" || img.width <= 0 || img.height <= 0) {
			p.drawImage(img, 0, 0, img.width, img.height, x0, y0, bw, bh, PLAIN, true);
			return;
		}
		var iw:Float = img.width, ih:Float = img.height;
		var sc = switch fit {
			case "contain": Math.min(bw / iw, bh / ih);
			case "cover": Math.max(bw / iw, bh / ih);
			case "none": 1.0;
			case "scale-down": Math.min(1.0, Math.min(bw / iw, bh / ih));
			case _: 0.0;
		};
		if (sc <= 0) {
			p.drawImage(img, 0, 0, img.width, img.height, x0, y0, bw, bh, PLAIN, true);
			return;
		}
		var rw = iw * sc, rh = ih * sc;
		var rx = x0 + (bw - rw) * 0.5, ry = y0 + (bh - rh) * 0.5;
		var sx = 0.0, sy = 0.0, sw = iw, sh = ih;
		var dx = rx, dy = ry, dw = rw, dh = rh;
		if (rw > bw + 0.5) {
			sx = (x0 - rx) / sc;
			sw = bw / sc;
			dx = x0;
			dw = bw;
		}
		if (rh > bh + 0.5) {
			sy = (y0 - ry) / sc;
			sh = bh / sc;
			dy = y0;
			dh = bh;
		}
		p.drawImage(img, sx, sy, sw, sh, dx, dy, dw, dh, PLAIN, true);
	}

	static final PLAIN = new Paint();

	// (a list marker's disc, circle or square: laid out as its text, drawn as
	// Chromium draws it, a shape of the font's ascent a: two thirds of it
	// halved, three halves of the rest below the text's top; at the text's
	// start inside its item, in the marker's span outside)
	function symbol(p:Painter, id:Int, b:Box, run:ShapedRun, x:Float, baseline:Float, color:Int):Bool {
		// (the text's box: the marker's, or its text's)
		var marker = b.kind == Text ? b.parent : b;
		if (!shapes || !b.markerPseudo() || marker == null || !marker.markerPseudo() || run.text == null) return false;
		var symbol = marker.markerSymbol();
		if (symbol == null || StringTools.trim(run.shown()) != symbol) return false;
		if (color >>> 24 == 0) return true;
		var a = Math.round(FontMatch.ascent(run.face, run.size)), offset = Std.int(a * 2 / 3), size = Std.int((offset + 1) / 2);
		var span = f.parent(id);
		var px = marker.flags & Box.OUTSIDE != 0 && span >= 0 && f.kind(span) == Fragments.SPAN ? x - f.x(id) + 1 : x;
		var x0 = Math.round(px), y0 = Math.round(baseline) - a + Std.int(3 * (a - offset) / 2);
		var path = new Path();
		switch symbol {
			case "\u25A0":
				path.rect(x0, y0, size, size);
				p.fill(path, Paint.solid(color));
			case "\u25E6":
				path.ellipse(x0 + size / 2, y0 + size / 2, size / 2 - 0.5, size / 2 - 0.5, 0, 0, 2 * Math.PI);
				p.stroke(path, new helder.engine.canvas.Stroke(), Paint.solid(color));
			case _:
				path.ellipse(x0 + size / 2, y0 + size / 2, size / 2, size / 2, 0, 0, 2 * Math.PI);
				p.fill(path, Paint.solid(color));
		}
		return true;
	}

	// (a text on the first line of a block with a ::first-line colour, its own colour the block's (inherited, not an
	// inline's): that colour; the first line of a block's first child block is the block's too, and of a float's in it)
	function firstLine(id:Int, b:Box):Null<Int> {
		var owner = lineOwner(id);
		return owner == null ? null : b.style.text.colour == owner.style.text.colour ? owner.firstLineColor : null;
	}

	// (the block whose ::first-line a text fragment is on: its own first line's, or an ancestor's it is the first of)
	function lineOwner(id:Int):Null<Box> {
		if (!f.hasFirstLine) return null;
		var line = f.parent(id);
		while (line >= 0 && f.kind(line) != Fragments.LINE) line = f.parent(line);
		if (line < 0) return null;
		var k = line, block = f.parent(line);
		while (block >= 0) {
			// (the first line of this block: no line or block before it)
			var c = f.first(block);
			while (c >= 0 && c != k && f.kind(c) != Fragments.LINE && f.kind(c) != Fragments.BOX) c = f.next(c);
			while (c >= 0 && c != k && f.kind(c) == Fragments.BOX && (f.box(c).floating || f.box(c).absolute)) {
				c = f.next(c);
				while (c >= 0 && c != k && f.kind(c) != Fragments.LINE && f.kind(c) != Fragments.BOX) c = f.next(c);
			}
			if (c != k || f.start(block) == Box.NO_START) return null;
			var owner = f.box(block);
			if (owner.firstLine != null) return owner;
			// (a float in its first line's inline content is on that line, its text the line's)
			if (owner.kind != Block || owner.floating && (owner.parent == null || owner.parent.kind != Inline) || owner.absolute) return null;
			k = block;
			block = f.parent(block);
		}
		return null;
	}

	function text(p:Painter, id:Int, b:Box, x:Float, y:Float) {
		var r = f.run(id);
		if (r < 0) return;
		var s = b.style;
		var baseline = y + f.baseline(id);
		var owner = lineOwner(id);
		var color = owner != null && s.text.colour == owner.style.text.colour ? owner.firstLineColor : s.text.colour;
		// (fast path: direct lazy text on UiPainter, skipping ShapedRun allocation and cluster-end computation)
		if (r < f.runs.length && f.runs[r] == null && r < f.lazyContent.length && f.lazyContent[r] != null && !b.markerPseudo() && Std.isOfType(p, UiPainter)) {
			var fonts = f.lazyFonts[r];
			var face = fonts.first;
			var synthBold = fonts.bold && (face == fonts.primary || face.weight < 600);
			if (!synthBold) {
				var runSize = fonts.sizeOf(face);
				var decorations = decorating(b);
				var lineStyle = owner == null ? null : owner.firstLine;
				if (lineStyle != null && !lineStyle.decorates()) lineStyle = null;
				var lineBaseline = decorations.length > 0 || lineStyle != null ? lineBaselineOf(id, y) : baseline;
				inline function at(d:Box):Float
					return d.kind == Inline ? baseline - FontMatch.ascent(face, runSize) + FontMatch.ascent(face, d.style.text.size) : lineBaseline;
				inline function size(d:Box):Float
					return d.style.text.size;
				for (d in decorations) decorate(p, d.style, face, size(d), x, at(d), f.width(id), false);
				if (lineStyle != null) decorate(p, lineStyle, face, lineStyle.text.size, x, lineBaseline, f.width(id), false);
				if (color >>> 24 != 0) (cast p : UiPainter).runLazyText(f, r, x, baseline, snap, color);
				for (d in decorations) decorate(p, d.style, face, size(d), x, at(d), f.width(id), true);
				if (lineStyle != null) decorate(p, lineStyle, face, lineStyle.text.size, x, lineBaseline, f.width(id), true);
				return;
			}
		}
		var run = f.glyphs(id);
		if (run == null) return;
		if (symbol(p, id, b, run, x, baseline, color)) return;
		var decorations = decorating(b);
		// (a ::first-line's own decorations on its line's text, as an inline box's around it, at the line's baseline)
		var lineStyle = owner == null ? null : owner.firstLine;
		if (lineStyle != null && !lineStyle.decorates()) lineStyle = null;
		// (a block's decorations at its line's baseline in its own font's size, whatever the text's vertical-align, Text
		// Decoration 3 §2: the line's, an inline's at the text's)
		var lineBaseline = decorations.length > 0 || lineStyle != null ? lineBaselineOf(id, y) : baseline;
		// (an inline's in its own font's size, from the text's top as if its ascent were the inline's, as Chromium's)
		inline function at(d:Box):Float
			return d.kind == Inline ? baseline - FontMatch.ascent(run.face, run.size) + FontMatch.ascent(run.face, d.style.text.size) : lineBaseline;
		inline function size(d:Box):Float
			return d.style.text.size;
		// (underlines and overlines under the text, line-throughs over it)
		for (d in decorations) decorate(p, d.style, run.face, size(d), x, at(d), f.width(id), false);
		if (lineStyle != null) decorate(p, lineStyle, run.face, lineStyle.text.size, x, lineBaseline, f.width(id), false);
		// (a painter that draws the run where it is placed: nothing copied here)
		if (color >>> 24 != 0 && Std.isOfType(p, RunText) && (cast p : RunText).runText(run, x, baseline, snap, Paint.solid(color))) {} else if (color >>> 24 != 0) {
			// (placed before at the same place: the same, a window's repaint allocating none)
			var placed = placedRuns != null && placedRuns.runs[r] != null && placedRuns.xs[r] == x && placedRuns.ys[r] == baseline && placedRuns.snapped[r] == snap ? placedRuns.runs[r] : null;
			if (placed != null) placedRuns.touch(r);
			if (placed == null) {
				placed = new ShapedRun(run.face, run.size);
				placed.text = run.text;
				placed.skew = run.skew;
				placed.bold = run.bold;
				placed.palette = run.palette;
				for (k in 0...run.count) {
					var gx = x + run.x(k), gy = baseline + run.y(k);
					placed.push(run.id(k), snap ? Math.floor(gx * 4 + 0.5 + 1e-3) / 4 : gx, snap ? Math.round(gy) : gy, run.start(k), run.end(k));
				}
				if (placedRuns != null) placedRuns.keep(r, placed, x, baseline, snap);
			}
			var paint = Paint.solid(color);
			// (synthesized bold: outlines filled and stroked, not text a painter keeps)
			// (colour glyphs drawn as their paints; a painter that keeps text, a PDF, draws them itself)
			if (placed.bold > 0) {
				glyphs.path.clear();
				glyphs.addRun(placed);
				if (!glyphs.path.isEmpty()) {
					p.fill(glyphs.path, paint);
					p.stroke(glyphs.path, new helder.engine.canvas.Stroke(placed.bold), paint);
				}
			} else if (!Std.isOfType(p, GlyphText) || !(cast p : GlyphText).glyphText(placed, paint)) {
				// (each glyph filled on its own, as Skia blends each glyph's mask: where two overlap, as across runs)
				if (colours != null) colours(p, glyphs, placed, paint) else for (k in 0...placed.count) {
					glyphs.path.clear();
					glyphs.addGlyph(placed, k);
					if (!glyphs.path.isEmpty()) p.fill(glyphs.path, paint);
				}
			}
		}
		for (d in decorations) decorate(p, d.style, run.face, size(d), x, at(d), f.width(id), true);
		if (lineStyle != null) decorate(p, lineStyle, run.face, lineStyle.text.size, x, lineBaseline, f.width(id), true);
	}

	// (colour glyphs drawn on a painter that keeps no text, a CPU canvas's:
	// ColorGlyphs.run, linked by what paints documents there, useColours;
	// else their outlines)
	static var colours:Null<(Painter, helder.engine.canvas.Glyphs, ShapedRun, Paint) -> Void> = null;

	// (and what else a document may show: clip-path and masks)
	public static function useColours() {
		colours = helder.engine.canvas.ColorGlyphs.run;
		ClipMask.use();
	}

	// (the decorating boxes around a text: its ancestors up to the first that
	// stops propagation, an atomic inline, a float or absolutely positioned box)
	// (the baseline of the line a text fragment at y is on)
	function lineBaselineOf(id:Int, y:Float):Float {
		var k = id;
		while (k >= 0 && f.kind(k) != Fragments.LINE) {
			y -= f.y(k);
			k = f.parent(k);
		}
		return k < 0 ? y : y + f.baseline(k);
	}

	static function decorating(b:Box):Array<Box> {
		var out = NONE;
		var a = b.kind == Text ? b.parent : b;
		while (a != null) {
			if (a.style.decorates()) {
				if (out == NONE) out = [];
				out.push(a);
			}
			// (a block inside an inline: the inline's decorations too, as its in-flow child's)
			var split = a.splitInlines();
			if (split != null) for (s in split) if (s.style.decorates()) {
				if (out == NONE) out = [];
				if (out.indexOf(s) < 0) out.push(s);
			}
			// (not past an atomic inline, a float or an absolutely positioned box; through a flex, grid or table
			// container to its in-flow children, Text Decoration 3 §2.1)
			if (a.kind == InlineBlock || (a.kind == Container || a.kind == TableWrapper) && a.style.outer == BoxStyle.INLINE
				&& a.style.inner != BoxStyle.TABLE_PART || a.floating || a.absolute)
				break;
			a = a.parent;
		}
		return out;
	}

	static final NONE:Array<Box> = [];
	static final LINES = ["underline", "overline", "line-through"];

	function decorate(p:Painter, d:BoxStyle, face:helder.engine.text.FontFile, size:Float, x:Float, baseline:Float, width:Float, over:Bool) {
		var t = d.text, color = t.decorationColour;
		if (color >>> 24 == 0 || width <= 0) return;
		var k = Borders.grid(p);
		var u = FontMatch.underline(face, size), strike = FontMatch.strikeout(face, size);
		// (auto: a tenth of the font size, as Chromium's; from-font: the font's own)
		var auto = size / 10;
		var given = d.fromFont() ? (over ? strike.thickness : u.thickness) : t.decorationThickness == t.decorationThickness ? t.decorationThickness : auto;
		var thickness = Math.max(1, Math.floor(given));
		var style = switch t.decorationStyle {
			case Double: "double";
			case Dotted: "dotted";
			case Dashed: "dashed";
			case Wavy: "wavy";
			case _: "solid";
		}
		for (line in LINES) {
			if (t.decoration & (line == "underline" ? helder.engine.ui.flow.InlineValues.InlineDecoration.Underline : line == "overline" ? helder.engine.ui.flow.InlineValues.InlineDecoration.Overline : helder.engine.ui.flow.InlineValues.InlineDecoration.LineThrough) == 0) continue;
			if ((line == "line-through") != over) continue;
			var top = switch line {
				case "underline": baseline + Math.max(1, Math.round(u.offset - given / 2));
				case "overline": baseline - FontMatch.ascent(face, size);
				// (Chromium's: the font's strikeout position the stroke's bottom, auto's thickness above it)
				case "line-through": baseline - Math.round(strike.offset + auto);
				case _: continue;
			}
			var path = new Path();
			var x0 = Borders.at(x, k), x1 = Borders.at(x + width, k), y0 = Borders.at(top, k);
			switch style {
				case "double":
					path.rect(x0, y0, x1 - x0, thickness);
					path.rect(x0, y0 + 2 * thickness, x1 - x0, thickness);
				case "dotted" | "dashed":
					var dash = style == "dotted" ? thickness : 3 * thickness;
					var xx:Float = x0;
					while (xx < x1) {
						path.rect(xx, y0, Math.min(dash, x1 - xx), thickness);
						xx += 2 * dash;
					}
				case _:
					path.rect(x0, y0, x1 - x0, thickness);
			}
			p.fill(path, Paint.solid(color));
		}
	}
}

// (BoxPainter.placedRuns: by the fragments' run index, its run placed, where
// and whether snapped; kept while placed in this paint or the last: next)
class PlacedRuns {
	public final runs:Array<Null<ShapedRun>> = [];
	public final xs:Array<Float> = [];
	public final ys:Array<Float> = [];
	public final snapped:Array<Bool> = [];
	final stamps:Array<Int> = [];
	var kept:Array<Int> = [];
	var stamp = 1;

	public function new() {}

	public function keep(r:Int, run:ShapedRun, x:Float, y:Float, snap:Bool) {
		runs[r] = run;
		xs[r] = x;
		ys[r] = y;
		snapped[r] = snap;
		touch(r);
	}

	// (r placed again in this paint)
	public function touch(r:Int) {
		if (stamps[r] == stamp) return;
		stamps[r] = stamp;
		kept.push(r);
	}

	// a paint begins: the runs neither it nor the last placed let go
	public function next() {
		stamp++;
		var still = [];
		for (r in kept) if (stamps[r] >= stamp - 1) still.push(r) else runs[r] = null;
		kept = still;
	}

	public function clear() {
		runs.resize(0);
		xs.resize(0);
		ys.resize(0);
		snapped.resize(0);
		stamps.resize(0);
		kept = [];
	}
}
