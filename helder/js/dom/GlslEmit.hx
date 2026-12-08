package helder.js.dom;

import helder.js.dom.GlslEs;
import helder.js.dom.GlslEs.isMatrix;
import helder.js.dom.GlslEs.isSampler;
import helder.js.dom.GlslEs.rowsOf;
import helder.js.dom.GlslEs.scalarOf;
import helder.js.dom.GlslEs.slotsOf;

using StringTools;

// an expression written: its text and its type (n: an array's length, 0 none)
@:structInit
private class Typed {
	public final s:String;
	public final t:String;
	public var n:Int = 0;
	public var global:Bool = false;
}

// something in a uniform block: the vec4 it starts at (plus dyn, the
// indices' part), its component there
@:structInit
private class Mem {
	public final buf:String;
	public final offset:Int;
	public final dyn:String;
	public final t:String;
	public final n:Int;
}

// A stage as MSL or HLSL 5.0, from its parsed GLSL. Every name of the
// program's gets a prefix (v_, f_, S_), so none meets the language's own.
// Uniform blocks are arrays of vec4s, read at their std140 places.
// MSL: the stage is a struct, its globals members, its functions methods.
// HLSL: a GLSL matrix of C columns is a floatCxR whose rows are the
// columns, so m[i] is a column and products are written the other way round.
// Both draw upside down, so that a target's first row is GL's bottom one.
class GlslEmit {
	final unit:GlslParsed;
	final layout:GlslLayout;
	final outputs:Map<String, Int>;
	final msl:Bool;
	final isVS:Bool;
	final structs = new Map<String, GStruct>();
	final helpers = new Map<String, Bool>();
	final helperText = new StringBuf();
	var sb = new StringBuf();
	// what a function keeps besides its variables: the copies of its out arguments
	var temps:Array<String> = [];
	var count = 0;
	// the types in scope, the innermost last
	var scopes:Array<Map<String, Typed>> = [new Map()];
	final members = new Map<String, GPlace>();
	final instances = new Map<String, String>();
	final textures:Array<GlslTextureSlot>;

	public static function emit(unit:GlslParsed, link:GlslLinkResult, msl:Bool):String
		return new GlslEmit(unit, link, msl).run();

	function new(unit:GlslParsed, link:GlslLinkResult, msl:Bool) {
		this.unit = unit;
		this.msl = msl;
		layout = link.layout;
		outputs = link.outputs;
		isVS = unit.stage == Vertex;
		textures = isVS ? layout.vertexTextures : layout.fragmentTextures;
		for (s in unit.structs) structs.set(s.name, s);
		for (b in unit.blocks) {
			if (b.instance != null) instances.set(b.instance, b.name);
			else for (f in b.fields) members.set(f.name, layout.places.get(b.name + "." + f.name));
		}
		for (v in unit.vars) if (v.qual == "uniform" && !isSampler(v.type) && layout.places.exists(v.name)) {
			var p = layout.places.get(v.name);
			members.set(v.name, {block: p.block, offset: p.offset, type: v.type, arraySize: p.arraySize});
		}
	}

	// ---- names and types

	function type(t:String):String {
		if (structs.exists(t)) return "S_" + t;
		if (isSampler(t)) return texture(t);
		if (t == "void") return t;
		var k = scalarOf(t);
		if (k == "") throw 'unknown type "$t"';
		if (isMatrix(t)) return "float" + slotsOf(t) + "x" + rowsOf(t);
		return rowsOf(t) == 1 ? k : k + rowsOf(t);
	}

	function texture(t:String):String {
		var k = t.startsWith("i") ? "int" : t.startsWith("u") ? "uint" : "float";
		var kind = dims(t), shadow = t.endsWith("Shadow");
		if (msl) return (switch kind {
			case "3D": "texture3d";
			case "Cube": shadow ? "depthcube" : "texturecube";
			case "2DArray": shadow ? "depth2d_array" : "texture2d_array";
			case _: shadow ? "depth2d" : "texture2d";
		}) + '<$k>';
		return (switch kind {
			case "3D": "Texture3D";
			case "Cube": "TextureCube";
			case "2DArray": "Texture2DArray";
			case _: "Texture2D";
		}) + (shadow ? "<float>" : '<${k}4>');
	}

	function samplerType(t:String):String
		return msl ? "sampler" : t.endsWith("Shadow") ? "SamplerComparisonState" : "SamplerState";

	// 2D, 3D, Cube, 2DArray
	static function dims(t:String):String {
		var d = t.substr(t.indexOf("ampler") + 6);
		return d.endsWith("Shadow") ? d.substr(0, d.length - 6) : d;
	}

	// (a declaration: an array's MSL type holds its length)
	function declare(t:String, n:Int, name:String):String
		return n == 0 ? type(t) + " " + name : msl ? 'array<${type(t)}, $n> $name' : '${type(t)} $name[$n]';

	static function vecOf(scalar:String, n:Int):String
		return n == 1 ? scalar : (switch scalar {
			case "int": "ivec";
			case "uint": "uvec";
			case "bool": "bvec";
			case _: "vec";
		}) + n;

	function helper(name:String, text:String):String {
		if (!helpers.exists(name)) {
			helpers.set(name, true);
			helperText.add(text + "\n");
		}
		return name;
	}

	// ---- scopes

	function find(name:String):Null<Typed> {
		var i = scopes.length;
		while (--i >= 0) {
			var t = scopes[i].get(name);
			if (t != null) return t;
		}
		return null;
	}

	// (one that hides another gets a name of its own: C++ starts its scope before its value)
	function define(name:String, t:String, n:Int):String {
		var s = find(name) == null ? "v_" + name : 'v_${count++}_$name';
		scopes[scopes.length - 1].set(name, {s: s, t: t, n: n, global: scopes.length == 1});
		return s;
	}

	function zero(t:String, n:Int):String
		return msl ? (n > 0 ? 'array<${type(t)}, $n>{}' : structs.exists(t) ? type(t) + "{}" : type(t) + "(0)") : n > 0 ? '(${type(t)}[$n])0' : '(${type(t)})0';

	// ---- uniform memory

	function place(p:GPlace):Mem
		return {
			buf: "B" + (p.block < 0 ? 0 : isVS ? layout.blocks[p.block].vertexSlot : layout.blocks[p.block].fragmentSlot),
			offset: p.offset, dyn: "", t: p.type, n: p.arraySize
		};

	function mem(e:GExpr):Null<Mem> {
		switch e {
			case EParen(x):
				return mem(x);
			case EIdent(name):
				if (find(name) != null) return null;
				var p = members.get(name);
				return p == null ? null : place(p);
			case EMember(EIdent(name), field) if (find(name) == null && instances.exists(name)):
				var p = layout.places.get(instances.get(name) + "." + field);
				if (p == null) throw 'no member "$field" in "$name"';
				return place(p);
			case EMember(o, field_):
				var m = mem(o);
				if (m == null || m.n > 0) return null;
				var st = structs.get(m.t);
				if (st == null) return null;
				return field(m, st, field_);
			case EIndex(o, i):
				var m = mem(o);
				if (m == null) return null;
				var matrix = m.n == 0 && isMatrix(m.t);
				if (m.n == 0 && !matrix) return null;
				var t = matrix ? "vec" + rowsOf(m.t) : m.t;
				var step = matrix ? 16 : GlslEs.sizeOf(m.t, 1, structs), count = matrix ? slotsOf(m.t) : m.n;
				var k = literal(i);
				if (k != null) return {buf: m.buf, offset: m.offset + k * step, dyn: m.dyn, t: t, n: 0};
				// (an index outside stays in the block)
				var x = expr(i), index = 'clamp(int(${x.s}), 0, ${count - 1})';
				return {buf: m.buf, offset: m.offset, dyn: m.dyn + ' + $index * ${step >> 4}', t: t, n: 0};
			case _:
				return null;
		}
	}

	static function literal(e:GExpr):Null<Int>
		return switch e {
			case EInt(v) | EUint(v): Std.parseInt(v);
			case EParen(x): literal(x);
			case _: null;
		}

