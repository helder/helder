package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.dom.Forms as DomForms;
import helder.engine.dom.HTMLCollection;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLOptionElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.dom.HtmlActivation;
import helder.engine.dom.Node;
import helder.engine.dom.SubmitEvent;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a select's options as HTMLOptionsCollection: the select and its live list)
class Options {
	public final select:HTMLSelectElement;
	public final list:HTMLCollection;

	public function new(select) {
		this.select = select;
		list = @:privateAccess new HTMLCollection(select, false, e -> Std.isOfType(e, HTMLOptionElement) && @:privateAccess select.listOptions().indexOf(cast e) >= 0);
	}
}

// (a form's elements as HTMLFormControlsCollection)
class Controls {
	public final list:HTMLCollection;

	public function new(list)
		this.list = list;
}

// HTML's form controls as a script sees them (4.10): input, select,
// textarea, option, button, form, label, fieldset, optgroup, legend and
// output, their IDL attributes over helder.engine.dom's state (the one the
// engine's controls show and edit: a value typed is the script's value,
// a value set is what shows); a form's elements, submit, requestSubmit and
// reset; a select's options as HTMLOptionsCollection; Option. Every
// attribute an accessor on its interface's prototype, as WebIDL has it.
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.HTMLSelectElement)
@:access(helder.engine.dom.HTMLOptionElement)
@:access(helder.js.Builtins)
class Forms {
	static inline function element(t:Dynamic):Element
		return self(t, Element);

