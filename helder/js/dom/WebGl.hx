package helder.js.dom;

import haxe.io.Bytes;
import helder.engine.dom.HTMLCanvasElement;
import helder.gfx.Device;
import helder.gfx.Surface;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.GlslEs;
import helder.js.dom.WebGlContext;
import helder.js.dom.gl.GlDriver;
import helder.js.dom.gl.GlFormat;

typedef GlOp = (WebGlContext, Array<Dynamic>) -> Dynamic;

// WebGL 1 and 2 (canvas.getContext("webgl"), "webgl2"): the interfaces'
// constants and operations, on a WebGlContext.
@:access(helder.js.Builtins)
class WebGl {
	static final ONE = "DEPTH_BUFFER_BIT 100 STENCIL_BUFFER_BIT 400 COLOR_BUFFER_BIT 4000 POINTS 0 LINES 1 LINE_LOOP 2 LINE_STRIP 3 TRIANGLES 4 "
		+ "TRIANGLE_STRIP 5 TRIANGLE_FAN 6 ZERO 0 ONE 1 SRC_COLOR 300 ONE_MINUS_SRC_COLOR 301 SRC_ALPHA 302 ONE_MINUS_SRC_ALPHA 303 "
		+ "DST_ALPHA 304 ONE_MINUS_DST_ALPHA 305 DST_COLOR 306 ONE_MINUS_DST_COLOR 307 SRC_ALPHA_SATURATE 308 FUNC_ADD 8006 "
		+ "BLEND_EQUATION 8009 BLEND_EQUATION_RGB 8009 BLEND_EQUATION_ALPHA 883D FUNC_SUBTRACT 800A FUNC_REVERSE_SUBTRACT 800B "
		+ "BLEND_DST_RGB 80C8 BLEND_SRC_RGB 80C9 BLEND_DST_ALPHA 80CA BLEND_SRC_ALPHA 80CB CONSTANT_COLOR 8001 ONE_MINUS_CONSTANT_COLOR 8002 "
		+ "CONSTANT_ALPHA 8003 ONE_MINUS_CONSTANT_ALPHA 8004 BLEND_COLOR 8005 ARRAY_BUFFER 8892 ELEMENT_ARRAY_BUFFER 8893 "
		+ "ARRAY_BUFFER_BINDING 8894 ELEMENT_ARRAY_BUFFER_BINDING 8895 STREAM_DRAW 88E0 STATIC_DRAW 88E4 DYNAMIC_DRAW 88E8 BUFFER_SIZE 8764 "
		+ "BUFFER_USAGE 8765 CURRENT_VERTEX_ATTRIB 8626 FRONT 404 BACK 405 FRONT_AND_BACK 408 TEXTURE_2D DE1 CULL_FACE B44 BLEND BE2 "
		+ "DITHER BD0 STENCIL_TEST B90 DEPTH_TEST B71 SCISSOR_TEST C11 POLYGON_OFFSET_FILL 8037 SAMPLE_ALPHA_TO_COVERAGE 809E "
		+ "SAMPLE_COVERAGE 80A0 NO_ERROR 0 INVALID_ENUM 500 INVALID_VALUE 501 INVALID_OPERATION 502 OUT_OF_MEMORY 505 CW 900 CCW 901 "
		+ "LINE_WIDTH B21 ALIASED_POINT_SIZE_RANGE 846D ALIASED_LINE_WIDTH_RANGE 846E CULL_FACE_MODE B45 FRONT_FACE B46 DEPTH_RANGE B70 "
		+ "DEPTH_WRITEMASK B72 DEPTH_CLEAR_VALUE B73 DEPTH_FUNC B74 STENCIL_CLEAR_VALUE B91 STENCIL_FUNC B92 STENCIL_FAIL B94 "
		+ "STENCIL_PASS_DEPTH_FAIL B95 STENCIL_PASS_DEPTH_PASS B96 STENCIL_REF B97 STENCIL_VALUE_MASK B93 STENCIL_WRITEMASK B98 "
		+ "STENCIL_BACK_FUNC 8800 STENCIL_BACK_FAIL 8801 STENCIL_BACK_PASS_DEPTH_FAIL 8802 STENCIL_BACK_PASS_DEPTH_PASS 8803 "
		+ "STENCIL_BACK_REF 8CA3 STENCIL_BACK_VALUE_MASK 8CA4 STENCIL_BACK_WRITEMASK 8CA5 VIEWPORT BA2 SCISSOR_BOX C10 COLOR_CLEAR_VALUE C22 "
		+ "COLOR_WRITEMASK C23 UNPACK_ALIGNMENT CF5 PACK_ALIGNMENT D05 MAX_TEXTURE_SIZE D33 MAX_VIEWPORT_DIMS D3A SUBPIXEL_BITS D50 "
		+ "RED_BITS D52 GREEN_BITS D53 BLUE_BITS D54 ALPHA_BITS D55 DEPTH_BITS D56 STENCIL_BITS D57 POLYGON_OFFSET_UNITS 2A00 "
		+ "POLYGON_OFFSET_FACTOR 8038 TEXTURE_BINDING_2D 8069 SAMPLE_BUFFERS 80A8 SAMPLES 80A9 SAMPLE_COVERAGE_VALUE 80AA "
		+ "SAMPLE_COVERAGE_INVERT 80AB COMPRESSED_TEXTURE_FORMATS 86A3 DONT_CARE 1100 FASTEST 1101 NICEST 1102 GENERATE_MIPMAP_HINT 8192 "
		+ "BYTE 1400 UNSIGNED_BYTE 1401 SHORT 1402 UNSIGNED_SHORT 1403 INT 1404 UNSIGNED_INT 1405 FLOAT 1406 DEPTH_COMPONENT 1902 ALPHA 1906 "
		+ "RGB 1907 RGBA 1908 LUMINANCE 1909 LUMINANCE_ALPHA 190A UNSIGNED_SHORT_4_4_4_4 8033 UNSIGNED_SHORT_5_5_5_1 8034 "
		+ "UNSIGNED_SHORT_5_6_5 8363 FRAGMENT_SHADER 8B30 VERTEX_SHADER 8B31 MAX_VERTEX_ATTRIBS 8869 MAX_VERTEX_UNIFORM_VECTORS 8DFB "
		+ "MAX_VARYING_VECTORS 8DFC MAX_COMBINED_TEXTURE_IMAGE_UNITS 8B4D MAX_VERTEX_TEXTURE_IMAGE_UNITS 8B4C MAX_TEXTURE_IMAGE_UNITS 8872 "
		+ "MAX_FRAGMENT_UNIFORM_VECTORS 8DFD SHADER_TYPE 8B4F DELETE_STATUS 8B80 LINK_STATUS 8B82 VALIDATE_STATUS 8B83 ATTACHED_SHADERS 8B85 "
		+ "ACTIVE_UNIFORMS 8B86 ACTIVE_ATTRIBUTES 8B89 SHADING_LANGUAGE_VERSION 8B8C CURRENT_PROGRAM 8B8D NEVER 200 LESS 201 EQUAL 202 "
		+ "LEQUAL 203 GREATER 204 NOTEQUAL 205 GEQUAL 206 ALWAYS 207 KEEP 1E00 REPLACE 1E01 INCR 1E02 DECR 1E03 INVERT 150A INCR_WRAP 8507 "
		+ "DECR_WRAP 8508 VENDOR 1F00 RENDERER 1F01 VERSION 1F02 NEAREST 2600 LINEAR 2601 NEAREST_MIPMAP_NEAREST 2700 "
		+ "LINEAR_MIPMAP_NEAREST 2701 NEAREST_MIPMAP_LINEAR 2702 LINEAR_MIPMAP_LINEAR 2703 TEXTURE_MAG_FILTER 2800 TEXTURE_MIN_FILTER 2801 "
		+ "TEXTURE_WRAP_S 2802 TEXTURE_WRAP_T 2803 TEXTURE 1702 TEXTURE_CUBE_MAP 8513 TEXTURE_BINDING_CUBE_MAP 8514 "
		+ "TEXTURE_CUBE_MAP_POSITIVE_X 8515 TEXTURE_CUBE_MAP_NEGATIVE_X 8516 TEXTURE_CUBE_MAP_POSITIVE_Y 8517 "
		+ "TEXTURE_CUBE_MAP_NEGATIVE_Y 8518 TEXTURE_CUBE_MAP_POSITIVE_Z 8519 TEXTURE_CUBE_MAP_NEGATIVE_Z 851A MAX_CUBE_MAP_TEXTURE_SIZE 851C "
		+ "ACTIVE_TEXTURE 84E0 REPEAT 2901 CLAMP_TO_EDGE 812F MIRRORED_REPEAT 8370 FLOAT_VEC2 8B50 FLOAT_VEC3 8B51 FLOAT_VEC4 8B52 "
		+ "INT_VEC2 8B53 INT_VEC3 8B54 INT_VEC4 8B55 BOOL 8B56 BOOL_VEC2 8B57 BOOL_VEC3 8B58 BOOL_VEC4 8B59 FLOAT_MAT2 8B5A FLOAT_MAT3 8B5B "
		+ "FLOAT_MAT4 8B5C SAMPLER_2D 8B5E SAMPLER_CUBE 8B60 VERTEX_ATTRIB_ARRAY_ENABLED 8622 VERTEX_ATTRIB_ARRAY_SIZE 8623 "
		+ "VERTEX_ATTRIB_ARRAY_STRIDE 8624 VERTEX_ATTRIB_ARRAY_TYPE 8625 VERTEX_ATTRIB_ARRAY_NORMALIZED 886A "
		+ "VERTEX_ATTRIB_ARRAY_POINTER 8645 VERTEX_ATTRIB_ARRAY_BUFFER_BINDING 889F IMPLEMENTATION_COLOR_READ_TYPE 8B9A "
		+ "IMPLEMENTATION_COLOR_READ_FORMAT 8B9B COMPILE_STATUS 8B81 LOW_FLOAT 8DF0 MEDIUM_FLOAT 8DF1 HIGH_FLOAT 8DF2 LOW_INT 8DF3 "
		+ "MEDIUM_INT 8DF4 HIGH_INT 8DF5 FRAMEBUFFER 8D40 RENDERBUFFER 8D41 RGBA4 8056 RGB5_A1 8057 RGB565 8D62 DEPTH_COMPONENT16 81A5 "
		+ "STENCIL_INDEX8 8D48 DEPTH_STENCIL 84F9 RENDERBUFFER_WIDTH 8D42 RENDERBUFFER_HEIGHT 8D43 RENDERBUFFER_INTERNAL_FORMAT 8D44 "
		+ "RENDERBUFFER_RED_SIZE 8D50 RENDERBUFFER_GREEN_SIZE 8D51 RENDERBUFFER_BLUE_SIZE 8D52 RENDERBUFFER_ALPHA_SIZE 8D53 "
		+ "RENDERBUFFER_DEPTH_SIZE 8D54 RENDERBUFFER_STENCIL_SIZE 8D55 FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE 8CD0 "
		+ "FRAMEBUFFER_ATTACHMENT_OBJECT_NAME 8CD1 FRAMEBUFFER_ATTACHMENT_TEXTURE_LEVEL 8CD2 "
		+ "FRAMEBUFFER_ATTACHMENT_TEXTURE_CUBE_MAP_FACE 8CD3 COLOR_ATTACHMENT0 8CE0 DEPTH_ATTACHMENT 8D00 STENCIL_ATTACHMENT 8D20 "
		+ "DEPTH_STENCIL_ATTACHMENT 821A NONE 0 FRAMEBUFFER_COMPLETE 8CD5 FRAMEBUFFER_INCOMPLETE_ATTACHMENT 8CD6 "
		+ "FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT 8CD7 FRAMEBUFFER_INCOMPLETE_DIMENSIONS 8CD9 FRAMEBUFFER_UNSUPPORTED 8CDD "
		+ "FRAMEBUFFER_BINDING 8CA6 RENDERBUFFER_BINDING 8CA7 MAX_RENDERBUFFER_SIZE 84E8 INVALID_FRAMEBUFFER_OPERATION 506 "
		+ "UNPACK_FLIP_Y_WEBGL 9240 UNPACK_PREMULTIPLY_ALPHA_WEBGL 9241 CONTEXT_LOST_WEBGL 9242 UNPACK_COLORSPACE_CONVERSION_WEBGL 9243 "
		+ "BROWSER_DEFAULT_WEBGL 9244 RGB8 8051 RGBA8 8058";
	static final TWO = "READ_BUFFER C02 UNPACK_ROW_LENGTH CF2 UNPACK_SKIP_ROWS CF3 UNPACK_SKIP_PIXELS CF4 PACK_ROW_LENGTH D02 PACK_SKIP_ROWS D03 "
		+ "PACK_SKIP_PIXELS D04 COLOR 1800 DEPTH 1801 STENCIL 1802 RED 1903 RGB10_A2 8059 TEXTURE_BINDING_3D 806A UNPACK_SKIP_IMAGES 806D "
		+ "UNPACK_IMAGE_HEIGHT 806E TEXTURE_3D 806F TEXTURE_WRAP_R 8072 MAX_3D_TEXTURE_SIZE 8073 UNSIGNED_INT_2_10_10_10_REV 8368 "
		+ "MAX_ELEMENTS_VERTICES 80E8 MAX_ELEMENTS_INDICES 80E9 TEXTURE_MIN_LOD 813A TEXTURE_MAX_LOD 813B TEXTURE_BASE_LEVEL 813C "
		+ "TEXTURE_MAX_LEVEL 813D MIN 8007 MAX 8008 DEPTH_COMPONENT24 81A6 MAX_TEXTURE_LOD_BIAS 84FD TEXTURE_COMPARE_MODE 884C "
		+ "TEXTURE_COMPARE_FUNC 884D CURRENT_QUERY 8865 QUERY_RESULT 8866 QUERY_RESULT_AVAILABLE 8867 STREAM_READ 88E1 STREAM_COPY 88E2 "
		+ "STATIC_READ 88E5 STATIC_COPY 88E6 DYNAMIC_READ 88E9 DYNAMIC_COPY 88EA MAX_DRAW_BUFFERS 8824 DRAW_BUFFER0 8825 DRAW_BUFFER1 8826 "
		+ "DRAW_BUFFER2 8827 DRAW_BUFFER3 8828 DRAW_BUFFER4 8829 DRAW_BUFFER5 882A DRAW_BUFFER6 882B DRAW_BUFFER7 882C DRAW_BUFFER8 882D "
		+ "DRAW_BUFFER9 882E DRAW_BUFFER10 882F DRAW_BUFFER11 8830 DRAW_BUFFER12 8831 DRAW_BUFFER13 8832 DRAW_BUFFER14 8833 "
		+ "DRAW_BUFFER15 8834 MAX_FRAGMENT_UNIFORM_COMPONENTS 8B49 MAX_VERTEX_UNIFORM_COMPONENTS 8B4A SAMPLER_3D 8B5F SAMPLER_2D_SHADOW 8B62 "
		+ "FRAGMENT_SHADER_DERIVATIVE_HINT 8B8B PIXEL_PACK_BUFFER 88EB PIXEL_UNPACK_BUFFER 88EC PIXEL_PACK_BUFFER_BINDING 88ED "
		+ "PIXEL_UNPACK_BUFFER_BINDING 88EF SRGB 8C40 SRGB8 8C41 SRGB8_ALPHA8 8C43 COMPARE_REF_TO_TEXTURE 884E RGBA32F 8814 RGB32F 8815 "
		+ "RGBA16F 881A RGB16F 881B VERTEX_ATTRIB_ARRAY_INTEGER 88FD MAX_ARRAY_TEXTURE_LAYERS 88FF MIN_PROGRAM_TEXEL_OFFSET 8904 "
		+ "MAX_PROGRAM_TEXEL_OFFSET 8905 MAX_VARYING_COMPONENTS 8B4B TEXTURE_2D_ARRAY 8C1A TEXTURE_BINDING_2D_ARRAY 8C1D R11F_G11F_B10F 8C3A "
		+ "UNSIGNED_INT_10F_11F_11F_REV 8C3B RGB9_E5 8C3D UNSIGNED_INT_5_9_9_9_REV 8C3E TRANSFORM_FEEDBACK_BUFFER_MODE 8C7F "
		+ "MAX_TRANSFORM_FEEDBACK_SEPARATE_COMPONENTS 8C80 TRANSFORM_FEEDBACK_VARYINGS 8C83 TRANSFORM_FEEDBACK_BUFFER_START 8C84 "
		+ "TRANSFORM_FEEDBACK_BUFFER_SIZE 8C85 TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN 8C88 RASTERIZER_DISCARD 8C89 "
		+ "MAX_TRANSFORM_FEEDBACK_INTERLEAVED_COMPONENTS 8C8A MAX_TRANSFORM_FEEDBACK_SEPARATE_ATTRIBS 8C8B INTERLEAVED_ATTRIBS 8C8C "
		+ "SEPARATE_ATTRIBS 8C8D TRANSFORM_FEEDBACK_BUFFER 8C8E TRANSFORM_FEEDBACK_BUFFER_BINDING 8C8F RGBA32UI 8D70 RGB32UI 8D71 "
		+ "RGBA16UI 8D76 RGB16UI 8D77 RGBA8UI 8D7C RGB8UI 8D7D RGBA32I 8D82 RGB32I 8D83 RGBA16I 8D88 RGB16I 8D89 RGBA8I 8D8E RGB8I 8D8F "
		+ "RED_INTEGER 8D94 RGB_INTEGER 8D98 RGBA_INTEGER 8D99 SAMPLER_2D_ARRAY 8DC1 SAMPLER_2D_ARRAY_SHADOW 8DC4 SAMPLER_CUBE_SHADOW 8DC5 "
		+ "UNSIGNED_INT_VEC2 8DC6 UNSIGNED_INT_VEC3 8DC7 UNSIGNED_INT_VEC4 8DC8 INT_SAMPLER_2D 8DCA INT_SAMPLER_3D 8DCB "
		+ "INT_SAMPLER_CUBE 8DCC INT_SAMPLER_2D_ARRAY 8DCF UNSIGNED_INT_SAMPLER_2D 8DD2 UNSIGNED_INT_SAMPLER_3D 8DD3 "
		+ "UNSIGNED_INT_SAMPLER_CUBE 8DD4 UNSIGNED_INT_SAMPLER_2D_ARRAY 8DD7 DEPTH_COMPONENT32F 8CAC DEPTH32F_STENCIL8 8CAD "
		+ "FLOAT_32_UNSIGNED_INT_24_8_REV 8DAD FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING 8210 FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE 8211 "
		+ "FRAMEBUFFER_ATTACHMENT_RED_SIZE 8212 FRAMEBUFFER_ATTACHMENT_GREEN_SIZE 8213 FRAMEBUFFER_ATTACHMENT_BLUE_SIZE 8214 "
		+ "FRAMEBUFFER_ATTACHMENT_ALPHA_SIZE 8215 FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE 8216 FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE 8217 "
		+ "FRAMEBUFFER_DEFAULT 8218 UNSIGNED_INT_24_8 84FA DEPTH24_STENCIL8 88F0 UNSIGNED_NORMALIZED 8C17 DRAW_FRAMEBUFFER_BINDING 8CA6 "
		+ "READ_FRAMEBUFFER 8CA8 DRAW_FRAMEBUFFER 8CA9 READ_FRAMEBUFFER_BINDING 8CAA RENDERBUFFER_SAMPLES 8CAB "
		+ "FRAMEBUFFER_ATTACHMENT_TEXTURE_LAYER 8CD4 MAX_COLOR_ATTACHMENTS 8CDF COLOR_ATTACHMENT1 8CE1 COLOR_ATTACHMENT2 8CE2 "
		+ "COLOR_ATTACHMENT3 8CE3 COLOR_ATTACHMENT4 8CE4 COLOR_ATTACHMENT5 8CE5 COLOR_ATTACHMENT6 8CE6 COLOR_ATTACHMENT7 8CE7 "
		+ "COLOR_ATTACHMENT8 8CE8 COLOR_ATTACHMENT9 8CE9 COLOR_ATTACHMENT10 8CEA COLOR_ATTACHMENT11 8CEB COLOR_ATTACHMENT12 8CEC "
		+ "COLOR_ATTACHMENT13 8CED COLOR_ATTACHMENT14 8CEE COLOR_ATTACHMENT15 8CEF FRAMEBUFFER_INCOMPLETE_MULTISAMPLE 8D56 MAX_SAMPLES 8D57 "
		+ "HALF_FLOAT 140B RG 8227 RG_INTEGER 8228 R8 8229 RG8 822B R16F 822D R32F 822E RG16F 822F RG32F 8230 R8I 8231 R8UI 8232 R16I 8233 "
		+ "R16UI 8234 R32I 8235 R32UI 8236 RG8I 8237 RG8UI 8238 RG16I 8239 RG16UI 823A RG32I 823B RG32UI 823C VERTEX_ARRAY_BINDING 85B5 "
		+ "R8_SNORM 8F94 RG8_SNORM 8F95 RGB8_SNORM 8F96 RGBA8_SNORM 8F97 SIGNED_NORMALIZED 8F9C COPY_READ_BUFFER 8F36 COPY_WRITE_BUFFER 8F37 "
		+ "COPY_READ_BUFFER_BINDING 8F36 COPY_WRITE_BUFFER_BINDING 8F37 UNIFORM_BUFFER 8A11 UNIFORM_BUFFER_BINDING 8A28 "
		+ "UNIFORM_BUFFER_START 8A29 UNIFORM_BUFFER_SIZE 8A2A MAX_VERTEX_UNIFORM_BLOCKS 8A2B MAX_FRAGMENT_UNIFORM_BLOCKS 8A2D "
		+ "MAX_COMBINED_UNIFORM_BLOCKS 8A2E MAX_UNIFORM_BUFFER_BINDINGS 8A2F MAX_UNIFORM_BLOCK_SIZE 8A30 "
		+ "MAX_COMBINED_VERTEX_UNIFORM_COMPONENTS 8A31 MAX_COMBINED_FRAGMENT_UNIFORM_COMPONENTS 8A33 UNIFORM_BUFFER_OFFSET_ALIGNMENT 8A34 "
		+ "ACTIVE_UNIFORM_BLOCKS 8A36 UNIFORM_TYPE 8A37 UNIFORM_SIZE 8A38 UNIFORM_BLOCK_INDEX 8A3A UNIFORM_OFFSET 8A3B "
		+ "UNIFORM_ARRAY_STRIDE 8A3C UNIFORM_MATRIX_STRIDE 8A3D UNIFORM_IS_ROW_MAJOR 8A3E UNIFORM_BLOCK_BINDING 8A3F "
		+ "UNIFORM_BLOCK_DATA_SIZE 8A40 UNIFORM_BLOCK_ACTIVE_UNIFORMS 8A42 UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES 8A43 "
		+ "UNIFORM_BLOCK_REFERENCED_BY_VERTEX_SHADER 8A44 UNIFORM_BLOCK_REFERENCED_BY_FRAGMENT_SHADER 8A46 MAX_VERTEX_OUTPUT_COMPONENTS 9122 "
		+ "MAX_FRAGMENT_INPUT_COMPONENTS 9125 MAX_SERVER_WAIT_TIMEOUT 9111 OBJECT_TYPE 9112 SYNC_CONDITION 9113 SYNC_STATUS 9114 "
		+ "SYNC_FLAGS 9115 SYNC_FENCE 9116 SYNC_GPU_COMMANDS_COMPLETE 9117 UNSIGNALED 9118 SIGNALED 9119 ALREADY_SIGNALED 911A "
		+ "TIMEOUT_EXPIRED 911B CONDITION_SATISFIED 911C WAIT_FAILED 911D SYNC_FLUSH_COMMANDS_BIT 1 VERTEX_ATTRIB_ARRAY_DIVISOR 88FE "
		+ "ANY_SAMPLES_PASSED 8C2F ANY_SAMPLES_PASSED_CONSERVATIVE 8D6A SAMPLER_BINDING 8919 RGB10_A2UI 906F INT_2_10_10_10_REV 8D9F "
		+ "TRANSFORM_FEEDBACK 8E22 TRANSFORM_FEEDBACK_PAUSED 8E23 TRANSFORM_FEEDBACK_ACTIVE 8E24 TRANSFORM_FEEDBACK_BINDING 8E25 "
		+ "TEXTURE_IMMUTABLE_FORMAT 912F MAX_ELEMENT_INDEX 8D6B TEXTURE_IMMUTABLE_LEVELS 82DF MAX_CLIENT_WAIT_TIMEOUT_WEBGL 9247 "
		+ "FLOAT_MAT2x3 8B65 FLOAT_MAT2x4 8B66 FLOAT_MAT3x2 8B67 FLOAT_MAT3x4 8B68 FLOAT_MAT4x2 8B69 FLOAT_MAT4x3 8B6A";

