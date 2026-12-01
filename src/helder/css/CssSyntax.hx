package helder.css;

import helder.css.CssCalc;
import helder.css.CssColors;
import helder.css.CssComputed;
import helder.css.CssTerm;
import helder.css.CssToken;

// An @property rule (Properties and Values API 1 §3): a custom property registered, its values of a syntax (as
// written, * the universal one's), inherited or not, its initial value (null: none, the universal syntax's)
typedef CssPropertyRule = {name:String, syntax:String, inherits:Bool, initial:Null<Array<CssValue>>}

// A registered custom property's syntax (Properties and Values API 1 §5):
// * or components of the data types it names, and idents, each with +
// or #, between |. rule() reads an @property's descriptors (§3: syntax
// and inherits optional, * and true where left out or invalid; an
// initial value that doesn't parse or isn't computationally independent
// drops the rule; one left out where the syntax isn't * keeps the rule,
// which registers nothing: registers()). computed() is a value of the syntax computed, as
// tokens to substitute (written as getComputedStyle has them): built
// from the computed terms, so that compiled sheets link no tokenizer.
class CssSyntax {
	static final TYPES = [
		"angle", "color", "custom-ident", "image", "integer", "length", "length-percentage", "number", "percentage", "resolution", "string", "time",
		"url", "transform-function", "transform-list"
	];
	static final RESERVED = ["default", "initial", "inherit", "unset", "revert", "revert-layer"];
	// (the units that depend on the element or its container: not computationally independent)
	static final RELATIVE = [
		"em", "ex", "cap", "ch", "ic", "lh", "rlh", "rem", "rex", "rcap", "rch", "ric", "cqw", "cqh", "cqi", "cqb", "cqmin", "cqmax"
	];
	static final grammars = new Map<String, CssGrammar>();
	// (the transform functions as written: their terms' names are lowercase)
	static final CAMEL = [
		for (n in ["translateX", "translateY", "translateZ", "translate3d", "scaleX", "scaleY", "scaleZ", "scale3d", "rotateX", "rotateY", "rotateZ", "rotate3d",
			"skewX", "skewY", "matrix3d"]) n.toLowerCase() => n
	];

	// An @property's rule of its descriptors (null: invalid, dropped)
	public static function rule(name:String, declarations:Array<CssDeclaration>):Null<CssPropertyRule> {
		var syntax = "*", inherits = true, initial:Null<Array<CssValue>> = null;
		for (d in declarations) switch Css.lower(d.name) {
			case "syntax":
				switch trim(d.value) {
					case [Token(_.kind => Str(s))] if (valid(s)): syntax = s;
					case _:
				}
			case "inherits":
				switch trim(d.value) {
					case [Token(_.kind => Ident(w))] if (Css.lower(w) == "true" || Css.lower(w) == "false"): inherits = Css.lower(w) == "true";
					case _:
				}
			case "initial-value": initial = trim(d.value);
			case _:
		}
		if (initial != null && !initialOf(syntax, initial)) return null;
		return {name: name, syntax: syntax, inherits: inherits, initial: initial};
	}

	// Whether an @property's rule registers its property: an initial value where its syntax isn't *
	public static function registers(rule:CssPropertyRule):Bool
		return rule.initial != null || universal(rule.syntax);

	// Whether registerProperty() registers a syntax and an initial value (null: none)
	public static function registrable(syntax:String, initial:Null<Array<CssValue>>):Bool
		return valid(syntax) && (initial == null ? universal(syntax) : initialOf(syntax, initial));

	// (an initial value: computationally independent, of the syntax; the universal one's a declaration's value, not a
	// CSS-wide keyword alone)
	static function initialOf(syntax:String, initial:Array<CssValue>):Bool {
		if (!independent(initial)) return false;
		if (!universal(syntax)) return match(syntax, initial) != null;
		var v = trim(initial);
		if (v.length == 1) switch v[0] {
			case Token(_.kind => Ident(w)) if (RESERVED.contains(Css.lower(w)) && Css.lower(w) != "default"): return false;
			case _:
		}
		return declarationValue(v, true);
	}

	// (no bad string or url, no closer without its opener, no ; or ! but in a block)
	static function declarationValue(values:Array<CssValue>, top:Bool):Bool {
		for (v in values) switch v {
			case Token(t):
				switch t.kind {
					case BadString | BadUrl | CloseParen | CloseSquare | CloseCurly: return false;
					case Semicolon | Delim("!") if (top): return false;
					case _:
				}
			case Function(_, args, _, _): if (!declarationValue(args, false)) return false;
			case Block(_, inner, _): if (!declarationValue(inner, false)) return false;
		}
		return true;
	}

	public static function universal(syntax:String):Bool
		return StringTools.trim(syntax) == "*";

	// Whether a syntax string is one (§5.1)
	public static function valid(syntax:String):Bool {
		var s = StringTools.trim(syntax);
		if (s == "*") return true;
		if (s == "") return false;
		for (c in s.split("|")) if (!component(StringTools.trim(c))) return false;
		return true;
	}