	public static function setup() {
		HtmlActivation.use();
		var input = proto("HTMLInputElement");
		inline function inp(t:Dynamic):HTMLInputElement
			return self(t, HTMLInputElement);
		attr(input, "value", t -> inp(t).value, (t, v) -> inp(t).value = text(v));
		attr(input, "defaultValue", t -> inp(t).defaultValue, (t, v) -> inp(t).defaultValue = text(v));
		attr(input, "checked", t -> inp(t).checked, (t, v) -> inp(t).checked = bool(v));
		attr(input, "defaultChecked", t -> inp(t).defaultChecked, (t, v) -> inp(t).defaultChecked = bool(v));
		attr(input, "indeterminate", t -> inp(t).indeterminate, (t, v) -> inp(t).indeterminate = bool(v));
		attr(input, "type", t -> inp(t).type, (t, v) -> inp(t).type = str(v));
		for (n in ["name", "placeholder", "autocomplete", "min", "max", "step", "pattern", "alt", "src", "accept", "dirName"])
			string(input, n, n == "dirName" ? "dirname" : n.toLowerCase());
		for (n in ["disabled", "readOnly", "required", "multiple", "autofocus", "formNoValidate"]) boolean(input, n, n.toLowerCase());
		unsigned(input, "size", "size", 20, true);
		integer(input, "maxLength", "maxlength", -1);
		integer(input, "minLength", "minlength", -1);
		attr(input, "valueAsNumber", t -> {
			var i = inp(t);
			return switch i.type {
				case "number" | "range": var f = Std.parseFloat(i.value); Math.isNaN(f) ? Math.NaN : f;
				case _: Math.NaN;
			}
		}, (t, v) -> {
			var i = inp(t), f = num(v);
			if (i.type != "number" && i.type != "range") throw new DOMException("This input element does not support Number values.", "InvalidStateError");
			i.value = Math.isNaN(f) ? "" : Seed.text(f);
		});
		attr(input, "files", t -> null);
		attr(input, "list", t -> {
			var id = element(t).getAttribute("list");
			var e = id == null || !element(t).isConnected ? null : element(t).ownerDocument.getElementById(id);
			return e != null && e.localName == "datalist" ? wrap(e) : null;
		});
		texts(input);

		var area = proto("HTMLTextAreaElement");
		inline function ta(t:Dynamic):HTMLTextAreaElement
			return self(t, HTMLTextAreaElement);
		attr(area, "value", t -> ta(t).value, (t, v) -> ta(t).value = text(v));
		attr(area, "defaultValue", t -> ta(t).defaultValue, (t, v) -> ta(t).defaultValue = text(v));
		attr(area, "textLength", t -> int(ta(t).value.length));
		attr(area, "type", t -> "textarea");
		for (n in ["name", "placeholder", "autocomplete", "wrap", "dirName"]) string(area, n, n == "dirName" ? "dirname" : n);
		for (n in ["disabled", "readOnly", "required", "autofocus"]) boolean(area, n, n.toLowerCase());
		unsigned(area, "rows", "rows", 2, true);
		unsigned(area, "cols", "cols", 20, true);
		integer(area, "maxLength", "maxlength", -1);
		integer(area, "minLength", "minlength", -1);
		texts(area);

		var select = proto("HTMLSelectElement");
		inline function sel(t:Dynamic):HTMLSelectElement
			return self(t, HTMLSelectElement);
		attr(select, "value", t -> sel(t).value, (t, v) -> sel(t).value = text(v));
		attr(select, "selectedIndex", t -> int(sel(t).selectedIndex), (t, v) -> sel(t).selectedIndex = long(v));
		attr(select, "type", t -> sel(t).multiple() ? "select-multiple" : "select-one");
		attr(select, "options", t -> options(sel(t)));
		attr(select, "length", t -> int(sel(t).listOptions().length), (t, v) -> setLength(sel(t), ulong(v)));
		attr(select, "selectedOptions", t -> wrap(@:privateAccess new HTMLCollection(sel(t), false, e -> Std.isOfType(e, HTMLOptionElement) && (cast e : HTMLOptionElement).selected
			&& sel(t).listOptions().indexOf(cast e) >= 0)));
		op(select, "item", 1, (t, a) -> wrap(sel(t).listOptions()[ulong(a[0])]));
		op(select, "namedItem", 1, (t, a) -> wrap((self(options(sel(t)), Options)).list.namedItem(str(a[0]))));
		op(select, "add", 1, (t, a) -> {
			add(sel(t), a[0], arg(a, 1));
			return undef();
		});
		// (remove(): ChildNode's when given no index)
		op(select, "remove", 0, (t, a) -> {
			var s = sel(t);
			if (a.length == 0) Node.removeSelf(s) else {
				var o = s.listOptions()[long(a[0])];
				if (o != null) Node.removeSelf(o);
			}
			return undef();
		});
		for (n in ["name", "autocomplete"]) string(select, n, n);
		for (n in ["disabled", "required", "multiple", "autofocus"]) boolean(select, n, n);
		unsigned(select, "size", "size", 0, false);

		var oc = iface("HTMLOptionsCollection", "HTMLCollection");
		inline function opts(t:Dynamic):Options
			return self(t, Options);
		attr(oc, "length", t -> int(opts(t).list.length), (t, v) -> setLength(opts(t).select, ulong(v)));
		attr(oc, "selectedIndex", t -> int(opts(t).select.selectedIndex), (t, v) -> opts(t).select.selectedIndex = long(v));
		op(oc, "item", 1, (t, a) -> wrap(opts(t).list.item(ulong(a[0]))));
		op(oc, "namedItem", 1, (t, a) -> wrap(opts(t).list.namedItem(str(a[0]))));
		op(oc, "add", 1, (t, a) -> {
			add(opts(t).select, a[0], arg(a, 1));
			return undef();
		});
		op(oc, "remove", 1, (t, a) -> {
			var o = opts(t).list.item(long(a[0]));
			if (o != null) Node.removeSelf(o);
			return undef();
		});

		var option = proto("HTMLOptionElement");
		inline function opt(t:Dynamic):HTMLOptionElement
			return self(t, HTMLOptionElement);
		attr(option, "value", t -> opt(t).value, (t, v) -> opt(t).setAttribute("value", text(v)));
		attr(option, "text", t -> opt(t).text, (t, v) -> opt(t).textContent = text(v));
		attr(option, "label", t -> opt(t).label, (t, v) -> opt(t).setAttribute("label", text(v)));
		attr(option, "selected", t -> opt(t).selected, (t, v) -> opt(t).selected = bool(v));
		attr(option, "defaultSelected", t -> opt(t).defaultSelected, (t, v) -> opt(t).defaultSelected = bool(v));
		attr(option, "index", t -> {
			var o = opt(t), s = o.nearestSelect();
			return int(s == null ? 0 : s.listOptions().indexOf(o));
		});
		attr(option, "form", t -> {
			var s = opt(t).nearestSelect();
			return wrap(s == null ? null : DomForms.owner(s));
		});
		boolean(option, "disabled", "disabled");
		// (Option(text, value, defaultSelected, selected): HTMLOptionElement's legacy factory)
		var make = Builtins.constructor("Option", 0, option, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'Option': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
			var o:HTMLOptionElement = cast Dom.document.createElement("option");
			if (!absent(arg(a, 0)) && str(a[0]) != "") o.append(Dom.document.createTextNode(str(a[0])));
			if (!absent(arg(a, 1))) o.setAttribute("value", str(a[1]));
			if (bool(arg(a, 2))) o.setAttribute("selected", "");
			o.selected = bool(arg(a, 3));
			return wrap(o);
		});
		Builtins.globals.set("Option", make);
		option.setOwn("constructor", Builtins.globals.get("HTMLOptionElement"), Attr.HIDDEN);

