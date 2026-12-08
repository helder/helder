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
}

@:structInit
class GStruct {
	public final name:String;
	public final fields:Array<GField>;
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
}

@:structInit
class GParam {
	public final qual:String; // "in", "out", "inout", "const", ""
	public final type:String;
	public final name:String;
	public final arraySize:Int;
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

private enum GTokKind {
	TIdent;
	TInt;
	TUint;
	TFloat;
	TSym;
	TEof;
}

@:structInit
private class GTok {
	public final kind:GTokKind;
	public final text:String;
}

@:structInit
private class MacroDef {
	public final params:Null<Array<String>>; // null = object-like
	public final body:String;
}

@:structInit
private class CondFrame {
	public var parentActive:Bool;
	public var active:Bool;
	public var anyTaken:Bool;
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

	public static function parse(source:String, stage:Stage):GlslParsed {
		function failed(log:String):GlslParsed
			return {stage: stage, es3: false, structs: [], blocks: [], vars: [], funcs: [], used: new Map(), ok: false, infoLog: "ERROR: " + log};
		try {
			var parser = new GParser(lex(preprocess(source)), stage);
			parser.parseUnit();
			if (!Lambda.exists(parser.funcs, f -> f.name == "main" && f.body != null)) return failed("missing main() function");
			return {
				stage: stage,
				es3: isEs3(source),
				structs: parser.structs,
				blocks: parser.blocks,
				vars: parser.vars,
				funcs: parser.funcs,
				used: parser.used,
				ok: true,
				infoLog: ""
			};
		} catch (e:haxe.Exception) {
			return failed(e.message);
		}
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
			if (from.type != v.type || from.arraySize != v.arraySize) throw 'the varying "${v.name}" has two types';
			varyings.push({name: v.name, type: v.type, arraySize: v.arraySize, loc: next, interp: v.interp});
			next += (v.arraySize > 0 ? v.arraySize : 1) * slotsOf(v.type);
		}
		if (next > 30) throw "too many varyings";

		var structs = new Map<String, GStruct>();
		for (s in fs.structs.concat(vs.structs)) structs.set(s.name, s);

		var uniforms:Array<GlslUniformInfo> = [], samplers:Array<GlslUniformInfo> = [];
		var places = new Map<String, GPlace>();
		var units = 0;

