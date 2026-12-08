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

@:structInit
class GlslUniformInfo {
	public final name:String;
	public final fieldName:String;
	public final type:String;
	public final glType:Int;
	public final size:Int; // 1 for non-array, N for array[N]
	public final isArray:Bool;
	public final offset:Int; // byte offset in UBO slot 0 (-1 for samplers)
	public final elemStride:Int; // bytes per element (16, 32, 48, 64)
	public final isSampler:Bool;
	public final samplerSlot:Int; // texture unit slot (-1 for non-samplers)
}

@:structInit
class GlslParsed {
	public final stage:Stage;
	public final structs:Array<GStruct>;
	public final vars:Array<GVar>;
	public final funcs:Array<GFunc>;
	public final constInts:Map<String, Int>;
	public final ok:Bool;
	public final infoLog:String;
}

@:structInit
class GlslLinkResult {
	public final ok:Bool;
	public final infoLog:String;
	public final vertexCode:Null<ShaderCode>;
	public final fragmentCode:Null<ShaderCode>;
	public final attribs:Array<GlslAttribInfo>;
	public final uniforms:Array<GlslUniformInfo>;
	public final samplers:Array<GlslUniformInfo>;
	public final uboSize:Int;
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
class GVar {
	public final qual:String; // "attribute", "varying", "uniform", "const", ""
	public final type:String;
	public final name:String;
	public final arraySize:Int; // 0 = non-array
	public final init:Null<GExpr>;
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
	SBreak;
	SContinue;
	SDiscard;
}

enum GExpr {
	EInt(v:String);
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
}

private enum GTokKind {
	TIdent;
	TInt;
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
private class VaryingSlot {
	public final name:String;
	public final type:String;
	public final arraySize:Int;
	public final loc:Int;
}

// GLSL ES 1.00 preprocessor, parser, and MSL / GLSL ES 3.00 / HLSL 5.0 translator for WebGL 1.0 on helder/gfx.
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
		try {
			var pp = preprocess(source);
			var toks = lex(pp);
			var parser = new GParser(toks);
			parser.parseUnit();
			var hasMain = false;
			for (f in parser.funcs) if (f.name == "main" && f.body != null) { hasMain = true; break; }
			if (!hasMain) {
				return {stage: stage, structs: [], vars: [], funcs: [], constInts: new Map(), ok: false, infoLog: "ERROR: missing main() function"};
			}
			return {
				stage: stage,
				structs: parser.structs,
				vars: parser.vars,
				funcs: parser.funcs,
				constInts: parser.constInts,
				ok: true,
				infoLog: ""
			};
		} catch (e:Dynamic) {
			return {stage: stage, structs: [], vars: [], funcs: [], constInts: new Map(), ok: false, infoLog: "ERROR: " + Std.string(e)};
		}
	}

