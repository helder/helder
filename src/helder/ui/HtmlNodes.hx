package helder.ui;

import haxe.ds.ObjectMap;
import helder.dom.CharacterData;
import helder.dom.Document;
import helder.dom.DomObserver;
import helder.dom.Element;
import helder.dom.FocusEvent;
import helder.dom.Node as DomNode;
import helder.ui.access.AccessNode;
import helder.ui.access.HtmlAccess;
import helder.ui.access.HtmlRoles;
import helder.ui.access.Semantics;
import helder.ui.box.DomInput;

// A window's document shown without a cascade: each element of its body a
// helder.ui node of its HtmlStyles, kept in step as the document changes
// (its observer). An element whose content is all text and phrasing
// elements is one TextNode, its phrasing elements spans; any other a Node,
// its text TextNodes. Input comes back as DOM events at the element under
// it; its semantics are HTML's (HtmlAccess, HtmlRoles). Layout, paint and
// damage are the nodes', per element.
class HtmlNodes implements DomObserver {
	public final node:Node;
	final doc:Document;
	final nodes = new ObjectMap<DomNode, Node>();
	final elements = new ObjectMap<Node, Element>();
	final access = new HtmlAccess();
	var hoverChain:Array<Element> = [];

	public function new(doc:Document) {
		this.doc = doc;
		node = new Node("document");
		// (HTML's canvas and initial text: white, black, a serif at 16px)
		node.style = Style.of({display: Block, flexShrink: 0, flexGrow: 1, background: 0xFFFFFFFF, color: 0xFF000000, fontFamily: "serif", fontSize: 16});
		doc.observer = this;
		if (doc.body != null) node.append(build(doc.body));
		listen();
	}

	// ---- the mirror

	static final PHRASING = [
		"span", "a", "b", "i", "em", "strong", "code", "small", "label", "abbr", "q", "s", "u", "mark", "sub", "sup", "kbd", "var", "cite",
		"time", "br", "bdi", "bdo", "data", "del", "ins", "samp", "dfn"
	];

	static final UNSHOWN = ["head", "script", "style", "template", "title", "meta", "link", "noscript"];

	// (shown in a line of text: a text, a phrasing element not given a display, holding only such)
	function phrasing(n:DomNode):Bool
		return switch n.nodeType {
			case DomNode.TEXT_NODE | DomNode.COMMENT_NODE: true;
			case DomNode.ELEMENT_NODE:
				var el:Element = cast n;
				PHRASING.contains(el.localName) && HtmlStyles.of(el).props.display == null && flows(el);
			case _: false;
		}

	// (its content a line of text: some, all phrasing; a flex or grid
	// container's elements each an item)
	function flows(el:Element):Bool {
		var c = el.firstChild, any = false, elements = false;
		while (c != null) {
			if (!phrasing(c)) return false;
			if (c.nodeType != DomNode.COMMENT_NODE) any = true;
			if (c.nodeType == DomNode.ELEMENT_NODE) elements = true;
			c = c.nextSibling;
		}
		if (!any) return false;
		var d = HtmlStyles.of(el).props.display;
		return !elements || (d != Flex && d != Grid);
	}

	static function blank(s:String):Bool
		return StringTools.trim(s) == "";

	function build(n:DomNode):Null<Node> {
		if (n.nodeType == DomNode.TEXT_NODE) {
			var data = (cast n : CharacterData).data;
			if (blank(data)) return null;
			return mirror(n, new TextNode(data, "#text"));
		}
		if (n.nodeType != DomNode.ELEMENT_NODE) return null;
		var el:Element = cast n;
		if (UNSHOWN.contains(el.localName)) return null;
		if (flows(el)) {
			var t = new TextNode("", el.localName);
			shown(el, t);
			var c = el.firstChild;
			while (c != null) {
				var s = span(c);
				if (s != null) t.append(s);
				c = c.nextSibling;
			}
			return t;
		}
		var m = new Node(el.localName);
		shown(el, m);
		var c = el.firstChild;
		while (c != null) {
			var b = build(c);
			if (b != null) m.append(b);
			c = c.nextSibling;
		}
		return m;
	}

