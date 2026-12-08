package helder.engine.ui.flow;

import haxe.ds.ObjectMap;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxKind;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.Len;
import helder.engine.ui.flow.Fragmentation.Deferred;

// Flow layout of block containers (CSS 2.1 §9.4.1, §10.3, §10.6, §8.3):
// widths and their auto margins (§10.3.3), shrink-to-fit for inline
// blocks, replaced sizes (§10.3.2, §10.6.2), heights, min and max sizes,
// box-sizing, percentages, margin collapsing (§8.3.1: siblings, parent
// and child, through empty boxes; none across a formatting context's
// root), relative offsets (§9.4.3), and lines (BlockLines, through the
// inline lane's engine). Results are cached on the box by the constraint
// space they were laid out in.
@:allow(helder.engine.ui.flow.FlexFlow)
@:allow(helder.engine.ui.flow.GridFlow)
class BlockFlow implements FormattingContext {
	final lines:BlockLines;

	public function new()
		lines = new BlockLines(this);

	// (resolved inner constraints of the last fresh container() layout, stored alongside cacheFragment)
	var lastContentW = Math.NaN;
	var lastPctH = Math.NaN;
	var reused = false;

	public function layout(box:Box, space:Space):Int {
		// (the cache: the same containing block, the same fixed width: the same fragment)
		var key = Math.isNaN(space.fixedWidth) ? space.width : -1 - space.fixedWidth;
		// (not when its layout left absolutely positioned boxes outside it, nor beside floats: its place matters)
		// (nor in a fragmentainer: where it is there and where it resumes change what it lays out)
		// (beside floats only where one reaches below its top, and its last layout was clear of them)
		var ex = space.exclusions;
		var clear = ex == null || ex.empty || ex.lowest() <= space.top + 1e-6;
		// (one whose layout left absolutely positioned boxes for a containing block outside it: its last layout
		// alone, those boxes given to the blocks around it again with their static places, Box.escapes)
		var escapes = box.flags & Box.ESCAPES != 0;
		var reusable = space.fragmentation == null && (ex == null || ex.empty || clear && box.flags & Box.UNFLOATED != 0)
			&& (!escapes || box.escapes != null) && (box.flags & Box.SPILLS == 0 || ex != null && ex.empty && box.spilled != null);
		var marker = !Math.isNaN(space.outsideMarkerOffset);
		var cached = reusable && !marker ? hit(box, key, space) : -1;
		// (floats it left outside it: its last layout's alone)
		if (cached >= 0 && (box.flags & Box.SPILLS == 0 || cached == box.cacheFragment && box.cacheWidth == key) && took(box, space, cached)) {
			// (its own floats reaching below it: placed again, for the blocks after it)
			if (box.flags & Box.SPILLS != 0) ex.again(box.spilled, space.left, space.top);
			return cached;
		}
		var lazy = space.lazy;
		var floats = ex == null ? 0 : ex.count, cuts = lazy != null ? lazy.count : 0;
		var p0 = space.positioned == null ? 0 : space.positioned.boxes.length, x0 = space.fixed == null ? 0 : space.fixed.boxes.length;
		reused = false;
		var canReuse = reusable && !marker && box.flags & Box.SPILLS == 0;
		var f = box.kind == BlockReplaced || box.kind == InlineReplaced ? replaced(box, space) : clamped(box, space, canReuse, key);
		if (reused) {
			reused = false;
			took(box, space, f);
			return f;
		}
		if (clear && (ex == null || ex.count == floats)) box.flags |= Box.UNFLOATED else box.flags &= ~Box.UNFLOATED;
		// (floats of its own reaching below it: what comes after it beside them, which a reuse wouldn't place again)
		if (ex != null && ex.count > floats && ex.lowest() > space.top + space.fragments.height(f) + 1e-6) {
			box.flags |= Box.SPILLS;
			// (kept where nothing floated before it: what a reuse places again)
			box.spilled = floats == 0 ? ex.since(0, space.left, space.top) : null;
		} else {
			box.flags &= ~Box.SPILLS;
			box.spilled = null;
		}
		// (what it left the blocks around it: kept, given again where it is reused)
		left(box, space, f, p0, x0);
		// (cut short by a lazy layout: not kept, laid out again as the cut moves on)
		if (lazy != null && lazy.count != cuts) {
			box.uncache();
			space.fragments.drop(f);
			return f;
		}
		var keepF = space.fragmentation == null && !marker ? f : -1;
		keep(box, key, space, keepF);
		if (keepF >= 0 && box.kind != BlockReplaced && box.kind != InlineReplaced) {
			box.cacheContentW = lastContentW;
			box.cachePctH = lastPctH;
		}
		return f;
	}

	// (a box whose containing block changed, but whose resolved content width, percentage height base,
	// padding, vertical margins and height constraints are identical to its last cached layout: reuse
	// cacheFragment in place after width() updated its horizontal margins)
	@:allow(helder.engine.ui.flow) static function reuseResolved(box:Box, key:Float, space:Space, w:Float, pctH:Float, s:BoxStyle, noRatio:Bool):Int {
		if (box.parent == null || box.cacheFragment < 0 || !noRatio || space.fragmentation != null) return -1;
		if (box.cacheIgnore != space.ignoreHeight || !same(box.cacheFixedHeight, space.fixedHeight)) return -1;
		if (w != box.cacheContentW || !same(pctH, box.cachePctH)) return -1;
		if (box.cacheWidth != key) {
			if (Lens.relative(s.padding[0]) || Lens.relative(s.padding[1]) || Lens.relative(s.padding[2]) || Lens.relative(s.padding[3])
				|| Lens.relative(s.margin[0]) || Lens.relative(s.margin[2]))
				return -1;
		}
		if (!same(box.cacheHeight, space.height)) {
			if (Lens.relative(s.height) || Lens.relative(s.minHeight) || Lens.relative(s.maxHeight)) return -1;
		}
		var f = box.cacheFragment;
		space.fragments.restore(f);
		box.cacheWidth = key;
		box.cacheHeight = space.height;
		return f;
	}

	// (the cache's key: the width or fixed width, the containing block's
	// height, a fixed height, whether the height is ignored: a flex or grid
	// item's passes at the same sizes reuse their fragment; the last layout
	// and a few before it at other keys; -1: none)
	@:allow(helder.engine.ui.flow) static function hit(box:Box, key:Float, space:Space):Int {
		if (box.cacheFragment < 0) return -1;
		if (box.cacheWidth == key && same(box.cacheHeight, space.height) && same(box.cacheFixedHeight, space.fixedHeight)
			&& box.cacheIgnore == space.ignoreHeight) {
			space.fragments.restore(box.cacheFragment);
			return box.cacheFragment;
		}
		var m = box.cacheMore;
		if (m == null) return -1;
		var k = 0, ignore = space.ignoreHeight ? 1 : 0;
		while (k < m.length) {
			if (m[k] == key && same(m[k + 1], space.height) && same(m[k + 2], space.fixedHeight) && m[k + 3] == ignore) {
				// (a later layout took a child of it: given back)
				var f = Std.int(m[k + 4]);
				space.fragments.restore(f);
				return f;
			}
			k += MORE;
		}
		return -1;
	}


	// (the absolutely positioned boxes a list got from from on)
	// (what a layout left for the blocks around it, absolutely positioned boxes from p0 and fixed ones from x0 in their
	// lists: kept with its fragment)
	@:allow(helder.engine.ui.flow) static function left(box:Box, space:Space, f:Int, p0:Int, x0:Int) {
		// (each once, its last: an item's measured and laid out gives its own twice, twice as many again at each level)
		if (space.positioned != null) space.positioned.once(p0);
		if (space.fixed != null && space.fixed != space.positioned) space.fixed.once(x0);
		var any = space.positioned != null && space.positioned.boxes.length > p0 || space.fixed != null && space.fixed.boxes.length > x0;
		if (!any) {
			box.flags &= ~Box.ESCAPES;
			if (box.escapes == null) return;
			box.escapes = null;
			box.escapesAt.remove(f);
			return;
		}
		box.flags |= Box.ESCAPES;
		box.escapes = space.fixed == null || space.fixed == space.positioned ? [part(space.positioned, p0)] : [part(space.positioned, p0), part(space.fixed, x0)];
		box.escapesAt.set(f, box.escapes);
	}

	// (a layout reused: what it left given to the blocks around it again; false where that isn't known)
	@:allow(helder.engine.ui.flow) static function took(box:Box, space:Space, f:Int):Bool {
		var e = box.escaped(f);
		if (e == null) return box.flags & Box.ESCAPES == 0;
		again(e[0], space.positioned);
		if (e.length > 1) again(e[1], space.fixed);
		return true;
	}

	@:allow(helder.engine.ui.flow) static function part(list:Null<Positioned>, from:Int):Positioned {
		var p = new Positioned();
		if (list != null) for (k in from...list.boxes.length) p.add(list.boxes[k], list.fragments[k], list.xs[k], list.ys[k], list.aligns[k]);
		return p;
	}

	// (them given to a list again)
	@:allow(helder.engine.ui.flow) static function again(p:Positioned, list:Null<Positioned>)
		if (list != null) for (k in 0...p.boxes.length) list.add(p.boxes[k], p.fragments[k], p.xs[k], p.ys[k], p.aligns[k]);

	static inline var MORE = 5;

	@:allow(helder.engine.ui.flow) static function keep(box:Box, key:Float, space:Space, f:Int) {
		// (the last one kept beside, at another key; a fragment not to reuse lets all go)
		if (f < 0) box.cacheMore = null else if (box.cacheFragment >= 0 && !(box.cacheWidth == key && same(box.cacheHeight, space.height)
			&& same(box.cacheFixedHeight, space.fixedHeight) && box.cacheIgnore == space.ignoreHeight)) {
			var m = box.cacheMore ??= [];
			var k = 0, ignore = space.ignoreHeight ? 1 : 0;
			// (the one at the new key goes: it is the last now)
			while (k < m.length) {
				if (m[k] == key && same(m[k + 1], space.height) && same(m[k + 2], space.fixedHeight) && m[k + 3] == ignore) m.splice(k, MORE) else k += MORE;
			}
			if (m.length >= space.kept * MORE) m.splice(0, m.length - (space.kept - 1) * MORE);
			m.push(box.cacheWidth);
			m.push(box.cacheHeight);
			m.push(box.cacheFixedHeight);
			m.push(box.cacheIgnore ? 1 : 0);
			m.push(box.cacheFragment);
		}
		box.cacheWidth = key;
		box.cacheHeight = space.height;
		box.cacheFixedHeight = space.fixedHeight;
		box.cacheIgnore = space.ignoreHeight;
		box.cacheFragment = f;
	}

	static inline function same(a:Float, b:Float):Bool
		return a == b || Math.isNaN(a) && Math.isNaN(b);

	// (a box laid out by its own context, or this one: replaced boxes have none)
	public function child(box:Box, space:Space):Int
		return box.context != null ? box.context.layout(box, space) : layout(box, space);

	// ---- block containers

	// (line-clamp over blocks: laid out whole, then with the block its last line is in cut there)
	function clamped(box:Box, space:Space, canReuse:Bool, key:Float):Int {
		if (box.cut != null) {
			box.cut.clamp = 0;
			uncut(box);
			canReuse = false;
		}
		var f = container(box, space, canReuse, key), lines = box.style.model().text.clamp;
		if (lines <= 0 || reused || box.anonymous || space.fragmentation != null) return f;
		var c = space.fragments.first(f);
		if (c < 0 || space.fragments.kind(c) == Fragments.LINE) return f;
		clampLeft = lines;
		clampLast = null;
		var block = clampBlock(space.fragments, f);
		if (block == null) return f;
		block.clamp = clampAt;
		box.cut = block;
		for (b in [block, box]) b.uncache();
		var up = block.parent;
		while (up != null && up != box) {
			up.uncache();
			up = up.parent;
		}
		space.fragments.drop(f);
		return container(box, space, false, key);
	}

	var clampLeft = 0;
	var clampAt = 0;
	var clampLast:Null<Box> = null;

	function uncut(box:Box) {
		var b = box.cut;
		box.cut = null;
		while (b != null && b != box) {
			b.uncache();
			b = b.parent;
		}
	}

	// (the block the last of clampLeft's lines is in, more after it; clampAt: which of its own)
	function clampBlock(f:Fragments, id:Int):Null<Box> {
		var c = f.first(id), n = 0, last:Null<Box> = null;
		while (c >= 0) {
			switch f.kind(c) {
				case Fragments.LINE: n++;
				case Fragments.BOX if (f.box(c).kind == Block && !f.box(c).floating && !f.box(c).absolute && !formattingRoot(f.box(c))):
					var b = clampBlock(f, c);
					if (b != null) return b;
				case _:
			}
			c = f.next(c);
		}
		if (n == 0) return null;
		// (the last line a block's last, more in the next: that block's)
		if (clampLeft == 0) return clampLast;
		clampAt = n < clampLeft ? n : clampLeft;
		if (n > clampLeft) return f.box(id);
		clampLeft -= n;
		clampLast = f.box(id);
		return null;
	}

