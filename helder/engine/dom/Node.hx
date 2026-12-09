package helder.engine.dom;

using StringTools;

// The DOM's Node (dom.spec.whatwg.org, 4.4): a tree of linked siblings.
// Every change to a child list goes through insert and remove below (the
// spec's algorithms), where mutation records and live ranges will hook in.
// (markup's renderer for these nodes: helder.engine.ui's, named, not imported)
@:rendered(helder.engine.ui.HtmlRenderer)
@:allow(helder.engine.dom)
class Node extends EventTarget {
	public static inline var ELEMENT_NODE = 1;
	public static inline var ATTRIBUTE_NODE = 2;
	public static inline var TEXT_NODE = 3;
	public static inline var CDATA_SECTION_NODE = 4;
	public static inline var ENTITY_REFERENCE_NODE = 5;
	public static inline var ENTITY_NODE = 6;
	public static inline var PROCESSING_INSTRUCTION_NODE = 7;
	public static inline var COMMENT_NODE = 8;
	public static inline var DOCUMENT_NODE = 9;
	public static inline var DOCUMENT_TYPE_NODE = 10;
	public static inline var DOCUMENT_FRAGMENT_NODE = 11;
	public static inline var NOTATION_NODE = 12;

	public static inline var DOCUMENT_POSITION_DISCONNECTED = 0x01;
	public static inline var DOCUMENT_POSITION_PRECEDING = 0x02;
	public static inline var DOCUMENT_POSITION_FOLLOWING = 0x04;
	public static inline var DOCUMENT_POSITION_CONTAINS = 0x08;
	public static inline var DOCUMENT_POSITION_CONTAINED_BY = 0x10;
	public static inline var DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC = 0x20;

	public var nodeType(default, null):Int;
	public var nodeName(get, never):String;
	public var ownerDocument(get, never):Null<Document>;
	public var parentNode(default, null):Null<Node> = null;
	public var parentElement(get, never):Null<Element>;
	public var firstChild(default, null):Null<Node> = null;
	public var lastChild(default, null):Null<Node> = null;
	public var previousSibling(default, null):Null<Node> = null;
	public var nextSibling(default, null):Null<Node> = null;
	public var childNodes(get, never):NodeList;
	public var nodeValue(get, set):Null<String>;
	public var textContent(get, set):Null<String>;
	public var isConnected(get, never):Bool;

	// where the parser read this node: offsets into its source string (code
	// units; code points on Eval), end after its end tag or last character;
	// -1 for a node made by code
	public var start = -1;
	public var end = -1;

	// (what a script's custom elements know of it: helder.js.dom.CustomElements)
	@:noCompletion public var customized:Dynamic = null;

	// (whether a view ever had boxes of it: one that never had, and what is in it, let go without looking it up)
	@:noCompletion public var boxed = false;

	// the node document
	var doc:Document;
	// subtree summary flags propagated upward on link() for O(1) skips in hot insert/remove paths
	public static inline var FLAG_INDEXED = 1; // id or window-named name attribute
	public static inline var FLAG_SHEET = 2; // <style> or <link> element
	public static inline var FLAG_SLOT = 4; // <slot> element
	public static inline var FLAG_HOOKED = 8; // <iframe>, <script>, <link>, custom element (hyphen / is / upgraded), or shadow host
	public static inline var FLAG_CONTROL = 16; // HTML form control (<input>, <textarea>, <select>, <button>, <progress>, <meter>, <details>)
	public static inline var FLAG_BASE = 32; // <base> element
	public static inline var FLAG_PROPAGATE = 63;
	// downward-propagated flag: node is a ShadowRoot or a descendant of one (not propagated upward)
	public static inline var FLAG_IN_SHADOW = 64;

	@:noCompletion public var nodeFlags = 0;
	// true once any scoped CustomElementRegistry is created (forces full connected walk)
	@:noCompletion public static var scopedCustomRegistries = false;

	@:noCompletion public function markFlags(bits:Int) {
		var n:Null<Node> = this;
		while (n != null && (n.nodeFlags & bits) != bits) {
			n.nodeFlags |= bits;
			n = n.parentNode;
		}
	}

	function new(type:Int, doc:Document) {
		super();
		nodeType = type;
		this.doc = doc;
	}

	function get_nodeName():String
		return "";

	function get_ownerDocument():Null<Document>
		return doc;

	// (a slotted node's: its slot)
	override function parentTarget(event:Event):Null<EventTarget> {
		var s = rare == null || rare.slotting == null ? null : rare.slotting.slot;
		return s ?? parentNode;
	}

	function get_parentElement():Null<Element>
		return parentNode != null && parentNode.nodeType == ELEMENT_NODE ? cast parentNode : null;

	function get_childNodes():NodeList
		return views().childNodes ?? (views().childNodes = new NodeList(this));

	function get_nodeValue():Null<String>
		return null;

	function set_nodeValue(v:Null<String>):Null<String>
		return v;

	function get_textContent():Null<String>
		return null;

	function set_textContent(v:Null<String>):Null<String>
		return v;

	function get_isConnected():Bool
		return shadowIncludingRoot().nodeType == DOCUMENT_NODE;

	// its root (composed: past each shadow root to its host's)
	public function getRootNode(composed = false):Node
		return composed ? shadowIncludingRoot() : root();

	function shadowIncludingRoot():Node {
		if ((nodeFlags & FLAG_IN_SHADOW) == 0) return root();
		var r = root();
		while (r.nodeType == DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow)
			r = (cast r : DocumentFragment).host.root();
		return r;
	}

