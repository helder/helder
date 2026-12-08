package helder.js.dom;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.dom.HTMLCanvasElement;
import helder.engine.dom.canvas.ImageData;
import helder.engine.ui.box.TextureSurface;
import helder.gfx.Device;
import helder.gfx.Texture;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.GlslEs;
import helder.js.dom.gl.GlDriver;
import helder.js.dom.gl.GlFormat;

// what a script holds of a context's: the same object each time it is asked for
class GlObject {
	public final context:WebGlContext;
	public var deleted = false;
	public final object:JsDom;

	public function new(context:WebGlContext, iface:String) {
		this.context = context;
		object = new JsDom(proto(iface), this);
	}
}

class GlShader extends GlObject {
	public final type:Int;
	public var source = "";
	public var parsed:Null<GlslParsed> = null;

	public function new(context:WebGlContext, type:Int) {
		super(context, "WebGLShader");
		this.type = type;
	}
}

class GlUniformLocation {
	public final program:GlProgram;
	public final link:GlslLinkResult;
	public final info:GlslUniformInfo;
	public final index:Int;

	public function new(program:GlProgram, info:GlslUniformInfo, index:Int) {
		this.program = program;
		link = program.link;
		this.info = info;
		this.index = index;
	}
}

class GlProgram extends GlObject {
	public var vertex:Null<GlShader> = null;
	public var fragment:Null<GlShader> = null;
	public var linked = false;
	public var log = "";
	public final locations = new Map<String, Int>();
	public var link:Null<GlslLinkResult> = null;
	public var id = 0;
	public var uniforms:Null<Bytes> = null;
	// by a sampler's slot: its texture unit and its kind
	public var units:Array<Int> = [];
	public var kinds:Array<GlKind> = [];
	public var shadows:Array<Bool> = [];
	// by a block's index: the buffer binding it reads
	public var bindings:Array<Int> = [];
	public var drawId = -1;
	public var depthRange = -1;

	public function new(context:WebGlContext)
		super(context, "WebGLProgram");

	public function find(name:String):Null<GlUniformLocation> {
		if (!linked) return null;
		var index = 0, base = name;
		if (StringTools.endsWith(name, "]")) {
			var at = name.lastIndexOf("[");
			base = name.substr(0, at);
			index = Std.parseInt(name.substring(at + 1, name.length - 1)) ?? -1;
		}
		for (u in link.uniforms) if (u.block < 0 && u.name == base && index >= 0 && index < u.size && (base == name || u.isArray)) return new GlUniformLocation(this, u, index);
		return null;
	}
}

// its bytes kept here: the GPU's copy made at the draw that reads it
class GlBuffer extends GlObject {
	public var bytes = Bytes.alloc(0);
	public var size = 0;
	public var usage = 0x88E4;
	public var version = 0;
	public var target = 0;

	var id = 0;
	var from = 0;
	var to = 0;
	final floats = new Map<String, {id:Int, version:Int}>();
	final tops = new Map<String, {top:Int, version:Int}>();

	public function new(context:WebGlContext)
		super(context, "WebGLBuffer");

	public function data(b:Bytes, size:Int) {
		bytes = b;
		this.size = size;
		changed(0, size);
	}

	public function changed(a:Int, b:Int) {
		if (from == to) {
			from = a;
			to = b;
		} else {
			if (a < from) from = a;
			if (b > to) to = b;
		}
		if (to > size) to = size;
		version++;
	}

	public function native():Int {
		if (id == 0) id = context.driver.createBuffer();
		if (to > from) context.driver.setBuffer(id, bytes, size, from, to);
		from = to = 0;
		return id;
	}

	// an attribute's vertices as floats (an integer one's as 32-bit ones), for a back end without its format
	public function converted(a:GlPointer, size:Int):Int {
		var n = GlFormat.typeBytes(a.type), stride = a.stride > 0 ? a.stride : a.size * n;
		var key = '${a.type},${a.size},${a.normalized},${a.integer},$stride,${a.offset}', made = floats.get(key);
		if (made != null && made.version == version) return made.id;
		var count = Std.int((this.size - a.offset - a.size * n) / stride) + 1, out = Bytes.alloc(count * 4 * a.size);
		for (i in 0...count) for (c in 0...a.size) {
			var to = (i * a.size + c) * 4, at = a.offset + i * stride + c * n;
			if (!a.integer) out.setFloat(to, GlFormat.component(bytes, at, a.type, a.normalized));
			else out.setInt32(to, n == 4 ? bytes.getInt32(at) : Std.int(GlFormat.component(bytes, at, a.type, false)));
		}
		var k = made == null ? context.driver.createBuffer() : made.id;
		context.driver.setBuffer(k, out, out.length, 0, out.length);
		floats.set(key, {id: k, version: version});
		return k;
	}

	// the highest of its indices (a strip's restart left out)
	public function top(type:Int, offset:Int, count:Int):Int {
		var key = '$type,$offset,$count', made = tops.get(key);
		if (made != null && made.version == version) return made.top;
		var top = 0;
		for (i in 0...count) {
			var v = index(type, offset, i);
			if (v > top || v < 0) top = v;
			if (top < 0) break;
		}
		tops.set(key, {top: top, version: version});
		return top;
	}

	// (-1: past what an Int counts)
	public inline function index(type:Int, offset:Int, i:Int):Int
		return switch type {
			case 0x1401: bytes.get(offset + i) == 255 ? 0 : bytes.get(offset + i);
			case 0x1403: bytes.getUInt16(offset + i * 2) == 65535 ? 0 : bytes.getUInt16(offset + i * 2);
			case _: bytes.getInt32(offset + i * 4) == -1 ? 0 : bytes.getInt32(offset + i * 4);
		}

	public function dispose() {
		if (id != 0) context.driver.deleteBuffer(id);
		for (f in floats) context.driver.deleteBuffer(f.id);
		floats.clear();
		id = 0;
	}
}

class GlPointer {
	public var enabled = false;
	public var buffer:Null<GlBuffer> = null;
	public var size = 4;
	public var type = 0x1406;
	public var normalized = false;
	public var integer = false;
	public var stride = 0;
	public var offset = 0;
	public var divisor = 0;

	public function new() {}
}

class GlVertexArray extends GlObject {
	public final pointers = [for (_ in 0...16) new GlPointer()];
	public var elements:Null<GlBuffer> = null;

	public function new(context:WebGlContext, iface:String)
		super(context, iface);
}

class GlSamplerObject extends GlObject {
	public final sampler = new GlSampler();

	public function new(context:WebGlContext)
		super(context, "WebGLSampler");
}

// a texture's or renderbuffer's memory
class GlImage extends GlObject {
	public var kind:GlKind = Flat;
	public var target = 0;
	public var internal = 0x1908;
	public var format:Null<GlFormat> = null;
	public var id = 0;
	public var width = 0;
	public var height = 0;
	public var depth = 1;
	public var levels = 0;
	public var samples = 1;
	public var immutable = false;
	// counted up with its memory: framebuffers look again
	public var version = 0;

	public final sampler = new GlSampler();

	public function store(internal:Int, f:GlFormat, w:Int, h:Int, d:Int, levels:Int, samples = 1) {
		dispose();
		this.internal = internal;
		format = f;
		width = w;
		height = h;
		depth = d;
		this.levels = levels;
		this.samples = samples;
		if (w > 0 && h > 0 && d > 0) id = context.driver.createTexture(kind, f, w, h, d, levels, samples);
	}

	public inline function levelWidth(l:Int):Int
		return width >> l > 0 ? width >> l : 1;

	public inline function levelHeight(l:Int):Int
		return height >> l > 0 ? height >> l : 1;

	public inline function levelDepth(l:Int):Int
		return kind == Volume ? (depth >> l > 0 ? depth >> l : 1) : kind == Cube ? 6 : depth;

	public function full():Int {
		var n = 1, m = width | height | (kind == Volume ? depth : 0);
		while (m >> n != 0) n++;
		return n;
	}

	public function at(level = 0, layer = 0):GlAttachment
		return {texture: id, format: format, level: level, layer: layer};