	function load(m:Mem):String {
		if (m.n > 0) {
			var step = GlslEs.sizeOf(m.t, 1, structs);
			return arrayOf(m.t, [for (i in 0...m.n) load({buf: m.buf, offset: m.offset + i * step, dyn: m.dyn, t: m.t, n: 0})]);
		}
		var st = structs.get(m.t);
		if (st != null) return construct(m.t, [for (f in st.fields) if (!isSampler(f.type)) load(field(m, st, f.name))]);
		if (isMatrix(m.t)) return type(m.t) + "(" + [for (c in 0...slotsOf(m.t)) '${m.buf}[${(m.offset >> 4) + c}${m.dyn}].' + "xyzw".substr(0, rowsOf(m.t))].join(", ") + ")";
		var v = '${m.buf}[${m.offset >> 4}${m.dyn}].' + "xyzw".substr((m.offset & 15) >> 2, rowsOf(m.t));
		return switch scalarOf(m.t) {
			case "int": msl ? 'as_type<${type(m.t)}>($v)' : 'asint($v)';
			case "uint": msl ? 'as_type<${type(m.t)}>($v)' : 'asuint($v)';
			case "bool": msl ? '(as_type<${type(vecOf("uint", rowsOf(m.t)))}>($v) != 0u)' : '(asuint($v) != 0u)';
			case _: v;
		}
	}

	function field(m:Mem, st:GStruct, name:String):Mem {
		var at = 0;
		for (f in st.fields) {
			var a = GlslEs.alignOf(f.type, f.arraySize, structs);
			at = (at + a - 1) & ~(a - 1);
			if (f.name == name) return {buf: m.buf, offset: m.offset + at, dyn: m.dyn, t: f.type, n: f.arraySize};
			at += GlslEs.sizeOf(f.type, f.arraySize, structs);
		}
		throw 'no member "$name" in "${m.t}"';
	}

	function construct(name:String, args:Array<String>):String {
		if (msl) return "S_" + name + "{" + args.join(", ") + "}";
		var fields = structs.get(name).fields.filter(f -> !isSampler(f.type)), k = 0;
		helper("mk_" + name, 'S_$name mk_$name(' + [for (f in fields) declare(f.type, f.arraySize, "a" + k++)].join(", ") + ') { S_$name r; '
			+ [for (i in 0...fields.length) 'r.v_${fields[i].name} = a$i; '].join("") + "return r; }");
		return 'mk_$name(' + args.join(", ") + ")";
	}

	function arrayOf(t:String, args:Array<String>):String {
		var n = args.length, h = type(t);
		if (msl) return 'array<$h, $n>{' + args.join(", ") + "}";
		helper('arr_${h}_$n', 'typedef $h A_${h}_$n[$n]; A_${h}_$n arr_${h}_$n(' + [for (i in 0...n) '$h a$i'].join(", ") + ') { $h r[$n] = {'
			+ [for (i in 0...n) 'a$i'].join(", ") + "}; return r; }");
		return 'arr_${h}_$n(' + args.join(", ") + ")";
	}

	// ---- expressions

	static function num(v:String):String {
		if (v.startsWith(".")) v = "0" + v;
		var e = v.toLowerCase().indexOf("e");
		var head = e < 0 ? v : v.substr(0, e);
		if (head.endsWith(".")) head += "0";
		if (head.indexOf(".") < 0) head += ".0";
		return head + (e < 0 ? "" : v.substr(e)) + "f";
	}

	// (octal and hex as written: C's own)
	function expr(e:GExpr):Typed {
		var m = mem(e);
		if (m != null) return {s: load(m), t: m.t, n: m.n};
		return switch e {
			case EInt(v): {s: v, t: "int"};
			case EUint(v): {s: v + "u", t: "uint"};
			case EFloat(v): {s: num(v), t: "float"};
			case EBool(v): {s: v ? "true" : "false", t: "bool"};
			case EParen(x): var r = expr(x); {s: "(" + r.s + ")", t: r.t, n: r.n};
			case EIdent(name): ident(name);
			case ELength(x): {s: Std.string(expr(x).n), t: "int"};
			case EArray(t, args): {s: arrayOf(t, [for (a in args) expr(a).s]), t: t, n: args.length};
			case EMember(o, f): member(expr(o), f);
			case EIndex(EIdent("gl_FragData"), i): {s: 'gl_FragData[${literal(i) != null ? expr(i).s : 'clamp(${expr(i).s}, 0, 7)'}]', t: "vec4"};
			case EIndex(o, i):
				var x = expr(o), k = expr(i);
				var t = x.n > 0 ? x.t : isMatrix(x.t) ? "vec" + rowsOf(x.t) : scalarOf(x.t);
				// (an index outside stays in the array)
				var size = x.n > 0 ? x.n : isMatrix(x.t) ? slotsOf(x.t) : rowsOf(x.t);
				{s: literal(i) != null ? '${x.s}[${k.s}]' : '${x.s}[clamp(int(${k.s}), 0, ${size - 1})]', t: t};
			case EUnary(op, x, post):
				var r = expr(x);
				if (msl && isMatrix(r.t) && op != "+") {s: turned(op, r, post), t: r.t};
				else {s: post ? '(${r.s}$op)' : '($op${r.s})', t: r.t};
			case ETernary(c, a, b):
				var x = expr(a), y = expr(b);
				{s: '(${expr(c).s} ? ${x.s} : ${y.s})', t: x.t, n: x.n};
			case EBinary(op, a, b): binary(op, a, b);
			case ECall(name, args): call(name, args);
		}
	}

	// (MSL's matrices have no unary operators)
	function turned(op:String, m:Typed, post:Bool):String {
		var h = type(m.t), c = slotsOf(m.t);
		if (op == "-") return '(${m.s} * -1.0f)';
		return helper('mstep$h', 'inline $h mstep$h(thread $h& m, float by, bool post) { $h old = m; for (int i = 0; i < $c; i++) m[i] += by; return post ? old : m; }')
			+ '(${m.s}, ${op == "++" ? "1.0f" : "-1.0f"}, $post)';
	}

	function ident(name:String):Typed {
		var v = find(name);
		if (v != null) return v;
		return switch name {
			case "gl_Position" | "gl_FragCoord" | "gl_FragColor": {s: name, t: "vec4"};
			case "gl_PointSize" | "gl_FragDepth": {s: name, t: "float"};
			case "gl_FragDepthEXT": {s: "gl_FragDepth", t: "float"};
			case "gl_FrontFacing": {s: name, t: "bool"};
			case "gl_PointCoord": {s: name, t: "vec2"};
			case "gl_VertexID" | "gl_InstanceID": {s: name, t: "int"};
			case "gl_MaxVertexAttribs" | "gl_MaxTextureImageUnits" | "gl_MaxVertexTextureImageUnits": {s: "16", t: "int"};
			case "gl_MaxCombinedTextureImageUnits": {s: "32", t: "int"};
			case "gl_MaxVaryingVectors" | "gl_MaxVertexOutputVectors" | "gl_MaxFragmentInputVectors": {s: "15", t: "int"};
			case "gl_MinProgramTexelOffset": {s: "(-8)", t: "int"};
			case "gl_MaxProgramTexelOffset": {s: "7", t: "int"};
			case "gl_MaxDrawBuffers": {s: Std.string(unit.buffers), t: "int"};
			case "gl_MaxVertexUniformVectors" | "gl_MaxFragmentUniformVectors": {s: "1024", t: "int"};
			case _: throw '"$name" is not declared';
		}
	}

	function member(o:Typed, f:String):Typed {
		var st = structs.get(o.t);
		if (st != null) {
			for (x in st.fields) if (x.name == f) return {s: '${o.s}.v_$f', t: x.type, n: x.arraySize};
			throw 'no member "$f" in "${o.t}"';
		}
		var sw = "";
		for (i in 0...f.length) {
			var at = "xyzwrgbastpq".indexOf(f.charAt(i));
			if (at < 0) throw 'no member "$f" in "${o.t}"';
			sw += "xyzw".charAt(at & 3);
		}
		// (a scalar of a block's is a component already)
		return {s: '${o.s}.$sw', t: vecOf(scalarOf(o.t), sw.length)};
	}

