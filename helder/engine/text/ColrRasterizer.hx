package helder.engine.text;

import haxe.io.Bytes;
import helder.engine.text.ColorPaint;

// Pure-Haxe OpenType COLRv0 / COLRv1 paint graph software rasterizer.
// Evaluates PaintColrLayers, PaintSolid, PaintLinearGradient (3-point),
// PaintRadialGradient (2-circle), PaintSweepGradient, PaintGlyph,
// PaintColrGlyph, PaintTransform / Translate / Scale / Rotate / Skew,
// ClipBox, and all 28 PaintComposite Porter-Duff & blend modes into a
// premultiplied RGBA8 bitmap.
@:structInit
class ColrBitmap {
	public var width:Int;
	public var height:Int;
	public var left:Int;
	public var top:Int;
	public var pixels:Bytes;
}

class ColrRasterizer {
	static inline var MAX_NODES = 20000;
	static inline var MAX_SIDE = 2048;

	// Rasterizes a COLR glyph of `face` at `size` px into a premultiplied RGBA8
	// bitmap, or returns null when the glyph has no COLR paint or an empty box.
	public static function rasterize(face:FontFile, glyph:Int, size:Float, ?palette:Array<Int>, foreground = 0xFF000000):Null<ColrBitmap> {
		if (size <= 0 || !face.hasColor) return null;
		var graph = face.colorPaint(glyph);
		if (graph == null) return null;
		var colr = face.colr;
		if (colr == null) return null;
		var pal = palette != null ? palette : (colr.palettes.length > 0 ? colr.palettes[0] : []);
		var scale = size / face.unitsPerEm;
		var box = colr.clipBox(glyph, face.variation);
		if (box == null) box = computeBounds(face, graph);
		var left = Math.floor(box[0] * scale);
		var top = Math.floor(-box[3] * scale);
		var right = Math.ceil(box[2] * scale);
		var bottom = Math.ceil(-box[1] * scale);
		var w = right - left;
		var h = bottom - top;
		if (w <= 0 || h <= 0) return null;
		if (w > MAX_SIDE) w = MAX_SIDE;
		if (h > MAX_SIDE) h = MAX_SIDE;

		var dst = Bytes.alloc(w * h * 4);
		dst.fill(0, dst.length, 0);
		var ctx = new EvalContext(face, pal, foreground, w, h);
		// Root transform: font units (y-up) -> bitmap pixels (y-down)
		var root = new Affine(scale, 0, 0, -scale, -left, -top);
		try ctx.paint(graph, root, dst, null) catch (_:String) {}
		return {width: w, height: h, left: left, top: top, pixels: dst};
	}

	static function computeBounds(face:FontFile, graph:ColorPaint):Array<Float> {
		var b = new ColrBounds();
		function walk(p:ColorPaint, m:Affine, depth:Int) {
			if (depth > 32) return;
			switch p {
				case Layers(ps):
					for (x in ps) walk(x, m, depth + 1);
				case Glyph(id, _):
					face.outline(id, new BoundsOutline(b, m));
				case Transform(xx, yx, xy, yy, dx, dy, child):
					walk(child, m.mul(new Affine(xx, yx, xy, yy, dx, dy)), depth + 1);
				case Clip(x0, y0, x1, y1, child):
					b.add(m.tx(x0, y0), m.ty(x0, y0));
					b.add(m.tx(x1, y0), m.ty(x1, y0));
					b.add(m.tx(x1, y1), m.ty(x1, y1));
					b.add(m.tx(x0, y1), m.ty(x0, y1));
					walk(child, m, depth + 1);
				case Composite(_, s, d):
					walk(d, m, depth + 1);
					walk(s, m, depth + 1);
				case _:
			}
		}
		walk(graph, new Affine(1, 0, 0, 1, 0, 0), 0);
		if (b.empty) return [0, face.descender, face.unitsPerEm, face.ascender];
		return [b.x0, b.y0, b.x1, b.y1];
	}
}

private class Affine {
	public final a:Float;
	public final b:Float;
	public final c:Float;
	public final d:Float;
	public final e:Float;
	public final f:Float;

	public inline function new(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		this.a = a;
		this.b = b;
		this.c = c;
		this.d = d;
		this.e = e;
		this.f = f;
	}

	public inline function tx(x:Float, y:Float):Float
		return a * x + c * y + e;