	// room for every level, those there kept
	public function grow() {
		if (id == 0 || levels >= full() || immutable) return;
		var old = id, had = levels;
		levels = full();
		id = context.driver.createTexture(kind, format, width, height, depth, levels, 1);
		for (l in 0...had) for (z in 0...levelDepth(l))
			context.driver.copyTexture({texture: old, format: format, level: l, layer: z}, 0, 0, at(l, z), 0, 0, levelWidth(l), levelHeight(l));
		context.driver.deleteTexture(old);
		version++;
	}

	public function dispose() {
		if (id != 0) context.driver.deleteTexture(id);
		id = 0;
		version++;
	}
}

class GlTexture extends GlImage {
	public function new(context:WebGlContext)
		super(context, "WebGLTexture");
}

class GlRenderbuffer extends GlImage {
	public function new(context:WebGlContext)
		super(context, "WebGLRenderbuffer");
}

@:structInit
class GlAttached {
	public final image:GlImage;
	public final level:Int;
	public final layer:Int;
}

class GlFramebuffer extends GlObject {
	public final colors:Array<Null<GlAttached>> = [for (_ in 0...8) null];
	public var depth:Null<GlAttached> = null;
	public var stencil:Null<GlAttached> = null;
	public var draws = [0];
	public var read = 0;

	var made:Null<GlTarget> = null;
	var key = "";

	public function new(context:WebGlContext)
		super(context, "WebGLFramebuffer");

	public function status():Int {
		var first:Null<GlAttached> = null;
		for (a in colors.concat([depth, stencil])) {
			if (a == null) continue;
			if (a.image.id == 0 || a.level >= a.image.levels || a.layer >= a.image.levelDepth(a.level)) return 0x8CD6;
			if (first == null) first = a;
			else {
				if (a.image.samples != first.image.samples) return 0x8D56;
			}
		}
		for (c in colors) if (c != null && (c.image.format.depth || c.image.format.id == 0x8C3D)) return 0x8CD6;
		if (depth != null && !depth.image.format.depth || stencil != null && !stencil.image.format.stencil) return 0x8CD6;
		return first == null ? 0x8CD7 : 0x8CD5;
	}

	public function drawn():GlTarget {
		var d = depth ?? stencil, k = new StringBuf();
		for (a in colors.concat([d])) k.add(a == null ? "-" : '${a.image.id}.${a.level}.${a.layer},');
		for (i in draws) k.add(i + " ");
		var now = k.toString();
		if (made != null && key == now) return made;
		key = now;
		var w = 1 << 30, h = 1 << 30, samples = 1;
		for (a in colors.concat([d])) if (a != null) {
			w = Std.int(Math.min(w, a.image.levelWidth(a.level)));
			h = Std.int(Math.min(h, a.image.levelHeight(a.level)));
			samples = a.image.samples;
		}
		var to = [for (i in draws) i < 0 || colors[i] == null ? null : colors[i].image.at(colors[i].level, colors[i].layer)];
		while (to.length > 0 && to[to.length - 1] == null) to.pop();
		return made = new GlTarget(to, d == null ? null : d.image.at(d.level, d.layer), w, h, samples);
	}

	public function drop(i:GlImage) {
		for (k in 0...8) if (colors[k] != null && colors[k].image == i) colors[k] = null;
		if (depth != null && depth.image == i) depth = null;
		if (stencil != null && stencil.image == i) stencil = null;
	}
}

class GlQuery extends GlObject {
	public var target = 0;
	public var id = 0;
	public var result = -1;

	public function new(context:WebGlContext)
		super(context, "WebGLQuery");
}

class GlSync extends GlObject {
	public function new(context:WebGlContext)
		super(context, "WebGLSync");
}

class GlTransformFeedback extends GlObject {
	public function new(context:WebGlContext)
		super(context, "WebGLTransformFeedback");
}

// A canvas's WebGL 1 or 2 context: GL's state and objects, drawn by a
// GlDriver. The page shows a texture of its own device's, drawn from the
// drawing buffer when the page is painted.
@:access(helder.js.Builtins)
@:access(helder.js.dom.WebGpu)
@:access(helder.js.dom.Canvases)
@:access(helder.engine.dom.HTMLCanvasElement)
class WebGlContext extends TextureSurface {
	public final canvas:HTMLCanvasElement;
	public final gfx:Device;
	public final shared:Bool;
	public final driver:GlDriver;
	public final version:Int;
	public final object:JsDom;

	public var alpha = true;
	public var hasDepth = true;
	public var hasStencil = false;
	public var antialias = true;
	public var premultiplied = true;
	public var preserve = false;
	public var lost = false;
	public var powerPreference = "default";

	public var error = 0;
	public final state = new GlState();
	public var clearColor = [0.0, 0.0, 0.0, 0.0];
	public var clearDepth = 1.0;
	public var clearStencil = 0;
	// (pixelStorei's and what else is only asked back)
	public final stored = new Map<Int, Int>();
	public final caps = new Map<Int, Bool>();

	public var program:Null<GlProgram> = null;
	public final buffers = new Map<Int, Null<GlBuffer>>();
	public final uniformBuffers:Array<Null<{buffer:GlBuffer, offset:Int, size:Int}>> = [for (_ in 0...24) null];
	public final defaultArray:GlVertexArray;
	public var array:GlVertexArray;
	// the attributes' own values: 16 bytes each, and their type
	public final values:Array<Bytes> = [];
	public final valueTypes = [for (_ in 0...16) 0x1406];
	public var unit = 0;
	// by kind and unit
	public final bound:Array<Array<Null<GlImage>>> = [for (_ in 0...4) [for (_ in 0...32) null]];
	public final samplers:Array<Null<GlSamplerObject>> = [for (_ in 0...32) null];
	public var drawTo:Null<GlFramebuffer> = null;
	public var readFrom:Null<GlFramebuffer> = null;
	public var renderbuffer:Null<GlImage> = null;
	public final queries = new Map<Int, GlQuery>();
	public final extensions = new Map<String, JsObject>();

	// the default framebuffer: what is drawn into, its depth, the one shown
	final color:GlImage;
	final depth:GlImage;
	var defaultTarget:Null<GlTarget> = null;
	var defaultDraw = true;
	var shownTexture:Null<Texture> = null;
	var shownId = 0;
	var dirty = false;
	var stale = true;
	var draws = 0;

	final empty = new Map<String, GlBinding>();
	var clearer:Null<GlProgram> = null;
	var blitter:Null<GlProgram> = null;
	final scratch = new Map<String, GlImage>();
	var scratchIndices = 0;
	var picture:Null<Bitmap> = null;
	// whether the texture shown has every draw
	var fresh = false;
	var destroyed = false;

	static inline var INVALID_ENUM = 0x0500;
	static inline var INVALID_VALUE = 0x0501;
	static inline var INVALID_OPERATION = 0x0502;
	static inline var INVALID_FRAMEBUFFER = 0x0506;

	public function new(canvas:HTMLCanvasElement, gfx:Device, shared:Bool, driver:GlDriver, version:Int, attrs:Dynamic) {
		this.canvas = canvas;
		this.gfx = gfx;
		this.shared = shared;
		this.driver = driver;
		this.version = version;
		object = new JsDom(proto(version == 2 ? "WebGL2RenderingContext" : "WebGLRenderingContext"), this);
		if (isObject(attrs)) {
			function flag(name:String, or:Bool):Bool {
				var v:Dynamic = member(attrs, name);
				return absent(v) ? or : bool(v);
			}
			alpha = flag("alpha", true);
			hasDepth = flag("depth", true);
			hasStencil = flag("stencil", false);
			antialias = flag("antialias", true);
			premultiplied = flag("premultipliedAlpha", true);
			preserve = flag("preserveDrawingBuffer", false);
			var p:Dynamic = member(attrs, "powerPreference");
			if (!absent(p)) powerPreference = str(p);
		}
		opaque = !alpha;
		defaultArray = array = new GlVertexArray(this, version == 2 ? "WebGLVertexArrayObject" : "WebGLVertexArrayObjectOES");
		for (_ in 0...16) {
			var b = Bytes.alloc(16);
			b.setFloat(12, 1);
			values.push(b);
		}
		color = new GlImage(this, "WebGLTexture");
		depth = new GlImage(this, "WebGLTexture");
		state.viewport = [0, 0, bufferWidth(), bufferHeight()];
		state.scissor = state.viewport.copy();
	}

