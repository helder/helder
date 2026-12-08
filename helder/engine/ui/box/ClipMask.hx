package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Mask;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.css.CssClipMask;
import helder.engine.css.CssTerm;
import helder.engine.dom.Element;
import helder.engine.ui.box.BoxStyle.BackgroundParts;
import helder.engine.ui.box.ClipMasks;
import helder.engine.ui.box.Len.Lens;

using Lambda;

// clip-path's basic shapes and masks (Masking 1, Shapes 1) on a stacking
// context's layer (PaintOrder's LAYER with a rectangle: its border box). A
// shape a painter can clip to is its clip; a mask, and on a window's
// painter any shape but a rectangle or a circular rounded one, draws the
// context on the CPU over the bounds it can show in, then as an image,
// kept while what it paints is the same. Linked by what can show one (use).
class ClipMask implements ClipMasks {
	static inline var MOST = 8e6;
	static inline var WHOLE = 2e6;
	static inline var STEP = 512;

	@:world.links("clip-path and masks")
	public static function use()
		if (BoxPainter.clipMask == null) BoxPainter.clipMask = new ClipMask();

	function new() {}

	// ---- shapes

	public function shape(s:BoxStyle, r:Array<Float>):Null<ClipShape> {
		var terms = s.clipPath();
		if (terms.length == 0 || terms[0].match(Keyword("none"))) return null;
		var box = "border-box", shape:Null<CssTerm> = null;
		for (t in terms) switch t {
			case Keyword(k): box = k;
			case _: shape = t;
		}
		var b = reference(s, r, box), x = b[0], y = b[1], w = b[2], h = b[3], path = new Path();
		switch shape {
			case null:
				var e = [y - r[1], r[0] + r[2] - x - w, r[1] + r[3] - y - h, x - r[0]];
				return rounded(path, x, y, w, h, Borders.inset(Borders.radii(s, r[2], r[3]), e[0], e[1], e[2], e[3]));
			case Func("inset", args):
				var q = CssClipMask.four(CssClipMask.before(args, "round"));
				var top = Transforms.length(q[0], h), right = Transforms.length(q[1], w), bottom = Transforms.length(q[2], h), left = Transforms.length(q[3], w);
				var iw = Math.max(0, w - left - right), ih = Math.max(0, h - top - bottom), c = CssClipMask.radii(args);
				return rounded(path, x + left, y + top, iw, ih, c == null ? null : fit([for (k in 0...8) Transforms.length(c[k], k & 1 == 0 ? w : h)], iw, ih));
			case Func(f = "circle" | "ellipse", args):
				var at = CssClipMask.after(args, "at"), size = CssClipMask.before(args, "at");
				var cx = at.length < 2 ? w / 2 : Transforms.length(at[0], w), cy = at.length < 2 ? h / 2 : Transforms.length(at[1], h);
				var dx = [Math.abs(cx), Math.abs(w - cx)], dy = [Math.abs(cy), Math.abs(h - cy)];
				function radius(k:Int, sides:Array<Float>, base:Float):Float {
					var t = k < size.length ? size[k] : Keyword("closest-side");
					return switch t {
						case Keyword(side): sides.fold((v, m) -> side == "closest-side" ? Math.min(v, m) : Math.max(v, m), sides[0]);
						case _: Math.max(0, Transforms.length(t, base));
					}
				}
				var rx = f == "circle" ? radius(0, dx.concat(dy), Math.sqrt((w * w + h * h) / 2)) : radius(0, dx, w);
				var ry = f == "circle" ? rx : radius(1, dy, h);
				return rounded(path, x + cx - rx, y + cy - ry, 2 * rx, 2 * ry, [for (k in 0...8) k & 1 == 0 ? rx : ry]);
			case Func("polygon", args):
				var first = true, evenOdd = false;
				for (p in BackgroundParts.split(args)) {
					if (p.length < 2) {
						evenOdd = p[0].match(Keyword("evenodd"));
						continue;
					}
					var px = x + Transforms.length(p[0], w), py = y + Transforms.length(p[1], h);
					if (first) path.moveTo(px, py) else path.lineTo(px, py);
					first = false;
				}
				path.close();
				return {path: path, evenOdd: evenOdd, circular: true, bounds: UiPainter.bounds(path)};
			case _: return null;
		}
	}

