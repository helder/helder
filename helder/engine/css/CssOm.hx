package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssDeclaration;
import helder.core.css.CssRule;
import helder.core.css.CssToken;
import helder.core.css.CssValue;
import helder.core.css.Serializer;
import helder.engine.css.CssInlineStyle.Declaration;
import helder.engine.css.CssSelector;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot.StyleSheetData;

using StringTools;

// CSSOM (https://drafts.csswg.org/cssom/) & CSS Conditional 3 & CSS Animations 1
// engine model: CSS.escape, CSS.supports, MediaList, CSSRule hierarchy,
// CSSStyleSheet (extending StyleSheetData so constructable stylesheets,
// document/shadowRoot.adoptedStyleSheets, and CssCascade share one backing),
// live <style> element sheets, and CSSOM §6.7.1 selector/rule serialization.
// Only referenced from Styles.setupInline() so closed-world tree-shaking never
// links CSS parsing into Styles.setup(), Frames.setup(), or Shadows.setup().
class CssOm {
	// CSSOM §2.1 "serialize an identifier" (CSS.escape)
	public static function escape(ident:String):String {
		var n = ident.length;
		if (n == 0) return "";
		var b = new StringBuf();
		var first = ident.fastCodeAt(0);
		for (i in 0...n) {
			var c = ident.fastCodeAt(i);
			if (c == 0x0000) {
				b.addChar(0xFFFD);
			} else if ((c >= 0x0001 && c <= 0x001F) || c == 0x007F) {
				b.add("\\");
				b.add(StringTools.hex(c).toLowerCase());
				b.add(" ");
			} else if ((i == 0 && c >= 0x0030 && c <= 0x0039) || (i == 1 && c >= 0x0030 && c <= 0x0039 && first == 0x002D)) {
				b.add("\\");
				b.add(StringTools.hex(c).toLowerCase());
				b.add(" ");
			} else if (i == 0 && n == 1 && c == 0x002D) {
				b.add("\\-");
			} else if (c >= 0x0080 || c == 0x002D || c == 0x005F
				|| (c >= 0x0030 && c <= 0x0039)
				|| (c >= 0x0041 && c <= 0x005A)
				|| (c >= 0x0061 && c <= 0x007A)) {
				b.addChar(c);
			} else {
				b.add("\\");
				b.addChar(c);
			}
		}
		return b.toString();
	}

