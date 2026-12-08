package helder.js.dom;

import helder.gfx.Stage;
import helder.js.dom.GlslEs;
import helder.js.dom.GlslEs.isMatrix;
import helder.js.dom.GlslEs.isSampler;
import helder.js.dom.GlslEs.rowsOf;
import helder.js.dom.GlslEs.scalarOf;
import helder.js.dom.GlslEs.slotsOf;

using StringTools;

// an expression's type (n: an array's length), what may be done with it and,
// of a constant scalar, its value
@:structInit
class GType {
	public final t:String;
	public var n:Int = 0;
	public var constant:Bool = false;
	public var value:Null<Float> = null;
	// what a write to it would change ("": it is a value)
	public var place:String = "";
	// where it comes from: "uniform", "attribute", "varying", "sampler", "call"
	public var from:String = "";
}

@:structInit
private class GSymbol {
	// a struct's name in the program ("": a variable)
	public var type:String = "";
	public var variable:Null<GType> = null;
}

// What GLSL ES refuses, asked by the parser as it reads: names and their
// scopes, the types of expressions, what WebGL 1 leaves out of loops and indices.
class GlslCheck {
	static final KEYWORDS1 = words("attribute const uniform varying break continue do for while if else in out inout float int void bool true false lowp mediump highp "
		+ "precision invariant discard return mat2 mat3 mat4 vec2 vec3 vec4 ivec2 ivec3 ivec4 bvec2 bvec3 bvec4 sampler2D samplerCube struct "
		+ "asm class union enum typedef template this packed goto switch default inline noinline volatile public static extern external interface flat long "
		+ "short double half fixed unsigned superp input output hvec2 hvec3 hvec4 dvec2 dvec3 dvec4 fvec2 fvec3 fvec4 sampler1D sampler3D sampler1DShadow "
		+ "sampler2DShadow sampler2DRect sampler3DRect sampler2DRectShadow sizeof cast namespace using");
	static final KEYWORDS3 = words("const uniform layout centroid flat smooth break continue do for while switch case default if else in out inout float int void bool true "
		+ "false invariant discard return mat2 mat3 mat4 mat2x2 mat2x3 mat2x4 mat3x2 mat3x3 mat3x4 mat4x2 mat4x3 mat4x4 vec2 vec3 vec4 ivec2 ivec3 ivec4 bvec2 "
		+ "bvec3 bvec4 uint uvec2 uvec3 uvec4 lowp mediump highp precision sampler2D sampler3D samplerCube sampler2DShadow samplerCubeShadow sampler2DArray "
		+ "sampler2DArrayShadow isampler2D isampler3D isamplerCube isampler2DArray usampler2D usampler3D usamplerCube usampler2DArray struct "
		+ "attribute varying coherent volatile restrict readonly writeonly resource atomic_uint noperspective patch sample subroutine common partition active "
		+ "asm class union enum typedef template this goto inline noinline public static extern external interface long short double half fixed unsigned "
		+ "superp input output hvec2 hvec3 hvec4 dvec2 dvec3 dvec4 fvec2 fvec3 fvec4 sampler3DRect filter image1D image2D image3D imageCube iimage1D iimage2D "
		+ "iimage3D iimageCube uimage1D uimage2D uimage3D uimageCube image1DArray image2DArray iimage1DArray iimage2DArray uimage1DArray uimage2DArray "
		+ "imageBuffer iimageBuffer uimageBuffer sampler1D sampler1DShadow sampler1DArray sampler1DArrayShadow isampler1D isampler1DArray usampler1D "
		+ "usampler1DArray sampler2DRect sampler2DRectShadow isampler2DRect usampler2DRect samplerBuffer isamplerBuffer usamplerBuffer sampler2DMS "
		+ "isampler2DMS usampler2DMS sampler2DMSArray isampler2DMSArray usampler2DMSArray sizeof cast namespace using");
	static final TYPES1 = words("void float int bool vec2 vec3 vec4 ivec2 ivec3 ivec4 bvec2 bvec3 bvec4 mat2 mat3 mat4 sampler2D samplerCube");
	static final TYPES3 = words("void float int uint bool vec2 vec3 vec4 ivec2 ivec3 ivec4 uvec2 uvec3 uvec4 bvec2 bvec3 bvec4 mat2 mat3 mat4 mat2x2 mat2x3 mat2x4 "
		+ "mat3x2 mat3x3 mat3x4 mat4x2 mat4x3 mat4x4 sampler2D sampler3D samplerCube sampler2DShadow samplerCubeShadow sampler2DArray sampler2DArrayShadow "
		+ "isampler2D isampler3D isamplerCube isampler2DArray usampler2D usampler3D usamplerCube usampler2DArray");

