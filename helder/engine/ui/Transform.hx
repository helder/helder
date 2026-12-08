package helder.engine.ui;

import helder.engine.canvas.Matrix;

// A CSS transform (Style.transform): translate(x[, y]), translateX/Y,
// scale(x[, y]), scaleX/Y, rotate(a), skew(x[, y]), skewX/Y and
// matrix(a, b, c, d, e, f), composed left to right as CSS composes them,
// about the transform origin (Style.transformOrigin, CSS's: the box's
// centre by default). Lengths in px or a percentage of the box (translate),
// angles as Gradient's (deg, turn, rad, grad; rotate and skew also take a
// bare number of degrees). A transform moves how a node and its subtree are
// drawn and where the pointer hits them, not their layout.
class Transform {
	// (its key in a style's (Style.write): one for each, given when first asked)
	var id = -1;
	static var ids = 0;

	function key():Int
		return id < 0 ? id = ids++ : id;

	// the functions in order: their names and arguments (lengths in pixels,
	// or percentages where percent is set; angles in degrees)
	final names:Array<String>;
	final args:Array<Array<Float>>;
	final percent:Array<Array<Bool>>;

	// the functions as parse reads them, without the text: names (CSS's,
	// any case: "translateX"), arguments, and which are percentages (none
	// when not given): new Transform(["translate"], [[-50, -50]], [[true,
	// true]]) is translate(-50%, -50%)
	public function new(names:Array<String>, args:Array<Array<Float>>, ?percent:Array<Array<Bool>>) {
		if (args.length != names.length || (percent != null && percent.length != names.length))
			throw "Transform: " + names.length + " functions, " + args.length + " argument lists";
		names = [for (n in names) n.toLowerCase()];
		for (k => n in names) {
			var vs = args[k];
			if (!arity(n, vs.length)) throw "Transform: wrong arguments to " + n + ": " + vs;
			if (percent != null && percent[k].length != vs.length) throw "Transform: percentages not one to an argument of " + n;
			for (v in vs)
				if (Math.isNaN(v)) throw "Transform: not a value in " + n;
		}
		this.names = names;
		this.args = args;
		this.percent = percent ?? [for (vs in args) [for (_ in vs) false]];
	}

	// (whether name takes count arguments; throws on a name not CSS's)
	static function arity(name:String, count:Int):Bool
		return switch name {
			case "translate" | "scale" | "skew": count == 1 || count == 2;
			case "translatex" | "translatey" | "scalex" | "scaley" | "rotate" | "skewx" | "skewy": count == 1;
			case "matrix": count == 6;
			case _: throw "Transform: unknown function: " + name;
		}

	public static function parse(css:String):Transform {
		var names = [], args = [], percent = [];
		var s = StringTools.trim(css);
		if (s == "none" || s == "") return new Transform(names, args, percent);
		var i = 0;
		while (i < s.length) {
			var open = s.indexOf("(", i), close = s.indexOf(")", i);
			if (open < 0 || close < open) throw "Transform: not a transform: " + css;
			var name = StringTools.trim(s.substring(i, open)).toLowerCase();
			var raw = s.substring(open + 1, close).split(",").map(StringTools.trim);
			if (raw.length == 1) raw = raw[0].split(" ").filter(x -> x != "");
			var vs = [], ps = [];
			var angle = name.indexOf("rotate") == 0 || name.indexOf("skew") == 0;
			for (r in raw) {
				var v:Null<Float> = if (angle) {
					var a = Gradient.angleOf(r);
					a == null ? Std.parseFloat(r) : a;
				} else if (StringTools.endsWith(r, "%")) Std.parseFloat(r) else Std.parseFloat(StringTools.replace(r, "px", ""));
				if (v == null || Math.isNaN(v)) throw "Transform: not a value: " + r + " in " + css;
				vs.push(v);
				ps.push(!angle && StringTools.endsWith(r, "%"));
			}
			var count = try arity(name, vs.length) catch (e:String) throw e + " in " + css;
			if (!count) throw "Transform: wrong arguments to " + name + " in " + css;
			names.push(name);
			args.push(vs);
			percent.push(ps);
			i = close + 1;
		}
		return new Transform(names, args, percent);
	}

	public static function translate(x:Float, y:Float):Transform
		return new Transform(["translate"], [[x, y]], [[false, false]]);

