package helder.engine.ui.access;

import helder.engine.css.CssProperty;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;

using StringTools;

// What an HTML document's elements are to assistive technology, as the
// W3C's specs compute it: the role (WAI-ARIA 1.2's role attribute, else
// HTML-AAM's implicit role, as a browser's computed role names it:
// "generic", "none"), the accessible name and description (accname 1.2).
// Hidden (display: none, visibility: hidden, aria-hidden, the hidden
// attribute) from the cascade's styles when given (HtmlLook), else from the
// DOM alone.
class HtmlAccess {
	final styles:Null<HtmlLook>;
	var ownsBuilt = false;
	var ownerOf:haxe.ds.ObjectMap<Element, Element> = null;
	var ownedBy:haxe.ds.ObjectMap<Element, Array<Element>> = null;

	public function new(?styles:HtmlLook)
		this.styles = styles;

	// ---- roles

	// WAI-ARIA 1.2's roles an author may give (abstract roles left out)
	static final ROLES = "alert alertdialog application article banner blockquote button caption cell checkbox code columnheader combobox comment complementary contentinfo definition deletion dialog directory document emphasis feed figure form generic grid gridcell group heading image img insertion link list listbox listitem log main mark marquee math menu menubar menuitem menuitemcheckbox menuitemradio meter navigation none note option paragraph presentation progressbar radio radiogroup region row rowgroup rowheader scrollbar search searchbox sectionfooter sectionheader separator slider spinbutton status strong subscript suggestion superscript switch tab table tablist tabpanel term textbox time timer toolbar tooltip tree treegrid treeitem doc-abstract doc-acknowledgments doc-afterword doc-appendix doc-backlink doc-biblioentry doc-bibliography doc-biblioref doc-chapter doc-colophon doc-conclusion doc-cover doc-credit doc-credits doc-dedication doc-endnote doc-endnotes doc-epigraph doc-epilogue doc-errata doc-example doc-footnote doc-foreword doc-glossary doc-glossref doc-index doc-introduction doc-noteref doc-notice doc-pagebreak doc-pagefooter doc-pageheader doc-pagelist doc-part doc-preface doc-prologue doc-pullquote doc-qna doc-subtitle doc-tip doc-toc graphics-document graphics-object graphics-symbol".split(" ");

	static final roleSet = [for (r in ROLES) r => true];

	// ARIA's global states and properties: one on an element of role none makes it its own role again
	static final GLOBALS = "aria-atomic aria-braillelabel aria-brailleroledescription aria-busy aria-controls aria-current aria-describedby aria-description aria-details aria-dropeffect aria-flowto aria-grabbed aria-keyshortcuts aria-label aria-labelledby aria-live aria-owns aria-relevant aria-roledescription".split(" ");

	// the computed role: an author's (the first valid token), else the element's own
	public function role(el:Element):String {
		var explicit = explicitRole(el, authorNamed(el));
		var out:String;
		if (explicit != null) {
			if (explicit != "none" && explicit != "presentation") out = explicit == "img" ? "image" : explicit;
			// (presentational roles conflicting with focus or a global property: the implicit role)
			else if (!focusable(el) && !hasGlobal(el) && !requiredContext(el)) out = "none";
			else out = implicitRole(el);
		} else out = implicitRole(el);
		if ((out == "generic" || out == "none") && hasMinimumRole(el) && implicitRole(el) == "generic") return "group";
		return out;
	}

	static function hasMinimumRole(el:Element):Bool {
		if (el.hasAttribute("autofocus") || el.hasAttribute("popover")) return true;
		var d = el.getAttribute("draggable");
		return d != null && d.toLowerCase() != "false";
	}

	// (region and form need a name: without one the next token)
	static function explicitRole(el:Element, named = true):Null<String> {
		var r = semantic(el, "role");
		if (r == null) return null;
		for (t in ids(r.toLowerCase()))
			if (t != "" && roleSet.exists(t) && (named || t != "region" && t != "form")) return t == "directory" ? "list" : t;
		return null;
	}

	// (the attribute, else what a custom element says of itself)
	static function semantic(el:Element, name:String):Null<String>
		return el.getAttribute(name) ?? (Element.semantics == null ? null : Element.semantics(el, name));

	static function hasGlobal(el:Element):Bool {
		for (g in GLOBALS) if (el.hasAttribute(g)) return true;
		return false;
	}

