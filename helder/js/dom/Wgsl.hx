package helder.js.dom;

import helder.gfx.ShaderBinding;
import helder.gfx.ShaderCode;
import helder.gfx.Stage;

@:structInit
class WgslBinding {
	public final group:Int;
	public final binding:Int;
	public final slot:Int;
	public final name:String;
	public final kind:BindingKind;
	public final isTexSampler:Bool;
	public final isSamplerOnly:Bool;
}

@:structInit
class WgslResult {
	public final code:ShaderCode;
	public final bindings:Array<WgslBinding>;
	public final entryPoint:String;
	public final workgroupSize:Array<Int>;
	public final stage:Stage;
}

@:structInit
private class WAttr {
	public final name:String;
	public final args:Array<String>;
}

@:structInit
private class WField {
	public final attrs:Array<WAttr>;
	public final name:String;
	public final type:WType;
}

@:structInit
private class WStruct {
	public final name:String;
	public final fields:Array<WField>;
}

@:structInit
private class WGlobalVar {
	public final attrs:Array<WAttr>;
	public final space:String; // "uniform", "storage", "private", "workgroup", "" (handle)
	public final access:String; // "read", "read_write", ""
	public final name:String;
	public final type:WType;
	public final init:Null<WExpr>;
	public final isConst:Bool;
}

@:structInit
private class WParam {
	public final attrs:Array<WAttr>;
	public final name:String;
	public final type:WType;
}

@:structInit
private class WFunc {
	public final attrs:Array<WAttr>;
	public final name:String;
	public final params:Array<WParam>;
	public final retAttrs:Array<WAttr>;
	public final retType:Null<WType>;
	public final body:Array<WStmt>;
}

@:structInit
private class WType {
	public final name:String;
	public final args:Array<WType>;
	public final size:Int; // for array<T, N>, -1 if unsized
}

private enum WStmt {
	SBlock(stmts:Array<WStmt>);
	SVar(name:String, type:Null<WType>, init:Null<WExpr>, isLet:Bool);
	SAssign(lhs:WExpr, op:String, rhs:WExpr);
	SExpr(e:WExpr);
	SReturn(e:Null<WExpr>);
	SIf(cond:WExpr, thenBranch:WStmt, elseBranch:Null<WStmt>);
	SFor(init:Null<WStmt>, cond:Null<WExpr>, update:Null<WStmt>, body:WStmt);
	SWhile(cond:WExpr, body:WStmt);
	SLoop(body:WStmt);
	SBreak;
	SContinue;
	SDiscard;
}

private enum WExpr {
	EInt(v:String);
	EFloat(v:String);
	EBool(v:Bool);
	EIdent(name:String);
	ECall(callee:String, typeArgs:Array<WType>, arraySize:Int, args:Array<WExpr>);
	EMember(obj:WExpr, field:String);
	EIndex(obj:WExpr, index:WExpr);
	EUnary(op:String, e:WExpr);
	EBinary(op:String, a:WExpr, b:WExpr);
	EParen(e:WExpr);
}

private enum TokKind {
	TIdent;
	TNumber;
	TSym;
	TEof;
}

@:structInit
private class Tok {
	public final kind:TokKind;
	public final text:String;
}

// Pragmatic WGSL -> MSL / GLSL / HLSL translator for WebGPU shaders on helder/gfx.
class Wgsl {
	public static function translate(source:String, stage:Stage, ?entryPoint:String):WgslResult {
		var p = new Parser(lex(source));
		p.parseModule();

		var targetFn:Null<WFunc> = null;
		var stageAttr = switch stage {
			case Vertex: "vertex";
			case Fragment: "fragment";
			case Compute: "compute";
		};
		for (f in p.funcs) {
			if (hasAttr(f.attrs, stageAttr)) {
				if (entryPoint == null || entryPoint == "" || f.name == entryPoint) {
					targetFn = f;
					break;
				}
			}
		}
		if (targetFn == null) {
			throw 'WGSL: no @$stageAttr entry point' + (entryPoint != null ? ' "$entryPoint"' : "") + " found";
		}

		var wgSize = [1, 1, 1];
		var wga = getAttr(targetFn.attrs, "workgroup_size");
		if (wga != null) {
			if (wga.args.length >= 1) wgSize[0] = parseIntOr(wga.args[0], 1);
			if (wga.args.length >= 2) wgSize[1] = parseIntOr(wga.args[1], 1);
			if (wga.args.length >= 3) wgSize[2] = parseIntOr(wga.args[2], 1);
		}

		// Assign deterministic helder.gfx slots for bindings
		var bindings:Array<WgslBinding> = [];
		var gfxBindings:Array<ShaderBinding> = [];
		var bufSlot = 0;
		var texSlot = 0;
		var sampSlot = 0;
		var storageIndex = 0;
		var varSlots = new Map<String, Int>();
		var varKinds = new Map<String, BindingKind>();

		for (gv in p.globals) {
			var ga = getAttr(gv.attrs, "group");
			var ba = getAttr(gv.attrs, "binding");
			if (ga == null || ba == null) continue;
			var group = parseIntOr(ga.args[0], 0);
			var binding = parseIntOr(ba.args[0], 0);
			if (gv.space == "uniform") {
				var slot = bufSlot++;
				varSlots.set(gv.name, slot);
				varKinds.set(gv.name, Uniform);
				bindings.push({group: group, binding: binding, slot: slot, name: gv.name, kind: Uniform, isTexSampler: false, isSamplerOnly: false});
				gfxBindings.push({name: "_ub_" + gv.name, slot: slot, kind: Uniform});
			} else if (gv.space == "storage") {
				var slot = bufSlot++;
				var kind:BindingKind = gv.access == "read_write" ? StorageWrite : Storage;
				varSlots.set(gv.name, slot);
				varKinds.set(gv.name, kind);
				bindings.push({group: group, binding: binding, slot: slot, name: gv.name, kind: kind, isTexSampler: false, isSamplerOnly: false});
				gfxBindings.push({name: gv.name, slot: slot, kind: kind, index: storageIndex++});
			} else if (gv.type.name == "texture_2d" || gv.type.name == "texture_cube" || gv.type.name == "texture_2d_array") {
				var slot = texSlot++;
				varSlots.set(gv.name, slot);
				varKinds.set(gv.name, Texture);
				bindings.push({group: group, binding: binding, slot: slot, name: gv.name, kind: Texture, isTexSampler: true, isSamplerOnly: false});
				gfxBindings.push({name: gv.name, slot: slot, kind: Texture});
			} else if (gv.type.name == "sampler" || gv.type.name == "sampler_comparison") {
				var slot = sampSlot++;
				varSlots.set(gv.name, slot);
				bindings.push({group: group, binding: binding, slot: slot, name: gv.name, kind: Texture, isTexSampler: false, isSamplerOnly: true});
			}
		}

		var structMap = new Map<String, WStruct>();
		for (s in p.structs) structMap.set(s.name, s);

		var msl = emitMsl(p.structs, structMap, p.globals, p.funcs, targetFn, stage, varSlots);
		// (a release for macOS draws with Metal alone)
		#if (helder.release && helder.os == "macos")
		var glsl = null, hlsl = null;
		#else
		var glsl = emitGlsl(p.structs, structMap, p.globals, p.funcs, targetFn, stage, varSlots, wgSize);
		var hlsl = emitHlsl(p.structs, structMap, p.globals, p.funcs, targetFn, stage, varSlots, wgSize);
		#end

		var code:ShaderCode = {
			msl: msl,
			glsl: glsl,
			hlsl: hlsl,
			wgsl: source,
			bindings: gfxBindings,
			workgroupSize: stage == Compute ? wgSize : null
		};
		return {
			code: code,
			bindings: bindings,
			entryPoint: targetFn.name,
			workgroupSize: wgSize,
			stage: stage
		};
	}

	static function hasAttr(attrs:Array<WAttr>, name:String):Bool {
		for (a in attrs) if (a.name == name) return true;
		return false;
	}

	static function getAttr(attrs:Array<WAttr>, name:String):Null<WAttr> {
		for (a in attrs) if (a.name == name) return a;
		return null;
	}

	static function parseIntOr(s:Null<String>, def:Int):Int {
		if (s == null) return def;
		var v = Std.parseInt(s);
		return v == null ? def : v;
	}

	// ---- Lexer ----

