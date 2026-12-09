package helder.engine.dom;

import helder.engine.dom.ShadowRoot.ShadowRootInit;

// The DOM's Element (4.9) with ParentNode, ChildNode and
// NonDocumentTypeChildNode's members, and HTML's innerHTML and outerHTML.
// Every element is made by create (the spec's "create an element"): the one
// place that picks an element's class (a template's HTMLTemplateElement).
@:allow(helder.engine.dom)
class Element extends Node {
	public var namespaceURI(default, null):Null<String>;
	public var prefix(default, null):Null<String>;
	public var localName(default, null):String;
	public var tagName(get, never):String;
	public var id(get, set):String;
	public var className(get, set):String;
	public var classList(get, never):DOMTokenList;
	public var slot(get, set):String;
	public var attributes(get, never):NamedNodeMap;
	public var children(get, never):HTMLCollection;
	public var firstElementChild(get, never):Null<Element>;
	public var lastElementChild(get, never):Null<Element>;
	public var childElementCount(get, never):Int;
	public var previousElementSibling(get, never):Null<Element>;
	public var nextElementSibling(get, never):Null<Element>;
	public var innerHTML(get, set):String;
	public var outerHTML(get, set):String;
	public var shadowRoot(get, never):Null<ShadowRoot>;
	public var assignedSlot(get, never):Null<Element>;
	// its dynamic state (ElementState's bits): an engine's extra, as source
	// offsets are, set by setState; 0 (all off) on a printed page
	public var state(default, null):Int = 0;
	public var validity(get, never):ValidityState;
	public var willValidate(get, never):Bool;
	public var validationMessage(get, never):String;

	// the namespace as a number (HTML, SVG, MATHML, OTHER) and the local name's Tags id
	var ns:Int;
	var tag:Int;
	var attrs(default, set):Null<Array<Attr>> = null;
	// the parser's attributes, not yet Attr nodes (Attrs' spans of src; null: none, or made)
	var raw(default, set):Null<Array<Int>> = null;
	var src:Null<String> = null;
	var _validity:Null<ValidityState> = null;
	var customValidity:String = "";
	var outputDefault:Null<String> = null;
	var selectQueued = false;
	// AOT compiled class slot cache (CompiledStyles): dense slot IDs + 64-bit bitmask, invalidated on class mutation
	@:noCompletion public var slotVersion:Int = -1;
	@:noCompletion public var slotMaskLo:Int = 0;
	@:noCompletion public var slotMaskHi:Int = 0;
	@:noCompletion public var slotIds:Null<Array<Int>> = null;
	// Cached null-namespace id and class attributes for lock-free O(1) CSS selector matching.
	// Maintained on the main thread; worker threads in CssParallel only perform read-only loads.
	@:noCompletion public static inline var IC_DIRTY = 1;
	@:noCompletion public static inline var IC_TOKENS_READY = 2;
	@:noCompletion public static inline var IC_SINGLE_CLASS = 4;
	@:noCompletion public static inline var IC_CLASS_LOWER = 8;
	@:noCompletion public static inline var IC_ID_LOWER = 16;
	@:noCompletion public var _icState:Int = IC_CLASS_LOWER | IC_ID_LOWER;
	@:noCompletion public var _cachedId:Null<String> = null;
	@:noCompletion public var _cachedClass:Null<String> = null;
	@:noCompletion public var _cachedClassTokens:Null<Array<String>> = null;
	@:noCompletion public var _cachedClassLowerTokens:Null<Array<String>> = null;

	inline function set_attrs(v:Null<Array<Attr>>):Null<Array<Attr>> {
		if (v != null && v.length > 0) _icState = IC_DIRTY;
		return this.attrs = v;
	}

	inline function set_raw(v:Null<Array<Int>>):Null<Array<Int>> {
		if (v != null) _icState = IC_DIRTY;
		return this.raw = v;
	}

