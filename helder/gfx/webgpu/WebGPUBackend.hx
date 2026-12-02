package helder.gfx.webgpu;

import helder.gfx.*;

import helder.core.*;
import helder.app.os.Surface;
import hxmc.unsafe.*;

// The WebGPU back end (the browser, WebAssembly): the device imports.mjs
// requested before main, rendering to a canvas (each frame to its current
// texture, presented by the browser after the frame's task) or, headless,
// to a texture. A frame is a command encoder, a pass a render pass encoder.
// Shaders are WGSL, their entry point main; pipelines are made from the
// vertex layout and the target's format. Every call is a JavaScript import
// with integer arguments (GPU objects are handles of the JavaScript side),
// so a frame allocates nothing here. readPixels cannot wait for the GPU in
// a browser: the JavaScript side's readPixels (imports.mjs) reads a frame
// back asynchronously instead. Uniform blocks and textures are a bind group
// (group 0, its layout from the shaders' bindings; uniform blocks at dynamic
// offsets into one ring buffer, written each frame before the submit). A
// pass into a texture renders into its first level's view; generateMips is
// a pass per level on the JavaScript side. The compute tier: a compute pass
// in the frame's command encoder, its bind group (uniform blocks, textures,
// storage buffers and textures) set at a dispatch after a change; WebGPU
// orders a pass's dispatches and the passes after it. readBuffer reads back
// asynchronously only (readBuffer in imports.mjs).
@:hxmc.unsafe(gc)
class WebGPUBackend {
	public final backend = Backend.WebGPU;
	public var width(default, null) = 0;
	public var height(default, null) = 0;

	final surface:Surface;
	final target:Int;
	final handles:Array<Int> = []; // what dispose releases
	final bindings = new Map<Int, Array<ShaderBinding>>(); // each shader's
	final infos = new Map<Int, TextureInfo>(); // each texture's
	var cursor = 0; // into the frame's uniform ring

	public function new(surface:Surface, antialias:Bool) {
		this.surface = surface;
		if (WebGPU.ready() == 0) throw "helder.gfx: no WebGPU device";
		target = switch surface.kind {
			case Canvas: WebGPU.target_canvas(surface.handle.toI64().toInt(), antialias ? 1 : 0, surface.transparent ? 1 : 0);
			case Headless: WebGPU.target_texture(surface.width, surface.height);
			case k: throw "helder.gfx: WebGPU renders to a canvas or headless, not to a surface of kind " + k;
		}
		handles.push(target);
		width = surface.width;
		height = surface.height;
	}

	public function createBuffer(d:BufferDesc):Int {
		var data = d.data, size = d.size;
		if (data != null && data.length < size) throw "helder.gfx: createBuffer: data has fewer than size bytes";
		// (the Bytes cannot move during the call: no collection in an import)
		var b = WebGPU.buffer(size, cast d.usage, data == null ? Ptr.nil() : BytesPtr.of(data, 0, size), data == null ? 0 : size);
		handles.push(b);
		return b;
	}

	public function writeBuffer(id:Int, offset:Int, data:haxe.io.Bytes, dataOffset:Int, size:Int) {
		if (offset & 3 != 0 || size & 3 != 0) throw "helder.gfx: writeBuffer: WebGPU writes multiples of 4 bytes at multiples of 4";
		WebGPU.write_buffer(id, offset, BytesPtr.of(data, dataOffset, size), size);
	}

	public function createTexture(d:TextureDesc):Int {
		var info = TextureInfo.of(d);
		// (the Bytes cannot move during the call: no collection in an import)
		var t = WebGPU.texture(info.width, info.height, cast info.format, info.levels, info.target ? 1 : 0, info.samples, info.storage ? 1 : 0, info.layers,
			info.cube ? 1 : info.array ? 2 : 0, d.data == null ? Ptr.nil() : BytesPtr.of(d.data, 0, d.data.length));
		infos.set(t, info);
		handles.push(t);
		return t;
	}

	public function writeTexture(id:Int, data:haxe.io.Bytes, x:Int, y:Int, w:Int, h:Int, dataOffset:Int, level:Int, layer:Int) {
		var info = infos.get(id);
		info.checkWrite(data, x, y, w, h, dataOffset, level, layer);
		WebGPU.write_texture(id, x, y, info.w, info.h, level, layer, BytesPtr.of(data, dataOffset, data.length - dataOffset));
	}