	// A built-in function's types, its result first. Of one size, 1 to 4: F
	// floats, I ints, U uints, B bools; of 2 to 4: V, J, W, C; scalars: f, i, u,
	// b; 2 and 3: vec2 and vec3; M a matrix, T its transpose, Q a square one.
	static final BUILTINS1 = table("radians degrees sin cos tan asin acos atan exp log exp2 log2 sqrt inversesqrt abs sign floor ceil fract normalize:FF;"
		+ "atan pow mod min max reflect:FFF;mod min max:FFf;clamp mix smoothstep faceforward:FFFF;clamp:FFff;mix refract:FFFf;step:FFF FfF;smoothstep:FffF;"
		+ "length:fF;distance dot:fFF;cross:333;matrixCompMult:MMM;lessThan lessThanEqual greaterThan greaterThanEqual equal notEqual:CVV CJJ;equal notEqual:CCC;"
		+ "any all:bC;not:CC");
	static final BUILTINS3 = table("sinh cosh tanh asinh acosh atanh trunc round roundEven:FF;abs sign:II;min max:III IIi UUU UUu;clamp:IIII IIii UUUU UUuu;mix:FFFB;"
		+ "isnan isinf:BF;modf:FFF;floatBitsToInt:IF;floatBitsToUint:UF;intBitsToFloat:FI;uintBitsToFloat:FU;packSnorm2x16 packUnorm2x16 packHalf2x16:u2;"
		+ "unpackSnorm2x16 unpackUnorm2x16 unpackHalf2x16:2u;outerProduct:M;transpose:TM;determinant:fQ;inverse:QQ;"
		+ "lessThan lessThanEqual greaterThan greaterThanEqual equal notEqual:CWW");
	static final DERIVATIVES = table("dFdx dFdy fwidth:FF");

	public final es3:Bool;
	public final structs = new Map<String, GStruct>();

	final stage:Stage;
	final extensions:Map<String, Bool>;
	final funcs:Array<GFunc>;
	final scopes:Array<Map<String, GSymbol>> = [new Map()];
	final precisions:Array<Map<String, String>> = [new Map()];
	// (ANGLE's limit of calls and expressions within each other: past it a driver's compiler runs out of stack)
	static inline var DEEPEST = 256;
	var nested = 0;

	// the functions each one calls
	final calls = new Map<String, Array<String>>();
	var inside:Null<GFunc> = null;
	var loops = 0;
	var switches = 0;
	// the loops' own variables (WebGL 1 lets no body write them)
	final counters:Array<GType> = [];
	var colorWritten = false;
	var dataWritten = false;

	public function new(es3:Bool, stage:Stage, extensions:Map<String, Bool>, funcs:Array<GFunc>) {
		this.es3 = es3;
		this.stage = stage;
		this.extensions = extensions;
		this.funcs = funcs;
		for (k => v in ["sampler2D" => "lowp", "samplerCube" => "lowp", "int" => stage == Vertex ? "highp" : "mediump"]) precisions[0].set(k, v);
		if (stage == Vertex) precisions[0].set("float", "highp");
	}

	static function words(s:String):Map<String, Bool>
		return [for (w in s.split(" ")) w => true];

	static function table(s:String):Map<String, Array<String>> {
		var out = new Map<String, Array<String>>();
		for (line in s.split(";")) {
			var parts = line.split(":");
			for (n in parts[0].split(" ")) out.set(n, (out.get(n) ?? []).concat(parts[1].split(" ")));
		}
		return out;
	}

	// ---- names

	public function keyword(name:String):Bool
		return (es3 ? KEYWORDS3 : KEYWORDS1).exists(name);

	// a name the program gives something
	public function named(name:String) {
		if (keyword(name)) throw '"$name" is a reserved word';
		if (name.startsWith("gl_") || name.startsWith("webgl_") || name.startsWith("_webgl_")) throw '"$name": the name is reserved';
	}

	public function enter() {
		scopes.push(new Map());
		precisions.push(new Map());
	}

	public function leave() {
		scopes.pop();
		precisions.pop();
	}

	function find(name:String):Null<GSymbol> {
		var i = scopes.length;
		while (--i >= 0) {
			var s = scopes[i].get(name);
			if (s != null) return s;
		}
		return null;
	}

	function add(name:String, s:GSymbol) {
		named(name);
		var scope = scopes[scopes.length - 1];
		if (scope.exists(name) || scopes.length == 1 && Lambda.exists(funcs, f -> f.name == name)) throw '"$name" is declared twice';
		scope.set(name, s);
	}

	// the program's name for a type (null: not one)
	public function type(name:String):Null<String> {
		if ((es3 ? TYPES3 : TYPES1).exists(name)) return name == "mat2x2" || name == "mat3x3" || name == "mat4x4" ? name.substr(0, 4) : name;
		var s = find(name);
		return s == null || s.type == "" ? null : s.type;
	}

	public function struct(name:String, fields:Array<GField>):GStruct {
		if (fields.length == 0) throw "a struct needs a member";
		for (f in fields) if (depth(f.type) >= 4) throw "structs are nested too deep";
		// (one of a scope's own may have another's name)
		var unique = name == "" ? "anon" : name;
		while (structs.exists(unique) || scalarOf(unique) != "" || isSampler(unique)) unique += "_";
		var s:GStruct = {name: unique, fields: fields, label: name};
		structs.set(unique, s);
		if (name != "") add(name, {type: unique});
		return s;
	}

	function depth(t:String):Int {
		var s = structs.get(t), d = 0;
		if (s != null) for (f in s.fields) d = Std.int(Math.max(d, depth(f.type)));
		return s == null ? 0 : d + 1;
	}

	function holds(t:String, what:GField->Bool):Bool {
		var s = structs.get(t);
		return s != null && Lambda.exists(s.fields, f -> what(f) || holds(f.type, what));
	}

	function opaque(t:String):Bool
		return isSampler(t) && !structs.exists(t) || holds(t, f -> isSampler(f.type) && !structs.exists(f.type));

