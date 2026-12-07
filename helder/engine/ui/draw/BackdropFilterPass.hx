package helder.engine.ui.draw;

import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.canvas.Blend;
import helder.engine.canvas.Filter;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.css.CssTerm;
import helder.engine.ui.Corners;
import helder.engine.ui.draw.BackdropFilterShader;
import helder.gfx.*;

typedef ParsedBackdropFilter = {
	blur:Float,
	matrix:Null<Array<Float>>,
	cpuFilters:Array<Filter>
}

// CSS `backdrop-filter` pass (GPU via Renderer / SoftGpu, and CPU Painter fallback)
// plus `mix-blend-mode` lookup helpers shared by BoxPainter, Renderer, and SoftCanvas.
class BackdropFilterPass {
	static final pipelines = new ObjectMap<Device, Array<Pipeline>>();
	static final triangles = new ObjectMap<Device, Buffer>();
	static final samplers = new ObjectMap<Device, Sampler>();
	static final perBox = new ObjectMap<{}, BackdropFilterPass>();
	static var ids = 0;

	public final backdrop = new Backdrop();
	final id = -(++ids) - 6000000;
	final blurBytesH = Bytes.alloc(48);
	final blurBytesV = Bytes.alloc(48);
	final colBytes = Bytes.alloc(112);
	var device:Null<Device> = null;
	var out:Null<Texture> = null;
	var tmpA:Null<Texture> = null;
	var tmpB:Null<Texture> = null;
	var ow = 0;
	var oh = 0;
	var tw = 0;
	var th = 0;
	var blurSigma = 0.0;
	var matrix:Null<Array<Float>> = null;

	public function new() {}

	public static function of(key:{}):BackdropFilterPass {
		var p = perBox.get(key);
		if (p == null) perBox.set(key, p = new BackdropFilterPass());
		return p;
	}

	// Map CSS mix-blend-mode keyword to blend code (-1 normal, 0..10 separable, 11..14 non-separable, 15 plus-lighter).
	public static function blendCodeOf(mode:String):Int
		return switch mode {
			case "multiply": 0;
			case "screen": 1;
			case "overlay": 2;
			case "darken": 3;
			case "lighten": 4;
			case "color-dodge": 5;
			case "color-burn": 6;
			case "hard-light": 7;
			case "soft-light": 8;
			case "difference": 9;
			case "exclusion": 10;
			case "hue": 11;
			case "saturation": 12;
			case "color": 13;
			case "luminosity": 14;
			case "plus-lighter": 15;
			case _: -1;
		}

	public static function blenderOf(code:Int):Null<Blender>
		return switch code {
			case 0: Blend.multiply;
			case 1: Blend.screen;
			case 2: Blend.overlay;
			case 3: Blend.darken;
			case 4: Blend.lighten;
			case 5: Blend.colorDodge;
			case 6: Blend.colorBurn;
			case 7: Blend.hardLight;
			case 8: Blend.softLight;
			case 9: Blend.difference;
			case 10: Blend.exclusion;
			case 11: Blend.hue;
			case 12: Blend.saturation;
			case 13: Blend.color;
			case 14: Blend.luminosity;
			case 15: Blend.lighter;
			case _: null;
		}

