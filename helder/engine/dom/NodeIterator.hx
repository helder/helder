package helder.engine.dom;

// The DOM's NodeIterator (dom.spec.whatwg.org, 6.1): a position between
// nodes in tree order under root, kept when nodes before it are removed
@:allow(helder.engine.dom)
class NodeIterator extends NodeFilter.Traversal {
	public var referenceNode(default, null):Node;
	public var pointerBeforeReferenceNode(default, null) = true;

	function new(root:Node, whatToShow:Int, filter:Null<Node->Int>) {
		super(root, whatToShow, filter);
		referenceNode = root;
		root.doc.iterators.push(this);
	}

	public function nextNode():Null<Node>
		return traverse(true);

	public function previousNode():Null<Node>
		return traverse(false);

	public function detach() {}

	function traverse(next:Bool):Null<Node> {
		var node = referenceNode, before = pointerBeforeReferenceNode;
		while (true) {
			if (next) {
				if (!before) {
					node = following(node);
					if (node == null) return null;
				} else before = false;
			} else {
				if (before) {
					if (node == root) return null;
					node = preceding(node);
				} else before = true;
			}
			if (accept(node) == NodeFilter.FILTER_ACCEPT) break;
		}
		referenceNode = node;
		pointerBeforeReferenceNode = before;
		return node;
	}

	function following(n:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != root) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
			if (n == null) return null;
		}
		return null;
	}

	function preceding(n:Node):Node {
		var p = n.previousSibling;
		if (p == null) return n.parentNode;
		while (p.lastChild != null) p = p.lastChild;
		return p;
	}

	// (the spec's pre-removing steps: toBeRemoved is leaving the tree)
	function removing(toBeRemoved:Node) {
		if (!toBeRemoved.contains(referenceNode) || toBeRemoved == root) return;
		if (toBeRemoved.contains(root)) return;
		if (pointerBeforeReferenceNode) {
			var n:Null<Node> = toBeRemoved;
			// (the first node following toBeRemoved, not inside it)
			var after:Null<Node> = null;
			while (n != null && n != root) {
				if (n.nextSibling != null) {
					after = n.nextSibling;
					break;
				}
				n = n.parentNode;
			}
			if (after != null) {
				referenceNode = after;
				return;
			}
			pointerBeforeReferenceNode = false;
		}
		var prev = toBeRemoved.previousSibling;
		if (prev == null) referenceNode = toBeRemoved.parentNode;
		else {
			while (prev.lastChild != null) prev = prev.lastChild;
			referenceNode = prev;
		}
	}
}