		var button = proto("HTMLButtonElement");
		attr(button, "type", t -> DomForms.type(element(t)), (t, v) -> element(t).setAttribute("type", str(v)));
		for (n in ["name", "value"]) string(button, n, n);
		for (n in ["disabled", "autofocus", "formNoValidate"]) boolean(button, n, n.toLowerCase());

		var form = proto("HTMLFormElement");
		inline function frm(t:Dynamic):Element {
			var e = element(t);
			if (e.localName != "form") error("TypeError", "Illegal invocation");
			return e;
		}
		for (n in ["name", "target", "rel", "acceptCharset"]) string(form, n, n == "acceptCharset" ? "accept-charset" : n);
		boolean(form, "noValidate", "novalidate");
		attr(form, "action", t -> frm(t).getAttribute("action") ?? "about:blank", (t, v) -> frm(t).setAttribute("action", str(v)));
		enumerated(form, "method", "method", ["get", "post", "dialog"], "get");
		enumerated(form, "enctype", "enctype", ["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"], "application/x-www-form-urlencoded");
		enumerated(form, "encoding", "enctype", ["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"], "application/x-www-form-urlencoded");
		enumerated(form, "autocomplete", "autocomplete", ["on", "off"], "on");
		attr(form, "elements", t -> controls(frm(t)));
		attr(form, "length", t -> int(self(controls(frm(t)), Controls).list.length));
		op(form, "submit", 0, (t, _) -> undef());
		op(form, "requestSubmit", 0, (t, a) -> {
			var f = frm(t), s = arg(a, 0);
			var by:Null<Element> = absent(s) || s == null ? null : of(s, Element, "HTMLElement");
			if (by != null && !DomForms.isSubmitButton(by)) error("TypeError", "Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not a submit button.");
			if (by != null && DomForms.owner(by) != f) throw new DOMException("Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not owned by this form element.", "NotFoundError");
			DomForms.submit(f, by);
			return undef();
		});
		op(form, "reset", 0, (t, _) -> {
			DomForms.reset(frm(t));
			return undef();
		});
		op(form, "checkValidity", 0, (t, _) -> true);
		op(form, "reportValidity", 0, (t, _) -> true);

		var cc = iface("HTMLFormControlsCollection", "HTMLCollection");
		attr(cc, "length", t -> int(self(t, Controls).list.length));
		op(cc, "item", 1, (t, a) -> wrap(self(t, Controls).list.item(ulong(a[0]))));
		op(cc, "namedItem", 1, (t, a) -> wrap(self(t, Controls).list.namedItem(str(a[0]))));

		var label = proto("HTMLLabelElement");
		attr(label, "htmlFor", t -> element(t).getAttribute("for") ?? "", (t, v) -> element(t).setAttribute("for", str(v)));
		attr(label, "control", t -> wrap(HtmlActivation.labelled(element(t))));
		attr(label, "form", t -> {
			var c = HtmlActivation.labelled(element(t));
			return wrap(c == null ? null : DomForms.owner(c));
		});

