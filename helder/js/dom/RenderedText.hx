package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentFragment;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Range;
import helder.engine.dom.Text;

// HTML's innerText and outerText (3.2.7): an element's text as it is
// rendered, its blocks and rows on lines of their own, white space
// collapsed as its styles say, what isn't displayed left out; an element
// not rendered is its textContent.
class RenderedText {
	static final REPLACED = "audio canvas iframe img input meter object progress textarea video".split(" ");

	final out = new StringBuf();
	// (a collapsed space, and the line breaks blocks ask for, written before the next text)
	var space = false;
	var breaks = 0;
	var lineStart = true;

	function new() {}

	public static function of(el:Element):String {
		var up = el.isConnected ? el : null;
		while (up != null && Styles.computed(up, "display") != "none") up = up.parentElement;
		if (!el.isConnected || up != null) return el.textContent;
		var t = new RenderedText();
		t.children(el);
		return t.out.toString();
	}

	// a range's text, as innerText would have it: what can't be selected left out
	public static function ofRange(range:Range):String {
		var root = range.commonAncestorContainer;
		while (root != null && root.nodeType != Node.ELEMENT_NODE && root.parentNode != null) root = root.parentNode;
		var t = new RenderedText();
		t.range = range;
		if (root.nodeType == Node.DOCUMENT_NODE) root = (cast root : Document).documentElement;
		if (root != null && root.nodeType == Node.ELEMENT_NODE) t.children(cast root);
		return t.out.toString();
	}

	// (only what is in it)
	var range:Null<Range> = null;

	function cut(n:Text):String {
		var d = n.data;
		return range == null ? d : d.substring(range.startContainer == n ? range.startOffset : 0, range.endContainer == n ? range.endOffset : d.length);
	}

	function children(el:Element) {
		if (html(el) && REPLACED.contains(el.localName)) return;
		var shown = Styles.computed(el, "visibility") == "visible", collapse = Styles.computed(el, "white-space-collapse");
		var transform = Styles.computed(el, "text-transform");
		var c = el.firstChild;
		while (c != null) {
			if (range != null && !range.intersectsNode(c)) {
				c = c.nextSibling;
				continue;
			}
			if (c.nodeType == Node.ELEMENT_NODE) element(cast c);
			else if (shown && (c.nodeType == Node.TEXT_NODE || c.nodeType == Node.CDATA_SECTION_NODE)) text(cut(cast c), collapse, transform);
			c = c.nextSibling;
		}
	}

	function element(el:Element) {
		var display = Styles.computed(el, "display");
		if (display == "none" || range != null && Styles.computed(el, "user-select") == "none") return;
		if (html(el) && el.localName == "br") return line();
		var lines = html(el) && el.localName == "p" ? 2 : switch display.split(" ")[0] {
			case "block" | "flex" | "grid" | "flow-root" | "list-item" | "table" | "table-caption": 1;
			case _: 0;
		}
		ask(lines);
		children(el);
		ask(lines);
		if (display == "table-cell" && next(el, "table-cell")) {
			write("\t");
			lineStart = true;
		} else if (display == "table-row" && (next(el, "table-row") || next(el.parentElement, "table-row-group", "table-footer-group"))) line();
	}

	static inline function html(el:Element):Bool
		return el.namespaceURI == helder.engine.dom.Namespaces.HTML;

	function next(el:Null<Element>, display:String, ?or:String):Bool {
		var n = el?.nextElementSibling;
		while (n != null) {
			var d = Styles.computed(n, "display");
			if (d == display || d == or) return true;
			n = n.nextElementSibling;
		}
		return false;
	}

	function ask(n:Int) {
		if (n == 0) return;
		space = false;
		lineStart = true;
		if (n > breaks) breaks = n;
	}

	function line() {
		space = false;
		write("\n");
		lineStart = true;
	}

	function write(s:String) {
		if (out.length > 0) for (_ in 0...breaks) out.add("\n");
		breaks = 0;
		if (space) out.add(" ");
		space = false;
		lineStart = false;
		out.add(s);
	}

	function text(data:String, collapse:String, transform:String) {
		if (collapse == "preserve" || collapse == "break-spaces") {
			if (data != "") write(cased(data, transform));
			return;
		}
		var word = new StringBuf();
		function end() {
			if (word.length > 0) write(cased(word.toString(), transform));
			word = new StringBuf();
		}
		for (i in 0...data.length) switch StringTools.fastCodeAt(data, i) {
			case "\n".code if (collapse == "preserve-breaks"):
				end();
				line();
			case " ".code | "\t".code | "\n".code | "\r".code:
				end();
				if (!lineStart) space = true;
			case c: word.addChar(c);
		}
		end();
	}

	static function cased(s:String, transform:String):String
		return switch transform {
			case "uppercase": s.toUpperCase();
			case "lowercase": s.toLowerCase();
			case "capitalize": s.charAt(0).toUpperCase() + s.substr(1);
			case _: s;
		}

	// ---- written

	public static function set(el:Element, text:String)
		el.replaceChildren(lines(el.ownerDocument, text));

	public static function setOuter(el:Element, text:String) {
		var parent = el.parentNode;
		if (parent == null) throw new DOMException("The element has no parent.", "NoModificationAllowedError");
		var f = lines(el.ownerDocument, text), previous = el.previousSibling, after = el.nextSibling;
		if (f.firstChild == null) f.appendChild(el.ownerDocument.createTextNode(""));
		parent.replaceChild(f, el);
		join(after?.previousSibling ?? parent.lastChild);
		join(previous);
	}

	// (a text node and the one after it, one)
	static function join(n:Null<Node>) {
		var after = n?.nextSibling;
		if (after == null || n.nodeType != Node.TEXT_NODE || after.nodeType != Node.TEXT_NODE) return;
		(cast n : Text).data += (cast after : Text).data;
		after.parentNode.removeChild(after);
	}

	static function lines(doc:Document, text:String):DocumentFragment {
		var f = doc.createDocumentFragment();
		for (i => l in ~/\r\n|\r|\n/g.split(text)) {
			if (i > 0) f.appendChild(doc.createElement("br"));
			if (l != "") f.appendChild(doc.createTextNode(l));
		}
		return f;
	}
}
