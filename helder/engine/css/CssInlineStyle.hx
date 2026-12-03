package helder.engine.css;

import helder.core.css.Css;
import helder.engine.css.CssSheet.CssDeclared;
import helder.engine.dom.Element;

using StringTools;

// An element's inline style as CSSOM's declaration block (CSSOM 6.6): its
// style attribute read through the engine's parser (CssSheet.attribute,
// the cascade's), a declaration a longhand or a custom property, each
// once; a change written back to the attribute as the block serializes
// (CSSOM's "update style attribute"), so the attribute and the block are
// one. getPropertyValue, setProperty, removeProperty, cssText, the
// declarations in order (length, item) and a property's priority.
class CssInlineStyle {
	// (a longhand's shorthands, those of the most longhands first: cssText's preferred order)
	static var shorthandsOf:Null<Map<String, Array<String>>> = null;

	public static function declarations(el:Element):Array<Declaration> {
		var text = el.getAttribute("style");
		if (text == null || text == "") return [];
		var out:Array<Declaration> = [];
		for (d in CssSheet.attribute(text)) put(out, of(d));
		return out;
	}

	public static function length(el:Element):Int
		return declarations(el).length;

	public static function item(el:Element, i:Int):String {
		var ds = declarations(el);
		return i >= 0 && i < ds.length ? ds[i].name : "";
	}

	public static function getPropertyValue(el:Element, property:String):String {
		var name = canonical(property);
		if (name == null) return "";
		var ds = declarations(el);
		if (CssShorthands.isShorthand(name)) {
			var texts = new Map<String, String>(), first:Null<Declaration> = null;
			for (l in CssShorthands.longhands(name)) {
				var d = find(ds, l);
				if (d == null) return "";
				if (first != null && (first.important != d.important || first.pending != d.pending || first.text != d.text)) return "";
				if (first == null) first = d;
				texts.set(l, d.value);
			}
			if (first != null && first.pending != null) return first.pending == name ? first.text : "";
			return CssShorthands.serialize(name, texts, false);
		}
		var d = find(ds, name);
		return d == null ? "" : d.value;
	}

	public static function getPropertyPriority(el:Element, property:String):String {
		var name = canonical(property);
		if (name == null) return "";
		var ds = declarations(el);
		var names = CssShorthands.isShorthand(name) ? CssShorthands.longhands(name) : [name];
		for (n in names) {
			var d = find(ds, n);
			if (d == null || !d.important) return "";
		}
		return "important";
	}

	// setProperty: an empty value removes it; a priority other than "" or "important", a property not
	// supported or a value it doesn't take: nothing done
	public static function setProperty(el:Element, property:String, value:String, priority = "") {
		var name = canonical(property);
		if (name == null) return;
		if (value == "") {
			removeProperty(el, property);
			return;
		}
		var p = priority.toLowerCase();
		if (p != "" && p != "important") return;
		var d = Css.declaration(name + ":" + value);
		if (d == null || d.important) return;
		var set = CssSheet.declared(new helder.core.css.CssDeclaration(d.name, d.value, p == "important", d.text, d.start, d.end));
		if (set.length == 0) return;
		var ds = declarations(el), changed = false;
		for (c in set) {
			var n = of(c), old = find(ds, n.name);
			if (old != null && old.value == n.value && old.important == n.important && old.pending == n.pending && old.text == n.text) continue;
			if (old != null) {
				old.value = n.value;
				old.important = n.important;
				old.pending = n.pending;
				old.text = n.text;
			} else ds.push(n);
			changed = true;
		}
		if (changed) write(el, ds);
	}

	// removeProperty: its value before, the declarations it names (a shorthand's longhands) gone
	public static function removeProperty(el:Element, property:String):String {
		var name = canonical(property) ?? Css.lower(property);
		var value = getPropertyValue(el, property);
		var ds = declarations(el);
		var names = CssShorthands.isShorthand(name) ? CssShorthands.longhands(name) : [name];
		var kept = ds.filter(d -> !names.contains(d.name));
		if (kept.length != ds.length) write(el, kept);
		return value;
	}

