package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssColors;
import helder.core.css.CssValue;
import helder.engine.css.CssTerm;

using Lambda;

// The used colour scheme (Color Adjust 1 §2) and what reads it: light-dark()
// (Color 5 §6) as one of its two, the system colours as a dark page's.
class CssScheme {
	// Whether color-scheme's value is dark where the user prefers dark or not: the preferred one where it names both,
	// light where it names neither (normal).
	public static function dark(scheme:Array<CssTerm>, prefersDark:Bool):Bool {
		var d = false, l = false;
		for (t in scheme) switch t {
			case Keyword("dark") | Ident("dark"): d = true;
			case Keyword("light") | Ident("light"): l = true;
			case _:
		}
		return d && (prefersDark || !l);
	}

	// Whether a value's computing reads the scheme.
	public static function reads(terms:Array<CssTerm>):Bool {
		for (t in terms) switch t {
			case Func(n, args): if (n == "light-dark" || reads(args)) return true;
			case Color(c): if (c.keyword != null && CssColors.system(c.keyword) != null) return true;
			case _:
		}
		return false;
	}

	public static function terms(terms:Array<CssTerm>, dark:Bool):Array<CssTerm> {
		var out:Array<CssTerm> = [];
		for (t in terms) switch t {
			case Func("light-dark", args):
				var two = CssText.layers(args);
				for (x in CssScheme.terms(two[dark && two.length > 1 ? 1 : 0], dark)) out.push(x);
			case Func(n, args) if (reads(args)): out.push(Func(n, CssScheme.terms(args, dark)));
			case Color(c) if (c.keyword != null && CssColors.system(c.keyword) != null):
				if (dark && DARK.exists(c.keyword)) {
					var n = DARK.get(c.keyword);
					out.push(Color({space: "rgb", c: [(n >> 16) & 255, (n >> 8) & 255, n & 255], alpha: 1}));
				} else {
					var s = CssColors.system(c.keyword);
					out.push(Color({space: "rgb", c: s.slice(0, 3), alpha: s[3]}));
				}
			case _: out.push(t);
		}
		return out;
	}

	// The same in a value not read yet (one with var(), substituted).
	public static function values(values:Array<CssValue>, dark:Void->Bool):Array<CssValue> {
		if (!written(values)) return values;
		var out:Array<CssValue> = [];
		for (v in values) switch v {
			case Function(name, args, open, close):
				if (Css.lower(name) == "light-dark") {
					var two:Array<Array<CssValue>> = [[]];
					for (a in args) if (a.match(Token(_.kind => Comma))) two.push([]) else two[two.length - 1].push(a);
					// (not of two: left as it is, no colour)
					if (two.length != 2) out.push(v) else for (x in CssScheme.values(two[dark() ? 1 : 0], dark)) out.push(x);
				} else out.push(Function(name, CssScheme.values(args, dark), open, close));
			case Block(open, inner, close): out.push(Block(open, CssScheme.values(inner, dark), close));
			case _: out.push(v);
		}
		return out;
	}

	static function written(values:Array<CssValue>):Bool
		return values.exists(v -> switch v {
			case Function(name, args, _, _): Css.lower(name) == "light-dark" || written(args);
			case Block(_, inner, _): written(inner);
			case _: false;
		});

	// the canvas under a dark page (Chromium's)
	public static inline var CANVAS = 0x121212;

	// (as Chromium's dark scheme has them)
	static final DARK = ["canvas" => CANVAS, "canvastext" => 0xFFFFFF, "linktext" => 0x9E9EFF, "visitedtext" => 0xD0ADF0, "activetext" => 0xFF9E9E, "buttonface" => 0x6B6B6B,
		"buttontext" => 0xFFFFFF, "buttonborder" => 0xFFFFFF, "field" => 0x3B3B3B, "fieldtext" => 0xFFFFFF, "graytext" => 0x808080, "highlight" => 0x1967D2, "highlighttext" => 0xFFFFFF,
		"selecteditem" => 0x1967D2, "selecteditemtext" => 0xFFFFFF, "menu" => CANVAS, "menutext" => 0xFFFFFF, "window" => CANVAS, "windowtext" => 0xFFFFFF, "windowframe" => 0xFFFFFF,
		"appworkspace" => CANVAS, "background" => CANVAS, "scrollbar" => CANVAS, "infobackground" => CANVAS, "infotext" => 0xFFFFFF, "activeborder" => 0xFFFFFF,
		"activecaption" => 0xFFFFFF, "captiontext" => 0xFFFFFF, "inactiveborder" => 0xFFFFFF, "inactivecaption" => CANVAS, "inactivecaptiontext" => 0x808080,
		"buttonhighlight" => 0x6B6B6B, "buttonshadow" => 0x6B6B6B, "threedface" => 0x6B6B6B, "threeddarkshadow" => 0xFFFFFF, "threedhighlight" => 0xFFFFFF,
		"threedlightshadow" => 0xFFFFFF, "threedshadow" => 0xFFFFFF];
}
