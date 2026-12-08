package helder.engine.ui.box;

import helder.engine.css.CssTerm;
import helder.engine.text.FontFeature;
import helder.engine.ui.flow.InlineValues;

using StringTools;

// The text properties' computed terms as the inline engine's values (a
// BoxStyle's text part, read once from the cascade's style).
class TextTerms {
	public static function variations(t:Array<CssTerm>):Null<Map<String, Float>> {
		if (t.length == 0 || t[0].match(Keyword("normal"))) return null;
		var out = new Map<String, Float>(), tag:Null<String> = null;
		for (x in t) switch x {
			case Str(v): tag = v;
			case Number(v, _) if (tag != null): out.set(tag, v);
			case _:
		}
		return out;
	}

	// font-size-adjust's metric and value (null: none; NaN: from-font)
	public static function sizeAdjust(t:Array<CssTerm>):Null<InlineSizeAdjust> {
		var metric = "ex-height", value = Math.NaN;
		for (x in t) switch x {
			case Keyword("none"): return null;
			case Keyword("from-font"):
			case Keyword(m): metric = m;
			case Number(v, _): value = v;
			case _:
		}
		return t.length == 0 ? null : {metric: metric, value: value};
	}

	// font-variant-caps, -numeric, -east-asian, -position and historical-forms
	// as their features, font-feature-settings' over them (CSS Fonts 4 §7.2)
	public static function features(s:ComputedBoxStyle):Null<Array<FontFeature>> {
		var out:Array<FontFeature> = [];
		for (p in ["font-variant-caps", "font-variant-numeric", "font-variant-east-asian", "font-variant-position", "font-variant-alternates"])
			for (t in s.terms(p)) switch t {
				case Keyword(v): for (tag in VARIANTS.get(v) ?? []) out.push({tag: tag, value: 1});
				case Func(f, args): alternates(f, [for (a in args) switch a {
						case Ident(n) | Keyword(n): n;
						case _: null;
					}], s, out);
				case _:
			}
		var asked = settings(s.terms("font-feature-settings"));
		if (asked != null)
			for (f in asked) {
				for (o in out.copy())
					if (o.tag == f.tag) out.remove(o);
				out.push(f);
			}
		return out.length == 0 ? null : out;
	}

	// (font-variant-alternates' functions, their names' values as @font-feature-values gives them for the fonts, Fonts 4
	// §6.8: stylistic salt, each styleset's ssNN, a character-variant cvNN at its second value, swash swsh and cswh,
	// ornaments ornm, annotation nalt; a name without values none)
	static function alternates(f:String, names:Array<Null<String>>, s:ComputedBoxStyle, out:Array<FontFeature>) {
		inline function two(n:Int):String
			return n < 10 ? '0$n' : '$n';
		for (n in names) {
			if (n == null) continue;
			var v = s.featureValues(f, n);
			if (v == null) continue;
			switch f {
				case "stylistic": out.push({tag: "salt", value: v[0]});
				case "styleset": for (k in v) if (k >= 1 && k <= 99) out.push({tag: 'ss${two(k)}', value: 1});
				case "character-variant" if (v[0] >= 1 && v[0] <= 99): out.push({tag: 'cv${two(v[0])}', value: v.length > 1 ? v[1] : 1});
				case "swash":
					out.push({tag: "swsh", value: v[0]});
					out.push({tag: "cswh", value: v[0]});
				case "ornaments": out.push({tag: "ornm", value: v[0]});
				case "annotation": out.push({tag: "nalt", value: v[0]});
				case _:
			}
		}
	}

	static final VARIANTS = [
		"small-caps" => ["smcp"], "all-small-caps" => ["smcp", "c2sc"], "petite-caps" => ["pcap"], "all-petite-caps" => ["pcap", "c2pc"],
		"unicase" => ["unic"], "titling-caps" => ["titl"], "lining-nums" => ["lnum"], "oldstyle-nums" => ["onum"], "proportional-nums" => ["pnum"],
		"tabular-nums" => ["tnum"], "diagonal-fractions" => ["frac"], "stacked-fractions" => ["afrc"], "ordinal" => ["ordn"], "slashed-zero" => ["zero"],
		"jis78" => ["jp78"], "jis83" => ["jp83"], "jis90" => ["jp90"], "jis04" => ["jp04"], "simplified" => ["smpl"], "traditional" => ["trad"],
		"full-width" => ["fwid"], "proportional-width" => ["pwid"], "ruby" => ["ruby"], "sub" => ["subs"], "super" => ["sups"], "historical-forms" => ["hist"]
	];

	// (a font-variant keyword's features' tags: "tabular-nums", tnum)
	public static function variant(word:String):Array<String>
		return VARIANTS.get(word) ?? [];

	static function settings(t:Array<CssTerm>):Null<Array<FontFeature>> {
		if (t.length == 0 || t[0].match(Keyword("normal"))) return null;
		var text = [for (x in t) switch x {
			case Str(v): "'" + v + "'";
			case Number(v, _): Std.string(Std.int(v));
			case Keyword(v): v;
			case Delim(","): ",";
			case _: "";
		}].join(" ").replace(" ,", ",");
		return FontFeature.parse(text);
	}

	public static function ligatures(t:Array<CssTerm>):InlineLigatures {
		var v = 0;
		for (x in t) switch x {
			case Keyword("none"): v |= InlineLigatures.None;
			case Keyword("no-common-ligatures"): v |= InlineLigatures.NoCommon;
			case Keyword("no-contextual"): v |= InlineLigatures.NoContextual;
			case Keyword("discretionary-ligatures"): v |= InlineLigatures.Discretionary;
			case Keyword("historical-ligatures"): v |= InlineLigatures.Historical;
			case _:
		}
		return v;
	}

	public static function transform(t:Array<CssTerm>):InlineTransform {
		var v = 0;
		for (x in t) switch x {
			case Keyword("capitalize"): v |= InlineTransform.Capitalize;
			case Keyword("uppercase"): v |= InlineTransform.Uppercase;
			case Keyword("lowercase"): v |= InlineTransform.Lowercase;
			case Keyword("full-width"): v |= InlineTransform.FullWidth;
			case Keyword("full-size-kana"): v |= InlineTransform.FullSizeKana;
			case _:
		}
		return v;
	}

	public static function align(v:String, fallback:InlineAlign):InlineAlign
		return switch v {
			case "start": Start;
			case "end": End;
			case "left" | "-webkit-left": Left;
			case "right" | "-webkit-right": Right;
			case "center" | "-webkit-center": Center;
			case "justify": Justify;
			case "match-parent": MatchParent;
			case "auto": Auto;
			case _: fallback;
		}

	public static function vertical(kind:String):InlineVerticalAlign
		return switch kind {
			case "sub": Sub;
			case "super": Super;
			case "text-top": TextTop;
			case "text-bottom": TextBottom;
			case "middle": Middle;
			case "top": Top;
			case "bottom": Bottom;
			case "length": Length;
			case "percent": Percent;
			case _: Baseline;
		}

	public static function decoration(t:Array<CssTerm>):InlineDecoration {
		var v = 0;
		for (x in t) switch x {
			case Keyword("underline"): v |= InlineDecoration.Underline;
			case Keyword("overline"): v |= InlineDecoration.Overline;
			case Keyword("line-through"): v |= InlineDecoration.LineThrough;
			case _:
		}
		return v;
	}
}
