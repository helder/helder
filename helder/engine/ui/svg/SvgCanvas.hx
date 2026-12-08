package helder.engine.ui.svg;

import helder.engine.canvas.Matrix;
import helder.engine.canvas.Painter;
import helder.engine.canvas.SvgPath;
import helder.engine.ui.svg.Svg;

// A drawing's groups and shapes on any of helder.engine.canvas's painters (the
// CPU's, a PDF's paths, the GPU's), under the painter's transform when
// drawn: strokes as outlines, gradients, clips, a group's or a shape's
// opacity as a layer
class SvgCanvas {
	final canvas:Painter;
	final base:Matrix;
	final tmp = new Matrix();
	final current:Int;
	final path = new helder.engine.canvas.Path();
	final paint = new helder.engine.canvas.Paint();
	final line = new helder.engine.canvas.Stroke();
	// (active conservative axis-aligned clip bounds in device pixels for culling off-clip shapes)
	var clipX0 = Math.NEGATIVE_INFINITY;
	var clipY0 = Math.NEGATIVE_INFINITY;
	var clipX1 = Math.POSITIVE_INFINITY;
	var clipY1 = Math.POSITIVE_INFINITY;
	var hasClip = false;

	public function new(canvas:Painter, current:Int) {
		this.canvas = canvas;
		base = canvas.matrix.clone();
		this.current = current;
		if (Std.isOfType(canvas, helder.engine.canvas.Canvas)) {
			clipX0 = 0;
			clipY0 = 0;
			clipX1 = canvas.width;
			clipY1 = canvas.height;
			hasClip = true;
		}
	}

	// (m in the painter's units, under its transform)
	inline function set(m:Matrix) {
		tmp.copyFrom(base);
		tmp.multiply(m);
		canvas.setTransform(tmp.a, tmp.b, tmp.c, tmp.d, tmp.e, tmp.f);
	}

	// a stroke's style: its width, cap and join (0 butt or miter, 1 round, 2 square or bevel), dashes
	public static function strokeStyle(out:helder.engine.canvas.Stroke, width:Float, cap:Int, join:Int, miterLimit:Float, dashes:Null<Array<Float>>, dashOffset:Float) {
		out.width = width;
		out.cap = cap == 1 ? helder.engine.canvas.Stroke.Cap.round : cap == 2 ? helder.engine.canvas.Stroke.Cap.square : helder.engine.canvas.Stroke.Cap.butt;
		out.join = join == 1 ? helder.engine.canvas.Stroke.Join.round : join == 2 ? helder.engine.canvas.Stroke.Join.bevel : helder.engine.canvas.Stroke.Join.miter;
		out.miterLimit = miterLimit;
		out.dash = dashes == null ? null : new helder.engine.canvas.Stroke.Dash(dashes, dashOffset);
	}

	public function group(g:SvgGroup, m:Matrix) {
		if (g.opacity <= 0 || g.children.length == 0) return;
		var mm = g.matrix.isIdentity() ? m : m.clone().multiply(g.matrix);
		var needsSave = g.clip != null || g.opacity < 1;
		// Collapse single-child opacity group when the child only fills or only strokes (avoids full-canvas saveLayer)
		if (g.opacity < 1 && g.clip == null && g.children.length == 1 && !Std.isOfType(g.children[0], SvgGroup)) {
			var child:SvgShape = cast g.children[0];
			var st = child.style;
			var hasFill = st.fill != None;
			var hasStroke = st.strokeWidth > 0 && st.stroke != None;
			if (hasFill != hasStroke) {
				shape(child, mm, g.opacity);
				return;
			}
		}
		if (needsSave) canvas.save();
		var prevX0 = clipX0, prevY0 = clipY0, prevX1 = clipX1, prevY1 = clipY1, prevClip = hasClip;
		if (g.clip != null) {
			// (the clip's shapes in one path, by the first one's rule)
			var clip = new helder.engine.canvas.Path(), one = new helder.engine.canvas.Path();
			for (c in g.clip)
				clip.addPath(SvgPath.into(c.path, one), c.matrix.isIdentity() ? mm : mm.clone().multiply(c.matrix));
			canvas.setTransform(base.a, base.b, base.c, base.d, base.e, base.f);
			canvas.clip(clip, g.clip[0].evenOdd);
			// (narrow conservative device-space clip bounds for single-rect clipPaths)
			if (g.clip.length == 1) {
				var cp = g.clip[0].path;
				var cm = g.clip[0].matrix.isIdentity() ? mm : mm.clone().multiply(g.clip[0].matrix);
				tmp.copyFrom(base);
				tmp.multiply(cm);
				if (tmp.b == 0 && tmp.c == 0 && cp.length == 13 && cp[0] == 0 && cp[3] == 1 && cp[6] == 1 && cp[9] == 1 && cp[12] == 3) {
					var rx0 = Math.min(Math.min(cp[1], cp[4]), Math.min(cp[7], cp[10]));
					var rx1 = Math.max(Math.max(cp[1], cp[4]), Math.max(cp[7], cp[10]));
					var ry0 = Math.min(Math.min(cp[2], cp[5]), Math.min(cp[8], cp[11]));
					var ry1 = Math.max(Math.max(cp[2], cp[5]), Math.max(cp[8], cp[11]));
					var dx0 = rx0 * tmp.a + tmp.e, dx1 = rx1 * tmp.a + tmp.e;
					var dy0 = ry0 * tmp.d + tmp.f, dy1 = ry1 * tmp.d + tmp.f;
					if (dx0 > dx1) { var t = dx0; dx0 = dx1; dx1 = t; }
					if (dy0 > dy1) { var t = dy0; dy0 = dy1; dy1 = t; }
					if (dx0 > clipX0) clipX0 = dx0;
					if (dy0 > clipY0) clipY0 = dy0;
					if (dx1 < clipX1) clipX1 = dx1;
					if (dy1 < clipY1) clipY1 = dy1;
					hasClip = true;
				}
			}
		}
		if (!hasClip || (clipX0 < clipX1 && clipY0 < clipY1)) {
			if (g.opacity < 1) canvas.saveLayer(g.opacity);
			for (c in g.children) {
				if (Std.isOfType(c, SvgGroup)) group(cast c, mm) else shape(cast c, mm, 1.0);
			}
			if (g.opacity < 1) canvas.restore();
		}
		clipX0 = prevX0;
		clipY0 = prevY0;
		clipX1 = prevX1;
		clipY1 = prevY1;
		hasClip = prevClip;
		if (needsSave) canvas.restore();
	}

