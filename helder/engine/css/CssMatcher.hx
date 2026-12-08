package helder.engine.css;

import helder.core.css.Css;

import helder.engine.css.CssSelector;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentFragment;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLOptionElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;
import helder.engine.dom.Text;

using StringTools;

// Selectors matched on helder.engine.dom's elements, right to left. In an HTML
// document an HTML element's type selectors and attribute names match
// ASCII case-insensitively, as do the values of HTML's case-insensitive
// attributes (lang, type, dir...: the HTML Standard's list); in quirks
// mode classes and IDs too. A selector's pseudo-element is the caller's
// (the cascade's): matching here is its originating element's.
class CssMatcher {
	static inline var HTML = "http://www.w3.org/1999/xhtml";
	static inline var XML = "http://www.w3.org/XML/1998/namespace";

	// Opt-in validity hook for form-associated custom elements (0 = not candidate, 1 = valid, -1 = invalid)
	public static var customValidity:Null<Element->Int> = null;

	// scope: what :scope is (null: the root element)
	// cache: :has()'s results kept while the tree does not change (a style pass's)
	// host: when matching a shadow tree's stylesheet, that shadow root's host (featureless)
	public static function matches(s:CssSelector, el:Element, ?scope:Element, ?cache:CssHasCache, ?host:Element):Bool {
		var cs = s.compounds;
		var last = cs.length - 1;
		if (last == 0 && host == null) return compound(cs[0], el, scope, cache, null);
		return complex(s, last, el, null, scope, cache, host) == MATCHES;
	}

	public static function matchesAny(list:Array<CssSelector>, el:Element, ?scope:Element, ?cache:CssHasCache, ?host:Element):Bool {
		for (s in list)
			if (matches(s, el, scope, cache, host)) return true;
		return false;
	}

	// Match a single pseudo-class against an element (used for ::part() trailing pseudo-classes)
	public static function matchesPseudo(p:CssPseudoClass, el:Element, ?scope:Element, ?cache:CssHasCache, ?host:Element):Bool
		return pseudo(p, el, scope, cache, host);