	// CSS Conditional 3 §6.1.1: CSS.supports(property, value)
	public static function supportsProperty(property:String, value:String):Bool {
		if (property.length == 0) return false;
		// Property names with leading/trailing whitespace or invalid ident syntax must fail
		for (i in 0...property.length) {
			var c = property.fastCodeAt(i);
			if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C || c == ":".code || c == ";".code) return false;
		}
		var custom = property.startsWith("--");
		if (!custom) {
			var lower = Css.lower(property);
			if (lower.startsWith("-helder-")) return false;
			if (lower != "all" && lower != "scroll-behavior" && CssGrammars.property(lower) == null) return false;
		}
		var d = Css.declaration(property + ":" + value);
		if (d == null || d.important) return false;
		if (custom) return true;
		var lower = Css.lower(d.name);
		if (lower.startsWith("-helder-")) return false;
		if (lower == "all") {
			var v = CssValues.read("all", d.value);
			return v != null && v.match(Wide(_));
		}
		if (lower == "scroll-behavior") {
			var s = Css.lower(StringTools.trim(Css.serialize(d.value)));
			return s == "auto" || s == "smooth" || s == "initial" || s == "inherit" || s == "unset" || s == "revert" || s == "revert-layer";
		}
		return CssValues.read(lower, d.value) != null;
	}

	// CSS Conditional 3 §6.1.2: CSS.supports(conditionText)
	public static function supportsCondition(conditionText:String):Bool {
		if (CssSupports.text(conditionText)) return true;
		// Per CSS Conditional 3: if conditionText wrapped in parens is a valid <supports-decl>, evaluate it
		var trimmed = StringTools.trim(conditionText);
		if (trimmed.length == 0) return false;
		// Only unwrap single-declaration form if it's not starting with '(' or 'not'
		var vals = Css.values(trimmed);
		var nonWs = [for (v in vals) if (!v.match(Token(_.kind => Whitespace))) v];
		if (nonWs.length == 0) return false;
		// Check if it looks like `ident : value`
		if (nonWs.length >= 2 && nonWs[0].match(Token(_.kind => Ident(_))) && nonWs[1].match(Token(_.kind => Colon))) {
			var d = Css.declaration(trimmed);
			if (d == null) return false;
			if (d.name.startsWith("--")) return true;
			var lower = Css.lower(d.name);
			if (lower.startsWith("-helder-")) return false;
			if (lower == "all") {
				var v = CssValues.read("all", d.value);
				return v != null && v.match(Wide(_));
			}
			return CssValues.read(lower, d.value) != null;
		}
		return false;
	}

	// CSSOM §6.7.1: Serialize a selector list with sheet @namespace map
	public static function serializeSelectorList(list:Array<CssSelector>, ?namespaces:CssNamespaces):String
		return [for (s in list) serializeSelector(s, namespaces)].join(", ");

	public static function serializeSelector(s:CssSelector, ?namespaces:CssNamespaces):String {
		var b = new StringBuf();
		if (s.relative != null && s.relative != Descendant) b.add(combinatorStr(s.relative) + " ");
		for (k in 0...s.compounds.length) {
			if (k > 0) b.add(s.combinators[k - 1] == Descendant ? " " : " " + combinatorStr(s.combinators[k - 1]) + " ");
			var comp = s.compounds[k];
			for (p in comp) serializeSimple(b, p, comp.length > 1 || s.pseudo != null, namespaces);
		}
		if (s.pseudo != null) b.add("::" + serializePseudoElement(s.pseudo, namespaces));
		return b.toString();
	}

	static function combinatorStr(c:CssCombinator):String
		return switch c {
			case Descendant: " ";
			case Child: ">";
			case NextSibling: "+";
			case SubsequentSibling: "~";
		}

	static function nsPrefixFor(uri:String, namespaces:Null<CssNamespaces>):Null<String> {
		if (namespaces == null || namespaces.prefixes == null) return null;
		for (k => v in namespaces.prefixes) if (v == uri) return k;
		return null;
	}

	static function serializeNs(b:StringBuf, n:CssNamespace, isAttr:Bool, namespaces:Null<CssNamespaces>) {
		var hasDef = namespaces != null && namespaces.defaultNamespace != null;
		switch n {
			case AnyNamespace:
				if (isAttr || hasDef) b.add("*|");
			case NoNamespace:
				if (!isAttr) b.add("|");
			case Uri(u):
				if (!isAttr && hasDef && namespaces.defaultNamespace == u) return;
				var p = nsPrefixFor(u, namespaces);
				if (p != null) {
					Serializer.ident(b, p);
					b.add("|");
				} else {
					b.add("|");
				}
		}
	}

	static function serializeSimple(b:StringBuf, s:CssSimple, hasOthers:Bool, namespaces:Null<CssNamespaces>) {
		switch s {
			case Type(name, n):
				serializeNs(b, n, false, namespaces);
				Serializer.ident(b, name);
			case Universal(n):
				var hasDef = namespaces != null && namespaces.defaultNamespace != null;
				var isDefault = switch n {
					case AnyNamespace: !hasDef;
					case Uri(u): hasDef && namespaces.defaultNamespace == u;
					case NoNamespace: false;
				};
				if (hasOthers && isDefault) return;
				serializeNs(b, n, false, namespaces);
				b.add("*");
			case Id(name):
				b.add("#");
				Serializer.ident(b, name);
			case Class(name):
				b.add(".");
				Serializer.ident(b, name);
			case Attribute(name, n, op, value, flag):
				b.add("[");
				serializeNs(b, n, true, namespaces);
				Serializer.ident(b, name);
				if (op != Exists) {
					b.add(switch op {
						case Equals: "=";
						case Includes: "~=";
						case DashMatch: "|=";
						case Prefix: "^=";
						case Suffix: "$=";
						case Substring: "*=";
						case Exists: "";
					});
					Serializer.string(b, value);
					if (flag == Insensitive) b.add(" i") else if (flag == Sensitive) b.add(" s");
				}
				b.add("]");
			case Pseudo(Nesting):
				b.add("&");
			case Pseudo(p):
				b.add(":");
				b.add(serializePseudoClass(p, namespaces));
		}
	}

	static function serializePseudoClass(p:CssPseudoClass, namespaces:Null<CssNamespaces>):String
		return switch p {
			case Is(l): 'is(${serializeSelectorList(l, namespaces)})';
			case Where(l): 'where(${serializeSelectorList(l, namespaces)})';
			case Not(l): 'not(${serializeSelectorList(l, namespaces)})';
			case Has(l): 'has(${serializeSelectorList(l, namespaces)})';
			case NthChild(anb, of): 'nth-child($anb${of == null ? "" : " of " + serializeSelectorList(of, namespaces)})';
			case NthLastChild(anb, of): 'nth-last-child($anb${of == null ? "" : " of " + serializeSelectorList(of, namespaces)})';
			case NthOfType(anb): 'nth-of-type($anb)';
			case NthLastOfType(anb): 'nth-last-of-type($anb)';
			case Lang(ranges): 'lang(${[for (r in ranges) escape(r)].join(", ")})';
			case Dir(rtl): rtl ? "dir(rtl)" : "dir(ltr)";
			case Never(name) | State(_, name): name;
			case Valid: "valid";
			case Invalid: "invalid";
			case FirstChild: "first-child";
			case LastChild: "last-child";
			case OnlyChild: "only-child";
			case FirstOfType: "first-of-type";
			case LastOfType: "last-of-type";
			case OnlyOfType: "only-of-type";
			case Root: "root";
			case Empty: "empty";
			case Scope: "scope";
			case Link: "link";
			case AnyLink: "any-link";
			case Enabled: "enabled";
			case Disabled: "disabled";
			case Checked: "checked";
			case Indeterminate: "indeterminate";
			case Default: "default";
			case Required: "required";
			case Optional: "optional";
			case ReadOnly: "read-only";
			case ReadWrite: "read-write";
			case PlaceholderShown: "placeholder-shown";
			case Defined: "defined";
			case Host(sel): sel == null ? "host" : 'host(${serializeSelector(sel, namespaces)})';
			case HostContext(sel): 'host-context(${serializeSelector(sel, namespaces)})';
			case Nesting: "";
			case CustomState(name): 'state(${escape(name)})';
			case Heading(levels): levels == null ? "heading" : 'heading(${levels.join(", ")})';
		}

	static function serializePseudoElement(e:CssPseudoElement, namespaces:Null<CssNamespaces>):String
		return switch e {
			case Before: "before";
			case After: "after";
			case Marker: "marker";
			case BeforeMarker: "before::marker";
			case AfterMarker: "after::marker";
			case FirstLine: "first-line";
			case FirstLetter: "first-letter";
			case Placeholder: "placeholder";
			case Selection: "selection";
			case Backdrop: "backdrop";
			case FileSelectorButton: "file-selector-button";
			case FootnoteCall: "footnote-call";
			case FootnoteMarker: "footnote-marker";
			case Scrollbar: "-webkit-scrollbar";
			case Slotted(sel, sub): 'slotted(${serializeSelector(sel, namespaces)})${sub == null ? "" : "::" + serializePseudoElement(sub, namespaces)}';
			case Part(names, pseudos, sub):
				var b = new StringBuf();
				b.add('part(${names.join(" ")})');
				if (pseudos != null) for (p in pseudos) b.add(":" + serializePseudoClass(p, namespaces));
				if (sub != null) b.add("::" + serializePseudoElement(sub, namespaces));
				b.toString();
		}

	// ---- Rule parsing from Css.sheet / Css.rule

	// (in a style rule or an @scope rule, other grouping rules between)
	public static function isNested(rule:Null<CssOmRule>):Bool {
		while (rule != null) {
			if (Std.isOfType(rule, CssOmStyleRule) || Std.isOfType(rule, CssOmScopeRule)) return true;
			rule = rule.parentRule;
		}
		return false;
	}

	public static function selectorsIn(parent:Null<CssOmRule>, prelude:Array<CssValue>, namespaces:CssNamespaces):Null<Array<CssSelector>> {
		while (parent != null && !Std.isOfType(parent, CssOmStyleRule) && !Std.isOfType(parent, CssOmScopeRule)) parent = parent.parentRule;
		return parent == null ? CssSelector.list(prelude, namespaces)
			: Std.isOfType(parent, CssOmScopeRule) ? CssNesting.parseScoped(prelude, namespaces) : CssNesting.parse(prelude, namespaces);
	}

	public static function parseRule(rule:CssRule, sheet:Null<CssOmSheet>, parentRule:Null<CssOmRule>, namespaces:CssNamespaces, isConstructed:Bool):Null<CssOmRule> {
		switch rule {
			case Qualified(prelude, declarations, items):
				var sels = selectorsIn(parentRule, prelude, namespaces);
				if (sels == null) return null;
				var r = new CssOmStyleRule(serializeSelectorList(sels, namespaces), declarations);
				r.parentRule = parentRule;
				r.parentStyleSheet = sheet;
				for (item in items) {
					var c = parseRule(item, sheet, r, namespaces, isConstructed);
					if (c != null) r.cssRules.push(c);
				}
				return r;
			case Declarations(ds):
				if (!isNested(parentRule)) return null;
				var r = new CssOmNestedDeclarations(ds);
				if (r.style.length() == 0) return null;
				r.parentRule = parentRule;
				r.parentStyleSheet = sheet;
				return r;
			case At(name, prelude, body):
				var n = Css.lower(name);
				if (Std.isOfType(parentRule, CssOmStyleRule) && !["media", "supports", "layer", "container", "scope"].contains(n)) return null;
				switch n {
					case "charset":
						return null;
					case "import":
						if (body != null || parentRule != null) return null;
						return parseImportRule(prelude, sheet);
					case "namespace":
						if (body != null || parentRule != null) return null;
						return parseNamespaceRule(prelude, sheet);
					case "media":
						if (body == null) return null;
						var r = new CssOmMediaRule(StringTools.trim(Css.serialize(prelude)));
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							var cr = parseRule(child, sheet, r, namespaces, isConstructed);
							if (cr != null && cr.type != CssOmRule.IMPORT_RULE && cr.type != CssOmRule.NAMESPACE_RULE)
								r.cssRules.push(cr);
						}
						return r;
					case "supports":
						if (body == null) return null;
						var condStr = serializeSupportsCondition(prelude);
						if (condStr == null) return null;
						var r = new CssOmSupportsRule(condStr);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							var cr = parseRule(child, sheet, r, namespaces, isConstructed);
							if (cr != null && cr.type != CssOmRule.IMPORT_RULE && cr.type != CssOmRule.NAMESPACE_RULE)
								r.cssRules.push(cr);
						}
						return r;
					case "font-face":
						if (body == null) return null;
						var ds = collectDeclarations(body);
						var r = new CssOmFontFaceRule(ds);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						return r;
					case "page":
						if (body == null) return null;
						var sel = parsePageSelector(prelude);
						if (sel == null) return null;
						var ds = collectDeclarations(body);
						var r = new CssOmPageRule(sel, ds);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						return r;
					case "keyframes" | "-webkit-keyframes":
						if (body == null) return null;
						var kfName = parseKeyframesName(prelude);
						if (kfName == null) return null;
						var r = new CssOmKeyframesRule(kfName);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							var kf = parseKeyframeRule(child, r, sheet);
							if (kf != null) r.cssRules.push(kf);
						}
						return r;
					case "layer":
						if (body == null) {
							var names = parseLayerNames(prelude);
							if (names == null || names.length == 0) return null;
							var r = new CssOmLayerStatementRule(names);
							r.parentRule = parentRule;
							r.parentStyleSheet = sheet;
							return r;
						} else {
							var lname = parseSingleLayerName(prelude);
							if (lname == null) return null;
							var r = new CssOmLayerBlockRule(lname);
							r.parentRule = parentRule;
							r.parentStyleSheet = sheet;
							for (child in body) {
								var cr = parseRule(child, sheet, r, namespaces, isConstructed);
								if (cr != null && cr.type != CssOmRule.IMPORT_RULE && cr.type != CssOmRule.NAMESPACE_RULE)
									r.cssRules.push(cr);
							}
							return r;
						}
					case "counter-style":
						if (body == null) return null;
						var items = nonWs(prelude);
						if (items.length != 1) return null;
						var csName = switch items[0] {
							case Token(_.kind => Ident(w)): w;
							case _: return null;
						};
						var r = new CssOmCounterStyleRule(csName, collectDeclarations(body));
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						return r;
					case "container":
						if (body == null) return null;
						if (!CssMedia.containerRule(prelude)) return null;
						var r = new CssOmContainerRule(prelude);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							var cr = parseRule(child, sheet, r, namespaces, isConstructed);
							if (cr != null && cr.type != CssOmRule.IMPORT_RULE && cr.type != CssOmRule.NAMESPACE_RULE)
								r.cssRules.push(cr);
						}
						return r;
					case "scope":
						if (body == null) return null;
						var s = CssNesting.scope(prelude, namespaces);
						if (s == null) return null;
						var r = new CssOmScopeRule(s.start == null ? null : serializeSelectorList(s.start, namespaces), s.end == null ? null : serializeSelectorList(s.end, namespaces));
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							var cr = parseRule(child, sheet, r, namespaces, isConstructed);
							if (cr != null && cr.type != CssOmRule.IMPORT_RULE && cr.type != CssOmRule.NAMESPACE_RULE)
								r.cssRules.push(cr);
						}
						return r;
					case "font-feature-values":
						if (body == null) return null;
						var fam = StringTools.trim(Css.serialize(prelude));
						if (fam == "") return null;
						var r = new CssOmFontFeatureValuesRule(fam);
						r.parentRule = parentRule;
						r.parentStyleSheet = sheet;
						for (child in body) {
							switch child {
								case At(subName, _, subBody) if (subBody != null):
									var map = r.mapFor(Css.lower(subName));
									if (map != null) {
										for (d in collectDeclarations(subBody)) {
											if (d.important) continue;
											var vals:Array<Int> = [];
											var ok = true;
											for (v in nonWs(d.value)) {
												switch v {
													case Token(_.kind => Number(n, true, _)) if (n >= 0): vals.push(Std.int(n));
													case _: ok = false; break;
												}
											}
											if (ok && vals.length > 0) map.setValues(d.name, vals);
										}
									}
								case _:
							}
						}
						return r;
					case _:
						return null;
				}
		}
	}

	static function collectDeclarations(body:Array<CssRule>):Array<CssDeclaration> {
		var out:Array<CssDeclaration> = [];
		for (item in body) switch item {
			case Declarations(ds): for (d in ds) out.push(d);
			case _:
		}
		return out;
	}

	static function parseImportRule(prelude:Array<CssValue>, sheet:Null<CssOmSheet>):Null<CssOmImportRule> {
		var items = nonWs(prelude);
		if (items.length == 0) return null;
		var href:Null<String> = switch items[0] {
			case Token(_.kind => Str(s)): s;
			case Token(_.kind => Url(u)): u;
			case Function(fn, args, _, _) if (Css.lower(fn) == "url"):
				var a = nonWs(args);
				a.length == 1 ? switch a[0] {
					case Token(_.kind => Str(s)): s;
					case _: null;
				} : null;
			case _: null;
		};
		if (href == null) return null;
		var k = 1;
		var layerName:Null<String> = null;
		var supportsText:Null<String> = null;
		if (k < items.length) switch items[k] {
			case Token(_.kind => Ident(w)) if (Css.lower(w) == "layer"):
				layerName = "";
				k++;
			case Function(fn, args, _, _) if (Css.lower(fn) == "layer"):
				var ln = parseSingleLayerName(args);
				if (ln == null || ln == "") return null;
				layerName = ln;
				k++;
			case _:
		}
		if (k < items.length) switch items[k] {
			case Function(fn, args, _, _) if (Css.lower(fn) == "supports"):
				supportsText = StringTools.trim(Css.serialize(args));
				k++;
			case _:
		}
		var mediaText = k < items.length ? StringTools.trim(Css.serialize(items.slice(k))) : "";
		var r = new CssOmImportRule(href, mediaText, layerName, supportsText);
		r.parentStyleSheet = sheet;
		if (supportsText == null || supportsCondition(supportsText)) {
			var doc = sheet != null ? sheet.ownerDocument : null;
			var imported = new CssOmSheet(doc, mediaText, false, false, null, r.media);
			imported.ownerRule = r;
			imported.parentStyleSheet = sheet;
			var baseStr = sheet != null ? (sheet.href ?? sheet.baseURL ?? (doc != null ? doc.url : null)) : null;
			var resolved = baseStr != null ? helder.core.url.Url.parse(href, helder.core.url.Url.parse(baseStr)) : helder.core.url.Url.parse(href);
			imported.href = resolved != null ? resolved.href() : href;
			r.styleSheet = imported;
		}
		return r;
	}

	static function parseNamespaceRule(prelude:Array<CssValue>, sheet:Null<CssOmSheet>):Null<CssOmNamespaceRule> {
		var items = nonWs(prelude);
		var prefix = "";
		var uri:Null<String> = null;
		if (items.length == 1) {
			uri = urlOrStr(items[0]);
		} else if (items.length == 2) {
			switch items[0] {
				case Token(_.kind => Ident(p)): prefix = p;
				case _: return null;
			}
			uri = urlOrStr(items[1]);
		} else {
			return null;
		}
		if (uri == null) return null;
		var r = new CssOmNamespaceRule(prefix, uri);
		r.parentStyleSheet = sheet;
		return r;
	}

	static function urlOrStr(v:CssValue):Null<String>
		return switch v {
			case Token(_.kind => Str(s)): s;
			case Token(_.kind => Url(u)): u;
			case Function(fn, args, _, _) if (Css.lower(fn) == "url"):
				var a = nonWs(args);
				a.length == 1 ? switch a[0] {
					case Token(_.kind => Str(s)): s;
					case _: null;
				} : null;
			case _: null;
		}

	static function serializeSupportsCondition(prelude:Array<CssValue>):Null<String> {
		var items = nonWs(prelude);
		if (items.length == 0) return null;
		// Basic validation: must start with '(', 'not', or a function like selector(...)
		var ok = switch items[0] {
			case Block(_.kind => OpenParen, _, _): true;
			case Token(_.kind => Ident(w)) if (Css.lower(w) == "not"): items.length == 2;
			case Function(_, _, _, _): true;
			case _: false;
		};
		if (!ok) return null;
		return StringTools.trim(Css.serialize(prelude));
	}

	static function parsePageSelector(prelude:Array<CssValue>):Null<String> {
		// Preserve whitespace tokens so whitespace between page name and :pseudo or between two :pseudos is rejected
		var s = 0, e = prelude.length;
		while (s < e && prelude[s].match(Token(_.kind => Whitespace))) s++;
		while (e > s && prelude[e - 1].match(Token(_.kind => Whitespace))) e--;
		if (s >= e) return "";
		var out = [];
		var cur = new StringBuf();
		var hasPart = false;
		var sawWsAfterPart = false;
		var i = s;
		while (i < e) {
			switch prelude[i] {
				case Token(_.kind => Whitespace):
					if (hasPart) sawWsAfterPart = true;
					i++;
				case Token(_.kind => Comma):
					if (!hasPart) return null;
					out.push(cur.toString());
					cur = new StringBuf();
					hasPart = false;
					sawWsAfterPart = false;
					i++;
				case Token(_.kind => Ident(name)):
					if (hasPart) return null;
					Serializer.ident(cur, name);
					hasPart = true;
					i++;
				case Token(_.kind => Colon):
					if (sawWsAfterPart) return null;
					if (i + 1 >= e) return null;
					switch prelude[i + 1] {
						case Token(_.kind => Ident(p)):
							var lp = Css.lower(p);
							if (lp != "first" && lp != "left" && lp != "right" && lp != "blank") return null;
							cur.add(":" + lp);
							hasPart = true;
							i += 2;
						case _: return null;
					}
				case _: return null;
			}
		}
		if (!hasPart) return null;
		out.push(cur.toString());
		return out.join(", ");
	}

	static function parseKeyframesName(prelude:Array<CssValue>):Null<String> {
		var items = nonWs(prelude);
		if (items.length != 1) return null;
		return switch items[0] {
			case Token(_.kind => Ident(w)):
				var lw = Css.lower(w);
				if (lw == "none" || lw == "initial" || lw == "inherit" || lw == "unset" || lw == "revert" || lw == "revert-layer") null else w;
			case Token(_.kind => Str(s)): s;
			case _: null;
		}
	}

	public static function parseKeyframeSelectors(values:Array<CssValue>):Null<Array<String>> {
		var items = nonWs(values);
		if (items.length == 0) return null;
		var out:Array<String> = [];
		var expectValue = true;
		for (v in items) {
			if (expectValue) {
				switch v {
					case Token(_.kind => Ident(w)):
						var lw = Css.lower(w);
						if (lw == "from") out.push("0%")
						else if (lw == "to") out.push("100%")
						else return null;
					case Token(_.kind => Percentage(n, _, _)):
						if (n < 0 || n > 100) return null;
						out.push(formatPercent(n));
					case _: return null;
				}
				expectValue = false;
			} else {
				if (!v.match(Token(_.kind => Comma))) return null;
				expectValue = true;
			}
		}
		if (expectValue) return null;
		return out;
	}

	static function formatPercent(n:Float):String {
		var i = Std.int(n);
		return (i == n ? Std.string(i) : Std.string(n)) + "%";
	}

	public static function parseKeyframeRule(rule:CssRule, parent:CssOmKeyframesRule, sheet:Null<CssOmSheet>):Null<CssOmKeyframeRule> {
		return switch rule {
			case Qualified(prelude, declarations, items):
				var keys = parseKeyframeSelectors(prelude);
				if (keys == null) return null;
				var all = declarations;
				for (item in items) switch item {
					case Declarations(ds): all = all.concat(ds);
					case _:
				}
				var kf = new CssOmKeyframeRule(keys.join(", "), all);
				kf.parentRule = parent;
				kf.parentStyleSheet = sheet;
				kf;
			case _: null;
		}
	}

	static function parseLayerNames(prelude:Array<CssValue>):Null<Array<String>> {
		var items = nonWs(prelude);
		if (items.length == 0) return null;
		var out:Array<String> = [];
		var i = 0;
		while (i < items.length) {
			var parts:Array<String> = [];
			switch items[i] {
				case Token(_.kind => Ident(w)):
					parts.push(w);
					i++;
				case _: return null;
			}
			while (i < items.length && items[i].match(Token(_.kind => Delim(".")))) {
				i++;
				if (i >= items.length) return null;
				switch items[i] {
					case Token(_.kind => Ident(w)):
						parts.push(w);
						i++;
					case _: return null;
				}
			}
			out.push(parts.join("."));
			if (i < items.length) {
				if (!items[i].match(Token(_.kind => Comma))) return null;
				i++;
				if (i >= items.length) return null;
			}
		}
		return out;
	}

	static function parseSingleLayerName(prelude:Array<CssValue>):Null<String> {
		var items = nonWs(prelude);
		if (items.length == 0) return "";
		var names = parseLayerNames(prelude);
		return names != null && names.length == 1 ? names[0] : null;
	}

	static function nonWs(values:Array<CssValue>):Array<CssValue>
		return [for (v in values) if (!v.match(Token(_.kind => Whitespace))) v];
}

