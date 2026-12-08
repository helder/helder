package helder.js.dom;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.math.Vec4;
import helder.engine.dom.HTMLCanvasElement;
import helder.engine.dom.canvas.Canvas;
import helder.engine.dom.canvas.Image;
import helder.engine.dom.canvas.ImageData;
import helder.engine.ui.box.TextureSurface;
import helder.gfx.Backend;
import helder.gfx.Blend;
import helder.gfx.Buffer;
import helder.gfx.BufferUsage;
import helder.gfx.Compare;
import helder.gfx.Cull;
import helder.gfx.Device;
import helder.gfx.Filter;
import helder.gfx.IndexFormat;
import helder.gfx.LoadOp;
import helder.gfx.PassDesc;
import helder.gfx.Pipeline;
import helder.gfx.Sampler;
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
import helder.js.Buffers.JsBuffer;
import helder.js.Buffers.JsDataView;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.GlslEs.GlslAttribInfo;
import helder.js.dom.GlslEs.GlslLinkResult;
import helder.js.dom.GlslEs.GlslParsed;
import helder.js.dom.GlslEs.GlslUniformInfo;

// WebGL 1.0 (canvas.getContext("webgl") / "experimental-webgl") on helder/gfx + TextureSurface.
@:access(helder.js.Builtins)
@:access(helder.js.Buffers)
class WebGl {
	// Frequently checked GL enum constants
	public static inline var DEPTH_BUFFER_BIT = 0x0100;
	public static inline var STENCIL_BUFFER_BIT = 0x0400;
	public static inline var COLOR_BUFFER_BIT = 0x4000;

	public static inline var POINTS = 0x0000;
	public static inline var LINES = 0x0001;
	public static inline var LINE_LOOP = 0x0002;
	public static inline var LINE_STRIP = 0x0003;
	public static inline var TRIANGLES = 0x0004;
	public static inline var TRIANGLE_STRIP = 0x0005;
	public static inline var TRIANGLE_FAN = 0x0006;

	public static inline var ZERO = 0;
	public static inline var ONE = 1;
	public static inline var SRC_COLOR = 0x0300;
	public static inline var ONE_MINUS_SRC_COLOR = 0x0301;
	public static inline var SRC_ALPHA = 0x0302;
	public static inline var ONE_MINUS_SRC_ALPHA = 0x0303;
	public static inline var DST_ALPHA = 0x0304;
	public static inline var ONE_MINUS_DST_ALPHA = 0x0305;
	public static inline var DST_COLOR = 0x0306;
	public static inline var ONE_MINUS_DST_COLOR = 0x0307;
	public static inline var SRC_ALPHA_SATURATE = 0x0308;

	public static inline var FUNC_ADD = 0x8006;
	public static inline var FRONT = 0x0404;
	public static inline var BACK = 0x0405;
	public static inline var FRONT_AND_BACK = 0x0408;

	public static inline var CULL_FACE = 0x0B44;
	public static inline var BLEND = 0x0BE2;
	public static inline var DITHER = 0x0BD0;
	public static inline var STENCIL_TEST = 0x0B90;
	public static inline var DEPTH_TEST = 0x0B71;
	public static inline var SCISSOR_TEST = 0x0C11;
	public static inline var POLYGON_OFFSET_FILL = 0x8037;

	public static inline var NO_ERROR = 0;
	public static inline var INVALID_ENUM = 0x0500;
	public static inline var INVALID_VALUE = 0x0501;
	public static inline var INVALID_OPERATION = 0x0502;
	public static inline var OUT_OF_MEMORY = 0x0505;
	public static inline var INVALID_FRAMEBUFFER_OPERATION = 0x0506;

	public static inline var CW = 0x0900;
	public static inline var CCW = 0x0901;

	public static inline var NEVER = 0x0200;
	public static inline var LESS = 0x0201;
	public static inline var EQUAL = 0x0202;
	public static inline var LEQUAL = 0x0203;
	public static inline var GREATER = 0x0204;
	public static inline var NOTEQUAL = 0x0205;
	public static inline var GEQUAL = 0x0206;
	public static inline var ALWAYS = 0x0207;

	public static inline var BYTE = 0x1400;
	public static inline var UNSIGNED_BYTE = 0x1401;
	public static inline var SHORT = 0x1402;
	public static inline var UNSIGNED_SHORT = 0x1403;
	public static inline var INT = 0x1404;
	public static inline var UNSIGNED_INT = 0x1405;
	public static inline var FLOAT = 0x1406;

	public static inline var DEPTH_COMPONENT = 0x1902;
	public static inline var ALPHA = 0x1906;
	public static inline var RGB = 0x1907;
	public static inline var RGBA = 0x1908;
	public static inline var LUMINANCE = 0x1909;
	public static inline var LUMINANCE_ALPHA = 0x190A;
	public static inline var UNSIGNED_SHORT_4_4_4_4 = 0x8033;
	public static inline var UNSIGNED_SHORT_5_5_5_1 = 0x8034;
	public static inline var UNSIGNED_SHORT_5_6_5 = 0x8363;

	public static inline var FRAGMENT_SHADER = 0x8B30;
	public static inline var VERTEX_SHADER = 0x8B31;
	public static inline var SHADER_TYPE = 0x8B4F;
	public static inline var DELETE_STATUS = 0x8B80;
	public static inline var COMPILE_STATUS = 0x8B81;
	public static inline var LINK_STATUS = 0x8B82;
	public static inline var VALIDATE_STATUS = 0x8B83;
	public static inline var ATTACHED_SHADERS = 0x8B85;
	public static inline var ACTIVE_UNIFORMS = 0x8B86;
	public static inline var ACTIVE_ATTRIBUTES = 0x8B89;

	public static inline var ARRAY_BUFFER = 0x8892;
	public static inline var ELEMENT_ARRAY_BUFFER = 0x8893;
	public static inline var STATIC_DRAW = 0x88E4;
	public static inline var STREAM_DRAW = 0x88E0;
	public static inline var DYNAMIC_DRAW = 0x88E8;
	public static inline var BUFFER_SIZE = 0x8764;
	public static inline var BUFFER_USAGE = 0x8765;

	public static inline var TEXTURE_2D = 0x0DE1;
	public static inline var TEXTURE_CUBE_MAP = 0x8513;
	public static inline var TEXTURE_CUBE_MAP_POSITIVE_X = 0x8515;
	public static inline var TEXTURE_CUBE_MAP_NEGATIVE_Z = 0x851A;
	public static inline var TEXTURE0 = 0x84C0;
	public static inline var NEAREST = 0x2600;
	public static inline var LINEAR = 0x2601;
	public static inline var NEAREST_MIPMAP_NEAREST = 0x2700;
	public static inline var LINEAR_MIPMAP_NEAREST = 0x2701;
	public static inline var NEAREST_MIPMAP_LINEAR = 0x2702;
	public static inline var LINEAR_MIPMAP_LINEAR = 0x2703;
	public static inline var TEXTURE_MAG_FILTER = 0x2800;
	public static inline var TEXTURE_MIN_FILTER = 0x2801;
	public static inline var TEXTURE_WRAP_S = 0x2802;
	public static inline var TEXTURE_WRAP_T = 0x2803;
	public static inline var REPEAT = 0x2901;
	public static inline var CLAMP_TO_EDGE = 0x812F;
	public static inline var MIRRORED_REPEAT = 0x8370;

	public static inline var UNPACK_ALIGNMENT = 0x0CF5;
	public static inline var PACK_ALIGNMENT = 0x0D05;
	public static inline var UNPACK_FLIP_Y_WEBGL = 0x9240;
	public static inline var UNPACK_PREMULTIPLY_ALPHA_WEBGL = 0x9241;

	public static inline var FRAMEBUFFER = 0x8D40;
	public static inline var RENDERBUFFER = 0x8D41;
	public static inline var COLOR_ATTACHMENT0 = 0x8CE0;
	public static inline var DEPTH_ATTACHMENT = 0x8D00;
	public static inline var STENCIL_ATTACHMENT = 0x8D20;
	public static inline var DEPTH_STENCIL_ATTACHMENT = 0x821A;
	public static inline var FRAMEBUFFER_COMPLETE = 0x8CD5;
	public static inline var FRAMEBUFFER_INCOMPLETE_ATTACHMENT = 0x8CD6;
	public static inline var FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT = 0x8CD7;
	public static inline var DEPTH_COMPONENT16 = 0x81A5;
	public static inline var DEPTH_STENCIL = 0x84F9;

	// Compact table of all WebGL 1.0 enum constants (name + hex value) to minimize binary size
	static final CONST_TABLE =
		"DEPTH_BUFFER_BIT 100 STENCIL_BUFFER_BIT 400 COLOR_BUFFER_BIT 4000 "
		+ "POINTS 0 LINES 1 LINE_LOOP 2 LINE_STRIP 3 TRIANGLES 4 TRIANGLE_STRIP 5 TRIANGLE_FAN 6 "
		+ "ZERO 0 ONE 1 SRC_COLOR 300 ONE_MINUS_SRC_COLOR 301 SRC_ALPHA 302 ONE_MINUS_SRC_ALPHA 303 "
		+ "DST_ALPHA 304 ONE_MINUS_DST_ALPHA 305 DST_COLOR 306 ONE_MINUS_DST_COLOR 307 SRC_ALPHA_SATURATE 308 "
		+ "FUNC_ADD 8006 BLEND_EQUATION 8009 BLEND_EQUATION_RGB 8009 BLEND_EQUATION_ALPHA 883D "
		+ "FUNC_SUBTRACT 800A FUNC_REVERSE_SUBTRACT 800B "
		+ "BLEND_DST_RGB 80C8 BLEND_SRC_RGB 80C9 BLEND_DST_ALPHA 80CA BLEND_SRC_ALPHA 80CB "
		+ "CONSTANT_COLOR 8001 ONE_MINUS_CONSTANT_COLOR 8002 CONSTANT_ALPHA 8003 ONE_MINUS_CONSTANT_ALPHA 8004 BLEND_COLOR 8005 "
		+ "ARRAY_BUFFER 8892 ELEMENT_ARRAY_BUFFER 8893 ARRAY_BUFFER_BINDING 8894 ELEMENT_ARRAY_BUFFER_BINDING 8895 "
		+ "STREAM_DRAW 88E0 STATIC_DRAW 88E4 DYNAMIC_DRAW 88E8 BUFFER_SIZE 8764 BUFFER_USAGE 8765 CURRENT_VERTEX_ATTRIB 8626 "
		+ "FRONT 404 BACK 405 FRONT_AND_BACK 408 "
		+ "CULL_FACE B44 BLEND BE2 DITHER BD0 STENCIL_TEST B90 DEPTH_TEST B71 SCISSOR_TEST C11 "
		+ "POLYGON_OFFSET_FILL 8037 SAMPLE_ALPHA_TO_COVERAGE 809E SAMPLE_COVERAGE 80A0 "
		+ "NO_ERROR 0 INVALID_ENUM 500 INVALID_VALUE 501 INVALID_OPERATION 502 OUT_OF_MEMORY 505 INVALID_FRAMEBUFFER_OPERATION 506 "
		+ "CW 900 CCW 901 LINE_WIDTH B21 ALIASED_POINT_SIZE_RANGE 846D ALIASED_LINE_WIDTH_RANGE 846E "
		+ "CULL_FACE_MODE B45 FRONT_FACE B46 DEPTH_RANGE B70 DEPTH_WRITEMASK B72 DEPTH_CLEAR_VALUE B73 DEPTH_FUNC B74 "
		+ "STENCIL_CLEAR_VALUE B91 STENCIL_FUNC B92 STENCIL_FAIL B94 STENCIL_PASS_DEPTH_FAIL B95 STENCIL_PASS_DEPTH_PASS B96 "
		+ "STENCIL_REF B97 STENCIL_VALUE_MASK B93 STENCIL_WRITEMASK B98 STENCIL_BACK_FUNC 8800 STENCIL_BACK_FAIL 8801 "
		+ "STENCIL_BACK_PASS_DEPTH_FAIL 8802 STENCIL_BACK_PASS_DEPTH_PASS 8803 STENCIL_BACK_REF 8CA3 "
		+ "STENCIL_BACK_VALUE_MASK 8CA4 STENCIL_BACK_WRITEMASK 8CA5 "
		+ "VIEWPORT BA2 SCISSOR_BOX C10 COLOR_CLEAR_VALUE C22 COLOR_WRITEMASK C23 "
		+ "UNPACK_ALIGNMENT CF5 PACK_ALIGNMENT D05 MAX_TEXTURE_SIZE D33 MAX_VIEWPORT_DIMS D3A "
		+ "SUBPIXEL_BITS D50 RED_BITS D52 GREEN_BITS D53 BLUE_BITS D54 ALPHA_BITS D55 DEPTH_BITS D56 STENCIL_BITS D57 "
		+ "POLYGON_OFFSET_UNITS 2A00 POLYGON_OFFSET_FACTOR 8038 TEXTURE_BINDING_2D 8069 SAMPLE_BUFFERS 80A8 "
		+ "SAMPLES 80A9 SAMPLE_COVERAGE_VALUE 80AA SAMPLE_COVERAGE_INVERT 80AB "
		+ "COMPRESSED_TEXTURE_FORMATS 86A3 DONT_CARE 1100 FASTEST 1101 NICEST 1102 GENERATE_MIPMAP_HINT 8192 "
		+ "BYTE 1400 UNSIGNED_BYTE 1401 SHORT 1402 UNSIGNED_SHORT 1403 INT 1404 UNSIGNED_INT 1405 FLOAT 1406 "
		+ "DEPTH_COMPONENT 1902 ALPHA 1906 RGB 1907 RGBA 1908 LUMINANCE 1909 LUMINANCE_ALPHA 190A "
		+ "UNSIGNED_SHORT_4_4_4_4 8033 UNSIGNED_SHORT_5_5_5_1 8034 UNSIGNED_SHORT_5_6_5 8363 "
		+ "FRAGMENT_SHADER 8B30 VERTEX_SHADER 8B31 MAX_VERTEX_ATTRIBS 8869 MAX_VERTEX_UNIFORM_VECTORS 8DFB "
		+ "MAX_VARYING_VECTORS 8DFC MAX_COMBINED_TEXTURE_IMAGE_UNITS 8B4D MAX_VERTEX_TEXTURE_IMAGE_UNITS 8B4C "
		+ "MAX_TEXTURE_IMAGE_UNITS 8872 MAX_FRAGMENT_UNIFORM_VECTORS 8DFD SHADER_TYPE 8B4F DELETE_STATUS 8B80 "
		+ "LINK_STATUS 8B82 VALIDATE_STATUS 8B83 ATTACHED_SHADERS 8B85 ACTIVE_UNIFORMS 8B86 ACTIVE_ATTRIBUTES 8B89 "
		+ "SHADING_LANGUAGE_VERSION 8B8C CURRENT_PROGRAM 8B8D "
		+ "NEVER 200 LESS 201 EQUAL 202 LEQUAL 203 GREATER 204 NOTEQUAL 205 GEQUAL 206 ALWAYS 207 "
		+ "KEEP 1E00 REPLACE 1E01 INCR 1E02 DECR 1E03 INVERT 150A INCR_WRAP 8507 DECR_WRAP 8508 "
		+ "VENDOR 1F00 RENDERER 1F01 VERSION 1F02 "
		+ "NEAREST 2600 LINEAR 2601 NEAREST_MIPMAP_NEAREST 2700 LINEAR_MIPMAP_NEAREST 2701 "
		+ "NEAREST_MIPMAP_LINEAR 2702 LINEAR_MIPMAP_LINEAR 2703 TEXTURE_MAG_FILTER 2800 TEXTURE_MIN_FILTER 2801 "
		+ "TEXTURE_WRAP_S 2802 TEXTURE_WRAP_T 2803 TEXTURE_2D DE1 TEXTURE 1702 TEXTURE_CUBE_MAP 8513 "
		+ "TEXTURE_BINDING_CUBE_MAP 8514 TEXTURE_CUBE_MAP_POSITIVE_X 8515 TEXTURE_CUBE_MAP_NEGATIVE_X 8516 "
		+ "TEXTURE_CUBE_MAP_POSITIVE_Y 8517 TEXTURE_CUBE_MAP_NEGATIVE_Y 8518 TEXTURE_CUBE_MAP_POSITIVE_Z 8519 "
		+ "TEXTURE_CUBE_MAP_NEGATIVE_Z 851A MAX_CUBE_MAP_TEXTURE_SIZE 851C ACTIVE_TEXTURE 84E0 "
		+ "REPEAT 2901 CLAMP_TO_EDGE 812F MIRRORED_REPEAT 8370 "
		+ "FLOAT_VEC2 8B50 FLOAT_VEC3 8B51 FLOAT_VEC4 8B52 INT_VEC2 8B53 INT_VEC3 8B54 INT_VEC4 8B55 "
		+ "BOOL 8B56 BOOL_VEC2 8B57 BOOL_VEC3 8B58 BOOL_VEC4 8B59 FLOAT_MAT2 8B5A FLOAT_MAT3 8B5B FLOAT_MAT4 8B5C "
		+ "SAMPLER_2D 8B5E SAMPLER_CUBE 8B60 "
		+ "VERTEX_ATTRIB_ARRAY_ENABLED 8622 VERTEX_ATTRIB_ARRAY_SIZE 8623 VERTEX_ATTRIB_ARRAY_STRIDE 8624 "
		+ "VERTEX_ATTRIB_ARRAY_TYPE 8625 VERTEX_ATTRIB_ARRAY_NORMALIZED 886A VERTEX_ATTRIB_ARRAY_POINTER 8645 "
		+ "VERTEX_ATTRIB_ARRAY_BUFFER_BINDING 889F "
		+ "IMPLEMENTATION_COLOR_READ_TYPE 8B9A IMPLEMENTATION_COLOR_READ_FORMAT 8B9B COMPILE_STATUS 8B81 "
		+ "LOW_FLOAT 8DF0 MEDIUM_FLOAT 8DF1 HIGH_FLOAT 8DF2 LOW_INT 8DF3 MEDIUM_INT 8DF4 HIGH_INT 8DF5 "
		+ "FRAMEBUFFER 8D40 RENDERBUFFER 8D41 RGBA4 8056 RGB5_A1 8057 RGB565 8D62 DEPTH_COMPONENT16 81A5 "
		+ "STENCIL_INDEX8 8D48 DEPTH_STENCIL 84F9 RENDERBUFFER_WIDTH 8D42 RENDERBUFFER_HEIGHT 8D43 "
		+ "RENDERBUFFER_INTERNAL_FORMAT 8D44 RENDERBUFFER_RED_SIZE 8D50 RENDERBUFFER_GREEN_SIZE 8D51 "
		+ "RENDERBUFFER_BLUE_SIZE 8D52 RENDERBUFFER_ALPHA_SIZE 8D53 RENDERBUFFER_DEPTH_SIZE 8D54 RENDERBUFFER_STENCIL_SIZE 8D55 "
		+ "FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE 8CD0 FRAMEBUFFER_ATTACHMENT_OBJECT_NAME 8CD1 "
		+ "FRAMEBUFFER_ATTACHMENT_TEXTURE_LEVEL 8CD2 FRAMEBUFFER_ATTACHMENT_TEXTURE_CUBE_MAP_FACE 8CD3 "
		+ "COLOR_ATTACHMENT0 8CE0 DEPTH_ATTACHMENT 8D00 STENCIL_ATTACHMENT 8D20 DEPTH_STENCIL_ATTACHMENT 821A "
		+ "NONE 0 FRAMEBUFFER_COMPLETE 8CD5 FRAMEBUFFER_INCOMPLETE_ATTACHMENT 8CD6 "
		+ "FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT 8CD7 FRAMEBUFFER_INCOMPLETE_DIMENSIONS 8CD9 "
		+ "FRAMEBUFFER_UNSUPPORTED 8CDD FRAMEBUFFER_BINDING 8CA6 RENDERBUFFER_BINDING 8CA7 MAX_RENDERBUFFER_SIZE 84E8 "
		+ "UNPACK_FLIP_Y_WEBGL 9240 UNPACK_PREMULTIPLY_ALPHA_WEBGL 9241 CONTEXT_LOST_WEBGL 9242 "
		+ "UNPACK_COLORSPACE_CONVERSION_WEBGL 9243 BROWSER_DEFAULT_WEBGL 9244";