	// (a shadow root's host, else its parent)
	inline function shadowIncludingParent():Null<Node>
		return nodeType == DOCUMENT_FRAGMENT_NODE && (cast this : DocumentFragment).isShadow ? (cast this : DocumentFragment).host : parentNode;

	// a is a shadow-including inclusive ancestor of b
	static function shadowIncludingAncestor(a:Node, b:Node):Bool {
		var n:Null<Node> = b;
		while (n != null) {
			if (n == a) return true;
			n = n.shadowIncludingParent();
		}
		return false;
	}

	// the DOM's retarget: a, or the host it hides behind, against b
	static function retarget(a:Null<EventTarget>, b:EventTarget):Null<EventTarget> {
		while (true) {
			if (a == null || !Std.isOfType(a, Node)) return a;
			var r = (cast a : Node).root();
			if (r.nodeType != DOCUMENT_FRAGMENT_NODE || !(cast r : DocumentFragment).isShadow) return a;
			if (Std.isOfType(b, Node) && shadowIncludingAncestor(r, cast b)) return a;
			a = (cast r : DocumentFragment).host;
		}
	}

	// each element of node's shadow-including inclusive descendants, in shadow-including tree order
	static function notifyConnected(node:Node, hooks:CustomHooks) {
		var scoped = scopedCustomRegistries;
		if (!scoped && (node.nodeFlags & FLAG_HOOKED) == 0) return;
		var d:Null<Node> = node;
		while (d != null) {
			if (!scoped && (d.nodeFlags & FLAG_HOOKED) == 0) {
				d = skip(d, node);
				continue;
			}
			if (d.nodeType == ELEMENT_NODE) {
				var e:Element = cast d;
				hooks.connected(e);
				var s = e.rare == null ? null : e.rare.shadow;
				if (s != null) notifyConnected(s, hooks);
			}
			d = following(d, node);
		}
	}

	static function notifyDisconnected(node:Node, hooks:CustomHooks) {
		if ((node.nodeFlags & FLAG_HOOKED) == 0) return;
		var d:Null<Node> = node;
		while (d != null) {
			if ((d.nodeFlags & FLAG_HOOKED) == 0) {
				d = skip(d, node);
				continue;
			}
			if (d.nodeType == ELEMENT_NODE) {
				var e:Element = cast d;
				hooks.disconnected(e);
				var s = e.rare == null ? null : e.rare.shadow;
				if (s != null) notifyDisconnected(s, hooks);
			}
			d = following(d, node);
		}
	}

	static function eachShadowIncluding(node:Node, f:Element->Void) {
		var d:Null<Node> = node;
		while (d != null) {
			if (d.nodeType == ELEMENT_NODE) {
				var e:Element = cast d;
				f(e);
				var s = e.rare == null ? null : e.rare.shadow;
				if (s != null) eachShadowIncluding(s, f);
			}
			d = following(d, node);
		}
	}

	// (a slottable given a slot)
	inline function assigned():Bool
		return rare != null && rare.slotting != null && rare.slotting.slot != null;

	// (the slots' hooks, where a shadow root was ever attached: Slots)
	@:noCompletion public static var shadows:Null<ShadowHooks> = null;

	public function hasChildNodes():Bool
		return firstChild != null;

	public function normalize() {
		var node = firstChild;
		while (node != null) {
			if (node.nodeType != TEXT_NODE) {
				node = following(node, this);
				continue;
			}
			var text:Text = cast node;
			if (text.data.length == 0) {
				var next = skip(node, this);
				remove(node);
				node = next;
				continue;
			}
			var buf:Null<StringBuf> = null, sibling = node.nextSibling;
			while (sibling != null && sibling.nodeType == TEXT_NODE) {
				if (buf == null) buf = new StringBuf();
				buf.add((cast sibling : Text).data);
				sibling = sibling.nextSibling;
			}
			if (buf != null) {
				var length = text.data.length;
				text.replaceData(length, 0, buf.toString());
				if (doc.ranges.length > 0) Range.merging(node, length);
				while (node.nextSibling != sibling)
					remove(node.nextSibling);
			}
			node = following(node, this);
		}
	}

	public function cloneNode(subtree = false):Node
		return clone(this, doc, subtree, null);

	public function isEqualNode(otherNode:Null<Node>):Bool {
		if (otherNode == null) return false;
		var a:Null<Node> = this, b:Null<Node> = otherNode;
		while (a != null) {
			if (b == null || !a.equalsOne(b) || childCount(a) != childCount(b)) return false;
			var na = following(a, this), nb = following(b, otherNode);
			// (in step: the same shapes give the same walks)
			a = na;
			b = nb;
		}
		return b == null;
	}

	public function isSameNode(otherNode:Null<Node>):Bool
		return otherNode == this;

	public function compareDocumentPosition(other:Node):Int {
		if (this == other) return 0;
		var node1:Null<Node> = other, node2:Null<Node> = this;
		var attr1:Null<Attr> = null, attr2:Null<Attr> = null;
		if (node1.nodeType == ATTRIBUTE_NODE) {
			attr1 = cast node1;
			node1 = attr1.ownerElement;
		}
		if (node2.nodeType == ATTRIBUTE_NODE) {
			attr2 = cast node2;
			node2 = attr2.ownerElement;
			if (attr1 != null && node1 != null && node2 == node1) {
				for (attr in (cast node2 : Element).attrList())
					if (attr.equalsOne(attr1)) return DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC + DOCUMENT_POSITION_PRECEDING;
					else if (attr.equalsOne(attr2)) return DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC + DOCUMENT_POSITION_FOLLOWING;
			}
		}
		if (node1 == null || node2 == null || node1.root() != node2.root())
			return DOCUMENT_POSITION_DISCONNECTED + DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC
				+ (order(node1 ?? other, node2 ?? this) ? DOCUMENT_POSITION_PRECEDING : DOCUMENT_POSITION_FOLLOWING);
		if (node1 != node2 && node1.contains(node2) && attr1 == null || node1 == node2 && attr2 != null)
			return DOCUMENT_POSITION_CONTAINS + DOCUMENT_POSITION_PRECEDING;
		if (node1 != node2 && node2.contains(node1) && attr2 == null || node1 == node2 && attr1 != null)
			return DOCUMENT_POSITION_CONTAINED_BY + DOCUMENT_POSITION_FOLLOWING;
		return precedes(node1, node2) ? DOCUMENT_POSITION_PRECEDING : DOCUMENT_POSITION_FOLLOWING;
	}

