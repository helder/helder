package helder.engine.css;

import helder.core.Color;
import helder.core.css.Css;
import helder.core.css.CssColors;
import helder.core.css.CssToken;
import helder.core.css.CssValue;

import helder.engine.css.CssComputed;
import helder.engine.css.CssTerm;

using Lambda;

// A property's value read against its grammar, written in CSSOM's
// canonical form, and computed as far as needs no layout.
@:hxmc.memo
class CssValues {
	public static final DEFAULT:CssComputeContext = {
		fontSize: 16,
		parentFontSize: 16,
		rootFontSize: 16,
		viewport: {width: 800, height: 600},
		color: "rgb(0, 0, 0)"
	};

	// A declaration's value for a property, null when it is not one of the
	// property's grammar (an unknown property's, too).
	public static function parse(property:String, text:String):Null<CssSpecified>
		return read(property, Css.values(text));

	// A declaration's component values for a property, as parse.
	// (read, for what reads values when the program runs that a cascade of
	// compiled sheets alone has no need of, @font-palette-values' colours:
	// installed with CssResolver.rereads, so that otherwise no grammar
	// matcher is linked)
	public static var reading:Null<(property:String, values:Array<CssValue>) -> Null<CssSpecified>> = null;

	public static function read(property:String, values:Array<CssValue>):Null<CssSpecified> {
		var custom = StringTools.startsWith(property, "--");
		var name = custom ? property : Css.lower(property);
		values = trim(values);
		if (custom) return name == "--" ? null : Unresolved(Css.serialize(values));
		if (CssGrammars.property(name) == null || values.length == 0) return null;
		if (values.length == 1) switch values[0] {
			case Token(t): switch t.kind {
					case Ident(w) if (CssKeyword.wide(Css.lower(w))): return Wide(Css.lower(w));
					case _:
				}
			case _:
		}
		// (attr() is substituted where it stands, but in content and string-set, whose attr() items read the element's
		// attribute)
		if (substitutes(values, name != "content" && name != "string-set")) {
			if (CssStyles.usesAttr(values)) CssResolver.attrs ??= attr;
			return arbitrary(values) ? Unresolved(Css.serialize(values)) : null;
		}
		// (flex: three numbers are grow, shrink and a basis, which a number but 0 can't be)
		if (name == "flex") {
			var items = [for (v in values) if (!isSpace(v)) v];
			if (items.length == 3 && items.foreach(v -> v.match(Token(_.kind => Number(_, _, _)))) && !items[2].match(Token(_.kind => Number(0, _, _)))) return null;
		}
		var terms = CssMatch.property(name, values);
		if (terms == null || !CssCanonical.valid(name, terms)) return null;
		// (a shorthand's value is one only if its longhands can be had from it)
		if (CssShorthands.isShorthand(name) && CssShorthands.expand(name, terms) == null) return null;
		return Terms(terms);
	}

	// The specified value as CSSOM serializes it (CssCanonical's forms).
	public static function serialize(property:String, v:CssSpecified):String
		return switch v {
			case Wide(k): k;
			case Unresolved(text): text;
			case Terms(terms) if (CssShorthands.isShorthand(Css.lower(property))):
				var name = Css.lower(property);
				var longhands = CssShorthands.expand(name, terms);
				longhands == null ? "" : CssShorthands.serialize(name, [for (l => t in longhands) l => serialize(l, Terms(t))], false);
			case Terms(terms) | Computed(terms): CssText.join(CssCanonical.terms(Css.lower(property), terms), CssText.term);
		}

