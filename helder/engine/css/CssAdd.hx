package helder.engine.css;

import helder.core.css.CssCalc;
import helder.core.css.CssCalc.CssCalcNode;
import helder.core.css.CssColors;
import helder.engine.css.CssTerm;

// Computed values added to, or accumulated on, those under them (Web
// Animations 1 §5.4's composite operations, animation-composition's);
// one that can't be replaces it.
class CssAdd {
	static function node(t:CssTerm):Null<CssCalcNode> {
		return switch t {
			case Dimension(v, u): Value(v, u);
			case Percentage(v): Value(v, "%");
			case Calc(n, _, _): n;
			case _: null;
		};
	}

	static function calc(a:CssTerm, b:CssTerm):Null<CssTerm> {
		var na = node(a), nb = node(b);
		if (na == null || nb == null) return null;
		CssCalc.use();
		var sum = CssCalc.simplify(Sum([na, nb]));
		return switch sum {
			case Value(v, "%"): Percentage(v);
			case Value(v, u): Dimension(v, u);
			case n: Calc(n, "length-percentage", null);
		};
	}

	static function colors(c:CssColorValue, d:CssColorValue):Null<CssTerm> {
		if (c.c.length < 3 || d.c.length < 3) return null;
		var a = CssColors.srgb(c);
		var b = CssColors.srgb(d);
		var alphaA = Math.isNaN(c.alpha) ? 1.0 : c.alpha;
		var alphaB = Math.isNaN(d.alpha) ? 1.0 : d.alpha;
		var alpha = Math.min(1.0, Math.max(0.0, alphaA + alphaB));
		// Keep channels unclamped until after interpolation (Web Animations 1 §5.4)
		var out = [for (k in 0...3) alpha == 0.0 ? 0.0 : (a[k] * alphaA + b[k] * alphaB) / alpha];
		return Color({space: "rgb", c: out, alpha: alpha});
	}

	static function one(fn:String):Bool {
		return switch fn {
			case "scale" | "scaleX" | "scaleY" | "scaleZ" | "scale3d" | "brightness" | "contrast" | "opacity" | "saturate": true;
			case _: false;
		};
	}

	static function term(a:CssTerm, b:CssTerm, accumulate:Bool):Null<CssTerm> {
		return switch [a, b] {
			case [Number(u, _), Number(v, _)]: Number(u + v, false);
			case [Dimension(u, ua), Dimension(v, ub)] if (ua == ub): Dimension(u + v, ua);
			case [Percentage(u), Percentage(v)]: Percentage(u + v);
			case [Dimension(_, _) | Percentage(_) | Calc(_, _, _), Dimension(_, _) | Percentage(_) | Calc(_, _, _)]: calc(a, b);
			case [Color(c), Color(d)]: colors(c, d);
			case [Func(fa, argsA), Func(fb, argsB)] if (fa == fb && argsA.length == argsB.length):
				var oneBased = accumulate && one(fa);
				var out:Array<CssTerm> = [];
				for (i in 0...argsA.length) {
					var merged:Null<CssTerm> = switch [argsA[i], argsB[i]] {
						case [Number(u, _), Number(v, _)]: Number(oneBased ? u + v - 1.0 : u + v, false);
						case [Percentage(u), Percentage(v)]: Percentage(oneBased ? u + v - 100.0 : u + v);
						case [Delim(","), Delim(",")]: Delim(",");
						case _: term(argsA[i], argsB[i], accumulate);
					};
					if (merged == null) return null;
					out.push(merged);
				}
				Func(fa, out);
			case [Keyword(ka), Keyword(kb)] if (ka == kb): a;
			case _: null;
		};
	}

	static function lcm(a:Int, b:Int):Int {
		var x = a, y = b;
		while (y != 0) {
			var r = x % y;
			x = y;
			y = r;
		}
		return Std.int(a / x) * b;
	}

	static function numVal(t:CssTerm):Null<Float>
		return switch t {
			case Number(v, _): v;
			case Percentage(v): v / 100;
			case _: null;
		}

	static function addList(a:Array<CssTerm>, b:Array<CssTerm>, accumulate:Bool):Null<Array<CssTerm>> {
		if (a.length != b.length) return null;
		var out:Array<CssTerm> = [];
		for (i in 0...a.length) {
			var c = term(a[i], b[i], accumulate);
			if (c == null) return null;
			out.push(c);
		}
		return out;
	}