	static function hasAsciiUpper(s:String):Bool {
		var i = 0, n = s.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(s, i);
			if (c <= 90 && c >= 65) return true;
			i++;
		}
		return false;
	}

	function updateCachedId(value:Null<String>) {
		_cachedId = value;
		if (value == null || value.length == 0 || !hasAsciiUpper(value)) _icState |= IC_ID_LOWER;
		else _icState &= ~IC_ID_LOWER;
	}

	function updateCachedClass(value:Null<String>) {
		_cachedClass = value;
		_cachedClassTokens = null;
		_cachedClassLowerTokens = null;
		var st = _icState & ~(IC_TOKENS_READY | IC_SINGLE_CLASS | IC_CLASS_LOWER);
		if (value == null || value.length == 0) {
			st |= IC_CLASS_LOWER;
		} else {
			var n = value.length, i = 0, hasSpace = false, hasUpper = false;
			while (i < n) {
				var c = StringTools.fastCodeAt(value, i);
				if (c <= 90) {
					if (c >= 65) hasUpper = true;
					else if (c == 32 || c == 9 || c == 10 || c == 12 || c == 13) hasSpace = true;
				}
				i++;
			}
			if (!hasSpace) st |= IC_SINGLE_CLASS;
			if (!hasUpper) st |= IC_CLASS_LOWER;
		}
		_icState = st;
	}

	// Sync cached id and class from raw/attrs on the main thread (never called from worker threads).
	@:noCompletion public function syncIdClass() {
		var idVal:Null<String> = null, clsVal:Null<String> = null;
		var r = raw;
		if (r != null && attrs == null) {
			var s = src, len = r.length, k = 0;
			while (k < len) {
				var w = r[k];
				if ((w & (Attrs.REF | Attrs.NAME_DIRTY)) == 0) {
					var from = r[k + 1], nlen = r[k + 2] - from;
					if (nlen == 2) {
						if (idVal == null && StringTools.fastCodeAt(s, from) == "i".code && StringTools.fastCodeAt(s, from + 1) == "d".code) {
							idVal = Attrs.valueAt(s, r, k);
							if (clsVal != null) break;
						}
					} else if (nlen == 5) {
						if (clsVal == null && StringTools.fastCodeAt(s, from) == "c".code && StringTools.fastCodeAt(s, from + 1) == "l".code
							&& StringTools.fastCodeAt(s, from + 2) == "a".code && StringTools.fastCodeAt(s, from + 3) == "s".code
							&& StringTools.fastCodeAt(s, from + 4) == "s".code) {
							clsVal = Attrs.valueAt(s, r, k);
							if (idVal != null) break;
						}
					}
				} else {
					var nm = Attrs.nameAt(s, r, k);
					if (nm == "id") {
						if (idVal == null) {
							idVal = Attrs.valueAt(s, r, k);
							if (clsVal != null) break;
						}
					} else if (nm == "class") {
						if (clsVal == null) {
							clsVal = Attrs.valueAt(s, r, k);
							if (idVal != null) break;
						}
					}
				}
				k += Attrs.SIZE;
			}
		} else {
			var al = attrs;
			if (al != null) {
				var i = 0, n = al.length;
				while (i < n) {
					var a = al[i];
					if (a.namespaceURI == null) {
						if (a.localName == "id") {
							if (idVal == null) {
								idVal = a.data;
								if (clsVal != null) break;
							}
						} else if (a.localName == "class") {
							if (clsVal == null) {
								clsVal = a.data;
								if (idVal != null) break;
							}
						}
					}
					i++;
				}
			}
		}
		_icState = 0;
		updateCachedId(idVal);
		updateCachedClass(clsVal);
	}

	@:noCompletion public inline function htmlTagId():Int
		return ns == HTML ? tag : 0;

	@:noCompletion public static var queueSelect:Null<Element->Void> = null;

	static inline var HTML = 0;
	static inline var SVG = 1;
	static inline var MATHML = 2;
	static inline var OTHER = 3;

	function new(doc:Document, localName:String, namespace:Null<String>, prefix:Null<String>, id = -1) {
		super(Node.ELEMENT_NODE, doc);
		this.localName = localName;
		this.namespaceURI = namespace;
		this.prefix = prefix;
		ns = switch namespace {
			case Namespaces.HTML: HTML;
			case Namespaces.SVG: SVG;
			case Namespaces.MATHML: MATHML;
			case _: OTHER;
		}
		tag = ns == OTHER ? Tags.OTHER : id >= 0 ? id : Tags.id(localName);
		if (tag == Tags.BASE) Document.based = true;
		// (a name the parser knows by its number: no string compared)
		if (tag != Tags.OTHER) switch tag {
			case Tags.STYLE: nodeFlags = Node.FLAG_SHEET | Node.FLAG_HOOKED;
			case Tags.LINK: nodeFlags = Node.FLAG_SHEET | Node.FLAG_HOOKED;
			case Tags.IFRAME | Tags.FRAME | Tags.SCRIPT | Tags.META | Tags.ANNOTATION_XML: nodeFlags = Node.FLAG_HOOKED;
			case Tags.INPUT | Tags.TEXTAREA | Tags.SELECT | Tags.BUTTON | Tags.DETAILS if (ns == HTML): nodeFlags = Node.FLAG_CONTROL;
			case Tags.BASE if (ns == HTML): nodeFlags = Node.FLAG_BASE;
			case _:
		}
		else if (localName == "style") nodeFlags = Node.FLAG_SHEET | Node.FLAG_HOOKED;
		else if (localName == "link") nodeFlags = Node.FLAG_SHEET | Node.FLAG_HOOKED;
		else if (localName == "slot") nodeFlags = Node.FLAG_SLOT;
		else if (localName == "iframe" || localName == "frame" || localName == "script" || localName == "meta" || localName.indexOf("-") >= 0) nodeFlags = Node.FLAG_HOOKED;
		else if (ns == HTML) switch localName {
			case "input" | "textarea" | "select" | "button" | "progress" | "meter" | "details":
				nodeFlags = Node.FLAG_CONTROL;
			case "base": nodeFlags = Node.FLAG_BASE;
			case _:
		}
	}

	// create an element (no custom elements: the element interface for the name and namespace)
	static function create(document:Document, localName:String, namespace:Null<String>, ?prefix:String, id = -1):Element {
		if (namespace == Namespaces.HTML) switch id >= 0 ? id : Tags.id(localName) {
			case Tags.TEMPLATE: return new HTMLTemplateElement(document, prefix);
			case Tags.OPTION: return new HTMLOptionElement(document, prefix);
			case Tags.SELECT: return new HTMLSelectElement(document, prefix);
			case Tags.DIALOG: return new HTMLDialogElement(document, prefix);
			case Tags.INPUT: return new HTMLInputElement(document, prefix);
			case Tags.TEXTAREA: return new HTMLTextAreaElement(document, prefix);
			case Tags.OTHER: switch localName {
				case "selectedcontent": return new HTMLSelectedContentElement(document, prefix);
				#if !macro
				// (its context, helder.engine.canvas's rasterizer, not in a macro's reach)
				case "canvas": return new HTMLCanvasElement(document, prefix);
				#end
				case _:
			}
			case _:
		}
		return new Element(document, localName, namespace, prefix, id);
	}

	function get_validity():ValidityState
		return _validity ?? (_validity = new ValidityState(this));

	function get_willValidate():Bool
		return ValidityState.willValidate(this);

	function get_validationMessage():String
		return ValidityState.validationMessage(this);

	public function checkValidity():Bool
		return ValidityState.checkValidity(this);

	public function reportValidity():Bool
		return ValidityState.reportValidity(this);

	public function setCustomValidity(error:String)
		customValidity = error == null ? "" : StringTools.replace(StringTools.replace(error, "\r\n", "\n"), "\r", "\n");

	function enqueueSelect() {
		if (selectQueued || queueSelect == null) return;
		selectQueued = true;
		queueSelect(this);
	}

	public function fireSelect() {
		selectQueued = false;
		for (type in ["selectionchange", "select"]) {
			var ev = new Event(type, {bubbles: true, cancelable: false});
			ev.isTrusted = true;
			dispatch(ev);
		}
	}

	// HTMLOrSVGElement's focus(): the focusing steps, delegating into a delegatesFocus shadow tree when present
	// (visible: its :focus-visible; null: as the last focused element's, with none unless a pointer's press led here,
	// and a text field's always, Selectors 4 §9.3)
	public function focus(?visible:Bool) {
		var sr = shadow();
		if (sr != null && sr.delegatesFocus) {
			if (!isConnected || closestInert()) return;
			if (doc.focused != null && Node.shadowIncludingAncestor(sr, doc.focused)) return;
			var target = delegateFocusIn(sr);
			if (target != null && doc.focused != target) focusTarget(target, visible);
			return;
		}
		if (doc.focused == this || !focusable()) return;
		focusTarget(this, visible);
	}

	// (what a keyboard types into: its focus always shown)
	function typed():Bool {
		if (namespaceURI != Namespaces.HTML) return false;
		return switch localName {
			case "textarea": true;
			case "input": switch Names.lower(getAttribute("type") ?? "") {
					case "button" | "checkbox" | "color" | "file" | "hidden" | "image" | "radio" | "range" | "reset" | "submit": false;
					case _: true;
				}
			case _: false;
		}
	}

	function focusTarget(target:Element, ?asked:Bool) {
		var was = doc.focused;
		if (was == target) return;
		var visible = asked ?? (target.typed() || (was == null ? !doc.pointed : doc.focusVisible));
		if (was == null) {
			doc.moveFocus(target, visible, true);
			return;
		}
		doc.clearFocusStates();
		doc.focused = null;
		if (doc.host != null) doc.host.focusMoved(was, null, false);
		Document.focusEvents(was, "blur", "focusout", target);
		if (doc.focused != null || !target.isConnected) return;
		doc.focused = target;
		if (doc.host != null) doc.host.focusMoved(null, target, visible);
		doc.setFocusStates(target, visible);
		Document.focusEvents(target, "focus", "focusin", was);
	}

	static function delegateFocusIn(sr:ShadowRoot):Null<Element> {
		var asks = TopLayer.autofocus(sr);
		if (asks != null) return asks;
		var n:Null<Node> = sr.firstChild;
		while (n != null) {
			if (n.nodeType != Node.ELEMENT_NODE) {
				n = Node.following(n, sr);
				continue;
			}
			var e:Element = cast n;
			if (e.hasAttribute("inert")) {
				n = Node.skip(n, sr);
				continue;
			}
			var sub = e.shadow();
			if (sub != null) {
				if (sub.delegatesFocus) {
					var inner = delegateFocusIn(sub);
					if (inner != null) return inner;
				} else if (e.focusable()) {
					return e;
				}
				n = Node.skip(n, sr);
				continue;
			}
			if (Slots.isSlot(e) && Slots.assigned(e).length > 0) {
				n = Node.skip(n, sr);
				continue;
			}
			if (e.focusable()) return e;
			n = Node.following(n, sr);
		}
		return null;
	}

	// HTMLOrSVGElement's blur(): the viewport focused, when this (or its shadow tree) was
	public function blur() {
		var f = doc.focused;
		if (f == null) return;
		if (f == this) {
			doc.moveFocus(null, false, true);
			return;
		}
		var sr = shadow();
		if (sr != null && Node.shadowIncludingAncestor(sr, f)) doc.moveFocus(null, false, true);
	}

	// its tabindex attribute's integer, else its default (0 for what takes the focus by itself, else -1)
	public var tabIndex(get, set):Int;

	function get_tabIndex():Int {
		var v = parseInteger(getAttribute("tabindex"));
		if (v != null) return v;
		var by = ns == HTML && (switch localName {
			case "a" | "area" | "button" | "frame" | "iframe" | "input" | "object" | "select" | "textarea": true;
			case "summary": parentElement != null && parentElement.isHTML(Tags.DETAILS) && parentElement.firstSummary() == this;
			case _: false;
		});
		return by || ns == SVG && localName == "a" ? 0 : -1;
	}

	function set_tabIndex(v:Int):Int {
		setAttribute("tabindex", Std.string(v));
		return v;
	}

	// a focusable area (HTML 6.6.2): connected, rendered where something shows it, not
	// inert, and given a tabindex or one of the elements that take the focus by themselves
	public function focusable():Bool {
		if (!isConnected || closestInert()) return false;
		var by = parseInteger(getAttribute("tabindex")) != null || ns == HTML && (switch localName {
			case "a" | "area": hasAttribute("href");
			case "button" | "select" | "textarea": !disabledControl();
			case "input": Names.lower(getAttribute("type") ?? "") != "hidden" && !disabledControl();
			case "iframe" | "frame" | "object": true;
			case "summary": parentElement != null && parentElement.isHTML(Tags.DETAILS) && parentElement.firstSummary() == this;
			case _: isEditingHost();
		}) || ns == SVG && localName == "a" && (hasAttribute("href") || hasAttributeNS(Namespaces.XLINK, "href"));
		if (!by) return false;
		// (shown: boxes where something lays the document out)
		return doc.host == null || doc.host.rendered(this);
	}

	// (a form control disabled: its own attribute, or a disabled fieldset's outside its first legend)
	function disabledControl():Bool {
		if (hasAttribute("disabled")) return true;
		var child:Element = this, p = parentElement;
		while (p != null) {
			if (p.isHTML(Tags.FIELDSET) && p.hasAttribute("disabled")) {
				var legend = p.firstChildNamed("legend");
				if (legend == null || child != legend) return true;
			}
			child = p;
			p = p.parentElement;
		}
		return false;
	}

	function closestInert():Bool {
		if (Node.shadows == null) {
			var e:Null<Element> = this;
			while (e != null) {
				if (e.hasAttribute("inert")) return true;
				e = e.parentElement;
			}
			return false;
		}
		var n:Null<Node> = this;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).hasAttribute("inert")) return true;
			n = n.shadowIncludingParent();
		}
		return false;
	}

	// (contenteditable true, plaintext-only or empty, its parent's not: an editing host)
	function isEditingHost():Bool {
		var v = getAttribute("contenteditable");
		if (v == null) return false;
		v = Names.lower(v);
		return v == "" || v == "true" || v == "plaintext-only";
	}

	function firstSummary():Null<Element> {
		var c = firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE && (cast c : Element).isHTML(Tags.SUMMARY)) return cast c;
			c = c.nextSibling;
		}
		return null;
	}

	function firstChildNamed(name:String):Null<Element> {
		var c = firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE && (cast c : Element).localName == name && (cast c : Element).ns == HTML) return cast c;
			c = c.nextSibling;
		}
		return null;
	}

	// (HTML's rules for parsing integers: null when it is none)
	static function parseInteger(s:Null<String>):Null<Int> {
		if (s == null) return null;
		var i = 0, n = s.length;
		while (i < n && " \t\n\x0C\r".indexOf(s.charAt(i)) >= 0) i++;
		var neg = false;
		if (i < n && (s.charAt(i) == "-" || s.charAt(i) == "+")) neg = s.charAt(i++) == "-";
		var start = i;
		var v = 0.0;
		while (i < n && s.charCodeAt(i) >= "0".code && s.charCodeAt(i) <= "9".code) v = v * 10 + (s.charCodeAt(i++) - "0".code);
		if (i == start || v > (neg ? 2147483648.0 : 2147483647.0)) return null;
		return Std.int(neg ? -v : v);
	}

	static function parseNonNegativeInteger(s:Null<String>):Null<Int> {
		var v = parseInteger(s);
		return v != null && v >= 0 ? v : null;
	}

	// (the HTML standard's steps for its elements, run by the DOM's algorithms:
	// insertion, post-connection, removing, moving and attribute change steps,
	// and the parser's children parsed steps; select, option and
	// selectedcontent have some)
	function insertionSteps() {}

	function postConnection() {}

	function removingSteps()
		if (state & (ElementState.POPOVER_OPEN | ElementState.MODAL) != 0) TopLayer.removed(this);

	// (a button's popovertarget: a click shows, hides or toggles it)
	// (HTML's activation behaviours beyond a popover button's: a checkbox's, a label's, a summary's,
	// a form's buttons'; linked by use, HtmlActivation.use)
	@:noCompletion public static var behaviours:Null<Behaviours> = null;
	// (the element an attribute stands for, where a script may have set it: popoverTargetElement)
	@:noCompletion public static var associated:Null<(Element, String) -> Null<Element>> = null;
	// (the elements aria-labelledby stands for, a script's too)
	@:noCompletion public static var labelledBy:Null<Element->Array<Element>> = null;
	// (whether a custom element has a state: :state())
	@:noCompletion public static var stated:Null<(Element, String) -> Bool> = null;
	// (a custom element's own role and ARIA attributes, its ElementInternals')
	@:noCompletion public static var semantics:Null<(Element, String) -> Null<String>> = null;
	// (custom elements' reactions: a registry's, where a script has one)
	@:noCompletion public static var custom:Null<CustomHooks> = null;

	override function hasActivation():Bool
		return (localName == "button" || localName == "input") && namespaceURI == Namespaces.HTML && hasAttribute("popovertarget") || behaviours != null && behaviours.has(this);

	override function preActivate(event:Event)
		if (behaviours != null) behaviours.pre(this, event);

	override function cancelActivate(event:Event)
		if (behaviours != null) behaviours.cancel(this, event);

	override function activate(event:Event):Bool {
		if (behaviours != null && behaviours.activate(this, event)) return true;
		if (localName == "input" && !["button", "submit", "image", "reset"].contains(Names.lower(getAttribute("type") ?? ""))) return false;
		var target = controlled(), action = Names.lower(getAttribute("popovertargetaction") ?? "");
		if (target == null || disabledControl() || TopLayer.popoverState(target) == null) return false;
		TopLayer.invoke(target, action, this);
		return true;
	}

	// (the element a button controls)
	function controlled():Null<Element> {
		var by = hasAttribute("commandfor") ? "commandfor" : "popovertarget", id = getAttribute(by);
		return id == null ? null : associated != null ? associated(this, by) : doc.getElementById(id);
	}

	public function showPopover()
		TopLayer.showPopover(this);

	public function hidePopover()
		TopLayer.hidePopover(this);

	public function togglePopover(?force:Bool):Bool
		return TopLayer.togglePopover(this, force);

	function movingSteps() {}

	function attributeChangeSteps(localName:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {}

	function childrenParsed() {}

	// (the parser's: its attributes set at once, as created)
	function attributesSet() {}

	inline function isHTML(id:Int):Bool
		return ns == HTML && tag == id;

	function qualifiedName():String
		return prefix == null ? localName : prefix + ":" + localName;

	override function get_nodeName():String
		return get_tagName();

	static var upperTags:Null<Array<String>> = null;

	static function upperTag(id:Int):String {
		var u = upperTags;
		if (u == null) u = upperTags = [for (n in @:privateAccess Tags.NAMES) Names.upper(n)];
		return u[id];
	}

	function get_tagName():String {
		if (prefix == null) {
			if (ns == HTML && doc.isHTML) return tag > 0 ? upperTag(tag) : Names.upper(localName);
			return localName;
		}
		var q = prefix + ":" + localName;
		return ns == HTML && doc.isHTML ? Names.upper(q) : q;
	}

	override function get_textContent():Null<String>
		return Node.descendantText(this);

	override function set_textContent(v:Null<String>):Null<String> {
		Node.replaceAll(v == null || v == "" ? null : doc.createTextNode(v), this);
		return v;
	}

	function get_id():String
		return (_icState & IC_DIRTY) == 0 ? (_cachedId ?? "") : (valueByNamespace(null, "id") ?? "");

	function set_id(v:String):String {
		setAttrValue("id", v);
		return v;
	}

	function get_className():String
		return (_icState & IC_DIRTY) == 0 ? (_cachedClass ?? "") : (valueByNamespace(null, "class") ?? "");

	function set_className(v:String):String {
		setAttrValue("class", v);
		return v;
	}

	function get_slot():String
		return attrValue("slot");

	function set_slot(v:String):String {
		setAttrValue("slot", v);
		return v;
	}

	function get_classList():DOMTokenList
		return views().classList ?? (views().classList = new DOMTokenList(this, "class"));

	function get_attributes():NamedNodeMap
		return views().attributes ?? (views().attributes = new NamedNodeMap(this));

	function get_children():HTMLCollection
		return childElements();

	function get_firstElementChild():Null<Element>
		return Node.firstElement(firstChild, true);

	function get_lastElementChild():Null<Element>
		return Node.firstElement(lastChild, false);

	function get_childElementCount():Int
		return Node.elementCount(this);

	function get_previousElementSibling():Null<Element>
		return Node.firstElement(previousSibling, false);

	function get_nextElementSibling():Null<Element>
		return Node.firstElement(nextSibling, true);

	function get_innerHTML():String
		return Serializer.children(this);

	// (its shadow root, open or closed)
	inline function shadow():Null<ShadowRoot>
		return rare == null ? null : rare.shadow;

	// (a script element's "already started")
	@:noCompletion public var started(get, set):Bool;

	inline function get_started():Bool
		return rare != null && rare.started;

	inline function set_started(v:Bool):Bool
		return (rare ??= new EventTarget.TargetRare()).started = v;

	// (HTML's [[CryptographicNonce]]: its nonce attribute's value, or what that held before CSP hid it)
	@:noCompletion public var nonce(get, set):String;

	function get_nonce():String
		return rare?.nonce ?? getAttribute("nonce") ?? "";

	function set_nonce(v:String):String
		return (rare ??= new EventTarget.TargetRare()).nonce = v;

	// (a script element's "force async": true until the parser or async says otherwise)
	@:noCompletion public var forceAsync(get, set):Bool;

	inline function get_forceAsync():Bool
		return rare == null || !rare.ordered;

	inline function set_forceAsync(v:Bool):Bool {
		if (!v || rare != null) (rare ??= new EventTarget.TargetRare()).ordered = !v;
		return v;
	}

	var replaced(get, set):Dynamic;

	inline function get_replaced():Dynamic
		return rare == null ? null : rare.content;

	inline function set_replaced(c:Dynamic):Dynamic {
		if (c != null || rare != null) (rare ??= new EventTarget.TargetRare()).content = c;
		return c;
	}

	function get_shadowRoot():Null<ShadowRoot> {
		var s = shadow();
		return s != null && s.mode == "open" && !s.isUserAgent ? s : null;
	}

	function get_assignedSlot():Null<Element>
		return Slots.find(this, true);

	// the DOM's "attach a shadow root": an HTML element of a shadow host's name, a declarative root of its mode replaced
	public function attachShadow(init:ShadowRootInit):ShadowRoot {
		if (namespaceURI != Namespaces.HTML) throw new DOMException("This element does not support attachShadow", "NotSupportedError");
		if (!validCustomName(localName) && !SHADOW_HOSTS.contains(localName))
			throw new DOMException("This element does not support attachShadow", "NotSupportedError");
		if (custom != null && validCustomName(localName) && custom.shadowDisabled(this))
			throw new DOMException("attachShadow is disabled for this custom element", "NotSupportedError");
		var was = shadow();
		if (was != null) {
			if (!was.declarative || was.mode != init.mode || was.isUserAgent)
				throw new DOMException("This element already hosts a shadow root", "NotSupportedError");
			Node.replaceAll(null, was);
			was.declarative = false;
			doc.shadowChanged(this);
			return was;
		}
		Slots.use();
		var s = new ShadowRoot(this, init);
		(rare ??= new EventTarget.TargetRare()).shadow = s;
		markFlags(Node.FLAG_HOOKED);
		doc.shadowChanged(this);
		return s;
	}

	// Internal user-agent shadow root for built-in elements (form controls, etc.):
	// always closed, non-clonable, non-serializable, never exposed via JS shadowRoot or ElementInternals.
	public function attachUserAgentShadow(delegatesFocus = false, slotAssignment = "named"):ShadowRoot {
		if (shadow() != null) throw new DOMException("This element already hosts a shadow root", "NotSupportedError");
		Slots.use();
		var s = new ShadowRoot(this, {
			mode: "closed",
			delegatesFocus: delegatesFocus,
			slotAssignment: slotAssignment,
			clonable: false,
			serializable: false
		});
		s.isUserAgent = true;
		// (given as its host is inserted, before anything is styled: no change told)
		(rare ??= new EventTarget.TargetRare()).shadow = s;
		markFlags(Node.FLAG_HOOKED);
		return s;
	}

	// Returns the internal user-agent shadow root if one is attached, else null.
	public function userAgentShadow():Null<ShadowRoot> {
		var s = shadow();
		return s != null && s.isUserAgent ? s : null;
	}

	static final SHADOW_HOSTS = "article aside blockquote body div footer h1 h2 h3 h4 h5 h6 header main nav p section span".split(" ");

	// a valid custom element name (HTML 4.13.2): a lowercase ASCII letter, a dash, no uppercase, not a reserved name
	public static function validCustomName(name:String):Bool {
		if (name.length == 0 || !(name.charCodeAt(0) >= "a".code && name.charCodeAt(0) <= "z".code) || name.indexOf("-") < 0) return false;
		for (i in 0...name.length) {
			var c = name.charCodeAt(i);
			if (c < 0x80 && !(c >= "a".code && c <= "z".code || c >= "0".code && c <= "9".code || c == "-".code || c == ".".code || c == "_".code)) return false;
		}
		return !["annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri", "font-face-format", "font-face-name", "missing-glyph"]
			.contains(name);
	}

	function set_innerHTML(v:String):String {
		var fragment = TreeBuilder.fragment(v, this, null);
		var target:Node = isHTML(Tags.TEMPLATE) ? (cast this : HTMLTemplateElement).content : this;
		Node.replaceAll(fragment, target);
		return v;
	}

	function get_outerHTML():String
		return Serializer.node(this);

	function set_outerHTML(v:String):String {
		var parent = parentNode;
		if (parent == null) return v;
		if (parent.nodeType == Node.DOCUMENT_NODE) throw new DOMException("the document element", "NoModificationAllowedError");
		var context:Element = parent.nodeType == Node.DOCUMENT_FRAGMENT_NODE ? create(doc, "body", Namespaces.HTML) : cast parent;
		Node.replace(this, TreeBuilder.fragment(v, context, null), parent);
		return v;
	}

	// the attribute list as Attr nodes (the parser's made now, in their order)
	function attrList():Array<Attr> {
		var r = raw;
		if (r != null) {
			var st = _icState;
			raw = null;
			var s = src, len = r.length, list = [], k = 0;
			while (k < len) {
				var a = new Attr(doc, Attrs.nameAt(s, r, k), Attrs.valueAt(s, r, k));
				a.ownerElement = this;
				list.push(a);
				k += Attrs.SIZE;
			}
			src = null;
			attrs = attrs == null ? list : list.concat(attrs);
			_icState = st;
		}
		return attrs ?? NONE;
	}

	static final NONE:Array<Attr> = [];

	inline function rawCount():Int
		return raw == null ? 0 : Std.int(raw.length / Attrs.SIZE);

	public function hasAttributes():Bool
		return raw != null || attrs != null && attrs.length > 0;

	public function getAttributeNames():Array<String> {
		if (raw != null && attrs == null) return [for (i in 0...rawCount()) Attrs.name(src, raw, i)];
		return [for (a in attrList()) a.qualifiedName()];
	}

	public function getAttribute(qualifiedName:String):Null<String>
		return valueByName(qualifiedName);

	public function getAttributeNS(namespace:Null<String>, localName:String):Null<String>
		return valueByNamespace(namespace, localName);

	// (the value of get an attribute by name, read from the parser's spans when they are still all there is)
	function valueByName(qualifiedName:String):Null<String> {
		var r = raw;
		if (r != null && attrs == null) {
			if (ns == HTML && doc.isHTML) qualifiedName = Names.lower(qualifiedName);
			var s = src, len = r.length, k = 0;
			while (k < len) {
				if (Attrs.nameIsAt(s, r, k, qualifiedName)) return Attrs.valueAt(s, r, k);
				k += Attrs.SIZE;
			}
			return null;
		}
		var al = attrs;
		if (al == null) return null;
		if (ns == HTML && doc.isHTML) qualifiedName = Names.lower(qualifiedName);
		var i = 0, n = al.length;
		while (i < n) {
			var a = al[i];
			if (a.prefix == null ? a.localName == qualifiedName : a.qualifiedName() == qualifiedName) return a.data;
			i++;
		}
		return null;
	}

	// (by namespace and local name: the parser's attributes have none)
	function valueByNamespace(namespace:Null<String>, localName:String):Null<String> {
		if (namespace == null || namespace == "") {
			if ((_icState & IC_DIRTY) == 0) {
				if (localName == "class") return _cachedClass;
				if (localName == "id") return _cachedId;
			}
			var r = raw;
			if (r != null && attrs == null) {
				var s = src, len = r.length, k = 0;
				while (k < len) {
					if (Attrs.nameIsAt(s, r, k, localName)) return Attrs.valueAt(s, r, k);
					k += Attrs.SIZE;
				}
				return null;
			}
			var al = attrs;
			if (al == null) return null;
			var i = 0, n = al.length;
			while (i < n) {
				var a = al[i];
				if (a.namespaceURI == null && a.localName == localName) return a.data;
				i++;
			}
			return null;
		}
		if (raw != null && attrs == null) return null;
		var al = attrs;
		if (al == null) return null;
		var i = 0, n = al.length;
		while (i < n) {
			var a = al[i];
			if (a.localName == localName && a.namespaceURI == namespace) return a.data;
			i++;
		}
		return null;
	}

	// CSSOM View's scrollIntoView: true or nothing, its top at the start; false
	// its end; an object's block and inline ("start", "center", "end",
	// "nearest") and behavior ("smooth": glided); what shows the document
	// scrolls (its host)
	public function scrollIntoView(?options:Dynamic) {
		var host = ownerDocument?.host;
		if (host == null) return;
		var block = "start", across = "nearest", smooth = false;
		if (options == false) block = "end" else if (options != null && options != true) {
			var o:ScrollIntoViewOptions = options;
			block = o.block ?? "start";
			// (inline a keyword in Haxe: a quoted field, {"inline": "center"}, as the web names it)
			across = Reflect.field(options, "inline") ?? "nearest";
			smooth = o.behavior == "smooth";
		}
		host.scrollIntoView(this, block, across, smooth);
	}

	public function setAttribute(qualifiedName:String, value:String) {
		if (!Names.validAttributeLocalName(qualifiedName)) throw new DOMException("invalid name", "InvalidCharacterError");
		if (ns == HTML && doc.isHTML) qualifiedName = Names.lower(qualifiedName);
		for (a in attrList())
			if (a.prefix == null ? a.localName == qualifiedName : a.qualifiedName() == qualifiedName) {
				changeAttr(a, value);
				return;
			}
		appendAttr(new Attr(doc, qualifiedName, value));
	}

	public function setAttributeNS(namespace:Null<String>, qualifiedName:String, value:String) {
		if ((namespace == null || namespace == "") && qualifiedName.indexOf(":") < 0 && qualifiedName != "xmlns" && Names.validAttributeLocalName(qualifiedName)) {
			setAttrValue(qualifiedName, value, null, null);
			return;
		}
		var parts = Names.extract(namespace, qualifiedName, false);
		setAttrValue(parts[2], value, parts[1], parts[0]);
	}

	public function removeAttribute(qualifiedName:String) {
		if (raw != null && attrs == null) {
			var q = ns == HTML && doc.isHTML ? Names.lower(qualifiedName) : qualifiedName;
			var found = false;
			for (i in 0...rawCount())
				if (Attrs.nameIs(src, raw, i, q)) {
					found = true;
					break;
				}
			if (!found) return;
		}
		var a = byName(qualifiedName);
		if (a != null) removeAttr(a);
	}

	public function removeAttributeNS(namespace:Null<String>, localName:String) {
		var a = byNamespace(namespace, localName);
		if (a != null) removeAttr(a);
	}

	public function toggleAttribute(qualifiedName:String, ?force:Bool):Bool {
		if (!Names.validAttributeLocalName(qualifiedName)) throw new DOMException("invalid name", "InvalidCharacterError");
		if (ns == HTML && doc.isHTML) qualifiedName = Names.lower(qualifiedName);
		var found:Null<Attr> = null;
		for (a in attrList())
			if (a.qualifiedName() == qualifiedName) {
				found = a;
				break;
			}
		if (found == null) {
			if (force == null || force) {
				appendAttr(new Attr(doc, qualifiedName, ""));
				return true;
			}
			return false;
		}
		if (force == null || !force) {
			removeAttr(found);
			return false;
		}
		return true;
	}

	public function hasAttribute(qualifiedName:String):Bool {
		if (raw == null || attrs != null) return valueByName(qualifiedName) != null;
		return hasLowerAttribute(ns == HTML && doc.isHTML ? Names.lower(qualifiedName) : qualifiedName);
	}

	// (a name in lower case already, or not to be lowered)
	function hasLowerAttribute(qualifiedName:String):Bool {
		// (the parser's: by name in place, no value made)
		var r = raw;
		if (r != null && attrs == null) {
			var s = src, len = r.length, k = 0;
			while (k < len) {
				if (Attrs.nameIsAt(s, r, k, qualifiedName)) return true;
				k += Attrs.SIZE;
			}
			return false;
		}
		return valueByName(qualifiedName) != null;
	}

	public function hasAttributeNS(namespace:Null<String>, localName:String):Bool {
		// (the parser's: by name in place, no value made)
		if (namespace == null || namespace == "") {
			if ((_icState & IC_DIRTY) == 0) {
				if (localName == "class") return _cachedClass != null;
				if (localName == "id") return _cachedId != null;
			}
			var r = raw;
			if (r != null && attrs == null) {
				var s = src, len = r.length, k = 0;
				while (k < len) {
					if (Attrs.nameIsAt(s, r, k, localName)) return true;
					k += Attrs.SIZE;
				}
				return false;
			}
			var al = attrs;
			if (al == null) return false;
			var i = 0, n = al.length;
			while (i < n) {
				var a = al[i];
				if (a.namespaceURI == null && a.localName == localName) return true;
				i++;
			}
			return false;
		}
		if (raw != null && attrs == null) return false;
		var al = attrs;
		if (al == null) return false;
		var i = 0, n = al.length;
		while (i < n) {
			var a = al[i];
			if (a.localName == localName && a.namespaceURI == namespace) return true;
			i++;
		}
		return false;
	}

	public function getAttributeNode(qualifiedName:String):Null<Attr>
		return byName(qualifiedName);

	public function getAttributeNodeNS(namespace:Null<String>, localName:String):Null<Attr>
		return byNamespace(namespace, localName);

	public function setAttributeNode(attr:Attr):Null<Attr>
		return setAttr(attr);

	public function setAttributeNodeNS(attr:Attr):Null<Attr>
		return setAttr(attr);

	public function removeAttributeNode(attr:Attr):Attr {
		if (!attrList().contains(attr)) throw new DOMException("not an attribute of this element", "NotFoundError");
		removeAttr(attr);
		return attr;
	}

	public function getElementsByTagName(qualifiedName:String):HTMLCollection
		return Node.byQualifiedName(this, qualifiedName);

	public function getElementsByTagNameNS(namespace:Null<String>, localName:String):HTMLCollection
		return Node.byNamespace(this, namespace, localName);

	public function getElementsByClassName(classNames:String):HTMLCollection
		return Node.byClassName(this, classNames);

	public function insertAdjacentElement(where:String, element:Element):Null<Element>
		return cast insertAdjacent(where, element);

	public function insertAdjacentText(where:String, data:String)
		insertAdjacent(where, doc.createTextNode(data));

	public function insertAdjacentHTML(where:String, html:String) {
		var pos = Names.lower(where);
		var context:Null<Node> = switch pos {
			case "beforebegin" | "afterend": parentNode;
			case "afterbegin" | "beforeend": this;
			case _: throw new DOMException("not a position: " + where, "SyntaxError");
		}
		if (context == null || context.nodeType == Node.DOCUMENT_NODE)
			throw new DOMException("The element has no parent.", "NoModificationAllowedError");
		var el:Element = context.nodeType == Node.ELEMENT_NODE ? cast context : create(doc, "body", Namespaces.HTML);
		if (doc.isHTML && el.isHTML(Tags.HTML)) el = create(doc, "body", Namespaces.HTML);
		var frag = TreeBuilder.fragment(html, el, null);
		switch pos {
			case "beforebegin": Node.preInsert(frag, parentNode, this);
			case "afterbegin": Node.preInsert(frag, this, firstChild);
			case "beforeend": Node.preInsert(frag, this, null);
			case "afterend": Node.preInsert(frag, parentNode, nextSibling);
			case _:
		}
	}

	function insertAdjacent(where:String, node:Node):Null<Node> {
		return switch Names.lower(where) {
			case "beforebegin": parentNode == null ? null : Node.preInsert(node, parentNode, this);
			case "afterbegin": Node.preInsert(node, this, firstChild);
			case "beforeend": Node.preInsert(node, this, null);
			case "afterend": parentNode == null ? null : Node.preInsert(node, parentNode, nextSibling);
			case _: throw new DOMException("not a position: " + where, "SyntaxError");
		}
	}

	public function prepend(...nodes:NodeOrString)
		Node.prependTo(this, nodes.toArray());

	public function append(...nodes:NodeOrString)
		Node.appendTo(this, nodes.toArray());

	public function replaceChildren(...nodes:NodeOrString)
		Node.replaceChildrenOf(this, nodes.toArray());

	public function moveBefore(node:Node, child:Null<Node>)
		Node.moveBeforeIn(this, node, child);

	public function before(...nodes:NodeOrString)
		Node.before(this, nodes.toArray());

	public function after(...nodes:NodeOrString)
		Node.after(this, nodes.toArray());

	public function replaceWith(...nodes:NodeOrString)
		Node.replaceWith(this, nodes.toArray());

	public function remove()
		Node.removeSelf(this);

	// get an attribute by name
	function byName(qualifiedName:String):Null<Attr> {
		var attrs = attrList();
		if (attrs.length == 0) return null;
		if (ns == HTML && doc.isHTML) qualifiedName = Names.lower(qualifiedName);
		for (a in attrs)
			if (a.prefix == null ? a.localName == qualifiedName : a.qualifiedName() == qualifiedName) return a;
		return null;
	}

	// get an attribute by namespace and local name
	function byNamespace(namespace:Null<String>, localName:String):Null<Attr> {
		var attrs = attrList();
		if (attrs.length == 0) return null;
		if (namespace == "") namespace = null;
		for (a in attrs)
			if (a.localName == localName && a.namespaceURI == namespace) return a;
		return null;
	}

	// get an attribute value (no namespace)
	inline function attrValue(localName:String):String
		return valueByNamespace(null, localName) ?? "";

	// set an attribute value
	function setAttrValue(localName:String, value:String, ?prefix:String, ?namespace:String) {
		var a = byNamespace(namespace, localName);
		if (a == null) appendAttr(new Attr(doc, localName, value, namespace, prefix)) else changeAttr(a, value);
	}

	// set an attribute
	function setAttr(attr:Attr):Null<Attr> {
		if (attr.ownerElement != null && attr.ownerElement != this) throw new DOMException("an attribute of another element", "InUseAttributeError");
		var old = byNamespace(attr.namespaceURI, attr.localName);
		if (old == attr) return attr;
		if (old != null) replaceAttr(old, attr) else appendAttr(attr);
		return old;
	}

	// the state's bits turned on or off (the document's observer told)
	public function setState(bits:Int, on:Bool)
		changeState(bits, on ? bits : 0);

	public function changeState(mask:Int, bits:Int) {
		var old = state, value = old & ~mask | bits;
		if (value == old) return;
		state = value;
		doc.stateVersion++;
		if (doc.observer != null) doc.observer.stateChanged(this, old, value);
	}

	// handle attribute changes (mutation records will hook in here)
	function attributeChanged(attr:Attr, old:Null<String>, value:Null<String>) {
		var d = doc;
		if (attr.namespaceURI == null) {
			if (attr.localName == "class") {
				slotVersion = -1;
				if ((_icState & IC_DIRTY) == 0) updateCachedClass(value);
			} else if (attr.localName == "id") {
				if ((_icState & IC_DIRTY) == 0) updateCachedId(value);
				if (value != null && value != "" && (nodeFlags & Node.FLAG_INDEXED) == 0) markFlags(Node.FLAG_INDEXED);
				if (d.idSingle != null) d.indexAttrChanged(this, attr.localName, old, value);
			} else if (attr.localName == "name" && ns == HTML && Document.isWindowNamedTag(tag)) {
				if (value != null && value != "" && (nodeFlags & Node.FLAG_INDEXED) == 0) markFlags(Node.FLAG_INDEXED);
				if (d.idSingle != null) d.indexAttrChanged(this, attr.localName, old, value);
			} else if (attr.localName == "is" && value != null && (nodeFlags & Node.FLAG_HOOKED) == 0) {
				markFlags(Node.FLAG_HOOKED);
			} else if (attr.localName == "nonce") {
				if (rare?.nonce != null) rare.nonce = value ?? "";
				// (connected, it may be hidden: Policies.hide)
				if (value != null && (nodeFlags & Node.FLAG_HOOKED) == 0) markFlags(Node.FLAG_HOOKED);
			}
			if (d.attrIndex != null) d.attrIndex.changed(attr.localName);
		}
		d.version++;
		if (Node.record != null) Node.record("attributes", this, attr.localName, attr.namespaceURI, old, [], [], null, null);
		if (d.observer != null) d.observer.attributeChanged(this, attr.namespaceURI, attr.localName, old, value);
		d.depth++;
		if (state & ElementState.POPOVER_OPEN != 0 && attr.localName == "popover" && attr.namespaceURI == null) TopLayer.retyped(this, old);
		if (attr.localName == "open" && (old == null) != (value == null) && attr.namespaceURI == null && isHTML(Tags.DETAILS)) TopLayer.disclosed(this, value != null);
		attributeChangeSteps(attr.localName, old, value, attr.namespaceURI);
		d.depth--;
		d.checkpoint();
		if (Node.shadows != null) Node.shadows.attributeChanged(this, attr.localName, attr.namespaceURI, old, value);
		if (custom != null && ((nodeFlags & Node.FLAG_HOOKED) != 0 || (attr.localName == "disabled" && localName == "fieldset") || (attr.localName == "src" && localName == "img")))
			custom.attributeChanged(this, attr.localName, old, value, attr.namespaceURI);
	}

	function changeAttr(attr:Attr, value:String) {
		var old = attr.data;
		attr.data = value;
		attributeChanged(attr, old, value);
	}

	function appendAttr(attr:Attr) {
		attrList();
		if (attrs == null) attrs = [];
		attrs.push(attr);
		attr.ownerElement = this;
		attr.doc = doc;
		attributeChanged(attr, null, attr.data);
	}

	function removeAttr(attr:Attr) {
		attrs.remove(attr);
		attr.ownerElement = null;
		attributeChanged(attr, attr.data, null);
	}

	function replaceAttr(old:Attr, attr:Attr) {
		attrs[attrs.indexOf(old)] = attr;
		attr.ownerElement = this;
		attr.doc = doc;
		old.ownerElement = null;
		attributeChanged(attr, old.data, attr.data);
	}

	// locate a namespace prefix
	function locatePrefix(namespace:String):Null<String> {
		var e:Null<Element> = this;
		while (e != null) {
			if (e.namespaceURI == namespace && e.prefix != null) return e.prefix;
			// (the parser's attributes, not made yet, are in no namespace)
			for (a in e.attrs ?? NONE)
				if (a.prefix == "xmlns" && a.data == namespace) return a.localName;
			e = e.parentElement;
		}
		return null;
	}

	// locate a namespace
	function locateNamespace(prefix:Null<String>):Null<String> {
		if (prefix == "xml") return Namespaces.XML;
		if (prefix == "xmlns") return Namespaces.XMLNS;
		var e:Null<Element> = this;
		while (e != null) {
			if (e.namespaceURI != null && e.prefix == prefix) return e.namespaceURI;
			for (a in e.attrs ?? NONE)
				if (a.namespaceURI == Namespaces.XMLNS && (prefix != null ? a.prefix == "xmlns" && a.localName == prefix : a.prefix == null && a.localName == "xmlns"))
					return a.data == "" ? null : a.data;
			e = e.parentElement;
		}
		return null;
	}

	// (the HTML standard's cloning steps: a template's)
	function cloningSteps(copy:Element, subtree:Bool) {}

	// (adopting steps: the attributes', a template's contents')
	function adopted(old:Document)
		for (a in attrs ?? NONE)
			a.doc = doc;

	override function cloneOne(document:Document):Node {
		var copy = create(document, localName, namespaceURI, prefix);
		if (raw != null && attrs == null) {
			copy.raw = raw;
			copy.src = src;
			if ((_icState & IC_DIRTY) == 0) {
				copy._cachedId = _cachedId;
				copy._cachedClass = _cachedClass;
				copy._cachedClassTokens = _cachedClassTokens;
				copy._cachedClassLowerTokens = _cachedClassLowerTokens;
				copy._icState = _icState;
			}
			copy.nodeFlags |= nodeFlags & Node.FLAG_PROPAGATE;
			copy.attributesSet();
			return copy;
		}
		for (a in attrList())
			copy.appendAttr(cast a.cloneOne(document));
		return copy;
	}

	override function equalsOne(other:Node):Bool {
		if (other.nodeType != nodeType) return false;
		var o:Element = cast other;
		if (o.namespaceURI != namespaceURI || o.prefix != prefix || o.localName != localName) return false;
		var mine = attrList(), theirs = o.attrList();
		if (mine.length != theirs.length) return false;
		for (a in mine) {
			var found = false;
			for (b in theirs)
				if (a.equalsOne(b)) {
					found = true;
					break;
				}
			if (!found) return false;
		}
		return true;
	}
}

// (CSSOM View's ScrollIntoViewOptions; its inline a quoted field, a keyword in Haxe: {"inline": "center"})
typedef ScrollIntoViewOptions = {
	var ?block:String;
	var ?behavior:String;
}
