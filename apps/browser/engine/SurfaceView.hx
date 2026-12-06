package engine;

import helder.core.Bitmap;
import helder.core.Color;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.box.UiPainter;
import helder.web.image.Image;

private class SubSurface {
	public final fid:Int;
	public var x:Float;
	public var y:Float;
	public var w:Float;
	public var h:Float;
	public var sharedImg:Null<Image> = null;
	public var fallbackBmp:Null<Bitmap> = null;
	public var frameScale:Float = 1.0;
	public var bgColor:Color = Color.rgb(0xFFFFFF);

	public function new(fid:Int, x:Float, y:Float, w:Float, h:Float) {
		this.fid = fid;
		this.x = x;
		this.y = y;
		this.w = w;
		this.h = h;
	}
}

// ReplacedContent host that presents a zero-copy cross-process GPU shared texture
// (IOSurface / DXGI / dma-buf via Image.ofShared) 1:1 top-left anchored with clean
// clipping and background fill (zero aspect-ratio stretching during live resize),
// plus composited Out-of-Process Iframe (OOPIF) child surfaces in the same GPU pass.
class SurfaceView extends ReplacedContent {
	final sharedCache = new Map<String, Image>();
	final subSurfaces:Array<SubSurface> = [];
	final subById = new Map<Int, SubSurface>();
	var sharedImg:Null<Image> = null;
	var fallbackBmp:Null<Bitmap> = null;
	var frameScale:Float = 1.0;
	var bgColor:Color = Color.rgb(0xFFFFFF);
	var originX:Float = 0.0;
	var originY:Float = 0.0;

	public var onPaintFrame:Null<Void->Void> = null;
	public var onWheelEvent:Null<(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int) -> Bool> = null;

	public function new() {}

	function getOrCacheShared(handle:String, width:Int, height:Int):Image {
		var img = sharedCache.get(handle);
		if (img == null || img.width != width || img.height != height) {
			img = Image.ofShared(handle, width, height);
			sharedCache.set(handle, img);
			var count = 0;
			for (_ in sharedCache.keys()) count++;
			if (count > 24) {
				for (k in [for (k in sharedCache.keys()) k]) {
					if (k != handle) sharedCache.remove(k);
				}
			}
		}
		return img;
	}

	public function presentShared(handle:String, width:Int, height:Int, scale:Float, bg:Int) {
		if (handle == "" || width <= 0 || height <= 0) return;
		sharedImg = getOrCacheShared(handle, width, height);
		fallbackBmp = null;
		frameScale = scale > 0 ? scale : 1.0;
		bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	public function presentBitmap(bmp:Bitmap, scale:Float, bg:Int) {
		sharedImg = null;
		fallbackBmp = bmp;
		frameScale = scale > 0 ? scale : 1.0;
		bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	// ---- OOPIF sub-surfaces ----

	public function upsertSubSurface(fid:Int, x:Float, y:Float, w:Float, h:Float) {
		var s = subById.get(fid);
		if (s == null) {
			s = new SubSurface(fid, x, y, w, h);
			subById.set(fid, s);
			subSurfaces.push(s);
		} else {
			s.x = x;
			s.y = y;
			s.w = w;
			s.h = h;
		}
		repaint();
	}

	public function presentSubShared(fid:Int, handle:String, width:Int, height:Int, scale:Float, bg:Int) {
		var s = subById.get(fid);
		if (s == null || handle == "" || width <= 0 || height <= 0) return;
		s.sharedImg = getOrCacheShared(handle, width, height);
		s.fallbackBmp = null;
		s.frameScale = scale > 0 ? scale : 1.0;
		s.bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	public function presentSubBitmap(fid:Int, bmp:Bitmap, scale:Float, bg:Int) {
		var s = subById.get(fid);
		if (s == null) return;
		s.sharedImg = null;
		s.fallbackBmp = bmp;
		s.frameScale = scale > 0 ? scale : 1.0;
		s.bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	public function removeSubSurface(fid:Int) {
		var s = subById.get(fid);
		if (s == null) return;
		subById.remove(fid);
		subSurfaces.remove(s);
		repaint();
	}

	public function clearSubSurfaces() {
		if (subSurfaces.length == 0) return;
		subById.clear();
		subSurfaces.resize(0);
		repaint();
	}

	// Returns topmost OOPIF under viewport-local (lx, ly), or null for the main document.
	public function hitSubSurface(lx:Float, ly:Float):Null<{fid:Int, x:Float, y:Float}> {
		var i = subSurfaces.length;
		while (i-- > 0) {
			var s = subSurfaces[i];
			if (s.w > 0 && s.h > 0 && lx >= s.x && ly >= s.y && lx <= s.x + s.w && ly <= s.y + s.h) {
				return {fid: s.fid, x: lx - s.x, y: ly - s.y};
			}
		}
		return null;
	}

	public function setBackground(bg:Int) {
		bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	public function clear() {
		sharedImg = null;
		fallbackBmp = null;
		sharedCache.clear();
		subById.clear();
		subSurfaces.resize(0);
		repaint();
	}

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float):Void {
		originX = x;
		originY = y;
		if (w <= 0 || h <= 0) return;
		var ui = Std.downcast(p, UiPainter);
		if (ui != null && ui.canvas != null) {
			var c = ui.canvas;
			c.rect(x, y, w, h, 0, bgColor, 0, 0);
			c.pushClip(x, y, w, h, 0);
			if (sharedImg != null) {
				var dw = sharedImg.width / frameScale;
				var dh = sharedImg.height / frameScale;
				c.image(sharedImg, x, y, dw, dh, 0, 0, 1, 1, 0);
			} else if (fallbackBmp != null) {
				var dw = fallbackBmp.width / frameScale;
				var dh = fallbackBmp.height / frameScale;
				p.drawImage(fallbackBmp, 0, 0, fallbackBmp.width, fallbackBmp.height, x, y, dw, dh, PLAIN, false);
			}
			// Composite any Out-of-Process Iframe (OOPIF) surfaces directly on top
			for (s in subSurfaces) {
				if (s.w <= 0 || s.h <= 0) continue;
				var sx = x + s.x;
				var sy = y + s.y;
				c.pushClip(sx, sy, s.w, s.h, 0);
				c.rect(sx, sy, s.w, s.h, 0, s.bgColor, 0, 0);
				if (s.sharedImg != null) {
					c.image(s.sharedImg, sx, sy, s.sharedImg.width / s.frameScale, s.sharedImg.height / s.frameScale, 0, 0, 1, 1, 0);
				} else if (s.fallbackBmp != null) {
					p.drawImage(s.fallbackBmp, 0, 0, s.fallbackBmp.width, s.fallbackBmp.height, sx, sy, s.fallbackBmp.width / s.frameScale, s.fallbackBmp.height / s.frameScale, PLAIN, false);
				}
				c.popClip();
			}
			c.popClip();
		} else if (fallbackBmp != null) {
			var dw = fallbackBmp.width / frameScale;
			var dh = fallbackBmp.height / frameScale;
			p.drawImage(fallbackBmp, 0, 0, fallbackBmp.width, fallbackBmp.height, x, y, Math.min(w, dw), Math.min(h, dh), PLAIN, false);
		}
		if (onPaintFrame != null) onPaintFrame();
	}

	override public function wheel(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int):Bool {
		if (onWheelEvent == null) return false;
		return onWheelEvent(x - originX, y - originY, dx, dy, eased, mods, phase, momentum);
	}

	static final PLAIN = new Paint();
}
