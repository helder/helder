package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.DOMException;
import helder.engine.dom.DOMTokenList;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Forms as DomForms;
import helder.engine.dom.HTMLCollection;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLOptionElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.dom.HtmlActivation;
import helder.engine.dom.Names;
import helder.engine.dom.Node;
import helder.engine.dom.SubmitEvent;
import helder.engine.dom.TopLayer;
import helder.engine.dom.ValidityState;
import helder.js.Dates;
import helder.js.Lib.*;
import helder.js.Regex;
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
	public var list(get, never):HTMLCollection;

	final form:Element;
	var root:Node;
	var found:HTMLCollection;

	public function new(form)
		this.form = form;

	// (controls outside it name it by id: its tree's, the one it is in now)
	function get_list():HTMLCollection {
		var r = form.getRootNode();
		if (r == root) return found;
		root = r;
		return found = DomForms.elements(form);
	}
}

// (a form's named radio/control group as RadioNodeList: live over the form's controls)
@:access(helder.engine.dom.HTMLCollection)
class RadioNodes {
	public final list:HTMLCollection;
	public final name:String;

	public function new(list, name) {
		this.list = list;
		this.name = name;
	}

	public function items():Array<Element>
		return [for (e in list.elements()) if (e.id == name || e.getAttribute("name") == name) e];
}

// (a form control's live labels NodeList: recomputed on read so attribute/tree changes reflect immediately)
@:access(helder.engine.dom.Node)
class LabelsNodeList extends helder.engine.dom.NodeList {
	final control:Element;

	public function new(control:Element) {
		super(null);
		this.control = control;
	}

	override function nodes():Array<Node> {
		if (Std.isOfType(control, HTMLInputElement) && (cast control : HTMLInputElement).type == "hidden") return [];
		var root = control.getRootNode(), out:Array<Node> = [];
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).ns == Element.HTML && (cast n : Element).localName == "label"
				&& HtmlActivation.labelled(cast n) == control) out.push(n);
			n = Node.following(n, root);
		}
		return out;
	}
}

// HTML's form controls as a script sees them (4.10): input, select,
// textarea, option, button, form, label, fieldset, optgroup, legend,
// output, datalist, progress, meter, object, ValidityState, RadioNodeList,
// and HTML global attributes on HTMLElement / Document / Element.
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.DOMTokenList)
@:access(helder.engine.dom.HTMLCollection)
@:access(helder.engine.dom.HTMLSelectElement)
@:access(helder.engine.dom.HTMLOptionElement)
@:access(helder.js.Builtins)
@:access(helder.js.Regex)
class Forms {
	static inline function element(t:Dynamic):Element
		return self(t, Element);

