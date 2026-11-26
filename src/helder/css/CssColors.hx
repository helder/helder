package helder.css;

import helder.css.CssToken;

using StringTools;

// A colour of CSS Color 4 as written: its space and components (NaN for
// none). "rgb" is the legacy sRGB forms' (hex, names, rgb(), rgba()) in 0
// to 255; "hsl" and "hwb" keep their own (hue in degrees, the others 0 to
// 100) until serialized; "lab", "lch", "oklab", "oklch" and color()'s
// spaces their numbers. keyword: a named, system colour, transparent or
// currentcolor as written (its components resolved for a named one).
typedef CssColorValue = {space:String, c:Array<Float>, alpha:Float, ?keyword:String}

class CssColors {
	public static final SPACES = ["srgb", "srgb-linear", "display-p3", "display-p3-linear", "a98-rgb", "prophoto-rgb", "rec2020", "xyz", "xyz-d50", "xyz-d65"];
	static final FUNCTIONS = ["rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch", "color"];
	static final SYSTEM = [
		"accentcolor", "accentcolortext", "activetext", "buttonborder", "buttonface", "buttontext", "canvas", "canvastext", "field", "fieldtext", "graytext",
		"highlight", "highlighttext", "linktext", "mark", "marktext", "selecteditem", "selecteditemtext", "visitedtext", "activeborder", "activecaption",
		"appworkspace", "background", "buttonhighlight", "buttonshadow", "captiontext", "inactiveborder", "inactivecaption", "inactivecaptiontext",
		"infobackground", "infotext", "menu", "menutext", "scrollbar", "threeddarkshadow", "threedface", "threedhighlight", "threedlightshadow",
		"threedshadow", "window", "windowframe", "windowtext"
	];

	// Whether parse reads this value: a hash, a keyword, or one of Color 4's
	// functions without `from` (color-mix(), relative colours and the rest
	// are left to the grammar).
	public static function handles(v:CssValue):Bool
		return switch v {
			case Token(t): switch t.kind {
					case Hash(_, _) | Ident(_): true;
					case _: false;
				}
			case Function(name, values, _, _): FUNCTIONS.contains(Css.lower(name)) && !relative(values);
			case _: false;
		}

	static function relative(values:Array<CssValue>):Bool {
		for (v in values) switch v {
			case Token(t): switch t.kind {
					case Whitespace:
					case Ident(w): return Css.lower(w) == "from";
					case _: return false;
				}
			case _: return false;
		}
		return false;
	}

	public static function parse(v:CssValue):Null<CssColorValue> {
		return switch v {
			case Token(t): switch t.kind {
					case Hash(h, _): hex(h);
					case Ident(w): keyword(w);
					case _: null;
				}
			case Function(name, values, _, _): try function_(Css.lower(name), values) catch (e:Bad) null;
			case _: null;
		}
	}

	public static function keyword(w:String):Null<CssColorValue> {
		var l = Css.lower(w);
		if (l == "transparent") return {space: "rgb", c: [0, 0, 0], alpha: 0, keyword: l};
		if (l == "currentcolor" || SYSTEM.contains(l)) return {space: "rgb", c: [], alpha: 1, keyword: l};
		var n = names().get(l);
		return n == null ? null : {space: "rgb", c: [(n >> 16) & 255, (n >> 8) & 255, n & 255].map(x -> (x:Float)), alpha: 1, keyword: l};
	}

	static function hex(h:String):Null<CssColorValue> {
		var n = h.length;
		if (n != 3 && n != 4 && n != 6 && n != 8) return null;
		var d = [];
		for (k in 0...n) {
			var x = digit(h.fastCodeAt(k));
			if (x < 0) return null;
			d.push(x);
		}
		var c:Array<Float> = n <= 4 ? [for (k in 0...n) d[k] * 17.0] : [for (k in 0...(n >> 1)) d[2 * k] * 16.0 + d[2 * k + 1]];
		return {space: "rgb", c: c.slice(0, 3), alpha: c.length == 4 ? c[3] / 255 : 1};
	}

