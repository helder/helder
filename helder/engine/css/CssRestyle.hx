package helder.engine.css;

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

	// el to style again, whatever changed (what moves on the clock asks)
	public function mark(el:Element)
		self.set(el, true);

	// whether el may need its style made again
	public function isMarked(el:Element):Bool {
		if (all || self.exists(el)) return true;
		var n:Null<Node> = el;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && subtrees.exists(cast n)) return true;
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
		for (el in self.keys()) if (!seen.exists(el)) {
			seen.set(el, true);
			out.push(el);
		}
		for (root in subtrees.keys()) collectSubtree(root, seen, out);
		return out;
	}

	// el and the elements in it, its shadow trees' too
	public static function collect(el:Element, out:Array<Element>)
		collectSubtree(el, new haxe.ds.ObjectMap(), out);

	static function collectSubtree(root:Node, seen:haxe.ds.ObjectMap<Element, Bool>, out:Array<Element>) {
		var n:Null<Node> = root;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (!seen.exists(el)) {
					seen.set(el, true);
					out.push(el);
				}
				if (Node.shadows != null) {
					var sr = Slots.shadowOf(el);
					if (sr != null && sr.firstChild != null) collectSubtree(sr, seen, out);
				}
			}
			n = n == root && n.firstChild == null ? null : within(n, root);
		}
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
		return all || self.keys().hasNext() || subtrees.keys().hasNext();

	public function clear() {
		self.clear();
		subtrees.clear();
		all = false;
	}

	// ---- the document's changes

	public function inserted(parent:Node, node:Node) {
		if (node.nodeType == Node.ELEMENT_NODE) subtrees.set(cast node, true);
		structure(parent, node);
	}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>)
		structure(parent, node);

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
		if (f == 0) return;
		if (parent.nodeType == Node.ELEMENT_NODE) apply(cast parent, f) else if (f & (CssInvalidation.SUBTREE | CssInvalidation.DOCUMENT) != 0) all = true;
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

	function apply(el:Element, f:Int) {
		if (f == 0 || all) return;
		if (f & CssInvalidation.DOCUMENT != 0) {
			all = true;
			return;
		}
		if (f & CssInvalidation.SELF != 0) self.set(el, true);
		if (f & CssInvalidation.SUBTREE != 0) subtrees.set(el, true);
		if (f & CssInvalidation.SIBLINGS != 0) {
			var p = el.parentElement;
			if (p != null) subtrees.set(p, true) else all = true;
			return;
		}
		if (f & CssInvalidation.LATER != 0) {
			var s = el.nextElementSibling;
			while (s != null) {
				subtrees.set(s, true);
				s = s.nextElementSibling;
			}
		} else if (f & CssInvalidation.NEXT != 0) {
			var s = el.nextElementSibling;
			if (s != null) subtrees.set(s, true);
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
