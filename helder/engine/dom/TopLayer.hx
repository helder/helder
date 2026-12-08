package helder.engine.dom;

typedef ToggleEventInit = Event.EventInit & {
	var ?oldState:String;
	var ?newState:String;
	var ?source:Element;
}

// (an open popover: whether it closes with the auto or the hint ones, or
// alone, the auto one a hint is in, and what had the focus before the first of them)
@:structInit
class Opened {
	public final el:Element;
	public final mode:String;
	public final parent:Null<Element>;
	public var previous:Null<Element>;
}

// (a toggle event queued)
typedef Toggle = {
	final el:Element;
	var to:String;
	var source:Null<Element>;
}

// HTML's ToggleEvent: a popover's (or details', a dialog's) beforetoggle
// and toggle, from "closed" to "open" or back
class ToggleEvent extends Event {
	public var oldState(default, null):String;
	public var newState(default, null):String;
	public final source:Null<Element>;

	public function new(type:String, ?init:ToggleEventInit) {
		super(type, init);
		oldState = init?.oldState ?? "";
		newState = init?.newState ?? "";
		source = init?.source;
	}
}

// HTML's top layer (6.12, 6.13): the document's modal dialogs and open
// popovers, shown above everything in the order they opened; what is
// outside the topmost modal dialog inert; an auto popover's light dismiss
// (a press outside it, Escape) and a modal dialog's Escape. Their
// states are ElementState's MODAL and POPOVER_OPEN (:modal, :popover-open),
// the rest of their look the user agent sheet's.
@:allow(helder.engine.dom)
class TopLayer {
	// (what a task does later: a host's, else at once)
	@:noCompletion public static var later:Null<(() -> Void)->Void>;

	static function queue(f:() -> Void)
		if (later != null) later(f) else f();

	// ---- popovers

	// the popover attribute's state: auto, manual, hint, or null (none)
	public static function popoverState(el:Element):Null<String>
		return stateOf(el.getAttribute("popover"));

	static function stateOf(v:Null<String>):Null<String>
		return v == null ? null : switch Names.lower(v) {
			case "" | "auto": "auto";
			case "hint": "hint";
			case _: "manual";
		}

	public static inline function popoverOpen(el:Element):Bool
		return el.state & ElementState.POPOVER_OPEN != 0;

	// (whether el can open, or close: no, or what is wrong thrown)
	static function check(el:Element, open:Bool, raise:Bool, removed = false):Bool {
		var none = popoverState(el) == null;
		if (!none && open == popoverOpen(el)) return false;
		if (!none && (removed || el.isConnected && !(open && el.localName == "dialog" && el.hasAttribute("open")))) return true;
		if (raise) throw new DOMException("The element is " + (none ? "not a popover" : el.isConnected ? "an open dialog" : "not connected"), none ? "NotSupportedError" : "InvalidStateError");
		return false;
	}

	static function beforeToggle(el:Element, from:String, to:String, ?source:Element):Bool {
		var e = new ToggleEvent("beforetoggle", {cancelable: to == "open", oldState: from, newState: to, source: source});
		e.isTrusted = true;
		return el.dispatch(e);
	}

	public static function showPopover(el:Element, ?source:Element) {
		if (!check(el, true, true)) return;
		var doc = el.doc, nested = doc.toggling.contains(el);
		if (!nested) doc.toggling.push(el);
		try {
			open(el, doc, !nested, source);
		} catch (e:DOMException) {
			if (!nested) doc.toggling.remove(el);
			throw e;
		}
		if (!nested) doc.toggling.remove(el);
	}

	static function open(el:Element, doc:Document, events:Bool, source:Null<Element>) {
		if (!beforeToggle(el, "closed", "open", source) || !check(el, true, true)) return;
		if (el.doc != doc) throw new DOMException("The element moved to another document", "InvalidStateError");
		var type = popoverState(el), mode = type, parent:Null<Element> = null, restore = false;
		if (type != "manual") {
			// (those that aren't its ancestors close: the hints, an auto one's autos too; one in a hint is a hint)
			var ancestor = ancestorOf(el, "hint", source);
			if (ancestor != null) mode = "hint";
			above(doc, "hint", ancestor, events);
			parent = ancestorOf(el, "auto", source);
			if (mode == "auto") above(doc, "auto", parent, events);
			if (popoverState(el) != type) throw new DOMException("The popover changed its type", "InvalidStateError");
			if (!check(el, true, true)) return;
			restore = !Lambda.exists(doc.popovers, p -> p.mode != "manual");
		}
		var focused = doc.focused, opened:Opened = {el: el, mode: mode, parent: parent, previous: null};
		doc.popovers.push(opened);
		add(doc, el);
		// (its removing steps run: it closes when it leaves)
		doc.selects++;
		el.setState(ElementState.POPOVER_OPEN, true);
		if (el.localName == "dialog") focusIn(el) else {
			var target = autofocus(el);
			if (target != null) target.focus();
		}
		if (restore && popoverState(el) != null) opened.previous = focused;
		toggled(el, "closed", "open", source);
		watch(doc);
	}