	public static function values(p:CssProperty, base:Array<CssTerm>, add:Array<CssTerm>, accumulate:Bool):Array<CssTerm> {
		// Additive list concatenation for transform / filter / backdrop-filter / box-shadow / text-shadow
		if (p == Transform || p == Filter || p == BackdropFilter) {
			if (base.length == 1 && base[0].match(Keyword("none"))) return add;
			if (add.length == 1 && add[0].match(Keyword("none"))) return base;
			if (!accumulate) return base.concat(add);
			if (base.length == add.length) {
				var out = addList(base, add, true);
				if (out != null) return out;
			}
			return base.concat(add);
		}
		if (p == Scale) {
			inline function expand(v:Array<CssTerm>):Null<Array<Float>> {
				if (v.length == 1 && v[0].match(Keyword("none"))) return [1.0, 1.0, 1.0];
				var ns = [for (t in v) numVal(t)];
				if (ns.contains(null)) return null;
				if (ns.length == 1) return [ns[0], ns[0], 1.0];
				if (ns.length == 2) return [ns[0], ns[1], 1.0];
				return ns.length == 3 ? [ns[0], ns[1], ns[2]] : null;
			}
			var a = expand(base), b = expand(add);
			if (a == null || b == null) return add;
			var r = [for (k in 0...3) accumulate ? a[k] + b[k] - 1.0 : a[k] * b[k]];
			if (r[2] != 1.0) return [Number(r[0], false), Number(r[1], false), Number(r[2], false)];
			if (r[0] != r[1]) return [Number(r[0], false), Number(r[1], false)];
			return [Number(r[0], false)];
		}
		if (p == Translate) {
			var zero:CssTerm = Dimension(0, "px");
			inline function expand(v:Array<CssTerm>):Array<CssTerm> {
				if (v.length == 1 && v[0].match(Keyword("none"))) return [zero, zero, zero];
				var o = v.copy();
				while (o.length < 3) o.push(zero);
				return o;
			}
			var r = addList(expand(base), expand(add), accumulate);
			if (r == null) return add;
			if (!r[2].match(Dimension(0, _))) return r;
			if (!r[1].match(Dimension(0, _))) return r.slice(0, 2);
			return [r[0]];
		}
		if (p == Rotate) {
			function axis(v:Array<CssTerm>):Null<{axis:String, angle:CssTerm}>
				return switch v {
					case [Keyword("none")]: {axis: "z", angle: Dimension(0, "deg")};
					case [angle]: {axis: "z", angle: angle};
					case [Keyword(k), angle]: {axis: k, angle: angle};
					case [Number(0, _), Number(0, _), Number(z, _), angle] if (z > 0): {axis: "z", angle: angle};
					case _: null;
				}
			var bn = base.length == 1 && base[0].match(Keyword("none")), an = add.length == 1 && add[0].match(Keyword("none"));
			if (bn && an) return [Dimension(0, "deg")];
			var a = axis(base), b = axis(add);
			if (a == null || b == null) return add;
			if (a.axis != b.axis && !bn && !an) return add;
			var k = bn ? b.axis : a.axis;
			var ang = term(a.angle, b.angle, accumulate);
			if (ang == null) return add;
			return k == "z" ? [ang] : [Keyword(k), ang];
		}
		if (p == TransformOrigin) {
			var zero:CssTerm = Dimension(0, "px");
			var a = base.length == 2 ? base.concat([zero]) : base;
			var b = add.length == 2 ? add.concat([zero]) : add;
			var r = addList(a, b, accumulate);
			if (r == null) return add;
			return r.length == 3 && r[2].match(Dimension(0, _)) ? r.slice(0, 2) : r;
		}
		if (p == BoxShadow || p == TextShadow) {
			if (base.length == 1 && base[0].match(Keyword("none"))) return add;
			if (add.length == 1 && add[0].match(Keyword("none"))) return base;
			return base.concat([Delim(",")]).concat(add);
		}
		if (p == BorderTopLeftRadius || p == BorderTopRightRadius || p == BorderBottomRightRadius || p == BorderBottomLeftRadius || p == BorderSpacing) {
			var a = base.length == 1 ? [base[0], base[0]] : base;
			var b = add.length == 1 ? [add[0], add[0]] : add;
			var r = addList(a, b, accumulate);
			if (r == null) return add;
			return r.length == 2 && CssText.term(r[0]) == CssText.term(r[1]) ? [r[0]] : r;
		}
		if (p == StrokeDasharray) {
			if ((base.length == 1 && base[0].match(Keyword("none"))) || (add.length == 1 && add[0].match(Keyword("none")))) return add;
			var a = base.filter(t -> !t.match(Delim(","))), b = add.filter(t -> !t.match(Delim(",")));
			if (a.length == 0 || b.length == 0) return add;
			var n = lcm(a.length, b.length), out:Array<CssTerm> = [];
			for (k in 0...n) {
				var c = term(a[k % a.length], b[k % b.length], accumulate);
				if (c == null) return add;
				out.push(c);
			}
			return out;
		}
		if ((p : Int) < CssProperties.COUNT && (CssProperties.animation(p) == 3 || p == BackgroundSize || p == MaskSize)) {
			var la = CssText.layers(base), lb = CssText.layers(add);
			if (la.length > 1 || lb.length > 1) {
				var n = lcm(la.length, lb.length), out = [];
				for (k in 0...n) {
					var l = addList(la[k % la.length], lb[k % lb.length], accumulate);
					if (l == null) return add;
					out.push(l);
				}
				return CssText.unlayers(out);
			}
		}
		return addList(base, add, accumulate) ?? add;
	}
}