	// ---- precision

	public function setPrecision(type:String, p:String) {
		if (type != "float" && type != "int" && !(isSampler(type) && this.type(type) != null)) throw 'no precision can be set for "$type"';
		precisions[precisions.length - 1].set(type, p);
	}

	// a declaration's precision: its own, or its type's here
	public function precision(type:String, given:String):String {
		if (type == "void" || structs.exists(type) || scalarOf(type) == "bool") {
			if (given != "") throw '"$type" has no precision';
			return "";
		}
		if (given != "") return given;
		var k = scalarOf(type);
		if (k == "uint") k = "int";
		if (k == "") k = type;
		var i = precisions.length;
		while (--i >= 0) if (precisions[i].exists(k)) return precisions[i].get(k);
		throw 'no precision is given for "$type"';
	}

	// ---- declarations

	public function variable(qual:String, type:String, name:String, n:Int, init:Null<GExpr>) {
		if (type == "void") throw '"$name" is void';
		var global = scopes.length == 1;
		if (n < 0) throw '"$name" needs a size';
		var sampler = opaque(type);
		if (sampler && qual != "uniform") throw "a sampler is a uniform or a parameter";
		var k = scalarOf(type);
		switch qual {
			case "attribute":
				if (stage != Vertex) throw "attributes are a vertex shader's";
				if (k == "" || k == "bool" || !es3 && k != "float" || n > 0) throw 'an attribute is no $type${n > 0 ? "[]" : ""}';
			case "varying":
				if (k == "bool" || !es3 && k != "float" || sampler) throw 'a varying is no $type';
			case "out":
				if (k == "" || k == "bool" || isMatrix(type)) throw 'an output is no $type';
			case _:
		}
		if (init == null && qual == "const") throw '"$name" needs a value';
		var value:Null<GType> = null;
		if (init != null) {
			if (qual != "const" && qual != "") throw '"$name" can have no initializer';
			if (n > 0 && !es3) throw "an array has no initializer";
			value = expr(init);
			if (value.t != type || value.n != n) throw '"$name" is ${label(type, n)}, its value ${label(value.t, value.n)}';
			if (!es3 && holds(type, f -> f.arraySize > 0)) throw "a struct with an array is not assigned";
			if (qual == "const" && !value.constant) throw 'the value of "$name" is not constant';
			if (qual == "" && global && !value.constant && (es3 || !steady(init))) throw 'the value of "$name" is not constant';
		}
		add(name, {
			variable: {
				t: type, n: n, constant: qual == "const", value: qual == "const" ? value.value : null, place: qual == "" || qual == "out" || qual == "varying" && stage == Vertex ? name : "",
				from: sampler ? "sampler" : qual == "const" || qual == "out" ? "" : qual
			}
		});
	}

	// (a WebGL 1 global may start as what uniforms and globals give)
	function steady(e:GExpr):Bool
		return switch e {
			case EInt(_) | EUint(_) | EFloat(_) | EBool(_): true;
			case EIdent(name): var v = ident(name); v.from != "attribute" && v.from != "varying" && (v.place == "" || find(name) != null);
			case EParen(x) | EMember(x, _) | ELength(x): steady(x);
			case EUnary(op, x, _): op != "++" && op != "--" && steady(x);
			case EIndex(a, b): steady(a) && steady(b);
			case EBinary(op, a, b): (!op.endsWith("=") || op == "==" || op == "!=" || op == "<=" || op == ">=") && steady(a) && steady(b);
			case ETernary(a, b, c): steady(a) && steady(b) && steady(c);
			case ECall(name, args): !name.startsWith("texture") && !Lambda.exists(funcs, f -> f.name == name) && Lambda.foreach(args, steady);
			case EArray(_, args): Lambda.foreach(args, steady);
		}

	public function member(f:String, type:String) {
		named(f);
		if (type == "void") throw '"$f" is void';
	}

	public function blockMember(name:String, type:String, n:Int) {
		if (opaque(type)) throw "a sampler is in no block";
		add(name, {variable: {t: type, n: n, from: "uniform"}});
	}

	public function blockInstance(name:String, block:GStruct)
		add(name, {variable: {t: block.name, from: "uniform"}});

	static final TEXTURES3 = ~/^(texture(Proj)?(Lod|Grad)?(Offset)?|textureSize|texelFetch(Offset)?)$/;

	// what is declared by a prototype or a definition
	public function func(f:GFunc) {
		if (f.name == "main" && (f.params.length > 0 || f.retType != "void")) throw "main() takes and returns nothing";
		named(f.name);
		if (scopes[0].exists(f.name)) throw '"${f.name}" is declared twice';
		if (structs.exists(f.retType) && opaque(f.retType) || isSampler(f.retType) && !structs.exists(f.retType) && f.retType != "void") throw "a function returns no sampler";
		if (!es3 && holds(f.retType, x -> x.arraySize > 0)) throw "a function returns no array";
		if (es3 && (BUILTINS1.exists(f.name) || BUILTINS3.exists(f.name) || DERIVATIVES.exists(f.name) || TEXTURES3.match(f.name))) throw '"${f.name}" is a built-in function';
		if (!es3 && builtin(f.name, [for (p in f.params) {t: p.type, n: p.arraySize}]) != null) throw '"${f.name}" is a built-in function';
		for (p in f.params) {
			if (p.type == "void") throw "a parameter is void";
			if (p.arraySize < 0) throw "an array parameter needs a size";
			if (opaque(p.type) && (p.qual == "out" || p.qual == "inout")) throw "a sampler is only passed in";
			if (p.isConst && (p.qual == "out" || p.qual == "inout")) throw "a const parameter is only passed in";
		}
		for (o in funcs) if (o.name == f.name && signature(o) == signature(f)) {
			if (o.retType != f.retType) throw '"${f.name}" returns two types';
			if (o.body != null && f.body != null) throw '"${f.name}" is defined twice';
			for (i in 0...f.params.length) if (way(o.params[i]) != way(f.params[i])) throw '"${f.name}" is declared in two ways';
		}
	}

