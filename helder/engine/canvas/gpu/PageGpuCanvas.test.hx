package helder.engine.canvas.gpu;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.canvas.Blend;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Gradient;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.canvas.Stroke;
import helder.engine.canvas.Stroke.Cap;
import helder.tools.test.Test;

#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import helder.gfx.Device;
import helder.gfx.Surface;
#end

function tests() {
	describe("PageGpuCanvas", () -> {
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		test("fillRect, clipRect, clearRect, and lazy readPixels match CPU Canvas", () -> {
			var dev = Device.create(Surface.headless(32, 32));
			var gpu = new PageGpuCanvas(32, 32, dev);
			var cpu = new Canvas(32, 32);

			gpu.clear(0xFF102030);
			cpu.clear(0xFF102030);

			gpu.save();
			cpu.save();
			var clipPath = new Path();
			clipPath.rect(4, 4, 20, 20);
			gpu.clip(clipPath);
			cpu.clip(clipPath);
			gpu.fillRect(0, 0, 32, 32, Paint.solid(0xFFFF4020));
			cpu.fillRect(0, 0, 32, 32, Paint.solid(0xFFFF4020));
			gpu.restore();
			cpu.restore();

			gpu.clearRect(8, 8, 8, 8);
			cpu.clearRect(8, 8, 8, 8);

			var gpx = Bytes.alloc(32 * 32 * 4);
			var cpx = Bytes.alloc(32 * 32 * 4);
			gpu.readPixels(gpx, 0, 0, 32, 32);
			cpu.readPixels(cpx, 0, 0, 32, 32);

			// Outside clip: clear color
			equals(pxAt(gpx, 32, 2, 2), pxAt(cpx, 32, 2, 2));
			// Inside clip: fill color
			equals(pxAt(gpx, 32, 6, 6), pxAt(cpx, 32, 6, 6));
			// Inside clearRect: transparent black
			equals(pxAt(gpx, 32, 12, 12), [0, 0, 0, 0]);
			equals(pxAt(gpx, 32, 12, 12), pxAt(cpx, 32, 12, 12));

			gpu.dispose();
			dev.dispose();
		});

		test("stroked paths, circular arcs, and filled pie slices match CPU Canvas interior", () -> {
			var dev = Device.create(Surface.headless(64, 64));
			var gpu = new PageGpuCanvas(64, 64, dev);
			var cpu = new Canvas(64, 64);

			// Stroked line + quadratic curve
			var p = new Path();
			p.moveTo(4, 10);
			p.lineTo(56, 10);
			var st = new Stroke(6);
			gpu.stroke(p, st, Paint.solid(0xFF00CC44));
			cpu.stroke(p, st, Paint.solid(0xFF00CC44));

			// Stroked circular arc
			var a = new Path();
			a.arc(32, 40, 16, 0, Math.PI, false);
			gpu.stroke(a, new Stroke(4), Paint.solid(0xFF2266FF));
			cpu.stroke(a, new Stroke(4), Paint.solid(0xFF2266FF));

			// Filled pie slice
			var pie = new Path();
			pie.moveTo(32, 40);
			pie.arc(32, 40, 12, -Math.PI * 0.5, 0, false);
			gpu.fill(pie, Paint.solid(0xFFEE2288));
			cpu.fill(pie, Paint.solid(0xFFEE2288));

			var gpx = Bytes.alloc(64 * 64 * 4);
			var cpx = Bytes.alloc(64 * 64 * 4);
			gpu.readPixels(gpx, 0, 0, 64, 64);
			cpu.readPixels(cpx, 0, 0, 64, 64);

			// Center of horizontal stroke
			equals(pxAt(gpx, 64, 30, 10), pxAt(cpx, 64, 30, 10));
			// Bottom midpoint of stroked arc (32, 40 + 16 = 56)
			equals(pxAt(gpx, 64, 32, 56), pxAt(cpx, 64, 32, 56));
			// Interior of filled pie slice (top-right quadrant around center 32, 40)
			equals(pxAt(gpx, 64, 36, 36), pxAt(cpx, 64, 36, 36));
			// Outside shapes: transparent
			equals(pxAt(gpx, 64, 2, 2), [0, 0, 0, 0]);

			gpu.dispose();
			dev.dispose();
		});

		test("discs, rings, sectors and round caps are the CPU Canvas's within an edge's rounding", () -> {
			var dev = Device.create(Surface.headless(256, 256));
			function draw(c:Painter) {
				function arc(x:Float, y:Float, r:Float, from:Float, to:Float, pie = false):Path {
					var p = new Path();
					if (pie) p.moveTo(x, y);
					p.arc(x, y, r, from, to, false);
					return p;
				}
				var tau = Math.PI * 2, half = Paint.solid(0x803366CC), round = new Stroke(9);
				round.cap = Cap.round;
				c.fill(arc(20.3, 20.6, 3, 0, tau), half);
				c.stroke(arc(20.3, 20.6, 8, 0, tau), new Stroke(1.5), half);
				c.fill(arc(70, 40, 30, 0, tau), half);
				c.stroke(arc(180, 70, 60, 0, tau), new Stroke(5), half);
				c.stroke(arc(180, 70, 45, 0.4, 3.9), round, half);
				c.stroke(arc(180, 70, 30, 2, 2.3), new Stroke(6), half);
				c.fill(arc(60, 180, 50, 0.3, 5, true), half);
				c.fill(arc(180, 190, 50, 0.3, 2, true), half);
				c.fill(arc(180, 190, 40, 2.5, 4.5), half);
			}
			var gpu = new PageGpuCanvas(256, 256, dev), cpu = new Canvas(256, 256);
			draw(gpu);
			draw(cpu);
			equals(far(gpu, cpu, 256), 0);
			gpu.dispose();
			dev.dispose();
		});

		test("an overlay's clip is the draw's, kept and left", () -> {
			var dev = Device.create(Surface.headless(64, 64));
			function draw(c:Painter) {
				var ring = new Path(), small = new Path(), clip = new Path(), other = new Path();
				ring.rect(2, 2, 60, 60);
				ring.rect(20, 20, 12, 12);
				small.rect(22, 22, 6, 6);
				small.rect(24, 24, 2, 2);
				clip.rect(10.5, 10.5, 30, 30);
				other.rect(30.5, 2.5, 20, 50);
				c.save();
				c.clip(clip);
				c.fill(small, Paint.solid(0xFF00FF00), true);
				c.fill(ring, Paint.solid(0x80FF0000), true);
				c.fill(ring, Paint.solid(0x800000FF), true);
				c.restore();
				c.save();
				c.clip(other);
				c.fill(ring, Paint.solid(0x8000FF00), true);
				c.restore();
				c.fill(ring, Paint.solid(0x20FF00FF), true);
			}
			var gpu = new PageGpuCanvas(64, 64, dev), cpu = new Canvas(64, 64);
			draw(gpu);
			draw(cpu);
			equals(far(gpu, cpu, 64), 0);
			gpu.dispose();
			dev.dispose();
		});

		test("overlay fallback (gradient + even-odd) and CPU fallback (writePixels / blend) preserve painter order", () -> {
			var dev = Device.create(Surface.headless(32, 32));
			var gpu = new PageGpuCanvas(32, 32, dev);
			var cpu = new Canvas(32, 32);

			// GPU rect underneath
			gpu.fillRect(0, 0, 32, 32, Paint.solid(0xFF0000FF));
			cpu.fillRect(0, 0, 32, 32, Paint.solid(0xFF0000FF));

			// Overlay even-odd hole over it
			var ring = new Path();
			ring.rect(4, 4, 24, 24);
			ring.rect(10, 10, 12, 12);
			var grad = new LinearGradient(4, 0, 28, 0).addStop(0, 0xFFFF0000).addStop(1, 0xFF00FF00);
			gpu.fill(ring, Paint.shaded(grad), true);
			cpu.fill(ring, Paint.shaded(grad), true);

			// GPU rect on top of overlay
			gpu.fillRect(14, 14, 4, 4, Paint.solid(0xFFFFFFFF));
			cpu.fillRect(14, 14, 4, 4, Paint.solid(0xFFFFFFFF));

			var gpx = Bytes.alloc(32 * 32 * 4);
			var cpx = Bytes.alloc(32 * 32 * 4);
			gpu.readPixels(gpx, 0, 0, 32, 32);
			cpu.readPixels(cpx, 0, 0, 32, 32);

			// Background corner
			equals(pxAt(gpx, 32, 1, 1), [0, 0, 255, 255]);
			// Center white rect drawn after overlay
			equals(pxAt(gpx, 32, 16, 16), [255, 255, 255, 255]);
			// Hole area around center shows blue background
			equals(pxAt(gpx, 32, 11, 11), [0, 0, 255, 255]);
			// Left edge of gradient ring is reddish (within 2 units of CPU)
			var gl = pxAt(gpx, 32, 5, 16), cl = pxAt(cpx, 32, 5, 16);
			equals(Math.abs(gl[0] - cl[0]) <= 2 && Math.abs(gl[1] - cl[1]) <= 2 && Math.abs(gl[2] - cl[2]) <= 2, true);

			// Non-source-over blend triggers CPU fallback accurately, then full clear exits back to GPU mode
			var mult = Paint.solid(0xFF808080);
			mult.blend = Blend.multiply;
			gpu.fillRect(14, 14, 4, 4, mult);
			cpu.fillRect(14, 14, 4, 4, mult);
			gpu.readPixels(gpx, 0, 0, 32, 32);
			cpu.readPixels(cpx, 0, 0, 32, 32);
			equals(pxAt(gpx, 32, 16, 16), pxAt(cpx, 32, 16, 16));

			// Full clearRect exits CPU fallback cleanly
			gpu.clearRect(0, 0, 32, 32);
			gpu.fillRect(2, 2, 6, 6, Paint.solid(0xFF112233));
			gpu.readPixels(gpx, 0, 0, 32, 32);
			equals(pxAt(gpx, 32, 4, 4), [0x11, 0x22, 0x33, 255]);
			equals(pxAt(gpx, 32, 20, 20), [0, 0, 0, 0]);

			gpu.dispose();
			dev.dispose();
		});
		#end
	});
}

#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
// how many pixels' alpha is more than a slice's straight edge is off (its antialiasing lies outside it)
private function far(a:Painter, b:Painter, size:Int):Int {
	var x = Bytes.alloc(size * size * 4), y = Bytes.alloc(size * size * 4), n = 0;
	a.readPixels(x, 0, 0, size, size);
	b.readPixels(y, 0, 0, size, size);
	for (i in 0...size * size) if (Math.abs(x.get(i * 4 + 3) - y.get(i * 4 + 3)) > 100) n++;
	return n;
}

private function pxAt(buf:Bytes, w:Int, x:Int, y:Int):Array<Int> {
	var o = (y * w + x) * 4;
	return [buf.get(o), buf.get(o + 1), buf.get(o + 2), buf.get(o + 3)];
}
#end
