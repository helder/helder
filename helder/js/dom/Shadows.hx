package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.MutationObserver;
import helder.engine.dom.Node;
import helder.engine.dom.Serializer;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.ShadowRoot.StyleSheetData;
import helder.engine.dom.Slots;
import helder.engine.dom.Text;
import helder.engine.dom.TreeBuilder;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// Shadow trees as a script sees them (DOM 4.2.2, 4.8; HTML's slot and
// declarative shadow roots): attachShadow, shadowRoot, ShadowRoot,
// HTMLSlotElement's assignedNodes, assignedElements and assign,
// assignedSlot, getHTML, setHTMLUnsafe and Document.parseHTMLUnsafe; a
// <template shadowrootmode> a page parses its parent's shadow root;
// slotchange after the mutation observers' callbacks.
@:access(helder.js.Builtins)
@:access(helder.js.dom.Observers)
class Shadows {
	public static function setup() {
		TreeBuilder.declarative = Slots.declarative;
		if (MutationObserver.schedule == null) MutationObserver.schedule = Observers.schedule;
		var el = proto("Element");
		op(el, "attachShadow", 1, (t, a) -> {
			var d = dict(a[0]);
			if (d == null) return error("TypeError", "Failed to execute 'attachShadow' on 'Element': parameter 1 is not an object.");
			var clonable = memberBool(d, "clonable"), delegatesFocus = memberBool(d, "delegatesFocus");
			var mode = enumMember(d, "mode", ["open", "closed"], null);
			var serializable = memberBool(d, "serializable");
			var slotAssignment = enumMember(d, "slotAssignment", ["named", "manual"], "named");
			return wrap(self(t, Element).attachShadow({mode: mode, clonable: clonable, delegatesFocus: delegatesFocus, serializable: serializable,
				slotAssignment: slotAssignment}));
		});
		attr(el, "shadowRoot", t -> wrap(self(t, Element).shadowRoot));
		attr(el, "assignedSlot", t -> wrap(self(t, Element).assignedSlot));
		attr(proto("Text"), "assignedSlot", t -> wrap(self(t, Text).assignedSlot));
		op(el, "getHTML", 0, (t, a) -> html(self(t, Element), arg(a, 0)));
		op(el, "setHTMLUnsafe", 1, (t, a) -> {
			var e = self(t, Element);
			var target:Node = @:privateAccess e.isHTML(helder.engine.dom.Tags.TEMPLATE) ? (cast e : helder.engine.dom.HTMLTemplateElement).content : e;
			@:privateAccess Node.replaceAll(TreeBuilder.fragment(str(a[0]), e, null, true), target);
			return undef();
		});
		var doc:JsObject = getNamed(proto("Document"), "constructor");
		op(doc, "parseHTMLUnsafe", 1, (_, a) -> wrap(helder.engine.dom.Dom.parse(str(a[0]))));

		// (a template's declarative shadow root attributes: shadowRootMode limited to open and closed)
		var tp = proto("HTMLTemplateElement");
		attr(tp, "shadowRootMode", t -> {
			var v = self(t, Element).getAttribute("shadowrootmode");
			var m = v == null ? "" : v.toLowerCase();
			return m == "open" || m == "closed" ? m : "";
		}, (t, v) -> self(t, Element).setAttribute("shadowrootmode", str(v)));
		for (name in ["DelegatesFocus", "Clonable", "Serializable"]) {
			var a = "shadowroot" + name.toLowerCase();
			attr(tp, "shadowRoot" + name, t -> self(t, Element).hasAttribute(a), (t, v) -> {
				var e = self(t, Element);
				if (bool(v)) e.setAttribute(a, "") else e.removeAttribute(a);
			});
		}

		var sr = iface("ShadowRoot", "DocumentFragment");
		inline function root(t:Dynamic):ShadowRoot
			return self(t, ShadowRoot);
		attr(sr, "mode", t -> root(t).mode);
		attr(sr, "delegatesFocus", t -> root(t).delegatesFocus);
		attr(sr, "slotAssignment", t -> root(t).slotAssignment);
		attr(sr, "clonable", t -> root(t).clonable);
		attr(sr, "serializable", t -> root(t).serializable);
		attr(sr, "host", t -> wrap(@:privateAccess root(t).host));
		attr(sr, "innerHTML", t -> root(t).innerHTML, (t, v) -> {
			Nodes.suppressScripts++;
			try root(t).innerHTML = v == null ? "" : str(v) catch (err:Dynamic) {
				Nodes.suppressScripts--;
				throw err;
			}
			Nodes.suppressScripts--;
		});
		attr(sr, "activeElement", t -> wrap(root(t).activeElement));
		op(sr, "getHTML", 0, (t, a) -> html(root(t), arg(a, 0)));
		op(sr, "setHTMLUnsafe", 1, (t, a) -> {
			var s = root(t);
			@:privateAccess Node.replaceAll(TreeBuilder.fragment(str(a[0]), @:privateAccess s.host, null, true), s);
			return undef();
		});
		Events.handler(sr, "onslotchange", "slotchange");
		if (onShadowRootProto != null) onShadowRootProto(sr);
		if (Dom.onShadowProto != null) Dom.onShadowProto(sr);

		if (!protos.exists("CSSStyleSheet")) {
			var css = iface("CSSStyleSheet", null, 0, (a, nt) -> {
				if (sheetFactory != null) return sheetFactory(a, nt);
				var d = dict(arg(a, 0));
				var data = new StyleSheetData();
				if (d != null) {
					if (memberBool(d, "disabled")) data.setDisabled(true);
					var m = member(d, "media");
					if (!absent(m) && m != null) data.media = str(m);
				}
				var obj = new JsDom(protoFor(nt, "CSSStyleSheet"), data);
				sheetWrappers.set(data, obj);
				return obj;
			});
			op(css, "replaceSync", 1, (t, a) -> {
				self(t, StyleSheetData).replace(str(a[0]));
				return undef();
			});
			promiseOp(css, "replace", 1, (t, a) -> {
				self(t, StyleSheetData).replace(str(a[0]));
				return t;
			});
			attr(css, "disabled", t -> self(t, StyleSheetData).disabled, (t, v) -> self(t, StyleSheetData).setDisabled(bool(v)));
			attr(css, "media", t -> self(t, StyleSheetData).media);
		}
		if (!sr.hasOwn("adoptedStyleSheets")) attr(sr, "adoptedStyleSheets", t -> array([for (s in root(t).adoptedStyleSheets) wrapSheet(cast s)]), (t, v) -> {
			var items = [for (x in sequence(v)) (of(x, StyleSheetData, "CSSStyleSheet") : Dynamic)];
			root(t).adoptedStyleSheets = items;
		});
		var docProto = proto("Document");
		if (docProto != null && !docProto.hasOwn("adoptedStyleSheets")) attr(docProto, "adoptedStyleSheets", t -> array([for (s in self(t, Document).adoptedStyleSheets) wrapSheet(cast s)]),
			(t, v) -> {
				var items = [for (x in sequence(v)) (of(x, StyleSheetData, "CSSStyleSheet") : Dynamic)];
				self(t, Document).adoptedStyleSheets = items;
			});

		var slot = proto("HTMLSlotElement");
		attr(slot, "name", t -> self(t, Element).getAttribute("name") ?? "", (t, v) -> self(t, Element).setAttribute("name", str(v)));
		op(slot, "assignedNodes", 0, (t, a) -> list(cast assigned(self(t, Element), arg(a, 0))));
		op(slot, "assignedElements", 0, (t, a) -> list(cast [for (n in assigned(self(t, Element), arg(a, 0))) if (n.nodeType == Node.ELEMENT_NODE) n]));
		op(slot, "assign", 0, (t, a) -> {
			var nodes:Array<Node> = [for (x in a) {
				if (!Std.isOfType(x, JsDom) || !(Std.isOfType((x : JsDom).target, Element) || Std.isOfType((x : JsDom).target, Text)))
					return error("TypeError", "Failed to execute 'assign' on 'HTMLSlotElement': The provided value is not of type '(Element or Text)'.");
				(x : JsDom).target;
			}];
			Slots.assignManually(self(t, Element), nodes);
			return undef();
		});
	}

