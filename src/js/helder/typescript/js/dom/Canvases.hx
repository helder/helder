package helder.typescript.js.dom;

import helder.typescript.js.dom.Bind.*;

// Canvas 2D as a script sees it: a <canvas> element's width, height,
// getContext and toDataURL, CanvasRenderingContext2D, Path2D, ImageData,
// DOMMatrix, CanvasGradient, CanvasPattern and TextMetrics, each made from
// its helder.dom class (WebBind)
@:access(helder.typescript.js.Builtins)
class Canvases {
	@:world.links("canvas")
	public static function setup() {
		WebBind.members(proto("HTMLCanvasElement"), helder.dom.HTMLCanvasElement);
		// (an element's context's canvas: the element)
		Dom.register(x -> Std.isOfType(x, helder.dom.canvas.Canvas.PixelCanvas) ? wrap((x : helder.dom.canvas.Canvas.PixelCanvas).element) : null);
		WebBind.iface("DOMMatrix", null, helder.dom.canvas.DOMMatrix);
		WebBind.iface("Path2D", null, helder.dom.canvas.Path2D);
		WebBind.iface("ImageData", null, helder.dom.canvas.ImageData);
		WebBind.iface("CanvasGradient", null, helder.dom.canvas.CanvasGradient);
		WebBind.iface("CanvasPattern", null, helder.dom.canvas.CanvasPattern);
		WebBind.iface("TextMetrics", null, helder.dom.canvas.TextMetrics);
		WebBind.iface("CanvasRenderingContext2D", null, helder.dom.canvas.CanvasRenderingContext2D);
		Builtins.publish();
	}
}
