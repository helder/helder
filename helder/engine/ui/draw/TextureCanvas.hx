package helder.engine.ui.draw;

import helder.gfx.Texture;
import helder.engine.ui.Canvas;
import helder.engine.ui.Corners;

// A Canvas that draws GPU textures (a <Scene>'s box, a sprite box, a part's
// shader): the Renderer, or a DisplayList replayed onto one
interface TextureCanvas extends Canvas {
	// a GPU texture at x, y, w x h (Renderer.gpuTexture)
	function gpuTexture(t:Texture, id:Int, x:Float, y:Float, w:Float, h:Float, radius:Float = 0.0, ?corners:Corners):Void;
	// what is drawn until popMask masked by mask's alpha over x, y, w, h (GPU destination-in)
	function pushMask(mask:helder.web.image.Image, x:Float, y:Float, w:Float, h:Float):Void;
	function popMask():Void;
	// what is drawn until popBlend composited with CSS mix-blend-mode (mode: -1 isolate, 0..15 blend)
	function pushBlend(mode:Int, alpha:Float, x:Float, y:Float, w:Float, h:Float):Void;
	function popBlend():Void;
	// a pass recorded before the frame's (Renderer.beforePass's f, an Encoder->Void)
	function pass(f:Any):Void;
	// a layer drawn here from its tiles, where it can be (Renderer's); false: replay it
	function layerTiles(l:Layer):Bool;
	// whether it keeps its frame from frame to frame, drawn into only where
	// it changed (a window's Renderer: Renderer.keep; Ui.paint's damage)
	function keeps():Bool;
	// what changed (d, in the UI's pixels), taken: rounded out to its own
	// pixels, all of it where what it kept is gone
	function damage(d:Damage):Void;
	// d's rectangle i drawn into next, -1: done
	function redraw(i:Int):Void;
}