	static var installed = false;
	static final contexts:Array<WebGlContext> = [];

	public static function setup() {
		if (installed) return;
		installed = true;
		Builtins.installBuffers();
		Builtins.installTypedArrays();

		// Companion opaque object interfaces
		iface("WebGLBuffer", null);
		iface("WebGLFramebuffer", null);
		iface("WebGLProgram", null);
		iface("WebGLRenderbuffer", null);
		iface("WebGLShader", null);
		iface("WebGLTexture", null);
		iface("WebGLUniformLocation", null);
		iface("WebGLVertexArrayObjectOES", null);

		var activeInfoProto = iface("WebGLActiveInfo", null);
		readAttr(activeInfoProto, "size", t -> int(self(t, GlActiveInfo).size));
		readAttr(activeInfoProto, "type", t -> int(self(t, GlActiveInfo).type));
		readAttr(activeInfoProto, "name", t -> self(t, GlActiveInfo).name);

		var precProto = iface("WebGLShaderPrecisionFormat", null);
		readAttr(precProto, "rangeMin", t -> int(self(t, GlPrecision).rangeMin));
		readAttr(precProto, "rangeMax", t -> int(self(t, GlPrecision).rangeMax));
		readAttr(precProto, "precision", t -> int(self(t, GlPrecision).precision));

		var gl = iface("WebGLRenderingContext", null);

		// Install all WebGL 1.0 enum constants from compact table + TEXTURE0..TEXTURE31
		var parts = CONST_TABLE.split(" ");
		var ci = 0;
		while (ci + 1 < parts.length) {
			var cname = parts[ci];
			var cval = Std.parseInt("0x" + parts[ci + 1]) ?? 0;
			constant(gl, cname, cval);
			ci += 2;
		}
		for (u in 0...32) constant(gl, "TEXTURE" + u, TEXTURE0 + u);

		// Attributes
		readAttr(gl, "canvas", t -> wrap(self(t, WebGlContext).canvas));
		readAttr(gl, "drawingBufferWidth", t -> int(self(t, WebGlContext).drawingBufferWidth()));
		readAttr(gl, "drawingBufferHeight", t -> int(self(t, WebGlContext).drawingBufferHeight()));

		// Context state & queries
		plainOp(gl, "getContextAttributes", 0, (t, _) -> self(t, WebGlContext).getContextAttributesJs());
		plainOp(gl, "isContextLost", 0, (t, _) -> self(t, WebGlContext).contextLost);
		plainOp(gl, "getError", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			var e = c.lastError;
			c.lastError = NO_ERROR;
			return int(e);
		});
		plainOp(gl, "flush", 0, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "finish", 0, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "hint", 2, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "sampleCoverage", 2, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "polygonOffset", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			c.polyFactor = num(a[0]);
			c.polyUnits = num(a[1]);
			return undef();
		});
		plainOp(gl, "viewport", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.vpX = long(a[0]);
			c.vpY = long(a[1]);
			c.vpW = long(a[2]);
			c.vpH = long(a[3]);
			return undef();
		});
		plainOp(gl, "scissor", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.scX = long(a[0]);
			c.scY = long(a[1]);
			c.scW = long(a[2]);
			c.scH = long(a[3]);
			return undef();
		});
		plainOp(gl, "clearColor", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.clearR = num(a[0]);
			c.clearG = num(a[1]);
			c.clearB = num(a[2]);
			c.clearA = num(a[3]);
			return undef();
		});
		plainOp(gl, "clearDepth", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			c.clearD = Math.max(0.0, Math.min(1.0, num(a[0])));
			return undef();
		});
		plainOp(gl, "clearStencil", 1, (t, a) -> {
			self(t, WebGlContext).clearS = long(a[0]);
			return undef();
		});
		plainOp(gl, "clear", 1, (t, a) -> {
			self(t, WebGlContext).clear(ulong(a[0]));
			return undef();
		});
		plainOp(gl, "enable", 1, (t, a) -> { self(t, WebGlContext).setCap(ulong(a[0]), true); return undef(); });
		plainOp(gl, "disable", 1, (t, a) -> { self(t, WebGlContext).setCap(ulong(a[0]), false); return undef(); });
		plainOp(gl, "isEnabled", 1, (t, a) -> self(t, WebGlContext).getCap(ulong(a[0])));
		plainOp(gl, "blendFunc", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			c.blendSrcRgb = c.blendSrcAlpha = ulong(a[0]);
			c.blendDstRgb = c.blendDstAlpha = ulong(a[1]);
			return undef();
		});
		plainOp(gl, "blendFuncSeparate", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.blendSrcRgb = ulong(a[0]);
			c.blendDstRgb = ulong(a[1]);
			c.blendSrcAlpha = ulong(a[2]);
			c.blendDstAlpha = ulong(a[3]);
			return undef();
		});
		plainOp(gl, "blendEquation", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			c.blendEqRgb = c.blendEqAlpha = ulong(a[0]);
			return undef();
		});
		plainOp(gl, "blendEquationSeparate", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			c.blendEqRgb = ulong(a[0]);
			c.blendEqAlpha = ulong(a[1]);
			return undef();
		});
		plainOp(gl, "blendColor", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.blendColorR = num(a[0]);
			c.blendColorG = num(a[1]);
			c.blendColorB = num(a[2]);
			c.blendColorA = num(a[3]);
			return undef();
		});
		plainOp(gl, "depthFunc", 1, (t, a) -> { self(t, WebGlContext).depthFunc = ulong(a[0]); return undef(); });
		plainOp(gl, "depthMask", 1, (t, a) -> { self(t, WebGlContext).depthMask = bool(a[0]); return undef(); });
		plainOp(gl, "depthRange", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			c.depthNear = num(a[0]);
			c.depthFar = num(a[1]);
			return undef();
		});
		plainOp(gl, "cullFace", 1, (t, a) -> { self(t, WebGlContext).cullFaceMode = ulong(a[0]); return undef(); });
		plainOp(gl, "frontFace", 1, (t, a) -> { self(t, WebGlContext).frontFaceMode = ulong(a[0]); return undef(); });
		plainOp(gl, "colorMask", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			c.colorMaskR = bool(a[0]);
			c.colorMaskG = bool(a[1]);
			c.colorMaskB = bool(a[2]);
			c.colorMaskA = bool(a[3]);
			return undef();
		});
		plainOp(gl, "lineWidth", 1, (t, a) -> { self(t, WebGlContext).lineW = num(a[0]); return undef(); });
		plainOp(gl, "stencilFunc", 3, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "stencilFuncSeparate", 4, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "stencilMask", 1, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "stencilMaskSeparate", 2, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "stencilOp", 3, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "stencilOpSeparate", 4, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "pixelStorei", 2, (t, a) -> {
			self(t, WebGlContext).pixelStorei(ulong(a[0]), long(a[1]));
			return undef();
		});
		plainOp(gl, "getParameter", 1, (t, a) -> self(t, WebGlContext).getParameter(ulong(a[0])));
		plainOp(gl, "getSupportedExtensions", 0, (t, _) -> {
			self(t, WebGlContext);
			return array([
				"OES_element_index_uint",
				"OES_standard_derivatives",
				"OES_vertex_array_object",
				"ANGLE_instanced_arrays",
				"EXT_blend_minmax",
				"WEBGL_depth_texture",
				"OES_texture_float",
				"OES_texture_half_float",
				"OES_texture_float_linear",
				"OES_texture_half_float_linear",
				"WEBGL_lose_context",
				"WEBGL_debug_renderer_info",
				"EXT_shader_texture_lod"
			]);
		});
		plainOp(gl, "getExtension", 1, (t, a) -> self(t, WebGlContext).getExtension(str(a[0])));
		plainOp(gl, "getShaderPrecisionFormat", 2, (t, a) -> {
			self(t, WebGlContext);
			var pt = ulong(a[1]);
			var isInt = pt >= 0x8DF3;
			return new JsDom(proto("WebGLShaderPrecisionFormat"),
				isInt ? new GlPrecision(31, 30, 0) : new GlPrecision(127, 127, 23));
		});

		// Shaders & Programs
		plainOp(gl, "createShader", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var st = ulong(a[0]);
			if (st != VERTEX_SHADER && st != FRAGMENT_SHADER) { c.lastError = INVALID_ENUM; return null; }
			return new JsDom(proto("WebGLShader"), new GlShader(st));
		});
		plainOp(gl, "shaderSource", 2, (t, a) -> {
			self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			if (sh != null) sh.source = str(a[1]);
			return undef();
		});
		plainOp(gl, "compileShader", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			if (sh != null) c.compileShader(sh);
			return undef();
		});
		plainOp(gl, "getShaderSource", 1, (t, a) -> {
			self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			return sh == null ? null : sh.source;
		});
		plainOp(gl, "getShaderParameter", 2, (t, a) -> {
			self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			if (sh == null) return null;
			var r:Dynamic = switch ulong(a[1]) {
				case SHADER_TYPE: (int(sh.type) : Dynamic);
				case DELETE_STATUS: (sh.deleted : Dynamic);
				case COMPILE_STATUS: (sh.compiled : Dynamic);
				case _: null;
			};
			return r;
		});
		plainOp(gl, "getShaderInfoLog", 1, (t, a) -> {
			self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			return sh == null ? null : sh.infoLog;
		});
		plainOp(gl, "deleteShader", 1, (t, a) -> {
			self(t, WebGlContext);
			var sh = of(a[0], GlShader, "WebGLShader", true);
			if (sh != null) sh.deleted = true;
			return undef();
		});
		plainOp(gl, "isShader", 1, (t, a) -> isDomOf(a[0], GlShader));

		plainOp(gl, "createProgram", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			return new JsDom(proto("WebGLProgram"), new GlProgram(c.nextProgId++));
		});
		plainOp(gl, "attachShader", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			var s = of(a[1], GlShader, "WebGLShader", true);
			if (p != null && s != null) {
				if (s.type == VERTEX_SHADER) p.vs = s else p.fs = s;
			}
			return undef();
		});
		plainOp(gl, "detachShader", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			var s = of(a[1], GlShader, "WebGLShader", true);
			if (p != null && s != null) {
				if (p.vs == s) p.vs = null;
				if (p.fs == s) p.fs = null;
			}
			return undef();
		});
		plainOp(gl, "bindAttribLocation", 3, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p != null) p.boundAttribs.set(str(a[2]), ulong(a[1]));
			return undef();
		});
		plainOp(gl, "linkProgram", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p != null) c.linkProgram(p);
			return undef();
		});
		plainOp(gl, "validateProgram", 1, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p != null) p.validated = p.linked;
			return undef();
		});
		plainOp(gl, "getProgramParameter", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p == null) return null;
			var r:Dynamic = switch ulong(a[1]) {
				case DELETE_STATUS: (p.deleted : Dynamic);
				case LINK_STATUS: (p.linked : Dynamic);
				case VALIDATE_STATUS: (p.validated : Dynamic);
				case ATTACHED_SHADERS: (int((p.vs != null ? 1 : 0) + (p.fs != null ? 1 : 0)) : Dynamic);
				case ACTIVE_ATTRIBUTES: (int(p.attribs.length) : Dynamic);
				case ACTIVE_UNIFORMS: (int(p.uniforms.length) : Dynamic);
				case _: null;
			};
			return r;
		});
		plainOp(gl, "getProgramInfoLog", 1, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			return p == null ? null : p.infoLog;
		});
		plainOp(gl, "useProgram", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			c.currentProgram = of(a[0], GlProgram, "WebGLProgram", true);
			return undef();
		});
		plainOp(gl, "deleteProgram", 1, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p != null) {
				p.deleted = true;
				p.pipelines.clear();
			}
			return undef();
		});
		plainOp(gl, "isProgram", 1, (t, a) -> isDomOf(a[0], GlProgram));
		plainOp(gl, "getActiveAttrib", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			var idx = ulong(a[1]);
			if (p == null || idx < 0 || idx >= p.attribs.length) return null;
			var at = p.attribs[idx];
			return new JsDom(proto("WebGLActiveInfo"), new GlActiveInfo(at.name, at.glType, at.size));
		});
		plainOp(gl, "getActiveUniform", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			var idx = ulong(a[1]);
			if (p == null || idx < 0 || idx >= p.uniforms.length) return null;
			var u = p.uniforms[idx];
			return new JsDom(proto("WebGLActiveInfo"), new GlActiveInfo(u.isArray ? u.name + "[0]" : u.name, u.glType, u.size));
		});
		plainOp(gl, "getAttribLocation", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p == null || !p.linked) return int(-1);
			var name = str(a[1]);
			for (at in p.attribs) if (at.name == name) return int(at.location);
			return int(-1);
		});
		plainOp(gl, "getUniformLocation", 2, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p == null || !p.linked) return null;
			var loc = p.findUniform(str(a[1]));
			return loc == null ? null : new JsDom(proto("WebGLUniformLocation"), loc);
		});
		plainOp(gl, "getAttachedShaders", 1, (t, a) -> {
			self(t, WebGlContext);
			var p = of(a[0], GlProgram, "WebGLProgram", true);
			if (p == null) return null;
			var out:Array<Dynamic> = [];
			if (p.vs != null) out.push(new JsDom(proto("WebGLShader"), p.vs));
			if (p.fs != null) out.push(new JsDom(proto("WebGLShader"), p.fs));
			return array(out);
		});

		// Uniform setters
		plainOp(gl, "uniform1f", 2, (t, a) -> { self(t, WebGlContext).setUniformF(a[0], 1, num(a[1]), 0, 0, 0); return undef(); });
		plainOp(gl, "uniform2f", 3, (t, a) -> { self(t, WebGlContext).setUniformF(a[0], 2, num(a[1]), num(a[2]), 0, 0); return undef(); });
		plainOp(gl, "uniform3f", 4, (t, a) -> { self(t, WebGlContext).setUniformF(a[0], 3, num(a[1]), num(a[2]), num(a[3]), 0); return undef(); });
		plainOp(gl, "uniform4f", 5, (t, a) -> { self(t, WebGlContext).setUniformF(a[0], 4, num(a[1]), num(a[2]), num(a[3]), num(a[4])); return undef(); });
		plainOp(gl, "uniform1i", 2, (t, a) -> { self(t, WebGlContext).setUniformI(a[0], 1, long(a[1]), 0, 0, 0); return undef(); });
		plainOp(gl, "uniform2i", 3, (t, a) -> { self(t, WebGlContext).setUniformI(a[0], 2, long(a[1]), long(a[2]), 0, 0); return undef(); });
		plainOp(gl, "uniform3i", 4, (t, a) -> { self(t, WebGlContext).setUniformI(a[0], 3, long(a[1]), long(a[2]), long(a[3]), 0); return undef(); });
		plainOp(gl, "uniform4i", 5, (t, a) -> { self(t, WebGlContext).setUniformI(a[0], 4, long(a[1]), long(a[2]), long(a[3]), long(a[4])); return undef(); });
		plainOp(gl, "uniform1fv", 2, (t, a) -> { self(t, WebGlContext).setUniformFv(a[0], 1, a[1]); return undef(); });
		plainOp(gl, "uniform2fv", 2, (t, a) -> { self(t, WebGlContext).setUniformFv(a[0], 2, a[1]); return undef(); });
		plainOp(gl, "uniform3fv", 2, (t, a) -> { self(t, WebGlContext).setUniformFv(a[0], 3, a[1]); return undef(); });
		plainOp(gl, "uniform4fv", 2, (t, a) -> { self(t, WebGlContext).setUniformFv(a[0], 4, a[1]); return undef(); });
		plainOp(gl, "uniform1iv", 2, (t, a) -> { self(t, WebGlContext).setUniformIv(a[0], 1, a[1]); return undef(); });
		plainOp(gl, "uniform2iv", 2, (t, a) -> { self(t, WebGlContext).setUniformIv(a[0], 2, a[1]); return undef(); });
		plainOp(gl, "uniform3iv", 2, (t, a) -> { self(t, WebGlContext).setUniformIv(a[0], 3, a[1]); return undef(); });
		plainOp(gl, "uniform4iv", 2, (t, a) -> { self(t, WebGlContext).setUniformIv(a[0], 4, a[1]); return undef(); });
		plainOp(gl, "uniformMatrix2fv", 3, (t, a) -> { self(t, WebGlContext).setUniformMat(a[0], 2, bool(a[1]), a[2]); return undef(); });
		plainOp(gl, "uniformMatrix3fv", 3, (t, a) -> { self(t, WebGlContext).setUniformMat(a[0], 3, bool(a[1]), a[2]); return undef(); });
		plainOp(gl, "uniformMatrix4fv", 3, (t, a) -> { self(t, WebGlContext).setUniformMat(a[0], 4, bool(a[1]), a[2]); return undef(); });

		// Buffers & Vertex Attributes
		plainOp(gl, "createBuffer", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			var b = new GlBuffer(c);
			c.allBuffers.push(b);
			return new JsDom(proto("WebGLBuffer"), b);
		});
		plainOp(gl, "bindBuffer", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			var tgt = ulong(a[0]);
			var buf = of(a[1], GlBuffer, "WebGLBuffer", true);
			if (tgt == ARRAY_BUFFER) c.arrayBuffer = buf;
			else if (tgt == ELEMENT_ARRAY_BUFFER) c.vao.elementBuffer = buf;
			else c.lastError = INVALID_ENUM;
			return undef();
		});
		plainOp(gl, "bufferData", 3, (t, a) -> {
			self(t, WebGlContext).bufferData(ulong(a[0]), a[1], ulong(a[2]));
			return undef();
		});
		plainOp(gl, "bufferSubData", 3, (t, a) -> {
			self(t, WebGlContext).bufferSubData(ulong(a[0]), long(a[1]), a[2]);
			return undef();
		});
		plainOp(gl, "deleteBuffer", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var b = of(a[0], GlBuffer, "WebGLBuffer", true);
			if (b != null) c.deleteBuffer(b);
			return undef();
		});
		plainOp(gl, "isBuffer", 1, (t, a) -> isDomOf(a[0], GlBuffer));
		plainOp(gl, "getBufferParameter", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			var b = ulong(a[0]) == ELEMENT_ARRAY_BUFFER ? c.vao.elementBuffer : c.arrayBuffer;
			if (b == null) return null;
			return switch ulong(a[1]) {
				case BUFFER_SIZE: int(b.size);
				case BUFFER_USAGE: int(b.usage);
				case _: null;
			};
		});

		plainOp(gl, "enableVertexAttribArray", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var idx = ulong(a[0]);
			if (idx >= 0 && idx < c.vao.attribs.length) c.vao.attribs[idx].enabled = true;
			else c.lastError = INVALID_VALUE;
			return undef();
		});
		plainOp(gl, "disableVertexAttribArray", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var idx = ulong(a[0]);
			if (idx >= 0 && idx < c.vao.attribs.length) c.vao.attribs[idx].enabled = false;
			else c.lastError = INVALID_VALUE;
			return undef();
		});
		plainOp(gl, "vertexAttribPointer", 6, (t, a) -> {
			var c = self(t, WebGlContext);
			var idx = ulong(a[0]);
			if (idx < 0 || idx >= c.vao.attribs.length) { c.lastError = INVALID_VALUE; return undef(); }
			var st = c.vao.attribs[idx];
			st.size = long(a[1]);
			st.type = ulong(a[2]);
			st.normalized = bool(a[3]);
			st.stride = long(a[4]);
			st.offset = long(a[5]);
			st.buffer = c.arrayBuffer;
			return undef();
		});
		plainOp(gl, "vertexAttrib1f", 2, (t, a) -> { self(t, WebGlContext).setConstAttrib(ulong(a[0]), num(a[1]), 0, 0, 1); return undef(); });
		plainOp(gl, "vertexAttrib2f", 3, (t, a) -> { self(t, WebGlContext).setConstAttrib(ulong(a[0]), num(a[1]), num(a[2]), 0, 1); return undef(); });
		plainOp(gl, "vertexAttrib3f", 4, (t, a) -> { self(t, WebGlContext).setConstAttrib(ulong(a[0]), num(a[1]), num(a[2]), num(a[3]), 1); return undef(); });
		plainOp(gl, "vertexAttrib4f", 5, (t, a) -> { self(t, WebGlContext).setConstAttrib(ulong(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4])); return undef(); });
		plainOp(gl, "vertexAttrib1fv", 2, (t, a) -> { var v = readFloats(a[1]); if (v.length >= 1) self(t, WebGlContext).setConstAttrib(ulong(a[0]), v[0], 0, 0, 1); return undef(); });
		plainOp(gl, "vertexAttrib2fv", 2, (t, a) -> { var v = readFloats(a[1]); if (v.length >= 2) self(t, WebGlContext).setConstAttrib(ulong(a[0]), v[0], v[1], 0, 1); return undef(); });
		plainOp(gl, "vertexAttrib3fv", 2, (t, a) -> { var v = readFloats(a[1]); if (v.length >= 3) self(t, WebGlContext).setConstAttrib(ulong(a[0]), v[0], v[1], v[2], 1); return undef(); });
		plainOp(gl, "vertexAttrib4fv", 2, (t, a) -> { var v = readFloats(a[1]); if (v.length >= 4) self(t, WebGlContext).setConstAttrib(ulong(a[0]), v[0], v[1], v[2], v[3]); return undef(); });
		plainOp(gl, "getVertexAttrib", 2, (t, a) -> self(t, WebGlContext).getVertexAttrib(ulong(a[0]), ulong(a[1])));
		plainOp(gl, "getVertexAttribOffset", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			var idx = ulong(a[0]);
			return int(idx >= 0 && idx < c.vao.attribs.length ? c.vao.attribs[idx].offset : 0);
		});

		// Textures
		plainOp(gl, "createTexture", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			var tex = new GlTexture(c);
			c.allTextures.push(tex);
			return new JsDom(proto("WebGLTexture"), tex);
		});
		plainOp(gl, "activeTexture", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var u = ulong(a[0]) - TEXTURE0;
			if (u >= 0 && u < 32) c.activeTexUnit = u else c.lastError = INVALID_ENUM;
			return undef();
		});
		plainOp(gl, "bindTexture", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			var tgt = ulong(a[0]);
			var tex = of(a[1], GlTexture, "WebGLTexture", true);
			if (tgt == TEXTURE_2D) c.tex2DUnits[c.activeTexUnit] = tex;
			else if (tgt == TEXTURE_CUBE_MAP) c.texCubeUnits[c.activeTexUnit] = tex;
			else c.lastError = INVALID_ENUM;
			return undef();
		});
		plainOp(gl, "texImage2D", 6, (t, a) -> {
			self(t, WebGlContext).texImage2D(a);
			return undef();
		});
		plainOp(gl, "texSubImage2D", 7, (t, a) -> {
			self(t, WebGlContext).texSubImage2D(a);
			return undef();
		});
		plainOp(gl, "texParameteri", 3, (t, a) -> {
			self(t, WebGlContext).texParam(ulong(a[0]), ulong(a[1]), long(a[2]));
			return undef();
		});
		plainOp(gl, "texParameterf", 3, (t, a) -> {
			self(t, WebGlContext).texParam(ulong(a[0]), ulong(a[1]), Std.int(num(a[2])));
			return undef();
		});
		plainOp(gl, "getTexParameter", 2, (t, a) -> self(t, WebGlContext).getTexParam(ulong(a[0]), ulong(a[1])));
		plainOp(gl, "generateMipmap", 1, (t, a) -> {
			self(t, WebGlContext).generateMipmap(ulong(a[0]));
			return undef();
		});
		plainOp(gl, "deleteTexture", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var tex = of(a[0], GlTexture, "WebGLTexture", true);
			if (tex != null) c.deleteTexture(tex);
			return undef();
		});
		plainOp(gl, "isTexture", 1, (t, a) -> isDomOf(a[0], GlTexture));
		plainOp(gl, "copyTexImage2D", 8, (t, _) -> { self(t, WebGlContext); return undef(); });
		plainOp(gl, "copyTexSubImage2D", 8, (t, _) -> { self(t, WebGlContext); return undef(); });

		// Framebuffers & Renderbuffers
		plainOp(gl, "createFramebuffer", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			return new JsDom(proto("WebGLFramebuffer"), new GlFramebuffer());
		});
		plainOp(gl, "bindFramebuffer", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != FRAMEBUFFER) { c.lastError = INVALID_ENUM; return undef(); }
			c.boundFbo = of(a[1], GlFramebuffer, "WebGLFramebuffer", true);
			return undef();
		});
		plainOp(gl, "framebufferTexture2D", 5, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != FRAMEBUFFER || c.boundFbo == null) { c.lastError = INVALID_OPERATION; return undef(); }
			var att = ulong(a[1]);
			var tex = of(a[3], GlTexture, "WebGLTexture", true);
			c.attachFboTexture(c.boundFbo, att, tex);
			return undef();
		});
		plainOp(gl, "framebufferRenderbuffer", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != FRAMEBUFFER || c.boundFbo == null) { c.lastError = INVALID_OPERATION; return undef(); }
			var att = ulong(a[1]);
			var rb = of(a[3], GlRenderbuffer, "WebGLRenderbuffer", true);
			c.attachFboRenderbuffer(c.boundFbo, att, rb);
			return undef();
		});
		plainOp(gl, "checkFramebufferStatus", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != FRAMEBUFFER) { c.lastError = INVALID_ENUM; return int(0); }
			return int(c.checkFramebufferStatus());
		});
		plainOp(gl, "deleteFramebuffer", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var fb = of(a[0], GlFramebuffer, "WebGLFramebuffer", true);
			if (fb != null) {
				fb.deleted = true;
				if (c.boundFbo == fb) c.boundFbo = null;
			}
			return undef();
		});
		plainOp(gl, "isFramebuffer", 1, (t, a) -> isDomOf(a[0], GlFramebuffer));

		plainOp(gl, "createRenderbuffer", 0, (t, _) -> {
			var c = self(t, WebGlContext);
			var rb = new GlRenderbuffer(c);
			c.allRenderbuffers.push(rb);
			return new JsDom(proto("WebGLRenderbuffer"), rb);
		});
		plainOp(gl, "bindRenderbuffer", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != RENDERBUFFER) { c.lastError = INVALID_ENUM; return undef(); }
			c.boundRb = of(a[1], GlRenderbuffer, "WebGLRenderbuffer", true);
			return undef();
		});
		plainOp(gl, "renderbufferStorage", 4, (t, a) -> {
			var c = self(t, WebGlContext);
			if (ulong(a[0]) != RENDERBUFFER || c.boundRb == null) { c.lastError = INVALID_OPERATION; return undef(); }
			c.renderbufferStorage(c.boundRb, ulong(a[1]), long(a[2]), long(a[3]));
			return undef();
		});
		plainOp(gl, "deleteRenderbuffer", 1, (t, a) -> {
			var c = self(t, WebGlContext);
			var rb = of(a[0], GlRenderbuffer, "WebGLRenderbuffer", true);
			if (rb != null) c.deleteRenderbuffer(rb);
			return undef();
		});
		plainOp(gl, "isRenderbuffer", 1, (t, a) -> isDomOf(a[0], GlRenderbuffer));
		plainOp(gl, "getRenderbufferParameter", 2, (t, a) -> {
			var c = self(t, WebGlContext);
			var rb = c.boundRb;
			if (rb == null) return null;
			return switch ulong(a[1]) {
				case 0x8D42: int(rb.width);
				case 0x8D43: int(rb.height);
				case 0x8D44: int(rb.internalFormat);
				case _: int(0);
			};
		});

		// Drawing & Readback
		plainOp(gl, "drawArrays", 3, (t, a) -> {
			self(t, WebGlContext).drawArrays(ulong(a[0]), long(a[1]), long(a[2]), 1);
			return undef();
		});
		plainOp(gl, "drawElements", 4, (t, a) -> {
			self(t, WebGlContext).drawElements(ulong(a[0]), long(a[1]), ulong(a[2]), long(a[3]), 1);
			return undef();
		});
		plainOp(gl, "readPixels", 7, (t, a) -> {
			self(t, WebGlContext).readPixels(long(a[0]), long(a[1]), long(a[2]), long(a[3]), ulong(a[4]), ulong(a[5]), a[6]);
			return undef();
		});

		Builtins.publish();
	}

	@:allow(helder.js.dom) static function isDomOf<T>(v:Dynamic, cls:Class<T>):Bool
		return Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, cls);

	public static function getCanvasContext(el:HTMLCanvasElement, attrs:Dynamic):Null<JsDom> {
		#if (helder.soft || target.name != "hxmc" || hxmc.target == "wasm32-wasi" || (helder.os == "linux" && hxmc.libc != "glibc"))
		return null;
		#else
		setup();
		if (el.pixelCanvas() != null || WebGpu.drawsOn(el)) return null;
		var ctx = contextOf(el);
		if (ctx == null) {
			var gfx = acquireDevice();
			if (gfx == null) return null;
			helder.engine.ui.box.CanvasGpu.enable();
			ctx = new WebGlContext(el, gfx.device, gfx.shared, attrs);
			ctx.object = new JsDom(proto("WebGLRenderingContext"), ctx);
			@:privateAccess el.surface = ctx;
			contexts.push(ctx);
		}
		return ctx.object;
		#end
	}

	static function acquireDevice():Null<AcquiredDevice> {
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		var d = helder.engine.ui.box.UiPainter.lastDevice;
		if (d != null && d.surface.kind == Headless && !@:privateAccess d.disposed && d.backend != Soft) {
			return {device: d, shared: true};
		}
		var created = try Device.create(Surface.headless(1, 1)) catch (_:Dynamic) null;
		if (created == null || created.backend == Soft) {
			if (created != null) created.dispose();
			return null;
		}
		return {device: created, shared: false};
		#else
		return null;
		#end
	}

	static function contextOf(el:HTMLCanvasElement):Null<WebGlContext>
		return Std.downcast(@:privateAccess el.surface, WebGlContext);

	public static function drawsOn(el:HTMLCanvasElement):Bool
		return contextOf(el) != null;

	public static function release() {
		for (c in contexts) c.destroy();
		contexts.resize(0);
	}

	@:allow(helder.js.dom) static function readFloats(v:Dynamic):Array<Float> {
		if (Std.isOfType(v, JsTypedArray)) {
			var ta:JsTypedArray = cast v;
			var len = ta.length();
			var out:Array<Float> = [];
			if (ta.kind == TypedArrays.FLOAT32) {
				var b = ta.buffer.data;
				for (i in 0...len) out.push(b.getFloat(ta.offset + i * 4));
			} else {
				for (i in 0...len) out.push(num(get(ta, Std.string(i))));
			}
			return out;
		}
		var arr = sequence(v);
		return [for (x in arr) num(x)];
	}

	@:allow(helder.js.dom) static function readInts(v:Dynamic):Array<Int> {
		if (Std.isOfType(v, JsTypedArray)) {
			var ta:JsTypedArray = cast v;
			var len = ta.length();
			var out:Array<Int> = [];
			if (ta.kind == TypedArrays.INT32) {
				var b = ta.buffer.data;
				for (i in 0...len) out.push(b.getInt32(ta.offset + i * 4));
			} else {
				for (i in 0...len) out.push(long(get(ta, Std.string(i))));
			}
			return out;
		}
		var arr = sequence(v);
		return [for (x in arr) long(x)];
	}
}

