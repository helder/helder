package helder.js.dom;

import helder.engine.dom.DOMImplementation;
import helder.engine.dom.HTMLCanvasElement;
import helder.gfx.Stage;
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && !helder.soft)
import helder.engine.ui.Page;
import helder.engine.ui.box.UiPainter;
import helder.engine.ui.draw.Renderer;
import helder.gfx.Device;
import helder.gfx.Surface;
#end
import helder.js.Builtins;
import helder.js.Groups;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function boot() {
	Seed.libInit();
	Groups.installEvery();
	Eval.install();
	Dom.adopt(new DOMImplementation().createHTMLDocument());
}

private function runAsync(script:String):String {
	Eval.run("var __done = false, __err = null, __out = ''; (async () => { try { " + script + " } catch (e) { __err = String(e && e.stack ? e.stack : e); } finally { __done = true; } })();");
	Promises.drain();
	var err:Dynamic = Eval.run("__err");
	if (err != null && !helder.js.Lib.same(err, Seed.getUndefined())) throw "JS error: " + Seed.text(err);
	return Seed.text(Eval.run("__out"));
}

function tests() {
	describe("Wgsl", () -> {
		test("translates vertex and fragment shaders with structs and uniforms to MSL, GLSL, HLSL", () -> {
			var src = "
				struct Uniforms {
					tint: vec4<f32>,
				};
				struct VSOut {
					@builtin(position) pos: vec4<f32>,
					@location(0) color: vec4<f32>,
				};
				@group(0) @binding(0) var<uniform> u: Uniforms;

				@vertex
				fn vs_main(@location(0) position: vec2<f32>) -> VSOut {
					var out: VSOut;
					out.pos = vec4<f32>(position, 0.0, 1.0);
					out.color = u.tint;
					return out;
				}

				@fragment
				fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
					return in.color;
				}
			";
			var vs = Wgsl.translate(src, Vertex, "vs_main");
			equals(vs.code.msl.indexOf("vertex VSOut main0(") >= 0, true);
			equals(vs.code.msl.indexOf("[[attribute(0)]]") >= 0, true);
			equals(vs.code.msl.indexOf("[[position]]") >= 0, true);
			equals(vs.code.msl.indexOf("[[buffer(0)]]") >= 0, true);
			equals(vs.code.glsl.indexOf("#version 300 es") >= 0, true);
			equals(vs.code.glsl.indexOf("layout(location = 0) in vec2") >= 0, true);
			equals(vs.code.hlsl.indexOf("cbuffer _cb_u : register(b0)") >= 0, true);
			equals(vs.bindings.length, 1);
			equals(vs.bindings[0].group, 0);
			equals(vs.bindings[0].binding, 0);
			equals(vs.bindings[0].slot, 0);

			var fs = Wgsl.translate(src, Fragment, "fs_main");
			equals(fs.code.msl.indexOf("fragment float4 main0(") >= 0, true);
			equals(fs.code.msl.indexOf("[[stage_in]]") >= 0, true);
			equals(fs.code.glsl.indexOf("_fragColor") >= 0, true);
			equals(fs.code.hlsl.indexOf("SV_Target0") >= 0, true);
		});

		test("translates compute shaders with storage buffers and workgroup_size", () -> {
			var src = "
				@group(0) @binding(0) var<storage, read> input: array<f32>;
				@group(0) @binding(1) var<storage, read_write> output: array<f32>;

				@compute @workgroup_size(64, 1, 1)
				fn main(@builtin(global_invocation_id) id: vec3<u32>) {
					let i = id.x;
					output[i] = input[i] * 2.0 + 1.0;
				}
			";
			var cs = Wgsl.translate(src, Compute, "main");
			equals(cs.workgroupSize, [64, 1, 1]);
			equals(cs.bindings.length, 2);
			equals(cs.code.msl.indexOf("kernel void main0(") >= 0, true);
			equals(cs.code.msl.indexOf("[[thread_position_in_grid]]") >= 0, true);
			equals(cs.code.msl.indexOf("const device float* input [[buffer(0)]]") >= 0, true);
			equals(cs.code.msl.indexOf("device float* output [[buffer(1)]]") >= 0, true);
			equals(cs.code.glsl.indexOf("#version 310 es") >= 0, true);
			equals(cs.code.glsl.indexOf("local_size_x = 64") >= 0, true);
			// (a let's type in GLSL, which has no auto: the builtin's component, an element)
			equals(cs.code.glsl.indexOf("uint i = id.x;") >= 0, true);
			equals(cs.code.hlsl.indexOf("[numthreads(64, 1, 1)]") >= 0, true);
			equals(cs.code.hlsl.indexOf("RWByteAddressBuffer output : register(u1)") >= 0, true);
		});

		test("translates textureSample calls across MSL, GLSL, HLSL", () -> {
			var src = "
				@group(0) @binding(0) var mySampler: sampler;
				@group(0) @binding(1) var myTex: texture_2d<f32>;

				@fragment
				fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
					return textureSample(myTex, mySampler, uv);
				}
			";
			var fs = Wgsl.translate(src, Fragment, "fs");
			equals(fs.code.msl.indexOf("myTex.sample(mySampler, uv)") >= 0, true);
			equals(fs.code.glsl.indexOf("texture(myTex, uv)") >= 0, true);
			equals(fs.code.hlsl.indexOf("myTex.Sample(mySampler, uv)") >= 0, true);
		});

		test("a uniform's scalar after a vec3f is in its last 4 bytes", () -> {
			var src = "
				struct Scene { sun: vec3f, night: f32, }
				@group(0) @binding(0) var<uniform> u: Scene;
				@fragment fn fs() -> @location(0) vec4f {
					return vec4f(u.sun.xy, u.sun.z, u.night);
				}
			";
			var msl = Wgsl.translate(src, Fragment, "fs").code.msl;
			equals(msl.indexOf("alignas(16) packed_float3 sun;") >= 0, true);
			equals(msl.indexOf("float4(float3(u.sun).xy, float3(u.sun).z, u.night)") >= 0, true);
		});

		test("GLSL draws into a texture upside down, its rows top to bottom", () -> {
			var src = "@vertex fn vs(@location(0) p: vec2f) -> @builtin(position) vec4f { return vec4f(p, 0.0, 1.0); }";
			var glsl = Wgsl.translate(src, Vertex, "vs").code.glsl;
			equals(glsl.indexOf("gl_Position = vec4(_ret.x, -_ret.y, 2.0 * _ret.z - _ret.w, _ret.w);") >= 0, true);
		});
	});

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	describe("WebGpu", () -> {
		test("navigator.gpu feature detection, adapter/device acquisition, and usage constants", () -> {
			boot();
			var res = runAsync("
				const fmt = navigator.gpu.getPreferredCanvasFormat();
				const adapter = await navigator.gpu.requestAdapter();
				const device = await adapter.requestDevice();
				const flagsOk =
					GPUBufferUsage.MAP_READ === 1 &&
					GPUBufferUsage.COPY_SRC === 4 &&
					GPUBufferUsage.COPY_DST === 8 &&
					GPUBufferUsage.VERTEX === 32 &&
					GPUBufferUsage.UNIFORM === 64 &&
					GPUBufferUsage.STORAGE === 128 &&
					GPUTextureUsage.RENDER_ATTACHMENT === 16 &&
					GPUShaderStage.VERTEX === 1 &&
					GPUShaderStage.FRAGMENT === 2 &&
					GPUShaderStage.COMPUTE === 4 &&
					GPUMapMode.READ === 1 &&
					GPUMapMode.WRITE === 2 &&
					GPUColorWrite.ALL === 15;
				const ok =
					typeof navigator.gpu === 'object' &&
					(fmt === 'rgba8unorm' || fmt === 'bgra8unorm') &&
					adapter !== null &&
					typeof adapter.info.vendor === 'string' &&
					adapter.limits.maxTextureDimension2D >= 4096 &&
					device !== null &&
					device.queue !== null &&
					flagsOk;
				device.destroy();
				__out = String(ok);
			");
			equals(res, "true");
		});

		test("end-to-end Render Pipeline (Hello Triangle) onto canvas.getContext('webgpu') verifies RGBA pixels", () -> {
			boot();
			var res = runAsync("
				const canvas = document.createElement('canvas');
				canvas.width = 64;
				canvas.height = 64;
				const ctx = canvas.getContext('webgpu');
				const adapter = await navigator.gpu.requestAdapter();
				const device = await adapter.requestDevice();
				const format = navigator.gpu.getPreferredCanvasFormat();
				ctx.configure({ device, format, alphaMode: 'opaque' });

				const module = device.createShaderModule({
					code: `
						@vertex
						fn vs(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
							var pos = array<vec2<f32>, 3>(
								vec2<f32>(0.0, 0.8),
								vec2<f32>(-0.8, -0.8),
								vec2<f32>(0.8, -0.8)
							);
							return vec4<f32>(pos[vid], 0.0, 1.0);
						}

						@fragment
						fn fs() -> @location(0) vec4<f32> {
							return vec4<f32>(1.0, 0.0, 0.0, 1.0);
						}
					`
				});

				const pipeline = device.createRenderPipeline({
					layout: 'auto',
					vertex: { module, entryPoint: 'vs' },
					fragment: {
						module,
						entryPoint: 'fs',
						targets: [{ format }]
					},
					primitive: { topology: 'triangle-list' }
				});

				const tex = ctx.getCurrentTexture();
				const encoder = device.createCommandEncoder();
				const pass = encoder.beginRenderPass({
					colorAttachments: [{
						view: tex.createView(),
						clearValue: { r: 0.0, g: 0.0, b: 1.0, a: 1.0 },
						loadOp: 'clear',
						storeOp: 'store'
					}]
				});
				pass.setPipeline(pipeline);
				pass.draw(3);
				pass.end();

				// Also test copyTextureToBuffer readback
				const readBuf = device.createBuffer({
					size: 64 * 64 * 4,
					usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ
				});
				encoder.copyTextureToBuffer(
					{ texture: tex },
					{ buffer: readBuf, bytesPerRow: 64 * 4 },
					[64, 64, 1]
				);
				device.queue.submit([encoder.finish()]);

				await readBuf.mapAsync(GPUMapMode.READ);
				const px = new Uint8Array(readBuf.getMappedRange());
				// Corner (0,0) should be blue clear color (0, 0, 255, 255)
				const c0 = px[0] + ',' + px[1] + ',' + px[2] + ',' + px[3];
				// Center (32,32) is inside the red triangle (255, 0, 0, 255)
				const mid = (32 * 64 + 32) * 4;
				const cm = px[mid] + ',' + px[mid + 1] + ',' + px[mid + 2] + ',' + px[mid + 3];
				readBuf.unmap();
				window.__testCanvas = canvas;
				device.destroy();
				__out = c0 + '|' + cm;
			");
			equals(res, "0,0,255,255|255,0,0,255");

			// Also verify the canvas element itself received the presented bitmap!
			var canvasJs = Eval.run("window.__testCanvas");
			var el:HTMLCanvasElement = cast (cast canvasJs : Bind.JsDom).target;
			var bmp = el.bitmap();
			equals(bmp != null, true);
			equals(bmp.width, 64);
			equals(bmp.height, 64);
			// Corner pixel (0,0): blue
			equals([bmp.pixels.get(0), bmp.pixels.get(1), bmp.pixels.get(2), bmp.pixels.get(3)], [0, 0, 255, 255]);
			// Center pixel (32,32): red
			var mid = (32 * 64 + 32) * 4;
			equals([bmp.pixels.get(mid), bmp.pixels.get(mid + 1), bmp.pixels.get(mid + 2), bmp.pixels.get(mid + 3)], [255, 0, 0, 255]);
		});

		test("end-to-end Compute Pipeline doubles Float32Array storage buffer and reads back via mapAsync", () -> {
			boot();
			var res = runAsync("
				const adapter = await navigator.gpu.requestAdapter();
				const device = await adapter.requestDevice();

				const count = 16;
				const byteSize = count * 4;
				const inputData = new Float32Array(count);
				for (let i = 0; i < count; i++) inputData[i] = i + 1.5;

				const inBuf = device.createBuffer({
					size: byteSize,
					usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST
				});
				device.queue.writeBuffer(inBuf, 0, inputData);

				const outBuf = device.createBuffer({
					size: byteSize,
					usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_SRC
				});
				const readBuf = device.createBuffer({
					size: byteSize,
					usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ
				});

				const module = device.createShaderModule({
					code: `
						@group(0) @binding(0) var<storage, read> src: array<f32>;
						@group(0) @binding(1) var<storage, read_write> dst: array<f32>;

						@compute @workgroup_size(16)
						fn main(@builtin(global_invocation_id) id: vec3<u32>) {
							let i = id.x;
							dst[i] = src[i] * 2.0 + 10.0;
						}
					`
				});

				const pipeline = device.createComputePipeline({
					layout: 'auto',
					compute: { module, entryPoint: 'main' }
				});

				const bindGroup = device.createBindGroup({
					layout: pipeline.getBindGroupLayout(0),
					entries: [
						{ binding: 0, resource: { buffer: inBuf } },
						{ binding: 1, resource: { buffer: outBuf } }
					]
				});

				const encoder = device.createCommandEncoder();
				const pass = encoder.beginComputePass();
				pass.setPipeline(pipeline);
				pass.setBindGroup(0, bindGroup);
				pass.dispatchWorkgroups(1);
				pass.end();
				encoder.copyBufferToBuffer(outBuf, 0, readBuf, 0, byteSize);
				device.queue.submit([encoder.finish()]);

				await readBuf.mapAsync(GPUMapMode.READ);
				const out = new Float32Array(readBuf.getMappedRange());
				const vals = [];
				for (let i = 0; i < count; i++) vals.push(out[i]);
				readBuf.unmap();
				device.destroy();
				__out = vals.join(',');
			");
			var expected = [for (i in 0...16) Std.string((i + 1.5) * 2.0 + 10.0)].join(",");
			equals(res, expected);
		});

		test("end-to-end Render Pipeline with vertex buffer (mappedAtCreation) and uniform buffer", () -> {
			boot();
			var res = runAsync("
				const adapter = await navigator.gpu.requestAdapter();
				const device = await adapter.requestDevice();

				// Full-screen triangle via vertex buffer mappedAtCreation
				const verts = new Float32Array([-1, -1, 3, -1, -1, 3]);
				const vbuf = device.createBuffer({
					size: verts.byteLength,
					usage: GPUBufferUsage.VERTEX,
					mappedAtCreation: true
				});
				new Float32Array(vbuf.getMappedRange()).set(verts);
				vbuf.unmap();

				// Uniform color (0, 1, 0, 1) -> green
				const ubuf = device.createBuffer({
					size: 16,
					usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST
				});
				device.queue.writeBuffer(ubuf, 0, new Float32Array([0.0, 1.0, 0.0, 1.0]));

				const module = device.createShaderModule({
					code: `
						struct Uniforms { color: vec4<f32>, };
						@group(0) @binding(0) var<uniform> u: Uniforms;

						@vertex
						fn vs(@location(0) pos: vec2<f32>) -> @builtin(position) vec4<f32> {
							return vec4<f32>(pos, 0.0, 1.0);
						}

						@fragment
						fn fs() -> @location(0) vec4<f32> {
							return u.color;
						}
					`
				});

				const pipeline = device.createRenderPipeline({
					layout: 'auto',
					vertex: {
						module,
						entryPoint: 'vs',
						buffers: [{
							arrayStride: 8,
							attributes: [{ shaderLocation: 0, offset: 0, format: 'float32x2' }]
						}]
					},
					fragment: {
						module,
						entryPoint: 'fs',
						targets: [{ format: 'rgba8unorm' }]
					}
				});

				const bindGroup = device.createBindGroup({
					layout: pipeline.getBindGroupLayout(0),
					entries: [{ binding: 0, resource: { buffer: ubuf } }]
				});

				const tex = device.createTexture({
					size: [16, 16, 1],
					format: 'rgba8unorm',
					usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC
				});
				const readBuf = device.createBuffer({
					size: 16 * 16 * 4,
					usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ
				});

				const encoder = device.createCommandEncoder();
				const pass = encoder.beginRenderPass({
					colorAttachments: [{
						view: tex.createView(),
						clearValue: [0, 0, 0, 1],
						loadOp: 'clear',
						storeOp: 'store'
					}]
				});
				pass.setPipeline(pipeline);
				pass.setBindGroup(0, bindGroup);
				pass.setVertexBuffer(0, vbuf);
				pass.draw(3);
				pass.end();
				encoder.copyTextureToBuffer({ texture: tex }, { buffer: readBuf, bytesPerRow: 16 * 4 }, [16, 16, 1]);
				device.queue.submit([encoder.finish()]);

				await readBuf.mapAsync(GPUMapMode.READ);
				const px = new Uint8Array(readBuf.getMappedRange());
				const p = px[0] + ',' + px[1] + ',' + px[2] + ',' + px[3];
				readBuf.unmap();
				device.destroy();
				__out = p;
			");
			equals(res, "0,255,0,255");
		});

		#if !helder.soft
		test("a canvas on the page's own device is composited from its texture, resized and let go with the page", () -> {
			var gfx = Device.create(Surface.headless(40, 20)), r = new Renderer(gfx);
			UiPainter.lastDevice = gfx;
			var page = new Page(40, 20, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
			Seed.libInit();
			Groups.installEvery();
			Eval.install();
			Dom.adopt(page.document);
			page.document.body.innerHTML = '<canvas id=c width=40 height=20 style="position:fixed;top:0;left:0"></canvas>';
			// (the top half the scene's colour, its alpha 0: an opaque canvas ignores it)
			runAsync("
				const canvas = document.getElementById('c');
				const ctx = canvas.getContext('webgpu');
				const device = await (await navigator.gpu.requestAdapter()).requestDevice();
				ctx.configure({device, format: 'rgba8unorm'});
				const module = device.createShaderModule({code: `
					struct Scene { color: vec3f, mid: f32, }
					@group(0) @binding(0) var<uniform> u: Scene;
					@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
						return vec4f(f32(i & 1u) * 4. - 1., f32(i >> 1u) * 4. - 1., 0., 1.);
					}
					@fragment fn fs(@builtin(position) at: vec4f) -> @location(0) vec4f {
						return vec4f(select(vec3f(0., 0., 1.), u.color, at.y < u.mid), 0.);
					}`});
				const pipeline = device.createRenderPipeline({layout: 'auto', vertex: {module}, fragment: {module, targets: [{format: 'rgba8unorm'}]}});
				const buffer = device.createBuffer({size: 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST});
				const group = device.createBindGroup({layout: pipeline.getBindGroupLayout(0), entries: [{binding: 0, resource: {buffer}}]});
				window.draw = (...color) => {
					device.queue.writeBuffer(buffer, 0, new Float32Array([...color, canvas.height / 2]));
					const encoder = device.createCommandEncoder();
					const pass = encoder.beginRenderPass({colorAttachments: [{view: ctx.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store'}]});
					pass.setPipeline(pipeline);
					pass.setBindGroup(0, group);
					pass.draw(3);
					pass.end();
					device.queue.submit([encoder.finish()]);
				};
				__out = String(canvas.getContext('2d'));
			");
			function shown():Array<String> {
				page.update();
				var enc = gfx.beginFrame(), px = haxe.io.Bytes.alloc(40 * 20 * 4);
				r.begin(40, 20);
				page.paint(r);
				r.prepare(enc);
				enc.beginPass({colors: [{load: Clear, clear: new helder.core.math.Vec4(1, 1, 1, 1)}]});
				r.end(enc);
				enc.endPass();
				gfx.readPixels(px);
				gfx.endFrame();
				return [for (y in [4, 15]) StringTools.hex(px.getInt32((y * 40 + 20) * 4), 8)];
			}
			Eval.run("draw(1, 0, 0)");
			var first = shown();
			Eval.run("draw(0, 1, 0)");
			var second = shown();
			Eval.run("document.getElementById('c').width = 80; document.getElementById('c').height = 40; document.getElementById('c').style.width = '40px'; draw(1, 0, 0)");
			var resized = shown();
			var el:HTMLCanvasElement = cast page.document.getElementById("c");
			var readBack = el.bitmap() != null, before = gfx.textureBytes;
			WebGpu.release();
			Eval.run("draw(0, 1, 0)");
			var freed = before - gfx.textureBytes;
			UiPainter.lastDevice = null;
			gfx.dispose();
			equals(Seed.text(Eval.run("__out")), "null");
			equals([first, second, resized], [["FF0000FF", "FFFF0000"], ["FF00FF00", "FFFF0000"], ["FF0000FF", "FFFF0000"]]);
			equals(readBack, false);
			equals(freed, 80 * 40 * 4.0);
		});
		#end
	});
	#end
}
