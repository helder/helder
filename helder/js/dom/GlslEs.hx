package helder.js.dom;

import helder.gfx.ShaderBinding;
import helder.gfx.ShaderCode;
import helder.gfx.Stage;

@:structInit
class GlslAttribInfo {
	public final name:String;
	public final type:String;
	public final glType:Int;
	public final size:Int;
	public var location:Int;
}

// a uniform as a program reports it: a leaf (no struct), at its std140
// place in its block (block -1: the default one, a buffer of our own)
@:structInit
class GlslUniformInfo {
	public final name:String;
	public final type:String;
	public final glType:Int;
	public final size:Int;
	public final isArray:Bool;
	public final offset:Int;
	public final stride:Int;
	public final isSampler:Bool;
	public final slot:Int; // a sampler's first place in GlProgram.samplerUnits
	public final block:Int;
}

@:structInit
class GlslBlockInfo {
	public final name:String;
	public final size:Int;
	public final index:Int;
	// its buffer in each stage (-1: not read there)
	public var vertexSlot:Int;
	public var fragmentSlot:Int;
}

// a sampler as a stage binds it: units from samplerUnits[slot]
@:structInit
class GlslTextureSlot {
	public final name:String;
	public final type:String;
	public final size:Int;
	public final slot:Int;
	public final index:Int; // the stage's texture index
}

@:structInit
class GlslParsed {
	public final stage:Stage;
	public final es3:Bool;
	public final structs:Array<GStruct>;
	public final blocks:Array<GBlock>;
	public final vars:Array<GVar>;
	public final funcs:Array<GFunc>;
	public final used:Map<String, Bool>;
	public final text:String; // preprocessed
	public final extensions:Array<String>;
	// gl_MaxDrawBuffers
	public final buffers:Int;
	public final ok:Bool;
	public final infoLog:String;
}

// what the two stages share, laid out (GlslEs.link), for GlslEmit
@:structInit
class GlslLayout {
	public final attribs:Array<GlslAttribInfo>;
	public final varyings:Array<VaryingSlot>;
	// the default block's variables and every named block's members: where they are
	public final places:Map<String, GPlace>;
	public final uboSize:Int;
	public final blocks:Array<GlslBlockInfo>;
	public final vertexTextures:Array<GlslTextureSlot>;
	public final fragmentTextures:Array<GlslTextureSlot>;
}

@:structInit
class GPlace {
	public final block:Int;
	public final offset:Int;
	public final type:String;
	public final arraySize:Int;
}

@:structInit
class GlslLinkResult {
	public final ok:Bool;
	public final infoLog:String;
	public final layout:Null<GlslLayout>;
	public final uniforms:Array<GlslUniformInfo>;
	public final samplers:Array<GlslUniformInfo>;
	public final outputs:Map<String, Int>;
}

@:structInit
class GField {
	public final name:String;
	public final type:String;
	public final arraySize:Int;
	public final precision:String;
}

@:structInit
class GStruct {
	public final name:String;
	public final fields:Array<GField>;
	// the source's name for it
	public final label:String;
}

@:structInit
class GBlock {
	public final name:String;
	public final instance:Null<String>;
	public final arraySize:Int;
	public final fields:Array<GField>;
}

@:structInit
class GVar {
	// "attribute", "varying", "uniform", "out" (a fragment's), "const", ""
	public final qual:String;
	public final type:String;
	public final name:String;
	public final arraySize:Int; // 0 = non-array
	public final init:Null<GExpr>;
	public final interp:String; // "flat", "centroid", ""
	public final location:Int;
	public final precision:String;
	public final invariant:Bool;
}

@:structInit
class GParam {
	public final qual:String; // "out", "inout", ""
	public final type:String;
	public final name:String;
	public final arraySize:Int;
	public final isConst:Bool;
	public final named:Bool;
}

@:structInit
class GFunc {
	public final retType:String;
	public final name:String;
	public final params:Array<GParam>;
	public final body:Null<Array<GStmt>>;
}