// ---- MediaList (CSSOM §6.3)

class CssOmMediaList {
	public var queries:Array<String> = [];
	public var onChange:Null<Void->Void> = null;
	public var script:Dynamic = null;

	public function new(?text:String, ?onChange:Void->Void) {
		this.onChange = onChange;
		if (text != null && text != "") queries = parseList(text);
	}

	public function getMediaText():String
		return queries.join(", ");

	public function setMediaText(text:String) {
		queries = parseList(text);
		if (onChange != null) onChange();
	}

	public function length():Int
		return queries.length;

	public function item(i:Int):Null<String>
		return i >= 0 && i < queries.length ? queries[i] : null;

	public function appendMedium(medium:String) {
		var parsed = parseList(medium);
		if (parsed.length != 1) return;
		var m = parsed[0];
		if (!queries.contains(m)) {
			queries.push(m);
			if (onChange != null) onChange();
		}
	}

	public function deleteMedium(medium:String) {
		var parsed = parseList(medium);
		if (parsed.length != 1) return;
		var m = parsed[0];
		var kept = queries.filter(x -> x != m);
		if (kept.length == queries.length)
			throw new DOMException('Failed to execute \'deleteMedium\' on \'MediaList\': Failed to delete \'$medium\'.', "NotFoundError");
		queries = kept;
		if (onChange != null) onChange();
	}