	static function lex(src:String):Array<Tok> {
		var out:Array<Tok> = [];
		var i = 0, n = src.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(src, i);
			// whitespace
			if (c == 32 || c == 9 || c == 10 || c == 13) {
				i++;
				continue;
			}
			// line comment
			if (c == 47 && i + 1 < n && StringTools.fastCodeAt(src, i + 1) == 47) {
				i += 2;
				while (i < n && StringTools.fastCodeAt(src, i) != 10) i++;
				continue;
			}
			// block comment (nested in WGSL)
			if (c == 47 && i + 1 < n && StringTools.fastCodeAt(src, i + 1) == 42) {
				i += 2;
				var depth = 1;
				while (i < n && depth > 0) {
					var c0 = StringTools.fastCodeAt(src, i);
					var c1 = i + 1 < n ? StringTools.fastCodeAt(src, i + 1) : 0;
					if (c0 == 47 && c1 == 42) { depth++; i += 2; }
					else if (c0 == 42 && c1 == 47) { depth--; i += 2; }
					else i++;
				}
				continue;
			}
			// ident
			if (isIdentStart(c)) {
				var start = i++;
				while (i < n && isIdentPart(StringTools.fastCodeAt(src, i))) i++;
				out.push({kind: TIdent, text: src.substring(start, i)});
				continue;
			}
			// number (int / float / hex)
			if ((c >= 48 && c <= 57) || (c == 46 && i + 1 < n && StringTools.fastCodeAt(src, i + 1) >= 48 && StringTools.fastCodeAt(src, i + 1) <= 57)) {
				var start = i;
				if (c == 48 && i + 1 < n && (StringTools.fastCodeAt(src, i + 1) == 120 || StringTools.fastCodeAt(src, i + 1) == 88)) {
					i += 2;
					while (i < n && isHex(StringTools.fastCodeAt(src, i))) i++;
				} else {
					while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					if (i < n && StringTools.fastCodeAt(src, i) == 46) {
						i++;
						while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					}
					if (i < n && (StringTools.fastCodeAt(src, i) == 101 || StringTools.fastCodeAt(src, i) == 69)) {
						i++;
						if (i < n && (StringTools.fastCodeAt(src, i) == 43 || StringTools.fastCodeAt(src, i) == 45)) i++;
						while (i < n && StringTools.fastCodeAt(src, i) >= 48 && StringTools.fastCodeAt(src, i) <= 57) i++;
					}
				}
				// optional type suffix: f, u, i, h
				if (i < n) {
					var suf = StringTools.fastCodeAt(src, i);
					if (suf == 102 || suf == 117 || suf == 105 || suf == 104) i++;
				}
				out.push({kind: TNumber, text: src.substring(start, i)});
				continue;
			}
			// 2-char operators
			if (i + 1 < n) {
				var two = src.substr(i, 2);
				if (two == "->" || two == "==" || two == "!=" || two == "<=" || two == ">=" || two == "&&" || two == "||"
					|| two == "+=" || two == "-=" || two == "*=" || two == "/=" || two == "%=" || two == "&=" || two == "|=" || two == "^="
					|| two == "<<" || two == ">>" || two == "++" || two == "--") {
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

	// ---- MSL Emitter ----

	static function emitMsl(structs:Array<WStruct>, structMap:Map<String, WStruct>, globals:Array<WGlobalVar>,
			funcs:Array<WFunc>, entry:WFunc, stage:Stage, varSlots:Map<String, Int>):String {
		var sb = new StringBuf();
		sb.add("#include <metal_stdlib>\nusing namespace metal;\n\n");
		packed = packedFields(structs);

		// Build map of global names that need to be forwarded as parameters in MSL
		var boundGlobals:Array<WGlobalVar> = [];
		var privateGlobals:Array<WGlobalVar> = [];
		for (gv in globals) {
			if (gv.isConst) {
				sb.add("constant " + mslType(gv.type) + " " + gv.name + " = " + (gv.init != null ? mslExpr(gv.init, structMap) : "0") + ";\n");
			} else if (varSlots.exists(gv.name)) {
				boundGlobals.push(gv);
			} else {
				privateGlobals.push(gv);
			}
		}

		// Determine if entry takes a struct as stage_in or returns a struct
		var inStructName:Null<String> = null;
		var outStructName:Null<String> = null;
		if (stage == Vertex || stage == Fragment) {
			for (p in entry.params) {
				if (structMap.exists(p.type.name)) inStructName = p.type.name;
			}
			if (entry.retType != null && structMap.exists(entry.retType.name)) outStructName = entry.retType.name;
		}

		// Emit structs
		for (s in structs) {
			var isVertexIn = (stage == Vertex && s.name == inStructName);
			var isFragIn = (stage == Fragment && s.name == inStructName);
			var isVertexOut = (stage == Vertex && s.name == outStructName);
			var isFragOut = (stage == Fragment && s.name == outStructName);
			sb.add("struct " + s.name + " {\n");
			for (i => f in s.fields) {
				sb.add("  " + (packed.exists(f.name) && packs(s, i) ? "alignas(16) packed_float3" : mslType(f.type)) + " " + f.name);
				var bi = getAttr(f.attrs, "builtin");
				var loc = getAttr(f.attrs, "location");
				if (bi != null) {
					sb.add(" " + mslBuiltin(bi.args[0]));
				} else if (loc != null) {
					var n = parseIntOr(loc.args[0], 0);
					if (isVertexIn) sb.add(' [[attribute($n)]]');
					else if (isFragOut) sb.add(' [[color($n)]]');
					else if (isVertexOut || isFragIn) sb.add(' [[user(locn$n)]]');
				}
				sb.add(";\n");
			}
			sb.add("};\n\n");
		}

		// Helper functions (non-entry points)
		for (f in funcs) {
			if (hasAttr(f.attrs, "vertex") || hasAttr(f.attrs, "fragment") || hasAttr(f.attrs, "compute")) continue;
			var ret = f.retType == null ? "void" : mslType(f.retType);
			sb.add(ret + " " + f.name + "(");
			for (i in 0...f.params.length) {
				if (i > 0) sb.add(", ");
				sb.add(mslType(f.params[i].type) + " " + f.params[i].name);
			}
			sb.add(") {\n");
			for (st in f.body) emitMslStmt(sb, st, "  ", null, structMap);
			sb.add("}\n\n");
		}

		// Synthetic stage_in struct if entry has bare @location(...) parameters
		var bareLocParams:Array<WParam> = [];
		for (p in entry.params) {
			if (getAttr(p.attrs, "location") != null) bareLocParams.push(p);
		}
		if (bareLocParams.length > 0) {
			sb.add("struct _StageIn {\n");
			for (p in bareLocParams) {
				var n = parseIntOr(getAttr(p.attrs, "location").args[0], 0);
				var attrStr = stage == Vertex ? '[[attribute($n)]]' : '[[user(locn$n)]]';
				sb.add("  " + mslType(p.type) + " " + p.name + " " + attrStr + ";\n");
			}
			sb.add("};\n\n");
		}

		// Synthetic return struct for vertex returning bare @builtin(position)
		var wrapVertexRet = stage == Vertex && entry.retType != null && !structMap.exists(entry.retType.name);
		if (wrapVertexRet) {
			sb.add("struct _VertexOut {\n  float4 _pos [[position]];\n};\n\n");
		}

		// Entry point signature
		var qual = switch stage {
			case Vertex: "vertex";
			case Fragment: "fragment";
			case Compute: "kernel";
		};
		var retTypeStr = if (stage == Compute) "void"
			else if (wrapVertexRet) "_VertexOut"
			else if (entry.retType == null) "void"
			else mslType(entry.retType);

		sb.add(qual + " " + retTypeStr + " main0(\n");
		var paramParts:Array<String> = [];

		if (bareLocParams.length > 0) {
			paramParts.push("  _StageIn _stage_in [[stage_in]]");
		}

		for (p in entry.params) {
			if (getAttr(p.attrs, "location") != null) continue;
			var bi = getAttr(p.attrs, "builtin");
			if (bi != null) {
				paramParts.push("  " + mslType(p.type) + " " + p.name + " " + mslBuiltin(bi.args[0]));
			} else if (structMap.exists(p.type.name)) {
				paramParts.push("  " + p.type.name + " " + p.name + " [[stage_in]]");
			} else {
				paramParts.push("  " + mslType(p.type) + " " + p.name);
			}
		}

		// Bindings as entry point parameters
		for (gv in boundGlobals) {
			var slot = varSlots.get(gv.name);
			if (gv.space == "uniform") {
				paramParts.push('  constant ${mslType(gv.type)}& ${gv.name} [[buffer($slot)]]');
			} else if (gv.space == "storage") {
				var isUnsizedArray = gv.type.name == "array" && gv.type.size < 0;
				var accessQual = gv.access == "read_write" ? "device" : "const device";
				if (isUnsizedArray) {
					var elemT = gv.type.args.length > 0 ? mslType(gv.type.args[0]) : "float";
					paramParts.push('  $accessQual $elemT* ${gv.name} [[buffer($slot)]]');
				} else {
					paramParts.push('  $accessQual ${mslType(gv.type)}& ${gv.name} [[buffer($slot)]]');
				}
			} else if (gv.type.name == "texture_2d") {
				paramParts.push('  texture2d<float> ${gv.name} [[texture($slot)]]');
			} else if (gv.type.name == "texture_cube") {
				paramParts.push('  texturecube<float> ${gv.name} [[texture($slot)]]');
			} else if (gv.type.name == "texture_2d_array") {
				paramParts.push('  texture2d_array<float> ${gv.name} [[texture($slot)]]');
			} else if (gv.type.name == "sampler" || gv.type.name == "sampler_comparison") {
				paramParts.push('  sampler ${gv.name} [[sampler($slot)]]');
			}
		}

		sb.add(paramParts.join(",\n"));
		sb.add("\n) {\n");

		// Unpack bare @location params
		for (p in bareLocParams) {
			sb.add("  " + mslType(p.type) + " " + p.name + " = _stage_in." + p.name + ";\n");
		}
		// Private/workgroup globals
		for (gv in privateGlobals) {
			var prefix = gv.space == "workgroup" ? "threadgroup " : "";
			sb.add("  " + prefix + mslType(gv.type) + " " + gv.name + (gv.init != null ? " = " + mslExpr(gv.init, structMap) : "") + ";\n");
		}

		for (st in entry.body) {
			emitMslStmt(sb, st, "  ", wrapVertexRet ? "_VertexOut" : null, structMap);
		}
		sb.add("}\n");
		return sb.toString();
	}

	// (a vec3f with a scalar in its last 4 bytes: Metal's float3 is 16 bytes, a packed one 12, read as a float3)
	static var packed = new Map<String, Bool>();

	static function packs(s:WStruct, i:Int):Bool {
		var f = s.fields[i], next = s.fields[i + 1];
		return next != null && f.attrs.length == 0 && mslType(f.type) == "float3" && ["f32", "i32", "u32"].contains(next.type.name);
	}

	// (by name, as an expression has no type here: one that is not a vec3f everywhere is left)
	static function packedFields(structs:Array<WStruct>):Map<String, Bool> {
		var out = new Map<String, Bool>();
		for (s in structs) for (i => f in s.fields) if (packs(s, i)) out.set(f.name, true);
		for (s in structs) for (f in s.fields) if (mslType(f.type) != "float3") out.remove(f.name);
		return out;
	}

	// (what is assigned to: a packed field itself)
	static function mslTarget(e:WExpr, structMap:Map<String, WStruct>):String {
		return switch e {
			case EMember(obj, field): mslTarget(obj, structMap) + "." + field;
			case EIndex(obj, idx): mslTarget(obj, structMap) + "[" + mslExpr(idx, structMap) + "]";
			case _: mslExpr(e, structMap);
		};
	}

	static function emitMslStmt(sb:StringBuf, st:WStmt, indent:String, wrapRet:Null<String>, structMap:Map<String, WStruct>) {
		switch st {
			case SBlock(stmts):
				sb.add(indent + "{\n");
				for (s in stmts) emitMslStmt(sb, s, indent + "  ", wrapRet, structMap);
				sb.add(indent + "}\n");
			case SVar(name, type, init, isLet):
				var t = type != null ? mslType(type) : "auto";
				if (type != null && type.name == "array" && type.size > 0 && init != null) {
					sb.add(indent + (isLet ? "const " : "") + t + " " + name + " = " + mslExpr(init, structMap) + ";\n");
				} else {
					sb.add(indent + (isLet ? "const " : "") + t + " " + name + (init != null ? " = " + mslExpr(init, structMap) : "") + ";\n");
				}
			case SAssign(lhs, op, rhs):
				sb.add(indent + mslTarget(lhs, structMap) + " " + op + " " + mslExpr(rhs, structMap) + ";\n");
			case SExpr(e):
				sb.add(indent + mslExpr(e, structMap) + ";\n");
			case SReturn(e):
				if (e == null) sb.add(indent + "return;\n");
				else if (wrapRet != null) sb.add(indent + "return " + wrapRet + "{ " + mslExpr(e, structMap) + " };\n");
				else sb.add(indent + "return " + mslExpr(e, structMap) + ";\n");
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + mslExpr(cond, structMap) + ") ");
				emitMslInlineBlock(sb, tb, indent, wrapRet, structMap);
				if (eb != null) {
					sb.add(indent + "else ");
					emitMslInlineBlock(sb, eb, indent, wrapRet, structMap);
				}
			case SFor(init, cond, update, body):
				sb.add(indent + "for (");
				if (init != null) emitMslForPart(sb, init, structMap);
				sb.add("; ");
				if (cond != null) sb.add(mslExpr(cond, structMap));
				sb.add("; ");
				if (update != null) emitMslForPart(sb, update, structMap);
				sb.add(") ");
				emitMslInlineBlock(sb, body, indent, wrapRet, structMap);
			case SWhile(cond, body):
				sb.add(indent + "while (" + mslExpr(cond, structMap) + ") ");
				emitMslInlineBlock(sb, body, indent, wrapRet, structMap);
			case SLoop(body):
				sb.add(indent + "while (true) ");
				emitMslInlineBlock(sb, body, indent, wrapRet, structMap);
			case SBreak:
				sb.add(indent + "break;\n");
			case SContinue:
				sb.add(indent + "continue;\n");
			case SDiscard:
				sb.add(indent + "discard_fragment();\n");
		}
	}

	static function emitMslForPart(sb:StringBuf, st:WStmt, structMap:Map<String, WStruct>) {
		switch st {
			case SVar(name, type, init, isLet):
				var t = type != null ? mslType(type) : "auto";
				sb.add((isLet ? "const " : "") + t + " " + name + (init != null ? " = " + mslExpr(init, structMap) : ""));
			case SAssign(lhs, op, rhs):
				sb.add(mslTarget(lhs, structMap) + " " + op + " " + mslExpr(rhs, structMap));
			case SExpr(e):
				sb.add(mslExpr(e, structMap));
			case _:
		}
	}

	static function emitMslInlineBlock(sb:StringBuf, st:WStmt, indent:String, wrapRet:Null<String>, structMap:Map<String, WStruct>) {
		switch st {
			case SBlock(stmts):
				sb.add("{\n");
				for (s in stmts) emitMslStmt(sb, s, indent + "  ", wrapRet, structMap);
				sb.add(indent + "}\n");
			case _:
				sb.add("\n");
				emitMslStmt(sb, st, indent + "  ", wrapRet, structMap);
		}
	}

	static function mslExpr(e:WExpr, structMap:Map<String, WStruct>):String {
		return switch e {
			case EInt(v): cleanNum(v, false);
			case EFloat(v): cleanNum(v, true);
			case EBool(v): v ? "true" : "false";
			case EIdent(name): name;
			case EParen(inner): "(" + mslExpr(inner, structMap) + ")";
			case EUnary(op, inner): op + mslExpr(inner, structMap);
			case EBinary(op, a, b): mslExpr(a, structMap) + " " + op + " " + mslExpr(b, structMap);
			case EMember(obj, field) if (packed.exists(field)): "float3(" + mslExpr(obj, structMap) + "." + field + ")";
			case EMember(obj, field): mslExpr(obj, structMap) + "." + field;
			case EIndex(obj, idx): mslExpr(obj, structMap) + "[" + mslExpr(idx, structMap) + "]";
			case ECall(callee, typeArgs, arrSize, args):
				var argStrs = [for (a in args) mslExpr(a, structMap)];
				if (callee == "array") {
					var et = typeArgs.length > 0 ? mslType(typeArgs[0]) : "float";
					var sz = arrSize > 0 ? arrSize : args.length;
					'array<$et, $sz>{{' + argStrs.join(", ") + '}}';
				} else if (structMap.exists(callee)) {
					callee + "{" + argStrs.join(", ") + "}";
				} else if (callee == "textureSample" && args.length >= 3) {
					argStrs[0] + ".sample(" + argStrs[1] + ", " + argStrs[2] + ")";
				} else if (callee == "textureLoad" && args.length >= 3) {
					argStrs[0] + ".read(uint2(" + argStrs[1] + "), " + argStrs[2] + ")";
				} else if (callee == "select" && args.length == 3) {
					"((" + argStrs[2] + ") ? (" + argStrs[1] + ") : (" + argStrs[0] + "))";
				} else if (callee == "inverseSqrt") {
					"rsqrt(" + argStrs.join(", ") + ")";
				} else if (callee == "dpdx") {
					"dfdx(" + argStrs.join(", ") + ")";
				} else if (callee == "dpdy") {
					"dfdy(" + argStrs.join(", ") + ")";
				} else if (callee == "workgroupBarrier") {
					"threadgroup_barrier(mem_flags::mem_threadgroup)";
				} else if (callee == "storageBarrier") {
					"threadgroup_barrier(mem_flags::mem_device)";
				} else {
					var mapped = mslCtor(callee, typeArgs);
					mapped + "(" + argStrs.join(", ") + ")";
				}
		};
	}

	static function mslCtor(name:String, typeArgs:Array<WType>):String {
		if (typeArgs.length > 0) return mslType({name: name, args: typeArgs, size: -1});
		return switch name {
			case "f32": "float";
			case "i32": "int";
			case "u32": "uint";
			case "f16": "half";
			case "vec2f": "float2";
			case "vec3f": "float3";
			case "vec4f": "float4";
			case "vec2i": "int2";
			case "vec3i": "int3";
			case "vec4i": "int4";
			case "vec2u": "uint2";
			case "vec3u": "uint3";
			case "vec4u": "uint4";
			case "mat2x2f": "float2x2";
			case "mat3x3f": "float3x3";
			case "mat4x4f": "float4x4";
			case _: name;
		};
	}

	static function mslType(t:WType):String {
		return switch t.name {
			case "f32": "float";
			case "i32": "int";
			case "u32": "uint";
			case "f16": "half";
			case "bool": "bool";
			case "vec2f": "float2";
			case "vec3f": "float3";
			case "vec4f": "float4";
			case "vec2i": "int2";
			case "vec3i": "int3";
			case "vec4i": "int4";
			case "vec2u": "uint2";
			case "vec3u": "uint3";
			case "vec4u": "uint4";
			case "vec2" | "vec3" | "vec4":
				var dim = t.name.charAt(3);
				var base = t.args.length > 0 ? mslType(t.args[0]) : "float";
				base + dim;
			case "mat2x2f": "float2x2";
			case "mat3x3f": "float3x3";
			case "mat4x4f": "float4x4";
			case "mat2x2" | "mat3x3" | "mat4x4":
				var base = t.args.length > 0 ? mslType(t.args[0]) : "float";
				base + t.name.substr(3);
			case "array":
				var et = t.args.length > 0 ? mslType(t.args[0]) : "float";
				t.size > 0 ? 'array<$et, ${t.size}>' : '$et*';
			case "texture_2d": "texture2d<float>";
			case "sampler" | "sampler_comparison": "sampler";
			case _: t.name;
		};
	}

	static function mslBuiltin(b:String):String {
		return switch b {
			case "position": "[[position]]";
			case "vertex_index": "[[vertex_id]]";
			case "instance_index": "[[instance_id]]";
			case "front_facing": "[[front_facing]]";
			case "frag_depth": "[[depth(any)]]";
			case "global_invocation_id": "[[thread_position_in_grid]]";
			case "local_invocation_id": "[[thread_position_in_threadgroup]]";
			case "workgroup_id": "[[threadgroup_position_in_grid]]";
			case "num_workgroups": "[[threadgroups_per_grid]]";
			case "local_invocation_index": "[[thread_index_in_threadgroup]]";
			case _: "";
		};
	}

	// ---- GLSL ES 3.00 / 3.10 Emitter ----

	static function emitGlsl(structs:Array<WStruct>, structMap:Map<String, WStruct>, globals:Array<WGlobalVar>,
			funcs:Array<WFunc>, entry:WFunc, stage:Stage, varSlots:Map<String, Int>, wgSize:Array<Int>):String {
		var sb = new StringBuf();
		if (stage == Compute) {
			sb.add("#version 310 es\nprecision highp float;\n");
			sb.add('layout(local_size_x = ${wgSize[0]}, local_size_y = ${wgSize[1]}, local_size_z = ${wgSize[2]}) in;\n\n');
		} else {
			sb.add("#version 300 es\nprecision highp float;\n\n");
		}

		// Structs
		for (s in structs) {
			sb.add("struct " + s.name + " {\n");
			for (f in s.fields) sb.add("  " + glslType(f.type) + " " + f.name + ";\n");
			sb.add("};\n\n");
		}

		// Globals / bindings
		var storageIdx = 0;
		glslStructs = structMap;
		var globalScope = new Map<String, String>();
		for (gv in globals)
			globalScope.set(gv.name, gv.type.name == "array" ? (gv.type.args.length > 0 ? glslType(gv.type.args[0]) : "float") + "[]" : glslType(gv.type));
		for (gv in globals) {
			if (gv.isConst) {
				sb.add("const " + glslType(gv.type) + " " + gv.name + " = " + (gv.init != null ? glslExpr(gv.init) : "0") + ";\n");
			} else if (gv.space == "uniform") {
				sb.add("layout(std140) uniform _ub_" + gv.name + " {\n  " + glslType(gv.type) + " " + gv.name + ";\n};\n");
			} else if (gv.space == "storage") {
				var idx = storageIdx++;
				var qual = gv.access == "read_write" ? "" : "readonly ";
				if (gv.type.name == "array" && gv.type.size < 0) {
					var et = gv.type.args.length > 0 ? glslType(gv.type.args[0]) : "float";
					sb.add('layout(std430, binding = $idx) ${qual}buffer _sb_${gv.name} {\n  $et ${gv.name}[];\n};\n');
				} else {
					sb.add('layout(std430, binding = $idx) ${qual}buffer _sb_${gv.name} {\n  ${glslType(gv.type)} ${gv.name};\n};\n');
				}
			} else if (gv.type.name == "texture_2d") {
				sb.add("uniform sampler2D " + gv.name + ";\n");
			} else if (gv.type.name == "sampler" || gv.type.name == "sampler_comparison") {
				// combined in GLSL sampler2D
			} else {
				var qual = gv.space == "workgroup" ? "shared " : "";
				sb.add(qual + glslType(gv.type) + " " + gv.name + ";\n");
			}
		}

		// Stage inputs/outputs
		for (p in entry.params) {
			var loc = getAttr(p.attrs, "location");
			if (loc != null) {
				var n = parseIntOr(loc.args[0], 0);
				if (stage == Vertex) sb.add('layout(location = $n) in ${glslType(p.type)} _in_${p.name};\n');
				else if (stage == Fragment) sb.add('in ${glslType(p.type)} _loc_$n;\n');
			} else if (structMap.exists(p.type.name)) {
				var s = structMap.get(p.type.name);
				for (f in s.fields) {
					var floc = getAttr(f.attrs, "location");
					if (floc != null) {
						var n = parseIntOr(floc.args[0], 0);
						if (stage == Vertex) sb.add('layout(location = $n) in ${glslType(f.type)} _in_${f.name};\n');
						else if (stage == Fragment) sb.add('in ${glslType(f.type)} _loc_$n;\n');
					}
				}
			}
		}
		if (stage == Vertex && entry.retType != null && structMap.exists(entry.retType.name)) {
			for (f in structMap.get(entry.retType.name).fields) {
				var floc = getAttr(f.attrs, "location");
				if (floc != null) sb.add('out ${glslType(f.type)} _loc_${parseIntOr(floc.args[0], 0)};\n');
			}
		}
		if (stage == Fragment) {
			sb.add("out vec4 _fragColor;\n");
		}
		sb.add("\n");

		// Helpers
		for (f in funcs) {
			if (hasAttr(f.attrs, "vertex") || hasAttr(f.attrs, "fragment") || hasAttr(f.attrs, "compute")) continue;
			var ret = f.retType == null ? "void" : glslType(f.retType);
			glslScope = globalScope.copy();
			for (p in f.params) glslScope.set(p.name, glslType(p.type));
			sb.add(ret + " " + f.name + "(");
			for (i in 0...f.params.length) {
				if (i > 0) sb.add(", ");
				sb.add(glslType(f.params[i].type) + " " + f.params[i].name);
			}
			sb.add(") {\n");
			for (st in f.body) emitGlslStmt(sb, st, "  ", null, null);
			sb.add("}\n\n");
		}

		// main()
		glslScope = globalScope.copy();
		for (p in entry.params) glslScope.set(p.name, glslType(p.type));
		sb.add("void main() {\n");
		for (p in entry.params) {
			var bi = getAttr(p.attrs, "builtin");
			var loc = getAttr(p.attrs, "location");
			if (bi != null) {
				sb.add("  " + glslType(p.type) + " " + p.name + " = " + glslBuiltin(bi.args[0]) + ";\n");
			} else if (loc != null) {
				var n = parseIntOr(loc.args[0], 0);
				sb.add("  " + glslType(p.type) + " " + p.name + " = " + (stage == Vertex ? "_in_" + p.name : "_loc_" + n) + ";\n");
			} else if (structMap.exists(p.type.name)) {
				var s = structMap.get(p.type.name);
				sb.add("  " + s.name + " " + p.name + ";\n");
				for (f in s.fields) {
					var fbi = getAttr(f.attrs, "builtin");
					var floc = getAttr(f.attrs, "location");
					if (fbi != null) sb.add("  " + p.name + "." + f.name + " = " + glslBuiltin(fbi.args[0]) + ";\n");
					else if (floc != null) {
						var n = parseIntOr(floc.args[0], 0);
						sb.add("  " + p.name + "." + f.name + " = " + (stage == Vertex ? "_in_" + f.name : "_loc_" + n) + ";\n");
					}
				}
			}
		}

		var outStruct = (entry.retType != null && structMap.exists(entry.retType.name)) ? structMap.get(entry.retType.name) : null;
		for (st in entry.body) emitGlslStmt(sb, st, "  ", stage, outStruct);
		sb.add("}\n");
		return sb.toString();
	}

	static function emitGlslStmt(sb:StringBuf, st:WStmt, indent:String, stage:Null<Stage>, outStruct:Null<WStruct>) {
		switch st {
			case SBlock(stmts):
				sb.add(indent + "{\n");
				for (s in stmts) emitGlslStmt(sb, s, indent + "  ", stage, outStruct);
				sb.add(indent + "}\n");
			case SVar(name, type, init, _):
				var t = type != null ? glslType(type) : inferGlslType(init);
				glslScope.set(name, t);
				if (type != null && type.name == "array" && type.size > 0) {
					var et = type.args.length > 0 ? glslType(type.args[0]) : "float";
					sb.add(indent + et + " " + name + "[" + type.size + "]" + (init != null ? " = " + glslExpr(init) : "") + ";\n");
				} else if (type == null && init != null && isArrayCall(init)) {
					switch init {
						case ECall(_, ta, sz, args):
							var et = ta.length > 0 ? glslType(ta[0]) : "float";
							var n = sz > 0 ? sz : args.length;
							sb.add(indent + et + " " + name + "[" + n + "] = " + glslExpr(init) + ";\n");
						case _:
					}
				} else {
					sb.add(indent + t + " " + name + (init != null ? " = " + glslExpr(init) : "") + ";\n");
				}
			case SAssign(lhs, op, rhs):
				sb.add(indent + glslExpr(lhs) + " " + op + " " + glslExpr(rhs) + ";\n");
			case SExpr(e):
				sb.add(indent + glslExpr(e) + ";\n");
			case SReturn(e):
				if (stage == null) {
					sb.add(indent + (e == null ? "return;\n" : "return " + glslExpr(e) + ";\n"));
				} else if (e == null) {
					sb.add(indent + "return;\n");
				} else if (stage == Vertex) {
					if (outStruct != null) {
						sb.add(indent + outStruct.name + " _ret = " + glslExpr(e) + ";\n");
						for (f in outStruct.fields) {
							var fbi = getAttr(f.attrs, "builtin");
							var floc = getAttr(f.attrs, "location");
							if (fbi != null && fbi.args[0] == "position") sb.add(indent + glPosition("_ret." + f.name));
							else if (floc != null) sb.add(indent + "_loc_" + parseIntOr(floc.args[0], 0) + " = _ret." + f.name + ";\n");
						}
					} else {
						sb.add(indent + "vec4 _ret = " + glslExpr(e) + ";\n" + indent + glPosition("_ret"));
					}
					sb.add(indent + "return;\n");
				} else if (stage == Fragment) {
					sb.add(indent + "_fragColor = " + glslExpr(e) + ";\n");
					sb.add(indent + "return;\n");
				} else {
					sb.add(indent + "return;\n");
				}
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + glslExpr(cond) + ") {\n");
				emitGlslBody(sb, tb, indent + "  ", stage, outStruct);
				sb.add(indent + "}\n");
				if (eb != null) {
					sb.add(indent + "else {\n");
					emitGlslBody(sb, eb, indent + "  ", stage, outStruct);
					sb.add(indent + "}\n");
				}
			case SFor(init, cond, update, body):
				sb.add(indent + "for (");
				if (init != null) emitGlslForPart(sb, init);
				sb.add("; ");
				if (cond != null) sb.add(glslExpr(cond));
				sb.add("; ");
				if (update != null) emitGlslForPart(sb, update);
				sb.add(") {\n");
				emitGlslBody(sb, body, indent + "  ", stage, outStruct);
				sb.add(indent + "}\n");
			case SWhile(cond, body):
				sb.add(indent + "while (" + glslExpr(cond) + ") {\n");
				emitGlslBody(sb, body, indent + "  ", stage, outStruct);
				sb.add(indent + "}\n");
			case SLoop(body):
				sb.add(indent + "while (true) {\n");
				emitGlslBody(sb, body, indent + "  ", stage, outStruct);
				sb.add(indent + "}\n");
			case SBreak: sb.add(indent + "break;\n");
			case SContinue: sb.add(indent + "continue;\n");
			case SDiscard: sb.add(indent + "discard;\n");
		}
	}

	// (as helder.gfx's own shaders into a texture, which every pass here draws into: upside down, its rows then top to
	// bottom; z from 0..w to GL's -w..w)
	static function glPosition(p:String):String
		return 'gl_Position = vec4($p.x, -$p.y, 2.0 * $p.z - $p.w, $p.w);\n';

	static function emitGlslBody(sb:StringBuf, st:WStmt, indent:String, stage:Null<Stage>, outStruct:Null<WStruct>) {
		switch st {
			case SBlock(stmts): for (s in stmts) emitGlslStmt(sb, s, indent, stage, outStruct);
			case _: emitGlslStmt(sb, st, indent, stage, outStruct);
		}
	}

	static function emitGlslForPart(sb:StringBuf, st:WStmt) {
		switch st {
			case SVar(name, type, init, _):
				var t = type != null ? glslType(type) : inferGlslType(init);
				glslScope.set(name, t);
				sb.add(t + " " + name + (init != null ? " = " + glslExpr(init) : ""));
			case SAssign(lhs, op, rhs): sb.add(glslExpr(lhs) + " " + op + " " + glslExpr(rhs));
			case SExpr(e): sb.add(glslExpr(e));
			case _:
		}
	}

	static function isArrayCall(e:WExpr):Bool
		return switch e { case ECall("array", _, _, _): true; case _: false; };

	// (a let's type as GLSL needs it written, from what is in scope: GLSL has no auto, as MSL has)
	static var glslScope = new Map<String, String>();
	static var glslStructs = new Map<String, WStruct>();

	static function inferGlslType(e:Null<WExpr>):String {
		if (e == null) return "float";
		return switch e {
			case EInt(v): StringTools.endsWith(v, "u") ? "uint" : "int";
			case EFloat(_): "float";
			case EBool(_): "bool";
			case EIdent(name): glslScope.get(name) ?? "float";
			case EParen(inner): inferGlslType(inner);
			case EUnary(op, inner): op == "!" ? "bool" : inferGlslType(inner);
			case EBinary(op, a, b):
				switch op {
					case "==" | "!=" | "<" | "<=" | ">" | ">=" | "&&" | "||": "bool";
					case _:
						var ta = inferGlslType(a), tb = inferGlslType(b);
						var literal = a.match(EInt(_) | EFloat(_));
						if (ta.indexOf("vec") >= 0 || StringTools.startsWith(ta, "mat")) ta else if (tb.indexOf("vec") >= 0 || StringTools.startsWith(tb, "mat") || literal) tb else ta;
				}
			case EMember(obj, field):
				var t = inferGlslType(obj);
				var s = glslStructs.get(t);
				if (s != null) {
					var f = Lambda.find(s.fields, f -> f.name == field);
					f == null ? "float" : glslType(f.type);
				} else if (~/^[iub]?vec[234]$/.match(t) && ~/^[xyzwrgba]{1,4}$/.match(field)) {
					var scalar = switch t.charAt(0) { case "i": "int"; case "u": "uint"; case "b": "bool"; case _: "float"; };
					field.length == 1 ? scalar : t.substr(0, t.length - 1) + field.length;
				} else "float";
			case EIndex(obj, _):
				var t = inferGlslType(obj);
				if (StringTools.endsWith(t, "[]")) t.substr(0, t.length - 2) else if (~/^[iub]?vec[234]$/.match(t)) switch t.charAt(0) {
					case "i": "int";
					case "u": "uint";
					case "b": "bool";
					case _: "float";
				} else if (StringTools.startsWith(t, "mat")) "vec" + t.charAt(3) else "float";
			case ECall(callee, ta, _, args):
				switch callee {
					case "length" | "distance" | "dot" | "determinant": "float";
					case "abs" | "min" | "max" | "clamp" | "floor" | "ceil" | "round" | "fract" | "sqrt" | "inverseSqrt" | "sin" | "cos" | "tan" | "exp" | "exp2" | "log" | "log2" | "pow" | "normalize" | "mix" | "sign" | "step" | "smoothstep" | "select" | "saturate" | "trunc":
						args.length > 0 ? inferGlslType(args[callee == "select" ? 1 : 0]) : "float";
					case _: glslCtor(callee, ta);
				}
			case _: "float";
		};
	}

	static function glslExpr(e:WExpr):String {
		return switch e {
			case EInt(v): cleanNum(v, false);
			case EFloat(v): cleanNum(v, true);
			case EBool(v): v ? "true" : "false";
			case EIdent(name): name;
			case EParen(inner): "(" + glslExpr(inner) + ")";
			case EUnary(op, inner): op + glslExpr(inner);
			case EBinary(op, a, b): glslExpr(a) + " " + op + " " + glslExpr(b);
			case EMember(obj, field): glslExpr(obj) + "." + field;
			case EIndex(obj, idx): glslExpr(obj) + "[" + glslExpr(idx) + "]";
			case ECall(callee, typeArgs, arrSize, args):
				var argStrs = [for (a in args) glslExpr(a)];
				if (callee == "array") {
					var et = typeArgs.length > 0 ? glslType(typeArgs[0]) : "float";
					var sz = arrSize > 0 ? arrSize : args.length;
					'$et[$sz](' + argStrs.join(", ") + ')';
				} else if (callee == "textureSample" && args.length >= 3) {
					"texture(" + argStrs[0] + ", " + argStrs[2] + ")";
				} else if (callee == "select" && args.length == 3) {
					"((" + argStrs[2] + ") ? (" + argStrs[1] + ") : (" + argStrs[0] + "))";
				} else if (callee == "inverseSqrt") {
					"inversesqrt(" + argStrs.join(", ") + ")";
				} else if (callee == "dpdx") {
					"dFdx(" + argStrs.join(", ") + ")";
				} else if (callee == "dpdy") {
					"dFdy(" + argStrs.join(", ") + ")";
				} else if (callee == "workgroupBarrier") {
					"barrier()";
				} else {
					glslCtor(callee, typeArgs) + "(" + argStrs.join(", ") + ")";
				}
		};
	}

	static function glslCtor(name:String, typeArgs:Array<WType>):String {
		if (typeArgs.length > 0) return glslType({name: name, args: typeArgs, size: -1});
		return switch name {
			case "f32": "float";
			case "i32": "int";
			case "u32": "uint";
			case "vec2f": "vec2";
			case "vec3f": "vec3";
			case "vec4f": "vec4";
			case "vec2i": "ivec2";
			case "vec3i": "ivec3";
			case "vec4i": "ivec4";
			case "vec2u": "uvec2";
			case "vec3u": "uvec3";
			case "vec4u": "uvec4";
			case "mat2x2f": "mat2";
			case "mat3x3f": "mat3";
			case "mat4x4f": "mat4";
			case _: name;
		};
	}

	static function glslType(t:WType):String {
		return switch t.name {
			case "f32" | "f16": "float";
			case "i32": "int";
			case "u32": "uint";
			case "bool": "bool";
			case "vec2f": "vec2";
			case "vec3f": "vec3";
			case "vec4f": "vec4";
			case "vec2i": "ivec2";
			case "vec3i": "ivec3";
			case "vec4i": "ivec4";
			case "vec2u": "uvec2";
			case "vec3u": "uvec3";
			case "vec4u": "uvec4";
			case "vec2" | "vec3" | "vec4":
				var dim = t.name.charAt(3);
				var elem = t.args.length > 0 ? t.args[0].name : "f32";
				(elem == "i32" ? "ivec" : elem == "u32" ? "uvec" : elem == "bool" ? "bvec" : "vec") + dim;
			case "mat2x2" | "mat2x2f": "mat2";
			case "mat3x3" | "mat3x3f": "mat3";
			case "mat4x4" | "mat4x4f": "mat4";
			case _: t.name;
		};
	}

	static function glslBuiltin(b:String):String {
		return switch b {
			case "position": "gl_FragCoord";
			case "vertex_index": "uint(gl_VertexID)";
			case "instance_index": "uint(gl_InstanceID)";
			case "front_facing": "gl_FrontFacing";
			case "global_invocation_id": "gl_GlobalInvocationID";
			case "local_invocation_id": "gl_LocalInvocationID";
			case "workgroup_id": "gl_WorkGroupID";
			case "num_workgroups": "gl_NumWorkGroups";
			case "local_invocation_index": "gl_LocalInvocationIndex";
			case _: "0u";
		};
	}

	// ---- HLSL 5.0 Emitter ----

	static function emitHlsl(structs:Array<WStruct>, structMap:Map<String, WStruct>, globals:Array<WGlobalVar>,
			funcs:Array<WFunc>, entry:WFunc, stage:Stage, varSlots:Map<String, Int>, wgSize:Array<Int>):String {
		var sb = new StringBuf();

		// Structs
		for (s in structs) {
			sb.add("struct " + s.name + " {\n");
			for (f in s.fields) {
				sb.add("  " + hlslType(f.type) + " " + f.name);
				var bi = getAttr(f.attrs, "builtin");
				var loc = getAttr(f.attrs, "location");
				if (bi != null) sb.add(" : " + hlslBuiltin(bi.args[0]));
				else if (loc != null) sb.add(" : TEXCOORD" + parseIntOr(loc.args[0], 0));
				sb.add(";\n");
			}
			sb.add("};\n\n");
		}

		// Bindings
		var storageIdx = 0;
		var storageVars = new Map<String, Bool>();
		for (gv in globals) {
			if (gv.isConst) {
				sb.add("static const " + hlslType(gv.type) + " " + gv.name + " = " + (gv.init != null ? hlslExpr(gv.init, storageVars) : "0") + ";\n");
			} else if (gv.space == "uniform") {
				var slot = varSlots.get(gv.name);
				sb.add('cbuffer _cb_${gv.name} : register(b$slot) {\n  ${hlslType(gv.type)} ${gv.name};\n};\n');
			} else if (gv.space == "storage") {
				var slot = varSlots.get(gv.name);
				var idx = storageIdx++;
				var elemType = (gv.type.name == "array" && gv.type.args.length > 0) ? gv.type.args[0] : gv.type;
				var writable = gv.access == "read_write";
				storageVars.set(gv.name, writable);
				if (writable) {
					sb.add('RWByteAddressBuffer ${gv.name} : register(u$idx);\n');
				} else {
					sb.add('ByteAddressBuffer ${gv.name} : register(t$slot);\n');
				}
				emitHlslStorageHelpers(sb, gv.name, elemType, writable, structMap);
			} else if (gv.type.name == "texture_2d") {
				var slot = varSlots.get(gv.name);
				sb.add('Texture2D ${gv.name} : register(t$slot);\n');
			} else if (gv.type.name == "sampler" || gv.type.name == "sampler_comparison") {
				var slot = varSlots.get(gv.name);
				sb.add('SamplerState ${gv.name} : register(s$slot);\n');
			}
		}
		sb.add("\n");

		if (stage == Compute) {
			sb.add('[numthreads(${wgSize[0]}, ${wgSize[1]}, ${wgSize[2]})]\n');
		}
		var retStr = stage == Compute ? "void" : (entry.retType == null ? "void" : hlslType(entry.retType));
		var retSem = if (stage == Vertex && entry.retType != null && !structMap.exists(entry.retType.name)) " : SV_Position"
			else if (stage == Fragment && entry.retType != null && !structMap.exists(entry.retType.name)) " : SV_Target0"
			else "";

		sb.add(retStr + " main(");
		for (i in 0...entry.params.length) {
			if (i > 0) sb.add(", ");
			var p = entry.params[i];
			sb.add(hlslType(p.type) + " " + p.name);
			var bi = getAttr(p.attrs, "builtin");
			var loc = getAttr(p.attrs, "location");
			if (bi != null) sb.add(" : " + hlslBuiltin(bi.args[0]));
			else if (loc != null) sb.add(" : TEXCOORD" + parseIntOr(loc.args[0], 0));
		}
		sb.add(")" + retSem + " {\n");
		for (st in entry.body) emitHlslStmt(sb, st, "  ", storageVars);
		sb.add("}\n");
		return sb.toString();
	}

	static function hlslElemStride(t:WType, structMap:Map<String, WStruct>):Int {
		return switch t.name {
			case "f32" | "i32" | "u32" | "bool": 4;
			case "vec2": 8;
			case "vec3" | "vec4": 16;
			case "mat4x4": 64;
			case _:
				var st = structMap.get(t.name);
				if (st == null) 4 else {
					var off = 0;
					for (f in st.fields) {
						var sz = hlslElemStride(f.type, structMap);
						var align = sz >= 16 ? 16 : sz;
						off = (off + align - 1) & ~(align - 1);
						off += sz;
					}
					(off + 15) & ~15;
				}
		};
	}

	static function hlslRawLoad(buf:String, t:WType, byteOff:String):String {
		var comp = (t.args != null && t.args.length > 0) ? t.args[0].name : "f32";
		var conv = switch comp {
			case "i32": "asint";
			case "u32": "";
			case _: "asfloat";
		};
		return switch t.name {
			case "i32": 'asint($buf.Load($byteOff))';
			case "u32": '$buf.Load($byteOff)';
			case "f32": 'asfloat($buf.Load($byteOff))';
			case "vec2": conv == "" ? '$buf.Load2($byteOff)' : '$conv($buf.Load2($byteOff))';
			case "vec3": conv == "" ? '$buf.Load3($byteOff)' : '$conv($buf.Load3($byteOff))';
			case "vec4": conv == "" ? '$buf.Load4($byteOff)' : '$conv($buf.Load4($byteOff))';
			case _: 'asfloat($buf.Load($byteOff))';
		};
	}

	static function hlslRawStore(buf:String, t:WType, byteOff:String, val:String):String {
		var comp = (t.args != null && t.args.length > 0) ? t.args[0].name : "f32";
		var conv = comp == "u32" ? val : 'asuint($val)';
		return switch t.name {
			case "u32": '$buf.Store($byteOff, $val);';
			case "i32" | "f32": '$buf.Store($byteOff, asuint($val));';
			case "vec2": '$buf.Store2($byteOff, $conv);';
			case "vec3": '$buf.Store3($byteOff, $conv);';
			case "vec4": '$buf.Store4($byteOff, $conv);';
			case _: '$buf.Store($byteOff, asuint($val));';
		};
	}

	static function emitHlslStorageHelpers(sb:StringBuf, name:String, elemType:WType, writable:Bool, structMap:Map<String, WStruct>) {
		var et = hlslType(elemType);
		var stride = hlslElemStride(elemType, structMap);
		var st = structMap.get(elemType.name);
		if (st != null) {
			sb.add('$et _load_$name(uint _i) {\n  uint _at = _i * ${stride}u;\n  $et _r;\n');
			var off = 0;
			for (f in st.fields) {
				var sz = hlslElemStride(f.type, structMap);
				var align = sz >= 16 ? 16 : sz;
				off = (off + align - 1) & ~(align - 1);
				sb.add('  _r.${f.name} = ' + hlslRawLoad(name, f.type, '_at + ${off}u') + ';\n');
				off += sz;
			}
			sb.add('  return _r;\n}\n');
			if (writable) {
				sb.add('void _store_$name(uint _i, $et _v) {\n  uint _at = _i * ${stride}u;\n');
				var off2 = 0;
				for (f in st.fields) {
					var sz = hlslElemStride(f.type, structMap);
					var align = sz >= 16 ? 16 : sz;
					off2 = (off2 + align - 1) & ~(align - 1);
					sb.add('  ' + hlslRawStore(name, f.type, '_at + ${off2}u', '_v.' + f.name) + '\n');
					off2 += sz;
				}
				sb.add('}\n');
			}
		} else {
			sb.add('$et _load_$name(uint _i) { return ' + hlslRawLoad(name, elemType, '_i * ${stride}u') + '; }\n');
			if (writable) {
				sb.add('void _store_$name(uint _i, $et _v) { ' + hlslRawStore(name, elemType, '_i * ${stride}u', '_v') + ' }\n');
			}
		}
	}

	static function emitHlslStmt(sb:StringBuf, st:WStmt, indent:String, storageVars:Map<String, Bool>) {
		switch st {
			case SBlock(stmts):
				sb.add(indent + "{\n");
				for (s in stmts) emitHlslStmt(sb, s, indent + "  ", storageVars);
				sb.add(indent + "}\n");
			case SVar(name, type, init, _):
				if (type != null && type.name == "array" && type.size > 0) {
					var et = type.args.length > 0 ? hlslType(type.args[0]) : "float";
					sb.add(indent + et + " " + name + "[" + type.size + "]" + (init != null ? " = " + hlslExpr(init, storageVars) : "") + ";\n");
				} else if (type == null && init != null && isArrayCall(init)) {
					switch init {
						case ECall(_, ta, sz, args):
							var et = ta.length > 0 ? hlslType(ta[0]) : "float";
							var n = sz > 0 ? sz : args.length;
							sb.add(indent + et + " " + name + "[" + n + "] = " + hlslExpr(init, storageVars) + ";\n");
						case _:
					}
				} else {
					var t = type != null ? hlslType(type) : inferHlslType(init);
					sb.add(indent + t + " " + name + (init != null ? " = " + hlslExpr(init, storageVars) : "") + ";\n");
				}
			case SAssign(lhs, op, rhs):
				switch lhs {
					case EIndex(EIdent(bname), idx) if (storageVars.exists(bname)):
						var iStr = hlslExpr(idx, storageVars);
						var rStr = hlslExpr(rhs, storageVars);
						if (op == "=") {
							sb.add(indent + '_store_$bname($iStr, $rStr);\n');
						} else {
							var bin = op.substr(0, op.length - 1);
							sb.add(indent + '_store_$bname($iStr, _load_$bname($iStr) $bin ($rStr));\n');
						}
					case _:
						sb.add(indent + hlslExpr(lhs, storageVars) + " " + op + " " + hlslExpr(rhs, storageVars) + ";\n");
				}
			case SExpr(e): sb.add(indent + hlslExpr(e, storageVars) + ";\n");
			case SReturn(e): sb.add(indent + (e == null ? "return;\n" : "return " + hlslExpr(e, storageVars) + ";\n"));
			case SIf(cond, tb, eb):
				sb.add(indent + "if (" + hlslExpr(cond, storageVars) + ") {\n");
				emitHlslBody(sb, tb, indent + "  ", storageVars);
				sb.add(indent + "}\n");
				if (eb != null) {
					sb.add(indent + "else {\n");
					emitHlslBody(sb, eb, indent + "  ", storageVars);
					sb.add(indent + "}\n");
				}
			case SFor(init, cond, update, body):
				sb.add(indent + "for (");
				if (init != null) emitHlslForPart(sb, init, storageVars);
				sb.add("; ");
				if (cond != null) sb.add(hlslExpr(cond, storageVars));
				sb.add("; ");
				if (update != null) emitHlslForPart(sb, update, storageVars);
				sb.add(") {\n");
				emitHlslBody(sb, body, indent + "  ", storageVars);
				sb.add(indent + "}\n");
			case SWhile(cond, body):
				sb.add(indent + "while (" + hlslExpr(cond, storageVars) + ") {\n");
				emitHlslBody(sb, body, indent + "  ", storageVars);
				sb.add(indent + "}\n");
			case SLoop(body):
				sb.add(indent + "while (true) {\n");
				emitHlslBody(sb, body, indent + "  ", storageVars);
				sb.add(indent + "}\n");
			case SBreak: sb.add(indent + "break;\n");
			case SContinue: sb.add(indent + "continue;\n");
			case SDiscard: sb.add(indent + "discard;\n");
		}
	}

	static function emitHlslBody(sb:StringBuf, st:WStmt, indent:String, storageVars:Map<String, Bool>) {
		switch st {
			case SBlock(stmts): for (s in stmts) emitHlslStmt(sb, s, indent, storageVars);
			case _: emitHlslStmt(sb, st, indent, storageVars);
		}
	}

	static function emitHlslForPart(sb:StringBuf, st:WStmt, storageVars:Map<String, Bool>) {
		switch st {
			case SVar(name, type, init, _):
				var t = type != null ? hlslType(type) : inferHlslType(init);
				sb.add(t + " " + name + (init != null ? " = " + hlslExpr(init, storageVars) : ""));
			case SAssign(lhs, op, rhs): sb.add(hlslExpr(lhs, storageVars) + " " + op + " " + hlslExpr(rhs, storageVars));
			case SExpr(e): sb.add(hlslExpr(e, storageVars));
			case _:
		}
	}

	static function inferHlslType(e:Null<WExpr>):String {
		if (e == null) return "float";
		return switch e {
			case EInt(v): StringTools.endsWith(v, "u") ? "uint" : "int";
			case EFloat(_): "float";
			case EBool(_): "bool";
			case ECall(callee, ta, _, _): mslCtor(callee, ta);
			case _: "float";
		};
	}

	static function hlslExpr(e:WExpr, storageVars:Map<String, Bool>):String {
		return switch e {
			case EInt(v): cleanNum(v, false);
			case EFloat(v): cleanNum(v, true);
			case EBool(v): v ? "true" : "false";
			case EIdent(name): name;
			case EParen(inner): "(" + hlslExpr(inner, storageVars) + ")";
			case EUnary(op, inner): op + hlslExpr(inner, storageVars);
			case EBinary(op, a, b): hlslExpr(a, storageVars) + " " + op + " " + hlslExpr(b, storageVars);
			case EMember(obj, field): hlslExpr(obj, storageVars) + "." + field;
			case EIndex(EIdent(bname), idx) if (storageVars.exists(bname)):
				'_load_$bname(' + hlslExpr(idx, storageVars) + ')';
			case EIndex(obj, idx): hlslExpr(obj, storageVars) + "[" + hlslExpr(idx, storageVars) + "]";
			case ECall(callee, typeArgs, _, args):
				var argStrs = [for (a in args) hlslExpr(a, storageVars)];
				if (callee == "array") {
					"{" + argStrs.join(", ") + "}";
				} else if (callee == "textureSample" && args.length >= 3) {
					argStrs[0] + ".Sample(" + argStrs[1] + ", " + argStrs[2] + ")";
				} else if (callee == "mix") {
					"lerp(" + argStrs.join(", ") + ")";
				} else if (callee == "fract") {
					"frac(" + argStrs.join(", ") + ")";
				} else if (callee == "select" && args.length == 3) {
					"((" + argStrs[2] + ") ? (" + argStrs[1] + ") : (" + argStrs[0] + "))";
				} else {
					mslCtor(callee, typeArgs) + "(" + argStrs.join(", ") + ")";
				}
		};
	}

	static function hlslType(t:WType):String
		return mslType(t);

	static function hlslBuiltin(b:String):String {
		return switch b {
			case "position": "SV_Position";
			case "vertex_index": "SV_VertexID";
			case "instance_index": "SV_InstanceID";
			case "front_facing": "SV_IsFrontFace";
			case "global_invocation_id": "SV_DispatchThreadID";
			case "local_invocation_id": "SV_GroupThreadID";
			case "workgroup_id": "SV_GroupID";
			case "local_invocation_index": "SV_GroupIndex";
			case _: "TEXCOORD0";
		};
	}

	static function cleanNum(v:String, isFloat:Bool):String {
		if (v.length > 1) {
			var last = v.charCodeAt(v.length - 1);
			if (last == 102 || last == 104) return v.substr(0, v.length - 1) + (isFloat ? "f" : "");
			if (last == 105) return v.substr(0, v.length - 1);
			if (last == 117) return v;
		}
		return v;
	}
}

// ---- Recursive-descent WGSL parser ----

private class Parser {
	final toks:Array<Tok>;
	var pos = 0;