@:structInit
class GDeclItem {
	public final name:String;
	public final arraySize:Int;
	public final init:Null<GExpr>;
}

enum GStmt {
	SBlock(stmts:Array<GStmt>);
	SVarDecl(isConst:Bool, type:String, items:Array<GDeclItem>);
	SExpr(e:GExpr);
	SReturn(e:Null<GExpr>);
	SIf(cond:GExpr, tb:GStmt, eb:Null<GStmt>);
	SFor(init:Null<GStmt>, cond:Null<GExpr>, update:Null<GExpr>, body:GStmt);
	SWhile(cond:GExpr, body:GStmt);
	SDoWhile(body:GStmt, cond:GExpr);
	SSwitch(e:GExpr, body:Array<GStmt>);
	// (a switch's label; null: default)
	SCase(e:Null<GExpr>);
	SBreak;
	SContinue;
	SDiscard;
}

enum GExpr {
	EInt(v:String);
	EUint(v:String);
	EFloat(v:String);
	EBool(v:Bool);
	EIdent(name:String);
	ECall(callee:String, args:Array<GExpr>);
	EMember(obj:GExpr, field:String);
	EIndex(obj:GExpr, idx:GExpr);
	EUnary(op:String, e:GExpr, post:Bool);
	EBinary(op:String, a:GExpr, b:GExpr);
	ETernary(cond:GExpr, a:GExpr, b:GExpr);
	EParen(e:GExpr);
	// type[](args)
	EArray(type:String, args:Array<GExpr>);
	ELength(e:GExpr);
}

@:structInit
class VaryingSlot {
	public final name:String;
	public final type:String;
	public final arraySize:Int;
	public final loc:Int;
	public final interp:String;
}

// GLSL ES 1.00 and 3.00: the preprocessor, the parser and a program's
// layout (its attributes, uniforms, blocks and varyings). GLES takes the
// source as it is; GlslEmit writes it as MSL and HLSL.
class GlslEs {
	// GL type constants for getActiveAttrib / getActiveUniform
	public static inline var GL_FLOAT = 0x1406;
	public static inline var GL_INT = 0x1404;
	public static inline var GL_FLOAT_VEC2 = 0x8B50;
	public static inline var GL_FLOAT_VEC3 = 0x8B51;
	public static inline var GL_FLOAT_VEC4 = 0x8B52;
	public static inline var GL_INT_VEC2 = 0x8B53;
	public static inline var GL_INT_VEC3 = 0x8B54;
	public static inline var GL_INT_VEC4 = 0x8B55;
	public static inline var GL_BOOL = 0x8B56;
	public static inline var GL_BOOL_VEC2 = 0x8B57;
	public static inline var GL_BOOL_VEC3 = 0x8B58;
	public static inline var GL_BOOL_VEC4 = 0x8B59;
	public static inline var GL_FLOAT_MAT2 = 0x8B5A;
	public static inline var GL_FLOAT_MAT3 = 0x8B5B;
	public static inline var GL_FLOAT_MAT4 = 0x8B5C;
	public static inline var GL_SAMPLER_2D = 0x8B5E;
	public static inline var GL_SAMPLER_CUBE = 0x8B60;

	// (extensions: those a source may turn on)
	public static function parse(source:String, stage:Stage, extensions:Array<String>):GlslParsed {
		var es3 = GlslPre.isEs3(source);
		try {
			var pre = new GlslPre(source, extensions), parser = new GlslParser(GlslPre.lex(pre.text, es3), es3, stage, pre.enabled, pre.invariantAll);
			parser.parseUnit();
			return {
				stage: stage, es3: es3, structs: parser.structs, blocks: parser.blocks, vars: parser.vars, funcs: parser.funcs, used: parser.used, text: pre.text,
				extensions: [for (e in pre.enabled.keys()) e], buffers: es3 || extensions.contains("GL_EXT_draw_buffers") ? 8 : 1, ok: true, infoLog: ""
			};
		} catch (e:haxe.Exception)
			return {
				stage: stage, es3: es3, structs: [], blocks: [], vars: [], funcs: [], used: new Map(), text: "", extensions: [], buffers: 1, ok: false,
				infoLog: "ERROR: " + e.message + "\n"
			};
	}