	public function maxTextureSize():Int
		return WebGPU.max_texture();

	public function supports(f:TextureFormat):Bool
		return WebGPU.supports(cast f) != 0;

	public function writeTextureImage(id:Int, image:Int, release:Bool) {
		var info = infos.get(id);
		if (info.target || (info.format != RGBA8 && info.format != RGBA8Srgb)) throw "helder.gfx: writeTextureImage: not an RGBA8 or RGBA8Srgb texture";
		WebGPU.texture_image(id, image, release ? 1 : 0);
	}

	public function generateMips(id:Int) {
		infos.get(id).checkMips();
		WebGPU.generate_mips(id);
	}

	public function destroyBuffer(id:Int) {
		if (!handles.remove(id)) return;
		WebGPU.release(id);
	}

	public function destroyTexture(id:Int) {
		infos.remove(id);
		destroyBuffer(id);
	}

	public function createSampler(d:SamplerDesc):Int {
		var f:Filter = d.filter == null ? Linear : d.filter, w:Wrap = d.wrap == null ? Repeat : d.wrap;
		var s = WebGPU.sampler(cast f, d.mipFilter == null ? 0 : d.mipFilter == Nearest ? 1 : 2, cast w);
		handles.push(s);
		return s;
	}

	public function createShader(d:ShaderDesc):Int {
		if (d.code.wgsl == null) throw "helder.gfx: createShader: no WGSL source for the WebGPU back end";
		var s = Arena.scopedValue(a -> WebGPU.shader(a.cstring(d.code.wgsl)));
		bindings.set(s, d.code.bindings == null ? [] : d.code.bindings);
		handles.push(s);
		return s;
	}

	public function createPipeline(d:PipelineDesc):Int {
		WebGPU.pipeline_begin();
		for (l in d.layout) {
			WebGPU.pipeline_buffer(l.stride, l.step == Instance ? 1 : 0);
			for (a in l.attributes)
				WebGPU.pipeline_attribute(a.location, cast a.format, a.offset);
		}
		var seen = 0;
		for (b in bindings.get(d.vertex.id()).concat(bindings.get(d.fragment.id())))
			if (seen & (1 << b.slot) == 0) {
				seen |= 1 << b.slot;
				// (a texture's: its view's dimension)
				WebGPU.pipeline_binding(b.slot, cast b.kind, b.kind == Texture ? (b.dimension ?? 0) : b.size == null ? 0 : b.size);
			}
		var topology:Topology = d.topology == null ? Triangles : d.topology, cull:Cull = d.cull == null ? None : d.cull;
		var blend:Blend = d.blend == null ? Opaque : d.blend, compare:Compare = d.depthCompare == null ? Always : d.depthCompare;
		var color = d.colorFormat == null ? -1 : (cast d.colorFormat : Int);
		var depth = d.depthFormat != null ? (cast d.depthFormat : Int) : d.colorFormat == null ? (cast TextureFormat.Depth32F : Int) : -1;
		var p = WebGPU.pipeline_end(d.vertex.id(), d.fragment.id(), target, cast topology, cast cull, cast blend, cast compare, d.depthWrite == true ? 1 : 0,
			color, depth, d.samples == null ? 1 : d.samples);
		handles.push(p);
		return p;
	}

	// ---- the compute tier

	public function has(f:Feature):Bool
		return f != Subgroups || WebGPU.subgroups() != 0;

	public function createComputePipeline(shader:Int):Int {
		WebGPU.pipeline_begin();
		for (b in bindings.get(shader))
			WebGPU.pipeline_binding(b.slot, cast b.kind, b.kind == StorageTexture ? b.format : b.kind == Texture ? (b.dimension ?? 0) : b.size == null ? 0 : b.size);
		var p = WebGPU.compute_pipeline_end(shader);
		handles.push(p);
		return p;
	}

	public inline function beginCompute()
		WebGPU.compute_begin();

	public inline function setComputePipeline(id:Int)
		WebGPU.set_compute_pipeline(id);

	public inline function setStorage(slot:Int, id:Int)
		WebGPU.set_storage(slot, id);

	public inline function setStorageTexture(slot:Int, id:Int)
		WebGPU.set_storage_texture(slot, id);

	public inline function dispatch(x:Int, y:Int, z:Int)
		WebGPU.dispatch(x, y, z);

	public inline function dispatchIndirect(id:Int, offset:Int)
		WebGPU.dispatch_indirect(id, offset);

