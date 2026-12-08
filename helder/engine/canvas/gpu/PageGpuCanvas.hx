package helder.engine.canvas.gpu;

import haxe.ds.ObjectMap;
import haxe.ds.Vector;
import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.Color;
import helder.core.math.Vec2;
import helder.core.math.Vec4;
import helder.engine.canvas.Blend.Blender;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Filter;
import helder.engine.canvas.Mask;
import helder.engine.canvas.Matrix;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.canvas.Stroke;
import helder.gfx.Blend;
import helder.gfx.Buffer;
import helder.gfx.Device;
import helder.gfx.Encoder;
import helder.gfx.Pipeline;
import helder.gfx.Sampler;
import helder.gfx.Texture;
import helder.gfx.shader.*;
import helder.gfx.shader.ShaderMath.*;

@:structInit @:publicFields class FastVert {
	var pos:Vec2;
	var color:Vec4;
	var edge:Vec2;
}

@:structInit @:publicFields class FastVaryings {
	var pos:Vec4;
	var pixel:Vec2;
	var color:Vec4;
	var edge:Vec2;
}

@:structInit @:publicFields class FastView {
	var size:Vec4;
	var clip:Vec4;
}

@:structInit @:publicFields class BlitVert {
	var pos:Vec2;
	var uv:Vec2;
}

@:structInit @:publicFields class BlitVaryings {
	var pos:Vec4;
	var pixel:Vec2;
	var uv:Vec2;
}

@:structInit @:publicFields class BlitView {
	var size:Vec4;
	var clip:Vec4;
}

private final FastCanvasShader = shader({
	vertex: function(v:FastVert, p:{view:FastView}):FastVaryings
		return {
			pos: position(vec4(v.pos.x / p.view.size.x * 2 - 1, 1 - v.pos.y / p.view.size.y * 2, 0, 1)),
			pixel: v.pos,
			color: v.color,
			edge: v.edge
		},
	fragment: function(i:FastVaryings, p:{view:FastView}):Vec4 {
		var hw = i.edge.y;
		var cov = clamp(hw + 0.5 - abs(i.edge.x), 0.0, min(1.0, hw * 2.0));
		var cx = clamp(min(i.pixel.x - p.view.clip.x, p.view.clip.z - i.pixel.x) + 0.5, 0.0, 1.0);
		var cy = clamp(min(i.pixel.y - p.view.clip.y, p.view.clip.w - i.pixel.y) + 0.5, 0.0, 1.0);
		return i.color * (cov * cx * cy);
	}
});

private final FastBlitShader = shader({
	vertex: function(v:BlitVert, p:{view:BlitView}):BlitVaryings
		return {
			pos: position(vec4(v.pos.x / p.view.size.x * 2 - 1, 1 - v.pos.y / p.view.size.y * 2, 0, 1)),
			pixel: v.pos,
			uv: v.uv
		},
	fragment: function(i:BlitVaryings, p:{view:BlitView, image:Texture2D}):Vec4 {
		var cx = clamp(min(i.pixel.x - p.view.clip.x, p.view.clip.z - i.pixel.x) + 0.5, 0.0, 1.0);
		var cy = clamp(min(i.pixel.y - p.view.clip.y, p.view.clip.w - i.pixel.y) + 0.5, 0.0, 1.0);
		return sample(p.image, i.uv) * (p.view.size.z * cx * cy);
	}
});

private class GpuShared {
	public final device:Device;
	public final triPipe:Pipeline;
	public final clearPipe:Pipeline;
	public final blitPremulPipe:Pipeline;
	public final blitOpaquePipe:Pipeline;
	public final linear:Sampler;
	public final nearest:Sampler;
	public var indices:Buffer;
	public var indexQuads = 0;

	public function new(d:Device) {
		device = d;
		var p = FastCanvasShader.pipeline({blend: Premultiplied});
		p.colorFormat = RGBA8;
		triPipe = d.createPipeline(p);
		var cp = FastCanvasShader.pipeline({blend: Opaque});
		cp.colorFormat = RGBA8;
		clearPipe = d.createPipeline(cp);
		var bp = FastBlitShader.pipeline({blend: Premultiplied});
		bp.colorFormat = RGBA8;
		blitPremulPipe = d.createPipeline(bp);
		var bo = FastBlitShader.pipeline({blend: Opaque});
		bo.colorFormat = RGBA8;
		blitOpaquePipe = d.createPipeline(bo);
		linear = d.createSampler({filter: Linear, wrap: Clamp});
		nearest = d.createSampler({filter: Nearest, wrap: Clamp});
		indices = d.createBuffer({size: 24, usage: Index, data: Bytes.alloc(24)});
		ensureQuads(256);
	}

	public function ensureQuads(quads:Int) {
		if (quads <= indexQuads) return;
		var n = indexQuads < 256 ? 256 : indexQuads;
		while (n < quads) n <<= 1;
		var ib = Bytes.alloc(n * 24);
		var o = 0;
		for (q in 0...n) {
			var v = q << 2;
			ib.setInt32(o, v);
			ib.setInt32(o + 4, v + 1);
			ib.setInt32(o + 8, v + 2);
			ib.setInt32(o + 12, v);
			ib.setInt32(o + 16, v + 2);
			ib.setInt32(o + 20, v + 3);
			o += 24;
		}
		device.destroyBuffer(indices);
		indices = device.createBuffer({size: ib.length, usage: Index, data: ib});
		indexQuads = n;
	}
}

private class PageGpuState {
	public final matrix = new Matrix();
	public var clipX0 = 0.0;
	public var clipY0 = 0.0;
	public var clipX1 = 0.0;
	public var clipY1 = 0.0;
	public var maskClip = false;
	public var layer = false;

	public function new() {}

	public function reset(w:Int, h:Int) {
		matrix.identity();
		clipX0 = 0;
		clipY0 = 0;
		clipX1 = w;
		clipY1 = h;
		maskClip = false;
		layer = false;
	}

	public function inherit(p:PageGpuState) {
		matrix.copyFrom(p.matrix);
		clipX0 = p.clipX0;
		clipY0 = p.clipY0;
		clipX1 = p.clipX1;
		clipY1 = p.clipY1;
		maskClip = p.maskClip;
		layer = false;
	}
}

// Single-pass GPU-batched 2D Painter for page <canvas> elements hosted on a
// hardware GPU Renderer: strokes, arcs, pie slices, rects, and convex fills
// tessellate directly into one flat vertex buffer with analytic AA and draw
// in a single GPU render pass inside Renderer.beforePass, displayed directly
// via TextureCanvas.gpuTexture with zero per-frame CPU readback. Source-over
// text/gradients/complex paths rasterize into a tight-bounded scratch overlay
// composited in painter's order (still zero readback); blend modes, non-rect
// clips, and layers fall back cleanly to CPU Canvas, and snapshot()/readPixels()
// flush and read back lazily via Device.frameInto.
class PageGpuCanvas implements Painter {
	static final sharedMap = new ObjectMap<Device, GpuShared>();
	static var nextTexId = 0;

	public static var activeDevice:Null<Device> = null;

	public var width(default, null):Int;
	public var height(default, null):Int;
	public var matrix(get, never):Matrix;
	public var saveCount(get, never):Int;

	public final texId:Int;
	public var device(default, null):Null<Device> = null;
	public var target(default, null):Null<Texture> = null;
	var targetInitialized = false;

	var vbuf:Null<Buffer> = null;
	var vcap = 0;
	var bbuf:Null<Buffer> = null;
	var bcap = 0;

	// Vertex scratch (32 bytes/vert, 128 bytes/quad)
	var vertBuf = Bytes.alloc(128 * 256);
	var quadCount = 0;
	// Current draw color & edge AA parameters for emitBand()
	var curR = 0.0;
	var curG = 0.0;
	var curB = 0.0;
	var curA = 0.0;
	var curE0 = 0.0;
	var curE1 = 0.0;
	var curHw = 1000.0;

	// Blit quad scratch (16 bytes/vert, 64 bytes/quad)
	var blitBuf = Bytes.alloc(64 * 16);
	var blitCount = 0;

	// Command list (flat arrays, zero per-draw allocation)
	static inline var CMD_TRIS = 0;
	static inline var CMD_CLEAR_RECT = 1;
	static inline var CMD_BLIT = 2;

	final cmdKind:Array<Int> = [];
	final cmdStart:Array<Int> = [];
	final cmdCount:Array<Int> = [];
	final cmdClip:Array<Float> = [];
	final cmdAlpha:Array<Float> = [];
	final cmdBmp:Array<Null<Bitmap>> = [];
	var cmdLen = 0;

	var pendingClear = true;
	var clearR = 0.0;
	var clearG = 0.0;
	var clearB = 0.0;
	var clearA = 0.0;
	var gpuDirty = true;
	var hasGpuContent = false;

