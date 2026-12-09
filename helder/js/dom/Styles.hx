package helder.js.dom;

import helder.engine.css.CssInlineStyle;
import helder.engine.css.CssOm;
import helder.engine.css.CssProperties;
import helder.engine.css.CssTable;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot.StyleSheetData;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a CSSStyleDeclaration's backing: getComputedStyle's read-only, an element's inline style, or a CSSOM rule's declaration block)
class Declaration {
	public final el:Null<Element>;

	public function new(el:Null<Element>)
		this.el = el;
}

class Computed extends Declaration {
	public final pseudo:Null<String>;
	public final validPseudo:Bool;

	public function new(el:Element, ?pseudo:String) {
		super(el);
		// CSSOM §6.8: if pseudoElt is not null, not empty, and does not start with ':', ignore it
		if (pseudo == null || pseudo == "" || pseudo.charCodeAt(0) != ":".code) {
			this.pseudo = null;
			this.validPseudo = true;
		} else {
			this.pseudo = pseudo;
			this.validPseudo = Styles.isValidPseudo(pseudo);
		}
	}
}

class Inline extends Declaration {
	public var cachedAttr:Null<String> = null;
	public var cachedAttrNode:Null<helder.engine.dom.Attr> = null;
	public var cachedDecls:Null<Dynamic> = null;
	public var hasCached = false;
}

class RuleDecl extends Declaration {
	public final block:Dynamic;

	public function new(block:Dynamic) {
		super(null);
		this.block = block;
	}
}

// (the inline block's members, dom.style's: set by its installer, so that getComputedStyle alone links none)
@:structInit
class Block {
	public var get:(Element, String) -> String;
	public var priority:(Element, String) -> String;
	public var set:(Element, String, String, String) -> Void;
	public var remove:(Element, String) -> String;
	public var text:Element->String;
	public var setText:(Element, String) -> Void;
	public var length:Element->Int;
	public var item:(Element, Int) -> String;
}

// (the inline block's cached per-element fast path, dom.style's: set by setupInline so Styles.setup() links no CSS parser)
@:structInit
class InlineBlock {
	public var get:(Inline, String) -> String;
	public var getHot:(Inline, String) -> String;
	public var priority:(Inline, String) -> String;
	public var set:(Inline, String, String, String) -> Void;
	public var setHot:(Inline, String, String) -> Void;
	public var remove:(Inline, String) -> String;
	public var text:Inline->String;
	public var setText:(Inline, String) -> Void;
	public var length:Inline->Int;
	public var item:(Inline, Int) -> String;
}

// (a CSSOM rule declaration block's members, dom.style's: kept behind a hook so Styles.setup() links no CSS parser)
@:structInit
class RuleBlock {
	public var get:(Dynamic, String) -> String;
	public var priority:(Dynamic, String) -> String;
	public var set:(Dynamic, String, String, String) -> Void;
	public var remove:(Dynamic, String) -> String;
	public var text:Dynamic->String;
	public var setText:(Dynamic, String) -> Void;
	public var length:Dynamic->Int;
	public var item:(Dynamic, Int) -> String;
	public var parentRule:Dynamic->Dynamic;
}

// CSSStyleDeclaration & CSSOM as a script sees them (CSSOM §2–§7, CSS Conditional 3,
// CSS Animations 1, Constructable Stylesheets):
// - Styles.setup() (dom.frames): read-only getComputedStyle CSSStyleDeclaration with zero CSS parser imports
// - Styles.setupInline() (dom.style): element inline styles, CSS.escape, CSS.supports,
//   StyleSheet, CSSStyleSheet (shared with Shadows), StyleSheetList, MediaList, CSSRuleList,
//   CSSRule hierarchy, document.styleSheets, shadowRoot.styleSheets, HTMLStyleElement.sheet.
@:access(helder.js.Builtins)
class Styles {
	static var made = false;
	static var inlineMade = false;
	static var declProto:Null<JsObject> = null;
	public static var block:Null<Block> = null;
	public static var inlineBlock:Null<InlineBlock> = null;
	public static var ruleBlock:Null<RuleBlock> = null;
	public static var customNamesHook:Null<(Element, Null<String>) -> Array<String>> = null;
	// (a document's images without a page: what their URLs are, decoded; null: none loaded)
	public static var image:Null<String->Null<helder.core.Bitmap>> = null;
	// (a stylesheet's text by its absolute URL, where no page loads them: <link>, @import)
	@:noCompletion public static var load:Null<String->Null<String>> = null;
	@:noCompletion public static var syncHostHook:Null<Document->Void> = null;
	@:noCompletion public static var fastComputedHook:Null<(Document, Element, String) -> Null<String>> = null;
	@:noCompletion public static var animateStyleHook:Null<(Document, helder.engine.css.CssStyles, Element, Null<String>, helder.engine.css.CssStyle) -> helder.engine.css.CssStyle> = null;
	@:noCompletion public static var hasAnimatedHook:Null<(Document, Element, Null<String>) -> Bool> = null;
	@:noCompletion public static var liveReuseCount = 0;
	public static final extraInlineZoom = new haxe.ds.ObjectMap<Element, String>();
	static var computedPropNames:Null<Array<String>> = null;

	static function computedProps():Array<String> {
		if (computedPropNames == null) {
			var list:Array<String> = [];
			for (i in 0...CssProperties.COUNT) {
				var n = CssProperties.name(cast i);
				if (!StringTools.startsWith(n, "-helder-")) list.push(n);
			}
			list.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
			computedPropNames = list;
		}
		return computedPropNames;
	}

	public static function setup() {
		if (made) return;
		made = true;
		var cs = iface("CSSStyleDeclaration", null);
		declProto = cs;
		op(cs, "getPropertyValue", 1, (t, a) -> get(self(t, Declaration), str(a[0])));
		op(cs, "getPropertyPriority", 1, (t, a) -> {
			var d = self(t, Declaration);
			return if (Std.isOfType(d, Inline)) (inlineBlock != null ? inlineBlock.priority(cast d, str(a[0])) : block.priority(d.el, str(a[0])))
				else if (Std.isOfType(d, RuleDecl)) ruleBlock.priority((cast d : RuleDecl).block, str(a[0]))
				else "";
		});
		op(cs, "setProperty", 2, (t, a) -> {
			var d = writable(t);
			var prop = str(a[0]), val = text(a[1]), prio = absent(arg(a, 2)) ? "" : text(a[2]);
			if (Std.isOfType(d, Inline)) {
				if (inlineBlock != null) inlineBlock.set(cast d, prop, val, prio)
				else block.set(d.el, prop, val, prio);
			} else ruleBlock.set((cast d : RuleDecl).block, prop, val, prio);
			return undef();
		});
		op(cs, "removeProperty", 1, (t, a) -> {
			var d = writable(t);
			return if (Std.isOfType(d, Inline)) (inlineBlock != null ? inlineBlock.remove(cast d, str(a[0])) : block.remove(d.el, str(a[0])))
				else ruleBlock.remove((cast d : RuleDecl).block, str(a[0]));
		});
		attr(cs, "cssText", t -> {
			var d = self(t, Declaration);
			return if (Std.isOfType(d, Inline)) (inlineBlock != null ? inlineBlock.text(cast d) : block.text(d.el))
				else if (Std.isOfType(d, RuleDecl)) ruleBlock.text((cast d : RuleDecl).block)
				else "";
		}, (t, v) -> {
			var d = writable(t);
			if (Std.isOfType(d, Inline)) {
				if (inlineBlock != null) inlineBlock.setText(cast d, text(v))
				else block.setText(d.el, text(v));
			} else ruleBlock.setText((cast d : RuleDecl).block, text(v));
		});
		attr(cs, "length", t -> int(length(self(t, Declaration))));
		op(cs, "item", 1, (t, a) -> item(self(t, Declaration), ulong(a[0])));
		attr(cs, "parentRule", t -> {
			var d = self(t, Declaration);
			return Std.isOfType(d, RuleDecl) ? ruleBlock.parentRule((cast d : RuleDecl).block) : null;
		});
		var names = new Map<String, Bool>();
		for (p in CssTable.properties) {
			var name = p.name;
			if (StringTools.startsWith(name, "-helder-")) continue;
			if (names.exists(name)) continue;
			names.set(name, true);
			var isHot = isHotStyleProp(name);
			if (isHot) {
				hotProperty(cs, camel(name), name);
				if (name.indexOf("-") >= 0) hotProperty(cs, name, name);
			} else {
				property(cs, camel(name), name);
				if (name.indexOf("-") >= 0) property(cs, name, name);
			}
			if (StringTools.startsWith(name, "-webkit-")) property(cs, camel(name.substr(1)), name);
		}
		for (alias in ("scroll-behavior zoom page-break-before page-break-after page-break-inside -webkit-transition"
			+ " -webkit-transition-property -webkit-transition-duration -webkit-transition-timing-function -webkit-transition-delay"
			+ " -webkit-transform -webkit-transform-origin -webkit-animation -webkit-animation-name -webkit-animation-duration"
			+ " -webkit-box-sizing -webkit-appearance -webkit-user-select -webkit-backdrop-filter -webkit-clip-path -webkit-mask"
			+ " -webkit-flex -webkit-order -webkit-align-items -webkit-justify-content word-wrap").split(" ")) {
			if (names.exists(alias)) continue;
			names.set(alias, true);
			property(cs, camel(alias), alias);
			if (alias.indexOf("-") >= 0) property(cs, alias, alias);
			if (StringTools.startsWith(alias, "-webkit-")) property(cs, camel(alias.substr(1)), alias);
		}
		property(cs, "cssFloat", "float");
		cs.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		Dom.indexed.push(x -> Std.isOfType(x, Declaration) ? {length: length(x), item: i -> (item(x, i) : Dynamic)} : null);
	}

