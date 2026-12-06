package helder.engine.css;

import helder.core.css.CssCalc;
import helder.engine.css.CssTerm;

using Lambda;

// clip-path's basic shapes (Shapes 1) and masks' lists (Masking 1) beyond
// their grammars: the shapes' shortest form, rect() and xywh() computed to
// inset(), two shapes of a kind brought to the same arguments to
// interpolate, mask's shorthand.
class CssClipMask {
	static final MASK = ["mask-image", "mask-position-x", "mask-position-y", "mask-size", "mask-repeat", "mask-origin", "mask-clip", "mask-composite", "mask-mode"];

	// clip-path's specified value in its shortest form: the box border-box left out after a shape.
	public static function canonical(terms:Array<CssTerm>):Array<CssTerm> {
		var shaped = terms.exists(t -> t.match(Func(_, _)));
		return [for (t in terms) if (!shaped || !t.match(Keyword("border-box"))) shape(t)];
	}

	static function shape(t:CssTerm):CssTerm
		return switch t {
			case Func("inset", args): Func("inset", shortest(before(args, "round")).concat(corners(args)));
			case Func(f = "rect" | "xywh", args): Func(f, before(args, "round").concat(corners(args)));
			case Func("polygon", args) if (args[0].match(Keyword("nonzero"))): Func("polygon", args.slice(2));
			case Func(f = "circle" | "ellipse", args):
				var radii = before(args, "at"), at = after(args, "at");
				// (closest-side, the default, left out)
				if (radii.foreach(r -> r.match(Keyword("closest-side")))) radii = [];
				Func(f, at.length == 0 ? radii : radii.concat([Keyword("at")]).concat(CssCanonical.position(at)));
			case _: t;
		}

	// clip-path's computed value: rect() and xywh() as the inset() they are, a position as two lengths.
	public static function computed(terms:Array<CssTerm>):Array<CssTerm>
		return canonical([for (t in terms) switch t {
			case Func("rect", args):
				var s = before(args, "round");
				inline function edge(k:Int, end:Bool):CssTerm
					return s[k].match(Keyword("auto")) ? Percentage(0) : end ? rest([s[k]]) : s[k];
				Func("inset", [edge(0, false), edge(1, true), edge(2, true), edge(3, false)].concat(corners(args)));
			case Func("xywh", args):
				var s = before(args, "round");
				Func("inset", [s[1], rest([s[0], s[2]]), rest([s[1], s[3]]), s[0]].concat(corners(args)));
			case Func(f = "circle" | "ellipse", args) if (after(args, "at").length > 0):
				Func(f, before(args, "at").concat([Keyword("at")]).concat(@:privateAccess CssComputed.position(CssCanonical.position(after(args, "at")))));
			case _: t;
		}]);

	// (100% less some lengths)
	static function rest(less:Array<CssTerm>):CssTerm {
		CssCalc.use();
		var nodes = [Value(100, "%")];
		for (t in less) nodes.push(switch t {
			case Percentage(p): Value(-p, "%");
			case Dimension(v, u): Value(-v, u);
			case Number(v, _): Value(-v, "px");
			case Calc(n, _, _): Product([n, Value(-1, "")]);
			case _: Value(0, "px");
		});
		return switch CssCalc.simplify(Sum(nodes)) {
			case Value(v, "%"): Percentage(v);
			case Value(v, u): Dimension(v, u);
			case Sum([Value(p, "%"), Value(0, _)]): Percentage(p);
			case n: Calc(n, "length-percentage", null);
		}
	}

	// mask-composite's computed operators: WebKit's older ones the standard's.
	public static function operators(terms:Array<CssTerm>):Array<CssTerm>
		return [for (t in terms) switch t {
			case Keyword("source-over"): Keyword("add");
			case Keyword("source-in"): Keyword("intersect");
			case Keyword("source-out"): Keyword("subtract");
			case Keyword("xor"): Keyword("exclude");
			case _: t;
		}];

	// ---- a function's arguments

	// those before or after a keyword (round, at)
	public static function before(args:Array<CssTerm>, word:String):Array<CssTerm> {
		var k = find(args, word);
		return k < 0 ? args : args.slice(0, k);
	}

	public static function after(args:Array<CssTerm>, word:String):Array<CssTerm> {
		var k = find(args, word);
		return k < 0 ? [] : args.slice(k + 1);
	}

	static function find(args:Array<CssTerm>, word:String):Int {
		for (k in 0...args.length) switch args[k] {
			case Keyword(w) if (w == word): return k;
			case _:
		}
		return -1;
	}

	// one to four values as all four (top, right, bottom, left; corners from the top left)
	public static function four(t:Array<CssTerm>):Array<CssTerm>
		return [t[0], t[t.length > 1 ? 1 : 0], t[t.length > 2 ? 2 : 0], t[t.length > 3 ? 3 : t.length > 1 ? 1 : 0]];

	// a shape's corner radii, x and y each from the top left; null: square
	public static function radii(args:Array<CssTerm>):Null<Array<CssTerm>> {
		var r = after(args, "round");
		if (r.length == 0) return null;
		var slash = -1;
		for (k in 0...r.length) if (r[k].match(Delim("/"))) slash = k;
		var x = four(slash < 0 ? r : r.slice(0, slash)), y = slash < 0 ? x : four(r.slice(slash + 1));
		return [for (k in 0...8) (k & 1 == 0 ? x : y)[k >> 1]];
	}

	static function shortest(t:Array<CssTerm>):Array<CssTerm> {
		var all = four(t), s = [for (x in all) CssText.term(x)];
		return all.slice(0, s[3] != s[1] ? 4 : s[2] != s[0] ? 3 : s[1] != s[0] ? 2 : 1);
	}