	static final contexts:Array<WebGlContext> = [];
	static var installed = false;

	static inline var INVALID_ENUM = 0x0500;
	static inline var INVALID_VALUE = 0x0501;
	static inline var INVALID_OPERATION = 0x0502;

	static final FEATURES1 = ["OES_element_index_uint", "OES_standard_derivatives", "OES_vertex_array_object", "ANGLE_instanced_arrays", "EXT_blend_minmax", "EXT_frag_depth",
		"EXT_shader_texture_lod", "OES_texture_float", "OES_texture_half_float", "OES_texture_half_float_linear", "EXT_color_buffer_half_float", "WEBGL_color_buffer_float", "WEBGL_depth_texture",
		"WEBGL_draw_buffers"];
	static final FEATURES2 = ["EXT_color_buffer_float", "EXT_color_buffer_half_float"];
	static final FEATURES = ["EXT_float_blend", "EXT_texture_filter_anisotropic", "OES_texture_float_linear", "WEBGL_debug_renderer_info",
		"WEBGL_lose_context", "WEBGL_multi_draw"];

	public static function setup() {
		if (installed) return;
		installed = true;
		Builtins.installBuffers();
		Builtins.installTypedArrays();
		for (n in ["Buffer", "Framebuffer", "Program", "Renderbuffer", "Shader", "Texture", "UniformLocation", "VertexArrayObjectOES", "VertexArrayObject", "Sampler", "Query",
			"Sync", "TransformFeedback"]) iface("WebGL" + n, null);
		var info = iface("WebGLActiveInfo", null);
		readAttr(info, "size", t -> int(self(t, GlActiveInfo).size));
		readAttr(info, "type", t -> int(self(t, GlActiveInfo).type));
		readAttr(info, "name", t -> self(t, GlActiveInfo).name);
		var precision = iface("WebGLShaderPrecisionFormat", null);
		readAttr(precision, "rangeMin", t -> int(self(t, GlPrecision).min));
		readAttr(precision, "rangeMax", t -> int(self(t, GlPrecision).max));
		readAttr(precision, "precision", t -> int(self(t, GlPrecision).bits));

		var one = iface("WebGLRenderingContext", null), two = iface("WebGL2RenderingContext", null);
		for (p in [one, two]) {
			constants(p, ONE);
			for (u in 0...32) constant(p, "TEXTURE" + u, 0x84C0 + u);
			readAttr(p, "canvas", t -> {
				var c = self(t, WebGlContext);
				return c.canvas != null ? wrap(c.canvas) : (c.offscreen.canvas.owner : Dynamic);
			});
			readAttr(p, "drawingBufferWidth", t -> int(self(t, WebGlContext).bufferWidth()));
			readAttr(p, "drawingBufferHeight", t -> int(self(t, WebGlContext).bufferHeight()));
			attr(p, "drawingBufferColorSpace", t -> {
				self(t, WebGlContext);
				return "srgb";
			}, (_, _) -> {});
			attr(p, "unpackColorSpace", t -> self(t, WebGlContext).wide ? "display-p3" : "srgb", (t, v) -> {
				var s = str(v);
				if (s == "srgb" || s == "display-p3") self(t, WebGlContext).wide = s != "srgb";
			});
			shared(define.bind(p));
		}
		constants(two, TWO);
		for (o in [two, (two.getOwn("constructor") : JsObject)]) {
			o.setOwn("INVALID_INDEX", 4294967295.0, Attr.READONLY | Attr.LOCKED);
			o.setOwn("TIMEOUT_IGNORED", -1.0, Attr.READONLY | Attr.LOCKED);
		}
		second(define.bind(two));
		Builtins.publish();
	}