	// an element's inline style + full CSSOM: dom.style's
	public static function setupInline() {
		setup();
		if (inlineMade) return;
		inlineMade = true;
		EditValues.color = v -> {
			var value = helder.core.css.Css.value(v), c = value == null ? null : helder.core.css.CssColors.parse(value);
			return c == null || c.keyword == "currentcolor" ? null : helder.core.css.CssColors.computed(c);
		};
		block = {
			get: (el, p) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var z = extraInlineZoom.get(el);
					if (z != null) return z;
				}
				return CssInlineStyle.getPropertyValue(el, p);
			},
			priority: CssInlineStyle.getPropertyPriority,
			set: (el, p, v, pr) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var t = StringTools.trim(v);
					if (t == "") {
						extraInlineZoom.remove(el);
					} else {
						extraInlineZoom.set(el, t);
					}
					if (el.ownerDocument != null) @:privateAccess el.ownerDocument.version++;
					return;
				}
				CssInlineStyle.setProperty(el, p, v, pr);
			},
			remove: (el, p) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var old = extraInlineZoom.get(el) ?? "";
					extraInlineZoom.remove(el);
					if (el.ownerDocument != null) @:privateAccess el.ownerDocument.version++;
					return old;
				}
				return CssInlineStyle.removeProperty(el, p);
			},
			text: CssInlineStyle.cssText,
			setText: (el, t) -> {
				extraInlineZoom.remove(el);
				CssInlineStyle.setCssText(el, t);
			},
			length: CssInlineStyle.length,
			item: CssInlineStyle.item
		};
		inline function readStyleAttr(d:Inline):Null<String> {
			var a = d.cachedAttrNode;
			if (a != null && a.ownerElement == d.el) return @:privateAccess a.data;
			d.cachedAttrNode = null;
			var raw = d.el.getAttribute("style");
			if (raw != null) d.cachedAttrNode = @:privateAccess d.el.byName("style");
			return raw;
		}
		inline function syncInline(d:Inline):Array<helder.engine.css.CssInlineStyle.Declaration> {
			var raw = readStyleAttr(d);
			if (d.hasCached && raw == d.cachedAttr) return cast d.cachedDecls;
			var allowed = helder.engine.dom.Policies.style(d.el, raw);
			var ds = (allowed == null || allowed == "") ? [] : CssInlineStyle.parseList(allowed);
			d.cachedAttr = raw;
			d.cachedDecls = ds;
			d.hasCached = true;
			return ds;
		}
		inline function isStandaloneLonghand(name:String):Bool {
			return switch name {
				case "transform" | "opacity" | "display" | "visibility" | "width" | "height" | "color": true;
				case _: false;
			};
		}
		function serializeInline(ds:Array<helder.engine.css.CssInlineStyle.Declaration>):String {
			var n = ds.length;
			if (n == 0) return "";
			if (n == 1) {
				var d0 = ds[0];
				if (d0.pending == null && !StringTools.startsWith(d0.name, "--"))
					return d0.name + ": " + d0.value + (d0.important ? " !important;" : ";");
			} else if (n <= 8) {
				var allSimple = true;
				for (i in 0...n) {
					var d = ds[i];
					if (d.pending != null || !isStandaloneLonghand(d.name)) {
						allSimple = false;
						break;
					}
				}
				if (allSimple) {
					if (n == 2) {
						var d0 = ds[0], d1 = ds[1];
						return d0.name + ": " + d0.value + (d0.important ? " !important; " : "; ")
							+ d1.name + ": " + d1.value + (d1.important ? " !important;" : ";");
					}
					var b = new StringBuf();
					for (i in 0...n) {
						if (i > 0) b.add(" ");
						var d = ds[i];
						b.add(d.name);
						b.add(": ");
						b.add(d.value);
						b.add(d.important ? " !important;" : ";");
					}
					return b.toString();
				}
			}
			return CssInlineStyle.serialize(ds);
		}
		inline function writeInline(d:Inline, ds:Array<helder.engine.css.CssInlineStyle.Declaration>) {
			var ser = serializeInline(ds);
			helder.engine.dom.Policies.trust(d.el, ser);
			d.cachedAttr = ser;
			d.cachedDecls = ds;
			d.hasCached = true;
			var a = d.cachedAttrNode;
			if (a != null && a.ownerElement == d.el) {
				@:privateAccess d.el.changeAttr(a, ser);
			} else {
				d.el.setAttribute("style", ser);
				d.cachedAttrNode = @:privateAccess d.el.byName("style");
			}
		}
		inlineBlock = {
			get: (d, p) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var z = extraInlineZoom.get(d.el);
					if (z != null) return z;
				}
				var raw = d.el.getAttribute("style");
				if (raw == null || raw == "") return "";
				return CssInlineStyle.getFrom(syncInline(d), p);
			},
			getHot: (d, p) -> {
				var raw = readStyleAttr(d);
				if (raw == null || raw == "") {
					d.cachedAttr = raw;
					d.cachedDecls = null;
					d.hasCached = false;
					return "";
				}
				var ds = syncInline(d);
				for (i in 0...ds.length) {
					var decl = ds[i];
					if (decl.name == p) return decl.value;
				}
				return "";
			},
			priority: (d, p) -> {
				var raw = d.el.getAttribute("style");
				if (raw == null || raw == "") return "";
				return CssInlineStyle.priorityFrom(syncInline(d), p);
			},
			set: (d, p, v, pr) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var t = StringTools.trim(v);
					if (t == "") extraInlineZoom.remove(d.el) else extraInlineZoom.set(d.el, t);
					if (d.el.ownerDocument != null) @:privateAccess d.el.ownerDocument.version++;
					return;
				}
				var ds = syncInline(d);
				if (CssInlineStyle.setOn(ds, p, v, pr)) writeInline(d, ds);
			},
			setHot: (d, p, v) -> {
				var ds = syncInline(d);
				if (v == "") {
					for (i in 0...ds.length) {
						if (ds[i].name == p) {
							ds.splice(i, 1);
							writeInline(d, ds);
							return;
						}
					}
					return;
				}
				var fastVal:Null<String> = null;
				var checkLogical = false;
				if (p == "transform") {
					fastVal = fastTransform(v);
				} else if (p == "opacity") {
					if (v == "0" || v == "1" || scanCanonNum(v, 0, v.length) == v.length) fastVal = v;
				} else if (p == "display") {
					switch v {
						case "none" | "block" | "inline" | "inline-block" | "flex" | "inline-flex" | "grid" | "inline-grid" | "contents" | "table" | "list-item" | "flow-root":
							fastVal = v;
						case _:
					}
				} else if (p == "visibility") {
					switch v {
						case "visible" | "hidden" | "collapse":
							fastVal = v;
						case _:
					}
				} else if (p == "width" || p == "height") {
					if (v == "auto" || v == "0px" || (v.length > 0 && StringTools.fastCodeAt(v, 0) != "-".code && scanCanonLenPct(v, 0, v.length, true) == v.length)) {
						fastVal = v;
						checkLogical = true;
					}
				} else if (p == "top" || p == "left") {
					if (v == "auto" || v == "0px" || scanCanonLenPct(v, 0, v.length, true) == v.length) {
						fastVal = v;
						checkLogical = true;
					}
				}
				if (fastVal != null) {
					var old:Null<helder.engine.css.CssInlineStyle.Declaration> = null;
					var oldIdx = -1;
					for (i in 0...ds.length) {
						if (ds[i].name == p) {
							old = ds[i];
							oldIdx = i;
							break;
						}
					}
					if (checkLogical && old != null && oldIdx < ds.length - 1 && hasTrailingLogical(ds, oldIdx)) {
						if (CssInlineStyle.setOn(ds, p, v, "")) writeInline(d, ds);
						return;
					}
					if (old != null) {
						if (old.value == fastVal && !old.important && old.pending == null) return;
						old.value = fastVal;
						old.important = false;
						old.pending = null;
						old.text = null;
					} else {
						ds.push({name: p, value: fastVal, important: false});
					}
					writeInline(d, ds);
					return;
				}
				if (CssInlineStyle.setOn(ds, p, v, "")) writeInline(d, ds);
			},
			remove: (d, p) -> {
				var lp = helder.core.css.Css.lower(p);
				if (lp == "zoom") {
					var old = extraInlineZoom.get(d.el) ?? "";
					extraInlineZoom.remove(d.el);
					if (d.el.ownerDocument != null) @:privateAccess d.el.ownerDocument.version++;
					return old;
				}
				var ds = syncInline(d);
				var res = CssInlineStyle.removeOn(ds, p);
				if (res.changed) writeInline(d, ds);
				return res.old;
			},
			text: d -> serializeInline(syncInline(d)),
			setText: (d, t) -> {
				extraInlineZoom.remove(d.el);
				var ds = (t == null || t == "") ? [] : CssInlineStyle.parseList(t);
				writeInline(d, ds);
			},
			length: d -> syncInline(d).length,
			item: (d, i) -> {
				var ds = syncInline(d);
				return i >= 0 && i < ds.length ? ds[i].name : "";
			}
		};
		ruleBlock = {
			get: (b, p) -> (cast b : CssOmDeclarationBlock).getPropertyValue(p),
			priority: (b, p) -> (cast b : CssOmDeclarationBlock).getPropertyPriority(p),
			set: (b, p, v, pr) -> (cast b : CssOmDeclarationBlock).setProperty(p, v, pr),
			remove: (b, p) -> (cast b : CssOmDeclarationBlock).removeProperty(p),
			text: b -> (cast b : CssOmDeclarationBlock).cssText(),
			setText: (b, t) -> (cast b : CssOmDeclarationBlock).setCssText(t),
			length: b -> (cast b : CssOmDeclarationBlock).length(),
			item: (b, i) -> (cast b : CssOmDeclarationBlock).item(i),
			parentRule: b -> wrapRule((cast b : CssOmDeclarationBlock).parentRule)
		};
		var styleGet = Builtins.native("get style", 0, (t, _, _) -> {
			if (Std.isOfType(t, JsDom)) {
				var o:JsDom = cast t;
				if (Std.isOfType(o.target, Element)) {
					var s = o.getOwn(KEY);
					if (s != null) return s;
					var d = new JsDom(declProto ?? proto("CSSStyleDeclaration"), new Inline(cast o.target), true);
					o.setOwn(KEY, d, Attr.HIDDEN);
					return d;
				}
			}
			return error("TypeError", "Illegal invocation");
		});
		var styleSet = Builtins.native("set style", 1, (t, a, _) -> {
			try {
				var el = self(t, Element);
				var s = text(arg(a, 0));
				var o:JsDom = cast t;
				var cached = o.getOwn(KEY);
				if (cached != null && Std.isOfType(cached, JsDom)) {
					var decl = (cast cached : JsDom).target;
					if (Std.isOfType(decl, Inline)) {
						inlineBlock.setText(cast decl, s);
						if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
						return undef();
					}
				}
				block.setText(el, s);
			} catch (e:DOMException) {
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return throw Bind.toError(e);
			}
			if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
			return undef();
		});
		var styleAcc = new Accessor(styleGet, styleSet);
		for (name in ["HTMLElement", "SVGElement", "MathMLElement"]) {
			var p = proto(name);
			if (p != null) p.setOwn("style", styleAcc, 0);
		}
		setupCssOm();
		HeadlessLayout.install();
		Animations.setup();
		Svgs.setup();
	}

	// ---- Full CSSOM setup (only reachable from setupInline / dom.style)

	static function setupCssOm() {
		helder.engine.css.CssCascade.styleOverride = CssOmSheet.overrideForStyle;
		// 1. Global CSS namespace (CSSOM §2.1 & CSS Conditional 3 §6.1)
		var cssNs = new JsObject(Builtins.ObjectProto);
		cssNs.setOwn(Symbols.toStringTag, "CSS", Attr.HIDDEN | Attr.READONLY);
		cssNs.setOwn("escape", Builtins.native("escape", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'escape' on 'CSS': 1 argument required, but only 0 present.");
			return CssOm.escape(str(a[0]));
		}), 0);
		cssNs.setOwn("supports", Builtins.native("supports", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'supports' on 'CSS': 1 argument required, but only 0 present.");
			if (a.length >= 2) return CssOm.supportsProperty(str(a[0]), str(a[1]));
			return CssOm.supportsCondition(str(a[0]));
		}), 0);
		Builtins.globals.set("CSS", cssNs);

		// 2. MediaList (CSSOM §4.1)
		var ml = iface("MediaList", null);
		attr(ml, "mediaText", t -> self(t, CssOmMediaList).getMediaText(), (t, v) -> self(t, CssOmMediaList).setMediaText(text(v)));
		attr(ml, "length", t -> int(self(t, CssOmMediaList).length()));
		op(ml, "item", 1, (t, a) -> self(t, CssOmMediaList).item(ulong(a[0])));
		op(ml, "appendMedium", 1, (t, a) -> {
			self(t, CssOmMediaList).appendMedium(str(a[0]));
			return undef();
		});
		op(ml, "deleteMedium", 1, (t, a) -> {
			self(t, CssOmMediaList).deleteMedium(str(a[0]));
			return undef();
		});
		op(ml, "toString", 0, (t, _) -> self(t, CssOmMediaList).getMediaText());
		ml.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		Dom.indexed.push(x -> Std.isOfType(x, CssOmMediaList) ? {
			length: (x : CssOmMediaList).length(),
			item: i -> {
				var v = (x : CssOmMediaList).item(i);
				return v == null ? undef() : (v : Dynamic);
			}
		} : null);

		// 3. StyleSheet & CSSStyleSheet (CSSOM §6.1, §6.2 & Constructable Stylesheets)
		var ss = iface("StyleSheet", null);
		attr(ss, "type", t -> {
			self(t, StyleSheetData);
			return "text/css";
		});
		attr(ss, "href", t -> {
			var s = asOmSheet(t);
			return s == null ? null : s.href;
		});
		attr(ss, "ownerNode", t -> {
			var s = asOmSheet(t);
			if (s == null || s.ownerNode == null) return null;
			if (!s.ownerNode.isConnected) {
				s.ownerNode = null;
				s.parentStyleSheet = null;
				s.ownerRule = null;
				return null;
			}
			return wrap(s.ownerNode);
		});
		attr(ss, "parentStyleSheet", t -> {
			var s = asOmSheet(t);
			if (s == null) return null;
			if (s.ownerNode != null && !s.ownerNode.isConnected) {
				s.ownerNode = null;
				s.parentStyleSheet = null;
				s.ownerRule = null;
				return null;
			}
			return s.parentStyleSheet != null ? wrapSheet(s.parentStyleSheet) : null;
		});
		attr(ss, "title", t -> {
			var s = asOmSheet(t);
			return s == null ? null : s.title;
		});
		attr(ss, "media", t -> wrapMedia(ensureOmSheet(t).mediaList), (t, v) -> ensureOmSheet(t).mediaList.setMediaText(text(v)));
		attr(ss, "disabled", t -> self(t, StyleSheetData).disabled, (t, v) -> self(t, StyleSheetData).setDisabled(bool(v)));

		var makeCssSheet = (a:Array<Dynamic>, nt:Dynamic) -> {
			var d = dict(arg(a, 0));
			var mediaStr = "";
			var disabled = false;
			var baseURL:Null<String> = null;
			if (d != null) {
				disabled = memberBool(d, "disabled");
				var m = member(d, "media");
				if (!absent(m) && m != null) {
					if (Std.isOfType(m, JsDom) && Std.isOfType((m : JsDom).target, CssOmMediaList))
						mediaStr = ((m : JsDom).target : CssOmMediaList).getMediaText()
					else
						mediaStr = str(m);
				}
				var b = member(d, "baseURL");
				if (!absent(b)) {
					var rawBase = b == null ? "null" : str(b);
					var docBase = Dom.document != null && Dom.document.url != null ? helder.core.url.Url.parse(Dom.document.url) : null;
					var parsed = helder.core.url.Url.parse(rawBase, docBase);
					if (parsed == null && rawBase.indexOf(":") < 0) {
						parsed = helder.core.url.Url.parse(rawBase, helder.core.url.Url.parse("http://localhost/"));
					}
					if (parsed == null)
						throw new DOMException("Failed to construct 'CSSStyleSheet': Invalid baseURL.", "NotAllowedError");
					baseURL = parsed.href();
				}
			}
			var data = new CssOmSheet(Dom.document, mediaStr, disabled, true, baseURL);
			var obj = new JsDom(protoFor(nt, "CSSStyleSheet"), data);
			Shadows.sheetWrappers.set(data, obj);
			return obj;
		};
		Shadows.sheetFactory = makeCssSheet;

		var css:JsObject;
		if (protos.exists("CSSStyleSheet")) {
			// Shadows.setup() ran before Styles.setupInline(): upgrade the existing CSSStyleSheet prototype
			css = proto("CSSStyleSheet");
			// Remove Shadows' string-returning 'media' and 'disabled' so StyleSheet.prototype's MediaList/[PutForwards] take effect
			css.removeOwn("media");
			css.removeOwn("disabled");
			css.reproto(ss);
			var ctor:JsObject = css.getOwn("constructor");
			if (ctor != null) ctor.reproto(Builtins.globals.get("StyleSheet"));
		} else {
			css = iface("CSSStyleSheet", "StyleSheet", 0, makeCssSheet);
		}
		attr(css, "ownerRule", t -> {
			var s = asOmSheet(t);
			if (s == null) return null;
			if (s.ownerNode != null && !s.ownerNode.isConnected) {
				s.ownerNode = null;
				s.parentStyleSheet = null;
				s.ownerRule = null;
				return null;
			}
			return s.ownerRule != null ? wrapRule(s.ownerRule) : null;
		});
		attr(css, "cssRules", t -> wrapRuleList(ensureOmSheet(t).ruleList));
		attr(css, "rules", t -> wrapRuleList(ensureOmSheet(t).ruleList));
		op(css, "insertRule", 1, (t, a) -> int(ensureOmSheet(t).insertRule(str(a[0]), absent(arg(a, 1)) ? 0 : ulong(a[1]))));
		op(css, "deleteRule", 1, (t, a) -> {
			ensureOmSheet(t).deleteRule(ulong(a[0]));
			return undef();
		});
		op(css, "addRule", 0, (t, a) -> {
			var sel = absent(arg(a, 0)) ? "undefined" : str(a[0]);
			var sty = absent(arg(a, 1)) ? "undefined" : str(a[1]);
			var s = ensureOmSheet(t);
			var idx = absent(arg(a, 2)) ? s.cssRules.length : ulong(a[2]);
			s.insertRule('$sel { $sty }', idx);
			return int(-1);
		});
		op(css, "removeRule", 0, (t, a) -> {
			ensureOmSheet(t).deleteRule(absent(arg(a, 0)) ? 0 : ulong(a[0]));
			return undef();
		});
		op(css, "replaceSync", 1, (t, a) -> {
			ensureOmSheet(t).replaceSyncOm(str(a[0]));
			return undef();
		});
		promiseOp(css, "replace", 1, (t, a) -> {
			ensureOmSheet(t).replaceSyncOm(str(a[0]));
			return t;
		});

		// 4. StyleSheetList (CSSOM §6.3)
		var ssl = iface("StyleSheetList", null);
		attr(ssl, "length", t -> int(self(t, CssOmStyleSheetList).sheets().length));
		op(ssl, "item", 1, (t, a) -> {
			var list = self(t, CssOmStyleSheetList).sheets();
			var i = ulong(a[0]);
			return i >= 0 && i < list.length ? wrapSheet(list[i]) : null;
		});
		ssl.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		Dom.indexed.push(x -> Std.isOfType(x, CssOmStyleSheetList) ? {
			length: (x : CssOmStyleSheetList).sheets().length,
			item: i -> {
				var list = (x : CssOmStyleSheetList).sheets();
				return i >= 0 && i < list.length ? wrapSheet(list[i]) : undef();
			}
		} : null);

		// 5. CSSRuleList (CSSOM §6.4.3)
		var rl = iface("CSSRuleList", null);
		attr(rl, "length", t -> int(self(t, CssOmRuleList).rules.length));
		op(rl, "item", 1, (t, a) -> {
			var rules = self(t, CssOmRuleList).rules;
			var i = ulong(a[0]);
			return i >= 0 && i < rules.length ? wrapRule(rules[i]) : null;
		});
		rl.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		Dom.indexed.push(x -> Std.isOfType(x, CssOmRuleList) ? {
			length: (x : CssOmRuleList).rules.length,
			item: i -> {
				var rules = (x : CssOmRuleList).rules;
				return i >= 0 && i < rules.length ? wrapRule(rules[i]) : undef();
			}
		} : null);

		// 5b. CSSPageDescriptors & CSSFontFaceDescriptors (subclasses of CSSStyleDeclaration)
		var pd = iface("CSSPageDescriptors", "CSSStyleDeclaration");
		for (name in "margin margin-top margin-right margin-bottom margin-left size page-orientation".split(" ")) {
			property(pd, camel(name), name);
			if (name.indexOf("-") >= 0) property(pd, name, name);
		}
		var ffd = iface("CSSFontFaceDescriptors", "CSSStyleDeclaration");
		for (name in ("src font-family font-style font-weight font-stretch font-width font-variant font-feature-settings"
			+ " font-variation-settings unicode-range font-display ascent-override descent-override line-gap-override size-adjust").split(" ")) {
			property(ffd, camel(name), name);
			if (name.indexOf("-") >= 0) property(ffd, name, name);
		}

		// 6. CSSRule & subclasses (CSSOM §6.4.4, CSS Conditional 3, CSS Animations 1, CSS Cascade 5, CSS Fonts 4)
		var rule = iface("CSSRule", null);
		constant(rule, "STYLE_RULE", CssOmRule.STYLE_RULE);
		constant(rule, "CHARSET_RULE", CssOmRule.CHARSET_RULE);
		constant(rule, "IMPORT_RULE", CssOmRule.IMPORT_RULE);
		constant(rule, "MEDIA_RULE", CssOmRule.MEDIA_RULE);
		constant(rule, "FONT_FACE_RULE", CssOmRule.FONT_FACE_RULE);
		constant(rule, "PAGE_RULE", CssOmRule.PAGE_RULE);
		constant(rule, "KEYFRAMES_RULE", CssOmRule.KEYFRAMES_RULE);
		constant(rule, "KEYFRAME_RULE", CssOmRule.KEYFRAME_RULE);
		constant(rule, "NAMESPACE_RULE", CssOmRule.NAMESPACE_RULE);
		constant(rule, "COUNTER_STYLE_RULE", CssOmRule.COUNTER_STYLE_RULE);
		constant(rule, "SUPPORTS_RULE", CssOmRule.SUPPORTS_RULE);
		constant(rule, "FONT_FEATURE_VALUES_RULE", CssOmRule.FONT_FEATURE_VALUES_RULE);
		attr(rule, "type", t -> int(self(t, CssOmRule).type));
		attr(rule, "cssText", t -> self(t, CssOmRule).cssText(), (t, _) -> {
			self(t, CssOmRule);
		});
		attr(rule, "parentRule", t -> wrapRule(self(t, CssOmRule).parentRule));
		attr(rule, "parentStyleSheet", t -> wrapSheet(self(t, CssOmRule).parentStyleSheet));

		var gr = iface("CSSGroupingRule", "CSSRule");
		attr(gr, "cssRules", t -> wrapRuleList(self(t, CssOmGroupingRule).ruleList));
		op(gr, "insertRule", 1, (t, a) -> int(self(t, CssOmGroupingRule).insertRule(str(a[0]), absent(arg(a, 1)) ? 0 : ulong(a[1]))));
		op(gr, "deleteRule", 1, (t, a) -> {
			self(t, CssOmGroupingRule).deleteRule(ulong(a[0]));
			return undef();
		});

		var sr = iface("CSSStyleRule", "CSSGroupingRule");
		attr(sr, "selectorText", t -> self(t, CssOmStyleRule).selectorText, (t, v) -> self(t, CssOmStyleRule).setSelectorText(str(v)));
		attr(sr, "style", t -> wrapRuleDecl(self(t, CssOmStyleRule).style), (t, v) -> self(t, CssOmStyleRule).style.setCssText(text(v)));

		var nd = iface("CSSNestedDeclarations", "CSSRule");
		attr(nd, "style", t -> wrapRuleDecl(self(t, CssOmNestedDeclarations).style), (t, v) -> self(t, CssOmNestedDeclarations).style.setCssText(text(v)));

		var cr = iface("CSSConditionRule", "CSSGroupingRule");
		attr(cr, "conditionText", t -> self(t, CssOmConditionRule).getConditionText(), (t, _) -> {
			self(t, CssOmConditionRule);
		});

		var mr = iface("CSSMediaRule", "CSSConditionRule");
		attr(mr, "media", t -> wrapMedia(self(t, CssOmMediaRule).media), (t, v) -> self(t, CssOmMediaRule).media.setMediaText(text(v)));

		iface("CSSSupportsRule", "CSSConditionRule");

		var ir = iface("CSSImportRule", "CSSRule");
		attr(ir, "href", t -> self(t, CssOmImportRule).href);
		attr(ir, "media", t -> wrapMedia(self(t, CssOmImportRule).media), (t, v) -> self(t, CssOmImportRule).media.setMediaText(text(v)));
		attr(ir, "styleSheet", t -> wrapSheet(self(t, CssOmImportRule).styleSheet));
		attr(ir, "layerName", t -> self(t, CssOmImportRule).layerName);
		attr(ir, "supportsText", t -> self(t, CssOmImportRule).supportsText);

		var nr = iface("CSSNamespaceRule", "CSSRule");
		attr(nr, "namespaceURI", t -> self(t, CssOmNamespaceRule).namespaceURI);
		attr(nr, "prefix", t -> self(t, CssOmNamespaceRule).prefix);

		var pr = iface("CSSPageRule", "CSSGroupingRule");
		attr(pr, "selectorText", t -> self(t, CssOmPageRule).selectorText, (t, v) -> self(t, CssOmPageRule).setSelectorText(str(v)));
		attr(pr, "style", t -> wrapRuleDecl(self(t, CssOmPageRule).style, "CSSPageDescriptors"), (t, v) -> self(t, CssOmPageRule).style.setCssText(text(v)));

		var ffr = iface("CSSFontFaceRule", "CSSRule");
		attr(ffr, "style", t -> wrapRuleDecl(self(t, CssOmFontFaceRule).style, "CSSFontFaceDescriptors"), (t, v) -> self(t, CssOmFontFaceRule).style.setCssText(text(v)));

		var kfs = iface("CSSKeyframesRule", "CSSRule");
		attr(kfs, "name", t -> self(t, CssOmKeyframesRule).name, (t, v) -> {
			var r = self(t, CssOmKeyframesRule);
			r.name = str(v);
			r.onMutate();
		});
		attr(kfs, "cssRules", t -> wrapRuleList(self(t, CssOmKeyframesRule).ruleList));
		attr(kfs, "length", t -> int(self(t, CssOmKeyframesRule).cssRules.length));
		op(kfs, "appendRule", 1, (t, a) -> {
			self(t, CssOmKeyframesRule).appendRule(str(a[0]));
			return undef();
		});
		op(kfs, "deleteRule", 1, (t, a) -> {
			self(t, CssOmKeyframesRule).deleteRule(str(a[0]));
			return undef();
		});
		op(kfs, "findRule", 1, (t, a) -> wrapRule(self(t, CssOmKeyframesRule).findRule(str(a[0]))));
		Dom.indexed.push(x -> Std.isOfType(x, CssOmKeyframesRule) ? {
			length: (x : CssOmKeyframesRule).cssRules.length,
			item: i -> {
				var rules = (x : CssOmKeyframesRule).cssRules;
				return i >= 0 && i < rules.length ? wrapRule(rules[i]) : undef();
			}
		} : null);

		var kf = iface("CSSKeyframeRule", "CSSRule");
		attr(kf, "keyText", t -> self(t, CssOmKeyframeRule).keyText, (t, v) -> self(t, CssOmKeyframeRule).setKeyText(str(v)));
		attr(kf, "style", t -> wrapRuleDecl(self(t, CssOmKeyframeRule).style), (t, v) -> self(t, CssOmKeyframeRule).style.setCssText(text(v)));

		var lbr = iface("CSSLayerBlockRule", "CSSGroupingRule");
		attr(lbr, "name", t -> self(t, CssOmLayerBlockRule).name);

		var lsr = iface("CSSLayerStatementRule", "CSSRule");
		attr(lsr, "nameList", t -> array(cast self(t, CssOmLayerStatementRule).nameList.copy()));

		var csr = iface("CSSCounterStyleRule", "CSSRule");
		attr(csr, "name", t -> self(t, CssOmCounterStyleRule).name, (t, v) -> {
			var r = self(t, CssOmCounterStyleRule);
			r.name = str(v);
			r.onMutate();
		});
		for (desc in "system symbols additive-symbols negative prefix suffix range pad speak-as fallback".split(" ")) {
			attr(csr, camel(desc), t -> self(t, CssOmCounterStyleRule).getDesc(desc), (t, v) -> self(t, CssOmCounterStyleRule).setDesc(desc, str(v)));
		}

		var ctr = iface("CSSContainerRule", "CSSConditionRule");
		attr(ctr, "containerName", t -> self(t, CssOmContainerRule).containerName);
		attr(ctr, "containerQuery", t -> self(t, CssOmContainerRule).containerQuery);

		var scr = iface("CSSScopeRule", "CSSGroupingRule");
		attr(scr, "start", t -> self(t, CssOmScopeRule).start);
		attr(scr, "end", t -> self(t, CssOmScopeRule).end);

		// 6b. CSSFontFeatureValuesMap & CSSFontFeatureValuesRule (CSS Fonts 4 §6.11)
		var ffvm = iface("CSSFontFeatureValuesMap", null);
		attr(ffvm, "size", t -> int(self(t, CssOmFontFeatureValuesMap).size()));
		op(ffvm, "get", 1, (t, a) -> {
			var vs = self(t, CssOmFontFeatureValuesMap).getValues(str(a[0]));
			return vs == null ? undef() : array([for (n in vs) int(n)]);
		});
		op(ffvm, "has", 1, (t, a) -> self(t, CssOmFontFeatureValuesMap).hasKey(str(a[0])));
		op(ffvm, "set", 2, (t, a) -> {
			var m = self(t, CssOmFontFeatureValuesMap);
			var key = str(a[0]);
			var v = a[1];
			var nums:Array<Int> = [];
			if (isObject(v)) {
				for (x in sequence(v)) nums.push(ulong(x));
			} else {
				nums.push(ulong(v));
			}
			m.setValues(key, nums);
			return t;
		});
		op(ffvm, "delete", 1, (t, a) -> self(t, CssOmFontFeatureValuesMap).deleteKey(str(a[0])));
		op(ffvm, "clear", 0, (t, _) -> {
			self(t, CssOmFontFeatureValuesMap).clearAll();
			return undef();
		});
		op(ffvm, "keys", 0, (t, _) -> {
			var m = self(t, CssOmFontFeatureValuesMap);
			var arr = array([for (k in m.keysOrder) (k : Dynamic)]);
			return call0(Builtins.ArrayProto.getOwn(Symbols.iterator), arr);
		});
		op(ffvm, "values", 0, (t, _) -> {
			var m = self(t, CssOmFontFeatureValuesMap);
			var arr = array([for (k in m.keysOrder) array([for (n in m.entries.get(k)) int(n)])]);
			return call0(Builtins.ArrayProto.getOwn(Symbols.iterator), arr);
		});
		op(ffvm, "entries", 0, (t, _) -> {
			var m = self(t, CssOmFontFeatureValuesMap);
			var arr = array([for (k in m.keysOrder) array([(k : Dynamic), array([for (n in m.entries.get(k)) int(n)])])]);
			return call0(Builtins.ArrayProto.getOwn(Symbols.iterator), arr);
		});
		op(ffvm, "forEach", 1, (t, a) -> {
			var m = self(t, CssOmFontFeatureValuesMap);
			var cb = a[0];
			var thisArg = arg(a, 1);
			for (k in m.keysOrder.copy()) {
				var vs = m.entries.get(k);
				if (vs != null) call3(cb, thisArg, array([for (n in vs) int(n)]), k, t);
			}
			return undef();
		});
		ffvm.setOwn(Symbols.iterator, ffvm.getOwn("entries"), Attr.HIDDEN);

		var ffvr = iface("CSSFontFeatureValuesRule", "CSSRule");
		attr(ffvr, "fontFamily", t -> self(t, CssOmFontFeatureValuesRule).fontFamily, (t, v) -> {
			var r = self(t, CssOmFontFeatureValuesRule);
			r.fontFamily = str(v);
			r.onMutate();
		});
		attr(ffvr, "annotation", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).annotation));
		attr(ffvr, "ornaments", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).ornaments));
		attr(ffvr, "stylistic", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).stylistic));
		attr(ffvr, "swash", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).swash));
		attr(ffvr, "styleset", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).styleset));
		attr(ffvr, "characterVariant", t -> wrapFontFeatureMap(self(t, CssOmFontFeatureValuesRule).characterVariant));

		// 7. Document.prototype.styleSheets, ShadowRoot.prototype.styleSheets, live ObservableArray adoptedStyleSheets, HTMLStyleElement / HTMLLinkElement
		if (helder.js.Exotics.read == null) helder.js.Proxies.setup();

		function attachStyleSheets(targetProto:JsObject) {
			attr(targetProto, "styleSheets", t -> {
				var n = self(t, Node);
				var o:JsObject = wrap(n);
				var existing = o.getOwn(SHEETS_KEY);
				if (existing != null) return existing;
				var list = new CssOmStyleSheetList(n);
				var wrapped = new JsDom(proto("StyleSheetList"), list, true);
				list.script = wrapped;
				o.setOwn(SHEETS_KEY, wrapped, Attr.HIDDEN);
				return wrapped;
			});
		}
		function attachObservableAdopted(targetProto:JsObject, isShadow:Bool) {
			attr(targetProto, "adoptedStyleSheets", t -> {
				var n:Node = isShadow ? self(t, helder.engine.dom.ShadowRoot) : self(t, Document);
				return getObservableAdopted(n, isShadow);
			}, (t, v) -> {
				var n:Node = isShadow ? self(t, helder.engine.dom.ShadowRoot) : self(t, Document);
				var items = [for (x in sequence(v)) (Bind.of(x, StyleSheetData, "CSSStyleSheet") : Dynamic)];
				if (isShadow) (cast n : helder.engine.dom.ShadowRoot).adoptedStyleSheets = items
				else (cast n : Document).adoptedStyleSheets = items;
				syncObservableBacking(n, items);
			});
		}

		var docProto = proto("Document");
		if (docProto != null) {
			attachStyleSheets(docProto);
			attachObservableAdopted(docProto, false);
			attachFonts(docProto);
		}
		var srProto = proto("ShadowRoot");
		if (srProto != null) {
			attachStyleSheets(srProto);
			attachObservableAdopted(srProto, true);
		} else {
			var prevHook = Shadows.onShadowRootProto;
			Shadows.onShadowRootProto = p -> {
				if (prevHook != null) prevHook(p);
				attachStyleSheets(p);
				attachObservableAdopted(p, true);
			};
		}

		var styleElProto = proto("HTMLStyleElement");
		if (styleElProto != null) {
			attr(styleElProto, "sheet", t -> wrapSheet(CssOmSheet.forStyleElement(self(t, Element))));
			attr(styleElProto, "disabled", t -> {
				var s = CssOmSheet.forStyleElement(self(t, Element));
				return s != null && s.disabled;
			}, (t, v) -> {
				var s = CssOmSheet.forStyleElement(self(t, Element));
				if (s != null) s.setDisabled(bool(v));
			});
			attr(styleElProto, "media", t -> self(t, Element).getAttribute("media") ?? "", (t, v) -> {
				var el = self(t, Element);
				var s = str(v);
				el.setAttribute("media", s);
				var sh = CssOmSheet.forStyleElement(el);
				if (sh != null) sh.mediaList.setMediaText(s);
			});
			attr(styleElProto, "type", t -> self(t, Element).getAttribute("type") ?? "", (t, v) -> {
				self(t, Element).setAttribute("type", str(v));
			});
		}
		var linkElProto = proto("HTMLLinkElement");
		if (linkElProto != null) {
			attr(linkElProto, "sheet", t -> {
				self(t, Element);
				return null;
			});
			attr(linkElProto, "disabled", t -> {
				self(t, Element);
				return false;
			}, (t, _) -> {
				self(t, Element);
			});
			attr(linkElProto, "media", t -> self(t, Element).getAttribute("media") ?? "", (t, v) -> self(t, Element).setAttribute("media", str(v)));
		}
	}

	// ---- ObservableArray<CSSStyleSheet> Proxy for adoptedStyleSheets

	static function parseArrayIndex(k:String):Int {
		if (k.length == 0) return -1;
		if (k.length > 1 && k.charCodeAt(0) == "0".code) return -1;
		var n = 0;
		for (i in 0...k.length) {
			var c = k.charCodeAt(i);
			if (c < "0".code || c > "9".code) return -1;
			n = n * 10 + (c - "0".code);
			if (n > 0x7FFFFFF) return -1;
		}
		return n;
	}

	static function syncObservableBacking(owner:Node, items:Array<Dynamic>) {
		var o:JsObject = wrap(owner);
		var backing:JsArray = o.getOwn(ADOPTED_BACKING_KEY);
		if (backing == null) return;
		var arr = [for (s in items) Shadows.wrapSheet(cast s)];
		backing.items = arr;
		backing.length = arr.length;
	}

	static function getObservableAdopted(owner:Node, isShadow:Bool):Dynamic {
		var o:JsObject = wrap(owner);
		var existing = o.getOwn(ADOPTED_KEY);
		if (existing != null) return existing;

		var initialItems:Array<Dynamic> = isShadow
			? (cast owner : helder.engine.dom.ShadowRoot).adoptedStyleSheets
			: (cast owner : Document).adoptedStyleSheets;
		var backing:JsArray = cast array([for (s in initialItems) Shadows.wrapSheet(cast s)]);

		function commitBacking() {
			var sheets:Array<Dynamic> = [];
			var els = backing.elements();
			var len = Std.int(backing.length);
			for (i in 0...len) {
				if (i < els.length) {
					var item = els[i];
					if (item != null && !same(item, undef()) && item != hole) {
						sheets.push((Bind.of(item, StyleSheetData, "CSSStyleSheet") : Dynamic));
					}
				}
			}
			if (isShadow) (cast owner : helder.engine.dom.ShadowRoot).adoptedStyleSheets = sheets
			else (cast owner : Document).adoptedStyleSheets = sheets;
		}

		var handler = new JsObject(Builtins.ObjectProto);
		handler.setOwn("set", Builtins.native("set", 4, (_, a, _) -> {
			var k = str(a[1]);
			var v = a[2];
			if (k == "length") {
				var newLen = ulong(v);
				resizeArray(backing, newLen);
				commitBacking();
				return true;
			}
			var idx = parseArrayIndex(k);
			if (idx >= 0) {
				Bind.of(v, StyleSheetData, "CSSStyleSheet");
				setIndex(backing, idx, v);
				commitBacking();
				return true;
			}
			backing.setOwn(k, v);
			return true;
		}), Attr.HIDDEN);

		handler.setOwn("deleteProperty", Builtins.native("deleteProperty", 2, (_, a, _) -> {
			var k = str(a[1]);
			var idx = parseArrayIndex(k);
			if (idx >= 0) {
				var len = Std.int(backing.length);
				if (idx == len - 1) {
					resizeArray(backing, idx);
				} else if (idx < len && idx < backing.items.length) {
					backing.items[idx] = hole;
				}
				commitBacking();
				return true;
			}
			backing.removeOwn(k);
			return true;
		}), Attr.HIDDEN);

		handler.setOwn("defineProperty", Builtins.native("defineProperty", 3, (_, a, _) -> {
			var k = str(a[1]);
			var desc = a[2];
			var val = isObject(desc) ? getNamed(desc, "value") : undef();
			if (k == "length") {
				var newLen = ulong(val);
				resizeArray(backing, newLen);
				commitBacking();
				return true;
			}
			var idx = parseArrayIndex(k);
			if (idx >= 0) {
				Bind.of(val, StyleSheetData, "CSSStyleSheet");
				setIndex(backing, idx, val);
				commitBacking();
				return true;
			}
			backing.setOwn(k, val);
			return true;
		}), Attr.HIDDEN);

		helder.js.Exotics.made = true;
		var proxy = new helder.js.Proxies.JsProxy(new helder.js.Proxies.ProxyParts(backing, handler));
		o.setOwn(ADOPTED_BACKING_KEY, backing, Attr.HIDDEN);
		o.setOwn(ADOPTED_KEY, proxy, Attr.HIDDEN);
		return proxy;
	}

	// ---- CSSOM wrappers (only called from setupInline)

	static final rawToOmSheet = new haxe.ds.ObjectMap<StyleSheetData, CssOmSheet>();

	static function asOmSheet(t:Dynamic):Null<CssOmSheet> {
		var data = self(t, StyleSheetData);
		if (Std.isOfType(data, CssOmSheet)) return cast data;
		return rawToOmSheet.get(data);
	}

	static function ensureOmSheet(t:Dynamic):CssOmSheet {
		var data = self(t, StyleSheetData);
		if (Std.isOfType(data, CssOmSheet)) return cast data;
		var om = rawToOmSheet.get(data);
		if (om == null) {
			om = new CssOmSheet(data.ownerDocument, data.media, data.disabled, true);
			om.parseText(data.cssText, false);
			rawToOmSheet.set(data, om);
		}
		return om;
	}

	static function wrapSheet(s:Null<CssOmSheet>):Dynamic
		return s == null ? null : Shadows.wrapSheet(s);

	static function wrapMedia(m:CssOmMediaList):Dynamic {
		if (m.script != null) return m.script;
		return m.script = new JsDom(proto("MediaList"), m, true);
	}

	static function wrapRuleList(rl:CssOmRuleList):Dynamic {
		if (rl.script != null) return rl.script;
		return rl.script = new JsDom(proto("CSSRuleList"), rl, true);
	}

	static function wrapFontFeatureMap(m:CssOmFontFeatureValuesMap):Dynamic {
		if (m.script != null) return m.script;
		return m.script = new JsDom(proto("CSSFontFeatureValuesMap"), m);
	}

	static function wrapRuleDecl(b:CssOmDeclarationBlock, protoName = "CSSStyleDeclaration"):Dynamic {
		if (b.script != null) return b.script;
		return b.script = new JsDom(proto(protoName), new RuleDecl(b), true);
	}

	static function wrapRule(r:Null<CssOmRule>):Dynamic {
		if (r == null) return null;
		if (r.script != null) return r.script;
		var name = if (Std.isOfType(r, CssOmStyleRule)) "CSSStyleRule"
			else if (Std.isOfType(r, CssOmNestedDeclarations)) "CSSNestedDeclarations"
			else if (Std.isOfType(r, CssOmMediaRule)) "CSSMediaRule"
			else if (Std.isOfType(r, CssOmSupportsRule)) "CSSSupportsRule"
			else if (Std.isOfType(r, CssOmImportRule)) "CSSImportRule"
			else if (Std.isOfType(r, CssOmNamespaceRule)) "CSSNamespaceRule"
			else if (Std.isOfType(r, CssOmPageRule)) "CSSPageRule"
			else if (Std.isOfType(r, CssOmFontFaceRule)) "CSSFontFaceRule"
			else if (Std.isOfType(r, CssOmKeyframesRule)) "CSSKeyframesRule"
			else if (Std.isOfType(r, CssOmKeyframeRule)) "CSSKeyframeRule"
			else if (Std.isOfType(r, CssOmLayerBlockRule)) "CSSLayerBlockRule"
			else if (Std.isOfType(r, CssOmLayerStatementRule)) "CSSLayerStatementRule"
			else if (Std.isOfType(r, CssOmCounterStyleRule)) "CSSCounterStyleRule"
			else if (Std.isOfType(r, CssOmContainerRule)) "CSSContainerRule"
			else if (Std.isOfType(r, CssOmScopeRule)) "CSSScopeRule"
			else if (Std.isOfType(r, CssOmFontFeatureValuesRule)) "CSSFontFeatureValuesRule"
			else if (Std.isOfType(r, CssOmConditionRule)) "CSSConditionRule"
			else if (Std.isOfType(r, CssOmGroupingRule)) "CSSGroupingRule"
			else "CSSRule";
		return r.script = new JsDom(proto(name), r, name == "CSSKeyframesRule");
	}

	// (the element's one inline CSSStyleDeclaration: [SameObject], kept on its script object)
	public static function of(el:Element):Dynamic {
		var o:JsObject = wrap(el);
		var s = o.getOwn(KEY);
		if (s != null) return s;
		var d = new JsDom(declProto ?? proto("CSSStyleDeclaration"), new Inline(el), true);
		o.setOwn(KEY, d, Attr.HIDDEN);
		return d;
	}

	static inline var KEY = "\x00style";
	static inline var SHEETS_KEY = "\x00styleSheets";
	static inline var FONTS_KEY = "\x00fonts";

	static function attachFonts(docProto:JsObject) {
		var ffs = iface("FontFaceSet", "EventTarget");
		attr(ffs, "status", _ -> "loaded");
		attr(ffs, "size", _ -> int(0));
		attr(ffs, "ready", t -> {
			var o:JsObject = Std.isOfType(t, JsObject) ? (cast t : JsObject) : null;
			var p = o != null ? o.getOwn("\x00ready") : null;
			if (p != null) return p;
			var pr = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
			helder.js.Promises.resolve(pr, t);
			if (o != null) o.setOwn("\x00ready", pr, Attr.HIDDEN);
			return pr;
		});
		op(ffs, "check", 1, (_, _) -> true);
		promiseOp(ffs, "load", 1, (_, _) -> new JsArray(Builtins.ArrayProto));
		op(ffs, "add", 1, (t, _) -> t);
		op(ffs, "delete", 1, (_, _) -> false);
		op(ffs, "clear", 0, (_, _) -> undef());
		op(ffs, "forEach", 1, (_, _) -> undef());
		var emptyIter = Builtins.native("values", 0, (_, _, _) -> {
			var it = new JsObject(Builtins.ObjectProto);
			it.setOwn("next", Builtins.native("next", 0, (_, _, _) -> {
				var r = new JsObject(Builtins.ObjectProto);
				r.setOwn("value", undef(), 0);
				r.setOwn("done", true, 0);
				return r;
			}), 0);
			it.setOwn(Symbols.iterator, Builtins.native("[Symbol.iterator]", 0, (selfIt, _, _) -> selfIt), Attr.HIDDEN);
			return it;
		});
		ffs.setOwn("entries", emptyIter, 0);
		ffs.setOwn("keys", emptyIter, 0);
		ffs.setOwn("values", emptyIter, 0);
		ffs.setOwn(Symbols.iterator, emptyIter, Attr.HIDDEN);
		attr(docProto, "fonts", t -> {
			var d = self(t, Document);
			var o:JsObject = wrap(d);
			var existing = o.getOwn(FONTS_KEY);
			if (existing != null) return existing;
			var et = new helder.engine.dom.EventTarget();
			var wrapped = new JsDom(proto("FontFaceSet"), et, true);
			o.setOwn(FONTS_KEY, wrapped, Attr.HIDDEN);
			return wrapped;
		});
	}
	static inline var ADOPTED_KEY = "\x00adoptedStyleSheets";
	static inline var ADOPTED_BACKING_KEY = "\x00adoptedStyleSheetsBacking";

	static inline function isHotStyleProp(name:String):Bool {
		return switch name {
			case "transform" | "opacity" | "display" | "visibility" | "width" | "height" | "top" | "left" | "color" | "background-color": true;
			case _: false;
		};
	}

	// (hot inline style properties: direct native getter/setter without per-access guard closure or full-attribute reparse)
	static function hotProperty(p:JsObject, attribute:String, name:String) {
		var g = Builtins.native("get " + attribute, 0, (t, _, _) -> {
			if (Std.isOfType(t, JsDom)) {
				var target = (cast t : JsDom).target;
				if (Std.isOfType(target, Inline)) {
					var ib = inlineBlock;
					return ib != null ? ib.getHot(cast target, name) : block.get((cast target : Inline).el, name);
				}
			}
			var d = self(t, Declaration);
			return get(d, name);
		});
		var s = Builtins.native("set " + attribute, 1, (t, a, _) -> {
			if (Std.isOfType(t, JsDom)) {
				var target = (cast t : JsDom).target;
				if (Std.isOfType(target, Inline)) {
					var ib = inlineBlock;
					if (ib != null) {
						var v0:Dynamic = a.length > 0 ? a[0] : null;
						var sv:String = Std.isOfType(v0, String) ? (cast v0 : String) : (v0 == null ? "" : str(v0));
						ib.setHot(cast target, name, sv);
						if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
						return undef();
					}
				}
			}
			try {
				var d = writable(t);
				var sv = text(arg(a, 0));
				if (Std.isOfType(d, Inline)) {
					var ib = inlineBlock;
					if (ib != null) ib.setHot(cast d, name, sv) else block.set(d.el, name, sv, "");
				} else {
					ruleBlock.set((cast d : RuleDecl).block, name, sv, "");
				}
			} catch (e:DOMException) {
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return throw Bind.toError(e);
			}
			if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
			return undef();
		});
		p.setOwn(attribute, new Accessor(g, s), 0);
	}

	// ---- Zero-allocation canonical CSS value scanners for hot inline style writes ----

	static function hasTrailingLogical(ds:Array<helder.engine.css.CssInlineStyle.Declaration>, fromIdx:Int):Bool {
		for (k in (fromIdx + 1)...ds.length) {
			var n = ds[k].name;
			if (n == "inline-size" || n == "block-size" || n.indexOf("-inline") >= 0 || n.indexOf("-block") >= 0) return true;
		}
		return false;
	}

	static function scanCanonNum(s:String, i:Int, n:Int):Int {
		if (i >= n) return -1;
		var neg = false;
		if (StringTools.fastCodeAt(s, i) == "-".code) {
			neg = true;
			i++;
			if (i >= n) return -1;
		}
		var c = StringTools.fastCodeAt(s, i);
		var sig = 0;
		var intZero = false;
		if (c == "0".code) {
			i++;
			intZero = true;
			if (i < n) {
				var nxt = StringTools.fastCodeAt(s, i);
				if (nxt >= "0".code && nxt <= "9".code) return -1;
			}
		} else if (c >= "1".code && c <= "9".code) {
			while (i < n) {
				var d = StringTools.fastCodeAt(s, i);
				if (d < "0".code || d > "9".code) break;
				i++;
				sig++;
			}
			if (sig > 6) return -1;
		} else {
			return -1;
		}
		if (i < n && StringTools.fastCodeAt(s, i) == ".".code) {
			i++;
			var fStart = i;
			var lastNonZero = -1;
			while (i < n) {
				var d = StringTools.fastCodeAt(s, i);
				if (d < "0".code || d > "9".code) break;
				if (d != "0".code) {
					lastNonZero = i;
					sig++;
				} else if (sig > 0) {
					sig++;
				}
				i++;
			}
			if (i == fStart || lastNonZero != i - 1 || sig > 6) return -1;
		} else if (intZero && neg) {
			return -1;
		}
		return i;
	}

	static function scanCanonLenPct(s:String, i:Int, n:Int, allowPct:Bool):Int {
		var j = scanCanonNum(s, i, n);
		if (j < 0) return -1;
		if (j + 2 <= n && StringTools.fastCodeAt(s, j) == "p".code && StringTools.fastCodeAt(s, j + 1) == "x".code) return j + 2;
		if (allowPct && j < n && StringTools.fastCodeAt(s, j) == "%".code) return j + 1;
		return -1;
	}

	static function scanCanonAngle(s:String, i:Int, n:Int):Int {
		var j = scanCanonNum(s, i, n);
		if (j < 0) return -1;
		if (j + 3 <= n) {
			var c0 = StringTools.fastCodeAt(s, j);
			var c1 = StringTools.fastCodeAt(s, j + 1);
			var c2 = StringTools.fastCodeAt(s, j + 2);
			if (c0 == "d".code && c1 == "e".code && c2 == "g".code) return j + 3;
			if (c0 == "r".code && c1 == "a".code && c2 == "d".code) return j + 3;
			if (j + 4 <= n && c0 == "t".code && c1 == "u".code && c2 == "r".code && StringTools.fastCodeAt(s, j + 3) == "n".code) return j + 4;
		}
		return -1;
	}

	static inline function scanCommaSpace(s:String, i:Int, n:Int):Int {
		return (i + 2 <= n && StringTools.fastCodeAt(s, i) == ",".code && StringTools.fastCodeAt(s, i + 1) == " ".code) ? i + 2 : -1;
	}

	static function matchLiteralAt(s:String, pos:Int, lit:String):Bool {
		var m = lit.length;
		if (pos + m > s.length) return false;
		for (k in 0...m) {
			if (StringTools.fastCodeAt(s, pos + k) != StringTools.fastCodeAt(lit, k)) return false;
		}
		return true;
	}

	static function fastTransform(v:String):Null<String> {
		if (v == "none") return v;
		var i = 0;
		var n = v.length;
		if (n < 8) return null;
		var hadUpper = false;
		while (true) {
			var fnStart = i;
			while (i < n) {
				var c = StringTools.fastCodeAt(v, i);
				if (c == "(".code) break;
				if (!((c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code))) return null;
				i++;
			}
			if (i >= n || i == fnStart) return null;
			var fnLen = i - fnStart;
			i++; // skip '('
			if (fnLen == 11 && matchLiteralAt(v, fnStart, "translate3d")) {
				i = scanCanonLenPct(v, i, n, true);
				if (i < 0) return null;
				i = scanCommaSpace(v, i, n);
				if (i < 0) return null;
				i = scanCanonLenPct(v, i, n, true);
				if (i < 0) return null;
				i = scanCommaSpace(v, i, n);
				if (i < 0) return null;
				i = scanCanonLenPct(v, i, n, false);
				if (i < 0) return null;
			} else if (fnLen == 10 && matchLiteralAt(v, fnStart, "translate")) {
				var axis = StringTools.fastCodeAt(v, fnStart + 9);
				if (axis == "x".code || axis == "y".code) {
					i = scanCanonLenPct(v, i, n, true);
					if (i < 0) return null;
				} else if (axis == "X".code || axis == "Y".code) {
					hadUpper = true;
					i = scanCanonLenPct(v, i, n, true);
					if (i < 0) return null;
				} else if (axis == "z".code || axis == "Z".code) {
					if (axis == "Z".code) hadUpper = true;
					i = scanCanonLenPct(v, i, n, false);
					if (i < 0) return null;
				} else {
					return null;
				}
			} else if (fnLen == 9 && matchLiteralAt(v, fnStart, "translate")) {
				i = scanCanonLenPct(v, i, n, true);
				if (i < 0) return null;
				if (i < n && StringTools.fastCodeAt(v, i) == ",".code) {
					i = scanCommaSpace(v, i, n);
					if (i < 0) return null;
					i = scanCanonLenPct(v, i, n, true);
					if (i < 0) return null;
				}
			} else if (fnLen == 6 && matchLiteralAt(v, fnStart, "scale")) {
				var axis = StringTools.fastCodeAt(v, fnStart + 5);
				if (axis == "x".code || axis == "y".code) {
					i = scanCanonNum(v, i, n);
					if (i < 0) return null;
				} else if (axis == "X".code || axis == "Y".code) {
					hadUpper = true;
					i = scanCanonNum(v, i, n);
					if (i < 0) return null;
				} else {
					return null;
				}
			} else if (fnLen == 5 && matchLiteralAt(v, fnStart, "scale")) {
				i = scanCanonNum(v, i, n);
				if (i < 0) return null;
				if (i < n && StringTools.fastCodeAt(v, i) == ",".code) {
					i = scanCommaSpace(v, i, n);
					if (i < 0) return null;
					i = scanCanonNum(v, i, n);
					if (i < 0) return null;
				}
			} else if (fnLen == 6 && matchLiteralAt(v, fnStart, "rotate")) {
				i = scanCanonAngle(v, i, n);
				if (i < 0) return null;
			} else if (fnLen == 6 && matchLiteralAt(v, fnStart, "matrix")) {
				for (argIdx in 0...6) {
					if (argIdx > 0) {
						i = scanCommaSpace(v, i, n);
						if (i < 0) return null;
					}
					i = scanCanonNum(v, i, n);
					if (i < 0) return null;
				}
			} else {
				return null;
			}
			if (i >= n || StringTools.fastCodeAt(v, i) != ")".code) return null;
			i++;
			if (i == n) return hadUpper ? v.toLowerCase() : v;
			if (StringTools.fastCodeAt(v, i) == " ".code && i + 1 < n) {
				i++;
				continue;
			}
			return null;
		}
	}

	// (a property's attribute: its value read, set as setProperty sets it)
	static function property(p:JsObject, attribute:String, name:String)
		attr(p, attribute, t -> get(self(t, Declaration), name), (t, v) -> {
			var d = writable(t);
			if (Std.isOfType(d, Inline)) {
				if (inlineBlock != null) inlineBlock.set(cast d, name, text(v), "")
				else block.set(d.el, name, text(v), "");
			} else ruleBlock.set((cast d : RuleDecl).block, name, text(v), "");
		});

	// an element's computed value, getComputedStyle's
	public static function computed(el:Element, name:String):String
		return get(new Computed(el), name);

	static function get(d:Declaration, name:String):String {
		if (Std.isOfType(d, Inline)) return inlineBlock != null ? inlineBlock.get(cast d, name) : block.get(d.el, name);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.get((cast d : RuleDecl).block, name);
		var c:Computed = cast d;
		if (!c.validPseudo) return "";
		var doc = d.el.ownerDocument;
		if (doc == null) return "";
		if (doc.animations != null && hasAnimatedHook != null && Frames.headless != null && hasAnimatedHook(doc, d.el, c.pseudo)) {
			return Frames.headless.computed(d.el, name, c.pseudo);
		}
		var l = doc.host;
		if (l != null) {
			if (c.pseudo == null && !StringTools.startsWith(name, "--") && fastComputedHook != null) {
				var fast = fastComputedHook(doc, d.el, name);
				if (fast != null) return fast;
			}
			if (syncHostHook != null) syncHostHook(doc);
			if (Frames.headless == null) return l.computed(d.el, name) ?? "";
			if (c.pseudo == null && !StringTools.startsWith(name, "--")) {
				var v = name == "width" || name == "height" ? used(l, d.el, name == "width") : l.computed(d.el, name);
				// (auto and percentages: where they went)
				if (v != null && (!LAID.exists(name) || StringTools.endsWith(v, "px"))) return v;
			}
		}
		return Frames.headless == null ? "" : Frames.headless.computed(d.el, name, c.pseudo);
	}

	static final LAID = [for (n in "top right bottom left".split(" ")) for (p in ["", "margin-", "padding-"]) p + n => true];
	static final REPLACED = [for (n in "img canvas svg iframe video input textarea select button object embed".split(" ")) n => true];

	// (an element's width or height as laid out: CSSOM 9's resolved value; null: no box, an inline one, or a
	// percentage in its padding)
	static function used(l:helder.engine.dom.DocumentHost, el:Element, across:Bool):Null<String> {
		var rs = l.rects(el);
		if (rs.length == 0 || l.computed(el, "display") == "inline" && !REPLACED.exists(el.localName)) return null;
		var size = across ? rs[0][2] : rs[0][3];
		if (l.computed(el, "box-sizing") != "border-box") for (side in (across ? ["left", "right"] : ["top", "bottom"])) {
			var padding = l.computed(el, 'padding-$side');
			if (padding == null || !StringTools.endsWith(padding, "px")) return null;
			size -= Std.parseFloat(padding) + Frames.border(el, side);
		}
		return Std.string(Math.round(Math.max(0, size) * 1000) / 1000) + "px";
	}

	static function length(d:Declaration):Int {
		if (Std.isOfType(d, Inline)) return inlineBlock != null ? inlineBlock.length(cast d) : block.length(d.el);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.length((cast d : RuleDecl).block);
		var c:Computed = cast d;
		if (!c.validPseudo) return 0;
		var base = computedProps().length;
		if (customNamesHook != null) base += customNamesHook(d.el, c.pseudo).length;
		return base;
	}

	static function item(d:Declaration, i:Int):String {
		if (Std.isOfType(d, Inline)) return inlineBlock != null ? inlineBlock.item(cast d, i) : block.item(d.el, i);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.item((cast d : RuleDecl).block, i);
		var c:Computed = cast d;
		if (!c.validPseudo || i < 0) return "";
		var base = computedProps();
		if (i < base.length) return base[i];
		if (customNamesHook != null) {
			var customs = customNamesHook(d.el, c.pseudo);
			var ci = i - base.length;
			if (ci >= 0 && ci < customs.length) return customs[ci];
		}
		return "";
	}

	// (computed styles are read-only)
	static function writable(t:Dynamic):Declaration {
		var d = self(t, Declaration);
		if (!Std.isOfType(d, Inline) && !Std.isOfType(d, RuleDecl))
			throw new DOMException("Failed to set a property of a computed style: these styles are read-only.", "NoModificationAllowedError");
		return d;
	}

	// ([LegacyNullToEmptyString] CSSOMString)
	static function text(v:Dynamic):String
		return v == null ? "" : str(v);

	// (CSSOM's CSS property to IDL attribute: a dash and the letter after it a capital)
	public static function camel(name:String):String {
		var parts = name.split("-");
		return parts[0] + [for (p in parts.slice(1)) p.charAt(0).toUpperCase() + p.substr(1)].join("");
	}

	// Decode simple CSS backslash escapes in an identifier (parser-free)
	public static function unescapeCssIdent(s:String):String {
		if (s.indexOf("\\") < 0) return s;
		var out = new StringBuf();
		var i = 0, n = s.length;
		while (i < n) {
			var c = s.charCodeAt(i);
			if (c == "\\".code && i + 1 < n) {
				i++;
				var hexVal = 0;
				var hexCount = 0;
				while (i < n && hexCount < 6 && isHex(s.charCodeAt(i))) {
					var hc = s.charCodeAt(i);
					var d = hc >= "0".code && hc <= "9".code ? hc - "0".code
						: (hc >= "a".code && hc <= "f".code ? hc - "a".code + 10 : hc - "A".code + 10);
					hexVal = (hexVal << 4) | d;
					i++;
					hexCount++;
				}
				if (hexCount > 0) {
					if (i < n && isCssWs(s.charCodeAt(i))) i++;
					if (hexVal == 0 || hexVal > 0x10FFFF || (hexVal >= 0xD800 && hexVal <= 0xDFFF)) hexVal = 0xFFFD;
					out.addChar(hexVal);
				} else {
					out.addChar(s.charCodeAt(i));
					i++;
				}
			} else {
				out.addChar(c);
				i++;
			}
		}
		return out.toString();
	}

	// Lightweight, parser-free CSSOM §7 pseudo-element argument validator for getComputedStyle(el, pseudoElt)
	public static function isValidPseudo(p:String):Bool {
		if (p.length < 2 || p.charCodeAt(0) != ":".code) return false;
		var doubleColon = p.charCodeAt(1) == ":".code;
		var rest = p.substr(doubleColon ? 2 : 1);
		if (!doubleColon) {
			if (!isValidCssIdent(rest)) return false;
			var lower = unescapeCssIdent(rest).toLowerCase();
			return lower == "before" || lower == "after" || lower == "first-line" || lower == "first-letter";
		}
		var lp = rest.indexOf("(");
		if (lp < 0) {
			if (!isValidCssIdent(rest)) return false;
			var lower = unescapeCssIdent(rest).toLowerCase();
			return lower == "before" || lower == "after" || lower == "first-line" || lower == "first-letter"
				|| lower == "marker" || lower == "backdrop" || lower == "placeholder" || lower == "selection"
				|| lower == "file-selector-button" || lower == "cue" || lower == "details-content"
				|| lower == "target-text" || lower == "spelling-error" || lower == "grammar-error"
				|| lower == "checkmark" || lower == "picker-icon";
		}
		var rawFn = rest.substr(0, lp);
		if (!isValidCssIdent(rawFn)) return false;
		var fnName = unescapeCssIdent(rawFn).toLowerCase();
		if (fnName != "highlight" && fnName != "picker") return false;
		var inside = rest.substr(lp + 1);
		var rp = inside.indexOf(")");
		if (rp >= 0) {
			// Nothing allowed after closing ')'
			if (rp != inside.length - 1) return false;
			inside = inside.substr(0, rp);
		}
		// Trim CSS whitespace
		var s = 0, e = inside.length;
		while (s < e && isCssWs(inside.charCodeAt(s))) s++;
		while (e > s && isCssWs(inside.charCodeAt(e - 1))) e--;
		if (s >= e) return false;
		var ident = inside.substr(s, e - s);
		if (!isValidCssIdent(ident)) return false;
		if (fnName == "picker") return unescapeCssIdent(ident).toLowerCase() == "select";
		return true;
	}

	static inline function isCssWs(c:Int):Bool
		return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

	static function isValidCssIdent(s:String):Bool {
		var i = 0, n = s.length;
		if (n == 0) return false;
		var c0 = s.charCodeAt(0);
		if (c0 == "-".code) {
			i = 1;
			if (i >= n) return false;
			c0 = s.charCodeAt(i);
			if (c0 == "-".code) {
				i++;
			} else if (!isIdentStart(c0) && c0 != "\\".code) {
				return false;
			}
		} else if (!isIdentStart(c0) && c0 != "\\".code) {
			return false;
		}
		while (i < n) {
			var c = s.charCodeAt(i);
			if (c == "\\".code) {
				i++;
				if (i >= n || s.charCodeAt(i) == 0x0A) return false;
				var hex = 0;
				while (i < n && hex < 6 && isHex(s.charCodeAt(i))) { i++; hex++; }
				if (hex > 0 && i < n && isCssWs(s.charCodeAt(i))) i++;
				else if (hex == 0) i++;
			} else if (isIdentChar(c)) {
				i++;
			} else {
				return false;
			}
		}
		return true;
	}

	static inline function isIdentStart(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code || c >= 0x80;

	static inline function isIdentChar(c:Int):Bool
		return isIdentStart(c) || (c >= "0".code && c <= "9".code) || c == "-".code;

	static inline function isHex(c:Int):Bool
		return (c >= "0".code && c <= "9".code) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);
}

