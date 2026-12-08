package helder.js.dom.gl;

import haxe.io.Bytes;
import helder.gfx.Device;
import helder.gfx.Texture;
import helder.gfx.d3d11.D3D11;
import helder.gfx.d3d11.D3D11Backend;
import helder.js.dom.GlslEs;
import helder.js.dom.gl.GlDriver;
import helder.platform.windows.Com;
import hxmc.unsafe.*;

using StringTools;

@:hxmc.unsafe(gc)
private class D3dTexture {
	public final texture:Ptr;
	public final kind:GlKind;
	public final format:GlFormat;
	public final width:Int;
	public final height:Int;
	public final levels:Int;
	public final samples:Int;
	public var view = Ptr.nil();
	// a level's and a layer's render target or depth-stencil view
	public final targets = new Map<Int, Ptr>();

	public function new(texture:Ptr, kind:GlKind, format:GlFormat, width:Int, height:Int, levels:Int, samples:Int) {
		this.texture = texture;
		this.kind = kind;
		this.format = format;
		this.width = width;
		this.height = height;
		this.levels = levels;
		this.samples = samples;
	}

	public inline function sub(level:Int, layer:Int):Int
		return kind == Volume ? level : level + layer * levels;

	public function release() {
		for (t in targets) Com.release(t);
		Com.release(view);
		Com.release(texture);
	}
}

@:hxmc.unsafe(gc)
private class D3dBuffer {
	// made when vertices or indices are read from it; a uniform block is copied from data
	public var ptr = Ptr.nil();
	public var data:Null<Bytes> = null;
	public var size = 0;
	public var version = 0;

	public function new() {}
}

@:hxmc.unsafe(gc)
private class D3dProgram {
	public final link:GlslLinkResult;
	public final vertex:Ptr;
	public final code:Ptr;
	public final fragment:Ptr;
	public var points = Ptr.nil();
	public final layouts = new Map<String, Ptr>();

	public function new(link:GlslLinkResult, vertex:Ptr, code:Ptr, fragment:Ptr) {
		this.link = link;
		this.vertex = vertex;
		this.code = code;
		this.fragment = fragment;
	}
}

// a constant buffer, written whole (discarded) when what it holds changes
@:hxmc.unsafe(gc)
private class D3dConstants {
	public var ptr = Ptr.nil();
	public var size = 0;
	public var held:Null<Bytes> = null;
	public var key = "";

	public function new() {}
}

// WebGL on Direct3D 11.1: the page device's immediate context with a state
// of WebGL's own, swapped in by the first call and out by flush or the
// page's next frame. Not here: one stencil reference and mask a face, a
// depth texture's data, integer targets resolved.
@:hxmc.unsafe(gc)
@:access(helder.gfx.d3d11.D3D11Backend)
@:access(helder.gfx.Device)
class D3dGl implements GlDriver {
	public final maxSamples = 4;
	public final anyAttribute = false;
	public final clearsParts = false;

	static var current:Null<D3dGl> = null;

	final page:D3D11Backend;
	final device:Ptr;
	final context:Ptr;
	var context1 = Ptr.nil();
	var state = Ptr.nil();
	var pageState = Ptr.nil();

	final textures:Array<Null<D3dTexture>> = [null];
	final buffers:Array<Null<D3dBuffer>> = [null];
	final programs:Array<Null<D3dProgram>> = [null];
	final queries:Array<Ptr> = [Ptr.nil()];
	final objects = new Map<String, Ptr>();
	final uniforms = new D3dConstants();
	final drawing = new D3dConstants();
	final blocks = [for (_ in 0...24) new D3dConstants()];
	// the attributes that are one value: 16 bytes a location
	final values = Bytes.alloc(256);
	var valueBuffer = Ptr.nil();
	var resolver = Ptr.nil();
	var resolverVertex = Ptr.nil();

	final scratch:Ptr<Ptr> = LibC.malloc(64);
	final ints:Ptr<Int32> = LibC.malloc(64);
	final floats:Ptr<Float32>;
	final mapped:Ptr<D3D11_MAPPED_SUBRESOURCE> = LibC.malloc(16);
	final box:Ptr<D3D11_BOX> = LibC.malloc(24);
	var room = Ptr.nil();
	var roomSize = 0;

	var target:Null<GlTarget> = null;
	final bound = new Map<Int, Ptr>();

	static final debug = Sys.getEnv("HELDER_GL_DEBUG") != null;

	public function new(gfx:Device) {
		page = cast gfx.impl;
		device = page.device;
		context = page.context;
		floats = cast ints;
		scratch.value = Ptr.nil();
		check(IUnknown.QueryInterface(context, IID.ID3D11DeviceContext1, scratch), "ID3D11DeviceContext1");
		context1 = scratch.value;
		check(IUnknown.QueryInterface(device, IID.ID3D11Device1, scratch), "ID3D11Device1");
		var device1 = scratch.value;
		ints.value = ID3D11Device.GetFeatureLevel(device);
		if (ints.value < D3D.FEATURE_LEVEL_11_0) throw "WebGL needs feature level 11_0";
		var hr = ID3D11Device1.CreateDeviceContextState(device1, 0, ints, 1, D3D.SDK_VERSION, IID.ID3D11Device, Ptr.nil(), scratch);
		Com.release(device1);
		check(hr, "CreateDeviceContextState");
		state = scratch.value;
	}

