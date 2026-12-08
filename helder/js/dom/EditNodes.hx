package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Names;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Text;

@:structInit
class Point {
	public var node:Node;
	public var offset:Int;
}

// What the execCommand specification (w3c.github.io/editing/docs/execCommand)
// calls a node: editable, visible, a block, a prohibited paragraph child, an
// allowed child... Named and ordered as it and its reference implementation
// (WPT's editing/include/implementation.js) have them.
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.Range)
class EditNodes {
	static function set(names:String):Map<String, Bool>
		return [for (n in names.split(" ")) n => true];

	static final PROHIBITED = set("address article aside blockquote caption center col colgroup dd details dir div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr li listing main menu nav ol p plaintext pre section summary table tbody td tfoot th thead tr ul xmp");
	static final INLINE_CONTENTS = set("a abbr b bdi bdo cite code dfn em h1 h2 h3 h4 h5 h6 i kbd mark p pre q rp rt ruby s samp small span strong sub sup u var acronym listing strike xmp big blink font marquee nobr tt");
	static final HEADINGS = set("h1 h2 h3 h4 h5 h6");
	static final TABLE_PARTS = set("caption col colgroup tbody td tfoot th thead tr");
	static final HIDDEN = set("head link meta script style template title");

	// ---- the tree

	public static function next(n:Node):Null<Node>
		return n.firstChild ?? nextAfter(n);

	// (the next node in tree order that isn't a descendant)
	public static function nextAfter(n:Null<Node>):Null<Node> {
		while (n != null && n.nextSibling == null) n = n.parentNode;
		return n == null ? null : n.nextSibling;
	}

	public static function previous(n:Node):Null<Node> {
		if (n.previousSibling != null) {
			n = n.previousSibling;
			while (n.lastChild != null) n = n.lastChild;
			return n;
		}
		return n.parentElement;
	}

	public static inline function length(n:Node):Int
		return Range.length(n);

	public static inline function index(n:Node):Int
		return Node.index(n);

	public static inline function isText(n:Null<Node>):Bool
		return n != null && n.nodeType == Node.TEXT_NODE;

	public static inline function isElement(n:Null<Node>):Bool
		return n != null && n.nodeType == Node.ELEMENT_NODE;

	public static function child(n:Node, i:Int):Null<Node> {
		if (i < 0 || n.nodeType == Node.TEXT_NODE) return null;
		var c = n.firstChild;
		while (c != null && i-- > 0) c = c.nextSibling;
		return c;
	}

	public static function children(n:Node):Array<Node> {
		var out = [], c = n.firstChild;
		while (c != null) {
			out.push(c);
			c = c.nextSibling;
		}
		return out;
	}

	public static function someChild(n:Node, f:Node->Bool):Bool {
		var c = n.firstChild;
		while (c != null) {
			if (f(c)) return true;
			c = c.nextSibling;
		}
		return false;
	}

	// (outermost first)
	public static function ancestors(n:Node):Array<Node> {
		var out = [], p = n.parentNode;
		while (p != null) {
			out.unshift(p);
			p = p.parentNode;
		}
		return out;
	}

	public static function descendants(n:Node):Array<Node> {
		var out = [], stop = nextAfter(n), c = next(n);
		while (c != null && c != stop) {
			out.push(c);
			c = next(c);
		}
		return out;
	}

	public static function someDescendant(n:Node, f:Node->Bool):Bool {
		var c = n.firstChild;
		while (c != null) {
			if (f(c) || someDescendant(c, f)) return true;
			c = c.nextSibling;
		}
		return false;
	}

	// (a is b's ancestor)
	public static function isAncestor(a:Null<Node>, b:Null<Node>):Bool
		return a != null && b != null && a != b && a.contains(b);

	public static inline function compare(a:Node, ao:Int, b:Node, bo:Int):Int
		return Range.compare(a, ao, b, bo);

	// the nodes contained in a range, in tree order: those under one already taken left out unless `all`
	public static function contained(r:Range, all:Bool, ?f:Node->Bool):Array<Node>
		return within(r, all, f, n -> r.contains(n), {
			var n = r.startContainer;
			child(n, r.startOffset) ?? (r.startOffset == length(n) ? nextAfter(n) : next(n));
		});