	function shape(s:SvgShape, m:Matrix, groupAlpha:Float) {
		var op = s.opacity * groupAlpha;
		if (op <= 0) return;
		var st = s.style;
		var fill = st.fill, stroke = st.strokeWidth > 0 ? st.stroke : None;
		if (fill == None && stroke == None) return;
		var mm = s.matrix.isIdentity() ? m : m.clone().multiply(s.matrix);
		tmp.copyFrom(base);
		tmp.multiply(mm);
		if (hasClip && culled(s.path, tmp, stroke != None ? st.strokeWidth : 0.0, st.miterLimit)) return;
		// (both, at an opacity: composited as one)
		var own = op < 1 && fill != None && stroke != None;
		var alpha = own ? 1.0 : op;
		if (own) canvas.saveLayer(op);
		canvas.setTransform(tmp.a, tmp.b, tmp.c, tmp.d, tmp.e, tmp.f);
		var sp = s.path;
		// (axis-aligned line segments stroke with butt/square cap and no dashes: fill exact rects directly)
		var axisLine = stroke != None && st.dashes == null && st.cap != 1 && isAxisLines(sp);
		if (fill != None) {
			SvgPath.into(sp, path);
			if (paintWith(fill, st.fillOpacity * alpha, sp)) canvas.fill(path, paint, st.evenOdd);
		}
		if (stroke != None && paintWith(stroke, st.strokeOpacity * alpha, sp)) {
			if (axisLine) {
				var hw = st.strokeWidth * 0.5, ext = st.cap == 2 ? hw : 0.0;
				path.clear();
				var i = 0, n = sp.length, any = false;
				while (i < n) {
					var x1 = sp[i + 1], y1 = sp[i + 2], x2 = sp[i + 4], y2 = sp[i + 5];
					if (x1 != x2 || y1 != y2 || ext > 0) {
						any = true;
						if (x1 == x2) {
							var ry0 = (y1 < y2 ? y1 : y2) - ext, ry1 = (y1 > y2 ? y1 : y2) + ext;
							path.rect(x1 - hw, ry0, st.strokeWidth, ry1 - ry0);
						} else {
							var rx0 = (x1 < x2 ? x1 : x2) - ext, rx1 = (x1 > x2 ? x1 : x2) + ext;
							path.rect(rx0, y1 - hw, rx1 - rx0, st.strokeWidth);
						}
					}
					i += 6;
				}
				if (any) canvas.fill(path, paint, false);
			} else {
				if (fill == None) SvgPath.into(sp, path);
				SvgCanvas.strokeStyle(line, st.strokeWidth, st.cap, st.join, st.miterLimit, st.dashes, st.dashOffset);
				canvas.stroke(path, line, paint);
			}
		}
		if (own) canvas.restore();
	}

	static function isAxisLines(sp:Array<Float>):Bool {
		var n = sp.length;
		if (n < 6 || n % 6 != 0) return false;
		var i = 0;
		while (i < n) {
			if (sp[i] != 0 || sp[i + 3] != 1) return false;
			if (sp[i + 1] != sp[i + 4] && sp[i + 2] != sp[i + 5]) return false;
			i += 6;
		}
		return true;
	}