	public inline function ty(x:Float, y:Float):Float
		return b * x + d * y + f;

	public inline function mul(n:Affine):Affine
		return new Affine(
			a * n.a + c * n.b,
			b * n.a + d * n.b,
			a * n.c + c * n.d,
			b * n.c + d * n.d,
			a * n.e + c * n.f + e,
			b * n.e + d * n.f + f
		);

	public function invert():Null<Affine> {
		var det = a * d - b * c;
		if (Math.abs(det) < 1e-12) return null;
		var inv = 1.0 / det;
		return new Affine(d * inv, -b * inv, -c * inv, a * inv, (c * f - d * e) * inv, (b * e - a * f) * inv);
	}
}

private class ColrBounds {
	public var empty = true;
	public var x0 = 0.0;
	public var y0 = 0.0;
	public var x1 = 0.0;
	public var y1 = 0.0;

	public function new() {}

	public inline function add(x:Float, y:Float) {
		if (empty) {
			x0 = x1 = x;
			y0 = y1 = y;
			empty = false;
		} else {
			if (x < x0) x0 = x;
			if (x > x1) x1 = x;
			if (y < y0) y0 = y;
			if (y > y1) y1 = y;
		}
	}
}

private class BoundsOutline implements Outline {
	final b:ColrBounds;
	final m:Affine;

	public function new(b:ColrBounds, m:Affine) {
		this.b = b;
		this.m = m;
	}

	public function moveTo(x:Float, y:Float)
		b.add(m.tx(x, y), m.ty(x, y));

	public function lineTo(x:Float, y:Float)
		b.add(m.tx(x, y), m.ty(x, y));

	public function quadTo(cx:Float, cy:Float, x:Float, y:Float) {
		b.add(m.tx(cx, cy), m.ty(cx, cy));
		b.add(m.tx(x, y), m.ty(x, y));
	}

	public function cubicTo(c1x:Float, c1y:Float, c2x:Float, c2y:Float, x:Float, y:Float) {
		b.add(m.tx(c1x, c1y), m.ty(c1x, c1y));
		b.add(m.tx(c2x, c2y), m.ty(c2x, c2y));
		b.add(m.tx(x, y), m.ty(x, y));
	}

	public function close() {}
}

private class AffineOutline implements Outline {
	final r:Rasterizer;
	final m:Affine;

	public function new(r:Rasterizer, m:Affine) {
		this.r = r;
		this.m = m;
	}

	public function moveTo(x:Float, y:Float)
		r.moveTo(m.tx(x, y), m.ty(x, y));

	public function lineTo(x:Float, y:Float)
		r.lineTo(m.tx(x, y), m.ty(x, y));

	public function quadTo(cx:Float, cy:Float, x:Float, y:Float)
		r.quadTo(m.tx(cx, cy), m.ty(cx, cy), m.tx(x, y), m.ty(x, y));

	public function cubicTo(c1x:Float, c1y:Float, c2x:Float, c2y:Float, x:Float, y:Float)
		r.cubicTo(m.tx(c1x, c1y), m.ty(c1x, c1y), m.tx(c2x, c2y), m.ty(c2x, c2y), m.tx(x, y), m.ty(x, y));

	public function close()
		r.close();
}

@:structInit
private class ResolvedStop {
	public var offset:Float;
	public var r:Float;
	public var g:Float;
	public var b:Float;
	public var a:Float;
}

private class EvalContext {
	final face:FontFile;
	final palette:Array<Int>;
	final foreground:Int;
	final w:Int;
	final h:Int;
	final raster:Rasterizer;
	var budget = 20000;

	public function new(face:FontFile, palette:Array<Int>, foreground:Int, w:Int, h:Int) {
		this.face = face;
		this.palette = palette;
		this.foreground = foreground;
		this.w = w;
		this.h = h;
		this.raster = new Rasterizer(w, h);
	}

