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

	public function new(canvas:Painter, current:Int) {
		this.canvas = canvas;
		base = canvas.matrix.clone();
		this.current = current;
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
		if (g.clip != null) {
			// (the clip's shapes in one path, by the first one's rule)
			var clip = new helder.engine.canvas.Path(), one = new helder.engine.canvas.Path();
			for (c in g.clip)
				clip.addPath(SvgPath.into(c.path, one), c.matrix.isIdentity() ? mm : mm.clone().multiply(c.matrix));
			canvas.setTransform(base.a, base.b, base.c, base.d, base.e, base.f);
			canvas.clip(clip, g.clip[0].evenOdd);
		}
		if (g.opacity < 1) canvas.saveLayer(g.opacity);
		for (c in g.children) {
			if (Std.isOfType(c, SvgGroup)) group(cast c, mm) else shape(cast c, mm, 1.0);
		}
		if (g.opacity < 1) canvas.restore();
		if (needsSave) canvas.restore();
	}

	function shape(s:SvgShape, m:Matrix, groupAlpha:Float) {
		var op = s.opacity * groupAlpha;
		if (op <= 0) return;
		var st = s.style;
		var fill = st.fill, stroke = st.strokeWidth > 0 ? st.stroke : None;
		if (fill == None && stroke == None) return;
		var mm = s.matrix.isIdentity() ? m : m.clone().multiply(s.matrix);
		// (both, at an opacity: composited as one)
		var own = op < 1 && fill != None && stroke != None;
		var alpha = own ? 1.0 : op;
		if (own) canvas.saveLayer(op);
		set(mm);
		SvgPath.into(s.path, path);
		if (fill != None && paintWith(fill, st.fillOpacity * alpha, s.path)) canvas.fill(path, paint, st.evenOdd);
		if (stroke != None && paintWith(stroke, st.strokeOpacity * alpha, s.path)) {
			SvgCanvas.strokeStyle(line, st.strokeWidth, st.cap, st.join, st.miterLimit, st.dashes, st.dashOffset);
			canvas.stroke(path, line, paint);
		}
		if (own) canvas.restore();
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
