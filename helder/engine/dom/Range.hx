package helder.engine.dom;

// The DOM's AbstractRange and StaticRange (dom.spec.whatwg.org, 5.2–5.4):
// a start and an end, each a node and an offset in it
@:allow(helder.engine.dom)
class AbstractRange {
	public var startContainer(default, null):Node;
	public var startOffset(default, null):Int;
	public var endContainer(default, null):Node;
	public var endOffset(default, null):Int;
	public var collapsed(get, never):Bool;
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	function new(startContainer, startOffset, endContainer, endOffset) {
		this.startContainer = startContainer;
		this.startOffset = startOffset;
		this.endContainer = endContainer;
		this.endOffset = endOffset;
	}

	function get_collapsed():Bool
		return startContainer == endContainer && startOffset == endOffset;
}

class StaticRange extends AbstractRange {
	public function new(startContainer:Node, startOffset:Int, endContainer:Node, endOffset:Int) {
		for (n in [startContainer, endContainer])
			if (n.nodeType == Node.DOCUMENT_TYPE_NODE || n.nodeType == Node.ATTRIBUTE_NODE) throw new DOMException("a doctype or an attribute", "InvalidNodeTypeError");
		super(startContainer, startOffset, endContainer, endOffset);
	}
}

// The DOM's Range (5.5): live, its boundary points kept where they were as
// the tree changes (the document's ranges, moved by Node's steps)
@:allow(helder.engine.dom)
class Range extends AbstractRange {
	public static inline var START_TO_START = 0;
	public static inline var START_TO_END = 1;
	public static inline var END_TO_END = 2;
	public static inline var END_TO_START = 3;

	public var commonAncestorContainer(get, never):Node;

	public function new(document:Document) {
		super(document, 0, document, 0);
		document.ranges.push(this);
	}

	function root():Node
		return startContainer.root();

	function get_commonAncestorContainer():Node {
		var c = startContainer;
		while (!c.contains(endContainer)) c = c.parentNode;
		return c;
	}

	// (a node's length, the spec's)
	static function length(n:Node):Int
		return switch n.nodeType {
			case Node.DOCUMENT_TYPE_NODE | Node.ATTRIBUTE_NODE: 0;
			case Node.TEXT_NODE | Node.CDATA_SECTION_NODE | Node.COMMENT_NODE | Node.PROCESSING_INSTRUCTION_NODE: (cast n : CharacterData).length;
			case _: Node.childCount(n);
		}

	// a boundary point's position relative to another: -1 before, 0 equal, 1 after
	static function compare(a:Node, ao:Int, b:Node, bo:Int):Int {
		if (a == b) return ao == bo ? 0 : ao < bo ? -1 : 1;
		if (Node.precedes(b, a)) return -compare(b, bo, a, ao);
		if (a.contains(b)) {
			var child = b;
			while (child.parentNode != a) child = child.parentNode;
			if (Node.index(child) < ao) return 1;
		}
		return -1;
	}

