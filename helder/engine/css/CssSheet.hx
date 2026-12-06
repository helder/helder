package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssDeclaration;
import helder.core.css.CssRule;
import helder.core.css.CssToken;
import helder.core.css.CssValue;

import helder.engine.css.CssSelector;
import helder.engine.css.CssTerm;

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
typedef CssDeclared = {property:String, id:Int, value:CssSpecified, important:Bool, ?values:Array<CssValue>, ?shorthand:String}

// An @page rule: its selectors (a name and :first, :left, :right, :blank),
// its declarations (the page's properties) and descriptors (size,
// marks, bleed, page-orientation: as written), its margin boxes' (by
// name: top-left, ...). For the paged layout to cascade.
typedef CssPageRule = {
	selectors:Array<{name:Null<String>, pseudos:Array<String>}>,
	declarations:Array<CssDeclared>,
	descriptors:Array<CssDeclaration>,
	margins:Map<String, Array<CssDeclared>>,
	origin:CssOrigin,
	order:Int
}

// @font-face's and @counter-style's descriptors as written, for the
// font and list stages.
typedef CssFontFace = {descriptors:Array<CssDeclaration>, url:Null<String>}
typedef CssCounterStyle = {name:String, descriptors:Array<CssDeclaration>}
// @font-palette-values --name { font-family; base-palette; override-colors }
typedef CssFontPaletteValues = {name:String, descriptors:Array<CssDeclaration>}
// @font-feature-values families { @stylistic { name: 1 } ... }: by feature type (stylistic, styleset...), a
// name's values
typedef CssFontFeatureValues = {families:Array<String>, values:Map<String, Map<String, Array<Int>>>}

// An @keyframes rule (Animations 1 §3): its name and its keyframes, each at its offsets (0 to 1) with its
// declarations (an animation-timing-function the easing from it; !important ones and the other animation-* left out)
typedef CssKeyframes = {name:String, frames:Array<CssKeyframe>}

