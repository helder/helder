package helder.gfx.d3d11;

import helder.gfx.d3d11.D3D11;
import helder.platform.windows.Com;
import hxmc.unsafe.*;

// Direct3D 11's resources and states, as D3D11Backend (apps, a page's
// WebGPU) and a page's WebGL (helder.js.dom.gl.D3dGl) make them: what is
// made is the caller's to release.
@:hxmc.unsafe(gc)
class D3DDevice {
	public final ptr:Ptr;

	// what is made, and a compiler's errors
	final out:Ptr<Ptr> = LibC.malloc(16);

	public function new(ptr:Ptr)
		this.ptr = ptr;

	public function dispose()
		LibC.free(out);

	function made(hr:Int, what:String):Ptr {
		if (hr < 0) throw "helder.gfx: " + what + " failed: HRESULT 0x" + StringTools.hex(hr, 8);
		return out.value;
	}

	// (data: nil, or size bytes of C's memory)
	public function buffer(size:Int, usage:Int, bind:Int, misc:Int, data:Ptr):Ptr
		return made(Arena.scopedValue(a -> {
			var d = a.make(D3D11_BUFFER_DESC), init:Ptr<D3D11_SUBRESOURCE_DATA> = Ptr.nil();
			d.value.ByteWidth = size;
			d.value.Usage = usage;
			d.value.BindFlags = bind;
			d.value.CPUAccessFlags = usage == D3D.USAGE_DYNAMIC ? D3D.CPU_ACCESS_WRITE : usage == D3D.USAGE_STAGING ? D3D.CPU_ACCESS_READ : 0;
			d.value.MiscFlags = misc;
			if (!data.isNull()) {
				init = a.make(D3D11_SUBRESOURCE_DATA);
				init.value.pSysMem = data;
			}
			ID3D11Device.CreateBuffer(ptr, d, init, out);
		}), "CreateBuffer (" + size + " bytes)");

	public function sampler(filter:Int, u:Int, v:Int, w:Int, anisotropy:Int, compare:Int, minLod:Float, maxLod:Float):Ptr
		return made(Arena.scopedValue(a -> {
			var s = a.make(D3D11_SAMPLER_DESC);
			s.value.Filter = filter;
			s.value.AddressU = u;
			s.value.AddressV = v;
			s.value.AddressW = w;
			s.value.MipLODBias = 0;
			s.value.MaxAnisotropy = anisotropy;
			s.value.ComparisonFunc = compare;
			s.value.BorderColor0 = 0;
			s.value.BorderColor1 = 0;
			s.value.BorderColor2 = 0;
			s.value.BorderColor3 = 0;
			s.value.MinLOD = minLod;
			s.value.MaxLOD = maxLod;
			ID3D11Device.CreateSamplerState(ptr, s, out);
		}), "CreateSamplerState");

	public function rasterizer(cull:Int, counterClockwise:Bool, bias:Int, slope:Float, scissor:Bool, multisampled:Bool):Ptr
		return made(Arena.scopedValue(a -> {
			var r = a.make(D3D11_RASTERIZER_DESC);
			r.value.FillMode = D3D.FILL_SOLID;
			r.value.CullMode = cull;
			r.value.FrontCounterClockwise = counterClockwise ? 1 : 0;
			r.value.DepthBias = bias;
			r.value.DepthBiasClamp = 0;
			r.value.SlopeScaledDepthBias = slope;
			r.value.DepthClipEnable = 1;
			r.value.ScissorEnable = scissor ? 1 : 0;
			r.value.MultisampleEnable = multisampled ? 1 : 0;
			r.value.AntialiasedLineEnable = 0;
			ID3D11Device.CreateRasterizerState(ptr, r, out);
		}), "CreateRasterizerState");

	// the blob of HLSL source's main, for a model (vs_5_0 ...); throws what the compiler says
	public function compile(source:String, model:String):Ptr {
		out.offset(1).value = Ptr.nil();
		var hr = Arena.scopedValue(a -> {
			var src = a.cstring(source);
			D3DCompiler.D3DCompile(src, LibC.strlen(src), Ptr.nil(), Ptr.nil(), Ptr.nil(), Mem.cstr("main"), a.cstring(model), 0, 0, out, out.offset(1));
		});
		var errors = out.offset(1).value;
		var text:Ptr<UInt8> = errors.isNull() ? Ptr.nil() : ID3DBlob.GetBufferPointer(errors);
		var log = errors.isNull() ? "" : (text : CString).toString();
		Com.release(errors);
		if (hr < 0) throw "HRESULT 0x" + StringTools.hex(hr, 8) + "\n" + log;
		return out.value;
	}
}
