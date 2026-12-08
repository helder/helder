package helder.engine.ui.box;

import haxe.ds.Vector;
import helder.engine.canvas.ShapedRun;

// Layout's output, flat (LayoutNG's fragments as contiguous struct-of-arrays):
// a fragment is an integer id into flat typed Vector<Float> / Vector<Int> buffers,
// zero per-fragment heap objects and single-indirection access.
//
// Packed hot buffers (stride 4 per fragment):
//   geom  (Vector<Float>): [x, y, w, h]
//   inks  (Vector<Float>): [inkLeft, inkTop, inkRight, inkBottom]
//   links (Vector<Int>):   [parent, first, last, next]
//   meta  (Vector<Int>):   [kindFlags, start, end, data]
// Plus flat per-fragment `baselines` (Vector<Float>) and `boxes` (Vector<Box>).
class Fragments {
	public static inline var BOX = 0;
	public static inline var LINE = 1;
	public static inline var SPAN = 2;
	public static inline var TEXT = 3;

	static inline var KIND_MASK = 15;
	public static inline var FLAG_CLIP_TO_BOX = 1 << 4;
	public static inline var FLAG_SPOILED = 1 << 5;
	public static inline var FLAG_DROPPED = 1 << 6;
	public static inline var FLAG_INK_VALID = 1 << 7;
	public static inline var FLAG_HAS_STICKY = 1 << 8;

	public var count(default, null) = 0;
	// (how many times cleared: a fragment's id another's after it)
	public var epoch(default, null) = 0;

	var geom = new Vector<Float>(0);
	var inks = new Vector<Float>(0);
	var baselines = new Vector<Float>(0);
	var links = new Vector<Int>(0);
	var meta = new Vector<Int>(0);
	var boxes = new Vector<Box>(0);

	public final runs:Array<Null<ShapedRun>> = [];
	// (by run: a line's plain text whose run is made when first asked for, glyphs(): its content, item, units
	// and fonts, the layout's palettes)
	@:allow(helder.engine.ui.box.BoxPainter, helder.engine.ui.box.UiPainter)
	final lazyContent:Array<Null<helder.engine.ui.flow.InlineContent>> = [];
	@:allow(helder.engine.ui.box.UiPainter)
	final lazyItem:Array<Int> = [];
	@:allow(helder.engine.ui.box.UiPainter)
	final lazyStart:Array<Int> = [];
	@:allow(helder.engine.ui.box.UiPainter)
	final lazyEnd:Array<Int> = [];
	@:allow(helder.engine.ui.box.BoxPainter, helder.engine.ui.box.UiPainter)
	final lazyFonts:Array<Null<helder.engine.text.FontSet>> = [];
	var palettes:Null<FontMatch> = null;
	var positionedClips:Null<haxe.ds.IntMap<Array<Int>>> = null;
	public var hasFirstLine(default, null) = false;

	public function new() {}

	public function clear() {
		// (the boxes let go: a slot past the next layout's count kept one of a tree made again since, and through its
		// parents all of that tree, the HTML Standard's 300 MB a time)
		for (i in 0...count) boxes[i] = null;
		count = 0;
		epoch++;
		hasFirstLine = false;
		saved = null;
		runs.resize(0);
		made.resize(0);
		madeFrom = 0;
		asked.resize(0);
		lazyContent.resize(0);
		lazyFonts.resize(0);
		positionedClips = null;
	}

	// Cleared, its backing vectors let go too: a long document's room not kept for the next, a navigation's
	public function release() {
		clear();
		capacity = 0;
		geom = new Vector(0);
		inks = new Vector(0);
		baselines = new Vector(0);
		links = new Vector(0);
		meta = new Vector(0);
		boxes = new Vector(0);
		lazyItem.resize(0);
		lazyStart.resize(0);
		lazyEnd.resize(0);
		palettes = null;
	}

	public inline function clipToBox(id:Int)
		meta[id << 2] |= FLAG_CLIP_TO_BOX;