	static function check(hr:Int, what:String)
		if (hr < 0) throw '$what: HRESULT 0x${StringTools.hex(hr, 8)}';

	// ---- whose state the context has

	function use() {
		if (current == this) return;
		leave();
		ID3D11DeviceContext1.SwapDeviceContextState(context1, state, scratch);
		pageState = scratch.value;
		current = this;
		D3D11Backend.guest = leave;
	}

	static function leave() {
		var c = current;
		if (c == null) return;
		current = null;
		D3D11Backend.guest = null;
		// (the textures drawn into let go: the page reads one of them)
		ID3D11DeviceContext.OMSetRenderTargets(c.context, 0, Ptr.nil(), Ptr.nil());
		c.target = null;
		ID3D11DeviceContext1.SwapDeviceContextState(c.context1, c.pageState, c.scratch);
		Com.release(c.scratch.value);
		Com.release(c.pageState);
		c.pageState = Ptr.nil();
	}

	public function flush()
		leave();

	public function finish()
		leave();

	// data's bytes in C's memory
	function copied(data:Bytes, from:Int, n:Int):Ptr {
		if (n > roomSize) {
			LibC.free(room);
			room = LibC.malloc((n : Int64));
			roomSize = n;
		}
		LibC.memcpy(room, BytesPtr.of(data, from, n), (n : Int64));
		return room;
	}

	static function zeros(a:Arena, n:Int):Ptr<Int32> {
		var p:Ptr<Int32> = a.alloc(n);
		LibC.memset(p, 0, (n : Int64));
		return p;
	}

	// ---- textures

	// DXGI_FORMAT (a depth texture's typeless one)
	static function dxgi(f:GlFormat):Int
		return switch f.id {
			case 0x8814: 2;
			case 0x8D70: 3;
			case 0x8D82: 4;
			case 0x881A: 10;
			case 0x8D76: 12;
			case 0x8D88: 14;
			case 0x8230: 16;
			case 0x823C: 17;
			case 0x823B: 18;
			case 0x8CAD: 19;
			case 0x8059: 24;
			case 0x906F: 25;
			case 0x8C3A: 26;
			case 0x8058: 28;
			case 0x8C43: 29;
			case 0x8D7C: 30;
			case 0x8F97: 31;
			case 0x8D8E: 32;
			case 0x822F: 34;
			case 0x823A: 36;
			case 0x8239: 38;
			case 0x8CAC: 39;
			case 0x822E: 41;
			case 0x8236: 42;
			case 0x8235: 43;
			case 0x822B: 49;
			case 0x8238: 50;
			case 0x8F95: 51;
			case 0x8237: 52;
			case 0x822D: 54;
			case 0x8234: 57;
			case 0x8233: 59;
			case 0x8229: 61;
			case 0x8232: 62;
			case 0x8F94: 63;
			case 0x8231: 64;
			case 0x8C3D: 67;
			case _: throw "no such format";
		}

	public function createTexture(kind:GlKind, format:GlFormat, w:Int, h:Int, depth:Int, levels:Int, samples:Int):Int {
		var shared = format.id == 0x8C3D, mips = levels > 1 && !format.depth && !format.integer && !shared;
		var bind = D3D.BIND_SHADER_RESOURCE | (format.depth ? D3D.BIND_DEPTH_STENCIL : shared ? 0 : D3D.BIND_RENDER_TARGET);
		function make(misc:Int):Int
			return Arena.scopedValue(a -> {
				// (D3D11_TEXTURE3D_DESC, D3D11_TEXTURE2D_DESC)
				var d = zeros(a, 44);
				var list = kind == Volume ? [w, h, depth, levels, dxgi(format), 0, bind, 0, misc] : [
					w, h, levels, kind == Cube ? 6 : kind == Layers ? depth : 1, dxgi(format), samples, 0, 0, bind, 0, misc | (kind == Cube ? D3D.RESOURCE_MISC_TEXTURECUBE : 0)
				];
				for (i in 0...list.length) d[i] = list[i];
				kind == Volume ? ID3D11Device.CreateTexture3D(device, d, Ptr.nil(), scratch) : ID3D11Device.CreateTexture2D(device, cast d, Ptr.nil(), scratch);
			});
		var hr = make(mips ? D3D.RESOURCE_MISC_GENERATE_MIPS : 0);
		// (a format the GPU makes no mipmaps of)
		if (hr < 0 && mips) hr = make(0);
		check(hr, 'a $w x $h texture');
		var t = new D3dTexture(scratch.value, kind, format, w, h, levels, samples);
		hr = Arena.scopedValue(a -> {
			var v = zeros(a, 32);
			v[0] = format.id == 0x8CAD ? 21 : format.id == 0x8CAC ? 41 : dxgi(format);
			v[1] = samples > 1 ? 6 : switch kind {
				case Flat: 4;
				case Layers: 5;
				case Volume: 8;
				case Cube: 9;
			}
			v[3] = levels;
			v[5] = depth;
			ID3D11Device.CreateShaderResourceView(device, t.texture, v, scratch);
		});
		if (hr < 0) Com.release(t.texture);
		check(hr, "CreateShaderResourceView");
		t.view = scratch.value;
		textures.push(t);
		return textures.length - 1;
	}