	// cssText: the block serialized (CSSOM 6.7.2: longhands as a shorthand where they all are, of one priority)
	public static function cssText(el:Element):String
		return serialize(declarations(el));

	// cssText set: the block from the text's declarations alone, written back as it serializes
	public static function setCssText(el:Element, text:String) {
		var ds:Array<Declaration> = [];
		for (d in CssSheet.attribute(text)) put(ds, of(d));
		write(el, ds);
	}

	public static function serialize(ds:Array<Declaration>):String {
		var out = [], done = new Map<String, Bool>();
		for (d in ds) {
			if (done.exists(d.name)) continue;
			for (s in shorthands(d.name)) {
				var texts = new Map<String, String>(), longs = CssShorthands.longhands(s), ok = true;
				for (l in longs) {
					var x = find(ds, l);
					if (x == null || done.exists(l) || x.important != d.important || x.pending != d.pending || x.text != d.text) {
						ok = false;
						break;
					}
					texts.set(l, x.value);
				}
				if (!ok || d.pending != null && d.pending != s) continue;
				var v = d.pending != null ? d.text : CssShorthands.serialize(s, texts, false);
				if (v == "") continue;
				out.push(declaration(s, v, d.important));
				for (l in longs) done.set(l, true);
				break;
			}
			if (done.exists(d.name)) continue;
			out.push(declaration(d.name, d.value, d.important));
			done.set(d.name, true);
		}
		return out.join(" ");
	}

	static function declaration(name:String, value:String, important:Bool):String
		return name + ": " + value + (important ? " !important" : "") + ";";

	// (the block written back as the style attribute: CSSOM's update style attribute)
	static function write(el:Element, ds:Array<Declaration>)
		el.setAttribute("style", serialize(ds));

	// (a property's name as the block keeps it: a custom one as given, else lowercased, a legacy alias its property's; null: not supported)
	static function canonical(property:String):Null<String> {
		if (property.startsWith("--")) return property;
		var name = Css.lower(property);
		var p = CssGrammars.property(name);
		if (p == null) return null;
		return p.alias ?? name;
	}

	// (a longhand of a shorthand with var(): no value of its own, the shorthand's text kept, CSSOM's
	// pending-substitution value)
	static function of(d:CssDeclared):Declaration {
		if (d.shorthand != null) return {name: d.property, value: "", important: d.important, pending: d.shorthand, text: CssValues.serialize(d.property, d.value)};
		var v = CssValues.serialize(d.property, d.value);
		return {name: d.property, value: d.property.startsWith("--") ? StringTools.trim(v) : v, important: d.important};
	}

	// (a declaration appended, replacing one of its name: an important one kept against one that is not)
	static function put(ds:Array<Declaration>, d:Declaration) {
		var old = find(ds, d.name);
		if (old != null) {
			if (old.important && !d.important) return;
			ds.remove(old);
		}
		ds.push(d);
	}

	static function find(ds:Array<Declaration>, name:String):Null<Declaration> {
		for (d in ds) if (d.name == name) return d;
		return null;
	}

	static function shorthands(longhand:String):Array<String> {
		if (shorthandsOf == null) {
			var m = new Map<String, Array<String>>();
			for (p in CssTable.properties) if (p.longhands.length > 0 && p.alias == null) for (l in CssShorthands.longhands(p.name)) {
				var list = m.get(l);
				if (list == null) m.set(l, list = []);
				list.push(p.name);
			}
			for (list in m) list.sort((a, b) -> CssShorthands.longhands(b).length - CssShorthands.longhands(a).length);
			shorthandsOf = m;
		}
		return shorthandsOf.get(longhand) ?? [];
	}
}

typedef Declaration = {name:String, value:String, important:Bool, ?pending:String, ?text:String}
