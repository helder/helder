package helder.js.dom;

import helder.engine.dom.DocumentFragment;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;

// HTML's reflection of elements in content attributes (2.6.1: ariaControlsElements
// of aria-controls, popoverTargetElement of popovertarget): the elements a
// script set (the attribute then the empty string), else those the
// attribute's ids name in the element's tree.
class ElementReflection {
	public static function setup()
		Element.associated = (el, attribute) -> {
			// (the only ones that activate: popoverTargetElement's)
			var set = explicit(el, "\x00popoverTargetElement", attribute);
			return set != null ? self(set, Element) : byId(el, el.getAttribute(attribute) ?? "");
		}

	public static function single(p:JsObject, prop:String, attribute:String) {
		final slot = "\x00" + prop;
		attr(p, prop, t -> {
			var el = self(t, Element), set = explicit(el, slot, attribute);
			if (set != null) return inScope(el, self(set, Element)) ? set : null;
			var id = el.getAttribute(attribute);
			return id == null ? null : wrap(byId(el, id));
		}, (t, v) -> {
			var el = self(t, Element);
			store(el, slot, attribute, v == null || absent(v) ? null : wrap(of(v, Element, "Element")));
		});
	}

	public static function list(p:JsObject, prop:String, attribute:String) {
		final slot = "\x00" + prop, cache = slot + "Cache";
		attr(p, prop, t -> {
			var el = self(t, Element), value = el.getAttribute(attribute);
			if (value == null) return null;
			var set:Null<Array<Dynamic>> = explicit(el, slot, attribute);
			var found:Array<Dynamic> = set != null ? set.filter(x -> inScope(el, self(x, Element))) : [
				for (id in ~/[ \t\n\r\x0C]+/g.split(value)) {
					var e = byId(el, id);
					if (e != null) wrap(e);
				}
			];
			// (the same array while it lists the same elements)
			var o:JsObject = wrap(el), last:JsArray = o.getOwn(cache);
			if (last != null && last.length == found.length && Lambda.foreach([for (i in 0...found.length) i], i -> get(last, i) == found[i])) return last;
			var a = frozen(found);
			o.setOwn(cache, a, Attr.HIDDEN);
			return a;
		}, (t, v) -> {
			var el = self(t, Element);
			store(el, slot, attribute, v == null || absent(v) ? null : [for (x in sequence(v)) wrap(of(x, Element, "Element"))]);
		});
	}

	public static function frozen(items:Array<Dynamic>):Dynamic {
		var a = array(items);
		callNamed(helder.js.Builtins.globals.get("Object"), "freeze", [a]);
		return a;
	}

	static function store(el:Element, slot:String, attribute:String, value:Dynamic) {
		if (value == null) el.removeAttribute(attribute) else el.setAttribute(attribute, "");
		(wrap(el) : JsObject).setOwn(slot, value, Attr.HIDDEN);
	}

	// (what a script set, until the attribute is written)
	static function explicit(el:Element, slot:String, attribute:String):Dynamic
		return el.getAttribute(attribute) == "" ? (wrap(el) : JsObject).getOwn(slot) : null;

	// (in the element's tree or one around it: never inside a shadow tree it can't see)
	static function inScope(el:Element, target:Element):Bool {
		var root = target.getRootNode(), r:Null<Node> = el.getRootNode();
		while (r != null && r != root) r = Std.isOfType(r, DocumentFragment) ? @:privateAccess (cast r : DocumentFragment).host?.getRootNode() : null;
		return r != null;
	}

	public static function byId(el:Element, id:String):Null<Element> {
		if (id == "") return null;
		var root = el.getRootNode();
		if (root == el.ownerDocument) return el.ownerDocument.getElementById(id);
		if (Std.isOfType(root, DocumentFragment)) return (cast root : DocumentFragment).getElementById(id);
		var n:Null<Node> = root;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).id == id) return cast n;
			n = @:privateAccess Node.following(n, root);
		}
		return null;
	}
}