	public final structs:Array<WStruct> = [];
	public final globals:Array<WGlobalVar> = [];
	public final funcs:Array<WFunc> = [];

	public function new(toks:Array<Tok>) {
		this.toks = toks;
	}

	inline function cur():Tok return toks[pos < toks.length ? pos : toks.length - 1];
	inline function peek(off = 1):Tok return toks[pos + off < toks.length ? pos + off : toks.length - 1];
	inline function advance():Tok return toks[pos < toks.length - 1 ? pos++ : pos];
	inline function is(s:String):Bool return cur().text == s && cur().kind != TEof;

	function eat(s:String):Bool {
		if (is(s)) {
			advance();
			return true;
		}
		return false;
	}

	function expect(s:String) {
		if (!eat(s)) throw 'WGSL parse error: expected "$s", got "${cur().text}"';
	}

	public function parseModule() {
		while (cur().kind != TEof) {
			if (eat(";")) continue;
			var attrs = parseAttrs();
			if (is("struct")) {
				parseStruct();
			} else if (is("fn")) {
				parseFunc(attrs);
			} else if (is("var") || is("const") || is("override")) {
				parseGlobalVar(attrs);
			} else if (is("alias")) {
				// skip type alias for now
				while (cur().kind != TEof && !eat(";")) advance();
			} else if (is("enable") || is("diagnostic")) {
				while (cur().kind != TEof && !eat(";")) advance();
			} else {
				advance();
			}
		}
	}