	// The computed value, as getComputedStyle writes it where no layout is
	// needed; null where it can't say (an inherited value, a prose initial
	// value, a value to substitute).
	public static function compute(property:String, v:CssSpecified, ?ctx:CssComputeContext):Null<String> {
		var c = ctx ?? DEFAULT;
		var name = Css.lower(property);
		var p = CssGrammars.property(name);
		return switch v {
			// (initial is the initial value; unset that where the property doesn't inherit)
			case Wide("initial") | Wide("unset") if (p != null && p.initial != null && (v.match(Wide("initial")) || p.inherited == false)):
				var initial = #if macro parse(name, p.initial) #else CssInitial.specified(name) #end;
				initial == null || initial.match(Wide(_)) ? null : compute(name, initial, c);
			case Wide(_) | Unresolved(_): null;
			case Terms(terms) if (CssShorthands.isShorthand(name)):
				var longhands = CssShorthands.expand(name, terms);
				if (longhands == null) return null;
				var texts = new Map<String, String>();
				for (l => t in longhands) {
					var x = compute(l, Terms(t), c);
					if (x == null) return null;
					texts.set(l, x);
				}
				CssShorthands.serialize(name, texts, true);
			case Terms(terms):
				var computed = CssComputed.terms(name, CssCanonical.terms(name, terms), c);
				written(name, computed, c);
			case Computed(terms): written(name, terms, c);
		}
	}

	// Computed terms as getComputedStyle writes them, colours resolved in the context.
	public static function written(property:String, terms:Array<CssTerm>, ctx:CssComputeContext):String {
		// (Animations 2 §4.3: an auto duration 0s but where animation-timeline is set: CssStyle.text's)
		var auto = property == "animation-duration";
		return CssText.join(CssCanonical.terms(property, terms), t -> auto && t.match(Keyword("auto")) ? "0s" : text(t, ctx));
	}

	static function text(t:CssTerm, ctx:CssComputeContext):String
		return switch t {
			case Color(c): CssColors.computed(c, ctx.color, {fontSize: ctx.fontSize, rootFontSize: ctx.rootFontSize, viewport: ctx.viewport}, ctx.currentColor) ?? CssColors.specified(c);
			case Func(name, args): '$name(${CssText.join(args, a -> text(a, ctx))})';
			case Brackets("[", args): '[${CssText.join(args, a -> text(a, ctx))}]';
			case _: CssText.term(t);
		}

	static function trim(values:Array<CssValue>):Array<CssValue> {
		var a = 0, z = values.length;
		while (a < z && isSpace(values[a])) a++;
		while (z > a && isSpace(values[z - 1])) z--;
		return values.slice(a, z);
	}

	static function isSpace(v:CssValue):Bool
		return switch v {
			case Token(t): t.kind.match(Whitespace);
			case _: false;
		}

	// (var() names something, env() an ident; a fallback, all after the
	// first comma, with a {} block is that block alone: Values 5 §3)
	static function arbitrary(values:Array<CssValue>):Bool {
		for (v in values) switch v {
			case Function(name, inner, _, _):
				var n = Css.lower(name);
				if (n == "var" || n == "env") {
					var items = [for (x in inner) if (!isSpace(x)) x];
					var comma = -1;
					for (k in 0...items.length) if (comma < 0 && isComma(items[k])) comma = k;
					var first = comma < 0 ? items : items.slice(0, comma);
					if (first.length == 0) return false;
					if (n == "env" && !first[0].match(Token(_.kind => Ident(_)) | Function(_, _, _, _))) return false;
					if (comma >= 0) {
						var fallback = items.slice(comma + 1);
						if (fallback.length > 1 && Lambda.exists(fallback, isCurly)) return false;
					}
					if (first.length > 1 && Lambda.exists(first, isCurly)) return false;
					// (a var() of an empty {} block names nothing)
					if (first.length == 1 && first[0].match(Block(_, [], _))) return false;
				}
				if (!arbitrary(inner)) return false;
			case Block(_, inner, _):
				if (!arbitrary(inner)) return false;
			case _:
		}
		return true;
	}

	static function isComma(v:CssValue):Bool
		return switch v {
			case Token(t): t.kind.match(Comma);
			case _: false;
		}

	static function isCurly(v:CssValue):Bool
		return switch v {
			case Block(o, _, _): o.kind.match(OpenCurly);
			case _: false;
		}

	// (an attribute's text as attr()'s type() asks, its tokens, null where they don't match: installed where sheets
	// are parsed, so that a program of compiled sheets links no tokenizer)
	@:allow(helder.engine.css) @:allow(helder.core.css) static var typed:Null<(syntax:Array<CssValue>, text:String) -> Null<Array<CssValue>>> = null;

