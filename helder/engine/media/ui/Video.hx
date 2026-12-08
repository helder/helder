package helder.engine.media.ui;

import helder.core.Bitmap;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.engine.media.MediaController;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxImages;
import helder.engine.ui.box.ImageDecodes;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.draw.Renderer;
import helder.engine.ui.draw.TextureCanvas;
import helder.web.media.Player;
import helder.web.media.video.VideoFrame;

// HTML's <video> in a window's document: bridges MediaController's native
// Player frames (via VideoTexture YUV->RGB GPU pass) into ReplacedContent,
// with poster fallback before the first frame, CSS object-fit, and 300x150
// default natural dimensions before metadata loads.
class Video extends ReplacedContent {
	static final PLAIN = new Paint();
	static var ids = 0;

	public final controller:MediaController;
	public var player(get, never):Null<Player>;

	final element:Element;
	final id = -(++ids) - 2000000;
	var texture:Null<VideoTexture> = null;
	var uploaded:Null<VideoFrame> = null;
	var softFrame:Null<VideoFrame> = null;
	var softBmp:Null<Bitmap> = null;
	var queued = -1;
	var box:Null<Box> = null;

	function new(el:Element) {
		element = el;
		controller = MediaController.getOrCreate(el);
		controller.onVisualSize = (w, h) -> {
			if (w > 0 && h > 0) resize(w, h);
		};
		controller.onVisualFrame = () -> repaint();
		controller.onDisposeVisual = () -> releaseTexture();
		controller.inView = inView;
		if (controller.videoWidth > 0 && controller.videoHeight > 0) {
			resize(controller.videoWidth, controller.videoHeight);
		} else {
			resize(300, 150);
		}
	}

	inline function get_player():Null<Player>
		return controller.player;

	// a <video> made (HtmlRenderer's factory): its content
	public static function attach(el:Element):Element {
		ensure(el);
		return el;
	}

	// Ensure el has a Video ReplacedContent attached and return it.
	public static function ensure(el:Element):Video {
		var existing = of(el);
		if (existing != null) return existing;
		var v = new Video(el);
		ReplacedContent.set(el, v);
		return v;
	}

	// the video an element shows (null: none)
	public static function of(el:Element):Null<Video>
		return Std.downcast(ReplacedContent.of(el), Video);

	// Associate the current layout Box so paint() can read CSS object-fit and poster image/svg.
	public function setBox(b:Box) {
		box = b;
		if (controller.videoWidth <= 0 && b.image != null && !ImageDecodes.pending(b.image) && b.image.width > 0 && b.image.height > 0) {
			resize(b.image.width, b.image.height);
		}
		controller.autoLoad();
	}

	public function play()
		controller.play();

	public function pause()
		controller.pause();

	// to t seconds (exact: the frame due then; else its keyframe, sooner)
	public function seek(t:Float, exact = true) {
		var p = controller.player;
		if (p == null) {
			controller.setCurrentTime(t);
			return;
		}
		p.seek(t, exact);
		controller.tick();
	}

	// (its box in the viewport or within half of it: one muted is not played past there)
	function inView():Bool {
		var page = helder.engine.ui.Page.of(element.ownerDocument), b = box;
		if (page == null || b == null) return true;
		var id = page.view.fragmentOf(b);
		if (id < 0) return true;
		var at = page.view.fragments.absolute(id), h = page.view.fragments.height(id), m = page.height / 2;
		// (fixed, or in a scroll container: where it is now not asked)
		var p:Null<Box> = b;
		while (p != null) {
			if (p.style.position == "fixed" || p.style.position == "sticky" || p.parent != null && p.parent.parent != null && p.style.scrolls) return true;
			p = p.parent;
		}
		return at.y < page.scrollY + page.height + m && at.y + h > page.scrollY - m;
	}

	function resolveFit():String {
		if (box != null && box.style != null) {
			var f = box.style.objectFit;
			if (f != null && f != "") return f;
		}
		return element.getAttribute("fit") ?? "contain";
	}