	// (an li in a list made presentational stays a listitem's child: none itself unless it is focusable)
	static function requiredContext(el:Element):Bool
		return false;

	// HTML-AAM's role of an element by its kind
	public function implicitRole(el:Element):String {
		if (el.namespaceURI == "http://www.w3.org/2000/svg") return el.localName == "svg" ? "graphics-document" : "generic";
		if (el.namespaceURI == "http://www.w3.org/1998/Math/MathML") return el.localName == "math" ? "math" : "generic";
		return switch el.localName {
			case "a" | "area": el.hasAttribute("href") ? "link" : "generic";
			case "address" | "details" | "fieldset" | "hgroup" | "optgroup": "group";
			case "article": "article";
			case "aside": sectioned(el) && !authorNamed(el) ? "generic" : "complementary";
			case "blockquote": "blockquote";
			case "button": "button";
			case "caption": "caption";
			case "code": "code";
			case "datalist": "listbox";
			case "dd": "definition";
			case "del" | "s": "deletion";
			case "dfn" | "dt": "term";
			case "dialog": "dialog";
			case "em": "emphasis";
			case "figure": "figure";
			case "footer": sectioned(el, true) ? "sectionfooter" : "contentinfo";
			case "header": sectioned(el, true) ? "sectionheader" : "banner";
			case "form": authorNamed(el) ? "form" : "generic";
			case "h1" | "h2" | "h3" | "h4" | "h5" | "h6": "heading";
			case "hr": "separator";
			case "html": "document";
			case "img": imgRole(el);
			case "input": inputRole(el);
			case "ins": "insertion";
			case "li": listed(el) ? "listitem" : "generic";
			case "main": "main";
			case "mark": "mark";
			case "math": "math";
			case "menu" | "ol" | "ul": "list";
			case "meter": "meter";
			case "nav": "navigation";
			case "option": "option";
			case "output": "status";
			case "p": "paragraph";
			case "progress": "progressbar";
			case "search": "search";
			case "section": authorNamed(el) ? "region" : "generic";
			case "select": el.hasAttribute("multiple") || (Std.parseInt(el.getAttribute("size") ?? "") ?? 0) > 1 ? "listbox" : "combobox";
			case "strong": "strong";
			case "sub": "subscript";
			case "sup": "superscript";
			case "table": "table";
			case "tbody" | "thead" | "tfoot": inTable(el, "rowgroup");
			case "td": inTable(el, "cell");
			case "textarea": "textbox";
			case "th": inTable(el, thRole(el));
			case "time": "time";
			case "tr": inTable(el, "row");
			case "dl" | "dir": "list";
			case "summary": HtmlRoles.isSummary(el) ? "button" : "generic";
			case "svg": "graphics-document";
			case "b" | "bdi" | "bdo" | "body" | "data" | "div" | "i" | "pre" | "q" | "samp" | "small" | "span" | "u": "generic";
			case "abbr" | "audio" | "video" | "canvas" | "cite" | "embed" | "iframe" | "kbd" | "label" | "legend" | "map" | "object" | "picture"
				| "rp" | "rt" | "ruby" | "var" | "wbr" | "br" | "figcaption" | "col" | "colgroup" | "head" | "title" | "meta" | "link"
				| "script" | "style" | "template" | "slot" | "noscript" | "source" | "track" | "param" | "base":
				"none";
			case _: "generic";
		}
	}

	// (a name an author gave: aria-label, aria-labelledby's elements' text, a title)
	function authorNamed(el:Element):Bool {
		var l = el.getAttribute("aria-label");
		if (l != null && l.trim() != "") return true;
		var by = el.getAttribute("aria-labelledby"), doc = el.ownerDocument;
		if (by != null && doc != null)
			for (id in ids(by)) {
				var t = doc.getElementById(id);
				if (t != null && flat(t.textContent ?? "") != "") return true;
			}
		var t = el.getAttribute("title");
		return t != null && t.trim() != "";
	}

	// (inside sectioning content, or main for a header and a footer: not the page's own)
	static function sectioned(el:Element, main = false):Bool {
		var p = el.parentElement;
		while (p != null) {
			switch p.localName {
				case "article" | "aside" | "nav" | "section": return true;
				case "main" if (main): return true;
				case _:
			}
			var r = explicitRole(p);
			if (r == "article" || r == "complementary" || r == "navigation" || r == "region" || main && r == "main") return true;
			p = p.parentElement;
		}
		return false;
	}