	public static function parseList(text:String):Array<String> {
		if (text == null) return [];
		var vals = Css.values(text);
		// Split by top-level commas
		var groups:Array<Array<CssValue>> = [];
		var cur:Array<CssValue> = [];
		var hasComma = false;
		for (v in vals) {
			if (v.match(Token(_.kind => Comma))) {
				groups.push(cur);
				cur = [];
				hasComma = true;
			} else {
				cur.push(v);
			}
		}
		var trimmedCur = [for (v in cur) if (!v.match(Token(_.kind => Whitespace))) v];
		if (hasComma || trimmedCur.length > 0) groups.push(cur);
		if (groups.length == 0) return [];
		return [for (g in groups) serializeMediaQuery(g)];
	}

	static function serializeMediaQuery(values:Array<CssValue>):String {
		var items = [for (v in values) if (!v.match(Token(_.kind => Whitespace))) v];
		if (items.length == 0) return "not all";
		var i = 0;
		var modifier:Null<String> = null;
		var mediaType:Null<String> = null;

		switch items[0] {
			case Token(_.kind => Ident(w)):
				var lw = Css.lower(w);
				if (lw == "not" || lw == "only") {
					if (items.length < 2) return "not all";
					switch items[1] {
						case Token(_.kind => Ident(t)):
							var lt = Css.lower(t);
							if (lt == "only" || lt == "not" || lt == "and" || lt == "or") return "not all";
							modifier = lw;
							mediaType = lt;
							i = 2;
						case Block(_.kind => OpenParen, _, _) if (lw == "not"):
							// `not (<media-in-parens>)`
							var cond = serializeMediaCondition(items, 0);
							return cond ?? "not all";
						case _: return "not all";
					}
				} else if (lw == "and" || lw == "or") {
					return "not all";
				} else {
					mediaType = lw;
					i = 1;
				}
			case Block(_.kind => OpenParen, _, _):
				var cond = serializeMediaCondition(items, 0);
				return cond ?? "not all";
			case _:
				return "not all";
		}

		// After media type: either end, or `and <media-condition-without-or>`
		var condStr:Null<String> = null;
		if (i < items.length) {
			switch items[i] {
				case Token(_.kind => Ident(w)) if (Css.lower(w) == "and"):
					condStr = serializeMediaCondition(items, i + 1, false);
					if (condStr == null) return "not all";
				case _: return "not all";
			}
		}

		var b = new StringBuf();
		var omitAll = (mediaType == "all" && modifier == null && condStr != null);
		if (!omitAll) {
			if (modifier == "not") b.add("not ");
			// CSSOM §6.7.1: omit "only" unless needed (only is dropped in canonical serialization when not needed; Wait: WPT expects `only` omitted!)
			Serializer.ident(b, mediaType);
			if (condStr != null) b.add(" and " + condStr);
		} else {
			b.add(condStr);
		}
		return b.toString();
	}

	static function serializeMediaCondition(items:Array<CssValue>, start:Int, allowOr = true):Null<String> {
		if (start >= items.length) return null;
		var i = start;
		if (items[i].match(Token(_.kind => Ident(_)))) {
			var w = switch items[i] {
				case Token(_.kind => Ident(x)): Css.lower(x);
				case _: "";
			};
			if (w != "not" || i + 1 != items.length - 1) return null;
			var p = serializeInParens(items[i + 1]);
			return p == null ? null : 'not $p';
		}
		var first = serializeInParens(items[i]);
		if (first == null) return null;
		var out = [first];
		var op:Null<String> = null;
		i++;
		while (i < items.length) {
			var w = switch items[i] {
				case Token(_.kind => Ident(x)): Css.lower(x);
				case _: null;
			};
			if (w != "and" && (!allowOr || w != "or")) return null;
			if (op != null && op != w) return null;
			op = w;
			i++;
			if (i >= items.length) return null;
			var next = serializeInParens(items[i]);
			if (next == null) return null;
			out.push(w + " " + next);
			i++;
		}
		return out.join(" ");
	}

	static function serializeInParens(v:CssValue):Null<String> {
		return switch v {
			case Block(_.kind => OpenParen, inner, _):
				var xs = [for (x in inner) if (!x.match(Token(_.kind => Whitespace))) x];
				if (xs.length == 0) return null;
				// Check nested condition: starts with '(' or 'not'
				var isNested = xs[0].match(Block(_.kind => OpenParen, _, _)) || switch xs[0] {
					case Token(_.kind => Ident(w)): Css.lower(w) == "not";
					case _: false;
				};
				if (isNested) {
					var c = serializeMediaCondition(xs, 0);
					return c == null ? null : '($c)';
				}
				// Plain feature: `(name)` or `(name: value)` or range `(width >= 100px)`
				var colonIdx = -1;
				for (k in 0...xs.length) if (xs[k].match(Token(_.kind => Colon))) { colonIdx = k; break; }
				if (colonIdx == 1) {
					var featName = switch xs[0] {
						case Token(_.kind => Ident(n)): Css.lower(n);
						case _: return null;
					};
					var valParts = xs.slice(2);
					if (valParts.length == 0) return null;
					var valStr = StringTools.trim(Css.serialize(valParts));
					'($featName: $valStr)';
				} else if (xs.length == 1) {
					switch xs[0] {
						case Token(_.kind => Ident(n)): '(${Css.lower(n)})';
						case _: null;
					}
				} else {
					'(${StringTools.trim(Css.serialize(inner))})';
				}
			case Function(_, _, _, _):
				Css.serialize([v]);
			case _: null;
		}
	}
}

// ---- CSSOM Rule Declaration Block (CSSStyleDeclaration backing for rules)

enum CssOmBlockKind {
	Normal;
	FontFace;
	Page;
}

class CssOmDeclarationBlock {
	public var parentRule:Null<CssOmRule>;
	public final kind:CssOmBlockKind;
	public final allowImportant:Bool;
	public final declarations:Array<Declaration> = [];
	public final descriptors:Array<CssOmDescriptor> = [];
	public var script:Dynamic = null;

	static final PAGE_SIZE_KEYWORDS = "a5 a4 a3 b5 b4 jis-b5 jis-b4 letter legal ledger".split(" ");
	static final PAGE_ORIENTATIONS = ["upright", "rotate-left", "rotate-right"];
	static final PAGE_PROPERTIES = "margin margin-top margin-right margin-bottom margin-left margin-block margin-block-start margin-block-end margin-inline margin-inline-start margin-inline-end padding padding-top padding-right padding-bottom padding-left border border-top border-right border-bottom border-left border-width border-style border-color background background-color background-image background-position background-repeat background-size color font font-family font-size font-style font-weight line-height width height min-width max-width min-height max-height direction writing-mode text-align vertical-align visibility counter-reset counter-increment".split(" ");

	public function new(parentRule:Null<CssOmRule>, ?rawDecls:Array<CssDeclaration>, ?kind:CssOmBlockKind, allowImportant = true) {
		this.parentRule = parentRule;
		this.kind = kind ?? Normal;
		this.allowImportant = allowImportant;
		if (rawDecls != null) loadFrom(rawDecls);
	}

	static function serializeDescriptorValue(vals:Array<CssValue>):String {
		var b = new StringBuf();
		for (v in vals) {
			switch v {
				case Token(_.kind => Url(u)):
					b.add("url(");
					Serializer.string(b, u);
					b.add(")");
				case _:
					b.add(Css.serialize([v]));
			}
		}
		return StringTools.trim(b.toString());
	}

	function loadFrom(rawDecls:Array<CssDeclaration>) {
		declarations.resize(0);
		descriptors.resize(0);
		switch kind {
			case FontFace:
				for (d in rawDecls) {
					if (d.important) continue;
					var n = d.name.startsWith("--") ? d.name : Css.lower(d.name);
					var v = serializeDescriptorValue(d.value);
					if (v == "") continue;
					setDescriptor(n, v);
				}
			case Page:
				for (d in rawDecls) {
					var n = d.name.startsWith("--") ? d.name : Css.lower(d.name);
					var v = StringTools.trim(Css.serialize(d.value));
					if (v == "") continue;
					if (n == "size") {
						var norm = parsePageSize(d.value);
						if (norm != null) putDecl({name: "size", value: norm, important: d.important});
					} else if (n == "page-orientation") {
						var norm = parsePageOrientation(d.value);
						if (norm != null) putDecl({name: "page-orientation", value: norm, important: d.important});
					} else if (PAGE_PROPERTIES.contains(n)) {
						for (c in CssSheet.declared(d)) CssInlineStyle.put(declarations, CssInlineStyle.of(c));
					}
				}
			case Normal:
				for (d in rawDecls) {
					if (!allowImportant && d.important) continue;
					for (c in CssSheet.declared(d)) CssInlineStyle.put(declarations, CssInlineStyle.of(c));
				}
		}
	}

	function putDecl(d:Declaration) {
		CssInlineStyle.put(declarations, d);
	}

	static function parsePageOrientation(vals:Array<CssValue>):Null<String> {
		var items = [for (v in vals) if (!v.match(Token(_.kind => Whitespace))) v];
		if (items.length != 1) return null;
		return switch items[0] {
			case Token(_.kind => Ident(w)):
				var lw = Css.lower(w);
				PAGE_ORIENTATIONS.contains(lw) ? lw : null;
			case _: null;
		}
	}

