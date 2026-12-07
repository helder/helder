package helder.engine.ui.draw;

import helder.core.math.Vec4;

import helder.gfx.Device;
import helder.gfx.PassDesc;
import helder.gfx.Surface;
import helder.web.image.Image;
import helder.tools.test.Choices;
import helder.tools.test.Gen;
import helder.tools.test.Test;
import helder.engine.ui.Style;

// The renderer's textures given back when the system wants memory (trim:
// helder.app.os.App.lowMemory, an iOS app gone to the background): an image
// not drawn in the last frame lets its texture go, one drawn keeps it, and
// one drawn again is uploaded again. What the compositor's frames show (a
// scroller's tiles, the images and opacity groups they were drawn from) is
// not freed while only the compositor draws it. A node drawn into a
// texture of its own, resized at random in frames whose walk runs again (a
// node entering under motion): the compositor never shows an undrawn
// texture of it. Opacity groups' textures kept from frame to frame: moved or
// faded, nothing drawn again; what they hold changed, drawn again; always
// the pixels a renderer that kept nothing draws
function tests() {
	describe("Renderer", () -> {
		// (natively: a headless device; a browser's needs WebGPU or WebGL2)
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		test("trim: what the last frame did not draw let go", () -> {
			var device = Device.create(Surface.headless(64, 64)), r = new Renderer(device);
			// (larger than a page's images: a texture each)
			var a = new Image(300, 300), b = new Image(300, 300);
			function frame(images:Array<Image>) {
				var enc = device.beginFrame();
				enc.beginPass(({colors: [{load: Clear, clear: new Vec4(1, 1, 1, 1)}]} : PassDesc));
				r.begin(64, 64);
				for (img in images)
					r.image(img, 0, 0, 32, 32, 0, 0, 1, 1, 0);
				r.end(enc);
				enc.endPass();
				device.endFrame();
			}
			var none = device.textureBytes;
			frame([a, b]);
			var both = device.textureBytes;
			var one = Std.int((both - none) / 2);
			assert(one >= 300 * 300 * 4, 'both uploaded: ${both - none} bytes');
			frame([a]);
			r.trim();
			equals(device.textureBytes, both - one);
			frame([a, b]);
			equals(device.textureBytes, both);
			device.dispose();
		});
		test("opacity groups: moved or faded not drawn again, changed drawn again", () -> {
			var f = new Frames(), img = new Image(8, 8, solid(255));
			function at(x:Float, y:Float, a:Float, color:Int)
				return f.draw(r -> {
					r.pushClip(0, 0, 64, 48, 0);
					r.pushGroup(a, x, y, 24, 24);
					r.rect(x, y, 16, 16, 3, color, 1, 0xFF000000);
					r.image(img, x + 8, y + 8, 12, 12, 0, 0, 1, 1, 0);
					r.popOpacity();
					r.popClip();
				});
			equals([at(4, 4, 0.5, 0xFFFF0000), at(9, 14, 0.5, 0xFFFF0000), at(9, 14, 0.25, 0xFFFF0000)], [1, 0, 0]);
			equals([at(9, 14, 0.25, 0xFF0000FF), at(9, 14, 0.25, 0xFF0000FF)], [1, 0]);
			// (its pixels written again into the texture the group read)
			img.replace(new Image(8, 8, solid(40)));
			equals([at(9, 14, 0.25, 0xFF0000FF), at(20, 14, 0.25, 0xFF0000FF)], [1, 0]);
			// (cut by its clip: another picture)
			equals(at(20, 40, 0.25, 0xFF0000FF), 1);
			f.dispose();
		});
		test("opacity groups: none for nothing, nor for one quad, drawn in place within its bounds", () -> {
			var f = new Frames();
			equals(f.draw(r -> {
				r.pushGroup(0.5, 0, 0, 64, 64);
				r.rect(100, 0, 10, 10, 0, 0xFF000000, 0, 0);
				r.popOpacity();
				r.pushGroup(0, 0, 0, 64, 64);
				r.rect(0, 0, 10, 10, 0, 0xFF000000, 0, 0);
				r.rect(0, 0, 10, 10, 0, 0xFF000000, 0, 0);
				r.popOpacity();
				r.pushGroup(0.5, 20, 20, 10, 10);
				r.rect(20, 20, 30, 10, 0, 0xFF000000, 0, 0);
				r.popOpacity();
			}), 0);
			equals([for (x in [5, 19, 25, 29, 30, 45]) Math.round(f.red(x, 25) / 10)], [26, 26, 13, 13, 26, 26]);
			equals(f.red(5, 5), 255);
			f.dispose();
		});
		test("opacity groups kept draw what a renderer that kept nothing does", () -> {
			var numbers = (c:Choices, n:Int) -> [for (_ in 0...n) c.draw(int(0, 40))];
			property((c:Choices) -> {seed: [for (_ in 0...3) numbers(c, 8)], steps: [for (_ in 0...6) numbers(c, 4)]}, v -> {
				var f = new Frames(), img = new Image(8, 8, solid(90)), seed = [for (s in v.seed) s.copy()];
				for (k in v.steps) {
					// (one of them changed, or where it is; the image at times)
					seed[k[0] % 3][k[1] % 8] = k[2];
					if (k[3] > 30) img.replace(new Image(8, 8, solid(k[3] * 6)));
					f.draw(r -> picture(r, seed, img));
				}
				f.dispose();
			}, {cases: 40});
		});
		test("GPU destination-in mask groups: alpha masking, retention, rotation, and empty skip", () -> {
			var f = new Frames();
			// 32x32 mask: left half alpha=255, middle strip alpha=128, right half alpha=0
			var mb = haxe.io.Bytes.alloc(32 * 32 * 4);
			for (y in 0...32) for (x in 0...32) {
				var a = x < 10 ? 255 : x < 20 ? 128 : 0, o = (y * 32 + x) * 4;
				mb.set(o, a);
				mb.set(o + 1, a);
				mb.set(o + 2, a);
				mb.set(o + 3, a);
			}
			var mask = Image.ofBitmap(new helder.core.Bitmap(32, 32, mb));
			function paintMask(color:Int, dx:Float):Int
				return f.draw(r -> {
					r.pushMask(mask, 8, 8, 32, 32);
					r.rect(8 + dx, 8, 32, 32, 0, color, 0, 0);
					r.popMask();
				});
			// First draw renders the masked group; second identical draw reuses retained texture
			equals([paintMask(0xFF0000FF, 0), paintMask(0xFF0000FF, 0)], [1, 0]);
			// Red channel on white background: left (blue, a=255 -> r=0), mid (blue*0.5 over white -> r~127), right (a=0 -> r=255), outside (r=255)
			equals(f.red(12, 20), 0);
			assert(Math.abs(f.red(22, 20) - 127) <= 2, 'mid alpha red=${f.red(22, 20)}');
			equals(f.red(34, 20), 255);
			equals(f.red(4, 20), 255);
			// Animated content inside masked group re-renders GPU group texture cleanly
			equals(paintMask(0xFF00FF00, 4), 1);
			equals(f.red(10, 20), 255); // shifted right by 4px -> left 4px is empty
			equals(f.red(14, 20), 0); // green has red=0, masked at a=255
			equals(f.red(34, 20), 255); // masked out by a=0
			// Empty masked group skips GPU pass
			equals(f.draw(r -> {
				r.pushMask(mask, 8, 8, 32, 32);
				r.popMask();
			}), 0);
			// Rotated mask zeroes pixels outside the rotated mask rectangle
			f.draw(r -> {
				r.pushTransform(0.70710678, 0.70710678, -0.70710678, 0.70710678, 32, 4);
				r.pushMask(mask, 0, 0, 32, 32);
				r.rect(-16, -16, 64, 64, 0, 0xFF0000FF, 0, 0);
				r.popMask();
				r.popTransform();
			});
			// Top-left corner (4, 4) is outside rotated mask -> must be white (255)
			equals(f.red(4, 4), 255);
			f.dispose();
		});
		test("rounded clip extending past viewport edge preserves on-screen rounded corners", () -> {
			var f = new Frames();
			// Tall container with border-top-left-radius & border-bottom-left-radius extending past bottom (y=10..120 in 64x64)
			f.draw(r -> {
				r.pushClip(10, 10, 54, 110, 12, new helder.engine.ui.Corners(12, 0, 0, 12));
				r.rect(10, 10, 54, 110, 0, 0xFF0000FF, 0, 0);
				r.popClip();
			});
			// Top-left corner (10, 10) is clipped outside the 12px arc -> white (255)
			equals(f.red(10, 10), 255);
			// Top-right corner (63, 10) has radius 0 -> blue (red=0)
			equals(f.red(63, 10), 0);
			// Interior (30, 30) -> blue (red=0)
			equals(f.red(30, 30), 0);

			// Rounded card partially scrolled off bottom (y=30..90 in 64x64) keeps top rounded corners
			f.draw(r -> {
				r.pushClip(8, 30, 48, 60, 12);
				r.rect(8, 30, 48, 60, 0, 0xFF0000FF, 0, 0);
				r.popClip();
			});
			equals(f.red(8, 30), 255);
			equals(f.red(55, 30), 255);
			equals(f.red(32, 48), 0);
			f.dispose();

			// Same check on SoftCanvas
			var soft = new helder.engine.ui.draw.soft.SoftCanvas();
			soft.begin(64, 64, 0xFFFFFFFF);
			soft.pushClip(10, 10, 54, 110, 12, new helder.engine.ui.Corners(12, 0, 0, 12));
			soft.rect(10, 10, 54, 110, 0, 0xFF0000FF, 0, 0);
			soft.popClip();
			var px = haxe.io.Bytes.alloc(64 * 64 * 4);
			soft.readPixels(px);
			equals(px.get((10 * 64 + 10) * 4), 255);
			equals(px.get((10 * 64 + 63) * 4), 0);
			equals(px.get((30 * 64 + 30) * 4), 0);
		});
		#end
	});
}

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
private function solid(v:Int) {
	var b = haxe.io.Bytes.alloc(8 * 8 * 4);
	b.fill(0, b.length, v);
	return b;
}