		var fieldset = proto("HTMLFieldSetElement");
		attr(fieldset, "type", t -> "fieldset");
		attr(fieldset, "elements", t -> wrap(@:privateAccess new HTMLCollection(element(t), false, e -> DomForms.listed(e))));
		string(fieldset, "name", "name");
		boolean(fieldset, "disabled", "disabled");
		var optgroup = proto("HTMLOptGroupElement");
		boolean(optgroup, "disabled", "disabled");
		string(optgroup, "label", "label");
		var output = proto("HTMLOutputElement");
		attr(output, "type", t -> "output");
		string(output, "name", "name");
		attr(proto("HTMLLegendElement"), "form", t -> {
			var p = element(t).parentElement;
			return wrap(p != null && p.localName == "fieldset" ? DomForms.owner(p) : null);
		});
		for (name in ["HTMLInputElement", "HTMLTextAreaElement", "HTMLSelectElement", "HTMLButtonElement", "HTMLFieldSetElement", "HTMLOutputElement"]) {
			var p = proto(name);
			attr(p, "form", t -> wrap(DomForms.owner(element(t))));
			if (name != "HTMLFieldSetElement") attr(p, "labels", t -> labels(element(t)));
			attr(p, "willValidate", t -> false);
		}
		Dom.indexed.push((x:Dynamic) -> {
			var list:Null<HTMLCollection> = Std.isOfType(x, Options) ? (cast x : Options).list : Std.isOfType(x, Controls) ? (cast x : Controls).list : null;
			list == null ? null : {length: list.length, item: i -> wrap(list.item(i))};
		});
	}

	// (a text control's selection: selectionStart, selectionEnd and selectionDirection null, setSelectionRange
	// and setRangeText InvalidStateError, where its type has none)
	static function texts(p:JsObject) {
		attr(p, "selectionStart", t -> {
			var x = textOf(t);
			return x == null ? null : int(range(x)[0]);
		}, (t, v) -> {
			var x = need(t), r = range(x), s = ulong(v);
			setRange(x, s, Std.int(Math.max(s, r[1])), null);
		});
		attr(p, "selectionEnd", t -> {
			var x = textOf(t);
			return x == null ? null : int(range(x)[1]);
		}, (t, v) -> {
			var x = need(t), r = range(x), e = ulong(v);
			setRange(x, Std.int(Math.min(r[0], e)), e, null);
		});
		attr(p, "selectionDirection", t -> {
			var x = textOf(t);
			return x == null ? null : Std.isOfType(x, HTMLInputElement) ? (cast x : HTMLInputElement).selectionDirection : (cast x : HTMLTextAreaElement).selectionDirection;
		}, (t, v) -> {
			var x = need(t), r = range(x);
			setRange(x, r[0], r[1], direction(v));
		});
		op(p, "setSelectionRange", 2, (t, a) -> {
			setRange(need(t), ulong(a[0]), ulong(a[1]), absent(arg(a, 2)) ? null : direction(a[2]));
			return undef();
		});
		op(p, "select", 0, (t, _) -> {
			var x = textOf(t);
			if (x != null) setRange(x, 0, value(x).length, null);
			return undef();
		});
		op(p, "setRangeText", 1, (t, a) -> {
			var x = need(t), r = range(x);
			var replacement = str(a[0]);
			var start = a.length > 1 ? ulong(a[1]) : r[0], end = a.length > 2 ? ulong(a[2]) : r[1];
			if (start > end) throw new DOMException("The provided start value is larger than the end value.", "IndexSizeError");
			var v = value(x);
			start = Std.int(Math.min(start, v.length));
			end = Std.int(Math.min(end, v.length));
			var mode = a.length > 3 ? str(a[3]) : "preserve";
			setValue(x, v.substring(0, start) + replacement + v.substring(end));
			var newEnd = start + replacement.length, delta = replacement.length - (end - start);
			switch mode {
				case "select": setRange(x, start, newEnd, null);
				case "start": setRange(x, start, start, null);
				case "end": setRange(x, newEnd, newEnd, null);
				case _: setRange(x, r[0] > end ? r[0] + delta : r[0] > start ? start : r[0], r[1] > end ? r[1] + delta : r[1] > start ? newEnd : r[1], null);
			}
			return undef();
		});
	}

	// (a text field's element: a textarea, or an input of a type with text; null none)
	static function textOf(t:Dynamic):Null<Element> {
		var e = element(t);
		if (Std.isOfType(e, HTMLInputElement)) return (cast e : HTMLInputElement).texty() ? e : null;
		return Std.isOfType(e, HTMLTextAreaElement) ? e : null;
	}

	static function need(t:Dynamic):Element {
		var x = textOf(t);
		if (x == null) throw new DOMException("The input element's type does not support selection.", "InvalidStateError");
		return x;
	}

	static function range(x:Element):Array<Int>
		return Std.isOfType(x, HTMLInputElement) ? [(cast x : HTMLInputElement).selectionStart, (cast x : HTMLInputElement).selectionEnd] : [
			(cast x : HTMLTextAreaElement).selectionStart,
			(cast x : HTMLTextAreaElement).selectionEnd
		];

	static function setRange(x:Element, start:Int, end:Int, direction:Null<String>)
		if (Std.isOfType(x, HTMLInputElement)) (cast x : HTMLInputElement).setSelectionRange(start, end, direction) else (cast x : HTMLTextAreaElement).setSelectionRange(start, end,
			direction);

	static function value(x:Element):String
		return Std.isOfType(x, HTMLInputElement) ? (cast x : HTMLInputElement).value : (cast x : HTMLTextAreaElement).value;

	static function setValue(x:Element, v:String)
		if (Std.isOfType(x, HTMLInputElement)) (cast x : HTMLInputElement).value = v else (cast x : HTMLTextAreaElement).value = v;

	static function direction(v:Dynamic):String {
		var d = str(v);
		return d == "forward" || d == "backward" ? d : "none";
	}

	// (a select's options collection: one object for it)
	static function options(s:HTMLSelectElement):Dynamic {
		var o:JsObject = wrap(s);
		var c = o.getOwn(OPTIONS);
		if (c != null) return c;
		var x = new JsDom(proto("HTMLOptionsCollection"), new Options(s), true);
		o.setOwn(OPTIONS, x, Attr.HIDDEN);
		return x;
	}

	static function controls(form:Element):Dynamic {
		var o:JsObject = wrap(form);
		var c = o.getOwn(CONTROLS);
		if (c != null) return c;
		var x = new JsDom(proto("HTMLFormControlsCollection"), new Controls(DomForms.elements(form)), true);
		o.setOwn(CONTROLS, x, Attr.HIDDEN);
		return x;
	}

	static inline var OPTIONS = "\x00options";
	static inline var CONTROLS = "\x00elements";

	// (add(element, before): an option or optgroup inserted before an element or the option at an index, else appended)
	static function add(s:HTMLSelectElement, el:Dynamic, before:Dynamic) {
		var e = of(el, Element, "HTMLOptionElement");
		if (e.localName != "option" && e.localName != "optgroup") error("TypeError", "Failed to execute 'add': The provided value is not of type 'HTMLOptionElement or HTMLOptGroupElement'.");
		if (e.contains(s)) throw new DOMException("The new child element contains the parent.", "HierarchyRequestError");
		var ref:Null<Node> = null;
		if (before != null && !absent(before)) ref = isObject(before) ? of(before, Element, "HTMLElement") : s.listOptions()[long(before)];
		if (ref != null && !s.contains(ref)) throw new DOMException("The node before which the new node is to be inserted is not a descendant of this node.", "NotFoundError");
		var parent = ref == null ? s : ref.parentNode;
		parent.insertBefore(e, ref);
	}

	// (length set: options appended, empty, or the last ones removed)
	static function setLength(s:HTMLSelectElement, n:Int) {
		var list = s.listOptions();
		if (n > 100000) return;
		if (n > list.length) for (_ in list.length...n) s.append(s.ownerDocument.createElement("option"));
		else for (o in list.slice(n)) Node.removeSelf(o);
	}

	// (the labels whose labeled control el is, in tree order)
	static function labels(el:Element):Dynamic {
		var root = el.getRootNode(), out:Array<Node> = [];
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).localName == "label" && HtmlActivation.labelled(cast n) == el) out.push(n);
			n = Node.following(n, root);
		}
		return Dom.staticList(cast out);
	}

	static function text(v:Dynamic):String
		return v == null ? "" : str(v);

	static function string(p:JsObject, name:String, attribute:String)
		attr(p, name, t -> element(t).getAttribute(attribute) ?? "", (t, v) -> element(t).setAttribute(attribute, str(v)));

	static function boolean(p:JsObject, name:String, attribute:String)
		attr(p, name, t -> element(t).hasAttribute(attribute), (t, v) -> element(t).toggleAttribute(attribute, bool(v)));

	// (a long reflected: its integer when valid, else the default; a negative set where it must not be: IndexSizeError)
	static function integer(p:JsObject, name:String, attribute:String, fallback:Int)
		attr(p, name, t -> {
			var v = @:privateAccess Element.parseInteger(element(t).getAttribute(attribute));
			return int(v == null || v < 0 ? fallback : v);
		}, (t, v) -> {
			var n = long(v);
			if (n < 0) throw new DOMException("The value provided (" + n + ") is negative.", "IndexSizeError");
			element(t).setAttribute(attribute, Std.string(n));
		});

	// (an unsigned long reflected, limited to only positive numbers where positive)
	static function unsigned(p:JsObject, name:String, attribute:String, fallback:Int, positive:Bool)
		attr(p, name, t -> {
			var v = @:privateAccess Element.parseInteger(element(t).getAttribute(attribute));
			return int(v == null || v < (positive ? 1 : 0) ? fallback : v);
		}, (t, v) -> {
			var n = ulong(v);
			if (positive && n == 0) throw new DOMException("The value provided is 0, which is an invalid size.", "IndexSizeError");
			element(t).setAttribute(attribute, Std.string(n > 2147483647 ? fallback : n));
		});

	// (an enumerated attribute: its keyword lowercased when it is one, else the default)
	static function enumerated(p:JsObject, name:String, attribute:String, keywords:Array<String>, fallback:String)
		attr(p, name, t -> {
			var v = (element(t).getAttribute(attribute) ?? "").toLowerCase();
			return keywords.contains(v) ? v : fallback;
		}, (t, v) -> element(t).setAttribute(attribute, str(v)));
}