	public function paint(painter:Painter, x:Float, y:Float, width:Float, height:Float) {
		controller.sync();
		if (width <= 0 || height <= 0) return;

		var p = controller.player;
		var f = p == null ? null : p.shown;
		if (f != null) {
			var up = Std.downcast(painter, helder.engine.ui.box.UiPainter);
			if (up != null) {
				var canvas = up.canvas;
				var g = Std.downcast(canvas, TextureCanvas), r = Renderer.of(canvas);
				if (g != null && r != null) {
					controller.painted = f;
					if (texture == null) texture = new VideoTexture(r.device);
					// (shown at half its size or less: the next frames halved as they are decoded, where in memory)
					if (p.video != null && !p.video.reduced) p.video.reduced = p.video.width >= 2 * width * r.scale && p.video.height >= 2 * height * r.scale && resolveFit() != "none";
					var t = texture, rotation = p.video == null ? 0 : p.video.rotation;
					if (f != uploaded || t.target == null) {
						if (queued != r.passKey) {
							queued = r.passKey;
							if (!t.prepare(f, rotation)) {
								paintPoster(painter, x, y, width, height);
								return;
							}
							r.beforePass(t.record);
							uploaded = f;
						}
					}
					var c = t.target;
					if (c != null && t.width > 0 && t.height > 0) {
						paintGpuTexture(g, canvas, c, t.width, t.height, x, y, width, height, resolveFit());
						return;
					}
				}
			}
			// Software / CPU canvas fallback (e.g. Page.captureScreenshot, SoftCanvas, headless PNG)
			var bmp = toBitmap(f, p.video == null ? 0 : p.video.rotation);
			if (bmp != null) {
				controller.painted = f;
				paintBitmap(painter, bmp, x, y, width, height);
				return;
			}
		}

		paintPoster(painter, x, y, width, height);
	}

	function toBitmap(f:VideoFrame, rotation:Int):Null<Bitmap> {
		if (f == softFrame && softBmp != null) return softBmp;
		var raw = try f.pixels() catch (_:Dynamic) null;
		var w = f.width, h = f.height;
		if (raw == null || w <= 0 || h <= 0) return null;
		var deep = f.bits > 8;
		var cw = (w + 1) >> 1, ch = (h + 1) >> 1;
		var lumaBytes = w * h * (deep ? 2 : 1);
		if (raw.length < lumaBytes + cw * ch * (deep ? 4 : 2)) return null;
		var m = VideoTexture.matrix(f);
		var r0 = m[0].x, r2 = m[0].z, r3 = m[0].w;
		var g0 = m[1].x, g1 = m[1].y, g2 = m[1].z, g3 = m[1].w;
		var b0 = m[2].x, b1 = m[2].y, b3 = m[2].w;
		var scale = deep ? 1.0 / 65535.0 : 1.0 / 255.0;
		var turned = rotation == 90 || rotation == 270;
		var dw = turned ? h : w, dh = turned ? w : h;
		var out = haxe.io.Bytes.alloc(dw * dh * 4);
		for (y in 0...h) {
			var cy = y >> 1;
			var yRow = y * w;
			var cRow = lumaBytes + cy * cw * (deep ? 4 : 2);
			for (x in 0...w) {
				var cx = x >> 1;
				var yy:Float, cb:Float, cr:Float;
				if (deep) {
					var yi = (yRow + x) << 1;
					var ci = cRow + (cx << 2);
					yy = (raw.get(yi) | (raw.get(yi + 1) << 8)) * scale;
					cb = (raw.get(ci) | (raw.get(ci + 1) << 8)) * scale;
					cr = (raw.get(ci + 2) | (raw.get(ci + 3) << 8)) * scale;
				} else {
					var ci = cRow + (cx << 1);
					yy = raw.get(yRow + x) * scale;
					cb = raw.get(ci) * scale;
					cr = raw.get(ci + 1) * scale;
				}
				var rv = r0 * yy + r2 * cr + r3;
				var gv = g0 * yy + g1 * cb + g2 * cr + g3;
				var bv = b0 * yy + b1 * cb + b3;
				var ri = rv <= 0 ? 0 : rv >= 1 ? 255 : Std.int(rv * 255 + 0.5);
				var gi = gv <= 0 ? 0 : gv >= 1 ? 255 : Std.int(gv * 255 + 0.5);
				var bi = bv <= 0 ? 0 : bv >= 1 ? 255 : Std.int(bv * 255 + 0.5);
				var dx = switch rotation {
					case 90: h - 1 - y;
					case 180: w - 1 - x;
					case 270: y;
					case _: x;
				};
				var dy = switch rotation {
					case 90: x;
					case 180: h - 1 - y;
					case 270: w - 1 - x;
					case _: y;
				};
				var o = (dy * dw + dx) << 2;
				out.set(o, ri);
				out.set(o + 1, gi);
				out.set(o + 2, bi);
				out.set(o + 3, 255);
			}
		}
		softFrame = f;
		softBmp = new Bitmap(dw, dh, out);
		return softBmp;
	}

