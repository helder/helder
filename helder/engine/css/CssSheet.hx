package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssDeclaration;
import helder.core.css.CssRule;
import helder.core.css.CssToken;
import helder.core.css.CssValue;

import helder.engine.css.CssSelector;
import helder.engine.css.CssTerm;
import helder.engine.dom.Element;

using Lambda;
using StringTools;

enum CssOrigin {
	UserAgent;
	User;
	Author;
}

// A declaration compiled for the cascade: a longhand (a shorthand's
// expanded, an alias as its property), its specified value, its
// importance. values: a custom property's or a value to substitute's
// component values; shorthand: the shorthand a pending-substitution
// value came from (the longhand is taken from it once substituted). id:
// the longhand's CssProperty, -1 for a custom property.
@:structInit
class CssDeclared {
	public var property:String;
	public var id:Int;
	public var value:CssSpecified;
	public var important:Bool;
	public var values:Null<Array<CssValue>> = null;
	public var shorthand:Null<String> = null;
}

// An @page rule: its selectors (a name and :first, :left, :right, :blank),
// its declarations (the page's properties) and descriptors (size,
// marks, bleed, page-orientation: as written), its margin boxes' (by
// name: top-left, ...). For the paged layout to cascade.
@:structInit
class CssPageRule {
	public var selectors:Array<{name:Null<String>, pseudos:Array<String>}>;
	public var declarations:Array<CssDeclared>;
	public var descriptors:Array<CssDeclaration>;
	public var margins:Map<String, Array<CssDeclared>>;
	public var origin:CssOrigin;
	public var order:Int;
}

// @font-face's and @counter-style's descriptors as written, for the
// font and list stages.
typedef CssFontFace = {descriptors:Array<CssDeclaration>, url:Null<String>}
@:structInit
class CssCounterStyle {
	public var name:String;
	public var descriptors:Array<CssDeclaration>;
}
// @font-palette-values --name { font-family; base-palette; override-colors }
typedef CssFontPaletteValues = {name:String, descriptors:Array<CssDeclaration>}
// @font-feature-values families { @stylistic { name: 1 } ... }: by feature type (stylistic, styleset...), a
// name's values
typedef CssFontFeatureValues = {families:Array<String>, values:Map<String, Map<String, Array<Int>>>}

// An @keyframes rule (Animations 1 §3): its name and its keyframes, each at its offsets (0 to 1) with its
// declarations (an animation-timing-function the easing from it, an animation-composition how it combines; !important ones and the other animation-* left out)
typedef CssKeyframes = {name:String, frames:Array<CssKeyframe>}

// (ranges: the timeline range each offset is in, "entry 20%", null the animation's own; none where no one has one)
@:structInit class CssKeyframe {
	public var offsets:Array<Float>;
	public var ranges:Null<Array<Null<String>>> = null;
	public var declarations:Array<CssDeclared>;
}

enum CssSheetRule {
	Style(selectors:Array<CssSelector>, declarations:Array<CssDeclared>);
	Media(media:CssMedia, rules:Array<CssSheetRule>);
	// a layer's full name (a.b); null: an anonymous one; rules null: the statement form
	Layer(name:Null<String>, rules:Null<Array<CssSheetRule>>);
	Import(sheet:CssSheet, media:CssMedia, layer:Null<String>, anonymous:Bool);
	Page(rule:CssPageRule);
	FontFace(face:CssFontFace);
	CounterStyle(style:CssCounterStyle);
	FontPaletteValues(palette:CssFontPaletteValues);
	FontFeatureValues(values:CssFontFeatureValues);
	Property(rule:helder.engine.css.CssSyntax.CssPropertyRule);
	Keyframes(rule:CssKeyframes);
	// start null: the style element's parent; end null: no limit
	Scope(start:Null<Array<CssSelector>>, end:Null<Array<CssSelector>>, rules:Array<CssSheetRule>);
}

// A sheet of a document or a shadow tree: its media, the <style> or <link> it is of
@:structInit
class CssTreeSheet {
	public var sheet:CssSheet;
	public var media:Null<CssMedia>;
	public var owner:Null<Element> = null;
}

typedef CssSheetLoader = (url:String) -> Null<{bytes:haxe.io.Bytes, ?charset:String}>;

typedef CssSheetOptions = {
	// the sheet's URL, what @import and url() resolve against
	?url:String,
	// an @import's text, by its absolute URL (null: not loaded)
	?load:(url:String) -> Null<String>,
	// an @import's source bytes and optional transport charset
	?loadBytes:CssSheetLoader,
	// the referring document's or stylesheet's encoding
	?encoding:String
}