	public inline function clipsToBox(id:Int):Bool
		return (meta[id << 2] & FLAG_CLIP_TO_BOX) != 0;

	public inline function hasSticky(id:Int):Bool
		return (meta[id << 2] & FLAG_HAS_STICKY) != 0;

	public inline function flags(id:Int):Int
		return meta[id << 2] & ~KIND_MASK;

	// A positioned fragment bypasses overflow clips on the way to its containing
	// block, but its ancestors' explicit clip rectangles still apply.
	public function inheritPositionedClips(id:Int, source:Int, containing:Int) {
		var clips:Null<Array<Int>> = null;
		while (source >= 0 && source != containing) {
			var ancestor = box(source);
			if (kind(source) == BOX && ancestor.absolute && ancestor.style.hasClip()) (clips ??= []).push(source);
			var inherited = clipsOfPositioned(source);
			if (inherited != null) for (clip in inherited) (clips ??= []).push(clip);
			source = parent(source);
		}
		if (clips != null) (positionedClips ??= new haxe.ds.IntMap()).set(id, clips);
	}

	public inline function clipsOfPositioned(id:Int):Null<Array<Int>>
		return positionedClips?.get(id);

	var capacity = 0;

	public function add(kind:Int, box:Box, width:Float, height:Float):Int {
		var id = count++;
		if (id >= capacity) grow();
		var o = id << 2;
		boxes[id] = box;
		geom[o] = 0;
		geom[o + 1] = 0;
		geom[o + 2] = width;
		geom[o + 3] = height;
		baselines[id] = Math.NaN;
		links[o] = -1;
		links[o + 1] = -1;
		links[o + 2] = -1;
		links[o + 3] = -1;
		var m = kind & KIND_MASK;
		if (box != null) {
			if (m == BOX && box.style != null && box.style.position == "sticky") m |= FLAG_HAS_STICKY;
			if (!hasFirstLine && box.firstLine != null) hasFirstLine = true;
		}
		meta[o] = m;
		meta[o + 1] = 0;
		meta[o + 2] = 0;
		meta[o + 3] = -1;
		return id;
	}

	function grow() {
		var next = capacity < 64 ? 64 : capacity * 2;
		var old = capacity;
		capacity = next;
		var next4 = next << 2, old4 = old << 2;
		var ng = new Vector<Float>(next4);
		if (old4 > 0) Vector.blit(geom, 0, ng, 0, old4);
		geom = ng;
		var ni = new Vector<Float>(next4);
		if (old4 > 0) Vector.blit(inks, 0, ni, 0, old4);
		inks = ni;
		var nb = new Vector<Float>(next);
		if (old > 0) Vector.blit(baselines, 0, nb, 0, old);
		baselines = nb;
		var nl = new Vector<Int>(next4);
		if (old4 > 0) Vector.blit(links, 0, nl, 0, old4);
		links = nl;
		var nm = new Vector<Int>(next4);
		if (old4 > 0) Vector.blit(meta, 0, nm, 0, old4);
		meta = nm;
		var nbox = new Vector<Box>(next);
		if (old > 0) Vector.blit(boxes, 0, nbox, 0, old);
		boxes = nbox;
	}

	// How far a fragment's subtree paints around its border box: its own border
	// box, what its style paints past it (a shadow, an outline), its children's
	// unless clipped; under a transform, its transformed corners (infinities where
	// it has no matrix). Worked out once per fragment: one reused keeps its subtree,
	// and so its ink.
	public function inkTop(id:Int):Float {
		ink(id);
		return inks[(id << 2) + 1];
	}

	public function inkBottom(id:Int):Float {
		ink(id);
		return inks[(id << 2) + 3];
	}

	public function inkX(id:Int):Float {
		ink(id);
		return inks[id << 2];
	}

	public function inkY(id:Int):Float {
		ink(id);
		return inks[(id << 2) + 1];
	}

	public function inkW(id:Int):Float {
		ink(id);
		var o = id << 2;
		var l = inks[o], r = inks[o + 2];
		return (r == Math.POSITIVE_INFINITY || l == Math.NEGATIVE_INFINITY) ? Math.POSITIVE_INFINITY : r - l;
	}