	function container(box:Box, space:Space, canReuse:Bool, key:Float):Int {
		var s = box.style.model();
		var cb = space.width;
		var pl = res(s.padding[3], cb), pr = res(s.padding[1], cb), pt = res(s.padding[0], cb), pb = res(s.padding[2], cb);
		var ov = space.borders;
		var bl = ov != null ? ov[3] : s.border[3], br = ov != null ? ov[1] : s.border[1];
		var bt = ov != null ? ov[0] : s.border[0], bb = ov != null ? ov[2] : s.border[2];
		var mt = res(s.margin[0], cb), mb = res(s.margin[2], cb);
		// (in a fragmentainer, resumed: its start's border, padding and margin were in the one before, box-decoration-break: slice)
		var fr = space.fragmentation;
		var resume = fr != null ? fr.resume(box) : null;
		// (a monolithic box's continuation: laid out whole again, its parent shifting it up)
		if (resume != null && resume.line == BreakToken.MONO) {
			resume = null;
			fr = new Unbroken(fr);
		}
		// (box-decoration-break: clone, each fragment its border and padding whole; its bottom ones kept room for in each)
		var clone = fr != null && box.style.rare.boxDecorationBreak == "clone";
		// (gone: its top edges in the fragmentainer before, still part of its border-box height)
		var gone = 0.0;
		if (resume != null) {
			if (!clone) {
				gone = bt + pt;
				bt = 0;
				pt = 0;
			}
			mt = 0;
		}
		var reserve = fr == null ? 0.0 : space.reserve + (clone ? bb + pb : 0);
		var bpx = pl + pr + bl + br, bpy = pt + pb + bt + bb;
		var heightSpec = !Math.isNaN(space.fixedHeight) ? Math.max(0, space.fixedHeight - bpy) : space.ignoreHeight ? Math.NaN : size(s.height,
			space.height, s.borderBox, bpy + gone);
		var w = width(box, s, space, bpx, bpy, heightSpec);
		alignRootFloat(box, cb, w + bpx);
		var root = formattingRoot(box);
		// (a formatting context of its own a cut doesn't go into)
		var apart = root && box.parent != null && !cutInto(box);
		// (an aspect-ratio's auto height: its width's through it, within min and max, and no less than its
		// content unless it clips or has a min-height, that within its max, its max-width's through it too)
		var floor = Math.NaN;
		if (Math.isNaN(heightSpec) && Math.isNaN(space.fixedHeight)) {
			var rh = Ratio.height(box, w, bpx, bpy);
			if (!Math.isNaN(rh)) {
				heightSpec = clampHeight(s, space.height, bpy, rh);
				if (Lens.isAuto(s.minHeight) && !s.clips) floor = ratioCap(box, s, space.width, space.height, bpx, bpy);
			}
		}
		// (its height ended in a fragmentainer before, its content going on past it: no end edges here either, no height)
		if (resume != null && !Math.isNaN(heightSpec) && !box.absolute && !box.floating && resume.consumed >= heightSpec + pb + bb - 0.01) {
			bb = 0;
			pb = 0;
			mb = 0;
			bpy = pt + bt;
		}
		// (its children's percentages of its whole height, not of what is left of it here)
		var whole = heightSpec;
		if (resume != null && !Math.isNaN(heightSpec)) heightSpec = Math.max(0, heightSpec - resume.consumed);
		// (a scroll container is monolithic, Fragmentation 3 §4.1, one with layout or size containment too, Contain 2
		// §3.2, as LayoutNG's; a box that clips, ending here, has its content
		// past its height clipped: laid out whole, not broken into fragmentainers after it)
		var contain = box.style.containment;
		if (fr != null && box.parent != null && (scrolls(box.style) || contain.has(Layout) || contain.has(Size) || s.clips && !Math.isNaN(heightSpec)
			&& space.pageTop + bt + pt + heightSpec <= fr.size + 0.01))
			fr = new Unbroken(fr);
		var pctBase = space.looseHeight ? Math.NaN : whole;
		if (!Math.isNaN(pctBase)) pctBase = clampHeight(s, space.height, bpy, pctBase);
		// (an anonymous block's children's percentages are of its nearest non-anonymous ancestor's, CSS 2.1 §10.1)
		if (box.anonymous && box.kind == Block && box.parent != null && !space.looseHeight) pctBase = space.height;
		// (in quirks mode an auto height block's too, but for a cell's and an absolutely positioned box's, as Blink's
		// percentage height quirk: the first ancestor with a height, the quirks spec §3.5)
		else if (space.quirks && Math.isNaN(pctBase) && !space.looseHeight && box.kind == Block && s.part != BoxStyle.CELL && !s.absolute)
			pctBase = space.height;
		else if (box.parent == null && Math.isNaN(pctBase) && box.first != null && box.first.flags & Box.FRAMESET != 0)
			pctBase = space.height;
		if (canReuse && ov == null && s.part != BoxStyle.CELL) {
			var hitF = reuseResolved(box, key, space, w, pctBase, s, Math.isNaN(floor) && Math.isNaN(Ratio.of(box)));
			if (hitF >= 0) {
				reused = true;
				return hitF;
			}
		}
		var frags = space.fragments;
		var frag = frags.add(Fragments.BOX, box, w + bpx, 0);
		// (where it is in its formatting context: its border box's left and top, its content box's)
		var bx = space.left + box.marginLeft, by = space.top;
		var cx = bx + bl + pl, cy = by + bt + pt;
		var ownEx = root || space.exclusions == null;
		var ex = ownEx ? Exclusions.take() : space.exclusions;
		// (absolutely positioned descendants wait for their containing block: the nearest positioned box, else the root)
		// (layout/paint containment, transforms, backdrop-filter: the containing block of absolutely positioned and fixed descendants)
		var cbox = box.containsFixed();
		var owner = box.parent == null || s.positioned || cbox;
		var ownPos = owner || space.positioned == null;
		var positioned = ownPos ? Positioned.take() : space.positioned;
		var rootFixed = box.parent == null && box.absolute ? space.fixed : null;
		var ownFixed = !cbox && box.parent == null && rootFixed == null;
		var fixed = cbox ? positioned : box.parent == null ? (rootFixed ?? Positioned.take()) : space.fixed ?? positioned;
		var escaped = space.positioned != null ? space.positioned.boxes.length : 0;
		var escapedFixed = space.fixed != null ? space.fixed.boxes.length : 0;
		// (its floats', positioned boxes' and children's spaces' state, Block's)
		var st = Block.take(this, space, frags, frag, w, bt, pt, bl, pl, bx, by, cx, cy, pctBase, reserve, ex, fr, positioned, fixed, apart);
		// (floats broken in the fragmentainer before whose continuations this box hosts: first, at its content's top)
		// (and boxes' content going on past their fixed height: at its content's top, of no height, the flow not around it)
		if (fr != null && resume != null) for (c in fr.carried(box)) {
			if (!c.box.floating) {
				st.overflow(c.box, c.token);
				continue;
			}
			st.float(c.box, cy, c.token);
			fr.floated(reserve + space.pageTop + bt + pt + st.floatBottom - cy);
		}
		var topCollapses = !root && bt == 0 && pt == 0;
		var autoHeight = Math.isNaN(heightSpec);
		var bottomCollapses = !root && bb == 0 && pb == 0 && autoHeight;
		var topPos = mt > 0 ? mt : 0.0, topNeg = mt < 0 ? mt : 0.0;
		var pos = 0.0, neg = 0.0, y = 0.0;
		var atTop = topCollapses, empty = true, baseline = Math.NaN;
		var clearedThrough = false;
		var clearPos = 0.0, clearNeg = 0.0;
		// (a cleared empty box's top margin joins the next strut, but its clearance already used that margin)
		inline function gap(pos:Float, neg:Float):Float
			return clearedThrough ? Math.max(pos, clearPos) + Math.min(neg, clearNeg) - clearPos - clearNeg : pos + neg;
		// (resumed past its content: only its height left, Fragmentation's after)
		// (content-visibility: hidden: its contents neither laid out nor painted, its size containment's size)
		var done = resume != null && resume.line == BreakToken.PAST || box.style.hidden;
		var hasLines = !done && box.first != null && !hasInFlowBlock(box) && !onlyOutOfFlow(box);
		// (broken: a break taken inside it, its content goes on in the next fragmentainer; sliced: inside a monolithic
		// child, which overflows it, its fragment no taller than the fragmentainer's end)
		var broken = false, sliced = false;
		// (own: what breaks the box itself, its content laid out whole or not)
		var own = contain.has(Size) && box.absolute ? space.fragmentation : fr;
		// (its top as the breaks' bottoms are, past the room kept at the end: what it takes is from there to them)
		if (own != null) own.enter(box, (own == fr ? reserve : 0) + space.pageTop + bt + pt);
		if (box.style.multicol && fr == null && !done && !contain.has(Size)) {
			y = MulticolFlow.layout(this, box, frag, space, w, heightSpec, bl + pl, bt + pt, positioned, fixed);
			empty = y <= 0 && box.first == null;
			atTop = false;
		} else if (hasLines) {
			var ls = st.childSpace(w);
			ls.outsideMarkerOffset = space.outsideMarkerOffset;
			ls.fragmentation = fr;
			ls.pageTop = space.pageTop + bt + pt;
			ls.reserve = reserve;
			// (the floats' room, clearance, floats and absolutely positioned boxes met in the lines: the state's)
			st.lines(ls);
			var r = lines.layout(box, w, ls, frag, bl + pl, bt + pt, pctBase);
			if (r.lines > 0) {
				empty = false;
				atTop = false;
				y = r.height;
				baseline = r.baseline;
				if (fr != null) fr.placed(space.pageTop + bt + pt + y);
			}
			if (fr != null && fr.stopped) broken = true;
		} else {
			var c = done ? null : box.first;
			// (resumed at a child: the ones before it were in the fragmentainers before; after an unforced
			// break its top margins are truncated, css-break-3 §5.2)
			var truncate = false;
			if (resume != null && resume.child != null) {
				c = resume.child;
				truncate = !resume.forced && fr.resume(c) == null;
			}
			// (prev: the in-flow sibling before; last: any, a float too)
			var prev:Null<Box> = null, last:Null<Box> = null;
			// (a long document laid out to a cut: what is past it, or after a child cut short, not yet, Lazy)
			var lazy = fr == null && !apart ? space.lazy : null, cutAfter = false, cutAt:Null<Box> = null;
			while (c != null) {
				if (fr != null && fr.stopped) {
					broken = true;
					break;
				}
				if (lazy != null) {
					if (cutAfter) {
						lazy.stop(box, c);
						cutAt = c;
						break;
					}
					if (lazy.cut(box, c, cy + y + (atTop ? 0 : gap(pos, clearNeg)))) {
						cutAt = c;
						break;
					}
				}
				var cs = c.style;
				// (out of flow: a float placed beside the floats before it, an absolutely positioned box's static place kept;
				// in a fragmentainer a break before it, it whole)
				if (c.floating) {
					if (fr != null && fr.between(box, last, c, reserve + space.pageTop + bt + pt + y)) {
						broken = true;
						break;
					}
					last = c;
					st.float(c, cy + y + (atTop ? 0 : gap(pos, neg)));
					if (fr != null) fr.floated(reserve + space.pageTop + bt + pt + st.floatBottom - cy);
					c = c.next;
					continue;
				}
				if (c.absolute) {
					// (its static place: the content edge on its side, the right one right to left)
					st.absolute(c, bl + pl + (box.style.rtl ? w : 0), bt + pt + y + (atTop ? 0 : gap(pos, neg)));
					c = c.next;
					continue;
				}
				// (class A: between it and the in-flow sibling before it)
				if (fr != null && fr.between(box, prev, c, reserve + space.pageTop + bt + pt + (prev == null && !atTop && !truncate && fr.resume(c) == null ? y
					+ gap(Math.max(pos, predict(c, w).pos), clearNeg) : y))) {
					broken = true;
					break;
				}
				prev = last = c;
				// (where its border box will be: its top margins as they will collapse, or clearance, §9.5.2)
				// (none when truncated, or resumed: a continuation's start has no margin)
				var strut:Strut = truncate || fr != null && fr.resume(c) != null ? {pos: 0.0, neg: 0.0, side: null} : predict(c, w);
				// (a descendant clearing floats whose collapsed margins don't take it past them: it has clearance, its
				// margins not this box's)
				if (!ex.empty && strut.side == null) {
					var cut = predict(c, w, true);
					if (cut.side != null && cy + (atTop ? 0 : y + gap(Math.max(pos, strut.pos), Math.min(neg, strut.neg))) < ex.clear(cut.side)) strut = cut;
				}
				var py = atTop ? 0 : y + gap(Math.max(pos, strut.pos), Math.min(neg, strut.neg));
				var clr = cs.clearSide;
				var cleared = false;
				if ((clr == "left" || clr == "right" || clr == "both") && !ex.empty) {
					var floor = ex.clear(clr) - cy;
					if (floor > py) {
						py = floor;
						cleared = true;
					}
				}
				var space2 = st.childSpace(w);
				space2.top = cy + py;
				var marker = c.first;
				if (box.style.listItem && c.source == null && marker != null && marker.flags & Box.OUTSIDE != 0 && marker.source == box.source)
					space2.outsideMarkerOffset = box.style.rtl ? br + pr : -(bl + pl);
				// (a formatting context's root beside floats: in the room they leave, §9.5)
				var shift = 0.0, beside = false;
				if (formattingRoot(c) && !ex.empty) {
					var cm = c.style.model();
					var ml = auto(cm.margin[3], w), mr = auto(cm.margin[1], w);
					var need = res(cm.margin[1], w) + res(cm.margin[3], w);
					var sw = size(cm.width, w, cm.borderBox, 0);
					if (!Math.isNaN(sw)) need += cm.borderBox ? sw : sw + bpxOf(c, w) else if (c.kind == TableWrapper || c.kind == BlockReplaced) {
						// (a table, a replaced element: its own width, no narrower)
						if (c.context != null) c.context.intrinsic(c, space) else intrinsic(c, space);
						need += c.minContent;
					}
					var definite = !Math.isNaN(sw) && !Math.isNaN(ml) && !Math.isNaN(mr) && c.kind != TableWrapper;
					beside = !definite;
					var borderWidth = 0.0, startEdge = 0.0, rtl = box.style.rtl;
					if (definite) {
						var bpx = bpxOf(c, w), min = size(cm.minWidth, w, cm.borderBox, bpx), max = size(cm.maxWidth, w, cm.borderBox, bpx);
						var content = size(cm.width, w, cm.borderBox, bpx);
						if (!Math.isNaN(max)) content = Math.min(content, max);
						if (!Math.isNaN(min)) content = Math.max(content, min);
						borderWidth = content + bpx;
						startEdge = rtl ? cx + w - mr : cx + ml;
					}
					// (floats beginning lower down can still intersect this border box; one of a definite width the room
					// past its containing block too, where it overflows into a float in its parent's margin)
					var bpy = cm.border[0] + cm.border[2] + res(cm.padding[0], w) + res(cm.padding[2], w);
					var contentHeight = size(cm.height, pctBase, cm.borderBox, bpy);
					var bandHeight = clampHeight(cm, pctBase, bpy, Math.isNaN(contentHeight) ? 0 : contentHeight) + bpy;
					var aL = cx, aR = cx + w;
					if (definite) {
						if (rtl) aL = Math.min(aL, startEdge - borderWidth) else aR = Math.max(aR, startEdge + borderWidth);
						if (rtl) aR = Math.max(aR, startEdge) else aL = Math.min(aL, startEdge);
					}
					var band = ex.band(cy + py, bandHeight, aL, aR);
					while (band.left > aL || band.right < aR) {
						// The start-side float can occupy the margin. Only the border box has to fit.
						if (definite) {
							var start = rtl ? (band.right < aR ? Math.min(startEdge, band.right) : startEdge)
								: (band.left > aL ? Math.max(startEdge, band.left) : startEdge);
							shift = start - startEdge;
							var end = rtl ? (band.left > aL ? band.left : cx + Math.min(0, ml))
								: (band.right < aR ? band.right : cx + w - Math.min(0, mr));
							if (rtl ? start - borderWidth >= end : start + borderWidth <= end) break;
						} else if (band.right - band.left >= need) break;
						var next = ex.nextBelow(cy + py, bandHeight);
						if (next == Math.POSITIVE_INFINITY) break;
						py = next - cy;
						cleared = true;
						band = ex.band(cy + py, bandHeight, aL, aR);
					}
					space2.top = cy + py;
					if (band.left > aL || band.right < aR) {
						if (!definite) {
							var il = into(c, band.onLeft, 3, w), ir = into(c, band.onRight, 1, w);
							space2.width = Math.max(0, band.right - band.left + il + ir);
							shift = band.left - cx - il;
						}
						space2.left = cx + shift;
					} else shift = 0;
				}
				if (fr != null) {
					space2.fragmentation = fr;
					space2.pageTop = space.pageTop + bt + pt + py;
					space2.reserve = reserve;
				}
				// (a fixed height that fits here, its content past it a parallel flow: laid out on its own, its rest carried
				// to the fragmentainers after as a broken float's is, the flow going on after it, as LayoutNG's overflow)
				var sub = fr != null && fr.size < Math.POSITIVE_INFINITY && overflows(c, space2) && fr.resume(c) == null ? fr.sub(fr.size, null) : null;
				var cf = -1;
				if (sub != null) {
					space2.fragmentation = sub;
					c.cacheFragment = -1;
					cf = child(c, space2);
					if (sub.decide()) {
						c.cacheFragment = -1;
						cf = child(c, space2);
					}
					// (its border box past the end itself, broken: as any box is)
					if (frags.end(cf) == Box.NO_END || space2.pageTop + c.topPositive + c.topNegative + frags.height(cf) > fr.size + 0.01) {
						frags.remove(cf);
						space2.fragmentation = fr;
						c.cacheFragment = -1;
						sub = null;
					} else {
						var t = sub.token();
						if (t != null) fr.carry(c, t);
						for (d in sub.deferred) fr.defer(d);
					}
				}
				var cuts = lazy != null ? lazy.count : 0;
				var floatsBefore = ex.count;
				if (sub == null) cf = child(c, space2);
				// (its width the room the floats leave beside its border box's whole height: laid out again in the room
				// beside the height it took, until that room stays the same, LayoutNG's layout opportunities)
				if (sub == null && beside && fr == null) for (_ in 0...4) {
					var band = ex.band(cy + py, frags.height(cf), cx, cx + w);
					// (floats on both sides crossing beside the height it took: no room at all, the next place below)
					var moved = false;
					if (band.right - band.left < -0.01) {
						var next = ex.nextBelow(cy + py, frags.height(cf));
						if (next < Math.POSITIVE_INFINITY) {
							py = next - cy;
							space2.top = cy + py;
							cleared = moved = true;
							band = ex.band(cy + py, frags.height(cf), cx, cx + w);
						}
					}
					var narrowed = band.left > cx || band.right < cx + w;
					var il = into(c, narrowed && band.onLeft, 3, w), ir = into(c, narrowed && band.onRight, 1, w);
					var left = Math.max(band.left, cx) - il, right = Math.min(band.right, cx + w) + ir;
					if (!moved && Math.abs(right - left - space2.width) < 0.01 && Math.abs(left - cx - shift) < 0.01) break;
					frags.remove(cf);
					c.cacheFragment = -1;
					space2.width = Math.max(0, right - left);
					shift = left - cx;
					space2.left = cx + shift;
					cf = child(c, space2);
				}
				// (its layout done, nothing keeping its space: the next child's)
				st.spare = space2;
				if (lazy != null && lazy.reaching) lazy.passed(c, cy + py);
				// (cut short inside: the children after it neither)
				if (lazy != null && lazy.count != cuts) cutAfter = true;
				if (truncate) {
					c.topPositive = 0;
					c.topNegative = 0;
					truncate = false;
				}
				// (the margins before it: with clearance its own don't join them, §9.5.2)
				var prePos = pos, preNeg = neg;
				pos = Math.max(pos, c.topPositive);
				neg = Math.min(neg, c.topNegative);
				var off = offset(c, w, pctBase);
				if (c.through && !cleared) {
					// (its floats where its margins put it, not where it was laid out)
					var placedAt = y + (atTop ? 0 : gap(pos, neg));
					if (Math.abs(placedAt - py) > 0.001 && ex.count > floatsBefore) ex.shift(floatsBefore, placedAt - py);
					frags.adopt(frag, cf, bl + pl + shift + c.marginLeft + off.x, bt + pt + placedAt + off.y);
					pos = Math.max(pos, c.bottomPositive);
					neg = Math.min(neg, c.bottomNegative);
					c = c.next;
					continue;
				}
				var at = y;
				if (cleared) {
					if (atTop) {
						topPos = Math.max(topPos, prePos);
						topNeg = Math.min(topNeg, preNeg);
					}
					atTop = false;
					at = py;
				} else if (atTop) {
					topPos = Math.max(topPos, pos);
					topNeg = Math.min(topNeg, neg);
					atTop = false;
				} else
					at = y + gap(pos, neg);
				// (a monolithic box's continuation: up by what the fragmentainers before took of it)
				var mono = fr != null ? fr.resume(c) : null, before = mono != null && mono.line == BreakToken.MONO ? mono.consumed : 0.0;
				at -= before;
				if (monolithic(c)) c.flags = before > 0 ? c.flags | Box.SLICED : c.flags & ~Box.SLICED;
				frags.adopt(frag, cf, bl + pl + shift + c.marginLeft + off.x, bt + pt + at + off.y);
				empty = false;
				// (a table's no last line box of the block's: an inline-block of one on its bottom edge, as Chromium's)
				var b = c.kind == TableWrapper ? Math.NaN : frags.baseline(cf);
				if (!Math.isNaN(b)) baseline = at + b + off.y;
				y = at + frags.height(cf);
				if (fr != null) fr.placed(space.pageTop + bt + pt + y);
				// (a monolithic box past the fragmentainer's end: a break inside it, its overflow in the next, unless one
				// before it is taken)
				// (its top as unshifted: what it takes here is from there to the end, with what the ones before took)
				// (its overflow, its content past its border box, sliced too)
				var reach = fr != null && monolithic(c) ? space.pageTop + bt + pt + at + extent(frags, cf) : 0.0;
				if (fr != null && reach > fr.size + 0.01) fr.placed(reach);
				if (fr != null && reach > fr.size + 0.01 && fr.monolithic(c, reserve + space.pageTop + bt + pt + at + before)
					|| fr != null && fr.stopped) {
					broken = true;
					if (monolithic(c)) {
						sliced = true;
						c.flags |= Box.SLICED;
					}
					// (the margins before it placed it: none after it here, a break's truncated)
					pos = 0;
					neg = 0;
					break;
				}
				pos = c.bottomPositive;
				neg = c.bottomNegative;
				clearedThrough = cleared && c.through;
				clearPos = clearedThrough ? c.topPositive : 0.0;
				clearNeg = clearedThrough ? c.topNegative : 0.0;
				c = c.next;
			}
			// (cut short: its fixed children past the cut given to their containing block all the same, where their place
			// is theirs (a top or bottom set), not their static one: what the viewport holds is seen as it loads)
			while (cutAt != null) {
				if (cutAt.absolute && cutAt.style.position == "fixed" && (!Lens.isAuto(cutAt.style.inset(0)) || !Lens.isAuto(cutAt.style.inset(2))))
					st.absolute(cutAt, bl + pl + (box.style.rtl ? w : 0), bt + pt + y);
				cutAt = cutAt.next;
			}
			if (fr != null && fr.stopped) broken = true;
		}
		// (a formatting context's root whose float goes on in the next fragmentainer: it goes on there too, past its
		// content, the float in it, what follows it after it, §10.6.7)
		if (root && box.parent != null && fr != null && !broken && fr.carrying(box) && fr.after(box, reserve + space.pageTop + bt + pt + y, true))
			broken = true;
		// (an absolutely positioned box's height past the fragmentainer's end, its content starting before and
		// ending there: a break after the content, the rest of its height in the next; an in-flow box's stays
		// whole yet: tests whose references are such boxes need table cells and monolithic overflow broken too)
		// (size containment's content laid out whole, the box's own height still broken past it: in place of LayoutNG's
		// monolithic overflow, its pages after)
		// (the room kept at the end, a repeated table footer's, its height's too)
		var kept = own == fr ? reserve : 0.0;
		if (own != null && !broken && !autoHeight && (done || kept + space.pageTop + bt + pt < own.size - 0.01)
			&& kept + space.pageTop + bt + pt + heightSpec > own.size + 0.01) {
			own.placed(kept + space.pageTop + bt + pt + heightSpec);
			if (own.after(box, reserve + space.pageTop + bt + pt + y) || own.stopped) broken = true;
		}
		// (a fixed height ending here, its content broken past it: the box whole here, its end edges at its height, its
		// content's overflow on the pages after, the box there of no height, as LayoutNG's at its block end)
		if (broken && fr != null && !autoHeight && !box.absolute && !box.floating && box.parent != null
			&& space.pageTop + bt + pt + heightSpec + pb + bb + reserve <= fr.size + 0.01)
			broken = false;
		// (broken: its end's border, padding and margin are in a later fragmentainer, slice; its height what it holds here)
		// (filling the fragmentainer to its end, as LayoutNG's: its background reaches the page's bottom)
		if (broken) {
			if (!clone) {
				bb = 0;
				pb = 0;
			}
			mb = 0;
			bpy = pt + pb + bt + bb;
			bottomCollapses = false;
			// (the room its cloned ancestors' and its own bottom edges keep aside)
			var end = space.fragmentation.size - space.pageTop - bt - pt - reserve;
			y = sliced ? end : Math.max(y, end);
			if (!autoHeight) heightSpec = y;
		}
		var content = 0.0;
		var bottomPos = mb > 0 ? mb : 0.0, bottomNeg = mb < 0 ? mb : 0.0;
		// (clearance in a self-collapsing child parts the adjoining strut from its parent's bottom margin)
		if (clearedThrough) bottomCollapses = false;
		if (atTop) {
			topPos = Math.max(topPos, pos);
			topNeg = Math.min(topNeg, neg);
		} else if (bottomCollapses) {
			content = y;
		} else
			content = Math.max(0, y + gap(pos, neg));
		// (cut by line-clamp: to its last line's bottom, what is after it overflow)
		if (box.cut != null) {
			var c = box.cut.cacheFragment, k = c < 0 ? -1 : frags.first(c), bottom = 0.0;
			while (k >= 0) {
				if (frags.kind(k) == Fragments.LINE) bottom = Math.max(bottom, frags.y(k) + frags.height(k));
				k = frags.next(k);
			}
			while (c >= 0 && c != frag) {
				bottom += frags.y(c);
				c = frags.parent(c);
			}
			if (c == frag) content = bottom - bt - pt;
		}
		// (a formatting context's root's auto height takes its floats in, §10.6.7)
		else if (root && !ex.empty) content = Math.max(content, ex.lowest() - cy);
		// (size containment: its content's height contain-intrinsic-height's, not its children's)
		if (contain.has(Size)) content = box.style.intrinsicSize(false);
		var h = space.ignoreHeight ? Math.max(0, autoHeight ? content : heightSpec) : clampHeight(s, space.height, bpy, autoHeight ? content : heightSpec);
		if (content > h && !Math.isNaN(floor)) h = Math.max(h, Math.min(content, floor));
		box.through = false;
		// (its top and bottom margins adjoin: no content, border or padding, a zero or auto height, §8.3.1)
		if (atTop && empty && !root && bb == 0 && pb == 0 && (autoHeight || heightSpec == 0) && h == 0) {
			box.through = true;
		} else if (!atTop && bottomCollapses && h == content) {
			bottomPos = Math.max(bottomPos, pos);
			bottomNeg = Math.min(bottomNeg, neg);
		}
		box.topPositive = topPos;
		box.topNegative = topNeg;
		box.bottomPositive = bottomPos;
		box.bottomNegative = bottomNeg;
		if (box.style.part == BoxStyle.CELL) space.cellContentHeight = content + bpy;
		frags.resize(frag, w + bpx, h + bpy);
		// (align-content, Align 3 §5.1: its content, floats too, down in what is left of its height; a button's in its middle)
		if (fr == null && h > content && contentAligned(box)) {
			var a = box.style.alignContent, middle = box.flags & Box.BUTTON != 0 && a == "normal";
			var dy = (h - content) * (middle || a == "center" || a == "safe center" || a == "space-around" || a == "space-evenly" ? 0.5 : a == "end" || a == "flex-end" || a == "safe end" ? 1 : 0);
			if (dy > 0) {
				var k = frags.first(frag);
				while (k >= 0) {
					frags.moveTo(k, frags.x(k), frags.y(k) + dy);
					k = frags.next(k);
				}
				if (!Math.isNaN(baseline)) baseline += dy;
			}
		}
		if (!clone && (resume != null || broken)) frags.setRange(frag, resume != null ? Box.NO_START : 0, broken ? Box.NO_END : 0);
		// (layout containment: no baseline for its parent, Contain 2 §3.2)
		if (!contain.has(Layout)) {
			// (a block-axis scroll container exports its bottom margin edge as its last baseline, Align 3 §9.1)
			if (box.style.scrollContainer) frags.setBaseline(frag, h + bpy + bottomPos + bottomNeg);
			else if (!Math.isNaN(baseline)) frags.setBaseline(frag, bt + pt + baseline);
		}
		// (the absolutely positioned boxes this is the containing block of: its padding box, the root's
		// the initial containing block, §10.1)
		if (box.parent == null) {
			var off:BoxOffset = fr == null ? offset(box, space.width, space.height) : {x: 0.0, y: 0.0};
			var ix = -box.marginLeft - off.x, iy = -(topPos + topNeg) - off.y;
			if (s.positioned || cbox)
				place(positioned, frag, space, bl, bt, w + pl + pr, h + pt + pb, resume != null || broken, fixed);
			else
				place(positioned, frag, space, ix, iy, space.width, space.height, resume != null, fixed);
			// Positioned descendants can leave fixed boxes for the viewport as they are laid out.
			if (fixed != positioned && rootFixed == null) {
				repeat(fixed, frag, space, bl + pl, bt + pt, ix, iy);
				var r = space.repeated;
				place(fixed, frag, space, ix, iy, r != null ? r.width : space.width, r != null ? r.height : space.height, false, fixed);
			}
		} else if (owner)
			place(positioned, frag, space, bl, bt, w + pl + pr, h + pt + pb, resume != null || broken, fixed);
		// (a box whose layout left absolutely positioned boxes outside it is not reused from the cache)
		var leaked = (space.positioned != null && space.positioned.boxes.length > escaped) || (space.fixed != null && space.fixed.boxes.length > escapedFixed);
		box.flags = leaked ? box.flags | Box.ESCAPES : box.flags & ~Box.ESCAPES;
		st.give();
		if (ownEx && ex.empty) ex.give();
		if (ownPos) positioned.give();
		if (ownFixed) fixed.give();
		lastContentW = w;
		lastPctH = pctBase;
		return frag;
	}

