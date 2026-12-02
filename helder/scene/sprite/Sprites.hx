package helder.scene.sprite;

import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.core.Color;
import helder.gfx.Device;
import helder.gfx.Encoder;
import helder.gfx.Texture;
import helder.engine.ui.box.ReplacedContent;
import helder.app.view.graph.Graph;

// <Sprites>: sprites drawn in a document, a <canvas> element whose
// content is a SpriteBatch: each frame it is drawn, onDraw fills the batch
// (begun at the canvas's size, y down), drawn into a texture of its size
// in pixels before the window's pass, over a clear of background. Drawn
// again each frame while animate is set, else when asked (redraw).
// onReady is called once with the batch, before the first onDraw: where a
// program adds its textures. Its size a canvas's (width and height, 300 x
// 150 by default); its pointer events the DOM's.
//
//   <Sprites width={320} height={240} animate onReady={b -> sheet = b.add(image)} onDraw={draw}/>
class Sprites {
	public static function Sprites(props:{
		?width:Int,
		?height:Int,
		?className:String,
		?animate:Bool,
		?density:Float,
		?background:Color,
		?onReady:SpriteBatch->Void,
		?onDraw:(SpriteBatch, Float, Float) -> Void,
		?ref:SpriteContent->Void
	}):Element {
		var c = new SpriteContent();
		if (props.animate != null) c.animate = props.animate;
		if (props.background != null) c.background = props.background;
		if (props.density != null) c.density = props.density;
		c.onReady = props.onReady;
		c.onDraw = props.onDraw;
		c.resize(props.width ?? 300, props.height ?? 150);
		var el:Element = cast helder.engine.ui.HtmlRenderer.element_canvas();
		if (props.className != null) el.setAttribute("class", props.className);
		ReplacedContent.set(el, c);
		Graph.onCleanup(() -> {
			ReplacedContent.set(el, null);
			c.dispose();
		});
		if (props.ref != null) props.ref(c);
		return el;
	}
}

// What <Sprites> shows in its <canvas> (ReplacedContent)
class SpriteContent extends ReplacedContent {
	public var animate = false;
	public var background:Color = Color.TRANSPARENT;
	public var onReady:Null<SpriteBatch->Void>;
	public var onDraw:Null<(batch:SpriteBatch, width:Float, height:Float) -> Void>;
	public var batch(default, null):Null<SpriteBatch>;
	// at most this many device pixels a point (0: the screen's), the texture stretched over its box
	public var density = 0.0;

	var device:Null<Device>;
	var color:Null<Texture>;
	final retired:Array<Texture> = [];
	final retiredAt:Array<Int> = [];
	var records = 0;
	var tw = 0;
	var th = 0;
	var queued = -1;
	final id = -(++ids) - 1000000;

	static var ids = 0;

	public function new() {}

	// asks for a frame (a change outside animate)
	public function redraw()
		repaint();

	public function paint(p:Painter, x:Float, y:Float, width:Float, height:Float) {
		var up = Std.downcast(p, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var canvas = up.canvas;
		var g = Std.downcast(canvas, helder.engine.ui.draw.TextureCanvas), r = helder.engine.ui.draw.GpuHost.of(canvas);
		if (g == null || r == null) return helder.engine.ui.draw.GpuPlaceholder.draw(canvas, x, y, width, height);
		if (animate) repaint();
		var k = density > 0 ? Math.min(1, density / r.scale) : 1;
		var pw = Std.int(Math.max(1, Math.round(width * r.scale * k))), ph = Std.int(Math.max(1, Math.round(height * r.scale * k)));
		var device = r.device, batch = this.batch;
		this.device = device;
		if (batch == null) {
			batch = this.batch = new SpriteBatch(device, RGBA8);
			if (onReady != null) onReady(batch);
		}
		var color = this.color;
		if (color == null || pw != tw || ph != th) {
			if (color != null) {
				retired.push(color);
				retiredAt.push(records);
			}
			color = this.color = device.createTexture({width: pw, height: ph, renderTarget: true});
			tw = pw;
			th = ph;
		}
		while (retired.length > 0 && records >= retiredAt[0] + 2) {
			var t = retired.shift();
			if (t != null) device.destroyTexture(t);
			retiredAt.shift();
		}
		batch.begin(width, height);
		if (onDraw != null) onDraw(batch, width, height);
		if (queued != r.passKey) {
			queued = r.passKey;
			r.beforePass(record);
		}
		g.gpuTexture(color, id, x, y, width, height);
	}

	function record(enc:Encoder) {
		records++;
		var c = color, b = batch;
		if (c == null || b == null) return;
		enc.beginPass({colors: [{load: Clear, clear: background.toVec4(), texture: c}]});
		b.flush(enc);
		enc.endPass();
	}

	public function dispose() {
		var device = this.device, color = this.color, batch = this.batch;
		if (device != null) {
			if (color != null) device.destroyTexture(color);
			for (t in retired)
				device.destroyTexture(t);
			retired.resize(0);
			retiredAt.resize(0);
			if (batch != null) batch.dispose();
		}
		this.color = null;
		this.batch = null;
	}
}
