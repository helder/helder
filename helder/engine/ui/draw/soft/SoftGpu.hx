package helder.engine.ui.draw.soft;

import helder.gfx.Device;
import helder.gfx.Encoder;

// The soft canvas's GPU for the nodes drawn on one (GpuHost, -D helder.soft
// builds): a device on the CPU (helder.gfx.soft), headless; a node's pass
// runs at once (beforePass), or as the display list it was recorded into
// is replayed onto the canvas (SoftCanvas.pass), so that its texture is
// drawn when the canvas composites it (gpuTexture) right after
#if helder.soft
class SoftGpu {
	public final device:Device;
	public final canvas:SoftCanvas;
	public var scale(get, never):Float;
	public var frames(get, never):Int;

	var recording:Null<DisplayList> = null;

	// (as Renderer.passKey: another each frame and each recording)
	public var passKey(get, never):Int;

	var keyFrame = -1;
	var keyTake = 0;
	var key = 0;

	function get_passKey():Int {
		var t = recording == null ? -1 : recording.take;
		if (frames != keyFrame || t != keyTake) {
			keyFrame = frames;
			keyTake = t;
			key++;
		}
		return key;
	}

	public function new(canvas:SoftCanvas) {
		this.canvas = canvas;
		device = Device.create(helder.app.os.Surface.headless(1, 1));
	}

	inline function get_scale()
		return canvas.scale;

	inline function get_frames()
		return @:privateAccess canvas.frames;

	// the canvas's, through the display lists replayed onto it (as Renderer.of)
	public static function of(c:Null<helder.engine.ui.Canvas>):Null<SoftGpu> {
		var l = Std.downcast(c, DisplayList);
		if (l != null) {
			var g = of(l.target);
			if (g != null) g.recording = l;
			return g;
		}
		var s = Std.downcast(c, SoftCanvas);
		if (s == null) return null;
		var g = s.gpu();
		g.recording = null;
		return g;
	}

	public function beforePass(f:Encoder->Void)
		if (recording != null) recording.pass(f) else run(f);

	// f's passes, run now
	public function run(f:Encoder->Void) {
		var enc = device.beginFrame();
		if (enc == null) return;
		f(enc);
		device.endFrame();
	}
}
#end