	// (a block container whose content is aligned in it: a formatting context of its own)
	static inline function contentAligned(box:Box):Bool
		return (box.kind == Block || box.kind == InlineBlock) && !box.anonymous && box.style.part != BoxStyle.CELL && (box.flags & Box.BUTTON != 0 || box.style.alignContent != "normal");

	static function bpxOf(b:Box, cb:Float):Float {
		var m = b.style.model();
		return m.border[1] + m.border[3] + res(m.padding[1], cb) + res(m.padding[3], cb);
	}

	// (the root has no parent formatting context to place its float)
	@:allow(helder.engine.ui.flow.TableFlow)
	static inline function alignRootFloat(box:Box, available:Float, width:Float) {
		if (box.parent == null && box.floating && box.style.floatSide == "right")
			box.marginLeft = available - width - box.marginRight;
	}

	// (in-flow and block-level: what makes a block container's contents blocks, not lines)
	static inline function inFlowBlock(b:Box):Bool
		return b.blockLevel && !b.floating && !b.absolute;

	@:allow(helder.engine.ui.flow) static function hasInFlowBlock(box:Box):Bool {
		var c = box.first;
		while (c != null) {
			if (inFlowBlock(c)) return true;
			c = c.next;
		}
		return false;
	}

	// (a container whose children are all floats or absolutely positioned: laid out as blocks)
	@:allow(helder.engine.ui.flow) static function onlyOutOfFlow(box:Box):Bool {
		var c = box.first;
		while (c != null) {
			if (!c.floating && !c.absolute) return false;
			c = c.next;
		}
		return true;
	}