	public function fail(e:Int) {
		#if hxmc.dev
		if (Sys.getEnv("HELDER_GL_DEBUG") != null) trace("GL error " + StringTools.hex(e, 4) + haxe.CallStack.toString(haxe.CallStack.callStack().slice(0, 6)));
		#end
		if (error == 0) error = e;
	}

	public function bufferWidth():Int
		return canvas.width > 0 ? canvas.width : 1;

	public function bufferHeight():Int
		return canvas.height > 0 ? canvas.height : 1;

	// ---- the drawing buffer

	function ready():Bool {
		if (destroyed || lost) return false;
		var w = bufferWidth(), h = bufferHeight();
		if (defaultTarget == null || color.width != w || color.height != h) {
			var samples = antialias ? driver.maxSamples : 1;
			color.store(0x8058, GlFormat.of(alpha ? 0x8058 : 0x8051), w, h, 1, 1, samples);
			if (hasDepth || hasStencil) depth.store(0x8CAD, GlFormat.of(hasStencil ? 0x8CAD : 0x8CAC), w, h, 1, 1, samples);
			defaultTarget = new GlTarget([color.at()], depth.id == 0 ? null : depth.at(), w, h, samples);
			if (shownTexture != null) {
				driver.deleteTexture(shownId);
				driver.flush();
				gfx.destroyTexture(shownTexture);
			}
			shownTexture = gfx.createTexture({width: w, height: h, format: RGBA8, renderTarget: true});
			shownId = driver.importTexture(shownTexture);
			stale = true;
		}
		if (stale) {
			stale = false;
			driver.clear(defaultTarget, [[0, 0, 0, alpha ? 0 : 1]], 1, 0);
		}
		return true;
	}

	// what the next draw goes into (null: nothing, an error said)
	function target():Null<GlTarget> {
		if (drawTo == null) {
			if (!ready()) return null;
			if (defaultDraw) return defaultTarget;
			return new GlTarget([], defaultTarget.depth, defaultTarget.width, defaultTarget.height, defaultTarget.samples);
		}
		if (drawTo.status() != 0x8CD5) {
			fail(INVALID_FRAMEBUFFER);
			return null;
		}
		return drawTo.drawn();
	}

	function touched() {
		if (++draws & 2047 == 0) driver.flush();
		if (drawTo != null) return;
		fresh = false;
		picture = null;
		if (dirty) return;
		dirty = true;
		show(gfx, shownTexture, color.width, color.height);
		canvas.drawn = false;
		canvas.draw();
	}

	// the drawing buffer into the texture shown, the right way up
	function present() {
		if (!fresh && dirty && shownId != 0)
			copy(single(color.at(), color), color.width, color.height, [0, 0, color.width, color.height],
				new GlTarget([{texture: shownId, format: GlFormat.of(0x8058)}], null, color.width, color.height, 1), [0, color.height, color.width, 0], false, !premultiplied);
		fresh = true;
		driver.flush();
	}

	// (the page takes the frame: the next draw starts with an empty buffer)
	override function prepare() {
		if (destroyed) return;
		present();
		if (dirty && !preserve) stale = true;
		dirty = false;
	}

	override function sized(w:Int, h:Int) {
		hide();
		dirty = false;
		defaultTarget = null;
	}

	// (a script's toDataURL or drawImage: the frame goes on)
	override function read():Null<Bitmap> {
		if (destroyed) return null;
		present();
		if (picture == null) picture = super.read();
		return picture;
	}

	public function destroy() {
		if (destroyed) return;
		hide();
		destroyed = true;
		driver.dispose();
		if (!shared) gfx.dispose();
		else if (shownTexture != null) gfx.destroyTexture(shownTexture);
	}

	// ---- what the context draws itself

	function own(vertex:String, fragment:String):GlProgram {
		var p = new GlProgram(this);
		p.vertex = new GlShader(this, 0x8B31);
		p.fragment = new GlShader(this, 0x8B30);
		p.vertex.source = "#version 300 es\n" + vertex;
		p.fragment.source = "#version 300 es\nprecision highp float;\n" + fragment;
		compile(p.vertex, true);
		compile(p.fragment, true);
		linkProgram(p);
		if (!p.linked) throw p.log;
		return p;
	}

	function copier():GlProgram {
		if (blitter == null) blitter = own("uniform vec4 from;\nout vec2 uv;\nvoid main() {\nvec2 p = vec2(gl_VertexID & 1, gl_VertexID >> 1);\n"
			+ "uv = mix(from.xy, from.zw, p);\ngl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);\n}",
			"uniform sampler2D image;\nuniform float multiply;\nin vec2 uv;\nout vec4 color;\nvoid main() {\ncolor = textureLod(image, uv, 0.0);\ncolor.rgb *= mix(1.0, color.a, multiply);\n}");
		return blitter;
	}

	static final nearest = plainSampler(0x2600);
	static final linear = plainSampler(0x2601);

	static function plainSampler(filter:Int):GlSampler {
		var s = new GlSampler();
		for (k => v in [0x2801 => filter, 0x2800 => filter, 0x2802 => 0x812F, 0x2803 => 0x812F]) s.set(k, v);
		return s;
	}

	// a texture's rectangle [x0, y0, x1, y1] drawn into the target's, scaled or turned round
	function copy(from:Int, w:Int, h:Int, src:Array<Int>, to:GlTarget, dst:Array<Int>, smooth:Bool, multiply = false, ?scissor:Array<Int>) {
		var p = copier(), s = new GlState(), b = Bytes.alloc(p.uniforms.length);
		var r = src.copy(), x0 = dst[0], y0 = dst[1], x1 = dst[2], y1 = dst[3];
		if (x1 < x0) {
			r = [r[2], r[1], r[0], r[3]];
			x0 = dst[2];
			x1 = dst[0];
		}
		if (y1 < y0) {
			r = [r[0], r[3], r[2], r[1]];
			y0 = dst[3];
			y1 = dst[1];
		}
		for (u in p.link.uniforms) if (!u.isSampler) {
			if (u.name == "multiply") b.setFloat(u.offset, multiply ? 1 : 0);
			else for (i in 0...4) b.setFloat(u.offset + i * 4, r[i] / (i & 1 == 0 ? w : h));
		}
		s.viewport = [x0, y0, x1 - x0, y1 - y0];
		if (scissor != null) {
			s.scissorTest = true;
			s.scissor = scissor;
		}
		driver.draw({
			program: p.id, target: to, state: s, mode: 5, first: 0, count: 4, instances: 1, attributes: [],
			textures: [{texture: from, kind: Flat, sampler: smooth ? linear : nearest}], uniforms: b, blocks: []
		});
	}

	// a texture of the context's own, kept for the next time
	function spare(name:String, f:GlFormat, w:Int, h:Int):GlImage {
		var i = scratch.get(name);
		if (i == null) scratch.set(name, i = new GlImage(this, "WebGLTexture"));
		if (i.format != f || i.width != w || i.height != h) i.store(f.id, f, w, h, 1, 1);
		return i;
	}

	// an attachment as a plain texture of one sample
	function single(a:GlAttachment, i:GlImage):Int {
		var w = i.levelWidth(a.level), h = i.levelHeight(a.level);
		if (i.samples > 1) {
			var s = spare("resolved", i.format, w, h);
			driver.resolve(a, s.at(), w, h);
			return s.id;
		}
		if (i.kind == Flat && a.level == 0) return i.id;
		var s = spare("plain", i.format, w, h);
		driver.copyTexture(a, 0, 0, s.at(), 0, 0, w, h);
		return s.id;
	}

	// ---- shaders and programs

	public function compile(s:GlShader, ours = false) {
		var vertex = s.type == 0x8B31, offered = [for (gl => glsl in GLSL) if (extensions.exists(gl) && (version == 1 || gl == "WEBGL_multi_draw")) glsl];
		s.parsed = GlslEs.parse(ranged(vertex && extensions.exists("WEBGL_multi_draw") ? numbered(s.source) : s.source), vertex ? Vertex : Fragment, offered);
		if (version == 1 && s.parsed.es3 && !ours) s.parsed = GlslEs.parse("#version 300 is WebGL 2's", Vertex, []);
	}

	// the extensions with a part in shaders
	static final GLSL = [
		"OES_standard_derivatives" => "GL_OES_standard_derivatives", "EXT_shader_texture_lod" => "GL_EXT_shader_texture_lod", "EXT_frag_depth" => "GL_EXT_frag_depth",
		"WEBGL_draw_buffers" => "GL_EXT_draw_buffers", "WEBGL_multi_draw" => "GL_ANGLE_multi_draw"
	];