	static function digit(c:Int):Int
		return c >= "0".code && c <= "9".code ? c - "0".code : c >= "a".code && c <= "f".code ? c - "a".code + 10 : c >= "A".code && c <= "F".code ? c - "A".code + 10 : -1;

	// ---- functions

	static inline var NUMBER = 0;
	static inline var PERCENT = 1;
	static inline var ANGLE = 2;
	static inline var NONE = 3;

	static function function_(name:String, values:Array<CssValue>):CssColorValue {
		var items = [for (v in values) if (!isSpace(v)) v];
		var commas = Lambda.exists(items, isComma);
		if (commas) return legacy(name, items);
		var space = name;
		if (name == "color") {
			if (items.length == 0) throw new Bad();
			space = switch items.shift() {
				case Token(t): switch t.kind {
						case Ident(w) if (SPACES.contains(Css.lower(w))): Css.lower(w);
						case _: throw new Bad();
					}
				case _: throw new Bad();
			}
		}
		var alpha = 1.0;
		var slash = -1;
		for (k in 0...items.length) if (isDelim(items[k], "/")) slash = k;
		if (slash >= 0) {
			if (slash != items.length - 2) throw new Bad();
			alpha = alphaOf(component(items[slash + 1]));
			items = items.slice(0, slash);
		}
		if (items.length != 3) throw new Bad();
		var cs = [for (v in items) component(v)];
		var c = switch space {
			case "rgb" | "rgba":
				space = "rgb";
				[for (x in cs) channel(x, 255 / 100, false)];
			case "hsl" | "hsla":
				space = "hsl";
				[hue(cs[0]), channel(cs[1], 1, false), channel(cs[2], 1, false)];
			case "hwb": [hue(cs[0]), channel(cs[1], 1, false), channel(cs[2], 1, false)];
			case "lab": [clampNaN(channel(cs[0], 1, false), 0, 100), channel(cs[1], 1.25, false), channel(cs[2], 1.25, false)];
			case "lch": [clampNaN(channel(cs[0], 1, false), 0, 100), clampNaN(channel(cs[1], 1.5, false), 0, Math.POSITIVE_INFINITY), turn(hue(cs[2]))];
			case "oklab": [clampNaN(channel(cs[0], 0.01, false), 0, 1), channel(cs[1], 0.004, false), channel(cs[2], 0.004, false)];
			case "oklch": [clampNaN(channel(cs[0], 0.01, false), 0, 1), clampNaN(channel(cs[1], 0.004, false), 0, Math.POSITIVE_INFINITY), turn(hue(cs[2]))];
			case _: [for (x in cs) channel(x, 0.01, false)];
		}
		return {space: space == "xyz" ? "xyz-d65" : space, c: c, alpha: alpha};
	}

	// rgb(1, 2, 3), rgba(), hsl(), hsla() with commas: no none, rgb()'s all numbers or all percentages
	static function legacy(name:String, items:Array<CssValue>):CssColorValue {
		var parts = [];
		for (k in 0...items.length) {
			if (k % 2 == 1) {
				if (!isComma(items[k])) throw new Bad();
			} else if (isComma(items[k])) throw new Bad();
			else parts.push(component(items[k]));
		}
		if (items.length % 2 == 0 || parts.length < 3 || parts.length > 4) throw new Bad();
		for (p in parts) if (p.kind == NONE) throw new Bad();
		var alpha = parts.length == 4 ? alphaOf(parts[3]) : 1;
		return switch name {
			case "rgb" | "rgba":
				var kind = parts[0].kind;
				if (kind == ANGLE) throw new Bad();
				for (k in 1...3) if (parts[k].kind != kind) throw new Bad();
				{space: "rgb", c: [for (k in 0...3) channel(parts[k], 255 / 100, false)], alpha: alpha};
			case "hsl" | "hsla":
				if (parts[1].kind != PERCENT || parts[2].kind != PERCENT) throw new Bad();
				{space: "hsl", c: [hue(parts[0]), parts[1].v, parts[2].v], alpha: alpha};
			case _: throw new Bad();
		}
	}