	// Per-frame temporary textures destroyed after flush
	final tempTextures:Array<Texture> = [];
	// Persistent reusable overlay texture for CPU-fallback draws
	var ovTex:Null<Texture> = null;
	var ovTexW = 0;
	var ovTexH = 0;
	// Reusable readback bitmap
	var readback:Null<Bitmap> = null;

	// CPU scratch canvas for source-over complex draws (text, gradients, non-convex fills)
	var overlay:Null<Canvas> = null;
	var ovDirty = false;
	var ovX0 = 0;
	var ovY0 = 0;
	var ovX1 = 0;
	var ovY1 = 0;

	// Full CPU fallback mode (for blend modes, saveLayer, non-rect clip, putImageData)
	var cpu:Null<Canvas> = null;
	var cpuMode = false;
	var cpuDirty = false;
	var layerDepth = 0;

	final states:Array<PageGpuState> = [];
	var depth = 0;
	var state:PageGpuState;
	final uniforms = Bytes.alloc(32);
	final rectBuf = new Vector<Float>(4);
	final flatX:Array<Float> = [];
	final flatY:Array<Float> = [];
	final flatStart:Array<Int> = [];
	final flatClosed:Array<Bool> = [];
	var flatSubpaths = 0;
	final scratch = new Path();
	final polySink:PolySink;

	public function new(width:Int, height:Int, ?device:Device) {
		if (width < 1) width = 1;
		if (height < 1) height = 1;
		this.width = width;
		this.height = height;
		this.device = device ?? activeDevice;
		texId = -(++nextTexId) - 7000000;
		state = new PageGpuState();
		state.reset(width, height);
		states.push(state);
		polySink = new PolySink(this);
	}

	public function initFromBitmap(b:Bitmap) {
		if (b.width != width || b.height != height) return;
		var copy = new Bitmap(width, height, b.pixels.sub(0, b.pixels.length));
		pendingClear = true;
		clearR = clearG = clearB = clearA = 0;
		quadCount = 0;
		blitCount = 0;
		cmdLen = 0;
		pushBlitQuad(0, 0, width, height, 0, 0, 1, 1, copy, 1.0, true, false);
		gpuDirty = true;
	}

	inline function get_matrix():Matrix
		return cpuMode && cpu != null ? cpu.matrix : state.matrix;

	inline function get_saveCount():Int
		return depth;

	// ---- state stack

	public function save() {
		depth++;
		if (states.length <= depth) states.push(new PageGpuState());
		states[depth].inherit(state);
		state = states[depth];
		if (cpuMode && cpu != null) cpu.save();
	}

	public function saveLayer(alpha = 1.0, ?blend:Blender, ?mask:Mask, ?filter:Filter) {
		enterCpuMode();
		depth++;
		if (states.length <= depth) states.push(new PageGpuState());
		states[depth].inherit(state);
		states[depth].layer = true;
		state = states[depth];
		layerDepth++;
		cpu.saveLayer(alpha, blend, mask, filter);
	}

	public function restore() {
		if (depth == 0) return;
		var wasLayer = state.layer;
		depth--;
		state = states[depth];
		if (wasLayer) layerDepth--;
		if (cpuMode && cpu != null) {
			cpu.restore();
			cpuDirty = true;
		}
	}

	public function restoreToCount(count:Int) {
		while (depth > count) restore();
	}

	public function translate(x:Float, y:Float) {
		state.matrix.translate(x, y);
		if (cpuMode && cpu != null) cpu.translate(x, y);
	}

	public function scale(x:Float, y:Float) {
		state.matrix.scale(x, y);
		if (cpuMode && cpu != null) cpu.scale(x, y);
	}

	public function rotate(angle:Float) {
		state.matrix.rotate(angle);
		if (cpuMode && cpu != null) cpu.rotate(angle);
	}