	// (a blank alt presentational unless something makes it more; no name and no picture: generic)
	function imgRole(el:Element):String {
		var alt = el.getAttribute("alt");
		var named = authorNamed(el) || alt != null && alt.trim() != "";
		if (alt != null && alt.trim() == "") return !hasGlobal(el) && !focusable(el) ? "none" : named ? "image" : "generic";
		if (!named && (el.getAttribute("src") ?? "").trim() == "" && (el.getAttribute("srcset") ?? "").trim() == "") return "generic";
		return "image";
	}

	// (an li in a list: ul, ol, menu or a list role, including across generic wrappers and aria-owns)
	function listed(el:Element):Bool {
		ensureRelations(el);
		var owner = ownerOf != null ? ownerOf.get(el) : null;
		var p = owner ?? el.parentElement;
		while (p != null) {
			var r = explicitRole(p);
			if (r != null) {
				if (r == "list" || r == "directory") return true;
				if (r != "generic") return false;
			} else {
				if (p.localName == "ul" || p.localName == "ol" || p.localName == "menu") return true;
				if (implicitRole(p) != "generic") return false;
			}
			p = (ownerOf != null ? ownerOf.get(p) : null) ?? p.parentElement;
		}
		return false;
	}

	function ensureRelations(el:Element):Void {
		if (ownsBuilt) return;
		ownsBuilt = true;
		var doc = el.ownerDocument;
		if (doc == null) return;
		ownerOf = new haxe.ds.ObjectMap();
		ownedBy = new haxe.ds.ObjectMap();
		for (n in doc.getElementsByTagName("*")) {
			var e:Element = cast n;
			var owns = e.getAttribute("aria-owns");
			if (owns == null || owns.trim() == "" || hidden(e)) continue;
			var list:Array<Element> = [];
			for (id in ids(owns)) {
				var t = doc.getElementById(id);
				if (t == null || t == e || ownerOf.exists(t) || hiddenFromAllUsers(t)) continue;
				// (avoid cycles where target is an ancestor of owner)
				var a = e.parentElement, cycle = false;
				while (a != null) {
					if (a == t) { cycle = true; break; }
					a = a.parentElement;
				}
				if (cycle) continue;
				ownerOf.set(t, e);
				list.push(t);
			}
			if (list.length > 0) ownedBy.set(e, list);
		}
	}

	function hiddenFromAllUsers(el:Element):Bool {
		var n:Null<Element> = el;
		while (n != null) {
			if (displayNone(n)) return true;
			n = n.parentElement;
		}
		if (styles != null) {
			var v = styles.keyword(el, Visibility);
			if (v == "hidden" || v == "collapse") return true;
		}
		return false;
	}

	static function inputRole(el:Element):String {
		var list = el.hasAttribute("list");
		return switch (el.getAttribute("type") ?? "text").toLowerCase() {
			case "button" | "submit" | "reset" | "image": "button";
			case "checkbox": el.hasAttribute("switch") ? "switch" : "checkbox";
			case "radio": "radio";
			case "range": "slider";
			case "number": "spinbutton";
			case "search": list ? "combobox" : "searchbox";
			case "hidden": "none";
			case "color" | "date" | "datetime-local" | "month" | "time" | "week" | "file": "generic";
			case "email" | "tel" | "text" | "url" | "password": list ? "combobox" : "textbox";
			case _: list ? "combobox" : "textbox";
		}
	}

	function tableOf(el:Element):Null<Element> {
		var p = el.parentElement;
		while (p != null && p.localName != "table") p = p.parentElement;
		return p;
	}

	// (a table's part: nothing where its table is presentational, unless it takes the focus itself)
	function inTable(el:Element, part:String):String {
		var t = tableOf(el);
		return switch t == null ? null : role(t) {
			case "none" if (!focusable(el)): "generic";
			case "grid" | "treegrid" if (part == "cell"): "gridcell";
			case _: part;
		}
	}

