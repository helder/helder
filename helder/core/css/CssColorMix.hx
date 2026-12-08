package helder.core.css;

import helder.core.css.CssCalc;
import helder.core.css.CssColors;

// color-mix() of CSS Color 5 §3 (CssColorMixValue): parsed, serialized,
// resolved.
@:access(helder.core.css.CssColors)
class CssColorMix {
	static final SPACES = ("srgb srgb-linear display-p3 display-p3-linear a98-rgb prophoto-rgb rec2020 lab oklab xyz xyz-d50 xyz-d65"
		+ " hsl hwb lch oklch").split(" ");
	static final HUES = "shorter longer increasing decreasing".split(" ");

	// color-mix()'s arguments as a colour (null: not one): [in <space> [<hue> hue]?,]? [<color> && <percentage [0,100]>?]#
	public static function parse(values:Array<CssValue>):Null<CssColorValue> {
		var groups:Array<Array<CssValue>> = [[]];
		for (v in values) if (CssColors.isComma(v)) groups.push([]) else if (!CssColors.isSpace(v)) groups[groups.length - 1].push(v);
		var space = "oklab", hue:Null<String> = null;
		if (groups[0].length > 0 && word(groups[0][0]) == "in") {
			var m = groups.shift();
			space = m.length > 1 ? word(m[1]) : null;
			if (space == null || !SPACES.contains(space)) return null;
			if (space == "xyz") space = "xyz-d65";
			if (m.length == 4) {
				hue = word(m[2]);
				if (!HUES.contains(hue) || word(m[3]) != "hue" || !polar(space)) return null;
			} else if (m.length != 2) return null;
		}
		if (groups.length == 0) return null;
		var items:Array<CssColorMixItem> = [];
		for (g in groups) {
			var color:Null<CssColorValue> = null, pct:Null<CssColorPart> = null;
			if (g.length == 0 || g.length > 2) return null;
			for (v in g) {
				var p = percentage(v);
				if (p != null && pct == null) pct = p else if (p == null && color == null && (color = CssColors.parse(v)) != null) {} else return null;
			}
			if (color == null) return null;
			items.push(pct == null ? {color: color} : {color: color, pct: pct});
		}
		return {space: space, c: [], alpha: Math.NaN, mix: {space: space, hue: hue, items: items}};
	}

	static function word(v:CssValue):Null<String>
		return switch v {
			case Token(_.kind => Ident(w)): Css.lower(w);
			case _: null;
		}

	static function polar(space:String):Bool
		return space == "hsl" || space == "hwb" || space == "lch" || space == "oklch";

	// (a percentage: a literal in [0, 100], a math function of one)
	static function percentage(v:CssValue):Null<CssColorPart> {
		var p = try CssColors.component(v) catch (_:Dynamic) null;
		if (p == null || p.kind != CssColors.PERCENT) return null;
		if (p.expr == null && (p.v < 0 || p.v > 100)) return null;
		return p;
	}

	// As specified (Color 5 §3.3): the method but Oklab's and a shorter hue,
	// two colours' percentages as they add to 100 (50% each left out)
	public static function specified(m:CssColorMixValue, color:CssColorValue->String):String {
		var method = m.space == "oklab" && m.hue == null ? "" : 'in ${m.space}${m.hue == null || m.hue == "shorter" ? "" : ' ${m.hue} hue'}, ';
		var texts = [for (it in m.items) it.pct == null ? null : CssColors.partText(it.pct)];
		if (m.items.length == 2) {
			var a = m.items[0].pct, b = m.items[1].pct;
			inline function literal(p:Null<CssColorPart>):Bool
				return p != null && p.expr == null;
			if (literal(a) && b == null) texts[1] = CssNumber.format(100 - a.v) + "%";
			if (literal(b) && a == null) texts[0] = CssNumber.format(100 - b.v) + "%";
			if (texts[0] == "50%" && texts[1] == "50%") texts = [null, null];
		}
		return 'color-mix($method${[for (k in 0...m.items.length) color(m.items[k].color) + (texts[k] == null ? "" : ' ${texts[k]}')].join(", ")})';
	}