	static function within(r:Range, all:Bool, f:Null<Node->Bool>, has:Node->Bool, start:Null<Node>):Array<Node> {
		var out = [], n = start;
		while (n != null && compare(r.endContainer, r.endOffset, n, 0) >= 0) {
			if (has(n) && (f == null || f(n))) {
				out.push(n);
				if (!all) {
					n = nextAfter(n);
					continue;
				}
			}
			n = next(n);
		}
		return out;
	}

	static function effectively(n:Null<Node>, r:Range):Bool {
		if (n == null || r.collapsed) return false;
		if (r.contains(n)) return true;
		if (n == r.startContainer && isText(n) && length(n) != r.startOffset) return true;
		if (n == r.endContainer && isText(n) && r.endOffset != 0) return true;
		return n.firstChild != null
			&& !someChild(n, c -> !effectively(c, r))
			&& (!isAncestor(n, r.startContainer) || !isText(r.startContainer) || r.startOffset == 0)
			&& (!isAncestor(n, r.endContainer) || !isText(r.endContainer) || r.endOffset == length(r.endContainer));
	}

	// all the nodes effectively contained in a range
	public static function effective(r:Range, ?f:Node->Bool):Array<Node> {
		if (r.collapsed) return [];
		var start = r.startContainer;
		while (effectively(start.parentNode, r)) start = start.parentNode;
		return within(r, true, f, n -> effectively(n, r), start);
	}

	// ---- elements

	public static function is(n:Null<Node>, tag:String):Bool
		return isHtml(n) && (cast n : Element).localName == tag;

	public static function any(n:Null<Node>, tags:Array<String>):Bool
		return isHtml(n) && tags.indexOf((cast n : Element).localName) >= 0;

	public static function isHtml(n:Null<Node>):Bool
		return isElement(n) && (cast n : Element).namespaceURI == Namespaces.HTML;

	static function among(n:Null<Node>, names:Map<String, Bool>):Bool
		return isHtml(n) && names.exists((cast n : Element).localName);

	public static function isList(n:Null<Node>):Bool
		return any(n, ["ol", "ul"]);

	public static function isItem(n:Null<Node>):Bool
		return any(n, ["li", "dt", "dd"]);

	public static function isProhibited(n:Node):Bool
		return among(n, PROHIBITED);

	public static function isHeading(n:Node):Bool
		return among(n, HEADINGS);

	public static function isNonListSingleLine(n:Node):Bool
		return any(n, ["address", "div", "h1", "h2", "h3", "h4", "h5", "h6", "listing", "p", "pre", "xmp"]);

	public static function isSingleLine(n:Node):Bool
		return isNonListSingleLine(n) || isItem(n);

	public static function styleOf(n:Null<Node>, name:String):String
		return isElement(n) && Styles.block != null ? Styles.block.get(cast n, name) : "";

	// (a removed last declaration takes the attribute with it)
	public static function setStyle(el:Element, name:String, value:String) {
		if (Styles.block == null) return;
		if (value == "") Styles.block.remove(el, name) else Styles.block.set(el, name, value, "");
		if (el.getAttribute("style") == "") el.removeAttribute("style");
	}

	// (the inline declarations' names: a shorthand's as the one they are written as)
	public static function styleNames(el:Element):Array<String> {
		var out = [];
		if (Styles.block == null || !el.hasAttribute("style")) return out;
		for (i in 0...Styles.block.length(el)) {
			var name = Styles.block.item(el, i);
			for (short in ["text-decoration", "text-align"]) if (StringTools.startsWith(name, short + "-")) name = short;
			if (StringTools.startsWith(name, "background-") && name != "background-color" && styleOf(el, "background") != "") name = "background";
			if (out.indexOf(name) < 0) out.push(name);
		}
		return out;
	}

	public static function isIndentation(n:Null<Node>):Bool {
		if (is(n, "blockquote")) return true;
		if (!is(n, "div")) return false;
		for (s in styleNames(cast n)) if (StringTools.startsWith(s, "margin")) return true;
		return false;
	}

	public static function isSimpleIndentation(n:Null<Node>):Bool {
		if (!isIndentation(n)) return false;
		var el:Element = cast n;
		for (i in 0...el.attributes.length) {
			var name = el.attributes.item(i).name;
			if (name != "style" && name != "dir") return false;
		}
		for (s in styleNames(el))
			if (!StringTools.startsWith(s, "margin") && !StringTools.startsWith(s, "border") && !StringTools.startsWith(s, "padding")) return false;
		return true;
	}

