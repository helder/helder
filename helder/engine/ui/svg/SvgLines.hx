package helder.engine.ui.svg;

import helder.engine.canvas.Matrix;
import helder.engine.canvas.Path;
import helder.engine.canvas.SvgPath;

// A path as lines (its points, NaN before each subpath's first), its closes
// lines too: its length, its points along it.
class SvgLines implements helder.engine.canvas.Path.Sink {
	public final xy:Array<Float> = [];

	public function new() {}

	// a shape's commands (SvgTree.shape's) as lines within tolerance of it
	public static function of(c:Null<Array<Float>>, tolerance:Float, ?m:Matrix):SvgLines {
		var out = new SvgLines();
		if (c != null) SvgPath.into(closed(c), new Path()).flatten(out, m ?? Matrix.IDENTITY, tolerance);
		return out;
	}

	// (a close as its line: what a flattened path does not tell from a fill's)
	public static function closed(c:Array<Float>):Array<Float> {
		var p:Array<Float> = [], i = 0, x = 0.0, y = 0.0;
		while (i < c.length) {
			var n = c[i] == 2 ? 7 : c[i] == 3 ? 1 : 3;
			if (c[i] == 0) {
				x = c[i + 1];
				y = c[i + 2];
			}
			for (v in (c[i] == 3 ? [1, x, y] : c.slice(i, i + n))) p.push(v);
			i += n;
		}
		return p;
	}

	public function moveTo(x:Float, y:Float) {
		xy.push(Math.NaN);
		xy.push(0);
		xy.push(x);
		xy.push(y);
	}

	public function lineTo(x:Float, y:Float) {
		xy.push(x);
		xy.push(y);
	}

	public function close() {}

	// each line of it, until f says true
	public function each(f:(Float, Float, Float, Float) -> Bool):Bool {
		var i = 0, px = Math.NaN, py = 0.0;
		while (i < xy.length) {
			if (!Math.isNaN(xy[i]) && !Math.isNaN(px) && f(px, py, xy[i], xy[i + 1])) return true;
			px = xy[i];
			py = xy[i + 1];
			i += 2;
		}
		return false;
	}

	public function length():Float {
		var n = 0.0;
		each((x0, y0, x1, y1) -> {
			n += Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
			return false;
		});
		return n;
	}

	// the point n along it (its ends past them) and its direction there, in radians
	public function at(n:Float):Array<Float> {
		var out = xy.length < 4 ? [0.0, 0, 0] : [xy[2], xy[3], 0], first = true;
		each((x0, y0, x1, y1) -> {
			var d = Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
			if (d == 0 || n <= 0 && !first) return n <= 0;
			var k = Math.max(0, Math.min(1, n / d));
			out = [x0 + (x1 - x0) * k, y0 + (y1 - y0) * k, Math.atan2(y1 - y0, x1 - x0)];
			first = false;
			n -= d;
			return n <= 0;
		});
		return out;
	}
}
