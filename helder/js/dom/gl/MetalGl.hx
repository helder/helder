package helder.js.dom.gl;

import haxe.io.Bytes;
import helder.gfx.Device;
import helder.gfx.Texture;
import helder.gfx.metal.Metal;
import helder.gfx.metal.MetalBackend;
import helder.js.dom.GlslEs;
import helder.js.dom.gl.GlDriver;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;

@:hxmc.unsafe(gc)
private class MtlProgram {
	public final link:GlslLinkResult;
	public final vertex:Ptr;
	public final fragment:Ptr;
	public final pipelines = new Map<String, Ptr>();

	public function new(link:GlslLinkResult, vertex:Ptr, fragment:Ptr) {
		this.link = link;
		this.vertex = vertex;
		this.fragment = fragment;
	}
}

@:hxmc.unsafe(gc)
private class MtlBuffer {
	public var ptr = Ptr.nil();
	public var size = 0;
	// the last command buffer that reads it
	public var used = 0;

	public function new() {}
}

// WebGL on Metal: command buffers of its own on the page device's queue,
// committed before the page's frame. A buffer changed while the GPU may
// read it gets new memory (a command buffer retains what it reads).
@:hxmc.unsafe(gc)
@:access(helder.gfx.metal.MetalBackend)
@:access(helder.gfx.Device)
class MetalGl implements GlDriver {
	public final maxSamples = 4;
	public final anyAttribute = false;

	final backend:MetalBackend;
	final device:Ptr;
	final queue:Ptr;
	final textures:Array<Ptr> = [Ptr.nil()];
	final texels:Array<Null<GlFormat>> = [null];
	final buffers:Array<Null<MtlBuffer>> = [null];
	final programs:Array<Null<MtlProgram>> = [null];
	final samplers = new Map<String, Ptr>();
	final depthStates = new Map<String, Ptr>();
	final scratch:Ptr<Ptr> = LibC.malloc(8);
	final clearColor:Ptr<MTLClearColor> = LibC.malloc(32);
	final viewport:Ptr<MTLViewport> = LibC.malloc(48);
	final scissor:Ptr<MTLScissorRect> = LibC.malloc(32);
	final origin:Ptr<MTLOrigin> = LibC.malloc(24);
	final toOrigin:Ptr<MTLOrigin> = LibC.malloc(24);
	final size:Ptr<MTLSize> = LibC.malloc(24);

	// the command buffer being recorded (retained), its encoder and target
	var cmd = Ptr.nil();
	var enc = Ptr.nil();
	var target:Null<GlTarget> = null;
	// command buffers counted: this one, and those known to have run
	var serial = 1;
	final running:Array<{cmd:Ptr, serial:Int}> = [];
	var completed = 0;

	// the uniforms' memory, filled draw by draw
	var ring = Ptr.nil();
	var ringAt = 0;

	// what the encoder has set
	var pipeline = Ptr.nil();
	var depthState = Ptr.nil();
	final bound = new Map<Int, Ptr>();

	// the occlusion queries: 8 bytes each
	var visibility = Ptr.nil();
	final queries:Array<Int> = [0];
	var query = 0;

	static inline var RING = 1 << 20;
	static inline var ATTRIBUTES = 14;
	static inline var QUERIES = 1024;

	public function new(gfx:Device) {
		backend = cast gfx.impl;
		device = backend.device;
		queue = backend.queue;
	}

	static inline function make(cls:String):Ptr
		return Msg.id(Msg.id(ObjC.cls(cls), ObjC.sel("alloc")), ObjC.sel("init"));

	static inline function at(list:Ptr, i:Int):Ptr
		return Msg.idInt(list, ObjC.sel("objectAtIndexedSubscript:"), i);

	// ---- the command buffer

	function commands():Ptr {
		if (cmd.isNull()) {
			var pool = Runtime.objc_autoreleasePoolPush();
			cmd = Runtime.objc_retain(Msg.id(queue, ObjC.sel("commandBuffer")));
			Runtime.objc_autoreleasePoolPop(pool);
		}
		return cmd;
	}

	function endPass() {
		if (enc.isNull()) return;
		Msg.v(enc, ObjC.sel("endEncoding"));
		Runtime.objc_release(enc);
		enc = Ptr.nil();
		target = null;
	}

	function blit(f:Ptr->Void) {
		endPass();
		var pool = Runtime.objc_autoreleasePoolPush();
		var b = Msg.id(commands(), ObjC.sel("blitCommandEncoder"));
		f(b);
		Msg.v(b, ObjC.sel("endEncoding"));
		Runtime.objc_autoreleasePoolPop(pool);
	}

