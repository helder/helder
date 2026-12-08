import helder.gfx.*;
import helder.core.*;

// The tests' scenes (GfxCheck, WebCheck): the triangle example, the cube
// example turned by ANGLE radians, or the instances, targets (msaa: its
// target multisampled), mips and
// formats examples at TIME seconds, the blend modes (Blending) the shaders' arrays (Palette) or cube and array textures (Layers)
class Scene {
	public static inline var ANGLE = 0.6;
	public static inline var TIME = 0.4;

	// the scene's frame: a pass recorded by the example
	public static function make(name:String, device:Device):Encoder->Void {
		if (name == "cube") {
			var cube = new Cube(device);
			return enc -> cube.draw(enc, ANGLE);
		}
		if (name == "instances") {
			var instances = new Instances(device);
			return enc -> instances.draw(enc, TIME);
		}
		if (name == "targets" || name == "msaa") {
			var targets = new Targets(device, name == "msaa" ? 4 : 1);
			return enc -> targets.draw(enc, TIME);
		}
		if (name == "mips") {
			var mips = new Mips(device);
			return enc -> mips.draw(enc, TIME);
		}
		if (name == "formats") {
			var formats = new Formats(device);
			return enc -> formats.draw(enc);
		}
		if (name == "blend") {
			var blending = new Blending(device);
			return enc -> blending.draw(enc);
		}
		if (name == "layers") {
			var layers = new Layers(device);
			return enc -> layers.draw(enc);
		}
		if (name == "palette") {
			var palette = new Palette(device);
			return enc -> palette.draw(enc);
		}
		var triangle = new Triangle(device);
		return enc -> triangle.draw(enc);
	}
}
