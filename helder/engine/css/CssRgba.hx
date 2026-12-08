package helder.engine.css;

import helder.core.Color;
import helder.core.css.CssColorSpace;
import helder.core.css.CssColors.CssColorValue;

import helder.core.css.CssColors;
import helder.engine.css.CssTerm;

// A computed colour as sRGB floats (0 to 1, alpha too), or a keyword
// (currentcolor, kept as such: it's the element's color when used;
// auto). Interned per document.
@:allow(helder.core.css.CssColorSpace)
class CssRgba {
	public static final OTHER = new CssRgba(null, 0, 0, 0, 0, []);

	public final keyword:Null<String>;
	public final r:Float;
	public final g:Float;
	public final b:Float;
	public final a:Float;
	public final terms:Array<CssTerm>;
	@:allow(helder.engine.css) @:allow(helder.core.css) var id = -1;
	var pending:Null<CssColorValue> = null;

	function new(keyword:Null<String>, r:Float, g:Float, b:Float, a:Float, terms:Array<CssTerm>) {
		this.keyword = keyword;
		this.r = r;
		this.g = g;
		this.b = b;
		this.a = a;
		this.terms = terms;
	}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	static function of(t:Array<CssTerm>):Null<CssRgba>
		return t.length != 1 ? null : switch t[0] {
			// (a relative colour: resolved, else of currentcolor, resolved with it)
			case Color(c) if (CssColors.deferred(c)):
				var a = CssColors.absolute(c);
				// (its terms the relative colour's: what's written)
				if (a != null) {
					var rgb = CssColorSpace.srgb(a);
					new CssRgba(null, rgb[0], rgb[1], rgb[2], Math.isNaN(a.alpha) ? 0 : a.alpha, t);
				} else {
					var r = new CssRgba("currentcolor", 0, 0, 0, 0, t);
					r.pending = c;
					r;
				}
			case Color(c) if (c.keyword == "currentcolor"): new CssRgba("currentcolor", 0, 0, 0, 0, t);
			case Color(c) if (c.c.length == 3):
				var rgb = CssColorSpace.srgb(c);
				new CssRgba(null, rgb[0], rgb[1], rgb[2], c.alpha, t);
			// (a system colour, as computed: kept by name)
			case Color(c): new CssRgba(c.keyword, 0, 0, 0, c.alpha, t);
			case Keyword(k): new CssRgba(k, 0, 0, 0, 0, t);
			case _: null;
		}

	// A computed colour's terms as 0xAARRGGBB, sRGB clipped; null: a keyword's
	// (currentcolor, a system colour) or not a colour
	public static function argb(t:Array<CssTerm>):Null<Int> {
		var c = of(t);
		if (c == null || c.keyword != null) return null;
		inline function byte(x:Float):Int {
			var v = Math.round(Math.isNaN(x) ? 0 : x < 0 ? 0 : x > 1 ? 255 : x * 255);
			return v < 0 ? 0 : v > 255 ? 255 : v;
		}
		return byte(c.a) << 24 | byte(c.r) << 16 | byte(c.g) << 8 | byte(c.b);
	}

	public var current(get, never):Bool;

	inline function get_current():Bool
		return keyword == "currentcolor";

	// This colour, currentcolor as the given one.
	public function resolve(color:CssRgba):CssRgba {
		if (pending == null) return current ? color : this;
		var a = CssColors.absolute(pending, {space: "srgb", c: [color.r, color.g, color.b], alpha: color.a});
		return a == null ? color : of([Color(a)]);
	}
}