	public function flush() {
		endPass();
		if (cmd.isNull()) return;
		Msg.v(cmd, ObjC.sel("commit"));
		running.push({cmd: cmd, serial: serial++});
		cmd = Ptr.nil();
		// (three frames at most on their way)
		if (running.length > 3) Msg.v(running[running.length - 4].cmd, ObjC.sel("waitUntilCompleted"));
		retire();
	}

	function retire() {
		while (running.length > 0 && Msg.i(running[0].cmd, ObjC.sel("status")).toInt() >= 4) {
			var r = running.shift();
			completed = r.serial;
			Runtime.objc_release(r.cmd);
		}
	}

	public function finish() {
		flush();
		if (running.length > 0) Msg.v(running[running.length - 1].cmd, ObjC.sel("waitUntilCompleted"));
		retire();
	}

	// ---- textures

	static function pixelFormat(f:GlFormat):Int
		return switch f.id {
			case 0x8229: 10;
			case 0x8F94: 12;
			case 0x8232: 13;
			case 0x8231: 14;
			case 0x8234: 23;
			case 0x8233: 24;
			case 0x822D: 25;
			case 0x822B: 30;
			case 0x8F95: 32;
			case 0x8238: 33;
			case 0x8237: 34;
			case 0x8236: 53;
			case 0x8235: 54;
			case 0x822E: 55;
			case 0x823A: 63;
			case 0x8239: 64;
			case 0x822F: 65;
			case 0x8058: 70;
			case 0x8C43: 71;
			case 0x8F97: 72;
			case 0x8D7C: 73;
			case 0x8D8E: 74;
			case 0x8059: 90;
			case 0x906F: 91;
			case 0x8C3A: 92;
			case 0x8C3D: 93;
			case 0x823C: 103;
			case 0x823B: 104;
			case 0x8230: 105;
			case 0x8D76: 113;
			case 0x8D88: 114;
			case 0x881A: 115;
			case 0x8D70: 123;
			case 0x8D82: 124;
			case 0x8814: 125;
			case 0x8CAC: 252;
			case 0x8CAD: 260;
			case _: throw "no such format";
		}

	public function createTexture(kind:GlKind, format:GlFormat, w:Int, h:Int, depth:Int, levels:Int, samples:Int):Int {
		var d = make("MTLTextureDescriptor");
		Msg.vInt(d, ObjC.sel("setPixelFormat:"), pixelFormat(format));
		Msg.vInt(d, ObjC.sel("setWidth:"), w);
		Msg.vInt(d, ObjC.sel("setHeight:"), h);
		Msg.vInt(d, ObjC.sel("setMipmapLevelCount:"), levels);
		Msg.vInt(d, ObjC.sel("setTextureType:"), samples > 1 ? 4 : switch kind {
			case Flat: 2;
			case Layers: 3;
			case Cube: 5;
			case Volume: 7;
		});
		if (samples > 1) Msg.vInt(d, ObjC.sel("setSampleCount:"), samples);
		if (kind == Layers) Msg.vInt(d, ObjC.sel("setArrayLength:"), depth);
		if (kind == Volume) Msg.vInt(d, ObjC.sel("setDepth:"), depth);
		// (RGB9_E5 is drawn into on Apple's GPUs, which WebGL does not ask for)
		Msg.vInt(d, ObjC.sel("setUsage:"), format.id == 0x8C3D ? MTL.TextureUsageShaderRead : MTL.TextureUsageShaderReadRenderTarget);
		Msg.vInt(d, ObjC.sel("setStorageMode:"), MTL.StorageModePrivate);
		var t = Msg.idPtr(device, ObjC.sel("newTextureWithDescriptor:"), d);
		Runtime.objc_release(d);
		if (t.isNull()) throw 'cannot create a $w x $h texture';
		return add(t, format);
	}

	function add(t:Ptr, format:GlFormat):Int {
		textures.push(t);
		texels.push(format);
		return textures.length - 1;
	}

	public function importTexture(t:Texture):Int
		return add(Runtime.objc_retain(backend.textures[t.id() - 1]), GlFormat.of(0x8058));

	public function deleteTexture(id:Int) {
		ObjC.release(textures[id]);
		textures[id] = Ptr.nil();
		texels[id] = null;
	}

	function slice(id:Int):Bool
		return Msg.i(textures[id], ObjC.sel("textureType")).toInt() != 7;

	static inline function setOrigin(o:Ptr<MTLOrigin>, x:Int, y:Int, z:Int) {
		o.value.x = x;
		o.value.y = y;
		o.value.z = z;
	}

	inline function setSize(w:Int, h:Int, d:Int) {
		size.value.width = w;
		size.value.height = h;
		size.value.depth = d;
	}