	static function isModifiableName(el:Element):Bool
		return any(el, ["a", "b", "em", "font", "i", "s", "span", "strike", "strong", "sub", "sup", "u"]);

	public static function isModifiable(n:Null<Node>):Bool {
		if (!isHtml(n)) return false;
		var el:Element = cast n;
		if (!isModifiableName(el)) return false;
		for (i in 0...el.attributes.length) switch el.attributes.item(i).name {
			case "style":
			case "color" | "face" | "size" if (el.localName == "font"):
			case "href" if (el.localName == "a"):
			case _: return false;
		}
		return true;
	}

	public static function isSimpleModifiable(n:Null<Node>):Bool {
		if (!isHtml(n)) return false;
		var el:Element = cast n;
		if (!isModifiableName(el)) return false;
		if (el.attributes.length == 0) return true;
		if (el.attributes.length > 1) return false;
		var tag = el.localName;
		if (!el.hasAttribute("style"))
			return tag == "a" && el.hasAttribute("href") || tag == "font" && (el.hasAttribute("color") || el.hasAttribute("face") || el.hasAttribute("size"));
		var names = styleNames(el);
		if (names.length == 0) return true;
		if (names.length > 1) return false;
		return switch names[0] {
			case "font-weight" if (tag == "b" || tag == "strong"): true;
			case "font-style" if (tag == "i" || tag == "em"): true;
			case "text-decoration": any(el, ["a", "font", "s", "span", "strike", "u"])
				&& ["line-through", "underline", "overline", "none"].indexOf(decoration(el)) >= 0;
			case _: tag == "a" || tag == "font" || tag == "span";
		}
	}

	// (an element's own text-decoration)
	public static function decoration(n:Node):String {
		var v = styleOf(n, "text-decoration");
		return v == "" ? styleOf(n, "text-decoration-line") : v;
	}

	// ---- layout

	// (no cascade to ask, or none for a node out of the document: its tag's)
	public static function display(el:Element):String {
		var v = Styles.computed(el, "display");
		return v != "" ? v : among(el, PROHIBITED) ? "block" : among(el, HIDDEN) ? "none" : "inline";
	}

	public static function isBlock(n:Null<Node>):Bool {
		if (n == null) return false;
		return switch n.nodeType {
			case Node.ELEMENT_NODE: switch display(cast n) {
					case "inline" | "inline-block" | "inline-table" | "none": false;
					case _: true;
				}
			case Node.DOCUMENT_NODE | Node.DOCUMENT_FRAGMENT_NODE: true;
			case _: false;
		}
	}

	public static function isInline(n:Null<Node>):Bool
		return n != null && !isBlock(n);

	public static function blockOf(n:Node):Node {
		while (isInline(n)) n = n.parentNode;
		return n;
	}

	static function whiteSpace(n:Null<Node>):String {
		if (!isElement(n)) return "normal";
		var v = Styles.computed(cast n, "white-space");
		if (v == "") v = is(n, "pre") ? "pre" : "normal";
		if (v != "normal" || !Editing.isPlaintextOnly(n)) return v;
		// (plaintext-only keeps its spaces and lines, unless styled not to)
		while (isElement(n) && styleOf(n, "white-space") == "") n = n.parentNode;
		return isElement(n) ? v : "pre-wrap";
	}

	// (the spaces of a text node, kept as written)
	public static function keepsSpaces(n:Node):Bool
		return switch whiteSpace(n.parentNode) {
			case "pre" | "pre-wrap" | "break-spaces": true;
			case _: false;
		}

	public static function keepsLines(n:Null<Node>):Bool
		return switch whiteSpace(isElement(n) ? n : n.parentNode) {
			case "pre" | "pre-wrap" | "pre-line" | "break-spaces": true;
			case _: false;
		}

	public static function allSpaces(s:String, lines = true):Bool {
		for (i in 0...s.length) switch s.charCodeAt(i) {
			case 0x20 | 0x09 | 0x0D:
			case 0x0A if (lines):
			case _: return false;
		}
		return true;
	}

