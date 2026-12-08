package helder.engine.ui.box;

import helder.core.css.Css;
import helder.core.css.CssCalc;
import helder.engine.css.CssComputed;
import helder.engine.css.CssInterpolate;
import helder.engine.css.CssSheet;
import helder.engine.css.CssSheetData;
import helder.tools.test.Test;
import helder.engine.ui.box.Len;
import helder.engine.ui.box.Len.Lens;

// A length's calc(): helder.engine.ui's own p% + px summed by Lens, any other
// tree resolved by CssCalc, linked by what makes one.
function tests() {
	describe("Len", () -> {
		test("helder.engine.ui's p% + px needs no calc() linked", () -> {
			var was = CssCalc.length;
			CssCalc.length = null;
			var l:helder.engine.ui.Style.Measure = "calc(50% + 2px)";
			var at = Lens.resolve(l, 100, -1), indefinite = Lens.resolve(l, Math.NaN, -1);
			CssCalc.length = was;
			equals([at, indefinite], [52.0, -1.0]);
		});
		test("a calc() tree with calc() not linked: an error", () -> {
			var was = CssCalc.length;
			CssCalc.length = null;
			var said = try {
				Lens.resolve(Calc(Sum([Value(1, "em"), Value(2, "px")])), 100, -1);
				"";
			} catch (e:Dynamic) Std.string(e);
			CssCalc.length = was;
			equals(said, "calc(): not linked (CssCalc.use)");
		});
		test("what makes a calc() tree links it", () -> {
			var data = CssSheetData.encode(CssSheet.parse("p { width: calc(1em + 2px) }", Author));
			var ways:Array<{name:String, make:() -> Void}> = [
				{name: "the parser", make: () -> CssCalc.parse(Css.value("calc(1em + 2px)"))},
				{name: "a compiled sheet", make: () -> CssSheetData.decode(data)},
				{name: "interpolation", make: () -> CssInterpolate.term(Dimension(10, "px"), Percentage(50), 0.5)},
				{name: "a position from the end", make: () -> @:privateAccess CssComputed.side([Keyword("right"), Dimension(10, "em")], "left", "right", "x-start", "x-end")}
			];
			var was = CssCalc.length;
			for (w in ways) {
				CssCalc.length = null;
				w.make();
				equals(w.name + ": " + (CssCalc.length != null), w.name + ": true");
			}
			CssCalc.length = was;
			equals(Lens.resolve(Calc(Sum([Value(50, "%"), Value(1, "in")])), 100, -1), 146.0);
		});
	});
}