	// (a depth and stencil texture's depth: MTLBlitOptionDepthFromDepthStencil)
	public function writeTexture(id:Int, level:Int, x:Int, y:Int, z:Int, w:Int, h:Int, d:Int, data:Bytes) {
		var b = staged(data, data.length), row = w * texels[id].bytes, sliced = slice(id);
		blit(e -> {
			for (i in 0...(sliced ? d : 1)) {
				setOrigin(toOrigin, x, y, sliced ? 0 : z);
				setSize(w, h, sliced ? 1 : d);
				if (texels[id].stencil) continue;
				Msg.vUpload(e, ObjC.sel("copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:"),
					b, i * row * h, row, row * h, size.value, textures[id], sliced ? z + i : 0, level, toOrigin.value);
			}
		});
		Runtime.objc_release(b);
	}

	function staged(data:Bytes, n:Int):Ptr {
		var b = Msg.idIntInt(device, ObjC.sel("newBufferWithLength:options:"), n < 4 ? 4 : n, MTL.ResourceStorageModeShared);
		if (b.isNull()) throw 'cannot create a buffer of $n bytes';
		LibC.memcpy(Msg.id(b, ObjC.sel("contents")), BytesPtr.of(data, 0, n), (n : Int64));
		return b;
	}

	public function readTexture(a:GlAttachment, x:Int, y:Int, w:Int, h:Int):Bytes {
		var row = w * a.format.bytes, n = row * h, sliced = slice(a.texture);
		var b = Msg.idIntInt(device, ObjC.sel("newBufferWithLength:options:"), n, MTL.ResourceStorageModeShared);
		blit(e -> {
			setOrigin(origin, x, y, sliced ? 0 : a.layer);
			setSize(w, h, 1);
			Msg.vCopy(e, ObjC.sel("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:"),
				textures[a.texture], sliced ? a.layer : 0, a.level, origin.value, size.value, b, 0, row, n);
		});
		finish();
		var out = Bytes.alloc(n), from = Msg.id(b, ObjC.sel("contents"));
		LibC.memcpy(BytesPtr.of(out, 0, n), from, (n : Int64));
		Runtime.objc_release(b);
		return out;
	}

	public function copyTexture(from:GlAttachment, x:Int, y:Int, to:GlAttachment, toX:Int, toY:Int, w:Int, h:Int) {
		var a = slice(from.texture), b = slice(to.texture);
		blit(e -> {
			setOrigin(origin, x, y, a ? 0 : from.layer);
			setOrigin(toOrigin, toX, toY, b ? 0 : to.layer);
			setSize(w, h, 1);
			Msg.vCopyTexture(e, ObjC.sel("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:"),
				textures[from.texture], a ? from.layer : 0, from.level, origin.value, size.value, textures[to.texture], b ? to.layer : 0, to.level, toOrigin.value);
		});
	}

	public function generateMips(id:Int)
		blit(e -> Msg.vPtr(e, ObjC.sel("generateMipmapsForTexture:"), textures[id]));

	// ---- buffers

	public function createBuffer():Int {
		buffers.push(new MtlBuffer());
		return buffers.length - 1;
	}

	public function setBuffer(id:Int, data:Bytes, size:Int, from:Int, to:Int) {
		var b = buffers[id];
		if (b.used > completed) retire();
		if (!b.ptr.isNull() && b.size == size && b.used <= completed) {
			var dst:Ptr<UInt8> = Msg.id(b.ptr, ObjC.sel("contents"));
			LibC.memcpy(dst.add(from), BytesPtr.of(data, from, to - from), (to - from : Int64));
			return;
		}
		ObjC.release(b.ptr);
		b.ptr = staged(data, size);
		b.size = size;
		b.used = 0;
	}

	public function deleteBuffer(id:Int) {
		ObjC.release(buffers[id].ptr);
		buffers[id] = null;
	}

	// n bytes of the ring, at ringAt - n's multiple of 256
	function uniforms(data:Bytes):Int {
		var n = data.length, k = (ringAt + 255) & ~255;
		if (ring.isNull() || k + n > RING) {
			ObjC.release(ring);
			ring = Msg.idIntInt(device, ObjC.sel("newBufferWithLength:options:"), RING, MTL.ResourceStorageModeShared);
			bound.clear();
			k = 0;
		}
		var dst:Ptr<UInt8> = Msg.id(ring, ObjC.sel("contents"));
		LibC.memcpy(dst.add(k), BytesPtr.of(data, 0, n), (n : Int64));
		ringAt = k + n;
		return k;
	}

	// ---- programs

	public function createProgram(d:GlProgramDesc):Int {
		var v = compile(GlslEmit.emit(d.vertex, d.link, true));
		programs.push(new MtlProgram(d.link, v, compile(GlslEmit.emit(d.fragment, d.link, true))));
		return programs.length - 1;
	}