		// a variable's leaves, at its place in a block
		function leaves(name:String, type:String, arraySize:Int, offset:Int, block:Int) {
			var st = structs.get(type);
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
					leaves(name + (arraySize > 0 ? '[$i].' : ".") + f.name, f.type, f.arraySize, at, block);
					at += sizeOf(f.type, f.arraySize, structs);
				}
			}
		}

		var end = 0;
		for (unit in [vs, fs]) for (v in unit.vars) {
			if (v.qual != "uniform" || !unit.used.exists(v.name)) continue;
			var seen = places.get(v.name);
			if (seen != null) {
				if (seen.type != v.type || seen.arraySize != v.arraySize) throw 'the uniform "${v.name}" has two types';
				continue;
			}
			if (isSampler(v.type)) {
				if (Lambda.exists(samplers, s -> s.name == v.name)) continue;
				var u:GlslUniformInfo = {
					name: v.name, type: v.type, glType: glTypeOf(v.type), size: v.arraySize > 0 ? v.arraySize : 1, isArray: v.arraySize > 0,
					offset: -1, stride: 0, isSampler: true, slot: units, block: -1
				};
				units += u.size;
				samplers.push(u);
				uniforms.push(u);
				continue;
			}
			end = aligned(end, alignOf(v.type, v.arraySize, structs));
			places.set(v.name, {block: -1, offset: end, type: v.type, arraySize: v.arraySize});
			leaves(v.name, v.type, v.arraySize, end, -1);
			end += sizeOf(v.type, v.arraySize, structs);
		}

		// the named blocks: std140, a member's place under "block.member"
		var blocks:Array<GlslBlockInfo> = [];
		for (unit in [vs, fs]) {
			var slot = 0;
			for (b in unit.blocks) {
				var info = Lambda.find(blocks, k -> k.name == b.name);
				if (info == null) {
					var at = 0;
					for (f in b.fields) {
						at = aligned(at, alignOf(f.type, f.arraySize, structs));
						places.set(b.name + "." + f.name, {block: blocks.length, offset: at, type: f.type, arraySize: f.arraySize});
						leaves(b.instance == null ? f.name : b.name + "." + f.name, f.type, f.arraySize, at, blocks.length);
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
			return [for (s in samplers) if (unit.used.exists(s.name) && Lambda.exists(unit.vars, v -> v.qual == "uniform" && v.name == s.name)) {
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
		if (isSampler(t)) throw "a sampler in a struct is not supported";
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

	// =========================================================================
	// Preprocessor
	// =========================================================================

	public static function preprocess(source:String):String {
		// 1. Normalize line endings and splice backslash-newline
		var cleaned = stripCommentsAndSplice(source);
		var lines = cleaned.split("\n");
		var macros = new Map<String, MacroDef>();
		var es3 = isEs3(source);
		macros.set("__VERSION__", {params: null, body: es3 ? "300" : "100"});
		macros.set("GL_ES", {params: null, body: "1"});
		macros.set("GL_FRAGMENT_PRECISION_HIGH", {params: null, body: "1"});
		if (!es3) for (e in ["GL_OES_standard_derivatives", "GL_EXT_shader_texture_lod", "GL_EXT_frag_depth", "GL_EXT_draw_buffers"])
			macros.set(e, {params: null, body: "1"});

		var stack:Array<CondFrame> = [];
		var out = new StringBuf();

		inline function isActive():Bool
			return stack.length == 0 || stack[stack.length - 1].active;

		var li = 0;
		while (li < lines.length) {
			var rawLine = lines[li++];
			var trimmed = StringTools.ltrim(rawLine);
			if (trimmed.length > 0 && StringTools.fastCodeAt(trimmed, 0) == "#".code) {
				var rest = StringTools.ltrim(trimmed.substr(1));
				var sp = 0;
				while (sp < rest.length && isIdentPart(StringTools.fastCodeAt(rest, sp))) sp++;
				var dir = rest.substr(0, sp);
				var arg = StringTools.trim(rest.substr(sp));
				switch dir {
					case "ifdef":
						var par = isActive();
						var cond = par && macros.exists(firstIdent(arg));
						stack.push({parentActive: par, active: cond, anyTaken: cond});
					case "ifndef":
						var par = isActive();
						var cond = par && !macros.exists(firstIdent(arg));
						stack.push({parentActive: par, active: cond, anyTaken: cond});
					case "if":
						var par = isActive();
						var cond = par && evalPpExpr(arg, macros) != 0;
						stack.push({parentActive: par, active: cond, anyTaken: cond});
					case "elif":
						if (stack.length > 0) {
							var top = stack[stack.length - 1];
							if (top.parentActive && !top.anyTaken) {
								var cond = evalPpExpr(arg, macros) != 0;
								top.active = cond;
								if (cond) top.anyTaken = true;
							} else {
								top.active = false;
							}
						}
					case "else":
						if (stack.length > 0) {
							var top = stack[stack.length - 1];
							top.active = top.parentActive && !top.anyTaken;
							if (top.active) top.anyTaken = true;
						}
					case "endif":
						if (stack.length > 0) stack.pop();
					case "define":
						if (isActive()) parseDefine(arg, macros);
					case "undef":
						if (isActive()) macros.remove(firstIdent(arg));
					case _:
						// #version, #extension, #pragma, #line — strip
				}
				out.add("\n");
				continue;
			}
			if (!isActive()) {
				out.add("\n");
				continue;
			}
			// (a call's arguments may go on over the next lines)
			var open = parens(rawLine), joined = 0;
			while (open > 0 && li < lines.length && !StringTools.startsWith(StringTools.ltrim(lines[li]), "#")) {
				open += parens(lines[li]);
				rawLine += " " + lines[li++];
				joined++;
			}
			out.add(expandMacros(rawLine, macros, 0));
			for (_ in 0...joined + 1) out.add("\n");
		}
		return out.toString();
	}

	public static function isEs3(source:String):Bool
		return ~/^\s*#\s*version\s+300\s+es/.match(source);

	static function parens(s:String):Int {
		var n = 0;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == "(".code) n++ else if (c == ")".code) n--;
		}
		return n;
	}

	static function stripCommentsAndSplice(src:String):String {
		var sb = new StringBuf();
		var i = 0, n = src.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(src, i);
			if (c == "\r".code) {
				i++;
				continue;
			}
			// Line continuation
			if (c == "\\".code && i + 1 < n) {
				var nxt = StringTools.fastCodeAt(src, i + 1);
				if (nxt == "\n".code) { i += 2; continue; }
				if (nxt == "\r".code && i + 2 < n && StringTools.fastCodeAt(src, i + 2) == "\n".code) { i += 3; continue; }
			}
			// Line comment
			if (c == "/".code && i + 1 < n && StringTools.fastCodeAt(src, i + 1) == "/".code) {
				i += 2;
				while (i < n && StringTools.fastCodeAt(src, i) != "\n".code) i++;
				continue;
			}
			// Block comment
			if (c == "/".code && i + 1 < n && StringTools.fastCodeAt(src, i + 1) == "*".code) {
				i += 2;
				sb.addChar(" ".code);
				while (i < n) {
					if (StringTools.fastCodeAt(src, i) == "*".code && i + 1 < n && StringTools.fastCodeAt(src, i + 1) == "/".code) {
						i += 2;
						break;
					}
					if (StringTools.fastCodeAt(src, i) == "\n".code) sb.addChar("\n".code);
					i++;
				}
				continue;
			}
			sb.addChar(c);
			i++;
		}
		return sb.toString();
	}

	static function firstIdent(s:String):String {
		var i = 0;
		while (i < s.length && isIdentPart(StringTools.fastCodeAt(s, i))) i++;
		return s.substr(0, i);
	}

	static function parseDefine(arg:String, macros:Map<String, MacroDef>) {
		var i = 0, n = arg.length;
		while (i < n && isIdentPart(StringTools.fastCodeAt(arg, i))) i++;
		if (i == 0) return;
		var name = arg.substr(0, i);
		if (i < n && StringTools.fastCodeAt(arg, i) == "(".code) {
			// Function-like macro
			i++;
			var params:Array<String> = [];
			while (i < n && StringTools.fastCodeAt(arg, i) != ")".code) {
				while (i < n && (StringTools.fastCodeAt(arg, i) == " ".code || StringTools.fastCodeAt(arg, i) == "\t".code || StringTools.fastCodeAt(arg, i) == ",".code)) i++;
				var s = i;
				while (i < n && isIdentPart(StringTools.fastCodeAt(arg, i))) i++;
				if (i > s) params.push(arg.substr(s, i - s));
				else if (i < n && StringTools.fastCodeAt(arg, i) != ")".code) i++;
			}
			if (i < n && StringTools.fastCodeAt(arg, i) == ")".code) i++;
			macros.set(name, {params: params, body: StringTools.trim(arg.substr(i))});
		} else {
			macros.set(name, {params: null, body: StringTools.trim(arg.substr(i))});
		}
	}

	static function expandMacros(line:String, macros:Map<String, MacroDef>, depth:Int):String {
		if (depth > 16) return line;
		var sb = new StringBuf();
		var i = 0, n = line.length;
		var changed = false;
		while (i < n) {
			var c = StringTools.fastCodeAt(line, i);
			if (isIdentStart(c)) {
				var start = i++;
				while (i < n && isIdentPart(StringTools.fastCodeAt(line, i))) i++;
				var name = line.substring(start, i);
				var def = macros.get(name);
				if (def != null) {
					if (def.params == null) {
						sb.add(def.body);
						changed = true;
						continue;
					} else {
						// Look for '(' skipping whitespace
						var j = i;
						while (j < n && (StringTools.fastCodeAt(line, j) == " ".code || StringTools.fastCodeAt(line, j) == "\t".code)) j++;
						if (j < n && StringTools.fastCodeAt(line, j) == "(".code) {
							j++;
							var callArgs:Array<String> = [];
							var curArg = new StringBuf();
							var parenDepth = 0;
							while (j < n) {
								var ch = StringTools.fastCodeAt(line, j);
								if (ch == "(".code) { parenDepth++; curArg.addChar(ch); }
								else if (ch == ")".code) {
									if (parenDepth == 0) { j++; break; }
									parenDepth--;
									curArg.addChar(ch);
								} else if (ch == ",".code && parenDepth == 0) {
									callArgs.push(StringTools.trim(curArg.toString()));
									curArg = new StringBuf();
								} else {
									curArg.addChar(ch);
								}
								j++;
							}
							var lastA = StringTools.trim(curArg.toString());
							if (lastA.length > 0 || callArgs.length > 0) callArgs.push(lastA);
							if (callArgs.length == def.params.length || (def.params.length == 0 && callArgs.length == 0)) {
								var subst = substMacroParams(def.body, def.params, callArgs);
								sb.add(subst);
								i = j;
								changed = true;
								continue;
							}
						}
					}
				}
				sb.add(name);
			} else {
				sb.addChar(c);
				i++;
			}
		}
		var res = sb.toString();
		return changed ? expandMacros(res, macros, depth + 1) : res;
	}

	static function substMacroParams(body:String, params:Array<String>, args:Array<String>):String {
		var pmap = new Map<String, String>();
		for (k in 0...params.length) pmap.set(params[k], k < args.length ? args[k] : "");
		var sb = new StringBuf();
		var i = 0, n = body.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(body, i);
			if (isIdentStart(c)) {
				var s = i++;
				while (i < n && isIdentPart(StringTools.fastCodeAt(body, i))) i++;
				var id = body.substring(s, i);
				var rep = pmap.get(id);
				sb.add(rep != null ? rep : id);
			} else {
				sb.addChar(c);
				i++;
			}
		}
		return sb.toString();
	}

	static function evalPpExpr(expr:String, macros:Map<String, MacroDef>):Int {
		// Replace defined(X) / defined X before macro expansion
		var sb = new StringBuf();
		var i = 0, n = expr.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(expr, i);
			if (isIdentStart(c)) {
				var s = i++;
				while (i < n && isIdentPart(StringTools.fastCodeAt(expr, i))) i++;
				var id = expr.substring(s, i);
				if (id == "defined") {
					while (i < n && (StringTools.fastCodeAt(expr, i) == " ".code || StringTools.fastCodeAt(expr, i) == "\t".code)) i++;
					var hasParen = i < n && StringTools.fastCodeAt(expr, i) == "(".code;
					if (hasParen) {
						i++;
						while (i < n && (StringTools.fastCodeAt(expr, i) == " ".code || StringTools.fastCodeAt(expr, i) == "\t".code)) i++;
					}
					var ns = i;
					while (i < n && isIdentPart(StringTools.fastCodeAt(expr, i))) i++;
					var mname = expr.substring(ns, i);
					if (hasParen) {
						while (i < n && StringTools.fastCodeAt(expr, i) != ")".code) i++;
						if (i < n) i++;
					}
					sb.add(macros.exists(mname) ? "1" : "0");
				} else {
					sb.add(id);
				}
			} else {
				sb.addChar(c);
				i++;
			}
		}
		var expanded = expandMacros(sb.toString(), macros, 0);
		return new PpExpr(lex(expanded)).eval();
	}

	// =========================================================================
	// Lexer
	// =========================================================================

	static function lex(src:String):Array<GTok> {
		var out:Array<GTok> = [];
		var i = 0, n = src.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(src, i);
			if (c == 32 || c == 9 || c == 10 || c == 13) { i++; continue; }
			if (isIdentStart(c)) {
				var s = i++;
				while (i < n && isIdentPart(StringTools.fastCodeAt(src, i))) i++;
				out.push({kind: TIdent, text: src.substring(s, i)});
				continue;
			}
			if ((c >= 48 && c <= 57) || (c == 46 && i + 1 < n && StringTools.fastCodeAt(src, i + 1) >= 48 && StringTools.fastCodeAt(src, i + 1) <= 57)) {
				var s = i;
				var isFloat = false;
				if (c == 48 && i + 1 < n && (StringTools.fastCodeAt(src, i + 1) == 120 || StringTools.fastCodeAt(src, i + 1) == 88)) {
					i += 2;
					while (i < n && isHex(StringTools.fastCodeAt(src, i))) i++;
				} else {
					while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					if (i < n && StringTools.fastCodeAt(src, i) == 46) {
						isFloat = true;
						i++;
						while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					}
					if (i < n && (StringTools.fastCodeAt(src, i) == 101 || StringTools.fastCodeAt(src, i) == 69)) {
						isFloat = true;
						i++;
						if (i < n && (StringTools.fastCodeAt(src, i) == 43 || StringTools.fastCodeAt(src, i) == 45)) i++;
						while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					}
				}
				// Strip optional f/F/u/U suffix
				var end = i, isUint = false;
				if (i < n) {
					var suf = StringTools.fastCodeAt(src, i);
					if (suf == 102 || suf == 70) { isFloat = true; i++; }
					else if (suf == 117 || suf == 85) { isUint = true; i++; }
				}
				out.push({kind: isFloat ? TFloat : isUint ? TUint : TInt, text: src.substring(s, end)});
				continue;
			}
			if (i + 1 < n) {
				var three = src.substr(i, 3);
				if (three == "<<=" || three == ">>=") {
					out.push({kind: TSym, text: three});
					i += 3;
					continue;
				}
				var two = src.substr(i, 2);
				if (two == "==" || two == "!=" || two == "<=" || two == ">=" || two == "&&" || two == "||" || two == "^^"
					|| two == "+=" || two == "-=" || two == "*=" || two == "/=" || two == "%=" || two == "++" || two == "--"
					|| two == "<<" || two == ">>" || two == "&=" || two == "|=" || two == "^=") {
					out.push({kind: TSym, text: two});
					i += 2;
					continue;
				}
			}
			out.push({kind: TSym, text: src.charAt(i)});
			i++;
		}
		out.push({kind: TEof, text: ""});
		return out;
	}

	static inline function isIdentStart(c:Int):Bool
		return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;

	static inline function isIdentPart(c:Int):Bool
		return isIdentStart(c) || (c >= 48 && c <= 57);

	static inline function isHex(c:Int):Bool
		return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
}

