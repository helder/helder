package helder.engine.css;

import helder.core.css.Css;

import helder.engine.css.CssSelector;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.Node;

using StringTools;

// Invalidation sets, as Blink's RuleFeatureSet makes them: for each class,
// id, attribute name and state bit some selector depends on, which
// elements may match differently when it changes on an element E (flags):
// E itself (SELF), its descendants (SUBTREE), its next sibling (NEXT) or
// all its later siblings (LATER, each with its subtree), all its siblings
// with their subtrees (SIBLINGS: :nth-child(of S)'s counts), or the whole
// document (DOCUMENT). A feature's flags come from where it sits: in the
// subject compound SELF, in one a child or descendant combinator follows
// SUBTREE, in one a sibling combinator follows NEXT or LATER; inside :is(),
// :where() or :not() where that compound sits. A top-level compound's
// feature keeps the ids, classes and tag the compound also requires (its
// guard, as Blink's sets do): a change on an element without them cannot
// change what the compound matches, so `.row:focus-within .actions` set
// on <body> invalidates nothing. So does one in the subject compound of a
// selector inside :is(), :where() or :not(), which reads the same element:
// its own compound's and the one around it (`.element:not(:hover) > dt`).
//
// What it invalidates past E is kept to what the selectors' subjects ask
// (CssReach, Blink's descendant sets): `.menu:hover .arrow` restyles the
// .arrow elements of E's subtree, not all of it; found's, after each call.
//
// What changes inside :has() is looked for from E up (ups, CssUp): the
// ancestors (their earlier siblings too, after + and ~) the compound with
// the :has() may be, each then as a change of its own; a child inserted or
// removed, or a text changed, only where one of :has()'s arguments could
// match otherwise for it.
//
// Conservative, and what it costs: a child inserted or removed restyles its parent's children
// a selector that counts siblings (:nth-*, :first-child..., + and ~) may match
// (near), and what is in them where the selector goes on (deep); an attribute change always restyles its element (presentational
// hints, the style attribute); pseudo-classes read from ancestors' attributes
// (:lang, :dir, :disabled in a fieldset, contenteditable) restyle the subtree.
class CssInvalidation {
	public static inline var SELF = 1;
	public static inline var SUBTREE = 2;
	public static inline var NEXT = 4;
	public static inline var LATER = 8;
	public static inline var SIBLINGS = 16;
	public static inline var DOCUMENT = 32;
	public static inline var UP = 64;
	// (a shadow host's: itself and its shadow tree; nothing on another element)
	public static inline var HOST = 128;

	final classes = new Map<String, Feature>();
	final ids = new Map<String, Feature>();
	final attributes = new Map<String, Feature>();
	// (each ElementState bit's, by the bit's index)
	final states:Array<Feature> = [for (_ in 0...16) new Feature()];

	// what an element inserted or removed restyles of its parent's, siblings counted: its children, its subtree
	public final near = new CssReach();
	public final deep = new CssReach();
	// what the flags asked for since cleared reach past the element itself
	public final found = new CssReach();
	// (the selector being added: what its subject asks, null: any element)
	var subject:Null<Array<CssSimple>> = null;

	// (what any child's or text's change does of its parent: :empty, a textarea's validity)
	final contents = new Feature();
	// (:has()'s arguments; counted: reading siblings, so what a child beside their subject does too)
	final relatives:Array<{subject:CssCompound, counted:Bool, up:CssUp}> = [];
	// what the flags asked for since cleared change above the element (UP): a :has()'s compounds
	public final ups:Array<CssUp> = [];
	// (the :has() whose argument is being added)
	var up:Null<CssUp> = null;

	static inline var SCANNED = 256;

	public function new() {}

	public static function of(selectors:Iterable<CssSelector>):CssInvalidation {
		var i = new CssInvalidation();
		for (s in selectors)
			i.add(s);
		return i;
	}

