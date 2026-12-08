package helder.engine.ui.box;

import helder.engine.canvas.Matrix;
import helder.engine.ui.flow.BlockFlow;
import helder.engine.ui.box.BoxTexts.BoxPosition;

// What a point is over: the last thing painted there (PaintOrder backwards),
// through the transforms and clips around it. A text fragment gives the
// position nearest the point, from its block's lines (InlineLayout's
// hit testing: a glyph's nearer half by its direction, a ligature's
// parts): its text box and the offset in its text; another box itself
// (offset -1). A document's position is DocumentView's, from it.
class HitTest {
	// (scrolls: scroll containers' offsets by their element, as BoxPainter's; moved: a fixed or sticky box's move, a
	// MOVER state's, as BoxPainter's)
	public static function at(f:Fragments, order:PaintOrder, x:Float, y:Float, ?scrolls:haxe.ds.ObjectMap<{}, Array<Float>>,
			?moved:Int->Array<Float>):Null<BoxPosition> {
		HitTest.moved = moved;
		var k = order.count;
		// (each state's point worked out once a test, from its parent's: the steps of a list share a few)
		stamp++;
		var n = order.parents.length;
		if (seen.length < n) {
			seen.resize(n);
			xs.resize(n);
			ys.resize(n);
		}
		seen[0] = stamp;
		xs[0] = x;
		ys[0] = y;
		// (a run of steps whose bounds miss the point passed over at once)
		var runs = order.chunks();
		while (k-- > 0) {
			if (k % PaintOrder.CHUNK == PaintOrder.CHUNK - 1 || k == order.count - 1) {
				var r = Std.int(k / PaintOrder.CHUNK) * 4;
				if (x < runs[r] || y < runs[r + 1] || x > runs[r + 2] || y > runs[r + 3]) {
					k -= k % PaintOrder.CHUNK;
					continue;
				}
			}
			var step = order.steps[k];
			if (step == PaintOrder.OUTLINE || step == PaintOrder.BORDERS) continue;
			var id = order.fragments[k];
			var b = f.box(id);
			if (!b.style.visible || b.style.rare.pointerEvents == "none") continue;
			var st = order.stateOf[k];
			if (!local(f, order, st, scrolls)) continue;
			var px = xs[st], py = ys[st];
			var fx = order.xs[k], fy = order.ys[k];
			if (px < fx || py < fy || px >= fx + f.width(id) || py >= fy + f.height(id)) continue;
			if (f.kind(id) == Fragments.TEXT && b.kind == Text) {
				// (the lines' answer when it is in this fragment's box: an outside marker's text isn't in them)
				var at = text(f, id, px - fx, py - fy);
				return at != null && at.box == b ? at : {box: b, offset: offset(f, id, px - fx)};
			}
			return {box: b, offset: -1};
		}
		return null;
	}

	// (the test's point in each state's space, by state: valid where seen is the test's stamp; NaN outside a clip)
	static var stamp = 0;
	static final seen:Array<Int> = [];
	static final xs:Array<Float> = [];
	static final ys:Array<Float> = [];
	static final inv = new Matrix();
	static var moved:Null<Int->Array<Float>> = null;

	// (the point in a state's space: its parent's, its layer's transform undone, its clip tested; false outside a
	// clip)
	static function local(f:Fragments, order:PaintOrder, st:Int, scrolls:Null<haxe.ds.ObjectMap<{}, Array<Float>>>):Bool {
		if (seen[st] == stamp) return xs[st] == xs[st];
		seen[st] = stamp;
		var p = order.parents[st];
		var x = Math.NaN, y = Math.NaN;
		if (local(f, order, p, scrolls)) {
			x = xs[p];
			y = ys[p];
			switch order.kinds[st] {
				case PaintOrder.LAYER:
					var m = order.matrices[st];
					if (m != null) {
						if (!m.invertInto(inv)) x = y = Math.NaN else {
							var nx = inv.mapX(x, y), ny = inv.mapY(x, y);
							x = nx;
							y = ny;
						}
					}
					// (outside its clip-path: not there, Masking 1 §5; a mask changes nothing)
					var r = order.rects[st];
					if (r != null && x == x) {
						var c = BoxPainter.clipMask.shape(f.box(order.layerFragment[st]).style, r);
						if (c != null && !c.path.contains(x, y, c.evenOdd)) x = y = Math.NaN;
					}
				case PaintOrder.MOVER:
					if (moved != null) {
						var o = moved(st);
						x -= o[0];
						y -= o[1];
					}
				case PaintOrder.CLIP:
					var r = order.rects[st];
					if (x < r[0] || y < r[1] || x >= r[0] + r[2] || y >= r[1] + r[3]) x = y = Math.NaN else {
						var o = order.scroller[st] && scrolls != null ? scrolls.get(Box.scrollKey(f.box(order.layerFragment[st]))) : null;
						if (o != null) {
							x += o[0];
							y += o[1];
						}
					}
				case _:
			}
		}
		xs[st] = x;
		ys[st] = y;
		return x == x;
	}

	// (the position in a text fragment's block's lines: the point taken to
	// the block's fragment, its inline boxes' relative offsets undone, as
	// the lines have them)
	static function text(f:Fragments, id:Int, x:Float, y:Float):Null<BoxPosition> {
		var owner = id;
		while (owner >= 0 && !(f.kind(owner) == Fragments.BOX && f.box(owner).lines != null && f.box(owner).lines.fragment == owner))
			owner = f.parent(owner);
		if (owner < 0) return null;
		var lines = f.box(owner).lines;
		var p = id;
		while (p != owner) {
			x += f.x(p);
			y += f.y(p);
			if (f.kind(p) == Fragments.SPAN) {
				var off = BlockFlow.offset(f.box(p), lines.width, Math.NaN);
				x -= off.x;
				y -= off.y;
			}
			p = f.parent(p);
		}
		return lines.hit(x, y);
	}

	// (the offset in the text box's text nearest x, from the fragment's glyph run: no lines kept for it)
	static function offset(f:Fragments, id:Int, x:Float):Int {
		var r = f.run(id), start = f.start(id), end = f.end(id);
		if (r < 0) return start;
		var run = f.glyphs(id), base = 0x7FFFFFFF;
		if (run == null) return start;
		// (its characters' offsets are in its content's whole text: the fragment's first the smallest)
		for (k in 0...run.count) if (run.start(k) < base) base = run.start(k);
		for (k in 0...run.count) {
			var gx = run.x(k), next = k + 1 < run.count ? run.x(k + 1) : f.width(id);
			if (x < (gx + next) / 2) return clamp(start + run.start(k) - base, start, end);
		}
		return end;
	}

	static inline function clamp(v:Int, a:Int, b:Int):Int
		return v < a ? a : v > b ? b : v;
}