	static function way(p:GParam):String
		return (p.isConst ? "const " : "") + (p.qual == "" ? "in" : p.qual);

	static function signature(f:GFunc):String
		return f.name + "(" + [for (p in f.params) p.type + "[" + p.arraySize].join(",");

	public function begin(f:GFunc) {
		inside = f;
		calls.set(signature(f), []);
		enter();
		for (p in f.params) if (p.named) add(p.name, {
			variable: {t: p.type, n: p.arraySize, place: p.isConst || opaque(p.type) ? "" : p.name, from: opaque(p.type) ? "sampler" : ""}
		});
	}

	public function end() {
		leave();
		inside = null;
	}

	// after the last line
	public function finish() {
		if (colorWritten && dataWritten) throw "gl_FragColor and gl_FragData are both written";
		// (how deep each one's calls go)
		var done = new Map<String, Int>();
		function walk(name:String, path:Array<String>):Int {
			if (path.contains(name)) throw "a function calls itself";
			if (done.exists(name)) return done.get(name);
			var to = calls.get(name);
			if (to == null) throw 'the function $name) has no body';
			var deep = 1;
			if (path.length < DEEPEST) for (n in to) deep = Std.int(Math.max(deep, walk(n, path.concat([name])) + 1));
			if (deep > DEEPEST || path.length >= DEEPEST) throw "the calls go too deep";
			done.set(name, deep);
			return deep;
		}
		for (name in calls.keys()) walk(name, []);
	}

	// ---- statements

	public function condition(e:GExpr):GType {
		var t = expr(e);
		if (t.t != "bool" || t.n > 0) throw "a condition is no bool";
		return t;
	}

	public function returned(e:Null<GExpr>) {
		var t:GType = e == null ? {t: "void"} : expr(e);
		if (e != null && inside.retType == "void" || t.t != inside.retType || t.n > 0) throw '"${inside.name}" returns ${inside.retType}, not ${label(t.t, t.n)}';
	}

	public function selected(e:GExpr) {
		var t = expr(e);
		if (t.t != "int" && t.t != "uint" || t.n > 0) throw "a switch is on an integer";
	}

	public function loop(on:Bool)
		loops += on ? 1 : -1;

	public function switching(on:Bool)
		switches += on ? 1 : -1;

	public function jump(word:String) {
		if (word == "discard" ? stage == Vertex : loops == 0 && (word == "continue" || switches == 0)) throw '"$word" has no place here';
		if (word == "case" && switches == 0) throw "a case outside a switch";
	}

	public function whileLoop()
		if (!es3) throw "while loops are not in WebGL 1";

	// WebGL 1's only loops: for (type i = constant; i < constant; i++)
	public function forLoop(init:Null<GStmt>, cond:Null<GExpr>, update:Null<GExpr>) {
		if (es3) return;
		var name = switch init {
			case SVarDecl(false, "int" | "float", [{name: n, init: v}]) if (v != null && expr(v).constant): n;
			case _: throw "a for loop starts with its counter at a constant";
		}
		function counter(e:GExpr):Bool
			return switch e {
				case EIdent(n): n == name;
				case _: false;
			}
		switch cond {
			case EBinary("<" | ">" | "<=" | ">=" | "==" | "!=", a, b) if (counter(a) && expr(b).constant):
			case _: throw "a for loop compares its counter with a constant";
		}
		switch update {
			case EUnary("++" | "--", x, _) if (counter(x)):
			case EBinary("+=" | "-=", x, by) if (counter(x) && expr(by).constant):
			case _: throw "a for loop steps its counter by a constant";
		}
		counters.push(find(name).variable);
	}

	public function forEnd()
		if (!es3) counters.pop();

	// ---- expressions

	function label(t:String, n:Int):String
		return (structs.get(t)?.label ?? t) + (n > 0 ? '[$n]' : "");

	public function constInt(e:GExpr):Null<Int> {
		var t = expr(e);
		return t.constant && t.value != null && (t.t == "int" || t.t == "uint") ? Std.int(t.value) : null;
	}

	function written(e:GExpr) {
		var t = expr(e);
		if (t.place == "") throw "what is written is no variable, or a read-only one";
		for (c in counters) if (root(e) == c) throw "a loop's counter is written in its body";
		if (t.place == "gl_FragColor") colorWritten = true;
		if (t.place == "gl_FragData") dataWritten = true;
		var x = e;
		while (true) switch x {
			case EParen(y): x = y;
			case EMember(o, f) if (!structs.exists(expr(o).t)):
				for (i in 0...f.length) if (f.indexOf(f.charAt(i), i + 1) >= 0) throw 'a component of "$f" is written twice';
				return;
			case _: return;
		}
	}

