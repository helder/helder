package helder.js.dom;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.math.Vec4;
import helder.engine.dom.HTMLCanvasElement;
import helder.engine.ui.box.TextureSurface;
import helder.gfx.Backend;
import helder.gfx.Blend;
import helder.gfx.Buffer;
import helder.gfx.BufferUsage;
import helder.gfx.Compare;
import helder.gfx.ComputePipeline;
import helder.gfx.Cull;
import helder.gfx.Device;
import helder.gfx.Feature;
import helder.gfx.Filter;
import helder.gfx.IndexFormat;
import helder.gfx.LoadOp;
import helder.gfx.PassDesc;
import helder.gfx.Pipeline;
import helder.gfx.Sampler;
import helder.gfx.ShaderBinding.BindingKind;
import helder.gfx.ShaderModule;
import helder.gfx.Stage;
import helder.gfx.Surface;
import helder.gfx.Texture;
import helder.gfx.TextureFormat;
import helder.gfx.Topology;
import helder.gfx.VertexAttribute;
import helder.gfx.VertexBufferLayout;
import helder.gfx.VertexFormat;
import helder.gfx.VertexStep;
import helder.gfx.Wrap;
import helder.js.Buffers;
import helder.js.Buffers.JsBuffer;
import helder.js.Buffers.JsDataView;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.Wgsl.WgslBinding;

// WebGPU (navigator.gpu + canvas.getContext("webgpu")) directly on helder/gfx.
@:access(helder.js.Builtins)
@:access(helder.js.Buffers)
class WebGpu {
	// GPUBufferUsage
	public static inline var BUF_MAP_READ = 0x0001;
	public static inline var BUF_MAP_WRITE = 0x0002;
	public static inline var BUF_COPY_SRC = 0x0004;
	public static inline var BUF_COPY_DST = 0x0008;
	public static inline var BUF_INDEX = 0x0010;
	public static inline var BUF_VERTEX = 0x0020;
	public static inline var BUF_UNIFORM = 0x0040;
	public static inline var BUF_STORAGE = 0x0080;
	public static inline var BUF_INDIRECT = 0x0100;
	public static inline var BUF_QUERY_RESOLVE = 0x0200;

	// GPUTextureUsage
	public static inline var TEX_COPY_SRC = 0x01;
	public static inline var TEX_COPY_DST = 0x02;
	public static inline var TEX_TEXTURE_BINDING = 0x04;
	public static inline var TEX_STORAGE_BINDING = 0x08;
	public static inline var TEX_RENDER_ATTACHMENT = 0x10;

	// GPUShaderStage
	public static inline var STAGE_VERTEX = 0x1;
	public static inline var STAGE_FRAGMENT = 0x2;
	public static inline var STAGE_COMPUTE = 0x4;

	// GPUMapMode
	public static inline var MAP_READ = 0x0001;
	public static inline var MAP_WRITE = 0x0002;

	// GPUColorWrite
	public static inline var COLOR_RED = 0x1;
	public static inline var COLOR_GREEN = 0x2;
	public static inline var COLOR_BLUE = 0x4;
	public static inline var COLOR_ALPHA = 0x8;
	public static inline var COLOR_ALL = 0xF;

	static var installed = false;
	static var gpuObj:Null<JsDom> = null;
	static final devices:Array<GpuDevice> = [];