	public static function hidePopover(el:Element, focus = true, events = true, removed = false, ?source:Element) {
		if (!check(el, false, true, removed)) return;
		var doc = el.doc, nested = doc.toggling.contains(el), was = Lambda.find(doc.popovers, p -> p.el == el);
		if (was == null) return;
		if (nested) events = false else doc.toggling.push(el);
		if (was.mode == "auto") for (p in doc.popovers.copy()) if (p.mode == "hint" && p.parent == el && popoverOpen(p.el)) hidePopover(p.el, focus, events, true);
		if (was.mode != "manual") above(doc, was.mode, el, events, focus);
		if (popoverOpen(el) && events) {
			beforeToggle(el, "open", "closed", source);
			// (opened by its listener: closed with it)
			if (was.mode != "manual" && popoverOpen(el)) above(doc, was.mode, el, false, focus);
		}
		if (!nested) doc.toggling.remove(el);
		if (!popoverOpen(el)) return;
		doc.popovers.remove(was);
		remove(doc, el);
		el.setState(ElementState.POPOVER_OPEN, false);
		if (events) toggled(el, "open", "closed", source);
		if (focus && was.previous != null && doc.focused != null && Node.shadowIncludingAncestor(el, doc.focused)) was.previous.focus();
	}

	public static function togglePopover(el:Element, ?force:Bool, ?source:Element):Bool {
		if (popoverOpen(el)) {
			if (force != true) hidePopover(el, source);
		} else if (force != false) showPopover(el, source) else check(el, false, true);
		return popoverOpen(el);
	}

	// (its popover attribute became another type: closed)
	static function retyped(el:Element, old:Null<String>) {
		var e = Lambda.find(el.doc.popovers, p -> p.el == el), value = el.getAttribute("popover");
		if (e == null || old == null || stateOf(old) == stateOf(value)) return;
		hidePopover(el, true, true, true);
	}

	// (the toggle event: one queued at a time, from what it was when first queued)
	static function toggled(el:Element, from:String, to:String, ?source:Element) {
		for (t in el.doc.toggles) if (t.el == el) {
			t.to = to;
			t.source = source;
			return;
		}
		var t:Toggle = {el: el, to: to, source: source}, doc = el.doc;
		doc.toggles.push(t);
		queue(() -> {
			doc.toggles.remove(t);
			var e = new ToggleEvent("toggle", {oldState: from, newState: t.to, source: t.source});
			e.isTrusted = true;
			el.dispatch(e);
		});
	}

	// (the open popovers of a mode, bottom to top)
	static function stack(doc:Document, mode:String):Array<Element>
		return [for (p in doc.popovers) if (p.mode == mode) p.el];

	// (the topmost of mode's popovers that el is in, by the tree or by what opens it)
	static function ancestorOf(el:Element, mode:String, source:Null<Element>):Null<Element> {
		var list = stack(el.doc, mode), best = -1;
		for (from in [Slots.flatParent(el), source]) {
			var n:Null<Node> = from;
			while (n != null) {
				var i = list.indexOf(cast n);
				if (i >= 0) {
					if (i > best) best = i;
					break;
				}
				n = Slots.flatParent(n);
			}
		}
		return best < 0 ? null : list[best];
	}

	// (mode's popovers above endpoint hidden, topmost first; null: all)
	static function above(doc:Document, mode:String, endpoint:Null<Element>, events:Bool, focus = false) {
		var list = stack(doc, mode);
		while (list.length > 0 && list[list.length - 1] != endpoint && (endpoint == null || list.contains(endpoint))) {
			var count = list.length;
			hidePopover(list[count - 1], focus, events, true);
			list = stack(doc, mode);
			// (a listener opened another: no more events)
			if (list.length >= count) events = false;
		}
	}