	// An element's attribute as attr() names it: {uri}name (a namespace prefix's, CssSheet's) or a name.
	public static function attribute(el:helder.engine.dom.Element, name:String):Null<String> {
		if (!StringTools.startsWith(name, "{")) return el.getAttribute(name);
		var close = name.indexOf("}");
		return el.getAttributeNS(name.substring(1, close), name.substr(close + 1));
	}

	// (attr(name type(<syntax>) | unit, fallback), Values 5 §7.7: the element's attribute as the type's tokens, a
	// number in the unit, else a string; missing or not of its type, the fallback, else nothing to substitute)
	static function attr(args:Array<CssValue>, el:Null<helder.engine.dom.Element>, substitute:Array<CssValue>->Null<Array<CssValue>>):Null<Array<CssValue>> {
		var comma = -1;
		for (k in 0...args.length) if (comma < 0 && isComma(args[k])) comma = k;
		var head = [for (x in substitute(comma < 0 ? args : args.slice(0, comma)) ?? return null) if (!isSpace(x)) x];
		// (an argument in braces: what they hold, Values 5 §2.1)
		switch head {
			case [Block(_.kind => OpenCurly, inner, _)]: head = [for (x in inner) if (!isSpace(x)) x];
			case _:
		}
		var fallback = comma < 0 ? null : args.slice(comma + 1);
		inline function fall():Null<Array<CssValue>>
			return fallback == null ? null : substitute(fallback);
		var name:Null<String> = null, k = 0, any = false;
		switch head {
			// (a namespace prefix: none is known here, ns| names no attribute; |name the null namespace's)
			case [Token(_.kind => Ident(_)), Token(_.kind => Delim("|")), Token(_.kind => Ident(_))]
				| [Token(_.kind => Ident(_)), Token(_.kind => Delim("|")), Token(_.kind => Ident(_)), _]:
				return fall();
			case [Token(_.kind => Delim("|")), Token(_.kind => Ident(a))] | [Token(_.kind => Delim("|")), Token(_.kind => Ident(a)), _]:
				name = a;
				k = 2;
			case _ if (head.length > 0):
				switch head[0] {
					case Token(_.kind => Ident(a)):
						name = a;
						k = 1;
						any = true;
					case _: return null;
				}
			case _: return null;
		}
		// (no namespace: as getAttribute reads it, an HTML element's name lowercased; |name the null namespace's)
		var value = el == null || name == null ? null : any ? attribute(el, name) : el.getAttributeNS(null, name);
		if (value == null) return fall();
		var kind = k < head.length ? head[k] : null;
		return switch kind {
			case null: [Token(new CssToken(Str(value), 0, 0))];
			case Function(f, syntax, _, _) if (Css.lower(f) == "type"):
				var v = typed == null ? null : typed(syntax, value);
				v ?? fall();
			case Token(_.kind => Ident(u)) if (Css.lower(u) == "raw-string"): [Token(new CssToken(Str(value), 0, 0))];
			case Token(_.kind => Ident(u)) | Token(_.kind => Delim(u = "%")):
				var t = StringTools.trim(value), n = Std.parseFloat(t);
				if (Math.isNaN(n) || !~/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.match(t)) fall()
				else [Token(new CssToken(u == "%" ? Percentage(n, false, Std.string(n)) : Dimension(n, false, Std.string(n), u), 0, 0))];
			case _: null;
		}
	}

	// (var() or env() anywhere, attr() too where asked: the value is checked once substituted)
	static function substitutes(values:Array<CssValue>, attr = false, inColor = false):Bool {
		for (v in values) switch v {
			case Function(name, inner, _, _):
				var n = Css.lower(name);
				// (light-dark() in another colour's function: that one read once it is one of its two, CssScheme)
				if (n == "light-dark" && inColor || substitutes(inner, attr, n == "color-mix" || CssColors.functional(n))) return true;
				if (n == "var" || n == "env" || attr && n == "attr") return true;
			case Block(_, inner, _):
				if (substitutes(inner, attr)) return true;
			case _:
		}
		return false;
	}

}
