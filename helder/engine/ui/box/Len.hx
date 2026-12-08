package helder.engine.ui.box;

import helder.core.css.CssCalc;

// A length as layout reads it: auto, px, a percentage of a base, or a
// math function of both (resolved once the base is known).
enum Len {
	Auto;
	Px(value:Float);
	Percent(value:Float);
	Calc(node:CssCalcNode);
}

class Lens {
	// The length against base (NaN: indefinite); auto, or a percentage of an
	// indefinite base, is `auto`.
	public static function resolve(l:Len, base:Float, auto:Float):Float
		return switch l {
			case Auto: auto;
			case Px(v): v;
			case Percent(p): Math.isNaN(base) ? auto : p * base / 100;
			case Calc(n): calc(n, base, auto);
		}

	// (helder.engine.ui's own p% + px summed here; any other tree CssCalc's, linked where one is made)
	static function calc(n:CssCalcNode, base:Float, auto:Float):Float {
		if (Math.isNaN(base) && CssCalc.hasPercent(n)) return auto;
		var b = Math.isNaN(base) ? 0 : base;
		switch n {
			case Sum([Value(p, "%"), Value(px, "px")]): return p * b / 100 + px;
			case Word(_): return auto;
			case _:
		}
		var f = CssCalc.length ?? throw "calc(): not linked (CssCalc.use)";
		var v = f(n, b);
		return Math.isNaN(v) ? auto : v;
	}

	public static inline function isAuto(l:Len):Bool
		return l.match(Auto);

	// (a percentage, alone or in calc(): what an indefinite base makes auto)
	public static function relative(l:Len):Bool
		return switch l {
			case Percent(_): true;
			case Calc(n): CssCalc.hasPercent(n);
			case _: false;
		}
}