	public static function link(vs:GlslParsed, fs:GlslParsed, boundAttribs:Map<String, Int>):GlslLinkResult {
		function failed(log:String):GlslLinkResult
			return {ok: false, infoLog: log, layout: null, uniforms: [], samplers: [], outputs: new Map()};
		if (!vs.ok || !fs.ok) return failed(vs.infoLog + fs.infoLog);
		if (vs.es3 != fs.es3) return failed("ERROR: the shaders are of two versions");
		try
			return linked(vs, fs, boundAttribs)
		catch (e:haxe.Exception)
			return failed("ERROR: " + e.message);
	}

	static function linked(vs:GlslParsed, fs:GlslParsed, boundAttribs:Map<String, Int>):GlslLinkResult {
		// the attributes read, and their locations: layout's, bindAttribLocation's, then the free ones
		var usedLocs = new Map<Int, Bool>();
		var attribs:Array<GlslAttribInfo> = [];
		for (v in vs.vars) {
			if (v.qual != "attribute" || !vs.used.exists(v.name)) continue;
			var loc = v.location >= 0 ? v.location : boundAttribs.exists(v.name) ? boundAttribs.get(v.name) : -1;
			if (loc >= 0) for (s in 0...slotsOf(v.type)) usedLocs.set(loc + s, true);
			attribs.push({name: v.name, type: v.type, glType: glTypeOf(v.type), size: 1, location: loc});
		}
		for (a in attribs) {
			if (a.location >= 0) continue;
			var slots = slotsOf(a.type), loc = 0;
			while (Lambda.exists([for (s in 0...slots) loc + s], l -> usedLocs.exists(l))) loc++;
			a.location = loc;
			for (s in 0...slots) usedLocs.set(loc + s, true);
		}
		for (a in attribs) if (a.location + slotsOf(a.type) > 16) throw "too many attributes";

		// the varyings the fragment shader reads
		var varyings:Array<VaryingSlot> = [], next = 0;
		for (v in fs.vars) {
			if (v.qual != "varying" || !fs.used.exists(v.name)) continue;
			var from = Lambda.find(vs.vars, o -> o.qual == "varying" && o.name == v.name);
			if (from == null) throw 'the varying "${v.name}" is not declared in the vertex shader';
			if (from.arraySize != v.arraySize || !same(vs, from.type, fs, v.type, false)) throw 'the varying "${v.name}" has two types';
			if (!vs.es3 && from.invariant != v.invariant) throw 'the varying "${v.name}" is invariant in one shader';
			varyings.push({name: v.name, type: v.type, arraySize: v.arraySize, loc: next, interp: v.interp});
			next += (v.arraySize > 0 ? v.arraySize : 1) * slotsOf(v.type);
		}
		for (v in fs.vars) if (v.qual == "varying") {
			var from = Lambda.find(vs.vars, o -> o.qual == "varying" && o.name == v.name);
			if (from != null && (from.arraySize != v.arraySize || !same(vs, from.type, fs, v.type, false))) throw 'the varying "${v.name}" has two types';
		}
		if (!fs.es3) for (f => v in ["gl_FragCoord" => "gl_Position", "gl_PointCoord" => "gl_PointSize"])
			if (fs.used.exists("invariant " + f) && !vs.used.exists("invariant " + v)) throw '$f is invariant, $v is not';
		if (next > 30 || !packs([for (v in varyings) {type: v.type, size: v.arraySize}], 15)) throw "too many varyings";

		var uniforms:Array<GlslUniformInfo> = [], samplers:Array<GlslUniformInfo> = [];
		var places = new Map<String, GPlace>();
		var units = 0;

		function sampler(name:String, type:String, arraySize:Int) {
			var u:GlslUniformInfo = {
				name: name, type: type, glType: glTypeOf(type), size: arraySize > 0 ? arraySize : 1, isArray: arraySize > 0,
				offset: -1, stride: 0, isSampler: true, slot: units, block: -1
			};
			units += u.size;
			samplers.push(u);
			uniforms.push(u);
		}

		// a variable's leaves, at its place in a block
		function leaves(name:String, type:String, arraySize:Int, offset:Int, block:Int, structs:Map<String, GStruct>) {
			var st = structs.get(type);
			if (st == null && isSampler(type)) return sampler(name, type, arraySize);
			if (st == null) {
				uniforms.push({
					name: name, type: type, glType: glTypeOf(type), size: arraySize > 0 ? arraySize : 1, isArray: arraySize > 0,
					offset: offset, stride: 16 * slotsOf(type), isSampler: false, slot: -1, block: block
				});
				return;
			}
			var one = sizeOf(type, 0, structs);
			for (i in 0...(arraySize > 0 ? arraySize : 1)) {
				var at = offset + i * one;
				for (f in st.fields) {
					at = aligned(at, alignOf(f.type, f.arraySize, structs));
					leaves(name + (arraySize > 0 ? '[$i].' : ".") + f.name, f.type, f.arraySize, at, block, structs);
					at += sizeOf(f.type, f.arraySize, structs);
				}
			}
		}

		for (v in vs.vars) if (v.qual == "uniform") for (o in fs.vars) if (o.qual == "uniform" && o.name == v.name) {
			if (v.arraySize != o.arraySize || !same(vs, v.type, fs, o.type, true)) throw 'the uniform "${v.name}" has two types';
			if (v.precision != o.precision) throw 'the uniform "${v.name}" has two precisions';
		}

		var end = 0;
		for (unit in [vs, fs]) for (v in unit.vars) {
			if (v.qual != "uniform" || !unit.used.exists(v.name) || places.exists(v.name) || Lambda.exists(samplers, s -> s.name == v.name)) continue;
			if (isSampler(v.type)) {
				sampler(v.name, v.type, v.arraySize);
				continue;
			}
			var structs = structsOf(unit);
			end = aligned(end, alignOf(v.type, v.arraySize, structs));
			places.set(v.name, {block: -1, offset: end, type: v.type, arraySize: v.arraySize});
			leaves(v.name, v.type, v.arraySize, end, -1, structs);
			end += sizeOf(v.type, v.arraySize, structs);
		}

		for (unit in [vs, fs]) {
			var read = [for (u in uniforms) if (!u.isSampler && u.block < 0 && unit.used.exists(rootOf(u.name))) {type: u.type, size: u.isArray ? u.size : 0}];
			if (!packs(read, 1024)) throw "too many uniforms";
		}

		// the named blocks: std140, a member's place under "block.member"
		var blocks:Array<GlslBlockInfo> = [];
		for (unit in [vs, fs]) {
			var slot = 0, structs = structsOf(unit);
			for (b in unit.blocks) {
				var info = Lambda.find(blocks, k -> k.name == b.name);
				if (info == null) {
					var at = 0;
					for (f in b.fields) {
						at = aligned(at, alignOf(f.type, f.arraySize, structs));
						places.set(b.name + "." + f.name, {block: blocks.length, offset: at, type: f.type, arraySize: f.arraySize});
						leaves(b.instance == null ? f.name : b.name + "." + f.name, f.type, f.arraySize, at, blocks.length, structs);
						at += sizeOf(f.type, f.arraySize, structs);
					}
					info = {name: b.name, size: aligned(at, 16), index: blocks.length, vertexSlot: -1, fragmentSlot: -1};
					blocks.push(info);
				}
				// (0 the default block's)
				if (unit == vs) info.vertexSlot = ++slot else info.fragmentSlot = ++slot;
				if (slot > 12) throw "too many uniform blocks";
			}
		}

		function textures(unit:GlslParsed):Array<GlslTextureSlot> {
			var index = 0;
			return [for (s in samplers) if (unit.used.exists(rootOf(s.name)) && Lambda.exists(unit.vars, v -> v.qual == "uniform" && v.name == rootOf(s.name))) {
				var t:GlslTextureSlot = {name: s.name, type: s.type, size: s.isArray ? s.size : 0, slot: s.slot, index: index};
				index += s.size;
				if (index > 16) throw "too many texture units";
				t;
			}];
		}

		var outputs = new Map<String, Int>();
		var outs = [for (v in fs.vars) if (v.qual == "out") v];
		for (v in outs) {
			if (outs.length > 1 && v.location < 0) throw "each of several outputs needs a location";
			outputs.set(v.name, v.location < 0 ? 0 : v.location);
		}
		return {
			ok: true,
			infoLog: "",
			layout: {
				attribs: attribs,
				varyings: varyings,
				places: places,
				uboSize: aligned(end, 16),
				blocks: blocks,
				vertexTextures: textures(vs),
				fragmentTextures: textures(fs)
			},
			uniforms: uniforms,
			samplers: samplers,
			outputs: outputs
		};
	}