	static function component(c:String):Bool {
		var last = c.charAt(c.length - 1), multiplied = last == "+" || last == "#";
		var base = multiplied ? c.substr(0, c.length - 1) : c;
		if (StringTools.startsWith(base, "<")) {
			if (!StringTools.endsWith(base, ">")) return false;
			var name = base.substring(1, base.length - 1);
			return TYPES.contains(name) && !(multiplied && name == "transform-list");
		}
		return IDENT.match(base) && !RESERVED.contains(Css.lower(unescape(base)));
	}

	// (an ident, its escapes too: a hex one and the white space after it, or any other character)
	static final IDENT = ~/^(--|-?([A-Za-z_\x{80}-\x{10FFFF}]|\\[0-9A-Fa-f]{1,6}[ \t\n]?|\\[^0-9A-Fa-f\n]))([A-Za-z0-9_\x{80}-\x{10FFFF}-]|\\[0-9A-Fa-f]{1,6}[ \t\n]?|\\[^0-9A-Fa-f\n])*$/u;

	static function unescape(s:String):String {
		if (s.indexOf("\\") < 0) return s;
		return ~/\\([0-9A-Fa-f]{1,6})[ \t\n]?|\\(.)/g.map(s, r -> {
			var hex = r.matched(1);
			if (hex == null) return r.matched(2);
			var code = Std.parseInt("0x" + hex);
			var b = new StringBuf();
			b.addChar(code == 0 || code > 0x10FFFF || code >= 0xD800 && code <= 0xDFFF ? 0xFFFD : code);
			b.toString();
		});
	}