private class PpExpr {
	final toks:Array<GTok>;
	var idx = 0;
	public function new(toks:Array<GTok>) this.toks = toks;
	inline function cur():GTok return toks[idx < toks.length ? idx : toks.length - 1];
	inline function adv():GTok return toks[idx < toks.length - 1 ? idx++ : idx];
	public function eval():Int return parseTernary();
	function parseTernary():Int {
		var v = parseOr();
		if (cur().text == "?") {
			adv();
			var a = parseTernary();
			if (cur().text == ":") adv();
			var b = parseTernary();
			return v != 0 ? a : b;
		}
		return v;
	}
	function parseOr():Int {
		var v = parseAnd();
		while (cur().text == "||") { adv(); var r = parseAnd(); v = (v != 0 || r != 0) ? 1 : 0; }
		return v;
	}
	function parseAnd():Int {
		var v = parseBitOr();
		while (cur().text == "&&") { adv(); var r = parseBitOr(); v = (v != 0 && r != 0) ? 1 : 0; }
		return v;
	}
	function parseBitOr():Int {
		var v = parseBitXor();
		while (cur().text == "|") { adv(); v = v | parseBitXor(); }
		return v;
	}
	function parseBitXor():Int {
		var v = parseBitAnd();
		while (cur().text == "^") { adv(); v = v ^ parseBitAnd(); }
		return v;
	}
	function parseBitAnd():Int {
		var v = parseEq();
		while (cur().text == "&") { adv(); v = v & parseEq(); }
		return v;
	}
	function parseEq():Int {
		var v = parseRel();
		while (cur().text == "==" || cur().text == "!=") {
			var op = adv().text;
			var r = parseRel();
			v = (op == "==" ? v == r : v != r) ? 1 : 0;
		}
		return v;
	}
	function parseRel():Int {
		var v = parseShift();
		while (cur().text == "<" || cur().text == "<=" || cur().text == ">" || cur().text == ">=") {
			var op = adv().text;
			var r = parseShift();
			v = switch op {
				case "<": v < r ? 1 : 0;
				case "<=": v <= r ? 1 : 0;
				case ">": v > r ? 1 : 0;
				case _: v >= r ? 1 : 0;
			};
		}
		return v;
	}
	function parseShift():Int {
		var v = parseAdd();
		while (cur().text == "<<" || cur().text == ">>") {
			var op = adv().text;
			var r = parseAdd();
			v = op == "<<" ? (v << r) : (v >> r);
		}
		return v;
	}
	function parseAdd():Int {
		var v = parseMul();
		while (cur().text == "+" || cur().text == "-") {
			var op = adv().text;
			var r = parseMul();
			v = op == "+" ? v + r : v - r;
		}
		return v;
	}
	function parseMul():Int {
		var v = parseUnary();
		while (cur().text == "*" || cur().text == "/" || cur().text == "%") {
			var op = adv().text;
			var r = parseUnary();
			v = op == "*" ? v * r : (r == 0 ? 0 : (op == "/" ? Std.int(v / r) : v % r));
		}
		return v;
	}
	function parseUnary():Int {
		if (cur().text == "!") { adv(); return parseUnary() == 0 ? 1 : 0; }
		if (cur().text == "-") { adv(); return -parseUnary(); }
		if (cur().text == "+") { adv(); return parseUnary(); }
		if (cur().text == "~") { adv(); return ~parseUnary(); }
		if (cur().text == "(") {
			adv();
			var v = parseTernary();
			if (cur().text == ")") adv();
			return v;
		}
		var t = adv();
		return switch t.kind {
			case TInt | TUint: Std.parseInt(t.text) ?? 0;
			case TFloat: Std.int(Std.parseFloat(t.text));
			case TIdent: t.text == "true" ? 1 : 0;
			case _: 0;
		};
	}
}

