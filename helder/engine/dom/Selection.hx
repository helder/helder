package helder.engine.dom;

// The Selection API's selection (W3C): a document's one range, or none,
// and its direction; the anchor and the focus its ends as the direction
// says. The range is the live one given or made (a DOM change moves it).
// Made when first asked for (Document.getSelection); what shows the
// document (its Page) is told of each change and sets its own (a pointer's
// drag) into it (Document.selecting).
@:allow(helder.engine.dom)
class Selection {
	public var rangeCount(get, never):Int;
	public var anchorNode(get, never):Null<Node>;
	public var anchorOffset(get, never):Int;
	public var focusNode(get, never):Null<Node>;
	public var focusOffset(get, never):Int;
	public var isCollapsed(get, never):Bool;
	// "None", "Caret" or "Range"
	public var type(get, never):String;
	// "forward", "backward" or "none"
	public var direction(get, never):String;

	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	final doc:Document;
	var range:Null<Range> = null;
	// (1 forwards, -1 backwards, 0 directionless)
	var forwards = 0;
	// (telling what shows it: its own change not set back)
	var telling = false;

	function new(doc:Document) {
		this.doc = doc;
		doc.selecting = (a, ao, f, fo) -> if (!telling) {
			if (a == null || f == null) removeAllRanges() else setBaseAndExtent(a, ao, f, fo);
		};
	}

	inline function get_rangeCount():Int
		return range == null ? 0 : 1;

	function get_anchorNode():Null<Node>
		return range == null ? null : forwards < 0 ? range.endContainer : range.startContainer;

	function get_anchorOffset():Int
		return range == null ? 0 : forwards < 0 ? range.endOffset : range.startOffset;

	function get_focusNode():Null<Node>
		return range == null ? null : forwards < 0 ? range.startContainer : range.endContainer;

	function get_focusOffset():Int
		return range == null ? 0 : forwards < 0 ? range.startOffset : range.endOffset;

	function get_isCollapsed():Bool
		return range == null || range.collapsed;

	function get_type():String
		return range == null ? "None" : range.collapsed ? "Caret" : "Range";

	function get_direction():String
		return range == null || forwards == 0 ? "none" : forwards > 0 ? "forward" : "backward";

	public function getRangeAt(index:Int):Range {
		if (index != 0 || range == null) throw new DOMException("The index is not in the allowed range.", "IndexSizeError");
		return range;
	}

	// (the range itself, live: none when there is one, or of another document)
	public function addRange(r:Range) {
		if (r.root() != doc || range != null) return;
		set(r, 0);
	}

	public function removeRange(r:Range) {
		if (r != range) throw new DOMException("The given range isn't in document.", "NotFoundError");
		set(null, 0);
	}

	public function removeAllRanges()
		set(null, 0);

	public function empty()
		removeAllRanges();

	// collapse (setPosition): a caret at (node, offset); null none
	public function collapse(node:Null<Node>, offset = 0) {
		if (node == null) {
			removeAllRanges();
			return;
		}
		Range.check(node, offset);
		if (node.root() != doc) return;
		var r = new Range(doc);
		r.setStart(node, offset);
		set(r, 0);
	}

	public function setPosition(node:Null<Node>, offset = 0)
		collapse(node, offset);

	public function collapseToStart() {
		if (range == null) throw new DOMException("There is no selection to collapse.", "InvalidStateError");
		collapse(range.startContainer, range.startOffset);
	}

	public function collapseToEnd() {
		if (range == null) throw new DOMException("There is no selection to collapse.", "InvalidStateError");
		collapse(range.endContainer, range.endOffset);
	}

