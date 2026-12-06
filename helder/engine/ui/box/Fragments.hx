package helder.engine.ui.box;

import helder.engine.canvas.ShapedRun;

// Layout's output, flat (LayoutNG's fragments as struct-of-arrays): a
// fragment is an id into these columns, no object each. Box fragments
// (a block's, an atomic inline's), line boxes, inline boxes' parts on a
// line (spans) and text fragments, each with its parent, its children and
// its place in its parent's border box (x, y: the parent's top left).
// Text fragments draw a glyph run (`runs`, helder.engine.canvas's: what paint and
// PdfWriter share).
class Fragments {
	public static inline var BOX = 0;
	public static inline var LINE = 1;
	public static inline var SPAN = 2;
	public static inline var TEXT = 3;

	public var count(default, null) = 0;
	// (how many times cleared: a fragment's id another's after it)
	public var epoch(default, null) = 0;

	var kinds = new Column<Int>();
	var boxes = new Column<Box>();
	var parents = new Column<Int>();
	var firsts = new Column<Int>();
	var lasts = new Column<Int>();
	var nexts = new Column<Int>();
	var xs = new Column<Float>();
	var ys = new Column<Float>();
	var ws = new Column<Float>();
	var hs = new Column<Float>();
	var baselines = new Column<Float>();
	var starts = new Column<Int>();
	var ends = new Column<Int>();
	var datas = new Column<Int>();
	// (how far each one's subtree paints above its top and down from it: ink, worked out once)
	var inkTops = new Column<Float>();
	var inkBottoms = new Column<Float>();
	public final runs:Array<Null<ShapedRun>> = [];
	// (by run: a line's plain text whose run is made when first asked for, glyphs(): its content, item, units
	// and fonts, the layout's palettes)
	final lazyContent:Array<Null<helder.engine.ui.flow.InlineContent>> = [];
	final lazyItem:Array<Int> = [];
	final lazyStart:Array<Int> = [];
	final lazyEnd:Array<Int> = [];
	final lazyFonts:Array<Null<helder.engine.text.FontSet>> = [];
	var palettes:Null<FontMatch> = null;
	var boxClips:Null<haxe.ds.IntMap<Bool>> = null;
	var positionedClips:Null<haxe.ds.IntMap<Array<Int>>> = null;

	public function new() {}

	public function clear() {
		// (the boxes let go: a slot past the next layout's count kept one of a tree made again since, and through its
		// parents all of that tree, the HTML Standard's 300 MB a time)
		for (i in 0...count) boxes[i] = null;
		count = 0;
		epoch++;
		spoiled = null;
		saved = null;
		dropped = null;
		runs.resize(0);
		made.resize(0);
		madeFrom = 0;
		asked.resize(0);
		lazyContent.resize(0);
		lazyFonts.resize(0);
		boxClips = null;
		positionedClips = null;
	}

	// Cleared, its columns let go too: a long document's room not kept for the next, a navigation's
	public function release() {
		clear();
		capacity = 0;
		kinds = new Column();
		boxes = new Column();
		parents = new Column();
		firsts = new Column();
		lasts = new Column();
		nexts = new Column();
		xs = new Column();
		ys = new Column();
		ws = new Column();
		hs = new Column();
		baselines = new Column();
		starts = new Column();
		ends = new Column();
		datas = new Column();
		inkTops = new Column();
		inkBottoms = new Column();
		lazyItem.resize(0);
		lazyStart.resize(0);
		lazyEnd.resize(0);
		palettes = null;
	}

	public function clipToBox(id:Int) {
		if (boxClips == null) boxClips = new haxe.ds.IntMap();
		boxClips.set(id, true);
	}

	public inline function clipsToBox(id:Int):Bool
		return boxClips != null && boxClips.exists(id);