	function binary(op:String, a:GExpr, b:GExpr):Typed {
		var x = expr(a), y = expr(b);
		switch op {
			case ",":
				return {s: '(${x.s}, ${y.s})', t: y.t, n: y.n};
			case "==" | "!=":
				return {s: equal(x, y, op == "!="), t: "bool"};
			case "<" | ">" | "<=" | ">=" | "&&" | "||":
				return {s: '(${x.s} $op ${y.s})', t: "bool"};
			case "^^":
				return {s: '(${x.s} != ${y.s})', t: "bool"};
			case "=":
				return {s: '(${x.s} = ${y.s})', t: x.t, n: x.n};
			case _:
		}
		var assign = op.endsWith("="), plain = assign ? op.substr(0, op.length - 1) : op;
		var mx = isMatrix(x.t), my = isMatrix(y.t);
		if (plain == "*" && (mx && rowsOf(y.t) > 1 || my && rowsOf(x.t) > 1)) {
			var t = mx && my ? matrix(slotsOf(y.t), rowsOf(x.t)) : mx ? "vec" + rowsOf(x.t) : "vec" + slotsOf(y.t);
			var s = msl ? '(${x.s} * ${y.s})' : 'mul(${y.s}, ${x.s})';
			return {s: assign ? '(${x.s} = $s)' : s, t: t};
		}
		// (MSL's matrices add to matrices and multiply by scalars only)
		if (msl && (mx != my) && plain != "*") {
			var m = mx ? x : y, c = slotsOf(m.t), r = rowsOf(m.t);
			var fn = 'ms${plain == "+" ? "add" : plain == "-" ? "sub" : "div"}${mx ? "" : "r"}$c$r', mt = type(m.t);
			helper(fn, 'inline $mt $fn($mt m, float s) { return $mt(' + [for (i in 0...c) mx ? 'm[$i] $plain s' : 's $plain m[$i]'].join(", ") + "); }");
			var s = '$fn(${m.s}, ${mx ? y.s : x.s})';
			return {s: assign ? '(${x.s} = $s)' : s, t: m.t};
		}
		if (msl && mx && my && plain == "/") {
			var c = slotsOf(x.t), mt = type(x.t), fn = 'mdiv$mt';
			helper(fn, 'inline $mt $fn($mt a, $mt b) { return $mt(' + [for (i in 0...c) 'a[$i] / b[$i]'].join(", ") + "); }");
			var s = '$fn(${x.s}, ${y.s})';
			return {s: assign ? '(${x.s} = $s)' : s, t: x.t};
		}
		if (assign) return {s: '(${x.s} $op ${y.s})', t: x.t};
		return {s: '(${x.s} $op ${y.s})', t: mx || rowsOf(x.t) > 1 || plain == "<<" || plain == ">>" ? x.t : y.t};
	}

	static function matrix(cols:Int, rows:Int):String
		return cols == rows ? "mat" + cols : 'mat${cols}x$rows';

	function equal(x:Typed, y:Typed, not:Bool):String {
		var s = if (x.n > 0)
			"(" + [for (i in 0...x.n) equal({s: '${x.s}[$i]', t: x.t}, {s: '${y.s}[$i]', t: y.t}, false)].join(" && ") + ")";
		else if (structs.exists(x.t))
			"(" + [for (f in structs.get(x.t).fields) equal(member(x, f.name), member(y, f.name), false)].join(" && ") + ")";
		else if (isMatrix(x.t))
			"(" + [for (i in 0...slotsOf(x.t)) 'all(${x.s}[$i] == ${y.s}[$i])'].join(" && ") + ")";
		else if (rowsOf(x.t) > 1)
			'all(${x.s} == ${y.s})';
		else
			return '(${x.s} ${not ? "!=" : "=="} ${y.s})';
		return not ? '(!$s)' : s;
	}

	// x as a t: a scalar spread, components dropped, another scalar type
	function cast_(x:Typed, t:String):String {
		if (x.t == t) return x.s;
		var want = rowsOf(t), have = rowsOf(x.t), k = scalarOf(t);
		var s = have > want ? '${x.s}.' + "xyzw".substr(0, want) : x.s;
		if (have >= want && scalarOf(x.t) == k) return s;
		return msl ? '${type(t)}($s)' : '((${type(t)})($s))';
	}

	function constructor(t:String, args:Array<Typed>):Typed {
		var h = type(t);
		if (isMatrix(t)) return {s: matrixOf(t, args), t: t};
		var n = rowsOf(t), k = scalarOf(t);
		if (args.length == 1 && !isMatrix(args[0].t)) return {s: cast_(args[0], t), t: t};
		if (args.length == 1 && n == 1) return {s: cast_({s: args[0].s + "[0].x", t: "float"}, t), t: t};
		var parts:Array<String> = [], left = n;
		for (a in args) {
			if (left <= 0) break;
			if (isMatrix(a.t)) {
				for (c in 0...slotsOf(a.t)) if (left > 0) {
					var take = rowsOf(a.t) < left ? rowsOf(a.t) : left;
					parts.push(cast_({s: '${a.s}[$c].' + "xyzw".substr(0, take), t: vecOf("float", take)}, vecOf(k, take)));
					left -= take;
				}
				continue;
			}
			var take = rowsOf(a.t) < left ? rowsOf(a.t) : left;
			parts.push(cast_(a, vecOf(k, take)));
			left -= take;
		}
		if (left > 0) throw 'too few arguments for "$t"';
		return {s: '$h(' + parts.join(", ") + ")", t: t};
	}

	function matrixOf(t:String, args:Array<Typed>):String {
		var c = slotsOf(t), r = rowsOf(t), h = type(t);
		if (args.length == 1 && isMatrix(args[0].t)) {
			var from = args[0].t, fc = slotsOf(from), fr = rowsOf(from);
			if (from == t) return args[0].s;
			var fn = '${h}_from_${type(from)}';
			return helper(fn, '${msl ? "inline " : ""}$h $fn(${type(from)} m) { return $h(' + [
				for (i in 0...c) for (j in 0...r) i < fc && j < fr ? 'm[$i][$j]' : i == j ? "1.0f" : "0.0f"
			].join(", ") + "); }") + "(" + args[0].s + ")";
		}
		if (args.length == 1 && rowsOf(args[0].t) == 1) {
			var fn = h + "_diagonal";
			return helper(fn, '${msl ? "inline " : ""}$h $fn(float s) { return $h(' + [for (i in 0...c) for (j in 0...r) i == j ? "s" : "0.0f"].join(", ") + "); }")
				+ "(" + cast_(args[0], "float") + ")";
		}
		if (args.length == c && Lambda.foreach(args, a -> a.t == "vec" + r)) return h + "(" + [for (a in args) a.s].join(", ") + ")";
		var parts:Array<String> = [], first = "";
		// (what each does is done once, in their order)
		if (Lambda.exists(args, a -> a.s.indexOf("++") >= 0 || a.s.indexOf("--") >= 0 || a.s.indexOf(" = ") >= 0)) args = [for (a in args) {
			var t = "t" + count++;
			temps.push(declare(a.t, 0, t) + ";");
			first += '$t = ${a.s}, ';
			({s: t, t: a.t} : Typed);
		}];
		for (a in args) {
			if (rowsOf(a.t) == 1) parts.push(cast_(a, "float"));
			else for (i in 0...rowsOf(a.t)) parts.push('float(${a.s}.' + "xyzw".charAt(i) + ")");
		}
		if (parts.length < c * r) throw 'too few arguments for "$t"';
		return '($first$h(' + parts.slice(0, c * r).join(", ") + "))";
	}

	// a texture and its sampler, as an argument or a texture function's first
	function sampler(e:GExpr):{t:String, s:String, type:String} {
		switch e {
			case EParen(x):
				return sampler(x);
			case EIdent(name):
				var v = find(name);
				if (v != null && isSampler(v.t)) return {t: v.s, s: "s_" + v.s.substr(2), type: v.t};
			case EIndex(EIdent(name), i):
				var v = find(name), k = expr(i).s;
				if (v != null && isSampler(v.t)) return {t: '${v.s}[$k]', s: 's_${v.s.substr(2)}[$k]', type: v.t};
			case _:
		}
		// (a struct's: a texture of its own)
		var path = pathOf(e);
		for (t in textures) {
			if (t.name == path) return {t: "v_" + plain(t.name), s: "s_" + plain(t.name), type: t.type};
			if (t.size > 0 && path.startsWith(t.name + "[")) return {t: "v_" + plain(t.name) + path.substr(t.name.length), s: "s_" + plain(t.name) + path.substr(t.name.length), type: t.type};
		}
		throw "not a sampler";
	}