	// Parse a CSS `backdrop-filter` computed term list into blur sigma + combined 4x5 color matrix + CPU Filter chain.
	public static function parse(terms:Array<CssTerm>):ParsedBackdropFilter {
		var blur = 0.0;
		var mat:Null<Array<Float>> = null;
		var cpu:Array<Filter> = [];

		inline function mulMatrix(m:Array<Float>) {
			if (mat == null) {
				mat = m.copy();
			} else {
				var a = mat;
				var out = [for (_ in 0...20) 0.0];
				for (row in 0...4) {
					var ro = row * 5;
					for (col in 0...4) {
						out[ro + col] = m[ro] * a[col] + m[ro + 1] * a[5 + col] + m[ro + 2] * a[10 + col] + m[ro + 3] * a[15 + col];
					}
					out[ro + 4] = m[ro] * a[4] + m[ro + 1] * a[9] + m[ro + 2] * a[14] + m[ro + 3] * a[19] + m[ro + 4];
				}
				mat = out;
			}
		}

		inline function numArg(args:Array<CssTerm>, def:Float):Float
			return switch args {
				case [Number(v, _)]: v;
				case [Percentage(p)]: p / 100.0;
				case _: def;
			}

		inline function angleArg(args:Array<CssTerm>):Float
			return switch args {
				case [Dimension(v, "deg")]: v;
				case [Dimension(v, "rad")]: v * 180 / Math.PI;
				case [Dimension(v, "grad")]: v * 0.9;
				case [Dimension(v, "turn")]: v * 360;
				case [Number(v, _)]: v;
				case _: 0;
			}

		for (t in terms) switch t {
			case Func("blur", args):
				var r = switch args {
					case [Dimension(v, _)]: v;
					case [Number(v, _)]: v;
					case _: 0.0;
				}
				if (r > 0) {
					blur = Math.sqrt(blur * blur + r * r);
					cpu.push(new Blur(r));
				}
			case Func("brightness", args):
				var v = Math.max(0, numArg(args, 1));
				var f = ColorMatrix.brightness(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("contrast", args):
				var v = Math.max(0, numArg(args, 1));
				var f = ColorMatrix.contrast(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("saturate", args):
				var v = Math.max(0, numArg(args, 1));
				var f = ColorMatrix.saturate(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("grayscale", args):
				var v = Math.max(0, Math.min(1, numArg(args, 1)));
				var f = ColorMatrix.grayscale(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("sepia", args):
				var v = Math.max(0, Math.min(1, numArg(args, 1)));
				var f = ColorMatrix.sepia(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("invert", args):
				var v = Math.max(0, Math.min(1, numArg(args, 1)));
				var f = ColorMatrix.invert(v);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("hue-rotate", args):
				var deg = angleArg(args);
				var f = ColorMatrix.hueRotate(deg);
				mulMatrix(f.m);
				cpu.push(f);
			case Func("opacity", args):
				var v = Math.max(0, Math.min(1, numArg(args, 1)));
				var f = ColorMatrix.opacity(v);
				mulMatrix(f.m);
				cpu.push(f);
			case _:
		}
		return {blur: blur, matrix: mat, cpuFilters: cpu};
	}

	// GPU / SoftGpu path via TextureCanvas + GpuHost
	public function draw(canvas:helder.engine.ui.Canvas, terms:Array<CssTerm>, x:Float, y:Float, w:Float, h:Float, radius:Float = 0.0,
			?corners:Corners):Bool {
		var g = Std.downcast(canvas, TextureCanvas), r = GpuHost.of(canvas);
		if (g == null || r == null || w <= 0 || h <= 0) return false;
		var parsed = parse(terms);
		if (parsed.blur <= 0 && parsed.matrix == null) return false;
		if (device != r.device) ready(r.device);
		blurSigma = parsed.blur;
		matrix = parsed.matrix;

		var s = r.scale;
		var reach = blurSigma > 0 ? Math.ceil(blurSigma * 3 + 2) : 0.0;
		backdrop.set(x - reach, y - reach, w + 2 * reach, h + 2 * reach);
		var pw = Std.int(Math.max(1, Math.ceil(w * s))), ph = Std.int(Math.max(1, Math.ceil(h * s)));
		if (pw != ow || ph != oh) {
			if (out != null) device.destroyTexture(out);
			out = device.createTexture({width: pw, height: ph, renderTarget: true});
			ow = pw;
			oh = ph;
		}
		g.pass(backdrop);
		r.beforePass(enc -> record(enc, x, y, w, h, s));
		g.gpuTexture(out, id, x, y, w, h, radius, corners);
		return true;
	}

	// Direct CPU Painter path (used by helder.engine.canvas.Canvas / headless / unit tests)
	public static function paintCpu(p:Painter, terms:Array<CssTerm>, x:Float, y:Float, w:Float, h:Float, ?radii:Array<Float>) {
		if (w <= 0 || h <= 0) return;
		var parsed = parse(terms);
		if (parsed.cpuFilters.length == 0) return;
		var snap = p.snapshot();
		if (snap == null || snap.width <= 0 || snap.height <= 0) return;
		// Transform element box through current matrix (handles translation/scale)
		var m = p.matrix;
		var sx = Math.sqrt(m.a * m.a + m.b * m.b);
		var sy = Math.sqrt(m.c * m.c + m.d * m.d);
		var px0 = Math.floor(m.a * x + m.c * y + m.e);
		var py0 = Math.floor(m.b * x + m.d * y + m.f);
		var px1 = Math.ceil(m.a * (x + w) + m.c * (y + h) + m.e);
		var py1 = Math.ceil(m.b * (x + w) + m.d * (y + h) + m.f);
		var pad = parsed.blur > 0 ? Std.int(Math.ceil(parsed.blur * Math.max(sx, sy) * 3)) : 0;
		var rw = px1 - px0, rh = py1 - py0;
		if (rw <= 0 || rh <= 0) return;
		var subW = rw + pad * 2, subH = rh + pad * 2;
		var sub = new Bitmap(subW, subH);
		var sw = snap.width, sh = snap.height;
		// Copy backdrop with edge-clamping into padded bitmap so blur has no dark border halo
		for (dy in 0...subH) {
			var srcY = py0 - pad + dy;
			if (srcY < 0) srcY = 0 else if (srcY >= sh) srcY = sh - 1;
			for (dx in 0...subW) {
				var srcX = px0 - pad + dx;
				if (srcX < 0) srcX = 0 else if (srcX >= sw) srcX = sw - 1;
				var so = (srcY * sw + srcX) * 4;
				var dd = (dy * subW + dx) * 4;
				sub.pixels.set(dd, snap.pixels.get(so));
				sub.pixels.set(dd + 1, snap.pixels.get(so + 1));
				sub.pixels.set(dd + 2, snap.pixels.get(so + 2));
				sub.pixels.set(dd + 3, snap.pixels.get(so + 3));
			}
		}
		for (f in parsed.cpuFilters) f.apply(sub);
		p.save();
		var clip = new Path();
		helder.engine.ui.box.Borders.rect(clip, x, y, w, h, radii);
		p.clip(clip);
		var paint = new Paint();
		p.drawImage(sub, pad, pad, rw, rh, x, y, w, h, paint, true);
		p.restore();
	}

	function ready(d:Device) {
		device = d;
		if (pipelines.exists(d)) return;
		var vb = d.createBuffer({size: 24, usage: Vertex});
		var data = Bytes.alloc(24);
		data.setFloat(0, -1);
		data.setFloat(4, -1);
		data.setFloat(8, 3);
		data.setFloat(12, -1);
		data.setFloat(16, -1);
		data.setFloat(20, 3);
		d.writeBuffer(vb, 0, data);
		triangles.set(d, vb);
		samplers.set(d, d.createSampler({filter: helder.gfx.Filter.Linear, wrap: helder.gfx.Wrap.Clamp}));
		var layout = [{stride: 8, attributes: [{location: 0, format: helder.gfx.VertexFormat.Float2, offset: 0}]}];
		var make = (desc:PipelineDesc) -> {
			desc.layout = layout;
			desc.colorFormat = RGBA8;
			return d.createPipeline(desc);
		};
		pipelines.set(d, [
			make(BackdropBlurShader.pipeline({blend: Opaque})),
			make(BackdropColorShader.pipeline({blend: Opaque}))
		]);
	}

	function record(enc:Encoder, x:Float, y:Float, w:Float, h:Float, s:Float) {
		if (backdrop.texture == null || out == null || backdrop.tw <= 0 || backdrop.th <= 0) return;
		var ps = pipelines.get(device), vb = triangles.get(device), samp = samplers.get(device);
		if (ps == null || vb == null || samp == null) return;
		var bw = backdrop.pw, bh = backdrop.ph, btw = backdrop.tw, bth = backdrop.th;
		var sigmaPx = blurSigma * s;

		// Element's region in backdrop pixel coordinates
		var reach = blurSigma > 0 ? Math.ceil(blurSigma * 3 + 2) : 0.0;
		var ex0 = (backdrop.fx + reach * s) - backdrop.px;
		var ey0 = (backdrop.fy + reach * s) - backdrop.py;
		var ew = w * s, eh = h * s;

		var srcTex:Texture = backdrop.texture;
		var srcW = btw, srcH = bth;
		var srcX0 = ex0, srcY0 = ey0, srcW0 = ew, srcH0 = eh;
		var clampLoX = 0.5 / btw, clampLoY = 0.5 / bth;
		var clampHiX = (bw - 0.5) / btw, clampHiY = (bh - 0.5) / bth;

		if (sigmaPx > 0.25) {
			if (bw != tw || bh != th) {
				if (tmpA != null) device.destroyTexture(tmpA);
				if (tmpB != null) device.destroyTexture(tmpB);
				tmpA = device.createTexture({width: bw, height: bh, renderTarget: true});
				tmpB = device.createTexture({width: bw, height: bh, renderTarget: true});
				tw = bw;
				th = bh;
			}
			// Horizontal blur: backdrop -> tmpA
			writeBlur(blurBytesH, 0, 0, bw / btw, bh / bth, 1.0 / btw, 0, sigmaPx, clampLoX, clampLoY, clampHiX, clampHiY);
			runPass(enc, ps[0], vb, tmpA, BackdropBlurShader.params.blur.block.binding, blurBytesH, BackdropBlurShader.params.source.binding, backdrop.texture, samp);
			// Vertical blur: tmpA -> (matrix != null ? tmpB : out)
			if (matrix != null) {
				writeBlur(blurBytesV, 0, 0, 1.0, 1.0, 0, 1.0 / bh, sigmaPx, 0.5 / bw, 0.5 / bh, (bw - 0.5) / bw, (bh - 0.5) / bh);
				runPass(enc, ps[0], vb, tmpB, BackdropBlurShader.params.blur.block.binding, blurBytesV, BackdropBlurShader.params.source.binding, tmpA, samp);
				srcTex = tmpB;
				srcW = bw;
				srcH = bh;
				clampLoX = 0.5 / bw;
				clampLoY = 0.5 / bh;
				clampHiX = (bw - 0.5) / bw;
				clampHiY = (bh - 0.5) / bh;
			} else {
				writeBlur(blurBytesV, ex0 / bw, ey0 / bh, ew / bw, eh / bh, 0, 1.0 / bh, sigmaPx, 0.5 / bw, 0.5 / bh, (bw - 0.5) / bw, (bh - 0.5) / bh);
				runPass(enc, ps[0], vb, out, BackdropBlurShader.params.blur.block.binding, blurBytesV, BackdropBlurShader.params.source.binding, tmpA, samp);
				return;
			}
		}

		// Color matrix pass (or copy) into `out`
		var m = matrix ?? [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];
		writeColor(colBytes, srcX0 / srcW, srcY0 / srcH, srcW0 / srcW, srcH0 / srcH, clampLoX, clampLoY, clampHiX, clampHiY, m);
		runPass(enc, ps[1], vb, out, BackdropColorShader.params.col.block.binding, colBytes, BackdropColorShader.params.source.binding, srcTex, samp);
	}

	static function writeBlur(b:Bytes, u0:Float, v0:Float, uw:Float, vh:Float, dx:Float, dy:Float, sigma:Float, loX:Float, loY:Float, hiX:Float, hiY:Float) {
		b.setFloat(0, u0);
		b.setFloat(4, v0);
		b.setFloat(8, uw);
		b.setFloat(12, vh);
		b.setFloat(16, dx);
		b.setFloat(20, dy);
		b.setFloat(24, sigma);
		b.setFloat(28, 0);
		b.setFloat(32, loX);
		b.setFloat(36, loY);
		b.setFloat(40, hiX);
		b.setFloat(44, hiY);
	}

	static function writeColor(b:Bytes, u0:Float, v0:Float, uw:Float, vh:Float, loX:Float, loY:Float, hiX:Float, hiY:Float, m:Array<Float>) {
		b.setFloat(0, u0);
		b.setFloat(4, v0);
		b.setFloat(8, uw);
		b.setFloat(12, vh);
		b.setFloat(16, loX);
		b.setFloat(20, loY);
		b.setFloat(24, hiX);
		b.setFloat(28, hiY);
		// r0..r3 (4 rows x 4 cols)
		for (r in 0...4) {
			var off = 32 + r * 16;
			b.setFloat(off, m[r * 5]);
			b.setFloat(off + 4, m[r * 5 + 1]);
			b.setFloat(off + 8, m[r * 5 + 2]);
			b.setFloat(off + 12, m[r * 5 + 3]);
		}
		// offset (col 4 of each row)
		b.setFloat(96, m[4]);
		b.setFloat(100, m[9]);
		b.setFloat(104, m[14]);
		b.setFloat(108, m[19]);
	}

	static function runPass(enc:Encoder, pipeline:Pipeline, vb:Buffer, target:Texture, uBind:Int, uniform:Bytes, tBind:Int, source:Texture, samp:Sampler) {
		enc.beginPass({colors: [{texture: target, load: Clear, clear: new helder.core.math.Vec4(0, 0, 0, 0)}]});
		enc.setPipeline(pipeline);
		enc.setVertexBuffer(0, vb);
		enc.setUniforms(uBind, uniform);
		enc.setTexture(tBind, source, samp);
		enc.draw(3);
		enc.endPass();
	}
}
