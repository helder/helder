package helder.engine.dom;

// The DOM's Document (4.5) with ParentNode's members and HTML's head, body
// and title. new Document() is an XML document, as the spec's constructor
// makes; Dom.parse's are HTML documents. mode is the parser's, from the
// doctype.
@:allow(helder.engine.dom)
class Document extends Node {
	public var mode(default, null):DocumentMode = NoQuirks;
	public var compatMode(get, never):String;
	public var contentType(default, null):String;
	public var characterSet(get, never):String;
	public var doctype(get, never):Null<DocumentType>;
	public var implementation(get, never):DOMImplementation;
	public var documentElement(get, never):Null<Element>;
	public var head(get, never):Null<Element>;
	public var body(get, never):Null<Element>;
	public var title(get, set):String;
	public var children(get, never):HTMLCollection;
	public var firstElementChild(get, never):Null<Element>;
	public var lastElementChild(get, never):Null<Element>;
	public var childElementCount(get, never):Int;

	// an HTML document (else an XML one)
	var isHTML = false;
	// (its encoding's name: an XML declaration's, else UTF-8; what a stylesheet without its own is read in)
	@:allow(helder.engine.dom) var charset = "UTF-8";
	// bumped by every change to a child list or an attribute in the document: live collections' key
	var version = 0;
	// (its live NodeIterators: the removing steps move them)
	var iterators:Array<NodeIterator> = [];
	// the top layer: its modal dialogs and open popovers, bottom to top (TopLayer)
	public var topLayer(default, null):Array<Element> = [];
	var popovers:Array<TopLayer.Opened> = [];
	var toggles:Array<TopLayer.Toggle> = [];
	var toggling:Array<Element> = [];
	var pressed:Null<Element> = null;
	var watched = false;
	// (its live Ranges: the tree's steps move them)
	var ranges:Array<Range> = [];
	// what shows this document (its window's Page): its layout, viewport and clipboard as a script reads them
	public var host:Null<DocumentHost> = null;
	// its scripts run (HTML's scripting flag): a <noscript> in it is text, here and in innerHTML
	public var scripting = false;
	// its URL (DOM's document's URL: what shows it sets it, a page's address; else about:blank)
	public var url = "about:blank";
	// (its policy container's CSP list: Policies)
	@:noCompletion public var csp:Null<helder.web.csp.Csp> = null;
	// fallback base URL (copied by cloneNode so shallow clones preserve the computed base URL)
	public var fallbackBaseUrl:Null<String> = null;
	// (URL resolver hook wired by helder.js.dom.Nodes when URL parsing is linked)
	@:noCompletion public static var resolveUrl:Null<(String, String) -> Null<String>> = null;
	// its focused area: an element, null the viewport (HTML 6.6.3)
	public var focused(default, null):Null<Element> = null;
	// the focused element, else the body, else the document element (DocumentOrShadowRoot's activeElement)
	public var activeElement(get, never):Null<Element>;
	// Constructable stylesheets adopted by this document (CssSheet or StyleSheetData)
	public var adoptedStyleSheets(default, set):Array<Dynamic> = [];
	// Version counters bumped on adoptedStyleSheets / shadow attachment / slot assignment changes
	public var sheetVersion(default, null):Int = 0;
	public var shadowVersion(default, null):Int = 0;
	// Tracked elements with :focus / :focus-within set (clears cleanly even after DOM removal)
	var focusHosts:Array<Element> = [];
	// (what the user did last here: a pointer pressed, not a key)
	var pointed = false;
	// (moves with any element's state: :hover, :focus...)
	@:noCompletion public var stateVersion(default, null):Int = 0;
	var focusWithin:Array<Element> = [];
	var focusVisible = false;
	// (its selection, made when first asked for: Selection)
	var selection:Null<Selection> = null;
	// (its Web Animations / CSS Animations / CSS Transitions state: helder.js.dom.Animations)
	@:noCompletion public var animations:Null<Dynamic> = null;
	// (container <frame>/<iframe> marginwidth/marginheight attributes, inherited by <body> hints, HTML §15.3.2)
	@:noCompletion public var frameMarginWidth:Null<String> = null;
	@:noCompletion public var frameMarginHeight:Null<String> = null;
	// (what shows it sets its own selection into the document's (a pointer's drag): Selection's, once made)
	@:noCompletion public var selecting:Null<(Null<Node>, Int, Null<Node>, Int) -> Void> = null;
	// (a script's document, made before its window: the first window shows it, Page takes it)
	@:noCompletion public static var pending:Null<Document> = null;

