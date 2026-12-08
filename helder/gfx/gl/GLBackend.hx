package helder.gfx.gl;

import helder.gfx.egl.Egl;
import helder.gfx.*;
import helder.core.*;
import helder.gfx.Surface;
import hxmc.Platform;
import hxmc.unsafe.*;

// The GL back end: an OpenGL ES 3.1 context through EGL (3.0 where the
// driver has no 3.1: no compute then), on an X11 window's
// surface or, headless, on a pbuffer of Mesa's surfaceless platform (on
// Android: the default display, the activity's ANativeWindow or a pbuffer;
// the GL functions from libGLESv3.so; when the system takes the window,
// Surface.lost, its EGL surface goes and the next frame makes one on the
// new window, the context and everything in it kept); in the
// browser (WebAssembly, without WebGPU: helder.gfx.Impl), a WebGL2 context on
// a canvas or an offscreen one (WebGL), the same GL calls going to
// imports. One vertex array object; vertex attributes are set at the first
// draw after a pipeline or vertex buffer change (ES 3.0 has no separate
// vertex formats). Uniform blocks and samplers are bound to their slots by
// name when a pipeline links (ShaderCode.bindings: ES 3.00 has no
// layout(binding)); setUniforms writes into the frame's uniform buffer, one
// of two (frames in flight), and binds the range (glBindBufferRange). The
// depth buffer is the default framebuffer's (24 bits); ES 3.0 has no base
// vertex, so drawIndexed's moves the vertex attributes' offsets instead
// (not an instance buffer's: its attributes have divisor 1).
// A texture at slot n is bound to texture unit n with its sampler object.
// The shader definitions' stages flip the fragment position with the frame's
// height and, in a pass into a texture, the position, so that the texture's
// first row is the image's top as elsewhere (u_target, set when a pipeline
// is; the front faces turn clockwise there). A pass into a texture renders
// into one framebuffer object, attached anew when the textures change.
// The compute tier (a 3.1 context: GLSL ES 3.10's layout(binding)): a
// storage buffer is a buffer bound at its binding (glBindBufferBase) at
// each dispatch, a storage texture an image unit (glBindImageTexture); a
// dispatch is followed by glMemoryBarrier(GL_ALL_BARRIER_BITS), so that the
// next dispatches, draws (vertex, index, indirect buffers), samples and
// readBuffer (glMapBufferRange) see what it wrote. WebGL2 has none.
@:hxmc.unsafe(gc)
class GLBackend {
	public final backend = Platform.os() == 3 ? Backend.WebGL2 : Backend.GL;
	public var width(default, null) = 0;
	public var height(default, null) = 0;

	final surface:Surface;
	var display = Ptr.nil();
	var eglSurface = Ptr.nil();
	var context = Ptr.nil();
	var config = Ptr.nil();
	// (Android) the native window eglSurface was made on
	var window = Ptr.nil();
	var web = 0; // the WebGL2 context
	// native memory for out-parameters, and the pixels of readPixels
	final scratch:Ptr<Int32>;
	var pixels = Ptr.nil();
	var pixelsSize = 0;

	// tables (handle = index + 1)
	final buffers:Array<Int> = [];
	final indexBuffers:Array<Bool> = [];
	final shaders:Array<Int> = [];
	final bindings:Array<Array<ShaderBinding>> = []; // each shader's
	final pipelines:Array<GLPipeline> = [];
	final textures:Array<Int> = [];
	final infos:Array<TextureInfo> = [];
	final samplers:Array<Int> = [];
	final computes:Array<GLCompute> = [];
	final computeShaders = new Map<Int, Bool>(); // the shaders of Stage.Compute
	// the compute tier: whether the context has it (3.1 and its functions);
	// in a compute pass; its pipeline; each slot's storage buffer or texture
	// (handles), bound at the next dispatch
	var compute = false;
	var computing = false;
	var computePipeline:Null<GLCompute> = null;
	final storageSlots = [for (_ in 0...16) 0];
	final imageSlots = [for (_ in 0...16) 0];
	var storageDirty = false;

	// draw state
	var pipeline:GLPipeline = null;
	final vbufs = [for (_ in 0...MAX_SLOTS) 0];
	final voffs = [for (_ in 0...MAX_SLOTS) 0];
	var dirty = true;
	var base = 0; // the vertices' first: the attributes' offsets move by its stride
	var enabled = 0; // the attribute locations enabled, a mask
	var divided = 0; // the attribute locations with divisor 1 (per instance), a mask
	var ibuf = 0; // the index buffer bound, the one set, its type (GL.UNSIGNED_*), its offset
	var ibufSet = 0;
	var itype = GL.UNSIGNED_SHORT;
	var ioffset = 0;
	var depthMask = true; // glDepthMask as it is
	final units = [for (_ in 0...16) 0]; // each texture unit's texture (setTexture)
	// (each unit's cube and 2D array: GL binds a unit's textures by target)
	final unitsCube = [for (_ in 0...16) 0];
	final unitsArray = [for (_ in 0...16) 0];
	// passes into textures: the framebuffer object (made at the first), its
	// attachments (texture names), the framebuffer bound; the pass's flip
	// (rendering upside down into a texture, front faces clockwise)
	var fbo = 0;
	var fboColor = 0;
	var fboDepth = 0;
	var fboLayer = 0;
	// (a multisampled pass's resolve: the framebuffer blitted into, its
	// texture attached, the pass's resolve target and size; 0: none)
	var resolveFbo = 0;
	var resolveAttached = 0;
	var resolving = 0;
	var passW = 0;
	var passH = 0;
	var framebuffer = 0;
	var flipped = false;
	var frontCW = false;
	// the uniform rings (one per frame in flight: made at the first
	// setUniforms), the frame's, and the next offset into it
	final rings = [0, 0];
	var ring = 0;
	var cursor = 0;
	var uniformAlign = 256;

	static inline var MAX_SLOTS = 8;
	// frameInto's texture (0: the surface's); the textures on EGL images
	// (createShared's, exported as dma-bufs, their descriptors to close;
	// openShared's, imported): destroyed with them
	var frameTarget = 0;
	var framed = false;
	// the window's frames render only into targets, nothing to swap (the
	// system's layers are drawn from them after: helder.engine.ui.layers.android.Layers)
	public var quiet = false;
	// (imageTexture's: textures on a buffer of the system's, fenced, not finished)
	final fenced = new Map<Int, Bool>();
	final images = new Map<Int, {image:Ptr, fd:Int}>();
	var dmabuf:Null<Bool> = null;
	var modifiers = false;
	var pCreateImage = Ptr.nil();
	var pDestroyImage = Ptr.nil();
	var pExportQuery = Ptr.nil();
	var pExport = Ptr.nil();
	var pImageTarget = Ptr.nil();
	#if hxmc.dev
	var vao = 0;
	#end
	#if hxmc.dev_host
	// the context is the host's (helder.core.dev.Hosted): made by an earlier build
	var hostKept = false;
	#end
	#if hxmc.dev

	// (hxmc dev) every object this back end made deleted: a build swapped out
	// leaves a context the next one takes over (the browser's canvas, a dev host's window)
	function deleteAll() {
		GL.glBindVertexArray(0);
		GL.glUseProgram(0);
		GL.glBindFramebuffer(GL.FRAMEBUFFER, 0);
		for (i in 0...buffers.length)
			destroyBuffer(i + 1);
		for (i in 0...textures.length)
			destroyTexture(i + 1);
		for (s in samplers) {
			scratch.value = s;
			GL.glDeleteSamplers(1, scratch);
		}
		for (p in pipelines)
			GL.glDeleteProgram(p.program);
		for (c in computes)
			GL.glDeleteProgram(c.program);
		for (s in shaders)
			GL.glDeleteShader(s);
		if (vao != 0) {
			scratch.value = vao;
			GL.glDeleteVertexArrays(1, scratch);
		}
		samplers.resize(0);
		pipelines.resize(0);
		computes.resize(0);
		shaders.resize(0);
		vao = 0;
	}
	#end

	// antialias: a window multisampled (4 samples a pixel, resolved at the
	// swap), when EGL has such a config; the browser: the page's run option
	// (the device whose context is current: several windows, a context each, made current when used)
	static var current:Null<GLBackend> = null;
	static var alive = 0;

	inline function use()
		if (current != this) makeCurrent();

	// (a context is current on one thread: let go of where the program leaves, App.run's thread split)
	static var handing = false;

	static function letGo()
		if (current != null) current.detach();

	function makeCurrent() {
		current = this;
		if (Platform.os() == 3) WebGL.make_current(web) else if (Egl.eglMakeCurrent(display, eglSurface, eglSurface, context) == 0) fail("eglMakeCurrent");
	}