	public function importTexture(t:Texture):Int {
		var p = page.textures[t.id() - 1];
		IUnknown.AddRef(p.texture);
		textures.push(new D3dTexture(p.texture, Flat, GlFormat.of(0x8058), p.info.width, p.info.height, 1, 1));
		return textures.length - 1;
	}

	public function deleteTexture(id:Int) {
		if (textures[id] == null) return;
		if (current == this) unbind();
		textures[id].release();
		textures[id] = null;
	}

	// nothing read, nothing drawn into
	function unbind() {
		var nils = scratch;
		for (i in 0...8) nils[i] = Ptr.nil();
		ID3D11DeviceContext.OMSetRenderTargets(context, 0, Ptr.nil(), Ptr.nil());
		for (i in 0...2) {
			ID3D11DeviceContext.VSSetShaderResources(context, i * 8, 8, nils);
			ID3D11DeviceContext.PSSetShaderResources(context, i * 8, 8, nils);
		}
		bound.clear();
		target = null;
	}

	function setBox(x:Int, y:Int, z:Int, w:Int, h:Int, d:Int) {
		box.value.left = x;
		box.value.top = y;
		box.value.front = z;
		box.value.right = x + w;
		box.value.bottom = y + h;
		box.value.back = z + d;
	}

	public function writeTexture(id:Int, level:Int, x:Int, y:Int, z:Int, w:Int, h:Int, d:Int, data:Bytes) {
		var t = textures[id], row = w * t.format.bytes, p = copied(data, 0, data.length);
		if (t.format.depth) return;
		if (t.kind == Volume) {
			setBox(x, y, z, w, h, d);
			return ID3D11DeviceContext.UpdateSubresource(context, t.texture, level, box, p, row, row * h);
		}
		setBox(x, y, 0, w, h, 1);
		for (i in 0...d) ID3D11DeviceContext.UpdateSubresource(context, t.texture, t.sub(level, z + i), box, p.add(i * row * h), row, 0);
	}

	public function readTexture(a:GlAttachment, x:Int, y:Int, w:Int, h:Int):Bytes {
		var t = textures[a.texture], volume = t.kind == Volume, row = w * t.format.bytes, out = Bytes.alloc(row * h);
		var hr = Arena.scopedValue(m -> {
			var d = zeros(m, 44), f = dxgi(t.format);
			var list = volume ? [w, h, 1, 1, f, D3D.USAGE_STAGING, 0, D3D.CPU_ACCESS_READ] : [w, h, 1, 1, f, 1, 0, D3D.USAGE_STAGING, 0, D3D.CPU_ACCESS_READ];
			for (i in 0...list.length) d[i] = list[i];
			volume ? ID3D11Device.CreateTexture3D(device, d, Ptr.nil(), scratch) : ID3D11Device.CreateTexture2D(device, cast d, Ptr.nil(), scratch);
		});
		check(hr, "a texture read");
		var staging = scratch.value;
		setBox(x, y, volume ? a.layer : 0, w, h, 1);
		ID3D11DeviceContext.CopySubresourceRegion(context, staging, 0, 0, 0, 0, t.texture, t.sub(a.level, a.layer), box);
		hr = ID3D11DeviceContext.Map(context, staging, 0, D3D.MAP_READ, 0, mapped);
		if (hr >= 0) {
			for (i in 0...h) BytesPtr.copyIn(out, i * row, mapped.value.pData.add(i * (mapped.value.RowPitch : Int)), row);
			ID3D11DeviceContext.Unmap(context, staging, 0);
		}
		Com.release(staging);
		check(hr, "Map");
		return out;
	}

	public function copyTexture(from:GlAttachment, x:Int, y:Int, to:GlAttachment, toX:Int, toY:Int, w:Int, h:Int) {
		var a = textures[from.texture], b = textures[to.texture];
		if ((a.kind == Volume) != (b.kind == Volume)) return writeTexture(to.texture, to.level, toX, toY, to.layer, w, h, 1, readTexture(from, x, y, w, h));
		setBox(x, y, a.kind == Volume ? from.layer : 0, w, h, 1);
		// (a depth texture's: whole)
		ID3D11DeviceContext.CopySubresourceRegion(context, b.texture, b.sub(to.level, to.layer), a.format.depth ? 0 : toX, a.format.depth ? 0 : toY,
			b.kind == Volume ? to.layer : 0, a.texture, a.sub(from.level, from.layer), a.format.depth ? Ptr.nil() : box);
	}