	// extend: the focus moved to (node, offset), the anchor kept
	public function extend(node:Node, offset = 0) {
		if (node.root() != doc) return;
		if (range == null) throw new DOMException("There is no selection to extend.", "InvalidStateError");
		Range.check(node, offset);
		var a = anchorNode, ao = anchorOffset;
		var r = new Range(doc);
		if (a.root() != node.root()) {
			r.setStart(node, offset);
			r.setEnd(node, offset);
			set(r, 1);
		} else if (Range.compare(a, ao, node, offset) <= 0) {
			r.setStart(a, ao);
			r.setEnd(node, offset);
			set(r, 1);
		} else {
			r.setStart(node, offset);
			r.setEnd(a, ao);
			set(r, -1);
		}
	}

	public function setBaseAndExtent(anchorNode:Node, anchorOffset:Int, focusNode:Node, focusOffset:Int) {
		Range.check(anchorNode, anchorOffset);
		Range.check(focusNode, focusOffset);
		if (anchorNode.root() != doc || focusNode.root() != doc) return;
		var r = new Range(doc);
		if (Range.compare(anchorNode, anchorOffset, focusNode, focusOffset) <= 0) {
			r.setStart(anchorNode, anchorOffset);
			r.setEnd(focusNode, focusOffset);
			set(r, 1);
		} else {
			r.setStart(focusNode, focusOffset);
			r.setEnd(anchorNode, anchorOffset);
			set(r, -1);
		}
	}

	public function selectAllChildren(node:Node) {
		if (node.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype", "InvalidNodeTypeError");
		if (node.root() != doc) return;
		var count = 0;
		var c = node.firstChild;
		while (c != null) {
			count++;
			c = c.nextSibling;
		}
		var r = new Range(doc);
		r.setStart(node, 0);
		r.setEnd(node, count);
		set(r, 1);
	}

	public function deleteFromDocument()
		if (range != null) range.deleteContents();

	// whether node is in it (allowPartial: any part of it)
	public function containsNode(node:Node, allowPartial = false):Bool {
		if (range == null || node.root() != doc) return false;
		var n = Range.length(node);
		return allowPartial ? Range.compare(range.startContainer, range.startOffset, node, n) <= 0
			&& Range.compare(range.endContainer, range.endOffset, node, 0) >= 0 : Range.compare(range.startContainer, range.startOffset, node, 0) <= 0
			&& Range.compare(range.endContainer, range.endOffset, node, n) >= 0;
	}

	public function getComposedRanges(shadowRoots:Array<ShadowRoot>):Array<Range.StaticRange> {
		if (range == null) return [];
		var sn = range.startContainer, so = range.startOffset;
		var en = range.endContainer, eo = range.endOffset;
		while (true) {
			var r = sn.root();
			if (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
				var sr:ShadowRoot = cast r;
				if (shadowRoots.contains(sr)) break;
				var host = sr.host;
				if (host == null || host.parentNode == null) break;
				so = Node.index(host);
				sn = host.parentNode;
			} else break;
		}
		while (true) {
			var r = en.root();
			if (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
				var sr:ShadowRoot = cast r;
				if (shadowRoots.contains(sr)) break;
				var host = sr.host;
				if (host == null || host.parentNode == null) break;
				eo = Node.index(host) + 1;
				en = host.parentNode;
			} else break;
		}
		return [new Range.StaticRange(sn, so, en, eo)];
	}

	public function toString():String
		return range == null ? "" : range.toString();

	// (hook for scheduling document selectionchange task)
	public static var onChange:Null<Document->Void> = null;

	// (its range and direction set, what shows the document told)
	function set(r:Null<Range>, direction:Int) {
		var changed = (range == null) != (r == null)
			|| (r != null && (range.startContainer != r.startContainer || range.startOffset != r.startOffset
				|| range.endContainer != r.endContainer || range.endOffset != r.endOffset));
		range = r;
		forwards = direction;
		if (changed && onChange != null) onChange(doc);
		if (doc.host == null) return;
		telling = true;
		doc.host.selectionChanged(anchorNode, anchorOffset, focusNode, focusOffset);
		telling = false;
	}
}
