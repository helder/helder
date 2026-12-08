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
import helder.js.Groups;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function boot() {
	Seed.libInit();
	Groups.installEvery();
	Eval.install();
	Dom.adopt(new DOMImplementation().createHTMLDocument());
}

private function runJs(script:String):String {
	Eval.run("var __err = null, __out = ''; try { " + script + " } catch (e) { __err = String(e && e.stack ? e.stack : e); }");
	var err:Dynamic = Eval.run("__err");
	if (err != null && !helder.js.Lib.same(err, Seed.getUndefined())) throw "JS error: " + Seed.text(err);
	return Seed.text(Eval.run("__out"));
}

function tests() {
	describe("GlslEs", () -> {
		test("preprocesses #define macros, function macros, and #if/#ifdef/#else/#endif", () -> {
			var src = "
				#define SCALE 2.0
				#define DOUBLE(x) ((x) * SCALE)
				#ifdef GL_ES
				precision highp float;
				#endif
				#if 1 + 1 == 2
				const float k = DOUBLE(3.0);
				#else
				const float k = 0.0;
				#endif
				#ifndef UNDEF_MACRO
				void main() { gl_FragColor = vec4(k); }
				#endif
			";
			var pp = GlslEs.preprocess(src);
			equals(pp.indexOf("((3.0) * 2.0)") >= 0, true);
			equals(pp.indexOf("const float k = 0.0") < 0, true);
			var parsed = GlslEs.parse(src, Fragment);
			equals(parsed.ok, true);
		});

		test("translates and links attributes, varyings, uniform arrays, matrices, and samplers to MSL/GLSL/HLSL", () -> {
			var vsSrc = "
				attribute vec3 aPos;
				attribute vec2 aUv;
				uniform mat4 uMvp;
				varying vec2 vUv;
				void main() {
					vUv = aUv;
					gl_Position = uMvp * vec4(aPos, 1.0);
				}
			";
			var fsSrc = "
				precision mediump float;
				uniform vec4 uTint[2];
				uniform sampler2D uTex;
				varying vec2 vUv;
				vec4 tintColor(vec4 c) {
					return c * uTint[0] + uTint[1];
				}
				void main() {
					gl_FragColor = tintColor(texture2D(uTex, vUv));
				}
			";
			var vs = GlslEs.parse(vsSrc, Vertex);
			var fs = GlslEs.parse(fsSrc, Fragment);
			equals(vs.ok, true);
			equals(fs.ok, true);

			var bound = new Map<String, Int>();
			bound.set("aUv", 2);
			var linked = GlslEs.link(vs, fs, bound);
			equals(linked.ok, true);
			equals(linked.attribs.length, 2);
			equals(linked.attribs[0].name, "aPos");
			equals(linked.attribs[0].location, 0);
			equals(linked.attribs[1].name, "aUv");
			equals(linked.attribs[1].location, 2);
			equals(linked.samplers.length, 1);
			equals(linked.samplers[0].name, "uTex");
			equals(linked.uboSize, 64 + 32); // mat4 (64) + vec4[2] (32)
			equals(linked.vertexCode.msl.indexOf("[[attribute(0)]]") >= 0, true);
			equals(linked.vertexCode.msl.indexOf("[[attribute(2)]]") >= 0, true);
			equals(linked.fragmentCode.msl.indexOf("uTex.sample(_s_uTex,") >= 0, true);
			equals(linked.fragmentCode.msl.indexOf("_u._u_uTint[0]") >= 0, true);
			equals(linked.fragmentCode.glsl.indexOf("#version 300 es") >= 0, true);
			equals(linked.fragmentCode.glsl.indexOf("texture(uTex,") >= 0, true);
			equals(linked.fragmentCode.hlsl.indexOf("uTex.Sample(_s_uTex,") >= 0, true);
		});
	});

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && !helder.soft)
	describe("WebGl", () -> {
		test("context creation, constants, parameters, extensions, and mutual exclusion", () -> {
			boot();
			var res = runJs("
				const c = document.createElement('canvas');
				c.width = 64;
				c.height = 48;
				const gl = c.getContext('webgl', { alpha: false, antialias: false });
				const same = c.getContext('experimental-webgl') === gl;
				const no2d = c.getContext('2d') === null;
				const noGpu = c.getContext('webgpu') === null;
				const attrs = gl.getContextAttributes();
				const prec = gl.getShaderPrecisionFormat(gl.FRAGMENT_SHADER, gl.HIGH_FLOAT);
				const exts = gl.getSupportedExtensions();
				const ok =
					gl instanceof WebGLRenderingContext &&
					same && no2d && noGpu &&
					gl.canvas === c &&
					gl.drawingBufferWidth === 64 &&
					gl.drawingBufferHeight === 48 &&
					attrs.alpha === false &&
					attrs.antialias === false &&
					attrs.depth === true &&
					gl.TRIANGLES === 4 &&
					gl.FLOAT === 0x1406 &&
					gl.ARRAY_BUFFER === 0x8892 &&
					gl.TEXTURE0 === 0x84C0 &&
					gl.TEXTURE3 === 0x84C3 &&
					WebGLRenderingContext.COLOR_BUFFER_BIT === 0x4000 &&
					gl.getError() === gl.NO_ERROR &&
					gl.getParameter(gl.MAX_TEXTURE_SIZE) >= 2048 &&
					prec.precision >= 23 &&
					exts.includes('OES_element_index_uint') &&
					gl.getExtension('OES_vertex_array_object') !== null &&
					gl.getExtension('ANGLE_instanced_arrays') !== null;
				__out = String(ok);
			");
			equals(res, "true");
			WebGl.release();
		});

		test("draws a solid colored triangle and verifies readPixels + toDataURL", () -> {
			boot();
			var res = runJs("
				const canvas = document.createElement('canvas');
				canvas.width = 64;
				canvas.height = 64;
				const gl = canvas.getContext('webgl');
				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, 'attribute vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }');
				gl.compileShader(vs);
				const fs = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs, 'precision mediump float; uniform vec4 uColor; void main() { gl_FragColor = uColor; }');
				gl.compileShader(fs);
				const prog = gl.createProgram();
				gl.attachShader(prog, vs);
				gl.attachShader(prog, fs);
				gl.linkProgram(prog);
				if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw gl.getProgramInfoLog(prog);
				gl.useProgram(prog);

				const buf = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, buf);
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0.8, -0.8, -0.8, 0.8, -0.8]), gl.STATIC_DRAW);
				const loc = gl.getAttribLocation(prog, 'aPos');
				gl.enableVertexAttribArray(loc);
				gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
				gl.uniform4f(gl.getUniformLocation(prog, 'uColor'), 1, 0, 0, 1);

				gl.viewport(0, 0, 64, 64);
				gl.clearColor(0, 0, 1, 1);
				gl.clear(gl.COLOR_BUFFER_BIT);
				gl.drawArrays(gl.TRIANGLES, 0, 3);

				const px = new Uint8Array(64 * 64 * 4);
				gl.readPixels(0, 0, 64, 64, gl.RGBA, gl.UNSIGNED_BYTE, px);
				// Bottom-left corner (0,0) = clear blue
				const c0 = px[0] + ',' + px[1] + ',' + px[2] + ',' + px[3];
				// Center (32,32) = triangle red
				const mid = (32 * 64 + 32) * 4;
				const cm = px[mid] + ',' + px[mid + 1] + ',' + px[mid + 2] + ',' + px[mid + 3];
				// Top-left corner (0, 63) = clear blue
				const tl = (63 * 64 + 0) * 4;
				const ctl = px[tl] + ',' + px[tl + 1] + ',' + px[tl + 2] + ',' + px[tl + 3];
				const url = canvas.toDataURL('image/png');
				__out = c0 + '|' + cm + '|' + ctl + '|' + url.startsWith('data:image/png;base64,');
			");
			equals(res, "0,0,255,255|255,0,0,255|0,0,255,255|true");
			WebGl.release();
		});

		test("draws a textured quad with 2x2 RGBA8 texture and verifies all 4 quadrants", () -> {
			boot();
			var res = runJs("
				const canvas = document.createElement('canvas');
				canvas.width = 64;
				canvas.height = 64;
				const gl = canvas.getContext('webgl');
				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, `
					attribute vec2 aPos;
					attribute vec2 aUv;
					varying vec2 vUv;
					void main() {
						vUv = aUv;
						gl_Position = vec4(aPos, 0.0, 1.0);
					}
				`);
				gl.compileShader(vs);
				const fs = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs, `
					precision mediump float;
					uniform sampler2D uTex;
					varying vec2 vUv;
					void main() {
						gl_FragColor = texture2D(uTex, vUv);
					}
				`);
				gl.compileShader(fs);
				const prog = gl.createProgram();
				gl.attachShader(prog, vs);
				gl.attachShader(prog, fs);
				gl.linkProgram(prog);
				if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw gl.getProgramInfoLog(prog);
				gl.useProgram(prog);

				// Interleaved pos(x,y) + uv(u,v) covering full quad
				const verts = new Float32Array([
					-1, -1, 0, 0,
					 1, -1, 1, 0,
					 1,  1, 1, 1,
					-1, -1, 0, 0,
					 1,  1, 1, 1,
					-1,  1, 0, 1
				]);
				const vbo = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
				gl.bufferData(gl.ARRAY_BUFFER, verts, gl.STATIC_DRAW);
				const pLoc = gl.getAttribLocation(prog, 'aPos');
				const uLoc = gl.getAttribLocation(prog, 'aUv');
				gl.enableVertexAttribArray(pLoc);
				gl.vertexAttribPointer(pLoc, 2, gl.FLOAT, false, 16, 0);
				gl.enableVertexAttribArray(uLoc);
				gl.vertexAttribPointer(uLoc, 2, gl.FLOAT, false, 16, 8);

				// 2x2 texture: row 0 (v=0, bottom) = [Red, Green]; row 1 (v=1, top) = [Blue, Yellow]
				const tex = gl.createTexture();
				gl.activeTexture(gl.TEXTURE0);
				gl.bindTexture(gl.TEXTURE_2D, tex);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([
					255, 0, 0, 255,    0, 255, 0, 255,
					0, 0, 255, 255,    255, 255, 0, 255
				]));
				gl.uniform1i(gl.getUniformLocation(prog, 'uTex'), 0);

				gl.viewport(0, 0, 64, 64);
				gl.drawArrays(gl.TRIANGLES, 0, 6);

				function sample(x, y) {
					const p = new Uint8Array(4);
					gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p);
					return p[0] + ',' + p[1] + ',' + p[2];
				}
				__out = [sample(16, 16), sample(48, 16), sample(16, 48), sample(48, 48)].join('|');
			");
			equals(res, "255,0,0|0,255,0|0,0,255|255,255,0");
			WebGl.release();
		});

		test("indexed drawElements + depth buffer occludes farther quad with nearer quad", () -> {
			boot();
			var res = runJs("
				const canvas = document.createElement('canvas');
				canvas.width = 64;
				canvas.height = 64;
				const gl = canvas.getContext('webgl', { depth: true });
				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, `
					attribute vec3 aPos;
					uniform mat4 uMat;
					void main() { gl_Position = uMat * vec4(aPos, 1.0); }
				`);
				gl.compileShader(vs);
				const fs = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs, `
					precision mediump float;
					uniform vec4 uColor;
					void main() { gl_FragColor = uColor; }
				`);
				gl.compileShader(fs);
				const prog = gl.createProgram();
				gl.attachShader(prog, vs);
				gl.attachShader(prog, fs);
				gl.linkProgram(prog);
				gl.useProgram(prog);

				const vbo = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
				// Near green quad at z = -0.5, far red quad at z = +0.5
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([
					-0.5, -0.5, -0.5,  0.5, -0.5, -0.5,  0.5, 0.5, -0.5,  -0.5, 0.5, -0.5,
					-0.8, -0.8,  0.5,  0.8, -0.8,  0.5,  0.8, 0.8,  0.5,  -0.8, 0.8,  0.5
				]), gl.STATIC_DRAW);
				const ibo = gl.createBuffer();
				gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
				gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint16Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]), gl.STATIC_DRAW);

				const loc = gl.getAttribLocation(prog, 'aPos');
				gl.enableVertexAttribArray(loc);
				gl.vertexAttribPointer(loc, 3, gl.FLOAT, false, 12, 0);
				gl.uniformMatrix4fv(gl.getUniformLocation(prog, 'uMat'), false, new Float32Array([
					1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1
				]));

				gl.viewport(0, 0, 64, 64);
				gl.enable(gl.DEPTH_TEST);
				gl.depthFunc(gl.LESS);
				gl.clearColor(0, 0, 0, 1);
				gl.clearDepth(1.0);
				gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);

				// Draw NEAR green quad FIRST, then FAR red quad SECOND -> center must stay GREEN!
				gl.uniform4f(gl.getUniformLocation(prog, 'uColor'), 0, 1, 0, 1);
				gl.drawElements(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 0);
				gl.uniform4f(gl.getUniformLocation(prog, 'uColor'), 1, 0, 0, 1);
				gl.drawElements(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 6 * 2);

				function sample(x, y) {
					const p = new Uint8Array(4);
					gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p);
					return p[0] + ',' + p[1] + ',' + p[2];
				}
				// Center (32,32) = near green, outer (12,12) = far red, corner (2,2) = clear black
				__out = [sample(32, 32), sample(12, 12), sample(2, 2)].join('|');
			");
			equals(res, "0,255,0|255,0,0|0,0,0");
			WebGl.release();
		});

		test("offscreen FBO render-to-texture + sampling + scissor test", () -> {
			boot();
			var res = runJs("
				const canvas = document.createElement('canvas');
				canvas.width = 32;
				canvas.height = 32;
				const gl = canvas.getContext('webgl');
				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, 'attribute vec2 aPos; varying vec2 vUv; void main() { vUv = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }');
				gl.compileShader(vs);
				const fs1 = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs1, 'precision mediump float; varying vec2 vUv; void main() { gl_FragColor = vUv.y < 0.5 ? vec4(1.0, 0.0, 0.0, 1.0) : vec4(0.0, 0.0, 1.0, 1.0); }');
				gl.compileShader(fs1);
				const p1 = gl.createProgram();
				gl.attachShader(p1, vs); gl.attachShader(p1, fs1); gl.linkProgram(p1);

				const fs2 = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs2, 'precision mediump float; uniform sampler2D uFbo; varying vec2 vUv; void main() { gl_FragColor = texture2D(uFbo, vUv); }');
				gl.compileShader(fs2);
				const p2 = gl.createProgram();
				gl.attachShader(p2, vs); gl.attachShader(p2, fs2); gl.linkProgram(p2);

				const vbo = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1, 3,-1, -1,3]), gl.STATIC_DRAW);

				const fboTex = gl.createTexture();
				gl.bindTexture(gl.TEXTURE_2D, fboTex);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 32, 32, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
				const fbo = gl.createFramebuffer();
				gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
				gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, fboTex, 0);
				const statusOk = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;

				gl.viewport(0, 0, 32, 32);
				gl.useProgram(p1);
				gl.enableVertexAttribArray(0);
				gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
				gl.drawArrays(gl.TRIANGLES, 0, 3);

				// Now render FBO texture onto default canvas with scissor clipping to left half
				gl.bindFramebuffer(gl.FRAMEBUFFER, null);
				gl.clearColor(0, 1, 0, 1);
				gl.clear(gl.COLOR_BUFFER_BIT);
				gl.enable(gl.SCISSOR_TEST);
				gl.scissor(0, 0, 16, 32);
				gl.useProgram(p2);
				gl.activeTexture(gl.TEXTURE0);
				gl.bindTexture(gl.TEXTURE_2D, fboTex);
				gl.uniform1i(gl.getUniformLocation(p2, 'uFbo'), 0);
				gl.drawArrays(gl.TRIANGLES, 0, 3);

				function sample(x, y) {
					const p = new Uint8Array(4);
					gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p);
					return p[0] + ',' + p[1] + ',' + p[2];
				}
				// (8, 8) bottom-left = red from FBO; (8, 24) top-left = blue from FBO; (24, 16) right half = scissored green clear
				__out = statusOk + '|' + sample(8, 8) + '|' + sample(8, 24) + '|' + sample(24, 16);
			");
			equals(res, "true|255,0,0|0,0,255|0,255,0");
			WebGl.release();
		});

		test("runs helder.io focus.js exact WebGL shader and verifies rendered pixels", () -> {
			boot();
			var focusSrc = sys.io.File.getContent("apps/site/public/focus.js");
			// Extract vertex and fragment shader strings directly from apps/site/public/focus.js
			var vStart = focusSrc.indexOf("const vertex = ");
			var fEnd = focusSrc.indexOf("// the same in WGSL");
			equals(vStart >= 0 && fEnd > vStart, true);
			var shaderDecls = focusSrc.substring(vStart, fEnd);

			var res = runJs(shaderDecls + "
				const canvas = document.createElement('canvas');
				canvas.width = 200;
				canvas.height = 200;
				const gl = canvas.getContext('webgl', { antialias: false, alpha: false });
				const prog = gl.createProgram();
				for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
					const sh = gl.createShader(type);
					gl.shaderSource(sh, source);
					gl.compileShader(sh);
					if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) throw gl.getShaderInfoLog(sh);
					gl.attachShader(prog, sh);
				}
				gl.bindAttribLocation(prog, 0, 'a');
				gl.linkProgram(prog);
				if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw gl.getProgramInfoLog(prog);
				gl.useProgram(prog);
				gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
				gl.enableVertexAttribArray(0);
				gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);

				const at = gl.getUniformLocation(prog, 'u');
				// Scene: 200x200, ratio=1, haze=1; sun centered at (100, 150) radius 45; letter far away; hole far away; night=0
				const scene = new Float32Array([
					200, 200, 1, 1,
					100, 150, 45, 0,
					-500, -500, 10, 0,
					-500, -500, 10, 0
				]);
				gl.viewport(0, 0, 200, 200);
				gl.uniform4fv(at, scene);
				gl.drawArrays(gl.TRIANGLES, 0, 3);

				function sample(x, y) {
					const p = new Uint8Array(4);
					gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p);
					return [p[0], p[1], p[2], p[3]];
				}
				// Top-left pixel (WebGL y=190 -> page p.y=10, outside sun): white background (255,255,255)
				const bg = sample(10, 190);
				// Sun center (page p=(100,150) -> WebGL y=200-150=50): warm orange/pink/amber (R > 240, B < 140)
				const sun = sample(100, 50);
				const ok = bg[0] >= 250 && bg[1] >= 250 && bg[2] >= 250 && bg[3] === 255
					&& sun[0] >= 240 && sun[2] < 140 && sun[3] === 255;
				__out = ok + '|' + bg.join(',') + '|' + sun.join(',');
			");
			equals(StringTools.startsWith(res, "true|"), true);
			WebGl.release();
		});

		test("alpha blending, TRIANGLE_FAN, UNSIGNED_BYTE indices, OES_vertex_array_object, and ANGLE_instanced_arrays", () -> {
			boot();
			var res = runJs("
				const canvas = document.createElement('canvas');
				canvas.width = 64;
				canvas.height = 64;
				const gl = canvas.getContext('webgl');
				const vaoExt = gl.getExtension('OES_vertex_array_object');
				const instExt = gl.getExtension('ANGLE_instanced_arrays');

				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, `
					attribute vec2 aPos;
					attribute vec2 aOffset;
					attribute vec4 aColor;
					varying vec4 vColor;
					void main() {
						vColor = aColor;
						gl_Position = vec4(aPos + aOffset, 0.0, 1.0);
					}
				`);
				gl.compileShader(vs);
				const fs = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs, `
					precision mediump float;
					varying vec4 vColor;
					void main() { gl_FragColor = vColor; }
				`);
				gl.compileShader(fs);
				const prog = gl.createProgram();
				gl.attachShader(prog, vs); gl.attachShader(prog, fs); gl.linkProgram(prog);
				gl.useProgram(prog);

				const pLoc = gl.getAttribLocation(prog, 'aPos');
				const oLoc = gl.getAttribLocation(prog, 'aOffset');
				const cLoc = gl.getAttribLocation(prog, 'aColor');

				const vao = vaoExt.createVertexArrayOES();
				vaoExt.bindVertexArrayOES(vao);

				const vbo = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
				// Small square via TRIANGLE_FAN (4 vertices)
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-0.3,-0.3, 0.3,-0.3, 0.3,0.3, -0.3,0.3]), gl.STATIC_DRAW);
				gl.enableVertexAttribArray(pLoc);
				gl.vertexAttribPointer(pLoc, 2, gl.FLOAT, false, 0, 0);

				const offBuf = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, offBuf);
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-0.5, 0.0, 0.5, 0.0]), gl.STATIC_DRAW);
				gl.enableVertexAttribArray(oLoc);
				gl.vertexAttribPointer(oLoc, 2, gl.FLOAT, false, 0, 0);
				instExt.vertexAttribDivisorANGLE(oLoc, 1);

				// Constant disabled attribute aColor = semi-transparent red (1, 0, 0, 0.5)
				gl.disableVertexAttribArray(cLoc);
				gl.vertexAttrib4f(cLoc, 1, 0, 0, 0.5);

				const ibo = gl.createBuffer();
				gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
				gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint8Array([0, 1, 2, 3]), gl.STATIC_DRAW);

				gl.viewport(0, 0, 64, 64);
				gl.clearColor(0, 0, 1, 1);
				gl.clear(gl.COLOR_BUFFER_BIT);
				gl.enable(gl.BLEND);
				gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
				instExt.drawElementsInstancedANGLE(gl.TRIANGLE_FAN, 4, gl.UNSIGNED_BYTE, 0, 2);

				function sample(x, y) {
					const p = new Uint8Array(4);
					gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p);
					return [p[0], p[1], p[2]];
				}
				// Left instance center (16, 32) and right instance center (48, 32): ~50% red + 50% blue (~128, 0, 128)
				const left = sample(16, 32);
				const right = sample(48, 32);
				const center = sample(32, 32); // untouched blue
				const ok = Math.abs(left[0] - 128) <= 3 && left[1] === 0 && Math.abs(left[2] - 128) <= 3
					&& Math.abs(right[0] - 128) <= 3 && right[1] === 0 && Math.abs(right[2] - 128) <= 3
					&& center[0] === 0 && center[1] === 0 && center[2] === 255;
				vaoExt.deleteVertexArrayOES(vao);
				__out = ok + '|' + left.join(',') + '|' + right.join(',') + '|' + center.join(',');
			");
			equals(StringTools.startsWith(res, "true|"), true);
			WebGl.release();
		});

		test("zero-readback GPU compositing onto Page's own Device, resize, and release", () -> {
			var gfx = Device.create(Surface.headless(40, 20)), r = new Renderer(gfx);
			UiPainter.lastDevice = gfx;
			var page = new Page(40, 20, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
			Seed.libInit();
			Groups.installEvery();
			Eval.install();
			Dom.adopt(page.document);
			page.document.body.innerHTML = '<canvas id=c width=40 height=20 style="position:fixed;top:0;left:0"></canvas>';
			runJs("
				const canvas = document.getElementById('c');
				const gl = canvas.getContext('webgl', { alpha: false });
				const vs = gl.createShader(gl.VERTEX_SHADER);
				gl.shaderSource(vs, 'attribute vec2 a; void main() { gl_Position = vec4(a, 0.0, 1.0); }');
				gl.compileShader(vs);
				const fs = gl.createShader(gl.FRAGMENT_SHADER);
				gl.shaderSource(fs, 'precision mediump float; uniform vec3 uCol; uniform float uMid; void main() { gl_FragColor = vec4(gl_FragCoord.y > uMid ? uCol : vec3(0.0, 0.0, 1.0), 0.0); }');
				gl.compileShader(fs);
				const prog = gl.createProgram();
				gl.attachShader(prog, vs); gl.attachShader(prog, fs);
				gl.bindAttribLocation(prog, 0, 'a');
				gl.linkProgram(prog);
				gl.useProgram(prog);
				gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
				gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1, 3,-1, -1,3]), gl.STATIC_DRAW);
				gl.enableVertexAttribArray(0);
				gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
				const cLoc = gl.getUniformLocation(prog, 'uCol');
				const mLoc = gl.getUniformLocation(prog, 'uMid');
				window.draw = (r, g, b) => {
					gl.viewport(0, 0, canvas.width, canvas.height);
					gl.uniform3f(cLoc, r, g, b);
					gl.uniform1f(mLoc, canvas.height / 2);
					gl.drawArrays(gl.TRIANGLES, 0, 3);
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
				// y=4 is top half (gl_FragCoord.y > mid -> uCol); y=15 is bottom half (gl_FragCoord.y < mid -> blue)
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
			WebGpu.release(); // releases WebGL too!
			var freed = before - gfx.textureBytes;
			UiPainter.lastDevice = null;
			gfx.dispose();
			equals(Seed.text(Eval.run("__out")), "null");
			equals([first, second, resized], [["FF0000FF", "FFFF0000"], ["FF00FF00", "FFFF0000"], ["FF0000FF", "FFFF0000"]]);
			equals(readBack, false);
			equals(freed > 0, true);
		});
	});
	#end
}