	public function resolve(from:GlAttachment, to:GlAttachment, w:Int, h:Int) {
		var a = textures[from.texture], b = textures[to.texture];
		if (a.format.integer) return;
		if (!a.format.depth) return ID3D11DeviceContext.ResolveSubresource(context, b.texture, b.sub(to.level, to.layer), a.texture, 0, dxgi(a.format));
		// (a depth: each pixel's first sample, drawn)
		use();
		if (resolver.isNull()) {
			var v = compile("float4 main(uint i : SV_VertexID) : SV_Position { return float4(float2(i & 1, i >> 1) * 4.0f - 1.0f, 0.0f, 1.0f); }", "vs_5_0");
			check(ID3D11Device.CreateVertexShader(device, ID3DBlob.GetBufferPointer(v), ID3DBlob.GetBufferSize(v), Ptr.nil(), scratch), "CreateVertexShader");
			Com.release(v);
			resolverVertex = scratch.value;
			var p = compile("Texture2DMS<float> t : register(t0);\nfloat main(float4 p : SV_Position) : SV_Depth { return t.Load(int2(p.xy), 0); }", "ps_5_0");
			check(ID3D11Device.CreatePixelShader(device, ID3DBlob.GetBufferPointer(p), ID3DBlob.GetBufferSize(p), Ptr.nil(), scratch), "CreatePixelShader");
			Com.release(p);
			resolver = scratch.value;
		}
		unbind();
		var s = new GlState(), t = new GlTarget([], to, w, h, 1);
		s.viewport = [0, 0, w, h];
		s.depthTest = true;
		s.depthFunc = 0x0207;
		into(t);
		fixed(s, t);
		ID3D11DeviceContext.IASetInputLayout(context, Ptr.nil());
		ID3D11DeviceContext.IASetPrimitiveTopology(context, D3D.TOPOLOGY_TRIANGLELIST);
		ID3D11DeviceContext.VSSetShader(context, resolverVertex, Ptr.nil(), 0);
		ID3D11DeviceContext.GSSetShader(context, Ptr.nil(), Ptr.nil(), 0);
		ID3D11DeviceContext.PSSetShader(context, resolver, Ptr.nil(), 0);
		scratch.value = a.view;
		ID3D11DeviceContext.PSSetShaderResources(context, 0, 1, scratch);
		ID3D11DeviceContext.Draw(context, 3, 0);
		unbind();
	}

	public function generateMips(id:Int)
		ID3D11DeviceContext.GenerateMips(context, textures[id].view);

	// ---- buffers

	public function createBuffer():Int {
		buffers.push(new D3dBuffer());
		return buffers.length - 1;
	}

	public function setBuffer(id:Int, data:Bytes, size:Int, from:Int, to:Int) {
		var b = buffers[id];
		if (!b.ptr.isNull() && b.size == size) {
			setBox(from, 0, 0, to - from, 1, 1);
			ID3D11DeviceContext.UpdateSubresource(context, b.ptr, 0, box, copied(data, from, to - from), 0, 0);
		} else {
			Com.release(b.ptr);
			b.ptr = Ptr.nil();
		}
		b.data = data;
		b.size = size;
		b.version++;
	}

	// vertices or indices
	function native(id:Int):Ptr {
		var b = buffers[id];
		if (b.ptr.isNull()) b.ptr = buffer(b.size, D3D.USAGE_DEFAULT, D3D.BIND_VERTEX_BUFFER | D3D.BIND_INDEX_BUFFER, copied(b.data, 0, b.size));
		return b.ptr;
	}

	function buffer(size:Int, usage:Int, bind:Int, data:Ptr):Ptr {
		check(Arena.scopedValue(a -> {
			var d = a.make(D3D11_BUFFER_DESC), s = a.make(D3D11_SUBRESOURCE_DATA);
			d.value.ByteWidth = size;
			d.value.Usage = usage;
			d.value.BindFlags = bind;
			d.value.CPUAccessFlags = usage == D3D.USAGE_DYNAMIC ? D3D.CPU_ACCESS_WRITE : 0;
			s.value.pSysMem = data;
			ID3D11Device.CreateBuffer(device, d, data.isNull() ? Ptr.nil() : s, scratch);
		}), 'a buffer of $size bytes');
		return scratch.value;
	}

	function fill(to:Ptr, data:Bytes, from:Int, n:Int) {
		check(ID3D11DeviceContext.Map(context, to, 0, D3D.MAP_WRITE_DISCARD, 0, mapped), "Map");
		LibC.memcpy(mapped.value.pData, BytesPtr.of(data, from, n), (n : Int64));
		ID3D11DeviceContext.Unmap(context, to, 0);
	}

	function constants(c:D3dConstants, data:Bytes, from:Int, n:Int) {
		if (c.size < n) {
			Com.release(c.ptr);
			c.size = 256;
			while (c.size < n) c.size *= 2;
			c.ptr = buffer(c.size, D3D.USAGE_DYNAMIC, D3D.BIND_CONSTANT_BUFFER, Ptr.nil());
		}
		fill(c.ptr, data, from, n);
	}

	public function deleteBuffer(id:Int) {
		Com.release(buffers[id].ptr);
		buffers[id] = null;
	}

	// ---- programs

	function compile(source:String, model:String):Ptr {
		scratch[1] = Ptr.nil();
		var hr = Arena.scopedValue(a -> {
			var src = a.cstring(source);
			D3DCompiler.D3DCompile(src, LibC.strlen(src), Ptr.nil(), Ptr.nil(), Ptr.nil(), Mem.cstr("main"), a.cstring(model), 0, 0, scratch, scratch.offset(1));
		});
		var errors = scratch[1], text:Ptr<UInt8> = errors.isNull() ? Ptr.nil() : ID3DBlob.GetBufferPointer(errors);
		var log = errors.isNull() ? "" : (text : CString).toString();
		Com.release(errors);
		if (hr < 0) throw debug ? log + "\n" + source : log;
		return scratch.value;
	}

