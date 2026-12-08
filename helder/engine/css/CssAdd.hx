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
			case [Func(fa, argsA), Func(fb, argsB)] if (accumulate && fa == fb && argsA.length == argsB.length):
				var oneBased = one(fa);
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

	public static function values(p:CssProperty, base:Array<CssTerm>, add:Array<CssTerm>, accumulate:Bool):Array<CssTerm> {
		// Additive list concatenation for transform / filter / backdrop-filter / box-shadow / text-shadow
		if (p == Transform || p == Filter || p == BackdropFilter) {
			if (base.length == 1 && base[0].match(Keyword("none"))) return add;
			if (add.length == 1 && add[0].match(Keyword("none"))) return base;
			if (!accumulate) return base.concat(add);
			if (base.length == add.length) {
				var out:Array<CssTerm> = [];
				var ok = true;
				for (i in 0...base.length) {
					var c = term(base[i], add[i], true);
					if (c == null) { ok = false; break; }
					out.push(c);
				}
				if (ok) return out;
			}
			return base.concat(add);
		}
		if (p == BoxShadow || p == TextShadow) {
			if (base.length == 1 && base[0].match(Keyword("none"))) return add;
			if (add.length == 1 && add[0].match(Keyword("none"))) return base;
			return base.concat([Delim(",")]).concat(add);
		}
		if (base.length != add.length || p == StrokeDasharray) return add;
		var out:Array<CssTerm> = [];
		for (i in 0...base.length) {
			var c = term(base[i], add[i], accumulate);
			if (c == null) return add;
			out.push(c);
		}
		return out;
	}
}