	public function paint(g:ColorPaint, m:Affine, dst:Bytes, mask:Null<Bytes>) {
		if (--budget < 0) throw "ColrRasterizer: graph too large";
		switch g {
			case Layers(ps):
				for (child in ps) paint(child, m, dst, mask);
			case Transform(xx, yx, xy, yy, dx, dy, child):
				paint(child, m.mul(new Affine(xx, yx, xy, yy, dx, dy)), dst, mask);
			case Glyph(id, child):
				var gm = rasterizeGlyph(id, m);
				if (mask != null) intersectMask(gm, mask);
				switch child {
					case Solid(_, _) | Linear(_, _, _, _, _, _, _) | Radial(_, _, _, _, _, _, _) | Sweep(_, _, _, _, _):
						paint(child, m, dst, gm);
					case _:
						var tmp = Bytes.alloc(w * h * 4);
						tmp.fill(0, tmp.length, 0);
						paint(child, m, tmp, null);
						blitMaskedOver(dst, tmp, gm);
				}
			case Clip(x0, y0, x1, y1, child):
				var cm = rasterizeRect(x0, y0, x1, y1, m);
				if (mask != null) intersectMask(cm, mask);
				var tmp = Bytes.alloc(w * h * 4);
				tmp.fill(0, tmp.length, 0);
				paint(child, m, tmp, null);
				blitMaskedOver(dst, tmp, cm);
			case Composite(mode, source, backdrop):
				var back = Bytes.alloc(w * h * 4);
				back.fill(0, back.length, 0);
				paint(backdrop, m, back, null);
				var src = Bytes.alloc(w * h * 4);
				src.fill(0, src.length, 0);
				paint(source, m, src, null);
				compositeBuffers(back, src, mode);
				if (mask != null) blitMaskedOver(dst, back, mask) else blitOver(dst, back);
			case Solid(entry, alpha):
				fillSolid(dst, mask, entry, alpha);
			case Linear(line, x0, y0, x1, y1, x2, y2):
				fillLinear(dst, mask, m, line, x0, y0, x1, y1, x2, y2);
			case Radial(line, x0, y0, r0, x1, y1, r1):
				fillRadial(dst, mask, m, line, x0, y0, r0, x1, y1, r1);
			case Sweep(line, cx, cy, startDeg, endDeg):
				fillSweep(dst, mask, m, line, cx, cy, startDeg, endDeg);
		}
	}

	function rasterizeGlyph(id:Int, m:Affine):Bytes {
		raster.reset(w, h);
		raster.scaleX = 1;
		raster.scaleY = 1;
		raster.offsetX = 0;
		raster.offsetY = 0;
		raster.skew = 0;
		face.outline(id, new AffineOutline(raster, m));
		var out = Bytes.alloc(w * h);
		raster.writeTo(out, 0, w);
		return out;
	}

	function rasterizeRect(x0:Float, y0:Float, x1:Float, y1:Float, m:Affine):Bytes {
		raster.reset(w, h);
		raster.scaleX = 1;
		raster.scaleY = 1;
		raster.offsetX = 0;
		raster.offsetY = 0;
		raster.skew = 0;
		var ao = new AffineOutline(raster, m);
		ao.moveTo(x0, y0);
		ao.lineTo(x1, y0);
		ao.lineTo(x1, y1);
		ao.lineTo(x0, y1);
		ao.close();
		var out = Bytes.alloc(w * h);
		raster.writeTo(out, 0, w);
		return out;
	}

	static function intersectMask(a:Bytes, b:Bytes) {
		for (i in 0...a.length) {
			var av = a.get(i), bv = b.get(i);
			a.set(i, (av * bv + 127) >> 8);
		}
	}

	inline function resolveArgb(entry:Int):Int {
		if (entry == ColorPaints.FOREGROUND) return foreground;
		return entry >= 0 && entry < palette.length ? palette[entry] : 0;
	}

	function resolveStops(line:ColorLine):Array<ResolvedStop> {
		var out:Array<ResolvedStop> = [];
		for (s in line.stops) {
			var argb = resolveArgb(s.entry);
			var a = (((argb >>> 24) & 0xFF) / 255.0) * clamp01(s.alpha);
			out.push({
				offset: s.offset,
				r: (((argb >>> 16) & 0xFF) / 255.0) * a,
				g: (((argb >>> 8) & 0xFF) / 255.0) * a,
				b: ((argb & 0xFF) / 255.0) * a,
				a: a
			});
		}
		// Insertion sort (stable) by stop offset
		for (i in 1...out.length) {
			var cur = out[i], j = i - 1;
			while (j >= 0 && out[j].offset > cur.offset) {
				out[j + 1] = out[j];
				j--;
			}
			out[j + 1] = cur;
		}
		return out;
	}