	// (a negative margin of a formatting context's root narrowed by floats, on a side with a float, a zero-width one
	// too: undone, it doesn't take the root into the float, as LayoutNG)
	static function into(c:Box, float:Bool, side:Int, cb:Float):Float
		return float ? Math.min(0, res(c.style.model().margin[side], cb)) : 0;

	// (the top margins that will collapse into a child's: its own and its first in-flow descendants' while
	// nothing parts them, before it is laid out)
	// (beside floats: a descendant that clears them is taken to have clearance, its margins not the parent's)
	static function predict(c:Box, cb:Float, floats = false):Strut {
		var pos = 0.0, neg = 0.0, side:Null<String> = null;
		// (the sides of floats passed on the way: one clearing them has clearance, its margins not joining, and a
		// formatting context's root is kept from them alike)
		var passed = "";
		inline function cleared(f:Box):Bool {
			var s = f.style.clearSide;
			return clears(f) && (floats || s == "both" && passed != "" || passed.indexOf(s) >= 0) || passed != "" && formattingRoot(f);
		}
		var b = c;
		while (b != null) {
			var m = b.style.model();
			var v = res(m.margin[0], cb);
			if (v > 0) pos = Math.max(pos, v) else neg = Math.min(neg, v);
			if (formattingRoot(b) || m.border[0] > 0 || res(m.padding[0], cb) > 0) break;
			// (out-of-flow ones aside: they don't part a box's margins from its first child's)
			var f = b.first;
			while (f != null && (f.absolute || f.floating)) {
				if (f.floating) passed += f.style.floatSide;
				f = f.next;
			}
			if (f != null && inFlowBlock(f)) {
				if (cleared(f)) {
					if (floats && clears(f)) side = f.style.clearSide;
					break;
				}
				b = f;
				continue;
			}
			// (an empty block inside: its bottom margin joins them too, and its next sibling's top one, unless that one
			// has clearance, §8.3.1)
			if (b == c || f != null || !empty(b, cb)) break;
			var v = res(m.margin[2], cb);
			if (v > 0) pos = Math.max(pos, v) else neg = Math.min(neg, v);
			var n = b.next;
			while (n != null && n.absolute) n = n.next;
			if (n == null || !inFlowBlock(n)) break;
			if (cleared(n)) {
				if (floats && clears(n)) side = n.style.clearSide;
				break;
			}
			b = n;
		}
		return {pos: pos, neg: neg, side: side};
	}

	static inline function clears(b:Box):Bool {
		var c = b.style.clearSide;
		return c == "left" || c == "right" || c == "both";
	}

	// (a block its margins collapse through before it is laid out: no content, no border, padding or height)
	static function empty(b:Box, cb:Float):Bool {
		var m = b.style.model();
		if (b.kind != Block || formattingRoot(b) || m.border[0] > 0 || m.border[2] > 0 || res(m.padding[0], cb) > 0 || res(m.padding[2], cb) > 0)
			return false;
		var h = Lens.resolve(m.height, Math.NaN, Math.NaN), min = Lens.resolve(m.minHeight, Math.NaN, 0);
		return (Math.isNaN(h) || h == 0) && !(min > 0);
	}

	// ---- absolutely positioned boxes (§10.3.7, §10.6.4)

	// The positioned document root itself uses the viewport. Its fixed descendants may use it too.
	@:allow(helder.engine.ui.box.DocumentView)
	function positionedDocument(box:Box, space:Space):Int {
		var fixed = new Positioned();
		space.fixed = fixed;
		var at = positionedBox(box, space, box.style.rtl ? space.width : 0, 0, space.width, space.height, box.style.rtl);
		space.fragments.moveTo(at.fragment, at.x, at.y);
		place(fixed, at.fragment, space, -at.x, -at.y, space.width, space.height);
		return at.fragment;
	}

	// (each laid out in a containing block at cbx, cby of cbw by cbh in owner's border box; in a fragmentainer,
	// deferred to its host when split, owner broken across fragmentainers, or when it doesn't fit)
	public function place(list:Positioned, owner:Int, space:Space, cbx:Float, cby:Float, cbw:Float, cbh:Float, split = false, ?fixed:Positioned) {
		var frags = space.fragments, fr = space.fragmentation;
		var fixed = fixed ?? space.fixed;
		var spans:Null<Map<Int, ObjectMap<Box, {first:Int, last:Int}>>> = null;
		var k = 0;
		while (k < list.boxes.length) {
			// (given more than once, a flex item's measured and laid out: where its last layout left it)
			if (fr == null && k + 1 < list.boxes.length && list.boxes.indexOf(list.boxes[k], k + 1) >= 0) {
				k++;
				continue;
			}
			var b = list.boxes[k], containing = frags.box(owner);
			var source = list.fragments[k], target = owner;
			var from = frags.absolute(source), to = frags.absolute(owner);
			var x = cbx, y = cby, w = cbw, h = cbh;
			var sx = from.x - to.x + list.xs[k], sy = from.y - to.y + list.ys[k];
			if (fr == null && b.style.position == "absolute") {
				var span = b.parent, limit = containing;
				while (span != null && span != limit && !(span.kind == Inline && span.style.positioned)) span = span.parent;
				if (span != null && span != limit) {
					// (the span's fragments are in the block around it, where the box's static place is too: that
					// block's walked, not the owner's whole tree (the root's: the document's, each slice of a long one))
					var around = span.parent;
					while (around != null && around.kind == Inline) around = around.parent;
					var within = source;
					while (within >= 0 && within != owner && frags.box(within) != around) within = frags.parent(within);
					if (within < 0) within = owner;
					if (spans == null) spans = new Map();
					var found = spans.get(within);
					if (found == null) spans.set(within, found = positionedSpans(frags, within));
					var range = found.get(span);
					if (range == null && within != owner) {
						if (!spans.exists(owner)) spans.set(owner, positionedSpans(frags, owner));
						range = spans.get(owner).get(span);
					}
					if (range != null) {
						var bounds = inlineContainingBlock(frags, span, range.first, range.last);
						x = bounds.x - to.x;
						y = bounds.y - to.y;
						w = bounds.w;
						h = bounds.h;
						containing = span;
						target = range.first;
						// (a direct inline candidate's static position was recorded in its line before relative offsets)
						var p = b.parent, start = frags.box(source);
						while (p != null && p != start && p != limit) {
							if (p.kind == Inline) {
								var off = offset(p, frags.width(source), Math.NaN);
								sx += off.x;
								sy += off.y;
							}
							p = p.parent;
						}
					}
				}
			}
			sx -= x;
			sy -= y;
			if (space.repeated != null && b.style.position == "fixed") space.repeated.places.set(b, {x: sx, y: sy});
			var d:Null<Deferred> = fr == null || b.style.position != "absolute" ? null : {box: b, owner: frags.box(owner), x: sx, y: sy, cbx: cbx, cby: cby, cbw: cbw,
				cbh: cbh, align: list.aligns[k]};
			if (d != null && split) {
				fr.defer(d);
				k++;
				continue;
			}
			var fixedCount = fixed?.boxes.length ?? 0;
			var anchors = b.style.usesAnchor ? Anchors.collect(frags, owner, to.x + x, to.y + y) : null;
			var f = positionedBox(b, space, sx, sy, w, h, containing.style.rtl, list.aligns[k], fixed, anchors);
			if (d != null && space.pageTop + y + f.y + extent(frags, f.fragment, true) > fr.size + 0.01) {
				if (fixed != null) fixed.truncate(fixedCount);
				fr.defer(d);
			} else {
				var at = target == owner ? to : frags.absolute(target);
				frags.adopt(target, f.fragment, to.x - at.x + x + f.x, to.y - at.y + y + f.y);
				frags.inheritPositionedClips(f.fragment, source, owner);
			}
			k++;
		}
	}

	// (one walk of a block's fragments, since multiple candidates can share an inline containing block)
	static function positionedSpans(frags:Fragments, owner:Int):ObjectMap<Box, {first:Int, last:Int}> {
		var spans = new ObjectMap<Box, {first:Int, last:Int}>();
		function find(id:Int) {
			var child = frags.first(id);
			while (child >= 0) {
				if (frags.kind(child) == Fragments.SPAN) {
					var span = frags.box(child);
					if (span.style.positioned) {
						var range = spans.get(span);
						if (range == null) spans.set(span, {first: child, last: child}) else range.last = child;
					}
				}
				find(child);
				child = frags.next(child);
			}
		}
		find(owner);
		return spans;
	}