	static function pathOf(e:GExpr):String
		return switch e {
			case EParen(x): pathOf(x);
			case EIdent(n): n;
			case EMember(o, f): pathOf(o) + "." + f;
			case EIndex(o, i): pathOf(o) + '[${literal(i)}]';
			case _: "";
		}

	static function plain(name:String):String
		return name.replace("[", "_0").replace("].", "_").replace(".", "_0_");

	// A call with out arguments, MSL's being references: GLSL copies them, so
	// those that may be something else's too (or no reference can be had of)
	// go through a variable.
	function copied(f:GFunc, args:Array<GExpr>, parts:Array<String>, types:Array<Typed>):String {
		var before:Array<String> = [], after:Array<String> = [], seen:Array<String> = [];
		if (msl) for (i in 0...args.length) {
			var p = f.params[i];
			if (p.qual != "out" && p.qual != "inout") continue;
			var plain = switch args[i] {
				case EIdent(n): var v = find(n); v != null && !v.global && !seen.contains(n) && seen.push(n) > 0;
				case _: false;
			}
			if (plain) continue;
			var t = "t" + count++;
			temps.push(declare(p.type, p.arraySize, t) + ";");
			if (p.qual == "inout") before.push('$t = ${parts[i]}');
			after.push('${parts[i]} = $t');
			parts[i] = t;
		}
		var s = 'f_${f.name}(' + parts.join(", ") + ")";
		if (after.length == 0) return s;
		if (f.retType == "void") return "(" + before.concat([s]).concat(after).join(", ") + ")";
		var r = "t" + count++;
		temps.push(declare(f.retType, 0, r) + ";");
		return "(" + before.concat(['$r = $s']).concat(after).concat([r]).join(", ") + ")";
	}

	function call(name:String, args:Array<GExpr>):Typed {
		if (structs.exists(name)) return {s: construct(name, [for (a in args) expr(a).s]), t: name};
		var own = [for (f in unit.funcs) if (f.name == name) f];
		if (own.length == 0 && scalarOf(name) != "") return constructor(name, [for (a in args) expr(a)]);
		if (own.length > 0) {
			var parts:Array<String> = [], types:Array<Typed> = [];
			for (a in args) {
				var s = switch a {
					case EIdent(n) | EIndex(EIdent(n), _): var v = find(n); v != null && isSampler(v.t);
					case _: false;
				}
				if (s) {
					var x = sampler(a);
					parts.push(x.t + ", " + x.s);
					types.push({s: "", t: x.type});
				} else {
					var x = expr(a);
					parts.push(x.s);
					types.push(x);
				}
			}
			for (f in own) {
				if (f.params.length != args.length) continue;
				var fits = true;
				for (i in 0...args.length) if (f.params[i].type != types[i].t || f.params[i].arraySize != types[i].n) fits = false;
				if (fits) return {s: copied(f, args, parts, types), t: f.retType};
			}
		}
		if (name.startsWith("texture") || name.startsWith("texel")) return textureCall(name, args);
		return builtin(name, [for (a in args) expr(a)]);
	}

	function builtin(name:String, a:Array<Typed>):Typed {
		if (a.length == 0) throw '"$name" is not a function';
		var x = a[0], t = x.t;
		for (v in a) if (rowsOf(v.t) > rowsOf(t)) t = v.t;
		var h = isMatrix(t) ? "" : type(t), all = [for (v in a) v.s].join(", ");
		// (a scalar beside vectors spread; the types agree otherwise)
		function same(fn:String):Typed
			return {s: '$fn(' + [for (v in a) cast_(v, t)].join(", ") + ")", t: t};
		function generic(fn:String, body:String):Typed {
			var k = fn + "_" + h, p = "abcd";
			helper(k, (msl ? "inline " : "") + '$h $k(' + [for (i in 0...a.length) '$h ' + p.charAt(i)].join(", ") + ") { " + body.replace("T", h) + " }");
			return same(k);
		}
		function compare(op:String):Typed
			return {s: '(${x.s} $op ${a[1].s})', t: vecOf("bool", rowsOf(x.t))};
		function bits(to:String):Typed {
			var r = vecOf(to, rowsOf(x.t));
			return {s: msl ? 'as_type<${type(r)}>(${x.s})' : 'as$to(${x.s})', t: r};
		}
		if (rowsOf(t) == 1) switch name {
			case "normalize": return generic("g_normalize", "return sign(a);");
			case "reflect": return generic("g_reflect", "return a - 2.0f * b * a * b;");
			case "refract": return generic("g_refract", "float k = 1.0f - c * c * (1.0f - b * a * b * a); return k < 0.0f ? 0.0f : c * a - (c * b * a + sqrt(k)) * b;");
			case _:
		}
		return switch name {
			case "sin" | "cos" | "tan" | "asin" | "acos" | "sinh" | "cosh" | "tanh" | "exp" | "log" | "exp2" | "log2" | "sqrt" | "abs" | "floor" | "ceil" | "trunc"
				| "min" | "max" | "clamp" | "normalize" | "reflect": same(name);
			case "cross": {s: 'cross($all)', t: "vec3"};
			case "radians": {s: '(${x.s} * 0.017453292519943295f)', t: t};
			case "degrees": {s: '(${x.s} * 57.29577951308232f)', t: t};
			case "atan": a.length == 2 ? same("atan2") : same("atan");
			case "asinh": generic("g_asinh", "return log(a + sqrt(a * a + 1.0f));");
			case "acosh": generic("g_acosh", "return log(a + sqrt(a * a - 1.0f));");
			case "atanh": generic("g_atanh", "return 0.5f * log((1.0f + a) / (1.0f - a));");
			case "pow": same("pow");
			case "inversesqrt": same("rsqrt");
			case "sign": scalarOf(t) == "int" || !msl ? {s: cast_({s: 'sign(${cast_(x, vecOf("float", rowsOf(t)))})', t: vecOf("float", rowsOf(t))}, t), t: t} : same("sign");
			case "round": generic("g_round", "return floor(a + 0.5f);");
			case "roundEven": same(msl ? "rint" : "round");
			case "fract": generic("g_fract", "return a - floor(a);");
			case "mod": generic("g_mod", "return a - b * floor(a / b);");
			case "modf": {s: 'modf($all)', t: t};
			case "mix":
				if (scalarOf(a[2].t) == "bool") msl ? {s: 'select($all)', t: t} : {s: '(${a[2].s} ? ${a[1].s} : ${x.s})', t: t};
				else generic("g_mix", "return a + (b - a) * c;");
			case "step": generic("g_step", msl ? "return select(T(1.0f), T(0.0f), b < a);" : "return b < a ? (T)0.0f : (T)1.0f;");
			case "smoothstep": generic("g_smoothstep", "T t = clamp((c - a) / (b - a), 0.0f, 1.0f); return t * t * (3.0f - 2.0f * t);");
			case "isnan" | "isinf": {s: '$name(${x.s})', t: vecOf("bool", rowsOf(x.t))};
			case "floatBitsToInt": bits("int");
			case "floatBitsToUint": bits("uint");
			case "intBitsToFloat" | "uintBitsToFloat": bits("float");
			// (MSL's are of vectors)
			case "length": {s: msl && rowsOf(t) == 1 ? 'abs(${x.s})' : 'length(${x.s})', t: "float"};
			case "distance": {s: msl && rowsOf(t) == 1 ? 'abs(${x.s} - ${a[1].s})' : 'distance($all)', t: "float"};
			case "dot": {s: rowsOf(t) == 1 ? '(${x.s} * ${a[1].s})' : 'dot($all)', t: "float"};
			case "faceforward": {s: '(${rowsOf(t) == 1 ? '(${a[2].s} * ${a[1].s})' : 'dot(${a[2].s}, ${a[1].s})'} < 0.0f ? ${x.s} : -${x.s})', t: x.t};
			case "refract": {s: 'refract($all)', t: x.t};
			case "matrixCompMult":
				var m = type(x.t), fn = "mcomp" + m;
				msl ? {s: helper(fn, 'inline $m $fn($m a, $m b) { return $m(' + [for (i in 0...slotsOf(x.t)) 'a[$i] * b[$i]'].join(", ") + "); }") + '($all)', t: x.t}
					: {s: '(${x.s} * ${a[1].s})', t: x.t};
			case "outerProduct":
				var c = rowsOf(a[1].t), r = rowsOf(x.t), mt = matrix(c, r), m = type(mt), fn = "outer" + m;
				{s: helper(fn, (msl ? "inline " : "") + '$m $fn(float$r a, float$c b) { return $m(' + [for (i in 0...c) 'a * b[$i]'].join(", ") + "); }") + '($all)', t: mt};
			case "transpose": {s: 'transpose(${x.s})', t: matrix(rowsOf(x.t), slotsOf(x.t))};
			case "determinant": {s: 'determinant(${x.s})', t: "float"};
			case "inverse": {s: inverse(slotsOf(x.t)) + '(${x.s})', t: x.t};
			case "lessThan": compare("<");
			case "lessThanEqual": compare("<=");
			case "greaterThan": compare(">");
			case "greaterThanEqual": compare(">=");
			case "equal": compare("==");
			case "notEqual": compare("!=");
			case "any" | "all": {s: '$name(${x.s})', t: "bool"};
			case "not": {s: '(!${x.s})', t: x.t};
			case "dFdx" | "dFdxFine" | "dFdxCoarse": same(msl ? "dfdx" : "ddx");
			case "dFdy" | "dFdyFine" | "dFdyCoarse": same(msl ? "dfdy" : "ddy");
			case "fwidth": same("fwidth");
			case "packHalf2x16":
				{s: msl ? 'as_type<uint>(half2(${x.s}))' : helper("g_packHalf", "uint g_packHalf(float2 v) { uint2 h = f32tof16(v); return h.x | (h.y << 16); }") + '(${x.s})', t: "uint"};
			case "unpackHalf2x16":
				{s: msl ? 'float2(as_type<half2>(${x.s}))' : helper("g_unpackHalf", "float2 g_unpackHalf(uint v) { return f16tof32(uint2(v & 0xffffu, v >> 16)); }") + '(${x.s})', t: "vec2"};
			case "packUnorm2x16" | "packSnorm2x16":
				var u = name == "packUnorm2x16", lo = u ? "0.0f" : "-1.0f", k = u ? "65535.0f" : "32767.0f";
				{s: helper("g_" + name, '${msl ? "inline " : ""}uint g_$name(float2 v) { int2 i = int2(floor(clamp(v, $lo, 1.0f) * $k + 0.5f)); return (uint(i.x) & 0xffffu) | (uint(i.y) << 16); }')
					+ '(${x.s})', t: "uint"};
			case "unpackUnorm2x16":
				{s: helper("g_unpackUnorm", (msl ? "inline " : "") + "float2 g_unpackUnorm(uint v) { return float2(float(v & 0xffffu), float(v >> 16)) / 65535.0f; }") + '(${x.s})', t: "vec2"};
			case "unpackSnorm2x16":
				{s: helper("g_unpackSnorm", (msl ? "inline " : "") + "float2 g_unpackSnorm(uint v) { return clamp(float2(float(int(v << 16) >> 16), float(int(v) >> 16)) / 32767.0f, -1.0f, 1.0f); }")
					+ '(${x.s})', t: "vec2"};
			case _: throw '"$name" is not a function';
		}
	}

