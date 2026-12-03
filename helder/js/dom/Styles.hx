package helder.js.dom;

import helder.engine.css.CssInlineStyle;
import helder.engine.css.CssProperties;
import helder.engine.css.CssTable;
import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a CSSStyleDeclaration's: getComputedStyle's, read-only, or an element's inline style's)
class Declaration {
	public final el:Element;

	public function new(el)
		this.el = el;
}

class Computed extends Declaration {}
class Inline extends Declaration {}

// (the inline block's members, dom.style's: set by its installer, so that getComputedStyle alone links none)
typedef Block = {
	get:(Element, String) -> String,
	priority:(Element, String) -> String,
	set:(Element, String, String, String) -> Void,
	remove:(Element, String) -> String,
	text:Element->String,
	setText:(Element, String) -> Void,
	length:Element->Int,
	item:(Element, Int) -> String
}

// CSSStyleDeclaration as a script sees it (CSSOM 6.6): getComputedStyle's,
// read-only, and an element's inline style (HTMLElement's, SVGElement's and
// MathMLElement's style: CssInlineStyle's, the style attribute's own);
// getPropertyValue, getPropertyPriority, setProperty, removeProperty,
// cssText, length and item (indexed too), and an attribute per supported
// property: camel-cased, dashed and webkit-cased, and cssFloat.
@:access(helder.js.Builtins)
class Styles {
	static var made = false;
	public static var block:Null<Block> = null;

	public static function setup() {
		if (made) return;
		made = true;
		var cs = iface("CSSStyleDeclaration", null);
		op(cs, "getPropertyValue", 1, (t, a) -> get(self(t, Declaration), str(a[0])));
		op(cs, "getPropertyPriority", 1, (t, a) -> {
			var d = self(t, Declaration);
			return Std.isOfType(d, Inline) ? block.priority(d.el, str(a[0])) : "";
		});
		op(cs, "setProperty", 2, (t, a) -> {
			var d = writable(t);
			block.set(d.el, str(a[0]), text(a[1]), absent(arg(a, 2)) ? "" : text(a[2]));
			return undef();
		});
		op(cs, "removeProperty", 1, (t, a) -> block.remove(writable(t).el, str(a[0])));
		attr(cs, "cssText", t -> {
			var d = self(t, Declaration);
			return Std.isOfType(d, Inline) ? block.text(d.el) : "";
		}, (t, v) -> block.setText(writable(t).el, text(v)));
		attr(cs, "length", t -> int(length(self(t, Declaration))));
		op(cs, "item", 1, (t, a) -> item(self(t, Declaration), ulong(a[0])));
		attr(cs, "parentRule", t -> null);
		var names = new Map<String, Bool>();
		for (p in CssTable.properties) {
			var name = p.name;
			if (names.exists(name)) continue;
			names.set(name, true);
			property(cs, camel(name), name);
			if (name.indexOf("-") >= 0) property(cs, name, name);
			if (StringTools.startsWith(name, "-webkit-")) property(cs, camel(name.substr(1)), name);
		}
		property(cs, "cssFloat", "float");
		Dom.indexed.push(x -> Std.isOfType(x, Declaration) ? {length: length(x), item: i -> (item(x, i) : Dynamic)} : null);
	}

	// an element's inline style: dom.style's
	public static function setupInline() {
		setup();
		block = {
			get: CssInlineStyle.getPropertyValue,
			priority: CssInlineStyle.getPropertyPriority,
			set: CssInlineStyle.setProperty,
			remove: CssInlineStyle.removeProperty,
			text: CssInlineStyle.cssText,
			setText: CssInlineStyle.setCssText,
			length: CssInlineStyle.length,
			item: CssInlineStyle.item
		};
		for (name in ["HTMLElement", "SVGElement", "MathMLElement"]) attr(proto(name), "style", t -> of(self(t, Element)), (t, v) -> {
			block.setText(self(t, Element), text(v));
		});
	}

	// (the element's one inline CSSStyleDeclaration: [SameObject], kept on its script object)
	public static function of(el:Element):Dynamic {
		var o:JsObject = wrap(el);
		var s = o.getOwn(KEY);
		if (s != null) return s;
		var d = new JsDom(proto("CSSStyleDeclaration"), new Inline(el), true);
		o.setOwn(KEY, d, Attr.HIDDEN);
		return d;
	}

	static inline var KEY = "\x00style";

	// (a property's attribute: its value read, set as setProperty sets it)
	static function property(p:JsObject, attribute:String, name:String)
		attr(p, attribute, t -> get(self(t, Declaration), name), (t, v) -> {
			var d = writable(t);
			block.set(d.el, name, text(v), "");
		});

	static function get(d:Declaration, name:String):String {
		if (Std.isOfType(d, Inline)) return block.get(d.el, name);
		var l = d.el.ownerDocument == null ? null : d.el.ownerDocument.host;
		return l == null ? "" : l.computed(d.el, name) ?? "";
	}

	static function length(d:Declaration):Int
		return Std.isOfType(d, Inline) ? block.length(d.el) : CssProperties.COUNT;

	static function item(d:Declaration, i:Int):String
		return Std.isOfType(d, Inline) ? block.item(d.el, i) : i >= 0 && i < CssProperties.COUNT ? CssProperties.name(cast i) : "";

	// (computed styles are read-only)
	static function writable(t:Dynamic):Inline {
		var d = self(t, Declaration);
		if (!Std.isOfType(d, Inline)) throw new DOMException("Failed to set a property of a computed style: these styles are read-only.", "NoModificationAllowedError");
		return cast d;
	}

	// ([LegacyNullToEmptyString] CSSOMString)
	static function text(v:Dynamic):String
		return v == null ? "" : str(v);

	// (CSSOM's CSS property to IDL attribute: a dash and the letter after it a capital)
	public static function camel(name:String):String {
		var parts = name.split("-");
		return parts[0] + [for (p in parts.slice(1)) p.charAt(0).toUpperCase() + p.substr(1)].join("");
	}
}