	// (the padding edges at inline-start of the first fragment and inline-end of the last)
	static function inlineContainingBlock(frags:Fragments, span:Box, first:Int, last:Int):{x:Float, y:Float, w:Float, h:Float} {
		var a = frags.absolute(first), b = frags.absolute(last);
		var border = span.style.model().border, rtl = span.style.rtl;
		var x = (rtl ? b.x : a.x) + border[3];
		var right = rtl ? a.x + frags.width(first) : b.x + frags.width(last);
		var y = a.y + border[0];
		return {x: x, y: y, w: Math.max(0, right - border[1] - x), h: Math.max(0, b.y + frags.height(last) - border[2] - y)};
	}

	// (a page's fixed boxes its layout didn't come to: at their static place on the page it did, else at x
	// and y in the root's fragment, its content box's start; cx and cy: the page area there)
	public static function repeat(list:Positioned, root:Int, space:Space, x:Float, y:Float, cx:Float, cy:Float) {
		var r = space.repeated;
		if (r == null) return;
		for (b in r.boxes) if (list.boxes.indexOf(b) < 0) {
			var at = r.places.get(b);
			if (at == null) list.add(b, root, x, y) else list.add(b, root, cx + at.x, cy + at.y);
		}
	}

	// (its border box's place in its containing block, given its static place there: CSS 2.1's equations)
	public function positionedBox(b:Box, space:Space, sx:Float, sy:Float, cbw:Float, cbh:Float, rtl:Bool, ?align:Array<Float>,
			?fixed:Positioned, ?anchors:Map<String, Anchors.AnchorRect>):PlacedOut {
		var s = b.style.model();
		var pl = res(s.padding[3], cbw), pr = res(s.padding[1], cbw), pt = res(s.padding[0], cbw), pb = res(s.padding[2], cbw);
		var bpx = pl + pr + s.border[1] + s.border[3], bpy = pt + pb + s.border[0] + s.border[2];
		var left = auto(b.style.inset(3), cbw), right = auto(b.style.inset(1), cbw);
		var top = auto(b.style.inset(0), cbh), bottom = auto(b.style.inset(2), cbh);
		var ml = auto(s.margin[3], cbw), mr = auto(s.margin[1], cbw), mt = auto(s.margin[0], cbw), mb = auto(s.margin[2], cbw);
		var replaced = b.kind == BlockReplaced || b.kind == InlineReplaced;
		var w = replaced ? replacedSize(b, cbw, cbh, bpx, bpy).w : size(s.width, cbw, s.borderBox, bpx);
		var minW = size(s.minWidth, cbw, s.borderBox, bpx), maxW = size(s.maxWidth, cbw, s.borderBox, bpx);
		var anchorH = Math.NaN;
		if (anchors != null && b.style.usesAnchor) {
			var r = b.style.rare, defAnc = r.positionAnchor;
			if (r.anchorInsets != null) {
				if (r.anchorInsets[0] != null) top = Anchors.resolveInset(r.anchorInsets[0], 0, defAnc, anchors, cbw, cbh, rtl);
				if (r.anchorInsets[1] != null) right = Anchors.resolveInset(r.anchorInsets[1], 1, defAnc, anchors, cbw, cbh, rtl);
				if (r.anchorInsets[2] != null) bottom = Anchors.resolveInset(r.anchorInsets[2], 2, defAnc, anchors, cbw, cbh, rtl);
				if (r.anchorInsets[3] != null) left = Anchors.resolveInset(r.anchorInsets[3], 3, defAnc, anchors, cbw, cbh, rtl);
			}
			if (r.anchorSizes != null) {
				inline function adj(v:Float, bp:Float):Float
					return Math.isNaN(v) ? Math.NaN : (s.borderBox ? Math.max(0, v - bp) : v);
				if (r.anchorSizes[0] != null) w = adj(Anchors.resolveSize(r.anchorSizes[0], true, defAnc, anchors, cbw, cbh), bpx);
				if (r.anchorSizes[1] != null) anchorH = adj(Anchors.resolveSize(r.anchorSizes[1], false, defAnc, anchors, cbw, cbh), bpy);
				if (r.anchorSizes[2] != null) minW = adj(Anchors.resolveSize(r.anchorSizes[2], true, defAnc, anchors, cbw, cbh), bpx);
				if (r.anchorSizes[4] != null) maxW = adj(Anchors.resolveSize(r.anchorSizes[4], true, defAnc, anchors, cbw, cbh), bpx);
			}
		}
		var staticRtl = b.parent?.style.rtl ?? b.style.rtl;
		var ratio = !replaced && !Math.isNaN(Ratio.of(b));
		// (an aspect-ratio's auto width: its height's through it, the height set or what top and bottom leave,
		// unless left and right give the width)
		if (ratio && Math.isNaN(w) && (Math.isNaN(left) || Math.isNaN(right))) {
			var hs = size(s.height, cbh, s.borderBox, bpy);
			if (Math.isNaN(hs) && !Math.isNaN(top) && !Math.isNaN(bottom))
				hs = Math.max(0, cbh - top - bottom - (Math.isNaN(mt) ? 0 : mt) - (Math.isNaN(mb) ? 0 : mb) - bpy);
			if (!Math.isNaN(hs)) w = Ratio.width(b, clampHeight(s, cbh, bpy, hs), bpx, bpy);
			// (no narrower than its content, its min-width auto, Sizing 4 §5.1)
			if (!Math.isNaN(w) && Lens.isAuto(s.minWidth) && !b.style.clips) {
				if (b.context != null) b.context.intrinsic(b, space) else intrinsic(b, space);
				w = Math.max(w, b.minContent - bpx);
			}
		}
		function shrink(avail:Float):Float {
			if (b.context != null) b.context.intrinsic(b, space) else intrinsic(b, space);
			return Math.min(Math.max(b.minContent, avail), b.maxContent) - bpx;
		}
		// (a popover's, a modal dialog's fit-content, the insets' room its)
		if (Math.isNaN(w) && !replaced) w = sizing(b, space, cbw - (Math.isNaN(left) ? 0 : left) - (Math.isNaN(right) ? 0 : right), ml, mr, bpx,
			() -> if (b.context != null) b.context.intrinsic(b, space) else intrinsic(b, space));
		// (its self-alignment in the inset-modified containing block, both insets set: its own size, fit-content)
		var jx = selfAligned(b, true, rtl), jy = selfAligned(b, false, rtl);
		function horizontal(w:Float):{x:Float, w:Float} {
			var l = left, r = right, a = ml, c = mr;
			// (not stretched: its own width, fit-content; auto margins then take the room, else it's aligned)
			if (jx != "" && !Math.isNaN(l) && !Math.isNaN(r) && Math.isNaN(w)) w = shrink(cbw - l - r - (Math.isNaN(a) ? 0 : a) - (Math.isNaN(c) ? 0 : c));
			if (jx != "" && !Math.isNaN(l) && !Math.isNaN(r) && !Math.isNaN(a) && !Math.isNaN(c)) {
				l = aligned(l, cbw - l - r, w + bpx + a + c, jx, cbw);
			} else if (Math.isNaN(l) && Math.isNaN(w) && Math.isNaN(r)) {
				if (Math.isNaN(a)) a = 0;
				if (Math.isNaN(c)) c = 0;
				if (align != null) {
					w = shrink(cbw - sx - a - c);
					l = sx + (align[2] - (w + bpx + a + c)) * align[4];
				} else if (staticRtl) {
					r = cbw - sx;
					w = shrink(cbw - r - a - c);
					l = cbw - r - a - c - w - bpx;
				} else {
					l = sx;
					w = shrink(cbw - l - a - c);
				}
			} else if (!Math.isNaN(l) && !Math.isNaN(w) && !Math.isNaN(r)) {
				var rest = cbw - l - r - w - bpx;
				if (Math.isNaN(a) && Math.isNaN(c)) {
					a = c = rest / 2;
					if (a < 0) {
						if (rtl) {
							c = 0;
							a = rest;
						} else {
							a = 0;
							c = rest;
						}
					}
				} else if (Math.isNaN(a))
					a = rest - c
				else if (Math.isNaN(c))
					c = rest - a
				else if (rtl) l = cbw - r - a - c - w - bpx;
			} else {
				if (Math.isNaN(a)) a = 0;
				if (Math.isNaN(c)) c = 0;
				if (Math.isNaN(l) && Math.isNaN(w)) {
					w = shrink(cbw - r - a - c);
					l = cbw - r - a - c - w - bpx;
				} else if (Math.isNaN(l) && Math.isNaN(r)) {
				if (align != null) l = sx + (align[2] - (w + bpx + a + c)) * align[4] else if (staticRtl) {
						r = cbw - sx;
						l = cbw - r - a - c - w - bpx;
					} else
						l = sx;
				} else if (Math.isNaN(w) && Math.isNaN(r)) {
					w = shrink(cbw - l - a - c);
				} else if (Math.isNaN(l)) {
					l = cbw - r - a - c - w - bpx;
				} else if (Math.isNaN(w)) {
					w = Math.max(0, cbw - l - r - a - c - bpx);
				}
			}
			return {x: l + a, w: Math.max(0, w)};
		}
		// Re-solve with the original insets and margins after a min/max constraint.
		var used = horizontal(w);
		if (!Math.isNaN(maxW) && used.w > maxW) used = horizontal(maxW);
		if (!Math.isNaN(minW) && used.w < minW) used = horizontal(minW);
		var cs = space.child(cbw, cbh);
		if (fixed != null) cs.fixed = fixed;
		cs.fixedWidth = used.w + bpx;
		cs.exclusions = null;
		cs.left = 0;
		cs.top = 0;
		var selfY = jy != "" && !Math.isNaN(top) && !Math.isNaN(bottom) && !Math.isNaN(mt) && !Math.isNaN(mb);
		var stretch = !replaced && !ratio && jy == "" && !StringTools.endsWith(b.style.heightKeyword(), "-content") && Math.isNaN(anchorH) && Math.isNaN(size(s.height, cbh, s.borderBox, bpy)) && !Math.isNaN(top) && !Math.isNaN(bottom);
		if (!Math.isNaN(anchorH)) {
			cs.fixedHeight = clampHeight(s, cbh, bpy, Math.max(0, anchorH)) + bpy;
		} else if (stretch) {
			var available = cbh - top - bottom - (Math.isNaN(mt) ? 0 : mt) - (Math.isNaN(mb) ? 0 : mb) - bpy;
			cs.fixedHeight = clampHeight(s, cbh, bpy, Math.max(0, available)) + bpy;
		}
		// (the cache's where it is laid out as before: its width, its containing block's height, a stretched height are
		// the key; the root's hundreds each slice of a long document, MDN's annotations; on pages, exact's, afresh: a
		// fixed box and what it holds on each)
		if (space.exact) b.uncache();
		var f = child(b, cs);
		var frags = space.fragments;
		// A table wrapper's layout determines its intrinsic height before it is stretched.
		if (stretch && b.kind == TableWrapper) frags.resize(f, frags.width(f), cs.fixedHeight);
		var h = frags.height(f);
		var t = top, bt = bottom, a = mt, c = mb;
		if (Math.isNaN(t) && Math.isNaN(bt)) {
			if (Math.isNaN(a)) a = 0;
			t = sy;
			if (align != null) t += (align[3] - (h + a + (Math.isNaN(c) ? 0 : c))) * align[5];
		} else if (selfY) {
			t = aligned(t, cbh - t - bt, h + a + c, jy, cbh);
		} else if (!Math.isNaN(t) && !Math.isNaN(bt)) {
			var rest = cbh - t - bt - h;
			// (equal auto margins, negative too: §10.6.4 has no rule against it, unlike §10.3.7)
			if (Math.isNaN(a) && Math.isNaN(c)) a = rest / 2 else if (Math.isNaN(a)) a = rest - c;
		} else {
			if (Math.isNaN(a)) a = 0;
			if (Math.isNaN(c)) c = 0;
			if (Math.isNaN(t)) t = cbh - bt - a - c - h;
		}
		return {fragment: f, x: used.x, y: t + a};
	}

	// (an absolutely positioned box's justify-self or align-self, start and end as they fall in its containing
	// block's left to right and top to bottom; "": normal, stretch, auto, which CSS 2.1's rules place)
	static function selfAligned(b:Box, justify:Bool, rtl:Bool):String {
		var v = justify ? b.style.justifySelf : b.style.alignSelf;
		if (StringTools.startsWith(v, "safe ") || StringTools.startsWith(v, "unsafe ")) v = v.substr(v.indexOf(" ") + 1);
		return switch v {
			case "center": "center";
			case "start" | "flex-start": justify && rtl ? "end" : "start";
			case "end" | "flex-end": justify && rtl ? "start" : "end";
			case "self-start": justify && b.style.rtl ? "end" : "start";
			case "self-end": justify && b.style.rtl ? "start" : "end";
			// (a baseline's fallback: start, last baseline's end)
			case "baseline" | "first baseline": justify && rtl ? "end" : "start";
			case "last baseline": justify && rtl ? "start" : "end";
			case "left": justify ? "start" : "";
			case "right": justify ? "end" : "";
			case _: "";
		}
	}