// Lazy, dirty-tracked headless cascade + DocumentView layout engine for scripts without a live
// DocumentHost (e.g. headless DOM, WPT, wasm32-wasi). Referenced ONLY from Styles.setupInline()
// so closed-world dom.frames / --css-modules links zero CSS parser or layout symbols.
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Node)
private class HeadlessLayout {
	static var cachedDoc:Null<Document> = null;
	static var cachedVer = -1;
	static var cachedSheetVer = -1;
	static var cachedGlobalSheetVer = -1;
	static var cachedShadowVer = -1;
	static var cachedStateVer = -1;
	static var cachedVW = -1.0;
	static var cachedVH = -1.0;
	static var cachedStyles:Null<helder.engine.css.CssStyles> = null;
	static var cachedView:Null<helder.engine.ui.box.DocumentView> = null;
	static var cachedBoxes:Null<haxe.ds.ObjectMap<Element, Frames.BoxMetrics>> = null;
	static var cachedNodeRects:Null<haxe.ds.ObjectMap<Node, Array<Array<Float>>>> = null;
	static var cachedExtraRules:Null<Array<{selectors:Array<helder.engine.css.CssSelector>, decls:Array<{prop:String, val:String}>}>> = null;
	static var cachedRootW = 800.0;
	static var cachedRootH = 600.0;
	static var syncedDoc:Null<Document> = null;
	static var syncedHost:Null<helder.engine.dom.DocumentHost> = null;
	static var syncedVer = -1;
	static var syncedSheetVer = -1;
	static var syncedGlobalSheetVer = -1;
	static var syncedShadowVer = -1;
	static var syncedVW = -1.0;
	static var syncedVH = -1.0;