	// (disconnected nodes: an order that stays the same, by their roots' creation)
	static function order(a:Node, b:Node):Bool
		return a.root().serial() < b.root().serial();

	static var serials = 0;

	function serial():Int {
		var v = views();
		return v.serial >= 0 ? v.serial : (v.serial = serials++);
	}

	// (its live lists, made when first asked: in its rare record, EventTarget.rare)
	inline function views():Views {
		var r = rare ??= new EventTarget.TargetRare();
		return r.views ?? (r.views = new Views());
	}

	// (children, the ParentNode member: Document's, DocumentFragment's, Element's)
	function childElements():HTMLCollection
		return views().children ?? (views().children = new HTMLCollection(this, true, e -> true));

	public function contains(other:Null<Node>):Bool {
		var n = other;
		while (n != null) {
			if (n == this) return true;
			n = n.parentNode;
		}
		return false;
	}

	public function lookupPrefix(namespace:Null<String>):Null<String> {
		if (namespace == null || namespace == "") return null;
		return switch nodeType {
			case ELEMENT_NODE: (cast this : Element).locatePrefix(namespace);
			case DOCUMENT_NODE:
				var e = (cast this : Document).documentElement;
				e == null ? null : e.locatePrefix(namespace);
			case DOCUMENT_TYPE_NODE | DOCUMENT_FRAGMENT_NODE: null;
			case ATTRIBUTE_NODE:
				var e = (cast this : Attr).ownerElement;
				e == null ? null : e.locatePrefix(namespace);
			case _:
				var e = parentElement;
				e == null ? null : e.locatePrefix(namespace);
		}
	}

	public function lookupNamespaceURI(prefix:Null<String>):Null<String>
		return locateNamespace(this, prefix == "" ? null : prefix);

	public function isDefaultNamespace(namespace:Null<String>):Bool
		return locateNamespace(this, null) == (namespace == "" ? null : namespace);

	public function insertBefore(node:Node, child:Null<Node>):Node
		return preInsert(node, this, child);

	public function appendChild(node:Node):Node
		return preInsert(node, this, null);

	public function replaceChild(node:Node, child:Node):Node
		return replace(child, node, this);

	public function removeChild(child:Node):Node {
		if (child.parentNode != this) throw new DOMException("not a child", "NotFoundError");
		remove(child);
		return child;
	}

	// (each node type's: the spec's "clone a single node" and "equals")
	function cloneOne(document:Document):Node
		throw new DOMException("not cloneable", "NotSupportedError");

	function equalsOne(other:Node):Bool
		return nodeType == other.nodeType;

	function root():Node {
		var n = this;
		while (n.parentNode != null)
			n = n.parentNode;
		return n;
	}

	// the node after n in tree order within root (null: none)
	static inline function following(n:Node, root:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		return skip(n, root);
	}

	// the node after n and its descendants within root
	static function skip(n:Node, root:Node):Null<Node> {
		var m = n;
		while (m != root) {
			if (m.nextSibling != null) return m.nextSibling;
			m = m.parentNode;
			if (m == null) return null;
		}
		return null;
	}

	static function childCount(n:Node):Int {
		var k = 0, c = n.firstChild;
		while (c != null) {
			k++;
			c = c.nextSibling;
		}
		return k;
	}

	static function index(n:Node):Int {
		var k = 0, c = n.previousSibling;
		while (c != null) {
			k++;
			c = c.previousSibling;
		}
		return k;
	}

	// a is before b in tree order (same root)
	static function precedes(a:Node, b:Node):Bool {
		var pa = [], pb = [];
		var n:Null<Node> = a;
		while (n != null) {
			pa.push(n);
			n = n.parentNode;
		}
		n = b;
		while (n != null) {
			pb.push(n);
			n = n.parentNode;
		}
		var i = pa.length - 1, j = pb.length - 1;
		while (i >= 0 && j >= 0 && pa[i] == pb[j]) {
			i--;
			j--;
		}
		if (i < 0) return true; // a is an ancestor of b
		if (j < 0) return false;
		var x = pa[i], y = pb[j];
		var c = x.nextSibling;
		while (c != null) {
			if (c == y) return true;
			c = c.nextSibling;
		}
		return false;
	}