	function root(e:GExpr):Null<GType>
		return switch e {
			case EParen(x) | EMember(x, _) | EIndex(x, _): root(x);
			case EIdent(n): find(n)?.variable;
			case _: null;
		}

	public function expr(e:GExpr):GType {
		if (++nested > DEEPEST) throw "the expression is too complex";
		var t = typeOf(e);
		nested--;
		return t;
	}

	function typeOf(e:GExpr):GType {
		return switch e {
			case EInt(v): {t: "int", constant: true, value: integer(v)};
			case EUint(v): {t: "uint", constant: true, value: integer(v)};
			case EFloat(v): {t: "float", constant: true, value: Std.parseFloat(v)};
			case EBool(v): {t: "bool", constant: true, value: v ? 1 : 0};
			case EParen(x): expr(x);
			case EIdent(name): ident(name);
			case ELength(x):
				var t = expr(x);
				if (t.n == 0) throw "length() is an array's";
				{t: "int", constant: true, value: t.n};
			case EArray(type, args):
				var all = [for (a in args) expr(a)];
				for (a in all) if (a.t != type || a.n > 0) throw 'an array of $type holds no ${label(a.t, a.n)}';
				{t: type, n: args.length, constant: Lambda.foreach(all, a -> a.constant)};
			case EMember(o, f): field(expr(o), f);
			case EIndex(o, i): index(o, i);
			case EUnary(op, x, _): unary(op, x);
			case EBinary(op, a, b): binary(op, a, b);
			case ETernary(c, a, b):
				var k = condition(c), x = expr(a), y = expr(b);
				if (x.t != y.t || x.n != y.n) throw "the two values of ?: are of two types";
				if (!es3 && x.n > 0 || x.t == "void" && es3 || opaque(x.t)) throw '?: gives no ${label(x.t, x.n)}';
				{t: x.t, n: x.n, constant: k.constant && x.constant && y.constant, value: k.value == null ? null : k.value != 0 ? x.value : y.value};
			case ECall(name, args): call(name, args);
		}
	}

	static function integer(v:String):Null<Float> {
		if (v.length > 1 && v.charAt(0) == "0" && v.charAt(1).toLowerCase() != "x") {
			var n = 0;
			for (i in 1...v.length) n = n * 8 + (v.fastCodeAt(i) - 48);
			return n;
		}
		return Std.parseInt(v);
	}

	function ident(name:String):GType {
		var s = find(name);
		if (s != null) {
			if (s.variable == null) throw '"$name" is a type';
			return s.variable;
		}
		var vertex = stage == Vertex;
		inline function read(t:String, ok:Bool):Null<GType>
			return ok ? {t: t, from: "varying"} : null;
		inline function write(t:String, ok:Bool):Null<GType>
			return ok ? {t: t, place: name} : null;
		inline function limit(n:Int):Null<GType>
			return {t: "int", constant: true, value: n};
		var r:Null<GType> = switch name {
			case "gl_Position": write("vec4", vertex);
			case "gl_PointSize": write("float", vertex);
			case "gl_VertexID" | "gl_InstanceID": read("int", vertex && es3);
			case "gl_FragCoord": read("vec4", !vertex);
			case "gl_FrontFacing": read("bool", !vertex);
			case "gl_PointCoord": read("vec2", !vertex);
			case "gl_FragColor": write("vec4", !vertex && !es3);
			case "gl_FragData": vertex || es3 ? null : {t: "vec4", n: drawBuffers(), place: name};
			case "gl_FragDepth": write("float", !vertex && es3);
			case "gl_FragDepthEXT": write("float", !vertex && extensions.exists("GL_EXT_frag_depth"));
			case "gl_MaxVertexAttribs" | "gl_MaxTextureImageUnits" | "gl_MaxVertexTextureImageUnits": limit(16);
			case "gl_MaxCombinedTextureImageUnits": limit(32);
			case "gl_MaxVertexUniformVectors" | "gl_MaxFragmentUniformVectors": limit(1024);
			case "gl_MaxVaryingVectors" if (!es3): limit(15);
			case "gl_MaxVertexOutputVectors" | "gl_MaxFragmentInputVectors" if (es3): limit(15);
			case "gl_MinProgramTexelOffset" if (es3): limit(-8);
			case "gl_MaxProgramTexelOffset" if (es3): limit(7);
			case "gl_MaxDrawBuffers": limit(es3 ? 8 : drawBuffers());
			case _: null;
		}
		if (r == null) throw '"$name" is not declared';
		return r;
	}

	function drawBuffers():Int
		return extensions.exists("GL_EXT_draw_buffers") ? 8 : 1;

	function field(o:GType, f:String):GType {
		if (o.n > 0) throw 'an array has no member "$f"';
		var s = structs.get(o.t);
		if (s != null) {
			for (x in s.fields) if (x.name == f)
				return {t: x.type, n: x.arraySize, constant: o.constant, place: o.place, from: isSampler(x.type) && !structs.exists(x.type) ? "sampler" : o.from};
			throw '"${s.label}" has no member "$f"';
		}
		var k = scalarOf(o.t), n = rowsOf(o.t);
		if (k == "" || isMatrix(o.t) || n == 1 || f.length > 4) throw 'no member "$f" in ${o.t}';
		var set = -1;
		for (i in 0...f.length) {
			var at = "xyzwrgbastpq".indexOf(f.charAt(i));
			if (at < 0 || at & 3 >= n || set >= 0 && at >> 2 != set) throw 'no member "$f" in ${o.t}';
			set = at >> 2;
		}
		return {t: vecOf(k, f.length), constant: o.constant, place: o.place, from: o.from};
	}

