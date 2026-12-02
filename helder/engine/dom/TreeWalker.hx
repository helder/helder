package helder.engine.dom;

// The DOM's TreeWalker (dom.spec.whatwg.org, 6.2): a current node moved
// through the tree under root, by what whatToShow and the filter accept
@:allow(helder.engine.dom)
class TreeWalker extends NodeFilter.Traversal {
	public var currentNode:Node;

	function new(root:Node, whatToShow:Int, filter:Null<Node->Int>) {
		super(root, whatToShow, filter);
		currentNode = root;
	}

	public function parentNode():Null<Node> {
		var node = currentNode;
		while (node != null && node != root) {
			node = node.parentNode;
			if (node != null && accept(node) == NodeFilter.FILTER_ACCEPT) return currentNode = node;
		}
		return null;
	}

	public function firstChild():Null<Node>
		return children(true);

	public function lastChild():Null<Node>
		return children(false);

	public function previousSibling():Null<Node>
		return siblings(false);

	public function nextSibling():Null<Node>
		return siblings(true);

	function children(first:Bool):Null<Node> {
		var node = first ? currentNode.firstChild : currentNode.lastChild;
		while (node != null) {
			var r = accept(node);
			if (r == NodeFilter.FILTER_ACCEPT) return currentNode = node;
			if (r == NodeFilter.FILTER_SKIP) {
				var child = first ? node.firstChild : node.lastChild;
				if (child != null) {
					node = child;
					continue;
				}
			}
			while (node != null) {
				var sibling = first ? node.nextSibling : node.previousSibling;
				if (sibling != null) {
					node = sibling;
					break;
				}
				var parent = node.parentNode;
				if (parent == null || parent == root || parent == currentNode) return null;
				node = parent;
			}
		}
		return null;
	}

	function siblings(next:Bool):Null<Node> {
		var node = currentNode;
		if (node == root) return null;
		while (true) {
			var sibling = next ? node.nextSibling : node.previousSibling;
			while (sibling != null) {
				node = sibling;
				var r = accept(node);
				if (r == NodeFilter.FILTER_ACCEPT) return currentNode = node;
				sibling = next ? node.firstChild : node.lastChild;
				if (r == NodeFilter.FILTER_REJECT || sibling == null) sibling = next ? node.nextSibling : node.previousSibling;
			}
			node = node.parentNode;
			if (node == null || node == root) return null;
			if (accept(node) == NodeFilter.FILTER_ACCEPT) return null;
		}
	}

	public function previousNode():Null<Node> {
		var node = currentNode;
		while (node != root) {
			var sibling = node.previousSibling;
			while (sibling != null) {
				node = sibling;
				var r = accept(node);
				while (r != NodeFilter.FILTER_REJECT && node.lastChild != null) {
					node = node.lastChild;
					r = accept(node);
				}
				if (r == NodeFilter.FILTER_ACCEPT) return currentNode = node;
				sibling = node.previousSibling;
			}
			if (node == root || node.parentNode == null) return null;
			node = node.parentNode;
			if (accept(node) == NodeFilter.FILTER_ACCEPT) return currentNode = node;
		}
		return null;
	}

	public function nextNode():Null<Node> {
		var node = currentNode, r = NodeFilter.FILTER_ACCEPT;
		while (true) {
			while (r != NodeFilter.FILTER_REJECT && node.firstChild != null) {
				node = node.firstChild;
				r = accept(node);
				if (r == NodeFilter.FILTER_ACCEPT) return currentNode = node;
			}
			var sibling:Null<Node> = null, temp:Null<Node> = node;
			while (temp != null) {
				if (temp == root) return null;
				sibling = temp.nextSibling;
				if (sibling != null) {
					node = sibling;
					break;
				}
				temp = temp.parentNode;
			}
			if (temp == null) return null;
			r = accept(node);
			if (r == NodeFilter.FILTER_ACCEPT) return currentNode = node;
		}
	}
}