typedef CssKeyframe = {offsets:Array<Float>, declarations:Array<CssDeclared>}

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
	static final parsedUrlCache = new Map<String, {text:String, origin:CssOrigin, sheet:CssSheet}>();
	static var parsedUrlCacheCount = 0;

	public static function prewarmUrl(url:String, text:String, origin:CssOrigin = Author):Void {
		if (text == null || text.length == 0 || text.indexOf("@import") >= 0 || text.indexOf("@IMPORT") >= 0) return;
		var hit = parsedUrlCache.get(url);
		if (hit != null && hit.origin == origin && hit.text == text) return;
		CssResolver.rereads();
		var built = new Builder(origin, {url: url}, 0).sheet(Css.sheet(text));
		if (parsedUrlCacheCount >= 128) {
			parsedUrlCache.clear();
			parsedUrlCacheCount = 0;
		}
		parsedUrlCache.set(url, {text: text, origin: origin, sheet: built});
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
		if (cacheable) {
			var hit = parsedUrlCache.get(url);
			if (hit != null && hit.origin == origin && hit.text == text) return hit.sheet;
		}
		CssResolver.rereads();
		var built = new Builder(origin, {url: url, load: options.load, loadBytes: options.loadBytes, encoding: encoding}, depth).sheet(Css.sheet(text));
		if (cacheable) {
			if (parsedUrlCacheCount >= 128) {
				parsedUrlCache.clear();
				parsedUrlCacheCount = 0;
			}
			parsedUrlCache.set(url, {text: text, origin: origin, sheet: built});
			parsedUrlCacheCount++;
		}
		return built;
	}

	// Rules read before (CssScope's, scoped) compiled as parse compiles text's.
	@:allow(helder.engine.css) @:allow(helder.core.css) static function of(rules:Array<CssRule>, origin:CssOrigin, ?options:CssSheetOptions):CssSheet {
		CssResolver.rereads();
		return new Builder(origin, options ?? {}, 0).sheet(rules);
	}

	// A style attribute's declarations (author, compiled).
	public static function attribute(text:String):Array<CssDeclared>
		return compile(Css.declarations(text));

	public static function compile(declarations:Array<CssDeclaration>):Array<CssDeclared> {
		CssResolver.rereads();
		var out = [];
		for (d in declarations) for (c in declared(d)) out.push(c);
		return out;
	}

	// A declaration as the longhands it sets, none when invalid.
	public static function declared(d:CssDeclaration):Array<CssDeclared> {
		if (d.name.startsWith("--")) return [{property: d.name, id: -1, value: Unresolved(d.text ?? Css.serialize(d.value)), important: d.important, values: d.value}];
		var name = Css.lower(d.name);
		var p = CssGrammars.property(name);
		if (p == null) return [];
		if (CssStyles.usesAttr(d.value)) CssValues.typed ??= (syntax, text) -> {
			var v = Css.values(text), s = StringTools.trim(Css.serialize(syntax));
			// (*: the universal syntax, any tokens)
			v.length > 0 && (s == "*" || CssMatch.match(CssGrammars.of(s), v, []) != null) ? v : null;
		}
		var value = CssValues.read(name, d.value);
		if (value == null) return [];
		// (a legacy name is its property; page-break-* sets break-*, Break 3 §3.4)
		if (p.alias != null) name = p.alias;
		if (name.startsWith("page-break-")) return pageBreak(name, value, d.important);
		if (!CssShorthands.isShorthand(name)) return [{property: name, id: id(name), value: value, important: d.important, values: value.match(Unresolved(_)) ? d.value : null}];
		var longhands = CssShorthands.longhands(name);
		return switch value {
			case Wide(_): [for (l in longhands) {property: l, id: id(l), value: value, important: d.important}];
			case Unresolved(_): [for (l in longhands) {property: l, id: id(l), value: value, important: d.important, values: d.value, shorthand: name}];
			case Terms(terms):
				var parts = CssShorthands.expand(name, terms);
				parts == null ? [] : [for (l in longhands) if (parts.exists(l)) {property: l, id: id(l), value: Terms(parts[l]), important: d.important}];
			// (a compiled sheet's, not a parsed one's)
			case Computed(_): [];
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
}

@:hxmc.memo
private class Builder {
	final origin:CssOrigin;
	final options:CssSheetOptions;
	final depth:Int;
	var namespaces:CssNamespaces = {prefixes: new Map()};
	var anonymous = 0;
	var imports = true;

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
		if (!namespaces.prefixes.keys().hasNext() || !CssStyles.usesAttr(d.value)) return d;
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
					// (nested style rules are CSS Nesting's, past checkpoint 1: the rule's own declarations only, those
					// after a nested rule too, its nested declarations rules; one whose selector is invalid is dropped, as if
					// it weren't there)
					var selectors = CssSelector.list(prelude, namespaces);
					if (selectors != null) {
						imports = false;
						var all = declarations;
						for (item in items) switch item {
							case Declarations(ds): all = all.concat(ds);
							case _:
						}
						out.push(Style(selectors, CssSheet.compile([for (d in all) prefixed(d)])));
					}
				case At(name, prelude, body):
					var n = Css.lower(name);
					// (an at-rule not known is dropped, as if it weren't there: the imports after it still first)
					if (n != "import" && n != "layer" && n != "charset" && n != "namespace" && KNOWN.contains(n)) imports = false;
					var rule = at(n, prelude, body, layer, top);
					if (rule != null) for (x in rule) out.push(x);
				case Declarations(_):
			}
		}
		return out;
	}

	function at(name:String, prelude:Array<CssValue>, body:Null<Array<CssRule>>, layer:Null<String>, top:Bool):Null<Array<CssSheetRule>> {
		return switch name {
			case "media" if (body != null): [Media(CssMedia.parse(prelude), block(body, layer, false))];
			case "container" if (body != null):
				var cond = stripContainerName(prelude);
				[Media(CssMedia.parse(cond), block(body, layer, false))];
			case "supports" if (body != null): CssSupports.test(prelude) ? block(body, layer, false) : [];
			case "layer":
				var names = layerNames(prelude);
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
						case Token(_.kind => Ident(p)): namespaces.prefixes.set(p, uri);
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
					case [Token(_.kind => Ident(n))] if (!["none", "initial", "inherit", "unset", "revert", "revert-layer", "default"].contains(Css.lower(n))): n;
					case [Token(_.kind => Str(s))]: s;
					case _: null;
				}
				name == null ? [] : [Keyframes({name: name, frames: keyframes(body)})];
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
					case [Token(_.kind => Ident(n))] if (!["none", "inherit", "initial", "unset", "revert", "revert-layer", "default"].contains(Css.lower(n))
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

	// (each keyframe block whose selectors are all from, to or percentages from 0 to 100)
	static function keyframes(body:Array<CssRule>):Array<CssKeyframe> {
		var out = [];
		for (r in body) switch r {
			case Qualified(prelude, ds, _):
				var offsets = [];
				for (part in Css.list(Css.serialize(prelude))) {
					var at = switch [for (v in part) if (!v.match(Token(_.kind => Whitespace))) v] {
						case [Token(_.kind => Ident(w))] if (Css.lower(w) == "from"): 0.0;
						case [Token(_.kind => Ident(w))] if (Css.lower(w) == "to"): 1.0;
						case [Token(_.kind => Percentage(n, _, _))] if (n >= 0 && n <= 100): n / 100;
						case _: null;
					}
					if (at == null) {
						offsets = null;
						break;
					}
					offsets.push(at);
				}
				if (offsets == null || offsets.length == 0) continue;
				var declared = [];
				for (d in ds) if (!d.important) {
					var n = Css.lower(d.name);
					if (StringTools.startsWith(n, "animation") && n != "animation-timing-function") continue;
					for (c in CssSheet.declared(d)) declared.push(c);
				}
				out.push({offsets: offsets, declarations: declared});
			case _:
		}
		return out;
	}

	static final FEATURE_TYPES = ["stylistic", "historical-forms", "styleset", "character-variant", "swash", "ornaments", "annotation"];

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
				var n = layerNames(args);
				if (n == null || n.length != 1) return [];
				layer = n[0];
				k++;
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

	// (layer names: idents joined by dots, comma-separated)
	static function layerNames(prelude:Array<CssValue>):Null<Array<String>> {
		var out = [], cur = "";
		var expectName = true;
		for (v in prelude) switch v {
			case Token(t): switch t.kind {
					case Whitespace:
						if (cur != "") expectName = false;
					case Ident(w):
						if (!expectName && cur != "") return null;
						if (["initial", "inherit", "unset", "revert", "revert-layer", "default"].contains(Css.lower(w))) return null;
						cur += w;
						expectName = false;
					case Delim("."):
						if (cur == "" || expectName) return null;
						cur += ".";
						expectName = true;
					case Comma:
						if (cur == "" || expectName) return null;
						out.push(cur);
						cur = "";
						expectName = true;
					case _: return null;
				}
			case _: return null;
		}
		if (cur != "") {
			if (expectName) return null;
			out.push(cur);
		} else if (out.length > 0) return null;
		return out;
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

	// Strip an optional leading container-name ident from an @container prelude
	// (e.g. `sidebar (width < 40rem)` -> `(width < 40rem)`), preserving `not (...)`.
	static function stripContainerName(prelude:Array<CssValue>):Array<CssValue> {
		var i = 0;
		while (i < prelude.length && prelude[i].match(Token(_.kind => Whitespace))) i++;
		if (i < prelude.length) switch prelude[i] {
			case Token(_.kind => Ident(w)) if (Css.lower(w) != "not"):
				return prelude.slice(i + 1);
			case _:
		}
		return prelude;
	}

	static final KNOWN = [
		"media", "supports", "page", "font-face", "font-palette-values", "font-feature-values", "counter-style", "keyframes", "property", "container",
		"scope", "starting-style", "view-transition", "position-try", "font-display", "-webkit-keyframes"
	];

	static final RESERVED = ["decimal", "disc", "square", "circle", "disclosure-open", "disclosure-closed"];

	static final MARGINS = [
		"top-left-corner", "top-left", "top-center", "top-right", "top-right-corner", "bottom-left-corner", "bottom-left", "bottom-center", "bottom-right",
		"bottom-right-corner", "left-top", "left-middle", "left-bottom", "right-top", "right-middle", "right-bottom"
	];
}
