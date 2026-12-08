package helder.engine.ui.box;

import helder.engine.dom.CharacterData;
import helder.engine.dom.Document;
import helder.engine.dom.DomObserver;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.Slots;

// A live document's changes since its view's last update (DocumentView.watch):
// its observer, handing each change to its styles' tracker (the elements to
// style again: the cascade's by its invalidation sets, CssRestyle) and keeping
// what else it changes of the box tree: children inserted or removed, an
// attribute boxes read (an image's src, a cell's span), a text changed.
class DocumentChanges implements DomObserver {
	public final restyle:DocumentStyles.DocumentRestyle;
	// the box tree is to be made again (in part: the nodes added and taken,
	// where they are no more than SPLICED)
	public var structure(default, null) = false;
	// the nodes inserted and removed (with their parent), in order; null: too many, the tree made again
	public var added(default, null):Null<Array<Node>> = [];
	public var taken(default, null):Null<Array<{parent:Node, node:Node}>> = [];

	static inline var SPLICED = 65536;
	// the texts changed, once each
	public final texts:Array<CharacterData> = [];
	// a <style>'s or a stylesheet <link>'s change (one added or taken, its text, its media, href, rel, type): the
	// document's sheets read again, everything styled again (DocumentView.update)
	public var sheets(default, null) = false;
	// connected outermost <svg> roots whose subtree changed (DocumentView's per-SVG epochs & in-place refresh)
	public final svgDirty:Array<Element> = [];
	// nodes removed from inside an inline <svg> (their cached styles dropped on update)
	public final svgGone:Array<Node> = [];
	// elements whose box-reading attribute changed (rebuilt individually instead of rebuilding the whole tree)
	public final attrRebuilt:Array<Element> = [];
	// inserted subtrees awaiting deferred UA control attachment in DocumentView.update()
	public final controlNodes:Array<Node> = [];
	public var controlsAll(default, null) = false;
	// the changes seen, of any kind (what the accessibility tree reads: aria-* too)
	public var count(default, null) = 0;

	public static inline var SVG = "http://www.w3.org/2000/svg";

	// outermost connected SVG ancestor element of n (null if n is not inside an inline SVG)
	public static function svgRoot(n:Node):Null<Element> {
		var cur:Null<Node> = n, root:Null<Element> = null;
		while (cur != null && cur.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast cur;
			if (el.namespaceURI != SVG) break;
			root = el;
			cur = el.parentNode;
		}
		return root;
	}

	inline function markSvg(n:Null<Node>) {
		if (n == null) return;
		var r = svgRoot(n);
		if (r != null && svgDirty.indexOf(r) < 0) svgDirty.push(r);
	}

	final document:Document;
	// the hosts whose shadow trees changed: styled and their boxes made again
	public final hosts:Array<Element> = [];
	var lastSheetVersion = 0;

	public function new(document:Document, styles:DocumentStyles, count = 0) {
		this.count = count;
		this.document = document;
		lastSheetVersion = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		restyle = styles.tracker(document);
		document.observer = this;
	}

	public function detach()
		if (document.observer == this) document.observer = null;

	public var sheetsChanged(get, never):Bool;

	inline function get_sheetsChanged():Bool
		return sheets || document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion != lastSheetVersion;

	public function dirty():Bool
		return sheetsChanged || hosts.length > 0 || structure || texts.length > 0 || svgDirty.length > 0 || attrRebuilt.length > 0
			|| controlsAll || controlNodes.length > 0 || restyle.dirty();

	public function clear() {
		restyle.clear();
		structure = false;
		sheets = false;
		svgDirty.resize(0);
		svgGone.resize(0);
		attrRebuilt.resize(0);
		controlNodes.resize(0);
		controlsAll = false;
		lastSheetVersion = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		hosts.resize(0);
		added = [];
		taken = [];
		remade.resize(0);
		texts.resize(0);
	}

