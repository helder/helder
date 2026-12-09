package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.canvas.Blend.Blender;
import helder.engine.canvas.Filter;
import helder.engine.canvas.GlyphText;
import helder.engine.canvas.Mask;
import helder.engine.canvas.Matrix;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.canvas.ShapedRun;
import helder.engine.canvas.Stroke;
import helder.core.Color;
import helder.web.image.Image;
import helder.core.geom.Edges;
import helder.engine.ui.Corners;
import helder.engine.ui.box.ClipMasks;
import helder.engine.ui.draw.RunParagraph;

// helder.engine.canvas's Painter on a helder.engine.ui Canvas (what Ui.paint records, the
// GPU Renderer draws), so that BoxPainter, the engine's one painter, draws
// into a window: rectangles, rounded ones and their borders (a ring of two)
// as the Canvas's rect; glyph runs as text (GlyphText: each run a
// RunParagraph, which the Renderer draws from its glyph atlas); images as
// images. What the Canvas has no call for (gradients and patterns, other
// paths, strokes, shadows' blurs) is drawn on the CPU at the window's scale,
// within what is seen, and drawn as an image. Clips are rectangles, rounded
// ones with their radii (another path's its bounds); layers groups;
// transforms pushed, each save's undone at its restore.
class UiPainter implements Painter implements GlyphText implements RunText implements ShadowPainter {
	public var width(default, null):Int;
	public var height(default, null):Int;
	public var matrix(get, never):Matrix;
	public var canvas:helder.engine.ui.Canvas;
	// the window's pixels a unit (the CPU's drawings' resolution)
	public var pixels = 1.0;
	// what is seen (x0, y0, x1, y1, untransformed): the CPU's drawings cut to it
	public final view:Array<Float> = [0, 0, 0, 0];
	// the CPU's drawings and their pixels this paint (a test's, a bench's)
	public var rasters(default, null) = 0;
	public var rasterPixels(default, null) = 0;
	#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	@:noCompletion public static var lastDevice:Null<helder.gfx.Device> = null;
	#end

	final m = new Matrix();
	// (per save: the transform then, 6 each, and how many pushes were made before it)
	final saved:Array<Float> = [];
	final marks:Array<Int> = [];
	// (what was pushed onto the canvas, in order: CLIP, GROUP, TRANSFORM)
	final pushed:Array<Int> = [];
	// a bitmap's pixels changed (a canvas element's): the image made of it
	// (a copy, straight) made again from them, its renderers' textures after
	public function changed(b:Bitmap) {
		final i = drawn.get(b) ?? images.get(b);
		if (i != null) i.replace(Image.ofBitmap(b));
	}

	// (the images made of bitmaps, kept while they are drawn in each paint)
	var images = new ObjectMap<Bitmap, Image>();
	var drawn = new ObjectMap<Bitmap, Image>();
	// (the CPU's drawings by what they draw, kept while drawn in each paint: a repaint draws none again)
	var rastered = new Map<String, Image>();
	// (the paragraphs made of glyph runs, kept while given in each frame's paints)
	var paragraphs = new ObjectMap<ShapedRun, RunParagraph>();
	var oldParagraphs = new ObjectMap<ShapedRun, RunParagraph>();
	// (and those of the runs drawn where they are placed (runText), with that place)
	var placed = new ObjectMap<ShapedRun, PlacedParagraph>();
	var oldPlaced = new ObjectMap<ShapedRun, PlacedParagraph>();
	// (direct lazy text paragraphs keyed by Fragments + run index, skipping ShapedRun allocation)
	var lazyPlaced = new ObjectMap<Fragments, LazyCache>();
	var oldLazyPlaced = new ObjectMap<Fragments, LazyCache>();
	var redrawn = new Map<String, Image>();

	static inline var THIN = 2.5;

	// (one subpath of four lines: a move, three lines, a close)
	static function quad(p:Path):Bool {
		if (p.verbCount < 4 || p.verbCount > 5 || p.pointCount != 8) return false;
		for (i in 1...4) if (p.verbs[i] != Path.LINE) return false;
		return p.verbs[0] == Path.MOVE && (p.verbCount == 4 || p.verbs[4] == Path.CLOSE);
	}
	static inline var CLIP = 0;
	static inline var GROUP = 1;
	static inline var TRANSFORM = 2;
	static inline var MASK = 3;
	static inline var BLEND = 4;

	public function new(canvas:helder.engine.ui.Canvas, width:Int, height:Int) {
		this.canvas = canvas;
		this.width = width;
		this.height = height;
	}

	// A paint begins: on canvas, in the window's pixels a unit, what is seen
	public function begin(canvas:helder.engine.ui.Canvas, width:Int, height:Int, scale:Float, x0:Float, y0:Float, x1:Float, y1:Float) {
		this.canvas = canvas;
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		var r = helder.engine.ui.draw.Renderer.of(canvas);
		// (page canvases on this device from now on: a program that paints on none links no GPU canvas)
		if (r != null) {
			lastDevice = r.device;
			CanvasGpu.enable();
		}
		#end
		this.width = width;
		this.height = height;
		pixels = scale;
		view[0] = x0;
		view[1] = y0;
		view[2] = x1;
		view[3] = y1;
		m.identity();
		rasters = rasterPixels = 0;
	}

	// ... and ends: what was pushed popped, the images and paragraphs not drawn let go (where no frame() says
	// which paints are one frame's)
	public function end() {
		restoreToCount(0);
		if (!framed) turnOver();
		// (the numbers given out let go now and then: never given again, a kept key never meets another bitmap)
		if (nextId - idsFrom > 4096) {
			ids = new ObjectMap();
			idsFrom = nextId;
		}
	}

	var framed = false;

	// A frame's paints begin (a page's layers, each a paint): what the last
	// frame drew kept for this one, what it did not let go. Paints so marked
	// keep what any of a frame's drew, not only the last's.
	public function frame() {
		framed = true;
		turnOver();
	}