	// (where its margin box starts, size large, aligned in the inset-modified containing block from p0, room
	// large; overflowing it, shifted into the containing block where it fits, at its start where it doesn't,
	// as Position 3 §4.4 and Chromium)
	static function aligned(p0:Float, room:Float, size:Float, how:String, cb:Float):Float {
		var p = how == "end" ? p0 + room - size : how == "center" ? p0 + (room - size) / 2 : p0;
		if (size > room) p = size > cb ? 0 : Math.max(0, Math.min(p, cb - size));
		return p;
	}

	// (how far a fragment reaches down from its top, including overflow unless it clips; positioned-only
	// for the absolute boxes that paginate separately from the in-flow contents)
	@:allow(helder.engine.ui.box.PagedView)
	static function extent(f:Fragments, id:Int, positionedOnly = false):Float {
		var b = f.box(id);
		var h = !positionedOnly || b.style.position == "absolute" ? f.height(id) : Math.NEGATIVE_INFINITY;
		if (f.kind(id) == Fragments.BOX && b.style.clips) return h;
		var k = f.first(id);
		while (k >= 0) {
			var e = f.y(k) + extent(f, k, positionedOnly);
			if (e > h) h = e;
			k = f.next(k);
		}
		return h;
	}

	// (whole wherever it is: a replaced element, a scroll container, one with layout or size containment)
	// (an in-flow block of a fixed height, not monolithic: its content past its height a parallel flow on pages)
	static function overflows(b:Box, space:Space):Bool
		return b.kind == Block && !b.floating && !b.absolute && !monolithic(b) && !Math.isNaN(size(b.style.height, space.height, b.style.borderBox, 0));

	public static function monolithic(b:Box):Bool {
		var c = b.style.containment;
		return b.kind == BlockReplaced || b.kind == InlineReplaced || scrolls(b.style) || c.has(Layout) || c.has(Size);
	}

	static inline function scrolls(s:BoxStyle):Bool
		return s.scrolls;

	// (a scroll container: overflow hidden, auto or scroll; clip makes none, Overflow 3 §3)
	static inline function scrollContainer(s:BoxStyle):Bool
		return s.scrollContainer;

	// (a new block formatting context's root: no margin collapses across it, §8.3.1, §9.4.1; a flex or grid
	// item too, Flexbox §4, Grid §6)
	@:allow(helder.engine.ui.box) static function formattingRoot(box:Box):Bool {
		var s = box.style;
		if (box.parent == null || box.kind != Block) return true;
		var inner = box.parent.style.inner;
		// (layout and paint containment: an independent formatting context, Contain 2 §3.2, §3.4)
		return contentAligned(box) || scrollContainer(s) && !viewportOverflow(box) || s.inner == BoxStyle.FLOW_ROOT || s.multicol || box.floating || box.absolute || s.containment.has(Layout)
			|| s.containment.has(Paint) || box.parent.kind == Container && (inner == BoxStyle.FLEX || inner == BoxStyle.GRID);
	}

	// Lay out one column slice of a multi-column container `box` (children `[start, stop)` or its inline lines)
	// into a fresh anonymous column fragment under `space.fragmentation`.
	@:allow(helder.engine.ui.flow) function layoutMulticolSlice(box:Box, start:Null<Box>, stop:Null<Box>, isLines:Bool, space:Space,
			colW:Float):{frag:Int, height:Float} {
		var frags = space.fragments;
		var fr = space.fragmentation;
		var resume = fr != null ? fr.resume(box) : null;
		var colFrag = frags.add(Fragments.BOX, new Box(Block, box.style.anonymousChild()), colW, 0);
		var ex = Exclusions.take();
		var positioned = space.positioned ?? Positioned.take();
		var fixed = space.fixed ?? positioned;
		var st = Block.take(this, space, frags, colFrag, colW, 0, 0, 0, 0, 0, 0, 0, 0, space.height, 0, ex, fr, positioned, fixed, false);
		if (fr != null) fr.enter(box, 0);
		var y = 0.0;
		if (isLines) {
			var ls = st.childSpace(colW);
			ls.fragmentation = fr;
			ls.pageTop = 0;
			ls.reserve = 0;
			st.lines(ls);
			var r = lines.layout(box, colW, ls, colFrag, 0, 0, space.height);
			if (r.lines > 0) {
				y = r.height;
				if (fr != null) fr.placed(y);
			}
		} else {
			var c = resume != null && resume.child != null ? resume.child : start;
			var truncate = resume != null && resume.child != null && !resume.forced && fr.resume(c) == null;
			var pos = 0.0, neg = 0.0, atTop = true;
			var prev:Null<Box> = null, last:Null<Box> = null;
			while (c != null && c != stop) {
				if (fr != null && fr.stopped) break;
				if (c.floating) {
					if (fr != null && fr.between(box, last, c, y)) break;
					last = c;
					st.float(c, y + (atTop ? 0 : pos + neg));
					if (fr != null) fr.floated(st.floatBottom);
					c = c.next;
					continue;
				}
				if (c.absolute) {
					st.absolute(c, box.style.rtl ? colW : 0, y + (atTop ? 0 : pos + neg));
					c = c.next;
					continue;
				}
				if (fr != null && fr.between(box, prev, c, prev == null && !atTop && !truncate && fr.resume(c) == null ? y + Math.max(pos, predict(c, colW).pos) + neg : y)) break;
				prev = last = c;
				var strut:Strut = truncate || fr != null && fr.resume(c) != null ? {pos: 0.0, neg: 0.0, side: null} : predict(c, colW);
				var py = atTop ? 0.0 : y + Math.max(pos, strut.pos) + Math.min(neg, strut.neg);
				var cs = st.childSpace(colW);
				cs.fragmentation = fr;
				cs.pageTop = py;
				cs.reserve = 0;
				var cf = child(c, cs);
				var ch = frags.height(cf);
				if (fr != null && fr.stopped) {
					// If child broke partially and placed content, adopt it; otherwise stop.
					if (ch > 0) {
						frags.adopt(colFrag, cf, c.marginLeft, py);
						y = Math.max(y, py + ch);
					}
					break;
				}
				frags.adopt(colFrag, cf, c.marginLeft, py);
				var endY = py + ch;
				if (endY > y) y = endY;
				if (fr != null) fr.placed(y);
				pos = c.bottomPositive;
				neg = c.bottomNegative;
				atTop = false;
				truncate = false;
				c = c.next;
			}
		}
		if (!ex.empty && ex.lowest() > y) y = ex.lowest();
		frags.resize(colFrag, colW, y);
		st.give();
		ex.give();
		return {frag: colFrag, height: y};
	}

	// (the body whose overflow is the viewport's, the root's visible, neither contained, Overflow 3 §3.3: its own
	// visible)
	static function viewportOverflow(box:Box):Bool {
		var r = box.parent;
		return box.flags & Box.BODY != 0 && r != null && r.parent == null && !r.style.clips && r.style.containment == None
			&& box.style.containment == None;
	}

	// (a formatting context's root a long document's cut goes into: an in-flow block in a block's flow or a flex
	// row's item (where FlexFlow passes the cut on), as tall as its content wherever it can scroll, its
	// children's tops the document's still; a whole specification in a div with overflow: hidden, as ecmarkup's)
	@:allow(helder.engine.ui.box) static function cutInto(box:Box):Bool {
		var p = box.parent;
		if (box.kind != Block || box.floating || box.absolute || p == null || p.kind != Block && p.kind != Container) return false;
		var m = box.style.model();
		return !box.style.scrollContainer || Lens.isAuto(m.height) && Lens.isAuto(m.maxHeight);
	}

	// The content width, the used side margins on the box (§10.3.3; shrink-to-fit §10.3.9).
	function width(box:Box, s:BoxStyle, space:Space, bpx:Float, bpy:Float, height:Float):Float {
		var cb = space.width;
		var ml = auto(s.margin[3], cb), mr = auto(s.margin[1], cb);
		var minW = Math.max(0, size(s.minWidth, cb, s.borderBox, bpx));
		var maxW = size(s.maxWidth, cb, s.borderBox, bpx);
		if (Math.isNaN(minW)) minW = 0;
		var w:Float;
		if (!Math.isNaN(space.fixedWidth)) {
			box.marginLeft = Math.isNaN(ml) ? 0 : ml;
			box.marginRight = Math.isNaN(mr) ? 0 : mr;
			return Math.max(0, space.fixedWidth - bpx);
		}
		var spec = size(s.width, cb, s.borderBox, bpx);
		if (Math.isNaN(spec) && (s.contentSized || button(box))) spec = sizing(box, space, cb, ml, mr, bpx, () -> intrinsic(box, space));
		// (an auto width through an aspect-ratio from a height that is definite)
		if (Math.isNaN(spec) && !Math.isNaN(height)) spec = Ratio.width(box, clampHeight(s, space.height, bpy, height), bpx, bpy);
		// (a table's caption is laid out as a block in its table's width)
		if (box.blockLevel && box.kind != InlineBlock && !box.floating && !box.absolute || box.style.part == BoxStyle.CAPTION) {
			var rtl = box.parent != null && box.parent.style.rtl;
			w = solve(box, spec, ml, mr, cb, bpx, rtl);
			if (!Math.isNaN(maxW) && w > maxW) w = solve(box, maxW, ml, mr, cb, bpx, rtl);
			if (w < minW) w = solve(box, minW, ml, mr, cb, bpx, rtl);
			return Math.max(0, w);
		}
		box.marginLeft = Math.isNaN(ml) ? 0 : ml;
		box.marginRight = Math.isNaN(mr) ? 0 : mr;
		if (Math.isNaN(spec)) {
			intrinsic(box, space);
			var available = cb - box.marginLeft - box.marginRight;
			spec = Math.min(Math.max(box.minContent, available), box.maxContent) - bpx;
		}
		w = spec;
		if (!Math.isNaN(maxW) && w > maxW) w = maxW;
		if (w < minW) w = minW;
		return Math.max(0, w);
	}

	// (a button in a block's flow: an auto width is its content's, HTML §15.5.2; a flex or grid item's is its container's)
	static function button(box:Box):Bool {
		if (box.flags & Box.BUTTON == 0 || box.absolute || box.floating || !box.blockLevel || !Lens.isAuto(box.style.model().width)) return false;
		var p = box.parent;
		return p == null || p.kind != Container || p.style.inner != BoxStyle.FLEX && p.style.inner != BoxStyle.GRID;
	}

	// (width's min-content, max-content or fit-content, Sizing 3 §3.2: its content width from its intrinsic sizes, the
	// room its margins leave the fit's; NaN: none of them)
	public static function sizing(box:Box, space:Space, cb:Float, ml:Float, mr:Float, bpx:Float, intrinsic:() -> Void):Float {
		var k = box.style.widthKeyword();
		if (k != "min-content" && k != "max-content" && button(box)) k = "fit-content";
		if (k != "min-content" && k != "max-content" && k != "fit-content") return Math.NaN;
		intrinsic();
		var room = cb - (Math.isNaN(ml) ? 0 : ml) - (Math.isNaN(mr) ? 0 : mr);
		var w = k == "min-content" ? box.minContent : k == "max-content" ? box.maxContent : Math.min(Math.max(box.minContent, room), box.maxContent);
		return Math.max(0, w - bpx);
	}

	// (CSS 2.1 §10.3.3's equation for a width, NaN: auto, and the margins, NaN: auto)
	public static function solve(box:Box, w:Float, ml:Float, mr:Float, cb:Float, bpx:Float, rtl:Bool):Float {
		if (!Math.isNaN(w) && w + bpx + (Math.isNaN(ml) ? 0 : ml) + (Math.isNaN(mr) ? 0 : mr) > cb) {
			if (Math.isNaN(ml)) ml = 0;
			if (Math.isNaN(mr)) mr = 0;
		}
		if (Math.isNaN(w)) {
			if (Math.isNaN(ml)) ml = 0;
			if (Math.isNaN(mr)) mr = 0;
			w = cb - ml - mr - bpx;
		} else if (Math.isNaN(ml) && Math.isNaN(mr)) {
			ml = mr = (cb - w - bpx) / 2;
		} else if (Math.isNaN(ml)) {
			ml = cb - w - bpx - mr;
		} else if (Math.isNaN(mr)) {
			mr = cb - w - bpx - ml;
		} else {
			// (over-constrained: its end margin takes the rest; where its parent's text-align is a legacy one, HTML's
			// center's or align's (-webkit-center, -webkit-left, -webkit-right), the room aligned so, as Blink's
			// ResolveInlineMargins)
			var free = cb - w - bpx - ml - mr, legacy = box.parent == null ? 0 : box.parent.style.text.legacy;
			if (legacy != 0 && free > 0)
				ml += switch legacy {
					case InlineBasicStyle.LEGACY_CENTER: free / 2;
					case InlineBasicStyle.LEGACY_RIGHT: free;
					case _: 0;
				}
			else if (rtl) ml += free;
			mr = cb - w - bpx - ml;
		}
		box.marginLeft = ml;
		box.marginRight = mr;
		return w;
	}

	// (a height clamped by min-height and max-height, §10.7)
	static function clampHeight(s:BoxStyle, cbh:Float, bpy:Float, h:Float):Float {
		// (a table cell's min-height and max-height left out, as Chromium leaves them: CSS 2.1 §10.7 leaves them undefined)
		if (s.part == BoxStyle.CELL) return h < 0 ? 0 : h;
		var maxH = size(s.maxHeight, cbh, s.borderBox, bpy);
		if (!Math.isNaN(maxH) && h > maxH) h = maxH;
		// (a calc() min-height's percentages of an indefinite height 0, its lengths kept, as Chromium resolves them)
		var minH = size(s.minHeight, Math.isNaN(cbh) && s.minHeight.match(Calc(_)) ? 0 : cbh, s.borderBox, bpy);
		if (!Math.isNaN(minH) && h < minH) h = minH;
		return h < 0 ? 0 : h;
	}

