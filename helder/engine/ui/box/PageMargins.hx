package helder.engine.ui.box;

import helder.engine.ui.box.Len.Lens;
import helder.engine.ui.flow.BlockFlow;
import helder.engine.ui.flow.FormattingContext;
import helder.engine.ui.flow.Space;

// A page's margin boxes (CSS Paged Media 3 §6): the four corners, and
// three boxes along each side between them, those with content
// (generated: content not none or normal) laid out in the page's
// margins. Along a side (§6.3.2), a box with an auto size takes it from
// its content: without a centre box the two at the ends share the side by
// their max-content sizes (their min-content ones when those don't fit);
// with one the centre box is centred, sized against twice the larger of
// the two others, and they take what is left on each side. Across, a box
// fills its margin. Its content is placed by vertical-align (top, middle,
// bottom) in its height; text-align is its lines'.
class PageMargins {
	public static final NAMES = ("top-left-corner top-left top-center top-right top-right-corner right-top right-middle right-bottom"
		+ " bottom-right-corner bottom-right bottom-center bottom-left bottom-left-corner left-bottom left-middle left-top").split(" ");

	// The boxes (each a generated box's root, content() its children: null
	// not generated) laid out on a page of width by height with margins
	// (top, right, bottom, left): their fragments, placed in the page box.
	public static function layout(boxes:Map<String, Box>, width:Float, height:Float, margins:Array<Float>, space:Space, flow:FormattingContext):Array<Int> {
		var out = [];
		var mt = margins[0], mr = margins[1], mb = margins[2], ml = margins[3];
		// (the corners)
		corner(boxes.get("top-left-corner"), 0, 0, ml, mt, START, START, space, flow, out);
		corner(boxes.get("top-right-corner"), width - mr, 0, mr, mt, END, START, space, flow, out);
		corner(boxes.get("bottom-right-corner"), width - mr, height - mb, mr, mb, END, END, space, flow, out);
		corner(boxes.get("bottom-left-corner"), 0, height - mb, ml, mb, START, END, space, flow, out);
		// (along the top and bottom: widths from content, the margin's height)
		for (side in [{names: ["top-left", "top-center", "top-right"], y: 0.0, h: mt, outer: START}, {names: ["bottom-left", "bottom-center", "bottom-right"], y: height - mb, h: mb, outer: END}]) {
			var bs = [for (n in side.names) boxes.get(n)];
			var sizes = [for (b in bs) b == null ? null : across(b, width - ml - mr, space, flow)];
			var at = along(sizes, width - ml - mr);
			for (k in 0...3) if (bs[k] != null) place(bs[k], ml + at[k].start, side.y, at[k].size, side.h, VARIABLE, side.outer, width - ml - mr, side.h, space, flow, out);
		}
		// (along the sides: heights from content, the margin's width)
		for (side in [{names: ["left-top", "left-middle", "left-bottom"], x: 0.0, w: ml, outer: START}, {names: ["right-top", "right-middle", "right-bottom"], x: width - mr, w: mr, outer: END}]) {
			var bs = [for (n in side.names) boxes.get(n)];
			var sizes = [for (b in bs) b == null ? null : down(b, side.w, height - mt - mb, space, flow)];
			var at = along(sizes, height - mt - mb);
			for (k in 0...3) if (bs[k] != null) place(bs[k], side.x, mt + at[k].start, side.w, at[k].size, side.outer, VARIABLE, side.w, height - mt - mb, space, flow, out);
		}
		// (painted from the top left corner clockwise, §5.4)
		var order = [for (n in NAMES) if (boxes.exists(n)) boxes.get(n)];
		out.sort((a, b) -> order.indexOf(space.fragments.box(a)) - order.indexOf(space.fragments.box(b)));
		return out;
	}

	// (a box's outer size along its side: set (NaN: auto), its min- and max-content)
	static function across(b:Box, avail:Float, space:Space, flow:FormattingContext):Size {
		var m = b.style.model();
		var edges = BlockFlow.res(m.margin[1], avail) + BlockFlow.res(m.margin[3], avail);
		var bpx = m.border[1] + m.border[3] + BlockFlow.res(m.padding[1], avail) + BlockFlow.res(m.padding[3], avail);
		var set = BlockFlow.size(m.width, avail, m.borderBox, bpx);
		flow.intrinsic(b, space.child(avail, Math.NaN));
		return {set: Math.isNaN(set) ? Math.NaN : set + bpx + edges, min: b.minContent + edges, max: b.maxContent + edges};
	}