	@:noCompletion public static function take():Null<Document> {
		var d = pending;
		pending = null;
		return d;
	}

	// the window whose document this is (a script's global), null for most documents
	public var defaultView(default, null):Null<Window> = null;
	// an engine's hooks on this document's changes (null: none)
	public var observer:Null<DomObserver> = null;
	// lazy incrementally-maintained light-DOM indexes for O(1) getElementById and window named lookup
	var idSingle:Null<Map<String, Element>> = null;
	var idMulti:Null<Map<String, Array<Element>>> = null;
	var winNameSingle:Null<Map<String, Element>> = null;
	var winNameMulti:Null<Map<String, Array<Element>>> = null;
	// (the elements by the value of an attribute selectors ask for, made by what asks: AttrIndex.of)
	var attrIndex:Null<AttrIndex> = null;
	// the inert document its templates' contents live in (one made for that: itself)
	var inert:Null<Document> = null;
	var isInert = false;
	// select, option and selectedcontent elements made in it (none: no steps to run)
	var selects = 0;
	// the selects whose selectedcontent is to update (HTML's microtask), run when
	// the outermost DOM operation (depth) or the parse ends
	var microtasks:Array<HTMLSelectElement> = [];
	var depth = 0;
	var parsing = 0;

	public function new() {
		super(Node.DOCUMENT_NODE, null);
		doc = this;
		contentType = "application/xml";
	}

	// "loading" while its scripts run as it is parsed, "interactive" from then, "complete" once loaded: what loads it says
	// (made by a script, complete)
	public var readyState(default, null) = "complete";

	@:noCompletion public function ready(state:String) {
		if (state == readyState) return;
		readyState = state;
		if (state != "loading") dispatchEvent(new Event("readystatechange"));
	}

	public inline function bumpSheets()
		sheetVersion++;

	// (the hosts of the last shadowVersion's changes, shadowHosts.length of them)
	final shadowHosts:Array<Element> = [];

	static inline var SHADOW_HOSTS = 4096;

	// host's shadow tree, its slots' nodes or its sheets changed: it and what it holds styled again, its boxes made
	// again
	public function shadowChanged(host:Null<Element>) {
		shadowVersion++;
		if (host == null || shadowHosts.length == SHADOW_HOSTS) shadowHosts.resize(0) else shadowHosts.push(host);
		if (observer != null && host != null && host.isConnected) observer.shadowChanged(host);
	}

	// the hosts changed since a shadowVersion, some more than once; null: no longer known, any of them
	public function shadowsSince(version:Int):Null<Array<Element>> {
		var n = shadowVersion - version;
		return n > shadowHosts.length ? null : shadowHosts.slice(shadowHosts.length - n);
	}

	// (the changes seen by what shows the document: no host kept for them)
	public function shadowsSeen()
		shadowHosts.resize(0);

	function set_adoptedStyleSheets(v:Array<Dynamic>):Array<Dynamic> {
		adoptedStyleSheets = v ?? [];
		sheetVersion++;
		return adoptedStyleSheets;
	}

	static function html():Document {
		var d = new Document();
		d.isHTML = true;
		d.contentType = "text/html";
		return d;
	}

	override function get_nodeName():String
		return "#document";

	override function parentTarget(event:Event):Null<EventTarget>
		return event.type == "load" ? null : defaultView;

