package helder.engine.dom;

// HTML's CommandEvent: what a button's command asks of the element it controls
class CommandEvent extends Event {
	public final command:String;
	public final source:Null<Element>;

	public function new(type:String, ?init:Event.EventInit, command = "", ?source:Element) {
		super(type, init);
		this.command = command;
		this.source = source;
	}
}

// HTML's activation behaviours (Element.behaviours), for a click however it
// came (a pointer's, a key's, a script's click()): a checkbox toggled and a
// radio checked before the click's listeners, back if one cancels it, then
// input and change; a label's control focused and clicked; a summary's
// details opened or closed; a form's submit and reset buttons. Installed by
// use: the tags whose markup has them (helder.engine.ui's factories), the
// open world, a script's DOM.
@:allow(helder.engine.dom)
class HtmlActivation implements Behaviours {
	// (a radio's group: the one checked before its click, set back if cancelled)
	var before:Null<HTMLInputElement> = null;
	var was = false;
	var wasIndeterminate = false;

	function new() {}

	// Opt-in link navigation hook (wired by helder.js.dom.Locations so closed-world builds stay lean).
	public static var followLink:Null<Element->Void> = null;
	// (the link it followed last: what shows a document it doesn't know, one without scripts, follows its own)
	public static var followed:Null<Element> = null;

	public static function use()
		if (Element.behaviours == null) Element.behaviours = new HtmlActivation();

	public function has(el:Element):Bool {
		if (el.ns != Element.HTML) return false;
		return switch el.localName {
			case "input" | "button" if (el.disabledControl()): false;
			case "input": switch Forms.type(el) {
					case "checkbox" | "radio": true;
					case "submit" | "image" | "reset": Forms.owner(el) != null;
					case _: false;
				}
			case "button": el.hasAttribute("commandfor") && commandOf(el) != "" || Forms.type(el) != "button" && Forms.owner(el) != null;
			case "label": true;
			case "summary": summarises(el) != null;
			case "a" | "area": el.hasAttribute("href");
			case _: false;
		}
	}

	public function pre(el:Element, event:Event) {
		if (!Std.isOfType(el, HTMLInputElement)) return;
		var i:HTMLInputElement = cast el;
		switch i.type {
			case "checkbox":
				was = i.checked;
				wasIndeterminate = i.indeterminate;
				i.checked = !was;
				i.indeterminate = false;
			case "radio":
				was = i.checked;
				before = was ? null : checkedOf(i);
				i.checked = true;
			case _:
		}
	}

	public function cancel(el:Element, event:Event) {
		if (!Std.isOfType(el, HTMLInputElement)) return;
		var i:HTMLInputElement = cast el;
		switch i.type {
			case "checkbox":
				i.checked = was;
				i.indeterminate = wasIndeterminate;
			case "radio":
				if (before != null && before.type == "radio") before.checked = true else i.checked = was;
				before = null;
			case _:
		}
	}

	public function activate(el:Element, event:Event):Bool {
		// (a button disabled by a listener of the click: no activation, HTML's; a checkbox's toggle stands)
		var toggles = el.localName == "input" && (Forms.type(el) == "checkbox" || Forms.type(el) == "radio");
		if ((el.localName == "input" || el.localName == "button") && !toggles && el.disabledControl()) return true;
		switch el.localName {
			case "input" if (Std.isOfType(el, HTMLInputElement)):
				var i:HTMLInputElement = cast el;
				switch i.type {
					case "checkbox" | "radio":
						// (a radio already checked: no change)
						if (!el.isConnected || i.type == "radio" && was) return true;
						fire(el, new InputEvent("input", {bubbles: true, composed: true}));
						fire(el, new Event("change", {bubbles: true}));
					case "submit" | "image":
						var f = Forms.owner(el);
						if (f == null) return false;
						if (el.isConnected) Forms.submit(f, el);
					case "reset":
						var f = Forms.owner(el);
						if (f == null) return false;
						if (el.isConnected) Forms.reset(f);
					case _: return false;
				}
				return true;
			case "button":
				var f = Forms.owner(el), type = Forms.type(el);
				if (f != null && el.isConnected && type != "button") {
					if (type == "submit") Forms.submit(f, el) else Forms.reset(f);
					return true;
				}
				// (one of a form that submits by default but for its command: nothing)
				if (f != null && el.hasAttribute("command") && Names.lower(el.getAttribute("type") ?? "") != "button") return true;
				return el.hasAttribute("commandfor") && command(el);
			case "label":
				var c = labelled(el);
				var t = Std.isOfType(event.target, Element) ? (cast event.target : Element) : null;
				// (a click on the control, or on something interactive in the label: its own)
				if (c == null || t != null && (c.contains(t) || t != el && interactive(t, el))) return true;
				c.focus();
				var click = new MouseEvent("click", {bubbles: true, cancelable: true, composed: true, detail: 1});
				click.isTrusted = event.isTrusted;
				c.dispatch(click);
				return true;
			case "summary":
				var d = summarises(el);
				if (d == null) return false;
				d.toggleAttribute("open");
				return true;
			case "a" | "area":
				if (!el.hasAttribute("href")) return false;
				if (followLink != null && el.isConnected) followLink(el);
				return true;
			case _:
				return false;
		}
	}