	public function inkH(id:Int):Float {
		ink(id);
		var o = id << 2;
		var t = inks[o + 1], b = inks[o + 3];
		return (b == Math.POSITIVE_INFINITY || t == Math.NEGATIVE_INFINITY) ? Math.POSITIVE_INFINITY : b - t;
	}

	function ink(id:Int) {
		var o = id << 2;
		if ((meta[o] & FLAG_INK_VALID) != 0) return;
		var left = 0.0, top = 0.0, right = geom[o + 2], bottom = geom[o + 3];
		var b = boxes[id], k = meta[o] & KIND_MASK;
		var clips = false, turned = false;
		if (b != null && (k == BOX || k == SPAN)) {
			var s = b.style;
			turned = s.transformed;
			var r = s.reach;
			if (r != r) r = s.reach = BoxPainter.reach(s);
			left -= r;
			right += r;
			top -= r;
			bottom += r;
			clips = k == BOX && s.clips;
		}
		if (!clips) {
			var c = links[o + 1];
			while (c >= 0) {
				ink(c);
				var co = c << 2;
				var cx = geom[co], cy = geom[co + 1];
				var l = cx + inks[co], ri = cx + inks[co + 2];
				var t = cy + inks[co + 1], e = cy + inks[co + 3];
				if (l < left) left = l;
				if (ri > right) right = ri;
				if (t < top) top = t;
				if (e > bottom) bottom = e;
				c = links[co + 3];
			}
		}
		if (turned) {
			// (a skew's or a rotation's corners: the page's height takes in what it moves, Overflow 3 §2.2)
			var w = geom[o + 2], h = geom[o + 3];
			var m = Transforms.matrix(b.style, 0, 0, w, h);
			if (m == null) {
				left = Math.NEGATIVE_INFINITY;
				top = Math.NEGATIVE_INFINITY;
				right = Math.POSITIVE_INFINITY;
				bottom = Math.POSITIVE_INFINITY;
			} else {
				var x0 = m.a * left + m.c * top + m.e, x1 = m.a * right + m.c * top + m.e;
				var x2 = m.a * left + m.c * bottom + m.e, x3 = m.a * right + m.c * bottom + m.e;
				var y0 = m.b * 0 + m.d * top + m.f, y1 = m.b * w + m.d * top + m.f;
				var y2 = m.d * bottom + m.f, y3 = m.b * w + m.d * bottom + m.f;
				left = Math.min(Math.min(x0, x1), Math.min(x2, x3));
				right = Math.max(Math.max(x0, x1), Math.max(x2, x3));
				top = Math.min(Math.min(y0, y1), Math.min(y2, y3));
				bottom = Math.max(Math.max(y0, y1), Math.max(y2, y3));
			}
		}
		inks[o] = left;
		inks[o + 1] = top;
		inks[o + 2] = right;
		inks[o + 3] = bottom;
		meta[o] |= FLAG_INK_VALID;
	}

	public function adopt(parent:Int, child:Int, x:Float, y:Float) {
		var co = child << 2, po = parent << 2;
		var was = links[co];
		if (was >= 0 && was != parent && (meta[was << 2] & FLAG_DROPPED) == 0) {
			save(was);
			spoil(was);
		}
		// (in its list already, a cached fragment placed in it again, an absolutely positioned box's in a span's, or its
		// last still where another took it since: taken out first, never linked after itself)
		if (was == parent || links[po + 2] == child) unlink(parent, child);
		links[co] = parent;
		links[co + 3] = -1;
		geom[co] = x;
		geom[co + 1] = y;
		var last = links[po + 2];
		if (last < 0) links[po + 1] = child else links[(last << 2) + 3] = child;
		links[po + 2] = child;
		if ((meta[co] & FLAG_HAS_STICKY) != 0) {
			var up = parent;
			while (up >= 0 && (meta[up << 2] & FLAG_HAS_STICKY) == 0) {
				meta[up << 2] |= FLAG_HAS_STICKY;
				up = links[up << 2];
			}
		}
	}