	// the elements under root (itself not) any of list matches, in document order
	public static function query(list:Array<CssSelector>, root:Node, ?scope:Element, ?cache:CssHasCache):Array<Element> {
		var out = [];
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && matchesAny(list, cast n, scope, cache)) out.push(cast n);
			n = next(n, root);
		}
		return out;
	}

	// (the node after n in tree order, within root)
	static function next(n:Node, root:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != root) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
			if (n == null) return null;
		}
		return null;
	}

	// (parent element within the shadow scope: direct shadow-root children reach host; host stops at null)
	static inline function scopeParent(el:Element, host:Null<Element>):Null<Element> {
		if (host == null) return el.parentElement;
		if (el == host) return null;
		var p = el.parentElement;
		if (p != null) return p;
		var pn = el.parentNode;
		if (pn != null && Slots.hostOf(pn) == host) return host;
		return null;
	}

	// (how far a failure holds, as WebKit's: for this element, for its other siblings too, for its ancestors and
	// theirs too: what a combinator to the right need not try)
	static inline var MATCHES = 0;
	static inline var FAILS = 1;
	static inline var FAILS_SIBLINGS = 2;
	static inline var FAILS_ALL = 3;

	// (compound k matched on el, then the combinators left of it; anchor:
	// a relative selector's, :has()'s element, which its lead combinator
	// relates the leftmost compound to)
	static function complex(s:CssSelector, k:Int, el:Element, anchor:Null<Element>, scope:Null<Element>, cache:Null<CssHasCache>,
			host:Null<Element>):Int {
		var cs = s.compounds;
		var combs = s.combinators;
		var needs = s.needs;
		// (a failure past a parent holds for every sibling between)
		var fails = FAILS;
		while (true) {
			if (host != null && el == host) {
				if (!hostCompound(cs[k], el, scope, cache, host)) return fails;
				if (k > 0) return FAILS_ALL;
			} else if (needs[k] & ~CssReads.mask(el) != 0 || !compound(cs[k], el, scope, cache, host)) return fails;
			if (k == 0) return anchor == null || related(s.relative ?? Descendant, anchor, el, host) ? MATCHES : fails;
			k--;
			switch combs[k] {
				case Child:
					var p = scopeParent(el, host);
					if (p == null) return FAILS_ALL;
					fails = FAILS_SIBLINGS;
					el = p;
				case Descendant:
					var p = scopeParent(el, host);
					while (p != null) {
						if (p == host || needs[k] & ~CssReads.mask(p) == 0) {
							var r = complex(s, k, p, anchor, scope, cache, host);
							if (r == MATCHES || r == FAILS_ALL) return r;
						}
						p = scopeParent(p, host);
					}
					return FAILS_ALL;
				case NextSibling:
					var p = el.previousElementSibling;
					if (p == null) return FAILS_SIBLINGS;
					el = p;
				case SubsequentSibling:
					var p = el.previousElementSibling, left = CssHasCache.NEAR;
					while (p != null) {
						if (left-- == 0 && cache != null && anchor == null && scope == null && host == null) {
							var r = cache.after(s, k, el);
							if (r >= 0) return r;
						}
						if (needs[k] & ~CssReads.mask(p) == 0) {
							var r = complex(s, k, p, anchor, scope, cache, host);
							if (r != FAILS) return r;
						}
						p = p.previousElementSibling;
					}
					return FAILS_SIBLINGS;
			}
		}
	}

	// Featureless shadow host matching (CSS Scoping 1 §3.1.1): only :host, :host(), :host-context(), :is()/:where()/:not() containing them, and :has() beside them match
	static function hostCompound(c:CssCompound, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Element):Bool
		return featureless(c, el, scope, cache, host) == true;

	// (null: what never matches a featureless element, so nor does its :not(); a compound with such a simple selector,
	// or with none but :has())
	static function featureless(c:CssCompound, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Element):Null<Bool> {
		var out = true, asks = false;
		for (s in c) {
			var yes = switch s {
				case Pseudo(Has(l)): has(l, el, scope, cache, host);
				case _:
					asks = true;
					hostSimple(s, el, scope, cache, host);
			}
			if (yes == null) return null;
			if (!yes) out = false;
		}
		return asks ? out : null;
	}

	static function hostSimple(s:CssSimple, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Element):Null<Bool> {
		function any(l:Array<CssSelector>):Null<Bool> {
			var out:Null<Bool> = null;
			for (x in l) {
				var yes = x.compounds.length > 1 ? null : featureless(x.compounds[0], el, scope, cache, host);
				if (yes == true) return true;
				if (yes != null) out = false;
			}
			return out;
		}
		return switch s {
			case Pseudo(Scope): el == scope;
			case Pseudo(Host(sel)):
				sel == null || compound(sel.compounds[0], el, scope, cache, null);
			case Pseudo(HostContext(sel)):
				hostContext(sel, el, scope, cache);
			case Pseudo(Is(l) | Where(l)): any(l);
			case Pseudo(Not(l)):
				var yes = any(l);
				yes == null ? null : !yes;
			default: null;
		}
	}

	static function hostContext(sel:CssSelector, host:Element, scope:Null<Element>, cache:Null<CssHasCache>):Bool {
		var n:Null<Node> = host;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && compound(sel.compounds[0], cast n, scope, cache, null)) return true;
			n = @:privateAccess n.shadowIncludingParent();
		}
		return false;
	}

	// (b is to a as the combinator says: a child, descendant, next or later sibling)
	static function related(c:CssCombinator, a:Element, b:Element, host:Null<Element>):Bool
		return switch c {
			case Child: scopeParent(b, host) == a;
			case Descendant:
				var p = scopeParent(b, host);
				while (p != null && p != a)
					p = scopeParent(p, host);
				p == a;
			case NextSibling: b.previousElementSibling == a;
			case SubsequentSibling:
				var p = b.previousElementSibling;
				while (p != null && p != a)
					p = p.previousElementSibling;
				p == a;
		}

	static function compound(c:CssCompound, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Null<Element>):Bool {
		var i = 0, n = c.length;
		while (i < n) {
			if (!simple(c[i], el, scope, cache, host)) return false;
			i++;
		}
		return true;
	}

	static inline function htmlDocument(el:Element):Bool {
		var d = el.ownerDocument;
		return d != null && @:privateAccess d.isHTML;
	}

	// (an HTML element in an HTML document: names ASCII case-insensitive)
	static inline function htmlNames(el:Element):Bool
		return @:privateAccess (el.ns == Element.HTML) && htmlDocument(el);

	static inline function quirks(el:Element):Bool {
		var d = el.ownerDocument;
		return d != null && d.mode == Quirks;
	}

	static inline function namespaced(ns:CssNamespace, uri:Null<String>):Bool
		return switch ns {
			case AnyNamespace: true;
			case NoNamespace: uri == null;
			case Uri(u): uri == u;
		}

	static function simple(s:CssSimple, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Null<Element>):Bool
		return switch s {
			case Type(name, ns):
				(ns == AnyNamespace || namespaced(ns, el.namespaceURI))
					&& (el.localName == name || (name.length == el.localName.length && htmlNames(el) && lowers(name, el.localName)));
			case Universal(ns):
				ns == AnyNamespace || namespaced(ns, el.namespaceURI);
			case Id(name):
				var id = CssReads.id(el);
				id != null && (id == name || (quirks(el) && CssReads.eqAsciiCI(id, name)));
			case Class(name):
				var cls = CssReads.className(el);
				if (cls == null || cls.length == 0) false;
				else if (!quirks(el)) CssReads.hasClass(el, cls, name);
				else CssReads.hasClassCI(el, cls, name);
			case Attribute(name, ns, op, value, sensitivity):
				attribute(el, name, ns, op, value, sensitivity);
			case Pseudo(p):
				pseudo(p, el, scope, cache, host);
		}

	// (name, its ASCII letters lowercased, is lower: of one length)
	static function lowers(name:String, lower:String):Bool {
		for (i in 0...name.length) {
			var c = name.fastCodeAt(i);
			if ((c <= 90 && c >= 65 ? c + 32 : c) != lower.fastCodeAt(i)) return false;
		}
		return true;
	}

	static function attribute(el:Element, name:String, ns:CssNamespace, op:CssAttributeOp, value:String, sensitivity:CssSensitivity):Bool {
		if (!el.hasAttributes()) return false;
		var lower = htmlNames(el);
		var local = lower ? Css.lower(name) : name;
		// (no namespace, a selector's without a prefix: by name, the element's attributes not made into nodes)
		if (ns == NoNamespace) {
			if (op == Exists) return el.hasAttributeNS(null, local);
			var v = el.getAttributeNS(null, local);
			if (v == null) return false;
			var insensitive = switch sensitivity {
				case Insensitive: true;
				case Sensitive: false;
				case AsDocument: lower && INSENSITIVE.exists(local);
			}
			return compare(op, v, value, insensitive);
		}
		var insensitive = switch sensitivity {
			case Insensitive: true;
			case Sensitive: false;
			case AsDocument: lower && INSENSITIVE.exists(local);
		}
		for (a in el.attributes) {
			if (a.localName != local || !namespaced(ns, a.namespaceURI)) continue;
			if (op == Exists || compare(op, a.value, value, insensitive)) return true;
		}
		return false;
	}

	static function compare(op:CssAttributeOp, actual:String, value:String, insensitive:Bool):Bool {
		if (!insensitive) {
			return switch op {
				case Exists: true;
				case Equals: actual == value;
				case Includes: value.length > 0 && !hasSpace(value) && includes(actual, value, false);
				case DashMatch: actual == value || (actual.length > value.length && actual.fastCodeAt(value.length) == "-".code && actual.startsWith(value));
				case Prefix: value.length > 0 && actual.startsWith(value);
				case Suffix: value.length > 0 && actual.endsWith(value);
				case Substring: value.length > 0 && actual.indexOf(value) >= 0;
			}
		}
		return switch op {
			case Exists: true;
			case Equals: CssReads.eqAsciiCI(actual, value);
			case Includes: value.length > 0 && !hasSpace(value) && includes(actual, value, true);
			case DashMatch:
				var vn = value.length, an = actual.length;
				if (an == vn) CssReads.eqAsciiCI(actual, value);
				else an > vn && actual.fastCodeAt(vn) == "-".code && startsWithAsciiCI(actual, value);
			case Prefix: value.length > 0 && startsWithAsciiCI(actual, value);
			case Suffix: value.length > 0 && endsWithAsciiCI(actual, value);
			case Substring: value.length > 0 && Css.lower(actual).indexOf(Css.lower(value)) >= 0;
		}
	}

	static function startsWithAsciiCI(s:String, prefix:String):Bool {
		var m = prefix.length;
		if (s.length < m) return false;
		var i = 0;
		while (i < m) {
			var a = s.fastCodeAt(i), b = prefix.fastCodeAt(i);
			if (a != b) {
				if (a <= 90 && a >= 65) a += 32;
				if (b <= 90 && b >= 65) b += 32;
				if (a != b) return false;
			}
			i++;
		}
		return true;
	}

	static function endsWithAsciiCI(s:String, suffix:String):Bool {
		var m = suffix.length, off = s.length - m;
		if (off < 0) return false;
		var i = 0;
		while (i < m) {
			var a = s.fastCodeAt(off + i), b = suffix.fastCodeAt(i);
			if (a != b) {
				if (a <= 90 && a >= 65) a += 32;
				if (b <= 90 && b >= 65) b += 32;
				if (a != b) return false;
			}
			i++;
		}
		return true;
	}

	static inline function space(c:Int):Bool
		return c <= 32 && (c == 32 || c == 9 || c == 10 || c == 12 || c == 13);

	static function hasSpace(s:String):Bool {
		var i = 0, n = s.length;
		while (i < n) {
			if (space(s.fastCodeAt(i))) return true;
			i++;
		}
		return false;
	}

	// (whether a whitespace-separated list holds the token; insensitive: ASCII case-insensitively)
	static function includes(list:String, token:String, insensitive:Bool):Bool {
		var n = list.length, m = token.length;
		if (m == 0 || m > n) return false;
		if (!insensitive) {
			if (n == m) return list == token;
			var k = 0;
			while (k < n) {
				while (k < n && space(list.fastCodeAt(k)))
					k++;
				var from = k;
				while (k < n && !space(list.fastCodeAt(k)))
					k++;
				if (k - from == m) {
					var i = 0;
					while (i < m && list.fastCodeAt(from + i) == token.fastCodeAt(i))
						i++;
					if (i == m) return true;
				}
			}
			return false;
		}
		if (n == m) return CssReads.eqAsciiCI(list, token);
		var k = 0;
		while (k < n) {
			while (k < n && space(list.fastCodeAt(k)))
				k++;
			var from = k;
			while (k < n && !space(list.fastCodeAt(k)))
				k++;
			if (k - from == m) {
				var eq = true;
				for (i in 0...m) {
					var a = list.fastCodeAt(from + i);
					var b = token.fastCodeAt(i);
					if (a != b) {
						if (a <= 90 && a >= 65) a += 32;
						if (b <= 90 && b >= 65) b += 32;
						if (a != b) { eq = false; break; }
					}
				}
				if (eq) return true;
			}
		}
		return false;
	}

	static function pseudo(p:CssPseudoClass, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Null<Element>):Bool
		return switch p {
			case Is(l) | Where(l): matchesAny(l, el, scope, cache, host);
			case Not(l): !matchesAny(l, el, scope, cache, host);
			case Has(l): has(l, el, scope, cache, host);
			case NthChild(anb, null): anb.matches(position(el, false, false, cache));
			case NthLastChild(anb, null): anb.matches(position(el, true, false, cache));
			case NthChild(anb, of): matchesAny(of, el, scope, cache, host) && anb.matches(counted(el, false, e -> matchesAny(of, e, scope, cache, host)));
			case NthLastChild(anb, of): matchesAny(of, el, scope, cache, host) && anb.matches(counted(el, true, e -> matchesAny(of, e, scope, cache, host)));
			case NthOfType(anb): anb.matches(position(el, false, true, cache));
			case NthLastOfType(anb): anb.matches(position(el, true, true, cache));
			case FirstChild: el.previousElementSibling == null;
			case LastChild: el.nextElementSibling == null;
			case OnlyChild: el.previousElementSibling == null && el.nextElementSibling == null;
			case FirstOfType: !another(el, false);
			case LastOfType: !another(el, true);
			case OnlyOfType: !another(el, false) && !another(el, true);
			case Root: el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE;
			case Empty: empty(el);
			case Scope: scope != null ? el == scope : el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE;
			case Link | AnyLink: link(el);
			case Nesting: pseudo(Scope, el, scope, cache, host);
			case Heading(levels):
				var level = heading(el);
				level > 0 && (levels == null || levels.contains(level));
			case Lang(ranges): lang(el, ranges);
			case Dir(rtl): direction(el) == rtl;
			case Enabled: formControl(el) && !disabled(el);
			case Disabled: formControl(el) && disabled(el);
			case Checked: checked(el);
			case Indeterminate: (el.state & ElementState.INDETERMINATE) != 0 || (html(el, "progress") && el.getAttributeNS(null, "value") == null);
			case Default: html(el, "option") ? el.getAttributeNS(null, "selected") != null : checkable(el) && el.getAttributeNS(null, "checked") != null;
			case Required: requirable(el) && el.getAttributeNS(null, "required") != null;
			case Optional: requirable(el) && el.getAttributeNS(null, "required") == null;
			case ReadWrite: readWrite(el);
			case ReadOnly: !readWrite(el);
			case PlaceholderShown: placeholderShown(el);
			case Defined: el.namespaceURI != HTML || el.localName.indexOf("-") < 0 || el.state & ElementState.DEFINED != 0;
			case CustomState(name): Element.stated != null && Element.stated(el, name);
			case Valid:
				var cv = customValidity != null ? customValidity(el) : 0;
				cv != 0 ? cv > 0 : (requirable(el) && !invalid(el));
			case Invalid:
				var cv = customValidity != null ? customValidity(el) : 0;
				cv != 0 ? cv < 0 : (requirable(el) && invalid(el));
			case State(bits, _): (el.state & bits) != 0;
			case Open: (html(el, "details") || html(el, "dialog")) && el.hasAttributeNS(null, "open");
			case Never(_) | Unparsed(_) | Host(_) | HostContext(_): false;
		}

	// (:has(): an element its relative selectors reach from el matches)
	static function has(list:Array<CssSelector>, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Null<Element>):Bool {
		if (cache != null) {
			var known = cache.get(el, list);
			if (known != null) return known;
			var r = hasOf(list, el, scope, cache, host);
			cache.set(el, list, r);
			return r;
		}
		return hasOf(list, el, scope, cache, host);
	}

	static function hasOf(list:Array<CssSelector>, el:Element, scope:Null<Element>, cache:Null<CssHasCache>, host:Null<Element>):Bool {
		for (s in list) {
			var last = s.compounds.length - 1;
			// (descendants for > and space, later siblings and theirs for + and ~)
			var sibling = s.relative == NextSibling || s.relative == SubsequentSibling;
			// (a host's: its shadow tree, and no siblings)
			if (sibling && el == host) continue;
			var root:Null<Node> = sibling ? el.parentNode : el == host ? Slots.shadowOf(el) : el;
			if (root == null) continue;
			var n = sibling ? el.nextSibling : root.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE && complex(s, last, cast n, el, scope, cache, host) == MATCHES) return true;
				n = next(n, root);
			}
		}
		return false;
	}

	// (el's index from 1 among its element siblings, those of its type if typed, from the end if last)
	static function position(el:Element, last:Bool, typed:Bool, cache:Null<CssHasCache>):Int {
		var k = 1, left = CssHasCache.NEAR, e = last ? el.nextElementSibling : el.previousElementSibling;
		while (e != null) {
			if (left-- == 0 && cache != null) {
				var known = cache.position(el, last, typed);
				if (known > 0) return known;
			}
			if (!typed || sameType(e, el)) k++;
			e = last ? e.nextElementSibling : e.previousElementSibling;
		}
		return k;
	}

	static function counted(el:Element, last:Bool, counts:Element->Bool):Int {
		var k = 1, e = last ? el.nextElementSibling : el.previousElementSibling;
		while (e != null) {
			if (counts(e)) k++;
			e = last ? e.nextElementSibling : e.previousElementSibling;
		}
		return k;
	}

	// (whether a sibling before it, after it if last, is of its type)
	@:allow(helder.engine.css) static function another(el:Element, last:Bool):Bool {
		var e = last ? el.nextElementSibling : el.previousElementSibling;
		while (e != null) {
			if (sameType(e, el)) return true;
			e = last ? e.nextElementSibling : e.previousElementSibling;
		}
		return false;
	}

	@:allow(helder.engine.css) static function sameType(a:Element, b:Element):Bool
		return a.localName == b.localName && a.namespaceURI == b.namespaceURI;

	// (no element children and no text: comments and processing instructions do not count)
	static function empty(el:Element):Bool {
		var n = el.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) return false;
			if ((n.nodeType == Node.TEXT_NODE || n.nodeType == Node.CDATA_SECTION_NODE) && n.nodeValue != "") return false;
			n = n.nextSibling;
		}
		return true;
	}

	static inline function html(el:Element, name:String):Bool
		return el.namespaceURI == HTML && el.localName == name;

	static function link(el:Element):Bool
		return (html(el, "a") || html(el, "area")) && el.getAttributeNS(null, "href") != null;

	// (the element's language: the nearest xml:lang, or an HTML element's lang along the flat tree)
	static function lang(el:Element, ranges:Array<String>):Bool {
		var e:Null<Element> = el, value:Null<String> = null;
		while (e != null && value == null) {
			value = e.getAttributeNS(XML, "lang");
			if (value == null && e.namespaceURI == HTML) value = e.getAttributeNS(null, "lang");
			e = Node.shadows == null ? e.parentElement : Slots.flatParentElement(e);
		}
		if (value == null) return false;
		var tag = Css.lower(value).split("-");
		// (no language tag: a subtag is 8 characters at most)
		if (Lambda.exists(tag, t -> t.length > 8)) return false;
		for (r in ranges)
			if (filter(Css.lower(r).split("-"), tag)) return true;
		return false;
	}

	// (RFC 4647's extended filtering, as Selectors 4's :lang() does)
	static function filter(range:Array<String>, tag:Array<String>):Bool {
		if (range[0] == "") return tag.length == 1 && tag[0] == "";
		if (range[0] != "*" && range[0] != tag[0]) return false;
		if (range[0] == "*" && tag[0] == "") return false;
		var i = 1, j = 1;
		while (i < range.length) {
			if (range[i] == "*") {
				i++;
				continue;
			}
			if (j >= tag.length) return false;
			if (range[i] == tag[j]) {
				i++;
				j++;
				continue;
			}
			if (tag[j].length == 1) return false;
			j++;
		}
		return true;
	}

	// Classify first strong Unicode Bidi character: 1 = L (LTR), -1 = R/AL (RTL), 0 = none.
	// (an HTML h1 to h6's level, its headingoffset and its ancestors' added up to a headingreset, at most 9; 0: no heading)
	static function heading(el:Element):Int {
		var n = el.localName;
		if (el.namespaceURI != HTML || n.length != 2 || n.charCodeAt(0) != "h".code) return 0;
		var level = n.charCodeAt(1) - "0".code;
		if (level < 1 || level > 6) return 0;
		var e:Null<Node> = el;
		while (e != null && e.nodeType == Node.ELEMENT_NODE) {
			var offset = Std.parseInt((cast e : Element).getAttribute("headingoffset") ?? "");
			if (offset != null && offset > 0) level += offset > 8 ? 8 : offset;
			if ((cast e : Element).hasAttribute("headingreset")) break;
			e = @:privateAccess e.shadowIncludingParent();
		}
		return level > 9 ? 9 : level;
	}

	static function strongDir(s:String):Int {
		var i = 0;
		var n = s.length;
		while (i < n) {
			var c = s.fastCodeAt(i);
			i++;
			if (c >= 0xD800 && c <= 0xDBFF && i < n) {
				var lo = s.fastCodeAt(i);
				if (lo >= 0xDC00 && lo <= 0xDFFF) {
					c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
					i++;
				}
			}
			// Fast ASCII path
			if (c < 0x80) {
				if ((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)) return 1;
				continue;
			}
			// Strong RTL (Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, Presentation Forms, RLM, SMP RTL)
			if ((c >= 0x0590 && c <= 0x05FF)
				|| (c >= 0x0600 && c <= 0x06FF && !(c >= 0x0610 && c <= 0x061A) && !(c >= 0x064B && c <= 0x065F)
					&& !(c >= 0x0660 && c <= 0x0669) && c != 0x0670 && !(c >= 0x06D6 && c <= 0x06ED) && !(c >= 0x06F0 && c <= 0x06F9))
				|| (c >= 0x0700 && c <= 0x08FF)
				|| c == 0x200F
				|| (c >= 0xFB1D && c <= 0xFDFF && c != 0xFD3E && c != 0xFD3F)
				|| (c >= 0xFE70 && c <= 0xFEFC)
				|| (c >= 0x10800 && c <= 0x10FFF)
				|| (c >= 0x1E800 && c <= 0x1EFFF)) {
				return -1;
			}
			// Strong LTR (Latin Extended, Greek, Cyrillic, Armenian, Indic..CJK, Hangul, LRM, Fullwidth letters)
			if ((c >= 0x00C0 && c <= 0x02B8 && c != 0x00D7 && c != 0x00F7)
				|| (c >= 0x0370 && c <= 0x058F)
				|| (c >= 0x0900 && c <= 0x1FFF)
				|| c == 0x200E
				|| (c >= 0x2C00 && c <= 0x2FEF)
				|| (c >= 0x3041 && c <= 0x9FFF)
				|| (c >= 0xA000 && c <= 0xD7AF)
				|| (c >= 0xF900 && c <= 0xFAFF)
				|| (c >= 0xFF21 && c <= 0xFF3A)
				|| (c >= 0xFF41 && c <= 0xFF5A)
				|| (c >= 0xFF66 && c <= 0xFFDC)) {
				return 1;
			}
		}
		return 0;
	}

	static function shadowIncludingParentElement(e:Element):Null<Element> {
		var p = e.parentNode;
		if (p == null) return null;
		if (p.nodeType == Node.ELEMENT_NODE) return cast p;
		return Slots.hostOf(p);
	}

	static function hasValidDirAttr(e:Element):Bool {
		if (e.namespaceURI != HTML) return false;
		var d = e.getAttributeNS(null, "dir");
		if (d == null) return false;
		var v = Css.lower(d);
		return v == "ltr" || v == "rtl" || v == "auto";
	}

	static function scanAutoChildren(parent:Node, depth:Int):Int {
		if (depth > 64) return 0;
		var c = parent.firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE) {
				var d = strongDir((cast c : Text).data);
				if (d != 0) return d;
			} else if (c.nodeType == Node.ELEMENT_NODE) {
				var ce:Element = cast c;
				if (ce.namespaceURI == HTML) {
					var tag = ce.localName;
					if (tag == "bdi" || tag == "script" || tag == "style" || tag == "textarea" || hasValidDirAttr(ce)) {
						c = c.nextSibling;
						continue;
					}
					if (tag == "slot" && Node.shadows != null) {
						var sr = Slots.rootShadow(ce);
						var host = sr != null ? Slots.hostOf(sr) : null;
						if (host != null) {
							return direction(host) ? -1 : 1;
						}
					}
				}
				var sub = scanAutoChildren(ce, depth + 1);
				if (sub != 0) return sub;
			}
			c = c.nextSibling;
		}
		return 0;
	}

	static function autoDirection(el:Element):Int {
		if (el.namespaceURI == HTML) {
			if (el.localName == "input") {
				var t = helder.engine.dom.Forms.type(el);
				return switch t {
					case "hidden" | "text" | "search" | "tel" | "url" | "email" | "password" | "submit" | "reset" | "button":
						var val = Std.isOfType(el, HTMLInputElement) ? (cast el : HTMLInputElement).value : (el.getAttributeNS(null, "value") ?? "");
						strongDir(val);
					case _: 0;
				}
			}
			if (el.localName == "textarea") {
				var val = Std.isOfType(el, HTMLTextAreaElement) ? (cast el : HTMLTextAreaElement).value : el.textContent;
				return strongDir(val);
			}
			if (el.localName == "slot" && Node.shadows != null) {
				var assigned = Slots.flatSlotNodes(el);
				if (assigned != null && assigned.length > 0) {
					for (n in assigned) {
						if (n.nodeType == Node.TEXT_NODE) {
							var d = strongDir((cast n : Text).data);
							if (d != 0) return d;
						} else if (n.nodeType == Node.ELEMENT_NODE) {
							var ne:Element = cast n;
							if (ne.namespaceURI == HTML) {
								var tag = ne.localName;
								if (tag == "bdi" || tag == "script" || tag == "style" || tag == "textarea" || hasValidDirAttr(ne)) continue;
							}
							var sub = scanAutoChildren(ne, 1);
							if (sub != 0) return sub;
						}
					}
					return 0;
				}
			}
		}
		return scanAutoChildren(el, 0);
	}

	// HTML §3.2.6.4 directionality (true = rtl, false = ltr), walking shadow-including ancestors (not through <slot>).
	static function direction(el:Element):Bool {
		var e:Null<Element> = el;
		while (e != null) {
			if (e.namespaceURI == HTML) {
				var d = e.getAttributeNS(null, "dir");
				if (d != null) {
					var v = Css.lower(d);
					if (v == "rtl") return true;
					if (v == "ltr") return false;
					if (v == "auto") {
						var r = autoDirection(e);
						if (r < 0) return true;
						if (r > 0) return false;
						if (e.localName == "slot") {
							e = shadowIncludingParentElement(e);
							continue;
						}
						return false;
					}
				}
				if (e.localName == "bdi") {
					return autoDirection(e) < 0;
				}
			}
			e = shadowIncludingParentElement(e);
		}
		return false;
	}

	static function formControl(el:Element):Bool
		return el.namespaceURI == HTML && (FORM.contains(el.localName) || el.state & ElementState.ASSOCIATED != 0);

	// (HTML's actually disabled: its disabled attribute, an option's
	// optgroup's, its select's, a disabled fieldset's descendants but its first legend's)
	static function disabled(el:Element):Bool {
		if (el.getAttributeNS(null, "disabled") != null) return true;
		if (html(el, "option") || html(el, "optgroup")) {
			// (none where it is nested as no option may be)
			var p = el.parentElement, group = html(el, "optgroup"), off = false;
			while (p != null && !html(p, "select")) {
				if (html(p, "option") || html(p, "datalist") || html(p, "hr") || html(p, "optgroup") && group) return false;
				if (html(p, "optgroup")) {
					group = true;
					off = p.getAttributeNS(null, "disabled") != null;
				}
				p = p.parentElement;
			}
			return off || p != null && disabled(p);
		}
		var child = el, p = el.parentElement;
		while (p != null) {
			if (html(p, "fieldset") && p.getAttributeNS(null, "disabled") != null) {
				var legend = p.firstElementChild;
				while (legend != null && !html(legend, "legend"))
					legend = legend.nextElementSibling;
				if (legend != child) return true;
			}
			child = p;
			p = p.parentElement;
		}
		return false;
	}

	static function checkable(el:Element):Bool {
		if (!html(el, "input")) return false;
		var t = el.getAttributeNS(null, "type");
		return t != null && (Css.lower(t) == "checkbox" || Css.lower(t) == "radio");
	}

	// (an option's: its selectedness, as its select's algorithm keeps it)
	// (a checkbox's or radio's checkedness: its state once dirty, else its checked attribute)
	static function checked(el:Element):Bool {
		if (checkable(el)) return (el.state & ElementState.CHECKED_DIRTY) != 0 ? (el.state & ElementState.CHECKED) != 0 : el.getAttributeNS(null, "checked") != null;
		if (Std.isOfType(el, HTMLOptionElement)) return (cast el : HTMLOptionElement).selected;
		return false;
	}

	// (basic constraint validation: required, not disabled, and no value: an
	// input's value attribute, a textarea's text, a select's selected
	// option's value; a checkbox unchecked; types' and patterns' checks are not made)
	static function invalid(el:Element):Bool {
		if (el.getAttributeNS(null, "required") == null || disabled(el)) return false;
		if (checkable(el)) return !checked(el);
		if (html(el, "textarea")) return (el.textContent ?? "") == "";
		if (html(el, "select")) {
			var value:Null<String> = null;
			var n:Null<Node> = el;
			while ((n = next(n, el)) != null)
				if (Std.isOfType(n, HTMLOptionElement) && (cast n : HTMLOptionElement).selected) {
					var opt:Element = cast n;
					value = opt.getAttributeNS(null, "value") ?? opt.textContent;
					break;
				}
			return value == null || value == "";
		}
		return (el.getAttributeNS(null, "value") ?? "") == "";
	}

	static function requirable(el:Element):Bool
		return html(el, "input") || html(el, "select") || html(el, "textarea");

	static function textInput(el:Element):Bool {
		if (!html(el, "input")) return false;
		var t = el.getAttributeNS(null, "type");
		return t == null || TEXT_TYPES.contains(Css.lower(t));
	}

	static function readWrite(el:Element):Bool {
		if (textInput(el) || html(el, "textarea")) return el.getAttributeNS(null, "readonly") == null && !disabled(el);
		var e = el;
		while (e != null) {
			var c = e.namespaceURI == HTML ? e.getAttributeNS(null, "contenteditable") : null;
			if (c != null) {
				var v = Css.lower(c);
				return v == "" || v == "true" || v == "plaintext-only";
			}
			e = e.parentElement;
		}
		return false;
	}

	static function placeholderShown(el:Element):Bool {
		if (el.getAttributeNS(null, "placeholder") == null) return false;
		if (textInput(el)) return (Std.isOfType(el, HTMLInputElement) ? (cast el : HTMLInputElement).value : el.getAttributeNS(null, "value") ?? "") == "";
		return html(el, "textarea") && (Std.isOfType(el, HTMLTextAreaElement) ? (cast el : HTMLTextAreaElement).value : el.textContent ?? "") == "";
	}

	static final FORM = "button input select textarea optgroup option fieldset".split(" ");

	static final TEXT_TYPES = "text search url tel email password date month week time datetime-local number ".split(" ");

	// (HTML's attributes whose values selectors match ASCII case-insensitively, §4.16.2)
	static final INSENSITIVE:Map<String, Bool> = [
		for (n in "accept accept-charset align alink axis bgcolor charset checked clear codetype color compact declare defer dir direction disabled enctype face frame hreflang http-equiv lang language link media method multiple nohref noresize noshade nowrap readonly rel rev rules scope scrolling selected shape target text type valign valuetype vlink".split(" ")) n => true
	];
}