	// (the context let go by this thread, made current by the render thread at its first call)
	public function detach() {
		if (Platform.os() == 3) return;
		Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), Ptr.nil());
		current = null;
	}

	public function new(surface:Surface, antialias:Bool) {
		this.surface = surface;
		if (!handing && Platform.os() != 3) {
			handing = true;
			helder.core.async.OsThread.leaving.push(letGo);
		}
		scratch = LibC.malloc((64 : Int64));
		if (Platform.os() == 3) {
			web = switch surface.kind {
				case Canvas: WebGL.context(surface.handle.toI64().toInt(), 0, 0, antialias ? 1 : 0, surface.transparent ? 1 : 0);
				case Headless: WebGL.context(0, surface.width, surface.height, 0, 0);
				case k: throw "helder.gfx: WebGL2 renders to a canvas or headless, not to a surface of kind " + k;
			}
			if (web == 0) throw "helder.gfx: neither WebGPU nor WebGL2 is available";
			WebGL.make_current(web);
			current = this;
			GL.glGenVertexArrays(1, scratch);
			GL.glBindVertexArray(scratch.value);
			#if hxmc.dev
			vao = scratch.value;
			#end
			start();
			return;
		}
		var headless = surface.kind == Headless;
		#if hxmc.dev_host
		// (hxmc dev's host: the context and its surface on the host's window, as the last build left them)
		if (!headless && helder.core.dev.Hosted.hosted() && !helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONTEXT).isNull()) {
			display = helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_DISPLAY);
			config = helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONFIG);
			context = helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONTEXT);
			eglSurface = helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_SURFACE);
			window = surface.handle;
			hostKept = true;
		}
		if (!hostKept) {
		#end
		if (Platform.target() >= 9)
			display = Egl.eglGetDisplay(Ptr.nil()); // (EGL_DEFAULT_DISPLAY)
		else if (headless)
			display = Egl.eglGetPlatformDisplay(EGL.PLATFORM_SURFACELESS_MESA, Ptr.nil(), Ptr.nil());
		else if (surface.kind == Wayland)
			display = Egl.eglGetPlatformDisplay(EGL.PLATFORM_WAYLAND_KHR, surface.display, Ptr.nil());
		else {
			display = Egl.eglGetPlatformDisplay(EGL.PLATFORM_X11_KHR, surface.display, Ptr.nil());
			if (display.isNull()) display = Egl.eglGetDisplay(surface.display);
		}
		if (display.isNull()) fail("no EGL display");
		if (Egl.eglInitialize(display, scratch, scratch.offset(1)) == 0) fail("eglInitialize");
		if (Egl.eglBindAPI(EGL.OPENGL_ES_API) == 0) fail("eglBindAPI");
		Arena.scoped(a -> {
			var attribs = [
				EGL.SURFACE_TYPE, headless ? EGL.PBUFFER_BIT : EGL.WINDOW_BIT, EGL.RENDERABLE_TYPE, EGL.OPENGL_ES3_BIT, EGL.RED_SIZE, 8, EGL.GREEN_SIZE, 8,
				EGL.BLUE_SIZE, 8, EGL.ALPHA_SIZE, 8, EGL.DEPTH_SIZE, 24, EGL.NONE
			];
			// (X11's transparent window: the config of its 32-bit visual, of the first 64)
			var visual = surface.kind == X11 ? surface.visual : 0, room = visual != 0 ? 64 : 1;
			var configs:Ptr<Ptr> = a.alloc(8 * room);
			function choose(list:Array<Int>):Bool {
				if (Egl.eglChooseConfig(display, ints(a, list), configs, room, scratch) == 0 || scratch.value == 0) return false;
				if (visual == 0) return true;
				var v:Ptr<Int32> = a.alloc(4);
				for (i in 0...scratch.value)
					if (Egl.eglGetConfigAttrib(display, configs[i], EGL.NATIVE_VISUAL_ID, v) != 0 && v.value == visual) {
						configs.value = configs[i];
						return true;
					}
				return false;
			}
			var multi = antialias && !headless;
			if (multi && !choose([EGL.SAMPLE_BUFFERS, 1, EGL.SAMPLES, 4].concat(attribs))) multi = false;
			if (!multi && !choose(attribs)) {
				if (visual == 0) fail("no EGL config for GLES 3 with RGBA8 and a 24-bit depth buffer");
				Sys.println("helder.gfx: no EGL config for the window's 32-bit visual: drawn opaque");
				visual = 0;
				surface.see(false);
				if (!choose(attribs)) fail("no EGL config for GLES 3 with RGBA8 and a 24-bit depth buffer");
			}
			config = configs.value;
			if (headless) {
				eglSurface = Egl.eglCreatePbufferSurface(display, config, ints(a, [EGL.WIDTH, surface.width, EGL.HEIGHT, surface.height, EGL.NONE]));
				if (eglSurface.isNull()) fail("cannot create the EGL surface");
			} else
				attach();
			// (GL ES 3.1: the compute tier, Android's floor; 3.0 where the driver has no more)
			context = Egl.eglCreateContext(display, config, Ptr.nil(), ints(a, [EGL.CONTEXT_MAJOR_VERSION, 3, EGL.CONTEXT_MINOR_VERSION, 1, EGL.NONE]));
			if (context.isNull()) context = Egl.eglCreateContext(display, config, Ptr.nil(), ints(a, [EGL.CONTEXT_MAJOR_VERSION, 3, EGL.CONTEXT_MINOR_VERSION, 0, EGL.NONE]));
			if (context.isNull()) fail("cannot create a GLES 3.0 context");
		});
		#if hxmc.dev_host
		if (!headless && helder.core.dev.Hosted.hosted()) {
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_DISPLAY, display);
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_CONFIG, config);
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_CONTEXT, context);
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_SURFACE, eglSurface);
		}
		}
		#end
		if (Egl.eglMakeCurrent(display, eglSurface, eglSurface, context) == 0) fail("eglMakeCurrent");
		// (Wayland: a swap waits for the compositor's frame callback, never sent to a hidden window: the loop paces itself)
		if (Platform.target() < 9) if (surface.kind == Wayland) Egl.eglSwapInterval(display, 0);
		current = this;
		alive++;
		// (Android: libGLESv3.so's own functions; eglGetProcAddress may know only extensions there)
		var gles = Platform.target() >= 9 ? Posix.dlopen(Mem.cstr("libGLESv3.so"), 2) : Ptr.nil();
		var missing = GL.load(name -> {
			var f = Ptr.nil();
			// (Android only: no dlsym where the browser is GL's)
			if (Platform.target() >= 9) if (!gles.isNull()) f = Posix.dlsym(gles, name);
			f.isNull() ? Egl.eglGetProcAddress(name) : f;
		});
		if (Platform.target() >= 9) {
			if (!headless) surface.lost = release;
		}
		if (missing != null) throw "helder.gfx: no GL function " + missing;
		GL.glGenVertexArrays(1, scratch);
		GL.glBindVertexArray(scratch.value);
		#if hxmc.dev
		vao = scratch.value;
		#end
		start();
	}

	// (a headless surface resized, helder.tools.headless's window: a new pbuffer of its size, current)
	function resizeHeadless() {
		if (Platform.os() == 3) return;
		Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), context);
		Egl.eglDestroySurface(display, eglSurface);
		Arena.scoped(a -> eglSurface = Egl.eglCreatePbufferSurface(display, config, ints(a, [EGL.WIDTH, surface.width, EGL.HEIGHT, surface.height, EGL.NONE])));
		if (eglSurface.isNull()) fail("cannot create the EGL surface");
		if (Egl.eglMakeCurrent(display, eglSurface, eglSurface, context) == 0) fail("eglMakeCurrent");
		querySize();
	}

	// (the context is current)
	function start() {
		querySize();
		GL.glGetIntegerv(GL.UNIFORM_BUFFER_OFFSET_ALIGNMENT, scratch);
		if (scratch.value > uniformAlign) uniformAlign = scratch.value;
		// (compute: GL ES 3.1 or later, its functions found; HELDER_NO_COMPUTE=1: as a 3.0 context, the fallbacks' tests)
		if (Platform.os() != 3) {
			var v = GL.glGetString(GL.VERSION);
			var version = v.isNull() ? "" : (cast v : CString).toString();
			var m = ~/OpenGL ES (\d+)\.(\d+)/;
			var es31 = m.match(version) && (Std.parseInt(m.matched(1)) > 3 || Std.parseInt(m.matched(1)) == 3 && Std.parseInt(m.matched(2)) >= 1);
			compute = es31 && Sys.getEnv("HELDER_NO_COMPUTE") != "1" && GL.has_glDispatchCompute() && GL.has_glDispatchComputeIndirect() && GL.has_glMemoryBarrier()
				&& GL.has_glBindBufferBase() && GL.has_glBindImageTexture() && GL.has_glDrawArraysIndirect() && GL.has_glDrawElementsIndirect()
				&& GL.has_glMapBufferRange() && GL.has_glUnmapBuffer();
			// (subgroups: GL_KHR_shader_subgroup in the compute stage, its basic, vote, arithmetic, ballot and shuffle operations)
			if (compute) {
				var e = GL.glGetString(GL.EXTENSIONS);
				if (!e.isNull() && (cast e : CString).toString().indexOf("GL_KHR_shader_subgroup") >= 0) {
					GL.glGetIntegerv(GL.SUBGROUP_SUPPORTED_STAGES, scratch);
					var stages = scratch.value;
					GL.glGetIntegerv(GL.SUBGROUP_SUPPORTED_FEATURES, scratch);
					subgroups = stages & GL.COMPUTE_SHADER_BIT != 0 && scratch.value & 0x1F == 0x1F;
				}
			}
		}
	}

	function fail(what:String):Dynamic
		throw "helder.gfx: " + what + (Platform.os() == 3 ? "" : " (EGL error 0x" + StringTools.hex(Egl.eglGetError()) + ")");

	static function ints(a:Arena, xs:Array<Int>):Ptr<Int32> {
		var p:Ptr<Int32> = a.alloc(4 * xs.length);
		for (i in 0...xs.length)
			p[i] = xs[i];
		return p;
	}

	function querySize() {
		// (a canvas: its size now, which App's Resize events follow; a wl_egl_window: the size it was
		// last resized to, which the next frame's buffer has: EGL reports the resize only once a buffer
		// of the new size was drawn, so a frame drawn after a scale change would be sized a frame late)
		if (Platform.os() == 3 || surface.kind == Wayland) {
			width = surface.width;
			height = surface.height;
			return;
		}
		Egl.eglQuerySurface(display, eglSurface, EGL.WIDTH, scratch);
		width = scratch.value;
		Egl.eglQuerySurface(display, eglSurface, EGL.HEIGHT, scratch);
		height = scratch.value;
	}

	public function createBuffer(d:BufferDesc):Int {
		use();
		if ((d.usage == Storage || d.usage == Indirect) && !compute) throw "helder.gfx: createBuffer: storage and indirect buffers need compute (GL ES 3.1; not " + backend + ")";
		var target = d.usage == Index ? GL.ELEMENT_ARRAY_BUFFER : d.usage == Uniform ? GL.UNIFORM_BUFFER : GL.ARRAY_BUFFER;
		GL.glGenBuffers(1, scratch);
		var b = scratch.value;
		GL.glBindBuffer(target, b);
		var data = d.data, size = d.size;
		if (data != null && data.length < size) throw "helder.gfx: createBuffer: data has fewer than size bytes";
		// (a fast call: the Bytes cannot move during it)
		if (data == null) GL.glBufferData(target, size, Ptr.nil(), GL.DYNAMIC_DRAW) else GL.glBufferData(target, size, BytesPtr.of(data, 0, size), GL.STATIC_DRAW);
		// (the vertex array's index buffer was this one: it is bound anew at the next drawIndexed)
		if (target == GL.ELEMENT_ARRAY_BUFFER) ibuf = -1;
		buffers.push(b);
		indexBuffers.push(d.usage == Index);
		return buffers.length;
	}

	public function writeBuffer(id:Int, offset:Int, data:haxe.io.Bytes, dataOffset:Int, size:Int) {
		use();
		// (an index buffer through its own target, as WebGL wants; the vertex
		// array's then is it, until the next drawIndexed binds the set one)
		var target = indexBuffers[id - 1] ? GL.ELEMENT_ARRAY_BUFFER : GL.ARRAY_BUFFER;
		GL.glBindBuffer(target, buffers[id - 1]);
		if (target == GL.ELEMENT_ARRAY_BUFFER) ibuf = -1;
		// (a fast call: the Bytes cannot move during it)
		GL.glBufferSubData(target, offset, size, BytesPtr.of(data, dataOffset, size));
	}

	public function createTexture(d:TextureDesc):Int {
		use();
		var info = TextureInfo.of(d);
		if (info.samples > 1) {
			// (multisampled: a renderbuffer, drawn into and resolved by a blit, never sampled)
			GL.glGenRenderbuffers(1, scratch);
			var r = scratch.value;
			textures.push(r);
			infos.push(info);
			GL.glBindRenderbuffer(GL.RENDERBUFFER, r);
			GL.glRenderbufferStorageMultisample(GL.RENDERBUFFER, info.samples, internalFormat(info.format), info.width, info.height);
			GL.glBindRenderbuffer(GL.RENDERBUFFER, 0);
			return textures.length;
		}
		GL.glGenTextures(1, scratch);
		var t = scratch.value;
		textures.push(t);
		infos.push(info);
		GL.glActiveTexture(GL.TEXTURE0);
		var target = targetOf(info);
		GL.glBindTexture(target, t);
		// (immutable storage: every level, complete with any sampler)
		if (info.array) GL.glTexStorage3D(target, info.levels, internalFormat(info.format), info.width, info.height, info.layers)
		else GL.glTexStorage2D(target, info.levels, internalFormat(info.format), info.width, info.height);
		rebind(target);
		if (d.data != null) {
			var n = info.format.levelBytes(info.width, info.height);
			for (l in 0...info.layers)
				writeTexture(textures.length, d.data, 0, 0, -1, -1, l * n, 0, l);
		}
		return textures.length;
	}

	// a texture's GL target: a cube's, a 2D array's, else TEXTURE_2D
	static inline function targetOf(info:TextureInfo):Int
		return info.cube ? GL.TEXTURE_CUBE_MAP : info.array ? GL.TEXTURE_2D_ARRAY : GL.TEXTURE_2D;

	// (unit 0's texture of a target bound again, as setTexture left it)
	inline function rebind(target:Int)
		GL.glBindTexture(target, target == GL.TEXTURE_CUBE_MAP ? unitsCube[0] : target == GL.TEXTURE_2D_ARRAY ? unitsArray[0] : units[0]);

	static function internalFormat(f:TextureFormat):Int
		return switch f {
			case RGBA8: GL.RGBA8;
			case RGBA8Srgb: GL.SRGB8_ALPHA8;
			case R8: GL.R8;
			case RG8: GL.RG8;
			case RGBA16F: GL.RGBA16F;
			case R32F: GL.R32F;
			case RGBA32F: GL.RGBA32F;
			case Depth16: GL.DEPTH_COMPONENT16;
			case Depth32F: GL.DEPTH_COMPONENT32F;
			case BC1: GL.COMPRESSED_RGBA_S3TC_DXT1;
			case BC3: GL.COMPRESSED_RGBA_S3TC_DXT5;
			case ASTC4x4: GL.COMPRESSED_RGBA_ASTC_4x4;
		}

	// whether the context samples a format (the compressed ones: its
	// extensions; WebGL2's enabled by asking)
	public function supports(f:TextureFormat):Bool {
		if (!f.compressed) return true;
		use();
		if (Platform.os() == 3) {
			var names = f == ASTC4x4 ? ["WEBGL_compressed_texture_astc"] : ["WEBGL_compressed_texture_s3tc"];
			for (n in names)
				if (Arena.scopedValue(a -> WebGL.extension(web, a.cstring(n))) != 0) return true;
			return false;
		}
		if (extensions == null) {
			var p = GL.glGetString(GL.EXTENSIONS);
			extensions = p.isNull() ? "" : (cast p : CString).toString();
		}
		return f == ASTC4x4 ? extensions.indexOf("GL_KHR_texture_compression_astc_ldr") >= 0 : extensions.indexOf("GL_EXT_texture_compression_s3tc") >= 0
			|| extensions.indexOf("GL_ANGLE_texture_compression_dxt5") >= 0 && extensions.indexOf("GL_EXT_texture_compression_dxt1") >= 0;
	}

	var extensions:Null<String>;

	public function maxTextureSize():Int {
		use();
		GL.glGetIntegerv(GL.MAX_TEXTURE_SIZE, scratch);
		return scratch.value;
	}

	public function writeTextureImage(id:Int, image:Int, release:Bool) {
		#if (hxmc.target == "wasm32-wasi")
		use();
		var info = infos[id - 1];
		if (info.target || info.samples > 1 || (info.format != RGBA8 && info.format != RGBA8Srgb)) throw "helder.gfx: writeTextureImage: not an RGBA8 or RGBA8Srgb texture";
		WebGL.texture_image(textures[id - 1], image, info.levels, release ? 1 : 0);
		#else
		throw "helder.gfx: writeTextureImage: in a browser only";
		#end
	}

	public function writeTexture(id:Int, data:haxe.io.Bytes, x:Int, y:Int, w:Int, h:Int, dataOffset:Int, level:Int, layer:Int) {
		use();
		var info = infos[id - 1];
		info.checkWrite(data, x, y, w, h, dataOffset, level, layer);
		var f = info.format, target = targetOf(info);
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(target, textures[id - 1]);
		GL.glPixelStorei(GL.UNPACK_ALIGNMENT, 1);
		if (f.compressed) {
			var n = f.levelBytes(info.w, info.h);
			GL.glCompressedTexSubImage2D(GL.TEXTURE_2D, level, 0, 0, info.w, info.h, internalFormat(f), n, BytesPtr.of(data, dataOffset, n));
			rebind(target);
			return;
		}
		var format = f == R8 ? GL.RED : f == RG8 ? GL.RG : f == R32F ? GL.RED : GL.RGBA;
		var type = f == RGBA16F ? GL.HALF_FLOAT : f == R32F || f == RGBA32F ? GL.FLOAT : GL.UNSIGNED_BYTE;
		// (a fast call: the Bytes cannot move during it)
		var pixels = BytesPtr.of(data, dataOffset, f.levelBytes(info.w, info.h));
		if (info.array) GL.glTexSubImage3D(target, level, x, y, layer, info.w, info.h, 1, format, type, pixels)
		else GL.glTexSubImage2D(info.cube ? GL.TEXTURE_CUBE_MAP_POSITIVE_X + layer : target, level, x, y, info.w, info.h, format, type, pixels);
		rebind(target);
	}

	public function generateMips(id:Int) {
		use();
		var info = infos[id - 1];
		info.checkMips();
		var target = targetOf(info);
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(target, textures[id - 1]);
		GL.glGenerateMipmap(target);
		rebind(target);
	}

	public function destroyBuffer(id:Int) {
		use();
		if (buffers[id - 1] == 0) return;
		scratch.value = buffers[id - 1];
		GL.glDeleteBuffers(1, scratch);
		buffers[id - 1] = 0;
	}

	public function destroyTexture(id:Int) {
		use();
		var t = textures[id - 1];
		if (t == 0) return;
		// (a handle not the framebuffers' attachment any more)
		if (id == fboColor) fboColor = -1;
		if (id == fboDepth) fboDepth = -1;
		if (id == resolveAttached) resolveAttached = -1;
		scratch.value = t;
		if (infos[id - 1].samples > 1) GL.glDeleteRenderbuffers(1, scratch) else GL.glDeleteTextures(1, scratch);
		textures[id - 1] = 0;
		if (frameTarget == id) frameTarget = 0;
		var img = images.get(id);
		fenced.remove(id);
		#if ((!helder.os || helder.os == "android") && hxmc.target != "wasm32-wasi")
		externals.remove(id);
		#end
		if (img != null) {
			images.remove(id);
			if (Platform.os() != 3) {
				EglImage.destroy(pDestroyImage, display, img.image);
				if (img.fd >= 0) Posix.close(img.fd);
			}
		}
	}

	public function createSampler(d:SamplerDesc):Int {
		use();
		GL.glGenSamplers(1, scratch);
		var s = scratch.value;
		var nearest = d.filter == Nearest, mip = d.mipFilter;
		var f = nearest ? GL.NEAREST : GL.LINEAR;
		var min = mip == null ? f : GL.NEAREST_MIPMAP_NEAREST + (nearest ? 0 : 1) + (mip == Nearest ? 0 : 2);
		var w = switch d.wrap {
			case null | Repeat: GL.REPEAT;
			case Clamp: GL.CLAMP_TO_EDGE;
			case Mirror: GL.MIRRORED_REPEAT;
		}
		GL.glSamplerParameteri(s, GL.TEXTURE_MIN_FILTER, min);
		GL.glSamplerParameteri(s, GL.TEXTURE_MAG_FILTER, f);
		GL.glSamplerParameteri(s, GL.TEXTURE_WRAP_S, w);
		GL.glSamplerParameteri(s, GL.TEXTURE_WRAP_T, w);
		samplers.push(s);
		return samplers.length;
	}

	public function createShader(d:ShaderDesc):Int {
		use();
		if (d.code.glsl == null) throw "helder.gfx: createShader: no GLSL source for the GL back end";
		if (d.stage == Compute && !compute) throw "helder.gfx: createShader: compute shaders need GL ES 3.1";
		var s = GL.glCreateShader(d.stage == Vertex ? GL.VERTEX_SHADER : d.stage == Compute ? GL.COMPUTE_SHADER : GL.FRAGMENT_SHADER);
		Arena.scoped(a -> {
			var src:Ptr<Ptr> = a.alloc(8);
			src.value = a.cstring(d.code.glsl);
			GL.glShaderSource(s, 1, src, Ptr.nil());
		});
		GL.glCompileShader(s);
		GL.glGetShaderiv(s, GL.COMPILE_STATUS, scratch);
		if (scratch.value == 0) {
			var log = infoLog(s, false);
			GL.glDeleteShader(s);
			throw "helder.gfx: the shader does not compile:\n" + log;
		}
		shaders.push(s);
		bindings.push(d.code.bindings == null ? [] : d.code.bindings);
		if (d.stage == Compute) computeShaders.set(shaders.length, true);
		return shaders.length;
	}

	// ---- the compute tier

	public function has(f:Feature):Bool
		return f == Subgroups ? subgroups : compute;

	var subgroups = false;

	// (its uniform blocks, textures, storage at their layout(binding)s)
	public function createComputePipeline(shader:Int):Int {
		use();
		if (!computeShaders.exists(shader)) throw "helder.gfx: createComputePipeline: not a compute shader";
		var p = GL.glCreateProgram();
		GL.glAttachShader(p, shaders[shader - 1]);
		GL.glLinkProgram(p);
		GL.glGetProgramiv(p, GL.LINK_STATUS, scratch);
		if (scratch.value == 0) {
			var log = infoLog(p, true);
			GL.glDeleteProgram(p);
			throw "helder.gfx: the compute pipeline does not link:\n" + log;
		}
		computes.push(new GLCompute(p, bindings[shader - 1]));
		return computes.length;
	}

	public function beginCompute() {
		if (computing) throw "helder.gfx: beginCompute: in a compute pass already";
		computing = true;
		computePipeline = null;
	}

	public function setComputePipeline(id:Int) {
		var c = computes[id - 1];
		if (c == computePipeline) return;
		computePipeline = c;
		GL.glUseProgram(c.program);
		// (the next draws' pipeline set anew)
		pipeline = null;
		storageDirty = true;
	}

	public function setStorage(slot:Int, id:Int) {
		storageSlots[slot] = id;
		storageDirty = true;
	}

	public function setStorageTexture(slot:Int, id:Int) {
		imageSlots[slot] = id;
		storageDirty = true;
	}

	function bindStorage() {
		if (!storageDirty) return;
		storageDirty = false;
		if (Platform.os() == 3) return;
		for (b in computePipeline.bindings)
			switch b.kind {
				case Storage | StorageWrite: GL.glBindBufferBase(GL.SHADER_STORAGE_BUFFER, b.index, buffers[storageSlots[b.slot] - 1]);
				case StorageTexture:
					var id = imageSlots[b.slot];
					GL.glBindImageTexture(b.index, textures[id - 1], 0, false, 0, GL.WRITE_ONLY, internalFormat(infos[id - 1].format));
				case _:
			}
	}

	public function dispatch(x:Int, y:Int, z:Int) {
		if (Platform.os() == 3) return;
		bindStorage();
		GL.glDispatchCompute(x, y, z);
		GL.glMemoryBarrier(GL.ALL_BARRIER_BITS);
	}

	public function dispatchIndirect(id:Int, offset:Int) {
		if (Platform.os() == 3) return;
		bindStorage();
		GL.glBindBuffer(GL.DISPATCH_INDIRECT_BUFFER, buffers[id - 1]);
		GL.glDispatchComputeIndirect(offset);
		GL.glMemoryBarrier(GL.ALL_BARRIER_BITS);
	}

	public function endCompute() {
		computing = false;
		computePipeline = null;
		storageDirty = true;
	}

	public function drawIndirect(id:Int, offset:Int) {
		if (Platform.os() == 3) return;
		attributes(0);
		GL.glBindBuffer(GL.DRAW_INDIRECT_BUFFER, buffers[id - 1]);
		GL.glDrawArraysIndirect(pipeline.topology, Ptr.ofI64(offset));
	}

	// (the index buffer at offset 0: GL's indirect commands count from the buffer's start)
	public function drawIndexedIndirect(id:Int, offset:Int) {
		if (Platform.os() == 3) return;
		if (ioffset != 0) throw "helder.gfx: drawIndexedIndirect: GL's index buffer is set at offset 0";
		attributes(0);
		if (ibuf != ibufSet) GL.glBindBuffer(GL.ELEMENT_ARRAY_BUFFER, ibuf = ibufSet);
		GL.glBindBuffer(GL.DRAW_INDIRECT_BUFFER, buffers[id - 1]);
		GL.glDrawElementsIndirect(pipeline.topology, itype, Ptr.ofI64(offset));
	}

	// (mapped for reading: the dispatches' barrier made their writes visible; waits for the GPU)
	public function readBuffer(id:Int, offset:Int, dst:haxe.io.Bytes, dstOffset:Int, size:Int) {
		if (Platform.os() == 3 || !compute) throw "helder.gfx: readBuffer: GL ES 3.1's (not " + backend + ")";
		use();
		if (size == 0) return;
		GL.glBindBuffer(GL.COPY_READ_BUFFER, buffers[id - 1]);
		var p = GL.glMapBufferRange(GL.COPY_READ_BUFFER, offset, size, GL.MAP_READ_BIT);
		if (p.isNull()) throw "helder.gfx: readBuffer: glMapBufferRange failed (GL error 0x" + StringTools.hex(GL.glGetError()) + ")";
		BytesPtr.copyIn(dst, dstOffset, p, size);
		GL.glUnmapBuffer(GL.COPY_READ_BUFFER);
	}

	function infoLog(o:Int, program:Bool):String {
		program ? GL.glGetProgramiv(o, GL.INFO_LOG_LENGTH, scratch) : GL.glGetShaderiv(o, GL.INFO_LOG_LENGTH, scratch);
		var n = scratch.value + 1;
		return Arena.scopedValue(a -> {
			var buf:Ptr<UInt8> = a.alloc(n);
			program ? GL.glGetProgramInfoLog(o, n, Ptr.nil(), buf) : GL.glGetShaderInfoLog(o, n, Ptr.nil(), buf);
			(buf : CString).toString();
		});
	}

	public function createPipeline(d:PipelineDesc):Int {
		use();
		var p = GL.glCreateProgram();
		GL.glAttachShader(p, shaders[d.vertex.id() - 1]);
		GL.glAttachShader(p, shaders[d.fragment.id() - 1]);
		GL.glLinkProgram(p);
		GL.glGetProgramiv(p, GL.LINK_STATUS, scratch);
		if (scratch.value == 0) {
			var log = infoLog(p, true);
			GL.glDeleteProgram(p);
			throw "helder.gfx: the pipeline does not link:\n" + log;
		}
		// the shaders' uniform blocks and samplers at their slots, by name
		GL.glUseProgram(p);
		for (b in bindings[d.vertex.id() - 1].concat(bindings[d.fragment.id() - 1]))
			Arena.scoped(a -> {
				var name = a.cstring(b.name);
				var block = b.kind == Uniform ? GL.glGetUniformBlockIndex(p, name) : GL.INVALID_INDEX;
				if (block != GL.INVALID_INDEX) GL.glUniformBlockBinding(p, block, b.slot) else {
					var loc = GL.glGetUniformLocation(p, name);
					if (loc >= 0) GL.glUniform1i(loc, b.slot);
				}
			});
		var targetLoc = Arena.scopedValue(a -> GL.glGetUniformLocation(p, a.cstring("u_target")));
		GL.glUseProgram(pipeline == null ? 0 : pipeline.program);
		if (d.layout.length > MAX_SLOTS) throw "helder.gfx: more than " + MAX_SLOTS + " vertex buffers";
		pipelines.push(new GLPipeline(p, targetLoc, d));
		return pipelines.length;
	}

	// (Android) the system takes the window: its EGL surface goes first
	function release() {
		// (Android only: no EGL import elsewhere, WebGL2's among them)
		if (Platform.target() < 9) return;
		if (eglSurface.isNull()) return;
		Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), Ptr.nil());
		Egl.eglDestroySurface(display, eglSurface);
		eglSurface = Ptr.nil();
		window = Ptr.nil();
		#if hxmc.dev_host
		if (helder.core.dev.Hosted.hosted() && helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONTEXT) == context) helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_SURFACE, Ptr.nil());
		#end
	}

	// an EGL surface on the window the Surface has now
	function attach() {
		// (not in the browser: no EGL import there)
		if (Platform.os() == 3) return;
		eglSurface = Egl.eglCreateWindowSurface(display, config, surface.handle, Ptr.nil());
		if (eglSurface.isNull()) fail("cannot create the EGL surface");
		window = surface.handle;
		#if hxmc.dev_host
		if (helder.core.dev.Hosted.hosted() && helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONTEXT) == context) helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_SURFACE, eglSurface);
		#end
	}


	// ---- shared textures: dma-bufs through EGL (Device.createShared, openShared)

	// "dmabuf" where EGL exports GL textures as dma-bufs and imports them
	// (EGL_MESA_image_dma_buf_export, EGL_EXT_image_dma_buf_import,
	// EGL_KHR_gl_texture_2D_image) and Linux lends a process's descriptors
	// (pidfd_getfd); not on Android, not in a browser; HELDER_NO_DMABUF=1:
	// none (the copy's path, tested where the GPU has them)
	public function sharing():Null<String> {
		if (Platform.os() == 3 || Platform.target() >= 9) return null;
		if (dmabuf == null) {
			use();
			var p = Egl.eglQueryString(display, EGL.EXTENSIONS);
			var ext = p.isNull() ? "" : (cast p : CString).toString();
			var ok = Sys.getEnv("HELDER_NO_DMABUF") != "1" && ext.indexOf("EGL_MESA_image_dma_buf_export") >= 0
				&& ext.indexOf("EGL_EXT_image_dma_buf_import") >= 0 && ext.indexOf("EGL_KHR_gl_texture_2D_image") >= 0;
			if (ok) {
				pCreateImage = Egl.eglGetProcAddress(Mem.cstr("eglCreateImageKHR"));
				pDestroyImage = Egl.eglGetProcAddress(Mem.cstr("eglDestroyImageKHR"));
				pExportQuery = Egl.eglGetProcAddress(Mem.cstr("eglExportDMABUFImageQueryMESA"));
				pExport = Egl.eglGetProcAddress(Mem.cstr("eglExportDMABUFImageMESA"));
				pImageTarget = Egl.eglGetProcAddress(Mem.cstr("glEGLImageTargetTexture2DOES"));
				ok = !pCreateImage.isNull() && !pDestroyImage.isNull() && !pExportQuery.isNull() && !pExport.isNull() && !pImageTarget.isNull();
			}
			dmabuf = ok;
			modifiers = ext.indexOf("EGL_EXT_image_dma_buf_import_modifiers") >= 0;
		}
		return dmabuf ? "dmabuf" : null;
	}

	// a render target exported as a dma-buf of one plane: its descriptor
	// (this process's), DRM fourcc, stride, offset and modifier in the handle,
	// with this process's id (the other one takes the descriptor: pidfd_getfd)
	public function createShared(w:Int, h:Int):Null<{id:Int, handle:String}> {
		if (sharing() == null) return null;
		use();
		var id = createTexture({width: w, height: h, renderTarget: true});
		var q:Ptr<Int32> = LibC.malloc(64);
		LibC.memset(q, 0, 64);
		var image = Arena.scopedValue(a -> EglImage.create(pCreateImage, display, context, EGL.GL_TEXTURE_2D_KHR, Ptr.ofI64(textures[id - 1]), ints(a, [EGL.NONE])));
		if (image.isNull()
			|| EglImage.query(pExportQuery, display, image, q, q.offset(1), q.offset(2)) == 0
			|| q[1] != 1
			|| EglImage.export(pExport, display, image, q.offset(4), q.offset(5), q.offset(6)) == 0) {
			if (!image.isNull()) EglImage.destroy(pDestroyImage, display, image);
			LibC.free(q);
			destroyTexture(id);
			return null;
		}
		images.set(id, {image: image, fd: q[4]});
		// (the process, the descriptor, fourcc, stride, offset, the modifier's high and low halves)
		var handle = "dmabuf:" + pid() + ":" + q[4] + ":" + q[0] + ":" + q[5] + ":" + q[6] + ":" + q[3] + ":" + q[2];
		LibC.free(q);
		return {id: id, handle: handle};
	}

	static var ownPid = 0;

	static function pid():Int {
		if (ownPid == 0) ownPid = Std.parseInt(haxe.io.Path.withoutDirectory(sys.FileSystem.fullPath("/proc/self"))) ?? 0;
		return ownPid;
	}

	public function openShared(handle:String, w:Int, h:Int):Int {
		#if ((!helder.os || helder.os == "android") && hxmc.target != "wasm32-wasi")
		if (Platform.target() >= 9 && StringTools.startsWith(handle, "ahb:")) return hardwareBuffer(handle, w, h);
		#end
		if (Platform.os() == 3 || Platform.target() >= 9) return 0;
		// (a browser's build compiles every method it meets: EGL's, a video's planes' not there)
		#if (hxmc.target != "wasm32-wasi")
		if (StringTools.startsWith(handle, "mem:")) return memory(handle, w, h);
		var own = StringTools.startsWith(handle, "dmabuf:0:");
		if (own && !imports()) return 0;
		#else
		var own = false;
		#end
		if (!StringTools.startsWith(handle, "dmabuf:") || !own && sharing() == null) return 0;
		var f = [for (x in handle.substr(7).split(":")) Std.parseInt(x) ?? 0];
		if (f.length < 7) return 0;
		use();
		// (the producer's descriptor, ours now: pidfd_open 434, pidfd_getfd 438;
		// this process's (pid 0: a video decoder's) as it is)
		var fd = f[1];
		if (!own) {
			var pidfd = LinuxCall.syscall(434, f[0], 0, 0).toInt();
			if (pidfd < 0) return 0;
			fd = LinuxCall.syscall(438, pidfd, f[1], 0).toInt();
			Posix.close(pidfd);
			if (fd < 0) return 0;
		}
		var attribs = [
			EGL.WIDTH, w, EGL.HEIGHT, h, EGL.LINUX_DRM_FOURCC_EXT, f[2], EGL.DMA_BUF_PLANE0_FD_EXT, fd, EGL.DMA_BUF_PLANE0_OFFSET_EXT, f[4],
			EGL.DMA_BUF_PLANE0_PITCH_EXT, f[3]
		];
		// (DRM_FORMAT_MOD_INVALID, 0x00ffffffffffffff: none said; an EGL without modifiers: the layout implied)
		if (modifiers && !(f[5] == 0xFFFFFF && f[6] == -1)) attribs = attribs.concat([EGL.DMA_BUF_PLANE0_MODIFIER_LO_EXT, f[6], EGL.DMA_BUF_PLANE0_MODIFIER_HI_EXT, f[5]]);
		attribs.push(EGL.NONE);
		var image = Arena.scopedValue(a -> EglImage.create(pCreateImage, display, Ptr.nil(), EGL.LINUX_DMA_BUF_EXT, Ptr.nil(), ints(a, attribs)));
		// (EGL keeps its own reference to the buffer)
		if (!own) Posix.close(fd);
		if (image.isNull()) return 0;
		GL.glGenTextures(1, scratch);
		var t = scratch.value;
		textures.push(t);
		infos.push(TextureInfo.of({width: w, height: h}));
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(GL.TEXTURE_2D, t);
		EglImage.target(pImageTarget, GL.TEXTURE_2D, image);
		GL.glBindTexture(GL.TEXTURE_2D, units[0]);
		images.set(textures.length, {image: image, fd: -1});
		return textures.length;
	}

	#if (hxmc.target != "wasm32-wasi")
	var importing:Null<Bool> = null;
	var norm16:Null<Bool> = null;

	// whether EGL imports dma-bufs (EGL_EXT_image_dma_buf_import: a video
	// decoder's planes, helder.platform.linux.AvVideo's), without exporting any
	function imports():Bool {
		if (importing == null) {
			use();
			var p = Egl.eglQueryString(display, EGL.EXTENSIONS);
			var ext = p.isNull() ? "" : (cast p : CString).toString();
			if (pCreateImage.isNull()) pCreateImage = Egl.eglGetProcAddress(Mem.cstr("eglCreateImageKHR"));
			if (pDestroyImage.isNull()) pDestroyImage = Egl.eglGetProcAddress(Mem.cstr("eglDestroyImageKHR"));
			if (pImageTarget.isNull()) pImageTarget = Egl.eglGetProcAddress(Mem.cstr("glEGLImageTargetTexture2DOES"));
			importing = Sys.getEnv("HELDER_NO_DMABUF") != "1" && ext.indexOf("EGL_EXT_image_dma_buf_import") >= 0 && !pCreateImage.isNull()
				&& !pDestroyImage.isNull() && !pImageTarget.isNull();
			modifiers = ext.indexOf("EGL_EXT_image_dma_buf_import_modifiers") >= 0;
		}
		return importing;
	}

	// (a video frame's plane in memory, helder.web.media's: "mem:ADDRESS:PITCH:
	// FORMAT:N", its rows copied into a texture of w x h as it is made: r8,
	// rg8; r16 and rg16 where GL has EXT_texture_norm16)
	function memory(handle:String, w:Int, h:Int):Int {
		var at = handle.split(":");
		if (at.length < 4 || at[1].length != 16) return 0;
		use();
		if (norm16 == null) {
			var p = GL.glGetString(GL.EXTENSIONS);
			norm16 = !p.isNull() && (cast p : CString).toString().indexOf("GL_EXT_texture_norm16") >= 0;
		}
		// (R16_EXT, RG16_EXT: 16 bits read as 0..1)
		var f = switch at[3] {
			case "r8": [GL.R8, GL.RED, GL.UNSIGNED_BYTE, 1];
			case "rg8": [GL.RG8, GL.RG, GL.UNSIGNED_BYTE, 2];
			case "r16" if (norm16): [0x822A, GL.RED, GL.UNSIGNED_SHORT, 2];
			case "rg16" if (norm16): [0x822C, GL.RG, GL.UNSIGNED_SHORT, 4];
			case _: null;
		}
		var pitch = Std.parseInt(at[2]) ?? 0;
		if (f == null || pitch <= 0 || pitch % f[3] != 0) return 0;
		var src = Ptr.ofI64((cast haxe.Int64.make(word(at[1], 0), word(at[1], 8)) : Int64));
		GL.glGenTextures(1, scratch);
		var t = scratch.value;
		textures.push(t);
		infos.push(TextureInfo.of({width: w, height: h, format: at[3] == "r8" ? R8 : RG8}));
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(GL.TEXTURE_2D, t);
		GL.glTexStorage2D(GL.TEXTURE_2D, 1, f[0], w, h);
		GL.glPixelStorei(GL.UNPACK_ALIGNMENT, 1);
		GL.glPixelStorei(UNPACK_ROW_LENGTH, Std.int(pitch / f[3]));
		GL.glTexSubImage2D(GL.TEXTURE_2D, 0, 0, 0, w, h, f[1], f[2], src);
		GL.glPixelStorei(UNPACK_ROW_LENGTH, 0);
		GL.glBindTexture(GL.TEXTURE_2D, units[0]);
		return textures.length;
	}

	static inline var UNPACK_ROW_LENGTH = 0x0CF2;
	#end

	// (8 hex digits at i: 32 bits)
	static function word(hex:String, i:Int):Int {
		var v = 0;
		for (k in i...i + 8) {
			var c = hex.charCodeAt(k);
			v = v << 4 | (c <= 57 ? c - 48 : (c | 32) - 87);
		}
		return v;
	}

	public function frameInto(id:Int)
		frameTarget = id;

	#if ((!helder.os || helder.os == "android") && hxmc.target != "wasm32-wasi")
	// (textures on an EGLImage of an AHardwareBuffer of another's, sampled
	// as GL_TEXTURE_EXTERNAL_OES: a shader's samplerExternalOES)
	final externals = new Map<Int, Bool>();
	var pClientBuffer = Ptr.nil();

	// "ahb:ADDRESS:..." (an AHardwareBuffer of this process's: a video
	// decoder's, helder.platform.android.McVideo) as an external texture, no
	// copy: its YUV the driver's to convert as the buffer is tagged; the
	// EGLImage holds the buffer while the texture lives
	function hardwareBuffer(handle:String, w:Int, h:Int):Int {
		var hex = handle.split(":")[1];
		if (hex == null || hex.length != 16) return 0;
		var at = Ptr.ofI64((cast haxe.Int64.make(word(hex, 0), word(hex, 8)) : Int64));
		use();
		if (pClientBuffer.isNull()) pClientBuffer = proc("eglGetNativeClientBufferANDROID");
		if (pCreateImage.isNull()) pCreateImage = proc("eglCreateImageKHR");
		if (pDestroyImage.isNull()) pDestroyImage = proc("eglDestroyImageKHR");
		if (pImageTarget.isNull()) pImageTarget = proc("glEGLImageTargetTexture2DOES");
		if (pClientBuffer.isNull() || pCreateImage.isNull() || pDestroyImage.isNull() || pImageTarget.isNull()) return 0;
		var client = EglSync.clientBuffer(pClientBuffer, at);
		if (client.isNull()) return 0;
		var image = Arena.scopedValue(a -> EglImage.create(pCreateImage, display, Ptr.nil(), EGL.NATIVE_BUFFER_ANDROID, client, ints(a, [EGL.IMAGE_PRESERVED_KHR, 1, EGL.NONE])));
		if (image.isNull()) return 0;
		GL.glGenTextures(1, scratch);
		var t = scratch.value;
		textures.push(t);
		infos.push(TextureInfo.of({width: w, height: h}));
		var id = textures.length;
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(EXTERNAL, t);
		EglImage.target(pImageTarget, EXTERNAL, image);
		GL.glBindTexture(EXTERNAL, 0);
		images.set(id, {image: image, fd: -1});
		externals.set(id, true);
		return id;
	}

	static inline var EXTERNAL = 0x8D65; // GL_TEXTURE_EXTERNAL_OES
	#end

	// ---- a buffer of the system's as a render target (Android's
	// AHardwareBuffer through EGL_ANDROID_get_native_client_buffer:
	// helder.engine.ui.layers.android.Layers), its frames fenced, not finished

	#if (hxmc.target != "wasm32-wasi")
	// the EGL display, and an extension's function (nil: none)
	public function egl():Ptr
		return display;

	public function proc(name:String):Ptr
		return Arena.scopedValue(a -> Egl.eglGetProcAddress(a.cstring(name)));

	// a texture of image (an EGLImage, now the texture's: destroyed with
	// it) of w x h, to frame into (frameInto); 0 where GL cannot
	public function imageTexture(image:Ptr, w:Int, h:Int):Int {
		use();
		if (pImageTarget.isNull()) pImageTarget = proc("glEGLImageTargetTexture2DOES");
		if (pDestroyImage.isNull()) pDestroyImage = proc("eglDestroyImageKHR");
		if (pImageTarget.isNull() || pDestroyImage.isNull()) return 0;
		// (no storage of its own: the image is it)
		GL.glGenTextures(1, scratch);
		var t = scratch.value;
		textures.push(t);
		infos.push(TextureInfo.of({width: w, height: h, renderTarget: true}));
		var id = textures.length;
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(GL.TEXTURE_2D, t);
		EglImage.target(pImageTarget, GL.TEXTURE_2D, image);
		GL.glBindTexture(GL.TEXTURE_2D, units[0]);
		images.set(id, {image: image, fd: -1});
		fenced.set(id, true);
		return id;
	}

	// the GPU's work so far flushed, a native fence of its end (its
	// descriptor, the caller's to close; -1 where EGL has none: finished then)
	public function fence():Int {
		use();
		if (!fenceLooked) {
			fenceLooked = true;
			var p = Egl.eglQueryString(display, EGL.EXTENSIONS);
			var ext = p.isNull() ? "" : (cast p : CString).toString();
			if (ext.indexOf("EGL_ANDROID_native_fence_sync") >= 0) {
				pCreateSync = proc("eglCreateSyncKHR");
				pDestroySync = proc("eglDestroySyncKHR");
				pDupFence = proc("eglDupNativeFenceFDANDROID");
			}
		}
		if (pCreateSync.isNull() || pDestroySync.isNull() || pDupFence.isNull()) {
			GL.glFinish();
			return -1;
		}
		var sync = Arena.scopedValue(a -> EglSync.create(pCreateSync, display, EGL.SYNC_NATIVE_FENCE_ANDROID, ints(a, [EGL.NONE])));
		if (sync.isNull()) {
			GL.glFinish();
			return -1;
		}
		// (the fence's descriptor exists once the commands are flushed)
		GL.glFlush();
		var fd = EglSync.dup(pDupFence, display, sync);
		EglSync.destroy(pDestroySync, display, sync);
		if (fd < 0) GL.glFinish();
		return fd;
	}

	// frameInto's texture's x, y, w x h read into dst (rows of stride
	// bytes, top to bottom, at their place): a buffer of the system's in
	// memory (helder.engine.ui.layers.linux.Layers' wl_shm)
	public function readInto(x:Int, y:Int, w:Int, h:Int, dst:Ptr, stride:Int) {
		use();
		beginPass({colors: [{load: Load}]});
		GL.glPixelStorei(GL.PACK_ALIGNMENT, 4);
		GL.glPixelStorei(GL.PACK_ROW_LENGTH, stride >> 2);
		GL.glReadPixels(x, y, w, h, GL.RGBA, GL.UNSIGNED_BYTE, dst.add(y * stride + x * 4));
		GL.glPixelStorei(GL.PACK_ROW_LENGTH, 0);
	}

	var fenceLooked = false;
	var pCreateSync = Ptr.nil();
	var pDestroySync = Ptr.nil();
	var pDupFence = Ptr.nil();
	#end

	// (a pass without a colour texture while frameInto's is set: into it)
	inline function framePass(p:PassDesc):PassDesc {
		var c = p.colors[0];
		return frameTarget == 0 || c.texture != null ? p : {colors: [{load: c.load, clear: c.clear, texture: new Texture(frameTarget)}]};
	}

	public function beginFrame():Bool {
		use();
		if (frameTarget != 0) {
			framed = true;
			ring ^= 1;
			cursor = 0;
			width = infos[frameTarget - 1].width;
			height = infos[frameTarget - 1].height;
			return true;
		}
		if (framed) {
			framed = false;
			if (Platform.os() != 3) querySize();
		}
		// (Android: a new window after a Resume, none while suspended; the
		// target's comparison alone, folded elsewhere)
		if (Platform.target() >= 9) if (surface.kind != Headless) {
			if (surface.handle != window) {
				release();
				if (surface.handle.isNull()) return false;
				attach();
				if (Egl.eglMakeCurrent(display, eglSurface, eglSurface, context) == 0) fail("eglMakeCurrent");
			}
			if (eglSurface.isNull()) return false;
		}
		ring ^= 1;
		cursor = 0;
		if (surface.kind != Headless) querySize();
		else if (Platform.os() != 3 && (surface.width != width || surface.height != height)) resizeHeadless();
		return true;
	}

	public function beginPass(p:PassDesc) {
		passQueries = p.queries == null ? 0 : p.queries.id();
		p = framePass(p);
		var c = p.colors[0], d = p.depth, mask = 0;
		if (c.texture == null) {
			if (framebuffer != 0) GL.glBindFramebuffer(GL.FRAMEBUFFER, framebuffer = 0);
			GL.glViewport(0, 0, width, height);
			flipped = false;
		} else {
			// (one framebuffer object, its attachments changed when the pass's textures do)
			var info = infos[c.texture.id() - 1];
			var layer = c.layer == null ? 0 : c.layer;
			info.checkPass(d, layer);
			if (fbo == 0) {
				GL.glGenFramebuffers(1, scratch);
				fbo = scratch.value;
			}
			if (framebuffer != fbo) GL.glBindFramebuffer(GL.FRAMEBUFFER, framebuffer = fbo);
			// (attachments by handle: textures' and renderbuffers' names are apart)
			var colorId = c.texture.id(), depthId = d == null ? 0 : d.texture.id();
			if (info.samples > 1 || c.resolve != null)
				info.checkSamples(depthId == 0 ? null : infos[depthId - 1], c.resolve == null ? null : infos[c.resolve.id() - 1]);
			if (colorId != fboColor || depthId != fboDepth || layer != fboLayer) {
				attachTarget(GL.COLOR_ATTACHMENT0, fboColor = colorId, fboLayer = layer);
				attachTarget(GL.DEPTH_ATTACHMENT, fboDepth = depthId);
				var status = GL.glCheckFramebufferStatus(GL.FRAMEBUFFER);
				if (status != GL.FRAMEBUFFER_COMPLETE) throw "helder.gfx: beginPass: the textures are no complete framebuffer (status " + status + ")";
			}
			GL.glViewport(0, 0, info.width, info.height);
			resolving = c.resolve == null ? 0 : c.resolve.id();
			passW = info.width;
			passH = info.height;
			flipped = true;
		}
		// (upside down into a texture: its faces turn clockwise)
		if (flipped != frontCW) GL.glFrontFace((frontCW = flipped) ? GL.CW : GL.CCW);
		if (c.load != Load) {
			var k = c.clear;
			k == null ? GL.glClearColor(0, 0, 0, 1) : GL.glClearColor(k.x, k.y, k.z, k.w);
			mask |= GL.COLOR_BUFFER_BIT;
		}
		if (d != null && d.load != Load) {
			GL.glClearDepthf(d.clear == null ? 1 : d.clear);
			// (the mask applies to clears too)
			if (!depthMask) GL.glDepthMask(depthMask = true);
			mask |= GL.DEPTH_BUFFER_BIT;
		}
		if (mask != 0) GL.glClear(mask);
		pipeline = null;
	}

	public function setPipeline(id:Int) {
		var p = pipelines[id - 1];
		if (p == pipeline) return;
		pipeline = p;
		GL.glUseProgram(p.program);
		// (the flips of the shader definitions' GLSL: the fragment position's in
		// the frame, the position's into a texture)
		var target = flipped ? -1 : height;
		if (p.targetLoc >= 0 && p.target != target) {
			p.target = target;
			flipped ? GL.glUniform2f(p.targetLoc, 0, 1) : GL.glUniform2f(p.targetLoc, height, -1);
		}
		if (p.cull == 0) GL.glDisable(GL.CULL_FACE) else {
			GL.glEnable(GL.CULL_FACE);
			GL.glCullFace(p.cull);
		}
		if (p.depthFunc == 0) GL.glDisable(GL.DEPTH_TEST) else {
			GL.glEnable(GL.DEPTH_TEST);
			GL.glDepthFunc(p.depthFunc);
		}
		if (p.depthWrite != depthMask) GL.glDepthMask(depthMask = p.depthWrite);
		if (p.blend == Opaque) GL.glDisable(GL.BLEND) else {
			GL.glEnable(GL.BLEND);
			GL.glBlendEquation(GL.FUNC_ADD);
			switch p.blend {
				case Alpha: GL.glBlendFuncSeparate(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA, GL.ONE, GL.ONE_MINUS_SRC_ALPHA);
				case Additive: GL.glBlendFuncSeparate(GL.ONE, GL.ONE, GL.ONE, GL.ONE);
				case Multiply: GL.glBlendFuncSeparate(GL.DST_COLOR, GL.ZERO, GL.ZERO, GL.ONE);
				case DestinationIn: GL.glBlendFuncSeparate(GL.ZERO, GL.SRC_ALPHA, GL.ZERO, GL.SRC_ALPHA);
				case _: GL.glBlendFuncSeparate(GL.ONE, GL.ONE_MINUS_SRC_ALPHA, GL.ONE, GL.ONE_MINUS_SRC_ALPHA);
			}
		}
		dirty = true;
	}

	public function setVertexBuffer(slot:Int, id:Int, offset:Int) {
		vbufs[slot] = buffers[id - 1];
		voffs[slot] = offset;
		dirty = true;
	}

	public function setUniforms(slot:Int, data:haxe.io.Bytes, offset:Int, size:Int) {
		if (offset < 0 || size < 0 || offset + size > data.length) throw "helder.gfx: setUniforms: outside the data";
		var n = (size + uniformAlign - 1) & ~(uniformAlign - 1);
		if (cursor + n > Encoder.UNIFORM_RING) throw "helder.gfx: setUniforms: more than " + Encoder.UNIFORM_RING + " bytes of uniforms in a frame";
		if (rings[ring] == 0) {
			GL.glGenBuffers(1, scratch);
			rings[ring] = scratch.value;
			GL.glBindBuffer(GL.UNIFORM_BUFFER, rings[ring]);
			GL.glBufferData(GL.UNIFORM_BUFFER, Encoder.UNIFORM_RING, Ptr.nil(), GL.STREAM_DRAW);
		} else GL.glBindBuffer(GL.UNIFORM_BUFFER, rings[ring]);
		// (a fast call: the Bytes cannot move during it; the range: whole 16-byte rows)
		GL.glBufferSubData(GL.UNIFORM_BUFFER, cursor, size, BytesPtr.of(data, offset, size));
		GL.glBindBufferRange(GL.UNIFORM_BUFFER, slot, rings[ring], cursor, (size + 15) & ~15);
		cursor += n;
	}

	public function draw(vertices:Int, instances:Int, first:Int) {
		attributes(0);
		instances == 1 ? GL.glDrawArrays(pipeline.topology, first, vertices) : GL.glDrawArraysInstanced(pipeline.topology, first, vertices, instances);
	}

	public function setTexture(slot:Int, texture:Int, sampler:Int) {
		GL.glActiveTexture(GL.TEXTURE0 + slot);
		var info = infos[texture - 1];
		#if ((!helder.os || helder.os == "android") && hxmc.target != "wasm32-wasi")
		if (externals.exists(texture)) {
			GL.glBindTexture(EXTERNAL, textures[texture - 1]);
			GL.glBindSampler(slot, samplers[sampler - 1]);
			return;
		}
		#end
		if (info.cube) GL.glBindTexture(GL.TEXTURE_CUBE_MAP, unitsCube[slot] = textures[texture - 1]);
		else if (info.array) GL.glBindTexture(GL.TEXTURE_2D_ARRAY, unitsArray[slot] = textures[texture - 1]);
		else GL.glBindTexture(GL.TEXTURE_2D, units[slot] = textures[texture - 1]);
		GL.glBindSampler(slot, samplers[sampler - 1]);
	}

	public function setIndexBuffer(id:Int, format:IndexFormat, offset:Int) {
		ibufSet = buffers[id - 1];
		itype = format == UInt16 ? GL.UNSIGNED_SHORT : GL.UNSIGNED_INT;
		ioffset = offset;
	}

	public function drawIndexed(count:Int, instances:Int, first:Int, baseVertex:Int) {
		attributes(baseVertex);
		if (ibuf != ibufSet) GL.glBindBuffer(GL.ELEMENT_ARRAY_BUFFER, ibuf = ibufSet);
		var at:Int = ioffset + first * (itype == GL.UNSIGNED_SHORT ? 2 : 4);
		instances == 1 ? GL.glDrawElements(pipeline.topology, count, itype, Ptr.ofI64(at)) : GL.glDrawElementsInstanced(pipeline.topology, count, itype, Ptr.ofI64(at), instances);
	}

	// the vertex attributes, when the pipeline, a vertex buffer or the base vertex changed
	function attributes(first:Int) {
		if (!dirty && first == base) return;
		var p = pipeline, mask = 0;
		for (i in 0...p.locations.length) {
			var slot = p.slots[i], loc = p.locations[i];
			GL.glBindBuffer(GL.ARRAY_BUFFER, vbufs[slot]);
			var instanced = p.instanced & (1 << slot) != 0;
			var at:Int = voffs[slot] + (instanced ? 0 : first * p.strides[slot]) + p.offsets[i];
			GL.glVertexAttribPointer(loc, p.sizes[i], p.types[i], p.normalized[i], p.strides[slot], Ptr.ofI64(at));
			if (enabled & (1 << loc) == 0) GL.glEnableVertexAttribArray(loc);
			if ((divided & (1 << loc) != 0) != instanced) {
				GL.glVertexAttribDivisor(loc, instanced ? 1 : 0);
				divided ^= 1 << loc;
			}
			mask |= 1 << loc;
		}
		for (loc in 0...16)
			if (enabled & ~mask & (1 << loc) != 0) GL.glDisableVertexAttribArray(loc);
		enabled = mask;
		base = first;
		dirty = false;
	}

	// (the bound framebuffer's attachment: a texture's, a renderbuffer's, or none)
	// (attaching replaces what was attached there, 0 detaches it)
	function attachTarget(at:Int, id:Int, layer = 0) {
		var info = id == 0 ? null : infos[id - 1];
		if (info != null && info.samples > 1) GL.glFramebufferRenderbuffer(GL.FRAMEBUFFER, at, GL.RENDERBUFFER, textures[id - 1]);
		else if (info != null && info.array) GL.glFramebufferTextureLayer(GL.FRAMEBUFFER, at, textures[id - 1], 0, layer);
		else GL.glFramebufferTexture2D(GL.FRAMEBUFFER, at, info != null && info.cube ? GL.TEXTURE_CUBE_MAP_POSITIVE_X + layer : GL.TEXTURE_2D, id == 0 ? 0 : textures[id - 1], 0);
	}

	// a multisampled pass's colour resolved into its resolve target (a blit)
	// ---- occlusion queries: a set's GL names, each one's state (1 begun,
	// its answer not yet read) and last answer (-1 none)
	final querySets:Array<Null<{names:Array<Int>, pending:Array<Bool>, results:Array<Int>, stale:Array<Bool>}>> = [];
	var passQueries = 0;
	var activeQuery = -1;

	public function createQueries(count:Int):Int {
		var names = [];
		for (_ in 0...count) {
			GL.glGenQueries(1, scratch);
			names.push(scratch.value);
		}
		querySets.push({names: names, pending: [for (_ in 0...count) false], results: [for (_ in 0...count) -1], stale: [for (_ in 0...count) false]});
		return querySets.length;
	}

	public function destroyQueries(id:Int) {
		var q = querySets[id - 1];
		if (q == null) return;
		for (n in q.names) {
			scratch.value = n;
			GL.glDeleteQueries(1, scratch);
		}
		querySets[id - 1] = null;
	}

	public function queryResult(id:Int, k:Int):Int {
		var q = querySets[id - 1];
		if (q == null || k < 0 || k >= q.names.length) return -1;
		if (q.pending[k]) {
			GL.glGetQueryObjectuiv(q.names[k], GL.QUERY_RESULT_AVAILABLE, scratch);
			if (scratch.value != 0) {
				GL.glGetQueryObjectuiv(q.names[k], GL.QUERY_RESULT, scratch);
				q.results[k] = q.stale[k] ? -1 : scratch.value != 0 ? 1 : 0;
				q.pending[k] = q.stale[k] = false;
			}
		}
		return q.results[k];
	}

	public function resetQuery(id:Int, k:Int) {
		var q = querySets[id - 1];
		if (q == null || k < 0 || k >= q.names.length) return;
		q.results[k] = -1;
		if (q.pending[k]) q.stale[k] = true;
	}

	public function beginQuery(k:Int) {
		activeQuery = -1;
		var q = passQueries == 0 ? null : querySets[passQueries - 1];
		if (q == null || k < 0 || k >= q.names.length) return;
		// (its last answer still to come: not begun again, so that one comes)
		if (q.pending[k]) {
			queryResult(passQueries, k);
			if (q.pending[k]) return;
		}
		GL.glBeginQuery(GL.ANY_SAMPLES_PASSED, q.names[k]);
		activeQuery = k;
	}

	public function endQuery() {
		if (activeQuery < 0) return;
		GL.glEndQuery(GL.ANY_SAMPLES_PASSED);
		querySets[passQueries - 1].pending[activeQuery] = true;
		activeQuery = -1;
	}

	public function endPass() {
		passQueries = 0;
		if (resolving == 0) return;
		if (resolveFbo == 0) {
			GL.glGenFramebuffers(1, scratch);
			resolveFbo = scratch.value;
		}
		GL.glBindFramebuffer(GL.FRAMEBUFFER, resolveFbo);
		if (resolveAttached != resolving)
			GL.glFramebufferTexture2D(GL.FRAMEBUFFER, GL.COLOR_ATTACHMENT0, GL.TEXTURE_2D, textures[(resolveAttached = resolving) - 1], 0);
		GL.glBindFramebuffer(GL.READ_FRAMEBUFFER, fbo);
		GL.glBindFramebuffer(GL.DRAW_FRAMEBUFFER, resolveFbo);
		GL.glBlitFramebuffer(0, 0, passW, passH, 0, 0, passW, passH, GL.COLOR_BUFFER_BIT, GL.NEAREST);
		GL.glBindFramebuffer(GL.FRAMEBUFFER, framebuffer = fbo);
		resolving = 0;
	}

	public function endFrame() {
		// (into a shared texture: complete before the other process is told)
		if (frameTarget != 0) {
			if (images.exists(frameTarget) && !fenced.exists(frameTarget)) GL.glFinish();
			return;
		}
		if (quiet) return;
		if (Platform.os() == 3) WebGL.swap(web) else if (surface.kind != Headless && !eglSurface.isNull()) swap();
	}

	// (the next swap's changed rectangles: Device.damaged; EGL's function
	// that takes them, looked up once, nil where it has none)
	var damage:Null<Array<Int>> = null;
	var pSwapDamage = Ptr.nil();
	var swapLooked = false;

	public function damaged(rects:Null<Array<Int>>)
		damage = rects;

	// (#if, not the caller's Platform test: hxmc lowers every method of a
	// class it meets, so a browser build linked libEGL through this one)
	function swap() {
		#if (hxmc.target != "wasm32-wasi")
		var r = damage, n = r == null ? 0 : Std.int(r.length / 4);
		damage = null;
		if (n > 0 && !swapLooked) {
			swapLooked = true;
			var p = Egl.eglQueryString(display, EGL.EXTENSIONS);
			var ext = p.isNull() ? "" : (cast p : CString).toString();
			if (ext.indexOf("EGL_KHR_swap_buffers_with_damage") >= 0) pSwapDamage = Egl.eglGetProcAddress(Mem.cstr("eglSwapBuffersWithDamageKHR"));
			else if (ext.indexOf("EGL_EXT_swap_buffers_with_damage") >= 0) pSwapDamage = Egl.eglGetProcAddress(Mem.cstr("eglSwapBuffersWithDamageEXT"));
		}
		if (n == 0 || pSwapDamage.isNull()) {
			Egl.eglSwapBuffers(display, eglSurface);
			return;
		}
		Arena.scoped(a -> {
			var p:Ptr<Int32> = a.alloc(16 * n), h = height;
			for (i in 0...n) {
				p[4 * i] = r[4 * i];
				p[4 * i + 1] = h - r[4 * i + 3];
				p[4 * i + 2] = r[4 * i + 2] - r[4 * i];
				p[4 * i + 3] = r[4 * i + 3] - r[4 * i + 1];
			}
			EglSwap.damaged(pSwapDamage, display, eglSurface, p, n);
		});
		#end
	}

	public function readPixels(dst:haxe.io.Bytes) {
		use();
		var row = width * 4, size = row * height;
		if (dst.length < size) throw "helder.gfx: readPixels: " + size + " bytes needed";
		if (pixelsSize < size) {
			LibC.free(pixels);
			pixels = LibC.malloc((size : Int64));
			pixelsSize = size;
		}
		if (frameTarget != 0) {
			// (frameInto's texture: drawn upside down, its rows top to bottom)
			beginPass({colors: [{load: Load}]});
			GL.glPixelStorei(GL.PACK_ALIGNMENT, 1);
			GL.glReadPixels(0, 0, width, height, GL.RGBA, GL.UNSIGNED_BYTE, pixels);
			BytesPtr.copyIn(dst, 0, pixels, size);
			return;
		}
		if (framebuffer != 0) GL.glBindFramebuffer(GL.FRAMEBUFFER, framebuffer = 0);
		GL.glPixelStorei(GL.PACK_ALIGNMENT, 1);
		GL.glReadPixels(0, 0, width, height, GL.RGBA, GL.UNSIGNED_BYTE, pixels);
		// GL's rows go bottom to top
		for (y in 0...height)
			BytesPtr.copyIn(dst, y * row, pixels.add((height - 1 - y) * row), row);
	}

	public function dispose() {
		use();
		#if hxmc.dev
		deleteAll();
		#end
		if (fbo != 0) {
			scratch.value = fbo;
			GL.glDeleteFramebuffers(1, scratch);
		}
		if (resolveFbo != 0) {
			scratch.value = resolveFbo;
			GL.glDeleteFramebuffers(1, scratch);
		}
		for (r in rings)
			if (r != 0) {
				scratch.value = r;
				GL.glDeleteBuffers(1, scratch);
			}
		#if hxmc.dev_host
		// (handing over: the context, its surface and the display left to the next build, not current on this thread)
		if (Platform.os() != 3 && helder.core.dev.Hosted.hosted() && helder.core.dev.Hosted.get(helder.core.dev.Hosted.EGL_CONTEXT) == context && !context.isNull()) {
			if (helder.core.dev.Hosted.handingOver) {
				Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), Ptr.nil());
				LibC.free(pixels);
				LibC.free(scratch);
				return;
			}
			helder.core.dev.Hosted.set(helder.core.dev.Hosted.EGL_CONTEXT, Ptr.nil());
		}
		#end
		current = null;
		if (Platform.os() == 3) WebGL.release(web) else {
			Egl.eglMakeCurrent(display, Ptr.nil(), Ptr.nil(), Ptr.nil());
			Egl.eglDestroyContext(display, context);
			if (!eglSurface.isNull()) Egl.eglDestroySurface(display, eglSurface);
			if (Platform.target() >= 9) surface.lost = null;
			// (the display is the process's, every window's: terminated with the last device)
			if (--alive == 0) Egl.eglTerminate(display);
		}
		LibC.free(pixels);
		LibC.free(scratch);
	}
}