	static function rounded(path:Path, x:Float, y:Float, w:Float, h:Float, r:Null<Array<Float>>):ClipShape {
		Borders.rect(path, x, y, w, h, r);
		var circular = true;
		if (r != null) for (k in 0...4) if (Math.abs(r[2 * k] - r[2 * k + 1]) > 0.01) circular = false;
		return {path: path, evenOdd: false, circular: circular, bounds: [x, y, x + Math.max(0, w), y + Math.max(0, h)]};
	}

	// (radii scaled down where they would overlap, Backgrounds 3 §5.5)
	static function fit(r:Array<Float>, w:Float, h:Float):Array<Float> {
		var f = 1.0;
		for (s in [[r[0] + r[2], w], [r[6] + r[4], w], [r[1] + r[7], h], [r[3] + r[5], h]]) if (s[0] > s[1]) f = Math.min(f, s[1] / s[0]);
		return [for (v in r) v * f];
	}

	// (a geometry box of the border box r; SVG's as the boxes they are without one)
	static function reference(s:BoxStyle, r:Array<Float>, box:String):Array<Float> {
		var m = s.model(), w = r[2];
		inline function edge(k:Int):Float
			return switch box {
				case "padding-box": m.border[k];
				case "content-box" | "fill-box": m.border[k] + Lens.resolve(m.padding[k], w, 0);
				case "half-border-box": m.border[k] / 2;
				case "margin-box": -Lens.resolve(m.margin[k], w, 0);
				case _: 0;
			}
		var t = edge(0), e = edge(1), b = edge(2), l = edge(3);
		return [r[0] + l, r[1] + t, Math.max(0, r[2] - l - e), Math.max(0, r[3] - t - b)];
	}

	public function masked(s:BoxStyle):Bool {
		var m = s.masks();
		// (what isn't drawn, a conic gradient, an SVG mask element, masks nothing: shown whole, not hidden)
		return m != null && m.parts.images.foreach(i -> switch i {
			case [Url(u, _)]: !StringTools.startsWith(u, "#");
			case [Func(f, _)]: StringTools.endsWith(f, "linear-gradient") || StringTools.endsWith(f, "radial-gradient");
			case _: true;
		});
	}

	// ---- a context drawn apart

	public function draw(bp:BoxPainter, p:Painter, st:Int, from:Int, to:Int) @:privateAccess {
		var order = bp.order, r = order.rects[st], s = bp.f.box(order.layerFragment[st]).style, masks = masked(s) ? s.masks() : null, clip = shape(s, r);
		var blur = s.filtered && s.rare.blur > 0 ? s.rare.blur : 0.0;
		var b = [r[0], r[1], r[0] + r[2], r[1] + r[3]], ink = [0.0, 0.0, 0.0, 0.0], known = order.liftedBounds(st, ink);
		if (masks == null && clip == null) {
			if (known) b = [Math.min(b[0], ink[0]), Math.min(b[1], ink[1]), Math.max(b[2], ink[2]), Math.max(b[3], ink[3])];
		} else if (masks == null) b = known ? meet(clip.bounds, ink) : clip.bounds.copy() else {
			if (known && masks.parts.clips.exists(c -> c[0].match(Keyword("no-clip"))))
				b = [Math.min(b[0], ink[0]), Math.min(b[1], ink[1]), Math.max(b[2], ink[2]), Math.max(b[3], ink[3])];
			if (clip != null) b = meet(b, clip.bounds);
		}
		if (blur > 0) {
			var pad = Math.ceil(blur * 3);
			b = [b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad];
		}
		var m = p.matrix;
		var ui = Std.downcast(p, UiPainter), k = Borders.pixels(p) * Math.sqrt(Math.abs(m.a * m.d - m.b * m.c));
		// (cut to what is seen, where that is known; a window's, whose area moves as it scrolls, whole where that
		// is no more than WHOLE pixels, else to steps of STEP: the same image while it scrolls)
		if (m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1) {
			var a = bp.area ?? [0.0, 0.0, p.width * 1.0, p.height * 1.0];
			a = [a[0] - m.e, a[1] - m.f, a[2] - m.e, a[3] - m.f];
			var seen = meet(b, a);
			if (seen[2] <= seen[0] || seen[3] <= seen[1]) return;
			if (ui == null) b = seen else if ((b[2] - b[0]) * (b[3] - b[1]) * k * k > WHOLE)
				b = meet(b, [for (i in 0...4) (i < 2 ? Math.floor(a[i] / STEP) : Math.ceil(a[i] / STEP)) * STEP]);
		}
		if (b[2] <= b[0] || b[3] <= b[1]) return;
		// (a painter without pixels, a PDF's: finer than its units)
		if (ui == null && !Std.isOfType(p, Canvas)) k = Math.max(k, 3);
		k = Math.min(k, Math.sqrt(MOST / ((b[2] - b[0]) * (b[3] - b[1]))));
		if (!(k > 0)) return;
		var x0 = Math.floor(b[0] * k), y0 = Math.floor(b[1] * k), w = Math.ceil(b[2] * k) - x0, h = Math.ceil(b[3] * k) - y0;
		var root = bp.f.box(order.layerFragment[st]), drawn = ui == null ? null : signature(bp, st, from, to, [x0, y0, w, h, k, blur]);
		var image = drawn == null ? null : ui.maskedAs(root, drawn);
		if (image == null) {
			var c = new Canvas(w, h);
			c.setTransform(k, 0, 0, k, -x0, -y0);
			if (clip != null) c.clip(clip.path, clip.evenOdd);
			bp.part(st, from, to).paint(c);
			c.restoreToCount(0);
			image = c.snapshot();
			if (blur > 0) new helder.engine.canvas.Filter.Blur(blur * k).apply(image);
			if (masks != null) {
				var by = () -> coverage(bp, s, r, masks, x0, y0, w, h, k), refs:Array<Null<{}>> = [s];
				urls(bp, masks.parts.images, refs);
				cover(image, ui == null ? by() : ui.coverageAs(new MaskedImage([x0, y0, w, h, k, r[0], r[1], r[2], r[3]], refs), by));
			}
			if (drawn != null) {
				drawn.image = image;
				ui.keepMasked(root, drawn);
			}
		}
		p.drawImage(image, 0, 0, w, h, x0 / k, y0 / k, w / k, h / k, PLAIN, true);
	}