	static function isWhitespace(n:Null<Node>):Bool {
		if (!isText(n)) return false;
		var data = (cast n : Text).data;
		if (data == "") return true;
		return switch whiteSpace(n.parentNode) {
			case "normal" | "nowrap": allSpaces(data);
			case "pre-line": allSpaces(data, false);
			case _: false;
		}
	}

	static function isHidden(n:Node):Bool {
		var p:Null<Node> = n;
		while (p != null) {
			if (isElement(p) && display(cast p) == "none") return true;
			p = p.parentNode;
		}
		return false;
	}

	static function isCollapsedWhitespace(n:Node):Bool {
		if (!isWhitespace(n)) return false;
		if ((cast n : Text).data == "" || n.parentNode == null || isHidden(n)) return true;
		var block = n.parentNode;
		while (!isBlock(block) && block.parentNode != null) block = block.parentNode;
		return edge(n, block, previous, null) || edge(n, block, next, nextAfter(block));
	}

	// (from a node on to a block or a line break, nothing shown between: the end of its line)
	static function edge(n:Node, block:Node, step:Node->Null<Node>, stop:Null<Node>):Bool {
		var ref = step(n);
		while (ref != null) {
			if (ref == stop || isBlock(ref) || is(ref, "br")) return true;
			if (isText(ref) && !isWhitespace(ref) || is(ref, "img")) return false;
			ref = step(ref);
		}
		return stop == null;
	}

	public static function isVisible(n:Null<Node>):Bool
		return n != null && !isHidden(n) && shows(n);

	static function shows(n:Node):Bool {
		if (isElement(n) && display(cast n) == "none") return false;
		return isBlock(n) || isText(n) && !isCollapsedWhitespace(n) || is(n, "img") || is(n, "br") && !isExtraneousBreak(n) || someChild(n, shows);
	}

	public static function isInvisible(n:Null<Node>):Bool
		return n != null && !isVisible(n);

	// (whether something inline shows on a br's line before it, or on the next after it)
	public static function besideBreak(br:Node, forward:Bool):Bool {
		var n:Null<Node> = br;
		while (n != null && (n == br || !isBlock(n))) {
			var sib = forward ? n.nextSibling : n.previousSibling;
			while (sib != null) {
				var found = onLine(sib, forward);
				if (found != 0) return found > 0;
				sib = forward ? sib.nextSibling : sib.previousSibling;
			}
			n = n.parentNode;
		}
		return false;
	}

	// (1 something on the line, -1 the line's end, 0 neither)
	static function onLine(n:Node, forward:Bool):Int {
		if (isText(n)) {
			if (isWhitespace(n)) return 0;
			return !forward && StringTools.endsWith((cast n : Text).data, "\n") && keepsLines(n) ? -1 : 1;
		}
		if (!isElement(n)) return 0;
		if (is(n, "br")) return forward ? 1 : -1;
		if (display(cast n) == "none") return 0;
		if (isInlineBox(cast n)) return 1;
		if (isBlock(n)) return -1;
		var c = forward ? n.firstChild : n.lastChild;
		while (c != null) {
			var found = onLine(c, forward);
			if (found != 0) return found;
			c = forward ? c.nextSibling : c.previousSibling;
		}
		return 0;
	}

	// (content of one piece: no caret goes in it)
	public static function isAtom(n:Node):Bool
		return any(n, ["audio", "button", "canvas", "embed", "iframe", "img", "input", "meter", "object", "progress", "select", "textarea", "video"]);

	// (not editable, in what is)
	public static function isIsland(n:Node):Bool
		return editState(n) == "false" && isHostOrEditable(n.parentNode);

	static function isInlineBox(el:Element):Bool
		return switch display(el) {
			case "inline-block" | "inline-table" | "inline-flex" | "inline-grid": true;
			case _: isAtom(el);
		}

	// a br that begins a line box with nothing else in it, so of no height
	public static function isCollapsedBreak(n:Null<Node>):Bool
		return is(n, "br") && !besideBreak(n, true);

	// a br with no visual effect: at the end of a line something else is on
	public static function isExtraneousBreak(n:Null<Node>):Bool {
		if (!is(n, "br") || is(n.parentNode, "li") && n.parentNode.firstChild == n && n.nextSibling == null) return false;
		return !besideBreak(n, true) && besideBreak(n, false);
	}