	static function parsePageSize(vals:Array<CssValue>):Null<String> {
		var items = [for (v in vals) if (!v.match(Token(_.kind => Whitespace))) v];
		if (items.length == 0 || items.length > 2) return null;
		if (items.length == 1) {
			return switch items[0] {
				case Token(_.kind => Ident(w)):
					var lw = Css.lower(w);
					(lw == "auto" || lw == "portrait" || lw == "landscape" || PAGE_SIZE_KEYWORDS.contains(lw)) ? lw : null;
				case Token(_.kind => Dimension(n, _, _, u)) if (n >= 0 && isLengthUnit(u)):
					Css.serialize([items[0]]);
				case Token(_.kind => Number(n, _, _)) if (n == 0):
					"0px";
				case _: null;
			};
		}
		// 2 tokens: either <length> <length>, or <page-size> <orientation>, or <orientation> <page-size>
		var a = items[0], b = items[1];
		var aLen = isNonNegLength(a), bLen = isNonNegLength(b);
		if (aLen && bLen) return Css.serialize([a]) + " " + Css.serialize([b]);
		var aKw:Null<String> = switch a { case Token(_.kind => Ident(w)): Css.lower(w); case _: null; };
		var bKw:Null<String> = switch b { case Token(_.kind => Ident(w)): Css.lower(w); case _: null; };
		if (aKw != null && bKw != null) {
			if (PAGE_SIZE_KEYWORDS.contains(aKw) && (bKw == "portrait" || bKw == "landscape")) return '$aKw $bKw';
			if ((aKw == "portrait" || aKw == "landscape") && PAGE_SIZE_KEYWORDS.contains(bKw)) return '$bKw $aKw';
		}
		return null;
	}

	static function isNonNegLength(v:CssValue):Bool
		return switch v {
			case Token(_.kind => Dimension(n, _, _, u)): n >= 0 && isLengthUnit(u);
			case Token(_.kind => Number(n, _, _)): n == 0;
			case _: false;
		}

	static function isLengthUnit(u:String):Bool {
		var lu = Css.lower(u);
		return lu == "px" || lu == "em" || lu == "rem" || lu == "ex" || lu == "ch"
			|| lu == "cm" || lu == "mm" || lu == "q" || lu == "in" || lu == "pc" || lu == "pt"
			|| lu == "vw" || lu == "vh" || lu == "vmin" || lu == "vmax";
	}

	function setDescriptor(name:String, value:String) {
		for (x in descriptors) {
			if (x.name == name) { x.value = value; return; }
		}
		descriptors.push({name: name, value: value});
	}

	public function getPropertyValue(property:String):String {
		switch kind {
			case FontFace:
				var n = property.startsWith("--") ? property : Css.lower(property);
				for (x in descriptors) if (x.name == n) return x.value;
				return "";
			case Page:
				var n = Css.lower(property);
				if (n == "size" || n == "page-orientation") {
					var d = CssInlineStyle.find(declarations, n);
					return d == null ? "" : d.value;
				}
				return CssInlineStyle.getFrom(declarations, property);
			case Normal:
				return CssInlineStyle.getFrom(declarations, property);
		}
	}

	public function getPropertyPriority(property:String):String {
		if (kind == FontFace || !allowImportant) return "";
		if (kind == Page) {
			var n = Css.lower(property);
			if (n == "size" || n == "page-orientation") {
				var d = CssInlineStyle.find(declarations, n);
				return d != null && d.important ? "important" : "";
			}
		}
		return CssInlineStyle.priorityFrom(declarations, property);
	}

	public function setProperty(property:String, value:String, priority = "") {
		switch kind {
			case FontFace:
				var n = property.startsWith("--") ? property : Css.lower(property);
				if (value == "") {
					removeProperty(property);
					return;
				}
				var p = Css.lower(priority);
				if (p != "") return;
				var d = Css.declaration(n + ":" + value);
				if (d == null || d.important) return;
				setDescriptor(n, serializeDescriptorValue(d.value));
				notify();
			case Page:
				var n = Css.lower(property);
				if (value == "") {
					removeProperty(property);
					return;
				}
				var p = Css.lower(priority);
				if (p != "" && p != "important") return;
				if (n == "size" || n == "page-orientation") {
					var d = Css.declaration(n + ":" + value);
					if (d == null || d.important) return;
					var norm = n == "size" ? parsePageSize(d.value) : parsePageOrientation(d.value);
					if (norm == null) return;
					var imp = p == "important";
					var old = CssInlineStyle.find(declarations, n);
					if (old != null) { old.value = norm; old.important = imp; }
					else declarations.push({name: n, value: norm, important: imp});
					notify();
					return;
				}
				if (!PAGE_PROPERTIES.contains(n)) return;
				if (CssInlineStyle.setOn(declarations, property, value, priority, allowImportant)) notify();
			case Normal:
				if (CssInlineStyle.setOn(declarations, property, value, priority, allowImportant)) notify();
		}
	}

	public function removeProperty(property:String):String {
		switch kind {
			case FontFace:
				var n = property.startsWith("--") ? property : Css.lower(property);
				var old = "";
				var kept = [];
				for (x in descriptors) {
					if (x.name == n) old = x.value else kept.push(x);
				}
				if (kept.length != descriptors.length) {
					descriptors.resize(0);
					for (x in kept) descriptors.push(x);
					notify();
				}
				return old;
			case Page:
				var n = Css.lower(property);
				if (n == "size" || n == "page-orientation") {
					var old = getPropertyValue(n);
					var kept = declarations.filter(d -> d.name != n);
					if (kept.length != declarations.length) {
						declarations.resize(0);
						for (x in kept) declarations.push(x);
						notify();
					}
					return old;
				}
				var res = CssInlineStyle.removeOn(declarations, property);
				if (res.changed) notify();
				return res.old;
			case Normal:
				var res = CssInlineStyle.removeOn(declarations, property);
				if (res.changed) notify();
				return res.old;
		}
	}

	public function cssText():String {
		if (kind == FontFace) {
			return [for (x in descriptors) '${x.name}: ${x.value};'].join(" ");
		}
		return CssInlineStyle.serialize(declarations);
	}

	public function setCssText(text:String) {
		loadFrom(Css.declarations(text));
		notify();
	}

	public function length():Int
		return kind == FontFace ? descriptors.length : declarations.length;

	public function item(i:Int):String {
		if (kind == FontFace) return i >= 0 && i < descriptors.length ? descriptors[i].name : "";
		return i >= 0 && i < declarations.length ? declarations[i].name : "";
	}

	function notify() {
		if (parentRule != null) parentRule.onMutate();
	}
}

// ---- CSSRule base & subclasses

class CssOmRule {
	public static inline var STYLE_RULE = 1;
	public static inline var CHARSET_RULE = 2;
	public static inline var IMPORT_RULE = 3;
	public static inline var MEDIA_RULE = 4;
	public static inline var FONT_FACE_RULE = 5;
	public static inline var PAGE_RULE = 6;
	public static inline var KEYFRAMES_RULE = 7;
	public static inline var KEYFRAME_RULE = 8;
	public static inline var NAMESPACE_RULE = 10;
	public static inline var COUNTER_STYLE_RULE = 11;
	public static inline var SUPPORTS_RULE = 12;
	public static inline var FONT_FEATURE_VALUES_RULE = 14;

	public final type:Int;
	public var parentRule:Null<CssOmRule> = null;
	public var parentStyleSheet:Null<CssOmSheet> = null;
	public var script:Dynamic = null;

	public function new(type:Int)
		this.type = type;

	public function cssText():String
		return "";

	public function onMutate() {
		if (parentStyleSheet != null) parentStyleSheet.onMutate();
	}

	public function detach() {
		parentRule = null;
		parentStyleSheet = null;
	}
}

// (a run of declarations after a nested rule, or in a grouping rule in a style rule)
class CssOmNestedDeclarations extends CssOmRule {
	public final style:CssOmDeclarationBlock;

	public function new(?rawDecls:Array<CssDeclaration>) {
		super(0);
		style = new CssOmDeclarationBlock(this, rawDecls);
	}

	override public function cssText():String
		return style.cssText();
}

class CssOmStyleRule extends CssOmGroupingRule {
	public var selectorText:String;
	public final style:CssOmDeclarationBlock;

	public function new(selectorText:String, ?rawDecls:Array<CssDeclaration>) {
		super(CssOmRule.STYLE_RULE);
		this.selectorText = selectorText;
		this.style = new CssOmDeclarationBlock(this, rawDecls);
	}

	public function setSelectorText(text:String) {
		var ns = parentStyleSheet != null ? parentStyleSheet.namespaces : null;
		var sels = CssOm.selectorsIn(parentRule, Css.values(text), ns);
		if (sels == null) return;
		selectorText = CssOm.serializeSelectorList(sels, ns);
		onMutate();
	}

	override public function cssText():String {
		var body = style.cssText();
		if (cssRules.length > 0) return '$selectorText {' + (body == "" ? "" : "\n  " + body) + serializeBlockBody() + "}";
		return body == "" ? '$selectorText { }' : '$selectorText { $body }';
	}
}

class CssOmRuleList {
	public final rules:Array<CssOmRule>;
	public var script:Dynamic = null;

	public function new(rules:Array<CssOmRule>)
		this.rules = rules;
}

class CssOmGroupingRule extends CssOmRule {
	public final cssRules:Array<CssOmRule> = [];
	public final ruleList:CssOmRuleList;

	public function new(type:Int) {
		super(type);
		ruleList = new CssOmRuleList(cssRules);
	}

