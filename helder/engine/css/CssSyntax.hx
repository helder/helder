package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssDeclaration;
import helder.core.css.CssToken.CssTokenKind;
import helder.core.css.CssValue;

import helder.engine.css.CssComputed;
import helder.engine.css.CssTerm;
import helder.core.css.CssToken;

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
// tokens to substitute (written as getComputedStyle has them, read back:
// no tokenizer linked for it).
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
		var name = unescape(base);
		return ident(name) && !RESERVED.contains(Css.lower(name));
	}

	// (an ident's name, unescaped: -- or an optional - and a letter, then letters, digits and -)
	static function ident(s:String):Bool {
		var k = StringTools.startsWith(s, "--") ? 2 : StringTools.startsWith(s, "-") ? 1 : 0;
		if (k < 2 && (k >= s.length || !letter(StringTools.fastCodeAt(s, k)))) return false;
		for (i in k...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (!letter(c) && !(c >= "0".code && c <= "9".code) && c != "-".code) return false;
		}
		return true;
	}

	static inline function letter(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c == "_".code || c >= 0x80;

	// (escapes read: a hex one and the white space after it, or any other character)
	static function unescape(s:String):String {
		if (s.indexOf("\\") < 0) return s;
		var b = new StringBuf(), k = 0;
		while (k < s.length) {
			var c = StringTools.fastCodeAt(s, k++);
			if (c != "\\".code || k >= s.length) {
				b.addChar(c);
				continue;
			}
			var from = k;
			while (k < s.length && k - from < 6 && hex(StringTools.fastCodeAt(s, k))) k++;
			if (k == from) {
				b.addChar(StringTools.fastCodeAt(s, k++));
				continue;
			}
			var code = Std.parseInt("0x" + s.substring(from, k));
			b.addChar(code == 0 || code > 0x10FFFF || code >= 0xD800 && code <= 0xDFFF ? 0xFFFD : code);
			if (k < s.length && " \t\n".indexOf(s.charAt(k)) >= 0) k++;
		}
		return b.toString();
	}

	static inline function hex(c:Int):Bool
		return c >= "0".code && c <= "9".code || c >= "a".code && c <= "f".code || c >= "A".code && c <= "F".code;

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
		return tokens(CssValues.written("", CssComputed.terms("", CssCanonical.terms("", terms), ctx), ctx));
	}

	// ---- the computed value as tokens

	// (as getComputedStyle writes it, read back: idents, numbers, percentages, dimensions, strings, functions,
	// parentheses, commas and delimiters, all a computed value's text holds; no tokenizer linked for it)
	static function tokens(text:String):Array<CssValue> {
		var at = 0;
		inline function tok(k:CssTokenKind):CssValue
			return Token(new CssToken(k, 0, 0));
		function read(close:Int):Array<CssValue> {
			var out:Array<CssValue> = [];
			while (at < text.length) {
				var c = StringTools.fastCodeAt(text, at);
				if (c == close) {
					at++;
					break;
				}
				if (c == " ".code) {
					while (at < text.length && StringTools.fastCodeAt(text, at) == " ".code) at++;
					out.push(tok(Whitespace));
				} else if (c == ",".code) {
					at++;
					out.push(tok(Comma));
				} else if (c == "(".code) {
					at++;
					out.push(Block(new CssToken(OpenParen, 0, 0), read(")".code), new CssToken(CloseParen, 0, 0)));
				} else if (c == "\"".code) {
					var b = new StringBuf();
					at++;
					while (at < text.length && StringTools.fastCodeAt(text, at) != "\"".code) {
						if (StringTools.fastCodeAt(text, at) == "\\".code) at++;
						b.addChar(StringTools.fastCodeAt(text, at++));
					}
					at++;
					out.push(tok(Str(b.toString())));
				} else if (isDigit(c) || (c == ".".code || c == "-".code || c == "+".code) && at + 1 < text.length
					&& (isDigit(StringTools.fastCodeAt(text, at + 1)) || StringTools.fastCodeAt(text, at + 1) == ".".code)) {
					var from = at++;
					while (at < text.length && (isDigit(StringTools.fastCodeAt(text, at)) || ".eE".indexOf(text.charAt(at)) >= 0
						|| (text.charAt(at) == "-" || text.charAt(at) == "+") && "eE".indexOf(text.charAt(at - 1)) >= 0)) at++;
					var digits = text.substring(from, at), v = Std.parseFloat(digits), integer = digits.indexOf(".") < 0 && digits.indexOf("e") < 0;
					var unitFrom = at;
					while (at < text.length && (isLetter(StringTools.fastCodeAt(text, at)) || StringTools.fastCodeAt(text, at) == "%".code)) at++;
					var unit = text.substring(unitFrom, at);
					out.push(tok(unit == "" ? Number(v, integer, digits) : unit == "%" ? Percentage(v, integer, digits) : Dimension(v, integer, digits, unit)));
				} else if (isLetter(c) || c == "-".code || c == "\\".code) {
					var from = at;
					while (at < text.length && (isLetter(StringTools.fastCodeAt(text, at)) || isDigit(StringTools.fastCodeAt(text, at))
						|| StringTools.fastCodeAt(text, at) == "-".code)) at++;
					var name = text.substring(from, at);
					if (at < text.length && StringTools.fastCodeAt(text, at) == "(".code) {
						at++;
						name = camel(name);
						out.push(Function(name, read(")".code), new CssToken(Function(name), 0, 0), new CssToken(CloseParen, 0, 0)));
					} else out.push(tok(Ident(name)));
				} else {
					at++;
					out.push(tok(Delim(String.fromCharCode(c))));
				}
			}
			return out;
		}
		return read(-1);
	}

	// (the transform functions as their specs write them: computed terms' names are lowercase)
	static function camel(name:String):String
		return switch name {
			case "translatex": "translateX";
			case "translatey": "translateY";
			case "translatez": "translateZ";
			case "scalex": "scaleX";
			case "scaley": "scaleY";
			case "scalez": "scaleZ";
			case "rotatex": "rotateX";
			case "rotatey": "rotateY";
			case "rotatez": "rotateZ";
			case "skewx": "skewX";
			case "skewy": "skewY";
			case _: name;
		}

	static inline function isDigit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static inline function isLetter(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c == "_".code || c >= 0x80;

	static function trim(values:Array<CssValue>):Array<CssValue> {
		var a = 0, z = values.length;
		while (a < z && values[a].match(Token(_.kind => Whitespace))) a++;
		while (z > a && values[z - 1].match(Token(_.kind => Whitespace))) z--;
		return values.slice(a, z);
	}
}