	public inline function endCompute()
		WebGPU.compute_end();

	public inline function drawIndirect(id:Int, offset:Int)
		WebGPU.draw_indirect(id, offset);

	public inline function drawIndexedIndirect(id:Int, offset:Int)
		WebGPU.draw_indexed_indirect(id, offset);

	public function readBuffer(id:Int, offset:Int, dst:haxe.io.Bytes, dstOffset:Int, size:Int)
		throw "helder.gfx: readBuffer: WebGPU reads back asynchronously (readBuffer in helder/gfx/imports.mjs)";

	public function beginFrame():Bool {
		// (a canvas: its size now, which App's Resize events follow)
		cursor = 0;
		width = surface.width;
		height = surface.height;
		return WebGPU.frame_begin(target) != 0;
	}

	public function beginPass(p:PassDesc) {
		var c = p.colors[0], k = c.clear, d = p.depth;
		var depthLoad:LoadOp = d == null ? Load : d.load, depth = d == null || d.clear == null ? 1.0 : d.clear;
		var color = c.texture == null ? 0 : c.texture.id(), depthTexture = d == null || d.texture == null ? 0 : d.texture.id();
		var resolve = c.resolve == null ? 0 : c.resolve.id();
		if (color != 0) {
			var info = infos.get(color);
			info.checkPass(d, c.layer == null ? 0 : c.layer);
			if (info.samples > 1 || resolve != 0) info.checkSamples(depthTexture == 0 ? null : infos.get(depthTexture), resolve == 0 ? null : infos.get(resolve));
		}
		var queries = p.queries == null ? 0 : p.queries.id();
		var layer = c.layer == null ? 0 : c.layer;
		if (k == null) WebGPU.pass_begin(color, resolve, cast c.load, 0, 0, 0, 1, depthTexture, cast depthLoad, depth, queries, layer) else
			WebGPU.pass_begin(color, resolve, cast c.load, k.x, k.y, k.z, k.w, depthTexture, cast depthLoad, depth, queries, layer);
	}

	// ---- occlusion queries (the JavaScript side's: query_set)

	public function createQueries(count:Int):Int {
		var q = WebGPU.query_set(count);
		handles.push(q);
		return q;
	}

	public function destroyQueries(id:Int)
		destroyBuffer(id);

	public inline function queryResult(id:Int, k:Int):Int
		return WebGPU.query_result(id, k);

	public inline function resetQuery(id:Int, k:Int)
		WebGPU.reset_query(id, k);

	public inline function beginQuery(k:Int)
		WebGPU.begin_query(k);

	public inline function endQuery()
		WebGPU.end_query();

	public inline function setPipeline(id:Int)
		WebGPU.set_pipeline(id);

	public inline function setVertexBuffer(slot:Int, id:Int, offset:Int)
		WebGPU.set_vertex_buffer(slot, id, offset);

	public function setUniforms(slot:Int, data:haxe.io.Bytes, offset:Int, size:Int) {
		if (offset < 0 || size < 0 || offset + size > data.length) throw "helder.gfx: setUniforms: outside the data";
		var n = (size + 255) & ~255;
		if (cursor + n > Encoder.UNIFORM_RING) throw "helder.gfx: setUniforms: more than " + Encoder.UNIFORM_RING + " bytes of uniforms in a frame";
		WebGPU.set_uniforms(slot, cursor, BytesPtr.of(data, offset, size), size);
		cursor += n;
	}

	public inline function draw(vertices:Int, instances:Int, first:Int)
		WebGPU.draw(vertices, instances, first);

	public inline function setTexture(slot:Int, texture:Int, sampler:Int)
		WebGPU.set_texture(slot, texture, sampler);

	public inline function setIndexBuffer(id:Int, format:IndexFormat, offset:Int)
		WebGPU.set_index_buffer(id, cast format, offset);

	public inline function drawIndexed(count:Int, instances:Int, first:Int, baseVertex:Int)
		WebGPU.draw_indexed(count, instances, first, baseVertex);

	public inline function endPass()
		WebGPU.pass_end();

	public inline function endFrame()
		WebGPU.frame_end();

	public function readPixels(dst:haxe.io.Bytes)
		throw "helder.gfx: readPixels: WebGPU reads back asynchronously (readPixels in helder/gfx/imports.mjs)";

	public function dispose() {
		for (h in handles)
			WebGPU.release(h);
		handles.resize(0);
	}
}