	static function sampleStops(stops:Array<ResolvedStop>, extend:Int, t:Float, out:haxe.ds.Vector<Float>) {
		var n = stops.length;
		if (n == 0) {
			out[0] = out[1] = out[2] = out[3] = 0;
			return;
		}
		if (n == 1) {
			var s = stops[0];
			out[0] = s.r;
			out[1] = s.g;
			out[2] = s.b;
			out[3] = s.a;
			return;
		}
		var lo = stops[0].offset, hi = stops[n - 1].offset;
		var span = hi - lo;
		if (span <= 1e-9) {
			var s = t < lo ? stops[0] : stops[n - 1];
			out[0] = s.r;
			out[1] = s.g;
			out[2] = s.b;
			out[3] = s.a;
			return;
		}
		var u = (t - lo) / span;
		if (extend == ColorPaints.REPEAT) {
			u = u - Math.floor(u);
		} else if (extend == ColorPaints.REFLECT) {
			var p = Math.floor(u);
			u = u - p;
			if ((p & 1) != 0) u = 1.0 - u;
		} else {
			if (u < 0) u = 0 else if (u > 1) u = 1;
		}
		var pos = lo + u * span;
		var idx = 0;
		while (idx + 1 < n - 1 && stops[idx + 1].offset < pos)
			idx++;
		var s0 = stops[idx], s1 = stops[idx + 1];
		var d = s1.offset - s0.offset;
		var f = d <= 1e-9 ? 1.0 : clamp01((pos - s0.offset) / d);
		out[0] = s0.r + (s1.r - s0.r) * f;
		out[1] = s0.g + (s1.g - s0.g) * f;
		out[2] = s0.b + (s1.b - s0.b) * f;
		out[3] = s0.a + (s1.a - s0.a) * f;
	}

	function fillSolid(dst:Bytes, mask:Null<Bytes>, entry:Int, alpha:Float) {
		var argb = resolveArgb(entry);
		var a = (((argb >>> 24) & 0xFF) / 255.0) * clamp01(alpha);
		if (a <= 0) return;
		var sr = (((argb >>> 16) & 0xFF) / 255.0) * a;
		var sg = (((argb >>> 8) & 0xFF) / 255.0) * a;
		var sb = ((argb & 0xFF) / 255.0) * a;
		var total = w * h;
		for (i in 0...total) {
			var cov = mask == null ? 1.0 : mask.get(i) / 255.0;
			if (cov <= 0) continue;
			blendOverPixel(dst, i << 2, sr * cov, sg * cov, sb * cov, a * cov);
		}
	}

	function fillLinear(dst:Bytes, mask:Null<Bytes>, m:Affine, line:ColorLine, x0:Float, y0:Float, x1:Float, y1:Float, x2:Float, y2:Float) {
		var inv = m.invert();
		if (inv == null) return;
		var stops = resolveStops(line);
		if (stops.length == 0) return;
		// Stripes parallel to p0->p2: normal n = (-(y2-y0), x2-x0)
		var nx = -(y2 - y0), ny = x2 - x0;
		var denom = nx * (x1 - x0) + ny * (y1 - y0);
		if (Math.abs(denom) < 1e-9) return;
		var invDenom = 1.0 / denom;
		var sample = new haxe.ds.Vector<Float>(4);
		for (py in 0...h) {
			var row = py * w;
			for (px in 0...w) {
				var idx = row + px;
				var cov = mask == null ? 1.0 : mask.get(idx) / 255.0;
				if (cov <= 0) continue;
				var fx = inv.tx(px + 0.5, py + 0.5);
				var fy = inv.ty(px + 0.5, py + 0.5);
				var t = (nx * (fx - x0) + ny * (fy - y0)) * invDenom;
				sampleStops(stops, line.extend, t, sample);
				blendOverPixel(dst, idx << 2, sample[0] * cov, sample[1] * cov, sample[2] * cov, sample[3] * cov);
			}
		}
	}