	static function rootOf(name:String):String {
		var n = 0;
		while (n < name.length && name.charAt(n) != "." && name.charAt(n) != "[") n++;
		return name.substr(0, n);
	}

	static function structsOf(unit:GlslParsed):Map<String, GStruct>
		return [for (s in unit.structs) s.name => s];

	// whether two shaders' types are one: structs by their names and members
	static function same(a:GlslParsed, s:String, b:GlslParsed, t:String, precision:Bool):Bool {
		var x = Lambda.find(a.structs, k -> k.name == s), y = Lambda.find(b.structs, k -> k.name == t);
		if (x == null || y == null) return x == y && s == t;
		if (x.label != y.label || x.fields.length != y.fields.length) return false;
		for (i in 0...x.fields.length) {
			var f = x.fields[i], g = y.fields[i];
			if (f.name != g.name || f.arraySize != g.arraySize || precision && f.precision != g.precision || !same(a, f.type, b, g.type, precision)) return false;
		}
		return true;
	}

	// GLSL ES 1.00's appendix A.7: whether variables fit in so many vec4s
	static function packs(vars:Array<{type:String, size:Int}>, rows:Int):Bool {
		var sized = [for (v in vars) {
			var wide = v.type == "mat2" ? 4 : rowsOf(v.type);
			{wide: wide, high: slotsOf(v.type) * (v.size > 0 ? v.size : 1)};
		}];
		sized.sort((a, b) -> a.wide != b.wide ? b.wide - a.wide : b.high - a.high);
		// (the columns' free rows: those before the last two's end, and after their tops)
		var top = [0, 0, 0, 0], end = rows;
		for (v in sized) switch v.wide {
			case 4: for (c in 0...4) top[c] += v.high;
			case 3: for (c in 0...3) top[c] += v.high;
			case 2:
				if (top[0] + v.high <= rows) for (c in 0...2) top[c] += v.high;
				else end -= v.high;
			case _:
				var best = -1, room = 0;
				for (c in 0...4) {
					var r = (c < 2 ? rows : end) - top[c];
					if (r >= v.high && (best < 0 || r < room)) {
						best = c;
						room = r;
					}
				}
				if (best < 0) return false;
				top[best] += v.high;
		}
		return top[0] <= rows && top[1] <= rows && top[2] <= end && top[3] <= end;
	}

