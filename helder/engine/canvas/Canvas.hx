package helder.engine.canvas;

import helder.core.Bitmap;

import helder.core.Color;
import haxe.ds.Vector;
import haxe.io.Bytes;
import helder.engine.canvas.Blend.Blender;
import helder.engine.canvas.Blend.Pixel;
import helder.engine.canvas.Paint.Shader;
import hxmc.simd.I32x4;
import hxmc.simd.U16x8;
import hxmc.simd.U8x16;

// A 2D canvas drawn on the CPU: paths filled by non-zero or even-odd,
// stroked (Stroke: width, joins, caps, dashes, as outlines), images,
// with paints (colours, gradients, patterns), opacity and blend modes;
// a transform stack, clips (each a coverage mask), layers (saveLayer:
// drawn apart, then composited with an opacity, a blend mode, a mask and a
// filter: Filter's blur, drop shadow, colour matrices).
// Coverage is analytic (Raster: each pixel's exact area), into
// premultiplied RGBA8 (bitmap), so its pixels are the same on every
// machine. Its buffers are made with it, or once for the deepest save:
// drawing allocates nothing.
//
//   var c = new Canvas(200, 100);
//   var p = new Path();
//   p.roundRect(10, 10, 180, 80, 12);
//   c.fill(p, Paint.solid(0xFF3366CC));
//   File.saveBytes("out.png", c.toPng());
final class Canvas implements Painter {
	public var width(default, null):Int;
	public var height(default, null):Int;
	// the canvas's own pixels (a layer's go elsewhere until it is restored)
	public final bitmap:Bitmap;

	final raster:Raster;
	final stroker = new Stroker();
	// a row's coverage, a span's shaded colours
	final cov:Bytes;
	final span:Vector<Float>;
	final src = new Pixel();
	final dst = new Pixel();
	final inverse = new Matrix();
	final scratch = new Path();
	var image:Null<Pattern> = null;

	final states:Array<State> = [];
	var depth = 0;
	var state:State;
	var activeLayer:Null<State> = null;
	final rectBuf = new Vector<Float>(4);
	// the pixels drawn into: the bitmap's, or the innermost layer's
	var target:Bytes;

	// curves flattened within this many device pixels
	public var tolerance = 0.1;

	public function new(width:Int, height:Int) {
		if (width < 1) width = 1;
		if (height < 1) height = 1;
		this.width = width;
		this.height = height;
		bitmap = new Bitmap(width, height);
		target = bitmap.pixels;
		raster = new Raster(width, height);
		cov = Bytes.alloc(width + 32);
		span = new Vector(width * 4);
		state = new State();
		state.reset(width, height);
		states.push(state);
	}

	// the current transform (user units to device pixels): changed in place
	public var matrix(get, never):Matrix;

	inline function get_matrix()
		return state.matrix;

	public function translate(x:Float, y:Float)
		state.matrix.translate(x, y);

	public function scale(x:Float, y:Float)
		state.matrix.scale(x, y);

	public function rotate(angle:Float)
		state.matrix.rotate(angle);