	// GPU destination-in masking: compute/reuse cached mask coverage texture and push a GPU mask group on ui
	public function pushMask(bp:BoxPainter, ui:UiPainter, st:Int):Void @:privateAccess {
		var order = bp.order, r = order.rects[st], s = bp.f.box(order.layerFragment[st]).style;
		var masks = masked(s) ? s.masks() : null;
		if (masks == null) return;
		var clip = shape(s, r);
		var clipInMask = clip != null && !bp.clipped(ui, st, clip);
		var b = [r[0], r[1], r[0] + r[2], r[1] + r[3]], ink = [0.0, 0.0, 0.0, 0.0], known = order.liftedBounds(st, ink);
		if (known && masks.parts.clips.exists(c -> c[0].match(Keyword("no-clip"))))
			b = [Math.min(b[0], ink[0]), Math.min(b[1], ink[1]), Math.max(b[2], ink[2]), Math.max(b[3], ink[3])];
		if (clip != null) b = meet(b, clip.bounds);
		var m = ui.matrix, k = Borders.pixels(ui) * Math.sqrt(Math.abs(m.a * m.d - m.b * m.c));
		if (m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1) {
			var a = bp.area ?? [0.0, 0.0, ui.width * 1.0, ui.height * 1.0];
			a = [a[0] - m.e, a[1] - m.f, a[2] - m.e, a[3] - m.f];
			var seen = meet(b, a);
			if (seen[2] <= seen[0] || seen[3] <= seen[1]) {
				ui.canvas.pushClip(0, 0, 0, 0, 0);
				ui.pushed.push(UiPainter.CLIP);
				return;
			}
			if ((b[2] - b[0]) * (b[3] - b[1]) * k * k > WHOLE)
				b = meet(b, [for (i in 0...4) (i < 2 ? Math.floor(a[i] / STEP) : Math.ceil(a[i] / STEP)) * STEP]);
		}
		if (b[2] <= b[0] || b[3] <= b[1]) {
			ui.canvas.pushClip(0, 0, 0, 0, 0);
			ui.pushed.push(UiPainter.CLIP);
			return;
		}
		k = Math.min(k, Math.sqrt(MOST / ((b[2] - b[0]) * (b[3] - b[1]))));
		if (!(k > 0)) return;
		var x0 = Math.floor(b[0] * k), y0 = Math.floor(b[1] * k), w = Math.ceil(b[2] * k) - x0, h = Math.ceil(b[3] * k) - y0;
		if (w <= 0 || h <= 0) {
			ui.canvas.pushClip(0, 0, 0, 0, 0);
			ui.pushed.push(UiPainter.CLIP);
			return;
		}
		if (clip == null && smooth(masks, r) && r[2] * r[3] * k * k > 65536 && b[0] <= r[0] && b[1] <= r[1] && b[2] >= r[0] + r[2] && b[3] >= r[1] + r[3]) {
			// (gradients without an edge in them: drawn small, its edges the box's, and drawn larger by the GPU, the same but
			// for a level or two; a script that moves one each frame, a shine that follows the scroll)
			var sw = Math.ceil(r[2] / COARSE), sh = Math.ceil(r[3] / COARSE), kx = sw / r[2], ky = sh / r[3];
			var small = ui.maskImageAs(new MaskedImage([0, 0, sw, sh, 0, r[2], r[3]], [new helder.engine.ui.box.ClipMasks.MaskStyle(s)]), sw, sh,
				() -> coverage(bp, s, r, masks, r[0] * kx, r[1] * ky, sw, sh, kx, null, ky));
			ui.pushMask(small, r[0], r[1], r[2], r[3]);
			return;
		}
		var by = () -> coverage(bp, s, r, masks, x0, y0, w, h, k, clipInMask ? clip : null);
		var refs:Array<Null<{}>> = [new helder.engine.ui.box.ClipMasks.MaskStyle(s)];
		urls(bp, masks.parts.images, refs);
		var maskImg = ui.maskImageAs(new MaskedImage([x0, y0, w, h, k, r[0], r[1], r[2], r[3], clipInMask ? 1 : 0], refs), w, h, by);
		ui.pushMask(maskImg, x0 / k, y0 / k, w / k, h / k);
	}