@:structInit
private class AcquiredDevice {
	public final device:Device;
	public final shared:Bool;
}

private class GlActiveInfo {
	public final name:String;
	public final type:Int;
	public final size:Int;
	public function new(name:String, type:Int, size:Int) {
		this.name = name;
		this.type = type;
		this.size = size;
	}
}

private class GlPrecision {
	public final rangeMin:Int;
	public final rangeMax:Int;
	public final precision:Int;
	public function new(min:Int, max:Int, prec:Int) {
		this.rangeMin = min;
		this.rangeMax = max;
		this.precision = prec;
	}
}

private class GlShader {
	public final type:Int;
	public var source = "";
	public var compiled = false;
	public var deleted = false;
	public var infoLog = "";
	public var parsed:Null<GlslParsed> = null;
	public function new(type:Int) this.type = type;
}

private class GlUniformLoc {
	public final program:GlProgram;
	public final info:GlslUniformInfo;
	public final arrayIndex:Int;
	public function new(program:GlProgram, info:GlslUniformInfo, arrayIndex:Int) {
		this.program = program;
		this.info = info;
		this.arrayIndex = arrayIndex;
	}
}

private class GlProgram {
	public final id:Int;
	public var vs:Null<GlShader> = null;
	public var fs:Null<GlShader> = null;
	public var linked = false;
	public var validated = false;
	public var deleted = false;
	public var infoLog = "";
	public final boundAttribs = new Map<String, Int>();
	public var attribs:Array<GlslAttribInfo> = [];
	public var uniforms:Array<GlslUniformInfo> = [];
	public var samplers:Array<GlslUniformInfo> = [];
	public var uboSize = 0;
	public var uboBytes:Null<Bytes> = null;
	public var samplerUnits:Array<Int> = [];
	public var vsModule:Null<ShaderModule> = null;
	public var fsModule:Null<ShaderModule> = null;
	public final pipelines = new Map<String, Pipeline>();