// A style sheet parsed once for the cascade (Cascade 5, Conditional 3):
// its style rules' selectors and compiled declarations, @media and
// @layer as blocks around them, @supports evaluated now, @import loaded
// through the caller's function (once each, in order), @namespace for
// the selectors; @page, @font-face and @counter-style kept as data.
// Invalid rules and declarations are dropped, as the spec says.
@:hxmc.memo
class CssSheet {
	public final origin:CssOrigin;
	public final url:Null<String>;
	public final rules:Array<CssSheetRule>;
	// (each rule as text: CssStyles.updateSheets', what changed of a sheet)
	@:allow(helder.engine.css.CssStyles) var keys:Null<Array<String>> = null;

	function new(origin:CssOrigin, url:Null<String>, rules:Array<CssSheetRule>) {
		this.origin = origin;
		this.url = url;
		this.rules = rules;
	}

	public static function parse(text:String, origin:CssOrigin, ?options:CssSheetOptions):CssSheet {
		// (its var()s read again when substituted: CssResolver's)
		CssResolver.rereads();
		return new Builder(origin, options ?? {}, 0).sheet(Css.sheet(text));
	}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	static final parsedUrlCache = new Map<String, {len:Int, h1:Int, h2:Int, origin:CssOrigin, sheet:CssSheet}>();
	static var parsedUrlCacheCount = 0;

	// (two independent 32-bit hashes + length: identifies a sheet's text without retaining the raw CSS string)
	static inline function hash1(s:String):Int {
		var h = 0x811c9dc5;
		for (i in 0...s.length) {
			h ^= StringTools.fastCodeAt(s, i);
			h = (h * 16777619) | 0;
		}
		return h;
	}

	static inline function hash2(s:String):Int {
		var h = 5381;
		for (i in 0...s.length) h = (((h << 5) + h) ^ StringTools.fastCodeAt(s, i)) | 0;
		return h;
	}

	public static function prewarmUrl(url:String, text:String, origin:CssOrigin = Author):Void {
		if (text == null || text.length == 0 || text.indexOf("@import") >= 0 || text.indexOf("@IMPORT") >= 0) return;
		var len = text.length, h1 = hash1(text), h2 = hash2(text);
		var hit = parsedUrlCache.get(url);
		if (hit != null && hit.origin == origin && hit.len == len && hit.h1 == h1 && hit.h2 == h2) return;
		CssResolver.rereads();
		var built = new Builder(origin, {url: url}, 0).sheet(Css.sheet(text));
		if (parsedUrlCacheCount >= 512) {
			parsedUrlCache.clear();
			parsedUrlCacheCount = 0;
			SheetIntern.clearShared();
		}
		parsedUrlCache.set(url, {len: len, h1: h1, h2: h2, origin: origin, sheet: built});
		parsedUrlCacheCount++;
	}

	@:allow(helder.engine.css) static function fromUrl(url:String, origin:CssOrigin, options:CssSheetOptions, depth = 0):Null<CssSheet> {
		var resource = options.loadBytes == null ? null : options.loadBytes(url);
		var encoding = options.encoding;
		var text:Null<String>;
		if (resource != null) {
			var decoded = Css.decode(resource.bytes, resource.charset, encoding);
			text = decoded.text;
			encoding = decoded.encoding;
		} else
			text = options.load == null ? null : options.load(url);
		if (text == null) return null;
		var cacheable = (depth == 0 && text.indexOf("@import") < 0 && text.indexOf("@IMPORT") < 0);
		var len = 0, h1 = 0, h2 = 0;
		if (cacheable) {
			len = text.length;
			h1 = hash1(text);
			h2 = hash2(text);
			var hit = parsedUrlCache.get(url);
			if (hit != null && hit.origin == origin && hit.len == len && hit.h1 == h1 && hit.h2 == h2) return hit.sheet;
		}
		CssResolver.rereads();
		var built = new Builder(origin, {url: url, load: options.load, loadBytes: options.loadBytes, encoding: encoding}, depth).sheet(Css.sheet(text));
		if (cacheable) {
			if (parsedUrlCacheCount >= 512) {
				parsedUrlCache.clear();
				parsedUrlCacheCount = 0;
				SheetIntern.clearShared();
			}
			parsedUrlCache.set(url, {len: len, h1: h1, h2: h2, origin: origin, sheet: built});
			parsedUrlCacheCount++;
		}
		return built;
	}

	// Rules read before (CssScope's, scoped) compiled as parse compiles text's.
	@:allow(helder.engine.css) @:allow(helder.core.css) static function of(rules:Array<CssRule>, origin:CssOrigin, ?options:CssSheetOptions):CssSheet {
		CssResolver.rereads();
		return new Builder(origin, options ?? {}, 0).sheet(rules);
	}