	function fillRadial(dst:Bytes, mask:Null<Bytes>, m:Affine, line:ColorLine, x0:Float, y0:Float, r0:Float, x1:Float, y1:Float, r1:Float) {
		var inv = m.invert();
		if (inv == null) return;
		var stops = resolveStops(line);
		if (stops.length == 0) return;
		var dx = x1 - x0, dy = y1 - y0, dr = r1 - r0;
		var aCoef = dx * dx + dy * dy - dr * dr;
		var sample = new haxe.ds.Vector<Float>(4);
		for (py in 0...h) {
			var row = py * w;
			for (px in 0...w) {
				var idx = row + px;
				var cov = mask == null ? 1.0 : mask.get(idx) / 255.0;
				if (cov <= 0) continue;
				var fx = inv.tx(px + 0.5, py + 0.5) - x0;
				var fy = inv.ty(px + 0.5, py + 0.5) - y0;
				var bCoef = -(fx * dx + fy * dy + r0 * dr);
				var cCoef = fx * fx + fy * fy - r0 * r0;
				var t = Math.NaN;
				if (Math.abs(aCoef) < 1e-9) {
					if (Math.abs(bCoef) > 1e-9) {
						var cand = -cCoef / (2 * bCoef);
						if (r0 + cand * dr >= 0) t = cand;
					}
				} else {
					var disc = bCoef * bCoef - aCoef * cCoef;
					if (disc >= 0) {
						var sq = Math.sqrt(disc);
						var t1 = (-bCoef + sq) / aCoef;
						var t2 = (-bCoef - sq) / aCoef;
						var hi = t1 > t2 ? t1 : t2;
						var lo = t1 > t2 ? t2 : t1;
						if (r0 + hi * dr >= 0) t = hi else if (r0 + lo * dr >= 0) t = lo;
					}
				}
				if (Math.isNaN(t)) continue;
				sampleStops(stops, line.extend, t, sample);
				blendOverPixel(dst, idx << 2, sample[0] * cov, sample[1] * cov, sample[2] * cov, sample[3] * cov);
			}
		}
	}

	function fillSweep(dst:Bytes, mask:Null<Bytes>, m:Affine, line:ColorLine, cx:Float, cy:Float, startDeg:Float, endDeg:Float) {
		var inv = m.invert();
		if (inv == null) return;
		var stops = resolveStops(line);
		if (stops.length == 0) return;
		var span = endDeg - startDeg;
		if (Math.abs(span) < 1e-9) return;
		var invSpan = 1.0 / span;
		var sample = new haxe.ds.Vector<Float>(4);
		for (py in 0...h) {
			var row = py * w;
			for (px in 0...w) {
				var idx = row + px;
				var cov = mask == null ? 1.0 : mask.get(idx) / 255.0;
				if (cov <= 0) continue;
				var fx = inv.tx(px + 0.5, py + 0.5) - cx;
				var fy = inv.ty(px + 0.5, py + 0.5) - cy;
				var deg = Math.atan2(fy, fx) * (180.0 / Math.PI);
				if (deg < 0) deg += 360.0;
				var t = (deg - startDeg) * invSpan;
				sampleStops(stops, line.extend, t, sample);
				blendOverPixel(dst, idx << 2, sample[0] * cov, sample[1] * cov, sample[2] * cov, sample[3] * cov);
			}
		}
	}

	static inline function blendOverPixel(dst:Bytes, o:Int, sr:Float, sg:Float, sb:Float, sa:Float) {
		if (sa <= 0) return;
		var inv = 1.0 - sa;
		var dr = dst.get(o) / 255.0;
		var dg = dst.get(o + 1) / 255.0;
		var db = dst.get(o + 2) / 255.0;
		var da = dst.get(o + 3) / 255.0;
		dst.set(o, toByte(sr + dr * inv));
		dst.set(o + 1, toByte(sg + dg * inv));
		dst.set(o + 2, toByte(sb + db * inv));
		dst.set(o + 3, toByte(sa + da * inv));
	}

	static function blitOver(dst:Bytes, src:Bytes) {
		var n = dst.length >> 2;
		for (i in 0...n) {
			var o = i << 2;
			var sa = src.get(o + 3) / 255.0;
			if (sa <= 0) continue;
			blendOverPixel(dst, o, src.get(o) / 255.0, src.get(o + 1) / 255.0, src.get(o + 2) / 255.0, sa);
		}
	}

	static function blitMaskedOver(dst:Bytes, src:Bytes, mask:Bytes) {
		var n = mask.length;
		for (i in 0...n) {
			var cov = mask.get(i) / 255.0;
			if (cov <= 0) continue;
			var o = i << 2;
			var sa = (src.get(o + 3) / 255.0) * cov;
			if (sa <= 0) continue;
			blendOverPixel(dst, o, (src.get(o) / 255.0) * cov, (src.get(o + 1) / 255.0) * cov, (src.get(o + 2) / 255.0) * cov, sa);
		}
	}

