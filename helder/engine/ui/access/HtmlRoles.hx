package helder.engine.ui.access;

import helder.engine.dom.Element;

// An HTML element's role, focus and states as the accessibility tree has
// them (DocumentAccess's parts)
class HtmlRoles {
	// ARIA's role as the tree's (null: it only groups)
	public static function roleOf(aria:String, el:Element):Null<Role>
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

	// (the summary of its details: the first; another is text)
	public static function isSummary(el:Element):Bool {
		var p = el.parentElement, c = p == null || p.localName != "details" ? null : p.firstElementChild;
		while (c != null && c.localName != "summary") c = c.nextElementSibling;
		return c == el;
	}

	public static function takesFocus(el:Element):Bool {
		if (el.hasAttribute("tabindex")) return (Std.parseInt(el.getAttribute("tabindex")) ?? 0) >= 0;
		return switch el.localName {
			case "a": el.hasAttribute("href");
			case "summary": isSummary(el);
			case "button" | "select" | "textarea": !el.hasAttribute("disabled");
			case "input": el.getAttribute("type") != "hidden" && !el.hasAttribute("disabled");
			case _: false;
		}
	}

	// (ARIA's states, else HTML's own)
	public static function states(el:Element, aria:String, a:AccessNode) {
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

}