	public static function install() {
		Styles.customNamesHook = customNames;
		Styles.syncHostHook = syncHost;
		Styles.fastComputedHook = fastComputed;
		Animations.ensureStylesHook = ensureStyles;
		Watchers.around = around;
		Frames.headless = {
			computed: computed,
			metrics: metrics,
			nodeRects: nodeRects,
			rangeRects: rangeRects,
			elementsAt: elementsAt,
			caretAt: caretAt,
			picture: picture,
			rootScrollSize: rootScrollSize,
			serializeMedia: serializeMedia,
			scrollBehavior: (el:Element) -> el.ownerDocument != null ? extraScrollBehavior(el, el.ownerDocument) : "auto"
		};
	}

	static function customNames(el:Element, pseudo:Null<String>):Array<String> {
		var doc = el.ownerDocument;
		if (doc == null || !el.isConnected) return [];
		var styles = ensureStyles(doc);
		var pName = normalizePseudo(pseudo);
		var style = styles.computed(el, pName);
		var out:Array<String> = [];
		for (k => v in style.customs) {
			if (v != null) out.push(k);
		}
		out.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		return out;
	}

	static function serializeMedia(q:String):String {
		var trimmed = StringTools.trim(q);
		if (trimmed == "") return "";
		return CssOmMediaList.parseList(trimmed).join(", ");
	}

