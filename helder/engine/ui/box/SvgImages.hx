package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Paint;
import helder.engine.ui.svg.Svg;

// SVG images on the screen drawn once at the size and the pixels they are
// shown at, on the CPU, then as that image, as a browser rasters an SVG
// image: drawn as their paths, a sprite whose parts many elements show (as
// background images, Wikipedia's portal) made each path a raster of its own
// at each of them, each a texture (gigabytes, the window stalled). Kept by
// the last shown first within BUDGET bytes. A PDF's are its paths still.
class SvgImages {
	static inline var BUDGET = 64 * 1024 * 1024;
	static inline var MAX_ENTRIES = 512;
	static inline var MAX = 4096 * 4096;
	static final kept:Array<KeptSvg> = [];
	static final bySvg = new haxe.ds.ObjectMap<Svg, KeptSvg>();
	static var bytes = 0;

	// drop a superseded inline SVG from the raster cache immediately
	public static function drop(v:Null<Svg>) {
		if (v == null) return;
		bySvg.remove(v);
		var i = kept.length;
		while (--i >= 0) if (kept[i].svg == v) {
			var e = kept.splice(i, 1)[0];
			bytes -= e.w * e.h * 4;
		}
	}

	// a document closed: its inline ones
	public static function forget(doc:helder.engine.dom.Document) {
		var i = kept.length;
		while (--i >= 0) {
			var e = kept[i];
			if (@:privateAccess e.svg.source?.el.ownerDocument == doc) {
				kept.splice(i, 1);
				bySvg.remove(e.svg);
				bytes -= e.w * e.h * 4;
			}
		}
	}

	// (how many it drew on the CPU: tests)
	@:noCompletion public static var made(default, null) = 0;
	static final PLAIN = new Paint();

	// v drawn at x, y over w by h as an image at p's pixels; false: too large, drawn as its paths
	public static function draw(v:Svg, p:UiPainter, x:Float, y:Float, w:Float, h:Float, colour:Int):Bool {
		var k = p.pixels, pw = Math.ceil(w * k), ph = Math.ceil(h * k);
		if (pw <= 0 || ph <= 0 || pw * ph > MAX) return false;
		var e = bySvg.get(v);
		if (e != null && e.w == pw && e.h == ph && e.colour == colour) {
			p.drawImage(e.bitmap, 0, 0, pw, ph, x, y, w, h, PLAIN, true);
			return true;
		}
		var at = -1;
		for (i in 0...kept.length) {
			var ke = kept[i];
			if (ke.svg == v && ke.w == pw && ke.h == ph && ke.colour == colour) {
				at = i;
				break;
			}
		}
		e = at >= 0 ? kept.splice(at, 1)[0] : null;
		if (e == null) {
			var c = new Canvas(pw, ph);
			c.setTransform(pw / w, 0, 0, ph / h, 0, 0);
			v.paint(c, 0, 0, w, h, colour);
			e = {svg: v, w: pw, h: ph, colour: colour, bitmap: c.snapshot()};
			made++;
			bytes += pw * ph * 4;
		}
		kept.push(e);
		bySvg.set(v, e);
		while ((bytes > BUDGET || kept.length > MAX_ENTRIES) && kept.length > 1) {
			var old = kept.shift();
			if (bySvg.get(old.svg) == old) bySvg.remove(old.svg);
			bytes -= old.w * old.h * 4;
		}
		p.drawImage(e.bitmap, 0, 0, pw, ph, x, y, w, h, PLAIN, true);
		return true;
	}
}

@:structInit
private class KeptSvg {
	public var svg:Svg;
	public var w:Int;
	public var h:Int;
	public var colour:Int;
	public var bitmap:Bitmap;
}