	// (the most an aspect-ratio's content floor goes to: its max-height, its max-width's through the ratio)
	static function ratioCap(box:Box, s:BoxStyle, cbw:Float, cbh:Float, bpx:Float, bpy:Float):Float {
		var cap = size(s.maxHeight, cbh, s.borderBox, bpy), most = Ratio.height(box, size(s.maxWidth, cbw, s.borderBox, bpx), bpx, bpy);
		if (Math.isNaN(cap) || most < cap) cap = most;
		return Math.isNaN(cap) ? Math.POSITIVE_INFINITY : cap;
	}

	// (an automatic width within an aspect-ratio's min and max height through it, Sizing 4 §5.2.1)
	public static function transferred(box:Box, s:BoxStyle, w:Float, cbh:Float, bpx:Float, bpy:Float):Float {
		var lo = Ratio.width(box, size(s.minHeight, cbh, s.borderBox, bpy), bpx, bpy);
		var hi = Ratio.width(box, size(s.maxHeight, cbh, s.borderBox, bpy), bpx, bpy);
		if (!Math.isNaN(hi) && w > hi) w = hi;
		if (!Math.isNaN(lo) && w < lo) w = lo;
		return w;
	}

	// ---- replaced elements (§10.3.2, §10.6.2)

	function replaced(box:Box, space:Space):Int {
		var s = box.style.model();
		var cb = space.width;
		var pl = res(s.padding[3], cb), pr = res(s.padding[1], cb), pt = res(s.padding[0], cb), pb = res(s.padding[2], cb);
		var bpx = pl + pr + s.border[1] + s.border[3], bpy = pt + pb + s.border[0] + s.border[2];
		var size = replacedSize(box, space.width, space.height, bpx, bpy);
		// (a flex item's sizes: flexed or stretched)
		if (!Math.isNaN(space.fixedWidth)) size = {w: Math.max(0, space.fixedWidth - bpx), h: size.h};
		if (!Math.isNaN(space.fixedHeight)) size = {w: size.w, h: Math.max(0, space.fixedHeight - bpy)};
		var ml = auto(s.margin[3], cb), mr = auto(s.margin[1], cb);
		if (box.blockLevel && !box.floating && !box.absolute) solve(box, size.w, ml, mr, cb, bpx, box.parent != null && box.parent.style.rtl) else {
			box.marginLeft = Math.isNaN(ml) ? 0 : ml;
			box.marginRight = Math.isNaN(mr) ? 0 : mr;
		}
		alignRootFloat(box, cb, size.w + bpx);
		var mt = res(s.margin[0], cb), mb = res(s.margin[2], cb);
		box.topPositive = mt > 0 ? mt : 0;
		box.topNegative = mt < 0 ? mt : 0;
		box.bottomPositive = mb > 0 ? mb : 0;
		box.bottomNegative = mb < 0 ? mb : 0;
		box.through = false;
		return space.fragments.add(Fragments.BOX, box, size.w + bpx, size.h + bpy);
	}

	public static function replacedSize(box:Box, cbw:Float, cbh:Float, bpx:Float, bpy:Float):{w:Float, h:Float} {
		var s = box.style.model();
		var none = box.image == null || Ratio.unsized(box.image), iw = none ? 0.0 : box.image.width, ih = none ? 0.0 : box.image.height;
		if (box.content != null) {
			iw = Math.isNaN(box.content.width) ? 0.0 : box.content.width;
			ih = Math.isNaN(box.content.height) ? 0.0 : box.content.height;
		} else if (box.svg != null) {
			var n = natural(box.svg, cbw - bpx);
			iw = n.w;
			ih = n.h;
		} else if (box.flags & Box.EMBEDDED_DOCUMENT != 0) {
			iw = 300;
			ih = 150;
		}
		// (size containment: no natural size but contain-intrinsic-size's, no natural ratio, Contain 2 §3.1)
		if (Ratio.sizeContained(box)) {
			iw = box.style.intrinsicSize(true);
			ih = box.style.intrinsicSize(false);
		}
		// (its natural ratio, or aspect-ratio's over it)
		var ratio = Ratio.of(box);
		var w = size(s.width, cbw, s.borderBox, bpx), h = size(s.height, cbh, s.borderBox, bpy);
		var minW = size(s.minWidth, cbw, s.borderBox, bpx), maxW = size(s.maxWidth, cbw, s.borderBox, bpx);
		var minH = size(s.minHeight, cbh, s.borderBox, bpy), maxH = size(s.maxHeight, cbh, s.borderBox, bpy);
		if (Math.isNaN(minW)) minW = 0;
		if (Math.isNaN(minH)) minH = 0;
		maxW = Math.isNaN(maxW) ? Math.POSITIVE_INFINITY : Math.max(minW, maxW);
		maxH = Math.isNaN(maxH) ? Math.POSITIVE_INFINITY : Math.max(minH, maxH);
		inline function clamp(v:Float, min:Float, max:Float):Float
			return Math.max(min, Math.min(max, v));
		if (Math.isNaN(w) && Math.isNaN(h)) {
			w = iw;
			h = ih;
			if (!Math.isNaN(ratio)) {
				// (CSS 2 §10.4: intersect the constraints through the ratio, or use both bounds when they conflict)
				var low = Ratio.width(box, minH, bpx, bpy), high = Ratio.width(box, maxH, bpx, bpy);
				if (minW > high) {
					w = minW;
					h = maxH;
				} else if (maxW < low) {
					w = maxW;
					h = minH;
				} else {
					w = clamp(w, Math.max(minW, low), Math.min(maxW, high));
					h = Ratio.height(box, w, bpx, bpy);
				}
			}
		} else if (Math.isNaN(w)) {
			h = clamp(h, minH, maxH);
			w = Math.isNaN(ratio) ? iw : Ratio.width(box, h, bpx, bpy);
		} else if (Math.isNaN(h)) {
			w = clamp(w, minW, maxW);
			h = Math.isNaN(ratio) ? ih : Ratio.height(box, w, bpx, bpy);
		}
		return {w: clamp(w, minW, maxW), h: clamp(h, minH, maxH)};
	}

	// (an SVG's natural size where it has one, else its ratio's at the
	// available width, else 300 by 150: CSS 2.1 §10.3.2's and Images 3's
	// default object size)
	static function natural(svg:helder.engine.ui.svg.Svg, available:Float):{w:Float, h:Float} {
		var w = svg.naturalWidth, h = svg.naturalHeight, r = svg.ratio;
		if (!Math.isNaN(w) && !Math.isNaN(h)) return {w: w, h: h};
		if (!Math.isNaN(w)) return {w: w, h: Math.isNaN(r) ? 150 : w / r};
		if (!Math.isNaN(h)) return {w: Math.isNaN(r) ? 300 : h * r, h: h};
		if (Math.isNaN(r)) return {w: 300, h: 150};
		var aw = Math.isNaN(available) || !Math.isFinite(available) ? 300 : Math.max(0, available);
		return {w: aw, h: aw / r};
	}

	// ---- intrinsic sizes (min-content and max-content, border box)

	public function intrinsic(box:Box, space:Space) {
		if (!Math.isNaN(box.minContent)) return;
		var s = box.style.model();
		var bpx = fixed(s.padding[1]) + fixed(s.padding[3]) + s.border[1] + s.border[3];
		var min = 0.0, max = 0.0;
		var w = switch s.width {
			case Px(v): s.borderBox ? Math.max(v, bpx) : v + bpx;
			case _: Math.NaN;
		}
		// (an aspect-ratio's: its fixed height's through it, else its content's within its min and max height's)
		var bpy = fixed(s.padding[0]) + fixed(s.padding[2]) + s.border[0] + s.border[2];
		if (Math.isNaN(w) && box.kind != BlockReplaced && box.kind != InlineReplaced) w = Ratio.width(box, size(s.height, Math.NaN, s.borderBox, bpy), bpx, bpy) + bpx;
		if (!Math.isNaN(w)) {
			min = max = w;
		} else {
			var c = contentSizes(box, space);
			min = c.min;
			max = c.max;
			if (!Math.isNaN(Ratio.of(box)) && box.kind != BlockReplaced && box.kind != InlineReplaced) {
				min = transferred(box, s, min - bpx, Math.NaN, bpx, bpy) + bpx;
				max = transferred(box, s, max - bpx, Math.NaN, bpx, bpy) + bpx;
			}
		}
		// (a replaced element with a percentage width or max-width can shrink to nothing, Sizing 3 §5.2.2)
		if ((box.kind == BlockReplaced || box.kind == InlineReplaced) && (Lens.relative(s.width) || Lens.relative(s.maxWidth))) min = bpx;
		switch s.maxWidth {
			case Px(v):
				var v = s.borderBox ? v : v + bpx;
				if (min > v) min = v;
				if (max > v) max = v;
			case _:
		}
		// (a calc() min-width's percentages 0 here, its lengths kept, as Chromium sizes it)
		var minW = switch s.minWidth {
			case Px(v): v;
			case Calc(_): Lens.resolve(s.minWidth, 0, Math.NaN);
			case _: Math.NaN;
		}
		if (!Math.isNaN(minW)) {
			var v = s.borderBox ? minW : minW + bpx;
			if (min < v) min = v;
			if (max < v) max = v;
		}
		box.minContent = min;
		box.maxContent = Math.max(min, max);
	}

	// Its content's min- and max-content border-box widths, its own width, min and max aside (a flex
	// item's content size suggestion); cached on the box until stale().
	public function contentSizes(box:Box, space:Space):ContentSizes {
		if (!Math.isNaN(box.contentMin)) return {min: box.contentMin, max: box.contentMax};
		var s = box.style.model();
		var bpx = fixed(s.padding[1]) + fixed(s.padding[3]) + s.border[1] + s.border[3];
		// (size or inline-size containment: contain-intrinsic-width's, its children aside, Contain 2 §3.1, §3.3)
		var c = box.style.containment;
		if (c.has(Size) || c.has(InlineSize)) {
			var w = box.style.intrinsicSize(true) + bpx;
			box.contentMin = box.contentMax = w;
			return {min: w, max: w};
		}
		if (box.kind == BlockReplaced || box.kind == InlineReplaced) {
			var bpy = fixed(s.padding[0]) + fixed(s.padding[2]) + s.border[0] + s.border[2];
			var w = replacedSize(box, Math.NaN, space.height, bpx, bpy).w + bpx;
			// Only cache on the box when height-independent (not resolved from an ancestor's definite height).
			var hDep = switch s.height {
				case Px(_) | Auto: false;
				case _: true;
			};
			if (Math.isNaN(space.height) || !hDep) {
				box.contentMin = box.contentMax = w;
			}
			return {min: w, max: w};
		}
		if (box.first != null && !hasInFlowBlock(box) && !onlyOutOfFlow(box)) {
			var r = lines.intrinsic(box, space);
			var rMin = r.min + bpx, rMax = r.max + bpx;
			box.contentMin = rMin;
			box.contentMax = rMax;
			return {min: rMin, max: rMax};
		}
		var min = 0.0, max = 0.0;
		// (floats side by side until one clears them or a block comes, which a formatting context's root sits beside)
		var left = 0.0, right = 0.0;
		var c = box.first;
		while (c != null) {
			// (an absolutely positioned child: out of flow, no part of its parent's size, CSS 2.1 §10.3.7's shrink-to-fit)
			if (c.absolute) {
				c = c.next;
				continue;
			}
			if (c.context != null) c.context.intrinsic(c, space) else intrinsic(c, space);
			var cs = c.style.model();
			var m = fixed(cs.margin[1]) + fixed(cs.margin[3]);
			min = Math.max(min, c.minContent + m);
			var clr = c.style.clearSide;
			if (clr == "left" || clr == "both") left = 0;
			if (clr == "right" || clr == "both") right = 0;
			if (c.floating) {
				if (c.style.floatSide == "left") left += c.maxContent + m else right += c.maxContent + m;
				max = Math.max(max, left + right);
			} else {
				max = Math.max(max, c.maxContent + m + (formattingRoot(c) ? left + right : 0));
				left = right = 0;
			}
			c = c.next;
		}
		var rMin = min + bpx, rMax = max + bpx;
		box.contentMin = rMin;
		box.contentMax = rMax;
		return {min: rMin, max: rMax};
	}

	// ---- lengths

	// (a percentage of an indefinite base, and auto: 0)
	public static inline function res(l:Len, base:Float):Float {
		var v = Lens.resolve(l, base, 0);
		return Math.isNaN(v) ? 0 : v;
	}

	// (auto: NaN)
	public static inline function auto(l:Len, base:Float):Float
		return Lens.resolve(l, base, Math.NaN);

	public static function fixed(l:Len):Float
		return switch l {
			case Px(v): v;
			case _: 0;
		}

	// (a size as a content size: border-box's less padding and border; auto or indefinite: NaN)
	public static function size(l:Len, base:Float, borderBox:Bool, bp:Float):Float {
		var v = Lens.resolve(l, base, Math.NaN);
		return Math.isNaN(v) || !borderBox ? v : Math.max(0, v - bp);
	}