	// (a phrasing node in a line of text: a span)
	function span(n:DomNode):Null<Node> {
		if (n.nodeType == DomNode.TEXT_NODE) return mirror(n, new TextNode((cast n : CharacterData).data, "#text"));
		if (n.nodeType != DomNode.ELEMENT_NODE) return null;
		var el:Element = cast n;
		if (el.localName == "br") return mirror(n, new TextNode("\n", "br"));
		var t = new TextNode("", el.localName);
		shown(el, t);
		var c = el.firstChild;
		while (c != null) {
			var s = span(c);
			if (s != null) t.append(s);
			c = c.nextSibling;
		}
		return t;
	}

	inline function mirror(n:DomNode, m:Node):Node {
		nodes.set(n, m);
		return m;
	}

	function shown(el:Element, m:Node) {
		mirror(el, m);
		elements.set(m, el);
		m.style = HtmlStyles.of(el);
		describe(el, m);
	}

	function forget(n:DomNode) {
		var m = nodes.get(n);
		if (m != null) {
			nodes.remove(n);
			elements.remove(m);
		}
		var c = n.firstChild;
		while (c != null) {
			forget(c);
			c = c.nextSibling;
		}
	}

	// (el's nodes made again, in place)
	function rebuild(el:Element) {
		var m = nodes.get(el);
		if (m == null || m.parent == null) return;
		var p = m.parent, i = p.indexOf(m);
		forget(el);
		p.remove(m);
		var b = Std.isOfType(p, TextNode) ? span(el) : build(el);
		if (b != null) p.insert(b, i);
	}

	// (n's place among its parent's nodes: before the next sibling's shown)
	function place(n:DomNode, parent:Node):Int {
		var s = n.nextSibling;
		while (s != null) {
			var m = nodes.get(s);
			if (m != null && m.parent == parent) return parent.indexOf(m);
			s = s.nextSibling;
		}
		return parent.children.length;
	}

	// (a node that, in its parent, makes no line of text)
	function block(n:DomNode):Bool
		return n.nodeType == DomNode.ELEMENT_NODE && !PHRASING.contains((cast n : Element).localName);

	public function inserted(parent:DomNode, n:DomNode) {
		var pm = nodes.get(parent);
		if (pm == null || parent.nodeType != DomNode.ELEMENT_NODE) return;
		var el:Element = cast parent;
		if (Std.isOfType(pm, TextNode) || !block(n) && flows(el)) {
			rebuild(el);
			return;
		}
		var b = build(n);
		if (b != null) pm.insert(b, place(n, pm));
	}

	public function removed(parent:DomNode, n:DomNode, previous:Null<DomNode>, next:Null<DomNode>) {
		var pm = nodes.get(parent);
		if (pm == null || parent.nodeType != DomNode.ELEMENT_NODE) return;
		var m = nodes.get(n);
		forget(n);
		if (Std.isOfType(pm, TextNode) || block(n) && flows(cast parent)) {
			rebuild(cast parent);
			return;
		}
		if (m != null && m.parent != null) m.parent.remove(m);
	}

	public function attributeChanged(el:Element, namespace:Null<String>, name:String, old:Null<String>, value:Null<String>) {
		var m = nodes.get(el);
		if (m == null) return;
		if (name == "class" || name == "style" || name == "hidden") {
			var was = m.style.props.display;
			m.style = HtmlStyles.of(el);
			// (a display given or taken: a phrasing element in a line of text or
			// not, an element's content one or not)
			if (m.style.props.display != was) {
				var p = el.parentElement;
				if (PHRASING.contains(el.localName) && p != null) rebuild(p) else if (Std.isOfType(m, TextNode) != flows(el)) rebuild(el);
			}
		}
		describe(el, m);
	}

	public function dataChanged(n:CharacterData) {
		var m = nodes.get(n);
		if (m != null) (cast m : TextNode).text = m.tag == "br" ? "\n" : n.data;
		else if (n.parentNode != null && nodes.exists(n.parentNode) && !blank(n.data)) rebuild(cast n.parentNode);
	}

	public function stateChanged(el:Element, old:Int, value:Int) {}

	// ---- semantics

	function describe(el:Element, m:Node) {
		m.focusable = HtmlRoles.takesFocus(el);
		var aria = access.role(el), role = HtmlRoles.roleOf(aria, el);
		if (role == null) {
			if (m.semantics != null) m.semantics = null;
			return;
		}
		var a:AccessNode = {id: 0, role: role};
		HtmlRoles.states(el, aria, a);
		var name = authored(el, "aria-labelledby", "aria-label") ?? (el.localName == "img" ? el.getAttribute("alt") : null);
		var d = authored(el, "aria-describedby", "aria-description") ?? el.getAttribute("title");
		m.semantics = {
			role: role,
			label: name,
			description: d,
			href: a.href,
			checked: a.checked,
			mixed: a.mixed,
			selected: a.selected,
			expanded: a.expanded,
			level: a.level,
			disabled: a.disabled,
			invalid: a.invalid,
			required: a.required,
			modal: a.modal,
			valueNow: a.valueNow,
			valueMin: a.valueMin,
			valueMax: a.valueMax,
			valueText: a.valueText,
			identifier: a.identifier
		};
	}