// (groups in groups, under a clip, a rounded one and a turn, each from its numbers: where, how faded, what it holds)
private function picture(r:Renderer, seed:Array<Array<Int>>, img:Image) {
	r.rect(0, 0, 64, 64, 0, 0xFFDDEEFF, 0, 0);
	for (s in seed) {
		var x = s[0] + 0.25 * (s[7] % 4), y = s[1] + 0.0, turned = s[6] > 30;
		if (turned) r.pushTransform(0.9, 0.3, -0.3, 0.9, 8, -4);
		r.pushClip(4, 4, 52, 50, s[5] % 3 * 8);
		r.pushGroup(s[2] / 40, x - 6, y - 6, 40, 40);
		if (s[3] > 4) r.rect(x, y, 20, 14, s[3] % 6, 0xFF2060C0, s[3] % 3, 0x80FF0000);
		if (s[3] > 12) r.shadow(x + 2, y + 2, 10, 10, 2, 0xA0000000, 4);
		r.pushGroup(s[4] / 40, x, y, 30, 30);
		if (s[4] > 8) r.image(img, x + 6, y + 6, 12, 12, 0, 0, 1, 1, 2);
		if (s[4] > 20) r.rect(x + 10, y + 9, 12, 12, 4, 0xC020A040, 0, 0);
		r.popOpacity();
		r.popOpacity();
		r.popClip();
		if (turned) r.popTransform();
	}
}

