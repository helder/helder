package helder.gfx.metal;

import helder.gfx.metal.Metal;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;

// Metal's resources and states, as MetalBackend (apps, a page's WebGPU) and
// a page's WebGL (helder.js.dom.gl.MetalGl) make them, in MTL's numbers:
// what is made is the caller's to release.
@:hxmc.unsafe(gc)
class MetalDevice {
	public final ptr:Ptr;

	// native memory: an out-parameter, the structs passed by value
	final error:Ptr<Ptr> = LibC.malloc(8);
	final from:Ptr<MTLOrigin> = LibC.malloc(24);
	final size:Ptr<MTLSize> = LibC.malloc(24);

	public function new(ptr:Ptr)
		this.ptr = ptr;

	public function dispose() {
		LibC.free(error);
		LibC.free(from);
		LibC.free(size);
	}

	// a new instance of a class ([[cls alloc] init]: owned, not autoreleased)
	public static inline function make(cls:String):Ptr
		return Msg.id(Msg.id(ObjC.cls(cls), ObjC.sel("alloc")), ObjC.sel("init"));

	public static inline function at(list:Ptr, i:Int):Ptr
		return Msg.idInt(list, ObjC.sel("objectAtIndexedSubscript:"), i);

	// an NSError's description
	public static function describe(error:Ptr):String
		return error.isNull() ? "(no error)" : ObjC.string(Msg.id(error, ObjC.sel("localizedDescription")));

	// shared memory of n bytes, data's from its start (null: as it comes)
	public function buffer(n:Int, ?data:haxe.io.Bytes):Ptr {
		var b = Msg.idIntInt(ptr, ObjC.sel("newBufferWithLength:options:"), n, MTL.ResourceStorageModeShared);
		if (b.isNull()) throw "helder.gfx: cannot create a buffer of " + n + " bytes";
		// (a fast call: the Bytes cannot move during it)
		if (data != null) {
			var k = n < data.length ? n : data.length;
			LibC.memcpy(Msg.id(b, ObjC.sel("contents")), BytesPtr.of(data, 0, k), (k : Int64));
		}
		return b;
	}

	// one level, one sample, flat, in the memory the GPU and the CPU share, until the caller says otherwise
	public static function textureDesc(format:Int, w:Int, h:Int, usage:Int):Ptr {
		var d = make("MTLTextureDescriptor");
		Msg.vInt(d, ObjC.sel("setPixelFormat:"), format);
		Msg.vInt(d, ObjC.sel("setWidth:"), w);
		Msg.vInt(d, ObjC.sel("setHeight:"), h);
		Msg.vInt(d, ObjC.sel("setUsage:"), usage);
		return d;
	}

	public static inline function gpuOnly(desc:Ptr)
		Msg.vInt(desc, ObjC.sel("setStorageMode:"), MTL.StorageModePrivate);

	public static function multisampled(desc:Ptr, samples:Int) {
		Msg.vInt(desc, ObjC.sel("setTextureType:"), MTL.TextureType2DMultisample);
		Msg.vInt(desc, ObjC.sel("setSampleCount:"), samples);
	}

	// (desc released)
	public function texture(desc:Ptr, w:Int, h:Int):Ptr {
		var t = Msg.idPtr(ptr, ObjC.sel("newTextureWithDescriptor:"), desc);
		Runtime.objc_release(desc);
		if (t.isNull()) throw "helder.gfx: cannot create a " + w + "x" + h + " texture";
		return t;
	}

	public static function samplerDesc(min:Int, mag:Int, mip:Int, s:Int, t:Int):Ptr {
		var d = make("MTLSamplerDescriptor");
		Msg.vInt(d, ObjC.sel("setMinFilter:"), min);
		Msg.vInt(d, ObjC.sel("setMagFilter:"), mag);
		Msg.vInt(d, ObjC.sel("setMipFilter:"), mip);
		Msg.vInt(d, ObjC.sel("setSAddressMode:"), s);
		Msg.vInt(d, ObjC.sel("setTAddressMode:"), t);
		return d;
	}

	// (desc released)
	public function sampler(desc:Ptr):Ptr {
		var s = Msg.idPtr(ptr, ObjC.sel("newSamplerStateWithDescriptor:"), desc);
		Runtime.objc_release(desc);
		if (s.isNull()) throw "helder.gfx: cannot create a sampler";
		return s;
	}