	function compile(source:String):Ptr {
		var pool = Runtime.objc_autoreleasePoolPush();
		var src = ObjC.str(source);
		scratch.value = Ptr.nil();
		var lib = Msg.idPtrPtrPtr(device, ObjC.sel("newLibraryWithSource:options:error:"), src, Ptr.nil(), scratch);
		ObjC.release(src);
		var error = lib.isNull() ? describe() : null, fn = Ptr.nil();
		if (!lib.isNull()) {
			var name = ObjC.str("main0");
			fn = Msg.idPtr(lib, ObjC.sel("newFunctionWithName:"), name);
			ObjC.release(name);
			Runtime.objc_release(lib);
		}
		Runtime.objc_autoreleasePoolPop(pool);
		if (error != null) throw Sys.getEnv("HELDER_GL_DEBUG") == null ? error : error + "\n" + source;
		return fn;
	}

	function describe():String
		return scratch.value.isNull() ? "unknown error" : ObjC.string(Msg.id(scratch.value, ObjC.sel("localizedDescription")));

	public function deleteProgram(id:Int) {
		var p = programs[id];
		for (s in p.pipelines) ObjC.release(s);
		ObjC.release(p.vertex);
		ObjC.release(p.fragment);
		programs[id] = null;
	}

	// ---- passes

	static function same(a:Null<GlAttachment>, b:Null<GlAttachment>):Bool
		return a == b || a != null && b != null && a.texture == b.texture && a.level == b.level && a.layer == b.layer;

	static function sameTarget(a:GlTarget, b:GlTarget):Bool {
		if (a == b) return true;
		if (a.colors.length != b.colors.length || !same(a.depth, b.depth)) return false;
		for (i in 0...a.colors.length) if (!same(a.colors[i], b.colors[i])) return false;
		return true;
	}

	function attach(to:Ptr, a:GlAttachment, clear:Bool, resolve:Null<GlAttachment>) {
		Msg.vPtr(to, ObjC.sel("setTexture:"), textures[a.texture]);
		Msg.vInt(to, ObjC.sel("setLevel:"), a.level);
		Msg.vInt(to, slice(a.texture) ? ObjC.sel("setSlice:") : ObjC.sel("setDepthPlane:"), a.layer);
		Msg.vInt(to, ObjC.sel("setLoadAction:"), clear ? MTL.LoadActionClear : MTL.LoadActionLoad);
		Msg.vInt(to, ObjC.sel("setStoreAction:"), resolve == null ? MTL.StoreActionStore : MTL.StoreActionStoreAndMultisampleResolve);
		if (resolve == null) return;
		Msg.vPtr(to, ObjC.sel("setResolveTexture:"), textures[resolve.texture]);
		Msg.vInt(to, ObjC.sel("setResolveLevel:"), resolve.level);
		Msg.vInt(to, slice(resolve.texture) ? ObjC.sel("setResolveSlice:") : ObjC.sel("setResolveDepthPlane:"), resolve.layer);
	}

	function begin(t:GlTarget, ?colors:Array<Null<Array<Float>>>, ?depth:Float, ?stencil:Int, ?resolve:GlAttachment) {
		endPass();
		var pool = Runtime.objc_autoreleasePoolPush();
		var pass = make("MTLRenderPassDescriptor"), list = Msg.id(pass, ObjC.sel("colorAttachments"));
		for (i in 0...t.colors.length) {
			var a = t.colors[i], c = colors == null ? null : colors[i];
			if (a == null) continue;
			var to = at(list, i);
			attach(to, a, c != null, a.format.depth ? null : resolve);
			if (c == null) continue;
			clearColor.value.red = c[0];
			clearColor.value.green = c[1];
			clearColor.value.blue = c[2];
			clearColor.value.alpha = a.format.noAlpha ? 1 : c[3];
			Msg.vClear(to, ObjC.sel("setClearColor:"), clearColor.value);
		}
		var d = t.depth;
		if (d != null) {
			var to = Msg.id(pass, ObjC.sel("depthAttachment"));
			attach(to, d, depth != null, d.format.depth && t.colors.length == 0 ? resolve : null);
			if (depth != null) Msg.vFloat(to, ObjC.sel("setClearDepth:"), depth);
			if (d.format.stencil) {
				to = Msg.id(pass, ObjC.sel("stencilAttachment"));
				attach(to, d, stencil != null, null);
				if (stencil != null) Msg.vInt(to, ObjC.sel("setClearStencil:"), stencil & 255);
			}
		}
		if (visibility.isNull() && query != 0) visibility = Msg.idIntInt(device, ObjC.sel("newBufferWithLength:options:"), QUERIES * 8, MTL.ResourceStorageModeShared);
		if (query != 0) Msg.vPtr(pass, ObjC.sel("setVisibilityResultBuffer:"), visibility);
		enc = Runtime.objc_retain(Msg.idPtr(commands(), ObjC.sel("renderCommandEncoderWithDescriptor:"), pass));
		Runtime.objc_release(pass);
		Runtime.objc_autoreleasePoolPop(pool);
		target = t;
		pipeline = depthState = Ptr.nil();
		bound.clear();
		if (query != 0) Msg.vIntInt(enc, ObjC.sel("setVisibilityResultMode:offset:"), 1, (query % QUERIES) * 8);
	}

