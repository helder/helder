package helder.engine.dom;

typedef ToggleEventInit = Event.EventInit & {
	var ?oldState:String;
	var ?newState:String;
}

// HTML's ToggleEvent: a popover's (or details', a dialog's) beforetoggle
// and toggle, from "closed" to "open" or back
class ToggleEvent extends Event {
	public var oldState(default, null):String;
	public var newState(default, null):String;

	public function new(type:String, ?init:ToggleEventInit) {
		super(type, init);
		oldState = init?.oldState ?? "";
		newState = init?.newState ?? "";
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
	public static function popoverState(el:Element):Null<String> {
		var v = el.getAttribute("popover");
		if (v == null) return null;
		return switch v.toLowerCase() {
			case "" | "auto": "auto";
			case "manual": "manual";
			case "hint": "hint";
			case _: "manual";
		}
	}

	public static inline function popoverOpen(el:Element):Bool
		return el.state & ElementState.POPOVER_OPEN != 0;

	static function check(el:Element, open:Bool, raise:Bool):Bool {
		var bad = popoverState(el) == null ? "not a popover"
			: open == popoverOpen(el) ? null
			: !el.isConnected ? "not connected"
			: open && el.localName == "dialog" && el.hasAttribute("open") && !popoverOpen(el) ? "an open dialog"
			: null;
		if (popoverState(el) != null && open == popoverOpen(el)) return false;
		if (bad != null) {
			if (raise) throw new DOMException("The element is " + bad, popoverState(el) == null ? "NotSupportedError" : "InvalidStateError");
			return false;
		}
		return true;
	}

	public static function showPopover(el:Element, ?source:Element) {
		if (!check(el, true, true)) return;
		var doc = el.doc;
		var e = new ToggleEvent("beforetoggle", {cancelable: true, oldState: "closed", newState: "open"});
		e.isTrusted = true;
		if (!el.dispatch(e) || !check(el, true, false)) return;
		if (popoverState(el) == "auto" || popoverState(el) == "hint") {
			// (the auto popovers that aren't its ancestors close: the stack down to its nearest open ancestor)
			var ancestor = autoAncestor(el, source);
			hideUntil(doc, ancestor, false);
		}
		add(doc, el);
		// (its removing steps run: it closes when it leaves)
		doc.selects++;
		el.setState(ElementState.POPOVER_OPEN, true);
		toggled(el, "closed", "open");
		watch(doc);
	}

	public static function hidePopover(el:Element, focus = true, events = true) {
		if (!check(el, false, true)) return;
		var doc = el.doc;
		if (popoverState(el) == "auto") hideUntil(doc, el, events);
		if (!popoverOpen(el)) return;
		if (events) {
			var e = new ToggleEvent("beforetoggle", {oldState: "open", newState: "closed"});
			e.isTrusted = true;
			el.dispatch(e);
			if (!popoverOpen(el)) return;
		}
		remove(doc, el);
		el.setState(ElementState.POPOVER_OPEN, false);
		if (events) toggled(el, "open", "closed");
	}

	public static function togglePopover(el:Element, ?force:Bool):Bool {
		var open = popoverOpen(el);
		if (force == null ? open : !force) {
			if (open) hidePopover(el);
		} else if (!open) showPopover(el);
		return popoverOpen(el);
	}

	// (the toggle event, coalesced as HTML's: one queued at a time)
	static function toggled(el:Element, from:String, to:String)
		queue(() -> {
			var e = new ToggleEvent("toggle", {oldState: from, newState: to});
			e.isTrusted = true;
			el.dispatch(e);
		});

	// (the open auto popovers, bottom to top)
	static function autos(doc:Document):Array<Element>
		return [for (e in doc.topLayer) if (popoverOpen(e) && popoverState(e) != "manual") e];

	// (the nearest open auto popover el is in, by the tree or by what opened it)
	static function autoAncestor(el:Element, ?source:Element):Null<Element> {
		var stack = autos(el.doc);
		var best = -1;
		for (from in [el.parentNode, source]) {
			var n:Null<Node> = from;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var i = stack.indexOf(cast n);
					if (i > best) best = i;
				}
				n = n.parentNode;
			}
		}
		return best < 0 ? null : stack[best];
	}

	// (the open auto popovers above endpoint hidden, topmost first; null: all)
	static function hideUntil(doc:Document, endpoint:Null<Element>, events:Bool) {
		var stack = autos(doc);
		var i = stack.length;
		while (--i >= 0) {
			var e = stack[i];
			if (e == endpoint) break;
			hidePopover(e, false, events);
		}
	}

	// ---- dialogs

	public static function showModal(el:Element) {
		if (el.hasAttribute("open") && el.state & ElementState.MODAL != 0) return;
		if (el.hasAttribute("open")) throw new DOMException("The dialog is already open as a non-modal dialog", "InvalidStateError");
		if (!el.isConnected) throw new DOMException("The dialog is not connected", "InvalidStateError");
		if (popoverOpen(el)) throw new DOMException("The dialog is an open popover", "InvalidStateError");
		var e = new ToggleEvent("beforetoggle", {cancelable: true, oldState: "closed", newState: "open"});
		e.isTrusted = true;
		if (!el.dispatch(e) || el.hasAttribute("open") || !el.isConnected) return;
		el.setAttribute("open", "");
		el.setState(ElementState.MODAL, true);
		hideUntil(el.doc, null, true);
		add(el.doc, el);
		toggled(el, "closed", "open");
		watch(el.doc);
	}

	public static function show(el:Element) {
		if (el.hasAttribute("open") && el.state & ElementState.MODAL == 0) return;
		if (el.hasAttribute("open")) throw new DOMException("The dialog is already open as a modal dialog", "InvalidStateError");
		var e = new ToggleEvent("beforetoggle", {cancelable: true, oldState: "closed", newState: "open"});
		e.isTrusted = true;
		if (!el.dispatch(e) || el.hasAttribute("open")) return;
		el.setAttribute("open", "");
		toggled(el, "closed", "open");
	}

	// a dialog closed: its returnValue set where a result is given, close fired
	public static function close(el:Element, ?result:String) {
		if (!el.hasAttribute("open")) return;
		var e = new ToggleEvent("beforetoggle", {oldState: "open", newState: "closed"});
		e.isTrusted = true;
		el.dispatch(e);
		if (!el.hasAttribute("open")) return;
		el.removeAttribute("open");
		var modal = el.state & ElementState.MODAL != 0;
		el.setState(ElementState.MODAL, false);
		if (modal) remove(el.doc, el);
		if (result != null && Std.isOfType(el, HTMLDialogElement)) (cast el : HTMLDialogElement).returnValue = result;
		toggled(el, "open", "closed");
		queue(() -> {
			var c = new Event("close");
			c.isTrusted = true;
			el.dispatch(c);
		});
	}

	// a dialog asked to close (Escape, requestClose): cancel first, which may be prevented
	public static function requestClose(el:Element, ?result:String) {
		if (!el.hasAttribute("open")) return;
		var c = new Event("cancel", {cancelable: true});
		c.isTrusted = true;
		if (!el.dispatch(c)) return;
		close(el, result);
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
		if (popoverOpen(el)) hidePopover(el, false, false);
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
		for (type in ["pointerdown", "pointerup", "mousedown", "mouseup", "click", "dblclick", "contextmenu", "wheel"]) {
			var f:Event->Void = null;
			f = e -> {
				var t = e.target;
				if (t == null || !Std.isOfType(t, Node)) return;
				var n:Node = cast t;
				if (type == "pointerdown") {
					// (light dismiss: the auto popovers above the one pressed in, or all)
					var stack = autos(doc);
					if (stack.length > 0) {
						var inside:Null<Element> = null;
						for (p in stack) if (p.contains(n)) inside = p;
						hideUntil(doc, inside, true);
					}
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
			if (popoverOpen(top) && popoverState(top) != "manual") hideUntil(doc, autoAncestor(top), true);
			else if (top.state & ElementState.MODAL != 0) requestClose(top);
		};
		target.listen("keydown", escape, escape);
	}
}
