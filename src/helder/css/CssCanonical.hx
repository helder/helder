package helder.css;

import helder.css.CssGrammar;
import helder.css.CssTerm;

// A specified value's canonical form: what CSSOM serializes when a value
// can be written several ways. The grammar's order comes from the
// matcher; here, the shortest of equivalent forms where the property's
// spec (or every browser) says so.
class CssCanonical {
	public static function terms(property:String, terms:Array<CssTerm>):Array<CssTerm>
		return collapse(property, forms(property, terms));

	static function forms(property:String, terms:Array<CssTerm>):Array<CssTerm> {
		return switch property {
			case "display": display(terms);
			case "align-content" | "align-items" | "align-self" | "justify-content" | "justify-items" | "justify-self" | "place-content" | "place-items"
				| "place-self":
				// (`first baseline` is `baseline`)
				[for (k in 0...terms.length) if (!(terms[k].match(Keyword("first")) && k + 1 < terms.length && terms[k + 1].match(Keyword("baseline")))) terms[k]];
			case "grid-auto-flow" if (terms.length == 2 && terms[0].match(Keyword("row"))): [terms[1]];
			case "counter-increment" | "counter-reset" | "counter-set":
				// (a counter's number when it has none: 1 to increment, 0 to set; a reversed one's counts down from its items)
				var out:Array<CssTerm> = [];
				for (k in 0...terms.length) {
					out.push(terms[k]);
					if (terms[k].match(Ident(_)) && (k + 1 >= terms.length || !terms[k + 1].match(Number(_, _) | Calc(_, _, _))))
						out.push(Number(property == "counter-increment" ? 1 : 0, true));
				}
				out;
			case "background-size": CssText.unlayers([for (l in CssText.layers(terms)) l.length == 1 && !l[0].match(Keyword("cover" | "contain" | "auto")) ? l.concat([Keyword("auto")]) : l]);
			case "background-repeat": CssText.unlayers([for (l in CssText.layers(terms)) repeat(l)]);
			case "background-position" | "object-position": CssText.unlayers([for (l in CssText.layers(terms)) position(l)]);
			case "opacity":
				[for (t in terms) switch t {
					case Percentage(p): Number(p / 100, false);
					case _: t;
				}];
			case "font-feature-settings":
				// (a feature's value 1 or on is its default)
				[for (k in 0...terms.length) if (!(k > 0 && terms[k - 1].match(Str(_)) && terms[k].match(Keyword("on") | Number(1, _)))) terms[k]];
			case "font-style":
				switch terms {
					case [Keyword("oblique"), Dimension(0, "deg")]: [Keyword("normal")];
					case [Keyword("oblique"), Dimension(14, "deg")]: [Keyword("oblique")];
					case _: terms;
				}
			case "content" | "list-style-type" | "list-style": [for (t in terms) counters(t)];
			case _: terms;
		}
	}

	// Display 3's short forms: block flow is block, inline flex inline-flex, block flow list-item list-item.
	static function display(terms:Array<CssTerm>):Array<CssTerm> {
		var w = [for (t in terms) switch t {
			case Keyword(k): k;
			case _: return terms;
		}];
		var outside = w.filter(x -> x == "block" || x == "inline" || x == "run-in")[0];
		var inside = w.filter(x -> ["flow", "flow-root", "table", "flex", "grid", "ruby"].contains(x))[0];
		var out = if (w.contains("list-item")) {
			[outside == "block" ? null : outside, inside == "flow-root" ? inside : null, "list-item"].filter(x -> x != null);
		} else if (outside == null && inside == null) w else if (inside == null || inside == "flow") [outside ?? "block"] else if (inside == "ruby") {
			outside == null || outside == "inline" ? ["ruby"] : [outside, "ruby"];
		} else switch outside {
			case null | "block": [inside];
			case "inline": [inside == "flow-root" ? "inline-block" : 'inline-$inside'];
			case o: [o, inside];
		}
		return [for (x in out) Keyword(x)];
	}

	// a repeat-style's two of a kind as one, repeat no-repeat as repeat-x
	static function repeat(l:Array<CssTerm>):Array<CssTerm>
		return switch l {
			case [Keyword("repeat"), Keyword("no-repeat")]: [Keyword("repeat-x")];
			case [Keyword("no-repeat"), Keyword("repeat")]: [Keyword("repeat-y")];
			case [Keyword(a), Keyword(b)] if (a == b): [l[0]];
			case _: l;
		}

	// a one-value <position> as its two, horizontal first
	static function position(l:Array<CssTerm>):Array<CssTerm>
		return switch l {
			case [Keyword("top" | "bottom" | "y-start" | "y-end")]: [Keyword("center"), l[0]];
			case [Keyword("center")]: [l[0], l[0]];
			case [Keyword("left" | "right" | "x-start" | "x-end")]: [l[0], Keyword("center")];
			case [Keyword(_)]: l;
			case [_]: [l[0], Keyword("center")];
			case [Keyword("top" | "bottom" | "y-start" | "y-end"), Keyword("left" | "right" | "center" | "x-start" | "x-end")]: [l[1], l[0]];
			case _: l;
		}

	// counter()'s and counters()' default style left out, symbols()' default type
	static function counters(t:CssTerm):CssTerm
		return switch t {
			case Func("counter", [name, Delim(","), Ident(s) | Keyword(s)]) if (Css.lower(s) == "decimal"): Func("counter", [name]);
			case Func("counters", [name, Delim(","), sep, Delim(","), Ident(s) | Keyword(s)]) if (Css.lower(s) == "decimal"): Func("counters", [name, Delim(","), sep]);
			case Func("counter", args): Func("counter", [for (a in args) counters(a)]);
			case Func("counters", args): Func("counters", [for (a in args) counters(a)]);
			case Func("symbols", args) if (args.length > 1 && args[0].match(Keyword("symbolic"))): Func("symbols", args.slice(1));
			case _: t;
		}

	// (a {1,4} of sides as few as say the same, a {1,2} or `a b?` pair as one when both are)
	static function collapse(property:String, terms:Array<CssTerm>):Array<CssTerm> {
		var p = CssGrammars.property(property);
		if (p == null) return terms;
		var max = switch CssGrammars.of(p.syntax) {
			case Repeat(_, 1, 4, false): 4;
			case Repeat(_, 1, 2, false): 2;
			case Sequence([a, Repeat(b, 0, 1, false)]) if (single(a) && single(b)): 2;
			case _: 0;
		}
		if (max == 0 || terms.length > max || terms.length < 2) return terms;
		for (t in terms) if (t.match(Delim(_))) return terms;
		var s = [for (t in terms) CssText.term(t)];
		var n = s.length;
		if (max == 2) return s[0] == s[1] ? [terms[0]] : terms;
		if (n == 4 && s[3] == s[1]) n = 3;
		if (n == 3 && s[2] == s[0]) n = 2;
		if (n == 2 && s[1] == s[0]) n = 1;
		return terms.slice(0, n);
	}

	static function single(g:CssGrammar):Bool
		return g.match(Prop(_) | Named(_, _));
}