	// gl_DrawID (GL_ANGLE_multi_draw) as a uniform, set at each draw
	static function numbered(source:String):String {
		if (source.indexOf("gl_DrawID") < 0) return source;
		return declared(source.split("gl_DrawID").join(DRAW_ID), 'uniform highp int $DRAW_ID;');
	}

	// gl_DepthRange the same way
	static function ranged(source:String):String
		return source.indexOf("gl_DepthRange") < 0 ? source : declared(source.split("gl_DepthRange").join(DEPTH_RANGE),
			'struct gl_DepthRangeParameters { highp float near; highp float far; highp float diff; }; uniform gl_DepthRangeParameters $DEPTH_RANGE;'
				.split("gl_DepthRange").join(DEPTH_RANGE));

	// (after #version; the drivers leave #extension out or write it first)
	static function declared(source:String, text:String):String {
		var lines = source.split("\n"), at = 0;
		for (i in 0...lines.length) if (StringTools.startsWith(StringTools.ltrim(lines[i]), "#version")) at = i + 1;
		lines.insert(at, text);
		return lines.join("\n");
	}

	static inline var DRAW_ID = "helder_DrawID";
	static inline var DEPTH_RANGE = "helder_DepthRange";

	public function linkProgram(p:GlProgram) {
		p.linked = false;
		if (p.id != 0) driver.deleteProgram(p.id);
		p.id = 0;
		if (p.vertex == null || p.fragment == null) {
			p.log = "ERROR: a vertex and a fragment shader are needed";
			return;
		}
		if (p.vertex.parsed == null || p.fragment.parsed == null) {
			p.log = "ERROR: a shader is not compiled";
			return;
		}
		var l = GlslEs.link(p.vertex.parsed, p.fragment.parsed, p.locations);
		p.log = l.infoLog;
		if (!l.ok) return;
		try
			p.id = driver.createProgram({link: l, vertex: p.vertex.parsed, fragment: p.fragment.parsed})
		catch (e:haxe.Exception) {
			p.log = "ERROR: " + e.message;
			return;
		}
		p.link = l;
		p.linked = true;
		p.uniforms = l.layout.uboSize > 0 ? Bytes.alloc(l.layout.uboSize) : null;
		p.units = [];
		p.kinds = [];
		p.shadows = [];
		for (s in l.samplers) for (_ in 0...s.size) {
			p.units.push(0);
			p.kinds.push(GlKind.of(s.type));
			p.shadows.push(StringTools.endsWith(s.type, "Shadow"));
		}
		p.bindings = [for (_ in l.layout.blocks) 0];
		p.drawId = Lambda.find(l.uniforms, u -> u.name == DRAW_ID)?.offset ?? -1;
		p.depthRange = Lambda.find(l.uniforms, u -> u.name == DEPTH_RANGE + ".near")?.offset ?? -1;
	}

	// ---- uniforms

	function location(v:Dynamic):Null<GlUniformLocation> {
		var l = of(v, GlUniformLocation, "WebGLUniformLocation", true);
		if (l == null) return null;
		if (l.program != program || l.link != program.link) {
			fail(INVALID_OPERATION);
			return null;
		}
		return l;
	}

	// n components from v's at from (kind: 0 floats, 1 ints, 2 uints)
	public function setUniform(at:Dynamic, n:Int, kind:Int, v:Array<Dynamic>, from:Int) {
		var l = location(at);
		if (l == null) return;
		for (i in 0...n) number[i] = num(v[from + i]);
		put(l, l.index, n, kind);
	}

	final number = [0.0, 0.0, 0.0, 0.0];

	function put(l:GlUniformLocation, index:Int, n:Int, kind:Int):Bool {
		var u = l.info, scalar = GlslEs.scalarOf(u.type);
		if (u.isSampler) {
			if (n != 1 || kind != 1) {
				fail(INVALID_OPERATION);
				return false;
			}
			var k = Std.int(number[0]);
			if (k < 0 || k >= 32) fail(INVALID_VALUE);
			else l.program.units[u.slot + index] = k;
			return true;
		}
		if (GlslEs.rowsOf(u.type) != n || GlslEs.isMatrix(u.type) || scalar != "bool" && scalar != (kind == 0 ? "float" : kind == 1 ? "int" : "uint")) {
			fail(INVALID_OPERATION);
			return false;
		}
		var b = l.program.uniforms, o = u.offset + index * u.stride;
		for (i in 0...n) {
			var v = number[i];
			if (scalar == "float") b.setFloat(o + i * 4, v);
			else if (scalar == "bool") b.setInt32(o + i * 4, v != 0 ? 1 : 0);
			else b.setInt32(o + i * 4, toInt32(v));
		}
		return true;
	}

	static function floats(v:Dynamic):Null<JsTypedArray>
		return Std.isOfType(v, JsTypedArray) && (v : JsTypedArray).kind == TypedArrays.FLOAT32 && !(v : JsTypedArray).outside() ? v : null;

	// v's numbers, from and count elements of them (WebGL 2's srcOffset and srcLength)
	function numbers(v:Dynamic, a:Array<Dynamic>, k:Int):Array<Float> {
		var all:Array<Float> = if (Std.isOfType(v, JsTypedArray)) {
			var t:JsTypedArray = v, b = t.buffer.data;
			switch t.kind {
				case TypedArrays.FLOAT32: [for (i in 0...t.length()) b.getFloat(t.offset + i * 4)];
				case TypedArrays.INT32: [for (i in 0...t.length()) (b.getInt32(t.offset + i * 4) : Float)];
				case _: [for (i in 0...t.length()) num(get(t, Std.string(i)))];
			}
		} else [for (x in sequence(v)) num(x)];
		var from = a.length > k && !absent(a[k]) ? ulong(a[k]) : 0, count = a.length > k + 1 ? ulong(a[k + 1]) : 0;
		return from == 0 && count == 0 ? all : all.slice(from, count == 0 ? all.length : from + count);
	}

	public function setUniforms(a:Array<Dynamic>, n:Int, kind:Int) {
		var l = location(a[0]);
		if (l == null) return;
		var u = l.info, t = a.length == 2 && kind == 0 ? floats(a[1]) : null;
		if (t != null && GlslEs.scalarOf(u.type) == "float" && GlslEs.rowsOf(u.type) == n && !GlslEs.isMatrix(u.type)) {
			var count = t.length();
			if (count == 0 || count % n != 0) return fail(INVALID_VALUE);
			if (count > n && !u.isArray) return fail(INVALID_OPERATION);
			for (i in 0...Std.int(Math.min(count / n, u.size - l.index)))
				l.program.uniforms.blit(u.offset + (l.index + i) * u.stride, t.buffer.data, t.offset + i * n * 4, n * 4);
			return;
		}
		var v = numbers(a[1], a, 2);
		if (v.length == 0 || v.length % n != 0) return fail(INVALID_VALUE);
		if (v.length > n && !u.isArray) return fail(INVALID_OPERATION);
		for (i in 0...Std.int(Math.min(v.length / n, u.size - l.index))) {
			for (c in 0...n) number[c] = v[i * n + c];
			if (!put(l, l.index + i, n, kind)) return;
		}
	}

	public function setMatrices(a:Array<Dynamic>, type:String) {
		var l = location(a[0]);
		if (l == null) return;
		var u = l.info, cols = GlslEs.slotsOf(type), rows = GlslEs.rowsOf(type), turn = bool(a[1]);
		if (u.type != type) return fail(INVALID_OPERATION);
		if (turn && version == 1) return fail(INVALID_VALUE);
		var t = a.length == 3 && !turn ? floats(a[2]) : null, v = t == null ? numbers(a[2], a, 3) : null;
		var count = t == null ? v.length : t.length(), n = cols * rows, b = l.program.uniforms;
		if (count == 0 || count % n != 0) return fail(INVALID_VALUE);
		if (count > n && !u.isArray) return fail(INVALID_OPERATION);
		for (i in 0...Std.int(Math.min(count / n, u.size - l.index))) {
			var o = u.offset + (l.index + i) * u.stride;
			if (t != null) for (c in 0...cols) b.blit(o + c * 16, t.buffer.data, t.offset + (i * n + c * rows) * 4, rows * 4);
			else for (c in 0...cols) for (r in 0...rows) b.setFloat(o + c * 16 + r * 4, v[i * n + (turn ? r * cols + c : c * rows + r)]);
		}
	}