	function thRole(el:Element):String {
		var scope = (el.getAttribute("scope") ?? "").toLowerCase();
		if (scope == "row" || scope == "rowgroup") return "rowheader";
		if (scope == "col" || scope == "colgroup") return "columnheader";
		// (a header in a row of data cells: the row's; else its column's)
		var row = el.parentElement;
		if (row != null) {
			var data = false, first = row.firstElementChild == el;
			var c = row.firstElementChild;
			while (c != null) {
				if (c.localName == "td") data = true;
				c = c.nextElementSibling;
			}
			if (data && first) return "rowheader";
		}
		return "columnheader";
	}

	static function focusable(el:Element):Bool {
		if (el.hasAttribute("tabindex")) return true;
		return switch el.localName {
			case "a" | "area": el.hasAttribute("href");
			case "summary": HtmlRoles.isSummary(el);
			case "button" | "select" | "textarea" | "iframe": !el.hasAttribute("disabled");
			case "input": el.getAttribute("type") != "hidden" && !el.hasAttribute("disabled");
			case _: el.hasAttribute("contenteditable");
		}
	}

	// ---- hidden

	// excluded from the accessibility tree along with all descendants
	function excluded(el:Element, ignoreAncestorAriaHidden = false):Bool {
		if (el.getAttribute("aria-hidden") == "true") return true;
		var n:Null<Element> = el;
		while (n != null) {
			if (!ignoreAncestorAriaHidden && n.getAttribute("aria-hidden") == "true") return true;
			if (displayNone(n)) return true;
			n = Slots.flatParentElement(n);
		}
		return false;
	}

	function visibilityHidden(el:Element):Bool {
		if (styles == null) return false;
		var v = styles.keyword(el, Visibility);
		return v == "hidden" || v == "collapse";
	}

	// not rendered, or hidden from assistive technology
	public function hidden(el:Element):Bool
		return excluded(el) || visibilityHidden(el);

	function displayNone(el:Element):Bool {
		if (styles == null) return el.hasAttribute("hidden") && el.getAttribute("hidden") != "until-found"
			|| ["head", "script", "style", "template", "title", "meta", "link", "noscript"].contains(el.localName);
		return styles.keyword(el, Display) == "none" && !(el.localName == "area" && mapped(el));
	}

	// (an area has no box of its own: shown where a picture uses its map)
	static function mapped(el:Element):Bool {
		var map = el.parentElement;
		while (map != null && map.localName != "map") map = map.parentElement;
		var name = map == null ? null : map.getAttribute("name");
		if (name == null || name == "" || el.ownerDocument == null) return false;
		for (n in el.ownerDocument.getElementsByTagName("img")) if ((cast n : Element).getAttribute("usemap") == "#" + name) return true;
		return false;
	}

	// ---- names (accname 1.2)

	// roles that take their name from their content
	static final FROM_CONTENT = "button cell checkbox columnheader gridcell heading link menuitem menuitemcheckbox menuitemradio option radio row rowheader switch tab tooltip treeitem doc-backlink doc-biblioref doc-glossref doc-noteref sectionhead comment suggestion".split(" ");

	public function name(el:Element):String
		return flat(compute(el, new Walk(el, false), false));

	public function description(el:Element):String {
		var by = el.getAttribute("aria-describedby");
		if (by != null && by.trim() != "") {
			var parts = [];
			for (id in ids(by)) {
				var t = el.ownerDocument == null ? null : el.ownerDocument.getElementById(id);
				if (t != null) parts.push(compute(t, new Walk(t, true), true));
			}
			var s = flat(parts.join(" "));
			if (s != "") return s;
		}
		var d = el.getAttribute("aria-description");
		if (d != null && d.trim() != "") return flat(d);
		// (a title not used for the name)
		var t = el.getAttribute("title");
		if (t != null && flat(t) != name(el)) return flat(t);
		return "";
	}

	public static function flat(s:String):String
		return words(s).join(" ");

	static function ids(s:String):Array<String>
		return words(s);

	// (s's words between ASCII whitespace)
	static function words(s:String):Array<String> {
		var out = [], start = -1;
		for (i in 0...s.length + 1) {
			var c = i < s.length ? StringTools.fastCodeAt(s, i) : 32;
			var space = c == 32 || c == 9 || c == 10 || c == 13 || c == 12;
			if (space && start >= 0) {
				out.push(s.substring(start, i));
				start = -1;
			} else if (!space && start < 0) start = i;
		}
		return out;
	}