	function parseAttrs():Array<WAttr> {
		var out:Array<WAttr> = [];
		while (eat("@")) {
			var name = advance().text;
			var args:Array<String> = [];
			if (eat("(")) {
				while (!is(")") && cur().kind != TEof) {
					args.push(advance().text);
					eat(",");
				}
				expect(")");
			}
			out.push({name: name, args: args});
		}
		return out;
	}

	function parseStruct() {
		expect("struct");
		var name = advance().text;
		expect("{");
		var fields:Array<WField> = [];
		while (!is("}") && cur().kind != TEof) {
			var fattrs = parseAttrs();
			var fname = advance().text;
			expect(":");
			var ftype = parseType();
			eat(",");
			fields.push({attrs: fattrs, name: fname, type: ftype});
		}
		expect("}");
		eat(";");
		structs.push({name: name, fields: fields});
	}

	function parseGlobalVar(attrs:Array<WAttr>) {
		var kw = advance().text;
		var isConst = kw == "const" || kw == "override";
		var space = "";
		var access = "";
		if (!isConst && eat("<")) {
			space = advance().text;
			if (eat(",")) access = advance().text;
			expect(">");
		}
		var name = advance().text;
		var type:WType = {name: "f32", args: [], size: -1};
		if (eat(":")) type = parseType();
		var init:Null<WExpr> = null;
		if (eat("=")) init = parseExpr();
		eat(";");
		globals.push({attrs: attrs, space: space, access: access, name: name, type: type, init: init, isConst: isConst});
	}

