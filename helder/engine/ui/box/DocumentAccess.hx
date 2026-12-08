package helder.engine.ui.box;

import helder.engine.dom.Element;
import helder.engine.dom.Node as DomNode;
import helder.engine.ui.access.AccessNode;
import helder.engine.ui.access.AccessTree;
import helder.engine.ui.access.HtmlAccess;
import helder.engine.ui.access.HtmlRoles;
import helder.engine.ui.access.Role;

// A document's accessibility tree as its DocumentNode's parts (Node.accessParts):
// each element HtmlAccess gives a role the tree has (generic and presentational
// ones only group: their content goes to the nearest above), its name,
// states from ARIA and HTML, its box in the window; the text not part of a
// name a Label. Ids stay an element's while it lives.
class DocumentAccess {
	final view:DocumentView;
	// (where the document's origin is in the window: a DocumentNode's place, a Page's scroll)
	final origin:Void->{x:Float, y:Float};
	final ids = new haxe.ds.ObjectMap<DomNode, Int>();
	final elements = new Map<Int, Element>();
	var access:Null<HtmlAccess> = null;

	public function new(view:DocumentView, origin:Void->{x:Float, y:Float}) {
		this.view = view;
		this.origin = origin;
	}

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
		var body = view.document.body;
		if (view.styles == null || body == null) return null;
		access = new HtmlAccess(view.styles);
		var out:Array<AccessNode> = [];
		var top:Array<Int> = [];
		walk(body, top, out, false);
		return out;
	}

	// (n's parts under the list its parent's children are, in tree order)
	function walk(n:DomNode, siblings:Array<Int>, out:Array<AccessNode>, inName:Bool) {
		if (n.nodeType == DomNode.TEXT_NODE) {
			if (inName) return;
			var t = HtmlAccess.flat((cast n : helder.engine.dom.Text).data);
			if (t == "" || view.boxesOf(n).length == 0) return;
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
			var a:AccessNode = {id: idOf(el), role: role, name: names != null ? names.name(access, el) : light(el, aria), focusable: focusable};
			var d = names != null ? names.description(access, el) : authored(el, "aria-describedby", "aria-description") ?? el.getAttribute("title") ?? "";
			if (d != "") a.description = d;
			HtmlRoles.states(el, aria, a);
			place(a, el);
			siblings.push(a.id);
			out.push(a);
			here = a.children;
		}
		var named = inName || role != null && named(aria);
		if (DomNode.shadows == null) {
			var c = el.firstChild;
			while (c != null) {
				walk(c, here, out, named);
				c = c.nextSibling;
			}
		} else {
			helder.engine.dom.Slots.eachFlatChild(el, c -> walk(c, here, out, named));
		}
	}

	// (accname 1.2's names and descriptions: linked by a window styled by the cascade, useNames; a closed
	// world's light ones otherwise: an author's, an image's alt, the title, content for the roles named by it)
	static var names:Null<{name:(HtmlAccess, Element) -> String, description:(HtmlAccess, Element) -> String}> = null;

	public static function useNames()
		names ??= {name: (a, el) -> a.name(el), description: (a, el) -> a.description(el)};

	function light(el:Element, aria:String):String {
		var own = authored(el, "aria-labelledby", "aria-label");
		if (own != null) return own;
		if (el.localName == "img" || el.localName == "area") return el.getAttribute("alt") ?? "";
		if (named(aria)) return HtmlAccess.flat(el.textContent ?? "");
		return el.getAttribute("title") ?? "";
	}

	// (the elements referenced's text, else the attribute's; null: neither)
	function authored(el:Element, by:String, own:String):Null<String> {
		var ids = el.getAttribute(by);
		if (ids != null) {
			var text = [for (id in ids.split(" ")) if (id != "") {
				var r = el.ownerDocument.getElementById(id);
				if (r != null) HtmlAccess.flat(r.textContent ?? "");
			}].filter(t -> t != "").join(" ");
			if (text != "") return text;
		}
		var v = el.getAttribute(own);
		return v == null || StringTools.trim(v) == "" ? null : StringTools.trim(v);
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
		var boxes = view.boxesOf(n);
		if (boxes.length == 0) return a;
		var f = view.fragmentOf(boxes[0]);
		if (f < 0) return a;
		var p = view.fragments.absolute(f), at = origin();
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