// What a style pass keeps while the tree does not change (CssStyles clears
// it in forget): :has()'s results by its element and argument list, as
// Blink's style recalc keeps them (an element's :has() asked once, not by
// each descendant whose selector reads it), and the siblings of the parents
// whose children are many (CssCrowd).
class CssHasCache {
	// (siblings read before a parent's crowd is asked, and the times it is before its children are numbered)
	public static inline var NEAR = 16;
	static inline var ASKED = 4;

	final known = new haxe.ds.ObjectMap<Element, Array<CssHasEntry>>();
	final crowds = new haxe.ds.ObjectMap<Node, CssCrowd>();
	var version = -1;

	public function new() {}

	public function get(el:Element, list:Array<CssSelector>):Null<Bool> {
		var a = known.get(el);
		if (a != null) for (x in a) if (x.list == list) return x.result;
		return null;
	}

	public function set(el:Element, list:Array<CssSelector>, result:Bool) {
		var a = known.get(el);
		if (a == null) known.set(el, a = []);
		a.push(new CssHasEntry(list, result));
	}

	public function clear() {
		known.clear();
		crowds.clear();
	}

	function crowd(el:Element):Null<CssCrowd> {
		var p = el.parentNode, d = el.ownerDocument;
		if (p == null || d == null) return null;
		var now = @:privateAccess d.version;
		if (now != version) {
			crowds.clear();
			version = now;
		}
		var c = crowds.get(p);
		if (c == null) crowds.set(p, c = new CssCrowd(p));
		return ++c.asked < ASKED ? null : c;
	}