	function parseFunc(attrs:Array<WAttr>) {
		expect("fn");
		var name = advance().text;
		expect("(");
		var params:Array<WParam> = [];
		while (!is(")") && cur().kind != TEof) {
			var pattrs = parseAttrs();
			var pname = advance().text;
			expect(":");
			var ptype = parseType();
			eat(",");
			params.push({attrs: pattrs, name: pname, type: ptype});
		}
		expect(")");
		var retAttrs:Array<WAttr> = [];
		var retType:Null<WType> = null;
		if (eat("->")) {
			retAttrs = parseAttrs();
			retType = parseType();
		}
		var body = parseBlock();
		funcs.push({attrs: attrs, name: name, params: params, retAttrs: retAttrs, retType: retType, body: body});
	}

	function parseType():WType {
		var name = advance().text;
		var args:Array<WType> = [];
		var size = -1;
		if (eat("<")) {
			while (!is(">") && cur().kind != TEof) {
				if (name == "array" && args.length == 1 && cur().kind == TNumber) {
					size = Std.parseInt(advance().text) ?? -1;
				} else {
					args.push(parseType());
				}
				eat(",");
			}
			expect(">");
		}
		return {name: name, args: args, size: size};
	}

	function parseBlock():Array<WStmt> {
		expect("{");
		var out:Array<WStmt> = [];
		while (!is("}") && cur().kind != TEof) {
			if (eat(";")) continue;
			out.push(parseStmt());
		}
		expect("}");
		return out;
	}