	function inverse(n:Int):String {
		var h = 'float${n}x$n', fn = "g_inverse" + n, head = (msl ? "inline " : "") + '$h $fn($h m) { ';
		return helper(fn, switch n {
			case 2: head + '$h r = $h(m[1][1], -m[0][1], -m[1][0], m[0][0]); return r * (1.0f / determinant(m)); }';
			case 3: head + 'float3 a = cross(m[1], m[2]), b = cross(m[2], m[0]), c = cross(m[0], m[1]); return transpose($h(a, b, c)) * (1.0f / dot(m[0], a)); }';
			case _:
				// (the cofactors, from the 2x2 determinants of the first and last two columns)
				head
					+ "float s0 = m[0][0] * m[1][1] - m[1][0] * m[0][1], s1 = m[0][0] * m[1][2] - m[1][0] * m[0][2], s2 = m[0][0] * m[1][3] - m[1][0] * m[0][3], "
					+ "s3 = m[0][1] * m[1][2] - m[1][1] * m[0][2], s4 = m[0][1] * m[1][3] - m[1][1] * m[0][3], s5 = m[0][2] * m[1][3] - m[1][2] * m[0][3], "
					+ "c5 = m[2][2] * m[3][3] - m[3][2] * m[2][3], c4 = m[2][1] * m[3][3] - m[3][1] * m[2][3], c3 = m[2][1] * m[3][2] - m[3][1] * m[2][2], "
					+ "c2 = m[2][0] * m[3][3] - m[3][0] * m[2][3], c1 = m[2][0] * m[3][2] - m[3][0] * m[2][2], c0 = m[2][0] * m[3][1] - m[3][0] * m[2][1]; "
					+ "float d = 1.0f / (s0 * c5 - s1 * c4 + s2 * c3 + s3 * c2 - s4 * c1 + s5 * c0); "
					+ '$h r = $h(m[1][1] * c5 - m[1][2] * c4 + m[1][3] * c3, -m[0][1] * c5 + m[0][2] * c4 - m[0][3] * c3, m[3][1] * s5 - m[3][2] * s4 + m[3][3] * s3, -m[2][1] * s5 + m[2][2] * s4 - m[2][3] * s3, '
					+ "-m[1][0] * c5 + m[1][2] * c2 - m[1][3] * c1, m[0][0] * c5 - m[0][2] * c2 + m[0][3] * c1, -m[3][0] * s5 + m[3][2] * s2 - m[3][3] * s1, m[2][0] * s5 - m[2][2] * s2 + m[2][3] * s1, "
					+ "m[1][0] * c4 - m[1][1] * c2 + m[1][3] * c0, -m[0][0] * c4 + m[0][1] * c2 - m[0][3] * c0, m[3][0] * s4 - m[3][1] * s2 + m[3][3] * s0, -m[2][0] * s4 + m[2][1] * s2 - m[2][3] * s0, "
					+ "-m[1][0] * c3 + m[1][1] * c1 - m[1][2] * c0, m[0][0] * c3 - m[0][1] * c1 + m[0][2] * c0, -m[3][0] * s3 + m[3][1] * s1 - m[3][2] * s0, m[2][0] * s3 - m[2][1] * s1 + m[2][2] * s0); return r * d; }";
		});
	}

	// ---- textures

