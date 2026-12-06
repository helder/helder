package helder.tools.tsc.lower;

import helder.tools.tsc.check.Ast;
import helder.tools.tsc.check.Kind;
import helder.tools.tsc.check.Project;
import helder.js.Groups;

// Which of the runtime's optional parts a program installs (its groups,
// helder.js.Groups: helder.js.Builtins.install<installer>): those whose
// global it names, whose methods it may call (by name: any receiver), whose
// syntax it has; package.json's "helder": {"include", "exclude"} add groups
// or keep them out (a dotted one's parts too: dom keeps dom.frames out).
// What it does not install, nothing reaches, and hxmc leaves the code out.
// A program the names do not describe (globalThis, a method called by a
// computed name) installs them all; so does one that names eval or calls
// Function with source (eval: what the source names is known only when it
// runs, helder.js.eval). Each group's first reason is kept for the build's
// report.
class Features {
	// (the groups a name needs)
	static final byName:Map<String, Array<Group>> = {
		var m = new Map<String, Array<Group>>();
		for (g in Groups.list) for (n in g.names) m.set(n, (m.get(n) ?? []).concat([g]));
		m;
	};

	// (a property escape, \\p{...} or \\P{...}: its tables)
	static final properties = ~/\\[pP]\{/;

	// the installers a program calls (Seed.libInstall<installer>), in order
	public static function of(project:Project, include:Array<String>, exclude:Array<String>):Array<String>
		return select(project, include, exclude).installers;

	// (the parents of an identifier that is no use of a global)
	static final uses = [KindJsxAttribute, KindImportSpecifier, KindExportSpecifier];

	// (a handler's value that may read its event: any but a function of no parameters)
	static function takesEvent(attr:Node):Bool {
		var v = attr.initializer();
		if (v != null && v.kind == KindJsxExpression) v = v.expression();
		while (v != null && v.kind == KindParenthesizedExpression) v = v.expression();
		return v == null || !(v.kind == KindArrowFunction || v.kind == KindFunctionExpression) || v.parameters().length > 0;
	}

	// a call or a new of the global Function with source to compile
	// (Function("return this") alone is how libraries find the global object: Builtins')
	static function source(n:Node):Bool {
		var callee = n.expression();
		if (callee == null || callee.kind != KindIdentifier || callee.text != "Function") return false;
		var args = n.arguments() ?? [];
		return !(args.length == 1 && (args[0].kind == KindStringLiteral || args[0].kind == KindNoSubstitutionTemplateLiteral) && StringTools.trim(args[0].text) == "return this");
	}

	public static function select(project:Project, include:Array<String>, exclude:Array<String>):Selection {
		for (n in include.concat(exclude)) if (Groups.named(n) == null)
			throw 'TSHX004: package.json\'s helder.include or helder.exclude: no group is called $n (${[for (g in Groups.list) g.name].join(", ")})';
		var why = new Map<String, String>(), order:Array<String> = [], excluded:Array<{group:String, why:String}> = [];
		function out(g:String):Bool
			return Lambda.exists(exclude, x -> g == x || StringTools.startsWith(g, x + "."));
		function add(g:Null<Group>, reason:String) {
			if (g == null || why.exists(g.name)) return;
			if (out(g.name)) {
				if (!Lambda.exists(excluded, x -> x.group == g.name)) excluded.push({group: g.name, why: reason});
				return;
			}
			why.set(g.name, reason);
			order.push(g.name);
		}
		for (n in include) add(Groups.named(n), "included");
		for (sf in project.files) {
			function at(i:Int, what:String):String
				return what + ", " + relative(sf.path) + ":" + sf.line(sf.skipTrivia(sf.node(i).pos));
			// (a typed array it has without naming one: helder's Bytes from a definition, as Interop.useTyped makes them)
			if (project.types != null && !why.exists("typedarrays")) for (i => t in sf.types) if (project.types.isTypedArray(t)) {
				add(Groups.named("typedarrays"), at(i, "a typed array"));
				break;
			}
			for (i in 1...sf.count) switch sf.kindAt(i) {
				// (a JSX attribute's name is markup's, set by the renderer: <div className> is no script's className;
				// an import's or export's name, a module's: export {Request as HttpRequest} uses no global)
				case KindIdentifier if (!uses.contains(sf.node(i).parent.kind)):
					var n = sf.node(i);
					var gs = byName.get(n.text);
					if (gs != null) for (g in gs) add(g, at(i, n.text));
					// (eval the global: not a property named so)
					if (n.text == "eval" && !(n.parent.kind == KindPropertyAccessExpression && n.parent.name() == n)) add(Groups.named("eval"), at(i, "eval"));
				case KindNewExpression if (source(sf.node(i))):
					add(Groups.named("eval"), at(i, "Function of source"));
				case KindRegularExpressionLiteral:
					add(Groups.named("regexp"), at(i, "a pattern"));
					if (properties.match(sf.node(i).text)) add(Groups.named("regexp.properties"), at(i, "a property escape"));
				// (a pattern made from a string: new RegExp("\\p{L}", "u"))
				case KindStringLiteral | KindNoSubstitutionTemplateLiteral | KindTemplateHead | KindTemplateMiddle | KindTemplateTail:
					if (properties.match(sf.node(i).text)) add(Groups.named("regexp.properties"), at(i, "a property escape"));
				// (a TSX handler: its event a script's Event; a function taking none reads no event)
				case KindJsxAttribute:
					var name = sf.node(i).name();
					if (name != null && StringTools.startsWith(name.text, "on") && takesEvent(sf.node(i))) add(Groups.named("dom"), at(i, name.text));
				case KindAwaitExpression | KindAsyncKeyword | KindAwaitKeyword:
					add(Groups.named("promise"), at(i, "async"));
				case KindCallExpression:
					if (source(sf.node(i))) add(Groups.named("eval"), at(i, "Function of source"));
					var callee = sf.node(i).expression();
					if (callee != null && callee.kind == KindElementAccessExpression) {
						var key = callee.argumentExpression();
						if (key != null && key.kind == KindStringLiteral) {
							var gs = byName.get(key.text);
							if (gs != null) for (g in gs) add(g, at(i, key.text));
						} else if (key != null && key.kind != KindNumericLiteral) add(Groups.named("all"), at(i, "a method called by a computed name"));
					}
				case _:
			}
		}
		// (a group within another only with it, unless included)
		for (g in order.copy()) {
			var w = Groups.within.get(g);
			if (w != null && !why.exists(w) && !include.contains(g)) {
				why.remove(g);
				order.remove(g);
			}
		}
		// (the DOM only where named: a program of globalThis alone links no document)
		// (eval: every group (Groups.installEvery's), its names coming as it runs; all: the DOM's only where named)
		var groups = why.exists("eval") ? [for (g in Groups.list) if (!out(g.name)) g.name] : why.exists("all")
			? ["all"].concat([for (g in ["dom", "dom.frames", "dom.open", "dom.location", "dom.custom", "clipboard", "canvas", "messaging", "fetch", "file", "crypto.subtle", "worker", "xhr", "websocket", "eventsource", "streams"]) if (why.exists(g)) g].concat([
				for (g in order) if (Groups.within.exists(g)) g
			]))
			: order.copy();
		groups.sort(Reflect.compare);
		return {
			installers: [for (g in groups) Groups.named(g).installer],
			groups: [for (g in groups) {name: g, why: why.get(g) ?? why.get("eval")}],
			excluded: excluded
		};
	}

	// the names a program spells, for the built-ins' members it installs
	// (helder.js.Named: -D helder.names); null where its names do not
	// describe it: every group installed (eval, all), a built-in's members
	// listed or reflected on
	public static function names(project:Project, installers:Array<String>):Null<Array<String>> {
		if (installers.contains("Eval") || installers.contains("All")) return null;
		var seen = new Map<String, Bool>();
		for (sf in project.files) {
			if (StringTools.endsWith(sf.path, ".d.ts")) continue;
			for (i in 1...sf.count) switch sf.kindAt(i) {
				case KindIdentifier:
					var t = sf.node(i).text;
					if (REFLECTED.contains(t)) return null;
					seen.set(t, true);
				case KindStringLiteral | KindNoSubstitutionTemplateLiteral:
					var t = sf.node(i).text;
					if (word.match(t)) seen.set(t, true);
				case _:
			}
		}
		var out = [for (n in seen.keys()) n];
		out.sort(Reflect.compare);
		return out;
	}

	// (what lists or reflects on members: all of them installed)
	static final REFLECTED = ["getOwnPropertyNames", "getOwnPropertyDescriptor", "getOwnPropertyDescriptors", "Reflect", "Proxy"];

	static final word = ~/^[A-Za-z_$][A-Za-z0-9_$]*$/;

	// the places in a program's own files that install the open world (dom.open), once each:
	// what Linked warns at when its opener is kept
	public static function openers(project:Project, helder:Array<String>):Array<{at:String, why:String}> {
		var g = Groups.named("dom.open"), out = [], seen = new Map<String, Bool>();
		for (sf in project.files) {
			var path = sf.path.split("\\").join("/");
			if (StringTools.endsWith(path, ".d.ts") || path.indexOf("/node_modules/") >= 0 || Lambda.exists(helder, r -> StringTools.startsWith(path, r))) continue;
			for (i in 1...sf.count) if (sf.kindAt(i) == KindIdentifier) {
				var n = sf.node(i);
				if (n.parent.kind == KindJsxAttribute || !g.names.contains(n.text)) continue;
				var start = sf.skipTrivia(n.pos), col = sf.column(start);
				var at = '${relative(sf.path)}:${sf.line(start)}: characters $col-${col + n.text.length}';
				if (seen.exists(at)) continue;
				seen.set(at, true);
				out.push({at: at, why: why(n.text)});
			}
		}
		return out;
	}

	// (an opener's name: what it opens the world for)
	static function why(name:String):String
		return switch name {
			case "innerHTML" | "outerHTML" | "insertAdjacentHTML" | "DOMParser": '$name of a run-time string';
			case "createElement" | "createElementNS": "an element by a name made when the program runs";
			case "cssText": "a style made when the program runs";
			case _: '$name set when the program runs';
		}

	// (a file as the report names it: from the working directory)
	static function relative(path:String):String {
		var cwd = haxe.io.Path.addTrailingSlash(Sys.getCwd().split("\\").join("/"));
		return StringTools.startsWith(path, cwd) ? path.substr(cwd.length) : path;
	}
}

typedef Selection = {
	// the installers, in the groups' order
	final installers:Array<String>;
	// each group, the first reason it is installed for
	final groups:Array<{name:String, why:String}>;
	// a group package.json keeps out though the program names it, and where
	final excluded:Array<{group:String, why:String}>;
}