	public static function setup() {
		if (installed) return;
		installed = true;
		Builtins.installNavigator();
		Builtins.installPromise();
		Builtins.installBuffers();
		Builtins.installTypedArrays();

		// Bitmask namespace globals
		defineFlags("GPUBufferUsage", [
			"MAP_READ" => BUF_MAP_READ,
			"MAP_WRITE" => BUF_MAP_WRITE,
			"COPY_SRC" => BUF_COPY_SRC,
			"COPY_DST" => BUF_COPY_DST,
			"INDEX" => BUF_INDEX,
			"VERTEX" => BUF_VERTEX,
			"UNIFORM" => BUF_UNIFORM,
			"STORAGE" => BUF_STORAGE,
			"INDIRECT" => BUF_INDIRECT,
			"QUERY_RESOLVE" => BUF_QUERY_RESOLVE
		]);
		defineFlags("GPUTextureUsage", [
			"COPY_SRC" => TEX_COPY_SRC,
			"COPY_DST" => TEX_COPY_DST,
			"TEXTURE_BINDING" => TEX_TEXTURE_BINDING,
			"STORAGE_BINDING" => TEX_STORAGE_BINDING,
			"RENDER_ATTACHMENT" => TEX_RENDER_ATTACHMENT
		]);
		defineFlags("GPUShaderStage", [
			"VERTEX" => STAGE_VERTEX,
			"FRAGMENT" => STAGE_FRAGMENT,
			"COMPUTE" => STAGE_COMPUTE
		]);
		defineFlags("GPUMapMode", [
			"READ" => MAP_READ,
			"WRITE" => MAP_WRITE
		]);
		defineFlags("GPUColorWrite", [
			"RED" => COLOR_RED,
			"GREEN" => COLOR_GREEN,
			"BLUE" => COLOR_BLUE,
			"ALPHA" => COLOR_ALPHA,
			"ALL" => COLOR_ALL
		]);

		// GPU
		var gpuProto = iface("GPU", null);
		gpuObj = new JsDom(gpuProto, new GpuEntry());
		attr(proto("Navigator"), "gpu", _ -> gpuObj);
		promiseOp(gpuProto, "requestAdapter", 0, (t, a) -> {
			self(t, GpuEntry);
			return new JsDom(proto("GPUAdapter"), new GpuAdapter());
		});
		op(gpuProto, "getPreferredCanvasFormat", 0, (t, _) -> {
			self(t, GpuEntry);
			return "rgba8unorm";
		});
		attr(gpuProto, "wgslLanguageFeatures", _ -> new JsObject(Builtins.SetProto));

		// GPUAdapter
		var adapterProto = iface("GPUAdapter", null);
		attr(adapterProto, "info", t -> {
			self(t, GpuAdapter);
			var o = new JsObject(Builtins.ObjectProto);
			o.setOwn("vendor", "helder", 0);
			o.setOwn("architecture", "", 0);
			o.setOwn("device", "helder-gfx", 0);
			o.setOwn("description", "Helder Native GPU", 0);
			return o;
		});
		attr(adapterProto, "features", _ -> new JsObject(Builtins.SetProto));
		attr(adapterProto, "limits", _ -> makeLimits());
		attr(adapterProto, "isFallbackAdapter", _ -> false);
		promiseOp(adapterProto, "requestDevice", 0, (t, a) -> {
			self(t, GpuAdapter);
			var dev = new GpuDevice();
			devices.push(dev);
			return new JsDom(proto("GPUDevice"), dev);
		});

		// GPUDevice
		var devProto = iface("GPUDevice", "EventTarget");
		attr(devProto, "label", t -> self(t, GpuDevice).label, (t, v) -> self(t, GpuDevice).label = str(v));
		attr(devProto, "queue", t -> {
			var d = self(t, GpuDevice);
			if (d.queueObj == null) d.queueObj = new JsDom(proto("GPUQueue"), d.queue);
			return d.queueObj;
		});
		attr(devProto, "features", _ -> new JsObject(Builtins.SetProto));
		attr(devProto, "limits", _ -> makeLimits());
		attr(devProto, "lost", t -> {
			var d = self(t, GpuDevice);
			if (d.lostPromise == null) d.lostPromise = new JsPromise(Promises.PromiseProto);
			return d.lostPromise;
		});
		op(devProto, "createBuffer", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			var size = Std.int(num(member(desc, "size")));
			var usage = ulong(member(desc, "usage"));
			var mapped = memberBool(desc, "mappedAtCreation");
			var label = strOrNull(member(desc, "label")) ?? "";
			var buf = d.createBuffer(size, usage, mapped, label);
			return new JsDom(proto("GPUBuffer"), buf);
		});
		op(devProto, "createTexture", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			var ext = parseExtent3D(member(desc, "size"));
			var fmtStr = strOrNull(member(desc, "format")) ?? "rgba8unorm";
			var usage = ulong(member(desc, "usage"));
			var mips = absent(member(desc, "mipLevelCount")) ? 1 : Std.int(num(member(desc, "mipLevelCount")));
			var samples = absent(member(desc, "sampleCount")) ? 1 : Std.int(num(member(desc, "sampleCount")));
			var dim = strOrNull(member(desc, "dimension")) ?? "2d";
			var label = strOrNull(member(desc, "label")) ?? "";
			var tex = d.createTexture(ext.w, ext.h, ext.d, fmtStr, usage, mips, samples, dim, label);
			return new JsDom(proto("GPUTexture"), tex);
		});
		op(devProto, "createSampler", 0, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(arg(a, 0));
			var mag = strOrNull(member(desc, "magFilter")) ?? "nearest";
			var min = strOrNull(member(desc, "minFilter")) ?? "nearest";
			var mip = strOrNull(member(desc, "mipmapFilter")) ?? "nearest";
			var addr = strOrNull(member(desc, "addressModeU")) ?? "clamp-to-edge";
			var label = strOrNull(member(desc, "label")) ?? "";
			var samp = d.createSampler(mag == "linear" || min == "linear" ? Linear : Nearest, mip == "linear" ? Linear : Nearest,
				addr == "repeat" ? Repeat : addr == "mirror-repeat" ? Mirror : Clamp, label);
			return new JsDom(proto("GPUSampler"), samp);
		});
		op(devProto, "createShaderModule", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			var code = str(member(desc, "code"));
			var label = strOrNull(member(desc, "label")) ?? "";
			return new JsDom(proto("GPUShaderModule"), new GpuShaderModule(d, code, label));
		});
		op(devProto, "createBindGroupLayout", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			return new JsDom(proto("GPUBindGroupLayout"), new GpuBindGroupLayout(strOrNull(member(desc, "label")) ?? ""));
		});
		op(devProto, "createPipelineLayout", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			return new JsDom(proto("GPUPipelineLayout"), new GpuPipelineLayout(strOrNull(member(desc, "label")) ?? ""));
		});
		op(devProto, "createBindGroup", 1, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(a[0]);
			var entriesVal = member(desc, "entries");
			var entries = new Map<Int, GpuBindEntry>();
			if (!absent(entriesVal) && entriesVal != null) {
				for (e in sequence(entriesVal)) {
					var ed = dict(e);
					var b = Std.int(num(member(ed, "binding")));
					var res = member(ed, "resource");
					var entry:GpuBindEntry = {buffer: null, offset: 0, size: -1, view: null, sampler: null};
					if (Std.isOfType(res, JsDom)) {
						var tgt = (res : JsDom).target;
						if (Std.isOfType(tgt, GpuTextureView)) entry.view = cast tgt;
						else if (Std.isOfType(tgt, GpuSampler)) entry.sampler = cast tgt;
						else if (Std.isOfType(tgt, GpuBuffer)) entry.buffer = cast tgt;
					} else if (isObject(res)) {
						var bv = member(res, "buffer");
						if (!absent(bv) && bv != null) {
							entry.buffer = of(bv, GpuBuffer, "GPUBuffer");
							var off = member(res, "offset");
							if (!absent(off)) entry.offset = Std.int(num(off));
							var sz = member(res, "size");
							if (!absent(sz)) entry.size = Std.int(num(sz));
						}
					}
					entries.set(b, entry);
				}
			}
			return new JsDom(proto("GPUBindGroup"), new GpuBindGroup(entries, strOrNull(member(desc, "label")) ?? ""));
		});
		op(devProto, "createRenderPipeline", 1, (t, a) -> {
			var d = self(t, GpuDevice);
			return new JsDom(proto("GPURenderPipeline"), buildRenderPipeline(d, dict(a[0])));
		});
		promiseOp(devProto, "createRenderPipelineAsync", 1, (t, a) -> {
			var d = self(t, GpuDevice);
			return new JsDom(proto("GPURenderPipeline"), buildRenderPipeline(d, dict(a[0])));
		});
		op(devProto, "createComputePipeline", 1, (t, a) -> {
			var d = self(t, GpuDevice);
			return new JsDom(proto("GPUComputePipeline"), buildComputePipeline(d, dict(a[0])));
		});
		promiseOp(devProto, "createComputePipelineAsync", 1, (t, a) -> {
			var d = self(t, GpuDevice);
			return new JsDom(proto("GPUComputePipeline"), buildComputePipeline(d, dict(a[0])));
		});
		op(devProto, "createCommandEncoder", 0, (t, a) -> {
			var d = self(t, GpuDevice), desc = dict(arg(a, 0));
			return new JsDom(proto("GPUCommandEncoder"), new GpuCommandEncoder(d, strOrNull(member(desc, "label")) ?? ""));
		});
		op(devProto, "destroy", 0, (t, _) -> {
			var d = self(t, GpuDevice);
			d.destroy();
			devices.remove(d);
			return undef();
		});

		// GPUQueue
		var queueProto = iface("GPUQueue", null);
		op(queueProto, "submit", 1, (t, a) -> {
			var q = self(t, GpuQueue);
			var bufs:Array<GpuCommandBuffer> = [];
			for (item in sequence(a[0])) bufs.push(of(item, GpuCommandBuffer, "GPUCommandBuffer"));
			q.submit(bufs);
			return undef();
		});
		op(queueProto, "writeBuffer", 3, (t, a) -> {
			var q = self(t, GpuQueue);
			var buf = of(a[0], GpuBuffer, "GPUBuffer");
			var bufOffset = Std.int(num(a[1]));
			var slice = extractBytes(a[2]);
			var elemSize = slice.elemSize;
			var dataOffset = a.length > 3 && !absent(a[3]) ? Std.int(num(a[3])) * elemSize : 0;
			var size = a.length > 4 && !absent(a[4]) ? Std.int(num(a[4])) * elemSize : (slice.length - dataOffset);
			q.writeBuffer(buf, bufOffset, slice.bytes, slice.offset + dataOffset, size);
			return undef();
		});
		op(queueProto, "writeTexture", 4, (t, a) -> {
			var q = self(t, GpuQueue);
			var dst = dict(a[0]);
			var tex = of(member(dst, "texture"), GpuTexture, "GPUTexture");
			var slice = extractBytes(a[1]);
			var layout = dict(a[2]);
			var ext = parseExtent3D(a[3]);
			var offset = absent(member(layout, "offset")) ? 0 : Std.int(num(member(layout, "offset")));
			var bpr = absent(member(layout, "bytesPerRow")) ? ext.w * tex.format.texelSize : Std.int(num(member(layout, "bytesPerRow")));
			var originVal = member(dst, "origin");
			var ox = 0, oy = 0;
			if (!absent(originVal) && originVal != null) {
				var o = parseOrigin3D(originVal);
				ox = o.x;
				oy = o.y;
			}
			q.writeTexture(tex, slice.bytes, slice.offset + offset, ox, oy, ext.w, ext.h, bpr);
			return undef();
		});
		promiseOp(queueProto, "onSubmittedWorkDone", 0, (t, _) -> {
			self(t, GpuQueue);
			return undef();
		});

		// GPUBuffer
		var bufProto = iface("GPUBuffer", null);
		attr(bufProto, "size", t -> (self(t, GpuBuffer).size : Float));
		attr(bufProto, "usage", t -> (self(t, GpuBuffer).usage : Float));
		attr(bufProto, "mapState", t -> self(t, GpuBuffer).mapState);
		attr(bufProto, "label", t -> self(t, GpuBuffer).label, (t, v) -> self(t, GpuBuffer).label = str(v));
		op(bufProto, "getMappedRange", 0, (t, a) -> {
			var b = self(t, GpuBuffer);
			var offset = a.length > 0 && !absent(a[0]) ? Std.int(num(a[0])) : 0;
			var size = a.length > 1 && !absent(a[1]) ? Std.int(num(a[1])) : (b.size - offset);
			return b.getMappedRange(offset, size);
		});
		promiseOp(bufProto, "mapAsync", 1, (t, a) -> {
			var b = self(t, GpuBuffer);
			var mode = ulong(a[0]);
			var offset = a.length > 1 && !absent(a[1]) ? Std.int(num(a[1])) : 0;
			var size = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : (b.size - offset);
			b.mapSync(mode, offset, size);
			return undef();
		});
		op(bufProto, "unmap", 0, (t, _) -> {
			self(t, GpuBuffer).unmap();
			return undef();
		});
		op(bufProto, "destroy", 0, (t, _) -> {
			self(t, GpuBuffer).destroy();
			return undef();
		});

		// GPUTexture
		var texProto = iface("GPUTexture", null);
		attr(texProto, "width", t -> (self(t, GpuTexture).width : Float));
		attr(texProto, "height", t -> (self(t, GpuTexture).height : Float));
		attr(texProto, "depthOrArrayLayers", t -> (self(t, GpuTexture).depth : Float));
		attr(texProto, "mipLevelCount", t -> (self(t, GpuTexture).mipLevels : Float));
		attr(texProto, "sampleCount", t -> (self(t, GpuTexture).samples : Float));
		attr(texProto, "dimension", t -> self(t, GpuTexture).dimension);
		attr(texProto, "format", t -> self(t, GpuTexture).formatStr);
		attr(texProto, "usage", t -> (self(t, GpuTexture).usage : Float));
		attr(texProto, "label", t -> self(t, GpuTexture).label, (t, v) -> self(t, GpuTexture).label = str(v));
		op(texProto, "createView", 0, (t, a) -> {
			var tex = self(t, GpuTexture);
			return new JsDom(proto("GPUTextureView"), new GpuTextureView(tex));
		});
		op(texProto, "destroy", 0, (t, _) -> {
			self(t, GpuTexture).destroy();
			return undef();
		});

		// GPUTextureView, GPUSampler, GPUShaderModule, GPUBindGroupLayout, GPUBindGroup, GPUPipelineLayout
		iface("GPUTextureView", null);
		iface("GPUSampler", null);
		var smProto = iface("GPUShaderModule", null);
		attr(smProto, "label", t -> self(t, GpuShaderModule).label, (t, v) -> self(t, GpuShaderModule).label = str(v));
		promiseOp(smProto, "getCompilationInfo", 0, (t, _) -> {
			self(t, GpuShaderModule);
			var info = new JsObject(Builtins.ObjectProto);
			info.setOwn("messages", array([]), 0);
			return info;
		});
		iface("GPUBindGroupLayout", null);
		iface("GPUBindGroup", null);
		iface("GPUPipelineLayout", null);

		var rpProto = iface("GPURenderPipeline", null);
		op(rpProto, "getBindGroupLayout", 1, (t, _) -> {
			self(t, GpuRenderPipeline);
			return new JsDom(proto("GPUBindGroupLayout"), new GpuBindGroupLayout(""));
		});
		var cpProto = iface("GPUComputePipeline", null);
		op(cpProto, "getBindGroupLayout", 1, (t, _) -> {
			self(t, GpuComputePipeline);
			return new JsDom(proto("GPUBindGroupLayout"), new GpuBindGroupLayout(""));
		});

		// GPUCommandEncoder
		var encProto = iface("GPUCommandEncoder", null);
		op(encProto, "beginRenderPass", 1, (t, a) -> {
			var enc = self(t, GpuCommandEncoder), desc = dict(a[0]);
			return new JsDom(proto("GPURenderPassEncoder"), enc.beginRenderPass(desc));
		});
		op(encProto, "beginComputePass", 0, (t, a) -> {
			var enc = self(t, GpuCommandEncoder);
			return new JsDom(proto("GPUComputePassEncoder"), enc.beginComputePass());
		});
		op(encProto, "copyBufferToBuffer", 5, (t, a) -> {
			var enc = self(t, GpuCommandEncoder);
			var src = of(a[0], GpuBuffer, "GPUBuffer");
			var srcOff = Std.int(num(a[1]));
			var dst = of(a[2], GpuBuffer, "GPUBuffer");
			var dstOff = Std.int(num(a[3]));
			var size = Std.int(num(a[4]));
			enc.commands.push(CCopyBuffer(src, srcOff, dst, dstOff, size));
			return undef();
		});
		op(encProto, "copyTextureToBuffer", 3, (t, a) -> {
			var enc = self(t, GpuCommandEncoder);
			var src = dict(a[0]), dst = dict(a[1]), ext = parseExtent3D(a[2]);
			var tex = of(member(src, "texture"), GpuTexture, "GPUTexture");
			var buf = of(member(dst, "buffer"), GpuBuffer, "GPUBuffer");
			var off = absent(member(dst, "offset")) ? 0 : Std.int(num(member(dst, "offset")));
			var bpr = absent(member(dst, "bytesPerRow")) ? ext.w * tex.format.texelSize : Std.int(num(member(dst, "bytesPerRow")));
			var ox = 0, oy = 0;
			var orig = member(src, "origin");
			if (!absent(orig) && orig != null) {
				var o = parseOrigin3D(orig);
				ox = o.x;
				oy = o.y;
			}
			enc.commands.push(CCopyTextureToBuffer(tex, ox, oy, buf, off, bpr, ext.w, ext.h));
			return undef();
		});
		op(encProto, "copyBufferToTexture", 3, (t, a) -> {
			var enc = self(t, GpuCommandEncoder);
			var src = dict(a[0]), dst = dict(a[1]), ext = parseExtent3D(a[2]);
			var buf = of(member(src, "buffer"), GpuBuffer, "GPUBuffer");
			var off = absent(member(src, "offset")) ? 0 : Std.int(num(member(src, "offset")));
			var bpr = absent(member(src, "bytesPerRow")) ? ext.w * 4 : Std.int(num(member(src, "bytesPerRow")));
			var tex = of(member(dst, "texture"), GpuTexture, "GPUTexture");
			var ox = 0, oy = 0;
			var orig = member(dst, "origin");
			if (!absent(orig) && orig != null) {
				var o = parseOrigin3D(orig);
				ox = o.x;
				oy = o.y;
			}
			enc.commands.push(CCopyBufferToTexture(buf, off, bpr, tex, ox, oy, ext.w, ext.h));
			return undef();
		});
		op(encProto, "finish", 0, (t, _) -> {
			var enc = self(t, GpuCommandEncoder);
			return new JsDom(proto("GPUCommandBuffer"), new GpuCommandBuffer(enc.commands.copy()));
		});

		// GPURenderPassEncoder
		var rpeProto = iface("GPURenderPassEncoder", null);
		op(rpeProto, "setPipeline", 1, (t, a) -> {
			self(t, GpuRenderPassEncoder).ops.push(RSetPipeline(of(a[0], GpuRenderPipeline, "GPURenderPipeline")));
			return undef();
		});
		op(rpeProto, "setBindGroup", 2, (t, a) -> {
			var idx = Std.int(num(a[0]));
			var bg = a[1] == null || absent(a[1]) ? null : of(a[1], GpuBindGroup, "GPUBindGroup");
			if (bg != null) self(t, GpuRenderPassEncoder).ops.push(RSetBindGroup(idx, bg));
			return undef();
		});
		op(rpeProto, "setVertexBuffer", 2, (t, a) -> {
			var slot = Std.int(num(a[0]));
			var buf = of(a[1], GpuBuffer, "GPUBuffer");
			var off = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : 0;
			self(t, GpuRenderPassEncoder).ops.push(RSetVertexBuffer(slot, buf, off));
			return undef();
		});
		op(rpeProto, "setIndexBuffer", 2, (t, a) -> {
			var buf = of(a[0], GpuBuffer, "GPUBuffer");
			var fmt:IndexFormat = str(a[1]) == "uint16" ? UInt16 : UInt32;
			var off = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : 0;
			self(t, GpuRenderPassEncoder).ops.push(RSetIndexBuffer(buf, fmt, off));
			return undef();
		});
		op(rpeProto, "setViewport", 6, (t, a) -> undef());
		op(rpeProto, "setScissorRect", 4, (t, a) -> undef());
		op(rpeProto, "draw", 1, (t, a) -> {
			var vc = Std.int(num(a[0]));
			var ic = a.length > 1 && !absent(a[1]) ? Std.int(num(a[1])) : 1;
			var fv = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : 0;
			self(t, GpuRenderPassEncoder).ops.push(RDraw(vc, ic, fv));
			return undef();
		});
		op(rpeProto, "drawIndexed", 1, (t, a) -> {
			var ic = Std.int(num(a[0]));
			var inst = a.length > 1 && !absent(a[1]) ? Std.int(num(a[1])) : 1;
			var fi = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : 0;
			var bv = a.length > 3 && !absent(a[3]) ? Std.int(num(a[3])) : 0;
			self(t, GpuRenderPassEncoder).ops.push(RDrawIndexed(ic, inst, fi, bv));
			return undef();
		});
		op(rpeProto, "end", 0, (t, _) -> {
			self(t, GpuRenderPassEncoder).end();
			return undef();
		});

		// GPUComputePassEncoder
		var cpeProto = iface("GPUComputePassEncoder", null);
		op(cpeProto, "setPipeline", 1, (t, a) -> {
			self(t, GpuComputePassEncoder).ops.push(KSetPipeline(of(a[0], GpuComputePipeline, "GPUComputePipeline")));
			return undef();
		});
		op(cpeProto, "setBindGroup", 2, (t, a) -> {
			var idx = Std.int(num(a[0]));
			var bg = a[1] == null || absent(a[1]) ? null : of(a[1], GpuBindGroup, "GPUBindGroup");
			if (bg != null) self(t, GpuComputePassEncoder).ops.push(KSetBindGroup(idx, bg));
			return undef();
		});
		op(cpeProto, "dispatchWorkgroups", 1, (t, a) -> {
			var x = Std.int(num(a[0]));
			var y = a.length > 1 && !absent(a[1]) ? Std.int(num(a[1])) : 1;
			var z = a.length > 2 && !absent(a[2]) ? Std.int(num(a[2])) : 1;
			self(t, GpuComputePassEncoder).ops.push(KDispatch(x, y, z));
			return undef();
		});
		op(cpeProto, "dispatchWorkgroupsIndirect", 2, (t, a) -> {
			var buf = of(a[0], GpuBuffer, "GPUBuffer");
			var off = Std.int(num(a[1]));
			self(t, GpuComputePassEncoder).ops.push(KDispatchIndirect(buf, off));
			return undef();
		});
		op(cpeProto, "end", 0, (t, _) -> {
			self(t, GpuComputePassEncoder).end();
			return undef();
		});

		iface("GPUCommandBuffer", null);

		// GPUCanvasContext
		var ctxProto = iface("GPUCanvasContext", null);
		attr(ctxProto, "canvas", t -> wrap(self(t, GpuCanvasContext).canvas));
		op(ctxProto, "configure", 1, (t, a) -> {
			var ctx = self(t, GpuCanvasContext), cfg = dict(a[0]);
			var dev = of(member(cfg, "device"), GpuDevice, "GPUDevice");
			var fmt = strOrNull(member(cfg, "format")) ?? "rgba8unorm";
			var alphaMode = strOrNull(member(cfg, "alphaMode")) ?? "opaque";
			ctx.configure(dev, fmt, alphaMode);
			return undef();
		});
		op(ctxProto, "unconfigure", 0, (t, _) -> {
			self(t, GpuCanvasContext).unconfigure();
			return undef();
		});
		op(ctxProto, "getCurrentTexture", 0, (t, _) -> {
			var tex = self(t, GpuCanvasContext).getCurrentTexture();
			return new JsDom(proto("GPUTexture"), tex);
		});

		Builtins.publish();
	}

	// Called from Canvases.hx when canvas.getContext("webgpu") is invoked
	public static function getCanvasContext(el:HTMLCanvasElement):Null<JsDom> {
		setup();
		if (el.pixelCanvas() != null #if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc")) || WebGl.drawsOn(el) #end) return null;
		var context = contextOf(el);
		if (context == null) {
			helder.engine.ui.box.CanvasGpu.enable();
			context = new GpuCanvasContext(el);
			context.object = new JsDom(proto("GPUCanvasContext"), context);
			@:privateAccess el.surface = context;
		}
		return context.object;
	}

	static function contextOf(el:HTMLCanvasElement):Null<GpuCanvasContext>
		return Std.downcast(@:privateAccess el.surface, GpuCanvasContext);

	public static function drawsOn(el:HTMLCanvasElement):Bool
		return contextOf(el) != null;

	// a page left: what its scripts made on the GPU let go
	public static function release() {
		for (d in devices) d.destroy();
		devices.resize(0);
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		WebGl.release();
		#end
	}

	static function defineFlags(name:String, entries:Map<String, Int>) {
		var o = new JsObject(Builtins.ObjectProto);
		for (k => v in entries) o.setOwn(k, (v : Float), Attr.READONLY | Attr.LOCKED);
		Builtins.globals.set(name, o);
	}

	static function makeLimits():JsObject {
		var o = new JsObject(Builtins.ObjectProto);
		o.setOwn("maxTextureDimension1D", 8192.0, 0);
		o.setOwn("maxTextureDimension2D", 8192.0, 0);
		o.setOwn("maxTextureDimension3D", 2048.0, 0);
		o.setOwn("maxTextureArrayLayers", 256.0, 0);
		o.setOwn("maxBindGroups", 4.0, 0);
		o.setOwn("maxBindingsPerBindGroup", 1000.0, 0);
		o.setOwn("maxDynamicUniformBuffersPerPipelineLayout", 8.0, 0);
		o.setOwn("maxDynamicStorageBuffersPerPipelineLayout", 4.0, 0);
		o.setOwn("maxSampledTexturesPerShaderStage", 16.0, 0);
		o.setOwn("maxSamplersPerShaderStage", 16.0, 0);
		o.setOwn("maxStorageBuffersPerShaderStage", 8.0, 0);
		o.setOwn("maxStorageTexturesPerShaderStage", 4.0, 0);
		o.setOwn("maxUniformBuffersPerShaderStage", 12.0, 0);
		o.setOwn("maxUniformBufferBindingSize", 65536.0, 0);
		o.setOwn("maxStorageBufferBindingSize", 134217728.0, 0);
		o.setOwn("maxBufferSize", 268435456.0, 0);
		o.setOwn("maxVertexBuffers", 8.0, 0);
		o.setOwn("maxVertexAttributes", 16.0, 0);
		o.setOwn("maxVertexBufferArrayStride", 2048.0, 0);
		o.setOwn("maxComputeWorkgroupStorageSize", 16384.0, 0);
		o.setOwn("maxComputeInvocationsPerWorkgroup", 256.0, 0);
		o.setOwn("maxComputeWorkgroupSizeX", 256.0, 0);
		o.setOwn("maxComputeWorkgroupSizeY", 256.0, 0);
		o.setOwn("maxComputeWorkgroupSizeZ", 64.0, 0);
		o.setOwn("maxComputeWorkgroupsPerDimension", 65535.0, 0);
		return o;
	}

	static function buildRenderPipeline(d:GpuDevice, desc:Dynamic):GpuRenderPipeline {
		var vDesc = dict(member(desc, "vertex"));
		var vMod = of(member(vDesc, "module"), GpuShaderModule, "GPUShaderModule");
		var vEntry = strOrNull(member(vDesc, "entryPoint"));
		var vTrans = Wgsl.translate(vMod.code, Vertex, vEntry);
		var vShader = d.gfx.createShader({stage: Vertex, code: vTrans.code});

		var fDescVal = member(desc, "fragment");
		var fShader:Null<ShaderModule> = null;
		var fBindings:Array<WgslBinding> = [];
		var colorFormat:TextureFormat = RGBA8;
		var blend:Blend = Opaque;
		if (!absent(fDescVal) && fDescVal != null) {
			var fDesc = dict(fDescVal);
			var fMod = of(member(fDesc, "module"), GpuShaderModule, "GPUShaderModule");
			var fEntry = strOrNull(member(fDesc, "entryPoint"));
			var fTrans = Wgsl.translate(fMod.code, Fragment, fEntry);
			fShader = d.gfx.createShader({stage: Fragment, code: fTrans.code});
			fBindings = fTrans.bindings;
			var targetsVal = member(fDesc, "targets");
			if (!absent(targetsVal) && targetsVal != null) {
				var targets = sequence(targetsVal);
				if (targets.length > 0 && targets[0] != null) {
					var t0 = dict(targets[0]);
					var fs = strOrNull(member(t0, "format"));
					if (fs != null) colorFormat = parseTextureFormat(fs);
					var bv = member(t0, "blend");
					if (!absent(bv) && bv != null) blend = Alpha;
				}
			}
		}

		var layouts:Array<VertexBufferLayout> = [];
		var bufsVal = member(vDesc, "buffers");
		if (!absent(bufsVal) && bufsVal != null) {
			for (b in sequence(bufsVal)) {
				if (b == null || absent(b)) continue;
				var bd = dict(b);
				var stride = Std.int(num(member(bd, "arrayStride")));
				var step:VertexStep = strOrNull(member(bd, "stepMode")) == "instance" ? Instance : Vertex;
				var attrs:Array<VertexAttribute> = [];
				var attrsVal = member(bd, "attributes");
				if (!absent(attrsVal) && attrsVal != null) {
					for (a in sequence(attrsVal)) {
						var ad = dict(a);
						attrs.push({
							location: Std.int(num(member(ad, "shaderLocation"))),
							format: parseVertexFormat(str(member(ad, "format"))),
							offset: Std.int(num(member(ad, "offset")))
						});
					}
				}
				layouts.push({stride: stride, step: step, attributes: attrs});
			}
		}

		var topology:Topology = Triangles;
		var cull:Cull = None;
		var primVal = member(desc, "primitive");
		if (!absent(primVal) && primVal != null) {
			var pd = dict(primVal);
			var ts = strOrNull(member(pd, "topology"));
			if (ts != null) topology = switch ts {
				case "triangle-strip": TriangleStrip;
				case "line-list" | "line-strip": Lines;
				case "point-list": Points;
				case _: Triangles;
			};
			var cs = strOrNull(member(pd, "cullMode"));
			if (cs != null) cull = switch cs {
				case "front": Front;
				case "back": Back;
				case _: None;
			};
		}

		var depthCompare:Compare = Always;
		var depthWrite = false;
		var depthFormat:Null<TextureFormat> = null;
		var dsVal = member(desc, "depthStencil");
		if (!absent(dsVal) && dsVal != null) {
			var ds = dict(dsVal);
			var df = strOrNull(member(ds, "format"));
			if (df != null) depthFormat = parseTextureFormat(df);
			depthWrite = memberBool(ds, "depthWriteEnabled");
			var dc = strOrNull(member(ds, "depthCompare"));
			if (dc != null) depthCompare = parseCompare(dc);
		}

		var pipe = d.gfx.createPipeline({
			vertex: vShader,
			fragment: fShader,
			layout: layouts,
			topology: topology,
			cull: cull,
			blend: blend,
			depthCompare: depthCompare,
			depthWrite: depthWrite,
			colorFormat: colorFormat,
			depthFormat: depthFormat
		});

		// Merge bindings from vertex and fragment stages
		var merged = vTrans.bindings.copy();
		for (fb in fBindings) {
			var found = false;
			for (vb in merged) if (vb.group == fb.group && vb.binding == fb.binding) { found = true; break; }
			if (!found) merged.push(fb);
		}
		return new GpuRenderPipeline(d, pipe, merged);
	}

	static function buildComputePipeline(d:GpuDevice, desc:Dynamic):GpuComputePipeline {
		var cDesc = dict(member(desc, "compute"));
		var cMod = of(member(cDesc, "module"), GpuShaderModule, "GPUShaderModule");
		var cEntry = strOrNull(member(cDesc, "entryPoint"));
		var cTrans = Wgsl.translate(cMod.code, Compute, cEntry);
		var pipe = d.gfx.createComputePipeline({program: cTrans.code});
		return new GpuComputePipeline(d, pipe, cTrans.bindings);
	}

	public static function parseTextureFormat(s:String):TextureFormat {
		return switch s {
			case "rgba8unorm" | "bgra8unorm": RGBA8;
			case "rgba8unorm-srgb" | "bgra8unorm-srgb": RGBA8Srgb;
			case "r8unorm": R8;
			case "rg8unorm": RG8;
			case "rgba16float": RGBA16F;
			case "r32float": R32F;
			case "rgba32float": RGBA32F;
			case "depth16unorm": Depth16;
			case "depth32float" | "depth24plus" | "depth24plus-stencil8": Depth32F;
			case _: RGBA8;
		};
	}

	static function parseVertexFormat(s:String):VertexFormat {
		return switch s {
			case "float32": Float1;
			case "float32x2": Float2;
			case "float32x3": Float3;
			case "float32x4": Float4;
			case "unorm8x4": UByte4Norm;
			case _: Float4;
		};
	}

	static function parseCompare(s:String):Compare {
		return switch s {
			case "never": Never;
			case "less": Less;
			case "equal": Equal;
			case "less-equal": LessEqual;
			case "greater": Greater;
			case "not-equal": NotEqual;
			case "greater-equal": GreaterEqual;
			case _: Always;
		};
	}

	static function parseExtent3D(v:Dynamic):Extent3D {
		if (Std.isOfType(v, JsArray)) {
			var arr = sequence(v);
			return {
				w: arr.length > 0 ? Std.int(num(arr[0])) : 1,
				h: arr.length > 1 ? Std.int(num(arr[1])) : 1,
				d: arr.length > 2 ? Std.int(num(arr[2])) : 1
			};
		}
		var o = dict(v);
		return {
			w: Std.int(num(member(o, "width"))),
			h: absent(member(o, "height")) ? 1 : Std.int(num(member(o, "height"))),
			d: absent(member(o, "depthOrArrayLayers")) ? 1 : Std.int(num(member(o, "depthOrArrayLayers")))
		};
	}

	static function parseOrigin3D(v:Dynamic):{x:Int, y:Int, z:Int} {
		if (Std.isOfType(v, JsArray)) {
			var arr = sequence(v);
			return {
				x: arr.length > 0 ? Std.int(num(arr[0])) : 0,
				y: arr.length > 1 ? Std.int(num(arr[1])) : 0,
				z: arr.length > 2 ? Std.int(num(arr[2])) : 0
			};
		}
		var o = dict(v);
		return {
			x: absent(member(o, "x")) ? 0 : Std.int(num(member(o, "x"))),
			y: absent(member(o, "y")) ? 0 : Std.int(num(member(o, "y"))),
			z: absent(member(o, "z")) ? 0 : Std.int(num(member(o, "z")))
		};
	}

	static function extractBytes(src:Dynamic):{bytes:Bytes, offset:Int, length:Int, elemSize:Int} {
		if (Std.isOfType(src, JsBuffer)) {
			var b:JsBuffer = cast src;
			return {bytes: b.data, offset: 0, length: b.length(), elemSize: 1};
		}
		if (Std.isOfType(src, JsTypedArray)) {
			var ta:JsTypedArray = cast src;
			var w = TypedArrays.WIDTHS[ta.kind];
			return {bytes: ta.buffer.data, offset: ta.offset, length: ta.length() * w, elemSize: w};
		}
		if (Std.isOfType(src, JsDataView)) {
			var dv:JsDataView = cast src;
			return {bytes: dv.buffer.data, offset: dv.offset, length: dv.length(), elemSize: 1};
		}
		return error("TypeError", "Expected ArrayBuffer or ArrayBufferView");
	}
}