	static function checkCache(doc:Document) {
		var ctx = Frames.context();
		var gv = StyleSheetData.globalVersion;
		if (cachedDoc == doc && cachedVer == doc.version && cachedSheetVer == doc.sheetVersion
			&& cachedGlobalSheetVer == gv && cachedShadowVer == doc.shadowVersion && cachedStateVer == doc.stateVersion
			&& cachedVW == ctx.width && cachedVH == ctx.height) {
			return;
		}
		cachedDoc = doc;
		cachedVer = doc.version;
		cachedSheetVer = doc.sheetVersion;
		cachedGlobalSheetVer = gv;
		cachedShadowVer = doc.shadowVersion;
		cachedStateVer = doc.stateVersion;
		cachedVW = ctx.width;
		cachedVH = ctx.height;
		cachedStyles = null;
		cachedView = null;
		cachedBoxes = null;
		cachedNodeRects = null;
		cachedExtraRules = null;
		cachedRootW = ctx.width;
		cachedRootH = ctx.height;
	}

	static inline function isExtraProp(p:String):Bool {
		return p == "scroll-behavior" || p == "zoom" || p == "writing-mode"
			|| StringTools.startsWith(p, "scroll-margin")
			|| StringTools.startsWith(p, "scroll-padding");
	}

	static function collectExtraFromText(cssText:String, out:Array<{selectors:Array<helder.engine.css.CssSelector>, decls:Array<{prop:String, val:String}>}>) {
		if (cssText == null || cssText == "") return;
		if (cssText.indexOf("scroll-margin") < 0 && cssText.indexOf("scroll-padding") < 0
			&& cssText.indexOf("scroll-behavior") < 0 && cssText.indexOf("zoom") < 0
			&& cssText.indexOf("writing-mode") < 0) return;
		function walkRules(rules:Array<helder.core.css.CssRule>) {
			for (r in rules) switch r {
				case Qualified(prelude, declarations, items):
					var decls:Array<{prop:String, val:String}> = [];
					for (d in declarations) {
						var pn = helder.core.css.Css.lower(d.name);
						if (isExtraProp(pn)) decls.push({prop: pn, val: StringTools.trim(helder.core.css.Css.serialize(d.value))});
					}
					for (item in items) switch item {
						case Declarations(ds):
							for (d in ds) {
								var pn = helder.core.css.Css.lower(d.name);
								if (isExtraProp(pn)) decls.push({prop: pn, val: StringTools.trim(helder.core.css.Css.serialize(d.value))});
							}
						case _:
					}
					if (decls.length > 0) {
						var sels = helder.engine.css.CssSelector.parse(StringTools.trim(helder.core.css.Css.serialize(prelude)));
						if (sels != null && sels.length > 0) out.push({selectors: sels, decls: decls});
					}
				case At(name, prelude, body) if (body != null):
					var an = helder.core.css.Css.lower(name);
					if (an == "media") {
						var mq = helder.engine.css.CssMedia.parse(prelude);
						if (mq == null || mq.matches(Frames.context())) walkRules(body);
					} else if (an == "layer" || an == "supports") {
						walkRules(body);
					}
				case _:
			}
		}
		walkRules(helder.core.css.Css.sheet(cssText));
	}