	public function insertRule(ruleText:String, index = 0):Int {
		if (index < 0 || index > cssRules.length)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSGroupingRule\': the index provided ($index) is larger than the maximum index (${cssRules.length}).', "IndexSizeError");
		var raw = Css.rule(ruleText);
		// (a run of declarations, in a style rule)
		if (raw == null && CssOm.isNested(this)) {
			var ds = Css.declarations(ruleText);
			if (ds.length > 0) raw = Declarations(ds);
		}
		if (raw == null)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSGroupingRule\': Failed to parse the rule \'$ruleText\'.', "SyntaxError");
		// Reject @charset, @import, @namespace inside grouping rules
		switch raw {
			case At(name, _, _):
				var n = Css.lower(name);
				if (n == "charset")
					throw new DOMException("Cannot insert @charset rule.", "SyntaxError");
				if (n == "import" || n == "namespace" || Std.isOfType(this, CssOmStyleRule) && !["media", "supports", "layer", "container", "scope"].contains(n))
					throw new DOMException('Cannot insert @$n rule inside a grouping rule.', "HierarchyRequestError");
			case _:
		}
		var ns:CssNamespaces = parentStyleSheet != null ? parentStyleSheet.namespaces : {prefixes: new Map()};
		var isConstructed = parentStyleSheet != null && parentStyleSheet.constructed;
		var parsed = CssOm.parseRule(raw, parentStyleSheet, this, ns, isConstructed);
		if (parsed == null)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSGroupingRule\': Failed to parse the rule \'$ruleText\'.', "SyntaxError");
		cssRules.insert(index, parsed);
		onMutate();
		return index;
	}

	public function deleteRule(index:Int) {
		if (index < 0 || index >= cssRules.length)
			throw new DOMException('Failed to execute \'deleteRule\' on \'CSSGroupingRule\': the index provided ($index) is larger than the maximum index (${cssRules.length - 1}).', "IndexSizeError");
		var removed = cssRules.splice(index, 1)[0];
		removed.detach();
		onMutate();
	}

	function serializeBlockBody():String {
		if (cssRules.length == 0) return "\n";
		return "\n" + [for (r in cssRules) if (r.cssText() != "") "  " + r.cssText() + "\n"].join("");
	}

	override public function detach() {
		super.detach();
		for (r in cssRules) r.detach();
	}
}

class CssOmConditionRule extends CssOmGroupingRule {
	public var _conditionText:String;

	public function new(type:Int, conditionText:String) {
		super(type);
		this._conditionText = conditionText;
	}

	public function getConditionText():String
		return _conditionText;
}

class CssOmMediaRule extends CssOmConditionRule {
	public final media:CssOmMediaList;

	public function new(mediaText:String) {
		super(CssOmRule.MEDIA_RULE, mediaText);
		media = new CssOmMediaList(mediaText, () -> onMutate());
	}

	override public function getConditionText():String
		return media.getMediaText();

	override public function cssText():String {
		var m = media.getMediaText();
		var body = serializeBlockBody();
		return '@media $m {$body}';
	}
}

class CssOmSupportsRule extends CssOmConditionRule {
	public function new(conditionText:String) {
		super(CssOmRule.SUPPORTS_RULE, conditionText);
	}

	override public function cssText():String {
		var body = serializeBlockBody();
		return '@supports $_conditionText {$body}';
	}
}

class CssOmImportRule extends CssOmRule {
	public final href:String;
	public final media:CssOmMediaList;
	public final layerName:Null<String>;
	public final supportsText:Null<String>;
	public var styleSheet:Null<CssOmSheet> = null;

	public function new(href:String, mediaText:String, ?layerName:String, ?supportsText:String) {
		super(CssOmRule.IMPORT_RULE);
		this.href = href;
		this.layerName = layerName;
		this.supportsText = supportsText;
		this.media = new CssOmMediaList(mediaText, () -> onMutate());
	}

	override public function cssText():String {
		var b = new StringBuf();
		b.add("@import url(");
		Serializer.string(b, href);
		b.add(")");
		if (layerName != null) {
			if (layerName == "") b.add(" layer") else b.add(' layer($layerName)');
		}
		if (supportsText != null) b.add(' supports($supportsText)');
		var m = media.getMediaText();
		if (m != "") b.add(" " + m);
		b.add(";");
		return b.toString();
	}

	override public function detach() {
		super.detach();
		if (styleSheet != null) {
			styleSheet.parentStyleSheet = null;
			styleSheet.ownerRule = null;
		}
	}
}

class CssOmNamespaceRule extends CssOmRule {
	public final prefix:String;
	public final namespaceURI:String;

	public function new(prefix:String, namespaceURI:String) {
		super(CssOmRule.NAMESPACE_RULE);
		this.prefix = prefix;
		this.namespaceURI = namespaceURI;
	}

	override public function cssText():String {
		var b = new StringBuf();
		b.add("@namespace ");
		if (prefix != "") {
			Serializer.ident(b, prefix);
			b.add(" ");
		}
		b.add("url(");
		Serializer.string(b, namespaceURI);
		b.add(");");
		return b.toString();
	}
}

class CssOmPageRule extends CssOmGroupingRule {
	public var selectorText:String;
	public final style:CssOmDeclarationBlock;

	public function new(selectorText:String, ?rawDecls:Array<CssDeclaration>) {
		super(CssOmRule.PAGE_RULE);
		this.selectorText = selectorText;
		this.style = new CssOmDeclarationBlock(this, rawDecls, Page);
	}

	public function setSelectorText(text:String) {
		var parsed = @:privateAccess CssOm.parsePageSelector(Css.values(text));
		if (parsed == null) return;
		selectorText = parsed;
		onMutate();
	}

	override public function cssText():String {
		var body = style.cssText();
		var head = selectorText == "" ? "@page" : '@page $selectorText';
		return body == "" ? '$head { }' : '$head { $body }';
	}
}

class CssOmFontFaceRule extends CssOmRule {
	public final style:CssOmDeclarationBlock;

	public function new(?rawDecls:Array<CssDeclaration>) {
		super(CssOmRule.FONT_FACE_RULE);
		this.style = new CssOmDeclarationBlock(this, rawDecls, FontFace);
	}

	override public function cssText():String {
		var body = style.cssText();
		return body == "" ? "@font-face { }" : '@font-face { $body }';
	}
}

class CssOmKeyframesRule extends CssOmRule {
	public var name:String;
	public final cssRules:Array<CssOmRule> = [];
	public final ruleList:CssOmRuleList;

	public function new(name:String) {
		super(CssOmRule.KEYFRAMES_RULE);
		this.name = name;
		this.ruleList = new CssOmRuleList(cssRules);
	}

	public function appendRule(ruleText:String) {
		var raw = Css.rule(ruleText);
		if (raw == null) return;
		var kf = CssOm.parseKeyframeRule(raw, this, parentStyleSheet);
		if (kf == null) return;
		cssRules.push(kf);
		onMutate();
	}

	public function findRule(select:String):Null<CssOmKeyframeRule> {
		var key = normalizeKey(select);
		if (key == null) return null;
		var i = cssRules.length - 1;
		while (i >= 0) {
			var kf:CssOmKeyframeRule = cast cssRules[i];
			if (kf.keyText == key) return kf;
			i--;
		}
		return null;
	}

	public function deleteRule(select:String) {
		var key = normalizeKey(select);
		if (key == null) return;
		var i = cssRules.length - 1;
		while (i >= 0) {
			var kf:CssOmKeyframeRule = cast cssRules[i];
			if (kf.keyText == key) {
				cssRules.splice(i, 1);
				kf.detach();
				onMutate();
				return;
			}
			i--;
		}
	}

	override public function detach() {
		super.detach();
		for (r in cssRules) r.detach();
	}

	static function normalizeKey(select:String):Null<String> {
		var parsed = CssOm.parseKeyframeSelectors(Css.values(select));
		return parsed == null ? null : parsed.join(", ");
	}

	static function needsQuotes(name:String):Bool {
		var lw = Css.lower(name);
		return lw == "none" || lw == "initial" || lw == "inherit" || lw == "unset" || lw == "revert" || lw == "revert-layer" || lw == "default";
	}

	override public function cssText():String {
		var body = cssRules.length == 0 ? "" : "\n  " + [for (r in cssRules) r.cssText()].join("\n  ") + "\n";
		var b = new StringBuf();
		b.add("@keyframes ");
		if (needsQuotes(name)) Serializer.string(b, name) else Serializer.ident(b, name);
		b.add(' {$body}');
		return b.toString();
	}
}

class CssOmKeyframeRule extends CssOmRule {
	public var keyText:String;
	public final style:CssOmDeclarationBlock;

	public function new(keyText:String, ?rawDecls:Array<CssDeclaration>) {
		super(CssOmRule.KEYFRAME_RULE);
		this.keyText = keyText;
		this.style = new CssOmDeclarationBlock(this, rawDecls, Normal, false);
	}

	public function setKeyText(text:String) {
		var parsed = CssOm.parseKeyframeSelectors(Css.values(text));
		if (parsed == null)
			throw new DOMException('Failed to set the \'keyText\' property on \'CSSKeyframeRule\': The key \'$text\' is invalid.', "SyntaxError");
		keyText = parsed.join(", ");
		onMutate();
	}

	override public function cssText():String {
		var body = style.cssText();
		return body == "" ? '$keyText { }' : '$keyText { $body }';
	}
}

class CssOmLayerBlockRule extends CssOmGroupingRule {
	public final name:String;

	public function new(name:String) {
		super(0);
		this.name = name;
	}

	override public function cssText():String {
		var body = serializeBlockBody();
		return name == "" ? '@layer {$body}' : '@layer $name {$body}';
	}
}

class CssOmLayerStatementRule extends CssOmRule {
	public final nameList:Array<String>;

	public function new(nameList:Array<String>) {
		super(0);
		this.nameList = nameList;
	}