	// (what the last drew the old, what is drawn now new)
	function turnOver() {
		var kept = 0;
		for (m in coverages) if (++m.age <= MASK_TTL) coverages[kept++] = m;
		coverages.resize(kept);
		var pg = oldParagraphs;
		oldParagraphs = paragraphs;
		paragraphs = pg;
		paragraphs.clear();
		var pp = oldPlaced;
		oldPlaced = placed;
		placed = pp;
		placed.clear();
		var lp = oldLazyPlaced;
		oldLazyPlaced = lazyPlaced;
		lazyPlaced = lp;
		lazyPlaced.clear();
		if (framed) {
			// (a retained scroller/composited layer may skip repainting for a few frames while another layer paints:
			// keep its cached ClipMasks alive across those frames instead of evicting after 1 frame)
			for (b => m in maskeds) {
				m.age = 0;
				oldMaskeds.set(b, m);
			}
			maskeds.clear();
			var drop:Null<Array<Box>> = null;
			for (b => m in oldMaskeds) {
				if (++m.age > MASK_TTL) {
					if (drop == null) drop = [];
					drop.push(b);
				}
			}
			if (drop != null) for (b in drop) oldMaskeds.remove(b);
		} else {
			var mk = oldMaskeds;
			oldMaskeds = maskeds;
			maskeds = mk;
			maskeds.clear();
		}
		var was = images;
		images = drawn;
		drawn = was;
		drawn.clear();
		var r = rastered;
		rastered = redrawn;
		redrawn = r;
		redrawn.clear();
	}

	static inline var MASK_TTL = 8;

	// (contexts drawn apart for their masks, by their box, kept while drawn in each frame: ClipMask's)
	var maskeds = new ObjectMap<Box, MaskedImage>();
	var oldMaskeds = new ObjectMap<Box, MaskedImage>();

	// the image a box's context was drawn as, from the same; null: to draw
	public function maskedAs(b:Box, now:MaskedImage):Null<Bitmap> {
		var k = maskeds.get(b) ?? oldMaskeds.get(b);
		if (k == null) {
			// (its box made again, with the tree: the old one's)
			var was:Null<Box> = null;
			for (o => m in oldMaskeds) if (m.same(now)) {
				was = o;
				k = m;
				break;
			}
			if (was != null) oldMaskeds.remove(was);
		} else if (!k.same(now)) return null;
		if (k == null) return null;
		maskeds.set(b, k);
		return k.image;
	}

	public function keepMasked(b:Box, now:MaskedImage)
		maskeds.set(b, now);

	// (the masks' coverages, kept apart from what they cover, which may change each frame: as long as the contexts')
	final coverages:Array<MaskedImage> = [];

	// a mask's coverage, drawn from the same before or now
	public function coverageAs(now:MaskedImage, draw:() -> haxe.io.Bytes):haxe.io.Bytes {
		for (m in coverages) if (m.same(now)) {
			m.age = 0;
			return m.coverage;
		}
		coverages.push(now);
		return now.coverage = draw();
	}

	// a mask's coverage as a premultiplied alpha Image for GPU destination-in masking, cached across frames
	public function maskImageAs(now:MaskedImage, w:Int, h:Int, draw:() -> haxe.io.Bytes):Image {
		for (m in coverages) if (m.same(now)) {
			m.age = 0;
			if (m.maskImage == null) m.maskImage = coverageImage(m.coverage, w, h);
			return m.maskImage;
		}
		var cov = now.coverage = draw();
		now.maskImage = coverageImage(cov, w, h);
		coverages.push(now);
		return now.maskImage;
	}

	static function coverageImage(cov:haxe.io.Bytes, w:Int, h:Int):Image {
		var n = w * h, rgba = Bytes.alloc(n * 4);
		for (i in 0...n) {
			var a = cov.get(i), o = i << 2;
			rgba.set(o, a);
			rgba.set(o + 1, a);
			rgba.set(o + 2, a);
			rgba.set(o + 3, a);
		}
		return Image.ofBitmap(new Bitmap(w, h, rgba));
	}

	// whether this painter's target supports GPU destination-in mask groups
	public function canGpuMask():Bool {
		var r = helder.engine.ui.draw.Renderer.of(canvas);
		return r != null && r.groups;
	}

	// push a GPU destination-in mask group (popped automatically on restore())
	public function pushMask(mask:Image, x:Float, y:Float, w:Float, h:Float) {
		var g = Std.downcast(canvas, helder.engine.ui.draw.TextureCanvas);
		if (g == null) return;
		g.pushMask(mask, x, y, w, h);
		pushed.push(MASK);
	}

	// whether clip cuts to the shape itself, not its bounds: a rectangle, its corners circular
	public function clipsTo(s:ClipShape):Bool {
		var r = s.circular ? shape(s.path, 0) : null;
		return r != null && r.next < 0 && !r.elliptical;
	}

	// whether it is a rectangle, its corners square
	public static function square(path:Path):Bool {
		var r = shape(path, 0);
		return r != null && r.next < 0 && r.radius == 0;
	}

	// its four circular corner radii [tl, tr, br, bl] where shape() recognizes it; null otherwise
	public static function radiiOf(path:Path):Null<Array<Float>> {
		var r = shape(path, 0);
		if (r == null || r.next >= 0 || r.elliptical) return null;
		var c = r.corners;
		return c == null ? [r.radius, r.radius, r.radius, r.radius] : [c.topLeft, c.topRight, c.bottomRight, c.bottomLeft];
	}

	inline function get_matrix():Matrix
		return m;

	public function save() {
		for (v in [m.a, m.b, m.c, m.d, m.e, m.f]) saved.push(v);
		marks.push(pushed.length);
	}

	public function saveLayer(alpha:Float = 1.0, ?blend:Blender, ?mask:Mask, ?filter:Filter) {
		save();
		if (alpha >= 1) return;
		// (under a transform its bounds are unknown here: all of it)
		if (m.isIdentity()) canvas.pushGroup(alpha, view[0], view[1], view[2] - view[0], view[3] - view[1]);
		else canvas.pushGroup(alpha, -1e6, -1e6, 2e6, 2e6);
		pushed.push(GROUP);
	}

