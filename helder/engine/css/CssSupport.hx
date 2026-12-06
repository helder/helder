package helder.engine.css;

import helder.core.css.CssDeclaration;
import helder.core.css.CssRule;
import helder.core.css.CssValue;
import helder.core.css.Parser;

import helder.engine.css.CssDiagnostic;

using StringTools;

enum abstract CssSupportStatus(String) to String {
	var Supported = "supported";
	var Planned = "planned";
	var Out = "out";
	// a vendor prefix or WebKit's compat: ignored quietly, as browsers do
	var Compat = "compat";
	// no such name in CSS
	var Unknown = "unknown";
}

// What CSS helder supports, for apps: scope.json's registry (each
// property, at-rule, selector and value function of @webref/css
// supported, planned or out, with why), flat as support.json, which
// generate.mjs writes. check() is a sheet's use of what isn't supported:
// in the CSS a program compiles (CSS modules, theme sheets), an error at
// each use; in a package's or a generator's CSS (under node_modules, or
// a file starting with a /*! banner, as Tailwind's output does), one
// warning per feature, with how often it's used. CSS read when a program
// runs is never checked: what it doesn't know is dropped, as browsers do.
// Media queries' features are checked too, against scope.json's own list
// (webref has none). Not checked: what a custom property's value holds
// (`--x: color-mix(...)` is only seen where var(--x) is used, which is
// past a compiler), and descriptors (@font-face's, @page's). A build
// loads the registry (load, located), so a program links none of it.
//
//   CssSupport.load(File.getContent("helder/engine/css/support.json"));
//   CssSupport.status("property", "clip-path");   // {status: Planned, why: "clip-path and masks: ..."}
@:hxmc.memo
class CssSupport {
	static var data:Null<Dynamic> = null;

	public static function load(json:String)
		data = haxe.Json.parse(json);

	public static var loaded(get, never):Bool;

	static inline function get_loaded():Bool
		return data != null;

	// (where the registry is, the build's class path's: in a macro, beside this file)
	public static function located():Null<String> {
		#if macro
		try return haxe.macro.Context.resolvePath("helder/engine/css/support.json") catch (_:Dynamic) {}
		#end
		return null;
	}

	// (the registry, loaded from the class path if it isn't: whether there is one)
	public static function ready():Bool {
		if (data != null) return true;
		var f = located();
		if (f == null || !sys.FileSystem.exists(f)) return false;
		load(sys.io.File.getContent(f));
		return true;
	}

	// A name's status: kind property, atRule (@name), selector (:name, ::name, :name() for a function's) or function (name()).
	public static function status(kind:String, name:String):{status:CssSupportStatus, why:Null<String>} {
		if (data == null) return {status: Supported, why: null};
		var table:Dynamic = switch kind {
			case "property": data.properties;
			case "atRule": data.atRules;
			case "selector": data.selectors;
			case "mediaFeature": data.mediaFeatures;
			case _: data.functions;
		}
		var entry:Dynamic = Reflect.field(table, name);
		if (entry == null) return {status: prefixed(name) ? Compat : Unknown, why: null};
		var code:String = kind == "property" ? entry[0] : entry;
		return switch code.charAt(0) {
			case "s": {status: Supported, why: null};
			case "c": {status: Compat, why: null};
			case c: {status: c == "p" ? Planned : Out, why: data.reasons[Std.parseInt(code.substr(1))]};
		}
	}

	static function prefixed(name:String):Bool {
		var n = name;
		while (n.startsWith("@") || n.startsWith(":")) n = n.substr(1);
		for (p in ["-webkit-", "-moz-", "-ms-", "-o-", "-apple-", "-epub-"]) if (n.startsWith(p)) return true;
		return false;
	}

	// (a package's or a generator's CSS: under node_modules, or starting with a /*! banner)
	public static function thirdParty(file:String, text:String):Bool
		return file.replace("\\", "/").indexOf("/node_modules/") >= 0 || text.ltrim().startsWith("/*!");