	override public function cssText():String
		return '@layer ${nameList.join(", ")};';
}

class CssOmCounterStyleRule extends CssOmRule {
	public var name:String;
	public final descriptors:Map<String, String> = new Map();

	public function new(name:String, ?rawDecls:Array<CssDeclaration>) {
		super(CssOmRule.COUNTER_STYLE_RULE);
		this.name = name;
		if (rawDecls != null) {
			for (d in rawDecls) {
				if (d.important) continue;
				var n = Css.lower(d.name);
				var v = StringTools.trim(Css.serialize(d.value));
				if (v != "") descriptors.set(n, v);
			}
		}
	}

	public function getDesc(k:String):String
		return descriptors.get(k) ?? "";

	public function setDesc(k:String, v:String) {
		if (v == "") descriptors.remove(k) else descriptors.set(k, v);
		onMutate();
	}

	override public function cssText():String {
		var parts = [for (k => v in descriptors) '$k: $v;'];
		var body = parts.join(" ");
		return body == "" ? '@counter-style $name { }' : '@counter-style $name { $body }';
	}
}

class CssOmContainerRule extends CssOmConditionRule {
	public final containerName:String;
	public final containerQuery:String;

	public function new(prelude:Array<CssValue>) {
		super(0, [for (q in CssContainer.list(prelude)) StringTools.trim((CssContainer.parse(q).name ?? "") + " " + query(q))].join(", "));
		containerName = CssContainer.parse(prelude).name ?? "";
		containerQuery = query(prelude);
	}

	static function query(prelude:Array<CssValue>):String
		return StringTools.trim(~/\bstyle\(/gi.replace(Css.serialize(CssContainer.query(prelude)), "style("));

	override public function cssText():String {
		var body = serializeBlockBody();
		return '@container $_conditionText {$body}';
	}
}

class CssOmScopeRule extends CssOmGroupingRule {
	public final start:Null<String>;
	public final end:Null<String>;

	public function new(start:Null<String>, end:Null<String>) {
		super(0);
		this.start = start;
		this.end = end;
	}

	override public function cssText():String {
		var body = serializeBlockBody();
		return "@scope" + (start == null ? "" : ' ($start)') + (end == null ? "" : ' to ($end)') + ' {$body}';
	}
}

class CssOmFontFeatureValuesMap {
	public final name:String;
	public final owner:CssOmFontFeatureValuesRule;
	public final keysOrder:Array<String> = [];
	public final entries:Map<String, Array<Int>> = new Map();
	public var script:Dynamic = null;

	public function new(name:String, owner:CssOmFontFeatureValuesRule) {
		this.name = name;
		this.owner = owner;
	}

	public function size():Int
		return keysOrder.length;

	public function getValues(k:String):Null<Array<Int>>
		return entries.get(k);

	public function hasKey(k:String):Bool
		return entries.exists(k);

	public function setValues(k:String, vals:Array<Int>) {
		if (!entries.exists(k)) keysOrder.push(k);
		entries.set(k, vals.copy());
		owner.onMutate();
	}

	public function deleteKey(k:String):Bool {
		if (!entries.exists(k)) return false;
		entries.remove(k);
		keysOrder.remove(k);
		owner.onMutate();
		return true;
	}

	public function clearAll() {
		if (keysOrder.length == 0) return;
		keysOrder.resize(0);
		entries.clear();
		owner.onMutate();
	}

	public function serializeBlock():String {
		if (keysOrder.length == 0) return "";
		var decls = [for (k in keysOrder) '$k: ${entries.get(k).join(" ")};'];
		return '@$name { ${decls.join(" ")} }';
	}
}

class CssOmFontFeatureValuesRule extends CssOmRule {
	public var fontFamily:String;
	public final annotation:CssOmFontFeatureValuesMap;
	public final ornaments:CssOmFontFeatureValuesMap;
	public final stylistic:CssOmFontFeatureValuesMap;
	public final swash:CssOmFontFeatureValuesMap;
	public final styleset:CssOmFontFeatureValuesMap;
	public final characterVariant:CssOmFontFeatureValuesMap;

	public function new(fontFamily:String) {
		super(CssOmRule.FONT_FEATURE_VALUES_RULE);
		this.fontFamily = fontFamily;
		annotation = new CssOmFontFeatureValuesMap("annotation", this);
		ornaments = new CssOmFontFeatureValuesMap("ornaments", this);
		stylistic = new CssOmFontFeatureValuesMap("stylistic", this);
		swash = new CssOmFontFeatureValuesMap("swash", this);
		styleset = new CssOmFontFeatureValuesMap("styleset", this);
		characterVariant = new CssOmFontFeatureValuesMap("character-variant", this);
	}

	public function mapFor(name:String):Null<CssOmFontFeatureValuesMap>
		return switch name {
			case "annotation": annotation;
			case "ornaments": ornaments;
			case "stylistic": stylistic;
			case "swash": swash;
			case "styleset": styleset;
			case "character-variant": characterVariant;
			case _: null;
		}

	override public function cssText():String {
		var blocks = [];
		for (m in [stylistic, styleset, characterVariant, swash, ornaments, annotation]) {
			var s = m.serializeBlock();
			if (s != "") blocks.push(s);
		}
		var body = blocks.length == 0 ? "" : " " + blocks.join(" ") + " ";
		return '@font-feature-values $fontFamily {$body}';
	}
}

// ---- CSSStyleSheet (extends StyleSheetData for zero-coupling interop with ShadowRoot & CssCascade)

class CssOmSheet extends StyleSheetData {
	public var constructed:Bool = false;
	public var ownerNode:Null<Element> = null;
	public var ownerRule:Null<CssOmRule> = null;
	public var parentStyleSheet:Null<CssOmSheet> = null;
	public var href:Null<String> = null;
	public var title:Null<String> = null;
	public var baseURL:Null<String> = null;
	public final mediaList:CssOmMediaList;
	public final cssRules:Array<CssOmRule> = [];
	public final ruleList:CssOmRuleList;
	public var namespaces:CssNamespaces = {prefixes: new Map()};
	public var disallowModification:Bool = false;

	// Track <style> element DOM children so direct DOM edits re-parse automatically
	public var modifiedByCssOm:Bool = false;
	public var mediaModified:Bool = false;
	var cssTextDirty:Bool = false;
	var sourceText:Null<String> = null;
	var lastFirstChild:Null<Node> = null;
	var lastChildCount:Int = -1;

	public function new(?ownerDocument:Document, ?mediaText:String, disabled = false, constructed = true, ?baseURL:String, ?sharedMedia:CssOmMediaList) {
		super(ownerDocument, mediaText, disabled);
		this.constructed = constructed;
		this.baseURL = baseURL;
		this.ruleList = new CssOmRuleList(cssRules);
		if (sharedMedia != null) {
			this.mediaList = sharedMedia;
		} else {
			this.mediaList = new CssOmMediaList(mediaText, () -> {
				this.media = mediaList.getMediaText();
				this.mediaModified = true;
				this.version++;
				if (unused()) return;
				StyleSheetData.globalVersion++;
				if (this.ownerDocument != null) this.ownerDocument.bumpSheets();
				else if (this.ownerNode != null && this.ownerNode.ownerDocument != null) this.ownerNode.ownerDocument.bumpSheets();
			});
		}
		this.media = mediaList.getMediaText();
	}

	static function countChildren(el:Element):Int {
		var n = 0;
		var c = el.firstChild;
		while (c != null) { n++; c = c.nextSibling; }
		return n;
	}

	function snapshotOwnerDom() {
		if (ownerNode != null) {
			sourceText = ownerNode.textContent;
			lastFirstChild = ownerNode.firstChild;
			lastChildCount = countChildren(ownerNode);
		}
	}

	public function syncFromOwnerDom():Bool {
		if (ownerNode == null) return false;
		var curText = ownerNode.textContent;
		var curFirst = ownerNode.firstChild;
		var curCount = countChildren(ownerNode);
		if (curText != sourceText || curFirst != lastFirstChild || curCount != lastChildCount) {
			parseText(curText, true);
			modifiedByCssOm = false;
			lastFirstChild = curFirst;
			lastChildCount = curCount;
			return true;
		}
		return false;
	}

	public function parseText(text:String, allowImport = true) {
		detachAll();
		namespaces = {prefixes: new Map()};
		var rawRules = Css.sheet(text);
		var allowImports = allowImport;
		var allowNamespaces = true;
		for (raw in rawRules) {
			switch raw {
				case At(name, _, _):
					var n = Css.lower(name);
					if (n == "charset") continue;
					if (n == "import") {
						if (!allowImports) continue;
						var r = CssOm.parseRule(raw, this, null, namespaces, constructed);
						if (r != null) cssRules.push(r);
						continue;
					}
					if (n == "namespace") {
						if (!allowNamespaces) continue;
						allowImports = false;
						var r = CssOm.parseRule(raw, this, null, namespaces, constructed);
						if (r != null) {
							var nr:CssOmNamespaceRule = cast r;
							if (nr.prefix == "") namespaces.defaultNamespace = nr.namespaceURI
							else namespaces.prefixes.set(nr.prefix, nr.namespaceURI);
							cssRules.push(nr);
						}
						continue;
					}
					var r = CssOm.parseRule(raw, this, null, namespaces, constructed);
					if (r != null) {
						if (n != "layer" || Std.isOfType(r, CssOmLayerBlockRule)) allowImports = false;
						allowNamespaces = false;
						cssRules.push(r);
					}
				case Qualified(_, _, _):
					var r = CssOm.parseRule(raw, this, null, namespaces, constructed);
					if (r != null) {
						allowImports = false;
						allowNamespaces = false;
						cssRules.push(r);
					}
				case Declarations(_):
			}
		}
		this.cssText = [for (r in cssRules) r.cssText()].join("\n");
		this.sourceText = text;
		if (ownerNode != null) {
			lastFirstChild = ownerNode.firstChild;
			lastChildCount = countChildren(ownerNode);
		}
	}