// ---- Native backing classes ----

private class GpuEntry {
	public function new() {}
}

private class GpuAdapter {
	public function new() {}
}

@:access(helder.js.Buffers)
class GpuDevice {
	public final gfx:Device;
	// the page's own (the content process's): a canvas is composited without its pixels read back
	public final shared:Bool;
	public final queue:GpuQueue;
	public var queueObj:Null<JsDom> = null;
	public var lostPromise:Null<JsPromise> = null;
	public var label = "";
	public var destroyed(default, null) = false;
	final buffers = new Map<Int, Buffer>();
	final textures = new Map<Int, Texture>();

	public function new() {
		var page = pageDevice();
		shared = page != null;
		#if (helder.os == "linux" && !helder.soft && hxmc.libc != "glibc")
		if (page == null) throw "WebGPU unavailable in static Linux build";
		gfx = page;
		#else
		gfx = page ?? Device.create(Surface.headless(1, 1));
		#end
		queue = new GpuQueue(this);
	}

	// (a window's has frames and a render thread of its own)
	static function pageDevice():Null<Device> {
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		var d = helder.engine.ui.box.UiPainter.lastDevice;
		return d == null || d.surface.kind != Headless || @:privateAccess d.disposed ? null : d;
		#else
		return null;
		#end
	}