	// (the points a pixel of a smooth mask's covers)
	static inline var COARSE = 6.0;

	// (whether each of the masks' layers is one gradient over the box r whose stops are COARSE's pixels apart or more)
	static function smooth(masks:MaskParts, r:Array<Float>):Bool @:privateAccess {
		var p = masks.parts, least = Math.min(r[2], r[3]);
		for (l in [p.sizes, p.xs, p.ys]) for (t in l) switch t {
			case [Keyword("auto")] | [Keyword("auto"), Keyword("auto")] | [Percentage(0)]:
			case _: return false;
		}
		for (c in p.clips.concat(p.origins)) if (!c[0].match(Keyword("border-box"))) return false;
		for (i in p.images) switch i {
			case [Func("linear-gradient" | "radial-gradient", args)]:
				var last = Math.NEGATIVE_INFINITY, base = least;
				for (n => part in BackgroundParts.split(args)) {
					if (!part.exists(t -> t.match(Color(_)))) {
						// (a radial's radii, what its percentages are of; a hint between colours: not looked into)
						if (n > 0) return false;
						for (t in part) switch t {
							case Dimension(v, "px"): base = Math.min(base, v);
							case Keyword("at"): break;
							case _:
						}
						continue;
					}
					for (t in part) switch t {
						case Dimension(_, _) | Percentage(_) | Func(_, _):
							var at = Transforms.length(t, base);
							if (at - last < 4 * COARSE) return false;
							last = at;
						case _:
					}
				}
			case _: return false;
		}
		return true;
	}

	static final PLAIN = new Paint();

	static function meet(a:Array<Float>, b:Array<Float>):Array<Float>
		return [Math.max(a[0], b[0]), Math.max(a[1], b[1]), Math.min(a[2], b[2]), Math.min(a[3], b[3])];

	static function cover(b:Bitmap, by:haxe.io.Bytes) {
		var px = b.pixels;
		for (i in 0...b.width * b.height) {
			var a = by.get(i);
			if (a == 255) continue;
			var o = i << 2;
			if (a == 0) {
				px.set(o, 0);
				px.set(o + 1, 0);
				px.set(o + 2, 0);
				px.set(o + 3, 0);
			} else {
				inline function scale(v:Int):Int {
					var t = v * a + 128;
					return (t + (t >> 8)) >> 8;
				}
				px.set(o, scale(px.get(o)));
				px.set(o + 1, scale(px.get(o + 1)));
				px.set(o + 2, scale(px.get(o + 2)));
				px.set(o + 3, scale(px.get(o + 3)));
			}
		}
	}