	static final EMPTY_DECLS:Array<CssDeclared> = [];
	static final WIDE_CACHE = new Map<String, CssSpecified>();

	static inline function wide(k:String):CssSpecified {
		var w = WIDE_CACHE.get(k);
		if (w == null) {
			w = CssSpecified.Wide(k);
			WIDE_CACHE.set(k, w);
		}
		return w;
	}

	// A style attribute's declarations (author, compiled).
	public static function attribute(text:String):Array<CssDeclared>
		return compile(Css.declarations(text));

	public static function compile(declarations:Array<CssDeclaration>):Array<CssDeclared> {
		CssResolver.rereads();
		if (declarations.length == 0) return EMPTY_DECLS;
		var out = [];
		for (d in declarations) declaredInto(d, out, null);
		return out.length == 0 ? EMPTY_DECLS : out;
	}

	@:allow(helder.engine.css) static function compileWith(declarations:Array<CssDeclaration>, intern:Null<SheetIntern>):Array<CssDeclared> {
		CssResolver.rereads();
		if (declarations.length == 0) return EMPTY_DECLS;
		var out = [];
		for (d in declarations) declaredInto(d, out, intern);
		return out.length == 0 ? EMPTY_DECLS : out;
	}

	// A declaration as the longhands it sets, none when invalid.
	public static function declared(d:CssDeclaration):Array<CssDeclared> {
		var out = [];
		declaredInto(d, out, null);
		return out;
	}

	static function declaredInto(d:CssDeclaration, out:Array<CssDeclared>, intern:Null<SheetIntern>):Void {
		// (-- alone: reserved, Variables 1 §2)
		if (d.name == "--") return;
		if (d.name.startsWith("--")) {
			var text = d.text ?? Css.serialize(d.value);
			if (intern != null) {
				out.push(intern.customDecl(d.name, text, d.important, d.value));
			} else {
				out.push({property: d.name, id: -1, value: Unresolved(text), important: d.important, values: d.value});
			}
			return;
		}
		var name = Css.lower(d.name);
		var p = CssGrammars.property(name);
		if (p == null) return;
		if (CssStyles.usesAttr(d.value)) CssValues.typed ??= (syntax, text) -> {
			var v = Css.values(text), s = StringTools.trim(Css.serialize(syntax));
			// (*: the universal syntax, any tokens)
			v.length > 0 && (s == "*" || CssMatch.match(CssGrammars.of(s), v, []) != null) ? v : null;
		}
		var value = CssValues.read(name, d.value);
		if (value == null) return;
		// (a legacy name is its property; page-break-* sets break-*, Break 3 §3.4)
		if (p.alias != null) name = p.alias;
		if (name.startsWith("page-break-")) {
			for (c in pageBreak(name, value, d.important)) out.push(c);
			return;
		}
		if (!CssShorthands.isShorthand(name)) {
			var pid = id(name);
			if (intern != null) {
				out.push(intern.longhandDecl(name, pid, value, d.important, d.value));
			} else {
				var v = switch value {
					case Wide(k): wide(k);
					case _: value;
				};
				out.push({property: name, id: pid, value: v, important: d.important, values: v.match(Unresolved(_)) ? d.value : null});
			}
			return;
		}
		var longhands = CssShorthands.longhands(name);
		switch value {
			case Wide(k):
				var w = wide(k);
				for (l in longhands) {
					var pid = id(l);
					out.push(intern != null ? intern.wideDecl(l, pid, w, d.important) : {property: l, id: pid, value: w, important: d.important});
				}
			case Unresolved(t):
				if (intern != null) {
					var vals = intern.values(t, d.value);
					var spec = intern.unresolved(t);
					for (l in longhands) out.push(intern.shorthandUnresolvedDecl(l, id(l), spec, t, d.important, vals, name));
				} else {
					for (l in longhands) out.push({property: l, id: id(l), value: value, important: d.important, values: d.value, shorthand: name});
				}
			case Terms(terms):
				var parts = CssShorthands.expand(name, terms);
				if (parts != null) for (l in longhands) if (parts.exists(l)) {
					var pid = id(l);
					var ts = parts[l];
					out.push(intern != null ? intern.termsDecl(l, pid, ts, d.important) : {property: l, id: pid, value: Terms(ts), important: d.important});
				}
			// (a compiled sheet's, not a parsed one's)
			case Computed(_):
		}
	}