	public function new(id:Int) this.id = id;

	public function findUniform(raw:String):Null<GlUniformLoc> {
		// Direct match (non-array or array base name like "u" or "uLight.color")
		for (u in uniforms) {
			if (u.name == raw) return new GlUniformLoc(this, u, 0);
		}
		// Match array element syntax "u[k]"
		var lb = raw.lastIndexOf("[");
		if (lb > 0 && StringTools.endsWith(raw, "]")) {
			var base = raw.substr(0, lb);
			var idx = Std.parseInt(raw.substring(lb + 1, raw.length - 1));
			if (idx != null && idx >= 0) {
				for (u in uniforms) {
					if (u.name == base && idx < u.size) return new GlUniformLoc(this, u, idx);
				}
			}
		}
		return null;
	}
}

private class GlBuffer {
	public final ctx:WebGlContext;
	public var cpuBytes:Bytes = Bytes.alloc(0);
	public var size = 0;
	public var usage = WebGl.STATIC_DRAW;
	public var deleted = false;
	public var version = 0;
	public var gfxBuf:Null<Buffer> = null;
	public var gfxSize = 0;
	public var gfxUsage:Null<BufferUsage> = null;
	public var dirty = true;

	public function new(ctx:WebGlContext) this.ctx = ctx;

	public function ensureGfx(wantUsage:BufferUsage):Null<Buffer> {
		if (size <= 0) return null;
		if (gfxBuf == null || gfxSize != size || gfxUsage != wantUsage) {
			if (gfxBuf != null) ctx.destroyBuf(gfxBuf);
			gfxBuf = ctx.createBuf(size, wantUsage, cpuBytes);
			gfxSize = size;
			gfxUsage = wantUsage;
			dirty = false;
		} else if (dirty) {
			ctx.gfx.writeBuffer(gfxBuf, 0, cpuBytes, 0, size);
			dirty = false;
		}
		return gfxBuf;
	}
}

@:structInit
private class GlAttribState {
	public var enabled:Bool = false;
	public var buffer:Null<GlBuffer> = null;
	public var size:Int = 4;
	public var type:Int = WebGl.FLOAT;
	public var normalized:Bool = false;
	public var stride:Int = 0;
	public var offset:Int = 0;
	public var divisor:Int = 0;
	public var val0:Float = 0.0;
	public var val1:Float = 0.0;
	public var val2:Float = 0.0;
	public var val3:Float = 1.0;
}

private class GlVao {
	public final attribs:Array<GlAttribState>;
	public var elementBuffer:Null<GlBuffer> = null;
	public var deleted = false;

	public function new() {
		attribs = [for (_ in 0...16) {}];
	}
}

private class GlTexture {
	public final ctx:WebGlContext;
	public var gfxTex:Null<Texture> = null;
	public var width = 0;
	public var height = 0;
	public var format:TextureFormat = RGBA8;
	public var isTarget = false;
	public var isCube = false;
	public var mipLevels = 1;
	public var minFilter = WebGl.NEAREST_MIPMAP_LINEAR;
	public var magFilter = WebGl.LINEAR;
	public var wrapS = WebGl.REPEAT;
	public var wrapT = WebGl.REPEAT;
	public var hasMips = false;
	public var hasData = false;
	public var deleted = false;

	public function new(ctx:WebGlContext) this.ctx = ctx;

	public function dispose() {
		if (gfxTex != null) {
			ctx.destroyTex(gfxTex);
			gfxTex = null;
		}
	}
}

private class GlRenderbuffer {
	public final ctx:WebGlContext;
	public var width = 0;
	public var height = 0;
	public var internalFormat = WebGl.RGBA;
	public var format:TextureFormat = RGBA8;
	public var gfxTex:Null<Texture> = null;
	public var deleted = false;

	public function new(ctx:WebGlContext) this.ctx = ctx;

	public function dispose() {
		if (gfxTex != null) {
			ctx.destroyTex(gfxTex);
			gfxTex = null;
		}
	}
}

private class GlFramebuffer {
	public var colorTex:Null<GlTexture> = null;
	public var colorRb:Null<GlRenderbuffer> = null;
	public var depthTex:Null<GlTexture> = null;
	public var depthRb:Null<GlRenderbuffer> = null;
	public var colorCleared = false;
	public var depthCleared = false;
	public var deleted = false;
	public function new() {}
}

@:structInit
private class ConvertedCache {
	public var buf:Buffer;
	public var size:Int;
	public var version:Int;
	public var key:String;
}

@:access(helder.js.Builtins)
@:access(helder.js.Buffers)
@:access(helder.js.dom.WebGpu)
@:access(helder.js.dom.Canvases)
class WebGlContext extends TextureSurface {
	public final canvas:HTMLCanvasElement;
	public final gfx:Device;
	public final shared:Bool;
	public var object:JsDom;

	// Context creation attributes
	public var attrAlpha = true;
	public var attrDepth = true;
	public var attrStencil = false;
	public var attrAntialias = true;
	public var attrPremultipliedAlpha = true;
	public var attrPreserveDrawingBuffer = false;
	public var contextLost = false;

	public var lastError = WebGl.NO_ERROR;
	public var nextProgId = 1;

	// Viewport, scissor, clear, depth, blend, cull state
	public var vpX = 0;
	public var vpY = 0;
	public var vpW = 0;
	public var vpH = 0;
	public var scX = 0;
	public var scY = 0;
	public var scW = 0;
	public var scH = 0;
	public var clearR = 0.0;
	public var clearG = 0.0;
	public var clearB = 0.0;
	public var clearA = 0.0;
	public var clearD = 1.0;
	public var clearS = 0;

	public var blendEnabled = false;
	public var depthTestEnabled = false;
	public var cullFaceEnabled = false;
	public var scissorEnabled = false;
	public var stencilEnabled = false;
	public var ditherEnabled = true;
	public var polyOffsetEnabled = false;

	public var blendSrcRgb = WebGl.ONE;
	public var blendDstRgb = WebGl.ZERO;
	public var blendSrcAlpha = WebGl.ONE;
	public var blendDstAlpha = WebGl.ZERO;
	public var blendEqRgb = WebGl.FUNC_ADD;
	public var blendEqAlpha = WebGl.FUNC_ADD;
	public var blendColorR = 0.0;
	public var blendColorG = 0.0;
	public var blendColorB = 0.0;
	public var blendColorA = 0.0;

	public var depthFunc = WebGl.LESS;
	public var depthMask = true;
	public var depthNear = 0.0;
	public var depthFar = 1.0;
	public var cullFaceMode = WebGl.BACK;
	public var frontFaceMode = WebGl.CCW;
	public var colorMaskR = true;
	public var colorMaskG = true;
	public var colorMaskB = true;
	public var colorMaskA = true;
	public var lineW = 1.0;
	public var polyFactor = 0.0;
	public var polyUnits = 0.0;

	public var unpackAlignment = 4;
	public var packAlignment = 4;
	public var unpackFlipY = false;
	public var unpackPremultiplyAlpha = false;

	// Bindings
	public var currentProgram:Null<GlProgram> = null;
	public var arrayBuffer:Null<GlBuffer> = null;
	public final defaultVao = new GlVao();
	public var vao:GlVao;
	public var activeTexUnit = 0;
	public final tex2DUnits:Array<Null<GlTexture>> = [for (_ in 0...32) null];
	public final texCubeUnits:Array<Null<GlTexture>> = [for (_ in 0...32) null];
	public var boundFbo:Null<GlFramebuffer> = null;
	public var boundRb:Null<GlRenderbuffer> = null;

	// Owned GPU resources (tracked for clean release on page navigation)
	public final allBuffers:Array<GlBuffer> = [];
	public final allTextures:Array<GlTexture> = [];
	public final allRenderbuffers:Array<GlRenderbuffer> = [];
	final liveBuffers = new Map<Int, Buffer>();
	final liveTextures = new Map<Int, Texture>();
	final samplers = new Map<String, Sampler>();
	final extCache = new Map<String, JsObject>();
	final convertedCache = new Map<Int, ConvertedCache>();

	// Default drawing buffer textures
	var drawW = 0;
	var drawH = 0;
	var defaultColorTex:Null<Texture> = null;
	var defaultDepthTex:Null<Texture> = null;
	var defaultColorCleared = false;
	var defaultDepthCleared = false;

	// Scratch GPU helpers
	var glStateBytes:Bytes = Bytes.alloc(64);
	var constAttribBytes:Bytes = Bytes.alloc(16 * 16);
	var constAttribBuf:Null<Buffer> = null;
	var constAttribCap = 0;
	var scratchIdxBuf:Null<Buffer> = null;
	var scratchIdxSize = 0;
	var fallbackTex:Null<Texture> = null;
	var fallbackCubeTex:Null<Texture> = null;

	// Lazy CPU readback for non-shared test devices
	var cachedBitmap:Null<Bitmap> = null;
	var bitmapDirty = false;
	var destroyed = false;

	public function new(canvas:HTMLCanvasElement, gfx:Device, shared:Bool, attrs:Dynamic) {
		this.canvas = canvas;
		this.gfx = gfx;
		this.shared = shared;
		this.vao = defaultVao;
		if (attrs != null && !absent(attrs) && isObject(attrs)) {
			var a:Dynamic = member(attrs, "alpha");
			if (!absent(a)) attrAlpha = bool(a);
			var d:Dynamic = member(attrs, "depth");
			if (!absent(d)) attrDepth = bool(d);
			var s:Dynamic = member(attrs, "stencil");
			if (!absent(s)) attrStencil = bool(s);
			var aa:Dynamic = member(attrs, "antialias");
			if (!absent(aa)) attrAntialias = bool(aa);
			var pm:Dynamic = member(attrs, "premultipliedAlpha");
			if (!absent(pm)) attrPremultipliedAlpha = bool(pm);
			var pb:Dynamic = member(attrs, "preserveDrawingBuffer");
			if (!absent(pb)) attrPreserveDrawingBuffer = bool(pb);
		}
		opaque = !attrAlpha;
		var w = canvas.width > 0 ? canvas.width : 1;
		var h = canvas.height > 0 ? canvas.height : 1;
		vpW = scW = w;
		vpH = scH = h;
	}

	public function drawingBufferWidth():Int return canvas.width > 0 ? canvas.width : 0;
	public function drawingBufferHeight():Int return canvas.height > 0 ? canvas.height : 0;

	public function createBuf(size:Int, usage:BufferUsage, ?data:Bytes):Buffer {
		var sz = size > 0 ? size : 4;
		var b = gfx.createBuffer({size: sz, usage: usage, data: data != null && data.length >= sz ? data : null});
		liveBuffers.set(b.id(), b);
		return b;
	}

	public function destroyBuf(b:Buffer) {
		if (liveBuffers.remove(b.id())) gfx.destroyBuffer(b);
	}

	public function createTex(d:helder.gfx.TextureDesc):Texture {
		var t = gfx.createTexture(d);
		liveTextures.set(t.id(), t);
		return t;
	}

	public function destroyTex(t:Texture) {
		if (liveTextures.remove(t.id())) gfx.destroyTexture(t);
	}

	function ensureDefaultTarget():Bool {
		if (destroyed || contextLost) return false;
		var w = canvas.width > 0 ? canvas.width : 1;
		var h = canvas.height > 0 ? canvas.height : 1;
		if (defaultColorTex == null || drawW != w || drawH != h) {
			dropDefaultTarget();
			drawW = w;
			drawH = h;
			defaultColorTex = createTex({width: w, height: h, format: RGBA8, mipLevels: 1, renderTarget: true});
			if (attrDepth) {
				defaultDepthTex = createTex({width: w, height: h, format: Depth32F, mipLevels: 1, renderTarget: true});
			}
			defaultColorCleared = false;
			defaultDepthCleared = false;
		}
		return true;
	}

	function dropDefaultTarget() {
		hide();
		cachedBitmap = null;
		bitmapDirty = false;
		if (defaultColorTex != null) { destroyTex(defaultColorTex); defaultColorTex = null; }
		if (defaultDepthTex != null) { destroyTex(defaultDepthTex); defaultDepthTex = null; }
		defaultColorCleared = false;
		defaultDepthCleared = false;
	}

	override function sized(w:Int, h:Int) {
		dropDefaultTarget();
	}

	override function bitmap():Null<Bitmap> {
		if (shared) return null;
		if (bitmapDirty && texture != null) {
			cachedBitmap = read();
			bitmapDirty = false;
		}
		return cachedBitmap;
	}

	function presentDefault() {
		if (defaultColorTex == null) return;
		show(gfx, defaultColorTex, drawW, drawH);
		if (!shared) {
			bitmapDirty = true;
			canvas.drawn = false;
		}
		@:privateAccess canvas.draw();
	}

	public function destroy() {
		if (destroyed) return;
		destroyed = true;
		dropDefaultTarget();
		if (!shared) {
			gfx.dispose();
		} else {
			for (b in liveBuffers) gfx.destroyBuffer(b);
			for (t in liveTextures) gfx.destroyTexture(t);
		}
		liveBuffers.clear();
		liveTextures.clear();
		convertedCache.clear();
	}

	// ---- State & Parameters ----

	public function getContextAttributesJs():JsObject {
		var o = new JsObject(Builtins.ObjectProto);
		o.setOwn("alpha", attrAlpha, 0);
		o.setOwn("depth", attrDepth, 0);
		o.setOwn("stencil", attrStencil, 0);
		o.setOwn("antialias", attrAntialias, 0);
		o.setOwn("premultipliedAlpha", attrPremultipliedAlpha, 0);
		o.setOwn("preserveDrawingBuffer", attrPreserveDrawingBuffer, 0);
		o.setOwn("failIfMajorPerformanceCaveat", false, 0);
		o.setOwn("powerPreference", "default", 0);
		return o;
	}

	public function setCap(cap:Int, v:Bool) {
		switch cap {
			case WebGl.BLEND: blendEnabled = v;
			case WebGl.DEPTH_TEST: depthTestEnabled = v;
			case WebGl.CULL_FACE: cullFaceEnabled = v;
			case WebGl.SCISSOR_TEST: scissorEnabled = v;
			case WebGl.STENCIL_TEST: stencilEnabled = v;
			case WebGl.DITHER: ditherEnabled = v;
			case WebGl.POLYGON_OFFSET_FILL: polyOffsetEnabled = v;
			case _:
		}
	}

	public function getCap(cap:Int):Bool
		return switch cap {
			case WebGl.BLEND: blendEnabled;
			case WebGl.DEPTH_TEST: depthTestEnabled;
			case WebGl.CULL_FACE: cullFaceEnabled;
			case WebGl.SCISSOR_TEST: scissorEnabled;
			case WebGl.STENCIL_TEST: stencilEnabled;
			case WebGl.DITHER: ditherEnabled;
			case WebGl.POLYGON_OFFSET_FILL: polyOffsetEnabled;
			case _: false;
		};