	// (the layers' coverage, each composited with those below it, Masking 1 §7.9; each painted as a background is)
	static function coverage(bp:BoxPainter, s:BoxStyle, r:Array<Float>, masks:MaskParts, x0:Float, y0:Float, w:Int, h:Int, k:Float, ?clip:ClipShape, ?down:Float):haxe.io.Bytes @:privateAccess {
		// (down: its pixels a point down, where they are not those across)
		var ky = down ?? k;
		var p = masks.parts, out:Null<haxe.io.Bytes> = null, i = p.images.length;
		inline function at<T>(l:Array<T>, i:Int):T
			return l[i % l.length];
		while (i-- > 0) {
			var style = s.paintInto(null, 0, 0, Math.NaN), clipBox = box(at(p.clips, i));
			style.bgParts = new BackgroundParts([p.images[i]], [clipBox], [box(at(p.origins, i))], [at(p.sizes, i)], [at(p.repeats, i)], [at(p.xs, i)], [at(p.ys, i)],
				p.attachments);
			var c = new Canvas(w, h);
			c.setTransform(k, 0, 0, ky, -x0, -y0);
			if (clip != null) c.clip(clip.path, clip.evenOdd);
			// (a smooth one's layers, gradients over the box: at these pixels, no tile of the box's drawn first)
			var g = down == null ? null : helder.engine.ui.box.Backgrounds.Gradients.shader(p.images[i][0], r[0], r[1], r[2], r[3]);
			if (g != null) {
				var all = new Path();
				all.rect(r[0] - 1, r[1] - 1, r[2] + 2, r[3] + 2);
				c.fill(all, Paint.shaded(g));
			} else Backgrounds.paint(c, style, r[0], r[1], r[2], r[3], bp.image, clipBox[0].match(Keyword("no-clip")) ? [x0 / k, y0 / ky, w / k, h / ky] : null, false, false, false,
				false, bp.svg);
			var one = Mask.ofBitmap(c.snapshot(), at(masks.modes, i)[0].match(Keyword("luminance"))).coverage;
			if (out != null) {
				var op = switch at(masks.operators, i) {
					case [Keyword(o)]: o;
					case _: "add";
				}
				for (j in 0...w * h) {
					var a = one.get(j), b = out.get(j);
					var v = switch op {
						case "subtract": a * (255 - b);
						case "intersect": a * b;
						case "exclude": a * (255 - b) + b * (255 - a);
						case _: (a + b) * 255 - a * b;
					}
					one.set(j, Std.int((v + 127) / 255));
				}
			}
			out = one;
		}
		return out;
	}

	static function box(t:Array<CssTerm>):Array<CssTerm>
		return switch t {
			case [Keyword("fill-box")]: [Keyword("content-box")];
			case [Keyword("stroke-box" | "view-box")]: [Keyword("border-box")];
			case _: t;
		}

	// (the images a list of them shows)
	static function urls(bp:BoxPainter, list:Array<Array<CssTerm>>, refs:Array<Null<{}>>) @:privateAccess
		for (i in list) switch i {
			case [Url(u, _)]:
				var b = bp.image(u);
				refs.push(b != null ? b : bp.svg == null ? null : bp.svg(u));
				// (its pixels come later: ImageDecodes)
				refs.push(b != null && ImageDecodes.pending(b) ? PENDING : null);
			case _:
		}

	// (an inline SVG by what it is drawn from, its tree as its epoch has it (DocumentView.svgEpochs) and its shapes'
	// styles, and those of what it shows from elsewhere in the document, a sprite's symbol, another's gradient: not by
	// what was read of them, read again with each box tree; but one with text, in fonts loaded since, or an image)
	static function inlineSvg(bp:BoxPainter, b:Box, svg:Element, numbers:Array<Float>, refs:Array<Null<{}>>) {
		var styleOf = bp.styleOf, own = styleOf == null, met:Array<Element> = [];
		function walk(e:Element) {
			if (own) return;
			switch e.localName {
				case "text" | "foreignObject" | "image": own = true;
				case _: refs.push(styleOf(e));
			}
			for (name in REFERS) {
				var v = e.getAttribute(name);
				if (v == null) continue;
				var at = v.indexOf("url("), link = StringTools.endsWith(name, "href");
				if (at < 0 && !link) continue;
				// (the element it names; none known: not told)
				var from = v.indexOf("#", at < 0 ? 0 : at), to = at < 0 ? v.length : v.indexOf(")", at);
				var id = StringTools.replace(StringTools.replace(v.substring(from + 1, to), '"', ""), "'", "");
				var other = from < 0 || link && from > 0 ? null : e.ownerDocument.getElementById(id);
				if (other == null) own = true else if (!svg.contains(other) && met.indexOf(other) < 0) {
					met.push(other);
					refs.push(other);
					var root = DocumentChanges.svgRoot(other);
					numbers.push(root == null || bp.svgEpochs == null ? 0 : bp.svgEpochs.get(root) ?? 0);
					walk(other);
				}
			}
			var c = e.firstElementChild;
			while (c != null) {
				walk(c);
				c = c.nextElementSibling;
			}
		}
		walk(svg);
		refs.push(own ? b.svg : svg);
		numbers.push(own ? bp.svgEpoch : b.svg == null ? -2 : -1);
	}