	static function component(v:CssValue):{v:Float, kind:Int} {
		switch v {
			case Token(t):
				switch t.kind {
					case Number(n, _, _): return {v: n, kind: NUMBER};
					case Percentage(n, _, _): return {v: n, kind: PERCENT};
					case Dimension(n, _, _, unit):
						var c = CssCalc.canonical(n, Css.lower(unit));
						if (c == null || c.unit != "deg") throw new Bad();
						return {v: c.value, kind: ANGLE};
					case Ident(w) if (Css.lower(w) == "none"): return {v: Math.NaN, kind: NONE};
					case _:
				}
			case Function(_, _, _, _):
				// (a math function's NaN is 0, its infinities clamped later)
				var n = CssCalc.parse(v);
				if (n != null) switch CssCalc.simplify(n) {
					case Value(x, ""): return {v: Math.isNaN(x) ? 0 : x, kind: NUMBER};
					case Value(x, "%"): return {v: Math.isNaN(x) ? 0 : x, kind: PERCENT};
					case Value(x, "deg"): return {v: Math.isNaN(x) ? 0 : x, kind: ANGLE};
					case _:
				}
			case _:
		}
		throw new Bad();
	}

	// (a number as it is, a percentage times scale; an angle is a hue's alone)
	static function channel(x:{v:Float, kind:Int}, scale:Float, _):Float
		return switch x.kind {
			case NUMBER | NONE: x.v;
			case PERCENT: x.v * scale;
			case _: throw new Bad();
		}

	static function hue(x:{v:Float, kind:Int}):Float
		return switch x.kind {
			case NUMBER | ANGLE | NONE: x.v;
			case _: throw new Bad();
		}

	// (a hue in [0, 360))
	static function turn(h:Float):Float {
		if (Math.isNaN(h) || !Math.isFinite(h)) return h;
		var r = h % 360;
		return r < 0 ? r + 360 : r;
	}

	static function alphaOf(x:{v:Float, kind:Int}):Float
		return switch x.kind {
			case NUMBER: clamp(x.v, 0, 1);
			case PERCENT: clamp(x.v / 100, 0, 1);
			case NONE: Math.NaN;
			case _: throw new Bad();
		}

	static inline function clamp(x:Float, lo:Float, hi:Float):Float
		return x < lo ? lo : x > hi ? hi : x;

	static function clampNaN(x:Float, lo:Float, hi:Float):Float
		return Math.isNaN(x) ? x : clamp(x, lo, hi);

	static function isSpace(v:CssValue):Bool
		return switch v {
			case Token(t): t.kind.match(Whitespace);
			case _: false;
		}

	static function isComma(v:CssValue):Bool
		return switch v {
			case Token(t): t.kind.match(Comma);
			case _: false;
		}

	static function isDelim(v:CssValue, d:String):Bool
		return switch v {
			case Token(t): switch t.kind {
					case Delim(x): x == d;
					case _: false;
				}
			case _: false;
		}

	// ---- serialization (Color 4 §15)

	// As a specified value: a keyword as one, the legacy forms (hsl() and
	// hwb() too, unless a component is none) as rgb() or rgba().
	public static function specified(c:CssColorValue):String {
		if (c.keyword != null) return c.keyword;
		return written(c);
	}