	// A flex or grid item's first baseline: a block's its first line's, where the fragment's own is its last's, an
	// inline-block's.
	public static function itemBaseline(f:Fragments, id:Int):Float {
		var b = firstBaseline(f, id);
		return Math.isNaN(b) ? f.baseline(id) : b;
	}

	// A fragment's first baseline from its top (its first line's, through its first boxes; NaN: none):
	// a table cell's and a table's, where CSS 2.1 §17.5.3 aligns rows.
	public static function firstBaseline(f:Fragments, id:Int):Float {
		var box = f.box(id);
		if (box.style.containment.has(Layout)) return Math.NaN;
		if (box.kind == TableWrapper || box.style.inner == BoxStyle.FLEX || box.style.inner == BoxStyle.GRID) return f.baseline(id);
		var c = f.first(id);
		while (c >= 0) {
			switch f.kind(c) {
				case Fragments.LINE:
					return f.y(c) + f.baseline(c);
				case Fragments.BOX:
					var child = f.box(c);
					if (!child.floating && !child.absolute) {
						var b = firstBaseline(f, c);
						if (!Math.isNaN(b)) return f.y(c) + b;
					}
				case _:
			}
			c = f.next(c);
		}
		return Math.NaN;
	}

	// A relatively positioned box's offset (§9.4.3): left over right (right in
	// right-to-left), top over bottom; a percentage of an indefinite height is 0.
	public static function offset(box:Box, cbw:Float, cbh:Float):BoxOffset {
		var own = relativeOffset(box, cbw, cbh);
		var hosts = box.splitInlines(), parent = box.floating ? box.parent : null;
		if (hosts == null && (parent == null || parent.kind != Inline)) return own;
		var x = own.x, y = own.y;
		// (an inline's shift still reaches the blocks split out of it and floats laid out beside its lines)
		if (hosts != null) for (host in hosts) {
			var shift = relativeOffset(host, cbw, cbh);
			x += shift.x;
			y += shift.y;
		}
		while (parent != null && parent.kind == Inline) {
			var shift = relativeOffset(parent, cbw, cbh);
			x += shift.x;
			y += shift.y;
			parent = parent.parent;
		}
		return x == 0 && y == 0 ? ZERO : {x: x, y: y};
	}

	static function relativeOffset(box:Box, cbw:Float, cbh:Float):BoxOffset {
		var s = box.style;
		if (s.position != "relative") return ZERO;
		var left = s.inset(3), right = s.inset(1), top = s.inset(0), bottom = s.inset(2);
		var rtl = box.parent != null && box.parent.style.rtl;
		var x = 0.0, y = 0.0;
		if (!Lens.isAuto(left) && !(rtl && !Lens.isAuto(right))) x = res(left, cbw) else if (!Lens.isAuto(right)) x = -res(right, cbw);
		if (!Lens.isAuto(top)) y = res(top, cbh) else if (!Lens.isAuto(bottom)) y = -res(bottom, cbh);
		return x == 0 && y == 0 ? ZERO : {x: x, y: y};
	}

	static final ZERO:BoxOffset = {x: 0.0, y: 0.0};
}

// (a block container's layout's state its floats', positioned boxes' and
// children's spaces' functions read: an object's fields, given again to the
// next container, where they were locals the closures held, a cell each a
// container (the HTML Standard's: 2M cells, 340k closures a layout))
@:access(helder.engine.ui.flow.BlockFlow)
@:allow(helder.engine.ui.flow.BlockFlow)
private class Block {
	static final free:Array<Block> = [];

	var flow:BlockFlow;
	var space:Space;
	var frags:Fragments;
	var frag = -1;
	var w = 0.0;
	var bt = 0.0;
	var pt = 0.0;
	var bl = 0.0;
	var pl = 0.0;
	var bx = 0.0;
	var by = 0.0;
	var cx = 0.0;
	var cy = 0.0;
	var pctBase = 0.0;
	var reserve = 0.0;
	var ex:Exclusions;
	var fr:Null<Fragmentation>;
	var positioned:Positioned;
	var fixed:Positioned;
	var apart = false;
	public var spare:Null<Space> = null;
	// (where the last float placed ends, its margin box's top and bottom, in the formatting context)
	public var floatTop = 0.0;
	public var floatBottom = 0.0;

	// (its lines' space's callbacks, bound once a state: the room the floats leave, clearance, a float placed and
	// taken out, an absolutely positioned box; the floats the lines placed)
	var linesSpace:Null<Space> = null;
	final placedFloats:Array<Int> = [];
	final roomFn:(ly:Float, lh:Float) -> Null<{offset:Float, width:Float, next:Float}>;
	final clearFn:(side:String, before:Float) -> Float;
	final placeFn:(b:Box, ly:Float) -> Float;
	final unplaceFn:(n:Int) -> Void;
	final absoluteFn:(b:Box, x:Float, y:Float) -> Void;
	final pinFn:() -> {lineWidth:Null<(y:Float, h:Float) -> Null<{offset:Float, width:Float, next:Float}>>, clearance:Null<(side:String, before:Float) -> Float>};

	function new() {
		roomFn = room;
		clearFn = clearAt;
		placeFn = placeAt;
		unplaceFn = unplaceLast;
		absoluteFn = absolute;
		pinFn = pin;
	}

	// (ls, its lines' space: its callbacks this state's)
	public function lines(ls:Space) {
		linesSpace = ls;
		placedFloats.resize(0);
		ls.lineWidth = roomFn;
		ls.clearance = clearFn;
		ls.placeFloat = placeFn;
		ls.unplace = unplaceFn;
		ls.placeAbsolute = absoluteFn;
		ls.pin = pinFn;
	}

	function room(ly:Float, lh:Float):Null<{offset:Float, width:Float, next:Float}>
		return roomIn(ex, bx, by, cx, w, ly, lh);

	static function roomIn(ex:Exclusions, bx:Float, by:Float, cx:Float, w:Float, ly:Float, lh:Float):Null<{offset:Float, width:Float, next:Float}> {
		if (ex.empty) return null;
		var b = ex.band(by + ly, lh, cx, cx + w);
		var next = ex.nextBelow(by + ly, lh);
		return {offset: b.left - bx, width: b.right - b.left, next: next - by};
	}

	function clearAt(side:String, before:Float):Float
		return ex.empty ? 0.0 : ex.clear(side, by + before) - by;

	function placeAt(b:Box, ly:Float):Float {
		placedFloats.push(float(b, by + ly));
		linesSpace.floatTop = floatTop - by;
		return floatBottom - by;
	}

	function unplaceLast(n:Int) {
		ex.drop(n);
		for (_ in 0...n) if (placedFloats.length > 0) {
			var f = placedFloats.pop();
			if (fr != null) fr.uncarry(frags.box(f));
			frags.remove(f);
		}
	}

	// (room and clearance on this block's place now, of their own: lines kept beside floats hold them)
	function pin() {
		var ex = ex, bx = bx, by = by, cx = cx, w = w;
		return {
			lineWidth: (ly:Float, lh:Float) -> roomIn(ex, bx, by, cx, w, ly, lh),
			clearance: (side:String, before:Float) -> ex.empty ? 0.0 : ex.clear(side, by + before) - by
		};
	}

	public static function take(flow:BlockFlow, space:Space, frags:Fragments, frag:Int, w:Float, bt:Float, pt:Float, bl:Float, pl:Float, bx:Float,
			by:Float, cx:Float, cy:Float, pctBase:Float, reserve:Float, ex:Exclusions, fr:Null<Fragmentation>, positioned:Positioned,
			fixed:Positioned, apart:Bool):Block {
		var k = free.length > 0 ? free.pop() : new Block();
		k.flow = flow;
		k.space = space;
		k.frags = frags;
		k.frag = frag;
		k.w = w;
		k.bt = bt;
		k.pt = pt;
		k.bl = bl;
		k.pl = pl;
		k.bx = bx;
		k.by = by;
		k.cx = cx;
		k.cy = cy;
		k.pctBase = pctBase;
		k.reserve = reserve;
		k.ex = ex;
		k.fr = fr;
		k.positioned = positioned;
		k.fixed = fixed;
		k.apart = apart;
		k.spare = null;
		k.floatTop = k.floatBottom = 0;
		return k;
	}

	// (what it held let go: a closed document's not kept)
	public function give() {
		flow = null;
		space = null;
		frags = null;
		ex = null;
		fr = null;
		positioned = fixed = null;
		spare = null;
		linesSpace = null;
		free.push(this);
	}

	// (a child's space given again to the next once its layout is done: nothing keeps one, and a long document's
	// slice walks the thousands above its cut each time)
	public inline function childSpace(width:Float):Space {
		var cs = spare != null ? spare.again(space, width, pctBase) : space.child(width, pctBase);
		spare = null;
		cs.exclusions = ex;
		cs.positioned = positioned;
		cs.fixed = fixed;
		cs.left = cx;
		// (the root's formatting context's blocks alone cut, and those of the ones it goes into: their tops are the
		// document's)
		cs.lazy = apart ? null : space.lazy;
		return cs;
	}
	public function absolute(b:Box, x:Float, y:Float)
		(b.style.position == "fixed" ? fixed : positioned).add(b, frag, x, y);
	// (a float at y or below in its formatting context, beside the floats there; floatBottom: where its
	// margin box ends there)
	// (in a fragmentainer: one that doesn't fit broken at its end, its continuation carried to the next, unless it
	// avoids a break and fits in one; from: a continuation, from its token, at the content's top)
	public function float(b:Box, top:Float, ?from:BreakToken):Int {
		var m = b.style.model();
		var fmt = BlockFlow.res(m.margin[0], w), fmb = BlockFlow.res(m.margin[2], w);
		var clr = b.style.clearSide;
		// (cleared unless a continuation: one carried whole from its start is)
		var fresh = from == null || !from.resumes.iterator().hasNext();
		if (fresh && (clr == "left" || clr == "right" || clr == "both")) top = Math.max(top, ex.clear(clr));
		var f = -1, broken = false, breakable = !BlockFlow.monolithic(b);
		// (laid out whole here: one fresh, or a continuation that can't break, carried whole)
		if (from == null || !breakable) {
			var fs = childSpace(w);
			fs.exclusions = null;
			f = flow.child(b, fs);
		}
		// (the next fragmentainer's whole, content before it here: a forced break before it, a float before it
		// gone there, or it doesn't fit, monolithic or avoiding a break (one taller than a fragmentainer too: a
		// break before it is better than one inside, as LayoutNG's appeal; broken there only where it must);
		// carried from its start, a zero exclusion here, its fragment not adopted)
		if (fr != null && from == null && fr.size < Math.POSITIVE_INFINITY) {
			var at = space.pageTop + bt + pt + top - cy, h = fmt + frags.height(f);
			var over = at + h > fr.size + 0.01 && (!breakable || fr.avoids(b));
			if (at > 0.01 && (ex.pushed || fr.forcesBefore(b) || over)) {
				fr.push(b);
				ex.pushed = true;
				ex.place(b.style.floatSide == "left", 0, 0, top, cx, cx + w);
				floatBottom = top;
				frags.remove(f);
				return frags.add(Fragments.BOX, b, 0, 0);
			}
		}
		if (fr != null && breakable) {
			var at = space.pageTop + bt + pt + top - cy + (from != null ? 0 : fmt), h = f >= 0 ? frags.height(f) : 0.0;
			if (from != null || at + h > fr.size + 0.01 && (!fr.avoids(b) || h > fr.size + 0.01)) {
				var sub = fr.sub(fr.size, from);
				function lay():Int {
					var fs = childSpace(w);
					fs.exclusions = null;
					fs.fragmentation = sub;
					fs.pageTop = at;
					fs.reserve = space.reserve;
					b.uncache();
					return flow.child(b, fs);
				}
				f = lay();
				if (sub.decide()) f = lay();
				var t = sub.token();
				if (t != null) {
					fr.carry(b, t);
					broken = true;
				}
				for (d in sub.deferred) fr.defer(d);
			}
		}
		// (a continuation without its top margin (one carried whole from its start keeps it); one broken without its
		// bottom one)
		if (!fresh) fmt = 0;
		if (broken) fmb = 0;
		var at = ex.place(b.style.floatSide == "left", b.marginLeft + frags.width(f) + b.marginRight, fmt + frags.height(f) + fmb, top, cx, cx + w);
		var off = BlockFlow.offset(b, w, pctBase);
		frags.adopt(frag, f, at.x + b.marginLeft - bx + off.x, at.y + fmt - by + off.y);
		floatTop = at.y;
		floatBottom = at.y + fmt + frags.height(f) + fmb;
		return f;
	}
	public function overflow(b:Box, from:BreakToken) {
		var sub = fr.sub(fr.size, from);
		var fs = childSpace(w);
		fs.fragmentation = sub;
		fs.pageTop = space.pageTop + bt + pt;
		fs.reserve = reserve;
		b.cacheFragment = -1;
		var f = flow.child(b, fs);
		if (sub.decide()) {
			b.cacheFragment = -1;
			f = flow.child(b, fs);
		}
		var t = sub.token();
		if (t != null) fr.carry(b, t);
		for (d in sub.deferred) fr.defer(d);
		frags.adopt(frag, f, bl + pl + b.marginLeft, bt + pt);
	}
}

@:structInit
private class BoxOffset {
	public var x:Float;
	public var y:Float;
}

@:structInit
class ContentSizes {
	public var min:Float;
	public var max:Float;
}

@:structInit
private class PlacedOut {
	public var fragment:Int;
	public var x:Float;
	public var y:Float;
}

@:structInit
private class Strut {
	public var pos:Float;
	public var neg:Float;
	public var side:Null<String>;
}