	public function getUniform(p:GlProgram, l:GlUniformLocation):Dynamic {
		var u = l.info;
		if (u.isSampler) return int(p.units[u.slot + l.index]);
		var b = p.uniforms, o = u.offset + l.index * u.stride, rows = GlslEs.rowsOf(u.type), cols = GlslEs.slotsOf(u.type);
		var scalar = GlslEs.scalarOf(u.type);
		if (scalar == "bool") {
			var all:Array<Dynamic> = [for (i in 0...rows) b.getInt32(o + i * 4) != 0];
			return rows == 1 ? all[0] : helder.js.Lib.array(all);
		}
		if (rows == 1) return scalar == "float" ? (b.getFloat(o) : Dynamic) : scalar == "int" ? int(b.getInt32(o)) : toUint32(int(b.getInt32(o)));
		var out = Bytes.alloc(rows * cols * 4);
		for (c in 0...cols) out.blit(c * rows * 4, b, o + c * 16, rows * 4);
		return TypedArrays.ofBytes(out, scalar == "float" ? TypedArrays.FLOAT32 : scalar == "int" ? TypedArrays.INT32 : TypedArrays.UINT32);
	}

	// ---- buffers

	public function bufferAt(target:Int):Null<GlBuffer>
		return target == 0x8893 ? array.elements : buffers.get(target);

	public function bufferData(a:Array<Dynamic>) {
		var b = bufferAt(ulong(a[0]));
		if (b == null) return fail(INVALID_OPERATION);
		var v:Dynamic = a[1];
		b.usage = ulong(a[2]);
		if (!isObject(v)) {
			var n = num(v);
			if (n < 0) return fail(INVALID_VALUE);
			b.data(Bytes.alloc(Std.int(n)), Std.int(n));
			return;
		}
		var s = part(v, a, 3);
		if (s != null) b.data(s.bytes.sub(s.offset, s.length), s.length);
	}

	// a view's bytes, from a[k] elements on, a[k + 1] of them (0: the rest)
	function part(v:Dynamic, a:Array<Dynamic>, k:Int):Null<{bytes:Bytes, offset:Int, length:Int}> {
		var s = WebGpu.extractBytes(v);
		var from = a.length > k ? ulong(a[k]) * s.elemSize : 0, n = a.length > k + 1 ? ulong(a[k + 1]) * s.elemSize : 0;
		if (from > s.length || from + n > s.length) {
			fail(INVALID_VALUE);
			return null;
		}
		return {bytes: s.bytes, offset: s.offset + from, length: n == 0 ? s.length - from : n};
	}

	public function bufferSubData(a:Array<Dynamic>) {
		var b = bufferAt(ulong(a[0])), at = Std.int(num(a[1]));
		if (b == null) return fail(INVALID_OPERATION);
		var s = part(a[2], a, 3);
		if (s == null) return;
		if (at < 0 || at + s.length > b.size) return fail(INVALID_VALUE);
		b.bytes.blit(at, s.bytes, s.offset, s.length);
		b.changed(at, at + s.length);
	}

	// ---- textures

	public function kindOf(target:Int):Int
		return switch target {
			case 0x0DE1: Flat;
			case 0x8513: Cube;
			case 0x8C1A if (version == 2): Layers;
			case 0x806F if (version == 2): Volume;
			case _: target >= 0x8515 && target <= 0x851A ? Cube : -1;
		}

	public function textureAt(target:Int):Null<GlImage> {
		var k = kindOf(target);
		if (k < 0) {
			fail(INVALID_ENUM);
			return null;
		}
		var t = bound[k][unit];
		if (t == null) fail(INVALID_OPERATION);
		return t;
	}

	inline function pixelStore(name:Int, or = 0):Int
		return stored.exists(name) ? stored.get(name) : or;

	// A texture call's pixels, in a texture's format: a view's, or an image's
	// (w and h its own when they are not given)
	function pixels(a:Array<Dynamic>, k:Int, f:GlFormat, w:Int, h:Int, d:Int, format:Int, type:Int):Null<{w:Int, h:Int, data:Bytes}> {
		var v:Dynamic = a[k];
		if (v == null || absent(v)) return null;
		var flip = pixelStore(0x9240) != 0, multiply = pixelStore(0x9241) != 0;
		var align = pixelStore(0x0CF5, 4), long = pixelStore(0x0CF2), tall = pixelStore(0x806E);
		var texel = GlFormat.texelBytes(format, type), row = ((long > 0 ? long : w) * texel + align - 1) & ~(align - 1);
		var skip = pixelStore(0x0CF4) * texel + pixelStore(0x0CF3) * row, image = row * (tall > 0 ? tall : h);
		skip += pixelStore(0x806D) * image;
		var view = isView(v);
		if (view || !isObject(v)) {
			var bytes:Bytes, from:Int, end:Int;
			if (view) {
				var s = part(v, a, k + 1);
				if (s == null) return null;
				bytes = s.bytes;
				from = s.offset;
				end = from + s.length;
			} else {
				var b = buffers.get(0x88EC);
				if (b == null) {
					fail(INVALID_OPERATION);
					return null;
				}
				bytes = b.bytes;
				from = Std.int(num(v));
				end = b.size;
			}
			if (w > 0 && h > 0 && d > 0 && from + skip + (d - 1) * image + (h - 1) * row + w * texel > end) {
				fail(INVALID_OPERATION);
				return null;
			}
			return {w: w, h: h, data: f.unpack(bytes, from + skip, row, image, w, h, d, format, type, flip && d == 1, multiply)};
		}
		var s = source(v, multiply);
		if (s == null) return null;
		if (w < 0) {
			w = s.w;
			h = s.h;
		}
		// (a part of the image: the rows and pixels skipped)
		var x = pixelStore(0x0CF4), y = pixelStore(0x0CF3);
		if (x + w > s.w || (y + h * d) > s.h) {
			fail(INVALID_OPERATION);
			return null;
		}
		return {w: w, h: h, data: f.unpack(s.data, (y * s.w + x) * 4, s.w * 4, s.w * 4 * h, w, h, d, 0x1908, 0x1401, flip && !s.bitmap, false)};
	}

	static function isView(v:Dynamic):Bool
		return Std.isOfType(v, JsTypedArray) || Std.isOfType(v, helder.js.Buffers.JsDataView);

	// an image's RGBA8, its colours multiplied by alpha or not
	function source(v:Dynamic, multiply:Bool):Null<{w:Int, h:Int, data:Bytes, bitmap:Bool}> {
		if (!Std.isOfType(v, JsDom)) return error_("The provided value is not an image");
		var t:Dynamic = (v : JsDom).target;
		if (Std.isOfType(t, ImageData)) {
			var d:ImageData = t;
			return {w: d.width, h: d.height, data: multiply ? Bitmap.fromStraight(d.width, d.height, d.bytes).pixels : d.bytes, bitmap: false};
		}
		var b = Canvases.decodeBitmap(v);
		if (b == null) {
			fail(INVALID_VALUE);
			return null;
		}
		return {w: b.width, h: b.height, data: multiply ? b.pixels : b.straight(), bitmap: Canvases.isImageBitmap(v)};
	}

	static function error_(s:String):Dynamic
		return helder.js.Lib.error("TypeError", s);

	public function texImage2D(a:Array<Dynamic>) {
		var target = ulong(a[0]), level = long(a[1]), internal = ulong(a[2]), t = textureAt(target);
		if (t == null) return;
		var sized = a.length >= 9;
		var w = sized ? long(a[3]) : -1, h = sized ? long(a[4]) : -1, format = ulong(a[sized ? 6 : 3]), type = ulong(a[sized ? 7 : 4]);
		define(t, internal, level, target >= 0x8515 && target <= 0x851A ? target - 0x8515 : 0, w, h, 1, format, type, a, sized ? 8 : 5);
	}

	public function texImage3D(a:Array<Dynamic>) {
		var t = textureAt(ulong(a[0]));
		if (t != null) define(t, ulong(a[2]), long(a[1]), 0, long(a[3]), long(a[4]), long(a[5]), ulong(a[7]), ulong(a[8]), a, 9);
	}

