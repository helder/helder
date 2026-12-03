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
	// the changes seen, of any kind (what the accessibility tree reads: aria-* too)
	public var count(default, null) = 0;

	final document:Document;
	var lastSheetVersion = 0;
	var lastShadowVersion = 0;

	public function new(document:Document, styles:DocumentStyles) {
		this.document = document;
		lastSheetVersion = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		lastShadowVersion = document.shadowVersion;
		restyle = styles.tracker(document);
		document.observer = this;
	}

	public function detach()
		if (document.observer == this) document.observer = null;

	public var sheetsChanged(get, never):Bool;

	inline function get_sheetsChanged():Bool
		return sheets || document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion != lastSheetVersion;

	public var shadowChanged(get, never):Bool;

	inline function get_shadowChanged():Bool
		return document.shadowVersion != lastShadowVersion;

	public function dirty():Bool
		return sheetsChanged || shadowChanged || structure || texts.length > 0 || restyle.dirty();

	public function clear() {
		restyle.clear();
		structure = false;
		sheets = false;
		lastSheetVersion = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		lastShadowVersion = document.shadowVersion;
		added = [];
		taken = [];
		texts.resize(0);
	}

	public function inserted(parent:Node, node:Node) {
		count++;
		if (DocumentView.controls != null) @:privateAccess DocumentView.quietly(node);
		if (!sheets && (sheet(parent) || holds(node))) sheets = true;
		restyle.inserted(parent, node);
		if (node.nodeType == Node.COMMENT_NODE) return;
		structure = true;
		if (added != null) if (added.length < SPLICED) added.push(node) else added = null;
	}

	public function removed(parent:Node, node:Node, previous:Null<Node>, next:Null<Node>) {
		count++;
		if (!sheets && (sheet(parent) || holds(node))) sheets = true;
		restyle.removed(parent, node, previous, next);
		if (node.nodeType == Node.COMMENT_NODE) return;
		structure = true;
		if (taken != null) if (taken.length < SPLICED) taken.push({parent: parent, node: node}) else taken = null;
	}

	public function attributeChanged(el:Element, namespace:Null<String>, localName:String, old:Null<String>, value:Null<String>) {
		count++;
		restyle.attributeChanged(el, namespace, localName, old, value);
		if (sheet(el) && SHEET_ATTRIBUTES.exists(localName)) sheets = true;
		// (what the cascade alone reads: styled again; the rest (src, colspan, start...) the boxes' too)
		if (namespace != null || !STYLED.exists(localName) && !StringTools.startsWith(localName, "data-")
			&& !StringTools.startsWith(localName, "aria-")) {
			structure = true;
			// (not a splice: the tree made again)
			added = null;
		}
	}

	static final SHEET_ATTRIBUTES = ["media" => true, "href" => true, "rel" => true, "type" => true, "disabled" => true];

	// (a <style>, or a <link> that may be a stylesheet's)
	static function sheet(n:Node):Bool {
		if (n.nodeType != Node.ELEMENT_NODE) return false;
		var name = (cast n : Element).localName;
		return name == "style" || name == "link";
	}

	// (a node that is one or holds one, including inside attached shadow roots)
	static function holds(n:Node):Bool {
		if (sheet(n)) return true;
		if (Node.shadows != null) {
			var sr = Slots.shadowOf(n);
			if (sr != null && holds(sr)) return true;
		}
		var c = n.firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE && holds(c)) return true;
			c = c.nextSibling;
		}
		return false;
	}

	static final STYLED = ["class" => true, "id" => true, "style" => true, "title" => true, "href" => true, "role" => true, "tabindex" => true,
		"lang" => true, "dir" => true, "hidden" => true, "part" => true, "exportparts" => true];

	public function dataChanged(node:CharacterData) {
		count++;
		if (node.parentNode != null && sheet(node.parentNode)) sheets = true;
		restyle.dataChanged(node);
		if (node.nodeType == Node.TEXT_NODE || node.nodeType == Node.CDATA_SECTION_NODE) {
			if (texts.indexOf(node) < 0) texts.push(node);
		}
	}

	public function stateChanged(el:Element, old:Int, value:Int) {
		// (a hover's or a press's: nothing the accessibility tree reads)
		if ((old ^ value) & ~(helder.engine.dom.ElementState.HOVER | helder.engine.dom.ElementState.ACTIVE) != 0) count++;
		restyle.stateChanged(el, old, value);
	}
}