	public function transform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float)
		state.matrix.transform(a, b, c, d, e, f);

	public function setTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float)
		state.matrix.set(a, b, c, d, e, f);

	public function resetTransform()
		state.matrix.identity();

	public var saveCount(get, never):Int;

	inline function get_saveCount()
		return depth;

	// the transform and the clip kept, to come back to with restore()
	public function save() {
		depth++;
		if (states.length <= depth) states.push(new State());
		var s = states[depth];
		s.inherit(state);
		state = s;
	}

	// what follows drawn apart, then composited with alpha, blend (null:
	// source-over) and mask (a coverage of the canvas's size, or null) at
	// restore(), its pixels through filter first; a save as well
	public function saveLayer(alpha = 1.0, ?blend:Blender, ?mask:Mask, ?filter:Filter) {
		save();
		var s = state;
		s.layer = true;
		s.layerAlpha = alpha;
		s.layerBlend = blend;
		s.layerMask = mask;
		s.layerFilter = filter;
		s.under = target;
		s.prevLayer = activeLayer;
		activeLayer = s;
		if (s.pixels == null || s.pixels.length != width * height * 4) {
			s.pixels = Bytes.alloc(width * height * 4);
			s.pixels.fill(0, width * height * 4, 0);
		} else if (s.prevDirtyX0 < s.prevDirtyX1 && s.prevDirtyY0 < s.prevDirtyY1) {
			var rw = (s.prevDirtyX1 - s.prevDirtyX0) * 4;
			if (s.prevDirtyX0 == 0 && s.prevDirtyX1 == width) {
				s.pixels.fill(s.prevDirtyY0 * width * 4, (s.prevDirtyY1 - s.prevDirtyY0) * width * 4, 0);
			} else {
				for (y in s.prevDirtyY0...s.prevDirtyY1)
					s.pixels.fill((y * width + s.prevDirtyX0) * 4, rw, 0);
			}
		}
		s.dirtyX0 = width;
		s.dirtyY0 = height;
		s.dirtyX1 = 0;
		s.dirtyY1 = 0;
		target = s.pixels;
	}

	public function restore() {
		if (depth == 0) return;
		var s = state;
		depth--;
		state = states[depth];
		if (s.layer) {
			target = s.under;
			s.layer = false;
			activeLayer = s.prevLayer;
			s.prevLayer = null;
			// (its filter on its pixels first: a blur, a shadow, a colour matrix)
			if (s.layerFilter != null) {
				s.layerFilter.apply(new Bitmap(width, height, s.pixels));
				s.prevDirtyX0 = 0;
				s.prevDirtyY0 = 0;
				s.prevDirtyX1 = width;
				s.prevDirtyY1 = height;
				compositeLayer(s, state.clipX0, state.clipY0, state.clipX1, state.clipY1);
			} else {
				s.prevDirtyX0 = s.dirtyX0;
				s.prevDirtyY0 = s.dirtyY0;
				s.prevDirtyX1 = s.dirtyX1;
				s.prevDirtyY1 = s.dirtyY1;
				var unbounded = s.layerBlend != null && s.layerBlend.unbounded;
				if (unbounded) {
					compositeLayer(s, state.clipX0, state.clipY0, state.clipX1, state.clipY1);
				} else if (s.dirtyX0 < s.dirtyX1 && s.dirtyY0 < s.dirtyY1) {
					var x0 = s.dirtyX0 > state.clipX0 ? s.dirtyX0 : state.clipX0;
					var y0 = s.dirtyY0 > state.clipY0 ? s.dirtyY0 : state.clipY0;
					var x1 = s.dirtyX1 < state.clipX1 ? s.dirtyX1 : state.clipX1;
					var y1 = s.dirtyY1 < state.clipY1 ? s.dirtyY1 : state.clipY1;
					if (x0 < x1 && y0 < y1) compositeLayer(s, x0, y0, x1, y1);
				}
			}
			s.layerFilter = null;
			s.layerMask = null;
			s.layerBlend = null;
			s.under = null;
		}
	}

	public function restoreToCount(count:Int) {
		while (depth > count)
			restore();
	}

	// (a rectangle through the transform, within the clip's, where its edges are the pixels': into box; empty outside it)
	function pixelRect(x0:Float, y0:Float, x1:Float, y1:Float):Bool {
		var m = state.matrix;
		if (m.b != 0 || m.c != 0) return false;
		var ax = x0 * m.a + m.e, bx = x1 * m.a + m.e;
		var ay = y0 * m.d + m.f, by = y1 * m.d + m.f;
		if (!Math.isFinite(ax) || !Math.isFinite(bx) || !Math.isFinite(ay) || !Math.isFinite(by)) return false;
		if (ax > bx) {
			var t = ax;
			ax = bx;
			bx = t;
		}
		if (ay > by) {
			var t = ay;
			ay = by;
			by = t;
		}
		var cx0 = state.clipX0, cx1 = state.clipX1, cy0 = state.clipY0, cy1 = state.clipY1;
		if (ax >= cx1 || bx <= cx0 || ay >= cy1 || by <= cy0) {
			box[0] = box[2] = cx0;
			box[1] = box[3] = cy0;
			return true;
		}
		var ix0 = ax <= cx0 ? cx0 : Std.int(Math.round(ax));
		var ix1 = bx >= cx1 ? cx1 : Std.int(Math.round(bx));
		var iy0 = ay <= cy0 ? cy0 : Std.int(Math.round(ay));
		var iy1 = by >= cy1 ? cy1 : Std.int(Math.round(by));
		if ((ax > cx0 && Math.abs(ax - ix0) > 1e-5)
			|| (bx < cx1 && Math.abs(bx - ix1) > 1e-5)
			|| (ay > cy0 && Math.abs(ay - iy0) > 1e-5)
			|| (by < cy1 && Math.abs(by - iy1) > 1e-5)) return false;
		box[0] = ix0;
		box[1] = iy0;
		box[2] = ix1;
		box[3] = iy1;
		return true;
	}

	final box = new Vector<Int>(4);

	function clipAxisRect(x0:Float, y0:Float, x1:Float, y1:Float):Bool {
		if (!pixelRect(x0, y0, x1, y1)) return false;
		state.clipX0 = box[0];
		state.clipY0 = box[1];
		state.clipX1 = box[2];
		state.clipY1 = box[3];
		return true;
	}

	// the clip narrowed to the path's inside (by the transform now)
	public function clip(path:Path, evenOdd = false) {
		if (state.clipX0 >= state.clipX1 || state.clipY0 >= state.clipY1) return;
		if (state.matrix.b == 0 && state.matrix.c == 0 && path.asRect(rectBuf)) {
			if (clipAxisRect(rectBuf[0], rectBuf[1], rectBuf[2], rectBuf[3])) return;
		}
		raster.reset();
		path.flatten(raster, state.matrix, tolerance);
		var mask = state.ownMask(depth, width, height);
		// (rows and columns outside the path: out of the clip)
		var x0 = state.clipX0, x1 = state.clipX1, y0 = state.clipY0, y1 = state.clipY1;
		var ry0 = raster.y0, ry1 = raster.y1, rx0 = raster.x0, rx1 = raster.x1;
		for (y in y0...y1) {
			var row = y * width;
			if (y < ry0 || y >= ry1 || raster.isEmpty()) {
				mask.fill(row + x0, x1 - x0, 0);
				continue;
			}
			raster.row(y, cov, evenOdd);
			var sa = raster.spanStart, sb = raster.spanEnd;
			if (sa < x0) sa = x0;
			if (sb > x1) sb = x1;
			if (sa >= sb) {
				mask.fill(row + x0, x1 - x0, 0);
				continue;
			}
			mask.fill(row + x0, sa - x0, 0);
			mask.fill(row + sb, x1 - sb, 0);
			for (x in sa...sb) {
				var c = cov.get(x);
				if (c != 255) mask.set(row + x, c == 0 ? 0 : div255(mask.get(row + x) * c));
			}
		}
		raster.discard();
		var nx0 = rx0 > x0 ? rx0 : x0, nx1 = rx1 < x1 ? rx1 : x1, ny0 = ry0 > y0 ? ry0 : y0, ny1 = ry1 < y1 ? ry1 : y1;
		if (nx1 < nx0) nx1 = nx0;
		if (ny1 < ny0) ny1 = ny0;
		state.clipX0 = nx0;
		state.clipX1 = nx1;
		state.clipY0 = ny0;
		state.clipY1 = ny1;
	}

	public function clipRect(x:Float, y:Float, w:Float, h:Float) {
		if (!Math.isFinite(x) || !Math.isFinite(y) || !Math.isFinite(w) || !Math.isFinite(h)) return;
		if (state.clipX0 >= state.clipX1 || state.clipY0 >= state.clipY1) return;
		if (clipAxisRect(x, y, x + w, y + h)) return;
		scratch.clear();
		scratch.rect(x, y, w, h);
		clip(scratch);
	}

	// the path's inside painted
	public function fill(path:Path, paint:Paint, evenOdd = false) {
		raster.reset();
		path.flatten(raster, state.matrix, tolerance);
		draw(paint, evenOdd);
	}

	// the path's stroke painted (its outline through the transform: a
	// non-uniform scale makes it wider one way)
	public function stroke(path:Path, style:Stroke, paint:Paint) {
		if (!(style.width > 0) || !Math.isFinite(style.width)) return;
		raster.reset();
		if (!ring(path, style)) stroker.stroke(path, style, state.matrix, raster, tolerance);
		draw(paint, false);
	}

	// (a circle's stroke, a chart's points: its outer edge and its inner one wound against it, no joins made)
	function ring(path:Path, style:Stroke):Bool {
		var m = state.matrix;
		if (m.b != 0 || m.c != 0 || m.a != m.d || !(m.a > 0) || style.dash != null || !path.asCircle(rectBuf)) return false;
		// (its ends capped past it)
		if (path.verbCount == 5 && style.cap.kind != 0) return false;
		var x = rectBuf[0] * m.a + m.e, y = rectBuf[1] * m.a + m.f, r = rectBuf[2] * m.a, h = style.width / 2 * m.a;
		circle(x, y, r + h, 1);
		if (r > h) circle(x, y, r - h, -1);
		return true;
	}

	// (in device pixels, as many chords as flattening its curves makes)
	function circle(x:Float, y:Float, r:Float, way:Int) {
		var n = 4 + 4 * Std.int(Math.sqrt(0.345 * r / tolerance));
		if (n > 4000) n = 4000;
		if (n != chords) {
			chords = n;
			chordCos = Math.cos(2 * Math.PI / n);
			chordSin = Math.sin(2 * Math.PI / n);
		}
		var c = chordCos, s = chordSin * way, dx = r, dy = 0.0;
		raster.moveTo(x + r, y);
		for (_ in 1...n) {
			var t = dx * c - dy * s;
			dy = dx * s + dy * c;
			dx = t;
			raster.lineTo(x + dx, y + dy);
		}
		raster.close();
	}

	var chords = 0;
	var chordCos = 1.0;
	var chordSin = 0.0;

	public function fillRect(x:Float, y:Float, w:Float, h:Float, paint:Paint) {
		scratch.clear();
		scratch.rect(x, y, w, h);
		fill(scratch, paint);
	}

	// the rectangle made transparent (through the transform and the clip)
	public function clearRect(x:Float, y:Float, w:Float, h:Float) {
		// (whole pixels, no mask: zeros written, a chart's canvas cleared each frame)
		if (state.mask == null && pixelRect(x, y, x + w, y + h)) {
			var n = (box[2] - box[0]) * 4;
			if (n <= 0 || box[3] <= box[1]) return;
			if (activeLayer != null) activeLayer.expandDirty(box[0], box[1], box[2], box[3]);
			if (n == width * 4) target.fill(box[1] * n, (box[3] - box[1]) * n, 0) else for (y in box[1]...box[3]) target.fill((y * width + box[0]) * 4, n, 0);
			return;
		}
		scratch.clear();
		scratch.rect(x, y, w, h);
		raster.reset();
		scratch.flatten(raster, state.matrix, tolerance);
		erase.blend = Blend.destinationOut;
		draw(erase, false);
	}

	final erase = new Paint(0xFF000000);

	// everything transparent, the clip and transform aside
	public function clear(color:Color = 0) {
		var p = premultiplied(color);
		for (i in 0...width * height)
			target.setInt32(i * 4, p);
		if (activeLayer != null) activeLayer.expandDirty(0, 0, width, height);
	}

	// a bitmap's region (sx, sy, sw, sh) drawn into the rectangle (dx, dy,
	// dw, dh), through the transform; smooth: bilinear, else the nearest
	// pixel; paint's alpha and blend apply (its colour does not)
	public function drawImage(img:Bitmap, sx:Float, sy:Float, sw:Float, sh:Float, dx:Float, dy:Float, dw:Float, dh:Float, paint:Paint, smooth = true) {
		if (sw == 0 || sh == 0 || dw == 0 || dh == 0) return;
		// (a source rectangle past the image: cut, the destination with it, as Canvas 2D's)
		if (sw < 0) {
			sx += sw;
			sw = -sw;
		}
		if (sh < 0) {
			sy += sh;
			sh = -sh;
		}
		if (dw < 0) {
			dx += dw;
			dw = -dw;
		}
		if (dh < 0) {
			dy += dh;
			dh = -dh;
		}
		var kx = dw / sw, ky = dh / sh;
		if (sx < 0) {
			dx -= sx * kx;
			dw += sx * kx;
			sw += sx;
			sx = 0;
		}
		if (sy < 0) {
			dy -= sy * ky;
			dh += sy * ky;
			sh += sy;
			sy = 0;
		}
		if (sx + sw > img.width) {
			dw -= (sx + sw - img.width) * kx;
			sw = img.width - sx;
		}
		if (sy + sh > img.height) {
			dh -= (sy + sh - img.height) * ky;
			sh = img.height - sy;
		}
		if (sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return;
		var pat = image;
		if (pat == null) image = pat = new Pattern(img, false, false);
		pat.bitmap = img;
		pat.smooth = smooth;
		pat.clamp = true;
		pat.sx0 = sx;
		pat.sy0 = sy;
		pat.sx1 = sx + sw;
		pat.sy1 = sy + sh;
		pat.matrix.set(kx, 0, 0, ky, dx - sx * kx, dy - sy * ky);
		var saved = paint.shader;
		paint.shader = pat;
		scratch.clear();
		scratch.rect(dx, dy, dw, dh);
		raster.reset();
		scratch.flatten(raster, state.matrix, tolerance);
		draw(paint, false);
		paint.shader = saved;
	}

	// the coverage in the rasterizer painted with paint
	function draw(paint:Paint, evenOdd:Bool) {
		var s = state, blend = paint.blend;
		var unbounded = blend != null && blend.unbounded;
		var alpha = paint.alpha;
		if (!(alpha > 0) && !unbounded) {
			raster.discard();
			return;
		}
		if (alpha > 1) alpha = 1;
		var shader = paint.shader;
		if (shader != null) {
			if (!s.matrix.invertInto(inverse) || !shader.begin(inverse)) {
				if (!unbounded) {
					raster.discard();
					return;
				}
				shader = null;
				alpha = 0;
			}
		}
		var c = paint.color, ca = ((c >>> 24) & 255) / 255;
		var sr = ((c >> 16) & 255) / 255 * ca, sg = ((c >> 8) & 255) / 255 * ca, sb = (c & 255) / 255 * ca, sa = ca;
		var cx0 = s.clipX0, cx1 = s.clipX1, cy0 = s.clipY0, cy1 = s.clipY1;
		var mask = s.mask;
		var ry0 = raster.y0, ry1 = raster.y1, rx0 = raster.x0, rx1 = raster.x1, empty = raster.isEmpty();
		var ya = unbounded ? cy0 : (ry0 > cy0 ? ry0 : cy0), yb = unbounded ? cy1 : (ry1 < cy1 ? ry1 : cy1);
		var xa = unbounded ? cx0 : (rx0 > cx0 ? rx0 : cx0), xb = unbounded ? cx1 : (rx1 < cx1 ? rx1 : cx1);
		if (xb <= xa || yb <= ya) {
			raster.discard();
			return;
		}
		if (activeLayer != null) activeLayer.expandDirty(xa, ya, xb, yb);
		for (y in ya...yb) {
			var inRaster = !empty && y >= ry0 && y < ry1;
			// (the row's own span of coverage within the clip's columns; the whole clip's when unbounded, 0 past the span)
			var ka = xa, kb = xb;
			if (inRaster) {
				raster.row(y, cov, evenOdd);
				ka = raster.spanStart;
				kb = raster.spanEnd;
				if (ka < xa) ka = xa;
				if (kb > xb) kb = xb;
				if (ka > xb) ka = xb;
				if (kb < ka) kb = ka;
			}
			if (unbounded) {
				if (!inRaster) cov.fill(xa, xb - xa, 0) else {
					if (ka > xa) cov.fill(xa, ka - xa, 0);
					if (kb < xb) cov.fill(kb, xb - kb, 0);
				}
				ka = xa;
				kb = xb;
			} else if (!inRaster || kb <= ka) continue;
			var row = y * width;
			// (a colour over: integers, a run of whole coverage of an opaque one stored as it is)
			if (shader == null && blend == null) {
				solidRow(row, ka, kb, mask, alpha, c);
				continue;
			}
			if (shader != null) shader.shade(ka, y, kb - ka, span);
			for (x in ka...kb) {
				var k = cov.get(x);
				var m = mask == null ? 255 : mask.get(row + x);
				if (!unbounded && (k == 0 || m == 0)) continue;
				var o = (row + x) * 4;
				var f = unbounded ? k / 255 * alpha : k * m / 65025 * alpha;
				if (shader != null) {
					var so = (x - ka) * 4;
					src.r = span[so] * f;
					src.g = span[so + 1] * f;
					src.b = span[so + 2] * f;
					src.a = span[so + 3] * f;
				} else {
					src.r = sr * f;
					src.g = sg * f;
					src.b = sb * f;
					src.a = sa * f;
				}
				if (blend == null) {
					if (src.a <= 0) continue;
					var inv = 1 - src.a;
					target.set(o, ch(src.r + target.get(o) / 255 * inv));
					target.set(o + 1, ch(src.g + target.get(o + 1) / 255 * inv));
					target.set(o + 2, ch(src.b + target.get(o + 2) / 255 * inv));
					target.set(o + 3, ch(src.a + target.get(o + 3) / 255 * inv));
					continue;
				}
				var d0 = target.get(o) / 255, d1 = target.get(o + 1) / 255, d2 = target.get(o + 2) / 255, d3 = target.get(o + 3) / 255;
				dst.r = d0;
				dst.g = d1;
				dst.b = d2;
				dst.a = d3;
				blend.blend(src, dst);
				if (unbounded && m < 255) {
					var t = m / 255;
					dst.r = d0 + (dst.r - d0) * t;
					dst.g = d1 + (dst.g - d1) * t;
					dst.b = d2 + (dst.b - d2) * t;
					dst.a = d3 + (dst.a - d3) * t;
				}
				var a = clamp01(dst.a);
				target.set(o, ch(Math.min(dst.r, a)));
				target.set(o + 1, ch(Math.min(dst.g, a)));
				target.set(o + 2, ch(Math.min(dst.b, a)));
				target.set(o + 3, ch(a));
			}
		}
		raster.discard();
	}

	// a colour (0xAARRGGBB) source-over across a row's coverage within
	// columns xa to xb, by the rasterizer's runs: in integers, premultiplied
	// by its coverage (and the clip's, and alpha) in 0 to 255, d = s + d
	// (255 - sa) / 255; where all of it covers and it is opaque, its pixel
	// stored as it is. Four pixels at a time in 16-bit lanes (each
	// channel's own, the same arithmetic), the rest two channels a multiply
	// (red and blue, green and alpha), the source made again only when the
	// coverage changes.
	function solidRow(row:Int, xa:Int, xb:Int, mask:Null<Bytes>, alpha:Float, c:Int) {
		var a = Std.int(((c >>> 24) & 255) * alpha + 0.5);
		if (a <= 0) return;
		var r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
		var whole = a == 255 ? (r | (g << 8) | (b << 16) | (255 << 24)) : 0;
		var t = target, rs = raster.runs;
		// (the source at coverage last: red and blue, green and alpha, and 255 less its alpha)
		var last = -1, sRB = 0, sGA = 0, inv = 255;
		inline function source(k:Int) {
			if (k != last) {
				last = k;
				// (the source's alpha with its coverage, its colour premultiplied by it)
				var sa = div255(a * k);
				sRB = div255x2((r | (b << 16)) * sa);
				sGA = div255(g * sa) | (sa << 16);
				inv = 255 - sa;
			}
		}
		inline function over(o:Int) {
			var d = t.getInt32(o);
			t.setInt32(o, (sRB + div255x2((d & 0xFF00FF) * inv)) | ((sGA + div255x2(((d >>> 8) & 0xFF00FF) * inv)) << 8));
		}
		// (the colour in each pixel's lanes, alpha 255; div255 of each lane, 0 to 65025)
		var color = U16x8.make(r, g, b, 255, r, g, b, 255), alphaV = U16x8.splat(a), c128 = U16x8.splat(128), c255 = U16x8.splat(255);
		var wholeV = I32x4.splat(whole);
		inline function div(v:U16x8):U16x8 {
			var u = v + c128;
			return (u + (u >> 8)) >> 8;
		}
		for (i in 0...raster.runCount) {
			var x0 = rs[i * 3], x1 = rs[i * 3 + 1], rk = rs[i * 3 + 2];
			if (x0 < xa) x0 = xa;
			if (x1 > xb) x1 = xb;
			if (x1 <= x0) continue;
			if (rk >= 0 && mask == null) {
				// (one coverage throughout)
				if (rk == 255 && a == 255) {
					var x = x0;
					while (x + 4 <= x1) {
						wholeV.store(t, (row + x) * 4);
						x += 4;
					}
					for (x in x...x1)
						t.setInt32((row + x) * 4, whole);
					continue;
				}
				source(rk);
				if (inv == 255) continue;
				var sa = U16x8.splat(255 - inv);
				var sV = div(color * sa), invV = U16x8.splat(inv);
				var x = x0;
				while (x + 4 <= x1) {
					var o = (row + x) * 4;
					var d = U8x16.load(t, o);
					var lo = sV + div(U16x8.extendLow(d) * invV), hi = sV + div(U16x8.extendHigh(d) * invV);
					U8x16.narrow(lo.asI16x8(), hi.asI16x8()).store(t, o);
					x += 4;
				}
				for (x in x...x1)
					over((row + x) * 4);
				continue;
			}
			// (four at a time: none covered left as they are, all of an opaque one stored)
			var x = x0;
			while (x + 4 <= x1) {
				var o = (row + x) * 4;
				var k4 = cov.getInt32(x);
				if (mask != null) {
					var m4 = mask.getInt32(row + x);
					if (m4 != -1) {
						var km = div(U16x8.extendLow(U8x16.load32(cov, x)) * U16x8.extendLow(U8x16.load32(mask, row + x)));
						k4 = U8x16.narrow(km.asI16x8(), km.asI16x8()).asI32x4().get(0);
					}
				}
				if (k4 == 0) {
					x += 4;
					continue;
				}
				if (k4 == -1 && a == 255) {
					wholeV.store(t, o);
					x += 4;
					continue;
				}
				var k = U8x16.splat(0).asI32x4().with(0, k4).asU8x16();
				var kk = k.shuffle(k, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3);
				var sl = div(alphaV * U16x8.extendLow(kk)), sh = div(alphaV * U16x8.extendHigh(kk));
				var d = U8x16.load(t, o);
				var lo = div(color * sl) + div(U16x8.extendLow(d) * (c255 - sl));
				var hi = div(color * sh) + div(U16x8.extendHigh(d) * (c255 - sh));
				U8x16.narrow(lo.asI16x8(), hi.asI16x8()).store(t, o);
				x += 4;
			}
			for (x in x...x1) {
				var k = cov.get(x);
				if (k == 0) continue;
				if (mask != null) {
					var m = mask.get(row + x);
					if (m == 0) continue;
					if (m < 255) k = div255(k * m);
				}
				var o = (row + x) * 4;
				if (k == 255 && a == 255) {
					t.setInt32(o, whole);
					continue;
				}
				source(k);
				if (inv == 255) continue;
				over(o);
			}
		}
	}

	// div255 in two 16-bit lanes at once (each 0 to 65025)
	static inline function div255x2(v:Int):Int {
		var t = v + 0x800080;
		return ((t + ((t >>> 8) & 0xFF00FF)) >>> 8) & 0xFF00FF;
	}

	// a layer's pixels onto those under it, with its alpha, blend and mask,
	// within the clip it was made in
	function compositeLayer(l:State, x0:Int, y0:Int, x1:Int, y1:Int) {
		var s = state, blend = l.layerBlend, unbounded = blend != null && blend.unbounded;
		var alpha = l.layerAlpha;
		if (alpha > 1) alpha = 1;
		if (!(alpha > 0)) alpha = 0;
		var mask = s.mask, lm = l.layerMask, px = l.pixels;
		if (activeLayer != null) activeLayer.expandDirty(x0, y0, x1, y1);
		if (blend == null && lm == null) {
			var ai = Std.int(alpha * 255 + 0.5);
			if (ai <= 0) return;
			for (y in y0...y1) {
				var row = y * width;
				for (x in x0...x1) {
					var i = row + x, o = i * 4;
					var la = px.get(o + 3);
					if (la == 0) continue;
					var f = mask == null ? ai : div255(ai * mask.get(i));
					if (f == 0) continue;
					var sr = f == 255 ? px.get(o) : div255(px.get(o) * f);
					var sg = f == 255 ? px.get(o + 1) : div255(px.get(o + 1) * f);
					var sb = f == 255 ? px.get(o + 2) : div255(px.get(o + 2) * f);
					var sa = f == 255 ? la : div255(la * f);
					if (sa == 255) {
						target.set(o, sr);
						target.set(o + 1, sg);
						target.set(o + 2, sb);
						target.set(o + 3, 255);
					} else {
						var inv = 255 - sa;
						target.set(o, sr + div255(target.get(o) * inv));
						target.set(o + 1, sg + div255(target.get(o + 1) * inv));
						target.set(o + 2, sb + div255(target.get(o + 2) * inv));
						target.set(o + 3, sa + div255(target.get(o + 3) * inv));
					}
				}
			}
			return;
		}
		for (y in y0...y1) {
			var row = y * width;
			for (x in x0...x1) {
				var i = row + x, o = i * 4;
				var m = mask == null ? 255 : mask.get(i);
				if (m == 0) continue;
				var f = alpha * (lm == null ? 1 : lm.coverage.get(i) / 255);
				var la = px.get(o + 3);
				if (!unbounded && (la == 0 || f == 0)) continue;
				if (!unbounded) f *= m / 255;
				src.r = px.get(o) / 255 * f;
				src.g = px.get(o + 1) / 255 * f;
				src.b = px.get(o + 2) / 255 * f;
				src.a = la / 255 * f;
				if (blend == null) {
					var inv = 1 - src.a;
					target.set(o, ch(src.r + target.get(o) / 255 * inv));
					target.set(o + 1, ch(src.g + target.get(o + 1) / 255 * inv));
					target.set(o + 2, ch(src.b + target.get(o + 2) / 255 * inv));
					target.set(o + 3, ch(src.a + target.get(o + 3) / 255 * inv));
					continue;
				}
				var d0 = target.get(o) / 255, d1 = target.get(o + 1) / 255, d2 = target.get(o + 2) / 255, d3 = target.get(o + 3) / 255;
				dst.r = d0;
				dst.g = d1;
				dst.b = d2;
				dst.a = d3;
				blend.blend(src, dst);
				if (unbounded && m < 255) {
					var t = m / 255;
					dst.r = d0 + (dst.r - d0) * t;
					dst.g = d1 + (dst.g - d1) * t;
					dst.b = d2 + (dst.b - d2) * t;
					dst.a = d3 + (dst.a - d3) * t;
				}
				var a = clamp01(dst.a);
				target.set(o, ch(Math.min(dst.r, a)));
				target.set(o + 1, ch(Math.min(dst.g, a)));
				target.set(o + 2, ch(Math.min(dst.b, a)));
				target.set(o + 3, ch(a));
			}
		}
	}

	// the pixels as straight RGBA (a region: getImageData's)
	public function readPixels(out:Bytes, x:Int, y:Int, w:Int, h:Int)
		bitmap.readStraight(out, x, y, w, h);

	// straight RGBA written in, as they are (putImageData's: no blending, no clip)
	public function writePixels(rgba:Bytes, x:Int, y:Int, w:Int, h:Int, srcStride = -1)
		bitmap.writeStraight(rgba, x, y, w, h, srcStride);

	// its own bitmap (drawn into still)
	public function snapshot():Bitmap
		return bitmap;

	public function offscreen(width:Int, height:Int):Painter
		return new Canvas(width, height);

	// PNG (helder.web.image's encoder)
	public function toPng():Bytes
		return helder.web.image.png.PngEncoder.encode(bitmap.straight(), width, height);

	// JPEG at quality 1 to 100 (helder.web.image's baseline encoder), over background (0xRRGGBB)
	public function toJpeg(quality = 92, background = 0x000000):Bytes {
		var rgba = bitmap.straight();
		return helder.web.image.jpeg.JpegEncoder.encode(rgba, width, height, quality, background);
	}

	static inline function ch(v:Float):Int
		return v <= 0 ? 0 : v >= 1 ? 255 : Std.int(v * 255 + 0.5);

	static inline function clamp01(v:Float):Float
		return v < 0 ? 0 : v > 1 ? 1 : v;

	static inline function div255(v:Int):Int
		return (v + 128 + ((v + 128) >> 8)) >> 8;

	// 0xAARRGGBB as premultiplied RGBA8's bytes in memory order (an Int32, little-endian)
	static function premultiplied(c:Int):Int {
		var a = (c >>> 24) & 255;
		var r = div255(((c >> 16) & 255) * a), g = div255(((c >> 8) & 255) * a), b = div255((c & 255) * a);
		return r | (g << 8) | (b << 16) | (a << 24);
	}
}

