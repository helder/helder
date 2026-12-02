package helder.engine.canvas;

import helder.engine.dom.canvas.Image;

// helder.engine.canvas's functions for TypeScript programs (helder/engine)

@:typescript
function loadImage(src:String):Image
	return helder.engine.dom.canvas.Image.ImageLoader.load(src);

@:typescript
function useGpu():Void
	helder.engine.canvas.gpu.Gpu.use();

@:typescript
function useWeb():Void
	helder.engine.canvas.web.Web.use();