// a compute stage's linked program and its resources
private class GLCompute {
	public final program:Int;
	public final bindings:Array<ShaderBinding>;

	public function new(program:Int, bindings:Array<ShaderBinding>) {
		this.program = program;
		this.bindings = bindings;
	}
}

// a linked program and its vertex attributes, flattened for draw
private class GLPipeline {
	public final program:Int;
	public final targetLoc:Int; // u_target (-1: none), as set: the frame's height, or -1 (a texture)
	public var target = -2;
	public final topology:Int;
	public final cull:Int; // 0: none, else GL.FRONT or GL.BACK
	public final depthFunc:Int; // 0: no depth test, else GL.NEVER + Compare
	public final depthWrite:Bool;
	public final blend:Blend;
	public final strides:Array<Int> = [];
	public var instanced = 0; // the slots stepping per instance, a mask
	public final slots:Array<Int> = [];
	public final locations:Array<Int> = [];
	public final sizes:Array<Int> = [];
	public final types:Array<Int> = [];
	public final normalized:Array<Bool> = [];
	public final offsets:Array<Int> = [];

	public function new(program:Int, targetLoc:Int, d:PipelineDesc) {
		this.program = program;
		this.targetLoc = targetLoc;
		topology = switch d.topology {
			case null | Triangles: GL.TRIANGLES;
			case TriangleStrip: GL.TRIANGLE_STRIP;
			case Lines: GL.LINES;
			case Points: GL.POINTS;
		}
		cull = switch d.cull {
			case null | None: 0;
			case Front: GL.FRONT;
			case Back: GL.BACK;
		}
		depthWrite = d.depthWrite == true;
		var c:Compare = d.depthCompare == null ? Always : d.depthCompare;
		// (GL tests nothing and writes nothing without the depth test)
		depthFunc = c == Always && !depthWrite ? 0 : GL.NEVER + (cast c : Int);
		blend = d.blend == null ? Opaque : d.blend;
		for (slot in 0...d.layout.length) {
			var l = d.layout[slot];
			strides.push(l.stride);
			if (l.step == Instance) instanced |= 1 << slot;
			for (a in l.attributes) {
				slots.push(slot);
				locations.push(a.location);
				offsets.push(a.offset);
				sizes.push(switch a.format {
					case Float1: 1;
					case Float2: 2;
					case Float3: 3;
					case Float4 | UByte4Norm: 4;
				});
				types.push(a.format == UByte4Norm ? GL.UNSIGNED_BYTE : GL.FLOAT);
				normalized.push(a.format == UByte4Norm);
			}
		}
	}
}