	public function clear(t:GlTarget, colors:Null<Array<Null<Array<Float>>>>, depth:Null<Float>, stencil:Null<Int>)
		begin(t, colors, depth, stencil);

	public function resolve(from:GlAttachment, to:GlAttachment, w:Int, h:Int) {
		begin(from.format.depth ? new GlTarget([], from, w, h, 4) : new GlTarget([from], null, w, h, 4), null, null, null, to);
		endPass();
	}

	// ---- draws

	static function compare(f:Int):Int
		return f & 7;

	static function stencilOp(op:Int):Int
		return switch op {
			case 0: 1;
			case 0x1E01: 2;
			case 0x1E02: 3;
			case 0x1E03: 4;
			case 0x150A: 5;
			case 0x8507: 6;
			case 0x8508: 7;
			case _: 0;
		}

	static function factor(f:Int):Int
		return switch f {
			case 0: 0;
			case 1: 1;
			case 0x0300: 2;
			case 0x0301: 3;
			case 0x0302: 4;
			case 0x0303: 5;
			case 0x0306: 6;
			case 0x0307: 7;
			case 0x0304: 8;
			case 0x0305: 9;
			case 0x0308: 10;
			case 0x8001: 11;
			case 0x8002: 12;
			case 0x8003: 13;
			case _: 14;
		}

	static function equation(e:Int):Int
		return switch e {
			case 0x800A: 1;
			case 0x800B: 2;
			case 0x8007: 3;
			case 0x8008: 4;
			case _: 0;
		}

	// MTLVertexFormat (GlContext converts what has none)
	static function vertexFormat(a:GlAttribute):Int {
		var n = a.size, i = n - 2;
		return switch a.type {
			case 0x1401: n == 1 ? (a.normalized ? 47 : 45) : (a.normalized ? 7 : 1) + i;
			case 0x1400: n == 1 ? (a.normalized ? 48 : 46) : (a.normalized ? 10 : 4) + i;
			case 0x1403: n == 1 ? (a.normalized ? 51 : 49) : (a.normalized ? 19 : 13) + i;
			case 0x1402: n == 1 ? (a.normalized ? 52 : 50) : (a.normalized ? 22 : 16) + i;
			case 0x140B: n == 1 ? 53 : 25 + i;
			case 0x1404: 31 + n;
			case 0x1405: 35 + n;
			case 0x8D9F: 40;
			case 0x8368: 41;
			case _: 27 + n;
		}
	}

