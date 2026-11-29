package helder.ui.box;

import helder.canvas.Paint;
import helder.canvas.Painter;
import helder.canvas.Path;

// A table's collapsed borders (§17.6.2), as Chromium paints them: each cell's segment of a line on its own,
// its style's pattern fitted to it. At a junction the wider of the two segments of a line (the earlier, left
// or top, when as wide) runs through it, the other stops at it.
class CollapsedBorders {
	public static function paint(p:Painter, g:TableGrid, x:Float, y:Float, snap:Bool) {
		var rows = g.rows, cols = g.columns, k = Borders.grid(p), path = new Path();
		inline function colLeft(c:Int):Float
			return c < cols ? g.x[c] : g.x[cols - 1] + g.widths[cols - 1];
		inline function rowTop(r:Int):Float
			return r < rows ? g.y[r] : g.y[rows - 1] + g.heights[rows - 1];
		inline function px(v:Float):Float
			return snap ? Borders.at(v, k) : v;
		// (a segment's width, a hidden row's none)
		inline function vw(r:Int, c:Int):Float
			return r < 0 || r >= rows || g.hides(r) ? 0 : g.vPainted(g.v(r, c));
		inline function hw(r:Int, c:Int):Float
			return c < 0 || c >= cols ? 0 : g.hPainted(g.h(r, c));
		// (which of two segments won its conflicts over the other, Chromium's order: the wider, the stronger
		// style, a cell's over a row's, a column's or the table's, then the earlier cell's, a cell's bottom over
		// its right, its right over its top, its top over its left; from: TableGrid.hFrom, none known: the cell
		// beside it, its edge's side)
		function rank(width:Float, style:String, from:Int):Array<Float> {
			if (width <= 0) return null;
			var own = from < TableGrid.OTHER ? 1 : 0, f = from % TableGrid.OTHER;
			return [width, TableGrid.strength(style), own, -(f >> 2), f & 3];
		}
		function vRank(r:Int, c:Int):Array<Float> {
			if (r < 0 || r >= rows || g.hides(r)) return null;
			var e = g.v(r, c);
			return rank(g.vPainted(e), g.vStyle[e], g.vFrom[e] >= 0 ? g.vFrom[e] : (r * cols + (c > 0 ? c - 1 : 0)) * 4 + (c > 0 ? RIGHT : LEFT));
		}
		function hRank(r:Int, c:Int):Array<Float> {
			if (c < 0 || c >= cols) return null;
			var e = g.h(r, c);
			return rank(g.hPainted(e), g.hStyle[e], g.hFrom[e] >= 0 ? g.hFrom[e] : ((r > 0 ? r - 1 : 0) * cols + c) * 4 + (r > 0 ? BOTTOM : TOP));
		}
		// (where segments meet, the one of each line that won its conflict runs through, and the one that won over
		// all of them is painted last, on top)
		var segments:Array<Segment> = [];
		// (in a fragmentainer: the lines of the rows here, a horizontal one beside one of them)
		for (r in 0...rows) for (c in 0...cols + 1) {
			var mine = vRank(r, c);
			if (mine == null) continue;
			var e = g.v(r, c), w = g.vPainted(e);
			var above = Math.max(hw(r, c - 1), hw(r, c)), below = Math.max(hw(r + 1, c - 1), hw(r + 1, c));
			var top = rowTop(r) - g.half(above) + (compare(mine, vRank(r - 1, c)) > 0 ? 0 : above);
			var bottom = rowTop(r + 1) - g.half(below) + (compare(mine, vRank(r + 1, c)) >= 0 ? below : 0);
			var lx = px(x + colLeft(c) - g.half(w)), ty = px(y + top), by = px(y + bottom);
			segments.push({x: lx, y: ty, w: w, h: by - ty, across: false, style: g.vStyle[e], color: g.vColor[e], rank: mine});
		}
		for (r in 0...rows + 1) for (c in 0...cols) {
			if (g.shown != null && (r == 0 || g.hides(r - 1)) && (r == rows || g.hides(r))) continue;
			var mine = hRank(r, c);
			if (mine == null) continue;
			var e = g.h(r, c), w = g.hPainted(e);
			var left = Math.max(vw(r - 1, c), vw(r, c)), right = Math.max(vw(r - 1, c + 1), vw(r, c + 1));
			var lx = px(x + colLeft(c) - g.half(left) + (compare(mine, hRank(r, c - 1)) > 0 ? 0 : left));
			var rx = px(x + colLeft(c + 1) - g.half(right) + (compare(mine, hRank(r, c + 1)) >= 0 ? right : 0));
			var ty = px(y + rowTop(r) - g.half(w));
			segments.push({x: lx, y: ty, w: rx - lx, h: w, across: true, style: g.hStyle[e], color: g.hColor[e], rank: mine});
		}
		segments.sort((a, b) -> compare(a.rank, b.rank));
		for (s in segments) segment(p, path, s.x, s.y, s.w, s.h, s.across, s.style, s.color);
	}