	static function pageBreak(name:String, value:CssSpecified, important:Bool):Array<CssDeclared> {
		var to = "break-" + name.substr("page-break-".length);
		return switch value {
			case Terms([Keyword("always")]): [{property: to, id: id(to), value: Terms([Keyword("page")]), important: important}];
			case Terms([Keyword("avoid")]) if (to == "break-inside"): [{property: to, id: id(to), value: Terms([Keyword("avoid")]), important: important}];
			case _: [{property: to, id: id(to), value: value, important: important}];
		}
	}

	// (a longhand the cascade doesn't keep, all's page-break-*: -2)
	static function id(longhand:String):Int {
		var p = CssProperties.of(longhand);
		return p == null ? -2 : (p : Int);
	}

	static final RANGES = "cover contain entry exit entry-crossing exit-crossing scroll".split(" ");

	// A keyframe's selectors: from, to, percentages from 0 to 100, or a timeline range's; null where one is none of these.
	public static function keyframeKeys(prelude:Array<CssValue>):Null<Array<CssKeyframeKey>> {
		var out:Array<CssKeyframeKey> = [];
		for (part in Css.list(Css.serialize(prelude))) {
			var items = [for (v in part) if (!v.match(Token(_.kind => Whitespace))) v], range:Null<String> = null;
			switch items {
				case [Token(_.kind => Ident(w)), _] if (RANGES.contains(Css.lower(w))):
					range = Css.lower(w);
					items.shift();
				case _:
			}
			var percent = switch items {
				case [Token(_.kind => Ident(w))] if (range == null): Css.lower(w) == "from" ? 0.0 : Css.lower(w) == "to" ? 100.0 : null;
				case [Token(_.kind => Percentage(n, _, _))] if (range != null || n >= 0 && n <= 100): n;
				case [Function(_, _, _, _)]: switch CssSyntax.match("<percentage>", items) {
						case [Percentage(n) | Calc(Value(n, "%"), _, _)]: range != null ? n : Math.max(0, Math.min(100, n));
						case _: null;
					}
				case _: null;
			}
			if (percent == null) return null;
			out.push({percent: percent, range: range});
		}
		return out.length == 0 ? null : out;
	}

	// (whether a keyframe may declare it: no animation property but these)
	public static function keyframable(name:String):Bool
		return !StringTools.startsWith(name, "animation") && !StringTools.startsWith(name, "-webkit-animation") || StringTools.endsWith(name, "-timing-function")
			|| name == "animation-composition";

	// layer names, comma-separated: idents joined by dots, no white space in one; null where they aren't
	public static function layerNames(prelude:Array<CssValue>):Null<Array<String>> {
		var out = [], cur = "", named = false, spaced = false;
		for (v in prelude) switch v {
			case Token(_.kind => Whitespace): spaced = cur != "";
			case Token(_.kind => Ident(w)) if (!named && !spaced && !CssKeyword.reserved(Css.lower(w))):
				cur += w;
				named = true;
			case Token(_.kind => Delim(".")) if (named && !spaced):
				cur += ".";
				named = false;
			case Token(_.kind => Comma) if (named):
				out.push(cur);
				cur = "";
				named = spaced = false;
			case _: return null;
		}
		if (named) out.push(cur) else if (cur != "" || out.length > 0) return null;
		return out;
	}
}

@:structInit
class CssKeyframeKey {
	public var percent:Float;
	public var range:Null<String>;
}

private class SheetIntern {
	// (bounded cross-sheet caches for parsed component values & simple specified values;
	// cleared alongside parsedUrlCache so memory stays bounded across navigations)
	static final sharedValMap = new Map<String, Array<CssValue>>();
	static var sharedValCount = 0;
	static final sharedUnresMap = new Map<String, CssSpecified>();
	static var sharedUnresCount = 0;
	static final sharedTermSpecMap = new Map<String, CssSpecified>();
	static var sharedTermSpecCount = 0;
	static inline var MAX_SHARED = 8192;

	public static function clearShared() {
		sharedValMap.clear();
		sharedValCount = 0;
		sharedUnresMap.clear();
		sharedUnresCount = 0;
		sharedTermSpecMap.clear();
		sharedTermSpecCount = 0;
	}

	// (per-sheet declaration intern table: freed as soon as Builder.sheet() returns)
	final declMap = new Map<String, CssDeclared>();

	public function new() {}

	public function values(text:String, raw:Array<CssValue>):Array<CssValue> {
		var hit = sharedValMap.get(text);
		if (hit != null) return hit;
		if (sharedValCount < MAX_SHARED) {
			sharedValMap.set(text, raw);
			sharedValCount++;
		}
		return raw;
	}

