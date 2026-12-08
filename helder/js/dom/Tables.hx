package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.dom.HTMLCollection;
import helder.engine.dom.Node;
import helder.engine.dom.TableRows;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;

// HTML's table API (4.9): a table's caption, sections and rows, a section's
// rows, a row's cells and where they are
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
class Tables {
	public static function setup() {
		var table = proto("HTMLTableElement"), section = proto("HTMLTableSectionElement"), row = proto("HTMLTableRowElement");
		part(table, "caption", "Caption", "caption");
		part(table, "tHead", "THead", "thead");
		part(table, "tFoot", "TFoot", "tfoot");
		list(table, "tBodies", t -> children(t, ["tbody"]));
		list(table, "rows", t -> new TableRows(t));
		list(section, "rows", t -> children(t, ["tr"]));
		list(row, "cells", t -> children(t, ["td", "th"]));
		op(table, "createTBody", 0, (t, _) -> {
			var el = self(t, Element), bodies = all(el, ["tbody"]), body = make(el, "tbody");
			el.insertBefore(body, bodies.length == 0 ? null : bodies[bodies.length - 1].nextSibling);
			return wrap(body);
		});
		op(table, "insertRow", 0, (t, a) -> {
			var el = self(t, Element), rows = items(t, "rows"), i = index(a, rows.length, true), tr = make(el, "tr");
			if (rows.length > 0) {
				var at = i == rows.length ? rows[i - 1] : rows[i];
				at.parentNode.insertBefore(tr, i == rows.length ? null : at);
			} else {
				var bodies = all(el, ["tbody"]), body = bodies[bodies.length - 1] ?? el.appendChild(make(el, "tbody"));
				body.appendChild(tr);
			}
			return wrap(tr);
		});
		inserts(section, "insertRow", "rows", "tr");
		inserts(row, "insertCell", "cells", "td");
		for (x in [{p: table, name: "deleteRow", of: "rows"}, {p: section, name: "deleteRow", of: "rows"}, {p: row, name: "deleteCell", of: "cells"}])
			op(x.p, x.name, 1, (t, a) -> {
				var of = items(t, x.of), i = index(a, of.length, false);
				if (i >= 0) Node.removeSelf(of[i]);
				return undef();
			});
		attr(row, "rowIndex", t -> {
			var p = self(t, Element).parentElement, top = p == null || named(p, "table") ? p : p.parentElement;
			return top == null || !named(top, "table") || p != top && !named(p, "tbody") && !named(p, "thead") && !named(p, "tfoot") ? int(-1) : int(new TableRows(top)
				.indexOf(self(t, Element)));
		});
		attr(row, "sectionRowIndex", t -> {
			var el = self(t, Element), p = el.parentElement;
			return p == null ? int(-1) : named(p, "table") ? int(new TableRows(p).indexOf(el)) : int(!named(p, "tbody") && !named(p, "thead") && !named(p,
				"tfoot") ? -1 : all(p, ["tr"]).indexOf(el));
		});
		attr(proto("HTMLTableCellElement"), "cellIndex", t -> {
			var p = self(t, Element).parentElement;
			return int(p == null || !named(p, "tr") ? -1 : all(p, ["td", "th"]).indexOf(self(t, Element)));
		});
	}

	// (the caption, the thead and the tfoot: each the first of its kind, made or taken away)
	static function part(p:JsObject, prop:String, name:String, tag:String) {
		function place(el:Element, v:Element) {
			// (a caption first, a thead after the captions and column groups, a tfoot last)
			var before = tag == "tfoot" ? null : el.firstChild;
			if (tag == "thead") while (before != null && (before.nodeType != Node.ELEMENT_NODE || named(cast before, "caption") || named(cast before, "colgroup"))) before = before.nextSibling;
			el.insertBefore(v, before);
		}
		attr(p, prop, t -> wrap(all(self(t, Element), [tag])[0]), (t, v) -> {
			var el = self(t, Element), to = of(v, Element, "HTMLElement", true), was = all(el, [tag])[0];
			if (to != null && !named(to, tag)) {
				if (tag == "caption" || Dom.tagInterface(to.localName) != "HTMLTableSectionElement") error("TypeError", "Failed to set the '" + prop + "' property: the value is not of its type.");
				throw new DOMException("Not a " + tag + " element.", "HierarchyRequestError");
			}
			if (to != null && to == was) return;
			if (was != null) Node.removeSelf(was);
			if (to != null) place(el, to);
		});
		op(p, "create" + name, 0, (t, _) -> {
			var el = self(t, Element), was = all(el, [tag])[0];
			if (was == null) place(el, was = make(el, tag));
			return wrap(was);
		});
		op(p, "delete" + name, 0, (t, _) -> {
			var was = all(self(t, Element), [tag])[0];
			if (was != null) Node.removeSelf(was);
			return undef();
		});
	}

	static function inserts(p:JsObject, name:String, of:String, tag:String)
		op(p, name, 0, (t, a) -> {
			var el = self(t, Element), list = items(t, of), i = index(a, list.length, true), x = make(el, tag);
			el.insertBefore(x, i == list.length ? null : list[i]);
			return wrap(x);
		});

	// (-1: the end, or the last; past it an IndexSizeError)
	static function index(a:Array<Dynamic>, length:Int, insert:Bool):Int {
		var i = absent(arg(a, 0)) ? -1 : long(a[0]), last = insert ? length : length - 1;
		if (i < -1 || i > last && i != -1) throw new DOMException("The index provided (" + i + ") is not in the list.", "IndexSizeError");
		return i == -1 ? last : i;
	}

	static function list(p:JsObject, name:String, f:Element->HTMLCollection) {
		final slot = "\x00" + name;
		attr(p, name, t -> {
			var o:JsObject = wrap(self(t, Element)), c = o.getOwn(slot);
			if (c == null) o.setOwn(slot, c = wrap(f(self(t, Element))), Attr.HIDDEN);
			return c;
		});
	}

	static function items(t:Dynamic, name:String):Array<Element>
		return [for (e in self(getNamed(t, name), HTMLCollection)) e];

	static function children(el:Element, tags:Array<String>):HTMLCollection
		return @:privateAccess new HTMLCollection(el, true, e -> tags.contains(e.localName) && named(e, e.localName));

	static function all(el:Element, tags:Array<String>):Array<Element>
		return [for (e in children(el, tags)) e];

	static function named(e:Element, tag:String):Bool
		return e.localName == tag && e.ns == Element.HTML;

	static function make(el:Element, tag:String):Element
		return el.ownerDocument.createElementNS(helder.engine.dom.Namespaces.HTML, tag);
}