	static function down(b:Box, w:Float, avail:Float, space:Space, flow:FormattingContext):Size {
		var m = b.style.model();
		var edges = BlockFlow.res(m.margin[0], avail) + BlockFlow.res(m.margin[2], avail);
		var bpy = m.border[0] + m.border[2] + BlockFlow.res(m.padding[0], avail) + BlockFlow.res(m.padding[2], avail);
		var set = BlockFlow.size(m.height, avail, m.borderBox, bpy);
		// (its content's height at its width: min and max alike)
		var f = laid(b, w, Math.NaN, space, flow);
		var h = space.fragments.height(f) + edges;
		return {set: Math.isNaN(set) ? Math.NaN : set + bpy + edges, min: h, max: h};
	}

	// (the three boxes' starts and sizes along a side of avail, §6.3.2: the middle one centred)
	static function along(s:Array<Null<Size>>, avail:Float):Array<{start:Float, size:Float}> {
		inline function used(x:Null<Size>, auto:Float):Float
			return x == null ? 0 : Math.isNaN(x.set) ? auto : x.set;
		var a = s[0], b = s[1], c = s[2];
		var wa = 0.0, wb = 0.0, wc = 0.0;
		if (b == null) {
			var shared = share(a, c, avail);
			wa = used(a, shared[0]);
			wc = used(c, shared[1]);
			if (a != null && c != null && !Math.isNaN(a.set) != !Math.isNaN(c.set)) {
				if (Math.isNaN(a.set)) wa = avail - wc else wc = avail - wa;
			}
		} else {
			// (each outer one doubled against the middle one, a set one's size fixed: the one that takes more
			// wins, the middle one centred between them)
			wb = !Math.isNaN(b.set) ? b.set : a == null && c == null ? avail : Math.NaN;
			if (Math.isNaN(wb)) {
				var most = Math.NEGATIVE_INFINITY;
				for (x in [a, c]) if (x != null) {
					var r = !Math.isNaN(x.set) ? [avail - 2 * x.set, 2 * x.set] : share(b, {set: Math.NaN, min: 2 * x.min, max: 2 * x.max}, avail, 2);
					if (r[1] > most) {
						most = r[1];
						wb = r[0];
					}
				}
			}
			wa = used(a, (avail - wb) / 2);
			wc = used(c, (avail - wb) / 2);
		}
		return [{start: 0, size: wa}, {start: (avail - wb) / 2, size: wb}, {start: avail - wc, size: wc}];
	}

	// (two auto sizes sharing avail: by their max-content ones when those fit, else growing from their
	// min-content ones by what each lacks, else by their min-content ones; none, alike, c weighing weight)
	static function share(a:Null<Size>, c:Null<Size>, avail:Float, weight = 1.0):Array<Float> {
		var amin = a == null ? 0 : a.min, amax = a == null ? 0 : a.max;
		var cmin = c == null ? 0 : c.min, cmax = c == null ? 0 : c.max;
		var max = amax + cmax, min = amin + cmin;
		if (max <= 0) {
			var fa = a == null ? 0 : 1, fc = c == null ? 0 : weight;
			return fa + fc <= 0 ? [0, 0] : [avail * fa / (fa + fc), avail * fc / (fa + fc)];
		}
		if (max <= avail) return [avail * amax / max, avail * cmax / max];
		if (min <= avail && max > min) {
			var spare = avail - min;
			return [amin + spare * (amax - amin) / (max - min), cmin + spare * (cmax - cmin) / (max - min)];
		}
		return min <= 0 ? [avail / 2, avail / 2] : [avail * amin / min, avail * cmin / min];
	}

	static function corner(b:Null<Box>, x:Float, y:Float, w:Float, h:Float, across:Int, down:Int, space:Space, flow:FormattingContext, out:Array<Int>)
		if (b != null) place(b, x, y, w, h, across, down, w, h, space, flow, out);

	// (which margin an over-constrained fixed dimension ignores, the one away from the page area; along a
	// side the dimension is variable)
	static inline var VARIABLE = -1;
	static inline var START = 0;
	static inline var END = 1;