	public function createProgram(d:GlProgramDesc):Int {
		var v = compile(GlslEmit.emit(d.vertex, d.link, false), "vs_5_0");
		var f = try compile(GlslEmit.emit(d.fragment, d.link, false), "ps_5_0") catch (e:haxe.Exception) {
			Com.release(v);
			throw e;
		}
		check(ID3D11Device.CreateVertexShader(device, ID3DBlob.GetBufferPointer(v), ID3DBlob.GetBufferSize(v), Ptr.nil(), scratch), "CreateVertexShader");
		var vertex = scratch.value;
		check(ID3D11Device.CreatePixelShader(device, ID3DBlob.GetBufferPointer(f), ID3DBlob.GetBufferSize(f), Ptr.nil(), scratch), "CreatePixelShader");
		Com.release(f);
		programs.push(new D3dProgram(d.link, vertex, v, scratch.value));
		return programs.length - 1;
	}

	function pointsOf(p:D3dProgram):Ptr {
		if (p.points.isNull()) {
			var g = compile(GlslEmit.pointShader(p.link.layout), "gs_5_0");
			check(ID3D11Device.CreateGeometryShader(device, ID3DBlob.GetBufferPointer(g), ID3DBlob.GetBufferSize(g), Ptr.nil(), scratch), "CreateGeometryShader");
			Com.release(g);
			p.points = scratch.value;
		}
		return p.points;
	}

	public function deleteProgram(id:Int) {
		var p = programs[id];
		for (o in [p.vertex, p.code, p.fragment, p.points]) Com.release(o);
		for (l in p.layouts) Com.release(l);
		programs[id] = null;
	}

	// ---- targets

	function viewOf(a:GlAttachment):Ptr {
		var t = textures[a.texture], key = a.level << 16 | a.layer, made = t.targets.get(key);
		if (made != null) return made;
		var depth = t.format.depth, single = t.kind == Flat;
		check(Arena.scopedValue(m -> {
			// (a depth-stencil view's flags before the rest)
			var v = zeros(m, 32), k = depth ? 3 : 2;
			v[0] = t.format.id == 0x8CAD ? 20 : t.format.id == 0x8CAC ? 40 : dxgi(t.format);
			v[1] = (t.samples > 1 ? 6 : single ? 4 : t.kind == Volume ? 8 : 5) - (depth ? 1 : 0);
			if (t.samples == 1) v[k] = a.level;
			if (!single) {
				v[k + 1] = a.layer;
				v[k + 2] = 1;
			}
			depth ? ID3D11Device.CreateDepthStencilView(device, t.texture, v, scratch) : ID3D11Device.CreateRenderTargetView(device, t.texture, v, scratch);
		}), "a render target's view");
		t.targets.set(key, scratch.value);
		return scratch.value;
	}

	function into(t:GlTarget) {
		if (target != null && target.same(t)) return;
		unbind();
		var depth = t.depth == null ? Ptr.nil() : viewOf(t.depth), views = [for (c in t.colors) c == null ? Ptr.nil() : viewOf(c)];
		for (i in 0...views.length) scratch[i] = views[i];
		ID3D11DeviceContext.OMSetRenderTargets(context, views.length, scratch, depth);
		target = t;
	}

	public function clear(t:GlTarget, colors:Null<Array<Null<Array<Float>>>>, depth:Null<Float>, stencil:Null<Int>, ?part:GlState) {
		if (colors != null) for (i in 0...t.colors.length) {
			var a = t.colors[i], c = colors[i];
			if (a == null || c == null) continue;
			var v = viewOf(a);
			for (k in 0...4) floats[k] = k == 3 && a.format.noAlpha ? 1 : c[k];
			ID3D11DeviceContext.ClearRenderTargetView(context, v, floats);
		}
		if (t.depth == null) return;
		var flags = (depth != null ? 1 : 0) | (stencil != null && t.depth.format.stencil ? 2 : 0);
		if (flags != 0) ID3D11DeviceContext.ClearDepthStencilView(context, viewOf(t.depth), flags, depth ?? 1.0, stencil == null ? 0 : stencil & 255);
	}

	// ---- draws

	// a state object, made once
	function kept(key:String, make:Arena->Int):Ptr {
		var o = objects.get(key);
		if (o != null) return o;
		check(Arena.scopedValue(make), key);
		objects.set(key, scratch.value);
		return scratch.value;
	}

	static function factor(f:Int, alpha:Bool):Int
		return switch f {
			case 0: 1;
			case 1: 2;
			case 0x0300: alpha ? 5 : 3;
			case 0x0301: alpha ? 6 : 4;
			case 0x0302: 5;
			case 0x0303: 6;
			case 0x0304: 7;
			case 0x0305: 8;
			case 0x0306: alpha ? 7 : 9;
			case 0x0307: alpha ? 8 : 10;
			case 0x0308: alpha ? 2 : 11;
			case 0x8001 | 0x8003: 14;
			case _: 15;
		}

	static function equation(e:Int):Int
		return switch e {
			case 0x800A: 2;
			case 0x800B: 3;
			case 0x8007: 4;
			case 0x8008: 5;
			case _: 1;
		}

	static function stencilOp(op:Int):Int
		return switch op {
			case 0: 2;
			case 0x1E01: 3;
			case 0x1E02: 4;
			case 0x1E03: 5;
			case 0x150A: 6;
			case 0x8507: 7;
			case 0x8508: 8;
			case _: 1;
		}