	public function unresolved(text:String):CssSpecified {
		var hit = sharedUnresMap.get(text);
		if (hit != null) return hit;
		var s = CssSpecified.Unresolved(text);
		if (sharedUnresCount < MAX_SHARED) {
			sharedUnresMap.set(text, s);
			sharedUnresCount++;
		}
		return s;
	}

	public function customDecl(prop:String, text:String, important:Bool, raw:Array<CssValue>):CssDeclared {
		var k = prop + (important ? "!" : ":") + text;
		var hit = declMap.get(k);
		if (hit != null) return hit;
		var d:CssDeclared = {property: prop, id: -1, value: unresolved(text), important: important, values: values(text, raw)};
		declMap.set(k, d);
		return d;
	}

	public function wideDecl(prop:String, pid:Int, w:CssSpecified, important:Bool):CssDeclared {
		var wk = switch w {
			case Wide(s): s;
			case _: "";
		};
		var k = prop + (important ? "!W" : ":W") + wk;
		var hit = declMap.get(k);
		if (hit != null) return hit;
		var d:CssDeclared = {property: prop, id: pid, value: w, important: important};
		declMap.set(k, d);
		return d;
	}

	public function shorthandUnresolvedDecl(prop:String, pid:Int, spec:CssSpecified, text:String, important:Bool, vals:Array<CssValue>, shorthand:String):CssDeclared {
		var k = prop + (important ? "!" : ":") + shorthand + "=" + text;
		var hit = declMap.get(k);
		if (hit != null) return hit;
		var d:CssDeclared = {property: prop, id: pid, value: spec, important: important, values: vals, shorthand: shorthand};
		declMap.set(k, d);
		return d;
	}

	static function singleTermKey(ts:Array<CssTerm>):Null<String> {
		if (ts.length != 1) return null;
		return switch ts[0] {
			case Keyword(s): "K:" + s;
			case Ident(s): "I:" + s;
			case Number(v, i): (i ? "NI:" : "NF:") + v;
			case Percentage(v): "P:" + v;
			case Dimension(v, u): "D:" + v + u;
			case _: null;
		};
	}

	public function termsDecl(prop:String, pid:Int, ts:Array<CssTerm>, important:Bool):CssDeclared {
		var tk = singleTermKey(ts);
		if (tk == null) return {property: prop, id: pid, value: Terms(ts), important: important};
		var dk = prop + (important ? "!" : ":") + tk;
		var hit = declMap.get(dk);
		if (hit != null) return hit;
		var spec = sharedTermSpecMap.get(tk);
		if (spec == null) {
			spec = CssSpecified.Terms(ts);
			if (sharedTermSpecCount < MAX_SHARED) {
				sharedTermSpecMap.set(tk, spec);
				sharedTermSpecCount++;
			}
		}
		var d:CssDeclared = {property: prop, id: pid, value: spec, important: important};
		declMap.set(dk, d);
		return d;
	}

	public function longhandDecl(prop:String, pid:Int, value:CssSpecified, important:Bool, raw:Array<CssValue>):CssDeclared {
		return switch value {
			case Wide(k):
				wideDecl(prop, pid, @:privateAccess CssSheet.wide(k), important);
			case Unresolved(t):
				var dk = prop + (important ? "!U" : ":U") + t;
				var hit = declMap.get(dk);
				if (hit != null) return hit;
				var d:CssDeclared = {property: prop, id: pid, value: unresolved(t), important: important, values: values(t, raw)};
				declMap.set(dk, d);
				d;
			case Terms(ts):
				termsDecl(prop, pid, ts, important);
			case Computed(_):
				{property: prop, id: pid, value: value, important: important};
		};
	}
}

@:hxmc.memo
private class Builder {
	final origin:CssOrigin;
	final options:CssSheetOptions;
	final depth:Int;
	final intern = new SheetIntern();
	var namespaces:CssNamespaces = {prefixes: new Map()};
	var hasNamespaces = false;
	var anonymous = 0;
	var imports = true;
	// (the style rule the rules being read are nested in, its selectors; else whether an @scope's)
	var parent:Null<Array<CssSelector>> = null;
	var scoped = false;

	public function new(origin:CssOrigin, options:CssSheetOptions, depth:Int) {
		this.origin = origin;
		this.options = options;
		this.depth = depth;
	}

	public function sheet(rules:Array<CssRule>):CssSheet
		return @:privateAccess new CssSheet(origin, options.url, block(rules, null, true));