// Frames of 64 x 64 drawn by one renderer, each checked against one that kept nothing
private class Frames {
	final device = Device.create(Surface.headless(64, 64));
	final kept:Renderer;
	final pixels = haxe.io.Bytes.alloc(64 * 64 * 4);

	public function new() {
		kept = new Renderer(device);
		kept.groups = true;
	}

	// (how many groups' textures it drew into)
	public function draw(paint:Renderer->Void):Int {
		var fresh = new Renderer(device), expected = haxe.io.Bytes.alloc(pixels.length), before = kept.grouped;
		fresh.groups = true;
		frame(fresh, paint, expected);
		frame(kept, paint, pixels);
		assert(pixels.compare(expected) == 0, "the same pixels");
		return kept.grouped - before;
	}

	public function red(x:Int, y:Int):Int
		return pixels.get((y * 64 + x) * 4);

	function frame(r:Renderer, paint:Renderer->Void, out:haxe.io.Bytes) {
		var enc = device.beginFrame();
		r.begin(64, 64);
		paint(r);
		r.prepare(enc);
		enc.beginPass(({colors: [{load: Clear, clear: new Vec4(1, 1, 1, 1)}]} : PassDesc));
		r.end(enc);
		enc.endPass();
		device.readPixels(out);
		device.endFrame();
	}

	public function dispose()
		device.dispose();
}
#end