	public function createBuffer(size:Int, usage:Int, mappedAtCreation:Bool, label:String):GpuBuffer {
		var gfxUsage:BufferUsage = if (usage & (WebGpu.BUF_STORAGE | WebGpu.BUF_MAP_READ) != 0) Storage
			else if (usage & WebGpu.BUF_INDIRECT != 0) Indirect
			else if (usage & WebGpu.BUF_INDEX != 0) Index
			else if (usage & WebGpu.BUF_VERTEX != 0) Vertex
			else if (usage & WebGpu.BUF_UNIFORM != 0) Uniform
			else Storage;
		var allocSize = size > 0 ? size : 4;
		var handle = gfx.createBuffer({size: allocSize, usage: gfxUsage});
		buffers.set(handle.id(), handle);
		return new GpuBuffer(this, handle, size, usage, mappedAtCreation, label);
	}

	public function createTexture(w:Int, h:Int, d:Int, fmtStr:String, usage:Int, mips:Int, samples:Int, dim:String, label:String):GpuTexture {
		var fmt = WebGpu.parseTextureFormat(fmtStr);
		var handle = gfx.createTexture({
			width: w > 0 ? w : 1,
			height: h > 0 ? h : 1,
			format: fmt,
			mipLevels: mips,
			renderTarget: (usage & WebGpu.TEX_RENDER_ATTACHMENT) != 0,
			storage: (usage & WebGpu.TEX_STORAGE_BINDING) != 0,
			samples: samples,
			layers: d > 1 ? d : null
		});
		textures.set(handle.id(), handle);
		return new GpuTexture(this, handle, w, h, d, fmt, fmtStr, usage, mips, samples, dim, label);
	}

