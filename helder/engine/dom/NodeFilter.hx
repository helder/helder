package helder.engine.dom;

// The DOM's NodeFilter (dom.spec.whatwg.org, 6.3): what a traversal shows
// (SHOW_*: bits by node type) and what its filter answers
class NodeFilter {
	public static inline var FILTER_ACCEPT = 1;
	public static inline var FILTER_REJECT = 2;
	public static inline var FILTER_SKIP = 3;
	public static inline var SHOW_ALL = 0xFFFFFFFF;
	public static inline var SHOW_ELEMENT = 0x1;
	public static inline var SHOW_ATTRIBUTE = 0x2;
	public static inline var SHOW_TEXT = 0x4;
	public static inline var SHOW_CDATA_SECTION = 0x8;
	public static inline var SHOW_PROCESSING_INSTRUCTION = 0x40;
	public static inline var SHOW_COMMENT = 0x80;
	public static inline var SHOW_DOCUMENT = 0x100;
	public static inline var SHOW_DOCUMENT_TYPE = 0x200;
	public static inline var SHOW_DOCUMENT_FRAGMENT = 0x400;
}

// (a traversal's root, whatToShow and filter, and the spec's "filter" steps)
@:allow(helder.engine.dom)
class Traversal {
	public var root(default, null):Node;
	public var whatToShow(default, null):Int;
	public var filter(default, null):Null<Node->Int>;
	// (the filter as given: what a script reads back)
	@:noCompletion public var given:Dynamic = null;
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	var active = false;

	function new(root:Node, whatToShow:Int, filter:Null<Node->Int>) {
		this.root = root;
		this.whatToShow = whatToShow;
		this.filter = filter;
	}

	function accept(node:Node):Int {
		if (active) throw new DOMException("the filter is running", "InvalidStateError");
		if ((1 << (node.nodeType - 1)) & whatToShow == 0) return NodeFilter.FILTER_SKIP;
		if (filter == null) return NodeFilter.FILTER_ACCEPT;
		active = true;
		var r = try filter(node) catch (e:Dynamic) {
			active = false;
			throw e;
		}
		active = false;
		return r;
	}
}