	function pipelineOf(p:MtlProgram, d:GlDraw):Ptr {
		var s = d.state, key = new StringBuf();
		key.add(d.target.formats);
		key.add(s.blend ? ';${s.srcRgb},${s.dstRgb},${s.srcAlpha},${s.dstAlpha},${s.eqRgb},${s.eqAlpha};' : ";;");
		key.add(s.colorMask);
		key.add(s.alphaToCoverage ? "a" : s.discard ? "d" : "");
		for (a in d.attributes)
			key.add(a.buffer == 0 ? ';${a.location},${a.type}' : ';${a.location}:${a.size},${a.type},${a.normalized},${a.stride},${a.divisor}');
		var k = key.toString(), made = p.pipelines.get(k);
		if (made != null) return made;

		var pool = Runtime.objc_autoreleasePoolPush();
		var desc = make("MTLRenderPipelineDescriptor");
		Msg.vPtr(desc, ObjC.sel("setVertexFunction:"), p.vertex);
		if (!s.discard) Msg.vPtr(desc, ObjC.sel("setFragmentFunction:"), p.fragment);
		else Msg.vBool(desc, ObjC.sel("setRasterizationEnabled:"), false);
		Msg.vInt(desc, ObjC.sel("setRasterSampleCount:"), d.target.samples);
		if (s.alphaToCoverage && d.target.samples > 1) Msg.vBool(desc, ObjC.sel("setAlphaToCoverageEnabled:"), true);
		var colors = Msg.id(desc, ObjC.sel("colorAttachments"));
		for (i in 0...d.target.colors.length) {
			var a = d.target.colors[i];
			if (a == null) continue;
			var c = at(colors, i);
			Msg.vInt(c, ObjC.sel("setPixelFormat:"), pixelFormat(a.format));
			// (MTLColorWriteMask: alpha 1, blue 2, green 4, red 8)
			var m = a.format.noAlpha ? s.colorMask & 7 : s.colorMask;
			Msg.vInt(c, ObjC.sel("setWriteMask:"), (m & 1) << 3 | (m & 2) << 1 | (m & 4) >> 1 | (m & 8) >> 3);
			if (!s.blend || a.format.integer) continue;
			Msg.vBool(c, ObjC.sel("setBlendingEnabled:"), true);
			Msg.vInt(c, ObjC.sel("setSourceRGBBlendFactor:"), factor(s.srcRgb));
			Msg.vInt(c, ObjC.sel("setDestinationRGBBlendFactor:"), factor(s.dstRgb));
			Msg.vInt(c, ObjC.sel("setSourceAlphaBlendFactor:"), factor(s.srcAlpha));
			Msg.vInt(c, ObjC.sel("setDestinationAlphaBlendFactor:"), factor(s.dstAlpha));
			Msg.vInt(c, ObjC.sel("setRgbBlendOperation:"), equation(s.eqRgb));
			Msg.vInt(c, ObjC.sel("setAlphaBlendOperation:"), equation(s.eqAlpha));
		}
		var depth = d.target.depth;
		if (depth != null) {
			Msg.vInt(desc, ObjC.sel("setDepthAttachmentPixelFormat:"), pixelFormat(depth.format));
			if (depth.format.stencil) Msg.vInt(desc, ObjC.sel("setStencilAttachmentPixelFormat:"), pixelFormat(depth.format));
		}
		var vd = make("MTLVertexDescriptor"), attributes = Msg.id(vd, ObjC.sel("attributes")), layouts = Msg.id(vd, ObjC.sel("layouts"));
		for (a in d.attributes) {
			var to = at(attributes, a.location), l = at(layouts, ATTRIBUTES + a.location);
			Msg.vInt(to, ObjC.sel("setFormat:"), vertexFormat(a));
			Msg.vInt(to, ObjC.sel("setBufferIndex:"), ATTRIBUTES + a.location);
			Msg.vInt(l, ObjC.sel("setStride:"), a.stride);
			if (a.buffer == 0) {
				Msg.vInt(l, ObjC.sel("setStepFunction:"), 0);
				Msg.vInt(l, ObjC.sel("setStepRate:"), 0);
			} else if (a.divisor > 0) {
				Msg.vInt(l, ObjC.sel("setStepFunction:"), MTL.VertexStepFunctionPerInstance);
				Msg.vInt(l, ObjC.sel("setStepRate:"), a.divisor);
			}
		}
		Msg.vPtr(desc, ObjC.sel("setVertexDescriptor:"), vd);
		scratch.value = Ptr.nil();
		var state = Msg.idPtrPtr(device, ObjC.sel("newRenderPipelineStateWithDescriptor:error:"), desc, scratch);
		var error = state.isNull() ? describe() : null;
		Runtime.objc_release(vd);
		Runtime.objc_release(desc);
		Runtime.objc_autoreleasePoolPop(pool);
		if (error != null) throw error;
		p.pipelines.set(k, state);
		return state;
	}

	function depthOf(s:GlState, t:GlTarget):Ptr {
		var depth = s.depthTest && t.depth != null, stencil = s.stencilTest && t.depth != null && t.depth.format.stencil;
		function part(f:GlStencil)
			return '${f.func},${f.mask},${f.write},${f.fail},${f.depthFail},${f.pass}';
		var key = (depth ? '${s.depthFunc},${s.depthMask}' : "-") + (stencil ? ";" + part(s.front) + ";" + part(s.back) : "");
		var made = depthStates.get(key);
		if (made != null) return made;
		var d = make("MTLDepthStencilDescriptor");
		Msg.vInt(d, ObjC.sel("setDepthCompareFunction:"), depth ? compare(s.depthFunc) : 7);
		Msg.vBool(d, ObjC.sel("setDepthWriteEnabled:"), depth && s.depthMask);
		if (stencil) for (front in [true, false]) {
			var f = front ? s.front : s.back, o = make("MTLStencilDescriptor");
			Msg.vInt(o, ObjC.sel("setStencilCompareFunction:"), compare(f.func));
			Msg.vInt(o, ObjC.sel("setStencilFailureOperation:"), stencilOp(f.fail));
			Msg.vInt(o, ObjC.sel("setDepthFailureOperation:"), stencilOp(f.depthFail));
			Msg.vInt(o, ObjC.sel("setDepthStencilPassOperation:"), stencilOp(f.pass));
			Msg.vInt(o, ObjC.sel("setReadMask:"), f.mask & 255);
			Msg.vInt(o, ObjC.sel("setWriteMask:"), f.write & 255);
			Msg.vPtr(d, front ? ObjC.sel("setFrontFaceStencil:") : ObjC.sel("setBackFaceStencil:"), o);
			Runtime.objc_release(o);
		}
		made = Msg.idPtr(device, ObjC.sel("newDepthStencilStateWithDescriptor:"), d);
		Runtime.objc_release(d);
		depthStates.set(key, made);
		return made;
	}

