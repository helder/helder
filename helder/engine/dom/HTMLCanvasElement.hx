package helder.engine.dom;

import helder.core.Bitmap;
import helder.engine.dom.canvas.Canvas;
import helder.engine.dom.canvas.CanvasRenderingContext2D;

// HTML's canvas element (4.12.5): a bitmap of its width and height
// attributes' size (300 by 150 by default) that its 2D context
// (getContext("2d"): helder.engine.dom.canvas's CanvasRenderingContext2D) draws
// on, shown as the element's replaced content; a width or height set
// clears it and resets its context, as the browser's. Drawn on, the page
// showing it is told (DocumentHost.canvasDrawn) once until it shows it.
@:allow(helder.engine.dom)
class HTMLCanvasElement extends Element {
	public var width(get, set):Int;
	public var height(get, set):Int;

	// (made by getContext alone: a program that never draws on a canvas links no 2D context nor rasterizer)
	var surface:Null<CanvasSurface> = null;
	var canvas:Null<Canvas> = null;
	// (drawn on since the page last showed it: told once)
	@:noCompletion public var drawn = false;

	function new(doc:Document, prefix:Null<String>)
		super(doc, "canvas", Namespaces.HTML, prefix, Tags.OTHER);

	function get_width():Int
		return size("width", 300);

	function set_width(v:Int):Int {
		setAttribute("width", Std.string(v));
		return v;
	}

	function get_height():Int
		return size("height", 150);

	function set_height(v:Int):Int {
		setAttribute("height", Std.string(v));
		return v;
	}

	// (a non-negative integer attribute, else its default)
	function size(name:String, def:Int):Int {
		final v = getAttribute(name);
		final n = v == null ? null : Std.parseInt(StringTools.trim(v));
		return n == null || n < 0 ? def : n;
	}

	// "2d" (any other: null, as the browser's for a kind it lacks)
	public function getContext(kind:String, ?options:Dynamic):Null<CanvasRenderingContext2D> {
		if (kind != "2d") return null;
		if (canvas == null) {
			helder.engine.ui.box.CanvasGpu.enable();
			final c = new helder.engine.dom.canvas.Canvas.PixelCanvas(width, height);
			c.onDraw = draw;
			c.element = this;
			canvas = c;
			surface = c;
		}
		return canvas.getContext(kind, options);
	}

	@:noCompletion public function pixelCanvas():Null<helder.engine.dom.canvas.Canvas.PixelCanvas>
		return Std.downcast(canvas, helder.engine.dom.canvas.Canvas.PixelCanvas);

	public function toDataURL(type = "image/png", ?quality:Float):String
		return (canvas ?? new helder.engine.dom.canvas.Canvas.PixelCanvas(width, height)).toDataURL(type, quality);

	// the pixels drawn (null: no context made yet, transparent)
	@:noCompletion public function bitmap():Null<Bitmap>
		return surface == null ? null : surface.bitmap();

	// present an externally rendered premultiplied RGBA8 bitmap directly onto this canvas
	@:noCompletion public function presentBitmap(bmp:Bitmap) {
		var bs = Std.downcast(surface, BitmapSurface);
		if (bs == null) {
			bs = new BitmapSurface(bmp);
			surface = bs;
			canvas = null;
		} else {
			bs.current = bmp;
		}
		drawn = false;
		draw();
	}

	function draw() {
		if (drawn) return;
		drawn = true;
		final doc = ownerDocument;
		if (doc != null && doc.host != null) doc.host.canvasDrawn(this);
	}

	override function attributeChangeSteps(localName:String, old:Null<String>, v:Null<String>, namespace:Null<String>) {
		if (namespace != null || surface == null || (localName != "width" && localName != "height")) return;
		// (resized, or set again: cleared, its context reset)
		surface.sized(width, height);
		draw();
	}
}

// (a canvas element's pixels, its context's: resized, read)
interface CanvasSurface {
	function sized(w:Int, h:Int):Void;
	function bitmap():Null<Bitmap>;
}

private class BitmapSurface implements CanvasSurface {
	public var current:Bitmap;

	public function new(bmp:Bitmap)
		current = bmp;

	public function sized(w:Int, h:Int) {}

	public function bitmap():Bitmap
		return current;
}