// Recursive-descent GLSL ES 1.00 and 3.00
private class GParser {
	final toks:Array<GTok>;
	final stage:Stage;
	var pos = 0;

	public final structs:Array<GStruct> = [];
	public final blocks:Array<GBlock> = [];
	public final vars:Array<GVar> = [];
	public final funcs:Array<GFunc> = [];
	public final used = new Map<String, Bool>();
	final constInts = new Map<String, Int>();
	final typeNames = new Map<String, Bool>();

	public function new(toks:Array<GTok>, stage:Stage) {
		this.toks = toks;
		this.stage = stage;
		for (t in ("void float int uint bool vec2 vec3 vec4 ivec2 ivec3 ivec4 uvec2 uvec3 uvec4 bvec2 bvec3 bvec4 mat2 mat3 mat4 "
			+ "mat2x2 mat2x3 mat2x4 mat3x2 mat3x3 mat3x4 mat4x2 mat4x3 mat4x4").split(" "))
			typeNames.set(t, true);
	}

	inline function cur():GTok return toks[pos < toks.length ? pos : toks.length - 1];
	inline function peek(off = 1):GTok return toks[pos + off < toks.length ? pos + off : toks.length - 1];
	inline function is(s:String):Bool return cur().text == s && cur().kind != TEof;

