package helder.canvas;

import helder.dom.canvas.Image;

// helder.canvas's functions for TypeScript programs (helder/engine)

@:typescript
function loadImage(src:String):Image
	return helder.dom.canvas.Image.ImageLoader.load(src);

@:typescript
function useGpu():Void
	helder.canvas.gpu.Gpu.use();

@:typescript
function useWeb():Void
	helder.canvas.web.Web.use();
