import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.ui.HtmlOpen;
import helder.engine.ui.box.UiPainter;
import helder.engine.ui.draw.soft.SoftCanvas;

// What every tab draws with and loads from, warm from one to the next
@:access(helder.engine.ui.box.UiPainter)
class Shared {
	// (pixels decoded, and the frames a canvas keeps its copy of an image)
	static inline var PIXELS = 32 * 1024 * 1024;
	static inline var FRAMES = 4;

	public final net = new Net();
	public final fonts = new Fonts();
	public final canvas = new SoftCanvas();

	final images = new Map<String, {bytes:Null<Bytes>, bitmap:Null<Bitmap>}>();
	var last:Null<UiPainter> = null;
	final order:Array<String> = [];
	var pixels = 0;

	public function new() {
		HtmlOpen.use();
		canvas.groups = true;
		canvas.steps = true;
	}

	// a file decoded once
	public function image(url:String, bytes:Bytes):Null<Bitmap> {
		var e = images.get(url);
		if (e != null && e.bytes == bytes) return e.bitmap;
		var b = try helder.web.image.Image.decodeBitmap(bytes) catch (_:Dynamic) null;
		keep(url, bytes, b);
		return b;
	}

	public function keep(url:String, bytes:Null<Bytes>, bitmap:Null<Bitmap>) {
		if (images.exists(url)) drop(url);
		order.push(url);
		images.set(url, {bytes: bytes, bitmap: bitmap});
		pixels += area(bitmap);
	}

	function drop(url:String) {
		pixels -= area(images.get(url).bitmap);
		images.remove(url);
		order.remove(url);
	}

	static function area(b:Null<Bitmap>):Int
		return b == null ? 1024 : b.width * b.height;

	// a render done: what is past the limits let go
	public function trim() {
		while (pixels > PIXELS && order.length > 0) drop(order[0]);
		@:privateAccess canvas.evict(FRAMES);
		net.trim();
	}

	// a page's painter given what the last one's drew: its gradients, shadows and images
	public function lend(p:UiPainter) {
		if (last == null) return;
		for (k => v in last.redrawn) p.redrawn.set(k, v);
		for (k => v in last.drawn) p.drawn.set(k, v);
		// (numbers not given again: a raster kept by a bitmap's never meets another's)
		p.nextId = p.idsFrom = last.nextId;
		last = null;
	}

	public function take(p:UiPainter) {
		p.paragraphs.clear();
		p.oldParagraphs.clear();
		p.placed.clear();
		p.oldPlaced.clear();
		p.maskeds.clear();
		p.oldMaskeds.clear();
		last = p;
	}

	// (the data: URLs', which a view decodes itself)
	public function inlined():Map<String, Bitmap>
		return [for (u => e in images) if (e.bytes == null && e.bitmap != null) u => e.bitmap];
}
