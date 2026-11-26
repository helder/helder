package helder.css;

import helder.css.CssCalc;
import helder.css.CssTerm;

// What is known when computing without layout: the element's font size
// (em; font-size's own em is its parent's), the root's (rem), the
// viewport (vw, vh), its color (currentcolor).
typedef CssComputeContext = {
	?fontSize:Float,
	?parentFontSize:Float,
	?rootFontSize:Float,
	?viewport:{width:Float, height:Float},
	?color:String
}

// A specified value's terms as computed values (CSS Cascade 4 §4.4):
// absolute lengths in px and relative ones resolved where the context
// knows them, math functions simplified, clamped to their range and
// rounded when integers, keywords that compute to numbers as those
// (positions, font-width, line widths, font-size and font-weight's).
class CssComputed {
	public static function terms(property:String, terms:Array<CssTerm>, ctx:CssComputeContext):Array<CssTerm> {
		var fontSize = property == "font-size" ? ctx.parentFontSize ?? 16 : ctx.fontSize ?? 16;
		var calc:CssCalcContext = {fontSize: fontSize, rootFontSize: ctx.rootFontSize ?? 16, viewport: ctx.viewport};
		var out = [for (t in terms) term(t, calc)];
		return switch property {
			case "background-position" | "object-position": CssText.unlayers([for (l in CssText.layers(out)) position(l)]);
			case "background-position-x": CssText.unlayers([for (l in CssText.layers(out)) axis(l, "left", "right", "x-start", "x-end")]);
			case "background-position-y": CssText.unlayers([for (l in CssText.layers(out)) axis(l, "top", "bottom", "y-start", "y-end")]);
			case "font-width" | "font-stretch": [for (t in out) width(t)];
			case "border-top-width" | "border-right-width" | "border-bottom-width" | "border-left-width" | "border-width" | "outline-width":
				[for (t in out) line(t)];
			case "opacity":
				[for (t in out) switch t {
					case Number(v, _): Number(v < 0 ? 0 : v > 1 ? 1 : v, false);
					case Percentage(p): Number(p < 0 ? 0 : p > 100 ? 1 : p / 100, false);
					case _: t;
				}];
			case "font-weight":
				[for (t in out) switch t {
					case Keyword("normal"): Number(400, false);
					case Keyword("bold"): Number(700, false);
					case _: t;
				}];
			case "font-size":
				[for (t in out) switch t {
					case Keyword(k) if (SIZES.exists(k)): Dimension(SIZES[k], "px");
					case Percentage(p): Dimension(p * fontSize / 100, "px");
					case _: t;
				}];
			case "line-height":
				[for (t in out) switch t {
					case Percentage(p): Dimension(p * fontSize / 100, "px");
					case _: t;
				}];
			case _: out;
		}
	}

	static final SIZES = [
		"xx-small" => 9.0, "x-small" => 10.0, "small" => 13.0, "medium" => 16.0, "large" => 18.0, "x-large" => 24.0, "xx-large" => 32.0, "xxx-large" => 48.0
	];

	static function term(t:CssTerm, calc:CssCalcContext):CssTerm
		return switch t {
			case Dimension(v, u):
				var c = CssCalc.canonical(v, u, calc);
				c == null ? t : Dimension(c.value, c.unit);
			case Calc(n, type, range):
				switch dropZeros(CssCalc.simplify(n, calc)) {
					case Value(v, u):
						// (clamped to the grammar's range, an integer rounded)
						if (range != null) {
							var lo = CssCalc.canonical(range.min, range.unit), hi = CssCalc.canonical(range.max, range.unit);
							if (lo != null && v < lo.value) v = lo.value;
							if (hi != null && v > hi.value) v = hi.value;
						}
						if (type == "integer") v = Math.fround(v);
						u == "" ? Number(v, type == "integer") : u == "%" ? Percentage(v) : Dimension(v, u);
					case s: Calc(s, type, range);
				}
			case Func(name, args): Func(name, [for (a in args) term(a, calc)]);
			case Brackets(open, args): Brackets(open, [for (a in args) term(a, calc)]);
			case _: t;
		}

	// (a computed sum's zero dimensions add nothing: calc(50% + 0px) is 50%)
	static function dropZeros(n:CssCalcNode):CssCalcNode
		return switch n {
			case Sum(xs):
				var kept = xs.filter(x -> switch x {
					case Value(0, u): u == "%" || u == "";
					case _: true;
				});
				kept.length == 0 ? xs[0] : kept.length == 1 ? kept[0] : Sum(kept);
			case _: n;
		}

	// a two-value position as two percentages or lengths: left 0%, center 50%, right 10px calc(100% - 10px)
	static function position(l:Array<CssTerm>):Array<CssTerm> {
		var x:Array<CssTerm> = [], y:Array<CssTerm> = [];
		var k = 0;
		while (k < l.length) {
			var t = l[k], offset = k + 1 < l.length && !l[k + 1].match(Keyword(_)) && t.match(Keyword(_)) ? l[k + 1] : null;
			var vertical = t.match(Keyword("top" | "bottom" | "y-start" | "y-end")) || !t.match(Keyword(_)) && x.length > 0;
			if (t.match(Keyword("center"))) vertical = x.length > 0;
			var part = offset == null ? [t] : [t, offset];
			if (vertical) y = part else x = part;
			k += part.length;
		}
		if (x.length == 0 || y.length == 0) return l;
		var px = side(x, "left", "right", "x-start", "x-end"), py = side(y, "top", "bottom", "y-start", "y-end");
		return px == null || py == null ? l : [px, py];
	}

	static function axis(l:Array<CssTerm>, start:String, end:String, start2:String, end2:String):Array<CssTerm> {
		var s = side(l, start, end, start2, end2);
		return s == null ? l : [s];
	}

	static function side(part:Array<CssTerm>, start:String, end:String, start2:String, end2:String):Null<CssTerm> {
		var k = switch part[0] {
			case Keyword(w): w;
			case _: null;
		}
		var offset = k == null ? part[0] : part.length > 1 ? part[1] : null;
		if (k == null) return offset;
		if (k == "center") return Percentage(50);
		if (k == start || k == start2) return offset ?? Percentage(0);
		if (k != end && k != end2) return null;
		return switch offset {
			case null: Percentage(100);
			case Percentage(p): Percentage(100 - p);
			case Dimension(v, u): Calc(Sum([Value(100, "%"), Value(-v, u)]), "length-percentage", null);
			case _: null;
		}
	}

	// Fonts 4's font-width keywords as their percentages
	static function width(t:CssTerm):CssTerm
		return switch t {
			case Keyword(k):
				var p = [
					"ultra-condensed" => 50.0, "extra-condensed" => 62.5, "condensed" => 75.0, "semi-condensed" => 87.5, "normal" => 100.0,
					"semi-expanded" => 112.5, "expanded" => 125.0, "extra-expanded" => 150.0, "ultra-expanded" => 200.0
				][k];
				p == null ? t : Percentage(p);
			case _: t;
		}

	// a line width: thin 1px, medium 3px, thick 5px; above 1px down to a whole one, between 0 and 1 up to 1 (as browsers snap them)
	static function line(t:CssTerm):CssTerm
		return switch t {
			case Keyword("thin"): Dimension(1, "px");
			case Keyword("medium"): Dimension(3, "px");
			case Keyword("thick"): Dimension(5, "px");
			case Dimension(v, "px") if (v > 0 && v < 1): Dimension(1, "px");
			case Dimension(v, "px") if (v > 1): Dimension(Math.ffloor(v), "px");
			case _: t;
		}
}
