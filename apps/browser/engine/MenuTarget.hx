package engine;

import helder.engine.dom.Element;
import helder.engine.dom.Node;

using StringTools;

// What a right-click was at, as the content process describes it: the page's
// own words (Untrusted.target checks and cuts each field)
typedef MenuTarget = {
	var tag:String;
	var eid:String;
	var cls:String;
	// a CSS selector from the document's root
	var path:String;
	// its accessible name, else its text
	var name:String;
	var x:Float;
	var y:Float;
	var w:Float;
	var h:Float;
	// the link it is in, the image it is (resolved; "" none)
	var link:String;
	var src:String;
	// the page's selection
	var sel:String;
	// a text field, or contenteditable
	var edit:Bool;
}

class MenuTargets {
	public static function of(el:Element, base:String, selection:String):MenuTarget {
		var r = box(el), a = el, img = el.localName == "img" ? el : null;
		while (a != null && !((a.localName == "a" || a.localName == "area") && a.hasAttribute("href"))) a = a.parentElement;
		return {
			tag: el.localName,
			eid: el.getAttribute("id") ?? "",
			cls: el.getAttribute("class") ?? "",
			path: path(el),
			name: name(el),
			x: r[0],
			y: r[1],
			w: r[2],
			h: r[3],
			link: a == null ? "" : resolve(base, a.getAttribute("href")),
			src: img == null ? "" : resolve(base, img.getAttribute("src")),
			sel: selection,
			edit: editable(el)
		};
	}

	static function resolve(base:String, url:Null<String>):String
		return url == null || url.trim() == "" ? "" : helder.engine.css.CssUrl.resolve(base, url.trim());

	// (html > body > div:nth-of-type(2) > a: each step by its tag, an id ending the walk up; one in a shadow tree
	// its host's path, then >> and its own)
	public static function path(el:Element):String {
		var steps = [], e:Null<Element> = el;
		while (e != null) {
			var id = e.getAttribute("id");
			if (id != null && ~/^[A-Za-z][\w-]*$/.match(id)) {
				steps.unshift('#$id');
				break;
			}
			var step = e.localName, n = 0, i = 0, s:Null<Node> = e.parentNode?.firstChild;
			while (s != null) {
				if (s.nodeType == Node.ELEMENT_NODE && (cast s : Element).localName == e.localName) {
					n++;
					if (s == e) i = n;
				}
				s = s.nextSibling;
			}
			steps.unshift(n > 1 ? '$step:nth-of-type($i)' : step);
			e = e.parentElement;
		}
		var root:Node = el;
		while (root.parentNode != null) root = root.parentNode;
		var host = Std.isOfType(root, helder.engine.dom.ShadowRoot) ? @:privateAccess (cast root : helder.engine.dom.ShadowRoot).host : null;
		if (host != null) return path(host) + " >> " + steps.join(" > ");
		return steps.join(" > ");
	}

	static function name(el:Element):String {
		var text = el.getAttribute("aria-label") ?? el.getAttribute("alt") ?? el.getAttribute("title") ?? el.textContent ?? "";
		return ~/\s+/g.replace(text, " ").trim();
	}

	static function editable(el:Element):Bool {
		var e:Null<Element> = el;
		if (el.localName == "textarea" || el.localName == "input" && !~/^(button|submit|reset|checkbox|radio|image|file|color|range|hidden)$/i.match(el.getAttribute("type") ?? ""))
			return true;
		while (e != null) {
			var ce = e.getAttribute("contenteditable");
			if (ce != null) return ce == "" || ce.toLowerCase() != "false";
			e = e.parentElement;
		}
		return false;
	}

	// (its boxes' bounds, in the viewport)
	static function box(el:Element):Array<Float> {
		var host = el.ownerDocument?.host, rs = host == null ? [] : host.rects(el);
		if (rs.length == 0) return [0, 0, 0, 0];
		var x0 = rs[0][0], y0 = rs[0][1], x1 = x0 + rs[0][2], y1 = y0 + rs[0][3];
		for (r in rs) {
			x0 = Math.min(x0, r[0]);
			y0 = Math.min(y0, r[1]);
			x1 = Math.max(x1, r[0] + r[2]);
			y1 = Math.max(y1, r[1] + r[3]);
		}
		return [x0, y0, x1 - x0, y1 - y0];
	}
}