	public static function isBlockProp(n:Null<Node>):Bool {
		if (isCollapsedBreak(n) && !isExtraneousBreak(n)) return true;
		if (!isInline(n) || !isElement(n)) return false;
		var found = false;
		var c = n.firstChild;
		while (c != null) {
			if (isBlockProp(c)) found = true
			else if (isVisible(c)) return false;
			c = c.nextSibling;
		}
		return found;
	}

	// ---- editing hosts

	// (the contenteditable attribute's state: "" none of its own)
	public static function editState(n:Null<Node>):String {
		if (!isHtml(n)) return "";
		var v = (cast n : Element).getAttribute("contenteditable");
		return if (v == null) "" else switch Names.lower(v) {
			case "" | "true": "true";
			case "false": "false";
			case "plaintext-only": "plaintext-only";
			case _: "";
		}
	}

	public static function isHost(n:Null<Node>):Bool
		return switch editState(n) {
			case "true" | "plaintext-only": true;
			case _: isHtml(n) && n.parentNode != null && n.parentNode.nodeType == Node.DOCUMENT_NODE && Editing.isDesignMode(cast n.parentNode);
		}

	public static function isEditable(n:Null<Node>):Bool {
		if (n == null || isHost(n) || editState(n) == "false") return false;
		var p = n.parentNode;
		if (p == null || !isHost(p) && !isEditable(p)) return false;
		if (!isElement(n)) return isHtml(p);
		var el:Element = cast n;
		return isHtml(n) || el.namespaceURI == Namespaces.SVG && el.localName == "svg" || el.namespaceURI == Namespaces.MATHML && el.localName == "math";
	}

	public static function isHostOrEditable(n:Null<Node>):Bool
		return isHost(n) || isEditable(n);

	public static function hostOf(n:Null<Node>):Null<Element> {
		if (!isHostOrEditable(n)) return null;
		while (!isHost(n)) n = n.parentNode;
		return cast n;
	}

	public static function sameHost(a:Null<Node>, b:Null<Node>):Bool {
		var h = hostOf(a);
		return h != null && h == hostOf(b);
	}

	public static function isFormattable(n:Node):Bool
		return (isText(n) || any(n, ["img", "br"])) && isEditable(n) && isVisible(n);

	// ---- what may go where

	public static function allowedIn(child:Node, parent:Node):Bool {
		if (any(parent, ["colgroup", "table", "tbody", "tfoot", "thead", "tr"]) && isText(child) && !allSpaces((cast child : Text).data)) return false;
		if (any(parent, ["script", "style", "plaintext", "xmp"]) && !isText(child)) return false;
		switch child.nodeType {
			case Node.DOCUMENT_NODE | Node.DOCUMENT_FRAGMENT_NODE | Node.DOCUMENT_TYPE_NODE: return false;
			case _:
		}
		return !isHtml(child) || tagAllowedIn((cast child : Element).localName, parent);
	}

	public static function tagAllowedIn(child:String, parent:Node):Bool {
		if (!isHtml(parent)) return isElement(parent) || parent.nodeType == Node.DOCUMENT_FRAGMENT_NODE;
		var a:Null<Node> = parent;
		while (a != null) {
			if (child == "a" && is(a, "a") || PROHIBITED.exists(child) && among(a, INLINE_CONTENTS) || HEADINGS.exists(child) && among(a, HEADINGS)) return false;
			a = a.parentNode;
		}
		return tagAllowed(child, (cast parent : Element).localName);
	}

	public static function allowed(child:Node, parent:String):Bool {
		if (isText(child)) return ["colgroup", "table", "tbody", "tfoot", "thead", "tr"].indexOf(parent) < 0 || allSpaces((cast child : Text).data);
		return !isHtml(child) || tagAllowed((cast child : Element).localName, parent);
	}