	// (every popover but endpoint and those it is in)
	static function dismiss(doc:Document, endpoint:Null<Element>) {
		var at = Lambda.find(doc.popovers, p -> p.el == endpoint);
		above(doc, "hint", at != null && at.mode == "hint" ? endpoint : null, true);
		above(doc, "auto", at != null && at.mode == "hint" ? at.parent : endpoint, true);
	}

	// (the popover a press at n is in, or that a button there controls: those above it close)
	static function pressed(doc:Document, n:Null<Node>):Null<Element> {
		var found:Null<Element> = null;
		function at(p:Null<Element>)
			if (p != null && (found == null || doc.topLayer.indexOf(p) > doc.topLayer.indexOf(found))) found = p;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (popoverOpen(el) && popoverState(el) != "manual") at(el);
				if (el.hasAttribute("commandfor") ? StringTools.endsWith(Names.lower(el.getAttribute("command") ?? ""), "-popover") : el.hasAttribute("popovertarget")) {
					var t = el.controlled();
					if (t != null && popoverOpen(t) && popoverState(t) != "manual") at(t);
				}
			}
			n = Slots.flatParent(n);
		}
		return found;
	}

	// ---- focus

	// (el or what is in it, where it asks for the focus)
	static function autofocus(within:Node):Null<Element> {
		var n = within;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).hasAttribute("autofocus")) {
				var e:Element = cast n, sr = e.shadow();
				var target = n == within ? e : sr != null && sr.delegatesFocus ? Element.delegateFocusIn(sr) : e.focusable() ? e : null;
				if (target != null) return target;
			}
			n = Node.following(n, within);
		}
		return null;
	}

	// (a button's press: what is wrong is no error)
	public static function invoke(el:Element, action:String, source:Element)
		if (popoverState(el) != null && action != (popoverOpen(el) ? "show" : "hide")) try {
			togglePopover(el, null, source);
		} catch (_:DOMException) {}

	// the dialog focusing steps: what asks for it, else the first that takes it, else the dialog
	static function focusIn(el:Element) {
		var target = autofocus(el), n = el.firstChild;
		while (target == null && n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n, sr = e.shadow();
				target = sr != null && sr.delegatesFocus ? Element.delegateFocusIn(sr) : e.focusable() && e.tabIndex >= 0 ? e : null;
			}
			n = Node.following(n, el);
		}
		if (target == null || target == el) el.doc.moveFocus(el, el.doc.focusVisible, true) else target.focus();
	}

	// ---- dialogs

	public static function showModal(el:Element, ?source:Element) {
		var modal = el.state & ElementState.MODAL != 0;
		if (el.hasAttribute("open") && modal) return;
		if (el.hasAttribute("open")) throw new DOMException("The dialog is already open as a non-modal dialog", "InvalidStateError");
		if (!el.isConnected) throw new DOMException("The dialog is not connected", "InvalidStateError");
		if (popoverOpen(el)) throw new DOMException("The dialog is an open popover", "InvalidStateError");
		if (!beforeToggle(el, "closed", "open", source) || el.hasAttribute("open") || !el.isConnected || popoverOpen(el)) return;
		toggled(el, "closed", "open", source);
		el.setAttribute("open", "");
		el.setState(ElementState.MODAL, true);
		add(el.doc, el);
		opened(el);
		watch(el.doc);
	}

	public static function show(el:Element) {
		if (el.hasAttribute("open") && el.state & ElementState.MODAL == 0) return;
		if (el.hasAttribute("open")) throw new DOMException("The dialog is already open as a modal dialog", "InvalidStateError");
		if (!beforeToggle(el, "closed", "open") || el.hasAttribute("open")) return;
		toggled(el, "closed", "open");
		el.setAttribute("open", "");
		opened(el);
	}

	// (the popovers it isn't in closed, the focus taken in)
	static function opened(el:Element) {
		if (Std.isOfType(el, HTMLDialogElement)) (cast el : HTMLDialogElement).previous = el.doc.focused;
		dismiss(el.doc, ancestorOf(el, "hint", null) ?? ancestorOf(el, "auto", null));
		if (el.isConnected) focusIn(el);
	}

	// a dialog closed: its returnValue set where a result is given, close fired
	public static function close(el:Element, ?result:String, ?source:Element) {
		if (!el.hasAttribute("open")) return;
		beforeToggle(el, "open", "closed", source);
		if (!el.hasAttribute("open")) return;
		toggled(el, "open", "closed", source);
		el.removeAttribute("open");
		var modal = el.state & ElementState.MODAL != 0, doc = el.doc;
		el.setState(ElementState.MODAL, false);
		if (modal) remove(doc, el);
		if (Std.isOfType(el, HTMLDialogElement)) {
			var d:HTMLDialogElement = cast el, previous = d.previous;
			if (result != null) d.returnValue = result;
			d.previous = null;
			if (previous != null && (modal || doc.focused != null && Node.shadowIncludingAncestor(el, doc.focused))) previous.focus();
		}
		queue(() -> {
			var c = new Event("close");
			c.isTrusted = true;
			el.dispatch(c);
		});
	}

	// a dialog asked to close (Escape, requestClose): cancel first, which may be prevented
	public static function requestClose(el:Element, ?result:String, ?source:Element) {
		if (!el.hasAttribute("open")) return;
		var c = new Event("cancel", {cancelable: true});
		c.isTrusted = true;
		if (!el.dispatch(c)) return;
		close(el, result, source);
	}

	// (a details opened or closed: its toggle event, the others of its name in its tree closed)
	static function disclosed(el:Element, open:Bool):Void {
		toggled(el, open ? "closed" : "open", open ? "open" : "closed");
		var name = el.getAttribute("name") ?? "", root = el.getRootNode(), n:Null<Node> = open && name != "" ? root : null;
		while (n != null) {
			if (n != el && n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if (e.isHTML(Tags.DETAILS) && e.hasAttribute("open") && e.getAttribute("name") == name) {
					e.removeAttribute("open");
					return;
				}
			}
			n = Node.following(n, root);
		}
	}

	// ---- the layer

	static function add(doc:Document, el:Element) {
		doc.topLayer.remove(el);
		doc.topLayer.push(el);
	}

	static function remove(doc:Document, el:Element)
		doc.topLayer.remove(el);

	// the topmost modal dialog: what makes the rest of the document inert
	public static function blocking(doc:Document):Null<Element> {
		var i = doc.topLayer.length;
		while (--i >= 0) if (doc.topLayer[i].state & ElementState.MODAL != 0) return doc.topLayer[i];
		return null;
	}

	// whether n is inert: an inert attribute on it or an ancestor, or outside the topmost modal dialog
	public static function inert(n:Node):Bool {
		var m = blocking(n.doc);
		var at:Null<Node> = n;
		while (at != null) {
			if (at.nodeType == Node.ELEMENT_NODE && (cast at : Element).hasAttribute("inert")) return true;
			at = at.parentNode;
		}
		return m != null && !m.contains(n);
	}

	// (an element of the layer leaving the document: closed, as its removing steps do)
	static function removed(el:Element) {
		if (popoverOpen(el)) hidePopover(el, false, false, true);
		if (el.localName == "dialog" && el.state & ElementState.MODAL != 0) {
			el.setState(ElementState.MODAL, false);
			el.removeAttribute("open");
			remove(el.doc, el);
		}
	}

	// (the document's listeners: a press outside the auto popovers and Escape dismiss them, Escape cancels a
	// modal dialog, what a modal dialog blocks gets no input)
	static function watch(doc:Document) {
		if (doc.watched) return;
		doc.watched = true;
		var target:EventTarget = doc.defaultView ?? doc;
		for (type in "pointerdown pointerup mousedown mouseup click dblclick contextmenu wheel".split(" ")) {
			var f:Event->Void = null;
			f = e -> {
				var t = e.target;
				if (t == null || !Std.isOfType(t, Node)) return;
				var n:Node = cast t;
				// (light dismiss: a press and its release in the same one, or in none, close those above it)
				if (doc.popovers.length > 0) {
					if (type == "pointerdown") doc.pressed = pressed(doc, n);
					else if (type == "pointerup" && pressed(doc, n) == doc.pressed) dismiss(doc, doc.pressed);
				}
				if (e.isTrusted && inert(n)) {
					e.stopImmediatePropagation();
					e.preventDefault();
				}
			};
			target.listen(type, f, f, {capture: true});
		}
		var escape:Event->Void = e -> {
			if (!Std.isOfType(e, KeyboardEvent) || (cast e : KeyboardEvent).key != "Escape" || e.defaultPrevented) return;
			var top = doc.topLayer[doc.topLayer.length - 1];
			if (top == null) return;
			if (popoverOpen(top) && popoverState(top) != "manual") hidePopover(top);
			else if (top.state & ElementState.MODAL != 0) requestClose(top);
		};
		target.listen("keydown", escape, escape);
	}
}
