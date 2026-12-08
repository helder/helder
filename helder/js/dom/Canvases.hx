package helder.js.dom;

import helder.js.Lib.*;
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
		op(proto("HTMLCanvasElement"), "getContext", 1, (t, a) -> {
			var el = self(t, helder.engine.dom.HTMLCanvasElement);
			var kind = str(a[0]);
			if (kind == "webgpu") return WebGpu.getCanvasContext(el);
			var ctx = el.getContext(kind, a.length > 1 ? a[1] : null);
			return ctx == null ? null : wrap(ctx);
		});
		WebGpu.setup();
		// (an element's context's canvas: the element)
		Dom.register(x -> Std.isOfType(x, helder.engine.dom.canvas.Canvas.PixelCanvas) ? wrap((x : helder.engine.dom.canvas.Canvas.PixelCanvas).element) : null);
		Geometry.setupMatrix();
		var path2d = WebBind.iface("Path2D", null, helder.engine.dom.canvas.Path2D);
		WebBind.iface("ImageData", null, helder.engine.dom.canvas.ImageData);
		WebBind.iface("CanvasGradient", null, helder.engine.dom.canvas.CanvasGradient);
		var pattern = WebBind.iface("CanvasPattern", null, helder.engine.dom.canvas.CanvasPattern);
		WebBind.iface("TextMetrics", null, helder.engine.dom.canvas.TextMetrics);
		var ctx2d = WebBind.iface("CanvasRenderingContext2D", null, helder.engine.dom.canvas.CanvasRenderingContext2D);
		// Geometry §5.1 DOMMatrix2DInit validation for Canvas2D setTransform / addPath / pattern.setTransform
		op(ctx2d, "setTransform", 0, (t, a) -> {
			var ctx = self(t, helder.engine.dom.canvas.CanvasRenderingContext2D);
			if (a.length == 0 || (a.length == 1 && (absent(a[0]) || a[0] == null))) {
				ctx.setTransform();
			} else if (a.length >= 6 || (!isObject(a[0]) && a.length > 1)) {
				if (a.length < 6) return error("TypeError", "Failed to execute 'setTransform' on 'CanvasRenderingContext2D': 6 arguments required, but only " + a.length + " present.");
				ctx.setTransform(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5]));
			} else {
				var m = Geometry.validateAndFixup2D(a[0]);
				ctx.setTransform(m);
			}
			return undef();
		});
		op(path2d, "addPath", 1, (t, a) -> {
			var p = self(t, helder.engine.dom.canvas.Path2D);
			var other = of(a[0], helder.engine.dom.canvas.Path2D, "Path2D");
			if (a.length < 2 || absent(a[1]) || a[1] == null) p.addPath(other)
			else p.addPath(other, Geometry.validateAndFixup2D(a[1]));
			return undef();
		});
		op(pattern, "setTransform", 0, (t, a) -> {
			var p = self(t, helder.engine.dom.canvas.CanvasPattern);
			if (a.length == 0 || absent(a[0]) || a[0] == null) p.setTransform()
			else p.setTransform(Geometry.validateAndFixup2D(a[0]));
			return undef();
		});
		// (SVG text's box: its advance, its font's ascent and descent)
		var ctx:Null<helder.engine.dom.canvas.CanvasRenderingContext2D> = null;
		Frames.textSize = (font, text) -> {
			ctx ??= (cast Dom.document.createElement("canvas") : helder.engine.dom.HTMLCanvasElement).getContext("2d", null);
			ctx.font = font;
			var m = ctx.measureText(text);
			return [m.width, m.fontBoundingBoxAscent, m.fontBoundingBoxDescent];
		}
		Builtins.publish();
	}
}