	static function tagAllowed(child:String, parent:String):Bool {
		switch parent {
			case "script" | "style" | "plaintext" | "xmp": return false;
			case "colgroup": return child == "col";
			case "table": return TABLE_PARTS.exists(child);
			case "tbody" | "thead" | "tfoot": return child == "td" || child == "th" || child == "tr";
			case "tr": return child == "td" || child == "th";
			case "dl": return child == "dt" || child == "dd";
			case "dir" | "ol" | "ul": return child == "dir" || child == "li" || child == "ol" || child == "ul";
			case "hgroup": return HEADINGS.exists(child);
			case _:
		}
		if (TABLE_PARTS.exists(child)) return false;
		switch child {
			case "body" | "frame" | "frameset" | "head" | "html" | "dd" | "dt" | "li": return false;
			case "a" | "nobr" if (child == parent): return false;
			case _:
		}
		return !(HEADINGS.exists(parent) && HEADINGS.exists(child)) && !(INLINE_CONTENTS.exists(parent) && PROHIBITED.exists(child));
	}

	// (no ancestor of its editing host may have the node)
	public static function homeless(n:Node):Bool {
		for (a in ancestors(n)) if (sameHost(n, a) && allowedIn(n, a)) return false;
		return true;
	}

	// ---- points

	static function nextPoint(p:Point):Null<Point> {
		var n = p.node, len = length(n);
		if (len == 0) return null;
		if (p.offset == len && n.parentNode != null && isInline(n)) return {node: n.parentNode, offset: 1 + index(n)};
		var c = child(n, p.offset);
		return c != null && length(c) != 0 && isInline(c) ? {node: c, offset: 0} : null;
	}

	public static function previousPoint(p:Point):Null<Point> {
		var n = p.node;
		if (length(n) == 0) return null;
		if (p.offset == 0 && n.parentNode != null && isInline(n)) return {node: n.parentNode, offset: index(n)};
		var c = child(n, p.offset - 1);
		return c != null && length(c) != 0 && isInline(c) ? {node: c, offset: length(c)} : null;
	}

	public static function firstPoint(node:Node, offset:Int):Point {
		var p:Point = {node: node, offset: offset}, q;
		while ((q = previousPoint(p)) != null) p = q;
		return p;
	}

	public static function lastPoint(node:Node, offset:Int):Point {
		var p:Point = {node: node, offset: offset}, q;
		while ((q = nextPoint(p)) != null) p = q;
		return p;
	}

	public static function isBlockStart(n:Node, offset:Int):Bool {
		if (n.parentNode == null && offset == 0) return true;
		var c = child(n, offset - 1);
		return c != null && (isBlock(c) || is(c, "br")) && isVisible(c);
	}

	public static function isBlockEnd(n:Node, offset:Int):Bool {
		if (n.parentNode == null && offset == length(n)) return true;
		var c = child(n, offset);
		return isBlock(c) && isVisible(c);
	}

	public static function isBoundary(n:Node, offset:Int):Bool
		return isBlockStart(n, offset) || isBlockEnd(n, offset);

	public static function followsBreak(n:Node):Bool {
		var offset = 0;
		while (!isBoundary(n, offset)) {
			var c = child(n, offset - 1);
			if (isVisible(c)) return false;
			if (c == null) {
				offset = index(n);
				n = n.parentNode;
			} else {
				n = c;
				offset = length(n);
			}
		}
		return true;
	}

	public static function precedesBreak(n:Node):Bool {
		var offset = length(n);
		while (!isBoundary(n, offset)) {
			var c = child(n, offset);
			if (isVisible(c)) return false;
			if (c == null) {
				offset = 1 + index(n);
				n = n.parentNode;
			} else {
				n = c;
				offset = 0;
			}
		}
		return true;
	}

	// ---- alignment

	public static function alignment(n:Null<Node>):String {
		while (n != null && (!isElement(n) || switch display(cast n) {
			case "inline" | "none": true;
			case _: false;
		})) n = n.parentNode;
		if (n == null) return "left";
		var v = Styles.computed(cast n, "text-align");
		for (prefix in ["-webkit-", "-moz-"]) if (StringTools.startsWith(v, prefix)) v = v.substr(prefix.length);
		return switch v {
			case "end": isLtr(n) ? "right" : "left";
			case "center" | "justify" | "left" | "right": v;
			case _: isLtr(n) ? "left" : "right";
		}
	}

	static function isLtr(n:Null<Node>):Bool {
		while (isHtml(n)) {
			var dir = (cast n : Element).getAttribute("dir");
			if (dir != null) switch Names.lower(dir) {
				case "ltr": return true;
				case "rtl": return false;
				case _:
			}
			n = n.parentNode;
		}
		return true;
	}
}