	public function destroyBuffer(b:Buffer)
		if (buffers.remove(b.id())) gfx.destroyBuffer(b);

	public function destroyTexture(t:Texture)
		if (textures.remove(t.id())) gfx.destroyTexture(t);

	public function has(t:Texture):Bool
		return textures.exists(t.id());

	public function createSampler(filter:Filter, mipFilter:Filter, wrap:Wrap, label:String):GpuSampler {
		var handle = gfx.createSampler({filter: filter, mipFilter: mipFilter, wrap: wrap});
		return new GpuSampler(handle, label);
	}

	public function readTexturePixels(tex:GpuTexture):Bytes {
		var px = Bytes.alloc(tex.width * tex.height * 4);
		gfx.frameInto(tex.handle);
		gfx.beginFrame();
		gfx.readPixels(px);
		gfx.endFrame();
		gfx.frameInto(null);
		return px;
	}

	public function destroy() {
		if (destroyed) return;
		destroyed = true;
		if (!shared) gfx.dispose() else {
			for (b in buffers) gfx.destroyBuffer(b);
			for (t in textures) gfx.destroyTexture(t);
		}
		buffers.clear();
		textures.clear();
	}
}

@:access(helder.js.Buffers)
class GpuBuffer {
	public final device:GpuDevice;
	public final handle:Buffer;
	public final size:Int;
	public final usage:Int;
	public var label:String;
	public var mapState:String;
	public final cpuBytes:Bytes;
	public var cpuFresh = false;
	var mappedView:Null<JsBuffer> = null;
	var mappedMode = 0;
	var mappedOffset = 0;
	var mappedSize = 0;
	var destroyed = false;