	// (attr()'s prefix|name, an @namespace prefix's: one name, {uri}name, as attr() reads it, Values 5 §7.7; an
	// unknown prefix's names no attribute)
	function prefixed(d:CssDeclaration):CssDeclaration {
		if (!hasNamespaces || !CssStyles.usesAttr(d.value)) return d;
		function names(vs:Array<CssValue>):Array<CssValue>
			return [
				for (v in vs) switch v {
					case Function(n, args, o, c) if (Css.lower(n) == "attr"):
						var k = 0;
						while (k < args.length && args[k].match(Token(_.kind => Whitespace))) k++;
						switch args.slice(k, k + 3) {
							case [Token(p = _.kind => Ident(prefix)), Token(_.kind => Delim("|")), Token(a = _.kind => Ident(name))]:
								var uri = namespaces.prefixes.get(prefix) ?? "?";
								Function(n, args.slice(0, k).concat([Token(new CssToken(Ident('{$uri}$name'), p.start, a.end))]).concat(args.slice(k + 3)), o, c);
							case _: Function(n, names(args), o, c);
						}
					case Function(n, args, o, c): Function(n, names(args), o, c);
					case Block(o, inner, c): Block(o, names(inner), c);
					case _: v;
				}
			];
		return new CssDeclaration(d.name, names(d.value), d.important, d.text, d.start, d.end);
	}

	// (layer: the enclosing layer's name, for a nested one's)
	function block(rules:Array<CssRule>, layer:Null<String>, top:Bool):Array<CssSheetRule> {
		var out = [];
		for (r in rules) {
			switch r {
				case Qualified(prelude, declarations, items):
					// (its nested rules after it, each a rule of its own; one whose selector is invalid is dropped, as
					// if it weren't there)
					var selectors = selectorsOf(prelude);
					if (selectors != null) {
						imports = false;
						if (declarations.length > 0 || items.length == 0) out.push(style(selectors, declarations));
						if (items.length > 0) {
							var was = parent;
							parent = selectors;
							for (x in block(items, layer, false)) out.push(x);
							parent = was;
						}
					}
				case At(name, prelude, body):
					var n = Css.lower(name);
					// (an at-rule not known is dropped, as if it weren't there: the imports after it still first)
					if (n != "import" && n != "layer" && n != "charset" && n != "namespace" && KNOWN.contains(n)) imports = false;
					if (parent != null && !NESTED.contains(n)) continue;
					var rule = at(n, prelude, body, layer, top);
					if (rule != null) for (x in rule) out.push(x);
				case Declarations(ds):
					if (parent != null) out.push(style(parent, ds));
					else if (scoped) out.push(style(CssNesting.limits(CssSelector.parse("&")), ds));
			}
		}
		return out;
	}

	function selectorsOf(prelude:Array<CssValue>):Null<Array<CssSelector>> {
		var list = parent != null ? CssNesting.parse(prelude, namespaces) : scoped ? CssNesting.parseScoped(prelude, namespaces) : CssSelector.list(prelude, namespaces);
		return list == null ? null : parent != null ? CssNesting.nested(list, parent) : scoped ? CssNesting.scoped(list) : CssNesting.top(list);
	}

	function style(selectors:Array<CssSelector>, declarations:Array<CssDeclaration>):CssSheetRule
		return Style(selectors, CssSheet.compileWith(hasNamespaces ? [for (d in declarations) prefixed(d)] : declarations, intern));

	// (the at-rules a style rule may hold)
	static final NESTED = "media supports layer container scope".split(" ");

