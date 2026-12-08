package helder.engine.dom;

// A document's elements by one attribute's value, for [data-id="3"] asked
// again and again: the first in tree order of each value, made once looking
// for that attribute went through more nodes than making it does. What adds
// or changes one empties it. A removed element is noticed when it is the
// answer; after many removals it is emptied, so none is kept.
@:noCompletion class AttrIndex {
	static inline var WORK = 2048;
	static inline var REMOVALS = 1024;

	final doc:Document;
	final name:String;
	// (the nodes gone through since it was emptied, those of the document when it was last made)
	var work = 0;
	var size = 0;
	var removals = 0;
	var firsts:Null<Map<String, Element>> = null;

	function new(doc:Document, name:String) {
		this.doc = doc;
		this.name = name;
	}

	public static function of(doc:Document, name:String):AttrIndex {
		var at = doc.attrIndex;
		if (at == null || at.name != name) at = doc.attrIndex = new AttrIndex(doc, name);
		if (at.firsts == null && at.work > WORK + 2 * at.size) at.make();
		return at;
	}

	public inline function walked(nodes:Int)
		work += nodes;

	// the first element of that value (null: none has it); one no longer in the document empties the index
	public function first(value:String):Null<Element> {
		if (firsts == null) return null;
		var e = firsts.get(value);
		if (e != null && e.root() != doc) clear();
		return e;
	}

	// (whether what first answers holds: asked after it)
	public inline function made():Bool
		return firsts != null;

	function make() {
		firsts = new Map();
		removals = size = 0;
		var n = doc.firstChild;
		while (n != null) {
			size++;
			if (n.nodeType == Node.ELEMENT_NODE) {
				var v = (cast n : Element).valueByNamespace(null, name);
				if (v != null && !firsts.exists(v)) firsts.set(v, cast n);
			}
			n = Node.following(n, doc);
		}
	}

	function clear() {
		firsts = null;
		work = 0;
	}

	public function inserted(node:Node) {
		if (firsts == null) return;
		var n:Null<Node> = node;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).valueByNamespace(null, name) != null) {
				clear();
				return;
			}
			n = Node.following(n, node);
		}
	}

	public function removed()
		if (firsts != null && ++removals > REMOVALS) clear();

	public function changed(localName:String)
		if (localName == name) clear();
}