	function blendOf(s:GlState, t:GlTarget):Ptr
		return kept('blend ${t.formats} ${s.colorMask} ${s.alphaToCoverage} ' + (s.blend ? '${s.srcRgb},${s.dstRgb},${s.srcAlpha},${s.dstAlpha},${s.eqRgb},${s.eqAlpha}' : ""), a -> {
			var d = zeros(a, 264);
			d[0] = s.alphaToCoverage ? 1 : 0;
			d[1] = 1;
			for (i in 0...8) {
				var c = i < t.colors.length ? t.colors[i] : null;
				var list = [
					s.blend && c != null && !c.format.integer ? 1 : 0, factor(s.srcRgb, false), factor(s.dstRgb, false), equation(s.eqRgb), factor(s.srcAlpha, true),
					factor(s.dstAlpha, true), equation(s.eqAlpha), c == null ? 0 : c.format.noAlpha ? s.colorMask & 7 : s.colorMask
				];
				for (k in 0...8) d[2 + i * 8 + k] = list[k];
			}
			ID3D11Device.CreateBlendState(device, cast d, scratch);
		});

	function depthOf(s:GlState, t:GlTarget):Ptr {
		var depth = s.depthTest && t.depth != null, stencil = s.stencilTest && t.depth != null && t.depth.format.stencil;
		function part(f:GlStencil)
			return '${f.func},${f.mask},${f.write},${f.fail},${f.depthFail},${f.pass}';
		return kept("depth " + (depth ? '${s.depthFunc},${s.depthMask}' : "-") + (stencil ? ";" + part(s.front) + ";" + part(s.back) : ""), a -> {
			var d = a.make(D3D11_DEPTH_STENCIL_DESC), f = s.front, b = s.back;
			d.value.DepthEnable = depth ? 1 : 0;
			d.value.DepthWriteMask = depth && s.depthMask ? 1 : 0;
			d.value.DepthFunc = (s.depthFunc & 7) + 1;
			d.value.StencilEnable = stencil ? 1 : 0;
			d.value.StencilReadMask = f.mask & 255;
			d.value.StencilWriteMask = f.write & 255;
			d.value.FrontStencilFailOp = stencilOp(f.fail);
			d.value.FrontStencilDepthFailOp = stencilOp(f.depthFail);
			d.value.FrontStencilPassOp = stencilOp(f.pass);
			d.value.FrontStencilFunc = (f.func & 7) + 1;
			d.value.BackStencilFailOp = stencilOp(b.fail);
			d.value.BackStencilDepthFailOp = stencilOp(b.depthFail);
			d.value.BackStencilPassOp = stencilOp(b.pass);
			d.value.BackStencilFunc = (b.func & 7) + 1;
			ID3D11Device.CreateDepthStencilState(device, d, scratch);
		});
	}

	function rasterOf(s:GlState, t:GlTarget):Ptr {
		var cull = !s.cull ? D3D.CULL_NONE : s.cullMode == 0x0404 ? D3D.CULL_FRONT : D3D.CULL_BACK, ccw = s.frontFace == 0x0900;
		var units = s.polygonOffset ? Math.round(s.offsetUnits) : 0, slope = s.polygonOffset ? s.offsetFactor : 0.0;
		return kept('raster $cull $ccw $units $slope ${t.samples}', a -> {
			var d = a.make(D3D11_RASTERIZER_DESC);
			d.value.FillMode = D3D.FILL_SOLID;
			d.value.CullMode = cull;
			// (drawn upside down)
			d.value.FrontCounterClockwise = ccw ? 1 : 0;
			d.value.DepthBias = units;
			d.value.DepthBiasClamp = 0;
			d.value.SlopeScaledDepthBias = slope;
			d.value.DepthClipEnable = 1;
			d.value.ScissorEnable = 1;
			d.value.MultisampleEnable = t.samples > 1 ? 1 : 0;
			d.value.AntialiasedLineEnable = 0;
			ID3D11Device.CreateRasterizerState(device, d, scratch);
		});
	}

	function samplerOf(s:GlSampler, shadow:Bool):Ptr
		return kept('sampler $shadow ${s.key()}', a -> {
			function wrap(w:Int)
				return w == 0x2901 ? D3D.TEXTURE_ADDRESS_WRAP : w == 0x8370 ? D3D.TEXTURE_ADDRESS_MIRROR : D3D.TEXTURE_ADDRESS_CLAMP;
			var d = a.make(D3D11_SAMPLER_DESC), smooth = s.min & 1 == 1, filter = (smooth ? 0x10 : 0) | (s.mag & 1 == 1 ? 4 : 0) | (s.mipmapped && s.min >= 0x2702 ? 1 : 0);
			d.value.Filter = (s.anisotropy > 1 && smooth ? 0x55 : filter) | (shadow ? 0x80 : 0);
			d.value.AddressU = wrap(s.wrapS);
			d.value.AddressV = wrap(s.wrapT);
			d.value.AddressW = wrap(s.wrapR);
			d.value.MipLODBias = 0;
			d.value.MaxAnisotropy = s.anisotropy > 1 ? Std.int(Math.min(s.anisotropy, 16)) : 1;
			d.value.ComparisonFunc = shadow && s.compare ? (s.compareFunc & 7) + 1 : D3D.COMPARISON_ALWAYS;
			d.value.BorderColor0 = d.value.BorderColor1 = d.value.BorderColor2 = d.value.BorderColor3 = 0;
			d.value.MinLOD = s.mipmapped ? s.minLod : 0;
			d.value.MaxLOD = s.mipmapped ? s.lodEnd : 0;
			ID3D11Device.CreateSamplerState(device, d, scratch);
		});