	static function constants(p:JsObject, table:String) {
		var parts = table.split(" "), i = 0;
		while (i + 1 < parts.length) {
			constant(p, parts[i], Std.parseInt("0x" + parts[i + 1]) ?? 0);
			i += 2;
		}
	}

	static function define(p:JsObject, name:String, required:Int, f:GlOp)
		plainOp(p, name, required, (t, a) -> {
			var c = self(t, WebGlContext);
			return c.lost ? lost(c, name, f, a) : f(c, a);
		});

	// what an operation gives of a lost context
	static function lost(c:WebGlContext, name:String, f:GlOp, a:Array<Dynamic>):Dynamic {
		switch name {
			case "isContextLost" | "getError" | "loseContext" | "restoreContext": return f(c, a);
			case "getAttribLocation": return int(-1);
			case "getVertexAttribOffset": return int(0);
			case "checkFramebufferStatus": return int(0x8CDD);
			case _:
		}
		if (StringTools.startsWith(name, "create")) return f(c, a);
		if (StringTools.startsWith(name, "is")) return false;
		return StringTools.startsWith(name, "get") ? null : undef();
	}

	// the object an argument is (null: none, or one of another context's or deleted: an error said)
	static function owned<T:GlObject>(c:WebGlContext, v:Dynamic, cls:Class<T>, name:String, nullable = true):Null<T> {
		var o:Null<T> = of(v, cls, name, nullable);
		if (o == null) return null;
		if (o.context != c || o.life != c.life) {
			c.fail(INVALID_OPERATION);
			return null;
		}
		return o;
	}

	// (binds: null is said by null, another context's object by an error)
	static function foreign(c:WebGlContext, v:Dynamic, o:Null<GlObject>):Bool
		return o == null && v != null && !absent(v);

