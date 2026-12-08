package helder.engine.ui.flow;

import haxe.ds.Vector;
import helder.engine.canvas.ShapedRun;
import helder.engine.text.FontSet;
import helder.engine.ui.box.Box;

// A line's plain text (InlineLayout.plain): its item's words in the shaped
// word cache placed one after the other from its start, its glyph run made
// from them when it is first asked for (paint, a hit test, a PDF), not as
// the lines are laid out: what a long document's lines keep is a few
// numbers each, and a relayout copies no glyph (LayoutNG's ShapeResultView
// over its items' shape results).
class LazyText {
	@:allow(helder.engine.ui.box.UiPainter)
	static var sIds = new Vector<Int>(256);
	@:allow(helder.engine.ui.box.UiPainter)
	static var sXs = new Vector<Float>(256);
	@:allow(helder.engine.ui.box.UiPainter)
	static var sYs = new Vector<Float>(256);
	@:allow(helder.engine.ui.box.UiPainter)
	static var sMaxRx = 0.0;
	@:allow(helder.engine.ui.box.UiPainter)
	static var sAnyY = false;
	static var sClusters = new Vector<Int>(256);
	static var sEnds = new Vector<Int>(256);

	static function grow(need:Int) {
		var n = sIds.length;
		while (n < need) n <<= 1;
		var ni = new Vector<Int>(n);
		Vector.blit(sIds, 0, ni, 0, sIds.length);
		sIds = ni;
		var nx = new Vector<Float>(n);
		Vector.blit(sXs, 0, nx, 0, sXs.length);
		sXs = nx;
		var ny = new Vector<Float>(n);
		Vector.blit(sYs, 0, ny, 0, sYs.length);
		sYs = ny;
		var nc = new Vector<Int>(n);
		Vector.blit(sClusters, 0, nc, 0, sClusters.length);
		sClusters = nc;
		var ne = new Vector<Int>(n);
		Vector.blit(sEnds, 0, ne, 0, sEnds.length);
		sEnds = ne;
	}

	// Collects an item's glyphs for [start, end) into sIds/sXs/sYs (and sClusters when withClusters is true).
	// Returns the number of visible glyphs written.
	@:allow(helder.engine.ui.box.UiPainter)
	static function collect(c:InlineContent, item:Int, start:Int, end:Int, withClusters:Bool):Int {
		var sh = c.shaper;
		c.ensureShaped();
		var lo = 0, hi = c.pieces - 1;
		while (lo < hi) {
			var m = (lo + hi + 1) >> 1;
			if (c.pieceStart(m) <= start) lo = m else hi = m - 1;
		}
		var p = lo;
		while (p > 0 && c.pieceStart(p - 1) == c.pieceStart(p))
			p--;
		var x = 0.0, n = 0, cap = sIds.length;
		var maxRx = Math.NEGATIVE_INFINITY, anyY = false;
		var ids = sIds, xs = sXs, ys = sYs, clusters = sClusters;
		while (p < c.pieces && c.pieceStart(p) < end) {
			var s = c.pieceStart(p), e = c.pieceEnd(p);
			if (c.pieceItem(p) != item || c.pieceKind(p) == InlineContent.ITEM || e <= start) {
				p++;
				continue;
			}
			var from = s > start ? s : start, to = e < end ? e : end, entry = c.pieceEntry(p);
			if (entry >= 0) {
				var whole = from == s && to == e, gx = x;
				var gs = sh.glyphStart(entry), gc = sh.glyphCount(entry);
				if (n + gc > cap) {
					grow(n + gc);
					cap = sIds.length;
					ids = sIds;
					xs = sXs;
					ys = sYs;
					clusters = sClusters;
				}
				if (whole) {
					for (g in gs...gs + gc) {
						var gid = sh.id(g);
						if (gid >= 0) {
							ids[n] = gid;
							var rx = gx + sh.dx(g);
							xs[n] = rx;
							if (rx > maxRx) maxRx = rx;
							var ry = sh.dy(g);
							ys[n] = ry;
							if (ry != 0) anyY = true;
							if (withClusters) clusters[n] = s + sh.cluster(g);
							n++;
						}
						gx += sh.advance(g);
					}
				} else {
					for (g in gs...gs + gc) {
						var cl = s + sh.cluster(g);
						if (cl < from || cl >= to) continue;
						var gid = sh.id(g);
						if (gid >= 0) {
							ids[n] = gid;
							var rx = gx + sh.dx(g);
							xs[n] = rx;
							if (rx > maxRx) maxRx = rx;
							var ry = sh.dy(g);
							ys[n] = ry;
							if (ry != 0) anyY = true;
							if (withClusters) clusters[n] = cl;
							n++;
						}
						gx += sh.advance(g);
					}
				}
			}
			// (the next piece where the line builder puts it: a word's width, or its units' advance)
			x += from == s && to == e ? c.pieceWidth(p) : entry >= 0 ? sh.advanceOf(entry, from - s, to - s) : 0;
			p++;
		}
		sMaxRx = maxRx;
		sAnyY = anyY;
		return n;
	}

	// the run of an item's text from start to end: each glyph's pen from its start, as the line builder places them
	public static function make(content:InlineContent, item:Int, start:Int, end:Int, fonts:FontSet, box:Box, palettes:helder.engine.ui.box.FontMatch):ShapedRun {
		var face = fonts.first;
		var n = collect(content, item, start, end, true);
		// (each glyph's characters: its cluster up to the next one above it, the text's end after the last)
		var ids = sIds, xs = sXs, ys = sYs, clusters = sClusters, ends = sEnds;
		var next = end, k = n;
		while (--k >= 0) {
			ends[k] = next;
			if (k == 0 || clusters[k - 1] != clusters[k]) next = clusters[k];
		}
		var run = new ShapedRun(face, fonts.sizeOf(face));
		run.skew = fonts.oblique && (face == fonts.primary || !face.italic) ? 0.25 : 0;
		run.bold = fonts.bold && (face == fonts.primary || face.weight < 600) ? BlockLines.embolden(fonts.sizeOf(face)) : 0;
		if (face.hasColor) run.palette = palettes.palette(face, box.style);
		run.text = content.text;
		run.reserve(n);
		for (i in 0...n) {
			var u = clusters[i] < start ? start : clusters[i];
			run.push(ids[i], xs[i], ys[i], u, ends[i] > u ? ends[i] : u + 1);
		}
		return run;
	}
}