	// (three components of 8 or 16 bits: four read, the last unused)
	static function vertexFormat(a:GlAttribute):Int {
		var n = a.buffer == 0 ? 4 : a.size, i = n == 3 ? 2 : n == 4 ? 2 : n - 1;
		return switch a.type {
			case 0x1401: (a.normalized ? [61, 49, 28] : [62, 50, 30])[i];
			case 0x1400: (a.normalized ? [63, 51, 31] : [64, 52, 32])[i];
			case 0x1403: (a.normalized ? [56, 35, 11] : [57, 36, 12])[i];
			case 0x1402: (a.normalized ? [58, 37, 13] : [59, 38, 14])[i];
			case 0x140B: [54, 34, 10][i];
			case 0x1404: [43, 18, 8, 4][n - 1];
			case 0x1405: [42, 17, 7, 3][n - 1];
			case 0x1406: [41, 16, 6, 2][n - 1];
			case 0x8368: 24;
			case _: throw "no such vertex format";
		}
	}

	function layoutOf(p:D3dProgram, list:Array<GlAttribute>):Ptr {
		if (list.length == 0) return Ptr.nil();
		var key = [for (a in list) '${a.location}:${vertexFormat(a)},${a.buffer == 0 ? -1 : a.divisor}'].join(";"), made = p.layouts.get(key);
		if (made != null) return made;
		check(Arena.scopedValue(m -> {
			var d:Ptr<D3D11_INPUT_ELEMENT_DESC> = m.alloc(32 * list.length), name = m.cstring("ATTRIBUTE");
			for (i in 0...list.length) {
				var a = list[i], e = d.offset(i);
				e.value.SemanticName = name;
				e.value.SemanticIndex = a.location;
				e.value.Format = vertexFormat(a);
				e.value.InputSlot = a.location;
				e.value.AlignedByteOffset = 0;
				e.value.InputSlotClass = a.buffer != 0 && a.divisor > 0 ? D3D.INPUT_PER_INSTANCE_DATA : D3D.INPUT_PER_VERTEX_DATA;
				e.value.InstanceDataStepRate = a.buffer != 0 ? a.divisor : 0;
			}
			ID3D11Device.CreateInputLayout(device, d, list.length, ID3DBlob.GetBufferPointer(p.code), ID3DBlob.GetBufferSize(p.code), scratch);
		}), "CreateInputLayout");
		p.layouts.set(key, scratch.value);
		return scratch.value;
	}

	function fixed(s:GlState, t:GlTarget) {
		var blend = blendOf(s, t), depth = depthOf(s, t), v = s.viewport, c = s.blendColor;
		ID3D11DeviceContext.RSSetState(context, rasterOf(s, t));
		ID3D11DeviceContext.OMSetDepthStencilState(context, depth, s.front.value());
		var one = s.srcRgb == 0x8003 || s.srcRgb == 0x8004 || s.dstRgb == 0x8003 || s.dstRgb == 0x8004;
		for (i in 0...4) floats[i] = one ? c[3] : c[i];
		ID3D11DeviceContext.OMSetBlendState(context, blend, floats, -1);
		for (i in 0...4) floats[i] = v[i];
		floats[4] = s.near;
		floats[5] = s.far;
		ID3D11DeviceContext.RSSetViewports(context, 1, cast floats);
		var r = [0, 0, t.width, t.height];
		if (s.scissorTest) {
			var k = s.scissor;
			r = [k[0] > 0 ? k[0] : 0, k[1] > 0 ? k[1] : 0, k[0] + k[2] < t.width ? k[0] + k[2] : t.width, k[1] + k[3] < t.height ? k[1] + k[3] : t.height];
			if (r[2] < r[0]) r[2] = r[0];
			if (r[3] < r[1]) r[3] = r[1];
		}
		for (i in 0...4) ints[i] = r[i];
		ID3D11DeviceContext.RSSetScissorRects(context, 1, ints);
	}

	function bind(stage:Int, list:Array<GlslTextureSlot>, from:Array<GlBinding>) {
		for (t in list) for (i in 0...(t.size > 0 ? t.size : 1)) {
			var b = from[t.slot + i], k = t.index + i, view = textures[b.texture].view, s = samplerOf(b.sampler, t.type.endsWith("Shadow"));
			if (bound.get(stage + k) != view) {
				bound.set(stage + k, view);
				scratch.value = view;
				stage == 0 ? ID3D11DeviceContext.VSSetShaderResources(context, k, 1, scratch) : ID3D11DeviceContext.PSSetShaderResources(context, k, 1, scratch);
			}
			scratch.value = s;
			stage == 0 ? ID3D11DeviceContext.VSSetSamplers(context, k, 1, scratch) : ID3D11DeviceContext.PSSetSamplers(context, k, 1, scratch);
		}
	}