	var impl:Null<DOMImplementation> = null;

	function get_implementation():DOMImplementation {
		if (impl == null) {
			impl = new DOMImplementation();
			impl.owner = this;
		}
		return impl;
	}

	override function get_ownerDocument():Null<Document>
		return null;

	// the document's selection (the Selection API's: one range, or none)
	public function getSelection():Selection
		return selection ?? (selection = new Selection(this));

	// (one in a shadow tree: its host here)
	function get_activeElement():Null<Element> {
		var f = focused != null && focused.isConnected ? focused : null;
		return cast Node.retarget(f ?? body ?? documentElement, this);
	}

	// the focus update steps (HTML 6.6.4): the focus moved to el (null: the viewport), :focus,
	// :focus-visible (visible: a key moved it) and :focus-within moved with it, the host told
	// (what shows a text field fires its change event then); then, events: blur and focusout at
	// the old, focus and focusin at the new (none for the focus fixup)
	public function moveFocus(el:Null<Element>, visible:Bool, events:Bool) {
		var was = focused;
		if (was == el) return;
		if (was != null) clearFocusStates();
		focused = el;
		if (host != null) host.focusMoved(was, el, visible);
		if (events && was != null) focusEvents(was, "blur", "focusout", el);
		// (a listener may have moved it on)
		if (focused != el || el == null) return;
		setFocusStates(el, visible);
		if (events) focusEvents(el, "focus", "focusin", was);
	}

	// (a focus event at el, then its bubbling twin; both composed per UI Events)
	@:access(helder.engine.dom.Event)
	@:access(helder.engine.dom.FocusEvent)
	static function focusEvents(el:Element, type:String, twin:String, related:Null<Element>) {
		var e = new FocusEvent(type);
		e.relatedTarget = related;
		e.composed = true;
		fire(el, e);
		e = new FocusEvent(twin);
		e.relatedTarget = related;
		e.bubbles = true;
		e.composed = true;
		fire(el, e);
	}

	function clearFocusStates() {
		var bits = ElementState.FOCUS | ElementState.FOCUS_VISIBLE;
		for (e in focusHosts)
			e.setState(bits, false);
		focusHosts.resize(0);
		for (e in focusWithin)
			e.setState(ElementState.FOCUS_WITHIN, false);
		focusWithin.resize(0);
		focusVisible = false;
	}

	// (focus preserved across moveBefore: restore focused and refresh :focus/:focus-within without events)
	function restoreFocus(el:Element, visible:Bool) {
		clearFocusStates();
		focused = el;
		setFocusStates(el, visible);
	}

	// (:focus and :focus-visible on el and its shadow-including ancestor hosts; :focus-within on flat-tree ancestors)
	function setFocusStates(el:Element, visible:Bool) {
		focusVisible = visible;
		var bits = ElementState.FOCUS | (visible ? ElementState.FOCUS_VISIBLE : 0);
		el.setState(bits, true);
		focusHosts.push(el);
		if (Node.shadows != null) {
			var r = el.root();
			while (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow) {
				var h = (cast r : DocumentFragment).host;
				if (h == null) break;
				h.setState(bits, true);
				focusHosts.push(h);
				r = h.root();
			}
		}
		var n:Null<Element> = el;
		while (n != null) {
			n.setState(ElementState.FOCUS_WITHIN, true);
			focusWithin.push(n);
			n = Node.shadows == null ? n.parentElement : Slots.flatParentElement(n);
		}
	}

	// (the user's input at target: whether a pointer or a key, :focus-visible's)
	@:noCompletion public static function noted(target:EventTarget, type:String)
		if ((type == "pointerdown" || type == "keydown") && Std.isOfType(target, Node)) (cast target : Node).doc.pointed = type == "pointerdown";

	static function fire(target:EventTarget, event:Event) {
		event.isTrusted = true;
		target.dispatch(event);
	}

