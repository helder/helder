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
		this.pseudo = pseudo;
		this.validPseudo = pseudo == null || pseudo == "" || Styles.isValidPseudo(pseudo);
	}
}

class Inline extends Declaration {}

class RuleDecl extends Declaration {
	public final block:Dynamic;

	public function new(block:Dynamic) {
		super(null);
		this.block = block;
	}
}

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

// (a CSSOM rule declaration block's members, dom.style's: kept behind a hook so Styles.setup() links no CSS parser)
typedef RuleBlock = {
	get:(Dynamic, String) -> String,
	priority:(Dynamic, String) -> String,
	set:(Dynamic, String, String, String) -> Void,
	remove:(Dynamic, String) -> String,
	text:Dynamic->String,
	setText:(Dynamic, String) -> Void,
	length:Dynamic->Int,
	item:(Dynamic, Int) -> String,
	parentRule:Dynamic->Dynamic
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
	public static var block:Null<Block> = null;
	public static var ruleBlock:Null<RuleBlock> = null;

	public static function setup() {
		if (made) return;
		made = true;
		var cs = iface("CSSStyleDeclaration", null);
		op(cs, "getPropertyValue", 1, (t, a) -> get(self(t, Declaration), str(a[0])));
		op(cs, "getPropertyPriority", 1, (t, a) -> {
			var d = self(t, Declaration);
			return if (Std.isOfType(d, Inline)) block.priority(d.el, str(a[0]))
				else if (Std.isOfType(d, RuleDecl)) ruleBlock.priority((cast d : RuleDecl).block, str(a[0]))
				else "";
		});
		op(cs, "setProperty", 2, (t, a) -> {
			var d = writable(t);
			var prop = str(a[0]), val = text(a[1]), prio = absent(arg(a, 2)) ? "" : text(a[2]);
			if (Std.isOfType(d, Inline)) block.set(d.el, prop, val, prio)
			else ruleBlock.set((cast d : RuleDecl).block, prop, val, prio);
			return undef();
		});
		op(cs, "removeProperty", 1, (t, a) -> {
			var d = writable(t);
			return if (Std.isOfType(d, Inline)) block.remove(d.el, str(a[0]))
				else ruleBlock.remove((cast d : RuleDecl).block, str(a[0]));
		});
		attr(cs, "cssText", t -> {
			var d = self(t, Declaration);
			return if (Std.isOfType(d, Inline)) block.text(d.el)
				else if (Std.isOfType(d, RuleDecl)) ruleBlock.text((cast d : RuleDecl).block)
				else "";
		}, (t, v) -> {
			var d = writable(t);
			if (Std.isOfType(d, Inline)) block.setText(d.el, text(v))
			else ruleBlock.setText((cast d : RuleDecl).block, text(v));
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
			if (names.exists(name)) continue;
			names.set(name, true);
			property(cs, camel(name), name);
			if (name.indexOf("-") >= 0) property(cs, name, name);
			if (StringTools.startsWith(name, "-webkit-")) property(cs, camel(name.substr(1)), name);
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
		for (name in ["HTMLElement", "SVGElement", "MathMLElement"]) {
			var p = proto(name);
			if (p != null) attr(p, "style", t -> of(self(t, Element)), (t, v) -> {
				block.setText(self(t, Element), text(v));
			});
		}
		setupCssOm();
	}

	// ---- Full CSSOM setup (only reachable from setupInline / dom.style)

	static function setupCssOm() {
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
			return s != null && s.ownerNode != null ? wrap(s.ownerNode) : null;
		});
		attr(ss, "parentStyleSheet", t -> {
			var s = asOmSheet(t);
			return s != null && s.parentStyleSheet != null ? wrapSheet(s.parentStyleSheet) : null;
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
			css.reproto(ss);
			var ctor:JsObject = css.getOwn("constructor");
			if (ctor != null) ctor.reproto(Builtins.globals.get("StyleSheet"));
		} else {
			css = iface("CSSStyleSheet", "StyleSheet", 0, makeCssSheet);
		}
		attr(css, "ownerRule", t -> {
			var s = asOmSheet(t);
			return s != null && s.ownerRule != null ? wrapRule(s.ownerRule) : null;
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
			var s = ensureOmSheet(t);
			if (!s.constructed || s.disallowModification)
				throw new DOMException("Failed to execute 'replace' on 'CSSStyleSheet': Can't call replace on non-constructed CSSStyleSheets.", "NotAllowedError");
			var txt = str(a[0]);
			s.parseText(txt, false);
			s.replace(txt);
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
		for (name in ["margin", "margin-top", "margin-right", "margin-bottom", "margin-left", "size", "page-orientation"]) {
			property(pd, camel(name), name);
			if (name.indexOf("-") >= 0) property(pd, name, name);
		}
		var ffd = iface("CSSFontFaceDescriptors", "CSSStyleDeclaration");
		for (name in [
			"src", "font-family", "font-style", "font-weight", "font-stretch", "font-width", "font-variant",
			"font-feature-settings", "font-variation-settings", "unicode-range", "font-display",
			"ascent-override", "descent-override", "line-gap-override", "size-adjust"
		]) {
			property(ffd, camel(name), name);
			if (name.indexOf("-") >= 0) property(ffd, name, name);
		}

		// 6. CSSRule & subclasses (CSSOM §6.4.4, CSS Conditional 3, CSS Animations 1, CSS Cascade 5)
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
		attr(rule, "type", t -> int(self(t, CssOmRule).type));
		attr(rule, "cssText", t -> self(t, CssOmRule).cssText(), (t, _) -> {
			self(t, CssOmRule);
		});
		attr(rule, "parentRule", t -> wrapRule(self(t, CssOmRule).parentRule));
		attr(rule, "parentStyleSheet", t -> wrapSheet(self(t, CssOmRule).parentStyleSheet));

		var sr = iface("CSSStyleRule", "CSSRule");
		attr(sr, "selectorText", t -> self(t, CssOmStyleRule).selectorText, (t, v) -> self(t, CssOmStyleRule).setSelectorText(str(v)));
		attr(sr, "style", t -> wrapRuleDecl(self(t, CssOmStyleRule).style), (t, v) -> self(t, CssOmStyleRule).style.setCssText(text(v)));

		var gr = iface("CSSGroupingRule", "CSSRule");
		attr(gr, "cssRules", t -> wrapRuleList(self(t, CssOmGroupingRule).ruleList));
		op(gr, "insertRule", 1, (t, a) -> int(self(t, CssOmGroupingRule).insertRule(str(a[0]), absent(arg(a, 1)) ? 0 : ulong(a[1]))));
		op(gr, "deleteRule", 1, (t, a) -> {
			self(t, CssOmGroupingRule).deleteRule(ulong(a[0]));
			return undef();
		});

		var cr = iface("CSSConditionRule", "CSSGroupingRule");
		attr(cr, "conditionText", t -> self(t, CssOmConditionRule).getConditionText());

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
		for (desc in ["system", "symbols", "additive-symbols", "negative", "prefix", "suffix", "range", "pad", "speak-as", "fallback"]) {
			attr(csr, camel(desc), t -> self(t, CssOmCounterStyleRule).getDesc(desc), (t, v) -> self(t, CssOmCounterStyleRule).setDesc(desc, str(v)));
		}

		var ctr = iface("CSSContainerRule", "CSSConditionRule");
		attr(ctr, "containerName", t -> self(t, CssOmContainerRule).containerName);
		attr(ctr, "containerQuery", t -> self(t, CssOmContainerRule).containerQuery);

		iface("CSSScopeRule", "CSSGroupingRule");

		// 7. Document.prototype.styleSheets, ShadowRoot.prototype.styleSheets, HTMLStyleElement / HTMLLinkElement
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
		var docProto = proto("Document");
		if (docProto != null) attachStyleSheets(docProto);
		var srProto = proto("ShadowRoot");
		if (srProto != null) attachStyleSheets(srProto) else Shadows.onShadowRootProto = attachStyleSheets;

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
			attr(linkElProto, "type", t -> self(t, Element).getAttribute("type") ?? "", (t, v) -> self(t, Element).setAttribute("type", str(v)));
			attr(linkElProto, "rel", t -> self(t, Element).getAttribute("rel") ?? "", (t, v) -> self(t, Element).setAttribute("rel", str(v)));
			attr(linkElProto, "href", t -> self(t, Element).getAttribute("href") ?? "", (t, v) -> self(t, Element).setAttribute("href", str(v)));
		}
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

	static function wrapRuleDecl(b:CssOmDeclarationBlock, protoName = "CSSStyleDeclaration"):Dynamic {
		if (b.script != null) return b.script;
		return b.script = new JsDom(proto(protoName), new RuleDecl(b), true);
	}

	static function wrapRule(r:Null<CssOmRule>):Dynamic {
		if (r == null) return null;
		if (r.script != null) return r.script;
		var name = if (Std.isOfType(r, CssOmStyleRule)) "CSSStyleRule"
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
		var d = new JsDom(proto("CSSStyleDeclaration"), new Inline(el), true);
		o.setOwn(KEY, d, Attr.HIDDEN);
		return d;
	}

	static inline var KEY = "\x00style";
	static inline var SHEETS_KEY = "\x00styleSheets";

	// (a property's attribute: its value read, set as setProperty sets it)
	static function property(p:JsObject, attribute:String, name:String)
		attr(p, attribute, t -> get(self(t, Declaration), name), (t, v) -> {
			var d = writable(t);
			if (Std.isOfType(d, Inline)) block.set(d.el, name, text(v), "")
			else ruleBlock.set((cast d : RuleDecl).block, name, text(v), "");
		});

	static function get(d:Declaration, name:String):String {
		if (Std.isOfType(d, Inline)) return block.get(d.el, name);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.get((cast d : RuleDecl).block, name);
		var c:Computed = cast d;
		if (!c.validPseudo) return "";
		var l = d.el.ownerDocument == null ? null : d.el.ownerDocument.host;
		return l == null ? "" : l.computed(d.el, name) ?? "";
	}

	static function length(d:Declaration):Int {
		if (Std.isOfType(d, Inline)) return block.length(d.el);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.length((cast d : RuleDecl).block);
		var c:Computed = cast d;
		return c.validPseudo ? CssProperties.COUNT : 0;
	}

	static function item(d:Declaration, i:Int):String {
		if (Std.isOfType(d, Inline)) return block.item(d.el, i);
		if (Std.isOfType(d, RuleDecl)) return ruleBlock.item((cast d : RuleDecl).block, i);
		var c:Computed = cast d;
		return c.validPseudo && i >= 0 && i < CssProperties.COUNT ? CssProperties.name(cast i) : "";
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

	// Lightweight, parser-free CSSOM §7 pseudo-element argument validator for getComputedStyle(el, pseudoElt)
	public static function isValidPseudo(p:String):Bool {
		if (p.length < 2 || p.charCodeAt(0) != ":".code) return false;
		var doubleColon = p.charCodeAt(1) == ":".code;
		var rest = p.substr(doubleColon ? 2 : 1);
		if (!doubleColon) {
			var lower = rest.toLowerCase();
			return lower == "before" || lower == "after" || lower == "first-line" || lower == "first-letter";
		}
		var lp = rest.indexOf("(");
		if (lp < 0) {
			var lower = rest.toLowerCase();
			return lower == "before" || lower == "after" || lower == "first-line" || lower == "first-letter"
				|| lower == "marker" || lower == "backdrop" || lower == "placeholder" || lower == "selection"
				|| lower == "file-selector-button" || lower == "cue" || lower == "details-content"
				|| lower == "target-text" || lower == "spelling-error" || lower == "grammar-error";
		}
		var fnName = rest.substr(0, lp).toLowerCase();
		if (fnName != "highlight") return false;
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
		return isValidCssIdent(ident);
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
