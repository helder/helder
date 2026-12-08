package helder.engine.css;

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
	// (an element's subtree, its children: those of them a reach has)
	final parts = new Map<Element, CssReach>();
	final children = new Map<Element, Bool>();
	var all = false;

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
	public function mark(el:Element)
		self.set(el, true);

	// whether el may need its style made again
	public function isMarked(el:Element):Bool {
		if (all || self.exists(el)) return true;
		var n:Null<Node> = el, p = el.parentElement;
		if (p != null && children.exists(p) && sets.near.has(el)) return true;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				if (subtrees.exists(cast n)) return true;
				var r = parts.get(cast n);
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
		if (all) return marked();
		var out = [], seen = new haxe.ds.ObjectMap<Element, Bool>();
		// Collect subtrees first so overlapping nested roots skip already-visited subtrees in O(1).
		for (root in subtrees.keys()) if (root.isConnected && !seen.exists(root)) collectSubtree(root, seen, out);
		for (el in self.keys()) if (el.isConnected && !seen.exists(el)) {
			seen.set(el, true);
			out.push(el);
		}
		for (root => reach in parts) if (root.isConnected && !subtrees.exists(root)) collectSubtree(root, seen, out, reach);
		for (root in children.keys()) if (root.isConnected) {
			var c = root.firstElementChild;
			while (c != null) {
				if (!seen.exists(c) && sets.near.has(c)) {
					seen.set(c, true);
					out.push(c);
				}
				c = c.nextElementSibling;
			}
		}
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
				if ((reach == null || reach.has(el)) && !seen.exists(el)) {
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
		return all || self.keys().hasNext() || subtrees.keys().hasNext() || parts.keys().hasNext() || children.keys().hasNext();

	// whether only individual elements (`self`) are marked (no subtrees/parts/children/all)
	public inline function onlySelf():Bool
		return !all && !subtrees.keys().hasNext() && !parts.keys().hasNext() && !children.keys().hasNext();

	// whether any stylesheet selector queries the `style` attribute directly (e.g. `[style*=...]`)
	public inline function watchesStyle():Bool
		return @:privateAccess sets.attributes.exists("style");

	public function clear() {
		self.clear();
		subtrees.clear();
		parts.clear();
		children.clear();
		all = false;
	}

	// ---- the document's changes

	public function inserted(parent:Node, node:Node) {
		if (node.nodeType == Node.ELEMENT_NODE) subtrees.set(cast node, true);
		structure(parent, node);
	}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>) {
		if (node.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast node;
			self.remove(el);
			subtrees.remove(el);
		}
		structure(parent, node);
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
		if (p != null && p.nodeType == Node.ELEMENT_NODE) apply(cast p, sets.forText(cast p));
	}

	public function stateChanged(el:Element, old:Int, value:Int)
		apply(el, sets.forState(old ^ value, el));

	// (what it holds too: slotted nodes inherit through their slots)
	public function shadowChanged(host:Element)
		subtrees.set(host, true);

	// (a child list changed: the parent's :empty, its children's sibling counts, what asks :has() of it; not a
	// detached tree's, a fragment's children taken out as it is inserted)
	function structure(parent:Node, child:Node) {
		if (all || !parent.isConnected) return;
		var f = sets.forChild(parent, child);
		if (child.nodeType == Node.ELEMENT_NODE && f & CssInvalidation.DOCUMENT == 0) {
			if (parent.nodeType == Node.ELEMENT_NODE) {
				if (!sets.near.empty) children.set(cast parent, true);
				if (!sets.deep.empty) part(cast parent, sets.deep);
			} else if (!sets.near.empty || !sets.deep.empty) f |= CssInvalidation.SUBTREE;
		}
		if (f == 0) return;
		if (parent.nodeType == Node.ELEMENT_NODE) {
			apply(cast parent, f);
		} else if (f & CssInvalidation.DOCUMENT != 0) {
			all = true;
		} else {
			// (a shadow root's child: what counts it is in its tree or is its host, not the document a control is added to)
			var host = Node.shadows != null ? Slots.hostOf(parent) : null;
			if (host != null) subtrees.set(host, true) else if (f & CssInvalidation.SUBTREE != 0) all = true;
		}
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

	// (what in el's subtree, itself with it, reach has)
	function part(el:Element, reach:CssReach) {
		if (reach.all) {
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
		sets.found.clear();
		sets.ups.resize(0);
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

	function spread(el:Element, f:Int, reach:CssReach) {
		if (f & CssInvalidation.DOCUMENT != 0) {
			all = true;
			return;
		}
		if (f & CssInvalidation.HOST != 0 && Node.shadows != null && Slots.shadowOf(el) != null) {
			self.set(el, true);
			part(el, reach);
		}
		if (f & CssInvalidation.SELF != 0) self.set(el, true);
		if (f & CssInvalidation.SUBTREE != 0) if (reach.empty) subtrees.set(el, true) else part(el, reach);
		if (f & CssInvalidation.SIBLINGS != 0) {
			var p = el.parentElement, host = p != null || Node.shadows == null || el.parentNode == null ? null : Slots.hostOf(el.parentNode);
			if (p != null) part(p, reach) else if (host != null) subtrees.set(host, true) else all = true;
			return;
		}
		if (f & CssInvalidation.LATER != 0) {
			var s = el.nextElementSibling;
			while (s != null) {
				part(s, reach);
				s = s.nextElementSibling;
			}
		} else if (f & CssInvalidation.NEXT != 0) {
			var s = el.nextElementSibling;
			if (s != null) part(s, reach);
		}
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
