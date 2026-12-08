package helder.js.dom.gl;

import hxmc.unsafe.*;

// The functions of OpenGL ES 3.0 that WebGL calls and helder.gfx does not
// (GL has the others), with those of two extensions.
@:build(helder.gfx.gl.Loader.build())
@:hxmc.unsafe(gc)
class Es {
	static function glBindAttribLocation(program:Int, index:Int, name:Ptr):Void;
	static function glBlendColor(r:Float32, g:Float32, b:Float32, a:Float32):Void;
	static function glBlendEquationSeparate(rgb:Int, alpha:Int):Void;
	static function glClearBufferfv(buffer:Int, i:Int, value:Ptr):Void;
	static function glClearBufferiv(buffer:Int, i:Int, value:Ptr):Void;
	static function glClearBufferuiv(buffer:Int, i:Int, value:Ptr):Void;
	static function glColorMask(r:Bool, g:Bool, b:Bool, a:Bool):Void;
	static function glDeleteSamplers(n:Int, samplers:Ptr<Int32>):Void;
	static function glDepthRangef(near:Float32, far:Float32):Void;
	static function glDrawBuffers(n:Int, buffers:Ptr<Int32>):Void;
	static function glPolygonOffset(factor:Float32, units:Float32):Void;
	static function glReadBuffer(buffer:Int):Void;
	static function glSamplerParameterf(sampler:Int, pname:Int, param:Float32):Void;
	static function glScissor(x:Int, y:Int, width:Int, height:Int):Void;
	static function glStencilFuncSeparate(face:Int, func:Int, ref:Int, mask:Int):Void;
	static function glStencilMaskSeparate(face:Int, mask:Int):Void;
	static function glStencilOpSeparate(face:Int, fail:Int, depthFail:Int, pass:Int):Void;
	static function glUniform1fv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform2fv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform3fv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform4fv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform1iv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform2iv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform3iv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform4iv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform1uiv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform2uiv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform3uiv(location:Int, count:Int, value:Ptr):Void;
	static function glUniform4uiv(location:Int, count:Int, value:Ptr):Void;
	static function glUniformMatrix2fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix3fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix4fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix2x3fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix2x4fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix3x2fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix3x4fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix4x2fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glUniformMatrix4x3fv(location:Int, count:Int, transpose:Bool, value:Ptr):Void;
	static function glVertexAttrib4fv(index:Int, value:Ptr):Void;
	static function glVertexAttribI4iv(index:Int, value:Ptr):Void;
	static function glVertexAttribI4uiv(index:Int, value:Ptr):Void;
	static function glVertexAttribIPointer(index:Int, size:Int, type:Int, stride:Int, offset:Ptr):Void;
	// ES 3.2's, or EXT_copy_image's
	@:optional static function glCopyImageSubData(src:Int, srcTarget:Int, srcLevel:Int, srcX:Int, srcY:Int, srcZ:Int, dst:Int, dstTarget:Int, dstLevel:Int, dstX:Int, dstY:Int,
		dstZ:Int, w:Int, h:Int, d:Int):Void;
	@:optional static function glCopyImageSubDataEXT(src:Int, srcTarget:Int, srcLevel:Int, srcX:Int, srcY:Int, srcZ:Int, dst:Int, dstTarget:Int, dstLevel:Int, dstX:Int,
		dstY:Int, dstZ:Int, w:Int, h:Int, d:Int):Void;
}