	public function pixelStorei(pname:Int, param:Int) {
		switch pname {
			case WebGl.UNPACK_ALIGNMENT: if (param == 1 || param == 2 || param == 4 || param == 8) unpackAlignment = param;
			case WebGl.PACK_ALIGNMENT: if (param == 1 || param == 2 || param == 4 || param == 8) packAlignment = param;
			case WebGl.UNPACK_FLIP_Y_WEBGL: unpackFlipY = param != 0;
			case WebGl.UNPACK_PREMULTIPLY_ALPHA_WEBGL: unpackPremultiplyAlpha = param != 0;
			case _:
		}
	}

	public function getParameter(pname:Int):Dynamic {
		return switch pname {
			case 0x1F00: "Helder"; // VENDOR
			case 0x1F01: "Helder WebGL (" + Std.string(gfx.backend) + ")"; // RENDERER
			case 0x1F02: "WebGL 1.0 (Helder)"; // VERSION
			case 0x8B8C: "WebGL GLSL ES 1.0 (Helder)"; // SHADING_LANGUAGE_VERSION
			case 0x9245: "Helder"; // UNMASKED_VENDOR_WEBGL
			case 0x9246: "Helder Native GPU (" + Std.string(gfx.backend) + ")"; // UNMASKED_RENDERER_WEBGL
			case 0x0D33: int(gfx.maxTextureSize); // MAX_TEXTURE_SIZE
			case 0x851C: int(gfx.maxTextureSize); // MAX_CUBE_MAP_TEXTURE_SIZE
			case 0x84E8: int(gfx.maxTextureSize); // MAX_RENDERBUFFER_SIZE
			case 0x8869: int(16); // MAX_VERTEX_ATTRIBS
			case 0x8DFB: int(256); // MAX_VERTEX_UNIFORM_VECTORS
			case 0x8DFD: int(256); // MAX_FRAGMENT_UNIFORM_VECTORS
			case 0x8DFC: int(16); // MAX_VARYING_VECTORS
			case 0x8872: int(16); // MAX_TEXTURE_IMAGE_UNITS
			case 0x8B4C: int(16); // MAX_VERTEX_TEXTURE_IMAGE_UNITS
			case 0x8B4D: int(32); // MAX_COMBINED_TEXTURE_IMAGE_UNITS
			case 0x0D3A: TypedArrays.ofBytes(intsToBytes([gfx.maxTextureSize, gfx.maxTextureSize]), TypedArrays.INT32); // MAX_VIEWPORT_DIMS
			case 0x846D | 0x846E: TypedArrays.ofBytes(floatsToBytes([1.0, 64.0]), TypedArrays.FLOAT32); // ALIASED_POINT_SIZE/LINE_WIDTH_RANGE
			case 0x0BA2: TypedArrays.ofBytes(intsToBytes([vpX, vpY, vpW, vpH]), TypedArrays.INT32); // VIEWPORT
			case 0x0C10: TypedArrays.ofBytes(intsToBytes([scX, scY, scW, scH]), TypedArrays.INT32); // SCISSOR_BOX
			case 0x0C22: TypedArrays.ofBytes(floatsToBytes([clearR, clearG, clearB, clearA]), TypedArrays.FLOAT32); // COLOR_CLEAR_VALUE
			case 0x0B70: TypedArrays.ofBytes(floatsToBytes([depthNear, depthFar]), TypedArrays.FLOAT32); // DEPTH_RANGE
			case 0x0C23: array([colorMaskR, colorMaskG, colorMaskB, colorMaskA]); // COLOR_WRITEMASK
			case 0x0B72: depthMask; // DEPTH_WRITEMASK
			case 0x0B73: clearD; // DEPTH_CLEAR_VALUE
			case 0x0B74: int(depthFunc); // DEPTH_FUNC
			case 0x0B45: int(cullFaceMode); // CULL_FACE_MODE
			case 0x0B46: int(frontFaceMode); // FRONT_FACE
			case 0x0BE2: blendEnabled;
			case 0x0B71: depthTestEnabled;
			case 0x0B44: cullFaceEnabled;
			case 0x0C11: scissorEnabled;
			case 0x0D52 | 0x0D53 | 0x0D54: int(8); // RED/GREEN/BLUE_BITS
			case 0x0D55: int(attrAlpha ? 8 : 0); // ALPHA_BITS
			case 0x0D56: int(attrDepth ? 24 : 0); // DEPTH_BITS
			case 0x0D57: int(attrStencil ? 8 : 0); // STENCIL_BITS
			case 0x0D50: int(4); // SUBPIXEL_BITS
			case 0x80A8: int(0); // SAMPLE_BUFFERS
			case 0x80A9: int(0); // SAMPLES
			case 0x84E0: int(WebGl.TEXTURE0 + activeTexUnit); // ACTIVE_TEXTURE
			case 0x0CF5: int(unpackAlignment);
			case 0x0D05: int(packAlignment);
			case 0x9240: unpackFlipY;
			case 0x9241: unpackPremultiplyAlpha;
			case 0x86A3: TypedArrays.ofBytes(Bytes.alloc(0), TypedArrays.UINT32); // COMPRESSED_TEXTURE_FORMATS
			case 0x8B8D: currentProgram == null ? null : new JsDom(proto("WebGLProgram"), currentProgram);
			case 0x8894: arrayBuffer == null ? null : new JsDom(proto("WebGLBuffer"), arrayBuffer);
			case 0x8895: vao.elementBuffer == null ? null : new JsDom(proto("WebGLBuffer"), vao.elementBuffer);
			case 0x8CA6: boundFbo == null ? null : new JsDom(proto("WebGLFramebuffer"), boundFbo);
			case 0x8CA7: boundRb == null ? null : new JsDom(proto("WebGLRenderbuffer"), boundRb);
			case 0x8069: var t = tex2DUnits[activeTexUnit]; t == null ? null : new JsDom(proto("WebGLTexture"), t);
			case 0x8B9A: int(WebGl.UNSIGNED_BYTE); // IMPLEMENTATION_COLOR_READ_TYPE
			case 0x8B9B: int(WebGl.RGBA); // IMPLEMENTATION_COLOR_READ_FORMAT
			case _: int(0);
		};
	}

	public function getExtension(name:String):Null<JsObject> {
		if (extCache.exists(name)) return extCache.get(name);
		var o:Null<JsObject> = switch name {
			case "OES_element_index_uint" | "OES_texture_float" | "OES_texture_float_linear"
				| "OES_texture_half_float_linear" | "EXT_shader_texture_lod":
				new JsObject(Builtins.ObjectProto);
			case "OES_standard_derivatives":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("FRAGMENT_SHADER_DERIVATIVE_HINT_OES", (0x8B8B : Float), Attr.READONLY | Attr.LOCKED);
				e;
			case "OES_texture_half_float":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("HALF_FLOAT_OES", (0x8D61 : Float), Attr.READONLY | Attr.LOCKED);
				e;
			case "EXT_blend_minmax":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("MIN_EXT", (0x8007 : Float), Attr.READONLY | Attr.LOCKED);
				e.setOwn("MAX_EXT", (0x8008 : Float), Attr.READONLY | Attr.LOCKED);
				e;
			case "WEBGL_depth_texture":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("UNSIGNED_INT_24_8_WEBGL", (0x84FA : Float), Attr.READONLY | Attr.LOCKED);
				e;
			case "WEBGL_debug_renderer_info":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("UNMASKED_VENDOR_WEBGL", (0x9245 : Float), Attr.READONLY | Attr.LOCKED);
				e.setOwn("UNMASKED_RENDERER_WEBGL", (0x9246 : Float), Attr.READONLY | Attr.LOCKED);
				e;
			case "OES_vertex_array_object":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("VERTEX_ARRAY_BINDING_OES", (0x85B5 : Float), Attr.READONLY | Attr.LOCKED);
				e.setOwn("createVertexArrayOES", Builtins.native("createVertexArrayOES", 0, (_, _, _) -> new JsDom(proto("WebGLVertexArrayObjectOES"), new GlVao())), 0);
				e.setOwn("deleteVertexArrayOES", Builtins.native("deleteVertexArrayOES", 1, (_, a, _) -> {
					var v = of(arg(a, 0), GlVao, "WebGLVertexArrayObjectOES", true);
					if (v != null) { v.deleted = true; if (vao == v) vao = defaultVao; }
					return undef();
				}), 0);
				e.setOwn("isVertexArrayOES", Builtins.native("isVertexArrayOES", 1, (_, a, _) -> WebGl.isDomOf(arg(a, 0), GlVao)), 0);
				e.setOwn("bindVertexArrayOES", Builtins.native("bindVertexArrayOES", 1, (_, a, _) -> {
					var v = of(arg(a, 0), GlVao, "WebGLVertexArrayObjectOES", true);
					vao = v == null ? defaultVao : v;
					return undef();
				}), 0);
				e;
			case "ANGLE_instanced_arrays":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("VERTEX_ATTRIB_ARRAY_DIVISOR_ANGLE", (0x88FE : Float), Attr.READONLY | Attr.LOCKED);
				e.setOwn("vertexAttribDivisorANGLE", Builtins.native("vertexAttribDivisorANGLE", 2, (_, a, _) -> {
					var idx = ulong(arg(a, 0)), div = ulong(arg(a, 1));
					if (idx >= 0 && idx < vao.attribs.length) vao.attribs[idx].divisor = div;
					return undef();
				}), 0);
				e.setOwn("drawArraysInstancedANGLE", Builtins.native("drawArraysInstancedANGLE", 4, (_, a, _) -> {
					drawArrays(ulong(arg(a, 0)), long(arg(a, 1)), long(arg(a, 2)), long(arg(a, 3)));
					return undef();
				}), 0);
				e.setOwn("drawElementsInstancedANGLE", Builtins.native("drawElementsInstancedANGLE", 5, (_, a, _) -> {
					drawElements(ulong(arg(a, 0)), long(arg(a, 1)), ulong(arg(a, 2)), long(arg(a, 3)), long(arg(a, 4)));
					return undef();
				}), 0);
				e;
			case "WEBGL_lose_context":
				var e = new JsObject(Builtins.ObjectProto);
				e.setOwn("loseContext", Builtins.native("loseContext", 0, (_, _, _) -> { contextLost = true; return undef(); }), 0);
				e.setOwn("restoreContext", Builtins.native("restoreContext", 0, (_, _, _) -> { contextLost = false; return undef(); }), 0);
				e;
			case _: null;
		};
		if (o != null) extCache.set(name, o);
		return o;
	}

	// ---- Shaders & Programs ----

	public function compileShader(sh:GlShader) {
		var stage:Stage = sh.type == WebGl.VERTEX_SHADER ? Vertex : Fragment;
		var parsed = GlslEs.parse(sh.source, stage);
		sh.parsed = parsed;
		sh.compiled = parsed.ok;
		sh.infoLog = parsed.infoLog;
	}

	public function linkProgram(p:GlProgram) {
		p.linked = false;
		p.pipelines.clear();
		if (p.vs == null || p.fs == null || !p.vs.compiled || !p.fs.compiled || p.vs.parsed == null || p.fs.parsed == null) {
			p.infoLog = "Program missing compiled vertex or fragment shader";
			return;
		}
		var res = GlslEs.link(p.vs.parsed, p.fs.parsed, p.boundAttribs);
		if (!res.ok || res.vertexCode == null || res.fragmentCode == null) {
			p.infoLog = res.infoLog;
			return;
		}
		try {
			p.vsModule = gfx.createShader({stage: Vertex, code: res.vertexCode});
			p.fsModule = gfx.createShader({stage: Fragment, code: res.fragmentCode});
			p.attribs = res.attribs;
			p.uniforms = res.uniforms;
			p.samplers = res.samplers;
			p.uboSize = res.uboSize;
			p.uboBytes = res.uboSize > 0 ? Bytes.alloc(res.uboSize) : null;
			var totalSamplers = 0;
			for (s in res.samplers) totalSamplers += s.size;
			p.samplerUnits = [for (_ in 0...totalSamplers) 0];
			p.linked = true;
			p.infoLog = "";
		} catch (e:Dynamic) {
			p.infoLog = Std.string(e);
			p.linked = false;
		}
	}

	// ---- Uniforms ----

	function resolveLoc(v:Dynamic):Null<GlUniformLoc> {
		if (v == null || absent(v)) return null;
		var loc = of(v, GlUniformLoc, "WebGLUniformLocation", true);
		if (loc == null || loc.program != currentProgram) {
			if (loc != null) lastError = WebGl.INVALID_OPERATION;
			return null;
		}
		return loc;
	}

	public function setUniformF(locVal:Dynamic, comps:Int, x:Float, y:Float, z:Float, w:Float) {
		var loc = resolveLoc(locVal);
		if (loc == null || loc.info.isSampler || loc.program.uboBytes == null) return;
		var b = loc.program.uboBytes;
		var off = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
		if (off + comps * 4 > b.length) return;
		b.setFloat(off, x);
		if (comps >= 2) b.setFloat(off + 4, y);
		if (comps >= 3) b.setFloat(off + 8, z);
		if (comps >= 4) b.setFloat(off + 12, w);
	}

	public function setUniformI(locVal:Dynamic, comps:Int, x:Int, y:Int, z:Int, w:Int) {
		var loc = resolveLoc(locVal);
		if (loc == null) return;
		if (loc.info.isSampler) {
			var slot = loc.info.samplerSlot + loc.arrayIndex;
			if (slot >= 0 && slot < loc.program.samplerUnits.length) loc.program.samplerUnits[slot] = x;
			return;
		}
		var b = loc.program.uboBytes;
		if (b == null) return;
		var off = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
		if (off + comps * 4 > b.length) return;
		b.setInt32(off, x);
		if (comps >= 2) b.setInt32(off + 4, y);
		if (comps >= 3) b.setInt32(off + 8, z);
		if (comps >= 4) b.setInt32(off + 12, w);
	}

	public function setUniformFv(locVal:Dynamic, comps:Int, dataVal:Dynamic) {
		var loc = resolveLoc(locVal);
		if (loc == null || loc.info.isSampler || loc.program.uboBytes == null) return;
		var b = loc.program.uboBytes;
		var maxElems = loc.info.size - loc.arrayIndex;
		if (maxElems <= 0) return;
		// Fast path for Float32Array
		if (Std.isOfType(dataVal, JsTypedArray) && (dataVal : JsTypedArray).kind == TypedArrays.FLOAT32) {
			var ta:JsTypedArray = cast dataVal;
			var count = Std.int(ta.length() / comps);
			if (count > maxElems) count = maxElems;
			var src = ta.buffer.data;
			var baseOff = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
			if (comps == 4 && loc.info.elemStride == 16) {
				var nbytes = count * 16;
				if (baseOff + nbytes <= b.length) b.blit(baseOff, src, ta.offset, nbytes);
				return;
			}
			for (i in 0...count) {
				var dstOff = baseOff + i * loc.info.elemStride;
				var srcOff = ta.offset + i * comps * 4;
				for (k in 0...comps) b.setFloat(dstOff + k * 4, src.getFloat(srcOff + k * 4));
			}
			return;
		}
		var vals = WebGl.readFloats(dataVal);
		var count = Std.int(vals.length / comps);
		if (count > maxElems) count = maxElems;
		var baseOff = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
		for (i in 0...count) {
			var dstOff = baseOff + i * loc.info.elemStride;
			for (k in 0...comps) b.setFloat(dstOff + k * 4, vals[i * comps + k]);
		}
	}

	public function setUniformIv(locVal:Dynamic, comps:Int, dataVal:Dynamic) {
		var loc = resolveLoc(locVal);
		if (loc == null) return;
		var vals = WebGl.readInts(dataVal);
		var maxElems = loc.info.size - loc.arrayIndex;
		var count = Std.int(vals.length / comps);
		if (count > maxElems) count = maxElems;
		if (loc.info.isSampler) {
			for (i in 0...count) {
				var slot = loc.info.samplerSlot + loc.arrayIndex + i;
				if (slot >= 0 && slot < loc.program.samplerUnits.length) loc.program.samplerUnits[slot] = vals[i];
			}
			return;
		}
		var b = loc.program.uboBytes;
		if (b == null) return;
		var baseOff = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
		for (i in 0...count) {
			var dstOff = baseOff + i * loc.info.elemStride;
			for (k in 0...comps) b.setInt32(dstOff + k * 4, vals[i * comps + k]);
		}
	}