	function parseStmt():WStmt {
		if (is("{")) return SBlock(parseBlock());
		if (is("var") || is("let") || is("const")) return parseVarStmt(true);
		if (eat("return")) {
			if (eat(";")) return SReturn(null);
			var e = parseExpr();
			eat(";");
			return SReturn(e);
		}
		if (eat("if")) {
			var hasParen = eat("(");
			var cond = parseExpr();
			if (hasParen) expect(")");
			var tb = SBlock(parseBlock());
			var eb:Null<WStmt> = null;
			if (eat("else")) {
				eb = is("if") ? parseStmt() : SBlock(parseBlock());
			}
			return SIf(cond, tb, eb);
		}
		if (eat("for")) {
			expect("(");
			var init:Null<WStmt> = null;
			if (!is(";")) init = (is("var") || is("let")) ? parseVarStmt(false) : parseAssignOrExprStmt(false);
			expect(";");
			var cond:Null<WExpr> = null;
			if (!is(";")) cond = parseExpr();
			expect(";");
			var update:Null<WStmt> = null;
			if (!is(")")) update = parseAssignOrExprStmt(false);
			expect(")");
			return SFor(init, cond, update, SBlock(parseBlock()));
		}
		if (eat("while")) {
			var hasParen = eat("(");
			var cond = parseExpr();
			if (hasParen) expect(")");
			return SWhile(cond, SBlock(parseBlock()));
		}
		if (eat("loop")) return SLoop(SBlock(parseBlock()));
		if (eat("break")) { eat(";"); return SBreak; }
		if (eat("continue")) { eat(";"); return SContinue; }
		if (eat("discard")) { eat(";"); return SDiscard; }
		return parseAssignOrExprStmt(true);
	}