	function set(start:Bool, node:Node, offset:Int) {
		if (node.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype", "InvalidNodeTypeError");
		if (offset < 0 || offset > length(node)) throw new DOMException("offset past the node's length", "IndexSizeError");
		if (start) {
			if (node.root() != root() || compare(node, offset, endContainer, endOffset) > 0) {
				endContainer = node;
				endOffset = offset;
			}
			startContainer = node;
			startOffset = offset;
		} else {
			if (node.root() != root() || compare(node, offset, startContainer, startOffset) < 0) {
				startContainer = node;
				startOffset = offset;
			}
			endContainer = node;
			endOffset = offset;
		}
	}

	public function setStart(node:Node, offset:Int)
		set(true, node, offset);

	public function setEnd(node:Node, offset:Int)
		set(false, node, offset);

	static function parentOf(node:Node):Node {
		if (node.parentNode == null) throw new DOMException("no parent", "InvalidNodeTypeError");
		return node.parentNode;
	}

	public function setStartBefore(node:Node)
		set(true, parentOf(node), Node.index(node));

	public function setStartAfter(node:Node)
		set(true, parentOf(node), Node.index(node) + 1);

	public function setEndBefore(node:Node)
		set(false, parentOf(node), Node.index(node));

	public function setEndAfter(node:Node)
		set(false, parentOf(node), Node.index(node) + 1);

	public function collapse(toStart = false) {
		if (toStart) {
			endContainer = startContainer;
			endOffset = startOffset;
		} else {
			startContainer = endContainer;
			startOffset = endOffset;
		}
	}

	public function selectNode(node:Node) {
		var parent = parentOf(node), i = Node.index(node);
		startContainer = endContainer = parent;
		startOffset = i;
		endOffset = i + 1;
	}

	public function selectNodeContents(node:Node) {
		if (node.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype", "InvalidNodeTypeError");
		startContainer = endContainer = node;
		startOffset = 0;
		endOffset = length(node);
	}

	public function compareBoundaryPoints(how:Int, source:Range):Int {
		if (how < 0 || how > 3) throw new DOMException("not a comparison", "NotSupportedError");
		if (root() != source.root()) throw new DOMException("ranges in different trees", "WrongDocumentError");
		return switch how {
			case START_TO_START: compare(startContainer, startOffset, source.startContainer, source.startOffset);
			case START_TO_END: compare(endContainer, endOffset, source.startContainer, source.startOffset);
			case END_TO_END: compare(endContainer, endOffset, source.endContainer, source.endOffset);
			case _: compare(startContainer, startOffset, source.endContainer, source.endOffset);
		}
	}

	public function cloneRange():Range {
		var r = new Range(startContainer.doc);
		r.startContainer = startContainer;
		r.startOffset = startOffset;
		r.endContainer = endContainer;
		r.endOffset = endOffset;
		return r;
	}

	public function detach() {}

	public function isPointInRange(node:Node, offset:Int):Bool {
		if (node.root() != root()) return false;
		check(node, offset);
		return compare(node, offset, startContainer, startOffset) >= 0 && compare(node, offset, endContainer, endOffset) <= 0;
	}

	public function comparePoint(node:Node, offset:Int):Int {
		if (node.root() != root()) throw new DOMException("a node in another tree", "WrongDocumentError");
		check(node, offset);
		if (compare(node, offset, startContainer, startOffset) < 0) return -1;
		if (compare(node, offset, endContainer, endOffset) > 0) return 1;
		return 0;
	}

	static function check(node:Node, offset:Int) {
		if (node.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype", "InvalidNodeTypeError");
		if (offset < 0 || offset > length(node)) throw new DOMException("offset past the node's length", "IndexSizeError");
	}

	public function intersectsNode(node:Node):Bool {
		if (node.root() != root()) return false;
		var parent = node.parentNode;
		if (parent == null) return true;
		var i = Node.index(node);
		return compare(parent, i, endContainer, endOffset) < 0 && compare(parent, i + 1, startContainer, startOffset) > 0;
	}

	function contains(node:Node):Bool
		return node.root() == root() && compare(node, 0, startContainer, startOffset) > 0 && compare(node, length(node), endContainer, endOffset) < 0;

	function partial(node:Node):Bool {
		var s = node.contains(startContainer), e = node.contains(endContainer);
		return s != e;
	}

	public function toString():String {
		var s = startContainer, e = endContainer;
		if (s == e && isText(s)) return (cast s : CharacterData).data.substring(startOffset, endOffset);
		var buf = new StringBuf();
		if (isText(s)) buf.add((cast s : CharacterData).data.substr(startOffset));
		// (each Text node it contains, in tree order: under the common ancestor, start and end the same element too)
		var root = commonAncestorContainer;
		var n:Null<Node> = root;
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE && contains(n)) buf.add((cast n : CharacterData).data);
			n = Node.following(n, root);
		}
		if (isText(e)) buf.add((cast e : CharacterData).data.substring(0, endOffset));
		return buf.toString();
	}

	static inline function isText(n:Node):Bool
		return n.nodeType == Node.TEXT_NODE || n.nodeType == Node.CDATA_SECTION_NODE;

	static function isData(n:Node):Bool
		return isText(n) || n.nodeType == Node.COMMENT_NODE || n.nodeType == Node.PROCESSING_INSTRUCTION_NODE;

	public function deleteContents() {
		if (collapsed) return;
		var sn = startContainer, so = startOffset, en = endContainer, eo = endOffset;
		if (sn == en && isData(sn)) {
			(cast sn : CharacterData).replaceData(so, eo - so, "");
			return;
		}
		var doomed = [];
		var n:Null<Node> = commonAncestorContainer.firstChild;
		var top = commonAncestorContainer;
		while (n != null) {
			if (contains(n) && (n.parentNode == null || !contains(n.parentNode))) {
				doomed.push(n);
				n = Node.skip(n, top);
			} else n = Node.following(n, top);
		}
		var newNode:Node, newOffset:Int;
		if (sn.contains(en)) {
			newNode = sn;
			newOffset = so;
		} else {
			var ref = sn;
			while (ref.parentNode != null && !ref.parentNode.contains(en)) ref = ref.parentNode;
			newNode = ref.parentNode;
			newOffset = Node.index(ref) + 1;
		}
		if (isData(sn)) (cast sn : CharacterData).replaceData(so, length(sn) - so, "");
		for (d in doomed) if (d.parentNode != null) Node.remove(d);
		if (isData(en)) (cast en : CharacterData).replaceData(0, eo, "");
		startContainer = endContainer = newNode;
		startOffset = endOffset = newOffset;
	}

	public function extractContents():DocumentFragment
		return extract(true);

	public function cloneContents():DocumentFragment
		return extract(false);

	// (the spec's extract and clone the contents: move, or copy)
	function extract(move:Bool):DocumentFragment {
		var frag = startContainer.doc.createDocumentFragment();
		if (collapsed) return frag;
		var sn = startContainer, so = startOffset, en = endContainer, eo = endOffset;
		if (sn == en && isData(sn)) {
			var clone = sn.cloneNode(false);
			(cast clone : CharacterData).data = (cast sn : CharacterData).substringData(so, eo - so);
			Node.appendTo(frag, [clone]);
			if (move) (cast sn : CharacterData).replaceData(so, eo - so, "");
			return frag;
		}
		var common = commonAncestorContainer;
		var firstPartial:Null<Node> = null, lastPartial:Null<Node> = null;
		if (!sn.contains(en)) {
			var c = common.firstChild;
			while (c != null) {
				if (partial(c)) {
					firstPartial = c;
					break;
				}
				c = c.nextSibling;
			}
		}
		if (!en.contains(sn)) {
			var c = common.lastChild;
			while (c != null) {
				if (partial(c)) {
					lastPartial = c;
					break;
				}
				c = c.previousSibling;
			}
		}
		var contained = [];
		var c = common.firstChild;
		while (c != null) {
			if (contains(c)) {
				if (c.nodeType == Node.DOCUMENT_TYPE_NODE) throw new DOMException("a doctype in the range", "HierarchyRequestError");
				contained.push(c);
			}
			c = c.nextSibling;
		}
		var newNode = sn, newOffset = so;
		if (move && !sn.contains(en)) {
			var ref = sn;
			while (ref.parentNode != null && !ref.parentNode.contains(en)) ref = ref.parentNode;
			newNode = ref.parentNode;
			newOffset = Node.index(ref) + 1;
		}
		if (firstPartial != null && isData(firstPartial)) {
			var clone = sn.cloneNode(false);
			(cast clone : CharacterData).data = (cast sn : CharacterData).substringData(so, length(sn) - so);
			Node.appendTo(frag, [clone]);
			if (move) (cast sn : CharacterData).replaceData(so, length(sn) - so, "");
		} else if (firstPartial != null) {
			var clone = firstPartial.cloneNode(false);
			Node.appendTo(frag, [clone]);
			var sub = new Range(sn.doc);
			sub.startContainer = sn;
			sub.startOffset = so;
			sub.endContainer = firstPartial;
			sub.endOffset = length(firstPartial);
			var inner = sub.extract(move);
			sub.drop();
			Node.appendTo(clone, [inner]);
		}
		for (k in contained) {
			if (move) Node.appendTo(frag, [k]);
			else Node.appendTo(frag, [k.cloneNode(true)]);
		}
		if (lastPartial != null && isData(lastPartial)) {
			var clone = en.cloneNode(false);
			(cast clone : CharacterData).data = (cast en : CharacterData).substringData(0, eo);
			Node.appendTo(frag, [clone]);
			if (move) (cast en : CharacterData).replaceData(0, eo, "");
		} else if (lastPartial != null) {
			var clone = lastPartial.cloneNode(false);
			Node.appendTo(frag, [clone]);
			var sub = new Range(en.doc);
			sub.startContainer = lastPartial;
			sub.startOffset = 0;
			sub.endContainer = en;
			sub.endOffset = eo;
			var inner = sub.extract(move);
			sub.drop();
			Node.appendTo(clone, [inner]);
		}
		if (move) {
			startContainer = endContainer = newNode;
			startOffset = endOffset = newOffset;
		}
		return frag;
	}

	public function insertNode(node:Node) {
		var sn = startContainer;
		if (sn.nodeType == Node.PROCESSING_INSTRUCTION_NODE || sn.nodeType == Node.COMMENT_NODE || isText(sn) && sn.parentNode == null || sn == node)
			throw new DOMException("can't insert there", "HierarchyRequestError");
		var ref:Null<Node> = isText(sn) ? sn : childAt(sn, startOffset);
		var parent = ref == null ? sn : ref.parentNode;
		Node.ensurePreInsertValidity(node, parent, ref, null, false);
		if (isText(sn)) ref = (cast sn : Text).splitText(startOffset);
		if (node == ref) ref = ref.nextSibling;
		if (node.parentNode != null) Node.remove(node);
		var newOffset = ref == null ? length(parent) : Node.index(ref);
		newOffset += node.nodeType == Node.DOCUMENT_FRAGMENT_NODE ? length(node) : 1;
		Node.preInsert(node, parent, ref);
		if (collapsed) {
			endContainer = parent;
			endOffset = newOffset;
		}
	}

	// (DOM Parsing 2.6: markup parsed as its start's element would, the html element as its body)
	public function createContextualFragment(html:String):DocumentFragment {
		var n = startContainer, doc = n.ownerDocument ?? cast n;
		var el:Null<Element> = n.nodeType == Node.ELEMENT_NODE ? cast n : n.parentElement;
		if (el == null || el.isHTML(Tags.HTML) && doc.isHTML) el = doc.createElement("body");
		return Dom.parseFragment(html, el);
	}

	public function surroundContents(newParent:Node) {
		var n:Null<Node> = commonAncestorContainer.firstChild;
		var top = commonAncestorContainer;
		while (n != null) {
			if (n.nodeType != Node.TEXT_NODE && partial(n)) throw new DOMException("a partially selected node", "InvalidStateError");
			n = Node.following(n, top);
		}
		if (newParent.nodeType == Node.DOCUMENT_NODE || newParent.nodeType == Node.DOCUMENT_TYPE_NODE || newParent.nodeType == Node.DOCUMENT_FRAGMENT_NODE)
			throw new DOMException("not a parent for the range's contents", "InvalidNodeTypeError");
		var fragment = extractContents();
		if (newParent.firstChild != null) Node.replaceAll(null, newParent);
		insertNode(newParent);
		Node.appendTo(newParent, [fragment]);
		selectNode(newParent);
	}

	static function childAt(n:Node, i:Int):Null<Node> {
		var c = n.firstChild;
		while (c != null && i-- > 0) c = c.nextSibling;
		return c;
	}

	// (no longer live: dropped from its document's ranges)
	function drop()
		startContainer.doc.ranges.remove(this);

	// ---- the tree's steps that move live ranges

	static function replacedData(node:Node, offset:Int, count:Int, data:Int) {
		for (r in node.doc.ranges) {
			if (r.startContainer == node && r.startOffset > offset)
				r.startOffset = r.startOffset <= offset + count ? offset : r.startOffset + data - count;
			if (r.endContainer == node && r.endOffset > offset)
				r.endOffset = r.endOffset <= offset + count ? offset : r.endOffset + data - count;
		}
	}

	static function split(node:Node, offset:Int, copy:Node, parent:Null<Node>) {
		var i = parent == null ? -1 : Node.index(node);
		for (r in node.doc.ranges) {
			if (r.startContainer == node && r.startOffset > offset) {
				r.startContainer = copy;
				r.startOffset -= offset;
			}
			if (r.endContainer == node && r.endOffset > offset) {
				r.endContainer = copy;
				r.endOffset -= offset;
			}
			if (parent != null) {
				if (r.startContainer == parent && r.startOffset == i + 1) r.startOffset++;
				if (r.endContainer == parent && r.endOffset == i + 1) r.endOffset++;
			}
		}
	}

	static function inserted(parent:Node, child:Null<Node>, count:Int) {
		if (child == null) return;
		var i = Node.index(child);
		for (r in parent.doc.ranges) {
			if (r.startContainer == parent && r.startOffset > i) r.startOffset += count;
			if (r.endContainer == parent && r.endOffset > i) r.endOffset += count;
		}
	}

	static function removing(node:Node, parent:Node) {
		var i = Node.index(node);
		for (r in node.doc.ranges) {
			if (node.contains(r.startContainer)) {
				r.startContainer = parent;
				r.startOffset = i;
			}
			if (node.contains(r.endContainer)) {
				r.endContainer = parent;
				r.endOffset = i;
			}
			if (r.startContainer == parent && r.startOffset > i) r.startOffset--;
			if (r.endContainer == parent && r.endOffset > i) r.endOffset--;
		}
	}

	// (normalize's: node's following text siblings merged into it, at length)
	static function merging(node:Node, length:Int) {
		var current = node.nextSibling;
		while (current != null && current.nodeType == Node.TEXT_NODE) {
			var i = Node.index(current);
			for (r in node.doc.ranges) {
				if (r.startContainer == current) {
					r.startContainer = node;
					r.startOffset += length;
				}
				if (r.endContainer == current) {
					r.endContainer = node;
					r.endOffset += length;
				}
				if (r.startContainer == current.parentNode && r.startOffset == i) {
					r.startContainer = node;
					r.startOffset = length;
				}
				if (r.endContainer == current.parentNode && r.endOffset == i) {
					r.endContainer = node;
					r.endOffset = length;
				}
			}
			length += (cast current : CharacterData).length;
			current = current.nextSibling;
		}
	}
}
