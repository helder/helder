package helder.engine.dom;

// The DOM's NodeList: a node's children, live (a view over its links), or
// a list of its own (static).
@:allow(helder.engine.dom)
class NodeList {
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	public var length(get, never):Int;

	final root:Null<Node>;
	final filter:Null<Element->Bool>;
	var items:Array<Node>;
	var version = -1;
	var owner:Null<Document> = null;

	function new(root:Null<Node>, ?items:Array<Node>, ?filter:Element->Bool) {
		this.root = root;
		this.items = items ?? [];
		this.filter = filter;
	}

	function nodes():Array<Node> {
		var r = root;
		if (r == null || r.doc == owner && r.doc.version == version) return items;
		owner = r.doc;
		version = r.doc.version;
		var a = [];
		if (filter != null) {
			var n = r.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE && filter(cast n)) a.push(n);
				n = Node.following(n, r);
			}
		} else {
			var c = r.firstChild;
			while (c != null) {
				a.push(c);
				c = c.nextSibling;
			}
		}
		return items = a;
	}

	function get_length():Int
		return nodes().length;

	public function item(index:Int):Null<Node> {
		var a = nodes();
		return index >= 0 && index < a.length ? a[index] : null;
	}

	public function iterator():Iterator<Node>
		return nodes().copy().iterator();
}