	function samplerOf(s:GlSampler):Ptr {
		var key = s.key(), made = samplers.get(key);
		if (made != null) return made;
		function wrap(w:Int)
			return w == 0x2901 ? MTL.SamplerAddressModeRepeat : w == 0x8370 ? MTL.SamplerAddressModeMirrorRepeat : MTL.SamplerAddressModeClampToEdge;
		var d = make("MTLSamplerDescriptor");
		Msg.vInt(d, ObjC.sel("setMinFilter:"), s.min & 1);
		Msg.vInt(d, ObjC.sel("setMagFilter:"), s.mag & 1);
		Msg.vInt(d, ObjC.sel("setMipFilter:"), !s.mipmapped ? 0 : s.min >= 0x2702 ? 2 : 1);
		Msg.vInt(d, ObjC.sel("setSAddressMode:"), wrap(s.wrapS));
		Msg.vInt(d, ObjC.sel("setTAddressMode:"), wrap(s.wrapT));
		Msg.vInt(d, ObjC.sel("setRAddressMode:"), wrap(s.wrapR));
		if (s.anisotropy > 1 && s.min & 1 == 1) Msg.vInt(d, ObjC.sel("setMaxAnisotropy:"), Std.int(Math.min(s.anisotropy, 16)));
		Msg.vF32(d, ObjC.sel("setLodMinClamp:"), Math.max(s.minLod, 0));
		Msg.vF32(d, ObjC.sel("setLodMaxClamp:"), Math.max(s.maxLod, 0));
		if (s.compare) Msg.vInt(d, ObjC.sel("setCompareFunction:"), compare(s.compareFunc));
		made = Msg.idPtr(device, ObjC.sel("newSamplerStateWithDescriptor:"), d);
		Runtime.objc_release(d);
		samplers.set(key, made);
		return made;
	}

	function bind(stage:Int, list:Array<GlslTextureSlot>, from:Array<GlBinding>) {
		for (t in list) for (i in 0...(t.size > 0 ? t.size : 1)) {
			var b = from[t.slot + i], k = t.index + i, tex = textures[b.texture], s = samplerOf(b.sampler);
			if (bound.get(stage + k) != tex) {
				bound.set(stage + k, tex);
				Msg.vPtrInt(enc, stage == 0 ? ObjC.sel("setVertexTexture:atIndex:") : ObjC.sel("setFragmentTexture:atIndex:"), tex, k);
			}
			if (bound.get(stage + 32 + k) != s) {
				bound.set(stage + 32 + k, s);
				Msg.vPtrInt(enc, stage == 0 ? ObjC.sel("setVertexSamplerState:atIndex:") : ObjC.sel("setFragmentSamplerState:atIndex:"), s, k);
			}
		}
	}

	inline function buffer(stage:Int, b:Ptr, offset:Int, k:Int)
		Msg.vPtrIntInt(enc, stage == 0 ? ObjC.sel("setVertexBuffer:offset:atIndex:") : ObjC.sel("setFragmentBuffer:offset:atIndex:"), b, offset, k);