	public function add(s:CssSelector) {
		subject = s.pseudo != null && s.pseudo.match(Slotted(_, _) | Part(_, _, _)) ? null : CssReach.subject(s.compounds[s.compounds.length - 1]);
		complex(s, SELF);
	}

	// (siblings counted in a compound whose flags are f: the subject's own, else one around it)
	function structural(f:Int)
		if (f & UP == 0) (f == SELF ? near : deep).add(subject);

	// a change of these on el: the flags of what to restyle (old: its
	// class and id before a change of them, for the guards: what el had
	// counts as what it has)
	public function forClass(name:String, el:Element, ?oldClass:String):Int
		return flagged(classes.get(Css.lower(name)), el, oldClass, null);

	public function forId(id:String, el:Element, ?oldId:String):Int
		return flagged(ids.get(Css.lower(id)), el, null, oldId);

	// (*: any attribute's)
	public function forAttribute(localName:String, el:Element):Int
		return flagged(attributes.get(Css.lower(localName)), el, null, null) | flagged(attributes.get("*"), el, null, null);

	public function forState(changed:Int, el:Element):Int {
		var f = 0;
		for (k in 0...states.length)
			if (changed & (1 << k) != 0) f |= flagged(states[k], el, null, null);
		return f;
	}

	// a text changed in el
	public function forText(el:Element):Int
		return flagged(contents, el, null, null);

	// a child inserted into or removed from parent
	public function forChild(parent:Node, child:Node):Int {
		var f = parent.nodeType == Node.ELEMENT_NODE ? forText(cast parent) : 0;
		if (child.nodeType != Node.ELEMENT_NODE) return f;
		return f & DOCUMENT == 0 ? f | related(parent, child) : f;
	}

	// (whether an argument of :has() may match otherwise for the child: its subject in the child, or where siblings
	// are read anywhere under the parent; many elements: assumed)
	function related(parent:Node, child:Node):Int {
		if (relatives.length == 0) return 0;
		var seen = [for (_ in relatives) false];
		under(child, false, seen);
		if (Lambda.exists(relatives, r -> r.counted)) under(parent, true, seen);
		var f = 0;
		for (i => r in relatives) if (seen[i]) {
			f = UP;
			if (ups.indexOf(r.up) < 0) ups.push(r.up);
		}
		return f;
	}

