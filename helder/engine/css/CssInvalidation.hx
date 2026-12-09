package helder.engine.css;

import helder.core.css.Css;

import helder.engine.css.CssReach;
import helder.engine.css.CssSelector;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.Node;

using StringTools;

// Invalidation sets, as Blink's RuleFeatureSet makes them: for each class,
// id, attribute name and state bit some selector depends on, which
// elements may match differently when it changes on an element E (flags):
// E itself (SELF), its descendants (SUBTREE), its next siblings (NEXT) or
// all its later ones (LATER), what is in those (NEXT_IN, LATER_IN), all its
// siblings with their subtrees (SIBLINGS: :nth-child(of S)'s counts), or the whole
// document (DOCUMENT). A feature's flags come from where it sits: in the
// subject compound SELF, in one a child or descendant combinator follows
// SUBTREE, in one a sibling combinator follows a sibling's, itself where only
// sibling combinators follow, else what is in it; inside :is(),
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
// A place among siblings is a feature too (FIRST: :first-child's...): a child
// inserted or removed changes it on the sibling that was first, last, or
// after it (CssRestyle), as a class would. So is what a sibling combinator
// follows (forSide): the child's siblings may match by it, or by those before
// it no longer next to them (forSide's adjacent, hops of them).
//
// What changes inside :has() is looked for from E up (ups, CssUp): the
// ancestors (their earlier siblings too, after + and ~) the compound with
// the :has() may be, each then as a change of its own; a child inserted or
// removed, or a text changed, only where one of :has()'s arguments could
// match otherwise for it.
//
// Conservative, and what it costs: an attribute change always restyles its element (presentational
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
	public static inline var NEXT_IN = 256;
	public static inline var LATER_IN = 512;

	static inline var BESIDE = NEXT | NEXT_IN | LATER | LATER_IN | SIBLINGS;

	// places among siblings (:only-child is FIRST and LAST)
	public static inline var FIRST = 0;
	public static inline var LAST = 1;
	public static inline var FIRST_TYPE = 2;
	public static inline var LAST_TYPE = 3;
	public static inline var NTH = 4;
	public static inline var NTH_TYPE = 5;
	public static inline var NTH_LAST = 6;
	public static inline var NTH_LAST_TYPE = 7;

	final keys = new CssKeys();
	final classes = new Map<String, Feature>();
	final ids = new Map<String, Feature>();
	final attributes = new Map<String, Feature>();
	// (each ElementState bit's, by the bit's index)
	final states:Array<Feature> = [for (_ in 0...16) new Feature()];
	final places:Array<Feature> = [for (_ in 0...8) new Feature()];
	// (the compounds a sibling combinator follows; those + does)
	final sides = new Feature();
	final adjacents = new Feature();

	// the siblings before a child that may have matched what + asks of one after it
	public var hops(default, null) = 0;
	// what the flags asked for since cleared reach past the element itself
	public final found:CssFound;
	// (the selector being added: what its subject asks, null: any element; the siblings + goes on from its compound)
	var subject:Null<Array<Int>> = null;
	var far = 0;

	// (what any child's or text's change does of its parent: a textarea's validity; :empty's)
	final contents = new Feature();
	final empties = new Feature();
	// (:has()'s arguments; counted: reading siblings, so what a child beside their subject does too)
	final relatives:Array<{subject:CssCompound, counted:Bool, up:CssUp}> = [];
	// what the flags asked for since cleared change above the element (UP): a :has()'s compounds
	public final ups:Array<CssUp> = [];
	// (the :has() whose argument is being added)
	var up:Null<CssUp> = null;

	static inline var SCANNED = 256;

	public function new()
		found = new CssFound(keys);

	public static function of(selectors:Iterable<CssSelector>):CssInvalidation {
		var i = new CssInvalidation();
		for (s in selectors)
			i.add(s);
		return i;
	}

	public function add(s:CssSelector) {
		subject = s.pseudo != null && s.pseudo.match(Slotted(_, _) | Part(_, _, _)) ? null : keys.of(CssReach.subject(s.compounds[s.compounds.length - 1]));
		complex(s, SELF);
	}

	// (inside :has(): what its arguments' counted says)
	function place(kinds:Array<Int>, f:Int, g:Null<Guard>)
		if (f & UP == 0) for (k in kinds) places[k].add(f, g, subject, far, up);

	public inline function counts(kind:Int):Bool
		return !places[kind].empty;

	// el's place changed
	public function forPlace(kind:Int, el:Element):Int
		return flagged(places[kind], el, null, null);

	// what el does, or did, to the siblings after it (adjacent: by + alone)
	public function forSide(el:Element, adjacent:Bool):Int
		return flagged(adjacent ? adjacents : sides, el, null, null);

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

	// a text changed in el (n, or a child inserted or removed)
	public function forContent(el:Element, n:Node):Int
		return flagged(contents, el, null, null) | (empties.empty || !alone(el, n) ? 0 : flagged(empties, el, null, null));

	// (whether el is empty but for n)
	static function alone(el:Element, n:Node):Bool {
		var c = el.firstChild;
		while (c != null) {
			if (c != n && (c.nodeType == Node.ELEMENT_NODE || (c.nodeType == Node.TEXT_NODE || c.nodeType == Node.CDATA_SECTION_NODE) && c.nodeValue != ""))
				return false;
			c = c.nextSibling;
		}
		return true;
	}

	// a child inserted into or removed from parent
	public function forChild(parent:Node, child:Node):Int {
		var f = parent.nodeType == Node.ELEMENT_NODE ? forContent(cast parent, child) : 0;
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
	static function counted(s:CssSelector):Bool {
		for (c in s.combinators.concat(s.relative == null ? [] : [s.relative])) if (c == NextSibling || c == SubsequentSibling) return true;
		return Lambda.exists(s.compounds, c -> Lambda.exists(c, x -> switch x {
			case Pseudo(Is(l) | Where(l) | Not(l)): Lambda.exists(l, counted);
			case Pseudo(State(_, _) | Link | AnyLink | PlaceholderShown | Lang(_) | Dir(_) | Open | Unparsed(_)): false;
			case Pseudo(_): true;
			case _: false;
		}));
	}

	function flagged(feature:Null<Feature>, el:Element, oldClass:Null<String>, oldId:Null<String>):Int {
		if (feature == null || feature.empty) return 0;
		var f = feature.any;
		feature.aims.into(found);
		for (u in feature.ups) if (ups.indexOf(u) < 0) ups.push(u);
		var needs = feature.needs, n = needs.length;
		if (n == 0) return f;
		var without = ~(oldClass == null ? CssReads.mask(el) : CssReads.mask(el) | Guard.bits(oldClass));
		for (i in 0...n) {
			if (needs[i] & without != 0) continue;
			var g = feature.guarded[i];
			if (g.f & ~f == 0 && g.aims.empty && g.ups.length == 0 || !g.allows(el, oldClass, oldId)) continue;
			f |= g.f;
			g.aims.into(found);
			for (u in g.ups) if (ups.indexOf(u) < 0) ups.push(u);
		}
		return f;
	}

	// (a selector inside a compound whose flags are outer: SELF for a
	// top-level one; nested: inside :is(), :not(), :has()..., whose
	// features keep no guard but within, the guard of the compound around
	// it, in its subject compound)
	function complex(s:CssSelector, outer:Int, nested = false, ?within:Guard) {
		var last = s.compounds.length - 1, was = far;
		for (k in 0...s.compounds.length) {
			var own = k == last ? SELF : switch s.combinators[k] {
				case Child | Descendant: SUBTREE;
				case _: beside(s, k);
			}
			// (the siblings + alone goes past, from this compound: what it leads is as far as those)
			far = was + (k < last ? run(s, k) : 0);
			var f = combine(own, outer);
			if (k < last && s.combinators[k] != Child && s.combinators[k] != Descendant && f & UP == 0) {
				var g = Guard.of(s.compounds[k]);
				sides.add(f, g, subject, far, null);
				if (s.combinators[k] == NextSibling) {
					adjacents.add(f, Guard.of(s.compounds[k]), subject, far, null);
					if (far > hops) hops = far;
				}
			}
			for (x in s.compounds[k])
				simple(x, f, !nested ? Guard.of(s.compounds[k], x) : k == last && within != null ? within.and(s.compounds[k], x) : null);
		}
		far = was;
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

	// (the + in a row from combinator k)
	static function run(s:CssSelector, k:Int):Int {
		var n = k;
		while (n < s.combinators.length && s.combinators[n] == NextSibling) n++;
		return n - k;
	}

	// (the siblings a sibling combinator at k leads to: the next ones where + alone does before a child or descendant
	// one, or the end; themselves at the end)
	static function beside(s:CssSelector, k:Int):Int {
		var next = true, j = k;
		while (j < s.combinators.length && s.combinators[j] != Child && s.combinators[j] != Descendant)
			if (s.combinators[j++] == SubsequentSibling) next = false;
		return j == s.combinators.length ? next ? NEXT : LATER : next ? NEXT_IN : LATER_IN;
	}

	// (an inner selector's flags inside a compound whose flags are outer:
	// what changes for E's descendants stays in E's subtree; for its
	// siblings, themselves or what is in them as outer goes on, all its
	// parent has if outer moves to siblings)
	static function combine(inner:Int, outer:Int):Int {
		if (outer & DOCUMENT != 0 || inner & DOCUMENT != 0) return DOCUMENT;
		if (outer & HOST != 0) return HOST;
		if ((inner | outer) & UP != 0) return UP;
		if (inner == SELF) return outer;
		if (outer == SELF || inner == SUBTREE) return inner;
		if (outer & BESIDE != 0 || inner & SIBLINGS != 0) return SIBLINGS;
		var down = (inner & (NEXT | NEXT_IN) != 0 ? NEXT_IN : 0) | (inner & (LATER | LATER_IN) != 0 ? LATER_IN : 0);
		return outer & SELF != 0 ? inner | down : down;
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
					up = new CssUp(f, g, keys, subject, far, s.relative == NextSibling || s.relative == SubsequentSibling);
					complex(s, UP, true, Guard.NONE);
					relatives.push({subject: s.compounds[s.compounds.length - 1], counted: counted(s), up: up});
					up = null;
				}
			case NthChild(_, of) | NthLastChild(_, of):
				place(p.match(NthChild(_, _)) ? [NTH] : [NTH_LAST], f, g);
				if (of != null) for (s in of)
					complex(s, f & UP != 0 ? UP : s.compounds.length == 1 ? combine(SIBLINGS, f) | SIBLINGS : DOCUMENT, true);
			case NthOfType(_): place([NTH_TYPE], f, g);
			case NthLastOfType(_): place([NTH_LAST_TYPE], f, g);
			case FirstChild: place([FIRST], f, g);
			case LastChild: place([LAST], f, g);
			case OnlyChild: place([FIRST, LAST], f, g);
			case FirstOfType: place([FIRST_TYPE], f, g);
			case LastOfType: place([LAST_TYPE], f, g);
			case OnlyOfType: place([FIRST_TYPE, LAST_TYPE], f, g);
			case Empty:
				empties.add(f, g, subject, far, up);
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
				contents.add(SELF | f, null, subject, far, up);
			case PlaceholderShown:
				attrs(["placeholder", "value", "type"], f, g);
				contents.add(SELF | f, g, subject, far, up);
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
			if (bits & (1 << k) != 0) states[k].add(f, g, subject, far, up);

	function attrs(names:Array<String>, f:Int, g:Null<Guard>)
		for (n in names)
			put(attributes, n, f, g);

	function put(m:Map<String, Feature>, name:String, f:Int, g:Null<Guard>) {
		var k = Css.lower(name), feature = m.get(k);
		if (feature == null) m.set(k, feature = new Feature());
		feature.add(f, g, subject, far, up);
	}
}

// Where found's flags reach, by the flag: an element's subtree (a host's
// too), its next siblings (far of them) and its later ones, themselves and
// what is in them, all its parent has.
class CssFound {
	public final inside:CssReach;
	public final next:CssReach;
	public final nextIn:CssReach;
	public final later:CssReach;
	public final laterIn:CssReach;
	public final around:CssReach;
	public var far = 1;
	var dirty = false;

	public function new(keys:CssKeys) {
		inside = new CssReach(keys);
		next = new CssReach(keys);
		nextIn = new CssReach(keys);
		later = new CssReach(keys);
		laterIn = new CssReach(keys);
		around = new CssReach(keys);
	}

	public function add(f:Int, subjects:Null<Array<Int>>, far:Int) {
		dirty = true;
		if (f & (CssInvalidation.SUBTREE | CssInvalidation.HOST) != 0) inside.add(subjects);
		if (f & CssInvalidation.NEXT != 0) next.add(subjects);
		if (f & CssInvalidation.NEXT_IN != 0) nextIn.add(subjects);
		if (f & CssInvalidation.LATER != 0) later.add(subjects);
		if (f & CssInvalidation.LATER_IN != 0) laterIn.add(subjects);
		if (f & CssInvalidation.SIBLINGS != 0) around.add(subjects);
		if (far > this.far) this.far = far;
	}

	public function clear() {
		if (!dirty) return;
		dirty = false;
		inside.clear();
		next.clear();
		nextIn.clear();
		later.clear();
		laterIn.clear();
		around.clear();
		far = 1;
	}
}

// (what some rules' flags reach, kept small: the subjects, by the flags past the element)
private class Aims {
	static inline var PAST = ~(CssInvalidation.SELF | CssInvalidation.UP | CssInvalidation.DOCUMENT);
	static inline var FEW = 16;

	public var empty(get, never):Bool;

	final kinds:Array<Int> = [];
	final subjects:Array<Null<Array<Int>>> = [];
	var seen:Null<Array<Null<Map<Int, Bool>>>> = null;
	var far = 1;

	public function new() {}

	inline function get_empty():Bool
		return kinds.length == 0;

	public function add(f:Int, subject:Null<Array<Int>>, far:Int) {
		f &= PAST;
		if (f == 0) return;
		if (far > this.far) this.far = far;
		var i = kinds.indexOf(f);
		if (i < 0) {
			kinds.push(f);
			subjects.push(subject == null ? null : subject.copy());
			return;
		}
		var all = subjects[i];
		if (all == null) return;
		if (subject == null) {
			subjects[i] = null;
			return;
		}
		for (k in subject) if (!known(i, all, k)) all.push(k);
	}

	// (the names a rule of many reaches asks, once each)
	function known(i:Int, all:Array<Int>, k:Int):Bool {
		if (all.length < FEW) return all.indexOf(k) >= 0;
		if (seen == null) seen = [];
		var m = seen[i];
		if (m == null) seen[i] = m = [for (x in all) x => true];
		if (m.exists(k)) return true;
		m.set(k, true);
		return false;
	}

	public inline function into(found:CssFound)
		for (i in 0...kinds.length) found.add(kinds[i], subjects[i], far);
}

// (a feature's flags: those with no guard, and those with each guard,
// guards that say the same merged; needs: the guards' bits, CssReads')
private class Feature {
	public var any = 0;
	public final guarded:Array<Guard> = [];
	public final needs:Array<Int> = [];
	public final aims = new Aims();
	public final ups:Array<CssUp> = [];
	public var empty(get, never):Bool;

	public function new() {}

	inline function get_empty():Bool
		return any == 0 && guarded.length == 0;

	public function add(f:Int, g:Null<Guard>, subject:Null<Array<Int>>, far:Int, up:Null<CssUp>) {
		if (g == null || g.empty()) {
			any |= f;
			aims.add(f, subject, far);
			if (f & CssInvalidation.UP != 0 && up != null) ups.push(up);
			return;
		}
		var x = byKey.get(g.key);
		if (x == null) {
			byKey.set(g.key, x = g);
			guarded.push(g);
			needs.push(g.need);
		}
		x.f |= f;
		x.aims.add(f, subject, far);
		if (f & CssInvalidation.UP != 0 && up != null) x.ups.push(up);
	}

	final byKey = new Map<String, Guard>();
}

// A compound a :has() is in: what a change of what the :has() matches does
// for an element it may be (its flags, its guard), and what its selector's
// subject asks.
class CssUp {
	public final f:Int;
	public final reach:CssFound;
	// (+ or ~ first: an earlier sibling's, of the changed element or of one around it)
	public final siblings:Bool;

	final guard:Null<Guard>;

	@:allow(helder.engine.css.CssInvalidation)
	function new(f:Int, guard:Null<Guard>, keys:CssKeys, subject:Null<Array<Int>>, far:Int, siblings:Bool) {
		this.f = f;
		this.guard = guard;
		this.siblings = siblings;
		reach = new CssFound(keys);
		reach.add(f, subject, far);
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
	public final need:Int;
	public var f = 0;
	public final aims = new Aims();
	public final ups:Array<CssUp> = [];

	public static final NONE = new Guard(null, [], []);

	function new(tag:Null<String>, ids:Array<String>, classes:Array<String>) {
		this.tag = tag;
		this.ids = ids;
		this.classes = classes;
		key = (tag ?? "") + "#" + ids.join("#") + "." + classes.join(".");
		var need = tag == null ? 0 : CssReads.bits(CssHash.of(tag));
		for (c in classes) need |= CssReads.bits(CssHash.of(c));
		this.need = need;
	}

	// (the compound's but the feature itself)
	public static function of(compound:CssCompound, ?feature:CssSimple):Guard
		return new Guard(null, [], []).and(compound, feature);

	// (this one's and the compound's but the feature: a compound nested in a compound, the same element's)
	public function and(compound:CssCompound, feature:Null<CssSimple>):Guard {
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
			var id = Css.lower(CssReads.id(el) ?? ""), old = oldId == null ? null : Css.lower(oldId);
			for (i in ids)
				if (i != id && i != old) return false;
		}
		if (classes.length > 0) {
			var now = CssReads.tokens(el), was = oldClass == null ? "" : Css.lower(oldClass);
			for (c in classes)
				if (now.indexOf(c) < 0 && !has(was, c)) return false;
		}
		return true;
	}

	// (a class list's, CssReads')
	public static function bits(list:String):Int {
		var n = list.length, k = 0, out = 0;
		while (k < n) {
			while (k < n && space(list.fastCodeAt(k)))
				k++;
			var start = k;
			while (k < n && !space(list.fastCodeAt(k)))
				k++;
			if (k > start) out |= CssReads.bits(CssHash.range(list, start, k));
		}
		return out;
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