	// Values' terms of a syntax that isn't the universal one; null: not of it
	public static function match(syntax:String, values:Array<CssValue>):Null<Array<CssTerm>> {
		var components = [for (c in StringTools.trim(syntax).split("|")) unescape(StringTools.trim(c))];
		var g = grammars.get(syntax);
		if (g == null) grammars.set(syntax, g = CssGrammars.of(components.join(" | ")));
		var v = trim(values);
		var terms = v.length == 0 ? null : CssMatch.match(g, v, []);
		if (terms == null) return null;
		// (a syntax's idents as written, case and all, but where a <custom-ident> takes any; a resolution at least 0)
		var idents = [for (c in components) if (!StringTools.startsWith(c, "<")) ~/[+#]$/.replace(c, "")];
		var custom = Lambda.exists(components, c -> StringTools.startsWith(c, "<custom-ident>"));
		for (x in v) switch x {
			case Token(_.kind => Ident(w)) if (!idents.contains(w) && !custom && Lambda.exists(idents, i -> Css.lower(i) == Css.lower(w))): return null;
			case Token(_.kind => Dimension(n, _, _, u)) if (n < 0 && ["dpi", "dpcm", "dppx", "x"].contains(Css.lower(u))): return null;
			case _:
		}
		return terms;
	}

	// (no var(), env() or attr(), no unit of the element's: an initial value's)
	static function independent(values:Array<CssValue>):Bool {
		for (v in values) switch v {
			case Function(name, args, _, _):
				var n = Css.lower(name);
				if (n == "var" || n == "env" || n == "attr" || !independent(args)) return false;
			case Block(_, inner, _): if (!independent(inner)) return false;
			case Token(_.kind => Dimension(_, _, _, unit)): if (RELATIVE.contains(Css.lower(unit))) return false;
			case _:
		}
		return true;
	}

	// A value of a registered property computed: the universal syntax's its
	// tokens, another's its terms computed and written back as tokens; null:
	// not of its syntax (invalid at computed-value time)
	public static function computed(rule:CssPropertyRule, values:Array<CssValue>, ctx:CssComputeContext):Null<Array<CssValue>> {
		if (universal(rule.syntax)) return values;
		var terms = match(rule.syntax, values);
		if (terms == null) return null;
		var out = tokens(CssCanonical.terms("", CssComputed.terms("", CssCanonical.terms("", terms), ctx)));
		return out ?? trim(values);
	}

	// ---- terms as tokens

	static function tokens(terms:Array<CssTerm>):Null<Array<CssValue>> {
		var out:Array<CssValue> = [];
		for (k in 0...terms.length) {
			var t = terms[k];
			var comma = t.match(Delim(","));
			if (k > 0 && !comma) out.push(space());
			var v = token(t);
			if (v == null) return null;
			for (x in v) out.push(x);
		}
		return out;
	}

	static function token(t:CssTerm):Null<Array<CssValue>>
		return switch t {
			case Keyword(n) | Ident(n): [tok(Ident(n))];
			case Number(v, integer): [number(v, "")];
			case Percentage(v): [number(v, "%")];
			case Dimension(v, unit): [number(v, unit)];
			case Str(s): [tok(Str(s))];
			case Url(v, _): [fn("url", [tok(Str(v))])];
			case Color(c): color(c);
			case Calc(n, _, _): [fn("calc", calc(n))];
			case Func(name, args):
				var inner = tokens(args);
				inner == null ? null : [fn(CAMEL.get(name) ?? name, inner)];
			case Delim(","): [tok(Comma)];
			case Delim(d): [tok(Delim(d))];
			case Part(_, ts): tokens(ts);
			case Brackets(_, _) | Raw(_): null;
		}

	// (a colour as computed: currentcolor and the system colours by name, else as CssColors writes it)
	static function color(c:CssColorValue):Null<Array<CssValue>> {
		if (c.keyword == "currentcolor") return [tok(Ident("currentcolor"))];
		var a = CssColors.absolute(c);
		if (a == null) return null;
		var none = Lambda.exists(a.c, Math.isNaN) || Math.isNaN(a.alpha);
		inline function n(x:Float):CssValue
			return Math.isNaN(x) ? tok(Ident("none")) : number(x, "");
		var alpha:Array<CssValue> = Math.isNaN(a.alpha) ? [space(), tok(Delim("/")), space(), tok(Ident("none"))] : a.alpha >= 1 ? [] : [space(), tok(Delim("/")), space(), number(a.alpha, "")];
		return switch a.space {
			case "rgb" | "hsl" | "hwb" if (!none):
				var s = CssColors.srgb(a);
				var parts:Array<CssValue> = [];
				for (k in 0...3) {
					if (k > 0) parts = parts.concat([tok(Comma), space()]);
					parts.push(number(Math.round(Math.max(0, Math.min(255, s[k])) + 1e-9), ""));
				}
				if (a.alpha < 1) parts = parts.concat([tok(Comma), space(), number(Math.max(0, a.alpha), "")]);
				[fn(a.alpha < 1 ? "rgba" : "rgb", parts)];
			case "rgb": [fn("color", [tok(Ident("srgb")), space(), n(a.c[0] / 255), space(), n(a.c[1] / 255), space(), n(a.c[2] / 255)].concat(alpha))];
			case "hsl" | "hwb" | "lab" | "lch" | "oklab" | "oklch": [fn(a.space, [n(a.c[0]), space(), n(a.c[1]), space(), n(a.c[2])].concat(alpha))];
			case s: [fn("color", [tok(Ident(s)), space(), n(a.c[0]), space(), n(a.c[1]), space(), n(a.c[2])].concat(alpha))];
		}
	}

	static function calc(n:CssCalcNode):Array<CssValue>
		return switch n {
			case Value(v, unit): [number(v, unit)];
			case Word(w): [tok(Ident(w))];
			case Fn(name, args):
				var out:Array<CssValue> = [];
				for (k in 0...args.length) {
					if (k > 0) out = out.concat([tok(Comma), space()]);
					out = out.concat(calc(args[k]));
				}
				[fn(name, out)];
			case Negate(x): [tok(Delim("-")), space()].concat(nested(x));
			case Invert(x): [number(1, ""), space(), tok(Delim("/")), space()].concat(nested(x));
			case Sum(items):
				var out:Array<CssValue> = [];
				for (k in 0...items.length) switch items[k] {
					case Negate(x) if (k > 0): out = out.concat([space(), tok(Delim("-")), space()]).concat(nested(x));
					case x:
						if (k > 0) out = out.concat([space(), tok(Delim("+")), space()]);
						out = out.concat(nested(x));
				}
				out;
			case Product(items):
				var out:Array<CssValue> = [];
				for (k in 0...items.length) switch items[k] {
					case Invert(x) if (k > 0): out = out.concat([space(), tok(Delim("/")), space()]).concat(nested(x));
					case x:
						if (k > 0) out = out.concat([space(), tok(Delim("*")), space()]);
						out = out.concat(nested(x));
				}
				out;
		}

	// (a sum or product inside another: in parentheses)
	static function nested(n:CssCalcNode):Array<CssValue>
		return switch n {
			case Sum(_) | Product(_): [Block(new CssToken(OpenParen, 0, 0), calc(n), new CssToken(CloseParen, 0, 0))];
			case _: calc(n);
		}

	static function number(v:Float, unit:String):CssValue {
		var text = CssNumber.format(v), integer = Math.ffloor(v) == v;
		return tok(unit == "" ? Number(v, integer, text) : unit == "%" ? Percentage(v, integer, text) : Dimension(v, integer, text, unit));
	}

	static inline function tok(k:CssTokenKind):CssValue
		return Token(new CssToken(k, 0, 0));

	static inline function space():CssValue
		return tok(Whitespace);

	static function fn(name:String, args:Array<CssValue>):CssValue
		return Function(name, args, new CssToken(Function(name), 0, 0), new CssToken(CloseParen, 0, 0));

	static function trim(values:Array<CssValue>):Array<CssValue> {
		var a = 0, z = values.length;
		while (a < z && values[a].match(Token(_.kind => Whitespace))) a++;
		while (z > a && values[z - 1].match(Token(_.kind => Whitespace))) z--;
		return values.slice(a, z);
	}
}
