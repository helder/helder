package helder.engine.ui.box;

import helder.engine.canvas.Painter;
import helder.engine.dom.HTMLCanvasElement;
#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import helder.engine.canvas.gpu.PageGpuCanvas;
import helder.engine.ui.draw.Renderer;
import helder.engine.ui.draw.TextureCanvas;
#end

// Bridges page <canvas> elements to GPU-batched rendering (PageGpuCanvas)
// when painted through UiPainter onto a hardware GPU Renderer. Linked only
// when HTMLCanvasElement.getContext("2d") is reached, keeping closed-world
// apps and standalone CPU canvas builds completely free of GPU canvas code.
class CanvasGpu {
	static var enabled = false;

	public static function enable() {
		if (enabled) return;
		enabled = true;
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		helder.engine.dom.canvas.Canvas.pageBackend = (w, h) -> {
			var d = UiPainter.lastDevice;
			if (d == null) return null;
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

	#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	static function paint(p:Painter, b:Box, x0:Float, y0:Float, bw:Float, bh:Float):Bool {
		var ui = Std.downcast((p : Dynamic), UiPainter);
		if (ui == null) return false;
		var el = Std.downcast(BoxTree.nodeOf(b), HTMLCanvasElement);
		if (el == null) return false;
		var pc = el.pixelCanvas();
		if (pc == null) return false;
		var g = Std.downcast(ui.canvas, TextureCanvas);
		var r = Renderer.of(ui.canvas);
		if (g == null || r == null) return false;
		PageGpuCanvas.activeDevice = r.device;
		var gpu = Std.downcast(pc.core, PageGpuCanvas);
		if (gpu == null) {
			// Lazily upgrade a CPU PixelCanvas (created before first GPU paint) to PageGpuCanvas
			var cpu = Std.downcast(pc.core, helder.engine.canvas.Canvas);
			if (cpu == null || cpu.saveCount != 0) return false;
			gpu = new PageGpuCanvas(pc.width, pc.height, r.device);
			var m = cpu.matrix;
			gpu.setTransform(m.a, m.b, m.c, m.d, m.e, m.f);
			gpu.initFromBitmap(cpu.bitmap);
			pc.upgradeCore(gpu);
		}
		var tex = gpu.bindDevice(r.device);
		r.beforePass(enc -> gpu.flush(enc));
		var fit = b.style.objectFit;
		var iw:Float = gpu.width, ih:Float = gpu.height;
		if (fit == "fill" || fit == "" || iw <= 0 || ih <= 0) {
			g.gpuTexture(tex, gpu.texId, x0, y0, bw, bh);
			return true;
		}
		var sc = switch fit {
			case "contain": Math.min(bw / iw, bh / ih);
			case "cover": Math.max(bw / iw, bh / ih);
			case "none": 1.0;
			case "scale-down": Math.min(1.0, Math.min(bw / iw, bh / ih));
			case _: 0.0;
		};
		if (sc <= 0) {
			g.gpuTexture(tex, gpu.texId, x0, y0, bw, bh);
			return true;
		}
		var rw = iw * sc, rh = ih * sc;
		var rx = x0 + (bw - rw) * 0.5, ry = y0 + (bh - rh) * 0.5;
		var cropped = rw > bw + 0.5 || rh > bh + 0.5;
		if (cropped) g.pushClip(x0, y0, bw, bh, 0);
		g.gpuTexture(tex, gpu.texId, rx, ry, rw, rh);
		if (cropped) g.popClip();
		return true;
	}
	#end
}
