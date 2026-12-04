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

	var cand:Null<Node> = null;
	var candBefore = false;

	function traverse(next:Bool):Null<Node> {
		cand = referenceNode;
		candBefore = pointerBeforeReferenceNode;
		try {
			while (true) {
				if (next) {
					if (!candBefore) {
						cand = following(cand);
						if (cand == null) return null;
					} else candBefore = false;
				} else {
					if (candBefore) {
						if (cand == root) {
							cand = null;
							return null;
						}
						cand = preceding(cand);
					} else candBefore = true;
				}
				var filtered = cand;
				if (accept(filtered) == NodeFilter.FILTER_ACCEPT) {
					referenceNode = cand;
					pointerBeforeReferenceNode = candBefore;
					cand = null;
					return filtered;
				}
			}
		} catch (e:Dynamic) {
			cand = null;
			throw e;
		}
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

	function retarget(toBeRemoved:Node, cur:Node, before:Bool):{node:Node, before:Bool} {
		if (before) {
			var n:Null<Node> = toBeRemoved;
			var after:Null<Node> = null;
			while (n != null && n != root) {
				if (n.nextSibling != null) {
					after = n.nextSibling;
					break;
				}
				n = n.parentNode;
			}
			if (after != null) return {node: after, before: true};
			before = false;
		}
		var prev = toBeRemoved.previousSibling;
		if (prev == null) return {node: toBeRemoved.parentNode, before: before};
		while (prev.lastChild != null) prev = prev.lastChild;
		return {node: prev, before: before};
	}

	// (the spec's pre-removing steps: toBeRemoved is leaving the tree)
	function removing(toBeRemoved:Node) {
		if (toBeRemoved == root || toBeRemoved.contains(root)) return;
		if (toBeRemoved.contains(referenceNode)) {
			var r = retarget(toBeRemoved, referenceNode, pointerBeforeReferenceNode);
			referenceNode = r.node;
			pointerBeforeReferenceNode = r.before;
		}
		if (cand != null && toBeRemoved.contains(cand)) {
			var c = retarget(toBeRemoved, cand, candBefore);
			cand = c.node;
			candBefore = c.before;
		}
	}
}