	// (its place among its siblings, from 1; 0: not worth numbering them yet)
	public function position(el:Element, last:Bool, typed:Bool):Int {
		var c = crowd(el);
		return c == null ? 0 : c.position(el, last, typed);
	}

	// (CssMatcher.complex's for compound k of a selector on the siblings before el; -1: not worth it yet)
	public function after(s:CssSelector, k:Int, el:Element):Int {
		var c = crowd(el);
		return c == null ? -1 : c.after(s, k, el, this);
	}
}

// A parent's many children, numbered; for each part of a selector a ~
// follows, the first of them it matches: asked of each later one, they are
// matched once.
private class CssCrowd {
	public var asked = 0;

	final parent:Node;
	final children:Array<Element> = [];
	final places = new haxe.ds.ObjectMap<Element, Int>();
	// (each child's place among those of its type, and how many of its type there are by each one's first)
	var typed:Null<Array<Int>> = null;
	var types:Null<Map<String, Array<Int>>> = null;
	final firsts = new haxe.ds.ObjectMap<CssSelector, Array<CssFirst>>();

	public function new(parent:Node)
		this.parent = parent;

	function place(el:Element):Int {
		if (children.length == 0) {
			var n = parent.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					places.set(cast n, children.length);
					children.push(cast n);
				}
				n = n.nextSibling;
			}
		}
		return places.get(el);
	}

	static inline function typeOf(el:Element):String
		return (el.namespaceURI ?? "") + " " + el.localName;

	public function position(el:Element, last:Bool, ofType:Bool):Int {
		var at = place(el);
		if (!ofType) return last ? children.length - at : at + 1;
		if (typed == null) {
			typed = [];
			types = new Map();
			for (c in children) {
				var count = types.get(typeOf(c));
				if (count == null) types.set(typeOf(c), count = [0]);
				typed.push(++count[0]);
			}
		}
		return last ? types.get(typeOf(el))[0] - typed[at] + 1 : typed[at];
	}

	@:access(helder.engine.css.CssMatcher)
	public function after(s:CssSelector, k:Int, el:Element, cache:CssHasCache):Int {
		var at = place(el), all = firsts.get(s);
		if (all == null) firsts.set(s, all = []);
		var first:Null<CssFirst> = null;
		for (f in all) if (f.compound == k) first = f;
		if (first == null) all.push(first = new CssFirst(k));
		var need = s.needs[k];
		while (first.next < at && first.result == CssMatcher.FAILS) {
			var e = children[first.next];
			// (the siblings' failures are those before: not the next ones')
			var r = need & ~CssReads.mask(e) != 0 ? CssMatcher.FAILS : complex(s, k, e, cache);
			if (r == CssMatcher.FAILS_SIBLINGS) r = CssMatcher.FAILS;
			first.result = r;
			first.next++;
		}
		if (first.result == CssMatcher.FAILS) return CssMatcher.FAILS_SIBLINGS;
		return first.result == CssMatcher.MATCHES && first.next > at ? CssMatcher.FAILS_SIBLINGS : first.result;
	}

	static inline function complex(s:CssSelector, k:Int, el:Element, cache:CssHasCache):Int
		return @:privateAccess CssMatcher.complex(s, k, el, null, null, cache, null);
}

// (the siblings before next read for a selector's compound: the last of them is the first it matches, or none is)
private class CssFirst {
	public final compound:Int;
	public var next = 0;
	public var result = 1;

	public function new(compound:Int)
		this.compound = compound;
}

private class CssHasEntry {
	public final list:Array<CssSelector>;
	public final result:Bool;

	public function new(list:Array<CssSelector>, result:Bool) {
		this.list = list;
		this.result = result;
	}
}