	function at(name:String, prelude:Array<CssValue>, body:Null<Array<CssRule>>, layer:Null<String>, top:Bool):Null<Array<CssSheetRule>> {
		return switch name {
			case "media" if (body != null): [Media(CssMedia.parse(prelude), block(body, layer, false))];
			case "container" if (body != null): CssMedia.containerRule(prelude) ? [Media(CssMedia.contained(prelude), block(body, layer, false))] : [];
			case "supports" if (body != null): CssSupports.test(prelude) ? block(body, layer, false) : [];
			case "scope" if (body != null):
				var s = CssNesting.scope(prelude, namespaces, parent != null ? CssNesting.parse : scoped ? CssNesting.parseScoped : null);
				if (s == null) return [];
				var start = s.start == null ? null : parent != null ? CssNesting.nested(s.start, parent) : scoped ? CssNesting.limits(s.start) : CssNesting.top(s.start);
				var was = parent, wasScoped = scoped;
				parent = null;
				scoped = true;
				var rules = block(body, layer, false);
				parent = was;
				scoped = wasScoped;
				[Scope(start, s.end == null ? null : CssNesting.scoped(s.end), rules)];
			case "layer" if (parent == null || body != null):
				var names = CssSheet.layerNames(prelude);
				if (names == null) return [];
				var full = [for (n in names) layer == null ? n : '$layer.$n'];
				if (body == null) [for (f in full) Layer(f, null)] else {
					if (full.length > 1) return [];
					var name = full.length == 1 ? full[0] : (layer == null ? "" : layer + ".") + '#${anonymous++}';
					[Layer(name, block(body, name, false))];
				}
			case "import" if (top && imports && body == null): load(prelude);
			case "namespace" if (top && body == null):
				var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
				var uri = items.length > 0 ? url(items[items.length - 1]) : null;
				if (uri != null) {
					if (items.length == 2) switch items[0] {
						case Token(_.kind => Ident(p)):
							namespaces.prefixes.set(p, uri);
							hasNamespaces = true;
						case _:
					} else if (items.length == 1) namespaces.defaultNamespace = uri;
				}
				[];
			case "page" if (body != null): [Page(page(prelude, body))];
			case "font-face" if (body != null): [FontFace({descriptors: declarations(body), url: options.url})];
			// (a dashed ident's name, Fonts 4 §9.1)
			case "keyframes" | "-webkit-keyframes" if (body != null):
				var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
				var name = switch items {
					case [Token(_.kind => Ident(n))] if (Css.lower(n) != "none" && !CssKeyword.reserved(Css.lower(n))): n;
					case [Token(_.kind => Str(s))] if (s != ""): s;
					case _: null;
				}
				name == null ? [] : [Keyframes({name: name, frames: keyframes(body, intern)})];
			case "property" if (body != null):
				var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
				switch items {
					case [Token(_.kind => Ident(n))] if (StringTools.startsWith(n, "--") && n.length > 2):
						var rule = CssSyntax.rule(n, declarations(body));
						rule == null ? [] : [Property(rule)];
					case _: [];
				}
			case "font-palette-values" if (body != null):
				var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
				switch items {
					case [Token(_.kind => Ident(n))] if (StringTools.startsWith(n, "--")): [FontPaletteValues({name: n, descriptors: declarations(body)})];
					case _: [];
				}
			case "font-feature-values" if (body != null):
				var values = featureValues(body);
				var families = [for (part in Css.list(Css.serialize(prelude))) {
					var words = [for (v in part) switch v {
						case Token(_.kind => Ident(w)) | Token(_.kind => Str(w)): w;
						case _: null;
					}].filter(w -> w != null);
					words.join(" ");
				}].filter(f -> f != "");
				families.length == 0 ? [] : [FontFeatureValues({families: families, values: values})];
			case "counter-style" if (body != null):
				var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
				switch items {
					// (the user agent's sheet defines decimal and the like; no other may, Counter Styles 3 §3)
					case [Token(_.kind => Ident(n))] if (Css.lower(n) != "none" && !CssKeyword.reserved(Css.lower(n))
						&& (origin == UserAgent || !RESERVED.contains(Css.lower(n)))):
						[CounterStyle({name: n, descriptors: declarations(body)})];
					case _: [];
				}
			case _: [];
		}
	}

	// (Fonts 4 §6.9.1: each feature type's block, its names' positive integers; a later one over an earlier)
	static function featureValues(body:Array<CssRule>):Map<String, Map<String, Array<Int>>> {
		var out = new Map<String, Map<String, Array<Int>>>();
		for (r in body) switch r {
			case At(n, _, b) if (b != null && FEATURE_TYPES.contains(Css.lower(n))):
				var type = Css.lower(n), names = out.get(type) ?? new Map();
				for (d in declarations(b)) {
					var numbers = [];
					for (v in d.value) switch v {
						case Token(_.kind => Number(x, true, _)) if (x >= 0): numbers.push(Std.int(x));
						case Token(_.kind => Whitespace):
						case _: numbers = null;
					}
					if (numbers != null && numbers.length > 0) names.set(d.name, numbers);
				}
				out.set(type, names);
			case _:
		}
		return out;
	}

	// (each keyframe block whose selectors are all from, to, percentages from 0 to 100 or a timeline range's)
	static function keyframes(body:Array<CssRule>, intern:SheetIntern):Array<CssKeyframe> {
		var out:Array<CssKeyframe> = [];
		for (r in body) switch r {
			case Qualified(prelude, ds, _):
				var keys = CssSheet.keyframeKeys(prelude);
				if (keys == null) continue;
				var ranged = Lambda.exists(keys, k -> k.range != null);
				var declared = [];
				for (d in ds) if (!d.important) {
					var n = Css.lower(d.name);
					if (!CssSheet.keyframable(n)) continue;
					@:privateAccess CssSheet.declaredInto(d, declared, intern);
				}
				out.push({offsets: [for (k in keys) k.percent / 100], ranges: ranged ? [for (k in keys) k.range] : null, declarations: declared});
			case _:
		}
		return out;
	}

