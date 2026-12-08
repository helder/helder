package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.dom.HTMLCanvasElement.CanvasSurface;
import helder.gfx.Device;
import helder.gfx.Texture;

// A canvas element's pixels as a texture of the page's own device (WebGPU's
// context): composited where they are (CanvasGpu.paint), read back only
// where the page is drawn by something else (a screenshot's SoftCanvas).
class TextureSurface implements CanvasSurface {
	static var ids = -8000000;

	public var device(default, null):Null<Device> = null;
	public var texture(default, null):Null<Texture> = null;
	// (its number for the renderer: one a texture)
	public var id(default, null) = 0;
	public var width(default, null) = 0;
	public var height(default, null) = 0;
	// (its alpha ignored)
	public var opaque = true;

	public function show(device:Device, texture:Texture, width:Int, height:Int) {
		if (this.texture != texture) id = --ids;
		this.device = device;
		this.texture = texture;
		this.width = width;
		this.height = height;
	}

	// (before the page's pass) the texture as it is to be shown
	public function prepare() {}

	public function hide()
		texture = null;

	public function sized(w:Int, h:Int)
		hide();

	public function bitmap():Null<Bitmap>
		return null;

	// (a script took its picture: the next one starts empty)
	public function taken()
		prepare();

	// (for a script: what is drawn, shown yet or not)
	public function snapshot():Null<Bitmap>
		return bitmap() ?? read();

	public function read():Null<Bitmap>
		return shot(null);

	var framed:Null<Bitmap> = null;

	// (for a page drawn by the CPU: one bitmap every frame, its image made again)
	public function frame():Null<Bitmap>
		return framed = shot(framed);

	function shot(into:Null<Bitmap>):Null<Bitmap> {
		#if (helder.soft || target.name != "hxmc" || hxmc.target == "wasm32-wasi" || (helder.os == "linux" && hxmc.libc != "glibc"))
		return null;
		#else
		if (texture == null) return null;
		var b = into != null && into.width == width && into.height == height ? into : new Bitmap(width, height), px = b.pixels;
		device.frameInto(texture);
		if (device.beginFrame() != null) {
			device.readPixels(px);
			device.endFrame();
		}
		device.frameInto(null);
		if (opaque) for (i in 0...width * height) px.set(i * 4 + 3, 255);
		return b;
		#end
	}
}
