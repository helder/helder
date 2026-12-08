package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.core.Color;
import helder.engine.canvas.Painter;
import helder.engine.dom.HTMLCanvasElement;
#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
import helder.engine.canvas.gpu.PageGpuCanvas;
import helder.engine.ui.draw.Renderer;
import helder.engine.ui.draw.TextureCanvas;
#end

// Bridges page <canvas> elements to GPU-batched rendering (PageGpuCanvas)
// when painted through UiPainter onto a hardware GPU Renderer, and shows the
// textures WebGPU draws on the same device (TextureSurface). Linked only
// when HTMLCanvasElement.getContext is reached, keeping closed-world
// apps and standalone CPU canvas builds completely free of GPU canvas code.
class CanvasGpu {
	static var enabled = false;

	public static function enable() {
		if (enabled) return;
		enabled = true;
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		helder.engine.dom.canvas.Canvas.pageBackend = (w, h) -> {
			var d = UiPainter.lastDevice;
			if (d == null || @:privateAccess d.disposed || w > d.maxTextureSize || h > d.maxTextureSize) return null;
			PageGpuCanvas.activeDevice = d;
			return new PageGpuCanvas(w, h, d);
		};
		helder.engine.dom.canvas.Canvas.pageDispose = p -> {
			var g = Std.downcast(p, PageGpuCanvas);
			if (g != null) g.dispose();
		};
		BoxPainter.paintCanvas = paint;
		#end
	}

	#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
	static function paint(p:Painter, b:Box, x0:Float, y0:Float, bw:Float, bh:Float):Bool {
		var ui = Std.downcast((p : Dynamic), UiPainter);
		if (ui == null) return false;
		var el = Std.downcast(BoxTree.nodeOf(b), HTMLCanvasElement);
		if (el == null) return false;
		var pc = el.pixelCanvas(), shown = Std.downcast(@:privateAccess el.surface, TextureSurface);
		if (pc == null && shown == null) return false;
		var g = Std.downcast(ui.canvas, TextureCanvas);
		var r = Renderer.of(ui.canvas);
		if (shown != null) {
			if (shown.texture == null) return true;
			if (g == null || r == null || r.device != shown.device) {
				shown.prepare();
				return read(b, shown.bitmap() ?? shown.frame(), ui);
			}
			r.beforePass(_ -> shown.prepare());
			fit(g, b, shown.width, shown.height, x0, y0, bw, bh, (x, y, w, h) -> {
				// (over black a premultiplied colour is as it is, whatever its alpha)
				if (shown.opaque) g.rect(x, y, w, h, 0, Color.BLACK, 0, Color.TRANSPARENT);
				g.gpuTexture(shown.texture, shown.id, x, y, w, h);
			});
			return true;
		}
		// (a screenshot's: drawn by the CPU, from the pixels read back)
		if (g == null || r == null) return pc.gpuBacked ? read(b, pc.core.snapshot(), ui) : false;
		PageGpuCanvas.activeDevice = r.device;
		var gpu = Std.downcast(pc.core, PageGpuCanvas);
		if (gpu == null) {
			// Lazily upgrade a CPU PixelCanvas (created before first GPU paint) to PageGpuCanvas
			var cpu = Std.downcast(pc.core, helder.engine.canvas.Canvas);
			if (cpu == null || cpu.saveCount != 0 || pc.width > r.device.maxTextureSize || pc.height > r.device.maxTextureSize) return false;
			gpu = new PageGpuCanvas(pc.width, pc.height, r.device);
			var m = cpu.matrix;
			gpu.setTransform(m.a, m.b, m.c, m.d, m.e, m.f);
			gpu.initFromBitmap(cpu.bitmap);
			pc.upgradeCore(gpu);
		}
		var tex = gpu.bindDevice(r.device);
		r.beforePass(enc -> gpu.flush(enc));
		fit(g, b, gpu.width, gpu.height, x0, y0, bw, bh, (x, y, w, h) -> g.gpuTexture(tex, gpu.texId, x, y, w, h));
		return true;
	}

	// (drawn as the box's image)
	static function read(b:Box, pixels:Null<Bitmap>, ?ui:UiPainter):Bool {
		if (pixels == null) return false;
		b.image = pixels;
		if (ui != null) ui.changed(pixels);
		return false;
	}

	// object-fit
	static function fit(g:TextureCanvas, b:Box, iw:Float, ih:Float, x0:Float, y0:Float, bw:Float, bh:Float, draw:(Float, Float, Float, Float) -> Void) {
		var fit = b.style.objectFit;
		if (fit == "fill" || fit == "" || iw <= 0 || ih <= 0) {
			draw(x0, y0, bw, bh);
			return;
		}
		var sc = switch fit {
			case "contain": Math.min(bw / iw, bh / ih);
			case "cover": Math.max(bw / iw, bh / ih);
			case "none": 1.0;
			case "scale-down": Math.min(1.0, Math.min(bw / iw, bh / ih));
			case _: 0.0;
		};
		if (sc <= 0) {
			draw(x0, y0, bw, bh);
			return;
		}
		var rw = iw * sc, rh = ih * sc;
		var rx = x0 + (bw - rw) * 0.5, ry = y0 + (bh - rh) * 0.5;
		var cropped = rw > bw + 0.5 || rh > bh + 0.5;
		if (cropped) g.pushClip(x0, y0, bw, bh, 0);
		draw(rx, ry, rw, rh);
		if (cropped) g.popClip();
	}
	#end
}
