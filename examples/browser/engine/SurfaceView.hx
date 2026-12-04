package engine;

import helder.core.Bitmap;
import helder.core.Color;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.box.UiPainter;
import helder.web.image.Image;

// ReplacedContent host that presents a zero-copy cross-process GPU shared texture
// (IOSurface / DXGI / dma-buf via Image.ofShared) 1:1 top-left anchored with clean
// clipping and background fill (zero aspect-ratio stretching during live resize).
// Falls back to a Bitmap only when the platform has no GPU texture sharing.
class SurfaceView extends ReplacedContent {
	final sharedCache = new Map<String, Image>();
	var sharedImg:Null<Image> = null;
	var fallbackBmp:Null<Bitmap> = null;
	var frameScale:Float = 1.0;
	var bgColor:Color = Color.rgb(0xFFFFFF);
	var originX:Float = 0.0;
	var originY:Float = 0.0;

	public var onPaintFrame:Null<Void->Void> = null;
	public var onWheelEvent:Null<(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int) -> Bool> = null;

	public function new() {}

	public function presentShared(handle:String, width:Int, height:Int, scale:Float, bg:Int) {
		if (handle == "" || width <= 0 || height <= 0) return;
		var img = sharedCache.get(handle);
		if (img == null || img.width != width || img.height != height) {
			img = Image.ofShared(handle, width, height);
			sharedCache.set(handle, img);
			// Keep cache bounded as resize reallocates shared targets
			var count = 0;
			for (_ in sharedCache.keys()) count++;
			if (count > 12) {
				for (k in [for (k in sharedCache.keys()) k]) {
					if (k != handle) sharedCache.remove(k);
				}
			}
		}
		sharedImg = img;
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

	public function setBackground(bg:Int) {
		bgColor = bg != 0 ? bg : Color.rgb(0xFFFFFF);
		repaint();
	}

	public function clear() {
		sharedImg = null;
		fallbackBmp = null;
		sharedCache.clear();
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
			if (sharedImg != null) {
				var dw = sharedImg.width / frameScale;
				var dh = sharedImg.height / frameScale;
				c.pushClip(x, y, w, h, 0);
				c.image(sharedImg, x, y, dw, dh, 0, 0, 1, 1, 0);
				c.popClip();
			} else if (fallbackBmp != null) {
				var dw = fallbackBmp.width / frameScale;
				var dh = fallbackBmp.height / frameScale;
				c.pushClip(x, y, w, h, 0);
				p.drawImage(fallbackBmp, 0, 0, fallbackBmp.width, fallbackBmp.height, x, y, dw, dh, PLAIN, false);
				c.popClip();
			}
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