	static function vecOf(scalar:String, n:Int):String
		return n == 1 ? scalar : (switch scalar {
			case "int": "ivec";
			case "uint": "uvec";
			case "bool": "bvec";
			case _: "vec";
		}) + n;

	function index(o:GExpr, i:GExpr):GType {
		var x = expr(o), k = expr(i);
		if (k.t != "int" && k.t != "uint" || k.n > 0) throw "an index is an integer";
		var vector = x.n == 0 && !isMatrix(x.t) && scalarOf(x.t) != "" && rowsOf(x.t) > 1;
		var size = x.n > 0 ? x.n : isMatrix(x.t) ? slotsOf(x.t) : vector ? rowsOf(x.t) : 0;
		if (size == 0) throw '${label(x.t, 0)} has no elements';
		if (k.constant && k.value != null && (k.value < 0 || k.value >= size)) throw 'the index ${k.value} is outside ${label(x.t, x.n)}';
		if (!k.constant) {
			if (!es3 && !(stage == Vertex && x.from == "uniform") && !stepped(i)) throw "an index is not constant";
			if (es3 && (x.from == "sampler" || x.place != "" && find(x.place) == null)) throw "a sampler's index is not constant";
		}
		return {t: x.n > 0 ? x.t : isMatrix(x.t) ? "vec" + rowsOf(x.t) : scalarOf(x.t), constant: x.constant && k.constant, place: x.place, from: x.from};
	}

	// (made of constants and the loops' counters)
	function stepped(e:GExpr):Bool
		return switch e {
			case EIdent(n): var v = find(n)?.variable; ident(n).constant || counters.contains(v);
			case EParen(x) | EMember(x, _) | ELength(x): stepped(x);
			case EUnary(op, x, _): op != "++" && op != "--" && stepped(x);
			case EBinary(_, a, b) | EIndex(a, b): stepped(a) && stepped(b);
			case ETernary(a, b, c): stepped(a) && stepped(b) && stepped(c);
			case ECall(name, args): !name.startsWith("texture") && !Lambda.exists(funcs, f -> f.name == name) && Lambda.foreach(args, stepped);
			case EArray(_, args): Lambda.foreach(args, stepped);
			case _: true;
		}

	function unary(op:String, e:GExpr):GType {
		var x = expr(e), k = scalarOf(x.t);
		var ok = x.n == 0 && switch op {
			case "!": x.t == "bool";
			case "~": es3 && (k == "int" || k == "uint");
			case _: k != "" && k != "bool";
		}
		if (!ok) throw '"$op" takes no ${label(x.t, x.n)}';
		if (op == "++" || op == "--") {
			written(e);
			return {t: x.t};
		}
		return {t: x.t, constant: x.constant, value: x.value == null ? null : switch op {
			case "-": -x.value;
			case "!": x.value == 0 ? 1 : 0;
			case "~": ~Std.int(x.value);
			case _: x.value;
		}};
	}

	function binary(op:String, a:GExpr, b:GExpr):GType {
		var x = expr(a), y = expr(b);
		function bad():Dynamic
			throw '"$op" takes no ${label(x.t, x.n)} and ${label(y.t, y.n)}';
		var constant = x.constant && y.constant, u:Null<Float> = x.value, v:Null<Float> = y.value, known = u != null && v != null;
		inline function truth(r:Bool):Null<Float>
			return known ? (r ? 1 : 0) : null;
		switch op {
			case ",":
				return {t: y.t, n: y.n, constant: constant && !es3, value: y.value};
			case "=":
				if (x.t != y.t || x.n != y.n || opaque(x.t) || x.t == "void") bad();
				if (!es3 && (x.n > 0 || holds(x.t, f -> f.arraySize > 0))) throw "an array is not assigned";
				written(a);
				return {t: x.t, n: x.n};
			case "==" | "!=":
				if (x.t != y.t || x.n != y.n || opaque(x.t) || x.t == "void") bad();
				if (!es3 && (x.n > 0 || holds(x.t, f -> f.arraySize > 0))) throw "an array is not compared";
				return {t: "bool", constant: constant, value: truth((u == v) == (op == "=="))};
			case "<" | ">" | "<=" | ">=":
				if (x.t != y.t || x.n + y.n > 0 || x.t != "int" && x.t != "float" && x.t != "uint") bad();
				return {t: "bool", constant: constant, value: !known ? null : truth(op == "<" ? u < v : op == ">" ? u > v : op == "<=" ? u <= v : u >= v)};
			case "&&" | "||" | "^^":
				if (x.t != "bool" || y.t != "bool" || x.n + y.n > 0) bad();
				return {t: "bool", constant: constant, value: !known ? null : truth(op == "&&" ? u + v == 2 : op == "||" ? u + v > 0 : u != v)};
			case _:
		}
		var assign = op.endsWith("="), plain = assign ? op.substr(0, op.length - 1) : op;
		var kx = scalarOf(x.t), ky = scalarOf(y.t), mx = isMatrix(x.t), my = isMatrix(y.t);
		var sx = !mx && rowsOf(x.t) == 1, sy = !my && rowsOf(y.t) == 1;
		if (x.n + y.n > 0 || kx == "" || ky == "" || kx == "bool" || ky == "bool") bad();
		var shift = plain == "<<" || plain == ">>", bits = shift || plain == "%" || plain == "&" || plain == "|" || plain == "^";
		if (bits && (!es3 || kx == "float" || ky == "float") || !shift && kx != ky) bad();
		var t:String = if (shift) (sy || x.t.charAt(x.t.length - 1) == y.t.charAt(y.t.length - 1)) && !(sx && !sy) ? x.t : bad();
		else if (sy) x.t;
		else if (sx) y.t;
		else if (plain == "*" && (mx || my)) {
			var columns = mx ? slotsOf(x.t) : rowsOf(x.t), rows = rowsOf(y.t);
			if (columns != rows) bad();
			!mx ? "vec" + slotsOf(y.t) : !my ? "vec" + rowsOf(x.t) : matrix(slotsOf(y.t), rowsOf(x.t));
		} else x.t == y.t ? x.t : bad();
		if (assign) {
			if (t != x.t) bad();
			written(a);
			return {t: t};
		}
		var value:Null<Float> = null;
		if (known) {
			var whole = kx != "float", i = Std.int(u), j = Std.int(v);
			value = switch plain {
				case "+": u + v;
				case "-": u - v;
				case "*": u * v;
				case "/": v == 0 ? null : whole ? Std.int(u / v) : u / v;
				case "%": j == 0 ? null : i % j;
				case "<<": i << j;
				case ">>": i >> j;
				case "&": i & j;
				case "|": i | j;
				case _: i ^ j;
			}
		}
		return {t: t, constant: constant, value: value};
	}