	// ---- types

	public static function isSampler(t:String):Bool
		return scalarOf(t) == "" && glTypeOf(t) != GL_FLOAT;

	// a type's scalar: float, int, uint, bool ("": a struct or a sampler)
	public static function scalarOf(t:String):String
		return switch t {
			case "float" | "vec2" | "vec3" | "vec4": "float";
			case "int" | "ivec2" | "ivec3" | "ivec4": "int";
			case "uint" | "uvec2" | "uvec3" | "uvec4": "uint";
			case "bool" | "bvec2" | "bvec3" | "bvec4": "bool";
			case _: isMatrix(t) ? "float" : "";
		}

	public static function isMatrix(t:String):Bool
		return StringTools.startsWith(t, "mat") && t.length > 3 && (t.length == 4 || t.length == 6 && t.charAt(4) == "x") && colsDigit(t) > 0;

	static function colsDigit(t:String):Int {
		var c = StringTools.fastCodeAt(t, 3) - "0".code;
		return c >= 2 && c <= 4 ? c : 0;
	}

	// a vector's components, a matrix's rows
	public static function rowsOf(t:String):Int {
		var c = StringTools.fastCodeAt(t, t.length - 1) - "0".code;
		return scalarOf(t) != "" && c >= 2 && c <= 4 ? c : 1;
	}