	function define(t:GlImage, internal:Int, level:Int, layer:Int, w:Int, h:Int, d:Int, format:Int, type:Int, a:Array<Dynamic>, k:Int) {
		var f = GlFormat.of(internal, type);
		if (f == null) return fail(INVALID_ENUM);
		if (t.immutable) return fail(INVALID_OPERATION);
		if (level < 0 || a.length > 6 && (w < 0 || h < 0)) return fail(INVALID_VALUE);
		var before = error, p = pixels(a, k, f, w, h, d, format, type);
		if (p == null && (error != before || w < 0)) return;
		if (p != null) {
			w = p.w;
			h = p.h;
		}
		if (w > gfx.maxTextureSize || h > gfx.maxTextureSize) return fail(INVALID_VALUE);
		if (t.kind == Cube && w != h) return fail(INVALID_VALUE);
		var depth = t.kind == Cube ? 1 : d;
		if (level == 0) {
			if (t.id == 0 || t.format != f || t.width != w || t.height != h || t.depth != depth) {
				t.store(internal, f, w, h, depth, 1);
				if (t.id != 0 && (p == null || t.kind == Cube)) zero(t);
			} else if (p == null)
				zero(t);
			t.internal = internal;
		} else {
			// (levels before the first: their size from this one)
			if (t.id == 0) {
				t.store(internal, f, w << level, h << level, t.kind == Volume ? depth << level : depth, 1);
				if (t.id != 0) zero(t);
			}
			t.grow();
			if (t.id == 0 || level >= t.levels || t.levelWidth(level) != w || t.levelHeight(level) != h) return;
		}
		if (p != null && t.id != 0 && w > 0 && h > 0) driver.writeTexture(t.id, level, 0, 0, layer, w, h, d, p.data);
	}

	// (new memory holds anything)
	function zero(t:GlImage) {
		if (t.format.id == 0x8C3D) return;
		for (l in 0...t.levels) for (z in 0...t.levelDepth(l)) {
			var a = t.at(l, z), w = t.levelWidth(l), h = t.levelHeight(l);
			if (t.format.depth) driver.clear(new GlTarget([], a, w, h, t.samples), null, 1, 0);
			else driver.clear(new GlTarget([a], null, w, h, t.samples), [[0, 0, 0, 0]], null, null);
		}
	}

	public function texStorage(a:Array<Dynamic>, volume:Bool) {
		var t = textureAt(ulong(a[0])), levels = long(a[1]), internal = ulong(a[2]), f = GlFormat.of(internal);
		if (t == null) return;
		var w = long(a[3]), h = long(a[4]), d = volume ? long(a[5]) : 1;
		if (f == null) return fail(INVALID_ENUM);
		if (t.immutable) return fail(INVALID_OPERATION);
		if (levels < 1 || w < 1 || h < 1 || d < 1 || w > gfx.maxTextureSize || h > gfx.maxTextureSize) return fail(INVALID_VALUE);
		t.store(internal, f, w, h, d, levels);
		if (levels > t.full()) {
			t.dispose();
			return fail(INVALID_OPERATION);
		}
		t.immutable = true;
		zero(t);
	}

	public function texSubImage(a:Array<Dynamic>, volume:Bool) {
		var target = ulong(a[0]), level = long(a[1]), t = textureAt(target);
		if (t == null) return;
		if (t.id == 0 || level < 0 || level >= t.levels) return fail(INVALID_OPERATION);
		var x = long(a[2]), y = long(a[3]), z = volume ? long(a[4]) : target >= 0x8515 && target <= 0x851A ? target - 0x8515 : 0;
		var k = volume ? 5 : 4, sized = volume || a.length >= 9;
		var w = sized ? long(a[k]) : -1, h = sized ? long(a[k + 1]) : -1, d = volume ? long(a[k + 2]) : 1;
		if (sized) k += volume ? 3 : 2;
		var p = pixels(a, k + 2, t.format, w, h, d, ulong(a[k]), ulong(a[k + 1]));
		if (p == null || p.w == 0 || p.h == 0 || d == 0) return;
		if (x < 0 || y < 0 || z < 0 || x + p.w > t.levelWidth(level) || y + p.h > t.levelHeight(level) || z + d > t.levelDepth(level)) return fail(INVALID_VALUE);
		driver.writeTexture(t.id, level, x, y, z, p.w, p.h, d, p.data);
	}

	public function generateMipmap(target:Int) {
		var t = textureAt(target);
		if (t == null) return;
		if (t.id == 0 || t.format.integer || t.format.depth) return fail(INVALID_OPERATION);
		t.grow();
		if (t.levels > 1) driver.generateMips(t.id);
	}

	// the framebuffer's colour read, and its image (null: an error said)
	function readable():Null<GlAttached> {
		if (readFrom == null) {
			if (!ready()) return null;
			return {image: color, level: 0, layer: 0};
		}
		if (readFrom.status() != 0x8CD5) {
			fail(INVALID_FRAMEBUFFER);
			return null;
		}
		var a = readFrom.read < 0 ? null : readFrom.colors[readFrom.read];
		if (a == null) fail(INVALID_OPERATION);
		return a;
	}

	public function copyTexImage2D(target:Int, level:Int, internal:Int, x:Int, y:Int, w:Int, h:Int) {
		var t = textureAt(target), from = readable();
		if (t == null || from == null) return;
		if (t.immutable) return fail(INVALID_OPERATION);
		var f = GlFormat.of(internal);
		if (f == null) return fail(INVALID_ENUM);
		if (level == 0) {
			t.store(internal, f, w, h, 1, 1);
			if (t.id != 0) zero(t);
		} else
			t.grow();
		copyTexSubImage(target, level, 0, 0, 0, x, y, w, h);
	}

	public function copyTexSubImage(target:Int, level:Int, toX:Int, toY:Int, z:Int, x:Int, y:Int, w:Int, h:Int) {
		var t = textureAt(target), from = readable();
		if (t == null || from == null) return;
		if (t.id == 0 || level >= t.levels) return fail(INVALID_OPERATION);
		if (target >= 0x8515 && target <= 0x851A) z = target - 0x8515;
		if (toX < 0 || toY < 0 || toX + w > t.levelWidth(level) || toY + h > t.levelHeight(level)) return fail(INVALID_VALUE);
		blit(from, [x, y, x + w, y + h], new GlTarget([t.at(level, z)], null, t.levelWidth(level), t.levelHeight(level), 1), [toX, toY, toX + w, toY + h], false);
	}

	// a rectangle of a colour attachment into a target's first colour: copied when it can be, drawn otherwise
	function blit(from:GlAttached, src:Array<Int>, to:GlTarget, dst:Array<Int>, smooth:Bool, ?scissor:Array<Int>) {
		var i = from.image, a = i.at(from.level, from.layer), w = i.levelWidth(from.level), h = i.levelHeight(from.level), c = to.colors[0];
		var whole = src[0] == 0 && src[1] == 0 && src[2] == w && src[3] == h && dst[0] == 0 && dst[1] == 0 && dst[2] == w && dst[3] == h && to.width == w && to.height == h;
		var same = c.format == i.format && to.samples == 1 && scissor == null;
		if (i.samples > 1 && same && whole) return driver.resolve(a, c, w, h);
		var x0 = src[0], y0 = src[1], x1 = src[2], y1 = src[3], shift = dst[0] - x0, up = dst[1] - y0;
		if (i.samples == 1 && same && dst[2] - x1 == shift && dst[3] - y1 == up && x1 > x0 && y1 > y0) {
			x0 = Std.int(Math.max(Math.max(x0, 0), -shift));
			y0 = Std.int(Math.max(Math.max(y0, 0), -up));
			x1 = Std.int(Math.min(Math.min(x1, w), to.width - shift));
			y1 = Std.int(Math.min(Math.min(y1, h), to.height - up));
			if (x1 > x0 && y1 > y0) driver.copyTexture(a, x0, y0, c, x0 + shift, y0 + up, x1 - x0, y1 - y0);
			return;
		}
		if (i.format.integer || c.format.integer) return fail(INVALID_OPERATION);
		copy(single(a, i), w, h, src, to, dst, smooth, false, scissor);
	}