	public static function depthDesc(compare:Int, write:Bool):Ptr {
		var d = make("MTLDepthStencilDescriptor");
		Msg.vInt(d, ObjC.sel("setDepthCompareFunction:"), compare);
		Msg.vBool(d, ObjC.sel("setDepthWriteEnabled:"), write);
		return d;
	}

	// (desc released)
	public function depth(desc:Ptr):Ptr {
		var s = Msg.idPtr(ptr, ObjC.sel("newDepthStencilStateWithDescriptor:"), desc);
		Runtime.objc_release(desc);
		return s;
	}

	// the function main0 of MSL source, which keeps its library; throws what the compiler says
	public function compile(source:String):Ptr {
		var pool = Runtime.objc_autoreleasePoolPush();
		var src = ObjC.str(source);
		error.value = Ptr.nil();
		var lib = Msg.idPtrPtrPtr(ptr, ObjC.sel("newLibraryWithSource:options:error:"), src, Ptr.nil(), error);
		ObjC.release(src);
		var log = lib.isNull() ? describe(error.value) : null, fn = Ptr.nil();
		if (!lib.isNull()) {
			var name = ObjC.str("main0");
			fn = Msg.idPtr(lib, ObjC.sel("newFunctionWithName:"), name);
			ObjC.release(name);
			Runtime.objc_release(lib);
		}
		Runtime.objc_autoreleasePoolPop(pool);
		if (log != null) throw log;
		if (fn.isNull()) throw "no function main0";
		return fn;
	}

	// a colour attachment's blending
	public static function blend(to:Ptr, src:Int, dst:Int, op:Int, srcAlpha:Int, dstAlpha:Int, opAlpha:Int) {
		Msg.vBool(to, ObjC.sel("setBlendingEnabled:"), true);
		Msg.vInt(to, ObjC.sel("setSourceRGBBlendFactor:"), src);
		Msg.vInt(to, ObjC.sel("setDestinationRGBBlendFactor:"), dst);
		Msg.vInt(to, ObjC.sel("setRgbBlendOperation:"), op);
		Msg.vInt(to, ObjC.sel("setSourceAlphaBlendFactor:"), srcAlpha);
		Msg.vInt(to, ObjC.sel("setDestinationAlphaBlendFactor:"), dstAlpha);
		Msg.vInt(to, ObjC.sel("setAlphaBlendOperation:"), opAlpha);
	}

	// a vertex descriptor's attribute
	public static function attribute(vertex:Ptr, location:Int, format:Int, offset:Int, buffer:Int) {
		var a = at(Msg.id(vertex, ObjC.sel("attributes")), location);
		Msg.vInt(a, ObjC.sel("setFormat:"), format);
		Msg.vInt(a, ObjC.sel("setOffset:"), offset);
		Msg.vInt(a, ObjC.sel("setBufferIndex:"), buffer);
	}

	// the pipeline of a render pipeline descriptor and its vertex descriptor (both released); throws what the linker says
	public function pipeline(desc:Ptr, vertex:Ptr):Ptr {
		var pool = Runtime.objc_autoreleasePoolPush();
		Msg.vPtr(desc, ObjC.sel("setVertexDescriptor:"), vertex);
		error.value = Ptr.nil();
		var state = Msg.idPtrPtr(ptr, ObjC.sel("newRenderPipelineStateWithDescriptor:error:"), desc, error);
		var log = state.isNull() ? describe(error.value) : null;
		Runtime.objc_release(vertex);
		Runtime.objc_release(desc);
		Runtime.objc_autoreleasePoolPop(pool);
		if (log != null) throw log;
		return state;
	}

	// texels into a buffer's start, rows tightly packed, by a blit encoder
	public function copyOut(blit:Ptr, texture:Ptr, slice:Int, level:Int, x:Int, y:Int, z:Int, w:Int, h:Int, to:Ptr, row:Int) {
		from.value.x = x;
		from.value.y = y;
		from.value.z = z;
		size.value.width = w;
		size.value.height = h;
		size.value.depth = 1;
		Msg.vCopy(blit, ObjC.sel("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:"),
			texture, slice, level, from.value, size.value, to, 0, row, row * h);
	}
}
