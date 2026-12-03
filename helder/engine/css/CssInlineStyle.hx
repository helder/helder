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
	static var allLonghandsCache:Null<Array<String>> = null;
	static final WIDE_KEYWORDS = ["initial", "inherit", "unset", "revert", "revert-layer"];

	public static function declarations(el:Element):Array<Declaration> {
		var text = el.getAttribute("style");
		if (text == null || text == "") return [];
		return parseList(text);
	}

	public static function parseList(text:String):Array<Declaration> {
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

	public static function getPropertyValue(el:Element, property:String):String
		return getFrom(declarations(el), property);

	public static function getFrom(ds:Array<Declaration>, property:String):String {
		var name = canonical(property);
		if (name == null) return "";
		if (name == "all") {
			var longs = allLonghands();
			if (ds.length < longs.length) return "";
			var first:Null<Declaration> = null;
			for (l in longs) {
				var d = find(ds, l);
				if (d == null || d.pending != null) return "";
				if (first == null) {
					if (!WIDE_KEYWORDS.contains(d.value)) return "";
					first = d;
				} else if (d.value != first.value || d.important != first.important) {
					return "";
				}
			}
			return first == null ? "" : first.value;
		}
		if (CssShorthands.isShorthand(name)) {
			var texts = new Map<String, String>(), first:Null<Declaration> = null;
			var allSameWide = true;
			for (l in CssShorthands.longhands(name)) {
				var d = find(ds, l);
				if (d == null) return "";
				if (first != null && (first.important != d.important || first.pending != d.pending || first.text != d.text)) return "";
				if (first == null) {
					first = d;
					if (!WIDE_KEYWORDS.contains(d.value)) allSameWide = false;
				} else if (allSameWide && d.value != first.value) {
					allSameWide = false;
				}
				texts.set(l, d.value);
			}
			if (first != null && first.pending != null) return first.pending == name ? first.text : "";
			if (first != null && allSameWide) return first.value;
			return CssShorthands.serialize(name, texts, false);
		}
		var d = find(ds, name);
		return d == null ? "" : d.value;
	}

	public static function getPropertyPriority(el:Element, property:String):String
		return priorityFrom(declarations(el), property);

	public static function priorityFrom(ds:Array<Declaration>, property:String):String {
		var name = canonical(property);
		if (name == null) return "";
		var names = name == "all" ? allLonghands() : (CssShorthands.isShorthand(name) ? CssShorthands.longhands(name) : [name]);
		if (names.length == 0) return "";
		for (n in names) {
			var d = find(ds, n);
			if (d == null || !d.important) return "";
		}
		return "important";
	}

	// setProperty: an empty value removes it; a priority other than "" or "important", a property not
	// supported or a value it doesn't take: nothing done
	public static function setProperty(el:Element, property:String, value:String, priority = "") {
		var ds = declarations(el);
		if (setOn(ds, property, value, priority)) write(el, ds);
	}

	// Returns true if ds was modified.
	public static function setOn(ds:Array<Declaration>, property:String, value:String, priority = "", allowImportant = true):Bool {
		var name = canonical(property);
		if (name == null) return false;
		if (value == "") {
			return removeOn(ds, property).changed;
		}
		var p = Css.lower(priority);
		if (p != "" && p != "important") return false;
		if (!allowImportant && p == "important") return false;
		if (name.startsWith("--")) {
			// Parse value independently so arbitrary custom property names (e.g. --a;b, --\) work
			var d = Css.declaration("--x:" + value);
			if (d == null || d.important) return false;
			var ser = StringTools.trim(value) == "" ? value : StringTools.trim(Css.serialize(d.value));
			var imp = p == "important";
			var old = find(ds, name);
			if (old != null && old.value == ser && old.important == imp && old.pending == null) return false;
			if (old != null) {
				old.value = ser;
				old.important = imp;
				old.pending = null;
				old.text = null;
			} else {
				ds.push({name: name, value: ser, important: imp});
			}
			return true;
		}
		var d = Css.declaration(name + ":" + value);
		if (d == null || d.important) return false;
		var set = CssSheet.declared(new helder.core.css.CssDeclaration(d.name, d.value, p == "important", d.text, d.start, d.end));
		if (set.length == 0) return false;
		var changed = false;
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
		return changed;
	}

	// removeProperty: its value before, the declarations it names (a shorthand's longhands) gone
	public static function removeProperty(el:Element, property:String):String {
		var ds = declarations(el);
		var res = removeOn(ds, property);
		if (res.changed) write(el, ds);
		return res.old;
	}

	public static function removeOn(ds:Array<Declaration>, property:String):{old:String, changed:Bool} {
		var name = canonical(property) ?? Css.lower(property);
		var value = getFrom(ds, property);
		var names = name == "all" ? allLonghands() : (CssShorthands.isShorthand(name) ? CssShorthands.longhands(name) : [name]);
		var removeSet = new Map<String, Bool>();
		for (n in names) removeSet.set(n, true);
		var kept = ds.filter(d -> !removeSet.exists(d.name));
		if (kept.length == ds.length) return {old: value, changed: false};
		ds.resize(0);
		for (d in kept) ds.push(d);
		return {old: value, changed: true};
	}

	// cssText: the block serialized (CSSOM 6.7.2: longhands as a shorthand where they all are, of one priority)
	public static function cssText(el:Element):String
		return serialize(declarations(el));

	// cssText set: the block from the text's declarations alone, written back as it serializes
	public static function setCssText(el:Element, text:String) {
		var ds = parseList(text);
		write(el, ds);
	}

	public static function serialize(ds:Array<Declaration>):String {
		var out = [], done = new Map<String, Bool>();
		var indexOf = new Map<String, Int>();
		for (i in 0...ds.length) indexOf.set(ds[i].name, i);

		// Check if "all: <wide-keyword>" can replace all its longhands at the position of the first all-longhand
		var allLongs = allLonghands();
		var allSet:Null<Map<String, Bool>> = null;
		var allVal:Null<String> = null;
		var allImp = false;
		if (ds.length >= allLongs.length) {
			var first:Null<Declaration> = null;
			var allMatch = true;
			for (l in allLongs) {
				var x = find(ds, l);
				if (x == null || x.pending != null) { allMatch = false; break; }
				if (first == null) {
					if (!WIDE_KEYWORDS.contains(x.value)) { allMatch = false; break; }
					first = x;
				} else if (x.value != first.value || x.important != first.important) {
					allMatch = false;
					break;
				}
			}
			if (allMatch && first != null) {
				allSet = new Map<String, Bool>();
				for (l in allLongs) allSet.set(l, true);
				var bs = find(ds, "box-shadow");
				if (bs != null && bs.pending == null && bs.value == first.value && bs.important == first.important)
					allSet.set("box-shadow", true);
				allVal = first.value;
				allImp = first.important;
			}
		}

		for (d in ds) {
			if (done.exists(d.name)) continue;
			if (allSet != null && allSet.exists(d.name)) {
				out.push(declaration("all", allVal, allImp));
				for (l => _ in allSet) done.set(l, true);
				continue;
			}
			for (s in shorthands(d.name)) {
				var texts = new Map<String, String>(), longs = CssShorthands.longhands(s), ok = true;
				var allSameWide = WIDE_KEYWORDS.contains(d.value);
				var minIdx = ds.length, maxIdx = -1;
				var longSet = new Map<String, Bool>();
				for (l in longs) {
					var x = find(ds, l);
					if (x == null || done.exists(l) || x.important != d.important || x.pending != d.pending || x.text != d.text) {
						ok = false;
						break;
					}
					var idx = indexOf.get(l);
					if (idx < minIdx) minIdx = idx;
					if (idx > maxIdx) maxIdx = idx;
					longSet.set(l, true);
					if (allSameWide && x.value != d.value) allSameWide = false;
					texts.set(l, x.value);
				}
				if (!ok || d.pending != null && d.pending != s) continue;
				// CSSOM §6.7.2: do not serialize shorthand if an interleaved declaration in the same logical property group sits between its longhands
				var sGroup = logicalGroup(s);
				if (sGroup != null && minIdx < maxIdx) {
					var blocked = false;
					for (k in (minIdx + 1)...maxIdx) {
						var mid = ds[k].name;
						if (!longSet.exists(mid) && logicalGroup(mid) == sGroup) {
							blocked = true;
							break;
						}
					}
					if (blocked) continue;
				}
				var v = d.pending != null ? d.text : (allSameWide ? d.value : CssShorthands.serialize(s, texts, false));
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

	static function logicalGroup(prop:String):Null<String> {
		if (prop == "margin" || prop.startsWith("margin-")) return "margin";
		if (prop == "padding" || prop.startsWith("padding-")) return "padding";
		if (prop == "inset" || prop.startsWith("inset-") || prop == "top" || prop == "right" || prop == "bottom" || prop == "left") return "inset";
		if (prop == "width" || prop == "height" || prop == "inline-size" || prop == "block-size") return "size";
		if (prop == "min-width" || prop == "min-height" || prop == "min-inline-size" || prop == "min-block-size") return "min-size";
		if (prop == "max-width" || prop == "max-height" || prop == "max-inline-size" || prop == "max-block-size") return "max-size";
		if (prop.startsWith("scroll-margin")) return "scroll-margin";
		if (prop.startsWith("scroll-padding")) return "scroll-padding";
		if (prop == "border-width" || (prop.startsWith("border-") && prop.endsWith("-width"))) return "border-width";
		if (prop == "border-style" || (prop.startsWith("border-") && prop.endsWith("-style"))) return "border-style";
		if (prop == "border-color" || (prop.startsWith("border-") && prop.endsWith("-color"))) return "border-color";
		if (prop == "border-radius" || (prop.startsWith("border-") && prop.endsWith("-radius"))) return "border-radius";
		if (prop == "overflow" || prop.startsWith("overflow-")) return "overflow";
		if (prop == "overscroll-behavior" || prop.startsWith("overscroll-behavior-")) return "overscroll-behavior";
		return null;
	}

	static function declaration(name:String, value:String, important:Bool):String {
		var outName = name;
		if (name.startsWith("--")) {
			var b = new StringBuf();
			helder.core.css.Serializer.ident(b, name);
			outName = b.toString();
		}
		return outName + ": " + value + (important ? " !important" : "") + ";";
	}

	// (the block written back as the style attribute: CSSOM's update style attribute)
	static function write(el:Element, ds:Array<Declaration>)
		el.setAttribute("style", serialize(ds));

	// (a property's name as the block keeps it: a custom one as given, else lowercased, a legacy alias its property's; null: not supported)
	public static function canonical(property:String):Null<String> {
		if (property.startsWith("--")) return property;
		var name = Css.lower(property);
		if (name == "all") return "all";
		var p = CssGrammars.property(name);
		if (p == null) return null;
		return p.alias ?? name;
	}

	// (a longhand of a shorthand with var(): no value of its own, the shorthand's text kept, CSSOM's
	// pending-substitution value)
	public static function of(d:CssDeclared):Declaration {
		if (d.shorthand != null) return {name: d.property, value: "", important: d.important, pending: d.shorthand, text: CssValues.serialize(d.property, d.value)};
		var v = CssValues.serialize(d.property, d.value);
		return {name: d.property, value: d.property.startsWith("--") ? (StringTools.trim(v) == "" && v.length > 0 ? v : StringTools.trim(v)) : v, important: d.important};
	}

	// (a declaration appended, replacing one of its name: an important one kept against one that is not)
	public static function put(ds:Array<Declaration>, d:Declaration) {
		var old = find(ds, d.name);
		if (old != null) {
			if (old.important && !d.important) return;
			ds.remove(old);
		}
		ds.push(d);
	}

	public static function find(ds:Array<Declaration>, name:String):Null<Declaration> {
		for (d in ds) if (d.name == name) return d;
		return null;
	}

	static function allLonghands():Array<String> {
		if (allLonghandsCache == null) allLonghandsCache = CssShorthands.longhands("all");
		return allLonghandsCache;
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