	function under(root:Node, counted:Bool, seen:Array<Bool>) {
		var n:Null<Node> = root, left = SCANNED;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				left--;
				for (i => r in relatives) if (!seen[i] && (r.counted || !counted) && (left < 0 || may(r.subject, cast n))) seen[i] = true;
				if (left < 0) return;
			}
			if (n.firstChild != null) n = n.firstChild else {
				while (n != root && n.nextSibling == null) n = n.parentNode;
				n = n == root ? null : n.nextSibling;
			}
		}
	}

	// (whether a compound could match el, wherever el is)
	static function may(c:CssCompound, el:Element):Bool {
		for (x in c) switch x {
			case Pseudo(Is(l) | Where(l)): if (!Lambda.exists(l, s -> may(s.compounds[s.compounds.length - 1], el))) return false;
			case Pseudo(State(_, _)) | Id(_) | Class(_) | Type(_, _) | Universal(_) | Attribute(_, _, _, _, _):
				if (!@:privateAccess CssMatcher.simple(x, el, null, null, null)) return false;
			case _:
		}
		return true;
	}

	// (whether a selector reads siblings, or what is not known to read none)
	static function counts(s:CssSelector):Bool {
		for (c in s.combinators.concat(s.relative == null ? [] : [s.relative])) if (c == NextSibling || c == SubsequentSibling) return true;
		return Lambda.exists(s.compounds, c -> Lambda.exists(c, x -> switch x {
			case Pseudo(Is(l) | Where(l) | Not(l)): Lambda.exists(l, counts);
			case Pseudo(State(_, _) | Link | AnyLink | PlaceholderShown | Lang(_) | Dir(_) | Open | Unparsed(_)): false;
			case Pseudo(_): true;
			case _: false;
		}));
	}

	function flagged(feature:Null<Feature>, el:Element, oldClass:Null<String>, oldId:Null<String>):Int {
		if (feature == null) return 0;
		var f = feature.any;
		if (f & PAST != 0) found.join(feature.reach);
		for (u in feature.ups) if (ups.indexOf(u) < 0) ups.push(u);
		for (g in feature.guarded)
			if ((f & g.f != g.f || g.f & PAST != 0 && !found.all || g.ups.length > 0) && g.allows(el, oldClass, oldId)) {
				f |= g.f;
				if (g.f & PAST != 0) found.join(g.reach);
				for (u in g.ups) if (ups.indexOf(u) < 0) ups.push(u);
			}
		return f;
	}

	static inline var PAST = SUBTREE | NEXT | LATER | SIBLINGS | HOST;

	// (a selector inside a compound whose flags are outer: SELF for a
	// top-level one; nested: inside :is(), :not(), :has()..., whose
	// features keep no guard but within, the guard of the compound around
	// it, in its subject compound)
	function complex(s:CssSelector, outer:Int, nested = false, ?within:Guard) {
		var last = s.compounds.length - 1;
		for (k in 0...s.compounds.length) {
			if (k < last) switch s.combinators[k] {
				case NextSibling | SubsequentSibling: structural(k + 1 == last ? outer : SUBTREE);
				default:
			}
			var own = k == last ? SELF : switch s.combinators[k] {
				case Child | Descendant: SUBTREE;
				case NextSibling: allAncestral(s, k + 1) ? NEXT : LATER;
				case SubsequentSibling: LATER;
			}
			var f = combine(own, outer);
			for (x in s.compounds[k])
				simple(x, f, !nested ? Guard.of(s.compounds[k], x) : k == last && within != null ? within.and(s.compounds[k], x) : null);
		}
		if (s.pseudo != null) switch s.pseudo {
			case Slotted(sel, _):
				complex(sel, SELF, true);
			case Part(_, pseudos, _):
				put(attributes, "part", SELF, null);
				put(attributes, "exportparts", SUBTREE, null);
				if (pseudos != null) for (pc in pseudos) pseudo(pc, SELF, null);
			default:
		}
	}

	// (whether every combinator from k on is a child or descendant one)
	static function allAncestral(s:CssSelector, k:Int):Bool {
		for (j in k...s.combinators.length)
			if (s.combinators[j] == NextSibling || s.combinators[j] == SubsequentSibling) return false;
		return true;
	}

	// (an inner selector's flags inside a compound whose flags are outer:
	// what changes for E's descendants stays in E's subtree; for its
	// siblings, their subtrees, and their later siblings if outer moves on)
	static function combine(inner:Int, outer:Int):Int {
		if (outer & DOCUMENT != 0 || inner & DOCUMENT != 0) return DOCUMENT;
		if (outer & HOST != 0) return HOST;
		if ((inner | outer) & UP != 0) return UP;
		if (inner == SELF) return outer;
		if (inner & (NEXT | LATER | SIBLINGS) != 0) return outer & (NEXT | LATER | SIBLINGS) != 0 ? LATER | SIBLINGS : inner;
		return SUBTREE;
	}

	function simple(x:CssSimple, f:Int, g:Null<Guard>) {
		switch x {
			case Id(n): put(ids, n, f, g);
			case Class(n): put(classes, n, f, g);
			case Attribute(n, _, _, _, _): put(attributes, n, f, g);
			case Type(_, _) | Universal(_):
			case Pseudo(p): pseudo(p, f, g);
		}
	}

	function pseudo(p:CssPseudoClass, f:Int, g:Null<Guard>)
		switch p {
			case Is(l) | Where(l) | Not(l):
				for (s in l)
					complex(s, f, true, g);
			case Has(l):
				for (s in l) {
					up = new CssUp(f, g, subject, s.relative == NextSibling || s.relative == SubsequentSibling);
					complex(s, UP, true, Guard.NONE);
					relatives.push({subject: s.compounds[s.compounds.length - 1], counted: counts(s), up: up});
					up = null;
				}
			case NthChild(_, of) | NthLastChild(_, of):
				structural(f);
				if (of != null) for (s in of)
					complex(s, f & UP != 0 ? UP : s.compounds.length == 1 ? combine(SIBLINGS, f) | SIBLINGS : DOCUMENT, true);
			case NthOfType(_) | NthLastOfType(_) | FirstChild | LastChild | OnlyChild | FirstOfType | LastOfType | OnlyOfType:
				structural(f);
			case Empty:
				contents.add(SELF | f, g, subject, up);
			case State(bits, _):
				state(bits, f, g);
			case Checked:
				state(ElementState.CHECKED | ElementState.CHECKED_DIRTY, f, g);
				attrs(["checked", "type"], f, g);
				// (an option's selected attribute changes its select's other options' selectedness, in any optgroup)
				attrs(["selected"], DOCUMENT, null);
			case Indeterminate:
				state(ElementState.INDETERMINATE, f, g);
				attrs(["value"], f, g);
			case Default:
				attrs(["checked", "selected", "type"], f, g);
			case Required | Optional:
				attrs(["required"], f, g);
			case Valid | Invalid:
				// (a select's validity reads its options': no guard)
				state(ElementState.CHECKED | ElementState.CHECKED_DIRTY, f, null);
				attrs(["required", "value", "checked", "type", "disabled"], f, null);
				attrs(["selected"], DOCUMENT, null);
				contents.add(SELF | f, null, subject, up);
			case PlaceholderShown:
				attrs(["placeholder", "value", "type"], f, g);
				contents.add(SELF | f, g, subject, up);
			case Link | AnyLink:
				attrs(["href"], f, g);
			// (read from ancestors' attributes: their subtrees, no guard)
			case Lang(_):
				attrs(["lang"], f | SUBTREE, null);
			case Dir(_):
				attrs(["dir"], f | SUBTREE, null);
			case Enabled | Disabled:
				state(ElementState.ASSOCIATED, f, null);
				attrs(["disabled", "type"], f | SUBTREE, null);
			case ReadOnly | ReadWrite:
				attrs(["readonly", "disabled", "type", "contenteditable"], f | SUBTREE, null);
			case Host(sel):
				if (sel != null) complex(sel, HOST, true);
			case HostContext(sel):
				complex(sel, f | SUBTREE, true);
			case Heading(_):
				attrs(["headingoffset", "headingreset"], f | SUBTREE, null);
			case Defined:
				state(ElementState.DEFINED, f, g);
			case CustomState(_):
				state(ElementState.STATES, f, g);
			case Open:
				attrs(["open"], f, g);
			case Root | Scope | Never(_) | Unparsed(_) | Nesting:
		}

	function state(bits:Int, f:Int, g:Null<Guard>)
		for (k in 0...states.length)
			if (bits & (1 << k) != 0) states[k].add(f, g, subject, up);

	function attrs(names:Array<String>, f:Int, g:Null<Guard>)
		for (n in names)
			put(attributes, n, f, g);

	function put(m:Map<String, Feature>, name:String, f:Int, g:Null<Guard>) {
		var k = Css.lower(name), feature = m.get(k);
		if (feature == null) m.set(k, feature = new Feature());
		feature.add(f, g, subject, up);
	}
}