	// the vec4s it takes: a matrix's columns
	public static function slotsOf(t:String):Int
		return isMatrix(t) ? colsDigit(t) : 1;

	static inline function aligned(n:Int, a:Int):Int
		return (n + a - 1) & ~(a - 1);

	// std140
	public static function alignOf(t:String, arraySize:Int, structs:Map<String, GStruct>):Int {
		if (arraySize > 0 || isMatrix(t) || structs.exists(t)) return 16;
		return switch rowsOf(t) {
			case 1: 4;
			case 2: 8;
			case _: 16;
		}
	}

	public static function sizeOf(t:String, arraySize:Int, structs:Map<String, GStruct>):Int {
		var st = structs.get(t);
		if (st != null) {
			var at = 0;
			for (f in st.fields) at = aligned(at, alignOf(f.type, f.arraySize, structs)) + sizeOf(f.type, f.arraySize, structs);
			return aligned(at, 16) * (arraySize > 0 ? arraySize : 1);
		}
		if (isSampler(t)) return 0;
		if (scalarOf(t) == "") throw 'unknown type "$t"';
		if (arraySize > 0) return 16 * slotsOf(t) * arraySize;
		return isMatrix(t) ? 16 * slotsOf(t) : 4 * rowsOf(t);
	}

	public static function glTypeOf(type:String):Int
		return switch type {
			case "int": GL_INT;
			case "uint": 0x1405;
			case "bool": GL_BOOL;
			case "vec2": GL_FLOAT_VEC2;
			case "vec3": GL_FLOAT_VEC3;
			case "vec4": GL_FLOAT_VEC4;
			case "ivec2": GL_INT_VEC2;
			case "ivec3": GL_INT_VEC3;
			case "ivec4": GL_INT_VEC4;
			case "uvec2": 0x8DC6;
			case "uvec3": 0x8DC7;
			case "uvec4": 0x8DC8;
			case "bvec2": GL_BOOL_VEC2;
			case "bvec3": GL_BOOL_VEC3;
			case "bvec4": GL_BOOL_VEC4;
			case "mat2": GL_FLOAT_MAT2;
			case "mat3": GL_FLOAT_MAT3;
			case "mat4": GL_FLOAT_MAT4;
			case "mat2x3": 0x8B65;
			case "mat2x4": 0x8B66;
			case "mat3x2": 0x8B67;
			case "mat3x4": 0x8B68;
			case "mat4x2": 0x8B69;
			case "mat4x3": 0x8B6A;
			case "sampler2D": GL_SAMPLER_2D;
			case "sampler3D": 0x8B5F;
			case "samplerCube": GL_SAMPLER_CUBE;
			case "sampler2DShadow": 0x8B62;
			case "sampler2DArray": 0x8DC1;
			case "sampler2DArrayShadow": 0x8DC4;
			case "samplerCubeShadow": 0x8DC5;
			case "isampler2D": 0x8DCA;
			case "isampler3D": 0x8DCB;
			case "isamplerCube": 0x8DCC;
			case "isampler2DArray": 0x8DCF;
			case "usampler2D": 0x8DD2;
			case "usampler3D": 0x8DD3;
			case "usamplerCube": 0x8DD4;
			case "usampler2DArray": 0x8DD7;
			case _: GL_FLOAT;
		};
}