	static function matrix(cols:Int, rows:Int):String
		return cols == rows ? "mat" + cols : 'mat${cols}x$rows';

	function call(name:String, args:Array<GExpr>):GType {
		var types = [for (a in args) expr(a)], constant = Lambda.foreach(types, t -> t.constant);
		for (t in types) if (t.t == "void") throw '"$name" is given nothing';
		var s = structs.get(name);
		if (s != null) {
			if (types.length != s.fields.length) throw '"${s.label}" has ${s.fields.length} members';
			if (opaque(name)) throw "a struct with a sampler is not made";
			for (i in 0...types.length) if (types[i].t != s.fields[i].type || types[i].n != s.fields[i].arraySize) throw '"${s.label}.${s.fields[i].name}" is no ${label(types[i].t, types[i].n)}';
			return {t: name, constant: constant};
		}
		var own = Lambda.exists(funcs, f -> f.name == name);
		if (!own && scalarOf(name) != "") {
			construct(name, types);
			var v = types.length == 1 && name.indexOf("vec") < 0 && !isMatrix(name) ? types[0].value : null;
			return {t: name, constant: constant, value: v == null ? null : name == "bool" ? (v != 0 ? 1 : 0) : name == "float" ? v : Std.int(v)};
		}
		if (find(name) != null) throw '"$name" is not a function';
		for (f in funcs) if (f.name == name && f.params.length == args.length) {
			var fits = true;
			for (i in 0...args.length) if (f.params[i].type != types[i].t || f.params[i].arraySize != types[i].n) fits = false;
			if (!fits) continue;
			for (i in 0...args.length) if (f.params[i].qual == "out" || f.params[i].qual == "inout") written(args[i]);
			if (inside != null) calls.get(signature(inside)).push(signature(f));
			return {t: f.retType, from: "call"};
		}
		var t = builtin(name, types);
		if (t == null) throw 'no function "$name" takes ' + [for (t in types) label(t.t, t.n)].join(", ");
		if (name == "modf") written(args[1]);
		var v = [for (t in types) t.value], one = types.length > 0 && Lambda.foreach(types, t -> t.value != null);
		return {t: t, constant: constant && !textureName(name), value: !one ? null : switch name {
			case "max": Math.max(v[0], v[1]);
			case "min": Math.min(v[0], v[1]);
			case "abs": Math.abs(v[0]);
			case "floor": Math.ffloor(v[0]);
			case "ceil": Math.fceil(v[0]);
			case _: null;
		}};
	}

	function construct(t:String, args:Array<GType>) {
		if (args.length == 0) throw '"$t" needs a value';
		for (a in args) if (a.n > 0 || scalarOf(a.t) == "") throw '"$t" takes no ${label(a.t, a.n)}';
		var want = (isMatrix(t) ? slotsOf(t) : 1) * rowsOf(t);
		if (args.length == 1) {
			if (isMatrix(args[0].t) && isMatrix(t) || !isMatrix(args[0].t) && rowsOf(args[0].t) == 1) return;
			if (want == 1) return;
		}
		var have = 0;
		for (a in args) {
			if (isMatrix(t) && isMatrix(a.t)) throw "a matrix is made of one other";
			if (have >= want) throw 'too many values for "$t"';
			have += (isMatrix(a.t) ? slotsOf(a.t) : 1) * rowsOf(a.t);
		}
		if (have < want) throw 'too few values for "$t"';
		if (isMatrix(t) && args.length == 1 && have != want) throw 'too many values for "$t"';
	}

