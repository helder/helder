package helder.engine.ui;

import helder.core.Color;

// (dev builds too: a CSS module's edit compiled as it runs, CompiledStyles.swap)
#if (macro || hxmc.dev)
import helder.engine.css.CssProperty;
import helder.engine.css.CssResolver;
import helder.engine.css.CssSheet;
import helder.engine.css.CssSheetData;
import helder.engine.css.CssTerm;

// A sheet compiled for a closed world (CompiledStyles) when the program is
// built: its style rules as helder.engine.css parsed them, @media and @layer
// around them, each value computed now where it reads nothing of the
// element (CssResolver.contextFree: Computed), the rest kept for the
// program to compute, by their kind (World links each kind's computing
// where a sheet has one); encoded (CssSheetData). What a closed world
// can't hold (custom properties and var(), @import, @font-face and the
// other at-rules, :has()) is why the world opens instead.
@:hxmc.memo
class CompiledSheet {
	// (kinds: "lengths", relative lengths alone; "values", anything else computed when it runs; "media"; the layouts
	// and layers its values link: "grid", "table", "markers", "movers", "scrollers", "masks")
	public static function compile(sheet:CssSheet):{data:String, why:Null<String>, kinds:Array<String>} {
		var kinds:Array<String> = [], why:Null<String> = null;
		function kind(k:String)
			if (!kinds.contains(k)) kinds.push(k);
		// (layouts a value links: grid, table, markers; transitions the cascade's)
		function layout(property:String, t:Array<CssTerm>)
			for (x in t) switch [property, x] {
				case ["display", Keyword("grid" | "inline-grid" | "grid-lanes")]: kind("grid");
				case ["display", Keyword(k)] if (StringTools.startsWith(k, "table") || k == "inline-table"): kind("table");
				case ["display", Keyword("list-item")]: kind("markers");
				case ["position", Keyword("fixed" | "sticky")]: kind("movers");
				case ["overflow" | "overflow-x" | "overflow-y" | "overflow-block" | "overflow-inline", Keyword("auto" | "scroll")]: kind("scrollers");
				case ["clip-path" | "mask-image", Func(_, _) | Url(_, _)] | ["clip-path", Keyword("border-box" | "padding-box" | "content-box" | "margin-box")]:
					kind("masks");
					// (computed to inset()s of calc()s)
					if (x.match(Func("rect" | "xywh", _))) kind("calc");
				case ["transition-duration", Dimension(v, _)] if (v > 0): why ??= "transitions (transition-duration)";
				case _:
			}
		function value(d:CssDeclared):CssDeclared {
			if (d.id < 0) {
				why ??= 'custom properties (${d.property})';
				return d;
			}
			return switch d.value {
				case Unresolved(_):
					why ??= 'var() (${d.property})';
					d;
				case Terms(t):
					layout(d.property, t);
					var c = CssResolver.contextFree(cast d.id, t, true);
					if (calc(t)) kind("calc");
					if (c != null) {property: d.property, id: d.id, value: Computed(srgb(c)), important: d.important} else {
						kind(lengths(t) ? "lengths" : "values");
						d;
					}
				case _: d;
			}
		}
		function rules(list:Array<CssSheetRule>):Array<CssSheetRule> {
			var out = [];
			for (r in list) switch r {
				case Style(selectors, declarations):
					for (s in selectors) if (has(s)) why ??= ':has() ($s)';
					out.push(Style(selectors, [for (d in declarations) value(d)]));
				case Media(m, inner):
					kind("media");
					out.push(Media(m, rules(inner)));
				case Layer(name, inner):
					out.push(Layer(name, inner == null ? null : rules(inner)));
				// (not run yet, by the cascade either)
				case Keyframes(_):
				case Import(_, _, _, _): why ??= "@import";
				case Page(_): why ??= "@page";
				case FontFace(_): why ??= "@font-face";
				case CounterStyle(_): why ??= "@counter-style";
				case FontPaletteValues(_): why ??= "@font-palette-values";
				case FontFeatureValues(_): why ??= "@font-feature-values";
				case Property(_): why ??= "@property";
				case Scope(_, _, _): why ??= "@scope";
			}
			return out;
		}
		var compiled = @:privateAccess new CssSheet(sheet.origin, null, rules(sheet.rules));
		return {data: CssSheetData.encode(compiled, false), why: why, kinds: kinds};
	}

	static function calc(t:Array<CssTerm>):Bool {
		for (x in t) switch x {
			case Calc(_, _, _): return true;
			case Func(_, a) | Part(_, a): if (calc(a)) return true;
			case _:
		}
		return false;
	}

	// (colours as sRGB, system ones as the light scheme's: what BoxStyle.argb reads without converting)
	static function srgb(t:Array<CssTerm>):Array<CssTerm>
		return [for (x in t) switch x {
			case Color(c) if (c.keyword == "currentcolor" || c.keyword == "transparent"): x;
			case Color(c) if (c.keyword != null && helder.core.css.CssColors.system(c.keyword) != null):
				var s = helder.core.css.CssColors.system(c.keyword);
				Color({space: "srgb", c: [s[0] / 255, s[1] / 255, s[2] / 255], alpha: s[3] * c.alpha});
			// (a named colour, red: as its sRGB, as any other; kept by name it read as a system colour none is, black)
			case Color(c):
				var r = @:privateAccess helder.engine.css.CssRgba.of([x]);
				r == null || r.keyword != null ? x : Color({space: "srgb", c: [r.r, r.g, r.b], alpha: r.a});
			case Func(name, args): Func(name, srgb(args));
			case Part(name, inner): Part(name, srgb(inner));
			case _: x;
		}];

	// (a value whose terms are lengths in font or viewport units, numbers and keywords: computed without CssComputed)
	static function lengths(t:Array<CssTerm>):Bool {
		for (x in t) switch x {
			case Dimension(_, u) if (UNITS.contains(u)):
			case Number(_, _) | Keyword(_):
			case _: return false;
		}
		return true;
	}

	// (CompiledValues.lengths')
	static final UNITS = "em ic rem ex ch cap lh rlh vw svw lvw dvw vi svi lvi dvi vh svh lvh dvh vb svb lvb dvb vmin svmin lvmin dvmin vmax svmax lvmax dvmax".split(" ");

	static function has(s:helder.engine.css.CssSelector):Bool {
		for (c in s.compounds) for (x in c) switch x {
			case Pseudo(Has(_)): return true;
			case Pseudo(Is(l) | Where(l) | Not(l)): for (i in l) if (has(i)) return true;
			case _:
		}
		return false;
	}
}
#end
