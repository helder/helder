package helder.engine.dom;

import helder.engine.dom.ShadowHooks.Slotting;

// The DOM's slots (4.2.2.3, 4.2.2.4): a shadow tree's slots given its
// host's children by name (or by assign(), a manual root's), each change
// a slotchange at the slot after the mutation observers' callbacks
// (MutationObserver.signal). Linked by use: attachShadow sets Node.shadows.
@:allow(helder.engine.dom)
class Slots implements ShadowHooks {
	static var instance:Null<Slots> = null;

	function new() {}

	static function use()
		if (Node.shadows == null) Node.shadows = instance = new Slots();

	public static inline function isSlot(n:Node):Bool
		return n.nodeType == Node.ELEMENT_NODE && (cast n : Element).localName == "slot" && (cast n : Element).namespaceURI == Namespaces.HTML;

	static inline function isSlottable(n:Node):Bool
		return n.nodeType == Node.ELEMENT_NODE || n.nodeType == Node.TEXT_NODE;

	static function data(n:Node):Slotting {
		var r = n.rare ?? (n.rare = new EventTarget.TargetRare());
		return r.slotting ?? (r.slotting = new Slotting());
	}

	static inline function peek(n:Node):Null<Slotting>
		return n.rare == null ? null : n.rare.slotting;

	public static inline function shadowOf(n:Node):Null<ShadowRoot>
		return n.nodeType == Node.ELEMENT_NODE && n.rare != null ? n.rare.shadow : null;

	// (the shadow root shown instead of n's children)
	public static inline function shown(n:Node):Null<ShadowRoot> {
		var s = shadowOf(n);
		return s == null || s.bare ? null : s;
	}

	public static function rootShadow(n:Node):Null<ShadowRoot> {
		if (Node.shadows == null || (n.nodeFlags & Node.FLAG_IN_SHADOW) == 0) return null;
		var r = n.root();
		return r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow ? cast r : null;
	}