	public function setUniformMat(locVal:Dynamic, dim:Int, transpose:Bool, dataVal:Dynamic) {
		var loc = resolveLoc(locVal);
		if (loc == null || loc.info.isSampler || loc.program.uboBytes == null) return;
		var b = loc.program.uboBytes;
		var elemsPerMat = dim * dim;
		var maxMats = loc.info.size - loc.arrayIndex;
		if (maxMats <= 0) return;

		// Fast path for non-transposed mat4 Float32Array
		if (dim == 4 && !transpose && Std.isOfType(dataVal, JsTypedArray) && (dataVal : JsTypedArray).kind == TypedArrays.FLOAT32) {
			var ta:JsTypedArray = cast dataVal;
			var count = Std.int(ta.length() / 16);
			if (count > maxMats) count = maxMats;
			var baseOff = loc.info.offset + loc.arrayIndex * 64;
			var nbytes = count * 64;
			if (baseOff + nbytes <= b.length) b.blit(baseOff, ta.buffer.data, ta.offset, nbytes);
			return;
		}

		var vals = WebGl.readFloats(dataVal);
		var count = Std.int(vals.length / elemsPerMat);
		if (count > maxMats) count = maxMats;
		var baseOff = loc.info.offset + loc.arrayIndex * loc.info.elemStride;
		for (m in 0...count) {
			var mSrc = m * elemsPerMat;
			var mDst = baseOff + m * loc.info.elemStride;
			for (col in 0...dim) {
				var colDst = mDst + col * 16;
				for (row in 0...dim) {
					var v = transpose ? vals[mSrc + row * dim + col] : vals[mSrc + col * dim + row];
					b.setFloat(colDst + row * 4, v);
				}
			}
		}
	}

	// ---- Buffers ----

	function targetBuffer(target:Int):Null<GlBuffer>
		return target == WebGl.ARRAY_BUFFER ? arrayBuffer : target == WebGl.ELEMENT_ARRAY_BUFFER ? vao.elementBuffer : null;

	public function bufferData(target:Int, sizeOrData:Dynamic, usage:Int) {
		var buf = targetBuffer(target);
		if (buf == null) { lastError = WebGl.INVALID_OPERATION; return; }
		buf.usage = usage;
		if (sizeOrData == null || absent(sizeOrData)) {
			buf.size = 0;
			buf.cpuBytes = Bytes.alloc(0);
		} else if (!isObject(sizeOrData)) {
			var sz = long(sizeOrData);
			if (sz < 0) { lastError = WebGl.INVALID_VALUE; return; }
			buf.size = sz;
			buf.cpuBytes = Bytes.alloc(sz);
		} else {
			var sl = WebGpu.extractBytes(sizeOrData);
			buf.size = sl.length;
			buf.cpuBytes = Bytes.alloc(sl.length);
			if (sl.length > 0) buf.cpuBytes.blit(0, sl.bytes, sl.offset, sl.length);
		}
		buf.dirty = true;
		buf.version++;
	}

	public function bufferSubData(target:Int, offset:Int, dataVal:Dynamic) {
		var buf = targetBuffer(target);
		if (buf == null) { lastError = WebGl.INVALID_OPERATION; return; }
		if (offset < 0) { lastError = WebGl.INVALID_VALUE; return; }
		var sl = WebGpu.extractBytes(dataVal);
		if (offset + sl.length > buf.size) { lastError = WebGl.INVALID_VALUE; return; }
		if (sl.length > 0) {
			buf.cpuBytes.blit(offset, sl.bytes, sl.offset, sl.length);
			buf.dirty = true;
			buf.version++;
		}
	}

	public function deleteBuffer(b:GlBuffer) {
		b.deleted = true;
		if (arrayBuffer == b) arrayBuffer = null;
		if (vao.elementBuffer == b) vao.elementBuffer = null;
		if (b.gfxBuf != null) {
			destroyBuf(b.gfxBuf);
			b.gfxBuf = null;
		}
		allBuffers.remove(b);
	}

	public function setConstAttrib(idx:Int, x:Float, y:Float, z:Float, w:Float) {
		if (idx < 0 || idx >= vao.attribs.length) { lastError = WebGl.INVALID_VALUE; return; }
		var st = vao.attribs[idx];
		st.val0 = x;
		st.val1 = y;
		st.val2 = z;
		st.val3 = w;
	}

	public function getVertexAttrib(idx:Int, pname:Int):Dynamic {
		if (idx < 0 || idx >= vao.attribs.length) { lastError = WebGl.INVALID_VALUE; return null; }
		var st = vao.attribs[idx];
		return switch pname {
			case 0x8622: st.enabled;
			case 0x8623: int(st.size);
			case 0x8624: int(st.stride);
			case 0x8625: int(st.type);
			case 0x886A: st.normalized;
			case 0x889F: st.buffer == null ? null : new JsDom(proto("WebGLBuffer"), st.buffer);
			case 0x88FE: int(st.divisor);
			case 0x8626: TypedArrays.ofBytes(floatsToBytes([st.val0, st.val1, st.val2, st.val3]), TypedArrays.FLOAT32);
			case _: null;
		};
	}

	// ---- Textures ----

	function targetTexture(target:Int):Null<GlTexture> {
		if (target == WebGl.TEXTURE_2D) return tex2DUnits[activeTexUnit];
		if (target == WebGl.TEXTURE_CUBE_MAP || (target >= WebGl.TEXTURE_CUBE_MAP_POSITIVE_X && target <= WebGl.TEXTURE_CUBE_MAP_NEGATIVE_Z)) {
			return texCubeUnits[activeTexUnit];
		}
		return null;
	}

	public function texImage2D(a:Array<Dynamic>) {
		var target = ulong(a[0]);
		var level = long(a[1]);
		var tex = targetTexture(target);
		if (tex == null) { lastError = WebGl.INVALID_OPERATION; return; }
		var isCubeFace = target >= WebGl.TEXTURE_CUBE_MAP_POSITIVE_X && target <= WebGl.TEXTURE_CUBE_MAP_NEGATIVE_Z;
		var faceLayer = isCubeFace ? (target - WebGl.TEXTURE_CUBE_MAP_POSITIVE_X) : 0;

		var w = 0, h = 0, format = WebGl.RGBA, type = WebGl.UNSIGNED_BYTE;
		var rgbaBytes:Null<Bytes> = null;
		var gfxFmt:TextureFormat = RGBA8;

		if (a.length >= 9) {
			w = long(a[3]);
			h = long(a[4]);
			format = ulong(a[6]);
			type = ulong(a[7]);
			var pixelsVal:Dynamic = a[8];
			if (format == WebGl.DEPTH_COMPONENT || format == WebGl.DEPTH_STENCIL) {
				gfxFmt = Depth32F;
			} else if (type == WebGl.FLOAT) {
				gfxFmt = RGBA32F;
			}
			if (pixelsVal != null && !absent(pixelsVal)) {
				var sl = WebGpu.extractBytes(pixelsVal);
				rgbaBytes = unpackPixels(sl.bytes, sl.offset, w, h, format, type, gfxFmt);
			}
		} else {
			// 6-arg overload: (target, level, internalformat, format, type, source)
			format = ulong(a[3]);
			type = ulong(a[4]);
			var srcObj:Dynamic = a[5];
			var decoded = extractImageSource(srcObj);
			if (decoded == null) return;
			w = decoded.w;
			h = decoded.h;
			rgbaBytes = decoded.bytes;
		}

		if (w <= 0 || h <= 0) return;

		if (level == 0) {
			var wantTarget = rgbaBytes == null || gfxFmt.depth;
			var wantMips = !wantTarget && gfxFmt.filterable && !isCubeFace && isPot(w) && isPot(h) ? 0 : 1;
			var needsNew = tex.gfxTex == null || tex.width != w || tex.height != h || tex.format != gfxFmt
				|| tex.isTarget != wantTarget || tex.isCube != isCubeFace;
			if (needsNew) {
				tex.dispose();
				tex.width = w;
				tex.height = h;
				tex.format = gfxFmt;
				tex.isTarget = wantTarget;
				tex.isCube = isCubeFace;
				tex.mipLevels = wantMips;
				tex.hasMips = false;
				tex.gfxTex = createTex({
					width: w,
					height: h,
					format: gfxFmt,
					mipLevels: wantMips,
					renderTarget: wantTarget,
					cube: isCubeFace
				});
			}
			if (rgbaBytes != null && !wantTarget) {
				gfx.writeTexture(tex.gfxTex, rgbaBytes, 0, 0, w, h, 0, 0, faceLayer);
			}
			tex.hasData = true;
		} else if (tex.gfxTex != null && !tex.isTarget && rgbaBytes != null) {
			try gfx.writeTexture(tex.gfxTex, rgbaBytes, 0, 0, w, h, 0, level, faceLayer) catch (_:Dynamic) {}
		}
	}

	public function texSubImage2D(a:Array<Dynamic>) {
		var target = ulong(a[0]);
		var level = long(a[1]);
		var xoff = long(a[2]);
		var yoff = long(a[3]);
		var tex = targetTexture(target);
		if (tex == null || tex.gfxTex == null) { lastError = WebGl.INVALID_OPERATION; return; }
		var isCubeFace = target >= WebGl.TEXTURE_CUBE_MAP_POSITIVE_X && target <= WebGl.TEXTURE_CUBE_MAP_NEGATIVE_Z;
		var faceLayer = isCubeFace ? (target - WebGl.TEXTURE_CUBE_MAP_POSITIVE_X) : 0;

		var w = 0, h = 0;
		var rgbaBytes:Null<Bytes> = null;
		if (a.length >= 9) {
			w = long(a[4]);
			h = long(a[5]);
			var format = ulong(a[6]);
			var type = ulong(a[7]);
			var pixelsVal:Dynamic = a[8];
			if (pixelsVal != null && !absent(pixelsVal)) {
				var sl = WebGpu.extractBytes(pixelsVal);
				rgbaBytes = unpackPixels(sl.bytes, sl.offset, w, h, format, type, tex.format);
			}
		} else {
			var decoded = extractImageSource(a[6]);
			if (decoded == null) return;
			w = decoded.w;
			h = decoded.h;
			rgbaBytes = decoded.bytes;
		}
		if (rgbaBytes == null || w <= 0 || h <= 0) return;
		if (tex.isTarget) {
			// Metal render target textures cannot be written with writeTexture; recreate as sampled texture
			var tw = tex.width, th = tex.height, tf = tex.format;
			tex.dispose();
			tex.isTarget = false;
			tex.mipLevels = 1;
			tex.gfxTex = createTex({width: tw, height: th, format: tf, mipLevels: 1, renderTarget: false, cube: tex.isCube});
		}
		try gfx.writeTexture(tex.gfxTex, rgbaBytes, xoff, yoff, w, h, 0, level, faceLayer) catch (_:Dynamic) {}
	}

	function extractImageSource(srcObj:Dynamic):Null<{w:Int, h:Int, bytes:Bytes}> {
		if (srcObj == null || absent(srcObj)) return null;
		if (Std.isOfType(srcObj, JsDom)) {
			var tgt:Dynamic = (srcObj : JsDom).target;
			if (Std.isOfType(tgt, ImageData)) {
				var id:ImageData = cast tgt;
				return {w: id.width, h: id.height, bytes: unpackPixels(id.bytes, 0, id.width, id.height, WebGl.RGBA, WebGl.UNSIGNED_BYTE, RGBA8)};
			}
			if (Std.isOfType(tgt, HTMLCanvasElement)) {
				var el:HTMLCanvasElement = cast tgt;
				var ts = Std.downcast(@:privateAccess el.surface, TextureSurface);
				var bm = ts != null ? (ts.bitmap() ?? ts.read()) : Canvases.decodeBitmap(srcObj);
				if (bm != null) return bitmapToRgba(bm);
			}
		}
		var bm = try Canvases.decodeBitmap(srcObj) catch (_:Dynamic) null;
		if (bm != null) return bitmapToRgba(bm);
		return null;
	}

	function bitmapToRgba(bm:Bitmap):{w:Int, h:Int, bytes:Bytes} {
		var w = bm.width, h = bm.height;
		var out = Bytes.alloc(w * h * 4);
		var src = bm.pixels;
		for (y in 0...h) {
			var sy = unpackFlipY ? (h - 1 - y) : y;
			for (x in 0...w) {
				var si = (sy * w + x) * 4;
				var di = (y * w + x) * 4;
				var r = src.get(si), g = src.get(si + 1), b = src.get(si + 2), a = src.get(si + 3);
				if (!unpackPremultiplyAlpha && a > 0 && a < 255) {
					r = Std.int(Math.min(255, Math.round(r * 255.0 / a)));
					g = Std.int(Math.min(255, Math.round(g * 255.0 / a)));
					b = Std.int(Math.min(255, Math.round(b * 255.0 / a)));
				}
				out.set(di, r);
				out.set(di + 1, g);
				out.set(di + 2, b);
				out.set(di + 3, a);
			}
		}
		return {w: w, h: h, bytes: out};
	}

	function unpackPixels(src:Bytes, srcOff:Int, w:Int, h:Int, format:Int, type:Int, dstFmt:TextureFormat):Bytes {
		if (dstFmt == RGBA32F && type == WebGl.FLOAT) {
			var comps = switch format {
				case WebGl.RGBA: 4;
				case WebGl.RGB: 3;
				case WebGl.LUMINANCE_ALPHA: 2;
				case _: 1;
			};
			var rowStride = w * comps * 4;
			var out = Bytes.alloc(w * h * 16);
			for (y in 0...h) {
				var sy = unpackFlipY ? (h - 1 - y) : y;
				var rOff = srcOff + sy * rowStride;
				for (x in 0...w) {
					var si = rOff + x * comps * 4;
					var di = (y * w + x) * 16;
					var r = 0.0, g = 0.0, b = 0.0, a = 1.0;
					switch format {
						case WebGl.RGBA: r = src.getFloat(si); g = src.getFloat(si + 4); b = src.getFloat(si + 8); a = src.getFloat(si + 12);
						case WebGl.RGB: r = src.getFloat(si); g = src.getFloat(si + 4); b = src.getFloat(si + 8);
						case WebGl.ALPHA: a = src.getFloat(si);
						case WebGl.LUMINANCE: r = g = b = src.getFloat(si);
						case WebGl.LUMINANCE_ALPHA: r = g = b = src.getFloat(si); a = src.getFloat(si + 4);
						case _: r = src.getFloat(si);
					}
					out.setFloat(di, r);
					out.setFloat(di + 4, g);
					out.setFloat(di + 8, b);
					out.setFloat(di + 12, a);
				}
			}
			return out;
		}

		// RGBA8 output
		var out = Bytes.alloc(w * h * 4);
		if (format == WebGl.RGBA && type == WebGl.UNSIGNED_BYTE && !unpackFlipY && !unpackPremultiplyAlpha) {
			var rowBytes = w * 4;
			var alignedRow = ((rowBytes + unpackAlignment - 1) & ~(unpackAlignment - 1));
			if (alignedRow == rowBytes && srcOff + rowBytes * h <= src.length) {
				out.blit(0, src, srcOff, rowBytes * h);
				return out;
			}
		}

		var bpp = switch type {
			case WebGl.UNSIGNED_SHORT_5_6_5 | WebGl.UNSIGNED_SHORT_4_4_4_4 | WebGl.UNSIGNED_SHORT_5_5_5_1: 2;
			case _:
				switch format {
					case WebGl.RGBA: 4;
					case WebGl.RGB: 3;
					case WebGl.LUMINANCE_ALPHA: 2;
					case _: 1;
				};
		};
		var rawRow = w * bpp;
		var alignedRow = (rawRow + unpackAlignment - 1) & ~(unpackAlignment - 1);

		for (y in 0...h) {
			var sy = unpackFlipY ? (h - 1 - y) : y;
			var rowBase = srcOff + sy * alignedRow;
			for (x in 0...w) {
				var si = rowBase + x * bpp;
				var di = (y * w + x) * 4;
				var r = 0, g = 0, b = 0, a = 255;
				if (si + bpp <= src.length) {
					switch type {
						case WebGl.UNSIGNED_SHORT_5_6_5:
							var v = src.getUInt16(si);
							r = ((v >> 11) & 31) * 255 >> 5;
							g = ((v >> 5) & 63) * 255 >> 6;
							b = (v & 31) * 255 >> 5;
						case WebGl.UNSIGNED_SHORT_4_4_4_4:
							var v = src.getUInt16(si);
							r = ((v >> 12) & 15) * 17;
							g = ((v >> 8) & 15) * 17;
							b = ((v >> 4) & 15) * 17;
							a = (v & 15) * 17;
						case WebGl.UNSIGNED_SHORT_5_5_5_1:
							var v = src.getUInt16(si);
							r = ((v >> 11) & 31) * 255 >> 5;
							g = ((v >> 6) & 31) * 255 >> 5;
							b = ((v >> 1) & 31) * 255 >> 5;
							a = (v & 1) != 0 ? 255 : 0;
						case _:
							switch format {
								case WebGl.RGBA: r = src.get(si); g = src.get(si + 1); b = src.get(si + 2); a = src.get(si + 3);
								case WebGl.RGB: r = src.get(si); g = src.get(si + 1); b = src.get(si + 2);
								case WebGl.ALPHA: a = src.get(si);
								case WebGl.LUMINANCE: r = g = b = src.get(si);
								case WebGl.LUMINANCE_ALPHA: r = g = b = src.get(si); a = src.get(si + 1);
								case _: r = src.get(si);
							}
					}
				}
				if (unpackPremultiplyAlpha && a < 255) {
					r = (r * a + 127) >> 8;
					g = (g * a + 127) >> 8;
					b = (b * a + 127) >> 8;
				}
				out.set(di, r);
				out.set(di + 1, g);
				out.set(di + 2, b);
				out.set(di + 3, a);
			}
		}
		return out;
	}