	public function blitFramebuffer(src:Array<Int>, dst:Array<Int>, mask:Int, filter:Int) {
		var to = target();
		if (to == null) return;
		var cut = state.scissorTest ? state.scissor : null;
		if (mask & 0x4000 != 0) {
			var from = readable();
			if (from == null) return;
			for (c in to.colors) if (c != null) blit(from, src, new GlTarget([c], null, to.width, to.height, to.samples), dst, filter == 0x2601, cut);
		}
		if (mask & 0x0500 != 0 && to.depth != null) {
			var d:Null<GlAttached> = readFrom == null ? (ready() && depth.id != 0 ? {image: depth, level: 0, layer: 0} : null) : readFrom.depth ?? readFrom.stencil;
			if (d != null) {
				var a = d.image.at(d.level, d.layer), w = d.image.levelWidth(d.level), h = d.image.levelHeight(d.level);
				if (a.format != to.depth.format) fail(INVALID_OPERATION);
				else if (d.image.samples == to.samples && src[0] == dst[0] && src[1] == dst[1] && src[2] == dst[2] && src[3] == dst[3]) {
					var x1 = Std.int(Math.min(src[2], Math.min(w, to.width))), y1 = Std.int(Math.min(src[3], Math.min(h, to.height)));
					// (a depth texture is copied whole)
					if (src[0] == 0 && src[1] == 0 && x1 == w && y1 == h) driver.copyTexture(a, 0, 0, to.depth, 0, 0, w, h);
				} else if (d.image.samples > 1 && to.samples == 1 && w == to.width && h == to.height)
					driver.resolve(a, to.depth, w, h);
				else
					fail(INVALID_OPERATION);
			}
		}
		touched();
	}

	// ---- framebuffers

	public function framebufferAt(target:Int):Null<GlFramebuffer>
		return target == 0x8CA8 ? readFrom : drawTo;

	public function attach(target:Int, point:Int, image:Null<GlImage>, level:Int, layer:Int) {
		var f = framebufferAt(target);
		if (f == null) return fail(INVALID_OPERATION);
		if (image != null && level > 0) image.grow();
		var a:Null<GlAttached> = image == null ? null : {image: image, level: level, layer: layer};
		switch point {
			case 0x8D00: f.depth = a;
			case 0x8D20: f.stencil = a;
			case 0x821A: f.depth = f.stencil = a;
			case _:
				if (point < 0x8CE0 || point > 0x8CE7) return fail(INVALID_ENUM);
				f.colors[point - 0x8CE0] = a;
		}
	}

	public function renderbufferStorage(samples:Int, internal:Int, w:Int, h:Int) {
		var r = renderbuffer, f = GlFormat.of(internal);
		if (r == null) return fail(INVALID_OPERATION);
		if (f == null) return fail(INVALID_ENUM);
		if (w < 0 || h < 0 || w > gfx.maxTextureSize || h > gfx.maxTextureSize) return fail(INVALID_VALUE);
		if (samples > driver.maxSamples) return fail(INVALID_OPERATION);
		r.store(internal, f, w, h, 1, 1, samples > 0 ? driver.maxSamples : 1);
		if (r.id != 0) zero(r);
	}

	public function deleteImage(i:GlImage) {
		if (i.deleted) return;
		i.deleted = true;
		for (k in bound) for (u in 0...32) if (k[u] == i) k[u] = null;
		if (renderbuffer == i) renderbuffer = null;
		if (drawTo != null) drawTo.drop(i);
		if (readFrom != null) readFrom.drop(i);
		i.dispose();
	}

	public function drawBuffers(list:Array<Int>) {
		if (drawTo == null) {
			defaultDraw = list[0] == 0x0405;
			return;
		}
		for (i in 0...list.length) if (list[i] != 0 && list[i] != 0x8CE0 + i) return fail(INVALID_OPERATION);
		drawTo.draws = [for (i in 0...list.length) list[i] == 0 ? -1 : i];
	}

	// ---- clears

	public function clear(mask:Int) {
		if (mask & ~0x4500 != 0) return fail(INVALID_VALUE);
		var t = target();
		if (t == null) return;
		clearing(t, mask & 0x4000 == 0 ? null : [for (_ in t.colors) clearColor], mask & 0x0100 == 0 ? null : clearDepth, mask & 0x0400 == 0 ? null : clearStencil);
	}

	public function clearBuffer(buffer:Int, index:Int, v:Array<Float>) {
		var t = target();
		if (t == null) return;
		switch buffer {
			case 0x1800: clearing(t, [for (i in 0...t.colors.length) i == index ? v : null], null, null);
			case 0x1801: clearing(t, null, v[0], null);
			case 0x1802: clearing(t, null, null, Std.int(v[0]));
			case 0x84F9: clearing(t, null, v[0], Std.int(v[1]));
			case _: fail(INVALID_ENUM);
		}
	}

	function clearing(t:GlTarget, colors:Null<Array<Null<Array<Float>>>>, depth:Null<Float>, stencil:Null<Int>) {
		if (state.discard) return;
		if (t.depth == null || !state.depthMask) depth = null;
		if (t.depth == null || !t.depth.format.stencil || state.front.write & 255 == 0) stencil = null;
		if (t.colors.length == 0 || state.colorMask == 0) colors = null;
		if (colors == null && depth == null && stencil == null) return;
		var c = state.scissor;
		var part = state.scissorTest && (c[0] > 0 || c[1] > 0 || c[0] + c[2] < t.width || c[1] + c[3] < t.height);
		if (!part && (colors == null || state.colorMask == 15) && (stencil == null || state.front.write & 255 == 255)) {
			driver.clear(t, colors, depth, stencil);
			return touched();
		}
		// a part of it, or some of its bits: drawn
		if (clearer == null) clearer = own("uniform vec4 color;\nuniform float depth;\nvoid main() {\n"
			+ "gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);\n}",
			"uniform vec4 color;\nlayout(location = 0) out vec4 c[4];\nvoid main() {\nc[0] = color;\nc[1] = color;\nc[2] = color;\nc[3] = color;\n}");
		var s = new GlState(), b = Bytes.alloc(clearer.uniforms.length), values = colors == null ? null : Lambda.find(colors, v -> v != null);
		for (u in clearer.link.uniforms) {
			if (u.name == "depth") b.setFloat(u.offset, depth ?? 0);
			else if (values != null) for (i in 0...4) b.setFloat(u.offset + i * 4, values[i]);
		}
		s.viewport = [0, 0, t.width, t.height];
		s.scissorTest = state.scissorTest;
		s.scissor = c;
		s.colorMask = values == null ? 0 : state.colorMask;
		s.depthTest = depth != null;
		s.depthFunc = 0x0207;
		if (stencil != null) {
			s.stencilTest = true;
			for (f in [s.front, s.back]) {
				f.ref = stencil;
				f.write = state.front.write;
				f.fail = f.depthFail = f.pass = 0x1E01;
			}
		}
		driver.draw({program: clearer.id, target: t, state: s, mode: 5, first: 0, count: 4, instances: 1, attributes: [], textures: [], uniforms: b, blocks: []});
		touched();
	}

	// ---- draws

	public function drawArrays(mode:Int, first:Int, count:Int, instances:Int, drawId = 0) {
		if (program != null && program.drawId >= 0) program.uniforms.setInt32(program.drawId, drawId);
		if (mode < 0 || mode > 6) return fail(INVALID_ENUM);
		if (first < 0 || count < 0 || instances < 0) return fail(INVALID_VALUE);
		if (count == 0 || instances == 0) return;
		if (mode == 2 || mode == 6) return turned(mode, [for (i in 0...count) first + i], first + count - 1, instances);
		submit(mode, first, count, instances, first + count - 1, 0, false, 0);
	}

	public function drawElements(mode:Int, count:Int, type:Int, offset:Int, instances:Int, drawId = 0) {
		if (program != null && program.drawId >= 0) program.uniforms.setInt32(program.drawId, drawId);
		if (mode < 0 || mode > 6 || type != 0x1401 && type != 0x1403 && type != 0x1405) return fail(INVALID_ENUM);
		if (count < 0 || offset < 0 || instances < 0) return fail(INVALID_VALUE);
		var b = array.elements, n = GlFormat.typeBytes(type);
		if (b == null || offset % n != 0) return fail(INVALID_OPERATION);
		if (count == 0 || instances == 0) return;
		if (offset + count * n > b.size) return fail(INVALID_OPERATION);
		var top = b.top(type, offset, count);
		if (mode == 2 || mode == 6 || type == 0x1401) return turned(mode, [for (i in 0...count) b.index(type, offset, i)], top, instances);
		submit(mode, 0, count, instances, top, b.native(), type == 0x1405, offset);
	}

