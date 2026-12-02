package helder.js.dom;

import helder.js.dom.Bind.*;

// Canvas 2D as a script sees it: a <canvas> element's width, height,
// getContext and toDataURL, CanvasRenderingContext2D, Path2D, ImageData,
// DOMMatrix, CanvasGradient, CanvasPattern and TextMetrics, each made from
// its helder.engine.dom class (WebBind)
@:access(helder.js.Builtins)
class Canvases {
	@:world.links("canvas")
	public static function setup() {
		WebBind.members(proto("HTMLCanvasElement"), helder.engine.dom.HTMLCanvasElement);
		// (an element's context's canvas: the element)
		Dom.register(x -> Std.isOfType(x, helder.engine.dom.canvas.Canvas.PixelCanvas) ? wrap((x : helder.engine.dom.canvas.Canvas.PixelCanvas).element) : null);
		WebBind.iface("DOMMatrix", null, helder.engine.dom.canvas.DOMMatrix);
		WebBind.iface("Path2D", null, helder.engine.dom.canvas.Path2D);
		WebBind.iface("ImageData", null, helder.engine.dom.canvas.ImageData);
		WebBind.iface("CanvasGradient", null, helder.engine.dom.canvas.CanvasGradient);
		WebBind.iface("CanvasPattern", null, helder.engine.dom.canvas.CanvasPattern);
		WebBind.iface("TextMetrics", null, helder.engine.dom.canvas.TextMetrics);
		WebBind.iface("CanvasRenderingContext2D", null, helder.engine.dom.canvas.CanvasRenderingContext2D);
		Builtins.publish();
	}
}
