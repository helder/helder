package helder.engine.css;

import helder.engine.css.CssInvalidation.CssFound;
import helder.engine.css.CssInvalidation.CssUp;
import helder.engine.dom.CharacterData;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentFragment;
import helder.engine.dom.DomObserver;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;

using StringTools;

// A document's restyle tracker: attached as its DomObserver, it marks the
// elements that may match differently after each change, by the sheets'
// invalidation sets (CssInvalidation): a class or id changed, an
// attribute, a state bit, a child inserted or removed, a text changed. An
// inserted subtree is marked whole (new elements have no style yet).
// Marks are an element alone or an element's subtree; `marked` reads them
// out, `clear` forgets them once restyled. Detached, the document's steps
// pay a null check.
class CssRestyle implements DomObserver {
	public final document:Document;
	final sets:CssInvalidation;
	final self = new Map<Element, Bool>();
	final subtrees = new Map<Element, Bool>();
	// (what is in an element, not itself: those of it a reach has)
	final parts = new Map<Element, CssReach>();
	// (what a change reaches of the siblings from one on, and of a parent's children from its last back: told at once
	// for all of a parent's changes, settle)
	final laters = new Map<Element, Later>();
	final counted = new Map<Element, Bool>();
	var pending = false;
	var all = false;
	var hasSelf = false;
	var hasSubtrees = false;

	public function new(document:Document, sets:CssInvalidation) {
		this.document = document;
		this.sets = sets;
	}

	public static function attach(document:Document, sets:CssInvalidation):CssRestyle {
		var r = new CssRestyle(document, sets);
		document.observer = r;
		return r;
	}

	public function detach()
		if (document.observer == this) document.observer = null;

	// selectors more (a sheet's added: those gone stay, marking more than is needed)
	public function extend(selectors:Array<CssSelector>)
		for (s in selectors) sets.add(s);

	// el to style again, whatever changed (what moves on the clock asks)
	public function mark(el:Element) {
		hasSelf = true;
		self.set(el, true);
	}