	function get_compatMode():String
		return mode == Quirks ? "BackCompat" : "CSS1Compat";

	function get_characterSet():String
		return charset;

	function get_doctype():Null<DocumentType> {
		var c = firstChild;
		while (c != null) {
			if (c.nodeType == Node.DOCUMENT_TYPE_NODE) return cast c;
			c = c.nextSibling;
		}
		return null;
	}

	function get_documentElement():Null<Element>
		return Node.firstElement(firstChild, true);

	function htmlChild(test:Element->Bool):Null<Element> {
		var root = documentElement;
		if (root == null || !root.isHTML(Tags.HTML)) return null;
		var c = root.firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE && test(cast c)) return cast c;
			c = c.nextSibling;
		}
		return null;
	}

	function get_head():Null<Element>
		return htmlChild(e -> e.isHTML(Tags.HEAD));

	function get_body():Null<Element>
		return htmlChild(e -> e.isHTML(Tags.BODY) || e.isHTML(Tags.FRAMESET));

	// the first title element's text, its white space stripped and collapsed
	function get_title():String {
		var root = documentElement;
		var title:Null<Element> = null;
		if (root != null && root.ns == Element.SVG && root.localName == "svg") {
			var c = root.firstChild;
			while (c != null && title == null) {
				if (c.nodeType == Node.ELEMENT_NODE && (cast c : Element).ns == Element.SVG && (cast c : Element).localName == "title") title = cast c;
				c = c.nextSibling;
			}
		} else {
			var n = firstChild;
			while (n != null && title == null) {
				if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).isHTML(Tags.TITLE)) title = cast n;
				n = Node.following(n, this);
			}
		}
		if (title == null) return "";
		var text = new StringBuf(), c = title.firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE) text.add((cast c : Text).data);
			c = c.nextSibling;
		}
		// (ASCII whitespace stripped and collapsed)
		var s = text.toString(), words = [], start = -1;
		for (i in 0...s.length + 1) {
			var c = i < s.length ? StringTools.fastCodeAt(s, i) : 32;
			var space = c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
			if (space && start >= 0) {
				words.push(s.substring(start, i));
				start = -1;
			} else if (!space && start < 0) start = i;
		}
		return words.join(" ");
	}

	function set_title(value:String):String {
		var root = documentElement;
		if (root != null && root.ns == Element.SVG && root.localName == "svg") {
			var title:Null<Element> = null;
			var c = root.firstChild;
			while (c != null) {
				if (c.nodeType == Node.ELEMENT_NODE && (cast c : Element).ns == Element.SVG && (cast c : Element).localName == "title") {
					title = cast c;
					break;
				}
				c = c.nextSibling;
			}
			if (title == null) {
				title = createElementNS("http://www.w3.org/2000/svg", "title");
				root.insertBefore(title, root.firstChild);
			}
			title.textContent = value;
			return value;
		}
		if (root != null && root.ns == Element.HTML) {
			var title:Null<Element> = null;
			var n = firstChild;
			while (n != null && title == null) {
				if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).isHTML(Tags.TITLE)) title = cast n;
				n = Node.following(n, this);
			}
			if (title == null) {
				var h = head;
				if (h == null) return value;
				title = createElement("title");
				h.appendChild(title);
			}
			title.textContent = value;
		}
		return value;
	}

	function get_children():HTMLCollection
		return childElements();

	function get_firstElementChild():Null<Element>
		return Node.firstElement(firstChild, true);

	function get_lastElementChild():Null<Element>
		return Node.firstElement(lastChild, false);

	function get_childElementCount():Int
		return Node.elementCount(this);

	public function getElementById(elementId:String):Null<Element> {
		if (elementId == "") return null;
		if (idSingle == null) buildIdIndex();
		var single = idSingle.get(elementId);
		if (single != null) return single;
		if (idMulti != null && idMulti.exists(elementId)) return Node.elementById(this, elementId);
		return null;
	}

	// Fast lookup for unique element by ID (returns null if missing or if multiple elements share the ID).
	@:noCompletion public function uniqueElementById(elementId:String):Null<Element> {
		if (elementId == "") return null;
		if (idSingle == null) buildIdIndex();
		return idSingle.get(elementId);
	}

	@:noCompletion public function hasMultipleId(elementId:String):Bool {
		if (idSingle == null) buildIdIndex();
		return idMulti != null && idMulti.exists(elementId);
	}

	@:noCompletion public static inline function isWindowNamedTag(tag:Int):Bool
		return tag == Tags.EMBED || tag == Tags.FORM || tag == Tags.IMG || tag == Tags.OBJECT;

	// Fast lookup for HTML 7.2.2.3 window named properties (id or embed/form/img/object[name]).
	// Returns null when 0 matches, an Element when 1 match, or MULTI_NAMED sentinel when >= 2 matches.
	@:noCompletion public static final MULTI_NAMED:Dynamic = {};

	@:noCompletion public function windowNamed(name:String):Dynamic {
		if (name == "") return null;
		if (idSingle == null) buildIdIndex();
		var hasIdMulti = idMulti != null && idMulti.exists(name);
		var hasWinMulti = winNameMulti != null && winNameMulti.exists(name);
		if (hasIdMulti || hasWinMulti) return MULTI_NAMED;
		var a = idSingle.get(name);
		var b = winNameSingle != null ? winNameSingle.get(name) : null;
		if (a == null) return b;
		if (b == null || a == b) return a;
		return MULTI_NAMED;
	}

	inline function inLightTree(n:Node):Bool
		return Node.shadows == null ? n.isConnected : n.root() == this;

	function buildIdIndex() {
		idSingle = new Map();
		winNameSingle = new Map();
		var n = firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) indexAddElement(cast n);
			n = Node.following(n, this);
		}
	}

	inline function indexAddElement(e:Element) {
		if (!e.hasAttributes()) return;
		var id = e.valueByNamespace(null, "id");
		if (id != null && id != "") indexAddMap(idSingle, idMulti, id, e, true);
		if (e.ns == Element.HTML && isWindowNamedTag(e.tag)) {
			var nm = e.valueByName("name");
			if (nm != null && nm != "") indexAddMap(winNameSingle, winNameMulti, nm, e, false);
		}
	}

	inline function indexRemoveElement(e:Element) {
		if (!e.hasAttributes()) return;
		var id = e.valueByNamespace(null, "id");
		if (id != null && id != "") indexRemoveMap(idSingle, idMulti, id, e);
		if (e.ns == Element.HTML && isWindowNamedTag(e.tag)) {
			var nm = e.valueByName("name");
			if (nm != null && nm != "") indexRemoveMap(winNameSingle, winNameMulti, nm, e);
		}
	}

	function indexAddMap(single:Map<String, Element>, multi:Null<Map<String, Array<Element>>>, key:String, el:Element, isId:Bool) {
		if (multi != null) {
			var arr = multi.get(key);
			if (arr != null) {
				if (arr.indexOf(el) < 0) arr.push(el);
				return;
			}
		}
		var cur = single.get(key);
		if (cur == null) {
			single.set(key, el);
		} else if (cur != el) {
			single.remove(key);
			var m = multi;
			if (m == null) {
				m = new Map();
				if (isId) idMulti = m else winNameMulti = m;
			}
			m.set(key, [cur, el]);
		}
	}

	function indexRemoveMap(single:Map<String, Element>, multi:Null<Map<String, Array<Element>>>, key:String, el:Element) {
		var cur = single.get(key);
		if (cur == el) {
			single.remove(key);
			return;
		}
		if (multi != null) {
			var arr = multi.get(key);
			if (arr != null) {
				arr.remove(el);
				if (arr.length == 1) {
					multi.remove(key);
					single.set(key, arr[0]);
				} else if (arr.length == 0) {
					multi.remove(key);
				}
			}
		}
	}

	function indexInserted(parent:Node, node:Node) {
		if (idSingle == null || (node.nodeFlags & Node.FLAG_INDEXED) == 0 || !inLightTree(parent)) return;
		var n:Null<Node> = node;
		while (n != null) {
			if ((n.nodeFlags & Node.FLAG_INDEXED) == 0) {
				n = Node.skip(n, node);
				continue;
			}
			if (n.nodeType == Node.ELEMENT_NODE) indexAddElement(cast n);
			n = Node.following(n, node);
		}
	}

	function indexRemoved(parent:Node, node:Node) {
		if (idSingle == null || (node.nodeFlags & Node.FLAG_INDEXED) == 0 || !inLightTree(parent)) return;
		var n:Null<Node> = node;
		while (n != null) {
			if ((n.nodeFlags & Node.FLAG_INDEXED) == 0) {
				n = Node.skip(n, node);
				continue;
			}
			if (n.nodeType == Node.ELEMENT_NODE) indexRemoveElement(cast n);
			n = Node.following(n, node);
		}
	}

	function indexAttrChanged(el:Element, localName:String, old:Null<String>, value:Null<String>) {
		if (idSingle == null) return;
		if (localName == "id") {
			if (!inLightTree(el)) return;
			if (old != null && old != "") indexRemoveMap(idSingle, idMulti, old, el);
			if (value != null && value != "") indexAddMap(idSingle, idMulti, value, el, true);
		} else if (localName == "name" && el.ns == Element.HTML && isWindowNamedTag(el.tag)) {
			if (!inLightTree(el)) return;
			if (old != null && old != "") indexRemoveMap(winNameSingle, winNameMulti, old, el);
			if (value != null && value != "") indexAddMap(winNameSingle, winNameMulti, value, el, false);
		}
	}

	public function getElementsByTagName(qualifiedName:String):HTMLCollection
		return Node.byQualifiedName(this, qualifiedName);

	public function getElementsByTagNameNS(namespace:Null<String>, localName:String):HTMLCollection
		return Node.byNamespace(this, namespace, localName);

	public function getElementsByClassName(classNames:String):HTMLCollection
		return Node.byClassName(this, classNames);

	public function getElementsByName(elementName:String):NodeList
		return new NodeList(this, null, e -> e.namespaceURI == Namespaces.HTML && e.getAttribute("name") == elementName);

	// (a <base> was made in some document: none, no document is looked through for one, each link's href read does)
	@:allow(helder.engine.dom) static var based = false;

	// the document base URL (HTML 2.5.3): first HTML <base href> resolved against fallbackBaseUrl ?? url
	public function baseUrl():String {
		var fallback = fallbackBaseUrl ?? url;
		if (resolveUrl != null && based) {
			var n = firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var e:Element = cast n;
					if (e.isHTML(Tags.BASE)) {
						var href = e.getAttribute("href");
						if (href != null) {
							var resolved = resolveUrl(href, fallback);
							// (base-uri: HTML's set the frozen base URL, blocked the fallback's)
							var base = Policies.base;
							if (resolved != null && (csp == null || base == null || !base(e, resolved))) return resolved;
							break;
						}
					}
				}
				n = Node.following(n, this);
			}
		}
		return fallback;
	}

	// the document's default browsing-context target (HTML 4.2.3: first HTML <base target>, else "")
	public function baseTarget():String {
		if (!based) return "";
		var n = firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if (e.isHTML(Tags.BASE)) {
					var t = e.getAttribute("target");
					if (t != null) return t;
				}
			}
			n = Node.following(n, this);
		}
		return "";
	}

	public function createElement(localName:String):Element {
		if (!Names.validElementLocalName(localName)) throw new DOMException("invalid name", "InvalidCharacterError");
		if (isHTML) localName = Names.lower(localName);
		return Element.create(this, localName, isHTML || contentType == "application/xhtml+xml" ? Namespaces.HTML : null);
	}

	public function createElementNS(namespace:Null<String>, qualifiedName:String):Element {
		var parts = Names.extract(namespace, qualifiedName, true);
		return Element.create(this, parts[2], parts[0], parts[1]);
	}

	public function createRange():Range
		return new Range(this);

	public function createNodeIterator(root:Node, whatToShow = NodeFilter.SHOW_ALL, ?filter:Node->Int):NodeIterator
		return new NodeIterator(root, whatToShow, filter);

	public function createTreeWalker(root:Node, whatToShow = NodeFilter.SHOW_ALL, ?filter:Node->Int):TreeWalker
		return new TreeWalker(root, whatToShow, filter);

	public function createDocumentFragment():DocumentFragment
		return new DocumentFragment(this);

	public function createTextNode(data:String):Text
		return new Text(this, data);

	public function createCDATASection(data:String):CDATASection {
		if (isHTML) throw new DOMException("an HTML document", "NotSupportedError");
		if (data.indexOf("]]>") >= 0) throw new DOMException("]]> in a CDATA section", "InvalidCharacterError");
		return new CDATASection(this, data);
	}

	public function createComment(data:String):Comment
		return new Comment(this, data);

	public function createProcessingInstruction(target:String, data:String):ProcessingInstruction {
		if (!Names.isXmlName(target)) throw new DOMException("invalid target", "InvalidCharacterError");
		if (data.indexOf("?>") >= 0) throw new DOMException("?> in a processing instruction", "InvalidCharacterError");
		return new ProcessingInstruction(this, target, data);
	}

	public function importNode(node:Node, subtree = false):Node {
		if (node.nodeType == Node.DOCUMENT_NODE) throw new DOMException("a document", "NotSupportedError");
		return Node.clone(node, this, subtree, null);
	}

	public function adoptNode(node:Node):Node {
		if (node.nodeType == Node.DOCUMENT_NODE) throw new DOMException("a document", "NotSupportedError");
		if (node.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast node : DocumentFragment).isShadow)
			throw new DOMException("a shadow root", "HierarchyRequestError");
		Node.adopt(node, this);
		return node;
	}

	public function createAttribute(localName:String):Attr {
		if (!Names.validAttributeLocalName(localName)) throw new DOMException("invalid name", "InvalidCharacterError");
		return new Attr(this, isHTML ? Names.lower(localName) : localName, "");
	}

	public function createAttributeNS(namespace:Null<String>, qualifiedName:String):Attr {
		var parts = Names.extract(namespace, qualifiedName, false);
		return new Attr(this, parts[2], "", parts[0], parts[1]);
	}

	public function prepend(...nodes:NodeOrString)
		Node.prependTo(this, nodes.toArray());

	public function append(...nodes:NodeOrString)
		Node.appendTo(this, nodes.toArray());

	public function replaceChildren(...nodes:NodeOrString)
		Node.replaceChildrenOf(this, nodes.toArray());

	public function moveBefore(node:Node, child:Null<Node>)
		Node.moveBeforeIn(this, node, child);

	// a microtask checkpoint (once no operation or parse is running)
	function checkpoint() {
		if (depth > 0 || parsing > 0) return;
		while (microtasks.length > 0) {
			var s = microtasks.shift();
			if (s.pending) s.updateSelectedContent();
		}
	}

	// the appropriate template contents owner document
	function templateOwner():Document {
		if (isInert) return this;
		if (inert == null) {
			var d = new Document();
			d.isHTML = isHTML;
			d.contentType = contentType;
			d.isInert = true;
			inert = d;
		}
		return inert;
	}

	override function cloneOne(document:Document):Node {
		var d = new Document();
		d.isHTML = isHTML;
		d.contentType = contentType;
		d.mode = mode;
		d.scripting = scripting;
		d.url = url;
		d.fallbackBaseUrl = baseUrl();
		return d;
	}
}