	public static final sheetWrappers = new haxe.ds.ObjectMap<StyleSheetData, JsDom>();
	public static var sheetFactory:Null<(Array<Dynamic>, Dynamic) -> Dynamic> = null;
	public static var onShadowRootProto:Null<JsObject->Void> = null;

	public static function wrapSheet(data:StyleSheetData):Dynamic {
		var w = sheetWrappers.get(data);
		if (w == null) sheetWrappers.set(data, w = new JsDom(proto("CSSStyleSheet"), data));
		return w;
	}

	// (assignedNodes' and assignedElements': flatten, its slots' own in their place)
	static function assigned(slot:Element, options:Dynamic):Array<Node> {
		var d = dict(options);
		return memberBool(d, "flatten") ? Slots.flattened(slot) : Slots.assigned(slot);
	}

	// (getHTML's: GetHTMLOptions' serializableShadowRoots and shadowRoots)
	static function html(node:Node, options:Dynamic):String {
		var d = dict(options);
		var serializable = memberBool(d, "serializableShadowRoots");
		var given = member(d, "shadowRoots");
		var roots:Array<ShadowRoot> = absent(given) ? [] : [for (x in sequence(given)) of(x, ShadowRoot, "ShadowRoot")];
		return Serializer.html(node, serializable, roots);
	}

	// (an enum-typed dictionary member: one of values, else a TypeError; fallback where absent, required where null)
	static function enumMember(d:Dynamic, name:String, values:Array<String>, fallback:Null<String>):String {
		var v = member(d, name);
		if (absent(v)) {
			if (fallback == null) return error("TypeError", "Failed to read the '" + name + "' property from 'ShadowRootInit': Required member is undefined.");
			return fallback;
		}
		var s = str(v);
		if (!values.contains(s)) return error("TypeError", "The provided value '" + s + "' is not a valid enum value of type " + name + ".");
		return s;
	}
}