	// accname's computation of node's text alternative (root: the element named;
	// inLabel: walking aria-labelledby's or a label's content)
	function compute(node:Node, walk:Walk, referenced:Bool, owned = false):String {
		if (node.nodeType == Node.TEXT_NODE) return (cast node : helder.engine.dom.Text).data;
		if (node.nodeType != Node.ELEMENT_NODE) return "";
		var el:Element = cast node;
		ensureRelations(el);
		if (walk.seen.indexOf(el) >= 0) return "";
		walk.seen.push(el);
		var isRoot = el == walk.root;
		// 2A: hidden, unless referenced: a hidden element referenced is named whole, a shown one without its hidden content
		// (the element asked for keeps what its author calls it: a closed dialog)
		if (referenced) walk.hiddenRoot = hidden(el);
		else if (!walk.hiddenRoot && !isRoot) {
			if (excluded(el, owned)) return "";
			if (visibilityHidden(el)) {
				// (visibility: hidden hides this element's own text, but descendants with visibility: visible remain visible)
				var out = new StringBuf();
				var c = el.firstElementChild;
				while (c != null) {
					var s = compute(c, walk, false);
					if (s != "") {
						if (block(c)) out.add(" " + s + " ") else out.add(s);
					}
					c = c.nextElementSibling;
				}
				return out.toString();
			}
		}
		var r = role(el);
		// (ARIA tells authors not to name generic, code, strong…, but a name given is still used: HTML-AAM's. A slot is only its nodes)
		var slot = el.localName == "slot";
		// 2B: aria-labelledby, not while already following it
		if (!walk.inReference) {
			var by = semantic(el, "aria-labelledby");
			if (by != null && !slot) {
				var parts = [];
				var doc = el.ownerDocument;
				var targets = Element.labelledBy != null ? Element.labelledBy(el) : [for (id in ids(by)) doc?.getElementById(id)];
				for (t in targets) {
					if (t == null) continue;
					var w = new Walk(walk.root, true);
					w.seen = walk.seen.copy();
					w.seen.remove(t);
					parts.push(flat(compute(t, w, true)));
					if (t != el && walk.seen.indexOf(t) < 0) walk.seen.push(t);
				}
				var s = parts.filter(p -> p != "").join(" ");
				if (s.trim() != "") return s;
			}
		}
		// 2C: an embedded control inside a label or a name from content
		if (!isRoot && (walk.inContent || walk.inReference)) {
			var v = embedded(el, r, walk);
			if (v != null) return v;
		}
		// 2D: aria-label
		var label = semantic(el, "aria-label");
		if (label != null && label.trim() != "" && !slot) return label;
		// 2E: the host language's label (not for a presentational element, but an img's alt is its own)
		if (r != "none" || el.localName == "img") {
			var native = nativeName(el, walk);
			if (native != null && native.trim() != "") return native;
		}
		// 2F: from content, where the role allows it, or inside a label or a referenced element
		if (FROM_CONTENT.contains(r) || walk.inContent || walk.inReference && !isRoot || referenced) {
			if (!isRoot || FROM_CONTENT.contains(r) || referenced) {
				var s = content(el, walk);
				// (inside a name, its spaces kept: what separates its words)
				if (s.trim() != "" || !isRoot && !referenced) return s;
			}
		}
		// Name from heading (alertdialog, article, dialog)
		if (isRoot && (r == "alertdialog" || r == "article" || r == "dialog")) {
			var h = headingName(el);
			if (h != null && h.trim() != "") return h;
		}
		// 2I: the tooltip (not where a blank alt says there is no name)
		var pictured = el.localName == "img" ? r == "none" : el.localName == "area" || el.localName == "input";
		if (pictured && el.getAttribute("alt")?.trim() == "") return "";
		var title = el.getAttribute("title");
		if (title != null && title.trim() != "") return title;
		if (isRoot && el.localName == "img" && !el.hasAttribute("alt")) return captioned(el, walk) ?? "";
		if (el.localName == "input" || el.localName == "textarea") {
			var ph = el.getAttribute("placeholder") ?? el.getAttribute("aria-placeholder");
			if (ph != null && ph.trim() != "") return ph;
		}
		return "";
	}

