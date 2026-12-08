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

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && !helder.soft)
// a script's result with a WebGL 2 context (gl, 4 by 4) and helpers: program, px (a pixel read), quad (drawn from gl_VertexID)
private function gl2(script:String):String
	return runJs("
		const gl = Object.assign(document.createElement('canvas'), {width: 4, height: 4}).getContext('webgl2', {antialias: false});
		const program = (vs, fs) => {
			const p = gl.createProgram();
			for (const [type, source] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
				const s = gl.createShader(type);
				gl.shaderSource(s, '#version 300 es\\nprecision highp float; precision highp int; precision highp sampler3D; precision highp sampler2DArray; precision highp sampler2DShadow; precision highp usampler2D;' + source);
				gl.compileShader(s);
				if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(s));
				gl.attachShader(p, s);
			}
			gl.linkProgram(p);
			if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(p));
			gl.useProgram(p);
			return p;
		};
		const px = (x = 1, y = 1) => {
			const b = new Uint8Array(4);
			gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, b);
			return b.join();
		};
		const QUAD = 'out vec2 uv; void main() { uv = vec2(gl_VertexID & 1, gl_VertexID >> 1); gl_Position = vec4(uv * 2. - 1., 0, 1); }';
		const quad = fs => {
			const p = program(QUAD, 'in vec2 uv; out vec4 color;' + fs);
			gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
			return p;
		};
		const target = (format, at = gl.COLOR_ATTACHMENT0) => {
			const t = gl.createTexture();
			gl.bindTexture(gl.TEXTURE_2D, t);
			gl.texStorage2D(gl.TEXTURE_2D, 1, format, 4, 4);
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
			gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
			gl.framebufferTexture2D(gl.FRAMEBUFFER, at, gl.TEXTURE_2D, t, 0);
			return t;
		};
		const out = [];
		" + script + "
		out.push('error ' + gl.getError());
		__out = out.join(' ');
	");