	// (mat2x2, mat3x3, mat4x4 are mat2, mat3, mat4)
	function adv():GTok {
		var t = toks[pos < toks.length - 1 ? pos++ : pos];
		if (t.text == "mat2x2" || t.text == "mat3x3" || t.text == "mat4x4") return {kind: t.kind, text: t.text.substr(0, 4)};
		return t;
	}

	function eat(s:String):Bool {
		if (is(s)) { adv(); return true; }
		return false;
	}

	function expect(s:String) {
		if (!eat(s)) throw 'GLSL syntax error: expected "$s", got "${cur().text}"';
	}

	inline function isPrecision(s:String):Bool
		return s == "lowp" || s == "mediump" || s == "highp";

	function skipPrecision() {
		while (isPrecision(cur().text)) adv();
	}

	public function parseUnit() {
		while (cur().kind != TEof) {
			if (eat(";")) continue;
			if (eat("precision")) {
				skipPrecision();
				adv(); // float / int / sampler2D
				expect(";");
				continue;
			}
			var qual = "", interp = "", location = -1;
			while (true) {
				if (eat("invariant") || eat("smooth")) continue;
				if (is("flat") || is("centroid")) {
					interp = adv().text;
					continue;
				}
				if (eat("layout")) {
					expect("(");
					while (!eat(")") && cur().kind != TEof) {
						if (is("row_major")) throw "GLSL: row_major is not supported";
						if (eat("location")) {
							expect("=");
							location = Std.parseInt(adv().text) ?? 0;
						} else
							adv();
					}
					continue;
				}
				if (is("attribute") || is("varying") || is("uniform") || is("const")) {
					qual = adv().text;
					continue;
				}
				if (is("in") || is("out")) {
					var input = adv().text == "in";
					qual = input == (stage == Vertex) ? (input ? "attribute" : "out") : "varying";
					continue;
				}
				if (isPrecision(cur().text)) {
					adv();
					continue;
				}
				break;
			}
			// (invariant gl_Position;)
			if (qual == "" && cur().kind == TIdent && peek(1).text == ";" && !is("struct")) {
				adv();
				continue;
			}
			if (qual == "uniform" && peek(1).text == "{") {
				var name = adv().text, fields = parseFields();
				var instance:Null<String> = is(";") ? null : adv().text;
				var arr = instance == null ? 0 : parseArrayBrackets();
				expect(";");
				if (arr != 0) throw "GLSL: arrays of uniform blocks are not supported";
				blocks.push({name: name, instance: instance, arraySize: arr, fields: fields});
				continue;
			}

			var typeName = is("struct") ? parseStruct() : adv().text;
			if (eat(";")) continue;
			// Optional array-on-type syntax: vec4[4] name;
			var typeArr = parseArrayBrackets();
			if (cur().kind != TIdent) throw 'GLSL syntax error: unexpected "${cur().text}"';
			var name = adv().text;
			if (is("(")) {
				if (typeArr != 0) throw "GLSL: a function returning an array is not supported";
				parseFunc(typeName, name);
			} else
				parseTopVarTail(qual, typeName, name, typeArr, interp, location);
		}
	}