	public function new(device:GpuDevice, handle:Buffer, size:Int, usage:Int, mappedAtCreation:Bool, label:String) {
		this.device = device;
		this.handle = handle;
		this.size = size;
		this.usage = usage;
		this.label = label;
		this.cpuBytes = Bytes.alloc(size > 0 ? size : 4);
		if (mappedAtCreation) {
			this.mapState = "mapped";
			this.mappedMode = WebGpu.MAP_WRITE;
			this.mappedOffset = 0;
			this.mappedSize = size;
		} else {
			this.mapState = "unmapped";
		}
	}

	public function mapSync(mode:Int, offset:Int, sz:Int) {
		if (mode & WebGpu.MAP_READ != 0 && !cpuFresh && size > 0) {
			device.gfx.readBuffer(handle, 0, cpuBytes, 0, size);
			cpuFresh = true;
		}
		mappedMode = mode;
		mappedOffset = offset;
		mappedSize = sz;
		mapState = "mapped";
	}

	public function getMappedRange(offset:Int, sz:Int):JsBuffer {
		if (mapState != "mapped") error("OperationError", "GPUBuffer is not mapped");
		var slice = (offset == 0 && sz == cpuBytes.length) ? cpuBytes : cpuBytes.sub(offset, sz);
		mappedView = new JsBuffer(Buffers.BufferProto, slice, sz, false);
		mappedOffset = offset;
		mappedSize = sz;
		return mappedView;
	}

	public function unmap() {
		if (mapState != "mapped") return;
		if (mappedView != null && mappedView.data != null) {
			if (mappedMode & WebGpu.MAP_WRITE != 0) {
				if (mappedView.data != cpuBytes) cpuBytes.blit(mappedOffset, mappedView.data, 0, mappedSize);
				if (size > 0) device.gfx.writeBuffer(handle, 0, cpuBytes, 0, size);
			}
			mappedView.data = null; // detach per WebGPU spec
		} else if (mappedMode & WebGpu.MAP_WRITE != 0 && size > 0) {
			device.gfx.writeBuffer(handle, 0, cpuBytes, 0, size);
		}
		mappedView = null;
		mapState = "unmapped";
	}

	public function destroy() {
		if (destroyed) return;
		destroyed = true;
		device.destroyBuffer(handle);
	}
}

class GpuTexture {
	public final device:GpuDevice;
	public final handle:Texture;
	public final width:Int;
	public final height:Int;
	public final depth:Int;
	public final format:TextureFormat;
	public final formatStr:String;
	public final usage:Int;
	public final mipLevels:Int;
	public final samples:Int;
	public final dimension:String;
	public var label:String;
	public var canvasContext:Null<GpuCanvasContext> = null;
	var destroyed = false;

	public function new(device:GpuDevice, handle:Texture, w:Int, h:Int, d:Int, fmt:TextureFormat, fmtStr:String, usage:Int, mips:Int, samples:Int, dim:String, label:String) {
		this.device = device;
		this.handle = handle;
		this.width = w;
		this.height = h;
		this.depth = d;
		this.format = fmt;
		this.formatStr = fmtStr;
		this.usage = usage;
		this.mipLevels = mips;
		this.samples = samples;
		this.dimension = dim;
		this.label = label;
	}

	public function destroy() {
		if (destroyed) return;
		destroyed = true;
		device.destroyTexture(handle);
	}
}

class GpuTextureView {
	public final texture:GpuTexture;
	public function new(texture:GpuTexture) this.texture = texture;
}

class GpuSampler {
	public final handle:Sampler;
	public final label:String;
	public function new(handle:Sampler, label:String) {
		this.handle = handle;
		this.label = label;
	}
}

class GpuShaderModule {
	public final device:GpuDevice;
	public final code:String;
	public var label:String;
	public function new(device:GpuDevice, code:String, label:String) {
		this.device = device;
		this.code = code;
		this.label = label;
	}
}