	public function inserted(parent:Node, node:Node) {
		if (!parent.isConnected) return;
		count++;
		if (DocumentView.controls != null && !controlsAll) {
			var needs = (node.nodeFlags & Node.FLAG_CONTROL) != 0
				|| (parent.nodeType == Node.ELEMENT_NODE && (cast parent : Element).localName == "details");
			if (needs) {
				if (controlNodes.length < SPLICED) controlNodes.push(node)
				else {
					controlsAll = true;
					controlNodes.resize(0);
				}
			}
		}
		if (!sheets && (sheet(parent) || holds(node)) && Slots.rootShadow(parent) == null) sheets = true;
		restyle.inserted(parent, node);
		if (parent.nodeType == Node.ELEMENT_NODE && (cast parent : Element).namespaceURI == SVG) {
			markSvg(parent);
			return;
		}
		if (node.nodeType == Node.COMMENT_NODE) return;
		structure = true;
		if (added != null) if (added.length < SPLICED) added.push(node) else added = null;
	}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>) {
		if (!parent.isConnected) return;
		count++;
		if (!sheets && (sheet(parent) || holds(node)) && Slots.rootShadow(parent) == null) sheets = true;
		restyle.removed(parent, node, previous, next);
		if (parent.nodeType == Node.ELEMENT_NODE && (cast parent : Element).namespaceURI == SVG) {
			markSvg(parent);
			svgGone.push(node);
			return;
		}
		if (node.nodeType == Node.COMMENT_NODE) return;
		structure = true;
		if (taken != null) if (taken.length < SPLICED) taken.push({parent: parent, node: node}) else taken = null;
	}

	public function attributeChanged(el:Element, namespace:Null<String>, localName:String, old:Null<String>, value:Null<String>) {
		if (!el.isConnected) return;
		if (old != null && value != null && old == value) return;
		count++;
		restyle.attributeChanged(el, namespace, localName, old, value);
		if (sheet(el) && SHEET_ATTRIBUTES.exists(localName)) sheetChanged(el);
		if (el.namespaceURI == SVG) {
			markSvg(el);
			return;
		}
		// (what the cascade alone reads: styled again; table spans rebuild the tree; other box-reading attributes rebuild el alone)
		if (namespace != null || !STYLED.exists(localName) && !StringTools.startsWith(localName, "data-")
			&& !StringTools.startsWith(localName, "aria-")) {
			if (el.namespaceURI == HTML && namespace == null) {
				if (BOXES.exists(localName)) remake(localName == "value" && el.localName == "li" && el.parentElement != null ? el.parentElement : el);
			} else remake(svgRoot(el) ?? el);
		}
	}

	// the elements whose boxes an attribute changed: made again (DocumentView.rebuild)
	public final remade:Array<Element> = [];

	function remake(el:Element) {
		structure = true;
		if (remade.indexOf(el) < 0) remade.push(el);
	}

	static inline var HTML = "http://www.w3.org/1999/xhtml";
	// (the HTML attributes an element's boxes are made from, its controls' too; any other is the cascade's alone)
	static final BOXES = [for (k in ["src", "srcset", "sizes", "width", "height", "colspan", "rowspan", "span", "start", "value", "reversed", "type", "open", "size",
		"rows", "cols", "wrap", "placeholder", "multiple", "label", "selected", "checked", "disabled", "readonly", "min", "max", "step", "low", "high", "optimum",
		"poster", "alt", "data", "srcdoc", "controls", "media", "loading", "slot", "name", "contenteditable", "popover", "accept", "maxlength",
		// (ReplacedContent.set: the content drawn in its place)
		"helder-replaced"]) k => true];

	static final SHEET_ATTRIBUTES = ["media" => true, "href" => true, "rel" => true, "type" => true, "disabled" => true];

	function sheetChanged(n:Node) {
		var root = Slots.rootShadow(n);
		if (root == null) sheets = true else root.sheetsChanged();
	}

	// (a <style>, or a <link> that may be a stylesheet's)
	static function sheet(n:Node):Bool {
		if (n.nodeType != Node.ELEMENT_NODE) return false;
		var name = (cast n : Element).localName;
		return name == "style" || name == "link";
	}

	// (a node that is one or holds one; a shadow tree's are its root's: shadowChanged)
	static function holds(n:Node):Bool {
		if ((n.nodeFlags & Node.FLAG_SHEET) == 0) return false;
		if (sheet(n)) return true;
		var c = n.firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE && (c.nodeFlags & Node.FLAG_SHEET) != 0 && holds(c)) return true;
			c = c.nextSibling;
		}
		return false;
	}

	static final STYLED = [
		"class" => true, "id" => true, "style" => true, "title" => true, "href" => true, "role" => true, "tabindex" => true,
		"lang" => true, "dir" => true, "hidden" => true, "part" => true, "exportparts" => true,
		"for" => true, "name" => true, "target" => true, "rel" => true, "alt" => true, "download" => true,
		"autocomplete" => true, "autofocus" => true, "spellcheck" => true, "contenteditable" => true, "draggable" => true,
		"translate" => true, "accesskey" => true, "inputmode" => true, "enterkeyhint" => true, "novalidate" => true,
		"action" => true, "method" => true, "enctype" => true, "accept" => true, "pattern" => true, "maxlength" => true,
		"minlength" => true, "required" => true, "wrap" => true, "decoding" => true, "crossorigin" => true,
		"referrerpolicy" => true, "integrity" => true, "async" => true, "defer" => true, "nonce" => true,
		"itemprop" => true, "itemscope" => true, "itemtype" => true, "property" => true, "slot" => true,
		"inert" => true, "popover" => true, "popovertarget" => true, "popovertargetaction" => true,
		"datetime" => true, "cite" => true, "scope" => true, "headers" => true, "abbr" => true,
		"sandbox" => true, "allow" => true, "allowfullscreen" => true, "frameborder" => true,
		"playsinline" => true, "controls" => true, "autoplay" => true, "loop" => true, "muted" => true,
		"preload" => true, "usemap" => true, "ismap" => true, "shape" => true, "coords" => true, "ping" => true
	];

	public function dataChanged(node:CharacterData) {
		if (!node.isConnected) return;
		count++;
		if (node.parentNode != null && sheet(node.parentNode)) sheetChanged(node);
		restyle.dataChanged(node);
		if (node.parentNode != null && node.parentNode.nodeType == Node.ELEMENT_NODE && (cast node.parentNode : Element).namespaceURI == SVG) {
			markSvg(node.parentNode);
			return;
		}
		if (node.nodeType == Node.TEXT_NODE || node.nodeType == Node.CDATA_SECTION_NODE) {
			if (texts.indexOf(node) < 0) texts.push(node);
		}
	}

	public function stateChanged(el:Element, old:Int, value:Int) {
		if (!el.isConnected) return;
		// (a hover's or a press's: nothing the accessibility tree reads)
		if ((old ^ value) & ~(helder.engine.dom.ElementState.HOVER | helder.engine.dom.ElementState.ACTIVE) != 0) count++;
		if (el.namespaceURI == SVG) markSvg(el);
		restyle.stateChanged(el, old, value);
	}

	public function shadowChanged(host:Element) {
		count++;
		if (hosts.length == 0 || hosts[hosts.length - 1] != host) hosts.push(host);
	}
}