	// As a computed value: keywords resolved (currentcolor to `current`,
	// when known), none in a legacy form as 0.
	public static function computed(c:CssColorValue, ?current:String):String {
		if (c.keyword == "currentcolor") return current ?? "currentcolor";
		if (c.keyword != null && c.c.length == 0) return c.keyword;
		if (c.space == "hsl" || c.space == "hwb" || c.space == "rgb")
			return rgbText(srgb({space: c.space, c: [for (x in c.c) Math.isNaN(x) ? 0 : x], alpha: c.alpha}), Math.isNaN(c.alpha) ? 0 : c.alpha);
		return written(c);
	}

	static function written(c:CssColorValue):String {
		var none = Lambda.exists(c.c, Math.isNaN) || Math.isNaN(c.alpha);
		return switch c.space {
			case "rgb" if (!none): rgbText(c.c, c.alpha);
			case "hsl" | "hwb" if (!none): rgbText(srgb(c), c.alpha);
			case "rgb": 'color(srgb ${[for (x in c.c) num(x / 255)].join(" ")}${alphaText(c.alpha)})';
			case "hsl": 'hsl(${num(c.c[0])} ${pct(c.c[1])} ${pct(c.c[2])}${alphaText(c.alpha)})';
			case "hwb": 'hwb(${num(c.c[0])} ${pct(c.c[1])} ${pct(c.c[2])}${alphaText(c.alpha)})';
			case "lab" | "lch" | "oklab" | "oklch": '${c.space}(${[for (x in c.c) num(x)].join(" ")}${alphaText(c.alpha)})';
			case _: 'color(${c.space} ${[for (x in c.c) num(x)].join(" ")}${alphaText(c.alpha)})';
		}
	}

	static function num(x:Float):String
		return Math.isNaN(x) ? "none" : CssNumber.format(x);

	static function pct(x:Float):String
		return Math.isNaN(x) ? "none" : CssNumber.format(x) + "%";

	static function alphaText(a:Float):String
		return Math.isNaN(a) ? " / none" : a >= 1 ? "" : ' / ${CssNumber.format(a)}';

	static function rgbText(c:Array<Float>, alpha:Float):String {
		// (a hair over, for 127.5 computed as 127.49999)
		var rgb = [for (x in c) Std.string(Math.round(clamp(x, 0, 255) + 1e-9))].join(", ");
		return alpha >= 1 ? 'rgb($rgb)' : 'rgba($rgb, ${CssNumber.format(clamp(alpha, 0, 1))})';
	}

	// A legacy form's sRGB, 0 to 255: hsl() and hwb() converted (Color 4 §7.1, §8.1).
	public static function srgb(c:CssColorValue):Array<Float> {
		return switch c.space {
			case "hsl": [for (x in hsl(c.c[0], c.c[1] / 100, c.c[2] / 100)) x * 255];
			case "hwb":
				var w = c.c[1] / 100, b = c.c[2] / 100;
				if (w + b >= 1) {
					var g = w / (w + b) * 255;
					[g, g, g];
				} else [for (x in hsl(c.c[0], 1, 0.5)) (x * (1 - w - b) + w) * 255];
			case _: c.c;
		}
	}

	static function hsl(h:Float, s:Float, l:Float):Array<Float> {
		h = h % 360;
		if (h < 0) h += 360;
		if (s < 0) s = 0;
		function f(n:Float):Float {
			var k = (n + h / 30) % 12;
			var a = s * Math.min(l, 1 - l);
			return l - a * Math.max(-1, Math.min(Math.min(k - 3, 9 - k), 1));
		}
		return [f(0), f(8), f(4)];
	}

	static var table:Null<Map<String, Int>>;

	static function names():Map<String, Int> {
		if (table != null) return table;
		var t = new Map<String, Int>();
		for (pair in NAMED.split(" ")) {
			var kv = pair.split(":");
			t.set(kv[0], Std.parseInt("0x" + kv[1]));
		}
		return table = t;
	}