class GpuBindGroupLayout {
	public final label:String;
	public function new(label:String) this.label = label;
}

class GpuPipelineLayout {
	public final label:String;
	public function new(label:String) this.label = label;
}

@:structInit
class GpuBindEntry {
	public var buffer:Null<GpuBuffer>;
	public var offset:Int;
	public var size:Int;
	public var view:Null<GpuTextureView>;
	public var sampler:Null<GpuSampler>;
}

class GpuBindGroup {
	public final entries:Map<Int, GpuBindEntry>;
	public final label:String;
	public function new(entries:Map<Int, GpuBindEntry>, label:String) {
		this.entries = entries;
		this.label = label;
	}
}

class GpuRenderPipeline {
	public final device:GpuDevice;
	public final handle:Pipeline;
	public final bindings:Array<WgslBinding>;
	public function new(device:GpuDevice, handle:Pipeline, bindings:Array<WgslBinding>) {
		this.device = device;
		this.handle = handle;
		this.bindings = bindings;
	}
}

class GpuComputePipeline {
	public final device:GpuDevice;
	public final handle:ComputePipeline;
	public final bindings:Array<WgslBinding>;
	public function new(device:GpuDevice, handle:ComputePipeline, bindings:Array<WgslBinding>) {
		this.device = device;
		this.handle = handle;
		this.bindings = bindings;
	}
}

private enum RenderOp {
	RSetPipeline(p:GpuRenderPipeline);
	RSetBindGroup(index:Int, bg:GpuBindGroup);
	RSetVertexBuffer(slot:Int, buf:GpuBuffer, offset:Int);
	RSetIndexBuffer(buf:GpuBuffer, fmt:IndexFormat, offset:Int);
	RDraw(vertices:Int, instances:Int, firstVertex:Int);
	RDrawIndexed(count:Int, instances:Int, firstIndex:Int, baseVertex:Int);
}

private enum ComputeOp {
	KSetPipeline(p:GpuComputePipeline);
	KSetBindGroup(index:Int, bg:GpuBindGroup);
	KDispatch(x:Int, y:Int, z:Int);
	KDispatchIndirect(buf:GpuBuffer, offset:Int);
}

private enum GpuCmd {
	CRenderPass(colorTex:GpuTexture, loadOp:LoadOp, clear:Null<Vec4>, depthTex:Null<GpuTexture>, depthLoad:LoadOp, depthClear:Null<Float>, ops:Array<RenderOp>);
	CComputePass(ops:Array<ComputeOp>);
	CCopyBuffer(src:GpuBuffer, srcOffset:Int, dst:GpuBuffer, dstOffset:Int, size:Int);
	CCopyTextureToBuffer(src:GpuTexture, ox:Int, oy:Int, dst:GpuBuffer, dstOffset:Int, bytesPerRow:Int, w:Int, h:Int);
	CCopyBufferToTexture(src:GpuBuffer, srcOffset:Int, bytesPerRow:Int, dst:GpuTexture, ox:Int, oy:Int, w:Int, h:Int);
}

class GpuCommandEncoder {
	public final device:GpuDevice;
	public final label:String;
	public final commands:Array<GpuCmd> = [];

	public function new(device:GpuDevice, label:String) {
		this.device = device;
		this.label = label;
	}

	public function beginRenderPass(desc:Dynamic):GpuRenderPassEncoder {
		var atts = sequence(member(desc, "colorAttachments"));
		if (atts.length == 0) error("OperationError", "beginRenderPass requires at least one colorAttachment");
		var a0 = dict(atts[0]);
		var view = of(member(a0, "view"), GpuTextureView, "GPUTextureView");
		var loadStr = strOrNull(member(a0, "loadOp")) ?? "clear";
		var loadOp:LoadOp = loadStr == "load" ? Load : Clear;
		var clear:Null<Vec4> = null;
		if (loadOp == Clear) {
			var cv = member(a0, "clearValue");
			if (!absent(cv) && cv != null) {
				if (Std.isOfType(cv, JsArray)) {
					var arr = sequence(cv);
					clear = new Vec4(num(arr[0]), num(arr[1]), num(arr[2]), arr.length > 3 ? num(arr[3]) : 1.0);
				} else {
					var co = dict(cv);
					clear = new Vec4(num(member(co, "r")), num(member(co, "g")), num(member(co, "b")), num(member(co, "a")));
				}
			} else {
				clear = new Vec4(0, 0, 0, 0);
			}
		}
		var depthTex:Null<GpuTexture> = null;
		var depthLoad:LoadOp = Clear;
		var depthClear:Null<Float> = null;
		var dsa = member(desc, "depthStencilAttachment");
		if (!absent(dsa) && dsa != null) {
			var ds = dict(dsa);
			depthTex = of(member(ds, "view"), GpuTextureView, "GPUTextureView").texture;
			var dl = strOrNull(member(ds, "depthLoadOp")) ?? "clear";
			depthLoad = dl == "load" ? Load : Clear;
			var dc = member(ds, "depthClearValue");
			depthClear = absent(dc) ? 1.0 : num(dc);
		}
		return new GpuRenderPassEncoder(this, view.texture, loadOp, clear, depthTex, depthLoad, depthClear);
	}

	public function beginComputePass():GpuComputePassEncoder {
		return new GpuComputePassEncoder(this);
	}
}

class GpuRenderPassEncoder {
	final encoder:GpuCommandEncoder;
	final colorTex:GpuTexture;
	final loadOp:LoadOp;
	final clear:Null<Vec4>;
	final depthTex:Null<GpuTexture>;
	final depthLoad:LoadOp;
	final depthClear:Null<Float>;
	public final ops:Array<RenderOp> = [];

	public function new(encoder:GpuCommandEncoder, colorTex:GpuTexture, loadOp:LoadOp, clear:Null<Vec4>, depthTex:Null<GpuTexture>, depthLoad:LoadOp, depthClear:Null<Float>) {
		this.encoder = encoder;
		this.colorTex = colorTex;
		this.loadOp = loadOp;
		this.clear = clear;
		this.depthTex = depthTex;
		this.depthLoad = depthLoad;
		this.depthClear = depthClear;
	}

	public function end() {
		encoder.commands.push(CRenderPass(colorTex, loadOp, clear, depthTex, depthLoad, depthClear, ops));
	}
}

class GpuComputePassEncoder {
	final encoder:GpuCommandEncoder;
	public final ops:Array<ComputeOp> = [];

	public function new(encoder:GpuCommandEncoder) {
		this.encoder = encoder;
	}

	public function end() {
		encoder.commands.push(CComputePass(ops));
	}
}

class GpuCommandBuffer {
	public final commands:Array<GpuCmd>;
	public function new(commands:Array<GpuCmd>) this.commands = commands;
}

class GpuQueue {
	public final device:GpuDevice;

	public function new(device:GpuDevice) {
		this.device = device;
	}

	public function writeBuffer(buf:GpuBuffer, bufOffset:Int, data:Bytes, dataOffset:Int, size:Int) {
		if (size <= 0 || device.destroyed) return;
		buf.cpuBytes.blit(bufOffset, data, dataOffset, size);
		buf.cpuFresh = true;
		device.gfx.writeBuffer(buf.handle, bufOffset, data, dataOffset, size);
	}

	public function writeTexture(tex:GpuTexture, data:Bytes, dataOffset:Int, ox:Int, oy:Int, w:Int, h:Int, bytesPerRow:Int) {
		if (device.destroyed) return;
		var rowBytes = w * tex.format.texelSize;
		if (bytesPerRow == rowBytes) {
			device.gfx.writeTexture(tex.handle, data, ox, oy, w, h, dataOffset);
		} else {
			var packed = Bytes.alloc(rowBytes * h);
			for (y in 0...h) packed.blit(y * rowBytes, data, dataOffset + y * bytesPerRow, rowBytes);
			device.gfx.writeTexture(tex.handle, packed, ox, oy, w, h, 0);
		}
	}