	public function replaceSyncOm(text:String) {
		if (!constructed || disallowModification)
			throw new DOMException("Failed to execute 'replaceSync' on 'CSSStyleSheet': Can't call replaceSync on non-constructed CSSStyleSheets.", "NotAllowedError");
		parseText(text, false);
		modifiedByCssOm = true;
		replace(this.cssText);
	}

	public function insertRule(ruleText:String, index = 0):Int {
		if (disallowModification)
			throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Modification is not allowed.", "NotAllowedError");
		if (index < 0 || index > cssRules.length)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSStyleSheet\': The index provided ($index) is larger than the maximum index (${cssRules.length}).', "IndexSizeError");
		var raw = Css.rule(ruleText);
		if (raw == null)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSStyleSheet\': Failed to parse the rule \'$ruleText\'.', "SyntaxError");

		var atName:Null<String> = switch raw {
			case At(name, _, _): Css.lower(name);
			case _: null;
		};
		if (atName == "charset")
			throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to insert the rule '@charset'.", "SyntaxError");
		if (atName == "import" && constructed)
			throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': @import rules are not allowed in constructed stylesheets.", "SyntaxError");

		var parsed = CssOm.parseRule(raw, this, null, namespaces, constructed);
		if (parsed == null)
			throw new DOMException('Failed to execute \'insertRule\' on \'CSSStyleSheet\': Failed to parse the rule \'$ruleText\'.', "SyntaxError");

		// CSSOM §6.4.1 rule ordering validation
		if (parsed.type == CssOmRule.IMPORT_RULE) {
			for (k in 0...index) {
				var r = cssRules[k];
				if (r.type != CssOmRule.IMPORT_RULE && !Std.isOfType(r, CssOmLayerStatementRule))
					throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to insert @import rule after non-@import rule.", "HierarchyRequestError");
			}
		} else if (parsed.type == CssOmRule.NAMESPACE_RULE) {
			for (k in 0...cssRules.length) {
				var r = cssRules[k];
				if (r.type != CssOmRule.IMPORT_RULE && r.type != CssOmRule.NAMESPACE_RULE && !Std.isOfType(r, CssOmLayerStatementRule))
					throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to insert @namespace rule when other rules exist.", "InvalidStateError");
			}
			for (k in index...cssRules.length) {
				if (cssRules[k].type == CssOmRule.IMPORT_RULE)
					throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to insert @namespace rule before @import.", "HierarchyRequestError");
			}
			var nr:CssOmNamespaceRule = cast parsed;
			if (nr.prefix == "") namespaces.defaultNamespace = nr.namespaceURI
			else namespaces.prefixes.set(nr.prefix, nr.namespaceURI);
		} else if (Std.isOfType(parsed, CssOmLayerStatementRule)) {
		} else {
			for (k in index...cssRules.length) {
				var r = cssRules[k];
				if (r.type == CssOmRule.IMPORT_RULE || r.type == CssOmRule.NAMESPACE_RULE)
					throw new DOMException("Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to insert rule before @import or @namespace.", "HierarchyRequestError");
			}
		}

		cssRules.insert(index, parsed);
		onMutate();
		return index;
	}

	public function deleteRule(index:Int) {
		if (disallowModification)
			throw new DOMException("Failed to execute 'deleteRule' on 'CSSStyleSheet': Modification is not allowed.", "NotAllowedError");
		if (index < 0 || index >= cssRules.length)
			throw new DOMException('Failed to execute \'deleteRule\' on \'CSSStyleSheet\': The index provided ($index) is larger than the maximum index (${cssRules.length - 1}).', "IndexSizeError");
		var target = cssRules[index];
		if (target.type == CssOmRule.NAMESPACE_RULE) {
			for (r in cssRules) {
				if (r.type != CssOmRule.IMPORT_RULE && r.type != CssOmRule.NAMESPACE_RULE)
					throw new DOMException("Failed to execute 'deleteRule' on 'CSSStyleSheet': Cannot delete @namespace rule while other rules exist.", "InvalidStateError");
			}
		}
		cssRules.splice(index, 1);
		target.detach();
		if (target.type == CssOmRule.NAMESPACE_RULE) rebuildNamespaces();
		onMutate();
	}

	function rebuildNamespaces() {
		namespaces = {prefixes: new Map()};
		for (r in cssRules) {
			if (r.type == CssOmRule.NAMESPACE_RULE) {
				var nr:CssOmNamespaceRule = cast r;
				if (nr.prefix == "") namespaces.defaultNamespace = nr.namespaceURI
				else namespaces.prefixes.set(nr.prefix, nr.namespaceURI);
			}
		}
	}

	function detachAll() {
		for (r in cssRules) r.detach();
		cssRules.resize(0);
	}

	public function syncCssText() {
		if (!cssTextDirty) return;
		cssTextDirty = false;
		this.cssText = [for (r in cssRules) r.cssText()].join("\n");
	}

	public function onMutate() {
		if (ownerNode != null) snapshotOwnerDom();
		modifiedByCssOm = true;
		if (ownerNode != null && !constructed) {
			cssTextDirty = true;
		} else {
			cssTextDirty = false;
			this.cssText = [for (r in cssRules) r.cssText()].join("\n");
		}
		this.version++;
		if (unused()) return;
		StyleSheetData.globalVersion++;
		if (ownerDocument != null) ownerDocument.bumpSheets();
		else if (ownerNode != null && ownerNode.ownerDocument != null) ownerNode.ownerDocument.bumpSheets();
	}

	// (a script's own sheet no cascade has read: nothing is styled by it)
	inline function unused():Bool
		return constructed && parsed == null;

	// ---- Live <style> element sheet management

	static final styleSheets = new haxe.ds.ObjectMap<Element, CssOmSheet>();
	static final HTML_NS = "http://www.w3.org/1999/xhtml";
	static final SVG_NS = "http://www.w3.org/2000/svg";

	public static function forStyleElement(el:Element):Null<CssOmSheet> {
		if (!el.isConnected) {
			var old = styleSheets.get(el);
			if (old != null) {
				old.ownerNode = null;
				old.parentStyleSheet = null;
				old.ownerRule = null;
				styleSheets.remove(el);
			}
			return null;
		}
		var typeAttr = el.getAttribute("type");
		if (typeAttr != null && typeAttr != "" && Css.lower(StringTools.trim(typeAttr)) != "text/css") return null;

		var sheet = styleSheets.get(el);
		if (sheet == null) {
			var mediaAttr = el.getAttribute("media") ?? "";
			var titleAttr = el.getAttribute("title");
			sheet = new CssOmSheet(el.ownerDocument, mediaAttr, false, false);
			sheet.ownerNode = el;
			sheet.title = (titleAttr != null && titleAttr != "") ? titleAttr : null;
			sheet.parseText(el.textContent, true);
			styleSheets.set(el, sheet);
		} else {
			sheet.syncFromOwnerDom();
		}
		return sheet;
	}

	// Fast per-element CSSOM override lookup used by CssCascade.styleOverride.
	public static function overrideForStyle(el:Element):Null<StyleSheetData> {
		var sheet = styleSheets.get(el);
		if (sheet == null) return null;
		if (!el.isConnected) {
			sheet.ownerNode = null;
			sheet.parentStyleSheet = null;
			sheet.ownerRule = null;
			styleSheets.remove(el);
			return null;
		}
		sheet.syncFromOwnerDom();
		if (!sheet.modifiedByCssOm && !sheet.disabled && !sheet.mediaModified) return null;
		sheet.syncCssText();
		return sheet;
	}

	// Collect connected <style> elements in `doc` (including shadow trees) that have active CSSOM overrides
	public static function collectOverrides(doc:Document):Array<{el:Element, sheet:CssOmSheet}> {
		var out:Array<{el:Element, sheet:CssOmSheet}> = [];
		for (el => sheet in styleSheets) {
			if (el.ownerDocument != doc) continue;
			if (!el.isConnected) {
				sheet.ownerNode = null;
				sheet.parentStyleSheet = null;
				sheet.ownerRule = null;
				styleSheets.remove(el);
				continue;
			}
			sheet.syncFromOwnerDom();
			if (sheet.modifiedByCssOm || sheet.disabled || sheet.mediaModified) {
				sheet.syncCssText();
				out.push({el: el, sheet: sheet});
			}
		}
		return out;
	}

	// Collect live StyleSheetList entries for a Document (or ShadowRoot) in tree order
	public static function collectDocumentSheets(root:Node):Array<CssOmSheet> {
		var out:Array<CssOmSheet> = [];
		var n:Null<Node> = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if ((el.namespaceURI == HTML_NS || el.namespaceURI == SVG_NS) && el.localName == "style") {
					var s = forStyleElement(el);
					if (s != null) out.push(s);
				}
			}
			if (n.firstChild != null) {
				n = n.firstChild;
			} else {
				while (n != null && n != root && n.nextSibling == null) n = n.parentNode;
				n = (n == null || n == root) ? null : n.nextSibling;
			}
		}
		return out;
	}
}

class CssOmStyleSheetList {
	public final root:Node;
	public var script:Dynamic = null;

	public function new(root:Node)
		this.root = root;

	public inline function sheets():Array<CssOmSheet>
		return CssOmSheet.collectDocumentSheets(root);
}

@:structInit class CssOmDescriptor {
	public var name:String;
	public var value:String;
}
