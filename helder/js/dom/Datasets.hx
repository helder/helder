package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// An element's dataset as a script sees it (HTML 3.2.6.6, DOMStringMap):
// its data-* attributes as camel-cased properties, read, set, deleted and
// listed through a NamedProxy over a DOMStringMap, one object an element's.
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Names)
class Datasets {
	static inline var KEY = "\x00dataset";

	public static function setup() {
		iface("DOMStringMap", null);
		for (name in ["HTMLElement", "SVGElement", "MathMLElement"]) attr(proto(name), "dataset", t -> of(self(t, Element)));
	}

	static function of(el:Element):Dynamic {
		var o:JsObject = wrap(el);
		var d = o.getOwn(KEY);
		if (d != null) return d;
		var p = NamedProxy.make(new JsDom(proto("DOMStringMap"), el), {
			get: k -> isValidKey(k) ? el.getAttributeNS(null, attribute(k)) : null,
			set: (k, v) -> set(el, k, v),
			remove: k -> if (isValidKey(k)) el.removeAttributeNS(null, attribute(k)),
			names: () -> names(el)
		}, true);
		o.setOwn(KEY, p, Attr.HIDDEN);
		return p;
	}

	static function isValidKey(name:String):Bool {
		for (i in 0...name.length - 1)
			if (name.charAt(i) == "-" && isLower(name.charCodeAt(i + 1))) return false;
		return true;
	}

	// (a name set: a dash before a lowercase letter a SyntaxError, else its null-namespace attribute set)
	static function set(el:Element, name:String, value:String) {
		if (!isValidKey(name)) throw new DOMException("'" + name + "' is not a valid property name.", "SyntaxError");
		var attrName = attribute(name);
		if (!helder.engine.dom.Names.validAttributeLocalName(attrName)) throw new DOMException("invalid name", "InvalidCharacterError");
		el.setAttrValue(attrName, value);
	}

	// (a property's attribute: an uppercase ASCII letter a dash and itself lowercased)
	static function attribute(name:String):String {
		var b = new StringBuf();
		b.add("data-");
		for (i in 0...name.length) {
			var c = name.charCodeAt(i);
			if (c >= "A".code && c <= "Z".code) {
				b.add("-");
				b.addChar(c + 32);
			} else b.addChar(c);
		}
		return b.toString();
	}

	// (the null-namespace data-* attributes' properties, in order: those of no uppercase ASCII, a dash before a lowercase letter dropped and it uppercased)
	static function names(el:Element):Array<String> {
		var out = [];
		for (attrNode in el.attrList()) {
			if (attrNode.namespaceURI != null) continue;
			var a = attrNode.localName;
			if (!StringTools.startsWith(a, "data-") || ~/[A-Z]/.match(a)) continue;
			var b = new StringBuf(), s = a.substr(5), i = 0;
			while (i < s.length) {
				if (s.charAt(i) == "-" && i + 1 < s.length && isLower(s.charCodeAt(i + 1))) {
					b.addChar(s.charCodeAt(i + 1) - 32);
					i += 2;
				} else b.add(s.charAt(i++));
			}
			out.push(b.toString());
		}
		return out;
	}

	static inline function isLower(c:Int):Bool
		return c >= "a".code && c <= "z".code;
}