	public static function setup() {
		HtmlActivation.use();
		// Install JS-side hooks for ValidityState (RegExp `v` flag + WHATWG URL parser)
		ValidityState.urlValidator = s -> Url.parse(s) != null;
		ValidityState.patternMatcher = matchJsPattern;
		// Queue async coalesced trusted bubbling "select" event on text control selection changes
		Element.queueSelect = el -> {
			var st = Builtins.globals.get("setTimeout");
			if (st == null || absent(st)) {
				el.selectQueued = false;
				return;
			}
			call2(st, undef(), Builtins.native("", 0, (_, _, _) -> {
				el.fireSelect();
				return undef();
			}), int(0));
		};

		// ---- ValidityState interface ----
		var vs = iface("ValidityState", null);
		inline function valState(t:Dynamic):ValidityState
			return self(t, ValidityState);
		attr(vs, "valueMissing", t -> valState(t).valueMissing);
		attr(vs, "typeMismatch", t -> valState(t).typeMismatch);
		attr(vs, "patternMismatch", t -> valState(t).patternMismatch);
		attr(vs, "tooLong", t -> valState(t).tooLong);
		attr(vs, "tooShort", t -> valState(t).tooShort);
		attr(vs, "rangeUnderflow", t -> valState(t).rangeUnderflow);
		attr(vs, "rangeOverflow", t -> valState(t).rangeOverflow);
		attr(vs, "stepMismatch", t -> valState(t).stepMismatch);
		attr(vs, "badInput", t -> valState(t).badInput);
		attr(vs, "customError", t -> valState(t).customError);
		attr(vs, "valid", t -> valState(t).valid);
		Dom.register(x -> {
			if (Std.isOfType(x, ValidityState)) {
				var v:ValidityState = cast x;
				return v.script ?? (v.script = new JsDom(proto("ValidityState"), v));
			}
			return null;
		});

		// ---- RadioNodeList interface ----
		var rnl = iface("RadioNodeList", "NodeList");
		inline function rn(t:Dynamic):RadioNodes
			return self(t, RadioNodes);
		attr(rnl, "length", t -> int(rn(t).items().length));
		op(rnl, "item", 1, (t, a) -> {
			var items = rn(t).items(), idx = u32(a[0]);
			return idx >= 0 && idx < items.length ? wrap(items[idx]) : null;
		});
		attr(rnl, "value", t -> {
			for (e in rn(t).items()) {
				if (Std.isOfType(e, HTMLInputElement)) {
					var r:HTMLInputElement = cast e;
					if (r.type == "radio" && r.checked) return r.getAttribute("value") ?? "on";
				}
			}
			return "";
		}, (t, v) -> {
			var want = str(v);
			for (e in rn(t).items()) {
				if (Std.isOfType(e, HTMLInputElement)) {
					var r:HTMLInputElement = cast e;
					if (r.type == "radio" && (r.getAttribute("value") ?? "on") == want) {
						r.checked = true;
						break;
					}
				}
			}
		});
		op(rnl, "forEach", 1, (t, a) -> {
			var fn = a[0], thisArg = arg(a, 1);
			if (!isCallable(fn)) error("TypeError", "Callback is not a function");
			var items = rn(t).items();
			for (i in 0...items.length) call(fn, thisArg, [wrap(items[i]), int(i), t]);
			return undef();
		});
		op(rnl, "values", 0, (t, _) -> iterOf(rn(t).items(), (e, _) -> wrap(e)));
		op(rnl, "keys", 0, (t, _) -> iterOf(rn(t).items(), (_, i) -> int(i)));
		op(rnl, "entries", 0, (t, _) -> iterOf(rn(t).items(), (e, i) -> array([int(i), wrap(e)])));
		rnl.setOwn(Symbols.iterator, rnl.getOwn("values"), Attr.HIDDEN);

		// ---- HTMLInputElement ----
		var input = proto("HTMLInputElement");
		inline function inp(t:Dynamic):HTMLInputElement
			return self(t, HTMLInputElement);
		fastAttr(input, "value", t -> inp(t).value, (t, v) -> inp(t).value = text(v));
		fastAttr(input, "defaultValue", t -> inp(t).defaultValue, (t, v) -> inp(t).defaultValue = str(v));
		fastAttr(input, "checked", t -> inp(t).checked, (t, v) -> inp(t).checked = bool(v));
		fastAttr(input, "defaultChecked", t -> inp(t).defaultChecked, (t, v) -> inp(t).defaultChecked = bool(v));
		fastAttr(input, "indeterminate", t -> inp(t).indeterminate, (t, v) -> inp(t).indeterminate = bool(v));
		fastAttr(input, "defaultIndeterminate", t -> inp(t).defaultIndeterminate, (t, v) -> inp(t).defaultIndeterminate = bool(v));
		fastAttr(input, "type", t -> inp(t).type, (t, v) -> inp(t).type = str(v));
		for (n in "name placeholder min max step pattern alt accept dirName formTarget align useMap".split(" "))
			string(input, n, n == "dirName" ? "dirname" : n.toLowerCase());
		autocompleteAttr(input);
		for (n in "disabled readOnly required multiple autofocus formNoValidate alpha".split(" ")) boolean(input, n, n.toLowerCase());
		enumerated(input, "colorSpace", "colorspace", ["limited-srgb", "display-p3"], "limited-srgb");
		op(input, "showPicker", 0, (t, _) -> {
			var el = inp(t);
			if (el.disabledControl()) throw new DOMException("Failed to execute 'showPicker' on 'HTMLInputElement': HTMLInputElement::showPicker() cannot be used on disabled input.", "InvalidStateError");
			var ty = el.type;
			var supportsReadOnly = switch ty {
				case "button" | "checkbox" | "color" | "file" | "hidden" | "image" | "radio" | "range" | "reset" | "submit": false;
				case _: true;
			};
			if (supportsReadOnly && el.readOnly) throw new DOMException("Failed to execute 'showPicker' on 'HTMLInputElement': HTMLInputElement::showPicker() cannot be used on readonly input.", "InvalidStateError");
			if (!Navigators.isUserActivationActive()) throw new DOMException("Failed to execute 'showPicker' on 'HTMLInputElement': HTMLInputElement::showPicker() requires a user gesture.", "NotAllowedError");
			Navigators.consumeUserActivation();
			return undef();
		});
		unsigned(input, "size", "size", 20, true);
		unsigned(input, "width", "width", 0, false);
		unsigned(input, "height", "height", 0, false);
		integer(input, "maxLength", "maxlength", -1);
		integer(input, "minLength", "minlength", -1);
		formActionAttr(input);
		formEnctypeAttr(input);
		formMethodAttr(input);
		attr(input, "valueAsNumber", t -> inp(t).valueAsNumber, (t, v) -> inp(t).valueAsNumber = num(v));
		attr(input, "valueAsDate", t -> {
			var ms = inp(t).getValueAsDateMs();
			if (ms == null) return null;
			Builtins.installDate();
			var d = new Dates.JsDate(Dates.DateProto);
			d.time = ms;
			return d;
		}, (t, v) -> {
			var i = inp(t);
			if (v == null || absent(v)) {
				i.setValueAsDateMs(null);
			} else if (Std.isOfType(v, Dates.JsDate)) {
				i.setValueAsDateMs((cast v : Dates.JsDate).time);
			} else {
				error("TypeError", "Failed to set the 'valueAsDate' property on 'HTMLInputElement': The provided value is not a Date.");
			}
		});
		op(input, "stepUp", 0, (t, a) -> {
			inp(t).stepUp(absent(arg(a, 0)) ? 1 : long(a[0]));
			return undef();
		});
		op(input, "stepDown", 0, (t, a) -> {
			inp(t).stepDown(absent(arg(a, 0)) ? 1 : long(a[0]));
			return undef();
		});
		if (input.getOwn("files") == null) {
			var filesStub:Dynamic = null;
			attr(input, "files", t -> {
				Builtins.installFile();
				Files.attachDomControls();
				var cur = input.getOwn("files");
				if (cur != filesStub && Std.isOfType(cur, Accessor)) {
					var g = (cast cur : Accessor).getter;
					if (g != null) return call(g, t, []);
				}
				return null;
			}, (t, v) -> {
				Builtins.installFile();
				Files.attachDomControls();
				var cur = input.getOwn("files");
				if (cur != filesStub && Std.isOfType(cur, Accessor)) {
					var s = (cast cur : Accessor).setter;
					if (s != null) call(s, t, [v]);
				}
			});
			filesStub = input.getOwn("files");
		}
		attr(input, "list", t -> {
			var el = element(t);
			var e = ElementReflection.byId(el, el.getAttribute("list") ?? "");
			return e != null && e.ns == Element.HTML && e.localName == "datalist" ? wrap(e) : null;
		});
		texts(input);

		// ---- HTMLTextAreaElement ----
		var area = proto("HTMLTextAreaElement");
		inline function ta(t:Dynamic):HTMLTextAreaElement
			return self(t, HTMLTextAreaElement);
		fastAttr(area, "value", t -> ta(t).value, (t, v) -> ta(t).value = text(v));
		fastAttr(area, "defaultValue", t -> ta(t).defaultValue, (t, v) -> ta(t).defaultValue = text(v));
		readAttr(area, "textLength", t -> int(ValidityState.utf16Length(ta(t).value)));
		readAttr(area, "type", t -> "textarea");
		for (n in "name placeholder wrap dirName".split(" ")) string(area, n, n == "dirName" ? "dirname" : n);
		autocompleteAttr(area);
		for (n in "disabled readOnly required autofocus".split(" ")) boolean(area, n, n.toLowerCase());
		unsigned(area, "rows", "rows", 2, true);
		unsigned(area, "cols", "cols", 20, true);
		integer(area, "maxLength", "maxlength", -1);
		integer(area, "minLength", "minlength", -1);
		texts(area);

		// ---- HTMLSelectElement ----
		var select = proto("HTMLSelectElement");
		inline function sel(t:Dynamic):HTMLSelectElement
			return self(t, HTMLSelectElement);
		fastAttr(select, "value", t -> sel(t).value, (t, v) -> sel(t).value = text(v));
		fastAttr(select, "selectedIndex", t -> int(sel(t).selectedIndex), (t, v) -> sel(t).selectedIndex = long(v));
		readAttr(select, "type", t -> sel(t).multiple() ? "select-multiple" : "select-one");
		readAttr(select, "options", t -> options(sel(t)));
		fastAttr(select, "length", t -> int(sel(t).listOptions().length), (t, v) -> setLength(sel(t), u32(v)));
		op(select, "showPicker", 0, (t, _) -> {
			var el = sel(t);
			if (el.disabledControl()) throw new DOMException("Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() cannot be used on disabled select.", "InvalidStateError");
			if (!Navigators.isUserActivationActive()) throw new DOMException("Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() requires a user gesture.", "NotAllowedError");
			Navigators.consumeUserActivation();
			return undef();
		});
		attr(select, "selectedOptions", t -> {
			var s = sel(t);
			var o:JsObject = wrap(s);
			var c = o.getOwn("\x00selectedOptions");
			if (c != null) return c;
			var x = wrap(@:privateAccess new HTMLCollection(s, false, e -> Std.isOfType(e, HTMLOptionElement) && (cast e : HTMLOptionElement).selected
				&& s.listOptions().indexOf(cast e) >= 0));
			o.setOwn("\x00selectedOptions", x, Attr.HIDDEN);
			return x;
		});
		op(select, "item", 1, (t, a) -> wrap(sel(t).listOptions()[u32(a[0])]));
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
		string(select, "name", "name");
		autocompleteAttr(select);
		for (n in "disabled required multiple autofocus".split(" ")) boolean(select, n, n);
		unsigned(select, "size", "size", 0, false);

		// ---- HTMLOptionsCollection ----
		var oc = iface("HTMLOptionsCollection", "HTMLCollection");
		inline function opts(t:Dynamic):Options
			return self(t, Options);
		attr(oc, "length", t -> int(opts(t).list.length), (t, v) -> setLength(opts(t).select, u32(v)));
		attr(oc, "selectedIndex", t -> int(opts(t).select.selectedIndex), (t, v) -> opts(t).select.selectedIndex = long(v));
		op(oc, "item", 1, (t, a) -> wrap(opts(t).list.item(u32(a[0]))));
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

		// ---- HTMLOptionElement & Option ----
		var option = proto("HTMLOptionElement");
		inline function opt(t:Dynamic):HTMLOptionElement
			return self(t, HTMLOptionElement);
		fastAttr(option, "value", t -> opt(t).value, (t, v) -> opt(t).setAttribute("value", str(v)));
		fastAttr(option, "text", t -> opt(t).text, (t, v) -> opt(t).textContent = text(v));
		fastAttr(option, "label", t -> opt(t).label, (t, v) -> opt(t).setAttribute("label", str(v)));
		fastAttr(option, "selected", t -> opt(t).selected, (t, v) -> opt(t).selected = bool(v));
		fastAttr(option, "defaultSelected", t -> opt(t).defaultSelected, (t, v) -> opt(t).defaultSelected = bool(v));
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
			var o:HTMLOptionElement = cast Dom.here().createElement("option");
			if (!absent(arg(a, 0)) && str(a[0]) != "") o.append(Dom.here().createTextNode(str(a[0])));
			if (!absent(arg(a, 1))) o.setAttribute("value", str(a[1]));
			if (bool(arg(a, 2))) o.setAttribute("selected", "");
			o.selectedness = bool(arg(a, 3));
			return wrap(o);
		});
		Builtins.globals.set("Option", make);
		option.setOwn("constructor", Builtins.globals.get("HTMLOptionElement"), Attr.HIDDEN);

		// ---- PopoverInvokerElement (a button's and an input's) ----
		for (name in ["HTMLButtonElement", "HTMLInputElement"]) {
			ElementReflection.single(proto(name), "popoverTargetElement", "popovertarget");
			enumerated(proto(name), "popoverTargetAction", "popovertargetaction", ["toggle", "show", "hide"], "toggle");
		}

		// ---- HTMLButtonElement ----
		var button = proto("HTMLButtonElement");
		attr(button, "type", t -> {
			var el = element(t);
			var raw = Names.lower(el.getAttribute("type") ?? "");
			if (raw == "submit" || raw == "reset" || raw == "button") return raw;
			if (el.hasAttribute("command") || el.hasAttribute("commandfor")) return "button";
			if (el.parentElement != null && el.parentElement.ns == Element.HTML && el.parentElement.localName == "select") return "button";
			return "submit";
		}, (t, v) -> element(t).setAttribute("type", str(v)));
		for (n in "name value formTarget commandfor".split(" ")) string(button, n, n.toLowerCase());
		attr(button, "command", t -> helder.engine.dom.HtmlActivation.commandOf(element(t)), (t, v) -> element(t).setAttribute("command", str(v)));
		ElementReflection.single(button, "commandForElement", "commandfor");
		for (n in ["disabled", "autofocus", "formNoValidate"]) boolean(button, n, n.toLowerCase());
		formActionAttr(button);
		formEnctypeAttr(button);
		formMethodAttr(button);

		// ---- HTMLFormElement ----
		var form = proto("HTMLFormElement");
		inline function frm(t:Dynamic):Element {
			var e = element(t);
			if (e.localName != "form") error("TypeError", "Illegal invocation");
			return e;
		}
		for (n in "name target rel acceptCharset".split(" ")) string(form, n, n == "acceptCharset" ? "accept-charset" : n);
		boolean(form, "noValidate", "novalidate");
		attr(form, "action", t -> resolveUrlAttr(frm(t), "action"), (t, v) -> frm(t).setAttribute("action", str(v)));
		enumerated(form, "method", "method", ["get", "post", "dialog"], "get");
		enumerated(form, "enctype", "enctype", ["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"], "application/x-www-form-urlencoded");
		enumerated(form, "encoding", "enctype", ["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"], "application/x-www-form-urlencoded");
		enumerated(form, "autocomplete", "autocomplete", ["on", "off"], "on");
		attr(form, "relList", t -> tokenList(frm(t), "\x00relList", "rel"), (t, v) -> {
			var tl:DOMTokenList = self(tokenList(frm(t), "\x00relList", "rel"), DOMTokenList);
			tl.value = str(v);
		});
		attr(form, "elements", t -> controls(frm(t)));
		attr(form, "length", t -> int(self(controls(frm(t)), Controls).list.length));
		op(form, "submit", 0, (t, _) -> {
			DomForms.navigate(frm(t), null);
			return undef();
		});
		op(form, "requestSubmit", 0, (t, a) -> {
			var f = frm(t), s = arg(a, 0);
			var by:Null<Element> = absent(s) || s == null ? null : of(s, Element, "HTMLElement");
			if (by != null && !DomForms.isSubmitButton(by)) error("TypeError", "Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not a submit button.");
			if (by != null && DomForms.owner(by) != f) throw new DOMException("Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not owned by this form element.", "NotFoundError");
			DomForms.submit(f, by, true);
			return undef();
		});
		op(form, "reset", 0, (t, _) -> {
			DomForms.reset(frm(t));
			return undef();
		});
		op(form, "checkValidity", 0, (t, _) -> DomForms.checkValidity(frm(t)));
		op(form, "reportValidity", 0, (t, _) -> DomForms.reportValidity(frm(t)));

		// ---- HTMLFormControlsCollection ----
		var cc = iface("HTMLFormControlsCollection", "HTMLCollection");
		attr(cc, "length", t -> int(self(t, Controls).list.length));
		op(cc, "item", 1, (t, a) -> wrap(self(t, Controls).list.item(u32(a[0]))));
		op(cc, "namedItem", 1, (t, a) -> namedControl(self(t, Controls).list, str(a[0])));
		for (p in [form, select]) p.setOwn(Symbols.iterator, getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);

		// ---- HTMLLabelElement ----
		var label = proto("HTMLLabelElement");
		attr(label, "htmlFor", t -> element(t).getAttribute("for") ?? "", (t, v) -> element(t).setAttribute("for", str(v)));
		attr(label, "control", t -> wrap(HtmlActivation.labelled(element(t))));
		attr(label, "form", t -> {
			var c = HtmlActivation.labelled(element(t));
			return wrap(c == null ? null : DomForms.owner(c));
		});

		// ---- HTMLFieldSetElement ----
		var fieldset = proto("HTMLFieldSetElement");
		attr(fieldset, "type", t -> "fieldset");
		attr(fieldset, "elements", t -> wrap(@:privateAccess new HTMLCollection(element(t), false, e -> DomForms.listed(e))));
		string(fieldset, "name", "name");
		boolean(fieldset, "disabled", "disabled");

		// ---- HTMLOptGroupElement ----
		var optgroup = proto("HTMLOptGroupElement");
		boolean(optgroup, "disabled", "disabled");
		string(optgroup, "label", "label");

		// ---- HTMLLegendElement ----
		attr(proto("HTMLLegendElement"), "form", t -> {
			var p = element(t).parentElement;
			return wrap(p != null && p.localName == "fieldset" ? DomForms.owner(p) : null);
		});

		// ---- HTMLOutputElement ----
		var output = proto("HTMLOutputElement");
		attr(output, "type", t -> "output");
		string(output, "name", "name");
		attr(output, "defaultValue", t -> {
			var e = element(t);
			return e.outputDefault != null ? e.outputDefault : (e.textContent ?? "");
		}, (t, v) -> {
			var e = element(t), s = str(v);
			if (e.outputDefault == null) e.textContent = s else e.outputDefault = s;
		});
		attr(output, "value", t -> element(t).textContent ?? "", (t, v) -> {
			var e = element(t), s = str(v);
			if (e.outputDefault == null) e.outputDefault = e.textContent ?? "";
			e.textContent = s;
		});
		attr(output, "htmlFor", t -> tokenList(element(t), "\x00htmlFor", "for"), (t, v) -> {
			var tl:DOMTokenList = self(tokenList(element(t), "\x00htmlFor", "for"), DOMTokenList);
			tl.value = str(v);
		});

		// ---- HTMLDataListElement ----
		var datalist = proto("HTMLDataListElement");
		attr(datalist, "options", t -> {
			var el = element(t);
			var o:JsObject = wrap(el);
			var c = o.getOwn("\x00dlOptions");
			if (c != null) return c;
			var x = wrap(@:privateAccess new HTMLCollection(el, false, e -> e.ns == Element.HTML && e.localName == "option"));
			o.setOwn("\x00dlOptions", x, Attr.HIDDEN);
			return x;
		});

		// ---- HTMLProgressElement ----
		var progress = proto("HTMLProgressElement");
		inline function progressMax(el:Element):Float {
			var m = ValidityState.parseFloatingPoint(el.getAttribute("max"));
			return m != null && m > 0 ? m : 1.0;
		}
		attr(progress, "max", t -> progressMax(element(t)), (t, v) -> {
			var f = finiteDouble(v, "max", "HTMLProgressElement");
			if (f > 0) element(t).setAttribute("max", Seed.text(f));
		});
		attr(progress, "value", t -> {
			var el = element(t);
			var v = ValidityState.parseFloatingPoint(el.getAttribute("value"));
			if (v == null || v < 0) return 0.0;
			var m = progressMax(el);
			return v > m ? m : v;
		}, (t, v) -> {
			var f = finiteDouble(v, "value", "HTMLProgressElement");
			element(t).setAttribute("value", Seed.text(f < 0 ? 0.0 : f));
		});
		attr(progress, "position", t -> {
			var el = element(t);
			var v = ValidityState.parseFloatingPoint(el.getAttribute("value"));
			if (v == null || v < 0) return -1.0;
			var m = progressMax(el);
			var clamped = v > m ? m : v;
			return clamped / m;
		});
		attr(progress, "labels", t -> labels(element(t)));

		// ---- HTMLMeterElement ----
		var meter = proto("HTMLMeterElement");
		inline function meterMin(el:Element):Float
			return ValidityState.parseFloatingPoint(el.getAttribute("min")) ?? 0.0;
		inline function meterMax(el:Element):Float {
			var mn = meterMin(el);
			var mx = ValidityState.parseFloatingPoint(el.getAttribute("max")) ?? 1.0;
			return mx < mn ? mn : mx;
		}
		inline function meterClamp(v:Float, mn:Float, mx:Float):Float
			return v < mn ? mn : v > mx ? mx : v;
		inline function meterLow(el:Element):Float {
			var mn = meterMin(el), mx = meterMax(el);
			var l = ValidityState.parseFloatingPoint(el.getAttribute("low"));
			return l == null ? mn : meterClamp(l, mn, mx);
		}
		attr(meter, "min", t -> meterMin(element(t)), (t, v) -> {
			var f = finiteDouble(v, "min", "HTMLMeterElement");
			element(t).setAttribute("min", Seed.text(f));
		});
		attr(meter, "max", t -> meterMax(element(t)), (t, v) -> {
			var f = finiteDouble(v, "max", "HTMLMeterElement");
			element(t).setAttribute("max", Seed.text(f));
		});
		attr(meter, "value", t -> {
			var el = element(t);
			var mn = meterMin(el), mx = meterMax(el);
			return meterClamp(ValidityState.parseFloatingPoint(el.getAttribute("value")) ?? 0.0, mn, mx);
		}, (t, v) -> {
			var f = finiteDouble(v, "value", "HTMLMeterElement");
			element(t).setAttribute("value", Seed.text(f));
		});
		attr(meter, "low", t -> meterLow(element(t)), (t, v) -> {
			var f = finiteDouble(v, "low", "HTMLMeterElement");
			element(t).setAttribute("low", Seed.text(f));
		});
		attr(meter, "high", t -> {
			var el = element(t);
			var mn = meterMin(el), mx = meterMax(el), lo = meterLow(el);
			var h = ValidityState.parseFloatingPoint(el.getAttribute("high"));
			if (h == null) return mx;
			return h < lo ? lo : meterClamp(h, mn, mx);
		}, (t, v) -> {
			var f = finiteDouble(v, "high", "HTMLMeterElement");
			element(t).setAttribute("high", Seed.text(f));
		});
		attr(meter, "optimum", t -> {
			var el = element(t);
			var mn = meterMin(el), mx = meterMax(el);
			var o = ValidityState.parseFloatingPoint(el.getAttribute("optimum"));
			return o == null ? (mn + mx) / 2.0 : meterClamp(o, mn, mx);
		}, (t, v) -> {
			var f = finiteDouble(v, "optimum", "HTMLMeterElement");
			element(t).setAttribute("optimum", Seed.text(f));
		});
		attr(meter, "labels", t -> labels(element(t)));

		// ---- HTMLObjectElement ----
		var obj = proto("HTMLObjectElement");
		for (n in "name type width height useMap".split(" ")) string(obj, n, n.toLowerCase());

		// ---- Shared Form Control & Constraint Validation API ----
		for (name in ("HTMLInputElement HTMLTextAreaElement HTMLSelectElement HTMLButtonElement HTMLFieldSetElement HTMLOutputElement"
			+ " HTMLObjectElement").split(" ")) {
			var p = proto(name);
			attr(p, "form", t -> wrap(DomForms.owner(element(t))));
			if (name != "HTMLFieldSetElement" && name != "HTMLObjectElement") attr(p, "labels", t -> {
				var el = element(t);
				if (Std.isOfType(el, HTMLInputElement) && (cast el : HTMLInputElement).type == "hidden") return null;
				return labels(el);
			});
			attr(p, "willValidate", t -> element(t).willValidate);
			attr(p, "validity", t -> wrap(element(t).validity));
			attr(p, "validationMessage", t -> element(t).validationMessage);
			op(p, "checkValidity", 0, (t, _) -> element(t).checkValidity());
			op(p, "reportValidity", 0, (t, _) -> element(t).reportValidity());
			op(p, "setCustomValidity", 1, (t, a) -> {
				element(t).setCustomValidity(str(a[0]));
				return undef();
			});
		}

		// ---- Document / Element / HTMLElement global attributes & helpers ----
		setupGlobals();

		Dom.indexed.push((x:Dynamic) -> {
			if (Std.isOfType(x, RadioNodes)) {
				var items = (cast x : RadioNodes).items();
				return {length: items.length, item: i -> i >= 0 && i < items.length ? wrap(items[i]) : undef()};
			}
			var list = listOf(x);
			list == null ? null : {length: list.length, item: i -> wrap(list.item(i))};
		});
		Dom.namedBy.push((x, name) -> {
			var list = listOf(x);
			if (list == null || Std.isOfType(x, HTMLSelectElement)) return null;
			if (Std.isOfType(x, Options)) return wrap(list.namedItem(name));
			var control = namedControl(list, name);
			return control != null || !Std.isOfType(x, Element) ? control : wrap(images(cast x).namedItem(name));
		});
		Dom.namesOf.push(x -> {
			var list = listOf(x);
			return list == null || Std.isOfType(x, HTMLSelectElement) ? null : Dom.collectionNames(list);
		});
		Indexed.put = (o, i, v) -> {
			var x = (cast o : JsDom).target;
			var s:Null<HTMLSelectElement> = Std.isOfType(x, Options) ? (cast x : Options).select : Std.isOfType(x, HTMLSelectElement) ? x : null;
			if (s != null) setOption(s, i, v);
			return s != null;
		}
	}

	// (what an object's indexed properties list: its own collection, a form's elements, a select's options)
	static function listOf(x:Dynamic):Null<HTMLCollection> {
		if (Std.isOfType(x, Options)) return (cast x : Options).list;
		if (Std.isOfType(x, Controls)) return (cast x : Controls).list;
		if (Std.isOfType(x, HTMLSelectElement)) return (cast (options(x) : JsDom).target : Options).list;
		return Std.isOfType(x, Element) ? (cast (controls(x) : JsDom).target : Controls).list : null;
	}

	// (a control by id or name; several, a live RadioNodeList)
	static function namedControl(list:HTMLCollection, name:String):Dynamic {
		if (name == "") return null;
		var matches = [for (e in list.elements()) if (e.id == name || e.getAttribute("name") == name) e];
		if (matches.length < 2) return wrap(matches[0]);
		return new JsDom(proto("RadioNodeList"), new RadioNodes(list, name), true);
	}

	static function images(form:Element):HTMLCollection
		return new HTMLCollection(form, false, e -> e.ns == Element.HTML && e.localName == "img");

	// (options[i] = option: the one there replaced, past the end appended after empty ones; null removes it)
	static function setOption(s:HTMLSelectElement, i:Int, v:Dynamic) {
		var list = s.listOptions();
		if (v == null || absent(v)) {
			if (i < list.length) Node.removeSelf(list[i]);
			return;
		}
		var o = of(v, HTMLOptionElement, "HTMLOptionElement");
		if (i < list.length) list[i].parentNode.replaceChild(o, list[i]) else {
			setLength(s, i);
			s.append(o);
		}
	}

	static function setupGlobals() {
		var h = proto("HTMLElement");
		attr(h, "popover", t -> TopLayer.popoverState(element(t)), (t, v) -> {
			if (v == null || absent(v)) element(t).removeAttribute("popover") else element(t).setAttribute("popover", str(v));
		});
		op(h, "showPopover", 0, (t, a) -> {
			TopLayer.showPopover(element(t), sourceOf(dict(arg(a, 0))));
			return undef();
		});
		op(h, "togglePopover", 0, (t, a) -> {
			var o = arg(a, 0), force:Dynamic = isObject(o) ? member(o, "force") : o;
			return TopLayer.togglePopover(element(t), absent(force) ? null : bool(force), isObject(o) ? sourceOf(o) : null);
		});
		var docProto = proto("Document");
		if (docProto != null) {
			attr(docProto, "forms", t -> {
				var d = self(t, Document);
				var o:JsObject = wrap(d);
				var c = o.getOwn("\x00docForms");
				if (c != null) return c;
				var x = wrap(@:privateAccess new HTMLCollection(d, false, e -> e.ns == Element.HTML && e.localName == "form"));
				o.setOwn("\x00docForms", x, Attr.HIDDEN);
				return x;
			});
			attr(docProto, "dir", t -> {
				var root = self(t, Document).documentElement;
				if (root == null) return "";
				var v = Names.lower(root.getAttribute("dir") ?? "");
				return v == "ltr" || v == "rtl" || v == "auto" ? v : "";
			}, (t, v) -> {
				var root = self(t, Document).documentElement;
				if (root != null) root.setAttribute("dir", str(v));
			});
			if (docProto.getOwn("moveBefore") == null)
				op(docProto, "moveBefore", 2, (t, a) -> {
					self(t, Document).moveBefore(of(a[0], Node, "Node"), of(a[1], Node, "Node", true));
					return undef();
				});
		}
		var fragProto = proto("DocumentFragment");
		if (fragProto != null && fragProto.getOwn("moveBefore") == null) {
			op(fragProto, "moveBefore", 2, (t, a) -> {
				self(t, helder.engine.dom.DocumentFragment).moveBefore(of(a[0], Node, "Node"), of(a[1], Node, "Node", true));
				return undef();
			});
		}
		var elProto = proto("Element");
		if (elProto != null) {
			if (elProto.getOwn("insertAdjacentHTML") == null)
				op(elProto, "insertAdjacentHTML", 2, (t, a) -> {
					Nodes.suppressScripts++;
					try element(t).insertAdjacentHTML(str(a[0]), str(a[1])) catch (err:Dynamic) {
						Nodes.suppressScripts--;
						throw err;
					}
					Nodes.suppressScripts--;
					return undef();
				});
			if (elProto.getOwn("moveBefore") == null)
				op(elProto, "moveBefore", 2, (t, a) -> {
					element(t).moveBefore(of(a[0], Node, "Node"), of(a[1], Node, "Node", true));
					return undef();
				});
		}
		var h = proto("HTMLElement");
		if (h != null) {
			// HTML 3.2.6.5: dir enumerated attribute ("ltr", "rtl", "auto", default "")
			enumerated(h, "dir", "dir", ["ltr", "rtl", "auto"], "");
			// HTML 3.2.6.4: translate inherits through parentElement (not shadow-including parent)
			attr(h, "translate", t -> {
				var e:Null<Element> = element(t);
				while (e != null) {
					var v = e.getAttribute("translate");
					if (v != null) {
						var lo = Names.lower(v);
						if (lo == "" || lo == "yes") return true;
						if (lo == "no") return false;
					}
					e = e.parentElement;
				}
				return true;
			}, (t, v) -> element(t).setAttribute("translate", bool(v) ? "yes" : "no"));
			// HTML 6.1: hidden supports boolean and "until-found"
			attr(h, "hidden", t -> {
				var el = element(t);
				if (!el.hasAttribute("hidden")) return (false : Dynamic);
				var v = Names.lower(el.getAttribute("hidden") ?? "");
				return v == "until-found" ? ("until-found" : Dynamic) : (true : Dynamic);
			}, (t, v) -> {
				var el = element(t);
				if (v == null || absent(v)) {
					el.removeAttribute("hidden");
				} else if (Std.isOfType(v, Bool)) {
					if (cast(v, Bool)) el.setAttribute("hidden", "") else el.removeAttribute("hidden");
				} else if (Std.isOfType(v, Float) || Std.isOfType(v, Int)) {
					var f:Float = cast v;
					if (f == 0 || Math.isNaN(f)) el.removeAttribute("hidden") else el.setAttribute("hidden", "");
				} else {
					var s = str(v);
					if (s == "") el.removeAttribute("hidden")
					else if (Names.lower(s) == "until-found") el.setAttribute("hidden", "until-found")
					else el.setAttribute("hidden", "");
				}
			});
			// (contentEditable is defined on HTMLElement.prototype by Editing.setup())
			attr(h, "draggable", t -> {
				var el = element(t);
				var v = Names.lower(el.getAttribute("draggable") ?? "");
				if (v == "true") return true;
				if (v == "false") return false;
				return el.ns == Element.HTML && (el.localName == "img" || (el.localName == "a" && el.hasAttribute("href")));
			}, (t, v) -> element(t).setAttribute("draggable", bool(v) ? "true" : "false"));
			attr(h, "spellcheck", t -> {
				var e:Null<Element> = element(t);
				while (e != null) {
					var v = e.getAttribute("spellcheck");
					if (v != null) {
						var lo = Names.lower(v);
						if (lo == "" || lo == "true") return true;
						if (lo == "false") return false;
					}
					e = e.parentElement;
				}
				return true;
			}, (t, v) -> element(t).setAttribute("spellcheck", bool(v) ? "true" : "false"));
			attr(h, "autocapitalize", t -> {
				var v = Names.lower(element(t).getAttribute("autocapitalize") ?? "");
				return switch v {
					case "none" | "off": "none";
					case "sentences" | "on": "sentences";
					case "words": "words";
					case "characters": "characters";
					case _: "";
				}
			}, (t, v) -> element(t).setAttribute("autocapitalize", str(v)));
			enumerated(h, "enterKeyHint", "enterkeyhint", ["enter", "done", "go", "next", "previous", "search", "send"], "");
			enumerated(h, "inputMode", "inputmode", ["none", "text", "tel", "url", "email", "numeric", "decimal", "search"], "");
			string(h, "accessKey", "accesskey");
			// (its [[CryptographicNonce]]: the attribute's until CSP hides it)
			attr(h, "nonce", t -> element(t).nonce, (t, v) -> element(t).nonce = str(v));
			boolean(h, "autofocus", "autofocus");
			Events.handler(h, "oninvalid", "invalid");
		}
	}

	// ---- JS RegExp `v` flag pattern matcher for HTML pattern attribute ----

	static function matchJsPattern(pattern:String, value:String):Null<Bool> {
		Builtins.installRegExp();
		if (!isValidVFlagPattern(pattern)) return null;
		if (Regex.check(pattern, "v") != null) return null;
		return try {
			var rx = Regex.compile("^(?:" + pattern + ")$", "v");
			Regex.execCaps(rx, value) != null;
		} catch (_:Dynamic) null;
	}

	// Enforce ECMAScript `v` (unicodeSets) character class strictness (unescaped reserved punctuators / double punctuators)
	static function isValidVFlagPattern(p:String):Bool {
		var i = 0, n = p.length, depth = 0;
		while (i < n) {
			var c = p.charCodeAt(i);
			if (c == "\\".code) {
				i += 2;
				continue;
			}
			if (depth == 0) {
				if (c == "[".code) {
					depth = 1;
					if (i + 1 < n && p.charCodeAt(i + 1) == "^".code) i++;
				}
				i++;
				continue;
			}
			// Inside [...] character class under v-flag:
			if (c == "[".code) {
				depth++;
				if (i + 1 < n && p.charCodeAt(i + 1) == "^".code) i++;
				i++;
				continue;
			}
			if (c == "]".code) {
				depth--;
				i++;
				continue;
			}
			// Reserved ClassSetSyntaxCharacter unescaped inside [...] in v-mode: ( ) { } / - |
			if (c == "(".code || c == ")".code || c == "{".code || c == "}".code || c == "/".code || c == "|".code) return false;
			if (c == "-".code) {
				// `--` is set subtraction operator (valid between operands, invalid at start/end); single `-` is range
				if (i + 1 < n && p.charCodeAt(i + 1) == "-".code) {
					i += 2;
					continue;
				}
				// Unescaped leading or trailing `-` in v-mode character class is a SyntaxError
				if (i == 0 || p.charCodeAt(i - 1) == "[".code || (i >= 2 && p.charCodeAt(i - 1) == "^".code && p.charCodeAt(i - 2) == "[".code)
					|| i + 1 >= n || p.charCodeAt(i + 1) == "]".code) return false;
				i++;
				continue;
			}
			// ClassSetReservedDoublePunctuator: && is intersection, all others are SyntaxError
			if (i + 1 < n && p.charCodeAt(i + 1) == c) {
				if (c == "&".code) {
					i += 2;
					continue;
				}
				if ("!#$%*+,.:;<=>?@^`~".indexOf(p.charAt(i)) >= 0) return false;
			}
			i++;
		}
		return depth == 0;
	}

	static function sourceOf(d:Dynamic):Null<Element>
		return of(member(d, "source"), Element, "HTMLElement", true);

	static function finiteDouble(v:Dynamic, prop:String, ifaceName:String):Float {
		var f = num(v);
		if (!Math.isFinite(f))
			error("TypeError", "Failed to set the '" + prop + "' property on '" + ifaceName + "': The provided double value is non-finite.");
		return f;
	}

	static function resolveUrlAttr(el:Element, attrName:String):String {
		var raw = el.getAttribute(attrName);
		var d = el.ownerDocument;
		var baseStr = d != null ? Locations.base(d) : "about:blank";
		if (raw == null || raw == "") return baseStr;
		var u = Url.parse(raw, Url.parse(baseStr));
		return u == null ? raw : u.href();
	}

	static function formActionAttr(p:JsObject)
		attr(p, "formAction", t -> resolveUrlAttr(element(t), "formaction"), (t, v) -> element(t).setAttribute("formaction", str(v)));

	static function formEnctypeAttr(p:JsObject)
		attr(p, "formEnctype", t -> {
			var el = element(t);
			if (!el.hasAttribute("formenctype")) return "";
			var v = Names.lower(el.getAttribute("formenctype") ?? "");
			return switch v {
				case "application/x-www-form-urlencoded" | "multipart/form-data" | "text/plain": v;
				case _: "application/x-www-form-urlencoded";
			}
		}, (t, v) -> element(t).setAttribute("formenctype", str(v)));

	static function formMethodAttr(p:JsObject)
		attr(p, "formMethod", t -> {
			var el = element(t);
			if (!el.hasAttribute("formmethod")) return "";
			var v = Names.lower(el.getAttribute("formmethod") ?? "");
			return switch v {
				case "get" | "post" | "dialog": v;
				case _: "get";
			}
		}, (t, v) -> element(t).setAttribute("formmethod", str(v)));

	static function autocompleteAttr(p:JsObject)
		attr(p, "autocomplete", t -> parseAutocomplete(element(t)), (t, v) -> element(t).setAttribute("autocomplete", str(v)));

	// HTML 4.10.18.7: autofill detail tokens parser
	static function parseAutocomplete(el:Element):String {
		var raw = el.getAttribute("autocomplete");
		if (raw == null) return "";
		var tokens:Array<String> = [];
		var i = 0, n = raw.length;
		while (i < n) {
			while (i < n && " \t\n\x0C\r".indexOf(raw.charAt(i)) >= 0) i++;
			var start = i;
			while (i < n && " \t\n\x0C\r".indexOf(raw.charAt(i)) < 0) i++;
			if (i > start) tokens.push(Names.lower(raw.substring(start, i)));
		}
		if (tokens.length == 0) return "";
		var isAnchorMantle = Std.isOfType(el, HTMLInputElement) && (cast el : HTMLInputElement).type == "hidden";
		if (tokens.length == 1) {
			var t0 = tokens[0];
			if (t0 == "on" || t0 == "off") return isAnchorMantle ? "" : t0;
			if (t0 == "webauthn") return "webauthn";
		}
		var idx = tokens.length - 1;
		if (idx >= 0 && tokens[idx] == "webauthn") idx--;
		if (idx < 0) return "";
		var field = tokens[idx];
		var isContact = switch field {
			case "tel" | "tel-country-code" | "tel-national" | "tel-area-code" | "tel-local" | "tel-local-prefix" | "tel-local-suffix" | "tel-extension"
				| "email" | "impp": true;
			case _: false;
		}
		var isNormal = !isContact && switch field {
			case "name" | "honorific-prefix" | "given-name" | "additional-name" | "family-name" | "honorific-suffix" | "nickname" | "username"
				| "new-password" | "current-password" | "one-time-code" | "organization-title" | "organization" | "street-address" | "address-line1"
				| "address-line2" | "address-line3" | "address-level4" | "address-level3" | "address-level2" | "address-level1" | "country"
				| "country-name" | "postal-code" | "cc-name" | "cc-given-name" | "cc-additional-name" | "cc-family-name" | "cc-number" | "cc-exp"
				| "cc-exp-month" | "cc-exp-year" | "cc-csc" | "cc-type" | "transaction-currency" | "transaction-amount" | "language" | "bday"
				| "bday-day" | "bday-month" | "bday-year" | "sex" | "url" | "photo": true;
			case _: false;
		}
		if (!isContact && !isNormal) return "";
		idx--;
		if (isContact && idx >= 0) switch tokens[idx] {
			case "home" | "work" | "mobile" | "fax" | "pager": idx--;
			case _:
		}
		if (idx >= 0 && (tokens[idx] == "shipping" || tokens[idx] == "billing")) idx--;
		if (idx >= 0 && StringTools.startsWith(tokens[idx], "section-")) idx--;
		if (idx >= 0) return "";
		return tokens.join(" ");
	}

	static function tokenList(el:Element, slot:String, attrName:String):Dynamic {
		var o:JsObject = wrap(el);
		var existing = o.getOwn(slot);
		if (existing != null) return existing;
		var x = wrap(new DOMTokenList(el, attrName));
		o.setOwn(slot, x, Attr.HIDDEN);
		return x;
	}

	static function iterOf(items:Array<Element>, project:(Element, Int) -> Dynamic):Dynamic {
		var i = 0;
		var it = new JsObject(Builtins.IteratorProto);
		it.setOwn("next", Builtins.nativeFunction("next", 0, (_, _, _) -> {
			if (i < items.length) {
				var cur = i++;
				return iterResult(project(items[cur], cur), false);
			}
			return iterResult(undef(), true);
		}), Attr.HIDDEN);
		return it;
	}

	// (a text control's selection: selectionStart, selectionEnd and selectionDirection null, setSelectionRange
	// and setRangeText InvalidStateError, where its type has none)
	static function texts(p:JsObject) {
		attr(p, "selectionStart", t -> {
			var x = textOf(t);
			return x == null ? null : int(range(x)[0]);
		}, (t, v) -> {
			var x = need(t), r = range(x), s = u32(v);
			setRange(x, s, Std.int(Math.max(s, r[1])), currentDirection(x));
		});
		attr(p, "selectionEnd", t -> {
			var x = textOf(t);
			return x == null ? null : int(range(x)[1]);
		}, (t, v) -> {
			var x = need(t), r = range(x), e = u32(v);
			setRange(x, Std.int(Math.min(r[0], e)), e, currentDirection(x));
		});
		attr(p, "selectionDirection", t -> {
			var x = textOf(t);
			return x == null ? null : currentDirection(x);
		}, (t, v) -> {
			var x = need(t), r = range(x);
			setRange(x, r[0], r[1], direction(v));
		});
		op(p, "setSelectionRange", 2, (t, a) -> {
			setRange(need(t), u32(a[0]), u32(a[1]), absent(arg(a, 2)) ? null : direction(a[2]));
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
			var start = a.length > 1 ? u32(a[1]) : r[0], end = a.length > 2 ? u32(a[2]) : r[1];
			var mode = "preserve";
			if (a.length > 3 && !absent(a[3])) {
				mode = str(a[3]);
				if (mode != "select" && mode != "start" && mode != "end" && mode != "preserve")
					error("TypeError", "The provided value '" + mode + "' is not a valid enum value of type SelectionMode.");
			}
			if (Std.isOfType(x, HTMLInputElement)) (cast x : HTMLInputElement).setRangeText(replacement, start, end, mode)
			else (cast x : HTMLTextAreaElement).setRangeText(replacement, start, end, mode);
			return undef();
		});
	}

	// (a text field's element supporting selection: a textarea, or an input of type text/search/url/tel/password)
	static function textOf(t:Dynamic):Null<Element> {
		var e = element(t);
		if (Std.isOfType(e, HTMLInputElement)) return (cast e : HTMLInputElement).selectable() ? e : null;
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

	static function currentDirection(x:Element):String
		return Std.isOfType(x, HTMLInputElement) ? (cast x : HTMLInputElement).selectionDirection : (cast x : HTMLTextAreaElement).selectionDirection;

	static function setRange(x:Element, start:Int, end:Int, direction:Null<String>)
		if (Std.isOfType(x, HTMLInputElement)) (cast x : HTMLInputElement).setSelectionRange(start, end, direction) else (cast x : HTMLTextAreaElement).setSelectionRange(start, end,
			direction);

	static function value(x:Element):String
		return Std.isOfType(x, HTMLInputElement) ? (cast x : HTMLInputElement).value : (cast x : HTMLTextAreaElement).value;

	static function direction(v:Dynamic):String {
		var d = str(v);
		return d == "forward" || d == "backward" ? d : "none";
	}

	// WebIDL unsigned long clamped to signed 32-bit Int max (avoids overflow when toUint32(-1) == 2^32 - 1)
	static function u32(v:Dynamic):Int {
		var f = toUint32(v);
		return f > 2147483647.0 ? 2147483647 : Std.int(f);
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
		var x = new JsDom(proto("HTMLFormControlsCollection"), new Controls(form), true);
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

	// (the live NodeList of labels whose labeled control el is, in tree order)
	static function labels(el:Element):Dynamic {
		var o:JsObject = wrap(el);
		var c = o.getOwn("\x00labels");
		if (c != null) return c;
		var x = wrap(new LabelsNodeList(el));
		o.setOwn("\x00labels", x, Attr.HIDDEN);
		return x;
	}

	static function text(v:Dynamic):String
		return v == null ? "" : str(v);

	static function string(p:JsObject, name:String, attribute:String)
		fastAttr(p, name, t -> element(t).getAttribute(attribute) ?? "", (t, v) -> element(t).setAttribute(attribute, str(v)));

	static function boolean(p:JsObject, name:String, attribute:String)
		fastAttr(p, name, t -> element(t).hasAttribute(attribute), (t, v) -> element(t).toggleAttribute(attribute, bool(v)));

	// (a long reflected: its integer when valid, else the default; a negative set where it must not be: IndexSizeError)
	static function integer(p:JsObject, name:String, attribute:String, fallback:Int)
		fastAttr(p, name, t -> {
			var v = @:privateAccess Element.parseInteger(element(t).getAttribute(attribute));
			return int(v == null || v < 0 ? fallback : v);
		}, (t, v) -> {
			var n = long(v);
			if (n < 0) throw new DOMException("The value provided (" + n + ") is negative.", "IndexSizeError");
			element(t).setAttribute(attribute, Std.string(n));
		});

	// (an unsigned long reflected, limited to only positive numbers where positive)
	static function unsigned(p:JsObject, name:String, attribute:String, fallback:Int, positive:Bool)
		fastAttr(p, name, t -> {
			var v = @:privateAccess Element.parseInteger(element(t).getAttribute(attribute));
			return int(v == null || v < (positive ? 1 : 0) ? fallback : v);
		}, (t, v) -> {
			var f = toUint32(v);
			if (positive && f == 0) throw new DOMException("The value provided is 0, which is an invalid size.", "IndexSizeError");
			element(t).setAttribute(attribute, Std.string(f > 2147483647.0 ? fallback : Std.int(f)));
		});

	// (an enumerated attribute: its keyword lowercased when it is one, else the default)
	static function enumerated(p:JsObject, name:String, attribute:String, keywords:Array<String>, fallback:String)
		fastAttr(p, name, t -> {
			var v = Names.lower(element(t).getAttribute(attribute) ?? "");
			return keywords.contains(v) ? v : fallback;
		}, (t, v) -> element(t).setAttribute(attribute, str(v)));
}