	function parseStruct():String {
		expect("struct");
		var name = is("{") ? "Anon" + structs.length : adv().text;
		typeNames.set(name, true);
		if (is("{")) structs.push({name: name, fields: parseFields()});
		return name;
	}

	function parseFields():Array<GField> {
		expect("{");
		var fields:Array<GField> = [];
		while (!is("}") && cur().kind != TEof) {
			while (is("layout") || is("highp") || is("mediump") || is("lowp")) {
				if (adv().text != "layout") continue;
				while (!eat(")")) {
					if (is("row_major")) throw "GLSL: row_major is not supported";
					adv();
				}
			}
			var ft = adv().text;
			var typeArr = parseArrayBrackets();
			while (true) {
				var fn = adv().text;
				var arr = parseArrayBrackets();
				if (arr == 0) arr = typeArr;
				fields.push({name: fn, type: ft, arraySize: arr});
				if (!eat(",")) break;
			}
			expect(";");
		}
		expect("}");
		return fields;
	}

	function parseTopVarTail(qual:String, typeName:String, firstName:String, typeArr:Int, interp:String, location:Int) {
		var name = firstName;
		while (true) {
			var arr = parseArrayBrackets();
			if (arr == 0) arr = typeArr;
			var init:Null<GExpr> = eat("=") ? parseAssignExpr() : null;
			if (arr < 0) arr = initLength(init);
			if (qual == "const" && (typeName == "int" || typeName == "uint") && init != null) {
				var v = evalConstInt(init);
				if (v != null) constInts.set(name, v);
			}
			vars.push({qual: qual, type: typeName, name: name, arraySize: arr, init: init, interp: interp, location: location});
			if (!eat(",")) break;
			name = adv().text;
		}
		expect(";");
	}

	static function initLength(e:Null<GExpr>):Int
		return switch e {
			case EArray(_, args): args.length;
			case EParen(x): initLength(x);
			case _: throw "GLSL: an array needs a size";
		}

	function parseArrayBrackets():Int {
		if (!eat("[")) return 0;
		var sz = -1;
		if (!is("]")) {
			var n = evalConstInt(parseTernary());
			if (n == null || n <= 0) throw "GLSL: an array's size is not a constant above 0";
			sz = n;
		}
		expect("]");
		return sz;
	}

	function evalConstInt(e:GExpr):Null<Int> {
		return switch e {
			case EInt(v) | EUint(v): Std.parseInt(v);
			case ECall("int" | "uint", [x]): evalConstInt(x);
			case EIdent(n): constInts.get(n);
			case EParen(x): evalConstInt(x);
			case EUnary("-", x, false):
				var v = evalConstInt(x);
				v == null ? null : -v;
			case EBinary(op, a, b):
				var va = evalConstInt(a), vb = evalConstInt(b);
				if (va == null || vb == null) null else switch op {
					case "+": va + vb;
					case "-": va - vb;
					case "*": va * vb;
					case "/": vb == 0 ? null : Std.int(va / vb);
					case "%": vb == 0 ? null : va % vb;
					case "<<": va << vb;
					case ">>": va >> vb;
					case _: null;
				};
			case _: null;
		};
	}