	// (a fragment's children as it had them before the first was taken: each one's id and place, in order)
	var saved:Null<haxe.ds.IntMap<Array<Float>>> = null;

	// One no layout will give back: the next takes its children without
	// keeping it as it was.
	public inline function drop(id:Int)
		meta[id << 2] |= FLAG_DROPPED;

	function save(id:Int) {
		var s = saved ??= new haxe.ds.IntMap();
		if (s.exists(id)) return;
		var list:Array<Float> = [], k = links[(id << 2) + 1];
		while (k >= 0) {
			var ko = k << 2;
			list.push(k);
			list.push(geom[ko]);
			list.push(geom[ko + 1]);
			k = links[ko + 3];
		}
		s.set(id, list);
	}

	// A cached layout made whole again where a later one took its children (stale): its children back as it
	// had them, those under it in turn; the layout that took them stale now. Nothing laid out again.
	public function restore(id:Int) {
		if (!stale(id)) return;
		meta[id << 2] &= ~FLAG_SPOILED;
		var list = saved == null ? null : saved.get(id);
		if (list != null) {
			saved.remove(id);
			// (those still its own let go first: given back in order, not each one looked for in the list)
			var i = 0;
			while (i < list.length) {
				var c = Std.int(list[i]);
				if (links[c << 2] == id) links[c << 2] = -1;
				i += 3;
			}
			var o = id << 2;
			links[o + 1] = links[o + 2] = -1;
			i = 0;
			while (i < list.length) {
				adopt(id, Std.int(list[i]), list[i + 1], list[i + 2]);
				i += 3;
			}
		}
		var k = links[(id << 2) + 1];
		while (k >= 0) {
			restore(k);
			k = links[(k << 2) + 3];
		}
	}

	function spoil(id:Int) {
		while (id >= 0 && (meta[id << 2] & FLAG_SPOILED) == 0) {
			meta[id << 2] |= FLAG_SPOILED;
			id = links[id << 2];
		}
	}

	// whether a later layout took a child of it or of a fragment under it
	public inline function stale(id:Int):Bool
		return (meta[id << 2] & FLAG_SPOILED) != 0;

	// a child taken out of its parent's children again
	public function remove(child:Int) {
		var p = links[child << 2];
		if (p >= 0) unlink(p, child);
	}

	function unlink(p:Int, child:Int) {
		var po = p << 2, co = child << 2;
		var prev = -1, k = links[po + 1];
		while (k >= 0 && k != child) {
			prev = k;
			k = links[(k << 2) + 3];
		}
		if (k < 0) return;
		var nextChild = links[co + 3];
		if (prev < 0) links[po + 1] = nextChild else links[(prev << 2) + 3] = nextChild;
		if (links[po + 2] == child) links[po + 2] = prev;
		links[co] = -1;
		links[co + 3] = -1;
	}

	// (a fragment made again: its children dropped)
	public inline function empty(id:Int) {
		var o = id << 2;
		links[o + 1] = -1;
		links[o + 2] = -1;
	}

	public inline function kind(id:Int):Int
		return meta[id << 2] & KIND_MASK;

	public inline function box(id:Int):Box
		return boxes[id];

	public inline function parent(id:Int):Int
		return links[id << 2];

	public inline function first(id:Int):Int
		return links[(id << 2) + 1];

	public inline function next(id:Int):Int
		return links[(id << 2) + 3];

	public inline function x(id:Int):Float
		return geom[id << 2];

	public inline function y(id:Int):Float
		return geom[(id << 2) + 1];

	public inline function width(id:Int):Float
		return geom[(id << 2) + 2];

	public inline function height(id:Int):Float
		return geom[(id << 2) + 3];

	public inline function moveTo(id:Int, x:Float, y:Float) {
		var o = id << 2;
		geom[o] = x;
		geom[o + 1] = y;
	}

