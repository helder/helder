package helder.gfx.gl;

import hxmc.unsafe.*;

// GL's objects, as GLBackend (apps, a page's WebGPU) and a page's WebGL
// (helder.js.dom.gl.EsGl) make them, in the context that is current.
@:hxmc.unsafe(gc)
class GLDevice {
	final out:Ptr<Int32> = LibC.malloc(4);

	public function new() {}

	public function dispose()
		LibC.free(out);

	// immutable storage, every level, left bound on unit 0 (depth 0: a 2D texture's or a cube's)
	public function texture(target:Int, levels:Int, format:Int, w:Int, h:Int, depth:Int):Int {
		GL.glGenTextures(1, out);
		var t = out.value;
		GL.glActiveTexture(GL.TEXTURE0);
		GL.glBindTexture(target, t);
		if (depth > 0) GL.glTexStorage3D(target, levels, format, w, h, depth) else GL.glTexStorage2D(target, levels, format, w, h);
		return t;
	}

	// (multisampled: drawn into and resolved by a blit, never sampled)
	public function renderbuffer(samples:Int, format:Int, w:Int, h:Int):Int {
		GL.glGenRenderbuffers(1, out);
		var r = out.value;
		GL.glBindRenderbuffer(GL.RENDERBUFFER, r);
		GL.glRenderbufferStorageMultisample(GL.RENDERBUFFER, samples, format, w, h);
		GL.glBindRenderbuffer(GL.RENDERBUFFER, 0);
		return r;
	}

	public function sampler(min:Int, mag:Int, s:Int, t:Int):Int {
		GL.glGenSamplers(1, out);
		var n = out.value;
		GL.glSamplerParameteri(n, GL.TEXTURE_MIN_FILTER, min);
		GL.glSamplerParameteri(n, GL.TEXTURE_MAG_FILTER, mag);
		GL.glSamplerParameteri(n, GL.TEXTURE_WRAP_S, s);
		GL.glSamplerParameteri(n, GL.TEXTURE_WRAP_T, t);
		return n;
	}

	// throws what the compiler says
	public function compile(stage:Int, source:String):Int {
		var s = GL.glCreateShader(stage);
		Arena.scoped(a -> {
			var src:Ptr<Ptr> = a.alloc(8);
			src.value = a.cstring(source);
			GL.glShaderSource(s, 1, src, Ptr.nil());
		});
		GL.glCompileShader(s);
		GL.glGetShaderiv(s, GL.COMPILE_STATUS, out);
		if (out.value != 0) return s;
		var log = infoLog(s, false);
		GL.glDeleteShader(s);
		throw log;
	}

	// a program of the shaders attached; throws what the linker says
	public function link(p:Int) {
		GL.glLinkProgram(p);
		GL.glGetProgramiv(p, GL.LINK_STATUS, out);
		if (out.value != 0) return;
		var log = infoLog(p, true);
		GL.glDeleteProgram(p);
		throw log;
	}

	function infoLog(o:Int, program:Bool):String {
		program ? GL.glGetProgramiv(o, GL.INFO_LOG_LENGTH, out) : GL.glGetShaderiv(o, GL.INFO_LOG_LENGTH, out);
		var n = out.value + 1;
		return Arena.scopedValue(a -> {
			var buf:Ptr<UInt8> = a.alloc(n);
			program ? GL.glGetProgramInfoLog(o, n, Ptr.nil(), buf) : GL.glGetShaderInfoLog(o, n, Ptr.nil(), buf);
			(buf : CString).toString();
		});
	}
}