	function textureCall(name:String, args:Array<GExpr>):Typed {
		var tex = sampler(args[0]), kind = dims(tex.type), shadow = tex.type.endsWith("Shadow");
		var a = [for (i in 1...args.length) expr(args[i])];
		var k = tex.type.startsWith("i") ? "int" : tex.type.startsWith("u") ? "uint" : "float";
		var out = shadow ? "float" : vecOf(k, 4);
		name = name.replace("EXT", "").replace("texture2D", "texture").replace("textureCube", "texture");

		if (name == "textureSize") {
			var lod = a.length > 0 ? a[0].s : "0", size = kind == "3D" || kind == "2DArray" ? 3 : 2;
			if (msl) {
				var w = '${tex.t}.get_width(uint($lod))', h = '${tex.t}.get_height(uint($lod))';
				var s = kind == "3D" ? 'int3($w, $h, ${tex.t}.get_depth(uint($lod)))' : kind == "2DArray" ? 'int3($w, $h, ${tex.t}.get_array_size())' : 'int2($w, $h)';
				return {s: s, t: "ivec" + size};
			}
			var tt = texture(tex.type), fn = "g_size_" + tex.type;
			helper(fn, 'int$size $fn($tt t, int l) { uint w, h, d, n; t.GetDimensions(uint(l), w, h, ${size == 3 ? "d, " : ""}n); return int$size(w, h${size == 3 ? ", d" : ""}); }');
			return {s: '$fn(${tex.t}, $lod)', t: "ivec" + size};
		}

		if (name.startsWith("texelFetch")) {
			var p = a[0].s, lod = a[1].s;
			if (name == "texelFetchOffset") p = '($p + ${size3(a[2], kind)})';
			var s = if (msl) kind == "2DArray" ? '${tex.t}.read(uint2(($p).xy), uint(($p).z), uint($lod))' : '${tex.t}.read(uint${kind == "3D" ? 3 : 2}($p), uint($lod))';
				else '${tex.t}.Load(int${kind == "2D" ? 3 : 4}($p, $lod))';
			return {s: s, t: out};
		}

		// the coordinate, what it is compared with, and the arguments after it
		var p = a[0], n = rowsOf(p.t), rest = a.slice(1);
		var at = p.s, ref = "";
		var dim = kind == "2D" || kind == "2DArray" ? 2 : 3;
		if (name.indexOf("Proj") >= 0) {
			name = name.replace("Proj", "");
			var q = '($at).' + "xyzw".charAt(n - 1);
			if (shadow) ref = '(($at).z / $q)';
			at = '(($at).${"xyzw".substr(0, dim)} / $q)';
		} else if (shadow) {
			ref = '($at).' + "xyzw".charAt(n - 1);
			at = '($at).' + "xyzw".substr(0, n - 1);
		}
		var lod:Null<String> = null, bias:Null<String> = null, grad:Null<Array<String>> = null, offset:Null<String> = null;
		if (name.startsWith("textureLod")) lod = rest.shift().s;
		if (name.startsWith("textureGrad")) grad = [rest.shift().s, rest.shift().s];
		if (name.endsWith("Offset")) offset = rest.shift().s;
		if (rest.length > 0) bias = rest[0].s;
		if (isVS && lod == null && grad == null) lod = "0.0f";

		if (msl) {
			var parts = [tex.s];
			if (kind == "2DArray") {
				parts.push('($at).xy');
				parts.push('uint(max(rint(($at).z), 0.0f))');
			} else
				parts.push(at);
			if (shadow) parts.push(ref);
			// (a comparison at another level than the first: Metal's of a macOS GPU take level(0) or none)
			if (lod != null) parts.push('level($lod)');
			else if (grad != null) parts.push('gradient${kind == "3D" ? "3d" : kind == "Cube" ? "cube" : "2d"}(${grad[0]}, ${grad[1]})');
			else if (bias != null && !shadow) parts.push('bias($bias)');
			if (offset != null) parts.push(offset);
			return {s: '${tex.t}.${shadow ? "sample_compare" : "sample"}(' + parts.join(", ") + ")", t: out};
		}
		var parts = [tex.s, at];
		if (shadow) {
			parts.push(ref);
			if (offset != null) parts.push(offset);
			return {s: '${tex.t}.${lod != null || grad != null ? "SampleCmpLevelZero" : "SampleCmp"}(' + parts.join(", ") + ")", t: out};
		}
		// (D3D11 samples no integers: the nearest texel read)
		if (k != "float") {
			if (kind == "Cube") throw "integer cube textures are not supported";
			var size = textureCall("textureSize", [args[0], EInt("0")]).s, c = kind == "3D" ? 3 : 2;
			var xy = 'int$c(floor(frac(($at).${"xyz".substr(0, c)}) * float$c(($size).${"xyz".substr(0, c)})))';
			return {s: '${tex.t}.Load(int${kind == "2D" ? 3 : 4}($xy, ${kind == "2DArray" ? 'int(($at).z + 0.5f), ' : ""}0))', t: out};
		}
		var fn = "Sample";
		if (lod != null) {
			fn = "SampleLevel";
			parts.push(lod);
		} else if (grad != null) {
			fn = "SampleGrad";
			parts.push(grad[0]);
			parts.push(grad[1]);
		} else if (bias != null) {
			fn = "SampleBias";
			parts.push(bias);
		}
		if (offset != null) parts.push(offset);
		return {s: '${tex.t}.$fn(' + parts.join(", ") + ")", t: out};
	}

	static function size3(o:Typed, kind:String):String
		return kind == "2DArray" ? 'int3(${o.s}, 0)' : o.s;

	// ---- statements

	function block(stmts:Array<GStmt>, indent:String) {
		scopes.push(new Map());
		for (s in stmts) stmt(s, indent);
		scopes.pop();
	}

	function body(s:GStmt, indent:String) {
		sb.add(" {\n");
		switch s {
			case SBlock(stmts): block(stmts, indent + "\t");
			case _: block([s], indent + "\t");
		}
		sb.add(indent + "}");
	}

	function variable(t:String, it:GDeclItem):String {
		var init = it.init == null ? "" : " = " + expr(it.init).s;
		if (init == "") init = " = " + zero(t, it.arraySize);
		return declare(t, it.arraySize, define(it.name, t, it.arraySize)) + init;
	}

	function stmt(s:GStmt, indent:String) {
		sb.add(indent);
		switch s {
			case SBlock(stmts):
				sb.add("{\n");
				block(stmts, indent + "\t");
				sb.add(indent + "}");
			case SVarDecl(_, t, items):
				sb.add([for (it in items) variable(t, it) + ";"].join(" "));
			case SExpr(e):
				sb.add(expr(e).s + ";");
			case SReturn(e):
				sb.add(e == null ? "return;" : "return " + expr(e).s + ";");
			case SIf(c, t, e):
				sb.add("if (" + expr(c).s + ")");
				body(t, indent);
				if (e != null) {
					sb.add(" else");
					body(e, indent);
				}
			case SFor(init, c, u, b):
				// (its variables in a block of their own: HLSL's for has no scope)
				scopes.push(new Map());
				sb.add("{ ");
				switch init {
					case null:
					case SVarDecl(_, t, items): sb.add([for (it in items) variable(t, it) + "; "].join(""));
					case SExpr(e): sb.add(expr(e).s + "; ");
					case _:
				}
				sb.add("for (; " + (c == null ? "" : expr(c).s) + "; " + (u == null ? "" : expr(u).s) + ")");
				body(b, indent);
				sb.add(" }");
				scopes.pop();
			case SWhile(c, b):
				sb.add("while (" + expr(c).s + ")");
				body(b, indent);
			case SDoWhile(b, c):
				sb.add("do");
				body(b, indent);
				sb.add(" while (" + expr(c).s + ");");
			case SSwitch(e, stmts):
				// (its variables before it: a case is not jumped to past one)
				sb.add("{ ");
				var on = expr(e).s, inner:Array<GStmt> = [];
				scopes.push(new Map());
				for (s in stmts) switch s {
					case SVarDecl(_, t, items):
						for (it in items) {
							sb.add(declare(t, it.arraySize, define(it.name, t, it.arraySize)) + " = " + zero(t, it.arraySize) + "; ");
							if (it.init != null) inner.push(SExpr(EBinary("=", EIdent(it.name), it.init)));
						}
					case _: inner.push(s);
				}
				sb.add("switch (" + on + ") {\n");
				for (s in inner) stmt(s, indent + "\t");
				// (a last label needs a statement)
				sb.add(indent + "\tbreak;\n" + indent + "} }");
				scopes.pop();
			case SCase(e):
				sb.add(e == null ? "default:" : "case " + expr(e).s + ":");
			case SBreak:
				sb.add("break;");
			case SContinue:
				sb.add("continue;");
			case SDiscard:
				sb.add(msl ? "discard_fragment();" : "discard;");
		}
		sb.add("\n");
	}