	// (above 0: a ranks over b, none under any)
	static function compare(a:Null<Array<Float>>, b:Null<Array<Float>>):Int {
		if (a == null || b == null) return a == b ? 0 : a == null ? -1 : 1;
		for (i in 0...a.length) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
		return 0;
	}

	static inline var LEFT = 0;
	static inline var TOP = 1;
	static inline var RIGHT = 2;
	static inline var BOTTOM = 3;

	// (a segment x, y, w, h in its style: its pattern along it, across it its bands)
	static function segment(p:Painter, path:Path, x:Float, y:Float, w:Float, h:Float, across:Bool, style:String, color:Int) {
		if (w <= 0 || h <= 0 || color >>> 24 == 0) return;
		var thick = across ? h : w, long = across ? w : h;
		inline function band(from:Float, to:Float, c:Int)
			if (across) rect(p, path, x, y + from, w, to - from, c) else rect(p, path, x + from, y, to - from, h, c);
		switch style {
			case "dashed" | "dotted":
				// (Chromium's StrokeData: a dash twice as long as the line is thick and a gap as long, three and
				// two times under 3; dots as wide as it, gaps as wide; spaced so it ends as it starts, on one;
				// too short for two dashes: solid)
				var dotted = style == "dotted", dash = dotted ? thick : thick * (thick >= 3 ? 2 : 3);
				var gap = dotted ? thick : thick * (thick >= 3 ? 1 : 2);
				if (!dotted && long <= 2 * dash) {
					rect(p, path, x, y, w, h, color);
					return;
				}
				gap = fit(long, dash, gap);
				var at = 0.0;
				while (at < long - 0.01) {
					var end = Math.min(long, at + dash);
					if (dotted && thick >= 3) {
						path.clear();
						var r = thick / 2, cx = across ? x + at + r : x + r, cy = across ? y + r : y + at + r;
						path.arc(cx, cy, r, 0, 2 * Math.PI);
						p.fill(path, Paint.solid(color));
					} else if (across) rect(p, path, x + at, y, end - at, h, color) else rect(p, path, x, y + at, w, end - at, color);
					at += dash + gap;
				}
			case "double" if (thick >= 3):
				var third = Math.ffloor((thick + 1) / 3);
				band(0, third, color);
				band(thick - third, thick, color);
			// (in the collapsing model inset is ridge and outset groove, CSS 2.1 §17.6.2; a ridge lighter then
			// darker along its line, whichever side, a groove the other way)
			case "groove" | "ridge" | "inset" | "outset":
				var half = thick - Math.ffloor(thick / 2), ridge = style == "ridge" || style == "inset";
				band(0, half, Borders.shade(color, !ridge));
				band(half, thick, Borders.shade(color, ridge));
			case _:
				rect(p, path, x, y, w, h, color);
		}
	}

	// (the gap between dashes dash long that a line long ends on a dash with, the nearest to gap: Chromium's
	// StrokeData::SelectBestDashGap)
	static function fit(long:Float, dash:Float, gap:Float):Float {
		var fewer = Math.ffloor((long + gap) / (dash + gap)), more = fewer + 1;
		var wide = fewer > 1 ? (long - fewer * dash) / (fewer - 1) : Math.POSITIVE_INFINITY, narrow = (long - more * dash) / (more - 1);
		if (narrow <= 0) return fewer > 1 ? wide : long;
		return Math.abs(wide - gap) < Math.abs(narrow - gap) ? wide : narrow;
	}

	static function rect(p:Painter, path:Path, x:Float, y:Float, w:Float, h:Float, color:Int) {
		if (w <= 0 || h <= 0) return;
		path.clear();
		path.rect(x, y, w, h);
		p.fill(path, Paint.solid(color));
	}
}

private typedef Segment = {x:Float, y:Float, w:Float, h:Float, across:Bool, style:String, color:Int, rank:Array<Float>}