	public function transform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		state.matrix.transform(a, b, c, d, e, f);
		if (cpuMode && cpu != null) cpu.transform(a, b, c, d, e, f);
	}

	public function setTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		state.matrix.set(a, b, c, d, e, f);
		if (cpuMode && cpu != null) cpu.setTransform(a, b, c, d, e, f);
	}

	public function resetTransform() {
		state.matrix.identity();
		if (cpuMode && cpu != null) cpu.resetTransform();
	}

	// ---- clip

	public function clip(path:Path, evenOdd = false) {
		if (!cpuMode && !state.maskClip && state.matrix.b == 0 && state.matrix.c == 0 && path.asRect(rectBuf)) {
			clipAxisRect(rectBuf[0], rectBuf[1], rectBuf[2], rectBuf[3]);
			return;
		}
		enterCpuMode();
		state.maskClip = true;
		cpu.clip(path, evenOdd);
	}

	function clipAxisRect(rx0:Float, ry0:Float, rx1:Float, ry1:Float) {
		var m = state.matrix;
		var ax = rx0 * m.a + m.e, bx = rx1 * m.a + m.e;
		var ay = ry0 * m.d + m.f, by = ry1 * m.d + m.f;
		if (ax > bx) { var t = ax; ax = bx; bx = t; }
		if (ay > by) { var t = ay; ay = by; by = t; }
		if (ax > state.clipX0) state.clipX0 = ax;
		if (ay > state.clipY0) state.clipY0 = ay;
		if (bx < state.clipX1) state.clipX1 = bx;
		if (by < state.clipY1) state.clipY1 = by;
		if (state.clipX1 < state.clipX0) state.clipX1 = state.clipX0;
		if (state.clipY1 < state.clipY0) state.clipY1 = state.clipY0;
	}

	inline function clipEmpty():Bool
		return state.clipX1 <= state.clipX0 || state.clipY1 <= state.clipY0;

	// ---- clear / clearRect

	public function clear(color:Color = 0) {
		if (layerDepth > 0 && cpuMode && cpu != null) {
			cpu.clear(color);
			cpuDirty = true;
			return;
		}
		var a = ((color >>> 24) & 255) / 255.0;
		clearR = ((color >> 16) & 255) / 255.0 * a;
		clearG = ((color >> 8) & 255) / 255.0 * a;
		clearB = (color & 255) / 255.0 * a;
		clearA = a;
		resetFrameToClear();
	}

	function resetFrameToClear() {
		pendingClear = true;
		quadCount = 0;
		blitCount = 0;
		cmdLen = 0;
		ovDirty = false;
		hasGpuContent = false;
		gpuDirty = true;
		if (cpuMode) {
			if (layerDepth == 0 && !state.maskClip) {
				cpuMode = false;
				cpuDirty = false;
			} else if (cpu != null) {
				cpu.clear(0);
				cpuDirty = true;
			}
		}
	}

	public function clearRect(x:Float, y:Float, w:Float, h:Float) {
		if (w == 0 || h == 0 || !Math.isFinite(x) || !Math.isFinite(y) || !Math.isFinite(w) || !Math.isFinite(h)) return;
		if (cpuMode) {
			if (layerDepth == 0 && !state.maskClip && coversWhole(x, y, w, h)) {
				clearR = clearG = clearB = clearA = 0;
				resetFrameToClear();
				return;
			}
			cpu.clearRect(x, y, w, h);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (clipEmpty()) return;
		if (coversWhole(x, y, w, h)) {
			clearR = clearG = clearB = clearA = 0;
			resetFrameToClear();
			return;
		}
		var m = state.matrix;
		if (m.b == 0 && m.c == 0) {
			var ax = x * m.a + m.e, bx = (x + w) * m.a + m.e;
			var ay = y * m.d + m.f, by = (y + h) * m.d + m.f;
			if (ax > bx) { var t = ax; ax = bx; bx = t; }
			if (ay > by) { var t = ay; ay = by; by = t; }
			if (ax == Math.floor(ax) && ay == Math.floor(ay) && bx == Math.floor(bx) && by == Math.floor(by)) {
				if (ovDirty) flushOverlay();
				var start = quadCount;
				setColor(0, 0, 0, 0);
				emitSolidQuad(ax, ay, bx, by);
				addTriCmd(CMD_CLEAR_RECT, start, 1);
				gpuDirty = true;
				return;
			}
		}
		enterCpuMode();
		cpu.clearRect(x, y, w, h);
		cpuDirty = true;
		gpuDirty = true;
	}

	function coversWhole(x:Float, y:Float, w:Float, h:Float):Bool {
		var m = state.matrix;
		if (m.b != 0 || m.c != 0) return false;
		if (state.clipX0 > 0 || state.clipY0 > 0 || state.clipX1 < width || state.clipY1 < height) return false;
		var ax = x * m.a + m.e, bx = (x + w) * m.a + m.e;
		var ay = y * m.d + m.f, by = (y + h) * m.d + m.f;
		if (ax > bx) { var t = ax; ax = bx; bx = t; }
		if (ay > by) { var t = ay; ay = by; by = t; }
		return ax <= 0 && ay <= 0 && bx >= width && by >= height;
	}

	// ---- fillRect / fill / stroke

	public function fillRect(x:Float, y:Float, w:Float, h:Float, paint:Paint) {
		if (w == 0 || h == 0) return;
		if (cpuMode) {
			cpu.fillRect(x, y, w, h, paint);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (paint.blend != null) {
			enterCpuMode();
			cpu.fillRect(x, y, w, h, paint);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (clipEmpty()) return;
		if (paint.shader != null) {
			scratch.clear();
			scratch.rect(x, y, w, h);
			drawOverlayFill(scratch, paint, false);
			return;
		}
		var a = premulAlpha(paint);
		if (a <= 0) return;
		if (ovDirty) flushOverlay();
		setPaintColor(paint, a);
		var start = quadCount;
		emitTransformedRect(x, y, x + w, y + h);
		if (quadCount > start) {
			addTriCmd(CMD_TRIS, start, quadCount - start);
			gpuDirty = true;
		}
	}

	public function fill(path:Path, paint:Paint, evenOdd = false) {
		if (path.verbCount == 0) return;
		if (cpuMode) {
			cpu.fill(path, paint, evenOdd);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (paint.blend != null) {
			enterCpuMode();
			cpu.fill(path, paint, evenOdd);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (clipEmpty()) return;
		if (paint.shader != null) {
			drawOverlayFill(path, paint, evenOdd);
			return;
		}
		var a = premulAlpha(paint);
		if (a <= 0) return;
		setPaintColor(paint, a);

		// Fast path 1: axis-aligned or transformed rectangle
		if (path.asRect(rectBuf)) {
			if (ovDirty) flushOverlay();
			var start = quadCount;
			emitTransformedRect(rectBuf[0], rectBuf[1], rectBuf[2], rectBuf[3]);
			if (quadCount > start) {
				addTriCmd(CMD_TRIS, start, quadCount - start);
				gpuDirty = true;
			}
			return;
		}

		// Fast path 2: circular arc / pie slice / full circle under uniform scale
		var m = state.matrix;
		if (path.arcKind != 0 && uniformScale(m)) {
			var scale = Math.sqrt(m.a * m.a + m.b * m.b);
			var absSweep = Math.abs(path.arcSweep);
			// Pure arc (arcKind == 1) with sweep < 2pi is a chord (convex iff sweep <= pi);
			// pie slice (arcKind == 2) with sweep <= pi is convex, and any pie slice is star-shaped around center!
			if (path.arcKind == 2 || absSweep >= 2 * Math.PI - 1e-6 || absSweep <= Math.PI + 1e-6) {
				if (ovDirty) flushOverlay();
				var start = quadCount;
				emitFillArc(path.arcX, path.arcY, path.arcR, path.arcStart, path.arcSweep, path.arcKind == 2 && absSweep < 2 * Math.PI - 1e-6, scale);
				if (quadCount > start) {
					addTriCmd(CMD_TRIS, start, quadCount - start);
					gpuDirty = true;
				}
				return;
			}
		}

		// Fast path 3: single convex polygon (e.g. triangles, diamonds, rounded rects)
		if (!evenOdd && tryFillConvex(path)) return;

		// General concave / multi-subpath / even-odd / glyph fill: tight scratch overlay (zero GPU readback)
		drawOverlayFill(path, paint, evenOdd);
	}

	public function stroke(path:Path, style:Stroke, paint:Paint) {
		if (path.verbCount == 0 || !(style.width > 0) || !Math.isFinite(style.width)) return;
		if (cpuMode) {
			cpu.stroke(path, style, paint);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (paint.blend != null) {
			enterCpuMode();
			cpu.stroke(path, style, paint);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (clipEmpty()) return;
		var m = state.matrix;
		if (paint.shader != null || style.dash != null || !uniformScale(m)) {
			drawOverlayStroke(path, style, paint);
			return;
		}
		var a = premulAlpha(paint);
		if (a <= 0) return;
		setPaintColor(paint, a);
		var scale = Math.sqrt(m.a * m.a + m.b * m.b);
		var hw = style.width * 0.5 * scale;

		// Fast path 1: circular arc or full circle stroke (non-overlapping ribbon, exact even for alpha < 1!)
		if (path.arcKind == 1) {
			var absSweep = Math.abs(path.arcSweep);
			if (!path.arcClosed || absSweep >= 2 * Math.PI - 1e-6) {
				if (ovDirty) flushOverlay();
				var start = quadCount;
				emitStrokeArc(path.arcX, path.arcY, path.arcR, path.arcStart, path.arcSweep, path.arcClosed || absSweep >= 2 * Math.PI - 1e-6, hw, style.cap.kind, scale);
				if (quadCount > start) {
					addTriCmd(CMD_TRIS, start, quadCount - start);
					gpuDirty = true;
				}
				return;
			}
		}

		// Translucent multi-segment strokes can self-overlap at joins; route them to overlay for exact alpha.
		var opaque = a >= 0.996;
		if (!opaque && path.verbCount > 2) {
			drawOverlayStroke(path, style, paint);
			return;
		}

		// Fast path 2: general polyline / curve stroke directly to AA quads!
		if (ovDirty) flushOverlay();
		var start = quadCount;
		emitStrokePath(path, hw, style);
		if (quadCount > start) {
			addTriCmd(CMD_TRIS, start, quadCount - start);
			gpuDirty = true;
		}
	}

	public function drawImage(img:Bitmap, sx:Float, sy:Float, sw:Float, sh:Float, dx:Float, dy:Float, dw:Float, dh:Float, paint:Paint, smooth = true) {
		if (sw == 0 || sh == 0 || dw == 0 || dh == 0) return;
		if (cpuMode) {
			cpu.drawImage(img, sx, sy, sw, sh, dx, dy, dw, dh, paint, smooth);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (paint.blend != null) {
			enterCpuMode();
			cpu.drawImage(img, sx, sy, sw, sh, dx, dy, dw, dh, paint, smooth);
			cpuDirty = true;
			gpuDirty = true;
			return;
		}
		if (clipEmpty()) return;
		var alpha = paint.alpha > 1 ? 1.0 : paint.alpha;
		if (alpha <= 0) return;
		var m = state.matrix;
		if (m.b == 0 && m.c == 0 && sw > 0 && sh > 0 && dw > 0 && dh > 0 && sx >= 0 && sy >= 0 && sx + sw <= img.width && sy + sh <= img.height) {
			if (ovDirty) flushOverlay();
			var x0 = dx * m.a + m.e, y0 = dy * m.d + m.f;
			var x1 = (dx + dw) * m.a + m.e, y1 = (dy + dh) * m.d + m.f;
			var u0 = sx / img.width, v0 = sy / img.height, u1 = (sx + sw) / img.width, v1 = (sy + sh) / img.height;
			// Snapshot the source pixels in case caller mutates them before flush
			var snap = new Bitmap(img.width, img.height, img.pixels.sub(0, img.pixels.length));
			pushBlitQuad(x0, y0, x1, y1, u0, v0, u1, v1, snap, alpha, false, smooth);
			gpuDirty = true;
			return;
		}
		// Rotated / clipped / flipped drawImage via scratch overlay
		ensureOverlay();
		setupOverlay();
		overlay.drawImage(img, sx, sy, sw, sh, dx, dy, dw, dh, paint, smooth);
		expandOverlayRect(0, 0, width, height);
		gpuDirty = true;
	}

	// ---- geometry emitters

	static inline function premulAlpha(paint:Paint):Float {
		var a = ((paint.color >>> 24) & 255) / 255.0;
		var pa = paint.alpha > 1 ? 1.0 : paint.alpha;
		return a * pa;
	}

	static inline function uniformScale(m:Matrix):Bool {
		if (m.b == 0 && m.c == 0) return m.a > 0 && Math.abs(m.a - m.d) <= 1e-5 * m.a;
		var s0 = m.a * m.a + m.b * m.b, s1 = m.c * m.c + m.d * m.d;
		var dot = m.a * m.c + m.b * m.d;
		return s0 > 0 && Math.abs(s0 - s1) <= 1e-4 * s0 && Math.abs(dot) <= 1e-4 * s0;
	}

	function setColor(r:Float, g:Float, b:Float, a:Float) {
		curR = r;
		curG = g;
		curB = b;
		curA = a;
	}

	function setPaintColor(paint:Paint, a:Float) {
		var c = paint.color;
		curR = ((c >> 16) & 255) / 255.0 * a;
		curG = ((c >> 8) & 255) / 255.0 * a;
		curB = (c & 255) / 255.0 * a;
		curA = a;
	}

	inline function setEdge(e0:Float, e1:Float, hw:Float) {
		curE0 = e0;
		curE1 = e1;
		curHw = hw;
	}

	function ensureVerts(extraQuads:Int) {
		var need = (quadCount + extraQuads) << 7;
		if (need > vertBuf.length) {
			var cap = vertBuf.length << 1;
			while (cap < need) cap <<= 1;
			var next = Bytes.alloc(cap);
			next.blit(0, vertBuf, 0, quadCount << 7);
			vertBuf = next;
		}
	}

	// Single compact non-inline quad writer: vertices (0,1,2,3) get edge.x = (curE0, curE1, curE1, curE0), edge.y = curHw.
	function emitBand(x0:Float, y0:Float, x1:Float, y1:Float, x2:Float, y2:Float, x3:Float, y3:Float) {
		var o = quadCount << 7;
		if (o + 128 > vertBuf.length) ensureVerts(1);
		var buf = vertBuf, r = curR, g = curG, b = curB, a = curA, e0 = curE0, e1 = curE1, hw = curHw;
		buf.setFloat(o, x0); buf.setFloat(o + 4, y0); buf.setFloat(o + 8, r); buf.setFloat(o + 12, g);
		buf.setFloat(o + 16, b); buf.setFloat(o + 20, a); buf.setFloat(o + 24, e0); buf.setFloat(o + 28, hw);
		buf.setFloat(o + 32, x1); buf.setFloat(o + 36, y1); buf.setFloat(o + 40, r); buf.setFloat(o + 44, g);
		buf.setFloat(o + 48, b); buf.setFloat(o + 52, a); buf.setFloat(o + 56, e1); buf.setFloat(o + 60, hw);
		buf.setFloat(o + 64, x2); buf.setFloat(o + 68, y2); buf.setFloat(o + 72, r); buf.setFloat(o + 76, g);
		buf.setFloat(o + 80, b); buf.setFloat(o + 84, a); buf.setFloat(o + 88, e1); buf.setFloat(o + 92, hw);
		buf.setFloat(o + 96, x3); buf.setFloat(o + 100, y3); buf.setFloat(o + 104, r); buf.setFloat(o + 108, g);
		buf.setFloat(o + 112, b); buf.setFloat(o + 116, a); buf.setFloat(o + 120, e0); buf.setFloat(o + 124, hw);
		quadCount++;
	}

	function emitSolidQuad(x0:Float, y0:Float, x1:Float, y1:Float) {
		setEdge(0, 0, 1000);
		emitBand(x0, y0, x1, y0, x1, y1, x0, y1);
	}

	function emitTransformedRect(x0:Float, y0:Float, x1:Float, y1:Float) {
		var m = state.matrix;
		if (m.b == 0 && m.c == 0) {
			var ax = x0 * m.a + m.e, bx = x1 * m.a + m.e;
			var ay = y0 * m.d + m.f, by = y1 * m.d + m.f;
			if (ax > bx) { var t = ax; ax = bx; bx = t; }
			if (ay > by) { var t = ay; ay = by; by = t; }
			if (bx <= state.clipX0 || ax >= state.clipX1 || by <= state.clipY0 || ay >= state.clipY1) return;
			// Exact integer-aligned rect: 1 quad, zero fringe needed
			if (ax == Math.floor(ax) && ay == Math.floor(ay) && bx == Math.floor(bx) && by == Math.floor(by)) {
				emitSolidQuad(ax, ay, bx, by);
				return;
			}
			// Subpixel rect: interior + 1px analytic AA fringe on fractional edges
			var w = bx - ax, h = by - ay;
			if (w <= 1.0 || h <= 1.0) {
				if (w <= h) {
					var mx = (ax + bx) * 0.5, hw = w * 0.5, rad = hw + 0.5;
					setEdge(-rad, rad, hw);
					emitBand(mx - rad, ay, mx + rad, ay, mx + rad, by, mx - rad, by);
				} else {
					var my = (ay + by) * 0.5, hw = h * 0.5, rad = hw + 0.5;
					setEdge(-rad, rad, hw);
					emitBand(ax, my - rad, ax, my + rad, bx, my + rad, bx, my - rad);
				}
				return;
			}
			var ix0 = ax + 0.5, iy0 = ay + 0.5, ix1 = bx - 0.5, iy1 = by - 0.5;
			var ox0 = ax - 0.5, oy0 = ay - 0.5, ox1 = bx + 0.5, oy1 = by + 0.5;
			ensureVerts(5);
			setEdge(0, 0, 1000);
			emitBand(ix0, iy0, ix1, iy0, ix1, iy1, ix0, iy1);
			setEdge(0, 1, 0.5);
			emitBand(ix0, iy0, ox0, oy0, ox1, oy0, ix1, iy0);
			emitBand(ix0, iy1, ox0, oy1, ox1, oy1, ix1, iy1);
			emitBand(ix0, iy0, ox0, oy0, ox0, oy1, ix0, iy1);
			emitBand(ix1, iy0, ox1, oy0, ox1, oy1, ix1, iy1);
			return;
		}
		// Rotated / sheared rect: 4-vertex convex polygon
		flatX.resize(0);
		flatY.resize(0);
		flatX.push(m.mapX(x0, y0)); flatY.push(m.mapY(x0, y0));
		flatX.push(m.mapX(x1, y0)); flatY.push(m.mapY(x1, y0));
		flatX.push(m.mapX(x1, y1)); flatY.push(m.mapY(x1, y1));
		flatX.push(m.mapX(x0, y1)); flatY.push(m.mapY(x0, y1));
		emitConvexPoly(0, 4);
	}

	function emitStrokeArc(cx0:Float, cy0:Float, radius:Float, start:Float, sweep:Float, closed:Bool, hw:Float, capKind:Int, scale:Float) {
		var m = state.matrix;
		var cx = m.mapX(cx0, cy0), cy = m.mapY(cx0, cy0);
		var sr = radius * scale;
		var maxR = sr + hw + 0.5;
		if (cx + maxR <= state.clipX0 || cx - maxR >= state.clipX1 || cy + maxR <= state.clipY0 || cy - maxR >= state.clipY1) return;
		var absSweep = Math.abs(sweep);
		var step = maxR > 0.35 ? 2.0 * Math.acos(Math.max(-1.0, 1.0 - 0.35 / maxR)) : Math.PI / 4;
		var n = Std.int(Math.ceil(absSweep / step));
		if (n < 4) n = 4;
		if (n > 256) n = 256;
		// Account for matrix rotation if any
		var rot = m.b != 0 || m.c != 0 ? Math.atan2(m.b, m.a) : 0.0;
		var a0 = start + rot;
		var dTheta = sweep / n;
		var dc = Math.cos(dTheta), ds = Math.sin(dTheta);
		var ux0 = Math.cos(a0), uy0 = Math.sin(a0);
		var ux = ux0, uy = uy0;
		var rOut = sr + hw + 0.5;
		var rIn = sr - hw - 0.5;
		if (rIn < 0) rIn = 0;
		var eOut = rOut - sr;
		var eIn = rIn - sr;
		var extraCaps = (!closed && capKind != 0) ? 2 : 0;
		ensureVerts(n + extraCaps);
		setEdge(eIn, eOut, hw);
		for (i in 0...n) {
			var nx:Float, ny:Float;
			if (i == n - 1) {
				if (closed && absSweep >= 2 * Math.PI - 1e-6) {
					nx = ux0;
					ny = uy0;
				} else {
					var ae = a0 + sweep;
					nx = Math.cos(ae);
					ny = Math.sin(ae);
				}
			} else {
				nx = ux * dc - uy * ds;
				ny = ux * ds + uy * dc;
			}
			emitBand(cx + ux * rIn, cy + uy * rIn, cx + ux * rOut, cy + uy * rOut, cx + nx * rOut, cy + ny * rOut, cx + nx * rIn, cy + ny * rIn);
			ux = nx;
			uy = ny;
		}
		if (!closed && capKind != 0) {
			var sgn = sweep >= 0 ? 1.0 : -1.0;
			var tx0 = -uy0 * sgn, ty0 = ux0 * sgn;
			emitCap(cx + ux0 * sr, cy + uy0 * sr, -tx0, -ty0, hw, capKind);
			var tx1 = -uy * sgn, ty1 = ux * sgn;
			emitCap(cx + ux * sr, cy + uy * sr, tx1, ty1, hw, capKind);
		}
	}

	function emitFillArc(cx0:Float, cy0:Float, radius:Float, start:Float, sweep:Float, isPie:Bool, scale:Float) {
		var m = state.matrix;
		var cx = m.mapX(cx0, cy0), cy = m.mapY(cx0, cy0);
		var sr = radius * scale;
		var maxR = sr + 0.5;
		if (sr <= 0 || cx + maxR <= state.clipX0 || cx - maxR >= state.clipX1 || cy + maxR <= state.clipY0 || cy - maxR >= state.clipY1) return;
		var absSweep = Math.abs(sweep);
		var step = sr > 0.35 ? 2.0 * Math.acos(Math.max(-1.0, 1.0 - 0.35 / sr)) : Math.PI / 4;
		var n = Std.int(Math.ceil(absSweep / step));
		if (n < 4) n = 4;
		if (n > 256) n = 256;
		var rot = m.b != 0 || m.c != 0 ? Math.atan2(m.b, m.a) : 0.0;
		var a0 = start + rot;
		var dTheta = sweep / n;
		var dc = Math.cos(dTheta), ds = Math.sin(dTheta);
		var rIn = sr > 0.5 ? sr - 0.5 : 0.0;
		var rOut = sr + 0.5;
		var fullCircle = absSweep >= 2 * Math.PI - 1e-6;
		var fanQuads = (n + 1) >> 1;
		var extraEdges = isPie ? 2 : (fullCircle ? 0 : 1);
		ensureVerts(fanQuads + n + extraEdges);

		// Compute perimeter unit vectors once in flatX/flatY
		flatX.resize(n + 1);
		flatY.resize(n + 1);
		var ux = Math.cos(a0), uy = Math.sin(a0);
		flatX[0] = ux;
		flatY[0] = uy;
		for (i in 1...n) {
			var nx = ux * dc - uy * ds;
			var ny = ux * ds + uy * dc;
			flatX[i] = ux = nx;
			flatY[i] = uy = ny;
		}
		if (fullCircle) {
			flatX[n] = flatX[0];
			flatY[n] = flatY[0];
		} else {
			var ae = a0 + sweep;
			flatX[n] = Math.cos(ae);
			flatY[n] = Math.sin(ae);
		}

		// Hub point: center (cx, cy) for pie/circle, or start point for chord
		var hx = isPie || fullCircle ? cx : cx + flatX[0] * rIn;
		var hy = isPie || fullCircle ? cy : cy + flatY[0] * rIn;

		// Interior fan (2 triangles per quad)
		setEdge(0, 0, 1000);
		var i = 0;
		while (i < n) {
			var i2 = i + 2 <= n ? i + 2 : i + 1;
			emitBand(hx, hy, cx + flatX[i] * rIn, cy + flatY[i] * rIn, cx + flatX[i + 1] * rIn, cy + flatY[i + 1] * rIn, cx + flatX[i2] * rIn, cy + flatY[i2] * rIn);
			i += 2;
		}

		// Outer 1px AA fringe around arc perimeter
		setEdge(0, 1, 0.5);
		for (k in 0...n) {
			var x0 = flatX[k], y0 = flatY[k], x1 = flatX[k + 1], y1 = flatY[k + 1];
			emitBand(cx + x0 * rIn, cy + y0 * rIn, cx + x0 * rOut, cy + y0 * rOut, cx + x1 * rOut, cy + y1 * rOut, cx + x1 * rIn, cy + y1 * rIn);
		}

		// Radial edge AA fringes for pie slice
		if (isPie) {
			var sgn = sweep >= 0 ? 1.0 : -1.0;
			var nx0 = flatY[0] * sgn, ny0 = -flatX[0] * sgn;
			emitEdgeFringe(cx, cy, cx + flatX[0] * rIn, cy + flatY[0] * rIn, nx0, ny0);
			var nx1 = -flatY[n] * sgn, ny1 = flatX[n] * sgn;
			emitEdgeFringe(cx, cy, cx + flatX[n] * rIn, cy + flatY[n] * rIn, nx1, ny1);
		} else if (!fullCircle) {
			var ex = cx + flatX[n] * rIn - hx, ey = cy + flatY[n] * rIn - hy;
			var el = Math.sqrt(ex * ex + ey * ey);
			if (el > 1e-4) {
				var sgn = sweep >= 0 ? 1.0 : -1.0;
				emitEdgeFringe(hx, hy, cx + flatX[n] * rIn, cy + flatY[n] * rIn, ey / el * sgn, -ex / el * sgn);
			}
		}
	}

	function emitEdgeFringe(x0:Float, y0:Float, x1:Float, y1:Float, nx:Float, ny:Float) {
		setEdge(0, 1, 0.5);
		emitBand(x0, y0, x0 + nx, y0 + ny, x1 + nx, y1 + ny, x1, y1);
	}

	function tryFillConvex(path:Path):Bool {
		flatX.resize(0);
		flatY.resize(0);
		flatStart.resize(0);
		flatClosed.resize(0);
		flatSubpaths = 0;
		polySink.reset();
		path.flatten(polySink, state.matrix, 0.25);
		if (flatSubpaths != 1) return false;
		var n = flatX.length;
		if (n > 1 && Math.abs(flatX[n - 1] - flatX[0]) < 1e-5 && Math.abs(flatY[n - 1] - flatY[0]) < 1e-5) n--;
		if (n < 3) return true;
		// Check convexity (all cross products same sign)
		var sign = 0.0;
		for (i in 0...n) {
			var j = (i + 1) % n, k = (i + 2) % n;
			var cross = (flatX[j] - flatX[i]) * (flatY[k] - flatY[j]) - (flatY[j] - flatY[i]) * (flatX[k] - flatX[j]);
			if (Math.abs(cross) > 1e-5) {
				if (sign == 0) sign = cross else if (sign * cross < 0) return false;
			}
		}
		if (sign == 0) return true;
		if (ovDirty) flushOverlay();
		var start = quadCount;
		emitConvexPoly(0, n, sign);
		if (quadCount > start) {
			addTriCmd(CMD_TRIS, start, quadCount - start);
			gpuDirty = true;
		}
		return true;
	}

	function emitConvexPoly(offset:Int, n:Int, sign = 0.0) {
		if (n < 3) return;
		if (sign == 0) {
			for (i in 0...n) {
				var j = (i + 1) % n, k = (i + 2) % n;
				var c = (flatX[offset + j] - flatX[offset + i]) * (flatY[offset + k] - flatY[offset + j])
					- (flatY[offset + j] - flatY[offset + i]) * (flatX[offset + k] - flatX[offset + j]);
				if (Math.abs(c) > 1e-5) {
					sign = c;
					break;
				}
			}
		}
		var outSign = sign >= 0 ? 1.0 : -1.0;
		var fanQuads = ((n - 2) + 1) >> 1;
		ensureVerts(fanQuads + n);
		setEdge(0, 0, 1000);
		var hx = flatX[offset], hy = flatY[offset];
		var i = 1;
		while (i + 1 < n) {
			var i3 = i + 2 < n ? i + 2 : i + 1;
			emitBand(hx, hy, flatX[offset + i], flatY[offset + i], flatX[offset + i + 1], flatY[offset + i + 1], flatX[offset + i3], flatY[offset + i3]);
			i += 2;
		}
		// 1px outer AA fringe on each edge (shifted outward by 0.5, inner 0)
		for (k in 0...n) {
			var k1 = (k + 1) % n;
			var x0 = flatX[offset + k], y0 = flatY[offset + k];
			var x1 = flatX[offset + k1], y1 = flatY[offset + k1];
			var dx = x1 - x0, dy = y1 - y0, l = Math.sqrt(dx * dx + dy * dy);
			if (l <= 1e-5) continue;
			var nx = dy / l * outSign * 0.75, ny = -dx / l * outSign * 0.75;
			emitEdgeFringe(x0, y0, x1, y1, nx, ny);
		}
	}

	function emitStrokePath(path:Path, hw:Float, style:Stroke) {
		var m = state.matrix;
		var pts = path.points, verbs = path.verbs, vc = path.verbCount;
		var pi = 0;
		var tol = 0.35;
		flatX.resize(0);
		flatY.resize(0);
		var capKind = style.cap.kind;
		var joinKind = style.join.kind;
		var miterLimit = style.miterLimit;

		function flushSub(closed:Bool) {
			if (flatX.length >= 2) emitPolylineStroke(closed, hw, capKind, joinKind, miterLimit);
			flatX.resize(0);
			flatY.resize(0);
		}

		var lx = 0.0, ly = 0.0;
		for (i in 0...vc) {
			switch verbs[i] {
				case Path.MOVE:
					flushSub(false);
					lx = m.mapX(pts[pi], pts[pi + 1]);
					ly = m.mapY(pts[pi], pts[pi + 1]);
					flatX.push(lx);
					flatY.push(ly);
					pi += 2;
				case Path.LINE:
					lx = m.mapX(pts[pi], pts[pi + 1]);
					ly = m.mapY(pts[pi], pts[pi + 1]);
					flatX.push(lx);
					flatY.push(ly);
					pi += 2;
				case Path.QUAD:
					var x1 = m.mapX(pts[pi], pts[pi + 1]), y1 = m.mapY(pts[pi], pts[pi + 1]);
					var x2 = m.mapX(pts[pi + 2], pts[pi + 3]), y2 = m.mapY(pts[pi + 2], pts[pi + 3]);
					var ddx = lx - 2 * x1 + x2, ddy = ly - 2 * y1 + y2;
					var n = 1 + Std.int(Math.sqrt(Math.sqrt(ddx * ddx + ddy * ddy) / (4 * tol)));
					if (n > 256) n = 256;
					for (k in 1...n) {
						var t = k / n, u = 1 - t;
						flatX.push(u * u * lx + 2 * u * t * x1 + t * t * x2);
						flatY.push(u * u * ly + 2 * u * t * y1 + t * t * y2);
					}
					flatX.push(x2);
					flatY.push(y2);
					lx = x2;
					ly = y2;
					pi += 4;
				case Path.CUBIC:
					var x1 = m.mapX(pts[pi], pts[pi + 1]), y1 = m.mapY(pts[pi], pts[pi + 1]);
					var x2 = m.mapX(pts[pi + 2], pts[pi + 3]), y2 = m.mapY(pts[pi + 2], pts[pi + 3]);
					var x3 = m.mapX(pts[pi + 4], pts[pi + 5]), y3 = m.mapY(pts[pi + 4], pts[pi + 5]);
					var ax = lx - 2 * x1 + x2, ay = ly - 2 * y1 + y2, bx = x1 - 2 * x2 + x3, by = y1 - 2 * y2 + y3;
					var dev = Math.sqrt(Math.max(ax * ax + ay * ay, bx * bx + by * by));
					var n = 1 + Std.int(Math.sqrt(dev * 0.75 / tol));
					if (n > 256) n = 256;
					for (k in 1...n) {
						var t = k / n, u = 1 - t;
						var ca = u * u * u, cb = 3 * u * u * t, cc = 3 * u * t * t, cd = t * t * t;
						flatX.push(ca * lx + cb * x1 + cc * x2 + cd * x3);
						flatY.push(ca * ly + cb * y1 + cc * y2 + cd * y3);
					}
					flatX.push(x3);
					flatY.push(y3);
					lx = x3;
					ly = y3;
					pi += 6;
				case _:
					flushSub(true);
			}
		}
		flushSub(false);
	}

	function emitPolylineStroke(closed:Bool, hw:Float, capKind:Int, joinKind:Int, miterLimit:Float) {
		var xs = flatX, ys = flatY;
		var n = 0;
		for (k in 0...xs.length) {
			if (n == 0 || Math.abs(xs[k] - xs[n - 1]) > 1e-6 || Math.abs(ys[k] - ys[n - 1]) > 1e-6) {
				xs[n] = xs[k];
				ys[n] = ys[k];
				n++;
			}
		}
		if (closed && n > 1 && Math.abs(xs[0] - xs[n - 1]) <= 1e-6 && Math.abs(ys[0] - ys[n - 1]) <= 1e-6) n--;
		if (n < 2) return;
		var segs = closed ? n : n - 1;
		var rad = hw + 0.5;
		ensureVerts(segs * 2 + 4);
		var prevTx = 0.0, prevTy = 0.0, firstTx = 0.0, firstTy = 0.0;
		var hasPrev = false;
		for (k in 0...segs) {
			var k1 = k + 1 < n ? k + 1 : 0;
			var x0 = xs[k], y0 = ys[k], x1 = xs[k1], y1 = ys[k1];
			var dx = x1 - x0, dy = y1 - y0;
			var l = Math.sqrt(dx * dx + dy * dy);
			if (l <= 1e-7) continue;
			var tx = dx / l, ty = dy / l;
			var nx = -ty * rad, ny = tx * rad;
			setEdge(-rad, rad, hw);
			emitBand(x0 - nx, y0 - ny, x0 + nx, y0 + ny, x1 + nx, y1 + ny, x1 - nx, y1 - ny);
			if (hasPrev) {
				if (hw >= 0.65) emitJoin(x0, y0, prevTx, prevTy, tx, ty, hw, joinKind, miterLimit);
			} else {
				firstTx = tx;
				firstTy = ty;
				hasPrev = true;
			}
			prevTx = tx;
			prevTy = ty;
		}
		if (!hasPrev) return;
		if (closed) {
			if (hw >= 0.65) emitJoin(xs[0], ys[0], prevTx, prevTy, firstTx, firstTy, hw, joinKind, miterLimit);
		} else if (capKind != 0) {
			emitCap(xs[0], ys[0], -firstTx, -firstTy, hw, capKind);
			emitCap(xs[n - 1], ys[n - 1], prevTx, prevTy, hw, capKind);
		}
	}

	function emitJoin(x:Float, y:Float, tx0:Float, ty0:Float, tx1:Float, ty1:Float, hw:Float, joinKind:Int, miterLimit:Float) {
		var cross = tx0 * ty1 - ty0 * tx1;
		var dot = tx0 * tx1 + ty0 * ty1;
		if (dot > 0 && Math.abs(cross) * hw <= 0.35) return;
		var s = cross > 0 ? -1.0 : 1.0;
		var ax = x - ty0 * hw * s, ay = y + tx0 * hw * s;
		var bx = x - ty1 * hw * s, by = y + tx1 * hw * s;
		var px = bx, py = by;
		if (joinKind == 0 && dot > -0.999) {
			var cosHalf = Math.sqrt(Math.max(0, (1 + dot) * 0.5));
			if (cosHalf > 1e-4 && 1.0 / cosHalf <= miterLimit) {
				var mx = (-ty0 - ty1) * s, my = (tx0 + tx1) * s;
				var ml = Math.sqrt(mx * mx + my * my);
				if (ml > 1e-5) {
					var dist = hw / cosHalf;
					px = x + mx / ml * dist;
					py = y + my / ml * dist;
				}
			}
		} else if (joinKind == 1) {
			var mx = (-ty0 - ty1) * s, my = (tx0 + tx1) * s;
			var ml = Math.sqrt(mx * mx + my * my);
			px = ml > 1e-5 ? x + mx / ml * hw : (ax + bx) * 0.5;
			py = ml > 1e-5 ? y + my / ml * hw : (ay + by) * 0.5;
		}
		setEdge(0, 0, 1000);
		emitBand(x, y, ax, ay, px, py, bx, by);
	}

	function emitCap(x:Float, y:Float, dx:Float, dy:Float, hw:Float, capKind:Int) {
		var rad = hw + 0.5;
		var nx = -dy * rad, ny = dx * rad;
		if (capKind == 2) {
			setEdge(-rad, rad, hw);
			emitBand(x - nx, y - ny, x + nx, y + ny, x + dx * hw + nx, y + dy * hw + ny, x + dx * hw - nx, y + dy * hw - ny);
		} else if (capKind == 1) {
			var steps = hw > 4 ? 8 : 4;
			var d = Math.PI / steps;
			var dc = Math.cos(d), ds = Math.sin(d);
			var ux = -dy, uy = dx;
			ensureVerts((steps + 1) >> 1);
			setEdge(0, 0, 1000);
			var i = 0;
			while (i < steps) {
				var ux1 = ux * dc - uy * ds, uy1 = ux * ds + uy * dc;
				var ux2 = i + 2 <= steps ? ux1 * dc - uy1 * ds : ux1;
				var uy2 = i + 2 <= steps ? ux1 * ds + uy1 * dc : uy1;
				emitBand(x, y, x + ux * hw, y + uy * hw, x + ux1 * hw, y + uy1 * hw, x + ux2 * hw, y + uy2 * hw);
				ux = ux2;
				uy = uy2;
				i += 2;
			}
		}
	}

	// ---- command list helpers

	function pushCmd(kind:Int, start:Int, count:Int, cx0:Float, cy0:Float, cx1:Float, cy1:Float, alpha:Float, bmp:Null<Bitmap>) {
		var idx = cmdLen++;
		if (cmdKind.length <= idx) {
			cmdKind.push(kind);
			cmdStart.push(start);
			cmdCount.push(count);
			cmdClip.push(cx0);
			cmdClip.push(cy0);
			cmdClip.push(cx1);
			cmdClip.push(cy1);
			cmdAlpha.push(alpha);
			cmdBmp.push(bmp);
		} else {
			cmdKind[idx] = kind;
			cmdStart[idx] = start;
			cmdCount[idx] = count;
			var co = idx << 2;
			cmdClip[co] = cx0;
			cmdClip[co + 1] = cy0;
			cmdClip[co + 2] = cx1;
			cmdClip[co + 3] = cy1;
			cmdAlpha[idx] = alpha;
			cmdBmp[idx] = bmp;
		}
	}

	function setUniforms(alpha:Float, cx0:Float, cy0:Float, cx1:Float, cy1:Float) {
		uniforms.setFloat(0, width);
		uniforms.setFloat(4, height);
		uniforms.setFloat(8, alpha);
		uniforms.setFloat(12, 0);
		uniforms.setFloat(16, cx0);
		uniforms.setFloat(20, cy0);
		uniforms.setFloat(24, cx1);
		uniforms.setFloat(28, cy1);
	}

	function addTriCmd(kind:Int, start:Int, count:Int) {
		var cx0 = state.clipX0, cy0 = state.clipY0, cx1 = state.clipX1, cy1 = state.clipY1;
		if (cmdLen > 0) {
			var last = cmdLen - 1;
			var co = last << 2;
			if (cmdKind[last] == kind && cmdStart[last] + cmdCount[last] == start
				&& cmdClip[co] == cx0 && cmdClip[co + 1] == cy0 && cmdClip[co + 2] == cx1 && cmdClip[co + 3] == cy1) {
				cmdCount[last] += count;
				return;
			}
		}
		pushCmd(kind, start, count, cx0, cy0, cx1, cy1, 1.0, null);
	}

	function pushBlitQuad(x0:Float, y0:Float, x1:Float, y1:Float, u0:Float, v0:Float, u1:Float, v1:Float, bmp:Bitmap, alpha:Float, opaque:Bool, smooth:Bool) {
		var need = (blitCount + 1) << 6;
		if (need > blitBuf.length) {
			var next = Bytes.alloc(blitBuf.length << 1);
			next.blit(0, blitBuf, 0, blitCount << 6);
			blitBuf = next;
		}
		var o = blitCount << 6;
		blitBuf.setFloat(o, x0); blitBuf.setFloat(o + 4, y0); blitBuf.setFloat(o + 8, u0); blitBuf.setFloat(o + 12, v0);
		blitBuf.setFloat(o + 16, x1); blitBuf.setFloat(o + 20, y0); blitBuf.setFloat(o + 24, u1); blitBuf.setFloat(o + 28, v0);
		blitBuf.setFloat(o + 32, x1); blitBuf.setFloat(o + 36, y1); blitBuf.setFloat(o + 40, u1); blitBuf.setFloat(o + 44, v1);
		blitBuf.setFloat(o + 48, x0); blitBuf.setFloat(o + 52, y1); blitBuf.setFloat(o + 56, u0); blitBuf.setFloat(o + 60, v1);
		var start = blitCount++;
		var flags = (opaque ? 1 : 0) | (smooth ? 2 : 0);
		var cx0 = opaque ? 0.0 : state.clipX0, cy0 = opaque ? 0.0 : state.clipY0;
		var cx1 = opaque ? (width : Float) : state.clipX1, cy1 = opaque ? (height : Float) : state.clipY1;
		pushCmd(CMD_BLIT, start, flags, cx0, cy0, cx1, cy1, alpha, bmp);
	}

	// ---- scratch CPU overlay (zero GPU readback for text, gradients, non-convex fills)

	function ensureOverlay() {
		if (overlay == null) overlay = new Canvas(width, height);
	}

	function setupOverlay() {
		var o = overlay;
		o.restoreToCount(0);
		o.save();
		var m = state.matrix;
		o.setTransform(1, 0, 0, 1, 0, 0);
		if (state.clipX0 > 0 || state.clipY0 > 0 || state.clipX1 < width || state.clipY1 < height)
			o.clipRect(state.clipX0, state.clipY0, state.clipX1 - state.clipX0, state.clipY1 - state.clipY0);
		o.setTransform(m.a, m.b, m.c, m.d, m.e, m.f);
	}

	function expandOverlayRect(x0:Int, y0:Int, x1:Int, y1:Int) {
		if (x0 < 0) x0 = 0;
		if (y0 < 0) y0 = 0;
		if (x1 > width) x1 = width;
		if (y1 > height) y1 = height;
		if (x1 <= x0 || y1 <= y0) return;
		if (!ovDirty) {
			ovDirty = true;
			ovX0 = x0;
			ovY0 = y0;
			ovX1 = x1;
			ovY1 = y1;
		} else {
			if (x0 < ovX0) ovX0 = x0;
			if (y0 < ovY0) ovY0 = y0;
			if (x1 > ovX1) ovX1 = x1;
			if (y1 > ovY1) ovY1 = y1;
		}
	}

	function pathPixelBounds(path:Path, pad:Float) {
		if (!path.bounds(rectBuf)) return false;
		var m = state.matrix;
		var ax = rectBuf[0], ay = rectBuf[1], bx = rectBuf[2], by = rectBuf[3];
		var x0 = Math.POSITIVE_INFINITY, y0 = Math.POSITIVE_INFINITY, x1 = Math.NEGATIVE_INFINITY, y1 = Math.NEGATIVE_INFINITY;
		for (k in 0...4) {
			var px = k & 1 == 0 ? ax : bx, py = k < 2 ? ay : by;
			var tx = m.mapX(px, py), ty = m.mapY(px, py);
			if (tx < x0) x0 = tx;
			if (tx > x1) x1 = tx;
			if (ty < y0) y0 = ty;
			if (ty > y1) y1 = ty;
		}
		var cx0 = Std.int(Math.floor(Math.max(x0 - pad - 1, state.clipX0)));
		var cy0 = Std.int(Math.floor(Math.max(y0 - pad - 1, state.clipY0)));
		var cx1 = Std.int(Math.ceil(Math.min(x1 + pad + 1, state.clipX1)));
		var cy1 = Std.int(Math.ceil(Math.min(y1 + pad + 1, state.clipY1)));
		if (cx1 <= cx0 || cy1 <= cy0) return false;
		expandOverlayRect(cx0, cy0, cx1, cy1);
		return true;
	}

	function drawOverlayFill(path:Path, paint:Paint, evenOdd:Bool) {
		if (!pathPixelBounds(path, 1)) return;
		ensureOverlay();
		setupOverlay();
		overlay.fill(path, paint, evenOdd);
		gpuDirty = true;
	}

	function drawOverlayStroke(path:Path, style:Stroke, paint:Paint) {
		var pad = style.width * state.matrix.maxScale() * Math.max(1.0, style.miterLimit * 0.5) + 2;
		if (!pathPixelBounds(path, pad)) return;
		ensureOverlay();
		setupOverlay();
		overlay.stroke(path, style, paint);
		gpuDirty = true;
	}

	function flushOverlay() {
		if (!ovDirty || overlay == null) return;
		ovDirty = false;
		var w = ovX1 - ovX0, h = ovY1 - ovY0;
		if (w <= 0 || h <= 0) return;
		var src = overlay.bitmap.pixels;
		var sub = Bytes.alloc(w * h * 4);
		var rowBytes = w * 4, srcStride = width * 4;
		for (y in 0...h) {
			var so = (ovY0 + y) * srcStride + ovX0 * 4;
			sub.blit(y * rowBytes, src, so, rowBytes);
			src.fill(so, rowBytes, 0);
		}
		var bmp = new Bitmap(w, h, sub);
		// Blit with full canvas clip since overlay already applied clip
		var savedX0 = state.clipX0, savedY0 = state.clipY0, savedX1 = state.clipX1, savedY1 = state.clipY1;
		state.clipX0 = 0; state.clipY0 = 0; state.clipX1 = width; state.clipY1 = height;
		pushBlitQuad(ovX0, ovY0, ovX1, ovY1, 0, 0, 1, 1, bmp, 1.0, false, false);
		state.clipX0 = savedX0; state.clipY0 = savedY0; state.clipX1 = savedX1; state.clipY1 = savedY1;
	}

	// ---- full CPU fallback mode

	function enterCpuMode() {
		if (cpuMode) return;
		if (cpu == null) cpu = new Canvas(width, height);
		// Sync current GPU pixels into cpu if anything was drawn on GPU
		if (hasGpuContent || cmdLen > 0 || ovDirty || !pendingClear) {
			var snap = readGpuPixels();
			cpu.bitmap.pixels.blit(0, snap.pixels, 0, width * height * 4);
		} else {
			cpu.clear(0);
		}
		// Replay state stack (transforms & rect clips) onto cpu
		cpu.restoreToCount(0);
		for (d in 0...depth + 1) {
			if (d > 0) cpu.save();
			var st = states[d];
			cpu.setTransform(1, 0, 0, 1, 0, 0);
			if (st.clipX0 > 0 || st.clipY0 > 0 || st.clipX1 < width || st.clipY1 < height)
				cpu.clipRect(st.clipX0, st.clipY0, st.clipX1 - st.clipX0, st.clipY1 - st.clipY0);
			var m = st.matrix;
			cpu.setTransform(m.a, m.b, m.c, m.d, m.e, m.f);
		}
		quadCount = 0;
		blitCount = 0;
		cmdLen = 0;
		ovDirty = false;
		pendingClear = false;
		cpuMode = true;
		cpuDirty = false;
	}

	// ---- GPU flushing & presentation

	public function bindDevice(d:Device):Texture {
		if (device != d) {
			// Device changed: drop old textures/buffers cleanly
			target = null;
			targetInitialized = false;
			vbuf = null;
			vcap = 0;
			bbuf = null;
			bcap = 0;
			ovTex = null;
			ovTexW = ovTexH = 0;
			device = d;
		}
		ensureTarget(d);
		return target;
	}

	function ensureTarget(d:Device) {
		if (target == null) {
			target = d.createTexture({width: width, height: height, renderTarget: true});
			targetInitialized = false;
			gpuDirty = true;
		}
	}

	static function sharedFor(d:Device):GpuShared {
		var s = sharedMap.get(d);
		if (s == null) sharedMap.set(d, s = new GpuShared(d));
		return s;
	}

	// Execute all pending GPU draws on the already-open Encoder (called from Renderer.beforePass)
	public function flush(enc:Encoder) {
		var d = device;
		if (d == null) return;
		flushOn(d, enc);
	}

	function flushOn(d:Device, enc:Encoder, asFrame = false) {
		ensureTarget(d);
		var colorTex = asFrame ? null : target;
		// Destroy any temporary textures created in the previous frame
		if (tempTextures.length > 0) {
			for (t in tempTextures) d.destroyTexture(t);
			tempTextures.resize(0);
		}
		if (cpuMode) {
			if (!cpuDirty && targetInitialized) return;
			cpuDirty = false;
			var s = sharedFor(d);
			s.ensureQuads(1);
			if (ovTex == null || ovTexW != width || ovTexH != height) {
				if (ovTex != null) d.destroyTexture(ovTex);
				ovTex = d.createTexture({width: width, height: height});
				ovTexW = width;
				ovTexH = height;
			}
			d.writeTexture(ovTex, cpu.bitmap.pixels, 0, 0, width, height);
			blitCount = 0;
			if (bbuf == null) {
				bcap = 64 * 16;
				bbuf = d.createBuffer({size: bcap, usage: Vertex});
			}
			blitBuf.setFloat(0, 0); blitBuf.setFloat(4, 0); blitBuf.setFloat(8, 0); blitBuf.setFloat(12, 0);
			blitBuf.setFloat(16, width); blitBuf.setFloat(20, 0); blitBuf.setFloat(24, 1); blitBuf.setFloat(28, 0);
			blitBuf.setFloat(32, width); blitBuf.setFloat(36, height); blitBuf.setFloat(40, 1); blitBuf.setFloat(44, 1);
			blitBuf.setFloat(48, 0); blitBuf.setFloat(52, height); blitBuf.setFloat(56, 0); blitBuf.setFloat(60, 1);
			d.writeBuffer(bbuf, 0, blitBuf, 0, 64);
			setUniforms(1.0, 0, 0, width, height);
			enc.beginPass({colors: [{load: Load, texture: colorTex}]});
			enc.setPipeline(s.blitOpaquePipe);
			enc.setUniforms(FastBlitShader.uniforms[0].binding, uniforms, 0, 32);
			enc.setTexture(FastBlitShader.textures[0].binding, ovTex, s.nearest);
			enc.setVertexBuffer(0, bbuf, 0);
			enc.setIndexBuffer(s.indices, UInt32);
			enc.drawIndexed(6);
			enc.endPass();
			targetInitialized = true;
			gpuDirty = false;
			return;
		}
		if (ovDirty) flushOverlay();
		if (!gpuDirty && targetInitialized && !pendingClear && cmdLen == 0) return;

		var s = sharedFor(d);
		var needQuads = quadCount > 1 ? quadCount : 1;
		s.ensureQuads(needQuads);
		if (quadCount > 0) {
			var vbBytes = quadCount << 7;
			if (vbBytes > vcap) {
				if (vbuf != null) d.destroyBuffer(vbuf);
				vcap = vbBytes < (128 * 1024) ? (128 * 1024) : vbBytes * 2;
				vbuf = d.createBuffer({size: vcap, usage: Vertex});
			}
			d.writeBuffer(vbuf, 0, vertBuf, 0, vbBytes);
		}
		if (blitCount > 0) {
			var bbBytes = blitCount << 6;
			if (bbBytes > bcap) {
				if (bbuf != null) d.destroyBuffer(bbuf);
				bcap = bbBytes < (64 * 16) ? (64 * 16) : bbBytes * 2;
				bbuf = d.createBuffer({size: bcap, usage: Vertex});
			}
			d.writeBuffer(bbuf, 0, blitBuf, 0, bbBytes);
		}

		// Create temporary textures for blit commands BEFORE beginPass
		var blitTexs:Null<Array<Null<Texture>>> = null;
		if (blitCount > 0) {
			blitTexs = [];
			for (i in 0...cmdLen) {
				if (cmdKind[i] != CMD_BLIT) {
					blitTexs.push(null);
					continue;
				}
				var bmp = cmdBmp[i];
				if (bmp == null) {
					blitTexs.push(null);
					continue;
				}
				var tex = d.createTexture({width: bmp.width, height: bmp.height, data: bmp.pixels});
				tempTextures.push(tex);
				blitTexs.push(tex);
			}
		}

		var doClear = pendingClear || !targetInitialized;
		enc.beginPass({
			colors: [
				doClear ? {load: Clear, clear: new Vec4(clearR, clearG, clearB, clearA), texture: colorTex} : {load: Load, texture: colorTex}
			]
		});
		if (cmdLen > 0) {
			var lastPipe:Null<Pipeline> = null;
			var lastVb = -1;
			enc.setIndexBuffer(s.indices, UInt32);
			for (i in 0...cmdLen) {
				var kind = cmdKind[i];
				var co = i << 2;
				setUniforms(kind == CMD_BLIT ? cmdAlpha[i] : 0, cmdClip[co], cmdClip[co + 1], cmdClip[co + 2], cmdClip[co + 3]);
				if (kind == CMD_BLIT) {
					var tex = blitTexs[i];
					if (tex == null) continue;
					var flags = cmdCount[i];
					var pipe = (flags & 1) != 0 ? s.blitOpaquePipe : s.blitPremulPipe;
					if (pipe != lastPipe) {
						enc.setPipeline(pipe);
						lastPipe = pipe;
					}
					if (lastVb != 1) {
						enc.setVertexBuffer(0, bbuf, 0);
						lastVb = 1;
					}
					enc.setUniforms(FastBlitShader.uniforms[0].binding, uniforms, 0, 32);
					enc.setTexture(FastBlitShader.textures[0].binding, tex, (flags & 2) != 0 ? s.linear : s.nearest);
					enc.drawIndexed(6, 1, cmdStart[i] * 6);
					cmdBmp[i] = null;
				} else {
					var pipe = kind == CMD_CLEAR_RECT ? s.clearPipe : s.triPipe;
					if (pipe != lastPipe) {
						enc.setPipeline(pipe);
						lastPipe = pipe;
					}
					if (lastVb != 0) {
						enc.setVertexBuffer(0, vbuf, 0);
						lastVb = 0;
					}
					enc.setUniforms(FastCanvasShader.uniforms[0].binding, uniforms, 0, 32);
					enc.drawIndexed(cmdCount[i] * 6, 1, cmdStart[i] * 6);
				}
			}
		}
		enc.endPass();

		targetInitialized = true;
		hasGpuContent = true;
		pendingClear = false;
		quadCount = 0;
		blitCount = 0;
		cmdLen = 0;
		gpuDirty = false;
	}

	// ---- pixels (lazy readback for getImageData / toDataURL / drawImage(canvas))

	function readGpuPixels():Bitmap {
		if (readback == null || readback.width != width || readback.height != height) readback = new Bitmap(width, height);
		var d = device ?? activeDevice;
		if (d == null) {
			readback.pixels.fill(0, readback.pixels.length, 0);
			return readback;
		}
		device = d;
		ensureTarget(d);
		d.frameInto(target);
		var enc = d.beginFrame();
		if (enc != null) {
			flushOn(d, enc, true);
			d.readPixels(readback.pixels);
		}
		d.endFrame();
		d.frameInto(null);
		return readback;
	}

	public function snapshot():Bitmap {
		if (cpuMode && cpu != null) return cpu.snapshot();
		return readGpuPixels();
	}

	public function readPixels(out:Bytes, x:Int, y:Int, w:Int, h:Int) {
		snapshot().readStraight(out, x, y, w, h);
	}

	public function writePixels(rgba:Bytes, x:Int, y:Int, w:Int, h:Int, srcStride = -1) {
		enterCpuMode();
		cpu.writePixels(rgba, x, y, w, h, srcStride);
		cpuDirty = true;
		gpuDirty = true;
	}

	public function offscreen(width:Int, height:Int):Painter
		return new Canvas(width, height);

	public function dispose() {
		var d = device;
		if (d == null) return;
		if (target != null) {
			d.destroyTexture(target);
			target = null;
		}
		if (ovTex != null) {
			d.destroyTexture(ovTex);
			ovTex = null;
		}
		if (vbuf != null) {
			d.destroyBuffer(vbuf);
			vbuf = null;
		}
		if (bbuf != null) {
			d.destroyBuffer(bbuf);
			bbuf = null;
		}
		for (t in tempTextures) d.destroyTexture(t);
		tempTextures.resize(0);
	}

	@:allow(helder.engine.canvas.gpu)
	function sinkMove(x:Float, y:Float) {
		flatSubpaths++;
		flatStart.push(flatX.length);
		flatClosed.push(false);
		flatX.push(x);
		flatY.push(y);
	}

	@:allow(helder.engine.canvas.gpu)
	function sinkLine(x:Float, y:Float) {
		flatX.push(x);
		flatY.push(y);
	}

	@:allow(helder.engine.canvas.gpu)
	function sinkClose() {
		if (flatClosed.length > 0) flatClosed[flatClosed.length - 1] = true;
	}
}

private final class PolySink implements Path.Sink {
	final owner:PageGpuCanvas;

	public function new(owner:PageGpuCanvas)
		this.owner = owner;

	public function reset() {}

	public function moveTo(x:Float, y:Float)
		owner.sinkMove(x, y);

	public function lineTo(x:Float, y:Float)
		owner.sinkLine(x, y);

	public function close()
		owner.sinkClose();
}