	public inline function resize(id:Int, w:Float, h:Float) {
		var o = id << 2;
		geom[o + 2] = w;
		geom[o + 3] = h;
	}

	// a line's or text's baseline, a box's last line's (from its top); NaN: none
	public inline function baseline(id:Int):Float
		return baselines[id];

	public inline function setBaseline(id:Int, b:Float)
		baselines[id] = b;

	// a text fragment's range of its box's text; a span's edges (Box.NO_START, NO_END)
	public inline function start(id:Int):Int
		return meta[(id << 2) + 1];

	public inline function end(id:Int):Int
		return meta[(id << 2) + 2];

	public inline function setRange(id:Int, start:Int, end:Int) {
		var o = id << 2;
		meta[o + 1] = start;
		meta[o + 2] = end;
	}

	// a text fragment's glyph run (runs), else -1
	public inline function run(id:Int):Int
		return meta[(id << 2) + 3];

	// a text fragment's glyphs (null: none), made from its line's text the first time where they were left for later
	public function glyphs(id:Int):Null<ShapedRun> {
		var r = meta[(id << 2) + 3];
		if (r < 0 || r >= runs.length) return null;
		var g = runs[r];
		asked[r] = frame;
		if (g != null) return g;
		var c = r < lazyContent.length ? lazyContent[r] : null;
		if (c == null) return null;
		made.push(r);
		return runs[r] = helder.engine.ui.flow.LazyText.make(c, lazyItem[r], lazyStart[r], lazyEnd[r], lazyFonts[r], boxes[id], palettes);
	}

	// Runs made from their line's text, held at most `keep` (paint's few screens and the last ones drawn): a
	// long document scrolled through would hold all of them, about 400 B each (the HTML Standard: 312k, 120 MB);
	// the oldest let go of are made again when asked for.
	public var keep = 16384;

	// (the runs made, oldest first from madeFrom; the paint each was last asked for in)
	final made:Array<Int> = [];
	var madeFrom = 0;
	final asked:Array<Int> = [];
	var frame = 0;

	// how many runs made from their line's text are held
	public var held(get, never):Int;

	inline function get_held():Int
		return made.length - madeFrom;

	// A paint begins: past keep, the runs made longest ago let go of, down to three quarters of it; one asked
	// for in this paint or the last kept (made the newest again)
	public function painting() {
		frame++;
		if (held <= keep) return;
		var tries = held;
		while (held > keep - (keep >> 2) && tries-- > 0) {
			var r = made[madeFrom++];
			if (asked[r] >= frame - 1) made.push(r) else runs[r] = null;
		}
		// (the queue's head cut off once it is most of it)
		if (madeFrom > made.length >> 1) {
			made.splice(0, madeFrom);
			madeFrom = 0;
		}
	}

	// a text fragment's run left for later (glyphs()): an item's text from start to end in its content
	public function later(id:Int, content:helder.engine.ui.flow.InlineContent, item:Int, start:Int, end:Int, fonts:helder.engine.text.FontSet,
			palettes:FontMatch) {
		var r = runs.length;
		meta[(id << 2) + 3] = r;
		runs.push(null);
		lazyContent[r] = content;
		lazyItem[r] = item;
		lazyStart[r] = start;
		lazyEnd[r] = end;
		lazyFonts[r] = fonts;
		this.palettes = palettes;
	}

	public inline function setRun(id:Int, run:Int)
		meta[(id << 2) + 3] = run;

	// the fragment's top left in the root's coordinates (relative offsets included)
	public function absolute(id:Int):FragmentPoint {
		var x = 0.0, y = 0.0;
		while (id >= 0) {
			var o = id << 2;
			x += geom[o];
			y += geom[o + 1];
			id = links[o];
		}
		return {x: x, y: y};
	}

	// (bytes a fragment takes in these flat SoA vectors: 9 floats, 8 ints, and a box reference)
	public static inline var BYTES = 9 * 8 + 8 * 4 + 8;
}

@:structInit class FragmentPoint {
	public var x:Float;
	public var y:Float;
}