	public function submit(buffers:Array<GpuCommandBuffer>) {
		if (device.destroyed) return;
		var gfx = device.gfx;
		var presented:Array<GpuTexture> = [];

		for (cb in buffers) {
			for (cmd in cb.commands) {
				switch cmd {
					case CRenderPass(colorTex, loadOp, clear, depthTex, depthLoad, depthClear, ops):
						var enc = gfx.beginFrame();
						if (enc != null) {
							var pass:PassDesc = {
								colors: [{texture: colorTex.handle, load: loadOp, clear: clear}],
								depth: depthTex != null ? {texture: depthTex.handle, load: depthLoad, clear: depthClear} : null
							};
							enc.beginPass(pass);
							var curPipe:Null<GpuRenderPipeline> = null;
							var groups = new Map<Int, GpuBindGroup>();
							for (op in ops) {
								switch op {
									case RSetPipeline(p):
										curPipe = p;
										enc.setPipeline(p.handle);
										applyBindings(enc, p.bindings, groups, false);
									case RSetBindGroup(idx, bg):
										groups.set(idx, bg);
										if (curPipe != null) applyBindings(enc, curPipe.bindings, groups, false);
									case RSetVertexBuffer(slot, buf, off):
										enc.setVertexBuffer(slot, buf.handle, off);
									case RSetIndexBuffer(buf, fmt, off):
										enc.setIndexBuffer(buf.handle, fmt, off);
									case RDraw(v, inst, fv):
										enc.draw(v, inst, fv);
									case RDrawIndexed(cnt, inst, fi, bv):
										enc.drawIndexed(cnt, inst, fi, bv);
								}
							}
							enc.endPass();
							gfx.endFrame();
						}
						if (colorTex.canvasContext != null && !presented.contains(colorTex)) presented.push(colorTex);

					case CComputePass(ops):
						var enc = gfx.computeEncoder();
						enc.beginCompute();
						var curPipe:Null<GpuComputePipeline> = null;
						var groups = new Map<Int, GpuBindGroup>();
						for (op in ops) {
							switch op {
								case KSetPipeline(p):
									curPipe = p;
									enc.setComputePipeline(p.handle);
									applyBindings(enc, p.bindings, groups, true);
								case KSetBindGroup(idx, bg):
									groups.set(idx, bg);
									if (curPipe != null) applyBindings(enc, curPipe.bindings, groups, true);
								case KDispatch(x, y, z):
									enc.dispatch(x, y, z);
								case KDispatchIndirect(buf, off):
									enc.dispatchIndirect(buf.handle, off);
							}
						}
						enc.endCompute();
						// Mark storage buffers as needing GPU readback on next mapAsync/copy
						for (_ => bg in groups) {
							for (_ => e in bg.entries) {
								if (e.buffer != null) e.buffer.cpuFresh = false;
							}
						}

					case CCopyBuffer(src, srcOff, dst, dstOff, size):
						if (size > 0) {
							var tmp = Bytes.alloc(size);
							if (src.usage & (WebGpu.BUF_STORAGE | WebGpu.BUF_COPY_SRC) != 0 && !src.cpuFresh) {
								gfx.readBuffer(src.handle, srcOff, tmp, 0, size);
							} else {
								tmp.blit(0, src.cpuBytes, srcOff, size);
							}
							dst.cpuBytes.blit(dstOff, tmp, 0, size);
							dst.cpuFresh = true;
							gfx.writeBuffer(dst.handle, dstOff, tmp, 0, size);
						}

					case CCopyTextureToBuffer(src, ox, oy, dst, dstOff, bpr, w, h):
						var px = device.readTexturePixels(src);
						var rowBytes = w * 4;
						for (y in 0...h) {
							dst.cpuBytes.blit(dstOff + y * bpr, px, ((oy + y) * src.width + ox) * 4, rowBytes);
						}
						dst.cpuFresh = true;
						gfx.writeBuffer(dst.handle, dstOff, dst.cpuBytes, dstOff, bpr * h);

					case CCopyBufferToTexture(src, srcOff, bpr, dst, ox, oy, w, h):
						var data = src.cpuBytes;
						if (!src.cpuFresh && src.size > 0) {
							gfx.readBuffer(src.handle, 0, data, 0, src.size);
							src.cpuFresh = true;
						}
						writeTexture(dst, data, srcOff, ox, oy, w, h, bpr);
				}
			}
		}

		// Present any canvas textures rendered in this submission
		for (t in presented) t.canvasContext.present(t);
	}

	function applyBindings(enc:helder.gfx.Encoder, bindings:Array<WgslBinding>, groups:Map<Int, GpuBindGroup>, isCompute:Bool) {
		// Find default sampler for texture pairing
		var samplersBySlot = new Map<Int, Sampler>();
		var anySampler:Null<Sampler> = null;
		for (b in bindings) {
			if (!b.isSamplerOnly) continue;
			var bg = groups.get(b.group);
			if (bg == null) continue;
			var e = bg.entries.get(b.binding);
			if (e != null && e.sampler != null) {
				samplersBySlot.set(b.slot, e.sampler.handle);
				if (anySampler == null) anySampler = e.sampler.handle;
			}
		}
		for (b in bindings) {
			if (b.isSamplerOnly) continue;
			var bg = groups.get(b.group);
			if (bg == null) continue;
			var e = bg.entries.get(b.binding);
			if (e == null) continue;
			switch b.kind {
				case Uniform:
					if (e.buffer != null) {
						var sz = e.size >= 0 ? e.size : (e.buffer.size - e.offset);
						if (sz > 0) enc.setUniforms(b.slot, e.buffer.cpuBytes, e.offset, sz);
					}
				case Storage | StorageWrite:
					if (e.buffer != null) {
						if (isCompute) enc.setStorage(b.slot, e.buffer.handle);
					}
				case Texture:
					if (e.view != null) {
						var samp = samplersBySlot.get(b.slot) ?? anySampler;
						if (samp == null) samp = device.gfx.createSampler({filter: Linear, wrap: Clamp});
						enc.setTexture(b.slot, e.view.texture.handle, samp);
					}
				case StorageTexture:
					if (e.view != null && isCompute) enc.setStorageTexture(b.slot, e.view.texture.handle);
			}
		}
	}
}

class GpuCanvasContext extends TextureSurface {
	public final canvas:HTMLCanvasElement;
	public var object:JsDom;
	var gpu:Null<GpuDevice> = null;
	var formatStr = "rgba8unorm";
	var currentTex:Null<GpuTexture> = null;
	// (the pixels read back, where the device isn't the page's)
	var pixels:Null<Bitmap> = null;

	public function new(canvas:HTMLCanvasElement) {
		this.canvas = canvas;
	}

	public function configure(device:GpuDevice, formatStr:String, alphaMode:String) {
		drop();
		gpu = device;
		this.formatStr = formatStr;
		opaque = alphaMode == "opaque";
	}

	public function unconfigure() {
		drop();
		gpu = null;
		@:privateAccess canvas.draw();
	}

	function drop() {
		hide();
		pixels = null;
		if (currentTex != null) currentTex.destroy();
		currentTex = null;
	}

	override function sized(w:Int, h:Int)
		drop();

	override function bitmap():Null<Bitmap>
		return pixels;

	public function getCurrentTexture():GpuTexture {
		if (gpu == null) error("InvalidStateError", "GPUCanvasContext is not configured");
		if (currentTex == null) {
			currentTex = gpu.createTexture(canvas.width > 0 ? canvas.width : 1, canvas.height > 0 ? canvas.height : 1, 1, formatStr,
				WebGpu.TEX_RENDER_ATTACHMENT | WebGpu.TEX_COPY_SRC, 1, 1, "2d", "canvas");
			currentTex.canvasContext = this;
		}
		return currentTex;
	}

	public function present(tex:GpuTexture) {
		if (tex != currentTex || !gpu.has(tex.handle)) return;
		show(gpu.gfx, tex.handle, tex.width, tex.height);
		if (!gpu.shared) {
			pixels = read();
			canvas.drawn = false;
		}
		@:privateAccess canvas.draw();
	}
}

@:structInit private class Extent3D {
	public var w:Int;
	public var h:Int;
	public var d:Int;
}