	// a button's command keyword, or its custom one ("": none)
	public static function commandOf(el:Element):String {
		var c = el.getAttribute("command") ?? "", k = Names.lower(c);
		return StringTools.startsWith(c, "--") ? c : COMMANDS.contains(k) ? k : "";
	}

	static final COMMANDS = "show-popover hide-popover toggle-popover show-modal close request-close".split(" ");

	static function command(el:Element):Bool {
		var target = el.controlled(), c = commandOf(el);
		if (target == null) return false;
		var dialog = Std.isOfType(target, HTMLDialogElement);
		if (c == "" || !StringTools.startsWith(c, "--") && TopLayer.popoverState(target) == null && !dialog) return true;
		var e = new CommandEvent("command", {cancelable: true, composed: true}, c, el);
		e.isTrusted = true;
		if (!target.dispatch(e) || !target.isConnected) return true;
		var value = el.getAttribute("value");
		switch c {
			case "show-popover" | "hide-popover" | "toggle-popover":
				TopLayer.invoke(target, c.substr(0, 4), el);
			case _ if (!dialog):
			case "show-modal": if (!target.hasAttribute("open") && !TopLayer.popoverOpen(target)) TopLayer.showModal(target, el);
			case "close": TopLayer.close(target, value, el);
			case "request-close": TopLayer.requestClose(target, value, el);
			case _:
		}
		return true;
	}

	// a label's labeled control: its for's element when labelable, else its first labelable descendant
	public static function labelled(label:Element):Null<Element> {
		var id = label.getAttribute("for");
		if (id != null) {
			var e = label.isConnected ? label.doc.getElementById(id) : null;
			return e != null && labelable(e) ? e : null;
		}
		var n = label.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && labelable(cast n)) return cast n;
			n = Node.following(n, label);
		}
		return null;
	}

	public static function labelable(el:Element):Bool
		return el.ns == Element.HTML && switch el.localName {
			case "button" | "meter" | "output" | "progress" | "select" | "textarea": true;
			case "input": Forms.type(el) != "hidden";
			case _: false;
		}

	// (interactive content between target and the label: its click its own)
	static function interactive(target:Element, label:Element):Bool {
		var e:Null<Element> = target;
		while (e != null && e != label) {
			if (e.ns == Element.HTML) switch e.localName {
				case "a" if (e.hasAttribute("href")):
					return true;
				case "button" | "select" | "textarea" | "details" | "label" | "iframe":
					return true;
				case "input" if (Forms.type(e) != "hidden"):
					return true;
				case _:
			}
			e = e.parentElement;
		}
		return false;
	}

	// (the details whose summary el is: its parent's first summary child, or the fallback summary in a details UA shadow root)
	static function summarises(el:Element):Null<Element> {
		var d = el.parentElement;
		if (d != null && d.isHTML(Tags.DETAILS) && d.firstSummary() == el) return d;
		if (Node.shadows != null) {
			var sr = Slots.rootShadow(el);
			if (sr != null && sr.isUserAgent && sr.host != null && sr.host.isHTML(Tags.DETAILS) && sr.host.firstSummary() == null) return sr.host;
		}
		return null;
	}

	// (the radio of el's group that is checked: same name, same form owner, same tree)
	static function checkedOf(el:HTMLInputElement):Null<HTMLInputElement> {
		var name = el.getAttribute("name");
		if (name == null || name == "") return null;
		var owner = Forms.owner(el), root = el.getRootNode();
		var n = root.firstChild;
		while (n != null) {
			if (n != el && Std.isOfType(n, HTMLInputElement)) {
				var r:HTMLInputElement = cast n;
				if (r.type == "radio" && r.checked && r.getAttribute("name") == name && Forms.owner(r) == owner) return r;
			}
			n = Node.following(n, root);
		}
		return null;
	}

	static function fire(target:EventTarget, event:Event) {
		event.isTrusted = true;
		target.dispatch(event);
	}
}
