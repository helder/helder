package helder.engine.dom;

// HTML's forms (4.10): an element's form owner (its form attribute's form,
// else its nearest form ancestor), a form's listed elements (its elements),
// its reset (a reset event, then each resettable element's default back)
// and its submission's events (requestSubmit, a submit button's
// activation: submit, cancelable; no navigation, a page has none).
@:allow(helder.engine.dom)
class Forms {
	// the listed elements' local names: what a form owns
	public static function listed(el:Element):Bool
		return el.ns == Element.HTML && switch el.localName {
			case "button" | "fieldset" | "input" | "object" | "output" | "select" | "textarea": true;
			case _: false;
		}

	// its form owner (null: none)
	public static function owner(el:Element):Null<Element> {
		if (!listed(el) && !(el.ns == Element.HTML && (el.localName == "label" || el.localName == "option" || el.localName == "legend"))) return null;
		var id = el.getAttribute("form");
		if (id != null && listed(el)) {
			if (!el.isConnected) return null;
			var f = el.doc.getElementById(id);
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
		var t = (el.getAttribute("type") ?? "").toLowerCase();
		return el.localName == "button" ? (t == "reset" || t == "button" ? t : "submit") : t == "" ? "text" : t;
	}

	public static function isSubmitButton(el:Element):Bool
		return el.ns == Element.HTML && (el.localName == "button" && type(el) == "submit" || el.localName == "input" && (type(el) == "submit" || type(el) == "image"));

	// reset: a reset event, then, unless cancelled, each resettable element's reset algorithm
	public static function reset(form:Element) {
		var e = new Event("reset", {bubbles: true, cancelable: true});
		e.isTrusted = true;
		if (!form.dispatch(e)) return;
		for (el in [for (x in elements(form).elements()) x]) {
			if (Std.isOfType(el, HTMLInputElement)) (cast el : HTMLInputElement).reset();
			else if (Std.isOfType(el, HTMLTextAreaElement)) (cast el : HTMLTextAreaElement).reset();
			else if (Std.isOfType(el, HTMLSelectElement)) (cast el : HTMLSelectElement).reset();
		}
	}

	// the submission's events: a submit event at the form, its submitter given (false: cancelled)
	public static function submit(form:Element, submitter:Null<Element>):Bool {
		var e = new SubmitEvent("submit", {bubbles: true, cancelable: true}, submitter);
		e.isTrusted = true;
		return form.dispatch(e);
	}
}
