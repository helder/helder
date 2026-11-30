package helder.ui.box;

import helder.dom.Element;
import helder.dom.Node as DomNode;
import helder.ui.access.AccessNode;
import helder.ui.access.AccessTree;
import helder.ui.access.HtmlAccess;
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
			var t = StringTools.trim(~/\s+/g.replace((cast n : helder.dom.Text).data, " "));
			if (t == "" || node.view.boxesOf(n).length == 0) return;
			var a = place({id: idOf(n), role: Label, name: t}, n);
			siblings.push(a.id);
			out.push(a);
			return;
		}
		if (n.nodeType != DomNode.ELEMENT_NODE) return;
		var el:Element = cast n;
		if (access.hidden(el)) return;
		var aria = access.role(el), role = roleOf(aria, el);
		var focusable = takesFocus(el);
		if (role == null && focusable) role = Group;
		var here = siblings;
		if (role != null) {
			var a:AccessNode = {id: idOf(el), role: role, name: access.name(el), focusable: focusable};
			var d = access.description(el);
			if (d != "") a.description = d;
			states(el, aria, a);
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

	// ARIA's role as the tree's (null: it only groups)
	static function roleOf(aria:String, el:Element):Null<Role>
		return switch aria {
			case "button": Button;
			case "checkbox": CheckBox;
			case "switch": Switch;
			case "radiogroup": RadioGroup;
			case "radio": RadioButton;
			case "slider" | "scrollbar": Slider;
			case "progressbar" | "meter": ProgressIndicator;
			case "textbox" | "searchbox": el.localName == "textarea" || el.getAttribute("aria-multiline") == "true" ? MultilineTextInput : TextInput;
			case "image" | "img" | "graphics-document": Image;
			case "tablist": TabList;
			case "tab": Tab;
			case "tabpanel": TabPanel;
			case "list": List;
			case "listitem": ListItem;
			case "heading": Heading;
			case "link": Link;
			case "dialog": Dialog;
			case "alertdialog": AlertDialog;
			case "menu": Menu;
			case "menuitem": MenuItem;
			case "menuitemcheckbox": MenuItemCheckBox;
			case "menuitemradio": MenuItemRadio;
			case "listbox": ListBox;
			case "option": ListBoxOption;
			case "combobox": ComboBox;
			case "tooltip": Tooltip;
			case "table" | "grid" | "treegrid": Table;
			case "row": Row;
			case "cell" | "gridcell" | "rowheader": Cell;
			case "columnheader": ColumnHeader;
			case "tree": Tree;
			case "treeitem": TreeItem;
			case "separator": Separator;
			case "spinbutton": SpinButton;
			case "menubar": MenuBar;
			case "toolbar": Toolbar;
			case "navigation": Navigation;
			case "main": Main;
			case "banner": Banner;
			case "contentinfo": ContentInfo;
			case "complementary": Complementary;
			case "region": Region;
			case "form": Form;
			case "article": Article;
			case "group" | "figure" | "blockquote" | "search" | "status" | "alert" | "log" | "note" | "document" | "application" | "feed": Group;
			case _: null;
		}

	static function takesFocus(el:Element):Bool {
		if (el.hasAttribute("tabindex")) return (Std.parseInt(el.getAttribute("tabindex")) ?? 0) >= 0;
		return switch el.localName {
			case "a": el.hasAttribute("href");
			case "button" | "select" | "textarea" | "summary": !el.hasAttribute("disabled");
			case "input": el.getAttribute("type") != "hidden" && !el.hasAttribute("disabled");
			case _: false;
		}
	}

	// (ARIA's states, else HTML's own)
	static function states(el:Element, aria:String, a:AccessNode) {
		function flag(n:String):Null<Bool> {
			var v = el.getAttribute(n);
			return v == null ? null : v == "true" ? true : v == "false" ? false : null;
		}
		var checked = el.getAttribute("aria-checked") ?? el.getAttribute("aria-pressed");
		if (checked == "mixed") {
			a.checked = false;
			a.mixed = true;
		} else if (checked != null) a.checked = checked == "true";
		else if (el.localName == "input" && (aria == "checkbox" || aria == "radio" || aria == "switch")) a.checked = el.hasAttribute("checked");
		a.selected = flag("aria-selected");
		a.expanded = flag("aria-expanded") ?? (el.localName == "details" ? el.hasAttribute("open") : null);
		a.disabled = flag("aria-disabled") == true || el.hasAttribute("disabled");
		a.required = flag("aria-required") == true || el.hasAttribute("required");
		a.invalid = flag("aria-invalid") == true;
		a.modal = flag("aria-modal") == true;
		var level = el.getAttribute("aria-level");
		if (level != null) a.level = Std.parseInt(level);
		else if (aria == "heading" && el.localName.length == 2 && el.localName.charAt(0) == "h") a.level = Std.parseInt(el.localName.substr(1));
		for (k in ["now", "min", "max"]) {
			var v = el.getAttribute('aria-value$k') ?? (el.localName == "input" || el.localName == "progress" || el.localName == "meter"
				? el.getAttribute(k == "now" ? "value" : k) : null);
			if (v == null) continue;
			var f = Std.parseFloat(v);
			if (Math.isNaN(f)) continue;
			switch k {
				case "now": a.valueNow = f;
				case "min": a.valueMin = f;
				case _: a.valueMax = f;
			}
		}
		a.valueText = el.getAttribute("aria-valuetext");
		if (aria == "textbox" || aria == "searchbox" || aria == "combobox")
			a.value = el.localName == "textarea" ? el.textContent ?? "" : el.getAttribute("value");
		if (el.localName == "a" && el.hasAttribute("href")) a.href = el.getAttribute("href");
		var id = el.getAttribute("id");
		if (id != null && id != "") a.identifier = id;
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