	public function draw(d:GlDraw) {
		var p = programs[d.program], s = d.state, l = p.link.layout, points = d.mode == 0;
		if (s.discard || s.viewport[2] <= 0 || s.viewport[3] <= 0) return;
		use();
		var input = layoutOf(p, d.attributes), geometry = points ? pointsOf(p) : Ptr.nil();
		into(d.target);
		fixed(s, d.target);
		ID3D11DeviceContext.IASetInputLayout(context, input);
		ID3D11DeviceContext.IASetPrimitiveTopology(context, d.mode == 0 ? 1 : d.mode);
		ID3D11DeviceContext.VSSetShader(context, p.vertex, Ptr.nil(), 0);
		ID3D11DeviceContext.GSSetShader(context, geometry, Ptr.nil(), 0);
		ID3D11DeviceContext.PSSetShader(context, p.fragment, Ptr.nil(), 0);

		// (b13: the viewport and the first vertex)
		var first = d.index == 0 ? d.first : 0, key = '${s.viewport} $first';
		if (drawing.key != key) {
			drawing.key = key;
			var b = Bytes.alloc(32);
			for (i in 0...4) b.setFloat(i * 4, s.viewport[i]);
			b.setInt32(16, first);
			constants(drawing, b, 0, 32);
		}
		scratch.value = drawing.ptr;
		ID3D11DeviceContext.VSSetConstantBuffers(context, 13, 1, scratch);
		ID3D11DeviceContext.GSSetConstantBuffers(context, 13, 1, scratch);
		if (d.uniforms != null) {
			var n = d.uniforms.length;
			if (uniforms.held == null || uniforms.held.length != n || uniforms.held.compare(d.uniforms) != 0) {
				uniforms.held = d.uniforms.sub(0, n);
				constants(uniforms, d.uniforms, 0, n);
			}
			scratch.value = uniforms.ptr;
			ID3D11DeviceContext.VSSetConstantBuffers(context, 0, 1, scratch);
			ID3D11DeviceContext.PSSetConstantBuffers(context, 0, 1, scratch);
		}
		for (b in l.blocks) {
			var r = d.blocks[b.index], from = buffers[r.buffer], c = blocks[b.index], key = '${r.buffer} ${from.version} ${r.offset} ${r.size}';
			if (c.key != key) {
				c.key = key;
				constants(c, from.data, r.offset, r.size);
			}
			scratch.value = c.ptr;
			if (b.vertexSlot > 0) ID3D11DeviceContext.VSSetConstantBuffers(context, b.vertexSlot, 1, scratch);
			if (b.fragmentSlot > 0) ID3D11DeviceContext.PSSetConstantBuffers(context, b.fragmentSlot, 1, scratch);
		}
		attributes(d.attributes);
		bind(0, l.vertexTextures, d.textures);
		bind(32, l.fragmentTextures, d.textures);

		if (d.index == 0) return ID3D11DeviceContext.DrawInstanced(context, d.count, d.instances, d.first, 0);
		ID3D11DeviceContext.IASetIndexBuffer(context, native(d.index), d.wide ? D3D.FORMAT_R32_UINT : D3D.FORMAT_R16_UINT, d.indexOffset);
		ID3D11DeviceContext.DrawIndexedInstanced(context, d.count, d.instances, 0, 0, 0);
	}

	function attributes(list:Array<GlAttribute>) {
		var changed = valueBuffer.isNull();
		for (a in list) if (a.buffer == 0) for (i in 0...4) {
			var at = a.location * 16 + i * 4, v = a.value.getInt32(i * 4);
			if (values.getInt32(at) == v) continue;
			values.setInt32(at, v);
			changed = true;
		}
		if (valueBuffer.isNull()) valueBuffer = buffer(256, D3D.USAGE_DYNAMIC, D3D.BIND_VERTEX_BUFFER, Ptr.nil());
		if (changed) fill(valueBuffer, values, 0, 256);
		for (a in list) {
			var b = a.buffer == 0 ? valueBuffer : native(a.buffer);
			scratch.value = b;
			ints[0] = a.buffer == 0 ? 0 : a.stride;
			ints[1] = a.buffer == 0 ? a.location * 16 : a.offset;
			ID3D11DeviceContext.IASetVertexBuffers(context, a.location, 1, scratch, ints, ints.offset(1));
		}
	}

	// ---- occlusion queries

	public function beginQuery():Int {
		// (D3D11_QUERY_OCCLUSION_PREDICATE)
		ints[0] = 5;
		ints[1] = 0;
		check(ID3D11Device.CreateQuery(device, ints, scratch), "CreateQuery");
		queries.push(scratch.value);
		ID3D11DeviceContext.Begin(context, scratch.value);
		return queries.length - 1;
	}

	public function endQuery(id:Int)
		ID3D11DeviceContext.End(context, queries[id]);

	public function queryResult(id:Int):Int
		return ID3D11DeviceContext.GetData(context, queries[id], ints, 4, 0) != 0 ? -1 : ints.value != 0 ? 1 : 0;

	public function deleteQuery(id:Int) {
		Com.release(queries[id]);
		queries[id] = Ptr.nil();
	}

	public function dispose() {
		if (current == this) leave();
		for (i in 1...programs.length) if (programs[i] != null) deleteProgram(i);
		for (i in 1...buffers.length) if (buffers[i] != null) deleteBuffer(i);
		for (t in textures) if (t != null) t.release();
		for (q in queries) Com.release(q);
		for (o in objects) Com.release(o);
		for (c in blocks.concat([uniforms, drawing])) Com.release(c.ptr);
		for (o in [valueBuffer, resolver, resolverVertex, state, context1]) Com.release(o);
		LibC.free(room);
		LibC.free(scratch);
		LibC.free(ints);
		LibC.free(mapped);
		LibC.free(box);
	}
}
