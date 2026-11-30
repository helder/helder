package helder.ui.box;

import helder.dom.Element;
import helder.dom.Node as DomNode;
import helder.ui.access.AccessNode;
import helder.ui.access.AccessTree;
import helder.ui.access.HtmlAccess;
import helder.ui.access.HtmlRoles;
import helder.ui.access.Role;

// A document's accessibility tree as its DocumentNode's parts (Node.accessParts):
// each element HtmlAccess gives a role the tree has (generic and presentational
// ones only group: their content goes to the nearest above), its name,
// states from ARIA and HTML, its box in the window; the text not part of a
// name a Label. Ids stay an element's while it lives.
class DocumentAccess {
	final node:DocumentNode;
	final ids = new haxe.ds.ObjectMap<DomNode, Int>();
	final elements = new Map<Int, Element>();
	var access:Null<HtmlAccess> = null;

	public function new(node:DocumentNode)
		this.node = node;

	// the element of a part's id (null: none)
	public function element(id:Int):Null<Element>
		return elements.get(id);

	public function idOf(n:DomNode):Int {
		var id = ids.get(n);
		if (id == null) {
			ids.set(n, id = AccessTree.newId());
			if (n.nodeType == DomNode.ELEMENT_NODE) elements.set(id, cast n);
		}
		return id;
	}

	public function parts():Null<Array<AccessNode>> {
		var view = node.view, body = view.document.body;
		if (view.styles == null || body == null) return null;
		access = new HtmlAccess(new helder.ui.access.CssLook(view.styles));
		var out:Array<AccessNode> = [];
		var top:Array<Int> = [];
		walk(body, top, out, false);
		return out;
	}

	// (n's parts under the list its parent's children are, in tree order)
	function walk(n:DomNode, siblings:Array<Int>, out:Array<AccessNode>, inName:Bool) {
		if (n.nodeType == DomNode.TEXT_NODE) {
			if (inName) return;
			var t = HtmlAccess.flat((cast n : helder.dom.Text).data);
			if (t == "" || node.view.boxesOf(n).length == 0) return;
			var a = place({id: idOf(n), role: Label, name: t}, n);
			siblings.push(a.id);
			out.push(a);
			return;
		}
		if (n.nodeType != DomNode.ELEMENT_NODE) return;
		var el:Element = cast n;
		if (access.hidden(el)) return;
		var aria = access.role(el), role = HtmlRoles.roleOf(aria, el);
		var focusable = HtmlRoles.takesFocus(el);
		if (role == null && focusable) role = Group;
		var here = siblings;
		if (role != null) {
			var a:AccessNode = {id: idOf(el), role: role, name: access.name(el), focusable: focusable};
			var d = access.description(el);
			if (d != "") a.description = d;
			HtmlRoles.states(el, aria, a);
			place(a, el);
			siblings.push(a.id);
			out.push(a);
			here = a.children;
		}
		var named = inName || role != null && named(aria);
		var c = el.firstChild;
		while (c != null) {
			walk(c, here, out, named);
			c = c.nextSibling;
		}
	}

	// (the roles whose name is their content: their text no Label of its own)
	static function named(aria:String):Bool
		return switch aria {
			case "button" | "link" | "heading" | "option" | "tab" | "menuitem" | "menuitemcheckbox" | "menuitemradio" | "treeitem" | "checkbox"
				| "radio" | "switch" | "cell" | "gridcell" | "columnheader" | "rowheader" | "tooltip":
				true;
			case _: false;
		}

	// (its first box's place in the window)
	function place(a:AccessNode, n:DomNode):AccessNode {
		var view = node.view, boxes = view.boxesOf(n);
		if (boxes.length == 0) return a;
		var f = view.fragmentOf(boxes[0]);
		if (f < 0) return a;
		var p = view.fragments.absolute(f), at = node.windowBounds();
		// (moved by the scroll containers around it)
		var sx = 0.0, sy = 0.0, up = boxes[0].parent;
		while (up != null) {
			if (up.style.scrolls) {
				var o = view.scrolls.get(Box.scrollKey(up));
				if (o != null) {
					sx += o[0];
					sy += o[1];
				}
			}
			up = up.parent;
		}
		a.x = at.x + p.x - sx;
		a.y = at.y + p.y - sy;
		a.scrolls = boxes[0].style.scrolls;
		a.width = view.fragments.width(f);
		a.height = view.fragments.height(f);
		return a;
	}
}
