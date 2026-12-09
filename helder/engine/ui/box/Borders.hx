package helder.engine.ui.box;

import helder.engine.canvas.Filter.Blur;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.css.CssTerm;

// Borders (Backgrounds 3 §4: each side's width, style and colour, the
// corners split on their diagonals, border-radius's curves), outlines
// (UI 4 §3) and box shadows (§7), painted on a Painter. Rectangles are
// snapped to whole pixels first, as browsers paint them.
class Borders {
	// The corner radii of a border box w by h: top-left, top-right,
	// bottom-right, bottom-left, x and y each; scaled down where they
	// would overlap (§5.5). Null: square corners.
	public static function radii(s:BoxStyle, w:Float, h:Float):Null<Array<Float>> {
		var t = s.radii;
		if (t == null) return null;
		var r = [for (k in 0...8) Transforms.length(t[k], k & 1 == 0 ? w : h)];
		var any = false;
		for (v in r) if (v > 0) any = true;
		if (!any) return null;
		var f = 1.0;
		inline function fit(sum:Float, side:Float)
			if (sum > side && sum > 0) f = Math.min(f, side / sum);
		fit(r[0] + r[2], w);
		fit(r[6] + r[4], w);
		fit(r[1] + r[7], h);
		fit(r[3] + r[5], h);
		return f < 1 ? [for (v in r) v * f] : r;
	}

	static final CORNERS = "top-left top-right bottom-right bottom-left".split(" ");

	// (radii shrunk by insets: top, right, bottom, left)
	public static function inset(r:Null<Array<Float>>, t:Float, right:Float, b:Float, l:Float):Null<Array<Float>> {
		if (r == null) return null;
		inline function p(v:Float):Float
			return v < 0 ? 0 : v;
		return [p(r[0] - l), p(r[1] - t), p(r[2] - right), p(r[3] - t), p(r[4] - right), p(r[5] - b), p(r[6] - l), p(r[7] - b)];
	}