	public function texParam(target:Int, pname:Int, param:Int) {
		var tex = targetTexture(target);
		if (tex == null) { lastError = WebGl.INVALID_OPERATION; return; }
		switch pname {
			case WebGl.TEXTURE_MIN_FILTER: tex.minFilter = param;
			case WebGl.TEXTURE_MAG_FILTER: tex.magFilter = param;
			case WebGl.TEXTURE_WRAP_S: tex.wrapS = param;
			case WebGl.TEXTURE_WRAP_T: tex.wrapT = param;
			case _:
		}
	}

	public function getTexParam(target:Int, pname:Int):Dynamic {
		var tex = targetTexture(target);
		if (tex == null) return null;
		return switch pname {
			case WebGl.TEXTURE_MIN_FILTER: int(tex.minFilter);
			case WebGl.TEXTURE_MAG_FILTER: int(tex.magFilter);
			case WebGl.TEXTURE_WRAP_S: int(tex.wrapS);
			case WebGl.TEXTURE_WRAP_T: int(tex.wrapT);
			case _: null;
		};
	}

	public function generateMipmap(target:Int) {
		var tex = targetTexture(target);
		if (tex == null || tex.gfxTex == null) { lastError = WebGl.INVALID_OPERATION; return; }
		if (tex.format.filterable && tex.mipLevels == 0) {
			try {
				gfx.generateMips(tex.gfxTex);
				tex.hasMips = true;
			} catch (_:Dynamic) {}
		}
	}

	public function deleteTexture(tex:GlTexture) {
		tex.deleted = true;
		for (i in 0...tex2DUnits.length) if (tex2DUnits[i] == tex) tex2DUnits[i] = null;
		for (i in 0...texCubeUnits.length) if (texCubeUnits[i] == tex) texCubeUnits[i] = null;
		tex.dispose();
		allTextures.remove(tex);
	}

	function getSampler(tex:Null<GlTexture>):Sampler {
		var filter:Filter = Linear;
		var mipFilter:Null<Filter> = null;
		var wrap:Wrap = Clamp;
		if (tex != null) {
			var nearest = tex.magFilter == WebGl.NEAREST || tex.minFilter == WebGl.NEAREST || tex.minFilter == WebGl.NEAREST_MIPMAP_NEAREST;
			filter = (!tex.format.filterable || nearest) ? Nearest : Linear;
			if (tex.hasMips && tex.format.filterable) {
				if (tex.minFilter == WebGl.NEAREST_MIPMAP_NEAREST || tex.minFilter == WebGl.LINEAR_MIPMAP_NEAREST) mipFilter = Nearest;
				else if (tex.minFilter == WebGl.NEAREST_MIPMAP_LINEAR || tex.minFilter == WebGl.LINEAR_MIPMAP_LINEAR) mipFilter = Linear;
			}
			wrap = switch tex.wrapS {
				case WebGl.REPEAT: Repeat;
				case WebGl.MIRRORED_REPEAT: Mirror;
				case _: Clamp;
			};
		}
		var key = (filter == Nearest ? "N" : "L") + (mipFilter == null ? "0" : mipFilter == Nearest ? "N" : "L") + (wrap == Repeat ? "R" : wrap == Mirror ? "M" : "C");
		var s = samplers.get(key);
		if (s == null) {
			s = gfx.createSampler({filter: filter, mipFilter: mipFilter, wrap: wrap});
			samplers.set(key, s);
		}
		return s;
	}

	function ensureFallbackTex(cube:Bool):Texture {
		if (cube) {
			if (fallbackCubeTex == null) {
				var px = Bytes.alloc(6 * 4);
				for (i in 0...6) px.set(i * 4 + 3, 255);
				fallbackCubeTex = createTex({width: 1, height: 1, format: RGBA8, mipLevels: 1, cube: true, data: px});
			}
			return fallbackCubeTex;
		}
		if (fallbackTex == null) {
			var px = Bytes.alloc(4);
			px.set(3, 255);
			fallbackTex = createTex({width: 1, height: 1, format: RGBA8, mipLevels: 1, data: px});
		}
		return fallbackTex;
	}

	// ---- Framebuffers & Renderbuffers ----

	public function attachFboTexture(fb:GlFramebuffer, att:Int, tex:Null<GlTexture>) {
		if (tex != null && tex.width > 0 && tex.height > 0 && !tex.isTarget) {
			// Recreate as renderTarget texture for Metal/D3D11 FBO compatibility
			var w = tex.width, h = tex.height, fmt = tex.format;
			tex.dispose();
			tex.isTarget = true;
			tex.mipLevels = 1;
			tex.gfxTex = createTex({width: w, height: h, format: fmt, mipLevels: 1, renderTarget: true});
		}
		if (att == WebGl.COLOR_ATTACHMENT0) {
			fb.colorTex = tex;
			fb.colorRb = null;
			fb.colorCleared = false;
		} else if (att == WebGl.DEPTH_ATTACHMENT || att == WebGl.DEPTH_STENCIL_ATTACHMENT) {
			fb.depthTex = tex;
			fb.depthRb = null;
			fb.depthCleared = false;
		}
	}

	public function attachFboRenderbuffer(fb:GlFramebuffer, att:Int, rb:Null<GlRenderbuffer>) {
		if (att == WebGl.COLOR_ATTACHMENT0) {
			fb.colorRb = rb;
			fb.colorTex = null;
			fb.colorCleared = false;
		} else if (att == WebGl.DEPTH_ATTACHMENT || att == WebGl.DEPTH_STENCIL_ATTACHMENT) {
			fb.depthRb = rb;
			fb.depthTex = null;
			fb.depthCleared = false;
		}
	}

	public function renderbufferStorage(rb:GlRenderbuffer, internalFormat:Int, w:Int, h:Int) {
		rb.dispose();
		rb.width = w;
		rb.height = h;
		rb.internalFormat = internalFormat;
		if (w <= 0 || h <= 0) return;
		var isDepth = internalFormat == WebGl.DEPTH_COMPONENT16 || internalFormat == WebGl.DEPTH_COMPONENT || internalFormat == WebGl.DEPTH_STENCIL || internalFormat == 0x88F0;
		rb.format = isDepth ? Depth32F : RGBA8;
		rb.gfxTex = createTex({width: w, height: h, format: rb.format, mipLevels: 1, renderTarget: true});
	}

	public function deleteRenderbuffer(rb:GlRenderbuffer) {
		rb.deleted = true;
		if (boundRb == rb) boundRb = null;
		rb.dispose();
		allRenderbuffers.remove(rb);
	}

	public function checkFramebufferStatus():Int {
		if (boundFbo == null) return WebGl.FRAMEBUFFER_COMPLETE;
		var ct = fboColorTarget(boundFbo);
		var dt = fboDepthTarget(boundFbo);
		if (ct == null && dt == null) return WebGl.FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT;
		return WebGl.FRAMEBUFFER_COMPLETE;
	}

	function fboColorTarget(fb:GlFramebuffer):Null<Texture> {
		if (fb.colorTex != null) return fb.colorTex.gfxTex;
		if (fb.colorRb != null) return fb.colorRb.gfxTex;
		return null;
	}

	function fboDepthTarget(fb:GlFramebuffer):Null<Texture> {
		if (fb.depthTex != null) return fb.depthTex.gfxTex;
		if (fb.depthRb != null) return fb.depthRb.gfxTex;
		return null;
	}

	function fboSize(fb:GlFramebuffer):{w:Int, h:Int, fmt:TextureFormat} {
		if (fb.colorTex != null) return {w: fb.colorTex.width, h: fb.colorTex.height, fmt: fb.colorTex.format};
		if (fb.colorRb != null) return {w: fb.colorRb.width, h: fb.colorRb.height, fmt: fb.colorRb.format};
		if (fb.depthTex != null) return {w: fb.depthTex.width, h: fb.depthTex.height, fmt: RGBA8};
		if (fb.depthRb != null) return {w: fb.depthRb.width, h: fb.depthRb.height, fmt: RGBA8};
		return {w: 0, h: 0, fmt: RGBA8};
	}

	// ---- Clear & Draw ----

	public function clear(mask:Int) {
		if (destroyed || contextLost) return;
		var clearColor = (mask & WebGl.COLOR_BUFFER_BIT) != 0;
		var clearDepth = (mask & WebGl.DEPTH_BUFFER_BIT) != 0;
		if (!clearColor && !clearDepth) return;

		var colorTex:Null<Texture> = null;
		var depthTex:Null<Texture> = null;
		if (boundFbo == null) {
			if (!ensureDefaultTarget()) return;
			colorTex = defaultColorTex;
			depthTex = defaultDepthTex;
		} else {
			colorTex = fboColorTarget(boundFbo);
			depthTex = fboDepthTarget(boundFbo);
			if (colorTex == null) return;
		}

		var enc = gfx.beginFrame();
		if (enc == null) return;
		var pass:PassDesc = {
			colors: [{
				texture: colorTex,
				load: clearColor ? Clear : Load,
				clear: clearColor ? new Vec4(clearR, clearG, clearB, attrAlpha || boundFbo != null ? clearA : 1.0) : null
			}],
			depth: depthTex != null ? {
				texture: depthTex,
				load: clearDepth ? Clear : Load,
				clear: clearDepth ? clearD : null
			} : null
		};
		enc.beginPass(pass);
		enc.endPass();
		gfx.endFrame();

		if (boundFbo == null) {
			if (clearColor) defaultColorCleared = true;
			if (clearDepth) defaultDepthCleared = true;
			presentDefault();
		} else {
			if (clearColor) boundFbo.colorCleared = true;
			if (clearDepth) boundFbo.depthCleared = true;
		}
	}

	public function drawArrays(mode:Int, first:Int, count:Int, instances:Int) {
		if (destroyed || contextLost || currentProgram == null || !currentProgram.linked) return;
		if (count <= 0 || instances <= 0) return;
		if (cullFaceEnabled && cullFaceMode == WebGl.FRONT_AND_BACK) return;

		// Convert TRIANGLE_FAN / LINE_STRIP / LINE_LOOP to indexed triangles/lines
		if (mode == WebGl.TRIANGLE_FAN || mode == WebGl.LINE_STRIP || mode == WebGl.LINE_LOOP) {
			var idxData = expandNonIndexedTopology(mode, first, count);
			if (idxData == null) return;
			var ib = uploadScratchIndices(idxData.bytes);
			executeDraw(idxData.topology, 0, idxData.count, instances, ib, UInt32, 0);
			return;
		}
		var topo = mapTopology(mode);
		if (topo == null) { lastError = WebGl.INVALID_ENUM; return; }
		executeDraw(topo, first, count, instances, null, UInt16, 0);
	}

	public function drawElements(mode:Int, count:Int, type:Int, offset:Int, instances:Int) {
		if (destroyed || contextLost || currentProgram == null || !currentProgram.linked) return;
		if (count <= 0 || instances <= 0) return;
		if (cullFaceEnabled && cullFaceMode == WebGl.FRONT_AND_BACK) return;
		var eb = vao.elementBuffer;
		if (eb == null || eb.size <= 0) { lastError = WebGl.INVALID_OPERATION; return; }
		if (type != WebGl.UNSIGNED_BYTE && type != WebGl.UNSIGNED_SHORT && type != WebGl.UNSIGNED_INT) {
			lastError = WebGl.INVALID_ENUM;
			return;
		}

		// Handle TRIANGLE_FAN / LINE_STRIP / LINE_LOOP or UNSIGNED_BYTE indices on CPU
		if (mode == WebGl.TRIANGLE_FAN || mode == WebGl.LINE_STRIP || mode == WebGl.LINE_LOOP || type == WebGl.UNSIGNED_BYTE) {
			var idxData = convertIndexedTopology(mode, eb.cpuBytes, offset, count, type);
			if (idxData == null) return;
			var ib = uploadScratchIndices(idxData.bytes);
			executeDraw(idxData.topology, 0, idxData.count, instances, ib, UInt32, 0);
			return;
		}

		var topo = mapTopology(mode);
		if (topo == null) { lastError = WebGl.INVALID_ENUM; return; }
		var ib = eb.ensureGfx(Index);
		if (ib == null) return;
		var fmt:IndexFormat = type == WebGl.UNSIGNED_SHORT ? UInt16 : UInt32;
		executeDraw(topo, 0, count, instances, ib, fmt, offset);
	}