	// (conservative transformed convex-hull bbox test against active device clip box)
	function culled(p:Array<Float>, m:Matrix, strokeW:Float, miter:Float):Bool {
		var n = p.length;
		if (n == 0) return true;
		var x0 = Math.POSITIVE_INFINITY, y0 = Math.POSITIVE_INFINITY;
		var x1 = Math.NEGATIVE_INFINITY, y1 = Math.NEGATIVE_INFINITY;
		var a = m.a, b = m.b, c = m.c, d = m.d, e = m.e, f = m.f;
		var i = 0;
		inline function pt(px:Float, py:Float) {
			var tx = a * px + c * py + e;
			var ty = b * px + d * py + f;
			if (tx < x0) x0 = tx;
			if (tx > x1) x1 = tx;
			if (ty < y0) y0 = ty;
			if (ty > y1) y1 = ty;
		}
		while (i < n) {
			switch Std.int(p[i]) {
				case 0 | 1:
					pt(p[i + 1], p[i + 2]);
					i += 3;
				case 2:
					pt(p[i + 1], p[i + 2]);
					pt(p[i + 3], p[i + 4]);
					pt(p[i + 5], p[i + 6]);
					i += 7;
				case _:
					i++;
			}
		}
		var pad = 1.0;
		if (strokeW > 0) {
			var sx = Math.abs(a) + Math.abs(c), sy = Math.abs(b) + Math.abs(d);
			var s = sx > sy ? sx : sy;
			var ml = miter > 1 ? miter : 1.0;
			pad += strokeW * s * ml;
		}
		return x1 + pad < clipX0 || x0 - pad > clipX1 || y1 + pad < clipY0 || y0 - pad > clipY1;
	}

	// the paint set to p at opacity (false: it draws nothing)
	function paintWith(p:SvgPaint, opacity:Float, shapePath:Array<Float>):Bool {
		paint.alpha = opacity;
		paint.shader = null;
		switch p {
			case None:
				return false;
			case Rgba(c):
				paint.color = c;
			case Current:
				paint.color = current;
			case Gradient(g):
				var gr:helder.engine.canvas.Gradient;
				if (g.linear) gr = new helder.engine.canvas.Gradient.LinearGradient(g.x1, g.y1, g.x2, g.y2) else {
					// (a focus outside the circle: moved onto it, just inside)
					var fx = g.fx, fy = g.fy, ex = fx - g.cx, ey = fy - g.cy, el = Math.sqrt(ex * ex + ey * ey);
					if (el > g.r * 0.999) {
						fx = g.cx + ex / el * g.r * 0.999;
						fy = g.cy + ey / el * g.r * 0.999;
					}
					gr = new helder.engine.canvas.Gradient.RadialGradient(fx, fy, 0, g.cx, g.cy, g.r);
				}
				for (k in 0...g.offsets.length)
					gr.addStop(g.offsets[k], g.colors[k]);
				gr.spread = g.spread;
				// (the gradient's space: the user units' (or the box's), then its transform)
				var gm = new Matrix();
				if (g.boundingBox) {
					var b = bounds(shapePath);
					if (b[2] <= b[0] || b[3] <= b[1]) return false;
					gm = new Matrix(b[2] - b[0], 0, 0, b[3] - b[1], b[0], b[1]);
				}
				gm.multiply(g.matrix);
				gr.matrix.copyFrom(gm);
				paint.color = 0xFF000000;
				paint.shader = gr;
		}
		return true;
	}

	// a path's bounds in its units: x0, y0, x1, y1 (curves sampled)
	static function bounds(p:Array<Float>):Array<Float> {
		var x0 = Math.POSITIVE_INFINITY, y0 = Math.POSITIVE_INFINITY, x1 = Math.NEGATIVE_INFINITY, y1 = Math.NEGATIVE_INFINITY;
		var lx = 0.0, ly = 0.0, i = 0;
		inline function add(x:Float, y:Float) {
			if (x < x0) x0 = x;
			if (y < y0) y0 = y;
			if (x > x1) x1 = x;
			if (y > y1) y1 = y;
		}
		while (i < p.length) {
			switch Std.int(p[i]) {
				case 0 | 1:
					lx = p[i + 1];
					ly = p[i + 2];
					add(lx, ly);
					i += 3;
				case 2:
					for (k in 1...33) {
						var t = k / 32, u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
						add(a * lx + b * p[i + 1] + c * p[i + 3] + d * p[i + 5], a * ly + b * p[i + 2] + c * p[i + 4] + d * p[i + 6]);
					}
					lx = p[i + 5];
					ly = p[i + 6];
					i += 7;
				case _:
					i++;
			}
		}
		return [x0, y0, x1, y1];
	}

}