	// a layer whose content's bounds (x0, y0, x1, y1 in the current space) are known: its group sized tightly to
	// them (with 2 px padding for AA/subpixel rounding, clamped to the view when untransformed) instead of the full window
	public function saveLayerBounds(alpha:Float, x0:Float, y0:Float, x1:Float, y1:Float) {
		save();
		if (alpha >= 1) return;
		x0 -= 2;
		y0 -= 2;
		x1 += 2;
		y1 += 2;
		if (m.isIdentity()) {
			x0 = Math.max(x0, view[0]);
			y0 = Math.max(y0, view[1]);
			x1 = Math.min(x1, view[2]);
			y1 = Math.min(y1, view[3]);
		}
		canvas.pushGroup(alpha, x0, y0, Math.max(0, x1 - x0), Math.max(0, y1 - y0));
		pushed.push(GROUP);
	}

	public function saveBlendLayer(mode:Int, alpha:Float, x0:Float, y0:Float, x1:Float, y1:Float) {
		save();
		if (Std.isOfType(canvas, helder.engine.ui.draw.TextureCanvas)) {
			if (x1 <= x0 || y1 <= y0) {
				x0 = view[0];
				y0 = view[1];
				x1 = view[2];
				y1 = view[3];
			} else {
				x0 -= 2;
				y0 -= 2;
				x1 += 2;
				y1 += 2;
				if (m.isIdentity()) {
					x0 = Math.max(x0, view[0]);
					y0 = Math.max(y0, view[1]);
					x1 = Math.min(x1, view[2]);
					y1 = Math.min(y1, view[3]);
				}
			}
			(cast canvas : helder.engine.ui.draw.TextureCanvas).pushBlend(mode, alpha, x0, y0, Math.max(0, x1 - x0), Math.max(0, y1 - y0));
			pushed.push(BLEND);
		} else if (alpha < 1) {
			canvas.pushGroup(alpha, view[0], view[1], view[2] - view[0], view[3] - view[1]);
			pushed.push(GROUP);
		}
	}

	public function restore() {
		if (marks.length == 0) return;
		var to = marks.pop();
		while (pushed.length > to) switch pushed.pop() {
			case CLIP: canvas.popClip();
			case GROUP: canvas.popOpacity();
			case MASK: (cast canvas : helder.engine.ui.draw.TextureCanvas).popMask();
			case BLEND: (cast canvas : helder.engine.ui.draw.TextureCanvas).popBlend();
			case _: canvas.popTransform();
		}
		var n = saved.length - 6;
		m.set(saved[n], saved[n + 1], saved[n + 2], saved[n + 3], saved[n + 4], saved[n + 5]);
		saved.resize(n);
	}

	public function restoreToCount(count:Int)
		while (marks.length > count) restore();

	public function translate(x:Float, y:Float)
		transform(1, 0, 0, 1, x, y);

	public function scale(x:Float, y:Float)
		transform(x, 0, 0, y, 0, 0);

	public function rotate(angle:Float) {
		var c = Math.cos(angle), s = Math.sin(angle);
		transform(c, s, -s, c, 0, 0);
	}