	function func(f:GFunc) {
		scopes.push(new Map());
		var params = [for (p in f.params) {
			var v = define(p.name, p.type, p.arraySize);
			if (isSampler(p.type)) declare(p.type, p.arraySize, v) + ", " + (p.arraySize == 0 ? '${samplerType(p.type)} s_${v.substr(2)}'
				: msl ? 'array<sampler, ${p.arraySize}> s_${v.substr(2)}' : '${samplerType(p.type)} s_${v.substr(2)}[${p.arraySize}]');
			else if (p.qual != "out" && p.qual != "inout") declare(p.type, p.arraySize, v);
			else if (msl) "thread " + declare(p.type, p.arraySize, "&" + v);
			else p.qual + " " + declare(p.type, p.arraySize, v);
		}];
		sb.add('${type(f.retType)} f_${f.name}(' + params.join(", ") + ")" + (msl ? " thread" : ""));
		if (f.body == null) sb.add(";\n");
		else {
			var all = sb;
			sb = new StringBuf();
			temps = [];
			block(f.body, "\t");
			all.add(" {\n" + temps.join("\n") + "\n" + sb.toString() + "}\n");
			sb = all;
		}
		scopes.pop();
	}

	// (an initializer the compiler can work out: a constant of the program's, not made by every invocation)
	function constant(e:GExpr, known:Map<String, Bool>):Bool
		return switch e {
			case EInt(_) | EUint(_) | EFloat(_) | EBool(_): true;
			case EIdent(n): known.exists(n);
			case EParen(x): constant(x, known);
			case EUnary(op, x, _): op != "++" && op != "--" && constant(x, known);
			case EBinary(op, a, b): (op == "+" || op == "-" || op == "*" || op == "/") && constant(a, known) && constant(b, known);
			case ECall(n, args): !isMatrix(n) && scalarOf(n) != "" && Lambda.foreach(args, a -> constant(a, known));
			case EArray(_, args): Lambda.foreach(args, a -> constant(a, known));
			case _: false;
		}

	// ---- the stage