	// (a picture alone in its figure: the figcaption's text)
	function captioned(img:Element, walk:Walk):Null<String> {
		var figure = img.parentElement;
		if (figure == null || figure.localName != "figure") return null;
		var c = figure.firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE ? (cast c : helder.engine.dom.Text).data.trim() != ""
				: c.nodeType == Node.ELEMENT_NODE && c != img && (cast c : Element).localName != "figcaption") return null;
			c = c.nextSibling;
		}
		return child(figure, "figcaption", walk);
	}

	function headingName(el:Element):Null<String> {
		for (d in below(el)) {
			if (hidden(d)) continue;
			if (role(d) == "heading") {
				var s = name(d);
				if (s != "") return s;
			}
		}
		return null;
	}

	// (a control's value as part of another's name)
	function embedded(el:Element, r:String, walk:Walk):Null<String> {
		switch r {
			case "textbox" | "searchbox":
				if (el.localName == "input") return el.getAttribute("value") ?? "";
				if (el.localName == "textarea") return el.textContent ?? "";
				return content(el, walk);
			case "combobox" | "listbox":
				if (el.localName == "select") {
					var o = selectedOption(el);
					return o == null ? "" : o.textContent ?? "";
				}
				if (el.localName == "input") return el.getAttribute("value") ?? "";
				var chosen = [for (o in below(el)) if (o.getAttribute("role") == "option" && o.getAttribute("aria-selected") == "true") o.textContent ?? ""];
				if (chosen.length > 0) return chosen.join(" ");
				if (r == "combobox") return content(el, walk);
				return "";
			case "slider" | "spinbutton" | "progressbar" | "meter" | "scrollbar":
				var t = el.getAttribute("aria-valuetext");
				if (t != null) return t;
				var n = el.getAttribute("aria-valuenow");
				if (n != null) return n;
				if (el.localName == "input") return el.getAttribute("value") ?? "";
				return "";
			case _:
				return null;
		}
	}

	static function selectedOption(sel:Element):Null<Element> {
		var first:Null<Element> = null;
		for (e in below(sel)) {
			if (e.localName != "option") continue;
			if (first == null) first = e;
			if (e.hasAttribute("selected")) return e;
		}
		return first;
	}

	// (the elements below el, in tree order)
	static function below(el:Element):Array<Element> {
		var out = [];
		function walk(e:Element) {
			var c = e.firstElementChild;
			while (c != null) {
				out.push(c);
				walk(c);
				c = c.nextElementSibling;
			}
		}
		walk(el);
		return out;
	}

	// (HTML-AAM's: labels, alt, legend, caption, figcaption, value, summary, title elements)
	function nativeName(el:Element, walk:Walk):Null<String> {
		if (el.namespaceURI == "http://www.w3.org/2000/svg") return child(el, "title", walk);
		switch el.localName {
			case "input":
				var t = (el.getAttribute("type") ?? "text").toLowerCase();
				if (t == "button" || t == "submit" || t == "reset") {
					var v = labels(el, walk) ?? el.getAttribute("value");
					if (v != null) return v;
					return t == "submit" ? "Submit" : t == "reset" ? "Reset" : null;
				}
				if (t == "image") {
					return labels(el, walk) ?? el.getAttribute("alt") ?? el.getAttribute("value") ?? (el.hasAttribute("title") ? null : "Submit");
				}
				return labels(el, walk);
			case "select" | "textarea" | "meter" | "progress" | "output":
				return labels(el, walk);
			case "button":
				var l = labels(el, walk);
				return l;
			case "img" | "area":
				return el.getAttribute("alt");
			case "fieldset":
				return child(el, "legend", walk);
			case "table":
				return child(el, "caption", walk);
			case "details":
				return null;
			case "optgroup":
				var first = el.firstElementChild;
				return first != null && first.localName == "legend" && !hidden(first) ? contentOf(first, walk) : el.getAttribute("label");
			case "option":
				return el.getAttribute("label");
			case "svg":
				return child(el, "title", walk);
			case _:
				return null;
		}
	}

	function child(el:Element, tag:String, walk:Walk):Null<String> {
		var c = el.firstElementChild;
		while (c != null) {
			if (c.localName == tag && !hidden(c)) return contentOf(c, walk);
			c = c.nextElementSibling;
		}
		return null;
	}

	// (a labelable element's <label>s, for= and around it, their content)
	function labels(el:Element, walk:Walk):Null<String> {
		var found:Array<Element> = [];
		var id = el.getAttribute("id"), doc = el.ownerDocument;
		if (id != null && id != "" && doc != null)
			for (l in doc.getElementsByTagName("label")) {
				var e:Element = cast l;
				if (e.getAttribute("for") == id) found.push(e);
			}
		var p = el.parentElement;
		while (p != null) {
			if (p.localName == "label" && !p.hasAttribute("for") && found.indexOf(p) < 0) found.push(p);
			p = p.parentElement;
		}
		found = found.filter(l -> !hidden(l));
		if (found.length == 0) return null;
		var s = [for (l in found) contentOf(l, walk)].filter(t -> t.trim() != "").join(" ");
		return s.trim() == "" ? null : s;
	}

	// (an element's content as a name's, from a label or a caption: its controls' values in it)
	function contentOf(el:Element, walk:Walk):String {
		var w = new Walk(walk.root, walk.inReference);
		w.inContent = true;
		w.hiddenRoot = walk.hiddenRoot;
		w.seen = walk.seen;
		w.excludedActions = walk.excludedActions;
		return content(el, w);
	}

	// 2F: each child's text, ::before and ::after included, block children apart
	function content(el:Element, walk:Walk):String {
		ensureRelations(el);
		var w = new Walk(walk.root, walk.inReference);
		w.inContent = true;
		w.hiddenRoot = walk.hiddenRoot;
		w.seen = walk.seen;
		w.excludedActions = walk.excludedActions;
		var actions = el.getAttribute("aria-actions");
		if (actions != null && actions.trim() != "" && el.ownerDocument != null) {
			var excl = w.excludedActions == null ? [] : w.excludedActions.copy();
			for (id in ids(actions)) {
				var t = el.ownerDocument.getElementById(id);
				if (t != null && excl.indexOf(t) < 0) excl.push(t);
			}
			w.excludedActions = excl;
		}
		var out = new StringBuf();
		out.add(pseudo(el, "before"));
		Slots.eachFlatChild(el, c -> if (c.nodeType == Node.ELEMENT_NODE) {
			var ce:Element = cast c, owner = ownerOf?.get(ce);
			if ((owner == null || owner == el) && (w.excludedActions == null || w.excludedActions.indexOf(ce) < 0)) {
				var s = compute(ce, w, false);
				if (block(ce)) out.add(" " + s + " ") else out.add(s);
			}
		} else if (c.nodeType == Node.TEXT_NODE) out.add(transformed(el, (cast c : helder.engine.dom.Text).data)));
		var owned = ownedBy != null ? ownedBy.get(el) : null;
		if (owned != null) {
			for (o in owned) {
				if (w.excludedActions != null && w.excludedActions.indexOf(o) >= 0) continue;
				var s = compute(o, w, false, true);
				if (s != "") {
					if (block(o)) out.add(" " + s + " ") else out.add(s);
				}
			}
		}
		out.add(pseudo(el, "after"));
		return out.toString();
	}

	function block(el:Element):Bool {
		if (styles == null)
			return ["div", "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "section", "article", "table", "tr", "td", "th", "br", "blockquote",
				"pre", "form", "fieldset", "header", "footer", "nav", "aside", "main", "dl", "dt", "dd", "figure", "hr"].contains(el.localName);
		if (el.localName == "br") return true;
		var d = styles.keyword(el, Display);
		return d != null && d != "inline" && d != "contents" && d != "none";
	}

	// (a text as its element's text-transform shows it)
	function transformed(el:Element, text:String):String {
		if (styles == null) return text;
		return switch styles.keyword(el, TextTransform) {
			case "uppercase": text.toUpperCase();
			case "lowercase": text.toLowerCase();
			case "capitalize":
				var b = new StringBuf(), up = true;
				for (i in 0...text.length) {
					var c = text.charAt(i);
					b.add(up && c.trim() != "" && c != "-" ? c.toUpperCase() : c);
					up = c.trim() == "" || c == "-";
				}
				b.toString();
			case _: text;
		}
	}

	function pseudo(el:Element, which:String):String
		return styles == null || el.localName == "input" ? "" : styles.generated(el, which);
}

private class Walk {
	public final root:Element;
	public final inReference:Bool;
	public var inContent = false;
	// (the element referenced was hidden: its content named, hidden or not)
	public var hiddenRoot = false;
	public var seen:Array<Element> = [];
	public var excludedActions:Null<Array<Element>> = null;

	public function new(root, inReference) {
		this.root = root;
		this.inReference = inReference;
	}
}