	public function transform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		if (a == 1 && b == 0 && c == 0 && d == 1 && e == 0 && f == 0) return;
		canvas.pushTransform(a, b, c, d, e, f);
		pushed.push(TRANSFORM);
		m.transform(a, b, c, d, e, f);
	}

	// (the canvas's transforms are pushed: the one that takes the current to the one asked for)
	public function setTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		var inv = new Matrix();
		if (!m.invertInto(inv)) return;
		inv.transform(a, b, c, d, e, f);
		transform(inv.a, inv.b, inv.c, inv.d, inv.e, inv.f);
	}

	public function resetTransform()
		setTransform(1, 0, 0, 1, 0, 0);

	public function clip(path:Path, evenOdd:Bool = false) {
		var r = shape(path, 0);
		if (r != null && r.next < 0) canvas.pushClip(r.x, r.y, r.w, r.h, r.radius, r.corners);
		else {
			var b = bounds(path);
			canvas.pushClip(b[0], b[1], b[2] - b[0], b[3] - b[1], 0);
		}
		pushed.push(CLIP);
	}

	public function fill(path:Path, paint:Paint, evenOdd:Bool = false) {
		if (path.verbCount == 0) return;
		if (paint.shader == null && paint.blend == null) {
			var color = colorOf(paint);
			if (color.a == 0) return;
			var r = shape(path, 0);
			if (r != null && r.elliptical) r = null;
			if (r != null && r.next < 0) {
				canvas.rect(r.x, r.y, r.w, r.h, r.radius, color, 0, Color.TRANSPARENT, r.corners);
				return;
			}
			// (several rectangles apart, as a dotted or dashed line's: each its rect)
			if (r != null && !evenOdd && r.radius == 0) {
				var all = [r], next = r.next;
				while (next >= 0) {
					var q = shape(path, next);
					if (q == null || q.radius > 0) break;
					all.push(q);
					next = q.next;
				}
				// (apart: overlapping ones would blend twice where a fill covers once)
				var apart = next < 0 && all.length > 1 && all.length <= 256;
				if (apart) for (i in 0...all.length) for (j in i + 1...all.length) {
					var a = all[i], b = all[j];
					if (a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h) apart = false;
				}
				if (apart) {
					for (q in all) canvas.rect(q.x, q.y, q.w, q.h, 0, color, 0, Color.TRANSPARENT);
					return;
				}
			}
			// (a ring: a box's border, every side one colour)
			if (r != null && evenOdd) {
				var i = shape(path, r.next);
				if (i != null && i.next < 0 && i.x >= r.x && i.y >= r.y && i.x + i.w <= r.x + r.w && i.y + i.h <= r.y + r.h) {
					var sides = new Edges(i.y - r.y, r.x + r.w - i.x - i.w, r.y + r.h - i.y - i.h, i.x - r.x);
					var most = Math.max(Math.max(sides.top, sides.right), Math.max(sides.bottom, sides.left));
					canvas.rect(r.x, r.y, r.w, r.h, r.radius, Color.TRANSPARENT, most, color, r.corners, sides);
					return;
				}
			}
		}
		// (an image over a rectangle it covers once, a background's (a gradient's tile as one): drawn as the image, its
		// texture's, where a raster of it made on the CPU at each size was each gradient's pixels three times a frame
		// of a resize)
		var pattern = Std.downcast(paint.shader, helder.engine.canvas.Pattern), r = pattern == null ? null : shape(path, 0);
		if (pattern != null && r != null && !pattern.clamp && paint.blend == null) {
			var mm = pattern.matrix, bm = pattern.bitmap, ix1 = mm.e + bm.width * mm.a, iy1 = mm.f + bm.height * mm.d;
			var once = (!pattern.repeatX || r.x >= mm.e - 0.01 && r.x + r.w <= ix1 + 0.01)
				&& (!pattern.repeatY || r.y >= mm.f - 0.01 && r.y + r.h <= iy1 + 0.01);
			if (once && r.next < 0 && r.radius == 0 && mm.b == 0 && mm.c == 0 && mm.a > 0 && mm.d > 0) {
				var x0 = Math.max(r.x, mm.e), y0 = Math.max(r.y, mm.f), x1 = Math.min(r.x + r.w, ix1), y1 = Math.min(r.y + r.h, iy1);
				if (x1 > x0 && y1 > y0)
					drawImage(bm, (x0 - mm.e) / mm.a, (y0 - mm.f) / mm.d, (x1 - x0) / mm.a, (y1 - y0) / mm.d, x0, y0, x1 - x0, y1 - y0, paint, pattern.smooth);
				return;
			}
		}
		// (a linear gradient along an axis over a rectangle: a row or a column of it drawn on the CPU, stretched, not
		// the rectangle's every pixel at each size it takes)
		var lg = Std.downcast(paint.shader, helder.engine.canvas.Gradient.LinearGradient), q = lg == null ? null : shape(path, 0);
		if (lg != null && q != null && q.next < 0 && q.radius == 0 && paint.blend == null && m.b == 0 && m.c == 0 && q.w > 0 && q.h > 0) {
			var across = Math.abs(lg.y0 - lg.y1) < 1e-6, down = Math.abs(lg.x0 - lg.x1) < 1e-6;
			if (across || down) {
				strip(q.x, q.y, q.w, q.h, paint, across);
				return;
			}
		}
		var b = bounds(path);
		// (a border's side mitred at its corners, no thicker than THIN: its band, a corner pixel the later
		// side's; drawn on the CPU it would be a raster a side at every place it is painted)
		if (paint.shader == null && paint.blend == null && quad(path) && Math.min(b[2] - b[0], b[3] - b[1]) <= THIN) {
			var color = colorOf(paint);
			if (color.a > 0) canvas.rect(b[0], b[1], b[2] - b[0], b[3] - b[1], 0, color, 0, Color.TRANSPARENT);
			return;
		}
		raster(b[0], b[1], b[2], b[3], c -> c.fill(path, paint, evenOdd), keyOf(path) + (evenOdd ? "e" : "n") + keyOfPaint(paint));
	}

	public function stroke(path:Path, style:Stroke, paint:Paint) {
		if (path.verbCount == 0) return;
		// (a rectangle's, a rounded one's or a circle's outline, solid: the Canvas's ring, its border the stroke's
		// width, centred on the path; a list marker's circle)
		if (paint.shader == null && paint.blend == null && style.dash == null) {
			var r = shape(path, 0), w = style.width;
			if (r != null && r.elliptical) r = null;
			if (r != null && r.next < 0 && w > 0) {
				var h = w / 2, c = r.corners;
				canvas.rect(r.x - h, r.y - h, r.w + w, r.h + w, r.radius > 0 ? r.radius + h : 0, Color.TRANSPARENT, w, colorOf(paint),
					c == null ? null : new Corners(c.topLeft > 0 ? c.topLeft + h : 0, c.topRight > 0 ? c.topRight + h : 0, c.bottomRight > 0 ? c.bottomRight + h : 0,
						c.bottomLeft > 0 ? c.bottomLeft + h : 0));
				return;
			}
		}
		var b = bounds(path), e = style.width * 2 + 1;
		var d = style.dash == null ? "" : style.dash.intervals.join(",") + "@" + style.dash.offset;
		raster(b[0] - e, b[1] - e, b[2] + e, b[3] + e, c -> c.stroke(path, style, paint),
			keyOf(path) + 's${style.width} ${style.join} ${style.cap} ${style.miterLimit} $d' + keyOfPaint(paint));
	}

	public function clearRect(x:Float, y:Float, w:Float, h:Float) {}

	public function clear(color:Color = 0)
		if (color.a > 0) canvas.rect(view[0], view[1], view[2] - view[0], view[3] - view[1], 0, color, 0, Color.TRANSPARENT);

	public function drawImage(img:Bitmap, sx:Float, sy:Float, sw:Float, sh:Float, dx:Float, dy:Float, dw:Float, dh:Float, paint:Paint, smooth:Bool = true) {
		if (img.width <= 0 || img.height <= 0 || dw <= 0 || dh <= 0 || ImageDecodes.pending(img)) return;
		var i = drawn.get(img);
		if (i == null) {
			i = images.get(img) ?? helder.web.image.Image.ofBitmap(img);
			drawn.set(img, i);
		}
		var faded = paint.alpha < 1;
		if (faded) canvas.pushOpacity(paint.alpha);
		canvas.image(i, dx, dy, dw, dh, sx / img.width, sy / img.height, (sx + sw) / img.width, (sy + sh) / img.height, 0);
		if (faded) canvas.popOpacity();
	}

	// (a run of one face: a paragraph of one line, its glyphs as placed)
	public function glyphText(run:ShapedRun, paint:Paint, ?stroke:Stroke):Bool {
		if (stroke != null || paint.shader != null || run.scaleX != 1) return false;
		var n = run.count;
		if (n == 0) return true;
		var color = colorOf(paint);
		if (color.a == 0) return true;
		var x0 = run.x(0), base = run.y(0), right = x0;
		for (k in 0...n) if (run.x(k) > right) right = run.x(k);
		var w = right - x0 + run.size;
		// (a run given again, a view's kept one: its paragraph again)
		var kept = paragraphs.get(run) ?? oldParagraphs.get(run);
		if (kept != null) {
			paragraphs.set(run, kept);
			canvas.text(kept, x0, base, w, Left, color);
			return true;
		}
		var p = new RunParagraph(w, run.size, w, 0, run.size, [{top: 0, baseline: 0, width: w, height: run.size, start: 0, end: n}]);
		var oblique = run.skew != 0;
		// (each column its size at once: no growth push by push)
		p.faces.resize(n);
		p.ids.resize(n);
		p.xs.resize(n);
		p.dys.resize(n);
		p.sizes.resize(n);
		p.obliques.resize(n);
		p.spans.resize(n);
		for (k in 0...n) {
			p.faces[k] = run.face;
			p.ids[k] = run.id(k);
			p.xs[k] = run.x(k) - x0;
			p.dys[k] = run.y(k) - base;
			p.sizes[k] = run.size;
			p.obliques[k] = oblique;
			p.spans[k] = -1;
		}
		paragraphs.set(run, p);
		canvas.text(p, x0, base, w, Left, color);
		return true;
	}

	public function runText(run:ShapedRun, x:Float, baseline:Float, snap:Bool, paint:Paint):Bool {
		if (paint.shader != null || run.scaleX != 1 || run.bold > 0) return false;
		var n = run.count;
		if (n == 0) return true;
		var color = colorOf(paint);
		if (color.a == 0) return true;
		var kept = placed.get(run) ?? oldPlaced.get(run);
		if (kept != null && kept.x == x && kept.y == baseline && kept.snap == snap) {
			placed.set(run, kept);
			canvas.text(kept.paragraph, kept.x0, kept.base, kept.paragraph.width, Left, color);
			return true;
		}
		var snapBase = snap ? Math.round(baseline) : baseline;
		var gx0 = x + run.x(0), x0 = snap ? Math.floor(gx0 * 4 + 0.5 + 1e-3) / 4 : gx0;
		var ry0 = run.y(0), base = ry0 == 0 ? snapBase : (snap ? Math.round(baseline + ry0) : baseline + ry0);
		var maxRx = run.x(0);
		for (k in 1...n) {
			var rx = run.x(k);
			if (rx > maxRx) maxRx = rx;
		}
		var gxMax = x + maxRx;
		var right = snap ? Math.floor(gxMax * 4 + 0.5 + 1e-3) / 4 : gxMax;
		var face = run.face, size = run.size, oblique = run.skew != 0;
		var w = right - x0 + size;
		var p = new RunParagraph(w, size, w, 0, size, [{top: 0, baseline: 0, width: w, height: size, start: 0, end: n}]);
		var pFaces = p.faces, pIds = p.ids, pXs = p.xs, pDys = p.dys, pSizes = p.sizes, pObliques = p.obliques, pSpans = p.spans;
		pFaces.resize(n);
		pIds.resize(n);
		pXs.resize(n);
		pDys.resize(n);
		pSizes.resize(n);
		pObliques.resize(n);
		pSpans.resize(n);
		for (k in 0...n) {
			var gx = x + run.x(k);
			var px = snap ? Math.floor(gx * 4 + 0.5 + 1e-3) / 4 : gx;
			var ry = run.y(k);
			var py = ry == 0 ? snapBase : (snap ? Math.round(baseline + ry) : baseline + ry);
			pFaces[k] = face;
			pIds[k] = run.id(k);
			pXs[k] = px - x0;
			pDys[k] = py - base;
			pSizes[k] = size;
			pObliques[k] = oblique;
			pSpans[k] = -1;
		}
		placed.set(run, new PlacedParagraph(p, x, baseline, snap, x0, base));
		canvas.text(p, x0, base, w, Left, color);
		return true;
	}

	// Direct lazy plain-text draw: reads glyphs straight from InlineShaper into RunParagraph
	// without allocating an intermediate ShapedRun or computing unused UTF-16 cluster ranges.
	@:allow(helder.engine.ui.box.BoxPainter)
	function runLazyText(f:Fragments, r:Int, x:Float, baseline:Float, snap:Bool, color:Color):Bool {
		if (color.a == 0) return true;
		var cache = lazyPlaced.get(f);
		if (cache == null) {
			cache = new LazyCache(f.epoch);
			lazyPlaced.set(f, cache);
		} else if (cache.epoch != f.epoch) {
			cache.epoch = f.epoch;
			cache.map.clear();
		} else {
			var kept = cache.map.get(r);
			if (kept != null && kept.x == x && kept.y == baseline && kept.snap == snap) {
				canvas.text(kept.paragraph, kept.x0, kept.base, kept.paragraph.width, Left, color);
				return true;
			}
		}
		var old = oldLazyPlaced.get(f);
		if (old != null && old.epoch == f.epoch) {
			var kept = old.map.get(r);
			if (kept != null && kept.x == x && kept.y == baseline && kept.snap == snap) {
				cache.map.set(r, kept);
				canvas.text(kept.paragraph, kept.x0, kept.base, kept.paragraph.width, Left, color);
				return true;
			}
		}
		var c = f.lazyContent[r];
		var fonts = f.lazyFonts[r];
		if (c == null || fonts == null) return true;
		var face = fonts.first;
		var size = fonts.sizeOf(face);
		var oblique = fonts.oblique && (face == fonts.primary || !face.italic);
		var n = helder.engine.ui.flow.LazyText.collect(c, f.lazyItem[r], f.lazyStart[r], f.lazyEnd[r], false);
		if (n == 0) return true;
		var ids = helder.engine.ui.flow.LazyText.sIds;
		var xs = helder.engine.ui.flow.LazyText.sXs;
		var anyY = helder.engine.ui.flow.LazyText.sAnyY;
		var snapBase = snap ? Math.round(baseline) : baseline;
		var gx0 = x + xs[0], x0 = snap ? Math.floor(gx0 * 4 + 0.5 + 1e-3) / 4 : gx0;
		var base = snapBase;
		if (anyY) {
			var ry0 = helder.engine.ui.flow.LazyText.sYs[0];
			if (ry0 != 0) base = snap ? Math.round(baseline + ry0) : baseline + ry0;
		}
		var gxMax = x + helder.engine.ui.flow.LazyText.sMaxRx;
		var right = snap ? Math.floor(gxMax * 4 + 0.5 + 1e-3) / 4 : gxMax;
		var w = right - x0 + size;
		var p = new RunParagraph(w, size, w, 0, size, [{top: 0, baseline: 0, width: w, height: size, start: 0, end: n}]);
		var pFaces = p.faces, pIds = p.ids, pXs = p.xs, pDys = p.dys, pSizes = p.sizes, pObliques = p.obliques, pSpans = p.spans;
		pFaces.resize(n);
		pIds.resize(n);
		pXs.resize(n);
		pDys.resize(n);
		pSizes.resize(n);
		pObliques.resize(n);
		pSpans.resize(n);
		if (!anyY) {
			if (snap) {
				var xShift = x * 4 + 0.5 + 1e-3;
				for (k in 0...n) {
					pFaces[k] = face;
					pIds[k] = ids[k];
					pXs[k] = Math.floor(xShift + xs[k] * 4) * 0.25 - x0;
					pDys[k] = 0.0;
					pSizes[k] = size;
					pObliques[k] = oblique;
					pSpans[k] = -1;
				}
			} else {
				var dx = x - x0;
				for (k in 0...n) {
					pFaces[k] = face;
					pIds[k] = ids[k];
					pXs[k] = dx + xs[k];
					pDys[k] = 0.0;
					pSizes[k] = size;
					pObliques[k] = oblique;
					pSpans[k] = -1;
				}
			}
		} else {
			var ys = helder.engine.ui.flow.LazyText.sYs;
			for (k in 0...n) {
				var gx = x + xs[k];
				var px = snap ? Math.floor(gx * 4 + 0.5 + 1e-3) / 4 : gx;
				var ry = ys[k];
				var py = ry == 0 ? snapBase : (snap ? Math.round(baseline + ry) : baseline + ry);
				pFaces[k] = face;
				pIds[k] = ids[k];
				pXs[k] = px - x0;
				pDys[k] = py - base;
				pSizes[k] = size;
				pObliques[k] = oblique;
				pSpans[k] = -1;
			}
		}
		cache.map.set(r, new PlacedParagraph(p, x, baseline, snap, x0, base));
		canvas.text(p, x0, base, w, Left, color);
		return true;
	}

	// (shadows: the Canvas's, blurred on the GPU; its corners circular, of the radii across)
	public function outerShadow(x:Float, y:Float, w:Float, h:Float, radii:Null<Array<Float>>, color:Int, blur:Float, dx:Float, dy:Float, spread:Float):Bool {
		var c = corners(radii);
		canvas.shadow(x, y, w, h, c == null ? 0 : c.topLeft, color, blur, c, [dx, dy, spread]);
		return true;
	}

	// (a shape blurred, all of it)
	public function blurred(x:Float, y:Float, w:Float, h:Float, radii:Null<Array<Float>>, color:Int, blur:Float) {
		var c = corners(radii);
		canvas.shadow(x, y, w, h, c == null ? 0 : c.topLeft, color, blur, c);
	}

	public function innerShadow(x:Float, y:Float, w:Float, h:Float, radii:Null<Array<Float>>, color:Int, blur:Float, dx:Float, dy:Float, spread:Float):Bool {
		var c = corners(radii);
		canvas.insetShadow(x, y, w, h, c == null ? 0 : c.topLeft, color, blur, dx, dy, spread, c);
		return true;
	}

	static function corners(r:Null<Array<Float>>):Null<Corners>
		return r == null ? null : new Corners(r[0], r[2], r[4], r[6]);

	public function readPixels(out:Bytes, x:Int, y:Int, w:Int, h:Int)
		throw "UiPainter: no pixels to read";

	public function writePixels(rgba:Bytes, x:Int, y:Int, w:Int, h:Int, srcStride:Int = -1)
		throw "UiPainter: no pixels to write";

	public function snapshot():Bitmap
		throw "UiPainter: no pixels to read";

	// (a shadow's blur and the like: drawn on the CPU, then drawn here as an image)
	public function offscreen(width:Int, height:Int):Painter
		return new helder.engine.canvas.Canvas(width, height);

	static inline function colorOf(p:Paint):Color {
		var c = p.color;
		return p.alpha >= 1 ? c : (Math.round(c.a * p.alpha) << 24) | ((c : Int) & 0xFFFFFF);
	}

	static inline var RASTER_WHOLE = 2e6;
	static inline var RASTER_STEP = 512;

	// (drawn on the CPU over x0, y0, x1, y1 in the window's pixels, kept whole up to RASTER_WHOLE pixels else cut
	// to RASTER_STEP steps around what is seen so scrolling reuses the same raster, then drawn as an image)
	function raster(x0:Float, y0:Float, x1:Float, y1:Float, draw:helder.engine.canvas.Canvas->Void, key:String) {
		var k = pixels;
		if (m.isIdentity()) {
			if (x1 <= view[0] || y1 <= view[1] || x0 >= view[2] || y0 >= view[3]) return;
			if ((x1 - x0) * (y1 - y0) * k * k > RASTER_WHOLE) {
				x0 = Math.max(x0, Math.floor(view[0] / RASTER_STEP) * RASTER_STEP);
				y0 = Math.max(y0, Math.floor(view[1] / RASTER_STEP) * RASTER_STEP);
				x1 = Math.min(x1, Math.ceil(view[2] / RASTER_STEP) * RASTER_STEP);
				y1 = Math.min(y1, Math.ceil(view[3] / RASTER_STEP) * RASTER_STEP);
			}
		}
		var px0 = Math.floor(x0 * k), py0 = Math.floor(y0 * k);
		var w = Std.int(Math.ceil(x1 * k) - px0), h = Std.int(Math.ceil(y1 * k) - py0);
		if (w <= 0 || h <= 0 || w * h > 4096 * 4096) return;
		key += ' $k $px0 $py0 $w $h';
		var img = redrawn.get(key) ?? rastered.get(key);
		if (img == null) {
			var c = new helder.engine.canvas.Canvas(w, h);
			c.setTransform(k, 0, 0, k, -px0, -py0);
			draw(c);
			rasters++;
			rasterPixels += w * h;
			img = helder.web.image.Image.ofBitmap(c.snapshot());
		}
		redrawn.set(key, img);
		canvas.image(img, px0 / k, py0 / k, w / k, h / k, 0, 0, 1, 1, 0);
	}

	// (a fill along one axis over x, y, w, h: its row (across) or its column drawn at the window's pixels, then
	// drawn stretched as an image)
	function strip(x:Float, y:Float, w:Float, h:Float, paint:Paint, across:Bool) {
		var k = pixels, pw = across ? Std.int(Math.ceil(w * Math.abs(m.a) * k)) : 1, ph = across ? 1 : Std.int(Math.ceil(h * Math.abs(m.d) * k));
		if (pw <= 0 || ph <= 0 || pw > 16384 || ph > 16384) return;
		var key = 'strip $x $y $w $h $pw $ph ' + keyOfPaint(paint);
		var img = redrawn.get(key) ?? rastered.get(key);
		if (img == null) {
			var c = new helder.engine.canvas.Canvas(pw, ph);
			c.setTransform(pw / w, 0, 0, ph / h, -x * pw / w, -y * ph / h);
			var r = new Path();
			r.rect(x, y, w, h);
			c.fill(r, paint);
			img = helder.web.image.Image.ofBitmap(c.snapshot());
		}
		redrawn.set(key, img);
		canvas.image(img, x, y, w, h, 0, 0, 1, 1, 0);
	}

	// (what a path draws, as a key: its verbs and points)
	static function keyOf(p:Path):String {
		var b = new StringBuf();
		for (i in 0...p.verbCount) b.addChar(48 + p.verbs[i]);
		// (pointCount: the floats, two a point)
		for (i in 0...p.pointCount) {
			b.addChar(32);
			b.add(Math.round(p.points[i] * 64));
		}
		return b.toString();
	}

	// (what a paint draws with, as a key: its colour, a gradient's geometry and stops; another shader none: drawn each time)
	function keyOfPaint(p:Paint):String {
		var b = new StringBuf();
		b.add('|${p.color} ${p.alpha} ${p.blend != null}');
		var sh = p.shader;
		if (sh == null) return b.toString();
		inline function matrix(m:Matrix)
			b.add(' ${m.a} ${m.b} ${m.c} ${m.d} ${m.e} ${m.f}');
		if (Std.isOfType(sh, helder.engine.canvas.Gradient)) {
			var g:helder.engine.canvas.Gradient = cast sh;
			if (Std.isOfType(sh, helder.engine.canvas.Gradient.LinearGradient)) {
				var l:helder.engine.canvas.Gradient.LinearGradient = cast sh;
				b.add(' L${l.x0} ${l.y0} ${l.x1} ${l.y1}');
			} else if (Std.isOfType(sh, helder.engine.canvas.Gradient.RadialGradient)) {
				var r:helder.engine.canvas.Gradient.RadialGradient = cast sh;
				b.add(' R${r.x0} ${r.y0} ${r.r0} ${r.x1} ${r.y1} ${r.r1}');
			} else if (Std.isOfType(sh, helder.engine.canvas.Gradient.ConicGradient)) {
				var c:helder.engine.canvas.Gradient.ConicGradient = cast sh;
				b.add(' C${c.start} ${c.x} ${c.y}');
			} else return b.toString() + ' ?${Std.random(1 << 30)}';
			matrix(g.matrix);
			b.add(' ${g.spread} ${g.premultiplied}');
			for (i in 0...g.stopCount) b.add(' ${g.stopOffset(i)}:${g.stopColor(i)}');
		} else if (Std.isOfType(sh, helder.engine.canvas.Pattern)) {
			var t:helder.engine.canvas.Pattern = cast sh;
			b.add(' P${idOf(t.bitmap)} ${t.repeatX} ${t.repeatY} ${t.smooth} ${t.clamp}');
			matrix(t.matrix);
		} else return b.toString() + ' ?${Std.random(1 << 30)}';
		return b.toString();
	}

	// (a bitmap's number while it is drawn in each paint: a pattern's key)
	var ids = new ObjectMap<Bitmap, Int>();
	var nextId = 0;
	var idsFrom = 0;

	function idOf(b:Bitmap):Int {
		var id = ids.get(b);
		if (id == null) ids.set(b, id = nextId++);
		return id;
	}

	// (what a path's points cover: x0, y0, x1, y1)
	@:allow(helder.engine.ui.box.ClipMask) static function bounds(p:Path):Array<Float> {
		var x0 = Math.POSITIVE_INFINITY, y0 = Math.POSITIVE_INFINITY, x1 = Math.NEGATIVE_INFINITY, y1 = Math.NEGATIVE_INFINITY;
		var pts = p.points;
		var i = 0;
		while (i < p.pointCount) {
			var x = pts[i], y = pts[i + 1];
			if (x < x0) x0 = x;
			if (x > x1) x1 = x;
			if (y < y0) y0 = y;
			if (y > y1) y1 = y;
			i += 2;
		}
		return x0 > x1 ? [0, 0, 0, 0] : [x0, y0, x1, y1];
	}

	// (the subpath from verb `from` as a rectangle, its corners rounded: every
	// point on its bounds' sides, its lines along them, its curves from one
	// side to the next; null: another shape. A circle is a square rounded by
	// half its side.)
	static function shape(p:Path, from:Int):Null<Shape> {
		var verbs = p.verbs, pts = p.points, n = p.verbCount;
		if (from >= n || verbs[from] != Path.MOVE) return null;
		// (the subpath's verbs and its first point)
		var pi = 0;
		for (v in 0...from) pi += points(verbs[v]);
		var end = from + 1;
		while (end < n && verbs[end] != Path.MOVE) end++;
		var start = pi, count = 0;
		for (v in from...end) count += points(verbs[v]);
		if (count < 4) return null;
		var x0 = Math.POSITIVE_INFINITY, y0 = Math.POSITIVE_INFINITY, x1 = Math.NEGATIVE_INFINITY, y1 = Math.NEGATIVE_INFINITY;
		for (k in 0...count) {
			var x = pts[(start + k) * 2], y = pts[(start + k) * 2 + 1];
			if (x < x0) x0 = x;
			if (x > x1) x1 = x;
			if (y < y0) y0 = y;
			if (y > y1) y1 = y;
		}
		if (x1 - x0 <= 0 || y1 - y0 <= 0) return null;
		// (a thousandth of a pixel: a tall box's rounded corners are not on two sides at once)
		var e = 1e-3;
		// (each point's sides: 1 left, 2 top, 4 right, 8 bottom)
		inline function side(x:Float, y:Float):Int
			return (Math.abs(x - x0) <= e ? 1 : 0) | (Math.abs(y - y0) <= e ? 2 : 0) | (Math.abs(x - x1) <= e ? 4 : 0) | (Math.abs(y - y1) <= e ? 8 : 0);
		var tl = Math.POSITIVE_INFINITY, tr = Math.POSITIVE_INFINITY, br = Math.POSITIVE_INFINITY, bl = Math.POSITIVE_INFINITY;
		// (and down the sides)
		var ltl = tl, ltr = tl, lbr = tl, lbl = tl;
		var at = start, px = pts[start * 2], py = pts[start * 2 + 1];
		for (v in from...end) {
			var k = points(verbs[v]);
			for (j in 0...k) {
				var x = pts[(at + j) * 2], y = pts[(at + j) * 2 + 1], s = side(x, y);
				if (s == 0) return null;
				// (the corners' radii from where the sides' lines end, not from curves' control points)
				if (j < k - 1) continue;
				if (s & 2 != 0) {
					tl = Math.min(tl, x - x0);
					tr = Math.min(tr, x1 - x);
				}
				if (s & 8 != 0) {
					bl = Math.min(bl, x - x0);
					br = Math.min(br, x1 - x);
				}
				if (s & 1 != 0) {
					ltl = Math.min(ltl, y - y0);
					lbl = Math.min(lbl, y1 - y);
				}
				if (s & 4 != 0) {
					ltr = Math.min(ltr, y - y0);
					lbr = Math.min(lbr, y1 - y);
				}
			}
			switch verbs[v] {
				case Path.LINE:
					var x = pts[at * 2], y = pts[at * 2 + 1];
					if (Math.abs(x - px) > e && Math.abs(y - py) > e) return null;
					px = x;
					py = y;
				case Path.CUBIC | Path.QUAD:
					var x = pts[(at + k - 1) * 2], y = pts[(at + k - 1) * 2 + 1];
					// (a corner's curve: from one side to another, not along one)
					if (side(px, py) & side(x, y) != 0) return null;
					px = x;
					py = y;
				case _:
			}
			at += k;
		}
		// (the close: back along a side)
		var sx = pts[start * 2], sy = pts[start * 2 + 1];
		if (Math.abs(sx - px) > e && Math.abs(sy - py) > e) return null;
		// (curves' points carry float noise: radii to a millionth)
		inline function fin(v:Float):Float
			return v == Math.POSITIVE_INFINITY ? 0 : Math.round(v * 1e6) / 1e6;
		var c = new Corners(fin(tl), fin(tr), fin(br), fin(bl));
		var same = c.topLeft == c.topRight && c.topLeft == c.bottomRight && c.topLeft == c.bottomLeft;
		return {
			x: x0,
			y: y0,
			w: x1 - x0,
			h: y1 - y0,
			radius: same ? c.topLeft : Math.max(Math.max(c.topLeft, c.topRight), Math.max(c.bottomRight, c.bottomLeft)),
			corners: same ? null : c,
			// (half a pixel: a box of a fractional size rounded by 50%)
			elliptical: Math.abs(fin(ltl) - fin(tl)) > 0.5 || Math.abs(fin(ltr) - fin(tr)) > 0.5 || Math.abs(fin(lbr) - fin(br)) > 0.5 || Math.abs(fin(lbl) - fin(bl)) > 0.5,
			next: end < n ? end : -1
		};
	}

	static inline function points(verb:Int):Int
		return switch verb {
			case Path.MOVE | Path.LINE: 1;
			case Path.QUAD: 2;
			case Path.CUBIC: 3;
			case _: 0;
		}
}

@:structInit
private class Shape {
	public var x:Float;
	public var y:Float;
	public var w:Float;
	public var h:Float;
	public var radius:Float;
	public var elliptical:Bool;
	public var corners:Null<Corners>;
	public var next:Int;
}

private class LazyCache {
	public var epoch:Int;
	public final map = new haxe.ds.IntMap<PlacedParagraph>();

	public function new(epoch:Int)
		this.epoch = epoch;
}

// (a run's paragraph as drawn where it was placed: x, y and snap given, its first glyph's place)
private class PlacedParagraph {
	public final paragraph:RunParagraph;
	public final x:Float;
	public final y:Float;
	public final snap:Bool;
	public final x0:Float;
	public final base:Float;

	public function new(paragraph, x, y, snap, x0, base) {
		this.paragraph = paragraph;
		this.x = x;
		this.y = y;
		this.snap = snap;
		this.x0 = x0;
		this.base = base;
	}
}