// (a feature's flags: those with no guard, and those with each guard,
// guards that say the same merged)
private class Feature {
	public var any = 0;
	public final guarded:Array<Guard> = [];

	public function new() {}

	public final reach = new CssReach();

	public final ups:Array<CssUp> = [];

	public function add(f:Int, g:Null<Guard>, subject:Null<Array<CssSimple>>, up:Null<CssUp>) {
		if (g == null || g.empty()) {
			any |= f;
			if (f != CssInvalidation.SELF && f != CssInvalidation.UP) reach.add(subject);
			if (f & CssInvalidation.UP != 0 && up != null) ups.push(up);
			return;
		}
		var x = byKey.get(g.key);
		if (x == null) {
			byKey.set(g.key, x = g);
			guarded.push(g);
		}
		x.f |= f;
		if (f != CssInvalidation.SELF && f != CssInvalidation.UP) x.reach.add(subject);
		if (f & CssInvalidation.UP != 0 && up != null) x.ups.push(up);
	}

	final byKey = new Map<String, Guard>();
}

// A compound a :has() is in: what a change of what the :has() matches does
// for an element it may be (its flags, its guard), and what its selector's
// subject asks.
class CssUp {
	public final f:Int;
	public final reach = new CssReach();
	// (+ or ~ first: an earlier sibling's, of the changed element or of one around it)
	public final siblings:Bool;

