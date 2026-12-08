package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssValue;

import helder.engine.css.CssSelector;

// CSS Nesting 1 and @scope's selectors (Cascade 6): the selectors in a
// style rule relative to its parent's, & the parent's list; in an @scope
// rule to its :scope, & that. parse() reads them as written (what CSSOM
// prints); nested() and scoped() are the selectors they mean.
//
//   .card { &:hover, .icon {...} }   // .card:hover, .card .icon
class CssNesting {
	// (a parent's list this long is kept as one :is(), not a selector for each)
	static inline var MOST = 16;

	// A nested rule's selector list: one with no & or starting with a combinator is after "& ".
	public static function parse(values:Array<CssValue>, ?namespaces:CssNamespaces):Null<Array<CssSelector>> {
		var list = new SelectorParser(namespaces).list(values, true, false);
		return list == null ? null : [
			for (s in list)
				if (s.relative != Descendant || !has(s, p -> p.match(Nesting))) prefixed(Pseudo(Nesting), s)
				else CssSelector.of(s.compounds, s.combinators, null, s.pseudo)
		];
	}

	// An @scope rule's: relative only where it starts with a combinator.
	public static function parseScoped(values:Array<CssValue>, ?namespaces:CssNamespaces):Null<Array<CssSelector>> {
		var list = new SelectorParser(namespaces).list(values, true, false);
		return list == null ? null : [for (s in list) s.relative == Descendant ? CssSelector.of(s.compounds, s.combinators, null, s.pseudo) : s];
	}

	static function prefixed(by:CssSimple, s:CssSelector):CssSelector
		return CssSelector.of([[by]].concat(s.compounds), [s.relative ?? Descendant].concat(s.combinators), null, s.pseudo);

	// The list with & as the parent's.
	public static function nested(list:Array<CssSelector>, parent:Array<CssSelector>):Array<CssSelector> {
		// (& has no pseudo-element: a parent selector with one matches nothing here)
		var parents = [for (p in parent) if (p.pseudo == null) p];
		var most = CssSpecificity.ZERO;
		for (p in parents) if (p.specificity.toInt() > most.toInt()) most = p.specificity;
		var out = [];
		for (s in list) {
			if (parents.length > 0 && parents.length <= MOST && leads(s))
				for (p in parents) out.push(joined(p, s, most))
			else out.push(replaced(s, Pseudo(Is(parents))));
		}
		return out;
	}

	// (one &, in the first compound: that compound and the parent's last may be one)
	static function leads(s:CssSelector):Bool {
		var rest = CssSelector.of([[for (x in s.compounds[0]) if (!x.match(Pseudo(Nesting))) x]].concat(s.compounds.slice(1)), s.combinators, null, s.pseudo);
		return s.compounds[0].length == rest.compounds[0].length + 1 && !has(rest, p -> p.match(Nesting))
			&& !Lambda.exists(rest.compounds[0], x -> x.match(Type(_, _) | Universal(_)));
	}

	// (its specificity as :is()'s, the list's highest: each way of writing it the same)
	static function joined(p:CssSelector, s:CssSelector, most:CssSpecificity):CssSelector {
		var last = p.compounds.length - 1;
		var compound = p.compounds[last].concat([for (x in s.compounds[0]) if (!x.match(Pseudo(Nesting))) x]);
		var out = CssSelector.of(p.compounds.slice(0, last).concat([compound]).concat(s.compounds.slice(1)), p.combinators.concat(s.combinators), null, s.pseudo);
		return p.specificity.toInt() == most.toInt() ? out : out.weighing(CssSelector.of(s.compounds, s.combinators, null, s.pseudo).specificity.add(most));
	}

	// An @scope rule's selectors: & and what a relative one is after :where(:scope), one with neither & nor :scope
	// a descendant of it.
	public static function scoped(list:Array<CssSelector>):Array<CssSelector> {
		var root = Pseudo(Where([CssSelector.of([[Pseudo(Scope)]], [], null, null)]));
		return [for (s in list) replaced(s.relative != null || !has(s, p -> p.match(Nesting | Scope)) ? prefixed(root, s) : s, root)];
	}

	// A nested @scope's start: as it is, but relative to :scope where it starts with a combinator.
	public static function limits(list:Array<CssSelector>):Array<CssSelector> {
		var root = Pseudo(Where([CssSelector.of([[Pseudo(Scope)]], [], null, null)]));
		return [for (s in list) replaced(s.relative != null ? prefixed(root, s) : s, root)];
	}