	// (CSS Color 4's 148 named colours, as helder.gfx.CssColor has them)
	static final NAMED = "aliceblue:f0f8ff antiquewhite:faebd7 aqua:00ffff aquamarine:7fffd4 azure:f0ffff beige:f5f5dc bisque:ffe4c4 black:000000 blanchedalmond:ffebcd blue:0000ff blueviolet:8a2be2 brown:a52a2a burlywood:deb887 cadetblue:5f9ea0 chartreuse:7fff00 chocolate:d2691e coral:ff7f50 cornflowerblue:6495ed cornsilk:fff8dc crimson:dc143c cyan:00ffff darkblue:00008b darkcyan:008b8b darkgoldenrod:b8860b darkgray:a9a9a9 darkgreen:006400 darkgrey:a9a9a9 darkkhaki:bdb76b darkmagenta:8b008b darkolivegreen:556b2f darkorange:ff8c00 darkorchid:9932cc darkred:8b0000 darksalmon:e9967a darkseagreen:8fbc8f darkslateblue:483d8b darkslategray:2f4f4f darkslategrey:2f4f4f darkturquoise:00ced1 darkviolet:9400d3 deeppink:ff1493 deepskyblue:00bfff dimgray:696969 dimgrey:696969 dodgerblue:1e90ff firebrick:b22222 floralwhite:fffaf0 forestgreen:228b22 fuchsia:ff00ff gainsboro:dcdcdc ghostwhite:f8f8ff gold:ffd700 goldenrod:daa520 gray:808080 green:008000 greenyellow:adff2f grey:808080 honeydew:f0fff0 hotpink:ff69b4 indianred:cd5c5c indigo:4b0082 ivory:fffff0 khaki:f0e68c lavender:e6e6fa lavenderblush:fff0f5 lawngreen:7cfc00 lemonchiffon:fffacd lightblue:add8e6 lightcoral:f08080 lightcyan:e0ffff lightgoldenrodyellow:fafad2 lightgray:d3d3d3 lightgreen:90ee90 lightgrey:d3d3d3 lightpink:ffb6c1 lightsalmon:ffa07a lightseagreen:20b2aa lightskyblue:87cefa lightslategray:778899 lightslategrey:778899 lightsteelblue:b0c4de lightyellow:ffffe0 lime:00ff00 limegreen:32cd32 linen:faf0e6 magenta:ff00ff maroon:800000 mediumaquamarine:66cdaa mediumblue:0000cd mediumorchid:ba55d3 mediumpurple:9370db mediumseagreen:3cb371 mediumslateblue:7b68ee mediumspringgreen:00fa9a mediumturquoise:48d1cc mediumvioletred:c71585 midnightblue:191970 mintcream:f5fffa mistyrose:ffe4e1 moccasin:ffe4b5 navajowhite:ffdead navy:000080 oldlace:fdf5e6 olive:808000 olivedrab:6b8e23 orange:ffa500 orangered:ff4500 orchid:da70d6 palegoldenrod:eee8aa palegreen:98fb98 paleturquoise:afeeee palevioletred:db7093 papayawhip:ffefd5 peachpuff:ffdab9 peru:cd853f pink:ffc0cb plum:dda0dd powderblue:b0e0e6 purple:800080 rebeccapurple:663399 red:ff0000 rosybrown:bc8f8f royalblue:4169e1 saddlebrown:8b4513 salmon:fa8072 sandybrown:f4a460 seagreen:2e8b57 seashell:fff5ee sienna:a0522d silver:c0c0c0 skyblue:87ceeb slateblue:6a5acd slategray:708090 slategrey:708090 snow:fffafa springgreen:00ff7f steelblue:4682b4 tan:d2b48c teal:008080 thistle:d8bfd8 tomato:ff6347 turquoise:40e0d0 violet:ee82ee wheat:f5deb3 white:ffffff whitesmoke:f5f5f5 yellow:ffff00 yellowgreen:9acd32";
}

private class Bad extends haxe.Exception {
	public function new()
		super("not a colour");
}