	// a name GLSL could have (null: an error said)
	static function named(c:WebGlContext, v:Dynamic):Null<String> {
		var s = str(v);
		if (s.length > (c.version == 1 ? 256 : 1024)) c.fail(INVALID_VALUE);
		else if (~/[^\x09-\x0d\x20!#%&(-?A-_a-~]|\\/.match(s)) c.fail(INVALID_VALUE);
		else return s;
		return null;
	}

	static function reserved(s:String):Bool
		return StringTools.startsWith(s, "gl_") || StringTools.startsWith(s, "webgl_") || StringTools.startsWith(s, "_webgl_");

	static inline function framebufferTarget(c:WebGlContext, t:Int):Bool
		return t == 0x8D40 || c.version == 2 && (t == 0x8CA8 || t == 0x8CA9);

	static inline function wrapped(o:Null<GlObject>):Dynamic
		return o == null ? null : o.object;

	static function is(c:WebGlContext, v:Dynamic, cls:Class<GlObject>, name:String):Bool {
		var o = of(v, cls, name, true);
		if (o == null || o.context != c || o.life != c.life) return false;
		return !o.deleted || alive(c, o);
	}

	// (deleted, but a program's shader or the program in use)
	static function alive(c:WebGlContext, o:GlObject):Bool
		return !o.deleted || o == c.program || Std.isOfType(o, GlShader) && (cast o : GlShader).uses > 0;

	static function ints(v:Array<Int>, kind = TypedArrays.INT32):Dynamic {
		var b = Bytes.alloc(v.length * 4);
		for (i in 0...v.length) b.setInt32(i * 4, v[i]);
		return TypedArrays.ofBytes(b, kind);
	}

	static function floats(v:Array<Float>):Dynamic {
		var b = Bytes.alloc(v.length * 4);
		for (i in 0...v.length) b.setFloat(i * 4, v[i]);
		return TypedArrays.ofBytes(b, TypedArrays.FLOAT32);
	}

	static inline function clamp(v:Float):Float
		return v > 0 ? (v < 1 ? v : 1) : 0;

	static function shared(def:(String, Int, GlOp) -> Void) {
		inline function run(name:String, n:Int, f:(WebGlContext, Array<Dynamic>) -> Void)
			def(name, n, (c, a) -> {
				f(c, a);
				return undef();
			});
		def("getContextAttributes", 0, (c, _) -> {
			if (c.lost) return null;
			var o = new JsObject(Builtins.ObjectProto);
			for (k => v in [
				"alpha" => c.alpha, "depth" => c.hasDepth, "stencil" => c.hasStencil, "antialias" => c.antialias, "premultipliedAlpha" => c.premultiplied,
				"preserveDrawingBuffer" => c.preserve, "failIfMajorPerformanceCaveat" => false, "desynchronized" => false, "xrCompatible" => false
			]) o.setOwn(k, v, 0);
			o.setOwn("powerPreference", c.powerPreference, 0);
			return o;
		});
		def("isContextLost", 0, (c, _) -> c.lost);
		def("getError", 0, (c, _) -> {
			var e = c.error;
			c.error = 0;
			return int(e);
		});
		run("flush", 0, (c, _) -> c.driver.flush());
		run("finish", 0, (c, _) -> c.driver.finish());
		run("hint", 2, (c, a) -> {
			var name = ulong(a[0]), v = ulong(a[1]);
			if (!(name == 0x8192 && c.version == 1 || name == 0x8B8B && (c.version == 2 || c.has("OES_standard_derivatives"))) && name != 0x8192 || v < 0x1100 || v > 0x1102) c.fail(INVALID_ENUM);
			else c.stored.set(name, v);
		});
		run("sampleCoverage", 2, (c, a) -> {
			c.coverage = clamp(num(a[0]));
			c.coverageInverted = bool(a[1]);
		});

		// state
		run("viewport", 4, (c, a) -> {
			box(c, c.state.viewport, a);
			// (MAX_VIEWPORT_DIMS)
			for (i in 2...4) if (c.state.viewport[i] > c.gfx.maxTextureSize) c.state.viewport[i] = c.gfx.maxTextureSize;
		});
		run("scissor", 4, (c, a) -> box(c, c.state.scissor, a));
		run("clearColor", 4, (c, a) -> c.clearColor = [for (i in 0...4) num(a[i])]);
		run("clearDepth", 1, (c, a) -> c.clearDepth = clamp(num(a[0])));
		run("clearStencil", 1, (c, a) -> c.clearStencil = long(a[0]));
		run("clear", 1, (c, a) -> c.clear(ulong(a[0])));
		run("enable", 1, (c, a) -> enable(c, ulong(a[0]), true));
		run("disable", 1, (c, a) -> enable(c, ulong(a[0]), false));
		def("isEnabled", 1, (c, a) -> {
			var k = ulong(a[0]);
			if (!isCap(c, k)) c.fail(INVALID_ENUM);
			return c.caps.get(k) ?? (k == 0x0BD0);
		});
		run("blendFunc", 2, (c, a) -> factors(c, [a[0], a[1], a[0], a[1]]));
		run("blendFuncSeparate", 4, (c, a) -> factors(c, a));
		run("blendEquation", 1, (c, a) -> equation(c, ulong(a[0]), ulong(a[0])));
		run("blendEquationSeparate", 2, (c, a) -> equation(c, ulong(a[0]), ulong(a[1])));
		run("blendColor", 4, (c, a) -> {
			var free = c.version == 2 || c.has("EXT_color_buffer_half_float") || c.has("WEBGL_color_buffer_float");
			c.state.blendColor = [for (i in 0...4) free ? num(a[i]) : clamp(num(a[i]))];
		});
		run("depthFunc", 1, (c, a) -> {
			var f = ulong(a[0]);
			if (f < 0x0200 || f > 0x0207) c.fail(INVALID_ENUM) else c.state.depthFunc = f;
		});
		run("depthMask", 1, (c, a) -> c.state.depthMask = bool(a[0]));
		run("depthRange", 2, (c, a) -> {
			if (num(a[0]) > num(a[1])) return c.fail(INVALID_OPERATION);
			c.state.near = clamp(num(a[0]));
			c.state.far = clamp(num(a[1]));
		});
		run("cullFace", 1, (c, a) -> {
			var m = ulong(a[0]);
			if (m != 0x0404 && m != 0x0405 && m != 0x0408) c.fail(INVALID_ENUM) else c.state.cullMode = m;
		});
		run("frontFace", 1, (c, a) -> {
			var m = ulong(a[0]);
			if (m != 0x0900 && m != 0x0901) c.fail(INVALID_ENUM) else c.state.frontFace = m;
		});
		run("colorMask", 4, (c, a) -> c.state.colorMask = (bool(a[0]) ? 1 : 0) | (bool(a[1]) ? 2 : 0) | (bool(a[2]) ? 4 : 0) | (bool(a[3]) ? 8 : 0));
		run("lineWidth", 1, (c, a) -> if (num(a[0]) > 0) c.lineWidth = num(a[0]) else c.fail(INVALID_VALUE));
		run("polygonOffset", 2, (c, a) -> {
			c.state.offsetFactor = num(a[0]);
			c.state.offsetUnits = num(a[1]);
		});
		run("stencilFunc", 3, (c, a) -> stencilFunc(c, 0x0408, a, 0));
		run("stencilFuncSeparate", 4, (c, a) -> stencilFunc(c, ulong(a[0]), a, 1));
		run("stencilMask", 1, (c, a) -> stencil(c, 0x0408, s -> s.write = long(a[0])));
		run("stencilMaskSeparate", 2, (c, a) -> stencil(c, ulong(a[0]), s -> s.write = long(a[1])));
		run("stencilOp", 3, (c, a) -> stencilOp(c, 0x0408, a, 0));
		run("stencilOpSeparate", 4, (c, a) -> stencilOp(c, ulong(a[0]), a, 1));
		run("pixelStorei", 2, (c, a) -> {
			var name = ulong(a[0]), v = long(a[1]);
			switch name {
				case 0x0CF5 | 0x0D05 | 0x9240 | 0x9241:
				case 0x9243: if (v != 0 && v != 0x9244) return c.fail(INVALID_VALUE);
				case 0x0CF2 | 0x0CF3 | 0x0CF4 | 0x806D | 0x806E | 0x0D02 | 0x0D03 | 0x0D04 if (c.version == 2):
				case _: return c.fail(INVALID_ENUM);
			}
			if ((name == 0x0CF5 || name == 0x0D05) && v != 1 && v != 2 && v != 4 && v != 8 || v < 0) return c.fail(INVALID_VALUE);
			c.stored.set(name, name == 0x9240 || name == 0x9241 ? (bool(a[1]) ? 1 : 0) : v);
		});
		def("getParameter", 1, (c, a) -> parameter(c, ulong(a[0])));
		def("getSupportedExtensions", 0, (c, _) -> array([for (n in (c.version == 1 ? FEATURES1 : FEATURES2).concat(FEATURES)) n]));
		def("getExtension", 1, (c, a) -> extension(c, str(a[0])));
		def("getShaderPrecisionFormat", 2, (c, a) -> {
			var stage = ulong(a[0]), kind = ulong(a[1]);
			if (stage != 0x8B30 && stage != 0x8B31 || kind < 0x8DF0 || kind > 0x8DF5) {
				c.fail(INVALID_ENUM);
				return null;
			}
			return new JsDom(proto("WebGLShaderPrecisionFormat"), ulong(a[1]) >= 0x8DF3 ? new GlPrecision(31, 30, 0) : new GlPrecision(127, 127, 23));
		});

		// shaders and programs
		function live<T:GlObject>(c:WebGlContext, o:Null<T>):Null<T> {
			if (o == null || alive(c, o)) return o;
			c.fail(INVALID_VALUE);
			return null;
		}
		inline function shader(c:WebGlContext, v:Dynamic)
			return live(c, owned(c, v, GlShader, "WebGLShader", false));
		inline function program(c:WebGlContext, v:Dynamic)
			return live(c, owned(c, v, GlProgram, "WebGLProgram", false));
		def("createShader", 1, (c, a) -> {
			var type = ulong(a[0]);
			if (type == 0x8B31 || type == 0x8B30) return new GlShader(c, type).object;
			c.fail(INVALID_ENUM);
			return null;
		});
		run("shaderSource", 2, (c, a) -> {
			var s = shader(c, a[0]);
			if (s != null) s.source = str(a[1]);
		});
		run("compileShader", 1, (c, a) -> {
			var s = shader(c, a[0]);
			if (s != null) c.compile(s);
		});
		def("getShaderSource", 1, (c, a) -> shader(c, a[0])?.source);
		def("getShaderParameter", 2, (c, a) -> {
			var s = shader(c, a[0]);
			if (s == null) return null;
			var r:Dynamic = switch ulong(a[1]) {
				case 0x8B4F: (int(s.type) : Dynamic);
				case 0x8B80: s.deleted;
				case 0x8B81: s.parsed != null && s.parsed.ok;
				case _: c.fail(INVALID_ENUM); null;
			}
			return r;
		});
		def("getShaderInfoLog", 1, (c, a) -> {
			var s = shader(c, a[0]);
			return s == null ? null : s.parsed == null ? "" : s.parsed.infoLog;
		});
		run("deleteShader", 1, (c, a) -> {
			var s = owned(c, a[0], GlShader, "WebGLShader");
			if (s != null) s.deleted = true;
		});
		def("createProgram", 0, (c, _) -> new GlProgram(c).object);
		run("attachShader", 2, (c, a) -> {
			var p = program(c, a[0]), s = shader(c, a[1]);
			if (p == null || s == null) return;
			if ((s.type == 0x8B31 ? p.vertex : p.fragment) != null) return c.fail(INVALID_OPERATION);
			if (s.type == 0x8B31) p.vertex = s else p.fragment = s;
			s.uses++;
		});
		run("detachShader", 2, (c, a) -> {
			var p = program(c, a[0]), s = shader(c, a[1]);
			if (p == null || s == null) return;
			if (p.vertex != s && p.fragment != s) return c.fail(INVALID_OPERATION);
			if (p.vertex == s) p.vertex = null else p.fragment = null;
			s.uses--;
		});
		run("bindAttribLocation", 3, (c, a) -> {
			var p = program(c, a[0]), at = ulong(a[1]), name = named(c, a[2]);
			if (p == null || name == null) return;
			if (reserved(name)) c.fail(INVALID_OPERATION);
			else if (at < 0 || at >= 16) c.fail(INVALID_VALUE);
			else p.locations.set(name, at);
		});
		run("linkProgram", 1, (c, a) -> {
			var p = program(c, a[0]);
			if (p != null) c.linkProgram(p);
		});
		run("validateProgram", 1, (c, a) -> program(c, a[0]));
		def("getProgramParameter", 2, (c, a) -> {
			var p = program(c, a[0]);
			if (p == null) return null;
			var l = p.linked ? p.link : null;
			var r:Dynamic = switch ulong(a[1]) {
				case 0x8B80: (p.deleted : Dynamic);
				case 0x8B82 | 0x8B83: p.linked;
				case 0x8B85: int((p.vertex != null ? 1 : 0) + (p.fragment != null ? 1 : 0));
				case 0x8B89: int(l == null ? 0 : l.layout.attribs.length);
				case 0x8B86: int(l == null ? 0 : l.uniforms.length);
				case 0x8A36 if (c.version == 2): int(l == null ? 0 : l.layout.blocks.length);
				case 0x8C83 if (c.version == 2): int(0);
				case 0x8C7F if (c.version == 2): int(0x8C8C);
				case _: c.fail(INVALID_ENUM); null;
			}
			return r;
		});
		def("getProgramInfoLog", 1, (c, a) -> program(c, a[0])?.log);
		run("useProgram", 1, (c, a) -> {
			var p = live(c, owned(c, a[0], GlProgram, "WebGLProgram"));
			if (foreign(c, a[0], p)) return;
			if (p != null && !p.linked) return c.fail(INVALID_OPERATION);
			var old = c.program;
			c.program = p;
			if (old != null && old != p && old.deleted) drop(c, old);
		});
		run("deleteProgram", 1, (c, a) -> {
			var p = owned(c, a[0], GlProgram, "WebGLProgram");
			if (p == null || p.deleted) return;
			p.deleted = true;
			if (c.program != p) drop(c, p);
		});
		def("getActiveAttrib", 2, (c, a) -> {
			var p = program(c, a[0]), i = ulong(a[1]);
			if (p == null || !p.linked || i < 0 || i >= p.link.layout.attribs.length) {
				c.fail(INVALID_VALUE);
				return null;
			}
			var at = p.link.layout.attribs[i];
			return info(at.name, at.glType, at.size);
		});
		def("getActiveUniform", 2, (c, a) -> {
			var p = program(c, a[0]), i = ulong(a[1]);
			if (p == null || !p.linked || i < 0 || i >= p.link.uniforms.length) {
				c.fail(INVALID_VALUE);
				return null;
			}
			var u = p.link.uniforms[i];
			return info(StringTools.replace(u.isArray ? u.name + "[0]" : u.name, "helder_", "gl_"), u.glType, u.size);
		});
		def("getAttribLocation", 2, (c, a) -> {
			var p = program(c, a[0]), name = named(c, a[1]);
			if (p == null || name == null) return int(-1);
			if (!p.linked) c.fail(INVALID_OPERATION);
			if (reserved(name)) return int(-1);
			if (!p.linked) {
				c.fail(INVALID_OPERATION);
				return int(-1);
			}
			for (at in p.link.layout.attribs) if (at.name == name) return int(at.location);
			return int(-1);
		});
		def("getUniformLocation", 2, (c, a) -> {
			var p = program(c, a[0]), name = named(c, a[1]);
			if (p == null || name == null) return null;
			if (!p.linked) c.fail(INVALID_OPERATION);
			if (reserved(name)) return null;
			var l = p.find(name);
			return l == null ? null : new JsDom(proto("WebGLUniformLocation"), l);
		});
		def("getUniform", 2, (c, a) -> {
			var p = program(c, a[0]), l = of(a[1], GlUniformLocation, "WebGLUniformLocation");
			if (p != null && l.program == p && l.link == p.link) return c.getUniform(p, l);
			c.fail(INVALID_OPERATION);
			return null;
		});
		def("getAttachedShaders", 1, (c, a) -> {
			var p = program(c, a[0]);
			return p == null ? null : array([for (s in [p.vertex, p.fragment]) if (s != null) s.object]);
		});
		for (n in 1...5) {
			run('uniform${n}f', n + 1, (c, a) -> c.setUniform(a[0], n, 0, a, 1));
			run('uniform${n}i', n + 1, (c, a) -> c.setUniform(a[0], n, 1, a, 1));
			run('uniform${n}fv', 2, (c, a) -> c.setUniforms(a, n, 0));
			run('uniform${n}iv', 2, (c, a) -> c.setUniforms(a, n, 1));
			run('vertexAttrib${n}f', n + 1, (c, a) -> value(c, ulong(a[0]), [for (i in 0...n) num(a[i + 1])]));
			run('vertexAttrib${n}fv', 2, (c, a) -> {
				var v = @:privateAccess c.numbers(a[1], a, 2);
				if (v.length < n) c.fail(INVALID_VALUE) else value(c, ulong(a[0]), v.slice(0, n));
			});
		}
		for (n in 2...5) run('uniformMatrix${n}fv', 3, (c, a) -> c.setMatrices(a, "mat" + n));

		// buffers and attributes
		inline function buffer(c:WebGlContext, v:Dynamic)
			return owned(c, v, GlBuffer, "WebGLBuffer");
		def("createBuffer", 0, (c, _) -> new GlBuffer(c).object);
		run("bindBuffer", 2, (c, a) -> {
			var target = ulong(a[0]), b = buffer(c, a[1]);
			switch target {
				case 0x8892:
				case 0x8893:
				case 0x8A11 | 0x8F36 | 0x8F37 | 0x88EB | 0x88EC | 0x8C8E if (c.version == 2):
				case _: return c.fail(INVALID_ENUM);
			}
			if (foreign(c, a[1], b)) return;
			if (b != null) {
				if (b.deleted) return c.fail(INVALID_OPERATION);
				if (target != 0x8F36 && target != 0x8F37) {
					if (b.target != 0 && (b.target == 0x8893) != (target == 0x8893)) return c.fail(INVALID_OPERATION);
					b.target = target;
				}
			}
			if (target == 0x8893) c.array.elements = b else c.buffers.set(target, b);
		});
		run("bufferData", 3, (c, a) -> c.bufferData(a));
		run("bufferSubData", 3, (c, a) -> c.bufferSubData(a));
		run("deleteBuffer", 1, (c, a) -> {
			var b = buffer(c, a[0]);
			if (b == null || b.deleted) return;
			b.deleted = true;
			for (k => v in c.buffers) if (v == b) c.buffers.set(k, null);
			if (c.array.elements == b) c.array.elements = null;
			for (p in c.array.pointers) if (p.buffer == b) p.buffer = null;
			for (to in [c.uniformBuffers, c.feedbackBuffers]) for (i in 0...to.length) if (to[i]?.buffer == b) to[i] = null;
			b.dispose();
		});
		def("getBufferParameter", 2, (c, a) -> {
			var b = c.bufferAt(ulong(a[0]));
			if (b == null) return null;
			var name = ulong(a[1]);
			if (name == 0x8764 || name == 0x8765) return int(name == 0x8764 ? b.size : b.usage);
			c.fail(INVALID_ENUM);
			return null;
		});
		for (on in [true, false]) run(on ? "enableVertexAttribArray" : "disableVertexAttribArray", 1, (c, a) -> {
			var p = pointer(c, a[0]);
			if (p != null) p.enabled = on;
		});
		run("vertexAttribPointer", 6, (c, a) -> point(c, a, bool(a[3]), false, long(a[4]), offset(a[5])));
		def("getVertexAttrib", 2, (c, a) -> {
			var p = pointer(c, a[0]), i = ulong(a[0]);
			if (p == null) return null;
			var r:Dynamic = switch ulong(a[1]) {
				case 0x8622: (p.enabled : Dynamic);
				case 0x8623: int(p.size);
				case 0x8624: int(p.stride);
				case 0x8625: int(p.type);
				case 0x886A: p.normalized;
				case 0x88FD if (c.version == 2): p.integer;
				case 0x88FE if (c.version == 2 || c.has("ANGLE_instanced_arrays")): int(p.divisor);
				case 0x889F: wrapped(p.buffer);
				case 0x8626: TypedArrays.ofBytes(c.values[i].sub(0, 16), c.valueTypes[i] == 0x1406 ? TypedArrays.FLOAT32 : c.valueTypes[i] == 0x1404 ? TypedArrays.INT32 : TypedArrays.UINT32);
				case _: c.fail(INVALID_ENUM); null;
			}
			return r;
		});
		def("getVertexAttribOffset", 2, (c, a) -> {
			if (ulong(a[1]) != 0x8645) c.fail(INVALID_ENUM);
			return int(pointer(c, a[0])?.offset ?? 0);
		});

		// textures
		inline function texture(c:WebGlContext, v:Dynamic)
			return owned(c, v, GlTexture, "WebGLTexture");
		def("createTexture", 0, (c, _) -> new GlTexture(c).object);
		run("activeTexture", 1, (c, a) -> {
			var u = ulong(a[0]) - 0x84C0;
			if (u < 0 || u >= 32) c.fail(INVALID_ENUM) else c.unit = u;
		});
		run("bindTexture", 2, (c, a) -> {
			var target = ulong(a[0]), t = texture(c, a[1]), k = c.kindOf(target);
			if (k < 0 || target >= 0x8515 && target <= 0x851A) return c.fail(INVALID_ENUM);
			if (foreign(c, a[1], t)) return;
			if (t != null) {
				if (t.deleted || t.target != 0 && t.target != target) return c.fail(INVALID_OPERATION);
				t.target = target;
				t.kind = cast k;
			}
			c.bound[k][c.unit] = t;
		});
		run("texImage2D", 6, (c, a) -> c.texImage2D(a));
		run("texSubImage2D", 7, (c, a) -> c.texSubImage(a, false));
		for (n in ["texParameteri", "texParameterf"]) run(n, 3, (c, a) -> {
			var target = ulong(a[0]), name = ulong(a[1]), v = num(a[2]);
			if (target >= 0x8515 && target <= 0x851A) return c.fail(INVALID_ENUM);
			var t = c.textureAt(target);
			if (t == null) return;
			if (!filter(c, name, v, true)) return;
			t.sampler.set(name, v);
			if (name == 0x813D) t.version++;
		});
		def("getTexParameter", 2, (c, a) -> {
			var target = ulong(a[0]), name = ulong(a[1]), two = c.version == 2;
			if (target >= 0x8515 && target <= 0x851A) {
				c.fail(INVALID_ENUM);
				return null;
			}
			var t = c.textureAt(target);
			if (t == null) return null;
			var known = switch name {
				case 0x2800 | 0x2801 | 0x2802 | 0x2803: true;
				case 0x84FE: c.has("EXT_texture_filter_anisotropic");
				case 0x8072 | 0x813A | 0x813B | 0x813C | 0x813D | 0x884C | 0x884D | 0x912F | 0x82DF: two;
				case _: false;
			}
			if (!known) {
				c.fail(INVALID_ENUM);
				return null;
			}
			var r:Dynamic = switch name {
				case 0x912F: (t.immutable : Dynamic);
				case 0x82DF: int(t.immutable ? t.levels : 0);
				case _: t.sampler.get(name);
			}
			return r;
		});
		run("generateMipmap", 1, (c, a) -> c.generateMipmap(ulong(a[0])));
		run("deleteTexture", 1, (c, a) -> {
			var t = texture(c, a[0]);
			if (t != null) c.deleteImage(t);
		});
		run("copyTexImage2D", 8, (c, a) -> c.copyTexImage2D(ulong(a[0]), long(a[1]), ulong(a[2]), long(a[3]), long(a[4]), long(a[5]), long(a[6]), long(a[7])));
		run("copyTexSubImage2D", 8, (c, a) -> c.copyTexSubImage(ulong(a[0]), long(a[1]), long(a[2]), long(a[3]), 0, long(a[4]), long(a[5]), long(a[6]), long(a[7])));
		// (no compressed format is offered)
		run("compressedTexImage2D", 7, (c, a) -> a[6] == null ? error("TypeError", "The data is not an ArrayBufferView") : c.fail(INVALID_ENUM));
		run("compressedTexSubImage2D", 8, (c, a) -> a[7] == null ? error("TypeError", "The data is not an ArrayBufferView") : c.fail(INVALID_ENUM));

		// framebuffers
		def("createFramebuffer", 0, (c, _) -> new GlFramebuffer(c).object);
		run("bindFramebuffer", 2, (c, a) -> {
			var t = ulong(a[0]), f = owned(c, a[1], GlFramebuffer, "WebGLFramebuffer");
			if (!framebufferTarget(c, t)) return c.fail(INVALID_ENUM);
			if (foreign(c, a[1], f)) return;
			if (f != null && f.deleted) return c.fail(INVALID_OPERATION);
			if (f != null) f.bound = true;
			if (t != 0x8CA8) c.drawTo = f;
			if (t != 0x8CA9) c.readFrom = f;
		});
		run("framebufferTexture2D", 5, (c, a) -> {
			var t = texture(c, a[3]), face = ulong(a[2]), level = long(a[4]);
			if (!framebufferTarget(c, ulong(a[0])) || face != 0x0DE1 && (face < 0x8515 || face > 0x851A)) return c.fail(INVALID_ENUM);
			if (foreign(c, a[3], t)) return;
			if (t != null && (level < 0 || level > (c.version == 1 && !c.has("OES_fbo_render_mipmap") ? 0 : 14))) return c.fail(INVALID_VALUE);
			if (t != null && (face == 0x0DE1) != (t.kind == Flat)) return c.fail(INVALID_OPERATION);
			c.attach(ulong(a[0]), ulong(a[1]), t, long(a[4]), face >= 0x8515 && face <= 0x851A ? face - 0x8515 : 0);
		});
		run("framebufferRenderbuffer", 4, (c, a) -> {
			var r = owned(c, a[3], GlRenderbuffer, "WebGLRenderbuffer");
			if (!framebufferTarget(c, ulong(a[0])) || ulong(a[2]) != 0x8D41) return c.fail(INVALID_ENUM);
			if (!foreign(c, a[3], r)) c.attach(ulong(a[0]), ulong(a[1]), r, 0, 0);
		});
		def("checkFramebufferStatus", 1, (c, a) -> {
			var t = ulong(a[0]);
			if (!framebufferTarget(c, t)) {
				c.fail(INVALID_ENUM);
				return int(0);
			}
			return int(c.framebufferAt(t)?.status() ?? 0x8CD5);
		});
		run("deleteFramebuffer", 1, (c, a) -> {
			var f = owned(c, a[0], GlFramebuffer, "WebGLFramebuffer");
			if (f == null || f.deleted) return;
			f.deleted = true;
			f.drop(null);
			if (c.drawTo == f) c.drawTo = null;
			if (c.readFrom == f) c.readFrom = null;
		});
		def("getFramebufferAttachmentParameter", 3, function(c, a):Dynamic {
			var f = c.framebufferAt(ulong(a[0])), at = ulong(a[1]), name = ulong(a[2]), two = c.version == 2;
			function no(e:Int):Dynamic {
				c.fail(e);
				return null;
			}
			if (!framebufferTarget(c, ulong(a[0]))) return no(INVALID_ENUM);
			if (f == null && two) {
				if (at != 0x0405 && at != 0x1801 && at != 0x1802) return no(INVALID_ENUM);
				var there = at == 0x0405 || (at == 0x1801 ? c.hasDepth : c.hasStencil);
				return switch name {
					case 0x8CD0: int(there ? 0x8218 : 0);
					case 0x8210: int(0x2601);
					case 0x8211: int(at == 0x1801 ? 0x1406 : at == 0x1802 ? 0x1405 : 0x8C17);
					case 0x8212 | 0x8213 | 0x8214: int(at == 0x0405 ? 8 : 0);
					case 0x8215: int(at == 0x0405 && c.alpha ? 8 : 0);
					case 0x8216: int(at == 0x1801 && there ? 24 : 0);
					case 0x8217: int(at == 0x1802 && there ? 8 : 0);
					case _: no(INVALID_ENUM);
				}
			}
			if (!c.isPoint(at)) return no(INVALID_ENUM);
			if (f == null) return no(INVALID_OPERATION);
			var i = at == 0x821A && !two ? f.both : at == 0x8D00 || at == 0x821A ? f.depth : at == 0x8D20 ? f.stencil : f.colors[(at - 0x8CE0) & 7];
			if (two && at == 0x821A && f.depth?.image != f.stencil?.image) return no(INVALID_OPERATION);
			var texture = i != null && Std.isOfType(i.image, GlTexture);
			var known = switch name {
				case 0x8CD0: true;
				case 0x8CD1: i != null || two;
				case 0x8CD2 | 0x8CD3: texture || two && i == null;
				case 0x8CD4: two && (texture || i == null);
				case 0x8210: two || i != null && c.has("EXT_sRGB");
				case 0x8211: two || i != null && (c.has("EXT_color_buffer_half_float") || c.has("WEBGL_color_buffer_float"));
				case _: two && name >= 0x8212 && name <= 0x8217;
			}
			if (!known) return no(INVALID_ENUM);
			if (i == null && name != 0x8CD0 && name != 0x8CD1) return no(INVALID_OPERATION);
			var format = i?.image.format;
			function bits(k:Int):Int
				return format == null || format.depth || k >= format.channels || k == 3 && format.noAlpha ? 0 : switch format.type {
					case 0x8368: k == 3 ? 2 : 10;
					case 0x8C3B: k == 2 ? 10 : 11;
					case t: GlFormat.typeBytes(t) * 8;
				}
			var r:Dynamic = switch ulong(a[2]) {
				case 0x8CD0: (int(i == null ? 0 : Std.isOfType(i.image, GlTexture) ? 0x1702 : 0x8D41) : Dynamic);
				case 0x8CD1: i == null ? null : i.image.object;
				case 0x8CD2: int(i == null ? 0 : i.level);
				case 0x8CD3: int(i != null && i.image.kind == Cube ? 0x8515 + i.layer : 0);
				case 0x8CD4: int(i == null ? 0 : i.layer);
				case 0x8210: int(i != null && i.image.format != null && i.image.format.id == 0x8C43 ? 0x8C40 : 0x2601);
				case 0x8211 if (at == 0x821A): c.fail(INVALID_OPERATION); null;
				case 0x8211: int(format == null ? 0x8C17 : at == 0x8D20 ? 0x1405 : format.integer ? (format.signed ? 0x1404 : 0x1405) : format.depth ? (i.image.internal == 0x8CAC || i.image.internal == 0x8CAD ? 0x1406 : 0x8C17)
						: format.type == 0x1406 || format.type == 0x140B || format.type == 0x8C3B ? 0x1406 : format.type == 0x1400 ? 0x8F9C : 0x8C17);
				case 0x8212 | 0x8213 | 0x8214 | 0x8215: int(bits(name - 0x8212));
				case 0x8216: int(format == null || !format.depth || i.image.internal == 0x8D48 ? 0 : i.image.internal == 0x81A5 ? 16 : i.image.internal == 0x8CAC || i.image.internal == 0x8CAD ? 32 : 24);
				case 0x8217: int(format != null && format.stencil ? 8 : 0);
				case _: c.fail(INVALID_ENUM); null;
			}
			return r;
		});
		def("createRenderbuffer", 0, (c, _) -> new GlRenderbuffer(c).object);
		run("bindRenderbuffer", 2, (c, a) -> {
			var r = owned(c, a[1], GlRenderbuffer, "WebGLRenderbuffer");
			if (ulong(a[0]) != 0x8D41) return c.fail(INVALID_ENUM);
			if (foreign(c, a[1], r)) return;
			if (r != null && r.deleted) return c.fail(INVALID_OPERATION);
			if (r != null) r.target = 0x8D41;
			c.renderbuffer = r;
		});
		run("renderbufferStorage", 4, (c, a) -> if (ulong(a[0]) != 0x8D41) c.fail(INVALID_ENUM) else c.renderbufferStorage(0, ulong(a[1]), long(a[2]), long(a[3])));
		run("deleteRenderbuffer", 1, (c, a) -> {
			var r = owned(c, a[0], GlRenderbuffer, "WebGLRenderbuffer");
			if (r != null) c.deleteImage(r);
		});
		def("getRenderbufferParameter", 2, (c, a) -> {
			var r = c.renderbuffer, name = ulong(a[1]);
			if (ulong(a[0]) != 0x8D41 || !(name >= 0x8D42 && name <= 0x8D44 || name >= 0x8D50 && name <= 0x8D55 || name == 0x8CAB && c.version == 2)) {
				c.fail(INVALID_ENUM);
				return null;
			}
			if (r == null) {
				c.fail(INVALID_OPERATION);
				return null;
			}
			var f = r.format;
			return int(switch name {
				case 0x8D42: r.width;
				case 0x8D43: r.height;
				case 0x8D44: r.internal;
				case 0x8CAB: r.samples > 1 ? r.samples : 0;
				case 0x8D54: f != null && f.depth && r.internal != 0x8D48 ? (r.internal == 0x81A5 ? 16 : 24) : 0;
				case 0x8D55: f != null && f.stencil ? 8 : 0;
				case 0x8D53: f == null || f.depth || f.noAlpha ? 0 : 8;
				case _: f == null || f.depth ? 0 : 8;
			});
		});

		run("drawArrays", 3, (c, a) -> c.drawArrays(ulong(a[0]), long(a[1]), long(a[2]), 1));
		run("drawElements", 4, (c, a) -> c.drawElements(ulong(a[0]), long(a[1]), ulong(a[2]), offset(a[3]), 1));
		run("readPixels", 7, (c, a) -> c.readPixels(a));
		def("isShader", 1, (c, a) -> is(c, a[0], cast GlShader, "WebGLShader"));
		def("isProgram", 1, (c, a) -> is(c, a[0], cast GlProgram, "WebGLProgram"));
		def("isBuffer", 1, (c, a) -> is(c, a[0], cast GlBuffer, "WebGLBuffer") && ((a[0] : JsDom).target : GlBuffer).target != 0);
		def("isTexture", 1, (c, a) -> is(c, a[0], cast GlTexture, "WebGLTexture") && ((a[0] : JsDom).target : GlTexture).target != 0);
		def("isFramebuffer", 1, (c, a) -> is(c, a[0], cast GlFramebuffer, "WebGLFramebuffer") && ((a[0] : JsDom).target : GlFramebuffer).bound);
		def("isRenderbuffer", 1, (c, a) -> is(c, a[0], cast GlRenderbuffer, "WebGLRenderbuffer") && ((a[0] : JsDom).target : GlRenderbuffer).target != 0);
	}

	// WebGL 2's own
	static function second(def:(String, Int, GlOp) -> Void) {
		inline function run(name:String, n:Int, f:(WebGlContext, Array<Dynamic>) -> Void)
			def(name, n, (c, a) -> {
				f(c, a);
				return undef();
			});
		vertexArrays(def, "", "WebGLVertexArrayObject");
		instances(def, "");
		run("drawRangeElements", 6, (c, a) -> c.drawElements(ulong(a[0]), long(a[3]), ulong(a[4]), offset(a[5]), 1));
		run("vertexAttribIPointer", 5, (c, a) -> point(c, a, false, true, long(a[3]), offset(a[4])));
		for (u in [false, true]) {
			run(u ? "vertexAttribI4ui" : "vertexAttribI4i", 5, (c, a) -> integers(c, ulong(a[0]), [for (i in 1...5) long(a[i])], u));
			run(u ? "vertexAttribI4uiv" : "vertexAttribI4iv", 2, (c, a) -> integers(c, ulong(a[0]), [for (v in @:privateAccess c.numbers(a[1], a, 2)) long(v)], u));
		}

		// uniforms and their blocks
		for (n in 1...5) {
			run('uniform${n}ui', n + 1, (c, a) -> c.setUniform(a[0], n, 2, a, 1));
			run('uniform${n}uiv', 2, (c, a) -> c.setUniforms(a, n, 2));
		}
		for (n in ["2x3", "2x4", "3x2", "3x4", "4x2", "4x3"]) run('uniformMatrix${n}fv', 3, (c, a) -> c.setMatrices(a, "mat" + n));
		inline function linked(c:WebGlContext, v:Dynamic):Null<GlProgram> {
			var p = owned(c, v, GlProgram, "WebGLProgram");
			if (p != null && !p.linked) {
				c.fail(INVALID_OPERATION);
				p = null;
			}
			return p;
		}
		def("getUniformBlockIndex", 2, (c, a) -> {
			var p = linked(c, a[0]), name = str(a[1]);
			if (p != null) for (b in p.link.layout.blocks) if (b.name == name) return int(b.index);
			return 4294967295.0;
		});
		run("uniformBlockBinding", 3, (c, a) -> {
			var p = linked(c, a[0]), i = ulong(a[1]), to = ulong(a[2]);
			if (p == null) return;
			if (i < 0 || i >= p.bindings.length || to < 0 || to >= c.uniformBuffers.length) return c.fail(INVALID_VALUE);
			p.bindings[i] = to;
		});
		def("getActiveUniformBlockName", 2, (c, a) -> linked(c, a[0])?.link.layout.blocks[ulong(a[1])]?.name);
		def("getActiveUniformBlockParameter", 3, (c, a) -> {
			var p = linked(c, a[0]), b = p?.link.layout.blocks[ulong(a[1])];
			if (b == null) {
				c.fail(INVALID_VALUE);
				return null;
			}
			var members = [for (i in 0...p.link.uniforms.length) if (p.link.uniforms[i].block == b.index) i];
			var r:Dynamic = switch ulong(a[2]) {
				case 0x8A3F: (int(p.bindings[b.index]) : Dynamic);
				case 0x8A40: int(b.size);
				case 0x8A42: int(members.length);
				case 0x8A43: ints(members, TypedArrays.UINT32);
				case 0x8A44: b.vertexSlot >= 0;
				case 0x8A46: b.fragmentSlot >= 0;
				case _: c.fail(INVALID_ENUM); null;
			}
			return r;
		});
		def("getUniformIndices", 2, (c, a) -> {
			var p = linked(c, a[0]);
			if (p == null) return null;
			return array([for (n in sequence(a[1])) {
				var name = str(n), at = 4294967295.0;
				for (i in 0...p.link.uniforms.length) if (p.link.uniforms[i].name == name || p.link.uniforms[i].isArray && p.link.uniforms[i].name + "[0]" == name) at = i;
				at;
			}]);
		});
		def("getActiveUniforms", 3, (c, a) -> {
			var p = linked(c, a[0]), name = ulong(a[2]);
			if (p == null) return null;
			if (name < 0x8A37 || name > 0x8A3E || name == 0x8A39) {
				c.fail(INVALID_ENUM);
				return null;
			}
			var out:Array<Dynamic> = [];
			for (v in sequence(a[1])) {
				var u = p.link.uniforms[ulong(v)];
				if (u == null) {
					c.fail(INVALID_VALUE);
					return null;
				}
				var inside = u.block >= 0;
				out.push(switch name {
					case 0x8A37: (int(u.glType) : Dynamic);
					case 0x8A38: int(u.size);
					case 0x8A3A: int(u.block);
					case 0x8A3B: int(inside ? u.offset : -1);
					case 0x8A3C: int(inside ? (u.isArray ? u.stride : 0) : -1);
					case 0x8A3D: int(inside ? (GlslEs.isMatrix(u.type) ? 16 : 0) : -1);
					case 0x8A3E: false;
					case _: null;
				});
			}
			return array(out);
		});
		def("getFragDataLocation", 2, (c, a) -> {
			var p = linked(c, a[0]), name = str(a[1]);
			return int(p?.link.outputs.get(name) ?? -1);
		});
		run("bindBufferBase", 3, (c, a) -> range(c, a, 0, -1));
		run("bindBufferRange", 5, (c, a) -> {
			var at = long(a[3]), size = long(a[4]);
			if (at < 0 || size <= 0 && a[2] != null || at % (ulong(a[0]) == 0x8A11 ? 256 : 4) != 0) return c.fail(INVALID_VALUE);
			range(c, a, at, size);
		});
		def("getIndexedParameter", 2, function(c, a):Dynamic {
			var name = ulong(a[0]), i = ulong(a[1]), uniform = name >= 0x8A28 && name <= 0x8A2A;
			if (!uniform && name != 0x8C8F && name != 0x8C84 && name != 0x8C85) {
				c.fail(INVALID_ENUM);
				return null;
			}
			var from = uniform ? c.uniformBuffers : c.feedbackBuffers;
			if (i < 0 || i >= from.length) {
				c.fail(INVALID_VALUE);
				return null;
			}
			var b = from[i];
			return switch name {
				case 0x8A28 | 0x8C8F: wrapped(b?.buffer);
				case 0x8A29 | 0x8C84: int(b?.offset ?? 0);
				case _: int(b == null || b.size < 0 ? 0 : b.size);
			}
		});
		run("copyBufferSubData", 5, (c, a) -> {
			var from = c.bufferAt(ulong(a[0])), to = c.bufferAt(ulong(a[1])), x = long(a[2]), y = long(a[3]), n = long(a[4]);
			if (from == null || to == null) return c.fail(INVALID_OPERATION);
			if (x < 0 || y < 0 || n < 0 || x > from.size - n || y > to.size - n || from == to && Math.abs(x - y) < n) return c.fail(INVALID_VALUE);
			if ((from.target == 0x8893) != (to.target == 0x8893) && from.target != 0 && to.target != 0) return c.fail(INVALID_OPERATION);
			to.bytes.blit(y, from.bytes, x, n);
			to.changed(y, y + n);
		});
		run("getBufferSubData", 3, (c, a) -> {
			if (!@:privateAccess WebGlContext.isView(a[2])) error("TypeError", "The destination is not an ArrayBufferView");
			var b = c.bufferAt(ulong(a[0])), at = long(a[1]);
			if (b == null) return;
			var to = @:privateAccess c.part(a[2], a, 3);
			if (to == null) return;
			if (at < 0 || at > b.size - to.length) return c.fail(INVALID_VALUE);
			to.bytes.blit(to.offset, b.bytes, at, to.length);
		});

		// textures and samplers
		run("texImage3D", 10, (c, a) -> c.texImage3D(a));
		run("texSubImage3D", 11, (c, a) -> c.texSubImage(a, true));
		run("texStorage2D", 5, (c, a) -> c.texStorage(a, false));
		run("texStorage3D", 6, (c, a) -> c.texStorage(a, true));
		run("copyTexSubImage3D", 9, (c, a) -> c.copyTexSubImage(ulong(a[0]), long(a[1]), long(a[2]), long(a[3]), long(a[4]), long(a[5]), long(a[6]), long(a[7]), long(a[8]), true));
		run("compressedTexImage3D", 8, (c, _) -> c.fail(INVALID_ENUM));
		run("compressedTexSubImage3D", 10, (c, _) -> c.fail(INVALID_ENUM));
		function sampler(c:WebGlContext, v:Dynamic, nullable = true):Null<GlSamplerObject> {
			var s = owned(c, v, GlSamplerObject, "WebGLSampler", nullable);
			if (nullable || s == null || !s.deleted) return s;
			c.fail(INVALID_OPERATION);
			return null;
		}
		def("createSampler", 0, (c, _) -> new GlSamplerObject(c).object);
		run("bindSampler", 2, (c, a) -> {
			var u = ulong(a[0]), s = sampler(c, a[1]);
			if (foreign(c, a[1], s)) return;
			if (u < 0 || u >= 32) c.fail(INVALID_VALUE);
			else if (s != null && s.deleted) c.fail(INVALID_OPERATION);
			else c.samplers[u] = s;
		});
		run("deleteSampler", 1, (c, a) -> {
			var s = sampler(c, a[0]);
			if (s == null) return;
			s.deleted = true;
			for (i in 0...32) if (c.samplers[i] == s) c.samplers[i] = null;
		});
		for (n in ["samplerParameteri", "samplerParameterf"]) run(n, 3, (c, a) -> {
			var s = sampler(c, a[0], false);
			if (s != null && filter(c, ulong(a[1]), num(a[2]), false)) s.sampler.set(ulong(a[1]), num(a[2]));
		});
		def("getSamplerParameter", 2, function(c, a):Dynamic {
			var s = sampler(c, a[0], false), name = ulong(a[1]), v = name == 0x813C || name == 0x813D ? null : s?.sampler.get(name);
			if (s != null && v == null) c.fail(INVALID_ENUM);
			return v;
		});
		def("isSampler", 1, (c, a) -> is(c, a[0], cast GlSamplerObject, "WebGLSampler"));

		// framebuffers
		run("framebufferTextureLayer", 5, (c, a) -> {
			var t = owned(c, a[2], GlTexture, "WebGLTexture"), level = long(a[3]), layer = long(a[4]);
			if (!framebufferTarget(c, ulong(a[0]))) return c.fail(INVALID_ENUM);
			if (foreign(c, a[2], t)) return;
			if (t != null && t.kind != Layers && t.kind != Volume) return c.fail(INVALID_OPERATION);
			if (t != null && (level < 0 || level > (t.kind == Volume ? 11 : 14) || layer < 0 || layer >= 2048)) return c.fail(INVALID_VALUE);
			c.attach(ulong(a[0]), ulong(a[1]), t, level, layer);
		});
		run("renderbufferStorageMultisample", 5, (c, a) -> if (ulong(a[0]) != 0x8D41) c.fail(INVALID_ENUM) else c.renderbufferStorage(long(a[1]), ulong(a[2]), long(a[3]), long(a[4]), true));
		run("blitFramebuffer", 10, (c, a) -> c.blitFramebuffer([for (i in 0...4) long(a[i])], [for (i in 4...8) long(a[i])], ulong(a[8]), ulong(a[9])));
		run("drawBuffers", 1, (c, a) -> c.drawBuffers([for (v in sequence(a[0])) ulong(v)]));
		run("readBuffer", 1, (c, a) -> {
			var v = ulong(a[0]), color = v >= 0x8CE0 && v < 0x8D00, f = c.readFrom;
			if (v != 0 && v != 0x0405 && !color) return c.fail(INVALID_ENUM);
			if (f == null ? color : v == 0x0405 || v > 0x8CE7) return c.fail(INVALID_OPERATION);
			if (f == null) c.defaultRead = v != 0 else f.read = v == 0 ? -1 : v - 0x8CE0;
		});
		for (part in [false, true]) run(part ? "invalidateSubFramebuffer" : "invalidateFramebuffer", part ? 6 : 2, (c, a) -> {
			var target = ulong(a[0]);
			if (!framebufferTarget(c, target)) return c.fail(INVALID_ENUM);
			for (v in sequence(a[1])) {
				var at = ulong(v);
				if (c.framebufferAt(target) == null ? at < 0x1800 || at > 0x1802 : !c.isPoint(at)) return c.fail(INVALID_ENUM);
			}
			if (part && (long(a[4]) < 0 || long(a[5]) < 0)) c.fail(INVALID_VALUE);
		});
		for (kind => n in ["fv", "iv", "uiv"]) run("clearBuffer" + n, 3, (c, a) -> {
			var v = [for (x in sequence(a[2])) num(x)].slice(a.length > 3 ? ulong(a[3]) : 0);
			if (v.length < (ulong(a[0]) == 0x1800 ? 4 : 1)) c.fail(INVALID_VALUE) else if (ulong(a[0]) == 0x84F9) c.fail(INVALID_ENUM) else c.clearBuffer(kind, ulong(a[0]), long(a[1]), v);
		});
		run("clearBufferfi", 4, (c, a) -> if (ulong(a[0]) != 0x84F9) c.fail(INVALID_ENUM) else c.clearBuffer(0, 0x84F9, long(a[1]), [num(a[2]), long(a[3])]));
		def("getInternalformatParameter", 3, (c, a) -> {
			var internal = ulong(a[1]), f = GlFormat.of(internal);
			if (ulong(a[0]) != 0x8D41 || ulong(a[2]) != 0x80A9 || f == null || !f.depth && !GlFormat.renderable(true, internal, 0x1401, c.has)) {
				c.fail(INVALID_ENUM);
				return null;
			}
			return f.integer ? ints([]) : ints([c.driver.maxSamples]);
		});

		// queries and syncs
		inline function query(c:WebGlContext, v:Dynamic)
			return owned(c, v, GlQuery, "WebGLQuery");
		def("createQuery", 0, (c, _) -> new GlQuery(c).object);
		run("deleteQuery", 1, (c, a) -> {
			var q = query(c, a[0]);
			if (q == null || q.deleted) return;
			q.deleted = true;
			if (c.queries.get(q.target) == q) c.endQuery(q.target);
			if (q.id != 0) c.driver.deleteQuery(q.id);
		});
		def("isQuery", 1, (c, a) -> is(c, a[0], cast GlQuery, "WebGLQuery") && ((a[0] : JsDom).target : GlQuery).target != 0);
		run("beginQuery", 2, (c, a) -> {
			var q = query(c, a[1]), t = ulong(a[0]);
			if (t != 0x8C2F && t != 0x8D6A && t != 0x8C88) c.fail(INVALID_ENUM);
			else if (q != null) c.beginQuery(t, q);
		});
		run("endQuery", 1, (c, a) -> c.endQuery(ulong(a[0])));
		def("getQuery", 2, function(c, a):Dynamic {
			var t = ulong(a[0]);
			if (ulong(a[1]) == 0x8865 && (t == 0x8C2F || t == 0x8D6A || t == 0x8C88)) return wrapped(c.queries.get(t));
			c.fail(INVALID_ENUM);
			return null;
		});
		def("getQueryParameter", 2, (c, a) -> {
			var q = owned(c, a[0], GlQuery, "WebGLQuery", false), name = ulong(a[1]);
			if (q == null) return null;
			if (name != 0x8866 && name != 0x8867 || q.deleted || q.target == 0 || c.queries.get(q.target) == q) {
				c.fail(name != 0x8866 && name != 0x8867 ? INVALID_ENUM : INVALID_OPERATION);
				return null;
			}
			return name == 0x8867 ? (q.ready && c.queryResult(q) >= 0 : Dynamic) : int(q.ready && c.queryResult(q) > 0 ? 1 : 0);
		});
		inline function sync(c:WebGlContext, v:Dynamic)
			return owned(c, v, GlSync, "WebGLSync", false);
		// (a read back waits for what is drawn: a sync is always passed)
		def("fenceSync", 2, function(c, a):Dynamic {
			if (ulong(a[0]) != 0x9117 || ulong(a[1]) != 0) {
				c.fail(ulong(a[0]) != 0x9117 ? INVALID_ENUM : INVALID_VALUE);
				return null;
			}
			c.driver.flush();
			var s = new GlSync(c);
			WebGlContext.later(() -> s.ready = true);
			return s.object;
		});
		def("isSync", 1, (c, a) -> is(c, a[0], cast GlSync, "WebGLSync"));
		run("deleteSync", 1, (c, a) -> {
			var s = owned(c, a[0], GlSync, "WebGLSync");
			if (s != null) s.deleted = true;
		});
		def("clientWaitSync", 3, (c, a) -> {
			var s = sync(c, a[0]), bad = s == null ? 0 : s.deleted || ulong(a[1]) & ~1 != 0 ? INVALID_VALUE : num(a[2]) > 0 ? INVALID_OPERATION : 0;
			if (bad != 0) c.fail(bad);
			return int(s == null || bad != 0 ? 0x911D : s.ready ? 0x911A : 0x911B);
		});
		run("waitSync", 3, (c, a) -> {
			var s = sync(c, a[0]);
			if (s != null && (s.deleted || ulong(a[1]) != 0 || num(a[2]) != -1)) c.fail(INVALID_VALUE);
		});
		def("getSyncParameter", 2, function(c, a):Dynamic {
			var s = sync(c, a[0]);
			if (s == null) return null;
			return switch ulong(a[1]) {
				case _ if (s.deleted): c.fail(INVALID_VALUE); null;
				case 0x9112: int(0x9116);
				case 0x9113: int(0x9117);
				case 0x9114: int(s.ready ? 0x9119 : 0x9118);
				case 0x9115: int(0);
				case _: c.fail(INVALID_ENUM); null;
			}
		});

		// transform feedback: its objects only
		def("createTransformFeedback", 0, (c, _) -> new GlTransformFeedback(c).object);
		def("isTransformFeedback", 1, (c, a) -> is(c, a[0], cast GlTransformFeedback, "WebGLTransformFeedback"));
		run("deleteTransformFeedback", 1, (_, _) -> {});
		run("bindTransformFeedback", 2, (_, _) -> {});
		for (n in ["beginTransformFeedback", "endTransformFeedback", "pauseTransformFeedback", "resumeTransformFeedback"])
			run(n, n == "beginTransformFeedback" ? 1 : 0, (c, _) -> c.fail(INVALID_OPERATION));
		run("transformFeedbackVaryings", 3, (_, _) -> {});
		def("getTransformFeedbackVarying", 2, (c, _) -> {
			c.fail(INVALID_VALUE);
			return null;
		});
	}

	static function vertexArrays(def:(String, Int, GlOp) -> Void, suffix:String, name:String) {
		def("createVertexArray" + suffix, 0, (c, _) -> new GlVertexArray(c, name).object);
		def("isVertexArray" + suffix, 1, (c, a) -> is(c, a[0], cast GlVertexArray, name) && ((a[0] : JsDom).target : GlVertexArray).bound);
		def("bindVertexArray" + suffix, 1, (c, a) -> {
			var v = owned(c, a[0], GlVertexArray, name);
			if (foreign(c, a[0], v)) return undef();
			if (v != null && v.deleted) c.fail(INVALID_OPERATION) else c.array = v ?? c.defaultArray;
			c.array.bound = true;
			return undef();
		});
		def("deleteVertexArray" + suffix, 1, (c, a) -> {
			var v = owned(c, a[0], GlVertexArray, name);
			if (v != null) {
				v.deleted = true;
				if (c.array == v) c.array = c.defaultArray;
			}
			return undef();
		});
	}

	static function instances(def:(String, Int, GlOp) -> Void, suffix:String) {
		def("vertexAttribDivisor" + suffix, 2, (c, a) -> {
			var p = pointer(c, a[0]);
			if (p != null) p.divisor = ulong(a[1]);
			return undef();
		});
		def("drawArraysInstanced" + suffix, 4, (c, a) -> {
			c.drawArrays(ulong(a[0]), long(a[1]), long(a[2]), long(a[3]));
			return undef();
		});
		def("drawElementsInstanced" + suffix, 5, (c, a) -> {
			c.drawElements(ulong(a[0]), long(a[1]), ulong(a[2]), offset(a[3]), long(a[4]));
			return undef();
		});
	}

	// ---- parts of the operations

	static function drop(c:WebGlContext, p:GlProgram) {
		if (p.id != 0) c.driver.deleteProgram(p.id);
		p.id = 0;
		p.linked = false;
		for (s in [p.vertex, p.fragment]) if (s != null) s.uses--;
		p.vertex = p.fragment = null;
	}

	// an offset in bytes (past what an Int holds: an odd number past any buffer)
	static function offset(v:Dynamic):Int {
		var n = num(v);
		return Math.isNaN(n) ? 0 : n < 0 ? (n > -1 ? 0 : -1) : n > 0x7fffffff ? 0x7fffffff : Std.int(n);
	}

	static function info(name:String, type:Int, size:Int):JsDom
		return new JsDom(proto("WebGLActiveInfo"), new GlActiveInfo(name, type, size));

	static function box(c:WebGlContext, to:Array<Int>, a:Array<Dynamic>) {
		if (long(a[2]) < 0 || long(a[3]) < 0) return c.fail(INVALID_VALUE);
		for (i in 0...4) to[i] = long(a[i]);
	}

	static function isCap(c:WebGlContext, cap:Int):Bool
		return switch cap {
			case 0x0BE2 | 0x0B71 | 0x0B44 | 0x0C11 | 0x0B90 | 0x8037 | 0x809E | 0x0BD0 | 0x80A0: true;
			case 0x8C89: c.version == 2;
			case _: false;
		}

	static function enable(c:WebGlContext, cap:Int, on:Bool) {
		var s = c.state;
		if (!isCap(c, cap)) return c.fail(INVALID_ENUM);
		switch cap {
			case 0x0BE2: s.blend = on;
			case 0x0B71: s.depthTest = on;
			case 0x0B44: s.cull = on;
			case 0x0C11: s.scissorTest = on;
			case 0x0B90: s.stencilTest = on;
			case 0x8037: s.polygonOffset = on;
			case 0x809E: s.alphaToCoverage = on;
			case 0x8C89: s.discard = on;
			case _:
		}
		c.caps.set(cap, on);
	}

	// blendFuncSeparate's four
	static function factors(c:WebGlContext, a:Array<Dynamic>) {
		var f = [for (i in 0...4) ulong(a[i])];
		for (i => v in f) if (v != 0 && v != 1 && (v < 0x0300 || v > (i & 1 == 0 || c.version == 2 ? 0x0308 : 0x0307)) && (v < 0x8001 || v > 0x8004)) return c.fail(INVALID_ENUM);
		// (a constant colour with a constant alpha)
		inline function color(v:Int)
			return v == 0x8001 || v == 0x8002;
		inline function alpha(v:Int)
			return v == 0x8003 || v == 0x8004;
		if (color(f[0]) && alpha(f[1]) || alpha(f[0]) && color(f[1])) return c.fail(INVALID_OPERATION);
		c.state.srcRgb = f[0];
		c.state.dstRgb = f[1];
		c.state.srcAlpha = f[2];
		c.state.dstAlpha = f[3];
	}

	static function equation(c:WebGlContext, rgb:Int, alpha:Int) {
		var limits = c.version == 2 || c.has("EXT_blend_minmax");
		for (e in [rgb, alpha]) if (e != 0x8006 && e != 0x800A && e != 0x800B && !(limits && (e == 0x8007 || e == 0x8008))) return c.fail(INVALID_ENUM);
		c.state.eqRgb = rgb;
		c.state.eqAlpha = alpha;
	}

	// whether a texture or sampler takes a parameter's value (or an error is said)
	static function filter(c:WebGlContext, name:Int, v:Float, texture:Bool):Bool {
		var two = c.version == 2, i = Std.int(v), e = INVALID_ENUM;
		var ok = switch name {
			case 0x2800: i == 0x2600 || i == 0x2601;
			case 0x2801: i == 0x2600 || i == 0x2601 || i >= 0x2700 && i <= 0x2703;
			case 0x2802 | 0x2803: i == 0x2901 || i == 0x812F || i == 0x8370;
			case 0x8072: two && (i == 0x2901 || i == 0x812F || i == 0x8370);
			case 0x84FE:
				var on = c.has("EXT_texture_filter_anisotropic");
				if (on) e = INVALID_VALUE;
				on && v >= 1;
			case 0x813A | 0x813B: two;
			case 0x813C | 0x813D:
				if (two && texture) e = INVALID_VALUE;
				two && texture && v >= 0;
			case 0x884C: two && (i == 0 || i == 0x884E);
			case 0x884D: two && i >= 0x0200 && i <= 0x0207;
			case _: false;
		}
		if (!ok) c.fail(e);
		return ok;
	}

	static function stencil(c:WebGlContext, face:Int, f:GlStencil->Void) {
		if (face != 0x0404 && face != 0x0405 && face != 0x0408) return c.fail(INVALID_ENUM);
		if (face != 0x0405) f(c.state.front);
		if (face != 0x0404) f(c.state.back);
	}

	static function stencilFunc(c:WebGlContext, face:Int, a:Array<Dynamic>, k:Int) {
		var f = ulong(a[k]);
		if (f < 0x0200 || f > 0x0207) return c.fail(INVALID_ENUM);
		stencil(c, face, s -> {
			s.func = f;
			s.ref = long(a[k + 1]);
			s.mask = long(a[k + 2]);
		});
	}

	static function stencilOp(c:WebGlContext, face:Int, a:Array<Dynamic>, k:Int) {
		var ops = [for (i in 0...3) ulong(a[k + i])];
		for (o in ops) switch o {
			case 0 | 0x1E00 | 0x1E01 | 0x1E02 | 0x1E03 | 0x150A | 0x8507 | 0x8508:
			case _: return c.fail(INVALID_ENUM);
		}
		stencil(c, face, s -> {
			s.fail = ops[0];
			s.depthFail = ops[1];
			s.pass = ops[2];
		});
	}

	static function pointer(c:WebGlContext, v:Dynamic):Null<GlPointer> {
		var i = ulong(v);
		if (i >= 0 && i < 16) return c.array.pointers[i];
		c.fail(INVALID_VALUE);
		return null;
	}

	static function point(c:WebGlContext, a:Array<Dynamic>, normalized:Bool, integer:Bool, stride:Int, offset:Int) {
		var p = pointer(c, a[0]), size = long(a[1]), b = c.buffers.get(0x8892);
		if (p == null) return;
		if (size < 1 || size > 4 || stride < 0 || stride > 255 || offset < 0) return c.fail(INVALID_VALUE);
		var type = ulong(a[2]), two = c.version == 2, ok = switch type {
			case 0x1400 | 0x1401 | 0x1402 | 0x1403: true;
			case 0x1406: !integer;
			case 0x1404 | 0x1405: two;
			case 0x140B | 0x8D9F | 0x8368: two && !integer;
			case _: false;
		}
		if (!ok) return c.fail(INVALID_ENUM);
		if (b == null && offset != 0 || (type == 0x8D9F || type == 0x8368) && size != 4) return c.fail(INVALID_OPERATION);
		var n = GlFormat.typeBytes(type);
		if (stride % n != 0 || offset % n != 0) return c.fail(INVALID_OPERATION);
		p.size = size;
		p.type = type;
		p.normalized = normalized;
		p.integer = integer;
		p.stride = stride;
		p.offset = offset;
		p.buffer = b;
	}

	static function value(c:WebGlContext, i:Int, v:Array<Float>) {
		if (i < 0 || i >= 16) return c.fail(INVALID_VALUE);
		c.valueTypes[i] = 0x1406;
		for (k in 0...4) c.values[i].setFloat(k * 4, k < v.length ? v[k] : k == 3 ? 1 : 0);
	}

	static function integers(c:WebGlContext, i:Int, v:Array<Int>, unsigned:Bool) {
		if (i < 0 || i >= 16 || v.length < 4) return c.fail(INVALID_VALUE);
		c.valueTypes[i] = unsigned ? 0x1405 : 0x1404;
		for (k in 0...4) c.values[i].setInt32(k * 4, v[k]);
	}

	static function range(c:WebGlContext, a:Array<Dynamic>, offset:Int, size:Int) {
		var target = ulong(a[0]), i = ulong(a[1]), b = owned(c, a[2], GlBuffer, "WebGLBuffer");
		if (target != 0x8A11 && target != 0x8C8E) return c.fail(INVALID_ENUM);
		var to = target == 0x8A11 ? c.uniformBuffers : c.feedbackBuffers;
		if (i < 0 || i >= to.length) return c.fail(INVALID_VALUE);
		if (foreign(c, a[2], b)) return;
		if (b != null && (b.deleted || b.target == 0x8893)) return c.fail(INVALID_OPERATION);
		if (b != null && b.target == 0) b.target = target;
		c.buffers.set(target, b);
		to[i] = b == null ? null : {buffer: b, offset: offset, size: size};
	}

	static function parameter(c:WebGlContext, name:Int):Dynamic {
		var s = c.state, two = c.version == 2, size = c.gfx.maxTextureSize;
		function bound(t:Int):Dynamic
			return wrapped(c.bound[c.kindOf(t)][c.unit]);
		var known = switch name {
			case 0x8007 | 0x8008: false;
			case 0x9245 | 0x9246: c.has("WEBGL_debug_renderer_info");
			case 0x84FF: c.has("EXT_texture_filter_anisotropic");
			case 0x8B8B: two || c.has("OES_standard_derivatives");
			case 0x85B5: two || c.has("OES_vertex_array_object");
			case 0x8824 | 0x8CDF: two || c.has("WEBGL_draw_buffers");
			case _ if (name >= 0x8825 && name < 0x882D): two || c.has("WEBGL_draw_buffers");
			case 0x8C89 | 0x8D57 | 0x8CAA | 0x8919 | 0x0C02 | 0x8A28 | 0x8F36 | 0x8F37 | 0x88ED | 0x88EF | 0x8E25 | 0x8C8F | 0x8D6B | 0x8904 | 0x8905 | 0x9111 | 0x9247 | 0x8E23 | 0x8E24 | 0x8C8A | 0x8C8B
				| 0x8C80 | 0x84FD | 0x80E8 | 0x80E9 | 0x8B4A | 0x8B49 | 0x8B4B | 0x9122 | 0x9125 | 0x0CF2 | 0x0CF3 | 0x0CF4 | 0x806D | 0x806E | 0x0D02 | 0x0D03 | 0x0D04: two;
			case _: name < 0x8A2B || name > 0x8A34 || two;
		}
		if (!known) {
			c.fail(INVALID_ENUM);
			return null;
		}
		// (the framebuffer's bits)
		var to = c.drawTo, drawn = to?.colors[0]?.image.format, off = to != null && drawn == null;
		var r:Dynamic = switch name {
			case 0x1F00: ("Helder" : Dynamic);
			case 0x1F01: "Helder WebGL";
			case 0x1F02: 'WebGL ${c.version}.0 (Helder)';
			case 0x8B8C: two ? "WebGL GLSL ES 3.00 (Helder)" : "WebGL GLSL ES 1.0 (Helder)";
			case 0x9245: "Helder";
			case 0x9246: "Helder Native GPU (" + Std.string(c.gfx.backend) + ")";
			case 0x0D33 | 0x851C | 0x84E8: int(size);
			case 0x8073 | 0x88FF if (two): int(2048);
			case 0x8869: int(16);
			case 0x8DFB | 0x8DFD: int(1024);
			case 0x8B4A | 0x8B49: int(4096);
			case 0x8DFC: int(15);
			case 0x8B4B | 0x9125: int(60);
			case 0x9122: int(64);
			case 0x8872 | 0x8B4C: int(16);
			case 0x8B4D: int(32);
			case 0x8A2B | 0x8A2D: int(12);
			case 0x8A2E | 0x8A2F: int(24);
			case 0x8A30: int(65536);
			case 0x8A34: int(256);
			case 0x8A31 | 0x8A33: int(4096 + 12 * 16384);
			case 0x8D57: int(c.driver.maxSamples);
			case 0x8824 | 0x8CDF: int(8);
			case 0x84FF: int(16);
			case 0x84FD: int(2);
			case 0x80E8 | 0x80E9: int(1 << 24);
			case 0x8D6B: 4294967294.0;
			case 0x8904: int(-8);
			case 0x8905: int(7);
			case 0x9111 | 0x9247: int(0);
			case 0x8E23 | 0x8E24: false;
			case 0x8C8A: int(64);
			case 0x8C8B | 0x8C80: int(4);
			case 0x0D3A: ints([size, size]);
			case 0x846D: floats([1, 511]);
			case 0x846E: floats([1, 1]);
			case 0x0BA2: ints(s.viewport);
			case 0x0C10: ints(s.scissor);
			case 0x0C22: floats(c.clearColor);
			case 0x8005: floats(s.blendColor);
			case 0x0B70: floats([s.near, s.far]);
			case 0x0C23: array([for (i in 0...4) s.colorMask & (1 << i) != 0]);
			case 0x0B72: s.depthMask;
			case 0x0B73: c.clearDepth;
			case 0x0B91: int(c.clearStencil);
			case 0x0B74: int(s.depthFunc);
			case 0x0B45: int(s.cullMode);
			case 0x0B46: int(s.frontFace);
			case 0x0B21: c.lineWidth;
			case 0x8038: s.offsetFactor;
			case 0x2A00: s.offsetUnits;
			case 0x80C9: int(s.srcRgb);
			case 0x80C8: int(s.dstRgb);
			case 0x80CB: int(s.srcAlpha);
			case 0x80CA: int(s.dstAlpha);
			case 0x8009: int(s.eqRgb);
			case 0x883D: int(s.eqAlpha);
			case 0x0B92: int(s.front.func);
			case 0x0B97: int(s.front.ref);
			case 0x0B93: toUint32(int(s.front.mask));
			case 0x0B98: toUint32(int(s.front.write));
			case 0x0B94: int(s.front.fail);
			case 0x0B95: int(s.front.depthFail);
			case 0x0B96: int(s.front.pass);
			case 0x8800: int(s.back.func);
			case 0x8CA3: int(s.back.ref);
			case 0x8CA4: toUint32(int(s.back.mask));
			case 0x8CA5: toUint32(int(s.back.write));
			case 0x8801: int(s.back.fail);
			case 0x8802: int(s.back.depthFail);
			case 0x8803: int(s.back.pass);
			case 0x0BE2 | 0x0B71 | 0x0B44 | 0x0C11 | 0x0B90 | 0x8037 | 0x809E | 0x80A0 | 0x8C89: c.caps.get(name) ?? false;
			case 0x0BD0: c.caps.get(name) ?? true;
			case 0x0D52 | 0x0D53 | 0x0D54: int(off ? 0 : 8);
			case 0x0D55: int(off || (to == null ? !c.alpha : drawn.noAlpha) ? 0 : 8);
			case 0x0D56: int((to == null ? c.hasDepth : to.depthOf() != null) ? 24 : 0);
			case 0x0D57: int((to == null ? c.hasStencil : to.stencilOf() != null) ? 8 : 0);
			case 0x0D50: int(4);
			case 0x80A8: int(c.antialias ? 1 : 0);
			case 0x80A9: int(c.antialias ? c.driver.maxSamples : 0);
			case 0x80AA: c.coverage;
			case 0x80AB: c.coverageInverted;
			case 0x84E0: int(0x84C0 + c.unit);
			case 0x0CF5 | 0x0D05: int(c.stored.get(name) ?? 4);
			case 0x9240 | 0x9241: c.stored.get(name) == 1;
			case 0x9243: int(c.stored.get(name) ?? 0x9244);
			case 0x0CF2 | 0x0CF3 | 0x0CF4 | 0x806D | 0x806E | 0x0D02 | 0x0D03 | 0x0D04: int(c.stored.get(name) ?? 0);
			case 0x8192 | 0x8B8B: int(c.stored.get(name) ?? 0x1100);
			case 0x86A3: ints([], TypedArrays.UINT32);
			case 0x8B8D: wrapped(c.program);
			case 0x8894: wrapped(c.buffers.get(0x8892));
			case 0x8895: wrapped(c.array.elements);
			case 0x8A28: wrapped(c.buffers.get(0x8A11));
			case 0x8F36 | 0x8F37: wrapped(c.buffers.get(name));
			case 0x88ED: wrapped(c.buffers.get(0x88EB));
			case 0x88EF: wrapped(c.buffers.get(0x88EC));
			case 0x85B5: c.array == c.defaultArray ? null : c.array.object;
			case 0x8CA6: wrapped(c.drawTo);
			case 0x8CAA: wrapped(c.readFrom);
			case 0x8CA7: wrapped(c.renderbuffer);
			case 0x8919: wrapped(c.samplers[c.unit]);
			case 0x8069: bound(0x0DE1);
			case 0x8514: bound(0x8513);
			case 0x806A if (two): bound(0x806F);
			case 0x8C1D if (two): bound(0x8C1A);
			case 0x8E25: null;
			case 0x8C8F: wrapped(c.buffers.get(0x8C8E));
			case 0x0C02: int(c.readFrom == null ? (c.defaultRead ? 0x0405 : 0) : c.readFrom.read < 0 ? 0 : 0x8CE0 + c.readFrom.read);
			case 0x8B9A | 0x8B9B if (c.readFrom != null && c.readFrom.status() != 0x8CD5): c.fail(INVALID_OPERATION); null;
			case 0x8B9A | 0x8B9B:
				var f = c.readFrom == null ? null : c.readFrom.colors[c.readFrom.read < 0 ? 0 : c.readFrom.read]?.image.format;
				if (f != null && f.integer) return int(name == 0x8B9B ? 0x8D99 : f.signed ? 0x1404 : 0x1405);
				if (f != null && f.type == 0x8368) return int(name == 0x8B9B ? 0x1908 : 0x8368);
				var t = f?.type == 0x8C3B ? 0x1406 : f?.type, float = t == 0x140B || t == 0x1406;
				int(name == 0x8B9B ? 0x1908 : !float ? 0x1401 : t == 0x140B && c.version == 1 ? 0x8D61 : t);
			case _ if (name >= 0x8825 && name < 0x882D):
				var i = name - 0x8825;
				c.drawTo == null ? int(i == 0 && @:privateAccess c.defaultDraw ? 0x0405 : 0) : int(i < c.drawTo.draws.length && c.drawTo.draws[i] >= 0 ? 0x8CE0 + i : 0);
			case _: c.fail(INVALID_ENUM); null;
		}
		return r;
	}

	static function extension(c:WebGlContext, name:String):Null<JsObject> {
		var own = c.version == 1 ? FEATURES1 : FEATURES2, found = Lambda.find(own.concat(FEATURES), n -> n.toLowerCase() == name.toLowerCase());
		if (found == null) return null;
		var o = c.extensions.get(found);
		if (o != null) return o;
		o = new JsObject(Builtins.ObjectProto);
		c.extensions.set(found, o);
		function constant(name:String, v:Int)
			o.setOwn(name, (v : Float), Attr.READONLY | Attr.LOCKED);
		function def(name:String, n:Int, f:GlOp)
			o.setOwn(name, Builtins.native(name, n, (_, a, _) -> {
				while (a.length < n) a.push(undef());
				return c.lost ? lost(c, name, f, a) : f(c, a);
			}), 0);
		switch found {
			case "OES_standard_derivatives": constant("FRAGMENT_SHADER_DERIVATIVE_HINT_OES", 0x8B8B);
			case "OES_texture_float": extension(c, "WEBGL_color_buffer_float");
			case "OES_texture_half_float":
				extension(c, "EXT_color_buffer_half_float");
				constant("HALF_FLOAT_OES", 0x8D61);
			case "EXT_blend_minmax":
				constant("MIN_EXT", 0x8007);
				constant("MAX_EXT", 0x8008);
			case "WEBGL_depth_texture": constant("UNSIGNED_INT_24_8_WEBGL", 0x84FA);
			case "EXT_color_buffer_half_float":
				constant("RGBA16F_EXT", 0x881A);
				constant("RGB16F_EXT", 0x881B);
				constant("FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE_EXT", 0x8211);
				constant("UNSIGNED_NORMALIZED_EXT", 0x8C17);
			case "WEBGL_color_buffer_float":
				constant("RGBA32F_EXT", 0x8814);
				constant("FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE_EXT", 0x8211);
				constant("UNSIGNED_NORMALIZED_EXT", 0x8C17);
			case "EXT_texture_filter_anisotropic":
				constant("TEXTURE_MAX_ANISOTROPY_EXT", 0x84FE);
				constant("MAX_TEXTURE_MAX_ANISOTROPY_EXT", 0x84FF);
			case "WEBGL_debug_renderer_info":
				constant("UNMASKED_VENDOR_WEBGL", 0x9245);
				constant("UNMASKED_RENDERER_WEBGL", 0x9246);
			case "WEBGL_multi_draw":
				if (c.version == 1) extension(c, "ANGLE_instanced_arrays");
				// each list with where in it the draws' numbers start
				function numbers(a:Array<Dynamic>, k:Int, count:Dynamic):Array<Int> {
					var v = sequence(a[k]), from = ulong(a[k + 1]), n = long(count);
					if (n < 0 || from + n > v.length) {
						c.fail(n < 0 ? INVALID_VALUE : INVALID_OPERATION);
						return [];
					}
					return [for (i in 0...n) long(v[from + i])];
				}
				for (each in [false, true]) {
					def(each ? "multiDrawArraysInstancedWEBGL" : "multiDrawArraysWEBGL", each ? 8 : 6, (c, a) -> {
						var n:Dynamic = a[each ? 7 : 5], first = numbers(a, 1, n), count = numbers(a, 3, n), times = each ? numbers(a, 5, n) : null;
						if (first.length == count.length) for (i in 0...count.length) c.drawArrays(ulong(a[0]), first[i], count[i], each ? times[i] ?? 0 : 1, i);
						return undef();
					});
					def(each ? "multiDrawElementsInstancedWEBGL" : "multiDrawElementsWEBGL", each ? 9 : 7, (c, a) -> {
						var n:Dynamic = a[each ? 8 : 6], count = numbers(a, 1, n), offset = numbers(a, 4, n), times = each ? numbers(a, 6, n) : null;
						if (offset.length == count.length) for (i in 0...count.length) c.drawElements(ulong(a[0]), count[i], ulong(a[3]), offset[i], each ? times[i] ?? 0 : 1, i);
						return undef();
					});
				}
			case "WEBGL_draw_buffers":
				for (i in 0...16) {
					constant('COLOR_ATTACHMENT${i}_WEBGL', 0x8CE0 + i);
					constant('DRAW_BUFFER${i}_WEBGL', 0x8825 + i);
				}
				constant("MAX_COLOR_ATTACHMENTS_WEBGL", 0x8CDF);
				constant("MAX_DRAW_BUFFERS_WEBGL", 0x8824);
				def("drawBuffersWEBGL", 1, (c, a) -> {
					c.drawBuffers([for (v in sequence(a[0])) ulong(v)]);
					return undef();
				});
			case "OES_vertex_array_object":
				constant("VERTEX_ARRAY_BINDING_OES", 0x85B5);
				vertexArrays(def, "OES", "WebGLVertexArrayObjectOES");
			case "ANGLE_instanced_arrays":
				constant("VERTEX_ATTRIB_ARRAY_DIVISOR_ANGLE", 0x88FE);
				instances(def, "ANGLE");
			case "WEBGL_lose_context":
				for (lost in [true, false]) def(lost ? "loseContext" : "restoreContext", 0, (c, _) -> {
					if (lost ? c.lost : !c.lost || !c.restorable) c.fail(INVALID_OPERATION);
					else if (lost) c.lose() else c.restore();
					return undef();
				});
			case _:
		}
		return o;
	}

	// ---- contexts

	public static function getCanvasContext(el:HTMLCanvasElement, version:Int, attrs:Dynamic):Null<JsDom> {
		if (el.pixelCanvas() != null || WebGpu.drawsOn(el)) return null;
		var c = contextOf(el) ?? make(el, null, version, attrs);
		@:privateAccess el.surface = c ?? el.surface;
		return c != null && c.version == version ? c.object : null;
	}

	public static function getOffscreenContext(t:Canvases.OffscreenCanvasTarget, version:Int, attrs:Dynamic):Null<JsDom> {
		var c = Std.downcast(t.surface, WebGlContext) ?? make(null, t, version, attrs);
		t.surface = c;
		return c != null && c.version == version ? c.object : null;
	}

	static function make(el:Null<HTMLCanvasElement>, offscreen:Null<Canvases.OffscreenCanvasTarget>, version:Int, attrs:Dynamic):Null<WebGlContext> {
		#if (helder.soft || target.name != "hxmc" || hxmc.target == "wasm32-wasi" || (helder.os == "linux" && hxmc.libc != "glibc"))
		return null;
		#else
		setup();
		var d = helder.engine.ui.box.UiPainter.lastDevice, shared = d != null && d.surface.kind == Headless && !@:privateAccess d.disposed && d.backend != Soft;
		if (!shared) d = try Device.create(Surface.headless(1, 1)) catch (_:Dynamic) null;
		var driver = d == null ? null : driverOf(d);
		if (driver == null) {
			if (d != null && !shared) d.dispose();
			return null;
		}
		helder.engine.ui.box.CanvasGpu.enable();
		var c = new WebGlContext(el, offscreen, d, shared, driver, version, attrs);
		contexts.push(c);
		// (as browsers do: the one longest unused is lost)
		if (contexts.length > 16) {
			var old = contexts[0];
			for (o in contexts) if (o != c && o.used < old.used) old = o;
			contexts.remove(old);
			if (!old.lost) old.lose();
			old.destroy();
		}
		return c;
		#end
	}

	#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
	static function driverOf(d:Device):Null<GlDriver>
		#if (helder.os == "macos" || helder.os == "ios")
		return new helder.js.dom.gl.MetalGl(d);
		#elseif (helder.os == "linux" || helder.os == "android")
		return try new helder.js.dom.gl.EsGl(d) catch (_:haxe.Exception) null;
		#elseif (helder.os == "windows")
		return try new helder.js.dom.gl.D3dGl(d) catch (_:haxe.Exception) null;
		#else
		return null;
		#end
	#end

	static function contextOf(el:HTMLCanvasElement):Null<WebGlContext>
		return Std.downcast(@:privateAccess el.surface, WebGlContext);

	public static function drawsOn(el:HTMLCanvasElement):Bool
		return contextOf(el) != null;

	// a page left
	public static function release() {
		for (c in contexts) c.destroy();
		contexts.resize(0);
	}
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
	public final min:Int;
	public final max:Int;
	public final bits:Int;

	public function new(min:Int, max:Int, bits:Int) {
		this.min = min;
		this.max = max;
		this.bits = bits;
	}
}