	static function ensureExtraRules(doc:Document):Array<{selectors:Array<helder.engine.css.CssSelector>, decls:Array<{prop:String, val:String}>}> {
		checkCache(doc);
		if (cachedExtraRules != null) return cachedExtraRules;
		var rules:Array<{selectors:Array<helder.engine.css.CssSelector>, decls:Array<{prop:String, val:String}>}> = [];
		var ovMap = new haxe.ds.ObjectMap<Element, CssOmSheet>();
		for (ov in CssOmSheet.collectOverrides(doc)) ovMap.set(ov.el, ov.sheet);
		function walkDom(n:Node) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (el.localName == "style") {
					var om = ovMap.get(el);
					if (om != null) {
						if (!om.disabled) {
							om.syncCssText();
							collectExtraFromText(om.cssText, rules);
						}
					} else {
						collectExtraFromText(el.textContent, rules);
					}
				}
			}
			var c = n.firstChild;
			while (c != null) {
				walkDom(c);
				c = c.nextSibling;
			}
		}
		walkDom(doc);
		for (s in doc.adoptedStyleSheets) {
			if (!s.disabled) collectExtraFromText(s.text, rules);
		}
		cachedExtraRules = rules;
		return rules;
	}

	static function parseLen(tok:String, basis:Float):Float {
		var t = helder.core.css.Css.lower(StringTools.trim(tok));
		if (t == "auto" || t == "0" || t == "") return 0.0;
		if (StringTools.endsWith(t, "px")) {
			var v = Std.parseFloat(t.substr(0, t.length - 2));
			return Math.isNaN(v) ? 0.0 : v;
		}
		if (StringTools.endsWith(t, "%")) {
			var v = Std.parseFloat(t.substr(0, t.length - 1));
			return Math.isNaN(v) ? 0.0 : v * basis / 100.0;
		}
		var v = Std.parseFloat(t);
		return Math.isNaN(v) ? 0.0 : v;
	}

	static function applyBoxFour(arr:Array<Float>, prop:String, val:String, bw:Float, bh:Float) {
		var parts = [for (p in StringTools.trim(val).split(" ")) if (p != "") p];
		if (parts.length == 0) return;
		if (prop == "scroll-margin" || prop == "scroll-padding") {
			var t = parseLen(parts[0], bh);
			var r = parts.length > 1 ? parseLen(parts[1], bw) : t;
			var b = parts.length > 2 ? parseLen(parts[2], bh) : t;
			var l = parts.length > 3 ? parseLen(parts[3], bw) : r;
			arr[0] = t; arr[1] = r; arr[2] = b; arr[3] = l;
		} else if (StringTools.endsWith(prop, "-top") || StringTools.endsWith(prop, "-block-start")) {
			arr[0] = parseLen(parts[0], bh);
		} else if (StringTools.endsWith(prop, "-right") || StringTools.endsWith(prop, "-inline-end")) {
			arr[1] = parseLen(parts[0], bw);
		} else if (StringTools.endsWith(prop, "-bottom") || StringTools.endsWith(prop, "-block-end")) {
			arr[2] = parseLen(parts[0], bh);
		} else if (StringTools.endsWith(prop, "-left") || StringTools.endsWith(prop, "-inline-start")) {
			arr[3] = parseLen(parts[0], bw);
		} else if (StringTools.endsWith(prop, "-block")) {
			var a = parseLen(parts[0], bh);
			arr[0] = a;
			arr[2] = parts.length > 1 ? parseLen(parts[1], bh) : a;
		} else if (StringTools.endsWith(prop, "-inline")) {
			var a = parseLen(parts[0], bw);
			arr[3] = a;
			arr[1] = parts.length > 1 ? parseLen(parts[1], bw) : a;
		}
	}

	static function parseZoom(val:String):Float {
		var t = helder.core.css.Css.lower(StringTools.trim(val));
		if (t == "normal" || t == "reset" || t == "initial" || t == "unset") return 1.0;
		if (StringTools.endsWith(t, "%")) {
			var v = Std.parseFloat(t.substr(0, t.length - 1));
			return !Math.isNaN(v) && v > 0 ? v / 100.0 : 1.0;
		}
		var v = Std.parseFloat(t);
		return !Math.isNaN(v) && v > 0 ? v : 1.0;
	}

	static function extraPropsFor(el:Element, doc:Document, bw:Float, bh:Float):{sm:Array<Float>, sp:Array<Float>, sb:String, zoom:Float, wm:Null<String>} {
		var sm = [0.0, 0.0, 0.0, 0.0];
		var sp = [0.0, 0.0, 0.0, 0.0];
		var sb = "auto";
		var zoom = 1.0;
		var wm:Null<String> = null;
		inline function applyDecl(prop:String, val:String) {
			if (StringTools.startsWith(prop, "scroll-margin")) applyBoxFour(sm, prop, val, bw, bh);
			else if (StringTools.startsWith(prop, "scroll-padding")) applyBoxFour(sp, prop, val, bw, bh);
			else if (prop == "scroll-behavior") {
				var lv = helder.core.css.Css.lower(StringTools.trim(val));
				if (lv == "auto" || lv == "smooth") sb = lv;
				else if (lv == "initial" || lv == "unset") sb = "auto";
			} else if (prop == "zoom") {
				zoom = parseZoom(val);
			} else if (prop == "writing-mode") {
				var lv = helder.core.css.Css.lower(StringTools.trim(val));
				if (lv == "horizontal-tb" || lv == "vertical-lr" || lv == "vertical-rl" || lv == "sideways-lr" || lv == "sideways-rl") wm = lv;
				else if (lv == "initial") wm = "horizontal-tb";
				else if (lv == "inherit" || lv == "unset") wm = null;
			}
		}
		var rules = ensureExtraRules(doc);
		for (r in rules) {
			if (helder.engine.css.CssMatcher.matchesAny(r.selectors, el)) {
				for (d in r.decls) applyDecl(d.prop, d.val);
			}
		}
		var inlineText = el.getAttribute("style");
		if (inlineText != null && (inlineText.indexOf("scroll-") >= 0 || inlineText.indexOf("zoom") >= 0 || inlineText.indexOf("writing-mode") >= 0)) {
			for (d in helder.core.css.Css.declarations(inlineText)) {
				var pn = helder.core.css.Css.lower(d.name);
				if (isExtraProp(pn)) applyDecl(pn, StringTools.trim(helder.core.css.Css.serialize(d.value)));
			}
		}
		var dynZoom = Styles.extraInlineZoom.get(el);
		if (dynZoom != null) zoom = parseZoom(dynZoom);
		return {sm: sm, sp: sp, sb: sb, zoom: zoom, wm: wm};
	}

	static function extraScrollBehavior(el:Element, doc:Document):String {
		var raw:Null<String> = null;
		var rules = ensureExtraRules(doc);
		for (r in rules) {
			if (helder.engine.css.CssMatcher.matchesAny(r.selectors, el)) {
				for (d in r.decls) if (d.prop == "scroll-behavior") raw = helder.core.css.Css.lower(StringTools.trim(d.val));
			}
		}
		var inlineText = el.getAttribute("style");
		if (inlineText != null && inlineText.indexOf("scroll-behavior") >= 0) {
			for (d in helder.core.css.Css.declarations(inlineText)) {
				if (helder.core.css.Css.lower(d.name) == "scroll-behavior") {
					raw = helder.core.css.Css.lower(StringTools.trim(helder.core.css.Css.serialize(d.value)));
				}
			}
		}
		if (raw == "auto" || raw == "smooth") return raw;
		if (raw == "inherit") return el.parentElement != null ? extraScrollBehavior(el.parentElement, doc) : "auto";
		return "auto";
	}

	static inline function livePage(doc:Document):Null<helder.engine.ui.Page> {
		return doc.host != null ? helder.engine.ui.Page.of(doc) : null;
	}

	static function fastComputed(doc:Document, el:Element, name:String):Null<String> {
		if (!el.isConnected) return null;
		if (name == "width" || name == "height" || name == "transform" || name == "transform-origin"
			|| name == "perspective-origin" || name == "grid-template-columns" || name == "grid-template-rows"
			|| @:privateAccess Styles.LAID.exists(name)) return null;
		var page = livePage(doc);
		if (page == null || page.view.styles == null) return null;
		@:privateAccess {
			if (page.sizing != null) page.sizing();
			if (page.width != page.laidWidth || page.height != page.laidHeight) return null;
		}
		if (!Std.isOfType(page.view.styles, helder.engine.ui.box.CascadeStyles)) return null;
		var view = page.view;
		if (view.motion != null && view.motion.shown(el) != null) return null;
		var cs:helder.engine.ui.box.CascadeStyles = cast view.styles;
		if (cs.css.containers()) return null;
		var ch = @:privateAccess view.changes;
		if (ch != null) {
			if (ch.sheetsChanged || ch.hosts.length > 0) return null;
			if (ch.restyle.dirty()) {
				if (!Std.isOfType(ch.restyle, helder.engine.css.CssRestyle)) return null;
				var cr:helder.engine.css.CssRestyle = cast ch.restyle;
				var cur:Null<Element> = el;
				while (cur != null) {
					if (cr.isMarked(cur)) return null;
					cur = Node.shadows == null ? cur.parentElement : helder.engine.dom.Slots.flatParentElement(cur);
				}
			}
		}
		var cached = cs.css.cached(el);
		return cached != null ? cached.text(name) : null;
	}

	static function syncHost(doc:Document) {
		if (doc != Dom.document) {
			livePage(doc)?.settle();
			return;
		}
		var ctx = Frames.context();
		var gv = StyleSheetData.globalVersion;
		if (syncedDoc == doc && syncedHost == doc.host && syncedVer == doc.version
			&& syncedSheetVer == doc.sheetVersion && syncedGlobalSheetVer == gv
			&& syncedShadowVer == doc.shadowVersion && syncedVW == ctx.width && syncedVH == ctx.height) {
			return;
		}
		var page = livePage(doc);
		if (page != null) page.syncView();
		syncedDoc = doc;
		syncedHost = doc.host;
		syncedVer = doc.version;
		syncedSheetVer = doc.sheetVersion;
		syncedGlobalSheetVer = StyleSheetData.globalVersion;
		syncedShadowVer = doc.shadowVersion;
		syncedVW = ctx.width;
		syncedVH = ctx.height;
	}

	static function around(el:Element):{parent:Null<Element>, clips:Int} {
		inline function clips(x:String, y:String):Int
			return (x == "visible" ? 0 : 1) | (y == "visible" ? 0 : 2);
		@:privateAccess {
			var page = livePage(el.ownerDocument), up = Frames.composedParentEl(el);
			if (page == null) {
				var m = Frames.metricsOf(el);
				return m == null ? {parent: up, clips: 0} : {parent: Frames.containingBlockElement(el, m), clips: m.isInline ? 0 : clips(m.overflowX, m.overflowY)};
			}
			function style(e:Element):Null<helder.engine.ui.box.BoxStyle> {
				for (b in page.view.boxesOf(e)) if (b.pseudo == null) return b.style;
				return null;
			}
			var s = style(el);
			if (s == null) return {parent: up, clips: 0};
			if (s.position == "fixed") up = null;
			else if (s.position == "absolute") while (up != null) {
				var p = style(up);
				if (p != null && (p.position != "static" || p.transformed)) break;
				up = Frames.composedParentEl(up);
			}
			return {parent: up, clips: clips(s.overflowX, s.overflowY)};
		}
	}

	static function ensureStyles(doc:Document):helder.engine.css.CssStyles {
		checkCache(doc);
		if (cachedStyles != null) return cachedStyles;
		var page = livePage(doc);
		if (page != null) {
			var v = page.syncView();
			Styles.liveReuseCount++;
			cachedVer = doc.version;
			cachedSheetVer = doc.sheetVersion;
			cachedGlobalSheetVer = StyleSheetData.globalVersion;
			cachedShadowVer = doc.shadowVersion;
		cachedStateVer = doc.stateVersion;
			if (Std.isOfType(v.styles, helder.engine.ui.box.CascadeStyles)) {
				cachedStyles = (cast v.styles : helder.engine.ui.box.CascadeStyles).css;
				return cachedStyles;
			}
		}
		var ctx = Frames.context();
		cachedStyles = helder.engine.css.CssCascade.styles(doc, {
			media: ctx,
			viewport: {width: ctx.width, height: ctx.height},
			url: doc.url,
			load: Styles.load,
			hints: true
		});
		// (a container query reads its container as laid out: the layout's styles)
		if (cachedStyles.containers()) {
			cachedStyles = null;
			ensureLayout(doc);
		}
		return cachedStyles;
	}

	static function ensureLayout(doc:Document):helder.engine.ui.box.DocumentView {
		checkCache(doc);
		if (cachedView != null) return cachedView;
		var ctx = Frames.context();
		var page = livePage(doc);
		var v:helder.engine.ui.box.DocumentView = if (page != null) {
			Styles.liveReuseCount++;
			page.syncView();
		} else {
			var view = helder.engine.ui.box.DocumentView.html(doc, {
				media: ctx,
				viewport: {width: ctx.width, height: ctx.height},
				url: doc.url,
				load: Styles.load,
				image: Styles.image
			});
			view.layout(ctx.width, ctx.height);
			view;
		};
		// Sync version counters after DocumentView.html / syncView (UA controls like <details> may bump doc.version/shadowVersion)
		cachedVer = doc.version;
		cachedSheetVer = doc.sheetVersion;
		cachedGlobalSheetVer = StyleSheetData.globalVersion;
		cachedShadowVer = doc.shadowVersion;
		cachedStateVer = doc.stateVersion;
		cachedView = v;
		// Share cascade styles from layout view if available
		if (cachedStyles == null && Std.isOfType(v.styles, helder.engine.ui.box.CascadeStyles)) {
			cachedStyles = (cast v.styles : helder.engine.ui.box.CascadeStyles).css;
		}
		cachedBoxes = new haxe.ds.ObjectMap();
		cachedNodeRects = new haxe.ds.ObjectMap();
		var vw = page != null ? page.width : ctx.width;
		var vh = page != null ? page.height : ctx.height;
		cachedRootW = vw;
		cachedRootH = vh;
		if (v.root >= 0) {
			var rootBounds = walkFragments(v.fragments, v.root, 0.0, 0.0, vw, 0.0, 0.0, vw, vh, false, v, doc, "horizontal-tb");
			cachedRootW = Math.max(vw, rootBounds.maxX);
			cachedRootH = Math.max(vh, rootBounds.maxY);
			// CSSOM View: <table> box metrics reflect the table wrapper box (table grid + <caption> margin boxes)
			for (el => bm in cachedBoxes) {
				if (el.localName == "table" && bm.rects.length > 0) {
					var r = bm.rects[0];
					var minX = r[0], minY = r[1], maxX = r[0] + r[2], maxY = r[1] + r[3];
					var hasZeroTable = r[2] == 0 && r[3] == 0;
					var hasCap = false;
					var ch = el.firstChild;
					while (ch != null) {
						if (ch.nodeType == Node.ELEMENT_NODE && (cast ch : Element).localName == "caption") {
							var cm = cachedBoxes.get(cast ch);
							if (cm != null && cm.rects.length > 0) {
								var cr = cm.rects[0];
								var cx0 = cr[0] - cm.margin[3], cy0 = cr[1] - cm.margin[0];
								var cx1 = cr[0] + cr[2] + cm.margin[1], cy1 = cr[1] + cr[3] + cm.margin[2];
								if (!hasCap && hasZeroTable) {
									minX = cx0; minY = cy0; maxX = cx1; maxY = cy1;
								} else {
									if (cx0 < minX) minX = cx0;
									if (cy0 < minY) minY = cy0;
									if (cx1 > maxX) maxX = cx1;
									if (cy1 > maxY) maxY = cy1;
								}
								hasCap = true;
							}
						}
						ch = ch.nextSibling;
					}
					if (hasCap) {
						bm.rects[0] = [minX, minY, Math.max(0.0, maxX - minX), Math.max(0.0, maxY - minY)];
					}
				}
			}
		}
		// (with the boxes there: what scroll timelines read)
		if (cachedStyles != null) Animations.syncDoc(doc, cachedStyles, false);
		return v;
	}

	static function walkFragments(f:helder.engine.ui.box.Fragments, id:Int, ox:Float, oy:Float, cbW:Float,
			pContL:Float, pContT:Float, pContW:Float, pContH:Float, pIsFlex:Bool,
			v:helder.engine.ui.box.DocumentView, doc:Document, parentWm:String):Extent {
		var fx = ox + f.x(id);
		var fy = oy + f.y(id);
		var fw = f.width(id);
		var fh = f.height(id);
		var kind = f.kind(id);

		var box = kind != helder.engine.ui.box.Fragments.LINE ? f.box(id) : null;
		var node = box != null ? helder.engine.ui.box.BoxTree.nodeOf(box) : null;
		var isPrimary = box != null && box.pseudo == null && node != null;
		var isEl = isPrimary && node.nodeType == Node.ELEMENT_NODE;

		var bTop = 0.0, bRight = 0.0, bBottom = 0.0, bLeft = 0.0;
		var pTop = 0.0, pRight = 0.0, pBottom = 0.0, pLeft = 0.0;
		var mTop = 0.0, mRight = 0.0, mBottom = 0.0, mLeft = 0.0;
		var ovX = "visible", ovY = "visible";
		var wm = parentWm, dir = "ltr";
		var isScrollCont = false;
		var isScrollX = false, isScrollY = false;
		var isFixedCb = false;

		if (box != null && box.style != null) {
			var st = box.style;
			bTop = st.borderPx(0);
			bRight = st.borderPx(1);
			bBottom = st.borderPx(2);
			bLeft = st.borderPx(3);
			pTop = st.padding.length > 0 ? helder.engine.ui.box.Len.Lens.resolve(st.padding[0], cbW, 0.0) : st.paddingPx(0);
			pRight = st.padding.length > 1 ? helder.engine.ui.box.Len.Lens.resolve(st.padding[1], cbW, 0.0) : st.paddingPx(1);
			pBottom = st.padding.length > 2 ? helder.engine.ui.box.Len.Lens.resolve(st.padding[2], cbW, 0.0) : st.paddingPx(2);
			pLeft = st.padding.length > 3 ? helder.engine.ui.box.Len.Lens.resolve(st.padding[3], cbW, 0.0) : st.paddingPx(3);
			mTop = st.margin.length > 0 ? helder.engine.ui.box.Len.Lens.resolve(st.margin[0], cbW, 0.0) : 0.0;
			mRight = st.margin.length > 1 ? helder.engine.ui.box.Len.Lens.resolve(st.margin[1], cbW, 0.0) : 0.0;
			mBottom = st.margin.length > 2 ? helder.engine.ui.box.Len.Lens.resolve(st.margin[2], cbW, 0.0) : 0.0;
			mLeft = st.margin.length > 3 ? helder.engine.ui.box.Len.Lens.resolve(st.margin[3], cbW, 0.0) : 0.0;
			var css = st.css;
			if (css != null) {
				if (css.text("margin-left") == "auto") mLeft = Math.max(0.0, fx - pContL);
				if (css.text("margin-right") == "auto") mRight = Math.max(0.0, (pContL + pContW) - (fx + fw));
				if (pIsFlex) {
					if (css.text("margin-top") == "auto") mTop = Math.max(0.0, fy - pContT);
					if (css.text("margin-bottom") == "auto") mBottom = Math.max(0.0, (pContT + pContH) - (fy + fh));
				}
				ovX = css.text("overflow-x");
				ovY = css.text("overflow-y");
				var wmVal = css.text("writing-mode");
				if (wmVal != "") wm = wmVal;
				var dirVal = css.text("direction");
				if (dirVal != "") dir = dirVal;
				var tf = css.text("transform");
				var fl = css.text("filter");
				var ps = css.text("perspective");
				var ct = css.text("contain");
				isFixedCb = (tf != "" && tf != "none") || (fl != "" && fl != "none") || (ps != "" && ps != "none")
					|| ct.indexOf("paint") >= 0 || ct.indexOf("layout") >= 0 || ct == "strict" || ct == "content";
			}
			isScrollX = ovX == "auto" || ovX == "scroll" || ovX == "hidden";
			isScrollY = ovY == "auto" || ovY == "scroll" || ovY == "hidden";
			isScrollCont = isScrollX || isScrollY;
		}

		var padL = fx + bLeft;
		var padT = fy + bTop;
		var padW = Math.max(0.0, fw - bLeft - bRight);
		var padH = Math.max(0.0, fh - bTop - bBottom);
		var childCbW = Math.max(0.0, padW - pLeft - pRight);
		var childCbH = Math.max(0.0, padH - pTop - pBottom);
		var contL = padL + pLeft;
		var contT = padT + pTop;
		var curIsFlex = box != null && box.style != null && box.style.inner == helder.engine.ui.box.BoxStyle.FLEX;

		var extra = isEl ? extraPropsFor(cast node, doc, padW, padH) : null;
		if (extra != null && extra.wm != null) wm = extra.wm;

		var childMinX = padL;
		var childMinY = padT;
		var childMaxX = padL + padW;
		var childMaxY = padT + padH;

		var c = f.first(id);
		while (c >= 0) {
			var cb = walkFragments(f, c, fx, fy, childCbW, contL, contT, childCbW, childCbH, curIsFlex, v, doc, wm);
			// (Overflow 3 §2.2: what a scroll container's children leave below them too)
			if (isScrollCont && f.kind(c) != helder.engine.ui.box.Fragments.LINE) {
				var st = f.box(c)?.style;
				if (st != null && st.margin.length > 2 && st.position != "absolute" && st.position != "fixed")
					childMaxY = Math.max(childMaxY, fy + f.y(c) + f.height(c) + helder.engine.ui.box.Len.Lens.resolve(st.margin[2], childCbW, 0.0));
			}
			if (cb.minX < childMinX) childMinX = cb.minX;
			if (cb.minY < childMinY) childMinY = cb.minY;
			if (cb.maxX > childMaxX) childMaxX = cb.maxX;
			if (cb.maxY > childMaxY) childMaxY = cb.maxY;
			c = f.next(c);
		}

		if (isPrimary && node != null) {
			var nList = cachedNodeRects.get(node);
			if (nList == null) cachedNodeRects.set(node, nList = []);
			nList.push([fx, fy, fw, fh]);
		}

		if (isEl) {
			var el:Element = cast node;
			var st = box.style;
			var css = st != null ? st.css : null;
			var pos = css != null ? css.text("position") : "static";
			var isInline = st != null && st.outer == helder.engine.ui.box.BoxStyle.INLINE
				&& st.inner == helder.engine.ui.box.BoxStyle.FLOW
				&& box.content == null && box.image == null && box.svg == null;
			var tag = el.localName;
			var isTableOrCell = tag == "table" || tag == "td" || tag == "th";
			var rtl = dir == "rtl";
			var isVert = wm == "vertical-lr" || wm == "vertical-rl" || wm == "sideways-lr" || wm == "sideways-rl";
			var scrollToLeft = (!isVert && rtl) || wm == "vertical-rl" || wm == "sideways-rl";
			var scrollToTop = isVert && ((wm == "sideways-lr" && !rtl) || (wm != "sideways-lr" && rtl));
			if (st != null && st.inner == helder.engine.ui.box.BoxStyle.FLEX && css != null) {
				var fd = css.text("flex-direction");
				var fwProp = css.text("flex-wrap");
				var mainIsVert = (fd == "row" || fd == "row-reverse" || fd == "") == isVert;
				if (fd == "row-reverse" || fd == "column-reverse") {
					if (mainIsVert) scrollToTop = !scrollToTop else scrollToLeft = !scrollToLeft;
				}
				if (fwProp == "wrap-reverse") {
					if (mainIsVert) scrollToLeft = !scrollToLeft else scrollToTop = !scrollToTop;
				}
			}
			var useLeftOverflow = scrollToLeft && (!isVert || childMinX < padL);
			var useTopOverflow = scrollToTop && (!isVert || childMinY < padT);
			var sw = useLeftOverflow ? Math.max(padW, (padL + padW) - childMinX) : Math.max(padW, childMaxX - padL);
			var sh = useTopOverflow ? Math.max(padH, (padT + padH) - childMinY) : Math.max(padH, childMaxY - padT);
			var cMinX = useLeftOverflow ? Math.min(padL, childMinX) : padL;
			var cMinY = useTopOverflow ? Math.min(padT, childMinY) : padT;
			var sOrigX = scrollToLeft ? -Math.max(0.0, sw - padW) : 0.0;
			var sOrigY = scrollToTop ? -Math.max(0.0, sh - padH) : 0.0;

			var existing = cachedBoxes.get(el);
			if (existing == null) {
				cachedBoxes.set(el, {
					rects: [[fx, fy, fw, fh]],
					border: [bTop, bRight, bBottom, bLeft],
					padding: [pTop, pRight, pBottom, pLeft],
					margin: [mTop, mRight, mBottom, mLeft],
					scrollMargin: extra.sm,
					scrollPadding: extra.sp,
					scrollWidth: sw,
					scrollHeight: sh,
					scrollOriginX: sOrigX,
					scrollOriginY: sOrigY,
					contentMinX: cMinX,
					contentMinY: cMinY,
					writingMode: wm,
					direction: dir,
					isInline: isInline,
					isTableOrCell: isTableOrCell,
					isPositioned: pos != "" && pos != "static",
					isAbsolute: pos == "absolute",
					isFixed: pos == "fixed",
					isFixedCb: isFixedCb,
					isScrollContainer: isScrollCont,
					isScrollableX: isScrollX,
					isScrollableY: isScrollY,
					overflowX: ovX == "" ? "visible" : ovX,
					overflowY: ovY == "" ? "visible" : ovY,
					displayNone: st != null && st.none,
					displayContents: st != null && st.contents,
					zoom: extra.zoom
				});
			} else {
				existing.rects.push([fx, fy, fw, fh]);
				if (sw > existing.scrollWidth) existing.scrollWidth = sw;
				if (sh > existing.scrollHeight) existing.scrollHeight = sh;
			}
		}

		// A scroll container clips its descendants from expanding its parent's scrollable overflow
		if (isScrollCont || ovX == "clip" || ovY == "clip") {
			return {
				minX: fx,
				minY: fy,
				maxX: fx + fw,
				maxY: fy + fh
			};
		}
		return {
			minX: Math.min(fx, childMinX),
			minY: Math.min(fy, childMinY),
			maxX: Math.max(fx + fw, childMaxX),
			maxY: Math.max(fy + fh, childMaxY)
		};
	}

	static function metrics(el:Element):Null<Frames.BoxMetrics> {
		var doc = el.ownerDocument;
		if (doc == null || !el.isConnected) return null;
		ensureLayout(doc);
		return cachedBoxes == null ? null : cachedBoxes.get(el);
	}

	static function nodeRects(n:Node):Array<Array<Float>> {
		var doc = n.ownerDocument;
		if (doc == null || !n.isConnected) return [];
		ensureLayout(doc);
		return cachedNodeRects == null ? [] : (cachedNodeRects.get(n) ?? []);
	}

	static function rangeRects(r:helder.engine.dom.Range):Array<Array<Float>> {
		var doc = r.startContainer.nodeType == Node.DOCUMENT_NODE ? (cast r.startContainer : Document) : r.startContainer.ownerDocument;
		if (doc == null) return [];
		var v = ensureLayout(doc);
		var sel = v.selection({node: r.startContainer, offset: r.startOffset}, {node: r.endContainer, offset: r.endOffset});
		if (sel.length > 0) return [for (s in sel) [s.x, s.y, s.width, s.height]];
		if (r.collapsed) {
			var c = v.caret(r.startContainer, r.startOffset);
			if (c != null) return [[c.x, c.y, 0.0, c.height]];
		}
		// Fallback for element-level ranges
		if (r.startContainer == r.endContainer && r.startContainer.nodeType == Node.ELEMENT_NODE) {
			var out:Array<Array<Float>> = [];
			var child = r.startContainer.firstChild;
			var idx = 0;
			while (child != null) {
				if (idx >= r.startOffset && idx < r.endOffset) {
					for (b in nodeRects(child)) out.push(b);
				}
				child = child.nextSibling;
				idx++;
			}
			return out;
		}
		return [];
	}

	// an img's natural size (null: not loaded)
	static function picture(el:Element):Null<Array<Float>> {
		var doc = el.ownerDocument, src = el.getAttribute("src"), page = doc == null ? null : livePage(doc);
		if (page != null) for (b in page.view.boxesOf(el)) {
			if (b.image != null) return [b.image.width, b.image.height];
			if (b.svg != null) return [b.svg.width, b.svg.height];
		}
		var url = page != null || src == null || doc == null ? null : helder.core.url.Url.parse(src, helder.core.url.Url.parse(Locations.base(doc)))?.href();
		if (url == null) return null;
		var svg = helder.engine.ui.box.BoxImages.svg(url, Styles.load), b = svg != null ? null : helder.engine.ui.box.BoxImages.raster(url) ?? (Styles.image == null ? null : Styles.image(url));
		return svg != null ? [svg.width, svg.height] : b == null ? null : [b.width, b.height];
	}

	static function rootScrollSize(doc:Document):{w:Float, h:Float} {
		ensureLayout(doc);
		return {w: cachedRootW, h: cachedRootH};
	}

	static function elementsAt(doc:Document, x:Float, y:Float):Array<Element> {
		var v = ensureLayout(doc);
		var ws = Frames.getWinScroll(doc);
		var px = x + ws.x;
		var py = y + ws.y;
		var out:Array<Element> = [];
		var seen = new haxe.ds.ObjectMap<Element, Bool>();
		var f = v.fragments;

		inline function parseZ(css:Null<helder.engine.css.CssStyle>):{has:Bool, val:Int} {
			if (css == null) return {has: false, val: 0};
			var zt = css.text("z-index");
			if (zt == "" || zt == "auto") return {has: false, val: 0};
			var zi = Std.parseInt(zt);
			return zi == null ? {has: false, val: 0} : {has: true, val: zi};
		}

		inline function createsStackingContext(box:Null<helder.engine.ui.box.Box>, isRoot:Bool):{sc:Bool, z:Int, pos:Bool} {
			if (isRoot) return {sc: true, z: 0, pos: false};
			if (box == null || box.style == null || box.style.css == null) return {sc: false, z: 0, pos: false};
			var css = box.style.css;
			var posStr = css.text("position");
			var isPos = posStr != "" && posStr != "static";
			var z = parseZ(css);
			if (isPos && z.has) return {sc: true, z: z.val, pos: true};
			var tf = css.text("transform");
			var op = css.text("opacity");
			var iso = css.text("isolation");
			var fl = css.text("filter");
			var isSc = (tf != "" && tf != "none") || (op != "" && op != "1") || iso == "isolate" || (fl != "" && fl != "none");
			return {sc: isSc, z: z.has ? z.val : 0, pos: isPos};
		}

		// Collect hit elements in CSS 2.1 Appendix E paint order, then reverse for topmost-first
		var paintOrder:Array<Element> = [];

		function emitSelf(id:Int, fx:Float, fy:Float) {
			if (f.kind(id) == helder.engine.ui.box.Fragments.LINE) return;
			var box = f.box(id);
			var node = box != null ? helder.engine.ui.box.BoxTree.nodeOf(box) : null;
			if (node != null && node.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast node;
				var tag = el.localName;
				if (tag == "tr" || tag == "tbody" || tag == "thead" || tag == "tfoot") return;
				var fw = f.width(id), fh = f.height(id);
				if (px >= fx && px < fx + fw && py >= fy && py < fy + fh) {
					var css = box.style != null ? box.style.css : null;
					var pe = css != null ? css.text("pointer-events") : "";
					var vis = css != null ? css.text("visibility") : "";
					if (pe != "none" && vis != "hidden" && vis != "collapse") {
						paintOrder.push(el);
					}
				}
			}
		}

		function paintStackingContext(scId:Int, ox:Float, oy:Float) {
			var fx = ox + f.x(scId);
			var fy = oy + f.y(scId);
			var negSc:Array<StackItem> = [];
			var posSc:Array<StackItem> = [];
			var posAuto:Array<{id:Int, ox:Float, oy:Float}> = [];
			var normalFlow:Array<{id:Int, fx:Float, fy:Float}> = [];
			var seq = 0;

			function collectDesc(id:Int, pox:Float, poy:Float) {
				var c = f.first(id);
				while (c >= 0) {
					var cbox = f.kind(c) != helder.engine.ui.box.Fragments.LINE ? f.box(c) : null;
					var info = createsStackingContext(cbox, false);
					if (info.sc) {
						if (info.z < 0) negSc.push({id: c, ox: pox, oy: poy, z: info.z, ord: seq++});
						else if (info.z > 0) posSc.push({id: c, ox: pox, oy: poy, z: info.z, ord: seq++});
						else posAuto.push({id: c, ox: pox, oy: poy});
					} else if (info.pos) {
						posAuto.push({id: c, ox: pox, oy: poy});
					} else {
						var cfx = pox + f.x(c);
						var cfy = poy + f.y(c);
						normalFlow.push({id: c, fx: cfx, fy: cfy});
						collectDesc(c, cfx, cfy);
					}
					c = f.next(c);
				}
			}

			collectDesc(scId, fx, fy);

			// 1. Background/border of this stacking context
			emitSelf(scId, fx, fy);
			// 2. Negative z-index child stacking contexts (ascending)
			negSc.sort((a, b) -> a.z != b.z ? a.z - b.z : a.ord - b.ord);
			for (item in negSc) paintStackingContext(item.id, item.ox, item.oy);
			// 3. Normal flow descendants
			for (item in normalFlow) emitSelf(item.id, item.fx, item.fy);
			// 4. Positioned z-index: auto / 0 descendants & stacking contexts
			for (item in posAuto) paintStackingContext(item.id, item.ox, item.oy);
			// 5. Positive z-index child stacking contexts (ascending)
			posSc.sort((a, b) -> a.z != b.z ? a.z - b.z : a.ord - b.ord);
			for (item in posSc) paintStackingContext(item.id, item.ox, item.oy);
		}

		if (v.root >= 0) paintStackingContext(v.root, 0.0, 0.0);
		var i = paintOrder.length - 1;
		while (i >= 0) {
			var el = paintOrder[i];
			if (!seen.exists(el)) {
				seen.set(el, true);
				out.push(el);
			}
			i--;
		}
		// Ensure documentElement is at the bottom of the stack when inside the viewport
		var rootEl = doc.documentElement;
		if (rootEl != null && !seen.exists(rootEl)) {
			var styles = ensureStyles(doc);
			var rcss = styles.computed(rootEl);
			if (rcss.text("display") != "none" && rcss.text("pointer-events") != "none") {
				out.push(rootEl);
			}
		}
		return out;
	}

	static function caretAt(doc:Document, x:Float, y:Float):Null<{node:Node, offset:Int, rect:Array<Float>}> {
		var v = ensureLayout(doc);
		var ws = Frames.getWinScroll(doc);
		var px = x + ws.x;
		var py = y + ws.y;
		var els = elementsAt(doc, x, y);
		if (els.length > 0) {
			var topEl = els[0];
			if (topEl.localName == "textarea" || topEl.localName == "input") {
				var textVal = topEl.localName == "textarea"
					? topEl.textContent
					: (topEl.getAttribute("value") ?? "");
				var m = metrics(topEl);
				var off = 0;
				if (m != null && m.rects.length > 0 && textVal.length > 0) {
					var r = m.rects[0];
					var contentL = r[0] + m.border[3] + m.padding[3];
					var contentT = r[1] + m.border[0] + m.padding[0];
					var lineH = 18.0;
					var relX = px - contentL;
					var relY = py - contentT;
					if (relY > lineH) {
						off = textVal.length;
					} else if (relX <= 4.0) {
						off = 0;
					} else {
						var approx = Std.int(Math.round(relX / 8.0));
						off = approx < 0 ? 0 : (approx > textVal.length ? textVal.length : approx);
					}
				}
				return {node: topEl, offset: off, rect: [x, y, 0.0, 16.0]};
			}
		}
		var hit = v.hit(px, py);
		if (hit != null) {
			// If hit is a text node inside <textarea>, retarget to the <textarea> element per CSSOM View
			var p = hit.node.parentElement;
			if (p != null && p.localName == "textarea") {
				var off = hit.offset < 0 ? 0 : hit.offset;
				return {node: p, offset: off, rect: [x, y, 0.0, 16.0]};
			}
			var off = hit.offset < 0 ? 0 : hit.offset;
			var c = v.caret(hit.node, off);
			var rect = c != null ? [c.x - ws.x, c.y - ws.y, 0.0, c.height] : [x, y, 0.0, 16.0];
			return {node: hit.node, offset: off, rect: rect};
		}
		if (els.length > 0) return {node: els[0], offset: 0, rect: [x, y, 0.0, 16.0]};
		return null;
	}

	static function normalizePseudo(pseudo:Null<String>):Null<String> {
		if (pseudo == null || pseudo == "") return null;
		var p = pseudo;
		if (StringTools.startsWith(p, "::")) p = p.substr(2)
		else if (StringTools.startsWith(p, ":")) p = p.substr(1);
		var lp = p.indexOf("(");
		if (lp < 0) return Styles.unescapeCssIdent(p).toLowerCase();
		var fn = Styles.unescapeCssIdent(p.substr(0, lp)).toLowerCase();
		var inside = p.substr(lp + 1);
		if (StringTools.endsWith(inside, ")")) inside = inside.substr(0, inside.length - 1);
		var argIdent = Styles.unescapeCssIdent(StringTools.trim(inside));
		return '$fn($argIdent)';
	}

	static function fmtPx(v:Float):String {
		var r = Math.round(v * 1000.0) / 1000.0;
		if (r == 0) r = 0.0;
		return Std.string(r) + "px";
	}

	static function parsePxVal(s:String):Float {
		if (s == null || !StringTools.endsWith(s, "px")) return Math.NaN;
		return Std.parseFloat(s.substr(0, s.length - 2));
	}

	static function parsePctVal(s:String):Float {
		if (s == null || !StringTools.endsWith(s, "%")) return Math.NaN;
		return Std.parseFloat(s.substr(0, s.length - 1));
	}

	static final SYSTEM_COLORS:Map<String, String> = [
		"accentcolor" => "rgb(0, 122, 255)",
		"accentcolortext" => "rgb(255, 255, 255)",
		"activetext" => "rgb(255, 0, 0)",
		"buttonborder" => "rgb(118, 118, 118)",
		"buttonface" => "rgb(239, 239, 239)",
		"buttontext" => "rgb(0, 0, 0)",
		"canvas" => "rgb(255, 255, 255)",
		"canvastext" => "rgb(0, 0, 0)",
		"field" => "rgb(255, 255, 255)",
		"fieldtext" => "rgb(0, 0, 0)",
		"graytext" => "rgb(128, 128, 128)",
		"highlight" => "rgb(0, 120, 215)",
		"highlighttext" => "rgb(255, 255, 255)",
		"linktext" => "rgb(0, 0, 238)",
		"mark" => "rgb(255, 255, 0)",
		"marktext" => "rgb(0, 0, 0)",
		"selecteditem" => "rgb(0, 120, 215)",
		"selecteditemtext" => "rgb(255, 255, 255)",
		"visitedtext" => "rgb(85, 26, 139)",
		// Deprecated CSS2 system colors
		"activeborder" => "rgb(118, 118, 118)",
		"activecaption" => "rgb(0, 0, 0)",
		"appworkspace" => "rgb(255, 255, 255)",
		"background" => "rgb(255, 255, 255)",
		"buttonhighlight" => "rgb(239, 239, 239)",
		"buttonshadow" => "rgb(118, 118, 118)",
		"captiontext" => "rgb(0, 0, 0)",
		"inactiveborder" => "rgb(118, 118, 118)",
		"inactivecaption" => "rgb(255, 255, 255)",
		"inactivecaptiontext" => "rgb(128, 128, 128)",
		"infobackground" => "rgb(255, 255, 255)",
		"infotext" => "rgb(0, 0, 0)",
		"menu" => "rgb(255, 255, 255)",
		"menutext" => "rgb(0, 0, 0)",
		"scrollbar" => "rgb(255, 255, 255)",
		"threeddarkshadow" => "rgb(118, 118, 118)",
		"threedface" => "rgb(239, 239, 239)",
		"threedhighlight" => "rgb(118, 118, 118)",
		"threedlightshadow" => "rgb(118, 118, 118)",
		"threedshadow" => "rgb(118, 118, 118)",
		"window" => "rgb(255, 255, 255)",
		"windowframe" => "rgb(118, 118, 118)",
		"windowtext" => "rgb(0, 0, 0)"
	];

	static function resolveSystemColor(v:String):String {
		if (v == null || v == "") return v;
		var low = helder.core.css.Css.lower(StringTools.trim(v));
		return SYSTEM_COLORS.get(low) ?? v;
	}

	static function resolveShadowColors(v:String):String {
		if (v == null || v == "" || v == "none") return v;
		var parts = v.split(" ");
		var changed = false;
		for (i in 0...parts.length) {
			var low = helder.core.css.Css.lower(parts[i]);
			var mapped = SYSTEM_COLORS.get(low);
			if (mapped != null) {
				parts[i] = mapped;
				changed = true;
			}
		}
		return changed ? parts.join(" ") : v;
	}

	static function isColorProp(prop:String):Bool {
		return prop == "color" || prop == "background-color" || prop == "outline-color"
			|| prop == "caret-color" || prop == "text-decoration-color" || prop == "column-rule-color"
			|| prop == "accent-color" || prop == "fill" || prop == "stroke" || prop == "stop-color"
			|| (StringTools.startsWith(prop, "border-") && StringTools.endsWith(prop, "-color"));
	}

	static function hasDisplayNoneAncestor(el:Element, styles:helder.engine.css.CssStyles):Bool {
		var cur:Null<Element> = el;
		while (cur != null) {
			if (styles.computed(cur).text("display") == "none") return true;
			cur = cur.parentElement;
		}
		return false;
	}

	// Fast O(1) containing-block box from live DocumentHost (avoids walking the entire fragment tree)
	static function hostBox(cur:Element, contentBox:Bool):Null<Array<Float>> {
		var doc = cur.ownerDocument;
		var host = doc?.host;
		if (host == null) return null;
		var l = host.layout(cur);
		if (l == null) return null;
		var pl = l[0] + l[7];
		var pt = l[1] + l[4];
		if (!contentBox) return [pl, pt, Math.max(0.0, l[2] - l[7] - l[5]), Math.max(0.0, l[3] - l[4] - l[6])];
		return [pl, pt, l[8], l[9]];
	}

	// Containing block dimensions [left, top, width, height] for inset resolution
	static function containingBlockRect(el:Element, pos:String, styles:helder.engine.css.CssStyles):Array<Float> {
		var ctx = Frames.context();
		var hasHost = el.ownerDocument?.host != null;
		if (pos == "fixed") {
			var cur = el.parentElement;
			while (cur != null) {
				var cs = styles.computed(cur);
				var tf = cs.text("transform");
				var tr = cs.text("translate");
				var rt = cs.text("rotate");
				var sc = cs.text("scale");
				var fl = cs.text("filter");
				var bf = cs.text("backdrop-filter");
				var ps = cs.text("perspective");
				var ct = cs.text("contain");
				if ((tf != "" && tf != "none") || (tr != "" && tr != "none") || (rt != "" && rt != "none") || (sc != "" && sc != "none")
					|| (fl != "" && fl != "none") || (bf != "" && bf != "none") || (ps != "" && ps != "none")
					|| ct.indexOf("paint") >= 0 || ct.indexOf("layout") >= 0 || ct == "strict" || ct == "content") {
					if (hasHost) {
						var hb = hostBox(cur, false);
						if (hb != null) return hb;
					} else {
						var pm = metrics(cur);
						if (pm != null && pm.rects.length > 0) {
							var b = pm.rects[0];
							return [b[0] + pm.border[3], b[1] + pm.border[0],
								Math.max(0.0, b[2] - pm.border[3] - pm.border[1]),
								Math.max(0.0, b[3] - pm.border[0] - pm.border[2])];
						}
					}
				}
				cur = cur.parentElement;
			}
			return [0.0, 0.0, ctx.width, ctx.height];
		}
		if (pos == "absolute") {
			var cur = el.parentElement;
			while (cur != null) {
				var cs = styles.computed(cur);
				var p = cs.text("position");
				var tf = cs.text("transform");
				var bf = cs.text("backdrop-filter");
				var fl = cs.text("filter");
				var ps = cs.text("perspective");
				var ct = cs.text("contain");
				if ((p != "" && p != "static") || (tf != "" && tf != "none") || (bf != "" && bf != "none")
					|| (fl != "" && fl != "none") || (ps != "" && ps != "none")
					|| ct.indexOf("paint") >= 0 || ct.indexOf("layout") >= 0 || ct == "strict" || ct == "content") {
					if (hasHost) {
						var hb = hostBox(cur, false);
						if (hb != null) return hb;
					} else {
						var pm = metrics(cur);
						if (pm != null && pm.rects.length > 0) {
							var b = pm.rects[0];
							return [b[0] + pm.border[3], b[1] + pm.border[0],
								Math.max(0.0, b[2] - pm.border[3] - pm.border[1]),
								Math.max(0.0, b[3] - pm.border[0] - pm.border[2])];
						}
					}
				}
				cur = cur.parentElement;
			}
			return [0.0, 0.0, ctx.width, ctx.height];
		}
		if (pos == "sticky") {
			var cur = el.parentElement;
			while (cur != null) {
				var pm = metrics(cur);
				if (pm != null && pm.isScrollContainer && pm.rects.length > 0) {
					var b = pm.rects[0];
					return [
						b[0] + pm.border[3] + pm.padding[3],
						b[1] + pm.border[0] + pm.padding[0],
						Math.max(0.0, b[2] - pm.border[3] - pm.border[1] - pm.padding[3] - pm.padding[1]),
						Math.max(0.0, b[3] - pm.border[0] - pm.border[2] - pm.padding[0] - pm.padding[2])
					];
				}
				cur = cur.parentElement;
			}
			return [0.0, 0.0, ctx.width, ctx.height];
		}
		// relative: nearest block-container ancestor's content box
		var cur = el.parentElement;
		while (cur != null) {
			if (hasHost) {
				var cs = styles.computed(cur);
				var disp = cs.text("display");
				if (disp != "inline" && disp != "contents" && disp != "none") {
					var hb = hostBox(cur, true);
					if (hb != null) return hb;
				}
			} else {
				var pm = metrics(cur);
				if (pm != null && !pm.isInline && !pm.displayContents && pm.rects.length > 0) {
					var b = pm.rects[0];
					return [
						b[0] + pm.border[3] + pm.padding[3],
						b[1] + pm.border[0] + pm.padding[0],
						Math.max(0.0, b[2] - pm.border[3] - pm.border[1] - pm.padding[3] - pm.padding[1]),
						Math.max(0.0, b[3] - pm.border[0] - pm.border[2] - pm.padding[0] - pm.padding[2])
					];
				}
			}
			cur = cur.parentElement;
		}
		return [0.0, 0.0, ctx.width, ctx.height];
	}

	static function resolveInsetPx(raw:String, basis:Float):Float {
		var px = parsePxVal(raw);
		if (!Math.isNaN(px)) return px;
		var pct = parsePctVal(raw);
		if (!Math.isNaN(pct)) return pct * basis / 100.0;
		// (a computed mix of both, as it is written)
		var mix = ~/^calc\((-?[\d.]+)% ([+-]) ([\d.]+)px\)$/;
		return mix.match(raw) ? Std.parseFloat(mix.matched(1)) * basis / 100 + Std.parseFloat(mix.matched(3)) * (mix.matched(2) == "-" ? -1 : 1) : Math.NaN;
	}

	static final OPPOSITE = helder.core.Embed.map(["top" => "bottom", "bottom" => "top", "left" => "right", "right" => "left"]);

	static function lineHeight(style:helder.engine.css.CssStyle):String {
		var v = style.text("line-height");
		if (v == "" || v == "normal" || StringTools.endsWith(v, "px") || StringTools.endsWith(v, "%")) return v;
		var times = Std.parseFloat(v), size = parsePxVal(style.text("font-size"));
		return Math.isNaN(times) ? v : fmtPx(times * (Math.isNaN(size) ? 16.0 : size));
	}

	static function computed(el:Element, property:String, pseudo:Null<String>):String {
		var doc = el.ownerDocument;
		if (doc == null || !el.isConnected) return "";
		var styles = ensureStyles(doc);
		var pName = normalizePseudo(pseudo);
		var baseStyle = styles.computed(el, pName);
		var style = Styles.animateStyleHook != null ? Styles.animateStyleHook(doc, styles, el, pName, baseStyle) : baseStyle;
		var prop = StringTools.startsWith(property, "--") ? property : helder.core.css.Css.lower(property);
		var isAnimated = style != baseStyle && style.text(prop) != baseStyle.text(prop);

		if (prop == "scroll-behavior") {
			return extraScrollBehavior(el, doc);
		}
		if (prop == "page-break-before" || prop == "page-break-after") {
			var v = style.text(prop == "page-break-before" ? "break-before" : "break-after");
			return v == "page" ? "always" : v;
		}
		if (prop == "page-break-inside") {
			return style.text("break-inside");
		}
		if (prop == "stop-color") {
			var v = style.text(prop);
			return v == "" ? "rgb(0, 0, 0)" : resolveSystemColor(v);
		}
		if (prop == "stop-opacity") {
			var v = style.text(prop);
			return v == "" ? "1" : v;
		}
		if (prop == "caret-color") {
			var v = style.text(prop);
			if (v == "" || v == "auto") return resolveSystemColor(style.text("color"));
			return resolveSystemColor(v);
		}
		if (prop == "line-height") return lineHeight(style);
		if (prop == "font") return StringTools.replace(style.text(prop), ' / ${style.text("line-height")} ', ' / ${lineHeight(style)} ');
		if (pName != null && (pName == "before" || pName == "after") && (prop == "width" || prop == "height")) {
			var v = style.text(prop);
			var pct = parsePctVal(v);
			if (!Math.isNaN(pct) && !hasDisplayNoneAncestor(el, styles)) {
				var host:Null<Element> = el;
				var hm:Null<Frames.BoxMetrics> = null;
				while (host != null) {
					var m = metrics(host);
					if (m != null && m.rects.length > 0 && !m.displayContents) {
						hm = m;
						break;
					}
					host = host.parentElement;
				}
				if (hm != null) {
					var b = hm.rects[0];
					var basis = prop == "width"
						? Math.max(0.0, b[2] - hm.border[3] - hm.border[1] - hm.padding[3] - hm.padding[1])
						: Math.max(0.0, b[3] - hm.border[0] - hm.border[2] - hm.padding[0] - hm.padding[2]);
					return fmtPx(pct * basis / 100.0);
				}
			}
		}

		if (pName == null && !StringTools.startsWith(prop, "--")) {
			// CSSOM §9 / CSS Sizing 3: resolved value of min-width / min-height: auto
			if (prop == "min-width" || prop == "min-height") {
				var v = style.text(prop);
				if (v == "auto") {
					if (hasDisplayNoneAncestor(el, styles)) return "0px";
					var ar = style.text("aspect-ratio");
					if (ar != "" && ar != "auto") return "auto";
					var parent = el.parentElement;
					if (parent != null) {
						var pd = styles.computed(parent).text("display");
						if (pd == "flex" || pd == "inline-flex" || pd == "grid" || pd == "inline-grid") return "auto";
					}
					return "0px";
				}
				return v;
			}
			// Layout-backed resolved values (CSSOM §9) when element generates a box
			switch prop {
				case "width" | "height":
					if (isAnimated) {
						var av = style.text(prop);
						if (!StringTools.endsWith(av, "%") && !StringTools.startsWith(av, "calc(")) return av;
						var cb = containingBlockRect(el, style.text("position"), styles);
						var resolved = resolveInsetPx(av, prop == "width" ? cb[2] : cb[3]);
						if (!Math.isNaN(resolved)) return fmtPx(resolved);
						return av;
					}
					if (!hasDisplayNoneAncestor(el, styles)) {
						var m = metrics(el);
						if (m != null && m.rects.length > 0 && !m.isInline) {
							var b = m.rects[0];
							var borderBox = style.text("box-sizing") == "border-box";
							var val = if (prop == "width") {
								borderBox ? b[2] : Math.max(0.0, b[2] - m.border[3] - m.border[1] - m.padding[3] - m.padding[1]);
							} else {
								borderBox ? b[3] : Math.max(0.0, b[3] - m.border[0] - m.border[2] - m.padding[0] - m.padding[2]);
							};
							return fmtPx(val);
						}
					}
				case "padding-top" | "padding-right" | "padding-bottom" | "padding-left":
					if (isAnimated) {
						var av = style.text(prop);
						if (!StringTools.endsWith(av, "%") && !StringTools.startsWith(av, "calc(")) return av;
						var cb = containingBlockRect(el, style.text("position"), styles);
						var resolved = resolveInsetPx(av, cb[2]);
						if (!Math.isNaN(resolved)) return fmtPx(resolved);
						return av;
					}
					if (!hasDisplayNoneAncestor(el, styles)) {
						var m = metrics(el);
						if (m != null && m.rects.length > 0) {
							var side = prop == "padding-top" ? 0 : prop == "padding-right" ? 1 : prop == "padding-bottom" ? 2 : 3;
							return fmtPx(m.padding[side]);
						}
					}
				case "margin-top" | "margin-right" | "margin-bottom" | "margin-left":
					if (isAnimated) {
						var av = style.text(prop);
						if (!StringTools.endsWith(av, "%") && !StringTools.startsWith(av, "calc(")) return av;
						var cb = containingBlockRect(el, style.text("position"), styles);
						var resolved = resolveInsetPx(av, cb[2]);
						if (!Math.isNaN(resolved)) return fmtPx(resolved);
						return av;
					}
					if (!hasDisplayNoneAncestor(el, styles)) {
						var m = metrics(el);
						if (m != null && m.rects.length > 0) {
							var side = prop == "margin-top" ? 0 : prop == "margin-right" ? 1 : prop == "margin-bottom" ? 2 : 3;
							return fmtPx(m.margin[side]);
						}
					}
				case "top" | "right" | "bottom" | "left":
					if (!hasDisplayNoneAncestor(el, styles)) {
						var pos = style.text("position");
						var across = prop == "left" || prop == "right";
						if (pos == "relative" || pos == "sticky" || pos == "absolute" || pos == "fixed") {
							var rawVal = style.text(prop);
							var directPx = parsePxVal(rawVal);
							if (!Math.isNaN(directPx)) return fmtPx(directPx);
							if (pos == "relative" && rawVal == "auto") {
								var oppRaw = style.text(OPPOSITE[prop]);
								if (oppRaw == "auto") return "0px";
								var oppPx = parsePxVal(oppRaw);
								if (!Math.isNaN(oppPx)) return fmtPx(-oppPx);
							}
							// (as given, percentages of the containing block, where it is over-constrained too: CSSOM 9)
							var cb = containingBlockRect(el, pos, styles), basis = across ? cb[2] : cb[3];
							var given = resolveInsetPx(rawVal, basis);
							if (!Math.isNaN(given)) return fmtPx(given);
							if (pos == "relative") {
								var other = resolveInsetPx(style.text(OPPOSITE[prop]), basis);
								return fmtPx(Math.isNaN(other) ? 0 : -other);
							}
							// (auto: where it went)
							var m = pos == "sticky" ? null : metrics(el);
							if (m != null && m.rects.length > 0) {
								var b = m.rects[0];
								return fmtPx(switch prop {
									case "left": (b[0] - m.margin[3]) - cb[0];
									case "top": (b[1] - m.margin[0]) - cb[1];
									case "right": (cb[0] + cb[2]) - (b[0] + b[2] + m.margin[1]);
									case _: (cb[1] + cb[3]) - (b[1] + b[3] + m.margin[2]);
								});
							}
						}
					}
				case _:
			}
		}

		var res = style.text(property);
		if (isColorProp(prop)) return resolveSystemColor(res);
		if (prop == "box-shadow" || prop == "text-shadow") return resolveShadowColors(res);
		return res;
	}
}

@:structInit
private class StackItem {
	public var id:Int;
	public var ox:Float;
	public var oy:Float;
	public var z:Int;
	public var ord:Int;
}

@:structInit private class Extent {
	public var minX:Float;
	public var minY:Float;
	public var maxX:Float;
	public var maxY:Float;
}