	function parseFunc(retType:String, name:String) {
		expect("(");
		var params:Array<GParam> = [];
		if (!is(")")) {
			if (is("void") && peek(1).text == ")") {
				adv();
			} else {
				while (!is(")") && cur().kind != TEof) {
					var qual = "";
					while (is("const") || is("in") || is("out") || is("inout") || isPrecision(cur().text)) {
						var q = adv().text;
						if (q == "out" || q == "inout") qual = q;
					}
					var pt = adv().text;
					var typeArr = parseArrayBrackets();
					var pn = (is(",") || is(")")) ? "_p" + params.length : adv().text;
					var arr = parseArrayBrackets();
					if (arr == 0) arr = typeArr;
					params.push({qual: qual, type: pt, name: pn, arraySize: arr});
					if (!eat(",")) break;
				}
			}
		}
		expect(")");
		if (eat(";")) {
			funcs.push({retType: retType, name: name, params: params, body: null});
		} else {
			var body = parseBlock();
			funcs.push({retType: retType, name: name, params: params, body: body});
		}
	}

	function parseBlock():Array<GStmt> {
		expect("{");
		var out:Array<GStmt> = [];
		while (!is("}") && cur().kind != TEof) {
			if (eat(";")) continue;
			out.push(parseStmt());
		}
		expect("}");
		return out;
	}

	function isLocalVarDecl():Bool {
		var off = 0;
		if (peek(off).text == "const") off++;
		while (isPrecision(peek(off).text)) off++;
		var t = peek(off);
		if (t.kind != TIdent || !typeNames.exists(t.text)) return false;
		var after = peek(off + 1);
		// `vec3(1.0)` is a constructor call expression, NOT a declaration!
		if (after.text == "(") return false;
		if (after.text == "[") {
			// Could be `vec4[2] x;`
			var k = off + 1;
			while (peek(k).kind != TEof && peek(k).text != "]") k++;
			return peek(k + 1).kind == TIdent;
		}
		return after.kind == TIdent;
	}

	function parseStmt():GStmt {
		if (is("{")) return SBlock(parseBlock());
		if (eat(";")) return SBlock([]);
		if (eat("precision")) { skipPrecision(); adv(); eat(";"); return SBlock([]); }
		if (eat("return")) {
			if (eat(";")) return SReturn(null);
			var e = parseExpr();
			expect(";");
			return SReturn(e);
		}
		if (eat("if")) {
			expect("(");
			var cond = parseExpr();
			expect(")");
			var tb = parseStmt();
			var eb = eat("else") ? parseStmt() : null;
			return SIf(cond, tb, eb);
		}
		if (eat("for")) {
			expect("(");
			var init:Null<GStmt> = null;
			if (!is(";")) {
				init = isLocalVarDecl() ? parseLocalDecl(false) : SExpr(parseExpr());
			}
			expect(";");
			var cond:Null<GExpr> = is(";") ? null : parseExpr();
			expect(";");
			var upd:Null<GExpr> = is(")") ? null : parseExpr();
			expect(")");
			var body = parseStmt();
			return SFor(init, cond, upd, body);
		}
		if (eat("while")) {
			expect("(");
			var cond = parseExpr();
			expect(")");
			return SWhile(cond, parseStmt());
		}
		if (eat("do")) {
			var body = parseStmt();
			expect("while");
			expect("(");
			var cond = parseExpr();
			expect(")");
			expect(";");
			return SDoWhile(body, cond);
		}
		if (eat("switch")) {
			expect("(");
			var e = parseExpr();
			expect(")");
			return SSwitch(e, parseBlock());
		}
		if (eat("case")) {
			var e = parseExpr();
			expect(":");
			return SCase(e);
		}
		if (eat("default")) {
			expect(":");
			return SCase(null);
		}
		if (is("struct")) {
			parseStruct();
			expect(";");
			return SBlock([]);
		}
		if (eat("break")) { expect(";"); return SBreak; }
		if (eat("continue")) { expect(";"); return SContinue; }
		if (eat("discard")) { expect(";"); return SDiscard; }
		if (isLocalVarDecl()) return parseLocalDecl(true);
		var e = parseExpr();
		expect(";");
		return SExpr(e);
	}

	function parseLocalDecl(semi:Bool):GStmt {
		var isConst = eat("const");
		skipPrecision();
		var type = adv().text;
		var typeArr = parseArrayBrackets();
		var items:Array<GDeclItem> = [];
		while (true) {
			var name = adv().text;
			var arr = parseArrayBrackets();
			if (arr == 0) arr = typeArr;
			var init:Null<GExpr> = eat("=") ? parseAssignExpr() : null;
			if (arr < 0) arr = initLength(init);
			if (isConst && (type == "int" || type == "uint") && init != null) {
				var v = evalConstInt(init);
				if (v != null) constInts.set(name, v);
			}
			items.push({name: name, arraySize: arr, init: init});
			if (!eat(",")) break;
		}
		if (semi) expect(";");
		return SVarDecl(isConst, type, items);
	}