	// A positioned fragment bypasses overflow clips on the way to its containing
	// block, but its ancestors' explicit clip rectangles still apply.
	public function inheritPositionedClips(id:Int, source:Int, containing:Int) {
		var clips:Null<Array<Int>> = null;
		while (source >= 0 && source != containing) {
			var ancestor = box(source);
			if (kind(source) == BOX && ancestor.absolute && ancestor.style.rare.clip != null) (clips ??= []).push(source);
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
		kinds[id] = kind;
		boxes[id] = box;
		parents[id] = -1;
		firsts[id] = -1;
		lasts[id] = -1;
		nexts[id] = -1;
		xs[id] = 0;
		ys[id] = 0;
		ws[id] = width;
		hs[id] = height;
		baselines[id] = Math.NaN;
		starts[id] = 0;
		ends[id] = 0;
		datas[id] = -1;
		inkTops[id] = Math.NaN;
		return id;
	}

	function grow() {
		// (doubling while small, then a page more: no column copied once past a page)
		capacity = capacity < 64 ? 64 : capacity < Column.PAGE ? capacity * 2 : capacity + Column.PAGE;
		kinds = kinds.grow(capacity);
		boxes = boxes.grow(capacity);
		parents = parents.grow(capacity);
		firsts = firsts.grow(capacity);
		lasts = lasts.grow(capacity);
		nexts = nexts.grow(capacity);
		xs = xs.grow(capacity);
		ys = ys.grow(capacity);
		ws = ws.grow(capacity);
		hs = hs.grow(capacity);
		baselines = baselines.grow(capacity);
		starts = starts.grow(capacity);
		ends = ends.grow(capacity);
		datas = datas.grow(capacity);
		inkTops = inkTops.grow(capacity);
		inkBottoms = inkBottoms.grow(capacity);
	}

	// child appended to parent's children, at (x, y) in it
	// How far a fragment's subtree paints above its top (its own top 0)
	// and down from it: its border box, what its style paints past it (a
	// shadow, an outline), its children's but past a clip; under a
	// transform, that across its width transformed (everywhere,
	// infinities, where it has no matrix). Worked out once a fragment:
	// one reused keeps its subtree, and so its ink.
	public function inkTop(id:Int):Float {
		ink(id);
		return inkTops[id];
	}

	public function inkBottom(id:Int):Float {
		ink(id);
		return inkBottoms[id];
	}

	function ink(id:Int) {
		if (inkTops[id] == inkTops[id]) return;
		var top = 0.0, bottom = hs[id], b = boxes[id], k = kinds[id];
		var clips = false, turned = false;
		if (b != null && (k == BOX || k == SPAN)) {
			var s = b.style;
			turned = s.transformed;
			var r = s.reach;
			if (r != r) r = s.reach = BoxPainter.reach(s);
			top -= r;
			bottom += r;
			clips = k == BOX && s.clips;
		}
		if (!clips) {
			var c = firsts[id];
			while (c >= 0) {
				ink(c);
				var t = ys[c] + inkTops[c], e = ys[c] + inkBottoms[c];
				if (t < top) top = t;
				if (e > bottom) bottom = e;
				c = nexts[c];
			}
		}
		if (turned) {
			// (a skew's or a rotation's corners: the page's height takes in what it moves, Overflow 3 §2.2)
			var m = Transforms.matrix(b.style, 0, 0, ws[id], hs[id]);
			if (m == null) {
				top = Math.NEGATIVE_INFINITY;
				bottom = Math.POSITIVE_INFINITY;
			} else {
				var w = ws[id], y0 = m.b * 0 + m.d * top + m.f, y1 = m.b * w + m.d * top + m.f;
				var y2 = m.d * bottom + m.f, y3 = m.b * w + m.d * bottom + m.f;
				top = Math.min(Math.min(y0, y1), Math.min(y2, y3));
				bottom = Math.max(Math.max(y0, y1), Math.max(y2, y3));
			}
		}
		inkTops[id] = top;
		inkBottoms[id] = bottom;
	}

	public function adopt(parent:Int, child:Int, x:Float, y:Float) {
		var was = parents[child];
		if (was >= 0 && was != parent && (dropped == null || !dropped.exists(was))) {
			save(was);
			spoil(was);
		}
		// (in its list already, a cached fragment placed in it again, an absolutely positioned box's in a span's, or its
		// last still where another took it since: taken out first, never linked after itself)
		if (was == parent || lasts[parent] == child) unlink(parent, child);
		parents[child] = parent;
		nexts[child] = -1;
		xs[child] = x;
		ys[child] = y;
		if (lasts[parent] < 0) firsts[parent] = child else nexts[lasts[parent]] = child;
		lasts[parent] = child;
	}

	// (the fragments a later layout took a child of, and theirs above them: an earlier layout's, kept in a box's
	// cache at another width, the child's place and siblings now the later one's until restored; few)
	var spoiled:Null<haxe.ds.IntMap<Bool>> = null;
	// (a fragment's children as it had them before the first was taken: each one's id and place, in order)
	var saved:Null<haxe.ds.IntMap<Array<Float>>> = null;
	// (the fragments no cache keeps, a long document's blocks around its cut: their children taken unsaved)
	var dropped:Null<haxe.ds.IntMap<Bool>> = null;

	// One no layout will give back: the next takes its children without
	// keeping it as it was.
	public function drop(id:Int)
		(dropped ??= new haxe.ds.IntMap()).set(id, true);

	function save(id:Int) {
		var s = saved ??= new haxe.ds.IntMap();
		if (s.exists(id)) return;
		var list:Array<Float> = [], k = firsts[id];
		while (k >= 0) {
			list.push(k);
			list.push(xs[k]);
			list.push(ys[k]);
			k = nexts[k];
		}
		s.set(id, list);
	}

	// A cached layout made whole again where a later one took its children (stale): its children back as it
	// had them, those under it in turn; the layout that took them stale now. Nothing laid out again.
	public function restore(id:Int) {
		if (!stale(id)) return;
		spoiled.remove(id);
		var list = saved == null ? null : saved.get(id);
		if (list != null) {
			saved.remove(id);
			// (those still its own let go first: given back in order, not each one looked for in the list)
			var i = 0;
			while (i < list.length) {
				var c = Std.int(list[i]);
				if (parents[c] == id) parents[c] = -1;
				i += 3;
			}
			firsts[id] = lasts[id] = -1;
			i = 0;
			while (i < list.length) {
				adopt(id, Std.int(list[i]), list[i + 1], list[i + 2]);
				i += 3;
			}
		}
		var k = firsts[id];
		while (k >= 0) {
			restore(k);
			k = nexts[k];
		}
	}

	function spoil(id:Int) {
		var s = spoiled ??= new haxe.ds.IntMap();
		while (id >= 0 && !s.exists(id)) {
			s.set(id, true);
			id = parents[id];
		}
	}

	// whether a later layout took a child of it or of a fragment under it
	public inline function stale(id:Int):Bool
		return spoiled != null && spoiled.exists(id);

	// a child taken out of its parent's children again
	public function remove(child:Int) {
		var p = parents[child];
		if (p >= 0) unlink(p, child);
	}

	function unlink(p:Int, child:Int) {
		var prev = -1, k = firsts[p];
		while (k >= 0 && k != child) {
			prev = k;
			k = nexts[k];
		}
		if (k < 0) return;
		if (prev < 0) firsts[p] = nexts[child] else nexts[prev] = nexts[child];
		if (lasts[p] == child) lasts[p] = prev;
		parents[child] = -1;
		nexts[child] = -1;
	}

	// (a fragment made again: its children dropped)
	public function empty(id:Int) {
		firsts[id] = -1;
		lasts[id] = -1;
	}

	public inline function kind(id:Int):Int
		return kinds[id];

	public inline function box(id:Int):Box
		return boxes[id];

	public inline function parent(id:Int):Int
		return parents[id];

	public inline function first(id:Int):Int
		return firsts[id];

	public inline function next(id:Int):Int
		return nexts[id];

	public inline function x(id:Int):Float
		return xs[id];

	public inline function y(id:Int):Float
		return ys[id];

	public inline function width(id:Int):Float
		return ws[id];

	public inline function height(id:Int):Float
		return hs[id];

	public inline function moveTo(id:Int, x:Float, y:Float) {
		xs[id] = x;
		ys[id] = y;
	}

	public inline function resize(id:Int, w:Float, h:Float) {
		ws[id] = w;
		hs[id] = h;
	}

	// a line's or text's baseline, a box's last line's (from its top); NaN: none
	public inline function baseline(id:Int):Float
		return baselines[id];

	public inline function setBaseline(id:Int, b:Float)
		baselines[id] = b;

	// a text fragment's range of its box's text; a span's edges (Box.NO_START, NO_END)
	public inline function start(id:Int):Int
		return starts[id];

	public inline function end(id:Int):Int
		return ends[id];

	public inline function setRange(id:Int, start:Int, end:Int) {
		starts[id] = start;
		ends[id] = end;
	}

	// a text fragment's glyph run (runs), else -1
	public inline function run(id:Int):Int
		return datas[id];

	// a text fragment's glyphs (null: none), made from its line's text the first time where they were left for later
	public function glyphs(id:Int):Null<ShapedRun> {
		var r = datas[id];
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
		datas[id] = r;
		runs.push(null);
		lazyContent[r] = content;
		lazyItem[r] = item;
		lazyStart[r] = start;
		lazyEnd[r] = end;
		lazyFonts[r] = fonts;
		this.palettes = palettes;
	}

	public inline function setRun(id:Int, run:Int)
		datas[id] = run;

	// the fragment's top left in the root's coordinates (relative offsets included)
	public function absolute(id:Int):{x:Float, y:Float} {
		var x = 0.0, y = 0.0;
		while (id >= 0) {
			x += xs[id];
			y += ys[id];
			id = parents[id];
		}
		return {x: x, y: y};
	}

	// (bytes a fragment takes in these columns: 7 floats' and ints' and a box's reference)
	public static inline var BYTES = 5 * 8 + 8 * 4 + 8;
}
