package helder.js.dom.gl;

import haxe.io.Bytes;
import helder.gfx.Device;
import helder.gfx.Texture;
import helder.gfx.egl.Egl;
import helder.gfx.gl.GL;
import helder.gfx.gl.GLBackend;
import helder.js.dom.GlslEs;
import helder.js.dom.gl.GlDriver;
import hxmc.unsafe.*;

private class EsTexture {
	// a texture's name, or (multisampled) a renderbuffer's
	public final name:Int;
	public final target:Int;
	public final format:GlFormat;
	// helder.gfx's, which deletes it
	public final imported:Bool;

	public function new(name:Int, target:Int, format:GlFormat, imported = false) {
		this.name = name;
		this.target = target;
		this.format = format;
		this.imported = imported;
	}
}

private class EsProgram {
	public final name:Int;
	public final link:GlslLinkResult;
	public final locations:Array<Int>;
	// the default block as GL has it
	public var uniforms:Null<Bytes> = null;

	public function new(name:Int, link:GlslLinkResult, locations:Array<Int>) {
		this.name = name;
		this.link = link;
		this.locations = locations;
	}
}

// WebGL on OpenGL ES 3: a context of its own that shares the page device's
// textures, so neither's state is the other's. It is current from a call
// here to flush, which gives the thread back to the context it took it from
// (the page may be between two passes). The shaders are the script's,
// preprocessed, with the header they need here.
@:hxmc.unsafe(gc)
@:access(helder.gfx.gl.GLBackend)
@:access(helder.gfx.Device)
class EsGl implements GlDriver {
	public final maxSamples = 4;
	public final anyAttribute = true;
	// (and llvmpipe draws into samples outside the scissor)
	public final clearsParts = true;

	final display:Ptr;
	var context = Ptr.nil();
	var surface = Ptr.nil();
	var before:Null<GLBackend> = null;
	final page:GLBackend;

	final textures:Array<Null<EsTexture>> = [null];
	final buffers:Array<{name:Int, size:Int}> = [null];
	final programs:Array<Null<EsProgram>> = [null];
	final samplers = new Map<String, Int>();
	final framebuffers:Array<{target:GlTarget, name:Int}> = [];
	final scratch:Ptr<Int32> = LibC.malloc(64);
	final floats:Ptr<Float32>;
	var room = Ptr.nil();
	var roomSize = 0;

	var program = 0;
	var target:Null<GlTarget> = null;
	// the attribute arrays enabled, a mask
	var enabled = 0;
	// each unit's texture and sampler
	final units = [for (_ in 0...32) 0];
	final unitSamplers = [for (_ in 0...32) 0];

	static final debug = Sys.getEnv("HELDER_GL_DEBUG") != null;

	static inline var COPY_READ = 0x8F36;
	static inline var READ = 0x8CA8;
	static inline var DRAW = 0x8CA9;
	static inline var SCISSOR = 0x0C11;

	public function new(gfx:Device) {
		page = cast gfx.impl;
		display = page.display;
		floats = cast scratch;
		Arena.scoped(a -> {
			surface = Egl.eglCreatePbufferSurface(display, page.config, GLBackend.ints(a, [EGL.WIDTH, 1, EGL.HEIGHT, 1, EGL.NONE]));
			context = Egl.eglCreateContext(display, page.config, page.context, GLBackend.ints(a, [EGL.CONTEXT_MAJOR_VERSION, 3, EGL.NONE]));
		});
		if (context.isNull()) throw "no GL ES context for WebGL";
		use();
		var gles = hxmc.Platform.target() >= 9 ? Posix.dlopen(Mem.cstr("libGLESv3.so"), 2) : Ptr.nil();
		var missing = Es.load(name -> {
			var f = Ptr.nil();
			if (hxmc.Platform.target() >= 9) if (!gles.isNull()) f = Posix.dlsym(gles, name);
			f.isNull() ? Egl.eglGetProcAddress(name) : f;
		});
		if (missing != null) throw "no GL function " + missing;
		GL.glGenVertexArrays(1, scratch);
		GL.glBindVertexArray(scratch.value);
		GL.glPixelStorei(GL.UNPACK_ALIGNMENT, 1);
		GL.glPixelStorei(GL.PACK_ALIGNMENT, 1);
		GL.glDisable(0x0BD0); // DITHER
		GL.glEnable(0x8D69); // PRIMITIVE_RESTART_FIXED_INDEX
	}