	// if n is a ShadowRoot, returns its host Element; else null
	public static inline function hostOf(n:Node):Null<Element>
		return n.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast n : DocumentFragment).isShadow ? (cast n : DocumentFragment).host : null;

	// next node in tree order within root
	public static inline function nextIn(n:Node, root:Node):Null<Node>
		return Node.following(n, root);

	// the <slot> element n is assigned to (regardless of open/closed shadow mode)
	public static inline function assignedSlot(n:Node):Null<Element>
		return Node.shadows == null ? null : peek(n)?.slot;

	// shadow tree nesting depth (0 in light DOM / Document, 1 in top-level shadow root, etc.)
	public static function treeDepth(n:Node):Int {
		if (Node.shadows == null) return 0;
		var depth = 0;
		var r = n.root();
		while (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
			depth++;
			var h = (cast r : DocumentFragment).host;
			if (h == null) break;
			r = h.root();
		}
		return depth;
	}

	// flat-tree parent of n (fast path: n.parentNode when no shadow roots exist)
	public static function flatParent(n:Node):Null<Node> {
		if (Node.shadows == null) return n.parentNode;
		var p = n.parentNode;
		if (p == null) {
			if (n.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast n : DocumentFragment).isShadow) return (cast n : DocumentFragment).host;
			return null;
		}
		if (p.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast p : DocumentFragment).isShadow) return (cast p : DocumentFragment).host;
		if (shown(p) != null) return peek(n)?.slot;
		if (isSlot(p) && rootShadow(p) != null) {
			var a = peek(p)?.assigned;
			return a != null && a.length > 0 ? null : p;
		}
		return p;
	}

	public static inline function flatParentElement(n:Node):Null<Element> {
		var p = flatParent(n);
		return p != null && p.nodeType == Node.ELEMENT_NODE ? cast p : null;
	}

	// if el is a shadow-tree <slot> with assigned nodes, returns that array (no allocation); else null
	public static inline function flatSlotNodes(el:Element):Null<Array<Node>> {
		if (Node.shadows == null || !isSlot(el)) return null;
		var a = peek(el)?.assigned;
		return a != null && a.length > 0 && rootShadow(el) != null ? a : null;
	}

	// first flat child for nodes where flatSlotNodes(n) is null (shadow host -> shadowRoot.firstChild, else n.firstChild)
	public static inline function flatFirstChild(n:Node):Null<Node> {
		if (Node.shadows == null) return n.firstChild;
		var sr = shown(n);
		return sr != null ? sr.firstChild : n.firstChild;
	}

	// visit each direct flat child of n without allocating
	public static inline function eachFlatChild(n:Node, fn:Node->Void) {
		if (Node.shadows == null) {
			var c = n.firstChild;
			while (c != null) {
				fn(c);
				c = c.nextSibling;
			}
		} else {
			var slotted = n.nodeType == Node.ELEMENT_NODE ? flatSlotNodes(cast n) : null;
			if (slotted != null) {
				for (c in slotted) fn(c);
			} else {
				var c = flatFirstChild(n);
				while (c != null) {
					fn(c);
					c = c.nextSibling;
				}
			}
		}
	}

	// collect direct flat children of n
	public static function flatChildren(n:Node):Array<Node> {
		var out:Array<Node> = [];
		eachFlatChild(n, c -> out.push(c));
		return out;
	}

	// (a slot's name, a slottable's: their attribute's value, else "")
	static function name(e:Element, attr:String):String
		return e.getAttributeNS(null, attr) ?? "";

	// the slot a slottable is assigned to by its host's shadow root (open: none in a closed one)
	public static function find(s:Node, open = false):Null<Element> {
		var parent = s.parentNode;
		if (parent == null) return null;
		var shadow = shadowOf(parent);
		if (shadow == null || open && shadow.mode != "open") return null;
		if (shadow.slotAssignment == "manual") {
			var m = peek(s)?.manualSlot;
			return m != null && m.root() == shadow && peek(m).manual.contains(s) ? m : null;
		}
		var want = s.nodeType == Node.ELEMENT_NODE ? name(cast s, "slot") : "";
		var n = shadow.firstChild;
		while (n != null) {
			if (isSlot(n) && name(cast n, "name") == want) return cast n;
			n = Node.following(n, shadow);
		}
		return null;
	}

	// the slottables a slot is given
	static function slottables(slot:Element):Array<Node> {
		var shadow = rootShadow(slot);
		if (shadow == null) return [];
		var host = shadow.host;
		if (shadow.slotAssignment == "manual") return [for (n in peek(slot)?.manual ?? []) if (n.parentNode == host) n];
		var out = [], c = host.firstChild;
		while (c != null) {
			if (isSlottable(c) && find(c) == slot) out.push(c);
			c = c.nextSibling;
		}
		return out;
	}

	// a slot's assigned nodes, its slots' own in their place (flatten), its children where none
	public static function flattened(slot:Element):Array<Node> {
		if (rootShadow(slot) == null) return [];
		var list = assigned(slot);
		if (list.length == 0) {
			list = [];
			var c = slot.firstChild;
			while (c != null) {
				if (isSlottable(c)) list.push(c);
				c = c.nextSibling;
			}
		}
		var out = [];
		for (n in list) if (isSlot(n) && rootShadow(n) != null) for (m in flattened(cast n)) out.push(m) else out.push(n);
		return out;
	}

	public static function assigned(slot:Element):Array<Node>
		return peek(slot)?.assigned ?? [];

	// the slot's slottables found again: a change signalled
	static function assign(slot:Element) {
		var list = slottables(slot);
		var d = data(slot), was = d.assigned;
		var same = was.length == list.length;
		if (same) for (i in 0...list.length) if (was[i] != list[i]) {
			same = false;
			break;
		}
		if (same) return;
		MutationObserver.signal(slot);
		d.assigned = list;
		for (n in was) if (peek(n)?.slot == slot && !list.contains(n)) peek(n).slot = null;
		for (n in list) data(n).slot = slot;
		// (a slot taken out of its tree: the host of the nodes it had)
		var host = hostOf(slot.root());
		if (host == null) for (n in was) if (n.parentElement != null) host = n.parentElement;
		if (host != null) slot.doc.shadowChanged(host);
	}

	// every slot of root's tree assigned again
	static function assignTree(root:Node) {
		var n:Null<Node> = root;
		while (n != null) {
			if (isSlot(n)) assign(cast n);
			n = Node.following(n, root);
		}
	}

	static function assignSlot(s:Node) {
		var slot = find(s);
		if (slot != null) assign(slot);
	}

	static function hasSlot(node:Node):Bool {
		if ((node.nodeFlags & Node.FLAG_SLOT) == 0) return false;
		var n:Null<Node> = node;
		while (n != null) {
			if ((n.nodeFlags & Node.FLAG_SLOT) == 0) {
				n = Node.skip(n, node);
				continue;
			}
			if (isSlot(n)) return true;
			n = Node.following(n, node);
		}
		return false;
	}

	// HTMLSlotElement's assign(): a manual root's slot given these nodes
	public static function assignManually(slot:Element, nodes:Array<Node>) {
		var d = data(slot);
		for (n in d.manual) if (peek(n) != null) peek(n).manualSlot = null;
		var set:Array<Node> = [];
		var prevSlots:Array<Element> = [];
		for (n in nodes) {
			if (set.contains(n)) continue;
			var was = peek(n)?.manualSlot;
			if (was != null && was != slot) {
				peek(was).manual.remove(n);
				if (!prevSlots.contains(was)) prevSlots.push(was);
			}
			data(n).manualSlot = slot;
			set.push(n);
		}
		d.manual = set;
		var myRoot = slot.root();
		for (was in prevSlots) if (was.root() != myRoot) assign(was);
		assignTree(myRoot);
	}

	static function touchesStyle(node:Node, parent:Node):Bool {
		if (parent.nodeType == Node.ELEMENT_NODE && (cast parent : Element).localName == "style") return true;
		if ((node.nodeFlags & Node.FLAG_SHEET) == 0) return false;
		var n:Null<Node> = node;
		while (n != null) {
			if ((n.nodeFlags & Node.FLAG_SHEET) == 0) {
				n = Node.skip(n, node);
				continue;
			}
			if (n.nodeType == Node.ELEMENT_NODE) {
				var ln = (cast n : Element).localName;
				if (ln == "style" || ln == "link") return true;
			}
			n = Node.following(n, node);
		}
		return false;
	}

	public function inserted(node:Node, parent:Node) {
		var shadow = shadowOf(parent);
		if (shadow != null && isSlottable(node)) assignSlot(node);
		if (isSlot(parent) && assigned(cast parent).length == 0 && rootShadow(parent) != null) {
			MutationObserver.signal(cast parent);
			parent.doc.shadowChanged(hostOf(rootShadow(parent)));
		}
		var root = rootShadow(parent);
		if (root != null) {
			if (hasSlot(node)) assignTree(root);
			if (touchesStyle(node, parent)) root.sheetsChanged();
		}
	}

	public function removed(node:Node, parent:Node) {
		var f = parent.doc.focused;
		if (f != null && (node.nodeFlags & Node.FLAG_HOOKED) != 0 && Node.shadowIncludingAncestor(node, f)) parent.doc.moveFocus(null, false, false);
		var slot = peek(node)?.slot;
		if (slot != null) assign(slot);
		if (isSlot(parent) && assigned(cast parent).length == 0 && rootShadow(parent) != null) {
			MutationObserver.signal(cast parent);
			parent.doc.shadowChanged(hostOf(rootShadow(parent)));
		}
		if ((node.nodeFlags & Node.FLAG_SLOT) != 0 && hasSlot(node)) {
			assignTree(parent.root());
			assignTree(node);
		}
		var root = rootShadow(parent);
		if (root != null && touchesStyle(node, parent)) root.sheetsChanged();
	}

	public function attributeChanged(el:Element, name:String, namespace:Null<String>, old:Null<String>, value:Null<String>) {
		if (namespace != null || old == value || (old ?? "") == (value ?? "")) return;
		if (name == "name" && isSlot(el)) {
			assignTree(el.root());
		} else if (name == "slot") {
			var slot = peek(el)?.slot;
			if (slot != null) assign(slot);
			assignSlot(el);
		}
	}

	// (the parser's <template shadowrootmode>: its host's shadow root, declarative; null where the host has one or refuses)
	public static function declarative(host:Element, t:Tokenizer.Tag):Null<ShadowRoot> {
		if (host.shadow() != null) return null;
		try {
			var sa = t.attr("shadowrootslotassignment");
			var slotAssignment = sa != null && Names.lower(sa) == "manual" ? "manual" : "named";
			var s = host.attachShadow({mode: Names.lower(t.attr("shadowrootmode")), clonable: t.attr("shadowrootclonable") != null,
				serializable: t.attr("shadowrootserializable") != null, delegatesFocus: t.attr("shadowrootdelegatesfocus") != null,
				slotAssignment: slotAssignment});
			s.declarative = true;
			s.availableToElementInternals = true;
			return s;
		} catch (e:DOMException) {
			// (the template inserted as it is: HTML says the console may be told, not the page)
			return null;
		}
	}

	// (a clonable shadow root cloned with its host)
	public function cloned(from:Element, copy:Element, document:Document) {
		var shadow = shadowOf(from);
		if (shadow == null || !shadow.clonable || shadow.isUserAgent) return;
		var s = copy.attachShadow({mode: shadow.mode, delegatesFocus: shadow.delegatesFocus, slotAssignment: shadow.slotAssignment, clonable: true,
			serializable: shadow.serializable});
		s.declarative = shadow.declarative;
		var c = shadow.firstChild;
		while (c != null) {
			Node.clone(c, document, true, s);
			c = c.nextSibling;
		}
	}
}
