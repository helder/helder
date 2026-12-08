package helder.engine.dom.canvas;

import haxe.io.Bytes;

// A canvas as skia-canvas's and @napi-rs/canvas's (and the browser's
// OffscreenCanvas): `new Canvas(width, height)`, its 2D context
// (getContext("2d"): CanvasRenderingContext2D, drawn by helder.engine.canvas on
// the CPU), its pixels as a file (toBuffer("png"), saveAs("out.jpg"),
// toDataURL()). Code written for the browser's Canvas 2D runs on it.
// Setting width or height clears it and resets its context, as the
// browser's.
@:typescript
class Canvas {
	public var width(get, set):Int;
	public var height(get, set):Int;

	@:noCompletion public var core(default, null):helder.engine.canvas.Painter;

	// what each canvas draws with: helder.engine.canvas's CPU back end unless a
	// back end set another (gpu.GpuCanvas.use(), web.WebCanvas.use())
	@:noCompletion public static var backend:(width:Int, height:Int) -> helder.engine.canvas.Painter = (w, h) -> new helder.engine.canvas.Canvas(w, h);
	// optional GPU back end for page <canvas> elements (installed by CanvasGpu.enable())
	@:noCompletion public static var pageBackend:Null<(width:Int, height:Int) -> Null<helder.engine.canvas.Painter>> = null;
	@:noCompletion public static var pageDispose:Null<helder.engine.canvas.Painter->Void> = null;
	var context:Null<CanvasRenderingContext2D> = null;
	// (every page drawn, recorded beside its pixels: toBuffer("pdf"), "svg"; not a document's <canvas>'s: PixelCanvas)
	@:noCompletion public final document = new helder.pdf.doc.Document();
	// (called as its context draws: a document's <canvas> shown again)
	@:noCompletion public var onDraw:Null<() -> Void> = null;

	public function new(width = 300, height = 150) {
		core = make(width, height);
	}

	function make(w:Int, h:Int):helder.engine.canvas.Painter
		return new helder.pdf.doc.Tee(backend(w, h), document.newPage(w, h));

	// a page after the others (a PDF's next; this canvas's pixels the new page's), its context
	public function newPage(?width:Int, ?height:Int):CanvasRenderingContext2D {
		core = make(width ?? core.width, height ?? core.height);
		var ctx = getContext("2d");
		ctx.attach(core);
		return ctx;
	}

	public var pageCount(get, never):Int;

	inline function get_pageCount()
		return document.pages.length;

	inline function get_width()
		return core.width;

	inline function get_height()
		return core.height;

	function set_width(v:Int):Int {
		resize(v, core.height);
		return v;
	}

	function set_height(v:Int):Int {
		resize(core.width, v);
		return v;
	}

	function resize(w:Int, h:Int) {
		// (a canvas resized starts its page again)
		if (document.pages.length > 0) document.pages.pop();
		core = make(w, h);
		if (context != null) context.attach(core);
	}

	// "2d" (any other: null, as the browser's for a kind it lacks)
	public function getContext(kind:String, ?options:Dynamic):Null<CanvasRenderingContext2D> {
		if (kind != "2d") return null;
		if (context == null) context = new CanvasRenderingContext2D(this);
		return context;
	}

	// the pixels as a file: "png", "jpg" or "jpeg" (also their MIME
	// types; quality 0 to 1 for JPEG, 0.92), or the drawing as vectors:
	// "pdf" (every page), "svg" (the last)
	public function toBuffer(format = "png", ?quality:Float):Bytes {
		var f = format.toLowerCase();
		if (StringTools.startsWith(f, "image/")) f = f.substr(6);
		if (StringTools.startsWith(f, ".")) f = f.substr(1);
		return switch f {
			case "png": helder.web.image.png.PngEncoder.encode(core.snapshot().straight(), width, height);
			case "jpg" | "jpeg": helder.web.image.jpeg.JpegEncoder.encode(core.snapshot().straight(), width, height, Std.int(Math.round((quality ?? 0.92) * 100)));
			case "raw": core.snapshot().straight();
			case "pdf": helder.pdf.doc.PdfWriter.write(document);
			case "svg": haxe.io.Bytes.ofString(helder.pdf.doc.SvgWriter.write(document.pages[document.pages.length - 1]));
			case _: throw new Path2D.DOMException("NotSupportedError", 'Canvas.toBuffer: "$format" is not a format helder writes (png, jpg, pdf, svg)');
		}
	}

	// the pixels written to a file, its format by its extension unless given
	public function saveAs(path:String, ?format:String, ?quality:Float) {
		var f = format ?? haxe.io.Path.extension(path);
		sys.io.File.saveBytes(path, toBuffer(f == "" ? "png" : f, quality));
	}

	public function toDataURL(type = "image/png", ?quality:Float):String {
		var f = type.toLowerCase();
		if (f != "image/jpeg" && f != "image/jpg") f = "image/png";
		return "data:" + f + ";base64," + haxe.crypto.Base64.encode(toBuffer(f, quality));
	}
}

// A document's <canvas>'s pixels (HTMLCanvasElement): nothing recorded, as
// an animation draws on it frame after frame
@:noCompletion class PixelCanvas extends Canvas implements helder.engine.dom.HTMLCanvasElement.CanvasSurface {
	// (the element it is the pixels of: its context's canvas, as a script sees it)
	public var element:Null<helder.engine.dom.Element> = null;
	public var gpuBacked(default, null) = false;

	override function make(w:Int, h:Int):helder.engine.canvas.Painter {
		if (Canvas.pageBackend != null) {
			var g = Canvas.pageBackend(w, h);
			if (g != null) {
				gpuBacked = true;
				return g;
			}
		}
		gpuBacked = false;
		return Canvas.backend(w, h);
	}

	override function resize(w:Int, h:Int) {
		if (gpuBacked && Canvas.pageDispose != null && core != null) Canvas.pageDispose(core);
		super.resize(w, h);
	}

	public function upgradeCore(next:helder.engine.canvas.Painter) {
		core = next;
		gpuBacked = true;
		if (context != null) context.swapCore(next);
	}

	public function sized(w:Int, h:Int)
		resize(w, h);

	public function bitmap():Null<helder.core.Bitmap>
		return gpuBacked ? null : core.snapshot();
}