	static final FEATURE_TYPES = "stylistic historical-forms styleset character-variant swash ornaments annotation".split(" ");

	static function declarations(body:Array<CssRule>):Array<CssDeclaration> {
		var out = [];
		for (r in body) switch r {
			case Declarations(ds): for (d in ds) out.push(d);
			case _:
		}
		return out;
	}

	// @import url [layer | layer(name)] [supports(...)] [media]
	function load(prelude:Array<CssValue>):Array<CssSheetRule> {
		var items = [for (v in prelude) if (!v.match(Token(_.kind => Whitespace))) v];
		if (items.length == 0 || (options.load == null && options.loadBytes == null) || depth > 16) return [];
		var href = url(items[0]);
		if (href == null) return [];
		var k = 1, layer:Null<String> = null, anon = false;
		if (k < items.length) switch items[k] {
			case Token(_.kind => Ident(w)) if (Css.lower(w) == "layer"):
				anon = true;
				layer = '#import${anonymous++}';
				k++;
			case Function(f, args, _, _) if (Css.lower(f) == "layer"):
				// (not a layer's name: a media query not known)
				var n = CssSheet.layerNames(args);
				if (n != null && n.length == 1) {
					layer = n[0];
					k++;
				}
			case _:
		}
		if (k < items.length) switch items[k] {
			case Function(f, args, _, _) if (Css.lower(f) == "supports"):
				// (a declaration alone, or a condition)
				var d = Css.declaration(Css.serialize(args));
				var ok = d != null ? CssSupports.text('(${Css.serialize(args)})') : CssSupports.test(args);
				if (!ok) return [];
				k++;
			case _:
		}
		// (the media list: all after what was read)
		var media = CssMedia.parse(prelude.slice(prelude.indexOf(items[k - 1]) + 1));
		var absolute = CssUrl.resolve(options.url, href);
		var sheet = CssSheet.fromUrl(absolute, origin, options, depth + 1);
		return sheet == null ? [] : [Import(sheet, media, layer, anon)];
	}

	static function url(v:CssValue):Null<String>
		return switch v {
			case Token(_.kind => Str(s)) | Token(_.kind => Url(s)): s;
			case Function(f, args, _, _) if (Css.lower(f) == "url"):
				var a = [for (x in args) if (!x.match(Token(_.kind => Whitespace))) x];
				a.length >= 1 ? switch a[0] {
					case Token(_.kind => Str(s)): s;
					case _: null;
				} : null;
			case _: null;
		}

	function page(prelude:Array<CssValue>, body:Array<CssRule>):CssPageRule {
		var selectors = [];
		for (part in Css.list(Css.serialize(prelude))) {
			var name:Null<String> = null, pseudos = [];
			var k = 0;
			var items = [for (v in part) if (!v.match(Token(_.kind => Whitespace))) v];
			while (k < items.length) {
				switch items[k] {
					case Token(_.kind => Ident(n)) if (k == 0): name = n;
					case Token(_.kind => Colon) if (k + 1 < items.length):
						switch items[k + 1] {
							case Token(_.kind => Ident(p)): pseudos.push(Css.lower(p));
							case _:
						}
						k++;
					case _:
				}
				k++;
			}
			if (name != null || pseudos.length > 0) selectors.push({name: name, pseudos: pseudos});
		}
		var declared = [], descriptors = [], margins = new Map<String, Array<CssDeclared>>();
		for (r in body) switch r {
			case Declarations(ds):
				for (d in ds) {
					var c = CssSheet.declared(d);
					if (c.length > 0) for (x in c) declared.push(x) else descriptors.push(d);
				}
			case At(n, _, b) if (b != null && MARGINS.contains(Css.lower(n))): margins.set(Css.lower(n), CssSheet.compile(declarations(b)));
			case _:
		}
		return {selectors: selectors, declarations: declared, descriptors: descriptors, margins: margins, origin: origin, order: 0};
	}

	static final KNOWN = "media supports page font-face font-palette-values font-feature-values counter-style keyframes property container scope starting-style view-transition position-try font-display -webkit-keyframes".split(" ");

	static final RESERVED = "decimal disc square circle disclosure-open disclosure-closed".split(" ");

	static final MARGINS = "top-left-corner top-left top-center top-right top-right-corner bottom-left-corner bottom-left bottom-center bottom-right bottom-right-corner left-top left-middle left-bottom right-top right-middle right-bottom".split(" ");
}