	// descendant text content
	static function descendantText(root:Node):String {
		var buf:Null<StringBuf> = null, only:Null<String> = null;
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == TEXT_NODE || n.nodeType == CDATA_SECTION_NODE) {
				var d = (cast n : Text).data;
				if (only == null && buf == null) only = d else {
					if (buf == null) {
						buf = new StringBuf();
						buf.add(only);
					}
					buf.add(d);
				}
			}
			n = following(n, root);
		}
		return buf != null ? buf.toString() : only ?? "";
	}

	static function locateNamespace(node:Node, prefix:Null<String>):Null<String> {
		return switch node.nodeType {
			case ELEMENT_NODE: (cast node : Element).locateNamespace(prefix);
			case DOCUMENT_NODE:
				var e = (cast node : Document).documentElement;
				e == null ? null : e.locateNamespace(prefix);
			case DOCUMENT_TYPE_NODE | DOCUMENT_FRAGMENT_NODE: null;
			case ATTRIBUTE_NODE:
				var e = (cast node : Attr).ownerElement;
				e == null ? null : e.locateNamespace(prefix);
			case _:
				var e = node.parentElement;
				e == null ? null : e.locateNamespace(prefix);
		}
	}

	// the spec's "clone a node": node's copy in document, and its descendants' with subtree
	static function clone(node:Node, document:Document, subtree:Bool, parent:Null<Node>):Node {
		var copy = node.cloneOne(document);
		if (node.nodeType == DOCUMENT_NODE) document = cast copy;
		if (node.nodeType == ELEMENT_NODE) (cast node : Element).cloningSteps(cast copy, subtree);
		if (parent != null) insert(copy, parent, null);
		if (shadows != null && node.nodeType == ELEMENT_NODE) shadows.cloned(cast node, cast copy, document);
		if (!subtree) return copy;
		// (the descendants without recursion: a parser's deep tree)
		var from = node.firstChild, to = copy;
		while (from != null) {
			var c = from.cloneOne(document);
			if (from.nodeType == ELEMENT_NODE) (cast from : Element).cloningSteps(cast c, true);
			insert(c, to, null);
			if (shadows != null && from.nodeType == ELEMENT_NODE) shadows.cloned(cast from, cast c, document);
			if (from.firstChild != null) {
				from = from.firstChild;
				to = c;
				continue;
			}
			while (from != node && from.nextSibling == null) {
				from = from.parentNode;
				to = to.parentNode;
			}
			if (from == node) break;
			from = from.nextSibling;
		}
		return copy;
	}

	// a is a host-including inclusive ancestor of b (a template's contents' host is the template)
	static function hostIncludingAncestor(a:Node, b:Node):Bool {
		var n:Null<Node> = b;
		while (n != null) {
			var top = n;
			while (top != null) {
				if (top == a) return true;
				if (top.parentNode == null) break;
				top = top.parentNode;
			}
			n = top.nodeType == DOCUMENT_FRAGMENT_NODE ? (cast top : DocumentFragment).host : null;
		}
		return false;
	}

	static inline function isParentType(n:Node):Bool
		return n.nodeType == DOCUMENT_NODE || n.nodeType == DOCUMENT_FRAGMENT_NODE || n.nodeType == ELEMENT_NODE;

	static inline function isCharacterData(n:Node):Bool
		return n.nodeType == TEXT_NODE || n.nodeType == CDATA_SECTION_NODE || n.nodeType == COMMENT_NODE || n.nodeType == PROCESSING_INSTRUCTION_NODE;

	static function hierarchy(why:String)
		throw new DOMException(why, "HierarchyRequestError");

	// ensure pre-insert validity (excludeOne: replace's child; excludeAll: replaceChildren's)
	static function ensurePreInsertValidity(node:Node, parent:Node, child:Null<Node>, excludeOne:Null<Node>, excludeAll:Bool) {
		if (!isParentType(parent)) hierarchy("the parent cannot have children");
		if (hostIncludingAncestor(node, parent)) hierarchy("the node contains the parent");
		if (child != null && child.parentNode != parent) throw new DOMException("not a child of the parent", "NotFoundError");
		var t = node.nodeType;
		if (t != DOCUMENT_FRAGMENT_NODE && t != DOCUMENT_TYPE_NODE && t != ELEMENT_NODE && !isCharacterData(node)) hierarchy("the node cannot be a child");
		if (parent.nodeType != DOCUMENT_NODE) {
			if (t == DOCUMENT_TYPE_NODE) hierarchy("a doctype in an element");
			return;
		}
		if (t == TEXT_NODE || t == CDATA_SECTION_NODE) hierarchy("text in a document");
		if (isCharacterData(node)) return;
		inline function excluded(c:Node)
			return excludeAll || c == excludeOne;
		function hasElement(n:Node):Bool {
			var c = n.firstChild;
			while (c != null) {
				if (c.nodeType == ELEMENT_NODE && !(n == parent && excluded(c))) return true;
				c = c.nextSibling;
			}
			return false;
		}
		function doctypeAfter(c:Null<Node>):Bool {
			var n = c == null ? null : c.nextSibling;
			while (n != null) {
				if (n.nodeType == DOCUMENT_TYPE_NODE) return true;
				n = n.nextSibling;
			}
			return false;
		}
		if (t == DOCUMENT_FRAGMENT_NODE || t == ELEMENT_NODE) {
			if (t == DOCUMENT_FRAGMENT_NODE) {
				var elements = 0, c = node.firstChild;
				while (c != null) {
					if (c.nodeType == ELEMENT_NODE) elements++;
					if (c.nodeType == TEXT_NODE || c.nodeType == CDATA_SECTION_NODE) hierarchy("text in a document");
					c = c.nextSibling;
				}
				if (elements > 1) hierarchy("two document elements");
				if (elements == 0) return;
			}
			if (hasElement(parent) || child != null && (child.nodeType == DOCUMENT_TYPE_NODE && !excluded(child) || doctypeAfter(child)))
				hierarchy("a second document element, or one before the doctype");
			return;
		}
		// a doctype
		var c = parent.firstChild, elementBefore = false;
		while (c != null) {
			if (c.nodeType == DOCUMENT_TYPE_NODE && !excluded(c)) hierarchy("a second doctype");
			c = c.nextSibling;
		}
		if (child != null) {
			var p = child.previousSibling;
			while (p != null) {
				if (p.nodeType == ELEMENT_NODE) elementBefore = true;
				p = p.previousSibling;
			}
			if (elementBefore) hierarchy("a doctype after the document element");
		} else if (hasElement(parent)) hierarchy("a doctype after the document element");
	}

	static function preInsert(node:Node, parent:Node, child:Null<Node>):Node {
		ensurePreInsertValidity(node, parent, child, null, false);
		var ref = child;
		if (ref == node) ref = node.nextSibling;
		insert(node, parent, ref);
		return node;
	}

	// what queues a mutation record (MutationObserver's, once one is made: linked by use)
	@:noCompletion public static var record:Null<(String, Node, Null<String>, Null<String>, Null<String>, Array<Node>, Array<Node>, Null<Node>, Null<Node>) -> Void> = null;
	// (a node leaving a parent: its observers' transient registrations)
	@:noCompletion public static var leaving:Null<(Node, Node) -> Void> = null;
	// (MutationObserver's registrations on this node)
	@:noCompletion public var registered(get, set):Null<Array<Dynamic>>;

	inline function get_registered():Null<Array<Dynamic>>
		return rare == null ? null : rare.registered;

	function set_registered(v:Null<Array<Dynamic>>):Null<Array<Dynamic>> {
		if (v != null || rare != null) (rare ??= new EventTarget.TargetRare()).registered = v;
		return v;
	}

	static function children(n:Node):Array<Node> {
		var out = [], c = n.firstChild;
		while (c != null) {
			out.push(c);
			c = c.nextSibling;
		}
		return out;
	}

	static function hasRegistered(n:Null<Node>):Bool {
		while (n != null) {
			if (n.registered != null) return true;
			n = n.parentNode;
		}
		return false;
	}

	// the spec's insert: node (a fragment: its children) into parent before child
	static function insert(node:Node, parent:Node, child:Null<Node>, suppressObservers = false) {
		var document = parent.doc;
		var first = node, last = node;
		var added:Null<Array<Node>> = null;
		if (record != null && !suppressObservers) {
			var parentObs = hasRegistered(parent);
			var fragObs = node.nodeType == DOCUMENT_FRAGMENT_NODE && node.registered != null;
			if (parentObs || fragObs) {
				added = node.nodeType == DOCUMENT_FRAGMENT_NODE ? children(node) : [node];
				if (added.length == 0) added = null;
				else if (fragObs) record("childList", node, null, null, null, [], added, null, null);
				if (!parentObs) added = null;
			}
		}
		if (node.nodeType == DOCUMENT_FRAGMENT_NODE) {
			first = node.firstChild;
			last = node.lastChild;
			if (first == null) return;
			node.firstChild = node.lastChild = null;
			var prev = child == null ? parent.lastChild : child.previousSibling;
			if (document.ranges.length > 0) {
				var count = 0, c = first;
				while (c != null) {
					count++;
					c = c.nextSibling;
				}
				Range.inserted(parent, child, count);
			}
			var n = first;
			while (n != null) {
				var next = n.nextSibling;
				n.parentNode = n.previousSibling = n.nextSibling = null;
				adoptInto(n, document);
				link(n, parent, child);
				if (document.idSingle != null) document.indexInserted(parent, n);
				if (document.attrIndex != null) document.attrIndex.inserted(n);
				if (document.observer != null) document.observer.inserted(parent, n);
				n = next;
			}
			node.doc.version++;
			if (added != null) record("childList", parent, null, null, null, added, [], prev, child);
		} else {
			// (a node new to the tree, of its document: no removal, no adoption to run)
			if (node.parentNode != null || node.doc != document) adopt(node, document);
			var prev = child == null ? parent.lastChild : child.previousSibling;
			if (document.ranges.length > 0) Range.inserted(parent, child, 1);
			link(node, parent, child);
			if (document.idSingle != null) document.indexInserted(parent, node);
			if (document.attrIndex != null) document.attrIndex.inserted(node);
			if (document.observer != null) document.observer.inserted(parent, node);
			if (added != null) record("childList", parent, null, null, null, added, [], prev, child);
		}
		document.version++;
		// (slots: each inserted node given its slot, slots in it theirs)
		if (shadows != null) {
			var n = first;
			while (true) {
				shadows.inserted(n, parent);
				if (n == last || n.nextSibling == null) break;
				n = n.nextSibling;
			}
		}
		if (document.selects > 0) steps(first, last, document);
		// (custom elements: each inserted element now connected, in shadow-including tree order)
		var hooks = Element.custom;
		if (hooks != null && parent.isConnected) {
			var n = first;
			while (true) {
				if (scopedCustomRegistries || (n.nodeFlags & FLAG_HOOKED) != 0) notifyConnected(n, hooks);
				if (n == last || n.nextSibling == null) break;
				n = n.nextSibling;
			}
		}
	}

	// a new node without children into a tree the parser is making, no document's and no shadow root's:
	// insert, without what only a connected or a known tree has (records, ranges, ids, slots, views)
	static function attach(node:Node, parent:Node, child:Null<Node>) {
		var document = parent.doc;
		if (node.doc != document) {
			insert(node, parent, child);
			return;
		}
		link(node, parent, child);
		document.version++;
		if (document.selects > 0 && node.nodeType == ELEMENT_NODE) (cast node : Element).insertionSteps();
	}

	// the insertion steps, then the post-connection steps, of the inserted nodes and their descendants
	static function steps(first:Node, last:Node, document:Document) {
		document.depth++;
		var post = false;
		while (true) {
			var n = first;
			while (true) {
				var d:Null<Node> = n;
				while (d != null) {
					if (d.nodeType == ELEMENT_NODE) {
						var e:Element = cast d;
						if (!post) e.insertionSteps()
						// (an option's and a selectedcontent's, which has no id, alone)
						else if ((e.tag == Tags.OPTION || e.tag == Tags.OTHER) && e.get_isConnected()) e.postConnection();
					}
					d = following(d, n);
				}
				if (n == last || n.nextSibling == null) break;
				n = n.nextSibling;
			}
			if (post || !first.get_isConnected()) break;
			post = true;
		}
		document.depth--;
		document.checkpoint();
	}

	// each node's own steps for it and its descendants (removing, moving)
	static function eachElement(node:Node, f:Element->Void) {
		var d:Null<Node> = node;
		while (d != null) {
			if (d.nodeType == ELEMENT_NODE) f(cast d);
			d = following(d, node);
		}
	}

	static function setInShadow(node:Node, on:Bool) {
		var d:Null<Node> = node;
		if (on) {
			while (d != null) {
				d.nodeFlags |= FLAG_IN_SHADOW;
				d = following(d, node);
			}
		} else {
			while (d != null) {
				d.nodeFlags &= ~FLAG_IN_SHADOW;
				d = following(d, node);
			}
		}
	}

	static inline function link(node:Node, parent:Node, child:Null<Node>) {
		node.parentNode = parent;
		if ((parent.nodeFlags & FLAG_IN_SHADOW) != 0) {
			if ((node.nodeFlags & FLAG_IN_SHADOW) == 0) setInShadow(node, true);
		} else if ((node.nodeFlags & FLAG_IN_SHADOW) != 0) {
			setInShadow(node, false);
		}
		var prop = node.nodeFlags & FLAG_PROPAGATE;
		if ((prop & ~parent.nodeFlags) != 0) parent.markFlags(prop);
		if (child == null) {
			var last = parent.lastChild;
			node.previousSibling = last;
			if (last == null) parent.firstChild = node else last.nextSibling = node;
			parent.lastChild = node;
		} else {
			var prev = child.previousSibling;
			node.previousSibling = prev;
			node.nextSibling = child;
			child.previousSibling = node;
			if (prev == null) parent.firstChild = node else prev.nextSibling = node;
		}
	}

	static function replace(child:Node, node:Node, parent:Node):Node {
		ensurePreInsertValidity(node, parent, child, child, false);
		var ref = child.nextSibling;
		if (ref == node) ref = node.nextSibling;
		var prev = child.previousSibling;
		if (prev == node) prev = node.previousSibling;
		var parentObs = record != null && hasRegistered(parent);
		var fragObs = record != null && node.nodeType == DOCUMENT_FRAGMENT_NODE && node.registered != null;
		var added = (parentObs || fragObs) ? (node.nodeType == DOCUMENT_FRAGMENT_NODE ? children(node) : [node]) : null;
		if (fragObs && added != null && added.length > 0) record("childList", node, null, null, null, [], added, null, null);
		adopt(node, parent.doc);
		var removed:Null<Array<Node>> = parentObs ? [] : null;
		if (child.parentNode != null) {
			if (removed != null) removed.push(child);
			remove(child, true);
		}
		insert(node, parent, ref, true);
		if (parentObs) record("childList", parent, null, null, null, added ?? [], removed ?? [], prev, ref);
		return child;
	}

	static function replaceAll(node:Null<Node>, parent:Node) {
		var parentObs = record != null && hasRegistered(parent);
		var fragObs = record != null && node != null && node.nodeType == DOCUMENT_FRAGMENT_NODE && node.registered != null;
		var removed = parentObs ? children(parent) : null;
		var added = (parentObs || fragObs) && node != null ? (node.nodeType == DOCUMENT_FRAGMENT_NODE ? children(node) : [node]) : null;
		if (fragObs && added != null && added.length > 0) record("childList", node, null, null, null, [], added, null, null);
		var d = parent.doc;
		var fastBack = d.iterators.length == 0
			&& d.ranges.length == 0
			&& d.selects == 0
			&& (Element.custom == null || (!scopedCustomRegistries && (parent.nodeFlags & FLAG_HOOKED) == 0))
			&& (leaving == null || !parentObs)
			&& (shadows == null || ((parent.nodeFlags & FLAG_IN_SHADOW) == 0 && Slots.shown(parent) == null));
		if (fastBack) {
			while (parent.lastChild != null)
				remove(parent.lastChild, true);
		} else {
			while (parent.firstChild != null)
				remove(parent.firstChild, true);
		}
		if (node != null) insert(node, parent, null, true);
		if (parentObs && ((added != null && added.length > 0) || (removed != null && removed.length > 0)))
			record("childList", parent, null, null, null, added ?? [], removed ?? [], null, null);
	}

	// the spec's remove
	static function remove(node:Node, suppressObservers = false) {
		var parent = node.parentNode;
		var prev = node.previousSibling, next = node.nextSibling;
		var its = node.doc.iterators;
		if (its.length > 0) for (it in its) it.removing(node);
		if (node.doc.ranges.length > 0) Range.removing(node, parent);
		if (leaving != null) leaving(parent, node);
		if (record != null && !suppressObservers) record("childList", parent, null, null, null, [], [node], prev, next);
		if (prev == null) parent.firstChild = next else prev.nextSibling = next;
		if (next == null) parent.lastChild = prev else next.previousSibling = prev;
		node.parentNode = node.previousSibling = node.nextSibling = null;
		if ((node.nodeFlags & FLAG_IN_SHADOW) != 0) setInShadow(node, false);
		var d = parent.doc;
		d.version++;
		if (d.idSingle != null) d.indexRemoved(parent, node);
		if (d.attrIndex != null) d.attrIndex.removed();
		if (d.observer != null) d.observer.removed(parent, node, prev, next);
		if (shadows != null) shadows.removed(node, parent);
		// (custom elements: each removed element disconnected, where it was connected)
		var hooks = Element.custom;
		if (hooks != null && (node.nodeFlags & FLAG_HOOKED) != 0 && parent.isConnected) notifyDisconnected(node, hooks);
		// (the focus fixup rule: the focused element gone, the viewport focused, no events)
		var f = d.focused;
		if (f != null && node.contains(f)) d.moveFocus(null, false, false);
		if (node.doc.selects > 0) {
			d.depth++;
			eachElement(node, e -> e.removingSteps());
			d.depth--;
			d.checkpoint();
		}
	}

	// the spec's adopt: node out of its parent, it and its descendants into document
	static function adopt(node:Node, document:Document) {
		if (node.parentNode != null) remove(node);
		adoptInto(node, document);
	}

	static function adoptInto(node:Node, document:Document) {
		var old = node.doc;
		if (document == old) return;
		if (old.ranges.length > 0) {
			var i = old.ranges.length;
			while (--i >= 0) {
				var r = old.ranges[i];
				if (node.contains(r.startContainer)) {
					old.ranges.splice(i, 1);
					document.ranges.push(r);
				}
			}
		}
		var n:Null<Node> = node;
		if (old.selects > 0) document.selects++;
		while (n != null) {
			n.doc = document;
			if (n.nodeType == ELEMENT_NODE) {
				(cast n : Element).adopted(old);
				if (Element.custom != null) Element.custom.adopted(cast n, old, document);
				// (its shadow tree with it: shadow-including descendants)
				var s = n.rare == null ? null : n.rare.shadow;
				if (s != null) adoptInto(s, document);
			}
			n = following(n, node);
		}
	}

	// ParentNode's and ChildNode's arguments as one node
	static function convertNodes(nodes:Array<NodeOrString>, document:Document):Node {
		if (nodes.length == 1) return nodes[0].toNode(document);
		var fragment = document.createDocumentFragment();
		for (n in nodes)
			preInsert(n.toNode(document), fragment, null);
		return fragment;
	}

	static function firstElement(n:Null<Node>, forward:Bool):Null<Element> {
		while (n != null) {
			if (n.nodeType == ELEMENT_NODE) return cast n;
			n = forward ? n.nextSibling : n.previousSibling;
		}
		return null;
	}

	static function elementCount(parent:Node):Int {
		var k = 0, c = parent.firstChild;
		while (c != null) {
			if (c.nodeType == ELEMENT_NODE) k++;
			c = c.nextSibling;
		}
		return k;
	}

	static function prependTo(parent:Node, nodes:Array<NodeOrString>)
		preInsert(convertNodes(nodes, parent.doc), parent, parent.firstChild);

	static function appendTo(parent:Node, nodes:Array<NodeOrString>)
		preInsert(convertNodes(nodes, parent.doc), parent, null);

	static function replaceChildrenOf(parent:Node, nodes:Array<NodeOrString>) {
		var node = convertNodes(nodes, parent.doc);
		ensurePreInsertValidity(node, parent, null, null, true);
		replaceAll(node, parent);
	}

	// (custom elements moved while connected: CustomElements' connectedMoveCallback)
	@:noCompletion public static var onMove:Null<Element->Void> = null;

	// the spec's move (moveBefore): state kept, no removal and insertion
	static function move(node:Node, parent:Node, child:Null<Node>) {
		if (parent.shadowIncludingRoot() != node.shadowIncludingRoot()) hierarchy("another tree");
		if (hostIncludingAncestor(node, parent)) hierarchy("the node contains the parent");
		if (child != null && child.parentNode != parent) throw new DOMException("not a child of the parent", "NotFoundError");
		if (node.nodeType != ELEMENT_NODE && !isCharacterData(node)) hierarchy("only elements and character data move");
		if (node.nodeType == TEXT_NODE && parent.nodeType == DOCUMENT_NODE) hierarchy("text in a document");
		if (parent.nodeType == DOCUMENT_NODE && node.nodeType == ELEMENT_NODE) {
			var after = false, n = child == null ? null : child.nextSibling;
			while (n != null) {
				if (n.nodeType == DOCUMENT_TYPE_NODE) after = true;
				n = n.nextSibling;
			}
			var existing = firstElement(parent.firstChild, true);
			if ((existing != null && existing != node) || child != null && child.nodeType == DOCUMENT_TYPE_NODE || after)
				hierarchy("a second document element, or one before the doctype");
		}
		var old = node.parentNode;
		if (old == null) hierarchy("cannot move a root node");
		var d = parent.doc;
		var prevFocused = d.focused;
		var prevVisible = d.focusVisible;
		var oldPrev = node.previousSibling, oldNext = node.nextSibling;
		var newPrev = child == null ? parent.lastChild : child.previousSibling;
		if (newPrev == node) newPrev = oldPrev;
		if (d.iterators.length > 0) for (it in d.iterators) it.removing(node);
		if (d.ranges.length > 0) Range.removing(node, old);
		if (record != null) record("childList", old, null, null, null, [], [node], oldPrev, oldNext);
		if (oldPrev == null) old.firstChild = oldNext else oldPrev.nextSibling = oldNext;
		if (oldNext == null) old.lastChild = oldPrev else oldNext.previousSibling = oldPrev;
		node.parentNode = node.previousSibling = node.nextSibling = null;
		if ((node.nodeFlags & FLAG_IN_SHADOW) != 0) setInShadow(node, false);
		if (d.observer != null) d.observer.removed(old, node, oldPrev, oldNext);
		if (shadows != null) shadows.removed(node, old);
		if (d.ranges.length > 0) Range.inserted(parent, child, 1);
		link(node, parent, child);
		if (d.idSingle != null && shadows != null) {
			var wasIn = d.inLightTree(old);
			var nowIn = d.inLightTree(parent);
			if (wasIn && !nowIn) d.indexRemoved(d, node)
			else if (!wasIn && nowIn) d.indexInserted(parent, node);
		}
		if (d.attrIndex != null) d.attrIndex.inserted(node);
		if (d.observer != null) d.observer.inserted(parent, node);
		if (record != null) record("childList", parent, null, null, null, [node], [], newPrev, child);
		d.version++;
		if (shadows != null) shadows.inserted(node, parent);
		if (prevFocused != null && prevFocused.isConnected) d.restoreFocus(prevFocused, prevVisible);
		if (onMove != null && parent.isConnected) eachShadowIncluding(node, e -> onMove(e));
		if (d.selects > 0) {
			d.depth++;
			eachElement(node, e -> e.movingSteps());
			d.depth--;
			d.checkpoint();
		}
	}

	static function moveBeforeIn(parent:Node, node:Node, child:Null<Node>) {
		var ref = child;
		if (ref == node) ref = node.nextSibling;
		move(node, parent, ref);
	}

	static function inNodes(n:Node, nodes:Array<NodeOrString>):Bool {
		for (x in nodes)
			if (x.node() == n) return true;
		return false;
	}

	static function before(self:Node, nodes:Array<NodeOrString>) {
		var parent = self.parentNode;
		if (parent == null) return;
		var prev = self.previousSibling;
		while (prev != null && inNodes(prev, nodes))
			prev = prev.previousSibling;
		var node = convertNodes(nodes, self.doc);
		preInsert(node, parent, prev == null ? parent.firstChild : prev.nextSibling);
	}

	static function after(self:Node, nodes:Array<NodeOrString>) {
		var parent = self.parentNode;
		if (parent == null) return;
		var next = self.nextSibling;
		while (next != null && inNodes(next, nodes))
			next = next.nextSibling;
		preInsert(convertNodes(nodes, self.doc), parent, next);
	}

	static function replaceWith(self:Node, nodes:Array<NodeOrString>) {
		var parent = self.parentNode;
		if (parent == null) return;
		var next = self.nextSibling;
		while (next != null && inNodes(next, nodes))
			next = next.nextSibling;
		var node = convertNodes(nodes, self.doc);
		if (self.parentNode == parent) replace(self, node, parent) else preInsert(node, parent, next);
	}

	static function removeSelf(self:Node)
		if (self.parentNode != null) remove(self);

	static function elementById(root:Node, id:String):Null<Element> {
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == ELEMENT_NODE && (cast n : Element).id == id && id != "") return cast n;
			n = following(n, root);
		}
		return null;
	}

	static function byQualifiedName(root:Node, qualifiedName:String):HTMLCollection {
		if (qualifiedName == "*") return new HTMLCollection(root, false, e -> true);
		if (root.doc.isHTML) {
			var lower = Names.lower(qualifiedName);
			return new HTMLCollection(root, false, e -> e.namespaceURI == Namespaces.HTML ? e.qualifiedName() == lower : e.qualifiedName() == qualifiedName);
		}
		return new HTMLCollection(root, false, e -> e.qualifiedName() == qualifiedName);
	}

	static function byNamespace(root:Node, namespace:Null<String>, localName:String):HTMLCollection {
		if (namespace == "") namespace = null;
		if (namespace == "*" && localName == "*") return new HTMLCollection(root, false, e -> true);
		if (namespace == "*") return new HTMLCollection(root, false, e -> e.localName == localName);
		if (localName == "*") return new HTMLCollection(root, false, e -> e.namespaceURI == namespace);
		return new HTMLCollection(root, false, e -> e.namespaceURI == namespace && e.localName == localName);
	}

	static inline function isAsciiSpace(c:Int):Bool
		return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D;

	@:noCompletion public static function hasRawClassToken(raw:Null<String>, token:String):Bool {
		if (raw == null) return false;
		var tlen = token.length;
		var rlen = raw.length;
		if (tlen == 0 || rlen < tlen) return false;
		var pos = raw.indexOf(token);
		while (pos >= 0) {
			var end = pos + tlen;
			if ((pos == 0 || isAsciiSpace(StringTools.fastCodeAt(raw, pos - 1)))
				&& (end == rlen || isAsciiSpace(StringTools.fastCodeAt(raw, end)))) return true;
			pos = raw.indexOf(token, pos + 1);
		}
		return false;
	}

	static function byClassName(root:Node, classNames:String):HTMLCollection {
		var classes = DOMTokenList.parse(classNames);
		if (classes.length == 0) return new HTMLCollection(root, false, e -> false);
		if (root.doc.mode != Quirks) {
			if (classes.length == 1) {
				var c0 = classes[0];
				return new HTMLCollection(root, false, e -> hasRawClassToken(e.valueByNamespace(null, "class"), c0));
			}
			return new HTMLCollection(root, false, e -> {
				var raw = e.valueByNamespace(null, "class");
				if (raw == null || raw == "") return false;
				for (c in classes)
					if (!hasRawClassToken(raw, c)) return false;
				return true;
			});
		}
		var lower = [for (c in classes) Names.lower(c)];
		return new HTMLCollection(root, false, e -> {
			var raw = e.valueByNamespace(null, "class");
			if (raw == null || raw == "") return false;
			var lraw = Names.lower(raw);
			for (c in lower)
				if (!hasRawClassToken(lraw, c)) return false;
			return true;
		});
	}
}