	// Composites premultiplied RGBA8 `src` over `dst` in-place using COLRv1 mode (0..27).
	static function compositeBuffers(dst:Bytes, src:Bytes, mode:Int) {
		var n = dst.length >> 2;
		for (i in 0...n) {
			var o = i << 2;
			var sr = src.get(o) / 255.0, sg = src.get(o + 1) / 255.0, sb = src.get(o + 2) / 255.0, sa = src.get(o + 3) / 255.0;
			var dr = dst.get(o) / 255.0, dg = dst.get(o + 1) / 255.0, db = dst.get(o + 2) / 255.0, da = dst.get(o + 3) / 255.0;
			var rr = 0.0, rg = 0.0, rb = 0.0, ra = 0.0;
			if (mode <= 12) {
				// Porter-Duff modes
				switch mode {
					case 0: // clear
					case 1: // src
						rr = sr; rg = sg; rb = sb; ra = sa;
					case 2: // dst
						rr = dr; rg = dg; rb = db; ra = da;
					case 3: // src-over
						var inv = 1 - sa;
						rr = sr + dr * inv; rg = sg + dg * inv; rb = sb + db * inv; ra = sa + da * inv;
					case 4: // dst-over
						var inv = 1 - da;
						rr = dr + sr * inv; rg = dg + sg * inv; rb = db + sb * inv; ra = da + sa * inv;
					case 5: // src-in
						rr = sr * da; rg = sg * da; rb = sb * da; ra = sa * da;
					case 6: // dst-in
						rr = dr * sa; rg = dg * sa; rb = db * sa; ra = da * sa;
					case 7: // src-out
						var inv = 1 - da;
						rr = sr * inv; rg = sg * inv; rb = sb * inv; ra = sa * inv;
					case 8: // dst-out
						var inv = 1 - sa;
						rr = dr * inv; rg = dg * inv; rb = db * inv; ra = da * inv;
					case 9: // src-atop
						var inv = 1 - sa;
						rr = sr * da + dr * inv; rg = sg * da + dg * inv; rb = sb * da + db * inv; ra = da;
					case 10: // dst-atop
						var inv = 1 - da;
						rr = dr * sa + sr * inv; rg = dg * sa + sg * inv; rb = db * sa + sb * inv; ra = sa;
					case 11: // xor
						var is = 1 - sa, id = 1 - da;
						rr = sr * id + dr * is; rg = sg * id + dg * is; rb = sb * id + db * is; ra = sa * id + da * is;
					case 12: // plus
						rr = sr + dr; rg = sg + dg; rb = sb + db; ra = sa + da;
					case _:
				}
			} else {
				var csR = sa > 0 ? sr / sa : 0, csG = sa > 0 ? sg / sa : 0, csB = sa > 0 ? sb / sa : 0;
				var cdR = da > 0 ? dr / da : 0, cdG = da > 0 ? dg / da : 0, cdB = da > 0 ? db / da : 0;
				var bR = 0.0, bG = 0.0, bB = 0.0;
				if (mode <= 23) {
					bR = blendChannel(mode, cdR, csR);
					bG = blendChannel(mode, cdG, csG);
					bB = blendChannel(mode, cdB, csB);
				} else {
					var hsl = blendHsl(mode, cdR, cdG, cdB, csR, csG, csB);
					bR = hsl[0];
					bG = hsl[1];
					bB = hsl[2];
				}
				var sad = sa * da;
				rr = (1 - sa) * dr + (1 - da) * sr + sad * bR;
				rg = (1 - sa) * dg + (1 - da) * sg + sad * bG;
				rb = (1 - sa) * db + (1 - da) * sb + sad * bB;
				ra = sa + da - sad;
			}
			dst.set(o, toByte(rr));
			dst.set(o + 1, toByte(rg));
			dst.set(o + 2, toByte(rb));
			dst.set(o + 3, toByte(ra));
		}
	}