	// The mix resolved (null: a colour or a percentage that can't be yet):
	// the percentages normalized (those left out sharing what the others
	// leave of 100, past 100 scaled down, under it the alpha as much less),
	// then each colour mixed into the ones before it in the space,
	// premultiplied, a missing component the other's (Color 4 §12)
	public static function absolute(m:CssColorMixValue, resolve:CssColorValue->Null<CssColorValue>, ?ctx:CssCalcContext):Null<CssColorValue> {
		var space = m.space == "xyz" ? "xyz-d65" : m.space;
		var colors = [], weights:Array<Null<Float>> = [];
		for (it in m.items) {
			var c = resolve(it.color);
			if (c == null || c.c.length < 3) return null;
			colors.push(c);
			if (it.pct == null) weights.push(null) else {
				var v = it.pct.expr == null ? it.pct.v : switch CssCalc.simplify(it.pct.expr, ctx) {
					case Value(x, "%"): x;
					case _: return null;
				}
				weights.push(Math.isNaN(v) ? 0 : v < 0 ? 0 : v > 100 ? 100 : v);
			}
		}
		var given = 0.0, left = 0;
		for (w in weights) if (w == null) left++ else given += w;
		var share = left > 0 && given < 100 ? (100 - given) / left : 0.0;
		var ws = [for (w in weights) w ?? share];
		var total = given + share * left;
		var scale = total < 100 ? total / 100 : 1.0;
		var hue = space == "hsl" || space == "hwb" ? 0 : space == "lch" || space == "oklch" ? 2 : -1;
		var run = CssColorSpace.convert(colors[0].space, colors[0].c, space), alpha = colors[0].alpha, weight = ws[0];
		for (k in 1...colors.length) {
			var next = CssColorSpace.convert(colors[k].space, colors[k].c, space), a = colors[k].alpha;
			var sum = weight + ws[k];
			var t = sum == 0 ? 0.5 : ws[k] / sum;
			var r = mix(run, alpha, next, a, t, hue, m.hue ?? "shorter");
			run = r.c;
			alpha = r.alpha;
			weight = sum;
		}
		if (hue >= 0 && !Math.isNaN(run[hue])) run[hue] = turn(run[hue]);
		return {space: space, c: run, alpha: Math.isNaN(alpha) ? alpha : alpha * scale};
	}

	static function mix(a:Array<Float>, alphaA:Float, b:Array<Float>, alphaB:Float, t:Float, hue:Int, method:String):{c:Array<Float>, alpha:Float} {
		a = a.copy();
		b = b.copy();
		for (k in 0...3) {
			if (Math.isNaN(a[k])) a[k] = b[k];
			if (Math.isNaN(b[k])) b[k] = a[k];
		}
		if (Math.isNaN(alphaA)) alphaA = alphaB;
		if (Math.isNaN(alphaB)) alphaB = alphaA;
		if (hue >= 0 && !Math.isNaN(a[hue])) {
			var h1 = turn(a[hue]), h2 = turn(b[hue]), d = h2 - h1;
			switch method {
				case "longer":
					if (d > 0 && d < 180) h1 += 360 else if (d > -180 && d <= 0) h2 += 360;
				case "increasing":
					if (h2 < h1) h2 += 360;
				case "decreasing":
					if (h1 < h2) h1 += 360;
				case _:
					if (d > 180) h1 += 360 else if (d < -180) h2 += 360;
			}
			a[hue] = h1;
			b[hue] = h2;
		}
		// (premultiplied but the hue, then divided by the alpha; none an opaque one's, both transparent as they are)
		var pa = Math.isNaN(alphaA) ? 1.0 : alphaA, pb = Math.isNaN(alphaB) ? 1.0 : alphaB;
		var alpha = pa + (pb - pa) * t;
		var c = [for (k in 0...3) if (Math.isNaN(a[k])) Math.NaN else if (k == hue) a[k] + (b[k] - a[k]) * t else if (alpha == 0) 0.0 else (a[k] * pa + (b[k] * pb - a[k] * pa) * t) / alpha];
		return {c: c, alpha: Math.isNaN(alphaA) ? Math.NaN : alpha};
	}

	static function turn(h:Float):Float {
		var r = h % 360;
		return r < 0 ? r + 360 : r;
	}
}