	static final REFERS = "fill stroke clip-path mask filter style href xlink:href".split(" ");
	static final PENDING = {};
	// (a box that paints by more than its style, its size and its glyphs: an empty or collapsed cell, a marker outside)
	static inline var OWN = Box.EMPTY | Box.COLLAPSED | Box.OUTSIDE;

	// (what a context paints, to tell a repaint of the same; null: something that changes in place, a canvas's
	// pixels, an unwatched inline SVG's styles)
	static function signature(bp:BoxPainter, st:Int, from:Int, to:Int, numbers:Array<Float>):Null<MaskedImage> @:privateAccess {
		var f = bp.f, order = bp.order, refs:Array<Null<{}>> = [];
		var root = f.box(order.layerFragment[st]), up:Null<Box> = root, masks = root.style.masks();
		// (its ancestors' decorations are drawn on its text)
		while (up != null) {
			refs.push(up.style);
			up = up.parent;
		}
		if (masks != null) urls(bp, masks.parts.images, refs);
		var last = -1, around:Null<Box> = null;
		for (k in from...to) {
			var id = order.fragments[k], b = f.box(id), state = order.stateOf[k], step = order.steps[k];
			for (v in [step, f.kind(id), order.xs[k], order.ys[k], f.width(id), f.height(id), state - st]) numbers.push(v);
			// (not the box itself, which a tree made again makes again, but where it paints by what it alone knows: a
			// table's grid, a ::first-line's)
			var text = step == PaintOrder.TEXT;
			refs.push(b.flags & OWN != 0 || b.style.part != 0 || b.style.inner == BoxStyle.TABLE || b.cellBorders != null || b == order.canvas
				|| b.markerPseudo() || text && bp.lineOwner(id) != null ? b : null);
			refs.push(b.style);
			numbers.push(f.start(id));
			numbers.push(f.end(id));
			if (text) {
				refs.push(f.glyphs(id));
				numbers.push(f.baseline(id));
				numbers.push(bp.lineBaselineOf(id, order.ys[k]));
				// (what decorates it)
				if (b.parent != around) {
					around = b.parent;
					for (d in BoxPainter.decorating(b)) {
						refs.push(d.style);
						numbers.push(d.kind == Inline ? 1 : 0);
					}
				}
			}
			if (b.style.background != null) urls(bp, b.style.background.images, refs);
			if (step == PaintOrder.REPLACED) {
				var n = BoxTree.nodeOf(b);
				if (b.content != null || n == null) return null;
				if (b.flags & Box.INLINE_SVG != 0) {
					if (bp.svgEpoch < 0) return null;
					inlineSvg(bp, b, cast n, numbers, refs);
					var se = bp.svgEpochs == null ? 0 : (bp.svgEpochs.get(cast n) ?? 0);
					numbers.push(se);
					numbers.push(b.style.text.colour);
				} else {
					var tag = n.nodeName.toLowerCase();
					if (tag != "img" && tag != "video" && tag != "object") return null;
					refs.push(b.image);
					refs.push(b.svg);
					numbers.push(b.image != null && ImageDecodes.pending(b.image) ? 1 : 0);
				}
			}
			if (state == last) continue;
			last = state;
			while (state != st) {
				var m = order.matrices[state], rect = order.rects[state];
				numbers.push(order.alphas[state]);
				if (m != null) for (v in [m.a, m.b, m.c, m.d, m.e, m.f]) numbers.push(v);
				if (rect != null) for (v in rect) numbers.push(v);
				var o = !order.scroller[state] || bp.scrolls == null ? null : bp.scrolls.get(Box.scrollKey(f.box(order.layerFragment[state])));
				if (o == null && order.kinds[state] == PaintOrder.MOVER && bp.moved != null) o = bp.moved(state);
				if (o != null) for (v in o) numbers.push(v);
				state = order.parents[state];
			}
		}
		return new MaskedImage(numbers, refs);
	}
}
