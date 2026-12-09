package helder.engine.dom;

// HTML's forms (4.10): an element's form owner (its form attribute's form,
// else its nearest form ancestor), a form's listed elements (its elements),
// its reset (a reset event, then each resettable element's default back)
// and its submission's events (requestSubmit, a submit button's
// activation: submit, cancelable; no navigation, a page has none).
@:allow(helder.engine.dom)
class Forms {
	// Opt-in host hook invoked when a form submission's submit event is not cancelled (browser navigation).
	public static var onSubmit:Null<(Element, Null<Element>) -> Void> = null;
	static final submitting:Array<Element> = [];

	// the listed elements' local names: what a form owns
	public static function listed(el:Element):Bool
		return el.ns == Element.HTML && switch el.localName {
			case "button" | "fieldset" | "input" | "object" | "output" | "select" | "textarea": true;
			case _: false;
		}

	// HTML 4.10.2: submittable elements
	public static function submittable(el:Element):Bool
		return el.ns == Element.HTML && switch el.localName {
			case "button" | "input" | "object" | "select" | "textarea": true;
			case _: false;
		}

	// its form owner (null: none)
	public static function owner(el:Element):Null<Element> {
		if (!listed(el) && !(el.ns == Element.HTML && (el.localName == "label" || el.localName == "option" || el.localName == "legend"))) return null;
		var id = el.getAttribute("form");
		if (id != null && listed(el)) {
			if (!el.isConnected || id == "") return null;
			var root = el.getRootNode();
			var f:Null<Element> = root == el.doc ? el.doc.getElementById(id) : root.nodeType == Node.DOCUMENT_FRAGMENT_NODE ? (cast root : DocumentFragment)
				.getElementById(id) : null;
			return f != null && f.isHTML(Tags.FORM) ? f : null;
		}
		var p = el.parentElement;
		while (p != null) {
			if (p.isHTML(Tags.FORM)) return p;
			p = p.parentElement;
		}
		return null;
	}

	// a form's elements: its listed elements, image buttons not among them, in tree order (live)
	public static function elements(form:Element):HTMLCollection
		return new HTMLCollection(form.getRootNode(), false, e -> listed(e) && !(e.localName == "input" && type(e) == "image") && owner(e) == form);

	// (an input's or a button's type, lowercased: a button's submit unless reset or button)
	public static function type(el:Element):String {
		if (Std.isOfType(el, HTMLInputElement)) return (cast el : HTMLInputElement).type;
		var t = Names.lower(el.getAttribute("type") ?? "");
		// (a button that says nothing submits, but for one with a command)
		return el.localName != "button" ? t == "" ? "text" : t : t == "reset" || t == "button" ? t : t != "submit" && (el.hasAttribute("command")
			|| el.hasAttribute("commandfor")) ? "button" : "submit";
	}

	public static function isSubmitButton(el:Element):Bool
		return el.ns == Element.HTML && (el.localName == "button" && type(el) == "submit" || el.localName == "input" && (type(el) == "submit" || type(el) == "image"));

	// HTML 4.10.5.1.17: radio button group (same root, same form owner, type=radio, same non-empty name)
	public static function radioGroup(inp:HTMLInputElement):Array<HTMLInputElement> {
		var name = inp.getAttribute("name");
		if (name == null || name == "") return [];
		var own = owner(inp);
		var root = inp.getRootNode();
		var out:Array<HTMLInputElement> = [];
		var n:Null<Node> = root;
		while (n != null) {
			if (Std.isOfType(n, HTMLInputElement)) {
				var r:HTMLInputElement = cast n;
				if (r.type == "radio" && r.getAttribute("name") == name && owner(r) == own) out.push(r);
			}
			n = Node.following(n, root);
		}
		return out;
	}

	// HTML 4.10.21.3: statically validate constraints of a form
	public static function checkValidity(form:Element):Bool {
		var root = form.getRootNode();
		var invalid:Array<Element> = [];
		var n:Null<Node> = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (submittable(el) && owner(el) == form && ValidityState.willValidate(el) && !el.validity.valid)
					invalid.push(el);
			}
			n = Node.following(n, root);
		}
		if (invalid.length == 0) return true;
		for (el in invalid) {
			var ev = new Event("invalid", {bubbles: false, cancelable: true});
			ev.isTrusted = true;
			el.dispatch(ev);
		}
		return false;
	}

	public static function reportValidity(form:Element):Bool
		return checkValidity(form);

	// reset: a reset event, then, unless cancelled, each resettable element's reset algorithm
	public static function reset(form:Element) {
		var e = new Event("reset", {bubbles: true, cancelable: true});
		e.isTrusted = true;
		if (!form.dispatch(e)) return;
		for (el in [for (x in elements(form).elements()) x]) {
			if (Std.isOfType(el, HTMLInputElement)) (cast el : HTMLInputElement).reset();
			else if (Std.isOfType(el, HTMLTextAreaElement)) (cast el : HTMLTextAreaElement).reset();
			else if (Std.isOfType(el, HTMLSelectElement)) (cast el : HTMLSelectElement).reset();
			else if (el.ns == Element.HTML && el.localName == "output" && el.outputDefault != null) {
				var def = el.outputDefault;
				el.outputDefault = null;
				el.textContent = def;
			}
		}
	}

	// the submission's events: interactive validation (unless novalidate), then submit event at the form (false: cancelled)
	public static function submit(form:Element, submitter:Null<Element>, validate = true):Bool {
		if (submitting.indexOf(form) >= 0) return false;
		if (!form.isConnected) return false;
		if (validate) {
			var skip = form.hasAttribute("novalidate") || (submitter != null && submitter.hasAttribute("formnovalidate"));
			if (!skip && !reportValidity(form)) return false;
		}
		submitting.push(form);
		var e = new SubmitEvent("submit", {bubbles: true, cancelable: true}, submitter);
		e.isTrusted = true;
		var ok = try form.dispatch(e) catch (err:Dynamic) {
			submitting.remove(form);
			throw err;
		}
		submitting.remove(form);
		if (ok) navigate(form, submitter);
		return ok;
	}

	// the submission itself, after its events: what a script's form.submit() does, unvalidated
	public static function navigate(form:Element, submitter:Null<Element>)
		if (Names.lower(submitter?.getAttribute("formmethod") ?? form.getAttribute("method") ?? "") == "dialog") {
			var d:Null<Element> = form;
			while (d != null && !Std.isOfType(d, HTMLDialogElement)) d = d.parentElement;
			if (d != null) TopLayer.close(d, submitter?.getAttribute("value"), submitter);
		} else if (form.isConnected && onSubmit != null && !refused(form, submitter)) onSubmit(form, submitter);

	// (form-action: §4.2.4's check of a form submission's navigation, the action's URL; blocked, no navigation)
	static function refused(form:Element, submitter:Null<Element>):Bool {
		var doc = form.ownerDocument, check = Policies.navigating;
		if (doc.csp == null || check == null) return false;
		var action = (submitter != null && submitter.hasAttribute("formaction") ? submitter.getAttribute("formaction") : form.getAttribute("action")) ?? "";
		var url = action == "" ? doc.url : helder.core.url.Url.parse(action, helder.core.url.Url.parse(doc.baseUrl()))?.href();
		return url != null && check(doc, form, url, "form-submission");
	}
}