#end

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
			var pp = new GlslPre(src, []).text;
			equals(pp.split(" ").join("").indexOf("((3.0)*2.0)") >= 0, true);
			equals(pp.indexOf("const float k = 0.0") < 0, true);
			var parsed = GlslEs.parse(src, Fragment, []);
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
			var vs = GlslEs.parse(vsSrc, Vertex, []);
			var fs = GlslEs.parse(fsSrc, Fragment, []);
			equals(vs.infoLog, "");
			equals(fs.infoLog, "");

			var bound = new Map<String, Int>();
			bound.set("aUv", 2);
			var linked = GlslEs.link(vs, fs, bound);
			equals(linked.infoLog, "");
			var l = linked.layout;
			equals([for (a in l.attribs) a.name + a.location].join(" "), "aPos0 aUv2");
			equals([for (s in linked.samplers) s.name].join(" "), "uTex");
			equals(l.uboSize, 64 + 32); // mat4 (64) + vec4[2] (32)
			equals(GlslEmit.emit(vs, linked, true).indexOf("[[attribute(2)]]") >= 0, true);
			equals(GlslEmit.emit(fs, linked, true).indexOf(".sample(") >= 0, true);
			equals(GlslEmit.emit(fs, linked, false).indexOf(".Sample(") >= 0, true);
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

	describe("WebGl 2", () -> {
		test("context and constants", () -> {
			boot();
			equals(gl2("
				out.push(gl instanceof WebGL2RenderingContext, gl.getParameter(gl.VERSION).startsWith('WebGL 2.0'), gl.INVALID_INDEX, gl.canvas.getContext('webgl'));
				out.push(gl.getParameter(gl.MAX_DRAW_BUFFERS) >= 4, gl.getExtension('EXT_color_buffer_float') != null);
			"), "true true 4294967295  true true error 0");
		});

		test("gl_VertexID and gl_InstanceID without buffers", () -> {
			boot();
			equals(gl2("
				program('flat out int id; void main() { id = gl_InstanceID; vec2 p = vec2(gl_VertexID & 1, gl_VertexID >> 1);'
					+ 'gl_Position = vec4(vec2(float(id) - 1. + p.x, p.y * 2. - 1.), 0, 1); }',
					'flat in int id; out vec4 color; void main() { color = id == 0 ? vec4(1, 0, 0, 1) : vec4(0, 1, 0, 1); }');
				gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, 2);
				out.push(px(0), px(3));
			"), "255,0,0,255 0,255,0,255 error 0");
		});

		test("vertex arrays, divisors and integer attributes", () -> {
			boot();
			equals(gl2("
				program('in vec2 p; in float x; in uvec4 c; in int n; flat out uvec4 k; void main() { k = n == -2 ? c : uvec4(7); gl_Position = vec4(p.x + x, p.y, 0, 1); }',
					'flat in uvec4 k; out vec4 color; void main() { color = vec4(k) / 10.; }');
				const p = gl.getParameter(gl.CURRENT_PROGRAM), a = gl.createVertexArray();
				const attribute = (name, data, size, divisor, type) => {
					const at = gl.getAttribLocation(p, name);
					gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
					gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW);
					gl.enableVertexAttribArray(at);
					if (type) gl.vertexAttribIPointer(at, size, type, 0, 0);
					else gl.vertexAttribPointer(at, size, gl.FLOAT, false, 0, 0);
					gl.vertexAttribDivisor(at, divisor);
				};
				gl.bindVertexArray(a);
				attribute('p', new Float32Array([-1, -1, 0, -1, -1, 1, 0, 1]), 2, 0);
				attribute('x', new Float32Array([0, 1]), 1, 1);
				attribute('c', new Uint8Array([10, 0, 0, 10, 0, 0, 10, 10]), 4, 1, gl.UNSIGNED_BYTE);
				attribute('n', new Int16Array([-2, -2, -2, -2]), 1, 0, gl.SHORT);
				gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer());
				gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint16Array([0, 1, 2, 2, 1, 3]), gl.STATIC_DRAW);
				gl.bindVertexArray(null);
				out.push(gl.getParameter(gl.ELEMENT_ARRAY_BUFFER_BINDING));
				gl.bindVertexArray(a);
				gl.drawElementsInstanced(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 0, 2);
				out.push(px(0), px(3));
			"), " 255,0,0,255 0,0,255,255 error 0");
		});

		test("uniform blocks, by base and by range", () -> {
			boot();
			equals(gl2("
				const p = program(QUAD, 'layout(std140) uniform Light { float power; vec3 tint[2]; }; in vec2 uv; out vec4 color; void main() { color = vec4(tint[1] * power, 1); }');
				const i = gl.getUniformBlockIndex(p, 'Light'), b = gl.createBuffer();
				out.push(gl.getActiveUniformBlockName(p, i), gl.getActiveUniformBlockParameter(p, i, gl.UNIFORM_BLOCK_DATA_SIZE));
				out.push(gl.getActiveUniforms(p, gl.getUniformIndices(p, ['power', 'tint[0]']), gl.UNIFORM_OFFSET));
				gl.uniformBlockBinding(p, i, 3);
				const data = new Float32Array(64 + 12);
				data[0] = 1; data[8] = 1; data[64] = 1; data[64 + 9] = 1;
				gl.bindBuffer(gl.UNIFORM_BUFFER, b);
				gl.bufferData(gl.UNIFORM_BUFFER, data, gl.DYNAMIC_DRAW);
				gl.bindBufferBase(gl.UNIFORM_BUFFER, 3, b);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
				gl.bindBufferRange(gl.UNIFORM_BUFFER, 3, b, 256, 48);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
			"), "Light 48 0,16 255,0,0,255 0,255,0,255 error 0");
		});

		test("several render targets, cleared apart, and a blit", () -> {
			boot();
			equals(gl2("
				const f = gl.createFramebuffer();
				gl.bindFramebuffer(gl.FRAMEBUFFER, f);
				target(gl.RGBA8);
				target(gl.RGBA8, gl.COLOR_ATTACHMENT1);
				gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
				gl.clearBufferfv(gl.COLOR, 1, [0, 0, 1, 1]);
				gl.readBuffer(gl.COLOR_ATTACHMENT1);
				out.push(px());
				program(QUAD, 'layout(location = 0) out vec4 a; layout(location = 1) out vec4 b; void main() { a = vec4(1, 0, 0, 1); b = vec4(0, 1, 0, 1); }');
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
				gl.readBuffer(gl.COLOR_ATTACHMENT0);
				out.push(px());
				gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null);
				gl.blitFramebuffer(0, 0, 4, 4, 0, 0, 2, 4, gl.COLOR_BUFFER_BIT, gl.NEAREST);
				gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
				out.push(px(1), px(3));
			"), "0,0,255,255 0,255,0,255 255,0,0,255 255,0,0,255 0,0,0,0 error 0");
		});

		test("a multisampled renderbuffer resolved", () -> {
			boot();
			equals(gl2("
				const ms = gl.createFramebuffer(), f = gl.createFramebuffer(), r = gl.createRenderbuffer();
				gl.bindFramebuffer(gl.FRAMEBUFFER, ms);
				gl.bindRenderbuffer(gl.RENDERBUFFER, r);
				gl.renderbufferStorageMultisample(gl.RENDERBUFFER, 4, gl.RGBA8, 4, 4);
				gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, r);
				out.push(gl.getRenderbufferParameter(gl.RENDERBUFFER, gl.RENDERBUFFER_SAMPLES));
				quad('void main() { color = vec4(0, 1, 1, 1); }');
				gl.bindFramebuffer(gl.FRAMEBUFFER, f);
				target(gl.RGBA8);
				gl.bindFramebuffer(gl.READ_FRAMEBUFFER, ms);
				gl.blitFramebuffer(0, 0, 4, 4, 0, 0, 4, 4, gl.COLOR_BUFFER_BIT, gl.NEAREST);
				gl.bindFramebuffer(gl.READ_FRAMEBUFFER, f);
				out.push(px());
			"), "4 0,255,255,255 error 0");
		});

		test("float targets keep what is past 1", () -> {
			boot();
			equals(gl2("
				gl.getExtension('EXT_color_buffer_float');
				gl.bindFramebuffer(gl.FRAMEBUFFER, gl.createFramebuffer());
				for (const format of [gl.RGBA16F, gl.RGBA32F]) {
					target(format);
					quad('void main() { color = vec4(2.5, -4, 0.5, 1); }');
					const b = new Float32Array(4);
					gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.FLOAT, b);
					out.push(b.join());
				}
			"), "2.5,-4,0.5,1 2.5,-4,0.5,1 error 0");
		});

		test("3D and array textures, part of a source read", () -> {
			boot();
			equals(gl2("
				for (const [kind, type] of [[gl.TEXTURE_3D, 'sampler3D'], [gl.TEXTURE_2D_ARRAY, 'sampler2DArray']]) {
					gl.bindTexture(kind, gl.createTexture());
					gl.texImage3D(kind, 0, gl.R8, 1, 1, 2, 0, gl.RED, gl.UNSIGNED_BYTE, null);
					gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
					gl.texSubImage3D(kind, 0, 0, 0, 1, 1, 1, 1, gl.RED, gl.UNSIGNED_BYTE, new Uint8Array([9, 9, 255]), 2);
					gl.texParameteri(kind, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
					gl.texParameteri(kind, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
					quad('uniform ' + type + ' t; void main() { color = vec4(texelFetch(t, ivec3(0, 0, 1), 0).r, texture(t, vec3(.5, .5, 0)).r, textureSize(t, 0).z == 2 ? 1 : 0, 1); }');
					out.push(px());
				}
			"), "255,0,255,255 255,0,255,255 error 0");
		});

		test("unpack's row length and skips, a sampler object, sRGB and integer textures", () -> {
			boot();
			equals(gl2("
				gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
				gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 2);
				gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, 1);
				gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 1);
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.SRGB8_ALPHA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 188, 255, 0, 255]));
				const s = gl.createSampler();
				gl.samplerParameteri(s, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
				gl.samplerParameteri(s, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
				gl.bindSampler(0, s);
				quad('uniform sampler2D t; void main() { color = texture(t, uv); }');
				out.push(px());
				for (const k of [gl.UNPACK_ROW_LENGTH, gl.UNPACK_SKIP_PIXELS, gl.UNPACK_SKIP_ROWS]) gl.pixelStorei(k, 0);
				gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32UI, 1, 1, 0, gl.RGBA_INTEGER, gl.UNSIGNED_INT, new Uint32Array([0xffffffff, 5, 0, 0]));
				quad('uniform usampler2D t; void main() { uvec4 v = texelFetch(t, ivec2(0), 0); color = vec4(v.x == 0xffffffffu, v.y == 5u, v.z, 1); }');
				out.push(px());
			"), "128,255,0,255 255,255,0,255 error 0");
		});

		test("a depth texture compared by its sampler", () -> {
			boot();
			equals(gl2("
				gl.bindFramebuffer(gl.FRAMEBUFFER, gl.createFramebuffer());
				const t = target(gl.DEPTH_COMPONENT24, gl.DEPTH_ATTACHMENT);
				gl.clearDepth(.5);
				gl.clear(gl.DEPTH_BUFFER_BIT);
				gl.bindFramebuffer(gl.FRAMEBUFFER, null);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_COMPARE_MODE, gl.COMPARE_REF_TO_TEXTURE);
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_COMPARE_FUNC, gl.LEQUAL);
				quad('uniform sampler2DShadow t; void main() { color = vec4(texture(t, vec3(uv, .4)), texture(t, vec3(uv, .6)), 0, 1); }');
				out.push(px());
			"), "255,0,0,255 error 0");
		});

		test("GLSL ES 3.00: switch, arrays, non-square matrices, bits, structs, out parameters", () -> {
			boot();
			equals(gl2("
				quad('struct S { vec2 a[2]; float b; }; const float w[3] = float[](.25, .5, 1.); uniform mat2x3 m; uniform uint n;'
					+ 'void two(in S s, out float x, inout vec3 y) { x = s.a[1].y * s.b; y.zx += 1.; }'
					+ 'int pick(uint i) { switch (int(i)) { case 0: return 5; case 3: { int k = 0; for (int j = 0; j < 4; ++j) k += j; return k; } default: break; } return 9; }'
					+ 'void main() { S s = S(vec2[2](vec2(0), vec2(0, 4)), .25); float x; vec3 y = vec3(0); two(s, x, y);'
					+ 'vec3 v = m * vec2(1, 2); vec2 q = v * m; mat3 i = inverse(mat3(2)); color = vec4(x * w[2], pick(n) == 6 && v == vec3(9, 12, 15) && q == vec2(78, 186) ? 1 : 0,'
					+ 'y == vec3(1, 0, 1) && i[1][1] == .5 && (floatBitsToInt(1.) >> 23) == 127 && w.length() == 3 && (7u % 4u) == 3u ? 1 : 0, 1); }');
				const p = gl.getParameter(gl.CURRENT_PROGRAM);
				gl.uniformMatrix2x3fv(gl.getUniformLocation(p, 'm'), false, new Float32Array([9, 1, 2, 3, 4, 5, 6]), 1, 6);
				gl.uniform1ui(gl.getUniformLocation(p, 'n'), 3);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
			"), "255,255,255,255 error 0");
		});

		test("WEBGL_multi_draw and gl_DrawID", () -> {
			boot();
			equals(gl2("
				const multi = gl.getExtension('WEBGL_multi_draw');
				const p = gl.createProgram();
				const sources = ['#extension GL_ANGLE_multi_draw : require\\nflat out int id; void main() { id = gl_DrawID; vec2 p = vec2(gl_VertexID & 1, (gl_VertexID & 3) >> 1);'
					+ 'gl_Position = vec4(vec2(float(id) - 1. + p.x, p.y * 2. - 1.), 0, 1); }', 'precision highp float; flat in int id; out vec4 color; void main() { color = vec4(id, 1 - id, 0, 1); }'];
				for (const i of [0, 1]) {
					const s = gl.createShader(i ? gl.FRAGMENT_SHADER : gl.VERTEX_SHADER);
					gl.shaderSource(s, '#version 300 es\\n' + sources[i]);
					gl.compileShader(s);
					out.push(gl.getShaderInfoLog(s));
					gl.attachShader(p, s);
				}
				gl.linkProgram(p);
				gl.useProgram(p);
				multi.multiDrawArraysWEBGL(gl.TRIANGLE_STRIP, [0, 4], 0, new Int32Array([4, 4]), 0, 2);
				out.push(px(0), px(3));
			"), "  0,255,0,255 255,0,0,255 error 0");
		});

		test("many draws of one program into the drawing buffer", () -> {
			boot();
			equals(gl2("
				const p = program('uniform float x; uniform mat3 turn[2]; void main() { vec2 p = vec2(gl_VertexID & 1, gl_VertexID >> 1);'
					+ 'gl_Position = vec4((turn[1] * vec3(x + p.x / 2., p.y * 2. - 1., 1)).xy, 0, 1); }', 'uniform vec3 c; out vec4 color; void main() { color = vec4(c, 1); }');
				gl.enable(gl.DEPTH_TEST);
				gl.uniformMatrix3fv(gl.getUniformLocation(p, 'turn[1]'), false, [1, 0, 0, 0, 1, 0, 0, 0, 1]);
				for (let i = 0; i < 4; i++) {
					gl.uniform1f(gl.getUniformLocation(p, 'x'), i / 2 - 1);
					gl.uniform3f(gl.getUniformLocation(p, 'c'), i & 1, i >> 1, 1);
					gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				}
				out.push(px(0), px(1), px(2), px(3));
			"), "0,0,255,255 255,0,255,255 0,255,255,255 255,255,255,255 error 0");
		});

		test("a page drawn by the CPU shows every draw of a frame, a read between them ends none", () -> {
			var page = new Page(8, 4, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
			Seed.libInit();
			Groups.installEvery();
			Eval.install();
			Dom.adopt(page.document);
			page.document.body.innerHTML = '<canvas id=c width=8 height=4 style="position:fixed;top:0;left:0"></canvas>';
			runJs("
				const gl = document.getElementById('c').getContext('webgl2', {antialias: false});
				gl.enable(gl.SCISSOR_TEST);
				window.fill = (x, r, g) => {
					gl.scissor(x, 0, 2, 4);
					gl.clearColor(r, g, 0, 1);
					gl.clear(gl.COLOR_BUFFER_BIT);
				};
			");
			function shown():Array<String> {
				page.update();
				var c = new helder.engine.ui.draw.soft.SoftCanvas(), px = haxe.io.Bytes.alloc(8 * 4 * 4);
				c.begin(8, 4, helder.core.Color.WHITE);
				page.paint(c);
				c.readPixels(px);
				return [for (x in [1, 3, 5]) StringTools.hex(px.getInt32((2 * 8 + x) * 4), 8)];
			}
			Eval.run("fill(0, 1, 0); document.getElementById('c').toDataURL(); fill(2, 0, 1)");
			var first = shown();
			Eval.run("fill(4, 1, 0)");
			equals([first, shown()].map(p -> p.join(" ")), ["FF0000FF FF00FF00 FFFFFFFF", "FFFFFFFF FFFFFFFF FF0000FF"]);
			// (a bitmap each frame was never let go)
			var el:HTMLCanvasElement = cast page.document.getElementById("c"), surface:helder.engine.ui.box.TextureSurface = cast @:privateAccess el.surface;
			var one = surface.frame();
			Eval.run("fill(0, 1, 0)");
			equals(one != null && surface.frame() == one, true);
			WebGl.release();
		});

		test("a texture of an image a script loads", () -> {
			boot();
			helder.js.eval.Scripts.installDynamic();
			runJs("
				const image = new Image();
				image.onload = () => {
					const gl = document.createElement('canvas').getContext('webgl2'), px = new Uint8Array(4);
					gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
					gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
					gl.bindFramebuffer(gl.FRAMEBUFFER, gl.createFramebuffer());
					gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl.getParameter(gl.TEXTURE_BINDING_2D), 0);
					gl.readPixels(1, 1, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
					__out = [image.complete, image.naturalWidth, image.naturalHeight, px.join()].join(' ');
				};
				image.src = 'data:image/svg+xml,' + encodeURIComponent('<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"2\"><rect width=\"4\" height=\"2\" fill=\"lime\"/></svg>');
			");
			helder.js.Promises.drain();
			equals(Seed.text(Eval.run("__out")), "true 4 2 0,255,0,255");
			WebGl.release();
		});

		test("a shader's mistakes are said", () -> {
			boot();
			equals(gl2("
				for (const body of ['int i = 1.0;', 'color = vec3(0);', 'missing();', 'float f; f.x = 1.0;', 'color = textureTwice(vec4(1));']) {
					const s = gl.createShader(gl.FRAGMENT_SHADER);
					gl.shaderSource(s, '#version 300 es\\nprecision highp float; out vec4 color; vec4 textureTwice(vec4 v) { return v + v; } void main() { ' + body + ' }');
					gl.compileShader(s);
					out.push(gl.getShaderParameter(s, gl.COMPILE_STATUS));
				}
			"), "false false false false true error 0");
		});

		test("a context lost, then restored", () -> {
			boot();
			equals(gl2("
				const lose = gl.getExtension('WEBGL_lose_context'), b = gl.createBuffer();
				gl.bindBuffer(gl.ARRAY_BUFFER, b);
				lose.loseContext();
				out.push(gl.isContextLost(), gl.getError() == gl.CONTEXT_LOST_WEBGL, gl.isBuffer(b), gl.checkFramebufferStatus(gl.FRAMEBUFFER) == gl.FRAMEBUFFER_UNSUPPORTED);
				lose.restoreContext();
				out.push(gl.getError() == gl.INVALID_OPERATION);
			"), "true true false true true error 0");
		});

		test("a texture without its mipmaps reads black, an unfinished draw is refused", () -> {
			boot();
			equals(gl2("
				const p = program('void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2. - 1., 0, 1); }', 'uniform sampler2D t; out vec4 color; void main() { color = texture(t, vec2(0.5)); }');
				gl.useProgram(p);
				gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(16).fill(255));
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
				gl.generateMipmap(gl.TEXTURE_2D);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
				gl.enableVertexAttribArray(3);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(gl.getError() == gl.INVALID_OPERATION);
			"), "0,0,0,255 255,255,255,255 true error 0");
		});

		test("an OffscreenCanvas, an image's colours under no alpha", () -> {
			boot();
			equals(gl2("
				const c = new OffscreenCanvas(2, 2), o = c.getContext('webgl');
				o.clearColor(0, 1, 0, 1);
				o.clear(o.COLOR_BUFFER_BIT);
				const read = source => {
					gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
					gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
					gl.bindFramebuffer(gl.FRAMEBUFFER, gl.createFramebuffer());
					gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl.getParameter(gl.TEXTURE_BINDING_2D), 0);
					out.push(px(0, 0));
				};
				read(c);
				read(new ImageData(new Uint8ClampedArray([9, 8, 7, 0]), 1, 1));
				out.push(o.canvas === c, c.getContext('2d'));
			"), "0,255,0,255 9,8,7,0 true  error 0");
		});

		test("gl_DepthRange", () -> {
			boot();
			equals(gl2("
				program(QUAD, 'in vec2 uv; out vec4 color; void main() { color = vec4(gl_DepthRange.near, gl_DepthRange.far, gl_DepthRange.diff, 1); }');
				gl.depthRange(.2, .6);
				gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
				out.push(px());
			"), "51,153,102,255 error 0");
		});

		test("buffers copied and read back, queries, syncs, stencil", () -> {
			boot();
			equals(gl2("
				const a = gl.createBuffer(), b = gl.createBuffer(), r = new Uint8Array(4);
				gl.bindBuffer(gl.COPY_READ_BUFFER, a);
				gl.bufferData(gl.COPY_READ_BUFFER, new Uint8Array([1, 2, 3, 4, 5]), gl.STATIC_DRAW, 1, 4);
				gl.bindBuffer(gl.COPY_WRITE_BUFFER, b);
				gl.bufferData(gl.COPY_WRITE_BUFFER, 4, gl.STATIC_DRAW);
				gl.copyBufferSubData(gl.COPY_READ_BUFFER, gl.COPY_WRITE_BUFFER, 1, 0, 2);
				gl.getBufferSubData(gl.COPY_WRITE_BUFFER, 0, r);
				out.push(r.join());
				const q = gl.createQuery();
				gl.beginQuery(gl.ANY_SAMPLES_PASSED, q);
				quad('void main() { color = vec4(1); }');
				gl.endQuery(gl.ANY_SAMPLES_PASSED);
				gl.finish();
				const s = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0), done = () => [gl.getQueryParameter(q, gl.QUERY_RESULT_AVAILABLE), gl.clientWaitSync(s, 0, 0) == gl.ALREADY_SIGNALED];
				out.push(done());
				setImmediate(() => globalThis.later = [...done(), gl.getQueryParameter(q, gl.QUERY_RESULT)].join());
				const f = gl.createFramebuffer(), d = gl.createRenderbuffer();
				gl.bindFramebuffer(gl.FRAMEBUFFER, f);
				target(gl.RGBA8);
				gl.bindRenderbuffer(gl.RENDERBUFFER, d);
				gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH24_STENCIL8, 4, 4);
				gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT, gl.RENDERBUFFER, d);
				gl.enable(gl.SCISSOR_TEST);
				gl.scissor(0, 0, 2, 4);
				gl.clearStencil(1);
				gl.clear(gl.STENCIL_BUFFER_BIT);
				gl.disable(gl.SCISSOR_TEST);
				gl.enable(gl.STENCIL_TEST);
				gl.stencilFunc(gl.EQUAL, 1, 255);
				quad('void main() { color = vec4(1, 0, 0, 1); }');
				out.push(px(1), px(2));
			"), "3,4,0,0 false,false 255,0,0,255 0,0,0,0 error 0");
			helder.js.Promises.runEventLoop();
			equals(Seed.text(Eval.run("later")), "true,true,1");
		});

		test("a part of an image turned over, layer by layer", () -> {
			boot();
			equals(gl2("
				const image = new ImageData(new Uint8ClampedArray([1, 2, 3, 4].flatMap(v => [v, 0, 0, 255])), 1, 4), r = [];
				gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true);
				gl.bindTexture(gl.TEXTURE_2D_ARRAY, gl.createTexture());
				gl.texImage3D(gl.TEXTURE_2D_ARRAY, 0, gl.RGBA8, 1, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, image);
				gl.bindFramebuffer(gl.FRAMEBUFFER, gl.createFramebuffer());
				for (const z of [0, 1]) {
					gl.framebufferTextureLayer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.getParameter(gl.TEXTURE_BINDING_2D_ARRAY), 0, z);
					r.push(px(0, 0).split(',')[0], px(0, 1).split(',')[0]);
				}
				gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 1);
				gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
				gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, image);
				gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl.getParameter(gl.TEXTURE_BINDING_2D), 0);
				out.push(r, px(0, 0).split(',')[0]);
			"), "4,3,2,1 3 error 0");
		});

		test("sixteen contexts, the one longest unused lost", () -> {
			boot();
			equals(runJs("
				const all = Array.from({length: 18}, () => {
					const gl = document.createElement('canvas').getContext('webgl');
					globalThis.first ??= gl;
					first.clear(first.COLOR_BUFFER_BIT);
					return gl;
				});
				__out = all.map(gl => +gl.isContextLost()).join('');
			"), "011000000000000000");
			WebGl.release();
		});

		test("textures past the limits, a context of a page that is gone", () -> {
			boot();
			equals(gl2("
				const store = (target, ...a) => {
					gl.bindTexture(target, gl.createTexture());
					gl[a.length > 3 ? 'texStorage3D' : 'texStorage2D'](target, a[0], gl.RGBA8, ...a.slice(1));
					out.push(gl.getError() - gl.INVALID_ENUM);
				};
				store(gl.TEXTURE_2D, 4, 4, 4);
				store(gl.TEXTURE_2D, 1, 1 << 20, 1);
				store(gl.TEXTURE_3D, 1, 2049, 1, 1);
				globalThis.gone = gl;
			"), "2 1 1 error 0");
			WebGl.release();
			equals(Seed.text(Eval.run("gone.clear(gone.COLOR_BUFFER_BIT); gone.texImage2D(gone.TEXTURE_2D, 0, gone.RGBA, 1, 1, 0, gone.RGBA, gone.UNSIGNED_BYTE, null); gone.isContextLost()")), "true");
		});
	});
	#end
}
