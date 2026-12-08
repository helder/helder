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
	static final WIDE_KEYWORDS = "initial inherit unset revert revert-layer".split(" ");

	public static function declarations(el:Element):Array<Declaration> {
		var text = el.getAttribute("style");
		if (text == null || text == "") return [];
		return parseList(text);
	}

	public static function parseList(text:String):Array<Declaration> {
		if (text == null || text == "") return [];
		CssResolver.rereads();
		var out:Array<Declaration> = [];
		for (raw in Css.declarations(text)) {
			for (d in expandRaw(raw, text)) put(out, d);
		}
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
		var rawLower = property.startsWith("--") ? property : Css.lower(property);
		if (rawLower == "page-break-before" || rawLower == "page-break-after") {
			var target = rawLower == "page-break-before" ? "break-before" : "break-after";
			var d = find(ds, target);
			if (d == null) return "";
			var v = d.value;
			if (v == "page") return "always";
			if (v == "auto" || v == "avoid" || v == "left" || v == "right" || WIDE_KEYWORDS.contains(v)) return v;
			return "";
		}
		if (rawLower == "page-break-inside") {
			var d = find(ds, "break-inside");
			if (d == null) return "";
			var v = d.value;
			if (v == "auto" || v == "avoid" || WIDE_KEYWORDS.contains(v)) return v;
			return "";
		}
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
		var rawLower = property.startsWith("--") ? property : Css.lower(property);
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
			var ser:String;
			if (StringTools.trim(value) == "") {
				ser = value;
			} else {
				var d = Css.declaration("--x:" + value);
				if (d == null || d.important) return false;
				ser = StringTools.trim(Css.serialize(d.value));
			}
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
		var d = Css.declaration(rawLower + ":" + value);
		if (d == null || d.important) return false;
		var expanded = expandRaw(new helder.core.css.CssDeclaration(d.name, d.value, p == "important", d.text, d.start, d.end));
		if (expanded.length == 0) return false;
		var changed = false;
		for (n in expanded) {
			var old = find(ds, n.name);
			var needsMove = old != null && mustMoveAfterLogicalConflict(ds, old, n.name);
			if (old != null && !needsMove && old.value == n.value && old.important == n.important && old.pending == n.pending && old.text == n.text) continue;
			if (old != null && !needsMove) {
				old.value = n.value;
				old.important = n.important;
				old.pending = n.pending;
				old.text = n.text;
			} else {
				if (old != null) ds.remove(old);
				ds.push(n);
			}
			changed = true;
		}
		return changed;
	}

	static function mustMoveAfterLogicalConflict(ds:Array<Declaration>, old:Declaration, name:String):Bool {
		var grp = logicalGroup(name);
		if (grp == null) return false;
		var idx = ds.indexOf(old);
		if (idx < 0) return false;
		var logical = isLogicalProp(name);
		for (k in (idx + 1)...ds.length) {
			var other = ds[k].name;
			if (logicalGroup(other) == grp && isLogicalProp(other) != logical) return true;
		}
		return false;
	}

	static function isLogicalProp(prop:String):Bool {
		return prop.indexOf("-block") >= 0 || prop.indexOf("-inline") >= 0
			|| prop == "block-size" || prop == "inline-size"
			|| prop == "min-block-size" || prop == "min-inline-size"
			|| prop == "max-block-size" || prop == "max-inline-size"
			|| prop == "inset-block" || prop == "inset-inline"
			|| prop.startsWith("inset-block-") || prop.startsWith("inset-inline-");
	}

	static function expandRaw(raw:helder.core.css.CssDeclaration, ?source:String):Array<Declaration> {
		var name = raw.name;
		if (name == "--") return [];
		if (name.startsWith("--")) {
			var ser = Css.serialize(raw.value);
			if (StringTools.trim(ser) == "") {
				// Preserve whitespace-only custom property value (" ")
				var hasWs = ser.length > 0;
				if (!hasWs && source != null && raw.start >= 0 && raw.start < source.length) {
					var p = raw.start;
					while (p < source.length) {
						var c = StringTools.fastCodeAt(source, p);
						if (c == '\\'.code) { p += 2; continue; }
						if (c == ':'.code) { p++; break; }
						p++;
					}
					if (p < source.length) {
						var c = StringTools.fastCodeAt(source, p);
						if (c == ' '.code || c == '\t'.code || c == '\n'.code || c == '\r'.code || c == 0x0C) hasWs = true;
					}
				}
				if (hasWs) ser = " ";
			} else {
				ser = StringTools.trim(ser);
			}
			return [{name: name, value: ser, important: raw.important}];
		}
		var lower = Css.lower(name);
		if (lower == "page-break-before" || lower == "page-break-after") {
			var target = lower == "page-break-before" ? "break-before" : "break-after";
			var v = Css.lower(StringTools.trim(Css.serialize(raw.value)));
			if (v == "always") v = "page";
			if (v == "auto" || v == "page" || v == "avoid" || v == "left" || v == "right" || WIDE_KEYWORDS.contains(v)) {
				return [{name: target, value: v, important: raw.important}];
			}
			return [];
		}
		if (lower == "page-break-inside") {
			var v = Css.lower(StringTools.trim(Css.serialize(raw.value)));
			if (v == "auto" || v == "avoid" || WIDE_KEYWORDS.contains(v)) {
				return [{name: "break-inside", value: v, important: raw.important}];
			}
			return [];
		}
		if (lower == "scroll-behavior") {
			var v = Css.lower(StringTools.trim(Css.serialize(raw.value)));
			if (v == "auto" || v == "smooth" || WIDE_KEYWORDS.contains(v)) {
				return [{name: "scroll-behavior", value: v, important: raw.important}];
			}
			return [];
		}
		if (lower == "outline-color") {
			var v = Css.lower(StringTools.trim(Css.serialize(raw.value)));
			if (v == "invert") {
				return [{name: "outline-color", value: "invert", important: raw.important}];
			}
		}
		var declared = CssSheet.declared(raw);
		if (declared.length == 0) return [];
		var hasAttrFn = false;
		var hasVarFn = false;
		var hasQuotedRevertRule = false;
		var singleIntStr:Null<String> = null;
		var solidCount = 0;
		for (v in raw.value) {
			switch v {
				case Token(_.kind => Whitespace):
				case Function(fn, _, _, _):
					solidCount += 2;
					var lfn = Css.lower(fn);
					if (lfn == "attr") hasAttrFn = true;
					else if (lfn == "var") hasVarFn = true;
				case Token(_.kind => Str(s)):
					solidCount += 2;
					if (lower == "font-family" && Css.lower(s) == "revert-rule") hasQuotedRevertRule = true;
				case Token(_.kind => Number(_, true, numText)):
					solidCount++;
					if (solidCount == 1) singleIntStr = numText;
				case _:
					solidCount += 2;
			}
		}
		if (solidCount != 1) singleIntStr = null;
		var out:Array<Declaration> = [];
		for (c in declared) {
			if (c.property.startsWith("-helder-") || c.property.startsWith("page-break-")) continue;
			var d = of(c);
			if (hasAttrFn && d.name == "content" && d.pending == null) {
				d.value = serializePreservingAttr(raw.value);
			} else if (hasVarFn) {
				var rawSer = StringTools.trim(Css.serialize(raw.value));
				if (d.pending != null) d.text = rawSer else d.value = rawSer;
			} else if (hasQuotedRevertRule && d.name == "font-family" && d.value == "revert-rule") {
				d.value = '"revert-rule"';
			} else if (singleIntStr != null && (d.value.indexOf("e") >= 0 || d.value.indexOf("E") >= 0)) {
				d.value = canonicalIntegerText(singleIntStr);
			}
			out.push(d);
		}
		return out;
	}

	static function canonicalIntegerText(s:String):String {
		var neg = false;
		var i = 0;
		if (s.length > 0 && s.charCodeAt(0) == '-'.code) { neg = true; i = 1; }
		else if (s.length > 0 && s.charCodeAt(0) == '+'.code) i = 1;
		while (i < s.length - 1 && s.charCodeAt(i) == '0'.code) i++;
		var digits = s.substr(i);
		return (neg && digits != "0" ? "-" : "") + digits;
	}

	static function serializePreservingAttr(vals:Array<helder.core.css.CssValue>):String {
		var parts:Array<String> = [];
		for (v in vals) {
			switch v {
				case Token(_.kind => Whitespace):
				case Function(fn, args, _, _) if (Css.lower(fn) == "attr"):
					parts.push("attr(" + Css.serialize(args) + ")");
				case _:
					parts.push(StringTools.trim(Css.serialize([v])));
			}
		}
		return parts.join(" ");
	}

	// removeProperty: its value before, the declarations it names (a shorthand's longhands) gone
	public static function removeProperty(el:Element, property:String):String {
		var ds = declarations(el);
		var res = removeOn(ds, property);
		if (res.changed) write(el, ds);
		return res.old;
	}

	public static function removeOn(ds:Array<Declaration>, property:String):CssRemoved {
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
		if (!prop.startsWith("border-image")) {
			if (prop == "border-width" || (prop.startsWith("border-") && prop.endsWith("-width"))) return "border-width";
			if (prop == "border-style" || (prop.startsWith("border-") && prop.endsWith("-style"))) return "border-style";
			if (prop == "border-color" || (prop.startsWith("border-") && prop.endsWith("-color"))) return "border-color";
			if (prop == "border-radius" || (prop.startsWith("border-") && prop.endsWith("-radius"))) return "border-radius";
		}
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
			if (value == "") return outName + ":" + (important ? " !important" : "") + ";";
			if (StringTools.trim(value) == "") return outName + ":" + value + (important ? "!important" : "") + ";";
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
		if (name == "scroll-behavior") return "scroll-behavior";
		if (name == "page-break-before") return "break-before";
		if (name == "page-break-after") return "break-after";
		if (name == "page-break-inside") return "break-inside";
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
		if (allLonghandsCache == null) {
			var raw = CssShorthands.longhands("all");
			allLonghandsCache = [for (l in raw) if (!l.startsWith("-helder-") && !l.startsWith("page-break-")) l];
		}
		return allLonghandsCache;
	}

	static function shorthands(longhand:String):Array<String> {
		if (shorthandsOf == null) {
			var m = new Map<String, Array<String>>();
			for (p in CssTable.properties) if (p.longhands.length > 0 && p.alias == null && CssShorthands.isShorthand(p.name)) for (l in CssShorthands.longhands(p.name)) {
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

@:structInit
class Declaration {
	public var name:String;
	public var value:String;
	public var important:Bool;
	public var pending:Null<String> = null;
	public var text:Null<String> = null;
}

@:structInit class CssRemoved {
	public var old:String;
	public var changed:Bool;
}