	function parseExpr():GExpr {
		var e = parseAssignExpr();
		while (eat(",")) {
			e = EBinary(",", e, parseAssignExpr());
		}
		return e;
	}

	function parseAssignExpr():GExpr {
		var left = parseTernary();
		var t = cur().text;
		if (t == "=" || t == "+=" || t == "-=" || t == "*=" || t == "/=" || t == "%="
			|| t == "&=" || t == "|=" || t == "^=" || t == "<<=" || t == ">>=") {
			adv();
			return EBinary(t, left, parseAssignExpr());
		}
		return left;
	}

	function parseTernary():GExpr {
		var cond = parseLogOr();
		if (eat("?")) {
			var a = parseExpr();
			expect(":");
			var b = parseAssignExpr();
			return ETernary(cond, a, b);
		}
		return cond;
	}

	function parseLogOr():GExpr {
		var e = parseLogXor();
		while (eat("||")) e = EBinary("||", e, parseLogXor());
		return e;
	}

	function parseLogXor():GExpr {
		var e = parseLogAnd();
		while (eat("^^")) e = EBinary("^^", e, parseLogAnd());
		return e;
	}

	function parseLogAnd():GExpr {
		var e = parseBitOr();
		while (eat("&&")) e = EBinary("&&", e, parseBitOr());
		return e;
	}

	function parseBitOr():GExpr {
		var e = parseBitXor();
		while (eat("|")) e = EBinary("|", e, parseBitXor());
		return e;
	}

	function parseBitXor():GExpr {
		var e = parseBitAnd();
		while (eat("^")) e = EBinary("^", e, parseBitAnd());
		return e;
	}

	function parseBitAnd():GExpr {
		var e = parseEquality();
		while (eat("&")) e = EBinary("&", e, parseEquality());
		return e;
	}

	function parseEquality():GExpr {
		var e = parseRelational();
		while (is("==") || is("!=")) {
			var op = adv().text;
			e = EBinary(op, e, parseRelational());
		}
		return e;
	}

	function parseRelational():GExpr {
		var e = parseShift();
		while (is("<") || is("<=") || is(">") || is(">=")) {
			var op = adv().text;
			e = EBinary(op, e, parseShift());
		}
		return e;
	}

	function parseShift():GExpr {
		var e = parseAdditive();
		while (is("<<") || is(">>")) {
			var op = adv().text;
			e = EBinary(op, e, parseAdditive());
		}
		return e;
	}

	function parseAdditive():GExpr {
		var e = parseMultiplicative();
		while (is("+") || is("-")) {
			var op = adv().text;
			e = EBinary(op, e, parseMultiplicative());
		}
		return e;
	}

	function parseMultiplicative():GExpr {
		var e = parseUnary();
		while (is("*") || is("/") || is("%")) {
			var op = adv().text;
			e = EBinary(op, e, parseUnary());
		}
		return e;
	}

	function parseUnary():GExpr {
		var t = cur().text;
		if (t == "+" || t == "-" || t == "!" || t == "~" || t == "++" || t == "--") {
			adv();
			return EUnary(t, parseUnary(), false);
		}
		return parsePostfix();
	}

	function parsePostfix():GExpr {
		var e = parsePrimary();
		while (true) {
			if (eat(".")) {
				var field = adv().text;
				if (field == "length" && eat("(")) {
					expect(")");
					e = ELength(e);
				} else
					e = EMember(e, field);
			} else if (eat("[")) {
				var idx = parseExpr();
				expect("]");
				e = EIndex(e, idx);
			} else if (is("++") || is("--")) {
				e = EUnary(adv().text, e, true);
			} else {
				break;
			}
		}
		return e;
	}

	function parsePrimary():GExpr {
		var t = cur();
		if (eat("(")) {
			var e = parseExpr();
			expect(")");
			return EParen(e);
		}
		if (t.kind == TInt) { adv(); return EInt(t.text); }
		if (t.kind == TUint) { adv(); return EUint(t.text); }
		if (t.kind == TFloat) { adv(); return EFloat(t.text); }
		if (t.kind == TIdent) {
			adv();
			if (t.text == "true") return EBool(true);
			if (t.text == "false") return EBool(false);
			if (is("[") && typeNames.exists(t.text)) {
				parseArrayBrackets();
				expect("(");
				return EArray(t.text, parseArgs());
			}
			if (eat("(")) return ECall(t.text, parseArgs());
			used.set(t.text, true);
			return EIdent(t.text);
		}
		throw 'GLSL unexpected token "${t.text}"';
	}

	function parseArgs():Array<GExpr> {
		var args:Array<GExpr> = [];
		if (is("void") && peek(1).text == ")") adv();
		while (!is(")") && cur().kind != TEof) {
			args.push(parseAssignExpr());
			if (!eat(",")) break;
		}
		expect(")");
		return args;
	}
}