	// (an author's name or description: the elements referenced's text, else
	// the attribute's; one from content AccessTree's, from the nodes)
	function authored(el:Element, by:String, own:String):Null<String> {
		var ids = el.getAttribute(by);
		if (ids != null) {
			var parts = [for (id in ids.split(" ")) if (id != "") doc.getElementById(id)];
			var text = [for (p in parts) if (p != null) HtmlAccess.flat(p.textContent ?? "")].join(" ");
			if (text != "") return text;
		}
		var v = el.getAttribute(own);
		return v == null || StringTools.trim(v) == "" ? null : v;
	}

	// ---- input

	// (the element a node shows, else the nearest above)
	function elementOf(n:Null<Node>):Null<Element> {
		while (n != null) {
			var el = elements.get(n);
			if (el != null) return el;
			n = n.parent;
		}
		return doc.body;
	}

	function pointer(el:Null<Element>, kind:String, e:Event) {
		if (el == null) return;
		var ok = DomInput.fire(el, DomInput.pointer("pointer" + kind, e));
		if (!DomInput.fire(el, DomInput.pointer("mouse" + kind, e)) || !ok) e.preventDefault();
	}

	function listen() {
		node.onPointerDown = e -> pointer(elementOf(e.target), "down", e);
		node.onPointerUp = e -> pointer(elementOf(e.target), "up", e);
		node.onPointerMove = e -> {
			var el = elementOf(e.target);
			hover(el, e);
			pointer(el, "move", e);
		};
		node.onPointerLeave = e -> hover(null, e);
		node.onClick = e -> {
			var el = elementOf(e.target);
			if (el != null && !DomInput.fire(el, DomInput.pointer("click", e))) e.preventDefault();
		};
		node.onWheel = e -> {
			var el = elementOf(e.target);
			if (el != null && !DomInput.fire(el, DomInput.wheel(e))) {
				e.preventDefault();
				e.stop();
			}
		};
		node.onKeyDown = e -> {
			var el = elementOf(e.target);
			if (el != null && !DomInput.fire(el, DomInput.keyboard("keydown", e))) e.preventDefault();
		};
		node.onKeyUp = e -> {
			var el = elementOf(e.target);
			if (el != null && !DomInput.fire(el, DomInput.keyboard("keyup", e))) e.preventDefault();
		};
		node.onFocusIn = e -> {
			var el = elementOf(e.target);
			if (el == null) return;
			DomInput.fire(el, new FocusEvent("focus", {}));
			DomInput.fire(el, new FocusEvent("focusin", {bubbles: true}));
		};
		node.onFocusOut = e -> {
			var el = elementOf(e.target);
			if (el == null) return;
			DomInput.fire(el, new FocusEvent("blur", {}));
			DomInput.fire(el, new FocusEvent("focusout", {bubbles: true}));
		};
	}

	// (over, out, enter and leave as the element under the pointer changes)
	function hover(el:Null<Element>, e:Event) {
		var was = hoverChain.length > 0 ? hoverChain[0] : null;
		if (el == was) return;
		var chain = [];
		var n = el;
		while (n != null) {
			chain.push(n);
			n = n.parentElement;
		}
		if (was != null) {
			for (k in ["pointerout", "mouseout"]) DomInput.fire(was, DomInput.pointer(k, e, el));
			for (h in hoverChain) if (chain.indexOf(h) < 0) for (k in ["pointerleave", "mouseleave"]) DomInput.fire(h, DomInput.pointer(k, e, el));
		}
		if (el != null) {
			for (k in ["pointerover", "mouseover"]) DomInput.fire(el, DomInput.pointer(k, e, was));
			var i = chain.length;
			while (--i >= 0) if (hoverChain.indexOf(chain[i]) < 0) for (k in ["pointerenter", "mouseenter"]) DomInput.fire(chain[i], DomInput.pointer(k, e, was));
		}
		hoverChain = chain;
	}
}