	// Where :scope is the document (an adopted sheet's @scope with no start): what follows it, null where nothing does.
	public static function unrooted(s:CssSelector):Null<CssSelector> {
		switch s.compounds[0] {
			case [Pseudo(Scope)] | [Pseudo(Where([_.compounds => [[Pseudo(Scope)]]]))]:
			case _: return s;
		}
		if (s.combinators.length == 0 || s.combinators[0].match(NextSibling | SubsequentSibling)) return null;
		var rest = s.compounds.slice(1);
		if (s.combinators[0] == Child) rest[0] = rest[0].concat([Pseudo(Root)]);
		return CssSelector.of(rest, s.combinators.slice(1), null, s.pseudo).weighing(s.specificity);
	}

	// An @scope rule's prelude: (start)? (to (end))?, as written; null where it isn't one. read: how the rule it is in
	// reads a start (parse, parseScoped; null: a plain list).
	public static function scope(prelude:Array<CssValue>, ?namespaces:CssNamespaces,
			?read:(Array<CssValue>, Null<CssNamespaces>) -> Null<Array<CssSelector>>):Null<CssScopePrelude> {
		var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
		var start:Null<Array<CssSelector>> = null, end:Null<Array<CssSelector>> = null;
		if (items.length > 0) switch items[0] {
			case Block(_.kind => OpenParen, values, _):
				start = plain(read == null ? CssSelector.list(values, namespaces) : read(values, namespaces));
				if (start == null) return null;
				items.shift();
			case _:
		}
		switch items {
			case []:
			// (to (...), or to( a function's: no space before it)
			case [Token(_.kind => Ident(Css.lower(_) => "to")), Block(_.kind => OpenParen, values, _)]:
				end = plain(parseScoped(values, namespaces));
				if (end == null) return null;
			case _: return null;
		}
		return {start: start, end: end};
	}

	static function plain(list:Null<Array<CssSelector>>):Null<Array<CssSelector>>
		return list == null || Lambda.exists(list, s -> s.pseudo != null) ? null : list;

	// & where there is no parent: the root, as :scope there.
	public static function top(list:Array<CssSelector>):Array<CssSelector>
		return Lambda.exists(list, s -> has(s, p -> p.match(Nesting))) ? [for (s in list) replaced(s, Pseudo(Where([CssSelector.of([[Pseudo(Scope)]], [], null, null)])))] : list;

	public static function has(s:CssSelector, f:CssPseudoClass->Bool):Bool {
		for (c in s.compounds) for (x in c) switch x {
			case Pseudo(p):
				if (f(p)) return true;
				for (i in inner(p)) if (has(i, f)) return true;
			case _:
		}
		return switch s.pseudo {
			case Slotted(i, _): has(i, f);
			case _: false;
		}
	}

	static function inner(p:CssPseudoClass):Array<CssSelector>
		return switch p {
			case Is(l) | Where(l) | Not(l) | Has(l): l;
			case NthChild(_, l) | NthLastChild(_, l): l ?? [];
			case Host(i): i == null ? [] : [i];
			case HostContext(i): [i];
			case _: [];
		}

	static function replaced(s:CssSelector, by:CssSimple):CssSelector {
		if (!has(s, p -> p.match(Nesting))) return s;
		function each(l:Array<CssSelector>)
			return [for (i in l) replaced(i, by)];
		var compounds = [for (c in s.compounds) [for (x in c) switch x {
			case Pseudo(Nesting): by;
			case Pseudo(Is(l)): Pseudo(Is(each(l)));
			case Pseudo(Where(l)): Pseudo(Where(each(l)));
			case Pseudo(Not(l)): Pseudo(Not(each(l)));
			case Pseudo(Has(l)): Pseudo(Has(each(l)));
			case Pseudo(NthChild(n, l)) if (l != null): Pseudo(NthChild(n, each(l)));
			case Pseudo(NthLastChild(n, l)) if (l != null): Pseudo(NthLastChild(n, each(l)));
			case Pseudo(Host(i)) if (i != null): Pseudo(Host(replaced(i, by)));
			case Pseudo(HostContext(i)): Pseudo(HostContext(replaced(i, by)));
			case _: x;
		}]];
		var pseudo = switch s.pseudo {
			case Slotted(i, sub): Slotted(replaced(i, by), sub);
			case p: p;
		}
		return CssSelector.of(compounds, s.combinators, s.relative, pseudo);
	}
}

@:structInit class CssScopePrelude {
	public var start:Null<Array<CssSelector>>;
	public var end:Null<Array<CssSelector>>;
}