	// a built-in function's result (null: none takes these)
	function builtin(name:String, args:Array<GType>):Null<String> {
		for (a in args) if (a.n > 0) return null;
		if (textureName(name)) return texture(name, args);
		if (name == "outerProduct" && es3) return args.length == 2 && Lambda.foreach(args, a -> a.t.startsWith("vec")) ? matrix(rowsOf(args[1].t), rowsOf(args[0].t)) : null;
		var lists = [BUILTINS1.get(name)];
		if (es3) lists.push(BUILTINS3.get(name));
		if (stage == Fragment && (es3 || extensions.exists("GL_OES_standard_derivatives"))) lists.push(DERIVATIVES.get(name));
		for (list in lists) if (list != null) for (form in list) {
			if (form.length != args.length + 1) continue;
			for (n in 1...5) {
				if (Lambda.foreach([for (i in 0...args.length) i], i -> fits(form.charAt(i + 1), n, args[i].t, args[0].t))) return switch form.charAt(0) {
					case "M" | "Q": args[0].t;
					case "T": matrix(rowsOf(args[0].t), slotsOf(args[0].t));
					case c: typed(c, n);
				}
			}
		}
		return null;
	}

	static function typed(c:String, n:Int):String
		return switch c {
			case "F" | "V": vecOf("float", n);
			case "I" | "J": vecOf("int", n);
			case "U" | "W": vecOf("uint", n);
			case "B" | "C": vecOf("bool", n);
			case "f": "float";
			case "i": "int";
			case "u": "uint";
			case "b": "bool";
			case _: "vec" + c;
		}

	static function fits(c:String, n:Int, t:String, first:String):Bool
		return switch c {
			case "M": isMatrix(t) && t == first;
			case "Q": isMatrix(t) && t.length == 4;
			case "V" | "J" | "W" | "C": n > 1 && typed(c, n) == t;
			case _: typed(c, n) == t;
		}

	static function textureName(name:String):Bool
		return name.startsWith("texture") || name.startsWith("texelFetch");

	function texture(name:String, args:Array<GType>):Null<String> {
		if (args.length < 2) return name == "textureSize" ? null : null;
		var s = args[0].t, given = [for (i in 1...args.length) args[i].t].join(" "), fragment = stage == Fragment;
		if (!isSampler(s) || structs.exists(s)) return null;
		if (!es3) {
			var cube = name.startsWith("textureCube"), rest = name.substr(cube ? 11 : 9);
			if (!cube && !name.startsWith("texture2D") || s != (cube ? "samplerCube" : "sampler2D")) return null;
			var ext = rest.endsWith("EXT");
			if (ext) {
				if (!fragment || !extensions.exists("GL_EXT_shader_texture_lod")) return null;
				rest = rest.substr(0, rest.length - 3);
			}
			var proj = rest.startsWith("Proj") && !cube;
			if (proj) rest = rest.substr(4);
			var after = switch rest {
				case "" if (!ext): fragment ? ["", " float"] : [""];
				case "Lod" if (ext || !fragment): [" float"];
				case "Grad" if (ext): cube ? [" vec3 vec3"] : [" vec2 vec2"];
				case _: return null;
			}
			var at = cube ? ["vec3"] : proj ? ["vec3", "vec4"] : ["vec2"];
			for (p in at) for (x in after) if (given == p + x) return "vec4";
			return null;
		}
		var kind = s.substr(s.indexOf("ampler") + 6), shadow = kind.endsWith("Shadow");
		if (shadow) kind = kind.substr(0, kind.length - 6);
		var out = shadow ? "float" : vecOf(s.startsWith("i") ? "int" : s.startsWith("u") ? "uint" : "float", 4);
		var layered = kind == "2DArray", dims = kind == "2D" || layered ? 2 : 3, size = layered ? 3 : dims;
		if (name == "textureSize") return given == "int" ? "ivec" + (kind == "Cube" ? 2 : size) : null;
		var rest = name.replace("texture", ""), offset = rest.endsWith("Offset");
		if (offset) {
			if (kind == "Cube" || layered && shadow) return null;
			rest = rest.substr(0, rest.length - 6);
		}
		// (an offset within the limits, constant)
		var shift = offset ? " ivec" + dims : "";
		if (offset) {
			var o = args[args.length - (args[args.length - 1].t.startsWith("ivec") ? 1 : 2)];
			if (o == null || !o.constant) return null;
		}
		if (rest == "texelFetch") return !shadow && kind != "Cube" && given == 'ivec$size int$shift' ? out : null;
		var proj = rest.startsWith("Proj");
		if (proj) rest = rest.substr(4);
		if (proj && (kind == "Cube" || layered)) return null;
		var at = proj ? (kind == "3D" || shadow ? ["vec4"] : ["vec3", "vec4"]) : ["vec" + (shadow ? (kind == "2D" ? 3 : 4) : size)];
		var forms = switch rest {
			case "": fragment && !(shadow && layered) ? [shift, shift + " float"] : [shift];
			case "Lod" if (!shadow || kind == "2D"): [" float" + shift];
			case "Grad": [' vec$dims vec$dims' + shift];
			case _: return null;
		}
		for (p in at) for (x in forms) if (given == p + x) return out;
		return null;
	}
}