	// whether el may need its style made again
	public function isMarked(el:Element):Bool {
		settle();
		if (all || self.exists(el)) return true;
		var n:Null<Node> = el;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				if (subtrees.exists(cast n)) return true;
				var r = n == el ? null : parts.get(cast n);
				if (r != null && r.has(el)) return true;
			}
			n = Node.shadows == null ? n.parentElement : @:privateAccess n.shadowIncludingParent();
		}
		return false;
	}

	// the marked elements in the document (including shadow trees), in tree order
	public function marked():Array<Element> {
		var out = [];
		if (Node.shadows == null) {
			var n:Null<Node> = document.documentElement;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE && isMarked(cast n)) out.push(cast n);
				n = next(n);
			}
		} else if (document.documentElement != null) {
			collectMarked(document.documentElement, out);
		}
		return out;
	}

	function collectMarked(root:Node, out:Array<Element>) {
		var n:Null<Node> = root;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (isMarked(el)) out.push(el);
				var sr = Slots.shadowOf(el);
				if (sr != null && sr.firstChild != null) collectMarked(sr, out);
			}
			n = n == root && n.firstChild == null ? null : within(n, root);
		}
	}

	// The marked elements as the marks have them, not reading the whole
	// document (marked's walk): each marked alone, each marked subtree's
	// elements, once each, in no particular order; every element when the
	// document is marked.
	public function changed():Array<Element> {
		settle();
		if (all) return marked();
		var out = [], seen = new haxe.ds.ObjectMap<Element, Bool>();
		// Collect subtrees first so overlapping nested roots skip already-visited subtrees in O(1).
		for (root in subtrees.keys()) if (root.isConnected && !seen.exists(root)) collectSubtree(root, seen, out);
		for (el in self.keys()) if (el.isConnected && !seen.exists(el)) {
			seen.set(el, true);
			out.push(el);
		}
		for (root => reach in parts) if (root.isConnected && !subtrees.exists(root)) collectSubtree(root, seen, out, reach);
		return out;
	}

	// el and the elements in it, its shadow trees' too
	public static function collect(el:Element, out:Array<Element>)
		collectSubtree(el, new haxe.ds.ObjectMap(), out);

	static function collectSubtree(root:Node, seen:haxe.ds.ObjectMap<Element, Bool>, out:Array<Element>, ?reach:CssReach) {
		var n:Null<Node> = root;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (reach == null && seen.exists(el)) {
					n = n == root ? null : skipWithin(n, root);
					continue;
				}
				if ((reach == null || n != root && reach.has(el)) && !seen.exists(el)) {
					seen.set(el, true);
					out.push(el);
				}
				if (Node.shadows != null) {
					var sr = Slots.shadowOf(el);
					if (sr != null && sr.firstChild != null) collectSubtree(sr, seen, out, reach);
				}
			}
			n = n == root && n.firstChild == null ? null : within(n, root);
		}
	}

	static function skipWithin(n:Node, root:Node):Null<Node> {
		while (n != null && n != root) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}

	// (the node after n in tree order, inside root; null past it)
	static function within(n:Node, root:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != null && n != root) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}

	// whether anything is marked
	public function dirty():Bool
		return all || self.keys().hasNext() || subtrees.keys().hasNext() || parts.keys().hasNext() || pending;

	// whether only individual elements (`self`) are marked (no subtrees/parts/siblings/all)
	public inline function onlySelf():Bool
		return !all && !subtrees.keys().hasNext() && !parts.keys().hasNext() && !pending;

	// whether any stylesheet selector queries the `style` attribute directly (e.g. `[style*=...]`)
	public inline function watchesStyle():Bool
		return @:privateAccess sets.attributes.exists("style");

	public function clear() {
		if (hasSelf) {
			self.clear();
			hasSelf = false;
		}
		if (hasSubtrees) {
			subtrees.clear();
			hasSubtrees = false;
		}
		parts.clear();
		if (pending) {
			laters.clear();
			counted.clear();
			pending = false;
		}
		all = false;
	}

	// ---- the document's changes

	public function inserted(parent:Node, node:Node) {
		if (node.nodeType == Node.ELEMENT_NODE) {
			hasSubtrees = true;
			subtrees.set(cast node, true);
		}
		structure(parent, node, node.previousSibling, node.nextSibling);
	}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>) {
		if (node.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast node;
			if (hasSelf) self.remove(el);
			if (hasSubtrees) subtrees.remove(el);
			// (what it was the first of: the next ones')
			if (pending) {
				var l = laters.get(el);
				if (l != null) {
					laters.remove(el);
					var s = element(next, true);
					if (s != null) later(s).join(l);
				}
			}
		}
		structure(parent, node, previous, next);
	}

	public function attributeChanged(el:Element, namespace:Null<String>, localName:String, old:Null<String>, value:Null<String>) {
		// (any attribute: its own style at least, for presentational hints and the style attribute)
		var f = CssInvalidation.SELF;
		if (namespace == null && localName == "class") f |= classes(el, old, value) else if (namespace == null && localName == "id") {
			if (old != null) f |= sets.forId(old, el, old);
			if (value != null) f |= sets.forId(value, el, old);
		}
		f |= sets.forAttribute(localName, el);
		if (Node.shadows != null && namespace == null && (localName == "slot" || localName == "name" || localName == "exportparts")) f |= CssInvalidation.SUBTREE;
		apply(el, f);
	}

	public function dataChanged(node:CharacterData) {
		var p = node.parentNode;
		if (p != null && p.nodeType == Node.ELEMENT_NODE) apply(cast p, sets.forContent(cast p, node));
	}

	public function stateChanged(el:Element, old:Int, value:Int)
		apply(el, sets.forState(old ^ value, el));

	// (what it holds too: slotted nodes inherit through their slots)
	public function shadowChanged(host:Element) {
		hasSubtrees = true;
		subtrees.set(host, true);
	}

	// (a child list changed: the parent's :empty, its children's places, what is beside the child, what asks :has()
	// of it; not a detached tree's, a fragment's children taken out as it is inserted)
	function structure(parent:Node, child:Node, previous:Null<Node>, next:Null<Node>) {
		if (all || !parent.isConnected) return;
		var f = sets.forChild(parent, child);
		if (parent.nodeType == Node.ELEMENT_NODE) {
			if (f != 0) apply(cast parent, f);
			if (child.nodeType == Node.ELEMENT_NODE && !all) siblings(cast parent, cast child, element(previous, false), element(next, true));
			return;
		}
		if (f & CssInvalidation.DOCUMENT != 0) all = true else {
			// (a shadow root's child: what counts it is in its tree or is its host, not the document a control is added to;
			// a document has one)
			var host = Node.shadows != null ? Slots.hostOf(parent) : null;
			if (host != null && (f != 0 || child.nodeType == Node.ELEMENT_NODE)) {
				hasSubtrees = true;
				subtrees.set(host, true);
			}
		}
		forget();
	}

	// (a child put or taken between two: the one that was first, last or after it, as a change of its place; those
	// after by what the child is, and by those before that were next to them)
	function siblings(parent:Element, child:Element, before:Null<Element>, after:Null<Element>) {
		if (after != null) {
			if (before == null) place(CssInvalidation.FIRST, after);
			if (sets.counts(CssInvalidation.NTH) || sets.counts(CssInvalidation.NTH_TYPE)) later(after).counts = true;
			var sf = sets.forSide(child, false);
			if (sf != 0) {
				beside(after, sf, sets.found);
				forget();
			}
			var b = before;
			for (_ in 0...sets.hops) {
				if (b == null) break;
				var bf = sets.forSide(b, true);
				if (bf != 0) {
					beside(after, bf, sets.found);
					forget();
				}
				b = b.previousElementSibling;
			}
		} else if (before != null) place(CssInvalidation.LAST, before);
		if (before != null && (sets.counts(CssInvalidation.NTH_LAST) || sets.counts(CssInvalidation.NTH_LAST_TYPE))) {
			counted.set(parent, true);
			pending = true;
		}
		if (sets.counts(CssInvalidation.FIRST_TYPE) || sets.counts(CssInvalidation.LAST_TYPE)) {
			before = like(before, child, false);
			// (none after, where one before is last)
			after = like(after, child, true);
			if (before == null && after != null) place(CssInvalidation.FIRST_TYPE, after);
			if (after == null && before != null) place(CssInvalidation.LAST_TYPE, before);
		}
	}

	function place(kind:Int, el:Element)
		if (sets.counts(kind)) apply(el, sets.forPlace(kind, el));

	// (el or the nearest past it of child's type)
	static function like(el:Null<Element>, child:Element, forward:Bool):Null<Element> {
		while (el != null && !CssMatcher.sameType(el, child)) el = forward ? el.nextElementSibling : el.previousElementSibling;
		return el;
	}

	static function element(n:Null<Node>, forward:Bool):Null<Element> {
		while (n != null && n.nodeType != Node.ELEMENT_NODE) n = forward ? n.nextSibling : n.previousSibling;
		return cast n;
	}

	function later(el:Element):Later {
		var l = laters.get(el);
		if (l == null) laters.set(el, l = new Later());
		pending = true;
		return l;
	}

	// (what the siblings' changes mark, a parent's children read once from the first of them)
	function settle() {
		if (!pending) return;
		pending = false;
		var from = new haxe.ds.ObjectMap<Node, Null<Element>>();
		for (el in laters.keys()) {
			var p = el.parentNode;
			if (p != null && p.isConnected) from.set(p, from.exists(p) ? element(p.firstChild, true) : el);
		}
		for (p in counted.keys()) if (p.isConnected) from.set(p, p.firstElementChild);
		for (p => first in from) if (!all) children(first, p.nodeType == Node.ELEMENT_NODE && counted.exists(cast p));
		laters.clear();
		counted.clear();
	}

	function children(first:Null<Element>, last:Bool) {
		var c = first, so = new Later();
		while (c != null && !all) {
			var l = laters.get(c);
			if (l != null) so.join(l);
			if (so.themselves != null && so.themselves.has(c)) {
				hasSelf = true;
				self.set(c, true);
			}
			if (so.inside != null && c.firstChild != null) part(c, so.inside);
			if (so.counts || last) {
				var f = 0;
				if (so.counts) f = sets.forPlace(CssInvalidation.NTH, c) | sets.forPlace(CssInvalidation.NTH_TYPE, c);
				if (last) f |= sets.forPlace(CssInvalidation.NTH_LAST, c) | sets.forPlace(CssInvalidation.NTH_LAST_TYPE, c);
				if (f != 0) {
					so.add(f, sets.found);
					spread(c, f & ~(CssInvalidation.LATER | CssInvalidation.LATER_IN), sets.found);
				}
				forget();
			}
			c = c.nextElementSibling;
		}
	}

	inline function forget() {
		sets.found.clear();
		sets.ups.resize(0);
	}

	// (the classes in one of old and new, not both: their flags)
	function classes(el:Element, old:Null<String>, value:Null<String>):Int {
		var a = split(old), b = split(value), f = 0;
		for (c in a)
			if (!b.contains(c)) f |= sets.forClass(c, el, old);
		for (c in b)
			if (!a.contains(c)) f |= sets.forClass(c, el, old);
		return f;
	}

	// (a class list's classes, split at ASCII whitespace without a regular expression: none linked)
	static function split(s:Null<String>):Array<String> {
		var out = [];
		if (s == null) return out;
		var start = -1;
		for (k in 0...s.length + 1) {
			var c = k < s.length ? StringTools.fastCodeAt(s, k) : 32;
			var space = c == 32 || c == 9 || c == 10 || c == 12 || c == 13;
			if (space && start >= 0) {
				out.push(s.substring(start, k));
				start = -1;
			} else if (!space && start < 0) start = k;
		}
		return out;
	}

	// (what is in el that reach has)
	function part(el:Element, reach:CssReach) {
		if (reach.all) {
			hasSubtrees = true;
			subtrees.set(el, true);
			return;
		}
		var r = parts.get(el);
		if (r == null) parts.set(el, reach.copy()) else r.join(reach);
	}

	function apply(el:Element, f:Int) {
		if (f != 0 && !all) {
			spread(el, f, sets.found);
			if (f & CssInvalidation.UP != 0 && !all) for (u in sets.ups.copy()) above(el, u);
		}
		forget();
	}

	// (what a :has() read in or of el changed: each element its compound may be, el's parent and up (a child inserted
	// into el: el too), or their earlier siblings; out of a shadow tree too)
	function above(el:Element, u:CssUp) {
		var n:Null<Node> = el;
		while (n != null && !all) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if (u.allows(e)) spread(e, u.f, u.reach);
				if (u.siblings) {
					var s = e.previousElementSibling;
					while (s != null) {
						if (u.allows(s)) spread(s, u.f, u.reach);
						s = s.previousElementSibling;
					}
					// (a child inserted into el: el's children)
					if (e == el) {
						s = el.firstElementChild;
						while (s != null) {
							if (u.allows(s)) spread(s, u.f, u.reach);
							s = s.nextElementSibling;
						}
					}
				}
			}
			n = Node.shadows == null ? n.parentNode : @:privateAccess n.shadowIncludingParent();
		}
	}

	function spread(el:Element, f:Int, found:CssFound) {
		if (f & CssInvalidation.DOCUMENT != 0) {
			all = true;
			return;
		}
		if (f & CssInvalidation.HOST != 0 && Node.shadows != null && Slots.shadowOf(el) != null) {
			hasSelf = true;
			self.set(el, true);
			part(el, found.inside);
		}
		if (f & CssInvalidation.SELF != 0) {
			hasSelf = true;
			self.set(el, true);
		}
		if (f & CssInvalidation.SUBTREE != 0) if (found.inside.empty) {
			hasSubtrees = true;
			subtrees.set(el, true);
		} else part(el, found.inside);
		if (f & CssInvalidation.SIBLINGS != 0) {
			var p = el.parentElement, host = p != null || Node.shadows == null || el.parentNode == null ? null : Slots.hostOf(el.parentNode);
			if (p != null) part(p, found.around) else if (host != null) {
				hasSubtrees = true;
				subtrees.set(host, true);
			} else all = true;
		}
		beside(el.nextElementSibling, f, found);
	}

	// (what reaches the siblings from after on)
	function beside(after:Null<Element>, f:Int, found:CssFound) {
		if (f & CssInvalidation.DOCUMENT != 0) all = true;
		if (after == null) return;
		if (f & (CssInvalidation.NEXT | CssInvalidation.NEXT_IN) != 0) {
			var s = after;
			for (_ in 0...found.far) {
				if (found.next.has(s)) {
					hasSelf = true;
					self.set(s, true);
				}
				if (!found.nextIn.empty && s.firstChild != null) part(s, found.nextIn);
				s = s.nextElementSibling;
				if (s == null) break;
			}
		}
		if (f & (CssInvalidation.LATER | CssInvalidation.LATER_IN) != 0) later(after).add(f, found);
		if (f & CssInvalidation.SIBLINGS != 0 && after.parentElement != null) part(after.parentElement, found.around);
	}

	function next(n:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != null) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}
}

// (what changes before a sibling reach of it and those after: themselves, what is in them, their counts)
private class Later {
	public var themselves:Null<CssReach> = null;
	public var inside:Null<CssReach> = null;
	public var counts = false;

	public function new() {}

	public function add(f:Int, found:CssFound) {
		if (f & CssInvalidation.LATER != 0) themselves = both(themselves, found.later);
		if (f & CssInvalidation.LATER_IN != 0) inside = both(inside, found.laterIn);
	}

	public function join(l:Later) {
		themselves = both(themselves, l.themselves);
		inside = both(inside, l.inside);
		counts = counts || l.counts;
	}

	static function both(a:Null<CssReach>, b:Null<CssReach>):Null<CssReach> {
		if (b == null || b.empty) return a;
		if (a == null) return b.copy();
		a.join(b);
		return a;
	}
}