	// (a loop closed, a fan's triangles, bytes widened: indices of our own)
	function turned(mode:Int, v:Array<Int>, top:Int, instances:Int) {
		if (mode == 2) {
			v.push(v[0]);
			mode = 3;
		} else if (mode == 6) {
			var t = [];
			for (i in 2...v.length) {
				t.push(v[0]);
				t.push(v[i - 1]);
				t.push(v[i]);
			}
			v = t;
			mode = 4;
		}
		if (v.length == 0) return;
		var b = Bytes.alloc(v.length * 4);
		for (i in 0...v.length) b.setInt32(i * 4, v[i]);
		if (scratchIndices == 0) scratchIndices = driver.createBuffer();
		driver.setBuffer(scratchIndices, b, b.length, 0, b.length);
		submit(mode, 0, v.length, instances, top, scratchIndices, true, 0);
	}

	function submit(mode:Int, first:Int, count:Int, instances:Int, top:Int, index:Int, wide:Bool, offset:Int) {
		var p = program;
		if (p == null || !p.linked) return fail(INVALID_OPERATION);
		var t = target();
		if (t == null) return;
		if (state.cull && state.cullMode == 0x0408 && mode > 3) return;
		if (p.depthRange >= 0) for (i => v in [state.near, state.far, state.far - state.near]) p.uniforms.setFloat(p.depthRange + i * 4, v);
		var attributes:Array<GlAttribute> = [];
		for (a in p.link.layout.attribs) for (c in 0...GlslEs.slotsOf(a.type)) {
			var at = a.location + c, v = array.pointers[at];
			if (!v.enabled) {
				attributes.push({location: at, type: valueTypes[at], integer: valueTypes[at] != 0x1406, value: values[at].sub(0, 16)});
				continue;
			}
			if (v.buffer == null) return fail(INVALID_OPERATION);
			var packed = v.type == 0x8D9F || v.type == 0x8368, n = packed ? 4 : v.size * GlFormat.typeBytes(v.type), stride = v.stride > 0 ? v.stride : n;
			var last = v.divisor > 0 ? Std.int((instances - 1) / v.divisor) : top;
			if (last < 0 || v.offset + (last : Float) * stride + n > v.buffer.size) return fail(INVALID_OPERATION);
			var float = v.type == 0x1406 || v.type == 0x140B;
			if (driver.anyAttribute || (float || v.integer || v.normalized) && stride & 3 == 0 && v.offset & 3 == 0)
				attributes.push({
					location: at, buffer: v.buffer.native(), size: v.size, type: v.type, normalized: v.normalized && !float, integer: v.integer,
					stride: stride, offset: v.offset, divisor: v.divisor
				});
			else if (packed)
				return fail(INVALID_OPERATION);
			else
				attributes.push({
					location: at, buffer: v.buffer.converted(v, n), size: v.size, type: !v.integer ? 0x1406 : v.type & 1 == 0 ? 0x1404 : 0x1405, integer: v.integer,
					stride: v.size * 4, divisor: v.divisor
				});
		}
		var blocks:Array<Null<GlRange>> = [];
		for (b in p.link.layout.blocks) {
			var r = uniformBuffers[p.bindings[b.index]];
			if (r == null) return fail(INVALID_OPERATION);
			var size = r.size < 0 ? r.buffer.size - r.offset : r.size;
			if (size < b.size || r.offset + b.size > r.buffer.size) return fail(INVALID_OPERATION);
			blocks.push({buffer: r.buffer.native(), offset: r.offset, size: b.size});
		}
		var textures = [for (i in 0...p.units.length) binding(p, i)];
		try
			driver.draw({
				program: p.id, target: t, state: state, mode: mode, first: first, count: count, instances: instances, index: index, wide: wide, indexOffset: offset,
				attributes: attributes, textures: textures, uniforms: p.uniforms, blocks: blocks
			})
		catch (e:haxe.Exception) {
			if (Sys.getEnv("HELDER_GL_DEBUG") != null) trace(e.message);
			return fail(INVALID_OPERATION);
		}
		touched();
	}

	// what a sampler reads: its unit's texture, or black
	function binding(p:GlProgram, slot:Int):GlBinding {
		var u = p.units[slot], kind = p.kinds[slot], t = bound[kind][u], o = samplers[u], shadow = p.shadows[slot];
		if (t != null && t.id != 0 && (!shadow || t.format.depth)) return {texture: t.id, kind: kind, sampler: o != null ? o.sampler : t.sampler};
		var key = kind + (shadow ? "s" : ""), b = empty.get(key);
		if (b == null) {
			var i = new GlImage(this, "WebGLTexture"), f = GlFormat.of(shadow ? 0x8CAC : 0x8058);
			i.kind = kind;
			i.store(f.id, f, 1, 1, 1, 1);
			if (shadow) {
				zero(i);
				i.sampler.set(0x884C, 0x884E);
			} else for (z in 0...i.levelDepth(0)) driver.writeTexture(i.id, 0, 0, 0, z, 1, 1, 1, Bytes.ofHex("000000ff"));
			b = {texture: i.id, kind: kind, sampler: i.sampler};
			empty.set(key, b);
		}
		return b;
	}

	// ---- pixels read back

	public function readPixels(a:Array<Dynamic>) {
		var x = long(a[0]), y = long(a[1]), w = long(a[2]), h = long(a[3]), format = ulong(a[4]), type = ulong(a[5]);
		var from = readable();
		if (from == null) return;
		if (w < 0 || h < 0) return fail(INVALID_VALUE);
		var pack = buffers.get(0x88EB), bytes:Bytes, start:Int, end:Int;
		if (pack != null && !isObject(a[6])) {
			bytes = pack.bytes;
			start = Std.int(num(a[6]));
			end = pack.size;
		} else {
			if (a[6] == null || absent(a[6])) return fail(INVALID_VALUE);
			var s = part(a[6], a, 7);
			if (s == null) return;
			bytes = s.bytes;
			start = s.offset;
			end = start + s.length;
		}
		var f = from.image.format, iw = from.image.levelWidth(from.level), ih = from.image.levelHeight(from.level);
		if (f.integer != (format == 0x8D99 || format == 0x8D98 || format == 0x8228 || format == 0x8D94)) return fail(INVALID_OPERATION);
		var align = pixelStore(0x0D05, 4), long = pixelStore(0x0D02), texel = GlFormat.texelBytes(format, type);
		var row = ((long > 0 ? long : w) * texel + align - 1) & ~(align - 1);
		start += pixelStore(0x0D04) * texel + pixelStore(0x0D03) * row;
		if (w > 0 && h > 0 && start + (h - 1) * row + w * texel > end) return fail(INVALID_OPERATION);
		// (what is outside the framebuffer stays as it was)
		var x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y, x1 = x + w > iw ? iw : x + w, y1 = y + h > ih ? ih : y + h;
		if (x1 <= x0 || y1 <= y0) return;
		var src:GlAttachment = from.image.samples > 1 ? {texture: single(from.image.at(from.level, from.layer), from.image), format: f, level: 0, layer: 0} : from.image.at(from.level, from.layer);
		var data = driver.readTexture(src, x0, y0, x1 - x0, y1 - y0);
		f.pack(data, x1 - x0, y1 - y0, bytes, start + (y0 - y) * row + (x0 - x) * texel, end, row, format, type);
		if (pack != null) pack.changed(0, pack.size);
	}

	// ---- queries

	public function beginQuery(target:Int, q:GlQuery) {
		if (queries.exists(target)) return fail(INVALID_OPERATION);
		q.target = target;
		q.result = -1;
		q.id = target == 0x8C88 ? 0 : driver.beginQuery();
		queries.set(target, q);
	}

	public function endQuery(target:Int) {
		var q = queries.get(target);
		if (q == null) return fail(INVALID_OPERATION);
		queries.remove(target);
		if (q.id == 0) q.result = 0 else driver.endQuery(q.id);
	}

	public function queryResult(q:GlQuery):Int {
		if (q.result < 0 && q.id != 0) q.result = driver.queryResult(q.id);
		return q.result;
	}
}