	public static function link(vs:GlslParsed, fs:GlslParsed, boundAttribs:Map<String, Int>):GlslLinkResult {
		if (!vs.ok || !fs.ok) {
			return {ok: false, infoLog: vs.infoLog + fs.infoLog, vertexCode: null, fragmentCode: null, attribs: [], uniforms: [], samplers: [], uboSize: 0};
		}
		try {
			// 1. Collect vertex attributes & assign locations
			var usedLocs = new Map<Int, Bool>();
			var attribs:Array<GlslAttribInfo> = [];
			for (v in vs.vars) {
				if (v.qual != "attribute") continue;
				var slots = attribSlotCount(v.type);
				var loc = -1;
				if (boundAttribs.exists(v.name)) {
					loc = boundAttribs.get(v.name);
					for (s in 0...slots) usedLocs.set(loc + s, true);
				}
				attribs.push({name: v.name, type: v.type, glType: glTypeOf(v.type), size: 1, location: loc});
			}
			for (a in attribs) {
				if (a.location >= 0) continue;
				var slots = attribSlotCount(a.type);
				var loc = 0;
				while (true) {
					var free = true;
					for (s in 0...slots) if (usedLocs.exists(loc + s)) { free = false; break; }
					if (free) break;
					loc++;
				}
				a.location = loc;
				for (s in 0...slots) usedLocs.set(loc + s, true);
			}

			// 2. Collect varyings (union by name from VS and FS)
			var varyingMap = new Map<String, VaryingSlot>();
			var varyings:Array<VaryingSlot> = [];
			var nextVLoc = 0;
			function addVarying(v:GVar) {
				if (v.qual != "varying" || varyingMap.exists(v.name)) return;
				var count = (v.arraySize > 0 ? v.arraySize : 1) * attribSlotCount(v.type);
				var slot:VaryingSlot = {name: v.name, type: v.type, arraySize: v.arraySize, loc: nextVLoc};
				nextVLoc += count;
				varyingMap.set(v.name, slot);
				varyings.push(slot);
			}
			for (v in vs.vars) addVarying(v);
			for (v in fs.vars) addVarying(v);

			// 3. Struct definitions (union of VS and FS)
			var allStructs = new Map<String, GStruct>();
			for (s in vs.structs) allStructs.set(s.name, s);
			for (s in fs.structs) if (!allStructs.exists(s.name)) allStructs.set(s.name, s);

			// 4. Collect uniforms (deduplicated across VS and FS)
			var uniformMap = new Map<String, GlslUniformInfo>();
			var uniforms:Array<GlslUniformInfo> = [];
			var samplers:Array<GlslUniformInfo> = [];
			var uboOffset = 0;
			var nextSampler = 0;

			function addUniformLeaf(fullName:String, fieldName:String, type:String, arraySize:Int) {
				if (uniformMap.exists(fullName)) return;
				var isArr = arraySize > 0;
				var count = isArr ? arraySize : 1;
				if (type == "sampler2D" || type == "samplerCube") {
					var info:GlslUniformInfo = {
						name: fullName,
						fieldName: fieldName,
						type: type,
						glType: glTypeOf(type),
						size: count,
						isArray: isArr,
						offset: -1,
						elemStride: 0,
						isSampler: true,
						samplerSlot: nextSampler
					};
					nextSampler += count;
					uniformMap.set(fullName, info);
					uniforms.push(info);
					samplers.push(info);
					return;
				}
				var stride = uniformElemStride(type);
				var info:GlslUniformInfo = {
					name: fullName,
					fieldName: fieldName,
					type: type,
					glType: glTypeOf(type),
					size: count,
					isArray: isArr,
					offset: uboOffset,
					elemStride: stride,
					isSampler: false,
					samplerSlot: -1
				};
				uboOffset += stride * count;
				uniformMap.set(fullName, info);
				uniforms.push(info);
			}

			function registerUniform(name:String, fieldBase:String, type:String, arraySize:Int) {
				var st = allStructs.get(type);
				if (st != null) {
					if (arraySize > 0) {
						for (i in 0...arraySize) {
							for (f in st.fields) {
								registerUniform('$name[$i].${f.name}', '${fieldBase}_${i}_${f.name}', f.type, f.arraySize);
							}
						}
					} else {
						for (f in st.fields) {
							registerUniform('$name.${f.name}', '${fieldBase}_${f.name}', f.type, f.arraySize);
						}
					}
					return;
				}
				addUniformLeaf(name, fieldBase, type, arraySize);
			}

			for (v in vs.vars) if (v.qual == "uniform") registerUniform(v.name, "_u_" + v.name, v.type, v.arraySize);
			for (v in fs.vars) if (v.qual == "uniform") registerUniform(v.name, "_u_" + v.name, v.type, v.arraySize);

			var uboSize = uboOffset;
			var gfxBindings:Array<ShaderBinding> = [];
			if (uboSize > 0) gfxBindings.push({name: "_ub_user", slot: 0, kind: Uniform});
			gfxBindings.push({name: "_ub_gl", slot: 1, kind: Uniform});
			for (s in samplers) {
				if (s.isArray) {
					for (i in 0...s.size) gfxBindings.push({name: '${s.name}[$i]', slot: s.samplerSlot + i, kind: Texture});
				} else {
					gfxBindings.push({name: s.name, slot: s.samplerSlot, kind: Texture});
				}
			}

			#if (!helder.release || helder.os == "macos")
			var vsMsl:Null<String> = emitMsl(vs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			var fsMsl:Null<String> = emitMsl(fs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			#else
			var vsMsl:Null<String> = null, fsMsl:Null<String> = null;
			#end

			#if (!helder.release || helder.os == "linux" || helder.os == "android")
			var vsGlsl:Null<String> = emitGlsl(vs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			var fsGlsl:Null<String> = emitGlsl(fs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			#else
			var vsGlsl:Null<String> = null, fsGlsl:Null<String> = null;
			#end

			#if (!helder.release || helder.os == "windows")
			var vsHlsl:Null<String> = emitHlsl(vs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			var fsHlsl:Null<String> = emitHlsl(fs, attribs, varyings, varyingMap, uniforms, uniformMap, samplers, allStructs, uboSize);
			#else
			var vsHlsl:Null<String> = null, fsHlsl:Null<String> = null;
			#end

			var vertexCode:ShaderCode = {msl: vsMsl, glsl: vsGlsl, hlsl: vsHlsl, wgsl: null, bindings: gfxBindings};
			var fragmentCode:ShaderCode = {msl: fsMsl, glsl: fsGlsl, hlsl: fsHlsl, wgsl: null, bindings: gfxBindings};
			return {
				ok: true,
				infoLog: "",
				vertexCode: vertexCode,
				fragmentCode: fragmentCode,
				attribs: attribs,
				uniforms: uniforms,
				samplers: samplers,
				uboSize: uboSize
			};
		} catch (e:Dynamic) {
			return {ok: false, infoLog: "LINK ERROR: " + Std.string(e), vertexCode: null, fragmentCode: null, attribs: [], uniforms: [], samplers: [], uboSize: 0};
		}
	}

	static function attribSlotCount(type:String):Int
		return switch type {
			case "mat2": 2;
			case "mat3": 3;
			case "mat4": 4;
			case _: 1;
		};

	static function uniformElemStride(type:String):Int
		return switch type {
			case "mat2": 32;
			case "mat3": 48;
			case "mat4": 64;
			case _: 16;
		};

	public static function glTypeOf(type:String):Int
		return switch type {
			case "float": GL_FLOAT;
			case "int": GL_INT;
			case "vec2": GL_FLOAT_VEC2;
			case "vec3": GL_FLOAT_VEC3;
			case "vec4": GL_FLOAT_VEC4;
			case "ivec2": GL_INT_VEC2;
			case "ivec3": GL_INT_VEC3;
			case "ivec4": GL_INT_VEC4;
			case "bool": GL_BOOL;
			case "bvec2": GL_BOOL_VEC2;
			case "bvec3": GL_BOOL_VEC3;
			case "bvec4": GL_BOOL_VEC4;
			case "mat2": GL_FLOAT_MAT2;
			case "mat3": GL_FLOAT_MAT3;
			case "mat4": GL_FLOAT_MAT4;
			case "sampler2D": GL_SAMPLER_2D;
			case "samplerCube": GL_SAMPLER_CUBE;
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
		macros.set("GL_ES", {params: null, body: "1"});
		macros.set("GL_FRAGMENT_PRECISION_HIGH", {params: null, body: "1"});
		macros.set("GL_OES_standard_derivatives", {params: null, body: "1"});
		macros.set("GL_EXT_shader_texture_lod", {params: null, body: "1"});

		var stack:Array<CondFrame> = [];
		var out = new StringBuf();

		inline function isActive():Bool
			return stack.length == 0 || stack[stack.length - 1].active;

		for (rawLine in lines) {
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
			out.add(expandMacros(rawLine, macros, 0));
			out.add("\n");
		}
		return out.toString();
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
				var end = i;
				if (i < n) {
					var suf = StringTools.fastCodeAt(src, i);
					if (suf == 102 || suf == 70) { isFloat = true; i++; }
					else if (suf == 117 || suf == 85) i++;
				}
				out.push({kind: isFloat ? TFloat : TInt, text: src.substring(s, end)});
				continue;
			}
			if (i + 1 < n) {
				var two = src.substr(i, 2);
				if (two == "==" || two == "!=" || two == "<=" || two == ">=" || two == "&&" || two == "||" || two == "^^"
					|| two == "+=" || two == "-=" || two == "*=" || two == "/=" || two == "%=" || two == "++" || two == "--"
					|| two == "<<" || two == ">>") {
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

	static function normFloat(v:String):String {
		if (StringTools.startsWith(v, ".")) v = "0" + v;
		if (StringTools.endsWith(v, ".")) v = v + "0";
		return v;
	}

	// =========================================================================
	// MSL Emitter (Metal)
	// =========================================================================

	#if (!helder.release || helder.os == "macos")
	static function emitMsl(unit:GlslParsed, attribs:Array<GlslAttribInfo>, varyings:Array<VaryingSlot>,
			varyingMap:Map<String, VaryingSlot>, uniforms:Array<GlslUniformInfo>, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Array<GlslUniformInfo>, allStructs:Map<String, GStruct>, uboSize:Int):String {
		var sb = new StringBuf();
		var isVS = unit.stage == Vertex;
		sb.add("#include <metal_stdlib>\nusing namespace metal;\n\n");

		// Compact GLSL-compatible math & constructor helpers
		sb.add("template<typename T> inline T _gl_min(T a, T b){return min(a,b);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_min(vec<float,N> a, float b){return min(a,vec<float,N>(b));}\n");
		sb.add("template<typename T> inline T _gl_max(T a, T b){return max(a,b);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_max(vec<float,N> a, float b){return max(a,vec<float,N>(b));}\n");
		sb.add("template<typename T> inline T _gl_clamp(T x, T lo, T hi){return clamp(x,lo,hi);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_clamp(vec<float,N> x, float lo, float hi){return clamp(x,vec<float,N>(lo),vec<float,N>(hi));}\n");
		sb.add("template<typename T> inline T _gl_step(T e, T x){return step(e,x);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_step(float e, vec<float,N> x){return step(vec<float,N>(e),x);}\n");
		sb.add("template<typename T> inline T _gl_mod(T x, T y){return x-y*floor(x/y);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_mod(vec<float,N> x, float y){return x-y*floor(x/y);}\n");
		sb.add("template<typename T> inline T _gl_pow(T x, T y){return pow(x,y);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_pow(vec<float,N> x, float y){return pow(x,vec<float,N>(y));}\n");
		sb.add("template<typename T> inline T _gl_smoothstep(T e0, T e1, T x){T t=clamp((x-e0)/(e1-e0),T(0),T(1));return t*t*(T(3)-T(2)*t);}\n");
		sb.add("template<int N> inline vec<float,N> _gl_smoothstep(float e0, float e1, vec<float,N> x){vec<float,N> t=clamp((x-e0)/(e1-e0),vec<float,N>(0),vec<float,N>(1));return t*t*(3.0f-2.0f*t);}\n");
		sb.add("inline float2 _gl_v2(float s){return float2(s);} inline float2 _gl_v2(float2 v){return v;} inline float2 _gl_v2(float3 v){return v.xy;} inline float2 _gl_v2(float4 v){return v.xy;} inline float2 _gl_v2(int2 v){return float2(v);}\n");
		sb.add("inline float3 _gl_v3(float s){return float3(s);} inline float3 _gl_v3(float3 v){return v;} inline float3 _gl_v3(float4 v){return v.xyz;} inline float3 _gl_v3(int3 v){return float3(v);}\n");
		sb.add("inline float4 _gl_v4(float s){return float4(s);} inline float4 _gl_v4(float4 v){return v;} inline float4 _gl_v4(int4 v){return float4(v);}\n");
		sb.add("inline float2x2 _gl_m2(float s){return float2x2(s);} inline float2x2 _gl_m2(float2x2 m){return m;} inline float2x2 _gl_m2(float3x3 m){return float2x2(m[0].xy,m[1].xy);} inline float2x2 _gl_m2(float4x4 m){return float2x2(m[0].xy,m[1].xy);}\n");
		sb.add("inline float3x3 _gl_m3(float s){return float3x3(s);} inline float3x3 _gl_m3(float3x3 m){return m;} inline float3x3 _gl_m3(float4x4 m){return float3x3(m[0].xyz,m[1].xyz,m[2].xyz);}\n");
		sb.add("inline float4x4 _gl_m4(float s){return float4x4(s);} inline float4x4 _gl_m4(float4x4 m){return m;}\n\n");

		// Internal WebGL state UBO (slot 1)
		sb.add("struct _GlState {\n  float4 vp;\n  float4 fb;\n  float4 sc;\n  float4 dr;\n};\n\n");

		// User uniform UBO (slot 0)
		var hasUbo = uboSize > 0;
		if (hasUbo) {
			sb.add("struct _Uniforms {\n");
			var padIdx = 0;
			for (u in uniforms) {
				if (u.isSampler) continue;
				if (u.isArray) {
					switch u.type {
						case "mat4": sb.add('  float4x4 ${u.fieldName}[${u.size}];\n');
						case "mat3": sb.add('  float4 ${u.fieldName}[${u.size * 3}];\n');
						case "mat2": sb.add('  float4 ${u.fieldName}[${u.size * 2}];\n');
						case "int" | "ivec2" | "ivec3" | "ivec4" | "bool" | "bvec2" | "bvec3" | "bvec4":
							sb.add('  int4 ${u.fieldName}[${u.size}];\n');
						case _:
							sb.add('  float4 ${u.fieldName}[${u.size}];\n');
					}
				} else {
					switch u.type {
						case "float":
							sb.add('  float ${u.fieldName}; float _p${padIdx++}; float _p${padIdx++}; float _p${padIdx++};\n');
						case "int" | "bool":
							sb.add('  int ${u.fieldName}; int _p${padIdx++}; int _p${padIdx++}; int _p${padIdx++};\n');
						case "vec2":
							sb.add('  float2 ${u.fieldName}; float2 _p${padIdx++};\n');
						case "ivec2" | "bvec2":
							sb.add('  int2 ${u.fieldName}; int2 _p${padIdx++};\n');
						case "vec3" | "vec4":
							sb.add('  float4 ${u.fieldName};\n');
						case "ivec3" | "ivec4" | "bvec3" | "bvec4":
							sb.add('  int4 ${u.fieldName};\n');
						case "mat2":
							sb.add('  float4 ${u.fieldName}[2];\n');
						case "mat3":
							sb.add('  float4 ${u.fieldName}[3];\n');
						case "mat4":
							sb.add('  float4x4 ${u.fieldName};\n');
						case _:
							sb.add('  float4 ${u.fieldName};\n');
					}
				}
			}
			sb.add("};\n\n");
		}

		// User structs
		for (s in unit.structs) {
			sb.add("struct " + mslId(s.name) + " {\n");
			for (f in s.fields) {
				sb.add("  " + mslType(f.type) + " " + mslId(f.name) + (f.arraySize > 0 ? '[${f.arraySize}]' : "") + ";\n");
			}
			sb.add("};\n\n");
		}

		// Module-scope consts
		var unitConstNames = new Map<String, Bool>();
		var nonConstGlobals:Array<GVar> = [];
		var unitSamplers:Array<GlslUniformInfo> = [];
		var unitSamplerSet = new Map<String, GlslUniformInfo>();
		var structUniforms = new Map<String, GVar>();
		for (v in unit.vars) {
			if (v.qual == "const") {
				unitConstNames.set(v.name, true);
				sb.add("constant " + mslType(v.type) + " " + mslId(v.name) + (v.arraySize > 0 ? '[${v.arraySize}]' : "")
					+ (v.init != null ? " = " + mslExpr(v.init, uniformMap, unitSamplerSet, structUniforms, allStructs, new Map(), new Map(), false, null) : "") + ";\n");
			} else if (v.qual == "uniform") {
				if (allStructs.exists(v.type)) structUniforms.set(v.name, v);
				var su = uniformMap.get(v.name);
				if (su != null && su.isSampler) {
					unitSamplers.push(su);
					unitSamplerSet.set(v.name, su);
				}
			} else if (v.qual == "") {
				nonConstGlobals.push(v);
			}
		}

		// Bundle non-const module globals, attributes, varyings, builtins into _Ctx so helpers can read/write them cleanly!
		var ctxFields = new Map<String, String>(); // glslName -> "_ctx." + field
		sb.add("struct _Ctx {\n");
		if (isVS) {
			sb.add("  float4 gl_Position;\n  float gl_PointSize;\n");
			for (a in attribs) {
				sb.add("  " + mslType(a.type) + " " + mslId(a.name) + ";\n");
				ctxFields.set(a.name, "_ctx." + mslId(a.name));
			}
		} else {
			sb.add("  float4 gl_FragColor;\n  float4 gl_FragCoord;\n  bool gl_FrontFacing;\n  float2 gl_PointCoord;\n");
		}
		for (vr in varyings) {
			if (hasVar(unit, "varying", vr.name)) {
				sb.add("  " + mslType(vr.type) + " " + mslId(vr.name) + (vr.arraySize > 0 ? '[${vr.arraySize}]' : "") + ";\n");
				ctxFields.set(vr.name, "_ctx." + mslId(vr.name));
			}
		}
		for (g in nonConstGlobals) {
			sb.add("  " + mslType(g.type) + " " + mslId(g.name) + (g.arraySize > 0 ? '[${g.arraySize}]' : "") + ";\n");
			ctxFields.set(g.name, "_ctx." + mslId(g.name));
		}
		sb.add("};\n\n");

		// Stage input/output structs
		if (isVS && attribs.length > 0) {
			sb.add("struct _VIn {\n");
			for (a in attribs) {
				if (a.type == "mat2" || a.type == "mat3" || a.type == "mat4") {
					var cols = attribSlotCount(a.type);
					for (c in 0...cols) sb.add('  float$cols _a_${a.name}_$c [[attribute(${a.location + c})]];\n');
				} else {
					sb.add('  ${mslType(a.type)} _a_${a.name} [[attribute(${a.location})]];\n');
				}
			}
			sb.add("};\n\n");
		}

		sb.add("struct _VOut {\n  float4 _pos [[position]];\n");
		if (isVS && usesIdent(unit, "gl_PointSize")) sb.add("  float _ptsz [[point_size]];\n");
		for (vr in varyings) {
			emitMslVaryingFields(sb, vr);
		}
		sb.add("};\n\n");

		// Collect helper function names so calls forward (_ctx, _u, _gl, samplers...)
		var helperNames = new Map<String, Bool>();
		for (f in unit.funcs) if (f.name != "main") helperNames.set(f.name, true);

		function extraParamDecls():String {
			var parts = ["thread _Ctx& _ctx"];
			if (hasUbo) parts.push("constant _Uniforms& _u");
			parts.push("constant _GlState& _gl");
			for (s in unitSamplers) {
				var ttype = s.type == "samplerCube" ? "texturecube<float>" : "texture2d<float>";
				parts.push('$ttype ${mslId(s.name)}');
				parts.push('sampler _s_${mslId(s.name)}');
			}
			return parts.join(", ");
		}

		function extraCallArgs():String {
			var parts = ["_ctx"];
			if (hasUbo) parts.push("_u");
			parts.push("_gl");
			for (s in unitSamplers) {
				parts.push(mslId(s.name));
				parts.push("_s_" + mslId(s.name));
			}
			return parts.join(", ");
		}

		var extraArgsStr = extraCallArgs();
		var extraDeclsStr = extraParamDecls();

		// Forward declarations & helper definitions
		for (f in unit.funcs) {
			if (f.name == "main") continue;
			var pStrs:Array<String> = [extraDeclsStr];
			var locals = new Map<String, Bool>();
			for (p in f.params) {
				locals.set(p.name, true);
				var pt = mslType(p.type);
				var qual = (p.qual == "out" || p.qual == "inout") ? "thread " + pt + "&" : pt;
				if (p.arraySize > 0) pStrs.push('thread $pt (&${mslId(p.name)})[${p.arraySize}]');
				else pStrs.push(qual + " " + mslId(p.name));
			}
			sb.add(mslType(f.retType) + " " + mslId(f.name) + "(" + pStrs.join(", ") + ")");
			if (f.body == null) {
				sb.add(";\n");
			} else {
				sb.add(" {\n");
				for (st in f.body) emitMslStmt(sb, st, "  ", uniformMap, unitSamplerSet, structUniforms, allStructs, ctxFields, locals, helperNames, extraArgsStr, isVS);
				sb.add("}\n\n");
			}
		}

		// User main() as helper _gl_main so early return; still emits outputs cleanly
		var mainFn:Null<GFunc> = null;
		for (f in unit.funcs) if (f.name == "main" && f.body != null) { mainFn = f; break; }
		sb.add("void _gl_main(" + extraDeclsStr + ") {\n");
		if (mainFn != null) {
			var mainLocals = new Map<String, Bool>();
			for (st in mainFn.body) emitMslStmt(sb, st, "  ", uniformMap, unitSamplerSet, structUniforms, allStructs, ctxFields, mainLocals, helperNames, extraArgsStr, isVS);
		}
		sb.add("}\n\n");

		// Entry point main0
		var epParams:Array<String> = [];
		if (isVS) {
			if (attribs.length > 0) epParams.push("  _VIn _in [[stage_in]]");
		} else {
			epParams.push("  _VOut _in [[stage_in]]");
			if (usesIdent(unit, "gl_FrontFacing")) epParams.push("  bool _ff [[front_facing]]");
			if (usesIdent(unit, "gl_PointCoord")) epParams.push("  float2 _pc [[point_coord]]");
		}
		if (hasUbo) epParams.push("  constant _Uniforms& _u [[buffer(0)]]");
		epParams.push("  constant _GlState& _gl [[buffer(1)]]");
		for (s in unitSamplers) {
			var ttype = s.type == "samplerCube" ? "texturecube<float>" : "texture2d<float>";
			epParams.push('  $ttype ${mslId(s.name)} [[texture(${s.samplerSlot})]]');
			epParams.push('  sampler _s_${mslId(s.name)} [[sampler(${s.samplerSlot})]]');
		}

		if (isVS) {
			sb.add("vertex _VOut main0(\n" + epParams.join(",\n") + "\n) {\n");
			sb.add("  _Ctx _ctx;\n  _ctx.gl_Position = float4(0.0f);\n  _ctx.gl_PointSize = 1.0f;\n");
			for (a in attribs) {
				if (a.type == "mat2") sb.add('  _ctx.${mslId(a.name)} = float2x2(_in._a_${a.name}_0, _in._a_${a.name}_1);\n');
				else if (a.type == "mat3") sb.add('  _ctx.${mslId(a.name)} = float3x3(_in._a_${a.name}_0, _in._a_${a.name}_1, _in._a_${a.name}_2);\n');
				else if (a.type == "mat4") sb.add('  _ctx.${mslId(a.name)} = float4x4(_in._a_${a.name}_0, _in._a_${a.name}_1, _in._a_${a.name}_2, _in._a_${a.name}_3);\n');
				else sb.add('  _ctx.${mslId(a.name)} = _in._a_${a.name};\n');
			}
		} else {
			sb.add("fragment float4 main0(\n" + epParams.join(",\n") + "\n) {\n");
			sb.add("  _Ctx _ctx;\n  _ctx.gl_FragColor = float4(0.0f);\n");
			sb.add("  _ctx.gl_FragCoord = float4(_in._pos.x, _gl.fb.z > 0.0f ? (_gl.fb.y - _in._pos.y) : _in._pos.y, _in._pos.z, _in._pos.w);\n");
			sb.add("  if (_gl.sc.z >= 0.0f && (_ctx.gl_FragCoord.x < _gl.sc.x || _ctx.gl_FragCoord.y < _gl.sc.y || _ctx.gl_FragCoord.x >= _gl.sc.x + _gl.sc.z || _ctx.gl_FragCoord.y >= _gl.sc.y + _gl.sc.w)) discard_fragment();\n");
			if (usesIdent(unit, "gl_FrontFacing")) sb.add("  _ctx.gl_FrontFacing = _ff;\n");
			else sb.add("  _ctx.gl_FrontFacing = true;\n");
			if (usesIdent(unit, "gl_PointCoord")) sb.add("  _ctx.gl_PointCoord = _pc;\n");
			else sb.add("  _ctx.gl_PointCoord = float2(0.0f);\n");
			for (vr in varyings) {
				if (!hasVar(unit, "varying", vr.name)) continue;
				emitMslVaryingUnpack(sb, vr);
			}
		}

		// Initialize non-const module globals
		for (g in nonConstGlobals) {
			if (g.init != null) {
				sb.add('  _ctx.${mslId(g.name)} = ' + mslExpr(g.init, uniformMap, unitSamplerSet, structUniforms, allStructs, ctxFields, new Map(), isVS, helperNames, extraArgsStr) + ";\n");
			}
		}

		sb.add("  _gl_main(" + extraArgsStr + ");\n");

		if (isVS) {
			emitMslVsReturn(sb, "  ", unit, varyings);
		} else {
			sb.add("  return _ctx.gl_FragColor;\n");
		}
		sb.add("}\n");
		return sb.toString();
	}

	static function emitMslVsReturn(sb:StringBuf, indent:String, unit:GlslParsed, varyings:Array<VaryingSlot>) {
		sb.add(indent + "_VOut _out;\n");
		sb.add(indent + "float4 _p = _ctx.gl_Position;\n");
		sb.add(indent + "_p.x = _p.x * _gl.vp.x + _p.w * _gl.vp.z;\n");
		sb.add(indent + "_p.y = (_p.y * _gl.vp.y + _p.w * _gl.vp.w) * _gl.fb.z;\n");
		sb.add(indent + "_p.z = _p.z * (0.5f * (_gl.dr.y - _gl.dr.x)) + _p.w * (0.5f * (_gl.dr.x + _gl.dr.y));\n");
		sb.add(indent + "_out._pos = _p;\n");
		if (usesIdent(unit, "gl_PointSize")) sb.add(indent + "_out._ptsz = _ctx.gl_PointSize;\n");
		for (vr in varyings) {
			var has = hasVar(unit, "varying", vr.name);
			var id = mslId(vr.name);
			if (vr.arraySize > 0) {
				for (i in 0...vr.arraySize) {
					sb.add(indent + '_out._v_${vr.loc + i} = ' + (has ? '_ctx.$id[$i]' : '${mslType(vr.type)}(0)') + ';\n');
				}
			} else if (vr.type == "mat2" || vr.type == "mat3" || vr.type == "mat4") {
				var cols = attribSlotCount(vr.type);
				for (c in 0...cols) {
					sb.add(indent + '_out._v_${vr.loc + c} = ' + (has ? '_ctx.$id[$c]' : 'float$cols(0)') + ';\n');
				}
			} else {
				sb.add(indent + '_out._v_${vr.loc} = ' + (has ? '_ctx.$id' : '${mslType(vr.type)}(0)') + ';\n');
			}
		}
		sb.add(indent + "return _out;\n");
	}

	static function emitMslVaryingFields(sb:StringBuf, vr:VaryingSlot) {
		if (vr.arraySize > 0) {
			var t = mslType(vr.type);
			for (i in 0...vr.arraySize) sb.add('  $t _v_${vr.loc + i} [[user(locn${vr.loc + i})]];\n');
		} else if (vr.type == "mat2" || vr.type == "mat3" || vr.type == "mat4") {
			var cols = attribSlotCount(vr.type);
			for (c in 0...cols) sb.add('  float$cols _v_${vr.loc + c} [[user(locn${vr.loc + c})]];\n');
		} else {
			sb.add('  ${mslType(vr.type)} _v_${vr.loc} [[user(locn${vr.loc})]];\n');
		}
	}

	static function emitMslVaryingUnpack(sb:StringBuf, vr:VaryingSlot) {
		var id = mslId(vr.name);
		if (vr.arraySize > 0) {
			for (i in 0...vr.arraySize) sb.add('  _ctx.$id[$i] = _in._v_${vr.loc + i};\n');
		} else if (vr.type == "mat2") {
			sb.add('  _ctx.$id = float2x2(_in._v_${vr.loc}, _in._v_${vr.loc + 1});\n');
		} else if (vr.type == "mat3") {
			sb.add('  _ctx.$id = float3x3(_in._v_${vr.loc}, _in._v_${vr.loc + 1}, _in._v_${vr.loc + 2});\n');
		} else if (vr.type == "mat4") {
			sb.add('  _ctx.$id = float4x4(_in._v_${vr.loc}, _in._v_${vr.loc + 1}, _in._v_${vr.loc + 2}, _in._v_${vr.loc + 3});\n');
		} else {
			sb.add('  _ctx.$id = _in._v_${vr.loc};\n');
		}
	}

	static function emitMslStmt(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Map<String, GlslUniformInfo>, structUniforms:Map<String, GVar>, allStructs:Map<String, GStruct>,
			ctxFields:Map<String, String>, locals:Map<String, Bool>, helpers:Map<String, Bool>, extraArgs:String, isVS:Bool) {
		switch st {
			case SBlock(stmts):
				var sub = locals.copy();
				sb.add(indent + "{\n");
				for (s in stmts) emitMslStmt(sb, s, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, sub, helpers, extraArgs, isVS);
				sb.add(indent + "}\n");
			case SVarDecl(isConst, type, items):
				var t = mslType(type);
				for (it in items) {
					var initStr = it.init != null ? " = " + mslExpr(it.init, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) : "";
					locals.set(it.name, true);
					sb.add(indent + (isConst ? "const " : "") + t + " " + mslId(it.name) + (it.arraySize > 0 ? '[${it.arraySize}]' : "") + initStr + ";\n");
				}
			case SExpr(e):
				sb.add(indent + mslExpr(e, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) + ";\n");
			case SReturn(e):
				if (e == null) sb.add(indent + "return;\n");
				else sb.add(indent + "return " + mslExpr(e, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) + ";\n");
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + mslExpr(cond, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) + ") {\n");
				emitMslBody(sb, tb, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, locals.copy(), helpers, extraArgs, isVS);
				sb.add(indent + "}\n");
				if (eb != null) {
					sb.add(indent + "else {\n");
					emitMslBody(sb, eb, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, locals.copy(), helpers, extraArgs, isVS);
					sb.add(indent + "}\n");
				}
			case SFor(init, cond, update, body):
				var sub = locals.copy();
				sb.add(indent + "for (");
				if (init != null) emitMslForInit(sb, init, uniformMap, samplers, structUniforms, allStructs, ctxFields, sub, helpers, extraArgs, isVS);
				sb.add("; ");
				if (cond != null) sb.add(mslExpr(cond, uniformMap, samplers, structUniforms, allStructs, ctxFields, sub, isVS, helpers, extraArgs));
				sb.add("; ");
				if (update != null) sb.add(mslExpr(update, uniformMap, samplers, structUniforms, allStructs, ctxFields, sub, isVS, helpers, extraArgs));
				sb.add(") {\n");
				emitMslBody(sb, body, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, sub, helpers, extraArgs, isVS);
				sb.add(indent + "}\n");
			case SWhile(cond, body):
				sb.add(indent + "while (" + mslExpr(cond, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) + ") {\n");
				emitMslBody(sb, body, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, locals.copy(), helpers, extraArgs, isVS);
				sb.add(indent + "}\n");
			case SDoWhile(body, cond):
				sb.add(indent + "do {\n");
				emitMslBody(sb, body, indent + "  ", uniformMap, samplers, structUniforms, allStructs, ctxFields, locals.copy(), helpers, extraArgs, isVS);
				sb.add(indent + "} while (" + mslExpr(cond, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) + ");\n");
			case SBreak: sb.add(indent + "break;\n");
			case SContinue: sb.add(indent + "continue;\n");
			case SDiscard: sb.add(indent + "discard_fragment();\n");
		}
	}

	static function emitMslBody(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Map<String, GlslUniformInfo>, structUniforms:Map<String, GVar>, allStructs:Map<String, GStruct>,
			ctxFields:Map<String, String>, locals:Map<String, Bool>, helpers:Map<String, Bool>, extraArgs:String, isVS:Bool) {
		switch st {
			case SBlock(stmts): for (s in stmts) emitMslStmt(sb, s, indent, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, helpers, extraArgs, isVS);
			case _: emitMslStmt(sb, st, indent, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, helpers, extraArgs, isVS);
		}
	}

	static function emitMslForInit(sb:StringBuf, st:GStmt, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Map<String, GlslUniformInfo>, structUniforms:Map<String, GVar>, allStructs:Map<String, GStruct>,
			ctxFields:Map<String, String>, locals:Map<String, Bool>, helpers:Map<String, Bool>, extraArgs:String, isVS:Bool) {
		switch st {
			case SVarDecl(isConst, type, items):
				sb.add((isConst ? "const " : "") + mslType(type) + " ");
				for (i in 0...items.length) {
					if (i > 0) sb.add(", ");
					var it = items[i];
					var initStr = it.init != null ? " = " + mslExpr(it.init, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs) : "";
					locals.set(it.name, true);
					sb.add(mslId(it.name) + initStr);
				}
			case SExpr(e):
				sb.add(mslExpr(e, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs));
			case _:
		}
	}

	static function mslUniformAccess(u:GlslUniformInfo, idxExpr:Null<String>):String {
		var f = "_u." + u.fieldName;
		if (idxExpr != null) {
			return switch u.type {
				case "float": '$f[$idxExpr].x';
				case "int": '$f[$idxExpr].x';
				case "bool": '($f[$idxExpr].x != 0)';
				case "vec2" | "ivec2": '$f[$idxExpr].xy';
				case "bvec2": 'bool2($f[$idxExpr].xy)';
				case "vec3" | "ivec3": '$f[$idxExpr].xyz';
				case "bvec3": 'bool3($f[$idxExpr].xyz)';
				case "vec4" | "ivec4": '$f[$idxExpr]';
				case "bvec4": 'bool4($f[$idxExpr])';
				case "mat2": 'float2x2($f[($idxExpr)*2].xy, $f[($idxExpr)*2+1].xy)';
				case "mat3": 'float3x3($f[($idxExpr)*3].xyz, $f[($idxExpr)*3+1].xyz, $f[($idxExpr)*3+2].xyz)';
				case "mat4": '$f[$idxExpr]';
				case _: '$f[$idxExpr]';
			};
		}
		return switch u.type {
			case "float" | "int" | "vec2" | "ivec2" | "vec4" | "ivec4" | "mat4": f;
			case "bool": '($f != 0)';
			case "bvec2": 'bool2($f)';
			case "vec3" | "ivec3": '$f.xyz';
			case "bvec3": 'bool3($f.xyz)';
			case "bvec4": 'bool4($f)';
			case "mat2": 'float2x2($f[0].xy, $f[1].xy)';
			case "mat3": 'float3x3($f[0].xyz, $f[1].xyz, $f[2].xyz)';
			case _: f;
		};
	}

	static function mslExpr(e:GExpr, uniformMap:Map<String, GlslUniformInfo>, samplers:Map<String, GlslUniformInfo>,
			structUniforms:Map<String, GVar>, allStructs:Map<String, GStruct>, ctxFields:Map<String, String>, locals:Map<String, Bool>,
			isVS:Bool, helpers:Null<Map<String, Bool>>, ?extraArgs:String):String {
		inline function rec(x:GExpr):String
			return mslExpr(x, uniformMap, samplers, structUniforms, allStructs, ctxFields, locals, isVS, helpers, extraArgs);

		// Check flattened struct uniform member access: uLight.color or uLights[0].color
		switch e {
			case EMember(EIdent(uName), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var full = uName + "." + field;
				var u = uniformMap.get(full);
				if (u != null) return mslUniformAccess(u, null);
			case EMember(EIndex(EIdent(uName), EInt(idxStr)), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var full = '$uName[$idxStr].$field';
				var u = uniformMap.get(full);
				if (u != null) return mslUniformAccess(u, null);
			case EIndex(EIdent(uName), idx) if (!locals.exists(uName) && uniformMap.exists(uName)):
				var u = uniformMap.get(uName);
				if (u.isArray && !u.isSampler) return mslUniformAccess(u, rec(idx));
			case EIndex(EIdent("gl_FragData"), _):
				return "_ctx.gl_FragColor";
			case _:
		}

		return switch e {
			case EInt(v): v;
			case EFloat(v): normFloat(v) + "f";
			case EBool(v): v ? "true" : "false";
			case EIdent(name):
				if (locals.exists(name)) return mslId(name);
				if (name == "gl_Position" || name == "gl_PointSize" || name == "gl_FragColor" || name == "gl_FragCoord"
					|| name == "gl_FrontFacing" || name == "gl_PointCoord") return "_ctx." + name;
				var cf = ctxFields.get(name);
				if (cf != null) return cf;
				var u = uniformMap.get(name);
				if (u != null && !u.isSampler) return mslUniformAccess(u, null);
				mslId(name);
			case EParen(inner): "(" + rec(inner) + ")";
			case EUnary(op, inner, post): post ? (rec(inner) + op) : (op + rec(inner));
			case EBinary(op, a, b):
				if (op == "^^") "(bool(" + rec(a) + ") != bool(" + rec(b) + "))";
				else rec(a) + " " + op + " " + rec(b);
			case ETernary(cond, a, b): "((" + rec(cond) + ") ? (" + rec(a) + ") : (" + rec(b) + "))";
			case EMember(obj, field): rec(obj) + "." + (isSwizzle(field) ? field : mslId(field));
			case EIndex(obj, idx): rec(obj) + "[" + rec(idx) + "]";
			case ECall(callee, args):
				var argStrs = [for (a in args) rec(a)];
				if (helpers != null && helpers.exists(callee)) {
					var all = extraArgs != null && extraArgs != "" ? [extraArgs].concat(argStrs) : argStrs;
					return mslId(callee) + "(" + all.join(", ") + ")";
				}
				if (allStructs.exists(callee)) {
					return mslId(callee) + "{" + argStrs.join(", ") + "}";
				}
				switch callee {
					case "texture2D" | "textureCube" if (args.length >= 2):
						var sName = samplerNameOf(args[0]);
						if (args.length >= 3) '$sName.sample(_s_$sName, ${argStrs[1]}, bias(${argStrs[2]}))'
						else '$sName.sample(_s_$sName, ${argStrs[1]})';
					case "texture2DLod" | "texture2DLodEXT" | "textureCubeLod" | "textureCubeLodEXT" if (args.length >= 3):
						var sName = samplerNameOf(args[0]);
						'$sName.sample(_s_$sName, ${argStrs[1]}, level(${argStrs[2]}))';
					case "texture2DProj" if (args.length >= 2):
						var sName = samplerNameOf(args[0]);
						'$sName.sample(_s_$sName, (${argStrs[1]}).xy / (${argStrs[1]}).z)';
					case "min": "_gl_min(" + argStrs.join(", ") + ")";
					case "max": "_gl_max(" + argStrs.join(", ") + ")";
					case "clamp": "_gl_clamp(" + argStrs.join(", ") + ")";
					case "step": "_gl_step(" + argStrs.join(", ") + ")";
					case "mod": "_gl_mod(" + argStrs.join(", ") + ")";
					case "pow": "_gl_pow(" + argStrs.join(", ") + ")";
					case "smoothstep": "_gl_smoothstep(" + argStrs.join(", ") + ")";
					case "atan" if (args.length == 2): "atan2(" + argStrs[0] + ", " + argStrs[1] + ")";
					case "inversesqrt": "rsqrt(" + argStrs.join(", ") + ")";
					case "dFdx": "dfdx(" + argStrs.join(", ") + ")";
					case "dFdy": "dfdy(" + argStrs.join(", ") + ")";
					case "radians": "((" + argStrs[0] + ") * 0.017453292519943295f)";
					case "degrees": "((" + argStrs[0] + ") * 57.29577951308232f)";
					case "lessThan": "((" + argStrs[0] + ") < (" + argStrs[1] + "))";
					case "lessThanEqual": "((" + argStrs[0] + ") <= (" + argStrs[1] + "))";
					case "greaterThan": "((" + argStrs[0] + ") > (" + argStrs[1] + "))";
					case "greaterThanEqual": "((" + argStrs[0] + ") >= (" + argStrs[1] + "))";
					case "equal": "((" + argStrs[0] + ") == (" + argStrs[1] + "))";
					case "notEqual": "((" + argStrs[0] + ") != (" + argStrs[1] + "))";
					case "not": "(!(" + argStrs[0] + "))";
					case "vec2" if (args.length == 1): "_gl_v2(" + argStrs[0] + ")";
					case "vec3" if (args.length == 1): "_gl_v3(" + argStrs[0] + ")";
					case "vec4" if (args.length == 1): "_gl_v4(" + argStrs[0] + ")";
					case "mat2":
						if (args.length == 1) "_gl_m2(" + argStrs[0] + ")"
						else if (args.length == 4) 'float2x2(float2(${argStrs[0]},${argStrs[1]}),float2(${argStrs[2]},${argStrs[3]}))'
						else "float2x2(" + argStrs.join(", ") + ")";
					case "mat3":
						if (args.length == 1) "_gl_m3(" + argStrs[0] + ")"
						else if (args.length == 9) 'float3x3(float3(${argStrs[0]},${argStrs[1]},${argStrs[2]}),float3(${argStrs[3]},${argStrs[4]},${argStrs[5]}),float3(${argStrs[6]},${argStrs[7]},${argStrs[8]}))'
						else "float3x3(" + argStrs.join(", ") + ")";
					case "mat4":
						if (args.length == 1) "_gl_m4(" + argStrs[0] + ")"
						else if (args.length == 16) 'float4x4(float4(${argStrs[0]},${argStrs[1]},${argStrs[2]},${argStrs[3]}),float4(${argStrs[4]},${argStrs[5]},${argStrs[6]},${argStrs[7]}),float4(${argStrs[8]},${argStrs[9]},${argStrs[10]},${argStrs[11]}),float4(${argStrs[12]},${argStrs[13]},${argStrs[14]},${argStrs[15]}))'
						else "float4x4(" + argStrs.join(", ") + ")";
					case _:
						mslType(callee) + "(" + argStrs.join(", ") + ")";
				}
		};
	}

	static function samplerNameOf(e:GExpr):String
		return switch e {
			case EIdent(n): mslId(n);
			case _: "_tex0";
		};

	static function mslType(t:String):String
		return switch t {
			case "void" | "float" | "int" | "bool": t;
			case "vec2": "float2";
			case "vec3": "float3";
			case "vec4": "float4";
			case "ivec2": "int2";
			case "ivec3": "int3";
			case "ivec4": "int4";
			case "bvec2": "bool2";
			case "bvec3": "bool3";
			case "bvec4": "bool4";
			case "mat2": "float2x2";
			case "mat3": "float3x3";
			case "mat4": "float4x4";
			case "sampler2D": "texture2d<float>";
			case "samplerCube": "texturecube<float>";
			case _: mslId(t);
		};

	static function mslId(s:String):String
		return switch s {
			case "half" | "char" | "short" | "long" | "signed" | "unsigned" | "double" | "union" | "class" | "namespace"
				| "template" | "operator" | "using" | "new" | "delete" | "this" | "device" | "constant" | "thread"
				| "threadgroup" | "kernel" | "vertex" | "fragment" | "metal" | "sample" | "texture" | "sampler"
				| "auto" | "inline" | "static" | "extern" | "typedef" | "sizeof" | "switch" | "case" | "default" | "goto":
				"_v_" + s;
			case _: s;
		};
	#end

	// =========================================================================
	// GLSL ES 3.00 Emitter (Linux / Android)
	// =========================================================================

	#if (!helder.release || helder.os == "linux" || helder.os == "android")
	static function emitGlsl(unit:GlslParsed, attribs:Array<GlslAttribInfo>, varyings:Array<VaryingSlot>,
			varyingMap:Map<String, VaryingSlot>, uniforms:Array<GlslUniformInfo>, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Array<GlslUniformInfo>, allStructs:Map<String, GStruct>, uboSize:Int):String {
		var sb = new StringBuf();
		var isVS = unit.stage == Vertex;
		sb.add("#version 300 es\nprecision highp float;\nprecision highp int;\n\n");
		// Safe smoothstep handling e0 > e1 identically across drivers
		sb.add("float _gl_smoothstep(float e0, float e1, float x){float t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec2 _gl_smoothstep(vec2 e0, vec2 e1, vec2 x){vec2 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec3 _gl_smoothstep(vec3 e0, vec3 e1, vec3 x){vec3 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec4 _gl_smoothstep(vec4 e0, vec4 e1, vec4 x){vec4 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec2 _gl_smoothstep(float e0, float e1, vec2 x){vec2 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec3 _gl_smoothstep(float e0, float e1, vec3 x){vec3 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n");
		sb.add("vec4 _gl_smoothstep(float e0, float e1, vec4 x){vec4 t=clamp((x-e0)/(e1-e0),0.0,1.0);return t*t*(3.0-2.0*t);}\n\n");

		sb.add("layout(std140) uniform _ub_gl {\n  vec4 _gl_vp;\n  vec4 _gl_fb;\n  vec4 _gl_sc;\n  vec4 _gl_dr;\n};\n\n");

		if (uboSize > 0) {
			sb.add("layout(std140) uniform _ub_user {\n");
			var padIdx = 0;
			for (u in uniforms) {
				if (u.isSampler) continue;
				if (u.isArray) {
					switch u.type {
						case "mat4": sb.add('  mat4 ${u.fieldName}[${u.size}];\n');
						case "mat3": sb.add('  vec4 ${u.fieldName}[${u.size * 3}];\n');
						case "mat2": sb.add('  vec4 ${u.fieldName}[${u.size * 2}];\n');
						case "int" | "ivec2" | "ivec3" | "ivec4" | "bool" | "bvec2" | "bvec3" | "bvec4":
							sb.add('  ivec4 ${u.fieldName}[${u.size}];\n');
						case _:
							sb.add('  vec4 ${u.fieldName}[${u.size}];\n');
					}
				} else {
					switch u.type {
						case "float": sb.add('  float ${u.fieldName}; float _p${padIdx++}; float _p${padIdx++}; float _p${padIdx++};\n');
						case "int" | "bool": sb.add('  int ${u.fieldName}; int _p${padIdx++}; int _p${padIdx++}; int _p${padIdx++};\n');
						case "vec2": sb.add('  vec2 ${u.fieldName}; vec2 _p${padIdx++};\n');
						case "ivec2" | "bvec2": sb.add('  ivec2 ${u.fieldName}; ivec2 _p${padIdx++};\n');
						case "vec3" | "vec4": sb.add('  vec4 ${u.fieldName};\n');
						case "ivec3" | "ivec4" | "bvec3" | "bvec4": sb.add('  ivec4 ${u.fieldName};\n');
						case "mat2": sb.add('  vec4 ${u.fieldName}[2];\n');
						case "mat3": sb.add('  vec4 ${u.fieldName}[3];\n');
						case "mat4": sb.add('  mat4 ${u.fieldName};\n');
						case _: sb.add('  vec4 ${u.fieldName};\n');
					}
				}
			}
			sb.add("};\n\n");
		}

		for (s in samplers) {
			sb.add('uniform ${s.type} ${s.name}' + (s.isArray ? '[${s.size}]' : "") + ';\n');
		}

		for (s in unit.structs) {
			sb.add("struct " + s.name + " {\n");
			for (f in s.fields) sb.add("  " + f.type + " " + f.name + (f.arraySize > 0 ? '[${f.arraySize}]' : "") + ";\n");
			sb.add("};\n\n");
		}

		if (isVS) {
			for (a in attribs) sb.add('layout(location = ${a.location}) in ${a.type} ${a.name};\n');
			for (vr in varyings) {
				if (hasVar(unit, "varying", vr.name))
					sb.add('out ${vr.type} ${vr.name}' + (vr.arraySize > 0 ? '[${vr.arraySize}]' : "") + ';\n');
			}
		} else {
			for (vr in varyings) {
				if (hasVar(unit, "varying", vr.name))
					sb.add('in ${vr.type} ${vr.name}' + (vr.arraySize > 0 ? '[${vr.arraySize}]' : "") + ';\n');
			}
			sb.add("out vec4 _gl_fragColor;\nvec4 _gl_fc;\n");
		}

		var structUniforms = new Map<String, GVar>();
		for (v in unit.vars) {
			if (v.qual == "uniform" && allStructs.exists(v.type)) structUniforms.set(v.name, v);
			else if (v.qual == "const" || v.qual == "") {
				sb.add((v.qual == "const" ? "const " : "") + v.type + " " + v.name + (v.arraySize > 0 ? '[${v.arraySize}]' : "")
					+ (v.init != null ? " = " + glslExpr(v.init, uniformMap, structUniforms, new Map(), isVS) : "") + ";\n");
			}
		}
		sb.add("\n");

		for (f in unit.funcs) {
			if (f.name == "main") continue;
			var pStrs:Array<String> = [];
			var locals = new Map<String, Bool>();
			for (p in f.params) {
				locals.set(p.name, true);
				var q = p.qual != "" ? p.qual + " " : "";
				pStrs.push(q + p.type + " " + p.name + (p.arraySize > 0 ? '[${p.arraySize}]' : ""));
			}
			sb.add(f.retType + " " + f.name + "(" + pStrs.join(", ") + ")");
			if (f.body == null) sb.add(";\n");
			else {
				sb.add(" {\n");
				for (st in f.body) emitGlslStmt(sb, st, "  ", uniformMap, structUniforms, locals, isVS);
				sb.add("}\n\n");
			}
		}

		sb.add("void main() {\n");
		if (!isVS) {
			sb.add("  _gl_fragColor = vec4(0.0);\n");
			sb.add("  _gl_fc = vec4(gl_FragCoord.x, _gl_fb.z < 0.0 ? (_gl_fb.y - gl_FragCoord.y) : gl_FragCoord.y, gl_FragCoord.z, gl_FragCoord.w);\n");
			sb.add("  if (_gl_sc.z >= 0.0 && (_gl_fc.x < _gl_sc.x || _gl_fc.y < _gl_sc.y || _gl_fc.x >= _gl_sc.x + _gl_sc.z || _gl_fc.y >= _gl_sc.y + _gl_sc.w)) discard;\n");
		}
		var mainFn:Null<GFunc> = null;
		for (f in unit.funcs) if (f.name == "main" && f.body != null) { mainFn = f; break; }
		if (mainFn != null) {
			var locals = new Map<String, Bool>();
			for (st in mainFn.body) emitGlslStmt(sb, st, "  ", uniformMap, structUniforms, locals, isVS);
		}
		if (isVS) {
			sb.add("  gl_Position.x = gl_Position.x * _gl_vp.x + gl_Position.w * _gl_vp.z;\n");
			sb.add("  gl_Position.y = (gl_Position.y * _gl_vp.y + gl_Position.w * _gl_vp.w) * _gl_fb.z;\n");
			sb.add("  gl_Position.z = gl_Position.z * (_gl_dr.y - _gl_dr.x) + gl_Position.w * (_gl_dr.x + _gl_dr.y - 1.0);\n");
		}
		sb.add("}\n");
		return sb.toString();
	}

	static function emitGlslStmt(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			structUniforms:Map<String, GVar>, locals:Map<String, Bool>, isVS:Bool) {
		switch st {
			case SBlock(stmts):
				var sub = locals.copy();
				sb.add(indent + "{\n");
				for (s in stmts) emitGlslStmt(sb, s, indent + "  ", uniformMap, structUniforms, sub, isVS);
				sb.add(indent + "}\n");
			case SVarDecl(isConst, type, items):
				for (it in items) {
					var initStr = it.init != null ? " = " + glslExpr(it.init, uniformMap, structUniforms, locals, isVS) : "";
					locals.set(it.name, true);
					sb.add(indent + (isConst ? "const " : "") + type + " " + it.name + (it.arraySize > 0 ? '[${it.arraySize}]' : "") + initStr + ";\n");
				}
			case SExpr(e): sb.add(indent + glslExpr(e, uniformMap, structUniforms, locals, isVS) + ";\n");
			case SReturn(e): sb.add(indent + (e == null ? "return;\n" : "return " + glslExpr(e, uniformMap, structUniforms, locals, isVS) + ";\n"));
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + glslExpr(cond, uniformMap, structUniforms, locals, isVS) + ") {\n");
				emitGlslBody(sb, tb, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "}\n");
				if (eb != null) {
					sb.add(indent + "else {\n");
					emitGlslBody(sb, eb, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
					sb.add(indent + "}\n");
				}
			case SFor(init, cond, update, body):
				var sub = locals.copy();
				sb.add(indent + "for (");
				if (init != null) switch init {
					case SVarDecl(isConst, type, items):
						sb.add((isConst ? "const " : "") + type + " ");
						for (i in 0...items.length) {
							if (i > 0) sb.add(", ");
							var it = items[i];
							var initStr = it.init != null ? " = " + glslExpr(it.init, uniformMap, structUniforms, sub, isVS) : "";
							sub.set(it.name, true);
							sb.add(it.name + initStr);
						}
					case SExpr(e): sb.add(glslExpr(e, uniformMap, structUniforms, sub, isVS));
					case _:
				}
				sb.add("; ");
				if (cond != null) sb.add(glslExpr(cond, uniformMap, structUniforms, sub, isVS));
				sb.add("; ");
				if (update != null) sb.add(glslExpr(update, uniformMap, structUniforms, sub, isVS));
				sb.add(") {\n");
				emitGlslBody(sb, body, indent + "  ", uniformMap, structUniforms, sub, isVS);
				sb.add(indent + "}\n");
			case SWhile(cond, body):
				sb.add(indent + "while (" + glslExpr(cond, uniformMap, structUniforms, locals, isVS) + ") {\n");
				emitGlslBody(sb, body, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "}\n");
			case SDoWhile(body, cond):
				sb.add(indent + "do {\n");
				emitGlslBody(sb, body, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "} while (" + glslExpr(cond, uniformMap, structUniforms, locals, isVS) + ");\n");
			case SBreak: sb.add(indent + "break;\n");
			case SContinue: sb.add(indent + "continue;\n");
			case SDiscard: sb.add(indent + "discard;\n");
		}
	}

	static function emitGlslBody(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			structUniforms:Map<String, GVar>, locals:Map<String, Bool>, isVS:Bool) {
		switch st {
			case SBlock(stmts): for (s in stmts) emitGlslStmt(sb, s, indent, uniformMap, structUniforms, locals, isVS);
			case _: emitGlslStmt(sb, st, indent, uniformMap, structUniforms, locals, isVS);
		}
	}

	static function glslUniformAccess(u:GlslUniformInfo, idxExpr:Null<String>):String {
		var f = u.fieldName;
		if (idxExpr != null) {
			return switch u.type {
				case "float" | "int": '$f[$idxExpr].x';
				case "bool": '($f[$idxExpr].x != 0)';
				case "vec2" | "ivec2": '$f[$idxExpr].xy';
				case "bvec2": 'bvec2($f[$idxExpr].xy)';
				case "vec3" | "ivec3": '$f[$idxExpr].xyz';
				case "bvec3": 'bvec3($f[$idxExpr].xyz)';
				case "vec4" | "ivec4" | "mat4": '$f[$idxExpr]';
				case "bvec4": 'bvec4($f[$idxExpr])';
				case "mat2": 'mat2($f[($idxExpr)*2].xy, $f[($idxExpr)*2+1].xy)';
				case "mat3": 'mat3($f[($idxExpr)*3].xyz, $f[($idxExpr)*3+1].xyz, $f[($idxExpr)*3+2].xyz)';
				case _: '$f[$idxExpr]';
			};
		}
		return switch u.type {
			case "float" | "int" | "vec2" | "ivec2" | "vec4" | "ivec4" | "mat4": f;
			case "bool": '($f != 0)';
			case "bvec2": 'bvec2($f)';
			case "vec3" | "ivec3": '$f.xyz';
			case "bvec3": 'bvec3($f.xyz)';
			case "bvec4": 'bvec4($f)';
			case "mat2": 'mat2($f[0].xy, $f[1].xy)';
			case "mat3": 'mat3($f[0].xyz, $f[1].xyz, $f[2].xyz)';
			case _: f;
		};
	}

	static function glslExpr(e:GExpr, uniformMap:Map<String, GlslUniformInfo>, structUniforms:Map<String, GVar>,
			locals:Map<String, Bool>, isVS:Bool):String {
		inline function rec(x:GExpr):String return glslExpr(x, uniformMap, structUniforms, locals, isVS);
		switch e {
			case EMember(EIdent(uName), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var u = uniformMap.get(uName + "." + field);
				if (u != null) return glslUniformAccess(u, null);
			case EMember(EIndex(EIdent(uName), EInt(idxStr)), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var u = uniformMap.get('$uName[$idxStr].$field');
				if (u != null) return glslUniformAccess(u, null);
			case EIndex(EIdent(uName), idx) if (!locals.exists(uName) && uniformMap.exists(uName)):
				var u = uniformMap.get(uName);
				if (u.isArray && !u.isSampler) return glslUniformAccess(u, rec(idx));
			case EIndex(EIdent("gl_FragData"), _):
				return "_gl_fragColor";
			case _:
		}
		return switch e {
			case EInt(v): v;
			case EFloat(v): normFloat(v);
			case EBool(v): v ? "true" : "false";
			case EIdent(name):
				if (locals.exists(name)) return name;
				if (!isVS && name == "gl_FragColor") return "_gl_fragColor";
				if (!isVS && name == "gl_FragCoord") return "_gl_fc";
				var u = uniformMap.get(name);
				if (u != null && !u.isSampler) return glslUniformAccess(u, null);
				name;
			case EParen(inner): "(" + rec(inner) + ")";
			case EUnary(op, inner, post): post ? (rec(inner) + op) : (op + rec(inner));
			case EBinary(op, a, b): rec(a) + " " + op + " " + rec(b);
			case ETernary(cond, a, b): "((" + rec(cond) + ") ? (" + rec(a) + ") : (" + rec(b) + "))";
			case EMember(obj, field): rec(obj) + "." + field;
			case EIndex(obj, idx): rec(obj) + "[" + rec(idx) + "]";
			case ECall(callee, args):
				var argStrs = [for (a in args) rec(a)];
				switch callee {
					case "texture2D" | "textureCube": "texture(" + argStrs.join(", ") + ")";
					case "texture2DLod" | "texture2DLodEXT" | "textureCubeLod" | "textureCubeLodEXT": "textureLod(" + argStrs.join(", ") + ")";
					case "texture2DProj": "textureProj(" + argStrs.join(", ") + ")";
					case "smoothstep": "_gl_smoothstep(" + argStrs.join(", ") + ")";
					case _: callee + "(" + argStrs.join(", ") + ")";
				}
		};
	}
	#end

	// =========================================================================
	// HLSL 5.0 Emitter (Windows D3D11)
	// =========================================================================

	#if (!helder.release || helder.os == "windows")
	static function emitHlsl(unit:GlslParsed, attribs:Array<GlslAttribInfo>, varyings:Array<VaryingSlot>,
			varyingMap:Map<String, VaryingSlot>, uniforms:Array<GlslUniformInfo>, uniformMap:Map<String, GlslUniformInfo>,
			samplers:Array<GlslUniformInfo>, allStructs:Map<String, GStruct>, uboSize:Int):String {
		var sb = new StringBuf();
		var isVS = unit.stage == Vertex;

		sb.add("float _gl_mod(float x, float y){return x-y*floor(x/y);}\n");
		sb.add("float2 _gl_mod(float2 x, float2 y){return x-y*floor(x/y);}\n");
		sb.add("float3 _gl_mod(float3 x, float3 y){return x-y*floor(x/y);}\n");
		sb.add("float4 _gl_mod(float4 x, float4 y){return x-y*floor(x/y);}\n");
		sb.add("float2 _gl_mod(float2 x, float y){return x-y*floor(x/y);}\n");
		sb.add("float3 _gl_mod(float3 x, float y){return x-y*floor(x/y);}\n");
		sb.add("float4 _gl_mod(float4 x, float y){return x-y*floor(x/y);}\n");
		sb.add("float _gl_smoothstep(float e0, float e1, float x){float t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float2 _gl_smoothstep(float2 e0, float2 e1, float2 x){float2 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float3 _gl_smoothstep(float3 e0, float3 e1, float3 x){float3 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float4 _gl_smoothstep(float4 e0, float4 e1, float4 x){float4 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float2 _gl_smoothstep(float e0, float e1, float2 x){float2 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float3 _gl_smoothstep(float e0, float e1, float3 x){float3 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n");
		sb.add("float4 _gl_smoothstep(float e0, float e1, float4 x){float4 t=saturate((x-e0)/(e1-e0));return t*t*(3.0-2.0*t);}\n\n");

		sb.add("cbuffer _cb_gl : register(b1) {\n  float4 _gl_vp;\n  float4 _gl_fb;\n  float4 _gl_sc;\n  float4 _gl_dr;\n};\n\n");
		if (uboSize > 0) {
			sb.add("cbuffer _cb_user : register(b0) {\n");
			var padIdx = 0;
			for (u in uniforms) {
				if (u.isSampler) continue;
				if (u.isArray) {
					switch u.type {
						case "mat4": sb.add('  column_major float4x4 ${u.fieldName}[${u.size}];\n');
						case "mat3": sb.add('  float4 ${u.fieldName}[${u.size * 3}];\n');
						case "mat2": sb.add('  float4 ${u.fieldName}[${u.size * 2}];\n');
						case "int" | "ivec2" | "ivec3" | "ivec4" | "bool" | "bvec2" | "bvec3" | "bvec4":
							sb.add('  int4 ${u.fieldName}[${u.size}];\n');
						case _: sb.add('  float4 ${u.fieldName}[${u.size}];\n');
					}
				} else {
					switch u.type {
						case "float": sb.add('  float ${u.fieldName}; float _p${padIdx++}; float _p${padIdx++}; float _p${padIdx++};\n');
						case "int" | "bool": sb.add('  int ${u.fieldName}; int _p${padIdx++}; int _p${padIdx++}; int _p${padIdx++};\n');
						case "vec2": sb.add('  float2 ${u.fieldName}; float2 _p${padIdx++};\n');
						case "ivec2" | "bvec2": sb.add('  int2 ${u.fieldName}; int2 _p${padIdx++};\n');
						case "vec3" | "vec4": sb.add('  float4 ${u.fieldName};\n');
						case "ivec3" | "ivec4" | "bvec3" | "bvec4": sb.add('  int4 ${u.fieldName};\n');
						case "mat2": sb.add('  float4 ${u.fieldName}[2];\n');
						case "mat3": sb.add('  float4 ${u.fieldName}[3];\n');
						case "mat4": sb.add('  column_major float4x4 ${u.fieldName};\n');
						case _: sb.add('  float4 ${u.fieldName};\n');
					}
				}
			}
			sb.add("};\n\n");
		}
		for (s in samplers) {
			var tt = s.type == "samplerCube" ? "TextureCube" : "Texture2D";
			sb.add('$tt ${s.name} : register(t${s.samplerSlot});\nSamplerState _s_${s.name} : register(s${s.samplerSlot});\n');
		}
		for (s in unit.structs) {
			sb.add("struct " + s.name + " {\n");
			for (f in s.fields) sb.add("  " + hlslType(f.type) + " " + f.name + (f.arraySize > 0 ? '[${f.arraySize}]' : "") + ";\n");
			sb.add("};\n\n");
		}

		// Static globals for attributes/varyings/builtins so helpers share them
		var structUniforms = new Map<String, GVar>();
		for (v in unit.vars) {
			if (v.qual == "uniform" && allStructs.exists(v.type)) structUniforms.set(v.name, v);
			else if (v.qual == "const") {
				sb.add("static const " + hlslType(v.type) + " " + v.name + (v.arraySize > 0 ? '[${v.arraySize}]' : "")
					+ (v.init != null ? " = " + hlslExpr(v.init, uniformMap, structUniforms, new Map(), isVS) : "") + ";\n");
			} else if (v.qual == "") {
				sb.add("static " + hlslType(v.type) + " " + v.name + (v.arraySize > 0 ? '[${v.arraySize}]' : "") + ";\n");
			}
		}
		if (isVS) {
			sb.add("static float4 gl_Position;\nstatic float gl_PointSize;\n");
			for (a in attribs) sb.add('static ${hlslType(a.type)} ${a.name};\n');
		} else {
			sb.add("static float4 gl_FragColor;\nstatic float4 gl_FragCoord;\nstatic bool gl_FrontFacing;\nstatic float2 gl_PointCoord;\n");
		}
		for (vr in varyings) {
			if (hasVar(unit, "varying", vr.name))
				sb.add('static ${hlslType(vr.type)} ${vr.name}' + (vr.arraySize > 0 ? '[${vr.arraySize}]' : "") + ';\n');
		}

		if (isVS && attribs.length > 0) {
			sb.add("struct _VIn {\n");
			for (a in attribs) {
				if (a.type == "mat2" || a.type == "mat3" || a.type == "mat4") {
					var cols = attribSlotCount(a.type);
					for (c in 0...cols) sb.add('  float$cols _a_${a.name}_$c : TEXCOORD${a.location + c};\n');
				} else {
					sb.add('  ${hlslType(a.type)} _a_${a.name} : TEXCOORD${a.location};\n');
				}
			}
			sb.add("};\n\n");
		}
		sb.add("struct _VOut {\n  float4 _pos : SV_Position;\n");
		for (vr in varyings) {
			if (vr.arraySize > 0) {
				for (i in 0...vr.arraySize) sb.add('  ${hlslType(vr.type)} _v_${vr.loc + i} : TEXCOORD${vr.loc + i};\n');
			} else if (vr.type == "mat2" || vr.type == "mat3" || vr.type == "mat4") {
				var cols = attribSlotCount(vr.type);
				for (c in 0...cols) sb.add('  float$cols _v_${vr.loc + c} : TEXCOORD${vr.loc + c};\n');
			} else {
				sb.add('  ${hlslType(vr.type)} _v_${vr.loc} : TEXCOORD${vr.loc};\n');
			}
		}
		sb.add("};\n\n");

		for (f in unit.funcs) {
			if (f.name == "main") continue;
			var pStrs:Array<String> = [];
			var locals = new Map<String, Bool>();
			for (p in f.params) {
				locals.set(p.name, true);
				var q = p.qual == "out" || p.qual == "inout" ? p.qual + " " : "";
				pStrs.push(q + hlslType(p.type) + " " + p.name + (p.arraySize > 0 ? '[${p.arraySize}]' : ""));
			}
			sb.add(hlslType(f.retType) + " " + f.name + "(" + pStrs.join(", ") + ")");
			if (f.body == null) sb.add(";\n");
			else {
				sb.add(" {\n");
				for (st in f.body) emitHlslStmt(sb, st, "  ", uniformMap, structUniforms, locals, isVS);
				sb.add("}\n\n");
			}
		}

		if (isVS) {
			sb.add("_VOut main(" + (attribs.length > 0 ? "_VIn _in" : "") + ") {\n  gl_Position = float4(0,0,0,1); gl_PointSize = 1.0;\n");
			for (a in attribs) {
				if (a.type == "mat2") sb.add('  ${a.name} = transpose(float2x2(_in._a_${a.name}_0, _in._a_${a.name}_1));\n');
				else if (a.type == "mat3") sb.add('  ${a.name} = transpose(float3x3(_in._a_${a.name}_0, _in._a_${a.name}_1, _in._a_${a.name}_2));\n');
				else if (a.type == "mat4") sb.add('  ${a.name} = transpose(float4x4(_in._a_${a.name}_0, _in._a_${a.name}_1, _in._a_${a.name}_2, _in._a_${a.name}_3));\n');
				else sb.add('  ${a.name} = _in._a_${a.name};\n');
			}
		} else {
			sb.add("float4 main(_VOut _in, bool _ff : SV_IsFrontFace) : SV_Target0 {\n  gl_FragColor = float4(0,0,0,0); gl_FrontFacing = _ff; gl_PointCoord = float2(0,0);\n");
			sb.add("  gl_FragCoord = float4(_in._pos.x, _gl_fb.z > 0.0 ? (_gl_fb.y - _in._pos.y) : _in._pos.y, _in._pos.z, _in._pos.w);\n");
			sb.add("  if (_gl_sc.z >= 0.0 && (gl_FragCoord.x < _gl_sc.x || gl_FragCoord.y < _gl_sc.y || gl_FragCoord.x >= _gl_sc.x + _gl_sc.z || gl_FragCoord.y >= _gl_sc.y + _gl_sc.w)) discard;\n");
			for (vr in varyings) {
				if (!hasVar(unit, "varying", vr.name)) continue;
				if (vr.arraySize > 0) for (i in 0...vr.arraySize) sb.add('  ${vr.name}[$i] = _in._v_${vr.loc + i};\n');
				else sb.add('  ${vr.name} = _in._v_${vr.loc};\n');
			}
		}
		var mainFn:Null<GFunc> = null;
		for (f in unit.funcs) if (f.name == "main" && f.body != null) { mainFn = f; break; }
		if (mainFn != null) {
			var locals = new Map<String, Bool>();
			for (st in mainFn.body) emitHlslStmt(sb, st, "  ", uniformMap, structUniforms, locals, isVS);
		}
		if (isVS) {
			sb.add("  _VOut _out;\n  float4 _p = gl_Position;\n");
			sb.add("  _p.x = _p.x * _gl_vp.x + _p.w * _gl_vp.z;\n");
			sb.add("  _p.y = (_p.y * _gl_vp.y + _p.w * _gl_vp.w) * _gl_fb.z;\n");
			sb.add("  _p.z = _p.z * (0.5 * (_gl_dr.y - _gl_dr.x)) + _p.w * (0.5 * (_gl_dr.x + _gl_dr.y));\n");
			sb.add("  _out._pos = _p;\n");
			for (vr in varyings) {
				var has = hasVar(unit, "varying", vr.name);
				if (vr.arraySize > 0) for (i in 0...vr.arraySize) sb.add('  _out._v_${vr.loc + i} = ' + (has ? '${vr.name}[$i]' : '0') + ';\n');
				else sb.add('  _out._v_${vr.loc} = ' + (has ? vr.name : '0') + ';\n');
			}
			sb.add("  return _out;\n}\n");
		} else {
			sb.add("  return gl_FragColor;\n}\n");
		}
		return sb.toString();
	}

	static function emitHlslStmt(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			structUniforms:Map<String, GVar>, locals:Map<String, Bool>, isVS:Bool) {
		switch st {
			case SBlock(stmts):
				var sub = locals.copy();
				sb.add(indent + "{\n");
				for (s in stmts) emitHlslStmt(sb, s, indent + "  ", uniformMap, structUniforms, sub, isVS);
				sb.add(indent + "}\n");
			case SVarDecl(isConst, type, items):
				for (it in items) {
					var initStr = it.init != null ? " = " + hlslExpr(it.init, uniformMap, structUniforms, locals, isVS) : "";
					locals.set(it.name, true);
					sb.add(indent + (isConst ? "const " : "") + hlslType(type) + " " + it.name + (it.arraySize > 0 ? '[${it.arraySize}]' : "") + initStr + ";\n");
				}
			case SExpr(e): sb.add(indent + hlslExpr(e, uniformMap, structUniforms, locals, isVS) + ";\n");
			case SReturn(e): sb.add(indent + (e == null ? "return;\n" : "return " + hlslExpr(e, uniformMap, structUniforms, locals, isVS) + ";\n"));
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + hlslExpr(cond, uniformMap, structUniforms, locals, isVS) + ") {\n");
				emitHlslBody(sb, tb, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "}\n");
				if (eb != null) {
					sb.add(indent + "else {\n");
					emitHlslBody(sb, eb, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
					sb.add(indent + "}\n");
				}
			case SFor(init, cond, update, body):
				var sub = locals.copy();
				sb.add(indent + "for (");
				if (init != null) switch init {
					case SVarDecl(isConst, type, items):
						sb.add((isConst ? "const " : "") + hlslType(type) + " ");
						for (i in 0...items.length) {
							if (i > 0) sb.add(", ");
							var it = items[i];
							var initStr = it.init != null ? " = " + hlslExpr(it.init, uniformMap, structUniforms, sub, isVS) : "";
							sub.set(it.name, true);
							sb.add(it.name + initStr);
						}
					case SExpr(e): sb.add(hlslExpr(e, uniformMap, structUniforms, sub, isVS));
					case _:
				}
				sb.add("; ");
				if (cond != null) sb.add(hlslExpr(cond, uniformMap, structUniforms, sub, isVS));
				sb.add("; ");
				if (update != null) sb.add(hlslExpr(update, uniformMap, structUniforms, sub, isVS));
				sb.add(") {\n");
				emitHlslBody(sb, body, indent + "  ", uniformMap, structUniforms, sub, isVS);
				sb.add(indent + "}\n");
			case SWhile(cond, body):
				sb.add(indent + "while (" + hlslExpr(cond, uniformMap, structUniforms, locals, isVS) + ") {\n");
				emitHlslBody(sb, body, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "}\n");
			case SDoWhile(body, cond):
				sb.add(indent + "do {\n");
				emitHlslBody(sb, body, indent + "  ", uniformMap, structUniforms, locals.copy(), isVS);
				sb.add(indent + "} while (" + hlslExpr(cond, uniformMap, structUniforms, locals, isVS) + ");\n");
			case SBreak: sb.add(indent + "break;\n");
			case SContinue: sb.add(indent + "continue;\n");
			case SDiscard: sb.add(indent + "discard;\n");
		}
	}

	static function emitHlslBody(sb:StringBuf, st:GStmt, indent:String, uniformMap:Map<String, GlslUniformInfo>,
			structUniforms:Map<String, GVar>, locals:Map<String, Bool>, isVS:Bool) {
		switch st {
			case SBlock(stmts): for (s in stmts) emitHlslStmt(sb, s, indent, uniformMap, structUniforms, locals, isVS);
			case _: emitHlslStmt(sb, st, indent, uniformMap, structUniforms, locals, isVS);
		}
	}

	static function hlslUniformAccess(u:GlslUniformInfo, idxExpr:Null<String>):String {
		var f = u.fieldName;
		if (idxExpr != null) {
			return switch u.type {
				case "float" | "int": '$f[$idxExpr].x';
				case "bool": '($f[$idxExpr].x != 0)';
				case "vec2" | "ivec2": '$f[$idxExpr].xy';
				case "vec3" | "ivec3": '$f[$idxExpr].xyz';
				case "vec4" | "ivec4" | "mat4": '$f[$idxExpr]';
				case "mat2": 'transpose(float2x2($f[($idxExpr)*2].xy, $f[($idxExpr)*2+1].xy))';
				case "mat3": 'transpose(float3x3($f[($idxExpr)*3].xyz, $f[($idxExpr)*3+1].xyz, $f[($idxExpr)*3+2].xyz))';
				case _: '$f[$idxExpr]';
			};
		}
		return switch u.type {
			case "float" | "int" | "vec2" | "ivec2" | "vec4" | "ivec4" | "mat4": f;
			case "bool": '($f != 0)';
			case "vec3" | "ivec3": '$f.xyz';
			case "mat2": 'transpose(float2x2($f[0].xy, $f[1].xy))';
			case "mat3": 'transpose(float3x3($f[0].xyz, $f[1].xyz, $f[2].xyz))';
			case _: f;
		};
	}

	static function hlslExpr(e:GExpr, uniformMap:Map<String, GlslUniformInfo>, structUniforms:Map<String, GVar>,
			locals:Map<String, Bool>, isVS:Bool):String {
		inline function rec(x:GExpr):String return hlslExpr(x, uniformMap, structUniforms, locals, isVS);
		switch e {
			case EMember(EIdent(uName), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var u = uniformMap.get(uName + "." + field);
				if (u != null) return hlslUniformAccess(u, null);
			case EMember(EIndex(EIdent(uName), EInt(idxStr)), field) if (!locals.exists(uName) && structUniforms.exists(uName)):
				var u = uniformMap.get('$uName[$idxStr].$field');
				if (u != null) return hlslUniformAccess(u, null);
			case EIndex(EIdent(uName), idx) if (!locals.exists(uName) && uniformMap.exists(uName)):
				var u = uniformMap.get(uName);
				if (u.isArray && !u.isSampler) return hlslUniformAccess(u, rec(idx));
			case EIndex(EIdent("gl_FragData"), _):
				return "gl_FragColor";
			case _:
		}
		return switch e {
			case EInt(v): v;
			case EFloat(v): normFloat(v);
			case EBool(v): v ? "true" : "false";
			case EIdent(name):
				if (locals.exists(name)) return name;
				var u = uniformMap.get(name);
				if (u != null && !u.isSampler) return hlslUniformAccess(u, null);
				name;
			case EParen(inner): "(" + rec(inner) + ")";
			case EUnary(op, inner, post): post ? (rec(inner) + op) : (op + rec(inner));
			case EBinary(op, a, b):
				if (op == "*" && (isMatExpr(a, uniformMap) || isMatExpr(b, uniformMap))) "mul(" + rec(a) + ", " + rec(b) + ")";
				else rec(a) + " " + op + " " + rec(b);
			case ETernary(cond, a, b): "((" + rec(cond) + ") ? (" + rec(a) + ") : (" + rec(b) + "))";
			case EMember(obj, field): rec(obj) + "." + field;
			case EIndex(obj, idx): rec(obj) + "[" + rec(idx) + "]";
			case ECall(callee, args):
				var argStrs = [for (a in args) rec(a)];
				switch callee {
					case "texture2D" | "textureCube" if (args.length >= 2):
						var sName = switch args[0] { case EIdent(n): n; case _: "_tex0"; };
						if (args.length >= 3) '$sName.SampleBias(_s_$sName, ${argStrs[1]}, ${argStrs[2]})'
						else '$sName.Sample(_s_$sName, ${argStrs[1]})';
					case "texture2DLod" | "texture2DLodEXT" | "textureCubeLod" | "textureCubeLodEXT" if (args.length >= 3):
						var sName = switch args[0] { case EIdent(n): n; case _: "_tex0"; };
						'$sName.SampleLevel(_s_$sName, ${argStrs[1]}, ${argStrs[2]})';
					case "mix": "lerp(" + argStrs.join(", ") + ")";
					case "fract": "frac(" + argStrs.join(", ") + ")";
					case "mod": "_gl_mod(" + argStrs.join(", ") + ")";
					case "pow": "_gl_pow(" + argStrs.join(", ") + ")";
					case "smoothstep": "_gl_smoothstep(" + argStrs.join(", ") + ")";
					case "inversesqrt": "rsqrt(" + argStrs.join(", ") + ")";
					case "atan" if (args.length == 2): "atan2(" + argStrs[0] + ", " + argStrs[1] + ")";
					case "dFdx": "ddx(" + argStrs.join(", ") + ")";
					case "dFdy": "ddy(" + argStrs.join(", ") + ")";
					case "vec2" if (args.length == 1): "((float2)(" + argStrs[0] + "))";
					case "vec3" if (args.length == 1): "((float3)(" + argStrs[0] + "))";
					case "vec4" if (args.length == 1): "((float4)(" + argStrs[0] + "))";
					case _: hlslType(callee) + "(" + argStrs.join(", ") + ")";
				}
		};
	}

	static function isMatExpr(e:GExpr, uniformMap:Map<String, GlslUniformInfo>):Bool
		return switch e {
			case EIdent(n):
				var u = uniformMap.get(n);
				u != null && (u.type == "mat2" || u.type == "mat3" || u.type == "mat4");
			case ECall("mat2" | "mat3" | "mat4", _): true;
			case _: false;
		};

	static function hlslType(t:String):String
		return switch t {
			case "vec2": "float2";
			case "vec3": "float3";
			case "vec4": "float4";
			case "ivec2": "int2";
			case "ivec3": "int3";
			case "ivec4": "int4";
			case "bvec2": "bool2";
			case "bvec3": "bool3";
			case "bvec4": "bool4";
			case "mat2": "float2x2";
			case "mat3": "float3x3";
			case "mat4": "float4x4";
			case _: t;
		};
	#end

	// =========================================================================
	// AST Helpers
	// =========================================================================

	static function hasVar(unit:GlslParsed, qual:String, name:String):Bool {
		for (v in unit.vars) if (v.qual == qual && v.name == name) return true;
		return false;
	}

	static function isSwizzle(s:String):Bool {
		if (s.length == 0 || s.length > 4) return false;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c != "x".code && c != "y".code && c != "z".code && c != "w".code
				&& c != "r".code && c != "g".code && c != "b".code && c != "a".code
				&& c != "s".code && c != "t".code && c != "p".code && c != "q".code) return false;
		}
		return true;
	}

	static function usesIdent(unit:GlslParsed, name:String):Bool {
		for (f in unit.funcs) {
			if (f.body != null && stmtsUseIdent(f.body, name)) return true;
		}
		return false;
	}

	static function stmtsUseIdent(stmts:Array<GStmt>, name:String):Bool {
		for (s in stmts) if (stmtUsesIdent(s, name)) return true;
		return false;
	}

	static function stmtUsesIdent(st:GStmt, name:String):Bool {
		return switch st {
			case SBlock(ss): stmtsUseIdent(ss, name);
			case SVarDecl(_, _, items):
				for (it in items) if (it.init != null && exprUsesIdent(it.init, name)) return true;
				false;
			case SExpr(e): exprUsesIdent(e, name);
			case SReturn(e): e != null && exprUsesIdent(e, name);
			case SIf(c, t, e): exprUsesIdent(c, name) || stmtUsesIdent(t, name) || (e != null && stmtUsesIdent(e, name));
			case SFor(i, c, u, b): (i != null && stmtUsesIdent(i, name)) || (c != null && exprUsesIdent(c, name)) || (u != null && exprUsesIdent(u, name)) || stmtUsesIdent(b, name);
			case SWhile(c, b) | SDoWhile(b, c): exprUsesIdent(c, name) || stmtUsesIdent(b, name);
			case SBreak | SContinue | SDiscard: false;
		};
	}

	static function exprUsesIdent(e:GExpr, name:String):Bool {
		return switch e {
			case EIdent(n): n == name;
			case EParen(x) | EUnary(_, x, _): exprUsesIdent(x, name);
			case EMember(o, _): exprUsesIdent(o, name);
			case EIndex(o, i): exprUsesIdent(o, name) || exprUsesIdent(i, name);
			case EBinary(_, a, b): exprUsesIdent(a, name) || exprUsesIdent(b, name);
			case ETernary(c, a, b): exprUsesIdent(c, name) || exprUsesIdent(a, name) || exprUsesIdent(b, name);
			case ECall(_, args):
				for (a in args) if (exprUsesIdent(a, name)) return true;
				false;
			case _: false;
		};
	}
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
			case TInt: Std.parseInt(t.text) ?? 0;
			case TFloat: Std.int(Std.parseFloat(t.text));
			case TIdent: t.text == "true" ? 1 : 0;
			case _: 0;
		};
	}
}

// =========================================================================
// Recursive-descent GLSL ES 1.00 Parser
// =========================================================================

private class GParser {
	final toks:Array<GTok>;
	var pos = 0;

	public final structs:Array<GStruct> = [];
	public final vars:Array<GVar> = [];
	public final funcs:Array<GFunc> = [];
	public final constInts = new Map<String, Int>();
	final typeNames = new Map<String, Bool>();

	public function new(toks:Array<GTok>) {
		this.toks = toks;
		for (t in "void float int bool vec2 vec3 vec4 ivec2 ivec3 ivec4 bvec2 bvec3 bvec4 mat2 mat3 mat4 sampler2D samplerCube".split(" ")) {
			typeNames.set(t, true);
		}
	}

	inline function cur():GTok return toks[pos < toks.length ? pos : toks.length - 1];
	inline function peek(off = 1):GTok return toks[pos + off < toks.length ? pos + off : toks.length - 1];
	inline function adv():GTok return toks[pos < toks.length - 1 ? pos++ : pos];
	inline function is(s:String):Bool return cur().text == s && cur().kind != TEof;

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
				eat(";");
				continue;
			}
			// Optional invariant / storage / precision qualifiers
			eat("invariant");
			var qual = "";
			if (is("attribute") || is("varying") || is("uniform") || is("const")) qual = adv().text;
			skipPrecision();

			if (is("struct")) {
				var stName = parseStruct();
				if (eat(";")) continue;
				// struct Name { ... } varName;
				parseTopVarList(qual, stName);
				continue;
			}

			var typeName = adv().text;
			// Optional array-on-type syntax: vec4[4] name;
			var typeArr = parseArrayBrackets();
			var name = adv().text;

			if (is("(")) {
				parseFunc(typeName, name);
			} else {
				parseTopVarTail(qual, typeName, name, typeArr);
			}
		}
	}

	function parseStruct():String {
		expect("struct");
		var name = adv().text;
		typeNames.set(name, true);
		if (!eat("{")) return name; // `struct Name varName;`
		var fields:Array<GField> = [];
		while (!is("}") && cur().kind != TEof) {
			skipPrecision();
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
		structs.push({name: name, fields: fields});
		return name;
	}

	function parseTopVarList(qual:String, typeName:String) {
		var name = adv().text;
		parseTopVarTail(qual, typeName, name, 0);
	}

	function parseTopVarTail(qual:String, typeName:String, firstName:String, typeArr:Int) {
		var name = firstName;
		while (true) {
			var arr = parseArrayBrackets();
			if (arr == 0) arr = typeArr;
			var init:Null<GExpr> = null;
			if (eat("=")) init = parseAssignExpr();
			if (qual == "const" && typeName == "int" && init != null) {
				var v = evalConstInt(init);
				if (v != null) constInts.set(name, v);
			}
			vars.push({qual: qual, type: typeName, name: name, arraySize: arr, init: init});
			if (!eat(",")) break;
			name = adv().text;
		}
		expect(";");
	}

	function parseArrayBrackets():Int {
		if (!eat("[")) return 0;
		var sz = 0;
		if (!is("]")) {
			var e = parseAssignExpr();
			sz = evalConstInt(e) ?? 1;
		}
		expect("]");
		return sz;
	}

	function evalConstInt(e:GExpr):Null<Int> {
		return switch e {
			case EInt(v): Std.parseInt(v);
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
					if (is("const")) { qual = adv().text; }
					if (is("in") || is("out") || is("inout")) { qual = adv().text; }
					skipPrecision();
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
			var k = off + 2;
			while (peek(k).kind != TEof && peek(k).text != "]") k++;
			return peek(k + 1).kind == TIdent;
		}
		return after.kind == TIdent;
	}

	function parseStmt():GStmt {
		if (is("{")) return SBlock(parseBlock());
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
		if (t == "=" || t == "+=" || t == "-=" || t == "*=" || t == "/=" || t == "%=") {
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
			var b = parseTernary();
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
		var e = parseEquality();
		while (eat("&&")) e = EBinary("&&", e, parseEquality());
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
		var e = parseAdditive();
		while (is("<") || is("<=") || is(">") || is(">=")) {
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
		if (t == "+" || t == "-" || t == "!" || t == "++" || t == "--") {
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
		if (t.kind == TFloat) { adv(); return EFloat(t.text); }
		if (t.kind == TIdent) {
			adv();
			if (t.text == "true") return EBool(true);
			if (t.text == "false") return EBool(false);
			if (eat("(")) {
				var args:Array<GExpr> = [];
				if (!is(")")) {
					while (!is(")") && cur().kind != TEof) {
						args.push(parseAssignExpr());
						if (!eat(",")) break;
					}
				}
				expect(")");
				return ECall(t.text, args);
			}
			return EIdent(t.text);
		}
		throw 'GLSL unexpected token "${t.text}"';
	}
}