	function run():String {
		var uses = n -> unit.used.exists(n);
		// what the shader writes: its outputs, gl_FragColor or gl_FragData
		var outs = [for (v in unit.vars) if (v.qual == "out") v];
		var colors:Array<{name:String, type:String, index:Int}> = [];
		if (!isVS) {
			for (v in outs) for (i in 0...(v.arraySize > 0 ? v.arraySize : 1))
				colors.push({name: "v_" + v.name + (v.arraySize > 0 ? '[$i]' : ""), type: v.type, index: outputs.get(v.name) + i});
			// (GL_EXT_draw_buffers: one colour for them all)
			if (uses("gl_FragColor")) for (i in 0...(unit.extensions.contains("GL_EXT_draw_buffers") ? 8 : 1)) colors.push({name: "gl_FragColor", type: "vec4", index: i});
			if (uses("gl_FragData")) for (i in 0...8) colors.push({name: 'gl_FragData[$i]', type: "vec4", index: i});
		}
		var depth = !isVS && (uses("gl_FragDepth") || uses("gl_FragDepthEXT"));
		var varyings = layout.varyings, pointCoord = uses("gl_PointCoord");

		// the constants, then the globals set at the start
		var known = new Map<String, Bool>(), inits:Array<String> = [], globals:Array<String> = [];
		var constants = new StringBuf(), inputs = new Map<String, Bool>();
		for (a in layout.attribs) inputs.set(a.name, true);
		for (t in textures) if (t.name.indexOf(".") < 0) define(t.name, t.type, t.size);
		for (v in unit.vars) {
			if (v.qual == "uniform") continue;
			if (v.qual == "const" && v.init != null && constant(v.init, known)) {
				known.set(v.name, true);
				constants.add((msl ? "constant " : "static const ") + declare(v.type, v.arraySize, "v_" + v.name) + " = ");
				constants.add(switch v.init {
					case EArray(_, args): "{" + [for (a in args) expr(a).s].join(", ") + "}";
					case _: expr(v.init).s;
				});
				constants.add(";\n");
			} else {
				globals.push(declare(v.type, v.arraySize, "v_" + v.name));
				if (v.init != null) inits.push('v_${v.name} = ${expr(v.init).s};');
				else if (v.qual != "attribute" && !(v.qual == "varying" && !isVS)) inits.push('v_${v.name} = ${zero(v.type, v.arraySize)};');
			}
			define(v.name, v.type, v.arraySize);
		}
		if (isVS) {
			globals.push("float4 gl_Position");
			globals.push("float gl_PointSize");
			globals.push("int gl_VertexID");
			globals.push("int gl_InstanceID");
		} else {
			globals.push("float4 gl_FragCoord");
			globals.push("bool gl_FrontFacing");
			globals.push("float2 gl_PointCoord");
			globals.push("float gl_FragDepth");
			if (uses("gl_FragColor")) globals.push("float4 gl_FragColor");
			if (uses("gl_FragData")) globals.push("float4 gl_FragData[8]");
		}

		// the functions (HLSL: declared first, as GLSL's prototypes may be)
		for (f in unit.funcs) if (f.body != null || !msl) func(f);
		var functions = sb.toString();

		var structText = new StringBuf();
		for (s in unit.structs) {
			structText.add('struct S_${s.name} {\n');
			for (f in s.fields) if (!isSampler(f.type)) structText.add("\t" + declare(f.type, f.arraySize, "v_" + f.name) + ";\n");
			structText.add("};\n");
		}

		// the blocks read here: the buffer's slot and its vec4s
		var buffers:Array<{slot:Int, size:Int}> = [];
		if (layout.uboSize > 0) buffers.push({slot: 0, size: layout.uboSize >> 4});
		for (b in layout.blocks) {
			var slot = isVS ? b.vertexSlot : b.fragmentSlot;
			if (slot > 0) buffers.push({slot: slot, size: b.size >> 4});
		}

		// a varying's fields: one a vec4, a matrix's columns, an array's elements
		var fields:Array<{t:String, loc:Int, of:String, interp:String}> = [];
		for (v in varyings) for (i in 0...(v.arraySize > 0 ? v.arraySize : 1)) {
			var name = "v_" + v.name + (v.arraySize > 0 ? '[$i]' : ""), c = slotsOf(v.type);
			var interp = scalarOf(v.type) != "float" ? "flat" : v.interp;
			if (isMatrix(v.type)) for (k in 0...c) fields.push({t: "float" + rowsOf(v.type), loc: v.loc + i * c + k, of: '$name[$k]', interp: interp});
			else fields.push({t: type(v.type), loc: v.loc + i, of: name, interp: interp});
		}
		// an attribute's, as the vertex shader reads them
		var ins:Array<{t:String, loc:Int, of:String}> = [];
		if (isVS) for (a in layout.attribs) {
			if (isMatrix(a.type)) for (k in 0...slotsOf(a.type)) ins.push({t: "float" + rowsOf(a.type), loc: a.location + k, of: 'v_${a.name}[$k]'});
			else ins.push({t: type(a.type), loc: a.location, of: "v_" + a.name});
		}

		var o = new StringBuf();
		function line(s:String) {
			o.add(s);
			o.add("\n");
		}
		// (a colour as the four components a target takes)
		function color(c:{name:String, type:String, index:Int}):String {
			var k = scalarOf(c.type), n = rowsOf(c.type);
			return n == 4 ? c.name : '${k}4(${c.name}, ' + [for (i in n...4) i == 3 ? "1" : "0"].join(", ") + ")";
		}

		if (msl) {
			line("#include <metal_stdlib>\nusing namespace metal;");
			o.add(structText.toString());
			o.add(constants.toString());
			o.add(helperText.toString());
			line("struct Shader {");
			for (b in buffers) line('constant float4* B${b.slot};');
			for (t in textures) {
				line(t.size > 0 ? 'array<${texture(t.type)}, ${t.size}> v_${plain(t.name)};\narray<sampler, ${t.size}> s_${plain(t.name)};' : '${texture(t.type)} v_${plain(t.name)};\nsampler s_${plain(t.name)};');
			}
			for (g in globals) line(g + ";");
			if (inits.length > 0) line("void init() thread {\n" + inits.join("\n") + "\n}");
			o.add(functions);
			line("};");
			if (ins.length > 0) {
				line("struct In {");
				for (f in ins) line('${f.t} a${f.loc} [[attribute(${f.loc})]];');
				line("};");
			}
			line("struct Varyings {\nfloat4 position [[position]]" + (isVS ? " [[invariant]]" : "") + ";");
			if (isVS && uses("gl_PointSize")) line("float size [[point_size]];");
			for (f in fields) line('${f.t} l${f.loc} [[user(locn${f.loc})]]' + (f.interp == "flat" ? " [[flat]]" : f.interp == "centroid" ? " [[centroid_perspective]]" : "") + ";");
			line("};");
			var params:Array<String> = [];
			if (isVS) {
				if (ins.length > 0) params.push("In in [[stage_in]]");
				params.push("uint vertexId [[vertex_id]], uint instanceId [[instance_id]]");
			} else {
				params.push("Varyings in [[stage_in]]");
				if (uses("gl_FrontFacing")) params.push("bool front [[front_facing]]");
				if (pointCoord) params.push("float2 point [[point_coord]]");
				if (colors.length > 0 || depth) {
					line("struct Out {");
					for (c in colors) line('${scalarOf(c.type)}4 c${c.index} [[color(${c.index})]];');
					if (depth) line("float depth [[depth(any)]];");
					line("};");
				}
			}
			for (b in buffers) params.push('constant float4* B${b.slot} [[buffer(${b.slot})]]');
			for (t in textures) params.push(t.size > 0
				? 'array<${texture(t.type)}, ${t.size}> t${t.index} [[texture(${t.index})]], array<sampler, ${t.size}> s${t.index} [[sampler(${t.index})]]'
				: '${texture(t.type)} t${t.index} [[texture(${t.index})]], sampler s${t.index} [[sampler(${t.index})]]');
			var ret = isVS ? "Varyings" : colors.length > 0 || depth ? "Out" : "void";
			line('${isVS ? "vertex" : "fragment"} $ret main0(${params.join(", ")}) {\nShader g;');
			for (b in buffers) line('g.B${b.slot} = B${b.slot};');
			for (t in textures) line('g.v_${plain(t.name)} = t${t.index}; g.s_${plain(t.name)} = s${t.index};');
			if (isVS) {
				line("g.gl_Position = float4(0.0f); g.gl_PointSize = 1.0f; g.gl_VertexID = int(vertexId); g.gl_InstanceID = int(instanceId);");
				for (f in ins) line('g.${f.of} = in.a${f.loc};');
			} else {
				line("g.gl_FragCoord = in.position; g.gl_FragDepth = in.position.z;");
				if (uses("gl_FrontFacing")) line("g.gl_FrontFacing = front;");
				if (pointCoord) line("g.gl_PointCoord = float2(point.x, 1.0f - point.y);");
				for (c in colors) line('g.${c.name} = ${type(c.type)}(0);');
				for (f in fields) line('g.${f.of} = in.l${f.loc};');
			}
			if (inits.length > 0) line("g.init();");
			line("g.f_main();");
			if (isVS) {
				line("Varyings out;\nout.position = float4(g.gl_Position.x, -g.gl_Position.y, (g.gl_Position.z + g.gl_Position.w) * 0.5f, g.gl_Position.w);");
				if (uses("gl_PointSize")) line("out.size = g.gl_PointSize;");
				for (f in fields) line('out.l${f.loc} = g.${f.of};');
				line("return out;");
			} else if (ret == "Out") {
				line("Out out;");
				for (c in colors) line('out.c${c.index} = ${color({name: "g." + c.name, type: c.type, index: c.index})};');
				if (depth) line("out.depth = g.gl_FragDepth;");
				line("return out;");
			}
			line("}");
			return o.toString();
		}

		// (b13: the first vertex, which SV_VertexID leaves out)
		line("cbuffer Draw : register(b13) { float4 drawViewport; int firstVertex; };");
		for (b in buffers) line('cbuffer C${b.slot} : register(b${b.slot}) { float4 B${b.slot}[${b.size}]; };');
		for (t in textures) {
			var n = t.size > 0 ? '[${t.size}]' : "";
			line('${texture(t.type)} v_${plain(t.name)}$n : register(t${t.index});\n${samplerType(t.type)} s_${plain(t.name)}$n : register(s${t.index});');
		}
		o.add(structText.toString());
		o.add(constants.toString());
		o.add(helperText.toString());
		for (g in globals) line('static $g;');
		o.add(functions);
		if (ins.length > 0) {
			line("struct In {");
			for (f in ins) line('${f.t} a${f.loc} : ATTRIBUTE${f.loc};');
			line("};");
		}
		line("struct Varyings {\nfloat4 position : SV_Position;");
		for (f in fields) line((f.interp == "flat" ? "nointerpolation " : f.interp == "centroid" ? "centroid " : "") + '${f.t} l${f.loc} : TEXCOORD${f.loc};');
		line("float2 pointCoord : POINTCOORD;");
		if (isVS) line("float size : POINTSIZE;");
		line("};");
		if (isVS) {
			line("Varyings main(" + (ins.length > 0 ? "In input, " : "") + "uint vertexId : SV_VertexID, uint instanceId : SV_InstanceID) {");
			line("gl_Position = 0; gl_PointSize = 1; gl_VertexID = int(vertexId) + firstVertex; gl_InstanceID = int(instanceId);");
			for (f in ins) line('${f.of} = input.a${f.loc};');
		} else {
			if (colors.length > 0 || depth) {
				line("struct Out {");
				for (c in colors) line('${scalarOf(c.type)}4 c${c.index} : SV_Target${c.index};');
				if (depth) line("float depth : SV_Depth;");
				line("};");
			}
			line((colors.length > 0 || depth ? "Out" : "void") + " main(Varyings input, bool front : SV_IsFrontFace) {");
			line("gl_FragCoord = float4(input.position.xyz, 1.0f / input.position.w); gl_FragDepth = input.position.z; gl_FrontFacing = front; gl_PointCoord = input.pointCoord;");
			for (c in colors) line('${c.name} = 0;');
			for (f in fields) line('${f.of} = input.l${f.loc};');
		}
		for (i in inits) line(i);
		line("f_main();");
		if (isVS) {
			line("Varyings output;\noutput.position = float4(gl_Position.x, -gl_Position.y, (gl_Position.z + gl_Position.w) * 0.5f, gl_Position.w);");
			for (f in fields) line('output.l${f.loc} = ${f.of};');
			line("output.pointCoord = 0; output.size = gl_PointSize;\nreturn output;");
		} else if (colors.length > 0 || depth) {
			line("Out output;");
			for (c in colors) line('output.c${c.index} = ${color(c)};');
			if (depth) line("output.depth = gl_FragDepth;");
			line("return output;");
		}
		line("}");
		return o.toString();
	}

	// HLSL: a point made a square of its size, D3D11 having none
	public static function pointShader(layout:GlslLayout):String {
		var o = new StringBuf(), fields = "";
		for (v in layout.varyings) for (i in 0...(v.arraySize > 0 ? v.arraySize : 1) * slotsOf(v.type)) {
			var k = scalarOf(v.type), n = rowsOf(v.type);
			fields += (k != "float" || v.interp == "flat" ? "nointerpolation " : v.interp == "centroid" ? "centroid " : "") + '$k${n == 1 ? "" : "" + n} l${v.loc + i} : TEXCOORD${v.loc + i};\n';
		}
		o.add("cbuffer Draw : register(b13) { float4 drawViewport; int firstVertex; };\n");
		o.add('struct Varyings {\nfloat4 position : SV_Position;\n${fields}float2 pointCoord : POINTCOORD;\nfloat size : POINTSIZE;\n};\n');
		o.add("[maxvertexcount(4)] void main(point Varyings input[1], inout TriangleStream<Varyings> stream) {\n");
		o.add("Varyings v = input[0];\nfloat4 p = v.position;\nfloat2 r = v.size / drawViewport.zw * p.w;\n");
		o.add("for (int i = 0; i < 4; i++) {\nfloat2 c = float2(i & 1, i >> 1);\nv.position = float4(p.xy + (c * 2.0f - 1.0f) * r * float2(1.0f, -1.0f), p.zw);\n");
		o.add("v.pointCoord = float2(c.x, 1.0f - c.y);\nstream.Append(v);\n}\n}\n");
		return o.toString();
	}
}