	public function draw(d:GlDraw) {
		var p = programs[d.program], s = d.state, t = d.target, v = s.viewport;
		var x0 = 0, y0 = 0, x1 = t.width, y1 = t.height;
		if (s.scissorTest) {
			var c = s.scissor;
			if (c[0] > x0) x0 = c[0];
			if (c[1] > y0) y0 = c[1];
			if (c[0] + c[2] < x1) x1 = c[0] + c[2];
			if (c[1] + c[3] < y1) y1 = c[1] + c[3];
		}
		if (x1 <= x0 || y1 <= y0 || v[2] <= 0 || v[3] <= 0) return;
		var state = pipelineOf(p, d);
		if (enc.isNull() || !sameTarget(target, t)) begin(t);

		if (state != pipeline) {
			pipeline = state;
			Msg.vPtr(enc, ObjC.sel("setRenderPipelineState:"), state);
		}
		var ds = depthOf(s, t);
		if (ds != depthState) {
			depthState = ds;
			Msg.vPtr(enc, ObjC.sel("setDepthStencilState:"), ds);
		}
		if (s.stencilTest) Msg.vIntInt(enc, ObjC.sel("setStencilFrontReferenceValue:backReferenceValue:"), s.front.ref & 255, s.back.ref & 255);
		Msg.vInt(enc, ObjC.sel("setCullMode:"), !s.cull ? 0 : s.cullMode == 0x0404 ? MTL.CullModeFront : MTL.CullModeBack);
		// (drawn upside down)
		Msg.vInt(enc, ObjC.sel("setFrontFacingWinding:"), s.frontFace == 0x0900 ? 1 : 0);
		if (s.polygonOffset) Msg.vF32F32F32(enc, ObjC.sel("setDepthBias:slopeScale:clamp:"), s.offsetUnits, s.offsetFactor, 0);
		else Msg.vF32F32F32(enc, ObjC.sel("setDepthBias:slopeScale:clamp:"), 0, 0, 0);
		if (s.blend) Msg.vF32F32F32F32(enc, ObjC.sel("setBlendColorRed:green:blue:alpha:"), s.blendColor[0], s.blendColor[1], s.blendColor[2], s.blendColor[3]);
		viewport.value.originX = v[0];
		viewport.value.originY = v[1];
		viewport.value.width = v[2];
		viewport.value.height = v[3];
		viewport.value.znear = s.near;
		viewport.value.zfar = s.far;
		Msg.vViewport(enc, ObjC.sel("setViewport:"), viewport.value);
		scissor.value.x = x0;
		scissor.value.y = y0;
		scissor.value.width = x1 - x0;
		scissor.value.height = y1 - y0;
		Msg.vScissor(enc, ObjC.sel("setScissorRect:"), scissor.value);

		var l = p.link.layout;
		if (d.uniforms != null) {
			var k = uniforms(d.uniforms);
			buffer(0, ring, k, 0);
			buffer(1, ring, k, 0);
		}
		for (b in l.blocks) {
			var r = d.blocks[b.index], m = buffers[r.buffer];
			m.used = serial;
			if (b.vertexSlot > 0) buffer(0, m.ptr, r.offset, b.vertexSlot);
			if (b.fragmentSlot > 0) buffer(1, m.ptr, r.offset, b.fragmentSlot);
		}
		for (a in d.attributes) {
			if (a.buffer == 0) {
				var k = uniforms(a.value);
				buffer(0, ring, k, ATTRIBUTES + a.location);
				continue;
			}
			var m = buffers[a.buffer];
			m.used = serial;
			buffer(0, m.ptr, a.offset, ATTRIBUTES + a.location);
		}
		bind(0, l.vertexTextures, d.textures);
		bind(64, l.fragmentTextures, d.textures);

		var mode = d.mode;
		if (d.index == 0) {
			Msg.vIntIntIntInt(enc, ObjC.sel("drawPrimitives:vertexStart:vertexCount:instanceCount:"), primitive(mode), d.first, d.count, d.instances);
			return;
		}
		var m = buffers[d.index];
		m.used = serial;
		Msg.vIntIntIntPtrIntIntIntInt(enc, ObjC.sel("drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:"),
			primitive(mode), d.count, d.wide ? MTL.IndexTypeUInt32 : MTL.IndexTypeUInt16, m.ptr, d.indexOffset, d.instances, 0, 0);
	}

	static function primitive(mode:Int):Int
		return switch mode {
			case 0: 0;
			case 1: 1;
			case 3: 2;
			case 5: 4;
			case _: 3;
		}

	// ---- occlusion queries

	public function beginQuery():Int {
		endPass();
		queries.push(serial);
		query = queries.length - 1;
		if (!visibility.isNull()) {
			var r:Ptr<UInt8> = Msg.id(visibility, ObjC.sel("contents"));
			for (i in 0...8) r[(query % QUERIES) * 8 + i] = 0;
		}
		return query;
	}

	public function endQuery(id:Int) {
		endPass();
		queries[id] = serial;
		query = 0;
	}

	public function queryResult(id:Int):Int {
		if (queries[id] == serial) flush();
		retire();
		if (queries[id] > completed) return -1;
		if (visibility.isNull()) return 0;
		var r:Ptr<UInt8> = Msg.id(visibility, ObjC.sel("contents"));
		for (i in 0...8) if (r[(id % QUERIES) * 8 + i] != 0) return 1;
		return 0;
	}

	public function deleteQuery(id:Int) {}

	public function dispose() {
		finish();
		for (i in 1...programs.length) if (programs[i] != null) deleteProgram(i);
		for (i in 1...buffers.length) if (buffers[i] != null) deleteBuffer(i);
		for (t in textures) ObjC.release(t);
		for (s in samplers) ObjC.release(s);
		for (s in depthStates) ObjC.release(s);
		ObjC.release(ring);
		ObjC.release(visibility);
		LibC.free(scratch);
		LibC.free(clearColor);
		LibC.free(viewport);
		LibC.free(scissor);
		LibC.free(origin);
		LibC.free(toOrigin);
		LibC.free(size);
	}
}