	function parseVarStmt(semi:Bool):WStmt {
		var kw = advance().text;
		var isLet = kw == "let" || kw == "const";
		var name = advance().text;
		var type:Null<WType> = null;
		if (eat(":")) type = parseType();
		var init:Null<WExpr> = null;
		if (eat("=")) init = parseExpr();
		if (semi) eat(";");
		return SVar(name, type, init, isLet);
	}

	function parseAssignOrExprStmt(semi:Bool):WStmt {
		var e = parseExpr();
		var t = cur().text;
		if (t == "=" || t == "+=" || t == "-=" || t == "*=" || t == "/=" || t == "%=" || t == "&=" || t == "|=" || t == "^=") {
			advance();
			var rhs = parseExpr();
			if (semi) eat(";");
			return SAssign(e, t, rhs);
		}
		if (t == "++" || t == "--") {
			advance();
			if (semi) eat(";");
			return SAssign(e, t == "++" ? "+=" : "-=", EInt("1"));
		}
		if (semi) eat(";");
		return SExpr(e);
	}

	function parseExpr():WExpr return parseOr();

	function parseOr():WExpr {
		var e = parseAnd();
		while (eat("||")) e = EBinary("||", e, parseAnd());
		return e;
	}

	function parseAnd():WExpr {
		var e = parseBitOr();
		while (eat("&&")) e = EBinary("&&", e, parseBitOr());
		return e;
	}