	function use() {
		if (Egl.eglGetCurrentContext() == context) return;
		before = GLBackend.current;
		GLBackend.current = null;
		if (Egl.eglMakeCurrent(display, surface, surface, context) == 0) throw "WebGL's GL context is lost";
	}

	public function flush() {
		if (Egl.eglGetCurrentContext() != context) return;
		check("flush");
		GL.glFlush();
		leave();
	}

	function leave() {
		if (before != null) before.makeCurrent() else Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), Ptr.nil());
		before = null;
	}

	public function finish() {
		use();
		GL.glFinish();
	}

	function check(what:String) {
		if (!debug) return;
		var e = GL.glGetError();
		if (e != 0) Sys.println('EsGl: $what: ${StringTools.hex(e, 4)}');
	}

	// n bytes of C's memory
	function space(n:Int):Ptr {
		if (n > roomSize) {
			LibC.free(room);
			room = LibC.malloc((n : Int64));
			roomSize = n;
		}
		return room;
	}

	// ---- textures

	public function createTexture(kind:GlKind, format:GlFormat, w:Int, h:Int, depth:Int, levels:Int, samples:Int):Int {
		use();
		while (GL.glGetError() != 0) {}
		var target = samples > 1 ? GL.RENDERBUFFER : switch kind {
			case Flat: GL.TEXTURE_2D;
			case Cube: GL.TEXTURE_CUBE_MAP;
			case Layers: GL.TEXTURE_2D_ARRAY;
			case Volume: 0x806F;
		}
		samples > 1 ? GL.glGenRenderbuffers(1, scratch) : GL.glGenTextures(1, scratch);
		textures.push(new EsTexture(scratch.value, target, format));
		var id = textures.length - 1;
		if (samples > 1) {
			GL.glBindRenderbuffer(target, textures[id].name);
			GL.glRenderbufferStorageMultisample(target, samples, format.id, w, h);
		} else {
			edit(id);
			if (kind == Layers || kind == Volume) GL.glTexStorage3D(target, levels, format.id, w, h, depth);
			else GL.glTexStorage2D(target, levels, format.id, w, h);
		}
		var e = GL.glGetError();
		if (e == 0) return id;
		deleteTexture(id);
		throw 'cannot create a $w x $h texture (GL error ${StringTools.hex(e, 4)})';
	}

	public function importTexture(t:Texture):Int {
		textures.push(new EsTexture(page.textures[t.id() - 1], GL.TEXTURE_2D, GlFormat.of(0x8058), true));
		return textures.length - 1;
	}

	public function deleteTexture(id:Int) {
		use();
		var t = textures[id], i = framebuffers.length;
		if (t == null) return;
		inline function reads(a:Null<GlAttachment>)
			return a != null && a.texture == id;
		while (i-- > 0) {
			var f = framebuffers[i];
			if (!reads(f.target.depth) && !Lambda.exists(f.target.colors, c -> reads(c))) continue;
			scratch.value = f.name;
			GL.glDeleteFramebuffers(1, scratch);
			framebuffers.splice(i, 1);
			target = null;
		}
		for (u in 0...32) if (units[u] == id) units[u] = 0;
		textures[id] = null;
		if (t.imported) return;
		scratch.value = t.name;
		t.target == GL.RENDERBUFFER ? GL.glDeleteRenderbuffers(1, scratch) : GL.glDeleteTextures(1, scratch);
	}

	// bound on unit 0, to change
	function edit(id:Int) {
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(textures[id].target, textures[id].name);
		units[0] = id;
	}

	// glTexSubImage's format
	static function layout(f:GlFormat):Int
		return f.stencil ? 0x84F9 : f.depth ? 0x1902 : switch f.channels {
			case 1: f.integer ? 0x8D94 : 0x1903;
			case 2: f.integer ? 0x8228 : 0x8227;
			case 3: 0x1907;
			case _: f.integer ? 0x8D99 : 0x1908;
		}

	public function writeTexture(id:Int, level:Int, x:Int, y:Int, z:Int, w:Int, h:Int, d:Int, data:Bytes) {
		use();
		edit(id);
		var t = textures[id], f = t.format, size = w * h * f.bytes, type = f.type;
		if (f.stencil) {
			// (FLOAT_32_UNSIGNED_INT_24_8_REV: the stencil's 4 bytes after each depth)
			var both = Bytes.alloc(data.length * 2);
			for (i in 0...data.length >> 2) both.setInt32(i * 8, data.getInt32(i * 4));
			data = both;
			size *= 2;
			type = 0x8DAD;
		}
		if (t.target == GL.TEXTURE_2D_ARRAY || t.target == 0x806F)
			GL.glTexSubImage3D(t.target, level, x, y, z, w, h, d, layout(f), type, BytesPtr.of(data, 0, data.length));
		else for (i in 0...d)
			GL.glTexSubImage2D(t.target == GL.TEXTURE_2D ? t.target : GL.TEXTURE_CUBE_MAP_POSITIVE_X + z + i, level, x, y, w, h, layout(f), type,
				BytesPtr.of(data, i * size, size));
		check("writeTexture");
	}

	public function readTexture(a:GlAttachment, x:Int, y:Int, w:Int, h:Int):Bytes {
		use();
		var f = a.format, signed = f.type == 0x1400 || f.type == 0x1402 || f.type == 0x1404;
		var type = f.integer ? (signed ? 0x1404 : 0x1405) : f.type == 0x8368 ? f.type : f.type == 0x1401 ? 0x1401 : 0x1406;
		var format = f.integer ? 0x8D99 : 0x1908, row = w * GlFormat.texelBytes(format, type), n = row * h, p = space(n);
		framebuffer(READ, new GlTarget([a], null, w, h, 1));
		Es.glReadBuffer(0x8CE0);
		GL.glReadPixels(x, y, w, h, format, type, p);
		check("readTexture");
		var out = Bytes.alloc(n);
		BytesPtr.copyIn(out, 0, room, n);
		// (as the format stores it, its alpha read as it is)
		return f.type == type && f.channels == 4 ? out : f.unpack(out, 0, row, n, w, h, 1, format, type, false, false);
	}

	public function copyTexture(from:GlAttachment, x:Int, y:Int, to:GlAttachment, toX:Int, toY:Int, w:Int, h:Int) {
		use();
		var a = textures[from.texture], b = textures[to.texture];
		if (Es.has_glCopyImageSubData())
			Es.glCopyImageSubData(a.name, a.target, from.level, x, y, from.layer, b.name, b.target, to.level, toX, toY, to.layer, w, h, 1);
		else if (Es.has_glCopyImageSubDataEXT())
			Es.glCopyImageSubDataEXT(a.name, a.target, from.level, x, y, from.layer, b.name, b.target, to.level, toX, toY, to.layer, w, h, 1);
		else
			blit(from, x, y, to, toX, toY, w, h);
		check("copyTexture");
	}

	public function resolve(from:GlAttachment, to:GlAttachment, w:Int, h:Int) {
		use();
		blit(from, 0, 0, to, 0, 0, w, h);
		check("resolve");
	}

	function blit(from:GlAttachment, x:Int, y:Int, to:GlAttachment, toX:Int, toY:Int, w:Int, h:Int) {
		inline function only(a:GlAttachment)
			return a.format.depth ? new GlTarget([], a, w, h, 1) : new GlTarget([a], null, w, h, 1);
		framebuffer(READ, only(from));
		if (!from.format.depth) Es.glReadBuffer(0x8CE0);
		framebuffer(DRAW, only(to));
		GL.glDisable(SCISSOR);
		GL.glBlitFramebuffer(x, y, x + w, y + h, toX, toY, toX + w, toY + h, from.format.stencil ? 0x500 : from.format.depth ? 0x100 : 0x4000, GL.NEAREST);
	}

	public function generateMips(id:Int) {
		use();
		edit(id);
		GL.glGenerateMipmap(textures[id].target);
		check("generateMips");
	}

	// ---- buffers

	public function createBuffer():Int {
		use();
		GL.glGenBuffers(1, scratch);
		buffers.push({name: scratch.value, size: -1});
		return buffers.length - 1;
	}

	public function setBuffer(id:Int, data:Bytes, size:Int, from:Int, to:Int) {
		use();
		var b = buffers[id];
		GL.glBindBuffer(COPY_READ, b.name);
		if (b.size != size || from == 0 && to == size) GL.glBufferData(COPY_READ, size, BytesPtr.of(data, 0, size), GL.DYNAMIC_DRAW);
		else GL.glBufferSubData(COPY_READ, from, to - from, BytesPtr.of(data, from, to - from));
		b.size = size;
	}

	public function deleteBuffer(id:Int) {
		use();
		scratch.value = buffers[id].name;
		GL.glDeleteBuffers(1, scratch);
		buffers[id] = null;
	}

	// ---- programs

	public function createProgram(d:GlProgramDesc):Int {
		use();
		var v = compile(GL.VERTEX_SHADER, d.vertex), f = try compile(GL.FRAGMENT_SHADER, d.fragment) catch (e:haxe.Exception) {
			GL.glDeleteShader(v);
			throw e;
		}
		var p = GL.glCreateProgram(), l = d.link;
		GL.glAttachShader(p, v);
		GL.glAttachShader(p, f);
		Arena.scoped(a -> for (t in l.layout.attribs) Es.glBindAttribLocation(p, t.location, a.cstring(t.name)));
		GL.glLinkProgram(p);
		GL.glDeleteShader(v);
		GL.glDeleteShader(f);
		GL.glGetProgramiv(p, GL.LINK_STATUS, scratch);
		if (scratch.value == 0) {
			var log = page.infoLog(p, true);
			GL.glDeleteProgram(p);
			throw log;
		}
		GL.glUseProgram(p);
		var locations:Array<Int> = [];
		Arena.scoped(a -> {
			for (u in l.uniforms) locations.push(u.isSampler || u.block >= 0 ? -1 : GL.glGetUniformLocation(p, a.cstring(u.name)));
			for (s in l.samplers) for (i in 0...s.size) {
				var at = GL.glGetUniformLocation(p, a.cstring(s.isArray ? '${s.name}[$i]' : s.name));
				if (at >= 0) GL.glUniform1i(at, s.slot + i);
			}
			for (b in l.layout.blocks) {
				var at = GL.glGetUniformBlockIndex(p, a.cstring(b.name));
				if (at != GL.INVALID_INDEX) GL.glUniformBlockBinding(p, at, b.index);
			}
		});
		programs.push(new EsProgram(p, l, locations));
		program = programs.length - 1;
		check("createProgram");
		return program;
	}

	function compile(stage:Int, unit:GlslParsed):Int {
		var header = new StringBuf();
		header.add(unit.es3 ? "#version 300 es\n" : "#version 100\n");
		for (name in unit.extensions) header.add('#extension $name : enable\n');
		// (the blocks' places are std140's, whatever the script says)
		if (unit.es3) header.add("layout(std140) uniform;\n");
		header.add(unit.text);
		var text = header.toString(), s = GL.glCreateShader(stage);
		Arena.scoped(a -> {
			var src:Ptr<Ptr> = a.alloc(8);
			src.value = a.cstring(text);
			GL.glShaderSource(s, 1, src, Ptr.nil());
		});
		GL.glCompileShader(s);
		GL.glGetShaderiv(s, GL.COMPILE_STATUS, scratch);
		if (scratch.value != 0) return s;
		var log = page.infoLog(s, false);
		GL.glDeleteShader(s);
		throw debug ? log + "\n" + text : log;
	}

	public function deleteProgram(id:Int) {
		use();
		GL.glDeleteProgram(programs[id].name);
		programs[id] = null;
	}

	// the default block's members that changed
	function upload(p:EsProgram, b:Bytes) {
		var old = p.uniforms;
		if (old != null && old.compare(b) == 0) return;
		for (i in 0...p.locations.length) {
			var at = p.locations[i], u = p.link.uniforms[i];
			if (at < 0) continue;
			var cols = GlslEs.slotsOf(u.type), rows = GlslEs.rowsOf(u.type), n = u.size * cols, same = old != null;
			if (same) for (c in 0...n) for (r in 0...rows) {
				var k = u.offset + c * 16 + r * 4;
				if (b.getInt32(k) == old.getInt32(k)) continue;
				same = false;
				break;
			}
			if (same) continue;
			var to:Ptr<Int32> = space(n * rows * 4);
			for (c in 0...n) for (r in 0...rows) to[c * rows + r] = b.getInt32(u.offset + c * 16 + r * 4);
			set(at, u, cols, rows, to);
		}
		if (old == null) p.uniforms = b.sub(0, b.length) else old.blit(0, b, 0, b.length);
	}

	static function set(at:Int, u:GlslUniformInfo, cols:Int, rows:Int, v:Ptr) {
		var n = u.size;
		if (GlslEs.isMatrix(u.type)) switch cols * 10 + rows {
			case 22: Es.glUniformMatrix2fv(at, n, false, v);
			case 33: Es.glUniformMatrix3fv(at, n, false, v);
			case 44: Es.glUniformMatrix4fv(at, n, false, v);
			case 23: Es.glUniformMatrix2x3fv(at, n, false, v);
			case 24: Es.glUniformMatrix2x4fv(at, n, false, v);
			case 32: Es.glUniformMatrix3x2fv(at, n, false, v);
			case 34: Es.glUniformMatrix3x4fv(at, n, false, v);
			case 42: Es.glUniformMatrix4x2fv(at, n, false, v);
			case _: Es.glUniformMatrix4x3fv(at, n, false, v);
		} else switch GlslEs.scalarOf(u.type) {
			case "float": switch rows {
				case 1: Es.glUniform1fv(at, n, v);
				case 2: Es.glUniform2fv(at, n, v);
				case 3: Es.glUniform3fv(at, n, v);
				case _: Es.glUniform4fv(at, n, v);
			}
			case "uint": switch rows {
				case 1: Es.glUniform1uiv(at, n, v);
				case 2: Es.glUniform2uiv(at, n, v);
				case 3: Es.glUniform3uiv(at, n, v);
				case _: Es.glUniform4uiv(at, n, v);
			}
			case _: switch rows {
				case 1: Es.glUniform1iv(at, n, v);
				case 2: Es.glUniform2iv(at, n, v);
				case 3: Es.glUniform3iv(at, n, v);
				case _: Es.glUniform4iv(at, n, v);
			}
		}
	}

	// ---- framebuffers

	function framebuffer(binding:Int, t:GlTarget) {
		// (READ and DRAW apart: what draw bound last is not known any more)
		target = null;
		var f = Lambda.find(framebuffers, f -> f.target.same(t));
		if (f != null) return GL.glBindFramebuffer(binding, f.name);
		GL.glGenFramebuffers(1, scratch);
		var name = scratch.value;
		GL.glBindFramebuffer(binding, name);
		framebuffers.push({target: t, name: name});
		for (i in 0...t.colors.length) if (t.colors[i] != null) attach(binding, 0x8CE0 + i, t.colors[i]);
		if (t.depth != null) attach(binding, t.depth.format.stencil ? 0x821A : 0x8D00, t.depth);
		if (binding == READ) return;
		for (i in 0...t.colors.length) scratch[i] = t.colors[i] == null ? 0 : 0x8CE0 + i;
		if (t.colors.length == 0) scratch[0] = 0;
		Es.glDrawBuffers(t.colors.length == 0 ? 1 : t.colors.length, scratch);
		if (!debug) return;
		var s = GL.glCheckFramebufferStatus(binding);
		if (s != 0x8CD5) Sys.println('EsGl: framebuffer ${t.formats}: ${StringTools.hex(s, 4)}');
	}

	function attach(binding:Int, point:Int, a:GlAttachment) {
		var t = textures[a.texture];
		if (t.target == GL.RENDERBUFFER) GL.glFramebufferRenderbuffer(binding, point, t.target, t.name);
		else if (t.target == GL.TEXTURE_2D) GL.glFramebufferTexture2D(binding, point, t.target, t.name, a.level);
		else if (t.target == GL.TEXTURE_CUBE_MAP) GL.glFramebufferTexture2D(binding, point, GL.TEXTURE_CUBE_MAP_POSITIVE_X + a.layer, t.name, a.level);
		else GL.glFramebufferTextureLayer(binding, point, t.name, a.level, a.layer);
	}

	function into(t:GlTarget) {
		if (target != null && target.same(t)) return;
		framebuffer(DRAW, t);
		target = t;
	}

	public function clear(t:GlTarget, colors:Null<Array<Null<Array<Float>>>>, depth:Null<Float>, stencil:Null<Int>, ?part:GlState) {
		use();
		into(t);
		GL.glDisable(SCISSOR);
		GL.glDisable(0x8C89);
		Es.glColorMask(true, true, true, true);
		GL.glDepthMask(true);
		Es.glStencilMaskSeparate(0x0408, part == null ? -1 : part.front.write);
		if (part != null) {
			var c = part.scissor, m = part.colorMask;
			enable(SCISSOR, part.scissorTest);
			Es.glScissor(c[0], c[1], c[2], c[3]);
			Es.glColorMask(m & 1 != 0, m & 2 != 0, m & 4 != 0, m & 8 != 0);
		}
		if (colors != null) for (i in 0...t.colors.length) {
			var a = t.colors[i], c = colors[i];
			if (a == null || c == null) continue;
			var f = a.format;
			for (k in 0...4) {
				var v = k == 3 && f.noAlpha ? 1.0 : c[k];
				if (!f.integer) floats[k] = v;
				else scratch[k] = v >= 2147483648.0 ? Std.int(v - 4294967296.0) : Std.int(v);
			}
			if (!f.integer) Es.glClearBufferfv(0x1800, i, scratch);
			else if (f.type == 0x1400 || f.type == 0x1402 || f.type == 0x1404) Es.glClearBufferiv(0x1800, i, scratch);
			else Es.glClearBufferuiv(0x1800, i, scratch);
		}
		if (t.depth != null && depth != null) {
			floats[0] = depth;
			Es.glClearBufferfv(0x1801, 0, scratch);
		}
		if (t.depth != null && t.depth.format.stencil && stencil != null) {
			scratch[0] = stencil;
			Es.glClearBufferiv(0x1802, 0, scratch);
		}
		check("clear");
	}

	// ---- draws

	function samplerOf(s:GlSampler):Int {
		var key = s.key(), made = samplers.get(key);
		if (made != null) return made;
		GL.glGenSamplers(1, scratch);
		var n = scratch.value;
		for (k => v in [0x2801 => s.min, 0x2800 => s.mag, 0x2802 => s.wrapS, 0x2803 => s.wrapT, 0x8072 => s.wrapR, 0x884C => s.compare ? 0x884E : 0, 0x884D => s.compareFunc])
			GL.glSamplerParameteri(n, k, v);
		Es.glSamplerParameterf(n, 0x813A, s.minLod);
		Es.glSamplerParameterf(n, 0x813B, s.lodEnd);
		if (s.anisotropy > 1) Es.glSamplerParameterf(n, 0x84FE, s.anisotropy);
		samplers.set(key, n);
		return n;
	}

	static inline function enable(cap:Int, on:Bool)
		on ? GL.glEnable(cap) : GL.glDisable(cap);

	function fixed(s:GlState, t:GlTarget) {
		var v = s.viewport, c = s.scissor, m = s.colorMask;
		GL.glViewport(v[0], v[1], v[2], v[3]);
		Es.glDepthRangef(s.near, s.far);
		enable(SCISSOR, s.scissorTest);
		if (s.scissorTest) Es.glScissor(c[0], c[1], c[2], c[3]);
		enable(GL.BLEND, s.blend);
		if (s.blend) {
			GL.glBlendFuncSeparate(s.srcRgb, s.dstRgb, s.srcAlpha, s.dstAlpha);
			Es.glBlendEquationSeparate(s.eqRgb, s.eqAlpha);
			Es.glBlendColor(s.blendColor[0], s.blendColor[1], s.blendColor[2], s.blendColor[3]);
		}
		// (one mask for every buffer in ES 3.0: the first decides)
		var first = Lambda.find(t.colors, a -> a != null);
		Es.glColorMask(m & 1 != 0, m & 2 != 0, m & 4 != 0, m & 8 != 0 && (first == null || !first.format.noAlpha));
		enable(GL.DEPTH_TEST, s.depthTest);
		GL.glDepthFunc(s.depthFunc);
		GL.glDepthMask(s.depthMask);
		enable(0x0B90, s.stencilTest);
		if (s.stencilTest) for (face in [0x0404, 0x0405]) {
			var f = face == 0x0404 ? s.front : s.back;
			Es.glStencilFuncSeparate(face, f.func, f.ref, f.mask);
			Es.glStencilOpSeparate(face, f.fail, f.depthFail, f.pass);
			Es.glStencilMaskSeparate(face, f.write);
		}
		enable(GL.CULL_FACE, s.cull);
		GL.glCullFace(s.cullMode);
		GL.glFrontFace(s.frontFace);
		enable(0x8037, s.polygonOffset);
		if (s.polygonOffset) Es.glPolygonOffset(s.offsetFactor, s.offsetUnits);
		enable(0x809E, s.alphaToCoverage);
		enable(0x8C89, s.discard);
	}

	public function draw(d:GlDraw) {
		use();
		var p = programs[d.program];
		into(d.target);
		fixed(d.state, d.target);
		if (program != d.program) {
			program = d.program;
			GL.glUseProgram(p.name);
		}
		if (d.uniforms != null) upload(p, d.uniforms);
		for (b in p.link.layout.blocks) {
			var r = d.blocks[b.index];
			GL.glBindBufferRange(GL.UNIFORM_BUFFER, b.index, buffers[r.buffer].name, r.offset, r.size);
		}
		for (u in 0...d.textures.length) {
			var b = d.textures[u], s = samplerOf(b.sampler);
			if (units[u] != b.texture) {
				units[u] = b.texture;
				GL.glActiveTexture(GL.TEXTURE0 + u);
				GL.glBindTexture(textures[b.texture].target, textures[b.texture].name);
			}
			if (unitSamplers[u] != s) {
				unitSamplers[u] = s;
				GL.glBindSampler(u, s);
			}
		}
		var on = 0;
		for (a in d.attributes) {
			if (a.buffer == 0) {
				for (i in 0...4) scratch[i] = a.value.getInt32(i * 4);
				if (!a.integer) Es.glVertexAttrib4fv(a.location, scratch);
				else if (a.type == 0x1404) Es.glVertexAttribI4iv(a.location, scratch);
				else Es.glVertexAttribI4uiv(a.location, scratch);
				continue;
			}
			on |= 1 << a.location;
			GL.glBindBuffer(GL.ARRAY_BUFFER, buffers[a.buffer].name);
			var at = Ptr.nil().add(a.offset);
			if (a.integer) Es.glVertexAttribIPointer(a.location, a.size, a.type, a.stride, at);
			else GL.glVertexAttribPointer(a.location, a.size, a.type, a.normalized, a.stride, at);
			GL.glVertexAttribDivisor(a.location, a.divisor);
		}
		for (i in 0...16) if ((on ^ enabled) >> i & 1 != 0) on >> i & 1 != 0 ? GL.glEnableVertexAttribArray(i) : GL.glDisableVertexAttribArray(i);
		enabled = on;
		if (d.index == 0) GL.glDrawArraysInstanced(d.mode, d.first, d.count, d.instances);
		else {
			GL.glBindBuffer(GL.ELEMENT_ARRAY_BUFFER, buffers[d.index].name);
			GL.glDrawElementsInstanced(d.mode, d.count, d.wide ? GL.UNSIGNED_INT : GL.UNSIGNED_SHORT, Ptr.nil().add(d.indexOffset), d.instances);
		}
		check("draw");
	}

	// ---- occlusion queries

	public function beginQuery():Int {
		use();
		GL.glGenQueries(1, scratch);
		var q = scratch.value;
		GL.glBeginQuery(GL.ANY_SAMPLES_PASSED, q);
		return q;
	}

	public function endQuery(id:Int) {
		use();
		GL.glEndQuery(GL.ANY_SAMPLES_PASSED);
	}

	public function queryResult(id:Int):Int {
		use();
		GL.glGetQueryObjectuiv(id, GL.QUERY_RESULT_AVAILABLE, scratch);
		if (scratch.value == 0) return -1;
		GL.glGetQueryObjectuiv(id, GL.QUERY_RESULT, scratch);
		return scratch.value == 0 ? 0 : 1;
	}

	public function deleteQuery(id:Int) {
		use();
		scratch.value = id;
		GL.glDeleteQueries(1, scratch);
	}

	// (the context's own objects go with it, the shared ones here)
	public function dispose() {
		use();
		for (i in 1...programs.length) if (programs[i] != null) deleteProgram(i);
		for (i in 1...buffers.length) if (buffers[i] != null) deleteBuffer(i);
		for (i in 1...textures.length) if (textures[i] != null) deleteTexture(i);
		for (s in samplers) {
			scratch.value = s;
			Es.glDeleteSamplers(1, scratch);
		}
		leave();
		Egl.eglDestroyContext(display, context);
		if (!surface.isNull()) Egl.eglDestroySurface(display, surface);
		LibC.free(room);
		LibC.free(scratch);
	}
}