	// (a box in its margin rectangle: its set size, else the rectangle's less its margins; its content
	// placed by vertical-align in its height)
	static function place(b:Box, x:Float, y:Float, w:Float, h:Float, across:Int, down:Int, sideW:Float, sideH:Float, space:Space, flow:FormattingContext,
			out:Array<Int>) {
		var m = b.style.model();
		var bpx = m.border[1] + m.border[3] + BlockFlow.res(m.padding[1], w) + BlockFlow.res(m.padding[3], w);
		var bpy = m.border[0] + m.border[2] + BlockFlow.res(m.padding[0], h) + BlockFlow.res(m.padding[2], h);
		var sw = BlockFlow.size(m.width, w, m.borderBox, bpx), sh = BlockFlow.size(m.height, h, m.borderBox, bpy);
		// (min-content, max-content or fit-content across a fixed dimension: its content's size there)
		if (Math.isNaN(sw) && across != VARIABLE)
			sw = BlockFlow.sizing(b, space, w, Math.NaN, Math.NaN, bpx, () -> flow.intrinsic(b, space.child(w, Math.NaN)));
		var hx = fixed(m.margin[3], m.margin[1], Math.isNaN(sw) ? sw : sw + bpx, w, across, sideW);
		var ml = hx.start, bw = hx.size;
		if (Math.isNaN(sh) && down != VARIABLE && ["min-content", "max-content", "fit-content"].contains(b.style.rare.heightKeyword))
			sh = space.fragments.height(laid(b, Math.max(0, bw), Math.NaN, space, flow)) - bpy;
		var vy = fixed(m.margin[0], m.margin[2], Math.isNaN(sh) ? sh : sh + bpy, h, down, sideH);
		var mt = vy.start, bh = vy.size;
		var f = laid(b, Math.max(0, bw), Math.max(0, bh), space, flow);
		var frags = space.fragments;
		// (its height as if auto: to its content's end, a set height aside)
		var content = bpy, k = frags.first(f);
		while (k >= 0) {
			content = Math.max(content, frags.y(k) + frags.height(k) + bpy - m.border[0] - BlockFlow.res(m.padding[0], h));
			k = frags.next(k);
		}
		frags.resize(f, Math.max(0, bw), Math.max(0, bh));
		// (vertical-align's longhands, Inline 3: top and bottom by baseline-shift, middle the default §6.2 gives)
		var dy = switch b.style.verticalAlign().kind {
			case "top" | "text-top": 0.0;
			case "bottom" | "text-bottom": bh - content;
			case _: (bh - content) / 2;
		}
		if (dy != 0) {
			var k = frags.first(f);
			while (k >= 0) {
				frags.moveTo(k, frags.x(k), frags.y(k) + dy);
				k = frags.next(k);
			}
		}
		frags.moveTo(f, x + ml, y + mt);
		out.push(f);
	}

	// (a margin, start or end, and a border-box size (NaN: auto) in avail, §5.3.3: auto margins none when
	// an auto size takes the rest or the box doesn't fit, both auto centring it, one auto the rest; over-
	// constrained, outer ignored. Along a side, percentages are of the side's length)
	static function fixed(m0:Len, m1:Len, size:Float, avail:Float, outer:Int, side:Float):{start:Float, size:Float} {
		var basis = outer == VARIABLE ? side : avail, v0 = BlockFlow.res(m0, basis), v1 = BlockFlow.res(m1, basis);
		// (along a side the box's outer size is avail already, its percentages of the side's)
		if (Math.isNaN(size) || outer == VARIABLE) return {start: v0, size: avail - v0 - v1};
		var a0 = Lens.isAuto(m0), a1 = Lens.isAuto(m1);
		if (size + v0 + v1 > avail) a0 = a1 = false;
		return {
			start: switch [a0, a1] {
				case [true, true]: (avail - size) / 2;
				case [true, false]: avail - size - v1;
				case [false, true]: v0;
				case _: outer == START ? avail - size - v1 : v0;
			},
			size: size
		};
	}

	// (laid out at a border-box width, afresh: a running element's boxes are laid out on every page)
	static function laid(b:Box, w:Float, h:Float, space:Space, flow:FormattingContext):Int {
		afresh(b);
		var s = space.child(w, h);
		s.fixedWidth = w;
		return flow.layout(b, s);
	}

	static function afresh(b:Box) {
		b.uncache();
		b.minContent = b.maxContent = b.contentMin = b.contentMax = Math.NaN;
		var c = b.first;
		while (c != null) {
			afresh(c);
			c = c.next;
		}
	}
}

@:structInit private class Size {
	public var set:Float;
	public var min:Float;
	public var max:Float;
}