	// (round and its radii, as few as say the same; none where all are 0)
	static function corners(args:Array<CssTerm>):Array<CssTerm> {
		var r = radii(args);
		if (r == null || r.foreach(t -> t.match(Dimension(0, _) | Number(0, _)))) return [];
		var x = shortest([for (k in 0...4) r[2 * k]]), y = shortest([for (k in 0...4) r[2 * k + 1]]);
		var same = CssText.join(x, CssText.term) == CssText.join(y, CssText.term);
		return [Keyword("round")].concat(x).concat(same ? [] : [Delim("/")].concat(y));
	}

	// ---- interpolation (Shapes 1 §4.3)

	// two computed clip-paths between; null: not shapes alike, discrete
	public static function interpolate(a:Array<CssTerm>, b:Array<CssTerm>, t:Float):Null<Array<CssTerm>> {
		if (a.length != b.length) return null;
		var fa = [], fb = [];
		for (k in 0...a.length) switch [a[k], b[k]] {
			case [Func(f = "circle" | "ellipse", aa), Func(g, bb)] if (f == g):
				var sa = before(aa, "at"), sb = before(bb, "at");
				// (Shapes 1 §4.3: circle() and ellipse() only interpolate with explicit length-percentage radii)
				if (sa.length == 0 || sb.length == 0 || sa.exists(r -> r.match(Keyword(_))) || sb.exists(r -> r.match(Keyword(_)))) return null;
				var ata = after(aa, "at"), atb = after(bb, "at");
				var withAt = ata.length > 0 || atb.length > 0;
				fa.push(Func(f, withAt ? sa.concat([Keyword("at")]).concat(ata.length > 0 ? ata : [Percentage(50), Percentage(50)]) : sa));
				fb.push(Func(g, withAt ? sb.concat([Keyword("at")]).concat(atb.length > 0 ? atb : [Percentage(50), Percentage(50)]) : sb));
			case [x, y]:
				fa.push(full(x));
				fb.push(full(y));
		}
		return CssInterpolate.terms(fa, fb, t);
	}

	// (a shape with every argument said)
	static function full(t:CssTerm):CssTerm
		return switch t {
			case Func("inset", args):
				var r = radii(args) ?? [for (_ in 0...8) Dimension(0, "px")];
				Func("inset", four(before(args, "round")).concat([Keyword("round")]).concat([for (k in 0...4) r[2 * k]]).concat([Delim("/")])
					.concat([for (k in 0...4) r[2 * k + 1]]));
			case Func(f = "circle" | "ellipse", args):
				var size = before(args, "at"), at = after(args, "at");
				if (size.length == 0) size = [for (_ in 0...(f == "circle" ? 1 : 2)) Keyword("closest-side")];
				Func(f, size.concat([Keyword("at")]).concat(at.length == 0 ? [Percentage(50), Percentage(50)] : at));
			case _: t;
		}

	// ---- mask

	// mask's layers as its longhands' lists (axes: a position's x and y)
	public static function expand(terms:Array<CssTerm>, axes:Array<CssTerm>->Null<{x:Array<CssTerm>, y:Array<CssTerm>}>):Map<String, Array<CssTerm>> {
		var lists = [for (_ in MASK) new Array<Array<CssTerm>>()];
		for (layer in CssText.layers(terms)) {
			var parts:Array<Array<CssTerm>> = [[Keyword("none")], [Percentage(0)], [Percentage(0)], [Keyword("auto")], [Keyword("repeat")], [Keyword("border-box")],
				[Keyword("border-box")], [Keyword("add")], [Keyword("match-source")]];
			var boxes = 0;
			function each(items:Array<CssTerm>)
				for (x in items) switch x {
					case Part("<mask-reference>", i): parts[0] = i;
					case Part("<position>", p):
						var xy = axes(CssShorthands.plain(p));
						if (xy != null) {
							parts[1] = xy.x;
							parts[2] = xy.y;
						}
					case Part("<bg-size>", s): parts[3] = s;
					case Part("<repeat-style>", r): parts[4] = r;
					// (one box is both the origin and the clip)
					case Part("<coord-box>", b):
						if (boxes++ == 0) parts[5] = b;
						if (!parts[6][0].match(Keyword("no-clip"))) parts[6] = b;
					case Keyword("no-clip"): parts[6] = [x];
					case Part("<compositing-operator>", o): parts[7] = o;
					case Part("<masking-mode>", m): parts[8] = m;
					case Part(_, inner): each(inner);
					case _:
				}
			each(layer);
			for (k in 0...MASK.length) lists[k].push(CssShorthands.plain(parts[k]));
		}
		return [for (k in 0...MASK.length) MASK[k] => CssText.unlayers(lists[k])];
	}

	public static function longhands():Array<String>
		return MASK;

	// a layer's longhands' texts (longhands' order) as mask writes them
	public static function layer(l:Array<String>):String {
		var out = [];
		if (l[0] != "none") out.push(l[0]);
		var place = '${l[1]} ${l[2]}', sized = l[3] != "auto" && l[3] != "auto auto";
		if (sized) out.push('$place / ${l[3]}') else if (place != "0% 0%") out.push(place);
		if (l[4] != "repeat") out.push(l[4]);
		if (l[5] != "border-box" || l[6] != "border-box" && l[6] != "no-clip") out.push(l[5]);
		if (l[6] != l[5]) out.push(l[6]);
		if (l[7] != "add") out.push(l[7]);
		if (l[8] != "match-source") out.push(l[8]);
		return out.length == 0 ? "none" : out.join(" ");
	}
}