	// What of the registry a sheet uses that isn't supported: errors at each use, or (thirdParty) a warning per
	// feature at its first use, with its count.
	public static function check(rules:Array<CssRule>, file:String, text:String, thirdParty:Bool):Array<CssDiagnostic> {
		if (!ready()) return [];
		var lines = new CssLines(text), out:Array<CssDiagnostic> = [];
		var seen = new Map<String, {d:CssDiagnostic, count:Int}>(), order:Array<String> = [];
		function report(kind:String, name:String, start:Int, end:Int) {
			var s = status(kind, name);
			if (s.status == Supported || s.status == Compat) return;
			var what = kind == "mediaFeature" ? '($name)' : name;
			var message = switch s.status {
				case Planned: '$what: planned, not supported yet (${s.why})';
				case Out: '$what: not supported (${s.why})';
				case _: '$what: no such ' + (kind == "atRule" ? "at-rule" : kind == "mediaFeature" ? "media feature" : kind);
			}
			var at = lines.at(start);
			var d:CssDiagnostic = {file: file, line: at.line, column: at.column, start: start, end: end, message: message, severity: thirdParty ? Warning : Error};
			if (!thirdParty) {
				out.push(d);
				return;
			}
			var key = kind + " " + name, was = seen.get(key);
			if (was != null) {
				was.count++;
				return;
			}
			seen.set(key, {d: d, count: 1});
			order.push(key);
		}
		function values(vs:Array<CssValue>) {
			for (v in vs) switch v {
				case Function(n, args, open, close):
					var name = n.toLowerCase();
					if (!["global", "local"].contains(name)) report("function", name + "()", open.start, close == null ? open.end : close.end);
					values(args);
				case Block(_, inner, _): values(inner);
				case _:
			}
		}
		function selectors(vs:Array<CssValue>) {
			var k = 0;
			while (k < vs.length) {
				switch vs[k] {
					case Token(t) if (t.kind.match(Colon)):
						var colons = ":", j = k + 1;
						if (j < vs.length && vs[j].match(Token(_.kind => Colon))) {
							colons = "::";
							j++;
						}
						if (j < vs.length) switch vs[j] {
							case Token(_.kind => Ident(n)) if (!["global", "local", "export", "import"].contains(n.toLowerCase())):
								report("selector", colons + n.toLowerCase(), t.start, Parser.endOf(vs[j]));
							case Function(n, args, _, _):
								var name = n.toLowerCase();
								if (name != "global" && name != "local") report("selector", colons + name + "()", t.start, Parser.endOf(vs[j]));
								selectors(args);
							case _:
						}
						k = j + 1;
						continue;
					case Function(_, args, _, _) | Block(_, args, _):
						selectors(args);
					case _:
				}
				k++;
			}
		}
		// (a media query's features: a parenthesized block's name before its colon, a boolean one's, a range form's;
		// min- and max- the feature's)
		function media(vs:Array<CssValue>) {
			for (v in vs) switch v {
				case Block(_.kind => OpenParen, inner, _):
					var items = [for (x in inner) if (!x.match(Token(_.kind => Whitespace))) x];
					var colon = Lambda.findIndex(items, x -> x.match(Token(_.kind => Colon)));
					var names = colon > 0 ? [items[0]] : items;
					for (x in names) switch x {
						case Token(t = _.kind => Ident(n)) if (!["and", "or", "not", "only"].contains(n.toLowerCase())):
							var name = n.toLowerCase();
							if (name.startsWith("min-") || name.startsWith("max-")) name = name.substr(4);
							report("mediaFeature", name, t.start, t.end);
						case Block(_, _, _): media([x]);
						case _:
					}
				case Function(_, inner, _, _): media(inner);
				case _:
			}
		}
		function declarations(ds:Array<CssDeclaration>) {
			for (d in ds) {
				// (custom properties, and CSS modules' composes)
				if (d.name.startsWith("--") || d.name.toLowerCase() == "composes") continue;
				report("property", d.name.toLowerCase(), d.start, d.start + d.name.length);
				values(d.value);
			}
		}
		function walk(rs:Array<CssRule>) {
			for (r in rs) switch r {
				case Qualified(prelude, ds, nested):
					selectors(prelude);
					declarations(ds);
					walk(nested);
				case Declarations(ds):
					declarations(ds);
				case At(n, prelude, block):
					var name = "@" + n.toLowerCase();
					var start = prelude.length > 0 ? Parser.startOf(prelude[0]) - n.length - 1 : 0;
					report("atRule", name, start < 0 ? 0 : start, start + n.length + 1);
					if (name == "@media" || name == "@import" || name == "@custom-media") media(prelude);
					// (style rules inside: a grouping rule's; another's block holds descriptors)
					if (block != null && GROUPING.contains(name)) walk(block);
			}
		}
		walk(rules);
		for (key in order) {
			var s = seen.get(key);
			if (s.count > 1) s.d.message += ' (${s.count} uses)';
			out.push(s.d);
		}
		return out;
	}

	static final GROUPING = ["@media", "@supports", "@layer", "@container", "@scope", "@starting-style", "@document"];
}