	public static function scale(x:Float, ?y:Float):Transform
		return new Transform(["scale"], [[x, y == null ? x : y]], [[false, false]]);

	// clockwise, in degrees
	public static function rotate(degrees:Float):Transform
		return new Transform(["rotate"], [[degrees]], [[false]]);

	public static function matrix(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float):Transform
		return new Transform(["matrix"], [[a, b, c, d, e, f]], [[false, false, false, false, false, false]]);

	// this transform, then other (CSS's "this other")
	public function then(other:Transform):Transform
		return new Transform(names.concat(other.names), args.concat(other.args), percent.concat(other.percent));

	public function isIdentity():Bool
		return names.length == 0;

	// a transform k of the way from a to b (CSS's interpolation, Transforms 1
	// §9): function by function where both lists have the same ones, a
	// missing one each other's identity; else the one or the other, halfway
	public static function mix(a:Null<Transform>, b:Null<Transform>, k:Float):Null<Transform> {
		if (a == null && b == null) return null;
		var x = a ?? identityOf(b), y = b ?? identityOf(a);
		if (x.names.join(",") != y.names.join(",")) return k < 0.5 ? a : b;
		return new Transform(x.names, [for (i in 0...x.args.length) [for (j in 0...x.args[i].length) x.args[i][j] + (y.args[i][j] - x.args[i][j]) * k]],
			[for (i in 0...x.percent.length) [for (j in 0...x.percent[i].length) x.percent[i][j] || y.percent[i][j]]]);
	}

	// (each function's identity: scale's 1, every other's 0)
	static function identityOf(t:Transform):Transform
		return new Transform(t.names, [for (i in 0...t.names.length) [for (v in t.args[i]) StringTools.startsWith(t.names[i], "scale") ? 1.0 : 0.0]],
			[for (p in t.percent) [for (_ in p) false]]);

	// the matrix for a box of w by h pixels, about its top left (x' = a x +
	// c y + e, y' = b x + d y + f)
	public function toMatrix(w:Float, h:Float):Matrix {
		var m = new Matrix();
		for (i in 0...names.length) {
			var v = args[i], p = percent[i];
			inline function len(k:Int, base:Float):Float
				return k >= v.length ? 0 : p[k] ? v[k] / 100 * base : v[k];
			inline function tan(k:Int):Float
				return k >= v.length ? 0 : Math.tan(v[k] * Math.PI / 180);
			switch names[i] {
				case "translate": m.translate(len(0, w), len(1, h));
				case "translatex": m.translate(len(0, w), 0);
				case "translatey": m.translate(0, len(0, h));
				case "scale": m.scale(v[0], v.length > 1 ? v[1] : v[0]);
				case "scalex": m.scale(v[0], 1);
				case "scaley": m.scale(1, v[0]);
				case "rotate": m.rotate(v[0] * Math.PI / 180);
				case "skew": m.transform(1, tan(1), tan(0), 1, 0, 0);
				case "skewx": m.transform(1, 0, tan(0), 1, 0, 0);
				case "skewy": m.transform(1, tan(0), 0, 1, 0, 0);
				case _: m.transform(v[0], v[1], v[2], v[3], v[4], v[5]); // matrix
			}
		}
		return m;
	}

	// a transform origin as CSS writes it ("left top", "50% 0", "10px 20px"):
	// its x and y (one value: the other is the centre)
	public static function origin(css:String):Array<Dim> {
		var p = Gradient.position(StringTools.trim(css));
		return [Dim.parse(p.x), Dim.parse(p.y)];
	}

	// its functions as CSS's computed terms (what the engine's boxes paint: Transforms.matrix)
	public function terms():Array<helder.engine.css.CssTerm> {
		if (names.length == 0) return [Keyword("none")];
		return [
			for (i in 0...names.length) {
				var n = names[i];
				Func(n, [
					for (k in 0...args[i].length) {
						var v = args[i][k];
						(percent[i][k] ? Percentage(v) : StringTools.startsWith(n, "translate") ? Dimension(v, "px")
							: n == "rotate" || StringTools.startsWith(n, "skew") ? Dimension(v, "deg") : Number(v, false) : helder.engine.css.CssTerm);
					}
				]);
			}
		];
	}

	public function toString():String
		return [for (i in 0...names.length) names[i] + "(" + [for (k in 0...args[i].length) args[i][k] + (percent[i][k] ? "%" : "")].join(", ") + ")"].join(" ");
}