	static inline function blendChannel(mode:Int, cb:Float, cs:Float):Float {
		return switch mode {
			case 13: cb + cs - cb * cs; // screen
			case 14: cb <= 0.5 ? 2 * cb * cs : 1 - 2 * (1 - cb) * (1 - cs); // overlay
			case 15: cb < cs ? cb : cs; // darken
			case 16: cb > cs ? cb : cs; // lighten
			case 17: cb == 0 ? 0 : cs >= 1 ? 1 : Math.min(1, cb / (1 - cs)); // color-dodge
			case 18: cb >= 1 ? 1 : cs == 0 ? 0 : 1 - Math.min(1, (1 - cb) / cs); // color-burn
			case 19: cs <= 0.5 ? 2 * cb * cs : 1 - 2 * (1 - cb) * (1 - cs); // hard-light
			case 20:
				if (cs <= 0.5) cb - (1 - 2 * cs) * cb * (1 - cb)
				else {
					var d = cb <= 0.25 ? ((16 * cb - 12) * cb + 4) * cb : Math.sqrt(cb);
					cb + (2 * cs - 1) * (d - cb);
				} // soft-light
			case 21: Math.abs(cb - cs); // difference
			case 22: cb + cs - 2 * cb * cs; // exclusion
			case 23: cb * cs; // multiply
			case _: cs;
		}
	}

	static function blendHsl(mode:Int, br:Float, bg:Float, bb:Float, sr:Float, sg:Float, sb:Float):Array<Float> {
		inline function lum(r:Float, g:Float, b:Float)
			return 0.3 * r + 0.59 * g + 0.11 * b;
		inline function sat(r:Float, g:Float, b:Float)
			return Math.max(r, Math.max(g, b)) - Math.min(r, Math.min(g, b));
		function clipColor(r:Float, g:Float, b:Float):Array<Float> {
			var l = lum(r, g, b);
			var n = Math.min(r, Math.min(g, b));
			var x = Math.max(r, Math.max(g, b));
			if (n < 0) {
				var d = l - n;
				if (d > 1e-9) {
					r = l + ((r - l) * l) / d;
					g = l + ((g - l) * l) / d;
					b = l + ((b - l) * l) / d;
				}
			}
			if (x > 1) {
				var d = x - l;
				if (d > 1e-9) {
					r = l + ((r - l) * (1 - l)) / d;
					g = l + ((g - l) * (1 - l)) / d;
					b = l + ((b - l) * (1 - l)) / d;
				}
			}
			return [r, g, b];
		}
		function setLum(r:Float, g:Float, b:Float, l:Float):Array<Float> {
			var d = l - lum(r, g, b);
			return clipColor(r + d, g + d, b + d);
		}
		function setSat(r:Float, g:Float, b:Float, s:Float):Array<Float> {
			var c = [r, g, b];
			var idx = [0, 1, 2];
			if (c[idx[0]] > c[idx[1]]) { var t = idx[0]; idx[0] = idx[1]; idx[1] = t; }
			if (c[idx[1]] > c[idx[2]]) { var t = idx[1]; idx[1] = idx[2]; idx[2] = t; }
			if (c[idx[0]] > c[idx[1]]) { var t = idx[0]; idx[0] = idx[1]; idx[1] = t; }
			var mn = idx[0], md = idx[1], mx = idx[2];
			if (c[mx] > c[mn]) {
				c[md] = ((c[md] - c[mn]) * s) / (c[mx] - c[mn]);
				c[mx] = s;
			} else {
				c[md] = 0;
				c[mx] = 0;
			}
			c[mn] = 0;
			return c;
		}
		return switch mode {
			case 24: // hue
				var c = setSat(sr, sg, sb, sat(br, bg, bb));
				setLum(c[0], c[1], c[2], lum(br, bg, bb));
			case 25: // saturation
				var c = setSat(br, bg, bb, sat(sr, sg, sb));
				setLum(c[0], c[1], c[2], lum(br, bg, bb));
			case 26: // color
				setLum(sr, sg, sb, lum(br, bg, bb));
			case 27: // luminosity
				setLum(br, bg, bb, lum(sr, sg, sb));
			case _: [sr, sg, sb];
		}
	}

	static inline function clamp01(v:Float):Float
		return v < 0 ? 0 : v > 1 ? 1 : v;

	static inline function toByte(v:Float):Int {
		var n = Math.round(clamp01(v) * 255.0);
		return n < 0 ? 0 : n > 255 ? 255 : n;
	}
}