// A save's transform and clip (its mask, shared with the save's parent
// until it clips, then its own: one buffer per depth, kept), a layer's
// pixels and how they composite
@:allow(helder.engine.canvas.Canvas)
private final class State {
	public final matrix = new Matrix();
	public var mask:Null<Bytes> = null;
	var own:Null<Bytes> = null;
	var owned = false;
	public var clipX0 = 0;
	public var clipY0 = 0;
	public var clipX1 = 0;
	public var clipY1 = 0;

	public var layer = false;
	public var layerAlpha = 1.0;
	public var layerBlend:Null<Blender> = null;
	public var layerMask:Null<Mask> = null;
	public var layerFilter:Null<Filter> = null;
	public var pixels:Null<Bytes> = null;
	public var under:Null<Bytes> = null;
	public var prevLayer:Null<State> = null;
	public var dirtyX0 = 0;
	public var dirtyY0 = 0;
	public var dirtyX1 = 0;
	public var dirtyY1 = 0;
	public var prevDirtyX0 = 0;
	public var prevDirtyY0 = 0;
	public var prevDirtyX1 = 0;
	public var prevDirtyY1 = 0;

	public inline function expandDirty(x0:Int, y0:Int, x1:Int, y1:Int) {
		if (x0 < dirtyX0) dirtyX0 = x0;
		if (y0 < dirtyY0) dirtyY0 = y0;
		if (x1 > dirtyX1) dirtyX1 = x1;
		if (y1 > dirtyY1) dirtyY1 = y1;
	}

	public function new() {}

	public function reset(w:Int, h:Int) {
		matrix.identity();
		mask = null;
		owned = false;
		clipX0 = clipY0 = 0;
		clipX1 = w;
		clipY1 = h;
	}

	public function inherit(p:State) {
		matrix.copyFrom(p.matrix);
		mask = p.mask;
		owned = false;
		clipX0 = p.clipX0;
		clipY0 = p.clipY0;
		clipX1 = p.clipX1;
		clipY1 = p.clipY1;
		layer = false;
	}

	// this depth's mask to narrow: the parent's copied (or all in) the first time
	public function ownMask(depth:Int, w:Int, h:Int):Bytes {
		if (owned) return mask;
		if (own == null) own = Bytes.alloc(w * h);
		if (mask == null) own.fill(0, w * h, 255) else own.blit(0, mask, 0, w * h);
		mask = own;
		owned = true;
		return own;
	}
}
