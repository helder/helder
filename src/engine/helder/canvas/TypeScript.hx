package helder.canvas;

// helder.canvas for TypeScript programs (helder.typescript): the DOM's
// Canvas 2D (helder.dom.canvas), as skia-canvas and @napi-rs/canvas have
// it, so code written for the browser's canvas runs natively. Each class
// is the Haxe class `__haxe` names. useGpu() draws every canvas made after
// it on the GPU (helder.canvas.gpu), useWeb() by the browser's own canvas
// (helder.canvas.web, in a web build), the CPU back end otherwise.
@:typescript("helder/canvas")
@:typescript.classes(helder.dom.canvas.Canvas, helder.dom.canvas.CanvasRenderingContext2D, helder.dom.canvas.Path2D, helder.dom.canvas.CanvasGradient,
	helder.dom.canvas.CanvasPattern, helder.dom.canvas.ImageData, helder.dom.canvas.DOMMatrix, helder.dom.canvas.Image, helder.dom.canvas.TextMetrics,
	helder.dom.canvas.FontLibrary)
@:typescript.functions(loadImage = helder.dom.canvas.Image.ImageLoader.load, useGpu = helder.canvas.gpu.Gpu.use, useWeb = helder.canvas.web.Web.use)
@:build(helder.tsc.api.Manifest.build())
class TypeScript {}