	final guard:Null<Guard>;

	@:allow(helder.engine.css.CssInvalidation)
	function new(f:Int, guard:Null<Guard>, subject:Null<Array<CssSimple>>, siblings:Bool) {
		this.f = f;
		this.guard = guard;
		this.siblings = siblings;
		reach.add(subject);
	}

	public function allows(el:Element):Bool
		return guard == null || guard.allows(el, null, null);
}

// (what else a compound requires of an element: its tag, ids and classes, lowercased)
private class Guard {
	public final tag:Null<String>;
	public final ids:Array<String>;
	public final classes:Array<String>;
	public final key:String;
	public var f = 0;
	public final reach = new CssReach();
	public final ups:Array<CssUp> = [];

	public static final NONE = new Guard(null, [], []);

	function new(tag:Null<String>, ids:Array<String>, classes:Array<String>) {
		this.tag = tag;
		this.ids = ids;
		this.classes = classes;
		key = (tag ?? "") + "#" + ids.join("#") + "." + classes.join(".");
	}

	// (the compound's but the feature itself)
	public static function of(compound:CssCompound, feature:CssSimple):Guard
		return new Guard(null, [], []).and(compound, feature);

	// (this one's and the compound's but the feature: a compound nested in a compound, the same element's)
	public function and(compound:CssCompound, feature:CssSimple):Guard {
		var tag = tag, ids = ids.copy(), classes = classes.copy();
		for (x in compound) {
			if (x == feature) continue;
			switch x {
				case Type(n, _): tag = Css.lower(n);
				case Id(n): ids.push(Css.lower(n));
				case Class(n): classes.push(Css.lower(n));
				default:
			}
		}
		return new Guard(tag, ids, classes);
	}

	public inline function empty():Bool
		return tag == null && ids.length == 0 && classes.length == 0;

	public function allows(el:Element, oldClass:Null<String>, oldId:Null<String>):Bool {
		if (tag != null && Css.lower(el.localName) != tag) return false;
		if (ids.length > 0) {
			var id = Css.lower(el.getAttributeNS(null, "id") ?? ""), old = oldId == null ? null : Css.lower(oldId);
			for (i in ids)
				if (i != id && i != old) return false;
		}
		if (classes.length > 0) {
			var now = Css.lower(el.getAttributeNS(null, "class") ?? ""), was = oldClass == null ? "" : Css.lower(oldClass);
			for (c in classes)
				if (!has(now, c) && !has(was, c)) return false;
		}
		return true;
	}

	static function has(list:String, c:String):Bool {
		var n = list.length, m = c.length, k = 0;
		while (k < n) {
			while (k < n && space(list.fastCodeAt(k)))
				k++;
			var start = k;
			while (k < n && !space(list.fastCodeAt(k)))
				k++;
			if (k - start == m && list.substr(start, m) == c) return true;
		}
		return false;
	}

	static inline function space(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 12 || c == 13;
}