	public static function rect(path:Path, x:Float, y:Float, w:Float, h:Float, r:Null<Array<Float>>) {
		if (w <= 0 || h <= 0) return;
		if (r == null) path.rect(x, y, w, h) else path.roundRectXY(x, y, w, h, r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7]);
	}

	// Chromium's Color::Dark(), what inset, outset, groove and ridge shade with
	public static function dark(c:Int):Int {
		var a = c >>> 24, r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
		if (r == 0 && g == 0 && b == 0) return (a << 24) | 0x545454;
		var v = Math.max(r, Math.max(g, b)) / 255;
		var m = Math.max(0, (v - 0.33) / v);
		inline function ch(x:Int):Int
			return Std.int(x / 255 * m * 255.99);
		return (a << 24) | (ch(r) << 16) | (ch(g) << 8) | ch(b);
	}

	// Chromium's Color::Light()
	public static function light(c:Int):Int {
		var a = c >>> 24, r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
		var v = Math.max(r, Math.max(g, b)) / 255;
		if (v == 0) return (a << 24) | 0x545454;
		var m = Math.max(0, (v + 0.33) / v);
		inline function ch(x:Int):Int
			return Std.int(Math.min(255, x / 255 * m * 255.99));
		return (a << 24) | (ch(r) << 16) | (ch(g) << 8) | ch(b);
	}

	// the shaded half of a groove, ridge, inset or outset in c (Chromium's CalculateBorderStyleColor): darker,
	// unless already as dark as #202020; lighter only where it is that dark (black: #545454), else itself
	public static function shade(c:Int, darker:Bool):Int {
		var dim = luminance(c) <= 0.014443844;
		return darker ? (dim ? c : dark(c)) : (dim ? light(c) : c);
	}

	static function luminance(c:Int):Float {
		inline function ch(x:Int):Float {
			var v = x / 255;
			return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
		}
		return 0.2126 * ch((c >> 16) & 255) + 0.7152 * ch((c >> 8) & 255) + 0.0722 * ch(c & 255);
	}

	// A dashed or dotted line filling x, y, w, h, along it across, else down, from its end back (Chromium's
	// StrokeData): a dash twice as long as the line is thick and a gap as long, three and two times under 3;
	// dots as wide as it, round past 3, with gaps as wide; spaced so it ends as it starts, on one (a thin dotted
	// line's otherwise); too short for two dashes: solid
	public static function dashes(p:Painter, x:Float, y:Float, w:Float, h:Float, across:Bool, dotted:Bool, color:Int, back = false,
			corners = false) {
		if (w <= 0 || h <= 0 || color >>> 24 == 0) return;
		var thick = across ? h : w, long = across ? w : h, path = new Path();
		var dash = dotted ? thick : thick * (thick >= 3 ? 2 : 3), gap = dotted ? thick : thick * (thick >= 3 ? 1 : 2);
		if (!dotted && long <= 2 * dash) {
			path.rect(x, y, w, h);
			p.fill(path, Paint.solid(color));
			return;
		}
		// (thin dotted: square dots; one pixel wide, its dots and gaps alike over its length; two or three, whole
		// dots a dot apart from half a dot in, or (corners: the sides beside it dotted too) from its start to its
		// end, each at its place's whole pixel, as Chromium draws them)
		var at = 0.0, whole = corners && dotted && thick >= 2 && thick <= 3;
		if (dotted && thick < 2) {
			var period = long / Math.max(1, Math.round(long / (2 * thick)));
			dash = gap = period / 2;
		} else if (dotted && thick <= 3 && !whole)
			at = Math.ffloor(thick / 2);
		else
			gap = fit(long, dash, gap);
		var origin = across ? x : y;
		while (at < long - 0.01) {
			var end = Math.min(long, at + dash), from = back ? long - end : at, to = back ? long - at : end;
			if (whole) {
				from = Math.ffloor(origin + from) - origin;
				to = from + dash;
			}
			if (dotted && thick > 3) {
				var r = thick / 2;
				path.arc(across ? x + from + r : x + r, across ? y + r : y + from + r, r, 0, 2 * Math.PI);
				path.close();
			} else if (across) path.rect(x + from, y, to - from, h) else path.rect(x, y + from, w, to - from);
			at += dash + gap;
		}
		p.fill(path, Paint.solid(color));
	}

	// (the gap between dashes dash long that a line long ends on a dash with, the nearest to gap: Chromium's
	// StrokeData::SelectBestDashGap)
	static function fit(long:Float, dash:Float, gap:Float):Float {
		var fewer = Math.ffloor((long + gap) / (dash + gap)), more = fewer + 1;
		var wide = fewer > 1 ? (long - fewer * dash) / (fewer - 1) : Math.POSITIVE_INFINITY, narrow = (long - more * dash) / (more - 1);
		if (narrow <= 0) return fewer > 1 ? wide : long;
		return Math.abs(wide - gap) < Math.abs(narrow - gap) ? wide : narrow;
	}

	static final SIDES = "top right bottom left".split(" ");

	// The device pixels a unit p draws in (a window's painter's, else 1)
	public static function pixels(p:Painter):Float {
		var u = Std.downcast(p, UiPainter);
		return u == null ? 1 : u.pixels;
	}

	// what box edges snap to (at): its device pixels, at least whole points (a thumbnail's, as its layout's)
	public static inline function grid(p:Painter):Float {
		var k = pixels(p);
		return k < 1 ? 1 : k;
	}

	public static inline function at(v:Float, k:Float):Float
		return Math.fround(v * k) / k;

	// The box's borders around (x, y, w, h); left and right left out where an inline box is split.
	public static function paint(p:Painter, s:BoxStyle, x:Float, y:Float, w:Float, h:Float, noLeft = false, noRight = false, noTop = false,
			noBottom = false) {
		var m = s.model(), d = pixels(p), k = d < 1 ? 1 : d;
		// (a width under a device pixel drawn one wide, as CSS snaps a border's width: none lost between pixels)
		inline function wide(v:Float):Float
			return v > 0 && v * d < 1 ? 1 / d : v;
		var t = noTop ? 0 : wide(m.border[0]), r = noRight ? 0 : wide(m.border[1]), b = noBottom ? 0 : wide(m.border[2]),
			l = noLeft ? 0 : wide(m.border[3]);
		if (t + r + b + l == 0) return;
		var widths = [t, r, b, l];
		var styles = [for (k in 0...4) s.borderStyle(k)];
		var colors = [for (k in 0...4) s.borderColor(k)];
		var x0 = at(x, k), y0 = at(y, k), x1 = at(x + w, k), y1 = at(y + h, k);
		draw(p, x0, y0, x1 - x0, y1 - y0, widths, styles, colors, radii(s, x1 - x0, y1 - y0));
	}

	// (ends: a dotted side's dots ending on its corners where the sides beside it are dotted too, a border's, as
	// Chromium's; an outline's spaced as a side alone)
	public static function draw(p:Painter, x:Float, y:Float, w:Float, h:Float, widths:Array<Float>, styles:Array<String>, colors:Array<Int>,
			r:Null<Array<Float>>, ends = true) {
		var t = widths[0], rt = widths[1], b = widths[2], l = widths[3];
		var visible = [for (k in 0...4) widths[k] > 0 && styles[k] != "none" && styles[k] != "hidden" && colors[k] >>> 24 != 0];
		// (one solid colour: a side without a width leaves nothing between the two curves; square, a ring with a
		// side missing is drawn by its sides instead: its edges met there, a PDF's rasteriser drew a hairline)
		var first = visible.indexOf(true), same = first >= 0 && (r != null || visible.indexOf(false) < 0);
		if (same) for (k in 0...4) if (visible[k] ? styles[k] != "solid" || colors[k] != colors[first] : widths[k] > 0) same = false;
		var ring = new Path();
		rect(ring, x, y, w, h, r);
		rect(ring, x + l, y + t, w - l - rt, h - t - b, inset(r, t, rt, b, l));
		if (same) {
			p.fill(ring, Paint.solid(colors[first]), true);
			return;
		}
		// (each side's wedge: from its outer corners to the inner ones)
		var ix0 = x + l, iy0 = y + t, ix1 = x + w - rt, iy1 = y + h - b;
		var wedges = [
			[x, y, x + w, y, ix1, iy0, ix0, iy0],
			[x + w, y, x + w, y + h, ix1, iy1, ix1, iy0],
			[x + w, y + h, x, y + h, ix0, iy1, ix1, iy1],
			[x, y + h, x, y, ix0, iy0, ix0, iy1]
		];
		var clipped = r != null;
		if (clipped) {
			p.save();
			p.clip(ring, true);
		}
		for (k in 0...4) {
			if (!visible[k]) continue;
			var wedge = new Path();
			var q = wedges[k];
			wedge.moveTo(q[0], q[1]);
			wedge.lineTo(q[2], q[3]);
			wedge.lineTo(q[4], q[5]);
			wedge.lineTo(q[6], q[7]);
			wedge.close();
			var c = colors[k], st = styles[k];
			var topLeft = k == 0 || k == 3;
			// (a side drawn before the one beside it: a pixel past their diagonal, inside the border box, the later
			// side's edge over it: the two colours blended there, no seam, as Chromium's)
			inline function alike(j:Int):Bool
				return visible[j] && colors[j] == c && c >>> 24 == 255 && styles[j] == "solid";
			var shaded = st == "inset" || st == "outset" || st == "groove" || st == "ridge" || st == "double" && widths[k] >= 3
				|| st == "solid" && !alike((k + 3) % 4) && !alike((k + 1) % 4);
			if (shaded && (k < 3 && visible[k + 1] || k == 0 && visible[3])) {
				var e = wedges[k].copy(), dx = [1.0, 0, -1, 0][k], dy = [0.0, 1, 0, -1][k];
				if (k == 0 && visible[3]) {
					e[0] -= dx;
					e[1] -= dy;
					e[6] -= dx;
					e[7] -= dy;
				}
				if (k < 3 && visible[k + 1]) {
					e[2] += dx;
					e[3] += dy;
					e[4] += dx;
					e[5] += dy;
				}
				var box = new Path();
				box.rect(x, y, w, h);
				p.save();
				p.clip(box);
				wedge = new Path();
				wedge.moveTo(e[0], e[1]);
				wedge.lineTo(e[2], e[3]);
				wedge.lineTo(e[4], e[5]);
				wedge.lineTo(e[6], e[7]);
				wedge.close();
			} else shaded = false;
			switch st {
				case "solid":
					// (a pixel past each corner's diagonal where the side beside it is solid, as opaque and the same colour,
					// inside the border box: no seam on the diagonal)
					inline function solidLike(j:Int):Bool
						return visible[j] && colors[j] == c && c >>> 24 == 255 && styles[j] == "solid";
					var before = (k + 3) % 4, after = (k + 1) % 4;
					if (!solidLike(before) && !solidLike(after)) p.fill(wedge, Paint.solid(c)) else {
						var e = wedges[k].copy(), dx = [1.0, 0, -1, 0][k], dy = [0.0, 1, 0, -1][k];
						if (solidLike(before)) {
							e[0] -= dx;
							e[1] -= dy;
							e[6] -= dx;
							e[7] -= dy;
						}
						if (solidLike(after)) {
							e[2] += dx;
							e[3] += dy;
							e[4] += dx;
							e[5] += dy;
						}
						var wide = new Path(), box = new Path();
						wide.moveTo(e[0], e[1]);
						wide.lineTo(e[2], e[3]);
						wide.lineTo(e[4], e[5]);
						wide.lineTo(e[6], e[7]);
						wide.close();
						box.rect(x, y, w, h);
						p.save();
						p.clip(box);
						p.fill(wide, Paint.solid(c));
						p.restore();
					}
				case "inset" | "outset":
					p.fill(wedge, Paint.solid(shade(c, (st == "inset") == topLeft)));
				case "double" if (widths[k] >= 3):
					p.save();
					p.clip(wedge);
					var third = [for (v in widths) Math.floor((v + 1) / 3)];
					var outer = new Path();
					rect(outer, x, y, w, h, r);
					rect(outer, x + third[3], y + third[0], w - third[3] - third[1], h - third[0] - third[2], inset(r, third[0], third[1], third[2], third[3]));
					p.fill(outer, Paint.solid(c), true);
					var inner = new Path();
					var ox = [for (k in 0...4) widths[k] - third[k]];
					rect(inner, x + ox[3], y + ox[0], w - ox[3] - ox[1], h - ox[0] - ox[2], inset(r, ox[0], ox[1], ox[2], ox[3]));
					rect(inner, x + l, y + t, w - l - rt, h - t - b, inset(r, t, rt, b, l));
					p.fill(inner, Paint.solid(c), true);
					p.restore();
				case "groove" | "ridge":
					p.save();
					p.clip(wedge);
					var half = [for (v in widths) Math.floor(v / 2)];
					var outerDark = (st == "groove") == topLeft;
					var outer = new Path();
					rect(outer, x, y, w, h, r);
					rect(outer, x + half[3], y + half[0], w - half[3] - half[1], h - half[0] - half[2], inset(r, half[0], half[1], half[2], half[3]));
					p.fill(outer, Paint.solid(shade(c, outerDark)), true);
					var inner = new Path();
					rect(inner, x + half[3], y + half[0], w - half[3] - half[1], h - half[0] - half[2], inset(r, half[0], half[1], half[2], half[3]));
					rect(inner, x + l, y + t, w - l - rt, h - t - b, inset(r, t, rt, b, l));
					p.fill(inner, Paint.solid(shade(c, !outerDark)), true);
					p.restore();
				case "dotted" | "dashed":
					// (a pixel past each corner's diagonal where the side beside it is as opaque and the same colour:
					// the two clips' edges there not seen, as Chromium leaves none; its dashes inside its side)
					var q = wedges[k].copy(), before = (k + 3) % 4, after = (k + 1) % 4;
					inline function same(j:Int):Bool
						return visible[j] && colors[j] == c && c >>> 24 == 255;
					var dx = [1.0, 0, -1, 0][k], dy = [0.0, 1, 0, -1][k];
					if (same(before)) {
						q[0] -= dx;
						q[1] -= dy;
						q[6] -= dx;
						q[7] -= dy;
					}
					if (same(after)) {
						q[2] += dx;
						q[3] += dy;
						q[4] += dx;
						q[5] += dy;
					}
					var clip = new Path();
					clip.moveTo(q[0], q[1]);
					clip.lineTo(q[2], q[3]);
					clip.lineTo(q[4], q[5]);
					clip.lineTo(q[6], q[7]);
					clip.close();
					p.save();
					p.clip(clip);
					var corners = ends && visible[before] && styles[before] == st && visible[after] && styles[after] == st;
					switch k {
						case 0: dashes(p, x, y, w, t, true, st == "dotted", c, false, corners);
						case 1: dashes(p, x + w - rt, y, rt, h, false, st == "dotted", c, false, corners);
						case 2: dashes(p, x, y + h - b, w, b, true, st == "dotted", c, st == "dotted", corners);
						case _: dashes(p, x, y, l, h, false, st == "dotted", c, st == "dotted", corners);
					}
					p.restore();
				case _:
					p.fill(wedge, Paint.solid(c));
			}
			if (shaded) p.restore();
		}
		if (clipped) p.restore();
	}

	// The outline outside the border box (x, y, w, h), its offset apart.
	public static function outline(p:Painter, s:BoxStyle, x:Float, y:Float, w:Float, h:Float) {
		var st = s.outlineStyle;
		if (st == "none" || st == "") return;
		var ow = s.outlineWidth;
		if (ow <= 0) return;
		var off = s.outlineOffset;
		var c = s.outlineColor;
		if (st == "auto") st = "solid";
		var k = grid(p), bx0 = at(x, k), by0 = at(y, k), bx1 = at(x + w, k), by1 = at(y + h, k);
		var x0 = bx0 - off - ow, y0 = by0 - off - ow, x1 = bx1 + off + ow, y1 = by1 + off + ow;
		var r = radii(s, bx1 - bx0, by1 - by0);
		if (r != null) r = [for (v in r) v > 0 ? v + off + ow : 0];
		draw(p, x0, y0, x1 - x0, y1 - y0, [ow, ow, ow, ow], [st, st, st, st], [c, c, c, c], r, false);
	}

	// (a blurred shape in an image of its own size, the blur's reach around it, drawn
	// at its place: a layer of the whole painter blurred for each shadow costs the page)
	static function blurred(p:Painter, x:Float, y:Float, w:Float, h:Float, r:Null<Array<Float>>, blur:Float, color:Int) {
		var pad = Math.ceil(blur * 1.5) + 2;
		var iw = Math.ceil(w) + 2 * pad, ih = Math.ceil(h) + 2 * pad;
		if (iw <= 0 || ih <= 0 || iw * ih > 4096 * 4096) return;
		var off = p.offscreen(iw, ih);
		off.saveLayer(1, null, null, new Blur(blur / 2));
		var shape = new Path();
		rect(shape, pad, pad, w, h, r);
		off.fill(shape, Paint.solid(color));
		off.restore();
		p.drawImage(off.snapshot(), 0, 0, iw, ih, Math.floor(x) - pad, Math.floor(y) - pad, iw, ih, PLAIN, false);
	}

	// Whether a blurred box can take the fast plain-colour SDF path (empty, no background images, shadows, or borders)
	public static function fastBlur(b:Box, s:BoxStyle):Bool {
		if (!s.filtered || !(s.rare.blur > 0) || b.first != null || s.background != null || s.shadows != null) return false;
		for (v in s.model().border) if (v > 0) return false;
		return true;
	}

	// A box's colour blurred (filter: blur() of a box with nothing else in it); false: it has borders
	public static function blur(p:Painter, s:BoxStyle, x:Float, y:Float, w:Float, h:Float):Bool {
		for (v in s.model().border) if (v > 0) return false;
		var color = s.backgroundColor;
		if (color >>> 24 == 0) return true;
		var r = radii(s, w, h), ui = Std.downcast(p, UiPainter);
		if (ui != null) ui.blurred(x, y, w, h, r, color, s.rare.blur * 2) else blurred(p, x, y, w, h, r, s.rare.blur * 2, color);
		return true;
	}

	static final PLAIN = new Paint();

	// Box shadows (§7.1): outer ones outside the border box (under the background), or inset ones inside
	// the padding box (over it); the first on top.
	public static function shadows(p:Painter, s:BoxStyle, x:Float, y:Float, w:Float, h:Float, insets:Bool) {
		var list = s.shadows;
		if (list == null) return;
		var k = grid(p), x0 = at(x, k), y0 = at(y, k), bw = at(x + w, k) - x0, bh = at(y + h, k) - y0;
		var r = radii(s, bw, bh);
		var m = s.model();
		var k = list.length;
		while (k-- > 0) {
			var one = list[k], color = one.color, inner = one.inset, lengths = one.lengths;
			var ox = lengths[0], oy = lengths[1], blur = lengths[2], spread = lengths[3];
			if (color >>> 24 == 0 || inner != insets) continue;
			// (a painter that draws shadows itself: offered each)
			if (Std.isOfType(p, ShadowPainter)) {
				var sp:ShadowPainter = cast p;
				if (!inner && sp.outerShadow(x0 + ox - spread, y0 + oy - spread, bw + 2 * spread, bh + 2 * spread,
					r == null ? null : [for (v in r) v > 0 ? Math.max(0, v + spread) : 0], color, blur, ox, oy, spread)) continue;
				if (inner && sp.innerShadow(x0 + m.border[3], y0 + m.border[0], bw - m.border[1] - m.border[3], bh - m.border[0] - m.border[2],
					inset(r, m.border[0], m.border[1], m.border[2], m.border[3]), color, blur, ox, oy, spread)) continue;
			}
			p.save();
			var big = new Path();
			if (!inner) {
				big.rect(x0 - 10000, y0 - 10000, bw + 20000, bh + 20000);
				rect(big, x0, y0, bw, bh, r);
				p.clip(big, true);
				var shape = new Path();
				var sr = r == null ? null : [for (v in r) v > 0 ? Math.max(0, v + spread) : 0];
				var sx = x0 + ox - spread, sy = y0 + oy - spread, sw = bw + 2 * spread, sh = bh + 2 * spread;
				if (blur > 0) blurred(p, sx, sy, sw, sh, sr, blur, color) else {
					rect(shape, sx, sy, sw, sh, sr);
					p.fill(shape, Paint.solid(color));
				}
			} else {
				var px = x0 + m.border[3], py = y0 + m.border[0], pw = bw - m.border[1] - m.border[3], ph = bh - m.border[0] - m.border[2];
				var pr = inset(r, m.border[0], m.border[1], m.border[2], m.border[3]);
				var clip = new Path();
				rect(clip, px, py, pw, ph, pr);
				p.clip(clip);
				var ir = pr == null ? null : [for (v in pr) v > 0 ? Math.max(0, v - spread) : 0];
				// (the shadow is the padding box less the hole: drawn in an image of its size, blurred there)
				var pad = blur > 0 ? Math.ceil(blur * 1.5) + 2 : 0;
				var iw = Math.ceil(pw) + 2 * pad, ih = Math.ceil(ph) + 2 * pad;
				if (iw > 0 && ih > 0 && iw * ih <= 4096 * 4096) {
					var to:Painter = blur > 0 ? p.offscreen(iw, ih) : p;
					var dx = blur > 0 ? pad - px : 0.0, dy = blur > 0 ? pad - py : 0.0;
					if (blur > 0) to.saveLayer(1, null, null, new Blur(blur / 2));
					var shape = new Path();
					shape.rect(px - pad + dx, py - pad + dy, iw, ih);
					rect(shape, px + ox + spread + dx, py + oy + spread + dy, pw - 2 * spread, ph - 2 * spread, ir);
					to.fill(shape, Paint.solid(color), true);
					if (blur > 0) {
						to.restore();
						p.drawImage(to.snapshot(), 0, 0, iw, ih, px - pad, py - pad, iw, ih, PLAIN, false);
					}
				}
			}
			p.restore();
		}
	}
}