	function paintGpuTexture(g:TextureCanvas, canvas:helder.engine.ui.Canvas, tex:helder.gfx.Texture, iw:Float, ih:Float, x:Float, y:Float, width:Float, height:Float, fit:String) {
		var dw = width, dh = height;
		switch fit {
			case "fill":
				dw = width;
				dh = height;
			case "cover":
				var k = Math.max(width / iw, height / ih);
				dw = iw * k;
				dh = ih * k;
			case "none":
				dw = iw;
				dh = ih;
			case "scale-down":
				var k = Math.min(1.0, Math.min(width / iw, height / ih));
				dw = iw * k;
				dh = ih * k;
			case _: // "contain" (default for <video>)
				var k = Math.min(width / iw, height / ih);
				dw = iw * k;
				dh = ih * k;
		}
		var dx = x + (width - dw) * 0.5, dy = y + (height - dh) * 0.5;
		var cut = dw > width + 1e-6 || dh > height + 1e-6;
		if (cut) canvas.pushClip(x, y, width, height, 0);
		g.gpuTexture(tex, id, dx, dy, dw, dh);
		if (cut) canvas.popClip();
	}

	function paintPoster(painter:Painter, x:Float, y:Float, width:Float, height:Float) {
		var b = box;
		if (b == null) return;
		if (b.svg != null) {
			BoxImages.draw(b.svg, painter, x, y, width, height, 0xFF000000);
			return;
		}
		var img:Null<Bitmap> = b.image;
		if (img == null || ImageDecodes.pending(img) || img.width <= 0 || img.height <= 0) return;
		paintBitmap(painter, img, x, y, width, height);
	}

	function paintBitmap(painter:Painter, img:Bitmap, x:Float, y:Float, width:Float, height:Float) {
		var fit = resolveFit();
		if (fit == "fill" || fit == "") {
			painter.drawImage(img, 0, 0, img.width, img.height, x, y, width, height, PLAIN, true);
			return;
		}
		var iw:Float = img.width, ih:Float = img.height;
		var sc = switch fit {
			case "contain": Math.min(width / iw, height / ih);
			case "cover": Math.max(width / iw, height / ih);
			case "none": 1.0;
			case "scale-down": Math.min(1.0, Math.min(width / iw, height / ih));
			case _: 0.0;
		};
		if (sc <= 0) {
			painter.drawImage(img, 0, 0, img.width, img.height, x, y, width, height, PLAIN, true);
			return;
		}
		var rw = iw * sc, rh = ih * sc;
		var rx = x + (width - rw) * 0.5, ry = y + (height - rh) * 0.5;
		var sx = 0.0, sy = 0.0, sw = iw, sh = ih;
		var dx = rx, dy = ry, dw = rw, dh = rh;
		if (rw > width + 0.5) {
			sx = (x - rx) / sc;
			sw = width / sc;
			dx = x;
			dw = width;
		}
		if (rh > height + 0.5) {
			sy = (y - ry) / sc;
			sh = height / sc;
			dy = y;
			dh = height;
		}
		painter.drawImage(img, sx, sy, sw, sh, dx, dy, dw, dh, PLAIN, true);
	}

	function releaseTexture() {
		if (texture != null) {
			texture.dispose();
			texture = null;
		}
		uploaded = null;
		softFrame = null;
		softBmp = null;
		queued = -1;
		box = null;
		if (ReplacedContent.of(element) == this) {
			var wasQuiet = ReplacedContent.quiet;
			ReplacedContent.quiet = true;
			ReplacedContent.set(element, null);
			ReplacedContent.quiet = wasQuiet;
		}
	}

	// lets go of the player and its texture
	public function dispose() {
		controller.dispose();
		releaseTexture();
	}
}