	function executeDraw(topo:Topology, firstVertex:Int, count:Int, instances:Int, idxBuf:Null<Buffer>, idxFmt:IndexFormat, idxOffset:Int) {
		var prog = currentProgram;
		var colorTex:Null<Texture> = null;
		var depthTex:Null<Texture> = null;
		var fbW = 0, fbH = 0;
		var colorFmt:TextureFormat = RGBA8;
		var isFbo = boundFbo != null;
		var needColorClear = false;
		var needDepthClear = false;

		if (!isFbo) {
			if (!ensureDefaultTarget()) return;
			colorTex = defaultColorTex;
			depthTex = defaultDepthTex;
			fbW = drawW;
			fbH = drawH;
			needColorClear = !defaultColorCleared;
			needDepthClear = depthTex != null && !defaultDepthCleared;
		} else {
			colorTex = fboColorTarget(boundFbo);
			depthTex = fboDepthTarget(boundFbo);
			var sz = fboSize(boundFbo);
			fbW = sz.w;
			fbH = sz.h;
			colorFmt = sz.fmt;
			if (colorTex == null || fbW <= 0 || fbH <= 0) return;
			needColorClear = !boundFbo.colorCleared;
			needDepthClear = depthTex != null && !boundFbo.depthCleared;
		}

		// Build vertex buffer layouts (grouping attributes sharing same buffer/stride/divisor)
		var layouts:Array<VertexBufferLayout> = [];
		var vbHandles:Array<Buffer> = [];
		var vbOffsets:Array<Int> = [];
		var layoutKey = new StringBuf();
		var constSlot = -1;
		var constAttrs:Array<VertexAttribute> = [];
		var hasConstDirty = false;

		for (a in prog.attribs) {
			var st = vao.attribs[a.location];
			var cols = a.type == "mat4" ? 4 : a.type == "mat3" ? 3 : a.type == "mat2" ? 2 : 1;
			if (!st.enabled || st.buffer == null || st.buffer.size <= 0) {
				// Disabled attribute: read from shared 256-byte constant attribute buffer (step: Instance)
				var base = a.location * 16;
				constAttribBytes.setFloat(base, st.val0);
				constAttribBytes.setFloat(base + 4, st.val1);
				constAttribBytes.setFloat(base + 8, st.val2);
				constAttribBytes.setFloat(base + 12, st.val3);
				hasConstDirty = true;
				for (c in 0...cols) constAttrs.push({location: a.location + c, format: Float4, offset: base});
				continue;
			}
			var directFmt = directVertexFormat(st.type, st.size, st.normalized);
			var vbHandle:Null<Buffer> = null;
			var effStride = 0;
			var attrOff = 0;
			var bufOff = 0;
			var fmt:VertexFormat = Float4;

			if (directFmt != null) {
				vbHandle = st.buffer.ensureGfx(Vertex);
				if (vbHandle == null) continue;
				effStride = st.stride > 0 ? st.stride : st.size * glTypeByteSize(st.type);
				if (st.offset >= effStride) {
					bufOff = st.offset;
					attrOff = 0;
				} else {
					bufOff = 0;
					attrOff = st.offset;
				}
				fmt = directFmt;
			} else {
				// Convert non-float / unnormalized byte/short vertex attributes into Float4 GPU buffer
				var conv = convertAttribBuffer(st, a.location);
				if (conv == null) continue;
				vbHandle = conv;
				effStride = 16;
				bufOff = 0;
				attrOff = 0;
				fmt = Float4;
			}

			var step:VertexStep = st.divisor > 0 ? Instance : Vertex;
			// Try to merge into an existing slot sharing same (vbHandle, bufOff, effStride, step)
			var slotIdx = -1;
			for (si in 0...vbHandles.length) {
				if (vbHandles[si] == vbHandle && vbOffsets[si] == bufOff && layouts[si].stride == effStride && layouts[si].step == step) {
					slotIdx = si;
					break;
				}
			}
			if (slotIdx < 0) {
				slotIdx = layouts.length;
				vbHandles.push(vbHandle);
				vbOffsets.push(bufOff);
				layouts.push({stride: effStride, step: step, attributes: []});
			}
			for (c in 0...cols) {
				layouts[slotIdx].attributes.push({location: a.location + c, format: fmt, offset: attrOff + c * 16});
			}
		}

		if (constAttrs.length > 0) {
			var needBytes = instances * 256;
			if (constAttribBuf == null || constAttribCap < needBytes) {
				if (constAttribBuf != null) destroyBuf(constAttribBuf);
				constAttribCap = needBytes;
				var rep = Bytes.alloc(needBytes);
				for (inst in 0...instances) rep.blit(inst * 256, constAttribBytes, 0, 256);
				constAttribBuf = createBuf(needBytes, Vertex, rep);
			} else if (hasConstDirty) {
				if (instances == 1) {
					gfx.writeBuffer(constAttribBuf, 0, constAttribBytes, 0, 256);
				} else {
					var rep = Bytes.alloc(needBytes);
					for (inst in 0...instances) rep.blit(inst * 256, constAttribBytes, 0, 256);
					gfx.writeBuffer(constAttribBuf, 0, rep, 0, needBytes);
				}
			}
			constSlot = layouts.length;
			vbHandles.push(constAttribBuf);
			vbOffsets.push(0);
			layouts.push({stride: 256, step: Instance, attributes: constAttrs});
		}

		for (l in layouts) {
			layoutKey.add(l.stride);
			layoutKey.add(l.step == Instance ? "I" : "V");
			for (at in l.attributes) {
				layoutKey.add(":");
				layoutKey.add(at.location);
				layoutKey.add(",");
				layoutKey.add((cast at.format : Int));
				layoutKey.add(",");
				layoutKey.add(at.offset);
			}
			layoutKey.add(";");
		}

		// Determine pipeline state
		var isGl = gfx.backend == GL || gfx.backend == WebGL2;
		var yFlip = isGl ? (isFbo ? 1.0 : -1.0) : (isFbo ? -1.0 : 1.0);
		var blend = mapBlend();
		var cull = mapCull(yFlip < 0.0);
		var depthCmp:Compare = (depthTestEnabled && depthTex != null) ? mapCompare(depthFunc) : Always;
		var dWrite = depthTestEnabled && depthMask && depthTex != null;
		var dFmt:Null<TextureFormat> = depthTex != null ? Depth32F : null;

		var pKey = layoutKey.toString() + "|" + (cast topo : Int) + "|" + (cast blend : Int) + "|" + (cast cull : Int)
			+ "|" + (cast depthCmp : Int) + "|" + (dWrite ? 1 : 0) + "|" + (cast colorFmt : Int) + "|" + (dFmt != null ? 1 : 0);

		var pipe = prog.pipelines.get(pKey);
		if (pipe == null) {
			pipe = gfx.createPipeline({
				vertex: prog.vsModule,
				fragment: prog.fsModule,
				layout: layouts,
				topology: topo,
				cull: cull,
				blend: blend,
				depthCompare: depthCmp,
				depthWrite: dWrite,
				colorFormat: colorFmt,
				depthFormat: dFmt
			});
			prog.pipelines.set(pKey, pipe);
		}

		// Fill _GlState (64 bytes at slot 1)
		var sx = vpW / fbW;
		var sy = vpH / fbH;
		var tx = (2.0 * vpX + vpW) / fbW - 1.0;
		var ty = (2.0 * vpY + vpH) / fbH - 1.0;
		glStateBytes.setFloat(0, sx);
		glStateBytes.setFloat(4, sy);
		glStateBytes.setFloat(8, tx);
		glStateBytes.setFloat(12, ty);
		glStateBytes.setFloat(16, fbW);
		glStateBytes.setFloat(20, fbH);
		glStateBytes.setFloat(24, yFlip);
		glStateBytes.setFloat(28, 0.0);
		glStateBytes.setFloat(32, scX);
		glStateBytes.setFloat(36, scY);
		glStateBytes.setFloat(40, scissorEnabled ? scW : -1.0);
		glStateBytes.setFloat(44, scissorEnabled ? scH : -1.0);
		glStateBytes.setFloat(48, depthNear);
		glStateBytes.setFloat(52, depthFar);
		glStateBytes.setFloat(56, 0.0);
		glStateBytes.setFloat(60, 0.0);

		var enc = gfx.beginFrame();
		if (enc == null) return;
		var pass:PassDesc = {
			colors: [{
				texture: colorTex,
				load: needColorClear ? Clear : Load,
				clear: needColorClear ? new Vec4(0, 0, 0, attrAlpha || isFbo ? 0 : 1) : null
			}],
			depth: depthTex != null ? {
				texture: depthTex,
				load: needDepthClear ? Clear : Load,
				clear: needDepthClear ? 1.0 : null
			} : null
		};
		enc.beginPass(pass);
		enc.setPipeline(pipe);
		if (prog.uboSize > 0 && prog.uboBytes != null) enc.setUniforms(0, prog.uboBytes, 0, prog.uboSize);
		enc.setUniforms(1, glStateBytes, 0, 64);

		// Bind samplers
		for (s in prog.samplers) {
			var isCube = s.type == "samplerCube";
			for (i in 0...s.size) {
				var slot = s.samplerSlot + i;
				var unit = slot < prog.samplerUnits.length ? prog.samplerUnits[slot] : 0;
				var glTex = (unit >= 0 && unit < 32) ? (isCube ? texCubeUnits[unit] : tex2DUnits[unit]) : null;
				var handle = (glTex != null && glTex.gfxTex != null) ? glTex.gfxTex : ensureFallbackTex(isCube);
				var samp = getSampler(glTex);
				enc.setTexture(slot, handle, samp);
			}
		}

		// Bind vertex buffers
		for (si in 0...vbHandles.length) enc.setVertexBuffer(si, vbHandles[si], vbOffsets[si]);

		if (idxBuf != null) {
			enc.setIndexBuffer(idxBuf, idxFmt, idxOffset);
			enc.drawIndexed(count, instances, 0, 0);
		} else {
			enc.draw(count, instances, firstVertex);
		}
		enc.endPass();
		gfx.endFrame();

		if (!isFbo) {
			defaultColorCleared = true;
			if (depthTex != null) defaultDepthCleared = true;
			presentDefault();
		} else {
			boundFbo.colorCleared = true;
			if (depthTex != null) boundFbo.depthCleared = true;
		}
	}

	// ---- ReadPixels ----

	public function readPixels(x:Int, y:Int, w:Int, h:Int, format:Int, type:Int, dstVal:Dynamic) {
		if (destroyed || contextLost || w <= 0 || h <= 0) return;
		var sl = WebGpu.extractBytes(dstVal);
		var srcTex:Null<Texture> = null;
		var tw = 0, th = 0;
		var isFbo = boundFbo != null;
		if (!isFbo) {
			if (!ensureDefaultTarget()) return;
			srcTex = defaultColorTex;
			tw = drawW;
			th = drawH;
		} else {
			srcTex = fboColorTarget(boundFbo);
			var sz = fboSize(boundFbo);
			tw = sz.w;
			th = sz.h;
		}
		if (srcTex == null || tw <= 0 || th <= 0) return;

		var full = Bytes.alloc(tw * th * 4);
		gfx.frameInto(srcTex);
		if (gfx.beginFrame() != null) {
			gfx.readPixels(full);
			gfx.endFrame();
		}
		gfx.frameInto(null);

		// WebGL readPixels returns rows bottom-to-top (y=0 is bottom row).
		// Default FB has row 0 at top -> flip Y.
		// Offscreen FBO on Metal/D3D11 rendered with yFlip=-1 -> row 0 is already bottom!
		var flipRows = !isFbo;
		var isFloat = type == WebGl.FLOAT;
		var dstComps = format == WebGl.RGB ? 3 : format == WebGl.ALPHA ? 1 : 4;
		var dstElemBytes = isFloat ? 4 : 1;
		var rawRow = w * dstComps * dstElemBytes;
		var alignedRow = (rawRow + packAlignment - 1) & ~(packAlignment - 1);

		for (row in 0...h) {
			var glY = y + row;
			var texY = flipRows ? (th - 1 - glY) : glY;
			if (texY < 0 || texY >= th) continue;
			var dstRow = sl.offset + row * alignedRow;
			for (col in 0...w) {
				var texX = x + col;
				if (texX < 0 || texX >= tw) continue;
				var si = (texY * tw + texX) * 4;
				var r = full.get(si), g = full.get(si + 1), b = full.get(si + 2);
				var a = (!isFbo && !attrAlpha) ? 255 : full.get(si + 3);
				var di = dstRow + col * dstComps * dstElemBytes;
				if (isFloat) {
					if (di + dstComps * 4 > sl.bytes.length) continue;
					if (format == WebGl.ALPHA) sl.bytes.setFloat(di, a / 255.0);
					else {
						sl.bytes.setFloat(di, r / 255.0);
						sl.bytes.setFloat(di + 4, g / 255.0);
						sl.bytes.setFloat(di + 8, b / 255.0);
						if (dstComps == 4) sl.bytes.setFloat(di + 12, a / 255.0);
					}
				} else {
					if (di + dstComps > sl.bytes.length) continue;
					if (format == WebGl.ALPHA) sl.bytes.set(di, a);
					else {
						sl.bytes.set(di, r);
						sl.bytes.set(di + 1, g);
						sl.bytes.set(di + 2, b);
						if (dstComps == 4) sl.bytes.set(di + 3, a);
					}
				}
			}
		}
	}

	// ---- Helpers ----

	function convertAttribBuffer(st:GlAttribState, loc:Int):Null<Buffer> {
		var buf = st.buffer;
		if (buf == null || buf.size <= 0) return null;
		var elemBytes = glTypeByteSize(st.type);
		var stride = st.stride > 0 ? st.stride : st.size * elemBytes;
		if (stride <= 0 || st.offset >= buf.size) return null;
		var numVerts = Std.int((buf.size - st.offset + stride - 1) / stride);
		if (numVerts <= 0) return null;
		var key = '${buf.version}:${st.size}:${st.type}:${st.normalized}:$stride:${st.offset}';
		var cached = convertedCache.get(loc);
		if (cached != null && cached.key == key) return cached.buf;

		var out = Bytes.alloc(numVerts * 16);
		var src = buf.cpuBytes;
		for (v in 0...numVerts) {
			var base = st.offset + v * stride;
			var dst = v * 16;
			out.setFloat(dst, 0.0);
			out.setFloat(dst + 4, 0.0);
			out.setFloat(dst + 8, 0.0);
			out.setFloat(dst + 12, 1.0);
			for (c in 0...st.size) {
				var p = base + c * elemBytes;
				if (p + elemBytes > src.length) break;
				var f = switch st.type {
					case WebGl.BYTE:
						var iv = src.get(p);
						if (iv >= 128) iv -= 256;
						st.normalized ? Math.max(-1.0, iv / 127.0) : (iv : Float);
					case WebGl.UNSIGNED_BYTE:
						var iv = src.get(p);
						st.normalized ? iv / 255.0 : (iv : Float);
					case WebGl.SHORT:
						var iv = src.getUInt16(p);
						if (iv >= 32768) iv -= 65536;
						st.normalized ? Math.max(-1.0, iv / 32767.0) : (iv : Float);
					case WebGl.UNSIGNED_SHORT:
						var iv = src.getUInt16(p);
						st.normalized ? iv / 65535.0 : (iv : Float);
					case _:
						src.getFloat(p);
				};
				out.setFloat(dst + c * 4, f);
			}
		}
		if (cached != null) destroyBuf(cached.buf);
		var gb = createBuf(out.length, Vertex, out);
		convertedCache.set(loc, {buf: gb, size: out.length, version: buf.version, key: key});
		return gb;
	}

	function uploadScratchIndices(bytes:Bytes):Buffer {
		if (scratchIdxBuf == null || scratchIdxSize < bytes.length) {
			if (scratchIdxBuf != null) destroyBuf(scratchIdxBuf);
			scratchIdxSize = bytes.length;
			scratchIdxBuf = createBuf(scratchIdxSize, Index, bytes);
		} else {
			gfx.writeBuffer(scratchIdxBuf, 0, bytes, 0, bytes.length);
		}
		return scratchIdxBuf;
	}

	function expandNonIndexedTopology(mode:Int, first:Int, count:Int):Null<{topology:Topology, bytes:Bytes, count:Int}> {
		if (mode == WebGl.TRIANGLE_FAN) {
			if (count < 3) return null;
			var tris = count - 2;
			var out = Bytes.alloc(tris * 3 * 4);
			for (i in 0...tris) {
				out.setInt32(i * 12, first);
				out.setInt32(i * 12 + 4, first + i + 1);
				out.setInt32(i * 12 + 8, first + i + 2);
			}
			return {topology: Triangles, bytes: out, count: tris * 3};
		}
		if (count < 2) return null;
		var segs = mode == WebGl.LINE_LOOP ? count : count - 1;
		var out = Bytes.alloc(segs * 2 * 4);
		for (i in 0...segs) {
			out.setInt32(i * 8, first + i);
			out.setInt32(i * 8 + 4, first + ((i + 1) % count));
		}
		return {topology: Lines, bytes: out, count: segs * 2};
	}

	function convertIndexedTopology(mode:Int, src:Bytes, offset:Int, count:Int, type:Int):Null<{topology:Topology, bytes:Bytes, count:Int}> {
		inline function idxAt(i:Int):Int {
			return switch type {
				case WebGl.UNSIGNED_BYTE: offset + i < src.length ? src.get(offset + i) : 0;
				case WebGl.UNSIGNED_SHORT: offset + i * 2 + 2 <= src.length ? src.getUInt16(offset + i * 2) : 0;
				case _: offset + i * 4 + 4 <= src.length ? src.getInt32(offset + i * 4) : 0;
			};
		}
		if (mode == WebGl.TRIANGLE_FAN) {
			if (count < 3) return null;
			var tris = count - 2;
			var out = Bytes.alloc(tris * 3 * 4);
			var i0 = idxAt(0);
			for (i in 0...tris) {
				out.setInt32(i * 12, i0);
				out.setInt32(i * 12 + 4, idxAt(i + 1));
				out.setInt32(i * 12 + 8, idxAt(i + 2));
			}
			return {topology: Triangles, bytes: out, count: tris * 3};
		}
		if (mode == WebGl.LINE_STRIP || mode == WebGl.LINE_LOOP) {
			if (count < 2) return null;
			var segs = mode == WebGl.LINE_LOOP ? count : count - 1;
			var out = Bytes.alloc(segs * 2 * 4);
			for (i in 0...segs) {
				out.setInt32(i * 8, idxAt(i));
				out.setInt32(i * 8 + 4, idxAt((i + 1) % count));
			}
			return {topology: Lines, bytes: out, count: segs * 2};
		}
		var topo = mapTopology(mode);
		if (topo == null) return null;
		var out = Bytes.alloc(count * 4);
		for (i in 0...count) out.setInt32(i * 4, idxAt(i));
		return {topology: topo, bytes: out, count: count};
	}

	function mapTopology(mode:Int):Null<Topology>
		return switch mode {
			case WebGl.TRIANGLES: Triangles;
			case WebGl.TRIANGLE_STRIP: TriangleStrip;
			case WebGl.LINES: Lines;
			case WebGl.POINTS: Points;
			case _: null;
		};

	function mapBlend():Blend {
		if (!blendEnabled) return Opaque;
		if (blendSrcRgb == WebGl.ONE && blendDstRgb == WebGl.ZERO) return Opaque;
		if (blendSrcRgb == WebGl.ONE && blendDstRgb == WebGl.ONE_MINUS_SRC_ALPHA) return Premultiplied;
		if ((blendSrcRgb == WebGl.ONE || blendSrcRgb == WebGl.SRC_ALPHA) && blendDstRgb == WebGl.ONE) return Additive;
		if (blendSrcRgb == WebGl.DST_COLOR && blendDstRgb == WebGl.ZERO) return Multiply;
		if (blendSrcRgb == WebGl.ZERO && blendDstRgb == WebGl.SRC_ALPHA) return DestinationIn;
		return Alpha;
	}

	function mapCull(flipped:Bool):Cull {
		if (!cullFaceEnabled) return None;
		var swap = (frontFaceMode == WebGl.CW) != flipped;
		return if (cullFaceMode == WebGl.FRONT) (swap ? Back : Front) else (swap ? Front : Back);
	}

	function mapCompare(fn:Int):Compare
		return switch fn {
			case WebGl.NEVER: Never;
			case WebGl.LESS: Less;
			case WebGl.EQUAL: Equal;
			case WebGl.LEQUAL: LessEqual;
			case WebGl.GREATER: Greater;
			case WebGl.NOTEQUAL: NotEqual;
			case WebGl.GEQUAL: GreaterEqual;
			case _: Always;
		};

	static function directVertexFormat(type:Int, size:Int, normalized:Bool):Null<VertexFormat> {
		if (type == WebGl.FLOAT) {
			return switch size {
				case 1: Float1;
				case 2: Float2;
				case 3: Float3;
				case 4: Float4;
				case _: null;
			};
		}
		if (type == WebGl.UNSIGNED_BYTE && size == 4 && normalized) return UByte4Norm;
		return null;
	}

	static function glTypeByteSize(type:Int):Int
		return switch type {
			case WebGl.BYTE | WebGl.UNSIGNED_BYTE: 1;
			case WebGl.SHORT | WebGl.UNSIGNED_SHORT: 2;
			case _: 4;
		};

	static inline function isPot(v:Int):Bool return v > 0 && (v & (v - 1)) == 0;

	static function intsToBytes(arr:Array<Int>):Bytes {
		var b = Bytes.alloc(arr.length * 4);
		for (i in 0...arr.length) b.setInt32(i * 4, arr[i]);
		return b;
	}

	static function floatsToBytes(arr:Array<Float>):Bytes {
		var b = Bytes.alloc(arr.length * 4);
		for (i in 0...arr.length) b.setFloat(i * 4, arr[i]);
		return b;
	}
}