	function parseBitOr():WExpr {
		var e = parseBitXor();
		while (eat("|")) e = EBinary("|", e, parseBitXor());
		return e;
	}

	function parseBitXor():WExpr {
		var e = parseBitAnd();
		while (eat("^")) e = EBinary("^", e, parseBitAnd());
		return e;
	}

	function parseBitAnd():WExpr {
		var e = parseEq();
		while (eat("&")) e = EBinary("&", e, parseEq());
		return e;
	}

	function parseEq():WExpr {
		var e = parseRel();
		while (is("==") || is("!=")) {
			var op = advance().text;
			e = EBinary(op, e, parseRel());
		}
		return e;
	}

	function parseRel():WExpr {
		var e = parseShift();
		while (is("<") || is(">") || is("<=") || is(">=")) {
			var op = advance().text;
			e = EBinary(op, e, parseShift());
		}
		return e;
	}

	function parseShift():WExpr {
		var e = parseAdd();
		while (is("<<") || is(">>")) {
			var op = advance().text;
			e = EBinary(op, e, parseAdd());
		}
		return e;
	}

	function parseAdd():WExpr {
		var e = parseMul();
		while (is("+") || is("-")) {
			var op = advance().text;
			e = EBinary(op, e, parseMul());
		}
		return e;
	}

	function parseMul():WExpr {
		var e = parseUnary();
		while (is("*") || is("/") || is("%")) {
			var op = advance().text;
			e = EBinary(op, e, parseUnary());
		}
		return e;
	}

	function parseUnary():WExpr {
		if (is("-") || is("!") || is("~") || is("&") || is("*")) {
			var op = advance().text;
			return EUnary(op, parseUnary());
		}
		return parsePostfix();
	}

	function parsePostfix():WExpr {
		var e = parsePrimary();
		while (true) {
			if (eat(".")) {
				var f = advance().text;
				e = EMember(e, f);
			} else if (eat("[")) {
				var idx = parseExpr();
				expect("]");
				e = EIndex(e, idx);
			} else {
				break;
			}
		}
		return e;
	}

	function parsePrimary():WExpr {
		var t = cur();
		if (t.kind == TNumber) {
			advance();
			var isFloat = t.text.indexOf(".") >= 0 || t.text.indexOf("e") >= 0 || t.text.indexOf("E") >= 0
				|| StringTools.endsWith(t.text, "f") || StringTools.endsWith(t.text, "h");
			return isFloat ? EFloat(t.text) : EInt(t.text);
		}
		if (t.text == "true" || t.text == "false") {
			advance();
			return EBool(t.text == "true");
		}
		if (eat("(")) {
			var inner = parseExpr();
			expect(")");
			return EParen(inner);
		}
		if (t.kind == TIdent) {
			var name = advance().text;
			// Generic type constructor like vec4<f32>(...), array<vec2<f32>, 3>(...), mat4x4<f32>(...)
			if (is("<") && isGenericCtor(name)) {
				var saved = pos;
				try {
					advance(); // '<'
					var targs:Array<WType> = [];
					var arrSize = -1;
					while (!is(">") && cur().kind != TEof) {
						if (name == "array" && targs.length == 1 && cur().kind == TNumber) {
							arrSize = Std.parseInt(advance().text) ?? -1;
						} else {
							targs.push(parseType());
						}
						eat(",");
					}
					expect(">");
					if (eat("(")) {
						var args = parseArgList();
						return ECall(name, targs, arrSize, args);
					}
					pos = saved;
				} catch (_:Dynamic) {
					pos = saved;
				}
			}
			if (eat("(")) {
				var args = parseArgList();
				return ECall(name, [], -1, args);
			}
			return EIdent(name);
		}
		advance();
		return EInt("0");
	}

	function parseArgList():Array<WExpr> {
		var args:Array<WExpr> = [];
		while (!is(")") && cur().kind != TEof) {
			args.push(parseExpr());
			eat(",");
		}
		expect(")");
		return args;
	}

	static function isGenericCtor(name:String):Bool {
		return name == "vec2" || name == "vec3" || name == "vec4"
			|| name == "mat2x2" || name == "mat3x3" || name == "mat4x4"
			|| name == "array" || name == "bitcast";
	}
}
